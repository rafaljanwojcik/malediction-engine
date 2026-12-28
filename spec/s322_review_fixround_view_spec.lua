-- S322: the step 10 review fix round (review/ADJUDICATED.json) items owned by lua/agent_view.lua. Every fixture unit
-- is a REAL CARD_DB row. Card text relied on:
--   * Rushdown (Nar'Tak): "This unit performs a charge. If it scores a hit, it may perform a melee attack after the
--     charge resolves."
--   * Andravon's Protection (the Andravon legacy): each damage an ally takes, its owner may discard a card to
--     prevent up to 3 of it (the legacy's handler: min(3, amount) per damage, one discard each).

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

-- the kill chance as the view prints it ("40%")
local function pct_txt(AV, x)
    return string.format("%d%%", AV.pct_n(x))
end

-- =====================================================================
-- R1 (EXPOSURE absorbed_kill): the per-step copies of the swings keep Rushdown's follow-up tied to its charge
-- =====================================================================
describe("S322 R1: EXPOSURE's absorbed figure keeps Rushdown's follow-up", function()
    before_each(fresh)
    after_each(teardown)

    it("R1. an absorber that absorbs nothing (level 0): the absorbed kill equals the unabsorbed one", function()
        -- a 12-hp target: only the charge's hit AND the follow-up's hit kill it
        card_unit("m", "player1", { 0, 1, 3 }, "Boneclaw Raider")
        card_unit("a", "player1", { -10, 1, 3 }, MASHR)
        card_unit("n", "player2", { 0, 1, -6 }, NARTAK)
        local AV = view("player1")
        stub(AV, "protection_absorbers", function(t)
            if t == "m" then
                return { { uid = "a", level = 0, left = 0, hp = 6 } }
            end
            return {}
        end)
        AV._exp_cache = nil
        local xp = AV.exposure("m")
        assert.truthy(xp and xp.now, "PRECONDITION: an EXPOSURE 'now' part")
        assert.truthy(tostring(xp.text):find("Rushdown", 1, true), "PRECONDITION: a Rushdown charge: " .. xp.text)
        assert.truthy((xp.now.kill_unabsorbed or 0) > 0, "PRECONDITION: a kill chance: " .. xp.text)
        assert.are.equal(xp.now.kill_unabsorbed, xp.now.kill)
    end)
end)

-- =====================================================================
-- R2 (ANDRAVON'S PROTECTION): a follow-up past the first `hand size` attacks keeps its (rebuilt) trigger
-- =====================================================================
describe("S322 R2: the ANDRAVON'S PROTECTION figure keeps Rushdown's follow-up", function()
    before_each(fresh)
    after_each(teardown)

    it("R2. hand 1: the charge loses 3, the follow-up stays on the charge's hit", function()
        card_unit("n", "player1", { 0, 1, -6 }, NARTAK)
        -- 9 hp: the charge's hit cut by 3 and the follow-up's hit together kill it, the charge alone never
        card_unit("e", "player2", { 0, 1, 3 }, "Boneclaw Raider", 9)
        activate("n")
        State._legacy_effects = { player2 = { "Andravon" } }
        State.players.player2.hand = { "Answer the Call" }
        local AV = view("player1")
        local plan = AV.attack_plan("n", "e")
        local sw = AV.plan_swings("n", "e", plan)
        assert.truthy(plan.via == "charge" and plan.rushdown, "PRECONDITION: a Rushdown charge plan")
        assert.are.equal(2, #sw)
        local dmg = {}
        for k, v in pairs(sw[1].dmg) do
            dmg[k] = math.max(0, v - 3)
        end
        local c1 = { p = sw[1].p, dmg = dmg }
        local c2 = { p = sw[2].p, dmg = sw[2].dmg, after_hit = c1 }
        local want = AV.swings_kill({ c1, c2 }, 9)
        assert.truthy(want > 0, "PRECONDITION: the hand-built list kills sometimes")
        assert.are.equal(0, AV.swings_kill({ c1 }, 9), "PRECONDITION: the cut charge alone never kills")
        local kp = AV.kill_plan("e").text
        local line = kp:match("ANDRAVON'S PROTECTION[^\n]*")
        assert.truthy(line, kp)
        local got = line:match("the cumulative kill is (%d+%%)")
        assert.are.equal(pct_txt(AV, want), got, line)
    end)
end)

-- =====================================================================
-- R3 (AB.plan_hazard): the free (Dash) leg's own Hazardous damage is in the BEST SHOTS row's hazard
-- =====================================================================
describe("S322 R3: AB.plan_hazard counts the Dash leg", function()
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

    it("R3. the Dash point inside a Hazardous piece, the charge out of it: enter has the piece's level", function()
        card_unit("m", "player1", { 0, 1, -10 }, "Boneclaw Raider")
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        hazard("hz", 0, -6, 1)
        activate("m")
        local AV = view("player1")
        -- PRECONDITION: the charge leg alone, from the Dash point, enters nothing
        local m1 = Bot.hazard_cost("m", { 0, 1, -6 }, nil, { 0, 1.1, -1.2 })
        assert.are.equal(0, m1)
        local h = AV.plan_hazard("m", "e", { via = "charge", x = 0, z = -1.2, dash = { x = 0, z = -6 } })
        assert.truthy(h, "no hazard for a Dash leg into a Hazardous piece")
        assert.are.equal(3, h.enter)
    end)

    it("R3 control. a Dash leg that stays clear of the piece: no hazard", function()
        card_unit("m", "player1", { 0, 1, -10 }, "Boneclaw Raider")
        card_unit("e", "player2", { 0, 1, 0 }, MASHR)
        hazard("hz", 8, -6, 1)
        activate("m")
        local AV = view("player1")
        assert.is_nil(AV.plan_hazard("m", "e", { via = "charge", x = 0, z = -1.2, dash = { x = 0, z = -6 } }))
    end)
end)

-- =====================================================================
-- R4 (review cover gaps on the Rushdown odds path): each kill function counts the follow-up only on its trigger's
-- hit. The half-hit fixture: h1 a hit (3) or a graze (1), each half the time; h2 a sure 3 made only on h1's hit.
-- With the follow-up counted on every outcome the graze case would kill a 4-hp target too.
-- =====================================================================
describe("S322 R4: the follow-up made on a hit, in every kill function", function()
    before_each(fresh)
    after_each(teardown)

    local function half()
        local h1 = { p = { hit = 0.5, graze = 0.5 }, dmg = { hit = 3, graze = 1 } }
        local h2 = { p = { hit = 1 }, dmg = { hit = 3 }, after_hit = h1 }
        return h1, h2
    end

    local function near(a, b)
        return math.abs((tonumber(a) or -1) - b) < 1e-9
    end

    it("R4. AB.swings_kill_defended (no defence): 0.5, not 1", function()
        local AV = view("player1")
        local h1, h2 = half()
        local k = AV.swings_kill_defended({ h1, h2 }, 4, { per = 0 })
        assert.is_true(near(k, 0.5), tostring(k))
    end)

    it("R4. AB.swings_kill_distract (no holder): 0.5, not 1", function()
        local AV = view("player1")
        local h1, h2 = half()
        local k = AV.swings_kill_distract({ h1, h2 }, 4, 0)
        assert.is_true(near(k, 0.5), tostring(k))
    end)

    it("R4. AB.swings_kill_absorbed (no absorber): 0.5, not 1", function()
        local AV = view("player1")
        local h1, h2 = half()
        local k = AV.swings_kill_absorbed({ h1, h2 }, 4, 0, 0, nil)
        assert.is_true(near(k, 0.5), tostring(k))
    end)

    it("R4. AB.swings_kill_persist: a third sure 1 after Persist; 0.5, not 1", function()
        local AV = view("player1")
        local h1, h2 = half()
        -- hit: 3 + 3 would defeat it, Persist leaves 1, the 1 defeats it; graze: 1 + 1, it lives. Counted on every
        -- outcome, the graze case reaches 4 too (Persist, then the 1)
        local h3 = { p = { hit = 1 }, dmg = { hit = 1 } }
        local k = AV.swings_kill_persist({ h1, h2, h3 }, 4)
        assert.is_true(near(k, 0.5), tostring(k))
    end)

    it("R4. AB.cond_mix: a critical hit is a hit (a crit-only trigger makes the follow-up sure)", function()
        local AV = view("player1")
        local c1 = { p = { crit_hit = 1 }, dmg = { crit_hit = 3 } }
        local c2 = { p = { hit = 1 }, dmg = { hit = 3 }, after_hit = c1 }
        assert.is_true(near(AV.swings_kill({ c1, c2 }, 6), 1))
    end)

    it("R4. AB.rushdown_ready: a unit not acting now has it only while it is not exhausted", function()
        card_unit("n", "player2", { 0, 1, -6 }, NARTAK)
        card_unit("m", "player1", { 0, 1, 3 }, MASHR)
        local AV = view("player1")
        assert.is_true(AV.rushdown_ready("n"))
        State.units.n.exhausted = true
        assert.is_false(AV.rushdown_ready("n"))
        assert.is_false(AV.rushdown_ready("m"), "no Rushdown")
    end)

    it("R4. EXPOSURE's ward swap keeps the follow-up on the swapped first swing", function()
        -- the active enemy's first swing is re-read with the ward armed (AB.ward_on); the stub arms nothing, so the
        -- figure must match the one with no ward
        card_unit("m", "player1", { 0, 1, 3 }, "Boneclaw Raider")
        card_unit("n", "player2", { 0, 1, -6 }, NARTAK)
        activate("n")
        local AV = view("player1")
        AV._exp_cache = nil
        local plain = AV.exposure("m")
        assert.truthy(plain and plain.now and plain.now.pkill > 0, "PRECONDITION: a kill chance now")
        assert.truthy(plain.text:find("Rushdown", 1, true), "PRECONDITION: a Rushdown charge: " .. plain.text)
        stub(AV, "ward_on", function()
            return true
        end)
        AV._exp_cache = nil
        local warded = AV.exposure("m")
        assert.is_true(near(warded.now.pkill, plain.now.pkill), warded.now.pkill .. " vs " .. plain.now.pkill)
    end)

    it("R4. the kill plan's Frailty figure (Writhing Pain) keeps the follow-up on the rebuilt charge", function()
        card_unit("n", "player1", { 0, 1, -6 }, NARTAK)
        -- 14 hp: the charge's hit and the follow-up's hit, each +2, kill it; the charge alone never
        card_unit("e", "player2", { 0, 1, 3 }, "Boneclaw Raider")
        State.units.e.max_health = 14
        State.units.e.health = 14
        activate("n")
        State.players.player1.hand = { "Writhing Pain" }
        local AV = view("player1")
        local plan = AV.attack_plan("n", "e")
        local sw = AV.plan_swings("n", "e", plan)
        assert.truthy(plan.rushdown and #sw == 2, "PRECONDITION: a Rushdown charge")
        local function up(d)
            local o = {}
            for k, v in pairs(d) do
                o[k] = (v > 0) and (v + 2) or v
            end
            return o
        end
        local c1 = { p = sw[1].p, dmg = up(sw[1].dmg) }
        local c2 = { p = sw[2].p, dmg = up(sw[2].dmg), after_hit = c1 }
        local want = AV.swings_kill({ c1, c2 }, 14)
        assert.truthy(want > 0, "PRECONDITION: the hand-built list kills sometimes")
        local kp = AV.kill_plan("e").text
        local line = kp:match("Writhing Pain[^\n]*cast first in[^\n]*")
        assert.truthy(line, kp)
        local got = line:match("cumulative kill (%d+%%)")
        assert.are.equal(pct_txt(AV, want), got, line)
    end)
end)

-- =====================================================================
-- R5 (the kill plan's step_refused_now hook): a later step whose plan differs on the board as it stands depends on
-- an earlier step only when the engine refuses its own plan there
-- =====================================================================
describe("S322 R5: the kill plan's ONLY AFTER follows AB.step_refused_now", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        card_unit("m1", "player1", { -0.6, 1, -5 }, MASHR)
        card_unit("m2", "player1", { 0.6, 1, -5 }, MASHR)
        card_unit("e", "player2", { 0, 1, 3 }, "Boneclaw Raider", 5)
        activate("m1")
        return view("player1")
    end

    it("R5. the engine takes the step's own plan: no ONLY AFTER", function()
        local AV = board()
        local kp = AV.kill_plan("e").text
        assert.truthy(kp:find("\n  2. ", 1, true), "PRECONDITION: two steps: " .. kp)
        assert.is_nil(kp:find("ONLY AFTER step", 1, true), kp)
    end)

    it("R5. the engine refuses the step's own plan there: ONLY AFTER step 1", function()
        local AV = board()
        local calls = 0
        stub(AV, "step_refused_now", function()
            calls = calls + 1
            return true
        end)
        local kp = AV.kill_plan("e").text
        assert.truthy(calls > 0, "PRECONDITION: a later step's plan differs on the board as it stands: " .. kp)
        assert.truthy(kp:find("ONLY AFTER step 1", 1, true), kp)
    end)
end)
