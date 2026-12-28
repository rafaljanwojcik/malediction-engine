-- S341: step 12 triage (planeval12, TRIAGE12.md) rows owned by lua/agent_view.lua. Every fixture unit is a REAL
-- CARD_DB row. Card text relied on is quoted at each block.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

-- (S341_VIEW: a mutated copy of the view, for the regression-cover check)
local VIEW_FILE = os.getenv("S341_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6, SPD 6, POW 2/1
local RAIDER = "Boneclaw Raider" -- Dash, Nimble; hp 12, SPD 6
local MINDCAGE = "Liastrum Mindcage" -- Single Minded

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

-- the activation as it stands at its activation-start swift window: on_activation_start (Dash's and Single Minded's
-- set_flag) has not fired yet (actions.lua: the enemy_activation_start window opens before it)
local function before_start_triggers(uid)
    local act = State.current_activation
    assert(act and act.unit_id == uid, "PRECONDITION: " .. uid .. " active")
    act.dash_available = false
    act.dash_used = false
    act.single_minded = false
    act.start_triggers_pending = true
end

-- =====================================================================
-- R1 (G0-01, g003p1 decided the game): Dash ("During this unit's activation, it may perform a free move.") is the
-- activating unit's at its own activation-start window too, before the set_flag raises `dash_available`.
-- =====================================================================
describe("S341 R1: the activating Dash unit's free move at its activation-start window", function()
    before_each(fresh)
    after_each(teardown)

    it("R1. a Dash enemy out of charge reach but within Dash + charge: its reach context has the free move", function()
        card_unit("r", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("m", "player1", { 0, 1, 9.5 }, MASHR)
        activate("r")
        before_start_triggers("r")
        assert.is_false(Actions.has_free_move(), "PRECONDITION: the engine's flag is not raised yet")
        local AV = view("player1")
        local c = AV.reach_ctx("r")
        assert.is_true(c.free)
        local n = AV.moves_left("r")
        assert.are.equal(3, n)
    end)

    it("R1. the activation-start stakes (Lobotomy's guard input) name the unit it can attack", function()
        card_unit("r", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("m", "player1", { 0, 1, 9.5 }, MASHR)
        activate("r")
        before_start_triggers("r")
        local AV = view("player1")
        local d =
            { player_key = "player1", type = "swift_window", context = { window_type = "enemy_activation_start" } }
        local st = AV.activation_stakes(d, d.context, { unit_id = "r" })
        assert.is_table(st)
        assert.are.same({ AV.code("m") }, st.activation.can_attack, AV.json(st.activation))
    end)

    it("R1 control. Dash already used this activation: no free move", function()
        card_unit("r", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("m", "player1", { 0, 1, 9.5 }, MASHR)
        activate("r")
        before_start_triggers("r")
        State.current_activation.dash_used = true
        local AV = view("player1")
        assert.is_false(AV.reach_ctx("r").free)
        assert.are.equal(2, (AV.moves_left("r")))
    end)

    it("R1 control. a unit without Dash at the same window: no free move", function()
        card_unit("r", "player2", { 0, 1, -8 }, MASHR)
        card_unit("m", "player1", { 0, 1, 9.5 }, MASHR)
        activate("r")
        before_start_triggers("r")
        local AV = view("player1")
        assert.is_false(AV.reach_ctx("r").free)
    end)

    it("R1 control. after the start (the window closed), a Dash flag never raised stays closed", function()
        card_unit("r", "player2", { 0, 1, -8 }, RAIDER)
        card_unit("m", "player1", { 0, 1, 9.5 }, MASHR)
        activate("r")
        State.current_activation.dash_available = false
        State.current_activation.start_triggers_pending = nil
        local AV = view("player1")
        assert.is_false(AV.reach_ctx("r").free)
    end)
end)

-- =====================================================================
-- R16 (G0-04, g000p2: RACE "up to 48", HUSKS "in claim range after moves" after an attack under Single Minded):
-- "During this unit's activation, it can only perform either move or attack actions." (SKILL_DB Single Minded)
-- =====================================================================
describe("S341 R16: an activation committed to attacks under Single Minded has no moves left", function()
    before_each(fresh)
    after_each(teardown)

    it("R16. sm_choice 'attack': 0 moves", function()
        card_unit("u", "player1", { 0, 1, 0 }, MINDCAGE)
        activate("u")
        local act = State.current_activation
        act.single_minded = true
        act.sm_choice = "attack"
        act.sm_free_used = true
        act.ap_remaining = 1
        local AV = view("player1")
        assert.are.equal(0, (AV.moves_left("u")))
    end)

    it("R16 control. sm_choice 'move': its AP and nothing taken off", function()
        card_unit("u", "player1", { 0, 1, 0 }, MINDCAGE)
        activate("u")
        local act = State.current_activation
        act.single_minded = true
        act.sm_choice = "move"
        act.sm_free_used = true
        act.ap_remaining = 1
        local AV = view("player1")
        assert.are.equal(1, (AV.moves_left("u")))
    end)
end)

-- =====================================================================
-- R10 (V1, g009p1: Liastrum Stride's granted move stopped 3x on "free hit, kill 100%"): Liastrum Stride's grant
-- moves "without provoking retaliation" (spells.lua no_retaliation; the decision's context.no_retaliation).
-- =====================================================================
describe("S341 R10: 'move toward' under a no-retaliation grant draws no free-hit stop", function()
    before_each(fresh)
    after_each(teardown)

    local function board(no_ret)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 1)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("m", "e"), "PRECONDITION: engaged")
        State.pending_decision = {
            id = 47,
            type = "action_granted_move",
            player_key = "player1",
            context = { unit_id = "m", max_inches = 6, no_retaliation = no_ret },
        }
        return view("player1")
    end

    local function free_hit_stop(res)
        for _, s in ipairs(res.stops or {}) do
            local t = type(s) == "table" and tostring(s.text) or tostring(s)
            if t:find("free hit", 1, true) then
                return t
            end
        end
        return nil
    end

    it("R10. Liastrum Stride's grant: no free-hit stop", function()
        local AV = board(true)
        local res = AV.query({ op = "toward", unit = AV.code("m"), target = { 0, -6 } })
        assert.is_table(res, "no reply")
        assert.is_number(res.x, AV.json(res))
        assert.is_nil(free_hit_stop(res), AV.json(res))
    end)

    it("R10 control. a grant that provokes: the free-hit stop stays", function()
        local AV = board(nil)
        local res = AV.query({ op = "toward", unit = AV.code("m"), target = { 0, -6 } })
        assert.is_number(res.x, AV.json(res))
        assert.is_string(free_hit_stop(res), AV.json(res))
    end)
end)

-- =====================================================================
-- R3 (G0-02, g000p2 / g002p1 / g003p2: BEST SHOTS "kill 100%" for an attacker whose move out of an engagement draws a
-- free hit that can kill it first) and R4 (G0-03, g003p2: the kill plan's step whose leaving free hit kills its unit
-- 93%). Rules 6.6: each engaged enemy gets a free hit BEFORE the unit moves away.
-- =====================================================================
describe("S341 R3/R4: free hits drawn before the attack", function()
    before_each(fresh)
    after_each(teardown)

    local function board(engaged)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 2)
        card_unit("e1", "player2", { 0, 1, engaged and 1.6 or 12 }, MASHR)
        card_unit("e2", "player2", { 0, 1, -6 }, MASHR, 1)
        Engagement.update()
        assert.are.equal(engaged, Engagement.is_engaged_with("m", "e1"), "PRECONDITION: engagement")
        return view("player1")
    end

    local function row_of(AV, a, t)
        for _, r in ipairs(AV.shot_rows("player1", { "e1", "e2", "m" })) do
            if r.unit == AV.code(a) and r.target == AV.code(t) then
                return r
            end
        end
        return nil
    end

    it("R3. the shot row counts the chance the attacker falls to the free hit first", function()
        local AV = board(true)
        local r = row_of(AV, "m", "e2")
        assert.is_table(r, "no row")
        assert.are_not.equal("now", r.via)
        assert.are.same({ AV.code("e1") }, r.free_hits)
        local falls = AV.free_hits_kill("m", { AV.code("e1") })
        assert.is_true(falls > 0.1 and falls < 1, tostring(falls))
        assert.are.equal(AV.pct_n(falls), r.falls_first)
        assert.is_true(r.kill_if_stands > r.kill, AV.json(r))
        -- the kill is the chance it stands times its own
        assert.is_true(math.abs(r.kill - r.kill_if_stands * (1 - falls)) <= 1.01, AV.json(r))
    end)

    it("R3 control. not engaged: no free hits, the kill as before", function()
        local AV = board(false)
        local r = row_of(AV, "m", "e2")
        assert.is_table(r, "no row")
        assert.is_nil(r.free_hits)
        assert.is_nil(r.falls_first)
        assert.is_nil(r.kill_if_stands)
    end)

    it("R4. the kill plan's step says its free hits can defeat its unit before it attacks", function()
        local AV = board(true)
        local kp = AV.kill_plan("e2")
        assert.is_table(kp)
        local falls = AV.free_hits_kill("m", { AV.code("e1") })
        assert.truthy(
            kp.text:find(
                "the free hits from " .. AV.code("e1") .. " defeat " .. AV.code("m") .. " before it attacks: ",
                1,
                true
            ),
            kp.text
        )
        assert.truthy(
            kp.text:find("before it attacks: " .. AV.pct_n(falls) .. "%; if it falls to them: kill 0%", 1, true),
            kp.text
        )
    end)

    it("R4 control. not engaged: no such words", function()
        local AV = board(false)
        local kp = AV.kill_plan("e2")
        assert.is_table(kp)
        assert.is_nil(kp.text:find("before it attacks:", 1, true), kp.text)
    end)
end)

-- =====================================================================
-- R6 (G0-11 g002p2, A14 g006p1: "denies the claim (engaged with E now)"; the claimer shifted / walked out and claimed).
-- Rules 6.5 Shift (2 AP): "Does NOT provoke retaliation"; Endgame.can_claim_relic: within 1", not engaged, no enemy
-- within 1".
-- =====================================================================
describe("S341 R6: an engagement-only deny says the claimer can still leave and claim", function()
    before_each(fresh)
    after_each(teardown)

    local function board(claimer_exhausted)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("c", "player2", { 0, 1, 0 }, MASHR)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("far", "player1", { 0, 1, 20 }, MASHR)
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local rc = Movement.base_radius_of(State.units.c)
        local rm = Movement.base_radius_of(State.units.m)
        local x1 = hr + rc + 0.5
        State.units.c.position = { Movement.to_tts(x1), 1.1, 0 }
        State.units.m.position = { Movement.to_tts(x1 + rc + rm + 0.3), 1.1, 0 }
        State.units.m.exhausted = true
        State.units.far.exhausted = true
        State.units.c.exhausted = claimer_exhausted or nil
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("m", "c"), "PRECONDITION: engaged")
        return view("player1")
    end

    it("R6. a claimer still to act: 'held only if it does not shift out'", function()
        local AV = board(false)
        local dn = AV.husk_deny("husk_1", { "c" })
        assert.are.equal(1, #dn, AV.json(dn))
        assert.truthy(dn[1]:find("engaged with " .. AV.code("c") .. " now", 1, true), dn[1])
        assert.truthy(
            dn[1]:find("; held only if " .. AV.code("c") .. " does not shift out (2 AP, no free hit)", 1, true),
            dn[1]
        )
    end)

    it("R6. the claimer's walk out is named with its free hit when it has no 2 AP for a shift", function()
        board(false)
        activate("c")
        State.current_activation.ap_remaining = 1
        local AV = view("player1")
        local dn = AV.husk_deny("husk_1", { "c" })
        assert.truthy(
            dn[1]:find(
                "held only if " .. AV.code("c") .. " does not walk out (free hit from " .. AV.code("m") .. ": kill ",
                1,
                true
            ),
            dn[1]
        )
    end)

    it("R6 control. an exhausted claimer: the deny holds, no such words", function()
        local AV = board(true)
        local dn = AV.husk_deny("husk_1", { "c" })
        assert.are.same({ AV.code("m") .. " (engaged with " .. AV.code("c") .. " now)" }, dn)
    end)
end)

-- =====================================================================
-- R17 (V8, g009p1): Teleport ("Place this unit anywhere on the battlefield.", 2 AP; Umbral Cloak) denies any claim.
-- =====================================================================
describe("S341 R17: a Teleport holder still to act denies every husk", function()
    before_each(fresh)
    after_each(teardown)

    local function board(exhausted)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 0, 1, 1.2 }, MASHR)
        card_unit("t", "player2", { 0, 1, 26 }, MASHR, nil, { { name = "Teleport", level = 1 } })
        State.units.t.exhausted = exhausted or nil
        assert.truthy(EffectRegistry.has_skill("t", "Teleport"), "PRECONDITION: Teleport live")
        return view("player1")
    end

    it("R17. a Teleport holder far away denies the claim", function()
        local AV = board(false)
        local dn = AV.husk_deny("husk_1", { "m" })
        assert.are.same({ AV.code("t") .. " (Teleport: anywhere on the battlefield, 2 AP)" }, dn)
    end)

    it("R17 control. exhausted: it denies nothing", function()
        local AV = board(true)
        assert.are.same({}, AV.husk_deny("husk_1", { "m" }))
    end)

    it("R17 control. active with 1 AP left: no Teleport", function()
        board(false)
        activate("t")
        State.current_activation.ap_remaining = 1
        local AV = view("player1")
        assert.are.same({}, AV.husk_deny("husk_1", { "m" }))
    end)
end)

-- =====================================================================
-- R18 (V9, g011p2: CARRIERS "your claim NOT denied (nearest of theirs E7 (1.3" from the husk))" while E7 could step
-- in): the line says "now" and who of that side can still move within 1" this round.
-- =====================================================================
describe("S341 R18: a carrier's husk 'NOT denied now', with who could still step in", function()
    before_each(fresh)
    after_each(teardown)

    it("R18. an enemy carrier, its ally 1.3 inch off with moves left: named", function()
        card_unit("c", "player2", { 0, 1, 0 }, MASHR)
        card_unit("e7", "player2", { 0, 1, 3.2 }, MASHR)
        card_unit("m", "player1", { 0, 1, -12 }, MASHR)
        State.units.c.attachments = { { name = "Umbral Cloak", card_type = "relic" } }
        local AV = view("player1")
        local t = AV.carrier_spot_text("c")
        assert.is_string(t)
        assert.truthy(t:find("your claim NOT denied now (nearest of theirs " .. AV.code("e7"), 1, true), t)
        assert.truthy(t:find("; " .. AV.code("e7") .. ' could move within 1" of it this round', 1, true), t)
    end)

    it("R18 control. that ally exhausted: 'now', and no one could step in", function()
        card_unit("c", "player2", { 0, 1, 0 }, MASHR)
        card_unit("e7", "player2", { 0, 1, 3.2 }, MASHR)
        card_unit("m", "player1", { 0, 1, -12 }, MASHR)
        State.units.e7.exhausted = true
        local AV = view("player1")
        local t = AV.carrier_spot_text("c")
        assert.truthy(t:find("NOT denied now (nearest", 1, true), t)
        assert.is_nil(t:find("could move within", 1, true), t)
    end)
end)

