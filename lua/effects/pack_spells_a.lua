-- S78 (D-3 batch 4, builder P1): six v14.2.2 Reinforcement Pack channels that
-- were data-only `effect = "unimplemented"` stubs from S34 until S78. The stubs
-- were deleted from spells.lua's pack block at the S78 merge, so each def here
-- is the card's ONLY definition in Spells.DEFINITIONS; its resolver is
-- registered in Spells._resolvers. Loaded after effects/spells.lua and
-- effects/spells_swift.lua (lua/_build_order.txt).
--
-- Delegated rulings (the session owner, S78):
--   LD-a / LD-b  Liastrum Decimation -- the caster picks X (>= 1) in a number
--                slot; the cast's echo cost IS X, then every normal modifier
--                (Arcane, Spell Focus, Catalyst) applies to that cost; the
--                DAMAGE is the chosen X (X+2 at X >= 6), never the price paid.
--   TC-a         Twisted Charity -- any side, "refreshed" = not exhausted; heal
--                to max_health through the normal heal path; exhaust it when
--                the health ACTUALLY recovered is >= 5.
--   HA-a         Horrific Archery -- 2 spell damage, then +6 RNG for the current
--                activation if the unit is still on the table (Forced March's
--                `damage_and_buff` shape; a printed-null RNG cannot be raised,
--                Combat.effective_stat).
--   RP-a         Raptor's Lift -- an ally the caster owns: +3 SPD and Flying for
--                the current activation (a temporary grant, revoked at its end).
--   YR-a         Ymirian Rage -- 5 spell damage; if the unit survives, the
--                caster's chosen equipped relic goes to the BOTTOM of the relic
--                deck (no mastery, no husk) and the unit then equips the TOP one.
--   CK-a         Crackling Trap -- a husk, then any units rim-to-rim within 3"
--                of it, friend or foe; 4 spell damage to each, in unit-id order.
--                (S78 F1: renamed from "KT-a" to match the code's CT_ prefix
--                family; not "CT-a", which is S77's Catalyst-at-the-Transmuter
--                stacking ruling.)

PackSpellsA = {}

-- The damage context every spell resolver hands Combat (spells.lua's file-local
-- `_spell_ctx`, restated: `source = "spell"` is what Combat records on the cast
-- frame and what absorb / immunity windows read).
local SPELL_CTX = { source = "spell" }

-- =========================================================
-- Liastrum Decimation (LD-a / LD-b)
-- =========================================================

PackSpellsA.LD = "Liastrum Decimation"
-- The X the damage jumps at (LD-b) and the bonus it then adds.
PackSpellsA.LD_THRESHOLD = 6
PackSpellsA.LD_BONUS = 2
-- A finite upper bound for the affordability search: no seat holds anywhere
-- near this much echo, and the number slot needs a finite range (phases.lua
-- refuses a math.huge bound by name).
PackSpellsA.LD_X_CAP = 60

---The damage a chosen X deals (LD-b): X, or X + 2 when X is 6 or greater.
---@param x integer
---@return integer
function PackSpellsA.ld_damage(x)
    if x >= PackSpellsA.LD_THRESHOLD then
        return x + PackSpellsA.LD_BONUS
    end
    return x
end

