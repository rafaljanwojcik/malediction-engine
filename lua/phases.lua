-- Phases: phase state machine for the Malediction engine.
-- Manages Refresh → Deploy → Action → End cycle, round tracking,
-- and fires on_phase_change events.

Phases = {}

-- Build lookup: phase name → index in Config.PHASES
local PHASE_ORDER = {}
for i, phase in ipairs(Config.PHASES) do
    PHASE_ORDER[phase] = i
end

---The reserved nickname the free-position TARGET MARKER carries. THE ONE
---SOURCE: `spawn_marker` writes it, `Phases.destroy_orphan_target_markers`
---sweeps by it, and main.lua's drop door matches the dropped object against it
---BY NAME (never by reference -- see that door's own comment). Three readers of
---one literal is how an orphan marker stops being sweepable.
Phases.TARGET_MARKER_NAME = "MALEDICTION_TARGET_MARKER"

---S73: the action_resolved emitters' "a swift is resolving" gate, delegated to
---Actions.is_resolving_swift (a `spell_replay` of a swift counts -- A1's trap).
---Guarded: a spec may stub or not load Actions, and then the old frame test
---stands.
---@return boolean
local function _resolving_swift()
    if Actions and Actions.is_resolving_swift then
        return Actions.is_resolving_swift()
    end
    return (ResolutionStack and ResolutionStack.is_resolving("swift")) and true or false
end

-- Rank-comparison lookup used by the Reforge picker (skills.lua:967).
-- Aliased to Config.RANK_ORDER (the single source of truth) so the UI
-- filter and the resolver can't drift apart on rank names — previous
-- in-place table missed "legendary" (Auric Evenhand) and the resolver
-- with-0-fallback rejected legitimate seeker targets.
local _EQUIP_RANK_ORDER = Config.RANK_ORDER

---The one amber this file refuses things in: "you asked for something you
---cannot have right now, nothing happened, the prompt is coming back".
---
---Written out as a literal 21 times, it had drifted to two shades — 18 sites on
---0.7 and three on 0.6 — and two of the three odd ones (the unrecognised-answer
---beacon and "Target no longer valid") sit INSIDE the deploy-equip/swap panel
---next to a 0.7 refusal. From the seat, colour is the only thing separating a
---refusal from an error before you have read the words, so a player working
---that one panel saw two ambers for two refusals and had to read both to learn
---they meant the same thing. One constant, one meaning.
---
---Deliberately NOT the neighbouring shades: 0.5/0.4 amber and the 0.3 red mark
---things that went WRONG (a rejected card type, a failed equip, a sender given
---up on), and green marks a commit. Only merge a call site into this if the
---answer is "no, and nothing is broken".
local REFUSAL_AMBER = { r = 1, g = 0.7, b = 0.4 }

---S193 (review R-H2): a line for ONE seat -- a refusal that names a card still
---in that seat's hand (a cast that was not accepted, an equip that did not
---happen), which the other seat must not read. Bridge.tell's contract:
---printToColor online, printToAll in hot seat or for a nil seat. printToAll on
---a partial load (no Bridge.tell). Never throws.
---@param pk string|nil the seat ("player1"/"player2") or a colour
---@param msg string
---@param rgb table|nil
function Phases._tell_seat(pk, msg, rgb)
    if Bridge and Bridge.tell then
        pcall(Bridge.tell, pk, msg, rgb)
    elseif printToAll then
        pcall(printToAll, msg, rgb)
    end
end

-- =========================================================
-- S56 / CA-38 (G24): attachments the engine cannot honour
-- =========================================================

---The reason string every equip door uses for a card the engine cannot honour.
---The SAME words as `Spells.can_play_spell`'s `effect == "unimplemented"` arm,
---deliberately: a seat reads one vocabulary for "this card has no engine code
---yet", whichever door it came through.
local UNIMPLEMENTED_REASON = "not implemented in the engine yet"

---Is this attachment DEAD -- every printed skill without engine code -- so that
---no door may equip it as a play? Nil-safe for a registry without the
---predicate, in which case nothing is dead -- the pre-S56 behaviour. Read by
---`_get_equip_targets` (the bot's legal set), `_valid_discard_attachments`
---(Reforge's picker) and the two deploy-door steps; a partial card (some skills
---real) is NOT dead and goes through, with the grant loop skipping the rest.
---@param item_name string
---@return boolean
local function _dead_attachment(item_name)
    if not (EffectRegistry and EffectRegistry.attachment_implementation) then
        return false
    end
    return EffectRegistry.attachment_implementation(item_name).dead == true
end

-- =========================================================
-- Unrecognised decision answers (G1)
-- =========================================================

---How many CONSECUTIVE unrecognised answers to ONE decision type are worth
---re-prompting for before the engine stops asking.
---
---🔴 Load-bearing, not a tuning knob. State.set_pending_decision invokes
---`decision_data.callback(choice)` INLINE whenever State._decision_auto_resolver
---is set (state.lua ~329-357), so a re-prompt raised from inside an
---unrecognised-answer branch RECURSES: callback → prompt → set_pending_decision
---→ resolver → callback. Measured unbounded on `action_choose_action` against a
---resolver that keeps answering "attack": 193 nested calls, 193 printToAll
---beacons to every seat, then `C stack overflow` swallowed by
---set_pending_decision's own pcall into State._last_decision_drain_error.
---lua/test_harness.lua arms that resolver at ~20 sites, so `run_test all` was one
---bad answer away from it — and a deterministic bot re-sending its rejected
---answer would livelock rather than merely hang.
---
---3, because: the first re-prompt already covers the common case (a transient or
---mistyped answer, where the next answer differs); a sender that repeats the
---SAME rejected answer has proven itself by the second rejection; the third is
---slack for one alternating between two bad shapes. Past that, re-raising is
---demonstrably not converging, and every extra round costs another beacon to
---every seat plus another ~5 C frames. Four printed lines is a diagnostic; 193
---is a wall of text that buries the first one.
local MAX_UNRECOGNISED_REPROMPTS = 3

---Consecutive unrecognised answers, keyed by decision type.
local _unrecognised_streak = {}

---Decision type whose NEXT raise is the re-prompt for an answer just counted.
---Armed by _bounded_reraise immediately before it returns true; consumed by
---_note_prompt_raised. This is what makes the streak CONSECUTIVE: the re-prompt
---must not clear the counter that is bounding it, while any OTHER raise of the
---same prompt (a fresh activation, a rejected move bouncing back, the next
---staged card) means the flow moved on and the count starts over.
---
---⚠️ ONE SCALAR, NOT A TABLE KEYED BY TYPE, and that is a live invariant rather
---than an oversight. _note_prompt_raised clears it on ANY raise, so an arm for
---type A is disarmed by an intervening raise of type B — and A's own re-raise
---would then CLEAR A's streak instead of keeping it, resetting the bound to
---zero every cycle. That direction is the dangerous one, so the invariant every
---armer must hold is: **re-raise as the literal next statement, with no other
---prompt raised in between.**
---
---Checked 2026-08-17, when the unit-slot picker became the third participant:
---all three hold it. _unrecognised_answer's callers re-raise immediately;
---Phases._prompt_spell_slot_choice's mandatory branch calls itself on the line
---after _bounded_reraise; Phases._prompt_spell_target's does the same, and its
---re-raise's FIRST statement is _note_prompt_raised, so nothing can slip in
---front of the consume. S50 added a fourth: Phases._run_granted_ap_action's
---refuse_answer (a refused skill or a malformed destination answer to
---action_granted_ap_choose) calls step() on the line after _bounded_reraise,
---and step()'s first statement is _note_prompt_raised -- it holds the
---invariant too. S50 Stage 1b added three more: the two skill-target pickers
---re-raise themselves on the line after _bounded_reraise (their first
---statement is _note_prompt_raised), and the granted invalid-move branch arms
---WITHOUT counting (`_reraise_pending = ...` as the literal statement before
---step()). S50 Stage 1b fix round added the rest of the granted family: the
---three standalone granted prompts (attack / move / attack-or-move) note
---themselves first and re-raise themselves on the line after
---_bounded_reraise; Phases._granted_destination's uncounted re-arms and the
---door-refusal re-arms (W6) are each the literal statement before the
---re-raise; and the normal skill picker's give-up arms action_choose_action
---right before Phases._prompt_action, whose _note_prompt_raised is preceded
---only by the _flow_serial bump and _evict_stale_action_menus (neither
---raises). S50 Stage 1b fix round (PHASES-B, W9 (4) / W10-W14 / W17) added
---the other pickers: the Teleport position picker, the discard-spell picker,
---the Reforge target picker, the Fang picker, the Cleave drain, the recall
---spell-target picker, the normal spell-target picker's answer check and
---Everkeep each note their own raise first and re-raise themselves on the line
---after _bounded_reraise; the Teleport picker's uncounted "would stack" re-arm
---is the literal statement before its re-raise. Left as a scalar deliberately: a per-type table would
---newly let a STALE arm — one left by a caller that ignored the "you MUST
---re-raise on true" contract — survive to mis-classify an unrelated later raise
---of that type as a re-prompt, which the blanket clear currently absorbs.
local _reraise_pending = nil

---Forget both re-prompt bounds. Called by `Setup.reset_for_new_game` beside the
---`Phases._action_mode` / `_move_continuation` clears, because these two are the
---same class: module state written during play that nothing else re-initialises.
---
---The window it closes is narrow and worth naming precisely, so nobody widens
---the claim. `_note_prompt_raised` clears a type's streak on the next ORDINARY
---raise of that type, so an inherited count normally evaporates before it can
---bound anything. What escapes that is a game which ends with `_reraise_pending`
---still armed: game 2's first raise of that type is then mis-read as the
---re-prompt for game 1's rejected answer, KEEPS the inherited streak, and spends
---game 2's budget on a game nobody is playing any more.
function Phases.reset_reprompt_bounds()
    _unrecognised_streak = {}
    _reraise_pending = nil
end

---S48 (G11): the phases-module half of closing the flow at game over. Called by
---`Endgame.declare_winner` right after `State.close_flow_for_game_over`, BEFORE
---`on_game_over` fires. Clears the same module-local holders
---`Setup.reset_for_new_game` clears (they are the class "written during play
---that nothing else re-initialises"), and takes the painted affordances down:
---the unit buttons and the movement range are the two things a seat can still
---click on a board whose game has ended. Both Bridge calls are pcall'd -- they
---touch live TTS objects, and a throw here would escape `declare_winner`
---before the event that raises the overlay.
function Phases.close_for_game_over()
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Phases._pending_position_spell = nil
    Phases._pending_position_skill = nil
    Phases._pending_reforge_skill = nil
    Phases._pending_discard_spell_skill = nil
    Phases._pending_necromancy_skill = nil
    Phases._pending_call_spellbound_skill = nil
    if Actions then
        Actions._saved_activation = nil
    end
    -- S179 / S180: a unit drag open at game over (its ring, its marker, a
    -- dropped model) is taken down with the prompt.
    if Spells and Spells.disarm_unit_drag then
        pcall(Spells.disarm_unit_drag, false)
    end
    if Bridge then
        if Bridge.clear_unit_buttons then
            pcall(Bridge.clear_unit_buttons)
        end
        if Bridge.hide_movement_range then
            pcall(Bridge.hide_movement_range)
        end
    end
end

---Test/introspection: the re-prompt bounds as they stand. Read-only copy of the
---streak table; the arm is a scalar (see `_reraise_pending`'s doc block for why
---it must stay one).
---@return table { streak: table<string, integer>, reraise_pending: string|nil }
function Phases._reprompt_bounds()
    local streak = {}
    for k, v in pairs(_unrecognised_streak) do
        streak[k] = v
    end
    return { streak = streak, reraise_pending = _reraise_pending }
end

---Destroy every orphaned free-position TARGET MARKER on the table.
---
---🔴 THE SWEEP IS BY NAME, and it has to be. `main.lua`'s
---`_handle_action_unit_drop` matches the answer token by the reserved name and
---never by the held reference ("NEVER BY GUID"), so an orphan from a finished
---game is indistinguishable from the fresh one and WILL answer the next
---free-position prompt.
---
---TWO CALLERS, one sweep. `main.lua`'s onLoad runs it because
---`State.pending_decision` is never serialized, so any marker alive at load time
---is an orphan by construction (a reload mid-pick, a depth-cap give-up, a
---mid-walk displacement). `Setup.reset_for_new_game` runs it because a new game
---started in the same VM never reaches onLoad at all -- and `_pending_position_spell`
---holds the only other reference. Idempotent; a headless VM is a clean no-op.
---
---🔴 THE SUFFIX IS STRIPPED, and the sweep is WRONG WITHOUT IT. TTS renames a
---second object sharing a Nickname to "<name> 2", so two markers alive at once
---(a give-up that stranded one, then a fresh prompt) leave an orphan the door
---still recognises -- `_is_target_marker` strips `"%s+%d+$"` before comparing --
---but an exact-match sweep does not. That asymmetry re-opened exactly the hazard
---this function exists to close: the orphan survived the reset and could still
---answer the next game's free-position prompt. The two halves MUST use the same
---key. (Bridge's own convention; `Bridge._standee_name_matches` strips the same
---pattern for the same reason.)
function Phases.destroy_orphan_target_markers()
    pcall(function()
        if not (getAllObjects and destroyObject) then
            return
        end
        for _, obj in ipairs(getAllObjects() or {}) do
            local ok_name, name = pcall(function()
                return obj.getName()
            end)
            if ok_name and type(name) == "string" then
                local stripped = name:gsub("%s+%d+$", "")
                if stripped == Phases.TARGET_MARKER_NAME then
                    destroyObject(obj)
                end
            end
        end
    end)
end

---Destroy a target marker BY REFERENCE (Stage D fix round, F1). The marker
---analogue of the anchored slot's standee snap, called on EVERY exit -- the
---drag is an ANSWER, not a move (S34 fix round [2]): once any answer arrives
---nothing owns the marker, so it goes away instantly and a re-raise respawns a
---fresh one.
---
---NEVER by guid: the reference is held from spawn to teardown precisely
---because a template CLONE's getGUID() initially reports the SOURCE object's
---guid -- TTS reassigns colliding guids asynchronously, frames later
---(bridge.lua's measured spawn contract; the 2H-46 die prompt froze twice on
---the same drift) -- so a guid captured at spawn time addresses the mod's own
---deploy-zone template, and destroying THAT is what the pre-fix code did on
---every live teardown.
---
---S179: hoisted out of the free position fork (its locals, verbatim) so
---Answer the Call's fallback handle is the same marker.
---@param marker userdata|nil
function Phases._teardown_target_marker(marker)
    if not marker then
        return
    end
    pcall(function()
        if destroyObject then
            destroyObject(marker)
        end
    end)
end

---Name, tint and unlock a freshly spawned marker. The NAME is the load-bearing
---half: it is both main.lua's drop-door key and the onLoad sweep's key (the
---leaked-marker insurance for the pair-leak class), so a marker that cannot
---take it is a dead object the door can never match -- report failure and let
---the caller tear it down and try the other spawn path (D1-QM-4). Tint and lock
---stay cosmetic-or-recoverable: a tint throw loses the seat colour, a lock
---throw loses the drag but scripting still answers.
---@param marker userdata
---@param seat string
---@return boolean named
function Phases._init_target_marker(marker, seat)
    local named = pcall(function()
        marker.setName(Phases.TARGET_MARKER_NAME)
    end)
    pcall(function()
        marker.setColorTint(seat == "player2" and { r = 0.25, g = 0.45, b = 0.9 } or { r = 0.9, g = 0.25, b = 0.25 })
    end)
    -- The template parks off-table and may be locked; a locked clone cannot be
    -- dragged, which is the whole affordance.
    pcall(function()
        marker.setLock(false)
    end)
    return named
end

---Spawn the target marker for the answering seat and return the OBJECT
---REFERENCE -- never a guid (see Phases._teardown_target_marker). Template
---clone first (Config.GUIDS.deployment_flag_template -- declared in config,
---engine-read nowhere else), then the BlockSquare fallback (the Bridge
---pile-label precedent) -- in SEPARATE pcalls (D1-L3): the fallback is the
---designed recovery path, so a THROWING clone must not take it down too.
---Guarded on the spawn surface existing, so a headless VM is a clean no-op.
---Battlefield centre v1 (ruling #5).
---
---ZERO SPAWN CALLS ON THE SCRIPTED PATH (the D1 contract's pin): with an
---auto-resolver installed set_pending_decision resolves INLINE, so a marker
---would be spawned and destroyed within one call with no frame rendered in
---between -- churn nobody can see. Skip it outright.
---
---⚠️ A nil return with a HUMAN answering is the anchored branch's documented
---soft-lock shape one variant over: there is nothing to drag, and on a
---MANDATORY slot the renderer paints no Cancel (ui.lua), so the only exits
---are scripting an answer or a reload. Reachable only when live TTS refuses
---both spawn paths, and LOUD (D1-QM-4).
---@param seat string the answering seat (the tint)
---@return userdata|nil marker
function Phases._spawn_target_marker(seat)
    if State._decision_auto_resolver then
        return nil
    end
    if spawnObject == nil and getObjectFromGUID == nil then
        return nil
    end
    local marker = nil
    pcall(function()
        local template_guid = Config and Config.GUIDS and Config.GUIDS.deployment_flag_template
        if template_guid and getObjectFromGUID then
            local template = getObjectFromGUID(template_guid)
            if template and template.clone then
                marker = template.clone({ position = { 0, 1, 0 } })
            end
        end
    end)
    if marker and not Phases._init_target_marker(marker, seat) then
        -- Half-initialised: live on the table but invisible to the name-keyed
        -- door. Remove it by reference before falling back (D1-QM-4).
        Phases._teardown_target_marker(marker)
        marker = nil
    end
    if not marker then
        pcall(function()
            if spawnObject then
                marker = spawnObject({
                    type = "BlockSquare",
                    position = { 0, 1, 0 },
                    scale = { 0.8, 0.8, 0.8 },
                    sound = false,
                })
            end
        end)
        if marker and not Phases._init_target_marker(marker, seat) then
            Phases._teardown_target_marker(marker)
            marker = nil
        end
    end
    if not marker and printToAll then
        printToAll(
            "Could not spawn the target marker — answer the destination by script, or reload the save.",
            REFUSAL_AMBER
        )
    end
    return marker
end

---Render ONE value for a diagnostic line, without ever calling tostring on
---something this engine did not create.
---
---🔴 Decision payloads legitimately carry live TTS handles — deploy_select reads
---`choice.card_obj`, deploy_place reads `choice.standee_obj` — and this renderer
---runs on precisely the answers nobody validated. Touching a stale or destroyed
---handle raises a CLR NullReferenceException that BYPASSES pcall entirely (see
---the project's "TTS Stale Userdata" note), so a beacon that stringified one
---would take the whole flow down INSTEAD of the re-prompt it precedes: strictly
---worse than the freeze it exists to diagnose. Scalars only; everything else is
---named by its type and nothing more.
---@param v any
---@return string
local function _safe_scalar(v)
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" or t == "nil" then
        return tostring(v)
    end
    return "<" .. t .. ">"
end

---Render a decision answer for a diagnostic line. Deliberately SHALLOW and
---scalar-only: the job is to name what arrived, not to serialise it.
---@param choice any
---@return string
local function _render_choice(choice)
    local t = type(choice)
    if t == "table" then
        local parts = {}
        for k, v in pairs(choice) do
            if #parts >= 6 then
                table.insert(parts, "...")
                break
            end
            table.insert(parts, _safe_scalar(k) .. "=" .. _safe_scalar(v))
        end
        return "table {" .. table.concat(parts, ", ") .. "}"
    end
    if t == "string" or t == "number" or t == "boolean" or t == "nil" then
        return t .. " " .. tostring(choice)
    end
    return "<" .. t .. ">"
end

---Note that a prompt of `decision_type` is being raised, for the streak above.
---Call at the TOP of every prompt function the unrecognised-answer path can
---re-raise — before its own early returns, so a raise that bails out still
---counts as "the flow moved on".
---@param decision_type string
local function _note_prompt_raised(decision_type)
    if _reraise_pending == decision_type then
        -- This raise IS the re-prompt for the answer just counted: keep it.
        _reraise_pending = nil
        return
    end
    _reraise_pending = nil
    _unrecognised_streak[decision_type] = nil
end

---THE ONE BOUND on "that answer was rejected, ask again" — count it, decide
---whether another raise is worth it, and arm _reraise_pending for exactly one
---re-raise when it is.
---
---S31 extracted this from _unrecognised_answer (which is now its first caller
---and behaves byte for byte as before) so the SECOND rejection class — a
---`mandatory` slot answered with a decline, which must ask again rather than
---annul the cast — shares the counter, the cap and the consecutive-streak
---protocol instead of growing a parallel set. Two caps for one class of
---problem is drift; and one counter counting EVERY rejection of a decision type
---also bounds a sender that alternates between the two rejection shapes by a
---single cap, where two independent counters would let it run to their sum.
---
---What it deliberately does NOT do is decide what "stop asking" means. The two
---callers differ there and the difference is load-bearing:
---  * _unrecognised_answer's give-up leaves NO prompt up and nothing queued —
---    the state State.note_decision_gave_up exists to name, so it signals.
---  * the mandatory-slot give-up hands control to the walk's on_cancel, which
---    re-prompts the action. A flow that continues must NOT raise the give-up
---    signal; that field means "the callback will never run" (state.lua).
---  * S50: the granted-AP choose prompt's give-up (refuse_answer in
---    Phases._run_granted_ap_action) closes the grant like "end_granted" and
---    continues the drain -- so it, too, does NOT raise the give-up signal.
---    S50 Stage 1b (V14, W5-W8), what is true of that prompt and of the three
---    standalone granted prompts (action_granted_attack_target,
---    action_granted_move, action_granted_choose), which now share the same
---    two checks (Phases._granted_attack_refusal, Phases._granted_destination):
---      - COUNTED (amber line, bounded): an attack answer that is not a
---        painted (unit, attack_type) pair or carries an unknown attack_type
---        (V16, W6, W9 (3)); a destination that is not a position of three
---        FINITE numbers -- NaN / +-inf included (V11, W5, W8).
---      - RE-ARMED WITHOUT COUNTING (neither counts nor clears the streak):
---        an ordinary invalid move (a human's misdropped drag must never
---        forfeit a paid grant -- V14 (1)); a sub-action the Actions door
---        refused AFTER the prompt accepted it (W6 (2): a painted click must
---        never count) -- so an alternator mixing either with a counted
---        refusal stays bounded.
---      - BOUNDED BY ITS OWN RUN: the exact same refused destination resent
---        (W7) -- MAX_UNRECOGNISED_REPROMPTS consecutive resubmissions, then
---        the grant closes / declines once. Not on the shared streak, so a
---        human's occasional identical PAIR of drops never adds up.
---    Give-up: the AP grant closes like "end_granted"; the standalone prompts
---    decline like the Decline button. Neither signals.
---    STILL UNBOUNDED, and the only sender that is: one that varies its
---    invalid (well-formed, finite) destination on every answer and sends
---    nothing else -- no discriminator between a drag and a composed {x, y, z}
---    exists on the engine side. Also unbounded in principle, never
---    constructed: a painted pair the Actions door refuses every time (the
---    painter and the door run the same Combat validators).
---  * S50 V12: the two skill-target pickers (action_select_skill_target,
---    action_granted_ap_skill_target) refuse a composed target answer here.
---    Give-up: the granted one closes the grant like "end_granted" (no
---    signal). The normal picker returns to the action prompt -- and S50 W4
---    COUNTS that return against action_choose_action (re-chooses cleared
---    nothing), so a choose -> picker resubmitter ends at the choose prompt's
---    own bound with the _unrecognised_answer terminal: red line + the
---    give-up signal, no prompt up.
---
---MUST NOT THROW: every caller is a decision callback (G1).
---@param decision_type string The prompt the caller is about to re-raise.
---@param choice any The answer that was rejected — rendered scalar-only.
---@param reason string Why it was rejected, spliced into the amber line. A
---  fragment, not a sentence: "no branch handles this answer".
---@return boolean re_raise true → re-raise the prompt (and only once: the arm
---  is consumed by the next _note_prompt_raised); false → this decision type
---  has been rejected MAX_UNRECOGNISED_REPROMPTS times running, so the caller
---  must stop asking and reach its own terminal.
local function _bounded_reraise(decision_type, choice, reason)
    local n = (_unrecognised_streak[decision_type] or 0) + 1
    _unrecognised_streak[decision_type] = n
    if n > MAX_UNRECOGNISED_REPROMPTS then
        return false
    end
    if printToAll then
        printToAll(
            "[decision] "
                .. tostring(decision_type)
                .. ": "
                .. tostring(reason)
                .. " ("
                .. _render_choice(choice)
                .. ") — re-prompting.",
            REFUSAL_AMBER
        )
    end
    _reraise_pending = decision_type
    return true
end

---Beacon for a decision answer that no branch of a callback recognised.
---
---🔴 LIVE 2026-08-09, on two callbacks in this file. `deploy_equip_select`
---answered with `{ card_name = "Ring of Vitality" }` and `action_choose_action`
---answered with the bare string "attack" each fell off the END of their
---callback: State.resolve_decision had already consumed the decision, nothing
---re-prompted, and nothing printed — the phase froze with
---State.pending_decision == nil and an empty queue, recoverable only by calling
---the prompt function by hand. That is precisely the state G1 forbids
---("must never leave an unrendered decision"), reached from the answer side
---rather than the render side.
---
---Not reachable from a seat: DECISION_BTN_CHOICES only ever emits values some
---branch handles. Trivially reachable by the Stage 3 bot this project is being
---built toward, which composes its own answers — and it would hang with zero
---diagnostic.
---
---Callers print this and then RE-RAISE their own prompt (a repeated prompt is
---far cheaper than a frozen phase) — but ONLY while this returns true. The
---beacon is not the fix on its own; it is the diagnostic that names WHICH
---callback was handed WHAT, so the caller feeding it bad answers can be found
---instead of guessed at.
---
---CONTRACT, and it is not optional: a caller MUST re-raise its own prompt when
---this returns true and MUST NOT when it returns false. The `true` return arms
---_reraise_pending for exactly one raise; ignoring it only mis-counts the next
---streak, but re-raising on `false` reopens the unbounded recursion
---MAX_UNRECOGNISED_REPROMPTS exists to close.
---@param decision_type string The prompt the caller is about to re-raise.
---@param choice any The answer no branch claimed.
---@return boolean re_raise true → re-raise the prompt; false → the sender has
---  been rejected MAX_UNRECOGNISED_REPROMPTS times running, so stop asking.
---The give-up terminal for a prompt whose bound gave up and which leaves NO
---prompt up: the red chat line, then the machine-readable signal. Factored out
---of _unrecognised_answer (S50 W4) so the normal skill picker's give-up, which
---counts against action_choose_action, ends exactly the same way.
---MUST NOT THROW (G1): every caller is a decision callback.
---@param decision_type string
---@param choice any The answer that tripped the bound -- rendered scalar-only
---@param what string Fragment before "after N re-prompts": "still unhandled"
local function _give_up_terminal(decision_type, choice, what)
    if printToAll then
        printToAll(
            "[decision] "
                .. tostring(decision_type)
                .. ": "
                .. what
                .. " after "
                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                .. " re-prompts ("
                .. _render_choice(choice)
                .. ") — giving up. No prompt is up; fix whatever is answering, then re-raise it by hand.",
            { r = 1, g = 0.3, b = 0.3 }
        )
    end
    -- See _unrecognised_answer for why this signal, and why it is
    -- feature-detected.
    if State and State.note_decision_gave_up then
        State.note_decision_gave_up(decision_type, "unrecognised_answer_streak")
    end
end

local function _unrecognised_answer(decision_type, choice)
    -- S31: the count, the cap and the _reraise_pending arm all moved into
    -- _bounded_reraise so the mandatory-slot re-raise shares them. Same
    -- sequence as before -- increment first, so the give-up below still fires
    -- on the answer AFTER the last re-prompt -- and the same amber line, which
    -- that function composes from the reason fragment passed here.
    if not _bounded_reraise(decision_type, choice, "no branch handles this answer") then
        -- S50 W4: the red line + the signal below live in _give_up_terminal
        -- now (shared with the normal skill picker's give-up); the rationale
        -- stays here.
        _give_up_terminal(decision_type, choice, "still unhandled")
        -- 🔴 The chat beacon above is not a signal, and THIS is the give-up a
        -- real client actually reaches. state.lua's own give-up (the
        -- auto-resolve depth cap) is reachable only while
        -- State._decision_auto_resolver is installed — both _auto_resolve_enter
        -- call sites (state.lua:535, :997) sit inside
        -- `if State._decision_auto_resolver then`, and that hook is set by the
        -- specs and by lua/test_harness.lua and by nothing else. So in a live
        -- seated game the depth give-up is not merely rarer than this one, it
        -- is UNREACHABLE. The streak give-up is the only one that can fire in
        -- front of a player — and the sender that trips it is the Stage 3 bot,
        -- which composes its own answers, re-sends a rejected one
        -- deterministically, and cannot read chat. Leaving the reachable
        -- give-up as the silent one was exactly backwards.
        --
        -- The tag is deliberately NOT "auto_resolve_depth": a poller that can
        -- only see THAT a flow gave up cannot tell the two apart, and they need
        -- opposite responses — the depth cap means a callback re-raises its own
        -- prompt without converging, this means the sender keeps sending an
        -- answer no branch claims.
        --
        -- Feature-detected because state.lua is concatenated ahead of this file
        -- in the build but a spec may load phases alone, and because
        -- _unrecognised_answer is on a NEVER-THROWS path (G1): every caller is
        -- a decision callback. State.note_decision_gave_up is itself
        -- never-throws (it pcalls the event fire), so the call adds no new way
        -- to leave a prompt unrendered. (The call itself is in
        -- _give_up_terminal above.)
        return false
    end
    return true
end

-- =========================================================
-- Standee snap-back helper
-- =========================================================

---Snap a standee back to `pos` AND restore upright rotation. Standees can
---physically tip from collisions (e.g., dropped onto a husk) before
---validation runs; resetting rotation un-flips them. X and Z rotations are
---zeroed (un-tip); Y is preserved so the unit keeps its heading.
---@param obj userdata|nil The standee TTS object
---@param pos table {x,y,z} or {x=,y=,z=}
function Phases._snap_standee_to(obj, pos)
    if not obj or not obj.setPositionSmooth or not pos then
        return
    end
    pcall(function()
        obj.setPositionSmooth(pos)
    end)
    if obj.setRotationSmooth and obj.getRotation then
        pcall(function()
            local r = obj.getRotation() or {}
            local y = r.y or r[2] or 0
            obj.setRotationSmooth({ 0, y, 0 })
        end)
    end
end

-- =========================================================
-- Queries
-- =========================================================

---@return string Current phase name
function Phases.current()
    return State.current_phase
end

---Check if advancing to the next phase is legal.
---@return boolean ok
---@return string|nil reason Why advancing is not allowed
function Phases.can_advance()
    if State.current_phase == "setup" then
        return false, "Use Phases.start_game() to begin"
    end
    if State.current_phase == "game_over" then
        return false, "Game is over"
    end
    return true
end

-- =========================================================
-- Transitions
-- =========================================================

---Transition from setup to round 1 (deploy phase, skipping refresh).
---If Bidding module is loaded, runs terrain/husk placement → mulligan →
---setup bid first.
---
---**Order changed in S25 Stage B (divergence D1).** It used to run
---mulligan → mulligan → setup bid → placement, which put the deployment-corner
---choice (reached inside the setup-bid continuation, `bidding.lua:263`/`:294`)
---*before* a single terrain piece was on the board. `game_rules.md` §3 orders
---setup terrain → husks → … → draw hand → setup bid (`:67,72,78,92,96`), so
---you bid for a corner **knowing the layout**; the old order inverted the
---strategic content of §3.7. Ruled 2026-08-07.
---
---What made the move safe: `Placement.validate_terrain_placement`
---(`placement.lua:1313`) and `validate_husk_placement` (`:1343`) already reject
---overlap with **all four** `Config.DEPLOYMENT_CORNERS`, so placement never
---depended on which corner had been claimed.
function Phases.start_game()
    if not Bidding then
        -- Fallback for existing tests that don't load bidding
        local old = State.current_phase
        State.current_phase = "deploy"
        Events.fire("on_phase_change", old, "deploy")
        return
    end
    -- Reset per-game loss flags so a prior broken attempt doesn't linger
    State.players.player1.deck_empty_loss = nil
    State.players.player2.deck_empty_loss = nil
    ---Round 1 skips refresh entirely (game_rules.md:109): setup → deploy.
    local function _enter_deploy()
        local old = State.current_phase
        State.current_phase = "deploy"
        Events.fire("on_phase_change", old, "deploy")
    end
    ---Everything that follows placement: both mulligans, then the setup bid
    ---(which reaches the winner's zone/initiative choice and the deployment
    ---corner inside its own continuation), then deploy.
    ---
    ---Declared up here, ahead of the placement gate, because it has TWO users:
    ---it is `Placement.activate`'s `on_complete` on the normal path, and it is
    ---what the gate's refusal branch re-arms on a reload.
    local function _run_hand_and_bid()
        Bidding.start_mulligan("player1", function()
            Bidding.start_mulligan("player2", function()
                Bidding.start_setup_bid(_enter_deploy)
            end)
        end)
    end
    -- Placement gate. This USED to mean "wait, Placement.activate's
    -- on_complete will re-enter start_game" -- which is the opposite of what it
    -- means now: under the Stage B order placement is entered BY start_game,
    -- so nothing re-enters here and the gate's job is to stop a SECOND entry
    -- from trampling an in-flight placement. That happens for real: a reload
    -- mid-drag re-raises setup_ready (pending_decision is not serialized) →
    -- Setup.commit_start_game → here, and Placement.activate's first two
    -- statements are Placement.reset() + Terrain.reset(), which would wipe
    -- State.terrain_pieces while the physical pieces stay locked on the mat.
    --
    -- `_activated` is the discriminator that keeps a FRESH start working:
    -- State.init() seeds stage = "terrain_size_large" (i.e. ~= "done") on a
    -- board where nothing has been placed, and only Placement.activate sets
    -- `_activated`.
    if State.placement and State.placement.stage and State.placement.stage ~= "done" and State.placement._activated then
        if printToAll then
            printToAll("Finish terrain / husk placement before starting the game.", { 1, 0.7, 0.3 })
        end
        -- Refusing is only half the job, and skipping the other half stranded
        -- the game. Everything in `State.placement` is serialized and comes
        -- back after a reload; the `on_placement_complete` subscription that
        -- `Placement.activate` registers does NOT -- it is the only placement
        -- listener with no module-load registration (placement.lua:694 puts the
        -- husk-halo pair back and nothing puts this one back). So the reload
        -- that lands here has already destroyed the continuation, and a bare
        -- `return` also consumed the one prompt the player had left to click:
        -- they finished placing by hand, `Placement.complete()` fired
        -- `on_placement_complete` into an empty listener list, and the game sat
        -- at stage "done" / phase "setup" with no hands dealt and nothing on the
        -- HUD. It took a SECOND reload to get out. D1 makes this far easier to
        -- hit -- placement is now the first interactive step of the game.
        --
        -- Events.off first: Events.on appends without deduping on source_id
        -- (events.lua:26), so two START GAME clicks with no reload between them
        -- would otherwise stack two listeners and run the whole mulligan/bid
        -- chain twice. Registered at the default priority, exactly as
        -- Placement.activate registers it, so ui.lua's priority-2 banner-hide
        -- still runs first.
        if Events.off then
            Events.off("placement:activate_callback")
        end
        Events.on("on_placement_complete", function()
            _run_hand_and_bid()
        end, { source_id = "placement:activate_callback" })
        -- Put the stage banner back as well. It carries the "Skip rest" button
        -- (ui.lua's _show_placement_stage_banner), so without this the refusal
        -- leaves a HUD with genuinely nothing on it. Firing the existing event
        -- rather than reaching into Placement: repainting is idempotent and
        -- ui.lua's listener is the only one in the engine.
        Events.fire("on_placement_started", {
            stage = State.placement.stage,
            turn = State.placement.turn,
        })
        return
    end
    -- Guard: both decks must have cards before we start. Bailing out with a
    -- clear message is better than cascading into a false deck-empty loss.
    if #State.players.player1.deck == 0 or #State.players.player2.deck == 0 then
        printToAll(
            "Cannot start game: one or both player decks are empty. "
                .. "Load a seeker deck or import a deck for each player, then click Start the Game again.",
            { 1, 0.4, 0.4 }
        )
        return
    end
    -- Reload guard, the phases.lua half. A reload during the mulligan or the
    -- bid re-raises setup_ready with placement ALREADY complete: the gate above
    -- passes (the stage really is "done"), and re-activating would reset()
    -- every placed piece out of engine state. Placement.activate carries the
    -- matching guard on `State.placement.completed` (placement.lua:1083) --
    -- belt and braces, deliberately, so neither half alone is load-bearing.
    -- Resume where the reload interrupted us instead.
    if State.placement and State.placement.completed then
        _run_hand_and_bid()
        return
    end
    local function _enter_placement()
        if Placement and Placement.activate then
            -- Asynchronous: activate prompts both players for the D2 terrain-order
            -- roll and then waits on physical drags, so this returns with placement
            -- still in flight. _run_hand_and_bid is the on_complete continuation.
            Placement.activate({ on_complete = _run_hand_and_bid })
        else
            -- Placement-less build (several specs, and any load order where the
            -- module is absent): behave exactly as before the reorder.
            _run_hand_and_bid()
        end
    end
    -- 2026-12-23 (owner): an agent game whose connector has the game plan on
    -- opens with the agent's planning step, before anyone's first prompt (the
    -- terrain-order roll). AgentLink raises it and enters placement when it
    -- ends; with no link, no plan or no pairing it raises nothing and the game
    -- starts here exactly as before (docs/architecture/game_sequence.md).
    local link = rawget(_G, "AgentLink")
    if type(link) == "table" and link.begin_planning and link.begin_planning(_enter_placement) then
        return
    end
    _enter_placement()
end

---Advance to the next phase in sequence.
---@return string new_phase The phase after advancing
function Phases.advance()
    -- S48 (G11): an ended game does not advance. The refresh deck-out reaches
    -- this function's own `_do_refresh` call from `end_phase` and returns with
    -- the result already set; game over is announced by `on_game_over` alone
    -- (the transition fired here was `("end_phase", "refresh")`, the phase
    -- actually entered -- the same as every other `declare_winner` path).
    -- What this guard closes is every LATER call.
    if State.game_result then
        return State.current_phase
    end
    -- Clear undo on phase change
    State.clear_undo()
    -- S179 fix round (P-A): no dragged unit model outlives its phase.
    if Spells and Spells.settle_open_unit_handoff then
        Spells.settle_open_unit_handoff()
    end

    local old = State.current_phase
    local idx = PHASE_ORDER[old]
    local run_refresh = false

    if old == "setup" then
        -- Setup → refresh transition is gated on placement completion. Until
        -- on_placement_complete has fired (or the player skipped both terrain
        -- stages and finished placing husks), `advance()` is a no-op.
        if State.placement and State.placement.stage and State.placement.stage ~= "done" then
            return State.current_phase
        end
        State.current_phase = "refresh"
        run_refresh = true
    elseif old == "end_phase" then
        -- End of round → new round → refresh
        State.round = State.round + 1
        State.current_phase = "refresh"
        run_refresh = true
    elseif idx and idx < #Config.PHASES then
        State.current_phase = Config.PHASES[idx + 1]
    end

    -- S49 (CA-4): announce the transition BEFORE the phase's own automation
    -- runs, with the phase just entered. `_do_refresh` hands `Phases.advance`
    -- to the initiative bid as its continuation; when that bid resolves inline
    -- (`State._decision_auto_resolver` -- the harness hook, and a bot that
    -- answers in the same frame) the nested advance has already run refresh →
    -- deploy by the time `_do_refresh` returns. Firing afterwards from a
    -- re-read of `State.current_phase` announced `("end_phase", "deploy")` on
    -- top of the nested `("refresh", "deploy")`, and the priority-1 deploy
    -- entry listener rebuilt `State.deploy_state` a second time, discarding
    -- staged cards already paid for. Now each transition fires once, in order:
    -- `("end_phase", "refresh")`, then from the nested call `("refresh",
    -- "deploy")`. Pinned: spec/s49_ca4_ca5_spec.lua.
    --
    -- `new_phase` is captured ONCE and every later line in this frame reads
    -- the capture, never the live field: the endgame gate below had the same
    -- defect (S49 review R1) -- a nested chain that ran deploy → action →
    -- end_phase inline left the field at "end_phase" for the outer frame,
    -- which then ran `process_end_phase` a second time. Note also that
    -- `Events.fire` does not pcall its handlers, so a listener that throws on
    -- refresh entry now stops the refresh itself; no listener acts on
    -- "refresh" today.
    local new_phase = State.current_phase
    Events.fire("on_phase_change", old, new_phase)

    if run_refresh and Phases._do_refresh then
        Phases._do_refresh()
    end

    -- End phase: run endgame orchestration (relic claiming, win check). Gated
    -- on the phase THIS frame entered (see above).
    if new_phase == "end_phase" and Endgame and Endgame.process_end_phase then
        Endgame.process_end_phase(function()
            Phases.advance()
        end)
    end

    -- The phase actually reached: a nested advance may have carried the game
    -- past `new_phase` (S48's game_over return relies on this).
    return State.current_phase
end

-- =========================================================
-- Refresh automation
-- =========================================================

-- =========================================================
-- Action phase reset: clear activation tracking on entry
-- =========================================================

-- Mark placement as done so the setup→refresh gate in Phases.advance() opens.
Events.on("on_placement_complete", function()
    if State.placement then
        State.placement.stage = "done"
    end
end, { source_id = "phases:placement_complete" })

Events.on("on_phase_change", function(_, new)
    if new == "action" then
        State.current_activation = nil
        State.activation_order = {
            last_player = nil,
            -- D5: cleared on every round's entry, exactly like last_player.
            -- The initiative holder is asked again each round -- the priority-2
            -- listener below raises that prompt AFTER this reset, so its answer
            -- lands on the fresh table rather than being wiped by it.
            first_activator = nil,
            player1_done = false,
            player2_done = false,
        }
        Phases._action_mode = nil
        -- A stashed move continuation belongs to one activation in one action
        -- phase; never let one survive into the next.
        Phases._move_continuation = nil
    end
end, { source_id = "phases_action_reset", priority = 1 })

-- =========================================================
-- Action phase orchestration
-- =========================================================

--- Current action mode: nil (normal), "charge", or "shift".
Phases._action_mode = nil

--- 🔴 S44 (R-S44-4). THE FLOW SERIAL: a monotonic counter bumped by every call
--- of `Phases._prompt_action` (all branches, including its two early returns)
--- and every call of `Phases._action_after_activation`. It exists for exactly
--- one job: a QUEUE-MODE `action_choose_action` entry records the serial as it
--- was when the tail enqueued it, and its `revalidate` refuses promotion when
--- the serial has moved since -- i.e. when somebody else has already
--- re-prompted the seat or handed it over while the entry waited.
---
--- Why it is needed now: S44 taught `_action_activate`'s guard to queue the
--- action menu behind a QUEUE-PROMOTED raiser. Most such raisers owe no
--- chain-back (Hammerhaft's "may draw" is the live example), but two DID --
--- Relentless Surge and Soul Tethering both `State.enqueue_decision` on
--- `on_activation_start` and, on the SYNC arm (a bare begin_activation, a
--- direct fire), re-enter `Phases._prompt_action()` from their own callback.
--- (Since S71 the production arm runs them as drain thunks that chain back
--- through done(), and the menu is raised once after the drain.) Without the
--- serial the seat would get that chained-back menu AND the queued one at the
--- next empty-slot drain: two `action_choose_action` prompts for one
--- activation.
---
--- ⚠️ A stale entry is dropped WITHOUT the hand-off its activation-check arm
--- would otherwise fire. That is the point: something else already re-prompted
--- or handed off, and a second hand-off would advance a seat twice.
---
--- 🔴 AND IT IS EVICTED AT THE BUMP, NOT LEFT FOR THE DRAIN (S44 fix round 1,
--- amending R-S44-4). The first cut let the stale entry sit in
--- `State._decision_queue` until some later resolve left the slot empty and its
--- revalidate refused it there. `run_test all` in TTS then failed SIX scenarios
--- -- s23ui.relentless_surge_move, s23ui.relentless_surge_decline,
--- s24ui.soul_tethering_full_chain, s24ui.soul_tethering_decline_card,
--- s24ui.soul_tethering_decline_ally, s24ui.soul_tethering_decline_skill --
--- each on exactly one assertion: "no residue: decision queue", expected 0,
--- actual 1. The zero-residue invariant (a resolved flow leaves the queue
--- empty) is a project contract, not a test nit, and a queued entry that can
--- never be promoted is residue by any reading. So both bump sites call
--- `_evict_stale_action_menus` immediately after bumping. The revalidate's own
--- serial check stays as defense in depth, for a queue written from outside
--- this module (lua/test_harness.lua's snapshot/restore of the decision state).
---
--- Monotonic and never reset: only INEQUALITY is ever tested, so wrap-around
--- and cross-phase carry-over are both harmless.
Phases._flow_serial = 0

---S50 R2 (session owner's ruling, 2026-10-03): the "Undo no longer available"
---note follows ONE rule, evaluated where the action menu is offered --
---**Undo was offered on the previous action menu of this activation, is not
---offered now, and the player did not just use it** -> one dim line. It does
---not care which mechanism dropped the snapshot (the footprint predicate at
---`_prompt_action`, or an explicit `State.clear_undo()` in a skill wrapper,
---`Combat.resolve_retaliation`, an Overwatch yield, `perform_attack`).
---
---* `act`     -- the `State.current_activation` TABLE the last menu was offered
---  for. Compared by identity: `Actions.begin_activation` builds a new table, so
---  a fresh activation never inherits the previous one's offer. (`pop_undo`
---  also replaces it, which is harmless -- see `suppress`.)
---* `offered` -- `State.undo_available` as that menu was offered.
---* `suppress` -- one-shot, consumed by the next evaluation: set by the
---  `"undo"` answer (the player just used it -- "Undid last action" or the
---  refusal reason already says what happened) and by the V5 fault beacon (a
---  fault is not a game event).
---
---Written at BOTH offer sites -- the top of `_prompt_action` and its queued
---entry's `revalidate` (the HUD renders a queued menu at promotion) -- by
---`Phases._undo_note_at_menu`, so the second evaluation of one menu sees the
---first one's write and can never print a second line.
Phases._undo_note = { act = nil, offered = false, suppress = false }

---Evaluate the `Phases._undo_note` rule at an action-menu offer site, after
---that site's footprint check, and record this menu's offer.
---@param act table|nil the live `State.current_activation`
function Phases._undo_note_at_menu(act)
    local note = Phases._undo_note
    local now = State.undo_available == true
    local was = note.offered == true and act ~= nil and note.act == act
    local suppress = note.suppress == true
    note.suppress = false
    note.act = act
    note.offered = now
    if was and not now and not suppress and printToAll then
        printToAll(
            "Undo no longer available — something other than the move has happened.",
            { r = 0.7, g = 0.9, b = 1 }
        )
    end
end

---Remove every queue-mode action-menu entry the flow has moved past.
---
---Called immediately after each `Phases._flow_serial` bump -- i.e. right after a
---re-prompt or a hand-off has happened -- so by construction an evicted entry
---could never have been the only thing left to raise.
---
---WHAT IT MATCHES, and why each term is narrow:
--- * `type == "action_choose_action"` -- the only entry type this module raises
---   in queue mode from `_prompt_action`. `action_select_unit` (queued by
---   `_prompt_activate`) is NOT evicted: `_action_after_activation` bumps and
---   then enqueues one, and it carries its own revalidate plus the deferred seat
---   flip (J-3).
--- * `_serial ~= nil` -- only entries `_prompt_action` built (line ~1439 is the
---   ONE write of that field in the whole tree). A hand-seeded or third-party
---   `action_choose_action` carries no serial and is left exactly where it is.
---   ⚠️ This term is inert IN ISOLATION (measured: dropping it alone leaves the
---   suite green) because nothing currently queues a serial-less
---   `action_choose_action`. Dropping it TOGETHER with the type term is what the
---   suite catches, in two places -- spec/action_ui_spec.lua's pinned
---   "non-empty queue, empty slot" example and this session's Runefold
---   decline-stays-plain example -- because then every queued entry matches
---   `nil ~= <serial>` and the eviction empties the whole queue.
---
---NO `on_refused`, DELIBERATELY, and the queue contract is what decides it
---(`State.enqueue_decision`'s doc block, lua/state.lua): `on_refused` is OPT-IN
---and fires in exactly TWO situations, both meaning "this decision will never
---resolve" -- an unrenderable prompt once PROMOTED, or a promoted entry
---DISPLACED off the slot. An entry that never left the queue is the contract's
---plain-drop case: `State._drain_decision_queue`'s own `revalidate -> false`
---path drops without firing it, and this eviction is precisely that path run
---earlier. Firing it here would be NEW behaviour, not preserved behaviour. The
---concrete entry has no `on_refused` field at all, so there is nothing to fire
---either way -- but the reasoning is what must hold if one is ever added.
---
---`_queued` is cleared on the way out, mirroring the drain's own pop (it clears
---`_queued` before revalidate, so a dropped entry leaves with the flag down):
---a table that has left the queue's control must not read as still-queued to a
---later displacement, which would "rescue" a decision that is gone for good.
---`_drain_pass_id` is left alone, exactly as the drain's drop path leaves it.
---⚠️ THAT CLEAR IS MEASURED INERT (S44 fix round 1: removing it leaves the whole
---suite green at 5950/0) and it is kept as hygiene, not as a guard. It cannot be
---observed today because `_prompt_action`'s queue branch builds a FRESH entry
---table on every call, so an evicted table is unreferenced the moment it leaves
---the queue and no later displacement can read its flags. Recorded here so the
---next reader does not mistake it for something load-bearing -- or for dead code
---that once was.
---
---NEVER THROWS and safe to call mid-drain: `State._drain_decision_queue` has
---already `table.remove`d the entry it is working on before any callback can
---reach this, and its loop re-reads `#State._decision_queue` every iteration, so
---mutating the tail cannot skip or double-promote anything.
local function _evict_stale_action_menus()
    local queue = State and State._decision_queue
    if type(queue) ~= "table" then
        return
    end
    for i = #queue, 1, -1 do
        local entry = queue[i]
        if
            type(entry) == "table"
            and entry.type == "action_choose_action"
            and entry._serial ~= nil
            and entry._serial ~= Phases._flow_serial
        then
            entry._queued = nil
            table.remove(queue, i)
        end
    end
end

--- Work an on_move_resolved emitter still owes after yielding to a
--- `resumes_flow` prompt. Set through Phases._yield_after_move by every
--- non-forced emitter that has outstanding work: the charge tail (its bundled
--- melee attack, which would otherwise raise a `die_roll` decision over the
--- reaction prompt), Actions.execute_granted_move and the move branch of
--- Actions.execute_granted_ap_action (their `valid=true` callback, i.e. the rest
--- of the granted-action drain) and the Trample Through resolver
--- (resolver_done, i.e. the whole spell tail). The plain move / shift tails owe
--- nothing beyond _prompt_action, which the yield already defers. Popped exactly
--- once by Phases._resume_after_move, and dropped if the activation ended
--- meanwhile.
Phases._move_continuation = nil

Events.on("on_phase_change", function(_, new)
    if new == "action" then
        Phases._prompt_first_activator()
    end
end, { source_id = "phases_action_start", priority = 2 })

---D5 (`game_rules.md:148`): "Initiative player chooses who activates first
---(**or defers**)."
---
---**Defer IS choosing the opponent to go first**, so this collapses into the
---same two-button shape as D4 -- defer is a LABEL on the second button, not a
---third state. The two alternative readings were killed on analysis: "defer
---the *choice* to the opponent" is weakly dominated by both explicit options
---(nobody would ever press it), and "pass this slot and act later" is
---byte-identical to "opponent first" unless defer is repeatable mid-phase,
---which "who activates *first*" does not support.
---
---🔴 The order is forced with `State.activation_order.first_activator`, and
---deliberately **NOT** by pre-writing `last_player`. `Actions.begin_activation`
---gates the **Seize the Initiative** swift window on
---`State.activation_order.last_player == nil`; pre-writing it would produce the
---same activation order while silently disabling that window for the entire
---game, with nothing printed. `first_activator` leaves `last_player` nil, so
---the window still fires. Pinned by spec (`spec/phases_spec.lua`'s D5 block and
---`spec/actions_spec.lua`) -- it is the one failure mode every other test in
---the suite stays green through.
---
---Raised from the phase-ENTRY listener rather than the head of
---start_action_phase, so a direct `Phases.start_action_phase()` call never
---re-opens the turn-order question mid-round. Runs at priority 2, i.e. AFTER
---the priority-1 listener that rebuilds `State.activation_order` -- so the
---write below cannot be clobbered by the round reset.
---
---G1: never strands. `on_refused` starts the phase on the pre-D5 default (the
---initiative holder) when the prompt cannot be rendered.
function Phases._prompt_first_activator()
    local init_pk = State.initiative or "player1"
    local other_pk = init_pk == "player1" and "player2" or "player1"
    -- S30 W1. The engine HUD banner names State.active_player (ui.lua's
    -- engineActivePlayer, "P<n> Turn"). Nothing wrote it on the deploy -> action
    -- transition -- Phases.start_action_phase does, and that runs only AFTER
    -- this prompt is answered -- so for the whole life of the prompt the banner
    -- carried whichever seat deployed LAST while the prompt beneath it was
    -- addressed to the initiative holder.
    --
    -- MEASURED LIVE 2026-08-16, clean push driven through the mod's own startup
    -- chain: banner "Round: 1 | Phase: ACTION | P2 Turn" directly above
    -- "P1 Red -- FIRST ACTIVATION -- you hold initiative: who activates first?".
    -- Both statements are true about different variables; the player is told to
    -- act by one and told it is not their turn by the other.
    --
    -- 🔴 This writes active_player and NOTHING ELSE. It must not touch
    -- State.activation_order.last_player: Actions.begin_activation gates the
    -- Seize the Initiative swift window on that being nil, so pre-writing it
    -- would give the same activation order while silently disabling the window
    -- for the whole game, with nothing printed. Pinned by spec.
    State.active_player = init_pk
    local started = false
    local function start(first)
        if started then
            return
        end
        started = true
        if State.activation_order then
            State.activation_order.first_activator = first
        end
        Phases.start_action_phase()
    end
    State.set_pending_decision({
        type = "action_first_activator",
        player_key = init_pk,
        context = { initiative_player = init_pk, other_player = other_pk },
        on_refused = function()
            start(init_pk)
        end,
        callback = function(choice)
            -- Test the FIELD, never the table (G4).
            local first = type(choice) == "table" and choice.first or nil
            if first ~= "player1" and first ~= "player2" then
                first = init_pk
            end
            start(first)
        end,
    })
end

---Entry point: determine first activating player and prompt.
function Phases.start_action_phase()
    -- Rebuild engaged pairs from current positions. Nothing else does this
    -- on the deploy → action transition, so without the refresh the first
    -- action of the round sees an empty _engaged_pairs and silently skips
    -- retaliation checks (points 3/4 from the 2H-15 carry-over list).
    if Engagement and Engagement.update then
        Engagement.update()
    end

    local next_pk = Actions.get_next_activating_player()
    if not next_pk then
        -- No units to activate — auto-advance
        Phases.advance()
        return
    end
    State.active_player = next_pk
    Phases._prompt_activate(next_pk)
end

---Gather activatable units for a player and set the selection decision.
---@param pk string "player1"|"player2"
---@param opts table|nil `{ queue = true }` — see Phases._prompt_action. Forwarded
---  from the two action tails through `_handoff_if_activation_ended` /
---  `_action_after_activation` so the OPPONENT's unit picker cannot displace a
---  prompt the outgoing seat has not answered yet.
---
---R28-b (S79, register R-28): NO proactive-swift window here, between
---activations. A cast "between activations" is equivalent to one at the next
---quiet point -- the opponent's at the next activation's first menu
---(Phases._prompt_action's window), the active player's from their own menu --
---so this picker stays a single prompt. See the R28 block in
---effects/spells_swift.lua.
function Phases._prompt_activate(pk, opts)
    -- S48 (G11 / CA-3): no picker for a game that has ended. Before the streak
    -- note, so a post-game re-raise is not mistaken for a re-prompt either.
    -- Observable: no `Bridge.show_activate_buttons` paint, nothing in the slot.
    if State.game_result then
        return
    end
    _note_prompt_raised("action_select_unit")
    -- Collect non-exhausted units owned by this player
    local activatable = {}
    for uid, unit in pairs(State.units) do
        if unit.owner == pk and not unit.exhausted then
            table.insert(activatable, { unit_id = uid, card_name = unit.card_name, guid = unit.guid })
        end
    end

    if #activatable == 0 then
        -- Player has no units left — mark done and proceed
        -- (S51 CA-33: belt-and-braces no-op; Actions._update_player_done now derives this flag)
        State.activation_order[pk .. "_done"] = true
        Phases._action_after_activation(pk, opts)
        return
    end

    -- 🔴 S43 fix round 3 (B3): PAINTED WITH THE PROMPT, not before it. In queue
    -- mode this entry can sit behind the OUTGOING seat's own prompt, and the
    -- Activate buttons belong to the incoming seat — painting them at build time
    -- put the next player's clickable buttons on the board while the previous
    -- player was still answering. Called from the plain raise below, and from
    -- the queued entry's `revalidate` (the drain's last step before promotion).
    local function paint_activate_buttons()
        if Bridge and Bridge.show_activate_buttons then
            Bridge.show_activate_buttons(pk, activatable)
        end
    end

    ---@param choice any
    local function on_answer(choice)
        if Bridge and Bridge.clear_unit_buttons then
            Bridge.clear_unit_buttons()
        end
        if type(choice) == "table" and choice.unit_id then
            Phases._action_activate(pk, choice.unit_id)
            return
        end
        -- G1 fall-through. Same shape as the two confirmed-live freezes
        -- (action_choose_action, deploy_equip_select): this used to end
        -- here, and the action phase had no prompt and no queue entry left.
        -- Re-raising is safe and cheap — _prompt_activate re-derives the
        -- activatable list from live state, and its own empty-list branch
        -- hands the seat off rather than looping.
        if _unrecognised_answer("action_select_unit", choice) then
            -- No `opts`: the resolve that routed here cleared the slot.
            Phases._prompt_activate(pk)
        end
    end

    -- Payload spelled out at both raises — see Phases._prompt_action.
    if opts and opts.queue then
        State.enqueue_decision({
            type = "action_select_unit",
            player_key = pk,
            context = { activatable = activatable },
            callback = on_answer,
            -- 🔴 S43 fix round 3 (B1 + B2). A queued picker describes a world
            -- that can move while it waits, and it carries the SEAT CHANGE.
            --
            -- B2: `_action_after_activation` no longer flips
            -- `State.active_player` when it defers — `lua/ui.lua`'s HUD paints
            -- the "P1 Turn / P2 Turn" badge straight off that field, so flipping
            -- it at queue time named the INCOMING seat for the whole length of
            -- the outgoing seat's draw prompt. The flip belongs to the moment
            -- the picker actually appears, which is here: state.lua's contract
            -- says `revalidate` runs immediately before promotion and may mutate
            -- state to recompute.
            --
            -- B1: and it can refuse. A phase advance raises the end phase's
            -- own prompts, so dropping there is always safe. The "a different
            -- seat is due" drop is safe only under an invariant that S51
            -- CA-33 made load-bearing:
            --
            -- 🔴 S51 F14. `_done` flags used to be a one-way latch, so `due`
            -- could only move AWAY from a finished seat, and a seat no longer
            -- due meant an activation began while we waited (its raiser owns
            -- the prompt). They are now DERIVED both ways
            -- (`Actions._update_player_done`), so an UN-EXHAUST landing while
            -- this entry waits can make the OTHER seat due -- and nothing
            -- raises that seat's picker: dropping here would leave the action
            -- phase with no prompt (a freeze). Today no un-exhaust source fires
            -- at a hand-off: Endless Rage fires only inside `begin_activation`
            -- (an activation is live, no picker is queued), Second Wind is
            -- mid-activation, and refresh/deploy run outside the action phase.
            -- So the drop stays (no behaviour change), and the red beacon below
            -- makes a future source that breaks the invariant VISIBLE: it fires
            -- only when no activation is live and no picker for the due seat is
            -- pending or queued -- i.e. when the drop really strands the phase.
            -- The seat is NOT flipped on a refusal, deliberately: the deferred
            -- flip belongs to this entry.
            revalidate = function(entry)
                if State.current_phase ~= "action" then
                    return false
                end
                local due = Actions and Actions.get_next_activating_player and Actions.get_next_activating_player()
                if due ~= nil and due ~= entry.player_key then
                    local owned = State.current_activation ~= nil
                    local pd = State.pending_decision
                    if pd and pd.type == "action_select_unit" and pd.player_key == due then
                        owned = true
                    end
                    for _, q in ipairs(State._decision_queue or {}) do
                        if q.type == "action_select_unit" and q.player_key == due then
                            owned = true
                        end
                    end
                    if not owned and printToAll then
                        printToAll(
                            "[Engine] BEACON F14: a queued activation picker for "
                                .. tostring(entry.player_key)
                                .. " was dropped because "
                                .. tostring(due)
                                .. " became due while it waited, and nothing raises "
                                .. tostring(due)
                                .. "'s picker -- the action phase has no prompt. A unit was "
                                .. "probably un-exhausted at a hand-off.",
                            { 1, 0.3, 0.3 }
                        )
                    end
                    return false
                end
                State.active_player = entry.player_key
                -- 🔴 N1 (fix round 4): THE REPAINTS ARE pcall'd, THE DECISIONS
                -- ARE NOT. This body runs inside the drain's own pcall, where a
                -- throw is indistinguishable from `return false` — so a fault in
                -- a HUD repaint or a Bridge button paint would silently DROP the
                -- picker, leaving the action phase with no prompt, an empty
                -- queue and the seat badge already flipped. Same rule as the
                -- deploy entry's B4 pcall: a failed repaint must never cost the
                -- player a prompt. `Bridge._render_overlays` reaches
                -- `Global.setVectorLines` with no internal pcall and stale TTS
                -- userdata throws a CLR NRE there, which is the concrete route.
                if UI_Engine and UI_Engine.update then
                    pcall(UI_Engine.update)
                end
                pcall(paint_activate_buttons)
                return true
            end,
        })
    else
        paint_activate_buttons()
        State.set_pending_decision({
            type = "action_select_unit",
            player_key = pk,
            context = { activatable = activatable },
            callback = on_answer,
        })
    end
end

---Begin activation for a selected unit and prompt for an action.
---@param pk string
---@param uid string
function Phases._action_activate(pk, uid)
    -- S48 (G11 / CA-3): a unit-activate click after the result begins nothing
    -- and re-prompts nothing. Without this the refusal branch below re-raised
    -- `_prompt_activate` forever for a caller that answers decisions directly.
    if State.game_result then
        return
    end
    -- 🔴 S33 STAGE C -- A CONTINUATION, NOT A RETURN VALUE. This is the ONE
    -- production caller of Actions.begin_activation, and the three timing
    -- windows in there (first_activator_declared, enemy_activation_start,
    -- action_phase_any) can now suspend on a responder. Everything that used to
    -- follow the call inline is the continuation's body: it runs once, when the
    -- activation has genuinely begun (or been seized), and not one frame before.
    --
    -- The seize branch below is exactly why this could not stay a plain return.
    -- `{valid=false, seized=true}` is now decided by a swift the OPPONENT plays
    -- during the window, so the value is not available until they answer.
    Actions.begin_activation(uid, function(result)
        if not result.valid then
            if printToAll then
                if result.seized then
                    -- actions.lua's seize return carries no `reason`, so the
                    -- generic line below would print "Cannot activate: unknown" for
                    -- the one refusal a player most needs explained.
                    printToAll(
                        "Initiative seized by " .. tostring(result.new_initiative) .. " — they activate first.",
                        { r = 1, g = 0.8, b = 0.4 }
                    )
                else
                    printToAll("Cannot activate: " .. (result.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
                end
            end
            -- 🔴 Re-ask WHOSE turn it is; never re-prompt `pk` on faith.
            -- Actions.begin_activation opens the `first_activator_declared` window
            -- (Seize the Initiative) before it mutates anything, and a seize returns
            -- `{ valid = false, seized = true }` having just handed the round's
            -- first activation to the opponent. Re-prompting `pk` offered the seat
            -- that lost the initiative its own units forever, and every click came
            -- back "not this player's turn to activate" — a wedge, because nothing
            -- else raises a prompt. For every ordinary refusal (exhausted unit,
            -- Frenzied ally first, ...) this is a no-op: nothing moved, so
            -- get_next_activating_player returns `pk` again. `or pk` covers the
            -- both-players-done nil, where _prompt_activate hands off.
            Phases._prompt_activate(Actions.get_next_activating_player() or pk)
            return
        end
        -- An on_activation_start handler can defeat the activating unit itself
        -- (Dire / Noxious Fumes damaging the activating enemy; Decaying self-damage).
        -- Combat.process_defeat then tears down State.current_activation, so the
        -- activation is already over. Hand off the turn rather than falling through
        -- to _prompt_action(), which silently returns on the nil activation and
        -- leaves the UI frozen with no next-player prompt. Twin of the
        -- move/retaliation free-hit handling in Phases._resume_after_move.
        --
        -- 🔴 S44: `{ queue = true }`, BECAUSE THE DEFEAT IS A KILL SITE. Dire /
        -- Noxious Fumes belong to the OPPOSING seat (killer = the aura source);
        -- Decaying is the activating unit's OWN (killer nil) and Hazardous is
        -- unowned (killer nil). Either way the opposing seat's Liastrum
        -- Transmuter / Chaotic Impulse free cast can equip with
        -- `reason = "play"`, leaving THEIR Hammerhaft offer promoted inline. A
        -- plain hand-off displaced it and the offer surfaced a round late.
        -- `defer_seat` (J-3) already handles the case where that live prompt
        -- belongs to the INCOMING seat: the badge flips immediately there, and
        -- the picker queues behind the offer either way. (S71: these kills now
        -- land inside begin_activation's on_activation_start DRAIN, which runs
        -- before this continuation -- so the activation is already over here.)
        --
        -- The `hide_movement_range` below stays where it is -- the teardown is
        -- immediate, only the next PROMPT waits. This branch deliberately does
        -- NOT clear_undo: `_action_after_activation` does it in the funnel.
        if not State.current_activation then
            if Bridge and Bridge.hide_movement_range then
                Bridge.hide_movement_range()
            end
            Phases._action_after_activation(pk, { queue = true })
            return
        end
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        if Bridge and Bridge.show_movement_range then
            Bridge.show_movement_range(uid)
        end
        -- An on_activation_start handler may have raised its own prompt.
        -- Don't clobber it: the legacy/relic decision would flash for an
        -- instant and be immediately overwritten by the normal
        -- action_choose_action prompt.
        --
        -- ⚠️ THE 2026-05-16 LIVE REPORT THIS GUARD WAS BUILT FOR -- "Everkeep
        -- Reliquary's swap prompt never reaching the seat" -- IS NOT WHAT KEEPS
        -- IT HERE, and S44's fix rounds 1 and 2 both repeated that claim before
        -- review round 1 measured it false. Everkeep is "handled as an ACTIVE
        -- relic ... Intentionally NOT registered as a Legacy handler"
        -- (effects/legacies.lua, `Legacies._handlers` entry 20 is a comment, not
        -- a registration); its only caller is a relic-slot button click in
        -- lua/ui.lua, which runs `State.clear_pending_decision()` first and so
        -- fires from inside a live `action_choose_action` -- long after this
        -- line. It cannot be in the slot here.
        --
        -- WHICH ARM DEPENDS ON HOW THE PROMPT GOT INTO THE SLOT (S44,
        -- ruling R-S44-4):
        --
        --   * A PLAIN raiser (State.set_pending_decision) -> return, and let it
        --     keep the chain-back it owes. Queueing a menu behind it would hand
        --     the seat TWO.
        --     🔴 THIS ARM IS DEFENSE IN DEPTH: THERE IS NO KNOWN PLAIN RAISER.
        --     Every listener on the three windows that reach this continuation
        --     was read in review round 1. `on_activation_start`: Relentless
        --     Surge and Soul Tethering (both State.enqueue_decision), Runefold
        --     Acquisition (sets a flag), Martyr's Vexillum (an aura heal),
        --     Hazardous terrain (damage), and Templates' on-activate /
        --     on-activate-aura handlers (damage, healing, flags). None raises a
        --     decision plainly. Since S71 this continuation runs only AFTER
        --     begin_activation has DRAINED the fire's queued thunks, and those
        --     thunks raise prompts of their own -- Surge / Soul Tethering, the
        --     section 14.4 order prompts, Protection's damage_absorb and the
        --     damage_about_to_be_dealt window on a Fumes / Dire / Decaying /
        --     Hazardous hit -- each answered before its done(), so on this arm
        --     the slot is normally EMPTY here.
        --     `enemy_activation_start` and `action_phase_any` reach here only
        --     through SpellsSwift.check_timing_window continuations
        --     (lua/actions.lua), which resolve the swift's own prompt before
        --     begin_activation's continuation runs.
        --     ⚠️ SO DO NOT READ THIS ARM AS "a plain raiser exists and is safe".
        --     A NEW plain raiser on these windows with no chain-back would hit
        --     this `return` and freeze the phase exactly as (f) describes: the
        --     activation set, the unit exhausted, no prompt, an empty queue. If
        --     you are adding one, give it the chain-back or enqueue it.
        --
        --   * A QUEUE-PROMOTED raiser (State.enqueue_decision stamps
        --     `_queued`, which survives promotion -- State._drain_decision_queue
        --     re-sets it immediately before State.set_pending_decision, and
        --     nothing clears it until the resolve) MAY OWE NOTHING.
        --     Hammerhaft's Heritage is the live example: EffectRegistry.
        --     equip_attachment enqueues its "may draw" offer from inside a
        --     `reason = "play"` equip, the slot here is empty so it promotes
        --     INLINE, and its callback draws a card and stops. Returning left
        --     `current_activation` set, the unit exhausted, no prompt and an
        --     empty queue: NEITHER SEAT COULD ACT for the rest of the game.
        --     Raise the menu through the QUEUE so it waits behind the offer
        --     instead of being skipped forever.
        --
        -- 🔴 THE HISTORY, because the shape below looks like something that was
        -- already tried and reverted, AND IT IS NOT THE SAME SHAPE. An earlier
        -- revision (Task B1) made this guard check State._decision_queue: if
        -- anything was QUEUED, yield. That was wrong, and the way it was wrong
        -- is the thing to remember -- State._drain_decision_queue only promotes
        -- an entry into State.pending_decision, it NEVER calls
        -- Phases._prompt_action(). So yielding to a queued-but-not-yet-promoted
        -- entry stranded the activation exactly as described above, and the
        -- explicit pre-recheck drain bolted on to patch a narrow case of it was
        -- itself unguarded against a throwing revalidate unwinding this
        -- function before _prompt_action ever ran. spec/action_ui_spec.lua pins
        -- the case that arm must NOT special-case: a NON-EMPTY QUEUE with an
        -- EMPTY SLOT still fires the menu, unconditionally and plainly.
        --
        -- The arm below reads the SLOT, never the queue, and it does not yield
        -- -- it still raises the menu, through State.enqueue_decision. So the
        -- failure mode that killed the old arm cannot recur: the menu is in the
        -- system either way, and the queue's own drain promotes it the moment
        -- the offer is answered.
        --
        -- And a queue-promoted raiser is still ALLOWED to chain back. Relentless
        -- Surge and Soul Tethering (effects/legacies.lua) re-enter
        -- Phases._prompt_action() from their own callback ON THE SYNC ARM ONLY
        -- (a bare begin_activation / a direct fire); since S71 this
        -- continuation's arm runs them as drain thunks whose chain-back is
        -- done(), so they no longer reach here holding the slot. A chain-back
        -- would be a duplicate menu, so the queue-mode entry carries
        -- `Phases._flow_serial` and declines promotion when the flow has moved
        -- past it -- see that field's doc block.
        --
        -- The opt-in pattern the on_move_resolved side uses instead
        -- (Phases._yield_after_move: the raiser marks itself `resumes_flow` and
        -- contractually re-enters the flow from its own callback) is still the
        -- right one for a raiser that OWNS a UI branch. It is not available
        -- here, because the raiser this arm exists for lives in
        -- effects/registry.lua and owes nothing.
        --
        -- ⚠️ AND THE MENU YIELDS (S44 fix round 2). `{ yield = true }` stamps
        -- `yield_to_queue` on the entry, so `State._drain_decision_queue`
        -- promotes it LAST. A queue-promoted raiser may own a CHAIN, enqueuing
        -- each next step from the previous step's callback -- Soul Tethering
        -- does -- and enqueue appends to the tail while the drain pops the head,
        -- so plain FIFO promoted this menu ahead of that step 2 and derailed the
        -- chain in three in-TTS scenarios. See State.enqueue_decision's doc
        -- block for the flag, and note that NO S43 tail may set it.
        if State.pending_decision then
            if not State.pending_decision._queued then
                return
            end
            -- 🔴 `yield = true` (S44 fix round 2), and this is the ONLY site that
            -- passes it. A queue-promoted raiser may own a CHAIN, enqueuing each
            -- next step from the previous step's callback (Soul Tethering's
            -- `prompt_ally`) -- and `enqueue_decision` appends to the tail while
            -- the drain pops the head, so plain FIFO promoted THIS menu ahead of
            -- that step 2 and derailed the chain. Measured in TTS: three s24ui
            -- Soul Tethering scenarios failed on "step 2 of 3 is up | expected
            -- soul_tethering_ally | actual action_choose_action", while the one
            -- that declines at step 1 (never enqueuing a step 2) passed.
            Phases._prompt_action({ queue = true, yield = true })
            return
        end
        Phases._prompt_action()
    end)
end

---Resume the activating player's flow after an on_move_resolved handler ran.
---A handler may have defeated the mover (Hazardous terrain; process_defeat then
---clears State.current_activation). _prompt_action() silently returns on a nil
---activation, leaving the UI frozen with no next-player prompt, so hand the seat
---over instead. Undo goes with it: the snapshot _action_move pushed (a Shift
---rides on it; it never pushes) belongs to an activation that is now over, and Actions.end_activation
---(the usual place it is cleared, actions.lua:279) early-returns because
---process_defeat already nil'd the activation.
---
---A handler may also have raised a prompt of its own. The yield here is
---deliberately OPT-IN rather than a blanket `if State.pending_decision then
---return end`. Phases._action_activate can afford that blanket form on its
---PLAIN arm only because no plain raiser is known to reach it at all (its own
---block has the measured listener walk — ⚠️ and NOT, as this sentence said
---until S44 fix round 3, "because Everkeep Reliquary always chains back":
---Everkeep is an active relic, is deliberately not registered as a Legacy
---handler, and cannot be in that slot). Since S44 that guard queues the menu
---behind a QUEUE-PROMOTED raiser instead of returning.
---
---The on_move_resolved chain is mixed: a raiser that owns a UI branch and
---resumes the move flow from its own callback marks its decision
---`resumes_flow = true` and we hand it the slot (Overwatch,
---effects/templates.lua). An unmarked raiser keeps getting clobbered on
---purpose: losing a reaction that was never wired up beats stranding the turn
---on a decision the player cannot see or click. (Compare
---SpellsSwift.check_timing_window's own freeze guard, effects/spells_swift.lua
---:953, which refuses to raise an unrenderable decision for the same reason.)
---
---⚠️ LAST WAIL WAS THE EXAMPLE NAMED HERE AND IT WAS WRONG ON EVERY COUNT
---(S44 fix round 3, review round 1). The sentence said it has "no
---UI_Decision.show branch", cited `effects/legacies.lua:1605`, and claimed it
---"keeps getting clobbered" on this very chain. Measured: it IS renderable
---(`UI_Decision._show_last_wail`, lua/ui.lua); it is registered on
---`on_lethal_damage`, NOT `on_move_resolved`, in `Legacies._register_last_wail`
---(line ~5676, not 1605); and it is raised with `State.enqueue_decision` from
---inside a `run(done)` continuation — so it is queued, it suspends its emitter,
---and it was never in the clobber race this paragraph described. No replacement
---example is offered because none was found: the unmarked-clobber policy is the
---DEFAULT, not something a shipped raiser currently exercises here.
---
---An emitter with work still outstanding when it yields stashes it in
---Phases._move_continuation (via Phases._yield_after_move); we pop it here
---instead of re-prompting, and drop it if the activation ended. That is how the
---non-tail emitters — Actions.execute_granted_move, the move branch of
---Actions.execute_granted_ap_action, the Trample Through resolver — resume the
---flow they own rather than having this function guess at _prompt_action.
---@param owner string Seat to hand off to if the activation ended
function Phases._resume_after_move(owner)
    local continuation = Phases._move_continuation
    local owns_handoff = Phases._move_continuation_owns_handoff
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil

    -- S72 (register S-20, review B-1): a stash that owns its own hand-off runs
    -- even when the activation ended underneath the raiser's chain -- see
    -- _yield_after_move. Its chain reaches the activation-ended hand-off itself
    -- (perform_attack cancels on a dead attacker and _action_attack's tail hands
    -- off), so handing off HERE as well would hand off twice.
    if continuation and owns_handoff and not State.current_activation then
        continuation()
        return
    end

    -- 🔴 S44: BOTH TERMINALS RAISE THROUGH THE QUEUE. A move is a kill site --
    -- a lethal Hazardous tick inside the on_move_resolved drain
    -- (effects/terrain.lua) or an Overwatch shot (effects/templates.lua) -- and
    -- a kill lets Liastrum Transmuter / Chaotic Impulse free-cast a channel that
    -- equips with `reason = "play"`, which promotes Hammerhaft's "may draw"
    -- offer INLINE. `_yield_after_move` below cannot help: it yields only for
    -- `resumes_flow` entries and the draw offer carries none. So a plain raise
    -- here displaced it, the rescue put it back on the queue head, and it sat
    -- there until a resolve left the slot empty -- which does not happen again
    -- until round 2's refresh. With nothing pending the queue is empty and both
    -- promote inline, so an ordinary move is unchanged.
    if Phases._handoff_if_activation_ended(owner, { queue = true }) then
        return
    end
    if Phases._yield_after_move(continuation, { owns_handoff = owns_handoff }) then
        -- The raiser owns the slot; its callback re-enters _resume_after_move.
        -- Handing the outstanding work back means that re-entry still finds it
        -- (the owns_handoff mark travels with it).
        return
    end
    if continuation then
        -- 🔴 NOT CONVERTED, DELIBERATELY. The continuation belongs to the
        -- emitter that yielded (Actions.execute_granted_move, the move branch of
        -- Actions.execute_granted_ap_action, the Trample Through resolver) and it
        -- owns its OWN terminal. Queueing anything here would hand the flow a
        -- prompt on top of the one its owner is about to raise.
        continuation()
        return
    end
    Phases._prompt_action({ queue = true })
end

---Hand the seat over when a resolution tail outlived its activation.
---Shared by every tail that can regain control after State.current_activation
---was nil'd underneath it: the three move tails (via _resume_after_move) plus
---the spell tail (_action_spell.on_spell_done) and the AP-skill tail
---(_action_skill). Those two used to be bare `if State.current_activation then
---... end` with no else, which was harmless while nothing could kill the ACTIVE
---unit mid-resolution — but S21's Hazardous tick runs the full defeat pipeline,
---so a spell or skill that moves the active unit onto lethal terrain now nils
---the activation and the tail fell through raising nothing at all.
---Undo goes with the seat: the snapshot belongs to an activation that is over,
---and Actions.end_activation (the usual place it is cleared) early-returns
---because process_defeat already nil'd the activation.
---@param owner string Seat the finished activation belonged to
---@param opts table|nil `{ queue = true }` — forwarded to the OPPONENT's unit
---  picker so the hand-off cannot displace a prompt the OUTGOING seat still
---  owes an answer to. The teardown itself (undo clear, overlay hide, seat
---  advance) still runs immediately; only the next PROMPT waits.
---@return boolean handed_off True when the activation was gone and the seat moved on
function Phases._handoff_if_activation_ended(owner, opts)
    if State.current_activation then
        return false
    end
    if Bridge and Bridge.hide_movement_range then
        Bridge.hide_movement_range()
    end
    State.clear_undo()
    Phases._action_after_activation(owner, opts)
    return true
end

---Yield the decision slot to an on_move_resolved raiser that promises to
---resume the flow itself (`resumes_flow`), stashing whatever work the caller
---still owes so Phases._resume_after_move can pop it when the reaction chain
---ends.
---
---Every non-forced on_move_resolved emitter needs this, not just the three
---action tails: Actions.execute_granted_move, the move branch of
---Actions.execute_granted_ap_action and the Trample Through resolver all fire
---the event and then continue synchronously, which overwrites the Overwatch
---prompt one statement after it was raised (and, since the decision carries
---player_key, hot-seats the holder in and straight back out again).
---
---QUEUE-AWARE (S25 A1 review round 2). This used to read State.pending_decision
---alone, which was exact while every raiser raised PLAINLY -- a plain raise
---always lands in the slot synchronously. Overwatch now ENQUEUES (G1/G2), so
---when the slot is already occupied as the handler runs, the entry sits on
---State._decision_queue unpromoted and a slot-only check reads "nothing to
---yield to": the emitter's tail resumes the mover, and the prompt's own
---continue_chain() resumes it a SECOND time when it is finally promoted and
---answered (double _prompt_action, double pop of the stashed continuation).
---Scan the queue too, mirroring _overwatch_prompt_outstanding in
---effects/templates.lua, which was taught the same lesson by the same change.
---
---`opts.owns_handoff` (S72, register S-20 -- review lens A's B-1): the stashed
---work is the terminal of something that OUTLIVES the activation -- Rush of
---Salvation's `resolver_done`, whose attack chain cancels on a dead attacker
---("attacker no longer exists") and hands the seat off from its own tail. When
---the activation ends inside the raiser's chain (the Overwatch shot kills a
---Death Throes absorber whose AoE kills the attacker), _resume_after_move runs
---such a stash INSTEAD of handing off itself; dropping it left the swift
---mid-resolution (echo spent, card in hand, a leaked frame, the reaction window
---open into the next activation). The move tails and the granted moves do NOT
---set it: their stash is work inside the activation, and the hand-off here is
---the right end for it.
---@param continuation function|nil Work to run once the raiser's chain finishes
---@param opts table|nil { owns_handoff = boolean }
---@return boolean yielded True when the caller must return and do nothing else
function Phases._yield_after_move(continuation, opts)
    local outstanding = State.pending_decision ~= nil and State.pending_decision.resumes_flow == true
    if not outstanding then
        for _, entry in ipairs(State._decision_queue or {}) do
            if type(entry) == "table" and entry.resumes_flow then
                outstanding = true
                break
            end
        end
    end
    if not outstanding then
        return false
    end
    Phases._move_continuation = continuation
    Phases._move_continuation_owns_handoff = (opts ~= nil and opts.owns_handoff == true) or nil
    return true
end

---The standee buttons of the active unit's action menu. In Charge mode (S237
---round 2): a "Charge" button on every enemy the charge aid rings
---(Bridge.show_charge_buttons -- none for a bot seat), and NO attack Target
---button, so one standee never carries both. Otherwise the attack Target
---buttons: suppressed under a Single Minded move lock (dead clicks), and
---painted only when the menu's attack could be paid for (S193 item 6.2 / R14:
---the AP an attack costs, or Single Minded's free attack). Called by
---Phases._prompt_action and by the Charge toggle (main.lua), which clears
---first, so leaving Charge mode puts the Target buttons back.
---@param uid string
---@param targets table[]|nil Phases._get_valid_attack_targets(uid) (computed when nil)
function Phases.paint_action_targets(uid, targets)
    local act = State.current_activation
    if not act or act.unit_id ~= uid or not Bridge then
        return
    end
    if Phases._action_mode == "charge" then
        -- Round 3 (R5): Bridge.show_charge_buttons paints only while the live
        -- decision is this unit's own menu (Bridge.charge_aid_unit); a menu
        -- queued behind another prompt gets them when it is promoted (the
        -- render repaints them).
        if Bridge.show_charge_buttons then
            pcall(Bridge.show_charge_buttons, uid)
        end
        return
    end
    targets = targets or Phases._get_valid_attack_targets(uid)
    local sm_move_locked = act.single_minded and act.sm_choice == "move"
    local attack_affordable = (tonumber(act.ap) or 0) >= (Config.AP_COST_ATTACK or 1)
        or (Actions and Actions.sm_free_attack_available and Actions.sm_free_attack_available(uid))
    if not sm_move_locked and attack_affordable and Bridge.show_attack_target_buttons and #targets > 0 then
        -- S135 fix round: painted through the pair-aware list, so a button
        -- whose enemy can ALSO be shot carries `also_ranged` (the
        -- split "Melee" / "Ranged" button, S139; main.lua onUnitTargetRangedClick).
        -- Only the PAINT changes: context.targets stays the menu's own
        -- list. pcall'd: the extra ranged checks reach LoS / standee reads.
        local ok_paint, paint = pcall(function()
            return Phases._paint_targets(Phases._get_granted_attack_targets(uid))
        end)
        Bridge.show_attack_target_buttons((ok_paint and type(paint) == "table") and paint or targets, "attack")
    end
end

---Show an informational prompt for the currently activated unit's actions.
---Displays AP, and target buttons on enemies for attack selection.
---
---🔴 `opts.queue` (S43 / CA-50 fix round 2) raises `action_choose_action`
---through `State.enqueue_decision` instead of `State.set_pending_decision`.
---⚠️ THE "EXACTLY TWO CALL SITES" THIS LINE USED TO NAME (the spell tail's
---`on_spell_done` and the skill tail's `use_skill` callback) IS OUT OF DATE:
---S43's later rounds and S44 brought it to nine — add the attack tail, the
---charge tail, the Reforge picker's two arms, Fang's two arms, Runefold's cast
---tail, `_resume_after_move` and `_action_activate`'s guard. The current list is
---the queue-mode rows of the call table in
---`.superpowers/sdd/s44/stage-C-report.md`.
---
---Why: a play can equip an item (Barter, Call to Arms, Reforge), and
---`EffectRegistry.equip_attachment` promotes Hammerhaft's Heritage's "may draw"
---prompt INLINE. This function then displaced it with a plain raise. The
---displaced entry IS rescued to the queue head, but the drain only promotes
---when a later resolve leaves the slot EMPTY — and `action_choose_action`'s
---own callback always raises the next prompt, so the slot is never empty again
---until round 2's refresh. The offer arrived a round late (in hot-seat, a seat
---yank mid-phase) or was dropped by its `revalidate`. Queueing puts the seat's
---own prompt first and this one behind it; with nothing pending the queue is
---empty and this promotes INLINE, so the ordinary activation is unchanged.
---
---🔴 `opts.yield` (S44 fix round 2) additionally stamps `yield_to_queue = true`
---on the queued entry, so the drain promotes it LAST. Passed from exactly ONE
---site — `_action_activate`'s guard — and the reasoning for why no tail may pass
---it is on the entry field itself and in `State.enqueue_decision`'s doc block.
---Meaningless without `queue`.
---@param opts table|nil `{ queue = true }` to raise through the decision queue;
---  `{ queue = true, yield = true }` to additionally yield to anything enqueued
---  after it (guard-only — see above)
function Phases._prompt_action(opts)
    -- 🔴 S44 (R-S44-4). FIRST STATEMENT, BEFORE EVERY BRANCH -- the two early
    -- returns below (no activation, no unit) included. See `Phases._flow_serial`
    -- for what the counter is for. A queued entry's claim is "nobody has
    -- re-prompted this seat since I was raised", and an early return is still
    -- this flow taking its turn at the wheel.
    Phases._flow_serial = Phases._flow_serial + 1
    -- S179 fix round (P-A): every cast door ends back here (or at activation
    -- end / a phase change): a dragged unit model no resolver claimed goes
    -- home (Spells.settle_open_unit_handoff; a no-op without a hand-off).
    if Spells and Spells.settle_open_unit_handoff then
        Spells.settle_open_unit_handoff()
    end
    -- ...and EVICT, rather than leaving residue for the drain (fix round 1; the
    -- six in-TTS zero-residue failures are named in `_flow_serial`'s block).
    -- Runs before the queue-mode raise at the bottom of this function, so the
    -- entry this call is about to build -- which carries the serial as it now
    -- stands -- can never be its own victim.
    _evict_stale_action_menus()
    _note_prompt_raised("action_choose_action")
    -- S50 CA-10 (ruling R-S50-1): only a MOVE is undoable, and only while
    -- nothing else has happened since. This is the one raiser of the menu the
    -- HUD paints "Undo Last" on (ui.lua _show_action_choose_action reads
    -- State.undo_available), so a snapshot that has left the move's footprint
    -- -- a spell, swift, skill, relic, free hit, hazard tick, charge -- is
    -- dropped here rather than offered. The queued entry's revalidate re-checks
    -- at promotion, which is when the HUD actually renders it.
    --
    -- A fault in the footprint check itself is beaconed red (V5) -- the
    -- predicate swallows the fault into its second return, so without the
    -- beacon a fault would make Undo vanish silently. Whether the player is
    -- TOLD that Undo went away is not decided here: `Phases._undo_note_at_menu`
    -- below applies the one R2 rule to every drop, however it happened.
    if State.undo_available then
        local undo_clean, undo_why = State.undo_is_clean()
        if not undo_clean then
            if type(undo_why) == "string" and undo_why:find("undo footprint check failed", 1, true) then
                Phases._undo_note.suppress = true
                if printToAll then
                    printToAll("[Phases] " .. undo_why, { r = 1, g = 0.4, b = 0.4 })
                end
            end
            State.clear_undo()
        end
    end
    Phases._undo_note_at_menu(State.current_activation)
    -- S30 fix round F10. Phases._prompt_spell_target paints its purple "Target"
    -- buttons through a pcall and clears them only inside its own `callback` --
    -- so every RECOVERY path that bypasses that callback (an on_refused, the
    -- walk's aborts) leaves dead buttons painted on standees. This function was
    -- the natural sweeper and did not sweep: it clears only as a SIDE EFFECT of
    -- Bridge.show_attack_target_buttons, which it calls solely when
    -- #targets > 0, and never in charge mode or under a Single Minded move
    -- lock. Clicking a stale button is already a no-op (onSpellTargetClick
    -- gates on the decision type), so this is clutter rather than a wrong
    -- action -- but S30 wired THREE new recoveries onto that path, and clutter
    -- that looks clickable is how a player concludes the engine is stuck.
    -- Idempotent, and the paint below clears again harmlessly.
    if Bridge and Bridge.clear_unit_buttons then
        Bridge.clear_unit_buttons()
    end
    local act = State.current_activation
    if not act then
        return
    end
    local uid = act.unit_id
    local unit = State.units[uid]
    if not unit then
        return
    end

    -- 🔴 R28-a (S79, register R-28): THE QUIET POINT. This function is the one
    -- raiser of the active player's menu, so "the menu is about to be raised"
    -- IS the quiet point -- the first menu of the activation (after the
    -- "whenever you activate" triggers: `_action_activate`'s queued raise) and
    -- every re-raise after an action or a spell. Before the menu goes up the
    -- NON-active seat is offered its proactive swifts
    -- (SpellsSwift.offer_proactive_window); a Pass raises this menu with
    -- `quiet_point_done`, a resolved cast re-enters through the grant drain and
    -- a queued menu -- which asks the same seat again, then the menu follows.
    -- Zero cost when nothing is castable, and (R28-f) when the seat already
    -- passed at this exact game state.
    --
    -- WHERE IT RUNS: the plain raise asks here, before any target button is
    -- painted; the QUEUE raise asks inside its `revalidate`, i.e. at PROMOTION,
    -- when the menu is genuinely about to be shown -- a menu still waiting
    -- behind another prompt is not a quiet point yet. Nil-safe: specs that do
    -- not load effects.spells_swift reach the menu unchanged.
    local quiet_done = opts and opts.quiet_point_done
    local owner = unit.owner
    local function offer_quiet_point()
        if quiet_done or not (SpellsSwift and SpellsSwift.offer_proactive_window) then
            return false
        end
        -- Rules m3 (S79 F1): pcall'd. A fault in the offer must never cost the
        -- active player their menu: beacon it and fall through to the raise.
        local ok, raised = pcall(SpellsSwift.offer_proactive_window, owner, uid, {
            on_pass = function()
                Phases._prompt_action({ quiet_point_done = true })
            end,
            on_cast = function()
                -- The cast can end the activation (Brutal Outburst on the
                -- active unit). No explicit hand-off check here (S79 F1, H5 /
                -- H6 / H13): `_drain_granted_actions` hands the seat off itself
                -- when the activation is gone (its S63 lens-B branch), so a
                -- pre-check was measured redundant -- deleting it left every
                -- example green. The queued menu re-asks this quiet point.
                Phases._drain_granted_actions(function()
                    Phases._prompt_action({ queue = true })
                end)
            end,
        })
        if not ok then
            if printToAll then
                printToAll("[Phases] the swift window failed: " .. tostring(raised), { r = 1, g = 0.4, b = 0.4 })
            end
            return false
        end
        return raised == true
    end
    if not (opts and opts.queue) and offer_quiet_point() then
        return
    end

    local targets = Phases._get_valid_attack_targets(uid)
    -- S292 (ring C4): Dreadheart's Presence -- no attack is offered (the door
    -- refuses it: Phases.action_gate_refusal), so no Target button is painted.
    if act.cannot_attack then
        targets = {}
    end
    Phases.paint_action_targets(uid, targets)

    -- Compute the unit's currently-usable AP-skills. Surfaced via the
    -- engineSkills HUD panel by UI_Decision._show_action_choose_action.
    local available_skills = {}
    if APSkills and APSkills.get_available_skills then
        available_skills = APSkills.get_available_skills(uid) or {}
    end

    -- Compute currently-usable active-relic buttons (Fang/Spelleater).
    -- Surfaced via the engineActiveRelics HUD panel — distinct from
    -- engineSkills because relics are 0-AP per-activation abilities
    -- rather than AP-spending unit skills.
    local available_active_relics = {}
    if ActiveRelics and ActiveRelics.get_available then
        available_active_relics = ActiveRelics.get_available(uid) or {}
    end

    -- S28 Stage E: legacy-granted abilities the ACTIVE player can invoke from
    -- the seat. Surfaced via the engineLegacies HUD panel — a third panel
    -- rather than an overload of engineActiveRelics, because a legacy is
    -- neither an AP skill nor a relic and future legacy-granted abilities need
    -- somewhere to land. Today the only member is Runefold Acquisition.
    local available_legacies = {}
    if Legacies and Legacies.get_available_actions then
        available_legacies = Legacies.get_available_actions(uid) or {}
    end

    -- Single Minded HUD context: lock state + free-action availability so
    -- UI_Decision can render the status banner and gate the mode toggles
    -- (Shift hidden, Charge only while attack-kind is legal).
    local sm_free_available = nil
    if act.single_minded then
        if act.sm_choice == "move" then
            sm_free_available = Actions.has_free_move and Actions.has_free_move()
        elseif act.sm_choice == "attack" then
            sm_free_available = Actions.sm_free_attack_available and Actions.sm_free_attack_available(uid)
        else
            sm_free_available = not act.sm_free_used
        end
    end

    local action_context = {
        unit_id = uid,
        ap = act.ap,
        card_name = unit.card_name,
        targets = targets,
        mode = Phases._action_mode,
        -- S201: the charge skill armed for the next charge drag (Rushdown), for
        -- the HUD's mode line.
        charge_skill = Phases.armed_charge_skill(uid),
        available_skills = available_skills,
        available_active_relics = available_active_relics,
        available_legacies = available_legacies,
        single_minded = act.single_minded or nil,
        -- S292 (ring C4): Dreadheart's Presence, for the HUD's banner and its
        -- Charge toggle.
        cannot_attack = act.cannot_attack and true or nil,
        sm_choice = act.sm_choice,
        sm_free_available = sm_free_available or nil,
        -- S208: Speak no Evil's ban, for the HUD's banner: "spells" when no
        -- spell can be played this activation, "unit" when this unit is also
        -- the enemy it chose (no action abilities).
        speak_no_evil = (Spells and Spells.spell_ban and Spells.spell_ban())
                and (Spells.action_abilities_banned(uid) and "unit" or "spells")
            or nil,
    }
    ---@param choice any
    local function on_answer(choice)
        if Bridge and Bridge.clear_unit_buttons then
            Bridge.clear_unit_buttons()
        end
        if type(choice) == "table" then
            -- A table is NOT automatically a recognised answer: this hands
            -- off to a dispatcher whose if-chain carries the matching
            -- else (see Phases._action_execute). Fixing only the branch
            -- below would stop the freeze one call frame short of where a
            -- bot actually lands — it composes the right envelope with the
            -- wrong verb far more often than it sends a bare string.
            Phases._action_execute(choice)
        elseif choice == "end" then
            Phases._action_execute({ action = "end" })
        elseif choice == "undo" then
            Phases._action_execute({ action = "undo" })
        else
            -- 🔴 CONFIRMED LIVE 2026-08-09: answering this with the bare
            -- string "attack" (rather than `{ action = "attack" }`) fell off
            -- the end and froze the action phase — no prompt, empty queue,
            -- nothing printed. Re-raise: _prompt_action is idempotent, it
            -- rebuilds targets/skills/relics from live state, and the whole
            -- of _action_execute's rejection handling already re-enters
            -- through it. A repeated prompt is far cheaper than a freeze.
            if _unrecognised_answer("action_choose_action", choice) then
                -- No `queue` here: this re-raise runs from inside the
                -- callback, so State.resolve_decision has already cleared
                -- the slot and a plain raise cannot displace anything.
                Phases._prompt_action()
            end
        end
    end

    -- Both raises spell the payload out for the same reason
    -- `_prompt_deploy_equip` does: spec/s37_render_coverage_spec.lua's raise
    -- scan reads the `type = "..."` literal within six lines of a
    -- `State.set_pending_decision(` / `State.enqueue_decision(` call. The
    -- context and the callback are shared locals, so no logic is duplicated.
    if opts and opts.queue then
        State.enqueue_decision({
            type = "action_choose_action",
            player_key = unit.owner,
            context = action_context,
            callback = on_answer,
            -- 🔴 S44 (R-S44-4). The serial AS IT IS AFTER THIS CALL'S OWN BUMP,
            -- i.e. "the flow had not moved past me when I was raised". With an
            -- empty slot `State.enqueue_decision` promotes inline and the
            -- revalidate below runs before anything else can bump it, so the
            -- ordinary activation is unchanged. See `Phases._flow_serial`.
            _serial = Phases._flow_serial,
            -- 🔴 S44 fix round 2. `opts.yield` -> the queue-level standing yield
            -- (`State.enqueue_decision`'s doc block has the contract and the
            -- three in-TTS Soul Tethering failures that produced it). Set from
            -- EXACTLY ONE call site: `_action_activate`'s guard, which raises
            -- this menu at the START of a flow that has not begun, behind a
            -- queue-promoted raiser that may own a whole CHAIN of prompts and
            -- enqueues each next step from the previous step's callback. Without
            -- the yield, FIFO promotes this menu ahead of that step 2 and the
            -- chain derails.
            --
            -- ⚠️ THE S43 TAILS MUST NOT SET IT. They raise at the END of a flow,
            -- where FIFO is already right -- everything they can be queued
            -- behind was raised before them. A tail that yielded would keep
            -- losing to every reaction raised for the rest of the turn, which is
            -- the round-late offer the CA-50 work exists to prevent.
            yield_to_queue = (opts and opts.yield) and true or nil,
            -- 🔴 S43 fix round 3 (B1). A queued entry describes the activation
            -- as it was when the tail ran; by promotion time that activation can
            -- be over (a reaction answered during the wait defeats the unit).
            -- Promoting then paints an action menu for a unit that is gone, and
            -- `_action_execute`'s `act == nil` branch is the documented-
            -- DEFENSIVE one -- exactly the state its doc block says nobody has
            -- constructed a route to. This is that route, so refuse it here.
            --
            -- ⚠️ REFUSING IS NOT ENOUGH ON ITS OWN. A bare `return false` drops
            -- the only thing left to raise and the action phase freezes, which
            -- is worse than a stale menu. So the work is done INLINE and the
            -- entry then declines promotion -- the `soul_tethering_resume`
            -- idiom (effects/legacies.lua) -- handing the seat over exactly as
            -- the tail would have done had the activation already been gone
            -- when it ran.
            revalidate = function(entry)
                -- 🔴 S44 (R-S44-4), CHECKED FIRST AND WITH NO HAND-OFF. The
                -- flow has moved on since this entry was raised: somebody
                -- already re-prompted the seat (a queued raiser that chains
                -- back -- Relentless Surge, Soul Tethering) or already handed it
                -- over. Either way this entry is a DUPLICATE, not a last
                -- resort, and firing the hand-off below would advance the seat a
                -- second time. Drop it silently.
                if entry._serial ~= Phases._flow_serial then
                    return false
                end
                local live = State.current_activation
                local want = entry.context and entry.context.unit_id
                if live and want and live.unit_id == want and State.units[want] then
                    -- S50 CA-10: the HUD reads State.undo_available when this
                    -- entry is PROMOTED, so re-check the move footprint here
                    -- (see the same check at the top of _prompt_action, which
                    -- also explains the fault beacon), then apply the R2 note
                    -- rule to the menu as it is actually offered.
                    if State.undo_available then
                        local undo_clean, undo_why = State.undo_is_clean()
                        if not undo_clean then
                            if type(undo_why) == "string" and undo_why:find("undo footprint check failed", 1, true) then
                                Phases._undo_note.suppress = true
                                if printToAll then
                                    printToAll("[Phases] " .. undo_why, { r = 1, g = 0.4, b = 0.4 })
                                end
                            end
                            State.clear_undo()
                        end
                    end
                    Phases._undo_note_at_menu(live)
                    -- R28-a (S79): the queue raise's quiet point -- asked at
                    -- promotion. Raised inline (the slot is empty: promotion
                    -- only happens then) and this entry declines; the
                    -- window's Pass raises the menu plainly.
                    if offer_quiet_point() then
                        return false
                    end
                    return true
                end
                -- 🔴 N1 (fix round 4): pcall'd for the same reason as the
                -- picker's repaints. This entry is being dropped either way, so
                -- a throw cannot change THAT — but `_action_after_activation`
                -- drains end-of-activation grants and touches Bridge, and a
                -- fault in there would take the hand-off down silently along
                -- with the entry. Beacon it instead, so a frozen phase is
                -- diagnosable rather than mute.
                local ok_handoff, handoff_err = pcall(Phases._action_after_activation, entry.player_key)
                if not ok_handoff and printToAll then
                    printToAll(
                        "[Phases] the queued action menu was stale and the hand-off failed: " .. tostring(handoff_err),
                        { r = 1, g = 0.4, b = 0.4 }
                    )
                end
                return false
            end,
        })
    else
        State.set_pending_decision({
            type = "action_choose_action",
            player_key = unit.owner,
            context = action_context,
            callback = on_answer,
        })
    end
end

---S292 (ring C4): the line a refused attack / charge prints under Dreadheart's
---Presence (State.current_activation.cannot_attack).
Phases.CANNOT_ATTACK_REASON = "Dreadheart's Presence: this unit cannot attack this activation"

---S292 fix round (ring E1): Actions.attack_banned, nil-safe for a partly loaded
---spec (Actions is concatenated before this file in the build).
---@param uid string|nil
---@return boolean
local function _attack_banned(uid)
    return Actions ~= nil and Actions.attack_banned ~= nil and Actions.attack_banned(uid) or false
end

---S97 (review MAJOR 1): THE activation gates of the action menu, as one
---predicate -- the Frenzied charge compulsion and the Single Minded lock.
---Phases._action_execute refuses through it (and keeps its own prints, snaps
---and re-prompt), and the live move preview (Bridge.move_preview_*) asks it so
---the preview can never call a move green that this door refuses. Pure: reads
---State.current_activation and Actions.frenzied_charge_required, writes nothing.
---@param unit_id string the active unit
---@param action string the menu verb ("move", "attack", "charge", "shift", ...)
---@return string|nil reason the exact line the door prints, nil when it passes
---@return string|nil kind "frenzied" | "sm_forbidden" | "sm_locked"
function Phases.action_gate_refusal(unit_id, action)
    local act = State.current_activation
    -- S292 (ring C4): Dreadheart's Presence -- "During this activation that
    -- enemy cannot perform attacks." An attack, and a charge (its attack half
    -- is refused by Actions.perform_attack), are refused HERE, before the
    -- charge moves the unit and draws free hits. The agent view and the
    -- charge lane read this gate too.
    if (action == "attack" or action == "charge") and act and act.unit_id == unit_id and act.cannot_attack then
        return Phases.CANNOT_ATTACK_REASON, "cannot_attack"
    end
    -- Frenzied charge compulsion (SKILL_DB["Frenzied"] clause 2): a compelled
    -- unit's first action must be the charge, so block every other AP action
    -- until it has charged. charge/undo/end fall through — charge satisfies the
    -- obligation, and end has its own backstop in Actions.end_activation. This
    -- is the proactive half: because a charge costs the whole AP budget, a
    -- reactive end-only gate could be dodged by spending AP on a move first.
    -- S125 (FAQ July 2026 FRENZIED): "Q: If a unit with Frenzied is able to
    -- charge during its activation, can I play Channels before charging? A:
    -- Yes." -- so `spell` passes too (it is a card play, not the unit's
    -- action). The follow-up ("can that unit perform a free action from an
    -- ability (such as Dash) before charging? A: No") stays blocked.
    if action ~= "charge" and action ~= "undo" and action ~= "end" and action ~= "spell" then
        if Actions.frenzied_charge_required and Actions.frenzied_charge_required(unit_id) then
            return "Frenzied: must charge an enemy first", "frenzied"
        end
    end
    -- Single Minded gate (SKILL_DB["Single Minded"]): during this activation the
    -- unit may only perform move OR attack *actions*, committing to one kind on
    -- its first successful action and barred from the other thereafter. skill and
    -- shift are blocked outright. undo/end (control actions) and spell/channel
    -- (independent card plays, NOT the unit's actions) always pass — a spell is
    -- orthogonal to the move/attack restriction and never commits a kind. Commit
    -- happens on the success paths (free-consume in Actions.use_free_move /
    -- perform_attack, and the charge callback), not here — so a rejected action
    -- leaves the unit uncommitted.
    if act and Phases.single_minded_restricts(act) and action ~= "undo" and action ~= "end" and action ~= "spell" then
        local kind
        if action == "move" then
            kind = "move"
        elseif action == "attack" then
            kind = "attack"
        else
            -- skill / shift / charge: never allowed under Single Minded. S125
            -- (FAQ July 2026 SINGLE MINDED): "Q: Can a unit with this ability
            -- perform actions that are not attack or move (such as a charge or a
            -- shift)? A: No." -- a charge used to count as an attack (S97).
            return "Single Minded: may only move or attack", "sm_forbidden"
        end
        -- Opposite-kind block once committed.
        if act.sm_choice and act.sm_choice ~= kind then
            return "Single Minded: locked into " .. act.sm_choice .. " this activation", "sm_locked"
        end
    end
    return nil, nil
end

---S295 (g102p1): is the activation `act` under Single Minded's RESTRICTION ("it can only perform either move or
---attack actions")? The activation-start flag (`act.single_minded`, Templates set_flag) or the active unit holding the
---skill NOW -- a mid-activation grant (Necrophage, Soul Tethering ...) comes after that flag was set, and left every
---gate open: the unit could charge. Only the restriction and its move/attack lock read this; the "free action of that
---kind" keeps reading `act.single_minded` alone (whether a mid-activation gain brings it is an open question).
---@param act table|nil
---@return boolean
function Phases.single_minded_restricts(act)
    if type(act) ~= "table" then
        return false
    end
    if act.single_minded then
        return true
    end
    if act.unit_id and EffectRegistry and EffectRegistry.has_skill then
        local ok, lvl = pcall(EffectRegistry.has_skill, act.unit_id, "Single Minded")
        return (ok and lvl) and true or false
    end
    return false
end

---S97 (review MAJOR 1): can the active unit pay for a move? nil when a free
---move is available or the AP covers Config.AP_COST_MOVE, else the reason
---Actions.spend_ap would give ("no active activation" / "insufficient AP").
---Phases._action_move's pay step refuses through it; the move preview reads it.
---@return string|nil reason
function Phases.move_ap_refusal()
    if Actions.has_free_move() then
        return nil
    end
    local act = State.current_activation
    if not act then
        return "no active activation"
    end
    if act.ap < Config.AP_COST_MOVE then
        return "insufficient AP"
    end
    return nil
end

---Dispatch an action choice to the appropriate handler.
---@param choice table { action = "move"|"attack"|"charge"|"shift"|"spell"|"end", ... }
function Phases._action_execute(choice)
    -- S48 (G11 / CA-3): the HUD's End / Undo / skill / relic buttons resolve
    -- into this function. After the result every one of them is a no-op: no
    -- message (the overlay says everything there is to say), no hand-off, no
    -- re-prompt. The one thing owed is the spell-drop release -- a dragged card
    -- whose cast arrives here is a captured physical card, and an un-released
    -- capture strands it (S30 F1, same seam as the `act == nil` branch below).
    if State.game_result then
        if Bridge and Bridge.release_spell_drop then
            Bridge.release_spell_drop()
        end
        return
    end
    local act = State.current_activation
    if not act then
        -- S30 A3. This was a bare `return`: no message, no re-prompt, no queue
        -- entry — the action phase simply froze.
        --
        -- ⚠️ REACHABILITY, HONESTLY (S30 fix round, 2026-08-16). The S30 A3
        -- comment asserted "and it is REACHABLE" as fact. NOBODY HAS
        -- CONSTRUCTED A DRIVEN ROUTE: not the A3 author, not the review lens,
        -- not the adjudicator, and not this pass. The precondition is
        -- `action_choose_action` STILL IN THE SLOT while
        -- State.current_activation has gone nil, and every audited producer of
        -- the second half either re-raises over the slot or hands the seat off:
        --  * Phases._prompt_action early-returns without raising when `act` is
        --    nil, so it can never PUT the prompt up in that state;
        --  * State.set_pending_decision CLOBBERS a displaced non-`_queued`
        --    entry (state.lua), and action_choose_action never opts into
        --    `rescue_on_clobber`, so a displaced one is dropped rather than put
        --    back. ⚠️ S43 / CA-50 fix round 3: this clause used to say the
        --    prompt "is always raised plainly", and that is no longer true --
        --    the two action tails raise it through State.enqueue_decision
        --    (`opts.queue`), so it can now sit on the queue while the world
        --    moves. That is precisely why the queued raise carries a
        --    `revalidate` which refuses promotion when the activation it
        --    describes is gone, and hands the seat over instead. The route to
        --    this branch through the QUEUE is therefore closed by construction;
        --    it stays open only through the plain raise, where it remains
        --    unconstructed;
        --  * every defeat tail funnels through
        --    Phases._handoff_if_activation_ended / _action_after_activation.
        -- The closest thing to a route found is legacies.lua's
        -- `_resume_owning_flow`, which deliberately RETURNS when
        -- State.pending_decision is non-nil ("somebody else owns the slot") —
        -- that is the one audited site that can leave a live prompt beside a
        -- dead activation, and it still needs a co-raiser to have put
        -- action_choose_action there. Treat this branch as DEFENSIVE, and if
        -- you do construct a route, record it here rather than re-asserting.
        --
        -- WHY THE RECOVERY IS SAFE. This function has exactly one production
        -- caller — the `action_choose_action` callback in Phases._prompt_action
        -- — and no other site raises that decision type, so entry implies the
        -- action phase with an activation that EXISTED when the prompt went up.
        -- "The activation ended underneath the prompt" is therefore the only way
        -- `act` is nil here, which is precisely
        -- _handoff_if_activation_ended's contract: it clears undo (the snapshot
        -- belongs to an activation that is over), clears _action_mode, hides the
        -- movement range and then either prompts the next activating seat or
        -- advances the phase when neither player has an activation left. It
        -- cannot recurse back into this function: the only things downstream are
        -- _prompt_activate (action_choose_unit) and Phases.advance().
        if printToAll then
            printToAll("That activation has already ended.", REFUSAL_AMBER)
        end
        -- S30 fix round F1: the A3 recovery closed the FREEZE and left the
        -- STRANDING open. main._handle_action_card_drop arms
        -- Bridge.capture_spell_drop and only THEN resolves { action = "spell" },
        -- which lands here — so a drag that arrives in this state is a captured
        -- physical card whose cast is refused. Every other rejection seam
        -- downstream of the capture releases (the Frenzied gate below, the
        -- unknown-spell tail, A4's on_refused, the valid=false tail, the
        -- picker's default on_cancel, the walk's default abort); this one did
        -- not, and S30 B1 made a non-matching resolution stop DISARMING the
        -- capture, so the stale capture would persist until the next
        -- same-seat/same-name resolution flew the battlefield-stranded card to
        -- the discard while the logical hand still held a copy.
        --
        -- Safe on the non-drag entries too: release_spell_drop disarms first
        -- and is a documented no-op when nothing is armed, and nothing is armed
        -- for a button-answered end/undo/attack.
        if Bridge and Bridge.release_spell_drop then
            Bridge.release_spell_drop()
        end
        Phases._handoff_if_activation_ended(State.active_player)
        return
    end

    local action = choice.action

    -- S93 (M6 stage 2, ruling M6-ctl-1): the relic actives and the legacy
    -- ability are verbs of this menu, so the HUD button and the bot take ONE
    -- door. Dispatched BEFORE the Frenzied and Single Minded gates below,
    -- because the HUD button they replace never reached this function at all:
    -- a seat could always use a 0-AP relic / Runefold under either.
    if action == "relic" then
        Phases._action_relic(act.unit_id, choice)
        return
    elseif action == "legacy" then
        Phases._action_legacy(act.unit_id, choice)
        return
    end

    -- The Frenzied compulsion and the Single Minded lock: ONE predicate,
    -- Phases.action_gate_refusal (S97), which the live move preview reads too.
    -- This door keeps its own side effects per kind, exactly as before.
    -- S201: a skill that performs a charge (Rushdown) is gated as the charge it
    -- is -- Frenzied's "must charge" lets it through (and it discharges the
    -- duty), Single Minded forbids it as it forbids a charge.
    local gate_action = action
    if action == "skill" and Phases._is_charge_skill(choice.skill_name) then
        gate_action = "charge"
    end
    local gate_reason, gate_kind = Phases.action_gate_refusal(act.unit_id, gate_action)
    -- S292 (ring C4): Dreadheart's Presence. Nothing is spent; a charge's
    -- dragged standee goes back to the unit's logical position.
    if gate_kind == "cannot_attack" then
        if printToAll then
            printToAll(gate_reason, { r = 1, g = 0.4, b = 0.4 })
        end
        if action == "charge" or gate_action == "charge" then
            local unit = State.units[act.unit_id]
            if unit and unit.guid and unit.position and getObjectFromGUID then
                Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
            end
            Phases._charge_skill_armed = nil
            Phases._action_mode = nil
        end
        Phases._prompt_action()
        return
    end
    if gate_kind == "frenzied" then
        if printToAll then
            printToAll(gate_reason, { r = 1, g = 0.4, b = 0.4 })
        end
        -- move/shift physically dragged the standee; snap it back to the
        -- unit's logical position so the table matches engine state.
        if action == "move" or action == "shift" then
            local unit = State.units[act.unit_id]
            if unit and unit.guid and unit.position and getObjectFromGUID then
                Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
            end
        end
        -- S29 stranded-card fix, and the exact asymmetry the bug lives in:
        -- the snap-back above has existed for the dragged STANDEE and there
        -- was no card equivalent. (S125: `spell` is now exempt from the
        -- Frenzied gate -- FAQ July 2026 FRENZIED -- so the case below is
        -- historical; the release stays for any refused drag.) `spell` was NOT exempt from this gate
        -- (unlike the Single Minded gate below), so a channel dragged under
        -- Frenzied compulsion is refused HERE -- before _action_spell is
        -- entered -- and none of the sites downstream can catch it.
        if Bridge and Bridge.release_spell_drop then
            Bridge.release_spell_drop()
        end
        Phases._prompt_action()
        return
    end

    -- Single Minded gate (SKILL_DB["Single Minded"]): during this activation the
    -- unit may only perform move OR attack *actions*, committing to one kind on
    -- its first successful action and barred from the other thereafter. skill and
    -- shift are blocked outright. undo/end (control actions) and spell/channel
    -- (independent card plays, NOT the unit's actions) always pass — a spell is
    -- orthogonal to the move/attack restriction and never commits a kind. Commit
    -- happens on the success paths (free-consume in Actions.use_free_move /
    -- perform_attack, and the charge callback), not here — so a rejected action
    -- leaves the unit uncommitted.
    if gate_kind == "sm_forbidden" or gate_kind == "sm_locked" then
        if gate_kind == "sm_forbidden" then
            -- skill / shift / charge (S125, FAQ SINGLE MINDED): never allowed.
            if printToAll then
                printToAll(gate_reason, { r = 1, g = 0.4, b = 0.4 })
            end
            -- shift / charge physically dragged the standee; snap it back.
            if action == "shift" or action == "charge" then
                local unit = State.units[act.unit_id]
                if unit and unit.guid and unit.position and getObjectFromGUID then
                    Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
                end
            end
            Phases._prompt_action()
            return
        end
        -- Opposite-kind block once committed.
        if gate_kind == "sm_locked" then
            if printToAll then
                printToAll(gate_reason, { r = 1, g = 0.4, b = 0.4 })
            end
            -- move / charge dragged the standee; snap back. (attack is click-based.)
            if action == "move" or action == "charge" then
                local unit = State.units[act.unit_id]
                if unit and unit.guid and unit.position and getObjectFromGUID then
                    Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
                end
            end
            Phases._prompt_action()
            return
        end
    end

    if action == "move" then
        Phases._action_move(act.unit_id, choice.destination)
    elseif action == "attack" then
        Phases._action_attack(act.unit_id, choice.target_id, choice.attack_type or "melee")
    elseif action == "charge" then
        if choice.destination then
            -- S201: a charge skill rides on the charge verb -- named by the
            -- answer (the bot, the agent: `skill_name`), or armed by the
            -- skills panel's button (Phases._action_charge_skill), whose drag
            -- main.lua resolves as a plain `{ action = "charge", destination }`.
            local skill = choice.skill_name
            if skill == nil then
                skill = Phases.armed_charge_skill(act.unit_id)
            end
            if skill ~= nil then
                local why = Phases._charge_skill_refusal(act.unit_id, skill)
                if why then
                    if printToAll then
                        printToAll(tostring(skill) .. ": " .. why, { r = 1, g = 0.4, b = 0.4 })
                    end
                    local unit = State.units[act.unit_id]
                    if unit and unit.guid and unit.position and getObjectFromGUID then
                        Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
                    end
                    Phases._prompt_action()
                    return
                end
            end
            -- S237 round 2: `click_target` comes only from the click-to-charge
            -- door (Phases.charge_click); it is not part of any bot / agent answer.
            local charge_opts = nil
            if skill or choice.click_target then
                charge_opts = { skill_name = skill, click_target = choice.click_target }
            end
            Phases._action_charge_drag(act.unit_id, choice.destination, charge_opts)
        else
            -- A RECOGNISED verb whose payload is one field short. Every sibling
            -- guards this — _action_move opens with `if not dest then
            -- Phases._prompt_action() return end` — charge alone fell straight
            -- out of the dispatcher, doing nothing and printing nothing. From a
            -- seat the destination is always the drop point (main.lua ~608), so
            -- this arrives from a composed answer; it is counted on the same
            -- streak as the verbs below because it re-raises the same prompt.
            if _unrecognised_answer("action_choose_action", choice) then
                Phases._prompt_action()
            end
        end
    elseif action == "shift" then
        Phases._action_shift(act.unit_id, choice.destination)
    elseif action == "spell" then
        -- S50 W2: never forward choice.targets. A seat's drag resolves only
        -- { action = "spell", card_name } (main.lua _handle_action_card_drop),
        -- and a cast that needs a target opens its own validating picker; a
        -- composed `targets` here skipped every picker check.
        Phases._action_spell(State.active_player, choice.card_name)
    elseif action == "skill" then
        -- S50 W2: the same for skills. The skills panel resolves only
        -- { action = "skill", skill_name } (ui.lua), so a target-needing skill
        -- always opens its picker (unit, position, discard, reforge,
        -- necromancy, call_spellbound) -- which is where the answer is
        -- checked (V12). A composed `targets` used to heal an enemy 30in away.
        -- S201: a charge skill (Rushdown) goes to the charge door instead; a
        -- `destination` on the answer is the drop (judged by that door).
        if Phases._is_charge_skill(choice.skill_name) then
            Phases._action_charge_skill(act.unit_id, choice.skill_name, choice.destination)
        else
            Phases._action_skill(act.unit_id, choice.skill_name)
        end
    elseif action == "undo" then
        local result = Actions.undo_last_action()
        -- S50 R2: the player just USED Undo (or was told why it was refused), so
        -- the re-prompt below must not also say "Undo no longer available".
        -- One-shot: consumed by that re-prompt's Phases._undo_note_at_menu.
        Phases._undo_note.suppress = true
        if not result.valid then
            if printToAll then
                printToAll(result.reason or "Cannot undo", REFUSAL_AMBER)
            end
        elseif printToAll then
            printToAll("Undid last action", { r = 0.7, g = 1, b = 0.7 })
        end
        -- R28-f (S79 F1): an Undo that actually changed the state re-asks the
        -- other seat -- the restored activation carries the pre-move Pass memo,
        -- which would otherwise match the rewound state and skip the window.
        if result.valid and State.current_activation then
            State.current_activation._quiet_pass_fp = nil
        end
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        if result.valid and result.regrant then
            -- S191 (owner, 2026-12-03): a granted move was taken back. The
            -- restored activation holds its grant open again (the card or
            -- ability that granted it stays spent), so drain it: the same
            -- prompt, cap and options, then the menu as every drain ends.
            Phases._drain_granted_actions(function()
                Phases._prompt_action({ queue = true })
            end)
            return
        end
        Phases._prompt_action()
    elseif action == "end" then
        local owner = State.units[act.unit_id] and State.units[act.unit_id].owner
        local result = Actions.end_activation()
        if result.valid then
            if UI_Engine and UI_Engine.update then
                UI_Engine.update()
            end
            Phases._action_after_activation(owner)
        else
            if printToAll then
                printToAll(result.reason or "Cannot end activation", { r = 1, g = 0.4, b = 0.4 })
            end
            Phases._prompt_action()
        end
    else
        -- G1 fall-through, one call frame below the callback that routed here.
        -- `{ action = "atack" }` (right envelope, wrong verb) and `{}` both land
        -- here, and both used to leave State.pending_decision == nil with an
        -- empty queue and nothing printed — the identical freeze the callback's
        -- own else was added to close, reached through the table branch instead
        -- of the string branch. Reachable with a mouse too: main.lua ~564
        -- resolves with a bare `{ destination = ... }` under a predicate this
        -- decision's context also satisfies, so a leaked Phases._action_mode
        -- plus one drag of the active standee arrives with action == nil.
        if _unrecognised_answer("action_choose_action", choice) then
            Phases._prompt_action()
        end
    end
end

-- ==== M6 S2: the relic / legacy verbs of the action menu ====

---Refuse a relic / legacy verb the live menu does not offer: one amber line and
---the menu again, on the shared unrecognised-answer streak (a resent refusal
---ends at the same bounded give-up as an unknown verb). Never throws.
---@param choice any
---@param what string
function Phases._refuse_menu_verb(choice, what)
    if _bounded_reraise("action_choose_action", choice, what .. " is not available") then
        Phases._prompt_action()
        return
    end
    _give_up_terminal("action_choose_action", choice, "still not an available " .. what)
end

---`{ action = "relic", relic_button = <id> }`: the active-relic button the
---menu offers (`available_active_relics`, ActiveRelics.get_available), looked
---up in the LIVE list -- a stale or composed id is refused. Then exactly the
---HUD button's dispatch (ui.lua _on_relic_slot_click before S93).
---@param uid string the active unit
---@param choice table
function Phases._action_relic(uid, choice)
    local entry = nil
    if ActiveRelics and ActiveRelics.get_available then
        local ok, list = pcall(ActiveRelics.get_available, uid)
        for _, e in ipairs((ok and type(list) == "table") and list or {}) do
            if e.button_id ~= nil and e.button_id == choice.relic_button then
                entry = e
                break
            end
        end
    end
    if not entry then
        Phases._refuse_menu_verb(choice, "that relic ability")
        return
    end
    if entry.kind == "attack" then
        Phases._prompt_relic_attack_target(uid, entry.relic_name, entry.attack_type or "melee")
    elseif entry.kind == "spell_pick" then
        Phases._prompt_relic_spell_pick(uid, entry.relic_name)
    elseif entry.kind == "relic_swap" then
        Phases._prompt_relic_swap(uid, entry.relic_name)
    else
        Phases._refuse_menu_verb(choice, "that relic ability")
    end
end

---`{ action = "legacy", legacy_name = <name> }`: a legacy ability the menu
---offers (`available_legacies`, Legacies.get_available_actions), looked up in
---the LIVE list. Today the only member is Runefold Acquisition.
---@param uid string the active unit
---@param choice table
function Phases._action_legacy(uid, choice)
    local entry = nil
    if Legacies and Legacies.get_available_actions then
        local ok, list = pcall(Legacies.get_available_actions, uid)
        for _, e in ipairs((ok and type(list) == "table") and list or {}) do
            if e.legacy_name ~= nil and e.legacy_name == choice.legacy_name then
                entry = e
                break
            end
        end
    end
    if entry and entry.kind == "runefold" then
        Phases._prompt_runefold_pick(uid)
        return
    end
    Phases._refuse_menu_verb(choice, "that legacy ability")
end

-- ==== end M6 S2 verbs ====

---S97: the PURE clamp core -- what the drop's clamps would do with `dest`, with
---no chat line and no standee snap. The live move preview
---(Bridge.move_preview_*) asks it every tick. It IS Phases._apply_move_clamps
---run quiet (one body, so the preview and the drop cannot drift); the body
---keeps the arithmetic in the door, where s61's F3 source guard reads it.
---Reads the standee (getObjectFromGUID, for the nudge's base radius) and
---nothing else of the table.
---@param uid string
---@param dest table {x, y, z}
---@param max_inches number|nil the grant's hard cap, as _apply_move_clamps
---@return table|nil dest the adjusted destination, nil on a hard overlap (stack)
---@return table flags see Phases._apply_move_clamps
function Phases.move_clamp_core(uid, dest, max_inches)
    return Phases._apply_move_clamps(uid, dest, max_inches, { quiet = true })
end

---Apply the pre-validation move clamps shared by normal AND granted moves:
---(1) clamp a tiny SPD overshoot onto the effective-SPD radius circle — a drop
---at, say, 6.05" with a 6 SPD unit is treated as "intended drop on the edge"
---and moved to exactly 6" along the same vector (larger overshoots fall through
---to validation and are rejected); (2) pull a base overhanging the battlefield
---edge by at most the autocorrect tolerance back onto the board (S61, CA-1 --
---the deploy door's envelope; a deeper overhang falls through to
---Movement.validate_move's bounds clause); and (3) nudge off a small base
---overlap so a drop "just touching" an adjacent unit lands rim-to-rim. The
---nudge can push a just-pulled base back over the edge, in which case the
---predicate refuses the drop (the deploy door has the same shape). Effective SPD is used
---so Winged Sandals / Forced March etc. shift the clamp radius. A successful
---base nudge snaps the standee to the nudged position. Returns the adjusted
---destination, or nil when a base overlap is too large to nudge (a genuine
---stacking attempt the caller must reject).
---
---Task B3 piece 3: passing `max_inches` swaps step (1) for a HARD cap
---(Movement.clamp_to_max_distance) instead of the SPD-overshoot fixup —
---a fixed movement grant ("that ally moves up to 3 inches") has no unit
---SPD stat to validate against downstream, so the destination must come
---back self-enforced rather than relying on a caller's separate
---Movement.validate_move + snap-back dance. Omitting max_inches preserves
---the exact pre-existing SPD-clamp behavior for normal/granted moves.
---
---S97: `opts.quiet` (Phases.move_clamp_core, the live move preview) suppresses
---EVERY side effect -- the four chat lines and the two standee snaps -- and
---nothing else: the arithmetic is the same lines either way. Every side effect
---in this body must sit behind `loud`. The second return says which steps
---acted. Callers that pass no opts (every door) are byte-identical.
---@param uid string
---@param dest table {x, y, z}
---@param max_inches number|nil Hard movement cap in game inches (Phase C
---  "moves up to N inches" grants); nil preserves the SPD-clamp path.
---@param opts table|nil { quiet = true } for the side-effect-free core
---@return table|nil dest Adjusted destination, or nil on hard overlap reject
---@return table flags { max_clamped, spd_clamped, pulled, nudged, stacked }
function Phases._apply_move_clamps(uid, dest, max_inches, opts)
    local loud = not (opts and opts.quiet)
    local flags = {}
    local unit = State.units[uid]
    if max_inches and unit and unit.position and Movement and Movement.clamp_to_max_distance then
        local clamped, was_clamped = Movement.clamp_to_max_distance(unit.position, dest, max_inches)
        if was_clamped and clamped then
            dest = clamped
            flags.max_clamped = true
            if loud and printToAll then
                printToAll("Move clamped to " .. tostring(max_inches) .. '" limit', { r = 0.7, g = 0.9, b = 1 })
            end
        end
    end
    -- Finding 9 (2026-08-05 whole-branch review): this was an `elseif`
    -- against the max_inches branch above, so a grant WITH a max_inches cap
    -- (e.g. Relentless Surge's 3") skipped the SPD-overshoot edge fixup
    -- entirely -- even when the unit's own (lower) SPD, not max_inches, was
    -- the binding constraint. A SPD-2 unit granted 3" and dropped at 2.05"
    -- passed the max_inches clamp untouched (2.05 < 3) but never got nudged
    -- onto the exact 2" SPD circle the overlay showed; Movement.validate_move
    -- then rejected it downstream and the standee snapped back. Both clamps
    -- apply in sequence now: max_inches caps the hard ceiling, then the SPD
    -- fixup still nudges a near-miss overshoot of the unit's OWN (possibly
    -- smaller) circle, exactly as it does for a normal/granted move with no
    -- max_inches at all.
    if unit and unit.stats and type(unit.stats.spd) == "number" and Movement and Movement.clamp_to_speed then
        local eff_spd = (Combat and Combat.effective_stat and Combat.effective_stat(uid, "spd")) or unit.stats.spd
        local clamped, was_clamped = Movement.clamp_to_speed(unit.position, dest, eff_spd)
        if was_clamped and clamped then
            -- S318 (triage7 B18): by how much (a few hundredths read as a refused move)
            local cut = nil
            if type(dest[1]) == "number" and type(clamped[1]) == "number" then
                local dx = dest[1] - clamped[1]
                local dz = (tonumber(dest[3]) or 0) - (tonumber(clamped[3]) or 0)
                cut = math.sqrt(dx * dx + dz * dz)
            end
            dest = clamped
            flags.spd_clamped = true
            if loud and printToAll then
                local by = cut and string.format(' (%.2f" short of the point asked)', cut) or ""
                printToAll("Move clamped to SPD limit" .. by, { r = 0.7, g = 0.9, b = 1 })
            end
        end
    end
    -- S61 (CA-1): the battlefield-edge pull, BEFORE the overlap nudge (the
    -- deploy door's order -- edge first, residual overlap after). A base
    -- overhanging the mat by at most the autocorrect tolerance is pulled to
    -- edge - radius; a deeper overhang is left alone for Movement.validate_move
    -- to refuse ("destination off the battlefield"). Same envelope as
    -- Bridge.clamp_to_deployment_zone; the owner's choice over a strict
    -- refusal so a precise edge play does not bounce.
    if unit and Movement and Movement.clamp_base_to_bounds then
        local pulled, was_pulled =
            Movement.clamp_base_to_bounds(dest, Movement.base_radius_of(unit), Config.PLACEMENT_AUTOCORRECT_TOLERANCE)
        if was_pulled and pulled then
            dest = pulled
            flags.pulled = true
            if loud then
                local standee = unit.guid and getObjectFromGUID and getObjectFromGUID(unit.guid)
                Phases._snap_standee_to(standee, { dest[1], dest[2], dest[3] })
                if printToAll then
                    printToAll("Move pulled onto the battlefield", { r = 0.7, g = 0.9, b = 1 })
                end
            end
        end
    end
    if Bridge and Bridge.clamp_to_no_overlap then
        local standee = unit and unit.guid and getObjectFromGUID(unit.guid)
        local nudged, was_nudged = Bridge.clamp_to_no_overlap(dest, standee)
        if nudged == nil then
            flags.stacked = true
            return nil, flags
        end
        if was_nudged then
            dest = nudged
            flags.nudged = true
            if loud then
                Phases._snap_standee_to(standee, { dest[1], dest[2], dest[3] })
                if printToAll then
                    printToAll("Move nudged to avoid base overlap", { r = 0.7, g = 0.9, b = 1 })
                end
            end
        end
    end
    return dest, flags
end

---S63 (CA-22): the `origin` copy for this module's three on_move_resolved
---payloads. Delegates to Movement.copy_xyz, the one public position copy;
---the inline fallback exists because spec/phases_spec.lua stubs `_G.Movement`
---with partial tables in six places (the partial-load trap, memory
---feedback_nil_safe_predicate_partial_load), and a move must not throw there.
---@param pos table|nil
---@return table|nil
local function _origin_copy(pos)
    if Movement and Movement.copy_xyz then
        return Movement.copy_xyz(pos)
    end
    if type(pos) ~= "table" then
        return nil
    end
    return { pos.x or pos[1], pos.y or pos[2] or 1, pos.z or pos[3] }
end

---Handle a move action: validate, spend AP (or free move), move unit, handle retaliation.
---@param uid string
---@param dest table {x, y, z}
function Phases._action_move(uid, dest)
    if not dest then
        Phases._prompt_action()
        return
    end

    -- Pre-validation clamps (SPD overshoot + edge pull + base overlap), shared with granted
    -- moves. A nil result is a genuine stacking attempt: snap back and reject.
    local unit_for_clamp = State.units[uid]
    local clamped_dest = Phases._apply_move_clamps(uid, dest)
    if clamped_dest == nil then
        if printToAll then
            printToAll("Invalid move: would stack on another unit", { r = 1, g = 0.4, b = 0.4 })
        end
        -- Snap standee back to origin; don't push undo for a rejected move.
        -- Rotation reset un-tips the standee if it physically collided
        -- with the obstacle (e.g. a husk) before we snapped it back.
        if unit_for_clamp and unit_for_clamp.position then
            local standee = unit_for_clamp.guid and getObjectFromGUID(unit_for_clamp.guid)
            Phases._snap_standee_to(standee, unit_for_clamp.position)
        end
        Phases._prompt_action()
        return
    end
    dest = clamped_dest

    -- Snapshot before the move so the player can undo a misclick. S50 CA-10
    -- (ruling R-S50-1): this is the ONLY `State.push_undo` call site -- only a
    -- move is undoable -- and it records the MOVER, whose position is the one
    -- unit field State.undo_is_clean lets differ.
    --
    -- The push lands before validation and the AP spend, so it overwrites the
    -- PREVIOUS move's undo point. Both rejection arms below therefore put the
    -- previous point BACK rather than clearing (S50: a mis-drag destroyed the
    -- last legal move's Undo) or keeping the new push (a 0-AP drag replaced it
    -- with a no-op Undo that rewound nothing).
    -- S191: the previous point may be a granted move's (State.undo_grant).
    local prev_undo_snapshot, prev_undo_mover, prev_undo_available, prev_undo_grant =
        State.undo_snapshot, State.undo_mover, State.undo_available, State.undo_grant
    State.push_undo(uid)

    local validation = Movement.validate_move(uid, dest)
    if not validation.valid then
        -- Nothing changed: restore the previous undo point.
        State.undo_snapshot, State.undo_mover, State.undo_available, State.undo_grant =
            prev_undo_snapshot, prev_undo_mover, prev_undo_available, prev_undo_grant
        if printToAll then
            printToAll("Invalid move: " .. (validation.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
        end
        -- Snap the standee back to its current locked position so the player
        -- can try again. Without this, an invalid drop leaves the model in
        -- the (illegal) drop position with only a chat message. Rotation
        -- reset un-tips a standee that physically collided with the
        -- rejection-causing obstacle (husk, unit, terrain) before snap-back.
        local unit = State.units[uid]
        if unit and unit.position and unit.guid then
            Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
        end
        Phases._prompt_action()
        return
    end

    -- Use free move if available, otherwise spend AP. S57 / CA-39: `paid_ap`
    -- is what the move cost the unit -- 0 on the free branch -- and it is the
    -- `action_resolved` window's `ap_cost` below (a free move is not "an action
    -- resolved by spending 1 AP", so Arcane Mirroring has no trigger on it).
    local paid_ap = 0
    if Actions.has_free_move() then
        Actions.use_free_move()
    else
        paid_ap = Config.AP_COST_MOVE
        -- S97: the refusal is Phases.move_ap_refusal's (the move preview reads
        -- it too); spend_ap then pays, and gives the same reasons.
        local reason = Phases.move_ap_refusal()
        local ok = reason == nil
        if ok then
            ok, reason = Actions.spend_ap(Config.AP_COST_MOVE)
        end
        if not ok then
            -- Nothing moved: restore the previous undo point (the push above
            -- would otherwise replace it with a no-op Undo).
            State.undo_snapshot, State.undo_mover, State.undo_available, State.undo_grant =
                prev_undo_snapshot, prev_undo_mover, prev_undo_available, prev_undo_grant
            if printToAll then
                printToAll("Move failed: " .. (reason or "no AP"), { r = 1, g = 0.4, b = 0.4 })
            end
            -- S50: snap the standee back like every sibling rejection arm --
            -- the logical position never changed, so leaving the model at the
            -- drop spot split the table from the engine.
            local unit = State.units[uid]
            if unit and unit.position and unit.guid then
                Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
            end
            Phases._prompt_action()
            return
        end
    end

    -- Single Minded: a successful move commits the activation to move-kind.
    -- Redundant with the use_free_move commit, but covers the paid-first edge
    -- (free already spent, or no free) so the lock still latches.
    if State.current_activation and Phases.single_minded_restricts(State.current_activation) then
        State.current_activation.sm_choice = "move"
    end

    -- Check retaliation for leaving engagement. Refresh engaged pairs
    -- first so a stale set from before deploy / between phases doesn't
    -- silently drop retaliators.
    local retaliators = {}
    if Engagement and Engagement.update then
        Engagement.update()
    end
    if Engagement and Engagement.check_retaliation then
        local ret = Engagement.check_retaliation(uid, "move")
        retaliators = ret.retaliators or {}
    end

    -- Capture the moving unit's owner BEFORE retaliation runs. If retaliation
    -- kills the unit, Combat.process_defeat clears State.current_activation
    -- (combat.lua:1110) *before* the retaliation callback returns —
    -- previously the callback re-read current_activation, got nil, and
    -- silently skipped the _action_after_activation handoff, leaving the
    -- game frozen on a stale RETALIATION prompt with no next-player prompt.
    -- Live-confirmed 2026-05-22 (Skirmisher move-while-engaged killed by
    -- Warfront Commander free-hit; HUD stuck, pending_decision=nil).
    local moving_owner = (State.units[uid] and State.units[uid].owner) or State.active_player

    -- Snapshot the mover's logical position BEFORE the free-hit. If a
    -- free-hit handler force-moves the unit (Knockback push pre-damage),
    -- we want the planned move to end at the push destination, not snap
    -- back to the original drag target. Live-reported 2026-05-26: free-hit
    -- Knockback popup fired but the standee ended at the original drag dest.
    local origin = State.units[uid] and State.units[uid].position
    local origin_x = origin and (origin.x or origin[1]) or 0
    local origin_z = origin and (origin.z or origin[3]) or 0

    local function after_retaliation()
        if not State.units[uid] then
            -- Unit killed by retaliation
            --
            -- 🔴 S43 / CA-50 fix round 5, the fourth door with the SEATS
            -- REVERSED. Here the killer is the OPPONENT's retaliator, so the
            -- legacy free cast that follows the kill belongs to the opponent —
            -- and it is THEIR draw prompt this hand-off would displace, on the
            -- device they are about to be handed. THE SLOT: every free hit in
            -- the chain has resolved (this continuation is what they call), so
            -- the only live entry is one promoted inline by a chain-back-free
            -- effect. `_action_after_activation` flips the badge only when the
            -- live prompt does NOT belong to the incoming seat, so the common
            -- case here — the retaliator's own seat is next — still flips now.
            --
            -- ⚠️ NO CONSTRUCTED ROUTE TO *THIS* COPY, and the flag is here to
            -- match its twin rather than because a driver reached it. Measured
            -- in fix round 5: removing `{ queue = true }` from this arm alone
            -- leaves the whole suite green. `resolve_ret`'s own callback checks
            -- `State.units[uid]` on every free hit and returns through the twin
            -- below, so by the time the chain falls through to here the mover
            -- was alive at the last check and nothing between that check and
            -- this line can kill it; the `#retaliators == 0` caller reaches this
            -- function with the mover alive by construction. Treat as
            -- defense-in-depth (same standing as the S30 A3 branch in
            -- `_action_execute`): if you do construct a route, record it here
            -- rather than re-asserting that one exists.
            Actions.end_activation()
            if moving_owner then
                Phases._action_after_activation(moving_owner, { queue = true })
            end
            return
        end

        -- If a free-hit handler pushed/pulled the mover, honor that
        -- position — the planned move is interrupted at the push spot,
        -- and Movement.force_push already setPositionSmooth'd the standee.
        local current = State.units[uid].position
        local cx = current and (current.x or current[1]) or 0
        local cz = current and (current.z or current[3]) or 0
        local was_force_moved = math.abs(cx - origin_x) > 0.001 or math.abs(cz - origin_z) > 0.001

        if was_force_moved then
            -- Skip the planned destination overwrite. Engagement /
            -- on_move_resolved still need to fire so downstream UI +
            -- engagement state stay in sync; pass the post-push
            -- position as the move's effective destination.
            dest = current
        elseif Bridge and Bridge.move_unit then
            -- S80 (CP-i): the standee follows the witness path.
            Bridge.move_unit(uid, dest, validation.path)
        else
            State.units[uid].position = dest
        end

        -- S24 Stage 5: on_move_resolved carries an opt-in `continuations` queue.
        -- A handler that needs to raise a player prompt — a lethal Hazardous
        -- tick reaching Persist / Protection — defers onto it instead of
        -- resolving inline, and this tail waits for the drain before it
        -- re-prompts. Without the wait, _prompt_action takes the single
        -- State.pending_decision slot out from under the reaction and the damage
        -- is dropped entirely (terrain.lua, apply_hazardous_damage's doc block).
        --
        -- The drain is advance-on-failure, so `tail` is reachable from INSIDE
        -- its pcall whenever a continuation resolves inline; a throw there would
        -- be swallowed and re-advance the drain, running the tail twice (double
        -- prompt, double handoff, double clear_undo). One-shot guarded for that
        -- reason, mirroring combat.lua's `applied` / `tail_ran` / `finalized`.
        -- S63 (CA-22): `origin` + `traversal` let the Hazardous handler judge
        -- the PATH (Terrain.base_path_enters_terrain). A mover a free hit
        -- pushed did not walk the chord from its origin to the push spot --
        -- the push emitted its own event for that slide -- so that arm is a
        -- hop ("none"); the ordinary move swept its base ("base"). `origin`
        -- is the reference taken before the retaliation chain; copied here
        -- (Movement.copy_xyz) so the payload owns its table -- Bridge.move_unit
        -- rebinds unit.position and never writes into the old table, so the
        -- reference is still the pre-move point (S63 review, lenses B / C).
        local payload = {
            unit_id = uid,
            origin = _origin_copy(origin),
            destination = dest,
            traversal = was_force_moved and "none" or "base",
            -- S80 (CA-15, CP-g): where the base actually went -- a curved
            -- move's witness path (the chord when it was clear).
            path = (not was_force_moved) and validation.path or nil,
            continuations = {},
        }
        local tail_ran = false
        local function tail()
            if tail_ran then
                return
            end
            tail_ran = true
            if UI_Engine and UI_Engine.update then
                UI_Engine.update()
            end
            -- S57 / CA-39: the `action_resolved` window for a PAID move -- the
            -- second of the three 1-AP emitters (perform_attack's is the first,
            -- _action_skill's callback the third). Raised HERE and not in
            -- _resume_after_move: that function is re-entered by the charge,
            -- the shift and every Overwatch yield, and runs twice per yielded
            -- move. This tail runs exactly once, after on_move_resolved, the
            -- Overwatch chain and the hazard continuations, and before the
            -- mover's menu -- the move has fully resolved, which is the
            -- card's trigger. Gates: the move cost 1 AP (not a free move), the
            -- mover is alive and still the active unit (a lethal hazard tick
            -- nils the activation; the handoff below is then the whole tail),
            -- and no swift is already resolving (perform_attack's guard).
            -- R-S50-1: a prompt actually raised on the other seat means they
            -- have had a say, so the move is no longer undoable -- cleared
            -- only when the window suspended (a declined offer writes nothing
            -- serialized, so State.undo_is_clean alone would keep offering
            -- Undo).
            if
                paid_ap == 1
                and State.units[uid]
                and State.current_activation
                and State.current_activation.unit_id == uid
                and SpellsSwift
                and SpellsSwift.check_timing_window
                and not _resolving_swift()
            then
                local resumed = false
                local function after_window()
                    if resumed then
                        return
                    end
                    resumed = true
                    Phases._resume_after_move(moving_owner)
                end
                SpellsSwift.check_timing_window("action_resolved", {
                    actor_id = uid,
                    action_type = "move",
                    destination = dest,
                    ap_cost = paid_ap,
                }, function()
                    after_window()
                end)
                -- Suspended = a prompt is live on the other seat (the offer,
                -- or -- when a scripted answer took the offer inline -- the
                -- mirror's own prompt). Keyed on the suspension, not on a
                -- prompt type, so a bot's inline answer is covered too.
                if not resumed then
                    State.clear_undo()
                end
                return
            end
            Phases._resume_after_move(moving_owner)
        end
        -- Also one-shot: this closure is handed to Phases._move_continuation,
        -- and re-running it would re-run every queued continuation (DOUBLE
        -- DAMAGE), which the terminal guard inside drain_continuations cannot
        -- catch -- that one protects `on_done` only, not the list. Measured by
        -- the S24 Stage 5 adversarial pass: a mover on a Hazardous 3 piece goes
        -- 10 -> 7 -> 4 when the stash is invoked twice. `tail_ran` does NOT
        -- cover this: it dedupes the terminal, not the queued continuations.
        local drained = false
        local function drain_then_tail()
            if drained then
                return
            end
            drained = true
            Events.drain_continuations(payload.continuations, tail, "on_move_resolved")
        end

        Events.fire("on_move_resolved", payload)
        -- Hoisted OUT of the deferred tail and back to immediately after the
        -- fire, where it ran before S24 Stage 5. Engagement.update() is a pure
        -- recompute of adjacency from positions and the move has already
        -- happened, so it is correct here -- and deferring it left
        -- Engagement.is_engaged STALE for the entire duration of an Overwatch
        -- prompt, which the HUD reads (bridge.lua:2137, :3101, phases.lua).
        -- The tail was supposed to move VERBATIM; this restores that.
        if Engagement and Engagement.update then
            Engagement.update()
        end
        -- Overwatch raises INLINE during the fire above (resumes_flow) while the
        -- hazard tick DEFERS. Draining right here would raise a Persist prompt
        -- over the live Overwatch prompt — the same clobber one layer up — so
        -- the yield stashes `drain_then_tail`, not the bare tail, and
        -- _resume_after_move pops it once the reaction chain ends.
        --
        -- R-S50-1: a yield means a resumes_flow reaction prompt (Overwatch) was
        -- raised for this move, so the other seat has had a say and the move is
        -- no longer undoable -- even when that prompt is declined or finds no
        -- legal attack, which write nothing serialized.
        if Phases._yield_after_move(drain_then_tail) then
            State.clear_undo()
        else
            drain_then_tail()
        end
    end

    if #retaliators > 0 and Combat and Combat.resolve_retaliation then
        local function resolve_ret(index)
            if index > #retaliators then
                after_retaliation()
                return
            end
            -- Engagement-leaving free hit (game_rules §6.3) — distinct from
            -- skill-driven Counterattack / Riposte.
            Combat.resolve_retaliation(retaliators[index], uid, function()
                if not State.units[uid] then
                    -- Same arm, one free hit earlier in the chain: see
                    -- `after_retaliation` above for the walk and the seats.
                    Actions.end_activation()
                    if moving_owner then
                        Phases._action_after_activation(moving_owner, { queue = true })
                    end
                    return
                end
                resolve_ret(index + 1)
            end, "free_hit")
        end
        resolve_ret(1)
    else
        after_retaliation()
    end
end

---Handle an attack action: delegate to Actions.perform_attack, re-prompt.
---@param uid string
---@param target_id string
---@param attack_type string "melee"|"ranged"
function Phases._action_attack(uid, target_id, attack_type)
    -- Single Minded free attack: the first attack of an attack-committed (or
    -- uncommitted) activation costs 0 AP. perform_attack consumes the SM free
    -- and commits to attack-kind on a valid attack.
    local free = Actions.sm_free_attack_available and Actions.sm_free_attack_available(uid)
    Actions.perform_attack(uid, target_id, attack_type, function(result)
        if not result.valid and printToAll then
            printToAll("Attack failed: " .. (result.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
        elseif result.cancelled and printToAll then
            -- S54: a CANCELLED attack ({valid=true, cancelled=true}: "target
            -- no longer exists" after a reaction removed it, "attacker no
            -- longer exists", or -- ranged only -- "attacker defeated by
            -- retaliation", whose defeat line already printed) leaves the AP
            -- SPENT and used to print nothing, so the seat watched the AP go
            -- with no line. Say why, in the refusal tint. The charge twin and
            -- the Cleave door print the same.
            printToAll("Attack ended: " .. (result.reason or "unknown"), REFUSAL_AMBER)
        end
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        -- Re-prompt if activation still active. Drain Cleave first: a melee kill
        -- by this attack may have granted an immediate free attack (consumed via
        -- a prompt before the normal menu so it can't be deferred).
        --
        -- 🔴 S43 / CA-50 fix round 4 — THE FOURTH DOOR, and an attack is not an
        -- obvious place to look for one. Liastrum Transmuter and Chaotic Impulse
        -- (effects/legacies.lua) both listen on `on_unit_defeated` and offer the
        -- seat a FREE CAST of any channel/swift in hand; Barter and Call to Arms
        -- qualify, and both equip with `reason = "play"`. So a kill made by this
        -- attack can leave Hammerhaft's "may draw" prompt promoted inline, and
        -- this tail is where control comes back.
        --
        -- WHAT THE SLOT HOLDS HERE: the `action_choose_action` that launched the
        -- attack was resolved (slot cleared) before `_action_execute` ran; every
        -- reaction window and the defeat drain chain back through their own
        -- terminals before `perform_attack`'s on_complete fires; and
        -- `_drain_cleave_attacks` resolves its own prompts before calling its
        -- continuation. So the slot is empty EXCEPT for an entry promoted inline
        -- by an effect that owes no chain-back — the `State.enqueue_decision`
        -- class, of which the draw prompt is the live example.
        if State.current_activation then
            Phases._drain_cleave_attacks(uid, Phases._menu_after_attack)
        else
            -- Activation ended (e.g. unit killed by retaliation)
            local unit = State.units[uid]
            local owner = unit and unit.owner or State.active_player
            Phases._action_after_activation(owner, { queue = true })
        end
    end, { free = free })
end

---S405 (item B, planeval17 g3): the menu after an attack or a charge -- first any grant a spell cast INSIDE the
---attack recorded on the activation (Reclaim Spell's cast in the defeat's drain: Adrenaline Rush, "An ally performs
---an action or uses an ability that costs 1AP"). Before, the tail raised the menu with the grant undriven, so the
---ally never acted. With no open grant the menu is raised exactly as before.
function Phases._menu_after_attack()
    local act = State.current_activation
    for _, ga in ipairs((act and act.granted_actions) or {}) do
        if not ga.consumed and not ga.skipped then
            Phases._drain_granted_actions(function()
                Phases._prompt_action({ queue = true })
            end)
            return
        end
    end
    Phases._prompt_action({ queue = true })
end

-- =========================================================
-- S201: skills that perform a charge (Rushdown, Nar'Tak Bluebane)
-- =========================================================

---The charge skill the skills panel's button armed: { unit_id, skill_name },
---or nil. Module state like `Phases._action_mode` (not serialized: a reload
---drops an armed, not yet dragged Rushdown; nothing was spent). Read only
---while `_action_mode == "charge"` (Phases.armed_charge_skill), cleared when a
---charge commits (Phases._action_charge_execute) and by the Charge toggle
---(main.lua onToggleChargeMode), which therefore always means the plain Charge.
Phases._charge_skill_armed = nil

---Is `skill_name` an AP skill performed through the charge door (`def.charge`)?
---@param skill_name any
---@return boolean
function Phases._is_charge_skill(skill_name)
    local def = type(skill_name) == "string" and APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[skill_name]
    return (def and def.charge == true) or false
end

---The charge skill `uid` can use now (APSkills.can_use_skill), first by name,
---or nil: what the bot and the agent view put on a charge answer
---(`skill_name`), since such a skill is that same charge with more.
---@param uid string
---@return string|nil
function Phases.usable_charge_skill(uid)
    local names = {}
    for name, def in pairs(APSkills and APSkills.DEFINITIONS or {}) do
        if type(def) == "table" and def.charge == true then
            names[#names + 1] = name
        end
    end
    table.sort(names)
    for _, name in ipairs(names) do
        local ok, check = pcall(APSkills.can_use_skill, uid, name)
        if ok and type(check) == "table" and check.valid then
            return name
        end
    end
    return nil
end

---The charge skill armed for `uid`'s next charge drag, or nil.
---@param uid string
---@return string|nil
function Phases.armed_charge_skill(uid)
    local armed = Phases._charge_skill_armed
    if Phases._action_mode ~= "charge" or type(armed) ~= "table" or armed.unit_id ~= uid then
        return nil
    end
    return armed.skill_name
end

---Why `uid` may not perform the charge skill `skill_name` now, or nil. The
---skill's own check (APSkills.can_use_skill: the activation, the skill, 2 AP,
---a unit that can melee); the per-target and landing checks are the charge
---door's.
---@param uid string
---@param skill_name string
---@return string|nil
function Phases._charge_skill_refusal(uid, skill_name)
    if not Phases._is_charge_skill(skill_name) then
        return "not a charge ability"
    end
    local check = APSkills.can_use_skill(uid, skill_name)
    if not check.valid then
        return tostring(check.reason or "cannot be used now")
    end
    return nil
end

---The skills panel's door for a charge skill (Rushdown). With a `dest` (an
---answer that names the drop) the charge is made at once through the charge
---door. Without one -- the HUD button -- the skill is ARMED: the menu comes
---back in charge mode (the 2xSPD circle, the "Charge" toggle lit, a line saying
---what to do), and the drag of the active unit's standee is the charge
---(main.lua resolves it as `{ action = "charge", destination }`, and
---Phases._action_execute reads the arm). Refused with a line and the menu when
---the skill cannot be used: nothing is spent.
---@param uid string
---@param skill_name string
---@param dest table|nil
function Phases._action_charge_skill(uid, skill_name, dest)
    local why = Phases._charge_skill_refusal(uid, skill_name)
    if why then
        if printToAll then
            printToAll(tostring(skill_name) .. ": " .. why, { r = 1, g = 0.4, b = 0.4 })
        end
        Phases._prompt_action()
        return
    end
    if type(dest) == "table" then
        Phases._action_charge_drag(uid, dest, { skill_name = skill_name })
        return
    end
    Phases._action_mode = "charge"
    Phases._charge_skill_armed = { unit_id = uid, skill_name = skill_name }
    if printToAll then
        local unit = State.units[uid]
        printToAll(
            tostring(skill_name)
                .. ": drag "
                .. tostring(unit and unit.card_name or uid)
                .. " into melee reach of an enemy to charge it (click Charge to cancel).",
            { r = 0.7, g = 0.9, b = 1 }
        )
    end
    Phases._prompt_action()
    -- The render comes AFTER the menu is raised again (owner, live, 2026-12-16): the charge aid's rings and Charge
    -- buttons are on only while the menu is the live decision (Bridge.charge_aid_unit), and this door runs from
    -- the menu's own answer, with nothing pending. Rendered first, the buttons came only with the next render
    -- (the player moving a unit).
    if Bridge and Bridge._render_overlays then
        pcall(Bridge._render_overlays)
    end
end

---Drag-based charge: standee dropped within 2xSPD while charge mode is
---active. Target is resolved by adjacency to the drop point.
---  * 0 candidates: reject + snap standee back.
---  * 1 candidate: run charge to that target, using the drop point as
---    the destination (so the charger lands where the player placed it).
---  * 2+ candidates: only those whose landing the door accepts are kept
---    (S237 round 2): one -> charged at once; several -> a pick; none ->
---    refused (Phases.charge_drop_verdict).
---Small 2xSPD overshoots are clamped onto the 2xSPD circle using the
---same tolerance Movement.clamp_to_speed uses for move / shift.
---S201: `opts.skill_name` -- the charge is that skill's (Rushdown), carried
---through the pick to Phases._action_charge_execute.
---@param uid string
---@param dest table Drop position {x,y,z}
---@param opts table|nil { skill_name = string }
function Phases._action_charge_drag(uid, dest, opts)
    if not dest then
        Phases._prompt_action()
        return
    end
    local unit = State.units[uid]
    -- S237: the drop's verdict is Phases.charge_drop_verdict -- the ONE pure
    -- core the live charge lane (Bridge.charge_preview_compute) reads too, so
    -- a green lane is a drop this door accepts and a red one a drop it refuses.
    -- This door only prints the verdict's lines and acts on it.
    local v = Phases.charge_drop_verdict(uid, dest)
    if v.stage == "no_speed" then
        if printToAll then
            printToAll(v.message, { r = 1, g = 0.4, b = 0.4 })
        end
        Phases._prompt_action()
        return
    end
    if v.clamped and printToAll then
        printToAll("Charge clamped to 2xSPD limit", { r = 0.7, g = 0.9, b = 1 })
    end
    dest = v.dest

    local function _snap_back()
        local standee = unit.guid and getObjectFromGUID and getObjectFromGUID(unit.guid)
        Phases._snap_standee_to(standee, unit.position)
    end

    if v.stage == "too_far" or v.stage == "no_candidate" then
        if printToAll then
            printToAll(v.message, { r = 1, g = 0.4, b = 0.4 })
        end
        _snap_back()
        Phases._prompt_action()
        return
    end

    local candidates = v.candidates

    if #candidates == 1 then
        Phases._action_charge_execute(uid, candidates[1], dest, opts)
        return
    end
    -- S237 round 2: a click-to-charge (Phases.charge_click) names its target;
    -- when the landing it chose also reaches other enemies, that target is
    -- charged without a pick. Only that door sets `click_target` (a bot's or
    -- the agent's `target_id` is NOT read here, as before).
    local clicked = opts and opts.click_target
    if clicked then
        for _, cid in ipairs(candidates) do
            if cid == clicked then
                Phases._action_charge_execute(uid, cid, dest, opts)
                return
            end
        end
    end

    -- Multiple candidates: ask the player which to charge.
    State.set_pending_decision({
        type = "action_charge_pick_target",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            destination = dest,
            candidates = candidates,
            -- S201: the charge skill this pick is for (Rushdown), for the HUD.
            skill_name = opts and opts.skill_name or nil,
        },
        callback = function(choice)
            local picked = (type(choice) == "table") and choice.target_id or nil
            if picked then
                Phases._action_charge_execute(uid, picked, dest, opts)
            else
                _snap_back()
                Phases._prompt_action()
            end
        end,
    })
end

---S237: what a charge DROP of `uid` at `dest` would do, decided without a
---side effect -- the pure core of Phases._action_charge_drag, which prints and
---acts on this verdict, and of the live charge lane
---(Bridge.charge_preview_compute), which draws it. In the drag door's order:
---the speed stat, the 2xSPD clamp of a small overshoot, the 2xSPD bound, the
---enemies within the charger's melee reach of the drop, the line-of-effect
---filter of several, then (one candidate) Phases._charge_landing -- the
---executor's own landing door. Nothing is printed, spent or moved.
---`stage`:
---  "no_speed" | "too_far" | "no_candidate" -- refused before any target (the
---    door prints `message` and snaps back);
---  "landing"  -- one candidate: `land` is Phases._charge_landing's answer,
---    which _action_charge_execute re-runs on the same point;
---  "pick"     -- several: the door raises the pick; `lands` holds each kept
---    candidate's landing answer, `ok` is true when any of them is valid.
---`ok` is the drop's outcome for the lane: true exactly when the door accepts
---the drop (or offers a pick with a landing it accepts).
---@param uid string
---@param dest table {x, y, z}
---@return table { stage, ok, dest, clamped, message, candidates, target_id, land, lands }
function Phases.charge_drop_verdict(uid, dest)
    local unit = State.units[uid]
    if not unit or not unit.stats or type(unit.stats.spd) ~= "number" or not unit.position then
        return { stage = "no_speed", ok = false, dest = dest, message = "Invalid charge: null speed stat" }
    end
    local eff_spd = Combat and Combat.effective_stat(uid, "spd") or unit.stats.spd
    local max_inches = eff_spd * Config.CHARGE_SPEED_MULTIPLIER
    local v = { ok = false, clamped = false, max_inches = max_inches }

    -- Clamp tiny overshoots onto the 2xSPD circle. Mirrors move / shift.
    local clamped, was_clamped = Movement.clamp_to_speed(unit.position, dest, max_inches)
    if was_clamped and clamped then
        dest = clamped
        v.clamped = true
    end
    v.dest = dest

    local dist_inches = Movement.to_inches(Movement.distance(unit.position, dest))
    v.dist_inches = dist_inches
    if dist_inches > max_inches + 0.001 then
        v.stage = "too_far"
        v.message = string.format('Invalid charge: exceeds 2xSPD (%.2f" > %d")', dist_inches, max_inches)
        return v
    end

    -- Find enemies adjacent (rim <= MELEE_RANGE) to the drop point.
    local candidates = {}
    local charger_radius = Movement.base_radius_of(unit)
    -- S128: within the charger's melee reach (Combat.melee_reach), RB p22 step 4.
    local drop_reach = (Combat and Combat.melee_reach and Combat.melee_reach(uid)) or Config.MELEE_RANGE
    for enemy_id, enemy in pairs(State.units) do
        if enemy.owner and enemy.owner ~= unit.owner and enemy.position then
            local center = Movement.to_inches(Movement.distance(dest, enemy.position))
            local enemy_radius = Movement.base_radius_of(enemy)
            local rim = math.max(0, center - charger_radius - enemy_radius)
            if rim <= drop_reach + 0.001 then
                table.insert(candidates, enemy_id)
            end
        end
    end
    table.sort(candidates)

    if #candidates == 0 then
        v.stage = "no_candidate"
        v.message = "Invalid charge: must land adjacent to an enemy"
        v.candidates = candidates
        return v
    end

    -- S92 (fix round m3): never offer a pick the door would refuse for line of
    -- effect -- the same pure check _action_charge_execute runs. One survivor
    -- is charged directly; none -> the first goes through the executor's own
    -- refusal arm (the LoE line, no AP, snap back, re-prompt).
    --
    -- S237 round 2 (F3, a behaviour change): of several candidates only those
    -- whose landing the door ACCEPTS are kept. Before, every candidate not
    -- refused for line of effect was offered, so a pick could offer a target
    -- the executor then refused (2 AP not spent, but the drop wasted). Now:
    -- several valid -> the pick offers exactly those; one valid -> it is
    -- charged without a pick; none -> the executor's refusal arm on the first
    -- candidate refused for a reason other than line of effect (else the
    -- first), so the line printed is the most telling one.
    local lands = {}
    if #candidates > 1 then
        local valid, first_other = {}, nil
        for _, cid in ipairs(candidates) do
            local land = Phases._charge_landing(uid, cid, dest)
            lands[cid] = land
            if land.valid then
                valid[#valid + 1] = cid
            elseif first_other == nil and not land.no_loe then
                first_other = cid
            end
        end
        if #valid == 0 then
            candidates = { first_other or candidates[1] }
        else
            candidates = valid
        end
    end
    v.candidates = candidates

    if #candidates == 1 then
        v.stage = "landing"
        v.target_id = candidates[1]
        v.land = lands[candidates[1]] or Phases._charge_landing(uid, candidates[1], dest)
        v.ok = v.land.valid == true
        return v
    end
    -- Several valid landings: the pick (every offered target is accepted).
    v.stage = "pick"
    v.lands = lands
    v.ok = true
    v.target_id = candidates[1]
    return v
end

---S237 round 2: why the charge DOOR refuses `uid` a charge before any target
---is looked at, as the line the door prints -- the activation gate
---(Phases.action_gate_refusal for "charge": Single Minded's lock, ...), then an
---armed charge skill's own check (Rushdown) -- or nil. With `opts.ap` the AP the
---executor spends is checked last ("Charge failed: insufficient AP"). The
---charge aid's rings and buttons read it, so a unit that may not charge at all
---shows every enemy red with this reason. Pure.
---@param uid string
---@param opts table|nil { ap = boolean }
---@return string|nil
function Phases.charge_door_refusal(uid, opts)
    if Phases.action_gate_refusal then
        local why = Phases.action_gate_refusal(uid, "charge")
        if why then
            return why
        end
    end
    local skill = Phases.armed_charge_skill and Phases.armed_charge_skill(uid)
    if skill and Phases._charge_skill_refusal then
        local why = Phases._charge_skill_refusal(uid, skill)
        if why then
            return tostring(skill) .. ": " .. why
        end
    end
    if opts and opts.ap then
        local act = State.current_activation
        if not act or (tonumber(act.ap) or 0) < (Config.AP_COST_SHIFT or 2) then
            return "Charge failed: insufficient AP"
        end
    end
    return nil
end

---S237 round 2 (Part C, owner 2026-12-13): a click on an enemy's "Charge"
---button in Charge mode. The landing is the engine's -- the one the charge
---aid's classification found (Movement.charge_door_landing_any, cached in
---Bridge._charge_aid), re-checked now through the drag door's pure core; when
---it no longer passes, the classification is recomputed once. A chargeable
---target: the green lane is drawn (Bridge.charge_flash) and the click answers
---the menu exactly as a drag dropped on that landing does --
---`{ action = "charge", destination = landing, click_target = target_id }`
---through UI_Decision.resolve, so Phases._action_execute's gates, the drag
---door and Phases._action_charge_execute run as for a drag; the standee then
---glides there through Bridge.move_unit like a bot's charge (it is still at
---the start, so the glide is the whole run). Anything else: nothing is spent
---and no prompt changes; the red lane is drawn toward the target, its blocker
---outlined, and the chat says "Cannot charge <name>: <reason>".
---@param uid string the active unit
---@param target_id string the clicked enemy
---@return boolean charged true when the charge was sent to the door
---S237 round 4 (P4): confirm the armed click-to-charge -- the ONE confirm
---path, shared by the armed target's "Confirm" standee button (which reaches
---it through Phases.charge_click) and the prompt row's Confirm (ui.lua
---onDecisionBtn1). The landing is re-validated now; a confirm with nothing
---armed (a second confirm after the first) is a no-op.
---@return boolean charged
function Phases.charge_confirm()
    local a = Bridge and Bridge._charge_armed
    if not a or State.pending_decision ~= a.decision then
        return false
    end
    return Phases.charge_click(a.uid, a.target_id)
end

---S237 round 3 (R3): would a click-to-charge on `target_id` landing at
---`dest` be accepted? The drag door's own verdict (Phases.charge_drop_verdict)
---on `dest` is ok AND names `target_id` among its candidates -- exactly what
---Phases._action_charge_drag needs to charge that target with `click_target`.
---The charge aid's classification (Movement.charge_targets) marks an enemy
---"ok" only through this check, and Phases.charge_click re-runs it at the
---click, so a green ring / button and the click cannot disagree. Not pure on
---its own (it reads the engagement): callers wrap it in Movement.pure_query.
---@param uid string
---@param target_id string
---@param dest table|nil
---@return boolean
function Phases.charge_landing_accepts(uid, target_id, dest)
    if type(dest) ~= "table" then
        return false
    end
    local v = Phases.charge_drop_verdict(uid, dest)
    if type(v) ~= "table" or not v.ok then
        return false
    end
    for _, cid in ipairs(v.candidates or {}) do
        if cid == target_id then
            return true
        end
    end
    return false
end

function Phases.charge_click(uid, target_id)
    local act = State.current_activation
    local d = State.pending_decision
    if
        not (act and act.unit_id == uid and d and d.type == "action_choose_action")
        or Phases._action_mode ~= "charge"
        or not (Bridge and Bridge._charge_aid_entries)
    then
        return false
    end
    local target = State.units[target_id]
    if not (State.units[uid] and target) then
        return false
    end
    local function entry_for()
        for _, e in ipairs(Bridge._charge_aid_entries(uid)) do
            if e.target_id == target_id then
                return e
            end
        end
        return nil
    end
    local function landing_ok(dest)
        local ok, accepted = Movement.pure_query(Phases.charge_landing_accepts, uid, target_id, dest)
        return ok and accepted == true
    end
    local e = entry_for()
    if e and e.status == "ok" and not landing_ok(e.landing) then
        -- Stale: recompute once. The recomputed list is a new table, so the
        -- next render repaints the Charge buttons from it (round 3, R2).
        Bridge._charge_aid = nil
        e = entry_for()
        if e and e.status == "ok" and not landing_ok(e.landing) then
            -- Unreachable by construction (the classification marks "ok"
            -- through the same check on the same board); kept so the ring,
            -- the button and the click still agree if it ever happens.
            e.status, e.reason, e.landing = "blocked", "no room to land", nil
        end
        if Bridge.show_charge_buttons then
            pcall(Bridge.show_charge_buttons, uid)
        end
    end
    if e and e.status == "ok" then
        -- Round 4 (P4, owner: a charge cannot be undone): the first click
        -- ARMS (nothing spent, the lane held, the button reads "Confirm");
        -- a click on the armed target (its "Confirm") or the prompt row's
        -- Confirm (Phases.charge_confirm) runs it. Armed on another landing
        -- (the board moved and the landing was recomputed): armed again, so
        -- the lane the player confirms is the one the charge takes.
        local a = Bridge._charge_armed
        local same = a
            and a.uid == uid
            and a.target_id == target_id
            and a.decision == d
            and Movement.distance(a.landing, e.landing) < 1e-6
        if not same then
            Bridge.charge_arm(uid, target_id, e.landing)
            return false
        end
        Bridge._charge_armed = nil
        if Bridge._charge_flash and Bridge._charge_flash.state == "armed" then
            Bridge._charge_flash = nil
        end
        -- Round 3 (R1): the green lane is drawn when the standee starts to
        -- move (the `before_move` hook of Phases._action_charge_execute), not
        -- here -- free hits from engaged enemies come first.
        UI_Decision.resolve({ action = "charge", destination = e.landing, click_target = target_id })
        return true
    end
    -- A refused click cancels an armed charge first (round 4).
    if Bridge.charge_disarm then
        Bridge.charge_disarm({ no_render = true })
    end
    -- Round 4: the plain wording (the classification's reasons already are).
    local reason = (e and e.reason) or "out of charge range"
    if printToAll then
        printToAll(
            "Cannot charge " .. tostring(target.card_name or target_id) .. ": " .. tostring(reason),
            { r = 1, g = 0.4, b = 0.4 }
        )
    end
    if Bridge.charge_refused_lane and Bridge.charge_flash then
        local dest, blocker, terrain = Bridge.charge_refused_lane(uid, target_id)
        if dest then
            -- S249: a charge refused for leaving the line shows the line
            -- there is (white), beside the red lane the base cannot take.
            local line = nil
            local suffix = Movement.CHARGE_OFF_LINE_SUFFIX
            if suffix and Movement.charge_clear_line and tostring(reason):find(suffix, 1, true) then
                line = Movement.charge_clear_line(uid, target_id)
            end
            Bridge.charge_flash(uid, dest, "refused", blocker, terrain, nil, line)
        end
    end
    return false
end

---The charge's landing checks, shared by the drag charge
---(Phases._action_charge_execute) and the reactive charge (Phases.reactive_charge,
---S77): the per-target gate, then the edge pull and the overlap nudge on `dest`,
---the landing predicate and the reach / 2xSPD re-measure on the FINAL point.
---NOTHING is committed or spent here -- the caller snaps / announces on the
---result (Phases._charge_announce_landing) and prints `reason` on a refusal.
---@param uid string
---@param target_id string
---@param dest table|nil the proposed landing point {x,y,z}
---@return table { valid = true, dest, pull_announce, nudge_standee } | { valid = false, reason }
function Phases._charge_landing(uid, target_id, dest)
    -- S52 fix round: refresh engagement BEFORE validating. validate_charge's
    -- "already engaged with target" term (§6.4 step 2) reads _engaged_pairs;
    -- on a stale set an already-engaged target used to validate, spend 2 AP,
    -- and only then be found adjacent. Pure recompute from positions.
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local validation = Movement.validate_charge(uid, target_id)
    if not validation.valid then
        -- S193 (item 4.2): a LoS refusal names its first blocker.
        local why = validation.reason
        if Movement.charge_refusal_text then
            why = Movement.charge_refusal_text(validation)
        end
        -- S237 round 4: a blocking terrain piece's guid, for the charge aid's outline.
        return { valid = false, reason = why or "unknown", terrain_blocker = validation.blocked_by_terrain }
    end

    -- Final-position overlap NUDGE first. Rules §6.4 requires the charger to
    -- end within melee reach of the target, not on top of another base.
    -- Mirrors _action_move / _action_shift, which clamp BEFORE they validate:
    -- a small overshoot gets nudged rim-to-rim; a deep overlap rejects the
    -- charge before any AP is spent. The nudge is only COMMITTED (standee
    -- moved, line printed) after the landing predicate below has accepted the
    -- nudged point -- S59 review finding: running the region check on the raw
    -- drop and nudging afterwards let a charge end inside a rock by up to the
    -- 0.5" tolerance.
    local nudge_announce = nil
    -- S61 (CA-1): the battlefield-edge pull, before the overlap nudge (see
    -- _apply_move_clamps). Like the overlap nudge it is only COMMITTED --
    -- standee moved, line printed -- after the landing predicate accepts the
    -- final point; a deeper overhang is left for the predicate to refuse.
    local pull_announce = false
    local unit_for_pull = State.units[uid]
    if dest and unit_for_pull and Movement and Movement.clamp_base_to_bounds then
        local pulled, was_pulled = Movement.clamp_base_to_bounds(
            dest,
            Movement.base_radius_of(unit_for_pull),
            Config.PLACEMENT_AUTOCORRECT_TOLERANCE
        )
        if was_pulled and pulled then
            dest = pulled
            pull_announce = true
        end
    end
    if dest and Bridge and Bridge.clamp_to_no_overlap then
        local unit_for_overlap = State.units[uid]
        local standee = unit_for_overlap and unit_for_overlap.guid and getObjectFromGUID(unit_for_overlap.guid)
        local nudged, was_nudged = Bridge.clamp_to_no_overlap(dest, standee)
        if nudged == nil then
            return { valid = false, reason = "would stack on another unit" }
        end
        if was_nudged then
            dest = nudged
            nudge_announce = standee
        end
    end

    -- The landing point (S59 audit CA-20; S60 CA-19 + CA-16; S61 CA-1 -- the
    -- base fully on the battlefield, clause 0), judged on the
    -- FINAL destination: the charger's base at the destination must not
    -- overlap a tall/short region; a walker's straight line from its current
    -- centre to the destination must sweep no other model's or husk's base
    -- and no tall/short region (a capsule of its base radius since S60 --
    -- CA-16); no charger's swept base may cross its own TARGET's base beyond
    -- the nudge tolerance; a flyer skips the sweep (it passes over) but may
    -- not END on a model or husk. ONE predicate,
    -- Movement.validate_charge_destination, shared with can_charge_any so
    -- Frenzied's "if able" and this door agree. Done before AP is spent so a
    -- rejected charge does not consume the activation's budget.
    local unit_for_path = State.units[uid]
    -- S246: a landing reached round an obstacle carries its route (the dodge
    -- the rule allows, Movement.charge_dodge_route): the run walks it and the
    -- 2xSPD re-measure below measures it.
    local route, route_inches, trace = nil, nil, nil
    if unit_for_path and unit_for_path.position and dest then
        local landing = Movement.validate_charge_destination(uid, target_id, dest)
        if landing.valid and type(landing.path) == "table" then
            route, route_inches = landing.path, landing.path_inches
        end
        -- S248: the traced line of sight an adjusted charge keeps its base on
        if landing.valid then
            trace = landing.trace
        end
        if not landing.valid then
            return {
                valid = false,
                reason = tostring(landing.reason or "illegal landing point"),
                no_loe = landing.no_loe,
                -- S237: the landing clause's blocker (a unit / husk id, or a
                -- terrain name) and whether it was the swept lane's, for the
                -- charge aid's outline and the readable chat line.
                blocker = landing.blocker,
                path_blocked = landing.path_blocked,
                terrain_blocker = landing.terrain_blocker,
            }
        end
    end

    -- S61 review (lenses A + B): the pull and the nudge both move the landing
    -- AFTER _action_charge_drag measured reach and 2xSPD on the RAW drop, so
    -- re-measure both on the FINAL point before anything is committed or
    -- spent. A big charger pulled to edge - r beside a small target on the
    -- same edge ends out of melee reach (the attack would then fail with 2 AP
    -- gone); a charger whose origin overhangs the edge (a forced move left it
    -- there -- CA-17) is pulled AWAY from its origin and can exceed 2xSPD.
    -- After the landing predicate so a landing that is wrong for a rules
    -- reason (through the target, in a rock) keeps that reason.
    local unit_for_reach = State.units[uid]
    local target_for_reach = target_id and State.units[target_id]
    if
        dest
        and unit_for_reach
        and unit_for_reach.position
        and target_for_reach
        and target_for_reach.position
        and Movement.base_radius_of
        and Movement.distance
        and Movement.to_inches
    then
        local rim = Movement.to_inches(Movement.distance(dest, target_for_reach.position))
            - Movement.base_radius_of(unit_for_reach)
            - Movement.base_radius_of(target_for_reach)
        local spd = (Combat and Combat.effective_stat and Combat.effective_stat(uid, "spd"))
            or (unit_for_reach.stats and unit_for_reach.stats.spd)
        local max_inches = (type(spd) == "number" and spd or 0) * (Config.CHARGE_SPEED_MULTIPLIER or 2)
        local run = route_inches or Movement.to_inches(Movement.distance(unit_for_reach.position, dest))
        -- S128: the charger's own melee reach (Combat.melee_reach: 1" or its
        -- Reach), RB p22 step 4 "to become in reach of performing a melee attack".
        local reach = (Combat and Combat.melee_reach and Combat.melee_reach(uid)) or Config.MELEE_RANGE
        local why = nil
        if rim > reach + 0.001 then
            why = string.format(
                'the landing is out of melee reach of %s (%.2f" > %d")',
                tostring(target_for_reach.card_name or target_id),
                rim,
                reach
            )
        elseif run > max_inches + 0.001 then
            why = string.format('the landing exceeds 2xSPD (%.2f" > %.2f")', run, max_inches)
        end
        if why then
            return { valid = false, reason = why }
        end
    end

    return {
        valid = true,
        dest = dest,
        pull_announce = pull_announce,
        nudge_standee = nudge_announce,
        path = route,
        path_inches = route_inches,
        trace = trace,
    }
end

---Commit a landing's edge pull / overlap nudge: the standee goes to the final
---point and the line says why (Phases._charge_landing's accepted result).
---@param uid string
---@param land table
function Phases._charge_announce_landing(uid, land)
    local dest = land.dest
    if land.pull_announce or land.nudge_standee then
        local unit_for_pull = State.units[uid]
        local standee = land.nudge_standee
            or (unit_for_pull and unit_for_pull.guid and getObjectFromGUID and getObjectFromGUID(unit_for_pull.guid))
        Phases._snap_standee_to(standee, { dest[1], dest[2], dest[3] })
    end
    if land.pull_announce and printToAll then
        printToAll("Charge pulled onto the battlefield", { r = 0.7, g = 0.9, b = 1 })
    end
    if land.nudge_standee and printToAll then
        printToAll("Charge nudged to avoid base overlap", { r = 0.7, g = 0.9, b = 1 })
    end
end

---Shared charge resolver: validate, spend AP, move to the drop point
---`dest`, then run the free melee attack against `target_id`.
---@param uid string
---@param target_id string
---S201: `opts.skill_name` names a charge skill (Rushdown): the same charge,
---announced and logged as that skill, and an attack that scores a hit banks the
---skill's one extra melee attack (APSkills.charge_skill_hit), offered through
---Cleave's drain once the whole charge attack has resolved.
---@param dest table Destination position {x,y,z} — the drag-drop point.
---@param opts table|nil { skill_name = string }
function Phases._action_charge_execute(uid, target_id, dest, opts)
    local charge_skill = opts and opts.skill_name or nil
    -- S292 (ring C4): Dreadheart's Presence, re-checked at the door every
    -- charge path ends in (the pick's callback, a charge skill's drag), before
    -- anything is spent or moved.
    local banned = Phases.action_gate_refusal(uid, "charge")
    if banned and State.current_activation and State.current_activation.cannot_attack then
        if printToAll then
            printToAll(banned, { r = 1, g = 0.4, b = 0.4 })
        end
        local unit = State.units[uid]
        if unit and unit.guid and unit.position and getObjectFromGUID then
            Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
        end
        -- S292 fix round (ring E4): out of charge mode (and a charge skill
        -- disarmed), as Phases._action_execute's refusal does, so the menu
        -- comes back in its plain mode.
        Phases._charge_skill_armed = nil
        Phases._action_mode = nil
        Phases._prompt_action()
        return
    end
    local land = Phases._charge_landing(uid, target_id, dest)
    if not land.valid then
        if printToAll then
            -- S237: a blocking unit is named by its card name, not its id
            -- (Movement.readable_charge_reason; `land.reason` itself unchanged).
            local text = land.reason
            if Movement.readable_charge_reason then
                text = Movement.readable_charge_reason(land.reason)
            end
            printToAll("Invalid charge: " .. tostring(text), { r = 1, g = 0.4, b = 0.4 })
        end
        local unit = State.units[uid]
        if unit and unit.guid and unit.position and getObjectFromGUID then
            Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
        end
        Phases._prompt_action()
        return
    end
    dest = land.dest
    Phases._charge_announce_landing(uid, land)

    local ok, reason = Actions.spend_ap(Config.AP_COST_SHIFT)
    if not ok then
        if printToAll then
            printToAll("Charge failed: " .. (reason or "no AP"), { r = 1, g = 0.4, b = 0.4 })
        end
        -- S50: snap the dragged standee back like every sibling rejection arm
        -- (including over a nudge snap above) -- the logical position never moved.
        local unit = State.units[uid]
        if unit and unit.position and unit.guid then
            Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
        end
        Phases._prompt_action()
        return
    end

    if State.current_activation then
        State.current_activation.is_charging = true
        -- Frenzied compulsion: a successful charge discharges the "must
        -- charge" obligation for this activation regardless of outcome (a
        -- charge may defeat its target, leaving the charger un-engaged — an
        -- engagement test would then wrongly re-compel a second charge). The
        -- explicit flag captures "obligation satisfied"; not reset when
        -- is_charging clears. It is also what makes a prior move's undo
        -- snapshot dirty (outside the footprint), so a charge is never
        -- undoable (R-S50-1).
        State.current_activation.charged_this_activation = true
        -- Single Minded: committing a charge locks the unit into attack-kind
        -- (user decision — charge counts as an attack action). A charge does
        -- NOT consume the SM free attack (it has its own bundled attack), so a
        -- post-charge free attack remains available.
        if Phases.single_minded_restricts(State.current_activation) then
            State.current_activation.sm_choice = "attack"
        end
    end
    -- S237: the charge is committed (is_charging): the charge aid's rings go,
    -- and (round 2) its Charge buttons with them; the next menu repaints.
    if Phases._action_mode == "charge" and Bridge and Bridge.clear_unit_buttons then
        pcall(Bridge.clear_unit_buttons)
    end
    if Bridge and Bridge._render_overlays then
        pcall(Bridge._render_overlays)
    end

    -- S201: the charge skill is used now (its AP is the charge's, spent
    -- above): the arm is spent, and the line and the game log name it.
    if charge_skill then
        Phases._charge_skill_armed = nil
        local charger = State.units[uid]
        local target = State.units[target_id]
        if printToAll then
            printToAll(
                tostring(charger and charger.card_name or uid)
                    .. " uses "
                    .. charge_skill
                    .. ": a charge on "
                    .. tostring(target and target.card_name or target_id),
                { r = 0.7, g = 0.9, b = 1 }
            )
        end
        Events.fire("on_skill_used", {
            unit_id = uid,
            skill_name = charge_skill,
            level = EffectRegistry and EffectRegistry.has_skill(uid, charge_skill) or 1,
            targets = { target_id },
        })
    end

    -- S237 round 3 (R1): a click-to-charge's green lane runs on the glide's
    -- clock -- drawn when the standee starts to move, after any free hits.
    local clicked = opts and opts.click_target
    local function lane_clear()
        if clicked and Bridge and Bridge.charge_flash_clear then
            pcall(Bridge.charge_flash_clear)
        end
    end
    -- S289 (December 2026 FAQ p25): the charge is declared; For Hate's Sake may
    -- answer it (Phases.charge_declared_window), and a charge it makes
    -- impossible ends here without being performed: the 2 AP stay spent and
    -- `charged_this_activation` stays (as a charge a free hit interrupts,
    -- ruling R-S52-1); the menu returns.
    local declared_owner = State.units[uid] and State.units[uid].owner
    Phases.charge_declared_window(uid, target_id, land, function(outcome, arg)
        if outcome == "dead" then
            lane_clear()
            Phases._handoff_if_activation_ended(declared_owner or State.active_player, { queue = true })
            return
        end
        if outcome == "impossible" then
            lane_clear()
            if State.current_activation then
                State.current_activation.is_charging = false
            end
            Phases._action_mode = nil
            local unit = State.units[uid]
            if unit and unit.guid and unit.position and getObjectFromGUID then
                Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
            end
            if UI_Engine and UI_Engine.update then
                UI_Engine.update()
            end
            Phases._prompt_action({ queue = true })
            return
        end
        land = arg
        dest = land.dest
        Phases._charge_run(uid, target_id, dest, {
            path = land.path,
            trace = land.trace,
            before_move = clicked and function(landing, route)
                if Bridge and Bridge.charge_flash then
                    pcall(Bridge.charge_flash, uid, landing, "ok", nil, nil, route)
                end
            end or nil,
            -- The charger died to a free hit: the activation is already gone, hand
            -- the seat over once with the owner captured before the chain.
            dead = function(charging_owner)
                lane_clear()
                Actions.end_activation()
                if charging_owner then
                    Phases._action_after_activation(charging_owner, { queue = true })
                end
            end,
            -- Ruling R-S52-1: a pushed charger's charge is interrupted; the menu returns.
            interrupted = function()
                lane_clear()
                if State.current_activation then
                    State.current_activation.is_charging = false
                end
                Phases._action_mode = nil
                if UI_Engine and UI_Engine.update then
                    UI_Engine.update()
                end
                Phases._prompt_action({ queue = true })
            end,
            -- The charger can die en route: an on_move_resolved handler (Hazardous
            -- terrain) defeats it and process_defeat clears the activation, so this
            -- early-out must hand off, not re-prompt.
            aborted = function()
                if State.current_activation then
                    State.current_activation.is_charging = false
                end
                local charger = State.units[uid]
                Phases._resume_after_move(charger and charger.owner or State.active_player)
            end,
            attack = function(on_result)
                -- Charge includes a free melee attack: we already spent 2 AP, so
                -- temporarily grant AP back to let perform_attack succeed. The grant is
                -- reclaimed implicitly by perform_attack's own spend — but ONLY when the
                -- attack actually resolves. Every non-resolving path (failed melee
                -- validation, the Reload gate, the cannot_attack early-out) refunds the
                -- spend and leaves the grant behind as a phantom 1 AP, i.e. a whole
                -- extra action after a charge that already cost the full 2 AP budget.
                -- Reachable since the attack became deferrable: an Overwatch reaction
                -- carrying Knockback can push the charger out of melee reach between the
                -- move and the swing. Snapshot and restore instead of trusting the
                -- implicit reclaim. (opts.free is NOT an option here — it would consume
                -- the Single Minded free attack, which a charge must never do.)
                local granted_act = State.current_activation
                local ap_before_grant = granted_act and granted_act.ap
                if granted_act then
                    granted_act.ap = granted_act.ap + Config.AP_COST_ATTACK
                end
                Actions.perform_attack(uid, target_id, "melee", function(result)
                    if not result.valid and ap_before_grant and State.current_activation == granted_act then
                        granted_act.ap = ap_before_grant
                    end
                    on_result(result)
                end)
            end,
            after_attack = function(result)
                if State.current_activation then
                    State.current_activation.is_charging = false
                end
                if not result.valid and printToAll then
                    printToAll("Charge attack failed: " .. (result.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
                elseif result.cancelled and printToAll then
                    -- S54: the cancelled arm said nothing (see _action_attack).
                    printToAll("Charge attack ended: " .. (result.reason or "unknown"), REFUSAL_AMBER)
                end
                if UI_Engine and UI_Engine.update then
                    UI_Engine.update()
                end
                -- Drain Cleave first: a charge IS a melee attack, so a charge kill
                -- can grant the immediate free attack (Rogarth carries Cleave).
                --
                -- 🔴 S43 / CA-50 fix round 5. A charge IS a melee attack, so this is
                -- a byte-for-byte twin of `_action_attack`'s tail and the FOURTH
                -- DOOR reaches it identically: a kill here fires `on_unit_defeated`,
                -- Liastrum Transmuter / Chaotic Impulse offer the charger's seat a
                -- free cast, Barter and Call to Arms equip with `reason = "play"`,
                -- and Hammerhaft's prompt is promoted inline. THE SLOT at both arms:
                -- the launching `action_choose_action` was resolved before
                -- `_action_execute` ran, every reaction window and the defeat drain
                -- have chained back (otherwise `perform_attack`'s on_complete would
                -- not have fired) and `_drain_cleave_attacks` resolves its own
                -- prompts before its continuation -- so the only thing that can be
                -- live is an entry promoted inline by an effect owing no chain-back.
                --
                -- S201: Rushdown's "if it scores a hit, it may perform a melee
                -- attack after the charge resolves" -- banked HERE, after the whole
                -- charge attack (damage, defeats, retaliation, the on_attack_resolved
                -- drain and any Cleave it raised) has resolved, and only while the
                -- charger is still the live activation's unit. Banked on the
                -- activation (serialized), so a reload at the offer raises it again
                -- (Flow.reenter_from_state, class A). The drain offers any enemy in
                -- melee reach, or says none is and drops it.
                -- The flag is the one boolean Cleave uses too: were an unlabelled
                -- Cleave flag still set here (the Cleave template's plain-fire
                -- branch, templates.lua, unreachable for a charge attack), this
                -- bank would relabel it and one attack would be offered, not two.
                -- Every reachable Cleave is drained inside the attack above.
                local live = State.current_activation
                if
                    charge_skill
                    and live
                    and live.unit_id == uid
                    and State.units[uid]
                    and APSkills
                    and APSkills.charge_skill_hit
                    and APSkills.charge_skill_hit(result)
                then
                    live.free_melee_attack = true
                    live.free_melee_source = charge_skill
                end
                if State.current_activation then
                    Phases._drain_cleave_attacks(uid, Phases._menu_after_attack)
                else
                    local unit = State.units[uid]
                    local owner = unit and unit.owner or State.active_player
                    Phases._action_after_activation(owner, { queue = true })
                end
            end,
        })
    end)
end

---S289 (December 2026 FAQ p25, FOR HATE'S SAKE: "If an enemy declares a charge
---and For Hate's Sake makes that charge impossible to perform, does the enemy's
---charge end without being performed? A: Yes."): the reaction point at a
---charge's declaration. Once a charge is declared (its cost paid, before its
---free hits and its move), the charger's opponent is offered the
---`charge_declared` step (SpellsSwift.STEP_SWIFTS: For Hate's Sake only, while
---its Quicken holds; a bot seat or a seat with nothing castable is skipped, as
---at every step). When something was cast the charge is checked again
---(Phases._charge_landing on the declared landing point): `k("dead")` when the
---charger is gone, `k("impossible", reason)` when the charge can no longer be
---performed -- it ends without being performed, with a line -- else
---`k("go", land)` with the landing to run (the declared one when nothing was
---cast). `k` runs exactly once.
---@param uid string the charger
---@param target_id string
---@param land table the declared landing (Phases._charge_landing's valid result)
---@param k fun(outcome: string, arg: any)
function Phases.charge_declared_window(uid, target_id, land, k)
    local charger = State.units[uid]
    local steps = SpellsSwift and SpellsSwift.STEP_SWIFTS
    if not (charger and steps and steps.charge_declared and SpellsSwift.offer_step_swifts) then
        k("go", land)
        return
    end
    local seat = (charger.owner == "player1") and "player2" or "player1"
    local before = SpellsSwift.quiet_point_fingerprint and SpellsSwift.quiet_point_fingerprint() or nil
    SpellsSwift.offer_step_swifts({
        step = "charge_declared",
        seats = { seat },
        names = steps.charge_declared,
        unit_id = uid,
        context = { charger_id = uid, target_id = target_id },
    }, function()
        if not State.units[uid] then
            k("dead")
            return
        end
        local after = SpellsSwift.quiet_point_fingerprint and SpellsSwift.quiet_point_fingerprint() or nil
        if before ~= nil and after == before then
            k("go", land)
            return
        end
        local why = nil
        local again = nil
        if not State.units[target_id] then
            why = "its target is gone"
        else
            again = Phases._charge_landing(uid, target_id, land.dest)
            if not again.valid then
                why = again.reason or "it is no longer legal"
                if Movement.readable_charge_reason then
                    why = Movement.readable_charge_reason(why)
                end
            end
        end
        if why then
            if printToAll then
                local name = tostring(State.units[uid].card_name or uid)
                printToAll(name .. "'s charge ends without being performed (" .. tostring(why) .. ").", REFUSAL_AMBER)
            end
            k("impossible", why)
            return
        end
        k("go", again)
    end)
end

---S77's reactive yield, named (S151: the granted charge and the granted shift
---use it too): yield `cont` behind a reaction prompt that may be live, OWNING
---its hand-off, and -- when another emitter's continuation is already stashed
---in the one slot (Phases._move_continuation) -- putting that outer stash back
---when `cont` is popped, so a nested move never overwrites it. See the long
---comment in Phases._charge_run. Same return as Phases._yield_after_move.
---@param cont function
---@return boolean yielded
function Phases._yield_nested(cont)
    local outer = Phases._move_continuation
    local outer_owns = Phases._move_continuation_owns_handoff
    if outer == nil then
        return Phases._yield_after_move(cont, { owns_handoff = true })
    end
    return Phases._yield_after_move(function()
        Phases._move_continuation = outer
        Phases._move_continuation_owns_handoff = outer_owns
        cont()
    end, { owns_handoff = true })
end

---S160 fix round (review MAJOR-1): the yield of a move emitter that is NOT a
---reaction -- a granted move (Actions.execute_granted_move, the move arm of
---Actions.execute_granted_ap_action), Overrun, Trample Through -- but can now
---run INSIDE another emitter's reaction chain: a grant driven at once out of
---turn (effects/spells.lua _drive_grant_now: Liastrum Stride / Adrenaline Rush
---played through Chaotic Impulse in the enemy's activation) or Hit and Run's
---move (Templates.offer_hit_and_run, S132), each reached from a kill inside a
---mover's Overwatch chain. With the slot EMPTY this is exactly
---`Phases._yield_after_move(cont)` (no hand-off mark: the stash is the
---activation's own work, the standing behaviour). With the slot FULL -- the
---mover's continuation -- a plain yield overwrote it and the mover's flow
---(its Hazardous tick, a charge's bundled attack) was lost; here the outer
---stash is put back when `cont` is popped (Phases._yield_nested's wrapper),
---and the nested stash owns its hand-off, as every other nested stash does: it
---is a step of the outer chain, whose own end reaches the hand-off.
---@param cont function
---@return boolean yielded
function Phases._yield_keep_outer(cont)
    if Phases._move_continuation == nil then
        return Phases._yield_after_move(cont)
    end
    return Phases._yield_nested(cont)
end

---The charge from its free hits to its bundled attack (§6.4 steps 3-5),
---shared by the drag charge (whose cost is already paid) and the reactive
---charge (S77, ruling RC-a: no AP, no activation). Everything that differs
---between the two is a hook:
---  * `h.dead(charging_owner)` -- a free hit killed the charger;
---  * `h.interrupted()` -- a free hit pushed it (ruling R-S52-1), after the
---    line, the engagement refresh and the standee snap;
---  * `h.aborted()` -- the charger or the target is gone after the move;
---  * `h.attack(on_result)` -- run the bundled melee attack, then `on_result`;
---  * `h.after_attack(result)` -- the terminal;
---  * `h.reactive` -- the activation's `_action_mode` is not this charge's to reset;
---  * `h.before_move(dest, path)` -- optional, just before the standee moves (S237
---    round 3: a click-to-charge's green lane starts on the glide's clock);
---  * `h.path` -- S246: the dodge route the landing was accepted on
---    (Phases._charge_landing's `path`), nil for the straight line.
---@param uid string
---@param target_id string
---@param dest table|nil the final landing point
---@param h table the hooks
function Phases._charge_run(uid, target_id, dest, h)
    -- S77: a REACTIVE charge can run NESTED inside another emitter's yield --
    -- a Sentinel answering an Overwatch shot fired at a mover whose own
    -- continuation is stashed in Phases._move_continuation (the one slot).
    -- If this charge's move then raises its own resumes_flow prompt, a plain
    -- _yield_after_move would OVERWRITE that outer stash and the mover's flow
    -- would never resume. So the reactive arm yields through a wrapper that
    -- puts the outer stash back when its own continuation is popped. The drag
    -- charge never nests (it is the activation's own action) and keeps the
    -- plain call.
    --
    -- S77 F1 (rules-lens MINOR): the reactive stash also OWNS ITS HAND-OFF
    -- (`owns_handoff`, the Rush of Salvation shape -- _yield_after_move). The
    -- reactive charge is not the activation's work: it is a reaction inside
    -- someone else's drain (the attack whose outcome a Sentinel answered), and
    -- its `finish` is that drain's only way on. If the activation ends inside
    -- the charge's reaction chain (a Death Throes splash off an Overwatch shot
    -- at the charger), _resume_after_move must RUN the stash -- the charge
    -- aborts cleanly through h.aborted / its attack's cancel -- rather than
    -- hand off and drop it, which leaked the charging mark and stranded the
    -- outer drain. The outer chain then reaches the hand-off itself.
    local function yield(cont)
        if not h.reactive then
            return Phases._yield_after_move(cont)
        end
        return Phases._yield_nested(cont)
    end
    -- S52 CA-13 / CA-24: §6.6 lists the Charge action as a retaliation trigger
    -- in its own right (alongside Move, Ranged attack and provoking abilities),
    -- and §6.4 step 3 says engaged enemies retaliate before the charge's
    -- movement. Before S52 nothing here asked, and
    -- `_retaliation_actions.charge` had no caller: a unit engaged with E could
    -- charge F with no free hit from E. Mirrors `_action_move`'s setup
    -- (refresh, ask) and chain (see its twin below).
    -- Nimble exempts a charge as it exempts a Move (S139, owner 2026-11-16:
    -- "charge first part is still movement"; overrides R-S52-3). The
    -- exemption lives in Engagement.get_retaliators.
    -- Boots of Celerity / NoRetaliation exempt everything.
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local retaliators = {}
    if Engagement and Engagement.check_retaliation then
        local ret = Engagement.check_retaliation(uid, "charge")
        -- Belt and braces: the charge TARGET is never a retaliator. §6.4
        -- step 2 forbids charging a target already engaged with the charger,
        -- and validate_charge (run after the refresh at the top of this
        -- function) refuses one, so no reachable route puts the target in
        -- this list. Kept in case a future caller skips that refresh.
        for _, rid in ipairs(ret.retaliators or {}) do
            if rid ~= target_id then
                table.insert(retaliators, rid)
            end
        end
    end

    -- Captured BEFORE the chain: a free hit that kills the charger runs
    -- process_defeat, which clears State.current_activation before the
    -- callback returns (the S43 fourth-door shape; `_action_move`'s
    -- `moving_owner` for the full story).
    local charging_owner = (State.units[uid] and State.units[uid].owner) or State.active_player

    -- Snapshot the charger's logical position: a free-hit handler can
    -- force-move it (Knockback's pre-damage push), and ruling R-S52-1 says a
    -- pushed charger's charge is interrupted (`_action_move`'s twin snapshot).
    local origin = State.units[uid] and State.units[uid].position
    local origin_x = origin and (origin.x or origin[1]) or 0
    local origin_z = origin and (origin.z or origin[3]) or 0

    -- Everything the charge did after the AP spend before S52, carried
    -- VERBATIM below the two new arms: the move, the drain, the bundled attack.
    local function after_retaliation()
        if not State.units[uid] then
            -- Charger killed by a free hit.
            --
            -- ⚠️ NO CONSTRUCTED ROUTE TO *THIS* COPY -- defense in depth, as
            -- in `_action_move`'s `after_retaliation`: `resolve_ret`'s own
            -- callback below checks `State.units[uid]` after every free hit
            -- and returns through the twin there, so this function is reached
            -- with the charger alive by construction (and the
            -- `#retaliators == 0` caller never ran a free hit at all). If you
            -- do construct a route, record it here.
            h.dead(charging_owner)
            return
        end

        -- Ruling R-S52-1 (session owner, S52): the charger survived but a
        -- free-hit handler pushed it (Knockback pre-damage). The charge is
        -- INTERRUPTED: the rules only promise the action MAY continue if the
        -- unit survived, and the traced LoS trajectory it was declared along
        -- no longer starts where the unit stands. The 2 AP stay spent (no
        -- refund), `is_charging` clears, `charged_this_activation` stays true
        -- (a Frenzied obligation was discharged by declaring the charge), the
        -- standee snaps to the push spot, and the action menu returns. Neither
        -- the move nor the bundled attack runs.
        local current = State.units[uid].position
        local cx = current and (current.x or current[1]) or 0
        local cz = current and (current.z or current[3]) or 0
        if math.abs(cx - origin_x) > 0.001 or math.abs(cz - origin_z) > 0.001 then
            local pushed = State.units[uid]
            if printToAll then
                printToAll(
                    "Charge interrupted: " .. tostring(pushed.card_name or uid) .. " was pushed by the free hit",
                    REFUSAL_AMBER
                )
            end
            -- Pure recompute from positions: the push moved the charger.
            if Engagement and Engagement.update then
                Engagement.update()
            end
            if pushed.guid and getObjectFromGUID then
                Phases._snap_standee_to(getObjectFromGUID(pushed.guid), pushed.position)
            end
            h.interrupted()
            return
        end

        -- S24 Stage 5: the charge's on_move_resolved offers the same opt-in
        -- `continuations` queue as _action_move's (see that tail for the rationale).
        -- `move_payload` stays nil when the charge resolved without a move, in which
        -- case the drain below runs an empty list and the tail fires immediately.
        local move_payload
        if dest then
            -- S63 (CA-22): the charger's point BEFORE the run, so the Hazardous
            -- handler can judge the swept chord (the free-hit arm above already
            -- returned if a push moved the charger).
            local run_origin = _origin_copy(State.units[uid].position)
            -- S246: the dodge route the landing was accepted on (h.path, from
            -- Phases._charge_landing), nil = the straight line. The standee
            -- walks it and on_move_resolved carries it as the witness path, so
            -- the Hazardous handler judges the legs the base swept (as for a
            -- routed Move, Phases._action_move).
            local route = (type(h.path) == "table" and #h.path >= 2) and h.path or nil
            -- S237 round 3: the move starts now (a click-to-charge draws its lane).
            if h.before_move then
                h.before_move(dest, route)
            end
            -- S248 (owner, 2026-12-15): an adjusted charge (round an obstacle, or
            -- landing off the straight-in spot) shows the traced line of sight
            -- its base stays on while the standee glides, for every seat and
            -- every way to charge; it goes when the glide ends.
            if h.trace and Bridge and Bridge.charge_flash then
                pcall(Bridge.charge_flash, uid, dest, "ok", nil, nil, route, h.trace)
            end
            if Bridge and Bridge.move_unit then
                Bridge.move_unit(uid, dest, route)
            else
                State.units[uid].position = dest
            end
            move_payload = {
                unit_id = uid,
                origin = run_origin,
                destination = dest,
                charge = true,
                traversal = "base",
                path = route,
                continuations = {},
            }
            Events.fire("on_move_resolved", move_payload)
            -- Hoisted OUT of the deferred tail and back to immediately after the
            -- fire, where it ran before S24 Stage 5. Engagement.update() is a pure
            -- recompute of adjacency from positions and the move has already
            -- happened, so it is correct here -- and deferring it left
            -- Engagement.is_engaged STALE for the entire duration of an Overwatch
            -- prompt, which the HUD reads (bridge.lua:2137, :3101, phases.lua).
            -- The tail was supposed to move VERBATIM; this restores that.
            if Engagement and Engagement.update then
                Engagement.update()
            end
        end

        local function do_charge_attack()
            if not State.units[uid] or not State.units[target_id] then
                h.aborted()
                return
            end
            h.attack(function(result)
                h.after_attack(result)
            end)
        end

        -- The charge tail, carried verbatim: the engagement refresh the move owed,
        -- then the existing opt-in yield around the bundled attack, then the mode
        -- reset. One-shot guarded because the drain below is advance-on-failure and
        -- can reach this from inside its pcall (see _action_move's tail).
        local tail_ran = false
        local function tail()
            if tail_ran then
                return
            end
            tail_ran = true
            -- Same opt-in contract as Phases._resume_after_move: a charge IS a move, so
            -- the fire above can raise an Overwatch prompt on a non-active holder. The
            -- charge attack raises its own `die_roll` decision, and State.pending_decision
            -- is a single slot — resolving inline would overwrite the reaction prompt
            -- before the holder can click it. Stash the attack instead; the raiser's
            -- callback re-enters _resume_after_move, which pops it.
            --
            -- R-S50-1: no clear_undo at this yield (nor at the outer one below), by
            -- design -- a charge is never undoable anyway: it writes
            -- current_activation.charged_this_activation, outside the move
            -- footprint, so Phases._prompt_action drops any surviving snapshot.
            if not yield(do_charge_attack) then
                do_charge_attack()
            end
            if not h.reactive then
                Phases._action_mode = nil
            end
        end
        -- Also one-shot: this closure is handed to Phases._move_continuation,
        -- and re-running it would re-run every queued continuation (DOUBLE
        -- DAMAGE), which the terminal guard inside drain_continuations cannot
        -- catch -- that one protects `on_done` only, not the list. Measured by
        -- the S24 Stage 5 adversarial pass: a mover on a Hazardous 3 piece goes
        -- 10 -> 7 -> 4 when the stash is invoked twice. `tail_ran` does NOT
        -- cover this: it dedupes the terminal, not the queued continuations.
        local drained = false
        local function drain_then_tail()
            if drained then
                return
            end
            drained = true
            Events.drain_continuations(move_payload and move_payload.continuations, tail, "on_move_resolved")
        end

        -- NESTED yield. Two claimants on the single decision slot have to be
        -- sequenced: an inline Overwatch prompt raised during the fire, and the
        -- deferred Hazardous tick sitting in the queue. The outer yield lets the
        -- Overwatch chain finish first (it pops `drain_then_tail` through
        -- _resume_after_move); the drain then runs, and may itself hold the tail
        -- open on a Persist prompt; only when that completes does do_charge_attack
        -- get its own turn to yield.
        if not yield(drain_then_tail) then
            drain_then_tail()
        end
    end

    if #retaliators > 0 and Combat and Combat.resolve_retaliation then
        local function resolve_ret(index)
            if index > #retaliators then
                after_retaliation()
                return
            end
            -- Engagement-leaving free hit (game_rules §6.3 / §6.4).
            Combat.resolve_retaliation(retaliators[index], uid, function()
                if not State.units[uid] then
                    -- The charger died to this free hit: exactly
                    -- `_action_move`'s `resolve_ret` arm (its twin) -- the
                    -- activation is already gone, hand the seat over once with
                    -- the owner captured before the chain. No move, no attack.
                    h.dead(charging_owner)
                    return
                end
                resolve_ret(index + 1)
            end, "free_hit")
        end
        resolve_ret(1)
    else
        after_retaliation()
    end
end

-- =========================================================
-- S77: the REACTIVE charge (Sentinel, Unleash) -- ruling RC-a
-- =========================================================

---Units performing a reactive charge right now (uid -> true), read by
---Phases.is_charging. Module state: a reload mid-charge is Flow class B (the
---closure is lost), and the record is not serialized.
Phases._reactive_chargers = {}

---Is `unit_id` performing a charge right now? The active unit's drag charge
---(`current_activation.is_charging`) or a reactive charge in flight. The one
---predicate Brutal Charge reads ("while performing a charge").
---@param unit_id string
---@return boolean
function Phases.is_charging(unit_id)
    local act = State.current_activation
    if act and act.is_charging and act.unit_id == unit_id then
        return true
    end
    return Phases._reactive_chargers[unit_id] == true
end

---The enemies `uid` could charge right now, reactively: `Movement.validate_charge`
---passes AND a landing the charge door accepts exists, straight in or round the
---side (`Movement.charge_door_landing_any`, S255: the set an ordinary charge reads).
---Sorted by unit id -- deterministic for the prompt and a bot.
---@param uid string
---@return table[] { target_id, dest }
function Phases.reactive_charge_targets(uid)
    local out = {}
    local unit = State.units[uid]
    if not unit or not unit.position then
        return out
    end
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local ids = {}
    for eid, enemy in pairs(State.units) do
        if eid ~= uid and enemy.owner and enemy.owner ~= unit.owner and enemy.position then
            ids[#ids + 1] = eid
        end
    end
    table.sort(ids)
    for _, eid in ipairs(ids) do
        local dest = Movement.charge_door_landing_any(uid, eid)
        if dest then
            out[#out + 1] = { target_id = eid, dest = dest }
        end
    end
    return out
end

---Can `uid` reactively charge `target_id` right now? (Sentinel's "if able",
---ruling RC-c.)
---@param uid string
---@param target_id string
---@return boolean
function Phases.reactive_charge_able(uid, target_id)
    if not State.units[uid] or not State.units[target_id] then
        return false
    end
    if Engagement and Engagement.update then
        Engagement.update()
    end
    return Movement.charge_door_landing_any(uid, target_id) ~= nil
end

---May `uid` pay a reactive charge's exhaust cost? (ruling RC-d): on the
---table, not exhausted, not the active unit.
---@param uid string
---@return boolean
function Phases.reactive_charge_ready(uid)
    local u = State.units[uid]
    if not u or u.exhausted then
        return false
    end
    local act = State.current_activation
    return not (act and act.unit_id == uid)
end

---THE REACTIVE CHARGE (S77, ruling RC-a): a NON-active unit charges
---`target_id` -- no AP, no activation for the charger, and the caller has
---already paid the exhaust. It shares the drag charge's MOVEMENT half: the
---per-target gate and the landing checks (Phases._charge_landing), the engaged
---enemies' free hits, the move and its on_move_resolved drain (Overwatch,
---Hazardous), then the bundled melee attack (Phases._charge_run). The
---destination is engine-computed (ruling RC-b: Movement.charge_landing_point --
---base contact on the charge line, else the melee-reach stop).
---The ATTACK is a FREE attack (S77 F1, ruling RC-e), like a Counterattack or an
---Overwatch shot -- NOT the drag charge's action attack: it opens no
---attack_declared / hit_scored / action_resolved swift window (Shifting Winds
---and Rush of Salvation answer action attacks only; s77_f1_spec E1). It is
---`Actions._resolve_free_attack` with `provokes = true`: Penance is offered,
---on_attack_outcome / on_attack_resolved fire ORDERED, and a Counterattack /
---Riposte retaliates -- the provoking free attack, where a Cleave-style free
---attack provokes nothing. Brutal Charge reads it as "performing a charge"
---(Phases.is_charging); a retaliation the charger makes meanwhile is not
---(ruling BC-a, effects/registry.lua). A kill by a Cleave bearer
---drains the retaliation-Cleave prompt (a non-active unit's). If the charge is no
---longer valid when this runs (ruling RC-c), ONE line is printed and nothing
---else happens -- the exhaust stands.
---`on_done(result)` runs EXACTLY once: `{valid=false, reason}` for a refusal,
---`{valid=true, cancelled=true, reason}` for a charger killed / pushed / a
---party gone, otherwise the attack's result.
---@param uid string the charger
---@param target_id string
---@param on_done fun(result: table)|nil
---@param opts table|nil { label = "Sentinel" | "Unleash" } -- the line's prefix
function Phases.reactive_charge(uid, target_id, on_done, opts)
    opts = opts or {}
    local label = opts.label or "Charge"
    local finished = false
    local function finish(result)
        if finished then
            return
        end
        finished = true
        Phases._reactive_chargers[uid] = nil
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        if on_done then
            on_done(result)
        end
    end
    local function name_of(id)
        local u = id and State.units[id]
        return tostring((u and u.card_name) or id)
    end
    ---@param why string the refusal reason (the result carries it unchanged)
    ---@param shown string|nil S193 (item 4.2): the text printed instead, when it differs
    local function refuse(why, shown)
        if printToAll then
            printToAll(
                label
                    .. ": "
                    .. name_of(uid)
                    .. " cannot charge "
                    .. name_of(target_id)
                    .. " -- "
                    .. tostring(shown or why)
                    .. "; the exhaust stands.",
                REFUSAL_AMBER
            )
        end
        finish({ valid = false, reason = why })
    end

    if not State.units[uid] then
        finish({ valid = false, reason = "charger no longer exists" })
        return
    end
    if not target_id or not State.units[target_id] then
        refuse("its target is gone")
        return
    end
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local check = Movement.validate_charge(uid, target_id)
    if not check.valid then
        refuse(check.reason or "invalid charge", Movement.charge_refusal_text and Movement.charge_refusal_text(check))
        return
    end
    -- S255: straight in, else round the side, as an ordinary charge.
    local dest, _, why = Movement.charge_door_landing_any(uid, target_id)
    -- S237: the printed line names a blocking unit by its card name; the
    -- result's `reason` stays the raw text.
    local readable = Movement.readable_charge_reason or function(t)
        return t
    end
    if not dest then
        refuse(why or "no legal landing point", readable(why))
        return
    end
    local land = Phases._charge_landing(uid, target_id, dest)
    if not land.valid then
        refuse(land.reason, readable(land.reason))
        return
    end
    Phases._charge_announce_landing(uid, land)
    if printToAll then
        printToAll(
            label .. ": " .. name_of(uid) .. " charges " .. name_of(target_id) .. ".",
            { r = 0.8, g = 0.85, b = 1 }
        )
    end
    Phases._reactive_chargers[uid] = true

    Phases._charge_run(uid, target_id, land.dest, {
        reactive = true,
        path = land.path,
        trace = land.trace,
        dead = function()
            finish({ valid = true, cancelled = true, reason = "charger defeated by a free hit" })
        end,
        interrupted = function()
            finish({ valid = true, cancelled = true, reason = "charge interrupted" })
        end,
        aborted = function()
            finish({ valid = true, cancelled = true, reason = "charger or target no longer exists" })
        end,
        attack = function(on_result)
            Actions._resolve_free_attack(uid, target_id, "melee", {
                provokes = true,
                source = "reactive_charge",
                roll = { reason = "charge" },
            }, on_result)
        end,
        after_attack = function(result)
            Phases._reactive_chargers[uid] = nil
            if type(result) ~= "table" then
                result = { valid = false, reason = "no result" }
            end
            if not result.valid and printToAll then
                printToAll(label .. ": charge attack failed: " .. tostring(result.reason or "unknown"), REFUSAL_AMBER)
            elseif result.cancelled and printToAll then
                printToAll(label .. ": charge attack ended: " .. tostring(result.reason or "unknown"), REFUSAL_AMBER)
            end
            -- A charge kill by a Cleave bearer: the NON-active unit's Cleave
            -- prompt (the retaliation-Cleave drain), then the terminal.
            if
                result.valid
                and result.defeated
                and State.units[uid]
                and EffectRegistry
                and EffectRegistry.has_skill
                and EffectRegistry.has_skill(uid, "Cleave")
            then
                Phases._drain_retaliation_cleave(uid, function()
                    finish(result)
                end, { not_retaliation = true })
                return
            end
            finish(result)
        end,
    })
end

---Handle a shift action: validate, spend 2 AP, move without retaliation.
---S151: the movement half is Phases._shift_run (shared with the granted
---shift); this wrapper keeps the active shift's AP spend, its refusals'
---re-prompt and its hand-off, unchanged in behaviour.
---@param uid string
---@param dest table {x, y, z}
function Phases._action_shift(uid, dest)
    if not dest then
        Phases._prompt_action()
        return
    end
    Phases._shift_run(uid, dest, {
        label = "Shift",
        refused = function()
            Phases._prompt_action()
        end,
        pay = function()
            local ok, reason = Actions.spend_ap(Config.AP_COST_SHIFT)
            if ok then
                return true
            end
            if printToAll then
                printToAll("Shift failed: " .. (reason or "no AP"), { r = 1, g = 0.4, b = 0.4 })
            end
            -- S50: snap the dragged standee back like every sibling rejection arm
            -- (including over a nudge snap above) -- the logical position never moved.
            local unit_for_clamp = State.units[uid]
            if unit_for_clamp and unit_for_clamp.position and unit_for_clamp.guid then
                Phases._snap_standee_to(getObjectFromGUID(unit_for_clamp.guid), unit_for_clamp.position)
            end
            Phases._prompt_action()
            return false
        end,
        done = function(shifting_owner)
            Phases._action_mode = nil
            Phases._resume_after_move(shifting_owner)
        end,
        -- R-S50-1 (S50 round 2, the Shift door onto V3): a Shift does not push --
        -- it rides on the prior move's snapshot and writes only position + AP, so
        -- the footprint cannot see an Overwatch prompt it drew. A yield means the
        -- other seat has had a say, so the move + shift are no longer undoable --
        -- even when that prompt is declined or finds no legal attack.
        on_yield = function()
            State.clear_undo()
        end,
    })
end

---S151: a shift's MOVEMENT HALF, shared by the active shift
---(Phases._action_shift) and the granted shift (Actions._granted_shift): the
---SPD clamp, the battlefield-edge pull, the overlap nudge,
---Movement.validate_shift, the straight-line move, the shift-line terrain
---crossing (rules 6.5, `traversal = "line"`) and on_move_resolved with its
---continuations drain. No retaliation. Everything that differs is a hook:
---  * `h.label` -- "Shift" (the active lines, byte for byte) / "Granted shift";
---  * `h.refused(reason)` -- after the red line and the standee snap-back;
---  * `h.pay()` -- the active shift's AP spend; false = it refused (it printed,
---    snapped and re-prompted itself); absent = already paid;
---  * `h.done(shifting_owner)` -- the terminal, after the drain;
---  * `h.yield(fn)` -- the drain's yield (default Phases._yield_after_move);
---  * `h.on_yield()` -- run when the drain yielded (the active shift's clear_undo);
---  * `h.granted` -- stamps the on_move_resolved payload `granted = true`.
---@param uid string
---@param dest table {x, y, z}
---@param h table the hooks
function Phases._shift_run(uid, dest, h)
    local label = h.label or "Shift"
    local invalid = "Invalid " .. string.lower(label) .. ": "
    -- Same edge-clamping treatment as _action_move: small overshoots get
    -- pulled onto the SPD circle so a precise edge play doesn't bounce.
    local unit_for_clamp = State.units[uid]
    if unit_for_clamp and unit_for_clamp.stats and type(unit_for_clamp.stats.spd) == "number" then
        local eff_spd = Combat and Combat.effective_stat(uid, "spd") or unit_for_clamp.stats.spd
        local clamped, was_clamped = Movement.clamp_to_speed(unit_for_clamp.position, dest, eff_spd)
        if was_clamped and clamped then
            dest = clamped
            if printToAll then
                printToAll(label .. " clamped to SPD limit", { r = 0.7, g = 0.9, b = 1 })
            end
        end
    end

    -- S61 (CA-1): the battlefield-edge pull, before the overlap nudge -- see
    -- _apply_move_clamps. A deeper overhang is left for validate_shift.
    if unit_for_clamp and Movement and Movement.clamp_base_to_bounds then
        local pulled, was_pulled = Movement.clamp_base_to_bounds(
            dest,
            Movement.base_radius_of(unit_for_clamp),
            Config.PLACEMENT_AUTOCORRECT_TOLERANCE
        )
        if was_pulled and pulled then
            dest = pulled
            local standee = unit_for_clamp.guid and getObjectFromGUID and getObjectFromGUID(unit_for_clamp.guid)
            Phases._snap_standee_to(standee, { dest[1], dest[2], dest[3] })
            if printToAll then
                printToAll(label .. " pulled onto the battlefield", { r = 0.7, g = 0.9, b = 1 })
            end
        end
    end

    if Bridge and Bridge.clamp_to_no_overlap then
        local standee = unit_for_clamp and unit_for_clamp.guid and getObjectFromGUID(unit_for_clamp.guid)
        local nudged, was_nudged = Bridge.clamp_to_no_overlap(dest, standee)
        if nudged == nil then
            if printToAll then
                printToAll(invalid .. "would stack on another unit", { r = 1, g = 0.4, b = 0.4 })
            end
            local unit = State.units[uid]
            if unit and unit.position then
                Phases._snap_standee_to(standee, unit.position)
            end
            h.refused("would stack on another unit")
            return
        end
        if was_nudged then
            dest = nudged
            Phases._snap_standee_to(standee, { dest[1], dest[2], dest[3] })
            if printToAll then
                printToAll(label .. " nudged to avoid base overlap", { r = 0.7, g = 0.9, b = 1 })
            end
        end
    end

    local validation = Movement.validate_shift(uid, dest)
    if not validation.valid then
        if printToAll then
            printToAll(invalid .. (validation.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
        end
        local unit = State.units[uid]
        if unit and unit.position and unit.guid then
            Phases._snap_standee_to(getObjectFromGUID(unit.guid), unit.position)
        end
        h.refused(validation.reason or "unknown")
        return
    end

    if h.pay and not h.pay() then
        return
    end

    -- Capture the shifting unit's owner BEFORE the move resolves: an
    -- on_move_resolved handler (Hazardous terrain) can defeat the mover, and
    -- the handoff below still needs a seat to pass the turn from.
    local shifting_owner = (State.units[uid] and State.units[uid].owner) or State.active_player

    -- Shift = move without retaliation
    local shift_origin = _origin_copy(State.units[uid].position)
    if Bridge and Bridge.move_unit then
        Bridge.move_unit(uid, dest)
    else
        State.units[uid].position = dest
    end

    -- S24 Stage 5: same opt-in `continuations` queue as _action_move — a
    -- Hazardous tick defers onto it and this tail waits for the drain, so a
    -- lethal shift onto a hazard can raise Persist / Protection instead of being
    -- clobbered by the action prompt. One-shot guarded: the drain is
    -- advance-on-failure and can reach the tail from inside its pcall.
    -- S128 (owner call 2026-11-15, overriding ruling R-S63-1 for shifts): RB
    -- p13 "Terrain effects will only apply to a shifting unit if the line
    -- traced for the shift crosses through the terrain." -- `traversal =
    -- "line"`: Hazardous judges the traced centre line
    -- (Terrain.shift_line_crosses_terrain); a shift that only starts on a
    -- piece does not cross it.
    local payload = {
        unit_id = uid,
        origin = shift_origin,
        destination = dest,
        shift = true,
        granted = h.granted or nil,
        traversal = "line",
        continuations = {},
    }
    local tail_ran = false
    local function tail()
        if tail_ran then
            return
        end
        tail_ran = true
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        h.done(shifting_owner)
    end
    -- Also one-shot: this closure is handed to Phases._move_continuation,
    -- and re-running it would re-run every queued continuation (DOUBLE
    -- DAMAGE), which the terminal guard inside drain_continuations cannot
    -- catch -- that one protects `on_done` only, not the list. Measured by
    -- the S24 Stage 5 adversarial pass: a mover on a Hazardous 3 piece goes
    -- 10 -> 7 -> 4 when the stash is invoked twice. `tail_ran` does NOT
    -- cover this: it dedupes the terminal, not the queued continuations.
    local drained = false
    local function drain_then_tail()
        if drained then
            return
        end
        drained = true
        Events.drain_continuations(payload.continuations, tail, "on_move_resolved")
    end

    Events.fire("on_move_resolved", payload)
    -- Hoisted OUT of the deferred tail and back to immediately after the
    -- fire, where it ran before S24 Stage 5. Engagement.update() is a pure
    -- recompute of adjacency from positions and the move has already
    -- happened, so it is correct here -- and deferring it left
    -- Engagement.is_engaged STALE for the entire duration of an Overwatch
    -- prompt, which the HUD reads (bridge.lua:2137, :3101, phases.lua).
    -- The tail was supposed to move VERBATIM; this restores that.
    if Engagement and Engagement.update then
        Engagement.update()
    end
    -- Overwatch raises INLINE during the fire (resumes_flow); the hazard tick
    -- DEFERS. Stash the DRAIN behind the yield, not the bare tail, so Persist
    -- cannot overwrite a live Overwatch prompt.
    local yield = h.yield or Phases._yield_after_move
    if yield(drain_then_tail) then
        if h.on_yield then
            h.on_yield()
        end
    else
        drain_then_tail()
    end
end

---Handle a spell action: validate and cast, or prompt for targets if needed.
---@param pk string
---@param card_name string
---@param targets table|nil
function Phases._action_spell(pk, card_name, targets)
    if not Spells then
        Phases._prompt_action()
        return
    end

    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    if not def then
        if printToAll then
            printToAll("Unknown spell: " .. tostring(card_name), { r = 1, g = 0.4, b = 0.4 })
        end
        -- S29 stranded-card fix, defensive. main.lua screens the drag against
        -- CARD_DB and this screens against Spells.DEFINITIONS; MEASURED
        -- 2026-08-15, those two sets are currently equal (all 75 printed
        -- channel/swift cards have a definition), so no seat can reach this by
        -- dragging today. It becomes reachable the first time a CARD_DB row
        -- ships ahead of its resolver, and nothing has been mutated here.
        if Bridge and Bridge.release_spell_drop then
            Bridge.release_spell_drop()
        end
        Phases._prompt_action()
        return
    end

    -- S31 finding 1: refuse an ILLEGAL cast BEFORE a single prompt is raised.
    --
    -- Spells.play_spell opens with this exact Spells.can_play_spell call and
    -- remains the AUTHORITATIVE one; this is the same check moved to the front
    -- of the door, because everything between the two is prompting. (By name,
    -- not by line: spells.lua is being edited alongside this, and a line
    -- citation into it would be stale before the round closed.)
    --
    -- MEASURED live 2026-08-17 with a channel already played that activation:
    -- a Dilemma of Fate cast raised its mode prompt AT THE
    -- OPPONENT'S SEAT, took their answer, then raised the caster's target
    -- prompt, took that answer, and only then printed "already played a channel
    -- this activation". Nothing was charged and the card stayed in hand -- the
    -- outcome was never wrong -- but with `answered_by` slots the opponent had
    -- been made to answer an adversarial question for a cast that could not
    -- happen, which is a real cost rather than a cosmetic one.
    --
    -- 🔴 Gated on `(not targets or #targets == 0)`, the SAME condition the two
    -- prompt branches below use, so it fires on FIRST entry only.
    -- _walk_target_slots' finish() re-enters this function as
    -- Phases._action_spell(pk, card_name, answers) (:4437), and that re-entry
    -- must fall through to play_spell's own check. Read finish() before
    -- narrowing this: on the default branch it aborts on `#answers == 0` first,
    -- so the array it re-enters with is never empty -- but the gate is written
    -- as the entry condition, not as that invariant, so an author who relaxes
    -- the empty-answers guard cannot silently turn this into a double refusal.
    --
    -- SOUND because nothing can_play_spell reads can move during the walk. It
    -- reads State.current_phase, State.current_activation (its unit's owner, and
    -- channel_played / channels_played_from_hand), the caster's hand, the echo
    -- balance, CARD_DB and a Dual Spell skill lookup. MEASURED over the walk's
    -- own body (:4348-5308, comment lines stripped): exactly three engine
    -- touches, and none is one of those -- `State.units[unit_id]` and the
    -- card_name slot's pile, both READS, plus the Bridge.release_spell_drop in
    -- abort()'s default branch, which is physical-only and terminal. No
    -- assignment, no Events.fire, no Actions/Combat call. Its two pickers add
    -- one more between them, State.set_pending_decision. Same measurement the
    -- walk's own `mandatory` note records ("this walk does no engine work until
    -- the last slot resolves"). A cast refused here is illegal at the moment the
    -- seat asked for it; if something later makes it legal the seat simply casts
    -- again, and play_spell still re-checks either way.
    -- S273: the answers of a walk that stopped in front of a committing slot
    -- (Phases.slot_commits_cast) arrive here as a short -- possibly EMPTY --
    -- array. It is a composed answer, not a first entry: straight to
    -- play_spell, which pays and then resumes the walk.
    local deferred = Phases.has_deferred_walk(targets)
    if not deferred and (not targets or #targets == 0) and Spells.can_play_spell then
        local pre = Spells.can_play_spell(pk, card_name)
        if pre and not pre.valid then
            -- S193 (R-H2): the refused card goes back to a hidden hand.
            Phases._tell_seat(
                pk,
                -- S199 fix round (F8): with the Disruptor note when it raised the price
                "Cannot cast " .. tostring(card_name) .. ": " .. Spells.refusal_words(pre),
                REFUSAL_AMBER
            )
            -- Same teardown as the unknown-spell branch above, for the same
            -- reason: can_play_spell is PURE, so nothing has been mutated, the
            -- card is still in the logical hand, and a dragged card must not be
            -- left lying on the battlefield.
            if Bridge and Bridge.release_spell_drop then
                Bridge.release_spell_drop()
            end
            Phases._prompt_action()
            return
        end
    end

    -- S29: an ordered multi-slot spec wins over the one-slot sugar. Checked
    -- FIRST and gated identically, so a def carrying both (every migrated card
    -- keeps target_filter so has_target and the Spell Recall listing are
    -- unchanged) walks its slots instead of raising a single unit picker.
    if not deferred and def.target_slots and (not targets or #targets == 0) then
        Phases._walk_target_slots(pk, card_name, def)
        return
    end

    -- If spell needs targets and none provided, prompt for target selection
    if not deferred and def.target_filter and (not targets or #targets == 0) then
        -- S30 A4: this call used to pass no opts at all, so `on_refused` was
        -- nil — and a refused render (the documented CLR/NRE class on the unit
        -- target buttons) then fired nothing whatsoever: no prompt, no message,
        -- and a dragged card left lying on the battlefield while the logical
        -- hand still listed it. Give it the same recovery the default on_cancel
        -- performs.
        --
        -- 🔴 on_refused ONLY. _prompt_spell_target does `opts.on_cancel or
        -- <default>`, and that default closure is the ONE place in the engine a
        -- dragged card is legitimately sent home; supplying our own on_cancel
        -- (or on_targets) here would override it and re-break the S29
        -- stranded-card fix.
        Phases._prompt_spell_target(pk, card_name, def, {
            on_refused = function()
                if Bridge and Bridge.release_spell_drop then
                    Bridge.release_spell_drop()
                end
                Phases._prompt_action()
            end,
        })
        return
    end

    -- Phase 2H-49: CPS-call play_spell so the spell_play swift-reaction
    -- window can actually suspend on player input. The post-resolution
    -- work (failure print, UI refresh, re-prompt) must run after the
    -- callback — running it sync next to the call would re-prompt before
    -- the opponent had a chance to counter, snapping the responder back
    -- out of their reaction seat.
    local fired = false
    local function on_spell_done(result)
        if fired then
            return
        end
        fired = true
        if result and not result.valid then
            if printToAll then
                if result.reason == "cancelled" then
                    -- S74 revS MINOR-2: the seat chose "Cancel cast" at the
                    -- soul_sacrifice prompt (Spells.pay_cast_cost) -- not a
                    -- failure. Same teardown below: nothing was spent.
                    -- S193 (R-H2): never accepted, so the card is still hidden.
                    Phases._tell_seat(pk, tostring(card_name) .. ": cast cancelled", { r = 0.8, g = 0.8, b = 0.8 })
                else
                    -- S199 fix round (F8): with the Disruptor note when it raised the price
                    printToAll("Spell failed: " .. Spells.refusal_words(result), { r = 1, g = 0.4, b = 0.4 })
                end
            end
            -- S29 stranded-card fix: the refusal seam. Exactly two producers of
            -- valid=false reach here -- Spells.can_play_spell, which
            -- Spells.play_spell runs first (and the identical guard in the swift
            -- wrapper), which is PURE and mutates nothing; and an
            -- Actions.deduct_echo failure, which returns before its own
            -- mutation. On both, the card is still in the logical hand and no
            -- echo has moved, so the physical card must come home too. (S74:
            -- Spells.pay_cast_cost's refusals -- the up-front reserve shortfall
            -- and the "cancelled" decline -- likewise settle before any
            -- mutation.)
            --
            -- ⚠️ S31: this comment used to cite "spells.lua:3618" for that
            -- guard. MEASURED 2026-08-17 -- that line is inside the UNIT
            -- echo-cost deduction, not can_play_spell; the citation had
            -- drifted, so it is made by NAME now, which is also the only stable
            -- form while spells.lua is under edit. Its old headline example --
            -- the user's "already played a
            -- channel this activation" -- also no longer arrives here on the
            -- first entry to _action_spell: the pre-check above catches that
            -- one before any prompt is raised. What still lands here is a
            -- refusal on the RE-ENTRY path (targets already composed) and the
            -- deduct_echo failure, so the teardown stays exactly as it was.
            --
            -- 🔴 Gated on `not result.valid` and NEVER on `result.cancelled`: a
            -- COUNTERED spell reports {valid=true, cancelled=true}, still fires
            -- on_spell_resolved, and its card belongs in the DISCARD -- it was
            -- legally played and the echo was spent. Returning it would fight a
            -- move that already happened.
            if Bridge and Bridge.release_spell_drop then
                Bridge.release_spell_drop()
            end
        end
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        -- A spell can outlive the activation that cast it: Trample Through
        -- moves an ally, the ally may be the ACTIVE unit, and a Hazardous tick
        -- on the landing spot now runs the full defeat pipeline — which nils
        -- State.current_activation before we get here. Falling through the
        -- `if` raised nothing at all and neither seat could act.
        -- 🔴 S43 / CA-50 fix round 2. A spell can EQUIP AN ITEM (Barter, Call to
        -- Arms), and `EffectRegistry.equip_attachment` promotes Hammerhaft's
        -- Heritage's "may draw" prompt INLINE before this tail runs. Both exits
        -- below used to displace it with a plain raise; the rescue put it on the
        -- queue head, where it sat until a resolve left the slot EMPTY — which
        -- does not happen again until round 2's refresh, because every prompt's
        -- callback raises the next one. `{ queue = true }` makes both exits
        -- raise through the queue, so the seat answers its own prompt first.
        -- With nothing pending the queue is empty and both promote inline.
        if Phases._handoff_if_activation_ended(pk, { queue = true }) then
            return
        end
        -- Phase 2H-51: drive any free-action grant this spell pushed
        -- (e.g. Battle Cry / Valorous Command / Liastrum Stride) before
        -- handing control back to the active unit.
        Phases._drain_granted_actions(function()
            Phases._prompt_action({ queue = true })
        end)
    end
    Spells.play_spell(pk, card_name, targets, on_spell_done)
end

-- Skills whose effect is a melee combat attack (target = enemy in melee).
-- Used to drive the target picker since these skills don't carry an
-- explicit target_filter on their definition.
local _SKILL_MELEE_COMBAT = {
    smite = true,
    wild_strike = true,
    onslaught = true,
    -- S11: Sweep performs 2 melee attacks vs 2 distinct enemies. It needs the
    -- melee picker (enumerated via validate_melee_attack, Reach-aware) and the
    -- shared multi-target accumulator below.
    sweep = true,
}

-- Ranged sibling of _SKILL_MELEE_COMBAT: filter-less skills whose resolver
-- performs a ranged attack and so needs an enemy target picked. Validated
-- with Combat.validate_ranged_attack (range/LoS), not melee reach.
-- Overwhelm (S8): "performs a ranged attack" per SKILL_DB; its resolver calls
-- Combat.validate_ranged_attack. It was previously mis-bucketed as melee, so
-- the picker offered only melee-reach enemies and skipped targets at range.
local _SKILL_RANGED_COMBAT = {
    bombardment = true,
    overwhelm = true,
}

---Whether a skill needs a follow-up target picker: it carries a target_filter,
---or its effect is a melee-combat attack (Smite/Wild Strike/Onslaught)
---or a ranged-combat attack (Bombardment/Overwhelm) — none of which list an explicit
---target_filter. Read-only accessor over the file-local _SKILL_MELEE_COMBAT /
---_SKILL_RANGED_COMBAT sets so callers (and tests) don't reach into them.
---@param def table Skill definition
---@return boolean
function Phases._skill_needs_target(def)
    return def.target_filter ~= nil
        or def.slots ~= nil -- S76 Q1: Fervor / Soul Tithe walk target slots
        or _SKILL_MELEE_COMBAT[def.effect] == true
        or _SKILL_RANGED_COMBAT[def.effect] == true
end

---S76 Q1: a `def.slots` skill (Fervor, Soul Tithe) asks its answers through
---the SPELL slot walk -- a unit slot then a number slot, the same
---`action_select_spell_target` / `action_select_spell_slot_number` prompts a
---spell raises (no new decision type). The slots come from
---APSkills.skill_slots, whose unit slots narrow through the same rule the
---resolver checks. Nothing is spent until the walk finishes and
---Phases._action_skill re-enters with the answers; a cancel, an empty pick or
---a refused render returns to the action menu.
---@param uid string
---@param skill_name string
function Phases._prompt_skill_slots(uid, skill_name)
    local unit = State.units[uid]
    local pk = unit and unit.owner or State.active_player
    local slots = APSkills.skill_slots and APSkills.skill_slots(uid, skill_name)
    if type(slots) ~= "table" then
        Phases._prompt_action()
        return
    end
    Phases._walk_target_slots(pk, skill_name, { target_slots = slots }, {
        -- S273 fix round (F5): Phases._action_skill never resumes a held walk,
        -- so a committing slot is refused before the AP is spent.
        no_resume = true,
        on_targets = function(answers)
            if not answers or #answers == 0 then
                Phases._prompt_action()
                return
            end
            Phases._action_skill(uid, skill_name, answers)
        end,
        on_cancel = function()
            Phases._prompt_action()
        end,
        on_refused = function()
            Phases._prompt_action()
        end,
    })
end

---Execute or set up an AP-skill action. Validates the skill, prompts for
---a target if one is required (combat skills need a melee enemy; skills
---with target_filter use APSkills.is_valid_target), and finally calls
---APSkills.use_skill which spends AP and resolves the effect.
---@param uid string
---@param skill_name string
---@param targets table|nil Array of unit_ids (or position table for position skills)
function Phases._action_skill(uid, skill_name, targets)
    if not APSkills or not APSkills.DEFINITIONS then
        Phases._prompt_action()
        return
    end
    local def = APSkills.DEFINITIONS[skill_name]
    if not def then
        if printToAll then
            printToAll("Unknown skill: " .. tostring(skill_name), { r = 1, g = 0.4, b = 0.4 })
        end
        Phases._prompt_action()
        return
    end
    -- S201: a skill that performs a charge has no resolver; the charge door
    -- performs it (Phases._action_charge_skill).
    if def.charge then
        Phases._action_charge_skill(uid, skill_name)
        return
    end

    local needs_target = Phases._skill_needs_target(def)
    if needs_target and (not targets or #targets == 0) then
        if def.slots ~= nil then
            Phases._prompt_skill_slots(uid, skill_name)
        elseif def.target_filter == "position" then
            Phases._prompt_skill_position(uid, skill_name, def)
        elseif def.target_filter == "discard_spell" then
            Phases._prompt_skill_discard_spell(uid, skill_name, def)
        elseif def.target_filter == "reforge" then
            Phases._prompt_skill_reforge_item(uid, skill_name, def)
        elseif def.target_filter == "necromancy" then
            Phases._prompt_skill_necromancy(uid, skill_name, def)
        elseif def.target_filter == "call_spellbound" then
            Phases._prompt_skill_call_spellbound(uid, skill_name, def)
        else
            Phases._prompt_skill_target(uid, skill_name, def)
        end
        return
    end

    -- Capture the actor's seat BEFORE the resolver runs: a skill that moves the
    -- unit onto lethal Hazardous terrain now defeats it (S21 Part 2), and the
    -- handoff below still needs a seat to pass the turn from.
    local actor_owner = (State.units[uid] and State.units[uid].owner) or State.active_player
    -- S57 / CA-39: the level the unit uses, read BEFORE the resolver runs (the
    -- skill can remove the unit). It is what the `action_resolved` window
    -- reports, and what an Arcane Mirroring ally mirrors at.
    local used_level = EffectRegistry and EffectRegistry.has_skill(uid, skill_name) or nil

    APSkills.use_skill(uid, skill_name, targets or {}, function(result)
        if not result.valid and printToAll then
            printToAll(
                "Skill " .. skill_name .. " failed: " .. tostring(result.reason or "unknown"),
                { r = 1, g = 0.4, b = 0.4 }
            )
        end
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        -- Same exposure as the spell tail: the resolver can end the activation
        -- under us (a self-move onto Hazardous terrain, a Death-Throes chain),
        -- and falling through the `if` raised nothing at all — no seat could act.
        -- S43 / CA-50 fix round 2, same shape as the spell tail above and for
        -- the same reason: Reforge equips an item, so this tail can run with
        -- Hammerhaft's "may draw" prompt already live in the slot.
        if Phases._handoff_if_activation_ended(actor_owner, { queue = true }) then
            return
        end
        -- Phase 2H-51: drive any free-action grant this skill pushed
        -- (e.g. Adrenaline / Unstoppable Rush) before re-prompting.
        local function after_skill()
            Phases._drain_granted_actions(function()
                Phases._prompt_action({ queue = true })
            end)
        end
        -- S57 / CA-39: the `action_resolved` window for a 1-AP skill -- the
        -- third 1-AP emitter (perform_attack, _action_move's tail). Opened
        -- only for a skill that RESOLVED (valid == false is a refusal with the
        -- AP refunded; cancelled == true -- the caster killed by the free hit
        -- -- was handed off above) and that cost exactly 1 AP, before the
        -- grant drain (the skill's own effect is what resolved; a grant it
        -- pushed is the active seat's to drive afterwards). Granted skill
        -- uses (use_skill_from_grant) and Reforge's direct use_skill call
        -- never reach this tail. The window's callback re-runs the handoff
        -- check: the reaction can kill the actor (a mirrored Wild Strike).
        if
            result.valid ~= false
            and def.ap_cost == 1
            and State.current_activation
            and State.current_activation.unit_id == uid
            and SpellsSwift
            and SpellsSwift.check_timing_window
            and not _resolving_swift()
        then
            local resumed = false
            SpellsSwift.check_timing_window("action_resolved", {
                actor_id = uid,
                action_type = "skill",
                skill_name = skill_name,
                level = used_level,
                targets = targets,
                result = result,
                ap_cost = def.ap_cost,
            }, function()
                if resumed then
                    return
                end
                resumed = true
                if Phases._handoff_if_activation_ended(actor_owner, { queue = true }) then
                    return
                end
                after_skill()
            end)
            return
        end
        after_skill()
    end)
end

---Compute the list of valid targets for a given AP-skill. For melee
---combat skills (Smite, Wild Strike, etc.) returns enemies in melee
---reach; for skills with a target_filter, runs APSkills.is_valid_target
---across all units.
---@param uid string Caster unit_id
---@param skill_name string
---@param def table Skill definition
---@return table[] Array of {unit_id, card_name, attack_type}
function Phases._get_valid_skill_targets(uid, skill_name, def)
    local unit = State.units[uid]
    if not unit then
        return {}
    end
    local targets = {}
    if _SKILL_MELEE_COMBAT[def.effect] then
        for tid, target in pairs(State.units) do
            if target.owner ~= unit.owner then
                local ok = Combat and Combat.validate_melee_attack(uid, tid)
                if ok and ok.valid then
                    table.insert(targets, { unit_id = tid, card_name = target.card_name, attack_type = "melee" })
                end
            end
        end
    elseif _SKILL_RANGED_COMBAT[def.effect] then
        for tid, target in pairs(State.units) do
            if target.owner ~= unit.owner then
                local ok = Combat and Combat.validate_ranged_attack(uid, tid)
                if ok and ok.valid then
                    table.insert(targets, { unit_id = tid, card_name = target.card_name, attack_type = "ranged" })
                end
            end
        end
    elseif def.target_filter then
        for tid, target in pairs(State.units) do
            if APSkills.is_valid_target and APSkills.is_valid_target(uid, skill_name, tid) then
                table.insert(targets, { unit_id = tid, card_name = target.card_name, attack_type = "skill" })
            end
        end
    end
    return targets
end

---S50 V12: the ids a skill-target answer names, and why the prompt that asked
---must refuse them. Both skill-target pickers (action_select_skill_target and
---action_granted_ap_skill_target) used to forward whatever ids an answer
---carried -- a composed answer healed an enemy 30in away, a missing id burned a
---grant, a two-id answer drove a single-select skill. Only the PROMPT knows its
---own valid_targets / max / min / distinct, so the check lives here, at the
---answer, and not in the resolvers or the doors.
---
---Every shape a seat can produce passes: main.lua's onUnitTargetClick resolves
---only ids present in valid_targets, resolves `{ target_id }` on a single-select
---picker and `{ targets = selected }` once `max_targets` is reached (deduped
---when distinct), and the Done button (onDecisionBtn1) needs at least
---`min_targets`. So every refusal below is a composed (bot) answer.
---
---Shapes: a non-empty `targets` array wins; else `target_id`; else nothing is
---picked (the caller keeps its cancel fall-through). A `targets` that is not a
---table is refused rather than indexed (`#` on a number would THROW inside a
---decision callback, G1).
---
---S50 W3: ONE numeric walk, 1..n with n = #targets, for membership, count AND
---distinctness, and the answer is rebuilt DENSELY. The old checks walked with
---ipairs but counted with `#`: on a holey { nil, "far" } the two disagree
---(ipairs sees nothing, `#` sees 2), so membership checked no ids at all and the
---hole reached the resolver -- 2 AP burned, nobody attacked, nothing printed.
---A nil anywhere in 1..n is now "not a valid target". `#` is only an upper
---bound here (MoonSharp may pick a different border than PUC Lua), and the
---returned copy holds exactly the ids that were checked -- never the raw table,
---so nothing past the border can ride along to a resolver.
---MUST NOT THROW: both callers are decision callbacks, and the granted Actions
---door (W2 (3)) calls it too and forwards the returned copy.
---@param ctx table The prompt's own context (valid_targets, max/min_targets, distinct)
---@param choice any The answer
---@return table|nil picked A fresh dense copy of the ids to forward (nil = nothing picked)
---@return string|nil why A reason fragment when the answer is refused
function Phases._skill_answer_refusal(ctx, choice)
    if type(choice) ~= "table" then
        return nil, nil
    end
    local raw = choice.targets
    if raw ~= nil and type(raw) ~= "table" then
        return nil, "not a valid target"
    end
    local source, n
    if raw and #raw > 0 then
        source, n = raw, #raw
    elseif choice.target_id ~= nil then
        source, n = { choice.target_id }, 1
    else
        return nil, nil
    end
    local allowed = {}
    for _, t in ipairs(ctx.valid_targets or {}) do
        if type(t) == "table" and t.unit_id ~= nil then
            allowed[t.unit_id] = true
        end
    end
    local picked = {}
    for i = 1, n do
        local id = source[i]
        -- A hole reads as nil, and allowed[nil] is nil: refused here too.
        if not allowed[id] then
            return nil, "not a valid target"
        end
        picked[i] = id
    end
    if n < (ctx.min_targets or 1) or n > (ctx.max_targets or 1) then
        return nil, "wrong number of targets"
    end
    if ctx.distinct then
        local seen = {}
        for i = 1, n do
            local id = picked[i]
            if seen[id] then
                return nil, "repeats a target"
            end
            seen[id] = true
        end
    end
    return picked, nil
end

---Prompt the player to pick a target for the chosen AP-skill. Re-uses
---the attack-target button infrastructure to paint clickable targets on
---valid units. Cancel returns to the main action prompt.
---@param uid string
---@param skill_name string
---@param def table Skill definition
function Phases._prompt_skill_target(uid, skill_name, def)
    -- S50 V12: a refused target answer re-raises THIS picker through
    -- _bounded_reraise, so the raise joins the consecutive-streak protocol --
    -- at the TOP, before the early returns (contract on _note_prompt_raised).
    _note_prompt_raised("action_select_skill_target")
    local valid_targets = Phases._get_valid_skill_targets(uid, skill_name, def)
    if #valid_targets == 0 then
        if printToAll then
            printToAll("No valid targets for " .. skill_name .. ".", REFUSAL_AMBER)
        end
        Phases._prompt_action()
        return
    end

    -- S11 multi-target metadata. A skill carrying multi_target (Onslaught,
    -- Sweep) drives the shared sequential picker: max = auto-resolve count,
    -- min = Done-button floor, distinct = dedup + drop-picked-from-repaint.
    -- Single-select skills (Smite, Wild Strike) omit it → max_targets 1 and
    -- the legacy first-click path runs unchanged.
    local mt = def.multi_target
    -- Soft-lock guard: a distinct-required skill (Sweep) needs at least `min`
    -- distinct reachable enemies, or the player could pick too few and never
    -- be able to submit. Bail back to the action prompt before painting.
    if mt and mt.distinct and #valid_targets < (mt.min or 1) then
        if printToAll then
            printToAll(skill_name .. " needs " .. (mt.min or 1) .. " targets in melee range.", REFUSAL_AMBER)
        end
        Phases._prompt_action()
        return
    end

    -- Pass the skill_name as the button-tooltip prefix so hovering a
    -- target reads e.g. "Smite Akhenzan Shieldmage" instead of the
    -- generic "skill ...". btn_type is purely cosmetic for the tooltip
    -- — click resolution goes through valid_targets in main.lua.
    if Bridge and Bridge.show_attack_target_buttons then
        Bridge.show_attack_target_buttons(valid_targets, skill_name)
    end

    local unit = State.units[uid]
    -- Hoisted so the callback checks the answer against THIS prompt's own
    -- context (S50 V12).
    local d_context = {
        unit_id = uid,
        skill_name = skill_name,
        valid_targets = valid_targets,
        -- Multi-target accumulator state (mirrors the spell picker). For
        -- single-select skills max_targets is 1 and `selected` stays unused.
        max_targets = mt and mt.max or 1,
        min_targets = mt and mt.min or 1,
        distinct = mt and mt.distinct or false,
        selected = {},
    }
    State.set_pending_decision({
        type = "action_select_skill_target",
        player_key = unit and unit.owner or State.active_player,
        context = d_context,
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            if choice == "cancel" or not choice then
                Phases._prompt_action()
                return
            end
            -- Multi-target submit (full array) takes precedence; falls back
            -- to the single-target click for legacy single-select skills.
            -- S50 V12: checked against THIS prompt's context first.
            local picked, why = Phases._skill_answer_refusal(d_context, choice)
            if why then
                if _bounded_reraise("action_select_skill_target", choice, _safe_scalar(skill_name) .. ": " .. why) then
                    Phases._prompt_skill_target(uid, skill_name, def)
                    return
                end
                -- Give-up: back to the action prompt, exactly like "cancel" --
                -- the activation continues, so NO State.note_decision_gave_up
                -- (same as the compelled spell-target give-up).
                if printToAll then
                    printToAll(
                        "[decision] action_select_skill_target: still refused after "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                            .. " re-prompts ("
                            .. _safe_scalar(skill_name)
                            .. ") — returning to the action prompt.",
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
                -- S50 W4: that return COUNTS against action_choose_action.
                -- Each fresh picker raise starts the picker's own streak over,
                -- so a sender re-choosing the skill and re-sending the bad
                -- target looped choose -> picker forever (measured: stopped
                -- only by the test-only depth cap). The arm survives: nothing
                -- between here and _prompt_action's _note_prompt_raised raises
                -- (_flow_serial bump and _evict_stale_action_menus only). The
                -- intervening picker raise clears only the picker's streak, and
                -- a genuinely resolved action re-raises choose UNARMED, which
                -- starts the count over. A seat never reaches this give-up: a
                -- painted click always passes _skill_answer_refusal.
                if
                    _bounded_reraise(
                        "action_choose_action",
                        choice,
                        _safe_scalar(skill_name)
                            .. ": target answer refused "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS + 1)
                            .. " times"
                    )
                then
                    Phases._prompt_action()
                    return
                end
                -- Choose -> picker has been refused MAX times running: stop
                -- asking, the same terminal as an unrecognised choose answer.
                _give_up_terminal("action_choose_action", choice, "skill target still refused")
                return
            end
            if picked then
                Phases._action_skill(uid, skill_name, picked)
                return
            end
            Phases._prompt_action()
        end,
    })
end

-- =========================================================================
-- S92 (Stage 3a): the position checkers -- THE checks a position answer
-- meets, as ONE pure read shared by the door's callback and a pure probe
-- (`context.check`, and the exported *_position_check for a caller that has
-- no decision up yet -- the bot's planner). Closures in a pending decision's
-- context are safe: State.serialize never writes pending_decision (it is not
-- in its whitelist, so not in the undo snapshot either), and the Flow record
-- (flow.lua _build_record) copies only scalars out of the context.
-- =========================================================================

---The checks _prompt_skill_position's callback runs on a `{ destination }`
---answer, in its order: (1) three finite numbers; (2) the base-overlap nudge
---(Bridge.clamp_to_no_overlap -- a stack too deep to nudge is refused); (3)
---the G29 edge pull, then room for the base (Movement.place_point_ok); (4)
---the skill's own reach (APSkills.position_check). PURE: the nudge and the
---pull are computed on fresh tables, nothing is committed or printed. The
---callback below is built on it, so a probe and the door cannot disagree.
---@param uid string the skill's unit
---@param skill_name string
---@param destination any the answer's `destination`
---@return string status "ok" | "shape" | "stack" | "room" | "reach"
---@return table|nil dest the destination the resolver would get (when "ok")
---@return string|nil reason the refusal (no seat prefix)
---@return boolean nudged the nudge moved the point
---@return boolean pulled the edge pull moved the point
function Phases._skill_position_status(uid, skill_name, destination)
    local unit = State.units[uid]
    local px, py, pz
    if Movement and Movement.finite_xyz then
        px, py, pz = Movement.finite_xyz(destination)
    end
    if px == nil then
        return "shape", nil, "destination: not a position {x, y, z}", false, false
    end
    local dest = { px, py, pz }
    local nudged_flag, pulled_flag = false, false
    if Bridge and Bridge.clamp_to_no_overlap then
        local standee = unit and unit.guid and getObjectFromGUID and getObjectFromGUID(unit.guid)
        local nudged, was_nudged = Bridge.clamp_to_no_overlap(dest, standee or nil)
        if nudged == nil then
            return "stack", nil, "that spot would stack on another unit", false, false
        end
        if was_nudged then
            dest = nudged
            nudged_flag = true
        end
    end
    if Movement and Movement.clamp_base_to_bounds and Movement.base_radius_of then
        local pulled, was_pulled =
            Movement.clamp_base_to_bounds(dest, Movement.base_radius_of(unit), Config.PLACEMENT_AUTOCORRECT_TOLERANCE)
        if was_pulled then
            dest = { pulled[1], pulled[2], pulled[3] }
            pulled_flag = true
        end
    end
    if Movement and Movement.place_point_ok then
        local ok_room, why_room = Movement.place_point_ok(uid, dest)
        if not ok_room then
            return "room", nil, tostring(why_room), nudged_flag, pulled_flag
        end
    end
    if APSkills and APSkills.position_check then
        local ok_reach, reached, why_reach = APSkills.position_check(uid, skill_name, dest)
        if not ok_reach then
            return "reach", nil, tostring(why_reach), nudged_flag, pulled_flag
        end
        dest = reached
    end
    return "ok", dest, nil, nudged_flag, pulled_flag
end

---S321 (triage8 T8-L-E5): the point nearest `destination` (rings 0.5" to 4" out, 16 bearings, nearest first) that
---the skill position door would accept, or nil. Pure (Phases._skill_position_status); never throws.
---@return table|nil dest
function Phases.skill_position_nearest(uid, skill_name, destination)
    local ok_xyz, px, py, pz = pcall(Movement.finite_xyz, destination)
    if not (ok_xyz and px) then
        return nil
    end
    for ring = 1, 8 do
        local d = Movement.to_tts and Movement.to_tts(ring * 0.5) or ring * 0.5
        for k = 0, 15 do
            local a = k * math.pi / 8
            local cand = { px + d * math.cos(a), py, pz + d * math.sin(a) }
            local ok, status, dest = pcall(Phases._skill_position_status, uid, skill_name, cand)
            if ok and status == "ok" and type(dest) == "table" then
                return dest
            end
        end
    end
    return nil
end

---Would the skill position door accept `destination` for `uid`'s
---`skill_name` right now? Never throws (a fault reads as a refusal), never
---mutates. The third return is the point the resolver would be handed.
---@return boolean ok
---@return string|nil reason
---@return table|nil dest
function Phases.skill_position_check(uid, skill_name, destination)
    local ok, status, dest, reason = pcall(Phases._skill_position_status, uid, skill_name, destination)
    if not ok then
        return false, "the check faulted: " .. tostring(status), nil
    end
    if status == "ok" then
        return true, nil, dest
    end
    return false, reason or status, nil
end

---The checks a spell position slot's callback runs on a `{ destination }`
---answer, in its order: a FREE slot's battlefield-bounds envelope (bounds
---+/- Config.PLACEMENT_AUTOCORRECT_TOLERANCE), then the def's own
---`position_filter(dest, answers, per_slot, pk, trigger_context)` under
---pcall (a throw is NOT a rules refusal -- the door aborts on it). PURE
---when the filter is (the walk's own contract: re-raises call it again).
---@return string status "ok" | "bounds" | "throw" | "refused"
---@return string|nil reason the filter's refusal line (or the throw)
function Phases._spell_position_status(slot, dest, answers, per_slot, pk, trigger_context)
    if slot.free then
        local bb = Config.BATTLEFIELD_BOUNDS
        local tol = Config.PLACEMENT_AUTOCORRECT_TOLERANCE or 0.5
        local dx = type(dest) == "table" and tonumber(dest.x or dest[1]) or nil
        local dz = type(dest) == "table" and tonumber(dest.z or dest[3]) or nil
        if
            dx == nil
            or dz == nil
            or dx < bb.min_x - tol
            or dx > bb.max_x + tol
            or dz < bb.min_z - tol
            or dz > bb.max_z + tol
        then
            return "bounds", nil
        end
    end
    if slot.position_filter then
        local ok_f, ok_dest, reason = pcall(slot.position_filter, dest, answers, per_slot, pk, trigger_context)
        if not ok_f then
            return "throw", tostring(ok_dest)
        end
        if not ok_dest then
            return "refused", reason
        end
    end
    return "ok", nil
end

---Would a spell position slot accept `dest` -- the slot's own checks with
---the walk's answers so far? The bot's planner calls it with the answers it
---WILL give; `context.check` on the live decision binds the walk's real
---ones. A nil destination is a decline, never an answer. Never throws.
---@return boolean ok
---@return string|nil reason
function Phases.spell_position_check(slot, dest, answers, per_slot, pk, trigger_context)
    if type(slot) ~= "table" or dest == nil then
        return false, "no destination"
    end
    local ok, status, reason = pcall(Phases._spell_position_status, slot, dest, answers, per_slot, pk, trigger_context)
    if not ok then
        return false, "the check faulted: " .. tostring(status)
    end
    if status == "ok" then
        return true, nil
    end
    if status == "bounds" then
        return false, "that point is not on the battlefield"
    end
    return false, reason or "that destination is not legal"
end

-- S178 round 3 (group 3): the position prompts' pure probes as named functions (Events.named), the same calls the
-- closures made; the agent bridge's mirror makes them again from the name and the arguments.
Events.RECIPES.skill_position_check = function(A, dest)
    return Phases.skill_position_check(A.uid, A.skill_name, dest)
end
Events.RECIPES.call_spellbound_position_check = function(A, dest)
    return APSkills.call_spellbound_position_check(A.uid, A.card_name, dest)
end
Events.RECIPES.spell_position_check = function(A, dest)
    return Phases.spell_position_check(A.slot, dest, A.answers, A.per_slot, A.pk, A.tc)
end

---Prompt the player to pick a destination for a position-filter skill
---(e.g. Teleport). Enters skill_pick_position mode so the next drop of
---the activated unit's standee is consumed as the destination instead of
---triggering normal movement. Cancel returns to the main action prompt
---without spending AP (use_skill never runs until the drop confirms).
---@param uid string
---@param skill_name string
---@param def table Skill definition (only forwarded to its own re-raise)
---@param opts table|nil S405: a granted door (Teleport in a Last Wail grant) -- `on_pick(dest)` replaces the
--- action menu's Phases._action_skill, `on_cancel()` its return to the menu; nil: the action menu's door, as before.
function Phases._prompt_skill_position(uid, skill_name, def, opts)
    -- S50 W11: a malformed destination re-raises THIS picker through
    -- _bounded_reraise, so the raise joins the consecutive-streak protocol.
    _note_prompt_raised("action_select_skill_position")
    Phases._action_mode = "skill_pick_position"
    Phases._pending_position_skill = { unit_id = uid, skill_name = skill_name }

    local unit = State.units[uid]
    local function back()
        if opts and opts.on_cancel then
            opts.on_cancel()
            return
        end
        Phases._prompt_action()
    end
    State.set_pending_decision({
        type = "action_select_skill_position",
        player_key = unit and unit.owner or State.active_player,
        context = {
            unit_id = uid,
            skill_name = skill_name,
            -- S92 (Stage 3a): the door's own checks as a pure probe --
            -- check(dest) -> ok, reason, the point the resolver would get.
            -- (S178 round 3: a named function, so the agent bridge's mirror makes the same probe)
            check = Events.named("skill_position_check", { uid = uid, skill_name = skill_name }),
        },
        -- S34 fix round [21], found by the twin comparison: the pair above is
        -- armed BEFORE the raise, and per state.lua's raise contract an
        -- unrenderable decision has its callback dropped -- so without this
        -- arm a refused render leaked skill_pick_position +
        -- _pending_position_skill and the bearer's next standee drop resolved
        -- a ghost. Same armor as the spell twin's on_refused; the teardown is
        -- the cancel arm's own (no AP was spent -- use_skill never ran).
        on_refused = function()
            Phases._action_mode = nil
            Phases._pending_position_skill = nil
            back()
        end,
        callback = function(choice)
            local function snap_back()
                -- Snap the standee back to its current position in case the
                -- player physically nudged it before cancelling.
                if unit and unit.guid and getObjectFromGUID then
                    local obj = getObjectFromGUID(unit.guid)
                    if obj and unit.position then
                        Phases._snap_standee_to(obj, unit.position)
                    end
                end
            end
            if choice == "cancel" or not choice then
                Phases._action_mode = nil
                Phases._pending_position_skill = nil
                snap_back()
                back()
                return
            end
            if type(choice) == "table" and choice.destination then
                -- S92 (Stage 3a): the four checks below live in ONE pure
                -- read, Phases._skill_position_status, which context.check
                -- also answers through -- so a probe and this door agree by
                -- construction. Each refusal keeps its own arm, line and
                -- re-arm, unchanged:
                -- (1) Shape: three FINITE numbers (Movement.finite_xyz,
                -- keyed when .x is set, else an array). `{}` used to throw in
                -- the resolver after the 2 AP were spent (a G1 freeze); a TTS
                -- drop (main.lua _handle_action_unit_drop: `{ pos.x, pos.y,
                -- pos.z }` from getPosition) is always finite, so only a
                -- composed answer is counted here. Fails CLOSED when the
                -- helper is missing.
                -- (2) Base overlap, as a move gets it (_apply_move_clamps)
                -- but WITHOUT the speed clamps: Teleport has no range. A
                -- shallow overlap is nudged rim-to-rim; a drop too deep to
                -- nudge would stack the bases, so it is refused -- re-armed
                -- WITHOUT counting (neither counts nor clears the streak): a
                -- human's drag lands here and must never forfeit, and nothing
                -- has been spent yet.
                -- (3) S62 (CA-17, review lenses B + C): first the G29 pull --
                -- a drop overhanging the edge by at most the autocorrect
                -- tolerance is pulled onto the battlefield, as the move / shift
                -- / charge doors do -- then ROOM for the base: fully on the
                -- battlefield, no tall / short region (the nudge above
                -- handled models). Judged HERE, before anything is spent,
                -- because use_skill resolves the skill's provoked free hits
                -- BEFORE its resolver: a refusal from Movement.teleport_unit
                -- alone would land after the caster had already been hit, and
                -- every retry would be hit again. Same arm as "would stack":
                -- the reason, the standee home, re-armed without counting -- the
                -- owner re-picks (§14.5 Place, the S62 choice).
                -- (4) S76 Q1: the skill's own reach -- Overrun's SPD and path,
                -- Relocate's 12in -- judged HERE for the same reason as (3):
                -- Relocate's free hits resolve inside use_skill before its
                -- resolver. A drop a hair past the limit is pulled onto it; a
                -- refusal takes the same re-arm, nothing spent.
                local status, dest, why, was_nudged, was_pulled =
                    Phases._skill_position_status(uid, skill_name, choice.destination)
                if status == "shape" then
                    if
                        _bounded_reraise(
                            "action_select_skill_position",
                            choice,
                            _safe_scalar(skill_name) .. ": destination: not a position {x, y, z}"
                        )
                    then
                        Phases._prompt_skill_position(uid, skill_name, def, opts)
                        return
                    end
                    -- Give-up: the cancel teardown -- nothing was spent and the
                    -- activation continues, so no give-up signal.
                    if printToAll then
                        printToAll(
                            "[decision] action_select_skill_position: still not a position after "
                                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                .. " re-prompts ("
                                .. _safe_scalar(skill_name)
                                .. ") — returning to the action prompt.",
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                    Phases._action_mode = nil
                    Phases._pending_position_skill = nil
                    snap_back()
                    back()
                    return
                end
                if status == "stack" then
                    if printToAll then
                        printToAll(
                            _safe_scalar(skill_name) .. ": that spot would stack on another unit — drop again.",
                            REFUSAL_AMBER
                        )
                    end
                    snap_back()
                    _reraise_pending = "action_select_skill_position"
                    Phases._prompt_skill_position(uid, skill_name, def, opts)
                    return
                end
                if was_nudged and printToAll then
                    printToAll("Teleport nudged to avoid base overlap", { r = 0.7, g = 0.9, b = 1 })
                end
                if was_pulled and printToAll then
                    printToAll("Teleport pulled onto the battlefield", { r = 0.7, g = 0.9, b = 1 })
                end
                if status == "room" or status == "reach" then
                    if printToAll then
                        -- S321 (triage8 T8-L-E5): a point refused for room names the nearest one the same
                        -- check takes (Phases.skill_position_nearest).
                        local near = (status == "room")
                                and Phases.skill_position_nearest(uid, skill_name, choice.destination)
                            or nil
                        local hint = near and string.format(" (nearest legal point about %.1f,%.1f)", near[1], near[3])
                            or ""
                        printToAll(
                            _safe_scalar(skill_name) .. ": " .. tostring(why) .. hint .. " — drop again.",
                            REFUSAL_AMBER
                        )
                    end
                    snap_back()
                    _reraise_pending = "action_select_skill_position"
                    Phases._prompt_skill_position(uid, skill_name, def, opts)
                    return
                end
                Phases._action_mode = nil
                Phases._pending_position_skill = nil
                if opts and opts.on_pick then
                    opts.on_pick(dest)
                    return
                end
                Phases._action_skill(uid, skill_name, { dest })
                return
            end
            Phases._action_mode = nil
            Phases._pending_position_skill = nil
            back()
        end,
    })
end

---Compute the list of recallable spells in a player's discard. Filters
---out non-spell cards, out-of-rank spells and (S28 A2) reaction-only
---swifts, per Spell Recall rules.
---Each entry carries `has_target` so the UI can disable spells that
---would need a follow-up target picker (v2 — not yet wired).
---@param player_key string
---@return table[] Array of {name, has_target}
-- Spell Recall card text (docs/architecture/card_effects_tier_c.md:52):
-- "Play basic/elite spell from ANY discard". Enumerate both players'
-- discards so the player can recall a spell from the opponent's pile too;
-- each entry carries from_player so the resolver knows which player's
-- discard/banish lists to mutate. De-dup is scoped per-player (the same
-- spell name in both discards stays as two distinct entries).
local function _valid_discard_spells(_unused_bearer_owner)
    local result = {}
    local function gather(pk)
        local seen = {}
        local discard = State.players[pk] and State.players[pk].discard or {}
        for _, card_name in ipairs(discard) do
            if not seen[card_name] then
                local card = CARD_DB and CARD_DB[card_name]
                -- Rank filter: card text "Play basic/elite spell from any
                -- discard". Mirror Spell Plunder's explicit allow-list
                -- (lua/effects/spells.lua:2088) — champion/legendary/seeker
                -- ranks are out.
                -- S28 A2: reaction-only swifts are out. Ward of Valcaris waits
                -- on damage_about_to_be_dealt, Shifting Winds on
                -- attack_declared; replaying one out of a discard on your own
                -- turn has nothing to react to, and Curse of Lethargy /
                -- Dreadheart's Presence would land their debuff on the
                -- CASTER's own activation. `is_reaction_only` reads
                -- Spells.DEFINITIONS[*].timing.window and treats `any_time`
                -- and a missing timing table as proactive. The resolver
                -- refuses them too (effects/skills.lua) -- this filter is the
                -- seat's half, not the rule.
                if
                    card
                    and (card.card_type == "channel" or card.card_type == "swift")
                    and (card.rank == "basic" or card.rank == "elite")
                    and not (SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(card_name))
                then
                    -- The S28 A2 carry-over ("multi-target spells arrive with
                    -- a short array under recall and bail") is CLOSED. The
                    -- recall door routes a def's `target_slots` through
                    -- Phases._walk_target_slots (S30 A2a,
                    -- _prompt_recall_spell_target below), so the multi-step
                    -- picker it booked for "a later session" shipped -- and
                    -- both cards it named by name now carry slots:
                    -- return_defeated (Death Undone) walks its card_name slot
                    -- since S31 Stage B, and sacrifice_heal (Somber Surrender)
                    -- walks {source, beneficiary, amount} as of S34 Stage G.
                    -- What remains true: a recallable def that declares
                    -- NEITHER target_slots nor target_filter while its
                    -- resolver reads targets is listed as targetless here and
                    -- still bails at full price -- the shape is closed per
                    -- card by giving the def its slots, not by this listing.
                    local has_target = false
                    local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
                    -- S30 A5 / S34: `target_slots` is a target shape too, and
                    -- the `def.target_slots` arm below is now LOAD-BEARING,
                    -- not forward-proofing -- Telekinesis (S34) is the first
                    -- slots-only def (no target_filter sugar), so that arm is
                    -- what lists a recalled Telekinesis as needing targets.
                    -- Deleting it as dead code would route the recall straight
                    -- into _action_skill with an empty target array: a
                    -- full-price, zero-effect recall with nothing printed.
                    -- (Rush of Salvation is slots-only too, but
                    -- is_reaction_only above already keeps it off this list.)
                    if def and (def.target_slots or def.target_filter) then
                        has_target = true
                    end
                    table.insert(result, { name = card_name, has_target = has_target, from_player = pk })
                    seen[card_name] = true
                end
            end
        end
    end
    gather("player1")
    gather("player2")
    return result
end
-- faults of runs 10-11 (item 15): the same list, read by the agent view (AB: Spell Recall's menu row says how many)
Phases._valid_discard_spells = _valid_discard_spells

---Prompt the player to pick a spell from their discard for a
---discard_spell-filter skill (e.g. Spell Recall). Lists recallable
---spells in the activated unit's owner's discard. Picking a no-target
---spell re-enters _action_skill with the chosen spell, which routes
---through APSkills.use_skill (spends AP, fires the spell). Picking a
---spell that needs a target re-prompts (v1 limitation — multi-target
---spell-recall chain is the v2 carry-over). Cancel returns to action
---without spending AP.
---@param uid string
---@param skill_name string
---@param _def table Skill definition (unused; kept for signature parity)
function Phases._prompt_skill_discard_spell(uid, skill_name, _def, door)
    -- S288: `door` (optional) -- the granted-AP door (Entrap the Mind + Ring of Time, December 2026 FAQ p44):
    -- `door.on_pick(targets)` instead of Phases._action_skill, `door.on_cancel()` instead of the action menu.
    local function back()
        if door then
            door.on_cancel()
        else
            Phases._prompt_action()
        end
    end
    local unit = State.units[uid]
    local owner = unit and unit.owner or State.active_player
    local valid_spells = _valid_discard_spells(owner)

    if #valid_spells == 0 then
        if printToAll then
            printToAll("No recallable spells in discard for " .. skill_name .. ".", REFUSAL_AMBER)
        end
        back()
        return
    end

    Phases._action_mode = "skill_pick_discard_spell"
    Phases._pending_discard_spell_skill = { unit_id = uid, skill_name = skill_name }

    local function open_picker()
        -- S50 W12: the non-member branch below re-raises through
        -- _bounded_reraise; noting every raise keeps the streak consecutive.
        _note_prompt_raised("action_select_skill_discard_spell")
        State.set_pending_decision({
            type = "action_select_skill_discard_spell",
            player_key = owner,
            context = {
                unit_id = uid,
                skill_name = skill_name,
                valid_spells = valid_spells,
            },
            callback = function(choice)
                if choice == "cancel" or not choice or (type(choice) == "table" and choice.choice == "cancel") then
                    Phases._action_mode = nil
                    Phases._pending_discard_spell_skill = nil
                    back()
                    return
                end
                if type(choice) == "table" and choice.choice then
                    local spell_name = choice.choice
                    -- Resolve which discard the choice came from. The picker
                    -- enumerates both players, so the click handler should
                    -- pass from_player in the choice; fall back to the
                    -- bearer's owner only if the slot didn't carry one.
                    local from_player = choice.from_player
                    local entry
                    for _, e in ipairs(valid_spells) do
                        if e.name == spell_name and (not from_player or e.from_player == from_player) then
                            entry = e
                            break
                        end
                    end
                    if not entry then
                        -- S50 W12: this used to re-open the picker silently and
                        -- without bound (measured: stopped only by the
                        -- test-only depth cap). A seat only clicks a listed
                        -- entry (ui.lua resolves { choice, from_player } from
                        -- the painted valid_spells), so only a composed answer
                        -- lands here.
                        if
                            _bounded_reraise(
                                "action_select_skill_discard_spell",
                                choice,
                                _safe_scalar(skill_name) .. ": not a recallable spell"
                            )
                        then
                            open_picker()
                            return
                        end
                        -- Give-up: the cancel teardown. Nothing was spent and
                        -- the activation continues: no give-up signal.
                        if printToAll then
                            printToAll(
                                "[decision] action_select_skill_discard_spell: still not a recallable spell after "
                                    .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                    .. " re-prompts — returning to the action prompt.",
                                { r = 1, g = 0.3, b = 0.3 }
                            )
                        end
                        Phases._action_mode = nil
                        Phases._pending_discard_spell_skill = nil
                        back()
                        return
                    end
                    if entry.has_target then
                        -- v2: chain a target picker. Picker mode + pending
                        -- state stays set; _prompt_recall_spell_target takes
                        -- ownership and clears them when the target picker
                        -- resolves (or cancels).
                        Phases._prompt_recall_spell_target(uid, skill_name, spell_name, entry.from_player, door)
                        return
                    end
                    -- No-target spell. Clear mode then resolve. Targets
                    -- pass the spell name and the discard owner — the engine
                    -- resolver moves THAT player's discard→banish but plays
                    -- the spell from the bearer's perspective.
                    Phases._action_mode = nil
                    Phases._pending_discard_spell_skill = nil
                    if door then
                        door.on_pick({ spell_name, entry.from_player })
                    else
                        Phases._action_skill(uid, skill_name, { spell_name, entry.from_player })
                    end
                    return
                end
                Phases._action_mode = nil
                Phases._pending_discard_spell_skill = nil
                back()
            end,
        })
    end
    open_picker()
end

---Chain a target picker after the discard picker for a recalled spell whose
---definition declares a target shape — `target_slots` OR the one-slot
---`target_filter` sugar. S30 A2a: the slots spec WINS where a def carries both
---(every migrated def keeps target_filter, so the order of those two tests is
---what decides whether a recalled Shatter destroys the item its printed text
---destroys), and the header saying "target_filter" alone predates that.
---
---Targets are gathered from the BEARER's perspective (the caster) — Healing
---Light recalled by player1 heals player1's allies even if the card came from
---player2's discard.
---
---On resolve, re-enters _action_skill with
---targets = {spell_name, from_player, <answers>} so the resolver banishes the
---card from the discard owner's pile but plays the spell as the caster.
---`<answers>` is the walk's FLATTENED positional array (for Shatter,
---{"e1", "Scout's Boots"}) on the slots path, and the single-element
---{target_id} on the sugar path — `_skill_resolvers["spell_recall"]` reads it
---as `targets[3]` and hands it to the spell resolver whole, so both shapes drop
---in with no reshaping.
---@param uid string Bearer (caster) unit_id
---@param skill_name string e.g. "Spell Recall"
---@param spell_name string Recalled spell whose target picker we're opening
---@param from_player string Discard owner the spell came from
function Phases._prompt_recall_spell_target(uid, skill_name, spell_name, from_player, door)
    -- S288: `door` as in Phases._prompt_skill_discard_spell (the granted-AP door).
    local function back()
        if door then
            door.on_cancel()
        else
            Phases._prompt_action()
        end
    end
    local function go(targets)
        if door then
            door.on_pick(targets)
        else
            Phases._action_skill(uid, skill_name, targets)
        end
    end
    -- S50 W14: the sugar-path picker below re-raises THIS function through
    -- _bounded_reraise -- noted at the TOP, before the early returns. (The
    -- slots path's own raise, Phases._prompt_spell_target, notes itself too.)
    _note_prompt_raised("action_select_spell_target")
    local unit = State.units[uid]
    local caster_pk = unit and unit.owner or State.active_player
    local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[spell_name]
    -- S30 A2a: `target_slots` counts as "needs a target" here, matching
    -- _valid_discard_spells' has_target. Reaching this with neither is still the
    -- defensive bail.
    if not def or not (def.target_slots or def.target_filter) then
        -- Shouldn't happen — entry.has_target was true means def declared a
        -- target shape. Defensive: bail back to the action prompt.
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
        back()
        return
    end

    -- This function OWNS the picker-mode teardown: _prompt_skill_discard_spell
    -- deliberately leaves _action_mode / _pending_discard_spell_skill set when
    -- it chains here, and every exit below has to clear them.
    local function release_picker_mode()
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
    end

    -- S30 A2a: an ordered multi-slot spec wins over the one-slot sugar, exactly
    -- as in Phases._action_spell. Before this, a RECALLED Shatter walked no
    -- slots at all: it dealt its 2 damage and silently kept the target's item,
    -- while the same card cast normally destroyed it.
    --
    -- The flat answers array drops straight into targets[3] with no reshaping —
    -- `_skill_resolvers["spell_recall"]` reads `local spell_targets =
    -- targets[3] or {}` (effects/skills.lua) and hands it to the spell resolver
    -- whole, which is the same positional array the walk composes.
    --
    -- ⚠️ DELIBERATE, DOCUMENTED DIVERGENCE from the target_filter path below.
    -- That path re-opens the DISCARD picker ("choose a different spell") when
    -- the recalled spell has no legal target. The walk cannot distinguish "no
    -- candidates" from "the player cancelled" at the opts boundary — both
    -- arrive as on_cancel — and re-opening the discard picker on a DELIBERATE
    -- cancel would trap the seat in a loop it could not leave. So the slot path
    -- returns to the action prompt instead; the walk still PRINTS "No valid
    -- targets for <card>", nothing has been spent (the AP is charged only when
    -- _action_skill runs), and the player can simply pick Spell Recall again.
    if def.target_slots then
        Phases._walk_target_slots(caster_pk, spell_name, def, {
            -- S140 fix round (M-1): the recalled card is in a DISCARD pile.
            cast_from_hand = false,
            on_targets = function(answers)
                -- S30 fix round F3. _walk_target_slots' own empty-answers guard
                -- is scoped to its DEFAULT branch (`if not opts.on_targets and
                -- #answers == 0`), deliberately: for four of the five routed
                -- doors an empty array is the same call they already make for a
                -- targetless def, so refusing it there would break them.
                --
                -- SPELL RECALL IS THE EXCEPTION, and it is the dangerous one.
                -- This on_targets goes to Phases._action_skill, and
                -- `_skill_resolvers["spell_recall"]` (effects/skills.lua) reads
                -- `targets[3]` only AFTER it has already table.remove'd the card
                -- from the discard and fired on_spell_played -- its own comment
                -- warns that anything reaching `valid = false` below that remove
                -- leaves "a card that has left the discard and was never played
                -- -- gone from the game entirely".
                --
                -- Latent today: both shipped slotted defs have a MANDATORY
                -- leading slot, so the walk aborts rather than accepting {}. It
                -- goes live the first time an author marks a LEADING slot
                -- `optional`, which finish()'s own comment calls the documented
                -- pattern for the remaining spells. Nothing has been spent at
                -- this point (the AP is charged inside _action_skill), so the
                -- card stays in the discard and the seat simply gets its prompt
                -- back.
                -- S273: a walk stopped in front of a committing slot hands over a
                -- short (possibly empty) array; the recall resumes it once the 2 AP
                -- are spent and the card has left the discard (the resolver).
                if (not answers or #answers == 0) and not Phases.has_deferred_walk(answers) then
                    if printToAll then
                        printToAll("Nothing to target for recalled " .. tostring(spell_name) .. ".", REFUSAL_AMBER)
                    end
                    release_picker_mode()
                    back()
                    return
                end
                release_picker_mode()
                go({ spell_name, from_player, answers })
            end,
            on_cancel = function()
                release_picker_mode()
                back()
            end,
            -- ⚠️ DELIBERATELY REDUNDANT, AND DELIBERATELY UNFENCED. Measured by
            -- the S30 independent verifier: deleting this key changes nothing
            -- observable, because `abort_refused` falls through to `abort(nil)`
            -- when `opts.on_refused` is absent, and `abort(nil)` runs
            -- `opts.on_cancel` -- which is byte-identical to this body. No test
            -- can go red on its removal, so no test pretends to guard it. That
            -- is the honest state, and it is recorded here rather than defended
            -- by a guard that could not fail: a guard that cannot go red reads
            -- as coverage and is worse than none.
            --
            -- It is kept because the two teardowns are only *currently* the
            -- same. The moment this door's cancel diverges from its refusal --
            -- as Chaotic Impulse's already has, where cancel puts the revealed
            -- card back on the deck and refusal must not -- this key becomes
            -- load-bearing and fenceable, and its absence would be a silent
            -- behaviour change rather than a no-op. Do not delete it as dead
            -- code; it is a pinned contract, not an accident.
            on_refused = function()
                release_picker_mode()
                back()
            end,
        })
        return
    end

    -- S30 W3. Both of the next two calls touch live TTS userdata --
    -- _get_valid_spell_targets walks standees and engagement,
    -- show_spell_target_buttons paints HUD buttons on real objects -- and both
    -- ran BARE here, while Phases._prompt_spell_target pcall-wraps the identical
    -- pair precisely because the documented CLR/NRE class on stale userdata
    -- bypasses an unguarded call. This door is only ever entered from inside a
    -- decision callback, so a throw is swallowed by resolve_decision's pcall and
    -- the seat is left with the discard picker already cleared and nothing
    -- raised: a silent freeze with nothing printed. Guarded so
    -- set_pending_decision is ALWAYS reached.
    local ok_targets, valid_targets = pcall(Phases._get_valid_spell_targets, caster_pk, def)
    if not ok_targets then
        -- Deliberately NOT folded into the zero-length branch below. That one
        -- re-opens the discard picker saying "choose a different spell", which
        -- would be a lie about a transient fault -- the same
        -- fault-indistinguishable-from-empty trap _walk_target_slots' header
        -- warns about. Hand the seat back instead.
        if printToAll then
            printToAll("Could not compute targets for recalled " .. spell_name .. ".", REFUSAL_AMBER)
        end
        release_picker_mode()
        back()
        return
    end
    if #valid_targets == 0 then
        if printToAll then
            printToAll(
                "No valid targets for recalled " .. spell_name .. " — choose a different spell.",
                REFUSAL_AMBER
            )
        end
        -- Re-open the discard picker.
        Phases._prompt_skill_discard_spell(uid, skill_name, nil, door)
        return
    end

    if Bridge and Bridge.show_spell_target_buttons then
        pcall(Bridge.show_spell_target_buttons, valid_targets)
    end

    -- S31 review F6: `def.max_targets or 1` is 0-truthy, so a def authoring a
    -- literal 0 put a 0 in the picker's context. Every consumer of
    -- context.max_targets reads `<= 1` / `> 1`, so that behaved exactly like a
    -- 1 -- this clamp makes the equivalence explicit rather than accidental,
    -- and it is the same shape the slot walk applies to its own `want`.
    -- ⚠️ It does NOT protect the RESOLVERS: they read def.max_targets off the
    -- def, and effects/spells.lua's multi_damage turns a 0 into "damage
    -- nobody". See the note in Phases._walk_target_slots' unit branch.
    local picker_max = def.max_targets
    if type(picker_max) ~= "number" or picker_max < 1 then
        picker_max = 1
    end

    State.set_pending_decision({
        type = "action_select_spell_target",
        player_key = caster_pk,
        -- S30 W2. The slots branch above got an on_refused; this one had none,
        -- and it is the older of the two. A refused render fired nothing at all:
        -- MEASURED on the real chain (action prompt -> skill -> discard picker
        -- -> here), State.pending_decision is left nil -- the displaced
        -- action_choose_action is NOT restored by the refusal drain -- and
        -- _action_mode stays "skill_pick_discard_spell", so even a player who
        -- recovers routes their next drag into a sub-flow that no longer exists.
        on_refused = function()
            release_picker_mode()
            back()
        end,
        context = {
            card_name = spell_name,
            valid_targets = valid_targets,
            max_targets = picker_max,
            selected = {},
            -- recall_* tags let any specific HUD/diagnostics know this is
            -- a recall sub-flow, but the existing _show_action_select_spell_target
            -- handler doesn't need them to render correctly.
            recall_skill = skill_name,
            recall_spell = spell_name,
            recall_from_player = from_player,
            recall_unit_id = uid,
        },
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            if choice == "cancel" then
                Phases._action_mode = nil
                Phases._pending_discard_spell_skill = nil
                back()
                return
            end
            -- S29: this used to read choice.targets[1] and DISCARD the tail,
            -- then re-wrap the survivor as a one-element array below. The
            -- picker is correct -- max_targets comes from the def
            -- (phases.lua:2506) -- so for a recalled Twin Flames the player
            -- really does click two enemies, watches the HUD count "2/2
            -- selected", and one of them silently never burns. No print, no
            -- log line. The normal cast path had it right all along
            -- (phases.lua, _prompt_spell_target's callback passes
            -- choice.targets through whole); this is the same two lines.
            -- S50 W14: the forward is checked against THIS picker's own
            -- valid_targets / max_targets (membership, count, distinctness --
            -- the seat's clicks are painted and de-duplicated, see
            -- Phases._prompt_spell_target), and the checked DENSE copy is what
            -- goes on. `picked` nil with no reason keeps the old meaning:
            -- nothing picked -> the cancel teardown.
            local picked, why = Phases._skill_answer_refusal({
                valid_targets = valid_targets,
                max_targets = picker_max,
                min_targets = 1,
                distinct = true,
            }, choice)
            if why then
                if _bounded_reraise("action_select_spell_target", choice, _safe_scalar(spell_name) .. ": " .. why) then
                    Phases._prompt_recall_spell_target(uid, skill_name, spell_name, from_player, door)
                    return
                end
                if printToAll then
                    printToAll(
                        "[decision] action_select_spell_target: still refused after "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                            .. " re-prompts (recalled "
                            .. _safe_scalar(spell_name)
                            .. ") — returning to the action prompt.",
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
                picked = nil
            end
            if not picked or not picked[1] then
                Phases._action_mode = nil
                Phases._pending_discard_spell_skill = nil
                back()
                return
            end
            Phases._action_mode = nil
            Phases._pending_discard_spell_skill = nil
            go({ spell_name, from_player, picked })
        end,
    })
end

-- =========================================================
-- Reforge picker chain (Phase 2H-46)
-- =========================================================

---List attachment cards in `pk`'s discard pile, returning entries shaped
---for the existing discard-pick panel. Filters to attachments per
---Reforge's "item from discard" wording (lua/effects/skills.lua:960).
---De-dups by name; from_player is always `pk` because Reforge — unlike
---Spell Recall — only browses the caster's own discard.
---
---S56 / CA-38 (G24): a DEAD item (every skill without engine code) is never
---painted -- the spell precedent, where an unimplemented card is simply not
---offered. The resolver (`_skill_resolvers["reforge"]`) refuses it by name too,
---for the scripted door that walks no picker.
---@param pk string Caster owner key
---@return table[] {name, has_target=false, from_player=pk}
function Phases._valid_discard_attachments(pk)
    local out = {}
    local seen = {}
    local discard = State.players[pk] and State.players[pk].discard or {}
    for _, card_name in ipairs(discard) do
        if not seen[card_name] then
            local card = CARD_DB and CARD_DB[card_name]
            if card and card.card_type == "attachment" and not _dead_attachment(card_name) then
                table.insert(out, { name = card_name, has_target = false, from_player = pk })
                seen[card_name] = true
            end
        end
    end
    return out
end

---Reforge target list: equippable own-side allies within Reforge's range
---(default 6", from the skill def). Filters mirror _get_equip_targets
---(own + unengaged + slot-allows + rank-allows) plus an explicit caster-
---to-target range check. "Ally within X"" in Malediction includes self
---unless the card text reads "OTHER allies" — so the caster is a valid
---target (live-confirmed 2026-05-22: Auric Evenhand with Man-at-Arms
---used Reforge to equip Feral Gauntlets onto themselves as their 2nd
---item).
---@param caster_id string
---@param item_name string Attachment card name from CARD_DB
---@param range_inches number|nil Defaults to 6
---@return table[] Array of {unit_id, card_name, attack_type = "reforge"}
function Phases._get_reforge_targets(caster_id, item_name, range_inches)
    local out = {}
    for _, row in ipairs(Phases.reforge_targets_verdict(caster_id, item_name, range_inches)) do
        if row.status == "ok" then
            table.insert(out, { unit_id = row.unit_id, card_name = row.card_name, attack_type = "reforge" })
        end
    end
    return out
end

---S240 (equip aid): Phases.equip_targets_verdict's rows for Reforge -- its
---"ok" rows are exactly Phases._get_reforge_targets' list (built on this). Two
---more reasons on top of the equip ones: out of Reforge's range of the caster,
---and an item above the caster's rank.
---@param caster_id string
---@param item_name string
---@param range_inches number|nil Defaults to 6
---@return table[] rows {unit_id, card_name, status, reason?, blocker_id?}
function Phases.reforge_targets_verdict(caster_id, item_name, range_inches)
    range_inches = range_inches or 6
    local caster = State.units[caster_id]
    if not caster then
        return {}
    end
    local item_card = CARD_DB and CARD_DB[item_name]
    local item_rank = item_card and _EQUIP_RANK_ORDER[item_card.rank]
    local caster_name = tostring(caster.card_name or caster_id)
    local range_text = (range_inches == math.floor(range_inches)) and tostring(math.floor(range_inches))
        or tostring(range_inches)
    -- No opts.deploy_phase (D6). Reforge is an ACTION-phase skill, and
    -- `deployed_this_round` is still true for everything deployed this round —
    -- passing the flag here would let Reforge equip engaged units, which the
    -- FAQ allows only for an attachment played during the deploy phase itself.
    local base = Phases.equip_targets_verdict(caster.owner, item_name)
    local out = {}
    for _, entry in ipairs(base) do
        local row = {
            unit_id = entry.unit_id,
            card_name = entry.card_name,
            status = entry.status,
            reason = entry.reason,
            blocker_id = entry.blocker_id,
        }
        table.insert(out, row)
        local within = row.status == "ok"
            and Movement
            and Movement.is_within
            and Movement.is_within(caster_id, entry.unit_id, range_inches)
        if row.status == "ok" and not within then
            row.status = "blocked"
            row.reason = "more than " .. range_text .. '" from ' .. caster_name
        elseif row.status == "ok" then
            -- Reforge's rank rule (skills.lua:967): item_rank ≤ unit_rank.
            -- Only enforced when BOTH cards map into Config.RANK_ORDER — a
            -- missing or unrecognised rank skips the check (the shape the
            -- legendary-seeker fix demanded). Since the S35 rank truthing
            -- no Unique row is rank-less any more: Herald of Salvation —
            -- once this comment's "unranked entries accept any item"
            -- example — carries rank "unique" (RANK_ORDER 3), so a
            -- unique-rank item now refuses basic/elite bearers and accepts
            -- Herald. That flip is the gate working as written (session
            -- owner's ruling, S35 fix round; boundary pinned in
            -- spec/s35_reforge_rank_boundary_spec.lua).
            -- S164 (delegated ruling 31; July 2026 FAQ REFORGE: "Does this ability consider the rank of the unit
            -- using this ability or the one equipping the item ...? A: The unit using this ability."): the rank
            -- compared is the CASTER's, never the equip target's (the card: "an item of this unit's rank or lower")
            local caster_card = CARD_DB and CARD_DB[caster.card_name]
            local unit_rank = caster_card and _EQUIP_RANK_ORDER[caster_card.rank]
            local allow = true
            if item_rank and unit_rank then
                allow = unit_rank >= item_rank
            end
            if not allow then
                row.status = "blocked"
                row.reason = tostring(item_name) .. " is above " .. caster_name .. "'s rank"
            end
        end
    end
    return out
end

---Prompt the player to pick an item from the caster's discard pile
---(Reforge step 1). Re-uses the discard-pick panel built for Spell
---Recall. Cancel returns to the action prompt without spending AP.
---Auto-skip if the discard contains zero attachments — surfacing an
---empty picker is dead UX (mirrors §51's auto-skip).
---@param uid string Caster unit_id
---@param skill_name string "Reforge"
---@param def table Skill definition (kept for signature parity with the
---other _prompt_skill_* helpers; range is read from def at the target step)
function Phases._prompt_skill_reforge_item(uid, skill_name, def)
    local unit = State.units[uid]
    local owner = unit and unit.owner or State.active_player
    local entries = Phases._valid_discard_attachments(owner)
    -- S292 fix round (A36): Reforge -- "Choose an item of this unit's rank or
    -- lower from your discard pile. Play and equip it to an ally you own within
    -- 6 inches". An item no ally can bear (Phases._get_reforge_targets: range,
    -- the caster's rank, the equip rules) is not offered; the target step's
    -- "choose a different item" loop stays as the backstop.
    local all_count = #entries
    do
        local range = (def and def.range)
            or (APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[skill_name] or {}).range
            or 6
        local bearable = {}
        for _, e in ipairs(entries) do
            local ok_t, ts = pcall(Phases._get_reforge_targets, uid, e.name, range)
            if not ok_t or (type(ts) == "table" and #ts > 0) then
                bearable[#bearable + 1] = e
            end
        end
        entries = bearable
    end
    if #entries == 0 and all_count > 0 then
        if printToAll then
            printToAll(
                "No item in the discard can be equipped by "
                    .. skill_name
                    .. ": none is of "
                    .. tostring(unit and unit.card_name or uid)
                    .. "'s rank or lower with an ally within range that can bear it.",
                REFUSAL_AMBER
            )
        end
        Phases._prompt_action()
        return
    end
    if #entries == 0 then
        if printToAll then
            -- S56 / CA-38 (G24): the picker prunes DEAD attachments, so an
            -- empty list over a discard that does hold attachments must say
            -- that, not "no attachments" -- a seat looking at the pile would
            -- call that a lie.
            local dead_only = false
            for _, card_name in ipairs(State.players[owner] and State.players[owner].discard or {}) do
                local card = CARD_DB and CARD_DB[card_name]
                if card and card.card_type == "attachment" then
                    dead_only = true
                    break
                end
            end
            if dead_only then
                printToAll(
                    "No usable attachments in discard for "
                        .. skill_name
                        .. ": every attachment there is "
                        .. UNIMPLEMENTED_REASON
                        .. ".",
                    REFUSAL_AMBER
                )
            else
                printToAll("No attachments in discard for " .. skill_name .. ".", REFUSAL_AMBER)
            end
        end
        Phases._prompt_action()
        return
    end

    Phases._action_mode = "skill_pick_reforge_item"
    Phases._pending_reforge_skill = { unit_id = uid, skill_name = skill_name, def = def }

    State.set_pending_decision({
        type = "action_select_skill_reforge_item",
        player_key = owner,
        context = {
            unit_id = uid,
            skill_name = skill_name,
            valid_items = entries,
        },
        callback = function(choice)
            if choice == "cancel" or not choice or (type(choice) == "table" and choice.choice == "cancel") then
                Phases._action_mode = nil
                Phases._pending_reforge_skill = nil
                Phases._prompt_action()
                return
            end
            if type(choice) == "table" and choice.choice then
                local item_name = choice.choice
                -- Validate the chosen item is still in our discard (paranoia —
                -- nothing else mutates discard mid-prompt today, but the
                -- guard keeps the chain robust).
                local still_valid = false
                for _, e in ipairs(entries) do
                    if e.name == item_name then
                        still_valid = true
                        break
                    end
                end
                if not still_valid then
                    Phases._action_mode = nil
                    Phases._pending_reforge_skill = nil
                    Phases._prompt_action()
                    return
                end
                Phases._prompt_skill_reforge_target(uid, skill_name, item_name)
                return
            end
            Phases._action_mode = nil
            Phases._pending_reforge_skill = nil
            Phases._prompt_action()
        end,
    })
end

---Reforge step 2: pick an ally target within range. Paints attack-target
---buttons on valid allies (own + unengaged + slot-allowing + rank-OK +
---within 6" of caster). On a target click, main.lua's onUnitTargetClick
---shows the equip-confirm dialog WITHOUT resolving this decision (the
---§51 pattern — resolving early clears pending_decision and freezes
---the confirm dialog). On confirm, UI_Decision.resolve_equip_confirm
---fires with {target_id, confirmed=true} and we route through
---APSkills.use_skill, then call Bridge to dock the physical card.
---@param uid string Caster unit_id
---@param skill_name string "Reforge"
---@param item_name string Attachment picked at step 1
function Phases._prompt_skill_reforge_target(uid, skill_name, item_name)
    -- S50 W13: an unoffered target re-raises THIS picker through
    -- _bounded_reraise -- at the TOP, before the early return.
    _note_prompt_raised("action_select_skill_reforge_target")
    local unit = State.units[uid]
    local owner = unit and unit.owner or State.active_player
    local def = APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[skill_name]
    local range = (def and def.range) or 6
    local valid_targets = Phases._get_reforge_targets(uid, item_name, range)
    if #valid_targets == 0 then
        if printToAll then
            printToAll("No valid targets to equip " .. item_name .. " — choose a different item.", REFUSAL_AMBER)
        end
        -- Re-open the item picker so the player can pick something else.
        Phases._prompt_skill_reforge_item(uid, skill_name, def or {})
        return
    end

    -- S240 (equip aid): the same rings and hover areas (S242) as the deploy
    -- equip picker, with Reforge's own reasons (range, rank).
    local aid_rows = Phases.equip_aid_rows(valid_targets, Phases.reforge_targets_verdict(uid, item_name, range))
    if Bridge and Bridge.show_equip_buttons then
        -- S242: the decision type and item, so a hover area's tooltip is its click's line.
        Bridge.show_equip_buttons(
            owner,
            valid_targets,
            aid_rows,
            "reforge",
            "action_select_skill_reforge_target",
            { item_name = item_name }
        )
    elseif Bridge and Bridge.show_attack_target_buttons then
        Bridge.show_attack_target_buttons(valid_targets, "reforge")
    end

    Phases._action_mode = "skill_pick_reforge_target"
    State.set_pending_decision({
        type = "action_select_skill_reforge_target",
        player_key = owner,
        context = {
            unit_id = uid,
            skill_name = skill_name,
            item_name = item_name,
            valid_targets = valid_targets,
            equip_aid = aid_rows,
        },
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            -- S240: the rings and an enemy's outline go with the prompt.
            if Bridge and Bridge.equip_aid_refresh then
                Bridge.equip_aid_refresh()
            end
            if choice == "cancel" or not choice then
                Phases._action_mode = nil
                Phases._pending_reforge_skill = nil
                -- Re-open the item picker so the player isn't stranded; they
                -- may want to try a different item.
                Phases._prompt_skill_reforge_item(uid, skill_name, def or {})
                return
            end
            local target_id
            if type(choice) == "table" and choice.target_id and choice.confirmed then
                target_id = choice.target_id
            end
            if not target_id then
                -- Confirm dialog said cancel (or the click didn't carry a
                -- confirmed payload). Re-open the item picker.
                Phases._action_mode = nil
                Phases._pending_reforge_skill = nil
                Phases._prompt_skill_reforge_item(uid, skill_name, def or {})
                return
            end
            -- S50 W13: the target must be one THIS picker offered. The seat
            -- can only confirm an offered one (main.lua onUnitTargetClick opens
            -- the equip-confirm dialog only for a valid_targets entry, and
            -- UI_Decision.resolve_equip_confirm sends that same uid back);
            -- the resolver checks owner, range and rank but not engagement or
            -- slots, so a composed answer could equip an ally the rules never
            -- offered.
            local offered = false
            for _, t in ipairs(valid_targets) do
                if type(t) == "table" and t.unit_id == target_id then
                    offered = true
                    break
                end
            end
            if not offered then
                if
                    _bounded_reraise(
                        "action_select_skill_reforge_target",
                        choice,
                        _safe_scalar(skill_name) .. ": not a valid target"
                    )
                then
                    Phases._prompt_skill_reforge_target(uid, skill_name, item_name)
                    return
                end
                -- Give-up: re-open the item picker exactly as cancel does.
                -- Nothing was spent; the activation continues (no signal).
                if printToAll then
                    printToAll(
                        "[decision] action_select_skill_reforge_target: still not a valid target after "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                            .. " re-prompts — re-opening the item picker.",
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
                Phases._action_mode = nil
                Phases._pending_reforge_skill = nil
                Phases._prompt_skill_reforge_item(uid, skill_name, def or {})
                return
            end
            Phases._action_mode = nil
            Phases._pending_reforge_skill = nil
            -- Was there a turn to lose? Read BEFORE the skill runs, because the
            -- hand-off below must fire on "the activation ended UNDER us" and
            -- not on "there was never one" -- the second is what a scripted
            -- caller outside an activation produces, and handing a seat over
            -- from there would advance a turn nobody was taking.
            local had_activation = State.current_activation ~= nil
            -- 🔴 CA-54's REAL TEST, captured before the skill runs (S44 fix
            -- round 3, review L2-queue-2). The gate below needs to know that an
            -- entry was APPENDED, and only a before/after COUNT can say that.
            -- Round 2 used the tail NAME alone, which is true whenever the
            -- target already wears a copy of this item in its last slot -- see
            -- the gate's own block for the reachable scenario that put the wrong
            -- card on the table.
            local before_target = State.units[target_id]
            local before_count = (before_target and before_target.attachments and #before_target.attachments) or 0
            -- Call APSkills.use_skill directly (not _action_skill) so we can
            -- wedge the Bridge move into the success branch.
            APSkills.use_skill(uid, skill_name, { item_name, target_id }, function(result)
                if UI_Engine and UI_Engine.update then
                    UI_Engine.update()
                end
                if result.valid then
                    if Bridge and Bridge.move_card_from_discard_to_attachment_slot then
                        -- 🔴 S27 C3. The dock hands back the GUID of the card it
                        -- just moved (bridge.lua's second return, added in Stage
                        -- B "so the caller can bind it to the attachment it just
                        -- equipped") and this is the ONLY caller. Dropping it
                        -- left every Reforged item unbound for the rest of the
                        -- game — and the deploy swap's physical loop SKIPS
                        -- unbound entries, so a swap between a bound item and a
                        -- Reforged one moves exactly ONE card. That reads as a
                        -- broken swap, not a broken Reforge, and it is reachable
                        -- with no special skills: Reforge in round 1's action
                        -- phase, swap in round 2's deploy phase.
                        --
                        -- The ordering is circular, which is why the binding
                        -- happens AFTER the equip instead of through
                        -- equip_attachment's third argument: the dock offset is
                        -- derived from #unit.attachments, so the equip has to
                        -- land first. The Reforge resolver in effects/skills.lua
                        -- therefore passes NO card_guid — since S43 / CA-50 it
                        -- is a four-argument call, but the fourth argument is
                        -- `{ reason = "play" }` and the GUID slot is still nil,
                        -- which is the part this binding depends on. The card
                        -- object is only identified by the scan inside the move.
                        --
                        -- 🔴 CA-54 (S44). `landed` GATES THE PHYSICAL MOVE, not
                        -- just the bind, and it is a COUNT test with a name
                        -- test, not a name test alone.
                        --
                        -- ⚠️ WHY THE COUNT (fix round 3, review L2-queue-2). The
                        -- first cut asked only `names[#names] == item_name` and
                        -- called that "an entry was appended". It is not: it is
                        -- also true when the target ALREADY wore a copy of this
                        -- item in its last slot and nothing was appended at all.
                        -- Reachable: a Man-at-Arms bearer (max_items = 2,
                        -- effects/registry.lua) already carrying a Horned Helmet,
                        -- a second Horned Helmet in the caster's discard, and the
                        -- caster killed by Reforge's pre-resolver free hit. The
                        -- name tail still matched, so the SECOND card flew out of
                        -- the discard to the target's dock while the engine still
                        -- listed it in the discard -- and its GUID was written
                        -- into the slot of the attachment that was ALREADY there,
                        -- which is exactly the S27 C3 stapling this block exists
                        -- to prevent. `#names > before_count` is what actually
                        -- establishes the append; the name tail stays as the
                        -- "and it is THIS item" half.
                        --
                        -- "The resolver said valid" does not prove an entry was
                        -- appended, and there are two ways it lies:
                        --
                        --   * THE CASTER DIED FIRST. Reforge carries
                        --     `provokes_retaliation` and `APSkills.use_skill`
                        --     fires that free hit BEFORE the resolver, so a
                        --     caster killed by it reports
                        --     `{ valid = true, cancelled = true }` from
                        --     effects/skills.lua with nothing equipped and the
                        --     item still in the discard.
                        --   * THE EQUIP WAS REFUSED. The Reforge resolver calls
                        --     equip_attachment and reports `valid = true`
                        --     without looking at the result, while equip refuses
                        --     on Clumsy and on a full slot -- neither of which
                        --     the resolver re-validates, and both of which can
                        --     arrive after the pickers were painted.
                        --
                        -- `not result.cancelled` alone would only cover the
                        -- first. On either path the move used to run anyway and
                        -- the card flew out of the discard to the living
                        -- TARGET's dock, with no attachment under it -- the item
                        -- reads as equipped at the table and is not, and the
                        -- next resync can delete it outright.
                        --
                        -- Binding is gated on the same test for the ORIGINAL S27
                        -- C3 reason: an unchecked bind staples this card's GUID
                        -- onto an attachment that was ALREADY there, whose own
                        -- card is somewhere else on the table, and the next
                        -- defeat or swap flies the wrong card across the board.
                        -- The name check also covers `#nil`: a unit with no
                        -- attachments list at all fails the comparison instead
                        -- of throwing.
                        --
                        -- `#tu.attachments` is the entry equip appended, and
                        -- nothing equips between APSkills.use_skill returning
                        -- and this line inside one callback.
                        local tu = State.units[target_id]
                        local names = tu and tu.attachments
                        local landed = (names and #names > before_count and names[#names] == item_name) and true
                            or false
                        if landed then
                            local ok_move, docked_guid =
                                Bridge.move_card_from_discard_to_attachment_slot(owner, item_name, target_id)
                            local can_bind = EffectRegistry and EffectRegistry.bind_attachment_guid
                            if ok_move and docked_guid and can_bind then
                                EffectRegistry.bind_attachment_guid(target_id, #names, docked_guid)
                            end
                        end
                    end
                    -- 🔴 S43 / CA-50 fix round 3, MEASURED LIVE (round 3, Auric
                    -- Evenhand reforging a Horned Helmet): the slot at this line
                    -- holds the DRAW PROMPT. `use_skill` above ran the Reforge
                    -- resolver, which equips with `reason = "play"`, and
                    -- Hammerhaft's Heritage promoted its prompt inline into a
                    -- slot `State.resolve_decision` had just cleared for this
                    -- callback. A plain re-prompt displaced it -- the live read
                    -- was `pending = action_choose_action`, `queue =
                    -- [hammerhafts_heritage_draw]`.
                    --
                    -- This sub-flow is a THIRD door onto the same defect: it
                    -- calls APSkills.use_skill directly (see the comment above)
                    -- rather than going through `_action_skill`, so converting
                    -- that tail did not cover it. The refusal arm below stays
                    -- plain -- a refused equip equipped nothing, so there is no
                    -- prompt of the seat's own to queue behind.
                    if State.current_activation then
                        Phases._prompt_action({ queue = true })
                    elseif had_activation then
                        -- 🔴 PRE-EXISTING FREEZE, found by fix round 4's walk of
                        -- "who hands off if Reforge's retaliation kills the
                        -- caster". ANSWER: nobody did. Reforge carries
                        -- `provokes_retaliation`, and APSkills.use_skill fires
                        -- that free hit BEFORE the resolver -- so a caster killed
                        -- by it reports `{ valid = true, cancelled = true }`,
                        -- lands in THIS branch with `current_activation` already
                        -- nil, and both arms of this callback are gated on it
                        -- with no else. Nothing was raised and neither seat could
                        -- act. (project_active_unit_defeated_handoff: defeating
                        -- the active unit clears current_activation and the UI
                        -- driver must hand off or the turn freezes -- exactly the
                        -- shape `_action_attack`'s tail already guards against.)
                        --
                        -- 🔴 S44 CORRECTS WHAT S43 WROTE HERE. The S43 comment
                        -- said `{ queue = true }` was deliberately omitted
                        -- "because the free hit precedes the resolver, so on this
                        -- path nothing was equipped and no draw prompt can be
                        -- live to wait for". That reasoning only looked at the
                        -- CASTER's seat. THE FREE HIT IS A KILL SITE: it is the
                        -- OPPONENT who makes the kill, so their Liastrum
                        -- Transmuter / Chaotic Impulse fires on `on_unit_defeated`
                        -- and free-casts Barter / Call to Arms, which equips with
                        -- `reason = "play"` and promotes THEIR Hammerhaft offer
                        -- inline. A plain hand-off then displaced a prompt the
                        -- opponent still owed an answer to. `defer_seat` (J-3)
                        -- already handles a live prompt whose seat IS the
                        -- incoming one: the badge flips immediately there, and
                        -- the picker queues behind the offer either way.
                        Phases._action_after_activation(owner, { queue = true })
                    end
                    return
                end
                -- Resolver rejected the equip (rank mismatch, out of range, etc.).
                -- AP has been auto-refunded by APSkills.use_skill, so re-open the
                -- target picker for the same item; if no valid targets remain it
                -- falls through to the "choose a different item" path and re-opens
                -- the item picker (and from there cancel → action prompt). Net
                -- UX: a single failed click does NOT cost AP and the player can
                -- adjust without losing turn economy.
                if printToAll then
                    printToAll(
                        "Reforge failed: " .. tostring(result.reason or "unknown") .. " — pick again.",
                        REFUSAL_AMBER
                    )
                end
                if State.current_activation then
                    Phases._prompt_skill_reforge_target(uid, skill_name, item_name)
                end
            end)
        end,
    })
    if Bridge and Bridge.equip_aid_refresh then
        Bridge.equip_aid_refresh()
    end
end

-- =========================================================
-- Necromancy picker (S24 Stage 7)
-- =========================================================
--
-- Both pickers in this section exist because their skills had a working
-- resolver and NO way to reach it. APSkills.DEFINITIONS is the source of
-- truth for target-prompt wiring, and neither entry carried a target_filter,
-- so Phases._skill_needs_target returned false, _action_skill skipped every
-- picker branch, and use_skill was called with an EMPTY targets array — which
-- both resolvers reject on their first line. Two AP were refunded and the
-- player saw a failure message. Neither skill had ever been usable.
--
-- Guarded-terminal contract for both chains (D1 of the survey): they use
-- State.set_pending_decision, like every other AP-skill picker
-- (_prompt_skill_position / _prompt_skill_discard_spell /
-- _prompt_skill_reforge_item), NOT State.enqueue_decision — so no `on_refused`
-- is required (nothing here runs as a continuation under an advance-on-failure
-- drain). What IS required, and is asserted by spec: every callback branch
-- reaches a terminal exactly once — either Phases._prompt_action() directly,
-- or Phases._action_skill(), which owns the terminal from there on (its
-- use_skill callback ends in _handoff_if_activation_ended or _prompt_action).

---List raisable cards in `pk`'s discard for Necromancy, shaped for the
---existing discard-pick panel. Card text: raise a BASIC unit with the FALLEN
---subtype. "Fallen" is a subtype (card.subtypes), never a faction (G5) — a
---`card.faction` match would sweep in all 36 Legion of the Fallen cards, of
---which only 5 basic units actually carry the subtype.
---
---De-duped by name for the reason the Call the Fallen template records: a
---discard holding 3 copies of the same card would eat 3 of the panel's 6
---slots and crowd out a legal distinct choice. It matters more here than
---there — _show_discard_pick_panel TRUNCATES at 6 with only a warning, it does
---not paginate. The de-duped pool can never exceed 5 (the whole Fallen basic
---roster: Stitched Corpse, Dead-at-Arms, Deadeye Archer, Umberland Shade,
---Disgraced Kinship); a per-copy list could.
---
---Necromancy only ever browses the caster's own discard, so from_player is
---always `pk` (mirrors Phases._valid_discard_attachments, not the two-player
---Spell Recall list).
---@param pk string Caster owner key
---@return table[] {name, has_target=false, from_player=pk}
function Phases._valid_necromancy_cards(pk)
    local out = {}
    local seen = {}
    local discard = State.players[pk] and State.players[pk].discard or {}
    for _, card_name in ipairs(discard) do
        if not seen[card_name] then
            local card = CARD_DB and CARD_DB[card_name]
            if
                card
                and (card.card_type == "unit" or card.card_type == "seeker")
                and card.rank == "basic"
                and EffectRegistry
                and EffectRegistry.card_has_subtype
                and EffectRegistry.card_has_subtype(card, "Fallen")
            then
                table.insert(out, { name = card_name, has_target = false, from_player = pk })
                seen[card_name] = true
            end
        end
    end
    return out
end

---Prompt the player to pick a unit to raise from their own discard
---(Necromancy, Countess Morrida Umberland). Reuses the discard-pick panel
---already built for Spell Recall / Reforge rather than standing up a new
---picker (G4) — and the DISCARD one specifically, not the hidden-information
---card-pick panel, because a discard pile is public: the list leaks nothing.
---Auto-skips with a message when nothing in the discard qualifies, so the
---player never sees an empty picker (the §51 pattern _prompt_skill_reforge_item
---uses).
---@param uid string Caster unit_id
---@param skill_name string "Necromancy"
---@param _def table Skill definition (unused; kept for signature parity)
function Phases._prompt_skill_necromancy(uid, skill_name, _def)
    local unit = State.units[uid]
    local owner = unit and unit.owner or State.active_player
    local entries = Phases._valid_necromancy_cards(owner)
    if #entries == 0 then
        if printToAll then
            printToAll("No basic Fallen units in discard for " .. skill_name .. ".", REFUSAL_AMBER)
        end
        Phases._prompt_action()
        return
    end

    Phases._action_mode = "skill_pick_necromancy"
    Phases._pending_necromancy_skill = { unit_id = uid, skill_name = skill_name }

    State.set_pending_decision({
        type = "action_select_skill_necromancy",
        player_key = owner,
        context = {
            unit_id = uid,
            skill_name = skill_name,
            valid_cards = entries,
        },
        callback = function(choice)
            -- Cleared on EVERY branch, up front: leaving the mode armed after
            -- a cancel would swallow the next standee drag.
            Phases._action_mode = nil
            Phases._pending_necromancy_skill = nil
            if choice == "cancel" or not choice or (type(choice) == "table" and choice.choice == "cancel") then
                Phases._prompt_action()
                return
            end
            if type(choice) == "table" and choice.choice then
                local card_name = choice.choice
                -- Re-validate against the list we actually painted. Nothing
                -- mutates the discard mid-prompt today, but the guard keeps
                -- the chain robust and costs one loop.
                local still_valid = false
                for _, e in ipairs(entries) do
                    if e.name == card_name then
                        still_valid = true
                        break
                    end
                end
                if not still_valid then
                    Phases._prompt_action()
                    return
                end
                -- Re-enter _action_skill with the card name as targets[1];
                -- from here APSkills.use_skill spends the AP, resolves any
                -- provokes_retaliation free hits, and owns the terminal.
                Phases._action_skill(uid, skill_name, { card_name })
                return
            end
            Phases._prompt_action()
        end,
    })
end

-- =========================================================
-- Call Spellbound picker chain (S24 Stage 7)
-- =========================================================

---List Spellbound cards in `pk`'s deck for Call Spellbound. Filter is the
---subtype alone: the card text imposes no rank restriction, and the pool is
---not faction-scoped either (Uncaged Experiment has a null faction), so
---anything but a `card.subtypes` scan is wrong. De-duped by name for the
---template's reason (legacies.lua:331-341) — copies are interchangeable and
---collapsing them frees picker slots for genuinely different choices.
---
---Returns plain strings: UI_Decision._show_card_pick_panel accepts a string
---array directly and resolves with that same string as `card_name`.
---@param pk string Caster owner key
---@return string[] Distinct Spellbound card names, deck order
function Phases._valid_call_spellbound_cards(pk)
    local all = Phases._search_deck(pk, function(card_name)
        local card = CARD_DB and CARD_DB[card_name]
        if not card or not (EffectRegistry and EffectRegistry.card_has_subtype) then
            return false
        end
        return EffectRegistry.card_has_subtype(card, "Spellbound")
    end)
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

---Call Spellbound step 1: pick a Spellbound card out of the caster's DECK.
---Deck contents are hidden information, so this uses the shared 6-slot
---card-pick panel with its _prompt_owner_ok gating (the Call the Fallen
---shape), NOT the public discard-pick panel Necromancy uses. The panel
---paginates past 6 entries, so a deck running many Spellbound cards stays
---fully reachable.
---@param uid string Caster unit_id
---@param skill_name string "Call Spellbound"
---@param _def table Skill definition (unused; kept for signature parity)
function Phases._prompt_skill_call_spellbound(uid, skill_name, _def)
    local unit = State.units[uid]
    local owner = unit and unit.owner or State.active_player
    local matches = Phases._valid_call_spellbound_cards(owner)
    if #matches == 0 then
        if printToAll then
            printToAll("No Spellbound cards left in deck for " .. skill_name .. ".", REFUSAL_AMBER)
        end
        Phases._prompt_action()
        return
    end

    Phases._action_mode = "skill_pick_call_spellbound"
    Phases._pending_call_spellbound_skill = { unit_id = uid, skill_name = skill_name }

    State.set_pending_decision({
        type = "action_select_skill_call_spellbound",
        player_key = owner,
        context = {
            unit_id = uid,
            skill_name = skill_name,
            matches = matches,
        },
        callback = function(choice)
            local card_name = type(choice) == "table" and choice.card_name or nil
            if not card_name then
                -- Decline (btn1) or an unrecognised payload. No AP spent —
                -- use_skill hasn't run yet.
                Phases._action_mode = nil
                Phases._pending_call_spellbound_skill = nil
                Phases._prompt_action()
                return
            end
            local valid = false
            for _, m in ipairs(matches) do
                if m == card_name then
                    valid = true
                    break
                end
            end
            if not valid then
                Phases._action_mode = nil
                Phases._pending_call_spellbound_skill = nil
                Phases._prompt_action()
                return
            end
            -- Step 2 takes ownership of the mode + pending state and clears
            -- them when it resolves.
            Phases._prompt_skill_call_spellbound_mode(uid, skill_name, card_name)
        end,
    })
end

---Call Spellbound step 2: "You MAY play it and deploy it within 6 inches.
---OTHERWISE, reveal it and add it to your hand." Deploy is the option; hand
---is the fallback — so there is deliberately no Cancel here. The card has
---already been found, and the printed text gives no third outcome; an
---unrecognised resolve therefore falls back to the hand branch rather than
---stranding the pick (and rather than freezing on a prompt with no exit).
---
---Deploy with no point places the summoned unit 1" from the caster (trivially
---inside the 6" allowance) and claims a real standee for it; the model is left
---unlocked so the player can drag it wherever they like inside the range.
---S321 (triage8 T8-M7): "deploy it within 6 inches" makes the place the
---player's, so a `{ mode = "deploy", position = {x, y, z} }` answer deploys it
---there. `context.check(dest)` -> ok, reason, settled point is the same check
---the callback runs (APSkills.call_spellbound_position_check: 6" rim to rim
---of the caster, in LoE, room for the base). An illegal point is refused BEFORE
---anything is spent and this prompt is raised again (bounded: past the cap the
---point is dropped and the engine picks the spot, as with no point). The seat's
---HUD Deploy button sends no point (a drag-to-place pick there is a UI
---carry-over).
---@param uid string Caster unit_id
---@param skill_name string "Call Spellbound"
---@param card_name string The Spellbound card picked at step 1
function Phases._prompt_skill_call_spellbound_mode(uid, skill_name, card_name)
    _note_prompt_raised("action_select_skill_call_spellbound_mode")
    local unit = State.units[uid]
    local owner = unit and unit.owner or State.active_player
    local card = CARD_DB and CARD_DB[card_name]
    -- A Spellbound card that isn't a unit can only go to hand — the resolver
    -- rejects deploy for it, and offering a button that always fails is dead
    -- UX. All 5 real Spellbound cards are units, so this is a guard, not a
    -- branch players will meet.
    local deployable = (card and (card.card_type == "unit" or card.card_type == "seeker")) and true or false
    -- S292 (ring F28; owner 2026-12-24: "if it doesn't say for free then yes you pay"): "You may PLAY it and
    -- deploy it" -- playing it costs its echo (the resolver charges it), so Deploy is offered only when the seat
    -- can pay; otherwise only the card's "Otherwise ... add it to your hand".
    local deploy_cost = (card and card.echo_cost) or 0
    local echo = (State.players[owner] and State.players[owner].echo) or 0
    if deployable and echo < deploy_cost then
        deployable = false
    end

    Phases._action_mode = "skill_pick_call_spellbound_mode"
    Phases._pending_call_spellbound_skill = { unit_id = uid, skill_name = skill_name, card_name = card_name }

    State.set_pending_decision({
        type = "action_select_skill_call_spellbound_mode",
        player_key = owner,
        context = {
            unit_id = uid,
            skill_name = skill_name,
            card_name = card_name,
            deployable = deployable,
            deploy_cost = deploy_cost,
            -- S321 (T8-M7): check(dest) -> ok, reason, the point the unit would be deployed at
            check = Events.named("call_spellbound_position_check", { uid = uid, card_name = card_name }),
        },
        callback = function(choice)
            Phases._action_mode = nil
            Phases._pending_call_spellbound_skill = nil
            local mode = type(choice) == "table" and choice.mode or nil
            if mode ~= "deploy" or not deployable then
                mode = "hand"
            end
            local position = (mode == "deploy" and type(choice) == "table") and choice.position or nil
            if position ~= nil then
                local ok, why, settled = APSkills.call_spellbound_position_check(uid, card_name, position)
                if not ok then
                    local line = tostring(card_name) .. ": that point is not legal (" .. tostring(why) .. ")"
                    if
                        _bounded_reraise(
                            "action_select_skill_call_spellbound_mode",
                            choice,
                            line .. '; the card allows any point within 6" of the caster'
                        )
                    then
                        Phases._prompt_skill_call_spellbound_mode(uid, skill_name, card_name)
                        return
                    end
                    position = nil
                else
                    position = settled
                end
            end
            Phases._action_skill(uid, skill_name, { card_name, mode, position })
        end,
    })
end

-- =========================================================
-- Active-relic prompts (Phase 2H-36)
-- =========================================================

---Prompt for a Fang of the Damned target. Picks valid enemies for the
---chosen attack_type, paints Target buttons via Bridge, and routes the
---click through an action_use_fang decision to Actions.use_fang.
---@param uid string Activated unit
---@param relic_name string For tooltip/label only; always "Fang of the Damned"
---@param attack_type string "melee" or "ranged"
function Phases._prompt_relic_attack_target(uid, relic_name, attack_type)
    -- S50 W9 (4): an unpainted answer re-raises THIS picker through
    -- _bounded_reraise -- noted at the TOP, before the early returns.
    _note_prompt_raised("action_use_fang")
    local unit = State.units[uid]
    if not unit then
        Phases._prompt_action()
        return
    end

    local valid_targets = {}
    if Combat then
        local validator = attack_type == "ranged" and Combat.validate_ranged_attack or Combat.validate_melee_attack
        if validator then
            for tid, target in pairs(State.units) do
                if target.owner ~= unit.owner then
                    local ok = validator(uid, tid)
                    if ok and ok.valid then
                        table.insert(valid_targets, {
                            unit_id = tid,
                            card_name = target.card_name,
                            attack_type = attack_type,
                        })
                    end
                end
            end
        end
    end

    if #valid_targets == 0 then
        if printToAll then
            printToAll("No valid " .. attack_type .. " targets for " .. relic_name .. ".", REFUSAL_AMBER)
        end
        Phases._prompt_action()
        return
    end

    if Bridge and Bridge.show_attack_target_buttons then
        Bridge.show_attack_target_buttons(valid_targets, "fang_" .. attack_type)
    end

    State.set_pending_decision({
        type = "action_use_fang",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            relic_name = relic_name,
            attack_type = attack_type,
            valid_targets = valid_targets,
        },
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            if choice == "cancel" or not choice then
                Phases._prompt_action()
                return
            end
            if type(choice) == "table" and choice.target_id then
                -- S50 W9 (4): the target must be one THIS picker painted.
                -- 🔴 The seat sends `{ target_id }` ONLY (main.lua
                -- onUnitTargetClick's action_use_fang branch) -- no
                -- attack_type -- so the pair is checked with the PROMPT's own
                -- attack_type (which is also the one Actions.use_fang is
                -- called with below; the answer's attack_type is never read).
                -- Passing the raw answer would refuse every ranged Fang
                -- click: nil reads as "melee". Actions.use_fang re-validates
                -- before anything is spent, and prints its own amber line on a
                -- refusal; this callback then returns to the action prompt
                -- below (State.current_activation is intact) and prints
                -- nothing more.
                local why = Phases._granted_attack_refusal(
                    valid_targets,
                    { target_id = choice.target_id, attack_type = attack_type }
                )
                if why then
                    if _bounded_reraise("action_use_fang", choice, _safe_scalar(relic_name) .. ": " .. why) then
                        Phases._prompt_relic_attack_target(uid, relic_name, attack_type)
                        return
                    end
                    -- Give-up: back to the action prompt, exactly like cancel.
                    -- Nothing was spent; the activation continues (no signal).
                    if printToAll then
                        printToAll(
                            "[decision] action_use_fang: still not a valid target after "
                                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                .. " re-prompts — returning to the action prompt.",
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                    Phases._prompt_action()
                    return
                end
                -- 🔴 CAPTURED BEFORE THE ATTACK, and the review round measured
                -- why it has to be (S44 fix round 3, L2-queue-1). The
                -- dead-bearer arm below runs precisely BECAUSE the bearer was
                -- defeated, and `Combat.process_defeat` nils
                -- `State.current_activation` and then removes
                -- `State.units[unit_id]` -- in that order, both before
                -- `use_fang`'s on_complete fires. So `State.units[uid]` read
                -- inside that arm is UNCONDITIONALLY nil, and the
                -- `(u and u.owner) or State.active_player` idiom S44 first
                -- shipped there could never once yield the bearer's owner. Read
                -- it here, while the bearer is still alive and about to swing.
                --
                -- ⚠️ THE SAME INERT IDIOM SURVIVES IN TWO S43 TAILS that this
                -- round's ruling did not cover -- `_action_attack`'s
                -- activation-ended arm and `_drain_cleave_attacks`'
                -- dead-attacker arm both compute the owner from
                -- `State.units[uid]` after the kill. Both are no-ops today
                -- (`_action_after_activation` names its first parameter
                -- `_last_pk` and never reads it; `defer_seat` compares
                -- `State.pending_decision.player_key` against `next_pk`), so
                -- neither is a live defect -- but do not copy the shape from
                -- there.
                local live_bearer = State.units[uid]
                local bearer_owner = (live_bearer and live_bearer.owner) or State.active_player
                Actions.use_fang(uid, choice.target_id, attack_type, function(_result)
                    if UI_Engine and UI_Engine.update then
                        UI_Engine.update()
                    end
                    -- 🔴 S44: FANG IS AN ATTACK, so both arms are the attack
                    -- tail's twins and need its flag. A Fang kill triggers
                    -- Liastrum Transmuter / Chaotic Impulse the same way any
                    -- other kill does, and their free cast of Barter / Call to
                    -- Arms equips with `reason = "play"`, promoting Hammerhaft's
                    -- offer inline. WHAT THE SLOT HOLDS HERE: this branch's own
                    -- `action_use_fang` was resolved to reach the callback, and
                    -- `use_fang`'s on_complete only fires once the reaction
                    -- windows and the defeat drain have chained back -- so an
                    -- entry promoted inline by an effect owing no chain-back is
                    -- the only thing that can be live.
                    if State.current_activation then
                        Phases._prompt_action({ queue = true })
                    else
                        -- Activation ended -- the bearer was killed by
                        -- retaliation, OR (S24 Stage 1) died paying Fang's own
                        -- 3 self-damage cost, a branch that was dead code until
                        -- use_fang started running check_defeat/process_defeat
                        -- on the cost. Mirror Phases._action_attack's handoff so
                        -- the turn doesn't freeze.
                        --
                        -- The seat is `bearer_owner`, captured BEFORE the attack
                        -- (see the comment at the `Actions.use_fang` call): the
                        -- bearer is already out of `State.units` by the time
                        -- this arm runs, so it cannot be looked up here. The two
                        -- values agree in production and
                        -- `_action_after_activation` keeps its first parameter
                        -- for diagnostics only, so this is correctness of the
                        -- expression rather than a behaviour fix -- but the
                        -- expression it replaces was unreachable, which is worse
                        -- than cosmetic: it would still have passed
                        -- `State.active_player` on the day the parameter became
                        -- load-bearing.
                        Phases._action_after_activation(bearer_owner, { queue = true })
                    end
                end)
                return
            end
            Phases._prompt_action()
        end,
    })
end

---Prompt for a Spelleater Mask spell pick. Lists channel/swift spells
---in the owner's hand; routes the click through an action_use_spelleater
---decision to Actions.use_spelleater.
---@param uid string Activated unit
---@param relic_name string For tooltip/label only; always "Spelleater Mask"
function Phases._prompt_relic_spell_pick(uid, relic_name)
    local unit = State.units[uid]
    if not unit then
        Phases._prompt_action()
        return
    end
    local player = State.players[unit.owner]
    local valid_spells = {}
    if player and player.hand then
        for _, card_name in ipairs(player.hand) do
            local card = CARD_DB and CARD_DB[card_name]
            if card and (card.card_type == "channel" or card.card_type == "swift") then
                table.insert(valid_spells, card_name)
            end
        end
    end

    if #valid_spells == 0 then
        if printToAll then
            printToAll("No spells in hand for " .. relic_name .. ".", REFUSAL_AMBER)
        end
        Phases._prompt_action()
        return
    end

    State.set_pending_decision({
        type = "action_use_spelleater",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            relic_name = relic_name,
            valid_spells = valid_spells,
        },
        callback = function(choice)
            if choice == "cancel" or not choice then
                Phases._prompt_action()
                return
            end
            if type(choice) == "table" and choice.spell_name then
                Actions.use_spelleater(uid, choice.spell_name, function(_result)
                    if UI_Engine and UI_Engine.update then
                        UI_Engine.update()
                    end
                    if State.current_activation then
                        Phases._prompt_action()
                    end
                end)
                return
            end
            Phases._prompt_action()
        end,
    })
end

---Prompt the Runefold Acquisition discard-spell pick (S28 Stage E). Raised by
---the engineLegacies HUD button; lists the basic/elite spells in the ACTIVE
---player's own discard pile that they could legally cast right now, priced at
---the spell's normal cost + Runefold's 1-echo surcharge.
---
---The picker is the SHARED, PAGINATING card-pick panel (G4), not the
---discard-pick panel: the discard picker truncates at 6, and a discard pile can
---hold more than six distinct basic/elite spells — a truncated legal choice is
---a correctness bug, not cosmetic overflow.
---
---Targets chain through the EXISTING pickers with ONE set of continuations
---(`pick_opts` — on_targets / on_cancel / on_refused), the same seam Liastrum
---Transmuter and Chaotic Impulse use. S30 A2b: which picker consumes them is
---the DEF's business — `target_slots` routes to Phases._walk_target_slots,
---`target_filter` alone to Phases._prompt_spell_target, neither casts straight
---away — and the slots spec wins where a def carries both. The header used to
---name only _prompt_spell_target, which predates that routing.
---
---S30 A2b also gave this door the on_refused it was the only one of the five
---missing: a refused render used to leave the seat with no prompt, no message
---and no queue entry, the card still in the discard and the turn frozen.
---
---Nothing is spent until Legacies.play_runefold_spell commits, so cancelling at
---either step — the card pick or the target pick — costs the player nothing.
---@param uid string Activated unit
function Phases._prompt_runefold_pick(uid)
    local unit = State.units[uid]
    if not unit then
        Phases._prompt_action()
        return
    end
    local pk = unit.owner

    local entries = {}
    if Legacies and Legacies.get_runefold_spells and Legacies.can_play_runefold then
        for _, card_name in ipairs(Legacies.get_runefold_spells(pk)) do
            local ok, _, cost = Legacies.can_play_runefold(pk, card_name)
            if ok then
                table.insert(entries, { label = card_name .. " (" .. tostring(cost) .. " echo)", name = card_name })
            end
        end
    end
    if #entries == 0 then
        if printToAll then
            printToAll("No spell in your discard can be played with Runefold Acquisition.", REFUSAL_AMBER)
        end
        Phases._prompt_action()
        return
    end

    State.set_pending_decision({
        type = "runefold_pick",
        player_key = pk,
        context = {
            unit_id = uid,
            entries = entries,
        },
        callback = function(choice)
            local picked = (type(choice) == "table") and choice.card_name or nil
            if not picked then
                -- btn1 ("decline") resolves with the bare string, which carries
                -- no card_name — every non-pick is a cancel.
                Phases._prompt_action()
                return
            end
            -- Re-ask the gate: this prompt can sit on screen across a reaction
            -- that spends the echo or ends the activation.
            local ok, reason = Legacies.can_play_runefold(pk, picked)
            if not ok then
                if printToAll then
                    printToAll("Cannot play " .. picked .. " from discard: " .. tostring(reason), REFUSAL_AMBER)
                end
                Phases._prompt_action()
                return
            end
            local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[picked]
            if not def then
                if printToAll then
                    printToAll("Unknown spell: " .. tostring(picked), REFUSAL_AMBER)
                end
                Phases._prompt_action()
                return
            end

            local function cast(targets)
                Legacies.play_runefold_spell(pk, picked, targets or {}, function(result)
                    if result and not result.valid and printToAll then
                        printToAll("Spell failed: " .. (result.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
                    end
                    if UI_Engine and UI_Engine.update then
                        UI_Engine.update()
                    end
                    -- Same tail as Phases._action_spell: a spell can outlive the
                    -- activation that cast it, and any granted free action it
                    -- pushed must run before control returns to the active unit.
                    --
                    -- 🔴 S44, AND THIS ONE NEEDS NO KILL. `Legacies.can_play_runefold`
                    -- admits basic and elite channels from the discard, and both
                    -- Barter (basic) and Call to Arms (elite) qualify -- so a
                    -- Runefolded Barter equips with `reason = "play"` on an
                    -- ordinary turn and Hammerhaft's offer is promoted inline
                    -- before this tail runs. Byte-for-byte `_action_spell`'s
                    -- tail, for the same reason and with the same two exits.
                    --
                    -- The SEVEN other `Phases._prompt_action()` calls in this
                    -- function are PRE-CAST ABORTS (no unit, nothing castable,
                    -- decline, re-asked gate refused, unknown spell, picker
                    -- cancel, picker refused). Nothing was played on any of
                    -- them, so no offer of the seat's own can be live, and they
                    -- stay plain.
                    if Phases._handoff_if_activation_ended(pk, { queue = true }) then
                        return
                    end
                    Phases._drain_granted_actions(function()
                        Phases._prompt_action({ queue = true })
                    end)
                end)
            end

            -- One set of continuations, whichever picker consumes them: the
            -- target shape is the def's business, the teardown is this door's.
            local pick_opts = {
                -- S140 fix round (M-1): the card is still in the DISCARD while
                -- its targets are walked (Legacies._runefold_commit moves it
                -- after), so no copy in hand is the cast copy.
                cast_from_hand = false,
                on_targets = function(targets)
                    cast(targets)
                end,
                on_cancel = function()
                    Phases._prompt_action()
                end,
                -- S30 A2b: this door was the ONE of the five whose picker call
                -- passed no on_refused at all, so a refused render here left the
                -- seat with no prompt, no message and no queue entry — the card
                -- still in the discard and the turn frozen.
                on_refused = function()
                    Phases._prompt_action()
                end,
            }

            -- S30 A2b: prefer the ordered multi-slot spec over the one-slot
            -- sugar, matching Phases._action_spell. Every migrated def keeps
            -- target_filter (has_target and the discard listings read it), so
            -- the order of these two tests is what decides whether a Runefold
            -- Shatter destroys the item its printed text destroys.
            if def.target_slots then
                Phases._walk_target_slots(pk, picked, def, pick_opts)
            elseif def.target_filter then
                Phases._prompt_spell_target(pk, picked, def, pick_opts)
            else
                cast({})
            end
        end,
    })
end

---Prompt the Everkeep Reliquary swap UI. Active-relic flow: surfaced by
---ActiveRelics.get_available when the bearer is activated and there's at
---least one relic in State.relic_display. Sets a pending_decision of type
---`everkeep_reliquary`; UI paints "Select" buttons on each display card
---(Bridge.show_relic_display_buttons) plus a HUD prompt with Pass. On a
---pick: engine-swap (unequip Everkeep, equip chosen, put Everkeep into
---the vacated display slot) AND physical-swap (slide cards). On Pass or
---a pick, the per-activation `everkeep_used` flag is set so the button
---can't re-surface, and control returns to `_prompt_action`.
---@param uid string Activated unit
---@param relic_name string Always "Everkeep Reliquary" — passed for symmetry with the other _prompt_relic_* fns
---@param opts table|nil S133: `{ on_done = fun(), step = "attack" }` -- the
---  mid-attack offer (Actions.everkeep_attack_offers): `on_done` replaces the
---  chain-back to `_prompt_action`, and a Pass does not spend the menu's use.
function Phases._prompt_relic_swap(uid, relic_name, opts)
    -- S50 W17: an unoffered relic name re-raises THIS prompt through
    -- _bounded_reraise -- noted at the TOP, before the early returns.
    _note_prompt_raised("everkeep_reliquary")
    local on_done = type(opts) == "table" and type(opts.on_done) == "function" and opts.on_done or nil
    local function chain_back()
        if on_done then
            on_done()
            return
        end
        Phases._prompt_action()
    end
    local unit = State.units[uid]
    if not unit then
        chain_back()
        return
    end
    if not State.relic_display or #State.relic_display == 0 then
        if printToAll then
            printToAll("No relics in the display to swap with " .. relic_name .. ".", REFUSAL_AMBER)
        end
        chain_back()
        return
    end

    -- 🔴 `available_relics` IS A COPY (S45 fix round, lens 4 F4). The reference form
    -- aliased the LIVE `State.relic_display`, which both relic paths mutate in place
    -- (`Endgame.claim_relic`'s display arm, and this swap's own `table.remove` +
    -- indexed insert below). `ui.lua` paints from `ctx.available_relics`, so through
    -- the alias the offer moves underneath the seat; and if `picked` ever comes from
    -- a list the search below no longer matches, `found_idx` is nil and the whole
    -- `if found_idx then ... end` body is skipped -- no unequip, no equip, no card
    -- moves, no message -- while the tail still sets `everkeep_used = true`, so the
    -- seat spends Everkeep's once-per-activation use and gets nothing.
    --
    -- ⚠️ A copy is NOT a defence against something REPLACING the table (it is just
    -- as much a different table as the alias); that half is fixed at the source --
    -- `Bridge.discover_relic_display` no longer rewrites `State.relic_display`
    -- unless a setup caller passes `sync_logical`.
    local offered_relics = {}
    for _, name in ipairs(State.relic_display or {}) do
        table.insert(offered_relics, name)
    end
    State.set_pending_decision({
        type = "everkeep_reliquary",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            relic_name = relic_name,
            available_relics = offered_relics,
            -- S133: "attack" when offered inside an attack (nil = the menu's).
            step = on_done and opts.step or nil,
        },
        -- S133: the mid-attack offer must not strand the attack on a refused
        -- render (the menu's offer chains back from its own menu instead).
        on_refused = on_done and function()
            on_done()
        end or nil,
        callback = function(choice)
            local picked = nil
            if type(choice) == "table" and choice.relic_name then
                picked = choice.relic_name
            end

            if picked then
                local found_idx = nil
                for i, r in ipairs(State.relic_display) do
                    if r == picked then
                        found_idx = i
                        break
                    end
                end
                -- S50 W17: a name that was not OFFERED (or has since left the
                -- display) used to fall through to the tail below and burn the
                -- once-per-activation use with nothing swapped and nothing
                -- printed. The seat only clicks a painted display card
                -- (main.lua onRelicDisplayClick sends the button's own
                -- relic_name; Bridge.show_relic_display_buttons paints exactly
                -- ctx.available_relics), so only a composed answer -- or a
                -- display that changed under the prompt, which the re-raise
                -- repaints from the live display -- lands here.
                local offered = false
                for _, r in ipairs(offered_relics) do
                    if r == picked then
                        offered = true
                        break
                    end
                end
                if not (offered and found_idx) then
                    if _bounded_reraise("everkeep_reliquary", choice, "not an offered relic") then
                        Phases._prompt_relic_swap(uid, relic_name, opts)
                        return
                    end
                    -- Give-up: fall through to the existing Pass behaviour
                    -- below (the use is consumed, the action prompt returns).
                    if printToAll then
                        printToAll(
                            "[decision] everkeep_reliquary: still not an offered relic after "
                                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                .. " re-prompts — treating it as a pass.",
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                    found_idx = nil
                end
                if found_idx then
                    -- Capture physical-card GUIDs before any state changes;
                    -- relic_display_guids is keyed by current name.
                    local current_unit = State.units[uid]
                    local old_card_guid = current_unit and current_unit.relic_card_guid
                    local new_card_guid = State.relic_display_guids and State.relic_display_guids[picked]

                    -- Engine swap. Operation order:
                    --   1. picked leaves the display (claimed by the unit).
                    --   2. Refill the vacated slot from the top of the deck.
                    --   3. Everkeep goes to the BOTTOM of the relic deck.
                    -- Matches Bridge.return_relic_to_deck (getData/spawnObjectData
                    -- rebuild appends to the deck's ContainedObjects = bottom).
                    -- S43 / CA-50: `transfer` on both halves. Both cards are
                    -- relics, so the emitters' relic gate means neither fires
                    -- anything either way; the reason is here so Stage D's
                    -- source-scan fence can demand one on EVERY call site
                    -- rather than carving out an exception nobody maintains.
                    table.remove(State.relic_display, found_idx)
                    EffectRegistry.unequip_attachment(uid, "Everkeep Reliquary", nil, { reason = "transfer" })
                    EffectRegistry.equip_attachment(uid, picked, nil, { reason = "transfer" })
                    if State.units[uid] then
                        State.units[uid].relic_card_guid = new_card_guid
                    end
                    -- S262: the table cue for the trade (a gold glow on the unit, no
                    -- mastery text: a trade pays none). The `transfer` equip above
                    -- fires nothing for a relic, so the cue is asked for here.
                    -- Cosmetic and read-only; pcall'd, and absent in a build
                    -- without lua/cues.lua (the bot-match harness).
                    local cues = rawget(_G, "Cues")
                    if type(cues) == "table" and type(cues.relic_taken) == "function" then
                        pcall(cues.relic_taken, uid)
                    end

                    local refill_name = Endgame and Endgame.draw_from_relic_deck and Endgame.draw_from_relic_deck()
                    if refill_name then
                        table.insert(State.relic_display, found_idx, refill_name)
                    end

                    table.insert(State.relic_deck, "Everkeep Reliquary")

                    -- GUID map: drop picked (now under unit). The Everkeep
                    -- card is about to leave the table for the deck; clear
                    -- any stale entry. If a refill happened, its GUID will
                    -- be re-discovered by the next show_relic_display_buttons
                    -- discover pass.
                    if State.relic_display_guids then
                        State.relic_display_guids[picked] = nil
                        State.relic_display_guids["Everkeep Reliquary"] = nil
                    end

                    -- Physical, in operation order:
                    --   1. Slide picked card under the unit (smooth + lock).
                    --   2. Refill the vacated display slot from the top of
                    --      the physical deck (smooth-move via takeObject).
                    --   3. Return the Everkeep card to the deck (group merge);
                    --      it lands on top of the physical deck, matching the
                    --      engine state from step above.
                    local vacated_spot = Bridge and Bridge.relic_card_spot and Bridge.relic_card_spot(new_card_guid)
                        or nil
                    if Bridge then
                        -- A card that did not move still lies on its spot: nothing was vacated.
                        local moved = new_card_guid
                            and Bridge.attach_relic_to_unit
                            and Bridge.attach_relic_to_unit(new_card_guid, uid) == true
                        if not moved then
                            vacated_spot = nil
                        end
                        if refill_name and Bridge.refill_relic_display_slot then
                            Bridge.refill_relic_display_slot(found_idx, vacated_spot)
                        end
                        if old_card_guid and old_card_guid ~= "" and Bridge.return_relic_to_deck then
                            Bridge.return_relic_to_deck(old_card_guid)
                        end
                    end
                end
            end

            -- Both Pick and Pass consume the per-activation use so the
            -- button doesn't re-surface inside the same activation.
            -- S133: not on the mid-attack offer (a Pass there is that step's).
            if State.current_activation and not on_done then
                State.current_activation.everkeep_used = true
            end

            if UI_Engine and UI_Engine.update then
                UI_Engine.update()
            end
            if on_done then
                on_done()
            elseif State.current_activation then
                Phases._prompt_action()
            end
        end,
    })
end

---After an activation ends, determine next player and prompt them or advance.
---@param last_pk string The player who just finished activating (kept for
---diagnostic logging; the hot-seat auto-switch handles the actual handoff).
---@param _last_pk string|nil Seat the finished activation belonged to
---@param opts table|nil `{ queue = true }` — forwarded to `Phases._prompt_activate`
---  only. `Phases.advance()` (the both-players-done arm) and
---  `_drain_end_of_activation_grants`' own prompts are NOT queue-aware; see the
---  walk in .superpowers/sdd/stage2_spec/stage-C-report.md §14.
function Phases._action_after_activation(_last_pk, opts)
    -- 🔴 S44 (R-S44-4). FIRST STATEMENT, before the early-return inside the
    -- drain continuation. A hand-off is the other way the flow moves on, so a
    -- queue-mode action menu raised BEFORE this call is stale by definition:
    -- the activation it describes has been torn down and the seat has advanced.
    -- See `Phases._flow_serial`.
    Phases._flow_serial = Phases._flow_serial + 1
    -- ...and EVICT (fix round 1). Typed on `action_choose_action` only, so the
    -- `action_select_unit` this function is about to enqueue through
    -- `_prompt_activate` is untouched -- that entry carries its own revalidate
    -- and the deferred seat flip (J-3), and it is raised AFTER this line anyway.
    _evict_stale_action_menus()
    -- S48 (G11 / CA-3): the game ended underneath this tail (a mid-action
    -- deck-out through Trial of Stone / Chaotic Bargain / Death's Call). No
    -- grants drain, no seat flip, no picker -- `State.active_player` stays
    -- where it was. After the evict on purpose: a stale action menu is stale
    -- either way.
    if State.game_result then
        return
    end
    -- Single seat-handoff funnel: every resolution tail that outlives its
    -- activation (retaliation kills in _action_move, Fang's bearer-defeated
    -- tail, perform_attack's pre-attack ranged-retaliation cancel, the "end"
    -- action, ...) reaches this function with State.current_activation
    -- already nil. Clearing here — before the advance() early-return —
    -- closes every such leak in one place instead of requiring each tail to
    -- remember it. All callers are verified to run with current_activation
    -- already nil, so this cannot clear a snapshot that a still-live
    -- activation needs (S22; same exploit class as the Onslaught undo leak,
    -- S12).
    State.clear_undo()

    Phases._action_mode = nil
    -- S77 F1: a reactive charge's mark (Phases.is_charging -- Brutal Charge's
    -- "while performing a charge") never outlives the activation it ran in.
    -- Each reactive charge clears its own mark on every exit; this is the
    -- backstop for a chain the hand-off cut short.
    Phases._reactive_chargers = {}
    if Bridge and Bridge.hide_movement_range then
        Bridge.hide_movement_range()
    end
    -- S35 Stage A Item 1: Disembody's end-of-activation granted move drains
    -- HERE — after the activation teardown above, before the seat advance /
    -- Phases.advance() in the continuation (R1.2: a round-final activation
    -- still resolves the move before the phase advances;
    -- on_action_phase_complete has no listener, so nothing advances behind
    -- our back). Safe to suspend on a prompt inside the drain: every call
    -- site of this function is a tail call (all 10 verified 2026-09-05:
    -- _prompt_activate's empty-list branch, _action_activate's
    -- defeated-on-start branch, _handoff_if_activation_ended, the "end"
    -- dispatch, both retaliation-death tails in _action_move, the attack
    -- tail, the charge tail, use_fang's dead-bearer tail, and
    -- _drain_cleave_attacks' dead-attacker tail — nothing runs after the
    -- call in any frame except _handoff_if_activation_ended's
    -- `return true`, whose callers all return immediately on true).
    Phases._drain_end_of_activation_grants(function()
        local next_pk = Actions.get_next_activating_player()
        if not next_pk then
            -- Both done — advance to end phase
            Phases.advance()
            return
        end

        -- 🔴 S43 fix round 3 (B2): THE SEAT FLIPS WHEN THE PICKER APPEARS, not
        -- when it is merely scheduled. `lua/ui.lua` paints the "P1 Turn" badge
        -- straight off `State.active_player`, so flipping it here while the
        -- OUTGOING seat's own prompt was still on screen named the wrong player
        -- for the whole length of that prompt. When the picker is going to wait
        -- (queue mode, slot occupied) the flip rides along with it, in
        -- `_prompt_activate`'s `revalidate`. Everything that must happen NOW --
        -- the activation teardown, `activation_order` bookkeeping, the
        -- end-of-activation grant drain -- has already happened above.
        --
        -- 🔴 J-3 (fix round 5): WHOSE prompt is in the slot decides this. The
        -- badge is deferred because the OUTGOING seat still owes an answer and
        -- the device must not change hands under it. On the retaliation-death
        -- arms the killer is the OPPONENT, so the live prompt belongs to the
        -- seat that is about to become active — deferring there would hold the
        -- badge on a player who has already finished while the incoming player
        -- answers their own prompt. A live prompt whose `player_key` IS
        -- `next_pk` therefore flips the badge immediately; the picker still
        -- queues behind it either way.
        local live = State.pending_decision
        local defer_seat = (opts and opts.queue and live ~= nil and live.player_key ~= next_pk) and true or false
        if not defer_seat then
            State.active_player = next_pk
        end
        -- Hot-seat handles the seat swap via Bridge.switch_seat_for_player on
        -- the next decision; no explicit "pass device" overlay needed anymore.
        -- S43 fix round 2: `opts` may carry `{ queue = true }`, which puts the
        -- incoming seat's picker BEHIND a prompt the outgoing seat has not
        -- answered. The seat swap itself is driven by the decision that
        -- promotes, so the outgoing seat keeps the device until it answers.
        Phases._prompt_activate(next_pk, opts)
    end)
end

---Prompt the player to select targets for a spell. Task B3 piece 4: the
---resolution callbacks default to the normal spell-cast flow
---(Phases._action_spell / Phases._prompt_action) so every existing caller
---is unaffected by omitting opts, but a caller other than the normal spell
---flow (e.g. a swift-spell path, which previously had no target picker at
---all) can drive the SAME picker with its own on_targets/on_cancel. The
---"no valid targets" short-circuit routes through on_cancel too — from the
---player's seat it IS a cancellation of the pick.
---@param pk string
---@param card_name string
---@param def table Spell definition from Spells.DEFINITIONS
---
---S31 -- `opts.mandatory`: THE TARGET THAT CANNOT BE DECLINED, the unit-slot
---twin of `context.mandatory` on Phases._prompt_spell_slot_choice. With it set,
---ui.lua paints no Cancel for this prompt and a decline ANSWER re-raises the
---same picker instead of taking on_cancel. Set only by
---Phases._walk_target_slots from `slot.mandatory`; every other caller omits it
---and is unchanged byte for byte.
---
---🔴 THREE THINGS ARRIVE ON THREE DIFFERENT CHANNELS AND ONLY THE FIRST
---RE-RAISES:
---  * a DECLINE is an ANSWER -- State.resolve_decision already cleared the slot
---    and invoked the callback, so re-raising is a fresh prompt over an empty
---    slot. Bounded by the SAME cap and counter the unrecognised-answer path
---    uses (_bounded_reraise), because set_pending_decision resolves INLINE
---    whenever State._decision_auto_resolver is armed, so each re-raise is a
---    nested frame rather than a fresh event.
---  * a REFUSED RENDER never reaches the callback at all: UI_Decision.show
---    returns false, main.lua clears the decision and fires `on_refused`, which
---    unwinds. Re-raising THAT would re-enter the render that just failed.
---  * NO VALID CANDIDATES short-circuits ABOVE, before the decision is ever
---    raised, and takes on_cancel with `mandatory` never consulted. "Compelled"
---    must never mean "loop forever on a slot nothing can answer".
---@param opts? table {on_targets?: fun(targets: string[]), on_cancel?: fun(), on_refused?: fun(), mandatory?: boolean}
function Phases._prompt_spell_target(pk, card_name, def, opts)
    opts = opts or {}
    -- S31: required by the shared re-prompt bound, and it is the RE-RAISE below
    -- that makes it required. _note_prompt_raised is what makes the streak
    -- CONSECUTIVE -- a raise that is NOT a re-prompt clears the counter -- so
    -- without this call a walk that gave up on one cast would carry its count
    -- into the next cast and give up early. At the TOP, before the
    -- empty-candidates early return, so a raise that bails still counts as "the
    -- flow moved on" (the contract on _note_prompt_raised itself).
    --
    -- Inert for the seven callers that never set `mandatory`: with nothing
    -- arming _reraise_pending for this type, every call simply clears a counter
    -- that is already nil.
    _note_prompt_raised("action_select_spell_target")
    -- Normalised to true/nil here rather than passed through raw: the flag
    -- rides on the decision CONTEXT, which is what the renderer reads, and a
    -- `false` there would paint identically to an absent key while reading as a
    -- deliberate authoring choice to anyone inspecting a live decision.
    local compelled = opts.mandatory and true or nil
    local on_targets = opts.on_targets or function(targets)
        Phases._action_spell(pk, card_name, targets)
    end
    local on_cancel = opts.on_cancel
        or function()
            -- S29 stranded-card fix. This DEFAULT closure is reached only from
            -- the call in Phases._action_spell's `def.target_filter and (not
            -- targets or #targets == 0)` branch, which is the one door a DRAGGED
            -- cast comes through -- so it is the only place a captured physical
            -- card is ours to send home. It covers all three cancel routes at
            -- once: the explicit "cancel" answer, the "No valid targets"
            -- short-circuit, and the unrecognised-envelope catch-all.
            --
            -- ⚠️ S30 fix round F8 CORRECTION, not a renumbering. This used to
            -- call that site "the bare call", which S30 A4 falsified: it now
            -- passes an opts table. What still makes this default apply is that
            -- the table carries `on_refused` ONLY -- opts.on_cancel is still
            -- nil there, deliberately, because overriding it would re-break the
            -- S29 fix. If you ever give that call site an on_cancel, this
            -- closure goes dead and the dragged card is stranded again.
            --
            -- 🔴 NOT in the three bare `on_cancel()` call sites below. Those are
            -- shared with the callers that pass their own on_cancel -- cited by
            -- FUNCTION because every line number in this block had drifted by
            -- S30: Legacies' Liastrum Transmuter and Chaotic Impulse handlers
            -- (both `pick_opts`), SpellsSwift's Echo of Sarstan resolver
            -- (`pick_opts`), Phases._prompt_runefold_pick (`pick_opts`), and
            -- Phases._walk_target_slots' own unit slot (`on_cancel = function()
            -- abort(nil) end`). Several run as CONTINUATIONS while an OUTER
            -- drag's capture is legitimately still in flight -- Echo of Sarstan
            -- is itself draggable and then nests this picker for the card it
            -- tutored. Cancelling the inner pick there would fly the OUTER card
            -- back to hand while the outer cast keeps resolving and logically
            -- discards it: the reported bug with the sign flipped.
            if Bridge and Bridge.release_spell_drop then
                Bridge.release_spell_drop()
            end
            Phases._prompt_action()
        end

    -- Finding 3 (2026-08-05 whole-branch review): both calls below touch
    -- live TTS userdata (_get_valid_spell_targets walks standees/engagement;
    -- Bridge.show_spell_target_buttons paints HUD buttons on real objects)
    -- and both ran bare, BEFORE State.set_pending_decision. Liastrum
    -- Transmuter reaches this picker as a continuation under the
    -- on_unit_defeated advance-on-failure drain (opts.on_refused above is
    -- exactly how it wires its own chain-back) -- a fault in either call
    -- used to skip set_pending_decision entirely, so no decision (and
    -- therefore no on_refused, no callback) would ever exist to resume that
    -- drain: a silent freeze with nothing printed. pcall-wrapped with a safe
    -- fallback, matching _run_granted_ap_action's own hardening, so
    -- set_pending_decision is ALWAYS reached.
    local ok_targets, valid_targets, refused_rows = pcall(Phases._get_valid_spell_targets, pk, def)
    if not ok_targets then
        valid_targets = {}
        refused_rows = nil
    end
    if #valid_targets == 0 then
        -- S193 (R-H2): the cast never happened; the card stays hidden.
        Phases._tell_seat(pk, "No valid targets for " .. tostring(card_name), { r = 1, g = 0.4, b = 0.4 })
        on_cancel()
        return
    end

    -- S241 (equip aid): a bearer slot (the synth names its item: Barter's,
    -- Call to Arms') gets the rows -- the offered units "ok", the ones its
    -- candidate_filter refused "blocked" with that filter's own reason -- for
    -- a human seat's rings and hover areas. Every other picker: nil, as before.
    local aid_rows = nil
    local why_entries = nil
    -- Both pcall'd with a nil fallback, for the reason the scan above is: a
    -- fault here must never skip set_pending_decision (the picker then shows
    -- its Target buttons without the aid).
    if type(def.equip_aid_item) == "string" then
        local ok_rows, rows = pcall(Phases.equip_aid_rows, valid_targets, refused_rows or {})
        aid_rows = (ok_rows and type(rows) == "table") and rows or nil
        if aid_rows and Bridge and Bridge.equip_why_entries then
            -- S242: the decision type and item, so a hover area's tooltip is
            -- the line its click prints (Bridge.equip_why_line).
            local ok_why, entries = pcall(
                Bridge.equip_why_entries,
                pk,
                aid_rows,
                "action_select_spell_target",
                { equip_aid_item = def.equip_aid_item }
            )
            why_entries = (ok_why and type(entries) == "table") and entries or nil
        end
    end

    if Bridge and Bridge.show_spell_target_buttons then
        -- 🔴 S31: THE PAINT'S RETURN IS NOW READ, AND ONLY THE COMPELLED CASE
        -- READS IT. This picker has no list panel of its own -- the answer comes
        -- from red Target buttons painted on real standees by THIS call -- so
        -- suppressing the Cancel on a raise whose buttons failed to paint would
        -- leave a prompt with no live control at all: a freeze, and strictly
        -- worse than the decline the ruling removed. Exactly the argument
        -- ui.lua's _show_pick_prompt already makes for keeping its button on the
        -- empty-panel repaint.
        --
        -- The fault class is not hypothetical: this call was pcall-wrapped in
        -- the first place because it touches live TTS userdata and a throw here
        -- used to skip set_pending_decision entirely (the comment above says
        -- so). Dropping `compelled` on that fault restores the Cancel AND the
        -- ordinary cancel teardown together -- the callback below closes over
        -- this same local, so the painted button and the branch that answers it
        -- can never disagree.
        --
        -- An ABSENT Bridge (or an absent function) is deliberately NOT treated
        -- as a paint failure. Nothing paints in that world either, but that
        -- world is the spec harness, where answers arrive through
        -- State._decision_auto_resolver and there is no seat to strand; only a
        -- genuine throw flips it.
        -- 🔴 BOTH HALVES ARE REQUIRED, and reading only the pcall flag was a
        -- measured freeze (S31 consolidation verifier). Bridge.show_spell_target_
        -- buttons SKIPS a unit whose GUID resolves to no live object -- silently
        -- and by design, without throwing -- so a scan that painted NOTHING
        -- returns ok = true. On a compelled slot the Cancel is suppressed and
        -- those buttons are the entire answer surface, so zero painted is a
        -- prompt with no live control at all: the exact freeze `mandatory` was
        -- built not to cause. It returns the count for this reason; a truthy
        -- pcall is not evidence that the picker is answerable.
        local ok, painted = pcall(Bridge.show_spell_target_buttons, valid_targets, why_entries)
        if not ok or (type(painted) == "number" and painted == 0) then
            compelled = nil
        end
    end

    -- S31 review F6: the second of the two sugar sites. Same clamp, same
    -- reason, and the same limitation -- see Phases._prompt_recall_spell_target
    -- and the note in _walk_target_slots' unit branch. The slot walk hands this
    -- function a SYNTH whose max_targets is already clamped, so this only ever
    -- fires for a def read straight off Spells.DEFINITIONS.
    local picker_max = def.max_targets
    if type(picker_max) ~= "number" or picker_max < 1 then
        picker_max = 1
    end

    State.set_pending_decision({
        type = "action_select_spell_target",
        player_key = pk,
        context = {
            card_name = card_name,
            -- S29 review: the slot walk used to pass its per-slot prompt in
            -- the card_name PARAMETER, which landed verbatim in
            -- context.card_name -- so the HUD double-named the spell and the
            -- field stopped being a CARD_DB key, which every other raiser of
            -- this type guarantees it is. Carry the label separately.
            prompt = opts.prompt,
            valid_targets = valid_targets,
            max_targets = picker_max,
            selected = {},
            -- S31, see the header. Absent unless a slot asks for it, so every
            -- other raise of this type renders and cancels exactly as before.
            -- ui.lua reads it to decide WHICH button to suppress: at
            -- max_targets <= 1 btn1 IS the Cancel, while above 1 btn1 is Done
            -- and btn2 is the Cancel.
            mandatory = compelled,
            -- S202: an order pick that is not a spell's (Tremor), named for
            -- the bot and the agent view: { source, damage }. Absent otherwise.
            order_pick = opts.order_pick,
            -- S241 (equip aid): a bearer slot's rows and the item its reason
            -- line names. Absent on every other picker.
            equip_aid = aid_rows,
            -- S261 review: the item is named whether or not its rows built (the bot's Call to Arms bearer fallback
            -- and the agent's item line read it; every rows reader gates on `equip_aid` itself).
            equip_aid_item = type(def.equip_aid_item) == "string" and def.equip_aid_item or nil,
        },
        -- 2026-08-04 Phase C Task 4 fix round 1, finding 1 (G1): a caller
        -- running this picker as a continuation under an advance-on-failure
        -- drain (e.g. Liastrum Transmuter, raised from on_unit_defeated)
        -- must supply on_refused, or a render failure here (the documented
        -- CLR/NRE class on unit target buttons) strands that caller's
        -- done() forever -- the slot is cleared but nothing ever resumes
        -- the drain. Nil-preserving pass-through: the default caller (the
        -- normal _action_spell flow) isn't running under a drain, so a nil
        -- on_refused here is exactly today's pre-existing behavior --
        -- set_pending_decision only invokes on_refused when it's present.
        on_refused = opts.on_refused,
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            -- S241: a bearer slot's rings and an enemy's outline go with it.
            if aid_rows and Bridge and Bridge.equip_aid_refresh then
                Bridge.equip_aid_refresh()
            end
            -- S31: the ONE decline teardown for this picker, so a compelled
            -- slot's re-raise and an ordinary cancel can never drift apart.
            -- With `compelled` nil this is `on_cancel()` byte for byte, which
            -- is what keeps the other seven callers unchanged.
            local function declined()
                if compelled then
                    if _bounded_reraise("action_select_spell_target", choice, "this target cannot be declined") then
                        Phases._prompt_spell_target(pk, card_name, def, opts)
                        return
                    end
                    if printToAll then
                        printToAll(
                            "[decision] action_select_spell_target: still declined after "
                                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                .. " re-prompts — cancelling this choice rather than asking again.",
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                    -- 🔴 NOT State.note_decision_gave_up, for the reason spelled
                    -- out at the sibling give-up in
                    -- Phases._prompt_spell_slot_choice: that signal means "no
                    -- prompt is up, nothing is queued, the callback will never
                    -- run", and none of it is true here -- on_cancel is the
                    -- walk's abort, which releases the dragged card and
                    -- re-prompts the action. Falls THROUGH to the shared
                    -- on_cancel below rather than calling its own.
                end
                on_cancel()
            end
            -- S50 W14: a composed answer is checked against THIS picker's own
            -- valid_targets / max before it reaches on_targets. The seat only
            -- ever sends painted, de-duplicated ids (main.lua
            -- onSpellTargetClick: `{ target_id }` at max 1, `{ targets =
            -- selected }` at max or via the Done button with >= 1 pick), so
            -- every refusal is a composed (bot) answer. Give-up: on_cancel,
            -- the same teardown as a cancel -- the flow continues, no signal.
            local function refused(why)
                if
                    _bounded_reraise(
                        "action_select_spell_target",
                        choice,
                        _safe_scalar(card_name) .. ": " .. tostring(why)
                    )
                then
                    Phases._prompt_spell_target(pk, card_name, def, opts)
                    return
                end
                if printToAll then
                    printToAll(
                        "[decision] action_select_spell_target: still refused after "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                            .. " re-prompts ("
                            .. _safe_scalar(card_name)
                            .. ") — cancelling this choice rather than asking again.",
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
                on_cancel()
            end
            local function checked(picked_ctx_choice)
                local picked, why = Phases._skill_answer_refusal({
                    valid_targets = valid_targets,
                    max_targets = picker_max,
                    min_targets = 1,
                    distinct = true,
                }, picked_ctx_choice)
                if why or not picked then
                    refused(why or "not a valid target")
                    return
                end
                on_targets(picked)
            end
            if choice == "cancel" then
                declined()
            elseif type(choice) == "table" and choice.targets ~= nil and type(choice.targets) ~= "table" then
                -- S50 W14 (1): `#` on a number THREW here on a compelled slot.
                refused("not a valid target")
            elseif type(choice) == "table" and choice.targets then
                -- ⚠️ AN EMPTY ARRAY IS A DECLINE IN ALL BUT NAME, AND ONLY A
                -- COMPELLED SLOT TREATS IT AS ONE. It is unreachable from a
                -- seat (main.lua's Done button no-ops at zero picks) and
                -- trivially reachable by a scripted driver. Gated on
                -- `compelled` because an OPTIONAL unit slot answers exactly
                -- this shape to skip itself -- Call to Arms' second slot does,
                -- under the "hand" mode -- and routing that to on_cancel would
                -- abort a cast the card allows.
                -- S50 W14 (2): the empty-array meaning is checked FIRST and is
                -- unchanged; only a non-empty answer is checked.
                if #choice.targets == 0 then
                    if compelled then
                        declined()
                    elseif not opts.on_targets then
                        -- S50 W14: on the DEFAULT cast path an empty answer has
                        -- no slot to skip -- Phases._action_spell(pk, card, {})
                        -- re-opened THIS picker as a fresh (streak-clearing)
                        -- raise, so a sender repeating it looped forever. The
                        -- seat never sends it (the Done button no-ops at zero
                        -- picks), so it is counted like any refused answer,
                        -- and the give-up is the cancel teardown.
                        refused("no target picked")
                    else
                        -- A FRESH empty table, never the answer's own: `#` can
                        -- read 0 on a holey array, and nothing past that
                        -- border may ride along to the caller.
                        on_targets({})
                    end
                else
                    checked({ targets = choice.targets })
                end
            elseif type(choice) == "table" and choice.target_id then
                checked({ target_id = choice.target_id })
            else
                -- Review fix (minor): every resolution path must land on
                -- exactly one of the two callbacks. Pre-existing callers
                -- only ever produced one of the three shapes above, so this
                -- was unreachable in practice; but opts.on_cancel is now a
                -- caller-supplied continuation (Task B3 piece 4), and a
                -- silently dropped continuation means that caller's flow
                -- never resumes (pending_decision is already cleared by
                -- resolve_decision, so nothing will ever re-raise it).
                declined()
            end
        end,
    })
    if aid_rows and Bridge and Bridge.equip_aid_refresh then
        Bridge.equip_aid_refresh()
    end
end

-- =========================================================
-- S29: the typed multi-slot answer protocol
-- =========================================================
--
-- WHY THIS EXISTS. The seat could compose exactly three answer shapes for a
-- spell, all three in main.lua -- CITED BY FUNCTION, NOT BY LINE, because
-- main.lua moves under this comment (S30 fix round F8 found four of its four
-- line citations stale at once):
--   * a card drag carrying no targets field at all -- `_handle_action_card_drop`,
--     `UI_Decision.resolve({ action = "spell", card_name = card_name })`;
--   * a single unit id -- `onSpellTargetClick`, the `max_targets <= 1` arm's
--     `UI_Decision.resolve({ target_id = uid })`;
--   * an array of unit ids accumulated when max_targets > 1 -- the same
--     function's `UI_Decision.resolve({ targets = ctx.selected })`.
-- The resolver layer was
-- authored expecting eight: unit ids, mode strings, item names, board
-- positions, card names, player keys, terrain guids and die values. That
-- mismatch is ONE architectural gap, not N card bugs, and it is why 41 of 75
-- printed spells cannot deliver their effect from a seat.
--
-- The shape: an ordered `target_slots` list on the def. `target_filter` /
-- `max_targets` stay untouched as the one-slot sugar, so none of the channels
-- and swifts that already work change at all -- the same discipline that let
-- S28 add `resolver_done` as a FIFTH parameter and touch none of 23 resolvers.
--
-- CONTRACTS THIS OBEYS, each of which cost something to learn. (Cited by
-- FUNCTION plus a quoted fragment throughout: S30's fix round found every one
-- of the eleven line citations in this file's S29/S30 comment blocks had
-- already drifted, in a diff two sessions old.)
--  * Collect every slot's answer first and commit ONCE at the end. Between
--    slots the pending_decision slot is empty (State.resolve_decision does
--    `State.pending_decision = nil` BEFORE invoking the callback, which is what
--    makes the chain legal at all) -- but anything that raises a decision
--    mid-walk would plain-clobber the next slot with no callback, no on_refused
--    and nothing printed (State.set_pending_decision's `local displaced =
--    State.pending_decision` branch drops any displaced entry that is not
--    `_queued`). So the walk does NO engine work until the last slot resolves.
--  * Compute each slot's candidates HERE, before delegating.
--    Phases._prompt_spell_target pcalls _get_valid_spell_targets and coerces a
--    throw to {} (`if not ok_targets then valid_targets = {} end`), which lands
--    in the same branch as a legitimately empty list -- so a transient fault is
--    indistinguishable from "no valid targets" unless the caller looked first.
--  * Thread on_refused down every slot. It is attached per-decision
--    (Phases._prompt_spell_target's `on_refused = opts.on_refused`) and does
--    NOT propagate through recursion; slots 2..N are raised from inside
--    resolve_decision's pcall, which advances nothing.
--    S30 A1: every slot's refusal now lands on `abort_refused`, which prefers
--    the CALLER's opts.on_refused and only falls back to `abort`. A refusal and
--    a cancellation are different events with different teardowns at five of
--    the six cast doors, and this walk is the shared seam between them.
--  * One-shot the terminal ACROSS slots. _resolved/_refused are
--    per-decision-life, so the chain-level guard has to be ours.
--  * Never hand {} to the default on_targets -- _action_spell re-enters the
--    picker when target_filter is set and #targets == 0: an infinite re-prompt.
--  * Build a fresh context per slot; main.lua's `onSpellTargetClick` mutates
--    `ctx.selected` in place, so a reused table inherits the previous slot's
--    accumulation.

---S73 (the replay seam): the SYNTH a unit slot hands the candidate scan --
---moved verbatim out of `Phases._walk_target_slots`' unit branch so that
---`Spells.slot_accepts` (and the walk's `opts.fixed` validation) evaluate a
---slot through the ONE copy of its filters the picker paints from. Returns the
---synth, or nil plus the message the walk aborts with.
---@param card_name string
---@param def table
---@param slot table a `kind = "unit"` target_slots entry
---@param i number the slot's index
---@param answers table the flat answers so far (positional)
---@param per_slot table what each earlier slot contributed
---@param trigger_context table|nil
---@param pk string the walking seat
---@return table|nil synth
---@return string|nil why
function Phases._unit_slot_synth(card_name, def, slot, i, answers, per_slot, trigger_context, pk)
    local function resolve_field(v)
        return Phases._resolve_slot_field(v, answers, per_slot, trigger_context, pk)
    end
    -- S31 review F8: a non-function predicate is an AUTHORING mistake
    -- and has to be named as one. Under the per-candidate pcall in
    -- _get_valid_spell_targets a string or table `candidate_filter`
    -- throws for EVERY unit, every candidate is rejected, and the seat
    -- is told "No valid targets" -- a rules-shaped refusal for a typo,
    -- on a cast the seat has already dragged the card for. Checked once,
    -- before the scan, rather than once per unit.
    if slot.candidate_filter ~= nil and type(slot.candidate_filter) ~= "function" then
        return nil,
            ("Target slot " .. i .. " of " .. tostring(card_name) .. " has a candidate_filter that is a " .. type(
                slot.candidate_filter
            ) .. ", not a function")
    end
    if def.candidate_filter ~= nil and type(def.candidate_filter) ~= "function" then
        return nil,
            (
                tostring(card_name)
                .. " has a candidate_filter that is a "
                .. type(def.candidate_filter)
                .. ", not a function"
            )
    end
    -- S31 latent fix: `resolve_field(slot.max_targets) or 1` was written
    -- to mean "absent -> 1", but ZERO IS TRUTHY in Lua, so a max_targets
    -- FUNCTION that computes 0 (an ally count that narrowed to nothing,
    -- say) sailed straight through into context.max_targets.
    --
    -- ⚠️ WHAT A 0 ACTUALLY DID, MEASURED (S31 close-out) -- an earlier
    -- draft of this comment claimed it painted a zero-arity selector and
    -- left onDecisionBtn1 refusing every submission. IT DID NOT. Every
    -- consumer of context.max_targets guards with `<= 1` or `> 1`
    -- (main.lua's three click handlers at :1433, :1507 and :1654;
    -- ui.lua's three renderers at :3685, :3714, :3824), and 0 satisfies
    -- the single-select arm of all six. A 0 therefore behaved EXACTLY
    -- like a 1: resolve on the first click, "SELECT TARGET for ..."
    -- painted, no "0/0" anywhere. Verified with a control (1 resolves)
    -- and a contrast (2 accumulates) so the probe could tell arities
    -- apart.
    --
    -- So this clamp is NOT a bug fix -- it makes an accidental
    -- equivalence an explicit one, which is worth having because the
    -- accident depends on six separate call sites all choosing `<= 1`
    -- over `< 1`. THE ARM THAT EARNS ITS KEEP IS THE NON-NUMBER ONE: a
    -- pcall'd fault in resolve_field returns nil and a mistyped field
    -- returns a string, and either reaches ui.lua's `max > 1` and throws
    -- comparing a number with a non-number -- one layer away from the
    -- author's mistake. The old `or 1` caught the nil; a bare `< 1` test
    -- would not have.
    --
    -- ⚠️ THE PARAGRAPH THAT USED TO SIT HERE WAS WRONG, and S31's review
    -- round measured it wrong. It justified leaving `def.max_targets or 1`
    -- unclamped at Phases._prompt_spell_target and on the recall path by
    -- claiming "a literal 0 is indistinguishable from a 1 at every
    -- consumer". That holds for the consumers of the PICKER's
    -- context.max_targets (main.lua's three click handlers, ui.lua's
    -- three renderers, plus three more `> 1` reads in ui.lua's HUD
    -- button block -- every one of them `<= 1` / `> 1`). It does NOT
    -- hold for the consumers of `def.max_targets` itself:
    -- effects/spells.lua's multi_damage resolver does
    -- `local max = def.max_targets or #targets` and then
    -- `math.min(max, #targets)`, which a 0 makes 0 -- the damage loop
    -- never runs and the spell hits nobody at full echo.
    --
    -- 🔴 AND CLAMPING THE SUGAR PATH DOES NOT FIX THAT. Both sugar sites
    -- are now clamped (see the two `picker_max` locals), but they only
    -- decide the PICKER's arity; the resolver reads `def.max_targets`
    -- off the def directly and never sees the clamp. So the clamp buys
    -- the same thing this one does -- an explicit arity instead of an
    -- accidental equivalence -- and nothing more. A def authoring a
    -- literal 0 is still an authoring bug that resolves to no damage,
    -- and the place to catch it is effects/spells.lua (Stage B's file),
    -- not here. No shipped def authors one today: the only top-level
    -- max_targets in effects/spells.lua is a 2.
    local want = resolve_field(slot.max_targets)
    if type(want) ~= "number" or want < 1 then
        want = 1
    end
    -- S30 W4: SLOT FIRST, DEF AS THE FALLBACK -- the same precedence the
    -- five cast doors now use for target_slots over target_filter.
    --
    -- These three are LEGALITY filters, not UI sugar:
    -- _get_valid_spell_targets reads them off the DEF
    -- (Spells.passes_faction_filter / passes_rank_filter / the
    -- card_type_exclude test), so the sugar path enforces a def-level
    -- one and, until this line, the walk path silently dropped it. That
    -- is the same "one card, two rules depending on the door" defect S30
    -- exists to close, one level down -- and it would have shipped the
    -- first time a def carrying one was migrated to slots. No shipped
    -- def hits it today (neither Shatter nor Rites of Healing declares
    -- any of the three), so this is a fence, not a repair.
    --
    -- ⚠️ EXACTLY WHAT `or` BUYS, and no more (S30 fix round F8c: the
    -- previous sentence claimed a slot "deliberately filters differently
    -- from its parent stays enforceable", which overstates it). A slot
    -- can only NARROW: it substitutes its own value where it names one,
    -- and inherits the def's otherwise. `or` cannot express "this slot
    -- deliberately has NO legality filter" -- a nil slot field is
    -- indistinguishable from an absent one -- so a slot can never WIDEN
    -- past its def. If a def-level filter ever needs opting out of
    -- per-slot, that needs a sentinel value, not this expression.
    --
    -- 🔴 THAT LAST SENTENCE IS TRUE OF THE THREE STRING FIELDS ONLY, and
    -- `candidate_filter` used to break it (S31 review F4). Substitution
    -- is only narrowing while the two values are ALTERNATIVES; two
    -- arbitrary predicates are CONJUNCTS, so a slot that added its own
    -- dropped the def's entirely and widened past it. Measured: a def
    -- predicate rejecting u1 plus a slot predicate accepting everything
    -- offered u1. The code's own two authoring examples -- "never the
    -- caster" at def level, "adjacent to the unit slot 1 named" at slot
    -- level -- are exactly the pair that could not be composed. So
    -- candidate_filter is now the ONE field in this block that composes
    -- (def AND slot) instead of overriding; the three legality strings
    -- keep the `or`.
    local slot_cf = slot.candidate_filter
    local def_cf = def.candidate_filter
    local composed_cf = nil
    -- S271 fix round 2: one plain table for the life of THIS slot build, passed
    -- to the predicates as their sixth argument, so a costly one (Rush of
    -- Salvation's landing probe) can keep its verdict per unit across the
    -- build's scans instead of in a module-level memo.
    local scan_cache = {}
    if slot_cf or def_cf then
        composed_cf = function(unit_id)
            -- S33 Stage F: `trigger_context` fifth. Optional by
            -- construction -- every existing predicate declares four
            -- parameters and simply ignores it.
            -- S241 (equip aid): a refusal's reason (second value) and the
            -- unit behind it (third) pass through to _get_valid_spell_targets.
            if def_cf then
                local keep, why, blocker_id = def_cf(unit_id, answers, per_slot, pk, trigger_context, scan_cache)
                if not keep then
                    return false, why, blocker_id
                end
            end
            if slot_cf then
                local keep, why, blocker_id = slot_cf(unit_id, answers, per_slot, pk, trigger_context, scan_cache)
                if not keep then
                    return false, why, blocker_id
                end
            end
            return true
        end
    end
    -- 🔴 S31 review, SECOND ROUND. These four are resolved HERE rather
    -- than inline in the table below, because a keyed table field
    -- truncates a multiple return to one value and so silently DISCARDS
    -- the fault flag `resolve_field` returns. With it discarded, a
    -- `filter` FUNCTION that threw arrived as nil and was then reported
    -- as "has no target filter, so nothing can be picked" -- confidently
    -- false, since the author did supply one, and more likely to send
    -- them hunting in the wrong place than the vaguer message it
    -- replaced. A thrown `faction_filter` was worse than wrong: its `or`
    -- tail fell back to the DEF's value, so the slot quietly WIDENED to
    -- whatever the def allowed. Same disease F3 cured on `options`, at
    -- its four sibling fields.
    local s_filter, filter_faulted = resolve_field(slot.filter)
    local s_faction, faction_faulted = resolve_field(slot.faction_filter)
    local s_rank, rank_faulted = resolve_field(slot.rank_filter)
    local s_exclude, exclude_faulted = resolve_field(slot.card_type_exclude)
    if filter_faulted or faction_faulted or rank_faulted or exclude_faulted then
        return nil, ("Could not compute the target filters for " .. tostring(card_name))
    end
    local equip_aid_item = resolve_field(slot.equip_aid)
    if type(equip_aid_item) ~= "string" or equip_aid_item == "" then
        equip_aid_item = nil
    end
    local synth = {
        target_filter = s_filter,
        max_targets = want,
        faction_filter = s_faction or def.faction_filter,
        rank_filter = s_rank or def.rank_filter,
        card_type_exclude = s_exclude or def.card_type_exclude,
        requires_attack_target = slot.requires_attack_target,
        -- S31: an arbitrary narrowing predicate, for the candidates the
        -- four-string filter vocabulary cannot name -- "an ally OTHER
        -- than the caster", "an enemy adjacent to the unit slot 1
        -- picked". Closed over the answers so far, which is what makes
        -- the second of those expressible at all.
        --
        -- 🔴 IT RIDES ON THE SYNTH, and is applied inside
        -- _get_valid_spell_targets, deliberately. The walk computes its
        -- own candidate list eight lines below, but
        -- Phases._prompt_spell_target RECOMPUTES the list from this same
        -- synth to decide what to paint. Filtering only the walk's copy
        -- would narrow the empty-list CHECK and leave the painted picker
        -- wide open -- strictly worse than not filtering at all, because
        -- the rejected unit is then clickable and the answer reaches the
        -- resolver looking legal.
        --
        -- ⚠️ CALLED AT LEAST TWICE PER CANDIDATE PER SLOT, so an author
        -- predicate MUST BE PURE (S31 review F10). The two scans below
        -- are the reason: the walk runs one to tell an empty candidate
        -- list from a faulted one, and _prompt_spell_target runs the
        -- identical scan again to decide what to paint. Counted: two
        -- units on the board, four predicate calls. Anything that
        -- counts, spends or mutates in here will do it twice.
        --
        -- Both conjuncts are called with the SAME four arguments
        -- (unit_id, answers, per_slot, pk), and _get_valid_spell_targets
        -- calls a bare def-level predicate with that shape too -- only
        -- the two walk-dependent arguments are nil there. Before S31's
        -- review the two paths disagreed (four arguments here, one
        -- there), so promoting a working slot predicate to the def level
        -- -- which "slot first, def as the fallback" invites -- silently
        -- handed it a nil `answers`, and the index threw for every unit.
        candidate_filter = composed_cf,
        -- S241 (equip aid): a slot whose pick is the bearer of an item names
        -- that item (`equip_aid`, a literal or a function of the answers so
        -- far: Barter's revealed item, Call to Arms' "the revealed item").
        -- Phases._prompt_spell_target then rings the units, paints a hover area on
        -- the refused ones and counts them. A fault or a non-string is no aid.
        equip_aid_item = equip_aid_item,
    }
    return synth
end

---A slot field may be a literal or a function of the answers so far (see the
---walk's `resolve_field`, which delegates here). Module-level since S73 so
---`Phases._unit_slot_synth` resolves fields exactly as the walk does.
---@param v any literal, or a function of (answers, per_slot, trigger_context, pk)
---@return any value nil both when the field is absent and when it faulted
---@return boolean faulted true ONLY when a function field threw
function Phases._resolve_slot_field(v, answers, per_slot, trigger_context, pk)
    if type(v) == "function" then
        local ok, out = pcall(v, answers, per_slot, trigger_context, pk)
        if not ok then
            return nil, true
        end
        return out, false
    end
    return v, false
end

---S273 (rules 7.3: "1. Declare spell and spend echo. 2. Declare targets for the
---first sentence"): does prompting `slot` COMMIT the cast? True for a slot the
---OTHER seat answers (Dilemma of Fate's mode: "An opponent chooses an effect")
---and for a slot that reveals a hidden pile (Mind Harvest: "Look at an
---opponent's hand"). Asked before payment, either one hands the caster
---information it could then walk away from for free (a Cancel, a Soul
---Sacrifice decline). The walk therefore stops in front of such a slot, the
---door pays, and the cast's paid stage resumes the walk from it
---(Phases.resume_deferred_walk).
---S276 (owner ruling 2026-12-21, "pay first everywhere"): also a look at the
---caster's own deck top (a `peek` source -- Hunter's Sense, Choice of Brutality
----- or a slot that declares `looks_at_deck`, Rewrite Destiny's arrangement) and
---a die roll (a `roll` slot -- Chaotic Bargain, Fortune's Favor). This overrules
---the S34 "roll before echo" ruling of Fortune's Favor.
---@param slot table|nil
---@return boolean
function Phases.slot_commits_cast(slot)
    if type(slot) ~= "table" then
        return false
    end
    return slot.answered_by == "opponent"
        or slot.reveal_hidden == true
        or slot.kind == "roll"
        or slot.source == "peek"
        or slot.looks_at_deck == true
end

---S273: the walks stopped in front of a committing slot:
---`{ pk, card_name, answers, resume = fn(on_done), dispatching?, paid?, prompt? }`, KEYED BY `answers` -- the
---very table the walk handed its door (the door passes it on to the cast unchanged), so the paid stage finds its
---walk by identity. S276 fix round (A-B1): keyed by the answers table, not by the seat, so two held casts of one
---seat coexist (a Hunter's Sense waiting on its counter window while the same seat's Fortune's Favor answers a
---Spellbreaker shot's roll); a second record of a seat used to REPLACE the first, which then resolved paid with no
---answers. A record leaves on resume, and on a refusal (Phases.drop_deferred_walk: Spells.play_spell's refusals,
---Liastrum Transmuter's own, the doors' cancels). While a record of the seat is LIVE (Phases.deferred_walk_live:
---not paid yet) a second deferral by the same seat is refused; an unpaid record that is not live (a door that
---refused on a path that does not drop it) is purged when the seat defers again.
Phases._deferred_walks = {}

---S276 fix round (A-B1): the paid stage of a cast marks its held walk paid (the doors call this right after the
---payment), so the record no longer reads as a cast still being paid for (Phases.deferred_walk_live).
---@param targets table|nil
function Phases.mark_deferred_paid(targets)
    if type(targets) ~= "table" then
        return
    end
    for _, rec in pairs(Phases._deferred_walks) do
        if rawequal(rec.answers, targets) then
            rec.paid = true
            return
        end
    end
end

---S273 fix round (F6): forget the deferred walk `targets` belongs to -- its
---door refused the cast, so it is never resumed. Returns whether one was found.
---@param targets table|nil
---@return boolean dropped
function Phases.drop_deferred_walk(targets)
    if type(targets) ~= "table" then
        return false
    end
    for key, rec in pairs(Phases._deferred_walks) do
        if rawequal(rec.answers, targets) then
            Phases._deferred_walks[key] = nil
            return true
        end
    end
    return false
end

---S273 fix round (F4): is one of `pk`'s deferred walks still waiting for its
---cast to be paid? Yes while its door is still dispatching (the synchronous
---part), and while any prompt other than the action menu is up -- its payment
---may take several prompts in turn (a Catalyst or reducer offer, then Soul
---Sacrifice: S276 fix round 2 restored this S273 rule after an identity match on
---the first prompt let a second cast purge the record at the second prompt).
---S276 fix round (A-B1): a PAID record (Phases.mark_deferred_paid) is never live
----- it waits on its counter window, not on a payment -- so two held casts of one
---seat coexist; and a record that is neither paid nor waiting on a prompt when
---its door returns is dropped there (the walk's defer), so no stale record makes
---a later prompt read as a payment. Returns the live record as the second value.
---@param pk string
---@return boolean live
---@return table|nil rec
function Phases.deferred_walk_live(pk)
    local d = State.pending_decision
    for _, rec in pairs(Phases._deferred_walks) do
        if rec.pk == pk and not rec.paid then
            if rec.dispatching then
                return true, rec
            end
            if type(d) == "table" and d.type ~= "action_choose_action" then
                return true, rec
            end
        end
    end
    return false, nil
end

---S273: is `targets` the partial answers of a walk waiting to resume after the
---payment?
---@param targets table|nil
---@return boolean
function Phases.has_deferred_walk(targets)
    if type(targets) ~= "table" then
        return false
    end
    for _, rec in pairs(Phases._deferred_walks) do
        if rawequal(rec.answers, targets) then
            return true
        end
    end
    return false
end

---S273: resume the walk `targets` belongs to, now that its cast is paid. The
---remaining slots are asked COMMITTED: every prompt is compelled (no Cancel,
---save a slot whose decline is printed as a choice -- `decline_skips`), and an
---abort -- nothing to pick, a fault, an unrenderable prompt -- ends the walk with
---the answers it has: the paid cast resolves on what it was given ("Ignore
---invalid targets", 7.3). S273 fix round (F1): a list slot the OTHER seat
---answers is the exception -- an answer that never comes takes the first
---printed option (by_default in the walk), so the opponent cannot annul a paid
---cast by not answering. The answers are appended to `targets` in place;
---`on_done()` runs exactly once when the walk ends. Returns false (and calls
---nothing) when `targets` has no deferred walk.
---@param targets table|nil
---@param on_done fun()
---@return boolean resumed
function Phases.resume_deferred_walk(targets, on_done)
    if type(targets) ~= "table" then
        return false
    end
    for key, rec in pairs(Phases._deferred_walks) do
        if rawequal(rec.answers, targets) then
            Phases._deferred_walks[key] = nil
            rec.resume(on_done)
            return true
        end
    end
    return false
end

---Walk a def's ordered target_slots, collecting one answer per slot, and cast
---once at the end with the flattened array the resolver expects.
---
---S273: a slot that commits the cast (Phases.slot_commits_cast) is not asked
---here. The walk stops in front of it and hands its door the answers so far, as
---if it had finished; the door pays and casts as always, and the cast's paid
---stage resumes the walk (Phases.resume_deferred_walk). `opts.no_defer` asks
---every slot now (a replay, which pays nothing). `opts.no_resume` (S273 fix
---round, F5) is for a door that cannot resume a held walk: `true` refuses every
---committing slot (a skill's `def.slots`, Phases._prompt_skill_slots); a
---predicate refuses only the slots it names (S276: the reactive swift door
---resumes a held roll or deck look and refuses a hidden-hand or routed slot). A
---refused slot aborts the walk through on_cancel, nothing spent, no record kept.
---Every other door resumes (the channel door, the proactive swift door -- the
---hand, the proactive window, Echo of Sarstan -- and Spell Recall).
---@param pk string caster's player key
---@param card_name string
---@param def table spell definition carrying `target_slots`
---@param opts? table {on_targets?: fun(targets: table), on_cancel?: fun(), on_refused?: fun(),
---  trigger_context?: table, fixed?: table<number, any>}
---  fixed       — S73: `{ [k] = value }` pre-answers slot k: validated by that
---                slot's own filter (an illegal value aborts the walk through
---                on_cancel), never prompted, and seen by every later slot's
---                filter as an ordinary answer. One value per fixed slot.
---  on_targets  — the flattened positional answers array; omit for the normal
---                _action_spell cast.
---  on_cancel   — the player declined, or a slot had nothing to offer. Omitting
---                it takes the default: release a dragged card, re-prompt.
---  on_refused  — a slot's decision could not be RENDERED (the CLR/NRE class).
---                Distinct from on_cancel by design; omitting it falls through
---                to the on_cancel path.
function Phases._walk_target_slots(pk, card_name, def, opts)
    opts = opts or {}
    local slots = (def and def.target_slots) or {}
    -- 🔴 S33 STAGE F -- THE TRIGGER CONTEXT, THREADED EXPLICITLY.
    --
    -- Four reaction cards write their filter in terms of the event that opened
    -- the window: Shifting Winds ("within 6 inches of the ORIGINAL TARGET"),
    -- Arcane Mirroring ("an ally that could perform the kind of action that
    -- resolved" -- Spells.mirror_candidate_ok, since S57), Rush of
    -- Salvation and Price of Devotion. Nothing in this walk could see that.
    --
    -- ⚠️ A PARAMETER, NOT `SpellsSwift.open_reaction()`, AND THAT ACCESSOR IS THE
    -- TRAP. It looks like the seam and it is a file-local global: until S33 Stage
    -- A3 it was assigned AFTER the availability scan, so a filter reading it saw
    -- nil while the scan decided whether to OFFER the card and the real context
    -- while the walk decided what to PAINT. Two sides answering the same question
    -- differently is precisely the failure `SpellsSwift.is_reaction_live` exists
    -- to prevent. A3 fixed the ordering; passing it explicitly means the scan, the
    -- paint and the liveness probe are provably handed the same value rather than
    -- sharing mutable module state.
    --
    -- nil everywhere except a reaction: this is an OPTIONAL fifth argument to the
    -- author predicates, so every existing four-argument filter is unchanged.
    local trigger_context = opts.trigger_context
    -- S140 fix round (M-1): WHERE THE CAST CARD IS while the walk runs, for a
    -- card_name filter that must not count the cast copy as a held card
    -- (Chaotic Bargain's "discard a card"). The seventh argument to
    -- `card_filter`. Default: in the hand (Phases._action_spell, and the doors
    -- that put the card in the hand before walking -- Chaotic Impulse, Echo of
    -- Sarstan, Rippling Potential, Spell Plunder). A door that walks while the
    -- card is elsewhere (Runefold, Spell Recall: the discard) passes
    -- `cast_from_hand = false`.
    local cast_info = { in_hand = opts.cast_from_hand ~= false }

    local answers = {} -- flat, positional -- exactly what the resolver reads
    local per_slot = {} -- what each slot contributed, for `on_slot` back-refs
    local told_notes = {} -- S205 fix round: each slot `refused_note` is said once a walk
    local settled = false
    -- S273: true once the cast is paid and the walk resumed (Phases.resume_deferred_walk).
    local committed = false

    local function abort(reason)
        if settled then
            return
        end
        settled = true
        -- S193 (R-H2): every reason names the cast card, which the walk has
        -- not yet played -- the caster's line only.
        if reason then
            Phases._tell_seat(pk, reason, { r = 1, g = 0.4, b = 0.4 })
        end
        if opts.on_cancel then
            opts.on_cancel()
        else
            -- S29 stranded-card fix, same shape as the picker's default
            -- on_cancel: every abort() exit (slot cancel, empty pick on a
            -- mandatory slot, a refusal with no caller on_refused, no
            -- candidates/modes/items, compute fault, unsupported slot kind, the
            -- empty-answers guard) lands here,
            -- and the walk does NO engine work until the last slot resolves --
            -- so nothing has been mutated and the dragged card is ours to send
            -- home. Gated on the default branch only, mirroring the picker, so
            -- a future non-drag caller supplying its own on_cancel cannot yank
            -- an outer cast's captured card. The walk's own three nested
            -- pickers pass this abort AS their on_cancel, which is why the
            -- picker's default closure cannot also fire: exactly one release.
            if Bridge and Bridge.release_spell_drop then
                Bridge.release_spell_drop()
            end
            Phases._prompt_action()
        end
    end

    -- S30 A1: a REFUSED render is not a cancellation, and the two are not
    -- interchangeable at the opts boundary. The @param has always documented
    -- `on_refused`, but the body only ever consulted `opts.on_cancel`: every
    -- slot kind wired its refusal straight to `abort(nil)`, so `opts.on_refused`
    -- was NEVER READ. Harmless while the sole caller passed no opts at all;
    -- wrong the moment the five sibling cast doors started passing their own,
    -- because their two teardowns genuinely differ. Chaotic Impulse's on_cancel
    -- pushes the revealed card back onto the deck and then discards it
    -- (effects/legacies.lua) while its on_refused merely finishes -- routing a
    -- refusal into on_cancel would put a card the player never declined into
    -- the discard pile.
    --
    -- Same `settled` latch as abort (a refusal and a callback are already
    -- mutually exclusive per-decision, but the chain-level guard is ours), and
    -- with no caller value it falls through to abort(nil) BYTE FOR BYTE -- so
    -- the walk's original sole caller, which supplies nothing, keeps today's
    -- exact behaviour including the default branch's Bridge.release_spell_drop.
    local function abort_refused()
        if settled then
            return
        end
        if opts.on_refused then
            settled = true
            opts.on_refused()
            return
        end
        abort(nil)
    end

    local function finish()
        if settled then
            return
        end
        -- S29 review: the header used to claim this guard existed. It did not.
        -- _action_spell's target_slots branch is tested BEFORE the
        -- target_filter one, so handing it an empty array re-enters the walk
        -- synchronously -- a stack overflow, not the "infinite re-prompt" the
        -- comment described. Unreachable with the shipped defs (both leading
        -- slots are mandatory); it becomes reachable the first time an author
        -- puts `optional` on a LEADING slot, which is the documented pattern
        -- for the remaining spells. Scoped to the default branch: once the
        -- sibling cast paths pass their own on_targets, an empty array is a
        -- legitimate "this spell degrades to no targets" answer for them.
        if not opts.on_targets and #answers == 0 then
            abort("Nothing to target for " .. tostring(card_name))
            return
        end
        settled = true
        if opts.on_targets then
            opts.on_targets(answers)
        else
            Phases._action_spell(pk, card_name, answers)
        end
    end

    ---Slot fields may be a literal or a function of the answers so far, so a
    ---later slot can depend on an earlier one (Rites of Healing's ally count
    ---is 1 in "single" mode and 3 in "multi").
    ---
    ---S31 review F3: the SECOND return exists because "the function threw" and
    ---"the function returned nil" used to arrive as the SAME bare nil, and for
    ---the two option-list kinds `... or {}` then dropped a faulted field into
    ---the same branch as a legitimately empty list. MEASURED on an `optional`
    ---card_name slot whose options fn indexed a nil answer: zero messages
    ---printed, the walk stepped straight past the slot, and the cast went
    ---through with the answers array one entry short. Callers that want only
    ---the value keep taking one return and are unchanged byte for byte.
    ---@param v any literal, or a function of (answers, per_slot)
    ---@return any value nil both when the field is absent and when it faulted
    ---@return boolean faulted true ONLY when a function field threw
    local function resolve_field(v)
        -- S33 Stage F: `trigger_context` third, after the two positional
        -- arguments every existing field function already declares.
        --
        -- S35 Stage B (A1): `pk` FOURTH -- the seat whose walk this is,
        -- which is NOT State.active_player: quickened channels and
        -- reaction walks run at a non-active pk, so a field function that
        -- needs the answering seat takes this argument rather than reads
        -- the active player. Arity-safe: Lua ignores extra arguments on a
        -- fixed-arity function and no def FIELD is variadic (grep-verified:
        -- the one `...` parameter list in effects/ is spells_swift's
        -- once() CPS wrapper, which is not a slot field).
        --
        -- S73: the body is Phases._resolve_slot_field, shared with
        -- Phases._unit_slot_synth (the unit branch's filters, now also read by
        -- Spells.slot_accepts and the `opts.fixed` validation).
        return Phases._resolve_slot_field(v, answers, per_slot, trigger_context, pk)
    end

    ---Drop the option entries the card-pick panel cannot paint (S31 review F7).
    ---
    ---`#options == 0` is NOT the panel's paintability predicate.
    ---`UI_Decision._show_card_pick_panel` keeps an entry only if it resolves a
    ---LABEL, and ui.lua's file-local `_slot_entries` builds that label from
    ---`opt.label or opt.value` -- so `{ value = answers[1], label = answers[1] }`,
    ---the natural shape after an EARLIER optional slot skipped and left
    ---answers[1] nil, is one entry by `#` and zero entries to the panel.
    ---MEASURED: the prompt IS raised, the panel prints "has no valid entries",
    ---hides itself and returns false -- and `UI_Decision.show` ignores its
    ---handler's return and answers true regardless, so main.lua does not treat
    ---that as a refusal either. The decision just sits there with the backstop
    ---line and a Cancel button.
    ---
    ---A value-less entry is unresolvable even when it DOES paint: for
    ---`{ value = nil, label = "x" }` the panel paints "x" and resolves the
    ---LABEL as the answer, while `_prompt_spell_slot_choice` builds its `valid`
    ---set as `valid[type(opt) == "table" and opt.value or opt]` -- which with a
    ---nil value keys the ENTRY TABLE, so no string the seat can click will ever
    ---match and the pick lands in the cancel branch. Filtering on the value
    ---covers both shapes.
    ---
    ---Costs nothing on the enumeration path: a pile read only ever inserts
    ---`{ value = name, label = name }` with a non-nil name.
    ---@param list table[] authored option entries
    ---@return table[] entries the panel can both paint and resolve
    ---⚠️ Spelled with an `if`, NOT the `type(opt) == "table" and opt.value or opt`
    ---idiom the two readers of this list use. That idiom is exactly what hides
    ---the defect: on a table entry whose `value` is nil the `and` arm is nil and
    ---the expression FALLS THROUGH to `opt`, so the entry table itself becomes
    ---the "value" -- always non-nil, so the guard passes and nothing is dropped.
    ---MEASURED: the first draft of this function used the idiom and let
    ---`{ value = nil, label = nil }` straight through.
    local function paintable_options(list)
        local kept = {}
        for _, opt in ipairs(list or {}) do
            local value
            if type(opt) == "table" then
                value = opt.value
            else
                value = opt
            end
            if value ~= nil then
                table.insert(kept, opt)
            end
        end
        return kept
    end

    ---S31: which SEAT answers a slot. `Phases._prompt_spell_slot_choice` uses
    ---its `pk` argument for exactly one thing -- `player_key` on the pending
    ---decision -- and `player_key` is what every ownership gate in ui.lua reads
    ---(_prompt_owner_ok, the seat badge, the visibility colour). So routing a
    ---prompt to the other seat is entirely a matter of handing it the other key;
    ---no signature change, and the walk keeps owning every continuation, so the
    ---answer still lands in the CASTER's flow.
    ---
    ---Needed by the modal spells whose mode the DEFENDER picks (Dilemma of
    ---Fate: "an opponent chooses an effect for you to resolve"). Absent /
    ---"caster" is today's behaviour byte for byte.
    ---
    ---🔴 NOT for "your opponent names a card in your deck" -- this docstring
    ---recommended exactly that shape by name until S31's review measured what
    ---it does. A card_name slot enumerates a pile and PAINTS ONE BUTTON PER
    ---DISTINCT CARD IN IT; pointed at the caster's own deck or hand and
    ---answered by the opponent, it hands that seat the decklist. Measured:
    ---player1.deck = {Twin Flames, Bone Shard, Twin Flames} raised
    ---`action_select_spell_slot_card_name` at `player_key = player2` offering
    ---"Twin Flames, Bone Shard" -- a blind naming that succeeds every time, and
    ---a permanent reveal. The card_name branch refuses that combination now;
    ---an author who genuinely wants a blind naming supplies `slot.options`,
    ---which takes a fixed catalogue and reads no pile.
    ---@param slot table
    ---@return string player_key the seat that must answer this slot
    local function asker(slot)
        if slot.answered_by == "opponent" then
            return pk == "player1" and "player2" or "player1"
        end
        return pk
    end

    ---S273 fix round (F1; developer's ruling under delegation, docs/decisions.md):
    ---once the cast is PAID (a committed walk), a list slot the OTHER seat answers
    ---is not allowed to end the cast with nothing. Its answer that never comes --
    ---declines until the bounded give-up, a junk answer, a prompt that cannot
    ---render -- takes the FIRST printed option instead (the option the built-in
    ---bot answers first), said in plain words in the chat and the game log. Dilemma
    ---of Fate: "An opponent chooses an effect for you to resolve", ruled S31 "No
    ---decline -- must choose". Returns the continuation, or nil when the slot is
    ---not such a slot (before the payment, or the caster's own slot: unchanged).
    ---@param slot table
    ---@param options table[] the painted options, first first
    ---@param accept fun(values: table)
    ---@return fun()|nil
    local function by_default(slot, options, accept)
        if not committed or asker(slot) == pk or type(options) ~= "table" then
            return nil
        end
        local first = options[1]
        local value, label = first, nil
        if type(first) == "table" then
            value, label = first.value, first.label
        end
        if value == nil then
            return nil
        end
        return function()
            if settled then
                return
            end
            local who = asker(slot)
            local word = (who == "player1") and "Player 1" or "Player 2"
            if GameLog and GameLog.seat then
                local ok_w, w = pcall(GameLog.seat, who)
                if ok_w and type(w) == "string" and w ~= "" then
                    word = w
                end
            end
            local line = word
                .. " did not choose for "
                .. tostring(card_name)
                .. ", so the first option was taken by default: "
                .. tostring(label or value)
            if printToAll then
                printToAll(line, { r = 1, g = 0.8, b = 0.4 })
            end
            if GameLog and GameLog.note then
                GameLog.note(line)
            end
            accept({ value })
        end
    end

    -- S73: pre-answered slots (see the `fixed` arm in `step`).
    local fixed = type(opts.fixed) == "table" and opts.fixed or nil

    ---Would `value` be a legal answer for slot `i`, given the answers so far?
    ---The same evaluation the slot's prompt performs, minus the prompt.
    ---@return boolean ok
    ---@return string|nil why
    local function fixed_answer_ok(slot, i, value)
        if slot.kind == "unit" then
            if type(value) ~= "string" or not State.units[value] then
                return false, "not a unit on the board"
            end
            local synth, synth_why =
                Phases._unit_slot_synth(card_name, def, slot, i, answers, per_slot, trigger_context, pk)
            if not synth then
                return false, synth_why
            end
            local ok_scan, candidates = pcall(Phases._get_valid_spell_targets, pk, synth)
            if not ok_scan then
                return false, "could not compute targets"
            end
            for _, c in ipairs(candidates) do
                if c.unit_id == value then
                    return true
                end
            end
            return false, nil
        end
        if slot.kind == "position" then
            if slot.free then
                return false, "a free position slot cannot be pre-answered"
            end
            local src = per_slot[slot.on_slot or (i - 1)]
            local anchor_uid = src and src[1]
            if not (anchor_uid and State.units[anchor_uid]) then
                return false, "no unit to anchor the position"
            end
            if slot.position_filter then
                local ok_f, ok_dest, reason = pcall(slot.position_filter, value, answers, per_slot, pk, trigger_context)
                if not ok_f then
                    return false, "could not validate the destination"
                end
                if not ok_dest then
                    return false, reason
                end
            end
            return true
        end
        if slot.kind == "mode" then
            local raw_modes, modes_faulted = resolve_field(slot.options)
            if modes_faulted then
                return false, "could not compute the options"
            end
            for _, opt in ipairs(paintable_options(raw_modes)) do
                local v = opt
                if type(opt) == "table" then
                    v = opt.value
                end
                if v == value then
                    return true
                end
            end
            return false, nil
        end
        if slot.kind == "context" then
            -- Engine-filled, never a choice: the caller's value stands in for
            -- the trigger's field.
            return true
        end
        return false, "a " .. tostring(slot.kind) .. " slot cannot be pre-answered"
    end

    local step

    ---S273: would slot `slot`'s own branch REFUSE it as authored, whatever the
    ---board? Those refusals (a routed unit / anchored position / roll slot, a
    ---routed options function, an unknown source or source owner, an opponent
    ---peek, a hidden pile shown to the seat that does not own it -- each with
    ---its reason in its branch below) must keep firing before the payment, so
    ---such a slot is never deferred: the walk reaches the branch and aborts with
    ---nothing spent, as before. Static only: the same tests the branches make
    ---before they read any pile or candidate.
    ---@param slot table
    ---@return boolean
    local function refused_as_authored(slot)
        local routed = asker(slot) ~= pk
        if slot.kind == "unit" or slot.kind == "roll" then
            return routed
        end
        if slot.kind == "position" then
            return routed and not slot.free
        end
        if slot.kind ~= "card_name" then
            return false
        end
        if slot.options ~= nil then
            return routed and type(slot.options) == "function"
        end
        local source = slot.source
        if source ~= "deck" and source ~= "hand" and source ~= "discard" and source ~= "peek" then
            return true
        end
        local source_owner = slot.source_owner
        if source_owner ~= nil and source_owner ~= "caster" and source_owner ~= "opponent" then
            return true
        end
        if source == "peek" and source_owner == "opponent" then
            return true
        end
        local owner = pk
        if source_owner == "opponent" then
            owner = (pk == "player1") and "player2" or "player1"
        end
        if asker(slot) ~= owner and source ~= "discard" then
            return not (slot.reveal_hidden and source == "hand" and not routed)
        end
        return false
    end

    ---S273: stop in front of committing slot `i` (Phases.slot_commits_cast) and
    ---hand the door the answers so far, exactly as finish() would. The record's
    ---`resume` continues this same walk -- same `answers` table, same closures --
    ---once the door has paid, with the walk committed and its continuations all
    ---pointing at the paid stage's `on_done`.
    local function defer(i)
        if settled then
            return
        end
        -- S273 fix round (F5): a door that cannot resume a held walk refuses
        -- the spell here, before its door has charged anything. S276: a door
        -- may pass a predicate instead (the reactive swift door resumes a roll
        -- or a deck look, and still refuses the rest).
        local no_resume = opts.no_resume
        if type(no_resume) == "function" then
            local ok_nr, refuse = pcall(no_resume, slots[i])
            no_resume = (not ok_nr) or refuse
        end
        if no_resume then
            abort(
                tostring(card_name)
                    .. " cannot be cast this way: it asks the other player, shows hidden cards or rolls a die "
                    .. "after it is paid for, and a spell cast from here cannot wait for that. Nothing is spent."
            )
            return
        end
        -- S273 fix round (F4): one UNPAID held cast per seat. A second cast
        -- dispatched while the first waits for its payment (a driver casting
        -- over the Soul Sacrifice prompt) is refused, nothing spent, the pending
        -- prompt left alone. S276 fix round: records are keyed by the cast's
        -- answers, so a PAID held cast (waiting on its counter window) never
        -- blocks a second one and the two coexist (Phases.deferred_walk_live).
        local live_now, live_rec = Phases.deferred_walk_live(pk)
        if live_now then
            settled = true
            Phases._tell_seat(
                pk,
                "Cannot cast "
                    .. tostring(card_name)
                    .. ": your "
                    .. tostring(live_rec and live_rec.card_name)
                    .. " is still being paid for. Nothing is spent.",
                REFUSAL_AMBER
            )
            if opts.on_cancel then
                opts.on_cancel()
            else
                if Bridge and Bridge.release_spell_drop then
                    Bridge.release_spell_drop()
                end
                if State.pending_decision == nil then
                    Phases._prompt_action()
                end
            end
            return
        end
        settled = true
        local outer = opts
        -- S276 fix round (A-B1): no live record of this seat (above), so an
        -- unpaid record of it is stale -- its door refused on a path that does
        -- not drop it: purge it. PAID records stay (they wait on their counter
        -- window and resume from there).
        for key, old in pairs(Phases._deferred_walks) do
            if old.pk == pk and not old.paid then
                Phases._deferred_walks[key] = nil
            end
        end
        local rec = {
            pk = pk,
            card_name = card_name,
            answers = answers,
            -- true while the door below is still on the stack (deferred_walk_live)
            dispatching = true,
            resume = function(on_done)
                local done_ran = false
                local function done()
                    if done_ran then
                        return
                    end
                    done_ran = true
                    on_done()
                end
                committed = true
                settled = false
                opts = {
                    on_targets = function()
                        done()
                    end,
                    on_cancel = function()
                        done()
                    end,
                    on_refused = function()
                        done()
                    end,
                    -- (S273 fix round, F6: no trigger_context / cast_from_hand
                    -- here -- the walk captured both at entry, `trigger_context`
                    -- and `cast_info`, and never reads opts for them again.)
                }
                step(i)
            end,
        }
        Phases._deferred_walks[answers] = rec
        if outer.on_targets then
            outer.on_targets(answers)
        else
            Phases._action_spell(pk, card_name, answers)
        end
        rec.dispatching = nil
        -- S276 fix round 2: a door that neither paid nor left a prompt up
        -- (anything but the action menu: its payment's prompts) refused the cast
        -- on a path that does not drop the record -- drop it now, so it cannot
        -- later read as a cast being paid for (Phases.deferred_walk_live).
        if not rec.paid then
            local d = State.pending_decision
            if type(d) ~= "table" or d.type == "action_choose_action" then
                Phases.drop_deferred_walk(answers)
            end
        end
    end

    step = function(i)
        local slot = slots[i]
        if not slot then
            finish()
            return
        end

        local function accept(values)
            per_slot[i] = values
            for _, v in ipairs(values) do
                table.insert(answers, v)
            end
            step(i + 1)
        end

        -- S73 (the replay seam): `opts.fixed[i]` PRE-ANSWERS this slot. The
        -- value is validated by the slot's OWN filter -- the same synth, the
        -- same position_filter, the same option list the prompt would read --
        -- against the answers so far. ⚠️ NOT every gate the prompt path has:
        -- this arm sits ABOVE `skip` / `decline_skips` / `mandatory` and the
        -- unit branch's `answered_by` refusal, so a fixed value is injected even
        -- where the walk would have skipped the slot (S73 review D4 / INFO-2;
        -- unreachable today: the two `skip` slots are a card_name and a free
        -- position, both refused by name in fixed_answer_ok). So
        -- an illegal fixed answer refuses the walk (abort -> on_cancel) rather
        -- than reaching a resolver no picker would have handed it. Accepted, it
        -- enters `answers` / `per_slot` like any answer, so every LATER slot's
        -- filter sees it -- Trial of Stone's defender filter reads the fixed
        -- attacker, Trample Through's position_filter the fixed mover.
        -- Mystic Reverberation's substitute is the caller.
        if fixed and fixed[i] ~= nil then
            local ok_fixed, why = fixed_answer_ok(slot, i, fixed[i])
            if not ok_fixed then
                abort(
                    tostring(card_name)
                        .. ": the fixed answer for target slot "
                        .. i
                        .. " is not legal"
                        .. (why and (" (" .. why .. ")") or "")
                )
                return
            end
            accept({ fixed[i] })
            return
        end

        ---S35 Stage B (A3): what a SKIPPED slot contributes to the answers
        ---array. With `skip_value` set, the placeholder keeps every LATER
        ---answer at its authored index -- the anti-Rippling-shift measure: an
        ---optional middle slot that contributes nothing shifts targets[3] down
        ---to targets[2], and the resolver then reads the wrong pile (Deadly
        ---Bargain's `~= ""` guards are the archaeological evidence `""` was
        ---the intended envelope). Without it, nothing -- byte for byte the old
        ---accept({}).
        ---@return table
        local function skip_values()
            if slot.skip_value ~= nil then
                return { slot.skip_value }
            end
            return {}
        end

        -- S35 Stage B (A3): `decline_skips` -- the "you MAY" channel. A
        -- decline on a card_name slot carrying it SKIPS the slot instead of
        -- aborting the walk (see that arm's on_cancel). Three authoring shapes
        -- are refused BY NAME at raise rather than silently mis-handled,
        -- because an unsupported field on a supported kind deserves the same
        -- noise as an unsupported kind (the `answered_by` unit-slot
        -- precedent, S31 F2):
        --   * any kind other than card_name -- v1 supports card_name only;
        --     everywhere else a decline keeps meaning "cancel the cast";
        --   * decline_skips + mandatory both set -- "may not be declined" and
        --     "a decline skips" contradict each other;
        --   * decline_skips without skip_value (S35 fix round, B-R5) -- with
        --     no placeholder the skip contributes NOTHING, so on a single-slot
        --     def the declined walk reaches finish()'s empty-answers guard and
        --     annuls the cast free -- silently re-opening the exact free
        --     browse decline_skips exists to close -- and on a multi-slot def
        --     it is the Rippling arity shift instead. Both designed defs
        --     author skip_value = "", so requiring the pair forecloses nothing.
        if slot.decline_skips then
            if slot.kind ~= "card_name" then
                abort(
                    "Target slot "
                        .. i
                        .. " of "
                        .. tostring(card_name)
                        .. " sets decline_skips on a "
                        .. tostring(slot.kind)
                        .. " slot; only card_name slots support it"
                )
                return
            end
            -- Raw truthiness, DELIBERATELY -- not resolve_field, which runs
            -- one line before the unit branch. Mandatory, even function-
            -- valued, may not be combined with decline_skips: a function that
            -- would RESOLVE false still authors both channels onto one slot,
            -- and the contradiction is in the def as written, not in what the
            -- answers happen to make of it on a given cast.
            if slot.mandatory then
                abort(
                    "Target slot "
                        .. i
                        .. " of "
                        .. tostring(card_name)
                        .. " sets both decline_skips and mandatory, which contradict each other"
                )
                return
            end
            if slot.skip_value == nil then
                abort(
                    "Target slot "
                        .. i
                        .. " of "
                        .. tostring(card_name)
                        .. " sets decline_skips without a skip_value; a skipped slot must contribute its placeholder"
                )
                return
            end
        end

        -- S35 Stage B (A3): `slot.skip` -- a resolve_field function consulted
        -- BEFORE any kind branch. Truthy: the slot is skipped outright -- no
        -- prompt, no candidate scan -- contributing skip_values() (Chaotic
        -- Bargain: an even roll never asks the discard question). Faulted:
        -- abort loudly. F3, verbatim: a throw is not a skip -- skipping on a
        -- fault would cast one answer short with nothing printed, which is
        -- exactly the trap resolve_field's second return exists to close.
        if slot.skip ~= nil then
            local skip_now, skip_faulted = resolve_field(slot.skip)
            if skip_faulted then
                abort("Could not compute the skip condition for " .. tostring(card_name))
                return
            end
            if skip_now then
                accept(skip_values())
                return
            end
        end

        -- S273: the cost first (rules 7.3). A slot that asks the other seat or
        -- shows a hidden pile is not asked before the cast is paid -- see
        -- Phases.slot_commits_cast. Below `fixed` (a pre-answered slot asks
        -- nobody) and below `skip` (a skipped slot shows nothing).
        -- S276: a look at an EMPTY deck shows nothing, so it is asked unpaid as
        -- before (the deck's size is public): a cast with nothing to look at is
        -- refused there without spending anything.
        -- A peek slot whose count is an authoring mistake (a throw, not a number,
        -- below 1) is not held either: its branch below names the mistake with
        -- nothing spent, as before (the count is a number, it shows no card).
        local looks_at_nothing = false
        if slot.source == "peek" or slot.looks_at_deck == true then
            local p = State.players and State.players[pk]
            looks_at_nothing = not (p and type(p.deck) == "table" and #p.deck > 0)
        end
        if slot.source == "peek" and not looks_at_nothing then
            local n, n_faulted = resolve_field(slot.peek_count)
            if n_faulted or type(n) ~= "number" or n ~= n or n < 1 then
                looks_at_nothing = true
            end
        end
        if
            not committed
            and not opts.no_defer
            and Phases.slot_commits_cast(slot)
            and not refused_as_authored(slot)
            and not looks_at_nothing
        then
            defer(i)
            return
        end

        -- S31: `mandatory` — the slot a seat may not decline. Dilemma of Fate
        -- reads "an opponent CHOOSES an effect for you to resolve" and prints
        -- no decline, but its mode slot is routed to that opponent by
        -- `answered_by`, and every prompt this walk raises carried a live
        -- Decline. Ruled by the session owner: the choice is compelled, so the
        -- prompt paints no decline (ui.lua reads `context.mandatory`) and a
        -- decline ANSWER re-raises the slot instead of aborting the walk
        -- (Phases._prompt_spell_slot_choice for the three list kinds,
        -- Phases._prompt_spell_target for a unit slot).
        --
        -- ⚠️ ALL FOUR SLOT KINDS HONOUR IT as of the S31 fix round; an earlier
        -- draft of this field shipped supporting three and REFUSING it on a
        -- unit slot by name. The refusal was the reason the owner's SECOND
        -- Barter ruling ("after you pick the item it should execute till end")
        -- was only half implemented: cancelling Barter's ally picker still
        -- annulled the whole cast. See the unit branch below for what the
        -- refusal actually cost and why it was caution rather than an obstacle.
        --
        -- ⚠️ WHAT THE DECLINE ACTUALLY COST, measured 2026-08-17, because the
        -- obvious guess is wrong in the caster's favour and a comment claiming
        -- otherwise would send the next reader hunting a refund path that does
        -- not exist. It spends NO echo and discards NOTHING: this walk does no
        -- engine work until the last slot resolves, so `abort(nil)` runs before
        -- Spells.play_spell is ever reached, `Bridge.release_spell_drop` moves
        -- the dragged card back to the caster's HAND, and Phases._prompt_action
        -- re-raises the action menu. The defect is the RULE, not the price: a
        -- card that compels the opponent to pick one of two effects instead let
        -- them refuse outright, and abort(nil) prints nothing at all, so the
        -- caster watched their cast evaporate with no message naming who did it.
        --
        -- Normalised to true/nil here, once, rather than passed through raw:
        -- the flag rides on the decision CONTEXT, which is what the renderer
        -- reads, and a `false` in that table would paint the same as an absent
        -- key while reading as a deliberate authoring choice to anyone
        -- inspecting a live decision.
        --
        -- ⚠️ The seat being EMPTY needs nothing from this walk, which is worth
        -- stating because the ruling names it. In online play (State.hot_seat
        -- == false) `_prompt_owner_ok` (ui.lua) already falls open to every
        -- colour once nobody is seated at the owner's, and `_paint_seat_cue`
        -- already broadcasts "SEAT EMPTY — ... open to whoever answers it"; in
        -- hot-seat play the gate is open by construction and
        -- Bridge.switch_seat_for_player relocates the single human. Either way
        -- the prompt is answerable by whoever IS there, with no decline painted
        -- for any of them — which is the ruling, reached by machinery that was
        -- already in place.
        --
        -- S35 Stage B (A3): via resolve_field, no longer the raw truthy read
        -- `slot.mandatory and true or nil` -- under that read a FUNCTION-valued
        -- `mandatory` was "always compelled" (a function is truthy). Resolved
        -- with the answers so far, so a def can write "compelled only when the
        -- die came up odd" (Chaotic Bargain). Faulted: abort loudly (F3) --
        -- guessing at compulsion either paints a decline on a forced choice or
        -- strips it from a free one, and both misstate the printed rule.
        local mand_now, mand_faulted = resolve_field(slot.mandatory)
        if mand_faulted then
            abort("Could not compute whether slot " .. i .. " of " .. tostring(card_name) .. " is mandatory")
            return
        end
        -- S273: once the cast is paid (a resumed, committed walk) no prompt may
        -- be declined -- the spell is played and resolves -- except a slot whose
        -- decline is itself a printed choice (`decline_skips`: Mind Harvest's
        -- "you may choose a unit").
        local compelled = (mand_now or (committed and not slot.decline_skips)) and true or nil

        if slot.kind == "unit" then
            -- 🔴 S31 review F2: a unit slot CANNOT be routed to the other seat,
            -- so say so instead of dropping the field.
            --
            -- The mode, item and card_name branches all raise through
            -- `asker(slot)`, which is a pure `player_key` swap on the pending
            -- decision. A unit slot is not: `Phases._prompt_spell_target` takes
            -- ONE key and spends it twice -- `_get_valid_spell_targets(pk, def)`
            -- reads "allies"/"enemies" RELATIVE to it, and it becomes the
            -- decision's player_key -- so handing it the opponent's key would
            -- also invert which units are legal targets. Splitting the two is a
            -- signature change on a function with six callers, not a one-word
            -- edit, and nothing in Stage B needs it.
            --
            -- Without this the field was honoured by two kinds of four and
            -- silently dropped by the other two: the prompt appeared at the
            -- CASTER's seat and `_prompt_owner_ok` then rejected the opponent's
            -- clicks -- the authored rule inverted with nothing printed.
            -- Compared against the walk's loud refusal of an unknown slot KIND,
            -- an unsupported FIELD on a supported kind deserves the same noise.
            --
            -- Tested through `asker` rather than against the string, so it fires
            -- exactly when the answer would actually land on another seat.
            if asker(slot) ~= pk then
                abort(
                    "Target slot "
                        .. i
                        .. " of "
                        .. tostring(card_name)
                        .. " is a unit slot and cannot be answered by another seat"
                )
                return
            end
            -- ⚠️ S31 FIX ROUND — `mandatory` IS SUPPORTED HERE NOW, and the
            -- refusal that used to sit on this line has been deleted rather than
            -- softened. It was written as caution, not as an obstacle: the
            -- stated reason was that suppressing a button on the SHARED
            -- action_select_spell_target picker means teaching a picker used by
            -- seven other flows about a flag none of them set. Measured against
            -- Barter's ruling ("after you pick the item it should execute till
            -- end"), that cost is one nil-guarded field on a decision context —
            -- and leaving the refusal in place made the ruling's second half
            -- unimplementable, which is a real defect against a caution.
            --
            -- 🔴 IT IS NOT THE SAME CASE AS `answered_by` ONE GUARD ABOVE, and
            -- the two must not be collapsed into one test. `answered_by` is
            -- refused for a SUBSTANTIVE reason: Phases._prompt_spell_target
            -- spends its one player key twice -- _get_valid_spell_targets reads
            -- "allies"/"enemies" RELATIVE to it, and it becomes the decision's
            -- player_key -- so routing the prompt elsewhere would also invert
            -- which units are legal. `mandatory` touches neither: it changes
            -- only what a DECLINE does, which is downstream of every candidate
            -- the scan already produced.
            --
            -- What it costs the sibling callers: nothing. The field is nil for
            -- all seven, `_prompt_spell_target` normalises it to true/nil once,
            -- and ui.lua's suppression is gated on `ctx.mandatory` alone.

            local synth, synth_why =
                Phases._unit_slot_synth(card_name, def, slot, i, answers, per_slot, trigger_context, pk)
            if not synth then
                abort(synth_why)
                return
            end
            -- Looked up here, not left to _prompt_spell_target, so an empty
            -- list is distinguishable from a faulted one.
            local ok, candidates = pcall(Phases._get_valid_spell_targets, pk, synth)
            if not ok then
                abort("Could not compute targets for " .. tostring(card_name))
                return
            end
            -- S205 fix round (review F2): an optional `refused_note` on the slot
            -- (a string, or a function of the answers so far, like the other
            -- fields) names units its filter refuses for a reason the seat
            -- should hear (an enemy Heavy unit at a slot whose only result is
            -- moving it). Said once per walk, before the pick; on an empty list
            -- it rides on the abort's reason instead. A faulted note says nothing.
            local refused_note, note_faulted = resolve_field(slot.refused_note)
            if note_faulted or type(refused_note) ~= "string" or refused_note == "" then
                refused_note = nil
            end
            if #candidates > 0 and refused_note and not told_notes[refused_note] then
                told_notes[refused_note] = true
                Phases._tell_seat(pk, tostring(card_name) .. ": " .. refused_note, { r = 1, g = 0.8, b = 0.4 })
            end
            if #candidates == 0 then
                if slot.optional then
                    accept({})
                elseif synth.target_filter == nil then
                    -- 🔴 `target_filter` IS THE ONE FIELD IN THE SYNTH WITH NO
                    -- `or def.X` TAIL, AND THAT IS DELIBERATE (S31 review F11).
                    -- Do not "correct" the asymmetry: a slot `filter` that
                    -- RESOLVES TO NIL is how an optional slot skips itself --
                    -- _get_valid_spell_targets returns {} on a nil filter, which
                    -- is the empty candidate list the `optional` arm above reads
                    -- -- and Stage B depends on it (Call to Arms' second slot is
                    -- `filter = function(answers) return answers[1] == "play"
                    -- and "allies" or nil end`, optional). A def-level fallback
                    -- would break that the day the def gained a def-level
                    -- target_filter, and it would break it silently.
                    --
                    -- What the fallback's absence costs is only the MESSAGE: a
                    -- mandatory slot with no filter used to abort as "No valid
                    -- targets for <spell>", naming the spell for what is an
                    -- authoring mistake and reading to the seat as a rules
                    -- outcome. Split here so the two stay distinguishable --
                    -- above, a real filter that matched nothing.
                    abort(
                        "Target slot "
                            .. i
                            .. " of "
                            .. tostring(card_name)
                            .. " has no target filter, so nothing can be picked"
                    )
                else
                    -- S110: an optional `empty_reason` on the slot says WHY the
                    -- list is empty (Rebounding Throw's thrower with no ranged
                    -- attack read as a bare "No valid targets" -- play-test).
                    local why = type(slot.empty_reason) == "string" and (" -- " .. slot.empty_reason) or ""
                    if refused_note then
                        why = why .. " -- " .. refused_note
                    end
                    abort("No valid targets for " .. tostring(card_name) .. why)
                end
                return
            end
            Phases._prompt_spell_target(pk, card_name, synth, {
                prompt = slot.prompt,
                -- S31, see `compelled` above. Absent unless the def asks for it,
                -- so every shipped unit slot renders and cancels exactly as
                -- before.
                --
                -- 🔴 THE EMPTY-CANDIDATE ABORT SITS ABOVE THIS CALL AND STAYS
                -- THERE. `mandatory` must never mean "loop forever on a slot
                -- nothing can answer": a slot whose scan returned no candidates
                -- has already aborted (or skipped, when `optional`) BEFORE the
                -- prompt is raised, so the compelled re-raise below can only
                -- ever re-ask a question that has at least one legal answer.
                mandatory = compelled,
                on_targets = function(picked)
                    -- S29 review: `accept` did no arity check, and
                    -- `slot.optional` was consulted only for the
                    -- candidates-list-is-empty case -- never for the
                    -- player-answered-with-nothing case. An empty table is
                    -- truthy in Lua, so `{ targets = {} }` counted as an
                    -- answer and cast a half-composed spell at full echo. Not
                    -- reachable by a human click (onDecisionBtn1 refuses a
                    -- zero-length submission) but reachable by any
                    -- programmatic driver -- which is exactly what Stage 3's
                    -- bot is. abort(nil), not abort(reason): this is a
                    -- cancellation, not an engine failure.
                    if (not picked or #picked == 0) and not slot.optional then
                        abort(nil)
                        return
                    end
                    accept(picked or {})
                end,
                on_cancel = function()
                    abort(nil)
                end,
                -- S29 fixed the stranding here by hard-wiring the walk's own
                -- abort. S30 A1 keeps that recovery and routes it through
                -- abort_refused, which delivers the CALLER's on_refused when
                -- there is one (the five sibling cast doors now supply one, and
                -- their refusal teardown differs from their cancel teardown)
                -- and otherwise falls through to abort(nil) -- byte for byte
                -- today's behaviour. abort is guarded on `settled` and
                -- set_pending_decision guards _refused against _resolved, so
                -- this cannot double-fire alongside a callback.
                on_refused = function()
                    abort_refused()
                end,
            })
            return
        end

        -- 🔴 S33 STAGE I -- THE ENGINE-FILLED SLOT. Not every positional answer a
        -- resolver reads is a CHOICE. Price of Devotion's `targets[3]` is the
        -- victim's pre-damage health: a fact of the trigger, known to the engine
        -- and to nobody else, and asking a seat for it would be absurd.
        --
        -- It occupies a real slot rather than being read from `trigger_context`
        -- inside the resolver because the resolver's signature is positional and
        -- three-parameter -- everything it knows has to arrive through `targets`.
        -- Keeping it a slot also keeps the answer array's INDICES honest: slot 3
        -- is `targets[3]` whether a human filled it or the engine did.
        --
        -- It never prompts, so it cannot be declined, cannot fail to render, and
        -- cannot abort the walk. A missing field yields nil, which every resolver
        -- already has to tolerate (the field is absent on a bare emitter).
        if slot.kind == "context" then
            local value = nil
            if trigger_context ~= nil and slot.field ~= nil then
                value = trigger_context[slot.field]
            end
            accept(value ~= nil and { value } or {})
            return
        end

        if slot.kind == "mode" then
            local raw_modes, modes_faulted = resolve_field(slot.options)
            if modes_faulted then
                -- 🔴 S31 review F3: A THROW IS NOT AN EMPTY LIST. Both used to
                -- arrive here as nil, `or {}` made both a zero-length list, and
                -- on an `optional` slot that is accept({}) -- nothing printed,
                -- the cast proceeding at full echo with the answers array one
                -- entry short, so every LATER slot's answer is read at the wrong
                -- index. The unit branch above has modelled the right shape
                -- since S29 (`Could not compute targets for ...` on a faulted
                -- scan); this is the same arm.
                --
                -- `optional` must mean "the list computed cleanly and was
                -- empty", never "the list threw".
                abort("Could not compute the options for " .. tostring(card_name))
                return
            end
            local options = paintable_options(raw_modes)
            if #options == 0 then
                -- S31 latent fix: this abort was UNCONDITIONAL -- the mode
                -- branch never consulted `optional`, unlike the unit branch
                -- above and the item branch below, both of which do. A mode list
                -- is allowed to be a FUNCTION of the answers so far (that is
                -- what resolve_field is for), so one that legitimately narrows
                -- to nothing killed the whole cast at full echo instead of
                -- skipping one slot. Copied from the ITEM branch, which had the
                -- right shape all along.
                if slot.optional then
                    -- S35 Stage B (A3): skip_values(), not a bare {} -- an
                    -- optional MIDDLE mode slot that skips must still hold its
                    -- index when the def sets skip_value (arity stability; see
                    -- the helper above).
                    accept(skip_values())
                else
                    abort("No modes available for " .. tostring(card_name))
                end
                return
            end
            -- S273 fix round (F1): a paid cast's opponent-answered slot that is
            -- never answered takes its first option (see by_default).
            local default_pick = by_default(slot, options, accept)
            Phases._prompt_spell_slot_choice(asker(slot), "action_select_spell_slot_mode", {
                card_name = card_name,
                prompt = slot.prompt or card_name,
                options = options,
                -- S31, see `compelled` above. Absent unless the def asks for it,
                -- so every shipped slot renders and cancels exactly as before.
                mandatory = compelled,
            }, {
                on_pick = function(value)
                    accept({ value })
                end,
                on_cancel = function()
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort(nil)
                end,
                -- S29 fixed the stranding here by hard-wiring the walk's own
                -- abort. S30 A1 keeps that recovery and routes it through
                -- abort_refused, which delivers the CALLER's on_refused when
                -- there is one (the five sibling cast doors now supply one, and
                -- their refusal teardown differs from their cancel teardown)
                -- and otherwise falls through to abort(nil) -- byte for byte
                -- today's behaviour. abort is guarded on `settled` and
                -- set_pending_decision guards _refused against _resolved, so
                -- this cannot double-fire alongside a callback.
                on_refused = function()
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort_refused()
                end,
            })
            return
        end

        if slot.kind == "item" then
            local source = per_slot[slot.on_slot or (i - 1)]
            local unit_id = source and source[1]
            local unit = unit_id and State.units[unit_id]
            local options = {}
            for idx, name in ipairs((unit and unit.attachments) or {}) do
                local card = CARD_DB and CARD_DB[name]
                local is_relic = card and card.card_type == "relic"
                if not (slot.exclude_relics and is_relic) then
                    table.insert(options, { value = name, label = name, index = idx })
                end
            end
            if #options == 0 then
                if slot.optional then
                    accept({})
                else
                    abort("No items to choose for " .. tostring(card_name))
                end
                return
            end
            -- S31 review F2: `asker(slot)`, not a bare `pk`. This branch and the
            -- unit branch were the two of four kinds that silently DROPPED
            -- `answered_by`: an author writing "your opponent chooses which of
            -- your items is destroyed" got the prompt raised at the CASTER's
            -- seat (measured: player_key = player1 on a slot asking for
            -- player2), and _prompt_owner_ok then rejected the opponent's
            -- clicks -- the authored rule inverted with nothing printed.
            -- Identical signature, identical panel; the walk still owns the
            -- continuation, so the answer lands in the caster's flow either way.
            -- Unlike the unit slot, nothing here is computed relative to the
            -- asking seat: the option list comes from the unit an EARLIER slot
            -- named, so swapping the key swaps only who is asked.
            -- S273 fix round (F1): see by_default.
            local default_pick = by_default(slot, options, accept)
            Phases._prompt_spell_slot_choice(asker(slot), "action_select_spell_slot_item", {
                card_name = card_name,
                prompt = slot.prompt or card_name,
                options = options,
                unit_id = unit_id,
                -- S31, see `compelled` above.
                mandatory = compelled,
            }, {
                on_pick = function(value)
                    accept({ value })
                end,
                on_cancel = function()
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort(nil)
                end,
                -- S29 fixed the stranding here by hard-wiring the walk's own
                -- abort. S30 A1 keeps that recovery and routes it through
                -- abort_refused, which delivers the CALLER's on_refused when
                -- there is one (the five sibling cast doors now supply one, and
                -- their refusal teardown differs from their cancel teardown)
                -- and otherwise falls through to abort(nil) -- byte for byte
                -- today's behaviour. abort is guarded on `settled` and
                -- set_pending_decision guards _refused against _resolved, so
                -- this cannot double-fire alongside a callback.
                on_refused = function()
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort_refused()
                end,
            })
            return
        end

        -- S31: the CARD NAME slot -- an answer that is a card name rather than a
        -- unit id, which is what a whole class of printed spells actually asks
        -- for ("name a card in your opponent's discard", "choose a channel in
        -- your deck"). Enumerated from a PILE, of either seat, and handed to the
        -- same paginating card-pick panel the mode and item slots already use.
        if slot.kind == "card_name" then
            local options
            if slot.options ~= nil then
                -- The escape hatch, and it REPLACES enumeration outright:
                -- source / source_owner / card_filter are not consulted when it
                -- is present, so an author who supplies both does not silently
                -- get the union. Door 8 needs exactly this -- its third slot
                -- offers the two cards its first two slots named, a list no pile
                -- read can produce.
                --
                -- It is also the blind-naming shape an author reaches for when
                -- the OTHER seat must name a card without being shown one (see
                -- the hidden-pile refusal below) -- but only in its LITERAL
                -- form, which is why the next guard exists.
                --
                -- 🔴 S31 review, SECOND ROUND. The hidden-pile refusal below
                -- lives in the `else` arm, so it never sees this one: a slot
                -- carrying `answered_by = "opponent"` and an options FUNCTION
                -- that reads State.players[caster].deck painted the caster's
                -- whole decklist at the opponent's seat, with nothing printed
                -- and no echo spent -- identical damage to the blocker, zero
                -- refusal. It was live rather than theoretical because the
                -- docstring on `asker`, the comment above, and answer_protocol
                -- all pointed authors at `options` AS the safe shape while
                -- nothing enforced "reads no pile".
                --
                -- A LITERAL table cannot read a pile; an arbitrary function can
                -- read anything, and it has the walk's `answers` in scope. So
                -- for a slot answered by anyone other than the caster, a fixed
                -- catalogue means exactly that: a literal.
                if asker(slot) ~= pk and type(slot.options) == "function" then
                    abort(
                        "Target slot "
                            .. tostring(i)
                            .. " of "
                            .. tostring(card_name)
                            .. " is answered by another seat, so its options must be a fixed list, not a function"
                    )
                    return
                end
                local raw_names, names_faulted = resolve_field(slot.options)
                if names_faulted then
                    -- 🔴 S31 review F3, the same arm the mode branch grew. A
                    -- thrown options function used to be indistinguishable from
                    -- an empty list: on an `optional` slot the walk accepted {}
                    -- with NOTHING printed and cast one answer short, and on a
                    -- mandatory one it aborted with "No cards to name for
                    -- <spell>" -- naming a pile this branch never read.
                    abort("Could not compute the card list for " .. tostring(card_name))
                    return
                end
                options = paintable_options(raw_names)
            else
                local source = slot.source
                if source ~= "deck" and source ~= "hand" and source ~= "discard" and source ~= "peek" then
                    -- Named explicitly rather than indexed blind. A typo'd
                    -- source would otherwise read State.players[owner][nil] ->
                    -- nil -> "the pile is empty", and an AUTHORING mistake would
                    -- present to the seat as a rules-shaped "nothing to name"
                    -- refusal on a cast that should never have been offered.
                    -- ("peek", S35 Stage B: a SOURCE, not a kind -- the top-N
                    -- window of the caster's own deck. Its fork is below, after
                    -- the shared source_owner validation.)
                    abort("Unsupported card source for " .. tostring(card_name) .. ": " .. tostring(source))
                    return
                end
                -- S31 review F5: validated BY NAME, exactly as `source` is eight
                -- lines above, and for the same reason. `source_owner` was the
                -- one unvalidated field of the pair, and the plausible typo is
                -- `"enemy"` -- because the sibling field spells the other seat
                -- `answered_by = "opponent"`. Measured: `{ source = "discard",
                -- source_owner = "enemy" }` silently enumerated the CASTER's
                -- discard, so the seat got a plausible non-empty picker over the
                -- wrong pile, named a card, and the resolver found nothing --
                -- full echo, nothing printed. "caster" is accepted explicitly so
                -- an author can state the default rather than omit it.
                local source_owner = slot.source_owner
                if source_owner ~= nil and source_owner ~= "caster" and source_owner ~= "opponent" then
                    abort("Unsupported card source owner for " .. tostring(card_name) .. ": " .. tostring(source_owner))
                    return
                end
                -- S35 Stage B (A2): the peek source's own validations, before
                -- the owner/refusal machinery both forks share.
                local peek_n = nil
                if source == "peek" then
                    -- Refused BY NAME: an opponent-deck peek is an information
                    -- leak with no printed card behind it (every printed peek
                    -- reads your OWN deck), and silently peeking the caster's
                    -- deck instead would be the F5 wrong-pile trap with a
                    -- flag's worth of plausibility.
                    if source_owner == "opponent" then
                        abort(
                            "Target slot "
                                .. i
                                .. " of "
                                .. tostring(card_name)
                                .. " would peek the opponent's deck, which is never shown"
                        )
                        return
                    end
                    -- peek_count rides resolve_field so it can depend on
                    -- earlier answers (and receives pk, A1). Faulted OR
                    -- non-number: abort loudly -- F3; a nil/garbage count fed
                    -- to _peek_top would read as "the deck is empty", a
                    -- rules-shaped refusal for an authoring mistake.
                    --
                    -- S35 fix round (F3-3): NaN and n < 1 are the same
                    -- mistake wearing a number's type -- _peek_top's
                    -- 1..min(n, #deck) loop runs zero times on each, so they
                    -- too read as "No cards to name" over a deck that holds
                    -- cards. (`n ~= n` is the NaN test; every comparison with
                    -- NaN is false, so `n < 1` alone would never catch it.)
                    local n, n_faulted = resolve_field(slot.peek_count)
                    if n_faulted or type(n) ~= "number" or n ~= n or n < 1 then
                        abort("Could not compute the peek count for " .. tostring(card_name))
                        return
                    end
                    peek_n = n
                end
                local owner = pk
                if source_owner == "opponent" then
                    owner = (pk == "player1") and "player2" or "player1"
                end
                -- 🔴 S31 review F1: HIDDEN PILES ARE NEVER ENUMERATED TO THE
                -- SEAT THAT DOES NOT OWN THEM. `source_owner` defaults to the
                -- CASTER while `answered_by` routes the prompt to the OPPONENT,
                -- so `{ kind = "card_name", source = "deck", answered_by =
                -- "opponent" }` painted the caster's deck, one button per
                -- distinct card, at the opponent's seat. Measured: player1.deck
                -- = {Twin Flames, Bone Shard, Twin Flames} raised the picker at
                -- player_key = player2 offering "Twin Flames, Bone Shard". A
                -- "name a card and if it is there X happens" effect then
                -- succeeds 100% of the time, and the decklist is revealed for
                -- the rest of the game.
                --
                -- Refused at RAISE time rather than filtered, because there is
                -- no filtering that makes it right: the panel's whole job is to
                -- show the list. A discard pile is public (both seats may read
                -- it, and Runefold's picker already paints one), so it is the
                -- only source either seat may be shown. An author who wants a
                -- genuinely blind naming uses `slot.options`.
                --
                -- ⚠️ SYMMETRIC, ON PURPOSE, and that bites wider than the leak
                -- that was reported: the mirror shape
                -- `{ source = "deck", source_owner = "opponent" }` answered by
                -- the CASTER would paint the opponent's decklist to the caster,
                -- and is refused by the same line. Nothing in Stage B needs it
                -- (its enumerations are deck / hand / discard of your own, plus
                -- the opponent's DISCARD, which is public). If a printed card
                -- ever genuinely reads "look at your opponent's hand and choose
                -- one", this abort is where to come back to -- a deliberate
                -- refusal with a message, not an oversight.
                if asker(slot) ~= owner and source ~= "discard" then
                    -- ╔═══════════════════════════════════════════════════════╗
                    -- ║ S35 Stage B (A4): `reveal_hidden` -- the ONE argued   ║
                    -- ║ exemption to this refusal, for Mind Harvest's printed ║
                    -- ║ "look at your opponent's hand and choose a unit card  ║
                    -- ║ in it". Guard, in full:                               ║
                    -- ║  (a) HAND-only. A deck slot stays refused with the    ║
                    -- ║      flag set: no printed card browses a deck, so a   ║
                    -- ║      decklist cannot leak via this flag even from a   ║
                    -- ║      malicious def.                                   ║
                    -- ║  (b) CASTER-answered only (asker(slot) == pk). An     ║
                    -- ║      opponent-answered reveal slot stays refused --   ║
                    -- ║      that shape is the caster's own hand routed to    ║
                    -- ║      the other seat, the exact leak this refusal      ║
                    -- ║      exists for.                                      ║
                    -- ║  (c) The browse is PUBLICLY ANNOUNCED, once, when it  ║
                    -- ║      fires -- both seats see it happen; no quiet leak.║
                    -- ╚═══════════════════════════════════════════════════════╝
                    if slot.reveal_hidden and source == "hand" and asker(slot) == pk then
                        -- S35 fix round (F3-1) RULING: the announce prints
                        -- HERE, before enumeration and before the #options
                        -- check, deliberately. An empty revealed window is
                        -- still a browse the caster paid for -- the cast
                        -- resolves via the decline_skips/optional empty-window
                        -- skip below, never as a free abort -- so the line is
                        -- true either way, and printing it unconditionally is
                        -- what keeps "announced" from becoming a function of
                        -- the hidden hand's contents.
                        if printToAll then
                            local looker = (pk == "player1") and "Player 1" or "Player 2"
                            local shown = (owner == "player1") and "Player 1" or "Player 2"
                            printToAll(
                                looker .. " is looking at " .. shown .. "'s hand (" .. tostring(card_name) .. ")",
                                { r = 1, g = 0.85, b = 0.4 }
                            )
                        end
                        -- S157 (agent bridge fix round 12b, review9 E1): the printed "Look at an opponent's
                        -- hand" -- the WHOLE hand, not only the cards the slot's filter paints -- for a remote
                        -- seat's view (lua/agent_view.lua AB.note_reveal: that seat's next events, once). A
                        -- read-only observer: a copy of the hand, its throw swallowed; nil by default. Here, not
                        -- in Phases._card_name_pile: the offer probe (_slot_has_candidates) reads the same pile
                        -- without any look happening.
                        local observer = Phases.hand_browse_observer
                        if type(observer) == "function" then
                            local copy = {}
                            for ci, cname in ipairs(Phases._card_name_pile(slot, owner, source)) do
                                copy[ci] = cname
                            end
                            pcall(observer, pk, owner, tostring(card_name), copy)
                        end
                    else
                        abort(
                            "Target slot "
                                .. i
                                .. " of "
                                .. tostring(card_name)
                                .. " would show a hidden "
                                .. tostring(source)
                                .. " to the seat that does not own it"
                        )
                        return
                    end
                end
                local pile
                if source == "peek" then
                    -- ╔═══════════════════════════════════════════════════════╗
                    -- ║ S35 Stage B ruling: on_cards_peeked is NOT fired from ║
                    -- ║ walk peeks (v1). Its handlers may MUTATE the deck --  ║
                    -- ║ Ark's Vision draws the peeked card                    ║
                    -- ║ (effects/legacies.lua) -- which would falsify the     ║
                    -- ║ painted options mid-walk; the Death's Whisper         ║
                    -- ║ precedent needed a `revalidate` hook the walk does    ║
                    -- ║ not have. Phases._peek_top is PURE, and the walk      ║
                    -- ║ contract ("no engine work until the last slot") is    ║
                    -- ║ what keeps the deck identical between this paint and  ║
                    -- ║ the resolver's own re-peek. The interaction is filed  ║
                    -- ║ in the register (Stage E), not silently dropped.      ║
                    -- ╚═══════════════════════════════════════════════════════╝
                    pile = Phases._peek_top(pk, peek_n)
                else
                    pile = Phases._card_name_pile(slot, owner, source)
                end
                -- S266 (Deadly Bargain, triage #2): `also_names` -- a function of
                -- the answers so far naming cards an EARLIER slot of this same
                -- cast puts into this pile before the resolver reads it (slot 2
                -- returns a unit from the discard to the hand; slot 3 plays a
                -- Spirit from the hand). The resolver applies the clauses in
                -- order, so the name is in the pile by then. A faulted or
                -- non-table answer adds nothing. Never written into the pile
                -- itself: a copy.
                if slot.also_names ~= nil and source ~= "peek" then
                    local extra, extra_faulted = resolve_field(slot.also_names)
                    if not extra_faulted and type(extra) == "table" and #extra > 0 then
                        local merged = {}
                        for k, name in ipairs(pile) do
                            merged[k] = name
                        end
                        for _, name in ipairs(extra) do
                            if type(name) == "string" and name ~= "" then
                                table.insert(merged, name)
                            end
                        end
                        pile = merged
                    end
                end
                local seen = {}
                options = {}
                for _, name in ipairs(pile) do
                    -- DE-DUPLICATE BY NAME. A deck legally holds three copies of
                    -- a card; three identical buttons is not a choice, and on
                    -- the paginating panel it costs a page. The answer is a NAME
                    -- and the resolver searches the pile by name, so the copies
                    -- are indistinguishable downstream anyway. Marked seen
                    -- whatever the filter decides, so card_filter runs at most
                    -- once per distinct name.
                    if not seen[name] then
                        seen[name] = true
                        local keep = true
                        if slot.card_filter then
                            -- Under pcall: an author's typo inside a filter must
                            -- cost ONE option, not the prompt. A throw that took
                            -- the walk down would abort a cast the seat has
                            -- already committed to, and the printed reason would
                            -- name the spell rather than the filter -- the same
                            -- misattribution resolve_field's own pcall avoids.
                            local ok_f, keep_f = pcall(
                                slot.card_filter,
                                CARD_DB and CARD_DB[name],
                                name,
                                answers,
                                per_slot,
                                pk,
                                trigger_context,
                                cast_info
                            )
                            keep = (ok_f and keep_f) and true or false
                        end
                        if keep then
                            table.insert(options, { value = name, label = name })
                        end
                    end
                end
            end
            -- 🔴 COMPUTED AND CHECKED BEFORE THE PROMPT IS RAISED, not inside
            -- it. THE GUARD IS RIGHT; THE REASON PRINTED HERE WAS NOT, on two of
            -- its three claims (S31 review F9), so here is what a raise over an
            -- empty list actually does, measured:
            --
            -- UI_Decision._show_card_pick_panel prints "has no valid entries",
            -- HIDES the panel and returns false -- it does not render a panel
            -- with dead slot clicks, and CARD_PICK_TYPES is never registered
            -- because that registration sits after the zero-entry return. But
            -- `UI_Decision.show` ignores its handler's return value and answers
            -- true regardless, so main.lua does not read it as a refusal either:
            -- the decision STAYS PENDING, showing only _show_pick_prompt's
            -- backstop line ("... -- no card is available to name.") and a
            -- Cancel button. A dead-looking prompt the seat has to decline out
            -- of, with no way to tell an authoring bug from a rules outcome --
            -- and NOT a freeze.
            --
            -- Nor is it "a cast it already paid for": the walk does no engine
            -- work until the last slot resolves (the header contract 400 lines
            -- above), so aborting here spends nothing and returns the card.
            -- Refusing before the raise is still worth it because the abort
            -- below can name the spell and the seat gets one clear line.
            if #options == 0 then
                if slot.optional or slot.decline_skips then
                    -- S35 Stage B (A3): skip_values(), not a bare {} -- the
                    -- anti-Rippling-shift measure (see the helper at the top
                    -- of step). An optional middle slot with skip_value set
                    -- contributes its placeholder, so later answers keep
                    -- their authored index.
                    --
                    -- S35 fix round (F3-1): decline_skips skips here too.
                    -- With a non-empty window the seat may ALWAYS decline
                    -- into a full-price skip, so the empty window's only
                    -- possible outcome is that same skip -- aborting instead
                    -- was self-contradictory, and on the Mind Harvest shape
                    -- (reveal_hidden, announce already printed above) it was
                    -- a repeatable FREE probe of whether the opponent's hand
                    -- holds a filter-passing card. Looking IS casting: the
                    -- cast resolves at full charge having taken nothing.
                    accept(skip_values())
                else
                    abort("No cards to name for " .. tostring(card_name))
                end
                return
            end
            -- S273 fix round (F1): see by_default. A decline_skips slot keeps
            -- its printed skip (its on_cancel below runs that first).
            local default_pick = by_default(slot, options, accept)
            Phases._prompt_spell_slot_choice(asker(slot), "action_select_spell_slot_card_name", {
                -- context.card_name is the CARD_DB key of the SPELL BEING CAST,
                -- never the card being picked -- the same convention the mode
                -- and item slots hold, and what every renderer reads for the
                -- title. The per-slot label rides on `prompt`; S29 learned that
                -- one by passing a label through the card_name parameter and
                -- watching the HUD double-name the spell.
                card_name = card_name,
                prompt = slot.prompt or card_name,
                options = options,
                -- S31, see `compelled` above.
                mandatory = compelled,
                -- S35 fix round (F3-4): the callback needs to know that
                -- on_cancel COMMITS on this slot, so an unrecognized envelope
                -- can be re-raised instead of landing there. Normalised to
                -- true/nil like `mandatory` above, and only this branch sets
                -- it: decline_skips on any other kind is refused at raise.
                decline_skips = slot.decline_skips and true or nil,
            }, {
                on_pick = function(value)
                    accept({ value })
                end,
                on_cancel = function()
                    -- S35 Stage B (A3): `decline_skips` -- Mind Harvest's
                    -- "Cancel keeps nothing; the cast still resolves". The
                    -- walk spends nothing on abort, so on a reveal_hidden
                    -- slot a plain decline would be a FREE browse of the
                    -- opponent's hand -- looking must BE casting. With the
                    -- flag, a decline skips the slot (with its placeholder)
                    -- and the walk continues; without it, decline keeps
                    -- meaning "cancel the cast", byte for byte. Only a
                    -- LITERAL decline reaches here on a decline_skips slot:
                    -- the callback re-raises unrecognized envelopes (F3-4).
                    if slot.decline_skips then
                        accept(skip_values())
                        return
                    end
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort(nil)
                end,
                -- Same three-way wiring as the mode and item branches, and the
                -- refusal arm is the load-bearing one: a slot whose refusal does
                -- not reach abort_refused strands a half-answered walk with no
                -- pending decision and no continuation -- a measured freeze, not
                -- a cosmetic gap (S29 found it, S30 A1 routed it through the
                -- caller's own on_refused where there is one).
                on_refused = function()
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort_refused()
                end,
            })
            return
        end

        -- S34: the ANCHORED POSITION slot -- the answer is a board point
        -- `{x, y, z}`, and the player supplies it by DRAGGING THE STANDEE of
        -- the unit an EARLIER slot named (default the previous slot; `on_slot`
        -- overrides, the item branch's convention). Mirrors the AP-skill
        -- position picker (Phases._prompt_skill_position) on a SEPARATE mode
        -- string and pending holder, deliberately: in a reaction the responder
        -- is not the active player and the dragged ally is not the active
        -- unit, so main.lua's drop door keys on
        -- `Phases._pending_position_spell.unit_id` -- never on
        -- `State.current_activation` -- and must sit before the
        -- activated-unit gate.
        if slot.kind == "position" then
            -- S34 fix round [0]: required by the shared re-prompt bound, and
            -- it is the two RE-RAISES in the callback below (compelled
            -- decline, refused destination) that make it required --
            -- _bounded_reraise's streak is CONSECUTIVE only because every
            -- raise passes through here. At the TOP of the branch, before its
            -- own early returns, so a raise that bails still counts as "the
            -- flow moved on" (the contract on _note_prompt_raised itself).
            _note_prompt_raised("action_select_spell_slot_position")
            -- A drag is physical and the anchor geometry belongs to the seat
            -- that named it -- the unit branch's reasoning, one kind over.
            -- `answered_by` is not supported here; say so instead of dropping
            -- the field.
            --
            -- S35 Stage D1: RELAXED FOR THE FREE VARIANT ONLY. The refusal's
            -- rationale is standee-geometry OWNERSHIP -- the anchor is some
            -- seat's own unit -- and the free variant's neutral engine-spawned
            -- marker voids it. Mind Harvest's printed "your opponent must
            -- deploy it" needs exactly this: a free position slot routed with
            -- `answered_by = "opponent"` (+ mandatory), whose decision
            -- player_key below is asker(slot) so every ownership gate in
            -- ui.lua follows the routing.
            if not slot.free and asker(slot) ~= pk then
                abort(
                    "Target slot "
                        .. i
                        .. " of "
                        .. tostring(card_name)
                        .. " is a position slot and cannot be answered by another seat"
                )
                return
            end

            -- S35 Stage D1 -- the FREE variant (`free = true`): no anchor
            -- unit, no standee. The engine spawns a neutral TARGET MARKER at
            -- the battlefield centre and the answering seat drags THAT to the
            -- destination; main.lua's drop door matches the marker by its
            -- reserved NAME plus mode plus decision type plus
            -- not-a-registered-unit (Stage D fix round F1 -- NEVER by guid,
            -- see teardown_marker below), and the holder carries the marker
            -- OBJECT REFERENCE and NO unit_id, so the anchored door key can
            -- never claim a marker drop and vice versa.
            -- A VARIANT FLAG, deliberately not a new kind: same decision
            -- type, same ui chain arm, same Cancel row, same is_pos_pick
            -- gate -- and no new `slot.kind ==` string for the s30/s33
            -- source scans to miss.
            if slot.free then
                local seat = asker(slot)

                -- S179: the marker's three helpers moved to module scope
                -- verbatim (Phases._teardown_target_marker / _init_target_marker /
                -- _spawn_target_marker, doc blocks there) so Answer the Call's
                -- fallback handle is the same marker. Thin locals keep this
                -- fork's call sites unchanged.
                ---@param marker userdata|nil
                local function teardown_marker(marker)
                    Phases._teardown_target_marker(marker)
                end

                ---@return userdata|nil marker
                local function spawn_marker()
                    return Phases._spawn_target_marker(seat)
                end

                ---The shared rejection channel: bounded re-raise (the SAME
                ---cap and per-type streak the anchored branch counts on, so
                ---an answerer alternating rejection shapes still meets one
                ---cap), give-up line on exhaustion. The caller aborts when
                ---this returns false -- or, on a slot that is BOTH mandatory
                ---and free, forfeits to the default destination (MH-1), and
                ---the give-up line says which so it cannot claim a cancel
                ---that will not happen.
                ---@param choice any
                ---@param why string fragment for the amber re-prompt line
                ---@param verb string "declined"|"refused" for the give-up line
                ---@param before_reraise function|nil S180 fix round (Q-A): run
                ---       only when the slot IS re-raised (a dragged model goes
                ---       home then -- never on the forfeit, which keeps it)
                ---@return boolean reraised
                local function reraise_or_give_up(choice, why, verb, before_reraise)
                    if _bounded_reraise("action_select_spell_slot_position", choice, why) then
                        if before_reraise then
                            before_reraise()
                        end
                        step(i)
                        return true
                    end
                    if printToAll then
                        -- Hoisted: the inline conditional ran past the
                        -- 120-column limit, and the two tails must stay
                        -- literally true about which terminal follows.
                        local tail = compelled and "forfeiting the placement rather than asking again."
                            or "cancelling this cast rather than asking again."
                        printToAll(
                            "[decision] action_select_spell_slot_position: still "
                                .. verb
                                .. " after "
                                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                .. " re-prompts — "
                                .. tail,
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                    return false
                end

                ---Stage D fix round MH-1 (ruled): the give-up terminal on a
                ---slot that is BOTH mandatory and free. abort(nil) here
                ---re-opened -- in bounded form, on exactly the card the
                ---machinery was built for -- the defect the compelled
                ---re-raise loop exists to close (see the `mandatory` header
                ---above): the OPPONENT could decline-spam Mind Harvest's
                ---compelled deploy four times and annul the whole cast at
                ---zero cost, after the announced hand-browse was consumed.
                ---(Abort-at-cap on compelled slots is a pre-existing
                ---engine-wide property -- the mandatory card_name give-up
                ---also aborts -- but this is the first slot where the
                ---compelled seat is the OPPONENT with an incentive to
                ---stall.) Ruled forfeit-to-default: the staller loses
                ---placement choice, not the caster the cast -- commit the
                ---battlefield centre, the same default the resolvers already
                ---apply to a nil position, and say so loudly.
                ---S321 (owner ruling 2026-12-26, Mind Harvest deploys by the normal deploy rules): the centre
                ---is the default only while the slot's own check takes it; else the legal point nearest the
                ---centre (a 1" lattice over the battlefield, by the same check). With no legal point at all the
                ---centre is committed as before (the resolver then refuses it: an open owner question).
                local function forfeit_to_default()
                    local point, where = { 0, 1, 0 }, "the battlefield centre"
                    if not Phases.spell_position_check(slot, point, answers, per_slot, pk, trigger_context) then
                        local bb = Config.BATTLEFIELD_BOUNDS
                        local cands = {}
                        for gx = math.ceil(bb.min_x), math.floor(bb.max_x) do
                            for gz = math.ceil(bb.min_z), math.floor(bb.max_z) do
                                cands[#cands + 1] = { gx, 1, gz, gx * gx + gz * gz }
                            end
                        end
                        table.sort(cands, function(a, b)
                            if a[4] ~= b[4] then
                                return a[4] < b[4]
                            end
                            if a[1] ~= b[1] then
                                return a[1] < b[1]
                            end
                            return a[3] < b[3]
                        end)
                        for _, c in ipairs(cands) do
                            local p = { c[1], 1, c[3] }
                            if Phases.spell_position_check(slot, p, answers, per_slot, pk, trigger_context) then
                                point, where = p, "the legal point nearest the battlefield centre"
                                break
                            end
                        end
                    end
                    if printToAll then
                        printToAll(
                            tostring(card_name)
                                .. ": the compelled seat gave up placement — deployed at "
                                .. where
                                .. ".",
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                    accept({ point })
                end

                -- S180 (owner): a slot naming `drag_unit_slot` (Dimension
                -- Breach, Mind Harvest: slot 1's card) is answered by a HUMAN
                -- answering seat dragging that unit's OWN idle model out of
                -- ITS tray (main.lua's door) -- Spells.arm_unit_drag, keyed on
                -- the answering seat (Mind Harvest: the opponent, whose card
                -- it is). Armed, there is no marker; with no idle model, a bot,
                -- an agent or an auto-resolver nothing is armed and the marker
                -- below is spawned exactly as before. The decision and its
                -- context are unchanged either way (the record is Spells',
                -- which the agent snapshot never ships).
                local rd = nil
                if slot.drag_unit_slot and Spells and Spells.arm_unit_drag then
                    local named = per_slot[slot.drag_unit_slot]
                    rd = Spells.arm_unit_drag(seat, named and named[1], nil, { caster = pk, spell = card_name })
                end
                ---Every exit of a dragging prompt disarms it: a dropped model
                ---goes home unless `accepted` (then it is handed to the
                ---resolver). Once per raise; a no-op without a record.
                ---@param accepted boolean|nil
                local function release(accepted)
                    if rd then
                        local mine = rd
                        rd = nil
                        Spells.disarm_unit_drag(accepted, card_name, mine)
                    end
                end
                local function send_home()
                    release(false)
                end

                ---S180 fix round (Q-B): under the drag a COMPELLED slot's
                ---counted refusal says how many more refused drops forfeit the
                ---placement (a human can now reach the count by dragging). The
                ---marker flow's lines are unchanged.
                ---@param line string
                ---@return string
                local function counted_line(line)
                    if not (rd and compelled) then
                        return line
                    end
                    local left = MAX_UNRECOGNISED_REPROMPTS
                        - (_unrecognised_streak["action_select_spell_slot_position"] or 0)
                    if left < 1 then
                        return line
                    end
                    return line
                        .. " ("
                        .. left
                        .. (left == 1 and " more refused drop" or " more refused drops")
                        .. " and the unit is placed at the battlefield centre)"
                end

                ---The give-up terminal of a counted refusal: a compelled slot
                ---forfeits -- handing a dropped model to the resolver, so THAT
                ---model is claimed in place at the forfeit point (Q-A: never
                ---another seat's, never one gliding home) -- else the cast is
                ---cancelled and the model goes home.
                local function give_up_refused()
                    if compelled then
                        release(true)
                        forfeit_to_default()
                        return
                    end
                    release(false)
                    abort(nil)
                end

                -- Armed BEFORE the raise, marker included -- the anchored
                -- branch's reasoning verbatim: the prompt is on screen the
                -- moment set_pending_decision returns, so the drag it asks
                -- for must already have something to drag. `prior_mode` as in
                -- S34 fix round [10]: restored, never nilled, on every exit.
                Phases._pending_position_spell = {
                    marker = (rd == nil) and spawn_marker() or nil,
                    prior_mode = Phases._action_mode,
                }
                Phases._action_mode = "spell_pick_position"
                ---S180: the record is matched to THIS decision by identity
                ---(Spells.unit_drag), the anchored branch's P-C -- bound
                ---BEFORE the raise (the HUD reads it as it renders). Inline so
                ---the raise keeps its literal payload (the s37 / s68 source
                ---scans read `type =` right after the raise call).
                ---@param dd table
                ---@return table
                local function bound(dd)
                    if rd and Spells.bind_unit_drag_decision then
                        Spells.bind_unit_drag_decision(dd)
                    end
                    return dd
                end
                State.set_pending_decision(bound({
                    type = "action_select_spell_slot_position",
                    player_key = seat,
                    context = {
                        card_name = card_name,
                        prompt = slot.prompt or card_name,
                        -- The renderer keys the marker instruction on this
                        -- (ui.lua _show_spell_slot_position); no unit_id.
                        free = true,
                        -- S31, see `compelled` above.
                        mandatory = compelled,
                        -- S92 (Stage 3a): the callback's own checks (bounds
                        -- envelope, then the def's filter on the walk's real
                        -- answers) as a pure probe: check(dest) -> ok, reason.
                        -- (S178 round 3: a named function, so the agent bridge's mirror makes the same probe)
                        check = Events.named("spell_position_check", {
                            slot = slot,
                            answers = answers,
                            per_slot = per_slot,
                            pk = pk,
                            tc = trigger_context,
                        }),
                    },
                    callback = function(choice)
                        -- EVERY exit clears the pair first (restore, don't
                        -- nil -- fix [10]) and destroys the marker: an answer
                        -- has arrived, so nothing owns it any more. The two
                        -- re-raise paths re-arm pair AND marker by
                        -- re-entering step(i).
                        local held = Phases._pending_position_spell
                        Phases._action_mode = held and held.prior_mode or nil
                        Phases._pending_position_spell = nil
                        teardown_marker(held and held.marker)
                        if choice == "cancel" or type(choice) ~= "table" or choice.destination == nil then
                            release(false)
                            if compelled then
                                -- A decline is an ANSWER on a compelled slot:
                                -- re-raise, bounded by the shared cap (the
                                -- anchored branch's reasoning; unlike there,
                                -- the re-raise is always answerable while the
                                -- spawn surface works -- a fresh marker is
                                -- respawned by step(i)). Exhausting the cap
                                -- FORFEITS instead of aborting (MH-1): a
                                -- compelled seat must not stall its way out.
                                if reraise_or_give_up(choice, "this destination cannot be declined", "declined") then
                                    return
                                end
                                forfeit_to_default()
                                return
                            end
                            abort(nil)
                            return
                        end
                        local dest = choice.destination
                        -- S35 Stage D1: the DEFAULT battlefield-bounds clause,
                        -- BEFORE the card's own position_filter -- table
                        -- physics belongs to the engine, rules to the def.
                        -- The Placement._handle_drop envelope: bounds plus
                        -- the placement auto-correct tolerance. A destination
                        -- that is not a table of numbers is off-table by
                        -- definition, not a crash.
                        -- S92 (Stage 3a): both clauses (this envelope, then the
                        -- def's filter below) are judged by ONE pure read,
                        -- Phases._spell_position_status -- the read context.check
                        -- answers through. The arms are unchanged.
                        local status, reason =
                            Phases._spell_position_status(slot, dest, answers, per_slot, pk, trigger_context)
                        if status == "bounds" then
                            -- S180 fix round: under the drag the model goes home
                            -- on the re-raise / cancel, and is KEPT for the
                            -- forfeit (give_up_refused). A drop back in the
                            -- seat's own tray area never reaches here (Q-B: no
                            -- answer, main.lua's door).
                            -- S193 (R-H2): to the answering seat only.
                            Phases._tell_seat(
                                seat,
                                counted_line(tostring(card_name) .. ": that point is not on the battlefield"),
                                REFUSAL_AMBER
                            )
                            if reraise_or_give_up(choice, "the destination was refused", "refused", send_home) then
                                return
                            end
                            -- MH-1, the OFF-BATTLEFIELD shape of the same
                            -- stall: dropping the marker off the table four
                            -- times is exactly as cheap as declining four
                            -- times, so a compelled seat must reach the same
                            -- forfeit here or the veto simply moves channels.
                            give_up_refused()
                            return
                        end
                        if status ~= "ok" then
                            -- The filter ran under pcall, and a THROW IS NOT A
                            -- RULES REFUSAL (the F3 doctrine) -- the anchored
                            -- branch's wiring, minus the standee snaps (S180:
                            -- a dragged model goes home on both such exits).
                            if status == "throw" then
                                release(false)
                                abort("Could not validate the destination for " .. tostring(card_name))
                                return
                            end
                            if status == "refused" then
                                -- S193 (R-H2): to the answering seat only.
                                Phases._tell_seat(
                                    seat,
                                    counted_line(reason or (tostring(card_name) .. ": that destination is not legal")),
                                    REFUSAL_AMBER
                                )
                                if reraise_or_give_up(choice, "the destination was refused", "refused", send_home) then
                                    return
                                end
                                -- MH-1, third and last give-up terminal: a
                                -- card whose position_filter keeps refusing
                                -- is the same stall one layer down. Since S62
                                -- (B-17) Dimension Breach and Mind Harvest --
                                -- the compelled one -- author a free-slot
                                -- filter (the base fully on the battlefield),
                                -- so this arm is live through a shipped card:
                                -- four drops within a base radius of the edge
                                -- forfeit to the default. Before S62 it was
                                -- reachable only through a synthetic def. The
                                -- forfeit commits {0,1,0} WITHOUT re-running
                                -- the filter: the default is the engine's
                                -- answer to a seat that will not answer, and
                                -- re-refusing it would just restore the veto.
                                give_up_refused()
                                return
                            end
                        end
                        -- S180: a dragged model stays where it was dropped and
                        -- is handed to the resolver (Spells.take_unit_handoff);
                        -- the cast's end sends it home if nothing claimed it.
                        release(true)
                        accept({ dest })
                    end,
                    on_refused = function()
                        -- The pair AND the marker were armed before the
                        -- raise, so a refused render must clear both --
                        -- otherwise the next marker drop resolves a ghost and
                        -- the marker leaks. Restore, don't nil (fix [10]).
                        local held = Phases._pending_position_spell
                        Phases._action_mode = held and held.prior_mode or nil
                        Phases._pending_position_spell = nil
                        teardown_marker(held and held.marker)
                        release(false)
                        abort_refused()
                    end,
                }))
                return
            end

            local src = per_slot[slot.on_slot or (i - 1)]
            local anchor_uid = src and src[1]
            if not (anchor_uid and State.units[anchor_uid]) then
                -- The earlier slot's answer may not be a unit at all (a mode
                -- string, a skipped optional slot). An optional position slot
                -- skips; a required one aborts by name -- there is no standee
                -- to drag, so no prompt could ever be answered.
                if slot.optional then
                    accept({})
                else
                    abort("No unit to drag for " .. tostring(card_name))
                end
                return
            end
            ---Snap the anchor standee back to its logical position: the
            ---player may have nudged it before cancelling, and a refused
            ---destination leaves it wherever the drop landed.
            ---@param instant boolean|nil true on the ACCEPT path -- see below
            local function snap_anchor_back(instant)
                local anchor = State.units[anchor_uid]
                if anchor and anchor.guid and getObjectFromGUID then
                    local obj = getObjectFromGUID(anchor.guid)
                    if obj and anchor.position then
                        if instant then
                            -- INSTANT setPosition, and it is load-bearing: TTS
                            -- silently REFUSES a setPositionSmooth on an object
                            -- that is already smooth-moving, so a smooth snap
                            -- here would swallow the RESOLVER's own smooth move
                            -- to the destination -- measured live (S34): the
                            -- dragged Mauler ended HOME while logically at the
                            -- destination. The terminal snaps (decline,
                            -- refusal, throw) stay smooth: nothing moves the
                            -- standee after them.
                            pcall(function()
                                obj.setPosition(anchor.position)
                            end)
                        else
                            Phases._snap_standee_to(obj, anchor.position)
                        end
                    end
                end
            end
            -- Armed BEFORE the raise: the prompt is on screen the moment
            -- set_pending_decision returns, so a drag can already happen --
            -- a walk that armed the pair only later would leave a window
            -- where the drop the prompt just asked for snaps back as a stray.
            --
            -- S34 fix round [10] -- `prior_mode`: the mode being OVERWRITTEN
            -- (an armed Shift/Charge toggle), saved on the holder and
            -- RESTORED -- not nilled -- on every exit, so casting or
            -- cancelling a position-slot spell no longer silently drops the
            -- toggle. On a re-raise the restore has already run, so
            -- re-reading Phases._action_mode here re-captures the SAME prior.
            Phases._pending_position_spell = { unit_id = anchor_uid, prior_mode = Phases._action_mode }
            Phases._action_mode = "spell_pick_position"
            -- S179 (owner): a slot naming `drag_unit_slot` (Answer the Call:
            -- slot 1's card) is answered by a HUMAN seat dragging that unit's
            -- OWN model out of its tray (main.lua's door), the green ring round
            -- the anchor -- Spells.arm_unit_drag. Nothing is armed for
            -- a bot, an agent or an auto-resolver: they answer by point, and the
            -- anchored slot below stays exactly what it was for them. Armed
            -- before the raise for the reason the pair is; the decision, its
            -- context and the holder are unchanged either way (the record is
            -- Spells', which the agent snapshot never ships).
            local dragging = false
            if slot.drag_unit_slot and Spells and Spells.arm_unit_drag then
                local named = per_slot[slot.drag_unit_slot]
                dragging = Spells.arm_unit_drag(pk, named and named[1], anchor_uid, { caster = pk, spell = card_name })
                    ~= nil
            end
            ---Every exit of a dragging prompt disarms it (the ring, the
            ---marker, a dropped model home unless `accepted`); a plain one
            ---snaps the anchor as it always did.
            ---@param accepted boolean|nil
            ---@param instant boolean|nil
            local function release(accepted, instant)
                if dragging then
                    Spells.disarm_unit_drag(accepted, card_name)
                else
                    snap_anchor_back(instant)
                end
            end
            local decision = {
                type = "action_select_spell_slot_position",
                player_key = pk,
                context = {
                    card_name = card_name,
                    prompt = slot.prompt or card_name,
                    unit_id = anchor_uid,
                    -- S99 F4: what the drag marks, when it is not the
                    -- anchor's own destination (ui.lua renders it).
                    drag_goal = slot.drag_goal,
                    -- S31, see `compelled` above.
                    mandatory = compelled,
                    -- S92 (Stage 3a): the callback's own check (the def's
                    -- filter on the walk's real answers) as a pure probe:
                    -- check(dest) -> ok, reason.
                    -- (S178 round 3: a named function, so the agent bridge's mirror makes the same probe)
                    check = Events.named("spell_position_check", {
                        slot = slot,
                        answers = answers,
                        per_slot = per_slot,
                        pk = pk,
                        tc = trigger_context,
                    }),
                },
                callback = function(choice)
                    -- EVERY exit clears the pair first (defensive, like
                    -- _prompt_skill_position's callback): a leaked mode makes
                    -- the NEXT standee drop resolve a decision that no longer
                    -- exists. The mode is RESTORED to the saved prior, never
                    -- nilled (fix [10]). The two re-raise paths below re-arm
                    -- the pair by re-entering step(i).
                    local held = Phases._pending_position_spell
                    Phases._action_mode = held and held.prior_mode or nil
                    Phases._pending_position_spell = nil
                    if choice == "cancel" or type(choice) ~= "table" or choice.destination == nil then
                        release()
                        if compelled then
                            -- A decline is an ANSWER on a compelled slot: the
                            -- slot re-raises. Nothing was accepted, so
                            -- answers/per_slot are untouched, and unlike the
                            -- unit branch there is no candidate scan to run
                            -- dry -- the anchor already passed the State.units
                            -- guard above.
                            --
                            -- ⚠️ THAT GUARD IS NOT "the re-raise can always be
                            -- answered" (S34 fix round [16]): it checks
                            -- State.units only, never that a DRAGGABLE STANDEE
                            -- exists (anchor.guid may name nothing). A future
                            -- mandatory position slot whose anchor has no live
                            -- standee is a genuine soft-lock -- the renderer
                            -- suppresses Cancel and no drop can ever arrive --
                            -- which is one more reason the re-raise below is
                            -- BOUNDED. No shipped def sets mandatory here.
                            --
                            -- Bounded by the SAME cap and per-type streak the
                            -- unit and list kinds use (fix [0]): with an
                            -- auto-resolver installed each re-raise is a
                            -- nested frame, and unbounded it strands the walk
                            -- in state.lua's depth-cap give-up with the pair
                            -- leaked armed.
                            if
                                _bounded_reraise(
                                    "action_select_spell_slot_position",
                                    choice,
                                    "this destination cannot be declined"
                                )
                            then
                                step(i)
                                return
                            end
                            if printToAll then
                                printToAll(
                                    "[decision] action_select_spell_slot_position: still declined after "
                                        .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                        .. " re-prompts — cancelling this cast rather than asking again.",
                                    { r = 1, g = 0.3, b = 0.3 }
                                )
                            end
                            -- 🔴 NOT State.note_decision_gave_up, for the
                            -- reason spelled out at the sibling give-up in
                            -- Phases._prompt_spell_slot_choice: that signal
                            -- means "no prompt is up, the callback will never
                            -- run", and none of it is true here -- abort(nil)
                            -- is the walk's own terminal and the flow
                            -- continues. The pair is already cleared above and
                            -- nothing re-arms it on this path. Falls THROUGH
                            -- to the shared abort below.
                        end
                        abort(nil)
                        return
                    end
                    local dest = choice.destination
                    -- S92 (Stage 3a): judged by Phases._spell_position_status,
                    -- the one read context.check answers through (an anchored
                    -- slot has no bounds envelope: the filter alone).
                    local status, reason =
                        Phases._spell_position_status(slot, dest, answers, per_slot, pk, trigger_context)
                    if status ~= "ok" then
                        -- The filter ran under pcall, and a THROW IS NOT A RULES
                        -- REFUSAL (the F3 doctrine): a faulted filter aborts with
                        -- its own message rather than re-prompting forever on a
                        -- question it can never answer.
                        if status == "throw" then
                            -- Fix [5]: the throw arm was the one non-accept
                            -- exit that left the standee at the UNVALIDATED
                            -- drop point while the cast unwound.
                            release()
                            abort("Could not validate the destination for " .. tostring(card_name))
                            return
                        end
                        if status == "refused" then
                            -- S179 fix round (P-B): under the drag, the range
                            -- refusal says what the HUD sentence says
                            -- (Spells.reinforcement_refusal_line).
                            local line = dragging
                                    and Spells.reinforcement_refusal_line
                                    and Spells.reinforcement_refusal_line(card_name, anchor_uid, reason)
                                or nil
                            -- S193 (R-H2): to the answering seat only (an
                            -- anchored position slot is answered by `asker`).
                            Phases._tell_seat(
                                asker(slot),
                                line or reason or (tostring(card_name) .. ": that destination is not legal"),
                                REFUSAL_AMBER
                            )
                            -- A refused destination RE-RAISES the same slot: a
                            -- bad drop re-prompts instead of
                            -- casting-then-silently-failing. The player may
                            -- still cancel out, so no livelock -- and the
                            -- filter must be PURE, because re-raises call it
                            -- again. Bounded exactly like the decline channel
                            -- above (fix [0]) and counted on the SAME per-type
                            -- streak, so an answerer alternating the two
                            -- rejection shapes still meets one cap.
                            release()
                            if
                                _bounded_reraise(
                                    "action_select_spell_slot_position",
                                    choice,
                                    "the destination was refused"
                                )
                            then
                                step(i)
                                return
                            end
                            if printToAll then
                                printToAll(
                                    "[decision] action_select_spell_slot_position: still refused after "
                                        .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                        .. " re-prompts — cancelling this cast rather than asking again.",
                                    { r = 1, g = 0.3, b = 0.3 }
                                )
                            end
                            abort(nil)
                            return
                        end
                    end
                    -- S34 fix round [2] -- THE DRAG IS AN ANSWER, NOT A MOVE:
                    -- only resolvers move units. Once accept runs, nothing
                    -- owns the physically dragged standee, and every
                    -- cast-fails-after-accept path -- a counter-spell, an
                    -- anchored Spell-Immunity ignore, a swift immunity void --
                    -- skips the resolver and would strand it at the
                    -- destination while unit.position never changed. So the
                    -- standee goes HOME at the moment of accept -- INSTANTLY,
                    -- because a smooth snap still in flight makes TTS refuse
                    -- the resolver's own setPositionSmooth (see
                    -- snap_anchor_back) -- and on every void/counter/refuse
                    -- path after accept the board already tells the truth.
                    -- S179: a dragging prompt instead hands the model the seat
                    -- dropped to the resolver, where it stays; the cast's end
                    -- sends it home if nothing claimed it
                    -- (Spells.settle_unit_handoff).
                    release(true, true)
                    accept({ dest })
                end,
                on_refused = function()
                    -- The pair was armed before the raise, so a refused render
                    -- must clear it too -- otherwise the next standee drop
                    -- resolves a ghost. Restore, don't nil (fix [10]).
                    local held = Phases._pending_position_spell
                    Phases._action_mode = held and held.prior_mode or nil
                    Phases._pending_position_spell = nil
                    if dragging then
                        Spells.disarm_unit_drag(false, card_name)
                    end
                    abort_refused()
                end,
            }
            -- S179 fix round (P-C): the record is matched to THIS decision by
            -- identity (Spells.unit_drag).
            if dragging and Spells.bind_unit_drag_decision then
                Spells.bind_unit_drag_decision(decision)
            end
            State.set_pending_decision(decision)
            return
        end

        -- S34: the ROLL slot -- the answer is a die value produced by an
        -- ACTUAL roll raised mid-walk on the `Combat.roll_die` seam (which
        -- honours `Combat._die_override` for tests, short-circuiting BEFORE
        -- any decision is raised -- that is how specs drive this kind
        -- deterministically). The roll is its own slot so that a LATER slot's
        -- `options` can be a pure function of `answers`: an options function
        -- is called up to three times per offer (walk scan, prompt paint,
        -- liveness probe), so a roll inside one is either impure or rolls a
        -- die during a scan of a card the seat never plays.
        --
        -- No `mandatory` handling and no _note_prompt_raised/_bounded_reraise:
        -- a die_roll decision paints no decline and has no rejection loop to
        -- bound -- the physical roll (or the override) is the only answer it
        -- ever produces.
        if slot.kind == "roll" then
            -- The roller is the walk's own seat -- the caster, or the
            -- responder in a reaction (Fortune's Favor: "the RESPONDER rolls
            -- the extra die", and the reaction walk already runs at the
            -- responder's pk). No card routes a roll, and die_roll prompts
            -- are owner-less spectacles in the renderer, so a routed one
            -- would have no seat gate at all. Say so instead of dropping the
            -- field, the unit branch's reasoning.
            if asker(slot) ~= pk then
                abort(
                    "Target slot "
                        .. i
                        .. " of "
                        .. tostring(card_name)
                        .. " is a roll slot and cannot be answered by another seat"
                )
                return
            end
            Combat.roll_die(pk, function(value)
                -- S34 fix round [2] -- COERCE, THEN VALIDATE. Every seat path
                -- delivers a number (the die waiter's envelope), but a
                -- driver's resolve_decision, a replay, or an auto resolver
                -- that does not handle die_roll (state.lua invokes the
                -- callback with whatever it returned, nil included) can
                -- deliver a string or nil -- and an unvalidated nil used to
                -- ride accept({ nil }): the slot contributed nothing, the
                -- answers array came up one entry short, and every later
                -- slot read the wrong index (the F3 disease). A non-answer
                -- is a CANCELLATION -- loud, and nothing spent -- not an
                -- engine failure.
                local coerced = tonumber(value)
                if coerced == nil then
                    if printToAll then
                        printToAll(
                            "[decision] die_roll: not a die value ("
                                .. _render_choice(value)
                                .. ") — cancelling the cast.",
                            REFUSAL_AMBER
                        )
                    end
                    abort(nil)
                    return
                end
                -- The engine's own copy of the roll (COERCED -- the
                -- §9-preferred operand must be typed like the driver fallback
                -- it outranks), for the payload-authority rule
                -- (answer_protocol.md §9): a resolver that also receives
                -- the trigger context must prefer this over the positional
                -- answer, which a driver (or Stage 3's bot) can fabricate.
                if trigger_context then
                    trigger_context.extra_die_value = coerced
                end
                accept({ coerced })
            end, {
                -- _show_die_roll reads `reason` for its headline label
                -- (DIE_ROLL_LABELS, else underscores->spaces upper-cased) and
                -- attacker_card/target_card for a parenthetical suffix -- the
                -- card name IS the reason here, and no attacker/target pair
                -- applies. `prompt` is not read by today's renderer; it rides
                -- along as the per-slot label convention every other kind
                -- carries, for any renderer that grows one.
                reason = card_name,
                prompt = slot.prompt,
                -- Lifted onto the decision by Combat.roll_die itself; without
                -- it a refused render strands a half-answered walk with no
                -- pending decision and no continuation (the S29/S30 freeze
                -- class the other kinds' on_refused wiring exists to stop).
                on_refused = function()
                    abort_refused()
                end,
            })
            return
        end

        -- S34: the NUMBER slot -- the answer is an integer picked from
        -- [min..max] (each a literal or a function of the answers so far via
        -- resolve_field; min defaults to 1), one button per amount on the
        -- SHARED paginating card-pick panel. The value that lands in
        -- `answers` is the NUMBER, not its label: the panel resolves
        -- entry.name verbatim (ui.lua's _card_pick_values) and
        -- _prompt_spell_slot_choice's `valid` set keys numbers as readily as
        -- strings, so no resolver ever tonumber()s a button label.
        if slot.kind == "number" then
            local min_v, min_faulted = resolve_field(slot.min)
            local max_v, max_faulted = resolve_field(slot.max)
            if min_faulted or max_faulted then
                -- The F3 doctrine: a throw is not an empty range. `optional`
                -- must mean "the range computed cleanly and was empty",
                -- never "the range threw" -- a skip here would cast with the
                -- answers array one entry short.
                abort("Could not compute the number range for " .. tostring(card_name))
                return
            end
            if min_v == nil then
                min_v = 1
            end
            -- S34 fix round [8]: non-FINITE bounds are the same authoring
            -- mistake as a string, caught the same way. NaN passes a bare
            -- type() check and every comparison guard (NaN < min is false),
            -- then raises over an EMPTY options list -- the dead-looking
            -- backstop prompt; math.huge makes the options loop below
            -- unbounded.
            if
                type(min_v) ~= "number"
                or type(max_v) ~= "number"
                or min_v ~= min_v
                or max_v ~= max_v
                or min_v == math.huge
                or min_v == -math.huge
                or max_v == math.huge
                or max_v == -math.huge
            then
                -- An AUTHORING mistake (a missing max, a mistyped literal),
                -- named as one -- not a rules-shaped "no legal amount" on a
                -- cast the seat has already dragged the card for.
                abort(
                    "Target slot "
                        .. i
                        .. " of "
                        .. tostring(card_name)
                        .. " has a non-number amount range (min="
                        .. tostring(min_v)
                        .. ", max="
                        .. tostring(max_v)
                        .. ")"
                )
                return
            end
            -- S34 fix round [8] -- THE BRANCH'S CONTRACT IS INTEGERS: one
            -- button per whole amount. Fractional bounds are floored (both of
            -- them, per the ruling) rather than refused, so an authored
            -- half-value narrows the range instead of painting 1.5-buttons.
            min_v = math.floor(min_v)
            max_v = math.floor(max_v)
            if max_v < min_v then
                -- A range that narrows to nothing is this kind's "no
                -- candidates": skippable when the author said so, fatal
                -- otherwise (Somber Surrender's amount is 1..health of the
                -- ally slot 1 named -- health 0 means no legal cast).
                if slot.optional then
                    accept({})
                else
                    abort("No legal amount for " .. tostring(card_name))
                end
                return
            end
            local options = {}
            for n = min_v, max_v do
                table.insert(options, { value = n, label = tostring(n) })
            end
            -- The shared raise: `mandatory`, the decline re-raise and the
            -- bounded streak all ride along inside _prompt_spell_slot_choice
            -- (which also calls _note_prompt_raised) -- nothing to duplicate
            -- here.
            -- S273 fix round (F1): see by_default.
            local default_pick = by_default(slot, options, accept)
            Phases._prompt_spell_slot_choice(asker(slot), "action_select_spell_slot_number", {
                card_name = card_name,
                prompt = slot.prompt or card_name,
                options = options,
                -- S31, see `compelled` above.
                mandatory = compelled,
            }, {
                on_pick = function(value)
                    accept({ value })
                end,
                on_cancel = function()
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort(nil)
                end,
                -- Same three-way wiring as the mode, item and card_name
                -- branches; the refusal arm is the load-bearing one (see the
                -- card_name branch's note on the measured freeze).
                on_refused = function()
                    if default_pick then
                        default_pick()
                        return
                    end
                    abort_refused()
                end,
            })
            return
        end

        -- An unknown slot kind must not silently cast a half-composed spell:
        -- that is the exact failure this protocol exists to remove.
        abort("Unsupported target slot kind: " .. tostring(slot.kind))
    end

    step(1)
end

---The names a pile-sourced `card_name` slot enumerates: `State.players[owner]
---[source]`, plus -- S103, for a `source = "hand"` slot carrying
---`include_seeker` -- the owner's Seeker while it is in the Seeker zone. A
---Seeker "can be played from the Seeker zone like a unit from hand" (game_rules
---§2.1) and never enters the hand, so a "Play a unit" channel (Answer the Call,
---Dimension Breach) that read the hand alone could never play it. Zone
---membership is the deploy door's own predicate (Bridge.seeker_in_zone), so
---this, the deploy HUD's list and Bridge.stage_unit cannot drift. Shared by the
---walk and `_slot_has_candidates`, so the probe and the paint agree. Returns a
---COPY when it appends -- the hand list itself is never written.
---@param slot table
---@param owner string
---@param source string "deck" | "hand" | "discard"
---@return string[]
function Phases._card_name_pile(slot, owner, source)
    local player = State.players[owner]
    local pile = (player and player[source]) or {}
    if not (slot.include_seeker and source == "hand") then
        return pile
    end
    local seeker = player and player.seeker_card
    if not seeker or not (Bridge and Bridge.seeker_in_zone) or not Bridge.seeker_in_zone(owner, seeker) then
        return pile
    end
    local out = {}
    for i, name in ipairs(pile) do
        out[i] = name
    end
    table.insert(out, seeker)
    return out
end

---Could a seat answer this slot AT ALL, right now, with no earlier answers?
---
---🔴 WHY IT EXISTS AND WHOSE RULE IT IS. S32's reaction-availability scan
---(SpellsSwift.check_timing_window) has to decide whether to OFFER a swift
---before the responder has committed to anything; `Phases._walk_target_slots`
---decides what to PAINT once they have. A probe that disagreed with the walk
---offers a card whose picker then aborts with "No cards to name for X" and
---closes the window having interrupted the game for nothing -- the Barter shape
---(docs/architecture/answer_protocol.md §8 ruling 1), one level down. It lives
---HERE, beside the walk, precisely so the next person to change a slot kind's
---candidate rule has both in front of them.
---
---🔴 IT FALLS OPEN, AND THE ASYMMETRY IS DELIBERATE. A wrong `true` costs one
---picker that declines itself -- and nothing else, because the walk does no
---engine work until its last slot resolves, so no echo is spent and no card
---moves. A wrong `false` makes a card the player is holding silently
---unofferable with nothing printed. So every shape this cannot evaluate --
---an `item` slot (its options come from a unit an EARLIER slot named, and
---there is no earlier slot), an unrecognised kind, a predicate that throws --
---returns true.
---
---⚠️ SLOT ONE ONLY, with `answers` and `per_slot` empty. That is what the scan
---needs and all it can honestly compute: slot 2's candidates are a function of
---slot 1's answer, which does not exist yet.
---
---⚠️ AN `optional` SLOT IS ALWAYS ANSWERABLE. The walk's every empty-candidate
---branch consults it and skips the slot rather than aborting, so the cast goes
---through whatever the pile holds.
---
---⚠️ THIS CALLS `card_filter` / `candidate_filter` A THIRD TIME per candidate.
---They were already documented as called at least twice per slot (the walk
---pre-computes, `_prompt_spell_target` recomputes); the purity requirement on
---them stops being a convention and becomes load-bearing.
---@param pk string the seat that would answer
---@param def table the spell definition (for its def-level candidate_filter)
---@param slot table the slot to probe
---@return boolean answerable
function Phases._slot_has_candidates(pk, def, slot, trigger_context)
    if type(slot) ~= "table" then
        return true
    end
    if slot.optional then
        return true
    end
    -- S35 Stage B (A3): a slot carrying `skip` is always answerable -- worst
    -- case the walk skips it. The predicate is a function of the answers so
    -- far, which do not exist at probe time, so evaluating it here would be a
    -- guess -- and the header's asymmetry decides the guess: a wrong true
    -- costs one self-declining picker, a wrong false hides a held card.
    if slot.skip ~= nil then
        return true
    end
    -- S35 fix round (F3-1): so is a slot carrying `decline_skips` -- and this
    -- one is AGREEMENT with the walk, not a guess: an empty window skips with
    -- the placeholder (the walk's #options == 0 arm) and a decline skips with
    -- the placeholder, so no pile contents can make the cast unanswerable.
    -- Short-circuiting before the pile read also keeps this probe from
    -- enumerating the opponent's hidden hand on the Mind Harvest shape.
    if slot.decline_skips then
        return true
    end

    ---Count the paintable entries of an authored option list. Mirrors
    ---`paintable_options` inside the walk: an entry with no VALUE is one entry
    ---by `#` and zero to the panel, and unresolvable even when it paints.
    local function option_count(raw)
        local n = 0
        for _, opt in ipairs(raw or {}) do
            local value
            if type(opt) == "table" then
                value = opt.value
            else
                value = opt
            end
            if value ~= nil then
                n = n + 1
            end
        end
        return n
    end

    ---Resolve a slot field that may be a function of the answers so far. With
    ---no answers yet, a function that indexes one throws -- which falls open,
    ---for the reason in the header.
    local function field(v)
        if type(v) ~= "function" then
            return v, false
        end
        -- S33 Stage F: the trigger context third, exactly as the walk's own
        -- `resolve_field` passes it -- otherwise an options function that
        -- narrows on the trigger would answer differently here than there.
        --
        -- S35 Stage B (A1): `pk` fourth, same agreement -- the seat that would
        -- answer, never State.active_player (this probe runs for REACTION
        -- offers, where the responder is not the active player).
        local ok, out = pcall(v, {}, {}, trigger_context, pk)
        if not ok then
            return nil, true
        end
        return out, false
    end

    -- S33 Stage I: the engine fills this one, so there is nothing to be short
    -- of. Always answerable -- and unlike the fall-open at the bottom of this
    -- function, that is agreement with the walk rather than a guess.
    if slot.kind == "context" then
        return true
    end

    if slot.kind == "mode" then
        local raw, faulted = field(slot.options)
        if faulted then
            return true
        end
        return option_count(raw) > 0
    end

    -- S34: a die can always be rolled -- the roll slot needs no candidates,
    -- no pile and no board state, so this is agreement with the walk (which
    -- can always raise die_roll), not the fall-open guess at the bottom.
    if slot.kind == "roll" then
        return true
    end

    -- S34: the mode arm's mirror, over a numeric range instead of an option
    -- list. A faulted field falls open, and so does a non-number range -- the
    -- walk names that authoring mistake loudly at raise time, and withholding
    -- the card here would hide it instead (the card_name arm's reasoning).
    if slot.kind == "number" then
        local min_v, min_faulted = field(slot.min)
        local max_v, max_faulted = field(slot.max)
        if min_faulted or max_faulted then
            return true
        end
        if min_v == nil then
            min_v = 1
        end
        if type(min_v) ~= "number" or type(max_v) ~= "number" then
            return true
        end
        return max_v >= min_v
    end

    if slot.kind == "card_name" then
        if slot.options ~= nil then
            local raw, faulted = field(slot.options)
            if faulted then
                return true
            end
            return option_count(raw) > 0
        end
        local source = slot.source
        if source ~= "deck" and source ~= "hand" and source ~= "discard" and source ~= "peek" then
            -- An authoring mistake. The walk names it loudly at raise time;
            -- withholding the card here would hide it instead.
            return true
        end
        local source_owner = slot.source_owner
        if source_owner ~= nil and source_owner ~= "caster" and source_owner ~= "opponent" then
            return true
        end
        local owner = pk
        if source_owner == "opponent" then
            owner = (pk == "player1") and "player2" or "player1"
        end
        local pile
        if source == "peek" then
            -- S35 Stage B (A2): the walk's peek fork, mirrored. An
            -- opponent-owner peek and an uncomputable / non-number peek_count
            -- are authoring mistakes the walk refuses loudly at raise, so both
            -- fall OPEN here (the source arm's reasoning, two checks up). A
            -- clean peek probes the SAME top-N window the walk paints --
            -- which is what makes an empty deck withhold the card for free,
            -- and what keeps a filter-passing card BELOW the window from
            -- promising an offer the walk would then refuse.
            if source_owner == "opponent" then
                return true
            end
            -- S35 fix round (F3-3): NaN and n < 1 join faulted/non-number --
            -- the walk refuses each loudly at raise now, so all fall OPEN
            -- here (this arm's own doctrine, two checks up). Same predicate
            -- as the walk's, verbatim, so the two sites cannot drift apart
            -- on which counts are "computable".
            local n, n_faulted = field(slot.peek_count)
            if n_faulted or type(n) ~= "number" or n ~= n or n < 1 then
                return true
            end
            pile = Phases._peek_top(pk, n)
        else
            pile = Phases._card_name_pile(slot, owner, source)
        end
        local seen = {}
        for _, name in ipairs(pile) do
            if not seen[name] then
                seen[name] = true
                local keep = true
                if slot.card_filter then
                    -- Under pcall, exactly as the walk runs it: an author's typo
                    -- must cost ONE option, not the whole offer.
                    local ok_f, keep_f = pcall(
                        slot.card_filter,
                        CARD_DB and CARD_DB[name],
                        name,
                        {},
                        {},
                        pk,
                        trigger_context
                    )
                    keep = (ok_f and keep_f) and true or false
                end
                if keep then
                    return true
                end
            end
        end
        return false
    end

    -- S34: a position slot's anchor is named by an EARLIER slot, and this
    -- probe runs slot-one-only with no answers -- agreement with the walk is
    -- uncomputable, so this is the documented fall-open (a wrong true costs
    -- one self-declining picker; a wrong false hides a held card).
    --
    -- S35 Stage D1: for the FREE variant (`slot.free`) this same `true` is
    -- AGREEMENT, not a fall-open -- a free slot needs no anchor and is always
    -- answerable (the marker is engine-spawned, and the scripted path answers
    -- with no marker at all).
    if slot.kind == "position" then
        return true
    end

    if slot.kind == "unit" then
        local filter, faulted = field(slot.filter)
        if faulted then
            return true
        end
        if filter == nil then
            -- The walk aborts a mandatory unit slot with no filter ("has no
            -- target filter, so nothing can be picked"), so this is not a fall
            -- open -- it is agreement. `target_filter` deliberately has no
            -- `or def.X` tail in the walk's synth either.
            return false
        end
        -- S73 fix round (review drift D3): the walk's OWN synth
        -- (`Phases._unit_slot_synth` -- the one copy of a unit slot's filters
        -- the picker paints from and `Spells.slot_accepts` reads), with no
        -- answers yet, rather than a second hand-built copy of it. The
        -- trigger rides into the composed candidate_filter as its fifth
        -- argument exactly as the walk passes it (S33 Stage F). A synth the
        -- walk would ABORT on (a non-function candidate_filter, a faulted
        -- filter field) falls OPEN here, per the header. Behaviour-identical
        -- on every shipped def (the S73 F1 sweep); the one difference is an
        -- authoring fault no shipped def has -- a faction / rank / exclude
        -- FUNCTION that throws used to fall back to the def's value (a silent
        -- widening) and now falls open like the filter field always did.
        local synth = Phases._unit_slot_synth(nil, def or {}, slot, 1, {}, {}, trigger_context, pk)
        if not synth then
            return true
        end
        -- S271: `any` -- the probe needs one candidate, not the list.
        local ok, candidates = pcall(Phases._get_valid_spell_targets, pk, synth, nil, { any = true })
        if not ok then
            return true
        end
        return #candidates > 0
    end

    -- `item` (its list comes from a unit an earlier slot named) and every
    -- unrecognised kind: see the header.
    return true
end

---Raise one non-unit slot (a fixed option list). Both mode and item slots use
---this: the card-pick panel already paginates, already resolves through
---CARD_PICK_TYPES, and already carries non-card values (dreadful_command puts
---unit ids in the same field), so no second picker and no main.lua edit.
---The answer envelope key is hardcoded `card_name` whatever the semantic
---(ui.lua:5557) -- a naming wart, not a constraint.
---
---S31 -- `context.mandatory`: THE SLOT THAT CANNOT BE DECLINED. With it set,
---ui.lua paints no decline button for this prompt and a decline (or any other
---unusable answer) RE-RAISES the same prompt instead of taking on_cancel. Set
---by Phases._walk_target_slots from `slot.mandatory`; absent everywhere else,
---so every other raise of these three types is unchanged.
---
---🔴 A DECLINE AND A REFUSED RENDER ARRIVE ON DIFFERENT CHANNELS, and only the
---first re-raises. A decline is an ANSWER: State.resolve_decision cleared the
---slot and invoked this callback, so re-raising is a fresh prompt over an empty
---slot -- legal, and the only way to honour "must choose". A refused render
---never reaches this callback at all: UI_Decision.show returns false, main.lua
---clears the decision and fires `on_refused` (opts.on_refused, wired by the
---walk to abort_refused), which unwinds. Re-raising THAT would re-enter the
---render that just failed -- the spin the bound below exists to make
---impossible even if the two ever blur.
---@param pk string
---@param decision_type string
---@param context table {card_name, prompt, options, mandatory?}
---@param opts table {on_pick: fun(value), on_cancel: fun(), on_refused?: fun()}
function Phases._prompt_spell_slot_choice(pk, decision_type, context, opts)
    -- S31: required by the shared re-prompt bound, and it is the RE-RAISE that
    -- makes it required. _note_prompt_raised is what makes the streak
    -- CONSECUTIVE -- a raise that is not a re-prompt clears the counter -- so
    -- without this call a walk that gave up on one cast would carry its count
    -- into the next cast of the same slot kind and give up early.
    _note_prompt_raised(decision_type)
    local valid = {}
    for _, opt in ipairs(context.options or {}) do
        valid[type(opt) == "table" and opt.value or opt] = true
    end
    State.set_pending_decision({
        type = decision_type,
        player_key = pk,
        context = context,
        on_refused = opts.on_refused,
        callback = function(choice)
            local value = type(choice) == "table" and choice.card_name or nil
            -- Decline resolves the bare string "decline", and indexing a
            -- string yields nil -- so a declined pick and an unrecognised
            -- envelope land in the same branch. For every slot where
            -- on_cancel means "cancel the cast" that conflation is harmless
            -- (both refuse to cast); on a decline_skips slot on_cancel
            -- COMMITS the cast with the placeholder, so the two are told
            -- apart below (S35 fix round, F3-4) and garbage re-raises.
            if value == nil or not valid[value] then
                if context.mandatory then
                    -- Compelled: ask again. Bounded by the SAME cap and the
                    -- SAME per-type consecutive counter the unrecognised-answer
                    -- path uses, because an unanswerable prompt re-raised
                    -- forever is a worse failure than the decline it replaces
                    -- -- and with State._decision_auto_resolver installed
                    -- (test_harness, the specs, and whatever Stage 3's bot
                    -- ends up doing) set_pending_decision resolves INLINE, so
                    -- each re-raise is a nested frame, not a fresh event.
                    if _bounded_reraise(decision_type, choice, "this choice cannot be declined") then
                        Phases._prompt_spell_slot_choice(pk, decision_type, context, opts)
                        return
                    end
                    if printToAll then
                        printToAll(
                            "[decision] "
                                .. tostring(decision_type)
                                .. ": still declined after "
                                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                .. " re-prompts — cancelling this choice rather than asking again.",
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                    -- 🔴 NOT State.note_decision_gave_up. That signal means
                    -- "no prompt is up, nothing is queued, the callback will
                    -- never run" (state.lua's own definition) -- and none of
                    -- that is true here: on_cancel is the walk's abort, which
                    -- releases the dragged card and re-prompts the action, or
                    -- runs the calling cast door's own teardown. Raising the
                    -- give-up flag on a flow that continues would hand a poller
                    -- -- the Stage 3 bot, which is the one consumer that cannot
                    -- read the chat line above -- a false engine-health alarm.
                    --
                    -- Falls THROUGH to the shared on_cancel below rather than
                    -- calling its own: the bounded escape and an ordinary
                    -- decline must land on exactly the same teardown, and one
                    -- call site is how that stays true when either is edited.
                elseif context.decline_skips and choice ~= "decline" then
                    -- S35 fix round (F3-4): on a decline_skips slot on_cancel
                    -- is accept-and-continue, so an UNRECOGNISED envelope
                    -- falling into it would silently commit the entire cast
                    -- with the placeholder -- a bot/driver typo spending the
                    -- cast with no re-prompt and no beacon. Garbage is not
                    -- consent: only the literal "decline" may skip. Same
                    -- bounded machinery as the mandatory re-raise above --
                    -- one counter, one cap -- and the bounded escape falls
                    -- through to the SAME teardown an ordinary decline takes
                    -- (skip-and-continue, loudly, after the give-up line):
                    -- aborting instead would re-open the free browse this
                    -- flag exists to close, the window having already been
                    -- painted. `context.mandatory` cannot also be set --
                    -- decline_skips + mandatory is refused at raise.
                    if _bounded_reraise(decision_type, choice, "no branch handles this answer") then
                        Phases._prompt_spell_slot_choice(pk, decision_type, context, opts)
                        return
                    end
                    if printToAll then
                        printToAll(
                            "[decision] "
                                .. tostring(decision_type)
                                .. ": still unhandled after "
                                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                .. " re-prompts — cancelling this choice rather than asking again.",
                            { r = 1, g = 0.3, b = 0.3 }
                        )
                    end
                end
                opts.on_cancel()
                return
            end
            opts.on_pick(value)
        end,
    })
end

---Scan for valid attack targets (enemies in melee or ranged range).
---@param uid string Attacker unit_id
---@return table[] Array of {unit_id, card_name, attack_type}
function Phases._get_valid_attack_targets(uid)
    -- S101b (Movement.QUERY_MEMO): inside an open query memo the same unit's
    -- list is computed once (see Movement.query_memo_open for why it is exact)
    local memo = Movement and Movement._query_memo and Movement._query_memo_live()
    if memo and type(uid) == "string" then
        local hit = memo.vat[uid]
        if hit then
            memo.hits = memo.hits + 1
            return Phases._copy_targets(hit)
        end
        local vat = memo.vat
        local list = Phases._get_valid_attack_targets_raw(uid)
        -- kept in THIS generation's table (see Movement.validate_charge)
        if type(list) == "table" then
            vat[uid] = Phases._copy_targets(list)
        end
        return list
    end
    return Phases._get_valid_attack_targets_raw(uid)
end

---S101b: a fresh copy of a target list (each entry copied), so no caller can
---reach the memo's own tables.
---@param list table[]
---@return table[]
function Phases._copy_targets(list)
    local out = {}
    for i, e in ipairs(list) do
        local c = {}
        for k, v in pairs(e) do
            c[k] = v
        end
        out[i] = c
    end
    return out
end

---The scan itself (uncached); Phases._get_valid_attack_targets is the door.
---@param uid string
---@return table[]
function Phases._get_valid_attack_targets_raw(uid)
    local unit = State.units[uid]
    if not unit then
        return {}
    end

    local targets = {}
    local seen = {}
    for tid, target in pairs(State.units) do
        if target.owner ~= unit.owner then
            -- Check melee
            local melee_ok = Combat and Combat.validate_melee_attack(uid, tid)
            if melee_ok and melee_ok.valid and not seen[tid] then
                table.insert(targets, { unit_id = tid, card_name = target.card_name, attack_type = "melee" })
                seen[tid] = true
            end
            -- Check ranged
            local ranged_ok = Combat and Combat.validate_ranged_attack(uid, tid)
            if ranged_ok and ranged_ok.valid and not seen[tid] then
                table.insert(targets, { unit_id = tid, card_name = target.card_name, attack_type = "ranged" })
                seen[tid] = true
            end
        end
    end
    return targets
end

---S57 / CA-39: the enemies `uid` could attack with ONE attack type -- the
---list a granted attack of a fixed type (Arcane Mirroring's mirrored attack)
---paints. Same entry shape as _get_valid_attack_targets, which prefers melee
---per enemy and so cannot answer "who can it shoot" for a unit in melee reach.
---@param uid string
---@param attack_type string "melee"|"ranged"
---@return table[] Array of {unit_id, card_name, attack_type}
function Phases._get_valid_attack_targets_of_type(uid, attack_type)
    local unit = State.units[uid]
    if not unit then
        return {}
    end
    local validate
    if attack_type == "melee" then
        validate = Combat and Combat.validate_melee_attack
    elseif attack_type == "ranged" then
        validate = Combat and Combat.validate_ranged_attack
    end
    if not validate then
        return {}
    end
    local targets = {}
    for tid, target in pairs(State.units) do
        if target.owner ~= unit.owner then
            local ok = validate(uid, tid)
            if ok and ok.valid then
                table.insert(targets, { unit_id = tid, card_name = target.card_name, attack_type = attack_type })
            end
        end
    end
    return targets
end

---S135 (play-test round 7 T-E1): EVERY legal (enemy, attack type) pair `uid`
---could attack -- the list an UNTYPED granted attack offers. Battle Cry's ally
---"performs an attack or a move", Valorous Command's "performs an attack": no
---attack type, and FAQ p11 "Can units make ranged attacks while engaged? A:
---Yes". _get_valid_attack_targets keeps ONE entry per enemy, melee first, so an
---engaged archer was offered only the melee swing at the enemy beside it and
---its ranged answer was refused by Phases._granted_attack_refusal (it matches
---the PAIR). Same order as that list, with the ranged pair right after the
---melee pair of the same enemy. A typed grant (Arcane Mirroring) keeps using
---_get_valid_attack_targets_of_type.
---@param uid string
---@return table[] Array of {unit_id, card_name, attack_type}
function Phases._get_granted_attack_targets(uid)
    local out = {}
    for _, t in ipairs(Phases._get_valid_attack_targets(uid)) do
        table.insert(out, t)
        if t.attack_type == "melee" and Combat and Combat.validate_ranged_attack then
            local r = Combat.validate_ranged_attack(uid, t.unit_id)
            if r and r.valid then
                table.insert(out, { unit_id = t.unit_id, card_name = t.card_name, attack_type = "ranged" })
            end
        end
    end
    return out
end

---S392 (check games item 5): a granted attack's pairs less the ranged ones of a Reload unit that has made its one
---ranged attack this activation (Actions.reload_spent; the granted doors refuse them). The granted prompts offer
---this list, so a seat (a bot included) is never offered a pair its door would refuse and re-raise. A copy; the
---list unchanged for any other unit.
---@param uid string
---@param targets table[]
---@return table[]
function Phases._drop_reload_spent(uid, targets)
    if type(targets) ~= "table" or not (Actions and Actions.reload_spent) then
        return targets
    end
    local ok, spent = pcall(Actions.reload_spent, uid)
    if not (ok and spent) then
        return targets
    end
    local out = {}
    for _, t in ipairs(targets) do
        if type(t) == "table" and t.attack_type ~= "ranged" then
            table.insert(out, t)
        end
    end
    return out
end

---S135: the Target buttons for a pair list -- ONE entry per enemy (two buttons
---on one standee would sit on top of each other), the first pair's attack type
---(melee where both are legal), marked `also_ranged` when a ranged pair for the
---same enemy is in the list. The "Ranged" half of that button (S139) answers the ranged
---pair (main.lua onUnitTargetClick). Copies: the caller's list is untouched.
---@param targets table[]
---@return table[]
function Phases._paint_targets(targets)
    local out, first = {}, {}
    for _, t in ipairs(type(targets) == "table" and targets or {}) do
        if type(t) == "table" and t.unit_id ~= nil then
            local entry = first[t.unit_id]
            if not entry then
                entry = { unit_id = t.unit_id, card_name = t.card_name, attack_type = t.attack_type }
                first[t.unit_id] = entry
                table.insert(out, entry)
            elseif t.attack_type == "ranged" and entry.attack_type ~= "ranged" then
                entry.also_ranged = true
            end
        end
    end
    return out
end

-- =========================================================
-- Cleave immediate free-attack drain (TODO 6, S13)
-- =========================================================
--
-- Cleave grants a free MELEE attack on a melee kill (game_rules §15:
-- "immediately — not deferred"). The on_attack_resolved handler sets
-- State.current_activation.free_melee_attack; we DRAIN it here, at the two
-- combat re-prompt points (_action_attack's callback and the charge's
-- do_charge_attack callback), BEFORE returning to the normal action menu — so
-- the grant can never be banked for a later, deferred attack. Structurally a
-- sibling of _drain_granted_actions, but the grant lives on the active unit
-- (no seat handoff) and chains via re-drain after each free attack.

---Melee-only valid targets for a Cleave free attack (Cleave grants a free
---MELEE attack — enemies reachable only at range are excluded). Reuses
---_get_valid_attack_targets and keeps the melee entries (validate_melee_attack
---already honors Reach).
---@param uid string
---@return table[] { {unit_id, card_name, attack_type="melee"}, ... }
function Phases._get_cleave_targets(uid)
    local targets = {}
    for _, t in ipairs(Phases._get_valid_attack_targets(uid)) do
        if t.attack_type == "melee" then
            table.insert(targets, t)
        end
    end
    return targets
end

---S300 (planeval10 item 1, g007p1 n=125: Rushdown's extra attack answered with
---`{ targets = { "E5" } }` -- the bot's generic list fallback the agent was
---shown as "targets E5" -- fell to the Decline branch: the grant was dropped
---and nothing was printed). A cleave_attack answer that is neither a painted
---pair (`target_id`) nor a decline but NAMES a unit (`targets`, `unit_id`)
---meant an attack in the wrong shape: the caller re-raises it (bounded).
---Anything else keeps the Decline branch.
---@param choice any
---@return boolean
local function _cleave_misshaped_attack(choice)
    if type(choice) ~= "table" or choice.target_id ~= nil then
        return false
    end
    return type(choice.targets) == "table" or type(choice.unit_id) == "string"
end

---Drive Cleave's immediate free melee attack after a melee kill. No grant →
---hand straight back. Grant but no reachable melee enemy → drop the grant (NOT
---banked) and hand back. Otherwise prompt cleave_attack: a Target click fires a
---0-AP melee attack (which may re-grant Cleave → re-drain = chain); Decline
---drops the grant. after_fn is the normal re-prompt, run once the grant is gone.
---S132: `opts.in_drain` -- called from Cleave's queued trigger INSIDE the
---killing attack's on_attack_resolved drain (effects/templates.lua): an
---attacker defeated by its free attack hands back through after_fn (the drain's
---done), not through the activation hand-off; the outer attack's tail owns that.
---@param uid string
---@param after_fn function|nil
---@param opts table|nil { in_drain = boolean }
function Phases._drain_cleave_attacks(uid, after_fn, opts)
    -- S50 W10: an unpainted answer re-drains (re-raises cleave_attack) through
    -- _bounded_reraise -- noted at the TOP, before the early returns. A
    -- re-drain after a resolved attack (the Cleave chain) is an unarmed raise
    -- and starts the count over, as it should.
    _note_prompt_raised("cleave_attack")
    after_fn = after_fn or function() end
    if not (Actions.has_free_melee_attack and Actions.has_free_melee_attack()) then
        after_fn()
        return
    end
    local unit = State.units[uid]
    if not unit then
        after_fn()
        return
    end
    -- S201: the grant's label. Cleave's grant carries none; Rushdown's extra
    -- attack is banked with `free_melee_source = "Rushdown"`, so its lines and
    -- its prompt (context.source) name Rushdown. Read before the grant is spent.
    local source = State.current_activation and State.current_activation.free_melee_source or nil
    local label = source or "Cleave"
    -- 2026-08-06 hardening sweep: _get_cleave_targets goes through
    -- _get_valid_attack_targets, which walks State.units via Combat's LoS /
    -- standee reads. Bare, a fault there aborted this function outright and
    -- after_fn (the normal re-prompt) never ran -- the activation froze
    -- holding a grant nobody could spend. An unknowable target list degrades
    -- to the existing no-target branch below: the grant is dropped (never
    -- banked, per game_rules §15 "immediately — not deferred") and control
    -- hands back, which is the same outcome the player would get if the last
    -- melee enemy had just died.
    local ok_targets, targets = pcall(Phases._get_cleave_targets, uid)
    if not ok_targets then
        targets = {}
    end
    if #targets == 0 then
        -- "immediately — not deferred": no enemy in melee range now → the free
        -- attack is lost rather than banked for a later action.
        Actions.use_free_melee_attack()
        if printToAll then
            if source then
                printToAll(label .. ": no enemy in melee reach — no extra attack.", { r = 1, g = 0.8, b = 0.4 })
            else
                -- S292 (F.md F13): the kill DID trigger Cleave; there is no one to hit.
                -- S312 (triage6 L13): names the bearer (after a Last Wail attack the line read as the Spirit's)
                printToAll(
                    tostring(unit.card_name or uid)
                        .. ": Cleave triggered by the kill, but no other enemy is within melee reach: no free attack.",
                    { r = 1, g = 0.8, b = 0.4 }
                )
            end
        end
        after_fn()
        return
    end
    -- Both painters do bare getObjectFromGUID + button mutation with no
    -- internal pcall (bridge.lua:5173, :4447), and they sit between
    -- this drain's entry and State.set_pending_decision -- the only thing that
    -- can ever reach after_fn. pcall-wrapped so the decision is ALWAYS raised.
    if Bridge and Bridge.clear_unit_buttons then
        pcall(Bridge.clear_unit_buttons)
    end
    if Bridge and Bridge.show_attack_target_buttons then
        pcall(Bridge.show_attack_target_buttons, targets, "attack")
    end
    State.set_pending_decision({
        type = "cleave_attack",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            card_name = unit.card_name,
            targets = targets,
            -- S201: "Rushdown" for Rushdown's extra attack; nil is Cleave.
            source = source,
        },
        -- G1: after_fn is reachable ONLY from inside this decision, so a
        -- render failure with no on_refused strands the activation's re-prompt
        -- forever with nothing printed. Mirror the Decline branch below --
        -- drop the grant and hand back -- plus the button clear the callback
        -- does unconditionally, so the red Target buttons this drain painted
        -- never outlive the decision behind them. The clear is itself pcall'd:
        -- it sits between this handler's entry and after_fn, and the whole
        -- point of on_refused is that after_fn is reached no matter what.
        on_refused = function()
            if Bridge and Bridge.clear_unit_buttons then
                pcall(Bridge.clear_unit_buttons)
            end
            Actions.use_free_melee_attack()
            after_fn()
        end,
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            if type(choice) == "table" and choice.target_id then
                -- S50 W10: the answer must be a pair THIS drain painted
                -- (unit, "melee"; nil reads as melee). The seat sends
                -- `{ target_id, attack_type = entry.attack_type or "melee" }`
                -- from the painted button (main.lua onUnitTargetClick), and
                -- every Cleave target is painted "melee", so a seat always
                -- passes. A refused attack used to be refunded with the free
                -- attack still set, and the re-drain asked again: unbounded.
                local why = Phases._granted_attack_refusal(targets, choice)
                if why then
                    if _bounded_reraise("cleave_attack", choice, label .. ": " .. why) then
                        Phases._drain_cleave_attacks(uid, after_fn, opts)
                        return
                    end
                    -- Give-up: the Decline branch below -- the grant is
                    -- dropped and control hands back exactly once.
                    if printToAll then
                        if source then
                            printToAll(
                                "[decision] "
                                    .. label
                                    .. ": still not a valid target after "
                                    .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                    .. " re-prompts — no extra attack.",
                                { r = 1, g = 0.3, b = 0.3 }
                            )
                        else
                            printToAll(
                                "[decision] cleave_attack: still not a valid target after "
                                    .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                                    .. " re-prompts — the free attack is lost.",
                                { r = 1, g = 0.3, b = 0.3 }
                            )
                        end
                    end
                    Actions.use_free_melee_attack()
                    after_fn()
                    return
                end
                Actions.perform_attack(uid, choice.target_id, "melee", function(result)
                    -- S54: the third perform_attack door, and the only one
                    -- whose callback ignored its result -- a refused or
                    -- cancelled free attack said nothing at all.
                    if type(result) == "table" and printToAll then
                        if not result.valid then
                            printToAll(
                                label .. " attack failed: " .. (result.reason or "unknown"),
                                { r = 1, g = 0.4, b = 0.4 }
                            )
                        elseif result.cancelled then
                            printToAll("Attack ended: " .. (result.reason or "unknown"), REFUSAL_AMBER)
                        end
                    end
                    if UI_Engine and UI_Engine.update then
                        UI_Engine.update()
                    end
                    if State.current_activation then
                        -- The free attack may itself have defeated a nearby
                        -- enemy, re-granting Cleave: re-drain to chain.
                        Phases._drain_cleave_attacks(uid, after_fn, opts)
                    elseif opts and opts.in_drain then
                        -- S132: inside the killing attack's drain -- hand back to
                        -- it; the outer attack's tail sees the ended activation.
                        after_fn()
                    else
                        -- Attacker defeated mid-flow (e.g. retaliation): hand off.
                        --
                        -- 🔴 S43 / CA-50 fix round 5, the fourth door again. This
                        -- free attack is a KILL SITE like any other, so the
                        -- defeat it makes can trigger a legacy free cast that
                        -- equips and promotes the draw prompt inline. THE SLOT
                        -- here: `perform_attack`'s on_complete only runs once
                        -- every reaction and the defeat drain have chained back,
                        -- and this branch's own prompt (`cleave_attack`) was
                        -- resolved to reach the callback -- so an entry promoted
                        -- inline by a chain-back-free effect is the only thing
                        -- that can be live.
                        local u = State.units[uid]
                        local owner = (u and u.owner) or State.active_player
                        Phases._action_after_activation(owner, { queue = true })
                    end
                end, { free = true, cleave = true })
            elseif
                _cleave_misshaped_attack(choice)
                and _bounded_reraise(
                    "cleave_attack",
                    choice,
                    label .. ": an attack answer names its target as target_id (with attack_type), not as a list"
                )
            then
                -- S300: an attack in the wrong shape is asked again, the grant kept.
                Phases._drain_cleave_attacks(uid, after_fn, opts)
            else
                -- Decline: drop the grant and return to the normal flow.
                -- (S300: a misshaped attack answer whose re-raises ran out lands here too, and says so.)
                if _cleave_misshaped_attack(choice) and printToAll then
                    printToAll(
                        "[decision] "
                            .. label
                            .. ": still no attack answer after "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                            .. " re-prompts — "
                            .. (source and "no extra attack." or "the free attack is lost."),
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
                Actions.use_free_melee_attack()
                after_fn()
            end
        end,
    })
end

---Drive Cleave's immediate free melee attack after a RETALIATION kill (TODO 8).
---Unlike _drain_cleave_attacks this runs for a NON-ACTIVE retaliator: there is
---no State.current_activation grant flag, so the chain is driven off the free
---attack's result.defeated instead. The prompt is owned by the retaliating
---(non-active) player's seat — no turn-color swap (Protection precedent,
---templates.lua:789). A Target click fires a 0-AP free attack
---(_resolve_free_attack; S145: the target's Counterattack / Riposte answers
---it, and a counter-swing that defeats the retaliator ends the chain through
---the `State.units[retaliator_id]` check below); a kill re-drains to chain. No
---reachable melee enemy → the free attack is lost. Decline → hand back
---(no grant flag to clear). after_fn runs once the chain is done.
---S292 fix round (ring E2): `opts.not_retaliation` -- the kill was not a
---retaliation's (a GRANTED attack's, F14 in templates.lua; a reactive charge's
---attack, Phases' charge pick), so the line says "Cleave", never
---"Cleave (retaliation)". Carried through the chain's re-drain.
---@param retaliator_id string
---@param after_fn function|nil
---@param opts table|nil { not_retaliation = true }
function Phases._drain_retaliation_cleave(retaliator_id, after_fn, opts)
    -- S300: its misshaped-answer re-raise is bounded through _bounded_reraise, noted at the top as
    -- _drain_cleave_attacks does.
    _note_prompt_raised("cleave_attack")
    after_fn = after_fn or function() end
    local plain = type(opts) == "table" and opts.not_retaliation == true
    local retaliator = State.units[retaliator_id]
    if not retaliator then
        after_fn()
        return
    end
    -- 2026-08-06 hardening sweep: same guard as _drain_cleave_attacks, and it
    -- matters more here. This drain runs on the NON-ACTIVE seat, downstream of
    -- Combat.resolve_retaliation / process_defeat -- advance-on-failure drain
    -- territory (G1) -- and its after_fn is combat.lua's _finish, which fires
    -- on_retaliation_resolved and the resolve_retaliation callback. Bare, a
    -- fault in the LoS/standee walk stalled the whole retaliation chain
    -- mid-enemy-activation. Degrade to the no-target branch instead: the free
    -- attack is lost and control hands straight back.
    local ok_targets, targets = pcall(Phases._get_cleave_targets, retaliator_id)
    if not ok_targets then
        targets = {}
    end
    if #targets == 0 then
        -- "immediately — not deferred": no enemy in melee range now → the free
        -- attack is lost rather than banked for a later action.
        if printToAll then
            -- S312 (triage6 L13): names the bearer
            local ru = State.units[retaliator_id]
            printToAll(
                tostring((ru and ru.card_name) or retaliator_id)
                    .. ": "
                    .. (plain and "Cleave" or "Cleave (retaliation)")
                    .. " triggered by the kill, but no other enemy is within melee reach: no free attack.",
                { r = 1, g = 0.8, b = 0.4 }
            )
        end
        after_fn()
        return
    end
    -- Bare getObjectFromGUID + button mutation inside both (bridge.lua:
    -- 4238-4260, 3512-3540), sitting between this drain's entry and the
    -- set_pending_decision that is the only route to after_fn.
    if Bridge and Bridge.clear_unit_buttons then
        pcall(Bridge.clear_unit_buttons)
    end
    if Bridge and Bridge.show_attack_target_buttons then
        pcall(Bridge.show_attack_target_buttons, targets, "attack")
    end
    State.set_pending_decision({
        type = "cleave_attack",
        player_key = retaliator.owner,
        context = {
            unit_id = retaliator_id,
            card_name = retaliator.card_name,
            targets = targets,
        },
        -- 2026-08-04 sweep Item 1: after_fn (combat.lua's _finish -- fires
        -- on_retaliation_resolved + the resolve_retaliation callback) is
        -- reachable ONLY from inside this callback. combat.lua's own pcall
        -- around the drain call only advances on a THROW, not a refusal, so
        -- without on_refused a render failure stalls the whole retaliation
        -- chain. This is exactly the Decline branch below: no grant flag to
        -- clear, just hand back.
        --
        -- 2026-08-06 hardening sweep: also clear the red Target buttons this
        -- drain paints, matching the callback's own unconditional clear below.
        -- Without it a refusal leaves live buttons on the non-active seat with
        -- no decision behind them. No seat/mode state is touched by this
        -- drain, so there is nothing else to restore. The clear is pcall'd:
        -- it sits between this handler's entry and after_fn.
        on_refused = function()
            if Bridge and Bridge.clear_unit_buttons then
                pcall(Bridge.clear_unit_buttons)
            end
            after_fn()
        end,
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            if type(choice) == "table" and choice.target_id then
                Actions._resolve_free_attack(
                    retaliator_id,
                    choice.target_id,
                    "melee",
                    -- S257 (owner, 2026-12-16): Cleave's free attack opens the
                    -- declared window like any attack (ruling 30 overruled).
                    { source = "cleave_retaliation" },
                    function(result)
                        if UI_Engine and UI_Engine.update then
                            UI_Engine.update()
                        end
                        -- A non-active unit has no current_activation grant
                        -- flag, so chain off the kill: a defeated melee enemy
                        -- re-grants Cleave → re-drain. Otherwise hand back.
                        if result and result.defeated and State.units[retaliator_id] then
                            Phases._drain_retaliation_cleave(retaliator_id, after_fn, opts)
                        else
                            after_fn()
                        end
                    end
                )
            elseif
                _cleave_misshaped_attack(choice)
                and _bounded_reraise(
                    "cleave_attack",
                    choice,
                    "Cleave: an attack answer names its target as target_id (with attack_type), not as a list"
                )
            then
                -- S300: an attack in the wrong shape is asked again.
                Phases._drain_retaliation_cleave(retaliator_id, after_fn, opts)
            else
                -- Decline: no grant flag to clear, just hand back.
                if _cleave_misshaped_attack(choice) and printToAll then
                    printToAll(
                        "[decision] Cleave: still no attack answer after "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                            .. " re-prompts — the free attack is lost.",
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
                after_fn()
            end
        end,
    })
end

-- =========================================================
-- Granted free-action drain (Phase 2H-51)
-- =========================================================
--
-- Free-action grants (Battle Cry, Valorous Command, Liastrum Stride,
-- Adrenaline/Unstoppable Rush) are recorded into
-- State.current_activation.granted_actions by their resolvers, which fire
-- synchronously and then return control up to the active unit's re-prompt
-- point (_action_skill / _action_spell's on_spell_done). At those two points
-- we DRAIN the granted actions: drive each one to the granting seat before
-- re-prompting the active unit.
--
-- Drain, not listener: an on_free_action_granted UI listener would set a
-- pending_decision while the resolver is about to overwrite it (the Everkeep
-- clobber class, guarded at _action_activate). The event stays as a pure
-- engine signal; the UI is driven here instead.
--
-- The granted ally's owner is always the active player (all in-scope grants
-- target allies), so there is no seat handoff — the same player drives it.
-- That claim is true again only because Disembody LEFT this system (S35
-- Stage A Item 1): its grant belongs to the DEFENDER and used to sit in this
-- same list, where a mid-activation drain would run the defender's move at
-- the wrong seat mid-action. Disembody now writes
-- State.end_of_activation_grants instead, drained by
-- _drain_end_of_activation_grants from _action_after_activation.
-- current_activation is NEVER reassigned: sub-flows operate on the ally by
-- uid, and the ap_action budget lives only in the grant entry's ap_budget.

---Drive any pending granted free actions before returning to the active
---unit. Scans granted_actions for the first entry that is neither consumed
---(set by execution) nor skipped (set by Decline/End), dispatches it to the
---matching prompt helper with a continue callback that re-drains, and calls
---after_fn once none remain. Callback-chained, never a synchronous loop,
---because die rolls suspend on player input.
---@param after_fn function|nil Called once all grants are drained
function Phases._drain_granted_actions(after_fn)
    after_fn = after_fn or function() end
    local act = State.current_activation
    local entry = nil
    if act and act.granted_actions then
        for _, ga in ipairs(act.granted_actions) do
            if not ga.consumed and not ga.skipped then
                entry = ga
                break
            end
        end
    end
    if not entry then
        -- Nothing left to drive. Clear any granted sub-mode so a later normal
        -- activation isn't stuck in a granted drag mode, then hand back.
        Phases._action_mode = nil
        -- A granted MOVE / ap-move re-pointed the movement-range overlay at the
        -- ally. Restore it to the active unit before returning control so the
        -- player sees the right circle. Idempotent in the no-grant case.
        --
        -- 2026-08-06 hardening sweep: this is the TERMINAL branch of the whole
        -- granted-action system -- every granted prompt's continue() funnels
        -- back through here, so a fault in this one call defeats the careful
        -- pcall/on_refused hardening in _prompt_granted_move,
        -- _prompt_granted_choice and _run_granted_ap_action all at once.
        -- show_movement_range reaches Bridge._render_overlays ->
        -- Global.setVectorLines (bridge.lua:2020, :2111) with no internal pcall
        -- anywhere on the path, and stale TTS userdata throws a CLR NRE there.
        -- Bare, that aborted the function one line before after_fn (which is
        -- Phases._prompt_action, bound at phases.lua:1735-1737 for the spell
        -- tail and 1855-1857 for the skill tail) -- the player's turn froze
        -- with nothing but one red "[decision callback failed]" line. Same
        -- rationale, same fix as Legacies.guarded_bridge_call's use at
        -- lua/effects/legacies.lua:188-202. after_fn now runs unconditionally.
        if act and act.unit_id and Bridge and Bridge.show_movement_range then
            pcall(Bridge.show_movement_range, act.unit_id)
        end
        -- S63 review (lens B): the ACTIVE unit can die INSIDE a grant -- a
        -- granted Swap Spellbound that lands it on lethal Hazardous terrain
        -- (the swaps emit since S63), or any grant whose free hit kills it.
        -- Every caller checked _handoff_if_activation_ended BEFORE the drain,
        -- and after_fn is the bare _prompt_action, which returns early with
        -- no activation -- the turn froze with no prompt. Hand the seat off
        -- here instead. The re-entry after a grant that killed the active
        -- unit already reads `act` as nil (the sub-flow's continue() calls
        -- back in after process_defeat), so the test is the live state, and
        -- the seat is the active player's -- process_defeat does not advance
        -- it. The pre-drain checks in the callers make this unreachable
        -- when the activation ended BEFORE the drain, so it cannot double up.
        if not State.current_activation then
            if Phases._handoff_if_activation_ended(State.active_player, { queue = true }) then
                return
            end
        end
        after_fn()
        return
    end
    local function continue()
        Phases._drain_granted_actions(after_fn)
    end
    if entry.action == "attack" then
        Phases._prompt_granted_attack(entry, continue)
    elseif entry.action == "move" then
        -- S191: a plain granted move here can be taken back from the menu.
        Phases._prompt_granted_move(entry, continue, nil, { undoable = true })
    elseif entry.action == "attack_or_move" then
        Phases._prompt_granted_choice(entry, continue)
    elseif entry.action == "ap_action" then
        Phases._run_granted_ap_action(entry, continue)
    else
        -- Unknown grant type: mark skipped so the loop terminates rather than
        -- spinning on an entry no helper can consume.
        entry.skipped = true
        continue()
    end
end

-- =========================================================
-- End-of-activation granted-move drain (S35 Stage A Item 1 — Disembody)
-- =========================================================
--
-- Disembody's granted free move belongs to the DEFENDER and is due "at the
-- end of this activation", so it cannot live in the mid-activation system
-- above: entries are recorded into State.end_of_activation_grants — a list
-- OUTSIDE State.current_activation — by graze_and_move
-- (effects/spells_swift.lua), precisely so they survive every production
-- site that nils the activation WITHOUT running Actions.end_activation
-- (combat.lua's active-unit-defeated teardown, spells.lua's return-to-hand,
-- legacies' unravel paths). Drained from Phases._action_after_activation —
-- the single funnel every resolution tail that outlives its activation
-- reaches — after the teardown, before the seat advance / Phases.advance()
-- (R1.2, session owner: a round-final activation still resolves the move
-- before the phase advances).
--
-- R1.1 (session owner ruling): the granted move validates against the
-- unit's POST-CLEANUP (unbuffed) SPD. "This activation" is over;
-- rules-correct — do not re-buff here. The guarantee holds on EVERY route
-- (S69 ADJ-7). On the Actions.end_activation route on_activation_end fires
-- (its single fire site) and the Spells cleanup expires the
-- activation-scoped spell effects (Forced March's +SPD etc.) before
-- _prompt_granted_move / execute_granted_move run Movement.validate_move.
-- The teardown routes named above (combat.lua's active-unit-defeated
-- teardown, return-to-hand, unravel) reach this drain WITHOUT firing
-- on_activation_end, but all of them end the activation through
-- State.end_activation_if_active, which drops the same records
-- (Spells.abandon_activation_effects) — so the validate sees the unbuffed
-- SPD there too. Until S69 it did not: the records stayed live into the
-- next activation (the 2026-09-06 ASYNC-2/CS-3 register class, closed for
-- spell records; what is still route-dependent is listed in
-- docs/architecture/deferred_interactions.md).
--
-- Overwatch on the granted move (documented, not fought): the move is
-- non-forced, so a holder can react. execute_granted_move's tail yields via
-- _yield_after_move; _resume_after_move then sees the activation ended,
-- DROPS the stashed continuation and re-enters _action_after_activation.
-- The entry was consumed on execute entry, so the re-entered drain
-- terminates and advances the seat — one extra handoff frame, no double
-- prompt; the same behavior every post-activation move already has.

---Drive any pending end-of-activation grants, then call after_fn (the seat
---advance). Same callback-chained shape as _drain_granted_actions above;
---reuses _prompt_granted_move verbatim (dead unit → skip, decline → skip,
---on_refused → skip, invalid drop → snap-back re-prompt without consuming).
---F3 hardening, mirroring the 2026-08-06 sweep on the mid-activation drain:
---this terminal sits on the ONLY route to the seat advance, so any Bridge
---touch is pcall'd and after_fn runs unconditionally on every path; unknown
---action kinds mark skipped so the loop terminates.
---@param after_fn function|nil Called once all grants are drained
function Phases._drain_end_of_activation_grants(after_fn)
    after_fn = after_fn or function() end
    local entry = nil
    if State.end_of_activation_grants then
        for _, ga in ipairs(State.end_of_activation_grants) do
            if not ga.consumed and not ga.skipped then
                entry = ga
                break
            end
        end
    end
    if not entry then
        -- Terminal: clear the list (every entry is consumed or skipped — a
        -- grant never carries across activations) and the granted sub-mode
        -- _prompt_granted_move entered, sweep the ally's movement overlay
        -- (there is no active unit to restore it to), and hand back.
        State.end_of_activation_grants = {}
        Phases._action_mode = nil
        if Bridge and Bridge.hide_movement_range then
            pcall(Bridge.hide_movement_range)
        end
        after_fn()
        return
    end
    local function continue()
        Phases._drain_end_of_activation_grants(after_fn)
    end
    if entry.action == "move" then
        Phases._prompt_granted_move(entry, continue)
    else
        -- Unknown grant kind: mark skipped so the loop terminates rather
        -- than spinning on an entry no helper can consume (same fence as
        -- _drain_granted_actions). Only "move" exists in this system today.
        entry.skipped = true
        continue()
    end
end

-- =========================================================
-- S50 W6-W9: shared answer checks for the granted prompts
-- =========================================================
--
-- Four prompts accept a granted ally's attack click or standee drop:
-- action_granted_ap_choose (Phases._run_granted_ap_action),
-- action_granted_attack_target, action_granted_move and action_granted_choose.
-- The two helpers below are the ONE check each answer shape gets on all of
-- them, so the four cannot drift apart again (S50 Stage 1b: only the first had
-- V11 / V14 / V16, and the other three threw, looped or forwarded unchecked).

---S50 W6 / W9 (3): why an attack answer must be refused, checked against the
---prompt's OWN painted targets. The answer must name a painted unit WITH the
---attack_type it was painted with (nil = "melee"), and attack_type must be
---"melee" or "ranged" (V16). A seat always passes: main.lua's
---onUnitTargetClick resolves only a painted button and sends that button's own
---attack_type, and the buttons are painted from these same targets
---(Bridge.show_attack_target_buttons copies each entry's attack_type). Matching
---the PAIR, not the unit alone, is deliberate: a painted unit answered with the
---other attack_type ("ranged" for a unit with rng 0) passed a unit-only check
---and was refused by the door every time -- a loop no count could see.
---MUST NOT THROW: called from decision callbacks.
---@param targets table[]|nil The prompt's painted { unit_id, attack_type } list
---@param choice table The answer ({ target_id, attack_type })
---@return string|nil why A reason fragment, or nil when the answer may proceed
function Phases._granted_attack_refusal(targets, choice)
    local at = choice.attack_type
    if at ~= nil and at ~= "melee" and at ~= "ranged" then
        return "unknown attack type"
    end
    local want = at or "melee"
    for _, t in ipairs(type(targets) == "table" and targets or {}) do
        if type(t) == "table" and t.unit_id == choice.target_id and t.attack_type == want then
            return nil
        end
    end
    return "not a valid target"
end

---S50 W5 / W7 / W8: the destination half of the granted prompts. Shape, then
---clamp + validate, then the resubmission rule; returns the clamped
---destination when the move may go to the door, else nil after it has already
---re-raised (through `reraise`) or given up (through `give_up`).
---
---  * Not a position (Movement.finite_xyz: a table of three FINITE numbers,
---    keyed when `.x` is set, else an array) -> ONE amber line, counted on
---    `decision_type`'s streak through _bounded_reraise. A TTS drop is always
---    finite, so only a composed answer lands here.
---  * Well-formed but invalid (out of reach, blocked) -> the plain red
---    "Invalid granted move" line and a re-raise that neither COUNTS nor CLEARS
---    the streak: a human's misdropped drag reaches this branch and must never
---    forfeit a paid grant, but a sender alternating it with a counted refusal
---    must stay bounded (S50 V14 (1)).
---  * The SAME refused destination again (exact ==, all three coordinates) ->
---    an amber "resubmitted" line, still uncounted on the shared streak; the
---    tracker's own run counts it, and past MAX_UNRECOGNISED_REPROMPTS
---    consecutive resubmissions the prompt gives up. Counting these on the
---    shared streak (Stage 1b's V14 (2)) let a human's pairs of identical drops
---    -- D,D,E,E,F,F,G,G -- forfeit the grant on the 8th (W7). Any other answer
---    resets the run (the caller does `track.run = 0`).
---
---The arm (`_reraise_pending = decision_type`) is the literal statement before
---every `reraise()`, and every prompt that passes `reraise` notes itself
---first, so the scalar invariant on _reraise_pending holds.
---MUST NOT THROW: called from decision callbacks.
---@param uid string The granted ally
---@param choice table The answer ({ destination })
---@param decision_type string The prompt being answered
---@param track table The prompt's resubmission tracker { last?, run? }
---@param max_inches number|nil A grant's hard cap (Relentless Surge), else nil
---@param reraise function Re-raise the SAME prompt
---@param give_up function(subject) Print the give-up line and close / decline
---@return table|nil dest The clamped destination to execute, or nil
function Phases._granted_destination(uid, choice, decision_type, track, max_inches, reraise, give_up)
    local px, py, pz
    if Movement and Movement.finite_xyz then
        px, py, pz = Movement.finite_xyz(choice.destination)
    end
    if px == nil then
        track.run = 0
        if _bounded_reraise(decision_type, choice, "destination: not a position {x, y, z}") then
            reraise()
            return nil
        end
        give_up("destination")
        return nil
    end
    local dest = Phases._apply_move_clamps(uid, choice.destination, max_inches)
    -- nil = base overlap too large to nudge: an invalid drop like any other.
    -- S80 (CA-15, CP-h): a capped grant ("moves up to N inches") bounds the PATH,
    -- not only the chord _apply_move_clamps pulled in -- once a blocked chord
    -- can be answered by a curve, an SPD-bounded check would accept a 5"
    -- detour on a 3" grant. The tighter of the cap and the unit's own SPD
    -- (max_inches REPLACES the SPD bound in validate_move, and a cap larger
    -- than SPD never widened the reach -- the overlay draws the min too).
    -- One helper with both executors (CP-j), so a bot calling an executor
    -- directly is held to the same bound.
    local move_opts = nil
    if Movement.grant_move_opts then
        move_opts = Movement.grant_move_opts(uid, max_inches)
    end
    local validation = dest and Movement.validate_move(uid, dest, move_opts)
        or { valid = false, reason = "would stack on another unit" }
    if validation.valid then
        track.run = 0
        return dest
    end
    -- Snap the standee back; the grant is intact (no door was called).
    local u = State.units[uid]
    if u and u.position and u.guid and getObjectFromGUID then
        Phases._snap_standee_to(getObjectFromGUID(u.guid), u.position)
    end
    local last = track.last
    if last and last[1] == px and last[2] == py and last[3] == pz then
        track.run = (track.run or 0) + 1
        if track.run > MAX_UNRECOGNISED_REPROMPTS then
            give_up("destination")
            return nil
        end
        if printToAll then
            printToAll(
                "[decision] "
                    .. decision_type
                    .. ": destination: resubmitted a refused destination ("
                    .. _render_choice(choice)
                    .. ") — re-prompting.",
                REFUSAL_AMBER
            )
        end
        _reraise_pending = decision_type
        reraise()
        return nil
    end
    track.last = { px, py, pz }
    track.run = 0
    if printToAll then
        printToAll("Invalid granted move: " .. (validation.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
    end
    _reraise_pending = decision_type
    reraise()
    return nil
end

---S50 W6 / W9: the one amber line for a granted sub-action the Actions door
---refused AFTER the prompt accepted it (a painted answer the door would not
---execute). The caller then re-arms WITHOUT counting and re-raises: counting
---it would forfeit a seat's painted click (adjudication, W6).
---@param decision_type string
---@param what string "attack" / "move"
---@param result table The door's { valid = false, reason }
local function _print_door_refusal(decision_type, what, result)
    if printToAll then
        printToAll(
            "[decision] "
                .. decision_type
                .. ": granted "
                .. what
                .. " refused: "
                .. _safe_scalar(result.reason)
                .. " — re-prompting.",
            REFUSAL_AMBER
        )
    end
end

---The red give-up line of a standalone granted prompt (attack / move /
---attack-or-move), printed right before it declines the grant.
---@param decision_type string
---@param subject string Scalar-safe: "attack" or "destination"
local function _print_granted_decline(decision_type, subject)
    if printToAll then
        printToAll(
            "[decision] "
                .. decision_type
                .. ": still refused after "
                .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                .. " re-prompts ("
                .. subject
                .. ") — declining the granted action.",
            { r = 1, g = 0.3, b = 0.3 }
        )
    end
end

---Prompt the granting player to drive a granted ally's free attack. Reuses
---the active-unit attack picker (_get_valid_attack_targets + red Target
---buttons) for the ally. Auto-skips (with a chat note) when the ally has no
---valid target. Decline marks the entry skipped; a target choice runs
---Actions.execute_granted_attack (which consumes the grant) then re-drains.
---S50 W9 (3): the answer is checked against the painted targets first
---(Phases._granted_attack_refusal) -- bounded amber re-raise, declined at the
---bound; a door refusal of a painted click re-raises without counting.
---@param entry table granted_actions entry { unit_id, action="attack" }
---@param continue function Re-drain callback
function Phases._prompt_granted_attack(entry, continue)
    -- S50 W9 (3): a refused answer re-raises THIS prompt through
    -- _bounded_reraise, so the raise joins the consecutive-streak protocol --
    -- at the TOP, before the early returns (contract on _note_prompt_raised).
    _note_prompt_raised("action_granted_attack_target")
    local uid = entry.unit_id
    local unit = State.units[uid]
    if not unit then
        entry.skipped = true
        continue()
        return
    end
    -- S292 fix round (ring E1): Dreadheart's Presence -- the banned active unit
    -- cannot perform this granted attack (Actions.execute_granted_attack refuses
    -- it too). Skipped like a grant with no target, with the reason said.
    if _attack_banned(uid) then
        if printToAll then
            printToAll(
                "Granted attack: "
                    .. tostring(unit.card_name or uid)
                    .. " cannot attack this activation (Dreadheart's Presence) — skipped.",
                { r = 1, g = 0.8, b = 0.4 }
            )
        end
        entry.skipped = true
        continue()
        return
    end
    -- Guarded-terminal rule: _get_valid_attack_targets walks State.units +
    -- Engagement + Combat.validate_ranged_attack (LoS/standee reads), and
    -- show_attack_target_buttons does a bare getObjectFromGUID + createButton
    -- (bridge.lua:4447). A throw in either would abort BEFORE
    -- set_pending_decision, so no decision object would exist, neither callback
    -- nor on_refused could fire, and `continue` -- the sole route back to
    -- _drain_granted_actions' after_fn -- would never run, freezing the turn.
    -- Degrading to zero targets falls into the skip branch below, which is the
    -- correct outcome: a grant we cannot render a target for is not banked.
    -- Same hardening as _prompt_granted_choice / _run_granted_ap_action.
    -- S57 / CA-39: a grant that names an `attack_type` (Arcane Mirroring --
    -- "that same action") paints ONLY targets legal for that type.
    -- _get_valid_attack_targets prefers melee per enemy, so a ranged mirror
    -- needs its own walk; a nil attack_type keeps the pre-existing list for
    -- every other granted attack.
    -- S135 (round 7 T-E1): an untyped grant offers EVERY legal pair
    -- (Phases._get_granted_attack_targets), ranged at an adjacent enemy too.
    local ok_targets, targets
    if entry.attack_type == "melee" or entry.attack_type == "ranged" then
        ok_targets, targets = pcall(Phases._get_valid_attack_targets_of_type, uid, entry.attack_type)
    else
        ok_targets, targets = pcall(Phases._get_granted_attack_targets, uid)
    end
    if not ok_targets or type(targets) ~= "table" then
        targets = {}
    end
    targets = Phases._drop_reload_spent(uid, targets) -- S392
    if #targets == 0 then
        if printToAll then
            printToAll(
                "Granted attack: " .. (unit.card_name or uid) .. " has no valid target — skipped.",
                { r = 1, g = 0.8, b = 0.4 }
            )
        end
        entry.skipped = true
        continue()
        return
    end
    if Bridge and Bridge.show_attack_target_buttons then
        pcall(Bridge.show_attack_target_buttons, Phases._paint_targets(targets), "attack")
    end
    -- S57: a grant may carry its own HUD title and die-prompt reason (Arcane
    -- Mirroring: "ARCANE MIRRORING" rather than the generic GRANTED ATTACK).
    local roll_opts = entry.roll_reason and { roll = { reason = entry.roll_reason } } or nil
    State.set_pending_decision({
        type = "action_granted_attack_target",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            card_name = unit.card_name,
            targets = targets,
            title = entry.label,
        },
        -- G1: `continue` is reachable only from this decision resolving, so a
        -- render failure with no on_refused strands the drain exactly as a
        -- pre-decision fault would. Mirrors the "decline" branch below, plus
        -- the button clear (this prompt paints red Target buttons; skipping the
        -- clear leaves them live on the board with no decision behind them).
        -- Order is load-bearing: entry.skipped must be set before continue(),
        -- or the re-drain re-picks this entry forever. The clear is pcall'd
        -- because it too sits between this handler's entry and continue().
        on_refused = function()
            if Bridge and Bridge.clear_unit_buttons then
                pcall(Bridge.clear_unit_buttons)
            end
            entry.skipped = true
            continue()
        end,
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            if type(choice) == "table" and choice.target_id then
                -- S50 W9 (3): checked against THIS prompt's painted targets
                -- before anything is committed. A seat always passes (see
                -- Phases._granted_attack_refusal).
                local why = Phases._granted_attack_refusal(targets, choice)
                if why then
                    if _bounded_reraise("action_granted_attack_target", choice, "attack: " .. why) then
                        Phases._prompt_granted_attack(entry, continue)
                        return
                    end
                    _print_granted_decline("action_granted_attack_target", "attack")
                    entry.skipped = true
                    continue()
                    return
                end
                Actions.execute_granted_attack(uid, choice.target_id, choice.attack_type or "melee", function(result)
                    -- S50 W9 (2) moved the door's validation in front of the
                    -- consume, so a refusal now leaves the grant OPEN. Plain
                    -- continue() would re-drain onto this same entry through
                    -- an UNARMED raise -- clearing the streak, silently, every
                    -- time. Re-raise this prompt, re-armed without counting
                    -- (a painted click must never count). Only while the grant
                    -- really is still open.
                    if type(result) == "table" and result.valid == false and not entry.consumed then
                        _print_door_refusal("action_granted_attack_target", "attack", result)
                        _reraise_pending = "action_granted_attack_target"
                        Phases._prompt_granted_attack(entry, continue)
                        return
                    end
                    continue()
                end, roll_opts)
            else
                -- "decline" or any unrecognized choice: don't strand the drain.
                entry.skipped = true
                continue()
            end
        end,
    })
end

---S191 (owner, 2026-12-03: "only the move part can be retracted, card usage
---stays"): push the undo point of a granted MOVE, the second and last
---`State.push_undo` caller (R-S50-1 widened by that ruling). Taken when a human
---seat's answer is about to be executed: the granting card is already paid and
---discarded, the ability already used, so a take-back restores only the
---mover's position and the grant's `consumed` flag (State.undo_is_clean's
---footprint), and the Undo answer re-raises the grant (Actions.undo_last_action's
---`regrant`). Everything else that follows -- a free hit, an Overwatch, a
---Hazardous tick, another grant, a spell -- leaves the footprint and makes the
---move final, exactly as for the basic move. Pushes nothing for a bot or agent
---seat (they never undo), with no live activation, or for a grant not on the
---activation's own list.
---@param uid string the mover
---@param entry table the granted_actions entry being executed
---@return table|nil snapshot the pushed snapshot, or nil when none was pushed
function Phases._push_granted_move_undo(uid, entry)
    local unit = State.units[uid]
    local act = State.current_activation
    if not (unit and act and type(act.granted_actions) == "table") then
        return nil
    end
    -- The Undo button sits on the active seat's menu: only that seat's own unit.
    if unit.owner ~= State.active_player or (State.is_bot and State.is_bot(unit.owner)) then
        return nil
    end
    for i, ga in ipairs(act.granted_actions) do
        if ga == entry then
            State.push_undo(uid, i)
            return State.undo_snapshot
        end
    end
    return nil
end

---Prompt the granting player to drive a granted ally's free move. Novel
---non-active-unit drag: enters _action_mode "granted_move" and shows the
---ally's movement range; the destination arrives via a standee drop routed
---through main._handle_action_unit_drop. Validates before executing (so an
---out-of-range drop snaps back and re-prompts WITHOUT consuming the grant —
---execute_granted_move consumes on entry). Decline marks the entry skipped.
---Retaliation is handled inside execute_granted_move unless the grant carries
---no_retaliation (e.g. Liastrum Stride). entry.max_inches (Phase C Task 5 /
---C4 Relentless Surge), when set, is forwarded to _apply_move_clamps as a
---hard cap instead of the unit's own SPD; nil (every other caller) preserves
---the pre-existing SPD-clamp behavior exactly.
---S50 W8: the destination is checked by Phases._granted_destination (shape,
---then the uncounted misdrop / bounded resubmission rules); give-up declines.
---@param entry table granted_actions entry { unit_id, action="move", no_retaliation?, max_inches? }
---@param continue function Re-drain callback
---S191 (owner, 2026-12-03): `opts.undoable` -- passed by the mid-activation
---drain, Relentless Surge and Command Beast -- makes a human seat's move here
---undoable by the menu's Undo, like the basic move (see
---Phases._push_granted_move_undo). A move execute_granted_move refuses puts
---the previous undo point back: nothing moved, so nothing is offered.
---@param track table|nil Internal: the resubmission tracker carried across
---  this prompt's own re-raises. Callers omit it.
---@param opts table|nil { undoable = true }
function Phases._prompt_granted_move(entry, continue, track, opts)
    -- S50 W8: re-raised through _bounded_reraise / the uncounted re-arm, so
    -- note the raise at the TOP, before the early return.
    _note_prompt_raised("action_granted_move")
    track = track or {}
    local uid = entry.unit_id
    local unit = State.units[uid]
    if not unit then
        entry.skipped = true
        continue()
        return
    end
    Phases._action_mode = "granted_move"
    if Bridge and Bridge.show_movement_range then
        -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 3):
        -- forward entry.max_inches so the overlay circle reflects the
        -- grant's own cap instead of always drawing the unit's full SPD --
        -- see Bridge.show_movement_range's doc block. nil for every
        -- pre-existing caller (Battle Cry, Adrenaline Rush, ...) preserves
        -- the exact previous behavior.
        --
        -- Whole-branch review finding 3 (2026-08-05): this call touches
        -- live TTS userdata (getObjectFromGUID / Global.setVectorLines, via
        -- _render_overlays -> Bridge.get_base_radius) and ran bare, BEFORE
        -- State.set_pending_decision below. Relentless Surge's `finish` is
        -- reachable ONLY from `continue`, which is reachable only from THIS
        -- decision resolving (or its on_refused) -- a fault here used to
        -- skip set_pending_decision entirely, stranding that chain-back
        -- with nothing printed (G1). pcall-wrapped, matching
        -- _run_granted_ap_action's own hardening, so set_pending_decision
        -- is ALWAYS reached regardless.
        pcall(Bridge.show_movement_range, uid, entry.max_inches)
    end
    State.set_pending_decision({
        type = "action_granted_move",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            card_name = unit.card_name,
            -- S57: a grant may name itself (Arcane Mirroring's mirrored move).
            title = entry.label,
            no_retaliation = entry.no_retaliation or false,
            -- Fix round 1, finding 3: surfaced so the HUD prompt text
            -- (UI_Decision._show_action_granted_move) can mention the cap
            -- too, not just the overlay circle.
            max_inches = entry.max_inches,
        },
        -- Finding 5 (2026-08-05 whole-branch review): this prompt is now a
        -- SHARED path Relentless Surge's `finish` depends on reaching (via
        -- `continue`) as part of its own G1 chain-back obligation, on top of
        -- its pre-existing callers (Battle Cry, Adrenaline Rush, ...). A
        -- render failure with no on_refused would strand ALL of them --
        -- Relentless Surge's `finish` (and thus Phases._prompt_action /
        -- _handoff_if_activation_ended) is reachable ONLY from `continue`
        -- below. Mirror the exact "decline"/unrecognized-choice branch these
        -- callers already expect: clear the granted-move mode, mark the
        -- entry skipped (grant not consumed), and drain-advance via
        -- `continue()` -- the same drain-advancing behaviour a real Decline
        -- click produces.
        on_refused = function()
            Phases._action_mode = nil
            entry.skipped = true
            continue()
        end,
        callback = function(choice)
            if type(choice) == "table" and choice.destination then
                -- entry.max_inches (Phase C Task 5 / C4 Relentless Surge) is a
                -- pure pass-through: nil for every other granted-move caller
                -- (Battle Cry, Adrenaline Rush, ...), which preserves the
                -- exact pre-existing SPD-clamp behavior for them.
                -- S50 W8: shape-checked first (a non-position used to THROW in
                -- _apply_move_clamps inside this callback, G1), and an invalid
                -- drop re-raises through the shared misdrop rules -- the
                -- grant is intact (execute_granted_move was never called).
                local dest = Phases._granted_destination(
                    uid,
                    choice,
                    "action_granted_move",
                    track,
                    entry.max_inches,
                    function()
                        Phases._prompt_granted_move(entry, continue, track, opts)
                    end,
                    function(subject)
                        _print_granted_decline("action_granted_move", subject)
                        Phases._action_mode = nil
                        entry.skipped = true
                        continue()
                    end
                )
                if not dest then
                    return
                end
                -- S191: the take-back point, after the grant was paid for and
                -- before the move consumes it. The previous point is kept so a
                -- refused move can put it back (as _action_move's put-backs).
                local prev_undo_snapshot, prev_undo_mover, prev_undo_available, prev_undo_grant =
                    State.undo_snapshot, State.undo_mover, State.undo_available, State.undo_grant
                local pushed = (opts and opts.undoable) and Phases._push_granted_move_undo(uid, entry) or nil
                local finished = false
                Actions.execute_granted_move(uid, dest, function(result)
                    finished = true
                    -- S191 review: execute_granted_move refused (no grant, or
                    -- its own second validation): nothing moved, so there is
                    -- nothing to take back. Only the grant's `consumed` flag
                    -- differs from the snapshot, and an Undo would rewind no
                    -- move: put the previous point back before the menu.
                    if
                        pushed ~= nil
                        and type(result) == "table"
                        and result.valid == false
                        and State.undo_snapshot == pushed
                    then
                        State.undo_snapshot, State.undo_mover, State.undo_available, State.undo_grant =
                            prev_undo_snapshot, prev_undo_mover, prev_undo_available, prev_undo_grant
                    end
                    Phases._action_mode = nil
                    continue()
                end)
                -- R-S50-1, as the basic move's Overwatch yield: a move that did
                -- not finish at once stopped for someone's answer (a free hit,
                -- an Overwatch, a Persist), so it is final.
                if not finished and pushed ~= nil and State.undo_snapshot == pushed then
                    State.clear_undo()
                end
            else
                -- "decline" or any unrecognized choice.
                Phases._action_mode = nil
                entry.skipped = true
                continue()
            end
        end,
    })
end

---Prompt the granting player to drive a granted ally's attack-OR-move choice
---(Battle Cry). Shows BOTH affordances at once — like the AP sub-activation,
---but for a single action: red Target buttons (if the ally has any valid
---attack target) AND the ally's movement-range circle under _action_mode
---"granted_move" (reusing the non-active-unit drag plumbing). The player
---clicks an enemy (→ attack) or drags the ally (→ move). The chosen sub-type
---is written onto entry.action so the matching execute_granted_* API — which
---consumes by action type — finds the grant; a move routes through
---execute_granted_move so retaliation still fires. Decline marks the entry
---skipped. An out-of-range drop snaps back and re-prompts WITHOUT consuming.
---S50 W8 / W9 (3): the attack half is checked against the painted targets
---(Phases._granted_attack_refusal) and the move half by
---Phases._granted_destination; both share this prompt's one streak, and the
---give-up declines like the Decline button.
---@param entry table granted_actions entry { unit_id, action="attack_or_move", no_retaliation? }
---@param continue function Re-drain callback
---@param track table|nil Internal: the resubmission tracker carried across
---  this prompt's own re-raises. Callers omit it.
function Phases._prompt_granted_choice(entry, continue, track)
    -- S50 W8 / W9 (3): re-raised through _bounded_reraise / the uncounted
    -- re-arm, so note the raise at the TOP, before the early return.
    _note_prompt_raised("action_granted_choose")
    track = track or {}
    local uid = entry.unit_id
    local unit = State.units[uid]
    if not unit then
        entry.skipped = true
        continue()
        return
    end
    -- granted_move mode lets the drop plumbing accept a drag of this (non-active)
    -- ally; the attack half resolves via Target-button clicks.
    Phases._action_mode = "granted_move"
    -- 2026-08-06 hardening sweep: everything from here to
    -- State.set_pending_decision touches live TTS userdata --
    -- _get_valid_attack_targets walks State.units through Combat's LoS /
    -- standee reads, and both Bridge painters end in bare getObjectFromGUID +
    -- createButton / Global.setVectorLines with no internal pcall
    -- (bridge.lua:4447, :2020-2111). Run bare, a fault here skipped
    -- set_pending_decision entirely: no decision object would exist, so
    -- neither `callback` nor any on_refused could fire, `continue` -- the
    -- SOLE route back to _drain_granted_actions' after_fn (G1) -- never ran,
    -- the entry stayed neither .consumed nor .skipped, and _action_mode
    -- stayed stuck at "granted_move" so later standee drags kept misrouting.
    -- Each call is now pcall-wrapped with a safe fallback so
    -- set_pending_decision is ALWAYS reached; a real fault degrades this
    -- prompt (fewer targets / unpainted board) instead of freezing the turn.
    -- Same shape as _run_granted_ap_action's step().
    -- S135 (round 7 T-E1): every legal pair, ranged at an adjacent enemy too.
    local ok_targets, targets = pcall(Phases._get_granted_attack_targets, uid)
    if not ok_targets or type(targets) ~= "table" then
        targets = {}
    end
    targets = Phases._drop_reload_spent(uid, targets) -- S392
    -- S292 fix round (ring E1): Dreadheart's Presence -- the banned active unit
    -- is offered the move half only (the attack door refuses it). Said once
    -- per grant, not on every re-raise.
    if _attack_banned(uid) then
        targets = {}
        if not track.ban_said and printToAll then
            track.ban_said = true
            printToAll(
                "Granted action: "
                    .. tostring(unit.card_name or uid)
                    .. " cannot attack this activation (Dreadheart's Presence) — it may only move.",
                { r = 1, g = 0.8, b = 0.4 }
            )
        end
    end
    if Bridge and Bridge.show_attack_target_buttons and #targets > 0 then
        pcall(Bridge.show_attack_target_buttons, Phases._paint_targets(targets), "attack")
    end
    if Bridge and Bridge.show_movement_range then
        pcall(Bridge.show_movement_range, uid)
    end
    State.set_pending_decision({
        type = "action_granted_choose",
        player_key = unit.owner,
        context = {
            unit_id = uid,
            card_name = unit.card_name,
            targets = targets,
            no_retaliation = entry.no_retaliation or false,
        },
        -- G1: `continue` is reachable only from this decision resolving, so a
        -- render failure of UI_Decision._show_action_granted_choose with no
        -- on_refused strands the drain exactly as a pre-decision fault would.
        -- Mirror the "decline"/unrecognized-choice branch below EXACTLY, plus
        -- the unconditional button clear the callback does -- unlike
        -- _prompt_granted_move, this prompt paints red Target buttons, and
        -- skipping the clear would leave them live on the board with no
        -- decision behind them. Order is load-bearing: entry.skipped must be
        -- set before continue(), or the re-drain re-picks this entry forever.
        -- The clear is pcall'd because it sits between this handler's entry
        -- and continue(), which must be reached no matter what.
        on_refused = function()
            if Bridge and Bridge.clear_unit_buttons then
                pcall(Bridge.clear_unit_buttons)
            end
            Phases._action_mode = nil
            entry.skipped = true
            continue()
        end,
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            local function decline(subject)
                _print_granted_decline("action_granted_choose", subject)
                Phases._action_mode = nil
                entry.skipped = true
                continue()
            end
            if type(choice) == "table" and choice.target_id then
                track.run = 0
                -- S50 W9 (3): checked against THIS prompt's painted targets
                -- BEFORE the grant's kind is committed. A seat always passes.
                local why = Phases._granted_attack_refusal(targets, choice)
                if why then
                    if _bounded_reraise("action_granted_choose", choice, "attack: " .. why) then
                        Phases._prompt_granted_choice(entry, continue, track)
                        return
                    end
                    decline("attack")
                    return
                end
                -- Attack chosen: commit the type so consume_granted_action matches.
                entry.action = "attack"
                Phases._action_mode = nil
                Actions.execute_granted_attack(uid, choice.target_id, choice.attack_type or "melee", function(result)
                    -- S50 W9 (2): the door now refuses BEFORE the consume, so
                    -- a refusal leaves the grant open -- un-commit the kind
                    -- (or the move half could never consume it again) and
                    -- re-raise, re-armed without counting (a painted click).
                    if type(result) == "table" and result.valid == false and not entry.consumed then
                        entry.action = "attack_or_move"
                        _print_door_refusal("action_granted_choose", "attack", result)
                        _reraise_pending = "action_granted_choose"
                        Phases._prompt_granted_choice(entry, continue, track)
                        return
                    end
                    continue()
                end)
            elseif type(choice) == "table" and choice.destination then
                -- S50 W8: shape first (a non-position used to THROW here), then
                -- the shared misdrop / resubmission rules. The grant is intact
                -- on every refusal (action stays "attack_or_move",
                -- execute_granted_move was never called).
                local dest = Phases._granted_destination(uid, choice, "action_granted_choose", track, nil, function()
                    Phases._prompt_granted_choice(entry, continue, track)
                end, decline)
                if not dest then
                    return
                end
                -- Move chosen: commit the type, then resolve via the retaliation-
                -- aware execute_granted_move (honours entry.no_retaliation).
                entry.action = "move"
                Phases._action_mode = nil
                Actions.execute_granted_move(uid, dest, function(_result)
                    continue()
                end)
            else
                -- "decline" or any unrecognized choice.
                Phases._action_mode = nil
                entry.skipped = true
                continue()
            end
        end,
    })
end

---S151 (owner ruling 2026-11-20, game_rules.md 6.7): what a granted AP
---action offers beyond the attack / move / skill -- the charge targets and
---whether a shift may be taken -- re-read at every raise, so Entrap the Mind's
---balance is current. A charge needs the grant's `allow_charge`, 2 AP of the
---budget (Config.AP_COST_CHARGE), no Single Minded and a speed
---(Actions.granted_move_action_refusal), then every enemy the charge door
---accepts (Movement.is_charge_enemy + Movement.charge_door_landing, the S93
---predicate; review E1; S176: Movement.charge_door_landing_any, a flank
---landing too), each `{ target_id, dest }` with that landing; the
---enemies are the unit's CURRENT owner's, so an
---Entrapped unit charges the controller's enemies). A shift the same, with
---`allow_shift` and Config.AP_COST_SHIFT; no destination list.
---@param uid string
---@param entry table the grant entry
---@return table[] charge_targets
---@return boolean can_shift
function Phases._granted_charge_shift_offer(uid, entry)
    local targets = {}
    local can_shift = false
    local budget = (type(entry) == "table" and entry.ap_budget) or 0
    if budget >= Config.AP_COST_CHARGE and not Actions.granted_move_action_refusal(uid, entry, "charge") then
        -- Review E1: the S93 one per-target predicate (Movement.is_charge_enemy +
        -- Movement.charge_door_landing, what Frenzied's "if able" reads), so
        -- every listed target is one the door (Phases._charge_landing) accepts
        -- at the listed landing. reactive_charge_targets (Sentinel / Unleash)
        -- stops at the landing predicate and could offer a charge the door
        -- refuses on every click.
        local unit = State.units[uid]
        if unit and unit.position then
            if Engagement and Engagement.update then
                Engagement.update()
            end
            local ids = {}
            -- S209 (For Hate's Sake): a grant whose charge is fixed on one
            -- enemy (`charge_target_id`, the active enemy) lists that one only.
            local only = type(entry) == "table" and entry.charge_target_id or nil
            for eid, enemy in pairs(State.units) do
                if eid ~= uid and (only == nil or eid == only) and Movement.is_charge_enemy(unit, enemy) then
                    ids[#ids + 1] = eid
                end
            end
            table.sort(ids)
            for _, eid in ipairs(ids) do
                -- S176 (game f11): any landing the door accepts, a flank one too (Movement.charge_door_landing_any,
                -- S172's ONE "a charge is possible" set, what the ordinary menu and Frenzied read); the straight-in
                -- landing alone dropped a charge the door accepts
                local dest = Movement.charge_door_landing_any(uid, eid)
                if dest then
                    targets[#targets + 1] = { target_id = eid, dest = dest }
                end
            end
        end
    end
    if budget >= Config.AP_COST_SHIFT and not Actions.granted_move_action_refusal(uid, entry, "shift") then
        can_shift = true
    end
    return targets, can_shift
end

---Run a granted AP-action sub-activation (Adrenaline / Unstoppable Rush).
---Loops a small AP budget (lives in entry.ap_budget, NEVER current_activation.ap)
---over attack + move sub-actions, re-prompting after each until the budget is
---spent, the player ends early, or the ally is defeated. Each round reuses the
---T3 attack-target buttons AND the T4 drag (under sub-mode "granted_ap_move"),
---so the player can click an enemy (attack) or drag the ally (move); skills come
---from APSkills.get_grantable_skills (Phase 2H-53) and a skill answer is
---re-checked with APSkills.grant_refusal (S50). S151: a charge and a shift are
---offered only on a grant whose text allows them (Unstoppable Rush, Last Wail,
---Entrap the Mind: `allow_charge` / `allow_shift`) while 2 AP of the budget are
---left (Phases._granted_charge_shift_offer): `context.charge_targets` and
---`context.can_shift`; the answers `{ action = "charge", target_id?,
---destination? }` and `{ action = "shift", destination }` are branched BEFORE
---the target_id / destination branches. A human enters a drag mode first
---(`{ action = "charge_mode" | "shift_mode" | "back" }`, a re-raise that is
---not a refusal). Callback-chained — execute_granted_ap_action
---suspends on the die roll. Defeat mid-loop is caught by the State.units check.
---@param entry table granted_actions entry { unit_id, action="ap_action", ap_budget }
---@param continue function Re-drain callback
function Phases._run_granted_ap_action(entry, continue)
    local uid = entry.unit_id

    -- S151: a run of identical door refusals of a charge / shift answer (the
    -- door refused a well-formed answer the prompt accepted: a landing out of
    -- reach, an obstacle on the shift line). Uncounted on the shared streak
    -- (a human's misdrop must never forfeit a paid grant, S50 V14 (1)); the
    -- SAME answer refused more than MAX_UNRECOGNISED_REPROMPTS times in this
    -- grant closes it -- counted per answer, so an alternation is bounded too
    -- (review E3). { [answer key] = refusals }.
    local refusal_track = {}

    -- Assigned below `step` (it re-raises through it): the ONE refusal path for
    -- an answer the choose prompt cannot use -- a refused skill (S50 CA-11 (a))
    -- or a malformed destination (S50 fix round, V11).
    local refuse_answer
    -- Assigned below `step` too: the bound's terminal (print + close_grant),
    -- shared by refuse_answer and the resubmission run (W7).
    local give_up
    -- Assigned below `step` too (S209: the attack-or-charge grant's refused move reaches it from step's callback).
    local door_refused

    -- S50 V14 / W7: the resubmission tracker for Phases._granted_destination --
    -- `last` is the raw coordinates of the last destination refused as an
    -- ordinary invalid move (before any clamp), `run` how many times running
    -- it has been resubmitted EXACTLY. A human's drag almost never lands on
    -- the same three floats twice, a script does; the run (not the shared
    -- streak) bounds it, so a human's occasional identical pair never adds up.
    local dest_track = {}

    -- S292 fix round (ring E1): the Dreadheart's Presence line is said once per grant.
    local ban_said = false

    ---Close the grant as the FLOW (S50 V13): `closed` is what the Actions door
    ---filters on, so a grant closed here cannot be spent by a direct door
    ---call. `skipped` keeps the drain off it. One call = one continue().
    local function close_grant()
        entry.closed = true
        entry.skipped = true
        Phases._action_mode = nil
        continue()
    end

    -- S151: the charge / shift answer handlers, assigned below `step`.
    local handle_charge
    local handle_shift

    ---@param mode string|nil S151: nil (attack / move / skill), "charge" or
    ---"shift" -- a human's drag mode, entered by `charge_mode` / `shift_mode`.
    local function step(mode)
        -- S50 CA-11: step() raises action_granted_ap_choose, and a refused
        -- skill answer re-raises it through _bounded_reraise, so this raise
        -- joins the consecutive-streak protocol (contract on
        -- _note_prompt_raised: at the TOP, before the early return). A
        -- re-prompt keeps its streak; every other raise (a fresh grant, the
        -- loop after a resolved sub-action) starts the count over.
        _note_prompt_raised("action_granted_ap_choose")
        local ally = State.units[uid]
        -- Terminate when the ally is gone (defeated mid-loop), the budget is
        -- spent, or the grant is fully consumed. Mark skipped (if not already
        -- consumed by execution) so the drain doesn't re-pick this entry.
        if not ally or entry.consumed or (entry.ap_budget or 0) <= 0 then
            if not entry.consumed then
                entry.skipped = true
            end
            -- S50 V13: closed whether or not it was consumed -- the flow is
            -- done with this grant either way.
            entry.closed = true
            Phases._action_mode = nil
            continue()
            return
        end
        -- S151: the charge targets and the shift, pcall-wrapped like the
        -- targets below (the drain's only way on is this prompt).
        local charge_targets, can_shift = {}, false
        local ok_offer, offer_ct, offer_cs = pcall(Phases._granted_charge_shift_offer, uid, entry)
        if ok_offer then
            charge_targets = type(offer_ct) == "table" and offer_ct or {}
            can_shift = offer_cs == true
        end
        -- S292 fix round (ring E1): Dreadheart's Presence -- the banned active
        -- unit (or its own Last Wail action) is offered no attack and no charge
        -- (Actions.execute_granted_ap_action refuses both; its attack skills are
        -- dropped by APSkills.get_grantable_skills). Said once per grant. A grant
        -- that is an attack or a charge only (For Hate's Sake) has nothing left:
        -- it closes, so no prompt is left open.
        local banned = _attack_banned(uid)
        if banned then
            charge_targets = {}
            if not ban_said and printToAll then
                ban_said = true
                printToAll(
                    tostring(ally.card_name or uid)
                        .. " cannot attack this activation (Dreadheart's Presence): no attack or charge is offered"
                        .. (entry.attack_or_charge and "; the granted action is lost." or "."),
                    { r = 1, g = 0.8, b = 0.4 }
                )
            end
            if entry.attack_or_charge then
                close_grant()
                return
            end
        end
        if (mode == "charge" and #charge_targets == 0) or (mode == "shift" and not can_shift) then
            mode = nil
        end
        -- Sub-activation prompt: attack buttons + move drag. "granted_ap_move"
        -- mode makes _handle_action_unit_drop accept a drag of this ally.
        -- S151: "granted_ap_charge" / "granted_ap_shift" make it a charge /
        -- shift drag instead (the charge mode also paints the 2xSPD circle).
        if mode == "charge" then
            Phases._action_mode = "granted_ap_charge"
        elseif mode == "shift" then
            Phases._action_mode = "granted_ap_shift"
        else
            Phases._action_mode = "granted_ap_move"
        end
        -- Finding 3 (2026-08-05 whole-branch review): everything below, up
        -- to State.set_pending_decision, touches live TTS userdata
        -- (_get_valid_attack_targets walks standees/engagement, both Bridge
        -- calls paint HUD buttons, get_grantable_skills can reach into
        -- equipment/skill state). Last Wail is the caller that can reach
        -- this prompt as a continuation under an advance-on-failure drain --
        -- `continue` here is the SOLE route back to its `finish`/`done()`
        -- (G1). A fault in any of these BEFORE set_pending_decision used to
        -- skip it entirely, so no decision (and therefore no on_refused, no
        -- callback) would ever exist to call `continue` -- a silent freeze
        -- with nothing printed. Each call is now pcall-wrapped with a safe
        -- fallback so set_pending_decision is ALWAYS reached; a real fault
        -- degrades this round of the sub-activation (fewer buttons/targets/
        -- skills painted) rather than stranding the whole drain.
        -- S135 (round 7 T-E1): every legal pair, ranged at an adjacent enemy too.
        local ok_targets, targets = pcall(Phases._get_granted_attack_targets, uid)
        if not ok_targets or type(targets) ~= "table" or banned then
            targets = {}
        end
        targets = Phases._drop_reload_spent(uid, targets) -- S392
        if mode == "charge" then
            -- S151: the chargeable enemies' red marks (a click charges with the
            -- engine landing; main.lua onUnitTargetClick).
            if Bridge and Bridge.show_attack_target_buttons then
                local marks = {}
                for _, ct in ipairs(charge_targets) do
                    local tu = State.units[ct.target_id]
                    table.insert(marks, {
                        unit_id = ct.target_id,
                        card_name = tu and tu.card_name or ct.target_id,
                        attack_type = "melee",
                    })
                end
                pcall(Bridge.show_attack_target_buttons, marks, "charge_pick")
            end
        elseif mode == nil and Bridge and Bridge.show_attack_target_buttons and #targets > 0 then
            pcall(Bridge.show_attack_target_buttons, Phases._paint_targets(targets), "attack")
        end
        if Bridge and Bridge.show_movement_range then
            pcall(Bridge.show_movement_range, uid)
        end
        -- Phase 2H-53: offer the ally's affordable skills (cost ≤ remaining
        -- budget, minus exotic-picker / mis-behaving grants — see
        -- APSkills.get_grantable_skills). The UI paints these in the skills
        -- panel; a slot click resolves { action="skill", skill_name }.
        local ok_skills, available_skills = pcall(function()
            return APSkills and APSkills.get_grantable_skills(uid, entry.ap_budget or 0, entry) or {}
        end)
        -- S209 (For Hate's Sake): an attack or a charge only -- no skill.
        if not ok_skills or entry.attack_or_charge then
            available_skills = {}
        end
        State.set_pending_decision({
            type = "action_granted_ap_choose",
            player_key = ally.owner,
            context = {
                unit_id = uid,
                card_name = ally.card_name,
                ap_budget = entry.ap_budget,
                targets = targets,
                available_skills = available_skills,
                -- S151: { target_id, dest } per chargeable enemy, and the shift.
                charge_targets = charge_targets,
                can_shift = can_shift or nil,
                charge_mode = (mode == "charge") or nil,
                shift_mode = (mode == "shift") or nil,
                -- Review U1: a balance (Entrap the Mind) re-prompts after each
                -- action; every other grant ends after ONE (the door's consume).
                ap_balance = entry.ap_balance == true or nil,
                -- S209 (For Hate's Sake): one action, an attack or a charge on
                -- `charge_target_id` (the active enemy) -- no move, no skill.
                attack_or_charge = entry.attack_or_charge == true or nil,
                charge_target_id = entry.charge_target_id,
                source = entry.source,
            },
            -- Fix round 1, Finding 2 (Phase C Task 6 / Last Wail): Last Wail
            -- is the first caller that can reach this prompt as a
            -- continuation under an advance-on-failure drain (its `finish`
            -- is reachable ONLY from `continue` below, which in turn is
            -- reachable only from this decision resolving). A render
            -- failure with no on_refused would strand that drain forever
            -- with no error printed (G1). Treat a refusal exactly like the
            -- "unrecognized choice" branch below: end the grant safely
            -- rather than leaving it consumed with no way to resolve.
            on_refused = function()
                -- pcall'd: clear_unit_buttons does a bare getObjectFromGUID +
                -- getButtons + removeButton (bridge.lua:5173), and it sits
                -- between this handler's entry and continue() -- the whole
                -- point of on_refused is that continue() is reached no matter
                -- what, so an unguarded call here would defeat the guard it is
                -- part of.
                if Bridge and Bridge.clear_unit_buttons then
                    pcall(Bridge.clear_unit_buttons)
                end
                close_grant()
            end,
            callback = function(choice)
                if Bridge and Bridge.clear_unit_buttons then
                    Bridge.clear_unit_buttons()
                end
                -- S50 W7: any answer that is not a move ends a run of identical
                -- resubmitted destinations (the attack branch is checked first
                -- below, so a move answer is one with a destination and no
                -- target_id).
                if not (type(choice) == "table" and choice.destination and not choice.target_id) then
                    dest_track.run = 0
                end
                if choice == "end_granted" then
                    close_grant()
                elseif
                    type(choice) == "table"
                    and (choice.action == "charge_mode" or choice.action == "shift_mode" or choice.action == "back")
                then
                    -- S151: a human's mode toggle (the Charge / Shift buttons,
                    -- Back). Not a refusal: re-raised in the asked mode,
                    -- re-armed WITHOUT counting (neither counts nor clears the
                    -- streak, the W6 (2) shape), so an alternator stays bounded.
                    -- A mode the prompt does not offer is refused (bounded).
                    local want = nil
                    if choice.action == "charge_mode" then
                        want = "charge"
                    elseif choice.action == "shift_mode" then
                        want = "shift"
                    end
                    if want == "charge" and #charge_targets == 0 then
                        refuse_answer(choice, "charge", "no charge is offered")
                        return
                    end
                    if want == "shift" and not can_shift then
                        refuse_answer(choice, "shift", "no shift is offered")
                        return
                    end
                    if want == nil then
                        local u = State.units[uid]
                        if u and u.position and u.guid and getObjectFromGUID then
                            Phases._snap_standee_to(getObjectFromGUID(u.guid), u.position)
                        end
                    end
                    _reraise_pending = "action_granted_ap_choose"
                    step(want)
                elseif type(choice) == "table" and choice.action == "charge" then
                    -- S151: BEFORE the target_id branch -- a charge answer
                    -- carries a target_id and must never be taken as an attack.
                    handle_charge(choice, charge_targets, mode)
                elseif type(choice) == "table" and choice.action == "shift" then
                    -- S151: BEFORE the destination branch -- a shift answer
                    -- carries a destination and must never be taken as a move
                    -- (a move from engagement rolls the free hits a shift must not).
                    handle_shift(choice, can_shift, mode)
                elseif type(choice) == "table" and choice.target_id then
                    -- S50 V16 + W6: checked against THIS prompt's painted
                    -- targets -- the painted unit WITH its painted attack_type
                    -- (nil = melee), and attack_type only melee / ranged (V16:
                    -- anything else used to take the ranged path and be passed
                    -- through literally). A seat always passes: main.lua resolves
                    -- only a painted button, with that button's attack_type.
                    -- Before W6 an unpainted target went to the door, was
                    -- refused, and re-prompted through an UNARMED step() that
                    -- cleared the streak: a resubmitter never terminated.
                    local why = Phases._granted_attack_refusal(targets, choice)
                    if why then
                        refuse_answer(choice, "attack", why)
                        return
                    end
                    Actions.execute_granted_ap_action(uid, "attack", {
                        target_id = choice.target_id,
                        attack_type = choice.attack_type or "melee",
                    }, function(result)
                        -- S50 W6 (2): a door refusal of a PAINTED answer must not
                        -- count (a seat's click), but must not clear the streak
                        -- either -- re-arm without incrementing, the V14 (1)
                        -- shape, so an alternator stays bounded.
                        if type(result) == "table" and result.valid == false then
                            _print_door_refusal("action_granted_ap_choose", "attack", result)
                            _reraise_pending = "action_granted_ap_choose"
                        end
                        step()
                    end)
                elseif type(choice) == "table" and choice.destination and entry.attack_or_charge then
                    -- S209 (For Hate's Sake): no move -- the standee snaps back
                    -- and the prompt is re-raised, counted per answer (a
                    -- human's misdrop costs nothing; a resubmitter is bounded).
                    local x, y, z = Movement.finite_xyz(choice.destination)
                    door_refused("move", {
                        valid = false,
                        reason = "an attack, or a charge against the active enemy, only -- no move",
                    }, "move:" .. tostring(x) .. "," .. tostring(y) .. "," .. tostring(z), nil)
                elseif type(choice) == "table" and choice.destination then
                    -- S50 V11 / W5 / V14 / W7, all in Phases._granted_destination
                    -- (shared with the two standalone granted prompts, W8):
                    -- not a position (W5: NaN / +-inf too) -> refuse_answer's
                    -- bounded amber path; an ordinary invalid move (a human's
                    -- misdropped drag) -> the uncounted, non-clearing re-prompt;
                    -- the same refused destination again -> the run-bounded
                    -- resubmission, closing the grant once past the bound.
                    -- Validate before executing: execute_granted_ap_action
                    -- debits the budget at the top, so a bad drop would burn AP.
                    local dest = Phases._granted_destination(
                        uid,
                        choice,
                        "action_granted_ap_choose",
                        dest_track,
                        nil,
                        step,
                        give_up
                    )
                    if not dest then
                        return
                    end
                    Actions.execute_granted_ap_action(uid, "move", {
                        destination = dest,
                    }, function(result)
                        -- S50 W6 (2): same re-arm as the attack door above.
                        if type(result) == "table" and result.valid == false then
                            _print_door_refusal("action_granted_ap_choose", "move", result)
                            _reraise_pending = "action_granted_ap_choose"
                        end
                        step()
                    end)
                elseif type(choice) == "table" and choice.action == "skill" then
                    -- Phase 2H-53: skill sub-action. Re-validate against the live
                    -- budget (stale-panel guard) and the SAME exclusion the offer
                    -- uses -- APSkills.grant_refusal is its one owner (S50 CA-11).
                    -- Looked up HERE, never at file scope: phases.lua is
                    -- concatenated before effects/skills.lua. Fails CLOSED when the
                    -- owner is missing; silently accepting is the defect this fixed.
                    local def = APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[choice.skill_name]
                    local why = "skills unavailable"
                    if entry.attack_or_charge then
                        -- S209 (For Hate's Sake): an attack or a charge only.
                        why = "an attack or a charge only -- no skill"
                    elseif APSkills and APSkills.grant_refusal then
                        why = APSkills.grant_refusal(def, entry.ap_budget or 0, entry)
                    end
                    -- S50 fix round (V1): grant_refusal is unit-independent. A
                    -- skill the ally does not OWN used to pass here, open the
                    -- picker, be refused by the Actions door BEFORE its debit
                    -- (CA-11 (c)) -- and loop choose -> picker -> choose with
                    -- nothing printed and no bound. Refuse it here instead, so
                    -- it shares the amber line, the bound and the give-up.
                    -- Fails closed when the registry is missing.
                    if
                        not why
                        and not (
                            EffectRegistry
                            and EffectRegistry.has_skill
                            and EffectRegistry.has_skill(uid, choice.skill_name)
                        )
                    then
                        why = "unit lacks skill"
                    end
                    if why then
                        -- S50 CA-11 (a): used to re-prompt SILENTLY and without a
                        -- bound. Not reachable by clicking (the skills panel only
                        -- paints grantable skills) -- this is the scripted door's
                        -- (Stage 3 bot's) signal. _safe_scalar: a bot composes
                        -- skill_name, and a stale handle NREs through pcall.
                        refuse_answer(choice, _safe_scalar(choice.skill_name), why)
                        return
                    end
                    if def.target_filter == "discard_spell" then
                        -- S288 (December 2026 FAQ p44, ENTRAP THE MIND + RING OF TIME): Spell Recall inside an
                        -- Entrap the Mind grant (APSkills.grant_refusal lets it through for that grant only). The
                        -- action menu's own discard-spell picker, with the granted door: the pick spends the
                        -- grant's AP through Actions.execute_granted_ap_action, a cancel re-raises this prompt.
                        local skill_name = choice.skill_name
                        Phases._prompt_skill_discard_spell(uid, skill_name, def, {
                            on_pick = function(picked)
                                Phases._action_mode = nil
                                Actions.execute_granted_ap_action(
                                    uid,
                                    "skill",
                                    { skill_name = skill_name, targets = picked },
                                    function(result)
                                        if type(result) == "table" and result.valid == false then
                                            _print_door_refusal("action_granted_ap_choose", skill_name, result)
                                        end
                                        step()
                                    end
                                )
                            end,
                            on_cancel = function()
                                Phases._action_mode = nil
                                Phases._pending_discard_spell_skill = nil
                                step()
                            end,
                        })
                        return
                    end
                    if def.target_filter == "position" then
                        -- S405 (planeval17 g17; FAQ IHRENIV: "can it perform an ability that costs AP through its
                        -- Last Wail action? A: Yes."): Teleport in a Last Wail grant (APSkills.grant_refusal lets
                        -- a position skill through for that grant only). The skill's own position picker, with the
                        -- granted door: the point spends the grant's AP through Actions.execute_granted_ap_action,
                        -- a cancel re-raises this prompt.
                        local skill_name = choice.skill_name
                        Phases._prompt_skill_position(uid, skill_name, def, {
                            on_pick = function(dest)
                                Actions.execute_granted_ap_action(
                                    uid,
                                    "skill",
                                    { skill_name = skill_name, targets = { dest } },
                                    function(result)
                                        if type(result) == "table" and result.valid == false then
                                            _print_door_refusal("action_granted_ap_choose", skill_name, result)
                                        end
                                        step()
                                    end
                                )
                            end,
                            on_cancel = function()
                                step()
                            end,
                        })
                        return
                    end
                    if Phases._skill_needs_target(def) then
                        -- Picker drives execution + re-loops via step (passed as on_done).
                        -- close_grant: the picker's bounded give-up (S50 V12).
                        Phases._prompt_granted_ap_skill_target(uid, choice.skill_name, def, entry, step, close_grant)
                        return
                    end
                    Phases._action_mode = nil
                    Actions.execute_granted_ap_action(
                        uid,
                        "skill",
                        { skill_name = choice.skill_name, targets = {} },
                        function(_r)
                            step()
                        end
                    )
                else
                    -- S50 V15: an answer no branch handles (wrong-case
                    -- "Skill", a move with no destination, a bare string) used
                    -- to forfeit the paid grant SILENTLY. Now the same bounded
                    -- refusal as a refused skill or a malformed destination
                    -- (V11): amber line naming the answer, re-prompt, close
                    -- once at the bound. NOT _unrecognised_answer: its give-up
                    -- signals note_decision_gave_up, and here the flow
                    -- continues. Not reachable by clicking.
                    refuse_answer(choice, "answer", "no branch handles this answer")
                end
            end,
        })
    end

    ---S151: the door refused a well-formed charge / shift the prompt accepted
    ---(a landing out of reach, an obstacle on the shift line): the grant was
    ---refunded. Snap the standee back, print the door's reason, and re-raise in
    ---the same mode WITHOUT counting -- unless the SAME answer (`key`) has now
    ---been refused more than MAX_UNRECOGNISED_REPROMPTS times in this grant, which
    ---closes the grant (give_up). MUST NOT THROW.
    ---@param what string "charge" / "shift"
    ---@param result table the door's { valid = false, reason }
    ---@param key string the answer's identity
    ---@param mode string|nil the mode to re-raise in
    door_refused = function(what, result, key, mode)
        local u = State.units[uid]
        if u and u.position and u.guid and getObjectFromGUID then
            Phases._snap_standee_to(getObjectFromGUID(u.guid), u.position)
        end
        _print_door_refusal("action_granted_ap_choose", what, result)
        -- Review E3: counted PER ANSWER for the grant's life, not as a run, so
        -- two refused answers alternated are bounded too (the run reset on
        -- every key change). A human's distinct misdrops each count once.
        local n = (refusal_track[key] or 0) + 1
        refusal_track[key] = n
        if n > MAX_UNRECOGNISED_REPROMPTS then
            give_up(what)
            return
        end
        _reraise_pending = "action_granted_ap_choose"
        step(mode)
    end

    ---A scalar identity for an answer's destination (for refusal_track).
    local function dest_key(d)
        local x, y, z = nil, nil, nil
        if d ~= nil and Movement and Movement.finite_xyz then
            x, y, z = Movement.finite_xyz(d)
        end
        if x == nil then
            return "-"
        end
        return string.format("%.4f,%.4f,%.4f", x, y, z)
    end

    ---S151: run the charge through the door; a refusal re-raises (door_refused).
    local function go_charge(tid, dest, mode)
        Phases._action_mode = nil
        Actions.execute_granted_ap_action(uid, "charge", { target_id = tid, destination = dest }, function(result)
            if type(result) == "table" and result.valid == false and not entry.consumed then
                door_refused("charge", result, "charge:" .. tostring(tid) .. ":" .. dest_key(dest), mode)
                return
            end
            step()
        end)
    end

    ---S151: a charge answer `{ action = "charge", target_id?, destination? }`.
    ---  * target_id given: it must be one of THIS prompt's charge_targets (the
    ---    painted-target rule of _granted_attack_refusal); the landing is the
    ---    destination when given (a human's drop, clamped to 2xSPD like the
    ---    drag charge) or the listed engine landing.
    ---  * destination only (a human's drop in charge mode): the target is the one
    ---    charge target the drop lands in melee reach of; several raise
    ---    action_granted_charge_pick (never the active unit's
    ---    action_charge_pick_target, whose callback charges the ACTIVE unit);
    ---    none snaps back and re-raises, uncounted (a misdrop).
    ---A malformed destination, an unlisted target or no charge on offer are
    ---refused through refuse_answer (counted, bounded). MUST NOT THROW.
    handle_charge = function(choice, charge_targets, mode)
        if #charge_targets == 0 then
            refuse_answer(choice, "charge", "no charge is offered")
            return
        end
        local ally = State.units[uid]
        local dest = nil
        if choice.destination ~= nil then
            if Movement.finite_xyz(choice.destination) == nil then
                refuse_answer(choice, "charge", "destination: not a position {x, y, z}")
                return
            end
            dest = choice.destination
            local spd = ally and ((Combat and Combat.effective_stat(uid, "spd")) or (ally.stats and ally.stats.spd))
            if ally and ally.position and type(spd) == "number" and Movement.clamp_to_speed then
                local max_inches = spd * (Config.CHARGE_SPEED_MULTIPLIER or 2)
                local clamped, was_clamped = Movement.clamp_to_speed(ally.position, dest, max_inches)
                if was_clamped and clamped then
                    dest = clamped
                end
            end
        end
        local tid = choice.target_id
        if tid ~= nil then
            local listed = nil
            for _, ct in ipairs(charge_targets) do
                if ct.target_id == tid then
                    listed = ct
                    break
                end
            end
            if not listed then
                refuse_answer(choice, "charge", "not a charge target")
                return
            end
            go_charge(tid, dest or listed.dest, mode)
            return
        end
        if dest == nil then
            refuse_answer(choice, "charge", "needs a target or a destination")
            return
        end
        -- The drop: the listed targets whose rim is within the charger's
        -- melee reach of the drop point (_action_charge_drag's measure).
        local candidates = {}
        local reach = (Combat and Combat.melee_reach and Combat.melee_reach(uid)) or Config.MELEE_RANGE
        local charger_radius = ally and Movement.base_radius_of(ally) or 0
        for _, ct in ipairs(charge_targets) do
            local t = State.units[ct.target_id]
            if t and t.position then
                local rim_in = Movement.to_inches(Movement.distance(dest, t.position))
                    - charger_radius
                    - Movement.base_radius_of(t)
                if math.max(0, rim_in) <= reach + 0.001 then
                    table.insert(candidates, ct.target_id)
                end
            end
        end
        table.sort(candidates)
        if #candidates == 0 then
            door_refused(
                "charge",
                { valid = false, reason = "the drop is not in melee reach of a chargeable enemy" },
                "charge:drop:" .. dest_key(dest),
                mode
            )
            return
        end
        if #candidates == 1 then
            go_charge(candidates[1], dest, mode)
            return
        end
        -- Several: ask which. Own decision type, so its callback charges the
        -- GRANTED ally (Phases._action_charge_execute would charge the active unit).
        State.set_pending_decision({
            type = "action_granted_charge_pick",
            player_key = ally and ally.owner or State.active_player,
            context = {
                unit_id = uid,
                card_name = ally and ally.card_name,
                destination = dest,
                candidates = candidates,
            },
            on_refused = function()
                if Bridge and Bridge.clear_unit_buttons then
                    pcall(Bridge.clear_unit_buttons)
                end
                local u = State.units[uid]
                if u and u.position and u.guid and getObjectFromGUID then
                    pcall(Phases._snap_standee_to, getObjectFromGUID(u.guid), u.position)
                end
                step(mode)
            end,
            callback = function(pick)
                if Bridge and Bridge.clear_unit_buttons then
                    pcall(Bridge.clear_unit_buttons)
                end
                local picked = type(pick) == "table" and pick.target_id or nil
                for _, cid in ipairs(candidates) do
                    if cid == picked then
                        go_charge(cid, dest, mode)
                        return
                    end
                end
                -- Cancel (or anything not a candidate): back to the charge
                -- mode with nothing spent, uncounted.
                local u = State.units[uid]
                if u and u.position and u.guid and getObjectFromGUID then
                    Phases._snap_standee_to(getObjectFromGUID(u.guid), u.position)
                end
                _reraise_pending = "action_granted_ap_choose"
                step(mode)
            end,
        })
    end

    ---S151: a shift answer `{ action = "shift", destination }`: offered on this
    ---prompt (can_shift) and a finite position, else refused through
    ---refuse_answer (counted, bounded); then the door. MUST NOT THROW.
    handle_shift = function(choice, can_shift, mode)
        if not can_shift then
            refuse_answer(choice, "shift", "no shift is offered")
            return
        end
        if Movement.finite_xyz(choice.destination) == nil then
            refuse_answer(choice, "shift", "destination: not a position {x, y, z}")
            return
        end
        local dest = choice.destination
        Phases._action_mode = nil
        Actions.execute_granted_ap_action(uid, "shift", { destination = dest }, function(result)
            if type(result) == "table" and result.valid == false and not entry.consumed then
                door_refused("shift", result, "shift:" .. dest_key(dest), mode)
                return
            end
            step()
        end)
    end

    ---Refuse an answer the choose prompt cannot use, bounded. _bounded_reraise
    ---prints the ONE amber line ("<subject>: <why>") and arms the re-raise;
    ---step() is the literal next statement and consumes the arm through
    ---_note_prompt_raised. When the bound gives up, close the grant exactly like
    ---"end_granted", once (close_grant). Callers: a refused skill, an attack
    ---answer that is not a painted target / an unknown attack_type (V16, W6),
    ---an answer no branch handles (V15). A malformed destination (V11 / W5)
    ---takes the same bounded path inside Phases._granted_destination; a
    ---resubmitted refused destination no longer counts here at all (W7: the
    ---tracker's own run bounds it). NOT _unrecognised_answer: its give-up raises
    ---State.note_decision_gave_up ("no prompt is up, the callback will never
    ---run"), but here the flow CONTINUES -- the drain resumes via continue().
    ---MUST NOT THROW (G1): it runs inside the decision callback.
    ---@param choice any The rejected answer (rendered scalar-only)
    ---@param subject string Scalar-safe label: the skill name, or "destination"
    ---@param why string Reason fragment
    refuse_answer = function(choice, subject, why)
        if _bounded_reraise("action_granted_ap_choose", choice, subject .. ": " .. why) then
            step()
            return
        end
        give_up(subject)
    end

    ---The terminal when a bound gives up: the red line, then close the grant
    ---exactly like "end_granted", once. Reached from refuse_answer and from
    ---Phases._granted_destination's resubmission run (W7).
    ---@param subject string Scalar-safe label
    give_up = function(subject)
        if printToAll then
            printToAll(
                "[decision] action_granted_ap_choose: still refused after "
                    .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                    .. " re-prompts ("
                    .. subject
                    .. ") — ending the granted action.",
                { r = 1, g = 0.3, b = 0.3 }
            )
        end
        close_grant()
    end

    step()
end

---Prompt for a single-unit-target skill chosen inside a granted-AP
---sub-activation (Phase 2H-53). Mirrors _prompt_skill_target but
---granted-scoped: on a target click it routes through
---Actions.execute_granted_ap_action("skill", …) (which debits entry.ap_budget
---and never touches current_activation.ap), then re-prompts via on_done (the
---loop's step) — NEVER _prompt_action, and never reassigns current_activation.
---Cancel clears the target buttons and re-prompts the sub-activation with no
---AP spent (execute is never called).
---@param uid string The granted ally
---@param skill_name string
---@param def table Skill definition
---@param entry table The granted_actions entry
---@param on_done function Re-prompt callback (the sub-activation's step)
---@param on_close function|nil S50 V12: closes the GRANT once (like
---  "end_granted") when a refused target answer exhausts the re-prompt bound.
---  Both callers pass it (_run_granted_ap_action's close_grant; S57's
---  _prompt_mirrored_skill passes its one latched terminal as both); without
---  it the give-up falls back to on_done.
function Phases._prompt_granted_ap_skill_target(uid, skill_name, def, entry, on_done, on_close)
    -- S50 V12: a refused target answer re-raises THIS picker through
    -- _bounded_reraise, so the raise joins the consecutive-streak protocol --
    -- at the TOP, before the early returns (contract on _note_prompt_raised).
    _note_prompt_raised("action_granted_ap_skill_target")
    -- Fix round 3 (2026-08-05 review): this prompt sits one hop further down
    -- Last Wail's path than _run_granted_ap_action's own step() (fix round 1,
    -- Finding 3) -- on_done here IS that step(), the sole route back to
    -- `continue`/`finish`/`done()` for a G2 raiser under an
    -- advance-on-failure drain. Both live-TTS touches before
    -- set_pending_decision are now pcall-wrapped with the same safe-fallback
    -- shape used there: a faulting target scan degrades to "no valid
    -- targets", which already calls on_done() and returns (the existing,
    -- correct decline path) -- so the drain is never stranded even if this
    -- call throws. A faulting Bridge paint call just degrades the round (no
    -- buttons painted) instead of aborting before set_pending_decision.
    local ok_targets, valid_targets = pcall(Phases._get_valid_skill_targets, uid, skill_name, def)
    if not ok_targets then
        valid_targets = {}
    end
    if #valid_targets == 0 then
        if printToAll then
            printToAll("No valid targets for " .. skill_name .. ".", REFUSAL_AMBER)
        end
        on_done()
        return
    end

    -- S11: same multi_target metadata as the normal skill picker, so Onslaught
    -- (≤3, repeats) and Sweep (exactly 2, distinct) work inside a granted-AP
    -- sub-activation too. Single-select skills omit it → max_targets 1.
    local mt = def.multi_target
    if mt and mt.distinct and #valid_targets < (mt.min or 1) then
        if printToAll then
            printToAll(skill_name .. " needs " .. (mt.min or 1) .. " targets in melee range.", REFUSAL_AMBER)
        end
        on_done()
        return
    end

    if Bridge and Bridge.show_attack_target_buttons then
        pcall(Bridge.show_attack_target_buttons, valid_targets, skill_name)
    end

    local unit = State.units[uid]
    -- Hoisted so the callback checks the answer against THIS prompt's own
    -- context (S50 V12).
    local d_context = {
        unit_id = uid,
        -- S57 live round: the painter read `card_name` and fell back to "ally"
        -- for every granted skill prompt; `title` lets a grant name itself.
        card_name = unit and unit.card_name,
        title = entry.label,
        skill_name = skill_name,
        valid_targets = valid_targets,
        ap_budget = entry.ap_budget,
        max_targets = mt and mt.max or 1,
        min_targets = mt and mt.min or 1,
        distinct = mt and mt.distinct or false,
        selected = {},
    }
    State.set_pending_decision({
        type = "action_granted_ap_skill_target",
        player_key = unit and unit.owner or State.active_player,
        context = d_context,
        -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1: this
        -- prompt is reachable under the SAME on_lethal_damage drain as
        -- action_granted_ap_choose (fix round 1, Finding 2) one level
        -- down -- any granted sub-activation that offers a targeted skill
        -- (not just Last Wail) can land here. on_done is `step` (passed in
        -- by _run_granted_ap_action), the only route back to `continue`,
        -- which is the only route back to a continuation's `finish`/
        -- `done()`. A render failure with no on_refused would strand that
        -- drain forever with no error printed (G1). Treat exactly like the
        -- "cancel" branch below: clear buttons and re-loop via on_done.
        -- S57 review round 1: both clears pcall'd, as the sibling prompts'
        -- on_refused already do -- since S57 this prompt sits on Arcane
        -- Mirroring's OWNED terminal, where a stale-userdata throw here would
        -- strand the swift (card in hand, stack pushed).
        on_refused = function()
            if Bridge and Bridge.clear_unit_buttons then
                pcall(Bridge.clear_unit_buttons)
            end
            on_done()
        end,
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                pcall(Bridge.clear_unit_buttons)
            end
            if choice == "cancel" or not choice then
                on_done()
                return
            end
            -- S50 V12: checked against THIS prompt's context before anything
            -- reaches the door (Heal / Battle Cry / Swap Spellbound's resolvers
            -- validate nothing of their own).
            local picked, why = Phases._skill_answer_refusal(d_context, choice)
            if why then
                if
                    _bounded_reraise("action_granted_ap_skill_target", choice, _safe_scalar(skill_name) .. ": " .. why)
                then
                    Phases._prompt_granted_ap_skill_target(uid, skill_name, def, entry, on_done, on_close)
                    return
                end
                -- Give-up: close the GRANT, not just the picker. Returning to
                -- on_done (the choose prompt) would let a deterministic sender
                -- loop choose -> picker forever, because each fresh picker
                -- raise starts its own streak over. Like "end_granted": the
                -- flow continues, so NO State.note_decision_gave_up.
                if printToAll then
                    printToAll(
                        "[decision] action_granted_ap_skill_target: still refused after "
                            .. tostring(MAX_UNRECOGNISED_REPROMPTS)
                            .. " re-prompts ("
                            .. _safe_scalar(skill_name)
                            .. ") — ending the granted action.",
                        { r = 1, g = 0.3, b = 0.3 }
                    )
                end
                if on_close then
                    on_close()
                else
                    on_done()
                end
                return
            end
            if picked then
                Actions.execute_granted_ap_action(
                    uid,
                    "skill",
                    { skill_name = skill_name, targets = picked },
                    function(result)
                        -- S50 fix round (V1 hardening): a refusal at the door
                        -- must never be silent -- this callback used to drop
                        -- the result and loop back with nothing printed.
                        if type(result) == "table" and result.valid == false and printToAll then
                            -- S57: on the mirror path on_done ENDS the swift,
                            -- so say that rather than "re-prompting".
                            local tail = entry.mirror and " — the mirrored ability is lost."
                                or " — re-prompting the granted action."
                            printToAll(
                                "[decision] action_granted_ap_skill_target: "
                                    .. _safe_scalar(skill_name)
                                    .. " refused: "
                                    .. _safe_scalar(result.reason)
                                    .. tail,
                                REFUSAL_AMBER
                            )
                        end
                        on_done()
                    end
                )
                return
            end
            on_done()
        end,
    })
end

---S57 / CA-39: drive ONE lent skill for Arcane Mirroring's ally -- the
---`ap_action` entry carries `lent_skill = { name, level }`, which the two
---has_skill gates on the granted-skill path honour. Unlike
---_run_granted_ap_action there is no choose prompt and no loop: the skill is
---fixed by the trigger, so a target-needing skill goes straight to the
---granted skill-target picker (raised on the ally's owner, i.e. the caster)
---and a targetless one straight to the door. Every exit -- the executed
---skill's callback, Cancel, "no valid targets", an exhausted re-prompt bound,
---a prompt that could not be rendered -- reaches `continue` exactly once,
---which is the swift's own terminal (G1). ⚠️ The targetless arm has no
---production example today: every lendable 1-AP skill (Heal, Wild Strike,
---Swap Spellbound, Sweep, Bombardment, Spirit Master) needs a target.
---@param entry table The granted_actions entry { unit_id, action="ap_action", ap_budget, lent_skill }
---@param def table The skill's APSkills.DEFINITIONS entry
---@param continue function The swift's terminal
function Phases._prompt_mirrored_skill(entry, def, continue)
    local uid = entry.unit_id
    local skill_name = entry.lent_skill and entry.lent_skill.name
    local unit = State.units[uid]
    if not unit or not skill_name or not def then
        entry.skipped = true
        continue()
        return
    end
    -- One call = one continue(), whichever door the picker leaves by -- and
    -- the grant is CLOSED on every exit (review round 1): the ap_action door
    -- filters on `closed`, not `skipped`, so a cancelled / refused lend left
    -- open was picked up by the NEXT mirror onto the same ally ("unit lacks
    -- skill: <the second skill>", 3 echo for nothing) and was spendable by a
    -- direct door call for the rest of the enemy's activation.
    local done_ran = false
    local function done_once()
        if done_ran then
            return
        end
        done_ran = true
        entry.closed = true
        Phases._action_mode = nil
        continue()
    end
    if Phases._skill_needs_target(def) then
        Phases._prompt_granted_ap_skill_target(uid, skill_name, def, entry, done_once, done_once)
        return
    end
    Actions.execute_granted_ap_action(uid, "skill", { skill_name = skill_name }, function(result)
        if type(result) == "table" and result.valid == false and printToAll then
            printToAll(
                -- S216: Graft lends a skill the same way (`entry.source`).
                tostring(entry.source or "Arcane Mirroring")
                    .. ": "
                    .. _safe_scalar(skill_name)
                    .. " refused: "
                    .. _safe_scalar(result.reason),
                REFUSAL_AMBER
            )
        end
        done_once()
    end)
end

---Filter units by a spell's target_filter.
---@param pk string Caster's player key
---@param def table Spell definition
---@return table[] Array of {unit_id, card_name}
---@return table[] blocked S241: the units every other filter accepted and the
---  candidate_filter refused WITH a reason string: {unit_id, card_name,
---  status = "blocked", reason, blocker_id?} (the equip aid's rows)
---@param trigger_context? table S33 Stage F: the reaction trigger, forwarded to
---  `candidate_filter` as its fifth argument. nil for every proactive cast.
---@param opts? table S271: `{ any = true }` -- stop at the FIRST target (the
---  castability probe, Phases._slot_has_candidates, only asks "is there one?";
---  a costly candidate_filter -- Rush of Salvation's landing search -- must not
---  run for every ally each time a window is built).
function Phases._get_valid_spell_targets(pk, def, trigger_context, opts)
    local any = type(opts) == "table" and opts.any == true
    local filter = def.target_filter
    if not filter then
        return {}
    end

    -- S31 review F8: hoisted and type-checked ONCE rather than per candidate.
    -- Under the per-candidate pcall below, a non-function candidate_filter
    -- throws for every unit, every unit is rejected, and the caller reports "No
    -- valid targets" -- an authoring typo dressed as a rules refusal. The slot
    -- walk pre-checks and aborts by name before it ever gets here; the sugar
    -- path cannot abort from inside a scan, so it says what is wrong once and
    -- still rejects everything (silently ignoring the predicate would WIDEN the
    -- legal targets, which is the worse of the two failures).
    local candidate_filter = def.candidate_filter
    if candidate_filter ~= nil and type(candidate_filter) ~= "function" then
        if printToAll then
            printToAll(
                "candidate_filter on this spell is a "
                    .. type(candidate_filter)
                    .. ", not a function — no unit can pass it.",
                { r = 1, g = 0.4, b = 0.4 }
            )
        end
    end

    local targets = {}
    local blocked = {}
    local scan_cache = {}
    for uid, unit in pairs(State.units) do
        local ok = false
        if filter == "enemies" then
            ok = unit.owner ~= pk
        elseif filter == "allies" then
            ok = unit.owner == pk
        elseif filter == "any_unit" then
            ok = true
        elseif filter == "owned_allies" then
            -- S121: an enemy controlled through Entrap the Mind reads `owner`
            -- = the caster but is NOT an ally the caster owns -- July 2026 FAQ
            -- p20 ENTRAP THE MIND: "Does the enemy become an ally I own while I
            -- control it? A: No, just an ally."
            ok = unit.owner == pk and (unit._entrapped_true_owner == nil or unit._entrapped_true_owner == pk)
        end
        -- S117 (play-test N): a unit whose defeat is being resolved is not a
        -- target. game_rules.md section 11: "When a unit's damage ≥ its Max HP
        -- (6): - Remove model from battlefield." and "When a model is removed
        -- from the battlefield: - It ceases to be a target of any current
        -- abilities/effects." The engine keeps the dying unit in State.units
        -- while the defeat's on_unit_defeated triggers drain (so a prompt can
        -- suspend the defeat), and a spell played from that drain (Chaotic
        -- Impulse: "Whenever a defeated unit enters your discard pile ... you
        -- may play it") offered the 0-health unit as its ally -- a pick that
        -- dodged Ravenous Swarm's 2 self-damage. `_defeating` (process_defeat)
        -- and Gift of Flesh's own drain (Spells.in_gift_of_flesh_drain).
        if ok then
            if unit._defeating then
                ok = false
            elseif Spells and Spells.in_gift_of_flesh_drain and Spells.in_gift_of_flesh_drain(uid) then
                ok = false
            end
        end
        -- 2026-08-06: faction_filter / rank_filter are LEGALITY filters on a
        -- spell's legal targets — "A Fallen ally recovers 5 health" (Mend the
        -- Dead), "Exhaust a basic enemy" (Dark Bindings). Both predicates had
        -- lived in spells.lua with ZERO callers, so neither restriction was
        -- enforced in play: the picker painted every ally / every enemy.
        -- Applied here, at the one place that computes the paintable targets,
        -- so the normal action flow (_prompt_spell_target) and the Spell
        -- Recall picker (_prompt_recall_spell_target) both inherit them.
        --
        -- Cheap card-table lookups, so they run BEFORE requires_attack_target,
        -- which walks positions and engagement for every candidate.
        --
        -- NOT the place for Spell Immunity: game_rules.md:530 is explicit that
        -- "spells CAN still target a unit with Spell Immunity (targeting !=
        -- affecting)". Immunity is a resolution-time opt-out owned by
        -- spells.lua; only legality filters belong in target validation.
        --
        -- Called unguarded: def.faction_filter/def.rank_filter can only be
        -- present on a def that came out of Spells.DEFINITIONS, so Spells is
        -- necessarily loaded on every path that reaches these lines (the same
        -- assumption Phases._action_spell already makes when it calls
        -- Spells.play_spell bare).
        if ok and def.faction_filter then
            ok = Spells.passes_faction_filter(uid, def)
        end
        if ok and def.rank_filter then
            ok = Spells.passes_rank_filter(uid, def)
        end
        -- S29: rank_filter is an EXACT single-value match
        -- (Spells.passes_rank_filter, spells.lua:3870), so it can express
        -- "only basic" but never "anything except a Seeker". Demanifest needs
        -- exactly that: its resolver refuses a Seeker outright
        -- (spells.lua:2283, testing card_type -- not rank) and returns
        -- silently, so without this the picker paints the enemy Seeker, the
        -- player clicks the most obvious target on the board, and 6 echo --
        -- the most expensive channel in the game -- buys nothing.
        if ok and def.card_type_exclude then
            local card = CARD_DB and CARD_DB[unit.card_name]
            ok = not (card and card.card_type == def.card_type_exclude)
        end
        -- Phase 2H-52: grant_attack spells (Valorous Command) must not offer an
        -- ally that can't attack anyone — the recorded grant would drain to an
        -- auto-skip and waste the spell. Require ≥1 valid attack target (melee
        -- engagement or an enemy in ranged range). Not applied to grant_move /
        -- attack-or-move grants, where a non-attacking ally can still move.
        -- S292 fix round (ring E1): nor the active unit under Dreadheart's
        -- Presence ("cannot perform attacks"): the attack would be refused, so
        -- the spell is refused before it is paid (no other ally: no cast).
        if ok and def.requires_attack_target then
            ok = not _attack_banned(uid) and #Phases._get_valid_attack_targets(uid) > 0
        end
        -- S31: candidate_filter -- an arbitrary predicate for the narrowing the
        -- four-string filter vocabulary cannot express ("an ally OTHER than the
        -- caster", "an enemy adjacent to the unit an earlier slot named").
        --
        -- ⚠️ WHY IT RUNS LAST -- the reason printed here was BACKWARDS (S31
        -- review F10). It claimed running last means "the expensive
        -- requires_attack_target scan is not paid for a unit an author predicate
        -- would have kept anyway", which is the argument for running it FIRST:
        -- last is precisely what makes that scan get paid for every
        -- legality-passing unit, including the ones the predicate then rejects.
        -- The real reason is ordering semantics, not cost: an author predicate
        -- may only NARROW what the rules already allow, so it must see a unit
        -- the def's own legality filters have already accepted. Keeping it last
        -- is what makes "candidate_filter can never widen" true by construction.
        --
        -- Applied HERE rather than in _walk_target_slots because this function
        -- is the ONE place that computes the paintable targets: the walk's
        -- pre-check and _prompt_spell_target's paint both come through it, so
        -- both agree. Filtering the walk's copy alone would narrow the empty-list
        -- check while painting the unfiltered picker. The price of that is that
        -- a slot's predicate runs AT LEAST TWICE per candidate (once per scan,
        -- and there are two) -- measured, four calls for two units -- so an
        -- author predicate must be pure.
        --
        -- Called with the four-argument shape the walk uses
        -- (unit_id, answers, per_slot, pk); the two walk-dependent arguments are
        -- necessarily nil here. Until S31's review this site passed ONE
        -- argument, so a predicate promoted from a slot to the def kept its
        -- `answers` parameter, got nil, and threw on every unit.
        --
        -- pcall'd, and a throw REJECTS THAT ONE CANDIDATE rather than faulting
        -- the scan. ⚠️ That only isolates a predicate that throws on SOME units:
        -- one that throws on ALL of them (the promoted-predicate case above)
        -- empties the list, and an empty list is exactly what the callers print
        -- as "No valid targets". Isolation per candidate is not immunity for the
        -- spell -- which is why the walk type-checks before the scan and aborts
        -- with the authoring mistake by name.
        if ok and candidate_filter then
            -- S241 (equip aid): a predicate may give its refusal's reason
            -- (and the unit behind it) as a second and third value; those
            -- units come back as the second return, so a picker's reasons are
            -- read off the very call that built its list.
            -- S271 fix round 2: the sixth argument, a per-scan cache table, so
            -- the def-level path and a slot's composed predicate keep one shape.
            local ok_cf, keep, why, blocker_id = pcall(candidate_filter, uid, nil, nil, pk, trigger_context, scan_cache)
            ok = (ok_cf and keep) and true or false
            if not ok and ok_cf and type(why) == "string" then
                table.insert(blocked, {
                    unit_id = uid,
                    card_name = unit.card_name,
                    status = "blocked",
                    reason = why,
                    blocker_id = blocker_id,
                })
            end
        end
        if ok then
            table.insert(targets, { unit_id = uid, card_name = unit.card_name })
            if any then
                return targets, blocked
            end
        end
    end
    return targets, blocked
end

-- =========================================================
-- Deploy phase orchestration
-- =========================================================

Events.on("on_phase_change", function(_, new)
    if new == "deploy" then
        Phases._prompt_deploy_order()
    end
end, { source_id = "phases_deploy_start", priority = 1 })

---D4 (`game_rules.md:120`): "The initiative player **chooses** who deploys
---first." The engine hardwired `local first = State.initiative` inside
---start_deploy_phase, so the choice was never offered -- one of the 13
---divergences recorded in `docs/architecture/game_sequence.md`.
---
---Contained: nothing else in the engine derives the deploy order from
---`State.initiative`. `_deploy_player_done` / `_deploy_done_staging` route off
---`State.deploy_state.active_deployer` and `.done`, both written here.
---
---Raised from the phase-ENTRY listener rather than from inside
---start_deploy_phase, so a direct `Phases.start_deploy_phase(pk)` assigns the
---order without re-prompting. Entering the phase is the one event that owns
---this question; re-opening it mid-phase would re-initialise
---`State.deploy_state` and throw away everything already staged.
---
---G1: never strands. If `UI_Decision.show` cannot render the prompt, main.lua
---treats that as a refusal and calls `on_refused`, which starts the phase on
---the pre-D4 default (the initiative holder).
function Phases._prompt_deploy_order()
    local init_pk = State.initiative or "player1"
    local other_pk = init_pk == "player1" and "player2" or "player1"
    -- One-shot. `on_refused` and `callback` are already mutually exclusive
    -- (state.lua / main.lua share the _resolved/_refused flags), but the belt
    -- is cheap and what it protects is not: a second start_deploy_phase would
    -- wipe State.deploy_state.staged with cards already paid for.
    local started = false
    local function start(first)
        if started then
            return
        end
        started = true
        Phases.start_deploy_phase(first)
    end
    State.set_pending_decision({
        type = "deploy_order",
        player_key = init_pk,
        context = { initiative_player = init_pk, other_player = other_pk },
        on_refused = function()
            start(init_pk)
        end,
        callback = function(choice)
            -- Test the FIELD, never the table (G4): DECISION_BTN_CHOICES
            -- passes a `{ first = "playerN" }` envelope through verbatim.
            local first = type(choice) == "table" and choice.first or nil
            if first ~= "player1" and first ~= "player2" then
                first = init_pk
            end
            start(first)
        end,
    })
end

---Initialize per-player staging-then-place deploy flow.
---The chosen first deployer stages all their units (cards + echo paid), then
---places all standees on the battlefield, then control hands to the other
---player who repeats the same two-pass sequence (rules §4.2).
---@param first string|nil "player1"|"player2" -- who deploys first, as chosen
---  by the initiative holder (D4, `Phases._prompt_deploy_order`). Defaults to
---  the initiative holder, which is the pre-D4 behaviour every direct caller
---  still gets.
function Phases.start_deploy_phase(first)
    first = first or State.initiative or "player1"
    State.deploy_state = {
        active_deployer = first,
        sub_phase = "staging",
        staged = { player1 = {}, player2 = {} },
        done = { player1 = false, player2 = false },
        -- D7's once-per-deploy-phase swap ledger: per owner, a set of
        -- Phases._swap_ledger_key values (the attachment's bound card GUID, or
        -- "name:<card name>" when it has none). Declared here so the shape is
        -- visible; the _swap_ledger helper below creates it lazily too, because
        -- specs and older saves build deploy_state without it.
        swapped = { player1 = {}, player2 = {} },
    }
    State.active_player = first
    Phases._prompt_deploy_stage(first)
end

---Prompt the active player to stage another card (or finish staging / pass).
---Even when nothing is deployable (e.g. 0 echo at round 1 start, or no
---affordable units in hand) the prompt is still shown so the player stays
---in control — auto-cascading was confusing during round 1 startup.
---@param pk string
function Phases._prompt_deploy_stage(pk)
    _note_prompt_raised("deploy_select")
    if not Bridge then
        return
    end
    local deployable = Bridge.get_deployable_cards(pk)
    local staged = (State.deploy_state and State.deploy_state.staged[pk]) or {}
    State.set_pending_decision({
        type = "deploy_select",
        player_key = pk,
        context = { deployable = deployable, staged = staged, sub_phase = "staging" },
        callback = function(choice)
            if choice == "pass" then
                -- Phase 2H-45: pass on staging still routes through item
                -- equip — items can be equipped onto existing battlefield
                -- units without staging new ones. Done Equipping ends the
                -- turn.
                Phases._prompt_deploy_equip(pk)
            elseif choice == "done_staging" then
                Phases._deploy_done_staging(pk)
            elseif type(choice) == "table" and choice.card_name then
                Phases._deploy_stage_execute(pk, choice.card_name, choice.position, choice.card_obj)
            else
                -- G1 fall-through, same class as the two confirmed-live freezes.
                -- Re-raise the SAME prompt: _prompt_deploy_stage re-reads the
                -- deployable list from Bridge, and every rejection path in
                -- _deploy_stage_execute already returns here.
                if _unrecognised_answer("deploy_select", choice) then
                    Phases._prompt_deploy_stage(pk)
                end
            end
        end,
    })
end

---Confirm a single staged card for the active player.
---@param pk string
---@param card_name string
---@param position table|nil Drop position (informational; staged cards do not occupy battlefield)
---@param card_obj userdata|nil Physical TTS card object
function Phases._deploy_stage_execute(pk, card_name, position, card_obj)
    local result = Bridge.stage_unit(pk, card_name, card_obj, position)
    if not result.valid then
        if printToAll then
            printToAll("Stage failed: " .. (result.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
        end
        Phases._prompt_deploy_stage(pk)
        return
    end
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
    -- Re-prompt the SAME player; they may stage more cards or finish staging.
    Phases._prompt_deploy_stage(pk)
end

---Player finished staging; transition to model placement, or jump straight
---to item equip (Phase 2H-45) if nothing was staged. Items are equippable
---without deploying new units — round 2+ players often have battlefield
---units from prior rounds and want to equip them without staging anything
---new. The equip step's Done Equipping button hands off to the next player.
---@param pk string
function Phases._deploy_done_staging(pk)
    if not State.deploy_state then
        return
    end
    local staged = State.deploy_state.staged[pk] or {}
    if #staged == 0 then
        Phases._prompt_deploy_equip(pk)
        return
    end
    State.deploy_state.sub_phase = "placing"
    Phases._prompt_deploy_place(pk)
end

---Prompt the active player to place a model standee for one of their staged cards.
---When the staged list is empty, hands off to the item-equip sub-phase
---(Phase 2H-45) rather than directly closing out the player's deploy turn.
---@param pk string
function Phases._prompt_deploy_place(pk)
    _note_prompt_raised("deploy_place")
    if not State.deploy_state then
        return
    end
    local staged = State.deploy_state.staged[pk] or {}
    if #staged == 0 then
        Phases._prompt_deploy_equip(pk)
        return
    end
    -- From round 2, visualize every eligible reinforcement anchor so the
    -- player sees where they can drop off an existing ally. Round 1 only
    -- allows zone-arc deployment so the rings would be misleading; the
    -- show_ helper gates on State.round itself.
    if Bridge and Bridge.show_reinforcement_anchors then
        Bridge.show_reinforcement_anchors(pk)
    end
    State.set_pending_decision({
        type = "deploy_place",
        player_key = pk,
        context = { staged = staged, sub_phase = "placing" },
        callback = function(choice)
            if choice == "done" then
                -- Force-finish placement. S103: any unplaced staged card is
                -- unstaged (back to the hand / Seeker zone, echo refunded) -- it
                -- used to stay paid-for but invisible.
                -- S292 (ring F22): then the item-equip step, as the staging
                -- "pass" and the last placement already reach it
                -- (docs/architecture/game_sequence.md steps 21-23; rules 4.2:
                -- "That player deploys ALL their units and items"). It used to
                -- end the seat's deploy here, so items in hand could not be
                -- played on the units already placed. The equip step still
                -- hands off by itself when nothing can be equipped or swapped.
                local unplaced = State.deploy_state and State.deploy_state.staged and State.deploy_state.staged[pk]
                if type(unplaced) == "table" and Bridge and Bridge.unstage_unit then
                    while #unplaced > 0 do
                        if not Bridge.unstage_unit(pk, 1) then
                            break
                        end
                    end
                end
                Phases._prompt_deploy_equip(pk)
            elseif type(choice) == "table" and choice.staged_idx then
                Phases._deploy_place_execute(pk, choice.staged_idx, choice.position, choice.standee_obj)
            else
                -- G1 fall-through. NOT _deploy_player_done: a bad answer must
                -- never force-finish placement, which would leave the staged
                -- cards paid-for and invisible. Re-raise instead — and when the
                -- staged list really is empty _prompt_deploy_place hands on to
                -- the equip sub-phase, so this cannot spin.
                if _unrecognised_answer("deploy_place", choice) then
                    Phases._prompt_deploy_place(pk)
                end
            end
        end,
    })
end

---Place one staged unit on the battlefield.
---@param pk string
---@param idx integer Index into State.deploy_state.staged[pk]
---@param position table {x, y, z}
---@param standee_obj userdata|nil Physical model object dropped by the player
function Phases._deploy_place_execute(pk, idx, position, standee_obj)
    local result = Bridge.place_unit(pk, idx, position, standee_obj)
    if not result.valid then
        if printToAll then
            printToAll("Place failed: " .. (result.reason or "unknown"), { r = 1, g = 0.4, b = 0.4 })
        end
        Phases._prompt_deploy_place(pk)
        return
    end
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
    Phases._prompt_deploy_place(pk)
end

-- =========================================================
-- Deploy item-equip sub-phase (Phase 2H-45)
-- =========================================================

---Skill lookup shared by every equip / swap helper below: EffectRegistry when
---the live engine has registered the unit, otherwise the raw `unit.skills`
---list (the seed / spec path, where the registry isn't populated).
---@param uid string
---@param unit table
---@param name string
---@return boolean
local function _equip_has_skill(uid, unit, name)
    if EffectRegistry and EffectRegistry.has_skill then
        if EffectRegistry.has_skill(uid, name) then
            return true
        end
    end
    -- S222: a unit under Lobotomy has no ability (Clumsy, Man-at-Arms) -- not
    -- even the raw list's.
    if EffectRegistry and EffectRegistry.abilities_lost and EffectRegistry.abilities_lost(uid) then
        return false
    end
    for _, s in ipairs((unit and unit.skills) or {}) do
        if type(s) == "table" and s.name == name then
            return true
        elseif s == name then
            return true
        end
    end
    return false
end

---Split an attachment list into occupied item / relic slots, counted exactly
---the way EffectRegistry.equip_attachment counts them (effects/registry.lua:627):
---card_type "relic" fills the relic slot, everything else — including a card
---with no CARD_DB entry at all — fills an item slot.
---@param list string[]|nil
---@return integer item_count, integer relic_count
local function _slot_counts(list)
    local items, relics = 0, 0
    for _, att_name in ipairs(list or {}) do
        local att = CARD_DB and CARD_DB[att_name]
        if att and att.card_type == "relic" then
            relics = relics + 1
        else
            items = items + 1
        end
    end
    return items, relics
end

---A unit's attachment caps. Man-at-Arms raises the ITEM cap only; the relic
---cap is 1 for everyone (effects/registry.lua:641).
---
---Clumsy is deliberately NOT folded in here even though a Clumsy unit can hold
---nothing: the callers check it explicitly, and collapsing it into the caps
---would make those explicit checks deletable with the suite still green.
---@param uid string
---@param unit table
---@return integer max_items, integer max_relics
local function _slot_caps(uid, unit)
    if _equip_has_skill(uid, unit, "Man-at-Arms") then
        return 2, 1
    end
    return 1, 1
end

---Is there room for `item_name` on `unit`, measuring `list` as its attachment
---set (defaults to the live one)?
---
---The item and relic caps are SEPARATE. The previous version of this check
---counted relics into `relic_count` and then discarded it (`local _ =
---relic_count`), so it compared a relic against the ITEM cap: it offered a
---second relic to a unit that already had one (rejected downstream —
---"target offered, then rejected") and refused a relic to a unit holding one
---item, which is a legal 1-item + 1-relic loadout. The swap path added below
---does not route through the downstream check at all, so this has to be right
---here.
---@param uid string
---@param unit table
---@param item_name string
---@param list string[]|nil
---@return boolean
local function _has_slot_for(uid, unit, item_name, list)
    local card = CARD_DB and CARD_DB[item_name]
    local card_type = (card and card.card_type) or "attachment"
    local items, relics = _slot_counts(list or unit.attachments)
    local max_items, max_relics = _slot_caps(uid, unit)
    if card_type == "relic" then
        return relics < max_relics
    end
    return items < max_items
end

---Compute equippable own-side targets for the given attachment.
---Filter: owner = pk, engagement (see below), no Clumsy, slot not full.
---Mirrors the slot/Clumsy checks in EffectRegistry.equip_attachment.
---
---**No rank filter.** Per game_rules.md §4.2 ("Playing an item"), the
---deploy-phase equip flow has no rank restriction — a basic unit can
---equip an elite item. The rank check is unique to Reforge's skill
---text and lives in Phases._get_reforge_targets / the Reforge resolver
---(lua/effects/skills.lua:967). Earlier versions copied Reforge's rule
---into this helper by mistake (live-TTS report 2026-05-21: Cabra Mauler
---basic-rank, Feral Gauntlets elite-rank rejected during deploy).
---
---**D6 — the engagement filter is conditional.** The FAQ (game_rules.md:138)
---reads: "A unit deployed engaged with an enemy CAN have attachments played on
---it during staging." So the predicate is (deployed this phase) OR (not
---engaged) — NOT "drop the engagement filter". The very next FAQ line forbids
---that same unit from SWAPPING, which is why Phases._get_swap_partners keeps
---the strict test.
---
---`opts.deploy_phase` is OPT-IN and only Phases._prompt_deploy_equip_target may
---pass it. Phases._get_reforge_targets is built on this helper and runs during
---the ACTION phase, where `deployed_this_round` is still true for anything
---deployed that round — an unconditional relaxation would silently let Reforge
---equip engaged units.
---
---⚠️ Engagement.is_engaged reads a CACHE (Engagement._engaged_pairs) that only
---Engagement.update() rebuilds. Callers that run after models have moved must
---refresh it first or this filter measures a stale board; the deploy sub-phase
---does that in Phases._prompt_deploy_equip.
---
---**S56 / CA-38 (G24): a DEAD item has NO legal bearer.** A card whose every
---printed skill has no engine code returns `{}` however many units have a free
---slot, with the reason as a second return -- this list is the bot's legal set,
---and a legal, non-empty list for a card the engine cannot honour is a lie. A
---partial card (some skills real) is not dead and lists every ordinary bearer.
---@param pk string
---@param item_name string Attachment card name from CARD_DB
---@param opts table|nil { deploy_phase = boolean } — deploy-phase caller only
---@return table[] Array of {unit_id, card_name, attack_type = "equip"}
---@return string|nil reason why the list is empty, when the ITEM is the reason
function Phases._get_equip_targets(pk, item_name, opts)
    local out = {}
    local rows, reason = Phases.equip_targets_verdict(pk, item_name, opts)
    for _, row in ipairs(rows) do
        if row.status == "ok" then
            table.insert(out, { unit_id = row.unit_id, card_name = row.card_name, attack_type = "equip" })
        end
    end
    return out, reason
end

---The attachments on `list` that fill the slot `item_name` needs (the relic
---slot for a relic, the item slot otherwise), named for "already carries".
---Split exactly the way _slot_counts splits them.
---@param item_name string
---@param list string[]|nil
---@return string
local function _slot_holder_names(item_name, list)
    local card = CARD_DB and CARD_DB[item_name]
    local want_relic = ((card and card.card_type) or "attachment") == "relic"
    local names = {}
    for _, att_name in ipairs(list or {}) do
        local att = CARD_DB and CARD_DB[att_name]
        local is_relic = (att and att.card_type == "relic") and true or false
        if is_relic == want_relic then
            names[#names + 1] = tostring(att_name)
        end
    end
    if #names == 0 then
        return "as much as it can hold"
    end
    return table.concat(names, " and ")
end

---The enemy `uid` is engaged with (the first, by id) and its card name, or nil.
---@param uid string
---@return string|nil blocker_id
---@return string|nil name
local function _equip_engaged_blocker(uid)
    if not (Engagement and Engagement.get_engaged_enemies) then
        return nil, nil
    end
    local ok, list = pcall(Engagement.get_engaged_enemies, uid)
    if not ok or type(list) ~= "table" or list[1] == nil then
        return nil, nil
    end
    local enemy = State.units and State.units[list[1]]
    return list[1], tostring((enemy and enemy.card_name) or list[1])
end
---S241: the same lookup for the other bearer pickers (Call to Arms' ally slot,
---the relic claim) -- the enemy a reason click outlines.
Phases.equip_engaged_blocker = _equip_engaged_blocker

---S240 (equip aid, owner 2026-12-13): every own unit on the battlefield as a
---row for the bearer picker -- `status` "ok" (Phases._get_equip_targets lists
---it) or "blocked" with a plain `reason` the seat reads: "engaged with <enemy>"
---(`blocker_id` = that enemy), "Clumsy", "already carries <item or relic>".
---The checks are _get_equip_targets' own (that function is built on this one),
---in its order, so the "ok" rows are exactly the list it has always returned.
---A dead item returns no rows and the reason, as _get_equip_targets does.
---@param pk string
---@param item_name string
---@param opts table|nil { deploy_phase = boolean } -- see _get_equip_targets
---@return table[] rows {unit_id, card_name, status, reason?, blocker_id?}
---@return string|nil reason why there are no rows, when the ITEM is the reason
function Phases.equip_targets_verdict(pk, item_name, opts)
    local rows = {}
    local item_card = CARD_DB and CARD_DB[item_name]
    if not item_card then
        return rows
    end
    if _dead_attachment(item_name) then
        return rows, UNIMPLEMENTED_REASON
    end
    local deploy_phase = (opts and opts.deploy_phase) == true

    for uid, unit in pairs(State.units) do
        if unit.owner == pk then
            -- Engagement filter (D6)
            local engaged = false
            if Engagement and Engagement.is_engaged then
                engaged = Engagement.is_engaged(uid) and true or false
            end
            local engagement_ok = (not engaged) or (deploy_phase and unit.deployed_this_round == true)
            local row = { unit_id = uid, card_name = unit.card_name, status = "ok" }
            if not engagement_ok then
                local blocker_id, blocker_name = _equip_engaged_blocker(uid)
                row.status = "blocked"
                row.reason = "engaged with " .. (blocker_name or "an enemy")
                row.blocker_id = blocker_id
            elseif _equip_has_skill(uid, unit, "Clumsy") then
                row.status = "blocked"
                row.reason = "Clumsy"
            elseif not _has_slot_for(uid, unit, item_name) then
                row.status = "blocked"
                row.reason = "already carries " .. _slot_holder_names(item_name, unit.attachments)
            end
            table.insert(rows, row)
        end
    end
    return rows
end

---S240: the rows a bearer picker shows -- every verdict row, its status taken
---from the list the picker actually offers (`valid`: a unit on it is "ok", any
---other is "blocked" with the verdict's reason). Built from `valid` so the
---Target buttons and the click's own check never disagree.
---@param valid table[] the offered list ({unit_id, ...})
---@param verdict table[] Phases.equip_targets_verdict / reforge_targets_verdict rows
---@return table[] rows {unit_id, card_name, status, reason?, blocker_id?}
function Phases.equip_aid_rows(valid, verdict)
    local offered = {}
    for _, e in ipairs(valid or {}) do
        if type(e) == "table" and e.unit_id ~= nil then
            offered[e.unit_id] = true
        end
    end
    local rows = {}
    local seen = {}
    for _, e in ipairs(valid or {}) do
        if type(e) == "table" and e.unit_id ~= nil and not seen[e.unit_id] then
            seen[e.unit_id] = true
            rows[#rows + 1] = { unit_id = e.unit_id, card_name = e.card_name, status = "ok" }
        end
    end
    for _, r in ipairs(verdict or {}) do
        if type(r) == "table" and r.unit_id ~= nil and not seen[r.unit_id] and not offered[r.unit_id] then
            seen[r.unit_id] = true
            rows[#rows + 1] = {
                unit_id = r.unit_id,
                card_name = r.card_name,
                status = "blocked",
                reason = r.reason or "cannot take it",
                blocker_id = r.blocker_id,
            }
        end
    end
    return rows
end

-- =========================================================
-- Deploy-phase attachment swap (D7, game_rules.md:141-142)
--
-- "During deploy phase, any two unengaged allies you own, within 1" of each
-- other, may swap attachments. Each attachment may only be swapped once per
-- deploy phase. Units must respect attachment limits (1 item, 1 relic)."
--
-- S234: modelled at ATTACHMENT granularity (it was unit granularity, which
-- moved the whole still-swappable set of both units and so refused Auric
-- Evenhand's every pair and moved an item the player meant to keep). One move
-- is ONE attachment of the source unit, and either
--   * a hand-over: the partner has room for it under its caps, or
--   * an exchange: the partner gives back one still-swappable attachment of the
--     SAME kind (item for item, relic for relic) that fits the source's caps.
-- The flow: source unit (deploy_swap_source) -> which attachment (an
-- `ability_choice`, skipped when one) -> partner (deploy_swap_target) -> hand
-- over or exchange for which (an `ability_choice`, skipped when one). Every
-- moved card is spent in the once-per-phase ledger.
-- =========================================================

---Per-deploy-phase "each attachment may only be swapped once" ledger.
---
---Lives on State.deploy_state, which is already deep-copied by State.serialize
---(state.lua:1015) and already nilled the moment both players finish
---(_deploy_player_done) — so there is no new reset site and no new clearing
---code to forget.
---
---Keyed per OWNER by Phases._swap_ledger_key — the attachment's bound card
---GUID when it has one, `"name:<card name>"` when it does not. See there for
---why the approximation this used to carry is now only the fallback.
---
---🔴 S27 C5 — MIGRATES A PRE-S27 LEDGER, in place, on first read. `swapped` is
---a bare `deep_copy` in State.serialize with no field defaulting anywhere, and
---it survives a save/load taken mid-deploy — which is ordinary, since the
---sub-phase is a sequence of decisions and the table is only nilled once BOTH
---players finish. A game saved by the previous build reloads carrying
---`swapped.player1["Great Shield"] = true`, `_swap_key` now asks for
---`"name:Great Shield"`, the lookup misses, and the engine silently hands out a
---SECOND free swap of an attachment the rules allow to move once per deploy
---phase (game_rules.md:142). Nothing prints and nothing refuses.
---
---Re-keyed on CARD_DB membership, NOT on "does getObjectFromGUID resolve it".
---A bare card name and a 6-character TTS GUID share one namespace, so something
---has to tell them apart, and object liveness is the wrong test in exactly the
---situation this exists for: objects respawn asynchronously after a load, so a
---legitimately bound card that has not appeared yet reads as dead and its key
---would be rewritten to `"name:<guid>"` — refunding the very swap this is here
---to stop. CARD_DB membership needs no table at all and is decidable now: every
---key a pre-S27 build could write came off `unit.attachments`, and everything
---in there was equipped from a CARD_DB entry. A name that is NOT in CARD_DB is
---left alone, which is the un-migrated behaviour and no worse than today.
---
---Idempotent, and free once settled: a migrated key carries the `"name:"`
---prefix and a GUID is not a CARD_DB key, so a settled ledger walks and
---rewrites nothing. Deliberately inline rather than a file-scope helper —
---every module in `lua/` concatenates into one TTS chunk and shares one local
---budget.
---@param pk string
---@return table<string, boolean>
local function _swap_ledger(pk)
    if not State.deploy_state then
        return {}
    end
    State.deploy_state.swapped = State.deploy_state.swapped or {}
    local ledger = State.deploy_state.swapped[pk] or {}
    State.deploy_state.swapped[pk] = ledger

    local legacy = nil
    for key in pairs(ledger) do
        if type(key) == "string" and key:sub(1, 5) ~= "name:" then
            if type(CARD_DB) == "table" and type(CARD_DB[key]) == "table" then
                legacy = legacy or {}
                table.insert(legacy, key)
            end
        end
    end
    -- Rewritten AFTER the walk: assigning a NEW key into a table that `pairs`
    -- is traversing is undefined behaviour in Lua 5.2 (manual §3.3.5 / next()).
    if legacy then
        for _, key in ipairs(legacy) do
            local spent = ledger[key]
            ledger[key] = nil
            ledger["name:" .. key] = spent
        end
    end
    return ledger
end

---The once-per-phase ledger key for one attachment, from the pieces the caller
---already holds.
---
---S27 B4. This ledger used to be keyed on the bare card NAME, and the comment
---above it recorded the consequence as a deliberate approximation: owning two
---copies of one item locked BOTH the moment either one moved, because
---`unit.attachments` was a plain string[] with nothing to tell two copies
---apart. A bound attachment now carries its physical card's GUID, so the two
---copies ARE distinguishable and only the card that actually moved is spent.
---
---The `"name:"` prefix is load-bearing, not tidiness. A TTS GUID is a bare
---6-character string, so an unprefixed card name shares a namespace with one;
---a collision would silently forbid a LEGAL swap, which is the one failure mode
---this ledger is allowed to have and still the one nobody would diagnose.
---Unbound attachments therefore keep exactly the pre-S27 per-name behaviour,
---under a key no GUID can be mistaken for.
---@param guid string|nil GUID bound to the attachment; nil or "" when unbound
---@param name string Card name
---@return string
local function _swap_key(guid, name)
    if type(guid) == "string" and guid ~= "" then
        return guid
    end
    return "name:" .. tostring(name)
end

---The ledger key for `unit.attachments[index]`.
---
---Public because the key is no longer something a reader can construct by
---hand: lua/test_harness.lua's in-TTS D7 scenarios assert on the ledger and
---cannot see phases.lua's file-locals, and a hard-coded `swapped[pk]["Foo"]`
---is now right only for an UNBOUND attachment.
---@param unit table|string unit table, or a unit_id
---@param index number 1-based index into unit.attachments
---@return string|nil nil when there is no attachment at that index
function Phases._swap_ledger_key(unit, index)
    if type(unit) == "string" then
        unit = State.units[unit]
    end
    if type(unit) ~= "table" or type(index) ~= "number" then
        return nil
    end
    local name = unit.attachments and unit.attachments[index]
    if type(name) ~= "string" then
        return nil
    end
    -- Through the accessor, never off `unit.attachment_guids` directly: the
    -- accessor is what maps registry's "" sentinel to nil and tolerates the
    -- field being absent altogether (a save written before S27).
    local guid = nil
    if EffectRegistry and EffectRegistry.attachment_guid then
        guid = EffectRegistry.attachment_guid(unit, index)
    end
    return _swap_key(guid, name)
end

---The attachments on `unit` that may still move this deploy phase, one row per
---POSITION: `{ index = i, name = <card> }`.
---
---S234: per index, and no longer widened to the whole name on the unit. The
---widening existed because the executor could only ask
---EffectRegistry.unequip_attachment for a NAME (first match), so of two copies
---on one unit with one spent it would have moved the spent one. Every move now
---names its position and the executor removes it with
---EffectRegistry.unequip_attachment_at, so two BOUND copies on one unit are as
---independent as two copies on two units. Two UNBOUND copies still share their
---`"name:<card>"` key, so spending one spends both -- the key, not this
---function, decides that.
---@param pk string
---@param unit table
---@return table[] { index: integer, name: string }
local function _swap_eligible_at(pk, unit)
    local ledger = _swap_ledger(pk)
    local out = {}
    for i, name in ipairs(unit.attachments or {}) do
        if not ledger[Phases._swap_ledger_key(unit, i)] then
            table.insert(out, { index = i, name = name })
        end
    end
    return out
end

---`unit`'s attachment list with the entry at `index` taken out (a copy).
---@param unit table
---@param index integer|nil
---@return string[]
local function _list_without(unit, index)
    local kept = {}
    for i, n in ipairs(unit.attachments or {}) do
        if i ~= index then
            table.insert(kept, n)
        end
    end
    return kept
end

---@param uid string
---@return boolean
local function _swap_engaged(uid)
    if Engagement and Engagement.is_engaged then
        return Engagement.is_engaged(uid) and true or false
    end
    return false
end

---The PAIR half of D7, without the caps: both units `pk`'s own and distinct,
---neither engaged (STRICT -- D6 lets a unit deployed engaged RECEIVE an
---attachment, game_rules.md:139 forbids that same unit from SWAPPING one), and
---neither Clumsy, and within 1".
---
---1" is measured rim-to-rim (G6), never raw Movement.distance. S121: DISTANCE
---ONLY (Movement.is_within_distance) -- a deploy-phase swap is not "a spell,
---action, ability, or effect" (July 2026 RB p11), and the July swap wording
---was not available to check for "nearby"; listed as an open question.
---@param pk string
---@param a_id string
---@param b_id string
---@return boolean
local function _swap_pair_ok(pk, a_id, b_id)
    local a = State.units[a_id]
    local b = State.units[b_id]
    if not a or not b or a_id == b_id or a.owner ~= pk or b.owner ~= pk then
        return false
    end
    if _swap_engaged(a_id) or _swap_engaged(b_id) then
        return false
    end
    if _equip_has_skill(a_id, a, "Clumsy") or _equip_has_skill(b_id, b, "Clumsy") then
        return false
    end
    if not (Movement and Movement.is_within) then
        return false
    end
    return (Movement.is_within_distance or Movement.is_within)(a_id, b_id, 1) and true or false
end

---The source of every `ability_choice` the swap flow raises (the attachment
---pick and the hand-over / exchange pick). A module field, not a local: the
---build's shared top-level local budget.
Phases.SWAP_CHOICE_SOURCE = "Swap attachments"

---Every legal move of ONE attachment of A (`give` = `{ index, name }`, which
---the caller has already found still swappable) to B, judged on CAPS and the
---ledger only -- the pair test (_swap_pair_ok) is the caller's. In the order
---the prompts list them: the hand-over first (B has room under its caps), then
---one exchange per still-swappable attachment of B of the SAME kind whose
---return fits A's caps once `give` has left.
---
---A same-kind exchange leaves both units' counts as they were, so it is legal
---whenever both units are inside their caps to begin with; the caps are still
---measured rather than assumed, because a half-applied swap is worse than a
---refused one and this is checked BEFORE anything is unequipped.
---@param pk string
---@param a_id string
---@param a_unit table
---@param give table { index, name }
---@param b_id string
---@param b_unit table
---@return table[] moves { give, give_name, take?, take_name? }
function Phases._swap_moves_for(pk, a_id, a_unit, give, b_id, b_unit)
    local out = {}
    if _has_slot_for(b_id, b_unit, give.name) then
        table.insert(out, { give = give.index, give_name = give.name })
    end
    local function relic(name)
        local c = CARD_DB and CARD_DB[name]
        return (c and c.card_type == "relic") and true or false
    end
    local give_relic = relic(give.name)
    local a_rest = _list_without(a_unit, give.index)
    for _, take in ipairs(_swap_eligible_at(pk, b_unit)) do
        if
            relic(take.name) == give_relic
            and _has_slot_for(a_id, a_unit, take.name, a_rest)
            and _has_slot_for(b_id, b_unit, give.name, _list_without(b_unit, take.index))
        then
            table.insert(out, { give = give.index, give_name = give.name, take = take.index, take_name = take.name })
        end
    end
    return out
end

---Every legal move from `a_id` to `b_id` right now: the pair test, then
---Phases._swap_moves_for for the attachment at `give_index` (every
---still-swappable attachment of A when nil, in index order).
---@param pk string
---@param a_id string
---@param give_index integer|nil
---@param b_id string
---@return table[] moves { give, give_name, take?, take_name? }
function Phases._get_swap_options(pk, a_id, give_index, b_id)
    local out = {}
    if not _swap_pair_ok(pk, a_id, b_id) then
        return out
    end
    local a_unit = State.units[a_id]
    local b_unit = State.units[b_id]
    for _, g in ipairs(_swap_eligible_at(pk, a_unit)) do
        if give_index == nil or g.index == give_index then
            for _, m in ipairs(Phases._swap_moves_for(pk, a_id, a_unit, g, b_id, b_unit)) do
                table.insert(out, m)
            end
        end
    end
    return out
end

---Every ally that may legally take part in a move of `source_id`'s attachment
---at `give_index` (any still-swappable attachment of the source when nil):
---the pair test (own, unengaged on BOTH sides, not Clumsy, within 1"
---rim-to-rim -- _swap_pair_ok) AND at least one move (a hand-over it has room
---for, or a same-kind exchange -- Phases._swap_moves_for). A partner with
---neither is not a partner for that attachment.
---@param pk string
---@param source_id string
---@param give_index integer|nil
---@return table[] Array of {unit_id, card_name, attack_type = "swap"}
function Phases._get_swap_partners(pk, source_id, give_index)
    return Phases._swap_ok_list(Phases.swap_partners_verdict(pk, source_id, give_index))
end

---S241: a swap verdict's "ok" rows as the painted list, in the verdict's
---(sorted) order: {unit_id, card_name, attack_type = "swap"}.
---@param rows table[]
---@return table[]
function Phases._swap_ok_list(rows)
    local out = {}
    for _, row in ipairs(rows) do
        if row.status == "ok" then
            table.insert(out, { unit_id = row.unit_id, card_name = row.card_name, attack_type = "swap" })
        end
    end
    return out
end

---S241: own unit ids but `skip`, sorted (the swap lists' order).
---@param pk string
---@param skip string|nil
---@return string[]
function Phases._swap_own_ids(pk, skip)
    local ids = {}
    for uid, unit in pairs(State.units) do
        if unit.owner == pk and uid ~= skip then
            table.insert(ids, uid)
        end
    end
    table.sort(ids)
    return ids
end

---S241 (equip aid): every own unit but the source as a row for the swap
---PARTNER picker -- "ok" (Phases._get_swap_partners lists it; that function is
---built on this one) or "blocked" with the reason, in the pair test's order
---(_swap_pair_ok): "engaged with <enemy>" (`blocker_id`), "Clumsy",
---'more than 1" from <source>', then no move (Phases._swap_moves_for):
---"already carries <names> and has nothing of the same kind it may still swap".
---An "ok" row is exactly a unit with a legal move (Phases._get_swap_options),
---which is the list this picker has always offered. No rows when the source
---itself cannot swap (not own, engaged, Clumsy), as before.
---@param pk string
---@param source_id string
---@param give_index integer|nil
---@return table[] rows {unit_id, card_name, status, reason?, blocker_id?}
function Phases.swap_partners_verdict(pk, source_id, give_index)
    local a_unit = State.units[source_id]
    if not a_unit or a_unit.owner ~= pk then
        return {}
    end
    if _swap_engaged(source_id) or _equip_has_skill(source_id, a_unit, "Clumsy") then
        return {}
    end
    local source_name = tostring(a_unit.card_name or source_id)
    local give_name = give_index and a_unit.attachments and a_unit.attachments[give_index] or nil
    local rows = {}
    for _, uid in ipairs(Phases._swap_own_ids(pk, source_id)) do
        local unit = State.units[uid]
        local row = { unit_id = uid, card_name = unit.card_name, status = "ok" }
        if _swap_engaged(uid) then
            local blocker_id, blocker_name = _equip_engaged_blocker(uid)
            row.status = "blocked"
            row.reason = "engaged with " .. (blocker_name or "an enemy")
            row.blocker_id = blocker_id
        elseif _equip_has_skill(uid, unit, "Clumsy") then
            row.status = "blocked"
            row.reason = "Clumsy"
        elseif
            not (
                Movement
                and Movement.is_within
                and (Movement.is_within_distance or Movement.is_within)(source_id, uid, 1)
            )
        then
            row.status = "blocked"
            row.reason = 'more than 1" from ' .. source_name
        elseif #Phases._get_swap_options(pk, source_id, give_index, uid) == 0 then
            row.status = "blocked"
            if give_name then
                row.reason = "already carries "
                    .. _slot_holder_names(give_name, unit.attachments)
                    .. " and has nothing of the same kind it may still swap"
            else
                row.reason = "has no room for anything " .. source_name .. " may still swap"
            end
        end
        table.insert(rows, row)
    end
    return rows
end

---The attachments of `source_id` that have at least one legal move right now,
---in list order: `{ index, name, kind = "item" | "relic" }`. The rows the
---"which attachment" choice is built from.
---@param pk string
---@param source_id string
---@return table[]
function Phases._get_swap_attachments(pk, source_id)
    local out = {}
    local a_unit = State.units[source_id]
    if not a_unit or a_unit.owner ~= pk then
        return out
    end
    for _, g in ipairs(_swap_eligible_at(pk, a_unit)) do
        if #Phases._get_swap_partners(pk, source_id, g.index) > 0 then
            local c = CARD_DB and CARD_DB[g.name]
            local kind = (c and c.card_type == "relic") and "relic" or "item"
            table.insert(out, { index = g.index, name = g.name, kind = kind })
        end
    end
    return out
end

---Own units that can open a swap: at least one still-swappable attachment
---with a legal move. The SOURCE is the giver; an exchange is reached from
---either side, a hand-over only from the side that has something to give.
---@param pk string
---@return table[] Array of {unit_id, card_name, attack_type = "swap"}
function Phases._get_swap_sources(pk)
    return Phases._swap_ok_list(Phases.swap_sources_verdict(pk))
end

---S241 (equip aid): every own unit as a row for the swap SOURCE picker -- "ok"
---(Phases._get_swap_sources lists it; that function is built on this one) or
---"blocked" with the reason: "carries no attachment", "already swapped <names>
---this deploy phase" (the ledger), "engaged with <enemy>" (`blocker_id`),
---"Clumsy", then why no partner exists: 'no ally within 1"', 'every ally
---within 1" is engaged or Clumsy', 'no ally within 1" has room for <names>, or
---one of the same kind it may still swap'. An "ok" row is exactly a unit with
---an attachment that has a legal move (Phases._get_swap_attachments), the list
---this picker has always offered. Sorted by unit id. S242: a unit that
---carries nothing also has `no_attachment = true` -- the human picker's aid
---leaves it out (Phases._prompt_deploy_swap_source); the verdict keeps it.
---@param pk string
---@return table[] rows {unit_id, card_name, status, reason?, blocker_id?, no_attachment?}
function Phases.swap_sources_verdict(pk)
    local rows = {}
    for _, uid in ipairs(Phases._swap_own_ids(pk, nil)) do
        local unit = State.units[uid]
        local row = { unit_id = uid, card_name = unit.card_name, status = "ok" }
        local atts = unit.attachments or {}
        local eligible = _swap_eligible_at(pk, unit)
        local function block(reason, blocker_id)
            row.status = "blocked"
            row.reason = reason
            row.blocker_id = blocker_id
        end
        if #atts == 0 then
            block("carries no attachment")
            row.no_attachment = true
        elseif #eligible == 0 then
            block("already swapped " .. table.concat(atts, " and ") .. " this deploy phase")
        elseif _swap_engaged(uid) then
            local blocker_id, blocker_name = _equip_engaged_blocker(uid)
            block("engaged with " .. (blocker_name or "an enemy"), blocker_id)
        elseif _equip_has_skill(uid, unit, "Clumsy") then
            block("Clumsy")
        elseif #Phases._get_swap_attachments(pk, uid) == 0 then
            local near, pair = false, false
            for other_id, other in pairs(State.units) do
                if
                    other_id ~= uid
                    and other.owner == pk
                    and Movement
                    and Movement.is_within
                    and (Movement.is_within_distance or Movement.is_within)(uid, other_id, 1)
                then
                    near = true
                    pair = pair or _swap_pair_ok(pk, uid, other_id)
                end
            end
            if not near then
                block('no ally within 1"')
            elseif not pair then
                block('every ally within 1" is engaged or Clumsy')
            else
                local names = {}
                for _, g in ipairs(eligible) do
                    table.insert(names, tostring(g.name))
                end
                block(
                    'no ally within 1" has room for '
                        .. table.concat(names, " and ")
                        .. ", or one of the same kind it may still swap"
                )
            end
        end
        table.insert(rows, row)
    end
    return rows
end

---Why `pk` cannot open an attachment swap right now, as a sentence to print.
---
---🔴 LIVE 2026-08-09. `context.can_swap` is captured when the panel is PAINTED
---and the board keeps moving underneath it: two allies drifted to 2.2" at the
---centres with a 0.591" base each side — 1.018" of rim, eighteen thousandths
---outside the 1" rule — so the Swap button still on screen had become a button
---for an illegal action. The click found no source and re-painted the SAME
---panel with `can_swap` false. The refusal was CORRECT and nothing here changes
---it; what was wrong was that the one catch-all sentence left the player to
---re-check all three D7 conditions themselves, and two of them ("already
---swapped this phase", "Clumsy") are not fixable by the walking that the third
---one implies.
---
---Only ever called when Phases._get_swap_sources came back empty, and built out
---of the same helpers Phases._get_swap_partners uses, so the explanation cannot
---drift away from the legality check it is explaining.
---
---⚠️ Names a condition ONLY when it accounts for EVERY unit that could have
---opened the swap. Mixed reasons fall back to the general sentence, because a
---half-true diagnosis is worse than the catch-all: the player fixes the named
---half and clicks straight back into the same refusal.
---@param pk string
---@return string
function Phases._swap_refusal_reason(pk)
    -- One opening for all six endings, so the player learns the phrase once
    -- and the amber line always reads the same way.
    local refused = "No attachment swap available — "

    ---Is any OTHER unit `pk` owns within `range` of `uid`? Rim-to-rim through
    ---Movement.is_within (G6) — the same measurement _get_swap_partners makes.
    ---Deliberately blind to whether that ally could actually take the handover:
    ---this answers "is anybody near", which is all the range sentence claims.
    ---@param uid string
    ---@param range number
    ---@return boolean
    local function ally_within(uid, range)
        if not (Movement and Movement.is_within) then
            return false
        end
        for other_id, other in pairs(State.units) do
            if
                other_id ~= uid
                and other.owner == pk
                and (Movement.is_within_distance or Movement.is_within)(uid, other_id, range)
            then
                return true
            end
        end
        return false
    end

    -- A "carrier" is a unit that still has something it may legally hand over.
    -- Anything the ledger has already spent is not one, which is what separates
    -- "you have nothing to swap" from "you have already swapped it".
    local carriers = {}
    local holds_any = false
    for uid, unit in pairs(State.units) do
        if unit.owner == pk then
            if #(unit.attachments or {}) > 0 then
                holds_any = true
            end
            if #_swap_eligible_at(pk, unit) > 0 then
                table.insert(carriers, uid)
            end
        end
    end

    if #carriers == 0 then
        if holds_any then
            return refused .. "every attachment you could swap has already been swapped this deploy phase."
        end
        return refused .. "none of your units is carrying an attachment."
    end

    ---Is the attachment CAP the only thing stopping `uid`? True when it has at
    ---least one neighbour that passes the whole PAIR test (_swap_pair_ok: own,
    ---unengaged, non-Clumsy, within 1") and not one that also offers a move
    ---(Phases._get_swap_options: a hand-over it has room for, or a same-kind
    ---exchange still free in the ledger).
    ---
    ---The one condition the four sentences above cannot express, and the one
    ---the catch-all describes WRONGLY: it tells a player looking at two
    ---unengaged allies half an inch apart to go and find two unengaged allies
    ---within 1". Built out of the same helpers _get_swap_partners uses, split
    ---into the pair half and the move half, so it cannot drift away from the
    ---check it explains.
    ---
    ---S234: at attachment granularity a same-kind exchange keeps both units'
    ---counts, so with nothing spent it is always legal -- this arm is reached
    ---only when every such neighbour is FULL for that kind and its same-kind
    ---attachments are spent (or it has none), and the sentence says exactly that.
    ---@param uid string
    ---@return boolean
    local function capped_only(uid)
        local found = false
        for other_id in pairs(State.units) do
            if _swap_pair_ok(pk, uid, other_id) then
                if #Phases._get_swap_options(pk, uid, nil, other_id) > 0 then
                    -- A fully legal partner. Unreachable while this is only
                    -- called on an empty _get_swap_sources, but if that ever
                    -- changes, blaming the caps here would be a flat lie.
                    return false
                end
                found = true
            end
        end
        return found
    end

    local engaged, clumsy, alone, capped = 0, 0, 0, 0
    for _, uid in ipairs(carriers) do
        local unit = State.units[uid]
        if _swap_engaged(uid) then
            engaged = engaged + 1
        elseif _equip_has_skill(uid, unit, "Clumsy") then
            clumsy = clumsy + 1
        elseif not ally_within(uid, 1) then
            alone = alone + 1
        elseif capped_only(uid) then
            capped = capped + 1
        end
    end

    if engaged == #carriers then
        return refused .. "every unit carrying one is engaged, and an engaged unit cannot swap."
    end
    if clumsy == #carriers then
        return refused .. "every unit carrying one is Clumsy, and a Clumsy unit cannot swap."
    end
    if alone == #carriers then
        return refused .. 'no ally is within 1" of a unit carrying a swappable attachment.'
    end
    if capped == #carriers then
        return refused
            .. 'the allies within 1" are at their attachment limit (1 item, 1 relic) for it, with nothing of the '
            .. "same kind free to exchange."
    end
    return refused .. 'needs two unengaged allies within 1" and something still swappable this phase.'
end

---Send the physical attachment card back to the player's hand zone. Used
---when a drop is rejected (insufficient echo, no valid targets, cancel).
---@param pk string
---@param card_obj userdata|nil
local function _return_attachment_to_hand(pk, card_obj)
    if not card_obj then
        return
    end
    if Bridge and Bridge.return_bid_card_to_hand then
        Bridge.return_bid_card_to_hand(pk, card_obj)
    end
end

---The deploy door's refusal of a dead attachment (S56 / CA-38, G24): the amber
---line, the card back
---to the hand, equip-select re-raised. Returns true when it refused (the caller
---returns), false when the card is fine. Shared by `_deploy_equip_drop` and
---`_deploy_equip_execute` so the two cannot drift.
---@param pk string
---@param item_name string
---@param card_obj userdata|nil
---@return boolean refused
local function _dead_attachment_refusal(pk, item_name, card_obj)
    if not _dead_attachment(item_name) then
        return false
    end
    -- S193 (R-H2): the card goes back to a hidden hand; the owner's line only.
    Phases._tell_seat(pk, "Cannot equip " .. tostring(item_name) .. ": " .. UNIMPLEMENTED_REASON, REFUSAL_AMBER)
    _return_attachment_to_hand(pk, card_obj)
    Phases._prompt_deploy_equip(pk)
    return true
end

---Open the item-equip prompt: the player may drop an attachment from their
---hand to equip a friendly unit, swap attachments between two allies (D7), or
---click Done Equipping to pass. When the player can do NONE of those there is
---no action to take — surfacing an empty prompt is dead UX, so skip straight
---to _deploy_player_done so the turn hands off.
---
---⚠️ The auto-skip used to test the hand alone. A swap needs no card in hand at
---all, so a player whose only legal deploy-phase play was a swap had their turn
---ended for them. It now tests both.
---
---🔴 `opts.after_action` suppresses the auto-skip. It is for a re-prompt raised
---from inside a sub-phase the player is already WORKING, where "you have nothing
---left to do" and "your turn is over, seat handed off" are not the same
---sentence. EVERY exit of the D7 swap flow passes it — the success tail of
---Phases._deploy_swap_execute, both picker cancels, and every refusal — and so
---does the unrecognised-answer branch below. It is not a style preference — it
---is the in-TTS failure of
---`s25ui.deploy_swap_exchange` (2026-08-08: expected `deploy_equip_select`, got
---`deploy_select`). A successful swap ledgers BOTH sides, so the very next
---`_get_swap_sources` is empty; with an empty hand the generic skip fired and
---handed the seat to the opponent in the same frame as the click.
---
---⚠️ This used to add "and the swap is the one deploy action whose PHYSICAL
---half the engine does not perform — the player drags the two cards across by
---hand". S27 B4 moves both cards, so that half of the argument is GONE. The
---half above is not, and it is the one the live failure was: a click that
---completes an action must not also end the turn the action was taken in.
---
---The equip path deliberately does NOT pass it, and the reason is no longer
---"one moves cards and the other does not" — both do now. It is that the equip
---is the COMMON path (an extra "Done Equipping" click on every deploy turn is a
---real cost), that a hand emptied by an equip is a hand the player can see is
---empty, and that `s25ui.deploy_equip_engaged` depends on the hand-off.
---Both halves of the asymmetry are pinned in spec/phases_spec.lua's D7 block.
---
---🔴 `opts.queue` (S43 / CA-50) raises this prompt through
---`State.enqueue_decision` instead of `State.set_pending_decision`, and
---suppresses the auto-skip while another prompt is still on screen. It is
---passed from EXACTLY ONE call site — `_deploy_equip_execute`'s success tail —
---and nowhere else. Why it is not the default for all ~20 callers: three of
---them (`_deploy_equip_drop`'s two refusals and
---`_prompt_deploy_equip_target`'s no-valid-targets arm) run from the OBJECT
---DROP path, where `deploy_equip_select` is still LIVE in the slot (main.lua
---dispatches on `State.pending_decision` and never resolves it), so they
---genuinely rely on the clobber. Queueing there would leave the stale panel on
---screen with an identical duplicate waiting behind it.
---
---What it fixes: a play that equips an item can raise a reaction prompt of its
---own (Hammerhaft's Heritage's "may draw"), and that prompt is promoted INLINE
---from inside `equip_attachment`. A plain re-prompt here then displaced it, the
---hand-off displaced it again for the OPPONENT's `deploy_select`, and the draw
---prompt only resurfaced (via `rescue_on_clobber`) after the opponent had
---answered — in hot-seat play that flips the seat mid-prompt, and online it
---blocks the opponent's placement behind a panel they cannot see. Both halves
---matter: queueing alone still hands the seat off when the equip emptied the
---hand, which is the same defect by the other road, so an unanswered prompt
---also means "this seat is not done".
---@param pk string
---@param opts table|nil `{ after_action = true }` to keep an otherwise empty prompt open;
---  `{ queue = true }` to raise through the decision queue (see above)
function Phases._prompt_deploy_equip(pk, opts)
    _note_prompt_raised("deploy_equip_select")
    if not State.deploy_state then
        return
    end
    State.deploy_state.sub_phase = "item_equip"
    -- Hide leftover reinforcement-anchor rings from the placing sub-phase;
    -- they're not relevant during item equip and would clutter the table.
    if Bridge and Bridge.hide_reinforcement_anchors then
        Bridge.hide_reinforcement_anchors()
    end

    -- D6. Engagement._engaged_pairs is a CACHE that only Engagement.update()
    -- rebuilds, and NOTHING in the deploy path called it — the same gap
    -- Phases.start_action_phase documents for the deploy → action transition.
    -- Models have just been placed, so without this refresh both the equip
    -- filter and the swap filter below read LAST round's board: a unit placed
    -- engaged this phase isn't in the pairs table at all (so it passed the old
    -- "not engaged" test by accident) and a unit engaged last round is excluded
    -- for reasons unrelated to where it now stands. This is the one entry point
    -- to the sub-phase, so one refresh here covers every branch under it.
    if Engagement and Engagement.update then
        Engagement.update()
    end

    -- Auto-skip when the player holds zero attachments AND has no swap.
    --
    -- Read through a closure rather than inline, because the QUEUED raise below
    -- has to read them a SECOND time: an entry that waits behind a draw prompt
    -- was built before the seat drew, and the card it draws can be an
    -- attachment. See the `revalidate` at the raise.
    ---@return boolean has_attachment, boolean can_swap
    local function compute_flags()
        local player = State.players[pk]
        local has = false
        if player and player.hand then
            for _, card_name in ipairs(player.hand) do
                local cd = CARD_DB and CARD_DB[card_name]
                -- S56 / CA-38 (G24): a DEAD attachment is not a play -- every
                -- drop of it ends in the refusal and this same panel again --
                -- so a hand holding only dead cards has nothing to do here and
                -- is handed off exactly as an empty hand is.
                if cd and cd.card_type == "attachment" and not _dead_attachment(card_name) then
                    has = true
                    break
                end
            end
        end
        return has, #Phases._get_swap_sources(pk) > 0
    end
    local has_attachment, can_swap = compute_flags()
    -- A prompt still on screen means this seat has an unanswered decision of
    -- its own, so it is not "done" — handing the seat to the opponent here is
    -- the same defect `opts.queue` exists to close, reached by the other road
    -- (the equip spent the last attachment in hand). Only ever true in queue
    -- mode: every other caller reaches this line with an empty slot.
    local queue = (opts and opts.queue) and true or false
    local prompt_live = queue and State.pending_decision ~= nil
    if not has_attachment and not can_swap and not (opts and opts.after_action) and not prompt_live then
        Phases._deploy_player_done(pk)
        return
    end

    local context = { sub_phase = "item_equip", can_swap = can_swap, has_attachment = has_attachment }
    ---@param choice any
    local function on_answer(choice)
        -- Test the FIELD, never the table (G4): the Swap button's
        -- DECISION_BTN_CHOICES slot is a `{ swap = true }` envelope.
        if type(choice) == "table" and choice.swap then
            Phases._prompt_deploy_swap_source(pk)
            return
        end
        if choice == "done" then
            Phases._deploy_player_done(pk)
            return
        end
        -- 🔴 CONFIRMED LIVE 2026-08-09: answering this with
        -- `{ card_name = "Ring of Vitality" }` fell off the end and froze
        -- the deploy phase — no prompt, empty queue, nothing printed,
        -- recovered only by calling Phases._prompt_deploy_equip by hand.
        --
        -- `after_action = true` is load-bearing, not decoration. A plain
        -- re-prompt re-runs the auto-skip, and for the player whose only
        -- remaining play was a swap that has since gone stale that would
        -- turn a bad ANSWER into a handed-off SEAT — the same one-frame
        -- turn loss the swap tail already carries this flag to avoid. A
        -- panel with nothing on it but "Done Equipping" is a fine outcome
        -- for an answer nobody recognised; ending the player's turn is not.
        if _unrecognised_answer("deploy_equip_select", choice) then
            Phases._prompt_deploy_equip(pk, { after_action = true })
        end
    end

    -- 🔴 BOTH RAISES SPELL THE PAYLOAD OUT, and the four duplicated lines are
    -- the price of that. `spec/s37_render_coverage_spec.lua`'s raise scan reads
    -- the `type = "..."` literal within six lines of a
    -- `State.set_pending_decision(` / `State.enqueue_decision(` call — hoisting
    -- the table into a local and passing the variable made `deploy_equip_select`
    -- read as a type nothing raises, and fence 3 ("every dispatch arm answers a
    -- type something actually raises") went red. The CONTEXT and the CALLBACK
    -- are shared locals, so there is no logic here in two places.
    if queue then
        -- Promotes INLINE when the slot is empty (State.enqueue_decision's
        -- synchronous-promotion contract, state.lua ~1282), so the ordinary
        -- deploy turn — no reaction prompt anywhere — is byte-for-byte what it
        -- was. Only when something IS pending does this become a queue insert,
        -- and the drain promotes it the moment that prompt resolves; nothing
        -- downstream of this call needs a chain-back, which is what makes the
        -- freeze hazard in that same doc block inapplicable here.
        State.enqueue_decision({
            type = "deploy_equip_select",
            player_key = pk,
            context = context,
            callback = on_answer,
            -- 🔴 RECOMPUTE BEFORE PROMOTION (S43 fix round 2). A queued entry
            -- froze `has_attachment` / `can_swap` at the moment of the equip —
            -- i.e. BEFORE the draw prompt it is waiting behind was answered. A
            -- seat that drew an attachment was then shown "No attachment in
            -- hand; click Done Equipping" over a hand holding one. The drain
            -- runs `revalidate` immediately before promotion and state.lua's
            -- contract says it may mutate `entry.context`, which is exactly
            -- what this is for.
            --
            -- 🔴 IT CANNOT REFUSE, AND THAT INCLUDES BY THROWING (fix round 3,
            -- B4). Returning false drops the entry, and this entry is the
            -- deploy flow's only way forward -- the seat would be left with no
            -- panel and no queue. The drain calls `revalidate` inside its own
            -- pcall and treats a throw as a refusal, so "never returns false"
            -- was only half a guarantee: `compute_flags` reads State.players,
            -- CARD_DB and `_get_swap_sources`, none of which this function
            -- owns. Wrapped, so a fault downgrades to the STALE context (which
            -- is merely the F4 papercut) instead of to a frozen sub-phase.
            revalidate = function(entry)
                entry.context = entry.context or {}
                local ok_flags, has_now, swap_now = pcall(compute_flags)
                if ok_flags then
                    entry.context.has_attachment = has_now
                    entry.context.can_swap = swap_now
                end
                return true
            end,
        })
    else
        State.set_pending_decision({
            type = "deploy_equip_select",
            player_key = pk,
            context = context,
            callback = on_answer,
        })
    end
end

---Called when the player drops an attachment from hand during the
---item_equip sub-phase. Validates echo cost, then opens the target picker.
---Insufficient echo or no valid targets returns the card to hand and
---re-prompts deploy_equip_select. Echo is NOT debited here — only at
---equip-confirm time so a cancel mid-flow doesn't charge the player.
---@param pk string
---@param card_name string Attachment card name
---@param card_obj userdata|nil Physical TTS card object the player dropped
function Phases._deploy_equip_drop(pk, card_name, card_obj)
    local cd = CARD_DB and CARD_DB[card_name]
    if not cd or cd.card_type ~= "attachment" then
        -- S193 (R-H2): the owner's line only (the card goes back to a hidden hand).
        Phases._tell_seat(
            pk,
            "Only attachment cards can be equipped here: " .. tostring(card_name),
            { r = 1, g = 0.5, b = 0.4 }
        )
        _return_attachment_to_hand(pk, card_obj)
        Phases._prompt_deploy_equip(pk)
        return
    end
    -- S56 / CA-38 (G24): a card the engine cannot honour at all is refused HERE,
    -- before the echo check and before any picker -- the item-side twin of
    -- `Spells.can_play_spell`'s `effect == "unimplemented"` arm, with the same
    -- words. Same refusal SHAPE as the two arms around it (line, card back to
    -- the hand, equip-select re-raised) but in REFUSAL_AMBER rather than their
    -- 0.5/0.4 reds: "no, and nothing is broken" -- the colour the drag-spell
    -- "Cannot cast X: reason" line uses, which is this line's real sibling.
    -- `_deploy_equip_execute` re-runs the same check (the `play_spell` re-runs
    -- `can_play_spell` pattern) and `EffectRegistry.equip_attachment` carries a
    -- loud backstop behind both.
    if _dead_attachment_refusal(pk, card_name, card_obj) then
        return
    end
    local cost = cd.echo_cost or 0
    local player = State.players[pk]
    if not player or cost > player.echo then
        -- S193 (R-H2): the owner's line only (the card goes back to a hidden hand).
        Phases._tell_seat(
            pk,
            "Not enough echo to equip " .. tostring(card_name) .. " (need " .. cost .. ").",
            { r = 1, g = 0.4, b = 0.4 }
        )
        _return_attachment_to_hand(pk, card_obj)
        Phases._prompt_deploy_equip(pk)
        return
    end
    Phases._prompt_deploy_equip_target(pk, card_name, card_obj)
end

---Paint Target buttons on every own + unengaged + slot-allowing + rank-OK
---friendly unit and prompt the player to pick one. Click resolves into
---UI_Decision.show_equip_confirm so the player can review echo cost before
---committing. Cancel returns the card to hand and re-prompts equip_select.
---@param pk string
---@param item_name string
---@param card_obj userdata|nil
function Phases._prompt_deploy_equip_target(pk, item_name, card_obj)
    -- The ONE caller allowed to pass opts.deploy_phase (D6). Everything else
    -- built on _get_equip_targets — Phases._get_reforge_targets above all —
    -- runs outside the deploy phase, where `deployed_this_round` is still true
    -- and would relax a filter that must stay strict.
    local valid = Phases._get_equip_targets(pk, item_name, { deploy_phase = true })
    if #valid == 0 then
        -- S193 (R-H2): the owner's line only (the card goes back to a hidden hand).
        Phases._tell_seat(
            pk,
            "No valid targets to equip " .. tostring(item_name) .. " — returning card to hand.",
            REFUSAL_AMBER
        )
        _return_attachment_to_hand(pk, card_obj)
        Phases._prompt_deploy_equip(pk)
        return
    end

    -- S240 (equip aid): every own unit as a row -- the offered ones "ok", the
    -- rest "blocked" with the reason -- for a human seat's rings and hover
    -- areas (Bridge.show_equip_buttons paints only `valid` for a bot seat).
    local aid_rows =
        Phases.equip_aid_rows(valid, (Phases.equip_targets_verdict(pk, item_name, { deploy_phase = true })))
    if Bridge and Bridge.show_equip_buttons then
        -- S242: the decision type and item, so a hover area's tooltip is its click's line.
        Bridge.show_equip_buttons(pk, valid, aid_rows, "equip", "deploy_equip_target", { item_name = item_name })
    elseif Bridge and Bridge.show_attack_target_buttons then
        Bridge.show_attack_target_buttons(valid, "equip")
    end

    State.set_pending_decision({
        type = "deploy_equip_target",
        player_key = pk,
        context = {
            item_name = item_name,
            valid_targets = valid,
            card_obj = card_obj,
            equip_aid = aid_rows,
        },
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            -- S240: the rings and an enemy's outline go with the prompt.
            if Bridge and Bridge.equip_aid_refresh then
                Bridge.equip_aid_refresh()
            end
            if choice == "cancel" or not choice then
                _return_attachment_to_hand(pk, card_obj)
                Phases._prompt_deploy_equip(pk)
                return
            end
            -- IMPORTANT: by the time this callback fires, State.resolve_decision
            -- has already cleared State.pending_decision. Live-TTS report
            -- 2026-05-20: opening the equip-confirm dialog from inside this
            -- callback froze the game, because the Equip button's resolve
            -- found no pending_decision to drive. Fix: main.lua's
            -- onUnitTargetClick now calls UI_Decision.show_equip_confirm
            -- DIRECTLY when a Target button is clicked — without resolving
            -- — so pending_decision stays alive while the dialog is up.
            -- This callback only handles the terminal cases the equip-
            -- confirm dialog produces: {target_id, confirmed=true} on
            -- Equip, "cancel" on Cancel (handled above).
            if type(choice) == "table" and choice.target_id and choice.confirmed then
                local still_valid = false
                for _, e in ipairs(valid) do
                    if e.unit_id == choice.target_id then
                        still_valid = true
                        break
                    end
                end
                if not still_valid then
                    -- S193 (R-H2): the owner's line only (the card is not equipped).
                    Phases._tell_seat(pk, "Target no longer valid for " .. tostring(item_name) .. ".", REFUSAL_AMBER)
                    Phases._prompt_deploy_equip_target(pk, item_name, card_obj)
                    return
                end
                Phases._deploy_equip_execute(pk, item_name, choice.target_id, card_obj)
                return
            end
            -- Defensive fallback for any other shape so the player isn't
            -- stranded (e.g. an unexpected payload from a future UI tweak).
            _return_attachment_to_hand(pk, card_obj)
            Phases._prompt_deploy_equip(pk)
        end,
    })
    if Bridge and Bridge.equip_aid_refresh then
        Bridge.equip_aid_refresh()
    end
end

---Commit an equip: remove from hand, debit echo, equip via EffectRegistry,
---move the physical card next to the standee, then re-prompt equip_select
---so the player can equip another item or finish. On a Clumsy / slot-full
---rejection from EffectRegistry, surface the reason and re-prompt.
---@param pk string
---@param item_name string
---@param target_id string
---@param card_obj userdata|nil
function Phases._deploy_equip_execute(pk, item_name, target_id, card_obj)
    local cd = CARD_DB and CARD_DB[item_name]
    if not cd then
        Phases._prompt_deploy_equip(pk)
        return
    end
    -- S56 / CA-38 (G24): re-checked here, before the hand removal and the
    -- debit, because this step is reachable from the target callback and must
    -- not trust that the drop step ran the gate.
    if _dead_attachment_refusal(pk, item_name, card_obj) then
        return
    end
    local cost = cd.echo_cost or 0
    local player = State.players[pk]
    if not player or cost > player.echo then
        -- S193 (R-H2): the owner's line only (the card goes back to a hidden hand).
        Phases._tell_seat(pk, "Not enough echo to equip " .. tostring(item_name) .. ".", { r = 1, g = 0.4, b = 0.4 })
        _return_attachment_to_hand(pk, card_obj)
        Phases._prompt_deploy_equip(pk)
        return
    end

    -- Remove from hand (first match)
    local hand_idx
    for i, c in ipairs(player.hand) do
        if c == item_name then
            hand_idx = i
            break
        end
    end
    if hand_idx then
        table.remove(player.hand, hand_idx)
    end

    -- Debit echo
    if Actions and Actions.deduct_echo then
        Actions.deduct_echo(pk, cost)
    else
        player.echo = player.echo - cost
    end

    -- Resolve the dropped card's GUID BEFORE the equip. This read used to sit
    -- twelve lines further down, feed Bridge.move_card_to_attachment_slot and
    -- then fall out of scope — so the engine knew exactly which object the
    -- player had dropped and recorded none of it. S27 B1 gave
    -- EffectRegistry.equip_attachment an optional third argument, and the equip
    -- is the ONE moment the card name and the card object are both in hand.
    --
    -- pcall because `card_obj` is a live TTS wrapper: it may belong to an
    -- object destroyed since the drop, and any field read on one of those
    -- faults rather than returning nil. A GUID that cannot be read leaves the
    -- attachment unbound, which is the pre-S27 behaviour and is safe.
    local card_guid
    if card_obj then
        local ok_g, g = pcall(function()
            return card_obj.getGUID()
        end)
        if ok_g and type(g) == "string" and g ~= "" then
            card_guid = g
        end
    end

    -- Equip
    --
    -- S43 / CA-50: `play`, and one of only four in the whole tree. The card
    -- came out of the seat's HAND and its echo was debited ten lines up — this
    -- is what "whenever you PLAY an item" means, and the Hammerhaft draw prompt
    -- hangs off exactly this reason.
    local ok, reason = true, nil
    if EffectRegistry and EffectRegistry.equip_attachment then
        ok, reason = EffectRegistry.equip_attachment(target_id, item_name, card_guid, { reason = "play" })
    end
    if not ok then
        -- Refund: put card back in hand, restore echo, surface reason.
        table.insert(player.hand, item_name)
        if Actions and Actions.deduct_echo then
            -- Actions.deduct_echo has no inverse; reconstruct directly.
            player.echo = player.echo + cost
        else
            player.echo = player.echo + cost
        end
        -- S193 (R-H2): the owner's line only (refunded; the card goes back to a hidden hand).
        Phases._tell_seat(
            pk,
            "Cannot equip " .. tostring(item_name) .. ": " .. (reason or "unknown"),
            { r = 1, g = 0.5, b = 0.4 }
        )
        _return_attachment_to_hand(pk, card_obj)
        Phases._prompt_deploy_equip(pk)
        return
    end

    -- Physically move the card next to the standee. Same `card_guid` the equip
    -- above was bound with, deliberately: if these two ever diverge the card on
    -- the table and the card the engine will later discard are different
    -- objects, and nothing would report it.
    if Bridge and Bridge.move_card_to_attachment_slot and card_guid then
        Bridge.move_card_to_attachment_slot(target_id, card_guid)
    end

    if printToAll then
        printToAll(
            pk
                .. " equips "
                .. item_name
                .. " on "
                .. (State.units[target_id] and State.units[target_id].card_name or target_id)
                .. " (echo: "
                .. cost
                .. ")",
            { r = 0.6, g = 1, b = 0.6 }
        )
    end

    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end

    -- 🔴 S43 / CA-50. THE ONE SITE THAT QUEUES, and the only one that can need
    -- to: the `equip_attachment` call above fires `on_item_equipped`, and a
    -- listener may have promoted a prompt of its own INLINE (Hammerhaft's
    -- Heritage's "may draw"). A plain re-prompt displaced it, and the seat then
    -- answered the opponent's `deploy_select` before ever seeing it. Queueing
    -- puts this panel behind the reaction it caused. With no reaction the queue
    -- is empty and the slot is free, so this promotes inline and the ordinary
    -- deploy turn is unchanged.
    Phases._prompt_deploy_equip(pk, { queue = true })
end

---D7 step 1: paint Target buttons on every own unit that can open a swap and
---prompt the player to pick one. Cancel returns to deploy_equip_select.
---
---Reached from the deploy_equip_select prompt's Swap button, never
---automatically: a swap is optional and costs nothing, so nothing may run it
---for the player.
---
---🔴 The empty branch is the STALE-BUTTON path (live 2026-08-09): `can_swap`
---was true when the panel was painted and false by the time it was clicked. It
---must say WHY before re-prompting — see Phases._swap_refusal_reason — because
---a re-paint on its own is indistinguishable from a dead button, and the panel
---that comes back has lost the button that was just clicked.
---
---⚠️ The Engagement.update() below is not defensive tidying — the whole
---function is the CLICK half of a panel painted earlier, and the board is
---expected to have moved in between (that is the premise of the stale-button
---path above). Engagement.is_engaged reads Engagement._engaged_pairs, a CACHE
---that only Engagement.update() rebuilds, and the last rebuild was at paint
---time inside Phases._prompt_deploy_equip. Without this line both the refusal
---and the sentence explaining it measure the PAINTED board, while the
---_prompt_deploy_equip call four lines down refreshes the cache and recomputes
---`can_swap` off the FRESH one — so a single click could say "every unit
---carrying one is engaged" and hand back a panel with the Swap button still on
---it, and clicking that identical button opened the picker. The mirror
---direction is a legality hole, not a cosmetic one: a cache that still says
---"not engaged" for a unit which has since been pinned lets an ILLEGAL swap
---through (game_rules.md:139). Both directions are pinned in
---spec/phases_spec.lua's D7 block.
---
---⚠️ This refresh closes the paint → click window and NOTHING else. The flow is
---three clicks long, and each gap between them is another window on a board that
---keeps moving, so Phases._prompt_deploy_swap_target and
---Phases._deploy_swap_execute refresh on their own clicks too. One refresh at
---the top of the flow would only have made the FIRST question honest.
---@param pk string
function Phases._prompt_deploy_swap_source(pk)
    if Engagement and Engagement.update then
        Engagement.update()
    end
    -- S241: one verdict gives both the offered list and the aid's rows.
    local source_verdict = Phases.swap_sources_verdict(pk)
    local sources = Phases._swap_ok_list(source_verdict)
    if #sources == 0 then
        if printToAll then
            printToAll(Phases._swap_refusal_reason(pk), REFUSAL_AMBER)
        end
        -- 🔴 after_action, and it is the whole of the fix. This branch fires
        -- when _get_swap_sources is EMPTY — which is the same condition the
        -- auto-skip fires on. A player with no attachment in hand (the case D7
        -- exists for: "a swap needs no card in hand at all") clicked the Swap
        -- button this engine painted, was told why it was refused, and had
        -- their deploy turn ended in the same frame by the re-prompt one line
        -- later. Refusing an action is not the player saying they are done.
        Phases._prompt_deploy_equip(pk, { after_action = true })
        return
    end

    -- S241 (equip aid): every own unit as a row -- the offered ones "ok", the
    -- rest "blocked" with the reason -- for a human seat's rings and hover
    -- areas (Bridge.show_equip_buttons paints only `sources` for a bot seat).
    -- S242 (owner): a unit that carries no attachment is no row at all -- no
    -- ring, no hover area, not counted -- decided by the verdict's
    -- `no_attachment` field. The offered list (`sources`) is untouched.
    local aid_verdict = {}
    for _, row in ipairs(source_verdict) do
        if not row.no_attachment then
            aid_verdict[#aid_verdict + 1] = row
        end
    end
    local aid_rows = Phases.equip_aid_rows(sources, aid_verdict)
    if Bridge and Bridge.show_equip_buttons then
        Bridge.show_equip_buttons(pk, sources, aid_rows, "swap", "deploy_swap_source", nil)
    elseif Bridge and Bridge.show_attack_target_buttons then
        Bridge.show_attack_target_buttons(sources, "swap")
    end

    State.set_pending_decision({
        type = "deploy_swap_source",
        player_key = pk,
        context = { valid_targets = sources, sub_phase = "item_equip", equip_aid = aid_rows },
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            -- S241: the rings and an enemy's outline go with the prompt.
            if Bridge and Bridge.equip_aid_refresh then
                Bridge.equip_aid_refresh()
            end
            -- Test the FIELD (G4). The Cancel button's envelope is
            -- `{ cancel = true }`; a Target click arrives as `{ target_id }`.
            --
            -- Both exits carry after_action for the reason the refusal above
            -- does: the player may hold nothing, and the board may have moved
            -- while these buttons were up. Cancel is the worst of the two to
            -- get wrong — it is the one answer that asks for NOTHING to happen.
            if type(choice) ~= "table" or choice.cancel or not choice.target_id then
                Phases._prompt_deploy_equip(pk, { after_action = true })
                return
            end
            for _, e in ipairs(sources) do
                if e.unit_id == choice.target_id then
                    Phases._prompt_deploy_swap_attachment(pk, choice.target_id)
                    return
                end
            end
            Phases._prompt_deploy_equip(pk, { after_action = true })
        end,
    })
    if Bridge and Bridge.equip_aid_refresh then
        Bridge.equip_aid_refresh()
    end
end

---Raise one of the swap flow's two named-option picks through the engine's
---generic `ability_choice` (Templates.ability_choice: labelled buttons, a
---refused answer re-asked, `{ auto = true }` -> `default`). `options[1]` is
---the default, so a bot seat's generic answer (bot.lua M5.ability_choice: the
---default first) makes a move rather than backing out; the "Back" option is
---flagged `decline` and listed last.
---
---Without Templates loaded (a partial spec load) the default is taken at
---once, so the flow can never stall on a prompt nothing can raise.
---@param pk string
---@param unit_id string the source unit (the prompt's unit)
---@param title string
---@param text string
---@param options table[] { key, label }; the Back option is appended here
---@param data table plain facts for readers (agent view, reload notice)
---@param on_key fun(key: string|nil)
function Phases._swap_choice(pk, unit_id, title, text, options, data, on_key)
    local rows = {}
    for _, o in ipairs(options) do
        table.insert(rows, { key = o.key, label = o.label })
    end
    table.insert(rows, { key = "back", label = "Back", decline = true })
    if not (Templates and Templates.ability_choice) then
        on_key(rows[1].key)
        return
    end
    local unit = State.units[unit_id]
    Templates.ability_choice({
        player_key = pk,
        unit_id = unit_id,
        source = Phases.SWAP_CHOICE_SOURCE,
        card_name = unit and unit.card_name or nil,
        title = title,
        text = text,
        options = rows,
        default = rows[1].key,
        data = data,
        on_choice = on_key,
    })
end

---S234 step 2: which of `source_id`'s attachments moves. Only attachments with
---a legal move are listed (Phases._get_swap_attachments); one candidate skips
---the prompt. Back returns to the source picker.
---
---Refreshes Engagement first: the source button was painted a click ago and
---the board keeps moving (see Phases._prompt_deploy_swap_source).
---@param pk string
---@param source_id string
function Phases._prompt_deploy_swap_attachment(pk, source_id)
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local atts = Phases._get_swap_attachments(pk, source_id)
    if #atts == 0 then
        if printToAll then
            printToAll("No legal swap for that unit.", REFUSAL_AMBER)
        end
        Phases._prompt_deploy_swap_source(pk)
        return
    end
    if #atts == 1 then
        Phases._prompt_deploy_swap_target(pk, source_id, atts[1].index)
        return
    end
    local unit = State.units[source_id]
    local uname = (unit and unit.card_name) or source_id
    local options = {}
    for _, a in ipairs(atts) do
        table.insert(options, { key = "att" .. a.index, label = a.name .. " (" .. a.kind .. ")" })
    end
    Phases._swap_choice(
        pk,
        source_id,
        "Swap: which attachment moves from " .. uname .. "?",
        "Choose one of "
            .. uname
            .. "'s attachments; you then pick the ally within 1\" that takes it (or exchanges one of the same "
            .. "kind for it). Each attachment may be swapped once per deploy phase.",
        options,
        { step = "attachment", source_id = source_id },
        function(key)
            local want = type(key) == "string" and tonumber(key:match("^att(%d+)$")) or nil
            if want == nil then
                Phases._prompt_deploy_swap_source(pk)
                return
            end
            Phases._prompt_deploy_swap_target(pk, source_id, want)
        end
    )
end

---D7 step 2: pick the partner. Cancel steps back to the source picker rather
---than out of the swap flow — the player who mis-clicked a source wants the
---source list again, not the equip prompt.
---
---⚠️ Refreshes Engagement for the same reason step 1 does, and it is a SECOND
---window, not the same one. Step 1's refresh covers paint → click on the panel;
---this covers the click on the panel → the click on a source button, which the
---player spends looking at a board that keeps moving. _get_swap_partners tests
---_swap_engaged on both sides, and _swap_engaged reads the CACHE — so without
---this the partner list is derived from the board as it stood one click ago,
---and stale-says-free paints buttons for a swap game_rules.md:139 forbids.
---
---S234: the partner is picked FOR ONE ATTACHMENT (`give_index`, the
---source's attachment chosen at step 2), so the list holds only allies that
---can take it or exchange one of the same kind for it. Called without
---`give_index` (an older caller), it resolves the attachment itself: the only
---candidate, or the attachment pick when there are several.
---@param pk string
---@param source_id string
---@param give_index integer|nil
function Phases._prompt_deploy_swap_target(pk, source_id, give_index)
    if Engagement and Engagement.update then
        Engagement.update()
    end
    if give_index == nil then
        local atts = Phases._get_swap_attachments(pk, source_id)
        if #atts > 1 then
            Phases._prompt_deploy_swap_attachment(pk, source_id)
            return
        end
        give_index = atts[1] and atts[1].index or nil
    end
    -- S241: one verdict gives both the offered list and the aid's rows.
    local partner_verdict = give_index and Phases.swap_partners_verdict(pk, source_id, give_index) or {}
    local partners = Phases._swap_ok_list(partner_verdict)
    if #partners == 0 then
        if printToAll then
            printToAll("No legal swap partner for that unit.", REFUSAL_AMBER)
        end
        Phases._prompt_deploy_swap_source(pk)
        return
    end

    local source_unit = State.units[source_id]
    local give_name = source_unit and source_unit.attachments and source_unit.attachments[give_index] or nil
    -- S241 (equip aid): the partner rows, as the source picker's.
    local aid_rows = Phases.equip_aid_rows(partners, partner_verdict)
    if Bridge and Bridge.show_equip_buttons then
        -- S242: `source_id` -- the chosen source gets no hover area (its ring is amber).
        Bridge.show_equip_buttons(
            pk,
            partners,
            aid_rows,
            "swap",
            "deploy_swap_target",
            { attachment_name = give_name, source_id = source_id }
        )
    elseif Bridge and Bridge.show_attack_target_buttons then
        Bridge.show_attack_target_buttons(partners, "swap")
    end

    State.set_pending_decision({
        type = "deploy_swap_target",
        player_key = pk,
        context = {
            source_id = source_id,
            source_name = source_unit and source_unit.card_name or source_id,
            -- S234: the attachment this partner pick is for.
            attachment_index = give_index,
            attachment_name = give_name,
            valid_targets = partners,
            sub_phase = "item_equip",
            equip_aid = aid_rows,
        },
        callback = function(choice)
            if Bridge and Bridge.clear_unit_buttons then
                Bridge.clear_unit_buttons()
            end
            -- S241: the rings and an enemy's outline go with the prompt.
            if Bridge and Bridge.equip_aid_refresh then
                Bridge.equip_aid_refresh()
            end
            if type(choice) ~= "table" or choice.cancel or not choice.target_id then
                Phases._prompt_deploy_swap_source(pk)
                return
            end
            for _, e in ipairs(partners) do
                if e.unit_id == choice.target_id then
                    Phases._prompt_deploy_swap_mode(pk, source_id, give_index, choice.target_id)
                    return
                end
            end
            Phases._prompt_deploy_swap_source(pk)
        end,
    })
    if Bridge and Bridge.equip_aid_refresh then
        Bridge.equip_aid_refresh()
    end
end

---S234 step 4: hand the attachment over, or exchange it for one of the
---partner's attachments of the same kind. Asked only when there is more than
---one legal move (room AND an exchange, or several exchanges); a single move
---commits at once. Back returns to the partner picker for the same
---attachment. No legal move left (the board moved) goes to the executor's own
---refusal, so the sentence comes from one place.
---@param pk string
---@param a_id string
---@param give_index integer
---@param b_id string
function Phases._prompt_deploy_swap_mode(pk, a_id, give_index, b_id)
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local moves = Phases._get_swap_options(pk, a_id, give_index, b_id)
    if #moves <= 1 then
        local a_unit = State.units[a_id]
        local fallback = {
            give = give_index,
            give_name = a_unit and a_unit.attachments and a_unit.attachments[give_index] or nil,
        }
        Phases._deploy_swap_execute(pk, a_id, b_id, moves[1] or fallback)
        return
    end
    local b_unit = State.units[b_id]
    local bname = (b_unit and b_unit.card_name) or b_id
    local give_name = moves[1].give_name
    local options = {}
    local by_key = {}
    local can_give = false
    for _, m in ipairs(moves) do
        local key, label
        if m.take then
            key = "take" .. m.take
            label = "Exchange for " .. m.take_name
        else
            key = "give"
            label = "Hand over " .. give_name .. " only"
            can_give = true
        end
        by_key[key] = m
        table.insert(options, { key = key, label = label })
    end
    local title, text
    if can_give then
        title = "Swap: give " .. give_name .. " to " .. bname .. ", or exchange?"
        text = "Hand "
            .. give_name
            .. " over to "
            .. bname
            .. " (it has room), or exchange it for one of "
            .. bname
            .. "'s attachments of the same kind."
    else
        title = "Swap: exchange " .. give_name .. " for which of " .. bname .. "'s?"
        text = bname
            .. " has no room for "
            .. give_name
            .. ": choose which of its attachments of the same kind comes back in exchange."
    end
    Phases._swap_choice(
        pk,
        a_id,
        title,
        text,
        options,
        { step = "mode", source_id = a_id, partner_id = b_id, attachment = give_name },
        function(key)
            local m = type(key) == "string" and by_key[key] or nil
            if m == nil then
                Phases._prompt_deploy_swap_target(pk, a_id, give_index)
                return
            end
            Phases._deploy_swap_execute(pk, a_id, b_id, m)
        end
    )
end

---Commit ONE move (S234): `move = { give = <index on A>, give_name, take =
---<index on B> | nil, take_name }` -- a hand-over of A's attachment to B, or
---(with `take`) its exchange for B's attachment of the same kind. Carries
---every moved physical card to the standee it now belongs to, marks every
---moved card spent for the rest of the deploy phase, then re-prompts
---deploy_equip_select. No echo is debited — no card is played.
---
---The move is re-validated here against the moves legal NOW (caps + ledger,
---Phases._swap_moves_for; the names at both indices must still match), so a
---board that changed under the prompts refuses instead of moving the wrong
---card. `move` nil (spec / harness callers that name only the pair) takes the
---first legal move in the order the prompts list them -- what the default
---answer to every swap prompt would have made.
---
---S27 B4: the physical half is new. This used to move nothing, because an
---equipped attachment was only a name and the engine had never recorded which
---object it came from; the player was left to drag both cards by hand and, in
---their words, "I can't verify if items swapped". The bindings now ride through
---unequip → equip on both sides AND through the failure rollback.
---
---🔴 BOTH unequips MUST precede BOTH equips. Two units each holding one item
---cannot exchange them one transfer at a time: whichever item moves first meets
---a full slot on the far side and EffectRegistry.equip_attachment refuses it.
---A one-way transfer primitive applied twice cannot express this swap at all.
---
---If any equip still fails, everything is rolled back to the pre-swap loadout
---and the ledger is left untouched, so the player keeps the right to try again.
---
---🔴 This is the LAST place an illegal swap can be refused, and it had no
---engagement test at all — the caps pre-check and _swap_eligible say nothing
---about engagement. The partner-picker callback validates `choice.target_id`
---against the list captured when the buttons were PAINTED, so a standee that
---walked into contact while the player was reading them arrives here inside a
---pair that was legal a moment ago. Both pickers now refresh the cache on their
---own click; this refreshes it on the commit, which is the only window left.
---
---⚠️ Every exit below re-prompts with `{ after_action = true }`, success and
---refusal alike. The refusals leave the ledger untouched, but that does NOT make
---the plain re-prompt safe: they fire when there is nothing left to swap, which
---is the very condition _prompt_deploy_equip's auto-skip ends the turn on.
---@param pk string
---@param a_id string
---@param b_id string
---@param move table|nil { give, give_name?, take?, take_name? }
function Phases._deploy_swap_execute(pk, a_id, b_id, move)
    local a_unit = State.units[a_id]
    local b_unit = State.units[b_id]
    if not a_unit or not b_unit then
        Phases._prompt_deploy_equip(pk, { after_action = true })
        return
    end
    if not (EffectRegistry and EffectRegistry.equip_attachment and EffectRegistry.unequip_attachment) then
        Phases._prompt_deploy_equip(pk, { after_action = true })
        return
    end

    if Engagement and Engagement.update then
        Engagement.update()
    end
    if _swap_engaged(a_id) or _swap_engaged(b_id) then
        if printToAll then
            printToAll("That swap is off — an engaged unit cannot swap.", REFUSAL_AMBER)
        end
        Phases._prompt_deploy_equip(pk, { after_action = true })
        return
    end

    -- S234: the moves legal NOW. Caps and ledger only, exactly the scope the
    -- unit-granularity executor re-checked (engagement above; never range or
    -- Clumsy -- the pickers own those, and the rollback specs rely on reaching
    -- the equip with a partner that drifted out of the 1").
    local chosen = nil
    for _, g in ipairs(_swap_eligible_at(pk, a_unit)) do
        for _, m in ipairs(Phases._swap_moves_for(pk, a_id, a_unit, g, b_id, b_unit)) do
            if chosen == nil then
                if type(move) ~= "table" then
                    chosen = m
                elseif
                    m.give == move.give
                    and m.take == move.take
                    and (move.give_name == nil or move.give_name == m.give_name)
                    and (move.take_name == nil or move.take_name == m.take_name)
                then
                    chosen = m
                end
            end
        end
    end
    if chosen == nil then
        if printToAll then
            printToAll(
                "That swap is off — it would break an attachment limit, or that attachment was already swapped "
                    .. "this deploy phase.",
                REFUSAL_AMBER
            )
        end
        Phases._prompt_deploy_equip(pk, { after_action = true })
        return
    end
    -- One name each way (none back for a hand-over), so the placement,
    -- rollback and ledger loops below keep their list shape.
    local give_a = { chosen.give_name }
    local give_b = chosen.take and { chosen.take_name } or {}

    -- Unequip both sides FIRST, capturing each card's GUID as it comes off.
    -- EffectRegistry.unequip_attachment's additive second return (S27 B1) is
    -- the only place the binding is still reachable: the removal drops the
    -- entry from `unit.attachments` and from the parallel
    -- `unit.attachment_guids` in one loop, so reading the GUID afterwards is
    -- too late, and reading it before would need a positional index this
    -- function never has (`give_*` is a list of NAMES).
    --
    -- 🔴 Both lists are DENSE — "" for an attachment with no bound card, never
    -- a hole. Indices here are the only thing tying a GUID to its name, so a
    -- nil at give_a[1] would slide give_a[2]'s card onto the wrong item. B1
    -- measured what a hole does to the same shape one layer down: JSON.encode
    -- emits `null`, the decode truncates at it, and a unit carrying two items
    -- reads as carrying one with no error anywhere.
    ---@type string[]
    local guids_a = {}
    ---@type string[]
    local guids_b = {}
    --
    -- S43 / CA-50: `swap`. Neither item leaves play and neither is played from
    -- hand — they exchange bearers, both on the same side of the table. Before
    -- S43 this one action fired two on_item_destroyed and two on_item_equipped,
    -- so a Hammerhaft seat was paid twice and drew twice for moving its own kit
    -- between two of its own units.
    local swap_opts = { reason = "swap" }
    -- S128: the swap is one exchange -- a unit's health is judged on its loadout
    -- AFTER both sides moved (RB p27 Health), so the lost-+HP defeat is held
    -- until the swap (or its rollback) is complete. Released on both exits below.
    EffectRegistry.hold_hp_defeats()
    -- S234: BY POSITION, so of two copies of one card the one the player
    -- picked is the one that moves. EffectRegistry.unequip_attachment's
    -- `index` selector removes exactly that entry when the name there still
    -- matches (Phases._swap_moves_for read both off the live list this
    -- frame), else degrades to the first name match. Deliberately NOT
    -- unequip_attachment_at: that is the rollback's primitive, and
    -- spec/s43_ca50_combat_spec.lua counts its calls as "the entries the
    -- rollback took off".
    ---@param uid string
    ---@param index integer
    ---@param name string
    ---@return string guid "" when unbound
    local function _off(uid, index, name)
        local _, guid = EffectRegistry.unequip_attachment(uid, name, index, swap_opts)
        return guid or ""
    end
    guids_a[1] = _off(a_id, chosen.give, chosen.give_name)
    if chosen.take then
        guids_b[1] = _off(b_id, chosen.take, chosen.take_name)
    end

    local moved = {}
    local failed = nil
    ---@param uid string
    ---@param name string
    ---@param guid string GUID of the card being carried, or "" when unbound
    local function _place(uid, name, guid)
        if failed then
            return
        end
        local ok, reason = EffectRegistry.equip_attachment(uid, name, guid, swap_opts)
        if ok then
            -- 🔴 S27 C1. WHERE it landed, read the instant it lands. equip
            -- appends, so the new entry's position is the post-equip count —
            -- but that is true only in this one frame. By the time the physical
            -- moves are dispatched below, the OTHER equip of the same swap has
            -- already run, and Bridge.move_card_to_attachment_slot's own
            -- count-derived dock would answer 2 for both cards: both sent to
            -- one point, first dock empty, and (because the mover unlocks the
            -- card for 60 frames) two coincident unlocked Cards for TTS to
            -- auto-group into a Deck, losing both bindings.
            --
            -- Also the index the failure rollback removes by, so it takes off
            -- the entry THIS call created rather than the first same-named one
            -- (S27 C6).
            --
            -- Read defensively: a spec double for equip_attachment can report
            -- success without touching State, and a nil index degrades to the
            -- Bridge's old count-derived behaviour rather than throwing.
            local u = State.units[uid]
            local index = (u and u.attachments) and #u.attachments or nil
            table.insert(moved, { unit_id = uid, name = name, guid = guid, index = index })
        else
            failed = reason or "slot full"
        end
    end
    for i, name in ipairs(give_b) do
        _place(a_id, name, guids_b[i])
    end
    for i, name in ipairs(give_a) do
        _place(b_id, name, guids_a[i])
    end

    if failed then
        -- Restore the pre-swap loadout AND the pre-swap bindings. Re-equipping
        -- from the name lists alone would leave every restored attachment
        -- unbound, which looks like a clean rollback and is not: the physical
        -- cards never moved (that happens below, on the success path only), so
        -- the engine would be holding a loadout whose cards it can no longer
        -- find — and the next defeat would discard nothing.
        --
        -- 🔴 S27 C6. Removal is BY INDEX (the position `_place` recorded as it
        -- created the entry), not by name. EffectRegistry.unequip_attachment
        -- takes the FIRST name match, so asking for `moved[i].name` on a unit
        -- that KEPT a same-named attachment strips the kept copy and leaves the
        -- incoming card's GUID bound to the survivor: two units bound to one
        -- physical card, one card bound to nothing, and a later defeat flying a
        -- card out from under a different unit into the discard. The GUID was in
        -- hand three lines up the whole time.
        --
        -- The reverse walk is now load-bearing rather than tidy: equip appends,
        -- so taking the last-created entry off each unit first is what keeps
        -- every earlier recorded index pointing at the entry it was recorded
        -- for. `unequip_attachment_at` re-checks the name and refuses on a
        -- mismatch, so a shifted list falls back to the old by-name removal
        -- instead of taking a card nobody asked for.
        ---@type string[]
        local trouble = {}
        -- S92 fix round: the same entries, worded as what State now believes,
        -- and the card NAMES, for the attention signal.
        local trouble_items = {}
        local trouble_names = {}
        -- S43 / CA-50: `rollback` — an undo of a swap that never happened, so
        -- it is neither a destroy nor a play. ONE table shared by the indexed
        -- removal and its by-name fallback: they are two attempts at the same
        -- removal, and a fallback that re-labelled itself a destroy would pay a
        -- Hammerhaft seat for an item that is about to be put straight back.
        local rollback_opts = { reason = "rollback" }
        for i = #moved, 1, -1 do
            local m = moved[i]
            local off = false
            if m.index and EffectRegistry.unequip_attachment_at then
                off = EffectRegistry.unequip_attachment_at(m.unit_id, m.index, m.name, rollback_opts)
            end
            if not off then
                off = EffectRegistry.unequip_attachment(m.unit_id, m.name, nil, rollback_opts)
            end
            if not off then
                table.insert(trouble, m.name .. " stuck on " .. m.unit_id)
                table.insert(trouble_items, m.name .. " still on " .. m.unit_id)
                table.insert(trouble_names, m.name)
            end
        end
        -- 🔴 And the re-equips are CHECKED. Their returns used to be dropped on
        -- the floor, on the one path whose entire promise is "everything is back
        -- where it was": the attachment came off at the top of this function, so
        -- a refusal here does not fail to restore it, it DELETES it from the
        -- game — while the message below reports "attachments restored" and the
        -- physical card sits on the table bound to nothing. Nothing here can
        -- force a refused equip to succeed; what it can do is stop lying about
        -- it.
        for i, name in ipairs(give_a) do
            if not EffectRegistry.equip_attachment(a_id, name, guids_a[i], rollback_opts) then
                table.insert(trouble, name .. " lost from " .. a_id)
                table.insert(trouble_items, name .. " on no unit (was " .. a_id .. "'s)")
                table.insert(trouble_names, name)
            end
        end
        for i, name in ipairs(give_b) do
            if not EffectRegistry.equip_attachment(b_id, name, guids_b[i], rollback_opts) then
                table.insert(trouble, name .. " lost from " .. b_id)
                table.insert(trouble_items, name .. " on no unit (was " .. b_id .. "'s)")
                table.insert(trouble_names, name)
            end
        end
        if printToAll then
            if #trouble > 0 then
                printToAll(
                    "Swap failed ("
                        .. tostring(failed)
                        .. ") and the ROLLBACK INCOMPLETE — "
                        .. table.concat(trouble, "; ")
                        .. ". Fix it by hand: unequip a stuck item, re-equip a lost one.",
                    { r = 1, g = 0.3, b = 0.3 }
                )
            else
                printToAll(
                    "Swap failed (" .. tostring(failed) .. ") — attachments restored.",
                    { r = 1, g = 0.5, b = 0.4 }
                )
            end
        end
        -- S92 (RP-10, class b): no auto-repair -- a refused equip cannot be
        -- forced. Name what State now believes.
        if #trouble > 0 and State and State.note_attention then
            State.note_attention({
                source = "Swap rollback",
                card = trouble_names[1],
                class = "desync",
                believed = table.concat(trouble_items, "; "),
            })
        end
        EffectRegistry.release_hp_defeats()
        Phases._prompt_deploy_equip(pk, { after_action = true })
        return
    end
    EffectRegistry.release_hp_defeats()

    -- 🔴 THE USER-VISIBLE POINT OF S27. Carry both physical cards across, to
    -- the standee each item now belongs to. The live complaint was "I can't
    -- verify if items swapped ... I don't see what items these two units have
    -- on them": the logical exchange above has always been correct, and the
    -- table showed nothing at all.
    --
    -- Deliberately AFTER the rollback branch: a swap that did not happen must
    -- move nothing. And gated on a non-empty GUID rather than left to
    -- Bridge.move_card_to_attachment_slot's own nil/"" guard, so an unbound
    -- attachment is visibly a no-op here instead of a call that quietly does
    -- nothing one file away.
    --
    -- 🔴 Driven off `moved`, not off give_a/give_b, and it must stay that way.
    -- `moved` is the only record of WHERE each card landed; the give_* lists
    -- know a name and a receiving unit and nothing else, so the Bridge was left
    -- to re-derive the dock from `#unit.attachments` — which by now counts BOTH
    -- equips of this swap and answers the same number for both cards (S27 C1).
    -- Driving off `moved` also drops the old loops' unspoken assumption that
    -- give_*[i] still names a live attachment on the far unit.
    --
    -- Order and GUID pairing are unchanged: `moved` accumulates give_b→a_id
    -- first, then give_a→b_id, exactly as the two loops did.
    if Bridge and Bridge.move_card_to_attachment_slot then
        for _, m in ipairs(moved) do
            if m.guid and m.guid ~= "" then
                Bridge.move_card_to_attachment_slot(m.unit_id, m.guid, m.index)
            end
        end
    end

    -- Spend the once-per-phase right on the CARDS that moved, not on their
    -- names — Phases._swap_ledger_key. The GUIDs are the ones the unequips
    -- handed back, which is what makes the key position-independent: both
    -- items have changed units by now, so re-deriving the key from where they
    -- sit would have to find them again first.
    local ledger = _swap_ledger(pk)
    for i, name in ipairs(give_a) do
        ledger[_swap_key(guids_a[i], name)] = true
    end
    for i, name in ipairs(give_b) do
        ledger[_swap_key(guids_b[i], name)] = true
    end

    if printToAll then
        local a_name = a_unit.card_name or a_id
        local b_name = b_unit.card_name or b_id
        local line
        if chosen.take then
            line = pk
                .. " swaps attachments: "
                .. a_name
                .. "'s "
                .. chosen.give_name
                .. " for "
                .. b_name
                .. "'s "
                .. chosen.take_name
        else
            line = pk .. " swaps attachments: " .. a_name .. " hands " .. chosen.give_name .. " to " .. b_name
        end
        printToAll(line, { r = 0.6, g = 1, b = 0.6 })
    end

    -- S301 (record only): one event per card moved, relics included. EffectRegistry.equip_attachment fires
    -- on_item_equipped for items only (Hammerhaft's Heritage listens there), so a relic's new carrier was in no
    -- record. No rules code listens to `on_attachment_swapped`; the match recorder writes a "swap" row from it.
    if Events and Events.fire then
        local function swapped(name, from_id, to_id)
            local c = CARD_DB and CARD_DB[name]
            Events.fire("on_attachment_swapped", {
                owner = pk,
                from_unit = from_id,
                to_unit = to_id,
                name = name,
                card_type = c and c.card_type or nil,
                reason = "swap",
            })
        end
        for _, name in ipairs(give_a) do
            swapped(name, a_id, b_id)
        end
        for _, name in ipairs(give_b) do
            swapped(name, b_id, a_id)
        end
    end

    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end

    -- 🔴 `after_action` — and NOT for the reason this comment used to give.
    -- It read: "NOT moved: the physical attachment cards ... the player drags
    -- the two cards across by hand", and then justified the flag by that
    -- leftover hand-work. S27 B4 falsified it for BOUND attachments: the
    -- unequips hand back each card's GUID and the Bridge.move_card_to_attachment_slot
    -- loop above carries those objects to the far standee, so for two bound
    -- items there is no dragging left to protect. A comment asserting otherwise
    -- would send the next reader looking for hand-work that is not there, and
    -- could talk them into dropping the flag — which is the mistake below, made
    -- once already.
    --
    -- ⚠️ It is NOT falsified for unbound ones, and they still exist. The move
    -- loop above skips an attachment with no GUID, so a swap where one side is
    -- unbound moves exactly one card and the player still drags the other by
    -- hand. Every source of an unbound attachment, so the next reader can find
    -- them rather than conclude they are gone: any save written before S27 (no
    -- `attachment_guids` at all), Everkeep Reliquary's relic exchange
    -- (`Phases._prompt_relic_swap`, a re-equip that passes NO card_guid and
    -- stamps `relic_card_guid` instead — since S43 / CA-50 it is a
    -- four-argument call carrying `{ reason = "transfer" }`, with the GUID slot
    -- still nil), the endgame relic claim (Endgame.claim_relic, same shape), and
    -- the spell re-equips (effects/spells.lua:2218/2306/2584/2644/2648,
    -- effects/spells_swift.lua:636). Reforge used to belong on that list and no
    -- longer does — S27 C3 binds the card the dock reports.
    --
    -- The flag stays because the OTHER reason is untouched by any of that: a
    -- successful swap spends BOTH sides in the ledger, so the very next
    -- `_get_swap_sources` is empty, and for a player with an empty hand that is
    -- exactly the condition `_prompt_deploy_equip`'s auto-skip ends the turn
    -- on. The seat would hand to the opponent in the same frame as the click
    -- that swapped. In-TTS failure 2026-08-08, `s25ui.deploy_swap_exchange`:
    -- expected `deploy_equip_select`, got `deploy_select`. Completing an action
    -- is not the player saying they are finished with the sub-phase — they may
    -- still want to equip from hand, and they are certainly entitled to look at
    -- the board and see that the swap happened.
    --
    -- 🔴 And it is on EVERY exit, not only this one. An earlier version read
    -- "only the SUCCESS tail passes it — every refusal above leaves the ledger
    -- untouched, so `_get_swap_sources` is still non-empty there by
    -- construction". That was false, and it cost a live turn. The ledger is not
    -- the only way to run out of sources: a refusal fires BECAUSE the sources
    -- went away (an ally drifted past the 1", a standee walked into contact),
    -- so the empty-source condition holds on the refusal paths just as it does
    -- here.
    Phases._prompt_deploy_equip(pk, { after_action = true })
end

---Mark the player as fully done with deploy (staged + placed). Hands turn to
---the other player, or advances to action phase when both are done.
---@param pk string
function Phases._deploy_player_done(pk)
    if not State.deploy_state then
        return
    end
    -- Clear the reinforcement-anchor rings — they were shown for this
    -- player's placing sub-phase and must not bleed into the other
    -- player's staging or into the action phase.
    if Bridge and Bridge.hide_reinforcement_anchors then
        Bridge.hide_reinforcement_anchors()
    end
    -- S103: a staged entry this seat never placed is UNSTAGED here -- the
    -- card back to the hand (a Seeker to its zone), its echo refunded. Every
    -- way a seat finishes ("done" at placing, the staging "pass" through the
    -- equip step, the equip step's own "done") lands here, and the seat can
    -- never place again this phase, so this is the last moment the entry is
    -- reachable. Head first, so the cards rejoin the hand in staging order;
    -- unstage_unit removes each entry, so a second finish refunds nothing
    -- (and a nil return stops the walk rather than spinning).
    local unplaced = State.deploy_state.staged and State.deploy_state.staged[pk]
    if type(unplaced) == "table" and Bridge and Bridge.unstage_unit then
        while #unplaced > 0 do
            if not Bridge.unstage_unit(pk, 1) then
                break
            end
        end
    end
    -- S126: this seat has played all its cards -- its deferred Hammerhaft's
    -- Heritage draws are offered now, one at a time, and the seat hands over
    -- only after it has answered them (July 2026 FAQ p24, WILL OF THE FORGE:
    -- "A: After all cards have been played (meaning, after staging)."). The
    -- re-entry finds the list empty and carries on.
    if
        Legacies
        and Legacies.flush_deploy_hammerhaft
        and Legacies.flush_deploy_hammerhaft(pk, function()
            Phases._deploy_player_done(pk)
        end)
    then
        return
    end
    State.deploy_state.done[pk] = true
    local other = pk == "player1" and "player2" or "player1"
    if State.deploy_state.done[other] then
        State.deploy_state = nil
        Phases.advance()
        return
    end
    State.deploy_state.active_deployer = other
    State.deploy_state.sub_phase = "staging"
    State.active_player = other
    Phases._prompt_deploy_stage(other)
end

---Full refresh phase:
---  1. Echo gain = min(round * 2, 10)
---  2. Unexhaust all units (clear the HUD "Activated" condition)
---  3. Draw 2 cards per player (empty deck = loss)
function Phases._do_refresh()
    -- 1. Echo gain
    local echo_gain = Config.ECHO_FORMULA(State.round)
    for _, player_key in ipairs({ "player1", "player2" }) do
        State.players[player_key].echo = State.players[player_key].echo + echo_gain
    end

    -- 2. Refresh all exhausted units, and clear the deployed-this-round flag
    -- so units placed in earlier rounds are eligible reinforcement anchors.
    for _, unit in pairs(State.units) do
        unit.deployed_this_round = false
        if unit.exhausted then
            unit.exhausted = false
            local obj = getObjectFromGUID(unit.guid)
            if obj then
                -- Clear the HUD "Activated" flag too. Actions.end_activation
                -- is not the only path that sets it — Overwatch, Persist and
                -- Distract all exhaust their holder directly (Protection does
                -- not, S123) —
                -- so without this the flag (and the washed-out base tint the
                -- model derives from it) survived the round refresh forever.
                if HudCompat and HudCompat.set_activated then
                    HudCompat.set_activated(obj, false)
                end
            end
        end
    end

    -- 3. Draw cards. Use Bridge.draw_cards (logical + physical) so the
    -- per-player hand zone actually fills with new cards in TTS instead of
    -- only updating State.players[pk].hand. Falls back to the engine-only
    -- path when Bridge isn't loaded (busted specs).
    --
    -- S48 (CA-34) pre-check: when NEITHER player can complete the draw, more
    -- mastery wins and equal mastery is a draw (S153, owner ruling 2026-11-20,
    -- replaces R-S48-1's initiative holder; Endgame.both_short_winner is the
    -- one decision). Decided here, before either seat draws
    -- a card, because the per-player order below would otherwise make
    -- player1 lose FIRST on a deck of one card while player2's empty deck is
    -- never even reached -- the same rule as Endgame.check_immediate_loss's
    -- both-flags branch, applied where the flags would have been set one at
    -- a time.
    -- S217 (Feverish Study): each seat draws its own count, and the both-short check reads it.
    local function draws_for(pk)
        local extra = (Legacies and Legacies.extra_refresh_draws and Legacies.extra_refresh_draws(pk)) or 0
        return Config.CARDS_DRAWN_PER_REFRESH + extra
    end
    if #State.players.player1.deck < draws_for("player1") and #State.players.player2.deck < draws_for("player2") then
        State.players.player1.deck_empty_loss = true
        State.players.player2.deck_empty_loss = true
        if Endgame and Endgame.resolve_both_short then
            Endgame.resolve_both_short()
        end
        return
    end
    for _, player_key in ipairs({ "player1", "player2" }) do
        -- S48 (CA-34): a deck-out on the first seat ends the game; the second
        -- seat does not draw into a game that is over.
        if State.game_result then
            break
        end
        if Bridge and Bridge.draw_cards then
            Bridge.draw_cards(player_key, draws_for(player_key))
        else
            for _ = 1, draws_for(player_key) do
                if not Phases._draw_card(player_key) then
                    break
                end
            end
        end
    end
    -- S48 (CA-34): the bid is never raised beside the game-over overlay. Before
    -- this return a live `initiative_bid_challenger` prompt sat in the slot with
    -- the bid zone lit and the seat switched to the challenger; answering it
    -- banished cards and moved State.initiative after the game had ended.
    if State.game_result then
        return
    end

    -- 4. Initiative bid → auto-advance to deploy when bidding completes.
    -- Without the auto-advance the round stalled in refresh: challenger
    -- pass / contest resolution would just call back into a no-op, leaving
    -- the player to manually click Advance Phase to escape.
    -- S217 (Feverish Study): a seat that owes its discard discards first (Legacies.drain_feverish_discards).
    local function bid()
        if Bidding and Bidding.start_initiative_bid then
            Bidding.start_initiative_bid(function()
                Phases.advance()
            end)
        end
    end
    if Legacies and Legacies.feverish_mark_discards then
        Legacies.feverish_mark_discards()
        Legacies.drain_feverish_discards(bid)
    else
        bid()
    end
    -- When Bidding isn't loaded (busted specs), the phase stays in "refresh"
    -- and the test driver advances manually via Phases.advance().
end

-- =========================================================
-- Deck manipulation helpers (Phase 2E-3)
-- =========================================================

---Fisher-Yates shuffle a player's deck in-place.
---@param player_key string
function Phases._shuffle_deck(player_key)
    local deck = State.players[player_key].deck
    for i = #deck, 2, -1 do
        local j = math.random(1, i)
        deck[i], deck[j] = deck[j], deck[i]
    end
end

---How long to wait for TTS to invoke a deck take's callback before giving up on
---it. Long enough that a merely slow frame never trips it, short enough that a
---player does not sit in front of a frozen prompt wondering.
local TAKE_CALLBACK_BACKSTOP_SECONDS = 5

---Is this refusal "there is no physical layer here at all"?
---
---🔴 THE DISTINCTION THE HEADLESS RULE TURNS ON, and both cases look identical
---from outside: `Bridge._resolve_deck` answers nil for a busted spec with no
---fixture AND for a deck that has collapsed to its last card. The take core is
---the only thing that can tell them apart -- it falls to the lone-Card scan
---either way and only reports `Bridge.NO_DECK_REASON` when that scan finds
---nothing either. So the rule is: ATTEMPT every take, and treat the outcome as
---headless only on that one reason.
---
---Matched on the exported constant rather than on a literal, so the string and
---the test of it cannot drift.
---@param reason string|nil
---@return boolean
local function _reason_is_headless(reason)
    if type(reason) ~= "string" then
        return false
    end
    local marker = (Bridge and Bridge.NO_DECK_REASON) or "no deck object"
    return string.find(reason, marker, 1, true) ~= nil
end

---Mirror a deck→hand tutor onto the PHYSICAL deck, then reshuffle.
---
---🔴 CALL THIS AFTER the logical half. `Phases._shuffle_deck` alone is a
---logical-only Fisher-Yates: it leaves the physical deck holding the tutored
---card in its original order while the engine's list has lost it, and
---`Bridge.draw_card` takes by NAME since S40, so the drawn card is still the
---right one — but the two lists are now in different ORDERS, `Phases._peek_top`
---and the top-reorder primitives read POSITION, and `Bridge.shuffle_deck`
---rebuilds the logical deck FROM the physical one
---(`_resync_logical_deck_from_physical`), so any later shuffle RE-MINTS the
---tutored card while the player is still holding it.
---Measured live 2026-09-07: one tutor then one shuffle turned a 3-copy card
---into 4 copies. The project rated this exact shape HIGH once already and
---fixed it for Call Spellbound (phase_2k.md:716); CA-44 is the same defect
---surviving in its siblings.
---
---The shuffle runs INSIDE the take's callback, never beside it — shuffling
---first would resync the card straight back (`Bridge.shuffle_deck`). On a
---failed take the card is still physically in the deck box, so the logical
---side is repaired rather than left holding a card the table does not have.
---
---Never throws: reachable from spell resolvers running inside a decision
---callback under a continuations drain (the G1 contract).
---🔴 TAKE EVERY CARD BEFORE SHUFFLING. A per-card take-then-shuffle is wrong
---for a multi-card tutor: the shuffle after card 1 resyncs the logical deck
---from a physical deck that still holds card 2, putting card 2 back into the
---deck while the caller has already placed it in hand. That is the same
---duplication CA-44 is about, reintroduced by the fix. Rippling Potential
---(two cards) is the live case.
---🔴 `on_done(success)` FIRES EXACTLY ONCE ON EVERY PATH, including all three
---early returns. Echo of Sarstan CASTS the tutored card on the next line, so it
---has to know the take actually landed: on a failure `repair()` below has
---already put the card back in the deck and pulled it out of hand, and casting
---it then would play a card the player does not hold.
---
---`success` is false ONLY for a real divergence -- a deck that exists and could
---not yield the card. The two headless paths (no Bridge, no deck OBJECT) report
---TRUE, because with no physical layer the logical move stands; reporting false
---there would turn every deck tutor into a no-op that still charges its echo,
---which is the same collapse Bridge.shuffle_deck itself refuses to make
---(`Bridge.shuffle_deck`). An empty `card_names` also reports true: nobody asked
---for a take, so nothing failed.
---
---Existing two-argument callers are unaffected -- the parameter is optional.
---@param player_key string
---@param card_names string[] cards the caller has ALREADY moved logically
---@param on_done? fun(success: boolean) fired once, after the final shuffle
function Phases.mirror_deck_takes_to_hand(player_key, card_names, on_done)
    -- One-shot. Every `return` below is a terminal, and this is reachable from
    -- inside a decision drain's pcall where a throw downstream re-advances the
    -- raiser -- the G7 shape. Reporting twice would let Echo cast twice.
    local reported = false
    local function report(success)
        if reported then
            return
        end
        reported = true
        if on_done then
            -- Defence in depth, and BEACONED rather than silent. This function
            -- promises never to throw, so a caller callback that does must not
            -- escape -- but a swallowed throw here means the caller's own tail
            -- (a swift's resolver_done, say) may never have run, which is a
            -- freeze rather than a cosmetic failure. Callers that own a
            -- completion contract must guard themselves as well; echo_of_sarstan
            -- does, and says why.
            local ok_done, done_err = pcall(on_done, success)
            if not ok_done then
                if printToAll then
                    printToAll(
                        "[Engine] deck mirror completion callback failed: " .. tostring(done_err),
                        { 1, 0.5, 0.5 }
                    )
                end
                -- 🔴 AND RECORD IT WHERE A BOT CAN READ IT. Before S37 a throw
                -- out of Echo's free cast propagated to State.resolve_decision's
                -- own pcall, which both prints AND calls note_decision_gave_up --
                -- the one counter that sees every decision callback, added in S35
                -- precisely because "the Stage 3 bot cannot read chat, and cannot
                -- tell a stale error from a new one". Catching the throw two
                -- frames earlier than that would have silently retired the
                -- signal for this whole class of failure.
                if State and State.note_decision_gave_up then
                    pcall(State.note_decision_gave_up, "deck_mirror_on_done", "callback_threw")
                end
            end
        end
    end

    local function fallback_shuffle()
        if Phases._shuffle_deck then
            Phases._shuffle_deck(player_key)
        end
    end

    local function final_shuffle()
        if Bridge and Bridge.shuffle_deck then
            -- 🔴 IT FALLS BACK ON A THROW, NOT JUST ON AN ABSENCE, and that is
            -- part of the S41 pre-check removal. `Bridge.shuffle_deck` calls
            -- `_resolve_deck` BARE and its zone scan reads properties off every
            -- object in the scene, so a stale wrapper can throw out of it. While
            -- the pre-check existed a faulting resolve never got this far -- it
            -- was caught up there and fell through to the logical shuffle. Take
            -- the pre-check away and the same fault lands here instead, where the
            -- terminal's own pcall would swallow it and the deck would simply
            -- never be shuffled. A tutor that quietly skips its shuffle leaves
            -- the player able to read their own deck order.
            if pcall(Bridge.shuffle_deck, player_key) then
                return
            end
        end
        fallback_shuffle()
    end

    if type(card_names) ~= "table" or #card_names == 0 then
        report(true)
        return
    end

    if not (Bridge and Bridge.take_deck_card_to_hand) then
        fallback_shuffle()
        report(true)
        return
    end

    -- 🔴 S41 / CA-47: THERE IS NO `_resolve_deck` PRE-CHECK HERE ANY MORE, AND
    -- ITS ABSENCE IS THE FIX.
    --
    -- This used to resolve the deck first and, on nil, take the headless exit
    -- (`fallback_shuffle(); report(true)`) WITHOUT EVER CALLING THE TAKER. That
    -- was correct while nil could only mean "no physical layer" -- but since S41
    -- nil is also what a deck COLLAPSED TO ITS LAST CARD looks like, and the
    -- core's lone-Card arm is the thing that makes that card reachable. The
    -- pre-check ran before the arm could, so collapse shape (i) -- a deck already
    -- down to one card when the tutor fires -- reported `success = true` while
    -- moving nothing, and Echo of Sarstan went on to cast a card the table had
    -- not handed over. Five production sites reach the last card through here.
    --
    -- The rule is now the sibling's (`Phases.mirror_deck_takes_no_shuffle`):
    -- ATTEMPT the take always, and treat only a refusal carrying
    -- `Bridge.NO_DECK_REASON` -- which the core emits ONLY after the lone-Card
    -- scan has also found nothing -- as headless. The headless outcome itself is
    -- unchanged: no repair, `success` stays true, and the terminal shuffle
    -- degrades to the logical one because `Bridge.shuffle_deck` does exactly that
    -- with no deck object.
    --
    -- A deck that EXISTS but cannot yield the card is still the opposite case
    -- and is still repaired, in the callback below.

    ---The physical card never left the deck box. Undo the logical move so the
    ---two sides still agree, rather than leaving the engine holding a card the
    ---player cannot physically play.
    local function repair(card_name, reason)
        local hand = State.players[player_key].hand
        local removed_from_hand = false
        for i = #hand, 1, -1 do
            if hand[i] == card_name then
                table.remove(hand, i)
                removed_from_hand = true
                break
            end
        end
        if removed_from_hand then
            Phases._put_on_bottom(player_key, { card_name })
        end
        if printToAll then
            printToAll(
                "[Engine] could not pull '"
                    .. tostring(card_name)
                    .. "' out of "
                    .. tostring(player_key)
                    .. "'s physical deck ("
                    .. tostring(reason)
                    .. ") — the card stays in the deck.",
                { 1, 0.5, 0.5 }
            )
        end
    end

    -- ANY card that could not be taken makes the whole mirror a failure. A
    -- caller that goes on to use the tutored cards (Echo casts one) cannot act
    -- on a partial result: repair() has already unwound whichever ones failed.
    local all_taken = true

    local function step(i)
        if i > #card_names then
            -- 🔴 GUARDED, AND THE GUARD IS THE WHOLE TERMINAL. `report` sits
            -- downstream of this call, and this entire terminal runs inside
            -- `step`'s own pcall below (reached through `advance` from the take's
            -- callback). An unguarded throw out of Bridge.shuffle_deck -- which
            -- is not throw-proof: it calls _resolve_deck bare, and its zone scan
            -- reads properties off every object in the scene -- is therefore
            -- swallowed with `advance` already latched, so on_done fires ZERO
            -- times and NOTHING is printed. For Echo that is a frozen resolution
            -- stack. G2: pcall catches throws, not silence.
            pcall(final_shuffle)
            report(all_taken)
            return
        end
        local card_name = card_names[i]
        -- One-shot: the take can decide the outcome through its callback AND
        -- the pcall below can decide it by throwing. Advancing twice would
        -- shuffle mid-chain, which is the bug this function exists to avoid.
        local advanced = false
        local function advance()
            if advanced then
                return
            end
            advanced = true
            step(i + 1)
        end
        local ok = pcall(function()
            Bridge.take_deck_card_to_hand(player_key, card_name, function(success, reason)
                -- A NO_DECK_REASON refusal is the headless case, not a
                -- divergence: there is no physical layer to disagree with, so the
                -- logical move stands and nothing is repaired. See the block
                -- above for why this is decided HERE and not by a pre-check.
                if not success and not _reason_is_headless(reason) then
                    all_taken = false
                    repair(card_name, reason)
                end
                advance()
            end)
        end)
        if not ok then
            -- The take threw rather than reporting. The card's fate is unknown,
            -- which for a caller about to PLAY it is the same answer as a
            -- refusal: do not.
            all_taken = false
            advance()
        end
    end

    step(1)

    -- 🔴 BACKSTOP, AND IT IS SCHEDULED AFTER step(1) ON PURPOSE.
    --
    -- Everything downstream of here hangs off TTS invoking takeObject's
    -- `callback_function`, and Bridge.take_deck_card_to_hand has no timeout of
    -- its own (its doc block records that the old one was deliberately removed
    -- when the rollback became synchronous). If that callback never arrives --
    -- the card destroyed, the deck replaced, a save/reload inside the window --
    -- then `finish` never runs, `advance` never runs, `report` never runs, and a
    -- caller that owns a completion contract is frozen with NOTHING printed.
    -- Echo of Sarstan is that caller: its swift never completes, the resolution
    -- stack stays pushed, and the damage pipeline waiting on that reaction
    -- window stalls with it. G2 again: pcall catches throws, not silence.
    --
    -- AFTER step(1) on purpose, so it cannot pre-empt the synchronous path. When
    -- the take resolves inline (every busted fixture, and TTS whenever the
    -- callback lands in-frame) `reported` is already true by the time this runs,
    -- so the backstop is a no-op whether or not the host defers it. `report`'s
    -- latch makes a late real answer and this one mutually exclusive either way
    -- round.
    if not reported and Wait and Wait.time then
        pcall(Wait.time, function()
            if reported then
                return
            end
            if printToAll then
                printToAll(
                    "[Engine] the deck take for "
                        .. tostring(player_key)
                        .. " never came back from TTS -- treating it as failed so play can continue.",
                    { 1, 0.5, 0.5 }
                )
            end
            report(false)
        end, TAKE_CALLBACK_BACKSTOP_SECONDS)
    end
end

---Single-card convenience wrapper. See Phases.mirror_deck_takes_to_hand.
---@param player_key string
---@param card_name string the card the caller has ALREADY moved logically
function Phases.mirror_deck_take_to_hand(player_key, card_name)
    Phases.mirror_deck_takes_to_hand(player_key, { card_name })
end

-- =========================================================
-- S41 / CA-49: the ORDERED, per-take, NO-SHUFFLE mirror.
-- =========================================================

---Destination name → the Bridge primitive that gets a card there. Looked up by
---NAME at step time, never captured: ten spec files monkey-patch
---`Bridge.take_deck_card_to_hand` after load, and a taker resolved at definition
---time would ignore every one of them.
local NO_SHUFFLE_TAKERS = {
    hand = "take_deck_card_to_hand",
    banish = "take_deck_card_to_banish",
    discard = "take_deck_card_to_discard",
}

---Destination name → the list on State.players[pk] the caller has already moved
---the card into, so a failed take can be undone.
local NO_SHUFFLE_LISTS = {
    hand = "hand",
    banish = "banish",
    discard = "discard",
}

---Mirror a run of deck takes onto the PHYSICAL deck, in order, with NO shuffle.
---
---The sibling of `Phases.mirror_deck_takes_to_hand`, and DELIBERATELY a separate
---function rather than a generalisation of it. Two reasons, both load-bearing:
---ten spec files monkey-patch `Bridge.take_deck_card_to_hand` after load and the
---older wrapper's contract is pinned by them; and that wrapper's bottom-repair
---is only harmless BECAUSE its terminal shuffle resyncs the engine's list from
---the box afterwards. Remove the shuffle and the repair is simply wrong.
---phases.lua's own resolve-and-test note is the standing precedent for declining
---this kind of merge.
---
---WHO NEEDS IT. Choice of Brutality has no shuffle in its printed text, and four
---legacy passives re-read `deck[1]` immediately after their take -- a shuffle
---between the two would make the second read meaningless. They also need cards
---to go somewhere other than the hand, which is why the takes carry a `dest`.
---
---WHAT IT PROMISES.
--- * **Order.** `takes` is in PEEK order (the order the cards sat in the deck,
---   top first) and the takes are issued strictly one after another, each off
---   the previous one's callback. Two takes in flight at once against the same
---   deck is the state that lets a chained second take deal the card the first
---   one just staged.
--- * **No shuffle anywhere.** Not `Bridge.shuffle_deck`, not
---   `Phases._shuffle_deck`, on any path.
--- * **Repair to the TOP.** A failed take's card is pulled back out of the
---   destination list the caller put it in and returned to the top of the deck,
---   with every failure of one run restored in its original relative order.
--- * **`on_done(results)` fires exactly once**, with one entry per take:
---   `{ ok = boolean, guid = string|nil, reason = string|nil, obj = userdata|nil }`.
---   `guid` is the physical card's GUID, which a caller can bind or move later,
---   and `obj` is the card OBJECT the take was handed. 🔴 Prefer `obj` for
---   anything done in the take's own frame: a freshly spawned card is not
---   guaranteed resolvable by `getObjectFromGUID` yet, which is why the Bridge
---   core passes the object to `place` rather than re-resolving it. `obj` is nil
---   on a headless seat and on any failure.
--- * **Headless is OK, collapsed is not.** See `_reason_is_headless`.
--- * **A per-take backstop, latched.** A take whose callback never arrives is
---   repaired and the chain advances anyway after TAKE_CALLBACK_BACKSTOP_SECONDS;
---   a real answer arriving afterwards beacons and mutates nothing. Scheduled
---   AFTER the take call so it can never pre-empt a synchronous callback (the
---   same reasoning the older wrapper's backstop comment gives).
--- * **Never throws.** Reachable from decision callbacks under a continuations
---   drain (G1). Every Bridge call is pcall'd; a throwing take counts as that
---   take failing.
---
---An unknown `dest` fails that take with `reason = "unknown destination"` and
---touches NOTHING -- not even a repair. There is no way to know which list the
---caller put the card in, and guessing would either duplicate the card or delete
---it from somewhere it belonged.
---@param player_key string
---@param takes table[] `{ {name = string, dest = "hand"|"banish"|"discard"}, ... }` in peek order
---@param on_done? fun(results: table[]) one entry per take (`{ok, guid, reason, obj}`), fired exactly once
function Phases.mirror_deck_takes_no_shuffle(player_key, takes, on_done)
    local results = {}
    local reported = false

    local function beacon(msg)
        if printToAll then
            printToAll("[Engine] " .. msg, { 1, 0.5, 0.5 })
        end
    end

    ---One-shot. Every terminal below runs inside a take's own pcall, where a
    ---throw downstream would otherwise let the chain report twice (G7).
    local function report()
        if reported then
            return
        end
        reported = true
        if not on_done then
            return
        end
        -- Defence in depth, and BEACONED rather than silent: this function
        -- promises never to throw, but a swallowed throw means the caller's own
        -- tail may never have run, which is a freeze rather than a cosmetic
        -- failure. Recorded via note_decision_gave_up as well, because that is
        -- the one counter a bot can read -- see the older wrapper's own note.
        local ok_done, done_err = pcall(on_done, results)
        if not ok_done then
            beacon("deck mirror completion callback failed: " .. tostring(done_err))
            if State and State.note_decision_gave_up then
                pcall(State.note_decision_gave_up, "deck_mirror_on_done", "callback_threw")
            end
        end
    end

    if type(takes) ~= "table" or #takes == 0 then
        report()
        return
    end

    -- No Bridge at all: the true headless arm, and every spec written before a
    -- physical fixture existed. The logical move stands.
    if not (Bridge and Bridge.take_deck_card_to_hand) then
        for i = 1, #takes do
            results[i] = { ok = true }
        end
        report()
        return
    end

    ---Names of the takes that failed, in the order they were asked for. They go
    ---back on top TOGETHER at the end of the chain, so their relative order
    ---survives.
    local failed_names = {}

    ---The physical card never left the box (or never made it to its
    ---destination). Undo the logical move the caller already made, so the two
    ---sides still agree.
    ---
    ---🔴 THE RESTORE IS CONDITIONAL ON THE REMOVAL, and that is not bookkeeping
    ---nicety -- it is the difference between repairing a card and MINTING one.
    ---The backstop is five seconds wide, and in those five seconds the player can
    ---legitimately play or discard the card: they are physically holding it. If
    ---the destination list no longer has it, putting the name back on the deck
    ---leaves the engine with two copies where the table has one. The sibling
    ---wrapper carries the same guard (`if removed_from_hand then`); this one was
    ---written without it.
    local function repair(take, reason)
        local list_name = NO_SHUFFLE_LISTS[take.dest]
        local player = State.players and State.players[player_key]
        local list = list_name and player and player[list_name]
        local removed = false
        if type(list) == "table" then
            for k = #list, 1, -1 do
                if list[k] == take.name then
                    table.remove(list, k)
                    removed = true
                    break
                end
            end
        end
        if not removed then
            beacon(
                "could not pull '"
                    .. tostring(take.name)
                    .. "' out of "
                    .. tostring(player_key)
                    .. "'s physical deck ("
                    .. tostring(reason)
                    .. "), and it is no longer in their "
                    .. tostring(take.dest)
                    .. " -- NOT restoring it, because a second copy would be worse than none."
            )
            return
        end
        table.insert(failed_names, take.name)
        beacon(
            "could not pull '"
                .. tostring(take.name)
                .. "' out of "
                .. tostring(player_key)
                .. "'s physical deck ("
                .. tostring(reason)
                .. ") -- the card goes back on top."
        )
    end

    local function step(i)
        if i > #takes then
            -- 🔴 GUARDED, AND THE GUARD IS THE WHOLE TERMINAL. This runs inside
            -- the FIRST take's own pcall (reached through `settle` from the
            -- take's callback), so an unguarded throw out of `Phases._put_on_top`
            -- -- which reads State.players[player_key].deck bare and throws on a
            -- nil seat -- is swallowed with `settled` already latched: `report()`
            -- never runs, `on_done` fires ZERO times and NOTHING is printed. The
            -- sibling defends the same shape with `pcall(final_shuffle)`.
            -- G2: pcall catches throws, not silence.
            if #failed_names > 0 then
                local ok_restore, restore_err = pcall(Phases._put_on_top, player_key, failed_names)
                if not ok_restore then
                    beacon(
                        "could not put "
                            .. tostring(#failed_names)
                            .. " refused card(s) back on "
                            .. tostring(player_key)
                            .. "'s deck: "
                            .. tostring(restore_err)
                    )
                end
            end
            report()
            return
        end

        local take = takes[i] or {}
        local settled = false
        ---Did the BACKSTOP settle this step? A late answer and a taker that
        ---simply calls back twice are different faults and need different words:
        ---"came back after the timeout" sends a reader looking for a timeout that
        ---never armed.
        local gave_up = false
        ---One-shot per step: the take's callback, the backstop and a throw out
        ---of the call can each decide this step's outcome. Advancing twice would
        ---run the rest of the chain twice.
        local function settle(ok, reason, guid, obj)
            if settled then
                return
            end
            settled = true
            results[i] = { ok = ok, reason = reason, guid = guid, obj = obj }
            step(i + 1)
        end

        local taker_name = NO_SHUFFLE_TAKERS[take.dest]
        if type(take.name) ~= "string" or take.name == "" then
            -- A missing NAME, not a missing destination. Same outcome, different
            -- cause, and a caller reading "unknown destination" about a perfectly
            -- good `dest = "hand"` looks in the wrong place.
            beacon(
                "asked to mirror a take with no card name to '"
                    .. tostring(take.dest)
                    .. "' for "
                    .. tostring(player_key)
                    .. " -- nothing was moved."
            )
            settle(false, "no card name", nil)
            return
        end
        if not taker_name then
            beacon(
                "asked to mirror '"
                    .. tostring(take.name)
                    .. "' to '"
                    .. tostring(take.dest)
                    .. "', which is not a destination -- nothing was moved."
            )
            settle(false, "unknown destination", nil)
            return
        end
        local taker = Bridge[taker_name]
        if type(taker) ~= "function" then
            -- That destination's primitive is not loaded: headless for this take
            -- specifically, not a divergence. Beaconed like every other arm --
            -- an `ok` report for a no-op is the one thing none of them may do
            -- silently.
            beacon(
                "no Bridge primitive for the '"
                    .. tostring(take.dest)
                    .. "' destination, so '"
                    .. tostring(take.name)
                    .. "' was moved logically only."
            )
            settle(true, nil, nil)
            return
        end

        local ok_call = pcall(function()
            taker(player_key, take.name, function(success, reason, guid, card_obj)
                if settled then
                    -- This step is already decided. Say so and CHANGE NOTHING --
                    -- but say WHICH of the two it was, because they call for
                    -- different investigations.
                    if gave_up then
                        beacon(
                            "the deck take of '"
                                .. tostring(take.name)
                                .. "' for "
                                .. tostring(player_key)
                                .. " came back after the timeout -- the decks may now disagree."
                        )
                    else
                        beacon(
                            "the deck take of '"
                                .. tostring(take.name)
                                .. "' for "
                                .. tostring(player_key)
                                .. " answered twice -- the second answer was ignored."
                        )
                    end
                    return
                end
                if success then
                    settle(true, nil, guid, card_obj)
                    return
                end
                if _reason_is_headless(reason) then
                    settle(true, nil, nil)
                    return
                end
                repair(take, reason)
                settle(false, reason, nil)
            end)
        end)
        if not ok_call and not settled then
            -- The take threw rather than reporting. The card's fate is unknown,
            -- which for a caller about to act on it is the same answer as a
            -- refusal: do not.
            repair(take, "the take threw")
            settle(false, "the take threw", nil)
            return
        end

        -- 🔴 AFTER the call, on purpose. When the take resolves inline (every
        -- busted fixture, and TTS whenever the callback lands in-frame) `settled`
        -- is already true by the time this runs, so the backstop is a no-op
        -- whether or not the host defers it.
        if not settled and Wait and Wait.time then
            pcall(Wait.time, function()
                if settled then
                    return
                end
                gave_up = true
                beacon(
                    "the deck take of '"
                        .. tostring(take.name)
                        .. "' for "
                        .. tostring(player_key)
                        .. " never came back from TTS -- treating it as failed so play can continue."
                )
                repair(take, "the take never came back from TTS")
                settle(false, "take callback never arrived", nil)
            end, TAKE_CALLBACK_BACKSTOP_SECONDS)
        end
    end

    step(1)
end

---"Keep one of the cards you peeked, banish the other" -- Choice of Brutality's
---shape, mapped onto the ordered mirror above.
---
---`top_order` is the peek order, and the takes are built in it: the FIRST entry
---equal to `keep_name` goes to the hand, and any entry equal to `banish_name`
---goes to the banish. First-match-only for the keep is what makes two copies of
---one card work -- keep one, banish the other -- rather than sending both to the
---same place. An entry matching neither is not taken at all.
---@param player_key string
---@param top_order string[] the peeked cards, top first
---@param keep_name string the card going to the hand
---@param banish_name string the card being banished
---@param on_done? fun(res: table) `{ keep = boolean, banish = boolean }`, fired once
function Phases.mirror_deck_keep_and_banish(player_key, top_order, keep_name, banish_name, on_done)
    local takes = {}
    local keep_idx, banish_idx
    local keep_claimed = false
    for _, name in ipairs(top_order or {}) do
        if not keep_claimed and name == keep_name then
            keep_claimed = true
            table.insert(takes, { name = name, dest = "hand" })
            keep_idx = #takes
        elseif name == banish_name then
            table.insert(takes, { name = name, dest = "banish" })
            banish_idx = banish_idx or #takes
        end
    end
    Phases.mirror_deck_takes_no_shuffle(player_key, takes, function(results)
        results = results or {}
        local function landed(idx)
            return idx ~= nil and results[idx] ~= nil and results[idx].ok == true
        end
        if on_done then
            on_done({ keep = landed(keep_idx), banish = landed(banish_idx) })
        end
    end)
end

---Shuffle after a named card has been pulled out of the deck by SOMEONE ELSE,
---and drop any copy the physical→logical resync puts back.
---
---The other half of CA-44, and a different problem from the mirror above. Use
---this when the caller has ALREADY arranged the physical take — a deploy with
---`card_source = "deck"`, say — rather than needing one performed. Those
---resolvers must not call `Phases._shuffle_deck`: an independent logical
---Fisher-Yates throws away the very agreement the physical take just bought.
---
---Why a reconcile rather than "shuffle later": the deck take is ASYNCHRONOUS
---(`Bridge.take_deck_card_to_hand`), so at shuffle time the physical deck may still legitimately
---hold the card, and `Bridge.shuffle_deck`'s resync will re-add it to the
---logical deck while its unit is already on the battlefield. The occurrence
---delta is exactly "the take has not landed", so it both drops the phantom and
---is the honest trigger for the warning. The residual — a physical card the
---logical deck no longer lists — is reported rather than repaired: the unit
---exists and nothing here can un-summon it.
---
---Never throws: reachable from a resolver inside a decision callback under a
---continuations drain (the G1 contract).
---⚠️ S37 ADDED A SECOND CALLER WITH A DIFFERENT SHAPE, AND S39 REMOVED IT AGAIN.
---That caller was Call to Arms' EQUIP branch, which had arranged no take at all
----- a deck-sourced equip had no GUID to bind, which was CA-41 -- so `extra` was
---1 by construction and this warned on every cast. CA-41 is closed: the equip
---branch now moves the real card through `Phases.mirror_deck_equip` and takes an
---ordinary guarded shuffle, so nothing reaches this function with a take it never
---made. **The remaining callers all genuinely arrange their own take**, which is
---what the doc above describes.
---
---`what` is kept, and still earns its place: the original caller's message ("its
---unit is on the battlefield") describes a summon, and a beacon that
---misdescribes what happened is worse than none. Any future caller with a
---different fate should pass its own.
---@param player_key string
---@param card_name string the card that should have just left the deck
---@param what? string tag + fate for the beacon, e.g. "[Call to Arms] the item
---  is equipped". Defaults to the summon wording the first caller needs.
function Phases.shuffle_deck_after_take(player_key, card_name, what)
    local function occurrences()
        local player = State.players and State.players[player_key]
        local deck = player and player.deck
        if type(deck) ~= "table" then
            return 0
        end
        local n = 0
        for _, c in ipairs(deck) do
            if c == card_name then
                n = n + 1
            end
        end
        return n
    end

    local before = occurrences()
    if Bridge and Bridge.shuffle_deck then
        pcall(Bridge.shuffle_deck, player_key)
    elseif Phases._shuffle_deck then
        Phases._shuffle_deck(player_key)
    end
    local extra = occurrences() - before
    for _ = 1, extra do
        Phases._remove_from_deck(player_key, card_name)
    end
    if extra > 0 and printToAll then
        printToAll(
            (what or "[Engine] its unit is on the battlefield")
                .. ", but '"
                .. tostring(card_name)
                .. "' is still in "
                .. tostring(player_key)
                .. "'s physical deck box.",
            { 1, 0.5, 0.5 }
        )
    end
    -- S92 (RP-10): the table and State disagree (an extra physical copy).
    if extra > 0 and State and State.note_attention then
        State.note_attention({
            source = "Deck",
            card = card_name,
            seat = player_key,
            class = "desync",
            believed = "not in the deck; a physical copy is still in the deck box",
        })
    end
end

---Shuffle a player's deck for a REFUSAL -- an effect that printed "Shuffle your
---deck" but moved no card -- and do it only while the two decks still agree.
---
---🔴 THE FOURTH CA-44 SHAPE, AND THE ONE WHERE THE OBVIOUS FIX IS THE BUG. Every
---other refusal arm in this engine was closed by swapping a logical
---`Phases._shuffle_deck` for a physical `Bridge.shuffle_deck`, because the table
---is authoritative and the resync makes the two orders identical again. That
---reasoning holds only while the two decks hold the SAME CARDS.
---`_resync_logical_deck_from_physical` (bridge.lua -- the wholesale
---`State.players[player_key].deck = new_deck` assignment at the end of it)
---REPLACES the engine's list with the deck box's contents:
--- * a card the ENGINE lists and the box does not is DELETED -- it is then in no
---   deck, no hand and on no unit;
--- * a card the BOX holds and the engine does not is MINTED -- a second copy of
---   a card that is already in a hand or docked on a unit.
---
---⚠️ THE DIVERGENCE THIS WAS WRITTEN FOR IS GONE (S39 closed CA-41), AND THE
---GUARD STAYS. Barter's terminal used to manufacture BOTH kinds at once on every
---swap -- the returned item entering the engine's deck while its physical card
---stayed docked, the tutored item leaving it while its physical card stayed a
---face in the box -- so converting its five refusal arms to a bare
---`Bridge.shuffle_deck` would have installed five executioners for that state.
---Both sites now move the real cards, and this function is Barter's terminal as
---well as its refusal arms.
---
---It is kept because the CLASS is wider than the one caller that used to produce
---it: a take still in flight, a save/reload inside the window, a future
---logical-only edit, or a deck box that becomes unreadable. A guarded shuffle
---costs nothing when the two decks agree, and the alternative -- rebuilding the
---engine's list from a box it does not match -- deletes and duplicates cards.
---The arms that pass through here are otherwise unreachable from a chair (they
---are scripted-door-only, i.e. Stage-3 bot-facing); `call_to_arms`' no-item
---branch, also guarded here, is fully seat-reachable.
---
---🔴 A COUNT CHECK IS NOT ENOUGH, and `Bridge.deck_card_count` already exists,
---so this is the trap to name. That residual has EQUAL counts -- one card out,
---one card in -- so a count comparison waves the destruction case straight
---through. The check is therefore a MULTISET comparison, via
---`Bridge.deck_card_names`, which derives its names from the same function the
---resync does.
---
---THREE ARMS, and the middle one is the whole point:
--- * no physical deck OBJECT at all -> logical Fisher-Yates, report true. The
---   headless case (busted, a Deck-Importer game before unpack). With no
---   physical layer the engine's list IS the deck, and refusing here would turn
---   the card into a no-op that still charges echo -- the same distinction
---   `Bridge.shuffle_deck` itself draws in its own no-deck fallback.
--- * the box readable and the two decks AGREE as a multiset -> Bridge.shuffle_deck,
---   report true.
--- * the box unreadable, empty, or DISAGREEING -> do nothing at all, print one
---   amber line naming the caller and the gap, report false.
---
---⚠️ THE THIRD ARM DESCRIBES THE READ THIS FUNCTION TAKES, not the whole
---operation. If the box is readable here and becomes unreadable a moment later,
---`Bridge.shuffle_deck`'s own resync fails and IT falls back to a logical
---Fisher-Yates -- so the two orders diverge and this function still reports
---true, because nothing threw. That window is TTS's, not this guard's, and
---closing it would mean not delegating to `Bridge.shuffle_deck` at all; stated
---here rather than papered over.
---
---There is deliberately NO logical-shuffle fallback on disagreement: permuting
---the logical side of an already-divergent pair is strictly worse than leaving
---it, because it destroys the index correspondence that is the only thing still
---partly true. The cost of the refusal is that a card printed "Shuffle your
---deck" and did not; the cost of the alternative is a card leaving the game.
---
---Never throws: every Bridge call is pcall'd. Reachable from a spell resolver
---inside a decision callback running under a continuations drain (the G1
---contract).
---@param player_key string
---@param why? string caller tag for the beacon, e.g. "[Barter] the named card is
---  not in your deck". Each call site should pass its OWN, because these arms are
---  otherwise indistinguishable from each other in a chat log.
---@return boolean shuffled
function Phases.shuffle_deck_if_synced(player_key, why)
    -- S244: a lesson plays a fixed hand: no shuffle, its cards on top instead.
    if why == "[Setup] opening shuffle" and rawget(_G, "Lesson") and Lesson.on then
        if Lesson.on_opening_shuffle then
            return Lesson.on_opening_shuffle(player_key)
        end
        return true
    end
    local deck_obj
    if Bridge and Bridge._resolve_deck then
        local ok_deck, resolved = pcall(Bridge._resolve_deck, player_key)
        if ok_deck then
            deck_obj = resolved
        end
    end
    if not deck_obj then
        -- Headless: the logical deck IS the deck.
        Phases._shuffle_deck(player_key)
        return true
    end

    ---🔴 THE ARM SUPPLIES THE WHOLE CLAUSE, and it must, because only two of the
    ---four refusals have MEASURED a disagreement. The first version of this
    ---hardcoded "'s engine deck and deck box do not agree (<reason>)" around
    ---every arm, so a deck box that had merely collapsed to a bare Card printed
    ---"the engine deck and deck box do not agree (the deck box could not be
    ---read)" over two decks that agreed perfectly. This codebase already ruled
    ---on that distinction once, in bridge.lua's own reinsert check: a READ FAULT
    ---must not be reported as a legitimate divergence, because the remedy for
    ---the two is different and the second one reads as a defect in the cards.
    ---@param what_is_wrong string the full middle clause, e.g. "engine deck and
    ---  deck box do not agree (30 cards vs 29)"
    ---@return boolean
    local function refuse(what_is_wrong)
        if printToAll then
            printToAll(
                (why or "[Engine] a shuffle was requested")
                    .. ", but "
                    .. tostring(player_key)
                    .. "'s "
                    .. what_is_wrong
                    .. " -- the shuffle is SKIPPED, because rebuilding the engine's deck from a "
                    .. "deck box it does not match destroys and duplicates cards.",
                { 1, 0.5, 0.5 }
            )
        end
        return false
    end

    local physical
    if Bridge and Bridge.deck_card_names then
        local ok_names, names = pcall(Bridge.deck_card_names, player_key)
        if ok_names then
            physical = names
        end
    end
    if type(physical) ~= "table" or #physical == 0 then
        return refuse("deck box could not be read, so the two decks could not be compared at all")
    end

    local player = State.players and State.players[player_key]
    local logical = player and player.deck
    if type(logical) ~= "table" then
        return refuse("engine holds no deck list to compare the deck box against")
    end
    if #logical ~= #physical then
        return refuse(
            "engine deck and deck box do not agree ("
                .. tostring(#logical)
                .. " cards vs "
                .. tostring(#physical)
                .. ")"
        )
    end

    local counts = {}
    for _, name in ipairs(logical) do
        counts[name] = (counts[name] or 0) + 1
    end
    for _, name in ipairs(physical) do
        local n = (counts[name] or 0) - 1
        if n < 0 then
            -- Equal totals, different cards: exactly the post-swap residual a
            -- count check cannot see.
            return refuse(
                "engine deck and deck box do not agree (the deck box holds a '"
                    .. tostring(name)
                    .. "' the engine does not)"
            )
        end
        counts[name] = n
    end

    local ok_shuffle = pcall(Bridge.shuffle_deck, player_key)
    if not ok_shuffle then
        return refuse("deck box shuffle faulted part-way, so the two decks can no longer be assumed to match")
    end
    return true
end

---Is there a physical deck box for this player at all?
---
---The headless test the two S39 mirrors open with. "No deck OBJECT" is a
---DIFFERENT situation from "the deck exists and refused", and collapsing the two
---is a real bug in both directions -- see Phases.mirror_deck_top_reorder's three
---outcomes.
---
---⚠️ NOT "spelled once" -- the first draft of this block said so and the review
---round measured otherwise. Three older sites still inline the same
---resolve-and-test (`mirror_deck_takes_to_hand`, `shuffle_deck_if_synced`,
---`mirror_deck_top_reorder`), because each keeps the resolved `deck_obj` for
---something afterwards and this helper deliberately does not hand it back.
---Folding them in would mean either returning the object -- which invites a
---caller to hold a wrapper across a frame, the stale-userdata hazard this
---codebase caches GUIDs to avoid -- or a second resolve per call. Left alone on
---purpose; recorded so the next reader does not "finish" the refactor.
---
---⚠️ S42: THE NARROW PREDICATE, KEPT AS A BUILDING BLOCK, NOT AS EITHER
---MIRROR'S GATE. It answers "does a deck BOX resolve", which is NOT the same
---question as "does this seat have a deck" -- a collapsed box degenerates into
---a bare Card this test cannot see (below). Both `Phases.mirror_deck_equip` AND
---`Phases.mirror_deck_unequip` open on `_deck_or_lone_card_present` instead
---(the session ruling on 2026-09-15 widened the second mirror too, reversing
---Task D's original asymmetry -- see that function's doc block for why). This
---helper survives only as `_deck_or_lone_card_present`'s own fallback arm when
---`Bridge.deck_is_present` is missing.
---@param player_key string
---@return boolean
local function _has_deck_object(player_key)
    if not (Bridge and Bridge._resolve_deck) then
        return false
    end
    local ok_deck, resolved = pcall(Bridge._resolve_deck, player_key)
    return (ok_deck and resolved) and true or false
end

---The WIDE presence test: a deck box, or the bare Card a collapsed box left at
---the seat's deck home.
---
---🔴 S42. `_has_deck_object` above cannot tell "this seat has no physical layer
---at all" (headless -- busted, a Deck-Importer game before unpack -- where the
---logical move rightly stands) from "the box has collapsed into a bare Card
---lying at the home" (a real deck, one card, and the card MUST move). TTS
---collapses a one-card remainder into a `Card`, and `Bridge._resolve_deck`'s
---zone-scan fallback is Deck-only, so the second reads as the first. A
---deck-sourced equip off the LAST card of a deck therefore reported SUCCESS,
---docked nothing, bound no GUID and printed nothing -- CA-41's own silent
---failure mode -- and it made the whole shape-(i) arm of
---`Bridge.take_deck_card_to_attachment_slot` dead code in the live game.
---
---🔴 `mirror_deck_unequip` NOW USES THIS TOO (session ruling, 2026-09-15,
---overturning Task D's original asymmetry). ⚠️ THE PARAGRAPH THAT FOLLOWS IS
---HISTORY, NOT TODAY'S BEHAVIOUR -- read the S44 block below it for what the
---primitive actually does now. Task D measured that
---`Bridge.move_attachment_card_to_deck` refused a collapsed box before it
---touched anything -- once on a nil resolve, once on a resolve that was not
---type "Deck" -- and left the unequip gate narrow on the theory that opening it
---onto a primitive that could not do the job bought nothing but a beacon. The
---ruling: it buys more than that. With the narrow gate, a Barter swap on a
---collapsed box reported headless SUCCESS for the returned half while the
---physical card stayed docked on a unit that no longer carried it -- and a later
---resync deleted that card from the game outright (the S39 measurement, CA-41's
---other half). With the wide gate the primitive's refusal surfaced as `false`,
---and Barter's sole call site (spells.lua ~6848-6868) rolled the WHOLE swap back
---with a player-visible "the swap is off". A visible refusal beats a silent card
---loss -- this codebase's Finding-6 doctrine, applied here too, and it is still
---what a `false` buys.
---
---🔴 S44 / D-18: THE PRIMITIVE HAS SINCE LEARNED TO FOLD, and this block
---predicted the shape of that correctly -- the gate did not change, only the
---primitive's own report did. `Bridge.move_attachment_card_to_deck` now
---regroups a collapsed box with its lone Card (name-agnostically, and
---synchronously, re-registering the formed Deck) rather than refusing it, so
---the ordinary collapsed-box swap now reports SUCCESS here instead of taking
---the player-visible rollback above. That rollback is still exactly what a
---`false` buys, for every failure the regroup cannot recover from.
---
---🔴 AND THE UNEQUIP DIRECTION ONLY REACHES ANY OF THAT BECAUSE ITS CALLER
---PUSHES AFTER THE MIRROR (S42 review round F1). `Bridge.deck_is_present`
---corroborates a lone Card against the engine's own deck list and refuses it
---whenever the list holds more than one entry. Barter used to insert `returned`
---on the line ABOVE its mirror call, with the tutored item still listed, so the
---list held two entries here, this predicate answered false and the widened gate
---was INERT at the only production call site -- the paragraph above described an
---outcome that could not occur in the game. The insert now happens after a
---truthy mirror; see `_lone_deck_card_at_home`'s block in bridge.lua for the
---contract, and spec/s42_barter_collapse_spec.lua for the regression that drives
---the whole resolver over a collapsed box.
---@param player_key string
---@return boolean
local function _deck_or_lone_card_present(player_key)
    if Bridge and Bridge.deck_is_present then
        local ok_present, present = pcall(Bridge.deck_is_present, player_key)
        return (ok_present and present) and true or false
    end
    return _has_deck_object(player_key)
end

---One amber line, never a throw. Both wrappers below are reachable from a spell
---resolver inside a decision callback under a continuations drain (G1).
---@param line string
local function _mirror_beacon(line)
    if printToAll then
        printToAll(line, { 1, 0.5, 0.5 })
    end
end

---Mirror a DECK-SOURCED EQUIP onto the table: pull the tutored card out of the
---deck box, dock it under the bearer, and bind it to the attachment entry the
---caller has already appended.
---
---🔴 THIS IS CA-41's MISSING HALF. Two resolvers equip an attachment straight
---out of the deck (`barter`, `call_to_arms`), and until S39 neither had any
---physical mirror at all: the item was docked on a unit in the ENGINE while its
---card stayed a face inside the deck box, so a later `Bridge.shuffle_deck`
---resync MINTED a second copy of a card someone was already wearing.
---
---🔴 CALL THIS AFTER THE LOGICAL EQUIP, and the ordering is not a preference --
---it is circular and this codebase solved it once already.
---`Bridge._compute_attachment_target` derives the dock offset from
---`#unit.attachments`, so the equip must land first, and the card is only
---identified by the move that follows it. Reforge (Phases' skill flow above) is
---exactly that shape; this is Reforge with the source pile changed.
---
---🔴 THE TAIL-NAME CHECK COMES BEFORE THE TAKE, deliberately. Reforge does it
---after, because its card is already out of the discard by then; here a
---mismatch must refuse while the card is still safely in the box, so the
---caller's abort leaves the two decks in agreement. "The equip reported valid"
---does not prove an entry was appended -- equip refuses on Clumsy and on a full
---slot -- and binding an unchecked tail staples this card's GUID onto an
---attachment that was ALREADY there, whose own card is elsewhere on the table.
---
---THREE OUTCOMES, the same distinction Bridge.shuffle_deck itself draws:
--- * NO DECK AT ALL -> true, and `on_done(true)`. The headless case (busted, a
---   Deck-Importer game before unpack). With no physical layer the logical
---   equip IS the state; refusing would turn the card into a no-op that still
---   charges echo.
---   ⚠️ S42: "no deck at all" is `_deck_or_lone_card_present`, NOT "no deck
---   box". A box TTS has collapsed into a bare Card at the deck home is a deck
---   with one card left, and this used to fall in here -- reporting success,
---   docking nothing and binding no GUID over a card lying in plain sight.
--- * the take issued -> true, GUID bound. Including off that collapsed box: the
---   primitive docks the lone Card itself, synchronously, with no takeObject.
--- * anything else -> false plus one amber line tagged by the caller.
---
---`on_done(success)` fires exactly once on every path, from takeObject's own
---callback on the physical path -- so a caller can run its terminal shuffle
---once the deck box has ACTUALLY changed. Shuffling beside the take instead
---resyncs the card straight back.
---Never throws.
---@param player_key string
---@param unit_id string the bearer, whose attachments list already ends in `card_name`
---@param card_name string
---@param why? string caller tag for the beacon, e.g. "[Barter] the tutored item"
---@param on_done? fun(success: boolean)
---@return boolean mirrored
function Phases.mirror_deck_equip(player_key, unit_id, card_name, why, on_done)
    local reported = false
    ---One-shot. The Bridge primitive owns the completion on the physical path;
    ---this latch is what makes a throw out of the CALL, and the headless arm,
    ---report exactly once as well.
    local function report(success)
        if reported then
            return
        end
        reported = true
        if on_done then
            pcall(on_done, success)
        end
    end
    local tag = why or "[Engine] a deck-sourced equip"

    -- S42: the WIDE predicate. A box that has collapsed to a bare Card at the
    -- deck home is still a deck, and the primitive below has known how to dock
    -- that card since Task A; the narrow `_has_deck_object` was what kept that
    -- arm unreachable. See `_deck_or_lone_card_present`.
    if not (Bridge and Bridge.take_deck_card_to_attachment_slot) or not _deck_or_lone_card_present(player_key) then
        report(true)
        return true
    end

    local unit = State.units and State.units[unit_id]
    local names = unit and unit.attachments
    -- Covers `#nil` too: a unit with no attachments list fails the comparison
    -- instead of throwing.
    if not (names and names[#names] == card_name) then
        _mirror_beacon(
            tag
                .. ", but "
                .. tostring(unit_id)
                .. " is not carrying '"
                .. tostring(card_name)
                .. "' -- nothing was pulled out of the deck box."
        )
        report(false)
        return false
    end

    local ok_call, moved, guid, reason =
        pcall(Bridge.take_deck_card_to_attachment_slot, player_key, card_name, unit_id, report)
    if not ok_call then
        _mirror_beacon(tag .. ", but the deck take faulted (" .. tostring(moved) .. ").")
        report(false)
        return false
    end
    if not moved then
        -- The primitive has already reported through `report`; the latch makes
        -- this line a no-op rather than a second answer.
        _mirror_beacon(
            tag
                .. ", but '"
                .. tostring(card_name)
                .. "' could not be pulled out of "
                .. tostring(player_key)
                .. "'s deck box ("
                .. tostring(reason)
                .. ")."
        )
        report(false)
        return false
    end

    if guid and EffectRegistry and EffectRegistry.bind_attachment_guid then
        EffectRegistry.bind_attachment_guid(unit_id, #names, guid)
    end
    return true
end

---Mirror an UNEQUIP whose item goes back into the deck onto the table: lift the
---docked card off the bearer and merge it into the deck box.
---
---🔴 CA-41's OTHER HALF, AND THE WORSE ONE. Barter's swap puts the bearer's own
---item into the engine's deck while its physical card stayed docked under a
---unit that no longer carries it -- so a later resync, which rebuilds the
---engine's list FROM the box, DELETED that card from the game outright.
---
---THREE OUTCOMES:
--- * NO DECK AT ALL -> true. Headless; the engine's list IS the deck.
---   ⚠️ S42 (session ruling, 2026-09-15): WIDENED to `_deck_or_lone_card_present`,
---   matching `Phases.mirror_deck_equip` above -- Task D's original asymmetry is
---   reversed. A collapsed box (a bare Card resting at the deck home) no
---   longer reads as headless here: the gate lets the call through instead of
---   reporting a silent headless success, which is what a later resync turned
---   into a deleted card.
---   🔴 S44 / D-18 UPDATED THE OUTCOME. This bullet used to say the primitive
---   "refuses it cleanly, before touching the docked card", and that "that
---   refusal is the intended outcome UNTIL the primitive learns to regroup a
---   collapsed box's lone Card". IT HAS LEARNED.
---   `Bridge.move_attachment_card_to_deck` now REGROUPS the collapsed box with
---   its lone Card -- name-agnostically, synchronously, re-registering the
---   formed Deck -- so the ordinary collapsed-box unequip lands in the "moved
---   and VERIFIED" arm and reports `true`. The refusal arm below is still
---   reached for whatever the regroup cannot recover from. See
---   `_deck_or_lone_card_present`'s doc block for the full reasoning.
--- * the card moved and was VERIFIED into the box -> true.
--- * unbound, unresolvable, or not verified in the box -> false plus one amber
---   line. UNBOUND is not an error case to be embarrassed about: it is the
---   normal state of anything a two-arg equip put on a unit, which is every
---   item Barter equipped before this landed and every item in a save older
---   than S27. The caller must be able to tell that apart from "the move
---   failed", because both mean "do not proceed", and only one is a defect.
---   ⚠️ A COLLAPSED BOX no longer lands here as a matter of course -- since
---   S44 / D-18 the primitive regroups it and reports success (see the first
---   bullet). It reaches this arm only if the regroup itself fails.
---Never throws.
---@param player_key string deck box that should receive the card
---@param unit_id string the bearer it came off, for the beacon
---@param card_name string for the beacon
---@param guid string|nil the card bound to that attachment, if any
---@return boolean mirrored
function Phases.mirror_deck_unequip(player_key, unit_id, card_name, guid)
    if not (Bridge and Bridge.move_attachment_card_to_deck) or not _deck_or_lone_card_present(player_key) then
        return true
    end

    if type(guid) ~= "string" or guid == "" then
        _mirror_beacon(
            "[Engine] '"
                .. tostring(card_name)
                .. "' came off "
                .. tostring(unit_id)
                .. " but is not bound to a physical card, so nothing could be returned to "
                .. tostring(player_key)
                .. "'s deck box."
        )
        return false
    end

    local ok_call, moved, reason = pcall(Bridge.move_attachment_card_to_deck, player_key, guid)
    if not ok_call then
        _mirror_beacon(
            "[Engine] returning '" .. tostring(card_name) .. "' to the deck box faulted (" .. tostring(moved) .. ")."
        )
        return false
    end
    if not moved then
        _mirror_beacon(
            "[Engine] '"
                .. tostring(card_name)
                .. "' could not be returned to "
                .. tostring(player_key)
                .. "'s deck box ("
                .. tostring(reason)
                .. ")."
        )
        return false
    end
    return true
end

---Mirror a top-of-deck REARRANGEMENT onto the physical deck, and report whether
---the caller may now perform its logical half.
---
---The third CA-44 shape, and the only one that moves no card out of the deck at
---all. Rewrite Destiny peeks the top two and re-places both; every arm of it
---used to mutate the Lua array only, so from the next draw onward the engine's
---new top card and the physical deck's top card were different cards --
---`Phases._peek_top` and the top-reorder primitives read POSITION, and
---`Bridge.shuffle_deck`'s resync rebuilds the engine list wholesale from the
---box -- so the two orders have to agree even though `Bridge.draw_card` itself
---takes by NAME since S40.
---
---🔴 THREE OUTCOMES, NOT TWO. The distinction is Bridge.shuffle_deck's own
---(`Bridge.shuffle_deck`) and collapsing it is a real bug in both directions:
--- * no deck OBJECT at all -> `true`. The headless case, and every spec written
---   before a physical fixture existed. There is no physical layer to diverge
---   from, so the logical reorder IS the state; refusing here would turn the
---   card into a no-op that still charges echo.
--- * the physical op performed -> `true`.
--- * the physical op REFUSED -> `false` plus the reason. Finding-6 doctrine
---   (`Bridge.move_deck_top_to_bottom`'s drop-below arm): pairing a logical reorder with a physical half
---   that silently no-opped desyncs the two decks permanently, which is worse
---   than the card doing nothing.
---
---⚠️ THE SMALL-DECK FLOOR, STATED PRECISELY -- it is not one number. TTS collapses
---the remainder of a deck into a `Card` with a NEW GUID once a take would leave
---one behind, which strands the cached deck reference (`Bridge.move_deck_top_to_bottom`), so
---every primitive here refuses rather than risk it:
--- * `both_top_swap`, `bottom_first`, `bottom_second`, `bottom` need 3 cards;
--- * `both_bottom` needs FOUR, because its second take runs while the first card
---   is still out of the deck and would present the floor with one fewer.
---
---Below those floors the identity short-circuit above absorbs the arrangements
---that could not have changed anything anyway, so what actually reaches a
---refusal is small: `both_top_swap` / `bottom_first` on 2 cards, and
---`both_bottom` on 3 -- all genuine reorders. Rewrite Destiny prints and touches
---nothing for those. Bounded and honest; the alternative is a permanent desync.
---
---Never throws: reachable from a spell resolver inside a decision callback
---running under a continuations drain (the G1 contract).
---@param player_key string
---@param choice string one of both_top | both_top_swap | bottom_first |
---  bottom_second | both_bottom (2-card window) or top | bottom (1-card window)
---@return boolean apply_logical
---@return string|nil reason set only when apply_logical is false
---@return fun()|nil settle a reconcile the caller MUST invoke immediately after
---  its own logical half, when present (only `both_bottom` returns one). See
---  that arm for why it is a thunk and not a scheduled call.
function Phases.mirror_deck_top_reorder(player_key, choice)
    local deck_obj
    if Bridge and Bridge._resolve_deck then
        local ok_deck, resolved = pcall(Bridge._resolve_deck, player_key)
        if ok_deck then
            deck_obj = resolved
        end
    end
    if not deck_obj then
        return true
    end

    -- 🔴 IDENTITY ARRANGEMENTS SHORT-CIRCUIT, and the deck SIZE is part of which
    -- ones those are. `both_top` / `top` put the peeked cards back exactly where
    -- they were at any size; on a deck of two, `bottom_second` and `both_bottom`
    -- also produce the same deck ([c1,c2] either way), and on a deck of one
    -- every arrangement does, because top and bottom are the same card.
    --
    -- Without this they fall into the primitives' small-deck floor and are
    -- REFUSED -- which charges the seat a full cast (echo is deducted in
    -- Spells.play_spell, before the resolver) and prints "the top of the deck
    -- could not be rearranged" for an operation that was never going to move a
    -- card. `bottom_first` and `both_top_swap` on two cards are genuine swaps
    -- and are deliberately NOT in this set; those still refuse.
    --
    -- 🔴 THE SIZE IS READ OFF THE PHYSICAL DECK, NOT State. This is a question
    -- about what the TABLE can do, and this module's whole premise is that the
    -- two lists can disagree. (The example this used to cite was CA-41's
    -- guaranteed length divergence after a deck-sourced equip; S39 closed that,
    -- but the premise is unchanged -- a take in flight, a save/reload, or an
    -- unreadable box all produce it.) Answering it from `State.players[pk].deck` would let a
    -- logical size of 2 short-circuit a physically larger deck: `true` returned
    -- with no physical work done at all, and the logical half committed. Falls
    -- back to the engine's count only when the physical one cannot be read --
    -- and that read is guarded, because this function is documented "never
    -- throws" and is reached from inside a continuations drain.
    local deck_size = Bridge and Bridge.deck_card_count and Bridge.deck_card_count(player_key)
    if not deck_size then
        local player = State.players and State.players[player_key]
        deck_size = (player and player.deck and #player.deck) or 0
    end
    if choice == "both_top" or choice == "top" or deck_size <= 1 then
        return true
    end
    if deck_size == 2 and (choice == "bottom_second" or choice == "both_bottom") then
        return true
    end

    -- 🔴 A MISSING PRIMITIVE IS A REFUSAL, NOT A PERMISSION. These branches used
    -- to `return true` -- but we only reach them with a live deck OBJECT already
    -- resolved above, so returning true there permits exactly the unmirrored
    -- logical half that the unknown-arrangement branch at the bottom of this
    -- function refuses loudly. Same situation, opposite answer, in one function.
    if choice == "both_top_swap" then
        if not (Bridge and Bridge.swap_deck_top_two) then
            return false, "Bridge.swap_deck_top_two is not loaded"
        end
        return Bridge.swap_deck_top_two(player_key)
    end

    if choice == "bottom_first" or choice == "bottom" then
        if not (Bridge and Bridge.move_deck_top_to_bottom) then
            return false, "Bridge.move_deck_top_to_bottom is not loaded"
        end
        return Bridge.move_deck_top_to_bottom(player_key)
    end

    if choice == "bottom_second" then
        if not (Bridge and Bridge.move_deck_second_to_bottom) then
            return false, "Bridge.move_deck_second_to_bottom is not loaded"
        end
        return Bridge.move_deck_second_to_bottom(player_key)
    end

    if choice == "both_bottom" then
        if not (Bridge and Bridge.move_deck_top_two_to_bottom) then
            return false, "Bridge.move_deck_top_two_to_bottom is not loaded"
        end
        local performed, reason = Bridge.move_deck_top_two_to_bottom(player_key)
        if not performed then
            return false, reason
        end
        -- Both takes are already issued; only their MERGE ORDER is undecided,
        -- and the card permits either. Reconcile once physics has settled so the
        -- engine's list matches whichever order happened.
        --
        -- 🔴 HANDED BACK AS A THUNK RATHER THAN SCHEDULED HERE, because the
        -- reconcile MUST run after the caller's logical half, and this function
        -- returns before it. Scheduling it here made the ordering depend on
        -- Wait.frames actually deferring -- which it does in TTS and does NOT in
        -- spec/tts_mock.lua, where the callback runs inline. That is not merely
        -- a test artefact: it resynced the engine's list from the already-moved
        -- physical deck and the resolver then bottomed the WRONG two cards on
        -- top of it. An explicit thunk cannot be reordered by anyone's Wait
        -- semantics.
        return true,
            nil,
            function()
                Phases.schedule_deck_reorder_settle(player_key, #State.players[player_key].deck)
            end
    end

    -- An arrangement nobody here knows how to mirror. Refuse loudly rather than
    -- returning true and letting the logical half run unmirrored -- the exact
    -- silent desync this function exists to close.
    return false, "unknown arrangement '" .. tostring(choice) .. "'"
end

---Reconcile the engine's deck list with the physical deck after a reorder whose
---landing order physics decided.
---
---Only Rewrite Destiny's `both_bottom` needs this: it drops two cards below the
---deck at once and TTS decides which merges lower. The card permits either, so
---the engine adopts whichever happened rather than insisting on one.
---
---⚠️ `expected_count` is what stops this from being destructive. While the two
---cards are in flight they are genuinely absent from ContainedObjects, and a
---resync at that moment would delete them from the engine's list. Refusing until
---the count matches is the safe direction: the worst case of refusing is that
---the bottom two cards sit in the opposite order to the engine's record, which
---is visible only on the last two draws of a deck; the worst case of resyncing
---early is two cards destroyed.
---Never throws.
---@param player_key string
---@param expected_count integer the deck size once both cards have landed
---@return boolean settled
function Phases.settle_deck_reorder(player_key, expected_count)
    if not (Bridge and Bridge.resync_logical_deck) then
        return false
    end
    expected_count = expected_count or #State.players[player_key].deck
    local ok, settled = pcall(Bridge.resync_logical_deck, player_key, expected_count)
    return ok and settled == true
end

---Schedule Phases.settle_deck_reorder behind the physics-merge settle interval.
---
---60 frames is bridge.lua's established settle wait for "let a physical move
---finish before touching the object again" (bridge.lua:3273, 6971 -- those are
---re-locks after a setPositionSmooth rather than merges, so this is the same
---ORDER of delay rather than the same measurement).
---
---⚠️ A parked Wait does not survive a save/reload (G2). If that happens the
---reconcile is simply lost, and the residue is bounded to the two bottom cards
---possibly being in the opposite order to the engine's record -- not a wholesale
---desync, because both cards did reach the bottom either way.
---@param player_key string
---@param expected_count integer
function Phases.schedule_deck_reorder_settle(player_key, expected_count)
    local function settle()
        Phases.settle_deck_reorder(player_key, expected_count)
    end
    if Wait and Wait.frames then
        Wait.frames(function()
            pcall(settle)
        end, 60)
    else
        pcall(settle)
    end
end

---Peek at the top N cards of a player's deck (non-destructive).
---@param player_key string
---@param count number
---@return string[] copies of top N card names
function Phases._peek_top(player_key, count)
    local deck = State.players[player_key].deck
    local result = {}
    for i = 1, math.min(count, #deck) do
        table.insert(result, deck[i])
    end
    return result
end

---Search a player's deck for cards matching a filter function (non-destructive).
---@param player_key string
---@param filter_fn function(card_name: string): boolean
---@return string[] matching card names
function Phases._search_deck(player_key, filter_fn)
    local deck = State.players[player_key].deck
    local result = {}
    for _, card_name in ipairs(deck) do
        if filter_fn(card_name) then
            table.insert(result, card_name)
        end
    end
    return result
end

---Remove the first occurrence of a card from a player's deck.
---@param player_key string
---@param card_name string
---@return string|nil The removed card name, or nil if not found
function Phases._remove_from_deck(player_key, card_name)
    local deck = State.players[player_key].deck
    for i, c in ipairs(deck) do
        if c == card_name then
            return table.remove(deck, i)
        end
    end
    return nil
end

---Put cards on the bottom of a player's deck.
---@param player_key string
---@param cards string[] Card names to append
function Phases._put_on_bottom(player_key, cards)
    local deck = State.players[player_key].deck
    for _, card_name in ipairs(cards) do
        table.insert(deck, card_name)
    end
end

---Put cards on the top of a player's deck (preserving order: first in list = top of deck).
---@param player_key string
---@param cards string[] Card names to prepend
function Phases._put_on_top(player_key, cards)
    local deck = State.players[player_key].deck
    for i = #cards, 1, -1 do
        table.insert(deck, 1, cards[i])
    end
end

---Count occurrences of a card in a player's logical deck. Used by the summon
---mirror below to detect that Bridge.shuffle_deck's physical→logical resync has
---put back a card the engine already handed to the battlefield.
---@param player_key string
---@param card_name string
---@return integer
local function _deck_occurrences(player_key, card_name)
    local player = State.players and State.players[player_key]
    local deck = player and player.deck
    if not deck then
        return 0
    end
    local n = 0
    for _, c in ipairs(deck) do
        if c == card_name then
            n = n + 1
        end
    end
    return n
end

---Physical mirror for "a card leaves your DECK to become a unit on the
---battlefield" — Call Spellbound's Deploy branch.
---
---WHY THIS EXISTS. That branch used to run Phases._shuffle_deck (a logical-only
---Fisher-Yates) and nothing physical at all. The divergence was permanent: the
---physical deck kept the card AND its original order, while the logical deck
---lost the card AND got reshuffled. Before S40 Bridge.draw_card popped the
---logical top and took the PHYSICAL top, so from the next draw onward the player
---was handed a different card than the engine believed it had drawn (it takes by
---NAME now; the peeks and the resync still read the physical order). Same
---divergence class as
---setup.lua:726-757, and precisely what the Stage 2 mulligan fix was about.
---
---WHICH PRIMITIVE, AND WHY. There is no "deck → deployed-card area" primitive in
---Bridge, and this module deliberately does not grow one: raw takeObject /
---getData / ContainedObjects work belongs to bridge.lua, and re-implementing it
---here would duplicate the degenerate-single-card-deck collapse, the face-down
---rotation quirk (y=90, not y=180) and the taken-card rollback that
---Bridge.take_deck_card_to_hand already carries and that have been verified live.
---So this composes the two public primitives that DO exist:
---
---  1. `Bridge.take_deck_card_to_hand` — the only primitive that removes a NAMED
---     card from the physical deck. It lands the card in the owner's hand zone.
---  2. `Bridge.discard_hand_card_by_name` — moves it straight back out of the
---     hand zone, onto the discard pile.
---
---The hand zone is a transit stop, never a destination, because something
---REBUILDS the logical hand from the physical zone — and a card left parked
---there would be minted into the player's hand as a free extra copy of a unit
---already standing on the battlefield, which is worse than the bug being fixed.
---
---⚠️ The reader used to be a pre-prompt resync in `main.lua`'s
---`State._on_pending_decision`. **S28 Stage C DELETED that call site** (it had
---been inert since it was written — its `type(_G.Player) ~= "table"` gate could
---never pass in TTS — and repairing the gate would have made it harmful, since
---it fires while a card may be physically mid-flight out of the hand zone and
---so truncates a SHORT hand, which no zero-guard can catch). The argument above
---does NOT survive it in the form it was written: by the end of S28 there is
---**no reader left at all** that rebuilds a logical hand from a physical zone.
---`Bridge.detect_zone_card`'s recovery path was deleted too (it produced three
---data-loss findings the day it was switched on), and
---`Bridge.resync_hand_from_physical` now has no production caller.
---
---So the *hazard* below currently has no mechanism — but the RULE stands, and
---this note is why: reintroduce any automatic physical→logical hand rebuild and
---a card parked in the hand zone becomes a free extra copy again. Keep routing
---through the discard. The
---discard pile has no such reader (Necromancy / Reforge / Spell Recall all gate
---on the LOGICAL discard list first), and it is where the card is headed anyway:
---Combat.process_defeat inserts the name into the logical discard but cannot move
---the card physically, because a summoned unit has no `card_guid`. Parking it
---there now makes the two piles CONVERGE on defeat instead of diverging further.
---
---Step 2 is deferred and retried, because hand-zone membership only updates on a
---physics tick: a same-frame getHandObjects() cannot see a card that
---Bridge._place_card_obj_in_hand has just setPositionSmooth'd toward the zone.
---Step 1 — the half that actually repairs the deck — does not depend on step 2.
---
---The shuffle runs LAST and unconditionally, because Bridge.shuffle_deck rebuilds
---the logical deck FROM the physical one; running it before the card is out would
---put it straight back. The occurrence reconcile that follows covers the failure
---path: if the physical take failed the card is still in the physical deck, the
---resync re-adds it logically, and the engine would then hold a card that is
---simultaneously a unit on the table. Dropping the re-added copy keeps the logical
---side honest. The remaining residual (a physical card the logical deck does not
---list) is reported loudly rather than repaired — nothing here can un-summon a
---unit whose on_unit_deployed has already fired.
---
---Never throws — reachable from a skill resolver running inside a decision
---callback under a continuations drain (G1). `on_done` fires exactly once.
---@param player_key string
---@param card_name string
---@param on_done fun(success: boolean, reason: string|nil)|nil
function Phases._mirror_deck_card_to_battlefield(player_key, card_name, on_done)
    on_done = on_done or function() end
    local finished = false

    ---Best-effort hop out of the hand zone onto the discard pile. Three tries:
    ---one immediate, then two Wait.time backstops spanning the card's flight
    ---into the zone. A total miss is announced, never swallowed.
    local function park()
        -- S92 fix round: through `Bridge.discard_hand_card_with_retry` -- the
        -- same three tries, now epoch-gated; silent when there is no readable
        -- hand zone (headless never raises "Summon"); never takes a copy drawn
        -- into the hand after this park began. Only the spent retries print
        -- and raise the attention signal.
        local function line()
            return "[Engine] '"
                .. tostring(card_name)
                .. "' was summoned out of "
                .. tostring(player_key)
                .. "'s deck but is still sitting in their hand zone — move it to the discard by hand."
        end
        local believed = "a unit on the battlefield; its card belongs on the discard pile"
        if Bridge and Bridge.discard_hand_card_with_retry then
            Bridge.discard_hand_card_with_retry(player_key, card_name, "Summon", { believed = believed, line = line })
        elseif Bridge and Bridge.discard_hand_card_by_name then
            -- A Bridge double without the helper: one try, same line.
            local ok, moved, why = pcall(Bridge.discard_hand_card_by_name, player_key, card_name)
            if not (ok and moved == true) and (not ok or why == "not_found") then
                if printToAll then
                    printToAll(line(), { 1, 0.7, 0.4 })
                end
                if State and State.note_attention then
                    State.note_attention({
                        source = "Summon",
                        card = card_name,
                        seat = player_key,
                        class = "retry_failed",
                        believed = believed,
                    })
                end
            end
        end
    end

    local function finish(success, reason)
        if finished then
            return
        end
        finished = true

        local before = _deck_occurrences(player_key, card_name)
        if Bridge and Bridge.shuffle_deck then
            pcall(Bridge.shuffle_deck, player_key)
        else
            Phases._shuffle_deck(player_key)
        end
        local after = _deck_occurrences(player_key, card_name)
        for _ = 1, after - before do
            Phases._remove_from_deck(player_key, card_name)
        end

        if success then
            park()
        elseif printToAll then
            printToAll(
                "[Engine] could not pull '"
                    .. tostring(card_name)
                    .. "' out of "
                    .. tostring(player_key)
                    .. "'s physical deck ("
                    .. tostring(reason)
                    .. ") — its unit is on the battlefield but the card is still in the deck box.",
                { 1, 0.5, 0.5 }
            )
        end
        -- S92 (RP-10): a desync, not a retry -- the take already failed through
        -- the Bridge's own fallbacks, and the engine cannot un-summon the unit.
        if not success and State and State.note_attention then
            State.note_attention({
                source = "Summon",
                card = card_name,
                seat = player_key,
                class = "desync",
                believed = "a unit on the battlefield; its card is not in the deck",
            })
        end
        on_done(success, reason)
    end

    if not (Bridge and Bridge.take_deck_card_to_hand) then
        finish(false, "no deck bridge available")
        return
    end
    local ok_call, err = pcall(function()
        Bridge.take_deck_card_to_hand(player_key, card_name, function(success, reason)
            finish(success == true, reason)
        end)
    end)
    if not ok_call then
        finish(false, tostring(err))
    end
end

---Discard a card from a player's hand.
---@param player_key string
---@param card_name string
---@return string|nil The discarded card name, or nil if not found
function Phases._discard_from_hand(player_key, card_name)
    local hand = State.players[player_key].hand
    for i, c in ipairs(hand) do
        if c == card_name then
            table.remove(hand, i)
            table.insert(State.players[player_key].discard, card_name)
            Events.fire("on_card_discarded", {
                player_key = player_key,
                card_name = card_name,
                source = "discard_from_hand",
            })
            return card_name
        end
    end
    return nil
end

-- =========================================================
-- Card draw
-- =========================================================

---Draw one card from a player's deck into their hand -- the LOGICAL half only.
---If the deck is empty, sets deck_empty_loss flag (instant loss per rules).
---
---🔴 S40 / CA-46: DO NOT CALL THIS FROM AN EFFECT. It pops the engine's list
---and touches no card on the table, so a "draw a card" effect routed here
---leaves the engine's deck one card shorter than the deck box with the same
---card still a face in it. `Bridge.draw_card` takes by NAME since S40, so
---later draws still deal the right card -- but the two lists now differ by
---one, `Phases.shuffle_deck_if_synced` refuses every guarded shuffle for that
---seat, and an unguarded `Bridge.shuffle_deck` would re-mint the missing card
---from the box.
---Resolvers and legacies call `Phases.draw_card` below; the only legitimate
---callers of this function are `Bridge.draw_card` (which IS the mirror) and the
---no-Bridge fallbacks. A source-scan fence in `spec/s37_deck_mirror_spec.lua`
---pins that set.
---@param player_key string "player1" or "player2"
---@return string|nil drawn the card that moved to the hand, nil when the deck
---  was empty. `Bridge.draw_card` keys its physical take off this so an empty
---  engine deck never deals a card the engine will not record.
function Phases._draw_card(player_key)
    local player = State.players[player_key]
    if #player.deck == 0 then
        player.deck_empty_loss = true
        -- Immediate-loss only applies during real gameplay. The mulligan
        -- draws happen while current_phase is still "setup", and a
        -- missing/empty starting deck should surface as a setup error,
        -- not an instant game-over.
        if Endgame and Endgame.check_immediate_loss and State.current_phase ~= "setup" then
            Endgame.check_immediate_loss()
        end
        return nil
    end
    local card = table.remove(player.deck, 1)
    table.insert(player.hand, card)
    Events.fire("on_card_drawn", card, player_key)
    return card
end

---Draw one card for a player, moving the REAL card as well -- the entry point
---every "draw a card" EFFECT uses (S40 / CA-46).
---
---Deck-mirroring resolvers call `Phases.*` -- the family S38 established with
---`shuffle_deck_if_synced`, `mirror_deck_take_to_hand` and `mirror_deck_equip`.
---(Resolvers do call `Bridge.*` directly for read-only geometry and for
---attachment card moves; the rule is about the deck mirror, not about Bridge
---generally.) Unlike the rest of that family this wrapper has NO refusal
---channel: it returns the drawn card name, or nil when the engine deck was
---empty; a physical half that could not run is a chat beacon only. Two senses
---of "no physical half" are distinct here:
---
--- * **Bridge loaded, no Deck object resolves** (a Deck-Importer game before
---   unpack, a fixture that maps only one seat, or a deck drawn to its last
---   card): `Bridge.draw_card` does the logical half, then looks for a lone
---   `Card` at the deck home -- one named what the engine drew is moved to
---   the hand zone (the collapse case); one of another name is left with a
---   beacon; none at all means the logical half was the whole draw.
--- * **No Bridge at all** (busted files that never require it): this function's
---   own second arm, which is exactly the logical draw every pre-S40 spec ran.
---
---Before S40, eight call sites across two modules -- seven printed effect arms:
---Hammerhaft's Heritage, Trial of Stone's three, Chaotic Bargain's two rolls
---(the even roll draws twice) and Death's Call -- called the logical half
---directly, and each such draw pushed the engine's deck and the deck box one
---card apart. CA-41's guarded terminal was the first thing to notice, and it
---blamed Barter.
---
---The PHYSICAL half never throws: `Bridge.draw_card` pcall-wraps its resolve,
---its scan, its take and its degenerate move, and reports failure as a chat
---beacon. The LOGICAL half is as safe as its listeners -- `Events.fire` runs
---`on_card_drawn` handlers unguarded, so a throwing listener would propagate.
---None exists today.
---@param player_key string "player1" or "player2"
---@return string|nil drawn the card name, nil when the engine deck was empty
function Phases.draw_card(player_key)
    if Bridge and Bridge.draw_card then
        return Bridge.draw_card(player_key)
    end
    return Phases._draw_card(player_key)
end
