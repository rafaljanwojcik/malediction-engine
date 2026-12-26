-- S292 (the 72-game ring, area B: movement helpers; faults72/verify/B.md), the halves in lua/agent_view.lua.
-- Every fixture unit is a REAL CARD_DB row; the trail each case comes from is cited.

-- (the harness is shared with the S287 view spec; not every helper is used here)
-- luacheck: no unused
local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S292_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6
local GREED = "Tragedy of Greed" -- a Spirit
local GRIZA = "Griza, Lingering Wound" -- Spirit Master

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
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
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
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
local PENITENT = "Revalis Penitent" -- Bestow Regeneration 2
local POLINORE = "Polinore, Prime Archivist" -- an enemy Seeker (cost 10)

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function info_of(AV, d, pk)
    local s = AV.prompt_info({ pk = pk or "player1", kind = "decision", decision = d }, d, d.context or {}, {})
    return type(s) == "table" and table.concat(s, " | ") or tostring(s or "")
end

local function labels(opts)
    local t = {}
    for _, o in ipairs(opts or {}) do
        t[#t + 1] = tostring(o.label)
    end
    return table.concat(t, " | ")
end

local LANCER = "Warden's Lancer" -- SPD 8

local function opts_of(AV, d, pk)
    return AV.options({ pk = pk or "player1", kind = "decision", decision = d }) or {}
end

describe("S292 B12: a listed deploy point that boxes the placed unit itself in says so", function()
    before_each(fresh)
    after_each(teardown)

    local function deploy()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        return { type = "deploy_place", player_key = "player1", context = {} }
    end

    -- 017_p2 #28: Ambush points with no closes-in note; Sestinar never moved all game
    it("B12a. the placed unit with no legal move from the point: the row says it", function()
        local d = deploy()
        local AV = view("player1")
        AV.can_leave = function(uid)
            return uid ~= "__ab_deploy_probe"
        end
        local n = 0
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" then
                n = n + 1
                assert.truthy(
                    tostring(o.text):find("the placed unit itself would have no legal move", 1, true),
                    o.label
                )
                assert.is_true(o.closes_self, o.label)
            end
        end
        assert.is_true(n > 0, "PRECONDITION: place rows")
        assert.is_nil(State.units.__ab_deploy_probe)
    end)

    it("B12b. control: a point it can leave says nothing of it", function()
        local d = deploy()
        local AV = view("player1")
        local n = 0
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" then
                n = n + 1
                assert.is_nil(tostring(o.text):find("placed unit itself", 1, true), tostring(o.text))
            end
        end
        assert.is_true(n > 0, "PRECONDITION: place rows")
    end)
end)

describe("S292 B11: the Hazardous check reads the real base radius", function()
    before_each(fresh)
    after_each(teardown)

    -- 108_p1 #43: a placement flagged nothing, then "on activation: Hazardous 3" for a base wider than 0.75"
    it("B11. check_place and the listed rows pass the staged unit's own radius", function()
        State.round = 1
        State.current_phase = "deploy"
        State.units = {}
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        local AV = view("player1")
        AV.place_radius = function()
            return 1.25
        end
        local radii = {}
        stub(Bot, "hazard_at", function(p, r)
            radii[#radii + 1] = r
            return (r or 0) > 1 and 3 or 0
        end)
        local res = AV.query({ op = "check_place", target = { -12, 12 } })
        assert.are.equal(3, res.hazard, AV.json(res))
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local any = false
        for _, o in ipairs(opts_of(AV, d)) do
            if o.kind == "place" then
                any = true
                assert.truthy(o.label:find("[in Hazardous 3]", 1, true), o.label)
            end
        end
        assert.is_true(any, "PRECONDITION: place rows")
        for _, r in ipairs(radii) do
            assert.are_not.equal(0.75, r)
        end
    end)
end)

describe("S292 B14: a closed-in check samples the whole SPD", function()
    before_each(fresh)
    after_each(teardown)

    -- 075_p2: "closed in: no legal move found of its SPD 6.0" for an SPD 8 Lancer whose only way out was longer
    it("B14a. an SPD 8 unit whose only legal moves are longer than 7 inches is not closed in", function()
        card_unit("L", "player1", { 0, 1, 0 }, LANCER)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        assert.are.equal(8, tonumber(Combat.effective_stat("L", "spd")), "PRECONDITION: SPD 8")
        AV.vm = function(uid, dest)
            local d = math.sqrt(dest[1] ^ 2 + dest[3] ^ 2)
            return { valid = d > 7 }
        end
        assert.is_true(AV.can_leave("L"))
        assert.is_nil(AV.route_out("L"))
    end)

    it("B14b. an exit only at 6 inches is still found (the 6-inch ring stays asked)", function()
        card_unit("L", "player1", { 0, 1, 0 }, LANCER)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        AV.vm = function(uid, dest)
            local d = math.sqrt(dest[1] ^ 2 + dest[3] ^ 2)
            return { valid = math.abs(d - 6) < 0.01 }
        end
        assert.is_true(AV.can_leave("L"))
        assert.is_nil(AV.route_out("L"))
    end)

    it("B14c. control: no legal move at all reads closed in, its SPD 8 named", function()
        card_unit("L", "player1", { 0, 1, 0 }, LANCER)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        AV.vm = function()
            return { valid = false }
        end
        assert.is_false(AV.can_leave("L"))
        local ro = AV.route_out("L")
        assert.truthy(ro and ro:find('its SPD 8.0"', 1, true), tostring(ro))
    end)
end)

describe("S292 B1: move toward a husk", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        State.husks = { husk_1 = { position = { 0, 1, 9.37 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, -14 }, MASHR)
        activate("m")
        return view("player1")
    end

    -- 097_p2 #58: "it ends in claim range" from a 1.02" landing rounded to 1.0
    it("B1c. claim_rim is the landing's unrounded rim to rim distance", function()
        local AV = board()
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        assert.truthy(res.x, AV.json(res))
        local okh, hr = pcall(Endgame.husk_radius, State.husks.husk_1)
        hr = (okh and tonumber(hr)) or 0.4
        local want =
            math.max(0, math.sqrt(res.x ^ 2 + (res.z - 9.37) ^ 2) - Movement.base_radius_of(State.units.m) - hr)
        assert.is_true(math.abs(res.claim_rim - want) < 1e-6, tostring(res.claim_rim) .. " vs " .. tostring(want))
    end)

    -- 031_p2 #48 / 098_p2: the husks line's plan took another way; the warning came after both moves were spent
    it("B1a. a plan that starts elsewhere is sent back as plan_first (its exact first move)", function()
        local AV = board()
        AV.husk_reach = function()
            return {
                could = true,
                via = { moves = 2, first = { x = -4.1, z = 3 }, first_exact = { x = -4.123, z = 3.004 } },
            }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        assert.truthy(res.x, AV.json(res))
        assert.are.same({ x = -4.123, z = 3.004, moves = 2 }, res.plan_first)
    end)

    it("B1a control. the same first move: no plan_first", function()
        local AV = board()
        local res0 = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        AV.husk_reach = function()
            return { could = true, via = { moves = 2, first = { x = AV._l.r1(res0.x), z = AV._l.r1(res0.z) } } }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        assert.is_nil(res.plan_first, AV.json(res))
    end)

    it("B1a one move. a one-move plan that reaches claim range where this landing does not", function()
        local AV = board()
        AV.toward = function()
            return { x = 0, z = 3, moved = 3, left = 5 }
        end
        AV.husk_reach = function()
            return { could = true, via = { moves = 1, first = { x = 0, z = 7.6 }, first_exact = { x = 0, z = 7.62 } } }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "husk_1" })
        assert.are.same({ x = 0, z = 7.62, moves = 1 }, res.plan_first)
    end)
end)

describe("S292 B6: a move-toward label says where the landing ends against the goal", function()
    before_each(fresh)
    after_each(teardown)

    -- 085_p2: "(1.2\" left)" was 0.8" short of claim range
    it("B6. husk: in claim range / short of it; unit: rim to rim", function()
        State.husks = { husk_1 = { position = { 0, 1, 10 }, active = true } }
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 6, 1, 0 }, MASHR)
        local AV = view("player1")
        local rm = Movement.base_radius_of(State.units.m)
        local okh, hr = pcall(Endgame.husk_radius, State.husks.husk_1)
        hr = (okh and tonumber(hr)) or 0.4
        -- a landing 0.9" rim to rim from the husk
        local z1 = 10 - hr - rm - 0.9
        assert.truthy(
            AV.goal_left_words("m", 0, z1, "husk_1", 1):find('(ends in claim range: 0.9" rim to rim)', 1, true)
        )
        local z2 = 10 - hr - rm - 1.8
        assert.truthy(AV.goal_left_words("m", 0, z2, "husk_1", 1):find('(ends 0.8" short of claim range)', 1, true))
        local re = Movement.base_radius_of(State.units.e)
        local x3 = 6 - re - rm - 1.1
        assert.truthy(
            AV.goal_left_words("m", x3, 0, "e", 1):find('(ends 1.1" from ' .. AV.code("e") .. ", rim to rim)", 1, true)
        )
        assert.are.equal(' (2.5" left)', AV.goal_left_words("m", 0, 0, nil, 2.5))
    end)