---The largest X `pk` can pay for right now (LD-a): the X whose price --
---`Spells.get_echo_cost` at that X, so Arcane and Spell Focus apply -- passes
---`Spells.cast_cost_affordable` (echo, the Soul Sacrifice bearer, either after
---every Catalyst on offer). 0 when not even X = 1 is affordable.
---
---The scoped free-cast flag is lowered for the read and put back
---unconditionally (Liastrum Transmuter's `discounted_cost` precedent,
---legacies.lua): under a free cast every X prices at 0, and the range would
---run to the search cap. So a FULLY free cast of this spell (Spell Recall, Echo
---of Sarstan; since S125 NOT Chaotic Impulse, which pays echo) offers the X the caster could have paid at full
---price, and pays nothing -- see the S78 phase log.
---S199 fix round (builder's ruling: a spell played for free is not affected by
---Disruptor at all, its X range included): that full price is read WITHOUT the
---Disruptor surcharge when the lowered flag made the cast free for `pk`; a
---paid cast's range still pays it (X + N).
---
---S78 F1 (ruling LD-c): `discount` is a door that charges a REDUCED price for
---the X chosen -- Liastrum Transmuter's "costs 2 fewer echo", which charges
---max(0, price(X) - 2) and then offers Catalyst on that (echo only: the door has
---no Soul Sacrifice route). With a discount the range is every X whose
---discounted price the seat's echo covers after every Catalyst on offer.
---@param pk string
---@param discount? number the door's reduction off price(X) (nil/0: none)
---@return integer
function PackSpellsA.ld_max_x(pk, discount)
    discount = (type(discount) == "number" and discount > 0) and discount or nil
    local act = State.current_activation
    local saved_free = act and act._free_next_spell
    if act then
        act._free_next_spell = nil
    end
    local free = saved_free == true or (saved_free ~= nil and saved_free == pk)
    local price_opts = free and { no_disruptor = true } or nil
    local best = 0
    pcall(function()
        local p = State.players[pk]
        local echo = (p and p.echo) or 0
        for x = 1, PackSpellsA.LD_X_CAP do
            local price = Spells.get_echo_cost(pk, PackSpellsA.LD, x, price_opts)
            if discount then
                -- S204 fix round (F3): the discount is Liastrum Transmuter's,
                -- a door that never asks a bot seat (`bot_ask` false).
                local low =
                    Spells.catalyst_min_cost(pk, math.max(0, price - discount), PackSpellsA.LD, { bot_ask = false })
                if echo < low then
                    break
                end
            elseif not Spells.cast_cost_affordable(pk, price, PackSpellsA.LD) then
                break
            end
            best = x
        end
    end)
    if act then
        act._free_next_spell = saved_free
    end
    return best
end

Spells.DEFINITIONS[PackSpellsA.LD] = {
    spell_type = "channel",
    -- CARD_DB prints "X". The def's number is the PRINTED cost the cast frame
    -- records (Spells.printed_cost); the CHARGED cost is the chosen X
    -- (`x_cost`, Spells.get_echo_cost).
    echo_cost = 0,
    x_cost = true,
    x_index = 2,
    effect = "liastrum_decimation",
    target_slots = {
        { kind = "unit", filter = "enemies", prompt = "Liastrum Decimation — deal X damage to which enemy?" },
        {
            kind = "number",
            min = 1,
            -- Only the X values the caster can afford (LD-a). A 0 max reads as
            -- "No legal amount" at raise -- unreachable from the seat, since
            -- can_play_spell already refused a cast X = 1 cannot cover.
            -- S78 F1 (LD-c): a discounting door (Liastrum Transmuter) hands
            -- its reduction in as `trigger_context.x_price_discount`, so the
            -- range runs to the largest X its DISCOUNTED price covers.
            max = function(_answers, _per_slot, trigger_context, pk)
                local discount = type(trigger_context) == "table" and trigger_context.x_price_discount or nil
                return PackSpellsA.ld_max_x(pk, discount)
            end,
            prompt = "Liastrum Decimation — choose X (X echo; 6 or more deals X+2)",
        },
    },
}

-- [1] the enemy, [2] X. The X slot is never a unit id, so the all-or-nothing
-- filing is inert armour for the one unit answer (the multi-slot fence in
-- spec/effects/spells_spec.lua demands a filing).
Spells.ANCHOR_TARGET_EFFECTS.liastrum_decimation = true

Spells._resolvers["liastrum_decimation"] = function(def, targets, _player_key, resolver_done)
    local target_id = targets[1]
    local x = Spells.x_of(def, targets)
    local unit = type(target_id) == "string" and State.units[target_id] or nil
    if not (unit and x) then
        return
    end
    Combat.apply_damage_seq({ target_id }, PackSpellsA.ld_damage(x), SPELL_CTX, nil, resolver_done)
    return true
end

-- =========================================================
-- Twisted Charity (TC-a)
-- =========================================================

