-- S60 / audit CA-19 + CA-16: Flying reaches the charge path and never ENDS
-- on an obstacle; a mover's swept BASE, not its centre line, is what terrain
-- regions block.
--
-- WHAT WAS WRONG (CA-19). `is_flying` was read in exactly one place,
-- Movement.validate_move, and its `if not is_flying then` block enclosed BOTH
-- the swept path test AND the destination-overlap check -- so a flyer could
-- legally END a move with its base inside a tall block (§15 / SKILL_DB: "pass
-- over", not "end on"). Movement.validate_charge_destination and
-- can_charge_any never read Flying, so a flyer's charge was blocked by an
-- intervening model like a walker's (§15 FAQ: "CAN fly over other enemies
-- during a charge"). And the charge sweep EXCLUDED the target for everyone,
-- so even a walker's straight line could cross its own target's base -- the
-- FAQ's "cannot end charge behind the target" had no implementation for
-- anybody (the audit row called it moot; it was not flyer-only).
--
-- WHAT WAS WRONG (CA-16). Movement.has_clear_charge_path rim-swept models and
-- husks (charger_radius + radius) but tested regions with
-- Terrain.segment_blocked_by_region -- a ZERO-WIDTH centre line. Two tall
-- blocks 2" apart let a 1.5"-wide base through, against §6.2 ("cannot squeeze
-- through gaps narrower than its base"). Shift keeps the line: §6.5 grants a
-- shift exactly that squeeze.
--
-- WHAT THIS PINS.
--   F. Flying on a charge: a flyer's landing predicate passes over every OTHER
--      model, husk and region on the way, but its swept base may not cross its
--      own TARGET's base; a walker's may not either (owner's choice, S60: one
--      rule for all chargers). Straight-in and base-touching landings still
--      pass for both; a flank does not (S128, RB p12 Charge Example 2). Clause 2 (base vs region at the landing) is
--      unchanged for flyers. can_charge_any and the executor inherit it.
--   M. Flying on a move: the destination-overlap check applies to flyers; a
--      flyer may not END on a model or husk either. Passing over stays legal.
--   B. The band: a walker's straight line between two tall regions narrower
--      than its base is refused; a flyer threads it; a unit already clipping
--      a region at its origin can still leave; can_charge_any and the charge
--      landing predicate inherit the band.
--   D. Source fences so the two shapes cannot grow back.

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

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = 20
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local FLYING = { { name = "Flying", level = 1 } }

---@param id string
---@param owner string
---@param pos table
---@param opts table|nil
local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        guid = opts.guid or ("standee_" .. id),
        max_health = opts.max_health or 20,
        health = opts.health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        base_radius = opts.base_radius,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Every guid measures `radius`.
local function stub_bridge_radius(radius)
    Bridge.get_base_radius = function()
        return radius
    end
end

---A square terrain piece centred at (cx, cz) with half-width h; `kind` makes
---it an obstacle region (tall / short).
---@param opts table { guid, card_name, center = {cx, cz}, half, kind }
local function register_square_terrain(opts)
    local cx, cz = opts.center[1], opts.center[2]
    local h = opts.half or 1.0
    local poly = { { cx - h, cz - h }, { cx + h, cz - h }, { cx + h, cz + h }, { cx - h, cz + h } }
    local fp = Geometry.make_footprint({ poly }, { cx, cz }, 0)
    local regions = nil
    if opts.kind then
        regions = { { kind = opts.kind, polygon = poly } }
    end
    Terrain.register_terrain({
        guid = opts.guid or "tt",
        card_name = opts.card_name or "Test Terrain",
        position = { cx, 0, cz },
        footprint = fp,
        regions = regions,
        skills = {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function count_lines(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function count_attacks()
    local spy = { calls = 0 }
    local orig = Actions.perform_attack
    Actions.perform_attack = function(a, t, kind, cb, opts)
        spy.calls = spy.calls + 1
        return orig(a, t, kind, cb, opts)
    end
    return spy
end

-- =========================================================================
-- F. Flying on a charge
-- =========================================================================

describe("S60 CA-19 F: a flyer's charge passes over everything but its target", function()
    -- Charger A at the origin, target F at x = 7 (rim 5.5" with 0.75 bases).
    -- Landing (5, 0): rim gap to F = 7 - 5 - 1.5 = 0.5" (melee reach). A
    -- blocker centred (2.5, 0) sits squarely on the line.
    local function fixture(charger_opts)
        unit("A", "player1", { 0, 1, 0 }, charger_opts)
        unit("F", "player2", { 7, 1, 0 })
        stub_bridge_radius(0.75)
    end

    it("F0. Movement.is_flying is the one read: true with the skill, false without, false for an unknown id", function()
        fixture({ skills = FLYING })
        assert.is_true(Movement.is_flying("A"))
        assert.is_false(Movement.is_flying("F"))
        assert.is_false(Movement.is_flying("nobody"))
    end)

    it("F1. a flyer's landing beyond an intervening ENEMY model is accepted; a walker's is refused", function()
        fixture({ skills = FLYING })
        unit("B", "player2", { 2.5, 1, 0 })
        local fly = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_true(fly.valid, fly.reason)
        -- The same geometry for a walker: the pre-S60 refusal, byte-identical.
        reset_all()
        fixture()
        unit("B", "player2", { 2.5, 1, 0 })
        local walk = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_false(walk.valid)
        assert.are.equal("B", walk.blocker)
        assert.are.equal("could not draw straight line to the point you chose (blocked by B)", walk.reason)
    end)

    it("F2. a flyer passes over an ALLY on the line", function()
        fixture({ skills = FLYING })
        unit("B", "player1", { 2.5, 1, 0 })
        local res = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)

    it("F3. a flyer passes over a HUSK on the line", function()
        fixture({ skills = FLYING })
        State.add_test_husk({ husk_id = "h1", guid = "husk_standee", position = { 2.5, 1, 0 } })
        local res = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_true(res.valid, res.reason)
        -- The same husk mid-path blocks a walker, and it is the husk that blocks.
        reset_all()
        fixture()
        State.add_test_husk({ husk_id = "h1", guid = "husk_standee", position = { 2.5, 1, 0 } })
        local walk = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_false(walk.valid)
        assert.are.equal("h1", walk.blocker)
    end)

    it("F4. a flyer passes over a TALL region on the centre line; a walker is refused by it", function()
        fixture({ skills = FLYING })
        -- 1" square astride the line: x in [2, 3], z in [-0.5, 0.5]. The
        -- landing rim (x = 4.25) is clear of its right edge.
        register_square_terrain({
            guid = "rock",
            card_name = "Basalt Spur",
            center = { 2.5, 0 },
            half = 0.5,
            kind = "tall",
        })
        local fly = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_true(fly.valid, fly.reason)
        reset_all()
        fixture()
        register_square_terrain({
            guid = "rock",
            card_name = "Basalt Spur",
            center = { 2.5, 0 },
            half = 0.5,
            kind = "tall",
        })
        local walk = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_false(walk.valid)
        -- A region blocker is named by its CARD, not its guid (S60 review: the
        -- band makes terrain refusals common and a player reads the line).
        assert.are.equal("Basalt Spur", walk.blocker)
        assert.are.equal("could not draw straight line to the point you chose (blocked by Basalt Spur)", walk.reason)
    end)

    it("F5. a flyer may NOT land behind its target: a line through the target's base is refused", function()
        fixture({ skills = FLYING })
        -- (9.2, 0): rim gap to F = 9.2 - 7 - 1.5 = 0.7" (melee reach), but
        -- the segment from the origin runs straight through F's centre.
        local res = Movement.validate_charge_destination("A", "F", { 9.2, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal("F", res.blocker)
        assert.is_truthy(
            string.find(res.reason or "", "cannot end a charge through or behind the target", 1, true),
            res.reason
        )
    end)

    it("F6. a WALKER may not land behind its target either (one rule for all chargers)", function()
        fixture()
        local res = Movement.validate_charge_destination("A", "F", { 9.2, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal("F", res.blocker)
        -- And a slide past the flank whose swept base cuts deep into the
        -- target mid-path: (8.6, 1.0) is in reach (gap 0.39") but the closest
        -- approach of the segment to F's centre is 0.81" -- a 0.69" cut,
        -- past the 0.5" "minor adjustment" slack.
        local slide = Movement.validate_charge_destination("A", "F", { 8.6, 1, 1.0 })
        assert.is_false(slide.valid)
        assert.are.equal("F", slide.blocker)
    end)

    it("F6b. a base-TOUCHING landing beside the target passes (the swept clip is within the nudge slack)", function()
        -- S60 review (lenses A, B, C): the strict sweep refused (7, 1.5) -- rims
        -- touching, directly beside F -- because the closest approach is
        -- 1.467" against 1.5", a 0.033" clip. That is the point the executor's
        -- clamp nudges every side drop TO, so every side charge was refused.
        -- §6.4 allows "minor adjustments around obstacles": the target clause
        -- carries Config.PLACEMENT_AUTOCORRECT_TOLERANCE of slack.
        for _, opts in ipairs({ {}, { skills = FLYING } }) do
            reset_all()
            fixture(opts)
            -- S128 amendment (owner call 2026-11-15; RB p12 Charge Example 2:
            -- "while the Mauler can make it to the side of the Shieldmage, it
            -- cannot be positioned out of the traced LoS trajectory"): a landing
            -- BESIDE the target now passes clause 3 (the slack below) and is
            -- refused by clause 3b, off the trajectory -- no flank.
            -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on
            -- a traced line, Movement.charge_base_on_traced_line): (7, +-1.5),
            -- base contact 90 degrees round, keeps the base 0.7586" from the
            -- tangent line's end (radius 0.75 + 0.01) -- on it, so these two
            -- pass clause 3 AND 3b now (S60's own verdict again). (8, 1.6),
            -- behind F's side, is 1.34" off every line: still refused by 3b.
            for _, dest in ipairs({ { 7, 1, 1.5 }, { 7, 1, -1.5 } }) do
                local res = Movement.validate_charge_destination("A", "F", dest)
                assert.is_true(
                    res.valid,
                    string.format(
                        "touching landing (%s, %s) %s: %s",
                        dest[1],
                        dest[3],
                        opts.skills and "flying" or "walking",
                        tostring(res.reason)
                    )
                )
            end
            for _, dest in ipairs({ { 8, 1, 1.6 } }) do
                local res = Movement.validate_charge_destination("A", "F", dest)
                assert.is_false(res.valid)
                assert.is_true(
                    res.off_trajectory == true,
                    string.format(
                        "touching landing (%s, %s) %s passes clause 3, refused by 3b: %s",
                        dest[1],
                        dest[3],
                        opts.skills and "flying" or "walking",
                        tostring(res.reason)
                    )
                )
            end
        end
        -- The slack is the Config value, not a literal: with it at zero the
        -- touching side landing is refused again.
        reset_all()
        fixture()
        local saved = Config.PLACEMENT_AUTOCORRECT_TOLERANCE
        Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 0
        local strict = Movement.validate_charge_destination("A", "F", { 7, 1, 1.5 })
        Config.PLACEMENT_AUTOCORRECT_TOLERANCE = saved
        assert.is_false(strict.valid, "with no slack the 0.033 clip refuses")
        assert.are.equal("F", strict.blocker)
        assert.is_nil(strict.off_trajectory, "clause 3's own refusal, before 3b")
    end)

    it(
        "F6c. a landing OVERLAPPING the target (no nudge: a bot's raw point) is refused with the target named",
        function()
            fixture()
            -- (6.2, 0): centre distance 0.8 < 1.5 -- a point a drag would have been
            -- nudged away from, but a headless caller asks about it raw.
            local res = Movement.validate_charge_destination("A", "F", { 6.2, 1, 0 })
            assert.is_false(res.valid)
            assert.are.equal("F", res.blocker)
        end
    )

    it("F7. straight-in and base-touching landings pass for a walker AND a flyer; a flank does not", function()
        for _, opts in ipairs({ {}, { skills = FLYING } }) do
            reset_all()
            fixture(opts)
            -- S128 amendment (owner call 2026-11-15; RB p12 Charge Example 2,
            -- quoted at F6b): the flank at (7, 2.5) -- gap 1.0", closest
            -- approach 2.35" > 1.5" -- used to pass here; it is refused now.
            local flank = Movement.validate_charge_destination("A", "F", { 7, 1, 2.5 })
            assert.is_false(flank.valid)
            assert.is_true(flank.off_trajectory == true, tostring(flank.reason))
            -- straight-in at melee reach; base-touching (centre 1.5 from F).
            for _, dest in ipairs({ { 5, 1, 0 }, { 5.5, 1, 0 } }) do
                local res = Movement.validate_charge_destination("A", "F", dest)
                assert.is_true(
                    res.valid,
                    string.format(
                        "landing (%s, %s) %s must pass: %s",
                        dest[1],
                        dest[3],
                        opts.skills and "flying" or "walking",
                        tostring(res.reason)
                    )
                )
            end
        end
    end)

    it("F12. a flyer may not END its charge on a bystander: the landing predicate and can_charge_any refuse", function()
        -- S60 review BLOCKER (all three lenses): under `fly` the sweep skipped
        -- every model, and nothing replaced the clamped endpoint a walker
        -- gets from it -- a flyer's landing dead on top of an ally validated,
        -- and Frenzied's "if able" compelled a charge whose only straight-in
        -- stop point was occupied.
        fixture({ skills = FLYING })
        unit("B", "player1", { 5, 1, 0.3 })
        local on = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_false(on.valid)
        assert.are.equal("B", on.blocker)
        assert.is_truthy(string.find(on.reason or "", "destination overlaps B", 1, true), on.reason)
        -- The direct stop point on F from the origin is x = 4.5; an ally there
        -- makes the flyer "not able".
        reset_all()
        fixture({ skills = FLYING })
        assert.is_true(Movement.can_charge_any("A"), "PRECONDITION: able with nothing in the way")
        unit("B", "player1", { 4.5, 1, 0 })
        assert.is_false(Movement.can_charge_any("A"))
    end)

    it("F8. a flyer's landing whose BASE clips a tall region is still refused (clause 2 is for everyone)", function()
        fixture({ skills = FLYING })
        -- S59 C1's rock: top edge z = -1.1; a landing at (5, -0.6) puts the
        -- rim at z = -1.35.
        register_square_terrain({
            guid = "rock",
            card_name = "Basalt Spur",
            center = { 5, -2.1 },
            half = 1,
            kind = "tall",
        })
        local res = Movement.validate_charge_destination("A", "F", { 5, 1, -0.6 })
        assert.is_false(res.valid)
        assert.is_truthy(
            string.find(res.reason or "", "destination overlaps obstacle Basalt Spur", 1, true),
            res.reason
        )
    end)

    it("F9. can_charge_any is TRUE for a Frenzied flyer whose only approach is over a model", function()
        -- movement_spec's soft-lock example, with wings: enemy at 6" (in
        -- 2xSPD), an ally on the approach at 2" -- 0.6" off the centre line
        -- (S65, CA-14: units screen LoS, which a flyer still needs to
        -- declare; a rim point of E stays visible while the 1.5" swept base
        -- still clips the ally).
        unit("A", "player1", { 0, 1, 0 }, { skills = FLYING })
        unit("E", "player2", { 6, 1, 0 })
        unit("wall", "player1", { 2, 1, 0.6 })
        stub_bridge_radius(0.75)
        assert.is_true(Movement.can_charge_any("A"))
        reset_all()
        unit("A", "player1", { 0, 1, 0 })
        unit("E", "player2", { 6, 1, 0 })
        unit("wall", "player1", { 2, 1, 0.6 })
        -- S246: a walker may sidestep inside its traced line, so a second ally
        -- closes the gap below the wall (2.5" apart, a 1.5" base cannot pass)
        unit("wall2", "player1", { 2, 1, -1.9 })
        stub_bridge_radius(0.75)
        assert.is_false(Movement.can_charge_any("A"), "the walker is still not 'able'")
    end)

    it("F10. the executor completes a flyer's over-the-model charge: 2 AP spent, the attack lands", function()
        fixture({ skills = FLYING })
        -- S65 (CA-14): 0.6" off the line -- F peeks past B, the path still crosses B
        unit("B", "player2", { 2.5, 1, 0.6 })
        open_activation("A")
        local ap_before = State.current_activation.ap
        local lines = capture_prints()
        local attacks = count_attacks()
        Phases._action_charge_execute("A", "F", { 5, 1, 0 })
        assert.are.equal(0, count_lines(lines, "Invalid charge"), table.concat(lines, "\n"))
        assert.are.equal(1, attacks.calls, "the charge attack lands")
        assert.is_near(5, State.units.A.position[1], 0.0001)
        assert.are.equal(
            ap_before - Config.AP_COST_SHIFT,
            State.current_activation and State.current_activation.ap or -1
        )
    end)

    it("F11. the executor refuses a landing behind the target and prints the new line, no AP spent", function()
        fixture({ skills = FLYING })
        open_activation("A")
        local ap_before = State.current_activation.ap
        local lines = capture_prints()
        local attacks = count_attacks()
        Phases._action_charge_execute("A", "F", { 9.2, 1, 0 })
        assert.are.equal(
            1,
            count_lines(lines, "Invalid charge: cannot end a charge through or behind the target"),
            table.concat(lines, "\n")
        )
        assert.are.equal(0, attacks.calls)
        assert.are.equal(0, State.units.A.position[1], "the charger did not move")
        assert.are.equal(ap_before, State.current_activation.ap, "no AP spent")
    end)
end)

-- =========================================================================
-- M. Flying on a move
-- =========================================================================

describe("S60 CA-19 M: a flyer passes over, it does not end on", function()
    local function flyer(pos)
        unit(
            "A",
            "player1",
            pos or { 0, 1, 0 },
            { skills = FLYING, stats = { acc = 0, pow = "2/1", rng = 0, spd = 10, def = 3, hp = 20 } }
        )
        stub_bridge_radius(0.75)
        assert.is_true(Movement.is_flying("A"), "PRECONDITION: the mover flies")
    end

    it("M1. a flyer's move ending with its base inside a tall region is refused", function()
        flyer()
        register_square_terrain({
            guid = "rock",
            card_name = "Basalt Spur",
            center = { 5, -2.1 },
            half = 1,
            kind = "tall",
        })
        local res = Movement.validate_move("A", { 5, 1, -0.6 })
        assert.is_false(res.valid)
        assert.is_truthy(
            string.find(res.reason or "", "destination overlaps obstacle Basalt Spur", 1, true),
            res.reason
        )
    end)

    it("M1b. a flyer's move over the same rock to a clear point is accepted (passing over stays legal)", function()
        flyer()
        register_square_terrain({
            guid = "rock",
            card_name = "Basalt Spur",
            center = { 3, 0 },
            half = 1,
            kind = "tall",
        })
        local res = Movement.validate_move("A", { 7, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)

    it("M2. a flyer's move ending ON a model is refused; over it to a clear point is accepted", function()
        flyer()
        unit("B", "player2", { 6, 1, 0 })
        local on = Movement.validate_move("A", { 6, 1, 0.5 })
        assert.is_false(on.valid)
        assert.is_truthy(string.find(on.reason or "", "destination overlaps B", 1, true), on.reason)
        local over = Movement.validate_move("A", { 9, 1, 0 })
        assert.is_true(over.valid, over.reason)
    end)

    it("M3. a flyer's move ending ON a husk is refused", function()
        flyer()
        State.add_test_husk({ husk_id = "h1", guid = "husk_standee", position = { 6, 1, 0 } })
        local res = Movement.validate_move("A", { 6, 1, 0.5 })
        assert.is_false(res.valid)
        assert.is_truthy(string.find(res.reason or "", "destination overlaps h1", 1, true), res.reason)
    end)

    it(
        "M5. a WALKER whose rim clips a region at the destination reads the destination reason, not the path's",
        function()
            -- S60 review (lens C): the destination check runs BEFORE the sweep so
            -- a rim clip keeps its specific line; nothing pinned that for a
            -- walker. S59 C1's geometry: the rock's top edge is z = -1.1, a
            -- landing at (5, -0.6) puts the 0.75 rim 0.25" inside it; the centre
            -- line never touches the rock, the band would.
            unit("A", "player1", { 0, 1, 0 }, { stats = { acc = 0, pow = "2/1", rng = 0, spd = 10, def = 3, hp = 20 } })
            stub_bridge_radius(0.75)
            register_square_terrain({
                guid = "rock",
                card_name = "Basalt Spur",
                center = { 5, -2.1 },
                half = 1,
                kind = "tall",
            })
            local res = Movement.validate_move("A", { 5, 1, -0.6 })
            assert.is_false(res.valid)
            assert.are.equal("destination overlaps obstacle Basalt Spur", res.reason)
        end
    )

    it(
        "M4. Movement.position_blocked_by_model: a circle-vs-circle read over units and husks with exclusions",
        function()
            unit("A", "player1", { 0, 1, 0 })
            unit("B", "player2", { 3, 1, 0 })
            stub_bridge_radius(0.75)
            local blocked, id = Movement.position_blocked_by_model({ 3, 1, 1.4 }, 0.75, { A = true })
            assert.is_true(blocked)
            assert.are.equal("B", id)
            blocked = Movement.position_blocked_by_model({ 3, 1, 1.6 }, 0.75, { A = true })
            assert.is_false(blocked, "1.6 > 1.5: clear")
            blocked = Movement.position_blocked_by_model({ 3, 1, 1.4 }, 0.75, { A = true, B = true })
            assert.is_false(blocked, "an excluded model does not block")
        end
    )
end)

-- =========================================================================
-- B. The band: a mover's swept BASE against terrain regions
-- =========================================================================

describe("S60 CA-16 B: terrain blocks the swept base, not just the centre line", function()
    local FAST = { acc = 0, pow = "2/1", rng = 0, spd = 10, def = 3, hp = 20 }
    local KINDS = { tall = true, short = true }

    ---Two tall 2"-squares either side of the x axis: z in [-3, -1] and
    ---[1, 3], x in [4, 6]. The corridor between them is 2.0" wide, so the
    ---centre line z = 0 is clear of both; a 1.1" base (2.2" wide) cannot
    ---pass, a 0.75" base (1.5" wide) can.
    local function corridor()
        register_square_terrain({
            guid = "south",
            card_name = "South Block",
            center = { 5, -2 },
            half = 1,
            kind = "tall",
        })
        register_square_terrain({
            guid = "north",
            card_name = "North Block",
            center = { 5, 2 },
            half = 1,
            kind = "tall",
        })
    end

    it("B0. Terrain.band_blocked_by_region: the corridor line is clear as a line and blocked as a band", function()
        corridor()
        local line = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, KINDS)
        assert.is_false(line, "PRECONDITION: the centre line threads the gap")
        local wide, entry = Terrain.band_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, 1.1, KINDS)
        assert.is_true(wide)
        assert.is_not_nil(entry)
        local narrow = Terrain.band_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, KINDS)
        assert.is_false(narrow, 'a 1.5"-wide base fits a 2" gap')
        -- A band that misses by its radius: the path along z = -4.2 runs
        -- 1.2" below the south block's bottom edge (z = -3).
        assert.is_false(Terrain.band_blocked_by_region({ 0, 1, -4.2 }, { 10, 1, -4.2 }, 1.1, KINDS))
        assert.is_true(Terrain.band_blocked_by_region({ 0, 1, -4.0 }, { 10, 1, -4.0 }, 1.1, KINDS), '1.0" < 1.1"')
    end)

    it("B1. a walker whose base is wider than the gap is refused the move; the narrower base passes", function()
        corridor()
        unit("A", "player1", { 0, 1, 0 }, { stats = FAST })
        stub_bridge_radius(1.1)
        local res = Movement.validate_move("A", { 10, 1, 0 })
        assert.is_false(res.valid)
        assert.is_truthy(string.find(res.reason or "", "path blocked by", 1, true), res.reason)
        stub_bridge_radius(0.75)
        assert.is_true(Movement.validate_move("A", { 10, 1, 0 }).valid)
    end)

    it("B2. has_clear_charge_path names the region's CARD as the blocker", function()
        corridor()
        local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 1.1, {})
        assert.is_false(clear)
        assert.is_true(blocker == "South Block" or blocker == "North Block", "got " .. tostring(blocker))
    end)

    it("B3. ONE region beside the path, within the radius but off the line, blocks", function()
        -- A square whose bottom edge is z = 0.8: the line z = 0 misses it,
        -- a 1.1" band reaches it, a 0.75" band does not.
        register_square_terrain({
            guid = "side",
            card_name = "Side Block",
            center = { 5, 1.8 },
            half = 1,
            kind = "tall",
        })
        local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 1.1, {})
        assert.is_false(clear)
        assert.is_true((Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, {})))
    end)

    it(
        "B4. a unit whose base already clips a region at its origin can move AWAY (exemption 2) but not THROUGH",
        function()
            -- Square x in [-2.5, -0.5]; a 1.1" base at the origin has its rim at
            -- x = -1.1: clipping. Deploy / forced movement can leave a unit here.
            register_square_terrain({
                guid = "edge",
                card_name = "Edge Block",
                center = { -1.5, 0 },
                half = 1,
                kind = "tall",
            })
            unit("A", "player1", { 0, 1, 0 }, { stats = FAST })
            stub_bridge_radius(1.1)
            assert.is_true(
                Terrain.circle_overlaps_region({ 0, 1, 0 }, 1.1, KINDS),
                "PRECONDITION: the base clips the block"
            )
            local away = Movement.validate_move("A", { 6, 1, 0 })
            assert.is_true(away.valid, away.reason)
            -- S193: at SPD 10 a legal 8.01" route goes ROUND the block (up the face to (0, 2), then over; the
            -- 7.29" curve that dipped deeper past the corner is refused since the clip-deeper ruling,
            -- s193_clip_deeper_spec C7); 6" keeps only the chord
            local through = Movement.validate_move("A", { -5, 1, 0 }, { max_inches = 6 })
            assert.is_false(through.valid, "the centre line still may not cross the region")
        end
    )

    it("B4b. the same with a SHORT region, where only the band's own centre-line clause can refuse", function()
        -- S60 review (lenses A and C): with a TALL region B4's "through" half
        -- is refused by has_loe first, so exemption 2's centre-line clause had
        -- no cover -- replacing it with a plain skip left the suite green. A
        -- short region never reaches has_loe.
        register_square_terrain({
            guid = "edge",
            card_name = "Low Edge",
            center = { -1.5, 0 },
            half = 1,
            kind = "short",
        })
        unit("A", "player1", { 0, 1, 0 }, { stats = FAST })
        stub_bridge_radius(1.1)
        assert.is_true(Terrain.circle_overlaps_region({ 0, 1, 0 }, 1.1, KINDS), "PRECONDITION: the base clips it")
        assert.is_true(Movement.validate_move("A", { 6, 1, 0 }).valid, "away is legal")
        -- S193: at SPD 10 a legal 8.01" route goes ROUND the block (B4); 6" keeps only the chord
        local through = Movement.validate_move("A", { -5, 1, 0 }, { max_inches = 6 })
        assert.is_false(through.valid)
        assert.is_truthy(string.find(through.reason or "", "path blocked by Low Edge", 1, true), through.reason)
    end)

    it("B5. a unit whose CENTRE is inside a region can leave it (exemption 1, unchanged)", function()
        register_square_terrain({
            guid = "inside",
            card_name = "Inside Block",
            center = { 0, 0 },
            half = 1,
            kind = "tall",
        })
        unit("A", "player1", { 0, 1, 0 }, { stats = FAST })
        stub_bridge_radius(1.1)
        local res = Movement.validate_move("A", { 6, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)

    it("B6. a flyer threads the corridor whatever its base", function()
        corridor()
        unit("A", "player1", { 0, 1, 0 }, { stats = FAST, skills = FLYING })
        stub_bridge_radius(1.1)
        local res = Movement.validate_move("A", { 10, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)

    -- SPD 5 (2xSPD = 10"): E at x = 11 is in range at both radii (rim 8.8 /
    -- 9.5). The direct stop point at 1.1 is x = 7.8, at 0.75 x = 8.5 -- both
    -- PAST the blocks (x in [4, 6]) with the base clear of them (rim at 6.7
    -- or more), so only the PATH through the corridor can refuse.
    local SPD5 = { acc = 0, pow = "2/1", rng = 0, spd = 5, def = 3, hp = 20 }

    it(
        "B7. can_charge_any is false for a walker whose only approach threads the gap, true for the narrower base",
        function()
            corridor()
            unit("A", "player1", { 0, 1, 0 }, { stats = SPD5 })
            unit("E", "player2", { 11, 1, 0 })
            stub_bridge_radius(1.1)
            assert.is_true(Movement.validate_charge("A", "E").valid, "PRECONDITION: E is in charge range")
            assert.is_false(
                Terrain.circle_overlaps_region({ 7.8, 1, 0 }, 1.1, KINDS),
                "PRECONDITION: the direct stop point's base is clear of the blocks"
            )
            assert.is_false(Movement.can_charge_any("A"))
            stub_bridge_radius(0.75)
            assert.is_true(Movement.can_charge_any("A"))
        end
    )

    it("B8. a charge landing reached only through the gap is refused by the landing predicate", function()
        corridor()
        unit("A", "player1", { 0, 1, 0 }, { stats = SPD5 })
        unit("E", "player2", { 11, 1, 0 })
        stub_bridge_radius(1.1)
        assert.is_false(
            Terrain.circle_overlaps_region({ 8, 1, 0 }, 1.1, KINDS),
            "PRECONDITION: the landing's own base is clear of the blocks (clause 2 cannot be what refuses)"
        )
        local res = Movement.validate_charge_destination("A", "E", { 8, 1, 0 })
        assert.is_false(res.valid)
        assert.is_true(res.blocker == "South Block" or res.blocker == "North Block", "got " .. tostring(res.blocker))
        assert.is_truthy(string.find(res.reason or "", "could not draw straight line", 1, true), res.reason)
        stub_bridge_radius(0.75)
        assert.is_true(Movement.validate_charge_destination("A", "E", { 8, 1, 0 }).valid)
    end)

    it("B10. a TANGENT counts as overlap on the path, as it does at the origin and the landing", function()
        -- Verifier M23 (S60): the capsule's `<=` had no cover. The south
        -- block's bottom edge is z = -3; a 0.75 base along z = -3.75 touches
        -- it exactly (0.5625 = 0.5625 in binary, no rounding). The landing
        -- read agrees about the same tangent.
        corridor()
        assert.is_true(Terrain.band_blocked_by_region({ 0, 1, -3.75 }, { 10, 1, -3.75 }, 0.75, KINDS))
        assert.is_false(Terrain.band_blocked_by_region({ 0, 1, -3.76 }, { 10, 1, -3.76 }, 0.75, KINDS), "0.01 clear")
        local landing = Terrain.circle_overlaps_region({ 5, 1, -3.75 }, 0.75, KINDS)
        assert.is_true(landing, "circle_overlaps_region counts the same tangent")
    end)

    it("B9. a shift keeps the centre line: 6.5 lets a shift squeeze", function()
        corridor()
        unit("A", "player1", { 0, 1, 0 }, { stats = FAST })
        stub_bridge_radius(1.1)
        local res = Movement.validate_shift("A", { 10, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)
end)

-- =========================================================================
-- D. Fences
-- =========================================================================

describe("S60 D: the two old shapes cannot grow back", function()
    local function must_read(path)
        local fh = io.open(path, "r")
        assert.is_not_nil(fh, "could not read " .. path)
        local src = fh:read("*a")
        fh:close()
        return src
    end

    local function is_comment_line(line)
        return line:find("^%s*%-%-") ~= nil
    end

    ---The lines of one top-level `function Movement.<name>` body.
    local function function_lines(src, name)
        local lines = {}
        local inside = false
        for line in (src .. "\n"):gmatch("(.-)\n") do
            if line:find("^function Movement%." .. name .. "%(") then
                inside = true
            elseif inside and line:find("^end") then
                break
            elseif inside then
                table.insert(lines, line)
            end
        end
        assert.is_true(#lines > 5, "could not find Movement." .. name)
        return lines
    end

    it("D1. has_clear_charge_path tests regions as a BAND: no centre-line region call is left in it", function()
        local hits = {}
        local band = 0
        for _, line in ipairs(function_lines(must_read("lua/movement.lua"), "has_clear_charge_path")) do
            if not is_comment_line(line) and line:find("segment_blocked_by_region", 1, true) then
                table.insert(hits, line)
            end
            if not is_comment_line(line) and line:find("band_blocked_by_region", 1, true) then
                band = band + 1
            end
        end
        assert.are.same({}, hits, table.concat(hits, "\n"))
        assert.is_true(band >= 1, "the region arm must call Terrain.band_blocked_by_region")
    end)

    it(
        "D2. validate_move's destination-overlap check sits at the function's top level, outside any Flying guard",
        function()
            local found = nil
            for _, line in ipairs(function_lines(must_read("lua/movement.lua"), "validate_move")) do
                if not is_comment_line(line) and line:find("circle_overlaps_region(destination", 1, true) then
                    found = line
                end
            end
            assert.is_not_nil(found, "validate_move must check the destination against regions")
            -- The `if Terrain and ...` guard sits at the function's top level (4
            -- spaces) and the call under it at 8. Inside `if not is_flying then`
            -- the call would be at 12.
            local indent = #(found:match("^(%s*)") or "")
            assert.are.equal(8, indent, "the destination check is nested under a branch:\n" .. found)
        end
    )
end)
