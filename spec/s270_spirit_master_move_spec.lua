-- S270: Spirit Master after a move (lua/agent_view.lua AB._attack_plan, AB.spirit_master_move_plan).
--
-- Griza, Lingering Wound's Spirit Master (SKILL_DB: "Another Spirit ally within 6 inches performs a melee attack
-- using this unit's ACC, POW, and abilities instead of its own", 1 AP; APSkills.spirit_proxy_ok: Movement.is_within,
-- rim to rim WITH line of effect; APSkills.spirit_master_pair_check: the Spirit's melee check under the master's
-- view) was planned only from where the master stands. A master out of 6" of a Spirit in melee with the target had no
-- plan, so `kill-plan` left it out (two pilots: "ignores Spirit Master"). Since S270: a move (1 AP; none with a free
-- move) to a spot the engine's move check accepts and from where the pair test passes, then Spirit Master with the AP
-- left.
--
--   R  the recorded position: strat_pol_s1 agent_trail.jsonl line 63 (`kill-plan E5`, R3): Disgraced Kinship
--      charges E5 (step 1); Griza, 2.2" from it now, is out of 6" of its landing -- before S270 "cannot attack it".
--   U  the plan on a bare board: legal by the engine's own checks at the spot; none with no AP for both; none out of
--      a move; a Spirit already in reach keeps the no-move plan.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S270_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local GRIZA = "Griza, Lingering Wound" -- Spirit Master, SPD 8
local GREED = "Tragedy of Greed" -- a Spirit
local KINSHIP = "Disgraced Kinship" -- Fallen; a Spirit only through Umberland Lantern (unit.spirit_type)
local CUSTODIAN = "Brighthold Custodian"
local RAIDER = "Boneclaw Raider"
local BAHIG = "Spellbound Bahig'udjin"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, x, z, card_name, health)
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
        position = { x, 1, z },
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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert(ok, "fixture: equip " .. item .. ": " .. tostring(why))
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
    State.initiative = "player2"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 3
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    Legacies._last_wail_active = false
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
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

