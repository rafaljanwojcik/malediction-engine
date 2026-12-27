-- The husk forecast counts units that can still move in (2026-12-23; docs/dev/agent_bridge.md "The husk forecast
-- counts units that can still move in (2026-12-23)"): AB.race's `after_moves` (the total if the units in claim range
-- after moves also claim, one unit per husk: AB.claim_match) and husks()'s `could` split by owner. Rules
-- (docs/reference/game_rules.md, the End Phase claim): a unit within 1" of a husk with line of effect, not engaged, no
-- enemy within 1" of the husk and not already equipped with a relic MUST claim; a claim equips the relic, so one unit
-- claims at most one husk per End Phase.
--
-- The boards are the recorded ones of the Griza run 10 games (unit cards, positions, health, who has activated, relic
-- carriers and husk positions from the views: b10p_s28 req 171 = trail row 57, b10p_s29 req 99 = row 36, b10p_s24 req
-- 206 = row 83). Terrain and attachments that are not relics are left out; s24's Tragedy of Greed (defeated, in its
-- Last Wail) is left out with the enemy total set to the recorded 26 (its pending +3 counted), and its M2's charge on
-- E6, which the left-out terrain blocked in the record, is taken away by a stub of AB.attack_plan. The Python half:
-- scripts/agent_bridge/tests/test_race_after_moves.py.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, x, z, card_name, opts)
    opts = opts or {}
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
        health = opts.hp or stats.hp,
    })
    local u = State.units[id]
    u.card_guid = "card_" .. id
    u.attachment_guids = {}
    u.exhausted = opts.exh or false
    if opts.relic then
        assert(CARD_DB[opts.relic] and CARD_DB[opts.relic].card_type == "relic", "fixture drift: " .. opts.relic)
        u.attachments = { opts.relic }
    end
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
    State.current_phase = "action"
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
        State.players[pk].echo = 10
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
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1, z }, active = true }
end

-- the view from `me`'s seat: { AV, v (the full view), race = v.race, h = { [husk id] = husks() entry } }
local function look(me, before)
    Engagement.update()
    dofile("lua/agent_view.lua")
    local AV = AgentView
    AV.C.me = me or "player1"
    AV._rc = {}
    AV._exp_cache = nil
    AV.cur = AV.cur or { id = 0 }
    if before then
        before(AV)
    end
    local v = AV.view(nil, true)
    local h = {}
    for _, x in ipairs(v.husks or {}) do
        h[x.id] = x
    end
    return AV, v, h
end

