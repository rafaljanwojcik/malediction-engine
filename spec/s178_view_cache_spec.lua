-- S178 (the mirror's chained fidelity run, seed 7 decisions 190-191): the view's cross-build caches (AB._exp_cache,
-- AB._leave_cache, AB._sums_cache through AB.board_key; AB._closed_cache) were keyed by the board alone (round, phase,
-- positions, health, exhausted), so an answer kept from an earlier build was served after a decision resolved and
-- changed what the answer reads (a stat, an attachment, the activation): a stale EXPOSURE ("mean 4.1" where a fresh
-- build says 1.3). The keys now carry the game's decision state (AB.state_key: the resolve count, the pending prompt,
-- the activation and its AP); a cache is reused only inside one decision state.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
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

describe("S178 the view's cross-build caches are keyed by the decision state", function()
    local AV
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
        end
        card_unit("A", "player1", { 0, 1, 0 }, MAULER, 7)
        card_unit("E", "player2", { 7, 1, 0 }, MAULER)
        Engagement.update()
        dofile("lua/agent_view.lua")
        AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        AV._exp_cache = nil
    end)
    after_each(function()
        State.pending_decision = nil
        State.current_activation = nil
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function fresh_exposure()
        local keep = AV._exp_cache
        AV._exp_cache = nil
        local x = AV.exposure("A")
        AV._exp_cache = keep
        return x
    end

    it("C1. after a decision resolves, an exposure is computed again (a changed stat is read)", function()
        local x0 = AV.exposure("A")
        assert.truthy(x0 and x0.text, "fixture: E reaches A")
        -- a resolved decision changed something the board key does not hold: E's accuracy
        State.units.E.stats.acc = (State.units.E.stats.acc or 0) + 6
        State._decision_resolve_count = (State._decision_resolve_count or 0) + 1
        local fresh = fresh_exposure()
        assert.are_not.equal(x0.text, fresh.text, "fixture: the stat changes the exposure")
        assert.are.equal(fresh.text, AV.exposure("A").text)
    end)

    it("C2. inside one decision state the cached answer is reused (one computation)", function()
        local x0 = AV.exposure("A")
        local cache = AV._exp_cache
        local n = 0
        for _ in pairs(cache.v) do
            n = n + 1
        end
        AV.exposure("A")
        local m = 0
        for _ in pairs(AV._exp_cache.v) do
            m = m + 1
        end
        assert.are.equal(cache, AV._exp_cache)
        assert.are.equal(n, m)
        assert.truthy(x0)
    end)

    it("C3. a new prompt or a spent AP is a new decision state", function()
        local k0 = AV.state_key()
        State.pending_decision = { type = "arks_vision", player_key = "player1", context = {} }
        local k1 = AV.state_key()
        assert.are_not.equal(k0, k1)
        State.current_activation = { unit_id = "A", ap = 2 }
        local k2 = AV.state_key()
        State.current_activation.ap = 1
        assert.are_not.equal(k2, AV.state_key())
        -- another remote decision in front of the seat, the rest the same: a new state
        local k3 = AV.state_key()
        Bot._remote.cur = { id = 991 }
        assert.are_not.equal(k3, AV.state_key())
        Bot._remote.cur = nil
        assert.truthy(AV.board_key():find(AV.state_key(), 1, true), "the board key carries it")
    end)
end)