---A tall terrain obstacle (an octagon round (cx, cz), radius r): the recorded board's "tall @(x,z) rR" obstacles.
local function tall(guid, cx, cz, r)
    local poly = {}
    for k = 0, 7 do
        local a = k * math.pi / 4
        poly[#poly + 1] = { cx + r * math.cos(a), cz + r * math.sin(a) }
    end
    Terrain.register_terrain({
        guid = guid,
        card_name = "S270 tall " .. guid,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

---strat_pol_s1 agent_trail.jsonl line 63 (`kill-plan E5`), round 3, player1 to activate, nobody active: the units at
---the positions the trail's replies (and decisions.jsonl) give, the husks, and the centre piece's two tall obstacles
---(Astarian Pathways @(-2,0): tall @(0.8,0.1) r1.8, tall @(-4.8,0.2) r1.7; its Boosting skill left off). M2's two
---items as recorded; the other units' items left off (none is a Spirit flag or a move effect).
local function board_s1_63()
    tall("t1", 0.8, 0.1, 1.8)
    tall("t2", -4.8, 0.2, 1.7)
    for id, p in pairs({ husk_1 = { -1, 2 }, husk_2 = { -6, 14 }, husk_3 = { 9, -12 }, husk_4 = { -12, -1 } }) do
        State.husks[id] = { husk_id = id, position = { p[1], 1, p[2] }, active = true }
    end
    card_unit("m1", "player1", -4.471, 8.969, GREED)
    card_unit("m2", "player1", -2.727, 3.723, KINSHIP, 8)
    -- line 62: "equip Umberland Lantern (3) on M2 (Disgraced Kinship)" (its STATS: Helm of Wrath, Umberland Lantern;
    -- "Fallen, Spirit")
    equip("m2", "Helm of Wrath")
    equip("m2", "Umberland Lantern")
    card_unit("m3", "player1", -8.0, 9.0, KINSHIP, 14)
    card_unit("m4", "player1", -4.214, 5.214, CUSTODIAN, 7)
    card_unit("m5", "player1", -2.572, 5.895, GRIZA)
    card_unit("e1", "player2", 5.764, -13.784, "Polinore, Prime Archivist")
    card_unit("e2", "player2", 5.569, -8.081, "Momentum Weaver")
    card_unit("e3", "player2", 2.789, -7.668, BAHIG)
    card_unit("e4", "player2", 4.944, -12.095, BAHIG)
    card_unit("e5", "player2", 0.721, -3.951, BAHIG)
    card_unit("e6", "player2", 3.305, -3.077, "Akhenzan Shieldmage")
    State.units.e6.exhausted = true
    Engagement.update()
end

local function step_of(kp, code)
    for i, s in ipairs(kp.plan or {}) do
        if s.unit == code then
            return s, i
        end
    end
    return nil
end

---The engine's own answer for a Spirit Master step `s` of master `m` through `pid` on `t`: the move to the step's
---spot is legal, and from there the pair test passes. Put back after.
local function engine_accepts(m, pid, t, x, z)
    local u = State.units[m]
    local old = u.position
    local mv = Movement.validate_move(m, { x, old[2] or 1, z })
    u.position = { x, old[2] or 1, z }
    local within = APSkills.spirit_proxy_ok(m, pid)
    local pair = APSkills.spirit_master_pair_check(m, pid, t)
    u.position = old
    return mv and mv.valid, within, pair and pair.valid
end

-- =========================================================================
describe("S270 R: the recorded position (strat_pol_s1 line 63, kill-plan E5)", function()
    before_each(fresh)
    after_each(teardown)

    it("R1. Griza's Spirit Master through the Kinship that charges first is a step: a move, then 1 attack", function()
        board_s1_63()
        local AV = view("player1")
        local t0 = os.clock()
        local kp = AV.kill_plan("e5")
        local dt = os.clock() - t0
        print(string.format("\n[S270 R1] kill_plan on the recorded board: %.3f s", dt))
        local txt = tostring(kp.text)
        local first = (kp.plan or {})[1]
        assert(
            first and first.unit == AV.code("m2") and first.via == "charge",
            "PRECONDITION: the Kinship charges first\n" .. txt
        )
        local s = step_of(kp, AV.code("m5"))
        assert(s, "Griza's step is missing:\n" .. txt)
        assert.are.equal("Spirit Master", s.skill)
        assert.are.equal(AV.code("m2"), s.through)
        assert.are.equal("move", s.via)
        assert.are.equal(1, s.attacks, "2 AP: the move 1, Spirit Master 1")
        assert.is_table(s.after, "it needs step 1's Kinship at its landing first")
        assert.are.equal(AV.code("m2"), s.after[1])
        -- the engine's own checks with the Kinship at its landing
        local m2 = State.units.m2
        local old = m2.position
        m2.position = { first.x, old[2], first.z }
        Engagement.update()
        local mv, within, pair = engine_accepts("m5", "m2", "e5", s.x, s.z)
        m2.position = old
        Engagement.update()
        assert.is_true(mv, "the move check accepts the spot")
        assert.is_true(within, 'within 6" of the Kinship with line of effect there')
        assert.is_true(pair, "the pair test passes")
        -- the step's line says what it does; never the master's own attack refusal at the spot
        local line = nil
        for l in txt:gmatch("[^\n]+") do
            if l:find("^  %d+%. " .. AV.code("m5")) then
                line = l
            end
        end
        assert.truthy(line, txt)
        assert.truthy(line:find("then Spirit Master through " .. AV.code("m2"), 1, true), line)
        assert.truthy(line:find("a move to (", 1, true), line)
        assert.truthy(line:find("the move 1 AP", 1, true), line)
        assert.truthy(line:find("ONLY AFTER step 1", 1, true), line)
        -- on the board as it stands now (the Kinship not yet at its landing) the refusal is the Spirit's melee, never
        -- Griza's own attack from the spot
        assert.truthy(line:find("on the board as it stands now: " .. AV.code("m2") .. "'s melee on", 1, true), line)
        assert.falsy(line:find("now: target out of melee range", 1, true), line)
    end)

    it("R2. timing: the view build and the kill plan on the recorded board (printed, bounded)", function()
        board_s1_63()
        local AV = view("player1")
        AV._rc = {}
        AV.view(nil, true)
        local tv, tk = 0, 0
        for _ = 1, 3 do
            local t1 = os.clock()
            AV._rc = {}
            AV.view(nil, true)
            local t2 = os.clock()
            AV._rc = {}
            AV.kill_plan("e5")
            tv, tk = tv + (t2 - t1), tk + (os.clock() - t2)
        end
        print(string.format("\n[S270 R2] mean of 3: view build %.3f s, kill_plan %.3f s", tv / 3, tk / 3))
        assert.is_true(tk / 3 < 2.0, "kill_plan under 2 s")
    end)
end)

-- =========================================================================
describe("S270 U: the move-then-Spirit-Master plan on a bare board", function()
    before_each(fresh)
    after_each(teardown)

    -- the Spirit in melee with the enemy; Griza 12" off on the far side (her own attack: no reach this activation)
    local function bare(gx)
        card_unit("g", "player1", gx, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
    end

    it("U1. not active (2 AP): a move to a legal spot, then ONE Spirit Master attack through the Spirit", function()
        bare(-12)
        assert.is_true(APSkills.spirit_master_pair_check("g", "s", "e").valid, "PRECONDITION: the Spirit can melee it")
        assert.is_false(APSkills.spirit_proxy_ok("g", "s"), 'PRECONDITION: Griza is out of 6" now')
        local AV = view("player1")
        assert.is_nil(AV._own_attack_plan("g", "e"), "PRECONDITION: no attack of her own this activation")
        local p = AV._attack_plan("g", "e")
        assert.is_table(p, "Spirit Master after a move")
        assert.are.equal("Spirit Master", p.skill)
        assert.are.equal("move", p.via)
        assert.are.equal(AV.code("s"), p.through)
        assert.are.equal(1, p.n)
        local mv, within, pair = engine_accepts("g", "s", "e", p.x, p.z)
        assert.is_true(mv)
        assert.is_true(within)
        assert.is_true(pair)
        assert.are.same({ -12, 1, 0 }, State.units.g.position, "the probe put her back")
        assert.truthy(AV.plan_tag(p, "e"):find("Spirit Master through " .. AV.code("s"), 1, true))
    end)

    it("U2. active with 1 AP left and no free move: no AP for both, no plan", function()
        bare(-12)
        activate("g")
        State.current_activation.ap_remaining = 1
        stub(Actions, "has_free_move", function()
            return false
        end)
        local AV = view("player1")
        assert.is_nil(AV._attack_plan("g", "e"))
    end)

    it("U3. active with 1 AP left and the free move: the move is free, one Spirit Master attack", function()
        bare(-12)
        activate("g")
        State.current_activation.ap_remaining = 1
        stub(Actions, "has_free_move", function()
            return true
        end)
        local AV = view("player1")
        local p = AV._attack_plan("g", "e")
        assert.is_table(p)
        assert.are.equal("Spirit Master", p.skill)
        assert.are.equal("move", p.via)
        assert.are.equal(1, p.n)
    end)

    it("U4. out of a move's reach of 6\" of the Spirit: no plan", function()
        card_unit("g", "player1", -14.5, -14.5, GRIZA)
        card_unit("s", "player1", 13, 13, GREED)
        card_unit("e", "player2", 14.6, 13, RAIDER)
        Engagement.update()
        local AV = view("player1")
        assert.is_nil(AV._attack_plan("g", "e"))
    end)

    it('U5. a Spirit already within 6": the plan from where she stands (no move)', function()
        bare(-4)
        assert.is_true(APSkills.spirit_proxy_ok("g", "s"), "PRECONDITION")
        local AV = view("player1")
        local p = AV._attack_plan("g", "e")
        assert.are.equal("Spirit Master", p.skill)
        assert.are.equal("now", p.via)
        assert.are.equal(2, p.n)
    end)

    it("U6. the spot is the one the engine's own 6\" test accepts, not the view's cheap ring filter", function()
        bare(-12)
        -- the engine's test refusing what the view's prefilter lets through (a base radius or a line the prefilter
        -- reads otherwise): here every spot north of z = -1
        local real = APSkills.spirit_proxy_ok
        stub(APSkills, "spirit_proxy_ok", function(m, pid)
            local u = State.units[m]
            local z = u.position[3] or u.position.z
            return real(m, pid) and z < -1
        end)
        local AV = view("player1")
        local p = AV._attack_plan("g", "e")
        assert.is_table(p)
        assert.are.equal("move", p.via)
        assert.is_true(p.z < -1, "a spot the engine's test accepts: z " .. tostring(p.z))
        local mv, within, pair = engine_accepts("g", "s", "e", p.x, p.z)
        assert.is_true(mv)
        assert.is_true(within)
        assert.is_true(pair)
    end)
end)

-- =========================================================================
describe("S270 P: me.spirit_master (a proxy skill's Spirits, for the connector's hint)", function()
    before_each(fresh)
    after_each(teardown)

    local function rows(AV)
        local v = AV.view(nil, true)
        return v.me.spirit_master
    end

    local function row_of(list, code)
        for _, r in ipairs(list or {}) do
            if r.spirit == code then
                return r
            end
        end
        return nil
    end

    it('P1. within 6" with line of effect: within, loe, the rim', function()
        card_unit("g", "player1", -3.5, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        assert.is_true(APSkills.spirit_proxy_ok("g", "s"), "PRECONDITION")
        local AV = view("player1")
        local r = row_of(rows(AV), AV.code("s"))
        assert.is_table(r)
        assert.is_true(r.within)
        assert.is_true(r.loe)
        assert.is_true(r.one_move)
        assert.is_number(r.rim)
        assert.is_true(r.rim <= 6)
        assert.are.equal(AV.code("g"), r.master)
    end)

    it('P2. out of 6" but one move brings her in: within false, one_move true', function()
        card_unit("g", "player1", -12, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        assert.is_false(APSkills.spirit_proxy_ok("g", "s"), "PRECONDITION")
        local AV = view("player1")
        local r = row_of(rows(AV), AV.code("s"))
        assert.is_table(r)
        assert.is_false(r.within)
        assert.is_true(r.one_move)
        assert.is_true(r.rim > 6)
    end)

    it("P3. too far for one move: one_move false", function()
        card_unit("g", "player1", -24, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        local AV = view("player1")
        local r = row_of(rows(AV), AV.code("s"))
        assert.is_table(r)
        assert.is_false(r.within)
        assert.is_false(r.one_move)
    end)

    it("P4. a Spirit with no enemy in melee reach: no row; a master already exhausted: none at all", function()
        card_unit("g", "player1", -3.5, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 14, 0, RAIDER)
        Engagement.update()
        local AV = view("player1")
        assert.is_nil(row_of(rows(AV), AV.code("s")))
        State.units.e.position = { 1.6, 1, 0 }
        State.units.g.exhausted = true
        Engagement.update()
        AV._rc = {}
        assert.is_nil(rows(AV))
    end)

    it("P5. a seat with no Spirit Master unit sends nothing", function()
        card_unit("r", "player1", -3.5, 0, RAIDER)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        local AV = view("player1")
        assert.is_nil(rows(AV))
    end)

    it("P6. timing on the recorded board (printed)", function()
        board_s1_63()
        local AV = view("player1")
        AV._rc = {}
        AV.view(nil, true)
        local tv = 0
        for _ = 1, 3 do
            local t1 = os.clock()
            AV._rc = {}
            local v = AV.view(nil, true)
            tv = tv + (os.clock() - t1)
            assert.is_table(v.me.spirit_master, "PRECONDITION: Griza and her Spirits")
        end
        print(string.format("\n[S270 P6] mean of 3: view build %.3f s", tv / 3))
    end)
end)

-- =========================================================================
describe("S270 fix round: the proxy rows' gates", function()
    before_each(fresh)
    after_each(teardown)

    local function rows(AV)
        return AV.view(nil, true).me.spirit_master
    end

    local function row_of(list, code)
        for _, r in ipairs(list or {}) do
            if r.spirit == code then
                return r
            end
        end
        return nil
    end

    it("PG1. outside the action phase: not sent", function()
        card_unit("g", "player1", -3.5, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        local AV = view("player1")
        assert.is_table(rows(AV), "PRECONDITION: sent in the action phase")
        State.current_phase = "deploy"
        AV._rc = {}
        assert.is_nil(rows(AV))
    end)

    it("PG2. the active master with 1 AP: a move would leave none, so one_move is false", function()
        card_unit("g", "player1", -12, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        activate("g")
        State.current_activation.ap_remaining = 2
        local AV = view("player1")
        assert.is_true(row_of(rows(AV), AV.code("s")).one_move, "PRECONDITION: with 2 AP it can")
        State.current_activation.ap_remaining = 1
        AV._rc = {}
        local r = row_of(rows(AV), AV.code("s"))
        assert.is_table(r)
        assert.is_false(r.one_move)
    end)

    it("PG3. a tall piece between them: loe false, within false", function()
        tall("tw", -1.75, 0, 0.6)
        card_unit("g", "player1", -3.5, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        assert.is_false(Movement.units_in_loe("g", "s"), "PRECONDITION: no line of effect")
        local AV = view("player1")
        local r = row_of(rows(AV), AV.code("s"))
        assert.is_table(r)
        assert.is_false(r.loe)
        assert.is_false(r.within)
    end)

    it("PG4. a Spirit waiting on its Last Wail is not a proxy", function()
        card_unit("g", "player1", -3.5, 0, GRIZA)
        card_unit("s", "player1", 0, 0, GREED)
        card_unit("e", "player2", 1.6, 0, RAIDER)
        Engagement.update()
        local AV = view("player1")
        assert.is_table(row_of(rows(AV), AV.code("s")), "PRECONDITION: listed")
        State.pending_decision = { type = "last_wail", player_key = "player1", context = { unit_id = "s" } }
        AV._rc = {}
        assert.is_nil(row_of(rows(AV), AV.code("s")))
        State.pending_decision = nil
    end)
end)

-- =========================================================================
describe("S270 fix round (item 33): the printed point must itself pass", function()
    before_each(fresh)
    after_each(teardown)

    it(
        "RP1. a spot that passes only unrounded: no move-then-Spirit-Master plan is printed at its rounded point",
        function()
            card_unit("g", "player1", -12, 0, GRIZA)
            card_unit("s", "player1", 0, 0, GREED)
            card_unit("e", "player2", 1.6, 0, RAIDER)
            Engagement.update()
            local AV = view("player1")
            local p0 = AV._attack_plan("g", "e")
            assert.are.equal("Spirit Master", p0 and p0.skill, "PRECONDITION: the plan exists on this board")
            -- the spot the search finds, unrounded; no real geometry cheaply puts an obstacle exactly at its
            -- tenth-of-an-inch rounding, so the engine's move check is stubbed to refuse that printed point only
            local found = AV.spirit_master_spot("g", "s", "e", 6)
            assert.is_table(found, "PRECONDITION: a spot")
            -- (the search's spots fall on tenths here: one a few hundredths off it, which the engine accepts too)
            local hit = { x = found.x + 0.03, z = found.z + 0.02 }
            local v = AV.vm("g", { hit.x, 1.1, hit.z })
            assert.is_true(v and v.valid, "PRECONDITION: the unrounded spot is a legal move")
            assert.is_true(
                AV.spirit_master_ok_at("g", "s", "e", { hit.x, 1.1, hit.z }),
                "PRECONDITION: and passes the pair test"
            )
            local rx, rz = math.floor(hit.x * 10 + 0.5) / 10, math.floor(hit.z * 10 + 0.5) / 10
            assert.is_true(rx ~= hit.x or rz ~= hit.z, "PRECONDITION: the spot is not at a tenth")
            stub(AV, "spirit_master_spot", function()
                return hit
            end)
            local real_vm = AV.vm
            stub(AV, "vm", function(uid, dest, ...)
                if uid == "g" and math.abs(dest[1] - rx) < 1e-9 and math.abs(dest[3] - rz) < 1e-9 then
                    return { valid = false, reason = "refused at the printed point (stub)" }
                end
                return real_vm(uid, dest, ...)
            end)
            AV._rc = {}
            local p = AV._attack_plan("g", "e")
            assert.is_true(p == nil or p.skill ~= "Spirit Master", AV.json(p or {}))
        end
    )
end)
