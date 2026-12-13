-- S97: the live MOVE PATH PREVIEW while a player holds their raised unit.
--
-- WHAT IS UNDER TEST.
--   P. Phases.move_clamp_core -- the pure half of Phases._apply_move_clamps.
--      Same destination as the wrapper on every input (the "would stack" nil
--      included), and NO side effects: no chat line, no standee snap.
--   V. Movement.validate_move's opts.node_cap reaches find_move_path.
--   G. The start gate (onObjectPickUp): the active unit on a plain move yes;
--      shift mode no (charge mode: S237's charge lane); another unit no; a wrong seat no; the granted
--      ally yes, held to the grant's cap.
--   C. The three result states, their colours and their HUD text: OK (green),
--      REFUSED (red), UNKNOWN (amber -- the preview's own smaller search cap
--      was hit).
--   T. The poll: recompute only past the 0.3" threshold; a new pickup's
--      generation kills the old loop.
--   S. Stop: on the drop of that standee, at activation end, at the session
--      reset, and when the tick finds the gate no longer holds.
--   D. The drop is byte-identical with and without a preview running.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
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
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()
local PRISTINE_PREVIEW_CAP = Movement.PREVIEW_NODE_CAP

local SPD5 = "Armored Revenant" -- SPD 5
local SPD8 = "Warden's Lancer" -- SPD 8
local BLOCKER = "Knight of Astaris" -- SPD 5

-- Every printToAll message, every setVectorLines payload, every hint write,
-- every UI_Decision.resolve payload, the per-guid standee objects.
local said, vector_calls, hint_writes, resolved, objects

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Terrain.reset()
    Placement.reset()
    State.placement.stage = "done"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Phases._pending_position_skill = nil
    Phases._pending_position_spell = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    Bridge._movement_range = nil
    Bridge.move_preview_stop()
    State.current_phase = "action"
    State.active_player = "player1"
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said, vector_calls, hint_writes, resolved, objects = {}, {}, {}, {}, {}
    _G.printToAll = function(msg)
        table.insert(said, msg)
    end
    _G.Global.setVectorLines = function(lines)
        table.insert(vector_calls, lines)
    end
    _G.UI.setAttribute = function(id, attr, value)
        if id == "engineHintText" and attr == "text" then
            table.insert(hint_writes, value)
        end
    end
    _G.getObjectFromGUID = function(guid)
        return objects[guid] or _tts_mock.make_object({ guid = guid })
    end
end)

after_each(function()
    Bridge.move_preview_stop()
    Movement.PREVIEW_NODE_CAP = PRISTINE_PREVIEW_CAP
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

---A unit built from its CARD_DB row, with a standee object the preview can read.
local function card_unit(id, owner, card_name, pos)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        guid = "standee_" .. id,
        stats = stats,
        max_health = stats.hp,
        base_radius = 0.5,
    })
    local held = { pos[1], pos[2], pos[3] }
    local obj = _tts_mock.make_object({ guid = "standee_" .. id })
    obj.type = "Generic"
    obj.smooth = {}
    obj.getPosition = function()
        return { x = held[1], y = held[2], z = held[3] }
    end
    obj.setPositionSmooth = function(p)
        table.insert(obj.smooth, p)
    end
    -- S97 review MINOR-1: a curved drop's glide writes setPosition only; the
    -- D comparison must see it too
    obj.setPosition = function(p)
        table.insert(obj.smooth, { set = p })
    end
    obj.hold_at = function(x, y, z)
        held = { x, y, z }
    end
    objects["standee_" .. id] = obj
    return id, obj
end

---Red's activated unit at its action menu.
local function active_menu(card_name)
    local uid, obj = card_unit("mover", "player1", card_name or SPD8, { 0, 1, 0 })
    State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
    State.pending_decision = { type = "action_choose_action", player_key = "player1" }
    return uid, obj
end

---Let one 0.2 s poll elapse with the hand where it is (a "settle" tick when
---it did not move since the previous tick).
local function tick()
    _tts_mock.wait_time_step()
end

---The hand rests: two consecutive still ticks settle it (fix round 2).
local function rest()
    tick()
    tick()
end

local function count_search_calls()
    local spy = { n = 0 }
    local orig = Movement.find_move_path
    Movement.find_move_path = function(...)
        spy.n = spy.n + 1
        return orig(...)
    end
    spy.restore = function()
        Movement.find_move_path = orig
    end
    return spy
end