-- =====================================================================
-- R19 (A6, g004p1 R6: SPELLS IN HAND kept three rows by worth and cut E4, the only kill, an Empower one). Empower
-- Spell (Conclave Scholar): +N damage on each spell cast in its activation.
-- =====================================================================
describe("S341 R19: a row the Empower unit's activation makes a kill outranks worth", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("s", "player1", { -6, 1, -6 }, "Conclave Scholar")
        card_unit("e1", "player2", { -2, 1, 3 }, RAIDER, 10)
        card_unit("e2", "player2", { 0, 1, 3 }, RAIDER, 10)
        card_unit("e3", "player2", { 2, 1, 3 }, RAIDER, 10)
        card_unit("e4", "player2", { 0, 1, 5 }, MASHR, 3)
        activate("m")
        State.players.player1.hand = { "Liastrum Discharge" }
        assert.is_true(Combat.defeat_mastery(RAIDER) > Combat.defeat_mastery(MASHR), "PRECONDITION: worth order")
        return view("player1")
    end

    it("R19. the Empower kill is kept within the three rows", function()
        local AV = board()
        local rows = AV.spell_sums("player1", { "e1", "e2", "e3", "e4", "m", "s" }, { me = { need = 1 } })
        assert.are.equal(3, #rows, AV.json(rows))
        assert.are.equal(AV.code("e4"), rows[1].target, AV.json(rows))
        assert.truthy(rows[1].text:find(", a kill)", 1, true), rows[1].text)
    end)

    it("R19 control. no Empower unit: the rows by worth, the Mashr cut", function()
        local AV = board()
        State.units.s.exhausted = true
        local rows = AV.spell_sums("player1", { "e1", "e2", "e3", "e4", "m", "s" }, { me = { need = 1 } })
        assert.are.equal(3, #rows, AV.json(rows))
        for _, r in ipairs(rows) do
            assert.are_not.equal(AV.code("e4"), r.target)
        end
    end)
end)

-- =====================================================================
-- R20 (V5, g008p1: Ring of Time handed off the only Empower Scholar; Spell Recall went with it). An item's skills are
-- its bearer's. Empower Spell: "During this unit's activation, whenever a unit suffers damage from a spell you play,
-- it suffers 1 extra damage."
-- =====================================================================
describe("S341 R20: the swap row says which skills move with the item", function()
    before_each(fresh)
    after_each(teardown)

    it("R20. Ring of Time from the Empower Scholar: Spell Recall moves, flagged", function()
        card_unit("s", "player1", { 0, 1, 0 }, "Conclave Scholar")
        card_unit("g", "player1", { 2, 1, 0 }, MASHR)
        assert.truthy(EffectRegistry.has_skill("s", "Empower Spell"), "PRECONDITION: Empower")
        local AV = view("player1")
        stub(Phases, "_get_swap_options", function()
            return {}
        end)
        local notes = AV.swap_skill_notes("player1", "s", 1, "Ring of Time", "g")
        assert.are.equal(1, #notes, AV.json(notes))
        assert.truthy(
            notes[1]:find(
                AV.code("s") .. " loses Spell Recall (Ring of Time), " .. AV.code("g") .. " gains it",
                1,
                true
            ),
            notes[1]
        )
        assert.truthy(notes[1]:find("gets no Empower Spell", 1, true), notes[1])
    end)

    it("R20. an exchange: the item taken back's skills move the other way", function()
        card_unit("s", "player1", { 0, 1, 0 }, MASHR)
        card_unit("g", "player1", { 2, 1, 0 }, MASHR)
        local AV = view("player1")
        stub(Phases, "_get_swap_options", function()
            return { { give_name = "Ring of Time", take_name = "Everlasting Heart" } }
        end)
        local notes = AV.swap_skill_notes("player1", "s", 1, "Ring of Time", "g")
        assert.are.equal(2, #notes, AV.json(notes))
        assert.truthy(
            notes[2]:find(
                AV.code("g") .. " loses Regeneration (Everlasting Heart), " .. AV.code("s") .. " gains it",
                1,
                true
            ),
            notes[2]
        )
        assert.is_nil(notes[1]:find("Empower", 1, true), notes[1])
    end)

    it("R20. the partner row of a deploy swap carries the note", function()
        State.current_phase = "deploy"
        card_unit("s", "player1", { 0, 1, 0 }, "Conclave Scholar")
        card_unit("g", "player1", { 2, 1, 0 }, MASHR)
        assert.is_true(EffectRegistry.equip_attachment("s", "Ring of Time") ~= false, "PRECONDITION: equipped")
        local AV = view("player1")
        local d = {
            type = "deploy_swap_target",
            player_key = "player1",
            context = {
                source_id = "s",
                attachment_index = 1,
                attachment_name = "Ring of Time",
                valid_targets = { { unit_id = "g" } },
            },
        }
        local row = nil
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d }) or {}) do
            if o.kind == "swap" then
                row = o
            end
        end
        assert.is_table(row)
        assert.truthy(row.label:find(AV.code("s") .. " loses Spell Recall (Ring of Time)", 1, true), row.label)
    end)

    it("R20 control. an item with no skill: no note", function()
        card_unit("s", "player1", { 0, 1, 0 }, MASHR)
        card_unit("g", "player1", { 2, 1, 0 }, MASHR)
        local AV = view("player1")
        stub(Phases, "_get_swap_options", function()
            return {}
        end)
        assert.are.same({}, AV.swap_skill_notes("player1", "s", 1, "Healing Light", "g"))
    end)
end)

-- =====================================================================
-- R30 (G0-17, g000p2: "the defeat of any of M5 2 takes it to 40" hid the +10 claim the defeat opens).
-- =====================================================================
describe("S341 R30: ONE DEFEAT names the claim a defeat opens", function()
    before_each(fresh)
    after_each(teardown)

    it("R30. a sole denier's defeat: worth and the claim it opens", function()
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local re = Movement.base_radius_of(State.units.e)
        local rm = Movement.base_radius_of(State.units.m)
        State.units.e.position = { Movement.to_tts(hr + re + 0.5), 1.1, 0 }
        State.units.m.position = { -Movement.to_tts(hr + rm + 0.5), 1.1, 0 }
        local worth = Combat.defeat_mastery(MASHR)
        State.players.player2.mastery = 40 - worth - 10
        local AV = view("player1")
        local sd = AV.sole_denier("m")
        assert.is_table(sd, "PRECONDITION: M is the husk's only blocker")
        assert.are.equal(10, sd.gain)
        local race = AV.race("player1", { "e", "m" }, {})
        local od = race.me.one_defeat
        assert.is_table(od, AV.json(race.opp))
        assert.truthy(
            od.text:find(AV.code("m") .. " " .. worth .. " (+10 from the claim its defeat opens)", 1, true),
            od.text
        )
    end)
end)

-- =====================================================================
-- R39 (V10, g011p1: "E5 absorbs 3 damage ... it takes 4 off E1, suffering 3" read as a contradiction).
-- =====================================================================
describe("S341 R39: the absorb line leads with the share it takes off the target", function()
    before_each(fresh)
    after_each(teardown)

    local function line(dmg)
        card_unit("T", "player1", { 0, 1, 0 }, MASHR, 6)
        card_unit("M", "player1", { 1.6, 1, 0 }, "Akhenzan Shieldmage", 12) -- Resistance 1
        local AV = view("player1")
        return AV.opp_answer_text({
            type = "damage_absorb",
            player_key = "player1",
            context = { bearer_id = "M", target_id = "T", damage = dmg, source_label = "Protection Lv 1" },
        }, "me", { absorb = true }, "me {..}"),
            AV
    end

    it("R39. its reductions lower what it suffers: share first, then what it suffers", function()
        local w = line(4)
        assert.truthy(w:find("absorbs 4 of the damage for ", 1, true), w)
        assert.truthy(w:find("(Protection Lv 1; it suffers 3 after its reductions)", 1, true), w)
        assert.is_nil(w:find("absorbs 3", 1, true), w)
    end)
end)

-- =====================================================================
-- R46 (G0-22, g001p2: Chimer Improvement cast for Berserk at 7/12; "no ally at half health" came only at the mode
-- prompt). Chimer Improvement: "Choose an ally. During this activation, it gains Resistance 2 or Berserk 2."
-- =====================================================================
describe("S341 R46: the Chimer Improvement cast row carries its Berserk note", function()
    before_each(fresh)
    after_each(teardown)

    local function menu_row(AV, card)
        AV.bot_answers = function()
            return { { label = "end activation", value = "end" } }
        end
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "a" } }
        for _, o in ipairs(AV.options({ pk = "player1", kind = "decision", decision = d })) do
            if o.kind == "spell" and o.card == card then
                return o
            end
        end
        return nil
    end

    it("R46. no ally at half health: the cast row says Berserk gives nothing now", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        activate("a")
        State.players.player1.hand = { "Chimer Improvement" }
        local AV = view("player1")
        local row = menu_row(AV, "Chimer Improvement")
        assert.is_table(row, "PRECONDITION: castable")
        assert.truthy(
            row.label:find("Berserk 2 gives +2 POW now to: none, no ally at half health or lower", 1, true),
            row.label
        )
        -- one bracket level (core.py's label match strips one trailing "(...)")
        local tail = row.label:match("%((.*)%)$")
        assert.is_string(tail, row.label)
        assert.is_nil(tail:find("[()]"), row.label)
    end)

    it("R46. an ally at half health is named", function()
        card_unit("a", "player1", { 0, 1, 0 }, MASHR, 3)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        activate("a")
        State.players.player1.hand = { "Chimer Improvement" }
        local AV = view("player1")
        local row = menu_row(AV, "Chimer Improvement")
        assert.truthy(row.label:find("now to: " .. AV.code("a"), 1, true), row.label)
    end)
end)

