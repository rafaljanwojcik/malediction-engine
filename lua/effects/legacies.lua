-- Legacies: legacy card effect handlers for Phase 2F-4.
-- Depends on: Config, CARD_DB, State, Events, Phases, Movement, Engagement,
--             Combat, Actions, EffectRegistry, Spells, SpellsSwift, ResolutionStack.
-- Each legacy skill registers global event handlers for the owning player.

Legacies = {}

-- =========================================================
-- Registration dispatch (called from EffectRegistry._dispatch_legacy_skill)
-- =========================================================

---@type table<string, function>
Legacies._handlers = {}

---Register a legacy skill's handlers for a player.
---@param player_key string
---@param skill_name string
---@return boolean registered
function Legacies.register(player_key, skill_name)
    local handler = Legacies._handlers[skill_name]
    if handler then
        handler(player_key)
        return true
    end
    return false
end

-- =========================================================
-- Shared helper: fault-tolerant Bridge/live-TTS calls on a path to a
-- terminal (unifying defect, 2026-08-05 whole-branch review). G1 requires
-- any Bridge call sitting on a path that MUST reach a terminal (done(),
-- finish(), or the chain-back to Phases._prompt_action /
-- Phases._handoff_if_activation_ended) to be pcall-wrapped, with the
-- terminal still called UNCONDITIONALLY afterwards. This wraps the pcall +
-- failure-beacon boilerplate that pattern needs at each call site -- it does
-- NOT call the terminal itself; the caller is still responsible for that,
-- unconditionally, right after invoking this.
-- =========================================================

---Run a Bridge (or other live-TTS-touching) call without letting a fault in
---it escape the caller. On failure, prints a chat beacon (so a real fault is
---never silent) and returns false; the caller must still reach its own
---terminal afterwards regardless of the result.
---@param label string Chat-beacon prefix, e.g. "[Relentless Surge] physical discard mirror failed for player1"
---@param fn function
---@return boolean ok
---
---S92 (RP-10): `attention`, when given, is raised (State.note_attention,
---class "desync") on a failure -- passed by the PHYSICAL MIRROR sites, whose
---throw leaves the table behind State; the overlay-restore sites pass none (a
---missing overlay is cosmetic, not a disagreement).
---@param attention table|nil { source, card, seat, believed }
local function guarded_bridge_call(label, fn, attention)
    local ok, err = pcall(fn)
    if not ok and printToAll then
        printToAll(label .. ": " .. tostring(err), { 1, 0.5, 0.5 })
    end
    if not ok and type(attention) == "table" and State.note_attention then
        attention.class = "desync"
        State.note_attention(attention)
    end
    return ok
end

-- S194: the game log's line for a legacy that resolves visibly on the table.
-- Public facts only: a card still hidden (a peek, a draw, a card discarded from
-- the hand) is never named; a card the effect REVEALS is.
local function glog(text)
    if GameLog and GameLog.note then
        GameLog.note(text)
    end
    if rawget(_G, "Cues") and Cues.legacy_line then
        pcall(Cues.legacy_line, text)
    end -- S264 table cue
end
local function gseat(pk)
    if GameLog and GameLog.seat then
        return GameLog.seat(pk)
    end
    return tostring(pk)
end

---Owner ruling 2026-12-23 (Warding Insight after Ark's Vision drew the card): Warding Insight ("look at the top card
---of your deck. Place it on the top or bottom of your deck.") whose looked-at card Ark's Vision revealed and DREW (its
---on_cards_peeked `payload.arks_vision.drawn`, final once the take reported) stops there: "it" is the card looked at,
---now in hand; no second look at the next card. A card revealed and not drawn (not a spell: +2 echo, left on top) is
---still placed as before. True (and says so in the log) when the effect stops. Warding Insight only: the ruling named
---no other card, and Death's Whisper still shows the new top card (an open question for the owner, docs/decisions.md).
---@param name string the effect's name, for the log line
---@param player_key string
---@param looked string|nil the card looked at (deck[1] when the look was fired)
---@param payload table|nil the on_cards_peeked payload
---@return boolean
function Legacies._look_drawn_by_arks_vision(name, player_key, looked, payload)
    local av = type(payload) == "table" and payload.arks_vision or nil
    if not (type(av) == "table" and av.drawn and av.index == 1 and looked ~= nil and av.name == looked) then
        return false
    end
    local line = name
        .. ": "
        .. gseat(player_key)
        .. " looked at the top card and Ark's Vision drew it; nothing left to place (the card looked at is in hand,"
        .. " no second look)"
    glog(line)
    if printToAll then
        printToAll("[" .. name .. "] Ark's Vision drew the card looked at: nothing to place.", { 0.8, 0.8, 1 })
    end
    return true
end
local function gunit(uid)
    if GameLog and GameLog.unit_name then
        return GameLog.unit_name(uid)
    end
    return tostring(uid)
end
---Death's Whisper / Warding Insight: a look at the top card (never named).
local function glog_peek(source, pk, bottom)
    glog(
        source
            .. ": "
            .. gseat(pk)
            .. " looks at the top card of their deck and "
            .. (bottom and "puts it on the bottom" or "keeps it on top")
    )
end

---S92 (RP-10): the legacies' hand -> discard mirror. The four sites (Relentless
---Surge, Liastrum Transmuter, Andravon's Protection, Soul Tethering) called
---`Bridge.discard_hand_card_by_name` and DROPPED its return, so a card the hand
---zone had not re-read yet stayed in the hand bar with nothing said -- the same
---silent `false` as Spelleater's. Now through
---`Bridge.discard_hand_card_with_retry` (retry, honest line, attention); the
---bare call is kept only for a Bridge double that predates the helper. Still
---called inside `guarded_bridge_call`, which keeps the G1 wrap for that arm.
---@param player_key string
---@param card_name string
---@param source string
function Legacies._mirror_hand_discard(player_key, card_name, source)
    if Bridge.discard_hand_card_with_retry then
        Bridge.discard_hand_card_with_retry(player_key, card_name, source)
    else
        Bridge.discard_hand_card_by_name(player_key, card_name)
    end
end

---S193 (online test 2026-12-05, item 4.3): a damage-prevention prompt is up
---for `chooser_pk` and the OTHER seat's damage is held until it answers. Online
---the prompt is painted for the chooser only, so the waiting seat saw nothing
---happen (B16: "From Blue's seat nothing said the damage was pending"). Tell
---it, privately (Bridge.tell), WITHOUT naming the reaction: the line says that
---a choice is pending, not which card or legacy offers it.
---
---Online only: in hot seat the one human at the table is looking at the
---prompt. Not for a bot chooser (it answers in the same flow, so there is no
---wait to report). Never throws (a chat line must not unwind a damage drain).
---@param chooser_pk string the seat whose choice the damage waits on
function Legacies._tell_damage_waiting(chooser_pk)
    if State.hot_seat ~= false then
        return
    end
    if State.is_bot and State.is_bot(chooser_pk) then
        return
    end
    if not (Bridge and Bridge.tell) then
        return
    end
    local waiting_pk = (chooser_pk == "player1") and "player2" or "player1"
    local seat = (Bridge.seat_word and Bridge.seat_word(chooser_pk)) or tostring(chooser_pk)
    pcall(Bridge.tell, waiting_pk, "Waiting for " .. tostring(seat) .. ": a reaction to the damage", {
        r = 0.75,
        g = 0.85,
        b = 1,
    })
end

-- S92 fix round: the wrapper is exported for its spec only (the attention arm
-- is reachable only through a Bridge double, so a spec drives it directly).
Legacies._guarded_bridge_call = guarded_bridge_call

---S92 fix round: a destroyed attachment's dock -> discard mirror, for
---Everlasting Heart and Caldera's Fist, which DROPPED a `false` from
---`Bridge.move_attachment_card_to_discard` (the card left at its dock, the
---discard listing it). Retried (Bridge.retry_physical); a later success calls
---`on_late`; spent -> one chat line and the attention signal. `moved_set`
---(GUIDs / objects already sent, shared across a loop) is passed on as the
---scan's exclusion and grows with every success. Never throws.
---@param owner string
---@param name string
---@param anchor_pos table|nil
---@param guid string|nil
---@param source string
---@param moved_set table|nil
---@param on_late function|nil
---@return boolean moved_now the FIRST try's result
function Legacies._discard_attachment_with_retry(owner, name, anchor_pos, guid, source, moved_set, on_late)
    moved_set = moved_set or {}
    local first = true
    local moved_now = false
    local function try_move()
        local is_first = first
        first = false
        local ok, key = Bridge.move_attachment_card_to_discard(owner, name, anchor_pos, guid, moved_set)
        if ok then
            if key ~= nil then
                moved_set[key] = true
            end
            if is_first then
                moved_now = true
            elseif on_late then
                pcall(on_late)
            end
        end
        return ok and true or false
    end
    local function exhausted()
        if printToAll then
            printToAll(
                "["
                    .. tostring(source)
                    .. "] "
                    .. tostring(name)
                    .. " was destroyed, but its card could not be moved to "
                    .. tostring(owner)
                    .. "'s discard pile -- it is still wherever it was. Move it by hand.",
                { 1, 0.5, 0.5 }
            )
        end
        if State.note_attention then
            State.note_attention({
                source = source,
                card = name,
                seat = owner,
                class = "retry_failed",
                believed = "in " .. tostring(owner) .. "'s discard pile",
            })
        end
    end
    if Bridge.retry_physical then
        Bridge.retry_physical(try_move, exhausted)
    elseif not try_move() then
        exhausted()
    end
    return moved_now
end

-- =========================================================
-- Shared helper: the point a unit's attachment docks are measured from
-- (S44 / CA-52). Caldera's Fist and Everlasting Heart both destroy an item
-- and both have to hand `Bridge.move_attachment_card_to_discard` an anchor.
-- =========================================================

---The point every one of a unit's attachment docks is measured from.
---
---`Bridge.move_attachment_card_to_discard`'s name-and-position scan — the only
---route left for an attachment with no bound GUID, which is still the normal
---state for anything equipped by Barter or Call to Arms — is unusable without
---this, and returns false rather than guessing. The defeat path gets its anchor
---from combat.lua; a non-defeat path has to derive it itself.
---
---Two-step resolution, and the two steps are NOT interchangeable: the unit CARD
---sits in the deployed row and the standee is out on the board, so falling
---straight to `unit.position` while a card exists points the scan several feet
---from every dock and it finds nothing.
---
---⚠️ DELIBERATELY NOT NAMED `_attachment_anchor_pos`. That is the name
---`effects/spells.lua` gives its own file-local copy (and `combat.lua` carries a
---third, inline, in its defeat sweep). The build concatenates every module into
---ONE chunk, so a same-named file-level local here would SHADOW spells.lua's for
---every module that loads after this one. Harmless today — the three
---implementations agree — but the shadow would be invisible the day one of them
---changes, so the name differs on purpose. If a fourth copy is ever needed, that
---is the point to promote one of them onto a module table instead.
---
---pcall-wrapped because the wrapper may belong to a destroyed object, where
---touching any field faults in a way a truth test cannot catch.
---@param unit table|nil
---@return table|nil position {x=,y=,z=} or the legacy {x,y,z} array; nil when
---        neither anchor is available (the scan is then unusable and the caller
---        should pass nil rather than a guess)
local function _attachment_dock_anchor(unit)
    if type(unit) ~= "table" then
        return nil
    end
    if unit.card_guid and unit.card_guid ~= "" and getObjectFromGUID then
        local card_obj = getObjectFromGUID(unit.card_guid)
        if card_obj then
            local ok, p = pcall(function()
                return card_obj.getPosition()
            end)
            if ok and p then
                return p
            end
        end
    end
    return unit.position
end

-- =========================================================
-- Batch 1: Simple Event-Driven Legacies
-- =========================================================

-- 1. Cursed Resolve: "Whenever you discard a card, you gain 2 echo."
--
-- S160 (round 13, review10c W1; delegated ruling 25): only a DISCARD triggers
-- it. Rulebook p27 (rules_july2026_diff.md row 36): "Discard a card: Whenever
-- an effect orders a player to discard a card, they must place that card on
-- their discard pile without resolving its effects." game_rules.md:57 lists
-- the pile as "played spells, defeated units, destroyed items, discarded
-- cards" -- a played spell reaching the pile (its own last step, 7.3 "8.
-- Place spell on owner's discard pile") is not a discard, and neither is a
-- spell cancelled by a counter (the less certain half: OPEN for the owner).
-- `on_card_discarded` is also the event that moves the physical card of a
-- played spell, so the sources of a PLAYED spell are named here and refused;
-- every other source is an effect's discard (the table in
-- docs/progress/phase_4i.md).
--
-- S236 (owner's rulings 2026-12-10 and 2026-12-12; reverses the cancelled half
-- of ruling 25): "any discarded card, whatever the reason or context, a
-- cancelled spell's card included". A played spell that resolves is still NOT
-- a discard. A CANCELLED one (countered: the cast doors mark the event
-- `cancelled`) is, once, when its card came from its caster's own hand: a card
-- played from elsewhere (Runefold's or Reclaim's discard, Spell Plunder's or
-- Expropriate's other seat -- an open nested cast names it) goes back where it
-- came from and is not discarded from anywhere.
Legacies.PLAYED_SPELL_DISCARD_SOURCES = {
    spell_played = true, -- a channel or a proactive swift: pays only when cancelled
    reactive_swift = true, -- a reaction swift: pays only when cancelled
}

---S236: is `card_name` being cast by `pk` from somewhere other than `pk`'s
---own hand? An open nested-cast record names the card (Runefold, Reclaim /
---Spells.cast_from_discard, Spell Plunder, Expropriate's replay).
---@param pk string
---@param card_name string
---@return boolean
function Legacies.cast_from_elsewhere(pk, card_name)
    for _, e in ipairs((Spells and Spells._open_tails) or {}) do
        if type(e) == "table" and e.kind == "nested" and e.player_key == pk and e.plunder_card == card_name then
            return true
        end
    end
    return false
end

function Legacies._register_cursed_resolve(player_key)
    Events.on("on_card_discarded", function(data)
        if data.player_key ~= player_key then
            return
        end
        if Legacies.PLAYED_SPELL_DISCARD_SOURCES[data.source] then
            if data.cancelled ~= true or Legacies.cast_from_elsewhere(player_key, data.card_name) then
                return
            end
        end
        State.players[player_key].echo = State.players[player_key].echo + 2
        glog("Cursed Resolve: " .. gseat(player_key) .. " gains 2 Echo")
    end, {
        source_id = "legacy:cursed_resolve:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end
Legacies._handlers["Cursed Resolve"] = Legacies._register_cursed_resolve

-- 2. Essence Burst (Ihreniv): "Whenever one or more allies you own recover
--    health from a spell you play, deal damage equal to that spell's cost to
--    one enemy engaged with one of those allies."
--
--    S72 (RP-11 / D-9) rewrite. The old handler listened on
--    `on_health_recovered` and read `data.spell_cost`, which NO emitter ever
--    wrote -- so it never dealt damage in a real game -- and it fired once PER
--    HEAL (Rites of Healing "multi" would have burst three times). It now
--    listens on `on_spell_resolved`, ONCE per spell, and reads the per-cast
--    record every casting path carries: `spell_cost` (the PRINTED cost, ruling
--    E1) and `healed_ids` (the allies Combat.recover_health saw recover from
--    THIS cast, S72 S2/S3).
--
--    * Candidates are computed at RESOLUTION (E6): the enemies engaged with a
--      healed ally that is still on the board and still ours, de-duplicated,
--      sorted. One -> struck without a prompt; two or more -> `essence_burst`
--      at the owner's seat (mandatory: no decline; "Auto" / a junk answer /
--      an unrenderable prompt all take the first sorted -- the jinx_discard
--      shape). A bot seat is never asked: since S93 a driven bot seat's hook
--      (Legacies.bot_essence_target) picks, else the first sorted.
--    * The damage goes through Combat.apply_damage_seq with a completion, so
--      prevention, the damage windows and the defeat pipeline all run before
--      the cast's own tail; NO killer is credited (E7, spell damage's reading).
--    * The Dreadful Command shape: `run(done)` queued on the drain when the
--      emitter seeds `continuations`, the inline arm kept for a bare fire.
--      `_one_shot` / `_resume_owning_flow` are file locals declared further
--      down this file (search for them), so this handler -- defined first --
--      cannot see them lexically; the few lines it needs from each are
--      restated here.
--    * No section 14.4 ordering prompt (E8): one legacy per seat.
---S93 (Stage 3 M6, ruling M6-ctl-2): the bot's Essence Burst target hook,
---`fun(player_key, eligible: string[], cost: number): string|nil`, installed
---by bot.lua (nil-safe: this file never reads Bot). Asked ONLY for a seat the
---bot loop answers (State.bot_answers) -- an undriven bot seat keeps the
---first sorted enemy -- and its answer is honoured only when it names an id
---of `eligible`; absent, throwing or anything else keeps the default.
Legacies.bot_essence_target = nil

---The bot seat's pick, or nil for "keep the first sorted".
---@param player_key string
---@param eligible string[]
---@param cost number
---@return string|nil
function Legacies._bot_essence_pick(player_key, eligible, cost)
    if not (State.bot_answers and State.bot_answers(player_key)) then
        return nil
    end
    if type(Legacies.bot_essence_target) ~= "function" then
        return nil
    end
    local ok, pick = pcall(Legacies.bot_essence_target, player_key, eligible, cost)
    if not ok then
        return nil
    end
    for _, eid in ipairs(eligible) do
        if eid == pick then
            return eid
        end
    end
    return nil
end

function Legacies._register_essence_burst(player_key)
    Events.on("on_spell_resolved", function(data)
        if data.player_key ~= player_key or data.cancelled then
            return
        end
        local cost = tonumber(data.spell_cost) or 0
        if cost <= 0 then
            return
        end
        local healed = {}
        if type(data.healed_ids) == "table" then
            for _, uid in ipairs(data.healed_ids) do
                table.insert(healed, uid)
            end
        end
        if #healed == 0 then
            return
        end
        local card_name = data.card_name

        ---Enemies engaged with a healed ally still on the board and ours --
        ---recomputed on demand (E6: at resolution; the entry can sit queued).
        ---@return string[]
        local function candidates()
            local out = {}
            local seen = {}
            if not (Engagement and Engagement.get_engaged_enemies) then
                return out
            end
            for _, aid in ipairs(healed) do
                local ally = State.units[aid]
                if ally and ally.owner == player_key then
                    for _, eid in ipairs(Engagement.get_engaged_enemies(aid)) do
                        local e = State.units[eid]
                        if e and e.owner ~= player_key and not e._defeating and not seen[eid] then
                            seen[eid] = true
                            table.insert(out, eid)
                        end
                    end
                end
            end
            table.sort(out)
            return out
        end

        ---Card-pick entries: the panel resolves { card_name = entry.name }, so
        ---the unit id rides in `name` (the Dreadful Command precedent).
        ---@param ids string[]
        ---@return table[]
        local function entries_for(ids)
            local out = {}
            for _, uid in ipairs(ids) do
                local u = State.units[uid]
                table.insert(out, { label = (u and u.card_name) or uid, name = uid })
            end
            return out
        end

        if #candidates() == 0 then
            return
        end

        local function run(done)
            local had_activation = State.current_activation ~= nil
            local owner_at_raise = State.active_player
            local raise_returned = false
            local closed = false
            local struck = false
            -- One-shot terminal (G7): reachable from the drain's pcall, from the
            -- decision's callback, from on_refused and from revalidate.
            local function finish()
                if closed then
                    return
                end
                closed = true
                done()
                -- _resume_owning_flow, restated: chain back only when nothing
                -- else owns the slot (a rescued entry resolves after the tail).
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

            ---Strike once. A target that is gone (or nil) completes cleanly.
            ---@param target_id string|nil
            local function strike(target_id)
                if closed or struck then
                    return
                end
                struck = true
                local target = target_id and State.units[target_id] or nil
                if not target then
                    finish()
                    return
                end
                if printToAll then
                    printToAll(
                        "[Essence Burst] "
                            .. tostring(card_name)
                            .. " -- "
                            .. cost
                            .. " damage to "
                            .. tostring(target.card_name or target_id)
                            .. ".",
                        { r = 0.8, g = 0.6, b = 1 }
                    )
                end
                if rawget(_G, "Cues") and Cues.legacy_used then
                    pcall(Cues.legacy_used, player_key, "Essence Burst")
                end -- S264
                Combat.apply_damage_seq(
                    { target_id },
                    cost,
                    { source = "legacy", skill_name = "Essence Burst" },
                    nil,
                    finish
                )
            end

            local now = candidates()
            if #now == 0 then
                finish()
                return
            end
            -- S152: a REMOTE seat is asked like a human (State.bot_picks).
            if #now == 1 or (State.bot_picks and State.bot_picks(player_key)) then
                -- S93 (M6-ctl-2): a driven bot seat's hook, else the first sorted.
                strike((#now > 1 and Legacies._bot_essence_pick(player_key, now, cost)) or now[1])
                return
            end

            State.enqueue_decision({
                type = "essence_burst",
                player_key = player_key,
                rescue_on_clobber = true,
                context = { card_name = card_name, cost = cost, eligible = now, entries = entries_for(now) },
                revalidate = function(entry)
                    local fresh = candidates()
                    if #fresh == 0 then
                        finish()
                        return false
                    end
                    -- S72 review lens C: a pick that shrank to ONE candidate
                    -- while queued or rescued is no longer a choice -- strike it
                    -- and consume the entry, as the fire-time arm does.
                    if #fresh == 1 then
                        strike(fresh[1])
                        return false
                    end
                    entry.context.eligible = fresh
                    entry.context.entries = entries_for(fresh)
                    return true
                end,
                on_refused = function()
                    strike(candidates()[1])
                end,
                callback = function(choice)
                    -- G12: the answer is validated against a FRESH list; anything
                    -- else (Auto, a junk id, a vanished enemy) takes the first
                    -- sorted -- the burst is not a "may".
                    local fresh = candidates()
                    local want = type(choice) == "table" and (choice.card_name or choice.target_id) or nil
                    local pick = nil
                    for _, eid in ipairs(fresh) do
                        if eid == want then
                            pick = eid
                            break
                        end
                    end
                    strike(pick or fresh[1])
                end,
            })
            raise_returned = true
        end

        if type(data.continuations) == "table" then
            table.insert(data.continuations, run)
        else
            run(function() end)
        end
    end, {
        source_id = "legacy:essence_burst:" .. player_key,
        owner = player_key,
        priority = 3,
        description = "Essence Burst",
    })
end
Legacies._handlers["Essence Burst"] = Legacies._register_essence_burst

-- 3. Relentless Surge: "Whenever you activate an ally you own, you may
--    discard a card. If you do, that ally moves up to 3 inches." Bearer:
--    Storm's Eye.
--    2026-08-04 Phase C Task 5 (C4): rewritten per
--    docs/superpowers/plans/2026-08-04-phase-c-reactive-prompts.md. Two
--    fixes to the old handler:
--      - The mover is data.unit_id -- the unit being activated -- never a
--        free `choice.ally_id` pick. The card says "THAT ally moves", not
--        "an ally of your choice moves".
--      - S71 (register D-22): NO LONGER A BARE FIRE on the production path.
--        Actions.begin_activation's async arm (Phases._action_activate)
--        fires on_activation_start through Events.fire_ordered with a
--        continuations table and drains it before its tail, so this handler
--        QUEUES one thunk whose chain-back is done() and the tail raises the
--        menu once. Everything below in this bullet now describes the SYNC
--        arm only (a bare begin_activation, a direct Events.fire):
--        there is no done() and
--        no continuations drain there. Phases._action_activate's own guard
--        (`if State.pending_decision then return end`, phases.lua:367)
--        silently swallows the action_choose_action prompt the instant this
--        decision goes up, and phases.lua:343-366's doc block names the
--        obligation explicitly: a NEW on_activation_start prompt raised
--        through State.enqueue_decision must chain back to
--        Phases._prompt_action() itself when it resolves -- or to
--        Phases._handoff_if_activation_ended(owner) if the move ended the
--        activation underneath it (retaliation / hazardous terrain can kill
--        the mover). Every path out of the callback (decline, discard-
--        failed, and both outcomes of the granted-move sub-prompt) and
--        on_refused all route through the shared `finish` closure below so
--        that obligation is met exactly once per trigger.
--    2026-08-04 fix round 2 (finding 2): `finish` also restores the
--    movement-range overlay to the mover's own uncapped SPD before
--    re-prompting -- see the comment on `finish` itself for why
--    Phases._prompt_granted_move being called directly (not via
--    Phases._drain_granted_actions) left that restore step missing.
function Legacies._register_relentless_surge(player_key)
    Events.on("on_activation_start", function(data)
        local unit = State.units[data.unit_id]
        if not unit or unit.owner ~= player_key then
            return
        end
        -- Note: no upfront `current_activation` guard here. A same-priority
        -- OWNED on_activation_start handler ahead of us in the sorted order
        -- (an enemy's Noxious Fumes / Dire, or the unit's own Decaying) can
        -- defeat the activating unit and clear/reassign current_activation
        -- before our handler runs on the inline arm -- but `revalidate`
        -- below (which the auto-resolver path AND the synchronous/queued
        -- promotion path both run before ever invoking the callback)
        -- already catches that exact window with the exact same check, and
        -- the thunk arm (S71) re-checks at run time. (Hazardous terrain is
        -- UNOWNED, so since S66 it sorts AFTER every owned handler, and on
        -- the async arm its tick is queued last -- it can never run ahead of
        -- us.) An upfront duplicate was tried and revert-checked: reverting
        -- it alone broke nothing, because revalidate alone already drops the
        -- entry every time — see the "does not enqueue when
        -- current_activation is already gone or names a different unit"
        -- spec, which is what's left after removing the redundant guard.
        if #State.players[player_key].hand == 0 then
            return
        end
        -- S300 (planeval10 item 10i, g003p2 / g007p2: the discard offered for a Primal Totem): a printed SPD of "-"
        -- "cannot move" (rules, Null Stats: "SPD '-' -> cannot move"); the 3" move it would pay for is no move at
        -- all (Phases' granted move caps at the unit's own SPD), so no offer -- as the stationary units are left
        -- out of the other granted moves (Rush of Salvation's absorber, owner ruling 2026-09-06; Command Beast CB-a).
        if Combat and Combat.printed_stat_is_null and Combat.printed_stat_is_null(data.unit_id, "spd") then
            return
        end

        local uid = data.unit_id

        ---The sync arm's chain-back (see the header). On the thunk arm
        ---(S71) `raise` is handed a one-shot of the thunk's done() instead.
        local function finish()
            if Phases._handoff_if_activation_ended(player_key) then
                return
            end
            -- Fix round 2 (2026-08-04 Phase C Task 5 review, finding 2):
            -- Phases._prompt_granted_move is called directly below (not via
            -- Phases._drain_granted_actions, whose own restore site --
            -- phases.lua:2799-2800, `Bridge.show_movement_range(act.unit_id)`
            -- with no cap -- is what normally repaints the uncapped circle
            -- once a grant finishes). Without this, Bridge._movement_range
            -- stays pinned at { unit_id = uid, max_inches = 3 } (set by
            -- _prompt_granted_move, phases.lua:2908) for the REST of the
            -- activation. The mover here IS the activating unit (Relentless
            -- Surge moves "that ally", the one being activated), so every
            -- later Bridge.move_unit re-render would keep drawing a 3" circle
            -- instead of the unit's own SPD, understating its legal normal
            -- move. Idempotent when _prompt_granted_move never ran this trip
            -- (decline / discard-failed / the activation-vanished defensive
            -- branch below) -- Phases._action_activate already shows uid
            -- uncapped unconditionally when the activation begins
            -- (phases.lua:307-309), so this just re-renders the same circle.
            -- Finding 2 (2026-08-05 whole-branch review): this Bridge call
            -- sits directly on the path to Phases._prompt_action() below --
            -- the chain-back this whole handler exists to guarantee (G1). A
            -- bare call here that faults would abort `finish` before
            -- _prompt_action ever runs, freezing the turn.
            -- guarded_bridge_call pcall-wraps it and beacons on failure; the
            -- chain-back below still runs unconditionally either way.
            if Bridge and Bridge.show_movement_range then
                guarded_bridge_call(
                    "[Relentless Surge] movement-range overlay restore failed for " .. player_key,
                    function()
                        Bridge.show_movement_range(uid)
                    end
                )
            end
            Phases._prompt_action()
        end

        ---Raise the prompt. `fin` is the one chain-back every exit funnels
        ---through: `finish` on the sync arm, a one-shot of the drain thunk's
        ---done() on the thunk arm (S71).
        ---@param fin fun()
        ---@param thunk_arm boolean
        local function raise(fin, thunk_arm)
            State.enqueue_decision({
                type = "relentless_surge",
                player_key = player_key,
                context = { unit_id = uid, card_name = unit.card_name },
                -- Pure validity check, deliberately WITHOUT calling finish() on
                -- false. If this entry is still queued (pending_decision was
                -- occupied by another on_activation_start raiser) when
                -- current_activation ends or moves on to a different unit,
                -- whatever caused that already ran its own handoff -- finishing
                -- here too would hand off (or re-prompt) a SECOND time. Silent
                -- drop is the same default every other unmarked queue entry gets
                -- (state.lua's rescue_on_clobber doc block; _resume_after_move's
                -- unmarked raisers: "losing a reaction that was never wired up
                -- beats stranding the turn"). See the "revalidate silently drops
                -- ... without a double handoff" spec for the failure this
                -- protects against.
                -- S71: THE THUNK ARM IS THE EXCEPTION -- there `fin` only advances
                -- the drain, whose terminal is the single tail that hands off or
                -- prompts, so a silent drop would hang the drain instead.
                revalidate = function(_entry)
                    local act = State.current_activation
                    local live = act ~= nil and act.unit_id == uid
                    if not live and thunk_arm then
                        fin()
                    end
                    return live
                end,
                -- Do NOT set rescue_on_clobber: a rescued entry has no ordering
                -- barrier and could resurface mid-way through an unrelated
                -- decision or the opposing player's activation.
                on_refused = function()
                    fin()
                end,
                callback = function(choice)
                    if not choice or not choice.card_name then
                        -- Decline: no discard, no move.
                        fin()
                        return
                    end
                    local discarded = Phases._discard_from_hand(player_key, choice.card_name)
                    if not discarded then
                        -- The chosen card is no longer in hand (stale click).
                        fin()
                        return
                    end
                    -- Physical mirror -- Phases._discard_from_hand only fires
                    -- on_card_discarded logically; nothing else moves the real
                    -- card (Jinx precedent, effects/templates.lua:560-571).
                    -- Finding 2 (2026-08-05 whole-branch review): pcall-wrapped
                    -- (via guarded_bridge_call) so a fault here can't skip the
                    -- granted-move setup / `finish` chain-back below (G1) -- the
                    -- same shape Death's Whisper and Call the Fallen already use
                    -- for their own physical mirrors.
                    if Bridge and Bridge.discard_hand_card_by_name then
                        guarded_bridge_call(
                            "[Relentless Surge] physical discard mirror failed for " .. player_key,
                            function()
                                Legacies._mirror_hand_discard(player_key, choice.card_name, "Relentless Surge")
                            end,
                            {
                                source = "Relentless Surge",
                                card = choice.card_name,
                                seat = player_key,
                                believed = "in the discard pile, not in the hand",
                            }
                        )
                    end

                    local act = State.current_activation
                    if not act or act.unit_id ~= uid then
                        -- Shouldn't happen synchronously between the discard and
                        -- here, but be safe rather than index a nil activation.
                        fin()
                        return
                    end
                    act.granted_actions = act.granted_actions or {}
                    -- `door`: this prompt is raised HERE, not by the drain, and
                    -- its continuation (`fin`) is a closure -- a reload skips
                    -- and announces it (flow.lua _is_door_grant, S68 R4).
                    local ga = { unit_id = uid, action = "move", max_inches = 3, door = "relentless_surge" }
                    table.insert(act.granted_actions, ga)
                    glog(
                        "Relentless Surge: "
                            .. gseat(player_key)
                            .. " discards a card; "
                            .. gunit(uid)
                            .. ' may move up to 3"'
                    )
                    -- Reuses the granted-move pipeline (Phase 2H-51) directly --
                    -- NOT via Phases._drain_granted_actions, which nothing else
                    -- would re-invoke on this entry -- so retaliation, Overwatch
                    -- and the SPD/nil-speed validation all still apply exactly
                    -- as they do for Battle Cry / Adrenaline Rush grants.
                    -- `fin` IS the continue callback: every exit from
                    -- _prompt_granted_move (decline, invalid drop retry, a
                    -- completed move, or the move killing the mover) eventually
                    -- calls it, satisfying the chain-back obligation.
                    -- S191: undoable from the menu (owner, 2026-12-03); the
                    -- take-back re-opens this entry through the drain.
                    Phases._prompt_granted_move(ga, fin, nil, { undoable = true })
                end,
            })
        end

        -- S71 (register D-22, game_rules section 14.4): Actions.begin_activation's
        -- async arm seeds `continuations` and drains it before
        -- Phases._action_activate's continuation raises the menu ONCE. Queue
        -- ONE thunk so fire_ordered can order the prompt against the other
        -- activation-start triggers; its chain-back is the thunk's done(), not
        -- Phases._prompt_action() (the tail prompts) and not a hand-off (the
        -- tail sees an ended activation). No overlay restore either: the tail
        -- repaints the uncapped movement range after the drain.
        if type(data.continuations) == "table" then
            table.insert(data.continuations, function(done)
                local fired = false
                local function fin()
                    if fired then
                        return
                    end
                    fired = true
                    done()
                end
                -- Re-checked at run time: an earlier trigger in the drain may
                -- have killed the activating unit or emptied the hand.
                local act = State.current_activation
                local pl = State.players[player_key]
                if not act or act.unit_id ~= uid or not State.units[uid] or not pl or #(pl.hand or {}) == 0 then
                    fin()
                    return
                end
                raise(fin, true)
            end)
            return
        end
        raise(finish, false)
    end, {
        source_id = "legacy:relentless_surge:" .. player_key,
        owner = player_key,
        -- the order prompt's label (S71); without it the player reads the raw id
        description = "Relentless Surge",
        priority = 3,
    })
end
Legacies._handlers["Relentless Surge"] = Legacies._register_relentless_surge

-- 4. Call the Fallen: whenever you defeat an enemy, may search your deck for
--    a basic/elite Fallen unit -> reveal -> hand -> shuffle.
--    2026-08-04 Phase C Task 3 (C2): rewritten onto the G2 continuation shape
--    (docs/superpowers/plans/2026-08-04-phase-c-reactive-prompts.md), same
--    pattern as Death's Whisper (legacies.lua:285). Two fixes to the old
--    handler:
--      - Trigger gate: "whenever YOU defeat an enemy" gates on
--        data.killer_owner == player_key (G6), never data.owner ~=
--        player_key (the old gate fired on ANY enemy death this player had
--        nothing to do with -- e.g. an enemy dying to its own Death Throes).
--        killer_owner may be nil (the killer can itself be dead) -- nil
--        never equals player_key, so that's correctly a no-fire. A second
--        check (data.owner == player_key) guards the degenerate case where
--        killer_owner also happens to equal player_key (friendly fire /
--        self-damage) -- killing your own unit is never "defeating an
--        enemy".
--      - Deck filter: card.subtypes scan (G5), never card.faction --
--        Fallen is a subtype, not a faction; the old
--        `string.find(card.faction, "Fallen")` swept in all 36 Legion of
--        the Fallen cards regardless of subtype.
function Legacies._register_call_the_fallen(player_key)
    Events.on("on_unit_defeated", function(data)
        if data.killer_owner ~= player_key then
            return
        end
        if data.owner == player_key then
            return
        end

        local function find_matches()
            local all = Phases._search_deck(player_key, function(card_name)
                local card = CARD_DB and CARD_DB[card_name]
                if not card or card.card_type ~= "unit" then
                    return false
                end
                local rank = card.rank
                if rank ~= "basic" and rank ~= "elite" then
                    return false
                end
                return EffectRegistry.card_has_subtype(card, "Fallen")
            end)
            -- De-duplicate by name (fix round 1, finding 3): _search_deck
            -- scans per-copy, so a deck running 3x Stitched Corpse fills 3
            -- of the picker's 6 slots with the identical name -- the picker
            -- caps at SWIFT_REACTION_MAX_SLOTS (ui.lua:1501) and drops
            -- anything past it, so a legal but distinct search target can
            -- get silently crowded out even though the card text lets the
            -- player search the WHOLE deck. Copies are interchangeable for
            -- resolution purposes (the callback validates by name and
            -- Phases._remove_from_deck removes the first occurrence), so
            -- collapsing to one slot per distinct name loses nothing and
            -- frees slots for genuinely different choices.
            local seen = {}
            local unique = {}
            for _, name in ipairs(all) do
                if not seen[name] then
                    seen[name] = true
                    table.insert(unique, name)
                end
            end
            return unique
        end

        local function run(done)
            local done_called = false
            local function done_once()
                if done_called then
                    return
                end
                done_called = true
                done()
            end

            -- `matches` is a shared upvalue between revalidate and callback
            -- (not a value captured once and left stale): revalidate
            -- REASSIGNS it, so a callback firing after a revalidate that
            -- changed the eligible set validates against the CURRENT list,
            -- not the one computed when this continuation started -- see
            -- the "revalidate updates the matches the callback validates
            -- against" spec.
            local matches = find_matches()
            if #matches == 0 then
                done_once()
                return
            end

            State.enqueue_decision({
                type = "call_the_fallen",
                player_key = player_key,
                context = { matches = matches },
                -- The deck can change between enqueue and promotion (another
                -- effect resolving first). Re-run the search and rewrite the
                -- shown list; drop the entry entirely if nothing matches any
                -- more. G1 forbids stranding a queued entry: if we tell the
                -- drain "never mind", we must be the ones calling done() for
                -- it, since the drain's silent-drop path does not.
                revalidate = function(entry)
                    matches = find_matches()
                    if #matches == 0 then
                        done_once()
                        return false
                    end
                    entry.context.matches = matches
                    return true
                end,
                on_refused = function()
                    done_once()
                end,
                callback = function(choice)
                    if not choice or not choice.card_name then
                        -- Decline: no deck/hand change.
                        done_once()
                        return
                    end
                    local valid = false
                    for _, m in ipairs(matches) do
                        if m == choice.card_name then
                            valid = true
                            break
                        end
                    end
                    if not valid then
                        done_once()
                        return
                    end

                    Phases._remove_from_deck(player_key, choice.card_name)
                    table.insert(State.players[player_key].hand, choice.card_name)
                    Phases._shuffle_deck(player_key)

                    -- "Reveal it" -- name the card so the opponent sees it.
                    glog(
                        "Call the Fallen: "
                            .. gseat(player_key)
                            .. " reveals "
                            .. tostring(choice.card_name)
                            .. " and takes it into hand"
                    )
                    if printToAll then
                        printToAll(
                            "[Call the Fallen] " .. player_key .. " reveals " .. choice.card_name .. ".",
                            { 0.6, 0.9, 0.7 }
                        )
                    end

                    -- Re-ruling wave (2026-08-04): the physical mirror runs
                    -- SYNCHRONOUSLY, right here, wrapped in `pcall`, with
                    -- `done_once()` called UNCONDITIONALLY immediately after
                    -- -- this is the ONLY ordering where
                    -- Bridge.take_deck_card_to_hand sees the deck the
                    -- player actually acted on. The prior "consolidated fix
                    -- wave" ruling had this deferred one frame via
                    -- Wait.frames, scheduled BEFORE done_once(), reasoning
                    -- that done_once() runs the rest of the defeat pipeline
                    -- synchronously and an uncaught downstream fault could
                    -- otherwise unwind straight through a bare mirror call
                    -- written after it. That traded a real, narrow bug (a
                    -- fault IN the mirror stranding done()) for a much
                    -- worse one: a frame later, Bridge.take_deck_card_to_hand
                    -- runs against whatever the deck looks like AFTER
                    -- done_once() has already advanced the game (possibly
                    -- through Phases._do_refresh -> Bridge.draw_cards),
                    -- searching for a card name that may no longer be on
                    -- top, or may have already been drawn by someone else --
                    -- a permanent card-identity desync, not a fix. Ordering
                    -- the mirror BEFORE done_once() (not after, which fix
                    -- round 2 tried and which risked a downstream fault
                    -- skipping the mirror entirely) and wrapping it in
                    -- `pcall` is now sufficient because Bridge._resolve_deck
                    -- / _try_zone_scan's own unguarded `obj.type` read --
                    -- the one enumerated-object access that could fault
                    -- with a CLR NullReferenceException bypassing `pcall`
                    -- (feedback_tts_stale_userdata) -- is hardened at the
                    -- source (bridge.lua's _try_zone_scan, re-ruling wave
                    -- R2) to return nil instead of faulting. With that fixed,
                    -- an ordinary Lua error inside the mirror (or inside
                    -- Bridge.take_deck_card_to_hand's own callback, which
                    -- this pcall also covers) can no longer strand
                    -- done_once() either way.
                    local ok_mirror, err_mirror = pcall(function()
                        if Bridge and Bridge.take_deck_card_to_hand then
                            Bridge.take_deck_card_to_hand(player_key, choice.card_name, function(success, reason)
                                -- Fix round 1, finding 2 established: don't
                                -- mirror the shuffle blindly. Bridge.shuffle_deck
                                -- runs _resync_logical_deck_from_physical
                                -- (bridge.lua:610), which OVERWRITES
                                -- State.players[pk].deck from whatever the
                                -- physical deck currently contains.
                                --
                                -- Fix round 2 finding: round 1's fix stopped
                                -- there (returned with no repair) on failure,
                                -- which avoided the immediate "duplicate card
                                -- in deck AND hand" corruption but left a
                                -- PERMANENT desync instead: the logical deck is
                                -- one card short, in a freshly-shuffled order
                                -- (Phases._shuffle_deck already ran before this
                                -- physical mirror, per the ordering above),
                                -- while the logical hand holds a card the
                                -- physical hand never received. The next
                                -- Bridge.draw_card then pops logical deck[1]
                                -- but physically takes a DIFFERENT card,
                                -- silently (bridge.lua:268/670-676) -- and the
                                -- next shuffle_deck from ANY source resyncs the
                                -- card back into the logical deck while it is
                                -- ALSO still in hand (round 1 finding 2's bug,
                                -- only deferred).
                                --
                                -- Safe repair: on failure the physical deck
                                -- still holds the card (the take either never
                                -- removed it, or take_deck_card_to_hand's own
                                -- best-effort rollback re-inserted it -- see
                                -- that function's doc block), so undo OUR OWN
                                -- logical hand mutation (if it is even still
                                -- there -- see the finding-2 comment below),
                                -- put the card back in the logical deck, THEN
                                -- call Bridge.shuffle_deck anyway.
                                -- S108: Bridge.NO_DECK_REASON means "there is
                                -- no physical layer here at all" (headless --
                                -- the match harness / play console), not a deck
                                -- that failed to yield the card: the logical
                                -- move stands, exactly the shared tutor
                                -- mirror's rule (Phases.mirror_deck_takes_to_hand,
                                -- _reason_is_headless). The repair below used
                                -- to send the revealed card to the deck bottom
                                -- instead, so Morrida's legacy never put a card
                                -- in hand headless (play2 G-E5).
                                local no_deck = (Bridge and Bridge.NO_DECK_REASON) or "no deck object"
                                if
                                    not success
                                    and type(reason) == "string"
                                    and string.find(reason, no_deck, 1, true) ~= nil
                                then
                                    success = true
                                end
                                if not success then
                                    if printToAll then
                                        printToAll(
                                            "[Call the Fallen] physical mirror failed to move '"
                                                .. tostring(choice.card_name)
                                                .. "' for "
                                                .. player_key
                                                .. ": "
                                                .. tostring(reason)
                                                .. " -- repairing desync",
                                            { 1, 0.5, 0.5 }
                                        )
                                    end
                                    -- Consolidated fix wave finding 2: only
                                    -- put the card back on the deck if the
                                    -- removal loop actually found (and
                                    -- removed) it from hand. The loop can
                                    -- find nothing -- the player may have
                                    -- played or discarded this exact card in
                                    -- the window between the logical mutation
                                    -- above and this failure callback (which
                                    -- take_deck_card_to_hand's own takeObject
                                    -- round-trip already gives real width to,
                                    -- with no Wait.frames hop adding any
                                    -- more) -- and re-inserting
                                    -- unconditionally in that case creates a
                                    -- phantom copy the logical game holds
                                    -- that does not exist anywhere physically.
                                    local hand = State.players[player_key].hand
                                    local removed_from_hand = false
                                    for i = #hand, 1, -1 do
                                        if hand[i] == choice.card_name then
                                            table.remove(hand, i)
                                            removed_from_hand = true
                                            break
                                        end
                                    end
                                    if removed_from_hand then
                                        Phases._put_on_bottom(player_key, { choice.card_name })
                                    end
                                    -- Consolidated fix wave finding 3: safe
                                    -- to call unconditionally now that
                                    -- Bridge.take_deck_card_to_hand itself
                                    -- defers reporting failure until its OWN
                                    -- rollback has SETTLED (bridge.lua,
                                    -- ruling ii, hardened further by
                                    -- re-ruling wave R3) -- either the
                                    -- respawned deck's new GUID is already
                                    -- registered, or the rollback has
                                    -- definitively failed with nothing left
                                    -- to wait on.
                                    if Bridge and Bridge.shuffle_deck then
                                        Bridge.shuffle_deck(player_key)
                                    end
                                    return
                                end
                                if Bridge and Bridge.shuffle_deck then
                                    Bridge.shuffle_deck(player_key)
                                end
                            end)
                        end
                    end)
                    if not ok_mirror and printToAll then
                        printToAll(
                            "[Call the Fallen] physical mirror failed to invoke for "
                                .. player_key
                                .. ": "
                                .. tostring(err_mirror),
                            { 1, 0.5, 0.5 }
                        )
                    end
                    done_once()
                end,
            })
        end

        -- S66 (G3, review m9): a queued continuation counts as a TRIGGER for
        -- the section 14.4 prompts, so do not queue when the deck holds no
        -- match -- `run` would only call done(); the prompt would name a no-op.
        if #find_matches() == 0 then
            return
        end
        if data.continuations then
            table.insert(data.continuations, run)
        else
            -- Sync fallback: spec harness / any caller that fires
            -- on_unit_defeated without seeding continuations.
            run(function() end)
        end
    end, {
        source_id = "legacy:call_the_fallen:" .. player_key,
        owner = player_key,
        description = "Call the Fallen",
        priority = 3,
    })
end
Legacies._handlers["Call the Fallen"] = Legacies._register_call_the_fallen

-- 5. Hammerhaft's Heritage: "Whenever you PLAY an item, you MAY draw a card.
--    Whenever an item you own is DESTROYED, gain echo equal to its cost."
--
-- 🔴 S40 / CA-46: THE DRAW IS MIRRORED. This handler fires from inside
-- `EffectRegistry.equip_attachment`, which Barter and Call to Arms call BETWEEN
-- their `_remove_from_deck` and their `mirror_deck_equip`. A logical-only draw
-- here left the engine's deck one card shorter than the deck box by the time
-- CA-41's guarded terminal compared them, so `shuffle_deck_if_synced` refused on
-- EVERY equip for a Hammerhaft seat -- and blamed Barter. Through
-- `Phases.draw_card` the deck box loses the same card and the terminal agrees.
--
-- 🔴 S43 / CA-50: BOTH HALVES ARE NOW GATED ON `data.reason`, and the draw is a
-- PROMPT. The engine has one emitter per event and, before S43, both fired on
-- every non-relic registry call -- of 30 production call sites only 4 are plays
-- and only 3 are destroys. So this seat used to draw on a refused swap's
-- rollback re-equip and be paid "destroyed" echo when Barter put its worn item
-- back into the deck. `EffectRegistry.ITEM_EVENT_REASONS` is the vocabulary.
--
-- The "may" is a real choice, so it is raised through `State.enqueue_decision`
-- rather than `set_pending_decision`: every play site raises its OWN next
-- prompt immediately after the equip returns (the deploy sub-phase's
-- `deploy_equip_select`, Barter's terminal, the action prompt), which would
-- displace a plain set. `rescue_on_clobber` puts this entry back on the queue
-- head instead, so the seat answers the flow's prompt first and this one after.
---S126: the deploy phase's deferred Hammerhaft draws for `player_key`,
---offered ONE AT A TIME once the seat has played all its cards
---(Phases._deploy_player_done), then `on_done` -- so the seat answers its own
---offers before the deploy hands over. July 2026 FAQ p24, WILL OF THE FORGE:
---"During the deploy phase, if I play multiple items, when do I draw the cards
---granted by the Hamerhaft's Heritage ability? A: After all cards have been
---played (meaning, after staging)." One offer per item played, in play order.
---@param player_key string
---@param on_done fun()
---@return boolean deferred true when offers were raised (on_done runs after them)
function Legacies.flush_deploy_hammerhaft(player_key, on_done)
    local ds = State.deploy_state
    local pend = ds and ds.hammerhaft_pending and ds.hammerhaft_pending[player_key]
    if type(pend) ~= "table" or #pend == 0 then
        return false
    end
    ds.hammerhaft_pending[player_key] = nil
    local i = 0
    local function step()
        i = i + 1
        local p = pend[i]
        local player = State.players[player_key]
        if not p or not player then
            on_done()
            return
        end
        Legacies._offer_hammerhaft_draw(player_key, p.item_name, p.unit_id, step)
    end
    step()
    return true
end

---A legacy's "draw a card": the ONE `Phases.draw_card` call in this file
---(S207: Hammerhaft's Heritage and Stone's Dominance share it; the s37 fence
---counts it). Callers check the deck is not empty first.
---@param player_key string
function Legacies._draw(player_key)
    Phases.draw_card(player_key)
end

---One Hammerhaft's Heritage "you may draw a card" offer (S126: split out of
---the on_item_equipped handler so the deploy phase's deferred offers raise the
---same prompt). `after` (optional) runs once the offer is answered, refused or
---not raised -- the deferred chain's next step.
---@param player_key string
---@param item_name string|nil
---@param unit_id string|nil
---@param after fun()|nil
function Legacies._offer_hammerhaft_draw(player_key, item_name, unit_id, after)
    local function next_step()
        if after then
            after()
        end
    end
    local player = State.players[player_key]
    if not player then
        next_step()
        return
    end
    -- 🔴 AN EMPTY DECK IS NOT A CHOICE. `Phases.draw_card` on an empty deck
    -- sets `deck_empty_loss` and ends the game, so a prompt whose only
    -- answer is "lose" must not be raised at all. Say so instead: a seat
    -- that sees nothing happen would otherwise read it as a lost trigger.
    if #player.deck == 0 then
        if printToAll then
            printToAll("[Hammerhaft's Heritage] deck is empty -- no card to draw", { 1, 0.8, 0.4 })
        end
        next_step()
        return
    end
    State.enqueue_decision({
        type = "hammerhafts_heritage_draw",
        player_key = player_key,
        unit_id = unit_id,
        context = { item_name = item_name, unit_id = unit_id },
        -- A deferred (chained) offer is raised with the slot free and nothing
        -- waiting; only the inline play's offer needs the rescue.
        rescue_on_clobber = after == nil,
        revalidate = function(entry)
            -- Re-checked on promotion AND again on a rescue: the deck can
            -- have emptied under a displaced entry (a discard effect, the
            -- opponent's whole activation). Same reasoning as the raise
            -- guard above -- this effect must never be the thing that ends
            -- a game.
            local p = State.players[entry.player_key]
            local ok = p ~= nil and #p.deck > 0
            if not ok then
                next_step()
            end
            return ok
        end,
        callback = function(choice)
            if type(choice) == "table" and choice.draw == true then
                -- 🔴 through Legacies._draw (the file's ONLY `Phases.draw_card`)
                -- -- see the CA-46 note above and the source-scan fence in
                -- spec/s37_deck_mirror_spec.lua.
                Legacies._draw(player_key)
                glog("Hammerhaft's Heritage: " .. gseat(player_key) .. " draws a card")
            end
            next_step()
        end,
        on_refused = function()
            -- Declining is legal and nothing was spent, so there is nothing
            -- to undo; a deferred chain moves on.
            next_step()
        end,
    })
end

function Legacies._register_hammerhafts_heritage(player_key)
    Events.on("on_item_equipped", function(data)
        if data.owner ~= player_key then
            return
        end
        -- Only a PLAY. A transfer, a deploy swap, a rollback re-equip and a
        -- snapshot restore are all equips and none of them is playing an item.
        if data.reason ~= "play" then
            return
        end
        local player = State.players[player_key]
        if not player then
            return
        end
        -- S126 (FAQ p24): in the deploy phase the draw waits until the seat has
        -- played all its cards (Legacies.flush_deploy_hammerhaft).
        if State.current_phase == "deploy" and type(State.deploy_state) == "table" then
            local ds = State.deploy_state
            ds.hammerhaft_pending = ds.hammerhaft_pending or {}
            ds.hammerhaft_pending[player_key] = ds.hammerhaft_pending[player_key] or {}
            table.insert(ds.hammerhaft_pending[player_key], { item_name = data.item_name, unit_id = data.unit_id })
            return
        end
        Legacies._offer_hammerhaft_draw(player_key, data.item_name, data.unit_id, nil)
    end, {
        source_id = "legacy:hammerhafts_heritage_equip:" .. player_key,
        owner = player_key,
        priority = 3,
    })
    Events.on("on_item_destroyed", function(data)
        if data.owner ~= player_key then
            return
        end
        -- Only a DESTRUCTION: `destroy` (bearer survives), or since S53
        -- `defeat` (the item died with its bearer -- the defeat sweep and Gift
        -- of Flesh; "a unit dying with its kit is the most canonical
        -- destroyed", S43) or `banish` (Deadly Bargain's un-received kit --
        -- R-S44-2 pays it, R-S53-3 named it). Barter's return-to-deck,
        -- Demanifest and Rebounding Throw are `returned`; the snapshot round
        -- trips are `transfer`; the deploy swap is `swap`; a refused swap's
        -- cleanup is `rollback`. None of them destroys anything.
        if data.reason ~= "destroy" and data.reason ~= "defeat" and data.reason ~= "banish" then
            return
        end
        -- The payload carries a seat key, not a seat: an item can be destroyed
        -- on a path where State.players has already been rebuilt (a reload, a
        -- test harness reset), and indexing `.echo` on nil throws out of an
        -- Events.fire that has no pcall around it.
        local player = State.players[player_key]
        if not player then
            return
        end
        local card = CARD_DB and CARD_DB[data.item_name]
        local cost = card and card.echo_cost or 0
        if cost > 0 then
            player.echo = (player.echo or 0) + cost
            -- the item is not named: Deadly Bargain's banished kit never reached the table
            glog("Hammerhaft's Heritage: " .. gseat(player_key) .. " gains " .. cost .. " Echo for a destroyed item")
        end
    end, {
        source_id = "legacy:hammerhafts_heritage_destroy:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end
Legacies._handlers["Hammerhaft's Heritage"] = Legacies._register_hammerhafts_heritage

-- 6. Liastrum Transmuter: "Once per activation, whenever you defeat an
--    enemy, you may play a spell and it costs 2 fewer echo." Bearer: Liena,
--    Who Dreams.
--    2026-08-04 Phase C Task 4 (C3): rewritten onto the G2 continuation
--    shape (docs/superpowers/plans/2026-08-04-phase-c-reactive-prompts.md),
--    same pattern as Call the Fallen (legacies.lua:147). Fixes vs. the old
--    handler:
--      - Trigger gate: "whenever YOU defeat an enemy" gates on
--        data.killer_owner == player_key (G6), not data.owner ~= player_key
--        (which fired on ANY enemy death, including one this player had
--        nothing to do with). A second data.owner == player_key check
--        guards the degenerate case where killer_owner also happens to
--        equal player_key -- killing your own unit is never "defeating an
--        enemy".
--      - The prompt is now raised via State.enqueue_decision inside a
--        deferred run(done) pushed onto data.continuations, with a real
--        revalidate + on_refused, instead of a bare State.set_pending_
--        decision call from inside the on_unit_defeated handler itself.
--      - A card needing a target routes through Phases._prompt_spell_target
--        with this handler's OWN on_targets/on_cancel (never the default
--        on_cancel, which re-prompts Phases._prompt_action() for whichever
--        seat is currently active -- wrong seat, mid-defeat).
--      - A failed Spells.play_spell (e.g. the free spell is a channel and
--        State.current_activation belongs to someone else's unit -- the
--        killer's owner defeated the enemy via retaliation mid-opponent's
--        activation) refunds the echo pre-deducted for the discount, since
--        no card was actually spent.
-- "costs 2 fewer echo"; and the context a discounted X slot reads it from
-- (S78 F1, LD-c -- see x_room below).
local TRANSMUTER_DISCOUNT = 2
local function x_discount_ctx()
    return { x_price_discount = TRANSMUTER_DISCOUNT }
end

---S290: Liastrum Transmuter's offer for `player_key` within the activation
---`activation_ref` (the body the on_unit_defeated handler queued, moved out
---so Last Wail's door can run it first when the initiative seat puts it first:
---December 2026 FAQ p51, IHRENIV + LIENA, WHO DREAMS). Returns `run(done)` (the
---G2 continuation) and `find_playable()` (the spells the offer would list).
---@param player_key string
---@param activation_ref table
---@return fun(done: fun()), fun(): string[]
function Legacies._liastrum_build(player_key, activation_ref)
    -- Discounted cost for a card name, floored at 0. ONE definition,
    -- shared by the eligibility scan below and the actual charge in the
    -- callback -- two copies of "cost - 2, floored at 0" previously
    -- drifted apart silently (a floor fix to one site left the other
    -- unfloored) with no spec able to catch it, since each site's own
    -- test only ever exercised that site.
    --
    -- S74 (revS MAJOR-1, owner ruling "cost modifiers stack"): priced off
    -- Spells.get_echo_cost -- the function every cast door uses -- so Spell
    -- Focus and Arcane terrain apply underneath the -2. The nested cast
    -- below is free (cost 0) and spends the Focus, the one spell that used
    -- it. get_echo_cost answers 0 while a free-cast flag names this player
    -- -- and this trigger can fire INSIDE another free cast (an Echo of
    -- Sarstan free channel that kills a unit), so the flag is lowered for
    -- the read and put back unconditionally, outside the pcall.
    --
    -- S78 F1 (ruling LD-c): `x` is the X an X-cost spell (Liastrum
    -- Decimation) chose -- this door prices BEFORE the target walk, so the
    -- scan reads the minimum X (nil: X = 1, "can any X be afforded") and
    -- the charge re-prices at the X the walk actually returned. Before
    -- this every X was charged the X = 1 price, max(0, 1 - 2) = 0.
    local function discounted_cost(card_name, x)
        local base = nil
        if Spells and Spells.get_echo_cost then
            local saved_free = activation_ref._free_next_spell
            activation_ref._free_next_spell = nil
            local ok, c = pcall(Spells.get_echo_cost, player_key, card_name, x)
            activation_ref._free_next_spell = saved_free
            if ok and type(c) == "number" then
                base = c
            end
        end
        if type(base) ~= "number" then
            local card = CARD_DB and CARD_DB[card_name]
            -- tonumber: CARD_DB prints Liastrum Decimation's cost as "X".
            base = tonumber(card and card.echo_cost) or 0
        end
        return math.max(0, base - TRANSMUTER_DISCOUNT)
    end

    -- S78 F1 (LD-c): the largest X this door can offer an X-cost def -- the
    -- def's own number slot's `max`, asked with the door's discount
    -- (`trigger_context.x_price_discount`, read by Liastrum Decimation's
    -- slot), so the range is what the DISCOUNTED price affords. nil for a
    -- def that is not X-cost; 0 when no X is legal (or the slot faulted).
    local function x_room(def)
        if not (def and def.x_cost) then
            return nil
        end
        local slot = def.target_slots and def.target_slots[def.x_index or 1]
        if not (slot and slot.kind == "number") then
            return 0
        end
        local mx, faulted = Phases._resolve_slot_field(slot.max, {}, {}, x_discount_ctx(), player_key)
        if faulted or type(mx) ~= "number" or mx ~= mx then
            return 0
        end
        return math.floor(mx)
    end

    -- Playable spells in hand at the discounted cost. Fix round 1,
    -- finding 4: validated against Spells.can_play_spell (the SAME
    -- authoritative gate the actual cast below will hit), not just
    -- card_type + echo -- an offered-then-silently-rejected card
    -- (activation phase, ownership, "already played a channel this
    -- activation") was a completely silent no-op that still burned the
    -- once-per-activation privilege.
    --
    -- Fix round 2, finding 1: the old "accept a can_play_spell
    -- rejection when its OWN reason is insufficient echo" escape hatch
    -- was wrong. can_play_spell checks the FULL (undiscounted) cost
    -- BEFORE the channel-specific ownership / channel_played gates
    -- (spells.lua:644-647 runs before :650-679) -- so for ANY card
    -- whose full cost exceeds the player's real echo, can_play_spell
    -- returns "insufficient echo" WITHOUT the channel gates ever
    -- running, and the old code accepted that reason unconditionally.
    -- That silently offered a channel that was actually illegal to
    -- free-cast (e.g. a retaliation kill mid-opponent's activation)
    -- for the exact band the discount exists to cover: discounted_cost
    -- <= echo < full_cost. Fixed by temporarily lying to can_play_spell
    -- about the player's echo (raised just high enough to clear its
    -- OWN cost check, never above what discounted_cost already proved
    -- affordable) so its cost check can never be the reason a card is
    -- rejected here -- any remaining rejection reflects a REAL
    -- channel-specific gate, which is the only thing this escape hatch
    -- was ever supposed to look past.
    local function find_playable()
        local hand = State.players[player_key].hand
        local playable = {}
        local player = State.players[player_key]
        -- Temporarily clear channel_played so can_play_spell's
        -- "already played a channel this activation" gate reflects
        -- what will ACTUALLY be true at cast time -- play_it below
        -- does its own independent save/clear/restore around the real
        -- cast; this scan must see the same state or it silently
        -- offers (or silently excludes) a card the real cast wouldn't.
        local saved_channel = activation_ref.channel_played
        local real_echo = player.echo
        activation_ref.channel_played = false
        -- Finding 7 (2026-08-05 whole-branch review): the whole scan
        -- runs inside ONE pcall so echo/channel_played are restored
        -- exactly once, UNCONDITIONALLY, right after -- not just
        -- protecting the single Spells.can_play_spell call site that
        -- happened to be the one observed faulting. player.echo is live
        -- state, not a pure value -- a throw anywhere inside this loop
        -- (can_play_spell, or a future change to it) used to skip the
        -- restore on the very next line, leaking the inflated echo
        -- permanently; the surrounding continuation drain pcalls and
        -- advances silently, so nothing would ever print. Restoring
        -- from OUTSIDE the pcall, after it returns either way, is what
        -- makes the restore impossible to skip.
        local ok = pcall(function()
            for _, card_name in ipairs(hand) do
                local card = CARD_DB and CARD_DB[card_name]
                if card and (card.card_type == "channel" or card.card_type == "swift") then
                    local d_cost = discounted_cost(card_name)
                    -- S77 F1: affordable after the seat's Catalyst bearers
                    -- too (play_it offers them on the discounted price).
                    -- S204: and Syphon / Harvest (offered by the same stage).
                    -- S204 fix round (F3): this door never asks a bot seat
                    -- (`bot_ask` false), so a bot's price counts no discard.
                    if real_echo >= Spells.catalyst_min_cost(player_key, d_cost, card_name, { bot_ask = false }) then
                        -- Boost echo only enough to satisfy can_play_spell's
                        -- own (full-cost) check -- discounted_cost already
                        -- proved this card affordable at the price it will
                        -- actually be charged, so this cannot let anything
                        -- through that isn't genuinely playable.
                        -- (S74: d_cost + 2 is get_echo_cost's own price
                        -- unless floored, so the boost covers it too.)
                        -- S78 F1: tonumber -- CARD_DB prints Liastrum
                        -- Decimation's cost "X", and comparing it threw
                        -- inside this ONE pcall, so an LD anywhere in hand
                        -- blanked the whole scan (nothing was ever offered).
                        player.echo = math.max(real_echo, tonumber(card.echo_cost) or 0, d_cost + 2)
                        local check = Spells.can_play_spell(player_key, card_name)
                        player.echo = real_echo
                        -- S318 (triage7 A14): and something to aim it at now (the engine's own probe, as Reclaim
                        -- Spell's list): a spell with no legal target cannot be played (December 2026 FAQ: a legal
                        -- target is checked before the payment), so it is not offered
                        local live = not Spells.spell_target_live or Spells.spell_target_live(player_key, card_name)
                        if check.valid and live then
                            table.insert(playable, card_name)
                        end
                    end
                end
            end
        end)
        activation_ref.channel_played = saved_channel
        player.echo = real_echo
        if not ok then
            return {}
        end
        return playable
    end

    -- S199: the price each fixed-cost card is charged, for the prompt's
    -- label (Disruptor, Arcane and Spell Focus are in it; an X-cost card's
    -- price waits for its X).
    local function prices_of(playable)
        local out = {}
        for _, name in ipairs(playable) do
            local def = Spells.DEFINITIONS and Spells.DEFINITIONS[name]
            if not (def and def.x_cost) then
                out[name] = discounted_cost(name)
            end
        end
        return out
    end

    local function run(done)
        local done_called = false
        local function done_once()
            if done_called then
                return
            end
            done_called = true
            done()
        end

        if State.current_activation ~= activation_ref or activation_ref._liastrum_used then
            done_once()
            return
        end

        -- `playable` is a shared upvalue between revalidate and
        -- callback (not a value captured once and left stale) --
        -- revalidate REASSIGNS it, so a callback firing after a
        -- revalidate that changed the eligible set validates against
        -- the CURRENT list, mirroring Call the Fallen's `matches`.
        local playable = find_playable()
        if #playable == 0 then
            done_once()
            return
        end

        State.enqueue_decision({
            type = "liastrum_transmuter",
            player_key = player_key,
            -- S199 fix round (F7b): no `prices` here -- every route to the
            -- screen (State._drain_decision_queue, the auto-resolver arm of
            -- State.enqueue_decision) runs `revalidate` first, which writes
            -- the prices read at promotion; a price read now would be stale.
            context = { playable = playable, discount = 2 },
            -- Hand/echo can change between enqueue and promotion (an
            -- earlier continuation on this same defeat resolves first),
            -- and the activation this trigger is scoped to can end.
            -- G1 forbids stranding a queued entry: if this drops the
            -- entry, it must be the one calling done() for it.
            revalidate = function(entry)
                if State.current_activation ~= activation_ref or activation_ref._liastrum_used then
                    done_once()
                    return false
                end
                playable = find_playable()
                if #playable == 0 then
                    done_once()
                    return false
                end
                entry.context.playable = playable
                entry.context.prices = prices_of(playable)
                return true
            end,
            on_refused = function()
                done_once()
            end,
            callback = function(choice)
                if not choice or not choice.card_name then
                    -- Decline: not "playing a spell" -- no echo change,
                    -- the once-per-activation privilege stays unused.
                    done_once()
                    return
                end
                local valid = false
                for _, name in ipairs(playable) do
                    if name == choice.card_name then
                        valid = true
                        break
                    end
                end
                if not valid then
                    done_once()
                    return
                end
                if State.current_activation ~= activation_ref then
                    -- The activation this trigger was scoped to is gone
                    -- (or replaced) by the time the player answered --
                    -- the window has passed.
                    done_once()
                    return
                end

                local card_name = choice.card_name
                local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]

                -- S78 F1 (LD-c): an X-cost spell with no legal X at the
                -- discounted price is refused HERE, before the privilege
                -- is spent -- never a walk that aborts "No legal amount"
                -- after the once-per-activation use is gone.
                local room = x_room(def)
                if room ~= nil and room < 1 then
                    if printToAll then
                        printToAll(
                            "[Liastrum Transmuter] no legal X for " .. tostring(card_name),
                            { r = 0.8, g = 0.8, b = 0.8 }
                        )
                    end
                    done_once()
                    return
                end

                -- Set BEFORE anything below can fail: choosing a card
                -- spends the once-per-activation privilege even if the
                -- player goes on to cancel targeting.
                activation_ref._liastrum_used = true

                -- The cast at its final price `charged`; `commit` exhausts
                -- the Catalyst bearers the seat accepted, once it paid.
                local function cast_at(targets, charged, commit)
                    if State.current_activation ~= activation_ref then
                        done_once()
                        return
                    end
                    -- the spell is named by its own cast line, once it is played
                    glog("Liastrum Transmuter: " .. gseat(player_key) .. " plays a spell for 2 Echo less")
                    State.players[player_key].echo = State.players[player_key].echo - charged
                    local saved_channel = activation_ref.channel_played
                    -- S235 (owner ruling 2026-12-10): nor is it a channel "from your hand" for Dual
                    -- Spell's count -- the hand's channel, this one and Dual Spell's second are all
                    -- allowed in one activation, in any order. Restored with `channel_played` below.
                    local saved_hand_count = activation_ref.channels_played_from_hand
                    -- Fix round 1, finding 4: this free cast is not the
                    -- player's normal per-activation channel -- clear
                    -- the flag before the real cast (find_playable
                    -- already validated against this SAME cleared state
                    -- above), matching the precedent this handler
                    -- mirrors (Spell Plunder / Rippling Potential,
                    -- spells.lua:2174 / :2243). Without this the free
                    -- cast can be silently rejected by can_play_spell's
                    -- "already played a channel this activation" gate
                    -- even though find_playable offered it.
                    activation_ref.channel_played = false
                    -- Fix round 1, finding 2: scope the free-cast flag
                    -- to THIS player. Spells.play_spell passes a
                    -- callback (on_done below), so
                    -- SpellsSwift.check_timing_window runs as a genuine
                    -- LIVE decision -- if the flag were the old blanket
                    -- `true`, the opponent's own Spells.get_echo_cost
                    -- call inside that window would ALSO see it and
                    -- price their counter-swift at 0.
                    activation_ref._free_next_spell = player_key
                    -- S73 F2 (revB-rules MAJOR-2): what this callback puts
                    -- back, as plain data for a reload inside the nested
                    -- cast (Spells.open_nested_cast) -- its `false`, not a
                    -- saved value, exactly as below.
                    local nested_rec = Spells.open_nested_cast(
                        activation_ref,
                        player_key,
                        {
                            _free_next_spell = false,
                            channel_played = saved_channel,
                            channels_played_from_hand = saved_hand_count,
                        },
                        nil,
                        {
                            "_free_next_spell",
                            "channel_played",
                            "channels_played_from_hand",
                        }
                    )
                    -- S204 fix round (F2): the accepted reducers (Catalyst's
                    -- exhaust, Syphon / Harvest's discards) are made when
                    -- the nested cast is PAID -- before it resolves, never
                    -- on its refusal (disarmed below).
                    local disarm = Spells.commit_at_payment(player_key, card_name, commit)
                    -- S321 (triage8 T8-L-E1): this door paid `charged` above and the cast
                    -- runs free, so a cancel line must say the echo WAS spent (Runefold's
                    -- marker, named for this door). Taken at the cast's payment; dropped
                    -- below when the cast never got that far.
                    if Spells.mark_runefold_paid and (tonumber(charged) or 0) > 0 then
                        Spells.mark_runefold_paid(player_key, card_name, charged, "Liastrum Transmuter")
                    end
                    Spells.play_spell(player_key, card_name, targets or {}, function(result)
                        if Spells.take_runefold_paid then
                            Spells.take_runefold_paid(player_key, card_name)
                        end
                        local unspent = disarm()
                        Spells.close_cast_tail(nested_rec)
                        if State.current_activation == activation_ref then
                            activation_ref._free_next_spell = false
                            activation_ref.channel_played = saved_channel
                            activation_ref.channels_played_from_hand = saved_hand_count
                        end
                        if result and result.valid == false then
                            -- play_spell rejected the cast without
                            -- spending the card (e.g. a channel
                            -- triggered off a retaliation kill mid-
                            -- opponent's activation) -- refund the
                            -- echo pre-deducted for the discount.
                            State.players[player_key].echo = State.players[player_key].echo + charged
                        else
                            -- S77 F1: the cast paid -- the accepted
                            -- Catalyst bearers were exhausted (and S204's
                            -- discards made) at its payment, never on the
                            -- refusal above (Spells.commit_at_payment). A
                            -- commit the payment did not run is said.
                            if unspent and printToAll then
                                printToAll(
                                    "[Liastrum Transmuter] "
                                        .. tostring(card_name)
                                        .. ": the accepted cost reducers were not applied at payment",
                                    { r = 1, g = 0.3, b = 0.3 }
                                )
                            end
                            -- Fix round 1, finding 3: play_spell already
                            -- moved the card hand->discard LOGICALLY.
                            -- Neither Bridge on_spell_resolved listener
                            -- fires physically for this path -- there
                            -- was no drag-drop (Bridge._pending_spell_
                            -- drop is nil, this card was HUD-slot-
                            -- picked) and on_card_discarded fires with
                            -- source="spell_played", not
                            -- "reactive_swift" -- so mirror the move
                            -- explicitly.
                            --
                            -- Finding 1 (2026-08-05 whole-branch
                            -- review): pcall-wrapped (via
                            -- guarded_bridge_call) so a fault here can't
                            -- skip done_once() below (G1) -- matches
                            -- Death's Whisper (:1032-ish) and Call the
                            -- Fallen (:421-ish), which already wrap
                            -- their own physical mirrors this way; this
                            -- call site was the one left bare.
                            if Bridge and Bridge.discard_hand_card_by_name then
                                guarded_bridge_call(
                                    "[Liastrum Transmuter] physical discard mirror failed for " .. player_key,
                                    function()
                                        Legacies._mirror_hand_discard(player_key, card_name, "Liastrum Transmuter")
                                    end,
                                    {
                                        source = "Liastrum Transmuter",
                                        card = card_name,
                                        seat = player_key,
                                        believed = "in the discard pile, not in the hand",
                                    }
                                )
                            end
                        end
                        done_once()
                    end)
                end

                -- S77 F1 (cover-lens MAJOR 2): this door charges OUTSIDE
                -- Spells.pay_cast_cost (the nested cast below is free), so
                -- it offers Catalyst itself, on the DISCOUNTED price -- the
                -- two reductions stack (ruling). Echo only: no Soul
                -- Sacrifice route here, so a No that leaves the price
                -- unpayable is "Cancel cast".
                local function play_it(targets)
                    -- S273 fix round (F6): this door refuses on its own
                    -- paths (no Spells.play_spell), so it forgets a walk held
                    -- in front of a committing slot itself.
                    local function forget_held_walk()
                        if Phases and Phases.drop_deferred_walk then
                            Phases.drop_deferred_walk(targets)
                        end
                    end
                    if State.current_activation ~= activation_ref then
                        forget_held_walk()
                        done_once()
                        return
                    end
                    -- S78 F1 (LD-c): priced HERE, after the walk, at the X
                    -- it chose (nil for a fixed-cost spell) -- then the
                    -- Catalyst stage on that price, as for any Transmuter
                    -- cast (CT-a).
                    local discounted = discounted_cost(card_name, Spells.x_of(def, targets))
                    Spells.offer_catalyst(
                        player_key,
                        card_name,
                        discounted,
                        true,
                        0,
                        function(ok_c, _why, price, commit)
                            if not ok_c then
                                forget_held_walk()
                                -- S193 (R-H2): never cast, the card stays hidden.
                                Spells.tell_seat(
                                    player_key,
                                    tostring(card_name) .. ": cast cancelled",
                                    { r = 0.8, g = 0.8, b = 0.8 }
                                )
                                done_once()
                                return
                            end
                            local charged = price or discounted
                            if (State.players[player_key].echo or 0) < charged then
                                forget_held_walk()
                                -- Defensive: offer_catalyst only settles a No
                                -- as a decline when echo covers the price.
                                done_once()
                                return
                            end
                            cast_at(targets, charged, commit)
                        end,
                        -- S204 fix round (F1): the hand cards the spell's own
                        -- answers take are never its discount's discard.
                        {
                            no_soul_sacrifice = true,
                            reserved = Spells.hand_reserved(player_key, card_name, targets),
                        }
                    )
                end

                -- One set of continuations, whichever picker consumes them.
                local pick_opts = {
                    on_targets = function(targets)
                        play_it(targets)
                    end,
                    on_cancel = function()
                        done_once()
                    end,
                    -- Fix round 1, finding 1 (G1): without this, a
                    -- render failure on the target picker strands
                    -- done() forever -- see
                    -- Phases._prompt_spell_target's own doc comment.
                    on_refused = function()
                        done_once()
                    end,
                }

                -- S30 A2c: prefer the ordered multi-slot spec over the
                -- one-slot sugar, matching Phases._action_spell. Before
                -- this, a discounted Shatter cast through this door walked
                -- no slots and silently kept the target's item.
                if def and def.target_slots then
                    -- S78 F1 (LD-c): an X-cost def's number slot reads the
                    -- door's discount off the trigger context. Handed ONLY
                    -- to an X-cost def -- a reaction def's filters read a
                    -- non-nil trigger_context as "a reaction opened this".
                    if def.x_cost then
                        pick_opts.trigger_context = x_discount_ctx()
                    end
                    Phases._walk_target_slots(player_key, card_name, def, pick_opts)
                elseif def and def.target_filter then
                    Phases._prompt_spell_target(player_key, card_name, def, pick_opts)
                else
                    play_it({})
                end
            end,
        })
    end
    return run, find_playable
end

function Legacies._register_liastrum_transmuter(player_key)
    Events.on("on_unit_defeated", function(data)
        if data.killer_owner ~= player_key then
            return
        end
        if data.owner == player_key then
            return
        end
        -- Once per activation; no activation in progress -> no trigger (the
        -- card text is scoped to "once per activation"). process_defeat
        -- clears State.current_activation (in _finalize_defeat, AFTER the
        -- continuations drain this handler's `run` joins) when the
        -- defeated unit itself was the active one -- captured here, before
        -- that can happen, so `activation_ref` names the SAME activation
        -- throughout this trigger's life even though the global slot may
        -- later change or go nil underneath it.
        local activation_ref = State.current_activation
        if not activation_ref then
            return
        end
        if activation_ref._liastrum_used then
            return
        end
        -- S290: already offered for this defeat, ahead of Last Wail (the
        -- initiative seat put it first: Legacies.liastrum_before_last_wail).
        local dying = State.units[data.unit_id]
        if dying and dying._liastrum_offered == player_key then
            return
        end

        local run = Legacies._liastrum_build(player_key, activation_ref)

        if data.continuations then
            -- S71 (review A, the S66 C8 rule): a queued thunk IS a section 14.4
            -- trigger, and a trigger that can do nothing must not raise an
            -- order prompt. Queue only when the hand holds a channel / swift at
            -- all -- the only cards find_playable can ever return. The COST
            -- check stays at drain time: Essence Binder's echo may land first,
            -- and that order is exactly the stake the prompt exists for.
            local holds_spell = false
            for _, card_name in ipairs(State.players[player_key].hand or {}) do
                local card = CARD_DB and CARD_DB[card_name]
                if card and (card.card_type == "channel" or card.card_type == "swift") then
                    holds_spell = true
                    break
                end
            end
            if not holds_spell then
                return
            end
            table.insert(data.continuations, run)
        else
            -- Sync fallback: spec harness / any caller that fires
            -- on_unit_defeated without seeding continuations.
            run(function() end)
        end
    end, {
        source_id = "legacy:liastrum_transmuter:" .. player_key,
        owner = player_key,
        description = "Liastrum Transmuter",
        priority = 3,
    })
end
Legacies._handlers["Liastrum Transmuter"] = Legacies._register_liastrum_transmuter

---S290 (December 2026 FAQ p51, IHRENIV + LIENA, WHO DREAMS: "If a unit's defeat
---triggers both Last Wail and an opponent's Liastrum Transmuter, does the player
---with initiative determine which player's effect resolves first? A: Yes."):
---the initiative seat's Liastrum Transmuter offer for the defeat of the Spirit
---`spirit_id`, whose Last Wail (`wail_owner`'s) is about to be offered -- only
---when the seat would really be offered it by this defeat: the handler's own
---tests (it defeats an enemy -- Combat.defeat_killer_owner, the reading
---process_defeat makes; an activation is under way and has not used it) and a
---spell the discount makes castable (find_playable). nil otherwise, for a bot
---seat (today's order), and when the initiative seat owns the Spirit (the
---question would tell it the other hand: S236's rule, docs/decisions.md).
---@param spirit_id string
---@param wail_owner string
---@param killer_id string|nil
---@return table|nil { seat = string, run = fun(done: fun()) }
function Legacies.liastrum_before_last_wail(spirit_id, wail_owner, killer_id)
    local seat = State.initiative
    if (seat ~= "player1" and seat ~= "player2") or seat == wail_owner then
        return nil
    end
    if State.bot_picks and State.bot_picks(seat) then
        return nil
    end
    if not (Events._handlers_by_source and Events._handlers_by_source["legacy:liastrum_transmuter:" .. seat]) then
        return nil
    end
    local unit = State.units[spirit_id]
    if not unit or unit.owner == seat or unit._liastrum_offered == seat then
        return nil
    end
    if not (Combat and Combat.defeat_killer_owner) or Combat.defeat_killer_owner(spirit_id, killer_id) ~= seat then
        return nil
    end
    local activation_ref = State.current_activation
    if not activation_ref or activation_ref._liastrum_used then
        return nil
    end
    local run, find_playable = Legacies._liastrum_build(seat, activation_ref)
    if #find_playable() == 0 then
        return nil
    end
    return { seat = seat, run = run }
end

-- 7. Death's Whisper: when unit within 6" is defeated, peek top card, may place on bottom
--    NOTE: This is on Seeker In'Gor (a unit passive), not a legacy. Registered here for dispatch.
--    2026-08-04 Phase C Task 1 (C1): rewritten onto the G2 continuation shape
--    (docs/superpowers/plans/2026-08-04-phase-c-reactive-prompts.md). The
--    defeated unit is still in State.units when on_unit_defeated fires --
--    _finalize_defeat removes it only after the continuations drain
--    (combat.lua:1049) -- so the bearer scan uses Movement.is_within on the
--    two unit ids (rim-to-rim, G6) as the primary path. data.position is
--    kept as a fallback for a caller that doesn't guarantee the unit is
--    still present (combat.lua's own payload never sets it today; specs and
--    any future caller may).
function Legacies._register_deaths_whisper(player_key)
    -- S215: idempotent -- Events.on does not dedupe by source_id, and the engine
    -- now registers this per seat itself (Legacies.register_deaths_whisper_net);
    -- a second registration (a legacy, a spec, a reload) replaces the first.
    Events.off("legacy:deaths_whisper:" .. player_key)
    Events.on("on_unit_defeated", function(data)
        local defeated = State.units[data.unit_id]

        -- S215 fix round: ONE look per bearer in range (the card text is per unit, and the FAQ on Noxious Fumes:
        -- each instance triggers). Collected in id order (pairs is unordered); the looks are identical, so their
        -- order among themselves is no choice, and they ride this seat's one trigger as several items.
        local bearers = {}
        for uid, u in pairs(State.units) do
            if u.owner == player_key and EffectRegistry.has_skill(uid, "Death's Whisper") then
                local in_range
                if defeated then
                    in_range = Movement.is_within(uid, data.unit_id, 6)
                elseif data.position then
                    -- Rim-correct on the ONE side that has a unit. G6 wants
                    -- rim-to-rim, but the defeated model is already gone from
                    -- State.units here and only a bare position survives, so
                    -- there is no second standee to read a radius from.
                    --
                    -- That is exactly Movement.is_within_position's ONE-SIDED
                    -- form (no `extra_radius`): against a bare point, rim-to-rim
                    -- IS centre-minus-one-radius. Collapsed onto the shared
                    -- primitive (A7 leftover) -- it subtracts the same
                    -- Bridge.get_base_radius (bridge.lua), keeps the same 0.75"
                    -- FALLBACK_BASE_RADIUS_INCHES for an unresolvable GUID, and
                    -- compares with the same 0.001" epsilon, so the legal range
                    -- is unchanged. Its two-sided sibling is endgame.lua's
                    -- _unit_nearby_husk, which passes the husk's base radius as
                    -- `extra_radius`.
                    --
                    -- (An earlier version of this comment claimed the radius was
                    -- "unknowable" without hardcoding a private constant. That
                    -- was wrong and it propagated: Bridge.get_base_radius is
                    -- PUBLIC. The bad rationale was cited by spells_swift.lua to
                    -- justify a check that rejected every legal placement. The
                    -- line-number citations that replaced it -- bridge.lua:2277,
                    -- phases.lua:1023, endgame.lua:183 -- had all gone stale
                    -- within two sessions, so this block names functions now.)
                    --
                    -- This branch is unreachable in production anyway:
                    -- combat.lua's on_unit_defeated payload never sets
                    -- data.position, and State.units[unit_id] is cleared only
                    -- AFTER the continuation drain -- so `defeated` is non-nil
                    -- on every real path and the rim-correct branch above runs.
                    in_range = Movement.is_within_position(uid, data.position, 6)
                else
                    in_range = false
                end
                if in_range then
                    bearers[#bearers + 1] = uid
                end
            end
        end
        if #bearers == 0 then
            return
        end
        table.sort(bearers)

        -- G2 shape (docs/superpowers/plans/2026-08-04-phase-c-reactive-prompts.md
        -- Global Constraint G2): the whole peek/prompt is deferred into
        -- run(done) so it runs at the moment it's actually queued/shown, not
        -- at handler-fire time -- a continuation queued behind an earlier
        -- one on the same defeat could otherwise fire on_cards_peeked (and
        -- capture a since-stale top card) well before it's actually its
        -- turn.
        local function run(done)
            -- One-shot guard (fix round 3, finding 2). rescue_on_clobber is
            -- NOT set on this entry (see enqueue_decision below), so today
            -- state.lua's promote-step revalidate call (state.lua:761) is
            -- the ONLY place revalidate ever runs for a Death's Whisper
            -- entry -- that is what makes calling done() from inside
            -- revalidate's false branch safe right now. But state.lua's
            -- clobber-rescue path (state.lua:~304-313) re-runs revalidate a
            -- SECOND time on an already-shown, still-queued entry whenever
            -- rescue_on_clobber is true, and a rescued entry is revalidated
            -- a THIRD time at its later re-promotion (state.lua:761 again).
            -- A future author who flips rescue_on_clobber = true on this
            -- entry (nothing here forbids it) would reopen the door to
            -- done() firing more than once -- the exact S19
            -- double-application shape (the NEXT continuation on this same
            -- defeat re-running). Guarding done() itself, structurally,
            -- means that risk can never come back regardless of what
            -- state.lua does or how many times revalidate/on_refused/
            -- callback end up invoked on this entry.
            local done_called = false
            local function done_once()
                if done_called then
                    return
                end
                done_called = true
                done()
            end

            local top = Phases._peek_top(player_key, 1)
            if #top == 0 then
                done_once()
                return
            end
            -- Fire peek event for Ark's Vision, now that the prompt is
            -- actually being shown. S135: through fire_cards_peeked -- the
            -- reveal is answered before this prompt (FAQ p16), and the card
            -- shown is re-read after it.
            Legacies.fire_cards_peeked(player_key, top, "deaths_whisper", function()
                local shown_now = Phases._peek_top(player_key, 1)
                if #shown_now == 0 then
                    done_once()
                    return
                end
                Legacies._enqueue_deaths_whisper(player_key, shown_now[1], done_once)
            end)
        end

        if data.continuations then
            for _ = 1, #bearers do
                table.insert(data.continuations, run)
            end
        else
            -- Bare-fire fallback (e.g. legacy spec harnesses that fire
            -- on_unit_defeated without continuations): one look after the
            -- other, each started when the previous one is answered.
            local n = 0
            local function next_look()
                n = n + 1
                if n <= #bearers then
                    run(next_look)
                end
            end
            next_look()
        end
    end, {
        source_id = "legacy:deaths_whisper:" .. player_key,
        owner = player_key,
        description = "Death's Whisper",
        priority = 3,
    })
end
Legacies._handlers["Death's Whisper"] = Legacies._register_deaths_whisper

---S215 (Mad Jonru stage 5, plan finding 2): Death's Whisper is a UNIT skill (In'Gor, Epitaph Librarian), but it was
---reached only through `Legacies.register` over a LEGACY card's skills, and no legacy prints it: in a real game it
---never fired. The per-seat listener reads every unit the seat controls with the skill (`has_skill`), so it is
---registered for both seats unconditionally, here at load and by EffectRegistry.reset / rehydrate_after_load (a
---wiped bus, a reload), the way Necrophage's and Convoke Fallen's listeners are. Idempotent.
function Legacies.register_deaths_whisper_net()
    if not (Events and Events.on and Events.off) then
        return
    end
    for _, pk in ipairs({ "player1", "player2" }) do
        Legacies._register_deaths_whisper(pk)
    end
end
Legacies.register_deaths_whisper_net()

---S135: Death's Whisper's own prompt, split out of its continuation so it can
---be raised AFTER Ark's Vision's reveal (Legacies.fire_cards_peeked).
---@param player_key string
---@param card string the top card shown
---@param done_once fun() the continuation's one-shot completion
function Legacies._enqueue_deaths_whisper(player_key, card, done_once)
    State.enqueue_decision({
        type = "deaths_whisper",
        player_key = player_key,
        context = { card = card },
        -- The on_cards_peeked fire above can itself change the deck
        -- (e.g. Ark's Vision drawing the peeked card as a spell)
        -- before this entry is promoted -- re-peek and rewrite the
        -- shown card, or drop the entry entirely if nothing is left
        -- to peek. G1 forbids stranding a queued entry: if we are
        -- about to tell the drain "never mind, don't show this",
        -- we must be the ones who call done() for it, since the
        -- drain's silent-drop path (state.lua's
        -- State._drain_decision_queue) does not.
        revalidate = function(entry)
            local now = Phases._peek_top(player_key, 1)
            if #now == 0 then
                done_once()
                return false
            end
            entry.context.card = now[1]
            return true
        end,
        on_refused = function()
            done_once()
        end,
        callback = function(choice)
            local move_to_bottom = choice and choice.place == "bottom"
            if move_to_bottom then
                -- Re-ruling wave (2026-08-04): the mirror runs
                -- SYNCHRONOUSLY here, wrapped in pcall, with
                -- done_once() called UNCONDITIONALLY right after --
                -- this is the only ordering where the physical
                -- operation sees the deck state the player actually
                -- acted on. Supersedes the prior "consolidated fix
                -- wave" ruling (Wait.frames BEFORE done_once(),
                -- reverted here): done_once() runs the ENTIRE rest
                -- of the defeat/turn pipeline synchronously, which
                -- can reach Phases._action_after_activation ->
                -- Phases.advance() -> end phase ->
                -- Phases._do_refresh() -> Bridge.draw_cards BEFORE a
                -- Wait.frames-deferred mirror's frame ever runs --
                -- so the deferred mirror bottomed whatever card was
                -- on top AT THAT LATER MOMENT, not the one the
                -- player chose: a silent, permanent card-identity
                -- desync. Going back to a synchronous call (fix
                -- round 1's ordering) is safe against round 1's
                -- actual gap -- "a fault IN the mirror strands
                -- done()" -- because Bridge._resolve_deck /
                -- _try_zone_scan's own unguarded `obj.type` read,
                -- the one enumerated-object access that could fault
                -- with a CLR NullReferenceException bypassing pcall
                -- (feedback_tts_stale_userdata), is hardened at the
                -- source (bridge.lua's _try_zone_scan, re-ruling
                -- wave R2) to return nil instead of faulting. An
                -- ordinary Lua error is the only thing left that can
                -- reach this pcall, and it does.
                --
                -- Finding 6 (2026-08-05 whole-branch review): the
                -- LOGICAL reorder below must be GATED on the mirror
                -- actually having run, not performed unconditionally
                -- alongside it. Bridge.move_deck_top_to_bottom
                -- no-ops (and reports it via its return value) on a
                -- deck with fewer than 3 physical cards -- a 2-card
                -- deck is the interesting case, since a genuine
                -- two-card swap WOULD be logically observable.
                -- Reordering the logical deck regardless (the old
                -- behavior) desynced engine and physical state
                -- permanently: the next Bridge.draw_card would pop
                -- the logically-reordered top card but physically
                -- take the OTHER one. Engine/physical consistency
                -- outranks honouring the player's choice on a deck
                -- this small (controller ruling) -- so a no-op
                -- mirror leaves BOTH orders untouched, reported to
                -- the player via a chat beacon rather than silently
                -- ignored.
                local mirrored = true
                -- Finding 6 ("Final fixes 2", 2026-08-05): capture
                -- the reason Bridge.move_deck_top_to_bottom's own
                -- doc block now returns as a SECOND value, so the
                -- no-op beacon below reports the actual cause
                -- instead of hardcoding "deck is too small" for
                -- every one of its five other no-op/fault paths.
                local no_op_reason = nil
                if Bridge and Bridge.move_deck_top_to_bottom then
                    local ok_mirror, result, reason = pcall(function()
                        return Bridge.move_deck_top_to_bottom(player_key)
                    end)
                    if not ok_mirror then
                        mirrored = false
                        if printToAll then
                            printToAll(
                                "[Death's Whisper] physical mirror failed for "
                                    .. player_key
                                    .. ": "
                                    .. tostring(result),
                                { 1, 0.5, 0.5 }
                            )
                        end
                    else
                        mirrored = result == true
                        no_op_reason = reason
                    end
                end
                if mirrored then
                    local removed = table.remove(State.players[player_key].deck, 1)
                    if removed then
                        table.insert(State.players[player_key].deck, removed)
                    end
                    glog_peek("Death's Whisper", player_key, true)
                else
                    glog_peek("Death's Whisper", player_key, false)
                    if printToAll then
                        printToAll(
                            "[Death's Whisper] "
                                .. player_key
                                .. "'s deck could not be physically reordered ("
                                .. tostring(no_op_reason or "unknown reason")
                                .. ") -- keeping it on top.",
                            { 1, 0.8, 0.4 }
                        )
                    end
                end
            else
                glog_peek("Death's Whisper", player_key, false)
            end
            -- else leave on top (default)
            --
            -- done_once(), not done() directly, for the same reason
            -- revalidate/on_refused above use it (fix round 3,
            -- finding 2). Called UNCONDITIONALLY -- the mirror
            -- attempt above never gates it.
            done_once()
        end,
    })
end

-- 8. Everlasting Heart (S220): NO handler of its own. The printed relic reads
-- "When this unit is defeated, if it's not a Seeker, return it to its owner's
-- hand." and the carrier IS defeated (July 2026 FAQ p20 EVERLASTING HEART), so
-- the ordinary defeat runs -- on_unit_defeated and every defeat ability, the
-- opponent's mastery, the -10 relic penalty, the husk, the kit to the discard,
-- the activation teardown -- and only the card's destination changes:
-- Combat.process_defeat (and Gift of Flesh's own defeat, effects/spells.lua)
-- send a carrier's card to its owner's HAND (Combat.heart_returns_to_hand) with
-- one "[Everlasting Heart] ... was defeated" line (Combat.say_heart_return).
-- Until S220 an on_lethal_damage handler here removed the carrier itself and
-- fired no on_unit_defeated, so every defeat listener missed the defeat.

-- =========================================================
-- Batch 2: Damage/Combat Legacies + Warding Insight
-- =========================================================

-- Damage spell effects (used by Dreadful Command)
--
-- S117 (play-test P, E1): "whenever you play a damage-dealing spell" (SKILL_DB
-- "Dreadful Command"). The list below the first seven held only the generic
-- damage resolvers, so every spell with its OWN resolver whose printed text
-- deals damage was silently not damage-dealing. Added: each spell whose card
-- text (CARD_DB ability_text) itself says "deal ... damage" -- quoted per key:
--   corpse_explosion       Corpse Explosion  "Deal 3 damage to all other units within 3 inches."
--   cataclysmic_blast      Cataclysmic Blast "Deal 5 damage to all units within 3 inches of that point."
--   deaths_call            Death's Call      "Deal 3 damage to each non-Fallen unit on the battlefield."
--   heartstab_blast        Heartstab Blast   "Deal 3 damage to all units nearby that ally."
--   natures_wrath          Nature's Wrath    "Deal 2 damage to all units on that terrain piece."
--   ravenous_swarm         Ravenous Swarm    "Deal 4 damage to an enemy and 2 damage to an ally."
--   shatter                Shatter           "Deal 2 damage to an enemy and destroy one of its equipped items."
--   choice_of_brutality    Choice of Brutality "Deal damage to an enemy equal to the cost of the banished card"
--   trample_through        Trample Through   "Deal 3 damage to each unit it passes over this way."
--   liastrum_decimation    Liastrum Decimation "Deal X damage to an enemy."
--   ymirian_rage           Ymirian Rage      "Deal 5 damage to a unit."
--   crackling_trap         Crackling Trap    "Deal 4 damage to any number of units within 3 inches of that husk."
--   sacrifice_heal         Somber Surrender  "Deal any amount of damage to an ally you own, up to its health."
--   retribution            Retribution       "deal that same amount of damage back to the attacker."
-- NOT added (the text deals no damage itself, or only on one branch -- an
-- owner question, docs/progress S117): Dilemma of Fate (an opponent picks heal
-- OR damage), Rites of Might / Thunderous Devastation (an attack's damage),
-- Trial of Stone (two attacks), Writhing Pain (Frailty).
local _DAMAGE_EFFECTS = {
    single_damage = true,
    multi_damage = true,
    conditional_damage = true,
    damage_and_buff = true,
    damage_aoe = true,
    damage_and_heal = true,
    damage_chain = true,
    corpse_explosion = true,
    cataclysmic_blast = true,
    deaths_call = true,
    heartstab_blast = true,
    natures_wrath = true,
    ravenous_swarm = true,
    shatter = true,
    choice_of_brutality = true,
    trample_through = true,
    liastrum_decimation = true,
    ymirian_rage = true,
    crackling_trap = true,
    sacrifice_heal = true,
    retribution = true,
}
-- S117: exported read-only for spec/s117_engine_fixes_spec.lua (the
-- every-damage-spell table check).
Legacies._DAMAGE_EFFECTS = _DAMAGE_EFFECTS

-- Prevention/cancel/redirect effects (used by Warding Insight)
local _PREVENTION_EFFECTS = {
    counter_spell = true,
    reversion = true,
    prevent_damage = true,
    resonant_guard = true,
    floor_health = true,
    redirect_ranged = true,
    -- S288: NOT rush_absorb. December 2026 FAQ p52, ARK OF LAMENTATION + RUSH OF SALVATION: "Q: Does Warding Insight
    -- trigger when I play Rush of Salvation to have another unit absorb damage from an attack? A: No."
    price_of_devotion = true,
    -- S224 fix round (F1): Expropriate cancels the spell it answers -- only "if you do" (a card banished): its
    -- resolver marks the window's context, read by the handler below
    expropriate = true,
}

-- =========================================================
-- Shared helpers for the Batch 2 reactive prompts (S24 Stage 8)
-- =========================================================

---Wrap a completion function so it can only ever run once.
---Every prompt in this batch can reach its completion from three places that
---are only *theoretically* mutually exclusive -- `callback`, `on_refused`,
---and a `revalidate` that drops the entry -- and state.lua's rescue path
---(rescue_on_clobber) deliberately runs `revalidate` a SECOND time on an
---already-shown entry, then a THIRD time at its later re-promotion
---(state.lua:334-343, :866). A double completion is the S19 double-
---application shape: the next continuation on the same drain runs twice.
---Guard it structurally instead of reasoning about which combinations are
---reachable today -- the same reasoning Death's Whisper's `done_once`
---records at legacies.lua:1018-1035.
---@param fn function
---@return function
local function _one_shot(fn)
    local called = false
    return function()
        if called then
            return
        end
        called = true
        fn()
    end
end

---Chain back into the flow that a reaction interrupted, when (and only when)
---nothing else will.
---
---BLOCKER, NAMED LOUDLY (S24 Stage 8): three of the prompts below hang off
---emitters that fire BARE -- `on_damage_prevented` (combat.lua:444) and
---`on_spell_resolved` (spells.lua:2866). Neither seeds a `continuations`
---table, so neither can suspend: the emitter's tail runs one statement after
---our handler returns, and every one of those tails ends in
---`Phases._prompt_action()` (phases.lua:1005 attack tail, :1666 skill tail,
---:1546 spell tail), which raises `action_choose_action` through a plain
---State.set_pending_decision and CLOBBERS whatever prompt we just put up.
---(The survey's claim that `_prompt_action` no-ops on a live
---pending_decision is wrong -- that guard is in `_action_activate`,
---phases.lua:367, and does not cover these paths.)
---
---THE REAL FIX IS ONE LINE IN THE EMITTER, and it is out of scope for this
---change (legacies.lua only): swap those two `Events.fire(...)` calls for
---`Events.fire_async(event, payload, tail)` (events.lua:301-313), which
---seeds `payload.continuations` and drains it before running the tail --
---exactly what `on_move_resolved` already does at phases.lua:910-956. Every
---handler below is already written in the G2 continuation shape, so the day
---that lands they sequence correctly with NO further change here.
---
---Until then the mitigation is `rescue_on_clobber = true` on those three
---entries: state.lua pushes a clobbered queue entry back onto the HEAD of
---the queue (re-validating it first) instead of dropping it, so the reaction
---resurfaces at the next free slot rather than being silently lost. That
---deferral has NO ordering barrier (state.lua:218-225) -- which is why each
---of the three carries a `revalidate` that re-checks its own preconditions
---and completes cleanly when they no longer hold.
---
---A rescued entry resolves at a moment when NOTHING is going to re-prompt:
---the emitter's tail already ran. That is what this function repairs. It is
---deliberately conservative -- it never raises over a live prompt, and it
---only hands the seat over when there WAS an activation at raise time and it
---is gone now (so it can never spuriously advance the turn from an idle
---board).
---@param had_activation boolean Whether State.current_activation was set when the prompt was raised
---@param owner_at_raise string|nil Seat to hand off to if that activation has since ended
local function _resume_owning_flow(had_activation, owner_at_raise)
    if State.pending_decision then
        -- Somebody else owns the slot: they will drive the flow, not us.
        return
    end
    if State.current_activation then
        Phases._prompt_action()
    elseif had_activation and owner_at_raise then
        Phases._action_after_activation(owner_at_raise)
    end
end

---Mirror a run of deck takes onto the PHYSICAL deck without shuffling, and
---report EXACTLY ONCE -- the one door the four legacy deck exits (S41 / CA-49)
---use to keep the table agreeing with `State.players[pk].deck`.
---
---🔴 NO-SHUFFLE IS THE WHOLE POINT, not a preference. Every caller below
---re-reads `deck[1]` immediately after its take -- Ark's Vision's emitter
---re-peeks in the same frame, Molech's Augury and Chaotic Impulse both gate
---their next mutation on `deck[1] == shown` -- so the older
---`Phases.mirror_deck_takes_to_hand`, which ends in a shuffle, would make that
---second read meaningless. `Phases.mirror_deck_takes_no_shuffle` is the sibling
---built for exactly this (phases.lua), and it is the ONLY one that can also send
---a card somewhere other than the hand.
---
---What the wrapper already did for you by the time `on_done` runs:
--- * a FAILED take has been repaired -- the card pulled back out of the
---   destination list the caller put it in, returned to the TOP of the deck, and
---   beaconed. So `results[i].ok == false` means "nothing moved, and the engine
---   has been put back"; the caller owes only its own tail. That holds for a
---   THROWN mirror as well: the wrapper's own throw arm does the same repair
---   before it settles, because all four callers act on the promise rather than
---   on which kind of failure it was, and a throw used to fabricate `ok = false`
---   with the card still sitting in the destination list -- a free draw out of a
---   failure.
--- * a HEADLESS seat (no Bridge, or no physical deck anywhere) reports
---   `ok = true, guid = nil`. That is what keeps every pre-fixture spec and every
---   busted run behaving exactly as before.
---
---Two things this adds on top, and both are G1 obligations rather than polish:
---the mirror is resolved by NAME at call time (a spec that monkey-patches
---`Phases.mirror_deck_takes_no_shuffle` is honoured), and if it is absent or
---throws, `on_done` still fires -- with `ok = true` for the absent case (that is
---headless) and `ok = false` for a throw (the card's fate is unknown, which for a
---caller about to act on it is the same answer as a refusal). A handler whose
---`finish()` lives inside `on_done` freezes the drain if `on_done` never comes.
---@param player_key string
---@param takes table[] `{ {name = string, dest = "hand"|"banish"|"discard"}, ... }` in peek order
---@param on_done fun(results: table[]) one entry per take, `{ ok=, guid=, reason= }`
local function _mirror_deck_takes(player_key, takes, on_done)
    local reported = false
    local function report(results)
        if reported then
            return
        end
        reported = true
        if on_done then
            on_done(results)
        end
    end

    ---@param ok boolean
    ---@param reason string|nil
    local function settle_all(ok, reason)
        local results = {}
        for i = 1, #takes do
            results[i] = { ok = ok, reason = reason }
        end
        report(results)
    end

    ---Do the mirror's own repair, here, for the one failure that never reaches
    ---it: a THROW. Each take's card comes back out of the destination list the
    ---caller already put it in, and the removed names go back on TOP in peek
    ---order -- `Phases._put_on_top` inserts a list front-first, so passing them
    ---in peek order restores the order they were peeked in.
    ---
    ---A name the destination list no longer holds is NOT restored: five seconds
    ---is long enough for the seat to have played or discarded the card, and
    ---putting the name back on the deck as well MINTS a copy. That is the
    ---mirror's own `if removed` guard (phases.lua), for the same reason.
    local function repair_takes()
        local player = State and State.players and State.players[player_key]
        if type(player) ~= "table" then
            return
        end
        local restored = {}
        for _, take in ipairs(takes) do
            local list = take.dest and player[take.dest]
            if type(list) == "table" then
                for k = #list, 1, -1 do
                    if list[k] == take.name then
                        table.remove(list, k)
                        table.insert(restored, take.name)
                        break
                    end
                end
            end
        end
        if #restored > 0 and Phases and Phases._put_on_top then
            pcall(Phases._put_on_top, player_key, restored)
        end
    end

    local mirror = Phases and Phases.mirror_deck_takes_no_shuffle
    if type(mirror) ~= "function" then
        settle_all(true, nil)
        return
    end
    local ok_call, err = pcall(mirror, player_key, takes, report)
    if not ok_call and not reported then
        if printToAll then
            printToAll("[Engine] the deck mirror threw: " .. tostring(err), { 1, 0.5, 0.5 })
        end
        -- 🔴 REPAIR BEFORE SETTLING, because the callers read `ok == false` as
        -- "the engine has been put back" (see the promise above) and act only on
        -- their own tail. Without this the throw arm reported a refusal while the
        -- card stayed in the caller's destination list and out of the deck.
        pcall(repair_takes)
        settle_all(false, "the deck mirror threw")
    end
end

-- 9. Andravon's Protection: "Whenever a source would deal damage to an ally
--    you own, you may discard a card to prevent up to 3 damage from that
--    source." Bearer: Andravon (which also carries Divine Retribution).
--
--    S24 Stage 8 -- FATAL BUG FIXED. This used to raise a BARE
--    State.set_pending_decision from inside the on_damage_about_to_be_dealt
--    handler and then edit `payload.amount` FROM THE CALLBACK.
--    Events.fire_pipeline (events.lua:116-142) runs handlers synchronously
--    and never suspends, so Combat.apply_damage's
--    _apply_after_continuations had ALREADY read payload.amount
--    (combat.lua:441) and applied the hit before the player could answer:
--    the prompt (once it had a UI branch at all) accepted a click and
--    changed nothing. G2 names this exact shape. It is now a continuation on
--    `payload.continuations` -- the channel Persist / Protection defer on
--    (effects/templates.lua:820-885) -- so the drain suspends until the
--    answer arrives and the reduction lands BEFORE the damage.
--
--    G7 boundary: `continuations` is seeded only when the caller passed
--    on_complete (`async_ok`, combat.lua:397), so this can never offer on a
--    bare 3-arg apply_damage -- i.e. on splash / area ticks, which the
--    standing ruling keeps bare. Short-circuit up front exactly as Persist
--    does rather than queueing a continuation nobody will drain.
--
--    Because done() is now reachable ONLY from inside the decision callback,
--    on_refused is MANDATORY (G1 rule (i)+(ii)): without it an unrenderable
--    prompt stalls the whole damage/defeat chain (measured c3 == 0,
--    templates.lua:858-870).
--
--    "up to 3" is resolved as "the most it can": there is no amount picker,
--    so the prompt says "prevent up to 3" and the engine prevents
--    min(3, amount). A 1/2/3 sub-pick would need a second decision type for
--    a choice that is only ever relevant when the player wants to leave an
--    ally on low HP on purpose.
---S288 (December 2026 FAQ p19, ANDRAVON): "Q: If an ally you own with the Frailty 2 ability would suffer 3 damage
---(before applying Frailty), would using Andravon's Protection trigger Divine Retribution? A: Yes. Follow-up
---Question: If the damage is fully prevented, does the unit still suffer the extra damage from Frailty? A: No."
---Frailty adds its extra in the synchronous pipeline (priority 4) and records it as `payload.frailty_extra`; this
---prevention drains afterwards, so it judges the damage before Frailty: up to 3 of that, and a full prevention
---takes Frailty's extra away with it (nothing dealt, so Divine Retribution's full-prevention test holds).
---@param payload table the on_damage_about_to_be_dealt payload
---@return number base the damage before Frailty
---@return number prevented what Andravon's Protection prevents (up to 3 of `base`)
---@return number removed what the discard takes off the payload (the Frailty extra too on a full prevention)
---@return number extra Frailty's extra on this damage
function Legacies._andravon_figures(payload)
    local now = math.max(0, tonumber(payload.amount) or 0)
    local extra = math.max(0, math.min(now, tonumber(payload.frailty_extra) or 0))
    local base = now - extra
    local prevented = math.min(3, base)
    local removed = prevented
    if prevented >= base then
        removed = now
    end
    return base, prevented, removed, extra
end

function Legacies._register_andravons_protection(player_key)
    Events.on("on_damage_about_to_be_dealt", function(payload)
        if not payload.continuations then
            -- Caller didn't opt into async damage: the prevention can only
            -- land before the hit via the continuations drain, so skip
            -- rather than queueing a continuation no one will run. Mirrors
            -- Persist / Protection / Distract (templates.lua:822-828).
            return
        end
        -- S198: Relentless damage "cannot be prevented": no offer, no discard.
        if payload.relentless then
            return
        end
        local unit = State.units[payload.target_id]
        if not unit or unit.owner ~= player_key then
            return
        end
        -- S160 (delegated ruling 26): "an ally YOU OWN" -- an enemy this seat
        -- controls through Entrap the Mind is "just an ally" (July 2026 FAQ).
        if State.owns and not State.owns(unit, player_key) then
            return
        end
        if payload.amount <= 0 then
            return
        end
        -- Guarded, not indexed bare: this handler is fired by
        -- Events.fire_pipeline, which does NOT pcall its handlers, so a
        -- player_key with no State.players row threw straight out of
        -- Combat.apply_damage (survey gotcha 7).
        local player = State.players[player_key]
        if not player or not player.hand or #player.hand == 0 then
            return
        end

        table.insert(payload.continuations, function(done)
            local finish = _one_shot(done)

            ---Is there still damage to prevent AND a card to pay with?
            ---Re-evaluated rather than snapshotted: checked at DRAIN time
            ---(not at fire time -- an earlier-draining continuation such as
            ---Protection or Vexillum may have already zeroed the damage, and
            ---a nested flow may have emptied the hand), and AGAIN from
            ---`revalidate`, because an ENQUEUED entry can sit in the queue
            ---across other decisions before it is promoted. Prompting for a
            ---discard that prevents nothing is worse than not prompting.
            ---@return table|nil hand The live hand, or nil when the offer is dead
            local function still_offerable()
                if payload.amount <= 0 then
                    return nil
                end
                local pl = State.players[player_key]
                local hand = pl and pl.hand
                if not hand or #hand == 0 then
                    return nil
                end
                return hand
            end

            local hand = still_offerable()
            if not hand then
                finish()
                return
            end
            -- ENQUEUE, not a plain raise (G2 / G1). S24 Stage 8 adversarial
            -- pass: this used to be State.set_pending_decision, and the
            -- `on_refused` two lines below was therefore UNREACHABLE on the
            -- displacement path -- state.lua:332 only owes on_refused to a
            -- `_queued` entry, and `_queued` is stamped by enqueue_decision
            -- alone. A plain-raised prompt displaced by any other raiser was
            -- dropped with no chain-back at all, so `finish()` never ran,
            -- `done()` never ran, and Combat.apply_damage's continuation drain
            -- stalled SILENTLY: no damage, no on_damage_dealt, no attack tail,
            -- no action prompt (measured: on_complete count 0, expected 1 --
            -- exactly the failure combat.lua:533-537 documents).
            --
            -- Enqueuing also fixes the mirror-image damage: a plain raise
            -- CLOBBERS whatever prompt already owns the slot. A queued entry
            -- waits for it instead and is promoted by the next trailing drain.
            --
            -- Deliberately NO rescue_on_clobber. A rescued entry has no
            -- ordering barrier (state.lua's doc block) and this one is holding
            -- an apply_damage drain open -- deferring it to an arbitrary later
            -- moment would leave the hit in limbo across unrelated flows. Being
            -- dropped-and-refused is correct here: the drain advances at once,
            -- the reaction reads as declined, and the damage lands normally.
            -- Same ruling as Persist / Protection / Distract.
            -- S193 (online test, item 4.3): the other seat's damage now waits
            -- on this seat's choice -- tell it so, privately and without naming
            -- the reaction (the prompt itself is hidden from it online).
            -- S193 review NIT-5: told from `revalidate`, which the queue runs
            -- each time it PROMOTES this entry (immediately when nothing else
            -- is up, later when it waited): so only once the prompt is really
            -- shown, never for an entry a game-over refusal or a dead
            -- revalidate dropped. Latched: told once per prompt.
            local waiting_told = false
            State.enqueue_decision({
                type = "andravons_protection",
                player_key = player_key,
                context = {
                    target_id = payload.target_id,
                    damage = payload.amount,
                    -- S288: what the discard takes off (Frailty's extra too on a full prevention)
                    prevent = select(3, Legacies._andravon_figures(payload)),
                    -- S290: the figures the outcome line says (the damage before Frailty, what is prevented of
                    -- it, Frailty's extra), for the prompt's text
                    base = (Legacies._andravon_figures(payload)),
                    prevented = select(2, Legacies._andravon_figures(payload)),
                    frailty_extra = select(4, Legacies._andravon_figures(payload)),
                    -- Live alias of the hand, so the card-pick panel renders
                    -- what the player actually holds at click time without
                    -- the UI having to reach back into State.
                    hand = hand,
                },
                revalidate = function(entry)
                    local fresh = still_offerable()
                    if not fresh then
                        -- G1: the drain's silent-drop path does NOT complete
                        -- for us, so complete here -- otherwise dropping a
                        -- stale entry stalls the damage drain just as surely
                        -- as the missing on_refused did.
                        finish()
                        return false
                    end
                    entry.context.damage = payload.amount
                    entry.context.prevent = select(3, Legacies._andravon_figures(payload))
                    local f_base, f_prevented, _, f_extra = Legacies._andravon_figures(payload)
                    entry.context.base = f_base
                    entry.context.prevented = f_prevented
                    entry.context.frailty_extra = f_extra
                    entry.context.hand = fresh
                    if not waiting_told then
                        waiting_told = true
                        Legacies._tell_damage_waiting(player_key)
                    end
                    return true
                end,
                on_refused = function()
                    finish()
                end,
                callback = function(choice)
                    if choice and choice.card_name then
                        local discarded = Phases._discard_from_hand(player_key, choice.card_name)
                        if discarded then
                            -- Recomputed rather than reusing the value shown:
                            -- the prompt and the answer are separated by a
                            -- real player click.
                            -- S288: judged on the damage before Frailty (Legacies._andravon_figures).
                            local before, prevented, removed, extra = Legacies._andravon_figures(payload)
                            payload.amount = math.max(0, (tonumber(payload.amount) or 0) - removed)
                            local frailty_note = ""
                            if extra > 0 then
                                frailty_note = (payload.amount <= 0) and " (fully prevented: Frailty adds no damage)"
                                    or (" (Frailty adds " .. tostring(extra) .. ")")
                            end
                            if rawget(_G, "Cues") and Cues.legacy_used then
                                pcall(Cues.legacy_used, player_key, "Andravon's Protection")
                            end -- S264
                            -- S193 (item 4.3): the outcome, public (the paid
                            -- discard and the amount are public: delegated ruling 21).
                            if printToAll then
                                pcall(
                                    printToAll,
                                    "Andravon's Protection prevented "
                                        .. tostring(prevented)
                                        .. " of "
                                        .. tostring(before)
                                        .. frailty_note,
                                    { r = 0.75, g = 0.85, b = 1 }
                                )
                            end
                            -- S193 (item 6.13): the same fact in the game log
                            if GameLog and GameLog.add then
                                pcall(
                                    GameLog.add,
                                    "Andravon's Protection prevented "
                                        .. tostring(prevented)
                                        .. " of "
                                        .. tostring(before)
                                        .. " damage to "
                                        .. GameLog.unit_name(payload.target_id)
                                        .. frailty_note
                                )
                            end
                            -- S42 Task B (B1): physical mirror. Phases._discard_from_hand
                            -- only pops the logical hand and fires on_card_discarded with
                            -- source = "discard_from_hand" -- bridge.lua's only
                            -- on_card_discarded listener (_on_card_discarded_reactive_swift)
                            -- filters on source == "reactive_swift", so that event moves
                            -- nothing. Same shape as Relentless Surge and Soul Tethering:
                            -- guarded so a bridge fault can't skip `finish()` below (G1 --
                            -- this callback runs under Combat.apply_damage's continuations
                            -- drain, and `finish` is the only chain-back to it).
                            if Bridge and Bridge.discard_hand_card_by_name then
                                guarded_bridge_call(
                                    "[Andravon's Protection] physical discard mirror failed for " .. player_key,
                                    function()
                                        Legacies._mirror_hand_discard(
                                            player_key,
                                            choice.card_name,
                                            "Andravon's Protection"
                                        )
                                    end,
                                    {
                                        source = "Andravon's Protection",
                                        card = choice.card_name,
                                        seat = player_key,
                                        believed = "in the discard pile, not in the hand",
                                    }
                                )
                            end
                        end
                    end
                    finish()
                end,
            })
        end)
    end, {
        source_id = "legacy:andravons_protection:" .. player_key,
        owner = player_key,
        priority = 2, -- prevention priority: drains before Persist (4) sees the amount
        relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
    })
end
Legacies._handlers["Andravon's Protection"] = Legacies._register_andravons_protection

-- 10. Caldera's Fist: "While an ally you own is performing attacks or being
--     attacked, you may destroy an item equipped to it. If you do, choose
--     one: this attack deals 2 extra damage, or this attack deals 2 fewer
--     damage." Bearer: Will of the Forge (which also carries Hammerhaft's
--     Heritage).
--
--     S24 Stage 8 -- FATAL BUG FIXED, same shape as Andravon's Protection
--     above: payload.amount was edited from the callback of a bare
--     set_pending_decision raised inside a synchronous pipeline handler, so
--     the modifier landed after the damage had already been applied. Now a
--     continuation on payload.continuations (G2/G7), with on_refused
--     mandatory for the same G1 reason.
--
--     Three further fixes the sweep found:
--
--     (a) ITEM FILTER. The old test was `att_data.card_type ~= "relic"`,
--         which admits ANY non-relic CARD_DB row. The real equipment
--         card_type is "attachment" (G5; data/card_database.json has 16
--         attachment + 15 relic), so this now tests == "attachment".
--
--     (b) THE PLAYER PICKS THE ITEM. The old handler picked the first
--         non-relic attachment `ipairs` happened to yield and offered no
--         choice, so a unit carrying two items had an arbitrary one
--         destroyed. And `is_own_attack` was evaluated first and won
--         outright, so when BOTH the attacker and the defender were yours
--         (friendly fire) only the attacker's items were ever offered.
--
--     (c) PRESENTATION. The choice is genuinely three-way (+2 / -2 /
--         decline) and does not fit the two-button HUD. Rather than add a
--         second `calderas_fist_mod` decision type for the sign -- a whole
--         extra type, extra UI branch and extra clobber surface for one
--         binary -- the item pick and the sign are FLATTENED into one
--         option list on the shared card-pick panel (G4: reuse
--         _show_card_pick_panel, never stand up a new picker), with the HUD
--         "Decline" button as the third option. That is also what makes (b)
--         free: every (item, modifier) pair across every eligible unit is
--         just another row.
--
--         The panel resolves `{ card_name = entry.name }`, so `name` is an
--         opaque per-option key (`cf1`, `cf2`, ...) looked up in a
--         closure-local map, and `label` carries the readable text. Options
--         are ordered by context: +2 first when it is our attack, -2 first
--         when we are being hit. Both signs stay offered either way -- the
--         card lets a defender pay an item to make an incoming hit WORSE,
--         which is legal if pointless, and ordering (not omission) is the
--         right way to express that.
--
--     Interaction preserved deliberately: EffectRegistry.unequip_attachment
--     fires on_item_destroyed (registry.lua:618), which Hammerhaft's
--     Heritage -- the OTHER skill on this same legacy card -- converts to
--     echo (legacies.lua:608-620). Under the old ordering the item was
--     destroyed (and the echo gained) even though the damage modifier was a
--     no-op; now the destruction and the modifier land together.
---S126: the damage an attack's result would deal from `attacker_id`'s stats
---NOW (preview reads: a one-shot stays up), by the result's class -- the
---recompute Caldera's Fist needs after destroying the attacker's item.
---@return number
function Legacies._attack_damage_now(attacker_id, target_id, result, attack_type)
    local ctx = {
        attack_type = attack_type,
        attacker_id = attacker_id,
        defender_id = target_id,
        preview = true,
        result_type = result.result_type,
    }
    local function st(name)
        return Combat.effective_stat(attacker_id, name, ctx) or 0
    end
    local rt = result.result_type
    local base
    if rt == "crit_hit" then
        base = st("pow_hit") + st("pow_graze") + st("pow_mod")
    elseif rt == "hit" then
        base = st("pow_hit") + st("pow_mod")
    elseif rt == "graze" then
        base = st("pow_graze") + st("pow_mod")
    else
        base = Config.CRIT_GRAZE_DAMAGE
    end
    -- S289 (December 2026 FAQ, ATTACK p12): the Devastate / Rend the attack carries (Templates.attack_riders) are part
    -- of its damage, at the level the attacker has NOW: an item that gave one and is destroyed takes it off too.
    local riders = 0
    for _, part in ipairs(type(result.riders) == "table" and result.riders or {}) do
        local lv = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(attacker_id, part.name)
        riders = riders + math.min(tonumber(part.amount) or 0, tonumber(lv) or 0)
    end
    return base + st("bonus_damage") + riders
end

function Legacies._register_calderas_fist(player_key)
    Events.on("on_damage_about_to_be_dealt", function(payload)
        -- Only applies to attack damage -- and, since S126, to Rebounding
        -- Throw's ranged attack, which the engine resolves as spell damage
        -- (July 2026 FAQ p34, WILL OF THE FORGE + REBOUNDING THROW: "If I play
        -- Rebounding Throw, can I destroy the item with the Caldera's Fist
        -- ability? A: Yes.").
        local sc0 = payload.source_context
        if payload.source ~= "attack" and not (type(sc0) == "table" and sc0.rebounding_throw) then
            return
        end
        if not payload.continuations then
            -- G7: same short-circuit as Andravon's Protection above.
            return
        end
        local source_unit = State.units[payload.source_unit_id]
        local target = State.units[payload.target_id]
        local is_own_attack = source_unit ~= nil and source_unit.owner == player_key
        local is_own_defense = target ~= nil and target.owner == player_key
        if not is_own_attack and not is_own_defense then
            return
        end

        -- Collect EVERY destroyable item on every unit of ours involved in
        -- this exchange. Both sides when both are ours (fixes the
        -- attacker-wins-outright bug); order puts our attacker's items
        -- first so the natural reading (+2 on our own swing) leads.
        local candidates = {}
        local function collect(uid, u)
            if not u or not u.attachments then
                return
            end
            -- S53 / R-S53-7: "a unit you OWN". Entrap the Mind flips `owner` to
            -- the caster for its controlled activation, so the owner test above
            -- admits an entrapped ENEMY -- the caster could destroy the enemy's
            -- item, the S53 item-destroyed award would pay the TRUE owner (who
            -- lost it), Hammerhaft would pay the caster and the card would go
            -- to the caster's discard. Entrap records the true owner on the
            -- unit (`_entrapped_true_owner`, set at the flip, cleared at the
            -- restore); a unit whose true owner is not this seat offers nothing.
            if u._entrapped_true_owner ~= nil and u._entrapped_true_owner ~= player_key then
                return
            end
            for _, att in ipairs(u.attachments) do
                local att_data = CARD_DB and CARD_DB[att]
                if att_data and att_data.card_type == "attachment" then
                    table.insert(candidates, { unit_id = uid, item = att })
                end
            end
        end
        if is_own_attack then
            collect(payload.source_unit_id, source_unit)
        end
        if is_own_defense then
            collect(payload.target_id, target)
        end
        if #candidates == 0 then
            return
        end

        -- Named so Combat.relentless_lost can splice the prompts it re-raises
        -- right after this one (owner's ruling 2026-12-10).
        local self_cont
        self_cont = function(done)
            local finish = _one_shot(done)

            -- `by_key` is rebuilt in lockstep with the option list below and
            -- is closed over by the callback, so a click always resolves
            -- against the LATEST render rather than a stale one.
            local by_key = {}

            ---Rebuild the option list from the live board. Called at DRAIN
            ---time (an earlier continuation may have destroyed or moved one of
            ---these items, or absorbed the whole hit) and AGAIN from
            ---`revalidate`, because an ENQUEUED entry can sit in the queue
            ---across other decisions before it is promoted.
            ---@return table[] options Empty when there is nothing left to offer
            local function build_options()
                by_key = {}
                local options = {}
                if payload.amount <= 0 then
                    -- An earlier continuation already absorbed the whole hit;
                    -- there is no attack damage left to modify.
                    return options
                end
                local multi_unit = false
                for _, c in ipairs(candidates) do
                    if c.unit_id ~= candidates[1].unit_id then
                        multi_unit = true
                        break
                    end
                end
                for _, c in ipairs(candidates) do
                    local u = State.units[c.unit_id]
                    local still_equipped = false
                    if u and u.attachments then
                        for _, att in ipairs(u.attachments) do
                            if att == c.item then
                                still_equipped = true
                                break
                            end
                        end
                    end
                    if still_equipped then
                        local prefix = ""
                        if multi_unit then
                            prefix = ((u and u.card_name) or c.unit_id) .. ": "
                        end
                        local mods
                        if payload.relentless then
                            -- S198: Relentless damage "cannot be ... reduced": the
                            -- "2 fewer" half is not offered; "2 extra" still is on the
                            -- attacker's own items. Fix round F4: an item on the unit
                            -- SUFFERING the hit offers nothing -- its only option left
                            -- would be +2 to its own damage, so no prompt for it.
                            if is_own_attack and c.unit_id == payload.source_unit_id then
                                mods = { 2 }
                            else
                                mods = {}
                            end
                        elseif is_own_attack and c.unit_id == payload.source_unit_id then
                            mods = { 2, -2 }
                        else
                            mods = { -2, 2 }
                        end
                        for _, m in ipairs(mods) do
                            local key = "cf" .. tostring(#options + 1)
                            local sign = m > 0 and "+2" or "-2"
                            table.insert(options, {
                                label = prefix .. c.item .. " (" .. sign .. " dmg)",
                                name = key,
                            })
                            by_key[key] = { unit_id = c.unit_id, item = c.item, modifier = m }
                        end
                    end
                end
                return options
            end

            local options = build_options()
            if #options == 0 then
                finish()
                return
            end
            local primary = by_key[options[1].name]

            -- ENQUEUE, not a plain raise (G2 / G1) -- identical reasoning to
            -- Andravon's Protection above, and the same measured failure:
            -- a plain-raised prompt that gets displaced is dropped WITHOUT
            -- on_refused (state.lua:332 owes it only to a `_queued` entry), so
            -- `finish()`/`done()` never fire and apply_damage's continuation
            -- drain stalls forever (on_complete count 0, expected 1). No
            -- rescue_on_clobber, for the same reason as there.
            State.enqueue_decision({
                type = "calderas_fist",
                player_key = player_key,
                context = {
                    -- unit_id / item_name kept from the pre-sweep contract so
                    -- prompt text has a headline item; `options` is what the
                    -- card-pick panel renders and what the callback resolves.
                    unit_id = primary.unit_id,
                    item_name = primary.item,
                    is_attack = is_own_attack,
                    damage = payload.amount,
                    -- S92 (M5): the hit's target, so a bot can read lethality.
                    target_id = payload.target_id,
                    -- round 12d: the damage's source (the attacker), so the mod's journal can name it
                    attacker_id = payload.source_unit_id,
                    options = options,
                },
                revalidate = function(entry)
                    local fresh = build_options()
                    if #fresh == 0 then
                        -- G1: the drain's silent-drop path does NOT complete
                        -- for us, so complete here or the damage drain stalls.
                        finish()
                        return false
                    end
                    local head = by_key[fresh[1].name]
                    entry.context.unit_id = head.unit_id
                    entry.context.item_name = head.item
                    entry.context.damage = payload.amount
                    entry.context.options = fresh
                    return true
                end,
                on_refused = function()
                    finish()
                end,
                callback = function(choice)
                    local pick = choice and choice.card_name and by_key[choice.card_name]
                    if not pick then
                        -- Decline, or a stale click on a page that has since
                        -- been rebuilt. Nothing was spent.
                        finish()
                        return
                    end
                    -- ANSWER-TIME PRECONDITION RE-CHECK. `revalidate` above
                    -- guards the entry only while it is still QUEUED; once the
                    -- prompt is on screen nothing re-checks it, and the prompt
                    -- is suspending a damage drain that other effects run
                    -- underneath. The item can therefore be gone by the time
                    -- the click lands -- destroyed by a sibling reaction, moved
                    -- by a transfer, re-equipped elsewhere.
                    --
                    -- unequip_attachment returns false when the item is not on
                    -- that unit, and returns BEFORE the on_item_destroyed fire
                    -- at its tail, so Hammerhaft's Heritage does not pay out
                    -- either: nothing at all was spent. Discarding that return
                    -- value -- which is what this line used to do -- applied the
                    -- modifier anyway, i.e. handed out the card's effect with
                    -- its entire printed cost ("destroy an item equipped to
                    -- it") skipped, on both signs.
                    --
                    -- A stale pick DECLINES rather than re-offering: nothing has
                    -- been spent, re-rendering a fresh option list under a
                    -- player who has already clicked is its own clobber
                    -- surface, and "the window passed" is the safe reading of a
                    -- cost that can no longer be paid.
                    --
                    -- S43 / CA-50: `destroy` -- the card's own word. A
                    -- successful unequip here therefore still fires
                    -- on_item_destroyed -> Hammerhaft's Heritage (which since
                    -- S53 pays on `destroy`, `defeat` or `banish`), exactly as
                    -- it did before the reason vocabulary existed. And since
                    -- S53 / CA-30 (R-S53-2) a `destroy` ALSO pays the
                    -- OPPONENT this item's echo cost in mastery: spending your
                    -- own item is still an item destroyed without a defeat.
                    --
                    -- S44 / CA-52: the seat and the dock anchor. This callback
                    -- has no `owner` local of its own, and the bearer is ALIVE
                    -- and mid-attack, so the seat is the bearer's `owner` field
                    -- and the anchor is the point its docks are measured from.
                    -- A nil bearer makes the unequip below return false, which
                    -- takes the refusal arm and never reaches the discard.
                    --
                    -- ⚠️ HYGIENE, NOT A GATE — DO NOT WRITE AN EXAMPLE FOR THE
                    -- ORDER. These are read before the unequip for symmetry with
                    -- Shatter and Gift of Flesh, where the ordering IS
                    -- load-bearing (there the unit card moves). Here nothing the
                    -- unequip does can change either value, and that was
                    -- MEASURED (S44 round-2 verifier, mutation 11: moving both
                    -- reads below the unequip is green and provably
                    -- unobservable). `unequip_attachment` rebuilds
                    -- `unit.attachments` / `attachment_guids` and nothing else:
                    -- it leaves the bearer in `State.units`, never assigns
                    -- `.owner`, and never touches `position` or `card_guid` —
                    -- which are the only two fields `_attachment_dock_anchor`
                    -- reads. So no example can go red on this order; one that
                    -- claimed to would be theatre.
                    --
                    -- The one thing it does buy is future-proofing, and it is
                    -- worth a sentence rather than a guard: the unequip fires
                    -- `on_item_destroyed` from its tail, which hands control to
                    -- arbitrary listeners before it returns. Today the engine
                    -- has exactly one (Hammerhaft's Heritage, ~:721) and it only
                    -- adds echo. A future listener that defeated the bearer
                    -- would make a post-unequip read of `owner` nil.
                    local bearer = State.units[pick.unit_id]
                    local owner = bearer and bearer.owner
                    local anchor_pos = _attachment_dock_anchor(bearer)
                    -- BOTH return values. Until S44 this was the one call site
                    -- in the engine that read only the first (registry.lua's own
                    -- doc names it), and it threw away the GUID of the card it
                    -- had just orphaned.
                    -- S126: the attacker's damage from its stats BEFORE the item
                    -- goes (FAQ p25; recomputed after the unequip below).
                    local sc = payload.source_context
                    local res = type(sc) == "table" and type(sc.attack) == "table" and sc.attack or nil
                    local is_attacker = pick.unit_id == payload.source_unit_id
                    local before = nil
                    if is_attacker and res then
                        before = Legacies._attack_damage_now(pick.unit_id, payload.target_id, res, sc.attack_type)
                    end
                    -- S126: health follows a lost +HP (FAQ p25; registry.lua).
                    EffectRegistry._health_follows_hp = true
                    local came_off, removed_guid =
                        EffectRegistry.unequip_attachment(pick.unit_id, pick.item, nil, { reason = "destroy" })
                    EffectRegistry._health_follows_hp = false
                    if not came_off then
                        if printToAll then
                            printToAll(
                                "[Caldera's Fist] "
                                    .. tostring(pick.item)
                                    .. " is no longer equipped -- nothing was destroyed, so the damage is unchanged.",
                                { 1, 0.8, 0.4 }
                            )
                        end
                        finish()
                        return
                    end

                    -- 🔴 S44 / CA-52: THE ITEM IS DESTROYED, SO IT GOES TO THE
                    -- DISCARD -- and until now NEITHER half happened. The name
                    -- never reached `State.players[owner].discard` (so the card
                    -- was un-Reforgeable and the pile silently disagreed with
                    -- the table) and no card was ever moved (so it stayed
                    -- docked and LOCKED under a unit that is still standing —
                    -- the bug class S28 B2 fixed in Shatter, which this now
                    -- copies).
                    --
                    -- Logical insert FIRST: the Bridge stacks the card at the
                    -- height the pile now has (it reads
                    -- `#State.players[pk].discard`). Same order as combat.lua's
                    -- defeat loop, Shatter and Gift of Flesh.
                    --
                    -- The anchor is supplied but NOT required — a bound card
                    -- takes the Bridge's GUID path and never scans. `build_options`
                    -- only ever offers rows whose `card_type == "attachment"`,
                    -- so a relic can never reach this line.
                    table.insert(State.players[owner].discard, pick.item)
                    local moved = false
                    if Bridge and Bridge.move_attachment_card_to_discard then
                        -- G1: this callback MUST reach finish() or the damage
                        -- drain that raised it stalls forever. A live-TTS fault
                        -- in the mirror would otherwise escape through
                        -- State.resolve_decision and freeze the turn.
                        guarded_bridge_call(
                            "[Caldera's Fist] physical discard mirror failed for " .. tostring(owner),
                            function()
                                -- S92 fix round: retried; a LATE success still
                                -- reflows the survivors (the precondition below).
                                moved = Legacies._discard_attachment_with_retry(
                                    owner,
                                    pick.item,
                                    anchor_pos,
                                    removed_guid,
                                    "Caldera's Fist",
                                    nil,
                                    function()
                                        if EffectRegistry.reflow_attachment_cards then
                                            EffectRegistry.reflow_attachment_cards(pick.unit_id)
                                        end
                                    end
                                )
                            end,
                            {
                                source = "Caldera's Fist",
                                card = pick.item,
                                seat = owner,
                                believed = "in the discard pile",
                            }
                        )
                    end
                    -- 🔴 Then, and only then, slide the survivors up. The bearer
                    -- is alive, `unequip_attachment` compacted both lists and
                    -- moved no card, and the dock is index-derived — so after a
                    -- mid-list removal every survivor is one dock too far out.
                    --
                    -- Gated on the removal having actually dispatched, which is
                    -- `reflow_attachment_cards`' stated precondition: reflowing
                    -- while the destroyed card is still parked slides a survivor
                    -- ON TOP of it, and two coincident unlocked Cards are what
                    -- TTS auto-groups into a Deck.
                    if moved and EffectRegistry.reflow_attachment_cards then
                        EffectRegistry.reflow_attachment_cards(pick.unit_id)
                    end

                    -- S126: July 2026 FAQ p24-25, WILL OF THE FORGE: "If a unit is
                    -- equipped with an item that grants an effect that increases
                    -- [POW] or damage has that item destroyed by the Caldera's
                    -- Fist ability, does the increase in [POW] or damage still
                    -- apply? A: No." -- the attacker's damage is recomputed
                    -- without the item and the difference comes off.
                    if before ~= nil and State.units[pick.unit_id] then
                        local after = Legacies._attack_damage_now(pick.unit_id, payload.target_id, res, sc.attack_type)
                        if after < before then
                            payload.amount = math.max(0, payload.amount - (before - after))
                        end
                    end
                    if pick.modifier > 0 then
                        payload.amount = payload.amount + 2
                    else
                        -- Can reach 0, which fires on_damage_prevented
                        -- (combat.lua:444) and chains into Divine Retribution
                        -- when that legacy is also in play.
                        payload.amount = math.max(0, payload.amount - 2)
                    end
                    -- S194: the item was equipped (public) and goes to the discard
                    glog(
                        "Caldera's Fist: "
                            .. gseat(player_key)
                            .. " destroys "
                            .. tostring(pick.item)
                            .. " on "
                            .. gunit(pick.unit_id)
                            .. "; the attack deals 2 "
                            .. (pick.modifier > 0 and "more" or "less")
                            .. " damage"
                    )
                    -- S126: July 2026 FAQ p25, WILL OF THE FORGE: an [HP] item
                    -- destroyed, "decreasing its health to 0 or less, is the unit
                    -- defeated? A: Yes. Follow-up Question: If this unit is
                    -- attacking, since it was defeated, does it deal damage? A:
                    -- No." The bearer is defeated here (no killer: nobody dealt it
                    -- damage) and the attack deals nothing -- nor does an attack
                    -- on a defender that is now gone (the zero below covers that
                    -- case). S284: for a fallen ATTACKER the rule is now the one
                    -- Combat.apply_damage applies to every attack after this drain
                    -- (Combat.attacker_fallen, owner's decision 2026-12-23), which
                    -- reads before this zero: the damage is not dealt, rather than
                    -- prevented, as on every other path an attacker falls first.
                    local bearer_now = State.units[pick.unit_id]
                    if bearer_now and (bearer_now.health or 1) <= 0 then
                        payload.amount = 0
                        local dok = pcall(Combat.process_defeat, pick.unit_id, nil, finish)
                        if not dok then
                            finish()
                        end
                        return
                    end
                    -- Owner's ruling 2026-12-10 (overturns fix round F5; FAQ p24-25):
                    -- the destroyed item was the attacker's only source of Relentless,
                    -- so the hit is no longer Relentless from here. The +2 above stays;
                    -- the prevent / absorb / reduce effects that skipped it run now.
                    -- pcall: finish() below must run whatever happens (G1; the item is gone).
                    local okl, lost = false, false
                    if Combat and Combat.relentless_lost then
                        okl, lost = pcall(Combat.relentless_lost, payload, self_cont)
                    end
                    if okl and lost then
                        glog(
                            "Relentless: "
                                .. gunit(pick.unit_id)
                                .. " lost it with "
                                .. tostring(pick.item)
                                .. "; the rest of this hit is not Relentless"
                        )
                    end
                    finish()
                end,
            })
        end
        table.insert(payload.continuations, self_cont)
    end, {
        source_id = "legacy:calderas_fist:" .. player_key,
        owner = player_key,
        priority = 2,
    })
end
Legacies._handlers["Caldera's Fist"] = Legacies._register_calderas_fist

-- 11. Divine Retribution: when attack damage against an ally is fully
--     prevented, "…that ally may perform an attack against that enemy".
--     "THAT ally" is the ally whose damage was prevented -- data.target_id --
--     and the card offers no choice of a different one. The pre-sweep handler
--     did the opposite: it EXCLUDED data.target_id (`uid ~= data.target_id`)
--     and swung with whichever OTHER owned unit pairs() happened to yield
--     first, so the wrong model attacked and which one it was varied between
--     runs. Same bug class as Relentless Surge (S23), which moved the wrong
--     unit for the same reason. If the defended ally cannot legally attack,
--     the effect does nothing -- it must never fall back to another ally.
--
--     S24 Stage 8: converted from a bare State.set_pending_decision to the
--     G2 shape -- deferred `run(done)`, State.enqueue_decision, revalidate,
--     on_refused, and an explicit chain-back through `finish`. See
--     _resume_owning_flow above for the named blocker this works around:
--     on_damage_prevented fires BARE from combat.lua:444, one statement
--     before apply_damage's on_complete runs the attack tail into
--     Phases._prompt_action(), so today this prompt is clobbered the instant
--     it goes up and only survives via rescue_on_clobber. `run(done)` is
--     already wired to `data.continuations`, so the moment combat.lua
--     switches that fire to Events.fire_async this sequences properly with
--     no change here.
--
--     NOT routed through State.current_activation.granted_actions (the
--     survey's first suggestion), for three reasons, all of which would
--     need phases.lua / actions.lua edits that are out of scope here:
--       (1) Wrong target set. Phases._prompt_granted_attack paints EVERY
--           valid target for the ally (phases.lua:3364-3380); the card names
--           one specific enemy. A grant entry has no way to restrict it.
--       (2) Wrong owner. This fires during the ENEMY's activation, so the
--           grant would be banked on their State.current_activation -- and
--           Actions.execute_granted_attack consumes it via
--           Spells.consume_granted_action, which reads exactly that table.
--       (3) Never drained. Only the skill tail (phases.lua:1665) and the
--           spell tail (:1546) call Phases._drain_granted_actions. The
--           ATTACK tail does not, so an entry pushed here would simply sit
--           there.
--     A two-button HUD prompt is ~8 lines of UI and gets the rules right.
--
--     S258 review (a safety net, not a rule; the owner's worry about endless
--     reaction loops): two seats holding it, two Phasing units and a graze
--     each time answered each other forever. Each offer resolves INSIDE the
--     attack it answers (it hangs on that attack's damage continuations), so
--     `_divine_retribution_chain` counts the offers open right now: +1 when one
--     is enqueued, -1 at its `finish`. Past DIVINE_RETRIBUTION_MAX_CHAIN no
--     further attack is offered, with one line per chain. Not saved; zeroed
--     with the attack-window depth (State.init, Actions.reset, activation
--     start); an offer still open across a reset does not decrement afterwards.
Legacies.DIVINE_RETRIBUTION_MAX_CHAIN = 6
Legacies._divine_retribution_chain = 0
local _dr_epoch = 0
local _dr_said = false

---Zero the Divine Retribution chain (Actions.reset_attack_window_depth calls it).
function Legacies.reset_divine_retribution_chain()
    Legacies._divine_retribution_chain = 0
    _dr_epoch = _dr_epoch + 1
    _dr_said = false
end

---Open one link of the chain: a release function, or nil (and the line, once per chain) past the cap.
---@return fun()|nil
local function _dr_chain_open()
    local n = (Legacies._divine_retribution_chain or 0) + 1
    if n > (Legacies.DIVINE_RETRIBUTION_MAX_CHAIN or 6) then
        if not _dr_said then
            -- (a stop with no open link is a chain of its own: nothing would clear the flag)
            _dr_said = n > 1
            if printToAll then
                printToAll(
                    "Divine Retribution: the chain of answers is too long ("
                        .. tostring(n)
                        .. "), so no further attack is offered.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        end
        return nil
    end
    Legacies._divine_retribution_chain = n
    local epoch = _dr_epoch
    local open = true
    return function()
        if not open then
            return
        end
        open = false
        if epoch == _dr_epoch then
            Legacies._divine_retribution_chain = math.max(0, (Legacies._divine_retribution_chain or 1) - 1)
            if Legacies._divine_retribution_chain == 0 then
                _dr_said = false
            end
        end
    end
end

---`fn` with the link released if it throws (the throw goes on as before).
---@param release fun()
---@param fn fun(choice: any)
---@return fun(choice: any)
local function _dr_release_on_throw(release, fn)
    return function(choice)
        local ok, err = pcall(fn, choice)
        if not ok then
            release()
            error(err, 0)
        end
    end
end

function Legacies._register_divine_retribution(player_key)
    Events.on("on_damage_prevented", function(data)
        -- Only attack damage. S292 (owner ruling 2026-12-24, F.md F3a: "any
        -- attack is an attack regardless if it's granted"): an attack a spell
        -- makes a unit perform -- Rebounding Throw's throw, a Trial of Stone
        -- swing -- deals `source = "spell"` damage marked `spell_attack`; it is
        -- answered too. A spell's own damage (no `spell_attack`) is not.
        if data.source ~= "attack" and not (data.source == "spell" and data.spell_attack) then
            return
        end
        -- S125 (FAQ July 2026 ANDRAVON): "Divine Retribution only triggers if
        -- damage was fully prevented." -- not when it was "redirected or
        -- absorbed (such as by using Protection)", nor "fully reduced (such as
        -- by Resistance)", nor Resistance + Andravon's Protection. The damage
        -- pipeline marks the payload (combat.lua's `prevented`).
        if data.reduced or data.absorbed then
            return
        end
        local target = State.units[data.target_id]
        if not target or target.owner ~= player_key then
            return
        end
        -- S160 (delegated ruling 26): "against an ally YOU OWN" -- a unit this
        -- seat controls through Entrap the Mind is "just an ally" (July 2026 FAQ).
        if State.owns and not State.owns(target, player_key) then
            return
        end
        local attacker_id = data.source_unit_id
        if not attacker_id or not State.units[attacker_id] then
            return
        end
        -- The retaliator IS the defended ally. Ownership was already checked
        -- above (target.owner == player_key); it must also still be standing
        -- and able to make the attack the card grants it.
        local retaliator_id = data.target_id
        -- S292 fix round (ring C, owner 2026-12-24: "follow the texts"):
        -- Dreadheart's Presence -- the banned unit "cannot perform attacks"
        -- this activation, so Divine Retribution's attack is not offered.
        if Actions and Actions.attack_banned and Actions.attack_banned(retaliator_id) then
            if printToAll then
                printToAll(
                    "Divine Retribution: "
                        .. tostring(target.card_name or retaliator_id)
                        .. " cannot attack this activation (Dreadheart's Presence) -- no attack.",
                    { r = 1, g = 0.8, b = 0.6 }
                )
            end
            return
        end

        ---Legality of the free attack, re-evaluated rather than snapshotted:
        ---with rescue_on_clobber this entry can sit in the queue across other
        ---decisions, so "was legal when the damage was prevented" is not
        ---"is legal now".
        ---@return boolean
        local function can_strike()
            local ally = State.units[retaliator_id]
            local enemy = State.units[attacker_id]
            if not ally or not enemy or ally.health <= 0 or enemy.health <= 0 then
                return false
            end
            -- Out of range / no LoS / Ranged Only while adjacent / etc. The
            -- effect cleanly does nothing. Deliberately NOT a scan for some
            -- other ally that could reach: that substitution was the bug.
            return Combat.validate_melee_attack(retaliator_id, attacker_id).valid
                or Combat.validate_ranged_attack(retaliator_id, attacker_id).valid
        end

        if not can_strike() then
            return
        end

        local had_activation = State.current_activation ~= nil
        local owner_at_raise = State.active_player

        local function run(done)
            -- `raise_returned` distinguishes "answered inline, before the
            -- emitter's tail ran" (spec auto-resolver, or a future
            -- fire_async drain) from "answered later, after the tail already
            -- re-prompted". Only the latter owes a chain-back; firing one in
            -- the former case would raise a SECOND action prompt over the
            -- tail's own.
            local raise_returned = false
            -- S258 review: the chain stop (see DIVINE_RETRIBUTION_MAX_CHAIN).
            local release = _dr_chain_open()
            if not release then
                done()
                return
            end
            local finish = _one_shot(function()
                release()
                done()
                if raise_returned then
                    _resume_owning_flow(had_activation, owner_at_raise)
                end
            end)

            local ally_unit = State.units[retaliator_id]
            local attacker_unit = State.units[attacker_id]

            State.enqueue_decision({
                type = "divine_retribution",
                player_key = player_key,
                -- See _resume_owning_flow: without this the attack tail's
                -- Phases._prompt_action() drops this reaction on the floor
                -- every single time.
                rescue_on_clobber = true,
                context = {
                    retaliator_id = retaliator_id,
                    -- NOTE for UI authors: target_id is the ENEMY ATTACKER,
                    -- i.e. the unit the free attack is aimed AT -- not the
                    -- ally whose damage was prevented (that is retaliator_id).
                    target_id = attacker_id,
                    retaliator_card = ally_unit and ally_unit.card_name or retaliator_id,
                    target_card = attacker_unit and attacker_unit.card_name or attacker_id,
                },
                revalidate = function(_entry)
                    if not can_strike() then
                        -- G1: the drain's silent-drop path does not complete
                        -- for us, so complete here.
                        finish()
                        return false
                    end
                    return true
                end,
                on_refused = function()
                    finish()
                end,
                callback = _dr_release_on_throw(release, function(choice)
                    if not choice or not choice.attack then
                        finish()
                        return
                    end
                    -- `choice.retaliator_id` is deliberately ignored: the card
                    -- names the ally, so an id arriving from the UI cannot
                    -- redirect the attack to a different model.
                    local ally_id = retaliator_id
                    if not can_strike() then
                        -- Either model left the table (or the shot stopped
                        -- being legal) between the prompt going up and the
                        -- answer coming back. Nothing was spent or budgeted
                        -- for this free attack, so there is no residue to
                        -- unwind -- just don't swing.
                        finish()
                        return
                    end
                    local swinger = State.units[ally_id]
                    if rawget(_G, "Cues") and Cues.legacy_used then
                        pcall(Cues.legacy_used, player_key, "Divine Retribution")
                    end -- S264
                    -- Free attack (retaliation-style)
                    -- S76 FM-6: the attack type is decided BEFORE the Penance
                    -- offer (it was decided inside the roll callback, from the
                    -- same inputs), so the offer names the attack it precedes.
                    local attack_type = "melee"
                    if not Combat.validate_melee_attack(ally_id, attacker_id).valid then
                        attack_type = "ranged"
                    end
                    -- S258 (owner, 2026-12-16: "any attack is an attack"): the
                    -- defender's attack windows open as for a normal attack --
                    -- declared (Rush of Salvation, Shifting Winds), after the roll
                    -- (Brewing Fate, Fortune's Favor), on a hit (Disembody). A
                    -- redirect moves the attack to the new target (range not
                    -- re-checked, FAQ p23); `victim_id` is that target.
                    Actions.attack_declared_then(ally_id, attacker_id, attack_type, function(victim_id, absorber_id)
                        if not State.units[ally_id] or not State.units[victim_id] then
                            finish()
                            return
                        end
                        local victim_unit = State.units[victim_id]
                        local function strike_card()
                            return victim_unit and victim_unit.card_name or victim_id
                        end
                        -- S76: the free attack is an attack the ally performs
                        -- (PN-4) -- its Penance, immediately before the d20.
                        Combat.penance_then(ally_id, victim_id, attack_type, function()
                            -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after
                            -- this roll (the ally's seat). Removed by it: no attack,
                            -- this reaction's single completion point.
                            Combat.roll_die(
                                player_key,
                                Actions.roll_windows_then(
                                    ally_id,
                                    victim_id,
                                    attack_type,
                                    "Divine Retribution attack",
                                    function(die_value, acc_bonus)
                                        -- S194: the game log's roll line says what this attack is
                                        local ropts = { log_tag = "Divine Retribution" }
                                        if acc_bonus ~= 0 then
                                            ropts.acc_bonus = acc_bonus
                                        end
                                        local result =
                                            Combat.resolve_attack(ally_id, victim_id, attack_type, die_value, ropts)

                                        -- One-shot guarded: this tail is reached from INSIDE
                                        -- apply_damage's continuation drain whenever a reaction
                                        -- resolves inline (Persist calls done() straight away on
                                        -- non-lethal damage). A throw anywhere downstream is
                                        -- swallowed by that drain's pcall and the drain re-advances,
                                        -- re-running the tail and double-processing the defeat.
                                        -- Mirrors combat.lua's `applied` (:435) / `tail_ran` (:493).
                                        -- S75 F2: "that ally may perform an attack" -- an attack
                                        -- resolution (NOT a retaliation) -> on_attack_outcome,
                                        -- after the damage and any defeat, before the chain-back.
                                        -- NOT on_attack_resolved (an unruled emitter conversion).
                                        -- S125 (FAQ July 2026 ANDRAVON): "Q: Is the attack
                                        -- granted by Divine Retribution a retaliation? A: No.
                                        -- ... Follow-up Question: Does that mean that the
                                        -- attack granted by Divine Retribution against a unit
                                        -- with the Counterattack and/or Riposte abilities would
                                        -- trigger that unit's respective ability? A: Yes." So a
                                        -- hit (Counterattack) or graze (Riposte) on a SURVIVING
                                        -- defender ("defeated as the result of a hit ... A:
                                        -- No.", FAQ COUNTERATTACK / RIPOSTE) that can reach the
                                        -- ally (Templates.retaliation_reaches -- a retaliation
                                        -- is a melee attack) retaliates against THAT ally.
                                        -- This path has its own counter step. Since S145 the
                                        -- other free attacks are answered too (card text;
                                        -- Actions._resolve_free_attack), so R-13 no longer
                                        -- stands; a retaliation free hit is still not answered.
                                        local function counter_then(after)
                                            if not State.units[victim_id] or not State.units[ally_id] then
                                                after()
                                                return
                                            end
                                            local rt = result and result.result_type
                                            local skill = nil
                                            if rt == "hit" or rt == "crit_hit" then
                                                skill = "Counterattack"
                                            elseif rt == "graze" then
                                                skill = "Riposte"
                                            end
                                            if
                                                skill
                                                and EffectRegistry
                                                and EffectRegistry.has_skill(victim_id, skill)
                                                and Templates
                                                and Templates.retaliation_reaches
                                                and Templates.retaliation_reaches(victim_id, ally_id)
                                            then
                                                Combat.resolve_retaliation(victim_id, ally_id, after, "retaliation")
                                                return
                                            end
                                            after()
                                        end
                                        local function outcome_then_finish()
                                            Combat.fire_attack_outcome(ally_id, victim_id, attack_type, result, false)
                                            counter_then(finish)
                                        end
                                        local post_damage = _one_shot(function()
                                            if State.units[victim_id] and Combat.check_defeat(victim_id) then
                                                -- process_defeat seeds on_unit_defeated's
                                                -- `continuations` only when on_complete ~= nil
                                                -- (combat.lua:777), and Death Throes falls back to a
                                                -- BARE AoE loop without it (templates.lua:524-534,
                                                -- "Persist / Protection cannot fire here"). Passing
                                                -- one is what opens the reaction channel for the
                                                -- AoE's victims -- and it is now also where this
                                                -- reaction's own completion hangs, so the chain-back
                                                -- waits for the kill to finish resolving.
                                                Combat.process_defeat(victim_id, ally_id, function()
                                                    outcome_then_finish()
                                                end)
                                            else
                                                outcome_then_finish()
                                            end
                                        end)

                                        -- The retaliation-style free attack is an ordinary
                                        -- single-target attack, so the defender's reaction window
                                        -- before damage must be live. apply_damage seeds
                                        -- payload.continuations ONLY when an on_complete is supplied
                                        -- (`async_ok = on_complete ~= nil`, combat.lua:397), and that
                                        -- table is the channel Persist / Protection / Distract defer
                                        -- on. With the 3-arg form the attacker being punished had
                                        -- nowhere to defer to and its reactive save SILENTLY never
                                        -- fired — no error, no prompt, indistinguishable from
                                        -- declining. Same bug shape as _resolve_free_attack (S21) and
                                        -- execute_granted_ap_action (S23).
                                        -- S103: source_context carries the attack result so
                                        -- Phasing / Distract see this attack (the Tempest
                                        -- Scepter path attack had the same omission).
                                        -- S176 (game f01): attack damage. The card grants "an
                                        -- attack" and the FAQ treats it as one (not a retaliation;
                                        -- it triggers Counterattack / Riposte), so a full
                                        -- prevention of it triggers the defender's own Divine
                                        -- Retribution ("fully prevent the damage that would be
                                        -- dealt by an enemy attack"), and the attack reaction
                                        -- swifts (Retribution, Echo of Sarstan) answer it. It was
                                        -- tagged "legacy", which every attack reader skipped.
                                        -- `no_attack_resolved`: no on_attack_resolved follows (only
                                        -- on_attack_outcome), so Hit and Run offers a kill at removal
                                        -- (templates.lua) as it did under the "legacy" tag.
                                        -- S258: the hit window (Disembody) first, then the damage
                                        -- with a Rush of Salvation absorber honoured.
                                        Actions.hit_scored_then(ally_id, victim_id, attack_type, result, nil, function()
                                            if not State.units[ally_id] or not State.units[victim_id] then
                                                finish()
                                                return
                                            end
                                            Actions.apply_attack_damage(ally_id, victim_id, absorber_id, result, {
                                                source = "attack",
                                                source_unit_id = ally_id,
                                                source_context = {
                                                    attack_result = result.result_type,
                                                    attack = result,
                                                    no_attack_resolved = true,
                                                    -- S261 review: melee or ranged as chosen above (Caldera's
                                                    -- Fist recounts a destroyed item's bonus with it, FAQ p25).
                                                    attack_type = attack_type,
                                                },
                                            }, function()
                                                post_damage()
                                            end)
                                        end)
                                    end,
                                    function()
                                        finish()
                                    end
                                ),
                                {
                                    reason = "divine_retribution",
                                    attacker_card = swinger and swinger.card_name or ally_id,
                                    target_card = strike_card(),
                                    -- `callback` above is the ONLY terminal on this path, so a die
                                    -- prompt that cannot be rendered silently drops the free
                                    -- attack with no error on screen. Unlike Dreadful Command
                                    -- (which marks the ally used) and Entrap the Mind (which opens
                                    -- a sub-activation), NOTHING is mutated between answering the
                                    -- divine_retribution prompt and this roll — the free attack is
                                    -- not tracked, spent or budgeted anywhere — so a refusal has
                                    -- nothing to unwind and the die_roll decision itself was
                                    -- already cleared by state.lua before we were called. This
                                    -- branch stays explicit rather than omitted for two reasons:
                                    -- an absent on_refused is indistinguishable from "nobody
                                    -- considered it", and it gives any future pre-roll mutation
                                    -- here a defined teardown point. See the spec pinning the
                                    -- no-residue invariants (no damage, no exhaust, empty slot).
                                    --
                                    -- Residue cleanup differs per site; the beacon does not. The
                                    -- player answered "yes, retaliate" and would otherwise see
                                    -- absolutely nothing happen — indistinguishable from the
                                    -- free attack having missed, or from never having been
                                    -- offered. Say it once, in the shared refusal wording.
                                    -- S24 Stage 8: it must ALSO reach `finish`, which is now
                                    -- this reaction's single completion point.
                                    on_refused = function()
                                        printToAll(
                                            "[Engine] Divine Retribution: die roll could not be prompted — "
                                                .. "the free attack did not happen.",
                                            { r = 1, g = 0.7, b = 0.4 }
                                        )
                                        finish()
                                    end,
                                }
                            )
                        end, function()
                            -- S76 FM-6: the ally's own Penance defeated it -- no free
                            -- attack; this reaction's single completion point.
                            finish()
                        end)
                    end)
                end),
            })
            raise_returned = true
        end

        if data.continuations then
            table.insert(data.continuations, run)
        else
            -- Sync fallback: today's BARE combat.lua fire, and the spec
            -- harness. See _resume_owning_flow for what this costs and what
            -- fixes it.
            run(function() end)
        end
    end, {
        source_id = "legacy:divine_retribution:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end
Legacies._handlers["Divine Retribution"] = Legacies._register_divine_retribution

-- 12. Dreadful Command: "During an ally's activation, whenever you play a
--     damage-dealing spell, a non-Seeker, Fallen ally you own may perform an
--     attack or a move after that spell resolves (once for each ally per
--     activation)." Bearer: Heartlock.
--     Fallen test is EffectRegistry.card_has_subtype (G5). The old
--     `string.find(card.faction, "Fallen")` matched the FACTION "Legion of
--     the Fallen", so every one of that faction's 36 cards was "Fallen" —
--     10 actually carry the subtype.
--
--     S24 Stage 8: this decision type now covers the ALLY PICK ONLY. The
--     old callback hand-rolled the whole compound decision — it expected
--     `{ ally_id, action, target_id, position }` back from a UI that does
--     not exist, ran its own die roll, and (worst) executed the move as a
--     RAW `ally.position = choice.position` write: no speed cap, no
--     rim-to-rim check, no terrain, no engagement / §6.6 free hit, no
--     on_move_resolved (so Overwatch never saw it) and no standee sync, so
--     the physical model stayed put.
--
--     Instead the pick pushes a `{ unit_id, action = "attack_or_move" }`
--     entry onto State.current_activation.granted_actions and hands it to
--     Phases._prompt_granted_choice (phases.lua:3546) — the SAME flow Battle
--     Cry / Valorous Command use. That already paints red Target buttons,
--     accepts a drag for the move, validates it through
--     Actions.execute_granted_move (retaliation, clamps, Overwatch, standee
--     sync), consumes the grant and offers Decline. Driven directly, the
--     Relentless Surge way (legacies.lua:280), rather than left for
--     Phases._drain_granted_actions: when the prompt is answered late (see
--     _resume_owning_flow) the spell tail's own drain has already been and
--     gone.
--
--     Once-per-ally bookkeeping is pinned to the activation that ISSUED the
--     grant, and is given back when the granted action is declined or the
--     ally turns out to be unable to act — the old code marked the ally used
--     at resolve time against whatever State.current_activation happened to
--     be then (nil -> throw; a different activation -> the flag landed in
--     the wrong table).
function Legacies._register_dreadful_command(player_key)
    Events.on("on_spell_resolved", function(data)
        if data.player_key ~= player_key or data.cancelled then
            return
        end
        local act = State.current_activation
        if not act then
            return
        end
        -- S117: "During an ALLY'S activation" (SKILL_DB "Dreadful Command").
        -- The gate only asked for some activation, so a swift played in the
        -- opponent's activation (Brutal Outburst, Retribution) granted an
        -- action into the opponent's activation. The active unit's owner; the
        -- activating seat when that unit has already left the table.
        local active_unit = act.unit_id and State.units[act.unit_id]
        local activation_owner = (active_unit and active_unit.owner) or State.active_player
        if activation_owner ~= player_key then
            return
        end
        -- Check if spell dealt damage
        local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[data.card_name]
        local is_damage = def and _DAMAGE_EFFECTS[def.effect]
        if not is_damage then
            return
        end
        -- Track which allies have been granted actions
        act._dreadful_command_used = act._dreadful_command_used or {}

        ---Eligible allies, recomputed on demand (the entry can sit queued).
        ---Sorted: pairs() order is nondeterministic, and the pick list the
        ---player sees must not shuffle between renders.
        ---@return string[]
        local function eligible_ids()
            local out = {}
            if State.current_activation ~= act then
                return out
            end
            for uid, u in pairs(State.units) do
                if u.owner == player_key and not act._dreadful_command_used[uid] then
                    local card = CARD_DB and CARD_DB[u.card_name]
                    if card and card.card_type ~= "seeker" and EffectRegistry.card_has_subtype(card, "Fallen") then
                        table.insert(out, uid)
                    end
                end
            end
            table.sort(out)
            return out
        end

        ---Card-pick entries for `ids`. The panel shows `label` and resolves
        ---`{ card_name = name }`, so unit ids ride in `name`
        ---(_show_liastrum_transmuter, ui.lua:3069-3092, is the precedent).
        ---@param ids string[]
        ---@return table[]
        local function entries_for(ids)
            local out = {}
            for _, uid in ipairs(ids) do
                local u = State.units[uid]
                table.insert(out, { label = (u and u.card_name) or uid, name = uid })
            end
            return out
        end

        local eligible = eligible_ids()
        if #eligible == 0 then
            return
        end

        local owner_at_raise = State.active_player

        local function run(done)
            local raise_returned = false
            local finish = _one_shot(function()
                done()
                if raise_returned then
                    _resume_owning_flow(true, owner_at_raise)
                end
            end)

            local now = eligible_ids()
            if #now == 0 then
                finish()
                return
            end

            State.enqueue_decision({
                type = "dreadful_command",
                player_key = player_key,
                rescue_on_clobber = true,
                context = { eligible = now, entries = entries_for(now) },
                revalidate = function(entry)
                    local fresh = eligible_ids()
                    if #fresh == 0 then
                        finish()
                        return false
                    end
                    entry.context.eligible = fresh
                    entry.context.entries = entries_for(fresh)
                    return true
                end,
                on_refused = function()
                    finish()
                end,
                callback = function(choice)
                    -- The card-pick panel resolves { card_name = <unit id> };
                    -- `ally_id` is accepted too so an engine-side or scripted
                    -- resolve can name the ally directly.
                    local ally_id = choice and (choice.ally_id or choice.card_name)
                    if not ally_id or not State.units[ally_id] then
                        finish()
                        return
                    end
                    if State.current_activation ~= act then
                        -- The activation ended (or changed) while the prompt
                        -- was up. Granting into a foreign activation is the
                        -- wrong-bucket bug; drop cleanly instead.
                        finish()
                        return
                    end
                    local still_eligible = false
                    for _, uid in ipairs(eligible_ids()) do
                        if uid == ally_id then
                            still_eligible = true
                            break
                        end
                    end
                    if not still_eligible then
                        finish()
                        return
                    end

                    act._dreadful_command_used[ally_id] = true
                    act.granted_actions = act.granted_actions or {}
                    -- `door`: raised here with a closure continuation; a reload
                    -- skips and announces it (flow.lua _is_door_grant, S68 R4).
                    -- `_dreadful_command_used` cannot say this: a later
                    -- Battle Cry grant to the same ally is drain-driven.
                    local ga = { unit_id = ally_id, action = "attack_or_move", door = "dreadful_command" }
                    table.insert(act.granted_actions, ga)
                    glog("Dreadful Command: " .. gunit(ally_id) .. " may attack or move")
                    Phases._prompt_granted_choice(ga, function()
                        -- Declined / auto-skipped: hand the once-per-activation
                        -- grant back rather than burning it on an action that
                        -- never happened. Identity-guarded so a late answer
                        -- cannot un-use an ally in somebody else's activation.
                        if ga.skipped and State.current_activation == act and act._dreadful_command_used then
                            act._dreadful_command_used[ally_id] = nil
                        end
                        -- The granted flow re-pointed the movement-range
                        -- overlay at the ally (phases.lua:3579); put it back on
                        -- the active unit. Guarded because it sits on the path
                        -- to `finish`, the chain-back (G1).
                        local cur = State.current_activation
                        if cur and cur.unit_id and Bridge and Bridge.show_movement_range then
                            guarded_bridge_call(
                                "[Dreadful Command] movement-range overlay restore failed for " .. player_key,
                                function()
                                    Bridge.show_movement_range(cur.unit_id)
                                end
                            )
                        end
                        finish()
                    end)
                end,
            })
            raise_returned = true
        end

        if data.continuations then
            table.insert(data.continuations, run)
        else
            run(function() end)
        end
    end, {
        source_id = "legacy:dreadful_command:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end
Legacies._handlers["Dreadful Command"] = Legacies._register_dreadful_command

-- 13. Warding Insight: "Whenever a spell you play prevents, cancels, or
--     redirects an effect, look at the top card of your deck. Place it on
--     the top or bottom of your deck." Bearer: Ark of Lamentation (which
--     also carries Ark's Vision).
--
--     S24 Stage 8: this was the unfixed twin of Death's Whisper. The peek
--     AND the on_cards_peeked fire happened EAGERLY at handler-fire time,
--     outside any deferred run(done) — the exact staleness bug the Death's
--     Whisper G2 rewrite fixed (see its comment at legacies.lua:997-1003).
--     It matters more here than there: Ark's Vision is on the SAME legacy
--     card and its on_cards_peeked handler can DRAW the peeked card out of
--     the deck, so the prompt displayed a card that was no longer there and
--     the callback's `table.remove(deck, 1)` bottomed a DIFFERENT one.
--     Three layers now stop that:
--       (1) the peek/fire/prompt all live inside run(done), so they happen
--           when the prompt is actually raised;
--       (2) the top card is re-peeked immediately AFTER the fire, because
--           Ark's Vision runs synchronously inside it;
--       (3) `revalidate` re-peeks again at promotion (and again on rescue),
--           rewriting the shown card or dropping the entry if the deck
--           emptied — Death's Whisper's pattern (legacies.lua:1057-1065).
--     The callback then refuses to rotate anything unless the current top
--     card IS the card the player was shown.
--
--     Owner ruling 2026-12-23 (docs/decisions.md): when Ark's Vision DRAWS
--     the card looked at, Warding Insight stops there -- "place it" is the
--     card looked at, now in hand; layer (2) no longer shows the NEXT card.
--     A revealed card that is not drawn (not a spell) is placed as before.
--
--     Also added: the `data.cancelled` gate (a countered prevention spell
--     used to still trigger the peek), and the physical mirror. The mirror
--     is not optional — Death's Whisper's finding 6 ruling (legacies.lua
--     :1114-1131) is that engine/physical consistency outranks honouring the
--     player's choice, so a mirror that no-ops leaves BOTH orders untouched
--     and says so, rather than silently desyncing the deck.
--
--     Known limitation, unchanged: the trigger is effect-id-only
--     (_PREVENTION_EFFECTS[def.effect]), so it fires whenever the spell TYPE
--     is prevention-ish, not when it actually prevented / cancelled /
--     redirected anything. A Neutralizing Ward that finds nothing to counter
--     still triggers.
function Legacies._register_warding_insight(player_key)
    Events.on("on_spell_resolved", function(data)
        if data.player_key ~= player_key or data.cancelled then
            return
        end
        -- Check if spell was a prevention/cancel/redirect type
        local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[data.card_name]
        local is_prevention = def and _PREVENTION_EFFECTS[def.effect]
        if not is_prevention then
            return
        end
        -- S224 fix round (F1): an Expropriate that banished nothing cancelled nothing (its "If you do")
        if def.effect == "expropriate" then
            local tc = type(data.trigger_context) == "table" and data.trigger_context or {}
            if not (type(tc._expropriated) == "table" and tc._expropriated.by == player_key) then
                return
            end
        end

        local had_activation = State.current_activation ~= nil
        local owner_at_raise = State.active_player

        local function run(done)
            local raise_returned = false
            local finish = _one_shot(function()
                done()
                if raise_returned then
                    _resume_owning_flow(had_activation, owner_at_raise)
                end
            end)

            local top = Phases._peek_top(player_key, 1)
            if #top == 0 then
                finish()
                return
            end
            -- Fire peek event for Ark's Vision, now that the prompt is
            -- actually being raised. S135: the reveal is answered first
            -- (Legacies.fire_cards_peeked); the rest runs after it.
            Legacies.fire_cards_peeked(player_key, top, "warding_insight", function(payload)
                -- Owner ruling 2026-12-23: Ark's Vision DREW the card looked at -- "place it" has nothing left to
                -- place; no second look at the next card (Legacies._look_drawn_by_arks_vision).
                if Legacies._look_drawn_by_arks_vision("Warding Insight", player_key, top[1], payload) then
                    finish()
                    return
                end
                -- Ark's Vision may have taken the card we just looked at. Re-read
                -- before showing it.
                local after = Phases._peek_top(player_key, 1)
                if #after == 0 then
                    finish()
                    return
                end
                local shown = after[1]

                State.enqueue_decision({
                    type = "warding_insight",
                    player_key = player_key,
                    rescue_on_clobber = true,
                    context = { card = shown },
                    revalidate = function(entry)
                        local nowtop = Phases._peek_top(player_key, 1)
                        if #nowtop == 0 then
                            -- G1: the drain's silent-drop path does not complete
                            -- for us, so complete here.
                            finish()
                            return false
                        end
                        shown = nowtop[1]
                        entry.context.card = shown
                        return true
                    end,
                    on_refused = function()
                        finish()
                    end,
                    callback = function(choice)
                        if not (choice and choice.place == "bottom") then
                            -- "Keep on top" is a real answer, not a refusal.
                            glog_peek("Warding Insight", player_key, false)
                            finish()
                            return
                        end
                        local pl = State.players[player_key]
                        local deck = pl and pl.deck
                        if not deck or #deck == 0 or deck[1] ~= shown then
                            if printToAll then
                                printToAll(
                                    "[Warding Insight] the top card changed while the prompt was up ("
                                        .. tostring(shown)
                                        .. " is no longer on top) — deck left as it is.",
                                    { 1, 0.8, 0.4 }
                                )
                            end
                            finish()
                            return
                        end
                        -- Physical mirror first, logical reorder GATED on it —
                        -- Death's Whisper finding 6 (legacies.lua:1114-1131).
                        -- Bridge.move_deck_top_to_bottom no-ops (and says why via
                        -- its second return value) on a deck too small to
                        -- physically reorder; rotating the logical deck anyway
                        -- desyncs engine and table permanently.
                        local mirrored = true
                        local no_op_reason = nil
                        if Bridge and Bridge.move_deck_top_to_bottom then
                            local ok_mirror, result, reason = pcall(function()
                                return Bridge.move_deck_top_to_bottom(player_key)
                            end)
                            if not ok_mirror then
                                mirrored = false
                                if printToAll then
                                    printToAll(
                                        "[Warding Insight] physical mirror failed for "
                                            .. player_key
                                            .. ": "
                                            .. tostring(result),
                                        { 1, 0.5, 0.5 }
                                    )
                                end
                            else
                                mirrored = result == true
                                no_op_reason = reason
                            end
                        end
                        glog_peek("Warding Insight", player_key, mirrored)
                        if mirrored then
                            local removed = table.remove(deck, 1)
                            if removed then
                                table.insert(deck, removed)
                            end
                        elseif printToAll then
                            printToAll(
                                "[Warding Insight] "
                                    .. player_key
                                    .. "'s deck could not be physically reordered ("
                                    .. tostring(no_op_reason or "unknown reason")
                                    .. ") -- keeping it on top.",
                                { 1, 0.8, 0.4 }
                            )
                        end
                        finish()
                    end,
                })
                raise_returned = true
            end)
        end

        if data.continuations then
            table.insert(data.continuations, run)
        else
            run(function() end)
        end
    end, {
        source_id = "legacy:warding_insight:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end
Legacies._handlers["Warding Insight"] = Legacies._register_warding_insight

-- =========================================================
-- Batch 3: Chain Legacies + Soul Tethering + Ark's Vision
-- =========================================================

-- Track source IDs currently in a chain to prevent re-triggering
Legacies._chain_sources = {}

-- 14. Ark's Vision: when player looks at top cards, reveal one; if spell draw, else top + 2 echo
--
--     S41 / CA-49 -- THE DRAW NOW MOVES THE REAL CARD, and the mirror is
--     deliberately FIRE-AND-FORGET. This handler has no completion channel at
--     all: it runs SYNCHRONOUSLY inside another handler's `on_cards_peeked`
--     fire (Death's Whisper, Warding Insight, Molech's Augury and Chaotic
--     Impulse all fire bare and then re-peek in the same frame), there is no
--     `run(done)` and no `finish`, and nothing downstream waits on it. So the
--     take is issued and the callback only BEACONS on failure -- the wrapper has
--     already put the card back on TOP, which is exactly where the emitter's
--     re-peek and every later `deck[1]` check expect to find it.
--
--     The `takeObject` itself is issued in-frame, so the emitter's own follow-up
--     take (Chaotic Impulse discarding the NEW top; Molech's Augury the same) is
--     a second by-GUID take from the same box in the same frame. On a two-card
--     deck that is the COLLAPSE shape -- the box empties, the last row becomes a
--     bare Card at the deck home and the wrapper starts dying -- which the take
--     core handles (bridge.lua's three collapse arms, live-measured in
--     .superpowers/sdd/s41-ca47-ca49/e0-measurements.md).
--
--     ⚠️ PRE-EXISTING AND NOT FIXED HERE, but now visible: this reads
--     `data.cards[1]` off the emitter's payload with NO re-peek of its own, and
--     `Phases._remove_from_deck` removes the first copy BY NAME at any index. So
--     if the payload is stale, or the deck holds two copies, the card that
--     leaves the engine's list is not necessarily the one that was on top. The
--     physical take is by name too, so the two sides agree with each other --
--     the mirror makes the pre-existing staleness visible rather than causing
--     it. Fixing it means giving this handler the re-peek discipline Warding
--     Insight and Molech's Augury already carry, which is a behaviour change to
--     the legacy, not a mirror.
--
--     S135 (play-test round 7, U-E1 / U-E2) -- THE REVEAL IS A CHOICE NOW, AND
--     IT HAS A COMPLETION CHANNEL. The card reads "you may reveal one of them":
--     optional, and the player picks which. The handler used to reveal
--     `data.cards[1]` unconditionally and synchronously. It now raises an
--     `arks_vision` decision (Decline, or a pick naming the INDEX of a looked-at
--     card: `{ card_name = "<i>" }`) and, because FAQ p16 puts the reveal BEFORE
--     the triggering effect finishes, every emitter fires through
--     Legacies.fire_cards_peeked (Events.fire_async) and continues only once the
--     answer has been applied. A bare fire (no `continuations`) still runs the
--     offer, with nothing waiting on it.
--
--     The by-name removal hazard the note above records is closed in passing:
--     the answer is an index, the card is taken from THAT position, and only
--     while it still holds the card that was looked at.
--
--     A non-spell is "placed on top of your deck". For a one-card look that is
--     where it already is. An emitter that looked at more than one card
--     (Rewrite Destiny) re-places every looked-at card itself afterwards, and
--     says so with `replaces_window = true`; nothing is moved here. No emitter
--     looks at several cards without re-placing them, so the case is refused
--     (left in place, said in chat) rather than mirrored blind.
--
--     The outcome is written back on the payload as `data.arks_vision =
--     { index, name, drawn }` for the emitter to read.

---Is `name` a spell card ("If it is a spell ...")?
---@param name string|nil
---@return boolean
function Legacies.arks_vision_is_spell(name)
    local card = CARD_DB and name and CARD_DB[name]
    return (card and (card.card_type == "channel" or card.card_type == "swift")) and true or false
end

---The reveal a seat that is not asked makes (an undriven bot seat): the first
---spell among the looked-at cards, else the first card (+2 echo is never worse
---than declining). Returns an index into `cards`, or nil for none.
---@param cards string[]
---@return integer|nil
function Legacies.arks_vision_default_pick(cards)
    for i, name in ipairs(cards or {}) do
        if Legacies.arks_vision_is_spell(name) then
            return i
        end
    end
    if cards and #cards > 0 then
        return 1
    end
    return nil
end

---S135: fire on_cards_peeked the way every "look at the top" emitter must --
---through Events.fire_async, so Ark's Vision's reveal is answered BEFORE the
---emitter goes on (FAQ p16). `after(payload)` runs once the reveal settled; it
---runs inline when no handler queued anything.
---@param player_key string
---@param cards string[] the looked-at cards, top first
---@param source string
---@param after fun(payload: table)
---@param extra table|nil extra payload fields (`replaces_window`)
function Legacies.fire_cards_peeked(player_key, cards, source, after, extra)
    local payload = { player_key = player_key, cards = cards, source = source }
    for k, v in pairs(extra or {}) do
        payload[k] = v
    end
    Events.fire_async("on_cards_peeked", payload, function()
        if after then
            after(payload)
        end
    end)
end

function Legacies._register_arks_vision(player_key)
    Events.on("on_cards_peeked", function(data)
        if data.player_key ~= player_key then
            return
        end
        if type(data.cards) ~= "table" or #data.cards == 0 then
            return
        end
        -- Prevent re-entry (Ark's Vision itself can cause peeks)
        local chain_key = "arks_vision:" .. player_key
        if Legacies._chain_sources[chain_key] then
            return
        end
        -- Check ResolutionStack depth
        if ResolutionStack.depth() >= ResolutionStack.MAX_DEPTH then
            return
        end

        local function run(done)
            Legacies._arks_vision_offer(player_key, data, done)
        end
        if data.continuations then
            table.insert(data.continuations, run)
        else
            run(function() end)
        end
    end, {
        source_id = "legacy:arks_vision:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end
Legacies._handlers["Ark's Vision"] = Legacies._register_arks_vision

---S135: the reveal -- the `arks_vision` decision at `player_key`'s seat, then
---the card's effect, then `done()` exactly once (every path: decline, a pick,
---a refused / clobbered prompt, a stale window). Answer shapes: "decline" (or
---anything naming no looked-at card) | `{ card_name = "<i>" }`, the 1-based
---index into `data.cards`. An undriven bot seat is not asked: it takes
---Legacies.arks_vision_default_pick.
---MUST NOT THROW past `done`: it runs as an on_cards_peeked continuation.
---@param player_key string
---@param data table the on_cards_peeked payload
---@param done fun()
function Legacies._arks_vision_offer(player_key, data, done)
    local chain_key = "arks_vision:" .. player_key
    if Legacies._chain_sources[chain_key] then
        done()
        return
    end
    Legacies._chain_sources[chain_key] = true
    local finish = _one_shot(function()
        Legacies._chain_sources[chain_key] = nil
        done()
    end)
    local cards = {}
    for i, n in ipairs(data.cards or {}) do
        cards[i] = n
    end

    ---@param index integer|nil
    local function apply(index)
        local name = index and cards[index] or nil
        local p = State.players and State.players[player_key]
        if not name or not p then
            finish()
            return
        end
        local deck = p.deck or {}
        if deck[index] ~= name then
            if printToAll then
                printToAll(
                    "[Ark's Vision] "
                        .. tostring(name)
                        .. " is no longer where it was looked at -- nothing is revealed.",
                    { 1, 0.8, 0.4 }
                )
            end
            finish()
            return
        end
        if printToAll then
            printToAll("[Ark's Vision] reveals " .. tostring(name) .. ".", { 0.8, 0.8, 1 })
        end
        if Legacies.arks_vision_is_spell(name) then
            glog("Ark's Vision: " .. gseat(player_key) .. " reveals " .. tostring(name) .. " (a spell) and draws it")
            -- "If it is a spell, draw that card." Taken from ITS position.
            table.remove(deck, index)
            table.insert(p.hand, name)
            data.arks_vision = { index = index, name = name, drawn = true }
            -- S41 / CA-49 chained (Molech's Augury's shape): the emitter goes
            -- on only once the take has reported.
            _mirror_deck_takes(player_key, { { name = name, dest = "hand" } }, function(results)
                local res = results and results[1]
                if not (res and res.ok) then
                    -- The wrapper has already repaired the engine (card out of
                    -- hand, back on TOP) and beaconed the divergence.
                    data.arks_vision.drawn = false
                    -- S135 fix round: TOP is right only for the first card. A
                    -- failed take leaves the physical card where it was, so a
                    -- card taken from deeper goes back to ITS position -- the
                    -- two decks keep the same order.
                    local d = p.deck
                    if index > 1 and d and d[1] == name and #d >= index then
                        table.remove(d, 1)
                        table.insert(d, index, name)
                    end
                    if printToAll then
                        printToAll(
                            "[Ark's Vision] "
                                .. tostring(name)
                                .. " could not be pulled out of the deck -- it stays on top and is not drawn.",
                            { 1, 0.8, 0.4 }
                        )
                    end
                end
                finish()
            end)
            return
        end
        -- "Otherwise, place it on top of your deck and gain 2 echo."
        if index > 1 and not data.replaces_window and printToAll then
            printToAll(
                "[Ark's Vision] "
                    .. tostring(name)
                    .. " is left where it is (this effect does not re-place the cards it looked at).",
                { 1, 0.8, 0.4 }
            )
        end
        p.echo = (p.echo or 0) + 2
        glog(
            "Ark's Vision: "
                .. gseat(player_key)
                .. " reveals "
                .. tostring(name)
                .. ", leaves it on top and gains 2 Echo"
        )
        data.arks_vision = { index = index, name = name, drawn = false }
        finish()
    end

    if #cards == 0 then
        finish()
        return
    end
    if State.bot_undriven and State.bot_undriven(player_key) then
        apply(Legacies.arks_vision_default_pick(cards))
        return
    end
    local entries = {}
    for i, n in ipairs(cards) do
        local what = Legacies.arks_vision_is_spell(n) and "a spell: draw it" or "not a spell: on top, +2 echo"
        entries[i] = { label = n .. " -- " .. what, name = tostring(i) }
    end
    State.enqueue_decision({
        type = "arks_vision",
        player_key = player_key,
        -- A bare emitter (Runefold's on_spell_played_from_discard) can be
        -- followed by a tail that raises over this prompt: bounce it back onto
        -- the queue head rather than losing the offer.
        rescue_on_clobber = true,
        context = { card_name = "Ark's Vision", source = data.source, cards = cards, entries = entries },
        on_refused = function()
            finish()
        end,
        callback = function(choice)
            local idx = nil
            if type(choice) == "table" then
                idx = tonumber(choice.card_name)
            end
            if idx and cards[idx] then
                apply(idx)
            else
                finish()
            end
        end,
    })
end

-- 15. Runefold Acquisition: may play basic/elite spells from discard for +1 echo; banish after
function Legacies._register_runefold_acquisition(player_key)
    Events.on("on_activation_start", function(data)
        local unit = State.units[data.unit_id]
        if not unit or unit.owner ~= player_key then
            return
        end
        -- Mark that Runefold Acquisition is available this activation
        if State.current_activation then
            State.current_activation._runefold_available = true
        end
    end, {
        source_id = "legacy:runefold_acquisition_start:" .. player_key,
        owner = player_key,
        priority = 3,
    })

    -- Hook into spell play decision: after each action, offer discard spells
    -- We use on_spell_resolved to offer the next discard spell play
    -- The actual mechanism: player can choose to play from discard during their activation
    -- Implemented as a decision prompt during activation
    Events.on("on_activation_end", function()
        -- Clean up
        if State.current_activation then
            State.current_activation._runefold_available = nil
        end
    end, {
        source_id = "legacy:runefold_acquisition_end:" .. player_key,
        owner = player_key,
        priority = 2,
    })
end
Legacies._handlers["Runefold Acquisition"] = Legacies._register_runefold_acquisition

---Would `player_key` actually be allowed to free-cast `card_name` right now?
---Answers for a card that is NOT yet in hand -- i.e. before committing to the
---"point of no return" that pulls it out of the deck.
---
---Uses the REAL gate rather than a copy of it. Spells.can_play_spell
---(spells.lua:605-686) is a pure read: it mutates nothing, fires nothing, and
---raises nothing, so staging the card in hand and setting the free-cast flags
---exactly the way the caller is about to -- then putting both back -- is
---invisible to everything else, and cannot drift the day that function grows
---another gate. The staged copy is removed from the END of the hand so a real
---copy the player is already holding is never the one taken back out.
---
---`channel_played` is cleared for the probe for the same reason the cast itself
---clears it: an effect-granted channel does not consume the activation's own
---channel slot (game_rules.md:317, "Extra Channels ... do NOT count toward the
---one-per-activation limit").
---
---S28 Stage E: `keep_channel` opts OUT of that clear, and Runefold Acquisition
---is the caller that needs it. Runefold is not an extra channel — it widens
---WHERE a normal cast may come from ("whenever you could normally play that
---spell"), so a Runefold channel spends the activation's one channel like any
---other. Hoisted above Legacies.get_runefold_spells in the same change so both
---the Runefold gate and Chaotic Impulse can share the one probe; nothing else
---about it moved.
---@param player_key string
---@param card_name string
---@param keep_channel? boolean Leave `channel_played` alone during the probe
---  (default false: cleared, the effect-granted-channel case)
---@return boolean castable
---@return string|nil reason Why not, when castable is false
local function _can_free_cast(player_key, card_name, keep_channel)
    local pl = State.players and State.players[player_key]
    local act = State.current_activation
    if not pl or not pl.hand or not act then
        return false, "no active activation"
    end
    -- Resolved OUTSIDE the pcall below, so guard it the way every other
    -- Spells reference in this file does.
    if not (Spells and Spells.can_play_spell) then
        return false, "spell rules unavailable"
    end
    local saved_free = act._free_next_spell
    local saved_channel = act.channel_played
    act._free_next_spell = player_key
    if not keep_channel then
        act.channel_played = false
    end
    table.insert(pl.hand, card_name)
    local ok, res = pcall(Spells.can_play_spell, player_key, card_name)
    for i = #pl.hand, 1, -1 do
        if pl.hand[i] == card_name then
            table.remove(pl.hand, i)
            break
        end
    end
    act._free_next_spell = saved_free
    act.channel_played = saved_channel
    if not ok then
        return false, "validation failed"
    end
    if res and res.valid then
        return true, nil
    end
    return false, (res and res.reason) or "unknown"
end

---S125: would Chaotic Impulse's revealed `card_name` be castable by
---`player_key` right now, AT ITS PRICE? The `_can_free_cast` staging with two
---differences the July 2026 FAQ (EFFIGY OF CHAOS) dictates:
---  * NO free flag -- "Q: If a spell is revealed through Chaotic Impulse, do I
---    still need to spend echo to play it? A: Yes." -- so the echo gate runs;
---  * a CHANNEL carries the extra-channel grant (Spells.extra_channel_holds,
---    RB p14 "Extra Channels") -- "Q: Can I play channel spells through Chaotic
---    Impulse even during my opponents' activation? A: Yes." and "Q: If I have
---    already played a channel spell this activation, can I still play other
---    channel spells through Chaotic Impulse? A: Yes."
---@param player_key string
---@param card_name string
---@return boolean castable
---@return string|nil reason
local function _can_impulse_cast(player_key, card_name)
    local pl = State.players and State.players[player_key]
    local act = State.current_activation
    if not pl or not pl.hand or not act then
        return false, "no active activation"
    end
    if not (Spells and Spells.can_play_spell) then
        return false, "spell rules unavailable"
    end
    local card = CARD_DB and CARD_DB[card_name]
    local saved_grant = act._extra_channel_for
    if card and card.card_type == "channel" then
        act._extra_channel_for = player_key
    end
    table.insert(pl.hand, card_name)
    local ok, res = pcall(Spells.can_play_spell, player_key, card_name)
    for i = #pl.hand, 1, -1 do
        if pl.hand[i] == card_name then
            table.remove(pl.hand, i)
            break
        end
    end
    act._extra_channel_for = saved_grant
    if not ok then
        return false, "validation failed"
    end
    if res and res.valid then
        return true, nil
    end
    return false, (res and res.reason) or "unknown"
end

---What `player_key` pays to play `card_name` from their own discard pile:
---the spell's NORMAL cost plus Runefold Acquisition's printed 1-echo
---surcharge. Routed through Spells.get_echo_cost rather than the raw
---`card.echo_cost` so every normal discount the player is entitled to (Arcane
---terrain, Spell Focus) still applies underneath the surcharge — "whenever you
---could normally play that spell" prices it normally, then adds one.
---
---MUST NOT be called while the free-cast flag is up: get_echo_cost returns 0
---for the player the flag names, and this would then quote a 1-echo Runefold.
---@param player_key string
---@param card_name string
---@return integer cost
---The spell's NORMAL price, before Runefold's surcharge (the get_echo_cost read).
---@param player_key string
---@param card_name string
---@return integer
local function _runefold_base_cost(player_key, card_name)
    local base = nil
    if Spells and Spells.get_echo_cost then
        local ok, c = pcall(Spells.get_echo_cost, player_key, card_name)
        if ok and type(c) == "number" then
            base = c
        end
    end
    if type(base) ~= "number" then
        local card = CARD_DB and CARD_DB[card_name]
        base = (card and card.echo_cost) or 0
    end
    return base
end

local function _runefold_cost(player_key, card_name)
    return _runefold_base_cost(player_key, card_name) + 1
end

---S77 F1 (cover-lens MAJOR 2): the LOWEST Runefold price -- every Catalyst on
---offer taken. Ruling: Catalyst's -2 comes off the spell's own price (floored
---at 0), THEN Runefold's +1 is added. The affordability gates read this; the
---cast still quotes `_runefold_cost` until the seat answers the offer.
---@param player_key string
---@param card_name string
---@return integer
local function _runefold_min_cost(player_key, card_name)
    local base = _runefold_base_cost(player_key, card_name)
    if Spells and Spells.catalyst_min_cost then
        -- S204: Syphon / Harvest too; the card is in the discard pile, so no
        -- hand copy is set aside for it.
        -- S204 fix round (F3): this door never asks a bot seat (`bot_ask` false).
        base = Spells.catalyst_min_cost(player_key, base, card_name, { not_in_hand = true, bot_ask = false })
    end
    return base + 1
end

---Which cards in `player_key`'s own discard pile Runefold Acquisition REACHES:
---spells of basic or elite rank they could afford at cost + 1. This is the
---printed restriction only — it does not ask whether the cast itself would be
---legal right now (that is Legacies.can_play_runefold, which runs the real
---gate). Kept separate because this is the cheap, side-effect-free list.
---
---S28 Stage E fix: the rank test used to be
---`rank == "basic" or rank == "elite" or not rank`, and the `not rank` arm
---admitted RANK-LESS spells — `Unmake` (5 echo, "Deal 10 damage to a unit")
---carries no rank in CARD_DB, and the card's text excludes it. Absent data is
---not permission.
---@param player_key string
---@return string[] playable spell names from discard
function Legacies.get_runefold_spells(player_key)
    if not State.current_activation or not State.current_activation._runefold_available then
        return {}
    end
    -- S208: Speak no Evil -- no spell is played this activation (the cast
    -- itself refuses through _can_free_cast -> Spells.can_play_spell).
    if Spells and Spells.spell_ban and Spells.spell_ban() then
        return {}
    end
    local player = State.players and State.players[player_key]
    if not player or not player.discard then
        return {}
    end
    local result = {}
    for _, card_name in ipairs(player.discard) do
        local card = CARD_DB and CARD_DB[card_name]
        if card and (card.card_type == "channel" or card.card_type == "swift") then
            if card.rank == "basic" or card.rank == "elite" then
                -- 🔴 S32: REACTION-ONLY SWIFTS ARE OUT, the same exclusion Spell
                -- Recall has carried since S28 A2 (phases.lua) and the carry-over
                -- S31 left open here. Runefold replays a spell from your own
                -- discard on your OWN turn, so a reaction has nothing to react
                -- to: Curse of Lethargy and Dreadheart's Presence would write
                -- their debuff onto the CASTER's own activation, and the wards
                -- would register a prevention for damage that is not coming.
                --
                -- Harmless while no reaction-only swift carried a target shape;
                -- the moment one does, this list is the door that makes it lie.
                -- This is the SEAT's half -- `Spells.can_play_spell` refuses the
                -- cast itself (S32 Stage D), and `Legacies.can_play_runefold`
                -- inherits that refusal through `_can_free_cast`. Both halves
                -- are wanted: without this one the picker still paints a button
                -- that then refuses itself.
                --
                -- ⚠️ AN EARLIER VERSION OF THIS COMMENT SAID THE TWO HALVES WERE
                -- DELIBERATELY DIFFERENT TESTS and could never disagree, "because
                -- no reaction window is open at that moment". The S32 adjudicator
                -- measured that false — the ACTIVE player can be the responder of
                -- a `damage_about_to_be_dealt` window (retaliation onto their own
                -- unit, a Death Throes splash) while `_runefold_available` is set,
                -- and the picker then offered nothing while `can_play_runefold`
                -- returned true and the cast went through. Both halves are the
                -- SAME blanket exclusion now; `can_play_runefold` carries its
                -- twin.
                local reaction_only = SpellsSwift
                    and SpellsSwift.is_reaction_only
                    and SpellsSwift.is_reaction_only(card_name)
                if not reaction_only and (player.echo or 0) >= _runefold_min_cost(player_key, card_name) then
                    table.insert(result, card_name)
                end
            end
        end
    end
    return result
end

---Would this exact Runefold cast be allowed RIGHT NOW? Runs Runefold's own
---restrictions (own discard, basic/elite spell, echo for cost + 1) and then the
---REAL cast gate via _can_free_cast, which stages the card in hand and asks
---Spells.can_play_spell — so a second channel this activation, the wrong
---player's activation, or a phase that has moved on all refuse HERE, before
---anything is spent or moved.
---
---`keep_channel` is true: Runefold is not an extra channel. It widens where a
---normal cast may come from, so a Runefold channel consumes the activation's
---one channel exactly like a channel cast from hand.
---@param player_key string
---@param card_name string
---@return boolean valid
---@return string|nil reason
---@return integer|nil cost Total echo the cast will charge, when valid
function Legacies.can_play_runefold(player_key, card_name)
    local act = State.current_activation
    if not act or not act._runefold_available then
        return false, "Runefold Acquisition not available"
    end
    local player = State.players and State.players[player_key]
    if not player or not player.discard then
        return false, "invalid player"
    end
    local in_discard = false
    for _, c in ipairs(player.discard) do
        if c == card_name then
            in_discard = true
            break
        end
    end
    if not in_discard then
        return false, "card not in discard"
    end
    local card = CARD_DB and CARD_DB[card_name]
    if not card then
        return false, "card not found in database"
    end
    if card.card_type ~= "channel" and card.card_type ~= "swift" then
        return false, "card is not a spell"
    end
    if card.rank ~= "basic" and card.rank ~= "elite" then
        return false, "only basic or elite spells"
    end
    -- 🔴 THE RULE HALF OF THE REACTION-ONLY EXCLUSION, and it is a BLANKET one —
    -- deliberately the same shape as `Legacies.get_runefold_spells`'s picker half
    -- and as `_skill_resolvers["spell_recall"]`, not the window-aware test
    -- `Spells.can_play_spell` runs.
    --
    -- ⚠️ AN EARLIER COMMENT IN THIS FILE CLAIMED THE TWO COULD NEVER DISAGREE
    -- ("no reaction window is open at that moment"). The S32 adjudicator measured
    -- otherwise: with a `damage_about_to_be_dealt` window open at the ACTIVE
    -- player — their own unit taking retaliation, a Death Throes splash — and
    -- `_runefold_available` set, the picker offered nothing while THIS function
    -- returned true and the cast went through, spending echo and banishing the
    -- card. The picker and the rule were reading different rules.
    --
    -- Blanket rather than window-aware because Runefold replays a spell from your
    -- own DISCARD on your own turn: a reaction has nothing to react to there,
    -- whatever else happens to be open elsewhere on the board. Placed ABOVE the
    -- cost check and `_can_free_cast` so nothing is priced, staged or moved.
    if SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(card_name) then
        return false, "cannot replay a reaction-only spell from your discard"
    end
    local cost = _runefold_cost(player_key, card_name)
    -- S77 F1: a price the seat's Catalyst bearers can bring within reach counts.
    if (player.echo or 0) < _runefold_min_cost(player_key, card_name) then
        return false, "not enough echo"
    end
    -- S155: probed as a DISCARD cast (Spells.can_play_spell's Dual Spell
    -- branch reads the marker): it is never Dual Spell's "second one from
    -- your hand" (July 2026 FAQ, RUNEFOLD GAUNTLET).
    local saved_marker = act._cast_from_discard
    act._cast_from_discard = player_key
    local ok, reason = _can_free_cast(player_key, card_name, true)
    act._cast_from_discard = saved_marker
    if not ok then
        return false, reason
    end
    return true, nil, cost
end

---Runefold Acquisition's HUD button, in the shape the engineLegacies panel
---renders (ActiveRelics.get_available is the sibling this mirrors). Empty
---unless `unit_id` is the activating unit AND at least one card in its owner's
---discard would actually be castable this instant — a button that opens an
---empty picker is a dead click.
---@param unit_id string
---@return table[] Array of {button_id, label, legacy_name, kind}
function Legacies.get_available_actions(unit_id)
    local result = {}
    local act = State.current_activation
    if not act or act.unit_id ~= unit_id then
        return result
    end
    local unit = State.units and State.units[unit_id]
    if not unit then
        return result
    end
    if act._runefold_available then
        local playable = 0
        for _, card_name in ipairs(Legacies.get_runefold_spells(unit.owner)) do
            if Legacies.can_play_runefold(unit.owner, card_name) then
                playable = playable + 1
            end
        end
        if playable > 0 then
            table.insert(result, {
                button_id = "runefold",
                label = "Runefold (" .. playable .. ")",
                legacy_name = "Runefold Acquisition",
                kind = "runefold",
            })
        end
    end
    return result
end

---Play a spell from `player_key`'s own discard pile via Runefold Acquisition:
---pay its normal cost + 1, cast it, then banish it.
---
---S28 Stage E rewrote this. Five defects, all of them reachable the moment the
---UI existed:
---
---  1. POINT OF NO RETURN IN THE WRONG PLACE. Echo was deducted and the card
---     promoted discard -> hand BEFORE any legality check — the real gate is
---     inside Spells.play_spell. A refusal therefore charged the player AND
---     permanently moved a card out of their discard into their hand. Now
---     Legacies.can_play_runefold (the real gate, run against a staged copy)
---     decides first, and the refusal path touches nothing at all.
---  2. NO CALLBACK. Spells.play_spell was called with none, so the
---     counter-spell window could not suspend — it silently killed the
---     opponent's counter. The tail now rides the completion callback, which
---     is also what makes the banish correct: a cast that suspends on a
---     Spell Immunity prompt is not in the discard yet when play_spell returns.
---  3. UNSCOPED FREE-CAST FLAG. `_free_next_spell = true` prices the
---     OPPONENT's counter-swift at 0 echo once the window is live (see
---     Spells.get_echo_cost). Scoped to the caster, and RESTORED rather than
---     blanket-cleared so a nested free cast cannot eat an outer grant.
---  4. NO PHYSICAL MIRROR. Only the logical list moved, so engine and table
---     disagreed about the card forever. The existing primitive is
---     Bridge.move_card_from_discard_to_banish; the logical insert happens
---     first because that call derives the stack height from #banish.
---  5. RANK-LESS SPELLS ADMITTED. See Legacies.get_runefold_spells.
---
---And it saved/restored `channel_played`, which would have let a Runefold
---channel land on top of a channel already cast this activation. That restore
---is gone: one channel per activation, from either source.
---
---UNDO. Since S50 (ruling R-S50-1) Spells.play_spell no longer pushes an undo
---snapshot -- only a move is undoable. The clear_undo once the cast commits
---drops a prior MOVE's undo point: the surcharge paid and the card staged in
---hand are outside the move's footprint, and rewinding them would restore
---the corrupt intermediate state defect 1 produced.
---@param player_key string
---@param card_name string
---@param targets table|nil Target unit ids for the nested cast
---@param on_complete? fun(result: table) Runs exactly once, on every path
---@return table|nil {valid=bool, reason=string|nil, cancelled=bool|nil}, or nil
---  if the cast suspended. `cancelled` is present on every committed cast and
---  is true when a counter-swift stopped it — in which case nothing was
---  banished (see the tail below).
function Legacies.play_runefold_spell(player_key, card_name, targets, on_complete)
    local ok, reason, cost = Legacies.can_play_runefold(player_key, card_name)
    if not ok then
        local refusal = { valid = false, reason = reason }
        if on_complete then
            on_complete(refusal)
        end
        return refusal
    end

    -- S77 F1 (cover-lens MAJOR 2): this door charges OUTSIDE Spells.pay_cast_cost
    -- (the nested cast is free), so it offers Catalyst itself -- on the spell's
    -- own price, before the +1 (ruling). Echo only: no Soul Sacrifice route
    -- here. Only a caller that can wait (on_complete) is asked; a No that
    -- leaves the price unpayable cancels the cast before anything moved.
    local sync_result = nil
    Spells.offer_catalyst(player_key, card_name, cost - 1, on_complete ~= nil, 0, function(ok_c, why, price, commit)
        if not ok_c then
            if printToAll then
                printToAll(tostring(card_name) .. ": cast cancelled", { r = 0.8, g = 0.8, b = 0.8 })
            end
            sync_result = { valid = false, reason = why or "cancelled" }
            if on_complete then
                on_complete(sync_result)
            end
            return
        end
        sync_result =
            Legacies._runefold_commit(player_key, card_name, targets, on_complete, (price or (cost - 1)) + 1, commit)
    end, {
        no_soul_sacrifice = true,
        not_in_hand = true,
        -- S204 fix round (F1): the hand cards the spell's own answers take.
        reserved = Spells.hand_reserved(player_key, card_name, targets),
    })
    return sync_result
end

---The committed Runefold cast at its final price `cost` (the surcharge
---included); `catalyst_commit` exhausts the Catalyst bearers the seat accepted
---and makes the accepted discards when the nested cast is paid (S204 fix round:
---Spells.commit_at_payment; never on a refusal). Split out of
---Legacies.play_runefold_spell by S77 F1 so the Catalyst offer can suspend
---before it; the body is unchanged.
---@param player_key string
---@param card_name string
---@param targets table|nil
---@param on_complete fun(result: table)|nil
---@param cost integer
---@param catalyst_commit fun()
---@return table|nil
function Legacies._runefold_commit(player_key, card_name, targets, on_complete, cost, catalyst_commit)
    local player = State.players[player_key]
    local act = State.current_activation
    local discard = player.discard

    -- Point of no return. Everything below is undone by `_restore` if the cast
    -- is somehow still refused (a handler firing between the probe and the cast
    -- can move the phase, end the activation, or spend the echo).
    local found_idx = nil
    for i, c in ipairs(discard) do
        if c == card_name then
            found_idx = i
            break
        end
    end
    if not found_idx then
        -- can_play_runefold just found it in this very table, so this is
        -- unreachable — but `table.remove(list, nil)` removes the LAST element,
        -- which would silently destroy an unrelated card, so it is worth a line.
        local refusal = { valid = false, reason = "card not in discard" }
        if on_complete then
            on_complete(refusal)
        end
        return refusal
    end
    table.remove(discard, found_idx)
    table.insert(player.hand, card_name)
    local paid = true
    if Actions and Actions.deduct_echo then
        paid = Actions.deduct_echo(player_key, cost) and true or false
    else
        player.echo = (player.echo or 0) - cost
    end
    if not paid then
        -- The echo check in can_play_runefold passed a moment ago and nothing
        -- between then and here can spend echo, so this is belt to that brace:
        -- an unpaid cast must not proceed, and the card goes straight back.
        for i = #player.hand, 1, -1 do
            if player.hand[i] == card_name then
                table.remove(player.hand, i)
                break
            end
        end
        table.insert(discard, found_idx, card_name)
        local refusal = { valid = false, reason = "insufficient echo" }
        if on_complete then
            on_complete(refusal)
        end
        return refusal
    end

    -- The nested cast is free: this function already charged normal cost + 1.
    -- Scoped to the caster — the callback below makes the counter window LIVE.
    local saved_free = act._free_next_spell
    act._free_next_spell = player_key
    -- S73 F2 (revB-rules MAJOR-2): the grant this door hands back and the
    -- banish-after-resolving, as plain data for a reload inside the nested
    -- cast (Spells.open_nested_cast) -- the banish was a closure F1 recorded as
    -- lost.
    local nested_rec = Spells.open_nested_cast(
        act,
        player_key,
        { _free_next_spell = saved_free },
        { card_name = card_name, banish = true },
        { "_free_next_spell" }
    )

    ---Put the position back after a cast that never committed: the card
    ---returns to its discard slot and the surcharge is refunded.
    ---
    ---CONDITIONAL ON THE HAND (S28 Stage E fix round). Every ordinary refusal
    ---reaches here with the card exactly where this function put it — in the
    ---hand — because Spells.play_spell only ever reports `valid = false` from
    ---its own gate or a failed echo deduction, both of which precede the
    ---hand → discard move. But the ERROR path added below can arrive with the
    ---cast's tail already run (an `on_card_discarded` handler that throws), and
    ---an unconditional `table.insert(discard, ...)` there DUPLICATES the card.
    ---So the discard insert and the refund both hang off actually having taken
    ---the card back out of the hand. On every pre-existing path that is true,
    ---so nothing about them changes.
    local function _restore()
        local from_hand = false
        for i = #player.hand, 1, -1 do
            if player.hand[i] == card_name then
                table.remove(player.hand, i)
                from_hand = true
                break
            end
        end
        if not from_hand then
            return
        end
        -- Clamped: the pile can have SHRUNK since the index was taken (an
        -- `on_echo_spent` handler is free to shuffle the discard back into the
        -- deck), and table.insert past #list + 1 throws "position out of
        -- bounds" — which would turn a clean refusal into a hard error on the
        -- one path whose whole job is to lose nothing.
        local at = found_idx
        if at > #discard + 1 then
            at = #discard + 1
        end
        table.insert(discard, at, card_name)
        player.echo = (player.echo or 0) + cost
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
    end

    ---Move the cast card from the caster's discard to their banish, logically
    ---and physically. Only ever called for a cast that RESOLVED.
    ---
    ---🔴 THE DISCARD IS THE ONLY PLACE IT LOOKS (S28 Stage E fix round). This
    ---used to sweep the discard AND THEN sweep the hand backwards, and that
    ---second sweep DESTROYED A CARD. Spells.play_spell's own tail has already
    ---put the played card on the discard by the time this runs (S138: it was
    ---held out of the hand while it resolved, Spells.hold_cast_card), so the hand
    ---sweep could only ever find a DIFFERENT copy — and basic spells allow 3
    ---(docs/reference/game_rules.md). Measured: hand = {Writhing Pain},
    ---discard = {Writhing Pain} → after a committed Runefold, hand = 0,
    ---discard = 0, banish = 1. Two cards in, one out.
    ---
    ---The banish insert and the Bridge mirror hang off actually having removed
    ---the card, so the mirror failure mode (an `on_card_discarded` handler that
    ---spirits the card somewhere else, leaving this to MANUFACTURE a banish
    ---entry for a card still sitting in a pile) is closed by the same guard.
    ---@return boolean banished
    local function _banish()
        local removed = false
        for i, c in ipairs(discard) do
            if c == card_name then
                table.remove(discard, i)
                removed = true
                break
            end
        end
        if not removed then
            return false
        end
        -- S213: the one banish writer, which reports to the banish seam.
        State.banish_cards(player_key, player_key, card_name, { from = "discard", source = "Runefold Acquisition" })
        -- After the logical insert: the Bridge derives the banish stack height
        -- from #banish (see Bridge.move_card_from_discard_to_banish).
        if Bridge and Bridge.move_card_from_discard_to_banish then
            pcall(Bridge.move_card_from_discard_to_banish, player_key, card_name)
        end
        return true
    end

    -- One-shot (G7): this tail is reachable from inside a decision drain's
    -- pcall whenever a counter or a Spell Immunity prompt resolves inline, and
    -- a throw downstream re-advances the drain.
    local tail_ran = false
    local sync_result = nil

    ---Give back whatever free-cast grant was in force before this cast, and
    ---only if the same activation is still the current one.
    local function _hand_back_free_flag()
        Spells.close_cast_tail(nested_rec)
        if State.current_activation == act then
            act._free_next_spell = saved_free
            -- S155: a refused cast never reached the payment that spends it.
            if act._cast_from_discard == player_key then
                act._cast_from_discard = nil
            end
        end
    end

    -- PCALL'D (S28 Stage E fix round). events.lua dispatches handlers BARE
    -- (Events.fire, `entry.fn(...)`), so an `on_spell_played` or
    -- `on_card_discarded` handler that throws unwinds straight past this tail
    -- and strands the cast: the surcharge stays spent, the card stays wherever
    -- the throw caught it, and `_free_next_spell` stays up — which prices the
    -- OPPONENT's next spell at 0 for the rest of the activation. Worse, the
    -- error is then swallowed by State.resolve_decision's own pcall, so the
    -- player is never told. The catch below runs the same restore an ordinary
    -- refusal runs and reports a refusal.
    -- S73 F3: the cast's tail now opens at payment, so a throw out of its
    -- resolution strands that record; the catch below drops it.
    local tails_before = #Spells._open_tails
    -- S155: this cast is played from the DISCARD although it is staged in the
    -- hand: the channel door (Spells._cast_after_payment) spends the marker and
    -- counts the channel against the limit but not as Dual Spell's "from your
    -- hand". A channel only -- a swift's door never reads or spends it.
    local rf_card = CARD_DB and CARD_DB[card_name]
    if rf_card and rf_card.card_type == "channel" then
        act._cast_from_discard = player_key
    end
    -- S194: a card in the discard pile is public
    glog("Runefold Acquisition: " .. gseat(player_key) .. " plays " .. tostring(card_name) .. " from the discard pile")
    -- S204 fix round (F2): the accepted reducers (Catalyst's exhaust, Syphon /
    -- Harvest's discards) are made when the nested cast is PAID -- before it
    -- resolves, never on a refusal (every path below disarms).
    local disarm = Spells.commit_at_payment(player_key, card_name, catalyst_commit)
    -- S292 (ring F23): what this door charged, so a cancel line says the echo
    -- WAS spent (the nested cast itself is priced 0). Taken at its payment.
    if Spells.mark_runefold_paid then
        Spells.mark_runefold_paid(player_key, card_name, cost)
    end
    local ok_cast, cast_err = pcall(Spells.play_spell, player_key, card_name, targets or {}, function(result)
        if tail_ran then
            return
        end
        tail_ran = true
        Spells._runefold_paid = nil
        local unspent = disarm()
        _hand_back_free_flag()

        if result and result.valid == false then
            _restore()
            sync_result = result
            if on_complete then
                on_complete(result)
            end
            return
        end

        -- "…After resolving its effects, banish that spell."
        -- A COUNTERED spell resolves none of its effects, so it is NOT
        -- banished: it comes to rest in the discard (play_spell's tail put it
        -- there) with the echo still spent, because the spell WAS played and
        -- WAS countered. Ruled by the session owner, S28 Stage E fix round;
        -- the previous comment here claimed the two cases "cannot be
        -- distinguished anyway", which stopped being true the moment
        -- Spells.play_spell started reporting `cancelled` on its result.
        -- S77 F1: the surcharge is paid and the cast committed (countered or
        -- not) -- the accepted Catalyst bearers were exhausted (and S204's
        -- discards made) at its payment (Spells.commit_at_payment). A commit
        -- the payment did not run is said.
        if unspent and catalyst_commit and printToAll then
            printToAll(
                "[Runefold Acquisition] "
                    .. tostring(card_name)
                    .. ": the accepted cost reducers were not applied at payment",
                { r = 1, g = 0.3, b = 0.3 }
            )
        end
        local cancelled = (result and result.cancelled) and true or false
        if not cancelled then
            if _banish() then
                glog("Runefold Acquisition: " .. tostring(card_name) .. " is banished")
            end
            -- Molech's Augury reads "After you RESOLVE a spell played from
            -- your discard pile", so it rides the same ruling.
            Events.fire("on_spell_played_from_discard", {
                player_key = player_key,
                card_name = card_name,
            })
        end
        -- See the UNDO note above: the cast happened, so a prior move's undo
        -- point is dropped. True of a countered cast too — the surcharge was
        -- paid either way.
        if State.clear_undo then
            State.clear_undo()
        end
        sync_result = { valid = true, cancelled = cancelled }
        if on_complete then
            on_complete(sync_result)
        end
    end)

    if not ok_cast then
        printToAll("[Engine] Runefold cast failed: " .. tostring(cast_err), "Orange")
        Spells._runefold_paid = nil
        if not tail_ran then
            tail_ran = true
            disarm()
            -- The stranded cast's terminal will never run: its tail record
            -- must not settle a card on a later reload (S73 F3).
            Spells.drop_cast_tails_after(tails_before)
            _hand_back_free_flag()
            _restore()
            sync_result = { valid = false, reason = "spell cast failed" }
            if on_complete then
                on_complete(sync_result)
            end
        end
        -- A throw AFTER the tail already ran (e.g. an on_spell_played_from_discard
        -- handler) leaves the cast correctly committed, so it is reported and
        -- swallowed rather than re-raised: re-raising here would unwind a caller
        -- that has already had its on_complete run.
    end
    -- nil when the cast suspended on a live counter-spell / Spell Immunity
    -- window, matching Spells.play_spell's own convention.
    return sync_result
end

-- 16. Molech's Augury: "After you resolve a spell played from your discard
--     pile, reveal the top card of your deck. If it is a spell, draw that
--     card. Otherwise, you may place it on top of the deck or discard it."
--     Bearer: Runefold Gauntlet (which also carries Runefold Acquisition).
--
--     REACHABLE since S24 Stage 9 (this block used to be a NAMED BLOCKER --
--     DEAD TRIGGER notice; the beacon that went with it is gone too).
--     `on_spell_played_from_discard` had exactly ONE emitter,
--     Legacies.play_runefold_spell, and that function had ZERO callers --
--     Runefold Acquisition, the sibling skill that would call it, was not
--     wired to a seat -- so nothing in a real game reached the fire.
--     Spell Recall (Ring of Time, 2 AP, skills.lua `_skill_resolvers
--     ["spell_recall"]`) IS reachable from a seat and IS a spell played from
--     a discard pile, so its banish tail fires the event too, gated on the
--     pile being the caster's OWN ("your discard pile" here vs "any discard
--     pile" on Spell Recall).
--
--     S28 Stage E BUILT Runefold Acquisition, so this legacy now has its
--     original trigger back as well. It is a passive (ap_cost = 0) that widens
--     the normal spell pick -- "you may play basic or elite spells from your
--     discard pile by spending 1 extra echo, whenever you could normally play
--     that spell" -- and is driven from the seat by the engineLegacies HUD
--     panel: Legacies.get_available_actions paints the button,
--     Phases._prompt_runefold_pick raises the paginating card picker, and
--     Legacies.play_runefold_spell casts + banishes.
--
--     S24 Stage 8 fixes beyond the G2 conversion:
--       (a) STALENESS. The peek and the on_cards_peeked fire used to happen
--           EAGERLY at handler-fire time, and the callback then did a blind
--           `table.remove(deck, 1)`. Ark's Vision -- an on_cards_peeked
--           handler that can DRAW deck[1] -- runs synchronously inside that
--           fire, so the player could be shown one card and discard another.
--           Same three layers as Warding Insight (legacies.lua:2261): peek
--           inside run(done), re-peek immediately after the fire, re-peek
--           again in revalidate, and refuse to act unless the current top
--           card IS the card shown.
--       (b) The discard branch now fires `on_card_discarded`. It did not,
--           so Cursed Resolve ("whenever you discard a card, gain 2 echo") --
--           and, before its trigger was fixed, Chaotic Impulse -- never saw
--           this discard even though it is unambiguously a discard.
--       (c) A revealed card MISSING from CARD_DB used to fall silently into
--           the "choose top/discard" branch as though it were known not to be
--           a spell. It still takes that branch (there is nothing better to
--           do), but it now says so.
--
--     Refusal is benign in rules terms -- "leave it on top" is the safe
--     default and nothing is mutated before the raise -- but on_refused is
--     wired anyway because done() is now the sole route back out of the
--     continuation (G1 (ii)).
function Legacies._register_molechs_augury(player_key)
    Events.on("on_spell_played_from_discard", function(data)
        if data.player_key ~= player_key then
            return
        end
        -- Check depth
        if ResolutionStack.depth() >= ResolutionStack.MAX_DEPTH then
            return
        end

        local had_activation = State.current_activation ~= nil
        local owner_at_raise = State.active_player

        local function run(done)
            local raise_returned = false
            local finish = _one_shot(function()
                done()
                if raise_returned then
                    _resume_owning_flow(had_activation, owner_at_raise)
                end
            end)

            -- Peek top card (inside run, so it reflects the moment the prompt
            -- is actually raised -- not the moment the handler fired).
            local top = Phases._peek_top(player_key, 1)
            if #top == 0 then
                finish()
                return
            end
            -- Fire peek event (for Ark's Vision chain). S135: the reveal is
            -- answered first (Legacies.fire_cards_peeked, FAQ p16); the rest
            -- runs after it.
            Legacies.fire_cards_peeked(player_key, top, "molechs_augury", function()
                -- Ark's Vision may have taken the card we just looked at. Re-read
                -- before showing it.
                local after = Phases._peek_top(player_key, 1)
                if #after == 0 then
                    finish()
                    return
                end
                local shown = after[1]
                local card = CARD_DB and CARD_DB[shown]
                if not card and printToAll then
                    printToAll(
                        "[Molech's Augury] revealed "
                            .. tostring(shown)
                            .. ", which is not in CARD_DB -- treating it as a non-spell "
                            .. "(top-or-discard). If it IS a spell, the draw was missed.",
                        { 1, 0.8, 0.4 }
                    )
                end
                local is_spell = card and (card.card_type == "channel" or card.card_type == "swift")
                if is_spell then
                    -- Draw it -- no choice to make, so no prompt.
                    -- S166 F3 (card text "reveal the top card of your deck"): the reveal is public, said aloud for
                    -- both seats (the non-spell branch's prompt already shows its card)
                    if printToAll then
                        printToAll(
                            "[Molech's Augury] "
                                .. tostring(player_key)
                                .. " reveals "
                                .. tostring(shown)
                                .. " (a spell): drawn",
                            { 0.8, 0.7, 1 }
                        )
                    end
                    --
                    -- S41 / CA-49: the mirror is CHAINED, not fired and forgotten
                    -- (Echo of Sarstan's shape, spells_swift.lua). `finish` is what
                    -- resumes the drain that is suspended on this continuation, so
                    -- it has to wait for the take to report or the two decks can
                    -- disagree for the rest of the turn. A failed take needs no undo
                    -- here: the wrapper has already pulled the card back out of hand
                    -- and put it on top.
                    glog(
                        "Molech's Augury: "
                            .. gseat(player_key)
                            .. " reveals "
                            .. tostring(shown)
                            .. " (a spell) and draws it"
                    )
                    Phases._remove_from_deck(player_key, shown)
                    table.insert(State.players[player_key].hand, shown)
                    _mirror_deck_takes(player_key, { { name = shown, dest = "hand" } }, function()
                        finish()
                    end)
                    return
                end

                -- Player chooses: top or discard
                State.enqueue_decision({
                    type = "molechs_augury",
                    player_key = player_key,
                    -- The Spell Recall emitter fires ASYNC and waits on this
                    -- reaction, but the runefold emitter still fires BARE (no
                    -- continuations), so the prompt can be clobbered by whatever
                    -- tail follows it. Same mitigation as Dreadful Command /
                    -- Warding Insight: bounce a clobbered entry back onto the
                    -- queue head rather than losing the reaction outright
                    -- (state.lua:184-225).
                    rescue_on_clobber = true,
                    context = { card = shown },
                    revalidate = function(entry)
                        local nowtop = Phases._peek_top(player_key, 1)
                        if #nowtop == 0 then
                            -- G1: the drain's silent-drop path does not complete
                            -- for us, so complete here.
                            finish()
                            return false
                        end
                        shown = nowtop[1]
                        entry.context.card = shown
                        return true
                    end,
                    on_refused = function()
                        finish()
                    end,
                    callback = function(choice)
                        if not (choice and choice.place == "discard") then
                            -- "Keep on top" is a real answer, not a refusal.
                            glog(
                                "Molech's Augury: "
                                    .. gseat(player_key)
                                    .. " reveals "
                                    .. tostring(shown)
                                    .. " and keeps it on top"
                            )
                            finish()
                            return
                        end
                        local pl = State.players[player_key]
                        local deck = pl and pl.deck
                        if not deck or #deck == 0 or deck[1] ~= shown then
                            if printToAll then
                                printToAll(
                                    "[Molech's Augury] the top card changed while the prompt was up ("
                                        .. tostring(shown)
                                        .. " is no longer on top) -- deck left as it is.",
                                    { 1, 0.8, 0.4 }
                                )
                            end
                            finish()
                            return
                        end
                        local removed = table.remove(deck, 1)
                        table.insert(pl.discard, removed)
                        -- S41 / CA-49: the card goes to the PHYSICAL discard pile
                        -- too, and the announcement moves inside the take's report.
                        --
                        -- 🔴 THE EVENT FIRES ON SUCCESS ONLY, and that is the whole
                        -- reason it moved. (b) below is right that this is a
                        -- discard and that Cursed Resolve ("whenever you discard a
                        -- card, gain 2 echo") must see it -- but on a failed take
                        -- the wrapper has already pulled `removed` back out of
                        -- pl.discard and returned it to the top of the deck, so
                        -- firing would pay the +2 for a card that is still in the
                        -- deck. Chaotic Impulse no longer listens on this event, so
                        -- this cannot re-enter it either way.
                        _mirror_deck_takes(player_key, { { name = removed, dest = "discard" } }, function(results)
                            local res = results and results[1]
                            glog(
                                "Molech's Augury: "
                                    .. gseat(player_key)
                                    .. " reveals "
                                    .. tostring(removed)
                                    .. ((res and res.ok) and " and discards it" or " and keeps it on top")
                            )
                            if res and res.ok then
                                -- (b): this is a discard, so say so.
                                pcall(Events.fire, "on_card_discarded", {
                                    player_key = player_key,
                                    card_name = removed,
                                    source = "molechs_augury",
                                })
                            end
                            finish()
                        end)
                    end,
                })
                raise_returned = true
            end)
        end

        if data.continuations then
            table.insert(data.continuations, run)
        else
            run(function() end)
        end
    end, {
        source_id = "legacy:molechs_augury:" .. player_key,
        owner = player_key,
        priority = 3,
    })
end
Legacies._handlers["Molech's Augury"] = Legacies._register_molechs_augury

-- 17. Chaotic Impulse: "Whenever a defeated unit enters your discard pile,
--     reveal the top card of your deck. If it is a spell, you may play it.
--     Otherwise, discard it." Bearer: Effigy of Chaos (which also carries
--     Cursed Resolve).
--
--     S24 Stage 8 -- WRONG TRIGGER EVENT FIXED (the important half of this
--     rewrite; a UI branch alone would have rendered a prompt that fires at
--     all the wrong times).
--
--     This used to listen on `on_card_discarded`. Combat.process_defeat NEVER
--     fires that event -- it does a bare `table.insert(player.discard,
--     card_name)` (combat.lua:981) -- and the only real emitters are
--     Phases._discard_from_hand (phases.lua:4855) and the spell modules. So
--     the handler had BOTH failure directions at once:
--       * false negatives on every actual defeat -- the printed trigger --
--         which is to say it never once did what the card says; and
--       * false positives on any unit card discarded FROM HAND, which the
--         printed text does not cover at all.
--     The old spec fired `on_card_discarded` by hand, so it asserted the
--     handler's behaviour while the trigger it hangs off was simply wrong.
--
--     RULING (S24 Stage 8): fix it by keying off the DEFEAT path --
--     `on_unit_defeated`, whose payload (combat.lua:1070-1078) carries
--     everything the gate needs: `owner` (whose discard pile the card is
--     headed for), `card_name`, and `banished` (Reaper's Edge sends the card
--     to banish instead, so it never enters a discard pile). The rejected
--     alternative was making process_defeat fire `on_card_discarded`: that
--     would newly trigger EVERY other on_card_discarded handler -- Cursed
--     Resolve on this same legacy card most immediately -- on every defeat in
--     the game, a far broader behaviour change than this one card warrants.
--
--     Gate details, all read off the real payload:
--       * `data.owner == player_key` -- "YOUR discard pile" is the defeated
--         unit's owner's pile (combat.lua:975-982 inserts into
--         State.players[owner].discard), not the killer's.
--       * `not data.banished` -- a banished unit's card goes to banish.
--       * card_type == "unit" ONLY. The old test also accepted "seeker", but
--         a defeated Seeker's card goes to the SEEKER ZONE (combat.lua:977),
--         never to the discard pile, so that arm could only ever misfire.
--
--     Timing note: on_unit_defeated fires BEFORE _finalize_defeat actually
--     pushes the card into the discard list (the continuations drain sits
--     between them, combat.lua:1079-1100), so strictly this reacts to "is
--     about to enter". That is the same window every other on_unit_defeated
--     reaction uses (Death's Whisper, Liastrum Transmuter) and is what lets
--     the prompt suspend the defeat instead of racing it.
--
--     Other fixes:
--       (a) CHAIN-KEY LEAK. `_chain_sources[chain_key]` was set BEFORE the
--           raise and cleared ONLY inside the callback. With no UI branch the
--           decision was refused, the callback never ran, and the key stayed
--           set FOREVER (Legacies._chain_sources is cleared only by
--           Legacies.reset, i.e. tests) -- permanently killing this legacy for
--           that player for the rest of the game. The key is now cleared by
--           the shared one-shot `finish`, which every path reaches.
--       (b) SILENT NO-OP WITH NO ACTIVATION. The play branch pulled the card
--           out of the deck and put it in hand, then did nothing if
--           State.current_activation was nil -- a free draw and a lost card.
--           The offer is now gated on a live activation up front, and a
--           late-vanishing activation falls through to the discard branch.
--       (c) `_free_next_spell` was cleared to `false` unconditionally rather
--           than restored, so a nested free-cast lost an outer grant. It is
--           saved/restored now, and set to the SCOPED string form
--           (player_key) because this cast passes a callback and can open a
--           LIVE swift window -- the blanket `true` would price the
--           opponent's counter-swift at 0 too (spells.lua:574-592).
--       (d) TOP-CARD DESYNC. Both discard branches did a blind
--           `table.remove(deck, 1)` against a card captured before
--           on_cards_peeked ran -- and Ark's Vision, an on_cards_peeked
--           handler, can draw deck[1]. Peek now happens inside run(done), is
--           re-read after the fire, re-read again in revalidate, and every
--           mutation checks `deck[1] == shown` first.
--       (e) TARGETS. `choice.targets` could only ever be nil from a HUD
--           yes/no, so a targeted free spell would have cast at nothing. The
--           play branch now routes through Phases._prompt_spell_target with
--           its OWN on_targets/on_cancel/on_refused, exactly as Liastrum
--           Transmuter does (never the default on_cancel, which re-prompts
--           _prompt_action for whichever seat is active -- wrong seat,
--           mid-defeat).
--
--     Declining to play a revealed spell still discards it (pre-existing
--     behaviour, kept deliberately: "otherwise, discard it" reads as the
--     fallback for anything not played).
--
--     S41 / CA-49 -- THE MIRROR GAP IS CLOSED, and the note that used to sit
--     here is now wrong in both of its halves. It read: "there is no physical
--     mirror for either branch. Bridge has no 'discard the top card of the deck'
--     helper, and the free cast's card is never physically in hand for
--     Bridge.discard_hand_card_by_name to find." S41 Stage 1 added
--     `Bridge.take_deck_card_to_discard` (the first half), and the play branch
--     no longer needs a hand lookup at all (the second): the take reports the
--     GUID of the card it pulled out, and that GUID is what arms
--     `Bridge.capture_spell_drop`, so the existing `on_spell_resolved` listener
--     files the real card to the discard when the cast settles.
--
--     Every exit below the take is therefore physical as well as logical:
--       * discard (both routes, and the fallback) -> the card flies from the
--         box to the discard pile, and `on_card_discarded` fires ONLY when it
--         really got there;
--       * play -> the take's GUID arms the drop capture, and the resolution
--         moves that card;
--       * a rejected cast, and a refused target render -> the card object goes
--         back INTO the box (`Bridge._reinsert_taken_card_into_deck`, whose
--         putObject inserts at the TOP -- exactly where the logical
--         `return_revealed_to_deck_top` puts it);
--       * a cancelled target pick -> the card object goes to the discard pile,
--         because by then it is out of the box and a re-insert followed by a
--         second take would be two moves to reach one place.
--
--     🔴 AND THE TARGET DISPATCH NOW LIVES INSIDE THE TAKE'S CALLBACK, which is
--     a real change of shape, not a wrapper: `play_it` needs the GUID, so
--     `_walk_target_slots` / `_prompt_spell_target` / `play_it({})` cannot run
--     until the take reports. In TTS that is one frame after the decision's
--     callback returned. Two consequences, both checked against state.lua:
--       (a) the prompt still RENDERS. `State.resolve_decision` clears the slot
--           before invoking the callback and drains the queue after it returns,
--           so a frame later nothing is pending and the plain
--           `State.set_pending_decision` inside _prompt_spell_target renders
--           normally. Nothing can raise in that window on our account either:
--           the defeat drain is suspended on this continuation until `finish`.
--       (b) `rescue_on_clobber` on the target prompt would be INERT and is not
--           added: set_pending_decision's rescue path only ever considers a
--           DISPLACED entry that is `_queued`, and the target prompt is a bare
--           raise. What the deferral can cost is the other direction -- a
--           third-party entry that was sitting in the queue is now promoted by
--           resolve_decision's trailing drain and then displaced by our prompt
--           a frame later, instead of waiting behind it. That entry keeps the
--           engine's standing displacement contract (slot cleared, then
--           on_refused / rescue_on_clobber), so it is refused cleanly rather
--           than stranded.
--
--     🔴 THE WRAPPER'S PER-TAKE BACKSTOP IS LOAD-BEARING HERE. `finish` is the
--     only thing that releases `_chain_sources[chain_key]`, and it now sits
--     inside the take's report. A mirror that never reported would leave that
--     key set for the rest of the game -- leak (a) below, by a new route. The
--     backstop in Phases.mirror_deck_takes_no_shuffle is what guarantees the
--     report arrives; `_mirror_deck_takes` is what guarantees it arrives even if
--     the wrapper itself is missing or throws.

function Legacies._register_chaotic_impulse(player_key)
    Events.on("on_unit_defeated", function(data)
        -- "enters YOUR discard pile": the defeated unit's OWN owner is the one
        -- whose pile the card lands in.
        if data.owner ~= player_key then
            return
        end
        -- Banished units never reach a discard pile (Reaper's Edge).
        if data.banished then
            return
        end
        -- S220: an Everlasting Heart carrier's card goes to its owner's HAND,
        -- so it never enters a discard pile either.
        if data.returns_to_hand then
            return
        end
        -- Only unit cards. A defeated Seeker goes to the seeker zone.
        local card = CARD_DB and CARD_DB[data.card_name]
        if not card or card.card_type ~= "unit" then
            return
        end
        -- Chain detection: check depth
        if ResolutionStack.depth() >= ResolutionStack.MAX_DEPTH then
            return
        end
        -- Prevent same-source re-triggering. Set INSIDE run (below), not here:
        -- a key set at fire time but cleared only from a terminal that a
        -- refused/dropped decision never reaches is exactly leak (a).
        local chain_key = "chaotic_impulse:" .. player_key
        if Legacies._chain_sources[chain_key] then
            return
        end

        local function run(done)
            local finish = _one_shot(function()
                Legacies._chain_sources[chain_key] = nil
                done()
            end)

            if Legacies._chain_sources[chain_key] then
                -- Another defeat on this same drain already opened the chain.
                done()
                return
            end
            Legacies._chain_sources[chain_key] = true

            -- Peek top
            local top = Phases._peek_top(player_key, 1)
            if #top == 0 then
                finish()
                return
            end
            -- Fire peek event (Ark's Vision). S135: the reveal is answered
            -- first (Legacies.fire_cards_peeked, FAQ p16); the rest runs after.
            Legacies.fire_cards_peeked(player_key, top, "chaotic_impulse", function()
                -- Ark's Vision may have drawn the card we just looked at. Re-read
                -- before showing it.
                local after = Phases._peek_top(player_key, 1)
                if #after == 0 then
                    finish()
                    return
                end
                local revealed = after[1]
                -- S194: the card says "reveal": public from here on
                glog("Chaotic Impulse: " .. gseat(player_key) .. " reveals " .. tostring(revealed))

                ---The LOGICAL half of the discard: move the revealed card off the
                ---top of the engine's deck into the engine's discard list, but only
                ---while it is still on top.
                ---
                ---Split out in S41 because the play branch's `on_cancel` needs
                ---exactly this and NOT the deck mirror -- by then the card is
                ---already out of the box, so a deck take would look for a card that
                ---is not there.
                ---@return string|nil removed the card's name, or nil when nothing moved
                local function discard_revealed_logical()
                    local pl = State.players[player_key]
                    local deck = pl and pl.deck
                    if not deck or #deck == 0 or deck[1] ~= revealed then
                        if printToAll then
                            printToAll(
                                "[Chaotic Impulse] the top card changed ("
                                    .. tostring(revealed)
                                    .. " is no longer on top) -- deck left as it is.",
                                { 1, 0.8, 0.4 }
                            )
                        end
                        return nil
                    end
                    local removed = table.remove(deck, 1)
                    table.insert(pl.discard, removed)
                    return removed
                end

                ---Discard the revealed card for real: the logical move, the PHYSICAL
                ---move out of the deck box onto the discard pile, and only then the
                ---announcement -- and run `after` exactly once whatever happens,
                ---including when there was nothing to discard.
                ---
                ---`on_card_discarded` fires on SUCCESS ONLY: a failed take has been
                ---repaired by the wrapper (the card pulled back out of the discard
                ---list and returned to the top), so firing would pay Cursed Resolve's
                ---+2 echo for a card that never left the deck. Re-entry into THIS
                ---handler is impossible either way -- chain_key stays set until
                ---finish runs -- but Cursed Resolve wants to see it.
                ---@param on_done fun()|nil run exactly once, whatever happened
                local function discard_revealed(on_done)
                    local function settle()
                        if on_done then
                            on_done()
                        end
                    end
                    local removed = discard_revealed_logical()
                    if not removed then
                        settle()
                        return
                    end
                    _mirror_deck_takes(player_key, { { name = removed, dest = "discard" } }, function(results)
                        local res = results and results[1]
                        if res and res.ok then
                            glog("Chaotic Impulse: " .. tostring(removed) .. " is discarded")
                            -- pcall'd: `settle` is this branch's only route back to
                            -- the drain, and a throwing listener would otherwise be
                            -- swallowed by the mirror's own pcall with finish()
                            -- never reached.
                            pcall(Events.fire, "on_card_discarded", {
                                player_key = player_key,
                                card_name = removed,
                                source = "chaotic_impulse",
                            })
                        end
                        settle()
                    end)
                end

                ---Discard the reveal and complete, because the Play branch is not
                ---available for it. `why` is printed so a player who expected the
                ---choice can see which rule took it away.
                ---@param why string|nil
                ---S126 (owner ruling 2026-11-15): a revealed SPELL that is not
                ---played -- declined, unaffordable, not legally playable, no legal
                ---target, the activation gone -- is NOT discarded: it STAYS ON TOP
                ---OF THE DECK. "Otherwise, discard it." applies only when the
                ---revealed card is not a spell. (Overrides the S24 Stage 8 reading
                ---"otherwise, discard it reads as the fallback for anything not
                ---played", and S125's Q1.) Nothing moved, so there is no mirror.
                ---@param why string|nil
                local function keep_on_top(why)
                    if printToAll then
                        printToAll(
                            "[Chaotic Impulse] "
                                .. tostring(revealed)
                                .. (why and (" cannot be played (" .. why .. ")") or " was not played")
                                .. " -- it stays on top of the deck.",
                            { 1, 0.8, 0.4 }
                        )
                    end
                    finish()
                end

                local function fallback_discard(why)
                    -- S126 (owner ruling 2026-11-15): a spell is never discarded here.
                    local rc = CARD_DB and CARD_DB[revealed]
                    if rc and (rc.card_type == "channel" or rc.card_type == "swift") then
                        keep_on_top(why)
                        return
                    end
                    if why and printToAll then
                        printToAll(
                            "[Chaotic Impulse] "
                                .. tostring(revealed)
                                .. " cannot be played ("
                                .. why
                                .. ") -- discarded.",
                            { 1, 0.8, 0.4 }
                        )
                    end
                    discard_revealed(finish)
                end

                local revealed_card = CARD_DB and CARD_DB[revealed]
                local is_spell = revealed_card
                    and (revealed_card.card_type == "channel" or revealed_card.card_type == "swift")
                -- (b): "you may play it" needs somewhere to play it FROM. Without a
                -- live activation Spells.play_spell cannot run at all, so do not
                -- offer the choice -- just discard, which is the card's own
                -- fallback.
                local activation_ref = State.current_activation
                if not is_spell or not activation_ref then
                    fallback_discard(nil)
                    return
                end

                -- 🔴 S125 -- THE BLOCKER BELOW IS RULED, BY THE OFFICIAL FAQ (July
                -- 2026, EFFIGY OF CHAOS): "Q: Can I play channel spells through
                -- Chaotic Impulse even during my opponents' activation? A: Yes." and
                -- "Q: If a spell is revealed through Chaotic Impulse, do I still
                -- need to spend echo to play it? A: Yes." So the revealed spell is
                -- castable at ITS PRICE (no free flag any more), and a revealed
                -- CHANNEL carries the extra-channel grant (RB p14 "Extra Channels",
                -- Spells.extra_channel_holds) that lifts the owner's-activation
                -- check and the one-per-activation limit for that one cast. The
                -- gate is `_can_impulse_cast` (no longer `_can_free_cast`); it
                -- still refuses -- and the card's own "otherwise, discard it" runs
                -- -- when the seat cannot pay, or the spell has no legal use now.
                -- The S24 note is kept for its history; its "not fixed here" half
                -- is superseded.
                --
                -- S24 Stage 8 -- THE PLAY BRANCH COULD NOT CAST. NAMED BLOCKER.
                --
                -- Measured before this check: reveal a channel while the OPPONENT
                -- is activating, click Play, and the card was pulled into hand,
                -- rejected by Spells.play_spell ("not your unit's activation",
                -- spells.lua:664-670), and pushed back onto the top of the deck.
                -- A button that accepted a click and did nothing.
                --
                -- That is not an engine slip, it is the printed rule:
                -- game_rules.md:313 -- a Channel "CANNOT be played ... during an
                -- opponent's activation". And this legacy's trigger is one of YOUR
                -- OWN units being defeated, which in the dominant case happens on
                -- the opponent's turn. 49 of the 75 spells in the pool are
                -- channels, so that was most of the branch.
                --
                -- BLOCKER, not fixed here: the engine has no general "extra channel
                -- outside normal restrictions" grant (game_rules.md:317 says such
                -- grants exist; the only implementation is per-card `def.quicken`,
                -- spells.lua:653-662). Whether "you may play it" is one of those
                -- grants is a RULING, and honouring it would mean a new bypass flag
                -- read by Spells.can_play_spell -- another module, and a rules call
                -- that is not this handler's to make. Until it is made, the honest
                -- behaviour is to not offer a choice we cannot honour: the card's
                -- own fallback ("otherwise, discard it") resolves, the card never
                -- leaves the deck for a cast that will be refused, and the reason
                -- is printed to the table.
                --
                -- The half that IS legal stays live: swifts can be played "at any
                -- time during the Action phase, including during an opponent's
                -- activation" (game_rules.md:318), and channels revealed during
                -- your own activation cast normally.
                local castable, why_not = _can_impulse_cast(player_key, revealed)
                if not castable then
                    fallback_discard(why_not)
                    return
                end

                State.enqueue_decision({
                    type = "chaotic_impulse",
                    player_key = player_key,
                    context = { card = revealed },
                    revalidate = function(entry)
                        local nowtop = Phases._peek_top(player_key, 1)
                        if #nowtop == 0 then
                            -- G1: the drain's silent-drop path does not complete
                            -- for us, so complete here.
                            finish()
                            return false
                        end
                        revealed = nowtop[1]
                        entry.context.card = revealed
                        local rc = CARD_DB and CARD_DB[revealed]
                        if not (rc and (rc.card_type == "channel" or rc.card_type == "swift")) then
                            -- What is on top now is not a spell: no choice to
                            -- offer, so resolve the card's own fallback and drop
                            -- the entry.
                            fallback_discard(nil)
                            return false
                        end
                        -- The entry can sit in the queue across other decisions, so
                        -- the card it points at -- and the activation it would be
                        -- cast into -- can both have changed. Re-apply the same
                        -- gates as the raise, or the Play button comes back for a
                        -- cast the callback will then refuse: the exact "a prompt
                        -- that accepts a click and does nothing" shape. The
                        -- activation identity is checked here as well as in the
                        -- callback, because _can_impulse_cast asks whether the CURRENT
                        -- activation would take the spell, and only `activation_ref`
                        -- is the one this reveal was scoped to.
                        if State.current_activation ~= activation_ref then
                            fallback_discard("the activation ended")
                            return false
                        end
                        local ok_now, why_now = _can_impulse_cast(player_key, revealed)
                        if not ok_now then
                            fallback_discard(why_now)
                            return false
                        end
                        return true
                    end,
                    on_refused = function()
                        -- (a): the chain key is released here, not just in the
                        -- callback -- otherwise an unrenderable prompt disables
                        -- this legacy permanently.
                        finish()
                    end,
                    callback = function(choice)
                        if not (choice and choice.play) then
                            -- S126 (owner ruling 2026-11-15): declined -> it stays on
                            -- top of the deck (was: discarded).
                            keep_on_top(nil)
                            return
                        end
                        if State.current_activation ~= activation_ref then
                            -- The activation that made the free cast possible is
                            -- gone (or replaced) by the time the player answered.
                            fallback_discard("the activation ended")
                            return
                        end
                        -- ANSWER-TIME re-check of the same gate: revalidate only
                        -- runs while the entry is queued, and the world moves on
                        -- while a prompt is on screen. Nothing has been committed
                        -- yet at this point, so the fallback is still available.
                        local ok_now, why_now = _can_impulse_cast(player_key, revealed)
                        if not ok_now then
                            fallback_discard(why_now)
                            return
                        end
                        local pl = State.players[player_key]
                        local deck = pl and pl.deck
                        if not deck or #deck == 0 or deck[1] ~= revealed then
                            if printToAll then
                                printToAll(
                                    "[Chaotic Impulse] the top card changed while the prompt was up ("
                                        .. tostring(revealed)
                                        .. " is no longer on top) -- nothing played.",
                                    { 1, 0.8, 0.4 }
                                )
                            end
                            finish()
                            return
                        end

                        -- Point of no return: the card leaves the deck for the
                        -- hand so Spells.play_spell can find it.
                        Phases._remove_from_deck(player_key, revealed)
                        table.insert(pl.hand, revealed)

                        ---Undo the line above: take `revealed` back out of hand and
                        ---put it on TOP of the deck, so the reveal is not a free
                        ---draw. Every exit below the point of no return that did
                        ---not actually PLAY the card owes this -- it was written out
                        ---twice already (the rejected-cast branch in play_it and
                        ---pick_opts.on_cancel) and missing from a third
                        ---(pick_opts.on_refused), which is the S30 fix-round F4
                        ---defect. Factored so a fourth exit cannot forget it.
                        ---@return nil
                        local function return_revealed_to_deck_top()
                            local h = State.players[player_key].hand
                            for i = #h, 1, -1 do
                                if h[i] == revealed then
                                    table.remove(h, i)
                                    table.insert(State.players[player_key].deck, 1, revealed)
                                    break
                                end
                            end
                        end

                        local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[revealed]

                        ---GUID of the REAL card the mirror pulled out of the deck
                        ---box, reported by the take. nil on a headless seat -- which
                        ---is what makes every Bridge call below a no-op there rather
                        ---than a special case.
                        ---@type string|nil
                        local take_guid = nil
                        ---The card OBJECT the take reported, alongside its guid.
                        ---🔴 NOT REDUNDANT: a card a take has just spawned is not
                        ---guaranteed resolvable by `getObjectFromGUID` in the frame it
                        ---was taken -- which is the whole reason the Bridge core hands
                        ---the object to `place` instead of re-resolving it. Every
                        ---put-it-back exit below runs in exactly that frame.
                        ---@type userdata|nil
                        local take_obj = nil
                        ---Did WE arm Bridge's drop capture? An outer drag's capture
                        ---can legitimately be armed while this runs (Echo of Sarstan
                        ---nests exactly that way), and releasing it would strand the
                        ---OTHER cast's physical card.
                        local capture_armed = false

                        ---Put the physical card back INTO the deck box.
                        ---`_reinsert_taken_card_into_deck` takes an OBJECT: prefer the
                        ---one the take reported and fall back to a GUID resolve, never
                        ---the other way round. Its `putObject` inserts at the TOP,
                        ---which is exactly where `return_revealed_to_deck_top` puts
                        ---the logical copy, so the two agree by construction.
                        ---One-shot by nil'ing the guid: two exits must never both
                        ---merge the same card.
                        local function reinsert_taken_card()
                            local guid = take_guid
                            local obj = take_obj
                            take_guid = nil
                            take_obj = nil
                            if not (guid or obj) or not (Bridge and Bridge._reinsert_taken_card_into_deck) then
                                return
                            end
                            pcall(function()
                                local card_obj = obj
                                if not card_obj and guid then
                                    card_obj = getObjectFromGUID and getObjectFromGUID(guid) or nil
                                end
                                if card_obj then
                                    Bridge._reinsert_taken_card_into_deck(player_key, card_obj)
                                elseif printToAll then
                                    printToAll(
                                        "[Chaotic Impulse] the revealed card's object could not be found to put "
                                            .. "it back in the deck -- the engine's deck is right, "
                                            .. "the table may not be.",
                                        { 1, 0.8, 0.4 }
                                    )
                                    if State.note_attention then
                                        State.note_attention({
                                            source = "Chaotic Impulse",
                                            seat = player_key,
                                            class = "desync",
                                            believed = "the revealed card is back in the deck",
                                        })
                                    end
                                end
                            end)
                        end

                        local function play_it(targets)
                            if State.current_activation ~= activation_ref then
                                finish()
                                return
                            end
                            -- S125 (FAQ July 2026 EFFIGY OF CHAOS): NOT a free cast
                            -- -- "Q: If a spell is revealed through Chaotic Impulse,
                            -- do I still need to spend echo to play it? A: Yes." --
                            -- so no `_free_next_spell` (it used to be set to
                            -- player_key here, pricing the cast at 0). A CHANNEL
                            -- carries the one-cast extra-channel grant instead
                            -- ("even during my opponents' activation? A: Yes.";
                            -- "already played a channel ... still play other channel
                            -- spells through Chaotic Impulse? A: Yes."): it lifts the
                            -- owner and limit gates and does not count toward the
                            -- limit (RB p14), so `channel_played` is no longer
                            -- cleared and restored around the cast. The payment
                            -- spends the grant; the callback restores it too.
                            local saved_grant = activation_ref._extra_channel_for
                            local revealed_type = CARD_DB and CARD_DB[revealed] and CARD_DB[revealed].card_type
                            if revealed_type == "channel" then
                                activation_ref._extra_channel_for = player_key
                            end
                            -- S73 F2 (revB-rules MAJOR-2): the flag the cast's
                            -- callback restores, as plain data for a reload inside
                            -- the nested cast (Spells.open_nested_cast).
                            local nested_rec = Spells.open_nested_cast(
                                activation_ref,
                                player_key,
                                { _extra_channel_for = saved_grant },
                                nil,
                                { "_extra_channel_for" }
                            )
                            -- S41 / CA-49: arm the drop capture IMMEDIATELY before
                            -- the cast, with the GUID the take reported. That is what
                            -- lets the existing on_spell_resolved listener
                            -- (Bridge._on_spell_resolved_move_card) file THIS card to
                            -- the discard when THIS cast settles -- matched on seat
                            -- AND card name, so an opponent's reactive swift
                            -- resolving mid-flight cannot consume it. A COUNTERED
                            -- cast still fires on_spell_resolved (spells.lua's
                            -- `finish(spell_cancelled)` reaches resolver_done either
                            -- way), so it is consumed there too; the one exit that
                            -- resolves nothing is `valid == false`, which releases it
                            -- below.
                            --
                            -- 🔴 AND THE SLOT IS A SINGLE SLOT, SO IT IS BORROWED,
                            -- NOT TAKEN. `Bridge._pending_spell_drop` holds ONE
                            -- capture, and an OUTER dragged cast can legitimately own
                            -- it while this runs -- Echo of Sarstan nests exactly that
                            -- way. Overwriting it makes our own resolution consume the
                            -- outer cast's capture: that seat's physical card is never
                            -- filed to the discard and lies on the battlefield while
                            -- the engine has already spent it, which is the S30 F5
                            -- desync. So: snapshot first, and hand the slot back when
                            -- our cast is done -- but only if it is still OURS or
                            -- empty, because a capture armed by something newer
                            -- belongs to that cast, not to the one we displaced.
                            local outer_drop = Bridge and Bridge._pending_spell_drop
                            local armed_guid = nil
                            if take_guid and Bridge and Bridge.capture_spell_drop then
                                local ok_arm = pcall(Bridge.capture_spell_drop, take_guid, player_key, revealed)
                                capture_armed = ok_arm == true
                                if capture_armed then
                                    armed_guid = take_guid
                                end
                            end
                            ---Give the outer cast its capture back. Runs once, on
                            ---every arm of our own cast's completion.
                            ---
                            ---🔴 IT SITS IMMEDIATELY BEFORE THE ONLY `finish()`, so it
                            ---may not throw: `Bridge._pending_spell_drop` is a plain
                            ---global slot that anything may write, and an unguarded
                            ---`.guid` off a non-table value would leave the defeat
                            ---continuations drain suspended with
                            ---`_chain_sources[chain_key]` still set -- this legacy
                            ---disabled for the rest of the game. A slot holding
                            ---something that is not a capture is not ours to restore
                            ---over, so that case leaves it alone.
                            local function restore_outer_drop()
                                if not armed_guid or not Bridge then
                                    return
                                end
                                local current = Bridge._pending_spell_drop
                                if current == nil or (type(current) == "table" and current.guid == armed_guid) then
                                    Bridge._pending_spell_drop = outer_drop
                                end
                                armed_guid = nil
                            end
                            Spells.play_spell(player_key, revealed, targets or {}, function(result)
                                Spells.close_cast_tail(nested_rec)
                                if State.current_activation == activation_ref then
                                    -- (c): RESTORE, never blanket-clear (a refusal
                                    -- before the payment leaves the grant up).
                                    activation_ref._extra_channel_for = saved_grant
                                end
                                if result and result.valid == false then
                                    -- The cast was rejected without spending the
                                    -- card; it is sitting in hand. Put it back on
                                    -- top so the reveal is not a free draw.
                                    return_revealed_to_deck_top()
                                    -- Nothing resolved, so nothing will ever consume
                                    -- the capture, and an armed capture abandoned
                                    -- without a release is a permanent desync (the
                                    -- S30 F5 invariant on
                                    -- Bridge._on_spell_resolved_move_card). So:
                                    -- merge the card back into the box FIRST, then
                                    -- release.
                                    --
                                    -- 🔴 THAT ORDER IS DELIBERATE. `release_spell_drop`
                                    -- disarms unconditionally and only THEN tries to
                                    -- fly the card to the hand zone -- so doing the
                                    -- reinsert first means the guid no longer
                                    -- resolves and the flight is a no-op, instead of
                                    -- racing a `setPositionSmooth` against the merge.
                                    -- The disarm, which is the part that matters,
                                    -- happens either way. Guarded on having armed it
                                    -- OURSELVES: an outer drag's capture can
                                    -- legitimately be armed here (Echo of Sarstan
                                    -- nests exactly that way) and is not ours to
                                    -- release.
                                    reinsert_taken_card()
                                    if capture_armed and Bridge and Bridge.release_spell_drop then
                                        pcall(Bridge.release_spell_drop)
                                        capture_armed = false
                                    end
                                    if printToAll then
                                        printToAll(
                                            "[Chaotic Impulse] "
                                                .. tostring(revealed)
                                                .. " could not be played ("
                                                .. tostring(result.reason or "unknown")
                                                .. ") -- returned to the top of the deck.",
                                            { 1, 0.8, 0.4 }
                                        )
                                    end
                                end
                                -- Both arms, and the last thing before the terminal:
                                -- the resolved arm's capture has just been consumed by
                                -- Bridge's own on_spell_resolved listener, and the
                                -- `valid == false` arm has just released it.
                                --
                                -- pcall'd as well as guarded: this callback can arrive
                                -- long after the mirror's own pcall has returned (a
                                -- target prompt, a Persist window, a counter), and on
                                -- that path nothing downstream would reach `finish`
                                -- for us. Belt and braces on the one line that can
                                -- freeze a drain.
                                pcall(restore_outer_drop)
                                finish()
                            end)
                        end

                        -- One set of continuations, whichever picker consumes them.
                        -- 🔴 on_cancel and on_refused genuinely DIFFER here, and
                        -- that difference is why Phases._walk_target_slots had to
                        -- learn to deliver a caller's on_refused (S30 A1): routing a
                        -- refused RENDER into on_cancel would push a card the player
                        -- never declined back onto the deck and then discard it.
                        local pick_opts = {
                            on_targets = function(targets)
                                play_it(targets)
                            end,
                            on_cancel = function()
                                -- Cancelled the pick: the card was already
                                -- pulled into hand, so put it back and treat
                                -- the reveal as declined.
                                --
                                -- S41 / CA-49: the LOGICAL half of the discard only.
                                -- The physical card is already OUT of the box, so a
                                -- deck take would go looking for a card that is not
                                -- there and report a divergence that does not exist.
                                -- It flies from wherever the take left it straight to
                                -- the discard pile instead -- one move, not a
                                -- re-insert followed by a second take.
                                return_revealed_to_deck_top()
                                -- S126 (owner ruling 2026-11-15): a cancelled pick is a
                                -- spell not played -- it STAYS ON TOP of the deck, the
                                -- real card back into the box (was: discarded).
                                local still_top = State.players[player_key].deck[1] == revealed
                                if still_top then
                                    reinsert_taken_card()
                                    if printToAll then
                                        printToAll(
                                            "[Chaotic Impulse] "
                                                .. tostring(revealed)
                                                .. " was not played -- it stays on top of the deck.",
                                            { 1, 0.8, 0.4 }
                                        )
                                    end
                                else
                                    -- 🔴 THE LOGICAL HALF DID NOTHING, AND THE CARD IS
                                    -- STILL OUT OF THE BOX. `discard_revealed_logical`
                                    -- answers nil when the reveal is no longer on top
                                    -- -- something spent it out of hand while the
                                    -- picker was up -- and this arm used to end right
                                    -- there: no discard, no reinsert, `take_guid`
                                    -- dropped with the closure. The engine's deck is
                                    -- then right and the table has a loose card that
                                    -- the deck still lists. Put it back where the
                                    -- engine says it is.
                                    if printToAll then
                                        printToAll(
                                            "[Chaotic Impulse] "
                                                .. tostring(revealed)
                                                .. " was no longer on top, so nothing was discarded -- the real card "
                                                .. "goes back into the deck box.",
                                            { 1, 0.8, 0.4 }
                                        )
                                    end
                                    reinsert_taken_card()
                                end
                                finish()
                            end,
                            -- G1: without this a render failure on the target
                            -- picker strands finish() forever.
                            --
                            -- S30 fix round F4: finish() ALONE was not enough. By
                            -- here the handler is past its own stated point of no
                            -- return -- `revealed` has left the deck and is sitting
                            -- in hand -- so a refusal that only completed the chain
                            -- left a card that was never cast AND never declined at
                            -- rest in the player's hand: permanent card advantage
                            -- this legacy does not grant, a deck one card shorter,
                            -- and no discard entry. A refusal is still NOT a
                            -- cancellation (which is why abort_refused exists): it
                            -- must not run discard_revealed(), because the player
                            -- never declined and the card's "otherwise, discard it"
                            -- fallback has not been reached. So: unwind the hand
                            -- insert, leave the card on top of the deck, and
                            -- complete.
                            --
                            -- S41 / CA-49: and the REAL card goes back into the box
                            -- with it. The capture is not armed at this point -- only
                            -- play_it arms it, and play_it has not run -- so there is
                            -- nothing to release.
                            on_refused = function()
                                return_revealed_to_deck_top()
                                reinsert_taken_card()
                                finish()
                            end,
                        }

                        -- 🔴 S41 / CA-49: THE TAKE COMES FIRST AND THE DISPATCH LIVES
                        -- INSIDE ITS REPORT, because `play_it` needs the GUID the take
                        -- produces. See the block comment above this handler for what
                        -- that defers, why the target prompt still renders a frame
                        -- later, and why `rescue_on_clobber` on it would be inert.
                        _mirror_deck_takes(player_key, { { name = revealed, dest = "hand" } }, function(results)
                            -- 🔴 GUARDED, AND THE GUARD IS LOAD-BEARING. This body
                            -- runs INSIDE the mirror's own pcall around the take, so
                            -- a throw out of the dispatch would be SWALLOWED there
                            -- and `finish` would never run: the defeat drain stays
                            -- suspended and `_chain_sources[chain_key]` stays set,
                            -- which disables this legacy for the rest of the game.
                            -- Echo of Sarstan carries the same guard, for the same
                            -- reason (spells_swift.lua's reveal_and_cast).
                            local ok_body, err_body = pcall(function()
                                local res = results and results[1]
                                if not (res and res.ok) then
                                    -- The wrapper has already repaired it: out of
                                    -- hand, back on TOP. Nothing is played -- and
                                    -- nothing is DISCARDED either, because the player
                                    -- never declined and "otherwise, discard it" has
                                    -- not been reached. Same discrimination as
                                    -- on_refused, which is what S30 fix round F4
                                    -- settled.
                                    if printToAll then
                                        printToAll(
                                            "[Chaotic Impulse] '"
                                                .. tostring(revealed)
                                                .. "' could not be pulled out of the deck -- nothing is played; "
                                                .. "it is back on top.",
                                            { 1, 0.8, 0.4 }
                                        )
                                    end
                                    finish()
                                    return
                                end
                                take_guid = res.guid
                                take_obj = res.obj
                                -- S30 A2d: prefer the ordered multi-slot spec over
                                -- the one-slot sugar, matching Phases._action_spell.
                                if def and def.target_slots then
                                    Phases._walk_target_slots(player_key, revealed, def, pick_opts)
                                elseif def and def.target_filter then
                                    Phases._prompt_spell_target(player_key, revealed, def, pick_opts)
                                else
                                    play_it({})
                                end
                            end)
                            if not ok_body then
                                if printToAll then
                                    printToAll(
                                        "[Chaotic Impulse] the free cast of "
                                            .. tostring(revealed)
                                            .. " failed: "
                                            .. tostring(err_body),
                                        { 1, 0.5, 0.5 }
                                    )
                                end
                                finish()
                            end
                        end)
                    end,
                })
            end)
        end

        if data.continuations then
            table.insert(data.continuations, run)
        else
            -- Sync fallback: any caller that fires on_unit_defeated without
            -- seeding continuations (spec harness, 2-arg process_defeat).
            run(function() end)
        end
    end, {
        source_id = "legacy:chaotic_impulse:" .. player_key,
        owner = player_key,
        description = "Chaotic Impulse",
        priority = 3,
    })
end
Legacies._handlers["Chaotic Impulse"] = Legacies._register_chaotic_impulse

-- 18. Soul Tethering: once per activation, discard basic Fallen from hand -> copy one ability
--     onto basic Fallen ally until end of activation
--     BOTH scans (the hand card and the battlefield ally) test the Fallen
--     SUBTYPE via EffectRegistry.card_has_subtype (G5). They previously both
--     ran `string.find(card.faction, "Fallen")`, which matches the FACTION
--     "Legion of the Fallen" and so accepted every basic card of that faction.
--     Fixing one scan and not the other is a half-fix: either half alone still
--     offers cards the card text never allowed.
--
--     S24 Stage 8 -- THE ACTIVATION-FREEZE FIX. Read this before touching
--     anything below.
--
--     Phases._action_activate ends with `if State.pending_decision then
--     return end` (phases.lua:367): the normal action_choose_action prompt is
--     SKIPPED whenever an on_activation_start handler left a prompt on
--     screen, and the raiser then contractually OWES a chain-back to
--     Phases._prompt_action() from its own callback (that guard's own doc
--     block, phases.lua:310-366, and Relentless Surge, legacies.lua:167).
--     This handler had no chain-back and no on_refused. The freeze was
--     invisible ONLY because the decision could not render: UI_Decision.show
--     returned false, main.lua cleared the slot, and _prompt_action then ran
--     normally. Wiring UI without the chain-back would have killed the
--     player's turn on every activation with a basic Fallen card in hand.
--     Every exit path here -- decline at any of the three steps, a stale
--     activation, a missing skill, a refusal, and success -- routes through
--     the single one-shot `resume` below, so the chain-back happens EXACTLY
--     once per trigger.
--
--     STRUCTURE. The old callback demanded a COMPOSITE choice
--     (`card_name` AND `ally_id` AND `skill_name`) from a single decision --
--     three picks in one resolve, with the skill list not even present in the
--     context. No UI helper can produce that. It is now three sequential
--     decisions whose callbacks chain:
--       1. `soul_tethering`       -- which basic Fallen card to discard
--       2. `soul_tethering_ally`  -- which basic Fallen ally receives the skill
--       3. `soul_tethering_skill` -- which of that card's abilities to copy
--     Each carries a ready-made `entries` array ({ label, name }) so all three
--     render on the SHARED card-pick panel (G4: reuse _show_card_pick_panel,
--     never stand up a new picker) -- including the ally step, whose `name`
--     is the unit id, exactly as Dreadful Command does. Declining any step
--     ends the trigger with nothing spent.
--
--     Other fixes:
--       (a) ONCE-PER-ACTIVATION GATE MOVED. `_soul_tethering_used` was tested
--           INSIDE the callback -- after the player had already made the
--           picks -- so a second trigger walked the whole flow and then threw
--           the answer away. It now gates the RAISE.
--       (b) STALE ACTIVATION. The callback dereferenced
--           `State.current_activation._soul_tethering_used` assuming the slot
--           still held the same table it did at raise time. An
--           on_activation_start handler can defeat the activating unit
--           (phases.lua:290-296), which nils it -> NRE. The activation is
--           captured once as `act` and every step compares identity against
--           it.
--       (c) EFFECTREGISTRY LEAK. The temp skill was registered with
--           EffectRegistry.register but the activation-end cleanup only ever
--           called Events.off(source_id) (spells.lua:3007-3011) -- there was
--           no EffectRegistry.deregister call anywhere in lua/. The skill was
--           stripped from unit.skills but EffectRegistry.has_skill kept
--           returning true for the rest of the GAME. The cleanup closure now
--           deregisters it.
--       (d) PHYSICAL DISCARD MIRROR. Phases._discard_from_hand only updates
--           the logical hand and fires the event; nothing moved the real card
--           (Relentless Surge / Jinx precedent is Bridge.discard_hand_card_by
--           _name). Added, guarded, on the path to `resume`.
--
--     Deliberately NOT changed: the ally filter does not exclude the
--     activating unit and imposes no range limit -- the card text has no such
--     clause (survey gotcha 7).
function Legacies._register_soul_tethering(player_key)
    Events.on("on_activation_start", function(data)
        local unit = State.units[data.unit_id]
        if not unit or unit.owner ~= player_key then
            return
        end
        local act = State.current_activation
        if not act then
            return
        end
        -- (a): once per activation, checked BEFORE the player spends any picks.
        if act._soul_tethering_used then
            return
        end

        ---Basic Fallen cards currently in hand. Recomputed on demand: the
        ---entry can sit queued behind another on_activation_start raiser.
        ---@return string[]
        local function discardable_cards()
            local out = {}
            local pl = State.players[player_key]
            for _, card_name in ipairs((pl and pl.hand) or {}) do
                local card = CARD_DB and CARD_DB[card_name]
                if card and card.card_type == "unit" and card.rank == "basic" then
                    if EffectRegistry.card_has_subtype(card, "Fallen") then
                        table.insert(out, card_name)
                    end
                end
            end
            return out
        end

        ---Basic Fallen allies on the battlefield. Sorted: pairs() order is
        ---nondeterministic and the pick list must not shuffle between renders.
        ---@return string[]
        local function tether_targets()
            local out = {}
            for uid, u in pairs(State.units) do
                if u.owner == player_key then
                    local card = CARD_DB and CARD_DB[u.card_name]
                    if card and card.card_type == "unit" and card.rank == "basic" then
                        if EffectRegistry.card_has_subtype(card, "Fallen") then
                            table.insert(out, uid)
                        end
                    end
                end
            end
            table.sort(out)
            return out
        end

        ---Card-pick entries for a list of plain names (hand cards / skills):
        ---the panel shows `label` and resolves `{ card_name = name }`.
        ---@param names string[]
        ---@return table[]
        local function name_entries(names)
            local out = {}
            for _, n in ipairs(names) do
                table.insert(out, { label = n, name = n })
            end
            return out
        end

        ---Card-pick entries for unit ids -- unit ids ride in `name`, the
        ---readable card name in `label` (Dreadful Command / Liastrum
        ---Transmuter precedent).
        ---@param ids string[]
        ---@return table[]
        local function unit_entries(ids)
            local out = {}
            for _, uid in ipairs(ids) do
                local u = State.units[uid]
                table.insert(out, { label = (u and u.card_name) or uid, name = uid })
            end
            return out
        end

        ---The copyable abilities on a card, normalised to { name, level }.
        ---@param card_name string
        ---@return table[]
        local function skills_on(card_name)
            local out = {}
            local source_card = CARD_DB and CARD_DB[card_name]
            for _, sk in ipairs((source_card and source_card.skills) or {}) do
                local sn = type(sk) == "table" and sk.name or sk
                local lv = type(sk) == "table" and (sk.level or 1) or 1
                if sn then
                    table.insert(out, { name = sn, level = lv })
                end
            end
            return out
        end

        if #discardable_cards() == 0 or #tether_targets() == 0 then
            return
        end

        -- THE CHAIN-BACK. Exactly one call per trigger, on every path.
        -- Mirrors Relentless Surge's `finish` (legacies.lua:167): hand the
        -- seat over instead of re-prompting if the activation ended
        -- underneath us, otherwise re-raise the action prompt that
        -- _action_activate skipped on our account.
        --
        -- Raising over a live prompt is not an option: it would clobber the
        -- holder's decision and hot-seat them in and straight back out again
        -- (same conservatism as _resume_owning_flow above). But the pre-S24
        -- shape here was a plain `if State.pending_decision then return end`
        -- INSIDE the one-shot -- so a busy slot SPENT the latch on a no-op and
        -- the chain-back could never happen again. Since _action_activate
        -- skipped its own action_choose_action prompt precisely because this
        -- raiser left a decision up (phases.lua:367), `resume` is the ONLY
        -- thing that will ever re-prompt, and burning it kills the player's
        -- turn permanently. Measured: register Soul Tethering plus any
        -- later-priority on_activation_start raiser that takes the slot with a
        -- plain State.set_pending_decision (Everkeep Reliquary's shape). The
        -- displacement fires our on_refused -> resume() -> slot busy -> latch
        -- gone; the displacer then resolves and _prompt_action is called ZERO
        -- times.
        --
        -- So a busy slot DEFERS instead of consuming. The deferral rides the
        -- decision queue itself: an entry whose `revalidate` does the work and
        -- returns false is dropped without ever being shown (documented
        -- contract, State.enqueue_decision's doc block), and the drain only
        -- ever calls `revalidate` while `State.pending_decision == nil` (its
        -- while-loop condition, state.lua:843) -- so the retry is GUARANTEED to
        -- run with the slot free, which is exactly the precondition the old
        -- guard could only test for and give up on.
        --
        -- Why the deferred form cannot be lost:
        --   * it is never promoted, so it can never be displaced, and the
        --     same-pass rescue-loop guard (which keys on the promote-time
        --     `_drain_pass_id` stamp) can never drop it;
        --   * every path that frees the slot re-enters the drain --
        --     State.resolve_decision unconditionally, main.lua's unrenderable
        --     branch, set_pending_decision's and the drain's own failure
        --     branches -- and a slot that is never freed means the game is
        --     waiting on a live prompt anyway;
        --   * it sits at the TAIL of the queue, so any real decision already
        --     waiting still promotes first and the re-prompt lands last.
        --
        -- The one caller of `revalidate` that does NOT guarantee a free slot is
        -- set_pending_decision's rescue branch, which re-checks a DISPLACED
        -- entry while the displacer is already in the slot -- unreachable here,
        -- because that branch is gated on `rescue_on_clobber` and only a
        -- PROMOTED entry can be displaced. (State.enqueue_decision's
        -- auto-resolver branch also calls revalidate inline, but that hook is
        -- test-only and answers everything without ever filling the slot.)
        --
        -- 🔴 S71 (register D-22) -- ALL OF THE ABOVE IS THE SYNC ARM ONLY. When
        -- the emitter seeds `continuations` (Actions.begin_activation's async
        -- arm, which drains before Phases._action_activate's continuation
        -- raises the menu ONCE), the whole chain runs inside ONE queued thunk
        -- and `resume` is a one-shot of that thunk's done() -- no
        -- Phases._prompt_action, no hand-off, and no `soul_tethering_resume`
        -- deferral: done() only advances the drain, and the drain's terminal
        -- is the tail that reads the slot and the activation itself. In that
        -- arm the three "silent drop" revalidates below call resume() too: a
        -- silent drop would hang the drain, and the drain's tail hands off
        -- when it sees the ended activation. (Not the ONLY hand-off: an
        -- Overwatch kill during Surge's granted move hands off from
        -- Phases._resume_after_move and strands this drain -- benign, every
        -- later thunk targets the dead unit; review A, Stage 3.)
        local thunk_arm = type(data.continuations) == "table"

        local function resume_now()
            if Phases._handoff_if_activation_ended(player_key) then
                return
            end
            Phases._prompt_action()
        end

        local resume = nil
        if not thunk_arm then
            resume = _one_shot(function()
                if not State.pending_decision then
                    resume_now()
                    return
                end
                -- Somebody else owns the slot. Queue the chain-back behind them
                -- rather than dropping it. `callback` is a no-op purely so the
                -- entry is well-formed if it ever reaches a promote path it
                -- cannot (revalidate always returns false).
                State.enqueue_decision({
                    type = "soul_tethering_resume",
                    revalidate = function()
                        resume_now()
                        return false
                    end,
                    callback = function() end,
                })
            end)
        end

        ---A revalidate's drop on a dead (or already-spent) activation: SILENT on
        ---the sync arm (Relentless Surge's ruling, see step 3's note), but it
        ---must release the drain on the thunk arm.
        ---@return boolean false
        local function drop()
            if thunk_arm then
                resume()
            end
            return false
        end

        ---True while this trigger's activation is still the live one.
        local function activation_live()
            return State.current_activation == act and State.units[data.unit_id] ~= nil
        end

        ---Step 3: which ability to copy.
        local function prompt_skill(card_name, ally_id)
            local skills = skills_on(card_name)
            if #skills == 0 or not activation_live() then
                resume()
                return
            end
            local names = {}
            for _, sk in ipairs(skills) do
                table.insert(names, sk.name)
            end
            State.enqueue_decision({
                type = "soul_tethering_skill",
                player_key = player_key,
                context = {
                    card_name = card_name,
                    ally_id = ally_id,
                    skills = names,
                    entries = name_entries(names),
                },
                revalidate = function()
                    -- Dropped SILENTLY when the activation is gone: Relentless
                    -- Surge's ruling (its own revalidate, legacies.lua:~207).
                    -- Whatever ended the activation already ran its own
                    -- handoff, so resuming here too would advance the turn a
                    -- second time. The live-slot guard inside `resume` covers
                    -- the milder cases below, not this one. (S71: on the
                    -- thunk arm `drop` releases the drain -- see `drop`.)
                    if not activation_live() or act._soul_tethering_used then
                        return drop()
                    end
                    return true
                end,
                on_refused = function()
                    resume()
                end,
                callback = function(choice)
                    local skill_name = choice and (choice.skill_name or choice.card_name)
                    if not skill_name or not activation_live() or act._soul_tethering_used then
                        resume()
                        return
                    end
                    local source_skill = nil
                    for _, sk in ipairs(skills_on(card_name)) do
                        if sk.name == skill_name then
                            source_skill = sk
                            break
                        end
                    end
                    local ally = State.units[ally_id]
                    if not source_skill or not ally then
                        resume()
                        return
                    end
                    -- Everything below is the commit. The card leaves the hand
                    -- FIRST so a failure after this point cannot hand the
                    -- player a free skill.
                    act._soul_tethering_used = true
                    local discarded = Phases._discard_from_hand(player_key, card_name)
                    if not discarded then
                        -- The card left the hand between the pick and here.
                        act._soul_tethering_used = nil
                        resume()
                        return
                    end
                    -- (d): move the real card too.
                    if Bridge and Bridge.discard_hand_card_by_name then
                        guarded_bridge_call(
                            "[Soul Tethering] physical discard mirror failed for " .. player_key,
                            function()
                                Legacies._mirror_hand_discard(player_key, card_name, "Soul Tethering")
                            end,
                            {
                                source = "Soul Tethering",
                                card = card_name,
                                seat = player_key,
                                believed = "in the discard pile, not in the hand",
                            }
                        )
                    end

                    local sk_name = source_skill.name
                    local sk_level = source_skill.level or 1
                    local temp_source = ally_id .. ":soul_tether:" .. sk_name
                    -- A8: PROVENANCE, not a bare table.insert. grant_skill
                    -- stamps `granted_by = temp_source` on the unit.skills entry
                    -- (a marker that survives serialization, unlike the effect
                    -- entry) and registers the effect in one call.
                    --
                    -- The old shape had BOTH halves of the A8 defect: an
                    -- un-marked copy, and a cleanup that stripped by NAME, FIRST
                    -- MATCH. On an ally that already prints the copied skill,
                    -- "first match" is the NATIVE entry -- so the cleanup
                    -- destroyed the printed skill and left the temporary copy in
                    -- its place, permanently (unit.skills is serialized;
                    -- EffectRegistry._effects is not, so after a reload the
                    -- survivor is re-registered as if it were native). Copied
                    -- level higher = permanent buff, lower = permanent nerf.
                    EffectRegistry.grant_skill(ally_id, {
                        source_id = temp_source,
                        skill_name = sk_name,
                        level = sk_level,
                        source_type = "legacy",
                        owner = player_key,
                    })
                    glog(
                        "Soul Tethering: "
                            .. gseat(player_key)
                            .. " discards a card; "
                            .. gunit(ally_id)
                            .. " gains "
                            .. tostring(sk_name)
                            .. " "
                            .. tostring(sk_level)
                            .. " until the end of the activation"
                    )
                    -- Remove at activation end. S69 (D-23): the ungrant is a
                    -- RECORD now, not a bare closure -- see the "soul_tethering"
                    -- builder below this function. The grant came back from a
                    -- save (unit.skills + granted_by, rebuilt by
                    -- EffectRegistry.rehydrate_after_load) but the closure did
                    -- not, so a reload mid-activation made the copy PERMANENT.
                    -- The builder lists temp_source and registers the ungrant
                    -- under `temp_source .. ":cleanup"`, the pre-S69 ids.
                    Spells.arm_activation_effect("soul_tethering", {
                        target_id = ally_id,
                        temp_source = temp_source,
                        owner = player_key,
                    })
                    resume()
                end,
            })
        end

        ---Step 2: which ally receives the copied ability.
        local function prompt_ally(card_name)
            local allies = tether_targets()
            if #allies == 0 or not activation_live() then
                resume()
                return
            end
            State.enqueue_decision({
                type = "soul_tethering_ally",
                player_key = player_key,
                context = {
                    card_name = card_name,
                    allies = allies,
                    entries = unit_entries(allies),
                },
                revalidate = function(entry)
                    -- Silent drop on a dead activation -- see step 3's note.
                    if not activation_live() or act._soul_tethering_used then
                        return drop()
                    end
                    local fresh = tether_targets()
                    if #fresh == 0 then
                        -- Activation still live, so _action_activate's skipped
                        -- prompt is still owed to somebody. `resume` no-ops if
                        -- another raiser holds the slot.
                        resume()
                        return false
                    end
                    allies = fresh
                    entry.context.allies = fresh
                    entry.context.entries = unit_entries(fresh)
                    return true
                end,
                on_refused = function()
                    resume()
                end,
                callback = function(choice)
                    local ally_id = choice and (choice.ally_id or choice.card_name)
                    if not ally_id or not State.units[ally_id] then
                        resume()
                        return
                    end
                    local ok = false
                    for _, uid in ipairs(tether_targets()) do
                        if uid == ally_id then
                            ok = true
                            break
                        end
                    end
                    if not ok or not activation_live() then
                        resume()
                        return
                    end
                    prompt_skill(card_name, ally_id)
                end,
            })
        end

        -- Step 1: which basic Fallen card to discard.
        local function raise_step1()
            State.enqueue_decision({
                type = "soul_tethering",
                player_key = player_key,
                context = (function()
                    local cards = discardable_cards()
                    local allies = tether_targets()
                    return {
                        discardable = cards,
                        -- Kept for callers/specs that read the whole eligible set
                        -- off step 1; the ally PICK happens at step 2.
                        allies = allies,
                        entries = name_entries(cards),
                    }
                end)(),
                revalidate = function(entry)
                    -- Silent drop on a dead activation -- see step 3's note.
                    if not activation_live() or act._soul_tethering_used then
                        return drop()
                    end
                    local cards = discardable_cards()
                    local allies = tether_targets()
                    if #cards == 0 or #allies == 0 then
                        -- Activation still live, so _action_activate's skipped
                        -- prompt is still owed to somebody. `resume` no-ops if
                        -- another raiser holds the slot.
                        resume()
                        return false
                    end
                    entry.context.discardable = cards
                    entry.context.allies = allies
                    entry.context.entries = name_entries(cards)
                    return true
                end,
                on_refused = function()
                    resume()
                end,
                callback = function(choice)
                    local card_name = choice and choice.card_name
                    if not card_name or not activation_live() or act._soul_tethering_used then
                        resume()
                        return
                    end
                    local ok = false
                    for _, n in ipairs(discardable_cards()) do
                        if n == card_name then
                            ok = true
                            break
                        end
                    end
                    if not ok then
                        resume()
                        return
                    end
                    prompt_ally(card_name)
                end,
            })
        end

        if thunk_arm then
            -- S71: ONE queued thunk, so fire_ordered can capture and order it.
            -- Every gate above was measured at fire time; re-check them when
            -- the thunk runs -- an earlier trigger in the drain may have killed
            -- the activating unit (Decaying, Fumes) or emptied the hand.
            table.insert(data.continuations, function(done)
                resume = _one_shot(done)
                if
                    not activation_live()
                    or act._soul_tethering_used
                    or #discardable_cards() == 0
                    or #tether_targets() == 0
                then
                    resume()
                    return
                end
                raise_step1()
            end)
            return
        end
        raise_step1()
    end, {
        source_id = "legacy:soul_tethering:" .. player_key,
        owner = player_key,
        -- the order prompt's label (S71); without it the player reads the raw id
        description = "Soul Tethering",
        priority = 3,
    })
end
Legacies._handlers["Soul Tethering"] = Legacies._register_soul_tethering

-- S69 (D-23): Soul Tethering's "until end of activation" as an activation
-- effect RECORD (Spells.arm_activation_effect, spells.lua "S69 (D-23):
-- activation effects as State records"). data = { target_id = the ally,
-- temp_source = the grant's source id, owner = the legacy holder } -- plain
-- strings, no latch. Only the UNGRANT is the record's: the grant itself stays
-- on EffectRegistry.grant_skill, whose unit.skills entry (granted_by =
-- temp_source) is serialized and rebuilt by EffectRegistry.rehydrate_after_load.
--
-- Teardown at activation end is exactly the pre-S69 one, both ids included:
--   * `temp_source .. ":cleanup"` (the record's sid -- the base below keeps
--     the old id) runs the ungrant at priority 3, owned by the holder. The
--     ungrant drops the granted_by entry AND deregisters the effect, whose
--     EffectRegistry.deregister Events.off's temp_source;
--   * temp_source itself stays listed in Spells._activation_effects, so the
--     spells cleanup (priority 4) also Events.off's it -- redundant after the
--     ungrant, and it was before S69 too (a belt for an ungrant that found no
--     unit: the ally defeated mid-activation).
-- Guarded: spec/s45_ca56_spec.lua loads this file without effects.spells
-- (the build order, lua/_build_order.txt, puts spells first).
if Spells and Spells._effect_builders then
    ---@param temp_source string
    local function list_once(temp_source)
        for _, s in ipairs(Spells._activation_effects) do
            if s == temp_source then
                return
            end
        end
        table.insert(Spells._activation_effects, temp_source)
    end

    Spells._effect_base_sid["soul_tethering"] = function(d)
        return tostring(d.temp_source) .. ":cleanup"
    end

    Spells._effect_builders["soul_tethering"] = function(rec)
        local d = rec.data
        if type(d.target_id) ~= "string" or type(d.temp_source) ~= "string" then
            error("soul_tethering record without target_id / temp_source")
        end
        list_once(d.temp_source)
        Events.on("on_activation_end", function()
            EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
        end, {
            source_id = rec.sid,
            owner = d.owner,
            priority = 3,
        })
    end

    -- A record Spells.rehydrate_activation_effects DROPS (a save with no live
    -- activation, or the ally gone) must not leave the copy behind: unit.skills
    -- is serialized, so without this the copied skill is permanent.
    Spells._effect_abandon["soul_tethering"] = function(rec)
        local d = rec.data or {}
        if type(d.temp_source) ~= "string" then
            return
        end
        if type(d.target_id) == "string" then
            EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
        end
        for i = #Spells._activation_effects, 1, -1 do
            if Spells._activation_effects[i] == d.temp_source then
                table.remove(Spells._activation_effects, i)
            end
        end
    end
end

---The `granted_by` id Soul Tethering stamps (`<ally>:soul_tether:<skill>`,
---_register_soul_tethering's commit). Nothing else writes `:soul_tether:`.
local SOUL_TETHER_MARK = ":soul_tether:"

---S69 (D-23): settle a Soul Tethering grant a save carried WITHOUT a record --
---a save written before S69, where the ungrant was a bare closure that died
---with the VM, so the copy came back permanent. Called from
---`Flow.settle_logical` right after `Spells.rehydrate_activation_effects`, so a
---grant a record already owns (data.temp_source) is skipped. For each other
---unit.skills entry whose granted_by carries `:soul_tether:`:
---  * a live activation -> arm a record, so the copy ends with THIS activation
---    (it may be this activation's own copy; if it is an older one made
---    permanent by an earlier reload, it is gone at this activation's end
---    instead of never);
---  * no activation (or the arm failing) -> ungrant now.
---Idempotent: a second call finds the record the first one armed.
function Legacies.rehydrate_soul_tethering()
    local owned = {}
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        if type(rec) == "table" and rec.kind == "soul_tethering" and type(rec.data) == "table" then
            owned[tostring(rec.data.temp_source)] = true
        end
    end
    local ids = {}
    for uid, _ in pairs(State.units or {}) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local unit = State.units[uid]
        local found = {}
        for _, s in ipairs((type(unit) == "table" and unit.skills) or {}) do
            local by = type(s) == "table" and s.granted_by or nil
            if type(by) == "string" and string.find(by, SOUL_TETHER_MARK, 1, true) and not owned[by] then
                owned[by] = true
                table.insert(found, by)
            end
        end
        for _, temp_source in ipairs(found) do
            local rec = nil
            if State.current_activation ~= nil and Spells and Spells.arm_activation_effect then
                -- S69 ADJ-5: the HOLDER, as the live arm stamps it
                -- (player_key). The ally is "a basic Fallen ally you own",
                -- so the holder is its TRUE owner: an ally the opponent
                -- controls through Entrap the Mind reads `owner` = the
                -- controller. Legacies.rehydrate_entrap_the_mind runs first
                -- (Flow.settle_logical) and the marker survives whenever an
                -- activation is live -- the only case that arms here.
                rec = Spells.arm_activation_effect("soul_tethering", {
                    target_id = uid,
                    temp_source = temp_source,
                    owner = unit._entrapped_true_owner or unit.owner,
                })
            end
            if not rec then
                EffectRegistry.ungrant_skill(uid, temp_source)
            end
        end
    end
end

-- =========================================================
-- Batch 4: Complex Relics + Sub-Activation Mechanics
-- =========================================================

-- 19. Martyr's Vexillum: absorb damage for allies within 3"; Regen only while allies within 3"
function Legacies._register_martyrs_vexillum(player_key)
    -- Damage absorption: when ally within 3" takes damage, bearer may absorb it.
    -- Pushed as a continuation on payload.continuations so the prompt resolves
    -- BEFORE damage is actually applied (Combat.apply_damage drains the queue).
    -- Without this, the prompt would fire after damage already landed in TTS.
    Events.on("on_damage_about_to_be_dealt", function(payload)
        if not payload.continuations then
            -- Caller didn't opt into async damage; skip the prompt rather
            -- than queueing a continuation no one will drain.
            return
        end
        -- S198: Relentless damage "cannot be ... absorbed": no offer.
        if payload.relentless then
            return
        end
        -- game_rules §514/§526: absorbed damage cannot be absorbed again. A
        -- Rush of Salvation absorb (and its overflow) carries this marker
        -- (S55 review #1; same gate as the Protection skill handler).
        if payload.source_context and payload.source_context.absorbed then
            return
        end
        local target = State.units[payload.target_id]
        if not target or target.owner ~= player_key then
            return
        end
        for uid, u in pairs(State.units) do
            if uid ~= payload.target_id and u.owner == player_key and u.attachments then
                local has_vex = false
                for _, att in ipairs(u.attachments) do
                    if att == "Martyr's Vexillum" then
                        has_vex = true
                        break
                    end
                end
                -- No exhausted guard: Vexillum's absorb is a passive relic
                -- trigger, not a reaction tied to the bearer's action economy.
                --
                -- "allies within 3 inches" is rim-to-rim (G6). The old
                -- `Movement.distance(bearer.position, target.position) > 3` was
                -- centre-to-centre, so it under-reached by the two base radii;
                -- it also compared a TTS-unit distance against a raw inch count
                -- with no Movement.to_tts conversion, which only happens to
                -- agree while SCALE_FACTOR is 1.
                --
                -- S292 (CD.md, faults no pilot reported): a bearer at 0 health
                -- or beyond 3" is SKIPPED; it used to `return`, ending the whole
                -- handler, so a second bearer later in the walk was never asked.
                if has_vex and u.health > 0 and Movement.is_within(uid, payload.target_id, 3) then
                    local bearer_id = uid
                    table.insert(payload.continuations, function(done)
                        local finish = _one_shot(done)

                        ---Is there still a hit to absorb, and a bearer to
                        ---absorb it? Checked before the raise (an earlier
                        ---continuation -- e.g. a Protection skill on the same
                        ---bearer -- may have already absorbed all the damage)
                        ---and AGAIN from `revalidate`, because an enqueued
                        ---entry can sit in the queue across other decisions.
                        ---@return boolean
                        local function still_offerable()
                            local b = State.units[bearer_id]
                            return payload.amount > 0 and b ~= nil and b.health > 0
                        end

                        if not still_offerable() then
                            finish()
                            return
                        end
                        -- ENQUEUE, not a plain raise (G2 / G1). S24 Stage 8
                        -- adversarial pass, third instance of the same hole as
                        -- Andravon's Protection / Caldera's Fist above: the
                        -- on_refused below is only REACHABLE on the
                        -- displacement path for a `_queued` entry
                        -- (state.lua:332), and `_queued` is stamped by
                        -- enqueue_decision alone. Plain-raised, this prompt was
                        -- dropped on displacement with no chain-back at all, so
                        -- done() never ran and apply_damage's continuation
                        -- drain stalled silently (measured: on_complete count
                        -- 0, expected 1). No rescue_on_clobber -- the drain is
                        -- held open, so drop-and-refuse is the right reading.
                        State.enqueue_decision({
                            type = "damage_absorb",
                            player_key = player_key,
                            context = {
                                source_label = "Martyr's Vexillum",
                                bearer_id = bearer_id,
                                target_id = payload.target_id,
                                damage = payload.amount,
                                -- S236: the target's own reductions already taken off `damage`; the
                                -- absorb takes the figure before them (FAQ p34, as Protection does)
                                reduced_by = payload.reduced_by or 0,
                            },
                            revalidate = function(entry)
                                if not still_offerable() then
                                    -- G1: the drain's silent-drop path does NOT
                                    -- complete for us, so complete here.
                                    finish()
                                    return false
                                end
                                entry.context.damage = payload.amount
                                entry.context.reduced_by = payload.reduced_by or 0
                                return true
                            end,
                            -- 2026-08-03 second re-audit Item 1 Part B: same
                            -- defer-pattern contract as the Protection skill
                            -- handler (effects/templates.lua) -- done()
                            -- otherwise only lives inside callback below, so
                            -- a render failure with no on_refused stalls the
                            -- drain (c3 == 0). This raiser was found by
                            -- sweeping every continuation+set_pending_
                            -- decision shape in lua/, not in the audit's
                            -- named list. Mutually exclusive with callback,
                            -- so done() still fires exactly once.
                            on_refused = function()
                                finish()
                            end,
                            callback = function(choice)
                                local absorbed = false
                                local ok, err = pcall(function()
                                    local b = choice and choice.absorb and State.units[bearer_id]
                                    if b then
                                        absorbed = true
                                        -- S236 (owner's ruling 2026-12-10: the Protection answer,
                                        -- FAQ p34, on both points): the absorb takes the damage
                                        -- BEFORE the target's own reductions (`reduced_by`), capped
                                        -- at the bearer's health ("Damage exceeding this unit's
                                        -- health is dealt to the original target"), and the bearer
                                        -- suffers it after ITS own reductions (Templates.reduced_for:
                                        -- Resistance, Shielded, the Aegis aura). The overflow keeps
                                        -- the target's reductions. The same arithmetic as the
                                        -- Protection skill (effects/templates.lua).
                                        local target_reduction = payload.reduced_by or 0
                                        local unreduced = payload.amount + target_reduction
                                        local absorb = math.min(unreduced, b.health)
                                        local suffered = absorb
                                        if Templates and Templates.reduced_for then
                                            suffered = Templates.reduced_for(bearer_id, absorb)
                                        end
                                        local bearer_before = b.health
                                        b.health = math.max(0, b.health - suffered)
                                        -- S194: written here, not in Combat.apply_damage
                                        if GameLog and GameLog.absorb then
                                            pcall(
                                                GameLog.absorb,
                                                bearer_id,
                                                payload.target_id,
                                                suffered,
                                                bearer_before,
                                                b.health,
                                                "Martyr's Vexillum"
                                            )
                                        end
                                        local overflow = math.max(0, unreduced - absorb - target_reduction)
                                        payload.amount = overflow
                                        -- S126: an absorb counts as dealt (FAQ p24
                                        -- TRIAL OF STONE; apply_damage's tally).
                                        payload.absorbed_amount = (payload.absorbed_amount or 0) + suffered
                                        -- S125: absorbed (Divine Retribution reads it).
                                        payload.absorbed = true
                                        local obj = getObjectFromGUID(b.guid)
                                        if obj and suffered > 0 then
                                            HudCompat.modify_health(obj, -suffered)
                                        end
                                        if b.health <= 0 then
                                            Events.fire("on_lethal_damage", {
                                                target_id = bearer_id,
                                                amount = suffered,
                                                context = { source = "vexillum_redirect" },
                                            })
                                        end
                                    end
                                end)
                                if not ok and printToAll then
                                    printToAll(
                                        "[Martyr's Vexillum] absorb failed: " .. tostring(err),
                                        { r = 1, g = 0.4, b = 0.4 }
                                    )
                                end
                                if not absorbed then
                                    finish()
                                    return
                                end
                                -- S110: a bearer the absorb took to 0 is DEFEATED
                                -- (relic dropped as a husk, mastery paid) BEFORE
                                -- the overflow lands -- the Protection skill's
                                -- shared path, Combat.settle_absorber_defeat.
                                -- Owner ruling 2026-12-24: a bearer that dies absorbing counts for Cleave
                                -- as a Protection absorber does (FAQ p35 CLEAVE + PROTECTION: nearby the
                                -- attacker gives it, not nearby gives none), measured before the body
                                -- leaves; the same flags the Protection handler writes (effects/templates.lua).
                                local psc = payload.source_context
                                if Templates and Templates.absorber_fell_nearby(payload, bearer_id) then
                                    if payload.source == "attack" and type(psc) == "table" then
                                        psc.protection_defeated_nearby = true
                                    end
                                    if type(payload.swing_note) == "table" then
                                        payload.swing_note.absorber_fell_nearby = true
                                    end
                                end
                                local sok, serr =
                                    pcall(Combat.settle_absorber_defeat, bearer_id, payload.source_unit_id, finish)
                                if not sok then
                                    if printToAll then
                                        printToAll(
                                            "[Martyr's Vexillum] defeat failed: " .. tostring(serr),
                                            { r = 1, g = 0.4, b = 0.4 }
                                        )
                                    end
                                    finish()
                                end
                            end,
                        })
                    end)
                    return
                end
            end
        end
    end, {
        source_id = "legacy:martyrs_vexillum:" .. player_key,
        owner = player_key,
        priority = 2,
        relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
    })

    -- The Regeneration half is not registered here: the relic grants the
    -- bearer Regeneration 2 (CARD_DB skills), and Legacies.vexillum_regen_off
    -- below gates it in the skill's own handler (effects/templates.lua).
end

---Martyr's Vexillum: "Regeneration skill is active only when other allies are
---within 3 inches of the unit." Owner's reading, 2026-12-12 (player report): the
---BEARER regenerates, and only while another ally its seat owns is within 3"
---(rim to rim, Movement.is_within). Before that day the engine healed the other
---allies near the bearer and never the bearer. True when `unit_id` bears the
---relic and no such ally is near: its Regeneration does nothing and is not
---queued as a trigger (no order prompt for it).
---Only the Regeneration the relic itself grants is gated: see
---Legacies.is_vexillum_source and Templates' Regeneration winner.
---@param unit_id string
---@return boolean
function Legacies.vexillum_regen_off(unit_id)
    local bearer = State.units and State.units[unit_id]
    if not bearer then
        return false
    end
    local has_vex = false
    for _, att in ipairs(bearer.attachments or {}) do
        if att == "Martyr's Vexillum" then
            has_vex = true
            break
        end
    end
    if not has_vex then
        return false
    end
    for uid, u in pairs(State.units) do
        if
            uid ~= unit_id
            and u.owner == bearer.owner
            and not u._defeating
            and (u.health or 0) > 0
            and Movement
            and Movement.is_within
            and Movement.is_within(unit_id, uid, 3)
        then
            return false
        end
    end
    return true
end
---Is `source_id` an effect the Martyr's Vexillum attachment granted (its
---Regeneration)? An attachment's effects carry the attachment's name in their
---source id (EffectRegistry.equip_attachment's id prefix).
---@param source_id string|nil
---@return boolean
function Legacies.is_vexillum_source(source_id)
    return type(source_id) == "string" and source_id:find("Martyr's Vexillum", 1, true) ~= nil
end

Legacies._handlers["Martyr's Vexillum"] = Legacies._register_martyrs_vexillum

-- 20. Everkeep Reliquary: handled as an ACTIVE relic — see
-- ActiveRelics.get_available + Phases._prompt_relic_swap. Intentionally NOT
-- registered as a Legacy handler.

-- 21. Tempest Scepter: on ranged attack, resolve a fresh ranged attack against
-- every unit (ally or enemy, per FAQ — indiscriminate friendly fire) whose
-- base sits on the attacker→target line segment. Each path unit gets its own
-- die roll, ACC/DEF check, and damage. Phase 2H-37 rewrite uses line-segment
-- intersection instead of the old bounding-circle + LoS heuristic so units
-- "off to the side" no longer get pulled in.
function Legacies._register_tempest_scepter(player_key)
    -- Phase 2H-37 diagnostic: logs at each gate so we can see why path attacks
    -- don't surface in TTS. Tempest is verified, so these are gated off behind
    -- Config.DEBUG_BEACONS (config.lua) rather than deleted — flip the flag and
    -- rebuild to get the trace back for the next live walk.
    local function dbg(msg)
        if Config.DEBUG_BEACONS and printToAll then
            printToAll("[tempest:" .. player_key .. "] " .. msg, { r = 1, g = 0.7, b = 0.2 })
        end
    end
    if Config.DEBUG_BEACONS and printToAll then
        printToAll("[tempest] handler registered for " .. player_key, { r = 0.6, g = 0.9, b = 1 })
    end

    -- Perpendicular tolerance for "on the line" — a unit's center within this
    -- distance of the segment counts as struck. Defaults to one base radius
    -- (0.75" for most standees) but accepts per-unit override via Bridge.
    local function path_radius(unit)
        return Movement.base_radius_of(unit)
    end

    -- Positions arrive in both forms (map {x=,y=,z=} from save/JSON, array
    -- {x,y,z} from TTS getPosition). Mirror Movement._get_xz.
    local function xz(pos)
        if pos.x then
            return pos.x, pos.z
        end
        return pos[1], pos[3]
    end

    -- S357 (step 13 M28): where the main shot's target stood when the shot was
    -- scored, per attacker. on_attack_resolved fires AFTER the attack's defeat,
    -- so a target the main shot killed is no longer in State.units there; the
    -- line of sight was still traced to it (FAQ p31: the extras trigger "after
    -- checking if the target is valid"; owner: they happen if the main attack
    -- happens). on_attack_result fires at every on_attack_resolved emitter
    -- (actions.lua's four, skills.lua's skill attack), after the roll and
    -- before the damage, with the target still on the board. Read only when
    -- the target is gone, so a surviving target's line is unchanged.
    local shot_end = {}
    Events.on("on_attack_result", function(payload)
        if not (payload and payload.attack_type == "ranged" and payload.attacker_id) then
            return
        end
        local tu = payload.target_id and State.units[payload.target_id]
        if tu and tu.position then
            local px, pz = xz(tu.position)
            shot_end[payload.attacker_id] = { target_id = payload.target_id, position = { x = px, y = 0, z = pz } }
        else
            shot_end[payload.attacker_id] = nil
        end
    end, {
        -- its own source id: "legacy:tempest_scepter:<seat>" names the one trigger
        -- (s69 counts it); this is bookkeeping, armed with it by the same
        -- (seat, relic) de-dupe (EffectRegistry._ensure_relic_legacies).
        source_id = "legacy:tempest_scepter_shot:" .. player_key,
        owner = player_key,
        priority = 3,
    })

    Events.on("on_attack_resolved", function(data)
        local snap = shot_end[data.attacker_id]
        shot_end[data.attacker_id] = nil
        dbg("on_attack_resolved attacker=" .. tostring(data.attacker_id) .. " type=" .. tostring(data.attack_type))
        if data.attack_type ~= "ranged" then
            dbg("not a ranged attack — skip")
            return
        end
        local attacker = State.units[data.attacker_id]
        if not attacker then
            dbg("attacker not in State.units")
            return
        end
        if attacker.owner ~= player_key then
            dbg("attacker owner=" .. tostring(attacker.owner) .. " != " .. player_key .. " — skip")
            return
        end
        if not attacker.attachments then
            dbg("attacker has no attachments")
            return
        end
        local has_scepter = false
        for _, att in ipairs(attacker.attachments) do
            if att == "Tempest Scepter" then
                has_scepter = true
                break
            end
        end
        if not has_scepter then
            dbg("attacker does not carry Tempest Scepter; attachments=" .. table.concat(attacker.attachments, ","))
            return
        end
        local target = State.units[data.target_id]
        if not target and snap and snap.target_id == data.target_id then
            -- S357: the main shot defeated its target; trace the line to where it stood.
            target = { position = snap.position }
            dbg("target defeated by the shot; line traced to its position at the shot")
        end
        if not target then
            dbg("target not in State.units")
            return
        end
        -- S126: a Shifting Winds redirect keeps the line on the DECLARED target.
        -- July 2026 FAQ p33, SHIFTING WINDS + TEMPEST SCEPTER: "Which unit is
        -- used to determine where LoS is traced through for this attack
        -- sequence? A: Unit B." [the declared target] ... "would unit D be
        -- attacked ... since when LoS was traced to unit B, it went through unit
        -- D ...? A: Yes." ... "unit A would attack exclusively units C and D?
        -- A: Yes." -- so B itself is never on the path list.
        local declared_id = data.redirected_from
        if declared_id and State.units[declared_id] then
            target = State.units[declared_id]
        else
            declared_id = nil
        end

        -- Project each candidate onto the attacker→target segment. Include
        -- any unit (ally OR enemy, per FAQ) whose foot-of-perpendicular lies
        -- within the segment AND whose perpendicular distance is within
        -- tolerance. Skip the attacker and the original target.
        local ax, az = xz(attacker.position)
        local tx, tz = xz(target.position)
        if not ax or not tx then
            dbg("attacker or target position unreadable")
            return
        end
        local dx, dz = tx - ax, tz - az
        local seg_len_sq = dx * dx + dz * dz
        if seg_len_sq <= 0 then
            dbg("attacker and target are coincident")
            return
        end

        local path_targets = {}
        local total_candidates = 0
        for uid, u in pairs(State.units) do
            if uid ~= data.attacker_id and uid ~= data.target_id and uid ~= declared_id and u.position then
                total_candidates = total_candidates + 1
                local ux, uz = xz(u.position)
                if ux and uz then
                    local t = ((ux - ax) * dx + (uz - az) * dz) / seg_len_sq
                    if t > 0 and t < 1 then
                        local fx = ax + t * dx
                        local fz = az + t * dz
                        local px, pz = ux - fx, uz - fz
                        local perp = math.sqrt(px * px + pz * pz)
                        local r = path_radius(u)
                        dbg(
                            string.format(
                                "candidate %s t=%.2f perp=%.2f radius=%.2f -> %s",
                                tostring(uid),
                                t,
                                perp,
                                r,
                                (perp <= r) and "ON-LINE" or "off-line"
                            )
                        )
                        if perp <= r then
                            table.insert(path_targets, { uid = uid, t = t })
                        end
                    end
                end
            end
        end
        dbg("scanned " .. total_candidates .. " candidates, " .. #path_targets .. " on the line")

        if #path_targets == 0 then
            return
        end
        -- S259 review: the path is attacked in order ALONG THE LINE, the unit
        -- nearest the bearer first (`t`, the fraction of the segment), ties by
        -- unit id -- never in `pairs(State.units)` hash order. A path attack can
        -- draw an answer that defeats the bearer (Retribution, Divine
        -- Retribution, Counterattack), and then the rest of the path is not
        -- attacked, so the order decides who is. The agent view's
        -- AB.tempest_line (lua/agent_view.lua) lists the line in the same order.
        table.sort(path_targets, function(p, q)
            if p.t ~= q.t then
                return p.t < q.t
            end
            return p.uid < q.uid
        end)
        for i = 1, #path_targets do
            path_targets[i] = path_targets[i].uid
        end

        local attacker_id = data.attacker_id
        local function path_drain(done)
            local function resolve_next(index)
                if index > #path_targets then
                    dbg("path attacks complete")
                    done()
                    return
                end
                local path_uid = path_targets[index]
                if not (State.units[path_uid] and State.units[attacker_id]) then
                    resolve_next(index + 1)
                    return
                end
                dbg("declaring path attack " .. index .. "/" .. #path_targets .. " vs " .. path_uid)
                -- S258 (owner, 2026-12-16: "any attack is an attack"): "it resolves a free
                -- ranged attack against EACH unit" -- one attack per path unit, so each opens
                -- the defender's windows: declared (Rush of Salvation; Shifting Winds, as it is
                -- ranged -- the redirect moves THIS path attack, range not re-checked), after
                -- the roll (Brewing Fate, Fortune's Favor) and on a hit (Disembody).
                Actions.attack_declared_then(attacker_id, path_uid, "ranged", function(tid, absorber_id)
                    if not (State.units[tid] and State.units[attacker_id]) then
                        resolve_next(index + 1)
                        return
                    end
                    local atk_unit = State.units[attacker_id]
                    local path_unit = State.units[tid]
                    dbg("rolling path attack " .. index .. "/" .. #path_targets .. " vs " .. tid)
                    -- S76: each path attack is an attack the bearer performs
                    -- (PN-4) -- its Penance, immediately before that d20.
                    Combat.penance_then(attacker_id, tid, "ranged", function()
                        -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after
                        -- each path roll (the bearer's seat). Removed by it: that
                        -- path attack is not scored; the path goes on.
                        Combat.roll_die(
                            player_key,
                            Actions.roll_windows_then(
                                attacker_id,
                                tid,
                                "ranged",
                                "Tempest Scepter attack",
                                function(die_value, acc_bonus)
                                    -- S194: the roll line says what it is
                                    local ropts = { log_tag = "Tempest Scepter" }
                                    if acc_bonus ~= 0 then
                                        ropts.acc_bonus = acc_bonus
                                    end
                                    local result = Combat.resolve_attack(attacker_id, tid, "ranged", die_value, ropts)
                                    -- S117 (play-test O): each free attack is an attack and
                                    -- prints its line like every other one (only the d20
                                    -- roll line was printed, so a path ally losing 6 health
                                    -- read as unexplained). Log only.
                                    if Combat.announce_attack then
                                        Combat.announce_attack(attacker_id, tid, result, "Tempest Scepter")
                                    end

                                    -- One-shot guarded: this tail is reached from INSIDE
                                    -- apply_damage's continuation drain whenever a reaction
                                    -- resolves inline (Persist calls done() straight away on
                                    -- non-lethal damage), so a throw anywhere downstream is
                                    -- swallowed by that drain's pcall and the drain re-advances
                                    -- — which would call resolve_next TWICE for this index and
                                    -- roll the rest of the path a second time. Mirrors
                                    -- combat.lua's `applied` (:435) / `tail_ran` (:493).
                                    local tail_ran = false
                                    local function _post_damage()
                                        if tail_ran then
                                            return
                                        end
                                        tail_ran = true
                                        -- S75 F2: each path attack is a ranged attack the bearer
                                        -- resolves -> on_attack_outcome (Repelled pushes,
                                        -- Mockery reads a graze), after the damage and any
                                        -- defeat. NOT on_attack_resolved (an unruled emitter
                                        -- conversion -- it would also re-trigger this Scepter).
                                        -- S146 R3 (owner ruling 2026-11-17): the path unit's
                                        -- Counterattack / Riposte answers this attack (an
                                        -- enemy within its melee reach), before the next path
                                        -- attack rolls.
                                        local function answer_then_next()
                                            if Templates and Templates.answer_card_attack then
                                                Templates.answer_card_attack(attacker_id, tid, result, function()
                                                    resolve_next(index + 1)
                                                end)
                                            else
                                                resolve_next(index + 1)
                                            end
                                        end
                                        local function outcome_then_next()
                                            Combat.fire_attack_outcome(attacker_id, tid, "ranged", result, false)
                                            -- S288 (December 2026 FAQ p50, TEMPEST SCEPTER + RECOIL): each path
                                            -- attack triggers the bearer's Recoil, after its outcome and before the
                                            -- path unit's Counterattack / Riposte answer. A Recoil that defeats the
                                            -- bearer ends the path (resolve_next's "attacker gone" skip).
                                            if Templates and Templates.tempest_recoil_then then
                                                Templates.tempest_recoil_then(attacker_id, answer_then_next)
                                            else
                                                answer_then_next()
                                            end
                                        end
                                        if State.units[tid] and Combat.check_defeat(tid) then
                                            -- Thread resolve_next through the defeat so a Death-Throes
                                            -- path target opening a neighbor's Persist resolves before
                                            -- the next path attack rolls (single decision slot).
                                            Combat.process_defeat(tid, attacker_id, outcome_then_next)
                                        else
                                            outcome_then_next()
                                        end
                                    end

                                    -- Each path unit gets its OWN resolved ranged attack, one at
                                    -- a time — a sequence of single-target attacks, NOT splash,
                                    -- so the "area damage stays bare" ruling does not apply and
                                    -- the reaction window before damage must be live. apply_damage
                                    -- seeds payload.continuations ONLY when an on_complete is
                                    -- supplied (`async_ok = on_complete ~= nil`, combat.lua:397),
                                    -- and that table is the channel Persist / Protection /
                                    -- Distract defer on; the 3-arg form left it nil, so a path
                                    -- unit's reactive save SILENTLY never fired. The defeat half
                                    -- below was already threaded through resolve_next — this
                                    -- moves the whole tail behind the damage so the per-target
                                    -- sequencing still holds: resolve_next fires exactly once per
                                    -- target, after that target's reaction resolves.
                                    --
                                    -- S103: source_context carries the attack result, the
                                    -- shape every attack emitter passes (actions.lua,
                                    -- skills.lua's _apply_skill_attack_damage). Without it
                                    -- Phasing ("whenever a graze is scored against this
                                    -- unit") and Distract ("a hit would be scored") never
                                    -- saw this attack.
                                    -- S259 (owner ruling 2026-12-17, "it's a regular attack"):
                                    -- `source = "attack"` (was "relic"), so every reader of
                                    -- attack damage reads a path attack as any ranged attack:
                                    -- Retribution / Echo of Sarstan (the path unit's seat),
                                    -- Divine Retribution on a full prevention, Caldera's Fist,
                                    -- Spell Immunity's bonus question, Hit and Run. With the
                                    -- shape Actions.perform_attack's ranged arm passes:
                                    -- `attack_type` (Caldera's Fist recomputes POW by it), and
                                    -- `no_attack_resolved` -- a path attack fires no
                                    -- on_attack_resolved (see _post_damage), so Hit and Run
                                    -- must not count its kill on `result._hr_kills` (read
                                    -- only in that drain) but offer the move after the
                                    -- defeat, as for Divine Retribution's attack (S176).
                                    -- S258: the hit window (Disembody) first; then the damage,
                                    -- a Rush of Salvation absorber taking all of it.
                                    Actions.hit_scored_then(attacker_id, tid, "ranged", result, nil, function()
                                        if not State.units[tid] then
                                            resolve_next(index + 1)
                                            return
                                        end
                                        Actions.apply_attack_damage(attacker_id, tid, absorber_id, result, {
                                            source = "attack",
                                            source_unit_id = attacker_id,
                                            source_context = {
                                                attack_result = result.result_type,
                                                attack = result,
                                                attack_type = "ranged",
                                                no_attack_resolved = true,
                                            },
                                        }, function()
                                            _post_damage()
                                        end)
                                    end)
                                end,
                                function()
                                    resolve_next(index + 1)
                                end
                            ),
                            {
                                reason = "tempest_scepter",
                                attack_type = "ranged",
                                attacker_card = atk_unit and atk_unit.card_name or attacker_id,
                                target_card = path_unit and path_unit.card_name or tid,
                                -- 2026-08-04 sweep Item 2: path_drain's done() is
                                -- reachable ONLY from inside this die_roll callback. A
                                -- render failure must advance the drain (skip this path
                                -- target -- no roll happened, so no attack happened)
                                -- rather than stall it, and must never fabricate a die
                                -- result for a real attack.
                                on_refused = function()
                                    resolve_next(index + 1)
                                end,
                            }
                        )
                    end, function()
                        -- S76 FM-5: the bearer's own Penance defeated it -- this path
                        -- attack never rolls, and resolve_next's "attacker gone"
                        -- skip ends the rest of the drain.
                        resolve_next(index + 1)
                    end)
                end)
            end
            resolve_next(1)
        end

        -- Queue path attacks as a CONTINUATION on the attack event when the
        -- caller supports async chaining (Actions.perform_attack /
        -- Actions.use_fang both populate data.continuations = {}). The caller
        -- drains continuations sequentially AFTER post-hit retaliators, so
        -- Tempest's dice and Counterattack's dice don't fight over the single
        -- State.pending_decision slot. When the event is fired directly (e.g.
        -- spec harness, or a future caller that hasn't been wired), fall back
        -- to inline drain — works for sync-mocked dice; in TTS it would race
        -- with retaliators, so all in-game attack paths MUST set
        -- attack_event.continuations = {}.
        if data.continuations then
            table.insert(data.continuations, path_drain)
        else
            path_drain(function() end)
        end
    end, {
        source_id = "legacy:tempest_scepter:" .. player_key,
        owner = player_key,
        description = "Tempest Scepter",
        priority = 3,
    })
end
Legacies._handlers["Tempest Scepter"] = Legacies._register_tempest_scepter

-- Re-entrancy guard for Last Wail's sub-activation. Actions._saved_activation
-- is a SINGLE global slot -- a Last Wail opened while another is still live
-- (the dying spirit's own granted action defeats a SECOND Spirit ally, on
-- either side) would stomp it. This flag is module-level (not per-player)
-- because the slot it protects is global too.
Legacies._last_wail_active = false

-- 22. Last Wail: Spirit ally defeated -> may perform an action up to 2 AP
-- before removal. Card text is "may", so the confirm prompt (Yes/No) MUST
-- come first, with NOTHING mutated until Yes: the pre-Phase-C handler
-- restored 1 HP and opened a sub-activation BEFORE prompting, so a refusal
-- stranded current_activation on a 1-HP spirit forever. See the G2
-- continuation shape used by Death's Whisper / Call the Fallen / Liastrum
-- Transmuter above -- this is the same shape, wired to on_lethal_damage's
-- continuations channel (combat.lua:516-552) instead of on_unit_defeated's.
---Is `unit` a Spirit ally `player_key` owns (Last Wail's subject)?
---S268: "a Spirit ally you OWN" -- a unit held through Entrap the Mind is its
---true owner's (`_entrapped_true_owner`), never the controller's. The lethal
---door used to read the owner after Entrap's priority-0 restore; a defeat
---without damage (Price of Devotion's sacrifice) has no restore, so both doors
---read the true owner here.
---@param unit table|nil
---@param player_key string
---@return boolean
local function _last_wail_spirit(unit, player_key)
    if not unit or (unit._entrapped_true_owner or unit.owner) ~= player_key then
        return false
    end
    -- Spirit test (G5): `subtypes` is the real field -- `faction` never
    -- contains "Spirit" (Fallen/Spirit are subtypes, not factions, so
    -- string.find(card.faction, "Spirit") was always false). Keep the
    -- unit.spirit_type fallback (set by Umberland Lantern).
    local is_spirit = EffectRegistry.card_has_subtype(unit.card_name, "Spirit")
    if not is_spirit and unit.spirit_type then
        is_spirit = true
    end
    return is_spirit == true
end

-- S266 (triage #8): TWO DOORS, ONE OFFER PER DEFEAT. The legacy reads
-- "Whenever a Spirit ally you own is defeated", whatever defeated it:
--   * on_lethal_damage (below) -- a damage kill whose caller can wait (the
--     attack paths): offered before the HUD sync and the caller's defeat,
--     exactly as before S266;
--   * on_before_defeat (Combat.offer_before_defeat, at the start of
--     Combat.process_defeat's async arm and of Gift of Flesh) -- every other
--     defeat: Pact of Demise, Gift of Flesh, Somber Surrender's sacrifice (a
--     bare health write, so on_lethal_damage never fires), and any damage kill
--     whose apply_damage was synchronous but whose defeat can wait.
-- `unit._last_wail_offered` (saved with the unit) marks an offer made for the
-- defeat now under way, and both doors honour it alike: the lethal door sets
-- it, so the defeat that follows is not asked again; a reload's sweep (flow.lua
-- `_sweep`, an ordinary defeat) is not asked again either (S68 Q5: a trigger
-- raised and lost is skipped). S268: its lifetime is that defeat's. Every live
-- path from an offer ends in the unit's removal (decline, the action's end, or
-- a death during it); the one way the mark outlived its defeat was a reload
-- with the offer (or the action) pending on a unit defeated STANDING (Pact of
-- Demise, Gift of Flesh), which left it alive and marked. The reload's sweep
-- now finishes that defeat (flow.lua `_sweep`), so no living unit keeps it.
function Legacies._register_last_wail(player_key)
    Events.on("on_lethal_damage", function(data)
        local unit = State.units[data.target_id]
        if not _last_wail_spirit(unit, player_key) then
            return
        end

        -- Re-entrancy guard: a Last Wail sub-activation is already live (this
        -- SAME call stack, via the dying spirit's own granted action killing
        -- a second Spirit ally). Decline silently -- never touch
        -- data.continuations, so the live sub-activation is undisturbed.
        if Legacies._last_wail_active then
            return
        end
        -- S266: already offered for this defeat (a second lethal hit before it).
        if unit._last_wail_offered then
            return
        end

        -- Fix round 1, Finding 3: data.continuations is nil whenever the
        -- killer used the 3-arg SYNCHRONOUS Combat.apply_damage form --
        -- Hazardous terrain (terrain.lua:574,576: apply_damage then
        -- check_defeat/process_defeat in the SAME synchronous tick), DoT
        -- ticks, skill/granted-attack damage, swift-spell damage. Raising
        -- the confirm prompt anyway would still show a real, clickable
        -- decision, but the caller has already removed the unit before a
        -- live player could possibly answer it -- a real TTS button click
        -- cannot preempt currently-executing Lua. That produces a dangling
        -- prompt where Yes silently no-ops (the callback's own
        -- State.units[spirit_id] re-fetch guard finds nothing once the
        -- caller's process_defeat has run). This is the SAME "Stage-1
        -- coverage boundary" Persist / Protection / Distract already
        -- document and accept for this identical gap
        -- (effects/templates.lua:820-828: "mirrors Protection / Distract" --
        -- `if not payload.continuations then return end`). Closing it for
        -- every caller needs the on_move_resolved / on_activation_start
        -- deferral protocol terrain.lua:561-569 already names as the
        -- prerequisite; out of scope for this task -- decline instead of
        -- racing.
        if not data.continuations then
            return
        end

        unit._last_wail_offered = true
        -- S290: the killer as the defeat will name it (the hit's source unit)
        local ctx = type(data.context) == "table" and data.context or {}
        table.insert(
            data.continuations,
            Legacies._last_wail_run(player_key, data.target_id, unit.card_name, ctx.source_unit_id)
        )
    end, {
        source_id = "legacy:last_wail:" .. player_key,
        owner = player_key,
        -- Fires after Entrap the Mind's restore (priority 0) on the
        -- on_lethal_damage chain. Since S220 an Everlasting Heart carrier is
        -- defeated normally (Combat.process_defeat), so a Spirit carrier is
        -- offered Last Wail like any Spirit before its card returns to hand.
        -- Persist is not part of this chain: it resolves earlier on the
        -- on_damage_about_to_be_dealt pipeline and, on "Yes", keeps the
        -- bearer at 1 HP so on_lethal_damage never fires.
        priority = 2,
    })

    -- S266: the second door -- every defeat the lethal door did not offer.
    Events.on("on_before_defeat", function(data)
        local unit = State.units[data.unit_id]
        if not _last_wail_spirit(unit, player_key) then
            return
        end
        if Legacies._last_wail_active then
            return
        end
        -- S268: the same guard as the lethal door (the mark's lifetime is one
        -- defeat; see the block above).
        if unit._last_wail_offered then
            return
        end
        unit._last_wail_offered = true
        table.insert(
            data.continuations,
            Legacies._last_wail_run(player_key, data.unit_id, unit.card_name, data.killer_id)
        )
    end, {
        source_id = "legacy:last_wail:" .. player_key,
        owner = player_key,
        priority = 2,
    })
end

---S266: Last Wail's offer and the spirit's action, as one `function(done)`
---continuation (the G2 shape) for either door. `done` runs once the player
---declines, or once the spirit's action ends (its health then 0 when the door
---found it at 0 -- a damage kill -- so the caller's defeat goes on).
---S290: `killer_id` (the unit the defeat will name, nil for none) is read by
---the order question of December 2026 FAQ p51 (Legacies.liastrum_before_last_wail):
---when the initiative seat's Liastrum Transmuter is also triggered by this
---defeat, that seat chooses which resolves first; its offer first runs it here,
---before the Last Wail offer, and marks the Spirit so the defeat does not offer
---it again.
---@param player_key string
---@param spirit_id string
---@param card_name string
---@param killer_id string|nil
---@return fun(done: fun())
function Legacies._last_wail_run(player_key, spirit_id, card_name, killer_id)
    local function run(done)
        local done_called = false
        local function done_once()
            if done_called then
                return
            end
            done_called = true
            done()
        end

        local lt = Legacies.liastrum_before_last_wail(spirit_id, player_key, killer_id)
        if lt and Combat and Combat.ask_defeat_effect_order then
            Combat.ask_defeat_effect_order({
                seat = lt.seat,
                unit_id = spirit_id,
                card_name = card_name,
                own_effect = "Liastrum Transmuter",
                other_effect = "Last Wail",
            }, function(first)
                if first ~= lt.seat then
                    Legacies._offer_last_wail(player_key, spirit_id, card_name, done_once)
                    return
                end
                local su = State.units[spirit_id]
                if su then
                    su._liastrum_offered = lt.seat
                end
                lt.run(function()
                    Legacies._offer_last_wail(player_key, spirit_id, card_name, done_once)
                end)
            end)
            return
        end
        Legacies._offer_last_wail(player_key, spirit_id, card_name, done_once)
    end
    return run
end

---S266 / S290: Last Wail's offer and the spirit's action (the body of
---Legacies._last_wail_run's continuation); `done_once` runs once, when the
---player declines or the action ends.
---@param player_key string
---@param spirit_id string
---@param card_name string
---@param done_once fun()
function Legacies._offer_last_wail(player_key, spirit_id, card_name, done_once)
    do
        State.enqueue_decision({
            type = "last_wail",
            player_key = player_key,
            context = { unit_id = spirit_id, card_name = card_name, ap = 2 },
            -- The spirit could vanish between enqueue and promotion (an
            -- earlier continuation on this same lethal hit resolves
            -- first and removes it some other way). G1 forbids
            -- stranding a queued entry: if this drops the entry, it
            -- must be the one calling done() for it.
            revalidate = function(_entry)
                if not State.units[spirit_id] then
                    done_once()
                    return false
                end
                return true
            end,
            on_refused = function()
                done_once()
            end,
            callback = function(choice)
                if not choice or choice.last_wail ~= true then
                    -- No -- nothing was ever mutated; the death proceeds.
                    done_once()
                    return
                end

                local spirit_unit = State.units[spirit_id]
                -- S266: a second offer promoted while another Last Wail is
                -- live (two defeats queued at once) cannot open a second
                -- sub-activation over the single saved slot: it lapses.
                if not spirit_unit or Legacies._last_wail_active then
                    done_once()
                    return
                end

                Legacies._last_wail_active = true

                -- S268: a Spirit still held through Entrap the Mind (defeated
                -- without damage, so Entrap's on_lethal_damage restore never
                -- ran) goes back to its owner before it acts for them -- the
                -- lethal door's order (that restore fires first, priority 0).
                -- Budget zeroed first, as Legacies.restore_entrap_on_abandon does.
                if spirit_unit._entrapped_true_owner == player_key and spirit_unit.owner ~= player_key then
                    local slot = Legacies._entrap_restores[spirit_id]
                    if slot then
                        if type(slot.entry) == "table" then
                            slot.entry.ap_budget = 0
                        end
                        slot.restore("defeated")
                    else
                        Events.off("legacy:entrap_the_mind:" .. spirit_id)
                        Legacies._arm_entrap_restore(spirit_unit.owner, spirit_id, player_key, {})("defeated")
                    end
                end

                -- Fix round 1, Finding 1: snapshot who owns the
                -- ABOUT-TO-BE-SAVED activation BEFORE begin_sub_activation
                -- overwrites State.current_activation into
                -- Actions._saved_activation. finish() needs this because
                -- the saved activation's OWN unit can die DURING the
                -- sub-activation (the spirit's parting shot kills its own
                -- attacker) -- at that moment State.current_activation
                -- names the SPIRIT, not the saved unit, so combat.lua's
                -- _finalize_defeat comparison
                -- (current_activation.unit_id == unit_id) never matches
                -- and never runs its own "record last_player" bookkeeping
                -- for the saved unit. finish() has to pick that up itself
                -- when it detects the saved unit is gone (below).
                -- S312 (triage6 R9): a Spirit defeated inside a Spirit Master attack (a Retribution reflect) acts
                -- with its OWN abilities and stats: the master's loan was for that one attack, not this action.
                if EffectRegistry and EffectRegistry.end_spirit_master_loan then
                    EffectRegistry.end_spirit_master_loan(spirit_id)
                end

                local pre_activation = State.current_activation
                local pre_activation_owner = nil
                if pre_activation and pre_activation.unit_id then
                    local pre_unit = State.units[pre_activation.unit_id]
                    pre_activation_owner = pre_unit and pre_unit.owner
                end

                -- Restore 1 HP so the unit can act, then hand it a 2 AP
                -- sub-activation. begin_sub_activation saves whatever
                -- State.current_activation currently is (including nil,
                -- if the spirit died outside anyone's activation) into
                -- Actions._saved_activation.
                -- S266: only a unit at 0 (a damage kill) is lifted to 1; a
                -- unit defeated standing (Pact of Demise, Gift of Flesh)
                -- acts at the health it has.
                local was_down = (tonumber(spirit_unit.health) or 0) <= 0
                if was_down then
                    spirit_unit.health = 1
                    -- S194: a health write outside Combat.apply_damage. The return
                    -- to 0 in `finish` below is followed by the defeat's own line.
                    glog("Last Wail: " .. tostring(card_name) .. " acts once more at 1 health (up to 2 AP)")
                else
                    glog("Last Wail: " .. tostring(card_name) .. " acts once more before it is removed (up to 2 AP)")
                end
                local began = Actions.begin_sub_activation(spirit_id, 2, { controlled_by = player_key })
                if not began then
                    -- Unit vanished in this same synchronous frame
                    -- (should not happen -- just checked above) --
                    -- bail without leaving the re-entrancy flag stuck.
                    Legacies._last_wail_active = false
                    done_once()
                    return
                end

                table.insert(State.current_activation.granted_actions, {
                    unit_id = spirit_id,
                    action = "ap_action",
                    ap_budget = 2,
                    -- S133: read by APSkills.grant_refusal (FAQ IHRENIV: an
                    -- ability that costs AP may be used through Last Wail).
                    last_wail = true,
                    -- S151 (owner ruling 2026-11-20, game_rules.md 6.7):
                    -- "an action that costs up to 2 AP" includes a charge
                    -- and a shift. ONE action, like Unstoppable Rush.
                    allow_charge = true,
                    allow_shift = true,
                })
                local entry = State.current_activation.granted_actions[#State.current_activation.granted_actions]

                -- S289 (December 2026 FAQ p26, IHRENIV: "Can a unit perform a move
                -- or charge that provokes retaliation while resolving Last Wail? A:
                -- Yes. Follow-up Question: Does damage suffered from retaliation
                -- while a unit is resolving Last Wail cause that unit to be defeated
                -- a second time? A: No."; owner: the action continues -- the Spirit
                -- finishes its move or charge and its attack). While the action
                -- lasts, retaliation damage (free hits, Counterattack, Riposte:
                -- `source_context.retaliation`) cannot take the Spirit below 1
                -- health, so it is not defeated again and its own attack is judged
                -- alive (Combat.attacker_fallen). Diehard's floor, priority 5.
                local floor_sid = "legacy:last_wail_floor:" .. tostring(spirit_id)
                Events.on("on_damage_about_to_be_dealt", function(payload)
                    local sc = payload and payload.source_context
                    if payload.target_id ~= spirit_id or not (type(sc) == "table" and sc.retaliation) then
                        return
                    end
                    local su = State.units[spirit_id]
                    if not su then
                        return
                    end
                    local most = math.max(0, (tonumber(su.health) or 0) - 1)
                    if (tonumber(payload.amount) or 0) > most then
                        payload.amount = most
                        local line = "Last Wail: "
                            .. tostring(card_name)
                            .. " is not defeated again by the retaliation; its action goes on"
                        if printToAll then
                            printToAll(line, { r = 0.8, g = 0.8, b = 1 })
                        end
                        glog(line)
                    end
                end, { source_id = floor_sid, priority = 5 })

                local finished = false
                local function finish()
                    if finished then
                        return
                    end
                    finished = true
                    Events.off(floor_sid)

                    -- Actions.end_sub_activation() early-returns false
                    -- (doing NOTHING) when Actions._saved_activation is
                    -- nil -- exactly what happens here when the spirit
                    -- died outside anyone's activation. Restore
                    -- unconditionally rather than trusting that
                    -- helper's truthiness, or the sub-activation stays
                    -- live on current_activation forever.
                    local saved = Actions._saved_activation
                    Actions._saved_activation = nil

                    if saved and saved.unit_id and State.units[saved.unit_id] then
                        State.current_activation = saved
                    else
                        -- Fix round 1, Finding 1: the saved activation's
                        -- own unit died WHILE the sub-activation was live
                        -- (e.g. the spirit's parting shot killed its own
                        -- attacker). Restoring it verbatim would leave a
                        -- PHANTOM activation on State.current_activation:
                        -- Phases._prompt_action early-returns silently
                        -- because State.units[saved.unit_id] is nil, and
                        -- every tail that only checks `if
                        -- State.current_activation then` (e.g.
                        -- Phases._action_attack) sees it as still truthy
                        -- and never falls into its "activation ended,
                        -- hand off via _action_after_activation" branch --
                        -- freezing the UI on a turn nobody can resume.
                        -- Clear it instead, mirroring what combat.lua's
                        -- _finalize_defeat would have done had
                        -- current_activation still pointed at this unit
                        -- the moment it died.
                        State.current_activation = nil
                        if saved and State.activation_order and pre_activation_owner then
                            State.activation_order.last_player = pre_activation_owner
                        end
                        -- S69 ADJ-7: the parent's activation ended here
                        -- without on_activation_end -- end what it
                        -- started exactly as State.end_activation_if_active
                        -- does: its activation-scoped records, and the
                        -- control Entrap the Mind gave it. Nil-guarded:
                        -- a spec can load this file without spells'
                        -- abandon (and before S69's fix B it did not exist).
                        if Spells and Spells.abandon_activation_effects then
                            Spells.abandon_activation_effects()
                        end
                        Legacies.restore_entrap_on_abandon()
                    end

                    -- Health back to 0 so the caller's own
                    -- check_defeat/process_defeat (run after this
                    -- decision's done() resumes the on_lethal_damage
                    -- drain) processes the death normally.
                    -- S266: a unit defeated standing keeps its health; its
                    -- defeat goes on all the same.
                    local su = State.units[spirit_id]
                    if su and was_down then
                        su.health = 0
                    end

                    Legacies._last_wail_active = false
                    done_once()
                end

                -- _run_granted_ap_action (phases.lua) already provides
                -- the full sub-activation UI (attack-target buttons,
                -- drag-to-move, the affordable-skills panel, an End
                -- button) and treats the grant as ONE action whose cost
                -- fits the budget -- exactly "an action that costs up
                -- to 2 AP". Routing the spirit's parting shot through
                -- the same execute_granted_ap_action path Unstoppable
                -- Rush uses (rather than a hand-rolled attack) is what
                -- lets the normal post-hit chain (on_attack_resolved,
                -- defeat processing) apply to it uniformly.
                Phases._run_granted_ap_action(entry, finish)
            end,
        })
    end
end
Legacies._handlers["Last Wail"] = Legacies._register_last_wail

-- S121: THE JULY 2026 ERRATUM TEXT (July 2026 FAQ p5 Errata ENTRAP THE MIND:
-- "Clarified that the spell does not create a separate activation.", carried in
-- December). Until S288 data/card_database.json held the pre-erratum text and
-- this file replaced CARD_DB's at load; since S288 the data itself carries the
-- erratum (lua/cards.lua is generated from it), so nothing is replaced here and
-- the constant only names the text (spec/s121_july_rules_spec.lua).
-- (December 2026 card text, as printed: "2AP"; the stored text follows it, s288)
Legacies.ENTRAP_THE_MIND_ERRATUM_TEXT = "Choose a non-Seeker enemy to control. You may have that unit use up to "
    .. "2AP to perform actions or use its abilities as if it were its own activation and it is an ally while "
    .. "using its actions and abilities. Then, return that unit to its owner's control."

-- 23. Entrap the Mind (errata text above). Channel spell; resolver dispatched
--     from Spells._resolvers["entrap_the_mind"] (spells.lua:2581).
--
--     S24 Stage 8 -- REBUILT ONTO THE SHARED GRANTED-AP MACHINERY. The old
--     implementation was a bespoke `entrap_the_mind` pending_decision that no
--     UI could render, whose callback hand-rolled ONE attack or ONE teleport.
--     Everything below replaces it; the decision type is gone.
--
--     Why the grant, and not a bespoke prompt (survey gotchas B/C/D/E):
--       * Phases._run_granted_ap_action already IS "use up to 2 AP as if it
--         were its own activation": attack-target buttons, drag-to-move, the
--         affordable-skills panel and an End button, looping until the budget
--         is spent. The old callback ignored the 2 AP entirely (one action,
--         then over), never offered the unit's skills, and executed the move
--         as a RAW `target.position = choice.position` write -- no Movement
--         validation, no SPD/terrain check, no engagement free hit, no
--         on_move_resolved, no standee sync.
--       * Its attack goes through Actions.execute_granted_ap_action, which
--         uses the 4-arg Combat.apply_damage. The old code used the 3-arg
--         form, so `payload.continuations` was nil and the victim's
--         Persist / Protection / Distract SILENTLY never fired.
--       * roll_die there already carries an on_refused that refunds the grant
--         and beacons (actions.lua:1525). Stage 1's bespoke on_refused on this
--         path is therefore not duplicated -- it is INHERITED, from the one
--         place every other granted attack already gets it.
--       * Actions.roll_die is asynchronous in production. The old
--         `Actions.end_sub_activation()` sat OUTSIDE the die callback, so the
--         sub-activation was torn down BEFORE the attack resolved; its spec
--         only passed because Combat._die_override makes roll_die synchronous.
--
--     NO SUB-ACTIVATION AT ALL -- this is the fix for gotcha (A), and it is
--     stronger than the one the survey proposes. Actions._saved_activation is
--     a SINGLE slot: begin_sub_activation stores nil into it when nothing was
--     active, end_sub_activation then refuses to restore (actions.lua:2096)
--     and the engine is left permanently controlling the opponent's unit; and
--     an Entrap nested inside a Last Wail sub-activation (or vice versa)
--     clobbers the outer save forever. Patching end_sub_activation to restore
--     unconditionally -- which is what Last Wail does, because a dead spirit
--     genuinely has no activation to run under -- would fix the first half
--     only. Entrap is a CHANNEL: Spells.play_spell dereferences
--     State.current_activation unconditionally before any resolver runs
--     (spells.lua:2820-2827), so there is ALWAYS a live activation here and
--     the grant can simply live on it, exactly like Battle Cry / Adrenaline
--     Rush. Nothing is saved, so nothing can fail to be restored.
--     (phases.lua:3269-3271 states the contract this relies on: the granted-AP
--     flow never reassigns current_activation; the budget lives in the entry.)
--
--     "TREAT IT AS AN ALLY" IS IMPLEMENTED AS AN OWNER FLIP, and it is load-
--     bearing, not cosmetic. Everything the shared machinery does is keyed off
--     unit.owner: _get_valid_attack_targets paints `target.owner ~= unit.owner`
--     (so without the flip the entrapped unit would be aimed at the CASTER's
--     own army, the exact opposite of the card), Combat.validate_melee_attack
--     refuses friendly fire (so it could not strike its former allies at all),
--     Combat.roll_die(unit.owner) decides who rolls, and -- worst --
--     _run_granted_ap_action raises its prompt with `player_key = ally.owner`
--     (phases.lua:3723), which without the flip hot-seats the OPPONENT in to
--     choose what their own unit does. The flip makes all four correct at
--     once.
--
--     RESTORING CONTROL. Two guards, both under one source_id:
--       * on_lethal_damage (priority 0 since S53 / R-S53-6 -- strictly before
--         every priority-1 handler; see the comment at the registration; the
--         Everlasting Heart handler it once had to precede is gone since S220,
--         its card destination is decided in process_defeat from the restored
--         owner). Combat.process_defeat snapshots
--         `unit.owner` at entry (combat.lua:726) and routes the card, the
--         mastery, the husk and the standee off that snapshot -- so a
--         retaliation / Hazardous / Death-Throes kill DURING the controlled
--         action would permanently file the opponent's unit into the caster's
--         discard. on_lethal_damage fires from inside Combat.apply_damage
--         BEFORE any defeat processing (combat.lua:531), which is the last
--         moment the owner can still be put back.
--       * on_activation_end (priority 4), also registered in
--         Spells._activation_effects so it is torn down with everything else.
--
--     S121: CLOSED. spells.lua's resolver now passes its resolver_done as
--     `on_done` (the July 2026 erratum: "... it is an ally while using its
--     actions and abilities. Then, return that unit to its owner's control."),
--     so the paragraph below describes only a replay without resolver_done.
--
--     KNOWN LIMITATION, NAMED (the twin of Group A's emitter blocker): with
--     `on_done` nil -- the only way spells.lua called this before S121 -- control is
--     handed back at ACTIVATION END rather than the instant the granted action
--     finishes, so for the remainder of the caster's activation the entrapped
--     unit still reads as theirs (their own units cannot target it, engagement
--     treats it as friendly). It cannot be closed from this file: the spell
--     tail (Phases._action_spell's on_spell_done) is what
--     drives the grant, and it always ends in Phases._prompt_action() -- so a
--     prompt raised from inside the resolver is clobbered one statement later.
--     THE FIX IS ONE LINE IN spells.lua, and this function is already written
--     for it:
--         _resolvers["entrap_the_mind"] = function(_def, targets, pk, done)
--             return Legacies.resolve_entrap_the_mind(pk, targets[1], done) == true
--         end
--     Spells.play_spell's dispatcher (spells.lua:2915-2919) treats a `true`
--     return as "async, the resolver will call resolver_done itself", which is
--     exactly the channel needed. Pass on_done and this function drives the
--     grant itself and restores control the moment it completes -- see the
--     branch at the bottom.
---@param player_key string Casting player
---@param target_id string The enemy to control
---@param on_done? fun() Optional CPS continuation (see the block comment). When
---supplied, this function drives the 2 AP itself and calls on_done once control
---has been handed back; when nil, the grant is left for the spell tail's own
---Phases._drain_granted_actions and control returns at activation end.
---@return boolean started
function Legacies.resolve_entrap_the_mind(player_key, target_id, on_done)
    local target = State.units[target_id]
    if not target then
        return false
    end
    -- Verify non-Seeker
    local card = CARD_DB and CARD_DB[target.card_name]
    if card and card.card_type == "seeker" then
        return false
    end
    -- "choose a non-Seeker ENEMY". Spells.DEFINITIONS gates this with
    -- target_filter = "enemies", but a scripted / AI caller can reach here
    -- directly, and flipping a unit's owner to the value it already has would
    -- leave restore_control unable to tell controlled from not-controlled.
    if target.owner == player_key then
        return false
    end
    local act = State.current_activation
    if not act then
        -- Unreachable through play_spell (see the block comment); refuse
        -- loudly rather than inventing a sub-activation to hang the grant on.
        if printToAll then
            printToAll(
                "[Entrap the Mind] no activation is in progress -- the controlled unit has nothing to act inside.",
                { 1, 0.7, 0.4 }
            )
        end
        return false
    end

    local true_owner = target.owner

    -- The granted_actions entry, declared up front so restore_control can end
    -- the control window by zeroing its budget (see the on_lethal_damage
    -- handler in Legacies._arm_entrap_restore).
    -- S86 (owner ruling): "up to 2 AP to perform actions" is a budget, not one
    -- action -- `ap_balance` keeps the grant open until both AP are spent.
    -- S151 (owner ruling 2026-11-20, game_rules.md 6.7): the actions include a
    -- charge and a shift, each 2 AP of the balance -- so only as the first one.
    local entry = {
        unit_id = target_id,
        action = "ap_action",
        ap_budget = 2,
        ap_balance = true,
        allow_charge = true,
        allow_shift = true,
        -- S288 (December 2026 FAQ p44, ENTRAP THE MIND + RING OF TIME): Spell Recall from the controlled enemy's
        -- Ring of Time may be used within the 2 AP (APSkills.grant_refusal reads this flag).
        entrap = true,
    }

    target.owner = player_key
    -- S53 / R-S53-7: remember who REALLY owns the unit while `owner` reads as
    -- the caster. `true_owner` above is a local and nothing outside this
    -- function could see it; Caldera's Fist ("a unit you own") reads this field
    -- to refuse the controlled enemy's items, and a reload re-arms the restore
    -- from it (Legacies.rehydrate_entrap_the_mind). Cleared in restore_control.
    target._entrapped_true_owner = true_owner
    Legacies._reseat_unit_effects(target_id, player_key)
    if Engagement and Engagement.update then
        Engagement.update()
    end

    local restore_control = Legacies._arm_entrap_restore(player_key, target_id, true_owner, entry)

    act.granted_actions = act.granted_actions or {}
    table.insert(act.granted_actions, entry)

    if not on_done then
        -- Today's path. Raise NOTHING here: the spell tail's own
        -- _drain_granted_actions (Phases._action_spell's tail) picks this entry up and
        -- drives it, which is the only clobber-free ordering available while
        -- the resolver is synchronous.
        return true
    end

    -- Async path. `skipped` keeps _drain_granted_actions off an entry we are
    -- driving ourselves (it filters on `not consumed and not skipped`) while
    -- leaving it findable by Actions.execute_granted_ap_action, which filters
    -- `consumed` and `closed` (S50 V13) but never `skipped`. Never set
    -- `closed` here; only Phases._run_granted_ap_action's closers may.
    entry.skipped = true
    local done_once = _one_shot(function()
        restore_control("control returned")
        on_done()
    end)
    Phases._run_granted_ap_action(entry, done_once)
    return true
end

---S69: move every effect of `unit_id` to `seat` -- the EffectRegistry entry's
---`owner` and the `owner` of each Events handler registered under its source
---id -- and re-arm its bare attachment handlers (Trapjaw Chain), which stamp
---the bearer's seat at arm time, and arm its relics' seat-wide Legacies
---handlers for `seat` (S69 ADJ-4, EffectRegistry._ensure_relic_legacies). Entrap the Mind's flip and restore call it:
---`register_unit_skills` stamps `owner = unit.owner` at REGISTRATION, and that
---owner is the S66 G3 seat bucket (events.lua `_bucket`) and the seat a
---concurrent-trigger prompt is routed to, while templates read `effect.owner`
---as "the bearer's side" at fire time. Without it a controlled unit's effects
---stayed under the true owner live, but came back under the CASTER from a
---reload mid-control (rehydrate_after_load re-registers from unit.owner) and
---stayed there after the restore.
---
---In place, deliberately NOT deregister_unit + register_unit_skills: a
---deregister of a Max Health effect clamps `health` to the lowered maximum
---(EffectRegistry._sync_max_health), and the re-register then ADDS the bonus
---back -- a damaged unit with Max Health would gain HP on every flip.
---@param unit_id string
---@param seat string
function Legacies._reseat_unit_effects(unit_id, seat)
    for _, sid in ipairs(EffectRegistry._by_unit[unit_id] or {}) do
        local eff = EffectRegistry._effects[sid]
        if eff then
            eff.owner = seat
        end
        -- S69 ADJ-12: through the bus's own writer (copy-on-write), never an
        -- in-place edit of its entries from here.
        Events.set_owner(sid, seat)
    end
    if EffectRegistry._rearm_attachment_handlers then
        EffectRegistry._rearm_attachment_handlers(unit_id)
    end
    -- S69 ADJ-4: the relic-keyed Legacies handlers (Tempest Scepter,
    -- Martyr's Vexillum; Everlasting Heart has none since S220) are seat-wide and gate on the
    -- bearer's owner at fire time -- arm the new seat's if it has none. The
    -- old seat's stays (its other bearers; inert for this unit).
    if EffectRegistry._ensure_relic_legacies then
        EffectRegistry._ensure_relic_legacies(unit_id)
    end
end

---Arm Entrap the Mind's two restore listeners for `target_id` and return the
---restore function. Shared by the resolver and by the reload re-arm
---(`Legacies.rehydrate_entrap_the_mind`): the listeners are closures, so they
---die with the VM while the flip (`owner`) and its marker
---(`_entrapped_true_owner`) are State and come back with the save.
---@param player_key string the controlling seat (the caster)
---@param target_id string the controlled unit
---@param true_owner string the seat that really owns it
---@param entry table the unit's `ap_action` grant entry; its budget is zeroed
---when the unit takes lethal damage
---@return fun(reason: string) restore_control idempotent
function Legacies._arm_entrap_restore(player_key, target_id, true_owner, entry)
    local restore_source = "legacy:entrap_the_mind:" .. target_id
    local u0 = State.units[target_id]
    local display_name = (u0 and u0.card_name) or target_id

    local restored = false
    local slot = nil
    ---Hand the unit back to its owner. Idempotent, and identity-guarded so a
    ---late fire can never steal a unit that some other effect has since taken.
    ---@param reason string
    local function restore_control(reason)
        if restored then
            return
        end
        restored = true
        Events.off(restore_source)
        if slot ~= nil and Legacies._entrap_restores[target_id] == slot then
            Legacies._entrap_restores[target_id] = nil
        end
        local u = State.units[target_id]
        if u and u.owner == player_key then
            u.owner = true_owner
            Legacies._reseat_unit_effects(target_id, true_owner)
            if Engagement and Engagement.update then
                Engagement.update()
            end
        end
        -- R-S53-7: drop the true-owner marker the flip set -- only OUR marker,
        -- so a later effect that re-marked the unit is not clobbered.
        if u and u._entrapped_true_owner == true_owner then
            u._entrapped_true_owner = nil
        end
        if printToAll then
            printToAll(
                "[Entrap the Mind] " .. tostring(display_name) .. " returns to its owner (" .. reason .. ").",
                { 0.8, 0.8, 1 }
            )
        end
    end

    Events.on("on_lethal_damage", function(payload)
        if payload and payload.target_id == target_id then
            -- Zero the budget as well as restoring the owner. This fires
            -- whenever the controlled unit's health reaches 0 -- which does
            -- NOT always mean it dies: Last Wail can pull it
            -- back to 1. Control has to end either way, because the owner is
            -- already back and _run_granted_ap_action's next round would
            -- otherwise raise its prompt with `player_key = ally.owner`, i.e.
            -- hand the remaining AP to the OPPONENT. `step()` terminates on
            -- `(entry.ap_budget or 0) <= 0` (Phases._run_granted_ap_action).
            entry.ap_budget = 0
            restore_control("took lethal damage while controlled")
        end
    end, {
        source_id = restore_source,
        -- ⚠️ ORDERING DEPENDENCY (R-S53-6): priority 0, STRICTLY below every
        -- priority-1 on_lethal_damage handler (Events.fire sorts ascending by
        -- priority; a tie is decided by an unstable table.sort). It was set for
        -- the Everlasting Heart's old priority-1 handler, which read
        -- `unit.owner`; since S220 the Heart is decided in
        -- Combat.process_defeat, after this restore, from the true owner. Keep
        -- it at 0: any lethal-damage handler that reads the owner must see the
        -- true one.
        priority = 0,
    })
    Events.on("on_activation_end", function()
        restore_control("activation ended")
    end, {
        source_id = restore_source,
        priority = 4,
    })
    local listed = false
    for _, s in ipairs(Spells._activation_effects) do
        if s == restore_source then
            listed = true
            break
        end
    end
    if not listed then
        table.insert(Spells._activation_effects, restore_source)
    end
    -- S69 (owner ruling on the adjudication's "got wrong 8"): reachable by
    -- Legacies.restore_entrap_on_abandon, for the routes that end the
    -- caster's activation without on_activation_end. A re-arm replaces it.
    slot = { restore = restore_control, entry = entry }
    Legacies._entrap_restores[target_id] = slot
    return restore_control
end

---The live restore of each controlled unit, by unit id ({restore, entry}),
---set by Legacies._arm_entrap_restore and cleared by its restore. VM-only:
---a reload re-arms it (Legacies.rehydrate_entrap_the_mind).
Legacies._entrap_restores = Legacies._entrap_restores or {}

---S69 (owner ruling, adjudication "got wrong 8"): hand every unit Entrap the
---Mind controls back to its true owner NOW. For the routes that end the
---caster's activation WITHOUT `on_activation_end` -- State.end_activation_if_active
---(the active unit defeated: a retaliation kill, a spell that kills its own
---caster) and Last Wail's finish() when the parent died during the spirit's
---sub-activation. Before this, control stayed flipped into the NEXT
---activation, until that one's end; a reload in the gap already returned it
---at once (rehydrate_entrap_the_mind), so live and reload now agree.
---
---Synchronous, and safe inside a resolver for the same reason the lethal path
---is (on_lethal_damage in _arm_entrap_restore): the grant's budget is zeroed
---BEFORE the owner flips back, so if the controlled unit's granted action is
---mid-resolution, Phases._run_granted_ap_action's next step() terminates on
---`ap_budget <= 0` instead of raising its prompt for `ally.owner` -- the
---OPPONENT -- with the remaining AP. Each restore goes through the existing
---idempotent restore_control (offs both listeners, re-seats the unit's
---effects, clears the marker). A marker with no live restore (module state
---lost) is re-armed and restored at once, as the reload does with no entry.
---Idempotent; a unit without the marker is never touched.
function Legacies.restore_entrap_on_abandon()
    local ids = {}
    for uid, u in pairs(State.units or {}) do
        if type(u) == "table" and type(u._entrapped_true_owner) == "string" then
            table.insert(ids, uid)
        end
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local slot = Legacies._entrap_restores[uid]
        if slot then
            if type(slot.entry) == "table" then
                slot.entry.ap_budget = 0
            end
            slot.restore("activation ended")
        else
            Events.off("legacy:entrap_the_mind:" .. uid)
            Legacies._arm_entrap_restore(u.owner, uid, u._entrapped_true_owner, {})("activation ended")
        end
    end
end

---S68 R2 (owner ruling D1): re-arm Entrap the Mind after a reload. Called from
---`Flow.settle_logical` in the load frame, after the handlers are rebuilt.
---
---The flip and its marker come back with the save; the restore listeners do
---not -- without this, control was never returned. For each unit still
---carrying `_entrapped_true_owner`: if the live activation holds its
---`ap_action` grant (open, or already spent -- control lasts the activation),
---the restore is re-armed against that entry, so the activation's end or
---lethal damage hands it back exactly as before the save. With no activation,
---no such entry, or a game already decided, control returns now.
---Idempotent: a re-arm first drops any listener a previous call registered.
function Legacies.rehydrate_entrap_the_mind()
    local ids = {}
    for uid, u in pairs(State.units or {}) do
        if type(u) == "table" and type(u._entrapped_true_owner) == "string" then
            table.insert(ids, uid)
        end
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local act = State.current_activation
        local entry = nil
        if type(act) == "table" and State.game_result == nil then
            for _, ga in ipairs(act.granted_actions or {}) do
                if type(ga) == "table" and ga.unit_id == uid and ga.action == "ap_action" then
                    entry = ga
                end
            end
        end
        Events.off("legacy:entrap_the_mind:" .. uid)
        local restore_control = Legacies._arm_entrap_restore(u.owner, uid, u._entrapped_true_owner, entry or {})
        if not entry then
            restore_control("reload")
        end
    end
end

-- =========================================================
-- S207 (Nar'Tak stage 10): Guise of the Videre
-- =========================================================
-- "Stone's Dominance: Once per activation, whenever an attack of an ally you
-- own deals 5+ damage, gain 1 echo. Once per activation, whenever an attack of
-- an ally you own deals 8+ damage, you may draw a card."
-- "Bloodboil: Once per enemy activation, whenever an opponent plays a spell,
-- you may discard a card. If you do, an ally you own performs a melee attack
-- against the active enemy."
-- Builder's rulings: docs/decisions.md, Nar'Tak stage 10.

local GUISE_OF_THE_VIDERE = "Guise of the Videre"

---Does `uid` belong to `pk` -- an ally `pk` OWNS (an Entrapped enemy `pk`
---controls is not one: bot.lua's ownership reading)?
---@param uid string|nil
---@param pk string
---@return boolean
function Legacies.owns_unit(uid, pk)
    local u = uid and State.units[uid]
    return u ~= nil and u.owner == pk and (u._entrapped_true_owner == nil or u._entrapped_true_owner == pk)
end

---Does seat `pk`'s legacy (State._legacy_effects, serialized) carry `skill`?
---@param pk string
---@param skill string
---@return boolean
function Legacies.seat_has_legacy_skill(pk, skill)
    for _, l in ipairs((State._legacy_effects and State._legacy_effects[pk]) or {}) do
        if l == skill then
            return true
        end
        local cd = CARD_DB and CARD_DB[l]
        for _, s in ipairs((cd and cd.skills) or {}) do
            if s.name == skill then
                return true
            end
        end
    end
    return false
end

-- ---------------------------------------------------------
-- Stone's Dominance
-- ---------------------------------------------------------

Legacies.STONES_DOMINANCE_ECHO_AT = 5
Legacies.STONES_DOMINANCE_DRAW_AT = 8

---The latch table of seat `pk` for activation record `act` (nil: the one in
---progress): the activation record's (serialized with it, cleared with it), or
--- -- for an attack made outside any activation (`act` false: an
---end-of-activation granted move's free hit or Overwatch shot) -- the seat's
---own, cleared when the next activation starts. Review fix F1: the check passes
---the activation the attack was MADE in (Combat.note_attack_dealt's stamp), so a
---record that has since ended (the attacker killed by a retaliation drained
---first) still holds that activation's latch. S276 (owner ruling 2026-12-21: "the Last
---Wail action is an action, not an activation"): the Last Wail sub-activation
---shares the `stones_dominance` table of the activation it happens in
---(Actions.share_with_outer), as it shares `protection_uses` (and, in the
---Spirit's own activation, `skill_usage`).
---@param pk string
---@param act table|false|nil
---@return table|nil latch { echo = true?, draw = true? }
function Legacies.stones_dominance_latch(pk, act)
    if act == nil then
        act = State.current_activation
    end
    if act then
        act.stones_dominance = act.stones_dominance or {}
        act.stones_dominance[pk] = act.stones_dominance[pk] or {}
        return act.stones_dominance[pk]
    end
    local p = State.players[pk]
    if not p then
        return nil
    end
    p.stones_dominance_idle = p.stones_dominance_idle or {}
    return p.stones_dominance_idle
end

---Was the attack in `data` made by an ally `pk` owns? The attacker read live,
---else as Combat.note_attack_dealt stamped it while it was on the table.
local function _stones_attacker_owned(data, pk)
    local aid = data.attacker_id
    if aid and State.units[aid] then
        return Legacies.owns_unit(aid, pk)
    end
    local r = data.result
    return type(r) == "table"
        and r.dealt_by_owner == pk
        and (r.dealt_by_true_owner == nil or r.dealt_by_true_owner == pk)
end

---The draw half: "you may draw a card". Raised once the echo half has paid.
---An empty deck: no offer, the half stays unused. An undriven bot seat: the
---automatic decline. A declined draw does not use the half up.
local function _stones_offer_draw(pk, latch, dealt)
    local p = State.players[pk]
    if not p then
        return
    end
    if #(p.deck or {}) == 0 then
        if printToAll then
            printToAll("[Stone's Dominance] deck is empty -- no card to draw", { r = 1, g = 0.8, b = 0.4 })
        end
        return
    end
    if State.bot_undriven and State.bot_undriven(pk) then
        return
    end
    -- Review fix F4: the latch is the stamped activation's (F1), so the offer
    -- stays good after that activation ended (a retaliation killed the active
    -- unit while the offer waited in the queue): an earned draw is not lost.
    local function live()
        local pl = State.players[pk]
        return not latch.draw and pl ~= nil and #(pl.deck or {}) > 0
    end
    Templates.ability_choice({
        player_key = pk,
        source = "Stone's Dominance",
        card_name = GUISE_OF_THE_VIDERE,
        title = "Stone's Dominance: draw a card?",
        text = "An attack of your ally dealt " .. tostring(dealt) .. " damage (8+): you may draw a card.",
        options = {
            { key = "draw", label = "Draw a card" },
            { key = "decline", label = "Decline", decline = true },
        },
        default = "decline",
        data = { dealt = dealt, deck = #p.deck },
        rescue_on_clobber = true,
        live = live,
        on_choice = function(key)
            if key ~= "draw" or latch.draw then
                return
            end
            local pl = State.players[pk]
            if not pl or #(pl.deck or {}) == 0 then
                return
            end
            latch.draw = true
            Legacies._draw(pk)
            glog("Stone's Dominance: " .. gseat(pk) .. " draws a card")
        end,
    })
end

---Evaluate one attack for seat `pk`.
---@param pk string
---@param data table the on_attack_outcome payload
function Legacies.stones_dominance_check(pk, data)
    if type(data) ~= "table" or not _stones_attacker_owned(data, pk) then
        return
    end
    local dealt = Combat.attack_dealt(data.result)
    if dealt < Legacies.STONES_DOMINANCE_ECHO_AT then
        return
    end
    local r = data.result
    local latch = Legacies.stones_dominance_latch(pk, r.activation)
    local p = State.players[pk]
    if not latch or not p then
        return
    end
    if not latch.echo then
        latch.echo = true
        p.echo = (p.echo or 0) + 1
        local aid = data.attacker_id
        local who = (aid and State.units[aid] and gunit(aid)) or r.dealt_by_card or gunit(aid)
        local line = "Stone's Dominance: "
            .. gseat(pk)
            .. " gains 1 Echo ("
            .. tostring(who)
            .. "'s attack dealt "
            .. tostring(dealt)
            .. ")"
        if printToAll then
            printToAll(line, { r = 0.6, g = 0.8, b = 1 })
        end
        glog(line)
    end
    if dealt >= Legacies.STONES_DOMINANCE_DRAW_AT and not latch.draw then
        _stones_offer_draw(pk, latch, dealt)
    end
end

function Legacies._register_stones_dominance(player_key)
    local sid = "legacy:stones_dominance:" .. player_key
    -- Events.on does not dedupe by source_id: a second registration (a reload
    -- path, a re-register) replaces the first.
    Events.off(sid)
    -- Priority 4: after the attack's own priority-3 triggers, so their damage is
    -- booked before the count is read (S289: Rend's extra damage is inside the
    -- attack's own apply, Templates.attack_riders, booked with it).
    Events.on("on_attack_outcome", function(data)
        if type(data) ~= "table" then
            return
        end
        if type(data.continuations) == "table" then
            table.insert(data.continuations, function(done)
                Legacies.stones_dominance_check(player_key, data)
                done()
            end)
            return
        end
        Legacies.stones_dominance_check(player_key, data)
    end, {
        source_id = sid,
        owner = player_key,
        priority = 4,
        description = "Stone's Dominance",
    })
    -- the idle latch (an attack outside any activation) lasts until the next activation
    Events.on("on_activation_start", function()
        local p = State.players[player_key]
        if p then
            p.stones_dominance_idle = nil
        end
    end, {
        source_id = sid,
        owner = player_key,
        priority = 4,
        description = "Stone's Dominance (latch)",
    })
end
Legacies._handlers["Stone's Dominance"] = Legacies._register_stones_dominance

-- ---------------------------------------------------------
-- Bloodboil
-- ---------------------------------------------------------

---The allies of `pk` that can make a legal melee attack against `aid` now (an
---exhausted ally may: the attack is granted, not activated), sorted by id.
---@param pk string
---@param aid string
---@return string[]
function Legacies.bloodboil_allies(pk, aid)
    local out = {}
    if not (aid and State.units[aid]) then
        return out
    end
    for uid, u in pairs(State.units) do
        if uid ~= aid and not u._defeating and (u.health or 0) > 0 and Legacies.owns_unit(uid, pk) then
            local ok, v = pcall(Combat.validate_melee_attack, uid, aid)
            if ok and type(v) == "table" and v.valid then
                out[#out + 1] = uid
            end
        end
    end
    table.sort(out)
    return out
end

---Is seat `pk` offered Bloodboil for a spell `caster` just played? Returns the
---active enemy's id and the eligible allies, else nil.
---@param pk string
---@param caster string
---@return string|nil aid
---@return string[]|nil allies
function Legacies.bloodboil_open(pk, caster)
    if pk == caster then
        return nil
    end
    local act = State.current_activation
    local aid = act and act.unit_id
    local active = aid and State.units[aid]
    if not active or active._defeating or active.owner == pk then
        return nil
    end
    if act.bloodboil_used and act.bloodboil_used[pk] then
        return nil
    end
    local p = State.players[pk]
    if not p or #(p.hand or {}) == 0 then
        return nil
    end
    local allies = Legacies.bloodboil_allies(pk, aid)
    if #allies == 0 then
        return nil
    end
    return aid, allies
end

---The seam provider (Spells.SPELL_PLAYED_REACTIONS, after Spellbreaker). Calls
---`done(nil)` exactly once: Bloodboil never cancels the spell. Asks each seat
---holding the skill (in a mirror match only the caster's opponent can be asked).
---@param ctx table the seam's context { player_key (caster), card_name, door, cancelled? }
---@param done fun(result: table|nil)
function Legacies.bloodboil_offer(ctx, done)
    -- One-shot, held while inside this provider's own pcalls (Spellbreaker's
    -- shape): the cast's continuation never runs under them.
    local finished = false
    local depth = 0
    local held = false
    local function fin()
        if finished then
            return
        end
        finished = true
        if depth > 0 then
            held = true
            return
        end
        done(nil)
    end
    local function guarded(fn)
        depth = depth + 1
        local ok, err = pcall(fn)
        depth = depth - 1
        if not ok then
            if printToAll then
                printToAll("[Bloodboil] failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
            end
            fin()
        end
        if depth == 0 and held then
            held = false
            done(nil)
        end
    end
    local caster = type(ctx) == "table" and ctx.player_key or nil
    local card_name = type(ctx) == "table" and ctx.card_name or nil
    local pk = nil
    for _, seat in ipairs({ "player1", "player2" }) do
        if seat ~= caster and Legacies.seat_has_legacy_skill(seat, "Bloodboil") then
            pk = seat
        end
    end
    if not pk or not caster then
        fin()
        return
    end
    local act = State.current_activation
    local aid, allies = Legacies.bloodboil_open(pk, caster)
    if not aid then
        fin()
        return
    end
    -- An undriven bot seat gets the automatic decline.
    if State.bot_undriven and State.bot_undriven(pk) then
        fin()
        return
    end
    local function name_of(uid)
        local u = State.units[uid]
        return tostring((u and u.card_name) or uid)
    end
    local function say(line)
        if printToAll then
            printToAll(line, { r = 1, g = 0.6, b = 0.4 })
        end
        glog(line)
    end
    local a_card = name_of(aid)

    local function attack(uid)
        guarded(function()
            if
                not State.units[uid]
                or not State.units[aid]
                or State.current_activation ~= act
                or not Combat.validate_melee_attack(uid, aid).valid
            then
                say("Bloodboil: " .. name_of(uid) .. " can no longer attack " .. a_card .. " -- no attack.")
                fin()
                return
            end
            say("Bloodboil: " .. name_of(uid) .. " makes a melee attack against " .. a_card .. ".")
            Actions._resolve_free_attack(uid, aid, "melee", {
                -- review fix F7: the cast in flight, for a reload's notice
                roll = {
                    reason = "bloodboil",
                    spell = card_name,
                    door = ctx.door,
                    cancelled = (ctx.cancelled == true) or nil,
                },
                -- S257 follow-up (owner, 2026-12-16: "any attack is an attack"): the core
                -- opens the declared window (Rush of Salvation; melee, so no Shifting Winds).
            }, function()
                fin()
            end)
        end)
    end

    local function pick_ally()
        local live = Legacies.bloodboil_allies(pk, aid)
        if #live == 0 or State.current_activation ~= act then
            say("Bloodboil: no ally can attack " .. a_card .. " -- no attack.")
            fin()
            return
        end
        if #live == 1 then
            attack(live[1])
            return
        end
        local options = {}
        for i = 1, math.min(#live, 4) do
            options[#options + 1] = {
                key = live[i],
                label = name_of(live[i]) .. ": melee attack " .. a_card,
            }
        end
        guarded(function()
            Templates.ability_choice({
                player_key = pk,
                unit_id = live[1],
                source = "Bloodboil",
                card_name = GUISE_OF_THE_VIDERE,
                title = "Bloodboil: which ally attacks " .. a_card .. "?",
                text = "Bloodboil: an ally you own performs a melee attack against the active enemy.",
                options = options,
                default = live[1],
                data = {
                    spell = card_name,
                    caster = caster,
                    target_id = aid,
                    door = ctx.door,
                    cancelled = (ctx.cancelled == true) or nil,
                },
                live = function()
                    return State.current_activation == act and State.units[aid] ~= nil
                end,
                on_choice = function(key)
                    if key == nil or not State.units[key] then
                        say("Bloodboil: the moment passed -- no attack.")
                        fin()
                        return
                    end
                    attack(key)
                end,
            })
        end)
    end

    local facts = {}
    for i, uid in ipairs(allies) do
        facts[i] = { unit_id = uid, card = name_of(uid) }
    end
    local candidates = {}
    for i, c in ipairs(State.players[pk].hand) do
        candidates[i] = c
    end
    guarded(function()
        State.enqueue_decision({
            type = "optional_discard",
            player_key = pk,
            unit_id = allies[1],
            context = {
                source = "Bloodboil",
                bloodboil = true,
                candidates = candidates,
                spell = card_name,
                caster = caster,
                active_id = aid,
                active_card = a_card,
                allies = facts,
                door = ctx.door,
                cancelled = (ctx.cancelled == true) or nil,
                decline_label = "Decline",
            },
            revalidate = function()
                local ok = State.current_activation == act and State.units[aid] ~= nil
                if not ok then
                    fin()
                end
                return ok
            end,
            on_refused = function()
                fin()
            end,
            callback = function(choice)
                local pick = type(choice) == "table" and choice.card_name or nil
                local p = State.players[pk]
                local in_hand = false
                for _, c in ipairs((p and p.hand) or {}) do
                    in_hand = in_hand or (c == pick)
                end
                if
                    type(pick) ~= "string"
                    or not in_hand
                    or State.current_activation ~= act
                    or not State.units[aid]
                    or (act.bloodboil_used and act.bloodboil_used[pk])
                then
                    fin()
                    return
                end
                -- Review fix F5: re-check BEFORE the discard that an ally can
                -- still attack (one may have moved or fallen while the offer
                -- waited): with none, nothing is paid and the use is not spent.
                if #Legacies.bloodboil_allies(pk, aid) == 0 then
                    say("Bloodboil: no ally can attack " .. a_card .. " -- no card discarded.")
                    fin()
                    return
                end
                if Phases._discard_from_hand(pk, pick) == nil then
                    fin()
                    return
                end
                act.bloodboil_used = act.bloodboil_used or {}
                act.bloodboil_used[pk] = true
                guarded_bridge_call("[Bloodboil] physical discard mirror failed for " .. pk, function()
                    Legacies._mirror_hand_discard(pk, pick, "Bloodboil")
                end)
                say("Bloodboil: " .. gseat(pk) .. " discards " .. pick .. ".")
                pick_ally()
            end,
        })
    end)
end

function Legacies._register_bloodboil(_player_key)
    -- Nothing to register: the seam (Spells.SPELL_PLAYED_REACTIONS) asks
    -- Legacies.bloodboil_offer, which reads State._legacy_effects (serialized),
    -- so a reload or a second registration changes nothing.
end
Legacies._handlers["Bloodboil"] = Legacies._register_bloodboil

-- =========================================================
-- S217 (Mad Jonru stage 7): Malwat Cauldron
-- =========================================================
-- "Feverish Study: During the refresh phase, draw an extra card. If you have 2 or less units in your discard pile,
-- discard a card."
-- "Salvage the Flesh: During the action phase, whenever you banish one or more cards, an ally you own recovers 2
-- health."
-- Builder's rulings: docs/decisions.md, Mad Jonru stages 6-8 (plan rulings 15, 16). Both read State._legacy_effects
-- (serialized) where they act, so nothing is registered and a reload or a second registration changes nothing.

local MALWAT_CAULDRON = "Malwat Cauldron"
Legacies.FEVERISH_STUDY = "Feverish Study"
Legacies.SALVAGE_THE_FLESH = "Salvage the Flesh"
Legacies.FEVERISH_UNITS_AT = 2
Legacies.SALVAGE_HEAL = 2

---The extra cards seat `pk` draws in the refresh phase (Feverish Study: 1).
---@param pk string
---@return number
function Legacies.extra_refresh_draws(pk)
    return Legacies.seat_has_legacy_skill(pk, Legacies.FEVERISH_STUDY) and 1 or 0
end

---The unit cards (CARD_DB card_type "unit") in seat `pk`'s discard pile.
---@param pk string
---@return number
function Legacies.discard_unit_count(pk)
    local n = 0
    local p = State.players[pk]
    for _, c in ipairs((p and p.discard) or {}) do
        local cd = type(c) == "string" and CARD_DB and CARD_DB[c]
        if cd and cd.card_type == "unit" then
            n = n + 1
        end
    end
    return n
end

---Feverish Study, after the refresh's draws: mark each seat that owes the discard (2 or fewer units in its discard
---pile now). The mark (`players[pk].feverish_discard_owed`) is saved with the seat, so a reload asks again.
function Legacies.feverish_mark_discards()
    for _, pk in ipairs({ "player1", "player2" }) do
        local p = State.players[pk]
        if
            p
            and Legacies.seat_has_legacy_skill(pk, Legacies.FEVERISH_STUDY)
            and Legacies.discard_unit_count(pk) <= Legacies.FEVERISH_UNITS_AT
        then
            p.feverish_discard_owed = true
        end
    end
end

---Does any seat owe its Feverish Study discard?
---@return boolean
function Legacies.feverish_owed()
    for _, pk in ipairs({ "player1", "player2" }) do
        if State.players[pk] and State.players[pk].feverish_discard_owed then
            return true
        end
    end
    return false
end

---Discard `card` (or, if it is not in the hand, the last card) from `pk`'s hand for Feverish Study, logically and on
---the table, and clear the seat's debt. An empty hand clears it with nothing to discard (nil returned).
---@param pk string
---@param card any
---@return boolean|nil discarded
function Legacies.feverish_discard(pk, card)
    local p = State.players[pk]
    if not p then
        return
    end
    p.feverish_discard_owed = nil
    local hand = p.hand or {}
    if #hand == 0 then
        return
    end
    local pick = hand[#hand]
    for _, c in ipairs(hand) do
        if c == card then
            pick = c
            break
        end
    end
    if Phases._discard_from_hand(pk, pick) == nil then
        return
    end
    guarded_bridge_call("[Feverish Study] physical discard mirror failed for " .. pk, function()
        Legacies._mirror_hand_discard(pk, pick, Legacies.FEVERISH_STUDY)
    end)
    local line = "Feverish Study: " .. gseat(pk) .. " discards " .. tostring(pick)
    if printToAll then
        printToAll(line .. ".", { r = 0.85, g = 0.6, b = 1 })
    end
    glog(line)
    return true
end

---Feverish Study's discards, the initiative seat first, one prompt at a time (the existing `jinx_discard`, marked
---`feverish`: mandatory, its owner chooses, a junk answer costs the last card), then `done()`. Called by the
---refresh after the draws and by Flow's re-entry after a reload: the debt is saved
---(`players[pk].feverish_discard_owed`) and the prompt is Flow class A, so a reload that lost the prompt raises it
---again (spec/s217 FS8).
---@param done function
function Legacies.drain_feverish_discards(done)
    local first = State.initiative == "player2" and "player2" or "player1"
    local order = { first, first == "player1" and "player2" or "player1" }
    for _, pk in ipairs(order) do
        local p = State.players[pk]
        if p and p.feverish_discard_owed then
            if #(p.hand or {}) == 0 then
                p.feverish_discard_owed = nil
            else
                local finished = false
                local function finish_with(card)
                    if finished then
                        return
                    end
                    finished = true
                    local ok, err = pcall(Legacies.feverish_discard, pk, card)
                    if not ok and printToAll then
                        printToAll("[Feverish Study] discard failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
                    end
                    if State.players[pk] then
                        State.players[pk].feverish_discard_owed = nil
                    end
                    Legacies.drain_feverish_discards(done)
                end
                State.enqueue_decision({
                    type = "jinx_discard",
                    player_key = pk,
                    context = {
                        source_label = Legacies.FEVERISH_STUDY,
                        feverish = true,
                        units_in_discard = Legacies.discard_unit_count(pk),
                        hand = p.hand,
                    },
                    revalidate = function(entry)
                        local h = State.players[pk] and State.players[pk].hand
                        if not h or #h == 0 then
                            finish_with(nil)
                            return false
                        end
                        entry.context.hand = h
                        return true
                    end,
                    on_refused = function()
                        finish_with(nil)
                    end,
                    callback = function(choice)
                        finish_with(type(choice) == "table" and choice.card_name or nil)
                    end,
                })
                return
            end
        end
    end
    done()
end

---The allies seat `pk` owns that Salvage the Flesh can heal now (damaged, not being defeated), the most health
---missing first (a Seeker first on a tie, then by id).
---@param pk string
---@return string[]
function Legacies.salvage_allies(pk)
    local out = {}
    for uid, u in pairs(State.units) do
        local hp = tonumber(u.health) or 0
        local mx = tonumber(u.max_health) or hp
        if Legacies.owns_unit(uid, pk) and not u._defeating and hp > 0 and hp < mx then
            out[#out + 1] = uid
        end
    end
    local function missing(uid)
        local u = State.units[uid]
        return math.min(Legacies.SALVAGE_HEAL, (tonumber(u.max_health) or 0) - (tonumber(u.health) or 0)),
            (tonumber(u.max_health) or 0) - (tonumber(u.health) or 0)
    end
    local function seeker(uid)
        local cd = CARD_DB and CARD_DB[State.units[uid].card_name]
        return cd ~= nil and cd.card_type == "seeker"
    end
    table.sort(out, function(a, b)
        local ga, ma = missing(a)
        local gb, mb = missing(b)
        if ga ~= gb then
            return ga > gb
        end
        if ma ~= mb then
            return ma > mb
        end
        if seeker(a) ~= seeker(b) then
            return seeker(a)
        end
        return a < b
    end)
    return out
end

---Heal `uid` for Salvage the Flesh (2), with its chat and game-log line. false when `uid` is no ally `pk` owns.
---@param pk string
---@param uid string
---@return boolean
function Legacies.salvage_heal(pk, uid)
    local u = State.units[uid]
    if not (u and Legacies.owns_unit(uid, pk)) then
        return false
    end
    local before = tonumber(u.health) or 0
    Combat.recover_health(uid, Legacies.SALVAGE_HEAL)
    local after = State.units[uid] and tonumber(State.units[uid].health) or before
    local line = "Salvage the Flesh: " .. gunit(uid) .. " recovers " .. tostring(after - before) .. " health"
    if printToAll then
        printToAll(line .. ".", { r = 0.6, g = 1, b = 0.6 })
    end
    glog(line)
    return true
end

-- A Salvage pick lost to a reload is made (it is mandatory): the default (the most wounded), through the same heal
-- (Flow -> Templates.settle_lost_choice). The seat rides in the prompt's data.
if Templates and Templates.ABILITY_CHOICE_SETTLE then
    Templates.ABILITY_CHOICE_SETTLE["Salvage the Flesh"] = function(ctx, key)
        local pk = type(ctx.data) == "table" and ctx.data.pk or nil
        if type(pk) ~= "string" or type(key) ~= "string" then
            return false
        end
        return Legacies.salvage_heal(pk, key)
    end
end

---Salvage the Flesh, on one report of the banish seam (Spells.note_banished calls it after Echoing): in the action
---phase, a banish made by a seat holding the skill heals one ally it owns 2 (ruling 15: the seat whose effect
---banishes, once per event, any owned ally; a bid never counts -- it is the refresh phase; a reload's settle is no
---banish at the table). One candidate heals at once; two or more ask the seat (`ability_choice`, mandatory, the
---most wounded first and the default; up to four listed, Bloodboil's limit).
---@param ev table the seam's event { by, owner, cards, from, source, phase, settle, ... }
function Legacies.salvage_on_banished(ev)
    if type(ev) ~= "table" or ev.settle or ev.phase ~= "action" then
        return
    end
    local pk = ev.by
    if type(pk) ~= "string" or not Legacies.seat_has_legacy_skill(pk, Legacies.SALVAGE_THE_FLESH) then
        return
    end
    local allies = Legacies.salvage_allies(pk)
    if #allies == 0 then
        return
    end
    if #allies == 1 then
        Legacies.salvage_heal(pk, allies[1])
        return
    end
    local options = {}
    for i = 1, math.min(#allies, 4) do
        local u = State.units[allies[i]]
        options[#options + 1] = {
            key = allies[i],
            label = gunit(allies[i]) .. " (" .. tostring(u.health) .. "/" .. tostring(u.max_health) .. ")",
        }
    end
    -- Playtest fix (D): the heal resolves AT the banish. A banisher that goes on to raise its own prompt (Graft's
    -- granted action) waits for the pick through `ev.salvage_then(fn)`: fn runs once the pick resolved (at once when
    -- it already has -- an inline auto-resolver). Set only after the prompt is raised, so a throw while raising it
    -- leaves the banisher to go on as before.
    local settled, waiters = false, {}
    Templates.ability_choice({
        player_key = pk,
        unit_id = allies[1],
        source = Legacies.SALVAGE_THE_FLESH,
        card_name = MALWAT_CAULDRON,
        title = "Salvage the Flesh: which ally recovers 2 health?",
        text = "Salvage the Flesh: you banished "
            .. tostring(#(ev.cards or {}))
            .. " card(s); an ally you own recovers 2 health.",
        options = options,
        default = allies[1],
        mandatory = true,
        rescue_on_clobber = true,
        data = { pk = pk, cards = ev.cards, source_of_banish = ev.source },
        on_choice = function(key)
            if key ~= nil then
                Legacies.salvage_heal(pk, key)
            end
            settled = true
            local list = waiters
            waiters = {}
            for _, fn in ipairs(list) do
                local ok, err = pcall(fn)
                if not ok and printToAll then
                    printToAll("[Salvage the Flesh] the step after the heal failed: " .. tostring(err), {
                        r = 1,
                        g = 0.3,
                        b = 0.3,
                    })
                end
            end
        end,
    })
    ev.salvage_then = function(fn)
        if settled then
            fn()
        else
            waiters[#waiters + 1] = fn
        end
    end
end

function Legacies._register_feverish_study(_player_key)
    -- Nothing to register: Phases._do_refresh reads State._legacy_effects (Legacies.extra_refresh_draws).
end
Legacies._handlers["Feverish Study"] = Legacies._register_feverish_study

function Legacies._register_salvage_the_flesh(_player_key)
    -- Nothing to register: the banish seam (Spells.note_banished) calls Legacies.salvage_on_banished, which reads
    -- State._legacy_effects.
end
Legacies._handlers["Salvage the Flesh"] = Legacies._register_salvage_the_flesh

-- =========================================================
-- Reset (for testing)
-- =========================================================

function Legacies.reset()
    Legacies.reset_divine_retribution_chain()
    Legacies._chain_sources = {}
    Legacies._entrap_restores = {}
    Legacies._last_wail_active = false
end
