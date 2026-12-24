-- S50 Stage 2 / CA-10 -- ruling R-S50-1: ONLY A MOVE IS UNDOABLE, and only
-- while nothing else has happened since.
--
-- `Actions.undo_last_action` restores the WHOLE logical state from a
-- `State.serialize()` snapshot and mirrors only standee positions back to the
-- table. Every action kind used to push one, so Undo after a spell / skill /
-- relic ability rewound hands, discard piles, HP, echo and attachments
-- logically while the physical cards, HP bars and tokens stayed put.
--
-- The fix is ONE PREDICATE, not a dozen clears. `State.undo_is_clean()` diffs
-- the live serialized state against the snapshot and allows a difference only
-- inside a move's own footprint. That footprint was MEASURED (S50 Stage 2 spec
-- author) by diffing `State.serialize()` around the REAL `Phases._action_move`
-- -- plain AP move, Dash free move, second move, Dash move + Shift, Single
-- Minded free move, Hit and Run free move -- and nothing else appeared:
--
--   units.<mover>.position            (every move)
--   current_activation.ap             (AP-paid move, Shift)
--   current_activation.dash_used      (Dash free move)
--   current_activation.free_move      (Hit and Run free move)
--   current_activation.sm_free_used   (Single Minded free move)
--   current_activation.sm_choice      (Single Minded free move commits "move")
--
-- plus two fields `State.pop_undo` deliberately does NOT restore (it keeps the
-- live value -- `_deserialize_keeping_hot_seat`), so a difference there cannot
-- make the restore lie and must not cost the mover their Undo:
--
--   hot_seat
--   players.<pk>.swift_prompts
--
-- plus ONE term that was RULED, not measured (session owner, S50 V8): an
-- Everkeep Reliquary PASS keeps the move's Undo, so
--
--   current_activation.everkeep_used  (a Pass writes only this flag; a PICK
--                                      also changes attachments / relic_display
--                                      / the deck, which stay denied)
--
-- EVERYTHING ELSE IS DENIED BY DEFAULT. The same measurement showed what a
-- move that is NOT clean adds: a free hit that DEALS DAMAGE adds
-- `units.<mover>.health` (one prevented to 0 adds nothing serialized, which is
-- why Combat.resolve_retaliation clears Undo itself before the die -- S50 V2);
-- a Hazardous tick adds `units.<mover>.health` AND
-- `current_activation.hazardous_applied.<guid>:<unit>`; a charge adds
-- `current_activation.charged_this_activation` (and, if the attack lands,
-- `melee_hits` / `hits_scored_against` / the target's health).
--
-- CONTRACT (the implementer builds exactly this):
--   * `State.push_undo(mover_id)` -- stores the snapshot AND `State.undo_mover`
--     (NOT inside the snapshot, NOT serialized). `State.init`, `clear_undo` and
--     `pop_undo` reset `State.undo_mover` to nil. A bare `State.push_undo()`
--     records no mover, so NO unit's position is in the footprint.
--   * `State.undo_is_clean()` -> `boolean, string|nil`. False + reason when
--     there is no snapshot; false + the FIRST offending path (dot-joined from the
--     serialize() root, e.g. "units.m.health") when the state left the
--     footprint. NEVER THROWS: a fault inside returns false + a reason.
--   * `State.push_undo(` has exactly ONE call site in lua/ -- `_action_move`.
--   * `Phases._prompt_action` drops a dirty snapshot (`State.clear_undo()`)
--     before it raises the menu, AND its queued entry's `revalidate` re-checks
--     at promotion (the HUD reads `State.undo_available` when the menu RENDERS).
--   * `Actions.undo_last_action` re-checks before popping and refuses
--     `{ valid = false, reason = <player-readable line>, path = <offending
--     path> }` -- nothing restored, no standee moved, `on_undo` not fired, and
--     the dead snapshot dropped.
--   * S50 review round: anything the footprint cannot SEE drops Undo
--     explicitly -- a resolved skill (refund wrappers in effects/skills.lua),
--     any free hit / retaliation die (Combat.resolve_retaliation), and a move
--     that raised a resumes_flow reaction prompt (Overwatch, _action_move).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("hud_compat")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

-- Real cards only. Stats go through the deploy path's own mapper, so the unit
-- table has exactly the shape `Bridge` builds for a deployed card.
local WALKER = "Astaris Battlemaster" -- SPD 5, Man-at-Arms + Onslaught
local DASHER = "Boneclaw Raider" -- Dash: a free move every activation
local SM_UNIT = "Uncaged Experiment" -- Single Minded
local HEALER = "Valcarist Priest" -- Heal 2
local CHANNEL = "Death's Call" -- channel, no targets
local SWIFT = "Somber Surrender" -- proactive swift (a `_swift_resolvers` effect)
local HAZARD_TERRAIN = "Noxious Fleshgardens" -- Hazardous 3

---@param id string
---@param owner string
---@param card string CARD_DB name
---@param pos table
---@return string unit_id
local function seed(id, owner, card, pos)
    local c = CARD_DB[card]
    assert.is_table(c, "fixture: " .. card .. " is not in CARD_DB")
    local stats = Bridge._map_card_stats(c)
    local skills = {}
    for _, s in ipairs(c.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level or 1 })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card,
        position = pos,
        guid = "GUID_" .. id,
        stats = stats,
        max_health = stats.hp,
        skills = skills,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Activate `uid` and raise its action menu, the way `_action_activate` does.
---@param uid string
local function activate(uid)
    local r = Actions.begin_activation(uid)
    assert.is_true(r and r.valid, "fixture: the activation was refused -- " .. tostring(r and r.reason))
    Phases._prompt_action()
    assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
end

---Answer the live action menu, exactly as a seat's button / drop does.
---@param choice any
local function answer(choice)
    assert.are.equal(
        "action_choose_action",
        State.pending_decision and State.pending_decision.type,
        "fixture: the action menu is not the live prompt"
    )
    State.resolve_decision(choice)
end

---@param uid string
---@param dest table
local function move(uid, dest)
    answer({ action = "move", destination = dest })
    assert.are.same(dest, State.units[uid].position, "fixture: the move did not land")
    assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
end

---The NEXT action prompt is live and is the menu the HUD paints Undo on.
local function at_next_menu()
    assert.are.equal(
        "action_choose_action",
        State.pending_decision and State.pending_decision.type,
        "fixture: the flow did not come back to the action menu"
    )
end