-- =====================================================================
-- R35 (V12, g011p1: GAINS "kill 45%" for M10/M11 on E1 with no "while E5 absorbs", E5 Lobotomized this activation).
-- Lobotomy: "loses all abilities until the end of the activation." Protection (Akhenzan Shieldmage): "N times per
-- activation, this unit may absorb damage that would be dealt to a nearby ally."
-- =====================================================================
describe("S341 R35: an absorber lost to Lobotomy this activation counts for later units' attacks", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("a", "player1", { -14, 1, -14 }, MASHR)
        card_unit("b", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e1", "player2", { 0, 1, 1.6 }, MASHR, 2)
        card_unit("e5", "player2", { 1.4, 1, 2.6 }, "Akhenzan Shieldmage")
        activate("a")
        assert.is_true(EffectRegistry.lose_abilities("e5"), "PRECONDITION: Lobotomy's loss")
        return view("player1")
    end

    it("R35. the later unit's row names E5's absorb", function()
        local AV = board()
        assert.are.equal(0, AV.live_level("e5", "Protection"), "PRECONDITION: lost now")
        local abs = AV.protection_absorbers("e1", true)
        assert.are.equal(1, #abs, AV.json(abs))
        assert.is_true(abs[1].back_later)
        assert.are.equal(0, abs[1].left)
        local row = nil
        for _, r in ipairs(AV.shot_rows("player1", { "a", "b", "e1", "e5" })) do
            if r.unit == AV.code("b") and r.target == AV.code("e1") then
                row = r
            end
        end
        assert.is_table(row, "no row")
        assert.are.same({ AV.code("e5") }, row.absorbers, AV.json(row))
    end)

    it("R35 control. the plain reading (the activation now) does not count it", function()
        local AV = board()
        assert.are.same({}, AV.protection_absorbers("e1"))
    end)
end)

-- =====================================================================
-- R36 (V15, g010p2: "E3 has 2 more attacks after this one (2 AP left)", source unsaid; an unused Single Minded free
-- attack not counted). Single Minded: "It may perform a free action of that kind."
-- =====================================================================
describe("S341 R36: the attacks after this one count Single Minded's free attack and name it", function()
    before_each(fresh)
    after_each(teardown)

    local function board(free_used)
        card_unit("u", "player1", { 0, 1, 0 }, MINDCAGE)
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR)
        activate("u")
        local act = State.current_activation
        act.single_minded = true
        act.sm_choice = "attack"
        act.sm_free_used = free_used
        act.ap_remaining = 1
        return view("player1")
    end

    it("R36. a paid attack now, the free one unused: AP + 1, named", function()
        local AV = board(false)
        local n, w = AV.more_attacks("u", "e")
        assert.are.equal(2, n, w)
        assert.truthy(w:find("(1 AP left, and Single Minded's free attack)", 1, true), w)
    end)

    it("R36. the free attack used: AP only, said so", function()
        local AV = board(true)
        local n, w = AV.more_attacks("u", "e")
        assert.are.equal(1, n, w)
        assert.truthy(w:find("(1 AP left; Single Minded's free attack used)", 1, true), w)
    end)
end)

-- =====================================================================
-- R32 (G0-19 g003p1, V7 g009p2: "no skill 'Graft' at this menu" with no reason; NOT OFFERED listed spells only).
-- Graft: "Banish a unit from your hand or discard pile: another ally you own within 3 inches performs an action".
-- =====================================================================
describe("S341 R32: an action skill the menu leaves out is NOT OFFERED with the engine's reason", function()
    before_each(fresh)
    after_each(teardown)

    local function menu(AV)
        AV.bot_answers = function()
            return { { label = "end activation", value = "end" } }
        end
        local d = { type = "action_choose_action", player_key = "player1", context = { unit_id = "g" } }
        AV.options({ pk = "player1", kind = "decision", decision = d })
        return d
    end

    it("R32. Graft with no ally within 3 inches: gated, the engine's reason", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Chimer Fleshgrafter")
        card_unit("far", "player1", { 0, 1, 12 }, MASHR)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        activate("g")
        State.players.player1.discard = { MASHR }
        local chk = APSkills.can_use_skill("g", "Graft")
        assert.is_false(chk.valid, "PRECONDITION: refused")
        local AV = view("player1")
        menu(AV)
        local row = nil
        for _, g in ipairs(AV.cur.gated or {}) do
            if g.label == "skill Graft" then
                row = g
            end
        end
        assert.is_table(row, AV.json(AV.cur.gated))
        assert.are.equal("skill", row.kind)
        assert.are.equal(chk.reason, row.reason)
    end)

    it("R32 control. Graft legal (an ally within 3 inches, a card to banish): offered, not gated", function()
        card_unit("g", "player1", { 0, 1, 0 }, "Chimer Fleshgrafter")
        card_unit("near", "player1", { 0, 1, 2 }, MASHR)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        activate("g")
        State.players.player1.discard = { MASHR }
        assert.is_true(APSkills.can_use_skill("g", "Graft").valid, "PRECONDITION: legal")
        local AV = view("player1")
        menu(AV)
        for _, g in ipairs(AV.cur.gated or {}) do
            assert.are_not.equal("skill Graft", g.label)
        end
    end)
end)

-- =====================================================================
-- R8 (A17, g007p1: the stop at a charge's landing said "The game is level ... worth taking"; after the charge the
-- same line read "the husk it leaves: E4 or E2 can claim it this End Phase (+10): swing 40"). A relic carrier's
-- defeat leaves a husk where it falls; a claim gives +10 (rules 12).
-- =====================================================================
describe("S341 R8: a probed landing's exposure stop counts the husk the carrier leaves there", function()
    before_each(fresh)
    after_each(teardown)

    local function board(enemy_mastery)
        card_unit("m", "player1", { 0, 1, -8 }, MASHR, 2)
        card_unit("e", "player2", { 0, 1, 6.6 }, MASHR)
        State.units.m.attachments = { { name = "Ring of Time" } }
        State.players.player2.mastery = enemy_mastery
        local AV = view("player1")
        AV.losing_risk_words = function()
            return AV.LEVEL_RISK_WORDS
        end
        return AV
    end

    it("R8. the husk it leaves at the landing, and the enemy's total at 40: said, no 'worth taking'", function()
        local worth = Combat.defeat_mastery(MASHR)
        local AV = board(40 - worth - 10)
        -- (step 12 fix round, REVIEW12 L3: at a probed point the clause waits for AV.exposure_husk, as a raised stop
        -- reads it)
        local x = AV.exposure_husk(AV.exposure("m", 0, 5))
        assert.is_table(x)
        assert.is_table(x.husk, x.text)
        assert.are.equal(worth + 10, x.husk.enemy_gain)
        assert.truthy(x.text:find("and the husk it leaves", 1, true), x.text)
        AV._exp_cache = nil
        local st = AV.exposure_stop("m", { 0, 1.1, 5 }, 0, { kind = "move", attack = true })
        assert.is_table(st, "a stop")
        assert.is_true(st.husk_win)
        assert.truthy(st.text:find("take the enemy to 40 (40 wins at the End Phase", 1, true), st.text)
        assert.is_nil(st.text:find("worth taking", 1, true), st.text)
    end)

    it("R8 control. the enemy far from 40: the husk named, the risk words kept", function()
        local AV = board(0)
        local st = AV.exposure_stop("m", { 0, 1.1, 5 }, 0, { kind = "move", attack = true })
        assert.is_table(st, "a stop")
        assert.is_nil(st.husk_win)
        assert.truthy(st.text:find("and the husk it leaves", 1, true), st.text)
        assert.truthy(st.text:find("worth taking", 1, true), st.text)
    end)
end)

-- =====================================================================
-- R21 (G0-16, g001p1: the 'move toward E4' stop gave the path ratio and EXPOSURE, not the Hazardous 3 crossing; '!'
-- then took 3 damage). Bot.hazard_cost stubbed: the move part 3, no stay part.
-- =====================================================================
describe("S341 R21: a stopped 'move toward' leg names its Hazardous crossing", function()
    before_each(fresh)
    after_each(teardown)

    local function board(other_stop)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        stub(Bot, "hazard_cost", function()
            return 3, 0
        end)
        AV.move_stops = function()
            if other_stop then
                return { 'M1\'s way there is 9.0" by path, 5.0" in a straight line' }, {}
            end
            return {}, {}
        end
        return AV
    end

    local function hz(res)
        for _, s in ipairs(res.stops or {}) do
            local t = type(s) == "table" and tostring(s.text) or tostring(s)
            if t:find("crosses Hazardous terrain on the way", 1, true) then
                return t
            end
        end
        return nil
    end

    it("R21. a stopped leg: the crossing is named with the damage", function()
        local AV = board(true)
        local res = AV.query({ op = "toward", unit = AV.code("m"), target = AV.code("e") })
        assert.is_number(res.x, AV.json(res))
        local t = hz(res)
        assert.is_string(t, AV.json(res))
        assert.truthy(t:find("3 damage as it enters (hp 6 -> 3)", 1, true), t)
    end)

    it("R21 control. no other stop: the crossing makes none", function()
        local AV = board(false)
        local res = AV.query({ op = "toward", unit = AV.code("m"), target = AV.code("e") })
        assert.is_number(res.x, AV.json(res))
        assert.is_nil(res.stops, AV.json(res))
    end)
end)

-- =====================================================================
-- R42 (V17, g009p1: the Lobotomy window did not say what it strips). Lobotomy: "a non-Seeker enemy loses all
-- abilities until the end of the activation".
-- =====================================================================
describe("S341 R42: the activation-start window names what Lobotomy would take", function()
    before_each(fresh)
    after_each(teardown)

    local function board(hand)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("r", "player2", { 0, 1, 8 }, RAIDER)
        activate("r")
        State.players.player1.hand = hand
        local AV = view("player1")
        local d = {
            type = "swift_reaction",
            player_key = "player1",
            context = {
                window_type = "enemy_activation_start",
                trigger_context = { unit_id = "r" },
                available_swifts = {},
            },
        }
        local s = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {
            { code = "1", label = "decline", kind = "decline" },
        })
        return type(s) == "table" and table.concat(s, " | ") or tostring(s), AV
    end

    it("R42. Lobotomy in hand: each candidate with its abilities", function()
        local s, AV = board({ "Lobotomy" })
        assert.truthy(
            s:find("LOBOTOMY would take (until the end of that activation), from a non-Seeker enemy: ", 1, true),
            s
        )
        assert.truthy(s:find(AV.code("r") .. " (" .. AV.skills_line("r") .. ")", 1, true), s)
        assert.truthy(AV.skills_line("r"):find("Dash", 1, true), AV.skills_line("r"))
    end)

    it("R42 control. no Lobotomy in hand: no such line", function()
        local s = board({ "Healing Light" })
        assert.is_nil(s:find("LOBOTOMY would take", 1, true), s)
    end)
end)