PackSpellsA.TC = "Twisted Charity"
-- "If it recovered 5 or more health this way, exhaust that unit."
PackSpellsA.TC_EXHAUST_AT = 5

---"refreshed": on the table and not exhausted.
---@param uid string
---@return boolean
local function _refreshed(uid)
    local u = State.units[uid]
    return u ~= nil and u.exhausted ~= true
end

Spells.DEFINITIONS[PackSpellsA.TC] = {
    spell_type = "channel",
    echo_cost = 3,
    effect = "twisted_charity",
    target_filter = "any_unit",
    card_type_exclude = "seeker",
    candidate_filter = function(uid)
        return _refreshed(uid)
    end,
}

Spells._resolvers["twisted_charity"] = function(_def, targets)
    local uid = targets[1]
    local unit = type(uid) == "string" and State.units[uid] or nil
    if not unit then
        return
    end
    -- Re-read at resolution: a scripted array, or a unit exhausted / swapped
    -- since the pick, gets nothing.
    local card = CARD_DB and CARD_DB[unit.card_name]
    if (card and card.card_type == "seeker") or not _refreshed(uid) then
        return
    end
    local before = tonumber(unit.health) or 0
    local missing = (tonumber(unit.max_health) or 0) - before
    if missing <= 0 then
        return
    end
    -- The normal heal path: on_heal_amount (anything that blocks or boosts a
    -- heal) and the max_health cap both apply; the cast frame records it.
    Combat.recover_health(uid, missing, SPELL_CTX)
    local recovered = (tonumber(unit.health) or 0) - before
    if recovered >= PackSpellsA.TC_EXHAUST_AT and State.units[uid] then
        unit.exhausted = true
        -- The HUD "Activated" mark, never a tipped standee (exhaust_target's
        -- convention, spells.lua). S78 F1: through the guarded public helper
        -- (nil-safe HudCompat / getObjectFromGUID, pcall'd) -- the inline call
        -- it replaces had neither guard.
        if unit.guid and Spells._sync_claimed_standee_hud then
            Spells._sync_claimed_standee_hud(unit.guid, true)
        end
        if printToAll then
            printToAll(
                "[Twisted Charity] "
                    .. tostring(unit.card_name)
                    .. " recovered "
                    .. recovered
                    .. " health and is exhausted.",
                { r = 0.8, g = 0.7, b = 1 }
            )
        end
    end
end

-- =========================================================
-- Horrific Archery (HA-a)
-- =========================================================

-- "Deal 2 damage to a unit. During this activation, it gets +6 RNG." --
-- Forced March's shape exactly (the `damage_and_buff` resolver and its
-- activation-effect record, which a reload rehydrates): the buff is armed only
-- when the unit survived the damage, and a printed-null RNG reads 0 whatever
-- the pipeline holds (Combat.effective_stat, S53 CA-29), so no ranged profile
-- appears on a unit that prints none.
Spells.DEFINITIONS["Horrific Archery"] = {
    spell_type = "channel",
    echo_cost = 2,
    effect = "damage_and_buff",
    damage = 2,
    buff_stat = "rng",
    buff_value = 6,
    target_filter = "any_unit",
}

-- =========================================================
-- Raptor's Lift (RP-a)
-- =========================================================

PackSpellsA.RL = "Raptor's Lift"
PackSpellsA.RL_SPD = 3

---The `granted_by` id of the Flying this spell grants `uid`. One per unit, so
---a second cast on the same unit is the same grant (grant_skill dedupes it).
---@param uid string
---@return string
function PackSpellsA.rl_source(uid)
    return "spell:Raptor's Lift:Flying:" .. tostring(uid)
end

Spells.DEFINITIONS[PackSpellsA.RL] = {
    spell_type = "channel",
    echo_cost = 1,
    effect = "raptors_lift",
    target_filter = "owned_allies",
}

-- The Flying half's record (Spells.arm_activation_effect): data = { target_id,
-- temp_source } -- plain strings. The grant itself lives in the serialized
-- unit.skills (EffectRegistry.grant_skill, rebuilt by rehydrate_after_load);
-- the record owns only the UNGRANT, at activation end -- Soul Tethering's
-- shape (legacies.lua), including the abandon hook for every route that ends
-- an activation without on_activation_end, and for a reload with none live.
Spells._effect_base_sid["raptors_lift_flying"] = function(d)
    return tostring(d.temp_source) .. ":cleanup"
