-- S330: step 11 agent-view faults, stage A1 (danger and kill figures): the items whose fix is in lua/agent_view.lua.
-- Every fixture unit is a REAL CARD_DB row. Card text relied on:
--   * Rushdown (Nar'Tak): "This unit performs a charge. If it scores a hit, it may perform a melee attack after the
--     charge resolves."
--   * Runefold Acquisition: "You may play basic or elite spells from your discard pile by spending 1 extra echo".
--   * Relentless Surge (legacy): a 3" move after discarding a card, before the activation's actions.
--   * Relentless (Anga-Kith Fangs): "Damage dealt by this unit cannot be prevented, absorbed, or reduced."

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- (S330_VIEW: a mutated copy of the view, for the regression-cover check)
local VIEW_FILE = os.getenv("S330_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic, SPD 6, hp 6
local NARTAK = "Nar'Tak Bluebane"
local MAULER = "Cabra Mauler"
local GRIZA = "Griza, Lingering Wound"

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

local function window(unit_id)
    return {
        type = "proactive_swift_window",
        player_key = "player1",
        context = { unit_id = unit_id, available_swifts = { "Somber Surrender" } },
    }
end

local function kill_of(AV, eid, uid)
    local plan = AV.attack_plan(eid, uid)
    assert.truthy(plan, "PRECONDITION: " .. eid .. " can attack " .. uid)
    local pr = AV.profile_at(eid, uid, plan)
    return AV.swings_kill(AV.plan_swings(eid, uid, plan, pr), State.units[uid].health)
end

-- =========================================================================
describe("S330 F2: the quiet-point guard's per-unit state and its likely-kill units", function()
    before_each(fresh)
    after_each(teardown)

    it("F2b. a plain unit the activating enemy likely kills is at stake, with hp, worth and kill", function()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER, 2)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        local k = kill_of(AV, "E", "K")
        assert.truthy(k >= AV.QUIET_LIKELY_KILL, "PRECONDITION: a likely kill: " .. tostring(k))
        local qg = AV.quiet_guard(window("E"))
        assert.truthy(qg, "a likely kill of a plain unit is no stake")
        assert.are.same({ AV.code("K") }, qg.units)
        assert.is_nil(qg.carrier_seeker)
        local st = qg.unit_state[1]
        assert.are.equal(AV.code("K"), st.unit)
        assert.are.equal(2, st.hp)
        assert.are.equal(0, st.lost)
        assert.are.equal(Combat.defeat_mastery(MAULER), st.worth)
        assert.are.equal(AV.pct_n(k), st.kill)
        assert.truthy(
            qg.text:find(AV.code("K") .. " (worth " .. st.worth .. ", hp 2) can be attacked by", 1, true),
            qg.text
        )
    end)

    it("F2b control. a plain unit under the likely-kill bar is no stake", function()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        assert.truthy(kill_of(AV, "E", "K") < AV.QUIET_LIKELY_KILL, "PRECONDITION: under the bar")
        assert.is_nil(AV.quiet_guard(window("E")))
    end)

    -- (review 2, TC1: the r008p2 case) a plain unit's own loss this activation
    it("F2a. a plain likely-kill unit's state carries the health it lost this activation", function()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER, 3)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        AV.attack_watch_ensure()
        Combat.apply_damage("K", 1, { source = "attack", source_unit_id = "E" })
        assert.truthy(kill_of(AV, "E", "K") >= AV.QUIET_LIKELY_KILL, "PRECONDITION: a likely kill at hp 2")
        local qg = AV.quiet_guard(window("E"))
        assert.truthy(qg)
        local st = qg.unit_state[1]
        assert.are.equal(AV.code("K"), st.unit)
        assert.are.equal(2, st.hp)
        assert.are.equal(1, st.lost)
        assert.are.same({ "likely_kill" }, st.why)
    end)

    -- (review 2, TC9) the likely-kill bar is 50%: a kill between 50% and 99% is at stake, one between 1% and 50% not
    it("F2b. the likely-kill bar: 50% and over is at stake, under it is not", function()
        card_unit("K", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, MAULER)
        State.units.E.exhausted = true
        State.current_activation = { unit_id = "E", ap_remaining = 2, ap = 2 }
        local AV
        local over, under = nil, nil
        for h = 1, State.units.K.max_health do
            State.units.K.health = h
            AV = view("player1")
            local k = kill_of(AV, "E", "K")
            if k >= 0.5 and k < 0.99 and not over then
                over = h
            elseif k > 0.01 and k < 0.5 and not under then
                under = h
            end
        end
        assert.truthy(
            over and under,
            "PRECONDITION: a health with a kill in each band: " .. tostring(over) .. " " .. tostring(under)
        )
        State.units.K.health = over
        AV = view("player1")
        assert.truthy(AV.quiet_guard(window("E")), "a kill of 50% to 99% is at stake")
        State.units.K.health = under
        AV = view("player1")
        assert.is_nil(AV.quiet_guard(window("E")), "a kill of 1% to 50% is no stake")
    end)

    it("F2a. the Seeker's state carries hp and the health lost this activation, and changes with a new loss", function()
        card_unit("G", "player1", { 13.1, 1, 13.7 }, GRIZA, 9)
        card_unit("S", "player2", { 10.761, 1, 6.994 }, "Conclave Scholar")
        State.units.S.exhausted = true
        State.current_activation = { unit_id = "S", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        AV.attack_watch_ensure()
        Combat.apply_damage("G", 3, { source = "attack", source_unit_id = "S" })
        local qg = AV.quiet_guard(window("S"))
        assert.truthy(qg)
        local st = qg.unit_state[1]
        assert.are.equal(AV.code("G"), st.unit)
        assert.are.equal(6, st.hp)
        assert.are.equal(3, st.lost)
        Combat.apply_damage("G", 2, { source = "attack", source_unit_id = "S" })
        local qg2 = AV.quiet_guard(window("S"))
        assert.are.equal(4, qg2.unit_state[1].hp)
        assert.are.equal(5, qg2.unit_state[1].lost)
    end)
end)

-- =========================================================================
describe("S330 F1: a Rushdown charge's own gain counts its follow-up", function()
    before_each(fresh)
    after_each(teardown)

    it("F1. GAIN of this charge names the Rushdown follow-up and its kill matches the plan's swings", function()
        card_unit("n", "player1", { 0, 1, -6 }, NARTAK)
        card_unit("m", "player2", { 0, 1, 3 }, MASHR)
        activate("n")
        local AV = view("player1")
        assert.is_true(AV.rushdown_ready("n"), "PRECONDITION: a Rushdown charge")
        local plan = AV.attack_plan("n", "m")
        assert.truthy(plan and plan.via == "charge", "PRECONDITION: a charge plan")
        local g = AV.step_gain("n", "m", { plan.x, 1.1, plan.z }, { kind = "charge", target = "m" })
        assert.is_table(g)
        assert.truthy(g.text:find("Rushdown", 1, true), g.text)
        -- the same swings BEST SHOTS counts (AB.plan_swings with the follow-up)
        local pr = AV.profile_at("n", "m", plan)
        local want = AV.swings_kill(AV.plan_swings("n", "m", plan, pr), State.units.m.health)
        assert.truthy(math.abs(g.kill - want) < 0.02, g.kill .. " vs " .. want)
    end)
end)

-- =========================================================================
describe("S330 F7: Runefold casts from the discard in the summed spells and the activation window", function()
    before_each(fresh)
    after_each(teardown)

    local DISCHARGE = "Liastrum Discharge"

    it("F7a. the seat's own Runefold Discharge in its discard is summed at its price + 1", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 10, 1, 0 }, MAULER, 2)
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        State.players.player1.discard = { DISCHARGE }
        State.players.player1.echo = 5
        local AV = view("player1")
        local rows = AV.spell_sums("player1", { "e", "m" }, nil)
        assert.are.equal(1, #rows, AV.json(rows))
        assert.are.equal(AV.code("e"), rows[1].target)
        assert.is_true(rows[1].kill)
        assert.is_true(rows[1].steps[1].runefold)
        assert.are.equal(Spells.DEFINITIONS[DISCHARGE].echo_cost + 1, rows[1].echo)
        assert.truthy(rows[1].text:find("from your discard, Runefold Acquisition", 1, true), rows[1].text)
        -- control: no Legacy, no row
        State._legacy_effects = { player1 = {} }
        assert.are.same({}, AV.spell_sums("player1", { "e", "m" }, nil))
    end)

    it("F7a control. echo for the printed price but not the +1: not summed", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 10, 1, 0 }, MAULER, 2)
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        State.players.player1.discard = { DISCHARGE }
        State.players.player1.echo = Spells.DEFINITIONS[DISCHARGE].echo_cost
        local AV = view("player1")
        assert.are.same({}, AV.spell_sums("player1", { "e", "m" }, nil))
    end)

    -- (review 2, A1-RUNEFOLD-NO-ACTIVATION) Brutal Outburst: an elite swift, "Deal 2 damage to a unit"
    it("F7a. a seat with no activation left this round: no Runefold cast is summed", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 10, 1, 0 }, MAULER, 2)
        State.units.m.exhausted = true
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        State.players.player1.discard = { "Brutal Outburst" }
        State.players.player1.echo = 5
        State.units.e.exhausted = true
        State.current_activation = { unit_id = "e", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        assert.are.same({}, Legacies.get_runefold_spells("player1"), "PRECONDITION: the engine offers none now")
        assert.are.same({}, AV.spell_sums("player1", { "e", "m" }, nil))
        -- control: a unit of the seat still to activate: its activation can cast it
        card_unit("m2", "player1", { -3, 1, 0 }, MAULER)
        AV = view("player1")
        local rows = AV.spell_sums("player1", { "e", "m", "m2" }, nil)
        assert.are.equal(1, #rows, AV.json(rows))
        assert.is_true(rows[1].steps[1].runefold)
    end)

    it("F7a. in the seat's own last activation, the engine's own Runefold list decides", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 10, 1, 0 }, MAULER, 2)
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        Legacies._register_runefold_acquisition("player1")
        State.players.player1.discard = { "Brutal Outburst" }
        State.players.player1.echo = 5
        activate("m")
        assert.are.same({ "Brutal Outburst" }, Legacies.get_runefold_spells("player1"), "PRECONDITION")
        local AV = view("player1")
        local rows = AV.spell_sums("player1", { "e", "m" }, nil)
        assert.are.equal(1, #rows, AV.json(rows))
        assert.is_true(rows[1].steps[1].runefold)
        -- the engine's list empty (no Runefold this activation): none
        State.current_activation._runefold_available = nil
        AV = view("player1")
        assert.are.same({}, AV.spell_sums("player1", { "e", "m" }, nil))
    end)

    -- (review 2, TC11) Runefold plays basic or elite spells only: Unmake carries no rank
    it("F7a. a discard spell that is neither basic nor elite is not summed", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 10, 1, 0 }, MAULER, 2)
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        State.players.player1.echo = 20
        State.players.player1.discard = { "Unmake" }
        assert.is_truthy(Spells.DEFINITIONS.Unmake, "PRECONDITION: Unmake is a damage spell")
        assert.is_falsy(CARD_DB.Unmake.rank == "basic" or CARD_DB.Unmake.rank == "elite", "PRECONDITION: rank")
        local AV = view("player1")
        assert.are.same({}, AV.spell_sums("player1", { "e", "m" }, nil))
    end)

    it("F7b. the enemy activation window names its Runefold spell that kills a unit of yours", function()
        card_unit("m", "player1", { -15, 1, -15 }, MAULER, 2)
        card_unit("e", "player2", { 15, 1, 15 }, MAULER)
        State._legacy_effects = { player2 = { "Runefold Acquisition" } }
        State.players.player2.discard = { DISCHARGE }
        State.players.player2.echo = 5
        State.units.e.exhausted = true
        State.current_activation = { unit_id = "e", ap_remaining = 2, ap = 2 }
        local AV = view("player1")
        local d = { type = "swift_window", player_key = "player1" }
        local st = AV.activation_stakes(d, { unit_id = "e", window_type = "enemy_activation_start" }, {})
        local act = st.activation
        assert.are.same({}, act.can_attack, "PRECONDITION: no attack reach")
        assert.is_true(act.spell_lethal, act.text)
        assert.truthy(act.text:find("damage spells its side can cast now: " .. DISCHARGE, 1, true), act.text)
        assert.truthy(act.text:find("Runefold Acquisition", 1, true), act.text)
        assert.truthy(act.text:find("LETHAL on " .. AV.code("m"), 1, true), act.text)
    end)
