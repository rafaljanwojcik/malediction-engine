-- S301 (planeval10 triage, group A2): the planning helpers of lua/agent_view.lua (reach, kill plan, BEST SHOTS,
-- GAINS, EXPOSURE, the husk line). Every fixture unit is a REAL CARD_DB row. Card and rules text relied on:
--   * Relentless Surge (Storm's Eye): "that ally moves up to 3 inches" -- a granted move bounded by its PATH, as the
--     engine's granted move checks it (Movement.validate_move with max_inches = 3).
--   * Rushdown (Nar'Tak): "This unit performs a charge. If it scores a hit, it may perform a melee attack after the
--     charge resolves."

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S301_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic, SPD 6, hp 6
local NARTAK = "Nar'Tak Bluebane"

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

-- =====================================================================
-- 3a (g000p1 trail 57-58): the kill plan's Relentless Surge line printed a 3" point the engine refused ("no path
-- within 3"; 3" straight, 3.5" by path"): the cap bounded the straight distance only.
-- =====================================================================
describe("S301 3a: a capped move's point is legal for a move of that many inches by path", function()
    before_each(fresh)
    after_each(teardown)

    it("3a. AB.toward with max 3 round a wall of units: the point passes the engine's 3-inch move check", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        -- a wall straight ahead: the straight 3" line is blocked, the way round is longer
        for i, x in ipairs({ -0.55, 0.55 }) do
            card_unit("w" .. i, "player1", { x, 1, 1.6 }, MASHR)
        end
        card_unit("e", "player2", { 0, 1, 9 }, MASHR)
        activate("m")
        local AV = view("player1")
        local res = AV.toward("m", 0, 9, 3, 1.2)
        assert.truthy(res and res.x, "PRECONDITION: a point toward it: " .. tostring(res and res.error))
        local v = Movement.validate_move("m", { res.x, 1, res.z }, { max_inches = 3 })
        assert.is_true(v.valid, "the point needs more than 3 inches: " .. tostring(v.reason))
        assert.truthy((tonumber(v.path_inches) or 99) <= 3.001, tostring(v.path_inches))
    end)
end)

-- =====================================================================
-- 3b (g002p2: "charge 95%" across Hazardous ground that killed the charger; g006p2: a charge the menu refused until
-- the free (Dash) move was made): the shot rows carry the Hazardous damage and the free move.
-- =====================================================================
describe("S301 3b: BEST SHOTS rows say Hazardous ground crossed and the free move made first", function()
    before_each(fresh)
    after_each(teardown)

    local function hazard(guid, cx, cz, half)
        Terrain.register_terrain({
            guid = guid,
            card_name = "Noxious Test",
            position = { cx, 0, cz },
            radius = half,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
    end

    local function row_of(rows, unit, target)
        for _, r in ipairs(rows) do
            if r.unit == unit and r.target == target then
                return r
            end
        end
    end

    it("3b. a charge across a Hazardous piece: the row has its entering damage", function()
        card_unit("m", "player1", { 0, 1, -9 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        hazard("hz", 0, -4.5, 2)
        activate("m")
        local AV = view("player1")
        local rows = AV.shot_rows("player1", { "e", "m" })
        local r = row_of(rows, AV.code("m"), AV.code("e"))
        assert.truthy(r, "PRECONDITION: a shot row M1 on E1")
        assert.are.equal("charge", r.via, "PRECONDITION: a charge")
        assert.truthy(type(r.hazard) == "table" and (r.hazard.enter or 0) > 0, "no hazard on the row")
        local bs = AV.best_shots("player1", { "e", "m" }, rows)
        assert.truthy(bs.shots[1].hazard, "BEST SHOTS row drops the hazard")
    end)

    it("3b control. no Hazardous piece: no hazard on the row", function()
        card_unit("m", "player1", { 0, 1, -9 }, MASHR)
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        activate("m")
        local AV = view("player1")
        local rows = AV.shot_rows("player1", { "e", "m" })
        local r = row_of(rows, AV.code("m"), AV.code("e"))
        assert.truthy(r, "PRECONDITION: a shot row M1 on E1")
        assert.is_nil(r.hazard)
    end)
end)

-- =====================================================================
-- 3e / 3f (g010p1, g016p1, g017p1: one blocking reason at a time; g004p1 / g019p2: the seat's own unit in the way
-- not named as one)
-- =====================================================================
describe("S301 3e/3f: every reason no attack is legal, an own blocker named", function()
    before_each(fresh)
    after_each(teardown)

    it("3e/3f. a charge blocked by an own unit and no move + attack: both reasons, the blocker named", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("k", "player1", { 0, 1, 5 }, MASHR)
        card_unit("e", "player2", { 0, 1, 11 }, MASHR)
        activate("m")
        local AV = view("player1")
        local p, why = AV.attack_plan("m", "e")
        assert.is_nil(p)
        why = tostring(why)
        assert.truthy(why:find("out of range by", 1, true), why)
        assert.truthy(why:find("no move + attack", 1, true), why)
        assert.truthy(why:find(AV.code("k") .. " (yours) stands in the way: move it first", 1, true), why)
    end)

    it("3e. AB.join_whys keeps each reason once", function()
        local AV = view("player1")
        local s = AV.join_whys({ why = "out of range; no charge: X", after_move_why = "Y", charge_why = "X" })
        assert.are.equal("out of range; no charge: X; after a move: Y", s)
        assert.is_nil(AV.join_whys({}))
    end)

    it("3f. a reason naming the seat's own unit as the blocker says it is yours", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("k", "player1", { 3, 1, 0 }, MASHR)
        card_unit("e", "player2", { 6, 1, 0 }, MASHR)
        local AV = view("player1")
        local mk, ek = AV.code("m"), AV.code("k")
        local s = AV.own_block_words("m", "no charge: path blocked by " .. mk .. "; path blocked by " .. ek)
        assert.truthy(s:find(ek .. " (yours) stands in the way: move it first", 1, true), s)
        assert.is_nil(s:find(mk .. " (yours)", 1, true), s)
        local se = AV.own_block_words("e", "path blocked by " .. ek)
        assert.are.equal("path blocked by " .. ek, se)
    end)
end)

-- =====================================================================
-- 3c (g003p1: a printed move + attack point "0.2in out of range" once sent) and 3d (g001p1 / g005p2: the kill plan's
-- "needs an earlier step's unit out of the way" while reach and the menu allowed the step)
-- =====================================================================
describe("S301 3c/3d: a printed point is checked; a step is 'after' only when the board refuses it", function()
    before_each(fresh)
    after_each(teardown)

    it("3c. no point round it passes the checks: nil, never the unchecked hundredth", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 20 }, MASHR)
        activate("m")
        local AV = view("player1")
        local px, pz = AV.snap_reach_point("m", "e", 0.123, 3.456, "melee")
        assert.is_nil(px)
        assert.is_nil(pz)
    end)

    it("3c control. a point the checks take is printed", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 5 }, MASHR)
        activate("m")
        local AV = view("player1")
        local px, pz = AV.snap_reach_point("m", "e", 0.01, 3.4, "melee")
        assert.are.equal(0, px)
        assert.are.equal(3.4, pz)
    end)

    it("3d. AB.step_refused_now: a legal step is not refused, an illegal one is", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 8 }, MASHR)
        card_unit("k", "player1", { 4, 1, 4 }, MASHR)
        activate("m")
        local AV = view("player1")
        assert.is_true(AV.step_refused_now("m", "e", { via = "now", kind = "melee" }), "out of melee reach")
        assert.is_false(AV.step_refused_now("m", "e", { via = "charge", kind = "melee", x = 0, z = 7 }))
        assert.is_false(AV.step_refused_now("m", "e", { via = "move", kind = "melee", x = 0, z = 5.9 }))
        -- the move's end on the own unit at (4,4): the move check refuses it
        assert.is_true(AV.step_refused_now("m", "e", { via = "move", kind = "melee", x = 4, z = 4 }))
        assert.are.same({ 0, 1, 0 }, State.units.m.position, "the unit is put back")
    end)
