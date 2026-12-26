-- EffectRegistry: effect registration, lifecycle, and skill lookup for the Malediction engine.
-- Depends on: Config, CARD_DB, State, Events (must be loaded before this module).
-- Phase 2D: manages active effects keyed by source, provides has_skill queries.

EffectRegistry = {}
EffectRegistry._effects = {} -- source_id -> effect_entry
EffectRegistry._by_unit = {} -- unit_id -> {source_id, ...}
EffectRegistry._suspended = {} -- S130: source_id -> true while a Spirit Master loan suspends it
EffectRegistry._open_loans = {} -- S143: restore fn -> true while a Spirit Master loan is open
-- S203: bumped by every lasting write of the effect store (register, deregister; grant / ungrant and the loans go
-- through them), so a memo keyed on the board (Movement._board_snapshot) sees a skill gained or lost in place (a
-- granted Spotter). The Spirit Master view (with_spirit_master_view) writes in place and puts everything back, so it
-- does not bump: it sets the movement query memo aside for its duration instead (fix round F4).
EffectRegistry._gen = 0

-- =========================================================
-- S43 / CA-50: WHY an item moved
-- =========================================================
--
-- `on_item_equipped` and `on_item_destroyed` each have exactly one emitter, and
-- before S43 both fired on EVERY non-relic call into equip/unequip. Of the 30
-- production call sites only 4 are plays and only 3 are destroys; the rest are
-- a return-to-deck (Barter, Rebounding Throw, Demanifest), a deploy swap, a
-- snapshot transfer (Decree of Valcaris, Deadly Bargain, _reequip_snapshot,
-- transfer_attachments) or a rollback arm. Hammerhaft's Heritage reads those
-- two events as "you PLAYED an item" and "an item you own was DESTROYED", so
-- the seat drew on a refused swap's rollback re-equip and was paid "destroyed"
-- echo when Barter put a worn item back into the deck.
--
-- The reason travels in `opts.reason` on the three mutators and lands in the
-- event payload. It is NEVER serialized and never stored on the unit: it is a
-- property of the MOVE, not of the item.
---@type table<string, boolean>
EffectRegistry.ITEM_EVENT_REASONS = {
    play = true,
    -- S121: NO reason pays mastery any more -- July 2026 FAQ p4 Errata ITEMS:
    -- "destroying items does not grant mastery". The words below still drive
    -- the listeners (Hammerhaft's Heritage pays on destroy | defeat | banish).
    destroy = true,
    -- Destroyed because the bearer was DEFEATED (combat.lua's sweep, Gift of
    -- Flesh; an Everlasting Heart carrier goes through the sweep since S220).
    -- Still a destruction for Hammerhaft's Heritage.
    defeat = true,
    -- S53 / R-S53-3: destroyed as collateral of a BANISH (Deadly Bargain's
    -- un-received kit): the item is gone to the discard and Hammerhaft's
    -- Heritage is paid (R-S44-2).
    banish = true,
    -- "returned", not "return": `return` is a Lua keyword, so the keyword
    -- spelling could not be written as a bare table key here nor read as
    -- `opts.return` at a call site.
    returned = true,
    transfer = true,
    swap = true,
    rollback = true,
}

---Normalise an item-event reason, defaulting rather than throwing.
---
---An unknown reason is a MISTAKE, not a policy: it means a call site typed
---something the vocabulary does not contain, and the listener would then read
---it as "not a play" / "not a destroy" and silently do nothing. So it falls
---back to the direction's default (the historic behaviour, which is what every
---pre-S43 call site meant) AND says so once in chat, because a silently
---coerced reason is exactly the kind of thing that ships.
---@param reason any value from `opts.reason`; nil is the ordinary case
---@param default string the direction's default -- "play" or "destroy"
---@return string reason one of EffectRegistry.ITEM_EVENT_REASONS
local function _item_reason(reason, default)
    if reason == nil then
        return default
    end
    if type(reason) == "string" and EffectRegistry.ITEM_EVENT_REASONS[reason] then
        return reason
    end
    if printToAll then
        printToAll(
            "[EffectRegistry] unknown item-event reason "
                .. tostring(reason)
                .. " -- falling back to '"
                .. default
                .. "'",
            { 1, 0.8, 0.4 }
        )
    end
    return default
end

-- =========================================================
-- Registration
-- =========================================================

-- =========================================================
-- S222 (Mad Jonru stage 10): Lobotomy -- "loses all abilities"
-- =========================================================
--
-- THE ONE PREDICATE. A unit under Lobotomy ("That enemy loses all abilities
-- until the end of the activation") carries `abilities_lost = true` on its
-- serialized unit record (so a reload keeps it: rehydrate_after_load registers
-- nothing for it). While it is set:
--   * has_skill / own_skill_level read false for EVERY name (the registry and
--     the unit.skills fallback alike) -- the readers of a unit's abilities
--     (combat, movement, engagement, actions, phases, spells, templates, the
--     APSkills menus, Endgame, the UI, the bot and the agent view) go through
--     them, so they all agree;
--   * `register` refuses, so a grant, an equipped item's ability, a Spirit
--     Master loan or a legacy grant gained during the duration writes its
--     unit.skills record but is lost too (no handler, no stat mod, no aura);
--   * every handler-bearing entry the unit held was deregistered when the
--     ability loss began (EffectRegistry.lose_abilities).
-- Unnamed relic effects (Legacies' relic-name handlers, Trapjaw Chain's pull)
-- are not abilities and stay. restore_abilities rebuilds the unit from its
-- unit.skills list, so an item equipped or removed during the duration counts.

---Has `unit_id` lost all its abilities (Lobotomy)?
---@param unit_id any
---@return boolean
EffectRegistry.LOBOTOMY_REASON = "Lobotomy: this unit has lost all its abilities until the end of the activation"

---S222 fix round (R8): the guard of a "does not stack" grant (Undying Will's Persist, Umberland Lantern's Flying and
---Phasing): would `unit_id` hold `skill_name` without Lobotomy's loss? While the unit is marked, has_skill reads false
---for everything, so the guard reads the unit's own record (unit.skills: printed, item and granted entries, the list
---the restore rebuilds from) instead -- a grant then is no duplicate of an ability that comes back with the restore.
---@param unit_id string
---@param skill_name string
---@return boolean
function EffectRegistry.holds_skill(unit_id, skill_name)
    if not EffectRegistry.abilities_lost(unit_id) then
        return EffectRegistry.has_skill(unit_id, skill_name) and true or false
    end
    local u = State.units[unit_id]
    for _, s in ipairs((u and u.skills) or {}) do
        local n = type(s) == "table" and s.name or s
        if n == skill_name then
            return true
        end
    end
    return false
end

function EffectRegistry.abilities_lost(unit_id)
    local u = type(unit_id) == "string" and State and State.units and State.units[unit_id] or nil
    return (type(u) == "table" and u.abilities_lost == true) and true or false
end

---S222: the unit loses every named ability: the mark, then every registered
---entry deregistered (handlers off; a lost Max Health lowers health and can
---defeat the unit -- EffectRegistry._settle_hp_loss, held while the batch
---runs and judged at the end, `done` called once after). Returns false (and
---calls `done`) when the unit is gone.
---@param unit_id string
---@param done function|nil
---@return boolean
function EffectRegistry.lose_abilities(unit_id, done)
    local u = State.units and State.units[unit_id]
    if not u then
        if done then
            done()
        end
        return false
    end
    u.abilities_lost = true
    EffectRegistry.hold_hp_defeats()
    local ok, err = pcall(function()
        local sids = {}
        for _, sid in ipairs(EffectRegistry._by_unit[unit_id] or {}) do
            sids[#sids + 1] = sid
        end
        for _, sid in ipairs(sids) do
            EffectRegistry.deregister(sid)
        end
    end)
    EffectRegistry.release_hp_defeats(done)
    if not ok then
        error(err, 0)
    end
    return true
end

---S222: the abilities come back (the end of the activation, an abandoned
---record): the mark cleared, then the unit re-registered from its unit.skills
---list (printed, item, relic and granted records as they stand now). Idempotent.
---@param unit_id string
---@return boolean restored
---S222 second fix pass (N1): `skip(skill)` (optional) leaves an entry of `unit.skills` unregistered -- Lobotomy's
---restore passes the Soul Mimicry copies, which end with the same activation (SoulMimicry.restore ungrants them right
---after), so no copy is registered and ungranted in one breath (no Max Health up-and-down, no handler churn).
---@param skip function|nil
function EffectRegistry.restore_abilities(unit_id, skip)
    local u = State.units and State.units[unit_id]
    if not (u and u.abilities_lost == true) then
        return false
    end
    u.abilities_lost = nil
    EffectRegistry.register_unit_skills(unit_id, skip)
    return true
end

---Register an active effect.
---@param opts table {source_id, unit_id, skill_name, level, source_type, owner}
---@return boolean success
function EffectRegistry.register(opts)
    if not opts or not opts.source_id or not opts.unit_id then
        return false
    end

    -- S222: a unit that has lost all its abilities (Lobotomy) gains none.
    if EffectRegistry.abilities_lost(opts.unit_id) then
        return false
    end

    -- Don't double-register
    if EffectRegistry._effects[opts.source_id] then
        return false
    end

    local entry = {
        source_id = opts.source_id,
        unit_id = opts.unit_id,
        skill_name = opts.skill_name or "",
        level = opts.level or 1,
        source_type = opts.source_type or "skill",
        owner = opts.owner or "",
        condition = opts.condition, -- optional override (e.g., Helm of Wrath)
    }

    EffectRegistry._effects[opts.source_id] = entry
    EffectRegistry._gen = (EffectRegistry._gen or 0) + 1

    -- Track by unit
    if not EffectRegistry._by_unit[opts.unit_id] then
        EffectRegistry._by_unit[opts.unit_id] = {}
    end
    table.insert(EffectRegistry._by_unit[opts.unit_id], opts.source_id)

    -- Auto-create stat mod handler if StatMods is loaded and has a definition
    if StatMods and StatMods.register_effect then
        StatMods.register_effect(entry)
    end

    -- Auto-create template handler if Templates is loaded and has a definition
    if Templates and Templates.register_effect then
        Templates.register_effect(entry)
    end

    -- Max Health: sync unit.max_health and unit.health
    if opts.skill_name == "Max Health" then
        EffectRegistry._sync_max_health(opts.unit_id)
    end

    return true
end

-- =========================================================
-- Deregistration
-- =========================================================

---Remove a single effect by source_id.
---@param source_id string
function EffectRegistry.deregister(source_id)
    local entry = EffectRegistry._effects[source_id]
    if not entry then
        return
    end

    local unit_id = entry.unit_id
    local skill_name = entry.skill_name

    -- Remove from _effects
    EffectRegistry._effects[source_id] = nil
    EffectRegistry._gen = (EffectRegistry._gen or 0) + 1

    -- Remove from _by_unit
    local unit_sources = EffectRegistry._by_unit[unit_id]
    if unit_sources then
        local filtered = {}
        for _, sid in ipairs(unit_sources) do
            if sid ~= source_id then
                table.insert(filtered, sid)
            end
        end
        if #filtered > 0 then
            EffectRegistry._by_unit[unit_id] = filtered
        else
            EffectRegistry._by_unit[unit_id] = nil
        end
    end

    -- Remove event handlers
    Events.off(source_id)

    -- Max Health: sync unit.max_health and unit.health
    if skill_name == "Max Health" then
        EffectRegistry._sync_max_health(unit_id)
    end
end

-- =========================================================
-- Spirit Master: the swap of abilities for ONE attack (S130, widened S143)
-- =========================================================
--
-- SKILL_DB "Spirit Master": "Another Spirit ally within 6 inches performs a
-- melee attack using this unit's ACC, POW, and abilities instead of its own."
-- July 2026 FAQ p31, SPIRIT MASTER: the master's attachment abilities pass to
-- the Spirit ("A: Yes"); the Spirit's own attachment abilities do not ("A: No").
--
-- S130 swapped attachment / relic abilities only. S143: the text says
-- "abilities", so the PRINTED skills swap too -- the Spirit's own printed
-- skills are suspended and the master's are lent. What swaps is every ability
-- the unit holds as its own (printed, attachment, relic). What does NOT swap
-- (EffectRegistry.spirit_master_stays) is what is not part of the bearer's own
-- attack: abilities that emanate onto OTHER units (auras, Protection, Distract,
-- Overwatch, Mockery, a reactive charge, Command Beast) and abilities scoped
-- to the bearer's ACTIVATION (Essence Binder, Empower Spell / Healing,
-- Witchcraft) -- lent, an aura would start to emanate from the Spirit, and a
-- suspended one would switch an ally's +DEF off -- and (S143 fix round) the
-- bearer's own PROTECTION and DEATH abilities and its non-attack stats
-- (Resistance, Phasing, Persist, Spell Immunity, Jinx, Death Throes, Martyr's
-- Blessing, Convoke Fallen, Defense, Ironclad, Speed, Range): the window holds
-- the target's defeat, and damage from a dying unit is not part of the attack. Max Health is a health
-- figure, not an ability of the attack. Spirit Master itself is the action.
-- Skills granted by a SPELL, a legacy or another effect (source_type
-- "granted" / "legacy" / ...) are not the unit's own abilities and stay where
-- they are (owner ruling 2026-11-16: effects others put on the Spirit still
-- apply). The master's STAT skills (StatMods: Accuracy, Power, Berserk, Melee
-- Expert, ...) are not lent either: the resolver reads the master's ACC / POW /
-- pow_mod, which already contain them (FAQ p32 SPIRIT MASTER + POWER+1: "It
-- only gets a total of 1").

---Templates types that stay with their bearer during a Spirit Master attack.
local _SPIRIT_MASTER_STAYS_TYPES = {
    stat_aura = true,
    damage_reduction_aura = true,
    on_activate_aura = true,
    interactive_protection = true,
    interactive_distract = true,
    interactive_overwatch = true,
    mockery = true,
    sentinel = true,
    unleash = true,
    command_beast = true,
    essence_binder = true,
    empower_damage = true,
    empower_healing = true,
    witchcraft = true,
    -- S143 fix round (MAJOR 1): the bearer's own PROTECTION and DEATH
    -- abilities. The loan window holds the target's defeat (a Reap-style
    -- on-kill of the master must see it), and a defeated target's Death Throes
    -- lands in it -- damage from a dying unit is not part of "a melee attack
    -- using this unit's ... abilities", so the Spirit keeps its own Resistance
    -- / Phasing / Persist / Spell Immunity and its own Jinx / Death Throes /
    -- Martyr's Blessing throughout, and the master's never reach the Spirit.
    damage_reduction = true,
    graze_immunity = true,
    interactive_persist = true,
    interactive_spell_immunity = true,
    on_defeat = true,
}

---S143 fix round: stats the attack does not use -- a StatMods skill touching
---only these is the bearer's own (Defense, Ironclad, Speed, Range, Max Health).
local _SPIRIT_MASTER_NON_ATTACK_STATS = { def = true, spd = true, rng = true, hp = true }

---S143 fix round: non-template skills of the bearer's death (engine-wide
---handlers that read the DYING unit's has_skill).
local _SPIRIT_MASTER_STAYS_NAMES = { ["Convoke Fallen"] = true }

---S143: does `skill_name` stay with its bearer during a Spirit Master attack
---(neither suspended on the Spirit nor lent from the master)? See the block
---comment above for the line and the text behind it.
---@param skill_name string
---@return boolean
function EffectRegistry.spirit_master_stays(skill_name)
    if skill_name == "Max Health" or skill_name == "Spirit Master" or _SPIRIT_MASTER_STAYS_NAMES[skill_name] then
        return true
    end
    local tdef = Templates and Templates.DEFINITIONS and Templates.DEFINITIONS[skill_name]
    if tdef and _SPIRIT_MASTER_STAYS_TYPES[tdef.type] then
        return true
    end
    local sdefs = StatMods and StatMods.DEFINITIONS and StatMods.DEFINITIONS[skill_name]
    if sdefs and #sdefs > 0 then
        local all_non_attack = true
        for _, d in ipairs(sdefs) do
            if d.aura then
                return true
            end
            if not _SPIRIT_MASTER_NON_ATTACK_STATS[d.stat] then
                all_non_attack = false
            end
        end
        if all_non_attack then
            return true
        end
    end
    return false
end

---An ability the unit holds as its OWN: printed (`source_type` "skill") or
---from its attachments / relic.
local function _own_ability(eff)
    return eff ~= nil and (eff.source_type == "skill" or eff.source_type == "attachment" or eff.source_type == "relic")
end

---S143: what a Spirit Master attack swaps -- PURE (reads the registry, writes
---nothing). `suspended` are copies of the Spirit's own entries; `lent` are the
---register() options of the master's entries, re-keyed onto the Spirit.
---@param master_id string
---@param proxy_id string
---@return table[] suspended
---@return table[] lent
function EffectRegistry._spirit_master_plan(master_id, proxy_id)
    local suspended, lent = {}, {}
    for _, sid in ipairs(EffectRegistry._by_unit[proxy_id] or {}) do
        local eff = EffectRegistry._effects[sid]
        if _own_ability(eff) and not EffectRegistry.spirit_master_stays(eff.skill_name) then
            local copy = {}
            for k, v in pairs(eff) do
                copy[k] = v
            end
            table.insert(suspended, copy)
        end
    end
    local stat_defs = StatMods and StatMods.DEFINITIONS or {}
    for _, sid in ipairs(EffectRegistry._by_unit[master_id] or {}) do
        local eff = EffectRegistry._effects[sid]
        if
            _own_ability(eff)
            and not EffectRegistry.spirit_master_stays(eff.skill_name)
            and not stat_defs[eff.skill_name]
        then
            table.insert(lent, {
                source_id = "spirit_master_lent:" .. proxy_id .. ":" .. sid,
                unit_id = proxy_id,
                skill_name = eff.skill_name,
                level = eff.level,
                source_type = "spirit_master_lent",
                owner = eff.owner,
                condition = eff.condition,
            })
        end
    end
    return suspended, lent
end

---Does the serialized `unit.skills` still hold the record behind `eff`? A
---suspended entry whose record went away during the attack (its item was
---removed) must not come back. Tolerates the bare-string printed shape.
local function _record_still_held(unit, unit_id, eff)
    local printed = eff.source_id == unit_id .. ":" .. eff.skill_name
    for _, s in ipairs(unit and unit.skills or {}) do
        if type(s) == "string" then
            if printed and s == eff.skill_name then
                return true
            end
        elseif type(s) == "table" and s.name == eff.skill_name then
            if s.granted_by == eff.source_id or (printed and not s.granted_by) then
                return true
            end
        end
    end
    return false
end

