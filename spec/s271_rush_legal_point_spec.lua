-- S271: Rush of Salvation's slot 1 lists only an ally with at least one legal
-- landing point -- the SAME test slot 2 applies (Spells._rush_point_ok) -- and
-- the card is not offered when no ally has one.
--
-- Card text: "As an opponent declares an attack against an ally, another ally
-- may perform a move with twice its SPD as long as it finishes that action
-- nearby the defender. If it does, it absorbs the damage..."
--
-- Seen in two real games: an ally whose path was blocked by its own side's
-- units was listed, the cast started, and the point slot offered only Cancel.
-- Also Answer the Call's slot 2 (an engaged ally with no room for the new unit
-- beside it), the same "choose a unit, then a point for it" gap.
-- Every unit is its REAL CARD_DB row.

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
require("flow")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr"
local RUSH = "Rush of Salvation"

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    for _, m in ipairs({ Templates, Terrain, Spells, SpellsSwift, APSkills, Legacies, ResolutionStack }) do
        if m and m.reset then
            m.reset()
        end
    end
    Phases._action_mode = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _G.printToAll = function() end
end)

after_each(function()
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Eight units of `owner` round `uid`, base to base: no gap a base can pass.
local function box_in(uid, owner, prefix)
    local x, _, z = Movement.xyz(State.units[uid].position)
    local d = Movement.to_tts(2 * Movement.base_radius_of(State.units[uid]) + 0.02)
    for k = 0, 7 do
        local a = k * math.pi / 4
        card_unit(prefix .. k, owner, { x + d * math.cos(a), 1, z + d * math.sin(a) }, MASHR)
    end
end

local function ctx()
    return { attacker_id = "att", target_id = "def", attack_type = "melee" }
end

local function slot(n)
    return Spells.DEFINITIONS[RUSH].target_slots[n]
end

---Red's Mashr "att" attacks Blue's Mashr "def"; Blue's `x` stands 4" away.
local function board()
    card_unit("att", "player1", { -1.6, 1, 0 }, MASHR)
    card_unit("def", "player2", { 0, 1, 0 }, MASHR)
    card_unit("x", "player2", { 0, 1, 4 }, MASHR)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local r = Actions.begin_activation("att")
    assert(r and r.valid, "fixture: Red's activation")
end

---Every point `_rush_point_ok` (slot 2's full test) accepts for `uid` on a
---dense ring round the defender: rim gaps 0.05..1.0 by 0.05, every 5 degrees.
local function dense_points(uid, tc)
    local d = State.units[tc.target_id]
    local dx, _, dz = Movement.xyz(d.position)
    local r = Movement.base_radius_of(d, 0) + Movement.base_radius_of(State.units[uid])
    local n = 0
    for deg = 0, 355, 5 do
        local a = math.rad(deg)
        for gap = 0.05, 1.0001, 0.05 do
            local p = { dx + (r + gap) * math.cos(a), 1, dz + (r + gap) * math.sin(a) }
            if Spells._rush_point_ok(uid, p, tc) == true then
                n = n + 1
            end
        end
    end
    return n
end

describe("S271 -- Rush of Salvation: slot 1 refuses an ally only when no landing point can exist", function()
    it("R1. an ally boxed in by its own side's units is refused (proof); one context across both calls", function()
        board()
        local tc = ctx()
        assert.is_true(slot(1).candidate_filter("x", {}, {}, "player2", tc), "fixture: x is listed while open")
        box_in("x", "player2", "own")
        Engagement.update()
        assert.is_true(Spells._rush_enclosed("x", "def"), "the proof holds")
        assert.is_false(slot(1).candidate_filter("x", {}, {}, "player2", tc), "no legal point: not listed")
        assert.are.equal(0, dense_points("x", tc), "and truly none (dense scan of slot 2's full test)")
    end)

    it(
        "R0. review item 0: an ally whose legal points lie off the sample is still listed and the card offered",
        function()
            card_unit("att", "player1", { -1.6, 1, 0 }, MASHR)
            card_unit("def", "player2", { 0, 1, 0 }, MASHR)
            card_unit("b", "player1", { 0, 1, 1.6 }, MASHR)
            card_unit("x", "player2", { 0, 1, 12.5 }, MASHR)
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            assert(Actions.begin_activation("att").valid, "fixture")
            Engagement.update()
            local tc = ctx()
            assert.is_true(dense_points("x", tc) > 0, "fixture: legal points exist")
            assert.is_true(slot(1).candidate_filter("x", {}, {}, "player2", tc), "listed")
            State.players.player2.hand = { RUSH }
            State.players.player2.echo = 10
            assert.is_true(SpellsSwift.is_reaction_live(RUSH, "attack_declared", tc, "player2"), "offered")
        end
    )

    it("R2. a ring with one gap a base can pass is no proof: listed", function()
        board()
        box_in("x", "player2", "own")
        -- the north side opens: own0 (east) and own4 (west) are 3.04" apart,
        -- rims 1.54" -- more than x's base (1.5") needs
        State.units.own1, State.units.own2, State.units.own3 = nil, nil, nil
        Engagement.update()
        assert.is_false(Spells._rush_enclosed("x", "def"))
        assert.is_true(slot(1).candidate_filter("x", {}, {}, "player2", ctx()))
    end)

    ---Six of `owner`'s units at `rad`" round `uid`, at `deg0` + 60k degrees.
    local function ring6(uid, owner, rad, deg0, skip)
        local x, _, z = Movement.xyz(State.units[uid].position)
        for k = 0, 5 do
            if k ~= skip then
                local a = math.rad(deg0 + 60 * k)
                card_unit("r" .. k, owner, { x + rad * math.cos(a), 1, z + rad * math.sin(a) }, MASHR)
            end
        end
    end

    it("R2b. a ring with every step under 180 deg but one gap a base can pass: no proof", function()
        board()
        ring6("x", "player1", 2.0, 0, nil)
        Engagement.update()
        assert.is_true(Spells._rush_enclosed("x", "def"), "fixture: the full ring is a proof")
        State.units.r1 = nil -- r0 to r2: 120 deg, 3.46" apart, rims 1.96" > the base's 1.5"
        assert.is_false(Spells._rush_enclosed("x", "def"))
    end)

    it("R2c. close neighbours on one side only (a wrap-around step over 180 deg): no proof", function()
        board()
        local x, _, z = Movement.xyz(State.units.x.position)
        for k, deg in ipairs({ 60, 90, 120 }) do
            local a = math.rad(deg)
            card_unit("c" .. k, "player1", { x + 1.52 * math.cos(a), 1, z + 1.52 * math.sin(a) }, MASHR)
        end
        Engagement.update()
        assert.is_false(Spells._rush_enclosed("x", "def"))
    end)

    it("R2d. a closed ring whose inside reaches nearby the defender: no proof (and a point exists)", function()
        board()
        State.units.x.position = { 0, 1, 3.0 }
        ring6("x", "player1", 2.0, 30, nil)
        Engagement.update()
        assert.is_false(Spells._rush_enclosed("x", "def"))
        assert.is_true(dense_points("x", ctx()) > 0, "the inside point is a legal landing")
    end)

    it("F1. fix round 2: an ally that STARTS overlapping a base gets no proof (it may move away from it)", function()
        board()
        box_in("x", "player2", "own")
        Engagement.update()
        assert.is_true(Spells._rush_enclosed("x", "def"), "fixture: boxed, no overlap: a proof")
        -- own2 pushed into x's base (the illegal state a real game reached)
        local x, _, z = Movement.xyz(State.units.x.position)
        State.units.own2.position = { x, 1, z + 1.2 }
        assert.is_false(Spells._rush_enclosed("x", "def"), "overlap: no proof")
        assert.is_true(slot(1).candidate_filter("x", {}, {}, "player2", ctx()), "listed")
    end)

    it("F2. the interior margin: a ring whose free inside comes just within nearby is no proof", function()
        -- review B0h: loosening the free test the wrong way (+h) turns this into a
        -- (wrong) proof; at a coarse pitch the shift is large enough to show.
        board()
        ring6("x", "player1", 2.0, 30, nil)
        local function at(z0)
            State.units.x.position = { 0, 1, z0 }
            for k = 0, 5 do
                local a = math.rad(30 + 60 * k)
                State.units["r" .. k].position = { 2.0 * math.cos(a), 1, z0 + 2.0 * math.sin(a) }
            end
            Engagement.update()
        end
        at(3.0)
        assert.is_true(dense_points("x", ctx()) > 0, "fixture: a legal point exists")
        local pitch = Spells.RUSH_PROOF_PITCH
        for _, p in ipairs({ 0.1, 0.3, 0.5 }) do
            Spells.RUSH_PROOF_PITCH = p
            local ok, v = pcall(Spells._rush_enclosed, "x", "def")
            Spells.RUSH_PROOF_PITCH = pitch
            assert.is_true(ok)
            assert.is_false(v, "pitch " .. p .. ": no proof")
        end
        at(3.3)
        assert.is_true(Spells._rush_enclosed("x", "def"), "0.3 inch farther: a proof")
    end)

    it("F3. the gap margin: neighbours just closer than the base's width close the ring; just wider do not", function()
        -- five of Red's units round x: neighbours 2 R sin 36 apart; the base is 1.5"
        board()
        State.units.x.position = { 0, 1, 9 }
        local function ring5(R)
            for k = 0, 4 do
                local a = math.rad(72 * k)
                State.units["f" .. k] = nil
                card_unit("f" .. k, "player1", { R * math.cos(a), 1, 9 + R * math.sin(a) }, MASHR)
            end
            Engagement.update()
        end
        ring5(2.52) -- neighbours 2.96" apart: rims 1.46" < 1.5"
        assert.is_true(Spells._rush_enclosed("x", "def"), "closed")
        ring5(2.56) -- 3.01" apart: rims 1.51" > 1.5"
        assert.is_false(Spells._rush_enclosed("x", "def"), "a base passes: no proof")
    end)

    it("F5. the work bound: a wide closed ring costs at most (CELLS + 3)^2 = 1849 grid samples", function()
        board()
        State.units.x.position = { 0, 1, 9 }
        State.units.x.base_radius = 1.31 -- the live big-base radius
        for k = 0, 7 do
            local a = math.rad(45 * k)
            card_unit("g" .. k, "player1", { 4.5 * math.cos(a), 1, 9 + 4.5 * math.sin(a) }, MASHR)
        end
        Engagement.update()
        assert.is_true(Spells._rush_enclosed("x", "def"), "fixture: a wide ring, proved")
        assert.is_true(Spells._proof_samples > 0 and Spells._proof_samples <= 1849, tostring(Spells._proof_samples))
        card_unit("al", "player1", { 20, 1, 20 }, MASHR)
        State.units.al.base_radius = 1.31
        box_in("al", "player2", "abox")
        assert.is_true(Spells._atc_no_room("al"), "fixture: boxed, no room (the whole grid is walked)")
        assert.is_true(Spells._proof_samples > 0 and Spells._proof_samples <= 1849, tostring(Spells._proof_samples))
    end)

    it("F4. one slot build pays the probe once per ally (scan_cache)", function()
        board()
        State.players.player2.hand = { RUSH }
        local def = Spells.DEFINITIONS[RUSH]
        local synth = Phases._unit_slot_synth(RUSH, def, def.target_slots[1], 1, {}, {}, ctx(), "player2")
        local calls = 0
        local real = Spells._rush_landing_point
        Spells._rush_landing_point = function(...)
            calls = calls + 1
            return real(...)
        end
        local a = Phases._get_valid_spell_targets("player2", synth)
        local b = Phases._get_valid_spell_targets("player2", synth)
        Spells._rush_landing_point = real
        assert.are.equal(#a, #b)
        assert.are.equal(1, calls, "x probed once across both scans")
    end)

    it("R3. no ally with a point: the card is not offered in the attack_declared window", function()
        board()
        -- boxed by the ENEMY's units, which slot 1 never lists
        box_in("x", "player1", "foe")
        Engagement.update()
        State.players.player2.hand = { RUSH }
        State.players.player2.echo = 10
        assert.is_false(SpellsSwift.is_reaction_live(RUSH, "attack_declared", ctx(), "player2"), "not live")
        SpellsSwift.check_timing_window("attack_declared", ctx(), function() end)
        local pd = State.pending_decision
        local offered = false
        for _, nm in ipairs(pd and pd.context and pd.context.available_swifts or {}) do
            offered = offered or nm == RUSH
        end
        assert.is_false(offered, "Rush of Salvation is not offered")
    end)

    it("R4. control: unboxed, the card is offered", function()
        board()
        State.players.player2.hand = { RUSH }
        State.players.player2.echo = 10
        assert.is_true(SpellsSwift.is_reaction_live(RUSH, "attack_declared", ctx(), "player2"))
    end)

    it("R5. a FLYING ally boxed in is listed (it passes over models: no proof)", function()
        board()
        assert.is_true(EffectRegistry.equip_attachment("x", "Umberland Lantern") ~= false, "fixture: the Lantern")
        assert.is_true(Movement.is_flying("x"), "fixture: Flying")
        box_in("x", "player2", "own")
        Engagement.update()
        assert.is_false(Spells._rush_enclosed("x", "def"))
        assert.is_true(slot(1).candidate_filter("x", {}, {}, "player2", ctx()))
    end)

    it("R6. review item 6: behind a wall (no proof) the probe is bounded -- no curve search, few move tests", function()
        board()
        for i = -8, 8 do
            card_unit("w" .. (i + 9), "player1", { i * 1.5, 1, 2.6 }, MASHR)
        end
        Engagement.update()
        local vm, fp = 0, 0
        local real_vm, real_fp = Movement.validate_move, Movement.find_move_path
        Movement.validate_move = function(...)
            vm = vm + 1
            return real_vm(...)
        end
        Movement.find_move_path = function(...)
            fp = fp + 1
            return real_fp(...)
        end
        local ok, listed = pcall(slot(1).candidate_filter, "x", {}, {}, "player2", ctx())
        Movement.validate_move, Movement.find_move_path = real_vm, real_fp
        assert.is_true(ok)
        assert.is_true(listed, "no proof: listed (the drop's full search decides)")
        assert.is_true(vm >= 1 and vm <= 10, "at most 10 move tests (the sample): " .. vm)
        assert.are.equal(0, fp, "no curve search in the probe")
    end)

    it("A1. Answer the Call: an engaged ally with no room beside it is refused (proof)", function()
        card_unit("al", "player1", { 0, 1, 0 }, MASHR)
        card_unit("en", "player2", { 1.6, 1, 0 }, MASHR)
        Engagement.update()
        local s2 = Spells.DEFINITIONS["Answer the Call"].target_slots[2]
        assert.is_true(s2.candidate_filter("al"), "fixture: engaged, with room")
        box_in("al", "player2", "foe")
        Engagement.update()
        assert.is_nil(Spells._nearby_deploy_point("al"), "fixture: no room on the grid")
        assert.is_true(Spells._atc_no_room("al"), "the proof holds")
        assert.is_false(s2.candidate_filter("al"), "no room: not listed")
    end)

    it("A3. the free-room margin: a sliver of room between the bases is no proof", function()
        -- review M7d: loosening the free test by +h turns this into a (wrong) proof
        card_unit("al", "player1", { 0, 1, 0 }, MASHR)
        for k = 0, 7 do
            local a = k * math.pi / 4
            card_unit("b" .. k, "player2", { 2.85 * math.cos(a), 1, 2.85 * math.sin(a) }, MASHR)
        end
        local dense = 0
        for deg = 0, 359, 2 do
            for g = 1.5, 2.55, 0.02 do
                local a = math.rad(deg)
                if Spells._answer_the_call_point_ok("al", { g * math.cos(a), 1, g * math.sin(a) }) then
                    dense = dense + 1
                end
            end
        end
        assert.is_true(dense > 0, "fixture: room exists")
        assert.is_false(Spells._atc_no_room("al"))
    end)

    it("A4. the reach: room only at the OUTER edge of reinforcement range is no proof", function()
        -- review M7c: a reach of one radius (not two) misses this room
        card_unit("al", "player1", { 0, 1, 0 }, MASHR)
        card_unit("p1", "player2", { 1.3, 1, 1.3 }, MASHR)
        card_unit("p2", "player2", { 1.3, 1, -1.3 }, MASHR)
        for k = 1, 7 do
            local a = math.rad(45 * k)
            card_unit("q" .. k, "player2", { 2.4 * math.cos(a), 1, 2.4 * math.sin(a) }, MASHR)
        end
        local inner, outer = 0, 0
        for deg = 0, 359, 2 do
            for g = 1.5, 2.55, 0.02 do
                local a = math.rad(deg)
                if Spells._answer_the_call_point_ok("al", { g * math.cos(a), 1, g * math.sin(a) }) then
                    if g < 2.0 then
                        inner = inner + 1
                    else
                        outer = outer + 1
                    end
                end
            end
        end
        assert.are.equal(0, inner, "fixture: no room near the ally")
        assert.is_true(outer > 0, "fixture: room at the outer edge")
        assert.is_false(Spells._atc_no_room("al"))
    end)

    it("A2. review item 7: room that lies off the 32-point grid still lists the ally", function()
        card_unit("al", "player1", { 0, 1, 0 }, MASHR)
        card_unit("en", "player2", { 2.4, 1, 0 }, MASHR)
        for k = 1, 7 do
            local a = k * math.pi / 4
            card_unit("b" .. k, "player2", { 3 * math.cos(a), 1, 3 * math.sin(a) }, MASHR)
        end
        Engagement.update()
        assert.is_true(Engagement.is_engaged("al"), "fixture: engaged")
        assert.is_nil(Spells._nearby_deploy_point("al"), "fixture: the grid finds nothing")
        local dense = 0
        for deg = 0, 359, 3 do
            for g = 1.5, 2.5, 0.05 do
                local a = math.rad(deg)
                if Spells._answer_the_call_point_ok("al", { g * math.cos(a), 1, g * math.sin(a) }) then
                    dense = dense + 1
                end
            end
        end
        assert.is_true(dense > 0, "fixture: room exists")
        assert.is_true(Spells.DEFINITIONS["Answer the Call"].target_slots[2].candidate_filter("al"), "listed")
    end)
end)