-- =====================================================================
-- R43 (V18, g009p2: Whispers' discard put Liastrum Stride in the enemy's discard, where Runefold Acquisition replays
-- it). Whispers: "You may choose one of the revealed cards for them to discard." Runefold Acquisition: "play basic or
-- elite spells from your discard pile".
-- =====================================================================
describe("S341 R43: Whispers' discard pick tags what the enemy's Runefold can replay", function()
    before_each(fresh)
    after_each(teardown)

    local function info(runefold)
        State._legacy_effects = { player2 = runefold and { "Runefold Acquisition" } or {} }
        local AV = view("player1")
        local ctx = {
            source = "Whispers from the Epitaph",
            options = {
                { key = "Liastrum Stride", label = "Liastrum Stride" },
                { key = MASHR, label = MASHR },
                { key = "none", label = "Discard none of them", decline = true },
            },
            data = {
                step = "discard",
                caster = "player1",
                opponent = "player2",
                revealed = { "Liastrum Stride", MASHR },
            },
        }
        local d = { type = "ability_choice", player_key = "player1", context = ctx }
        return AV.CHOICE_INFO.ability_choice({ pk = "player1" }, d, ctx)
    end

    it("R43. the enemy holds Runefold Acquisition: the spell is tagged, the unit card is not", function()
        local s = info(true)
        assert.truthy(s:find("Liastrum Stride (their Runefold Acquisition can play it from their discard)", 1, true), s)
        assert.is_nil(s:find(MASHR .. " (their Runefold", 1, true), s)
    end)

    it("R43 control. no Runefold: no tag", function()
        local s = info(false)
        assert.is_nil(s:find("Runefold", 1, true), s)
    end)
end)

