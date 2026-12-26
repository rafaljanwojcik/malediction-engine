-- S199 (Nar'Tak stage 2): the bot's cast reads and the agent view's cast price see Disruptor.
--
-- Spells.get_echo_cost carries the surcharge (Spells.disruptor_surcharge), and the bot prices its own
-- casts through it (Bot.castable_spells: the cost it plans with, and whether the cast is affordable).
-- The agent view's AB.spell_price names each modifier of a cast row's price; Disruptor is named with
-- its bearer, before the reductions, as the engine adds it.
--
-- Every unit is a REAL CARD_DB row; the Charm arrives through the real equip path.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local CHARM = "Intemerate Charm"
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light" -- channel 2, an ally recovers 5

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

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

---Red's active Raider `act`, a hurt Red ally, Blue's Charm bearer `brg` 2.9" (rim) away.
local function board(echo)
    card_unit("act", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("ally", "player1", { 0, 1, -3 }, RAIDER, 4)
    card_unit("brg", "player2", { 4.4, 1, 0 }, RAIDER)
    local ok, why = EffectRegistry.equip_attachment("brg", CHARM)
    assert(ok == true, "equip refused: " .. tostring(why))
    State.players.player1.hand = { HEAL }
    State.players.player1.echo = echo
    State.players.player2.echo = 10
    activate("act")
    assert.is_true(Movement.is_within("brg", "act", 3), "fixture: the bearer is within 3 inches")
end

local function castable_cost(pk, uid, name)
    for _, e in ipairs(Bot.castable_spells(pk, uid)) do
        if e.card_name == name then
            return e.cost
        end
    end
    return nil
end

describe("S199 -- the bot and the agent view read Disruptor", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        State.round = 2
        State.current_phase = "action"
        State._legacy_effects = {}
        State.terrain_pieces = {}
        State.bot_players = {}
        State.initiative = "player1"
        State.active_player = "player1"
    end)
    after_each(function()
        State.pending_decision = nil
        State.current_activation = nil
        State.activation_spell_effects = {}
        State.bot_players = {}
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    it("B1. the bot's own cast list plans Healing Light at 5, and drops it when 5 is out of reach", function()
        board(10)
        State.bot_players = { player1 = "normal" }
        assert.are.equal(0, Bot.echo_reserve("player1"), "fixture: no deploy reserve")
        assert.are.equal(5, castable_cost("player1", "act", HEAL))
        State.players.player1.echo = 4
        -- catches: a bot read priced at the printed 2
        assert.is_nil(castable_cost("player1", "act", HEAL))
        -- control: with the bearer gone the 2 is back in reach
        EffectRegistry.unequip_attachment("brg", CHARM)
        assert.are.equal(2, castable_cost("player1", "act", HEAL))
    end)

    it("V1. the agent view's cast price names Disruptor and its bearer, before Spell Focus", function()
        board(10)
        local AV = fresh_av()
        AV.C.me = "player1"
        local price, why = AV.spell_price("player1", HEAL)
        assert.are.equal(5, price)
        assert.are.equal("2 + 3 Disruptor (" .. AV.code("brg") .. ")", why)
        State.current_activation.spell_focus_active = true
        price, why = AV.spell_price("player1", HEAL)
        assert.are.equal(4, price)
        -- catches: the parts out of the engine's order, or the engine's price said as unexplained
        assert.are.equal("2 + 3 Disruptor (" .. AV.code("brg") .. ") - 1 Spell Focus", why)
    end)

    it("V3. the Transmuter prompt quotes the engine's price (context.prices), not printed - 2", function()
        board(10)
        local AV = fresh_av()
        AV.C.me = "player1"
        State.players.player1.legacy_card = "Liena, Who Dreams"
        local drown = "Drown in Oblivion"
        local s = AV.legacy_prompt_info("player1", "liastrum_transmuter", {
            playable = { drown },
            discount = 2,
            prices = { [drown] = 3 },
        })
        -- catches: "2 -> 0" (the printed cost less 2) while the engine charges 3
        assert.truthy(s:find(drown .. " (2 -> 3 echo: 2 + 3 Disruptor (" .. AV.code("brg") .. ") - 2)", 1, true), s)
        -- control: no prices in the context keeps the old formula
        s = AV.legacy_prompt_info("player1", "liastrum_transmuter", { playable = { drown }, discount = 2 })
        assert.truthy(s:find(drown .. " (2 -> 0 echo)", 1, true), s)
    end)

    it("V4. the deck-end spell kills list only a spell the seat can pay for at the engine's price", function()
        board(6)
        card_unit("prey", "player2", { -10, 1, 10 }, RAIDER, 4)
        State.players.player1.hand = { "Unmake" }
        local AV = fresh_av()
        AV.C.me = "player1"
        local function listed()
            local out = AV.deck_end_kills("player1", { "act", "ally", "brg", "prey" }, {})
            return out.spell_kills
        end
        -- catches: Unmake (printed 5) listed with 6 echo while the engine charges 5 + 3 = 8
        assert.is_nil(listed())
        State.players.player1.echo = 8
        local sk = listed()
        assert.truthy(
            sk and sk[1] and sk[1]:find("Unmake (8) kills " .. AV.code("prey"), 1, true),
            tostring(sk and sk[1])
        )
        -- control: the bearer gone, the printed 5
        EffectRegistry.unequip_attachment("brg", CHARM)
        State.players.player1.echo = 6
        sk = listed()
        assert.truthy(sk and sk[1] and sk[1]:find("Unmake (5) kills ", 1, true), tostring(sk and sk[1]))
    end)

    it("V5. a swift window's row quotes the engine's price", function()
        board(10)
        local drown = "Drown in Oblivion"
        State.players.player1.hand = { drown }
        local AV = fresh_av()
        AV.C.me = "player1"
        local d =
            { type = "proactive_swift_window", player_key = "player1", context = { available_swifts = { drown } } }
        local out = AV.full_options({ pk = "player1", kind = "decision", decision = d })
        -- catches: the printed 2 on a row the engine charges 5 for
        -- S294 pass 2 (rules check B16): the row names the price's parts after the "(N)", as the action menu does
        assert.are.equal("cast " .. drown .. " (5) [2 + 3 Disruptor (E1)]", out and out[1] and out[1].label)
        EffectRegistry.unequip_attachment("brg", CHARM)
        out = AV.full_options({ pk = "player1", kind = "decision", decision = d })
        assert.are.equal("cast " .. drown .. " (2)", out and out[1] and out[1].label, "control")
    end)

    it("V2. the bearer's own side: no Disruptor in its price", function()
        board(10)
        State.players.player2.hand = { HEAL }
        local AV = fresh_av()
        AV.C.me = "player2"
        local price, why = AV.spell_price("player2", HEAL)
        assert.are.equal(2, price)
        assert.is_nil(why)
    end)
end)