end
Spells._effect_builders["raptors_lift_flying"] = function(rec)
    local d = rec.data
    if type(d.target_id) ~= "string" or type(d.temp_source) ~= "string" then
        error("raptors_lift_flying record without target_id / temp_source")
    end
    Events.on("on_activation_end", function()
        EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
    end, {
        source_id = rec.sid,
        priority = 3,
    })
end
Spells._effect_abandon["raptors_lift_flying"] = function(rec)
    local d = rec.data or {}
    if type(d.target_id) == "string" and type(d.temp_source) == "string" then
        EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
    end
end

Spells._resolvers["raptors_lift"] = function(_def, targets, player_key)
    local uid = targets[1]
    local unit = type(uid) == "string" and State.units[uid] or nil
    if not unit or unit.owner ~= player_key then
        return
    end
    -- +3 SPD: the damage_and_buff record (named after the spell, so a second
    -- cast on one unit applies once -- S66 G1). A unit with no numeric SPD
    -- reads 0 whatever the pipeline adds (Combat.effective_stat), so it gets
    -- Flying only.
    Spells.arm_activation_effect("damage_and_buff", {
        target_id = uid,
        buff_stat = "spd",
        buff_value = PackSpellsA.RL_SPD,
        spell_name = PackSpellsA.RL,
    })
    local source = PackSpellsA.rl_source(uid)
    EffectRegistry.grant_skill(uid, {
        skill_name = "Flying",
        source_id = source,
        level = 1,
        source_type = "granted",
        owner = unit.owner,
    })
    Spells.arm_activation_effect("raptors_lift_flying", { target_id = uid, temp_source = source })
end

-- =========================================================
-- Ymirian Rage (YR-a)
-- =========================================================

PackSpellsA.YR = "Ymirian Rage"
PackSpellsA.YR_DAMAGE = 5
-- The relic slot's "return nothing" answer (a skipped slot's placeholder too).
PackSpellsA.YR_KEEP = ""

---The relics `uid` has equipped, in attachment order: { { index, name } }.
---@param uid string|nil
---@return table[]
function PackSpellsA.equipped_relics(uid)
    local out = {}
    local unit = type(uid) == "string" and State.units[uid] or nil
    for i, name in ipairs(unit and unit.attachments or {}) do
        local card = CARD_DB and CARD_DB[name]
        if card and card.card_type == "relic" then
            table.insert(out, { index = i, name = name })
        end
    end
    return out
end