end)

-- =====================================================================
-- 10e (g007p2: "!!! YOUR 46 IS NOT SAFE" with no enemy able to attack)
-- =====================================================================
describe("S301 10e: the own-loss alarm only while an enemy can attack a carrier", function()
    before_each(fresh)
    after_each(teardown)

    local function race_at(enemy_z)
        card_unit("c", "player1", { 0, 1, 0 }, MASHR)
        State.units.c.attachments = { "Veilpiercer" }
        local ids = { "c" }
        if enemy_z then
            card_unit("e", "player2", { 0, 1, enemy_z }, MASHR)
            ids[2] = "e"
        end
        table.sort(ids)
        State.players.player1.mastery = 46
        State.players.player2.mastery = 10
        local AV = view("player1")
        return AV, AV.race("player1", ids, {})
    end

    it("10e. no enemy on the board: no !!! own-loss alarm, the fact kept quiet", function()
        local _, rc = race_at(nil)
        assert.is_nil(rc.me.own_loss)
        assert.truthy(rc.me.own_loss_quiet and rc.me.own_loss_quiet.quiet, "the quiet fact")
        assert.is_nil(rc.me.own_loss_quiet.text:find("!!!", 1, true))
    end)

    it("10e control. an enemy that can attack the carrier: the alarm", function()
        local _, rc = race_at(3)
        assert.truthy(rc.me.own_loss, "PRECONDITION / alarm")
        assert.truthy(rc.me.own_loss.text:find("^!!! YOUR 46 IS NOT SAFE"), rc.me.own_loss.text)
    end)
end)

