-- S238 (S237 round 2): the charge aid's review fixes and click-to-charge.
--
--   F. Review fixes: the rings and the lane use the charge door's own gate
--      (Single Minded, an armed Rushdown that cannot be used, AP); Frenzied does
--      not block a charge; the pick offers only targets whose landing the door
--      accepts (one -> charged at once, none -> refused); the 2xSPD overshoot
--      clamp; the reactive charge's readable blocker; a husk's outline radius.
--   C. Click-to-charge (owner, 2026-12-13): a "Charge" button on every ringed
--      enemy; a green click charges through the drag's own door with the
--      engine's landing and the standee glides there; a red click changes
--      nothing, draws the red lane and says why; buttons go where rings go;
--      none for a bot seat; a bot / agent answer's target_id is still ignored.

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

local CHARGER = "Knight of Astaris" -- SPD 5: a 10" charge, 1" reach
local FOE = "Warden's Lancer"
local SCREEN = "Armored Revenant"

local said, vector_calls, objects, runs, buttons
local orig_radius, orig_charge_run, orig_is_bot, orig_resolve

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
    Phases._charge_skill_armed = nil
    Phases._move_continuation = nil
    Phases._pending_position_skill = nil
    Phases._pending_position_spell = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    Bridge._movement_range = nil
    Bridge._charge_aid = nil
    Bridge._charge_flash = nil
    Bridge._unit_buttons = {}
    Bridge.move_preview_stop()
    State.current_phase = "action"
    State.active_player = "player1"
end

