-- Per-game use counters for the headless harness (Nar'Tak stage 15): what each seat actually played and used,
-- written into the game's result as res.usage = { player1 = { [key] = n }, player2 = { ... } }.
--
-- Harness only: it wraps engine entry points from outside (once per process) and counts while a game is running
-- (U.res set by game.lua's play_one); it never changes an argument or a result. Keys:
--   spell:<card>                 a spell played (on_spell_played: every cast door; a cancelled spell counts too)
--   skill:<skill>                an AP skill used (on_skill_used; Rushdown's charge too), by the unit's owner
--   disruptor_raised             a spell the seat played whose price Disruptor raised (the cast's cost note)
--   grant:<source>:<action>      a free action granted (For Hate's Sake: "ap_action" = its quickened attack-or-charge
--                                on the active enemy, "attack" = its base attack)
--   free_attack:<reason>         an attack made outside the action flow (spellbreaker, bloodboil, overwatch, ...)
--   cancel:<reaction>            a spell cancelled on the spell-played seam (the seat whose reaction cancelled it)
--   answer:<type>:<source>:<a>   a prompt answered (optional_discard: the pick "discard" or "decline";
--                                ability_choice: the option key; cleave_attack: "attack" or "decline")
--   deploy_in_place:<source>     a unit deployed in a defeated unit's place (Triumph: "hand"; Convoke Fallen: "deck")
--   stones_dominance:echo        Stone's Dominance's echo half paid (its draw half is an ability_choice answer)
-- A counter that throws never reaches the game: every count is pcall'd.

local U = {}

---The running game's counters (nil between games).
U.res = nil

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

local function safe(f)
    local ok = pcall(f)
    return ok
end

---Count `decision` answered with `choice` (read before the callback runs).
local function count_answer(d, choice)
    local t = d.type
    local ctx = type(d.context) == "table" and d.context or {}
    local src = tostring(ctx.source or "?")
    if t == "optional_discard" then
        local pick = type(choice) == "table" and choice.card_name or nil
        bump(
            d.player_key,
            "answer:optional_discard:" .. src .. ":" .. (type(pick) == "string" and "discard" or "decline")
        )
    elseif t == "ability_choice" then
        -- the option the engine will take (Templates.ability_choice_key); a unit pick (Spellbreaker's Hunters,
        -- Bloodboil's allies) is counted as "pick", the option flagged decline as "decline"
        local key = Templates.ability_choice_key(ctx.options, choice)
        local word = tostring(key)
        for _, o in ipairs(type(ctx.options) == "table" and ctx.options or {}) do
            if o.key == key then
                word = o.decline and "decline" or (State.units[key] and "pick") or tostring(key)
            end
        end
        bump(d.player_key, "answer:ability_choice:" .. src .. ":" .. word)
    elseif t == "cleave_attack" then
        local a = (choice == "decline" or choice == nil or (type(choice) == "table" and choice.decline)) and "decline"
            or "attack"
        bump(d.player_key, "answer:cleave_attack:" .. src .. ":" .. a)
    end
end

---Wrap the entry points (once per process; a second call is a no-op).
function U.install()
    if U._installed then
        return
    end
    U._installed = true

    local fire = Events.fire
    Events.fire = function(name, data, ...)
        if U.res and type(data) == "table" then
            safe(function()
                if name == "on_spell_played" then
                    bump(data.player_key, "spell:" .. tostring(data.card_name))
                    if type(data.cost_note) == "string" and data.cost_note:find("Disruptor", 1, true) then
                        bump(data.player_key, "disruptor_raised")
                    end
                elseif name == "on_skill_used" then
                    bump(owner_of(data.unit_id), "skill:" .. tostring(data.skill_name))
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

    local resolve = State.resolve_decision
    State.resolve_decision = function(choice, ...)
        local d = State.pending_decision
        if U.res and type(d) == "table" then
            safe(function()
                count_answer(d, choice)
            end)
        end
        return resolve(choice, ...)
    end

    local free = Actions._resolve_free_attack
    Actions._resolve_free_attack = function(uid, tid, atype, opts, cb, ...)
        if U.res then
            safe(function()
                local reason = type(opts) == "table" and type(opts.roll) == "table" and opts.roll.reason or "other"
                bump(owner_of(uid), "free_attack:" .. tostring(reason))
            end)
        end
        return free(uid, tid, atype, opts, cb, ...)
    end

    local reactions = Spells.spell_played_reactions
    Spells.spell_played_reactions = function(ctx, on_done, ...)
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

    if Legacies and Legacies.stones_dominance_check then
        local check = Legacies.stones_dominance_check
        Legacies.stones_dominance_check = function(pk, data, ...)
            local p = State.players and State.players[pk]
            local before = p and p.echo
            -- (it returns nothing)
            check(pk, data, ...)
            if U.res and p and type(before) == "number" and type(p.echo) == "number" and p.echo > before then
                bump(pk, "stones_dominance:echo")
            end
        end
    end

    if ConvokeFallen and ConvokeFallen.deploy_in_place then
        local deploy = ConvokeFallen.deploy_in_place
        ConvokeFallen.deploy_in_place = function(spec, ...)
            if U.res and type(spec) == "table" then
                safe(function()
                    bump(spec.pk, "deploy_in_place:" .. tostring(spec.source))
                end)
            end
            return deploy(spec, ...)
        end
    end
end

return U
