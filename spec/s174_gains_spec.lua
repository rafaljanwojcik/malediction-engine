-- S174 (anti-stall; the owner: "stating what it can gain, not just the risks ... play actively"): the view's
-- GAINS facts
-- (AB.gains: per own unit that can still attack this round, its best target's kill chance, mean damage, worth and a
-- carrier's swing) and the STANDOFF facts (AB.standoff: rounds in a row with no attack by the seat, the deck end, the
-- result as things stand, the enemy's attacks). The figures are the engine's own: the kill plan's for one attacker,
-- Combat.defeat_mastery's worth, the carrier penalty of Config.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local RAIDER = "Boneclaw Raider"

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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
    EffectRegistry.register_unit_skills(id)
    return id
end

describe("S174 anti-stall: GAINS and STANDOFF facts (Lua)", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].hand = {}
            State.players[pk].echo = 10
        end
    end)
    after_each(function()
        State.current_activation = nil
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function board()
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = "player1"
        AV._rc = {}
        return AV
    end

    local function ids()
        local out = {}
        for uid in pairs(State.units) do
            out[#out + 1] = uid
        end
        table.sort(out)
        return out
    end

    it("G1. one attacker: the kill chance is the kill plan's own, the worth the engine's", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 5)
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        local g = AV.gains("player1", ids())
        assert.are.equal(1, #g, "PRECONDITION: M can attack E")
        local e = g[1]
        assert.are.equal(AV.code("M"), e.unit)
        assert.are.equal(AV.code("E"), e.target)
        local kp = AV.kill_plan("E")
        local want = tonumber(tostring(kp.text):match("cumulative kill (%d+)%%"))
        assert.is_number(want, kp.text)
        -- catches: a kill chance of its own making (one attack, not the plan's attacks; another rounding)
        assert.are.equal(want, e.kill)
        assert.are.equal(Combat.defeat_mastery(RAIDER), e.worth)
        assert.is_nil(e.carrier)
        assert.is_true(e.mean > 0)
    end)

    it("G2. a relic carrier: the swing is its worth plus the penalty its owner pays", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 5)
        assert.are.equal("relic", CARD_DB["Boots of Celerity"].card_type, "fixture drift")
        State.units.E.attachments = { "Boots of Celerity" } -- a relic card attached: the view's carrier
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        local g = AV.gains("player1", ids())
        assert.is_true(g[1].carrier)
        local pen = tonumber(Config.RELIC_CARRIER_MASTERY_PENALTY) or 10
        assert.are.equal(g[1].worth + pen, g[1].swing)
    end)

    it("G3. the best target is weighted by worth; units that cannot attack have no entry", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("F", "player1", { -30, 1, -30 }, MAULER) -- far: no attack this round
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 5)
        card_unit("S", "player2", { 30, 1, 30 }, RAIDER) -- out of everyone's reach
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        local g = AV.gains("player1", ids())
        assert.are.equal(1, #g)
        assert.are.equal(AV.code("M"), g[1].unit)
        assert.are.equal(AV.code("E"), g[1].target)
    end)

    it("G5. the best target is the most likely kill weighted by worth, not the likeliest kill alone", function()
        local GRIZA = "Griza, Lingering Wound"
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        card_unit("S", "player2", { -1.6, 1, 0 }, GRIZA, 4)
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        local one = {}
        for _, t in ipairs({ "E", "S" }) do
            local g = AV.gains("player1", { "M", t })
            assert(g[1], "PRECONDITION: M can attack " .. t)
            one[t] = g[1]
        end
        -- PRECONDITION: the fixture tells the two rules apart
        assert.is_true(one.E.kill > one.S.kill, "E is the likelier kill")
        assert.is_true(one.S.kill * one.S.worth > one.E.kill * one.E.worth, "S is worth more by kill x worth")
        local g = AV.gains("player1", ids())
        assert.are.equal(AV.code("S"), g[1].target)
    end)

    it("G4. outside the action phase: none", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.current_phase = "deploy"
        local AV = board()
        assert.are.same({}, AV.gains("player1", ids()))
    end)

    it("S1. the standoff: from the 2nd round in a row with no attack by the seat, with the enemy's count", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        local AV = board()
        State.round = 1
        AV.attack_watch_ensure()
        AV.attack_record() -- the record of this game, from round 1
        State.round = 1
        assert.is_nil(AV.standoff("player1"), "round 1: one round, not a standoff")
        -- the enemy attacks in round 1 (the engine's attack result)
        Events.fire("on_attack_result", { attacker_id = "E", target_id = "M", attack_type = "melee", result = {} })
        State.round = 2
        local so = AV.standoff("player1")
        assert.is_table(so, "2 rounds with no attack by player1")
        assert.are.equal(2, so.n)
        assert.truthy(so.text:find("no attack by your units for 2 rounds (none this game)", 1, true), so.text)
        assert.truthy(so.text:find("the enemy's attacks this game: 1", 1, true), so.text)
        -- catches: the enemy's own attack counted as the seat's
        assert.is_nil(AV.standoff("player2"), "player2 attacked in round 1: one round without")
        -- player1 attacks in round 2: no standoff until round 4
        Events.fire("on_attack_result", { attacker_id = "M", target_id = "E", attack_type = "melee", result = {} })
        assert.is_nil(AV.standoff("player1"))
        State.round = 3
        assert.is_nil(AV.standoff("player1"))
        State.round = 4
        so = AV.standoff("player1")
        assert.are.equal(2, so.n)
        assert.truthy(so.text:find("(the last in R2)", 1, true), so.text)
    end)

    it("S2. the result as things stand at the deck end (AB.clock), and the view carries both blocks", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 5)
        State.players.player1.mastery, State.players.player2.mastery = 20, 20
        State.players.player1.deck, State.players.player2.deck = {}, {}
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        State.round = 1
        AV.attack_watch_ensure()
        AV.attack_record()
        State.round = 3
        local ck = AV.clock("player1")
        local so = AV.standoff("player1")
        assert.is_table(so)
        assert.are.equal("both", ck.first_short, "PRECONDITION: both decks empty")
        assert.are.equal("a draw", so.result)
        assert.truthy(so.text:find("as things stand: a draw (mastery you 20, enemy 20)", 1, true), so.text)
        State.players.player1.mastery = 19
        assert.are.equal("you lose", AV.standoff("player1").result)
        State.players.player1.mastery = 20
        so = AV.standoff("player1")
        local v = AV.view("M", false)
        assert.is_table(v.me.gains)
        assert.is_table(v.me.standoff)
        assert.are.equal(so.text, v.me.standoff.text)
        assert.is_nil(v.me.last_attack_round, "no attack by player1 yet")
        Events.fire("on_attack_result", { attacker_id = "M", target_id = "E", attack_type = "melee", result = {} })
        -- core.py's PLAY line reads it: the seat attacked this round
        assert.are.equal(3, AV.view("M", false).me.last_attack_round)
    end)
end)