local function last_lines()
    return vector_calls[#vector_calls] or {}
end

local function last_hint()
    return hint_writes[#hint_writes]
end

local function is_green(c)
    return c[2] > 0.8 and c[1] < 0.5 and c[3] < 0.5
end
local function is_red(c)
    return c[1] > 0.8 and c[2] < 0.5 and c[3] < 0.5
end
local function is_amber(c)
    return c[1] > 0.8 and c[2] >= 0.5 and c[2] < 0.9 and c[3] < 0.4
end

local function count_validate_calls()
    local spy = { n = 0, opts = {} }
    local orig = Movement.validate_move
    Movement.validate_move = function(uid, dest, opts)
        spy.n = spy.n + 1
        table.insert(spy.opts, opts or false)
        return orig(uid, dest, opts)
    end
    spy.restore = function()
        Movement.validate_move = orig
    end
    return spy
end

-- ======================================================================
describe("S97 P. the pure clamp core", function()
    local function both(uid, dest, cap)
        local snaps = 0
        local orig_snap = Phases._snap_standee_to
        Phases._snap_standee_to = function(...)
            snaps = snaps + 1
            return orig_snap(...)
        end
        said = {}
        local core, flags = Phases.move_clamp_core(uid, { dest[1], dest[2], dest[3] }, cap)
        local core_said, core_snaps = #said, snaps
        local wrapped = Phases._apply_move_clamps(uid, { dest[1], dest[2], dest[3] }, cap)
        Phases._snap_standee_to = orig_snap
        return core, wrapped, core_said, core_snaps, flags, #said - core_said, snaps - core_snaps
    end

    it("P1. agrees with the wrapper on every input and has no side effects", function()
        local uid = card_unit("m", "player1", SPD5, { 0, 1, 0 })
        card_unit("b", "player2", BLOCKER, { 0, 1, 6 })
        local cases = {
            { { 2, 1, 0 }, nil }, -- inside
            { { 5.3, 1, 0 }, nil }, -- small SPD overshoot -> clamped
            { { 4, 1, 0 }, 3 }, -- the grant cap
            { { 9, 1, 0 }, nil }, -- too far: unchanged
            { { 0, 1, 14.6 }, nil }, -- edge overhang -> pulled
            { { 0.3, 1, 4.6 }, nil }, -- a small base overlap -> nudged
        }
        for i, c in ipairs(cases) do
            local core, wrapped, core_said, core_snaps = both(uid, c[1], c[2])
            assert.are.same(wrapped, core, "case " .. i)
            assert.are.equal(0, core_said, "case " .. i .. ": the core prints nothing")
            assert.are.equal(0, core_snaps, "case " .. i .. ": the core snaps nothing")
        end
    end)

    it("P2. the would-stack case is nil from both, and still side-effect free in the core", function()
        local uid = card_unit("m", "player1", SPD5, { 0, 1, 0 })
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local core, wrapped, core_said, core_snaps, flags = both(uid, { 3, 1, 0 })
        assert.is_nil(core)
        assert.is_nil(wrapped)
        assert.are.equal(0, core_said)
        assert.are.equal(0, core_snaps)
        assert.is_true(flags.stacked)
    end)

    it("P3. the flags drive the wrapper's lines: a clamp prints, the nudge snaps", function()
        local uid = card_unit("m", "player1", SPD5, { 0, 1, 0 })
        card_unit("b", "player2", BLOCKER, { 0, 1, 6 })
        local _, _, _, _, flags, wrap_said = both(uid, { 5.3, 1, 0 })
        assert.is_true(flags.spd_clamped)
        assert.are.equal(1, wrap_said)
        local _, _, _, _, nflags, _, wrap_snaps = both(uid, { 0.3, 1, 4.6 })
        assert.is_true(nflags.nudged)
        assert.are.equal(1, wrap_snaps)
    end)
end)

-- ======================================================================
describe("S97 V. validate_move passes opts.node_cap to the search", function()
    it("V1. node_cap reaches find_move_path; the default call passes none", function()
        local uid = card_unit("m", "player1", SPD8, { 0, 1, 0 })
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local seen = {}
        local orig = Movement.find_move_path
        Movement.find_move_path = function(u, d, o)
            table.insert(seen, o and o.node_cap or false)
            return orig(u, d, o)
        end
        Movement.validate_move(uid, { 6, 1, 0 }, { node_cap = 77 })
        Movement.validate_move(uid, { 6, 1, 0 })
        Movement.find_move_path = orig
        assert.are.same({ 77, false }, seen)
    end)

    it("V2. a cap the search hits refuses with the search-limit reason; the default cap finds the curve", function()
        local uid = card_unit("m", "player1", SPD8, { 0, 1, 0 })
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local capped = Movement.validate_move(uid, { 6, 1, 0 }, { node_cap = 1 })
        assert.is_false(capped.valid)
        assert.truthy(capped.reason:find("search limit reached", 1, true), capped.reason)
        assert.is_true(Movement.validate_move(uid, { 6, 1, 0 }).valid)
    end)
end)

-- ======================================================================
describe("S97 G. the start gate", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
    end)

    it("G1. the active unit on a plain move starts a preview", function()
        local _, obj = active_menu()
        onObjectPickUp("Red", obj)
        assert.is_true(Bridge.move_preview_active())
        assert.are.equal("standee_mover", Bridge._move_preview.guid)
    end)

    it("G1b. _action_mode 'move' is a plain move too", function()
        local _, obj = active_menu()
        Phases._action_mode = "move"
        onObjectPickUp("Red", obj)
        assert.is_true(Bridge.move_preview_active())
    end)

    -- S237: charge mode now starts the live CHARGE lane (kind "charge"),
    -- spec/s237_charge_aid_spec.lua C0; shift and a position pick still do not.
    it("G2. shift mode and a position pick do not", function()
        for _, mode in ipairs({ "shift", "skill_pick_position" }) do
            reset_all()
            local _, obj = active_menu()
            Phases._action_mode = mode
            onObjectPickUp("Red", obj)
            assert.is_false(Bridge.move_preview_active(), mode)
        end
    end)

    it("G3. another unit does not", function()
        active_menu()
        local _, other = card_unit("other", "player1", SPD5, { 5, 1, 5 })
        onObjectPickUp("Red", other)
        assert.is_false(Bridge.move_preview_active())
    end)

    it("G4. outside the action phase, or with no action menu up, does not", function()
        local _, obj = active_menu()
        State.current_phase = "deploy"
        onObjectPickUp("Red", obj)
        assert.is_false(Bridge.move_preview_active())
        State.current_phase = "action"
        State.pending_decision = { type = "die_roll", player_key = "player1" }
        onObjectPickUp("Red", obj)
        assert.is_false(Bridge.move_preview_active())
    end)

    it("G5. a wrong seat gets no preview; the right seat does", function()
        local _, obj = active_menu()
        local players = {}
        for _, c in ipairs({ "Red", "Blue", "White" }) do
            players[c] = { color = c, seated = (c == "Red" or c == "Blue") }
        end
        _G.Player = players
        State.set_hot_seat(false)
        onObjectPickUp("Blue", obj)
        assert.is_false(Bridge.move_preview_active())
        onObjectPickUp("Red", obj)
        assert.is_true(Bridge.move_preview_active())
        State.set_hot_seat(true)
    end)

    it("G6. the granted ally starts one, held to the grant's cap", function()
        card_unit("act", "player1", SPD5, { -8, 1, -8 })
        State.current_activation = { unit_id = "act", player_key = "player1", ap = 1 }
        local _, ally = card_unit("ally", "player1", SPD8, { 0, 1, 0 })
        Phases._action_mode = "granted_move"
        State.pending_decision = {
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "ally", max_inches = 3 },
        }
        ally.hold_at(4, 1, 0)
        onObjectPickUp("Red", ally)
        assert.is_true(Bridge.move_preview_active())
        local r = Bridge._move_preview.result
        assert.are.equal("ok", r.state)
        assert.is_near(3, r.dest[1], 1e-6)
        -- S191 (owner, 2026-12-03): held at 4" on a 3" grant reads beyond range
        -- (was 'Move 3" of 3"'); the drop still clamps to 3".
        assert.are.equal('Beyond range: the move will stop at 3"', last_hint())
    end)

    it("G7. a granted mode never previews the active unit or another standee", function()
        local _, act = card_unit("act", "player1", SPD5, { -8, 1, -8 })
        State.current_activation = { unit_id = "act", player_key = "player1", ap = 1 }
        card_unit("ally", "player1", SPD8, { 0, 1, 0 })
        Phases._action_mode = "granted_move"
        State.pending_decision =
            { type = "action_granted_move", player_key = "player1", context = { unit_id = "ally" } }
        onObjectPickUp("Red", act)
        assert.is_false(Bridge.move_preview_active())
    end)
end)