end)

-- =========================================================================
describe("S330 F11: CARRIERS 'not attackable this round' names a Relentless Surge attack", function()
    before_each(fresh)
    after_each(teardown)

    local function ids_all()
        local ids = {}
        for uid in pairs(State.units) do
            ids[#ids + 1] = uid
        end
        table.sort(ids)
        return ids
    end

    -- the first distance where the enemy has no plain plan and its Surge move opens one
    local function surge_spot(AV)
        for x = 6, 24, 0.5 do
            State.units.e.position = { x, 1, 0 }
            AV._rc = {}
            Engagement.update()
            if not AV.attack_plan("e", "m") and AV.surge_plan("e", "m") then
                return x
            end
        end
        return nil
    end

    it(
        "F11. a carrier out of plain reach but in reach after a Surge move: COULD after a Relentless Surge move",
        function()
            card_unit("m", "player1", { -10, 1, 0 }, MAULER)
            State.units.m.attachments = { "Everlasting Heart" }
            card_unit("e", "player2", { 10, 1, 0 }, MAULER)
            State._legacy_effects = { player2 = { "Relentless Surge" } }
            State.players.player2.hand = { "Healing Light" }
            local AV = view("player1")
            local x = surge_spot(AV)
            assert.truthy(x, "PRECONDITION: a Surge-only spot")
            AV._rc = {}
            local rc = AV.race("player1", ids_all(), {})
            local c = rc.opp.carriers[1]
            assert.truthy(c, AV.json(rc.opp))
            assert.truthy(
                c.text:find("not attackable this round; COULD after a Relentless Surge move", 1, true),
                c.text
            )
            assert.truthy(c.text:find(AV.code("e"), 1, true), c.text)
            assert.are.same({ AV.code("e") }, c.could_by)
            -- control: no card in its hand to discard: no Surge
            State.players.player2.hand = {}
            AV._rc = {}
            local c2 = AV.race("player1", ids_all(), {}).opp.carriers[1]
            assert.is_nil(c2.text:find("Relentless Surge", 1, true), c2.text)
            assert.is_nil(c2.could_by)
        end
    )

    -- (review 2, D7) ONE DEFEAT agrees with CARRIERS: a COULD attack on the carrier is no "attackable: none"
    it("F11. the carrier's defeat ends the game: ONE DEFEAT names the COULD attack CARRIERS names", function()
        card_unit("m", "player1", { -10, 1, 0 }, MAULER)
        State.units.m.attachments = { "Everlasting Heart" }
        card_unit("e", "player2", { 10, 1, 0 }, MAULER)
        State._legacy_effects = { player2 = { "Relentless Surge" } }
        State.players.player2.hand = { "Healing Light" }
        State.players.player2.mastery = 39
        local AV = view("player1")
        local x = surge_spot(AV)
        assert.truthy(x, "PRECONDITION: a Surge-only spot")
        AV._rc = {}
        local rc = AV.race("player1", ids_all(), {})
        local od = rc.me.one_defeat
        assert.truthy(od, AV.json(rc.me))
        assert.truthy(od.text:find(AV.code("m") .. " COULD by " .. AV.code("e"), 1, true), od.text)
        assert.is_nil(od.text:find("attackable this round: none", 1, true), od.text)
        assert.is_nil(od.quiet)
        -- control: no card to discard, no Surge: none, quiet
        State.players.player2.hand = {}
        AV._rc = {}
        local od2 = AV.race("player1", ids_all(), {}).me.one_defeat
        assert.truthy(od2.text:find("attackable this round: none", 1, true), od2.text)
        assert.is_true(od2.quiet)
    end)
end)

-- =========================================================================
describe("S330 F9a / F9b: Graft's lent Range, and an exposure only Graft makes", function()
    before_each(fresh)
    after_each(teardown)

    local GRAFTER = "Chimer Fleshgrafter" -- Graft
    local DEVOURER = "Spellbound Devourer" -- RNG 4, SPD 5
    local AMBUSHER = "Farsight Ambusher" -- RNG 12

    local function board()
        card_unit("m", "player1", { -6, 1, 0 }, MASHR)
        card_unit("e1", "player2", { 6, 1, 0 }, DEVOURER)
        card_unit("g", "player2", { 9, 1, 0 }, GRAFTER)
        State.units.e1.exhausted = true
        State.players.player2.discard = { AMBUSHER }
    end

    it("F9a. a Range 12 card in its discard lends the ally a shot its own Range 4 cannot make", function()
        board()
        local AV = view("player1")
        assert.is_true(Movement.is_within("g", "e1", 3), "PRECONDITION: e1 within 3 inches of the grafter")
        assert.is_false(AV.attack_ok_from("e1", "m", nil, "ranged"), "PRECONDITION: out of its own range")
        local ga = AV.graft_attacks("player2", "m")
        assert.are.equal(1, #ga, AV.json(ga))
        assert.are.equal("ranged", ga[1].kind)
        assert.truthy(tostring(ga[1].lease):find("Range 12 of " .. AMBUSHER, 1, true), AV.json(ga))
        -- control: no unit card to lend it: none
        State.players.player2.discard = {}
        State.players.player2.hand = {}
        assert.are.equal(0, #AV.graft_attacks("player2", "m"))
    end)

    -- (review 2, TC10) of the stats the piles lend, the highest mean damage is kept: with two cards in the discard
    -- the lease is the better of each card's own best (the attack check stubbed open, so every stat lease attacks)
    it("F9a. the lease kept is the one with the highest mean damage", function()
        board()
        local AV = view("player1")
        AV.attack_ok_from = function()
            return true
        end
        local function best_with(discard)
            State.players.player2.discard = discard
            AV._rc = {}
            return AV.graft_lease_attack("player2", "g", "e1", "m")
        end
        local a = best_with({ AMBUSHER })
        local b = best_with({ "Armored Revenant" })
        assert.truthy(a and b, "PRECONDITION: each card lends an attack")
        assert.truthy(math.abs(a.mean - b.mean) > 1e-6, "PRECONDITION: different best means")
        local both = best_with({ AMBUSHER, "Armored Revenant" })
        assert.truthy(math.abs(both.mean - math.max(a.mean, b.mean)) < 1e-9, AV.json(both))
        assert.are.equal((a.mean > b.mean) and a.lease or b.lease, both.lease)
    end)

    it("F9b. no plain attack this round or next, only Graft: EXPOSURE still says the Graft figure", function()
        -- a stationary Arcane Sentinel (RNG 10, no SPD) lent Range 12: the only attack this round, none next round
        card_unit("m", "player1", { -4, 1, 0 }, MASHR)
        card_unit("s", "player2", { 6, 1, 0 }, "Arcane Sentinel")
        card_unit("g", "player2", { 9.5, 1, 0 }, GRAFTER)
        State.units.s.exhausted = true
        State.players.player2.discard = { AMBUSHER }
        local AV = view("player1")
        local xp = nil
        for x = -4, -9, -0.25 do
            State.units.m.position = { x, 1, 0 }
            AV = view("player1")
            if not AV.attack_ok_from("s", "m", nil, "ranged") then
                local cand = AV.exposure("m")
                if cand and cand.graft_kill and not cand["next"] and not cand.now.by[1] then
                    xp = cand
                    break
                end
            end
        end
        assert.is_table(
            xp,
            "no spot where EXPOSURE gives the Graft-only figure (a Graft-lent Range is the only attack)"
        )
        assert.is_nil(AV.attack_plan("g", "m"), "PRECONDITION: the grafter has no plain plan")
        assert.truthy(xp.text:find("no attack without Graft", 1, true), xp.text)
        assert.truthy(xp.text:find("COULD with Graft: " .. AV.code("g"), 1, true), xp.text)
        assert.truthy(xp.text:find("with Range 12 of " .. AMBUSHER .. " lent", 1, true), xp.text)
    end)
end)

-- =========================================================================
describe("S330 F13 / F3: EXPOSURE's count names Rushdown's follow-up; Relentless takes no absorb", function()
    before_each(fresh)
    after_each(teardown)

    it("F13. a Rushdown charge's follow-up is said in the attack count and a mean with it", function()
        card_unit("m", "player1", { 0, 1, 3 }, "Boneclaw Raider")
        card_unit("n", "player2", { 0, 1, -6 }, NARTAK)
        activate("n")
        local AV = view("player1")
        local xp = AV.exposure("m")
        assert.truthy(xp and xp.text:find("Rushdown", 1, true), "PRECONDITION: a Rushdown charge")
        assert.truthy(xp.text:find("= 1 attack (+1 only on a hit), mean ", 1, true), xp.text)
        assert.truthy(xp.text:find(" with that follow-up) on hp ", 1, true), xp.text)
        local m1 = tonumber(xp.text:match("mean ([%d%.]+) dmg %("))
        local m2 = tonumber(xp.text:match("%(([%d%.]+) with that follow%-up%)"))
        assert.truthy(m1 and m2 and m2 > m1, xp.text)
    end)

    it("F3. a Relentless attacker's hits: the Protection bearer cannot absorb, one figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 3)
        card_unit("p", "player1", { -1.8, 1, 0 }, "Gateway Guardian")
        card_unit("e", "player2", { 1.7, 1, 0 }, MAULER)
        local AV = view("player1")
        assert.truthy(#AV.protection_absorbers("m") > 0, "PRECONDITION: a Protection absorber")
        AV._exp_cache = nil
        local before = AV.exposure("m")
        assert.truthy(before.text:find("may absorb", 1, true), "PRECONDITION: " .. before.text)
        assert.is_true((EffectRegistry.equip_attachment("e", "Anga-Kith Fangs")))
        assert.is_true(Combat.is_relentless("e", "m"), "PRECONDITION: Relentless")
        AV = view("player1")
        local xp = AV.exposure("m")
        assert.is_nil(xp.text:find("may absorb", 1, true), xp.text)
        assert.truthy(xp.text:find("cannot absorb: Relentless", 1, true), xp.text)
        assert.is_nil(xp.now.kill_unabsorbed)
    end)
end)

-- =========================================================================
describe("S330 F3: a Relentless attacker beside a plain one: only the plain one's hits are absorbed", function()
    before_each(fresh)
    after_each(teardown)

    it("F3. the absorbed figure treats the Relentless attacker's swings as never absorbed", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("p", "player1", { -1.8, 1, 0 }, "Gateway Guardian")
        card_unit("e", "player2", { 1.7, 1, 0 }, MAULER)
        card_unit("f", "player2", { 0, 1, 1.7 }, MAULER)
        assert.is_true((EffectRegistry.equip_attachment("e", "Anga-Kith Fangs")))
        local AV = view("player1")
        local marked = AV.exposure("m")
        assert.truthy(marked.now.kill_unabsorbed, "PRECONDITION: an absorbed figure: " .. marked.text)
        assert.truthy(marked.text:find("(not " .. AV.code("e") .. "'s hits: Relentless)", 1, true), marked.text)
        -- the same board read with no Relentless (the view's own read stubbed): a lower absorbed kill
        stub(Combat, "is_relentless", function()
            return false
        end)
        AV = view("player1")
        local plain = AV.exposure("m")
        assert.truthy(marked.now.pkill > plain.now.pkill + 0.001, marked.now.pkill .. " vs " .. plain.now.pkill)
    end)
end)

-- =========================================================================
describe("S330 F4 / F5: Speak no Evil's 0-AP triggers; the summed spells name the reductions", function()
    before_each(fresh)
    after_each(teardown)

    it("F4. a Necrophage unit: Speak no Evil does not stop its triggered no-AP ability", function()
        card_unit("d", "player2", { 0, 1, 0 }, "Barrow Defiler")
        local AV = view("player1")
        local n = AV.speak_sm_note("Speak no Evil", { unit_id = "d" })
        assert.truthy(n and n:find("Necrophage (triggered, no AP cost", 1, true), tostring(n))
        assert.is_nil(n:find("Undertaker", 1, true), n)
    end)

    it("F5. a Resistance target: the summed row names Resistance as counted", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("k", "player2", { 10, 1, 0 }, "Akhenzan Shieldmage", 1)
        State.players.player1.hand = { "Liastrum Discharge" }
        local AV = view("player1")
        local rows = AV.spell_sums("player1", { "k", "m" }, nil)
        assert.are.equal(1, #rows, AV.json(rows))
        assert.truthy(
            rows[1].text:find("counted in these figures: Resistance 1 (-1 per damage)", 1, true),
            rows[1].text
        )
    end)
end)

-- =========================================================================
describe("S330 F8 / F14: seen-played pump, removal and extra-action channels in the caveat", function()
    before_each(fresh)
    after_each(teardown)

    it("F8 / F14. Unstoppable Rush, Break the Striga, Demanifest and Pact of Demise seen played are named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        local AV = view("player1")
        AV.played = AV.played or {}
        AV.played.player2 = {
            ["Unstoppable Rush"] = 1,
            ["Break the Striga"] = 1,
            ["Demanifest"] = 1,
            ["Pact of Demise"] = 1,
            ["Writhing Pain"] = 1,
        }
        local c = AV.extra_attack_caveat("player2")
        assert.truthy(c, "no caveat")
        assert.truthy(c:find("Unstoppable Rush (an extra action", 1, true), c)
        assert.truthy(c:find("Break the Striga (more damage or accuracy on an ally's attack)", 1, true), c)
        assert.truthy(c:find("Demanifest (returns a unit to its owner's hand, no roll)", 1, true), c)
        assert.truthy(c:find("Pact of Demise (defeats an enemy engaged with one of its own", 1, true), c)
        assert.is_nil(c:find("Writhing Pain", 1, true), c)
    end)

    -- (review 2, D5 / D6) Adrenaline Rush: "An ally performs an action or uses an ability that costs 1AP" (no
    -- charge); Thunderous Devastation: "on an ally's next attack: ... a graze ... becomes a hit ... a hit ... becomes a
    -- critical hit"
    it("F8. Adrenaline Rush claims no charge; Thunderous Devastation is named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        local AV = view("player1")
        AV.played = AV.played or {}
        AV.played.player2 = { ["Adrenaline Rush"] = 1, ["Thunderous Devastation"] = 1, ["Unstoppable Rush"] = 1 }
        local c = AV.extra_attack_caveat("player2")
        assert.truthy(c:find("Adrenaline Rush (an extra action, an attack included)", 1, true), c)
        assert.truthy(c:find("Unstoppable Rush (an extra action, an attack or a charge included)", 1, true), c)
        assert.truthy(
            c:find(
                "Thunderous Devastation (an ally's next attack: a graze becomes a hit, a hit a critical hit)",
                1,
                true
            ),
            c
        )
    end)
end)

-- =========================================================================
describe("S330 F12: EXPOSURE names Cleave's free attack after a nearby unit falls", function()
    before_each(fresh)
    after_each(teardown)

    it("F12. a Cleave enemy engaged with two units: the second one's exposure names the Cleave kill", function()
        card_unit("a", "player1", { 0, 1, 1.0 }, MASHR, 1)
        card_unit("b", "player1", { 0, 1, -1.0 }, MASHR, 2)
        card_unit("e", "player2", { 1.4, 1, 0 }, "Armored Revenant")
        local AV = view("player1")
        assert.truthy(AV.attack_ok_from("e", "a", nil, "melee"), "PRECONDITION: e reaches a")
        assert.truthy(AV.attack_ok_from("e", "b", nil, "melee"), "PRECONDITION: e reaches b")
        local xp = AV.exposure("b")
        assert.is_table(xp)
        assert.truthy(
            xp.text:find("COULD with Cleave: " .. AV.code("e") .. " defeats " .. AV.code("a"), 1, true),
            xp.text
        )
        assert.truthy(xp.cleave_kill and xp.cleave_kill > 0)
        -- control: no Cleave, no line
        local cw = AV.cleave_words("b", 2)
        assert.is_table(cw)
        stub(EffectRegistry, "has_skill", function()
            return false
        end)
        assert.is_nil(AV.cleave_words("b", 2))
    end)

    -- (review 2, TC3) the figure is the first kill times the free attack's kill, and needs the attack check
    it(
        "F12. the Cleave figure: the first defeat's chance times the free attack's; no attack from there, none",
        function()
            card_unit("a", "player1", { 0, 1, 1.0 }, MASHR, 4)
            card_unit("b", "player1", { 0, 1, -1.0 }, MASHR, 2)
            card_unit("e", "player2", { 1.4, 1, 0 }, "Armored Revenant")
            local AV = view("player1")
            local k1 = kill_of(AV, "e", "a")
            assert.truthy(k1 > 0.01 and k1 < 0.99, "PRECONDITION: a first kill short of sure: " .. k1)
            local fp = AV.profile_at("e", "b", { via = "now", kind = "melee", n = 1 })
            local k2 = AV.swings_kill(AV.swings_of(fp, 1), 2)
            assert.truthy(k2 > 0.01 and k2 < 0.999, "PRECONDITION: a free-attack kill short of sure: " .. k2)
            local cw = AV.cleave_words("b", 2)
            assert.is_table(cw)
            assert.truthy(math.abs(cw.kill - k1 * k2) < 1e-9, cw.kill .. " vs " .. k1 * k2)
            -- the attack check refuses a melee attack on b from there: no Cleave line
            AV.attack_ok_from = function(_, uid, _, kind)
                return not (uid == "b" and kind == "melee")
            end
            assert.is_nil(AV.cleave_words("b", 2))
        end
    )
end)

-- =========================================================================
describe("S330 F6 / F10: the kill plan with spell finishers and a granted action", function()
    before_each(fresh)
    after_each(teardown)

    local function kp_text(AV, t)
        local kp = AV.kill_plan(t)
        return type(kp) == "table" and tostring(kp.text) or tostring(kp)
    end

    it("F6. a Liastrum Discharge in hand adds its sure damage after the swings, as its own figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR, 5)
        State.players.player1.hand = { "Liastrum Discharge" }
        activate("m")
        local AV = view("player1")
        local text = kp_text(AV, "e")
        assert.truthy(text:find("WITH SPELLS: the swings above, then Liastrum Discharge ", 1, true), text)
        local k_all, k_att = text:match("cumulative kill (%d+)%% %(attacks alone (%d+)%%%)")
        assert.truthy(k_all and tonumber(k_all) > tonumber(k_att), text)
        -- control: no echo for it: no line
        State.players.player1.echo = 0
        AV = view("player1")
        assert.is_nil(kp_text(AV, "e"):find("WITH SPELLS", 1, true))
    end)

    -- (review 2, A1-WITHSPELLS-EMPOWER-OVERCOUNT) Empower Spell: "During this unit's activation ... 1 extra
    -- damage"; Liastrum Discharge 2. The second channel falls in the Mauler's activation: 2 there.
    it("F6. the active unit's Empower Spell counts on the one channel of its own activation only", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Virtahn Battlecaster")
        card_unit("c", "player1", { 0, 1, 1.7 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, "Armored Revenant", 12)
        State.players.player1.hand = { "Liastrum Discharge", "Liastrum Discharge" }
        State.players.player1.echo = 6
        activate("m")
        local AV = view("player1")
        local text = kp_text(AV, "e")
        assert.truthy(text:find("then Liastrum Discharge 3 + Liastrum Discharge 2 = 5 sure damage", 1, true), text)
        assert.truthy(
            text:find("6 of your 6 echo at printed prices, 2 channels of the 2 step activations", 1, true),
            text
        )
    end)

    it("F6. echo for one copy only: one Discharge, the empowered one", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Virtahn Battlecaster")
        card_unit("c", "player1", { 0, 1, 1.7 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, "Armored Revenant", 12)
        State.players.player1.hand = { "Liastrum Discharge", "Liastrum Discharge" }
        State.players.player1.echo = 5
        activate("m")
        local AV = view("player1")
        local text = kp_text(AV, "e")
        assert.truthy(
            text:find("then Liastrum Discharge 3 = 3 sure damage (spells of your hand; 3 of your 5 echo", 1, true),
            text
        )
        assert.truthy(text:find("1 channel of the 2 step activations", 1, true), text)
    end)

    -- (review 2, TC2) the figure's limits, each decided alone
    it("F6. one plan step: one channel, so one Discharge of two, and the cumulative kill read for the rest", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR, 5)
        State.players.player1.hand = { "Liastrum Discharge", "Liastrum Discharge" }
        activate("m")
        local AV = view("player1")
        local text = kp_text(AV, "e")
        assert.truthy(text:find("then Liastrum Discharge 2 = 2 sure damage", 1, true), text)
        assert.truthy(text:find("1 channel of the 1 step activations", 1, true), text)
        -- the cumulative kill: the step's swings on the health the spell leaves (5 - 2)
        local plan = AV.attack_plan("m", "e")
        local pr = AV.profile_at("m", "e", plan)
        local want = AV.pct_n(AV.swings_kill(AV.plan_swings("m", "e", plan, pr), 3))
        local got = tonumber(text:match("cumulative kill (%d+)%% %(attacks alone"))
        assert.are.equal(want, got, text)
    end)

    it("F6. one Discharge in hand and two plan steps: it is counted once", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("c", "player1", { 0, 1, 1.7 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, "Armored Revenant", 12)
        State.players.player1.hand = { "Liastrum Discharge" }
        activate("m")
        local AV = view("player1")
        local text = kp_text(AV, "e")
        assert.truthy(text:find("then Liastrum Discharge 2 = 2 sure damage", 1, true), text)
        assert.truthy(text:find("1 channel of the 2 step activations", 1, true), text)
    end)

    it("F6. a target a Protection bearer may cover: no sure finisher, no WITH SPELLS figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR, 5)
        card_unit("p", "player2", { 3.5, 1, 0 }, "Gateway Guardian")
        State.players.player1.hand = { "Liastrum Discharge" }
        activate("m")
        local AV = view("player1")
        assert.truthy(#AV.protection_absorbers("e") > 0, "PRECONDITION: a Protection absorber")
        local text = kp_text(AV, "e")
        assert.truthy(text:find("Liastrum Discharge (3)", 1, true), "PRECONDITION: the card is listed: " .. text)
        assert.is_nil(text:find("WITH SPELLS", 1, true), text)
    end)

    -- (review 2, D9) SPELLS IN HAND, summed counts the discard's Runefold casts; this figure does not
    it("F6. a Runefold Acquisition seat: the figure says it is the hand's spells only", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR, 5)
        State.players.player1.hand = { "Liastrum Discharge" }
        State._legacy_effects = { player1 = { "Runefold Acquisition" } }
        activate("m")
        local AV = view("player1")
        local text = kp_text(AV, "e")
        assert.truthy(
            text:find("(spells of your hand only: Runefold casts from your discard are not in it; ", 1, true),
            text
        )
    end)

    it("F7a. summed spells: the active unit's Empower Spell on its own activation's channel only", function()
        card_unit("m", "player1", { 0, 1, 0 }, "Virtahn Battlecaster")
        card_unit("c", "player1", { 0, 1, 3 }, MAULER)
        card_unit("e", "player2", { 10, 1, 0 }, MASHR, 5)
        State.players.player1.hand = { "Liastrum Discharge", "Liastrum Discharge" }
        State.players.player1.echo = 6
        activate("m")
        local AV = view("player1")
        local rows = AV.spell_sums("player1", { "c", "e", "m" }, nil)
        assert.are.equal(1, #rows, AV.json(rows))
        assert.are.equal(5, rows[1].total, rows[1].text)
        assert.are.equal(3, rows[1].steps[1].damage)
        assert.are.equal(2, rows[1].steps[2].damage)
        assert.is_true(rows[1].kill)
    end)

    it("F10. Unstoppable Rush in hand: the allies it could make charge are named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("c", "player1", { -6, 1, -8 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR)
        State.players.player1.hand = { "Unstoppable Rush" }
        activate("m")
        local AV = view("player1")
        assert.is_false(AV.attack_ok_from("c", "e", nil, "melee"), "PRECONDITION: c not in reach now")
        local okc, dest = pcall(Movement.charge_door_landing_any, "c", "e")
        assert.truthy(okc and type(dest) == "table", "PRECONDITION: c has a charge door")
        local text = kp_text(AV, "e")
        assert.truthy(text:find("Unstoppable Rush (4): an action of up to 2 AP by ", 1, true), text)
        assert.truthy(text:find(AV.code("c") .. " (a charge)", 1, true), text)
    end)

    -- (review 2, TC12) Adrenaline Rush: "an action ... that costs 1AP": no charge
    it("F10. Adrenaline Rush in hand: the ally that could only charge is not named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MAULER)
        card_unit("c", "player1", { -6, 1, -8 }, MAULER)
        card_unit("e", "player2", { 1.7, 1, 0 }, MASHR)
        State.players.player1.hand = { "Adrenaline Rush" }
        activate("m")
        local AV = view("player1")
        local okc, dest = pcall(Movement.charge_door_landing_any, "c", "e")
        assert.truthy(okc and type(dest) == "table", "PRECONDITION: c has a charge door")
        local text = kp_text(AV, "e")
        assert.truthy(text:find("Adrenaline Rush (3): ", 1, true), "PRECONDITION: the card is weighed: " .. text)
        assert.is_nil(text:find(AV.code("c") .. " (a charge)", 1, true), text)
    end)
end)