end)

describe("S292 B7b / B9: the second leg of a two-move reach is a 0.1-inch point both checks accept", function()
    before_each(fresh)
    after_each(teardown)

    -- 086_p1 #97 ("exceeds speed") and 099_p1 #138 ("not a legal attack now") after a rounded second leg
    it("B9. a melee point at the edge of reach whose plain rounding leaves reach: a neighbour that attacks", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 4, 1, 0 }, MASHR)
        local AV = view("player1")
        local rm, re = Movement.base_radius_of(State.units.m), Movement.base_radius_of(State.units.e)
        local okr, r = pcall(Bot._PP.reach, "m")
        local reach = okr and r.melee or 1
        local found = nil
        for k = 0, 359 do
            local a = math.rad(k + 0.37)
            local ring = rm + re + reach - 0.02
            local px, pz = 4 + math.cos(a) * ring, math.sin(a) * ring
            if
                px < 3.6
                and AV.attack_ok_from("m", "e", { px, 1.1, pz }, "melee")
                and not AV.attack_ok_from("m", "e", { AV._l.r1(px), 1.1, AV._l.r1(pz) }, "melee")
            then
                found = { px, pz }
                break
            end
        end
        assert.truthy(found, "PRECONDITION: an exact point whose rounding leaves melee reach")
        local sx, sz = AV.rounded_attack_leg("m", "e", "melee", found[1], found[2])
        assert.truthy(sx, "a neighbour on the 0.1-inch grid")
        assert.is_true(AV.attack_ok_from("m", "e", { sx, 1.1, sz }, "melee"))
        assert.are.equal(sx, AV._l.r1(sx))
        assert.are.equal(sz, AV._l.r1(sz))
        assert.is_true(math.abs(sx - found[1]) <= 0.16 and math.abs(sz - found[2]) <= 0.16)
    end)