-- =====================================================================
-- 10h (g010p2: a shift is not exposure-checked as a charge or a move is)
-- =====================================================================
describe("S301 10h: a shift's landing gets the exposure check", function()
    before_each(fresh)
    after_each(teardown)

    it("10h. AB.move_stops for a shift asks AB.exposure_stop", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 6 }, MASHR)
        activate("m")
        local AV = view("player1")
        local asked = 0
        AV.exposure_stop = function()
            asked = asked + 1
            return { kind = "exposure", text = "EXPOSED HERE" }
        end
        local st = AV.move_stops("m", { 0.5, 1.1, 0 }, { kind = "shift" })
        assert.are.equal(1, asked)
        local found = false
        for _, s in ipairs(st) do
            if type(s) == "table" and s.text == "EXPOSED HERE" then
                found = true
            end
        end
        assert.is_true(found)
    end)
end)

-- =====================================================================
-- 10b (g002p2 trail 25: 'move toward X all' to a goal whose base crosses the edge stopped after 4.5", "destination
-- off the battlefield")
-- =====================================================================
describe("S301 10b: a point goal over the board edge is pulled in, and the reply says so", function()
    before_each(fresh)
    after_each(teardown)

    it("10b. 'move toward x,z all' with the goal on the edge: walks to the pulled-in goal", function()
        local zmax = Config.BATTLEFIELD_BOUNDS.max_z
        card_unit("m", "player1", { 0, 1, zmax - 9 }, MASHR)
        card_unit("e", "player2", { -12, 1, -12 }, MASHR)
        activate("m")
        local AV = view("player1")
        local res = AV.query({ op = "toward", unit = "m", target = { 0, zmax - 0.1 }, all = true })
        assert.truthy(res.x, tostring(res.error))
        assert.truthy(tostring(res.warning):find("pulled in", 1, true), tostring(res.warning))
        assert.truthy((tonumber(res.left) or 99) <= 0.05, "left " .. tostring(res.left))
        local v = Movement.base_in_bounds({ res.x, 1, res.z }, Movement.base_radius_of(State.units.m))
        assert.is_true(v)
    end)

    it("10b control. a goal on the board: no clamp words", function()
        local zmax = Config.BATTLEFIELD_BOUNDS.max_z
        card_unit("m", "player1", { 0, 1, zmax - 9 }, MASHR)
        card_unit("e", "player2", { -12, 1, -12 }, MASHR)
        activate("m")
        local AV = view("player1")
        local res = AV.query({ op = "toward", unit = "m", target = { 0, zmax - 3 }, all = true })
        assert.is_nil(tostring(res.warning):find("pulled in", 1, true))
    end)
end)

-- =====================================================================
-- Item 2 (g004p2, g005p2, g006p1, g014p1, g015p1, g022p2: odds / kill plan / BEST SHOTS / GAINS / EXPOSURE leave out
-- Rushdown's follow-up melee attack)
-- =====================================================================
describe("S301 item 2: Rushdown's follow-up attack is in the figures, only when the charge hits", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("n", "player1", { 0, 1, -6 }, NARTAK)
        card_unit("e", "player2", { 0, 1, 3 }, "Boneclaw Raider")
        activate("n")
        return view("player1")
    end

    it("2. a Rushdown charge: two swings, the second made on the first's hit", function()
        local AV = board()
        local plan = AV.attack_plan("n", "e")
        assert.truthy(plan and plan.via == "charge", "PRECONDITION: a charge plan")
        local sw = AV.plan_swings("n", "e", plan)
        assert.are.equal(2, #sw)
        assert.are.equal(sw[1], sw[2].after_hit)
        local hp = State.units.e.health
        local one = AV.swings_kill({ sw[1] }, hp)
        local both = AV.swings_kill({ sw[1], { p = sw[2].p, dmg = sw[2].dmg } }, hp)
        local k = AV.swings_kill(sw, hp)
        assert.truthy(k > one + 1e-6, string.format("with the follow-up %.4f, one swing %.4f", k, one))
        -- (never above the follow-up made on every outcome; equal here: only two hits kill this target)
        assert.truthy(k <= both + 1e-9, string.format("conditional %.4f, unconditional %.4f", k, both))
        assert.truthy(plan.rushdown)
        assert.truthy(AV.plan_tag(plan, "e"):find("Rushdown", 1, true))
    end)

    it("2. AB.cond_mix is exact: a sure hit makes the follow-up sure, a sure miss drops it", function()
        local AV = view("player1")
        local s1 = { p = { hit = 1 }, dmg = { hit = 3 } }
        local s2 = { p = { hit = 1 }, dmg = { hit = 3 }, after_hit = s1 }
        assert.are.equal(1, (AV.swings_kill({ s1, s2 }, 6)))
        local g1 = { p = { graze = 1 }, dmg = { graze = 3 } }
        local g2 = { p = { hit = 1 }, dmg = { hit = 3 }, after_hit = g1 }
        assert.are.equal(0, (AV.swings_kill({ g1, g2 }, 6)))
        -- a half chance: half the time both land
        local h1 = { p = { hit = 0.5 }, dmg = { hit = 3 } }
        local h2 = { p = { hit = 1 }, dmg = { hit = 3 }, after_hit = h1 }
        assert.is_true(math.abs(AV.swings_kill({ h1, h2 }, 6) - 0.5) < 1e-9)
        assert.is_true(math.abs(AV.swings_kill_persist({ h1, h2 }, 6) - 0) < 1e-9)
    end)

    it("2. BEST SHOTS: the Rushdown row is flagged and its legend says so", function()
        local AV = board()
        local rows = AV.shot_rows("player1", { "e", "n" })
        local bs = AV.best_shots("player1", { "e", "n" }, rows)
        assert.truthy(bs.shots[1].rushdown)
        assert.truthy(bs.legend:find("Rushdown's melee attack after a charge that hits is in the kill %", 1, true))
    end)

    it("2 control. a plain charger: one swing, no flag", function()
        card_unit("m", "player1", { 0, 1, -4 }, MASHR)
        card_unit("e", "player2", { 0, 1, 3 }, MASHR)
        activate("m")
        local AV = view("player1")
        local plan = AV.attack_plan("m", "e")
        assert.truthy(plan and plan.via == "charge", "PRECONDITION: a charge plan")
        local sw = AV.plan_swings("m", "e", plan)
        assert.are.equal(1, #sw)
        assert.is_nil(plan.rushdown)
    end)
end)

-- =====================================================================
-- 9e (g009p1: EXPOSURE filed a Graft-granted attack this round after the "their next activations" part)
-- =====================================================================
describe("S301 9e: EXPOSURE says the enemy's Graft attack with this round's part", function()
    before_each(fresh)
    after_each(teardown)

    it("9e. the Graft words follow 'rest of this round', before the next activations, and say this round", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR, 4)
        card_unit("e1", "player2", { 0, 1, 1.6 }, MASHR)
        card_unit("e2", "player2", { 0, 1, 8 }, MASHR)
        card_unit("g", "player2", { 0, 1, 4.2 }, "Chimer Fleshgrafter")
        State.units.e1.exhausted = true
        State.players.player2.discard = { MASHR }
        local AV = view("player1")
        AV._exp_cache = nil
        local xp = AV.exposure("m")
        local txt = xp and xp.text or ""
        local g = txt:find("this round, COULD with Graft: ", 1, true)
        assert.truthy(g, txt)
        local nx = txt:find("their next activations there: ", 1, true)
        local now = txt:find("rest of this round: ", 1, true)
        assert.truthy(now and now < g, txt)
        if nx then
            assert.truthy(g < nx, txt)
        end
    end)
end)

-- =====================================================================
-- 9b (g014p1: Liastrum Stride in the discard; g019p1/p2: Discharge and Twin Flames recast by Runefold Acquisition
-- while the enemy's hand was 0): Runefold Acquisition ("You may play basic or elite spells from your discard pile by
-- spending 1 extra echo") casts from the public discard
-- =====================================================================
describe("S301 9b: EXPOSURE's conditions count the enemy's Runefold casts from its discard", function()
    before_each(fresh)
    after_each(teardown)

    local function conds_of(AV)
        local by = {}
        for _, c in ipairs(AV.exposure_conds("player2")) do
            by[c.name] = c
        end
        return by
    end

    it("9b. hand 0, Runefold Gauntlet, Stride and Discharge in the discard: both conditions", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 9 }, MASHR)
        State._legacy_effects = { player2 = { "Runefold Gauntlet" } }
        State.players.player2.hand = {}
        State.players.player2.echo = 5
        State.players.player2.discard = { "Liastrum Stride", "Liastrum Discharge" }
        local AV = view("player1")
        assert.is_true(AV.has_legacy("player2", "Runefold Acquisition"), "PRECONDITION: the Legacy's skill")
        local by = conds_of(AV)
        assert.truthy(by["Liastrum Stride"] and by["Liastrum Stride"].move, AV.json(by))
        assert.truthy(by["Liastrum Discharge"] and by["Liastrum Discharge"].dmg, AV.json(by))
        assert.truthy(tostring(by["Liastrum Discharge"].why):find("Runefold", 1, true))
    end)

    it("9b control. the 1 extra echo cannot be paid, or no Runefold: none", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 9 }, MASHR)
        State._legacy_effects = { player2 = { "Runefold Gauntlet" } }
        State.players.player2.hand = {}
        State.players.player2.echo = 3
        State.players.player2.discard = { "Liastrum Discharge" }
        local AV = view("player1")
        assert.is_nil(conds_of(AV)["Liastrum Discharge"])
        State._legacy_effects = { player2 = { "Storm's Eye" } }
        State.players.player2.echo = 9
        AV = view("player1")
        assert.is_nil(conds_of(AV)["Liastrum Discharge"])
    end)
end)