-- =====================================================================
-- R41 (V16, g008p1: odds silent that Knockback pushes before the damage). FAQ KNOCKBACK (faq_december2026.md): "is
-- the unit pushed before or after suffering damage? A: Before." Guardian's Aegis: Resistance 1 to allies within 1".
-- =====================================================================
describe("S341 R41: odds say Knockback's push comes before the damage, out of an Aegis aura", function()
    before_each(fresh)
    after_each(teardown)

    local function text(aegis)
        card_unit("a", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("t", "player2", { 0, 1, 1.6 }, MASHR)
        card_unit("g", "player2", { 1.5, 1, 2.2 }, MASHR)
        if aegis then
            assert.is_true(EffectRegistry.equip_attachment("g", "Guardian's Aegis") == true, "PRECONDITION: equipped")
        end
        local AV = view("player1")
        assert.is_true(AV.live_level("a", "Knockback") > 0, "PRECONDITION: Knockback live")
        local o = AV.odds("a", "t")
        return type(o) == "table" and tostring(o.text) or tostring(o), AV
    end

    it("R41. a target inside an Aegis aura: the push-first note", function()
        local s, AV = text(true)
        assert.truthy(
            s:find(
                "Knockback pushes before the damage (FAQ KNOCKBACK): a push out of Guardian's Aegis from "
                    .. AV.code("g"),
                1,
                true
            ),
            s
        )
    end)

    it("R41 control. no aura: no note", function()
        local s = text(false)
        assert.is_nil(s:find("Knockback pushes before the damage", 1, true), s)
    end)
end)

-- =====================================================================
-- R13 (A5, g004p1: EXPOSURE 6% on Polinore, then 18 damage from Ritual of the Bloodfruit and Warana, neither seen
-- played). Ritual: "an ally gets +1 POW, +2 SPD, and +3 ACC"; Warana: "an ally's next attack deals 2 extra damage".
-- =====================================================================
describe("S341 R13: the Seeker's and carriers' EXPOSURE name the enemy list's unseen pumps", function()
    before_each(fresh)
    after_each(teardown)

    local function av()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        local AV = view("player1")
        AV.standard_deck = function(pk)
            if pk == "player2" then
                return { "Ritual of the Bloodfruit", "Ritual of the Bloodfruit", "Warana", "Healing Light" }
            end
            return {}
        end
        return AV
    end

    it("R13. unseen: the list's pumps with copies to come are named", function()
        local AV = av()
        local c = AV.extra_attack_caveat("player2", true)
        assert.is_string(c)
        assert.truthy(
            c:find(
                "its standard list's, not seen played yet: Ritual of the Bloodfruit (more damage or "
                    .. "accuracy on an ally's attack), Warana (more damage or accuracy on an ally's attack)",
                1,
                true
            ),
            c
        )
    end)

    it("R13. a carrier's EXPOSURE carries it", function()
        local AV = av()
        State.units.m.attachments = { { name = "Ring of Time" } }
        local x = AV.exposure("m")
        assert.truthy(x.text:find("not seen played yet: Ritual of the Bloodfruit", 1, true), x.text)
    end)

    it("R13 control. every copy gone: not named; a plain unit's line: not named", function()
        local AV = av()
        State.players.player2.discard = { "Ritual of the Bloodfruit", "Ritual of the Bloodfruit", "Warana" }
        assert.is_nil(AV.extra_attack_caveat("player2", true))
        State.players.player2.discard = {}
        assert.is_nil(AV.extra_attack_caveat("player2", false))
    end)
end)

-- =====================================================================
-- R14 (G0-05, g003p2 / g001p2: kill plans 64% / 80% did not name the enemy's seen Chimer Improvement). Chimer
-- Improvement (swift): "During this activation, an ally gains Resistance 2. (... it suffers 2 fewer damage.)"
-- =====================================================================
describe("S341 R14: the kill plan names a seen Chimer Improvement that could blank it", function()
    before_each(fresh)
    after_each(teardown)

    local function plan(played, echo)
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 3)
        activate("m")
        local AV = view("player1")
        AV.played = { player1 = {}, player2 = played and { ["Chimer Improvement"] = 1 } or {} }
        State.players.player2.echo = echo
        local kp = AV.kill_plan("e")
        assert.is_table(kp)
        return kp.text, AV
    end

    it("R14. seen played, echo for it: the blanked figure", function()
        local s, AV = plan(true, 5)
        assert.truthy(
            s:find(
                "COULD be blanked: the enemy's Chimer Improvement (seen played, a copy to come; its echo 5, "
                    .. "the card 3): Resistance 2 on "
                    .. AV.code("e"),
                1,
                true
            ),
            s
        )
        -- (step 12 fix round, REVIEW12 L1: the blank is one activation's, named)
        local blank = tonumber(
            s:match(
                "each hit of that activation 2 less; cast in step 1's activation %(one cast%): "
                    .. "cumulative kill (%d+)%%"
            )
        )
        local plain = tonumber(s:match("cumulative kill (%d+)%%"))
        assert.is_number(blank, s)
        assert.is_true(blank < plain, s)
    end)

    it("R14 control. not seen played, or no echo for it: no such line", function()
        local s = plan(false, 5)
        assert.is_nil(s:find("COULD be blanked", 1, true), s)
        teardown()
        fresh()
        s = plan(true, 2)
        assert.is_nil(s:find("COULD be blanked", 1, true), s)
    end)
end)

-- =====================================================================
-- R9 (V4, g008p1: "[OPP] ability_choice -> replay" was all the seat saw of Expropriate's replay; read as Reclaim
-- Spell). Expropriate: the cancelled spell may be played by its caster "without spending echo".
-- =====================================================================
describe("S341 R9: the opponent's Expropriate replay answer names the card", function()
    before_each(fresh)
    after_each(teardown)

    it("R9. replay: the card named, free, back to its owner's discard", function()
        local AV = view("player1")
        local d = {
            type = "ability_choice",
            player_key = "player2",
            context = {
                source = "Expropriate",
                card_name = "Expropriate",
                options = {
                    { key = "replay", label = "Play Twin Flames (no echo)" },
                    { key = "decline", label = "Decline" },
                },
                data = { spell = "Twin Flames", owner = "player1", caster = "player1" },
            },
        }
        local w = AV.opp_answer_text(d, "replay", "replay", "replay")
        assert.truthy(
            w:find("Expropriate: plays Twin Flames (the cancelled spell) itself, without spending echo", 1, true),
            w
        )
        local w2 = AV.opp_answer_text(d, "decline", "decline", "decline")
        assert.are.equal("Expropriate: does not play Twin Flames", w2)
    end)
end)

-- =====================================================================
-- R22 (A3, g004p2: "M4 leaves husk_6's 1" (0.2" -> 7")" stopped a walk that starts and ends outside that 1").
-- =====================================================================
describe("S341 R22: a later leg's husk-leave is read from where the walk started", function()
    before_each(fresh)
    after_each(teardown)

    local function check(start_z)
        State.husks = { husk_1 = { position = { 0, 1, 0 }, active = true } }
        card_unit("m", "player1", { 0, 1, start_z }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        activate("m")
        local AV = view("player1")
        local hr = Endgame.husk_radius(State.husks.husk_1)
        local r = Movement.base_radius_of(State.units.m)
        local fz = hr + r + 0.3 -- leg 1's landing: inside the husk's 1"
        local res = AV.query({ op = "check_move", unit = AV.code("m"), target = { 0, fz + 5 }, from = { 0, fz } })
        return res, AV
    end

    local function leaves(res)
        local w = tostring(res.warning or "")
        for _, s in ipairs(res.stops or {}) do
            w = w .. " | " .. (type(s) == "table" and tostring(s.text) or tostring(s))
        end
        return w:find("leaves husk_1's 1\"", 1, true) ~= nil, w
    end

    it("R22. the walk starts outside the husk's 1\": no husk-leave on its later leg", function()
        local res, AV = check(-7)
        assert.is_true(res.valid, AV.json(res))
        local hit, w = leaves(res)
        assert.is_false(hit, w)
    end)

    it("R22 control. the walk starts inside it: the later leg's leave is said", function()
        local hr = Endgame.husk_radius({ position = { 0, 1, 0 } })
        local res, AV = check(-(hr + 0.9))
        assert.is_true(res.valid, AV.json(res))
        local hit, w = leaves(res)
        assert.is_true(hit, w)
    end)
end)

-- =====================================================================
-- R25 (A15, g006p2: 'move to reach E3 ranged' refused on a tall-block overlap, no other spot and no way out given).
-- AB.attack_spot / AB.toward / AB.route stubbed: the shape of that moment.
-- =====================================================================
describe("S341 R25: a boxed-in reach refusal gives the way out", function()
    before_each(fresh)
    after_each(teardown)

    local function board(toward)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 10, 1, 10 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.attack_spot = function()
            return nil, "destination overlaps the tall block @(0.9,8.6) of Starcast Halls"
        end
        AV.toward = toward
        AV.route = function()
            return { len = 14.3, pts = { { 0, 0 }, { 3, 4 }, { 10, 10 } } }
        end
        return AV
    end

    it("R25. nothing nearer: 'boxed in' with the route's length, first bend and moves left", function()
        local AV = board(function()
            return { error = "no legal point toward it", moved = 0 }
        end)
        local r = AV.reach_point("m", "e")
        assert.is_string(r.error, AV.json(r))
        assert.truthy(
            r.error:find(
                "boxed in: no legal point nearer "
                    .. AV.code("e")
                    .. " within this move; the way to "
                    .. 'it is 14.3" by path (via (3,4)) (2 moves left at SPD 6)',
                1,
                true
            ),
            r.error
        )
    end)

    it("R25 control. a nearer point exists: offered, no 'boxed in'", function()
        local AV = board(function()
            return { x = 4, z = 4, moved = 5.6, left = 8 }
        end)
        local r = AV.reach_point("m", "e")
        assert.is_string(r.error, AV.json(r))
        assert.truthy(r.error:find("the nearest legal point toward", 1, true), r.error)
        assert.is_nil(r.error:find("boxed in", 1, true), r.error)
    end)
end)

-- =====================================================================
-- R5 (G0-18, g002p1: Graft's ally pick gave no warning that the engaged 1-hp ally's ranged attack draws a lethal free
-- hit; the warning came at the attack step, after the AP was spent). Rules 6.6: free hits come first.
-- =====================================================================
describe("S341 R5: Graft's ally rows say what an engaged ally's shot or move draws", function()
    before_each(fresh)
    after_each(teardown)

    local function rows(engaged)
        card_unit("j", "player1", { 0, 1, 0 }, "Chimer Fleshgrafter")
        card_unit("a", "player1", { 2, 1, 0 }, MASHR, 1)
        card_unit("e", "player2", { 2, 1, engaged and 1.6 or 14 }, MASHR)
        activate("j")
        local AV = view("player1")
        AV.bot_answers = function()
            return { { label = AV.code("a"), value = { target_id = "a" } } }
        end
        local d = {
            type = "action_select_spell_target",
            player_key = "player1",
            context = {
                card_name = "Graft",
                prompt = 'Graft — which ally within 3" performs the action?',
                valid_targets = { "a" },
            },
        }
        local out = AV.options({ pk = "player1", kind = "decision", decision = d }) or {}
        for _, o in ipairs(out) do
            if o.target == AV.code("a") then
                return o, AV
            end
        end
        return nil, AV, out
    end

    it("R5. an engaged 1-hp ally: DRAWS with the lethal figure", function()
        local o, AV, out = rows(true)
        assert.is_table(o, AV.json(out))
        assert.truthy(
            tostring(o.text):find(
                "DRAWS if its action is a ranged attack or a move away: " .. AV.code("a") .. " is engaged: ",
                1,
                true
            ),
            tostring(o.text)
        )
        assert.is_true(o.draws_lethal)
        assert.is_nil(o.stops)
    end)

    it("R5 control. not engaged: nothing drawn", function()
        local o, AV, out = rows(false)
        assert.is_table(o, AV.json(out))
        assert.is_nil(tostring(o.text or ""):find("DRAWS", 1, true), tostring(o.text))
    end)
end)

-- =====================================================================
-- R24 (V19, g008p1 / g008p2: 'move toward ... all' walked into a dead end, 20.5" by path from there). The route
-- search stubbed by position: the shape of that walk.
-- =====================================================================
describe("S341 R24: a later leg that ends in a dead end is left out", function()
    before_each(fresh)
    after_each(teardown)

    local function board(len_after)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 20, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        AV.toward = function()
            return { x = 0, z = 5, moved = 5, left = 5, path_left = 10, straight = 10 }
        end
        AV.route = function(uid)
            local p = State.units[uid].position
            if math.abs(p[1] - 3) < 0.01 and math.abs(p[3] - 8) < 0.01 then
                return { len = len_after, pts = { { 3, 8 }, { 0, 10 } } }
            end
            return { len = 10, pts = { { 0, 0 }, { 0, 5 }, { 0, 10 } } }
        end
        AV.route_legs = function()
            return { { x = 3, z = 8, moved = 4.2, left = 0.8 } }
        end
        return AV
    end

    it("R24. the second leg's landing is 20.5 inches by path from the goal: left out, said", function()
        local AV = board(20.5)
        local res = AV.toward_all("m", 0, 10, 0)
        assert.are.equal(1, #res.legs, AV.json(res))
        assert.are.equal(1, res.dead_end, AV.json(res))
        assert.truthy(tostring(res.stopped):find("(a dead end): 1 move left out", 1, true), AV.json(res))
    end)

    it("R24 control. the landing nearer by path: both legs kept", function()
        local AV = board(3)
        local res = AV.toward_all("m", 0, 10, 0)
        assert.are.equal(2, #res.legs, AV.json(res))
        assert.is_nil(res.dead_end)
    end)
end)

-- =====================================================================
-- R15 (G0-28, g003p1: kill plans on a Jonru unit left out Salvage the Flesh's heals). Salvage the Flesh: "During the
-- action phase, whenever you banish one or more cards, an ally you own recovers 2 health."
-- =====================================================================
describe("S341 R15: the kill plan names the target side's Salvage the Flesh", function()
    before_each(fresh)
    after_each(teardown)

    local function plan(legacy)
        State._legacy_effects = { player2 = legacy and { "Salvage the Flesh" } or {} }
        card_unit("m", "player1", { 0, 1, 0 }, "Cabra Mauler")
        card_unit("e", "player2", { 0, 1, 1.6 }, MASHR, 3)
        activate("m")
        local AV = view("player1")
        return AV.kill_plan("e").text
    end

    it("R15. the enemy holds Salvage the Flesh: the heal is named", function()
        local s = plan(true)
        assert.truthy(
            s:find("ACTIVATION HEAL (not in the chance above): Salvage the Flesh, the enemy's Legacy", 1, true),
            s
        )
    end)

    it("R15 control. no such Legacy: no line", function()
        local s = plan(false)
        assert.is_nil(s:find("Salvage the Flesh", 1, true), s)
    end)
end)