before_each(function()
    _tts_mock.snapshot()
    orig_radius = Bridge.get_base_radius
    orig_charge_run = Phases._charge_run
    orig_is_bot = State.is_bot
    orig_resolve = UI_Decision.resolve
    Bridge.get_base_radius = function()
        return 0.5
    end
    reset_all()
    said, vector_calls, objects, runs, buttons = {}, {}, {}, {}, {}
    Phases._charge_run = function(uid, target_id, dest)
        runs[#runs + 1] = { uid = uid, target_id = target_id, dest = dest }
    end
    UI_Decision.resolve = function(payload)
        Phases._action_execute(payload)
    end
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    _G.Global.setVectorLines = function(lines)
        table.insert(vector_calls, lines)
    end
    _G.UI.setAttribute = function() end
    _G.getObjectFromGUID = function(guid)
        return objects[guid] or _tts_mock.make_object({ guid = guid })
    end
    _tts_mock.wait_time_defer(true)
end)

after_each(function()
    Bridge.move_preview_stop()
    Bridge.get_base_radius = orig_radius
    Phases._charge_run = orig_charge_run
    State.is_bot = orig_is_bot
    UI_Decision.resolve = orig_resolve
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.wait_reset()
    _tts_mock.restore()
end)

---A unit built from its CARD_DB row, with a standee that records its buttons.
local function card_unit(id, owner, card_name, pos, with_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = nil
    if with_skills then
        skills = {}
        for _, sk in ipairs(card.skills or {}) do
            skills[#skills + 1] = { name = sk.name, level = sk.level }
        end
    end
    State.add_test_unit({
        skills = skills,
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
    obj.getPosition = function()
        return { x = held[1], y = held[2], z = held[3] }
    end
    obj.getGUID = function()
        return "standee_" .. id
    end
    obj.setPositionSmooth = function(p)
        held = { p.x or p[1], p.y or p[2], p.z or p[3] }
    end
    obj.setPosition = function(p)
        held = { p.x or p[1], p.y or p[2], p.z or p[3] }
    end
    obj.setLock = function() end
    obj.createButton = function(b)
        buttons[#buttons + 1] = { guid = "standee_" .. id, label = b.label, tooltip = b.tooltip, color = b.color }
    end
    obj.clearButtons = function()
        for i = #buttons, 1, -1 do
            if buttons[i].guid == "standee_" .. id then
                table.remove(buttons, i)
            end
        end
    end
    obj.hold_at = function(x, y, z)
        held = { x, y, z }
    end
    objects["standee_" .. id] = obj
    if with_skills then
        EffectRegistry.register_unit_skills(id)
    end
    return id, obj
end

---The charger "A" (player 1, Red) at its action menu, in Charge mode, its
---range circle up (as the activation's start draws it).
local function charge_menu(ap)
    local uid, obj = card_unit("A", "player1", CHARGER, { 0, 1, 0 })
    State.current_activation = { unit_id = uid, player_key = "player1", ap = ap or 2 }
    State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
    Phases._action_mode = "charge"
    Bridge._movement_range = { unit_id = uid }
    return uid, obj
end

local function last_lines()
    return vector_calls[#vector_calls] or {}
end

local function is_green(c)
    return c[2] > 0.8 and c[1] < 0.5 and c[3] < 0.5
end
local function is_red(c)
    return c[1] > 0.8 and c[2] < 0.5 and c[3] < 0.5
end

local function circles(lines)
    local out = {}
    for _, ln in ipairs(lines) do
        local pts = ln.points
        if type(pts) == "table" and #pts == 49 then
            local sx, sz = 0, 0
            for i = 1, 48 do
                sx, sz = sx + pts[i][1], sz + pts[i][3]
            end
            local cx, cz = sx / 48, sz / 48
            local dx, dz = pts[1][1] - cx, pts[1][3] - cz
            out[#out + 1] = { x = cx, z = cz, r = math.sqrt(dx * dx + dz * dz), color = ln.color, line = ln }
        end
    end
    return out
end

local function ring_at(lines, x, z, pred)
    for _, c in ipairs(circles(lines)) do
        if math.abs(c.x - x) < 1e-3 and math.abs(c.z - z) < 1e-3 and pred(c.color) then
            return c
        end
    end
    return nil
end

local function lanes(lines)
    local out = {}
    for _, ln in ipairs(lines) do
        if type(ln.points) == "table" and #ln.points == 2 then
            out[#out + 1] = ln
        end
    end
    return out
end

local function by_target(list)
    local out = {}
    for _, e in ipairs(list) do
        out[e.target_id] = e
    end
    return out
end

local function chat()
    return table.concat(said, "\n")
end

local function charge_buttons()
    local out = {}
    for _, e in ipairs(Bridge._unit_buttons) do
        if e.btn_type == "charge" then
            out[e.unit_id] = true
        end
    end
    return out
end

---Let every parked pause elapse (the glide's ticks and the lane's timer).
local function flush()
    for _ = 1, 5000 do
        if _tts_mock.wait_time_step() == 0 then
            return
        end
    end
end

local function drop(obj, x, z)
    obj.hold_at(x, 1, z)
    onObjectDrop("Red", obj)
end

-- ======================================================================
describe("S238 F. review fixes", function()
    it("F2. Single Minded: every ring red with the door's line, the lane red, the drop refused", function()
        local _, obj = charge_menu()
        State.current_activation.single_minded = true
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local got = by_target(Movement.charge_targets("A"))
        assert.are.equal("blocked", got.T.status)
        assert.are.equal("Single Minded: may only move or attack", got.T.reason)
        Bridge._render_overlays()
        assert.truthy(ring_at(last_lines(), 7, 0, is_red))
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state)
        assert.are.equal("Single Minded: may only move or attack", r.text)
        drop(obj, 5.9, 0)
        assert.are.equal(0, #runs)
    end)

    it("F2b. the rings follow the gate on the SAME board (the cache is keyed on it)", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        Bridge._render_overlays()
        assert.truthy(ring_at(last_lines(), 7, 0, is_green), "PRECONDITION: green")
        State.current_activation.single_minded = true
        Bridge._render_overlays()
        assert.truthy(ring_at(last_lines(), 7, 0, is_red), "the gate turned it red, no board change")
    end)

    it("F4a. Frenzied does not stop a charge: green lane and rings, the drop accepted", function()
        local _, obj = charge_menu()
        State.current_activation.frenzied_must_charge = true
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        assert.are.equal("ok", by_target(Movement.charge_targets("A")).T.status)
        assert.are.equal("ok", Bridge.charge_preview_compute("A", { 5.9, 1, 0 }).state)
        drop(obj, 5.9, 0)
        assert.are.equal(1, #runs)
    end)

    it("F4b. an armed Rushdown the unit cannot use: red with the skill's line; the drop refused", function()
        local _, obj = charge_menu()
        Phases._charge_skill_armed = { unit_id = "A", skill_name = "Rushdown" }
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state)
        assert.truthy(r.text:find("^Rushdown: "), r.text)
        assert.are.equal(r.text, by_target(Movement.charge_targets("A")).T.reason)
        drop(obj, 5.9, 0)
        assert.are.equal(0, #runs)
        assert.truthy(chat():find(r.text, 1, true), chat())
    end)

    it("F4c. one AP: red 'Charge failed: insufficient AP'; the drop refused with that line", function()
        local _, obj = charge_menu(1)
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state)
        assert.are.equal("Charge failed: insufficient AP", r.text)
        assert.are.equal("blocked", by_target(Movement.charge_targets("A")).T.status)
        drop(obj, 5.9, 0)
        assert.are.equal(0, #runs)
        assert.truthy(chat():find("Charge failed: insufficient AP", 1, true), chat())
    end)

    describe("F3. several enemies in reach of the landing", function()
        it("two valid: green, and the pick offers both", function()
            local _, obj = charge_menu()
            card_unit("T1", "player2", FOE, { 7, 1, 0.5 })
            card_unit("T2", "player2", FOE, { 7, 1, -0.5 })
            local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
            assert.are.equal("ok", r.state, tostring(r.text))
            drop(obj, 5.9, 0)
            local d = State.pending_decision
            assert.are.equal("action_charge_pick_target", d and d.type)
            assert.are.same({ "T1", "T2" }, d.context.candidates)
        end)

        it("one valid (the other off the traced line): green, charged at once with no pick", function()
            local _, obj = charge_menu()
            card_unit("T1", "player2", FOE, { 7, 1, 0 })
            card_unit("T2", "player2", FOE, { 6.2, 1, 1.4 })
            local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
            assert.are.equal("ok", r.state)
            drop(obj, 5.9, 0)
            assert.are.equal(1, #runs, "charged without a pick (a behaviour change: T2 used to be offered)")
            assert.are.equal("T1", runs[1].target_id)
        end)

        it("none valid: red, no pick, the drop refused", function()
            local _, obj = charge_menu()
            card_unit("T1", "player2", FOE, { 7, 1, 0.8 })
            card_unit("T2", "player2", FOE, { 7, 1, -0.8 })
            local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
            assert.are.equal("refused", r.state)
            drop(obj, 5.9, 0)
            assert.are.equal(0, #runs)
            assert.are_not.equal("action_charge_pick_target", State.pending_decision and State.pending_decision.type)
            assert.truthy(chat():find("Invalid charge: ", 1, true))
        end)
    end)

    it("F4d. a small overshoot is clamped onto 2xSPD: green at the limit; the drop clamps and charges", function()
        local _, obj = charge_menu()
        card_unit("T", "player2", FOE, { 11.3, 1, 0 })
        local r = Bridge.charge_preview_compute("A", { 10.3, 1, 0 })
        assert.are.equal("ok", r.state, tostring(r.text))
        assert.is_near(10, r.dest[1], 1e-6)
        drop(obj, 10.3, 0)
        assert.are.equal(1, #runs)
        assert.is_near(10, runs[1].dest[1], 1e-6)
        assert.truthy(chat():find("Charge clamped to 2xSPD limit", 1, true))
    end)

    it("F4e. the reactive charge's refusal line names a blocking unit by its card name", function()
        card_unit("A", "player1", CHARGER, { 0, 1, 0 })
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        local got
        Phases.reactive_charge("A", "T", function(res)
            got = res
        end, { label = "Sentinel" })
        assert.is_false(got and got.valid)
        assert.truthy(chat():find("blocked by " .. SCREEN, 1, true), chat())
        assert.is_nil(chat():find("blocked by B)", 1, true), chat())
        assert.truthy(tostring(got.reason):find("blocked by B)", 1, true), "the result keeps the raw reason")
    end)

    it("F4f. a husk in the lane: outlined at its own radius (a standee-less husk: 0.4 in)", function()
        charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        State.husks = { h1 = { position = { 2.5, 1, 0.3 }, active = true } }
        local r = Bridge.charge_preview_compute("A", { 5.9, 1, 0 })
        assert.are.equal("refused", r.state, tostring(r.text))
        assert.are.equal("Charge lane blocked by a husk", r.text)
        Bridge._move_preview = { uid = "A", result = r }
        local lines = Bridge._move_preview_lines()
        Bridge._move_preview = nil
        local ring = ring_at(lines, 2.5, 0.3, is_red)
        assert.truthy(ring, "the husk is outlined")
        assert.is_near(Movement.to_tts(Placement.HUSK_BASE_RADIUS + Bridge.CHARGE_AID_RING_GAP), ring.r, 1e-6)
    end)
end)

-- ======================================================================
describe("S238 C. click-to-charge", function()
    local function board()
        local uid, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        card_unit("far", "player2", FOE, { 0, 1, 20 })
        return uid, obj
    end

    it("C1. the Charge buttons are exactly the ringed enemies, labelled Charge, no attack Target", function()
        board()
        Phases.paint_action_targets("A")
        local ringed = {}
        for _, e in ipairs(Bridge._charge_aid_entries("A")) do
            ringed[e.target_id] = true
        end
        assert.are.same(ringed, charge_buttons())
        assert.are.same({ T = true, B = true }, ringed)
        for _, b in ipairs(buttons) do
            assert.are.equal("Charge", b.label)
        end
        for _, e in ipairs(Bridge._unit_buttons) do
            assert.are.equal("charge", e.btn_type)
        end
        local tips = {}
        for _, b in ipairs(buttons) do
            tips[b.guid] = b.tooltip
        end
        assert.are.equal("Charge " .. SCREEN, tips.standee_B)
        assert.truthy(tips.standee_T:find("^Cannot charge " .. FOE .. ": "), tips.standee_T)
    end)

    it("C2. a green click charges through the drag's door with the engine's landing", function()
        board()
        Phases.paint_action_targets("A")
        local landing = by_target(Bridge._charge_aid_entries("A")).B.landing
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(1, #runs)
        assert.are.equal("B", runs[1].target_id)
        assert.is_near(landing[1], runs[1].dest[1], 1e-9)
        assert.is_near(landing[3], runs[1].dest[3], 1e-9)
        assert.are.equal(0, State.current_activation.ap)
        assert.are.same({}, charge_buttons(), "committed: the Charge buttons are gone")
        assert.is_nil(ring_at(last_lines(), 7, 0, is_red), "committed: the rings are gone")
    end)

    it("C2b. the same end state as a drag dropped on the same landing (the real run, glide included)", function()
        Phases._charge_run = orig_charge_run
        Combat._die_override = 1
        Combat._die_override_persist = true
        local function run(by_click)
            reset_all()
            said, vector_calls, buttons = {}, {}, {}
            local _, obj = board()
            Phases.paint_action_targets("A")
            local landing = by_target(Bridge._charge_aid_entries("A")).B.landing
            if by_click then
                onUnitTargetClick(objects.standee_B, "Red")
            else
                drop(obj, landing[1], landing[3])
            end
            local u = State.units.A
            local d = State.pending_decision
            return {
                x = u.position[1],
                z = u.position[3],
                ap = State.current_activation and State.current_activation.ap,
                engaged = Engagement.is_engaged_with("A", "B"),
                decision = d and d.type,
                charged = State.current_activation and State.current_activation.charged_this_activation,
            }
        end
        local by_drag = run(false)
        local by_click = run(true)
        assert.are.same(by_drag, by_click)
        assert.is_true(by_click.charged)
        -- The click's standee glides (a walk is running), the drag's was already there.
        assert.truthy(Bridge._standee_walks.standee_A, "the click's standee is gliding, not teleported")
        local held = objects.standee_A.getPosition()
        assert.is_near(0, held.x, 1e-6, "still at the start when the glide begins")
    end)

    it("C2c. a click whose landing also reaches another enemy charges the clicked one, no pick", function()
        charge_menu()
        card_unit("T1", "player2", FOE, { 7, 1, 0.5 })
        card_unit("T2", "player2", FOE, { 7, 1, -0.5 })
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).T2
        e.landing = { 5.9, 1, 0 } -- in reach of both, valid for both
        onUnitTargetClick(objects.standee_T2, "Red")
        assert.are.equal(1, #runs)
        assert.are.equal("T2", runs[1].target_id)
    end)

    it("C3. the glide's green lane is drawn as the standee starts, stays while it travels, then goes", function()
        Phases._charge_run = orig_charge_run
        Combat._die_override = 1
        Combat._die_override_persist = true
        board()
        onUnitTargetClick(objects.standee_B, "Red")
        assert.truthy(Bridge._charge_flash and Bridge._charge_flash.state == "ok")
        assert.truthy(Bridge._standee_walks.standee_A, "the glide is running")
        local ls = lanes(Bridge._charge_flash_lines(nil))
        assert.are.equal(2, #ls)
        assert.is_true(is_green(ls[1].color))
        flush()
        assert.is_nil(Bridge._charge_flash, "gone after the glide")
    end)

    it("C4. a red click: nothing changes in State, the chat says why, the red lane and the blocker show", function()
        board()
        Phases.paint_action_targets("A")
        local d_before = State.pending_decision
        local ap_before = State.current_activation.ap
        onUnitTargetClick(objects.standee_T, "Red")
        assert.are.equal(0, #runs)
        assert.are.equal(d_before, State.pending_decision, "no prompt changed")
        assert.are.equal(ap_before, State.current_activation.ap)
        assert.are.same({ 0, 1, 0 }, State.units.A.position)
        assert.are.equal("charge", Phases._action_mode)
        assert.truthy(
            chat():find(
                "Cannot charge "
                    .. FOE
                    .. ": could not draw straight line to the point you chose (blocked by "
                    .. SCREEN
                    .. ")",
                1,
                true
            ),
            chat()
        )
        local ls = lanes(last_lines())
        assert.are.equal(2, #ls)
        assert.is_true(is_red(ls[1].color))
        assert.truthy(ring_at(last_lines(), 2.5, 0.6, is_red), "the blocker is outlined")
        -- Leaving Charge mode ends the red lane.
        onToggleChargeMode({ color = "Red" })
        assert.is_nil(Bridge._charge_flash)
        assert.are.equal(0, #lanes(last_lines()))
    end)

    it("C4b. the red lane times out", function()
        board()
        onUnitTargetClick(objects.standee_T, "Red")
        assert.truthy(Bridge._charge_flash)
        flush()
        assert.is_nil(Bridge._charge_flash)
    end)

    it("C5. a stale cached landing is recomputed once, then charged", function()
        board()
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).B
        local good = e.landing
        e.landing = { 0, 1, -6 } -- no enemy in reach there
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(1, #runs, "recomputed and charged")
        assert.is_near(good[1], runs[1].dest[1], 1e-9)
    end)

    it("C5b. a stale 'ok' that is no longer chargeable: refused with the reason, nothing spent", function()
        board()
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).T
        e.status, e.landing = "ok", { 5.9, 1, 0 }
        onUnitTargetClick(objects.standee_T, "Red")
        assert.are.equal(0, #runs)
        assert.are.equal(2, State.current_activation.ap)
        assert.truthy(chat():find("Cannot charge " .. FOE .. ": ", 1, true), chat())
    end)

    it("C6. a Single Minded unit: red buttons, the click refused with the door's line", function()
        board()
        State.current_activation.single_minded = true
        Phases.paint_action_targets("A")
        for _, b in ipairs(buttons) do
            assert.are.same(Bridge.CHARGE_BUTTON_BLOCKED_COLOR, b.color)
        end
        onUnitTargetClick(objects.standee_B, "Red")
        assert.are.equal(0, #runs)
        assert.truthy(chat():find("Cannot charge " .. SCREEN .. ": Single Minded: may only move or attack", 1, true))
    end)

    it("C7. buttons go with the rings: the toggle (attack Targets back), the teardown; a bot gets none", function()
        board()
        Phases._action_mode = nil
        onToggleChargeMode({ color = "Red" })
        assert.are.same({ T = true, B = true }, charge_buttons(), "the toggle painted them")
        onToggleChargeMode({ color = "Red" })
        assert.are.same({}, charge_buttons(), "leaving Charge mode cleared them")
        for _, e in ipairs(Bridge._unit_buttons) do
            assert.are_not.equal("charge", e.btn_type)
        end
        onToggleChargeMode({ color = "Red" })
        assert.are.same({ T = true, B = true }, charge_buttons())
        Bridge.hide_movement_range()
        assert.are.same({}, charge_buttons(), "the activation's teardown cleared them")
        -- A bot's activation: none.
        Bridge._movement_range = { unit_id = "A" }
        State.is_bot = function(pk)
            return pk == "player1"
        end
        Phases.paint_action_targets("A")
        assert.are.same({}, charge_buttons())
    end)

    it("C7b. leaving Charge mode restores the attack Target on an enemy in melee reach", function()
        charge_menu()
        card_unit("E", "player2", FOE, { 1.5, 1, 0 })
        Phases.paint_action_targets("A")
        assert.are.same({ E = true }, charge_buttons())
        onToggleChargeMode({ color = "Red" })
        local attack = false
        for _, e in ipairs(Bridge._unit_buttons) do
            if e.unit_id == "E" and e.btn_type == "attack" then
                attack = true
            end
        end
        assert.is_true(attack, "the attack Target is back")
        assert.are.same({}, charge_buttons())
    end)

    it("C8. a bot / agent answer's target_id is still ignored by the drag door (a pick is raised)", function()
        local _, obj = charge_menu()
        card_unit("T1", "player2", FOE, { 7, 1, 0.5 })
        card_unit("T2", "player2", FOE, { 7, 1, -0.5 })
        obj.hold_at(5.9, 1, 0)
        Phases._action_execute({ action = "charge", destination = { 5.9, 1, 0 }, target_id = "T2" })
        assert.are.equal(0, #runs)
        assert.are.equal("action_charge_pick_target", State.pending_decision and State.pending_decision.type)
    end)
end)

-- ======================================================================
describe("S238 R. round 3 (the independent review)", function()
    local orig_check, orig_resolve_ret
    before_each(function()
        orig_check = Engagement.check_retaliation
        orig_resolve_ret = Combat.resolve_retaliation
    end)
    after_each(function()
        Engagement.check_retaliation = orig_check
        Combat.resolve_retaliation = orig_resolve_ret
        State.hot_seat = nil
        _G.Player = nil
    end)

    local function board()
        local uid, obj = charge_menu()
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        card_unit("B", "player2", SCREEN, { 2.5, 1, 0.6 })
        return uid, obj
    end

    ---An engaged charger: one free hit (from "R"), held until the spec lets it land.
    local function one_retaliator(on_hit)
        Engagement.check_retaliation = function()
            return { retaliators = { "R" } }
        end
        local held = {}
        Combat.resolve_retaliation = function(_, _, cb)
            held.cb = function()
                if on_hit then
                    on_hit()
                end
                cb()
            end
        end
        return held
    end

    it("R1a. with a free hit first, the green lane waits for the move (none while the hit resolves)", function()
        Phases._charge_run = orig_charge_run
        Combat._die_override = 1
        Combat._die_override_persist = true
        board()
        local held = one_retaliator()
        onUnitTargetClick(objects.standee_B, "Red")
        assert.is_function(held.cb, "the free hit is pending")
        assert.is_nil(Bridge._charge_flash, "no lane before the standee moves")
        assert.is_nil(Bridge._standee_walks.standee_A)
        held.cb()
        assert.truthy(Bridge._charge_flash and Bridge._charge_flash.state == "ok", "drawn as the move starts")
        assert.truthy(Bridge._standee_walks.standee_A, "and the glide with it")
    end)

    it("R1b. a free hit that pushes the charger (Knockback, R-S52-1): no lane, no glide, the menu back", function()
        Phases._charge_run = orig_charge_run
        board()
        local held = one_retaliator(function()
            State.units.A.position = { -1, 1, 0 }
        end)
        onUnitTargetClick(objects.standee_B, "Red")
        held.cb()
        assert.is_nil(Bridge._charge_flash)
        assert.are.equal(0, #lanes(last_lines()))
        assert.is_nil(Bridge._standee_walks.standee_A)
        assert.truthy(chat():find("Charge interrupted", 1, true))
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end)

    it("R2. a stale 'ok' recomputed to blocked: the Charge button turns red with the reason", function()
        board()
        Phases.paint_action_targets("A")
        local e = by_target(Bridge._charge_aid_entries("A")).T
        assert.are.equal("blocked", e.status, "PRECONDITION: T is truly blocked")
        e.status, e.landing = "ok", { 5.9, 1, 0 }
        Phases.paint_action_targets("A")
        local function button_of(guid) -- the latest one painted on it
            local found = nil
            for _, b in ipairs(buttons) do
                if b.guid == guid then
                    found = b
                end
            end
            return found
        end
        assert.are.same(Bridge.CHARGE_BUTTON_OK_COLOR, button_of("standee_T").color, "PRECONDITION: painted green")
        onUnitTargetClick(objects.standee_T, "Red")
        assert.are.equal(0, #runs)
        assert.are.same(Bridge.CHARGE_BUTTON_BLOCKED_COLOR, button_of("standee_T").color)
        assert.truthy(button_of("standee_T").tooltip:find("^Cannot charge "))
    end)

    it("R3. every landing the classification can return is one the click accepts (a sweep)", function()
        local seed = 12345
        local function rnd()
            seed = (seed * 1103515245 + 12345) % 2147483648
            return seed / 2147483648
        end
        local checked = 0
        for layout = 1, 40 do
            reset_all()
            charge_menu()
            local tx, tz = 2 + rnd() * 9, (rnd() - 0.5) * 8
            card_unit("T", "player2", FOE, { tx, 1, tz })
            for k = 1, math.floor(rnd() * 3) do
                local f = 0.3 + rnd() * 0.5
                card_unit("S" .. k, "player2", SCREEN, { tx * f, 1, tz * f + (rnd() - 0.5) * 2.5 })
            end
            if layout % 3 == 0 then
                card_unit("T2", "player2", FOE, { tx + (rnd() - 0.5) * 2, 1, tz + 1.4 })
            end
            for _, eid in ipairs({ "T", "T2", "S1", "S2" }) do
                if State.units[eid] then
                    local ok, dest = Movement.pure_query(Movement.charge_door_landing_any, "A", eid)
                    if ok and dest then
                        checked = checked + 1
                        local okc, acc = Movement.pure_query(Phases.charge_landing_accepts, "A", eid, dest)
                        assert.is_true(
                            okc and acc,
                            "layout " .. layout .. ": " .. eid .. " landing refused by the click"
                        )
                    end
                end
            end
        end
        assert.is_true(checked >= 20, "the sweep reached landings: " .. checked)
    end)

    it("R4. Charge -> Shift: the Charge buttons go at once and the attack Target comes back", function()
        charge_menu()
        card_unit("E", "player2", FOE, { 1.5, 1, 0 })
        Phases._charge_skill_armed = { unit_id = "A", skill_name = "Rushdown" }
        Phases.paint_action_targets("A")
        assert.are.same({ E = true }, charge_buttons(), "PRECONDITION")
        onToggleShiftMode({ color = "Red" })
        assert.are.equal("shift", Phases._action_mode)
        assert.are.same({}, charge_buttons())
        local attack = false
        for _, e in ipairs(Bridge._unit_buttons) do
            attack = attack or (e.unit_id == "E" and e.btn_type == "attack")
        end
        assert.is_true(attack, "the attack Target is back")
        assert.is_nil(Phases._charge_skill_armed, "the arm is dropped as by the Charge toggle")
    end)

    it(
        "R5. a queued menu paints no Charge buttons, keeps the live picker's; a leftover Charge button is not a target",
        function()
            board()
            local resolved = {}
            UI_Decision.resolve = function(p)
                resolved[#resolved + 1] = p
            end
            State.pending_decision = { type = "cleave_attack", player_key = "player1", context = {} }
            Bridge.show_attack_target_buttons({ { unit_id = "T", attack_type = "melee" } }, "cleave")
            Phases.paint_action_targets("A")
            Bridge._render_overlays()
            assert.are.same({}, charge_buttons())
            assert.are.equal(1, #Bridge._unit_buttons, "the Cleave button is untouched")
            -- A leftover Charge button on T while the Cleave pick is live: ignored.
            Bridge._unit_buttons = { { guid = "standee_T", unit_id = "T", attack_type = "melee", btn_type = "charge" } }
            onUnitTargetClick(objects.standee_T, "Red")
            assert.are.equal(0, #resolved, "never answered as a Cleave target")
            assert.is_false(Phases.charge_click("A", "B"), "charge_click refuses off the menu")
            assert.are.equal(0, #runs)
            -- The menu promoted: the render repaints the Charge buttons.
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            Bridge._unit_buttons = {}
            Bridge._render_overlays()
            assert.are.same({ T = true, B = true }, charge_buttons())
        end
    )

    it("R6. renders with nothing changed reuse the classification (no landing search per tick)", function()
        board()
        local calls = 0
        local orig = Movement.charge_targets
        Movement.charge_targets = function(...)
            calls = calls + 1
            return orig(...)
        end
        for _ = 1, 25 do
            Bridge._render_overlays()
        end
        Movement.charge_targets = orig
        assert.are.equal(1, calls)
        assert.are.same({ T = true, B = true }, charge_buttons())
    end)

    it("R7a. online: a click from the wrong colour does nothing", function()
        board()
        State.hot_seat = false
        _G.Player = { Red = { color = "Red", seated = true }, Blue = { color = "Blue", seated = true } }
        State.players.player1.color = "Red"
        Phases.paint_action_targets("A")
        onUnitTargetClick(objects.standee_B, "Blue")
        onUnitTargetClick(objects.standee_T, "Blue")
        assert.are.equal(0, #runs)
        assert.are.equal(2, State.current_activation.ap)
        assert.is_nil(chat():find("Cannot charge", 1, true))
        assert.is_nil(Bridge._charge_flash)
    end)

    it("R7b. a second click while the charge's free hit / die roll is pending changes nothing", function()
        Phases._charge_run = orig_charge_run
        board()
        local held = one_retaliator()
        local execs = 0
        local orig_exec = Phases._action_charge_execute
        Phases._action_charge_execute = function(...)
            execs = execs + 1
            return orig_exec(...)
        end
        onUnitTargetClick(objects.standee_B, "Red")
        State.pending_decision = { type = "die_roll", player_key = "player1", context = {} }
        onUnitTargetClick(objects.standee_B, "Red")
        onUnitTargetClick(objects.standee_T, "Red")
        Phases._action_charge_execute = orig_exec
        assert.are.equal(1, execs)
        assert.are.equal(0, State.current_activation.ap)
        assert.is_function(held.cb)
        assert.is_nil(chat():find("Cannot charge", 1, true))
    end)

    it("R7c. a click with Rushdown armed: the skill is carried, on_skill_used fires, the arm is spent", function()
        card_unit("A", "player1", "Nar'Tak Bluebane", { 0, 1, 0 }, true)
        State.current_activation = { unit_id = "A", player_key = "player1", ap = 2 }
        State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
        Phases._action_mode = "charge"
        Phases._charge_skill_armed = { unit_id = "A", skill_name = "Rushdown" }
        Bridge._movement_range = { unit_id = "A" }
        card_unit("T", "player2", FOE, { 7, 1, 0 })
        local used = {}
        Events.on("on_skill_used", function(p)
            used[#used + 1] = p.skill_name
        end)
        assert.are.equal("ok", by_target(Bridge._charge_aid_entries("A")).T.status, chat())
        onUnitTargetClick(objects.standee_T, "Red")
        assert.are.equal(1, #runs)
        assert.are.same({ "Rushdown" }, used)
        assert.is_nil(Phases._charge_skill_armed)
        assert.truthy(chat():find("uses Rushdown", 1, true))
    end)
end)
