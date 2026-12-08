-- Necrophage (Barrow Defiler, the griza precon). S74, register D-2.
--
--   "Whenever this unit activates, you may banish a unit from any discard
--   pile. This unit gains all the abilities of the banished unit until the end
--   of its activation."
--
-- Owner rulings (S74, settled):
--   N1  "abilities" = the banished card's printed SKILLS only, never its stats.
--   N2  each copied skill keeps its printed level from that card.
--   N3  a copied skill whose trigger is activation START does not fire this
--       activation: the moment has passed. Nothing here has to suppress it --
--       the grant lands after on_activation_start's fire took its sorted
--       handler copy (Events._sorted_handlers), so a handler the grant
--       registers is never in that fire. The same reading covers a copied
--       Frenzied: its compulsion is snapshotted at activation start
--       (`frenzied_must_charge`, Actions.begin_activation), before the grant,
--       so it compels no charge this activation (S74 delegated owner ruling).
--   N4  a copied skill with no engine code (UNIMPLEMENTED_SKILLS) is copied
--       and inert: grant_skill registers it and no DEFINITIONS table answers.
--   N5  a copied Necrophage is inert this activation (N3).
--   N6  same-name skills do not stack (G34): has_skill is the max, and the
--       copy is its own `granted_by` entry, so the ungrant never touches the
--       printed one.
--   N7  candidates: every card in ANY player's discard whose CARD_DB
--       card_type is "unit" or "seeker"; the banish goes to that card's
--       OWNER's banish pile (the pile it sat in), logically and physically.
--   N8  copied AP skills are usable this activation (APSkills reads has_skill).
--   N9  "you may": a `necrophage` pick at the Defiler owner's seat at
--       activation start, Decline on btn1; S92 (M5-ctl-3 / -10): a DRIVEN
--       bot is asked like any seat (queued only when its policy would pick:
--       Necrophage.bot_would_pick), an undriven bot declines; no candidates,
--       no prompt.
--   N10 the copy ends with the activation on every route (G37) -- an
--       activation-effect RECORD (`Spells.arm_activation_effect("necrophage")`)
--       whose builder ungrants at on_activation_end and whose abandon hook
--       ungrants on every other route (State.end_activation_if_active: the
--       Defiler dying, return-to-hand; game over) and on a reload with no
--       activation. A
--       reload mid-activation rebuilds it (Flow.settle_logical); the grant
--       itself rebuilds from unit.skills (EffectRegistry.rehydrate_after_load).
--       A reload AT the prompt is Flow class B: nothing was banished yet.
--
-- TWO engine-wide on_activation_start listeners, one OWNED per seat
-- (`skill:Necrophage:<pk>`, priority 3), not one per bearer: an owned
-- priority-3 handler is what Events.fire_ordered captures for the section 14.4
-- order prompt (G35), and a per-seat owner puts the trigger in its controller's
-- bucket without a per-unit registration that a defeat or a reload would have
-- to clean up. Each fires for the activating unit its seat CONTROLS
-- (`unit.owner`, so an Entrapped Defiler asks its controller) when it has
-- Necrophage. Registered at module load -- the load-bearing site: a TTS
-- reload re-runs this file, and the pristine-events snapshot carries it --
-- and re-armed by EffectRegistry.reset() (after a spec's Events.reset). The
-- re-arm in EffectRegistry.rehydrate_after_load is a BELT, redundant after
-- module load (as for the Mystic Reverberation listener). Idempotent.
--
-- Dual-armed like Soul Tethering (effects/legacies.lua): on the production
-- arm (Actions.begin_activation with a continuation) the offer is ONE queued
-- thunk whose done() releases the drain, and the action menu comes from
-- Phases._action_activate's continuation once. On the bare sync arm (no
-- continuations table: harness / spec callers) it raises inline and its
-- terminal chains back to the menu itself.

Necrophage = {}

Necrophage.SKILL = "Necrophage"
Necrophage.DECISION = "necrophage"
Necrophage.KIND = "necrophage"
Necrophage.MARK = ":necrophage:"

local SEATS = { "player1", "player2" }

---The `granted_by` id of one copied skill: `<uid>:necrophage:<skill>`.
---@param unit_id string
---@param skill_name string
---@return string
function Necrophage.source_id(unit_id, skill_name)
    return tostring(unit_id) .. Necrophage.MARK .. tostring(skill_name)
end

