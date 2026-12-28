-- S331: step 11 agent-view faults, stage A2 (movement, husks, rows, labels): the items whose fix is in
-- lua/agent_view.lua. Every fixture unit is a REAL CARD_DB row. Card text relied on:
--   * Single Minded (Liastrum Mindcage): "During this unit's activation, it can only perform either move or attack
--     actions. It may perform a free action of that kind."
--   * Disruptor: "During this unit's activation and the activation of enemies within 3 inches, spells your opponents
--     play cost N extra echo."
--   * Everlasting Heart (relic): Max Health 5; losing +HP lowers health by the same (game_rules.md: RB p27).
--   * Tremor (Anga Pummeler): "each other unit nearby" takes the damage.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- (S331_VIEW: a mutated copy of the view, for the regression-cover check)
local VIEW_FILE = os.getenv("S331_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic, SPD 6, hp 6
local NARTAK = "Nar'Tak Bluebane"
local MAULER = "Cabra Mauler"
local CROSSBOW = "Citadel Crossbowman" -- RNG 8, melee too
local PUMMELER = "Anga Pummeler"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    APSkills.reset()
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.deploy_state = nil
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    Engagement.update()
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV._exp_cache = nil
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function opts_of(AV, d, pk)
    return AV.options({ pk = pk or d.player_key or "player1", kind = "decision", decision = d }) or {}
end

-- =========================================================================
describe("S331 F29: 'move toward ... all' never walks out and back", function()
    before_each(fresh)
    after_each(teardown)

    -- leg 1 goes out to (4,-3) along the route searched from the start; a search laid again from there runs back
    -- past the start. AV.route_legs is handed the route the later moves follow and ends at its next corner.
    local START_ROUTE = { len = 23.5, pts = { { 0, 0 }, { 4, -3 }, { 8, -2 }, { 0, 10 } } }
    local BACK_ROUTE = { len = 12, pts = { { 4, -3 }, { 0.3, 0.2 }, { 0, 10 } } }
    local function board(first, route_from_landing)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        local handed = {}
        AV.toward = function()
            return first
        end
        AV.route = function(uid)
            local p = State.units[uid].position
            if math.abs(p[1]) < 0.01 and math.abs(p[3]) < 0.01 then
                return START_ROUTE
            end
            return route_from_landing
        end
        AV.route_legs = function(_, route, moves)
            handed[#handed + 1] = route
            local nx = route.pts[2]
            return { { x = nx[1], z = nx[2], moved = 4, left = route.len - 4, moves_asked = moves } }
        end
        return AV, handed
    end

    it("F29. the later moves follow the route from the start, not a search from the first landing", function()
        local AV, handed = board({ x = 4, z = -3, moved = 5, left = 12, path_left = 23.5, straight = 10 }, BACK_ROUTE)
        local res = AV.toward_all("m", 0, 10, 0)
        assert.is_table(res.legs, AV.json(res))
        assert.are.equal(2, #res.legs, AV.json(res))
        -- the start's route from (4,-3) on: its next corner is (8,-2), never the back route's (0.3,0.2)
        assert.are.equal(8, res.legs[2].x, AV.json(res))
        assert.are.equal(-2, res.legs[2].z, AV.json(res))
        assert.are.equal(1, #handed)
        assert.are.equal(4, handed[1].pts[1][1])
        assert.are.equal(-3, handed[1].pts[1][2])
        -- the route still to go from the first landing: 23.5 less the 5 inches to (4,-3)
        assert.is_true(math.abs(handed[1].len - 18.5) < 1e-6, tostring(handed[1].len))
        assert.is_nil(res.error)
        assert.is_nil(res.no_closer)
    end)

    it("F29. a first move off the start's route (a dry way round, a chord) goes on by the search from there", function()
        local AV, handed = board({ x = 5, z = 1, moved = 5, left = 9, path_left = 23.5, straight = 10 }, {
            len = 9,
            pts = { { 5, 1 }, { 2, 6 }, { 0, 10 } },
        })
        local res = AV.toward_all("m", 0, 10, 0)
        assert.are.equal(2, #res.legs, AV.json(res))
        assert.are.equal(2, res.legs[2].x, AV.json(res))
        assert.are.equal(6, res.legs[2].z, AV.json(res))
        assert.are.equal(5, handed[1].pts[1][1])
    end)

    -- (review 2, A2-F29-REFUSES-LEGAL-WALKS) the fix round's straight-line check refused these legal walks
    it("F29. a walk out of a pocket that bends back round its wall is offered, both moves", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        -- pocket open to the south: out 3.5 south, 2.5 west, then north round the wall to the goal (0,10)
        AV.toward = function()
            return { x = -0.5, z = -3.5, moved = 4, left = 15.5, path_left = 19.5, straight = 10 }
        end
        AV.route = function(uid)
            local p = State.units[uid].position
            if math.abs(p[1] + 0.5) < 0.01 then
                return { len = 15.5, pts = { { -0.5, -3.5 }, { -2.5, -3.5 }, { -2.5, 3 }, { 0, 10 } } }
            end
            return { len = 19.5, pts = { { 0, 0 }, { 0, -3.5 }, { -2.5, -3.5 }, { -2.5, 3 }, { 0, 10 } } }
        end
        AV.route_legs = function(uid)
            local p = State.units[uid].position
            assert(math.abs(p[1] + 0.5) < 0.01, "the later move is walked from the first landing")
            return { { x = -2.5, z = -1.5, moved = 4, left = 11.5 } }
        end
        local res = AV.toward_all("m", 0, 10, 0)
        assert.is_table(res.legs, AV.json(res))
        assert.are.equal(2, #res.legs, AV.json(res))
        assert.are.equal(-1.5, res.z, AV.json(res))
        assert.is_nil(res.error, AV.json(res))
    end)

    it("F29. a walk round a wall that arrives at a goal 0.8 inch behind it is offered", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.toward = function()
            return { x = -5, z = -1, moved = 6, left = 6, path_left = 12, straight = 0.8 }
        end
        AV.route = function()
            return { len = 12, pts = { { 0, 0 }, { -5, -1 }, { -5, 2 }, { 0, 0.8 } } }
        end
        AV.route_legs = function()
            return { { x = 0, z = 0.8, moved = 6, left = 0 } }
        end
        local res = AV.toward_all("m", 0, 0.8, 0)
        assert.is_table(res.legs, AV.json(res))
        assert.are.equal(2, #res.legs, AV.json(res))
        assert.are.equal(0, res.left, AV.json(res))
        assert.is_nil(res.stopped, AV.json(res))
        assert.is_nil(res.error, AV.json(res))
    end)

    it("F29. AB.route_at: inches along a bent route and inches off it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local s, off = AV.route_at(START_ROUTE, 4, -3)
        assert.is_true(math.abs(s - 5) < 1e-9 and off < 1e-9, tostring(s) .. " " .. tostring(off))
        s, off = AV.route_at(START_ROUTE, 6, -1.5) -- 1 inch off the middle of the second side
        assert.is_true(math.abs(s - (5 + math.sqrt(17) / 2)) < 0.3, tostring(s))
        assert.is_true(off > 0.5 and off < 1.1, tostring(off))
    end)

    it("F29 control. a walk that goes on from the first landing is kept as it was", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.toward = function()
            return { x = 0, z = 5, moved = 5, left = 5, path_left = 10, straight = 10 }
        end
        AV.route = function()
            return { len = 5, pts = { { 0, 5 }, { 0, 10 } } }
        end
        AV.route_legs = function()
            return { { x = 0, z = 9.5, moved = 4.5, left = 0.5 } }
        end
        local res = AV.toward_all("m", 0, 10, 0)
        assert.are.equal(2, #res.legs)
        assert.are.equal(9.5, res.legs[2].z)
        assert.is_nil(tostring(res.stopped or ""):find("turned back", 1, true))
    end)
end)

-- =========================================================================
describe("S331 F30: a multi-leg walk's first landing carries no EXPOSURE stop", function()
    before_each(fresh)
    after_each(teardown)

    local function board(legs)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.toward_all = function()
            local fin = legs[#legs]
            return { legs = legs, x = fin.x, z = fin.z, left = fin.left, moves = #legs, moves_left = 0 }
        end
        AV.move_stops = function()
            return { { kind = "exposure", text = "E1 melee x2: summed mean 9 reaches hp 6" } }, {}
        end
        AV.exposure = function()
            return { text = "EXPOSURE HERE", now = { pkill = 0.6 } }
        end
        AV.exposed_at = function()
            return { "E1" }
        end
        return AV
    end

    local function has_exposure(stops)
        for _, s in ipairs(stops or {}) do
            if type(s) == "table" and s.kind == "exposure" then
                return true
            end
        end
        return false
    end

    it("F30. two legs: the first landing's exposure is not on the reply; the last leg's check carries it", function()
        local AV = board({ { x = 0, z = 4, moved = 4, left = 6 }, { x = 0, z = 8, moved = 4, left = 2 } })
        local res = AV.query({ op = "toward", unit = "m", target = { 0, 10 }, all = true })
        assert.is_table(res.legs, AV.json(res))
        assert.are.equal(2, #res.legs, AV.json(res))
        assert.is_false(has_exposure(res.stops), AV.json(res))
        assert.is_nil(res.exposure, AV.json(res))
        assert.is_nil(res.exposed, AV.json(res))
        assert.is_table(res.legs[2].check, AV.json(res))
        assert.is_true(has_exposure(res.legs[2].check.stops), AV.json(res.legs[2].check))
    end)

    it("F30 control. one leg: its exposure stays on the reply", function()
        local AV = board({ { x = 0, z = 4, moved = 4, left = 6 } })
        local res = AV.query({ op = "toward", unit = "m", target = { 0, 10 }, all = true })
        assert.is_true(has_exposure(res.stops), AV.json(res))
        assert.is_table(res.exposure, AV.json(res))
    end)
end)

-- =========================================================================
describe("S331 F34: the husk deny check tries a charge on the claimer when the best attack is a shot", function()
    before_each(fresh)
    after_each(teardown)

    it("F34. a shooter whose best plan is ranged denies by charging the claimer", function()
        State.husks = { husk_1 = { position = { 0, 1, 1.6 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, -6 }, CROSSBOW)
        local AV = view("player1")
        AV.reach_spot = function()
            return nil
        end
        AV.shift_into_claim = function()
            return nil
        end
        local plan = AV.attack_plan("e", "m")
        assert.truthy(plan and plan.kind == "ranged", "PRECONDITION: the best plan is a shot: " .. AV.json(plan))
        local out = AV.husk_deny("husk_1", { "m" })
        local s = table.concat(out, " | ")
        assert.truthy(s:find(AV.code("e") .. " (charge on " .. AV.code("m"), 1, true), s)
    end)

    it("F34 control. an exhausted shooter makes no charge", function()
        State.husks = { husk_1 = { position = { 0, 1, 1.6 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, -6 }, CROSSBOW)
        State.units.e.exhausted = true
        local AV = view("player1")
        AV.reach_spot = function()
            return nil
        end
        AV.shift_into_claim = function()
            return nil
        end
        local s = table.concat(AV.husk_deny("husk_1", { "m" }), " | ")
        assert.is_nil(s:find("charge on", 1, true), s)
    end)

    -- (review 2, TC4) AB.engage_plan's limits, each decided alone: the reach context, the charge door and the move
    -- point stubbed, the unit's own skills real
    local function engage_board(ctx, charge, point, grant)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, -4 }, MAULER)
        local AV = view("player1")
        AV.reach_ctx = function()
            return ctx
        end
        AV.reach_one = function()
            return charge and { charge = true } or nil
        end
        AV.reach_point = function()
            return point
        end
        AV.one_action_now = function()
            return grant ~= nil
        end
        AV.one_action_grant = function()
            return grant
        end
        return AV
    end
    local function ctx_of(ap, free)
        return {
            active = true,
            ap = ap,
            free = free,
            r = { can_melee = true, melee = 6, melee_walk = 6, melee_charge = 6 },
            chg = { m = { 0, 1, -1.6 } },
        }
    end
    local function yes()
        return true
    end

    it("F34. engage_plan: Single Minded (Liastrum Mindcage) makes no charge", function()
        local AV = engage_board(ctx_of(2), true, nil, nil)
        local p = AV.engage_plan("e", "m", yes)
        assert.are.equal("charge", p and p.via, AV.json(p))
        assert.is_true(EffectRegistry.equip_attachment("e", "Liastrum Mindcage") ~= false, "PRECONDITION: equipped")
        assert.truthy(EffectRegistry.has_skill("e", "Single Minded"), "PRECONDITION: Single Minded")
        assert.is_nil(AV.engage_plan("e", "m", yes))
    end)

    it("F34. engage_plan: a one-action grant charges only a target its offer lists", function()
        local AV = engage_board(ctx_of(2), true, nil, { charge = { other = true } })
        assert.is_nil(AV.engage_plan("e", "m", yes))
        AV = engage_board(ctx_of(2), true, nil, { charge = { m = true } })
        local p = AV.engage_plan("e", "m", yes)
        assert.are.equal("charge", p and p.via, AV.json(p))
    end)

    it("F34. engage_plan: a move then an attack needs 2 AP, or 1 with a free move", function()
        local pt = { x = 0, z = -1.6, attack_type = "melee" }
        local AV = engage_board(ctx_of(1, false), false, pt, nil)
        assert.is_nil(AV.engage_plan("e", "m", yes))
        AV = engage_board(ctx_of(1, true), false, pt, nil)
        local p = AV.engage_plan("e", "m", yes)
        assert.are.equal("move", p and p.via, AV.json(p))
        AV = engage_board(ctx_of(2, false), false, pt, nil)
        p = AV.engage_plan("e", "m", yes)
        assert.are.equal("move", p and p.via, AV.json(p))
    end)
end)

-- =========================================================================
describe("S331 F35: husk reach points never lead away", function()
    before_each(fresh)
    after_each(teardown)

    local function board(near_ok)
        State.husks = { husk_1 = { position = { 0, 1, 3 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        local AV = view("player1")
        AV.husk_reach = function()
            return { rim = 1.1, moves = 1, why = "1.1 short" }
        end
        local ring06 = nil
        AV.toward = function(_, _, _, _, stop)
            ring06 = ring06 or stop -- the first call: the 0.6" ring
            if stop <= ring06 + 1e-9 or not near_ok then
                return { x = 0, z = -6, moved = 6, left = 4 } -- round the far side: farther than now
            end
            return { x = 0, z = 1.6, moved = 1.6, left = 0 }
        end
        return AV
    end

    it("F35. the 0.6 inch ring's point leaves the husk farther: the claim band's point is offered", function()
        local AV = board(true)
        local x = AV.reach_husks("m")[1]
        assert.is_table(x.after_move, AV.json(x))
        assert.is_true(x.after_move.rim < 1.1, AV.json(x))
        assert.is_true(x.after_move.in_range, AV.json(x))
    end)

    it("F35. no point nearer than now: no after-move point", function()
        local AV = board(false)
        local x = AV.reach_husks("m")[1]
        assert.is_nil(x.after_move, AV.json(x))
    end)

    -- (review 2, TC20) a landing that leaves the husk as far as now is no move toward it; one 0.2" nearer is
    it("F35. a landing exactly as far from the husk as now: no after-move point; 0.2 inch nearer: offered", function()
        local AV = board(false)
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local rm = Movement.base_radius_of(State.units.m)
        local left = 1.1
        AV.toward = function()
            return { x = -(left + rm + hr), z = 3, moved = 3, left = 0 }
        end
        assert.is_nil(AV.reach_husks("m")[1].after_move)
        left = 0.9
        local x = AV.reach_husks("m")[1]
        assert.is_table(x.after_move, AV.json(x))
        assert.are.equal(0.9, x.after_move.rim)
    end)
end)

-- =========================================================================
describe("S331 F35 / F36: 'move to reach' through an obstacle names only a nearer point, attack checked", function()
    before_each(fresh)
    after_each(teardown)

    local function board(px, ok_melee)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 5, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.attack_spot = function()
            return nil, "destination overlaps obstacle Starcast Halls"
        end
        AV.toward = function()
            return { x = px, z = 0, moved = math.abs(px), left = 0.2 }
        end
        local asked = {}
        AV.attack_ok_from = function(_, _, dest, kind)
            if dest then
                asked[#asked + 1] = { x = dest[1], kind = kind }
            end
            return ok_melee and kind == "melee", "out of range"
        end
        return AV, asked
    end

    -- S361 (step 13 M43, g014p1): the expectation changed. A toward point that the move check and the attack check
    -- both take is now the reach spot itself (returned as one), no longer only named inside a refusal.
    it("F36. the point's attack is checked: a legal melee attack there makes it the reach spot", function()
        local AV, asked = board(3.6, true)
        local res = AV.reach_point("m", "e")
        assert.is_nil(res.error, tostring(res.error))
        assert.are.equal("melee", res.attack_type)
        assert.is_true(math.abs((tonumber(res.x) or 0) - 3.6) < 0.25, AV.json(res))
        assert.is_true(#asked > 0)
    end)

    it("F36 control. the attack check refuses it there: said as checked", function()
        local AV = board(3.6, false)
        local t = tostring(AV.reach_point("m", "e").error)
        assert.truthy(t:find("no attack on it from there (the attack check refuses it)", 1, true), t)
    end)

    it("F35. a point farther from the enemy than now is not offered", function()
        local AV = board(-3, true)
        local t = tostring(AV.reach_point("m", "e").error)
        assert.is_nil(t:find("nearest legal point", 1, true), t)
    end)
end)

-- =========================================================================
describe("S331 F37: a deploy point whose only ways out cross Hazardous terrain says so", function()
    before_each(fresh)
    after_each(teardown)

    local HZ = "route out: only through Hazardous 3 (sampled)"

    local function deploy()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        return { type = "deploy_place", player_key = "player1", context = {} }
    end

    it("F37. the listed points carry the placed unit's hazard-only way out", function()
        local d = deploy()
        local AV = view("player1")
        AV.route_out = function(uid)
            return (uid == "__ab_deploy_probe") and HZ or nil
        end
        local n = 0
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" then
                n = n + 1
                assert.truthy(tostring(o.text):find("the placed unit's " .. HZ, 1, true), tostring(o.text))
            end
        end
        assert.is_true(n > 0, "PRECONDITION: place rows")
        assert.is_nil(State.units.__ab_deploy_probe)
    end)

    it("F37. a typed point says it in its facts", function()
        local d = deploy()
        local AV = view("player1")
        local pt = nil
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" and not pt then
                pt = { o.x, o.z }
            end
        end
        assert.is_table(pt, "PRECONDITION: a listed point")
        AV.route_out = function(uid)
            return (uid == "__ab_deploy_probe") and HZ or nil
        end
        AV._leave_cache = nil
        local res = AV.query({ op = "check_place", target = pt })
        assert.truthy(tostring(res.facts):find("the placed unit's " .. HZ, 1, true), AV.json(res))
    end)

    -- (review 2, TC17) route_out's other answer ("closed in: ...") is no hazard-only way out
    it("F37. a 'closed in' answer is not said as a hazard-only way out", function()
        local d = deploy()
        local AV = view("player1")
        AV.route_out = function(uid)
            return (uid == "__ab_deploy_probe") and "closed in: no legal move of its SPD (by terrain)" or nil
        end
        local n = 0
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" then
                n = n + 1
                assert.is_nil(tostring(o.text):find("closed in: no legal move", 1, true), tostring(o.text))
            end
        end
        assert.is_true(n > 0, "PRECONDITION: place rows")
    end)

    it("F37 control. a dry way out: nothing said", function()
        local d = deploy()
        local AV = view("player1")
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" then
                assert.is_nil(tostring(o.text):find("only through Hazardous", 1, true), tostring(o.text))
            end
        end
    end)
end)

-- =========================================================================
describe("S331 F39a: a listed deploy point names the enemies that can reach it", function()
    before_each(fresh)
    after_each(teardown)

    it("F39a. an enemy near the zone is named on the listed points it covers", function()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        card_unit("e", "player2", { 4, 1, 8 }, MASHR)
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local AV = view("player1")
        local named = 0
        local seen = {}
        for _, o in ipairs(opts_of(AV, d)) do
            seen[#seen + 1] = tostring(o.label)
                .. " @"
                .. tostring(o.x)
                .. ","
                .. tostring(o.z)
                .. ": "
                .. tostring(o.text)
            if o.kind == "place" and tostring(o.text):find("in straight-line reach", 1, true) then
                named = named + 1
                assert.truthy(tostring(o.text):find(AV.code("e"), 1, true), tostring(o.text))
            end
        end
        assert.is_true(named > 0, "no listed point names the enemy that can reach it: " .. table.concat(seen, " || "))
    end)

    -- (review 2, TC5) the bound: its moves left times its speed plus its range (at least 1), rim to rim
    it("F39a. a shooter is named just inside its moves plus range, not just outside", function()
        State.round = 1
        State.current_phase = "deploy"
        card_unit("e", "player2", { 0, 1, 0 }, CROSSBOW)
        local AV = view("player1")
        local n, spd = AV.moves_left("e")
        assert.truthy(n > 0 and spd > 0, "PRECONDITION: moves left")
        local rng = State.units.e.stats.rng
        assert.truthy(rng and rng > 1, "PRECONDITION: a range above 1: " .. tostring(rng))
        local bound = n * spd + rng
        local re = Movement.base_radius_of(State.units.e)
        local function facts_at(rim_d)
            local f = AV.deploy_point_facts("player1", MASHR, { rim_d + 0.75 + re, 1.1, 0 }, 0.75, true)
            return f and tostring(f.text) or ""
        end
        local inside, outside = facts_at(bound - 0.3), facts_at(bound + 0.3)
        assert.truthy(inside:find("in straight-line reach (moves left + range) of " .. AV.code("e"), 1, true), inside)
        assert.is_nil(outside:find("in straight-line reach", 1, true), outside)
    end)
end)

-- =========================================================================
describe("S331 F45 / F39b: swap rows say a lethal Max Health loss and the new carrier's exposure", function()
    before_each(fresh)
    after_each(teardown)

    local HEART = "Everlasting Heart" -- relic, Max Health 5

    local function board()
        State.current_phase = "deploy"
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("b", "player1", { 1.6, 1, 0 }, MASHR)
        card_unit("e", "player2", { 6, 1, 0 }, MAULER)
        assert.is_true(EffectRegistry.equip_attachment("a", HEART) ~= false, "PRECONDITION: equipped")
        State.units.a.health = 1
        local d = {
            type = "deploy_swap_target",
            player_key = "player1",
            context = {
                source_id = "a",
                attachment_index = 1,
                attachment_name = HEART,
                valid_targets = { { unit_id = "b" } },
            },
        }
        return d
    end

    it("F45. handing the Max Health relic over defeats the 1-hp source: the row says LETHAL", function()
        local d = board()
        local AV = view("player1")
        assert.is_true((Bot.hp_after_items("a", { HEART }) or 1) <= 0, "PRECONDITION: lethal without it")
        local row = nil
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "swap" then
                row = o
            end
        end
        assert.is_table(row)
        assert.truthy(row.label:find("LETHAL", 1, true), row.label)
        assert.truthy(row.label:find(AV.code("a"), 1, true), row.label)
    end)

    it("F45. the source pick names the attachment whose loss defeats the unit", function()
        board()
        local AV = view("player1")
        local d =
            { type = "deploy_swap_source", player_key = "player1", context = { valid_targets = { { unit_id = "a" } } } }
        local row = nil
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "swap" then
                row = o
            end
        end
        assert.is_table(row)
        assert.truthy(row.label:find("LETHAL: handing over " .. HEART, 1, true), row.label)
    end)

    it("F45 control. a healthy source: no LETHAL", function()
        local d = board()
        State.units.a.health = 11
        local AV = view("player1")
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "swap" then
                assert.is_nil(o.label:find("LETHAL", 1, true), o.label)
            end
        end
    end)

    it("F39b. a relic handed over: the taker's exposure as a carrier is said", function()
        local d = board()
        State.units.a.health = 11
        local AV = view("player1")
        local row = nil
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "swap" then
                row = o
            end
        end
        assert.truthy(row.label:find("becomes a relic carrier", 1, true), row.label)
        assert.truthy(row.label:find(AV.code("e"), 1, true), row.label)
    end)

    -- (review 2, TC6) each term of AB.swap_notes decided alone
    it("F45. an exchange that leaves the partner at exactly 0: LETHAL names the partner", function()
        board()
        State.units.a.health = 11
        local AV = view("player1")
        stub(Phases, "_get_swap_options", function()
            return { { give_name = HEART, take_name = "Scout's Boots" } }
        end)
        AV.hp_after_swap = function(uid)
            return (uid == "b") and 0 or 5
        end
        local notes = AV.swap_notes("player1", "a", 1, HEART, "b")
        local lethal = {}
        for _, n in ipairs(notes) do
            if n:find("^LETHAL") then
                lethal[#lethal + 1] = n
            end
        end
        assert.are.equal(1, #lethal, AV.json(notes))
        assert.truthy(lethal[1]:find("defeats " .. AV.code("b") .. " (hp ", 1, true), lethal[1])
        assert.truthy(lethal[1]:find("the Max Health of Scout's Boots goes with it", 1, true), lethal[1])
    end)

    it("F45. a source left at exactly 0 health: LETHAL (0 is a defeat)", function()
        board()
        local AV = view("player1")
        AV.hp_after_swap = function(uid)
            return (uid == "a") and 0 or 5
        end
        local notes = AV.swap_notes("player1", "a", 1, HEART, "b")
        assert.truthy(
            notes[1] and notes[1]:find("LETHAL: " .. HEART .. " handed over defeats " .. AV.code("a"), 1, true),
            AV.json(notes)
        )
    end)

    it("F39b. a plain item handed over makes no relic carrier", function()
        board()
        State.units.a.health = 11
        local AV = view("player1")
        assert.are.equal("attachment", CARD_DB["Scout's Boots"].card_type, "PRECONDITION: not a relic")
        local notes = AV.swap_notes("player1", "a", 1, "Scout's Boots", "b")
        for _, n in ipairs(notes) do
            assert.is_nil(n:find("relic carrier", 1, true), n)
        end
    end)

    it("F39b. the new carrier's kill figure is the exposure's own; the loss floored at the seat's mastery", function()
        board()
        State.units.a.health = 11
        State.players.player1.mastery = 3
        State.units.b.health = 2
        local AV = view("player1")
        local kn = AV.exposure_figures(AV.exposure("b"))
        assert.truthy(kn and kn > 0, "PRECONDITION: an enemy can kill it: " .. tostring(kn))
        local notes = AV.swap_notes("player1", "a", 1, HEART, "b")
        local n = notes[#notes]
        assert.truthy(n:find(string.format("together kill %d%%", kn), 1, true), n)
        assert.truthy(n:find("its defeat also costs you 3 now: the 10 penalty, your mastery is 3", 1, true), n)
        State.players.player1.mastery = 25
        AV = view("player1")
        n = AV.swap_notes("player1", "a", 1, HEART, "b")[1]
        assert.truthy(n:find("its defeat also costs you 10): ", 1, true), n)
    end)
end)

-- =========================================================================
describe("S331 F46: a Single Minded item's equip rows say what the bearer loses", function()
    before_each(fresh)
    after_each(teardown)

    it("F46. Mindcage on a unit with no attack from where it stands: the row says so", function()
        State.current_phase = "deploy"
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 10, 1, 0 }, MASHR)
        State.players.player1.hand = { "Liastrum Mindcage" }
        local AV = view("player1")
        local d = { type = "deploy_equip_select", player_key = "player1", context = {} }
        local row = nil
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "equip" and o.target == AV.code("m") then
                row = o
            end
        end
        assert.is_table(row, "PRECONDITION: an equip row")
        local t = tostring(row.text)
        assert.truthy(t:find("Single Minded", 1, true), t)
        assert.truthy(t:find("no charge", 1, true), t)
        assert.truthy(t:find("attacks from where it stands now: none", 1, true), t)
    end)

    it("F46 control. an item without Single Minded: no such note", function()
        State.current_phase = "deploy"
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        State.players.player1.hand = { "Amulet of Vigor" }
        local AV = view("player1")
        local d = { type = "deploy_equip_select", player_key = "player1", context = {} }
        for _, o in ipairs(opts_of(AV, d)) do
            assert.is_nil(tostring(o.text):find("Single Minded", 1, true), tostring(o.text))
        end
    end)
end)

-- =========================================================================
describe("S331 F53: a Tremor that hits only own units is marked only_own", function()
    before_each(fresh)
    after_each(teardown)

    local function activate_door(uid)
        State.activation_order = {
            last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        State.active_player = State.units[uid].owner
        Engagement.update()
        Phases._action_activate(State.units[uid].owner, uid)
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end

    local function tremor_row(AV)
        for _, o in ipairs(AV.options({ pk = "player1", decision = State.pending_decision }) or {}) do
            if o.kind == "skill" and o.skill == "Tremor" then
                return o
            end
        end
        return nil
    end

    it("F53. only own units nearby: only_own", function()
        card_unit("p", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("a", "player1", { 2.3, 1, 0 }, MASHR)
        card_unit("e", "player2", { 12, 1, 0 }, MASHR)
        activate_door("p")
        local AV = view("player1")
        local o = tremor_row(AV)
        assert.is_table(o, "PRECONDITION: a Tremor row")
        assert.is_true(o.only_own, AV.json(o))
    end)

    it("F53 control. an enemy among the victims: not only_own", function()
        card_unit("p", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("a", "player1", { 2.3, 1, 0 }, MASHR)
        card_unit("e", "player2", { -2.3, 1, 0 }, MASHR)
        activate_door("p")
        local AV = view("player1")
        local o = tremor_row(AV)
        assert.is_table(o, "PRECONDITION: a Tremor row")
        assert.is_nil(o.only_own, AV.json(o))
    end)
end)

-- =========================================================================
describe("S331 F56: Disruptor's surcharge and a claim that alone wins", function()
    before_each(fresh)
    after_each(teardown)

    it("F56a. a swift in hand names the enemy Disruptor bearer and the price then", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("n", "player2", { 0, 1, 12 }, NARTAK)
        State.players.player1.hand = { "Neutralizing Ward" }
        State.players.player1.echo = 3
        local AV = view("player1")
        local v = AV.view(nil, true)
        local t = tostring(v.me.hand[1].text)
        assert.truthy(t:find("Disruptor 4 (" .. AV.code("n") .. ")", 1, true), t)
        assert.truthy(t:find("this costs 4 more: 7 at its printed price", 1, true), t)
        assert.truthy(t:find("more than your echo 3", 1, true), t)
    end)

    -- (review 2, TC14) "more than your echo" only past it; a bearer only by a listed Disruptor
    it("F56a. echo exactly the price then: not 'more than your echo'", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("n", "player2", { 0, 1, 12 }, NARTAK)
        State.players.player1.hand = { "Neutralizing Ward" }
        State.players.player1.echo = 7
        local AV = view("player1")
        local t = tostring(AV.disruptor_note("player1", "Neutralizing Ward"))
        assert.truthy(t:find("this costs 4 more: 7 at its printed price]", 1, true), t)
        State.players.player1.echo = 6
        t = tostring(AV.disruptor_note("player1", "Neutralizing Ward"))
        assert.truthy(t:find("7 at its printed price, more than your echo 6", 1, true), t)
    end)

    it("F56a. a level read for a unit with no Disruptor on its card makes no bearer", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        local AV = view("player1")
        stub(EffectRegistry, "own_skill_level", function(_, name)
            return (name == "Disruptor") and 4 or 0
        end)
        assert.are.same({}, AV.disruptor_bearers("player1"))
    end)

    it("F56a control. no Disruptor on the board: no note", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        State.players.player1.hand = { "Neutralizing Ward" }
        local AV = view("player1")
        local v = AV.view(nil, true)
        assert.is_nil(tostring(v.me.hand[1].text):find("Disruptor", 1, true))
    end)

    it("F56b. the enemy's open claims alone take it to 40: an alarm", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        State.players.player1.mastery = 22
        State.players.player2.mastery = 33
        local AV = view("player1")
        local hv = { { id = "husk_5", mine = {}, deny_mine = {}, theirs = { AV.code("e") }, deny_theirs = {} } }
        local rc = AV.race("player1", { "m", "e" }, hv)
        assert.is_table(rc.me.claim_win, AV.json(rc.me))
        local od = rc.me.one_defeat
        assert.is_table(od, AV.json(rc.me))
        assert.truthy(od.text:find("^!!! THE ENEMY'S OPEN CLAIMS TAKE IT TO 43"), od.text)
        assert.truthy(od.text:find("husk_5 by " .. AV.code("e"), 1, true), od.text)
    end)

    it("F56b control. claims short of 40: no alarm", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        State.players.player2.mastery = 20
        local AV = view("player1")
        local hv = { { id = "husk_5", mine = {}, deny_mine = {}, theirs = { AV.code("e") }, deny_theirs = {} } }
        local rc = AV.race("player1", { "m", "e" }, hv)
        assert.is_nil(rc.me.claim_win)
    end)

    -- (review 2, TC7) exactly 40 is the win total; a claim a unit of the seat can deny is not named
    it("F56b. claims that take it to exactly 40 alarm, and a deniable claim is left out of it", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 12 }, MASHR)
        card_unit("f", "player2", { 8, 1, 12 }, MASHR)
        State.players.player1.mastery = 22
        State.players.player2.mastery = 30
        local AV = view("player1")
        local hv = {
            { id = "husk_5", mine = {}, deny_mine = {}, theirs = { AV.code("e") }, deny_theirs = {} },
            {
                id = "husk_6",
                mine = {},
                deny_mine = {},
                theirs = { AV.code("f") },
                deny_theirs = { AV.code("m") .. ' (within 1" of it now)' },
            },
        }
        local rc = AV.race("player1", { "m", "e", "f" }, hv)
        assert.is_table(rc.me.claim_win, AV.json(rc.me))
        assert.are.equal(40, rc.me.claim_win.mastery)
        local t = rc.me.claim_win.text
        assert.truthy(t:find("TAKE IT TO 40: husk_5 by " .. AV.code("e") .. " (", 1, true), t)
        assert.is_nil(t:find("husk_6", 1, true), t)
    end)
end)

-- =========================================================================
describe("S331 labels: F25 Whispers, F50 Everkeep under Lobotomy, F55 Rush of Salvation", function()
    before_each(fresh)
    after_each(teardown)

    it("F25. Whispers' cards are joined with '; ' (a name holds a comma)", function()
        local AV = view("player1")
        local ctx = {
            source = "Whispers from the Epitaph",
            data = { step = "keep" },
            options = { { key = "1", label = "Experiment 2, Alekia" }, { key = "2", label = "Mashr" } },
        }
        local t = AV.CHOICE_INFO.ability_choice({ pk = "player1" }, { context = ctx }, ctx)
        assert.truthy(t:find("(2 cards: Experiment 2, Alekia; Mashr)", 1, true), t)
    end)

    -- (review 2, TC16) the reveal and discard steps join the same way
    it("F25. Whispers' reveal and discard steps join the cards with '; '", function()
        local AV = view("player1")
        local opts = { { key = "1", label = "Experiment 2, Alekia" }, { key = "2", label = "Mashr" } }
        local ctx = {
            source = "Whispers from the Epitaph",
            data = { step = "reveal", need = 2, revealed = { "Experiment 2, Alekia", "Mashr" } },
            options = opts,
        }
        local t = AV.CHOICE_INFO.ability_choice({ pk = "player1" }, { context = ctx }, ctx)
        assert.truthy(t:find("(revealed so far: Experiment 2, Alekia; Mashr)", 1, true), t)
        local ctx2 = { source = "Whispers from the Epitaph", data = { step = "discard" }, options = opts }
        local t2 = AV.CHOICE_INFO.ability_choice({ pk = "player1" }, { context = ctx2 }, ctx2)
        assert.truthy(t2:find("the enemy revealed Experiment 2, Alekia; Mashr.", 1, true), t2)
    end)

    it("F50. a lobotomized Everkeep bearer: the note says its bonuses are off now", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        EffectRegistry.lose_abilities("m")
        local AV = view("player1")
        local d = {
            type = "everkeep_reliquary",
            player_key = "player1",
            context = { unit_id = "m", relic_name = "Everkeep Reliquary", available_relics = { "Everlasting Heart" } },
        }
        local row = opts_of(AV, d)[1]
        assert.truthy(row.label:find("Lobotomy", 1, true), row.label)
    end)

    it("F50 control. a bearer with its abilities: the plain note", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local AV = view("player1")
        local d = {
            type = "everkeep_reliquary",
            player_key = "player1",
            context = { unit_id = "m", relic_name = "Everkeep Reliquary", available_relics = { "Everlasting Heart" } },
        }
        assert.is_nil(opts_of(AV, d)[1].label:find("Lobotomy", 1, true))
    end)

    it("F55. Rush of Salvation points round another unit are labelled by the defender", function()
        card_unit("a", "player2", { 0, 1, -4 }, MASHR) -- the attacker
        card_unit("d", "player1", { 0, 1, 0 }, MASHR) -- the defender
        card_unit("g", "player1", { 2, 1, 0 }, MASHR) -- another ally beside it
        card_unit("m", "player1", { -5, 1, 0 }, MASHR) -- the ally Rush moves
        local AV = view("player1")
        local function near_d(p)
            local u = State.units.d
            local dd = math.sqrt((p[1] - u.position[1]) ^ 2 + (p[3] - u.position[3]) ^ 2)
            return dd - Movement.base_radius_of(u) - Movement.base_radius_of(State.units.m) <= 1.0
        end
        local d = {
            type = "action_select_spell_slot_position",
            player_key = "player1",
            context = {
                card_name = "Rush of Salvation",
                unit_id = "m",
                check = near_d,
                trigger_context = { target_id = "d", attacker_id = "a" },
            },
        }
        local by_g, by_d = 0, 0
        local rm, rd = Movement.base_radius_of(State.units.m), Movement.base_radius_of(State.units.d)
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "point" and o.label:find("near " .. AV.code("g"), 1, true) then
                by_g = by_g + 1
                assert.truthy(o.label:find("from the defender " .. AV.code("d"), 1, true), o.label)
                -- (review 2, TC13) rim to rim: the moved ally's base edge to the defender's
                local said = tonumber(o.label:match('([%d%.]+)" from the defender'))
                local u = State.units.d
                local rim = math.sqrt((o.x - u.position[1]) ^ 2 + (o.z - u.position[3]) ^ 2) - rm - rd
                assert.truthy(said and math.abs(said - math.max(0, rim)) <= 0.15, o.label .. " vs " .. rim)
            elseif o.kind == "point" and o.label:find("near " .. AV.code("d") .. " ", 1, true) then
                -- (review 2, TC13) the points round the defender itself carry no such tail
                by_d = by_d + 1
                assert.is_nil(o.label:find("from the defender", 1, true), o.label)
            end
        end
        assert.is_true(by_g > 0, "PRECONDITION: points round the other ally")
        assert.is_true(by_d > 0, "PRECONDITION: points round the defender")
    end)
end)

-- =========================================================================
describe("S331 F38: a granted move's landing and a Pull's real reach", function()
    before_each(fresh)
    after_each(teardown)

    it("F38a. a move-toward landing by an enemy says whether an attack on it passes the check there", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 4, 1, 0 }, MASHR)
        local AV = view("player1")
        AV.attack_ok_from = function(_, _, dest, kind)
            return dest ~= nil and kind == "melee"
        end
        local t = AV.goal_left_words("m", 2.6, 0, "e", 0)
        assert.truthy(t:find("a melee attack on " .. AV.code("e") .. " from there passes the attack check", 1, true), t)
        AV.attack_ok_from = function()
            return false
        end
        local t2 = AV.goal_left_words("m", 2.6, 0, "e", 0)
        assert.truthy(t2:find("no attack on it from there passes the attack check", 1, true), t2)
    end)

    -- (review 2, TC19: the fixture used to give Cabra Mauler an invented 'Pull 3') Momentum Weaver: Knockback 5 and
    -- Pull 5 on its own card
    it("F38b. Knockback with a Pull: the pull's reach measured with and without the push", function()
        card_unit("a", "player2", { 0, 1, 0 }, "Momentum Weaver")
        card_unit("d", "player1", { 0, 1, 4 }, MASHR)
        assert.are.equal(5, EffectRegistry.has_skill("a", "Pull"), "PRECONDITION: Pull 5 on its card")
        assert.are.equal(5, EffectRegistry.has_skill("a", "Knockback"), "PRECONDITION: Knockback 5 on its card")
        local AV = view("player1")
        local ctx = { attacker_id = "a", target_id = "d", pending_damage = 3 }
        local t = AV.CHOICE_INFO.knockback_decision({ pk = "player1" }, { context = ctx }, ctx)
        local stand = Movement.base_radius_of(State.units.a) + Movement.base_radius_of(State.units.d) + 0.25
        local function r1(n)
            return AV.num(math.floor(n * 10 + 0.5) / 10)
        end
        -- Pull 5: from 4 inches, the standoff caps it; after the 3 inch push, 7 inches less the standoff, up to 5
        local no_push, after = math.min(5, 4 - stand), math.min(5, 7 - stand)
        assert.truthy(t:find(r1(no_push) .. '" if the push is declined', 1, true), t)
        assert.truthy(t:find(r1(after) .. '" after the full push', 1, true), t)
    end)
end)