Spells.DEFINITIONS[PackSpellsA.YR] = {
    spell_type = "channel",
    echo_cost = 3,
    effect = "ymirian_rage",
    target_slots = {
        { kind = "unit", filter = "any_unit", prompt = "Ymirian Rage — deal 5 damage to which unit?" },
        {
            -- "Return ANY of its equipped relics": the caster's choice, asked
            -- with the cast (the walk never prompts mid-resolution). A unit
            -- holds at most one relic (equip_attachment's relic slot), so the
            -- choice is that relic or none; skipped outright -- no prompt --
            -- when it has none, contributing the "" placeholder.
            kind = "mode",
            skip = function(answers)
                return #PackSpellsA.equipped_relics(answers[1]) == 0
            end,
            skip_value = PackSpellsA.YR_KEEP,
            options = function(answers)
                local opts = {}
                for _, r in ipairs(PackSpellsA.equipped_relics(answers[1])) do
                    table.insert(opts, {
                        value = r.name,
                        label = "Return " .. r.name .. " (it then equips the top relic)",
                    })
                end
                table.insert(opts, { value = PackSpellsA.YR_KEEP, label = "Return no relic" })
                return opts
            end,
            prompt = "Ymirian Rage — return its relic to the bottom of the relic deck?",
        },
    },
}

-- [1] the unit, [2] a relic NAME or "" -- an immunity compaction that dropped
-- [1] would leave a bare name where the unit belongs.
Spells.ANCHOR_TARGET_EFFECTS.ymirian_rage = true

---Return `name` (equipped at `index`) to the bottom of the relic deck and equip
---the top one (YR-a). No mastery moves and no husk is made: both halves are a
---`transfer` (Everkeep Reliquary's swap, Phases._prompt_relic_swap, is the
---precedent), and equip_attachment awards nothing for a relic. Physical cards
---as the swap moves them: the new card under the unit, then the old one to the
---deck bottom. Returns the relic now equipped, or nil when nothing changed.
---@param uid string
---@param index integer
---@param name string
---@return string|nil
function PackSpellsA.swap_relic(uid, index, name)
    local unit = State.units[uid]
    local old_guid = unit and unit.relic_card_guid
    local ok, removed_guid = EffectRegistry.unequip_attachment_at(uid, index, name, { reason = "transfer" })
    if not ok then
        return nil
    end
    old_guid = removed_guid or old_guid
    unit.relic_card_guid = nil
    table.insert(State.relic_deck, name)
    local drawn = Endgame.draw_from_relic_deck()
    -- The deck held nothing else: the relic just returned is the top card, so
    -- the unit claims it back and its card never moves.
    local same_card = drawn == name and #State.relic_deck == 0
    local equipped = drawn ~= nil
        and EffectRegistry.equip_attachment(uid, drawn, same_card and old_guid or nil, { reason = "transfer" })
    if not equipped then
        -- Unreachable while the unit could hold the relic it just gave up;
        -- the drawn card goes back on top rather than out of the game.
        if drawn then
            table.insert(State.relic_deck, 1, drawn)
        end
        if printToAll then
            printToAll(
                "[Ymirian Rage] " .. tostring(unit.card_name) .. " could not equip a relic from the relic deck.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        if Bridge and Bridge.return_relic_to_deck and old_guid and old_guid ~= "" then
            Bridge.return_relic_to_deck(old_guid)
        end
        return nil
    end
    if same_card then
        unit.relic_card_guid = old_guid
    elseif Bridge then
        if Bridge.draw_relic_to_unit then
            Bridge.draw_relic_to_unit(uid)
        end
        if Bridge.return_relic_to_deck and old_guid and old_guid ~= "" then
            Bridge.return_relic_to_deck(old_guid)
        end
    end
    if printToAll then
        printToAll(
            "[Ymirian Rage] "
                .. tostring(unit.card_name)
                .. " returned "
                .. name
                .. " to the bottom of the relic deck and equips "
                .. tostring(drawn)
                .. ".",
            { r = 0.6, g = 0.8, b = 1 }
        )
    end
    return drawn
end

Spells._resolvers["ymirian_rage"] = function(_def, targets, _player_key, resolver_done)
    local uid = targets[1]
    if type(uid) ~= "string" or not State.units[uid] then
        return
    end
    local choice = targets[2]
    local function after_damage()
        -- Only a unit still on the table (YR-a): a defeated one's relic went
        -- the normal defeat way (husk, relic deck), and a unit mid-defeat is
        -- not "still on the table" either.
        local unit = State.units[uid]
        -- S131 (item 1): the return and the claim are ONE step ("Return any of
        -- its equipped relics ... If you do, that unit claims and equips a
        -- relic from the top"), so the health a returned Everlasting Heart
        -- takes with it (RB p27 "Health: ... [HP] minus the damage they have
        -- suffered") is judged when the swap is done, and the spell's tail
        -- runs from that defeat's completion. Before this the unit was
        -- defeated between the two halves and the drawn relic went back on top.
        EffectRegistry.hold_hp_defeats()
        if unit and not unit._defeating and type(choice) == "string" and choice ~= PackSpellsA.YR_KEEP then
            for _, r in ipairs(PackSpellsA.equipped_relics(uid)) do
                if r.name == choice then
                    PackSpellsA.swap_relic(uid, r.index, r.name)
                    break
                end
            end
        end
        EffectRegistry.release_hp_defeats(resolver_done)
    end
    Combat.apply_damage_seq({ uid }, PackSpellsA.YR_DAMAGE, SPELL_CTX, nil, after_damage)
    return true
end

-- =========================================================
-- Crackling Trap (CK-a)
-- =========================================================

PackSpellsA.CT = "Crackling Trap"
PackSpellsA.CT_RANGE_INCHES = 3
PackSpellsA.CT_DAMAGE = 4

---The husks on the table, sorted by id.
---@return string[]
function PackSpellsA.active_husks()
    local out = {}
    for hid, h in pairs(State.husks or {}) do
        if type(h) == "table" and h.active and h.position then
            table.insert(out, hid)
        end
    end
    table.sort(out)
    return out
end

---Is `uid` within 3" of husk `hid`, rim to rim? The husk claim halo's reading
---(Endgame's `_unit_nearby_husk`): the husk base is Placement.HUSK_BASE_RADIUS,
---the unit's through Movement.base_radius_of.
---@param uid string
---@param hid any
---@return boolean
function PackSpellsA.ct_in_range(uid, hid)
    local husk = type(hid) == "string" and State.husks and State.husks[hid] or nil
    if not (husk and husk.active and husk.position and State.units[uid]) then
        return false
    end
    local husk_radius = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
    return Movement.is_within_position(uid, husk.position, PackSpellsA.CT_RANGE_INCHES, husk_radius)
end

---The units in range of husk `hid`, sorted by id.
---@param hid any
---@return string[]
function PackSpellsA.ct_victims(hid)
    local out = {}
    for uid in pairs(State.units) do
        if PackSpellsA.ct_in_range(uid, hid) then
            table.insert(out, uid)
        end
    end
    table.sort(out)
    return out
end

---A husk's button label: its place in the id order and who stands in range.
---@param hid string
---@return string
local function _husk_label(hid)
    local names = {}
    for _, uid in ipairs(PackSpellsA.ct_victims(hid)) do
        table.insert(names, tostring(State.units[uid].card_name))
    end
    local who = (#names > 0) and table.concat(names, ", ") or "no units in range"
    local short = (tostring(hid):gsub("^husk_", ""))
    return "Husk " .. short .. " — " .. who
end

Spells.DEFINITIONS[PackSpellsA.CT] = {
    spell_type = "channel",
    echo_cost = 4,
    effect = "crackling_trap",
    target_slots = {
        {
            kind = "mode",
            options = function()
                local opts = {}
                for _, hid in ipairs(PackSpellsA.active_husks()) do
                    table.insert(opts, { value = hid, label = _husk_label(hid) })
                end
                return opts
            end,
            prompt = "Crackling Trap — choose a husk",
        },
        {
            -- "any number of units": up to every unit in range, friend or foe.
            -- Optional, so a husk nobody stands near still casts (a legal, if
            -- empty, choice); the seat's multi-pick needs at least one click.
            kind = "unit",
            filter = "any_unit",
            optional = true,
            candidate_filter = function(uid, answers)
                return answers ~= nil and PackSpellsA.ct_in_range(uid, answers[1])
            end,
            max_targets = function(answers)
                return #PackSpellsA.ct_victims(answers and answers[1])
            end,
            prompt = "Crackling Trap — deal 4 damage to which units within 3 inches?",
        },
    },
}

Spells._resolvers["crackling_trap"] = function(_def, targets, _player_key, resolver_done)
    local hid = targets[1]
    -- Re-read at resolution: each victim still on the table and still within
    -- 3" of a husk still there, once each, in unit-id order (a stable order,
    -- whatever order the seat clicked them in).
    local seen = {}
    local list = {}
    for i = 2, #targets do
        local uid = targets[i]
        if type(uid) == "string" and not seen[uid] and PackSpellsA.ct_in_range(uid, hid) then
            seen[uid] = true
            table.insert(list, uid)
        end
    end
    if #list == 0 then
        return
    end
    table.sort(list)
    -- One at a time with the defeat check after each (multi_damage's shape):
    -- a later victim's Persist / Protection prompt waits for the earlier one.
    Combat.apply_damage_seq(list, PackSpellsA.CT_DAMAGE, SPELL_CTX, nil, resolver_done)
    return true
end