end)

describe("S292 B8: no attack spot says why", function()
    before_each(fresh)
    after_each(teardown)

    -- 049_p1: 7.1" from E5, one move 6" + melee 1" = 7" (correct, unexplained)
    it("B8. too far: the distance against one move plus the reach", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        local rp = AV.reach_point("m", "e")
        assert.truthy(rp.error, AV.json(rp))
        -- S320 (triage8 M3): hundredths and the comparison
        assert.truthy(rp.error:find("rim to rim, more than one move (SPD", 1, true), rp.error)
        assert.truthy(rp.error:find("melee attack on " .. AV.code("e"), 1, true), rp.error)
    end)
end)

describe("S292 B16: the staged-unit hint names a near form only when a unit can anchor", function()
    before_each(fresh)
    after_each(teardown)

    local function info(AV, d)
        local item = { pk = "player1", kind = "decision", decision = d }
        local res = AV._l.describe(item)
        return tostring(res and res.info)
    end

    -- 017_p2 #29: R1, "Name the unit to place another: 'place Vorendal, the Dreadheart near M1'"
    it("B16. round 1: 'place <unit> X,Z'; round 2 with an anchor: 'near <code>'", function()
        State.current_phase = "deploy"
        State.deployment_zone = { player1 = 1, player2 = 3 }
        State.round = 1
        State.units = {}
        State.deploy_state = { staged = { player1 = { { card_name = MASHR }, { card_name = GREED } } } }
        local AV = view("player1")
        local d = { type = "deploy_place", player_key = "player1", context = {} }
        local s = info(AV, d)
        assert.truthy(s:find("Name the unit to place another", 1, true), s)
        assert.truthy(s:find(" X,Z', or pick", 1, true), s)
        assert.is_nil(s:find(" near M1'", 1, true), s)
        State.round = 2
        card_unit("a", "player1", { -13, 1, 13 }, MASHR)
        local AV2 = view("player1")
        local s2 = info(AV2, d)
        assert.truthy(s2:find(" near " .. AV2.code("a") .. "', or pick", 1, true), s2)
    end)
end)

describe("S292 B2: an enemy goal with no route to base contact", function()
    before_each(fresh)
    after_each(teardown)

    -- 023_p1 #84: "no route reaches it from here" for E5 (its contact ring taken) while E6 was reachable
    it("B2. a landing at its melee reach ring is offered", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        activate("m")
        local AV = view("player1")
        local stops = {}
        AV.toward = function(uid, tx, tz, max, stop)
            stops[#stops + 1] = stop
            if #stops == 1 then
                return { no_closer = true, error = "no route reaches it from here", moved = 0 }
            end
            return { x = 0, z = 3.5, moved = 3.5, left = 0 }
        end
        local res = AV.query({ op = "toward", unit = "m", target = "e" })
        assert.are.equal(2, #stops)
        assert.is_true(stops[2] > stops[1], "the second ring is wider")
        assert.are.equal(3.5, res.z, AV.json(res))
        assert.truthy(tostring(res.stopped):find("no route to base contact", 1, true), AV.json(res))
    end)
end)
