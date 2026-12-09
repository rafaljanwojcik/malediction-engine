-- Per-game use counters for the headless harness (Nar'Tak stage 15): what each seat actually played and used,
-- written into the game's result as res.usage = { player1 = { [key] = n }, player2 = { ... } }.
--
-- Harness only: it wraps engine entry points from outside and counts while a game is running (U.res set by
-- game.lua's play_one); it never changes an argument or a result (spec/s210_nartak_deck_spec.lua G2-G4 play the same
-- seeded game with and without it). Keys:
--   spell:<card>                 a spell played (on_spell_played: every cast door; a cancelled spell counts too)
--   skill:<skill>                an AP skill used (on_skill_used; Rushdown's charge too), by the unit's owner
--   deploy:<card>                a unit deployed (on_unit_deployed: the deploy phase, a spell's or a skill's
--                                deploy), by its owner (Mad Jonru stage 13, S225)
--   equip:<item>                 an item equipped (on_item_equipped; a relic fires nothing), by the bearer's owner
--                                (S225)
--   disruptor_raised             a spell the seat played whose price Disruptor raised (the cast's cost note)
--   grant:<source>:<action>      a free action granted (For Hate's Sake: "ap_action" = its quickened attack-or-charge
--                                on the active enemy, "attack" = its base attack)
--   free_attack:<reason>         an attack made outside the action flow, by the attacker's owner: the die prompt's
--                                reason (spellbreaker, bloodboil, overwatch, charge, ...), else the caller's source
--                                (granted:<grant> for a granted attack, Actions.execute_granted_attack;
--                                cleave_retaliation), else "other". Rushdown's and Cleave's extra attack by the
--                                active unit is not one: it is an ordinary attack, counted as its cleave_attack answer.
--   cancel:<unit card>           a spell cancelled on the spell-played seam, by the seat whose unit cancelled it (the
--                                seam's result names the unit, not the reaction: Spellbreaker's Hunter's card name)
--   answer:<type>:<source>:<a>   a prompt answered (optional_discard: the pick "discard" or "decline";
--                                ability_choice: the option key, "pick" for a unit, "decline" for the option flagged
--                                decline; cleave_attack: "attack" or "decline"; any type: "auto" for { auto = true },
--                                the engine's own fallback)
--   deploy_in_place:<source>     a unit deployed in a defeated unit's place (Triumph: "hand"; Convoke Fallen and
--                                Jonru's Mastercraft (S224): "deck");
--                                a try that deployed nothing is deploy_in_place_failed:<source>
--   stones_dominance:echo        Stone's Dominance's echo half paid (its draw half is an ability_choice answer)
--   banished:<source>            a card banished through the banish seam (Spells.note_banished: Necrophage, Reaper's
--                                Edge, Consume Carcass, ...), one per card, by the seat whose effect banished (S213);
--                                a reload settle is not counted
--   echoing:<how>                Echoing paid ("defeated" or "banished"), by the seat that gained the echo (S213)
--   (S214 / S215: Transmuter's draw is answer:ability_choice:Transmuter:draw; Reclaim Spell's pick is
--   answer:ability_choice:Reclaim Spell:<card>, its cast spell:<card>, its banish banished:Reclaim Spell)
--   (S216: Graft is skill:Graft, its banish banished:Graft and its ally's action grant:Graft:<attack|move|ap_action>)
--   salvage:heal                 Salvage the Flesh healed an ally (Malwat Cauldron, S217), by the healing seat
--   feverish:discard             Feverish Study's discard made (Malwat Cauldron, S217); its extra draw is not counted
--   chimer:<ability>             Chimer Improvement granted Resistance / Berserk 2 (S218), by the casting seat
--   harvest:find                 Body Harvest's search took a unit card into the hand (S218); its banish is
--                                banished:Body Harvest
--   (S223: Expropriate's banish is banished:Expropriate, its offer answer:ability_choice:Expropriate:replay|decline,
--   its replay spell:<card>)
--   milled:<source>              a card discarded off the top of the seat's own deck by an effect (Templates.mill:
--                                Unnerve, Mind Drain), one per card that reached the discard (Templates.mill's
--                                report: a short deck counts what it had, a failed physical take repaired to the
--                                deck counts nothing), by the seat whose deck it was (S211 / S212)
-- A seat that counted nothing is written {} (Game.json_object). A counter that throws never reaches the game: every
-- count is pcall'd.
--
-- Each engine function is wrapped ONCE however often this file is loaded (game.lua is loaded by many specs in one
-- busted process): the wrappers are kept in a process-wide weak table, and install() re-wraps from the original
-- function, bound to the newest U. install() is called by every play_one, so a module a spec re-loaded (a fresh,
-- unwrapped function) is wrapped again before the next game.

local U = {}

---The running game's counters (nil between games).
U.res = nil

---The wrappers this load of the module made (weak keys).
U._mine = setmetatable({}, { __mode = "k" })

local REG_KEY = "malediction.bot_match.usage.wrappers"

---wrapper -> the function it wraps (process-wide, weak keys).
local function wrappers()
    local reg = (debug and debug.getregistry and debug.getregistry()) or _G
    local t = rawget(reg, REG_KEY)
    if not t then
        t = setmetatable({}, { __mode = "k" })
        rawset(reg, REG_KEY, t)
    end
    return t
end

local function bump(pk, key)
    local res = U.res
    if not res or type(pk) ~= "string" or not res[pk] then
        return
    end
    res[pk][key] = (res[pk][key] or 0) + 1
end

local function owner_of(uid)
    local u = type(uid) == "string" and State.units and State.units[uid] or nil
    return u and u.owner or nil
end

---The seat an event names, else the unit's owner: an empty string is no seat (on_item_equipped sends
---`owner = unit.owner or ""`, and "" is truthy in Lua).
local function seat_or_owner(seat, uid)
    if type(seat) == "string" and seat ~= "" then
        return seat
    end
    return owner_of(uid)
end

local function safe(f)
    local ok = pcall(f)
    return ok
end

---Count `decision` answered with `choice` (read before the callback runs).
local function count_answer(d, choice)
    local t = d.type
    local ctx = type(d.context) == "table" and d.context or {}
    local src = tostring(ctx.source or "?")
    local auto = type(choice) == "table" and choice.auto == true
    if t == "optional_discard" then
        local pick = type(choice) == "table" and choice.card_name or nil
        local word = auto and "auto" or (type(pick) == "string" and "discard" or "decline")
        bump(d.player_key, "answer:optional_discard:" .. src .. ":" .. word)
    elseif t == "ability_choice" then
        -- the option the engine will take (Templates.ability_choice_key); a unit pick (Spellbreaker's Hunters,
        -- Bloodboil's allies) is counted as "pick", the option flagged decline as "decline"
        local key = Templates.ability_choice_key(ctx.options, choice)
        local word = auto and "auto" or (key == nil and "unrecognised") or tostring(key)
        for _, o in ipairs(type(ctx.options) == "table" and ctx.options or {}) do
            if key ~= nil and o.key == key then
                word = o.decline and "decline" or (State.units[key] and "pick") or tostring(key)
            end
        end
        bump(d.player_key, "answer:ability_choice:" .. src .. ":" .. word)
    elseif t == "cleave_attack" then
        local a = (auto and "auto")
            or ((choice == "decline" or choice == nil or (type(choice) == "table" and choice.decline)) and "decline")
            or "attack"
        bump(d.player_key, "answer:cleave_attack:" .. src .. ":" .. a)
    end
end

---The free attack's label (see the header).
local function free_attack_reason(opts)
    if type(opts) ~= "table" then
        return "other"
    end
    if type(opts.roll) == "table" and opts.roll.reason ~= nil then
        return tostring(opts.roll.reason)
    end
    if opts.grant_source ~= nil then
        return "granted:" .. tostring(opts.grant_source)
    end
    if type(opts.declared) == "table" then
        return "granted"
    end
    if opts.source ~= nil then
        return tostring(opts.source)
    end
    return "other"
end

-- The wrapped entry points: { module global, field, make(inner) -> wrapper }.
local TARGETS = {
    {
        "Events",
        "fire",
        function(fire)
            return function(name, data, ...)
                if U.res and type(data) == "table" then
                    safe(function()
                        if name == "on_spell_played" then
                            bump(data.player_key, "spell:" .. tostring(data.card_name))
                            if type(data.cost_note) == "string" and data.cost_note:find("Disruptor", 1, true) then
                                bump(data.player_key, "disruptor_raised")
                            end
                        elseif name == "on_skill_used" then
                            bump(owner_of(data.unit_id), "skill:" .. tostring(data.skill_name))
                        elseif name == "on_cards_banished" and not data.settle then
                            for _ = 1, #(type(data.cards) == "table" and data.cards or {}) do
                                bump(data.by, "banished:" .. tostring(data.source or "?"))
                            end
                        elseif name == "on_unit_deployed" then
                            bump(seat_or_owner(data.owner, data.unit_id), "deploy:" .. tostring(data.card_name))
                        elseif name == "on_item_equipped" then
                            bump(seat_or_owner(data.owner, data.unit_id), "equip:" .. tostring(data.item_name))
                        elseif name == "on_free_action_granted" then
                            bump(
                                owner_of(data.unit_id),
                                "grant:" .. tostring(data.source or "?") .. ":" .. tostring(data.action)
                            )
                        end
                    end)
                end
                return fire(name, data, ...)
            end
        end,
    },
    {
        "State",
        "resolve_decision",
        function(resolve)
            return function(choice, ...)
                local d = State.pending_decision
                if U.res and type(d) == "table" then
                    safe(function()
                        count_answer(d, choice)
                    end)
                end
                return resolve(choice, ...)
            end
        end,
    },
    {
        "Actions",
        "_resolve_free_attack",
        function(free)
            return function(uid, tid, atype, opts, cb, ...)
                if U.res then
                    safe(function()
                        bump(owner_of(uid), "free_attack:" .. free_attack_reason(opts))
                    end)
                end
                return free(uid, tid, atype, opts, cb, ...)
            end
        end,
    },
    {
        "Spells",
        "spell_played_reactions",
        function(reactions)
            return function(ctx, on_done, ...)
                local wrapped = on_done
                if U.res and type(on_done) == "function" then
                    wrapped = function(r, ...)
                        safe(function()
                            if type(r) == "table" and r.cancelled then
                                local by = r.by
                                local pk = owner_of(by)
                                    or (type(ctx) == "table" and ctx.player_key == "player1" and "player2")
                                    or "player1"
                                bump(pk, "cancel:" .. tostring(State.units[by] and State.units[by].card_name or by))
                            end
                        end)
                        return on_done(r, ...)
                    end
                end
                return reactions(ctx, wrapped, ...)
            end
        end,
    },
    {
        "Legacies",
        "stones_dominance_check",
        function(check)
            return function(pk, data, ...)
                local p = State.players and State.players[pk]
                local before = p and p.echo
                local out = table.pack(check(pk, data, ...))
                if U.res and p and type(before) == "number" and type(p.echo) == "number" and p.echo > before then
                    bump(pk, "stones_dominance:echo")
                end
                return table.unpack(out, 1, out.n)
            end
        end,
    },
    {
        "Legacies",
        "salvage_heal",
        function(heal)
            return function(pk, uid, ...)
                local out = table.pack(heal(pk, uid, ...))
                if U.res and out[1] == true then
                    bump(pk, "salvage:heal")
                end
                return table.unpack(out, 1, out.n)
            end
        end,
    },
    {
        "Legacies",
        "feverish_discard",
        function(discard)
            return function(pk, card, ...)
                local out = table.pack(discard(pk, card, ...))
                if U.res and out[1] == true then
                    bump(pk, "feverish:discard")
                end
                return table.unpack(out, 1, out.n)
            end
        end,
    },
    {
        "JonruSpells",
        "chimer_grant",
        function(grant)
            return function(pk, uid, mode, ...)
                local out = table.pack(grant(pk, uid, mode, ...))
                if U.res and out[1] == true then
                    bump(pk, "chimer:" .. tostring(mode))
                end
                return table.unpack(out, 1, out.n)
            end
        end,
    },
    {
        "JonruSpells",
        "harvest_find",
        function(find)
            return function(pk, ...)
                local out = table.pack(find(pk, ...))
                if U.res and type(out[1]) == "string" then
                    bump(pk, "harvest:find")
                end
                return table.unpack(out, 1, out.n)
            end
        end,
    },
    {
        "Templates",
        "mill",
        function(mill)
            -- counted from the report (on_done's names, after the physical mirror: a failed take repaired to the
            -- deck is not in it), not from the logical take returned at once
            return function(pk, n, source, on_done, ...)
                local function counted(names)
                    if U.res and type(names) == "table" then
                        safe(function()
                            for _ = 1, #names do
                                bump(pk, "milled:" .. tostring(source))
                            end
                        end)
                    end
                    if on_done then
                        return on_done(names)
                    end
                end
                return mill(pk, n, source, counted, ...)
            end
        end,
    },
    {
        "Templates",
        "echoing_gain",
        function(gain)
            return function(pk, n, card, how, ...)
                local p = State.players and State.players[pk]
                local before = p and p.echo
                local out = table.pack(gain(pk, n, card, how, ...))
                if U.res and p and type(before) == "number" and type(p.echo) == "number" and p.echo > before then
                    bump(pk, "echoing:" .. tostring(how))
                end
                return table.unpack(out, 1, out.n)
            end
        end,
    },
    {
        "ConvokeFallen",
        "deploy_in_place",
        function(deploy)
            return function(spec, ...)
                local out = table.pack(deploy(spec, ...))
                if U.res and type(spec) == "table" then
                    safe(function()
                        local key = out[1] ~= nil and "deploy_in_place:" or "deploy_in_place_failed:"
                        bump(spec.pk, key .. tostring(spec.source))
                    end)
                end
                return table.unpack(out, 1, out.n)
            end
        end,
    },
}

---Wrap every entry point, exactly once: a function already wrapped (by this load or an earlier one) is re-wrapped
---from the function it wraps, so the counts go to this U and never twice.
function U.install()
    local W = wrappers()
    for _, t in ipairs(TARGETS) do
        local mod = rawget(_G, t[1])
        local f = type(mod) == "table" and mod[t[2]] or nil
        -- A wrapper this U made is left in place: a game start must not swap the engine's functions
        -- (policy_stage0 "leaves no wrapper behind" compares them before and after a game).
        if type(f) == "function" and not U._mine[f] then
            local inner = W[f] or f
            local w = t[3](inner)
            W[w] = inner
            U._mine[w] = true
            mod[t[2]] = w
        end
    end
end

---Put back the functions install() wrapped (a test plays the same game without the counters).
function U.uninstall()
    local W = wrappers()
    for _, t in ipairs(TARGETS) do
        local mod = rawget(_G, t[1])
        local f = type(mod) == "table" and mod[t[2]] or nil
        if f and W[f] then
            mod[t[2]] = W[f]
        end
    end
end

---Whether every entry point present is wrapped (once).
---@return boolean
function U.installed()
    local W = wrappers()
    for _, t in ipairs(TARGETS) do
        local mod = rawget(_G, t[1])
        local f = type(mod) == "table" and mod[t[2]] or nil
        if type(f) == "function" and (not W[f] or W[W[f]]) then
            return false
        end
    end
    return true
end

return U