---Put `unit_id`'s `_by_unit` list back in `order` (the pre-loan order), keeping
---anything registered meanwhile after it. `primary_source` breaks a level tie
---by this order (S66: "ties go to the earliest"), so a restore that appended
---the Spirit's own entries would change which copy is live.
local function _restore_order(unit_id, order)
    local cur = EffectRegistry._by_unit[unit_id]
    if not cur then
        return
    end
    local present, seen, out = {}, {}, {}
    for _, sid in ipairs(cur) do
        present[sid] = true
    end
    for _, sid in ipairs(order) do
        if present[sid] and not seen[sid] then
            seen[sid] = true
            out[#out + 1] = sid
        end
    end
    for _, sid in ipairs(cur) do
        if not seen[sid] then
            seen[sid] = true
            out[#out + 1] = sid
        end
    end
    EffectRegistry._by_unit[unit_id] = out
end

---S130 / S143: Spirit Master's swap of abilities for ONE attack: the Spirit's
---own abilities are suspended (deregistered, handlers off) and the master's
---are registered on the Spirit, so every handler and every `has_skill` read of
---the attack sees the master's abilities on the attacking body (a lent
---trigger's "this unit" is the Spirit -- Knockback pushes from the Spirit,
---Energy Drain heals the Spirit). Never touches the serialized `unit.skills`
---(a loan is not a grant), so a save taken mid-attack holds only the units'
---own abilities and a reload rebuilds exactly those (rehydrate_after_load).
---
---S143 fix round (MINOR 5): an open loan is tracked in `_open_loans` until it
---is restored; the activation-end net (`_register_spirit_master_net`) closes
---any a thrown error or a stranded prompt left open. `on_close` (optional)
---runs inside the restore -- the resolver's stat forwarders ride it, so the
---net takes them off too.
---@param master_id string
---@param proxy_id string
---@param on_close fun()|nil
---@return fun() restore idempotent; puts the Spirit's own abilities back, in order
function EffectRegistry.lend_spirit_master_abilities(master_id, proxy_id, on_close)
    local suspended, lent = EffectRegistry._spirit_master_plan(master_id, proxy_id)
    local order = {}
    for _, sid in ipairs(EffectRegistry._by_unit[proxy_id] or {}) do
        order[#order + 1] = sid
    end
    for _, copy in ipairs(suspended) do
        EffectRegistry._suspended[copy.source_id] = true
        EffectRegistry.deregister(copy.source_id)
    end
    for _, opts in ipairs(lent) do
        EffectRegistry.register(opts)
    end
    local done = false
    local restore = nil
    restore = function()
        if done then
            return
        end
        done = true
        EffectRegistry._open_loans[restore] = nil
        for _, opts in ipairs(lent) do
            EffectRegistry.deregister(opts.source_id)
        end
        local unit = State.units[proxy_id]
        for _, copy in ipairs(suspended) do
            EffectRegistry._suspended[copy.source_id] = nil
            if unit and _record_still_held(unit, proxy_id, copy) then
                EffectRegistry.register(copy)
            end
        end
        _restore_order(proxy_id, order)
        if on_close then
            on_close()
        end
    end
    -- S312: the value names the Spirit (EffectRegistry.end_spirit_master_loan); any truthy value reads "open".
    EffectRegistry._open_loans[restore] = proxy_id
    return restore
end

---S312 (triage6 R9): close every open Spirit Master loan on `proxy_id` now (its restore runs the resolver's stat
---forwarders off too). Last Wail calls it before the defeated Spirit's own action: SKILL_DB Spirit Master lends the
---master's "ACC, POW, and abilities" for one melee attack; Last Wail ("perform an action that costs up to 2 AP") is a
---separate action, so the Spirit takes it with its own. Each restore is idempotent, so the lent attack's own closing
---calls later do nothing.
---@param proxy_id string
function EffectRegistry.end_spirit_master_loan(proxy_id)
    local open = {}
    for restore, who in pairs(EffectRegistry._open_loans) do
        if who == proxy_id then
            open[#open + 1] = restore
        end
    end
    for _, restore in ipairs(open) do
        restore()
    end
end

---S143 fix round (MINOR 5): the activation-end safety net. A Spirit Master
---attack lives inside the master's activation, so a loan still open when an
---activation ends was stranded (a thrown error, a prompt nobody answered):
---restore it. Silent and empty on every normal path. Re-armed by reset() and
---rehydrate_after_load, like the generic Knockback handler.
function EffectRegistry._register_spirit_master_net()
    Events.off("spirit_master_loan_net")
    Events.on("on_activation_end", function()
        local open = {}
        for restore, _ in pairs(EffectRegistry._open_loans) do
            open[#open + 1] = restore
        end
        for _, restore in ipairs(open) do
            restore()
        end
    end, { source_id = "spirit_master_loan_net", priority = 4 })
end

---S143: run `fn` while the REGISTRY reads as during a Spirit Master attack of
---`proxy_id` for `master_id`, and put it back exactly. For the pair's
---validation (Reach, Ranged Only are the attack's abilities: SKILL_DB "Reach"
---"This unit's melee attacks can target enemies within 2 inches.") at the
---resolver, the picker and the bot. Registry only: no handler is installed or
---removed (validation fires none), so the Spirit's handler order never moves.
---@param master_id string
---@param proxy_id string
---@param fn fun(): any
---@return any result of fn (an error in fn is re-raised after the restore)
function EffectRegistry.with_spirit_master_view(master_id, proxy_id, fn)
    local suspended, lent = EffectRegistry._spirit_master_plan(master_id, proxy_id)
    local saved_list = EffectRegistry._by_unit[proxy_id]
    local saved = {}
    local list = {}
    for _, sid in ipairs(saved_list or {}) do
        list[#list + 1] = sid
    end
    for _, copy in ipairs(suspended) do
        local sid = copy.source_id
        saved[#saved + 1] = { sid = sid, eff = EffectRegistry._effects[sid], susp = EffectRegistry._suspended[sid] }
        EffectRegistry._effects[sid] = nil
        EffectRegistry._suspended[sid] = true
    end
    for _, opts in ipairs(lent) do
        local sid = opts.source_id
        saved[#saved + 1] = { sid = sid, eff = EffectRegistry._effects[sid], susp = EffectRegistry._suspended[sid] }
        EffectRegistry._effects[sid] = {
            source_id = sid,
            unit_id = proxy_id,
            skill_name = opts.skill_name,
            level = opts.level or 1,
            source_type = opts.source_type,
            owner = opts.owner or "",
            condition = opts.condition,
        }
        list[#list + 1] = sid
    end
    EffectRegistry._by_unit[proxy_id] = list
    -- S203 fix round (F4): the movement query memo is SET ASIDE for the view
    -- (as AB.setup_hypo does), not flushed: inside it no memo is open, so
    -- nothing is served from before and nothing computed under the swapped
    -- registry is kept; after it the registry is put back exactly (the same
    -- entry tables, list object and marks; `_effects` and `_gen` untouched),
    -- so the memo's answers from before are still exact and it is put back.
    -- A real write inside `fn` (register / deregister) bumps `_gen` as ever,
    -- and the memo's next read then flushes.
    local memo = Movement and Movement._query_memo
    if Movement then
        Movement._query_memo = nil
    end
    local ok, result = pcall(fn)
    EffectRegistry._by_unit[proxy_id] = saved_list
    for i = #saved, 1, -1 do
        local s = saved[i]
        EffectRegistry._effects[s.sid] = s.eff
        EffectRegistry._suspended[s.sid] = s.susp
    end
    if Movement then
        Movement._query_memo = memo
    end
    if not ok then
        error(result, 0)
    end
    return result
end

---Remove all effects for a unit.
---@param unit_id string
function EffectRegistry.deregister_unit(unit_id)
    local sources = EffectRegistry._by_unit[unit_id]
    if not sources then
        return
    end

    -- Copy list since deregister modifies it
    local to_remove = {}
    for _, sid in ipairs(sources) do
        table.insert(to_remove, sid)
    end

    -- S128: a unit whose effects all go (it leaves play, or it is about to be
    -- re-registered) is not defeated by the +HP it loses on the way.
    EffectRegistry._hp_silent = (EffectRegistry._hp_silent or 0) + 1
    for _, sid in ipairs(to_remove) do
        EffectRegistry.deregister(sid)
    end
    EffectRegistry._hp_silent = math.max(0, EffectRegistry._hp_silent - 1)
end

-- =========================================================
-- Queries
-- =========================================================

---Get all active effects for a unit.
---@param unit_id string
---@return table[] Array of effect entries
function EffectRegistry.get_effects(unit_id)
    local result = {}
    local sources = EffectRegistry._by_unit[unit_id]
    if not sources then
        return result
    end
    for _, sid in ipairs(sources) do
        local entry = EffectRegistry._effects[sid]
        if entry then
            table.insert(result, entry)
        end
    end
    return result
end

---Does a card carry a given SUBTYPE?
---
---`Fallen` and `Spirit` are entries in `card.subtypes` (an array) — they are
---NEVER factions. There are exactly four factions: "Legion of the Fallen",
---"Conclave of the Spheres", "Order of the Shattered Throne", "Primal Blood".
---
---This exists because `string.find(card.faction, "Fallen")` was used across
---five modules as a stand-in for the subtype test, and it is badly wrong:
---it matches the *faction* "Legion of the Fallen", so it selects all **36**
---Legion cards instead of the **10** that actually carry the Fallen subtype.
---(The Spirit variant had the opposite failure: always false.) Measured
---against data/card_database.json — see docs/progress/phase_2k.md.
---
---Lives on EffectRegistry because every consumer is an effects module and
---registry.lua is the first of them in the build order; cards.lua is
---generated ("DO NOT EDIT") and config.lua is documented pure-data.
---@param card table|string A CARD_DB entry, or a card name to look up
---@param subtype string e.g. "Fallen", "Spirit"
---@return boolean
function EffectRegistry.card_has_subtype(card, subtype)
    if type(card) == "string" then
        card = CARD_DB and CARD_DB[card]
    end
    if type(card) ~= "table" or type(card.subtypes) ~= "table" then
        return false
    end
    for _, st in ipairs(card.subtypes) do
        if st == subtype then
            return true
        end
    end
    return false
end

---Does the unit's card carry a given subtype? Convenience wrapper over
---EffectRegistry.card_has_subtype for the common unit_id-in-hand case.
---@param unit_id string
---@param subtype string
---@return boolean
function EffectRegistry.unit_has_subtype(unit_id, subtype)
    local unit = State.units and State.units[unit_id]
    if not unit then
        return false
    end
    return EffectRegistry.card_has_subtype(unit.card_name, subtype)
end

---Does a CARD carry a given skill? The card-level sibling of
---`EffectRegistry.has_skill`, shaped like `card_has_subtype`: it takes a
---CARD_DB entry OR a card name, never a unit id.
---
---That distinction is the whole reason it exists. `has_skill` reads
---`State.units[unit_id]`, so it cannot answer anything about a unit that has
---not been created yet -- and deployment validation runs against a STAGED
---entry, before `Bridge.place_unit` ever builds the unit. The Ambush /
---Concealing deploy gate (`Bridge.validate_placement`) is exactly that case.
---
---Tolerates both skill-list shapes for the same reason `Terrain._has_skill`
---does: CARD_DB always writes `{ name = "X", level = N }`, but hand-written
---fixtures write bare strings.
---@param card table|string A CARD_DB entry, or a card name to look up
---@param skill_name string e.g. "Ambush"
---@return number|false level Skill level, or false when absent
function EffectRegistry.card_has_skill(card, skill_name)
    if type(card) == "string" then
        card = CARD_DB and CARD_DB[card]
    end
    if type(card) ~= "table" or type(card.skills) ~= "table" then
        return false
    end
    for _, skill in ipairs(card.skills) do
        if type(skill) == "table" and skill.name == skill_name then
            return skill.level or 1
        elseif type(skill) == "string" and skill == skill_name then
            return 1
        end
    end
    return false
end

---Does this entry's condition (a Templates.CONDITIONS key, e.g. Helm of
---Wrath's `own_half_hp`) pass right now? An entry without a condition, or a
---condition the loaded modules cannot evaluate, passes.
---@param eff table registry entry
---@return boolean
local function _condition_passes(eff)
    if not eff.condition then
        return true
    end
    local check = Templates and Templates.CONDITIONS and Templates.CONDITIONS[eff.condition]
    if not check then
        return true
    end
    return check(eff) and true or false
end

---The LIVE entry for (unit, skill) -- S66 / G1, game_rules.md section 13:
---"If a unit has the same ability twice ... only the instance with the
---highest modifier applies. If no modifier: only one instance exists."
---The highest level among the entries whose condition passes NOW (Helm of
---Wrath's conditional Resistance 2 must not silence a printed Resistance 1
---above half HP); ties go to the earliest in `_by_unit` order (the printed
---copy registers first); when no entry passes, the highest overall.
---@param unit_id string
---@param skill_name string
---@return string|nil source_id
function EffectRegistry.primary_source(unit_id, skill_name)
    local sources = EffectRegistry._by_unit[unit_id]
    if not sources then
        return nil
    end
    local best, best_level, any, any_level = nil, nil, nil, nil
    for _, sid in ipairs(sources) do
        local eff = EffectRegistry._effects[sid]
        if eff and eff.skill_name == skill_name then
            local level = eff.level or 1
            if not any_level or level > any_level then
                any, any_level = sid, level
            end
            if _condition_passes(eff) and (not best_level or level > best_level) then
                best, best_level = sid, level
            end
        end
    end
    return best or any
end

---The Shield Wall entry Great Shield's +1 bumps (S66 / G1, owner ruling):
---the PRINTED copy (`<unit>:Shield Wall`) when the bearer has one, else the
---first granted copy; nil when the bearer has no Shield Wall at all.
---@param unit_id string
---@return string|nil source_id
function EffectRegistry._shield_wall_bump_target(unit_id)
    local printed = unit_id .. ":Shield Wall"
    if EffectRegistry._effects[printed] then
        return printed
    end
    -- S222: a unit under Lobotomy has no entries; the bump still goes on the
    -- RECORD the entry is rebuilt from when the abilities come back.
    if EffectRegistry.abilities_lost(unit_id) then
        local u = State.units[unit_id]
        local granted = nil
        for _, s in ipairs((u and u.skills) or {}) do
            if type(s) == "table" and s.name == "Shield Wall" then
                if not s.granted_by then
                    return printed
                end
                granted = granted or s.granted_by
            elseif s == "Shield Wall" then
                return printed
            end
        end
        return granted
    end
    for _, sid in ipairs(EffectRegistry._by_unit[unit_id] or {}) do
        local eff = EffectRegistry._effects[sid]
        if eff and eff.skill_name == "Shield Wall" then
            return sid
        end
    end
    return nil
end

---The serialized `unit.skills` record behind a registry entry: a granted
---record matches on `granted_by == source_id`; the printed record is the
---unmarked one when `source_id` is `<unit>:<name>`.
---@param unit table
---@param unit_id string
---@param source_id string
---@param skill_name string
---@return table|nil record
function EffectRegistry._skill_record_for_source(unit, unit_id, source_id, skill_name)
    local printed_sid = unit_id .. ":" .. skill_name
    for _, s in ipairs(unit and unit.skills or {}) do
        if type(s) == "table" and s.name == skill_name then
            if s.granted_by == source_id then
                return s
            end
            if not s.granted_by and source_id == printed_sid then
                return s
            end
        end
    end
    return nil
end

---Fire-time gate for a templated handler: true when `effect` is the primary
---entry for its (unit, skill), or when it is not in the registry at all
---(fail open -- a handler whose entry is gone has nothing to defer to).
---@param effect table registry entry (or a table with source_id / unit_id / skill_name)
---@return boolean
function EffectRegistry.is_primary(effect)
    if not effect or not effect.source_id or not EffectRegistry._effects[effect.source_id] then
        return true
    end
    return EffectRegistry.primary_source(effect.unit_id, effect.skill_name) == effect.source_id
end

---Check if a unit has a specific skill. Checks registry first,
---then falls back to State.units[unit_id].skills for backward compat.
---
---S66 (G1): returns the HIGHEST level across the unit's entries of that
---name, not the first registered -- a printed Shield Wall 1 beside Guardian's
---Aegis' Shield Wall 2 reads 2 (Pray / Curse caps, Knockback, the Reach gate
---and every other level reader see the live instance).
---@param unit_id string
---@param skill_name string
---@return number|false level or false
function EffectRegistry.has_skill(unit_id, skill_name)
    return EffectRegistry._skill_level(unit_id, skill_name, false)
end

---S199 fix round (F3): `has_skill` without what a Spirit Master LOAN lends
---(`source_type` "spirit_master_lent"): the level of the skill the unit holds
---as its own -- printed, granted, from its items -- and not suspended. For a
---skill counted once per real holder (Disruptor: builder's ruling, a lent copy
---does not count).
---@param unit_id string
---@param skill_name string
---@return number|false level or false
function EffectRegistry.own_skill_level(unit_id, skill_name)
    return EffectRegistry._skill_level(unit_id, skill_name, true)
end

---has_skill's body; `skip_lent` ignores Spirit Master's lent entries.
---@param unit_id string
---@param skill_name string
---@param skip_lent boolean
---@return number|false
function EffectRegistry._skill_level(unit_id, skill_name, skip_lent)
    -- S222: Lobotomy -- no ability at all, whatever the lists say.
    if EffectRegistry.abilities_lost(unit_id) then
        return false
    end
    -- Check registry
    local sources = EffectRegistry._by_unit[unit_id]
    if sources then
        local best = nil -- explicit: MoonSharp bare locals (see the fallback below)
        for _, sid in ipairs(sources) do
            local eff = EffectRegistry._effects[sid]
            if
                eff
                and eff.skill_name == skill_name
                and not (skip_lent and eff.source_type == "spirit_master_lent")
                and (not best or (eff.level or 1) > best)
            then
                best = eff.level or 1
            end
        end
        if best then
            return best
        end
    end

    -- Fallback: check unit's skills array directly (the highest record, as
    -- above). NOTE: has_skill ignores CONDITIONS -- Helm of Wrath's Resistance
    -- 2 reads 2 above half HP while the live copy (primary_source) is the
    -- printed 1; no caller reads a Resistance level today.
    local unit = State.units[unit_id]
    if unit and unit.skills then
        local best = nil
        for _, skill in ipairs(unit.skills) do
            -- `= nil` EXPLICITLY (S66, measured live): in MoonSharp a bare
            -- `local level` inside a loop body is NOT nil -- it held the
            -- `skill` table of the iteration, so has_skill returned a table
            -- for every ABSENT skill (Clumsy on everyone: "unit cannot equip
            -- attachments", 13 in-TTS scenarios red).
            local level = nil
            -- S143: a PRINTED skill on loan-suspension (Spirit Master: "using
            -- this unit's ... abilities instead of its own") is not held either;
            -- its registry id is the native "<uid>:<name>".
            local printed_suspended = EffectRegistry._suspended[unit_id .. ":" .. skill_name] == true
            if type(skill) == "string" and skill == skill_name then
                if not printed_suspended then
                    level = 1
                end
            elseif
                type(skill) == "table"
                and skill.name == skill_name
                -- S130: a grant on loan-suspension (Spirit Master) is not held
                and not (skill.granted_by and EffectRegistry._suspended[skill.granted_by])
                and not (not skill.granted_by and printed_suspended)
            then
                level = skill.level or 1
            end
            if level and (not best or level > best) then
                best = level
            end
        end
        if best then
            return best
        end
    end

    return false
end

-- =========================================================
-- Granted skills: provenance marker + un-grant (Phase 2K / A8)
-- =========================================================

---Grant a skill to a unit on behalf of a source (a legacy, an attachment, a
---relic, a spell...), stamping a SERIALIZATION-SURVIVING provenance marker on
---the `unit.skills` entry.
---
---WHY THE MARKER HAS TO LIVE ON THE ENTRY. `unit.skills` is serialized
---(`State.serialize` -> `units`). `EffectRegistry._effects` is NOT: it is a
---module-level table wiped by every VM reload. Before this, the only record
---that a skill had been *granted* rather than printed on the card was the
---un-serialized effect entry's `source_type`. So after a save/load,
---`rehydrate_after_load` -> `register_unit_skills` re-registered the grant
---under the NATIVE source_id (`"<uid>:<name>"`, `source_type = "skill"`):
---the provenance was gone, the granting source's own source_id no longer
---existed in `_effects`, and the skill could never be removed. Concretely,
---an Umberland Lantern unequipped after a reload left Flying and Phasing on
---the bearer forever, because `unequip_attachment`'s
---`if EffectRegistry._effects[source_id]` guard could never be true again.
---
---REFCOUNTING — refcounting is per SOURCE_ID, not per granting card. Every
---distinct `source_id` gets its OWN `unit.skills` entry, so two sources are
---both tracked and `ungrant_skill` removes only the caller's own entry, with
---the skill staying in play while any other source still grants it. But two
---sources that COMPUTE THE SAME id are one refcount, not two: the dedupe
---below sees the second as a re-grant and returns false. Callers holding
---several instances of one card must therefore make the id unique per
---INSTANCE — `equip_attachment` appends an occurrence index for the 2nd+ copy
---of the same item, which is reachable whenever the bearer has Man-at-Arms.
---Call sites where the rules say a skill does not stack (Undying Will's
---Persist, Umberland Lantern's Flying/Phasing) keep their own "skill already
---present" guard — that is a per-card policy at the call site, not a
---limitation of this mechanism.
---
---A NATIVE skill is never removable by `ungrant_skill`: the removal
---predicate matches on `granted_by`, which a native entry does not carry.
---(A grant written before this marker existed carries none either — see
---`EffectRegistry._remove_unmarked_grant` for how unequip still removes it.)
---
---Idempotent per (unit, source, skill): re-granting from the same source is a
---no-op, so a live grant followed by a rehydrate cannot stack a duplicate.
---That promise covers what THIS function writes. A caller that reaches past
---it to bump an existing entry's `level` in place owns its own idempotency —
---`rehydrate_after_load` re-runs every retroactive legacy loop, so an
---unguarded bump climbs by one on every load, forever (Fevered Surge did).
---@param unit_id string
---@param opts table {skill_name, source_id, level, source_type, owner, condition, synthetic}
---@return boolean granted
function EffectRegistry.grant_skill(unit_id, opts)
    if not opts or not opts.source_id or not opts.skill_name then
        return false
    end
    local unit = State.units and State.units[unit_id]
    if not unit then
        return false
    end
    if not unit.skills then
        unit.skills = {}
    end
    for _, s in ipairs(unit.skills) do
        if type(s) == "table" and s.name == opts.skill_name and s.granted_by == opts.source_id then
            return false
        end
    end

    local level = opts.level or 1
    local source_type = opts.source_type or "granted"
    -- `condition` is on the entry because the ENTRY is what survives a reload.
    -- register() whitelists it, but an effect rebuilt by register_unit_skills
    -- can only carry what the serialized entry carried: without this, Helm of
    -- Wrath's Resistance came back UNCONDITIONAL after any load.
    -- `synthetic` marks a skill with no printed existence (an EQUIP_EXTRAS
    -- aura like _GuardiansAegis_ResistAura) so a skill-list UI can skip it.
    table.insert(unit.skills, {
        name = opts.skill_name,
        level = level,
        granted_by = opts.source_id,
        granted_type = source_type,
        condition = opts.condition,
        synthetic = opts.synthetic,
    })

    EffectRegistry.register({
        source_id = opts.source_id,
        unit_id = unit_id,
        skill_name = opts.skill_name,
        level = level,
        source_type = source_type,
        owner = opts.owner or unit.owner or "",
        condition = opts.condition,
    })

    return true
end

---Remove a skill this source granted: drops every `unit.skills` entry whose
---`granted_by` matches, then deregisters the effect.
---
---Only ever removes GRANTS. A native entry (no `granted_by`) is untouched,
---and a native EFFECT (`source_type == "skill"`, what `register_unit_skills`
---produces for a printed skill) is not deregistered either — otherwise
---un-granting "Persist" would silently strip the bearer's printed Persist
---handler while leaving the skill listed on the card.
---@param unit_id string
---@param source_id string The granting source's source_id (the `granted_by` value)
---@return boolean removed True if a grant was actually removed
function EffectRegistry.ungrant_skill(unit_id, source_id)
    if not source_id then
        return false
    end

    local unit = State.units and State.units[unit_id]
    local removed_marker = false
    if unit and unit.skills then
        local kept = {}
        for _, s in ipairs(unit.skills) do
            if type(s) == "table" and s.granted_by == source_id then
                removed_marker = true
            else
                table.insert(kept, s)
            end
        end
        if removed_marker then
            unit.skills = kept
        end
    end

    -- Deregister only what the marker accounted for. There is no longer a
    -- marker-less-grant fallback here: it existed for EQUIP_EXTRAS auras,
    -- which now go through grant_skill and so carry a marker like everything
    -- else. The only two `EffectRegistry.register` call sites left are
    -- register_unit_skills (which re-registers a marked entry under its own
    -- `granted_by`) and grant_skill — so a granted effect without a marker is
    -- unconstructible, and the old `eff.source_type ~= "skill"` arm was dead.
    -- Reviewer confirmed it: replacing it with `false` left the suite green.
    if removed_marker and EffectRegistry._effects[source_id] then
        EffectRegistry.deregister(source_id)
    end

    return removed_marker
end

---Remove ONE unmarked `unit.skills` entry for a skill an attachment granted
---before provenance markers existed.
---
---A grant written by any build older than the marker carries no `granted_by`,
---so `ungrant_skill` matches nothing. Refusing to remove it at all is a STRICT
---REGRESSION — the pre-marker code removed it by NAME — and the damage is
---permanent: the entry is re-registered from `unit.skills` on every load and
---never self-heals. Exposure is not hypothetical: onLoad runs again on every
---Global-script re-push (main.lua:26) and `onSave` serializes `State`, so
---pushing a build into a game in progress meets exactly this shape.
---
---A MARKED entry is never a candidate: it belongs to some other live source
---and `ungrant_skill` owns it. Two further guards keep a NATIVE skill safe:
--- * only TABLE entries are candidates — a plain-string entry only ever comes
---   from a printed skills list, never from an attachment merge;
--- * if the unit's own CARD_DB card prints this skill, the FIRST unmarked
---   entry is that printed one and is excluded. `unit.skills` starts as the
---   card's printed list and equip appends after it, so first-unmarked is the
---   native one. This is what stops an Umberland Lantern unequip from
---   stripping a Spellbound Gargoyle's printed Flying — the Lantern's own
---   "already present" guard never granted Flying to that bearer at all.
---Among the survivors, one whose level matches the attachment's granted level
---wins (so a native Defense 1 outlives a Reinforced Plate's Defense 2);
---otherwise the last, most recently appended one is taken.
---@param unit_id string
---@param skill_name string
---@param level number|nil The level the attachment grants, when known
---@return boolean removed
function EffectRegistry._remove_unmarked_grant(unit_id, skill_name, level)
    local unit = State.units and State.units[unit_id]
    if not unit or not unit.skills then
        return false
    end

    local candidates = {}
    for i, s in ipairs(unit.skills) do
        if type(s) == "table" and s.name == skill_name and s.granted_by == nil then
            table.insert(candidates, i)
        end
    end
    if #candidates == 0 then
        return false
    end

    local card = CARD_DB and unit.card_name and CARD_DB[unit.card_name]
    if card and card.skills then
        for _, cs in ipairs(card.skills) do
            local cn = (type(cs) == "table") and cs.name or cs
            if cn == skill_name then
                table.remove(candidates, 1)
                break
            end
        end
    end
    if #candidates == 0 then
        return false
    end

    local target = candidates[#candidates]
    if level then
        for _, idx in ipairs(candidates) do
            if unit.skills[idx].level == level then
                target = idx
                break
            end
        end
    end
    table.remove(unit.skills, target)

    -- The native-id effect exists only because register_unit_skills saw an
    -- unmarked entry (`source_id = granted_by or "<uid>:<name>"`). If none is
    -- left, it is stale — drop it, and its event handlers with it, rather than
    -- leave them live until the next reload as the pre-marker code did.
    local still_unmarked = false
    for _, s in ipairs(unit.skills) do
        local sn = (type(s) == "table") and s.name or s
        if sn == skill_name and (type(s) ~= "table" or s.granted_by == nil) then
            still_unmarked = true
            break
        end
    end
    if not still_unmarked then
        EffectRegistry.deregister(unit_id .. ":" .. skill_name)
    end

    return true
end

-- =========================================================
-- Bulk registration
-- =========================================================

---Register all skills from a unit's skills array in State.units.
---
---A8: an entry carrying `granted_by` is re-registered under the GRANTING
---source's id, not the native `"<uid>:<name>"`. That is what keeps
---`ungrant_skill` and `unequip_attachment` able to find and remove the grant
---after a save/load — before this, every grant came back indistinguishable
---from a printed skill, with no un-grant path at all.
---
---`condition` is carried for the same reason `granted_by` is: it is one of
---the fields `register` whitelists, and an effect rebuilt here can only carry
---what the serialized entry carried. Dropping it made Helm of Wrath's
---Resistance 2 UNCONDITIONAL after any reload — the bearer kept the
---damage reduction at full health.
---@param unit_id string
function EffectRegistry.register_unit_skills(unit_id, skip)
    local unit = State.units[unit_id]
    if not unit or not unit.skills then
        return
    end
    for _, skill in ipairs(unit.skills) do
        local name, level, granted_by, granted_type, condition = nil, nil, nil, nil, nil
        if type(skip) == "function" and skip(skill) then
            skill = nil
        end
        if type(skill) == "string" then
            name = skill
            level = 1
        elseif type(skill) == "table" then
            name = skill.name
            level = skill.level or 1
            granted_by = skill.granted_by
            granted_type = skill.granted_type
            condition = skill.condition
        end
        if name then
            EffectRegistry.register({
                source_id = granted_by or (unit_id .. ":" .. name),
                unit_id = unit_id,
                skill_name = name,
                level = level,
                source_type = granted_type or "skill",
                owner = unit.owner or "",
                condition = condition,
            })
        end
    end
end

---Re-register every unit's skill handlers and every player's legacy
---handlers after a save/load. State.deserialize restores the unit data
---(skill names, owner, etc.) but the underlying Events handlers were
---wiped with the VM reset — without this pass, skills like Counterattack
---sit inert in State.units[uid].skills with no listener on
---on_attack_resolved.
---
---IDEMPOTENT for handlers AND health. Handlers: deregister_unit is called
---first per unit, so a second call (a reload driver re-running onLoad in one
---VM) does not stack registrations. Health (S69 ADJ-8): that deregister would
---otherwise run `_sync_max_health` with the unit's Max Health effect gone --
---lowering `max_health` to the base and clamping `health` under it -- and the
---register half then sees the bonus as NEW and adds it to `health` (8/15 ->
---13/15, 12/15 -> 15/15, on every repeat). The sync is suppressed for
---the deregister half only (`EffectRegistry._suppress_max_health_sync`), so
---the register half's sync still applies a bonus a save's `max_health` lacks.
function EffectRegistry.rehydrate_after_load()
    if not State or not State.units then
        return
    end
    -- S143: a Spirit Master loan is not serialized (the loan never writes
    -- `unit.skills`), so a reload abandons it: every unit comes back with its
    -- own abilities and nothing lent. A suspension mark left over from that
    -- abandoned loan (an in-VM re-run of onLoad) must not keep hiding a
    -- printed skill from has_skill's fallback.
    EffectRegistry._suspended = {}
    EffectRegistry._open_loans = {}
    -- S66 (G3): SORTED ids, never `pairs` order -- the handler order is the
    -- registration order within a seat (Events._sorted_handlers), so a hash
    -- walk here made two triggered abilities resolve in a different order
    -- after a reload than before it. Lexical, not deployment order (a
    -- recorded follow-on: a serialized deploy sequence).
    local unit_ids = {}
    for unit_id, _ in pairs(State.units) do
        unit_ids[#unit_ids + 1] = unit_id
    end
    table.sort(unit_ids)
    for _, unit_id in ipairs(unit_ids) do
        -- S69 ADJ-8: see the docstring. pcall so a throwing deregister can
        -- never leave the suppressor set (every later Max Health change would
        -- silently stop syncing); the error is re-raised unchanged.
        EffectRegistry._suppress_max_health_sync = true
        local dereg_ok, dereg_err = pcall(EffectRegistry.deregister_unit, unit_id)
        EffectRegistry._suppress_max_health_sync = false
        if not dereg_ok then
            error(dereg_err, 0)
        end
        EffectRegistry.register_unit_skills(unit_id)
        -- S69 (D-23): bare-Events attachment handlers (Trapjaw Chain's pull
        -- damage) are not `unit.skills` entries, so register_unit_skills
        -- cannot rebuild them and deregister_unit does not remove them. The
        -- arm is idempotent (offs its own id first), so a double rehydrate,
        -- or one over a live game, still leaves one handler per copy.
        EffectRegistry._rearm_attachment_handlers(unit_id)
    end
    if State.players and EffectRegistry.register_legacy then
        local pks = {}
        for pk, _ in pairs(State.players) do
            pks[#pks + 1] = pk
        end
        table.sort(pks)
        for _, pk in ipairs(pks) do
            local player = State.players[pk]
            -- state.lua declares the field as `legacy_card` and setup.lua
            -- is the only writer (setup.lua:893) — that's the real field.
            -- `legacy_name` is accepted as a fallback only in case a save
            -- serialized by an older build carries it under that name.
            local legacy_name = player.legacy_card or player.legacy_name
            if legacy_name then
                EffectRegistry.register_legacy(pk, legacy_name)
            end
        end
    end

    -- Phase 2H-37: re-invoke relic-name-keyed Legacies handlers for
    -- already-equipped relics. equip_attachment fires these on first equip,
    -- but a save load brings relics in via State.units[*].attachments without
    -- ever calling equip_attachment — leaving Everkeep's on_activation_start
    -- listener and Tempest's on_attack_resolved listener silent. De-duped
    -- against the same _relic_legacy_registered set equip_attachment uses,
    -- so a live equip followed by a rehydrate (or a double rehydrate) won't
    -- double-fire the handler.
    for _, unit_id in ipairs(unit_ids) do
        EffectRegistry._ensure_relic_legacies(unit_id)
    end

    -- Engine-wide skill handlers. Re-registered here because the live
    -- Events table is wiped on script reload — without this the generic
    -- Knockback subscriber would be silent on a save load.
    EffectRegistry._register_knockback_generic()
    EffectRegistry._register_mystic_reverberation()
    EffectRegistry._register_necrophage()
    EffectRegistry._register_convoke_fallen()
    EffectRegistry._register_spirit_master_net()
    EffectRegistry._register_deaths_whisper_net()
end

-- =========================================================
-- Attachment equip / unequip
-- =========================================================

---Dense GUID list parallel to `unit.attachments`, one entry per attachment.
---
---S27 B1. `unit.attachment_guids[i]` names the physical card object behind
---`unit.attachments[i]`; `""` (empty string) means "no card bound". This
---returns a FRESH list padded AND truncated to `#unit.attachments`, so it is
---safe on any unit shape — including the legacy one (`attachments` populated,
---`attachment_guids` nil), which normalizes to all-unbound. That case is not
---hypothetical: there is no unit normalizer, `State.deserialize` does no field
---defaulting (it is a bare `State.units = deep_copy(data.units)`), and none of
---the five unit constructors initialise the field. Every save written before
---this feature loads exactly that way.
---
---🔴 WHY DENSE-WITH-SENTINEL, not a sparse list. MEASURED in the live TTS VM:
---
---    JSON.encode({ [1] = "Great Shield", [3] = "Iron Blade" })
---        --> '["Great Shield",null,"Iron Blade"]'
---    -- after JSON.decode:  #t == 1,  ipairs visits 1,  pairs visits 2
---
---    JSON.encode({ "Great Shield", "", "Iron Blade" })
---        --> '["Great Shield","","Iron Blade"]'
---    -- after JSON.decode:  #t == 3,  ipairs visits 3
---
---A hole does NOT become an object keyed "2", and `#` does NOT read 0. It
---survives the save as a plausible-looking array that SILENTLY TRUNCATES at
---the first hole — a unit carrying two items whose first is unbound would read
---back as carrying one, with no error anywhere. `endgame.lua` counts relics by
---`ipairs(unit.attachments)`, so a hole changes who WINS the game.
---
---No busted spec can catch that: onSave is `JSON.encode(State.serialize())`
---and `spec/tts_mock.lua` stubs `JSON.encode` to `"{}"`. The guarantee has to
---come from here — never write a hole.
---@param unit table
---@return string[] dense list, `#result == #unit.attachments`, "" = unbound
local function _guid_list(unit)
    local names = (unit and unit.attachments) or {}
    local src = (unit and unit.attachment_guids) or {}
    local out = {}
    for i = 1, #names do
        local g = src[i]
        out[i] = (type(g) == "string") and g or ""
    end
    return out
end

---The physical card GUID bound to `unit.attachments[i]`, or nil if unbound.
---
---The accessor other modules are meant to read the field THROUGH. It converts
---the `""` sentinel to nil, so no caller ever has to know the sentinel exists
---(and no caller can accidentally pass `""` to `getObjectFromGUID`).
---
---⚠️ It is NOT the only reader outside this file, though it was when this was
---written. `bridge.lua`'s file-local `_bind_attachment_guid` and
---`_bind_relic_card` index `unit.attachment_guids` directly (bridge.lua ~6487
---and ~6532) and rebuild the dense list themselves, deliberately mirroring
---`_guid_list` rather than calling it, because `_guid_list` is file-local to
---THIS file. `lua/test_harness.lua` also assigns the field directly when it
---stages a scenario. So two dense-list rebuilds exist and must stay in step:
---change the `""` sentinel or the pad-and-truncate rule here and you must
---change bridge.lua's copy in the same commit.
---@param unit table|string unit table, or a unit_id
---@param i number 1-based index into unit.attachments
---@return string|nil guid nil when unbound, out of range, or unit unknown
function EffectRegistry.attachment_guid(unit, i)
    if type(unit) == "string" then
        unit = State.units[unit]
    end
    if type(unit) ~= "table" or type(i) ~= "number" then
        return nil
    end
    local g = _guid_list(unit)[i]
    if g == nil or g == "" then
        return nil
    end
    return g
end

---Bind (or clear) the physical card behind `unit.attachments[index]`.
---
---S27 C3. The write half of `attachment_guid`, and the writer other modules
---are meant to go through — but not the only one that exists: bridge.lua's
---`_bind_attachment_guid` assigns `unit.attachment_guids` itself (see the
---caveat on `attachment_guid` above). `equip_attachment`'s third
---argument already covers every caller that knows the GUID BEFORE the equip;
---this exists for the one ordering it cannot express, which is circular:
---Bridge derives the dock offset from `#unit.attachments`, so the equip has to
---land first, and the card object is only identified by the move that follows
---it. Reforge is exactly that shape, and until this existed a Reforged item was
---unbound forever — which the deploy swap's physical loop SKIPS, so a swap
---between a bound item and a Reforged one moved exactly one card.
---
---Same rebuild-then-write-one-slot shape as equip: `_guid_list` returns a fresh
---list of exactly `#unit.attachments` dense entries, one slot is overwritten,
---and the whole list is stored — so this cannot introduce a hole. What a hole
---costs at save time is measured in `_guid_list`'s comment; do not shortcut
---this to `unit.attachment_guids[index] = guid`, which on a legacy unit writes
---`{ [2] = "..." }` and serializes as a one-element array.
---
---Clearing (`nil` or `""`) a unit that has NO GUID list is a no-op rather than
---a materialisation, matching equip's rule: a unit that only ever saw two-arg
---equips keeps `attachment_guids` absent, exactly as it did before S27.
---
---Takes a unit_id, not a unit table — the mutators (equip / unequip /
---unequip_attachment_at) all do, and only the readers accept either.
---@param unit_id string
---@param index integer 1-based index into unit.attachments
---@param guid string|nil GUID of the card, or nil/"" to clear the binding
---@return boolean success false when the unit or that index does not exist
---@return string|nil previous the GUID this replaced; nil when it was unbound
function EffectRegistry.bind_attachment_guid(unit_id, index, guid)
    local unit = State.units[unit_id]
    if type(unit) ~= "table" or type(index) ~= "number" then
        return false
    end
    -- Range check through the NAME list, which is the thing the GUID list has
    -- to stay parallel to: no attachment at that index means there is nothing
    -- for a card to be bound to, whatever `attachment_guids` currently holds.
    if not unit.attachments or type(unit.attachments[index]) ~= "string" then
        return false
    end
    local value = (type(guid) == "string") and guid or ""
    if value == "" and not unit.attachment_guids then
        return true, nil
    end
    local guids = _guid_list(unit)
    local previous = guids[index]
    guids[index] = value
    unit.attachment_guids = guids
    if previous == "" then
        previous = nil -- the sentinel never leaves this file
    end
    return true, previous
end

---How many copies of `attachment_name` this unit currently carries.
---
---equip reads this AFTER inserting the new copy and unequip reads it BEFORE
---removing one, so both see the same number for the same physical card. That
---also means unequip always un-grants the HIGHEST occurrence, leaving every
---remaining copy's id still matching its position in the list.
---@param unit table
---@param attachment_name string
---@return number
local function attachment_occurrence(unit, attachment_name)
    local n = 0
    for _, att_name in ipairs(unit.attachments or {}) do
        if att_name == attachment_name then
            n = n + 1
        end
    end
    return n
end

-- =========================================================
-- S56 / CA-38: which printed skills the engine can actually honour
-- =========================================================
--
-- The item-side twin of the S34 `effect = "unimplemented"` spell gate
-- (effects/spells.lua) -- which has ZERO members since S78 built the twelve
-- pack spells it was written for. A spell with no engine code is refused by
-- `Spells.can_play_spell` BEFORE any echo is spent; an attachment whose skills
-- have no engine code used to equip for full price, occupy the slot, print
-- "equips X on Y (echo: 2)", answer `has_skill` with a level it could not back,
-- and hand the opponent its echo in mastery on the bearer's defeat.
--
-- Two explicit sets, and a fence that keeps them honest
-- (spec/s56_ca38_equip_gate_spec.lua): every skill printed on a CARD_DB unit,
-- seeker or attachment is `is_skill_implemented` XOR `UNIMPLEMENTED_SKILLS` --
-- none both, none neither. Implementing one of these later = delete its line
-- here (the fence then demands the DEFINITIONS entry it was deleted for).
--
-- Policy is LENIENT, by owner choice (S56 plan mode): a card whose EVERY skill
-- is unimplemented is `dead` and the four play doors refuse it pre-charge; a
-- card with at least one real skill equips, grants ONLY its implemented skills
-- (so `has_skill` never lies) and says once which skill it did not grant.

---Skills with ZERO engine code, measured by grep over lua/ excluding the card
---DB (S34 for the pack placeholders, S56 for the three only attachments carry;
---the S29 census's three have all been implemented since). A name here is a promise the engine cannot
---keep, and the attachment grant loop below never grants it BY AN EQUIP.
---
---⚠️ A UNIT's own printed skills are NOT governed here: deploy and
---`register_unit_skills` write them onto the unit whatever this list says, so
---`has_skill(u, <a name listed here>)` would answer with a level -- inert.
---S77 F1: the list is EMPTY today (the last five pack names got code in S77),
---so no printed unit skill is inert; the S75 count of ten units that carried
---one is history. "has_skill never lies" is an ATTACHMENT guarantee; a bot
---asking whether a printed name DOES anything asks `is_skill_implemented`.
---@type table<string, boolean>
EffectRegistry.UNIMPLEMENTED_SKILLS = {
    -- (The S29 census -- seeker / unit passives allowlisted "event-based" that
    -- were not -- is empty now: Soul Sacrifice left in S72 (Spells.pay_cast_cost),
    -- Mystic Reverberation in S73 (effects/mystic_reverberation.lua), Necrophage
    -- in S74 (effects/necrophage.lua).)
    -- S34: v14.2.2 Reinforcement Pack placeholders. Units deploy and fight with
    -- real stats; these grants used to register inert. (Relocate re-checked in
    -- S56: still zero hits outside cards.lua.) S77: the last five left
    -- (Catalyst, Command Beast, Convoke Fallen, Sentinel, Unleash); the S34
    -- list is empty. The table stays: a future dead printed name goes here.
    -- S56 / CA-38: the attachment-only names. None remain: Myrkosian
    -- Magnifier's Arcane Precision + Clean Strike and Oskarite Blade's Reap got
    -- code in S75, Expiatrine Scourge's Penance in S76 (combat.lua
    -- Combat.offer_penance + templates.lua `penance`), so all three equip whole.
}

---Skills that ARE implemented but that no DEFINITIONS table names: they are
---read by `EffectRegistry.has_skill` checks scattered through combat / movement /
---engagement / actions / spells, or by a handler keyed elsewhere (Death's Whisper
---lives in `Legacies._handlers`). Moved here from spec/effects/validation_spec.lua
---so the predicate below can be answered at a table, by a door or by a bot.
---
---NOT here, deliberately: Pull, Witchcraft and Phasing (all three in
---`Templates.DEFINITIONS`), and Veilpiercer (a RELIC name read off
---`unit.attachments` in combat.lua, never a skill). The fence refuses a BUILTIN
---name a DEFINITIONS table already owns.
---@type table<string, boolean>
EffectRegistry.BUILTIN_SKILLS = {
    -- Equipment / deployment restrictions (equip_attachment, _get_equip_targets)
    ["Clumsy"] = true,
    ["Man-at-Arms"] = true,
    -- Movement / positioning (movement, engagement, terrain)
    ["Flying"] = true,
    ["Nimble"] = true,
    ["Reach"] = true,
    -- S205: read by the forced-move primitives (Movement.heavy_ignores) and
    -- the two swaps (Movement.heavy_blocks_swap).
    ["Heavy"] = true,
    -- Attack modifiers (combat, actions)
    ["Ranged Only"] = true,
    ["Pinpoint"] = true,
    ["Reload"] = true,
    ["Frenzied"] = true,
    ["Knockback"] = true,
    -- Activation rules (spells, actions)
    ["Dual Spell"] = true,
    ["Rally"] = true,
    -- Deploy-cost discount (bridge.lua deploy UI + validation)
    ["Undertaker"] = true,
    -- Seeker passive registered via its Legacies handler
    ["Death's Whisper"] = true,
    -- Seeker passive read by the cast-cost seam (S72, RP-11):
    -- Spells.soul_sacrifice_unit / Spells.pay_cast_cost (effects/spells.lua).
    ["Soul Sacrifice"] = true,
    -- Seeker passive with its own engine-wide on_spell_resolved listener (S73,
    -- RP-11): effects/mystic_reverberation.lua (Kar-Mamok).
    ["Mystic Reverberation"] = true,
    -- Unit passive with its own per-seat on_activation_start listeners (S74,
    -- register D-2): effects/necrophage.lua (Barrow Defiler).
    ["Necrophage"] = true,
    -- Unit passive read by the cast-cost seam (S77, D-3 batch 3):
    -- Spells.catalyst_bearers / Spells.pay_cast_cost stage 1 (effects/spells.lua,
    -- Liastrum Accumulator).
    ["Catalyst"] = true,
    -- Unit passive with its own per-seat on_unit_defeated listeners (S77, D-3
    -- batch 3): effects/convoke.lua (Mashr).
    ["Convoke Fallen"] = true,
    -- S198 (Nar'Tak stage 1): read by Combat.is_relentless at the top of
    -- Combat.apply_damage; the damage pipeline's mitigators skip on the flag
    -- (Anga-Kith Fangs, Anga Ravager).
    ["Relentless"] = true,
    -- S199 (Nar'Tak stage 2): read by Spells.disruptor_surcharge inside
    -- Spells.get_echo_cost (Intemerate Charm, Nar'Tak Bluebane).
    ["Disruptor"] = true,
    -- S203 (Nar'Tak stage 6): read by Movement.spotter_covers (through
    -- Movement.los_opts_for in the ranged geometry and the charge declaration,
    -- and in the charge landing's path clause) (Hunter's Scenthound).
    ["Spotter"] = true,
    -- S204 (Nar'Tak stage 7): read by the cast-cost seam's first stage
    -- (Spells.offer_cost_reducers / Spells.discard_reduction, effects/spells.lua)
    -- (Ka'Raa, Eyes of Avakra).
    ["Syphon"] = true,
    -- S212 (Mad Jonru stage 2): read by every unit constructor through
    -- Bridge.deploys_exhausted (Preserved Atrocity).
    ["Drained"] = true,
}

---Does the engine have CODE behind this printed skill name? -- the code-truth
---predicate, read by the fence and available to a bot.
---
---True when a DEFINITIONS table (StatMods / Templates / APSkills) names it or
---it is a `BUILTIN_SKILLS` entry. Nil-safe for modules not loaded, so a spec
---that requires only this file still gets an answer -- but that answer is then
---"no code loaded", which is why the DOORS and the grant loop below key off the
---DECLARATION (`UNIMPLEMENTED_SKILLS`) rather than this: behaviour must not
---depend on which modules a spec happened to require. Under a full load the
---fence (spec/s56_ca38_equip_gate_spec.lua) proves the two agree on every
---printed card skill. A name in `UNIMPLEMENTED_SKILLS` is NOT consulted here --
---the fence keeps the two sets disjoint, so "declared dead" and "has code" can
---never both be true.
---@param skill_name string
---@return boolean
function EffectRegistry.is_skill_implemented(skill_name)
    if type(skill_name) ~= "string" then
        return false
    end
    if StatMods and StatMods.DEFINITIONS and StatMods.DEFINITIONS[skill_name] then
        return true
    end
    if Templates and Templates.DEFINITIONS and Templates.DEFINITIONS[skill_name] then
        return true
    end
    if APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[skill_name] then
        return true
    end
    return EffectRegistry.BUILTIN_SKILLS[skill_name] == true
end

---What equipping this CARD_DB attachment would actually do. THE Stage-3
---legality primitive, and what every play door asks before charging.
---
---`dead`: the card prints at least one skill and EVERY one is declared
---unimplemented -- equipping it would cost echo and a slot for nothing. A card
---with no skills at all is not dead (it promised nothing the engine cannot
---honour), and an unknown name is not dead either (the doors' own "not in
---CARD_DB" arms own that refusal). `missing` / `granted` are the printed names
---in card order.
---
---Reads the DECLARATION, not `is_skill_implemented` -- see there for why: a
---spec that loads the registry without effects/skills.lua would otherwise see
---every AP skill as missing and the grant loop would skip Pray on Sacred
---Prayerbook. The fence proves declaration and code agree under a full load.
---@param card_name string
---@return { dead: boolean, missing: string[], granted: string[] }
function EffectRegistry.attachment_implementation(card_name)
    local out = { dead = false, missing = {}, granted = {} }
    local card = CARD_DB and CARD_DB[card_name]
    if not card or type(card.skills) ~= "table" then
        return out
    end
    for _, skill in ipairs(card.skills) do
        local sn = type(skill) == "table" and skill.name or skill
        if EffectRegistry.UNIMPLEMENTED_SKILLS[sn] then
            table.insert(out.missing, sn)
        else
            table.insert(out.granted, sn)
        end
    end
    out.dead = #out.missing > 0 and #out.granted == 0
    return out
end

---Granting-source id prefix for the Nth equipped copy of an attachment.
---
---Copy #1 keeps the historical unsuffixed prefix, so every id written by an
---earlier build (and every id hard-coded in a spec) still matches. The 2nd+
---copy gets its own prefix because two copies sharing one id share one
---REFCOUNT: grant_skill's (name, source_id) dedupe swallows the second as a
---re-grant, one unit.skills entry covers two cards, and unequipping either
---copy strips the skill while the other is still equipped. Reachable in a
---real game via Man-at-Arms' second item slot.
---@param unit_id string
---@param attachment_name string
---@param occurrence number 1-based index among equipped copies of that name
---@return string
local function attachment_source_prefix(unit_id, attachment_name, occurrence)
    if occurrence and occurrence > 1 then
        return unit_id .. ":att:" .. attachment_name .. "#" .. occurrence .. ":"
    end
    return unit_id .. ":att:" .. attachment_name .. ":"
end

---S78 F1 (F-3): public for Soul Mimicry, which stands a Great Shield's own
---Shield Wall 1 in under the Shield's id while the bumped printed entry is
---stashed (effects/soul_mimicry.lua). The ONE spelling of an item's grant id.
EffectRegistry.attachment_source_prefix = attachment_source_prefix

local TRAPJAW = "Trapjaw Chain"

---The Events source_id of one Trapjaw Chain copy's pull-damage handler.
---@param unit_id string
---@param occurrence number
---@return string
local function trapjaw_source(unit_id, occurrence)
    return attachment_source_prefix(unit_id, TRAPJAW, occurrence) .. "trap_passive"
end

---Arm Trapjaw Chain's pull-damage handler for the `occurrence`-th copy on
---`unit_id`: "Whenever an enemy becomes engaged with this unit by being pulled
---by it, that enemy suffers 3 damage." Since S69 S2b both "by it" and
---"becomes" are honoured (payload `puller_id` / `was_engaged_with_puller`,
---Movement.force_pull).
---
---S69 (D-23). Until S69 this was a bare `Events.on` closure inside
---`equip_attachment`. It is not a `grant_skill` entry, so nothing serialized
---could rebuild it after a save/load (`rehydrate_after_load` replays
---`unit.skills`, legacies and relic `Legacies._handlers` -- this was none of
---them), and `unequip_attachment` never took it off, so it outlived the chain:
---an unequip followed by a re-equip (a transfer back, a deploy-swap rollback)
---left TWO handlers and the pull dealt 6.
---
---IDEMPOTENT: `Events.off` first, so equip, a rehydrate, and a second
---rehydrate all leave exactly one handler under the id.
---
---The bearer is read from `State.units[unit_id]` at FIRE time, never a
---captured table. In a live game that is the same table the old closure held
---(Entrap the Mind flips `unit.owner` IN PLACE, `Legacies.resolve_entrap_the_mind`), so the
---enemy test reads the bearer's CURRENT seat either way -- which is the
---rules-correct reading, "an enemy" of whoever controls the bearer now. It
---differs only where the table was REPLACED (a deserialize) or the unit left
---(a defeat): there the old closure judged against a dead table. A bearer that
---is gone, or no longer carries this copy, takes the handler off itself
---(Events.fire iterates a sorted COPY, so an off mid-fire is safe). That is
---the BACKSTOP: combat.lua's defeat removal (`_after_defeat_window`) never
---goes through `unequip_attachment`; since S69 S2b
---`Combat.lose_relic_on_defeat`, which every defeat and the four
---effects/spells.lua removals reach, calls
---`EffectRegistry.off_attachment_handlers` explicitly. The guard covers what
---does not reach it (the Cleave force-clean after a throwing process_defeat).
---
---The Events entry's `owner` (the S66 G3 resolution bucket) is the bearer's
---seat AT ARM TIME. Entrap the Mind's flip and restore keep it current: both
---go through `Legacies._reseat_unit_effects`, which re-arms this handler
---(`_rearm_attachment_handlers`) under the unit's new seat, beside re-seating
---the unit's registered skills (S69 S3). A reload re-arms from the
---serialized `owner`, so the same seat either way.
---
---One relic slot, so one copy: `occurrence` is kept (and the fire-time guard
---below with it) but it is always 1 -- the re-arm passes 1, and the equip's
---`attachment_occurrence` cannot exceed 1 with one slot (S69 ADJ-14).
---@param unit_id string
---@param occurrence number 1-based copy index (attachment_occurrence); nil = 1
---@return string source the source_id armed
function EffectRegistry._arm_trapjaw(unit_id, occurrence)
    occurrence = occurrence or 1
    local trap_source = trapjaw_source(unit_id, occurrence)
    Events.off(trap_source)
    local armed = State.units[unit_id]
    local trap_owner = armed and armed.owner or nil -- S66 (G3): the bearer's seat's trigger
    Events.on("on_move_resolved", function(data)
        local bearer = State.units[unit_id]
        if not bearer or attachment_occurrence(bearer, TRAPJAW) < occurrence then
            Events.off(trap_source)
            return
        end
        if not data.forced or data.force_type ~= "pull" then
            return
        end
        -- S69 S2b, the card's two words this used to ignore. "pulled BY IT":
        -- Movement.force_pull's `opts.puller_id` (the Pull skill passes its
        -- bearer, templates.lua `_do_pull_prompt`); a pull that names no
        -- puller is not one by this unit. "BECOMES engaged": the emitter read
        -- the pair BEFORE the slide; an enemy already engaged takes nothing.
        if data.puller_id ~= unit_id or data.was_engaged_with_puller then
            return
        end
        local mover = State.units[data.unit_id]
        if not mover or mover.owner == bearer.owner then
            return
        end
        -- Check if pulled unit ended engaged with bearer
        if Engagement and Engagement.is_engaged_with(data.unit_id, unit_id) then
            -- DUAL-MODE (S24 Stage 5), identical shape to the Hazardous move
            -- tick (terrain.lua). An emitter that offers `data.continuations`
            -- promises to drain that queue before running its own tail, so the
            -- tick can go async and the defer-pattern reactions (Persist /
            -- Protection / Distract) become reachable. This site is exactly
            -- where that matters: the pulled unit is NOT the active one, so
            -- unlike a self-move victim it is still refreshed and can actually
            -- pay Persist's exhaust cost (actions.lua:153).
            --
            -- No emitter offers the queue yet — Movement.force_pull
            -- (movement.lua) is a forced-move site, deliberately left on the
            -- sync path (register D-5: its caller runs on synchronously
            -- after the call). The async arm is wired now so converting
            -- force_pull later needs no change here.
            local victim_id = data.unit_id
            -- S198 F3: the bearer's own ability ("pulled by it"), so the bearer deals it;
            -- `dealt_by` is read only by Relentless (Combat.apply_damage).
            local dmg_ctx = { dealt_by = unit_id }
            if data.continuations then
                table.insert(data.continuations, function(done)
                    Combat.apply_damage(victim_id, 3, dmg_ctx, function()
                        if State.units[victim_id] and Combat.check_defeat(victim_id) then
                            Combat.process_defeat(victim_id, unit_id, done)
                        else
                            done()
                        end
                    end)
                end)
            else
                Combat.apply_damage(victim_id, 3, dmg_ctx)
                if State.units[victim_id] and Combat.check_defeat(victim_id) then
                    Combat.process_defeat(victim_id, unit_id)
                end
            end
        end
    end, { source_id = trap_source, priority = 3, owner = trap_owner, description = "Trapjaw Chain" })
    return trap_source
end

---Take off every bare-Events attachment handler armed for `unit_id`
---(Trapjaw Chain). S69 S2b: for the removal paths that bypass
---`unequip_attachment` -- called from `Combat.lose_relic_on_defeat`. Needs no
---unit table. ONE relic slot, so one copy (S69 ADJ-14: `equip_attachment`
---refuses a second relic, "relic slot full", and Trapjaw Chain is
---`card_type = "relic"`), so occurrence 1 is the only id there is. Idempotent.
---@param unit_id string
function EffectRegistry.off_attachment_handlers(unit_id)
    if type(unit_id) ~= "string" then
        return
    end
    Events.off(trapjaw_source(unit_id, 1))
end

---Re-arm every bare-Events attachment handler `unit_id`'s serialized
---`attachments` list implies. S69 (D-23): called per unit by
---`rehydrate_after_load`, and by Entrap the Mind's flip and restore
---(`Legacies._reseat_unit_effects`), since the arm stamps the bearer's seat.
---Today that is Trapjaw Chain alone -- one relic slot, so one copy
---(occurrence 1; see off_attachment_handlers).
---@param unit_id string
function EffectRegistry._rearm_attachment_handlers(unit_id)
    local unit = State.units[unit_id]
    if not unit then
        return
    end
    if attachment_occurrence(unit, TRAPJAW) >= 1 then
        EffectRegistry._arm_trapjaw(unit_id, 1)
    end
end

---Invoke the relic-name-keyed `Legacies._handlers` (Martyr's Vexillum,
---Tempest Scepter; Everlasting Heart has none since S220, combat.lua) for every relic `unit_id` carries, for
---the unit's CURRENT seat, once per (seat, relic) -- de-duped through
---`_relic_legacy_registered`. S69 (ADJ-4): the one path for the equip, the
---load (`rehydrate_after_load`) and Entrap the Mind's flip and restore
---(`Legacies._reseat_unit_effects`). Those handlers are SEAT-wide and gate on
---`owner == player_key` at fire time, so a controlled unit's relic was silent
---for its controller live, and after a reload mid-control the true owner's
---handler was never armed again. Only ever ADDS: the previous seat's handler
---may serve that seat's other bearers, and it is inert for this unit by its
---own owner gate.
---@param unit_id string
function EffectRegistry._ensure_relic_legacies(unit_id)
    local unit = State.units[unit_id]
    if not (Legacies and Legacies._handlers) or not unit or not unit.attachments then
        return
    end
    local owner = unit.owner
    if type(owner) ~= "string" or owner == "" then
        return
    end
    for _, att_name in ipairs(unit.attachments) do
        local handler = Legacies._handlers[att_name]
        if handler then
            local key = owner .. ":" .. att_name
            if not EffectRegistry._relic_legacy_registered[key] then
                EffectRegistry._relic_legacy_registered[key] = true
                handler(owner)
            end
        end
    end
end

---Equip an attachment to a unit. Validates Clumsy and slot limits.
---@param unit_id string
---@param attachment_name string Card name from CARD_DB
---@param card_guid string|nil GUID of the physical card (S27 B1). Optional:
---       omitted, the attachment is simply unbound and nothing can move its
---       card. Every pre-S27 two-arg call site keeps its exact old behaviour,
---       including leaving `unit.attachment_guids` absent altogether.
---@param opts table|nil S43 / CA-50: `{ reason = <ITEM_EVENT_REASONS key> }`,
---       the WHY that reaches `on_item_equipped`. Absent (or `reason` absent)
---       means `"play"` -- the status quo, which is what every pre-S43 call
---       site meant and what keeps the existing suite honest. An unknown
---       reason defaults the same way, with one chat beacon.
---@return boolean success
---@return string|nil reason on failure
function EffectRegistry.equip_attachment(unit_id, attachment_name, card_guid, opts)
    local unit = State.units[unit_id]
    if not unit then
        return false, "unit not found"
    end

    -- Clumsy check
    if EffectRegistry.has_skill(unit_id, "Clumsy") then
        return false, "unit cannot equip attachments"
    end

    -- Determine card type for slot counting
    local card = CARD_DB and CARD_DB[attachment_name]
    local card_type = card and card.card_type or "attachment"

    -- Slot check: count current items (non-relic) and relics separately
    local item_count = 0
    local relic_count = 0
    if unit.attachments then
        for _, att_name in ipairs(unit.attachments) do
            local att_data = CARD_DB and CARD_DB[att_name]
            if att_data and att_data.card_type == "relic" then
                relic_count = relic_count + 1
            else
                item_count = item_count + 1
            end
        end
    end

    if card_type == "relic" then
        if relic_count >= 1 then
            return false, "relic slot full"
        end
    else
        local max_items = 1
        if EffectRegistry.has_skill(unit_id, "Man-at-Arms") then
            max_items = 2
        end
        if item_count >= max_items then
            return false, "item slot full"
        end
    end

    -- S56 / CA-38 BACKSTOP: a PLAY of a card the engine cannot honour at all.
    -- Every play door checks a dead card itself before calling here -- the
    -- deploy drop and Reforge pre-charge, Barter's picker pre-charge and its
    -- scripted resolver post-charge (as its sibling arms are), Call to Arms by
    -- routing the card to the hand instead -- so reaching this line with
    -- reason "play" is a door that skipped the gate: the mirror of
    -- `_resolvers["unimplemented"]` (effects/spells.lua). Refuse, and confess
    -- loudly rather than equip a card that does nothing. The deploy door's
    -- refund arm already handles a `false` from here. A NON-play reason
    -- (transfer, swap, rollback, returned) carries an item that is already in
    -- play and must keep carrying it -- the grant loop below simply grants
    -- nothing for it.
    --
    -- Normalised here and reused at the tail; the default is "play", which is
    -- what every bare two-arg call site has meant since before S43.
    local equip_reason = _item_reason(opts and opts.reason, "play")
    local impl = card_type ~= "relic" and EffectRegistry.attachment_implementation(attachment_name) or nil
    if equip_reason == "play" and impl and impl.dead then
        if printToAll then
            printToAll(
                "[Engine] BUG: "
                    .. attachment_name
                    .. " reached equip_attachment as a play -- a door skipped the equip gate. Report this.",
                "Red"
            )
        end
        return false, "not implemented in the engine yet"
    end

    -- Add to unit's attachment list
    if not unit.attachments then
        unit.attachments = {}
    end
    table.insert(unit.attachments, attachment_name)

    -- S27 B1: bind the physical card, in the SAME position. Deliberately here,
    -- immediately after the insert and above everything else: all five refusals
    -- (unit not found / Clumsy / relic slot full / item slot full / S56's
    -- dead-card backstop) returned
    -- ABOVE us, and since S43 / CA-50 removed the Umberland Lantern arm's early
    -- return this function has exactly ONE return left below us — the tail. So
    -- there is no path that inserts a name without settling its GUID. If a new
    -- early return is ever added between here and the tail, it has to sit BELOW
    -- this block for that to stay true.
    --
    -- Only touched when there is something to record, or when the unit already
    -- carries a GUID list that must stay parallel. A two-arg equip on a unit
    -- with no GUIDs leaves the field absent, exactly as before this feature.
    if (type(card_guid) == "string" and card_guid ~= "") or unit.attachment_guids then
        local guids = _guid_list(unit) -- already padded to the new length
        guids[#unit.attachments] = (type(card_guid) == "string") and card_guid or ""
        unit.attachment_guids = guids
    end

    -- Every source_id this equip writes is namespaced to THIS copy of the
    -- card, so a second copy is a second granting source rather than a
    -- re-grant of the first.
    local id_prefix = attachment_source_prefix(unit_id, attachment_name, attachment_occurrence(unit, attachment_name))

    -- Phase 2E: Great Shield — upgrade Shield Wall if unit already has it.
    -- The card's other granted skills (Defense 1) still land via the generic
    -- merge loop below; `skip_skill_grant` keeps the loop from re-registering
    -- the Shield Wall the upgrade branch just handled. (Phase 2H-50 Session 2
    -- fix: the previous early-return dropped Defense in the upgrade path.)
    local skip_skill_grant = nil
    if attachment_name == "Great Shield" then
        -- S66 (G1, owner ruling): the +1 bumps the PRINTED Shield Wall copy
        -- when there is one, else the first granted copy (today's behaviour
        -- on a bare bearer). The bumped RECORD is marked so unequip reverses
        -- the same record -- never a level derived from has_skill, which is
        -- the max across copies since S66 (a printed 1 beside Guardian's
        -- Aegis' 2 would otherwise have been written 3 while its record said
        -- 2, and a reload would have disagreed with the live game).
        -- S78 F2 (R-GS): under a Soul Mimicry that stashed the printed Shield
        -- Wall, the Shield's +1 goes to Soul Mimicry's stand-in -- never onto a
        -- granted copy (Guardian's Aegis', a mimicked one).
        local absorbed = SoulMimicry and SoulMimicry.sync_great_shield and SoulMimicry.sync_great_shield(unit_id)
        local target_sid = nil
        if not absorbed then
            target_sid = EffectRegistry._shield_wall_bump_target(unit_id)
        end
        if absorbed then
            skip_skill_grant = "Shield Wall"
        elseif target_sid then
            local eff = EffectRegistry._effects[target_sid]
            local record = EffectRegistry._skill_record_for_source(unit, unit_id, target_sid, "Shield Wall")
            if record then
                record.level = (record.level or 1) + 1
                record.great_shield_bumped = true
            end
            -- S222: no live entry under Lobotomy (the record carries the bump)
            if eff then
                eff.level = (eff.level or 1) + 1
                -- Re-register template with new level
                Events.off(target_sid)
                if Templates and Templates.register_effect then
                    Templates.register_effect(eff)
                end
            end
            skip_skill_grant = "Shield Wall"
        end
    end

    -- Phase 2E: Umberland Lantern — grant type change and conditional skills
    --
    -- 🔴 S43 / CA-50: this arm used to `return true` right here, which skipped
    -- BOTH the generic merge loop below AND the on_item_equipped fire at the
    -- tail — so the Lantern was the one attachment in the game that fired
    -- neither item event. It now FALLS THROUGH, and `skip_generic_grants`
    -- stands in for the return: the card prints Flying AND Phasing, and the
    -- generic loop would grant both unconditionally, undoing the rank gate this
    -- block exists to apply (Flying for basic/elite, Phasing for basic only).
    -- `Templates.EQUIP_EXTRAS["Umberland Lantern"]` is empty, so the extras
    -- block below is a no-op for it either way, and there is no
    -- `Legacies._handlers["Umberland Lantern"]` (that block is relic-keyed).
    local skip_generic_grants = false
    if attachment_name == "Umberland Lantern" then
        skip_generic_grants = true
        -- Unit becomes Spirit type
        unit.spirit_type = true
        -- Check rank for conditional skill grants
        local card_data = CARD_DB and CARD_DB[unit.card_name]
        local rank = card_data and card_data.rank
        -- Elite or lower gets Flying
        if rank == "basic" or rank == "elite" then
            if not EffectRegistry.holds_skill(unit_id, "Flying") then
                EffectRegistry.grant_skill(unit_id, {
                    source_id = id_prefix .. "Flying",
                    skill_name = "Flying",
                    level = 1,
                    source_type = "attachment",
                    owner = unit.owner or "",
                })
            end
        end
        -- Basic also gets Phasing
        if rank == "basic" then
            if not EffectRegistry.holds_skill(unit_id, "Phasing") then
                EffectRegistry.grant_skill(unit_id, {
                    source_id = id_prefix .. "Phasing",
                    skill_name = "Phasing",
                    level = 1,
                    source_type = "attachment",
                    owner = unit.owner or "",
                })
            end
        end
    end

    -- Phase 2E-3: Trapjaw Chain — register on_move_resolved handler for pull
    -- damage. S69 (D-23): through the one arm, which rehydrate_after_load
    -- also calls -- see EffectRegistry._arm_trapjaw.
    if attachment_name == "Trapjaw Chain" then
        EffectRegistry._arm_trapjaw(unit_id, attachment_occurrence(unit, attachment_name))
    end

    -- Merge attachment skills
    if card and card.skills and not skip_generic_grants then
        for _, skill in ipairs(card.skills) do
            local skill_name = skill.name
            local skill_level = skill.level or 1
            -- S56 / CA-38: a skill DECLARED unimplemented is NOT granted -- no
            -- `unit.skills` entry, no effect, so `has_skill` stays honest and a
            -- HUD paints nothing it cannot back. Said ONCE, on a PLAY only: the
            -- re-equip paths (`transfer_attachments`, the deploy swap and its
            -- rollback, Barter's rollback, `_reequip_snapshot` for Decree of
            -- Valcaris / Deadly Bargain) move an item the seat already owns and
            -- was told about when it was played; announcing again there is
            -- noise. Keyed on the declaration, not `is_skill_implemented` (see
            -- there).
            --
            -- ⚠️ A save/LOAD does not come through here at all:
            -- `rehydrate_after_load` replays `unit.skills` via
            -- `register_unit_skills`. So a save written BEFORE S56 with a dead
            -- item equipped keeps its stale `Penance` entry until that item is
            -- next moved (any unequip strips by `granted_by`; the re-equip then
            -- grants nothing). Known residual, documented in G24; no save
            -- predates S56 in practice (the mod is reloaded fresh each session).
            if EffectRegistry.UNIMPLEMENTED_SKILLS[skill_name] then
                if equip_reason == "play" and printToAll then
                    printToAll(
                        "[Engine] "
                            .. attachment_name
                            .. ": "
                            .. skill_name
                            .. " "
                            .. tostring(skill_level)
                            .. " is not implemented in the engine yet -- not granted.",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
            elseif skill_name ~= skip_skill_grant then
                -- Build grant opts. grant_skill both adds the unit.skills
                -- entry (stamped with granted_by so unequip can find it after
                -- a save/load) and registers the effect.
                local reg_opts = {
                    source_id = id_prefix .. skill_name,
                    skill_name = skill_name,
                    level = skill_level,
                    source_type = card_type == "relic" and "relic" or "attachment",
                    owner = unit.owner or "",
                }
                -- Apply card-specific overrides (e.g., Helm of Wrath conditional Resistance)
                if Templates and Templates.CARD_SKILL_OVERRIDES then
                    local card_overrides = Templates.CARD_SKILL_OVERRIDES[attachment_name]
                    if card_overrides and card_overrides[skill_name] then
                        for k, v in pairs(card_overrides[skill_name]) do
                            reg_opts[k] = v
                        end
                    end
                end
                EffectRegistry.grant_skill(unit_id, reg_opts)
            end
        end
    end

    -- Register extra synthetic skills (e.g., Guardian's Aegis aura).
    --
    -- Through grant_skill, not a bare register: an effect entry is NOT
    -- serialized, so an extra registered directly left nothing behind for
    -- rehydrate_after_load to rebuild and the aura silently died on the next
    -- load. `synthetic = true` records that this skill has no printed
    -- existence — it is a handler hook, not something to show in a skill list.
    if Templates and Templates.EQUIP_EXTRAS and Templates.EQUIP_EXTRAS[attachment_name] then
        for _, extra in ipairs(Templates.EQUIP_EXTRAS[attachment_name]) do
            EffectRegistry.grant_skill(unit_id, {
                source_id = id_prefix .. extra.skill_name,
                skill_name = extra.skill_name,
                level = extra.level or 1,
                source_type = card_type == "relic" and "relic" or "attachment",
                owner = unit.owner or "",
                synthetic = true,
            })
        end
    end

    -- Phase 2F-4: fire on_item_equipped event (for Hammerhaft's Heritage)
    -- S43 / CA-50: with the WHY attached — see ITEM_EVENT_REASONS at the top.
    --
    -- Normalised ABOVE the relic gate, deliberately: a mis-typed reason on a
    -- relic site would otherwise be silent forever, and Stage D's source fence
    -- demands a reason on every call site precisely so a typo is a thing that
    -- can be found. The value is then discarded for a relic, which fires
    -- nothing — relics are not "items you own" for Hammerhaft's purposes.
    -- (`equip_reason` itself is normalised once, above the slot insert, since
    -- S56's dead-card backstop reads it there too.)
    if card_type ~= "relic" then
        Events.fire("on_item_equipped", {
            unit_id = unit_id,
            item_name = attachment_name,
            owner = unit.owner or "",
            reason = equip_reason,
        })
    end

    -- Phase 2H-36: register relic-name-keyed Legacies handlers. These handlers
    -- (e.g., Tempest Scepter's on_attack_resolved LoS-path damage; Everkeep
    -- Reliquary's on_activation_start swap prompt) are keyed by the RELIC
    -- name in Legacies._handlers and would otherwise never fire when a relic
    -- is equipped during play. De-dup per (player, relic) so re-equipping
    -- doesn't double-register.
    EffectRegistry._ensure_relic_legacies(unit_id)

    return true
end

---Unequip the attachment sitting at a specific POSITION in `unit.attachments`.
---
---S27 C6: the by-name removal below takes the FIRST match, which is the only
---removal primitive lua/ had. That is fine while an attachment is just a name,
---and stopped being fine when it started carrying a bound physical card: a
---caller that knows exactly which entry it wants off (the deploy swap's failure
---rollback knows — it created the entry itself) could only ask for a name and
---hope the copy it meant was the earliest one. When it was not, the wrong
---card's binding was stripped and the incoming card's GUID stayed bound to the
---surviving name — two units bound to one card, one card bound to nothing.
---
---`expected_name` is a guard, not a lookup key: the index is authoritative, and
---a mismatch means the list shifted under the caller, so this refuses rather
---than removing something the caller did not ask for. The caller can then fall
---back to the by-name form and be no worse off than before this existed.
---@param unit_id string
---@param index integer 1-based index into unit.attachments
---@param expected_name string|nil refuse unless this is the name at `index`
---@param opts table|nil S43 / CA-50: forwarded verbatim to
---       `unequip_attachment` -- `{ reason = <ITEM_EVENT_REASONS key> }`.
---@return boolean success
---@return string|nil removed_guid the physical card that just came off, or nil
function EffectRegistry.unequip_attachment_at(unit_id, index, expected_name, opts)
    local unit = State.units[unit_id]
    if not unit or not unit.attachments or type(index) ~= "number" then
        return false
    end
    local name = unit.attachments[index]
    if type(name) ~= "string" then
        return false
    end
    if expected_name ~= nil and name ~= expected_name then
        return false
    end
    return EffectRegistry.unequip_attachment(unit_id, name, index, opts)
end

---Fire `on_item_destroyed` for an item that has left play.
---
---S43 / CA-50. THE ONE EMITTER of this event in the whole tree — the tail of
---`unequip_attachment` calls it too. It exists because the two most canonical
---destructions never went through the registry at all: `combat.lua`'s defeat
---sweep and Gift of Flesh push items straight to the discard, so before this
---an "item you own is destroyed" legacy paid out on a Barter return-to-deck and
---not on the unit dying with the item on it.
---
---Relic-gated INSIDE rather than at each call site, for the same reason the
---mutators gate: a relic is claimed and passed around, never "an item you own"
---in the sense these legacies read.
---@param unit_id string the unit the item came OFF (may already be gone from State)
---@param name string the item's card name
---@param owner string|nil the seat that owned it; "" when unknown
---@param reason string|nil one of ITEM_EVENT_REASONS; defaults to "destroy".
---       S121: NO reason pays mastery. July 2026 FAQ p4 (Errata, RULEBOOK,
---       ITEMS): "In this version of the rules (July 2026), destroying items
---       does not grant mastery." (The S53 / CA-30 award on `destroy`, and
---       `Combat.award_item_destroyed_mastery`, are gone.) The reasons still
---       matter to the listeners (Hammerhaft's Heritage).
---@return boolean fired false for a relic (or a nameless item), true otherwise
function EffectRegistry.fire_item_destroyed(unit_id, name, owner, reason)
    if type(name) ~= "string" or name == "" then
        return false
    end
    local resolved = _item_reason(reason, "destroy")
    local card = CARD_DB and CARD_DB[name]
    if card and card.card_type == "relic" then
        return false
    end
    -- S121: July 2026 FAQ p4 Errata ITEMS: "destroying items does not grant
    -- mastery"; FAQ p12 ITEMS, p22 SHATTER, p25 WILL OF THE FORGE ("If I
    -- destroy my own item, does my opponent gain mastery? A: No."). No award.
    Events.fire("on_item_destroyed", {
        unit_id = unit_id,
        item_name = name,
        owner = owner or "",
        reason = resolved,
    })
    return true
end

---Unequip an attachment from a unit.
---@param unit_id string
---@param attachment_name string Card name
---@param index integer|nil Positional selector: remove the entry at this index
---        rather than the first name match. Ignored unless the name at `index`
---        IS `attachment_name`, so a stale index degrades to the by-name
---        behaviour instead of removing the wrong card. Prefer
---        EffectRegistry.unequip_attachment_at, which derives the name from the
---        index and cannot disagree with itself.
---@return boolean success
---@return string|nil removed_guid S27 B1: the physical card that just came
---        off, so the caller can move it. nil when the attachment was unbound.
---        Purely additive — of the 14 call sites exactly one branches on the
---        result (`effects/legacies.lua`, Caldera's Fist) and it reads only the
---        first value.
---@param opts table|nil S43 / CA-50: `{ reason = <ITEM_EVENT_REASONS key> }`,
---        the WHY that reaches `on_item_destroyed`. Absent (or `reason`
---        absent) means `"destroy"` -- the status quo. An unknown reason
---        defaults the same way, with one chat beacon.
function EffectRegistry.unequip_attachment(unit_id, attachment_name, index, opts)
    local unit = State.units[unit_id]
    if not unit or not unit.attachments then
        return false
    end

    -- Read the occurrence BEFORE the removal so it names the same copy equip
    -- named, and so the ID un-granted is always the highest-numbered one —
    -- which leaves every surviving copy's id matching its new position. (The
    -- LIST entry dropped below is the first match — or `index` when the caller
    -- named one — never necessarily the last; see there.)
    local removed_occurrence = attachment_occurrence(unit, attachment_name)
    local id_prefix = attachment_source_prefix(unit_id, attachment_name, removed_occurrence)

    -- Find and remove from attachments list — and, in the SAME loop, from the
    -- parallel GUID list, so the two can never drift apart by construction.
    --
    -- 🔴 Removal here is by INDEX; `attachment_source_prefix` above numbers
    -- copies by NAME (occurrence). They are independent axes and neither needs
    -- to agree with the other. The occurrence was already read, ABOVE this
    -- loop, off the un-mutated list, so dropping an index cannot disturb it.
    -- Do NOT "fix" this to remove the occurrence-th entry: the two copies of a
    -- duplicated card grant identical skills, so the un-grant is indifferent to
    -- which one goes, but the index decides WHICH PHYSICAL CARD moves and
    -- which position every survivor keeps. Aligning them would silently
    -- reorder `unit.attachments` (and therefore every dock offset) whenever the
    -- two copies are not adjacent.
    --
    -- S27 C6: `index`, when the caller supplies one AND it still names the same
    -- card, selects the entry positionally instead. Verified here rather than
    -- trusted, so a list that shifted under the caller degrades to the by-name
    -- walk rather than removing a card nobody asked for.
    if type(index) == "number" and unit.attachments[index] ~= attachment_name then
        index = nil
    end
    local guids = _guid_list(unit)
    local found = false
    local removed_guid = nil
    local new_attachments = {}
    local new_guids = {}
    for i, att_name in ipairs(unit.attachments) do
        local is_target
        if index then
            is_target = (i == index)
        else
            is_target = (att_name == attachment_name) and not found
        end
        if is_target then
            found = true -- remove first match only (or the named index)
            removed_guid = guids[i]
        else
            table.insert(new_attachments, att_name)
            table.insert(new_guids, guids[i])
        end
    end
    if not found then
        return false
    end
    unit.attachments = new_attachments
    -- Same rule as equip: don't materialise a GUID list on a unit that never
    -- had one. `_guid_list` already truncated any over-long tail.
    if unit.attachment_guids then
        unit.attachment_guids = new_guids
    end
    if removed_guid == "" then
        removed_guid = nil -- the sentinel never leaves this file
    end

    -- Phase 2E: Great Shield unequip — downgrade Shield Wall if the
    -- equip-time upgrade branch fired (i.e., unit had native Shield Wall
    -- before Great Shield). The card's other skills (Defense 1) still
    -- get deregistered via the generic loop below; `skip_skill_unregister`
    -- keeps the loop from clobbering the Shield Wall we just downgraded.
    local skip_skill_unregister = nil
    if attachment_name == "Great Shield" then
        -- S66 (G1): reverse the bump on the RECORD equip marked. A record
        -- without the marker but above level 1 on the printed copy is a
        -- pre-S66 save mid-upgrade: downgrade it the old way.
        local bumped = nil -- explicit: MoonSharp bare locals (see has_skill)
        -- S78 F2 (R-GS): under a Soul Mimicry that stashed the printed Shield
        -- Wall, its stand-in is re-sized instead (the list already shrank).
        local absorbed = SoulMimicry and SoulMimicry.sync_great_shield and SoulMimicry.sync_great_shield(unit_id)
        if absorbed then
            skip_skill_unregister = "Shield Wall"
        end
        for _, s in ipairs((not absorbed) and unit.skills or {}) do
            if type(s) == "table" and s.name == "Shield Wall" and s.great_shield_bumped then
                bumped = s
                break
            end
        end
        if not bumped and not absorbed then
            for _, s in ipairs(unit.skills or {}) do
                if type(s) == "table" and s.name == "Shield Wall" and not s.granted_by and (s.level or 1) > 1 then
                    bumped = s
                    break
                end
            end
        end
        if bumped then
            bumped.level = (bumped.level or 2) - 1
            bumped.great_shield_bumped = nil
            local sid = bumped.granted_by or (unit_id .. ":Shield Wall")
            local eff = EffectRegistry._effects[sid]
            if eff then
                eff.level = bumped.level
                Events.off(sid)
                if Templates and Templates.register_effect then
                    Templates.register_effect(eff)
                end
            end
            skip_skill_unregister = "Shield Wall"
        end
    end

    -- Phase 2E: Umberland Lantern unequip — remove conditional skills
    --
    -- 🔴 S43 / CA-50: this arm used to `return true, removed_guid` at its foot,
    -- skipping the generic un-grant loop AND the on_item_destroyed fire. It now
    -- FALLS THROUGH, and `skip_generic_ungrant` stands in for that return: the
    -- card prints Flying AND Phasing, so the generic loop would walk the same
    -- two names again — and through its `_remove_unmarked_grant` fallback it
    -- could strip an UNMARKED Flying belonging to some OTHER source on the same
    -- bearer (a printed Flying on a Spellbound Gargoyle, or a grant written
    -- before provenance markers existed). The provenance walk below is the
    -- Lantern's own and stays exactly as it was.
    local skip_generic_ungrant = false
    if attachment_name == "Umberland Lantern" then
        skip_generic_ungrant = true
        if unit then
            unit.spirit_type = nil
        end
        -- Deregister Flying and Phasing if they were granted. A8: removal is
        -- by PROVENANCE (granted_by == this attachment's source_id), not by
        -- name. The old by-name walk was gated on
        -- `EffectRegistry._effects[source_id]`, which after a save/load was
        -- always nil (register_unit_skills re-registered the grant as native)
        -- — so unequipping a Lantern equipped in a previous session left
        -- Flying and Phasing on the bearer for the rest of the game.
        -- The fallback covers a grant written before markers existed; it
        -- cannot touch a printed Flying, which is what a Lantern on a
        -- Spellbound Gargoyle leaves behind (equip's own guard skipped it).
        for _, skill_name in ipairs({ "Flying", "Phasing" }) do
            if not EffectRegistry.ungrant_skill(unit_id, id_prefix .. skill_name) then
                EffectRegistry._remove_unmarked_grant(unit_id, skill_name, 1)
            end
        end
    end

    -- Remove attachment's skills from unit and deregister effects.
    --
    -- A8: by PROVENANCE, not by name. The old loop stripped the FIRST
    -- unit.skills entry with a matching name, which on a unit carrying the
    -- same skill natively was the NATIVE entry — the printed skill was
    -- destroyed and the attachment's entry survived in its place (with the
    -- attachment's level). ungrant_skill matches granted_by, so a native
    -- entry can never be taken by an un-grant.
    --
    -- ...and when there is no marker to match, fall back to the UNMARKED
    -- entry. A grant written before the marker existed carries none, so
    -- provenance-only removal would leave it on the unit permanently — a
    -- strict regression against the by-name walk it replaced, and one that
    -- every attachment on the table inherits the moment this build is pushed
    -- into a game in progress. `_remove_unmarked_grant` keeps a native entry
    -- safe; see its docstring for how.
    local card = CARD_DB and CARD_DB[attachment_name]
    if card and card.skills and not skip_generic_ungrant then
        for _, skill in ipairs(card.skills) do
            local skill_name = skill.name
            if skill_name ~= skip_skill_unregister then
                if not EffectRegistry.ungrant_skill(unit_id, id_prefix .. skill_name) then
                    EffectRegistry._remove_unmarked_grant(unit_id, skill_name, skill.level or 1)
                end
            end
        end
    end

    -- Deregister extra synthetic skills. These are grants now (they need a
    -- serialized entry to survive a reload), so they come off by provenance
    -- like everything else — a bare deregister would leave the unit.skills
    -- entry behind to be re-registered on the next load.
    if Templates and Templates.EQUIP_EXTRAS and Templates.EQUIP_EXTRAS[attachment_name] then
        for _, extra in ipairs(Templates.EQUIP_EXTRAS[attachment_name]) do
            local source_id = id_prefix .. extra.skill_name
            if not EffectRegistry.ungrant_skill(unit_id, source_id) then
                EffectRegistry.deregister(source_id)
            end
        end
    end

    -- S69 (D-23): Trapjaw Chain's pull handler is a bare Events entry, not a
    -- grant, so nothing above reaches it. Through trapjaw_source, the ONE
    -- spelling of that id (S69 ADJ-13), with the occurrence read before the
    -- removal -- the same copy `id_prefix` names.
    if attachment_name == TRAPJAW then
        Events.off(trapjaw_source(unit_id, removed_occurrence))
    end

    -- Phase 2F-4: fire on_item_destroyed event (for Hammerhaft's Heritage, Caldera's Fist)
    -- S43 / CA-50: through the ONE emitter, which does the relic gate and the
    -- reason normalisation. Below every early return, so an item that never
    -- came off never reports as destroyed (the floor at
    -- spec/effects/legacies_spec.lua:4762).
    EffectRegistry.fire_item_destroyed(unit_id, attachment_name, unit and unit.owner or "", opts and opts.reason)

    return true, removed_guid
end

---Re-dock every attachment card this unit STILL carries at the slot its
---CURRENT index implies.
---
---S28 B2 (#13). `unequip_attachment` above compacts `attachments` and
---`attachment_guids` together, and moves no card. The dock is index-derived
---(`Bridge.RELIC_ATTACH_Z_OFFSET + (index - 1) * 1.0`), so after a MID-LIST
---removal every survivor's index changed and no survivor's CARD did: the third
---item is still parked at the third dock while the engine has it at the
---second. This is the repair, and it reflows what REMAINS — it never touches
---the entry that left.
---
---🔴 EXPLICITLY CALLED, NEVER A HOOK INSIDE `unequip_attachment`. Callers that
---strip several attachments in a row settle the physical layer ONCE, at the
---end — `Phases._deploy_swap_execute` (which unequips BOTH units before either
---equip lands, so a hook would run against a mid-transaction list), and the
---snapshot-and-re-equip pair
---`decree_of_valcaris` / `deadly_bargain` (which strip every attachment and
---then re-dock through `Spells._reequip_snapshot`). A hook would fire an extra
---60-frame unlock window on those same cards for every removal, and two
---coincident UNLOCKED Cards are exactly what TTS auto-groups into a Deck —
---which loses both GUID bindings and destroys the attachment layer. That
---hazard is the whole reason `move_card_to_attachment_slot` grew an explicit
---`slot_index` (S27 C1, phases.lua ~6062).
---
---⚠️ The deploy-swap FAILURE ROLLBACK is deliberately NOT in that list, and an
---earlier draft of this comment wrongly put it there. MEASURED (S28 Stage B
---review): it re-equips from the saved GUIDs and issues NO Bridge call of any
---kind — `phases.lua` says so itself at the site ("the physical cards never
---moved (that happens below, on the success path only)"). So it settles
---nothing, and a unit whose loadout comes back in a different order keeps
---stale docks. That makes it the first genuine CANDIDATE CALLER for this
---function, not an example of a caller that already batches.
---
---⚠️ `transfer_attachments` below unequips in a loop too, and this comment
---first shipped naming it as a fourth site that "moves its own cards when it is
---done". MEASURED (S28 B3), it does not: its SUCCESS path moves NO card at all
---— the binding rides across the unequip/equip pair but nothing ever docks the
---card at the receiving unit — and its slot-full path discards per item, inside
---the loop. The no-hook argument still holds there (a hook would reflow the
---source unit once per removal while it is being stripped to empty), but do NOT
---read that list as evidence something re-docks a transferred card. Nothing
---does; see the note on `transfer_attachments` itself.
---
---🔴 PRECONDITION: **the removal's physical move has already been DISPATCHED.**
---This function reflows the survivors only; if it runs while the removed card
---is still parked, it will slide a survivor on top of it. Callers therefore
---dispatch the removal's physical move FIRST and reflow second — see the
---Shatter resolver in `effects/spells.lua`, which gates the reflow on the
---Bridge reporting that the shattered card was dispatched.
---
---⚠️ DISPATCHED, NOT ARRIVED — and the weaker word is the honest one.
---`Bridge.move_attachment_card_to_discard` returns `true` immediately after a
---fire-and-forget `setPositionSmooth` (bridge.lua ~5467), so the card is still
---in flight when the reflow starts. Nothing in the engine can await the
---arrival, so the gate proves dispatch and no more. Accepted because the
---survivor's dock and the departing card's dock differ by a full 1.0 slide and
---the departing card is travelling AWAY from the docks; the precondition is
---stated at the strength the gate can actually prove.
---
---⚠️ RELICS ARE INCLUDED. Until S99 that diverged from
---`Bridge.attach_relic_to_unit`, which docked a relic at a FIXED
---`RELIC_ATTACH_Z_OFFSET` no matter what index it held: a relic claimed by a
---unit already carrying an item was sent onto the item's card. Since S99 it
---docks by the relic's own index too. The index-derived rule is what the rest of the Bridge
---is sized against: `move_attachment_card_to_discard`'s TOL_Z is derived from
---it ("three attachments, therefore three docks: dz = 2.5, 3.5, 4.5" — that
---sentence lives in the DISCARD SCAN's block comment, bridge.lua ~5501, and an
---earlier draft of this note attributed it to `_compute_attachment_target`,
---which carries no comment of its own). So that is the rule followed here; a
---reflow incidentally separates such a pair. If a relic is ever meant to sit
---somewhere an index cannot express, this function and `attach_relic_to_unit`
---have to change together.
---
---No-op, without erroring, for: an unknown unit, a unit with no attachments,
---a legacy unit with no `attachment_guids` at all (every entry reads as the
---`""` sentinel), and any individual unbound entry. A bound GUID whose object
---is dead is dispatched and no-ops inside the Bridge, which returns the moment
---`getObjectFromGUID` answers nil — so the count below is DISPATCHES, not
---confirmed moves. Never materialises a GUID list on a unit that lacks one:
---`_guid_list` builds a throwaway copy and nothing is written back.
---@param unit_id string|nil nil and unknown ids are the same no-op
---@return integer dispatched how many dock calls were issued
function EffectRegistry.reflow_attachment_cards(unit_id)
    local unit = State.units[unit_id]
    if type(unit) ~= "table" or type(unit.attachments) ~= "table" then
        return 0
    end
    if not (Bridge and Bridge.move_card_to_attachment_slot) then
        return 0
    end
    local guids = _guid_list(unit)
    local dispatched = 0
    for i = 1, #unit.attachments do
        local g = guids[i]
        if type(g) == "string" and g ~= "" then
            -- `i` is passed EXPLICITLY. The Bridge's fallback derives the dock
            -- from `#unit.attachments`, which answers the same number for every
            -- card in this loop and would stack the whole loadout on one point.
            Bridge.move_card_to_attachment_slot(unit_id, g, i)
            dispatched = dispatched + 1
        end
    end
    return dispatched
end

-- =========================================================
-- Attachment transfer (Phase 2F-3)
-- =========================================================

---Transfer attachments from one unit to another.
---
---⚠️ NO PRODUCTION CALLER, MEASURED (S28 B1). The only reader in `lua/` is
---`effects/spells.lua`'s `Spells._deploy_unit`, behind `opts.transfer_attachments`
---— and a grep of `lua/`, `spec/` and `scripts/` for `transfer_attachments =`
---returns nothing, so that flag is never set by anybody. Every other caller is
---a spec calling this function directly. It is kept, and kept correct, because
---the next caller will be a real one (it is the natural primitive for any
---"replace this unit, keep its kit" effect), but do NOT reason from "this ships
---today" when judging a change here, and do NOT conclude from a green suite
---that a fix in it was exercised in a game.
---
---🔴 OPEN GAP, MEASURED S28 B3 AND DELIBERATELY NOT CLOSED HERE (B3 is a tidy
---pass; this is a behaviour change and wants its own spec and its own review).
---S28 B1 (#11) fixed the REFUSED half — an overflowing attachment now sends its
---card to the discard — but the SUCCESSFUL half still moves nothing. The GUID
---is carried across the unequip/equip pair, so the engine keeps knowing which
---card object it is; what never happens is the dock. The card therefore stays
---parked under `from_unit`'s card while `to_unit` lists the attachment, and it
---sits there until that unit is defeated. The repair is the three lines
---`Spells._reequip_snapshot` already runs — re-read the receiving unit, confirm
---the tail really is the name just equipped, then
---`Bridge.move_card_to_attachment_slot(to_unit_id, moved_guid, index)` with the
---index NAMED, never count-derived. It is invisible in play only because
---nothing calls this function yet.
---@param from_unit_id string
---@param to_unit_id string
---@param opts table|nil {exclude_relics=bool, relics_only=bool}
---@return string[] List of transferred attachment names
function EffectRegistry.transfer_attachments(from_unit_id, to_unit_id, opts)
    opts = opts or {}
    local from_unit = State.units[from_unit_id]
    local to_unit = State.units[to_unit_id]
    if not from_unit or not to_unit or not from_unit.attachments then
        return {}
    end

    local transferred = {}
    -- Copy list since unequip modifies it
    local to_transfer = {}
    for _, att_name in ipairs(from_unit.attachments) do
        local att_data = CARD_DB and CARD_DB[att_name]
        local is_relic = att_data and att_data.card_type == "relic"
        local include = true
        if opts.exclude_relics and is_relic then
            include = false
        end
        if opts.relics_only and not is_relic then
            include = false
        end
        if include then
            table.insert(to_transfer, att_name)
        end
    end

    for _, att_name in ipairs(to_transfer) do
        -- S27 B1: carry the GUID across the unequip/equip pair. This is one of
        -- the nine snapshot-and-restore round trips in the codebase; without
        -- the hand-off the binding is destroyed here and the card becomes
        -- unmovable for the rest of the game.
        -- S43 / CA-50: BOTH halves are a `transfer`. The item did not leave
        -- play and nobody played it, so a Hammerhaft seat neither draws for the
        -- equip nor is paid for the unequip.
        local _, moved_guid = EffectRegistry.unequip_attachment(from_unit_id, att_name, nil, { reason = "transfer" })
        local ok = EffectRegistry.equip_attachment(to_unit_id, att_name, moved_guid, { reason = "transfer" })
        if ok then
            table.insert(transferred, att_name)
        else
            -- Slot full: attachment goes to owner's discard, LOGICAL half
            -- first so the Bridge below stacks the card at the height the
            -- pile now has (Bridge.move_attachment_card_to_discard reads
            -- `#State.players[pk].discard`). Same order as combat.lua's
            -- defeat loop, for the same reason.
            local owner = from_unit.owner or (to_unit and to_unit.owner) or "player1"
            if State.players[owner] then
                table.insert(State.players[owner].discard, att_name)
            end

            -- S28 B1 (#11): send the PHYSICAL card after the logical one.
            -- `moved_guid` is what the unequip just handed back, i.e. the exact
            -- object; before this it was dropped on the floor and the card sat
            -- under a unit that no longer carries it, for the rest of the game.
            --
            -- 🔴 Gated on the GUID rather than left to the Bridge's own guard.
            -- The Bridge's other path is a name-and-position scan that needs an
            -- `anchor_pos`, and there is no anchor to give it here: this is not
            -- a defeat, so nothing has captured the losing unit's card position,
            -- and `from_unit` is still on the table with its own dock. Calling
            -- with (nil anchor, nil guid) would just return false one file away.
            -- An unbound attachment is therefore visibly a no-op HERE.
            if moved_guid and moved_guid ~= "" and Bridge and Bridge.move_attachment_card_to_discard then
                Bridge.move_attachment_card_to_discard(owner, att_name, nil, moved_guid)
            end

            -- S43 / CA-50, session owner's ruling: THIS ARM IS A REAL
            -- DESTRUCTION. The item did not reach the receiving unit; it went
            -- to the discard because there was no slot for it. The unequip that
            -- opened the move already fired with reason `transfer`, which
            -- Hammerhaft ignores, so the net for that seat is exactly ONE
            -- payout, here, on the discard. Fired for the unit it came OFF, and
            -- AFTER both halves of the discard (logical then physical) so a
            -- listener reading `State.players[owner].discard` sees it.
            EffectRegistry.fire_item_destroyed(from_unit_id, att_name, owner, "destroy")
        end
    end

    return transferred
end

-- =========================================================
-- Max Health sync
-- =========================================================

---Sync unit.max_health and unit.health after Max Health effects change.
---@param unit_id string
function EffectRegistry._sync_max_health(unit_id)
    -- S69 ADJ-8: set only around rehydrate_after_load's deregister half.
    if EffectRegistry._suppress_max_health_sync then
        return
    end
    local unit = State.units[unit_id]
    if not unit then
        return
    end

    -- The Max Health bonus from registered effects. S66 (G1): the HIGHEST
    -- entry, not the sum -- Amulet of Vigor 3 + Everlasting Heart 5 is +5
    -- (game_rules.md section 5, same-name modifiers).
    local bonus = 0
    local sources = EffectRegistry._by_unit[unit_id]
    if sources then
        for _, sid in ipairs(sources) do
            local eff = EffectRegistry._effects[sid]
            if eff and eff.skill_name == "Max Health" then
                bonus = math.max(bonus, eff.level or 0)
            end
        end
    end

    -- Base HP from unit stats
    local base_hp = unit.stats and unit.stats.hp or 0
    local new_max = base_hp + bonus
    local old_max = unit.max_health or base_hp

    if new_max ~= old_max then
        local delta = new_max - old_max
        local old_health = unit.health
        unit.max_health = new_max
        if delta > 0 then
            -- Increasing max: add bonus health (rule: Max Health +N raises
            -- both current and max).
            unit.health = unit.health + delta
            if GameLog and GameLog.max_health then
                -- S194: a health write outside Combat.apply_damage, so its own line
                pcall(GameLog.max_health, unit_id, old_max, new_max, old_health, unit.health)
            end
        else
            -- S128 (owner call 2026-11-15; S126 did this for Caldera's Fist
            -- only): July 2026 rulebook p27 "Health: A unit's health is their
            -- [HP] minus the damage they have suffered." -- the damage suffered
            -- is what is kept, so losing +HP from ANY source (Shatter, a swap,
            -- Barter / Demanifest returning an item, a transfer, Caldera's
            -- Fist) lowers current health by the HP lost, with no floor of 1.
            -- FAQ p25 WILL OF THE FORGE: "... decreasing its health to 0 or
            -- less, is the unit defeated? A: Yes." -- see
            -- EffectRegistry._settle_hp_loss below. This function is the ONE
            -- writer of max_health after a unit is created (S128 call-site walk:
            -- every +HP gain or loss is a "Max Health" effect registered or
            -- deregistered -- register / deregister / deregister_unit).
            if (EffectRegistry._hp_silent or 0) > 0 then
                -- A unit LEAVING play (deregister_unit, Demanifest): its health is moot and its
                -- bar is about to be reset, so the pre-S128 clamp stands and the
                -- standee is not pushed a second health change.
                unit.health = math.max(1, math.min(unit.health, new_max))
            else
                unit.health = unit.health + delta
                -- S194: the game log's line (a unit leaving play, above, is
                -- not logged: its health is moot and its exit has its own line)
                if GameLog and GameLog.max_health then
                    pcall(GameLog.max_health, unit_id, old_max, new_max, old_health, unit.health)
                end
            end
            if unit.health <= 0 and old_health > 0 then
                EffectRegistry._settle_hp_loss(unit_id)
            end
        end
        -- Push the change to the physical standee. Without this the HUD
        -- stays at base max forever, the engine pre-fills current HP to a
        -- value the HUD can never reach, and on-activation Regeneration
        -- always computes actual=0 (engine sees full HP).
        --
        -- This used to be two bare deltas, ordered by sign. That
        -- double-bumped current on the 390-of-468 standees whose
        -- ModifyMaxHealth also moves current (ModIntegrity check 1):
        -- Citadel Crossbowman 8/8 + Amulet of Vigor (Max Health 3) emitted
        -- ModifyMaxHealth:3, ModifyHealth:3 and landed the bar on 14/11
        -- against an engine holding 11/11 — permanently, because every
        -- later write is a delta too. It only became load-bearing in Stage
        -- D: before standee claims started succeeding, a summoned unit's
        -- model never resolved and these pushes were silent no-ops.
        --
        -- The ordering rationale it carried was also wrong. "Bump max first
        -- so ModifyHealth's upper clamp doesn't reject the +delta" — there
        -- is no upper clamp. Every shipped ModifyHealth body is
        -- `state.health.current = math.max(0, current + amount)`, checked
        -- across all 468 model scripts in the pristine mod JSON.
        --
        -- HudCompat.apply_max_health_delta applies the max delta and then
        -- converges current against a fresh read, which is correct on all
        -- three shipped script variants in both directions. It is NOT
        -- set_health: that one derives the max correction from the max the
        -- model reports, and 390 of 468 report the printed base rather than
        -- what is on the bar (their displayed max lives in an unserialized
        -- `maxHealthMod`). A caller that knows the delta must not ask.
        local hp_delta = unit.health - old_health
        if HudCompat and HudCompat.apply_max_health_delta and getObjectFromGUID and unit.guid then
            local obj = getObjectFromGUID(unit.guid)
            if obj then
                HudCompat.apply_max_health_delta(obj, delta, unit.health, hp_delta)
            end
        end
    end
end

---S128: holds on the lost-+HP defeat (EffectRegistry._settle_hp_loss).
---`_hp_hold` > 0: a batch is open (an attachment swap, its rollback) whose
---intermediate states are not the result -- the units it drops to <= 0 are
---kept in `_hp_pending` and judged when the last hold is released.
---`_hp_silent` > 0: the unit is leaving play or being re-registered
---(deregister_unit, Demanifest's return) -- no defeat at all.
---`_health_follows_hp` (S126): the caller handles the defeat itself
---(Caldera's Fist: the bearer is defeated inside the attack's damage drain).
EffectRegistry._hp_hold = 0
EffectRegistry._hp_silent = 0
EffectRegistry._hp_pending = {}

---S128: a unit whose health a lost +HP took to 0 or less is defeated. July 2026
---FAQ p25, WILL OF THE FORGE: "If a unit is equipped with an item that grants
---an effect that increases [HP] has that item destroyed by the Caldera's Fist
---ability, decreasing its health to 0 or less, is the unit defeated? A: Yes."
---RB p27 "Health: A unit's health is their [HP] minus the damage they have
---suffered." No killer (nobody dealt damage; the opponent scores by the
---mastery rule, as a terrain kill does). Never throws.
---@param unit_id string
---@param done function|nil chained through the defeat (called once, always)
function EffectRegistry._settle_hp_loss(unit_id, done)
    local function finish()
        if done then
            local d = done
            done = nil
            d()
        end
    end
    if EffectRegistry._health_follows_hp or (EffectRegistry._hp_silent or 0) > 0 then
        finish()
        return
    end
    if (EffectRegistry._hp_hold or 0) > 0 then
        EffectRegistry._hp_pending[unit_id] = true
        finish()
        return
    end
    local unit = State.units[unit_id]
    if not unit or type(unit.health) ~= "number" or unit.health > 0 then
        finish()
        return
    end
    if printToAll then
        printToAll(
            tostring(unit.card_name or unit_id) .. " loses its bonus HP and its health falls to 0: it is defeated.",
            { 1, 0.6, 0.4 }
        )
    end
    if Combat and Combat.check_defeat and Combat.process_defeat and Combat.check_defeat(unit_id) then
        local ok = pcall(Combat.process_defeat, unit_id, nil, finish)
        if not ok then
            finish()
        end
        return
    end
    finish()
end

---S128: open a hold (see EffectRegistry._hp_hold).
function EffectRegistry.hold_hp_defeats()
    EffectRegistry._hp_hold = (EffectRegistry._hp_hold or 0) + 1
end

---S128: close a hold; the last one judges, one after another, every unit a
---held loss dropped to 0, then calls `done` (always, once).
---@param done function|nil
function EffectRegistry.release_hp_defeats(done)
    EffectRegistry._hp_hold = math.max(0, (EffectRegistry._hp_hold or 0) - 1)
    local ids = {}
    if EffectRegistry._hp_hold == 0 then
        local pending = EffectRegistry._hp_pending
        EffectRegistry._hp_pending = {}
        for uid in pairs(pending) do
            ids[#ids + 1] = uid
        end
        table.sort(ids)
    end
    local i = 0
    local function step()
        i = i + 1
        if ids[i] then
            EffectRegistry._settle_hp_loss(ids[i], step)
        elseif done then
            local d = done
            done = nil
            d()
        end
    end
    step()
end

-- =========================================================
-- Legacy registration (Phase 2E-3)
-- =========================================================

---Register a legacy card's global effects for a player. Idempotent per
---(player_key, legacy_name): Events.on does NOT dedupe by source_id (it
---appends unconditionally), and rehydrate_after_load runs on every
---onLoad — including every script push during development — so without
---this guard a reload stacks a full duplicate set of legacy handlers
---(e.g. two Relentless Surge prompts on one activation). Mirrors the
---_relic_legacy_registered guard used for relic-name Legacies handlers.
---
---_legacy_registered is module-level (not serialized) so it starts empty on
---every genuine VM reload, while State._legacy_effects IS serialized — so
---the _legacy_registered guard alone cannot stop State._legacy_effects[pk]
---from gaining a duplicate entry across a save/load. The table.insert below
---de-dupes against State._legacy_effects[pk] directly, which is the table
---that actually survives a reload.
---@param player_key string
---@param legacy_name string Card name from CARD_DB (e.g., "Heartlock") or skill name directly
function EffectRegistry.register_legacy(player_key, legacy_name)
    local key = player_key .. ":" .. legacy_name
    if EffectRegistry._legacy_registered[key] then
        return
    end
    EffectRegistry._legacy_registered[key] = true

    -- Store in State (de-duped against State._legacy_effects itself, since
    -- that table -- unlike _legacy_registered above -- survives a save/load
    -- round-trip and would otherwise gain a duplicate entry every reload).
    if not State._legacy_effects[player_key] then
        State._legacy_effects[player_key] = {}
    end
    local already_present = false
    for _, existing in ipairs(State._legacy_effects[player_key]) do
        if existing == legacy_name then
            already_present = true
            break
        end
    end
    if not already_present then
        table.insert(State._legacy_effects[player_key], legacy_name)
    end

    -- Try to look up as card first — iterate its skills
    local card = CARD_DB and CARD_DB[legacy_name]
    if card and card.skills then
        for _, skill in ipairs(card.skills) do
            local sn = type(skill) == "table" and skill.name or skill
            EffectRegistry._dispatch_legacy_skill(player_key, sn)
        end
    else
        -- Direct skill name
        EffectRegistry._dispatch_legacy_skill(player_key, legacy_name)
    end
end

---Dispatch a single legacy skill handler.
---@param player_key string
---@param skill_name string
function EffectRegistry._dispatch_legacy_skill(player_key, skill_name)
    if skill_name == "Undying Will" then
        EffectRegistry._register_undying_will(player_key)
    elseif skill_name == "Fevered Surge" then
        EffectRegistry._register_fevered_surge(player_key)
    elseif skill_name == "Brutal Charge" then
        EffectRegistry._register_brutal_charge(player_key)
    elseif Legacies and Legacies.register then
        Legacies.register(player_key, skill_name)
    end
end

---Undying Will: Fallen allies gain Persist 1.
---
---"Fallen" is a SUBTYPE, never a faction (G5). The previous
---`string.find(card.faction, "Fallen")` gate matched the FACTION "Legion of
---the Fallen", so this granted Persist 1 to all 36 Legion cards instead of
---the 10 carrying the subtype — a free survival skill on ~26 units, applied
---both by the retroactive loop below and by the on-deploy handler (they
---share this one predicate, so both paths are covered).
function EffectRegistry._register_undying_will(player_key)
    local function grant_persist(unit_id)
        local unit = State.units[unit_id]
        if not unit or unit.owner ~= player_key then
            return
        end
        if not EffectRegistry.unit_has_subtype(unit_id, "Fallen") then
            return
        end
        -- The has_skill guard is per-card policy: Persist does not stack, so a
        -- bearer that already has it (printed, or from another source) gains
        -- nothing. grant_skill stamps `granted_by` on the entry it writes so
        -- the grant survives the save/load round-trip AS a grant and stays
        -- removable via EffectRegistry.ungrant_skill.
        if not EffectRegistry.holds_skill(unit_id, "Persist") then
            EffectRegistry.grant_skill(unit_id, {
                source_id = unit_id .. ":legacy:Undying Will:Persist",
                skill_name = "Persist",
                level = 1,
                source_type = "legacy",
                owner = player_key,
            })
        end
    end

    -- Retroactive: grant to existing Fallen units
    for uid, _ in pairs(State.units) do
        grant_persist(uid)
    end

    -- Future: grant on deploy
    Events.on("on_unit_deployed", function(data)
        grant_persist(data.unit_id)
    end, {
        source_id = "legacy:undying_will:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end

---Fevered Surge: non-Seeker allies gain Spell Strike 1 (or +1 if already have it).
---
---Both branches are guarded against re-running. `_legacy_registered` is
---module-level and wiped by a VM reload, so `rehydrate_after_load` re-runs
---this retroactive loop against units that still carry the PREVIOUS session's
---Spell Strike — `has_skill` is truthy, the upgrade branch fires instead of
---grant_skill, and the level climbs by one on every load, unbounded and
---permanently saved (measured 1 → 2 → 3 → 4 over three reloads). grant_skill
---is idempotent per (unit, source, skill) on its own; the upgrade branch
---mutates an entry it did not create, so it needs its own serialized marker.
function EffectRegistry._register_fevered_surge(player_key)
    local function grant_spell_strike(unit_id)
        local unit = State.units[unit_id]
        if not unit or unit.owner ~= player_key then
            return
        end
        local card = CARD_DB and CARD_DB[unit.card_name]
        if card and card.card_type == "seeker" then
            return
        end
        local source_id = unit_id .. ":legacy:Fevered Surge:Spell Strike"
        -- Already applied to this unit — by grant (granted_by) or by an
        -- in-place bump (upgraded_by). Both markers live on the serialized
        -- unit.skills entry, so they survive the reload that wipes
        -- _legacy_registered.
        for _, s in ipairs(unit.skills or {}) do
            if type(s) == "table" and s.name == "Spell Strike" then
                if s.granted_by == source_id or s.upgraded_by == source_id then
                    return
                end
            end
        end
        local existing = EffectRegistry.has_skill(unit_id, "Spell Strike")
        if existing then
            -- Upgrade level: the FIRST record and the FIRST entry, each by
            -- its own level (S66 / G1: has_skill is the max across copies, so
            -- `existing + 1` would have written another copy's level here).
            for _, s in ipairs(unit.skills) do
                if type(s) == "table" and s.name == "Spell Strike" then
                    s.level = s.level + 1
                    s.upgraded_by = source_id
                    break
                end
            end
            -- Update registry
            for _, sid in ipairs(EffectRegistry._by_unit[unit_id] or {}) do
                local eff = EffectRegistry._effects[sid]
                if eff and eff.skill_name == "Spell Strike" then
                    eff.level = (eff.level or 1) + 1
                    break
                end
            end
        else
            EffectRegistry.grant_skill(unit_id, {
                source_id = source_id,
                skill_name = "Spell Strike",
                level = 1,
                source_type = "legacy",
                owner = player_key,
            })
        end
    end

    -- Retroactive
    for uid, _ in pairs(State.units) do
        grant_spell_strike(uid)
    end

    -- Future
    Events.on("on_unit_deployed", function(data)
        grant_spell_strike(data.unit_id)
    end, {
        source_id = "legacy:fevered_surge:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end

---Brutal Charge: +2 POW during charge. The "Knockback 5 on charge attack"
---half is provided via `EffectRegistry.effective_knockback`, which peeks
---at `State.current_activation.is_charging` for the active player's
---Brutal Charge legacy — keeps the push routed through the generic
---Knockback handler so all Knockback sources share one UI prompt.
---
---S52 fix round (F1): the +2 goes to the CHARGING unit only and through the
---virtual `pow_mod` stat. Before, it was added to pow_hit AND pow_graze for
---any unit the holder owned while ANY activation was charging -- so an
---opponent's charge boosted the holder's free hits / Counterattacks against
---it, and a crit (pow_hit + pow_graze + pow_mod) gained +4. Only the charger
---attacks during its own charge, so `unit_id == current_activation.unit_id`
---(the same gate as effective_knockback below) is the card's "allies you own".
---
---S77 F1 (ruling BC-a): "while performing a charge" is the charge's OWN attack.
---A charger can make other attacks while its charge is still open -- a
---Counterattack against a Sentinel that answered its charge attack, a free hit
----- and those are retaliations, not the charge: no +2 (and no Knockback, below).
---Combat.resolve_retaliation marks its read `context.retaliation`.
function EffectRegistry._register_brutal_charge(player_key)
    -- +2 POW (pow_mod: applied once, crit included) to the holder's charger
    Events.on("on_compute_stat", function(payload)
        if payload.stat_name ~= "pow_mod" then
            return
        end
        if type(payload.context) == "table" and payload.context.retaliation == true then
            return
        end
        local unit = State.units[payload.unit_id]
        if not unit or unit.owner ~= player_key then
            return
        end
        -- S160 (delegated ruling 26, replacing ruling 7): "allies YOU OWN" -- an
        -- enemy this seat controls through Entrap the Mind is "just an ally"
        -- (July 2026 FAQ ENTRAP THE MIND), so its charge gets no +2 POW.
        if State.owns and not State.owns(unit, player_key) then
            return
        end
        -- S77: through Phases.is_charging, so a REACTIVE charge (Sentinel,
        -- Unleash) is "performing a charge" too.
        local act = State.current_activation
        local charging = (Phases and Phases.is_charging and Phases.is_charging(payload.unit_id))
            or (act and act.is_charging and act.unit_id == payload.unit_id)
        if charging then
            payload.value = payload.value + 2
        end
    end, {
        source_id = "legacy:brutal_charge_pow:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end

---Return the effective Knockback level for `unit_id` at this moment.
---Combines registered Knockback skills (attachments, unit-native skills)
---with conditional grants — currently only Brutal Charge, which grants
---Knockback 5 to the active player's currently-charging unit. Conditional
---grants do NOT stack with a baseline; the higher of the two wins.
---S77 F1 (ruling BC-a): `ctx.retaliation = true` -- the attack is a
---retaliation / free hit, not the charge's own attack -- reads the baseline
---only (Brutal Charge grants nothing to it).
---@param unit_id string
---@param ctx table|nil { retaliation = boolean }
---@return number Effective level (0 if no Knockback applies)
function EffectRegistry.effective_knockback(unit_id, ctx)
    local base = EffectRegistry.has_skill(unit_id, "Knockback") or 0
    if base == false then
        base = 0
    end
    if type(ctx) == "table" and ctx.retaliation == true then
        return base
    end
    local conditional = 0
    local unit = State.units[unit_id]
    -- S77: Phases.is_charging also reads a REACTIVE charge (Sentinel, Unleash).
    local charging = (Phases and Phases.is_charging and Phases.is_charging(unit_id))
        or (
            State.current_activation
            and State.current_activation.is_charging
            and State.current_activation.unit_id == unit_id
        )
    -- S160 (delegated ruling 26): Brutal Charge's Knockback is for "allies you
    -- own" too -- not for an enemy the seat controls through Entrap the Mind.
    if unit and charging and not (State.owns and not State.owns(unit, unit.owner)) then
        -- State._legacy_effects holds whatever register_legacy was GIVEN:
        -- every production caller passes the CARD name ("Storm's Eye"); a
        -- harness seed may pass the skill name. Match both -- the card's
        -- skills are read from CARD_DB, the same table the +2 POW dispatch
        -- in register_legacy walks (S72, register RP-11 / D-9).
        local legs = State._legacy_effects and State._legacy_effects[unit.owner]
        if legs then
            for _, l in ipairs(legs) do
                if l == "Brutal Charge" or EffectRegistry.card_has_skill(l, "Brutal Charge") then
                    conditional = 5
                    break
                end
            end
        end
    end
    if conditional > base then
        return conditional
    end
    return base
end

---Generic Knockback handler: subscribes once at engine init to
---`on_attack_hit_pre_damage`. On hit/crit_hit, if the attacker has any
---effective Knockback (attachment, unit-native, or Brutal Charge while
---charging), prompts the attacker for a push distance (0..N) and pushes
---the defender directly away. Push fires BEFORE damage application per
---game_rules.md:522. The continuation entry on the event suspends the
---attack flow until the prompt resolves; `_decision_auto_resolver` in
---tests skips the UI and resolves with the configured distance.
---S288: the attacker's Swarm modifier on this attack, as Combat.resolve_attack reads POW (its context), or 0.
---@param data table the on_attack_hit_pre_damage event
---@return number
function EffectRegistry._swarm_pow_now(data)
    if not (StatMods and StatMods.effective_named and State.units[data.attacker_id]) then
        return 0
    end
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local ok, _, named = pcall(StatMods.effective_named, data.attacker_id, "pow_mod", {
        attack_type = data.attack_type,
        attacker_id = data.attacker_id,
        defender_id = data.target_id,
        retaliation = (data.retaliation == true) or nil,
    })
    local slot = ok and type(named) == "table" and named["Swarm"] or nil
    return slot and slot.pos or 0
end

---S288 (December 2026 FAQ p51, KNOCKBACK + SWARM): "Q: If a unit with Knockback and Swarm pushes the defender out
---of engagement with all other allies before dealing damage, does the attacker still gain the [POW] bonus from
---Swarm? A: No." The attack's damage was fixed at the roll, with Swarm's +POW in it; after the push, the Swarm
---modifier is read again and what it lost comes off the damage about to be dealt (`result.damage`, and the
---event's `damage` -- a skill attack's figure, which its emitter applies after this drain). Only Swarm: no other
---conditional POW is re-read here.
---@param data table the on_attack_hit_pre_damage event
---@param swarm_before number EffectRegistry._swarm_pow_now(data) before the push
function EffectRegistry._knockback_swarm_recheck(data, swarm_before)
    if (swarm_before or 0) <= 0 or not State.units[data.target_id] then
        return
    end
    local lost = swarm_before - EffectRegistry._swarm_pow_now(data)
    if lost <= 0 then
        return
    end
    local before = data.result.damage
    data.result.damage = math.max(0, (tonumber(data.result.damage) or 0) - lost)
    if tonumber(data.damage) then
        before = data.damage
        data.damage = math.max(0, data.damage - lost)
    end
    if printToAll then
        local d_now = State.units[data.target_id]
        printToAll(
            "Knockback: "
                .. tostring(d_now.card_name or data.target_id)
                .. " was pushed out of engagement with the attacker's other allies, so Swarm's +"
                .. tostring(lost)
                .. " POW no longer applies (damage "
                .. tostring(before)
                .. " -> "
                .. tostring(tonumber(data.damage) or data.result.damage)
                .. ").",
            { r = 0.8, g = 0.85, b = 1 }
        )
    end
end

function EffectRegistry._register_knockback_generic()
    Events.off("skill:Knockback:generic")
    Events.on("on_attack_hit_pre_damage", function(data)
        if not data or not data.result then
            return
        end
        local rt = data.result.result_type
        if rt ~= "hit" and rt ~= "crit_hit" then
            return
        end
        local n = EffectRegistry.effective_knockback(data.attacker_id, { retaliation = data.retaliation == true })
        if not n or n <= 0 then
            return
        end
        local attacker = State.units[data.attacker_id]
        local defender = State.units[data.target_id]
        if not attacker or not defender then
            return
        end
        local attacker_pos = attacker.position
        -- S205: the attacker's seat pushes. A Heavy defender of the other
        -- side ignores it: no prompt (there is nothing to choose), one line.
        local by = attacker.owner
        if Movement.heavy_ignores(data.target_id, by) then
            Movement.heavy_note(data.target_id, "push")
            return
        end
        if not data.continuations then
            -- Direct-fire caller (tests that don't drain a continuations
            -- queue, or any future caller that fires the event inline).
            -- Apply the push at level n with no prompt — same fallback the
            -- Pull handler uses.
            local swarm0 = EffectRegistry._swarm_pow_now(data)
            Movement.force_push(data.target_id, attacker_pos, n, { by = by })
            EffectRegistry._knockback_swarm_recheck(data, swarm0) -- S288
            return
        end
        table.insert(data.continuations, function(done)
            -- S255 (owner, 2026-12-16): a push that cannot move the target at
            -- all (a base or an obstacle right behind it) raises no prompt;
            -- one line says so. Read here, when the prompt would come up, not
            -- when the hit was rolled.
            if State.units[data.target_id] and Movement.push_room(data.target_id, attacker_pos, n) < 0.05 then
                if printToAll then
                    local d_now = State.units[data.target_id]
                    printToAll(
                        "Knockback: "
                            .. tostring(d_now.card_name or data.target_id)
                            .. " cannot be pushed (a base or an obstacle is right behind it), so no push is offered.",
                        { r = 0.8, g = 0.85, b = 1 }
                    )
                end
                done()
                return
            end
            -- S292 fix round (ring A, owner 2026-12-24): Distract ("Whenever a hit would be scored ... that hit
            -- becomes a critical graze instead") is asked BEFORE the push, and the final result counts: a hit
            -- Distract turned into a critical graze is no hit, so Knockback ("Whenever this unit scores a hit")
            -- does not push. The answer is carried into the damage step (Templates.distract_before_push), so the
            -- carrier is asked once. The push still comes before the damage (FAQ KNOCKBACK).
            local function offer_push()
                EffectRegistry._knockback_offer(data, n, attacker_pos, by, done)
            end
            if Templates and Templates.distract_before_push then
                Templates.distract_before_push(data, function(converted)
                    if converted then
                        if printToAll then
                            local d_now = State.units[data.target_id]
                            printToAll(
                                "Knockback: Distract turned the hit on "
                                    .. tostring((d_now and d_now.card_name) or data.target_id)
                                    .. " into a critical graze, so there is no push.",
                                { r = 0.8, g = 0.85, b = 1 }
                            )
                        end
                        done()
                        return
                    end
                    offer_push()
                end)
                return
            end
            offer_push()
        end)
    end, {
        source_id = "skill:Knockback:generic",
        priority = 3,
    })
end

---S292 fix round (ring A): Knockback's push prompt (or, with no UI bound, the full push), then `done`. Moved
---verbatim out of the on_attack_hit_pre_damage continuation so Distract can be asked first.
---@param data table the on_attack_hit_pre_damage event
---@param n number the Knockback distance
---@param attacker_pos table
---@param by string the pushing seat
---@param done function
function EffectRegistry._knockback_offer(data, n, attacker_pos, by, done)
    local rt = data.result and data.result.result_type
    if UI_Decision and UI_Decision.show_knockback_prompt then
        UI_Decision.show_knockback_prompt({
            attacker_id = data.attacker_id,
            target_id = data.target_id,
            max_inches = n,
            -- S93 (M6): the hit this push precedes, for the bot's kill read
            -- S260 (fault 1): the emitter's landing figure when it sends one (a skill attack's extra)
            -- S312 (triage6 R2): + the riders (Devastate / Rend) the damage site adds after this push, peeked (nothing
            -- latched); 0 once they are in the figure already
            pending_damage = (tonumber(data.damage) or data.result.damage or 0)
                + (
                    (Templates and Templates.peek_attack_riders)
                        and Templates.peek_attack_riders(
                            data.attacker_id,
                            data.target_id,
                            data.attack_type,
                            data.result
                        )
                    or 0
                ),
            pending_result = rt,
            on_resolve = function(distance)
                -- S268: the push's on_move_resolved carries a queue
                -- drained BEFORE done(), so a Hazardous tick that kills
                -- the defender (Last Wail's offer included) completes
                -- before the attack goes on to its damage.
                local conts = {}
                if distance and distance > 0 and State.units[data.target_id] then
                    local swarm0 = EffectRegistry._swarm_pow_now(data)
                    Movement.force_push(data.target_id, attacker_pos, distance, { by = by, continuations = conts })
                    EffectRegistry._knockback_swarm_recheck(data, swarm0) -- S288
                end
                Events.drain_continuations(conts, done, "on_move_resolved")
            end,
        })
    else
        -- No UI bound (unit tests with State._decision_auto_resolver
        -- set to nil): fall back to applying the full push so the
        -- engine behaves predictably without a UI layer.
        local conts = {}
        local swarm0 = EffectRegistry._swarm_pow_now(data)
        Movement.force_push(data.target_id, attacker_pos, n, { by = by, continuations = conts })
        EffectRegistry._knockback_swarm_recheck(data, swarm0) -- S288
        Events.drain_continuations(conts, done, "on_move_resolved")
    end
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

function EffectRegistry.reset()
    EffectRegistry._effects = {}
    EffectRegistry._gen = 0
    EffectRegistry._by_unit = {}
    EffectRegistry._suspended = {}
    EffectRegistry._open_loans = {}
    EffectRegistry._relic_legacy_registered = {}
    EffectRegistry._legacy_registered = {}
    EffectRegistry._hp_hold = 0
    EffectRegistry._hp_silent = 0
    EffectRegistry._hp_pending = {}
    -- Re-register engine-wide skill handlers that aren't keyed to a
    -- specific unit or player (currently only the generic Knockback
    -- handler). Spec before_each runs Events.reset() then this; the call
    -- here lets specs that exercise an attack path get the handler for
    -- free without an explicit init step.
    EffectRegistry._register_knockback_generic()
    EffectRegistry._register_mystic_reverberation()
    EffectRegistry._register_necrophage()
    EffectRegistry._register_convoke_fallen()
    EffectRegistry._register_spirit_master_net()
    EffectRegistry._register_deaths_whisper_net()
end

---S73: Mystic Reverberation's ONE engine-wide on_spell_resolved listener
---(effects/mystic_reverberation.lua), re-armed wherever the generic Knockback
---handler is -- a wiped bus (the harness's s21_env: Events.reset() then this
---reset) and a reload's rehydrate. Nil-safe: that module loads after this one
---and a spec may not require it. Idempotent (the module offs its own id).
function EffectRegistry._register_mystic_reverberation()
    if MysticReverberation and MysticReverberation.register then
        MysticReverberation.register()
    end
end

---S74: Necrophage's two per-seat on_activation_start listeners
---(effects/necrophage.lua), re-armed with the Mystic Reverberation listener
---above, for the same two callers. Nil-safe (that module loads after this one)
---and idempotent (the module offs its own ids).
function EffectRegistry._register_necrophage()
    if Necrophage and Necrophage.register then
        Necrophage.register()
    end
end

---S215: Death's Whisper's two per-seat on_unit_defeated listeners
---(Legacies.register_deaths_whisper_net), re-armed with the ones below, for the
---same two callers. Nil-safe (legacies.lua loads after this one) and idempotent.
function EffectRegistry._register_deaths_whisper_net()
    if Legacies and Legacies.register_deaths_whisper_net then
        Legacies.register_deaths_whisper_net()
    end
end

---S77: Convoke Fallen's two per-seat on_unit_defeated listeners
---(effects/convoke.lua), re-armed with the two above, for the same two
---callers. Nil-safe (that module loads after this one) and idempotent.
function EffectRegistry._register_convoke_fallen()
    if ConvokeFallen and ConvokeFallen.register then
        ConvokeFallen.register()
    end
end

-- Track which (player_key, relic_name) pairs have had their Legacies handler
-- auto-registered. Legacies handlers for relics like Tempest Scepter and
-- Everkeep Reliquary are keyed by RELIC NAME (not skill name), so they're
-- not reached through register_legacy's skill iteration. equip_attachment
-- invokes them once per (player, relic) and de-dupes via this table to
-- avoid double-firing on re-equip cycles.
EffectRegistry._relic_legacy_registered = EffectRegistry._relic_legacy_registered or {}

-- Track which (player_key, legacy_name) pairs have already been registered
-- via register_legacy. Not serialized (module-level only, like the table
-- above) so a genuine script reload starts empty and re-registers once;
-- protects against a live setup-time register_legacy call followed by a
-- rehydrate_after_load (or a double rehydrate) double-registering.
EffectRegistry._legacy_registered = EffectRegistry._legacy_registered or {}

-- S143 fix round: arm the Spirit Master activation-end net at load (re-armed by
-- reset() and rehydrate_after_load, which a wiped bus goes through).
EffectRegistry._register_spirit_master_net()
