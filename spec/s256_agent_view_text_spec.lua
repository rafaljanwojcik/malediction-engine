-- S256: nine fixes in the agent's view (lua/agent_view.lua), each found by a probe on 2026-12-16.
--   1  a move-and-shoot past an obstacle the attack-spot grid missed; a shooter's move and shot ranked over a
--      charge by kill chance
--   2  'move toward' a goal no route reaches: no closer point, never a straight move into a dead end
--   3  a move stopped short of its reach does not blame its speed
--   4  the straight chord replacing the route point drops the route's clauses
--   5  Enforce Balance's discard made with no choice is told in EVENTS; its prompt does not say "you choose each card"
--   6  a channel castable as a second channel through Quicken says so on its menu row
--   7  heals in EVENTS
--   8  Andravon's Protection + Divine Retribution on an attack / charge row
--   9  ONE DEFEAT counts the seat's own -10 when the unit it names is the seat's own relic carrier
-- The "(fix round)" cases: the review of S256 (the no-choice wording kept out of the caster's capture; the straight
-- move through a gap the lattice missed; the attack-spot line pass gated and its unchecked points; the hazard and
-- chord branches; Andravon's cheap checks).
--
-- Card texts for item 8 (lua/cards.lua: CARD_DB["Andravon"] lists the two skills, SKILL_DB holds the text):
--   Andravon's Protection: "Whenever a source would deal damage to an ally you own, you may discard a card to
--     prevent up to 3 damage from that source."
--   Divine Retribution: "Whenever you fully prevent the damage that would be dealt by an enemy attack against an
--     ally you own, that ally may perform an attack against that enemy."

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "no row " .. card_name)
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
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh(round)
    State.init()
    State.round = round or 3
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    Terrain.reset()
    Engagement.reset()
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].hand = {}
        State.players[pk].deck = { "Cabra Mauler", "Cabra Mauler", "Cabra Mauler" }
        State.players[pk].echo = 10
        State.players[pk].mastery = 0
    end
end

local function view(me)
    dofile("lua/agent_view.lua")
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    return AV
end

local function has(list, needle)
    for _, s in ipairs(list) do
        if s:find(needle, 1, true) then
            return s
        end
    end
    return nil
end

