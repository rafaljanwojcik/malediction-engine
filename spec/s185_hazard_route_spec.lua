-- S185 (owner: "every bot and even agent ... walk over terrain which damages the unit, instead of walking around it
-- (noxious fleshgardens). Maybe by default the pathing algorithm should be walking around it unless user themselves
-- puts the unit directly onto it?"; and "movement of a unit made a standee of another unit fall on its side").
-- The straight-line button the owner first asked for was built and then removed at the owner's word (2026-11-29):
-- a point reachable only straight through the piece already keeps the chord, and so does a landing on the piece.
--
--   RT  A. a legal chord that ENTERS a Hazardous piece is walked round it when a dry route fits the bound
--   NW  A. no dry route within the bound: the chord, the tick, and the preview's warning
--   DS  A. a landing on the piece keeps the chord (the player put it there); a ledgered piece is not avoided
--   FL  A. a flyer keeps the chord
--   PV  B. the move preview shows the route walked and warns before the drop
--   BH  E. the bot's hazard cost is the damage the walked route takes
--   AV  E. the agent view's move check and route-out fact read the walked route
--   TP  F. a tipped standee is stood up when a walk settles
--
-- The Hazardous piece is the live-captured Noxious Fleshgardens footprint (scripts/bot_match/terrain_fixture.lua,
-- ingor terrain_2), placed with its probe at the origin; its level is CARD_DB's (Hazardous 3).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local PRISTINE_EVENTS = Events.snapshot()

local LANCER = "Warden's Lancer" -- SPD 8
local RAIDER = "Boneclaw Raider" -- SPD 6, a walker
local FLYER = "Spellbound Gargoyle" -- SPD 8, Flying

local TOL = 1e-6

-- ingor terrain_2 (Noxious Fleshgardens), local frame
local FLESHGARDEN = {
    { -2.489, -0.196 },
    { -1.239, -1.446 },
    { 0.511, -1.446 },
    { 1.761, -0.696 },
    { 2.511, 0.054 },
    { 2.511, 0.804 },
    { 1.511, 1.304 },
    { -1.489, 1.304 },
    { -1.989, 1.054 },
    { -2.489, 0.554 },
}

local function hazard_level()
    for _, s in ipairs(CARD_DB["Noxious Fleshgardens"].skills or {}) do
        if s.name == "Hazardous" then
            return s.level
        end
    end
    error("fixture drift: Noxious Fleshgardens has no Hazardous")
end

local function fleshgarden(guid, cx, cz)
    local poly = {}
    for i, p in ipairs(FLESHGARDEN) do
        poly[i] = { p[1] + cx, p[2] + cz }
    end
    Terrain.register_terrain({
        guid = guid,
        card_name = "Noxious Fleshgardens",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = {},
        skills = { { name = "Hazardous", level = hazard_level() } },
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function card_unit(id, owner, card_name, pos)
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
        guid = "standee_" .. id,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        base_radius = 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function enters(path, entry)
    for i = 1, #path - 1 do
        if Terrain.base_path_enters_terrain(path[i], path[i + 1], 0.5, entry) then
            return true
        end
    end
    return false
end

local function activate(uid)
    State.active_player = State.units[uid].owner
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: activation of " .. uid)
end

local chat = {}
local saved_player = nil

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Terrain.reset()
    State.terrain_pieces = {}
    State.husks = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.bot_players = {}
    State.hot_seat = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Bridge._base_radius_cache = {}
    Movement.HAZARD_ROUTE = true
    Movement.HAZARD_ROUTE_SEATS = nil
    chat = {}
    _G.printToAll = function(msg)
        chat[#chat + 1] = tostring(msg)
    end
    saved_player = _G.Player
end)

after_each(function()
    _G.Player = saved_player
    State.current_activation = nil
    Movement.HAZARD_ROUTE = true
    Movement.HAZARD_ROUTE_SEATS = nil
    _tts_mock.restore()
end)

-- The two boards. ROUTE: the chord crosses the piece's north rim, a dry route over it fits SPD 8.
-- NO_ROUTE: the chord crosses the middle, SPD 6 cannot go round.
local function route_board(card)
    local fg = fleshgarden("fg", 0, 0)
    card_unit("A", "player1", card or LANCER, { -3.3, 1, 0.8 })
    return fg, { 3.3, 1, 0.8 }
end

local function no_route_board(card)
    local fg = fleshgarden("fg", 0, 0)
    card_unit("A", "player1", card or RAIDER, { -3.0, 1, 0.2 })
    return fg, { 2.85, 1, -0.6 }
end

describe("S185 RT: a legal chord across Hazardous terrain is walked round it", function()
    it(
        "RT1. the chord is legal and enters the piece; the move walks a dry route within SPD and nothing ticks",
        function()
            local fg, dest = route_board()
            local u = State.units.A
            assert.is_false(Terrain.is_on_terrain("A", fg), "PRECONDITION: the unit starts off the piece")
            assert.is_true(enters({ u.position, dest }, fg), "PRECONDITION: the chord enters the piece")
            assert.is_true(
                (Movement.has_clear_charge_path(u.position, dest, 0.5, { A = true })),
                "PRECONDITION: the chord is legal"
            )
            local res = Movement.validate_move("A", dest)
            assert.is_true(res.valid, tostring(res.reason))
            assert.is_true(res.routed, "the result says it went round")
            assert.is_true(#res.path >= 3, "a bent route")
            assert.is_false(enters(res.path, fg), "the route is dry")
            assert.is_true(res.path_inches <= 8 + 0.001)
            assert.is_near(dest[1], res.path[#res.path][1], TOL)
            assert.is_near(dest[3], res.path[#res.path][3], TOL)
            activate("A")
            local hp = State.units.A.health
            Phases._action_move("A", dest)
            assert.is_near(dest[1], State.units.A.position[1], TOL)
            assert.are.equal(hp, State.units.A.health, "no tick: " .. table.concat(chat, " | "))
        end
    )

    it("RT2. a chord that enters no Hazardous piece is the chord, unsearched", function()
        fleshgarden("fg", 0, 0)
        card_unit("A", "player1", LANCER, { -3.3, 1, 3 })
        local before = Movement._last_path_stats
        local res = Movement.validate_move("A", { 3.3, 1, 3 })
        assert.is_true(res.valid)
        assert.are.equal(2, #res.path)
        assert.are.equal(before, Movement._last_path_stats, "no search ran")
    end)

    it("RT3. the master switch off (the old engine): the chord, which ticks", function()
        local fg, dest = route_board()
        Movement.HAZARD_ROUTE = false
        local res = Movement.validate_move("A", dest)
        assert.is_true(res.valid)
        assert.are.equal(2, #res.path)
        assert.is_true(enters(res.path, fg))
    end)

    it("RT4. HAZARD_ROUTE_SEATS (the harness's new-vs-old arm): only the named seat's units route", function()
        local _, dest = route_board()
        Movement.HAZARD_ROUTE_SEATS = { player2 = true }
        assert.are.equal(2, #Movement.validate_move("A", dest).path, "player1 is not named: the chord")
        Movement.HAZARD_ROUTE_SEATS = { player1 = true }
        assert.is_true(#Movement.validate_move("A", dest).path >= 3, "player1 is named: the route")
    end)
end)

describe("S185 NW: no dry route within the bound", function()
    it("NW1. the chord, the tick, and the preview warned before the drop", function()
        local fg, dest = no_route_board()
        local u = State.units.A
        assert.is_true(enters({ u.position, dest }, fg), "PRECONDITION: the chord enters the piece")
        local dry = Movement.find_move_path("A", dest, { skip_chord = true, hazards = { fg }, dry_only = true })
        assert.is_nil(dry, "PRECONDITION: no dry route fits SPD 6")
        local res = Movement.validate_move("A", dest)
        assert.is_true(res.valid)
        assert.are.equal(2, #res.path, "the chord")
        assert.is_true(res.crosses_hazard)
        activate("A")
        local pv = Bridge.move_preview_compute("A", dest, nil, { door = true })
        assert.are.equal("ok", pv.state)
        assert.are.equal(3, pv.hazard)
        local text = Bridge.move_preview_text(pv)
        assert.truthy(text:find("takes Hazardous 3", 1, true), text)
        local hp = State.units.A.health
        Phases._action_move("A", dest)
        assert.are.equal(hp - 3, State.units.A.health, "the chord ticks")
    end)
end)

describe("S185 DS: the player's own landing on the piece", function()
    it("DS1. a landing ON the piece keeps the chord (no detour to reach a wet landing)", function()
        local fg = fleshgarden("fg", 0, 0)
        card_unit("A", "player1", LANCER, { -3.3, 1, 0.3 })
        local dest = { 0.5, 1, 0.3 }
        assert.is_true(Terrain.base_lands_entering_terrain(State.units.A.position, dest, 0.5, fg), "PRECONDITION")
        local res = Movement.validate_move("A", dest)
        assert.is_true(res.valid)
        assert.are.equal(2, #res.path)
        assert.is_nil(res.routed)
    end)

    it("DS2. a piece this activation already ticked for the unit is not avoided (crossing it costs nothing)", function()
        local fg, dest = route_board()
        activate("A")
        State.current_activation.hazardous_applied[tostring(fg.guid) .. ":A"] = true
        local res = Movement.validate_move("A", dest)
        assert.are.equal(2, #res.path, "the chord")
        local hp = State.units.A.health
        Phases._action_move("A", dest)
        assert.are.equal(hp, State.units.A.health, "the ledger holds the slot")
    end)

    it("DS3. a landing on one piece still routes round ANOTHER piece the chord crosses", function()
        local near = fleshgarden("near", 0, 0)
        local far = fleshgarden("far", 5.8, 0)
        card_unit("A", "player1", LANCER, { -3.3, 1, 0.8 })
        local dest = { 3.6, 1, 0.8 }
        assert.is_true(Terrain.base_lands_entering_terrain(State.units.A.position, dest, 0.5, far), "PRECONDITION")
        assert.is_true(enters({ State.units.A.position, dest }, near), "PRECONDITION")
        local res = Movement.validate_move("A", dest)
        assert.is_true(res.valid)
        assert.is_false(enters(res.path, near), "round the piece it does not land on")
    end)
end)

describe("S185 FL: Flying keeps the chord", function()
    it("FL1. a flyer's move across the piece is the chord, and it is immune", function()
        local fg, dest = route_board(FLYER)
        assert.is_true(Movement.is_flying("A"), "PRECONDITION")
        local res = Movement.validate_move("A", dest)
        assert.is_true(res.valid)
        assert.are.equal(2, #res.path)
        assert.is_true(enters(res.path, fg))
        assert.are.equal(0, (Movement.path_hazard_damage("A", res.path)))
    end)
end)

describe("S185 PV: the preview shows the route walked", function()
    it("PV1. the cheap check says 'checking' for a wet legal chord; the full check shows the dry route", function()
        local _, dest = route_board()
        activate("A")
        local cheap = Bridge.move_preview_compute("A", dest, nil, { search = false, door = true })
        assert.are.equal("checking", cheap.state)
        local full = Bridge.move_preview_compute("A", dest, nil, { door = true })
        assert.are.equal("ok", full.state)
        assert.is_true(full.routed)
        assert.is_nil(full.hazard)
        assert.is_true(#full.path >= 3, "the line drawn is the route")
        local text = Bridge.move_preview_text(full)
        assert.truthy(text:find("(around Hazardous)", 1, true), text)
    end)

    it("PV2. S191: held beyond SPD where the clamped point's chord ticks, the beyond line keeps the warning", function()
        local _, dest = no_route_board()
        local o = State.units.A.position
        local dx, dz = dest[1] - o[1], dest[3] - o[3]
        local len = math.sqrt(dx * dx + dz * dz)
        -- 0.3 in past SPD 6 along the NW board's line: inside the clamp window.
        local held = { o[1] + dx / len * 6.3, 1, o[3] + dz / len * 6.3 }
        activate("A")
        local pv = Bridge.move_preview_compute("A", held, nil, { door = true })
        assert.are.equal("ok", pv.state)
        assert.is_true(pv.beyond, "PRECONDITION: held beyond SPD")
        assert.are.equal(3, pv.hazard, "PRECONDITION: the clamped point's chord ticks")
        local text = Bridge.move_preview_text(pv)
        assert.truthy(text:find('Beyond range: the move will stop at 6"', 1, true), text)
        assert.truthy(text:find("takes Hazardous 3", 1, true), text)
    end)
end)

describe("S185 BH: the bot's hazard cost is the walked route's damage", function()
    local function walked_damage(dest)
        local v = Movement.validate_move("A", dest)
        assert.is_true(v.valid, tostring(v.reason))
        local mv = Bot.hazard_cost("A", State.units.A.position, v.path, dest)
        activate("A")
        local hp = State.units.A.health
        Phases._action_move("A", dest)
        return mv, hp - State.units.A.health
    end

    it("BH1. four seeded boards: predicted == taken", function()
        local boards = {
            function()
                return select(2, route_board())
            end,
            function()
                return select(2, no_route_board())
            end,
            function()
                fleshgarden("fg", 0, 0)
                card_unit("A", "player1", RAIDER, { -2.9, 1, -2.3 })
                return { 2.9, 1, -1.9 }
            end,
            function()
                fleshgarden("fg", 0, 0)
                fleshgarden("fg2", 0, 4.2)
                card_unit("A", "player1", LANCER, { -3.2, 1, 2.1 })
                return { 3.2, 1, 2.1 }
            end,
        }
        for i, make in ipairs(boards) do
            State.init()
            Terrain.reset()
            State.terrain_pieces = {}
            State.current_phase = "action"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            local dest = make()
            local predicted, taken = walked_damage(dest)
            assert.are.equal(taken, predicted, "board " .. i .. ": " .. table.concat(chat, " | "))
        end
    end)

    it("BH2. Rush of Salvation's run is priced on the route it walks (Bot.route_hazard_cost)", function()
        local _, dest = route_board()
        local chord_mv = Bot.hazard_cost("A", State.units.A.position, nil, dest)
        assert.are.equal(3, chord_mv, "PRECONDITION: the chord would tick")
        local mv = Bot.route_hazard_cost("A", dest, Bot.rush_move_opts("A"))
        assert.are.equal(0, mv, "the run walks round it")
    end)
end)

describe("S185 AV: the agent view reads the walked route", function()
    local function fresh_av()
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player1"
        AgentView._rc = {}
        return AgentView
    end

    it("AV1. the move check: a routable point has no hazard; an unroutable one does (sent only with '!')", function()
        route_board()
        local AV = fresh_av()
        local r = AV.query({ op = "check_move", unit = AV.code("A"), target = { 3.3, 0.8 } })
        assert.is_true(r.valid, AV.json(r))
        assert.is_nil(r.hazard, AV.json(r))
        State.init()
        Terrain.reset()
        State.terrain_pieces = {}
        State.current_phase = "action"
        no_route_board()
        AV = fresh_av()
        local r2 = AV.query({ op = "check_move", unit = AV.code("A"), target = { 2.85, -0.6 } })
        assert.is_true(r2.valid, AV.json(r2))
        assert.are.equal(3, r2.hazard, AV.json(r2))
        assert.is_nil(r2.hazard_ends, "the damage is the way there, not the landing")
    end)

    it(
        "AV2. route out: eight small pieces on the eight sampled chords, each walkable round: no 'only through'",
        function()
            card_unit("A", "player1", RAIDER, { 0, 1, 0 })
            for k = 0, 7 do
                local a = k * math.pi / 4
                local cx, cz = math.cos(a) * 3, math.sin(a) * 3
                local poly =
                    { { cx - 0.4, cz - 0.4 }, { cx + 0.4, cz - 0.4 }, { cx + 0.4, cz + 0.4 }, { cx - 0.4, cz + 0.4 } }
                Terrain.register_terrain({
                    guid = "sq" .. k,
                    card_name = "Noxious Fleshgardens",
                    position = { cx, 0, cz },
                    footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
                    regions = {},
                    skills = { { name = "Hazardous", level = 3 } },
                })
            end
            local AV = fresh_av()
            Movement.HAZARD_ROUTE = false
            local old = AV.route_out("A")
            Movement.HAZARD_ROUTE = true
            assert.truthy(
                old and old:find("only through Hazardous 3", 1, true),
                "PRECONDITION (old engine): " .. tostring(old)
            )
            AV = fresh_av()
            assert.is_nil(AV.route_out("A"), "a dry way out exists along every sampled move")
        end
    )
end)

describe("S185 TP: a tipped standee is stood up when a walk settles", function()
    it(
        "TP1. a neighbour lying on its side goes upright at its engine position; an upright or held one is left",
        function()
            card_unit("A", "player1", RAIDER, { 0, 1, 0 })
            card_unit("B", "player1", RAIDER, { 3, 1, 0 })
            card_unit("C", "player2", RAIDER, { 6, 1, 0 })
            local objs = {}
            local function obj(guid, rot, held)
                local o = { rot = rot, pos = nil, held_by_color = held }
                o.getRotation = function()
                    return { x = o.rot[1], y = o.rot[2], z = o.rot[3] }
                end
                o.setRotation = function(r)
                    o.rot = { r.x or r[1], r.y or r[2], r.z or r[3] }
                end
                o.setPosition = function(p)
                    o.pos = p
                end
                o.getPosition = function()
                    return o.pos or { x = 0, y = 1, z = 0 }
                end
                objs[guid] = o
                return o
            end
            obj("standee_A", { 0, 0, 0 })
            obj("standee_B", { 0, 180, 88 })
            obj("standee_C", { 85, 0, 0 }, "Blue")
            local real = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                return objs[g]
            end
            local n = Bridge.upright_tipped_standees()
            _G.getObjectFromGUID = real
            assert.are.equal(1, n)
            assert.are.same({ 0, 180, 0 }, objs.standee_B.rot, "upright, yaw kept")
            assert.is_near(3, objs.standee_B.pos.x, TOL)
            assert.is_nil(objs.standee_A.pos, "the upright one is not touched")
            assert.are.same({ 85, 0, 0 }, objs.standee_C.rot, "a held one is the hand's")
        end
    )
end)
-- =====================================================================================================================
-- REVIEW 185 (independent reviewer): reproductions
-- =====================================================================================================================

describe("REVIEW185 R1: the preview's capped search vs the drop's full search", function()
    it("R1a. measure: how many expansions the route_board dry route needs", function()
        local fg, dest = route_board()
        local found = Movement.find_move_path("A", dest, { skip_chord = true, hazards = { fg }, dry_only = true })
        assert.is_not_nil(found)
        print("\nR1a expansions for the dry route: " .. tostring(Movement._last_path_stats.expansions))
        local min_cap = nil
        for cap = 1, 600 do
            local f = Movement.find_move_path(
                "A",
                dest,
                { skip_chord = true, hazards = { fg }, dry_only = true, node_cap = cap }
            )
            if f then
                min_cap = cap
                break
            end
        end
        print("R1a smallest node_cap that finds it: " .. tostring(min_cap))
        assert.is_not_nil(min_cap)
    end)

    it("R1b. preview cap below the route's need: the preview warns of a tick the drop does not take", function()
        local fg, dest = route_board()
        local min_cap = nil
        for cap = 1, 600 do
            if
                Movement.find_move_path(
                    "A",
                    dest,
                    { skip_chord = true, hazards = { fg }, dry_only = true, node_cap = cap }
                )
            then
                min_cap = cap
                break
            end
        end
        local real_cap = Movement.PREVIEW_NODE_CAP
        Movement.PREVIEW_NODE_CAP = min_cap - 1 -- stands in for a board whose route needs 251..600 expansions
        activate("A")
        local pv = Bridge.move_preview_compute("A", dest, nil, { door = true })
        Movement.PREVIEW_NODE_CAP = real_cap
        local text = Bridge.move_preview_text(pv)
        local hp = State.units.A.health
        Phases._action_move("A", dest)
        local taken = hp - State.units.A.health
        -- the preview must not promise damage the drop does not take
        assert.are.equal(
            taken > 0,
            (pv.hazard or 0) > 0,
            "preview: '" .. text .. "' state=" .. tostring(pv.state) .. "; the drop took " .. taken
        )
    end)
end)

describe("REVIEW185 R2: a deliberate landing ON a Hazardous piece (the owner's exemption) and the agent", function()
    it(
        "R2 (control). a landing deep in the piece: hazard 3, no around, the PRE-EXISTING ends-in stop fires first",
        function()
            local fg = fleshgarden("fg", 0, 0)
            card_unit("A", "player1", LANCER, { -3.3, 1, 0.0 })
            local dest = { 0.0, 1, 0.0 }
            assert.is_true(Terrain.base_lands_entering_terrain(State.units.A.position, dest, 0.5, fg), "PRECONDITION")
            local v = Movement.validate_move("A", dest)
            assert.is_true(v.valid)
            assert.is_nil(v.routed, "the engine does not route (the landing's piece is exempt)")
            dofile("lua/agent_view.lua")
            AgentView.C.me = "player1"
            AgentView._rc = {}
            local AV = AgentView
            local r = AV.query({ op = "check_move", unit = AV.code("A"), target = { 0.0, 0.0 } })
            print("\nR2 check_move: " .. AV.json(r))
            assert.is_true(r.valid)
            assert.are.equal(3, r.hazard, "the landing's own tick is reported as `hazard`, the field core.py stops on")
            assert.is_nil(r.around, "no dry point within 0.75 in")
            assert.is_true(r.hazard_ends, "S185 fix round (m2): the landing is said as the cause")
            assert.is_truthy(
                r.stops and r.stops[1]:find("ends in Hazardous", 1, true),
                "the pre-S185 stop covers a landing"
            )
        end
    )
end)

-- =====================================================================================================================
-- S185 fix round: the review's findings and the guards it found uncovered
-- =====================================================================================================================

describe("S185 fix round M1: a capped dry search is not 'no dry route'", function()
    it(
        "M1a. validate_move flags route_unknown when the dry search stops at its cap; the full search walks round",
        function()
            local fg, dest = route_board()
            local v = Movement.validate_move("A", dest, { node_cap = 1 })
            assert.is_true(v.valid)
            assert.is_true(v.route_unknown, "the cap, not the board, ended the search")
            local full = Movement.validate_move("A", dest)
            assert.is_true(full.routed)
            assert.is_false(enters(full.path, fg))
            -- a real "no dry route" is not unknown
            State.init()
            Terrain.reset()
            State.terrain_pieces = {}
            State.current_phase = "action"
            local _, d2 = no_route_board()
            local nv = Movement.validate_move("A", d2)
            assert.is_true(nv.crosses_hazard)
            assert.is_nil(nv.route_unknown)
        end
    )

    it("M1b. the preview's capped search: 'unknown' (drop to check), no damage promised", function()
        local _, dest = route_board()
        activate("A")
        local real_cap = Movement.PREVIEW_NODE_CAP
        Movement.PREVIEW_NODE_CAP = 1
        local pv = Bridge.move_preview_compute("A", dest, nil, { door = true })
        Movement.PREVIEW_NODE_CAP = real_cap
        assert.are.equal("unknown", pv.state)
        assert.is_nil(pv.hazard)
        assert.are.equal("Long way round Hazardous: drop to check", Bridge.move_preview_text(pv))
    end)
end)

describe("S185 fix round M2: Hard's leave arm prices a move on the walked route", function()
    it("M2a. a leave move whose chord is lethal but whose route is dry is kept", function()
        -- the unit at 3 hp beside an enemy; the only cut moves cross the piece's rim on the chord (Hazardous 3 =
        -- lethal), and every one of them has a dry route round it within SPD 8
        route_board()
        local u = State.units.A
        u.health = 3
        local pieces = Bot._hazard_pieces()
        local p = { 3.3, 1, 0.8 }
        local chord = Bot.hazard_cost("A", u.position, nil, p, pieces)
        assert.is_true(Bot.hazard_lethal("A", chord), "PRECONDITION: the chord kills")
        local v = Movement.validate_move("A", p, { node_cap = Bot.TUNE.LEAVE_NODE_CAP })
        assert.is_true(v.valid and v.routed, "PRECONDITION: the engine walks round it")
        -- the arm's own price for this candidate: Bot.hazard_cost on that walked route
        local mv = Bot.hazard_cost("A", u.position, v.path, p, pieces)
        assert.are.equal(0, mv)
    end)

    it("M2b. PP.leave_answers asks the engine for a wet chord before ranking and reuses the answer", function()
        -- a 1" Hazardous square on the 0.6-SPD ray east: that candidate's chord crosses it with length to spare
        local sq = { { -1.5, 0.3 }, { -0.5, 0.3 }, { -0.5, 1.3 }, { -1.5, 1.3 } }
        Terrain.register_terrain({
            guid = "sq",
            card_name = "Noxious Fleshgardens",
            position = { -1, 0, 0.8 },
            footprint = Geometry.make_footprint({ sq }, { -1, 0.8 }, 0),
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        card_unit("A", "player1", LANCER, { -3.3, 1, 0.8 })
        -- the threat is far west: staying is worse than any step east
        card_unit("E", "player2", RAIDER, { -14, 1, 0.8 })
        Engagement.update()
        State.bot_players = { player1 = true }
        Bot.set_level("player1", "hard")
        assert.is_true(Bot.tuned("player1", "hazard"), "PRECONDITION: Hard prices hazard")
        activate("A")
        -- 3 hp: every wet chord is lethal, so before the fix the arm dropped them all unasked
        State.units.A.health = 3
        local calls, wet_asked = 0, 0
        local real = Movement.validate_move
        local pieces = Bot._hazard_pieces()
        Movement.validate_move = function(uid, d, o)
            calls = calls + 1
            if uid == "A" and Bot.hazard_cost("A", State.units.A.position, nil, d, pieces) > 0 then
                wet_asked = wet_asked + 1
            end
            return real(uid, d, o)
        end
        local real_should, real_threats = Bot._PP.should_leave, Bot._PP.threats
        Bot._PP.should_leave = function()
            return true
        end
        -- (the danger the arm cuts: where it stands only, so every step is a cut)
        Bot._PP.threats = function(_, p)
            return { sum_now = (p[1] < -3 and 4 or 0), sum_next = 0 }
        end
        local ok, err = pcall(Bot._PP.leave_answers, "A", 2)
        Bot._PP.should_leave, Bot._PP.threats = real_should, real_threats
        Movement.validate_move = real
        assert(ok, err)
        assert.is_true(wet_asked >= 1, "a wet chord was put to the engine: " .. calls .. " calls " .. Game.json(err))
    end)
end)

describe("S185 fix round: the guards the review found uncovered", function()
    it("Ma. a routed result's path_inches is the route's length, longer than the chord", function()
        local _, dest = route_board()
        local res = Movement.validate_move("A", dest)
        local sum = 0
        for i = 1, #res.path - 1 do
            sum = sum + Movement.to_inches(Movement.distance(res.path[i], res.path[i + 1]))
        end
        assert.is_near(sum, res.path_inches, 1e-6)
        assert.is_true(res.path_inches > Movement.to_inches(Movement.distance(State.units.A.position, dest)) + 0.01)
    end)

    local function tipped_objects()
        local objs = {}
        local function obj(guid, rot)
            local o = { rot = rot, pos = nil }
            o.getRotation = function()
                return { x = o.rot[1], y = o.rot[2], z = o.rot[3] }
            end
            o.setRotation = function(r)
                o.rot = { r.x or r[1], r.y or r[2], r.z or r[3] }
            end
            o.setPosition = function(p)
                o.pos = p
            end
            objs[guid] = o
        end
        card_unit("A", "player1", RAIDER, { 0, 1, 0 })
        card_unit("B", "player1", RAIDER, { 3, 1, 0 })
        obj("standee_A", { 0, 0, 0 })
        obj("standee_B", { 0, 180, 88 })
        return objs
    end

    it("Mg. the stand-up check leaves a standee that is still in its own walk", function()
        local objs = tipped_objects()
        local real = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(g)
            return objs[g]
        end
        Bridge._standee_walks.standee_B = { busy = true, queue = {} }
        local n = Bridge.upright_tipped_standees()
        Bridge._standee_walks.standee_B = nil
        _G.getObjectFromGUID = real
        assert.are.equal(0, n)
        assert.are.same({ 0, 180, 88 }, objs.standee_B.rot)
    end)

    it("Mh. the settle check waits while ANOTHER walk animates, and runs when none does", function()
        local objs = tipped_objects()
        local real = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(g)
            return objs[g]
        end
        Bridge._standee_walks.standee_X = { busy = true, queue = {} }
        Bridge.schedule_upright_check()
        local while_busy = objs.standee_B.rot[3]
        Bridge._standee_walks.standee_X = nil
        Bridge.schedule_upright_check()
        _G.getObjectFromGUID = real
        assert.are.equal(88, while_busy)
        assert.are.same({ 0, 180, 0 }, objs.standee_B.rot)
    end)

    it("Mn. route_out samples full, three quarters, half (wet case) at exactly those lengths", function()
        card_unit("A", "player1", RAIDER, { 0, 1, 0 })
        for k = 0, 7 do
            local a = k * math.pi / 4
            local cx, cz = math.cos(a) * 3, math.sin(a) * 3
            local poly =
                { { cx - 0.4, cz - 0.4 }, { cx + 0.4, cz - 0.4 }, { cx + 0.4, cz + 0.4 }, { cx - 0.4, cz + 0.4 } }
            Terrain.register_terrain({
                guid = "sq" .. k,
                card_name = "Noxious Fleshgardens",
                position = { cx, 0, cz },
                footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
                regions = {},
                skills = { { name = "Hazardous", level = 3 } },
            })
        end
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player1"
        AgentView._rc = {}
        local AV = AgentView
        local seen = {}
        local real = AV.vm
        Movement.HAZARD_ROUTE = false -- every ring wet: all three are asked
        AV.vm = function(uid, d, o)
            seen[string.format("%.3f", Movement.to_inches(math.sqrt(d[1] * d[1] + d[3] * d[3])))] = true
            return real(uid, d, o)
        end
        local ro = AV.route_out("A")
        AV.vm = real
        Movement.HAZARD_ROUTE = true
        assert.truthy(seen["6.000"] and seen["4.500"] and seen["3.000"], AV.json(seen))
        assert.truthy(
            ro and ro:find('at its SPD 6.0", three quarters and half of it, crosses it', 1, true),
            tostring(ro)
        )
    end)

    it("m1. route_out names a third of the SPD when only that ring was legal", function()
        card_unit("A", "player1", RAIDER, { 0, 1, 0 })
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player1"
        AgentView._rc = {}
        local AV = AgentView
        Terrain.register_terrain({
            guid = "hz",
            card_name = "Noxious Fleshgardens",
            position = { 1, 0, 0 },
            radius = 0.5,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        local real_vm, real_h = AV.vm, Bot.hazard_cost
        AV.vm = function(uid, d, o)
            local r = Movement.to_inches(math.sqrt(d[1] * d[1] + d[3] * d[3]))
            if r > 2.5 then
                return { valid = false, reason = "path blocked" }
            end
            return real_vm(uid, d, o)
        end
        Bot.hazard_cost = function()
            return 3, 0
        end
        local ok, ro = pcall(AV.route_out, "A")
        AV.vm, Bot.hazard_cost = real_vm, real_h
        assert(ok, ro)
        assert.truthy(ro:find('at a third of its SPD 6.0", crosses it', 1, true), ro)
        assert.is_nil(ro:find("three quarters", 1, true), ro)
    end)

    it("m7. route_out stops at the first dry point (one engine check on open ground)", function()
        card_unit("A", "player1", RAIDER, { 0, 1, 0 })
        fleshgarden("far", 12, 12)
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player1"
        AgentView._rc = {}
        local AV = AgentView
        local n, h = 0, 0
        local real, real_h = AV.vm, Bot.hazard_cost
        AV.vm = function(...)
            n = n + 1
            return real(...)
        end
        Bot.hazard_cost = function(...)
            h = h + 1
            return real_h(...)
        end
        local ro = AV.route_out("A")
        AV.vm, Bot.hazard_cost = real, real_h
        assert.is_nil(ro)
        assert.are.equal(1, n)
        assert.are.equal(0, h, "no piece within reach: no hazard question")
    end)

    it("Mp / Mq. Rush: a wet chord is re-priced (gate) on a run bounded by TWICE the SPD", function()
        -- SPD 6, a run of 6.6": the chord is over one SPD, so a 1x bound would refuse the run and price the chord
        local _, dest = route_board(RAIDER)
        assert.are.equal(12, Bot.rush_move_opts("A").max_inches)
        assert.are.equal(3, (Bot.route_hazard_cost("A", dest, { max_inches = 6 })), "PRECONDITION: 1x prices the chord")
        assert.are.equal(0, (Bot.route_hazard_cost("A", dest, Bot.rush_move_opts("A"))))
        -- the gate: a chord that ticks 3 (exactly the piece's level) is re-priced
        local asked = 0
        local real = Bot.route_hazard_cost
        Bot.route_hazard_cost = function(...)
            asked = asked + 1
            return real(...)
        end
        pcall(Bot._M7.rush_hazard_points, {}, "X", "A", 0, "A", { dest }, Bot._hazard_pieces())
        Bot.route_hazard_cost = real
        assert.are.equal(1, asked)
    end)

    it("m7b. Rush: a kept run point is validated once (the slot filter's own check is reused)", function()
        -- defender D at the origin side, absorber B behind the piece, attacker A
        fleshgarden("fg", 0, 0)
        card_unit("D", "player2", RAIDER, { 4.2, 1, 0.8 })
        card_unit("B", "player2", LANCER, { -3.3, 1, 0.8 })
        card_unit("X", "player1", RAIDER, { 6.0, 1, 0.8 })
        local def = Spells.DEFINITIONS["Rush of Salvation"]
        local tctx = { attacker_id = "X", target_id = "D", attack_type = "melee" }
        local counts = {}
        local real = Movement.validate_move
        Movement.validate_move = function(uid, d, o)
            if uid == "B" then
                local k = string.format("%.4f,%.4f", d[1] or d.x, d[3] or d.z)
                counts[k] = (counts[k] or 0) + 1
            end
            return real(uid, d, o)
        end
        local ok, pts = pcall(Bot._M7.rush_points, "player2", tctx, "B", def)
        local ok2 = ok and pcall(Bot._M7.rush_hazard_points, {}, "X", "D", 0, "B", pts, Bot._hazard_pieces())
        Movement.validate_move = real
        assert(ok, pts)
        assert.is_true(#pts >= 1, "PRECONDITION: run points")
        assert.is_true(ok2 ~= nil)
        local wet = 0
        for _, p in ipairs(pts) do
            local k = string.format("%.4f,%.4f", p[1], p[3])
            if Bot.hazard_cost("B", State.units.B.position, nil, p) > 0 then
                wet = wet + 1
            end
            assert.are.equal(1, counts[k] or 0, "point " .. k .. " validated " .. tostring(counts[k]) .. " times")
        end
        assert.is_true(wet >= 1, "PRECONDITION: a wet chord among the points")
    end)
end)

describe("S185 fix round m5: the harness's old-engine switch ends with the game", function()
    it("m5. a game played with s185_route off leaves Movement.HAZARD_ROUTE_SEATS nil", function()
        local seen = nil
        local r = Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard", off = { s185_route = true } },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            freeze = function()
                seen = seen or Movement.HAZARD_ROUTE_SEATS
                return false
            end,
        })
        assert.is_table(r)
        assert.are.same({ player2 = true }, seen, "PRECONDITION: only player2 routed during the game")
        assert.is_nil(Movement.HAZARD_ROUTE_SEATS)
    end)
end)

describe("S185 fix round EX: find_move_path's hazard-free pass against a dense-grid reference", function()
    -- seeded boards: one or two Hazardous rectangles, a blocking model or two, a mover and a destination within
    -- SPD; the reference is Dijkstra over a 0.5" grid (16 neighbours, edges by the same two segment predicates plus
    -- "enters no piece"), which only over-estimates the true shortest dry path.
    local function lcg(seed)
        local s = seed
        return function()
            s = (s * 1103515245 + 12345) % 2147483648
            return s / 2147483648
        end
    end
    local function rect_hazard(guid, x0, z0, x1, z1)
        local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
        Terrain.register_terrain({
            guid = guid,
            card_name = "Noxious Fleshgardens",
            position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
            footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        return State.terrain_pieces[#State.terrain_pieces]
    end
    local function reference(o, g, bound, seg_ok, way_ok)
        local step = 0.5
        local nodes = { { o[1], o[3] } }
        for i = -16, 16 do
            for j = -16, 16 do
                local x, z = o[1] + i * step, o[3] + j * step
                local d1 = math.sqrt((x - o[1]) ^ 2 + (z - o[3]) ^ 2) + math.sqrt((x - g[1]) ^ 2 + (z - g[3]) ^ 2)
                if d1 <= bound and way_ok({ x, 1, z }) then
                    nodes[#nodes + 1] = { x, z }
                end
            end
        end
        nodes[#nodes + 1] = { g[1], g[3] }
        local G = #nodes
        local dist, done = { [1] = 0 }, {}
        local function edge(a, b)
            return seg_ok({ nodes[a][1], 1, nodes[a][2] }, { nodes[b][1], 1, nodes[b][2] })
        end
        while true do
            local best, bk = math.huge, nil
            for k, d in pairs(dist) do
                if not done[k] and d < best then
                    best, bk = d, k
                end
            end
            if not bk or best > bound then
                return nil
            end
            if bk == G then
                return best
            end
            done[bk] = true
            for k = 2, G do
                if not done[k] then
                    local dx, dz = nodes[k][1] - nodes[bk][1], nodes[k][2] - nodes[bk][2]
                    local len = math.sqrt(dx * dx + dz * dz)
                    if (len <= step * 2.3 or k == G) and best + len < (dist[k] or math.huge) and edge(bk, k) then
                        dist[k] = best + len
                    end
                end
            end
        end
    end

    it(
        "EX1. 300 boards: every dry witness is legal, dry, within the bound; a reference route well inside it is found",
        function()
            local rnd = lcg(185)
            local found, refd, misses = 0, 0, {}
            for b = 1, 300 do
                State.init()
                Terrain.reset()
                State.terrain_pieces = {}
                State.husks = {}
                State.current_phase = "action"
                local pieces = {}
                for h = 1, 1 + math.floor(rnd() * 2) do
                    local cx, cz = (rnd() - 0.5) * 6, (rnd() - 0.5) * 6
                    local w, d = 0.6 + rnd() * 2.5, 0.6 + rnd() * 2.5
                    pieces[#pieces + 1] = rect_hazard("h" .. h, cx - w / 2, cz - d / 2, cx + w / 2, cz + d / 2)
                end
                card_unit("A", "player1", LANCER, { -5 + rnd() * 2, 1, (rnd() - 0.5) * 4 })
                if rnd() < 0.6 then
                    card_unit("M", "player2", RAIDER, { (rnd() - 0.5) * 6, 1, (rnd() - 0.5) * 6 })
                end
                local o = State.units.A.position
                local g = { o[1] + 4 + rnd() * 3.5, 1, o[3] + (rnd() - 0.5) * 3 }
                local seg_ok, way_ok = Movement._find_path_predicates(0.5, State.units.A.guid, { A = true })
                local dry_seg = function(a, c)
                    for _, e in ipairs(pieces) do
                        if Terrain.base_path_enters_terrain(a, c, 0.5, e) then
                            return false
                        end
                    end
                    return seg_ok(a, c)
                end
                local ok_goal = way_ok(g)
                local starts_on = false
                for _, e in ipairs(pieces) do
                    if Terrain.is_on_terrain("A", e) or Terrain.base_lands_entering_terrain(o, g, 0.5, e) then
                        starts_on = true
                    end
                end
                if ok_goal and not starts_on then
                    local res, why = Movement.find_move_path(
                        "A",
                        g,
                        { max_inches = 8, skip_chord = true, hazards = pieces, dry_only = true, node_cap = 4000 }
                    )
                    if res then
                        found = found + 1
                        local total = 0
                        for i = 1, #res.path - 1 do
                            assert.is_true(dry_seg(res.path[i], res.path[i + 1]), "board " .. b .. " segment " .. i)
                            total = total + Movement.distance(res.path[i], res.path[i + 1])
                        end
                        assert.is_true(total <= 8.001, "board " .. b .. " length " .. total)
                        assert.is_near(g[1], res.path[#res.path][1], 1e-9)
                    else
                        assert.is_true(why == "no path" or why == "node cap", "board " .. b .. ": " .. tostring(why))
                    end
                    local r = reference(o, g, 8, dry_seg, way_ok)
                    if r then
                        refd = refd + 1
                        if r <= 8 * 0.9 and not res then
                            misses[#misses + 1] = b .. " (reference " .. string.format("%.2f", r) .. ")"
                        end
                    end
                end
            end
            assert.are.equal(0, #misses, "dry routes the search missed: " .. table.concat(misses, ", "))
            assert.is_true(found >= 50 and refd >= 50, "found " .. found .. ", reference " .. refd)
        end
    )
end)
