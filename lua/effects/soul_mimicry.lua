-- Soul Mimicry (channel 3, elite, Legion of the Fallen). S78, D-3 batch 4.
--
--   "Choose an ally. Until the end of the activation, it has the abilities of
--   another ally within 6 inches instead of its own."
--
-- Delegated rulings (S78, the session owner):
--   SM-a  slot 1 = an ally the caster owns (no rank / type restriction is
--         printed, so a Seeker is a legal answer); slot 2 = ANOTHER ally the
--         caster owns, rim-to-rim within 6" of the first (Movement.is_within).
--   SM-b  "abilities" = SKILLS. Until the end of the CURRENT activation the
--         first ally's own PRINTED skills are suppressed and it has the second
--         ally's PRINTED skills at their printed levels. Skills its attachments
--         and relics grant stay (they are the item's, not the unit's); stats
--         are unchanged. Everything restores exactly at activation end.
--   SM-c  no second ally within 6": slot 1 has no candidate, so the card is
--         not offerable (the walk / liveness probe refuse it pre-charge).
--
-- THE SUPPRESSION. A unit's own printed skills are exactly the UNMARKED
-- `unit.skills` entries (no `granted_by`: grant_skill marks every grant --
-- attachments, relics, legacies, Necrophage, Soul Tethering -- and the deploy
-- copies the card's printed list unmarked). They are STASHED on the
-- activation-effect record (G37) and removed from `unit.skills`, and their
-- registry effects (`<uid>:<name>`, register_unit_skills' native id) are
-- deregistered -- which Events.off's their handlers. So every reader agrees
-- without a single new gate: `has_skill` (registry AND its unit.skills
-- fallback), the templated / stat-mod handlers, the APSkills menu, the
-- engine-wide listeners that ask has_skill, and a reload's
-- rehydrate_after_load (it re-registers from unit.skills, where the stash is
-- not). The copies are ordinary grants (`<uid>:soul_mimicry:<skill>`, the
-- Necrophage shape), so the same restore that puts the stash back ungrants
-- them.
--
-- THE RESTORE (one function, idempotent): ungrant the copies, put the stashed
-- entries back at their original indices, re-register them
-- (register_unit_skills skips every id already live). Run by the record's
-- on_activation_end handler (priority 3, before the spells cleanup at 4) and
-- by its abandon hook on every route that ends an activation without that
-- event (State.end_activation_if_active, game over, a reload with no live
-- activation). A recast on a unit already mimicking restores the first cast
-- before applying the second.
--
-- Two residuals, recorded. (1) The restored printed effects register at the
-- END of `_by_unit` / the event lists, so for the rest of the game their
-- registration sequence (G35's last tie-break) sits after the unit's item
-- effects -- the order a reload would rebuild from unit.skills differs. (2) A
-- copied skill whose trigger is on_activation_end itself is in that fire's
-- sorted copy and still runs after the priority-3 ungrant (Events.fire's
-- snapshot; Templates' is_primary gate fails open once the entry is gone).

SoulMimicry = {}

SoulMimicry.CARD = "Soul Mimicry"
SoulMimicry.EFFECT = "soul_mimicry"
SoulMimicry.KIND = "soul_mimicry"
SoulMimicry.MARK = ":soul_mimicry:"
SoulMimicry.RANGE_INCHES = 6

---The `granted_by` id of one copied skill: `<uid>:soul_mimicry:<skill>`.
---@param unit_id string
---@param skill_name string
---@return string
function SoulMimicry.source_id(unit_id, skill_name)
    return tostring(unit_id) .. SoulMimicry.MARK .. tostring(skill_name)
end

---A card's printed skills, { name, level } -- SM-b's "at their levels".
---
---Ruling SM-d (S78 F1, the session owner): Soul Mimicry copies the source's
---PRINTED CARD_DB skills -- never skills the source itself has gained (an
---item's, a legacy's, another Soul Mimicry's copy, a Necrophage gain). Read
---off CARD_DB, not the source's live `unit.skills`, for exactly that reason.
---@param card_name string
---@return table[]
function SoulMimicry.printed_skills(card_name)
    local out = {}
    local card = CARD_DB and CARD_DB[card_name]
    for _, sk in ipairs((card and card.skills) or {}) do
        local sn = type(sk) == "table" and sk.name or sk
        local lv = type(sk) == "table" and (sk.level or 1) or 1
        if type(sn) == "string" then
            table.insert(out, { name = sn, level = lv })
        end
    end
    return out
end

---Can `source_id` lend its abilities to `target_id` (SM-a)? Two different
---units on the board, the same controller, rim-to-rim within 6".
---@param target_id any
---@param source_id any
---@return boolean
function SoulMimicry.pair_ok(target_id, source_id)
    if type(target_id) ~= "string" or type(source_id) ~= "string" or target_id == source_id then
        return false
    end
    local t, s = State.units[target_id], State.units[source_id]
    if not t or not s or t.owner ~= s.owner then
        return false
    end
    return Movement.is_within(target_id, source_id, SoulMimicry.RANGE_INCHES) and true or false
end

---Slot 1's predicate (SM-c): the ally has at least one partner to copy.
---@param target_id string
---@return boolean
function SoulMimicry.has_partner(target_id)
    for uid in pairs(State.units) do
        if SoulMimicry.pair_ok(target_id, uid) then
            return true
        end
    end
    return false
end

-- S78 F1 (F-3): Great Shield bumps the bearer's PRINTED Shield Wall in place
-- (registry.lua equip_attachment, `great_shield_bumped`) instead of granting its
-- own. Stashing that entry whole took the Shield's +1 away with the unit's own
-- skill, and an unequip mid-mimicry found no marked record to lower, so the
-- restore brought back Shield Wall 2 for good. The `upgraded_by` treatment,
-- applied to the Shield: the stash keeps the printed level (one less, mark
-- cleared), the Shield's own Shield Wall 1 is granted under the Shield's id
-- (so an unequip ungrants it by provenance), and the restore re-bumps only
-- while a Great Shield is still equipped.
--
-- S78 F2 (R-GS), generalised to N Shields and to Shields that come and go
-- mid-mimicry. OUTSIDE mimicry every Great Shield bumps the printed entry once
-- (two Shields: printed 1 -> 3, one mark; registry.lua), and on a bearer with no
-- Shield Wall the first Shield grants Shield Wall 1 and the second bumps that.
-- So while the printed entry is stashed:
--   * the stash holds the UNBUMPED printed level (the marked level less one per
--     equipped Shield) and flags the item `shield_wall`;
--   * ONE stand-in grant, under the first Shield copy's id, carries level N --
--     N Great Shields equipped now, exactly what N Shields give a bearer with no
--     Shield Wall of its own;
--   * equip_attachment / unequip_attachment of a Great Shield ask
--     `SoulMimicry.sync_great_shield` FIRST: while such a stash is live it
--     re-sizes the stand-in to the new N and the registry bumps / lowers
--     nothing (never a granted copy such as Guardian's Aegis' Shield Wall);
--   * the restore drops the stand-in and puts the printed entry back at its
--     printed level plus N-now, marked when N-now > 0 -- what a bearer that
--     had equipped those N Shields outside mimicry would hold.
local GREAT_SHIELD = "Great Shield"
local SHIELD_WALL = "Shield Wall"

---The stand-in's grant id: the bearer's first Great Shield copy's Shield Wall.
---@param unit_id string
---@return string
local function _great_shield_sid(unit_id)
    return EffectRegistry.attachment_source_prefix(unit_id, GREAT_SHIELD, 1) .. SHIELD_WALL
end

---How many Great Shields `unit` has equipped.
---@param unit table
---@return integer
local function _great_shield_count(unit)
    local n = 0
    for _, a in ipairs((unit and unit.attachments) or {}) do
        if a == GREAT_SHIELD then
            n = n + 1
        end
    end
    return n
end

---Re-size the stand-in to the Shields equipped now (none: no stand-in).
---@param uid string
local function _sync_standin(uid)
    local unit = State.units[uid]
    if not unit then
        return
    end
    EffectRegistry.ungrant_skill(uid, _great_shield_sid(uid))
    local n = _great_shield_count(unit)
    if n > 0 then
        EffectRegistry.grant_skill(uid, {
            source_id = _great_shield_sid(uid),
            skill_name = SHIELD_WALL,
            level = n,
            source_type = "attachment",
            owner = unit.owner or "",
        })
    end
end

---The live soul_mimicry record on `target_id`, if any.
---@param target_id string
---@return table|nil
local function _record_on(target_id)
    for _, r in ipairs(State.activation_spell_effects or {}) do
        if type(r) == "table" and r.kind == SoulMimicry.KIND and type(r.data) == "table" then
            if r.data.target_id == target_id then
                return r
            end
        end
    end
    return nil
end

---Forget every copy source a record's builder listed in
---Spells._activation_effects (the belt, as Necrophage's).
---@param d table
local function _forget_sources(d)
    for _, sid in ipairs((type(d) == "table" and type(d.sources) == "table" and d.sources) or {}) do
        for i = #Spells._activation_effects, 1, -1 do
            if Spells._activation_effects[i] == sid then
                table.remove(Spells._activation_effects, i)
            end
        end
    end
end

---Undo one record's effect on its unit. Idempotent: the stash and the sources
---are emptied on the record it is handed, so a second call is a no-op.
---@param d table the record's data (read through Spells._live_effect_record)
function SoulMimicry.restore(d)
    if type(d) ~= "table" or type(d.target_id) ~= "string" then
        return
    end
    local stash = type(d.stash) == "table" and d.stash or {}
    local sources = type(d.sources) == "table" and d.sources or {}
    d.stash = {}
    d.sources = {}
    local uid = d.target_id
    local unit = State.units[uid]
    if not unit then
        return
    end
    for _, sid in ipairs(sources) do
        if type(sid) == "string" then
            EffectRegistry.ungrant_skill(uid, sid)
        end
    end
    unit.skills = unit.skills or {}
    table.sort(stash, function(a, b)
        return (a.index or 0) < (b.index or 0)
    end)
    for _, item in ipairs(stash) do
        local entry = item.entry
        if entry ~= nil then
            -- A Fevered Surge level bump rides on the printed entry
            -- (`upgraded_by`); while it was stashed the legacy held a plain
            -- grant under the same id (SoulMimicry.apply, or a reload's
            -- legacy re-run). The restored bump is the real one: drop it.
            if type(entry) == "table" and type(entry.upgraded_by) == "string" then
                EffectRegistry.ungrant_skill(uid, entry.upgraded_by)
            end
            -- S78 F1 (F-3): the Shield's stand-in comes off; the bump goes
            -- back on the printed entry only if the Shield is still equipped
            -- (an unequip mid-mimicry already ungranted the stand-in).
            -- S78 F2 (R-GS): + one per Shield equipped NOW, marked when any.
            if (item.shield_wall or item.great_shield) and type(entry) == "table" then
                EffectRegistry.ungrant_skill(uid, _great_shield_sid(uid))
                local n = _great_shield_count(unit)
                if n > 0 then
                    entry.level = (entry.level or 1) + n
                    entry.great_shield_bumped = true
                else
                    entry.great_shield_bumped = nil
                end
            end
            local at = math.max(1, math.min(tonumber(item.index) or (#unit.skills + 1), #unit.skills + 1))
            table.insert(unit.skills, at, entry)
        end
    end
    EffectRegistry.register_unit_skills(uid)
    SoulMimicry.shed_excess_items(uid)
end

---S78 F3 (ruling SM-e): after the restore, a unit can hold more ITEMS than its
---restored slots allow -- a copied Man-at-Arms (Astaris Battlemaster's, Auric
---Evenhand's) let it take a second item mid-mimicry, and the copy is gone now.
---The engine had NO over-slot handling anywhere (the item cap is only ever an
---equip-time check: registry.lua equip_attachment, phases.lua _slot_caps,
---spells.lua _can_equip_item), so per the ruling: the most recently equipped
---excess item (the LAST non-relic in `unit.attachments` -- an equip appends)
---comes off through the existing unequip path (so Great Shield's Shield Wall
---and every other attachment hook run), goes to its owner's DISCARD (logical
---first, then the physical card, Shatter's order and anchor), the survivors
---are reflowed, and one chat line says so. Reason "returned": not a destroy,
---so no mastery and no Hammerhaft's Heritage echo. Relics are untouched (their
---cap is 1 for everyone). Never throws.
---
---Ruling SM-f (the mirror): a bearer whose PRINTED Man-at-Arms is suppressed
---by the mimicry keeps both items it already holds -- nothing sheds at apply.
---The slot loss is temporary and the cap is an equip-time check, so it binds
---only new equips during the mimicry; the restore gives the slot back.
---@param uid string
---@return integer shed how many items came off
function SoulMimicry.shed_excess_items(uid)
    local unit = State.units[uid]
    if not unit or type(unit.attachments) ~= "table" then
        return 0
    end
    local cap = EffectRegistry.has_skill(uid, "Man-at-Arms") and 2 or 1
    local shed = 0
    for _ = 1, #unit.attachments do
        local items = {}
        for i, name in ipairs(unit.attachments) do
            local card = CARD_DB and CARD_DB[name]
            if not (card and card.card_type == "relic") then
                items[#items + 1] = { index = i, name = name }
            end
        end
        if #items <= cap then
            break
        end
        local last = items[#items]
        local anchor = Spells._attachment_anchor_pos and Spells._attachment_anchor_pos(unit) or nil
        local came_off, removed_guid =
            EffectRegistry.unequip_attachment_at(uid, last.index, last.name, { reason = "returned" })
        if not came_off then
            break
        end
        shed = shed + 1
        local owner = unit.owner
        if owner and State.players[owner] then
            table.insert(State.players[owner].discard, last.name)
        end
        local moved = false
        if Bridge and Bridge.move_attachment_card_to_discard then
            local ok_m, m = pcall(Bridge.move_attachment_card_to_discard, owner, last.name, anchor, removed_guid)
            moved = ok_m and m == true
        end
        if moved and EffectRegistry.reflow_attachment_cards then
            pcall(EffectRegistry.reflow_attachment_cards, uid)
        end
        if printToAll then
            printToAll(
                "[Soul Mimicry] "
                    .. tostring(unit.card_name or uid)
                    .. " no longer has the item slot for "
                    .. last.name
                    .. " -- it goes to the discard pile.",
                { r = 0.75, g = 0.6, b = 1 }
            )
        end
    end
    return shed
end

---S78 F2 (R-GS): asked by EffectRegistry.equip_attachment / unequip_attachment
---for a Great Shield, AFTER the attachment list changed. While a live Soul
---Mimicry stash on `unit_id` holds its printed Shield Wall, the Shield's bump has
---nowhere legal to land (the printed entry is stashed, and a granted copy --
---Guardian's Aegis', a mimicked one -- is not the Shield's to bump), so the
---stand-in is re-sized to the Shields equipped now and this answers true: the
---registry then bumps / lowers nothing. False (no such stash): the normal path.
---@param unit_id string
---@return boolean absorbed
function SoulMimicry.sync_great_shield(unit_id)
    local rec = _record_on(unit_id)
    if not rec then
        return false
    end
    local live = Spells._live_effect_record(rec)
    local stash = type(live) == "table" and type(live.data) == "table" and live.data.stash or nil
    for _, item in ipairs(type(stash) == "table" and stash or {}) do
        if type(item) == "table" and (item.shield_wall or item.great_shield) then
            _sync_standin(unit_id)
            return true
        end
    end
    return false
end

---Apply Soul Mimicry: `target_id` has `source_id`'s printed skills instead of
---its own until the end of the current activation. The record is ARMED FIRST
---(the Necrophage rule): a record that cannot be armed means nothing changed,
---so no failure can leave a permanent suppression or copy.
---@param target_id string
---@param source_id string
---@param pk string the caster
---@return boolean applied
---@return string|nil reason
function SoulMimicry.apply(target_id, source_id, pk)
    if not State.current_activation then
        return false, "no activation is in progress"
    end
    if not SoulMimicry.pair_ok(target_id, source_id) then
        return false, "the two allies must be different allies within 6 inches of each other"
    end
    local target, source = State.units[target_id], State.units[source_id]
    if target.owner ~= pk then
        return false, "the chosen unit is not your ally"
    end

    -- A recast on a unit already mimicking: the first cast ends here.
    local prior = _record_on(target_id)
    if prior then
        local live = Spells._live_effect_record(prior)
        _forget_sources(live.data)
        SoulMimicry.restore(live.data)
        Spells.drop_activation_effect(prior.sid)
    end

    local stash = {}
    for i, s in ipairs(target.skills or {}) do
        local granted = type(s) == "table" and s.granted_by ~= nil
        if not granted and (type(s) == "string" or type(s) == "table") then
            local copy = s
            local shield_wall = false
            if type(s) == "table" then
                copy = {}
                for k, v in pairs(s) do
                    copy[k] = v
                end
                -- S78 F1 / F2 (R-GS): stash the PRINTED level; each equipped
                -- Shield's +1 is the Shield's (one bump per Shield).
                if copy.name == SHIELD_WALL then
                    shield_wall = true
                    -- Every equipped Shield bumped it once (the printed entry
                    -- exists from deploy); the mark alone undercounts after an
                    -- unequip of one of two (registry.lua clears it then).
                    local n = _great_shield_count(target)
                    if n > 0 then
                        copy.level = math.max(1, (copy.level or 1) - n)
                    end
                    copy.great_shield_bumped = nil
                end
            end
            table.insert(stash, { index = i, entry = copy, shield_wall = shield_wall or nil })
        end
    end
    local skills = SoulMimicry.printed_skills(source.card_name)
    local sources = {}
    for _, sk in ipairs(skills) do
        table.insert(sources, SoulMimicry.source_id(target_id, sk.name))
    end
    local rec = Spells.arm_activation_effect(SoulMimicry.KIND, {
        target_id = target_id,
        source_unit_id = source_id,
        source_card = source.card_name,
        owner = pk,
        stash = stash,
        sources = sources,
    })
    if not rec then
        return false, "the effect could not be armed"
    end

    -- Suppress: out of unit.skills, and their native effects deregistered.
    local kept = {}
    local names = {}
    for _, s in ipairs(target.skills or {}) do
        if type(s) == "table" and s.granted_by ~= nil then
            table.insert(kept, s)
        else
            local sn = type(s) == "table" and s.name or s
            if type(sn) == "string" then
                names[sn] = true
            end
        end
    end
    target.skills = kept
    for sn in pairs(names) do
        EffectRegistry.deregister(target_id .. ":" .. sn)
    end
    -- A Fevered Surge bump (`upgraded_by`, the legacy's +1 written onto the
    -- printed Spell Strike) is the LEGACY's, not the unit's: with the printed
    -- entry stashed, the legacy's own shape is a fresh Spell Strike 1 under the
    -- same id -- exactly what its retroactive loop grants a unit without one
    -- (registry.lua _register_fevered_surge), and what a reload's re-run would
    -- grant here. The restore ungrants it before the bumped entry goes back.
    for _, item in ipairs(stash) do
        local e = item.entry
        if type(e) == "table" and type(e.upgraded_by) == "string" and type(e.name) == "string" then
            EffectRegistry.grant_skill(target_id, {
                source_id = e.upgraded_by,
                skill_name = e.name,
                level = 1,
                source_type = "legacy",
                owner = target.owner,
            })
        end
    end

    -- S78 F1 / F2 (R-GS): the Shields' own Shield Wall (level N) while the
    -- printed entry is stashed.
    for _, item in ipairs(stash) do
        if item.shield_wall then
            _sync_standin(target_id)
            break
        end
    end

    local gained = {}
    for _, sk in ipairs(skills) do
        EffectRegistry.grant_skill(target_id, {
            source_id = SoulMimicry.source_id(target_id, sk.name),
            skill_name = sk.name,
            level = sk.level,
            source_type = "soul_mimicry",
            owner = pk,
        })
        table.insert(gained, sk.name .. " " .. tostring(sk.level))
    end
    if printToAll then
        local copied = (#gained > 0) and table.concat(gained, ", ") or "none"
        local line = "[Soul Mimicry] "
            .. tostring(target.card_name or target_id)
            .. " has the abilities of "
            .. tostring(source.card_name or source_id)
            .. " ("
            .. copied
            .. ") instead of its own until the end of the activation."
        -- S222 fix round (R1): a unit under Lobotomy holds the copies on its record only (EffectRegistry.register
        -- refuses it): they would apply when the loss ends, but both end with this activation, and the restore of
        -- the loss runs first (priority 1) and this copy's restore right after -- so none of them ever applies.
        if EffectRegistry.abilities_lost and EffectRegistry.abilities_lost(target_id) then
            line = "[Soul Mimicry] "
                .. tostring(target.card_name or target_id)
                .. " takes the abilities of "
                .. tostring(source.card_name or source_id)
                .. " ("
                .. copied
                .. ") instead of its own, but it has lost all its abilities until the end of the activation"
                .. " (Lobotomy): the copied abilities do not apply, and the copy ends with the activation."
        end
        printToAll(line, { r = 0.75, g = 0.6, b = 1 })
    end
    return true, nil
end

-- =========================================================
-- The definition (the card's only one: the S34 stub was deleted at the S78
-- merge) and the resolver
-- =========================================================

if Spells and Spells.DEFINITIONS then
    Spells.DEFINITIONS[SoulMimicry.CARD] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = SoulMimicry.EFFECT,
        -- S78 F1: NOT one-slot sugar -- this is a two-slot def, and every cast
        -- door prefers `target_slots` (the ordered walk) over the sugar. The
        -- def-level `target_filter` only names slot 1's side for a reader that
        -- consults the def-level field alone; it describes neither slot 2 nor
        -- the pair relation (SoulMimicry.pair_ok).
        target_filter = "owned_allies",
        target_slots = {
            {
                kind = "unit",
                filter = "owned_allies",
                prompt = "Soul Mimicry -- which ally takes on another's abilities?",
                -- SM-c: an ally with nobody within 6" to copy is no answer,
                -- so a board with no such pair offers the card nothing.
                candidate_filter = function(unit_id)
                    return SoulMimicry.has_partner(unit_id)
                end,
            },
            {
                kind = "unit",
                filter = "owned_allies",
                prompt = "Soul Mimicry -- whose abilities does it have (an ally within 6 inches)?",
                candidate_filter = function(unit_id, answers)
                    return SoulMimicry.pair_ok(answers and answers[1], unit_id)
                end,
            },
        },
    }
end

-- [1] the ally that changes, [2] the ally it copies: positional, so an
-- ignoring Spell Immunity on EITHER voids the whole cast rather than sliding
-- [2] into [1] (Spells.ANCHOR_TARGET_EFFECTS' all-or-nothing).
if Spells and Spells.ANCHOR_TARGET_EFFECTS then
    Spells.ANCHOR_TARGET_EFFECTS[SoulMimicry.EFFECT] = true
end

if Spells and Spells._resolvers then
    Spells._resolvers[SoulMimicry.EFFECT] = function(_def, targets, player_key)
        local ok, why = SoulMimicry.apply(targets and targets[1], targets and targets[2], player_key)
        if not ok and printToAll then
            printToAll("[Soul Mimicry] " .. tostring(why) .. " -- nothing changes.", { r = 1, g = 0.6, b = 0.3 })
        end
    end
end

-- The activation-effect record (G37): data = { target_id, source_unit_id,
-- source_card (readers only), owner, stash = { { index, entry } } (the
-- suppressed printed entries, verbatim), sources = the copies' granted_by ids }.
if Spells and Spells._effect_builders then
    Spells._effect_base_sid[SoulMimicry.KIND] = function(d)
        return tostring(d.target_id) .. ":soul_mimicry:restore"
    end

    Spells._effect_builders[SoulMimicry.KIND] = function(rec)
        local d = rec.data
        if type(d.target_id) ~= "string" or type(d.sources) ~= "table" or type(d.stash) ~= "table" then
            error("soul_mimicry record without target_id / sources / stash")
        end
        for _, sid in ipairs(d.sources) do
            local listed = false
            for _, s in ipairs(Spells._activation_effects) do
                if s == sid then
                    listed = true
                    break
                end
            end
            if not listed then
                table.insert(Spells._activation_effects, sid)
            end
        end
        Events.on("on_activation_end", function()
            SoulMimicry.restore(Spells._live_effect_record(rec).data)
        end, {
            source_id = rec.sid,
            owner = d.owner,
            priority = 3,
        })
    end

    Spells._effect_abandon[SoulMimicry.KIND] = function(rec)
        local d = Spells._live_effect_record(rec).data or {}
        _forget_sources(d)
        SoulMimicry.restore(d)
    end
end