local function codes(AV, ...)
    local out = {}
    for _, uid in ipairs({ ... }) do
        out[#out + 1] = AV.code(uid)
    end
    table.sort(out)
    return out
end

local function sorted(t)
    local c = {}
    for i, x in ipairs(t or {}) do
        c[i] = x
    end
    table.sort(c)
    return c
end

-- b10p_s28 req 171 (R3; Red = the agent): M2 (Brighthold Custodian, Everkeep Reliquary) active with 0 AP, M1 (Griza)
-- activated; enemy E4 (Spellbound Gargoyle) activated beside both husks, E2 (Polinore, its Seeker) still to activate,
-- E3 (Momentum Weaver, Veilpiercer) activated. You 13, enemy 21. The End Phase: E4 claimed husk_1, E2 husk_5: 41.
local function s28()
    card_unit("A2", "player1", -12.5, -13.2, "Brighthold Custodian", { hp = 2, relic = "Everkeep Reliquary" })
    card_unit("A1", "player1", -13.9, -13.9, "Griza, Lingering Wound", { hp = 4, exh = true })
    card_unit("B3", "player2", 3.8, -1.6, "Momentum Weaver", { hp = 8, exh = true, relic = "Veilpiercer" })
    card_unit("B2", "player2", 7.4, 7.9, "Polinore, Prime Archivist")
    card_unit("B4", "player2", -0.6, 3.9, "Spellbound Gargoyle", { exh = true })
    husk("husk_1", -1, 2)
    husk("husk_5", 0.4, 2.8)
    State.round = 3
    State.players.player1.mastery, State.players.player2.mastery = 13, 21
    State.current_activation = { unit_id = "A2", ap_remaining = 0, ap = 2 }
end

-- b10p_s29 req 99 (R2, after the agent's M2 ended): E2 (Momentum Weaver) can claim husk_1 now; husk_2 has no claimer
-- now; E3 (Conclave Scholar) and E5 (Spellbound Gargoyle) still to activate. 10 each. The End Phase: E5 claimed
-- husk_1, E3 husk_2: 30.
local function s29()
    card_unit("A3", "player1", -13.8, -4.2, "Brighthold Custodian")
    card_unit("A1", "player1", -12, -3.4, "Epher, the Setting Sun")
    card_unit(
        "A2",
        "player1",
        -8.5,
        0.4,
        "Griza, Lingering Wound",
        { hp = 10, exh = true, relic = "Fang of the Damned" }
    )
    card_unit("B3", "player2", 7.1, 4.2, "Conclave Scholar")
    card_unit("B4", "player2", 8.5, 9.4, "Conclave Scholar", { relic = "Veilpiercer" })
    card_unit("B2", "player2", 1, 1.8, "Momentum Weaver", { exh = true })
    card_unit("B1", "player2", 2.6, 7.9, "Polinore, Prime Archivist", { exh = true })
    card_unit("B5", "player2", 0.1, 4.1, "Spellbound Gargoyle")
    husk("husk_1", -1, 2)
    husk("husk_2", 9, -3)
    State.round = 2
    State.players.player1.mastery, State.players.player2.mastery = 10, 10
end

-- b10p_s24 req 206 (R4): E6 (Spellbound Gargoyle) beside husk_5 and husk_6; E7, E1, E5 still to activate; the
-- agent's M2 (Griza) still to activate. You 8, enemy 26 (the recorded totals with the pending Last Wail counted).
local function s24()
    card_unit("B4", "player2", -6.7, 0.7, "Akhenzan Shieldmage", { relic = "Guardian's Aegis" })
    card_unit("A2", "player1", 7, 3, "Griza, Lingering Wound")
    card_unit("B7", "player2", -10.2, -12.6, "Momentum Weaver")
    card_unit("B1", "player2", -2.6, -10.9, "Polinore, Prime Archivist", { hp = 11 })
    card_unit("B5", "player2", -0.7, -11.1, "Spellbound Bahig'udjin", { hp = 7 })
    card_unit("B6", "player2", -3.4, -4, "Spellbound Gargoyle")
    husk("husk_5", -4.2, -5.6)
    husk("husk_6", -3.1, -5.1)
    State.round = 4
    State.players.player1.mastery, State.players.player2.mastery = 8, 26
end

describe("S282: the race counts units in claim range after moves (recorded shapes)", function()
    before_each(fresh)
    after_each(teardown)

    it("b10p_s28 row 57: E4 now, E2 after moves: up to 41, not 31", function()
        s28()
        local AV, v, h = look("player1")
        local e4, e2 = AV.code("B4"), AV.code("B2")
        assert.are.same({ e4 }, h.husk_1.theirs, "PRECONDITION: E4 claims husk_1 now")
        assert.are.same({ e4 }, h.husk_5.theirs, "PRECONDITION: E4 claims husk_5 now")
        assert.are.same({ e2 }, h.husk_1.could_theirs)
        assert.are.same({ e2 }, h.husk_5.could_theirs)
        assert.are.same({}, h.husk_1.could_mine)
        -- the old list is kept as it was
        assert.are.same({ e2 }, h.husk_1.could)
        assert.are.equal(31, v.race.opp.after_claims.mastery, "PRECONDITION: the recorded 31")
        assert.are.same({ mastery = 41, need = 0, claims = 2 }, v.race.opp.after_moves)
        assert.is_nil(v.race.me.after_moves)
    end)

    it("b10p_s28 from the enemy's seat: the agent's own side reads the same 41", function()
        s28()
        local AV, v, h = look("player2")
        assert.are.same({ AV.code("B2") }, h.husk_1.could_mine)
        assert.are.same({}, h.husk_1.could_theirs)
        assert.are.same({ mastery = 41, need = 0, claims = 2 }, v.race.me.after_moves)
        assert.is_nil(v.race.opp.after_moves)
    end)

    it("b10p_s29 row 36: husk_2 with no claimer now still counts: up to 30", function()
        s29()
        local AV, v, h = look("player1")
        assert.are.same({ AV.code("B2") }, h.husk_1.theirs, "PRECONDITION: E2 claims husk_1 now")
        assert.are.same({}, h.husk_2.theirs, "PRECONDITION: no claimer of husk_2 now")
        assert.are.same(codes(AV, "B3", "B5"), sorted(h.husk_2.could_theirs), "PRECONDITION: E3, E5 can reach husk_2")
        assert.are.equal(20, v.race.opp.after_claims.mastery, "PRECONDITION: the recorded 20")
        assert.are.same({ mastery = 30, need = 10, claims = 2 }, v.race.opp.after_moves)
        -- the carrier E4 (Veilpiercer), still to activate, is in no list
        local e4 = AV.code("B4")
        for _, x in ipairs({ h.husk_1, h.husk_2 }) do
            for _, c in ipairs(x.could) do
                assert.are_not.equal(e4, c)
            end
        end
    end)

    it("b10p_s24 row 83: a deniable husk counts in the bound: up to 46 (two husks, two claims)", function()
        s24()
        -- the recorded M2 had no charge on E6 (the terrain left out here blocked it): its attack on E6 is taken away,
        -- so husk_5 is undenied as recorded and husk_6 deniable only by M2's move (the recorded "after 2 moves")
        local AV, v, h = look("player1", function(AV0)
            local real = AV0.attack_plan
            stub(AV0, "attack_plan", function(a, t)
                if a == "A2" and t == "B6" then
                    return nil
                end
                return real(a, t)
            end)
            -- (S331: the deny check's own charge search reads the charge door, not attack_plan: taken away alike)
            local real_eng = AV0.engage_plan
            stub(AV0, "engage_plan", function(a, t, f)
                if a == "A2" and t == "B6" then
                    return nil
                end
                return real_eng(a, t, f)
            end)
        end)
        local e6 = AV.code("B6")
        assert.are.same({ e6 }, h.husk_5.theirs, "PRECONDITION: E6 claims husk_5 now")
        assert.are.same({ e6 }, h.husk_6.theirs, "PRECONDITION: E6 claims husk_6 now")
        assert.is_table(h.husk_6.deny_theirs, "PRECONDITION: your M2 can deny husk_6")
        assert.truthy(#h.husk_5.could_theirs >= 1, "PRECONDITION: a second enemy reaches husk_5")
        assert.are.equal(36, v.race.opp.after_claims.mastery, "PRECONDITION: the recorded 36")
        assert.are.same({ mastery = 46, need = 0, claims = 2 }, v.race.opp.after_moves)
        -- fix round item 5: the agent's own M2 reaches husk_6 after moves (the old mixed list says so), but E6 stands
        -- within 1" of husk_6 now: the own side's bound does not count it
        local m2 = AV.code("A2")
        local listed = false
        for _, c in ipairs(h.husk_6.could) do
            listed = listed or c == m2
        end
        assert.is_true(listed, "PRECONDITION: M2 in the mixed list")
        assert.are.same({}, h.husk_6.could_mine)
        assert.is_nil(v.race.me.after_moves)
    end)
end)

describe("S282 fix round: when the figure is not emitted, and whom it leaves out", function()
    before_each(fresh)
    after_each(teardown)

    it("item 1: a deniable claim and no mover: no after-moves figure", function()
        -- s24 with M2's charge on E6 open (no terrain): both claims deniable; the enemy's movers have activated
        s24()
        State.units.B7.exhausted, State.units.B1.exhausted, State.units.B5.exhausted = true, true, true
        local _, v, h = look("player1")
        assert.are.equal(2, #v.race.opp.claims, "PRECONDITION: two claims now")
        assert.is_nil(v.race.opp.after_claims, "PRECONDITION: both deniable")
        assert.are.same({}, h.husk_5.could_theirs, "PRECONDITION: no mover")
        assert.are.same({}, h.husk_6.could_theirs, "PRECONDITION: no mover")
        assert.is_nil(v.race.opp.after_moves)
    end)

    it("item 4: a unit with no moves left whose only refusal is line of effect is not counted", function()
        s28()
        State.units.B2.exhausted = true -- E2 out of it: only the new unit can add a claim
        local real = Movement.unit_point_in_loe
        stub(Movement, "unit_point_in_loe", function(uid, ...)
            if uid == "B9" then
                return false
            end
            return real(uid, ...)
        end)
        card_unit("B9", "player2", 1.6, 2.8, "Spellbound Gargoyle", { exh = true })
        local AV, v, h = look("player1")
        local hr = AV.husk_reach("B9", "husk_5")
        assert.is_true(hr.no_loe == true and hr.moves == 0, "PRECONDITION: in range, no line of effect, no moves")
        local b9 = AV.code("B9")
        assert.are.same({ b9 }, h.husk_5.could, "the old mixed list keeps it")
        assert.are.same({}, h.husk_5.could_theirs)
        assert.is_nil(v.race.opp.after_moves)
        -- with its moves (not activated) it can step into line of effect: counted
        State.units.B9.exhausted = false
        AV, v, h = look("player1")
        assert.are.same({ AV.code("B9") }, h.husk_5.could_theirs)
        assert.are.same({ mastery = 41, need = 0, claims = 2 }, v.race.opp.after_moves)
    end)

    it("item 4: no figure during setup or the End Phase", function()
        for _, ph in ipairs({ "setup", "end_phase" }) do
            fresh()
            s28()
            State.current_phase = ph
            State.current_activation = nil
            local _, v = look("player1")
            assert.is_table(v.race, ph)
            assert.is_nil(v.race.opp.after_moves, ph)
            teardown()
        end
        fresh()
        s28()
        State.current_phase = "deploy"
        State.current_activation = nil
        local _, v = look("player1")
        assert.are.equal(41, v.race.opp.after_moves.mastery, "deploy: the round's moves are still to come")
    end)

    it("item 5: the enemy's side stays a full upper bound with one of yours within 1\" of a husk", function()
        s24()
        -- the agent's M2 within 1" of husk_6 (not of husk_5) and activated: E6 cannot claim husk_6 now
        State.units.A2.position = { -1.6, 1, -6.3 }
        State.units.A2.exhausted = true
        local AV, v, h = look("player1")
        assert.are.equal("enemy unit near husk", Endgame.can_claim_relic("B6", "husk_6").reason, "PRECONDITION")
        assert.is_true(Endgame.can_claim_relic("B6", "husk_5").valid == true, "PRECONDITION: husk_5 open to E6")
        local e6 = AV.code("B6")
        local has = false
        for _, c in ipairs(h.husk_6.could_theirs) do
            has = has or c == e6
        end
        assert.is_true(has, "E6, in range, refused only by your unit near the husk, stays in the enemy's list")
        assert.are.same({ mastery = 46, need = 0, claims = 2 }, v.race.opp.after_moves)
    end)
end)

describe("S282: the after-moves figure's shapes", function()
    before_each(fresh)
    after_each(teardown)

    it("a relic carrier is never counted, in range or with moves left", function()
        s28()
        -- E2 carries a relic: no move makes it a claimer
        State.units.B2.attachments = { "Trapjaw Chain" }
        assert.are.equal("relic", CARD_DB["Trapjaw Chain"].card_type, "PRECONDITION")
        -- and a second carrier stands in claim range of husk_5, not activated
        card_unit("B9", "player2", 1.2, 2.0, "Spellbound Gargoyle", { relic = "Veilpiercer" })
        local AV, v, h = look("player1")
        assert.are.equal("unit already has a relic", Endgame.can_claim_relic("B9", "husk_5").reason, "PRECONDITION")
        assert.are.same({}, h.husk_1.could_theirs)
        assert.are.same({}, h.husk_5.could_theirs)
        assert.is_nil(v.race.opp.after_moves)
        assert.is_nil(v.race.me.after_moves)
        assert.are.same({ AV.code("B4") }, h.husk_5.theirs, "the carrier B9 is no claimer now either")
    end)

    it("omitted when it equals after_claims (the mover has activated)", function()
        s28()
        State.units.B2.exhausted = true
        local _, v, h = look("player1")
        assert.are.same({}, h.husk_1.could_theirs, "PRECONDITION: E2 has no moves left")
        assert.are.equal(31, v.race.opp.after_claims.mastery)
        assert.is_nil(v.race.opp.after_moves)
    end)

    it("one unit in range of two husks after moves counts once", function()
        s28()
        State.units.B4 = nil -- E4 gone: E2 alone, after moves, of both husks
        local AV, v, h = look("player1")
        local e2 = AV.code("B2")
        assert.are.same({ e2 }, h.husk_1.could_theirs, "PRECONDITION")
        assert.are.same({ e2 }, h.husk_5.could_theirs, "PRECONDITION")
        assert.is_nil(v.race.opp.after_claims)
        assert.are.same({ mastery = 31, need = 9, claims = 1 }, v.race.opp.after_moves)
    end)

    it("two units and one husk count once", function()
        s28()
        State.husks.husk_5 = nil
        local AV, v, h = look("player1")
        assert.are.same({ AV.code("B4") }, h.husk_1.theirs, "PRECONDITION")
        assert.are.same({ AV.code("B2") }, h.husk_1.could_theirs, "PRECONDITION")
        assert.are.equal(31, v.race.opp.after_claims.mastery)
        assert.is_nil(v.race.opp.after_moves)
    end)

    it(
        "the pending mastery is counted as after_claims counts it (b10p_s28 row 49: the pending Last Wail +3)",
        function()
            s28()
            local AV = look("player1")
            -- the agent's A1 defeated and in its Last Wail, worth 3 to the enemy, as AB.pending_defeats reports one
            stub(AV, "pending_defeats", function()
                return { ids = { "A1" }, all_wail = true, set = { A1 = true } }
            end)
            stub(AV, "wail_defeat_pay", function()
                return { worth = 3 }
            end)
            AV._rc = {}
            local v = AV.view(nil, true)
            assert.are.equal(24, v.race.opp.mastery, "PRECONDITION: 21 + 3 pending")
            assert.are.equal(34, v.race.opp.after_claims.mastery, "PRECONDITION")
            assert.are.same({ mastery = 44, need = 0, claims = 2 }, v.race.opp.after_moves)
        end
    )
end)
