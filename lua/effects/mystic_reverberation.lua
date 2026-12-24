-- Mystic Reverberation (Kar-Mamok, the liena precon's seeker). S73, register
-- RP-11; contract mr-contract.md; owner rulings R1-R3.
--
--   "While this unit is exhausted, whenever you resolve a basic or elite spell
--   that affects this unit, you may repeat its effects on another unit within
--   6 inches."
--
-- ONE engine-wide `on_spell_resolved` listener, not one per bearer: it scans
-- the caster's units for bearers at each resolution. Nothing is registered per
-- unit, so a defeated Kar-Mamok leaks no handler (register row RP-8's class)
-- and a reload needs nothing re-armed per unit. Registered at module load (so
-- the pristine-events snapshot carries it), by `EffectRegistry.reset()` (the
-- harness's s21_env wipes the bus and calls it) and by
-- `EffectRegistry.rehydrate_after_load()`; idempotent (offs its own id first).
--
-- THE GATE, per bearer, at the listener (R2: "exhausted" is read when the spell
-- RESOLVES, after its effect landed -- a Second Wind that refreshed the bearer
-- cannot reverberate):
--   * the caster (`data.player_key`) owns the bearer ("you resolve");
--   * the spell is basic or elite: it has a CLASS row (fence F1);
--   * not `cancelled`;
--   * the bearer is on the board, health > 0, not `_defeating`, `exhausted`;
--   * the spell AFFECTED it: the bearer's id sits in `dispatched_targets` (the
--     array exactly as handed to the resolver -- POST Spell Immunity, so a
--     voided cast, which dispatches {}, never qualifies; found BY VALUE, never
--     by the declared index, because a flat victim list is compacted), or the
--     spell STRUCK it (`affected[bearer].requested_damage > 0`, an AoE / pass-
--     over victim -- even a hit absorbed to 0: the request is recorded at entry);
--   * at least one LEGAL substitute (R1) within 6" rim-to-rim;
--   * the replayed spell's own `timing.filter` still holds for its trigger
--     (S73 F2: Arcane Mirroring needs the actor's activation live);
--   * not a refused spell (R3): those print one chat line and raise nothing.
--
-- THE CLASS DISPATCH (`MysticReverberation.CLASS`, every basic / elite
-- `Spells.DEFINITIONS` row in exactly one class, fenced by
-- spec/s73_mystic_reverberation_spec.lua F1):
--   swap    -- the bearer's slot is the spell's only unit answer: the
--              substitute takes it, `Spells.replay_effect`.
--   rewalk  -- a multi-slot spell whose effect on the bearer IS the spell
--              (Trial of Stone's attacker, Trample Through's mover,
--              Telekinesis's placed unit, Rebounding Throw's thrower): the
--              substitute is FIXED into the bearer's slot, every other unit
--              answer is FIXED to the original (re-validated by its own filter
--              against the substitute -- Trial of Stone's defender), and every
--              position / item slot is RE-ASKED (Trample Through's destination,
--              Rebounding Throw's item) -- `Phases._walk_target_slots`
--              opts.fixed. The five rewalk defs' slots are unit / position /
--              item only (fence: spec/s73_f2_fixes_spec.lua F-D3); a mode or
--              context slot would be FIXED too (FIXED_KINDS), a card-name slot
--              re-asked -- no shipped rewalk def has either since the part
--              spells (Dilemma of Fate's mode, Consume Carcass's card) left.
--   part    -- S73 fix round, OWNER RULING: a multi-part spell repeats ONLY
--              the bearer's part ("repeat its effects on another unit" = only
--              the part Kar-Mamok was in). Ravenous Swarm (the ally's 2, never a
--              second 4 on the enemy), Consume Carcass (the 3 healed, never a
--              second banish), Dilemma of Fate (the heal). The substitute must
--              be a legal answer for the bearer's slot (R1); the amount is the
--              spell's PRINTED one (owner ruling: the effect applied afresh --
--              a capped or absorbed bearer still reverberates in full; the
--              substitute's own cap / mitigation applies), dealt / healed
--              through `Spells.replay_effect` opts.atom.
--   aoe     -- the bearer is the anchor (Heartstab Blast's centre): as swap;
--              the bearer is a VICTIM (struck by it, even if mitigated to 0):
--              the spell's PRINTED per-victim damage is dealt to the
--              substitute (the replay atom: the async damage arm, then
--              process_defeat). Being the CENTRE is his part (owner ruling),
--              so the anchor case repeats the whole blast.
--   mirror  -- Arcane Mirroring: as swap, with the stashed `trigger_context`.
--   refused -- R3: "[Mystic Reverberation] <spell> cannot be reverberated".
--   no_unit -- affects no unit itself (card / player / roll / spell targets),
--              a wrapper whose NESTED cast emits its own resolution (Spell
--              Plunder), or unit slots whose SIDE no bearer can sit on (an
--              enemies-only slot: a bearer is always the caster's own unit).
--              (S78 F1: "an unimplemented card" dropped -- no def is one.)
--              🔴 S78 F2 (ruling MR-g): never "no bearer can hold this slot"
--              by RANK or card type. Soul Mimicry lets ANY ally -- a basic or
--              elite, a Fallen, a non-Seeker -- copy Mystic Reverberation, so
--              the only unreachability a class may rest on is the side. Fenced
--              by spec/s73_mystic_reverberation_spec.lua F4.
-- A bearer that was only a VICTIM of a swap / rewalk / mirror spell (Trample
-- Through's pass-over damage) takes the aoe victim path too.
--
-- The replay is NOT a cast (`Spells.replay_effect`): no echo, no
-- on_spell_played, no counter window, no on_spell_resolved (so no Essence
-- Burst / Dreadful Command / Mystic Reverberation chain off it); Spell
-- Immunity on the substitute DOES apply. It repeats the effects ON A UNIT: a
-- resolver's PLAYER-level clause (Resonant Guard's echo gain, Gift of Flesh's)
-- asks `Spells.is_replaying()` and does not run again (S73 F2, owner ruling).
-- The prompt rides the drain's
-- `continuations` and holds it open until the replay's `done` (G35): the
-- cast's discard tail -- and, under a nested cast, the outer frame's pop --
-- waits for it.

MysticReverberation = {}

MysticReverberation.SKILL = "Mystic Reverberation"
MysticReverberation.SOURCE_ID = "skill:Mystic Reverberation"
MysticReverberation.RANGE_INCHES = 6

---@type table<string, string>
MysticReverberation.CLASS = {
    -- swap (Class 1)
    ["Adrenaline Rush"] = "swap",
    ["Brutal Outburst"] = "swap",
    ["Dark Bindings"] = "swap", -- enemies only: never the bearer's own cast on it
    ["Diehard"] = "swap",
    ["Forced March"] = "swap",
    ["Gift of Flesh"] = "swap", -- refuses a seeker: never Kar-Mamok, but a Soul Mimicry copy of his skill can hold it
    ["Healing Light"] = "swap",
    ["Liastrum Discharge"] = "swap", -- enemies only
    ["Liastrum Stride"] = "swap",
    ["Mend the Dead"] = "swap", -- Fallen only: never Kar-Mamok, but a Fallen Soul Mimicry bearer can hold it
    ["Resonant Guard"] = "swap",
    ["Rites of Might"] = "swap",
    ["Second Wind"] = "swap",
    ["Twin Flames"] = "swap", -- enemies only
    ["Valorous Command"] = "swap",
    ["Ward of Valcaris"] = "swap",
    ["Writhing Pain"] = "swap", -- enemies only
    -- rewalk (Class 2): the effect on the bearer IS the spell
    ["Rebounding Throw"] = "rewalk",
    ["Shatter"] = "rewalk", -- enemies only: no bearer can be its target (a bearer is the caster's own)
    ["Telekinesis"] = "rewalk",
    ["Trample Through"] = "rewalk",
    ["Trial of Stone"] = "rewalk",
    -- part (Class 2, owner ruling): only the bearer's part repeats
    ["Consume Carcass"] = "part",
    ["Dilemma of Fate"] = "part", -- heal mode (the damage mode names enemies only)
    ["Ravenous Swarm"] = "part",
    -- aoe (Class 3)
    ["Corpse Explosion"] = "aoe",
    ["Heartstab Blast"] = "aoe",
    ["Nature's Wrath"] = "aoe",
    -- mirror (Class 4)
    ["Arcane Mirroring"] = "mirror",
    -- refused (R3)
    ["Answer the Call"] = "refused",
    ["Barter"] = "refused",
    ["Call to Arms"] = "refused",
    ["Disembody"] = "refused",
    ["Price of Devotion"] = "refused",
    ["Rush of Salvation"] = "refused",
    ["Shifting Winds"] = "refused",
    ["Somber Surrender"] = "refused",
    -- S78: a two-ally relation (one ally has ANOTHER's abilities instead of its
    -- own) with no single "repeat on another unit"; a bearer in slot 1 has its
    -- own Mystic Reverberation suppressed by the very effect.
    ["Soul Mimicry"] = "refused",
    -- S78 F2 (ruling MR-g): was no_unit "because slot 1 is basic/elite only
    -- and no bearer (legendary) can hold it" -- false since Soul Mimicry lets a
    -- basic / elite ally copy Mystic Reverberation. Classed by its SHAPE, as
    -- Barter and Somber Surrender are: an owned-ally unit slot whose effect is
    -- the ally's own banishment, bundled with card moves (a unit back from the
    -- discard, a Spirit deployed in its place). There is no single "repeat on
    -- another unit" that leaves the substitute a LEGAL answer (S73 "legal
    -- target only") without re-running the card moves, so the conservative
    -- reading is R3: refused. (In play the banished bearer is off the board by
    -- resolution, so the listener's on-board gate stops it before this row is
    -- read; the class is what a future ruling or replay path would see.)
    ["Deadly Bargain"] = "refused",
    -- no_unit (Class 5)
    ["Back for More"] = "no_unit",
    ["Brewing Fate"] = "no_unit", -- a roll, not a unit
    ["Chaotic Bargain"] = "no_unit",
    ["Convoke"] = "no_unit",
    ["Curse of Lethargy"] = "no_unit", -- the enemy actor
    ["Death Undone"] = "no_unit",
    ["Dimension Breach"] = "no_unit",
    ["Drown in Oblivion"] = "no_unit",
    ["Fortune's Favor"] = "no_unit", -- a roll, not a unit
    ["Hunter's Sense"] = "no_unit",
    ["Mind Harvest"] = "no_unit",
    ["Neutralizing Ward"] = "no_unit", -- targets a spell
    ["Retribution"] = "no_unit", -- the enemy attacker
    ["Reversion"] = "no_unit", -- targets a spell
    ["Rewrite Destiny"] = "no_unit",
    ["Seize the Initiative"] = "no_unit",
    -- S78 (pack_spells_b.lua): both are a player's cards, never a unit --
    -- Salvage mills and returns a card, Demand Confession reveals and discards
    -- hand cards. (Triumvirate Liturgy and Choice of Malady are UNIQUE: no row.)
    ["Demand Confession"] = "no_unit",
    ["Salvage"] = "no_unit",
    ["Landshift"] = "no_unit", -- S78: targets a husk, never a unit
    ["Spell Plunder"] = "no_unit", -- DELEGATING: the nested cast resolves (and reverberates) on its own
    -- S78 (pack_spells_a.lua): the pack channels P1 built. (Liastrum Decimation
    -- and Ymirian Rage are UNIQUE: no row.)
    -- S288 (December 2026 FAQ p49, MYSTIC REVERBERATION + CRACKLING TRAP): "Q: If I play this spell while a unit
    -- with the Mystic Reverberation ability (such as Kar-Mamok) is exhausted, can I deal damage to another unit
    -- within 6"? A: No." Was "aoe" (a struck bearer repeated the 4 on a substitute). Only this card: the other aoe
    -- rows (Corpse Explosion, Heartstab Blast, Nature's Wrath) are not named by the entry and keep their class.
    -- Its unit answers are still VICTIMS (VICTIM_SLOTS), so a struck bearer reads the refusal line.
    ["Crackling Trap"] = "refused",
    ["Horrific Archery"] = "swap", -- Forced March's shape (2 damage, +6 RNG)
    ["Raptor's Lift"] = "swap", -- owned allies only
    -- S78 F1 (F-5): non-Seeker and refreshed -- never Kar-Mamok himself, but a
    -- non-Seeker ally that copied his Mystic Reverberation through Soul Mimicry
    -- can hold it, and TC's own exhaust (5+ recovered) makes it exhausted by
    -- the time the spell resolves. Reachable, so a real swap row.
    ["Twisted Charity"] = "swap",
    -- S208 (effects/nartak_spells.lua): the Nar'Tak deck's spells.
    ["Warana"] = "swap", -- Rites of Might's shape: the chosen ally's next attack
    ["Break the Striga"] = "swap", -- the same; X is read at that attack
    ["Ritual of the Bloodfruit"] = "swap", -- owned allies only (Raptor's Lift's)
    ["Speak no Evil"] = "no_unit", -- the enemy actor (Curse of Lethargy's shape)
    -- S218 (effects/jonru_spells.lua): the Mad Jonru deck's swifts.
    ["Chimer Improvement"] = "swap", -- the ally (slot 1); the ability (slot 2) is kept
    ["Body Harvest"] = "no_unit", -- a card from the discard, a card from the deck
    -- S221 / S222 (effects/jonru_spells.lua): Mad Jonru stages 9-10.
    ["Whispers from the Epitaph"] = "no_unit", -- cards of a deck or a hand
    ["Lobotomy"] = "no_unit", -- an enemies-only slot: a bearer is always the caster's own unit
}

---S78: spells whose every UNIT answer is a victim of one shared effect, not a
---slot of its own (Crackling Trap: "deal 4 damage to any number of units
---within 3 inches of that husk"). A bearer found among the dispatched answers
---takes the aoe VICTIM path -- the substitute is dealt the printed per-victim
---damage -- rather than the slot path, which would re-run the whole trap and
---could only ever validate the first victim's index (the unit slot is ONE slot
---answered with many units).
---@type table<string, boolean>
MysticReverberation.VICTIM_SLOTS = {
    ["Crackling Trap"] = true,
}

---The bearer's part, per `part` spell: which of its `affected` fields holds
---the spell's PRINTED amount for the bearer's slot -- what the resolver ASKED
---for (Combat records it at entry, before mitigation and the cap). Owner ruling
---(S73 fix round): the substitute gets the printed effect afresh, not what the
---bearer happened to receive; a capped / absorbed bearer still reverberates.
---The amounts live in the resolvers (Ravenous Swarm's ally 2, Consume Carcass's
---3, Dilemma of Fate's 8), not on the defs, so they are read off the record.
---@type table<string, string>
MysticReverberation.PART = {
    ["Consume Carcass"] = "requested_heal",
    ["Dilemma of Fate"] = "requested_heal",
    ["Ravenous Swarm"] = "requested_damage",
}

-- Slot kinds a rewalk FIXES to the original answer (re-validated by the
-- slot's own filter); every other kind is re-asked. Only `unit` is reachable:
-- the shipped rewalk defs' slots are unit / position / item (fence F-D3 in
-- spec/s73_f2_fixes_spec.lua). `mode` and `context` are kept for a future
-- rewalk def that carries one -- such an answer is the original spell's
-- choice, not the bearer's, so it must stay fixed rather than be re-asked.
local FIXED_KINDS = { unit = true, mode = true, context = true }

---@param list table|nil
---@return table
local function _copy(list)
    local out = {}
    if type(list) == "table" then
        for k, v in pairs(list) do
            out[k] = v
        end
    end
    return out
end

---The caster's bearers, sorted (G3: a deterministic order).
---@param player_key string|nil
---@return string[]
function MysticReverberation.bearers(player_key)
    local out = {}
    if not player_key or not State or not State.units then
        return out
    end
    for uid, u in pairs(State.units) do
        if u.owner == player_key and EffectRegistry.has_skill(uid, MysticReverberation.SKILL) then
            table.insert(out, uid)
        end
    end
    table.sort(out)
    return out
end

---On the board, alive, and not mid-defeat.
---@param uid string
---@return boolean
local function _alive(uid)
    local u = State.units[uid]
    return u ~= nil and (tonumber(u.health) or 0) > 0 and not u._defeating
end

---How the spell affected the bearer: "slot", k (its id is answer k of the
---dispatched array -- found BY VALUE, lowest index), or "victim", n (the spell
---struck it: n = its PRINTED damage, `requested_damage`, recorded before any
---mitigation), or nil (not affected).
---The index found BY VALUE is the slot index `Spells.slot_accepts` and
---`opts.fixed` take: every shipped target_slots def contributes one
---positional value per slot, anchor arrays (Spells.ANCHOR_TARGET_EFFECTS)
---are dispatched uncompacted, and the only arrays a dispatch compacts are
---flat victim lists whose every index reads the same filter (the sugar's
---`target_filter`) -- so a compaction can move the bearer's index but never
---onto a different filter. A unit id can only sit in a unit slot.
---@param data table the on_spell_resolved payload
---@param bearer_id string
---@return string|nil role
---@return number|nil detail
function MysticReverberation.bearer_role(data, bearer_id)
    local dt = data.dispatched_targets
    if type(dt) == "table" and not MysticReverberation.VICTIM_SLOTS[data.card_name] then
        local best = nil
        for k, v in pairs(dt) do
            if v == bearer_id and type(k) == "number" and (best == nil or k < best) then
                best = k
            end
        end
        if best then
            return "slot", best
        end
    end
    -- S73 fix round (owner ruling): a VICTIM is a unit the spell struck --
    -- `requested_damage`, the spell's own number, recorded before any
    -- mitigation -- not one that happened to lose health. A blast absorbed to 0
    -- still struck him, and the substitute takes the PRINTED amount (its own
    -- mitigation then applies through the normal damage path).
    local rec = type(data.affected) == "table" and data.affected[bearer_id] or nil
    local dmg = type(rec) == "table" and (tonumber(rec.requested_damage) or 0) or 0
    if dmg > 0 then
        return "victim", dmg
    end
    return nil, nil
end

---The fixed answers a rewalk hands `_walk_target_slots`: the substitute at k,
---every other FIXED_KINDS answer (today: unit) as dispatched.
---@param def table
---@param dispatched table
---@param k number
---@param sub string
---@return table<number, any>
local function _fixed_for(def, dispatched, k, sub)
    local fixed = { [k] = sub }
    for j, slot in ipairs(def.target_slots or {}) do
        if j ~= k and FIXED_KINDS[slot.kind] and dispatched[j] ~= nil then
            fixed[j] = dispatched[j]
        end
    end
    return fixed
end

---Legal substitutes (R1), sorted: every unit other than the bearer, on the
---board and not mid-defeat, within 6" rim-to-rim of the bearer, and --
---  * a victim: any unit (an AoE has no slot to be legal for);
---  * a slot: a legal answer for THAT slot (`Spells.slot_accepts`, the
---    picker's own filters, with the earlier answers and the trigger); for a
---    rewalk, every other FIXED unit answer must stay legal with the substitute
---    in place (Trial of Stone: the defender must be in the substitute's melee).
---Empty when the bearer itself is gone (`Movement.is_within` needs it), and
---empty when the replayed spell's own `timing.filter` no longer holds for its
---trigger (S73 F2, revB-rules MINOR-1): Arcane Mirroring's "an ally performs
---that same action" needs the actor's activation live -- when Kar-Mamok's own
---mirrored attack killed the actor, there is nothing for a substitute to do,
---so nothing is offered, and a pick made after it ended declines (the callback
---re-reads this list). Today Arcane Mirroring is the only reachable row with a
---filter; a faulting filter offers nothing.
---@param data table
---@param bearer_id string
---@param role string
---@param k number|nil
---@return string[]
function MysticReverberation.candidates(data, bearer_id, role, k)
    local out = {}
    if not _alive(bearer_id) then
        return out
    end
    local card_name = data.card_name
    local pk = data.player_key
    local tc = data.trigger_context
    local dispatched = type(data.dispatched_targets) == "table" and data.dispatched_targets or {}
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    local cls = MysticReverberation.CLASS[card_name]
    local timing_filter = def and type(def.timing) == "table" and def.timing.filter or nil
    if type(timing_filter) == "function" then
        local ok_f, verdict = pcall(timing_filter, tc)
        if not ok_f or not verdict then
            return out
        end
    end
    for uid, u in pairs(State.units) do
        local ok = uid ~= bearer_id
            and not u._defeating
            and Movement.is_within(bearer_id, uid, MysticReverberation.RANGE_INCHES)
        if ok and role == "slot" then
            local priors = {}
            for j = 1, k - 1 do
                priors[j] = dispatched[j]
            end
            ok = Spells.slot_accepts(card_name, pk, k, uid, priors, tc)
            if ok and cls == "rewalk" and def and def.target_slots then
                local subbed = _copy(dispatched)
                subbed[k] = uid
                for j, slot in ipairs(def.target_slots) do
                    if j ~= k and slot.kind == "unit" and type(dispatched[j]) == "string" then
                        local p = {}
                        for i = 1, j - 1 do
                            p[i] = subbed[i]
                        end
                        if not Spells.slot_accepts(card_name, pk, j, dispatched[j], p, tc) then
                            ok = false
                            break
                        end
                    end
                end
            end
        end
        if ok then
            table.insert(out, uid)
        end
    end
    table.sort(out)
    return out
end

---The PRINTED amount a `part` spell asked for on the bearer (its `affected`
---record's field for the spell -- MysticReverberation.PART), or 0.
---@param data table
---@param bearer_id string
---@return number
function MysticReverberation.part_amount(data, bearer_id)
    local field = MysticReverberation.PART[data.card_name]
    local rec = field and type(data.affected) == "table" and data.affected[bearer_id] or nil
    return type(rec) == "table" and (tonumber(rec[field]) or 0) or 0
end

---Repeat the spell's effect on `sub`, then `done` exactly once (the caller's
---one-shot finish). The chat line "[Mystic Reverberation] <spell> repeated on
---<unit>." prints only when the replay actually ran (`replay_effect`'s result,
---`replayed == true`), AFTER it landed (S73 F2, revB-rules MINOR-2). Nothing is
---printed for a re-asked position that was cancelled / refused, an immune
---substitute (`replay_effect` announces the ignore itself), a full stack or a
---resolver throw (which prints its own error line).
---@param data table
---@param role string "slot"|"victim"
---@param detail number the bearer's slot index (slot) / the spell's PRINTED per-victim damage (victim)
---@param sub string
---@param done fun()
---@param amount number|nil a `part` spell's amount (MysticReverberation.part_amount)
function MysticReverberation.repeat_on(data, role, detail, sub, done, amount)
    local card_name = data.card_name
    local pk = data.player_key
    -- Read now: a replay can defeat the substitute (a lethal atom).
    local sub_unit = State.units[sub]
    local sub_label = tostring(sub_unit and sub_unit.card_name or sub)
    local dispatched = type(data.dispatched_targets) == "table" and data.dispatched_targets or {}
    local function replay(targets, atom)
        Spells.replay_effect({
            card_name = card_name,
            player_key = pk,
            targets = targets,
            trigger_context = data.trigger_context,
            substitute_id = sub,
            atom = atom,
            done = function(result)
                if type(result) == "table" and result.replayed == true and printToAll then
                    printToAll(
                        "[Mystic Reverberation] " .. tostring(card_name) .. " repeated on " .. sub_label .. ".",
                        { r = 0.6, g = 0.8, b = 1 }
                    )
                end
                done()
            end,
        })
    end
    local cls = MysticReverberation.CLASS[card_name]
    -- The ATOM shapes (the replay frame, Spell Immunity on the substitute, the
    -- async damage arm + process_defeat, no on_spell_resolved): a VICTIM gets
    -- the spell's PRINTED per-victim damage (what struck the bearer, not what
    -- he took after mitigation), and only the damage -- a blast's push is not
    -- repeated (owner ruling); a `part` spell's substitute gets the printed
    -- amount of the bearer's slot -- never the spell's other parts.
    if role == "victim" then
        replay({ sub }, { kind = "damage", amount = detail })
        return
    end
    local k = detail
    if cls == "part" then
        -- The atom reads only `substitute_id` (and asks only its Spell
        -- Immunity), so the array is just { sub }: the spell's other answers
        -- are deliberately NOT carried -- they are the parts that do not repeat.
        local kind = (MysticReverberation.PART[card_name] == "requested_damage") and "damage" or "heal"
        replay({ sub }, { kind = kind, amount = amount })
        return
    end
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    if cls == "rewalk" and def and def.target_slots then
        Phases._walk_target_slots(pk, card_name, def, {
            fixed = _fixed_for(def, dispatched, k, sub),
            trigger_context = data.trigger_context,
            -- S273: a replay pays nothing and goes through no cast door, so no
            -- slot is held back for after a payment (Phases.slot_commits_cast).
            no_defer = true,
            on_targets = function(targets)
                replay(targets)
            end,
            on_cancel = function()
                done()
            end,
            on_refused = function()
                done()
            end,
        })
        return
    end
    local targets = _copy(dispatched)
    targets[k] = sub
    replay(targets)
end

---Card-pick entries: the panel resolves { card_name = entry.name }, so the
---unit id rides in `name` (the Dreadful Command / Essence Burst precedent).
---@param ids string[]
---@return table[]
local function _entries_for(ids)
    local out = {}
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        table.insert(out, { label = (u and u.card_name) or uid, name = uid })
    end
    return out
end

---One bearer's offer, queued on the drain (G35) or run inline for a bare fire.
---@param data table
---@param bearer_id string
---@param role string
---@param detail number
---@param amount number|nil a `part` spell's amount
local function _queue(data, bearer_id, role, detail, amount)
    local card_name = data.card_name
    local pk = data.player_key

    local function fresh()
        return MysticReverberation.candidates(data, bearer_id, role, detail)
    end

    local function run(done)
        local had_activation = State.current_activation ~= nil
        local owner_at_raise = State.active_player
        local raise_returned = false
        local closed = false
        local picked = false
        -- One-shot terminal (G7): reachable from the drain's pcall, the
        -- decision's callback, on_refused, revalidate and the replay's done.
        local function finish()
            if closed then
                return
            end
            closed = true
            done()
            -- _resume_owning_flow, restated (legacies.lua's Essence Burst):
            -- chain back only when nothing else owns the slot.
            if raise_returned and not State.pending_decision then
                if State.current_activation then
                    if Phases and Phases._prompt_action then
                        Phases._prompt_action()
                    end
                elseif had_activation and owner_at_raise and Phases and Phases._action_after_activation then
                    Phases._action_after_activation(owner_at_raise)
                end
            end
        end

        local function pick(sub)
            if closed or picked then
                return
            end
            picked = true
            MysticReverberation.repeat_on(data, role, detail, sub, finish, amount)
        end

        local now = fresh()
        if #now == 0 then
            finish()
            return
        end
        -- M5-ctl-3 (S92): a bot seat is asked like any seat
        -- (Bot.SPECIFIC.mystic_reverberation); M5-ctl-10: an undriven bot
        -- seat declines, as before S92.
        if State.bot_undriven and State.bot_undriven(pk) then
            finish()
            return
        end

        State.enqueue_decision({
            type = "mystic_reverberation",
            player_key = pk,
            rescue_on_clobber = true,
            context = { card_name = card_name, bearer_id = bearer_id, entries = _entries_for(now) },
            revalidate = function(entry)
                local list = fresh()
                if #list == 0 then
                    finish()
                    return false
                end
                entry.context.entries = _entries_for(list)
                return true
            end,
            on_refused = function()
                finish()
            end,
            callback = function(choice)
                -- "decline", junk, nil, or a unit no longer legal: decline.
                local want = type(choice) == "table" and (choice.card_name or choice.target_id) or nil
                if want ~= nil then
                    for _, uid in ipairs(fresh()) do
                        if uid == want then
                            pick(uid)
                            return
                        end
                    end
                end
                finish()
            end,
        })
        raise_returned = true
    end

    if type(data.continuations) == "table" then
        table.insert(data.continuations, run)
    else
        run(function() end)
    end
end

---The listener.
---@param data table the on_spell_resolved payload
function MysticReverberation._on_spell_resolved(data)
    if type(data) ~= "table" or data.cancelled then
        return
    end
    local card_name = data.card_name
    -- "basic or elite": CLASS has a row for EVERY basic / elite DEFINITIONS
    -- row and for nothing else (fence F1, through Spells.is_basic_or_elite),
    -- so a unique spell -- Rippling Potential's own resolution -- has no class
    -- and stops here. One gate, not two: a separate rank test in front of
    -- this lookup could never decide anything (S73 mutation M02).
    local cls = MysticReverberation.CLASS[card_name]
    if cls == nil or cls == "no_unit" then
        return
    end
    for _, bearer_id in ipairs(MysticReverberation.bearers(data.player_key)) do
        local u = State.units[bearer_id]
        if _alive(bearer_id) and u.exhausted == true then
            local role, detail = MysticReverberation.bearer_role(data, bearer_id)
            -- A `part` spell repeats the printed amount of the bearer's slot.
            -- 0 means the resolver never applied it at all (a refused side, no
            -- unit card to banish): nothing happened to repeat.
            local amount = nil
            if cls == "part" and role == "slot" then
                amount = MysticReverberation.part_amount(data, bearer_id)
                if amount <= 0 then
                    role = nil
                end
            end
            if role and #MysticReverberation.candidates(data, bearer_id, role, detail) > 0 then
                if cls == "refused" then
                    if printToAll then
                        printToAll(
                            "[Mystic Reverberation] " .. tostring(card_name) .. " cannot be reverberated",
                            { r = 1, g = 0.7, b = 0.4 }
                        )
                    end
                else
                    _queue(data, bearer_id, role, detail, amount)
                end
            end
        end
    end
end

---(Re-)register the one engine-wide listener. Idempotent.
function MysticReverberation.register()
    if not (Events and Events.on and Events.off) then
        return
    end
    Events.off(MysticReverberation.SOURCE_ID)
    Events.on("on_spell_resolved", function(data)
        MysticReverberation._on_spell_resolved(data)
    end, {
        source_id = MysticReverberation.SOURCE_ID,
        priority = 3,
        description = MysticReverberation.SKILL,
    })
end

MysticReverberation.register()
