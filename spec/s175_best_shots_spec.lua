-- S175 (anti-passivity round 2; the owner: "The bot is supposed to play, even if its highly likely it will loose and
-- engine shows it small chances of success"): the view's BEST SHOTS facts (AB.best_shots: the seat's top attacks
-- this round by expected mastery, kill chance 0 included, with the hit chance, mean damage, kill chance and worth;
-- with no legal attack, the closest own unit and enemy), the deck-end standing (AB.deck_end_standing) and the
-- sentence an exposure stop on an attack or a charge gets while the seat is not winning (AB.losing_risk_words).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local RAIDER = "Boneclaw Raider"
local GRIZA = "Griza, Lingering Wound"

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

-- S189 (item 4d): behind on mastery (10 to 12 in these examples) the sentence says so with the score; the
-- deck-end "losing" sentence is kept for a seat that is not behind on mastery
local function BEHIND(AV)
    return string.format(AV.BEHIND_RISK_WORDS, 10, 12)
end

describe("S175 anti-passivity: BEST SHOTS, the deck-end standing, the losing-risk words (Lua)", function()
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

    it("B1. an attack with no kill chance is listed, with the hit chance, mean damage, kill and worth", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("S", "player2", { 1.6, 1, 0 }, GRIZA) -- the Seeker at full health
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        local bs = AV.best_shots("player1", ids())
        assert.is_table(bs)
        assert.is_table(bs.shots, "a legal attack: shots, not none")
        assert.is_nil(bs.none)
        local e = bs.shots[1]
        assert.are.equal(0, e.kill, "PRECONDITION: the Seeker cannot be defeated this round")
        assert.are.equal(AV.code("M"), e.unit)
        assert.are.equal(AV.code("S"), e.target)
        assert.is_true(e.hit > 0 and e.hit <= 100, tostring(e.hit))
        assert.is_true(e.mean > 0)
        assert.are.equal(Combat.defeat_mastery(GRIZA), e.worth)
        assert.are.equal(0, e.ev)
        -- the same reading as GAINS (one calculator): the kill chance and mean damage of the same pair
        local g = AV.gains("player1", ids())[1]
        assert.are.equal(g.kill, e.kill)
        assert.are.equal(g.mean, e.mean)
    end)

    it("B2. the top three over every pair, by expected mastery, then mean damage", function()
        card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
        card_unit("M2", "player1", { 0, 1, 3 }, MAULER)
        card_unit("E1", "player2", { 1.6, 1, 0 }, RAIDER, 1) -- a likely kill
        card_unit("E2", "player2", { -1.6, 1, 0 }, GRIZA) -- no kill
        card_unit("E3", "player2", { 1.6, 1, 3 }, GRIZA) -- no kill
        local AV = board()
        local rows = AV.shot_rows("player1", ids())
        assert.is_true(#rows > 3, "PRECONDITION: more than three attacks this round (" .. #rows .. ")")
        local bs = AV.best_shots("player1", ids(), rows)
        assert.are.equal(3, #bs.shots)
        -- catches: an order of its own (the kill chance alone, the ids order), or more than three
        for k = 2, #bs.shots do
            local a, b = bs.shots[k - 1], bs.shots[k]
            assert.is_true(a.ev > b.ev or (a.ev == b.ev and a.mean >= b.mean), k .. ": " .. a.ev .. "/" .. b.ev)
        end
        assert.are.equal(AV.code("E1"), bs.shots[1].target, "the likely kill first")
        assert.is_true(bs.shots[1].kill > 0)
        -- a zero-kill attack is still listed after it
        local zero = false
        for _, s in ipairs(bs.shots) do
            zero = zero or s.kill == 0
        end
        assert.is_true(zero, "an attack with kill 0 listed")
    end)

    it("B3. no legal attack: the closest own unit that can still act and its nearest enemy, rim to rim", function()
        card_unit("M1", "player1", { 0, 1, 0 }, MAULER)
        card_unit("M2", "player1", { 0, 1, -20 }, MAULER)
        card_unit("X", "player1", { 0, 1, 25 }, MAULER) -- closest, but exhausted: it cannot act this round
        State.units.X.exhausted = true
        card_unit("E1", "player2", { 0, 1, 30 }, RAIDER)
        card_unit("E2", "player2", { 0, 1, 40 }, RAIDER)
        local AV = board()
        local bs = AV.best_shots("player1", ids())
        assert.is_table(bs)
        assert.is_nil(bs.shots)
        assert.is_table(bs.none)
        assert.are.equal(AV.code("M1"), bs.none.unit)
        assert.are.equal(AV.code("E1"), bs.none.target)
        local want = 30 - Movement.base_radius_of(State.units.M1) - Movement.base_radius_of(State.units.E1)
        assert.is_true(math.abs(bs.none.dist - want) < 0.11, bs.none.dist .. " vs " .. want)
        assert.is_true(bs.none.moves > 0)
        -- every own unit exhausted: nothing to say
        State.units.M1.exhausted, State.units.M2.exhausted = true, true
        assert.is_nil(AV.best_shots("player1", ids()))
    end)

    it("B4. outside the action phase: none; the view carries best_shots and the standing", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        local v = AV.view("M", false)
        assert.is_table(v.me.best_shots)
        assert.is_table(v.me.best_shots.shots)
        assert.is_table(v.me.standing)
        State.current_phase = "deploy"
        assert.is_nil(AV.best_shots("player1", ids()))
    end)

    it("S1. the deck-end standing: the clock's result, else the mastery now", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.mastery, State.players.player2.mastery = 20, 20
        State.players.player1.deck, State.players.player2.deck = {}, {}
        local AV = board()
        assert.are.equal("both", AV.clock("player1").first_short, "PRECONDITION: both decks empty")
        local st = AV.deck_end_standing("player1")
        assert.are.equal("a draw", st.result)
        assert.is_number(st.deck_end)
        State.players.player1.mastery = 19
        assert.are.equal("you lose", AV.deck_end_standing("player1").result)
        State.players.player1.mastery = 21
        assert.are.equal("you win", AV.deck_end_standing("player1").result)
        -- the view's field
        assert.are.equal("you win", AV.view(nil, false).me.standing.result)
    end)

    it("X1. the losing-risk words: on a charge or a move made to attack, not a plain move, not when winning", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.mastery, State.players.player2.mastery = 10, 12
        State.players.player1.deck, State.players.player2.deck = {}, {}
        local AV = board()
        assert.are.equal(BEHIND(AV), AV.losing_risk_words("M", { kind = "charge" }))
        assert.are.equal(BEHIND(AV), AV.losing_risk_words("M", { kind = "move", attack = true }))
        assert.are.equal(BEHIND(AV), AV.losing_risk_words("M", { kind = "move", target = "E" }))
        assert.is_nil(AV.losing_risk_words("M", { kind = "move" }), "a plain move")
        State.players.player1.mastery = 12
        assert.are.equal(AV.LEVEL_RISK_WORDS, AV.losing_risk_words("M", { kind = "charge" }), "level: a draw")
        State.players.player1.mastery = 13
        assert.is_nil(AV.losing_risk_words("M", { kind = "charge" }), "winning")
    end)

    it("X2. an exposure stop on a charge carries the words; on a plain move it does not", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.players.player1.mastery, State.players.player2.mastery = 10, 12
        State.players.player1.deck, State.players.player2.deck = {}, {}
        local AV = board()
        -- the exposure itself is AB.exposure's (its own specs); a landing that can defeat it, and where it stands none
        AV.exposure = function(_, x)
            if x then
                return { now = { pkill = 0.5, mean = 9 }, hp = 5, text = "M exposed there" }
            end
            return { now = { pkill = 0, mean = 0 } }
        end
        local c = AV.exposure_stop("M", { 5, 1.1, 5 }, 0, { kind = "charge" })
        assert.is_table(c, "PRECONDITION: the stop is made")
        assert.truthy(c.text:find("M exposed there", 1, true), "the facts stay")
        assert.truthy(c.text:find(BEHIND(AV), 1, true), c.text)
        local m = AV.exposure_stop("M", { 5, 1.1, 5 }, 0, { kind = "move" })
        assert.is_table(m)
        assert.falsy(m.text:find(BEHIND(AV), 1, true), m.text)
    end)

    it("X3. 'move to reach' (a move made to attack, the reach_point query) carries the words in its stop", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 4.5, 1, 0 }, RAIDER) -- one move away
        State.players.player1.mastery, State.players.player2.mastery = 10, 12
        State.players.player1.deck, State.players.player2.deck = {}, {}
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        local AV = board()
        AV.exposure = function(_, x)
            if x then
                return { now = { pkill = 0.5, mean = 9 }, hp = 5, text = "M exposed there" }
            end
            return { now = { pkill = 0, mean = 0 } }
        end
        local rp = AV.query({ op = "reach_point", unit = AV.code("M"), target = AV.code("E") })
        assert.is_number(rp.x, "PRECONDITION: a landing to attack from")
        assert.is_table(rp.stops, "PRECONDITION: the exposure stop")
        local txt = AV.stop_texts(rp.stops)
        assert.truthy(txt:find(BEHIND(AV), 1, true), txt)
    end)

    it("X4. a move to reach for a RANGED attack carries the words too (no melee target names it)", function()
        local ARCHER = "Deadeye Archer"
        local rng = Bridge._map_card_stats(CARD_DB[ARCHER]).rng
        assert.is_true((tonumber(rng) or 0) > 1, "PRECONDITION: a ranged unit")
        card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
        card_unit("E", "player2", { rng + 4, 1, 0 }, RAIDER) -- out of range now, in range after one move
        State.players.player1.mastery, State.players.player2.mastery = 10, 12
        State.players.player1.deck, State.players.player2.deck = {}, {}
        State.current_activation = { unit_id = "A", ap_remaining = 2, ap = 2 }
        local AV = board()
        AV.exposure = function(_, x)
            if x then
                return { now = { pkill = 0.5, mean = 9 }, hp = 5, text = "A exposed there" }
            end
            return { now = { pkill = 0, mean = 0 } }
        end
        local rp = AV.query({ op = "reach_point", unit = AV.code("A"), target = AV.code("E"), kind = "ranged" })
        assert.is_number(rp.x, "PRECONDITION: a landing to shoot from")
        assert.are.equal("ranged", rp.attack_type, "PRECONDITION: the ranged landing")
        assert.is_table(rp.stops, "PRECONDITION: the exposure stop")
        local txt = AV.stop_texts(rp.stops)
        -- catches: the reach_point move not marked as an attack (a ranged landing names no melee target)
        assert.truthy(txt:find(BEHIND(AV), 1, true), txt)
    end)
end)