---A candidate's pick value: `<owner>|<card name>` -- the owner is part of the
---answer, so the same name in both discards is unambiguous (Consume Carcass
---fixes the owner first for the same reason).
---@param owner string
---@param card_name string
---@return string
function Necrophage.key(owner, card_name)
    return tostring(owner) .. "|" .. tostring(card_name)
end

---@param key any
---@return string|nil owner
---@return string|nil card_name
function Necrophage.parse_key(key)
    if type(key) ~= "string" then
        return nil, nil
    end
    local bar = key:find("|", 1, true)
    if not bar then
        return nil, nil
    end
    return key:sub(1, bar - 1), key:sub(bar + 1)
end

---@param card_name string
---@return boolean
local function _is_unit_card(card_name)
    local c = CARD_DB and CARD_DB[card_name]
    return type(c) == "table" and (c.card_type == "unit" or c.card_type == "seeker")
end

---Every banishable card: per discard (player1's, then player2's), each unit /
---seeker NAME once, in pile order. Deterministic -- the pick list must not
---shuffle between renders.
---@return table[] { owner, card_name, key }
function Necrophage.candidates()
    local out = {}
    for _, owner in ipairs(SEATS) do
        local p = State.players and State.players[owner]
        local seen = {}
        for _, name in ipairs((p and p.discard) or {}) do
            if type(name) == "string" and not seen[name] and _is_unit_card(name) then
                seen[name] = true
                table.insert(out, { owner = owner, card_name = name, key = Necrophage.key(owner, name) })
            end
        end
    end
    return out
end

---Card-pick entries for the seat `pk`: the label says whose discard, never a
---seat colour (the badge names the seat).
---@param pk string
---@return table[] { label, name }
function Necrophage.entries(pk)
    local out = {}
    for _, c in ipairs(Necrophage.candidates()) do
        local whose = (c.owner == pk) and "your discard" or "opponent's discard"
        table.insert(out, { label = c.card_name .. " (" .. whose .. ")", name = c.key })
    end
    return out
end

---The banished card's printed skills, { name, level } (N1 / N2).
---@param card_name string
---@return table[]
function Necrophage.skills_of(card_name)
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