-- the probe 8 board (game 4 #274): one captured Astarian Pathways shape, turned 75 degrees
local SHAPE = {
    { -2.608, -0.867 },
    { -1.859, -3.118 },
    { -0.609, -3.618 },
    { 0.391, -3.619 },
    { 1.641, -3.12 },
    { 2.642, -1.12 },
    { 2.643, -0.12 },
    { 2.145, 2.63 },
    { 1.645, 3.13 },
    { 0.645, 3.631 },
    { -0.355, 3.632 },
    { -1.105, 3.382 },
    { -1.605, 2.882 },
    { -1.856, 2.382 },
    { -2.607, -0.367 },
}

describe("S256 agent view text", function()
    local saved_vm = nil

    before_each(function()
        _tts_mock.snapshot()
        saved_vm = Movement.validate_move
    end)

    after_each(function()
        Movement.validate_move = saved_vm
        State.pending_decision = nil
        State.current_activation = nil
        Terrain.reset()
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    it("item 1: the attack spot past an obstacle the grid missed is found (probe 8 board)", function()
        fresh(7)
        local a = 2 * math.pi * 5 / 24
        local poly = {}
        for _, q in ipairs(SHAPE) do
            poly[#poly + 1] = { q[1] * math.cos(a) - q[2] * math.sin(a), q[1] * math.sin(a) + q[2] * math.cos(a) }
        end
        Terrain.register_terrain({
            guid = "ap",
            card_name = "Astarian Pathways",
            position = { 0, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
            regions = { { kind = "short", polygon = poly } },
            skills = {},
        })
        card_unit("M5", "player2", { 7, 1.1, -1.1 }, "Primal Totem", 3)
        card_unit("M8", "player2", { -4.3, 1.1, -3.2 }, "Thundersteps", 11)
        card_unit("M1", "player2", { 8, 1.1, -6 }, "Bloodfrenzy Berserker", 14)
        card_unit("M3", "player2", { 10, 1.1, -11 }, "Cabra Mauler", 5)
        card_unit("E4", "player1", { -6, 1.1, 4.8 }, "Citadel Crossbowman")
        card_unit("E3", "player1", { 0.6, 1.1, 4.4 }, "Citadel Crossbowman")
        card_unit("E2", "player1", { -5, 1.1, -0.6 }, "Knight of Astaris", 8)
        card_unit("E5", "player1", { -6.1, 1.1, 1.5 }, "Valcarist Priest", 8)
        card_unit("E1", "player1", { -6.5, 1.1, -3.5 }, "Sigrith Andravos", 13)
        State.units.E3.exhausted = true
        State.units.M8.exhausted = true
        Engagement.update()
        local AV = view("player2")
        -- the live game's move and shot are legal
        assert.is_true(Movement.validate_move("E4", { -0.6, 1.1, 3.5 }).valid)
        assert.is_true(AV.attack_ok_from("E4", "M5", { -0.6, 1.1, 3.5 }, "ranged"))
        local rp = AV.reach_point("E4", "M5")
        assert.is_not_nil(rp.x, AV.json(rp))
        assert.is_true(Movement.validate_move("E4", { rp.x, 1.1, rp.z }).valid)
        assert.is_true(AV.attack_ok_from("E4", "M5", { rp.x, 1.1, rp.z }, "ranged"))
        local plan, why = AV.attack_plan("E4", "M5")
        assert.is_not_nil(plan, tostring(why))
        assert.are.equal("move", plan.via)
        assert.are.equal("ranged", plan.kind)
    end)

    -- fix round: the line pass of AB.attack_spot (a shooter M at the origin, E 8 away, reach 8, speed 6)
    local function spot_board(with_piece)
        fresh(3)
        if with_piece then
            local p = { { 1.0, -0.8 }, { 2.8, -0.8 }, { 2.8, 0.8 }, { 1.0, 0.8 } }
            Terrain.register_terrain({
                guid = "ob",
                card_name = "Astarian Pathways",
                position = { 1.9, 0, 0 },
                footprint = Geometry.make_footprint({ p }, { 1.9, 0 }, 0),
                regions = { { kind = "short", polygon = p } },
                skills = {},
            })
        end
        card_unit("M", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("E", "player2", { 8, 1, 0 }, "Cabra Mauler")
        local AV = view("player1")
        local calls = { line = 0 }
        local real_line = AV.spot_line_points
        AV.spot_line_points = function(...)
            calls.line = calls.line + 1
            return real_line(...)
        end
        local ru = Movement.base_radius_of(State.units.M)
        local re = Movement.base_radius_of(State.units.E)
        local function spot()
            return AV.attack_spot("M", "E", "ranged", 8, 6, 0, 0, 8, 0, ru, re)
        end
        return AV, calls, spot
    end

    it("item 1 (fix round): no line pass when nothing in the lens met an obstacle or a blocked line", function()
        local AV, calls, spot = spot_board(false)
        local _ = AV
        Movement.validate_move = function()
            return { valid = false, reason = "a test refusal" }
        end
        assert.is_nil((spot()))
        assert.are.equal(0, calls.line)
    end)

    it("item 1 (fix round): a lens point refused for line of effect opens the line pass", function()
        local _, calls, spot = spot_board(false)
        -- a tall wall in front of E, past the move: no point of the lens has line of effect to E, none is on terrain
        local p = { { 6.7, -3 }, { 6.9, -3 }, { 6.9, 3 }, { 6.7, 3 } }
        Terrain.register_terrain({
            guid = "wall",
            card_name = "Astarian Pathways",
            position = { 6.8, 0, 0 },
            footprint = Geometry.make_footprint({ p }, { 6.8, 0 }, 0),
            regions = { { kind = "tall", polygon = p } },
            skills = {},
        })
        assert.is_false(AgentView.attack_ok_from("M", "E", { 3, 1.1, 0 }, "ranged"))
        Movement.validate_move = function()
            return { valid = false, reason = "a test refusal" }
        end
        assert.is_nil((spot()))
        assert.are.equal(1, calls.line)
    end)

    it("item 1 (fix round): a point past an earlier cap is still tried by the line pass", function()
        local _, calls, spot = spot_board(true)
        -- the one legal point: a line pass point whose key the first pass gave but never checked (past its cap)
        Movement.validate_move = function(_, dest)
            if string.format("%.1f,%.1f", dest[1], dest[3]) == "3.2,1.5" then
                return { valid = true, path_inches = 3.5 }
            end
            return { valid = false, reason = "a test refusal" }
        end
        local real_ra = Combat.validate_ranged_attack
        Combat.validate_ranged_attack = function()
            return { valid = true }
        end
        local ok, hit = pcall(spot)
        Combat.validate_ranged_attack = real_ra
        assert(ok, tostring(hit))
        assert.are.equal(1, calls.line)
        assert.is_not_nil(hit)
        assert.are.equal("3.2,1.5", string.format("%.1f,%.1f", hit.x, hit.z))
    end)

    it("item 1: a shooter's move and shot is ranked over its charge by kill chance", function()
        fresh(3)
        card_unit("T", "player1", { 0, 1, -7 }, "Primal Totem", 3)
        card_unit("C", "player2", { 0, 1, 5 }, "Citadel Crossbowman")
        Engagement.update()
        local AV = view("player1")
        AV._exp_cache = nil
        AV.code("T")
        AV.code("C")
        local plan, why = AV.attack_plan("C", "T")
        assert.is_not_nil(plan, tostring(why))
        assert.are.equal("move", plan.via)
        assert.are.equal("ranged", plan.kind)
    end)

    it("item 2: move toward a goal no route reaches gives no closer point", function()
        fresh(1)
        local function rect(guid, x0, z0, x1, z1)
            local p = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
            local cx, cz = (x0 + x1) / 2, (z0 + z1) / 2
            Terrain.register_terrain({
                guid = guid,
                card_name = "Astarian Pathways",
                position = { cx, 0, cz },
                footprint = Geometry.make_footprint({ p }, { cx, cz }, 0),
                regions = { { kind = "short", polygon = p } },
                skills = {},
            })
        end
        -- a U of walls open to the north, sealed to the board's sides; the goal south of it
        rect("s", -3, -6, 3, -5)
        rect("w", -3, -6, -2, 1)
        rect("e", 2, -6, 3, 1)
        rect("ww", -15, -6, -3, -5)
        rect("ee", 3, -6, 15, -5)
        card_unit("M", "player1", { 0, 1.1, 4 }, "Thundersteps")
        card_unit("E", "player2", { 12, 1.1, 12 }, "Cabra Mauler")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        local AV = view("player1")
        AV.code("M")
        assert.is_nil(AV.route("M", 0, -10, 0))
        local t = AV.toward("M", 0, -10)
        assert.is_true(t.no_closer, AV.json(t))
        assert.is_nil(t.x)
        assert.are.equal(0, t.moved)
        assert.is_truthy(tostring(t.error):find("no route reaches it from here", 1, true), AV.json(t))
    end)

    -- fix round: the lattice missed the way from the start (a gap narrower than it sees): the route search says "no
    -- path" there only; the search from the straight point finds one
    local function lattice_miss(AV, from_x, from_z)
        local real = AV.route
        local probe = { elsewhere = 0 }
        AV.route = function(uid, tx, tz, stop, opts)
            local u = State.units[uid]
            if uid == "M" and u.position[1] == from_x and u.position[3] == from_z then
                return nil, "no path", true
            end
            probe.elsewhere = probe.elsewhere + 1
            return real(uid, tx, tz, stop, opts)
        end
        return probe
    end

    it("item 2 (fix round): a gap the lattice missed keeps its straight move", function()
        fresh(3)
        card_unit("M", "player1", { 0, 1, 5 }, "Cabra Mauler")
        card_unit("E", "player2", { 12, 1, -12 }, "Boneclaw Raider")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        local AV = view("player1")
        AV.code("M")
        local probe = lattice_miss(AV, 0, 5)
        local t = AV.toward("M", 0, -10)
        assert.is_nil(t.no_closer, AV.json(t))
        assert.is_not_nil(t.x, AV.json(t))
        assert.are.equal(6, t.moved)
        assert.is_true(probe.elsewhere >= 1)
    end)

    it("item 2 (fix round): a straight point at the goal is kept with no second search", function()
        fresh(3)
        card_unit("M", "player1", { 0, 1, 5 }, "Cabra Mauler")
        card_unit("E", "player2", { 12, 1, -12 }, "Boneclaw Raider")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        local AV = view("player1")
        AV.code("M")
        local probe = lattice_miss(AV, 0, 5)
        local t = AV.toward("M", 0, 1)
        assert.is_nil(t.no_closer, AV.json(t))
        assert.is_not_nil(t.x, AV.json(t))
        assert.is_true(t.left <= 0.05, AV.json(t))
        assert.are.equal(0, probe.elsewhere)
    end)

    it("item 2 (fix round): a goal with no legal end point (off the board) keeps the straight estimate", function()
        fresh(3)
        card_unit("M", "player1", { 0, 1, 5 }, "Cabra Mauler")
        card_unit("E", "player2", { 12, 1, -12 }, "Boneclaw Raider")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        local AV = view("player1")
        AV.code("M")
        -- a short search bound (the default one runs into the search limit first): its "no path" is quick
        local real = AV.route
        AV.route = function(uid, tx, tz, stop, opts)
            opts = opts or {}
            opts.bound = opts.bound or 8
            return real(uid, tx, tz, stop, opts)
        end
        local r, why, goal_open = real("M", 0, 60, 0, { bound = 8 })
        assert.is_nil(r)
        assert.are.equal("no path", why)
        assert.is_false(goal_open)
        local t = AV.toward("M", 0, 60)
        assert.is_nil(t.no_closer, AV.json(t))
        assert.is_not_nil(t.x, AV.json(t))
        assert.is_truthy(tostring(t.route):find("straight-line estimate", 1, true), AV.json(t))
    end)

    it("item 3: a move stopped short of its reach does not blame its speed", function()
        fresh(3)
        card_unit("M", "player1", { 0, 1, 5 }, "Cabra Mauler")
        card_unit("E", "player2", { 12, 1, -12 }, "Boneclaw Raider")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        -- the move check refuses every point more than 4" from where the unit stands
        local real = Movement.validate_move
        Movement.validate_move = function(uid, dest, opts)
            local u = State.units[uid]
            if uid == "M" and u.position[1] == 0 and u.position[3] == 5 then
                local d = Movement.to_inches(math.sqrt((dest[1] - 0) ^ 2 + (dest[3] - 5) ^ 2))
                if d > 4.05 then
                    return { valid = false, reason = "a test refusal" }
                end
            end
            return real(uid, dest, opts)
        end
        local AV = view("player1")
        AV.code("M")
        local t = AV.toward("M", 0, -10)
        assert.is_not_nil(t.x, AV.json(t))
        assert.is_true(t.moved < 6 - 0.3, AV.json(t))
        assert.is_falsy(tostring(t.stopped):find("speed", 1, true), AV.json(t))
        assert.are.equal("the farther points along the way are refused by the move check", t.stopped)
    end)

    it("item 3 (fix round): a move stopped short by Hazardous ground says so", function()
        fresh(3)
        -- a Hazardous band across the whole way, 4.5" ahead (no dry way round it)
        local p = { { -40, -0.5 }, { 40, -0.5 }, { 40, 0.5 }, { -40, 0.5 } }
        Terrain.register_terrain({
            guid = "hz",
            card_name = "Noxious Test",
            position = { 0, 0, 0 },
            footprint = Geometry.make_footprint({ p }, { 0, 0 }, 0),
            regions = {},
            skills = { { name = "Hazardous", level = 2 } },
        })
        card_unit("M", "player1", { 0, 1, 5 }, "Cabra Mauler")
        card_unit("E", "player2", { 12, 1, -12 }, "Boneclaw Raider")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        local AV = view("player1")
        AV.code("M")
        local t = AV.toward("M", 0, -10)
        assert.is_not_nil(t.x, AV.json(t))
        assert.is_true(t.moved < 6 - 0.3, AV.json(t))
        assert.are.equal("the farther points along the way cross or end in Hazardous terrain", t.stopped)
    end)

    it("item 4: the straight chord taken over the route drops the route's clauses", function()
        fresh(3)
        card_unit("M", "player1", { 0, 1, 5 }, "Cabra Mauler")
        card_unit("B1", "player1", { -1.7, 1, 0 }, "Cabra Mauler")
        card_unit("B2", "player1", { 1.7, 1, 0 }, "Cabra Mauler")
        State.units.B1.exhausted = true
        State.units.B2.exhausted = true
        card_unit("E", "player2", { 12, 1, -12 }, "Boneclaw Raider")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        local AV = view("player1")
        AV.code("M")
        AV.code("B1")
        AV.code("B2")
        -- the lattice miss live_setup_g1 #35 recorded: from the start only, a detour round B1
        local real = AV.route
        AV.route = function(uid, tx, tz, stop, opts)
            local u = State.units[uid]
            if uid == "M" and u.position[1] == 0 and u.position[3] == 5 and not (opts and opts.exclude) then
                return { len = 17, pts = { { 0, 5 }, { -4, 3 }, { -4, -3 }, { 0, -5 } }, x = 0, z = -5 }
            end
            return real(uid, tx, tz, stop, opts)
        end
        local t = AV.toward("M", 0, -5)
        assert.is_not_nil(t.x, AV.json(t))
        assert.are.equal(6, t.moved)
        assert.is_falsy(tostring(t.stopped):find("way round", 1, true), AV.json(t))
        assert.is_falsy(tostring(t.stopped):find("your own", 1, true), AV.json(t))
        assert.is_nil(t.own_blockers)
        assert.are.equal(t.moved + t.left, t.path_left)
    end)

    it("item 4 (fix round): a chord past the route's own blocker names no own blocker", function()
        fresh(3)
        card_unit("M", "player1", { 0, 1, 5 }, "Cabra Mauler")
        -- an own unit on the straight way, past where this move ends: the route with it passed through is straight
        card_unit("B", "player1", { 0, 1, -4 }, "Cabra Mauler")
        State.units.B.exhausted = true
        card_unit("E", "player2", { 12, 1, -12 }, "Boneclaw Raider")
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        local AV = view("player1")
        AV.code("M")
        AV.code("B")
        -- the lattice miss: from the start only, a long detour (with every model in place)
        local real = AV.route
        AV.route = function(uid, tx, tz, stop, opts)
            local u = State.units[uid]
            if uid == "M" and u.position[1] == 0 and u.position[3] == 5 and not (opts and opts.exclude) then
                return { len = 18, pts = { { 0, 5 }, { -4, 3 }, { -4, -6 }, { 0, -8 } }, x = 0, z = -8 }
            end
            return real(uid, tx, tz, stop, opts)
        end
        -- the route's own blockers, asked as the move would ask them: B is one
        local ob = AV.own_blockers("M", 0, -8, 0, AV.route("M", 0, -8, 0))
        assert.is_not_nil(ob)
        local t = AV.toward("M", 0, -8)
        assert.is_not_nil(t.x, AV.json(t))
        assert.are.equal(6, t.moved)
        assert.is_nil(t.own_blockers, AV.json(t))
        assert.is_falsy(tostring(t.stopped):find("your own", 1, true), AV.json(t))
    end)

    it("item 5: Enforce Balance's discard made with no choice is told in EVENTS", function()
        fresh(3)
        State.players.player1.hand = { "Healing Light" }
        State.players.player2.hand = { "Twin Flames", "Forced March", "Forced March" }
        local AV = view("player2")
        AV.install("player2")
        local def = Spells.DEFINITIONS["Enforce Balance"]
        SpellsSwift.resolve_swift_effect(def, "Enforce Balance", {}, "player1", nil, function() end)
        local d = State.pending_decision
        assert.are.equal("enforce_balance_discard", d and d.type)
        State.resolve_decision({ card_name = "Twin Flames" })
        assert.is_nil(State.pending_decision)
        assert.are.same({ "Forced March" }, State.players.player2.hand)
        local mine = AV.journal_events("player2")
        local line = has(mine, "Forced March")
        assert.is_not_nil(line, table.concat(mine, " | "))
        assert.is_truthy(line:find("no choice", 1, true), line)
        -- the caster sees the discard (the pile is face up), never why it had no choice (the hand is hidden)
        local theirs = AV.journal_events("player1")
        local l2 = has(theirs, "Forced March")
        assert.is_not_nil(l2, table.concat(theirs, " | "))
        assert.is_falsy(l2:find("no choice", 1, true), l2)
        assert.is_falsy(l2:find("left in", 1, true), l2)
        -- and the caster reads the same public wording for the chosen discard (Twin Flames) as for the forced one:
        -- a line told only for a forced discard would say that the hidden hand holds one card name
        local l3 = has(theirs, "Twin Flames")
        assert.is_not_nil(l3, table.concat(theirs, " | "))
        assert.are.equal((l2:gsub("Forced March", "X")), (l3:gsub("Twin Flames", "X")))
    end)

    it("item 5 (fix round): the no-choice wording never ships in the caster's capture", function()
        fresh(3)
        dofile("lua/agent_snapshot.lua")
        State.players.player1.hand = { "Healing Light" }
        State.players.player2.hand = { "Twin Flames", "Forced March", "Forced March" }
        local AV = view("player2")
        AV.install("player2")
        local def = Spells.DEFINITIONS["Enforce Balance"]
        SpellsSwift.resolve_swift_effect(def, "Enforce Balance", {}, "player1", nil, function() end)
        State.resolve_decision({ card_name = "Twin Flames" })
        assert.is_nil(State.pending_decision)
        -- the caster's connector: nothing of the discarding seat's own wording, anywhere in the capture
        local text = AgentSnapshot.capture({ seat = "player1" })
        assert.is_truthy(text:find("Forced March", 1, true))
        assert.is_falsy(text:find("no choice", 1, true))
        assert.is_falsy(text:find("left in your hand", 1, true))
        -- the discarding seat reads it once, and no second line for the same discard
        local mine = AV.journal_events("player2")
        local n_forced, n_twin, n_choice = 0, 0, 0
        for _, s in ipairs(mine) do
            if s:find("discards Forced March", 1, true) then
                n_forced = n_forced + 1
            end
            if s:find("discards Twin Flames", 1, true) then
                n_twin = n_twin + 1
            end
            if s:find("no choice", 1, true) then
                n_choice = n_choice + 1
            end
        end
        local all = table.concat(mine, " | ")
        assert.are.equal(1, n_forced, all)
        assert.are.equal(1, n_twin, all)
        assert.are.equal(1, n_choice, all)
        -- told once
        assert.are.equal(0, #AV.journal_events("player2"))
    end)

    it("item 5: the Enforce Balance prompt does not say 'you choose each card' when one name will be left", function()
        fresh(3)
        State.players.player1.hand = { "Healing Light" }
        State.players.player2.hand = { "Twin Flames", "Forced March", "Forced March" }
        local AV = view("player2")
        local def = Spells.DEFINITIONS["Enforce Balance"]
        SpellsSwift.resolve_swift_effect(def, "Enforce Balance", {}, "player1", nil, function() end)
        local d = State.pending_decision
        local info = AV.CHOICE_INFO.enforce_balance_discard(nil, d, d.context)
        assert.is_falsy(info:find("you choose each card", 1, true), info)
        assert.is_truthy(info:find("no choice", 1, true), info)
        assert.is_truthy(info:find("Twin Flames", 1, true), info)
    end)

    it("item 6: a channel castable as a second channel through Quicken says so on its row", function()
        fresh(2)
        card_unit("T", "player1", { 0, 1, 0 }, "Cabra Mauler", 6)
        card_unit("E", "player2", { 8, 1, 0 }, "Cabra Mauler")
        State.players.player2.discard = { "Boneclaw Raider" }
        State.players.player1.hand = { "Consume Carcass", "Adrenaline Rush" }
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        State.initiative = "player1"
        Engagement.update()
        local AV = view("player1")
        AV.code("T")
        AV.code("E")
        local res = Actions.begin_activation("T")
        assert(res and res.valid, tostring(res and res.reason))
        local act = State.current_activation
        act.channel_played = true
        act.channels_played_by = { player1 = true }
        act.unit_discarded_this_activation = true
        assert.is_true(Spells.can_play_spell("player1", "Consume Carcass").valid)
        Phases._prompt_action()
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type)
        AV.rows({ pk = "player1", decision = d, kind = "decision" }, "local")
        local row = nil
        for _, o in ipairs(AV.cur and AV.cur.full or {}) do
            if o.kind == "spell" and o.card == "Consume Carcass" then
                row = o
            end
        end
        assert.is_not_nil(row)
        local text = tostring(row.text)
        assert.is_truthy(text:find("second channel", 1, true), text)
        assert.is_truthy(text:find(Spells.QUICKEN_REASON.unit_entered_discard, 1, true), text)
    end)

    it("item 7: a heal is told in EVENTS", function()
        fresh(3)
        card_unit("M", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("E", "player2", { 6, 1, 0 }, "Boneclaw Raider")
        local AV = view("player1")
        AV.install("player1")
        Combat.apply_damage("M", 4, { source = "attack", source_unit_id = "E" })
        Combat.recover_health("M", 3, { source = "spell" })
        Combat.recover_health("M", 1, { source = "skill", skill_name = "Heal", source_unit_id = "M" })
        local ev = AV.journal_events("player1")
        local all = table.concat(ev, " | ")
        assert.is_truthy(all:find("8 -> 11 hp (healed 3", 1, true), all)
        assert.is_truthy(all:find("11 -> 12 hp (healed 1, Heal)", 1, true), all)
    end)

    it("item 8: an attack row on an Andravon target names the discard and Divine Retribution", function()
        fresh(2)
        card_unit("T", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("E", "player2", { 1.3, 1, 0 }, "Knight of Astaris")
        State._legacy_effects = { player2 = { "Andravon" } }
        State.players.player2.hand = { "Shatter", "Shatter", "Shatter" }
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        State.initiative = "player1"
        Engagement.update()
        local AV = view("player1")
        AV.code("T")
        AV.code("E")
        local res = Actions.begin_activation("T")
        assert(res and res.valid, tostring(res and res.reason))
        Phases._prompt_action()
        local d = State.pending_decision
        AV.rows({ pk = "player1", decision = d, kind = "decision" }, "local")
        local row = nil
        for _, o in ipairs(AV.cur and AV.cur.full or {}) do
            if o.kind == "attack" then
                row = o
            end
        end
        assert.is_not_nil(row)
        local text = tostring(row.text)
        assert.is_truthy(text:find("Andravon's Protection", 1, true), text)
        assert.is_truthy(text:find("hand 3", 1, true), text)
        assert.is_truthy(text:find("up to 3", 1, true), text)
        assert.is_truthy(text:find("Divine Retribution", 1, true), text)
        assert.is_truthy(text:find("attack back", 1, true), text)
    end)

    it("item 8 (fix round): no Andravon legacy or an empty hand: the modifier list is not built", function()
        fresh(2)
        card_unit("T", "player1", { 0, 1, 0 }, "Boneclaw Raider")
        card_unit("E", "player2", { 1.3, 1, 0 }, "Knight of Astaris")
        local AV = view("player1")
        local n = 0
        local real = AV.damage_mods
        AV.damage_mods = function(...)
            n = n + 1
            return real(...)
        end
        State.players.player2.hand = { "Shatter" }
        assert.is_nil(AV.andravon_note("E", "T"))
        State._legacy_effects = { player2 = { "Andravon" } }
        State.players.player2.hand = {}
        assert.is_nil(AV.andravon_note("E", "T"))
        assert.are.equal(0, n)
        State.players.player2.hand = { "Shatter" }
        assert.is_not_nil(AV.andravon_note("E", "T"))
        assert.are.equal(1, n)
    end)

    for _, ms in ipairs({ { 45, 35 }, { 41, 34 } }) do
        it("item 9: ONE DEFEAT counts the seat's own -10 (me " .. ms[1] .. ", enemy " .. ms[2] .. ")", function()
            fresh(3)
            for _, pk in ipairs({ "player1", "player2" }) do
                State.players[pk].deck = {
                    "Cabra Mauler",
                    "Cabra Mauler",
                    "Cabra Mauler",
                    "Cabra Mauler",
                    "Cabra Mauler",
                    "Cabra Mauler",
                }
            end
            card_unit("C", "player1", { 0, 1, 0 }, "Bloodfrenzy Berserker", 2)
            State.units.C.attachments = { "Veilpiercer" }
            card_unit("E", "player2", { 1.6, 1, 0 }, "Cabra Mauler")
            State.players.player1.mastery = ms[1]
            State.players.player2.mastery = ms[2]
            Engagement.update()
            local AV = view("player1")
            AV.code("C")
            AV.code("E")
            local ids = {}
            for uid in pairs(State.units) do
                ids[#ids + 1] = uid
            end
            table.sort(ids)
            local rc = AV.race("player1", ids, {})
            assert.is_not_nil(rc.me.one_defeat, AV.json(rc.opp.defeats))
            local text = rc.me.one_defeat.text
            assert.is_truthy(text:find("with your own -10", 1, true), text)
            assert.is_truthy(text:find(AV.code("C"), 1, true), text)
            assert.is_truthy(text:find("TAKES THE ENEMY TO 40", 1, true), text)
        end)
    end
end)