-- ======================================================================
describe("S97 C. result states, colours and text", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
    end)

    it("C1. OK: a curved path round a model is drawn green, origin -> waypoints -> dest, with a ring", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        obj.hold_at(6, 1, 0)
        onObjectPickUp("Red", obj)
        rest() -- the hand rests: the full search runs
        local r = Bridge._move_preview.result
        assert.are.equal("ok", r.state)
        local lines = last_lines()
        assert.are.equal(2, #lines, "a polyline and an end ring")
        local poly = lines[1].points
        assert.is_true(#poly >= 3, "a curve has a waypoint")
        assert.is_near(0, poly[1][1], 1e-6)
        assert.is_near(6, poly[#poly][1], 1e-6)
        assert.is_true(is_green(lines[1].color), "the path is green")
        assert.is_true(is_green(lines[2].color), "the ring is green")
        assert.is_true(poly[1][2] > 1, "slightly above the table")
        assert.truthy(last_hint():match('^Move 6%.%d" of 8"$'), last_hint())
    end)

    it("C2. REFUSED: too far is a red chord and says so", function()
        local _, obj = active_menu(SPD5)
        obj.hold_at(9, 1, 0)
        onObjectPickUp("Red", obj)
        local r = Bridge._move_preview.result
        assert.are.equal("refused", r.state)
        local lines = last_lines()
        assert.are.equal(2, #lines[1].points, "a chord when there is no path")
        assert.is_true(is_red(lines[1].color))
        assert.are.equal('Too far: 9" of 5"', last_hint())
    end)

    it("C3. REFUSED: a stacking drop reads Blocked", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.is_true(is_red(last_lines()[1].color))
        assert.are.equal("Blocked: would stack on another unit", last_hint())
    end)

    it("C4. UNKNOWN: the preview's own cap hit is amber and asks for the drop", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        Movement.PREVIEW_NODE_CAP = 1
        obj.hold_at(6, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal("unknown", Bridge._move_preview.result.state)
        assert.is_true(is_amber(last_lines()[1].color))
        assert.are.equal("Long detour: drop to check", last_hint())
    end)

    it("C5. the preview searches with PREVIEW_NODE_CAP (250), the drop with the default", function()
        assert.are.equal(250, PRISTINE_PREVIEW_CAP)
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        obj.hold_at(6, 1, 0)
        local spy = count_validate_calls()
        onObjectPickUp("Red", obj)
        rest()
        spy.restore()
        assert.are.equal(2, spy.n, "the cheap check at pickup, the full one on settle")
        assert.is_true(spy.opts[1].no_search, "the pickup check never searches")
        assert.is_falsy(spy.opts[2].no_search)
        assert.are.equal(250, spy.opts[2].node_cap)
        assert.is_nil(spy.opts[2].max_inches, "a plain move keeps the SPD bound")
    end)
end)

-- ======================================================================
describe("S97 T. the poll", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
    end)

    it("T1. while the hand moves, recomputes only past 0.3 inches; at rest, once", function()
        local _, obj = active_menu(SPD8)
        local spy = count_validate_calls()
        onObjectPickUp("Red", obj)
        assert.are.equal(1, spy.n, "computed at pickup")
        assert.are.equal(0.2, _tts_mock.wait_time_seconds())
        obj.hold_at(0.1, 1, 0)
        tick()
        assert.are.equal(1, spy.n, "moving, 0.1 inch is under the threshold")
        obj.hold_at(0.29, 1, 0)
        tick()
        assert.are.equal(1, spy.n, "moving, 0.29 inch is still under it")
        obj.hold_at(0.31, 1, 0)
        tick()
        assert.are.equal(2, spy.n, "moving, 0.31 inch is over it")
        obj.hold_at(0.4, 1, 0)
        tick()
        assert.are.equal(2, spy.n, "moving 0.09 inch since the compute: nothing")
        tick()
        assert.are.equal(2, spy.n, "one still tick is not a rest yet")
        tick()
        assert.are.equal(3, spy.n, "two still ticks: one recompute at the resting point")
        tick()
        tick()
        assert.are.equal(3, spy.n, "still at rest: never again")
        spy.restore()
    end)

    it("T2. a new pickup's generation kills the old loop", function()
        local _, obj = active_menu(SPD8)
        onObjectPickUp("Red", obj)
        onObjectPickUp("Red", obj)
        assert.are.equal(2, _tts_mock.wait_time_pending())
        _tts_mock.wait_time_step()
        assert.are.equal(1, _tts_mock.wait_time_pending(), "only the newest loop re-arms")
    end)

    it("T3. a stop kills the loop", function()
        local _, obj = active_menu(SPD8)
        onObjectPickUp("Red", obj)
        Bridge.move_preview_stop()
        _tts_mock.wait_time_step()
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("T4. a script-moved standee (never held) keeps its preview", function()
        local _, obj = active_menu(SPD8)
        obj.held_by_color = nil
        onObjectPickUp("Red", obj)
        obj.hold_at(2, 1, 0)
        _tts_mock.wait_time_step()
        assert.is_true(Bridge.move_preview_active())
    end)

    it("T5. the hard timeout stops it", function()
        local _, obj = active_menu(SPD8)
        onObjectPickUp("Red", obj)
        local ticks = 0
        while _tts_mock.wait_time_pending() > 0 and ticks < 5000 do
            _tts_mock.wait_time_step()
            ticks = ticks + 1
        end
        assert.is_false(Bridge.move_preview_active())
        assert.are.equal(1500, ticks, "300 s at 0.2 s a tick")
    end)

    it("T6. inline Wait.time (no real scheduler) cannot recurse", function()
        _tts_mock.wait_time_defer(false)
        local _, obj = active_menu(SPD8)
        onObjectPickUp("Red", obj)
        assert.is_true(Bridge.move_preview_active())
        assert.are.equal(0, Bridge._move_preview.ticks, "the nested inline tick returned at once")
    end)
end)

-- ======================================================================
describe("S97 S. stop", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
    end)

    local function started()
        local uid, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        assert.is_true(Bridge.move_preview_active())
        assert.are.equal(2, #last_lines())
        assert.are.equal('Move 3" of 8"', last_hint())
        return uid, obj
    end

    local function assert_stopped()
        assert.is_false(Bridge.move_preview_active())
        assert.are.equal(0, #last_lines(), "the lines are cleared")
        assert.are.equal(UI_Engine.hint_text(), last_hint(), "the hint is restored")
        assert.are_not.equal('Move 3" of 8"', last_hint())
    end

    it("S1. on the drop of that standee, before the drop is handled", function()
        local _, obj = started()
        local active_at_resolve = nil
        UI_Decision.resolve = function(payload)
            active_at_resolve = Bridge.move_preview_active()
            table.insert(resolved, payload)
        end
        onObjectDrop("Red", obj)
        assert.are.equal(1, #resolved)
        assert.is_false(active_at_resolve)
        assert_stopped()
    end)

    it("S1b. another object's drop leaves it running", function()
        started()
        onObjectDrop("Red", _tts_mock.make_object({ guid = "some_die" }))
        assert.is_true(Bridge.move_preview_active())
    end)

    it("S2. at activation end (hide_movement_range)", function()
        started()
        Bridge.hide_movement_range()
        assert_stopped()
    end)

    it("S3. when the tick finds the activation over", function()
        started()
        State.current_activation = nil
        _tts_mock.wait_time_step()
        assert_stopped()
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("S4. when the tick finds the phase changed", function()
        started()
        State.current_phase = "end"
        _tts_mock.wait_time_step()
        assert.is_false(Bridge.move_preview_active())
    end)

    it("S5. at the session reset", function()
        started()
        Bridge.reset_session_caches()
        assert.is_false(Bridge.move_preview_active())
    end)
end)

-- ======================================================================
describe("S97 D. the drop is byte-identical with and without a preview", function()
    local function run(with_preview, hold, setup)
        reset_all()
        said, resolved = {}, {}
        _tts_mock.wait_time_defer(true)
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local uid, obj = active_menu(SPD8)
        if setup then
            setup(State.current_activation)
        end
        UI_Decision.resolve = function(payload)
            table.insert(resolved, payload)
            Phases._action_execute(payload)
        end
        obj.hold_at(hold[1], hold[2], hold[3])
        if with_preview then
            onObjectPickUp("Red", obj)
            _tts_mock.wait_time_step()
            assert.is_true(Bridge.move_preview_active(), "the preview ran up to the drop")
        end
        onObjectDrop("Red", obj)
        -- S97 glide: a curved drop's standee glide runs on Wait.time; let it
        -- finish inside this run, or its parked pause fires in the NEXT run
        -- against that run's fresh unit and writes into the comparison.
        for _ = 1, 500 do
            if _tts_mock.wait_time_pending() == 0 then
                break
            end
            _tts_mock.wait_time_step()
        end
        return {
            resolved = resolved,
            said = said,
            smooth = obj.smooth,
            pos = State.units[uid].position,
            ap = State.current_activation and State.current_activation.ap,
        }
    end

    it("D0. the accepted curved drop really moved the unit", function()
        local r = run(true, { 6, 1, 0 })
        assert.is_near(6, r.pos[1], 1e-6)
    end)

    for _, hold in ipairs({ { 6, 1, 0 }, { 9.5, 1, 0 }, { 3, 1, 0 }, { 2, 1, 2 } }) do
        it("D1. drop at (" .. hold[1] .. ", " .. hold[3] .. ")", function()
            local plain = run(false, hold)
            local previewed = run(true, hold)
            assert.are.equal(1, #plain.resolved, "the drop reached the move door")
            assert.are.same(plain, previewed)
        end)
    end

    it("D2. a door refusal (0 AP, Single Minded) is identical with a preview too", function()
        local function no_ap(act)
            act.ap = 0
        end
        local function sm(act)
            act.single_minded = true
            act.sm_choice = "attack"
        end
        for _, setup in ipairs({ no_ap, sm }) do
            local plain = run(false, { 2, 1, 2 }, setup)
            local previewed = run(true, { 2, 1, 2 }, setup)
            assert.are.same(plain, previewed)
        end
    end)
end)

-- ======================================================================
describe("S97 F. fix round", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
    end)

    ---Pick up, rest one tick, then drop through the real action door.
    ---@return string preview_text, string|nil door_line, table result
    local function preview_then_drop(obj, before_drop)
        onObjectPickUp("Red", obj)
        rest()
        local text = last_hint()
        local result = Bridge._move_preview.result
        said = {}
        if before_drop then
            before_drop()
        end
        UI_Decision.resolve = function(payload)
            Phases._action_execute(payload)
        end
        onObjectDrop("Red", obj)
        return text, said[1], result
    end

    -- MAJOR 1: the door's own pre-checks.
    it("M1a. 0 AP and no free move: red, with the door's own line", function()
        local _, obj = active_menu(SPD8)
        State.current_activation.ap = 0
        obj.hold_at(2, 1, 0)
        local orig_pred = Phases.move_ap_refusal
        local door_calls = 0
        local text, door, r = preview_then_drop(obj, function()
            Phases.move_ap_refusal = function(...)
                door_calls = door_calls + 1
                return orig_pred(...)
            end
        end)
        Phases.move_ap_refusal = orig_pred
        assert.are.equal(1, door_calls, "the door pays through the shared predicate")
        assert.are.equal("refused", r.state)
        assert.is_true(is_red(r.color or Bridge.MOVE_PREVIEW_COLORS[r.state]))
        assert.are.equal("Move failed: insufficient AP", door)
        assert.are.equal(door, text)
    end)

    it("M1b. 0 AP WITH a free move is still green", function()
        local _, obj = active_menu(SPD8)
        State.current_activation.ap = 0
        State.current_activation.free_move = true
        obj.hold_at(2, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal("ok", Bridge._move_preview.result.state)
    end)

    it("M1c. Single Minded locked into attack: red, the door's line", function()
        local _, obj = active_menu(SPD8)
        State.current_activation.single_minded = true
        State.current_activation.sm_choice = "attack"
        obj.hold_at(2, 1, 0)
        local text, door, r = preview_then_drop(obj)
        assert.are.equal("refused", r.state)
        assert.are.equal("Single Minded: locked into attack this activation", door)
        assert.are.equal(door, text)
    end)

    it("M1d. Frenzied must charge: red, the door's line", function()
        local _, obj = active_menu(SPD8)
        State.current_activation.frenzied_must_charge = true
        local orig = Movement.can_charge_any
        Movement.can_charge_any = function()
            return true
        end
        obj.hold_at(2, 1, 0)
        local text, door, r = preview_then_drop(obj)
        Movement.can_charge_any = orig
        assert.are.equal("refused", r.state)
        assert.are.equal("Frenzied: must charge an enemy first", door)
        assert.are.equal(door, text)
    end)

    it("M1e. a granted ally ignores the active unit's AP (the grant pays)", function()
        card_unit("act", "player1", SPD5, { -8, 1, -8 })
        State.current_activation = { unit_id = "act", player_key = "player1", ap = 0 }
        local _, ally = card_unit("ally", "player1", SPD8, { 0, 1, 0 })
        Phases._action_mode = "granted_move"
        State.pending_decision =
            { type = "action_granted_move", player_key = "player1", context = { unit_id = "ally" } }
        ally.hold_at(2, 1, 0)
        onObjectPickUp("Red", ally)
        rest()
        assert.are.equal("ok", Bridge._move_preview.result.state)
    end)

    -- MAJOR 2: the settle recompute.
    it("M2. creeping past the SPD near-miss envelope and resting turns the verdict red", function()
        local _, obj = active_menu(SPD8)
        obj.hold_at(8.3, 1, 0)
        onObjectPickUp("Red", obj)
        -- S191 (owner, 2026-12-03): inside the clamp window the drop is still
        -- accepted, but the hint says it will be shortened (was 'Move 8" of 8"').
        assert.are.equal("ok", Bridge._move_preview.result.state)
        assert.are.equal('Beyond range: the move will stop at 8"', last_hint())
        obj.hold_at(8.59, 1, 0)
        tick() -- moving 0.29": under the threshold, nothing
        rest()
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.are.equal('Too far: 8.6" of 8"', last_hint())
    end)

    -- MAJOR 3: no search while the hand moves; one on settle.
    it("M3. a drag behind a base never searches until it rests, then searches once", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        local spy = count_search_calls()
        onObjectPickUp("Red", obj)
        for _, x in ipairs({ 2, 4, 5, 6 }) do
            obj.hold_at(x, 1, 0)
            tick()
        end
        assert.are.equal(0, spy.n, "no search while moving")
        assert.are.equal("checking", Bridge._move_preview.result.state)
        assert.are.equal("Checking route...", last_hint())
        local c = last_lines()[1].color
        assert.is_true(c[1] == c[2] and c[2] == c[3], "a neutral grey, not a verdict colour")
        rest()
        assert.are.equal(1, spy.n, "one search on settle")
        assert.are.equal("ok", Bridge._move_preview.result.state)
        tick()
        tick()
        assert.are.equal(1, spy.n, "never a second search at the same rest")
        spy.restore()
    end)

    it("M3b. a clear chord while moving is a final verdict: no search on settle", function()
        local _, obj = active_menu(SPD8)
        local spy = count_search_calls()
        onObjectPickUp("Red", obj)
        obj.hold_at(3, 1, 0)
        tick() -- moving: the cheap check answers with a clear chord
        assert.are.equal("ok", Bridge._move_preview.result.state)
        local v = count_validate_calls()
        tick() -- resting
        tick()
        assert.are.equal(0, v.n, "the chord verdict needs no settle recompute")
        v.restore()
        spy.restore()
        assert.are.equal(0, spy.n)
    end)

    -- MINOR 1.
    it("m1. the standee can no longer be fetched: the preview stops and clears", function()
        local _, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        assert.are.equal(2, #last_lines())
        objects["standee_mover"] = nil
        _G.getObjectFromGUID = function(guid)
            if guid == "standee_mover" then
                return nil
            end
            return _tts_mock.make_object({ guid = guid })
        end
        tick()
        assert.is_false(Bridge.move_preview_active())
        assert.are.equal(0, #last_lines())
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    -- MINOR 2.
    it("m2. an engine-state change (Undo moved the unit, AP spent) recomputes at rest", function()
        local uid, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        local spy = count_validate_calls()
        State.units[uid].position = { 1, 1, 0 }
        tick()
        assert.are.equal(1, spy.n, "the origin moved")
        assert.is_near(1, last_lines()[1].points[1][1], 1e-6)
        assert.are.equal('Move 2" of 8"', last_hint())
        State.current_activation.ap = 0
        tick()
        assert.are.equal(2, spy.n, "the AP changed")
        assert.are.equal("Move failed: insufficient AP", last_hint())
        spy.restore()
    end)

    -- MINOR 3.
    it("m3. an attention raised during a carry does not overwrite the preview line", function()
        local _, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        UI_Engine.show_attention({ class = "desync", card = "Some Card", believed = "x", count = 1 })
        assert.are.equal('Move 3" of 8"', last_hint())
        Bridge.move_preview_stop()
        assert.truthy(last_hint():find("Table check", 1, true), last_hint())
    end)

    -- MINOR 4: the surviving mutations.
    it("m4a. a grant cap above SPD bounds the move by SPD, not the cap", function()
        card_unit("act", "player1", SPD8, { -8, 1, -8 })
        State.current_activation = { unit_id = "act", player_key = "player1", ap = 1 }
        local _, ally = card_unit("ally", "player1", SPD5, { 0, 1, 0 })
        Phases._action_mode = "granted_move"
        State.pending_decision = {
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "ally", max_inches = 10 },
        }
        ally.hold_at(7, 1, 0)
        onObjectPickUp("Red", ally)
        rest()
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.are.equal('Too far: 7" of 5"', last_hint())
    end)

    it("m4b. a stale cap_hit from an earlier search never paints a later refusal amber", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        Movement.PREVIEW_NODE_CAP = 1
        obj.hold_at(6, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal("unknown", Bridge._move_preview.result.state)
        assert.is_true(Movement._last_path_stats.cap_hit)
        obj.hold_at(12, 1, 0)
        tick()
        tick()
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.is_true(is_red(last_lines()[1].color))
    end)

    it("m4c. only action_granted_move carries a cap", function()
        card_unit("act", "player1", SPD5, { -8, 1, -8 })
        State.current_activation = { unit_id = "act", player_key = "player1", ap = 1 }
        local _, ally = card_unit("ally", "player1", SPD8, { 0, 1, 0 })
        for _, t in ipairs({ "action_granted_ap_choose", "action_granted_choose" }) do
            Bridge.move_preview_stop()
            Phases._action_mode = (t == "action_granted_ap_choose") and "granted_ap_move" or "granted_move"
            State.pending_decision =
                { type = t, player_key = "player1", context = { unit_id = "ally", max_inches = 3 } }
            ally.hold_at(4, 1, 0)
            onObjectPickUp("Red", ally)
            assert.are.equal('Move 4" of 8"', last_hint(), t)
        end
    end)

    -- Wording.
    it("w1. the chord fits but no route does: 'No route within N\" (around X)'", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local uid, obj = active_menu(SPD8)
        State.units[uid].stats.spd = 6.1
        obj.hold_at(6, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal("refused", Bridge._move_preview.result.state)
        assert.are.equal('No route within 6.1" (around ' .. BLOCKER .. ")", last_hint())
    end)
end)

-- ======================================================================
describe("S97 R. fix round 2", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
    end)

    it("R1. a slow creep (0.015 inch a tick for 20 ticks) behind a base searches at most once", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        obj.hold_at(6, 1, 0)
        local spy = count_search_calls()
        onObjectPickUp("Red", obj)
        for i = 1, 20 do
            obj.hold_at(6 + 0.015 * i, 1, 0)
            tick()
        end
        spy.restore()
        assert.is_true(spy.n <= 1, "searches: " .. spy.n)
        assert.are.equal("ok", Bridge._move_preview.result.state, "the verdict is the searched one, not grey")
    end)

    it("R1b. a real move (one tick past 0.02 inch) and a new rest may search again", function()
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        local _, obj = active_menu(SPD8)
        obj.hold_at(6, 1, 0)
        local spy = count_search_calls()
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal(1, spy.n)
        obj.hold_at(6.1, 1, 0)
        tick()
        rest()
        spy.restore()
        assert.are.equal(2, spy.n)
    end)

    it("R2. a getPosition that throws stops the preview", function()
        local _, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        obj.getPosition = function()
            error("stale userdata")
        end
        tick()
        assert.is_false(Bridge.move_preview_active())
        assert.are.equal(0, #last_lines())
    end)

    it("R3. an unreadable position alone does NOT stop it: the last verdict stays and the poll goes on", function()
        local _, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        obj.getPosition = function()
            return "not a position"
        end
        tick()
        tick()
        assert.is_true(Bridge.move_preview_active())
        assert.are.equal('Move 3" of 8"', last_hint())
        assert.are.equal(1, _tts_mock.wait_time_pending())
    end)

    it("R4. the signature's z term: an Undo along z recomputes", function()
        local uid, obj = active_menu(SPD8)
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        State.units[uid].position = { 0, 1, 1 }
        tick()
        assert.is_near(1, last_lines()[1].points[1][3], 1e-6)
    end)

    it("R5. the signature's free-move term: a free move granted while holding recomputes", function()
        local _, obj = active_menu(SPD8)
        State.current_activation.ap = 0
        obj.hold_at(3, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.are.equal("Move failed: insufficient AP", last_hint())
        State.current_activation.free_move = true
        tick()
        assert.are.equal('Move 3" of 8"', last_hint())
    end)

    it("R6. another unit moving while the hand rests recomputes the route", function()
        local _, obj = active_menu(SPD8)
        card_unit("b", "player2", BLOCKER, { 3, 1, 0 })
        obj.hold_at(6, 1, 0)
        onObjectPickUp("Red", obj)
        rest()
        assert.is_true(#last_lines()[1].points >= 3, "curved round the base")
        State.units.b.position = { 3, 1, 6 }
        tick()
        assert.are.equal(2, #last_lines()[1].points, "the base moved away: the chord")
    end)

    it("R7. Frenzied blocks a move but NOT a charge (nor undo / end)", function()
        local uid = active_menu(SPD8)
        State.current_activation.frenzied_must_charge = true
        local orig = Movement.can_charge_any
        Movement.can_charge_any = function()
            return true
        end
        local move_reason = Phases.action_gate_refusal(uid, "move")
        local charge_reason = Phases.action_gate_refusal(uid, "charge")
        local undo_reason = Phases.action_gate_refusal(uid, "undo")
        local end_reason = Phases.action_gate_refusal(uid, "end")
        Movement.can_charge_any = orig
        assert.are.equal("Frenzied: must charge an enemy first", move_reason)
        assert.is_nil(charge_reason)
        assert.is_nil(undo_reason)
        assert.is_nil(end_reason)
    end)

    it("R8. Single Minded refuses shift with its exact line, at the door", function()
        local uid = active_menu(SPD8)
        State.current_activation.single_minded = true
        assert.are.equal("Single Minded: may only move or attack", (Phases.action_gate_refusal(uid, "shift")))
        said = {}
        Phases._action_execute({ action = "shift", destination = { 1, 1, 0 } })
        assert.are.equal("Single Minded: may only move or attack", said[1])
    end)
end)