---Move one copy of `card_name` from `owner`'s discard to `owner`'s banish:
---the logical lists first, then the physical card (the Bridge mirror stacks by
---the banish list's post-insert length). Consume Carcass's resolver does the
---same move (S74 gave it the same physical mirror); the mirror is Runefold's.
---S213: reported through the banish seam (Spells.note_banished), `by` the
---Defiler's controller.
---@param owner string
---@param card_name string
---@param by string|nil the seat whose Necrophage banishes
---@return boolean moved
local function _banish_from_discard(owner, card_name, by)
    local p = State.players[owner]
    if not p or type(p.discard) ~= "table" then
        return false
    end
    local removed = false
    for i, c in ipairs(p.discard) do
        if c == card_name then
            table.remove(p.discard, i)
            removed = true
            break
        end
    end
    if not removed then
        return false
    end
    p.banish = p.banish or {}
    table.insert(p.banish, card_name)
    if Spells and Spells.note_banished then
        Spells.note_banished(by, card_name, { owner = owner, from = "discard", source = Necrophage.SKILL })
    end
    -- S92 (RP-10, fix round): the same handling as Consume Carcass's mirror,
    -- which does the same move. A miss OR a throw is retried (retrying
    -- `move_card_from_discard_to_banish` is safe: it re-scans the pile and
    -- moves at most one card per call); only the spent retries print the
    -- by-hand line (with the last fault, if any) and raise the attention.
    if Bridge and Bridge.move_card_from_discard_to_banish then
        local last_err = nil
        local function try_move()
            local ok, res = pcall(Bridge.move_card_from_discard_to_banish, owner, card_name)
            if not ok then
                last_err = res
                return false
            end
            return res ~= false
        end
        local function exhausted()
            -- The logical move stands; the table card was not found.
            if printToAll then
                local what = (last_err == nil)
                        and ("the physical card " .. card_name .. " was not found in the discard")
                    or ("the physical banish of " .. card_name .. " failed: " .. tostring(last_err))
                printToAll(
                    "[Necrophage] " .. what .. " -- move it to the banish pile by hand.",
                    { r = 1, g = 0.6, b = 0.3 }
                )
            end
            if State.note_attention then
                State.note_attention({
                    source = "Necrophage",
                    card = card_name,
                    seat = owner,
                    class = "retry_failed",
                    believed = "in " .. tostring(owner) .. "'s banish pile",
                })
            end
        end
        if Bridge.retry_physical then
            Bridge.retry_physical(try_move, exhausted)
        elseif not try_move() then
            exhausted()
        end
    end
    return true
end
-- S92 fix round: exported for its spec (the retry + attention arms).
Necrophage._banish_from_discard = _banish_from_discard

---Forget every copy source a record's builder listed in
---Spells._activation_effects (the abandon hook and the commit's failure path).
---@param d table the record's data
local function _forget_sources(d)
    for _, sid in ipairs((type(d) == "table" and type(d.sources) == "table" and d.sources) or {}) do
        for i = #Spells._activation_effects, 1, -1 do
            if Spells._activation_effects[i] == sid then
                table.remove(Spells._activation_effects, i)
            end
        end
    end
end

---Ungrant every copy a record lists.
---@param d table the record's data
local function _ungrant_all(d)
    if type(d) ~= "table" or type(d.target_id) ~= "string" or type(d.sources) ~= "table" then
        return
    end
    for _, sid in ipairs(d.sources) do
        if type(sid) == "string" then
            EffectRegistry.ungrant_skill(d.target_id, sid)
        end
    end
end

---The commit: banish, then copy every printed skill (N1 / N2), with the
---ungrant ARMED FIRST -- a record that cannot be armed means nothing is
---banished or granted, so a failure can never leave a permanent copy.
---@param unit_id string the Defiler
---@param pk string its controller
---@param owner string the discard's owner
---@param card_name string
---@return boolean committed
function Necrophage.commit(unit_id, pk, owner, card_name)
    local unit = State.units[unit_id]
    if not unit or not _is_unit_card(card_name) then
        return false
    end
    local found = false
    for _, c in ipairs(Necrophage.candidates()) do
        if c.owner == owner and c.card_name == card_name then
            found = true
            break
        end
    end
    if not found then
        return false
    end
    local skills = Necrophage.skills_of(card_name)
    local sources = {}
    for _, sk in ipairs(skills) do
        table.insert(sources, Necrophage.source_id(unit_id, sk.name))
    end
    local rec = Spells
        and Spells.arm_activation_effect
        and Spells.arm_activation_effect(Necrophage.KIND, {
            target_id = unit_id,
            sources = sources,
            owner = pk,
            card_name = card_name,
        })
    if not rec then
        return false
    end
    -- Defensive only: the candidates() match above read the same discard list
    -- _banish_from_discard reads, so this cannot fail today. If it ever does,
    -- leave nothing armed: the record AND the copy sources its builder listed.
    if not _banish_from_discard(owner, card_name, pk) then
        Spells.drop_activation_effect(rec.sid)
        _forget_sources(rec.data)
        return false
    end
    local gained = {}
    for _, sk in ipairs(skills) do
        EffectRegistry.grant_skill(unit_id, {
            source_id = Necrophage.source_id(unit_id, sk.name),
            skill_name = sk.name,
            level = sk.level,
            source_type = "necrophage",
            owner = pk,
        })
        table.insert(gained, sk.name .. " " .. tostring(sk.level))
    end
    if printToAll then
        printToAll(
            "[Necrophage] "
                .. tostring(unit.card_name or unit_id)
                .. " banishes "
                .. card_name
                .. " and gains "
                .. ((#gained > 0) and table.concat(gained, ", ") or "no abilities")
                .. " until the end of its activation.",
            { r = 0.75, g = 0.6, b = 1 }
        )
    end
    return true
end

---The listener body for the seat `pk`.
---@param pk string
---@param data table the on_activation_start payload
function Necrophage._on_activation_start(pk, data)
    if type(data) ~= "table" then
        return
    end
    local uid = data.unit_id
    local unit = uid and State.units[uid]
    if not unit or unit.owner ~= pk then
        return
    end
    if not EffectRegistry.has_skill(uid, Necrophage.SKILL) then
        return
    end
    local act = State.current_activation
    if not act or act.unit_id ~= uid then
        return
    end
    -- S66 m9 (Call the Fallen's rule): a queued thunk is a captured section
    -- 14.4 trigger, so never queue one whose `run` could only call done() --
    -- no candidate. A queued no-op still forced a `concurrent_trigger_side`
    -- order prompt on the human (S74 review, lens 1 MINOR 1). M5-ctl-3 (S92): a bot
    -- seat is asked like any seat now (Bot.SPECIFIC.necrophage), so its
    -- thunk is a real trigger, not a no-op.
    if #Necrophage.candidates() == 0 then
        return
    end
    -- M5-ctl-10: an undriven bot declines, as before S92. S92 fix round (m-5):
    -- a driven bot's thunk is queued only when its policy would pick a card
    -- (Necrophage.bot_would_pick, set by the bot; nil-safe) -- a bot decline
    -- must not cost the human a concurrent_trigger_side question.
    -- S152: a REMOTE seat's thunk is queued like a human's (State.bot_picks).
    if State.bot_picks and State.bot_picks(pk) then
        if State.bot_undriven and State.bot_undriven(pk) then
            return
        end
        if type(Necrophage.bot_would_pick) == "function" then
            local okp, want = pcall(Necrophage.bot_would_pick, pk, uid, Necrophage.entries(pk))
            if okp and want == false then
                return
            end
        end
    end

    local thunk_arm = type(data.continuations) == "table"

    local function activation_live()
        return State.current_activation == act and State.units[uid] ~= nil
    end

    local function run(done)
        local closed = false
        local raise_returned = false
        -- One-shot terminal: reachable from the drain's pcall, the callback,
        -- on_refused and revalidate.
        local function finish()
            if closed then
                return
            end
            closed = true
            done()
            -- The SYNC arm owes the menu (nothing else raises it there); the
            -- thunk arm's drain terminal raises it once. Only after a prompt
            -- was actually raised, and only into a free slot.
            if not thunk_arm and raise_returned and not State.pending_decision then
                if Phases and Phases._handoff_if_activation_ended and Phases._handoff_if_activation_ended(pk) then
                    return
                end
                if State.current_activation and Phases and Phases._prompt_action then
                    Phases._prompt_action()
                end
            end
        end

        if not activation_live() or #Necrophage.candidates() == 0 then
            finish()
            return
        end

        State.enqueue_decision({
            type = "necrophage",
            player_key = pk,
            context = {
                unit_id = uid,
                card_name = unit.card_name,
                entries = Necrophage.entries(pk),
            },
            revalidate = function(entry)
                if not activation_live() then
                    finish()
                    return false
                end
                local entries = Necrophage.entries(pk)
                if #entries == 0 then
                    finish()
                    return false
                end
                entry.context.entries = entries
                return true
            end,
            on_refused = function()
                finish()
            end,
            callback = function(choice)
                -- "decline", junk, nil, a key not on offer: decline.
                local want = type(choice) == "table" and choice.card_name or nil
                local owner, card_name = Necrophage.parse_key(want)
                if owner and card_name and activation_live() then
                    Necrophage.commit(uid, pk, owner, card_name)
                end
                finish()
            end,
        })
        raise_returned = true
    end

    if thunk_arm then
        table.insert(data.continuations, run)
        return
    end
    run(function() end)
end

---(Re-)register the two per-seat listeners. Idempotent.
function Necrophage.register()
    if not (Events and Events.on and Events.off) then
        return
    end
    for _, pk in ipairs(SEATS) do
        local sid = "skill:Necrophage:" .. pk
        Events.off(sid)
        Events.on("on_activation_start", function(data)
            Necrophage._on_activation_start(pk, data)
        end, {
            source_id = sid,
            owner = pk,
            priority = 3,
            description = Necrophage.SKILL,
        })
    end
end

-- The activation-effect record (G37): data = { target_id = the Defiler,
-- sources = the copies' granted_by ids, owner = the controller, card_name =
-- the banished card (for a reader; nothing keys off it) }. The builder
-- ungrants at on_activation_end; the abandon hook ungrants on every route
-- that ends an activation without that event (State.end_activation_if_active,
-- game over) and on a reload with no live activation. The ungrant is what
-- removes a copy's handlers (ungrant_skill -> deregister -> Events.off). The
-- builder ALSO lists every source in Spells._activation_effects so the spells
-- cleanup Events.off's them: a BELT, redundant after the ungrant, as Soul
-- Tethering's is (effects/legacies.lua) -- it only matters for an ungrant
-- that found no unit. Guarded: a spec may load this file without
-- effects.spells.
if Spells and Spells._effect_builders then
    Spells._effect_base_sid[Necrophage.KIND] = function(d)
        return tostring(d.target_id) .. ":necrophage:cleanup"
    end

    Spells._effect_builders[Necrophage.KIND] = function(rec)
        local d = rec.data
        if type(d.target_id) ~= "string" or type(d.sources) ~= "table" then
            error("necrophage record without target_id / sources")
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
            _ungrant_all(d)
        end, {
            source_id = rec.sid,
            owner = d.owner,
            priority = 3,
        })
    end

    Spells._effect_abandon[Necrophage.KIND] = function(rec)
        local d = rec.data or {}
        _ungrant_all(d)
        _forget_sources(d)
    end
end

Necrophage.register()