describe("S50 CA-10: only a clean move is undoable", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        if Terrain.reset then
            Terrain.reset()
        end
        if ResolutionStack and ResolutionStack.reset then
            ResolutionStack.reset()
        end
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        -- Past the round's first activation, so the first_activator_declared
        -- window (which has nothing to offer here) is not part of the fixture.
        State.activation_order.last_player = "player2"
        Phases._action_mode = nil
    end)

    after_each(function()
        Combat._die_override = nil
        Combat._die_override_persist = nil
        State._decision_auto_resolver = nil
    end)

    -- =========================================================
    -- The API exists, with the agreed shape
    -- =========================================================
    describe("the API", function()
        it("push_undo records the mover OUTSIDE the snapshot; clear/pop/init reset it", function()
            assert.is_function(State.undo_is_clean, "State.undo_is_clean() is the ruling's one predicate")
            State.add_test_unit({ unit_id = "m", owner = "player1" })

            State.push_undo("m")
            assert.are.equal("m", State.undo_mover)
            assert.is_nil(State.undo_snapshot.undo_mover, "the mover is session bookkeeping, not game state")
            State.clear_undo()
            assert.is_nil(State.undo_mover, "clear_undo must drop the mover with the snapshot")

            State.push_undo("m")
            assert.is_true(State.pop_undo())
            assert.is_nil(State.undo_mover, "pop_undo must drop the mover with the snapshot")

            State.push_undo("m")
            State.init()
            assert.is_nil(State.undo_mover, "State.init must reset the mover")
            assert.is_false(State.undo_available)
        end)

        it("no snapshot -> false with a reason", function()
            local clean, why = State.undo_is_clean()
            assert.is_false(clean)
            assert.is_string(why)
        end)

        it("an untouched snapshot is clean", function()
            State.add_test_unit({ unit_id = "m", owner = "player1" })
            State.push_undo("m")
            local clean, why = State.undo_is_clean()
            assert.is_true(clean, tostring(why))
            assert.is_nil(why)
        end)

        it("NEVER THROWS: a fault while serializing reads as not-clean, with a reason", function()
            State.add_test_unit({ unit_id = "m", owner = "player1" })
            State.push_undo("m")
            local saved = State.serialize
            State.serialize = function()
                error("s50 injected serialize fault")
            end
            local ok, clean, why = pcall(State.undo_is_clean)
            State.serialize = saved
            assert.is_true(ok, "undo_is_clean threw: " .. tostring(clean))
            assert.is_false(clean, "a predicate that cannot compare must fail SAFE")
            assert.is_string(why)
        end)

        it("NEVER THROWS on a snapshot of the wrong shape", function()
            State.add_test_unit({ unit_id = "m", owner = "player1" })
            State.undo_snapshot = { anything = true }
            State.undo_available = true
            State.undo_mover = "m"
            local ok, clean = pcall(State.undo_is_clean)
            assert.is_true(ok, "undo_is_clean threw: " .. tostring(clean))
            assert.is_false(clean)
        end)
    end)

    -- =========================================================
    -- ONE EXAMPLE PER ALLOW-LIST TERM. Each changes ONLY that one path, so it
    -- goes red if (and only if) that term is dropped from the footprint.
    -- =========================================================
    describe("the footprint, one term at a time (each must stay clean)", function()
        local m

        before_each(function()
            m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            local r = Actions.begin_activation(m)
            assert.is_true(r and r.valid)
            State.push_undo(m)
        end)

        local function assert_clean(label)
            local clean, why = State.undo_is_clean()
            assert.is_true(clean, label .. " is a move's own footprint, but was refused at: " .. tostring(why))
        end

        it("units.<mover>.position", function()
            State.units[m].position = { 3, 1, 0 }
            assert_clean("the mover's position")
        end)

        it("units.<mover>.position, rewritten in the keyed {x,y,z} shape", function()
            -- Movement.force_push / a clamp may hand back either shape; the
            -- whole subtree under position is the mover's.
            State.units[m].position = { x = 3, y = 1, z = 0 }
            assert_clean("the mover's position (keyed)")
        end)

        it("current_activation.ap", function()
            State.current_activation.ap = State.current_activation.ap - 1
            assert_clean("the activation's AP")
        end)

        it("current_activation.dash_used", function()
            State.current_activation.dash_used = true
            assert_clean("dash_used")
        end)

        it("current_activation.free_move", function()
            State.current_activation.free_move = true
            assert_clean("free_move")
        end)

        it("current_activation.sm_free_used", function()
            State.current_activation.sm_free_used = true
            assert_clean("sm_free_used")
        end)

        it("current_activation.sm_choice", function()
            State.current_activation.sm_choice = "move"
            assert_clean("sm_choice")
        end)

        it("hot_seat (pop_undo keeps the live value, so it cannot make the restore lie)", function()
            State.hot_seat = not State.hot_seat
            assert_clean("hot_seat")
        end)

        it("players.<pk>.swift_prompts (same: pop_undo keeps the live value)", function()
            State.players.player2.swift_prompts = false
            assert_clean("player2's swift_prompts")
        end)

        it("current_activation.everkeep_used (RULED S50 V8: an Everkeep Pass keeps Undo)", function()
            State.current_activation.everkeep_used = true
            assert_clean("everkeep_used")
        end)
    end)

    -- =========================================================
    -- DENY BY DEFAULT. Exactly ONE foreign field differs in each.
    -- =========================================================
    describe("everything else is foreign (each must be refused)", function()
        local m, e

        before_each(function()
            m = seed("m", "player1", WALKER, { 0, 1, 0 })
            e = seed("e", "player2", WALKER, { 20, 1, 20 })
            local r = Actions.begin_activation(m)
            assert.is_true(r and r.valid)
            State.push_undo(m)
        end)

        local function assert_dirty(label, want_path)
            local clean, why = State.undo_is_clean()
            assert.is_false(clean, label .. " left the move's footprint and must not be undoable")
            assert.is_string(why, "the refusal must name what differed")
            if want_path then
                assert.are.equal(want_path, why, "the second return is the first offending path, root-relative")
            end
        end

        it("ONLY the mover's health", function()
            State.units[m].health = State.units[m].health - 3
            assert_dirty("a free hit / hazard tick on the mover", "units.m.health")
        end)

        it("ONLY ANOTHER unit's position -- the footprint is the MOVER's position, not any position", function()
            State.units[e].position = { 19, 1, 20 }
            assert_dirty("a bystander moving")
        end)

        it("ONLY another unit's exhausted flag (an accepted Overwatch whose die never rolled)", function()
            State.units[e].exhausted = true
            assert_dirty("the holder paying for a reaction", "units.e.exhausted")
        end)

        it("ONLY a hand", function()
            table.insert(State.players.player1.hand, CHANNEL)
            assert_dirty("a card entering the hand")
        end)

        it("ONLY a discard pile", function()
            table.insert(State.players.player1.discard, CHANNEL)
            assert_dirty("a card entering the discard")
        end)

        it("ONLY echo", function()
            State.players.player1.echo = State.players.player1.echo + 2
            assert_dirty("echo", "players.player1.echo")
        end)

        it("ONLY the OPPONENT's echo (a reaction swift paid from the other seat)", function()
            State.players.player2.echo = State.players.player2.echo + 2
            assert_dirty("the opponent's echo", "players.player2.echo")
        end)

        it("ONLY an attachment", function()
            table.insert(State.units[m].attachments, "Spelleater Mask")
            assert_dirty("an attachment")
        end)

        it("ONLY current_activation.skill_usage", function()
            State.current_activation.skill_usage.Heal = 1
            assert_dirty("a skill's per-activation usage", "current_activation.skill_usage.Heal")
        end)

        it("ONLY current_activation.spell_played", function()
            State.current_activation.spell_played = true
            assert_dirty("a cast", "current_activation.spell_played")
        end)

        it("ONLY current_activation.hazardous_applied", function()
            State.current_activation.hazardous_applied["t1:m"] = true
            assert_dirty("a Hazardous ledger claim")
        end)

        it("ONLY current_activation.charged_this_activation", function()
            State.current_activation.charged_this_activation = true
            assert_dirty("a charge", "current_activation.charged_this_activation")
        end)

        it("ONLY current_activation.spelleater_used", function()
            State.current_activation.spelleater_used = true
            assert_dirty("a Spelleater Mask use", "current_activation.spelleater_used")
        end)

        it("ONLY current_activation.unit_id (a different activation)", function()
            State.current_activation.unit_id = e
            assert_dirty("a different activation", "current_activation.unit_id")
        end)

        it("the activation is GONE", function()
            State.current_activation = nil
            assert_dirty("an activation that ended")
        end)

        it("the MOVER is gone -- a parent of the allowed path is not itself allowed", function()
            State.units[m] = nil
            assert_dirty("a defeated mover")
        end)

        it("a unit APPEARS", function()
            State.add_test_unit({ unit_id = "newcomer", owner = "player2", position = { 10, 1, 10 } })
            assert_dirty("a unit entering play")
        end)

        it("a field the footprint has never heard of (State.round)", function()
            State.round = State.round + 1
            assert_dirty("an unknown path", "round")
        end)

        it("a NEW key under the mover that is not its position", function()
            State.units[m].s50_unheard_of = true
            assert_dirty("an unknown key on the mover", "units.m.s50_unheard_of")
        end)

        it("a bare push_undo() records no mover, so even the mover's position is foreign", function()
            State.clear_undo()
            State.push_undo()
            State.units[m].position = { 3, 1, 0 }
            assert_dirty("a position change with no recorded mover")
        end)
    end)

    -- =========================================================
    -- Through the REAL _action_move: the plain moves stay undoable. These are
    -- the guard against a footprint that is too NARROW -- a drift field the
    -- measurement missed makes Undo vanish after a plain move.
    -- =========================================================
    describe("a clean move is still undoable, through the real flow", function()
        it("plain AP move: Undo is offered, and restores position, AP and the standee", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            local ap0 = State.current_activation.ap

            move(m, { 3, 1, 0 })
            assert.are.equal(ap0 - 1, State.current_activation.ap, "fixture: the move was AP-paid")
            at_next_menu()
            assert.is_true(State.undo_available, "a plain move must still offer Undo Last")
            assert.are.equal(m, State.undo_mover, "_action_move records its mover")
            assert.is_true((State.undo_is_clean()))

            local smooth = {}
            local saved_get = getObjectFromGUID
            _G.getObjectFromGUID = function(guid) -- luacheck: ignore 122
                local obj = saved_get(guid)
                obj.setPositionSmooth = function(p)
                    smooth[guid] = p
                end
                return obj
            end
            answer("undo")
            _G.getObjectFromGUID = saved_get -- luacheck: ignore 122

            assert.are.same({ 0, 1, 0 }, State.units[m].position)
            assert.are.equal(ap0, State.current_activation.ap)
            assert.is_not_nil(smooth["GUID_" .. m], "the standee is mirrored back")
            assert.is_false(State.undo_available)
            at_next_menu()
        end)

        it("free move (Dash) is undoable and gives the free move back", function()
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            assert.is_true(State.current_activation.dash_available, "fixture: Dash armed the free move")

            move(m, { 3, 1, 0 })
            assert.is_true(State.current_activation.dash_used, "fixture: the move was the free one")
            assert.is_true(State.undo_available, "a free move must still offer Undo Last")

            answer("undo")
            assert.are.same({ 0, 1, 0 }, State.units[m].position)
            assert.is_false(State.current_activation.dash_used)
        end)

        it("Single Minded free move is undoable and un-commits the lock", function()
            local m = seed("m", "player1", SM_UNIT, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            assert.is_true(State.current_activation.single_minded, "fixture: Single Minded armed")

            move(m, { 2, 1, 0 })
            assert.are.equal("move", State.current_activation.sm_choice, "fixture: the free move committed")
            assert.is_true(State.undo_available, "a Single Minded free move must still offer Undo Last")

            answer("undo")
            assert.is_nil(State.current_activation.sm_choice)
            assert.is_false(State.current_activation.sm_free_used)
        end)

        it("move -> move -> Undo rewinds the LAST move only", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)

            move(m, { 2, 1, 0 })
            move(m, { 4, 1, 0 })
            assert.are.equal(0, State.current_activation.ap, "fixture: two AP-paid moves")
            assert.is_true(State.undo_available)

            answer("undo")
            assert.are.same({ 2, 1, 0 }, State.units[m].position, "the second push overwrote the first")
            assert.are.equal(1, State.current_activation.ap)
        end)

        it("a move REFUSED for AP does not replace the last move's undo point with a no-op", function()
            -- _action_move pushes BEFORE its AP spend, and the "Move failed: no
            -- AP" arm returned without dropping that push -- so a third drag
            -- at 0 AP overwrote move 2's snapshot with the post-move-2 state,
            -- and Undo then rewound nothing while the HUD still offered it.
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 2, 1, 0 })
            move(m, { 4, 1, 0 })
            assert.are.equal(0, State.current_activation.ap, "fixture: no AP left")

            answer({ action = "move", destination = { 6, 1, 0 } })
            assert.are.same({ 4, 1, 0 }, State.units[m].position, "fixture: the third move was refused")
            at_next_menu()
            assert.is_true(State.undo_available, "move 2 is still the last thing that happened")

            answer("undo")
            assert.are.same({ 2, 1, 0 }, State.units[m].position, "Undo must rewind move 2, not a refused drag")
            assert.are.equal(1, State.current_activation.ap)
        end)

        it("a move REFUSED for AP snaps the dropped standee back to the logical position", function()
            -- Same arm, same function: every sibling rejection arm calls
            -- Phases._snap_standee_to, and this one did not -- a 0-AP drag left
            -- the model at the drop spot while the engine kept it where it was.
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 2, 1, 0 })
            move(m, { 4, 1, 0 })
            assert.are.equal(0, State.current_activation.ap, "fixture: no AP left")

            local smooth = {}
            local saved_get = getObjectFromGUID
            _G.getObjectFromGUID = function(guid) -- luacheck: ignore 122
                local obj = saved_get(guid)
                obj.setPositionSmooth = function(p)
                    smooth[guid] = p
                end
                return obj
            end
            answer({ action = "move", destination = { 6, 1, 0 } })
            _G.getObjectFromGUID = saved_get -- luacheck: ignore 122

            assert.are.same({ 4, 1, 0 }, State.units[m].position, "fixture: the third move was refused")
            assert.are.same({ 4, 1, 0 }, smooth["GUID_" .. m], "the standee goes back to where the engine has it")
            at_next_menu()
        end)

        it("an INVALID drag does not destroy the last move's undo point", function()
            -- The validation-failure arm "drops the snapshot we just took" with
            -- State.clear_undo() -- which drops the PREVIOUS move's snapshot
            -- too, since the push had already overwritten it. One mis-drag
            -- and the move before it can no longer be undone.
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: move 1 armed Undo")

            answer({ action = "move", destination = { 19, 1, 0 } })
            assert.are.same({ 2, 1, 0 }, State.units[m].position, "fixture: the 17-inch drag was refused")
            at_next_menu()
            assert.is_true(State.undo_available, "a refused drag changed nothing, so move 1 is still undoable")

            answer("undo")
            assert.are.same({ 0, 1, 0 }, State.units[m].position)
            assert.are.equal(2, State.current_activation.ap)
        end)

        it("move -> Shift -> Undo rewinds BOTH, AP included", function()
            -- The real way to afford a Shift after a move: Dash's free move,
            -- then the 2-AP Shift. _action_shift does not push, so the Dash
            -- move's snapshot is the one that survives it.
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)

            move(m, { 1, 1, 0 })
            answer({ action = "shift", destination = { 3, 1, 0 } })
            assert.are.same({ 3, 1, 0 }, State.units[m].position, "fixture: the shift landed")
            assert.are.equal(0, State.current_activation.ap, "fixture: the shift was paid")
            at_next_menu()
            assert.is_true(State.undo_available, "move + shift is pure movement and stays undoable")

            answer("undo")
            assert.are.same({ 0, 1, 0 }, State.units[m].position, "back to the FIRST origin")
            assert.are.equal(2, State.current_activation.ap)
            assert.is_false(State.current_activation.dash_used)
        end)
    end)

    -- =========================================================
    -- The doors: something happened after the move. Each asserts at the NEXT
    -- action menu, i.e. after Phases._prompt_action has run.
    -- =========================================================
    describe("a move followed by anything else is NOT undoable at the next menu", function()
        it("a channel spell after a move", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.players.player1.echo = 10
            State.players.player1.hand = { CHANNEL }
            activate(m)
            move(m, { 2, 1, 0 })

            answer({ action = "spell", card_name = CHANNEL })
            assert.are.equal(5, State.players.player1.echo, "fixture: the cast was paid")
            assert.are.same({}, State.players.player1.hand, "fixture: the card left the hand")
            at_next_menu()
            assert.is_false(State.undo_available, "Undo would rewind echo, hand and HP the table cannot rewind")
        end)

        it("a proactive swift after a move (the SpellsSwift wrapper, which never reached play_spell's push)", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            local a1 = seed("a1", "player1", WALKER, { 0, 1, 6 })
            local a2 = seed("a2", "player1", WALKER, { 3, 1, 6 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.units[a2].health = 5
            State.players.player1.echo = 10
            State.players.player1.hand = { SWIFT }
            activate(m)
            move(m, { 2, 1, 0 })

            answer({ action = "spell", card_name = SWIFT })
            State.resolve_decision({ target_id = a1 })
            State.resolve_decision({ target_id = a2 })
            State.resolve_decision({ card_name = 3 })
            assert.are.equal(8, State.units[a2].health, "fixture: the swift resolved")
            assert.are.equal(7, State.players.player1.echo, "fixture: the swift was paid")
            at_next_menu()
            assert.is_false(State.undo_available)
        end)

        it("Heal after a move", function()
            local m = seed("m", "player1", HEALER, { 0, 1, 0 })
            local ally = seed("ally", "player1", WALKER, { 0, 1, 2 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.units[ally].health = 5
            activate(m)
            move(m, { 1, 1, 0 })

            answer({ action = "skill", skill_name = "Heal" })
            State.resolve_decision({ target_id = ally })
            assert.are.equal(7, State.units[ally].health, "fixture: Heal 2 landed")
            assert.are.equal(0, State.current_activation.ap, "fixture: Heal was paid")
            at_next_menu()
            assert.is_false(State.undo_available)
        end)

        it("Spelleater Mask after a move", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            EffectRegistry.equip_attachment(m, "Spelleater Mask")
            State.units[m].health = 5
            State.players.player1.hand = { CHANNEL }
            activate(m)
            move(m, { 2, 1, 0 })

            -- What the HUD's relic button does (ui.lua `_on_relic_slot_click`):
            -- abandon the menu, then raise the relic's own picker.
            State.clear_pending_decision()
            Phases._prompt_relic_spell_pick(m, "Spelleater Mask")
            assert.are.equal("action_use_spelleater", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ spell_name = CHANNEL })
            assert.is_true(State.current_activation.spelleater_used, "fixture: the relic fired")
            assert.are.equal(10, State.units[m].health, "fixture: +5 HP")
            at_next_menu()
            assert.is_false(State.undo_available)
        end)

        it("a free hit on a disengaging move", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            local foe = seed("foe", "player2", WALKER, { 1.6, 1, 0 })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(m), "fixture: leaving provokes a free hit")
            activate(m)
            Combat._die_override = 15
            Combat._die_override_persist = true
            local hp0 = State.units[m].health

            move(m, { -3, 1, 0 })
            assert.is_true(State.units[m].health < hp0, "fixture: the free hit landed")
            assert.is_not_nil(State.units[foe])
            at_next_menu()
            assert.is_false(State.undo_available, "Undo would heal a hit the HP bar already shows")
        end)

        it("a non-lethal Hazardous tick on a move", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            Terrain.register_terrain({
                guid = "t1",
                card_name = HAZARD_TERRAIN,
                position = { 6, 0, 0 },
                radius = 2,
            })
            activate(m)
            local hp0 = State.units[m].health

            move(m, { 5, 1, 0 })
            assert.are.equal(hp0 - 3, State.units[m].health, "fixture: Hazardous 3 ticked")
            at_next_menu()
            assert.is_false(State.undo_available)
        end)

        it("a charge whose bundled attack never rolls, after a move (no phantom rewind)", function()
            -- A melee refusal after the charge move is the stubbed condition.
            -- The charge spends AP and moves the charger; the attack refuses
            -- before any die. The Dash move's snapshot survives all of it today.
            --
            -- S292: this used Dreadheart's Presence's `cannot_attack` as the
            -- seed. A charge under it is now refused before it moves, so the
            -- refusal is stubbed at the swing, as in the next example. Nothing
            -- is seeded on the activation, so it is the CHARGE
            -- (charged_this_activation) that makes the snapshot dirty.
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 7, 1, 0 })
            activate(m)
            move(m, { 1, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the Dash move armed Undo")
            assert.is_true((State.undo_is_clean()), "fixture: clean before the charge")

            local saved = Combat.validate_melee_attack
            Combat.validate_melee_attack = function()
                return { valid = false, reason = "spec: refused" }
            end
            answer({ action = "charge", destination = { 5.4, 1, 0 } })
            Combat.validate_melee_attack = saved
            assert.are.same({ 5.4, 1, 0 }, State.units[m].position, "fixture: the charge moved")
            assert.is_true(State.current_activation.charged_this_activation)
            at_next_menu()
            assert.is_false(State.undo_available, "a charge is not a move; its snapshot-less rewind must not exist")
        end)

        it("a charge whose bundled attack is refused after the AP grant leaves NO phantom-AP snapshot", function()
            -- Measured today: perform_attack pushed AFTER the charge's AP
            -- grant and after the charge move, so Undo restored AP 1 at the
            -- charge destination with is_charging stuck true. The refusal is
            -- the shape an Overwatch Knockback produces (pushed out of reach
            -- between the move and the swing); stubbed here as the condition.
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 6, 1, 0 })
            activate(m)
            local saved = Combat.validate_melee_attack
            Combat.validate_melee_attack = function()
                return { valid = false, reason = "pushed out of reach" }
            end
            answer({ action = "charge", destination = { 4.4, 1, 0 } })
            Combat.validate_melee_attack = saved

            assert.are.equal(0, State.current_activation.ap, "fixture: the charge's grant was taken back")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert.is_nil(State.undo_snapshot)
        end)
    end)

    -- =========================================================
    -- The second choke point: the scripted / stale-button door.
    -- =========================================================
    describe("Actions.undo_last_action re-checks before it pops", function()
        it("refuses a dirty snapshot: nothing restored, no standee moved, on_undo silent, snapshot dropped", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 3, 1, 0 })
            assert.is_true(State.undo_available, "fixture: a clean move armed Undo")

            -- Something the HUD never saw happens while the menu is up.
            State.units[m].health = State.units[m].health - 2
            local hp = State.units[m].health

            local smoothed = 0
            local saved_get = getObjectFromGUID
            _G.getObjectFromGUID = function(guid) -- luacheck: ignore 122
                local obj = saved_get(guid)
                obj.setPositionSmooth = function()
                    smoothed = smoothed + 1
                end
                return obj
            end
            local fired = false
            Events.on("on_undo", function()
                fired = true
            end, { source_id = "s50_undo_probe" })

            local res = Actions.undo_last_action()
            _G.getObjectFromGUID = saved_get -- luacheck: ignore 122

            assert.is_false(res.valid)
            assert.is_string(res.reason)
            assert.is_true(#res.reason > 0)
            assert.are_not.equal("no action to undo", res.reason, "the player is told WHY, not that nothing exists")
            -- S50 V7: the reason is printed to every seat, so it is a sentence,
            -- not a serialized path; the path rides separately for bots.
            assert.is_nil(res.reason:find("players.", 1, true), "no raw state path in the player-facing reason")
            assert.is_nil(res.reason:find("units.", 1, true), "no raw state path in the player-facing reason")
            assert.is_string(res.path)
            assert.are.equal("units.m.health", res.path)
            assert.are.same({ 3, 1, 0 }, State.units[m].position, "the position was NOT rewound")
            assert.are.equal(hp, State.units[m].health, "the HP was NOT rewound")
            assert.are.equal(1, State.current_activation.ap, "the AP was NOT rewound")
            assert.are.equal(0, smoothed, "no standee moved")
            assert.is_false(fired, "on_undo announces an undo that did not happen")
            assert.is_false(State.undo_available, "a dead snapshot is dropped")
        end)

        it("still undoes a clean snapshot (the refusal is not a blanket one)", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 3, 1, 0 })
            local res = Actions.undo_last_action()
            assert.is_true(res.valid, tostring(res.reason))
            assert.are.same({ 0, 1, 0 }, State.units[m].position)
        end)
    end)

    -- =========================================================
    -- The first choke point, at PROMOTION: the HUD reads undo_available when
    -- the menu renders, and a queued menu renders later than it was raised.
    -- =========================================================
    describe("a queued action menu re-checks when it is promoted", function()
        it("drops a snapshot that went dirty while the menu waited in the queue", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 3, 1, 0 })
            assert.is_true(State.undo_available, "fixture: a clean move armed Undo")

            -- A prompt owned by the other seat is live; the mover's menu is
            -- raised in queue mode behind it (the S43 tails' shape), and the
            -- answer to the other prompt changes the game.
            State.pending_decision = nil
            State.set_pending_decision({
                type = "s50_probe_offer",
                player_key = "player2",
                callback = function()
                    State.players.player2.echo = State.players.player2.echo + 3
                end,
            })
            Phases._prompt_action({ queue = true })
            assert.are.equal("s50_probe_offer", State.pending_decision.type, "fixture: the menu is queued")
            assert.is_true(State.undo_available, "fixture: clean when the menu was raised")

            State.resolve_decision(true)

            at_next_menu()
            assert.is_false(State.undo_available, "the menu must not render Undo Last over a dirty snapshot")
        end)
    end)

    -- =========================================================
    -- S50 review round. Doors whose serialized footprint EQUALS a move's, so
    -- the predicate cannot see them: each is dropped explicitly (V1-V3).
    -- =========================================================
    describe("a non-move that writes only footprint fields is still NOT undoable", function()
        it("V1: Dash move, then Teleport via Umbral Cloak (writes only position + AP)", function()
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            EffectRegistry.equip_attachment(m, "Umbral Cloak")
            activate(m)
            move(m, { 1, 1, 0 })
            assert.are.equal(2, State.current_activation.ap, "fixture: the Dash move was free")
            assert.is_true(State.undo_available, "fixture: the Dash move armed Undo")

            answer({ action = "skill", skill_name = "Teleport" })
            assert.are.equal(
                "action_select_skill_position",
                State.pending_decision and State.pending_decision.type,
                "fixture: the Teleport position picker is up"
            )
            -- What the HUD sees when the next menu RENDERS (the clear must land
            -- before the skill's callback re-raises the menu, not after).
            local painted = {}
            State._on_pending_decision = function(d)
                if d.type == "action_choose_action" then
                    painted[#painted + 1] = State.undo_available
                end
            end
            State.resolve_decision({ destination = { 10, 1, 10 } })
            State._on_pending_decision = nil
            assert.are.same({ 10, 1, 10 }, State.units[m].position, "fixture: the Teleport landed")
            assert.is_true(State.current_activation.ap < 2, "fixture: the Teleport was paid")
            at_next_menu()
            assert.is_false(State.undo_available, "Undo would rewind a Teleport as if it were the move")
            assert.is_true(#painted >= 1, "fixture: the menu was rendered")
            for _, seen in ipairs(painted) do
                assert.is_false(seen, "the HUD painted Undo Last over a resolved Teleport")
            end
        end)

        it("V1: move, then a Curse that reaches no enemy (writes only AP)", function()
            local m = seed("m", "player1", "Soulwhisperer", { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.players.player2.echo = 5
            activate(m)
            move(m, { 1, 1, 0 })
            assert.are.equal(1, State.current_activation.ap, "fixture: the move was AP-paid")

            answer({ action = "skill", skill_name = "Curse" })
            assert.are.equal(0, State.current_activation.ap, "fixture: the Curse was paid")
            at_next_menu()
            assert.is_false(State.undo_available, "a resolved skill ends the move's Undo")
        end)

        it("V1: a skill used through a GRANT (use_skill_from_grant's wrapper) ends the move's Undo", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            local healer = seed("healer", "player1", HEALER, { 0, 1, 6 })
            local ally = seed("ally", "player1", WALKER, { 0, 1, 8 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.units[ally].health = 5
            activate(m)
            move(m, { 1, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move armed Undo")

            local entry = { unit_id = healer, action = "ap_action", ap_budget = 0, consumed = true }
            local res
            APSkills.use_skill_from_grant(healer, "Heal", { ally }, entry, function(r)
                res = r
            end)
            assert.is_true(
                res and res.valid ~= false,
                "fixture: the granted Heal resolved: " .. tostring(res and res.reason)
            )
            assert.are.equal(7, State.units[ally].health, "fixture: Heal 2 landed")
            assert.is_false(State.undo_available, "a resolved granted skill ends the move's Undo")
        end)

        -- R3: use_skill_from_grant's wrapper, pinned at the API. No production
        -- route reaches a granted skill over a footprint-clean snapshot today
        -- (every grant drain runs behind a spell, a resolved skill or a
        -- defeat), so these are CONTRACT pins: the wrapper must stay correct
        -- on its own rather than lean on what happens to precede it.
        it("R3: a REFUSED granted skill keeps the move's Undo", function()
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            EffectRegistry.equip_attachment(m, "Umbral Cloak")
            activate(m)
            move(m, { 1, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the Dash move armed Undo")
            local entry = { unit_id = m, action = "ap_action", ap_budget = 0, consumed = true }
            local res
            -- The teleport resolver refuses a non-position (S50 W11).
            APSkills.use_skill_from_grant(m, "Teleport", { {} }, entry, function(r)
                res = r
            end)
            assert.is_false(res and res.valid, "fixture: the granted Teleport was refused")
            assert.is_false(entry.consumed, "fixture: the grant was refunded")
            assert.is_true(State.undo_available, "a refused granted skill changed nothing")
        end)

        it("R3: a RESOLVED granted skill clears Undo BEFORE the grant's callback can paint a menu", function()
            -- A granted Teleport of the mover itself writes only its position
            -- (a grant spends entry.ap_budget, never current_activation.ap), so
            -- the footprint predicate cannot see it: only the wrapper's clear,
            -- landing before original_callback, keeps the HUD honest.
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            EffectRegistry.equip_attachment(m, "Umbral Cloak")
            activate(m)
            move(m, { 1, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the Dash move armed Undo")
            State.clear_pending_decision()
            local painted = {}
            State._on_pending_decision = function(d)
                if d.type == "action_choose_action" then
                    painted[#painted + 1] = State.undo_available
                end
            end
            local entry = { unit_id = m, action = "ap_action", ap_budget = 0, consumed = true }
            local res
            APSkills.use_skill_from_grant(m, "Teleport", { { 10, 1, 10 } }, entry, function(r)
                res = r
                Phases._prompt_action()
            end)
            State._on_pending_decision = nil
            assert.is_true(
                res and res.valid ~= false,
                "fixture: the granted Teleport resolved: " .. tostring(res and res.reason)
            )
            assert.are.same({ 10, 1, 10 }, State.units[m].position, "fixture: the Teleport landed")
            assert.is_true(#painted >= 1, "fixture: the menu was rendered")
            for _, seen in ipairs(painted) do
                assert.is_false(seen, "the HUD painted Undo Last over a resolved granted Teleport")
            end
            assert.is_false(State.undo_available)
        end)

        it("V1: a REFUSED skill keeps the move's Undo (AP refunded, nothing happened)", function()
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            EffectRegistry.equip_attachment(m, "Umbral Cloak")
            activate(m)
            move(m, { 1, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the Dash move armed Undo")
            local res
            -- The teleport resolver refuses a non-position (S50 W11).
            APSkills.use_skill(m, "Teleport", { {} }, function(r)
                res = r
            end)
            assert.is_false(res and res.valid, "fixture: the Teleport was refused")
            assert.are.equal(2, State.current_activation.ap, "fixture: the AP came back")
            assert.is_true(State.undo_available, "a refused skill changed nothing, so the move stays undoable")
        end)

        it("V2: a disengaging move whose free hit is prevented to 0 damage (Phasing)", function()
            local m = seed("m", "player1", "Umberland Shade", { 0, 1, 0 })
            seed("foe", "player2", WALKER, { 1.6, 1, 0 })
            Engagement.update()
            assert.is_true(Engagement.is_engaged(m), "fixture: leaving provokes a free hit")
            activate(m)
            Combat._die_override = 2
            Combat._die_override_persist = true
            local hp0 = State.units[m].health

            move(m, { -3, 1, 0 })
            assert.are.equal(hp0, State.units[m].health, "fixture: the free hit dealt nothing")
            at_next_menu()
            assert.is_false(State.undo_available, "Undo would rewind the opponent's die roll")
        end)

        it("V3: a move that drew an Overwatch prompt the holder DECLINED", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("ow", "player2", "Arcane Sentinel", { 4, 1, 3 })
            activate(m)
            answer({ action = "move", destination = { 2, 1, 0 } })
            assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type, "fixture")
            State.resolve_decision({ overwatch = false })
            at_next_menu()
            assert.is_false(State.undo_available, "the other seat has had a say on this move")
        end)

        it("V3: a move that drew an Overwatch prompt ACCEPTED with no legal attack", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("ow", "player2", "Arcane Sentinel", { 4, 1, 3 })
            activate(m)
            answer({ action = "move", destination = { 2, 1, 0 } })
            assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type, "fixture")
            local sv_m, sv_r = Combat.validate_melee_attack, Combat.validate_ranged_attack
            Combat.validate_melee_attack = function()
                return { valid = false, reason = "s50 probe" }
            end
            Combat.validate_ranged_attack = function()
                return { valid = false, reason = "s50 probe" }
            end
            State.resolve_decision({ overwatch = true })
            Combat.validate_melee_attack, Combat.validate_ranged_attack = sv_m, sv_r
            assert.is_false(State.units.ow.exhausted == true, "fixture: no attack, so the holder was not spent")
            at_next_menu()
            assert.is_false(State.undo_available, "the other seat has had a say on this move")
        end)

        -- S50 round 2 (R1): the Shift door onto V3. A Shift rides on the prior
        -- move's snapshot (move -> Shift -> Undo rewinds BOTH) and writes only
        -- position + AP, so an Overwatch prompt it draws is invisible to the
        -- footprint -- _action_shift's yield must drop Undo itself.
        ---Dash move that stays out of Overwatch range, then a Shift into it.
        ---@return string uid
        local function dash_then_shift_into_overwatch()
            local m = seed("m", "player1", DASHER, { 0, 1, 0 })
            -- S96: the Sentinel stood at x=9 while Overwatch's band was a
            -- hard-coded 6". The band is now the card text, "nearby or within
            -- RNG" -- RNG 10 rim-to-rim -- so x=9 (6.5" rim after the Dash)
            -- drew Overwatch on the Dash move itself. x=13: 10.5" rim after
            -- the Dash (out), 8.5" after the Shift to x=3 (in).
            local ow = seed("ow", "player2", "Arcane Sentinel", { 13, 1, 0 })
            activate(m)
            move(m, { 1, 1, 0 })
            assert.is_false(
                Movement.is_within(ow, m, Combat.effective_stat(ow, "rng")),
                "fixture: the Dash move drew no Overwatch"
            )
            assert.is_true(State.undo_available, "fixture: the Dash move armed Undo")
            answer({ action = "shift", destination = { 3, 1, 0 } })
            assert.are.same({ 3, 1, 0 }, State.units[m].position, "fixture: the shift landed")
            assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type, "fixture")
            return m
        end

        it("R1: move -> Shift that drew an Overwatch prompt the holder DECLINED", function()
            -- R2 on the R1 door: Undo was offered after the Dash move and is
            -- gone at the next menu, so the player is told -- exactly once.
            local lines = {}
            local saved = printToAll
            _G.printToAll = function(msg, color) -- luacheck: ignore 122
                lines[#lines + 1] = { msg = tostring(msg), color = color }
            end
            local ok, err = pcall(function()
                dash_then_shift_into_overwatch()
                State.resolve_decision({ overwatch = false })
            end)
            _G.printToAll = saved -- luacheck: ignore 122
            assert.is_true(ok, tostring(err))
            at_next_menu()
            assert.is_false(State.undo_available, "the other seat has had a say on this shift")
            local notes = {}
            for _, l in ipairs(lines) do
                if l.msg:find("Undo no longer available", 1, true) then
                    notes[#notes + 1] = l
                end
            end
            assert.are.equal(1, #notes, "exactly one dim line for the Undo the Shift's Overwatch dropped")
            assert.are.equal("Undo no longer available — something other than the move has happened.", notes[1].msg)
            assert.are.same({ r = 0.7, g = 0.9, b = 1 }, notes[1].color)
        end)

        it("R1: move -> Shift that drew an Overwatch prompt ACCEPTED with no legal attack", function()
            dash_then_shift_into_overwatch()
            local sv_m, sv_r = Combat.validate_melee_attack, Combat.validate_ranged_attack
            Combat.validate_melee_attack = function()
                return { valid = false, reason = "s50 probe" }
            end
            Combat.validate_ranged_attack = function()
                return { valid = false, reason = "s50 probe" }
            end
            State.resolve_decision({ overwatch = true })
            Combat.validate_melee_attack, Combat.validate_ranged_attack = sv_m, sv_r
            assert.is_false(State.units.ow.exhausted == true, "fixture: no attack, so the holder was not spent")
            at_next_menu()
            assert.is_false(State.undo_available, "the other seat has had a say on this shift")
        end)
    end)

    -- =========================================================
    -- V4: the no-AP arms of Shift and Charge snap the dragged standee back.
    -- =========================================================
    describe("a Shift / Charge refused for AP snaps the standee back", function()
        local function spy_smooth()
            local smooth = {}
            local saved_get = getObjectFromGUID
            _G.getObjectFromGUID = function(guid) -- luacheck: ignore 122
                local obj = saved_get(guid)
                obj.setPositionSmooth = function(p)
                    smooth[guid] = p
                end
                return obj
            end
            return smooth,
                function()
                    _G.getObjectFromGUID = saved_get -- luacheck: ignore 122
                end
        end

        it("Shift at 1 AP", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 2, 1, 0 })
            assert.are.equal(1, State.current_activation.ap, "fixture: one AP left, Shift costs two")

            local smooth, unspy = spy_smooth()
            Phases._action_shift(m, { 4, 1, 0 })
            unspy()

            assert.are.equal(1, State.current_activation.ap, "nothing was spent")
            assert.are.same({ 2, 1, 0 }, State.units[m].position, "the logical position never moved")
            assert.are.same({ 2, 1, 0 }, smooth["GUID_" .. m], "the standee goes back to where the engine has it")
        end)

        it("Charge at 1 AP", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            local e = seed("e", "player2", WALKER, { 7, 1, 0 })
            activate(m)
            move(m, { 1, 1, 0 })
            assert.are.equal(1, State.current_activation.ap, "fixture: one AP left, a charge costs two")
            assert.is_true(Movement.validate_charge(m, e).valid, "fixture: only the AP refuses this charge")

            local smooth, unspy = spy_smooth()
            Phases._action_charge_execute(m, e, { 5.4, 1, 0 })
            unspy()

            assert.are.equal(1, State.current_activation.ap, "nothing was spent")
            assert.are.same({ 1, 1, 0 }, State.units[m].position, "the logical position never moved")
            assert.are.same({ 1, 1, 0 }, smooth["GUID_" .. m], "the standee goes back to where the engine has it")
        end)
    end)

    -- =========================================================
    -- V5 + V8(1), made CONSISTENT in round 2 (R2, session owner 2026-10-03):
    -- ONE rule, at the menu -- "Undo was offered on the previous action menu
    -- of this activation, is not offered now, and the player did not just use
    -- it" -> one dim line. It no longer matters WHICH mechanism dropped the
    -- snapshot (the predicate at _prompt_action, or an explicit clear_undo in
    -- a skill wrapper / free hit / Overwatch yield / perform_attack).
    -- =========================================================
    describe("dropping a dirty snapshot at the menu prints one line", function()
        local NOTE = "Undo no longer available"

        local function spy_print()
            local lines = {}
            local saved = printToAll
            _G.printToAll = function(msg, color) -- luacheck: ignore 122
                lines[#lines + 1] = { msg = tostring(msg), color = color }
            end
            return lines, function()
                _G.printToAll = saved -- luacheck: ignore 122
            end
        end

        local function count(lines, needle)
            local n = 0
            for _, l in ipairs(lines) do
                if l.msg:find(needle, 1, true) then
                    n = n + 1
                end
            end
            return n
        end

        it("a plain move -> the menu prints nothing about Undo", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            local lines, unspy = spy_print()
            move(m, { 3, 1, 0 })
            unspy()
            assert.is_true(State.undo_available, "fixture: a clean move")
            assert.are.equal(0, count(lines, NOTE))
            assert.are.equal(0, count(lines, "undo footprint check failed"))
        end)

        ---Exactly one note, with the ruled text and the informational colour.
        local function assert_one_note(lines)
            assert.are.equal(1, count(lines, NOTE), "one line per dropped Undo")
            for _, l in ipairs(lines) do
                if l.msg:find(NOTE, 1, true) then
                    assert.are.equal("Undo no longer available — something other than the move has happened.", l.msg)
                    -- Informational (the light-blue "nudged" idiom), not amber / red.
                    assert.are.same({ r = 0.7, g = 0.9, b = 1 }, l.color)
                end
            end
        end

        it("move -> move into a Hazardous tick (the predicate drops it) -> exactly ONE dim line", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            Terrain.register_terrain({ guid = "t1", card_name = HAZARD_TERRAIN, position = { 9, 0, 0 }, radius = 2 })
            activate(m)
            move(m, { 3, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the first move offered Undo")
            local hp0 = State.units[m].health
            local lines, unspy = spy_print()
            move(m, { 8, 1, 0 })
            unspy()
            assert.are.equal(hp0 - 3, State.units[m].health, "fixture: Hazardous 3 ticked")
            assert.is_false(State.undo_available)
            assert_one_note(lines)
        end)

        it("a FIRST move that ticks a hazard -> nothing (Undo was never offered, so nothing vanished)", function()
            -- The rule's own consequence (R2): the previous menu of this
            -- activation offered no Undo. The pre-R2 mechanism printed here,
            -- because the predicate dropped a snapshot the player never saw.
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            Terrain.register_terrain({ guid = "t1", card_name = HAZARD_TERRAIN, position = { 6, 0, 0 }, radius = 2 })
            activate(m)
            local hp0 = State.units[m].health
            local lines, unspy = spy_print()
            move(m, { 5, 1, 0 })
            unspy()
            assert.are.equal(hp0 - 3, State.units[m].health, "fixture: Hazardous 3 ticked")
            assert.is_false(State.undo_available)
            assert.are.equal(0, count(lines, NOTE))
        end)

        it("move -> attack (perform_attack's roll-time clear) -> exactly ONE dim line", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            local e = seed("e", "player2", WALKER, { 4.6, 1, 0 })
            activate(m)
            move(m, { 3, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move offered Undo")
            Combat._die_override = 15
            Combat._die_override_persist = true
            local hp0 = State.units[e].health
            local lines, unspy = spy_print()
            answer({ action = "attack", target_id = e })
            unspy()
            assert.is_true(State.units[e].health < hp0, "fixture: the attack landed")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert_one_note(lines)
        end)

        it("move -> skill (the use_skill wrapper's explicit clear) -> exactly ONE dim line", function()
            local m = seed("m", "player1", HEALER, { 0, 1, 0 })
            local ally = seed("ally", "player1", WALKER, { 0, 1, 2 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.units[ally].health = 5
            activate(m)
            move(m, { 1, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move offered Undo")
            local lines, unspy = spy_print()
            answer({ action = "skill", skill_name = "Heal" })
            State.resolve_decision({ target_id = ally })
            unspy()
            assert.are.equal(7, State.units[ally].health, "fixture: Heal 2 landed")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert_one_note(lines)
        end)

        it(
            "move -> move that draws a damaging free hit (resolve_retaliation's clear) -> exactly ONE dim line",
            function()
                local m = seed("m", "player1", WALKER, { 0, 1, 0 })
                seed("foe", "player2", WALKER, { 4.6, 1, 0 })
                activate(m)
                move(m, { 3, 1, 0 })
                assert.is_true(Engagement.is_engaged(m), "fixture: the first move engaged")
                assert.is_true(State.undo_available, "fixture: the first move offered Undo")
                Combat._die_override = 15
                Combat._die_override_persist = true
                local hp0 = State.units[m].health
                local lines, unspy = spy_print()
                move(m, { -1, 1, 0 })
                unspy()
                assert.is_true(State.units[m].health < hp0, "fixture: the free hit landed")
                assert.is_false(State.undo_available)
                assert_one_note(lines)
            end
        )

        it("move -> channel spell (the predicate drops it) -> exactly ONE dim line", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.players.player1.echo = 10
            State.players.player1.hand = { CHANNEL }
            activate(m)
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move offered Undo")
            local lines, unspy = spy_print()
            answer({ action = "spell", card_name = CHANNEL })
            unspy()
            assert.are.equal(5, State.players.player1.echo, "fixture: the cast was paid")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert_one_note(lines)
        end)

        it("move -> move -> nothing (Undo is still offered)", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            local lines, unspy = spy_print()
            move(m, { 2, 1, 0 })
            move(m, { 4, 1, 0 })
            unspy()
            assert.is_true(State.undo_available)
            assert.are.equal(0, count(lines, NOTE))
        end)

        it("move -> Undo -> 'Undid last action' and NO note (the player just used it)", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move offered Undo")
            local lines, unspy = spy_print()
            answer("undo")
            unspy()
            assert.are.same({ 0, 1, 0 }, State.units[m].position, "fixture: the undo ran")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert.are.equal(1, count(lines, "Undid last action"))
            assert.are.equal(0, count(lines, NOTE))
        end)

        it("move -> Undo -> move -> spell -> the note DOES print (the suppression is one-shot)", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.players.player1.echo = 10
            State.players.player1.hand = { CHANNEL }
            activate(m)
            move(m, { 2, 1, 0 })
            answer("undo")
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the re-done move offered Undo")
            local lines, unspy = spy_print()
            answer({ action = "spell", card_name = CHANNEL })
            unspy()
            at_next_menu()
            assert.is_false(State.undo_available)
            assert_one_note(lines)
        end)

        it("move -> Spelleater Mask (a PLAIN re-raise: the menu's top site) -> exactly ONE dim line", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            EffectRegistry.equip_attachment(m, "Spelleater Mask")
            State.units[m].health = 5
            State.players.player1.hand = { CHANNEL }
            activate(m)
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move offered Undo")
            local lines, unspy = spy_print()
            State.clear_pending_decision()
            Phases._prompt_relic_spell_pick(m, "Spelleater Mask")
            State.resolve_decision({ spell_name = CHANNEL })
            unspy()
            assert.is_true(State.current_activation.spelleater_used, "fixture: the relic fired")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert_one_note(lines)
        end)

        it("move -> a refused Undo (the snapshot went dirty behind the menu) -> the refusal, and NO note", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move offered Undo")
            -- Something the HUD never saw happens while the menu is up.
            State.units[m].health = State.units[m].health - 2
            local lines, unspy = spy_print()
            answer("undo")
            unspy()
            assert.are.same({ 2, 1, 0 }, State.units[m].position, "fixture: the undo was refused")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert.are.equal(0, count(lines, "Undid last action"), "fixture: nothing was undone")
            assert.is_true(#lines >= 1, "fixture: the refusal was printed")
            assert.are.equal(0, count(lines, NOTE), "the refusal already says why; the player just used Undo")
        end)

        it("a fresh activation after one that offered Undo -> nothing", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            local b = seed("b", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move offered Undo")
            -- The activation ends with Undo still on offer (end_activation drops
            -- it); the next unit's first menu must not report that as a loss.
            assert.is_true(Actions.end_activation().valid, "fixture: the activation ended")
            State.clear_pending_decision()
            State.active_player = "player2"
            local lines, unspy = spy_print()
            activate(b)
            unspy()
            assert.is_false(State.undo_available)
            assert.are.equal(0, count(lines, NOTE))
        end)

        it("a queued menu dropping it at PROMOTION (the revalidate site) -> exactly ONE line", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            State.players.player1.echo = 10
            State.players.player1.hand = { CHANNEL }
            activate(m)
            move(m, { 3, 1, 0 })
            State.pending_decision = nil
            State.set_pending_decision({
                type = "s50_probe_offer",
                player_key = "player2",
                callback = function()
                    State.players.player2.echo = State.players.player2.echo + 3
                end,
            })
            local lines, unspy = spy_print()
            Phases._prompt_action({ queue = true })
            assert.are.equal(0, count(lines, NOTE), "fixture: still clean when the menu was raised")
            State.resolve_decision(true)
            at_next_menu()
            assert.is_false(State.undo_available)
            assert.are.equal(1, count(lines, NOTE))
            -- The revalidate site must RECORD the offer it evaluated, not just
            -- print: the next menu of this activation (here after a channel
            -- spell, raised at the top site) compares against that record. A
            -- stale raise-time `offered = true` would report the same drop twice.
            answer({ action = "spell", card_name = CHANNEL })
            unspy()
            assert.are.equal(5, State.players.player1.echo, "fixture: the cast was paid")
            at_next_menu()
            assert.is_false(State.undo_available)
            assert.are.equal(1, count(lines, NOTE), "one drop, one line -- across every later menu")
        end)

        it("V5: a FAULT in the footprint check is beaconed, not silent", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 3, 1, 0 })
            assert.is_true(State.undo_available, "fixture: a clean move")

            local saved = State.serialize
            local thrown = false
            State.serialize = function(...)
                if not thrown then
                    thrown = true
                    error("s50 injected serialize fault")
                end
                return saved(...)
            end
            local lines, unspy = spy_print()
            local ok, err = pcall(Phases._prompt_action)
            unspy()
            State.serialize = saved

            assert.is_true(ok, tostring(err))
            assert.is_true(thrown, "fixture: the fault was injected")
            assert.is_false(State.undo_available, "a check that cannot run fails SAFE")
            assert.are.equal(1, count(lines, "undo footprint check failed"), "the fault is named in chat")
            assert.are.equal(0, count(lines, NOTE), "a fault is not reported as a game event")
        end)

        it("R3: a FAULT in the footprint check at PROMOTION (the revalidate site) is beaconed, not silent", function()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            activate(m)
            move(m, { 3, 1, 0 })
            State.pending_decision = nil
            State.set_pending_decision({
                type = "s50_probe_offer",
                player_key = "player2",
                callback = function() end,
            })
            Phases._prompt_action({ queue = true })
            assert.are.equal("s50_probe_offer", State.pending_decision.type, "fixture: the menu is queued")
            assert.is_true(State.undo_available, "fixture: clean when the menu was raised")

            local saved = State.serialize
            local thrown = false
            State.serialize = function(...)
                if not thrown then
                    thrown = true
                    error("s50 injected serialize fault")
                end
                return saved(...)
            end
            local lines, unspy = spy_print()
            local ok, err = pcall(State.resolve_decision, true)
            unspy()
            State.serialize = saved

            assert.is_true(ok, tostring(err))
            assert.is_true(thrown, "fixture: the fault was injected")
            at_next_menu()
            assert.is_false(State.undo_available, "a check that cannot run fails SAFE")
            assert.are.equal(1, count(lines, "undo footprint check failed"), "the fault is named in chat")
            assert.are.equal(0, count(lines, NOTE), "a fault is not reported as a game event")
        end)
    end)

    -- =========================================================
    -- V8(2), RULED: an Everkeep Reliquary PASS keeps the move's Undo; a PICK
    -- does not.
    -- =========================================================
    describe("Everkeep Reliquary after a move", function()
        local function setup_everkeep()
            local m = seed("m", "player1", WALKER, { 0, 1, 0 })
            seed("e", "player2", WALKER, { 20, 1, 20 })
            EffectRegistry.equip_attachment(m, "Everkeep Reliquary")
            State.relic_display = { "Veilpiercer", "Ring of Time" }
            State.relic_deck = { "Reaper's Edge" }
            activate(m)
            move(m, { 2, 1, 0 })
            assert.is_true(State.undo_available, "fixture: the move armed Undo")
            -- What the HUD's relic button does: abandon the menu, raise the picker.
            State.clear_pending_decision()
            Phases._prompt_relic_swap(m, "Everkeep Reliquary")
            assert.are.equal("everkeep_reliquary", State.pending_decision and State.pending_decision.type)
            return m
        end

        it("a PASS keeps Undo, and Undo rewinds the move (and the Pass flag)", function()
            local m = setup_everkeep()
            State.resolve_decision("pass")
            assert.is_true(State.current_activation.everkeep_used, "fixture: the Pass consumed the use")
            at_next_menu()
            assert.is_true(State.undo_available, "a Pass changed nothing on the table")

            answer("undo")
            assert.are.same({ 0, 1, 0 }, State.units[m].position)
            assert.are.equal(2, State.current_activation.ap)
            assert.is_falsy(State.current_activation.everkeep_used, "rewound with the move: the prompt re-asks")
        end)

        it("a PICK ends Undo", function()
            local m = setup_everkeep()
            State.resolve_decision({ relic_name = "Veilpiercer" })
            local has = false
            for _, a in ipairs(State.units[m].attachments) do
                if a == "Veilpiercer" then
                    has = true
                end
            end
            assert.is_true(has, "fixture: the pick was equipped")
            at_next_menu()
            assert.is_false(State.undo_available, "Undo would un-equip a relic the table already moved")
        end)
    end)
end)

-- =========================================================
-- THE FENCE. Exactly two `State.push_undo(` call sites in lua/: the basic move
-- and (S191) the granted move.
-- Shape of spec/s45_teardown_fence_spec.lua (comment-stripped source scan).
-- =========================================================

---@param path string
---@return string
local function must_read(path)
    local fh = io.open(path, "r")
    assert.is_not_nil(fh, "could not read " .. path .. " -- the scan cannot run, so it must not pass")
    local src = fh:read("*a")
    fh:close()
    return src
end

---@param src string
---@return string[]
local function split_lines(src)
    local lines = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Comment-only lines blanked, trailing comments cut, indices preserved.
---@param lines string[]
---@return string[]
local function strip_comment_lines(lines)
    local out = {}
    for i = 1, #lines do
        out[i] = lines[i]:match("^%s*%-%-") and "" or (lines[i]:gsub("%-%-.*$", ""))
    end
    return out
end

---Every `.lua` under lua/ named by the build order (the s43 fence's idiom).
---@return string[]
local function engine_files()
    local files = {}
    for rel in must_read("lua/_build_order.txt"):gmatch("[^\r\n]+") do
        rel = rel:match("^%s*(.-)%s*$")
        if rel ~= "" and rel:sub(1, 1) ~= "#" and rel:sub(-4) == ".lua" then
            files[#files + 1] = "lua/" .. rel
        end
    end
    return files
end

local PUSH_CALL = "State%.push_undo%("
local PUSH_DEF = "function%s+State%.push_undo%s*%("

describe("S50 CA-10 fence: one push_undo call site", function()
    it("the scan reads the engine (anti-vacuity)", function()
        local files = engine_files()
        assert.is_true(#files >= 30, "the build order came back a stub: " .. #files)
        local defs = 0
        for _, rel in ipairs(files) do
            for _, line in ipairs(strip_comment_lines(split_lines(must_read(rel)))) do
                if line:find(PUSH_DEF) then
                    defs = defs + 1
                end
            end
        end
        assert.are.equal(1, defs, "State.push_undo must be defined exactly once")
    end)

    -- S191 (owner, 2026-12-03: "only the move part can be retracted, card usage
    -- stays"): the ruling widened from the basic move to a granted move, so the
    -- fence names TWO sites -- the basic move and the granted move's push --
    -- and still refuses any third.
    it("exactly TWO call sites, Phases._action_move and Phases._push_granted_move_undo, passing the mover", function()
        local sites = {}
        for _, rel in ipairs(engine_files()) do
            local lines = strip_comment_lines(split_lines(must_read(rel)))
            local owner = nil
            for i, line in ipairs(lines) do
                local fn = line:match("^function%s+([%w_%.]+)%s*%(")
                if fn then
                    owner = fn
                end
                if line:find(PUSH_CALL) and not line:find(PUSH_DEF) then
                    sites[#sites + 1] = { where = rel .. ":" .. i, owner = owner, line = line }
                end
            end
        end
        local names = {}
        for _, s in ipairs(sites) do
            names[#names + 1] = s.where .. " (" .. tostring(s.owner) .. ")"
        end
        assert.are.equal(
            2,
            #sites,
            "only a move is undoable (R-S50-1, S191); every other push re-opens CA-10: " .. table.concat(names, ", ")
        )
        local owners = {}
        for _, s in ipairs(sites) do
            owners[s.owner] = true
            assert.is_nil(s.line:find("State%.push_undo%(%s*%)"), "the move must record its mover: " .. s.line)
        end
        assert.is_true(owners["Phases._action_move"], table.concat(names, ", "))
        assert.is_true(owners["Phases._push_granted_move_undo"], table.concat(names, ", "))
    end)

    -- S50 V11: the literal `State.push_undo(` scan above misses an alias
    -- (`local pu = State.push_undo; pu()`), an indexed call
    -- (`State["push_undo"]()`) and a spaced one (`State.push_undo (`). Count
    -- every `push_undo` TOKEN instead: the definition plus exactly one use.
    it("exactly TWO push_undo tokens outside its definition (aliases, indexed and spaced calls count)", function()
        local tokens = {}
        for _, rel in ipairs(engine_files()) do
            for i, line in ipairs(strip_comment_lines(split_lines(must_read(rel)))) do
                if not line:find(PUSH_DEF) then
                    for _ in line:gmatch("push_undo") do
                        tokens[#tokens + 1] = rel .. ":" .. i .. "  " .. line
                    end
                end
            end
        end
        assert.are.equal(
            2,
            #tokens,
            "only the basic and the granted move may name push_undo (R-S50-1, S191):\n" .. table.concat(tokens, "\n")
        )
    end)

    -- ...and a snapshot can be installed WITHOUT push_undo, by assigning the
    -- undo fields directly. Outside state.lua the only legal writes are a reset
    -- (snapshot / mover = nil, available = false -- test_harness.lua) and the
    -- put-back of the caller's own `prev_<field>` locals by the two move doors
    -- that push: _action_move, and (S191 review) _prompt_granted_move when
    -- execute_granted_move refused the move it pushed for.
    it("the undo fields are written outside state.lua only as a reset or a move door's put-back", function()
        local RESET = { undo_snapshot = "nil", undo_mover = "nil", undo_available = "false" }
        local function trim(s)
            return (s:gsub("^%s+", ""):gsub("%s+$", ""))
        end
        local function split_commas(s)
            local out = {}
            for part in (s .. ","):gmatch("([^,]*),") do
                out[#out + 1] = trim(part)
            end
            return out
        end
        local PUT_BACK_OWNERS = { ["Phases._action_move"] = true, ["Phases._prompt_granted_move"] = true }
        local bad, legal = {}, { undo_snapshot = 0, undo_mover = 0, undo_available = 0 }
        for _, rel in ipairs(engine_files()) do
            if rel ~= "lua/state.lua" then
                local lines = strip_comment_lines(split_lines(must_read(rel)))
                local owner = nil
                for i, line in ipairs(lines) do
                    local fn = line:match("^function%s+([%w_%.]+)%s*%(")
                    if fn then
                        owner = fn
                    end
                    -- An assignment statement: a target list, then a lone `=`.
                    local lhs, rhs = line:match("^%s*([%w_%.%[%]\"'%s,]-)%s*=%s*(.*)$")
                    if lhs and rhs:sub(1, 1) ~= "=" and lhs:find("undo_", 1, true) then
                        if trim(rhs) == "" then
                            local j = i + 1
                            while lines[j] and trim(lines[j]) == "" do
                                j = j + 1
                            end
                            rhs = lines[j] or ""
                        end
                        local targets, values = split_commas(lhs), split_commas(rhs)
                        for k, t in ipairs(targets) do
                            local field = t:match("[%.%[\"']+(undo_[%w_]+)[\"'%]]*$")
                            if field and RESET[field] then
                                local v = values[k] or "?"
                                if v == RESET[field] or (PUT_BACK_OWNERS[owner] and v == "prev_" .. field) then
                                    legal[field] = legal[field] + 1
                                else
                                    bad[#bad + 1] = rel .. ":" .. i .. "  " .. t .. " = " .. v
                                end
                            end
                        end
                    end
                end
            end
        end
        assert.are.equal(0, #bad, "an undo field written outside state.lua:\n" .. table.concat(bad, "\n"))
        -- Anti-vacuity: the scan must SEE the known legal writes -- the two
        -- multi-target put-backs in _action_move, the one in
        -- _prompt_granted_move, and test_harness's reset.
        for field, n in pairs(legal) do
            assert.is_true(n >= 4, "the scan did not find the known writes of " .. field .. " (" .. n .. ")")
        end
    end)
end)
