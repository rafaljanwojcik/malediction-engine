-- S215 (Mad Jonru stage 5): Epitaph Librarian (docs/dev/jonru_deck_plan.md, row 5).
--
--   Epitaph Librarian (Unit, Unique, 7 echo): "Reclaim Spell: Whenever an enemy is defeated during this unit's
--   activation, you may play a basic or elite spell from its owner's discard pile. If you do, banish that spell after
--   resolving its effects. Death's Whisper."
--
-- Ruling 17 (the plan's table): paid; basic / elite, not a reaction-only swift; ignores the one-channel limit;
-- banished to its owner's banish pile; a cancelled one stays in the discard (FAQ Runefold, Ring of Time).
-- The door is Spells.cast_from_discard (Expropriate's replay in stage 11 reuses it).
--
-- First, Death's Whisper (plan finding 2): before S215 it was registered only through a LEGACY's skills, and no
-- legacy prints it, so a unit's Death's Whisper (In'Gor's, the Librarian's) did nothing in a real game.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local LIB = "Epitaph Librarian" -- ACC 3, POW 4/2, RNG 8, SPD 4, DEF 12, HP 16
local INGOR = "In'Gor, the Spiritbound"
local RAIDER = "Boneclaw Raider" -- DEF 12, HP 12
local HEAL = "Healing Light" -- channel, basic, 2: an ally recovers 5
local UNMAKE = "Unmake" -- channel, unique, 5
local WARD = "Ward of Valcaris" -- swift, reaction only

local said
local real_print
local saved_reactions

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = { RAIDER, RAIDER, RAIDER }
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    saved_reactions = {}
    for i, p in ipairs(Spells.SPELL_PLAYED_REACTIONS or {}) do
        saved_reactions[i] = p
    end
end)

after_each(function()
    _G.printToAll = real_print
    for i = #Spells.SPELL_PLAYED_REACTIONS, 1, -1 do
        Spells.SPELL_PLAYED_REACTIONS[i] = nil
    end
    for i, p in ipairs(saved_reactions) do
        Spells.SPELL_PLAYED_REACTIONS[i] = p
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---Answer the Reclaim offer with `key` (a card name or "decline"), the spell's target picker with `target`
---(nil: cancel), Death's Whisper with "top"; record the offers.
local function answers(key, target)
    local offers, whispers = {}, {}
    State._decision_auto_resolver = function(d)
        if d.type == "ability_choice" and d.context and d.context.source == "Reclaim Spell" then
            offers[#offers + 1] = d
            return key
        end
        if d.type == "action_select_spell_target" then
            if target then
                return { target_id = target }
            end
            return "cancel"
        end
        if d.type == "deaths_whisper" then
            whispers[#whispers + 1] = d
            return { place = "top" }
        end
        if d.type == "concurrent_trigger_order" then
            return d.context.options[1].value
        end
        if d.type == "concurrent_trigger_side" then
            return d.context.initiative_player
        end
        return nil
    end
    return offers, whispers
end

local function kill_by_attack(a, t)
    Combat._die_override = 19
    Combat._die_override_persist = true
    local done = false
    Actions.perform_attack(a, t, "melee", function()
        done = true
    end)
    Combat._die_override = nil
    Combat._die_override_persist = false
    return done
end

---The Librarian (Red, active), an enemy Raider at 2 health beside it, a damaged Red ally out of the way.
local function board()
    card_unit("lib", "player1", { 0, 1, 0 }, LIB)
    card_unit("t", "player2", { 1.6, 1, 0 }, RAIDER, 2)
    card_unit("ally", "player1", { 0, 1, 10 }, RAIDER, 3)
    activate("lib")
end

local function offered(d)
    local keys = {}
    for _, o in ipairs(d.context.options or {}) do
        keys[#keys + 1] = o.key
    end
    return keys
end

-- =========================================================================
describe("S215 C0 -- the card", function()
    it("C0a. the Librarian is supported with its printed stats and skills; Reclaim Spell is in SKILL_DB", function()
        local c = CARD_DB[LIB]
        assert.truthy(c, "Epitaph Librarian is in CARD_DB")
        assert.are.equal("unique", c.rank)
        assert.are.equal(7, c.echo_cost)
        assert.are.same({ { name = "Reclaim Spell", level = 1 }, { name = "Death's Whisper", level = 1 } }, c.skills)
        assert.are.same({ 3, 4, 2, 8, 4, 12, 16 }, {
            c.stats.accuracy,
            c.stats.power_hit,
            c.stats.power_graze,
            c.stats.range,
            c.stats.speed,
            c.stats.defense,
            c.stats.health,
        })
        assert.truthy(SKILL_DB["Reclaim Spell"])
    end)
end)

-- =========================================================================
describe("S215 DW -- Death's Whisper is live for a unit that prints it", function()
    it(
        "DW1. In'Gor (its unit skills only, no hand registration): a unit defeated within 6\" raises the prompt",
        function()
            local _, whispers = answers("decline")
            card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
            card_unit("v", "player2", { 3, 1, 0 }, RAIDER, 1)
            State.units.v.health = 0
            Combat.process_defeat("v", nil, function() end)
            assert.are.equal(1, #whispers, chat())
            assert.are.equal("player1", whispers[1].player_key)
        end
    )

    it("DW2. the Librarian's Death's Whisper prompts too; out of 6\" nothing", function()
        local _, whispers = answers("decline")
        card_unit("lb", "player2", { 0, 1, 0 }, LIB)
        card_unit("v", "player1", { 3, 1, 0 }, RAIDER, 1)
        card_unit("far", "player1", { 30, 1, 0 }, RAIDER, 1)
        State.units.far.health = 0
        Combat.process_defeat("far", nil, function() end)
        assert.are.equal(0, #whispers)
        State.units.v.health = 0
        Combat.process_defeat("v", nil, function() end)
        assert.are.equal(1, #whispers, chat())
        assert.are.equal("player2", whispers[1].player_key)
    end)

    it('DW2b. the bearer\'s own defeat ("a unit within 6 inches of this unit", by judgment): it looks too', function()
        local _, whispers = answers("decline")
        card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
        card_unit("e", "player2", { 30, 1, 0 }, RAIDER)
        State.units.ig.health = 0
        Combat.process_defeat("ig", nil, function() end)
        assert.are.equal(1, #whispers, chat())
        assert.are.equal("player1", whispers[1].player_key)
    end)

    it('DW2c. an ally (not an enemy) defeated within 6 inches: it looks ("a unit", any side)', function()
        local _, whispers = answers("decline")
        card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
        card_unit("al", "player1", { 3, 1, 0 }, RAIDER, 1)
        State.units.al.health = 0
        Combat.process_defeat("al", nil, function() end)
        assert.are.equal(1, #whispers, chat())
    end)

    it("DW3. a hand registration on top of the engine's (old specs, a legacy) still prompts once", function()
        local _, whispers = answers("decline")
        Legacies.register("player1", "Death's Whisper")
        Legacies.register("player1", "Death's Whisper")
        card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
        card_unit("v", "player2", { 3, 1, 0 }, RAIDER, 1)
        State.units.v.health = 0
        Combat.process_defeat("v", nil, function() end)
        assert.are.equal(1, #whispers, chat())
    end)

    it("DW4. re-armed by EffectRegistry.reset (a wiped bus) and by the reload's rehydrate", function()
        local _, whispers = answers("decline")
        Events.reset()
        EffectRegistry.reset()
        card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
        card_unit("v", "player2", { 3, 1, 0 }, RAIDER, 1)
        State.units.v.health = 0
        Combat.process_defeat("v", nil, function() end)
        assert.are.equal(1, #whispers)
        Events.reset()
        EffectRegistry.rehydrate_after_load()
        card_unit("v2", "player2", { -3, 1, 0 }, RAIDER, 1)
        State.units.v2.health = 0
        Combat.process_defeat("v2", nil, function() end)
        assert.are.equal(2, #whispers, chat())
    end)
end)

-- =========================================================================
describe("S215 RS -- Reclaim Spell", function()
    it("RS1. the Librarian kills an enemy: the offer lists its owner's spell; played, paid, then banished", function()
        local offers = answers(HEAL, "ally")
        local seen = {}
        Events.on("on_cards_banished", function(ev)
            seen[#seen + 1] = ev
        end, { source_id = "s215_watch" })
        State.players.player2.discard = { HEAL }
        board()
        assert.is_true(kill_by_attack("lib", "t"), chat())
        assert.is_nil(State.units.t)
        assert.are.equal(1, #offers, chat())
        assert.are.equal("player1", offers[1].player_key)
        assert.are.same({ HEAL, "decline" }, offered(offers[1]))
        assert.are.equal(8, State.units.ally.health, "the spell resolved: " .. chat())
        assert.are.equal(18, State.players.player1.echo, "paid its cost (2)")
        assert.are.equal(0, count(State.players.player2.discard, HEAL))
        assert.are.equal(1, count(State.players.player2.banish, HEAL), "banished into its OWNER's banish pile")
        assert.are.equal(0, count(State.players.player1.discard, HEAL))
        assert.are.equal(0, count(State.players.player1.hand, HEAL))
        assert.are.equal(1, #seen)
        assert.are.equal("player1", seen[1].by)
        assert.are.equal("player2", seen[1].owner)
        assert.are.equal("Reclaim Spell", seen[1].source)
        -- S219 (L2): the game log names the seat (never its key) and whose discard pile
        local log = table.concat(GameLog.lines(40), "\n")
        assert.truthy(log:find("Reclaim Spell: Red plays " .. HEAL .. " from Blue's discard pile", 1, true), log)
        assert.falsy(log:find("player1", 1, true), log)
    end)

    it("RS2. only during the Librarian's own activation: another ally's kill offers nothing", function()
        local offers = answers(HEAL, "ally")
        State.players.player2.discard = { HEAL }
        card_unit("lib", "player1", { 0, 1, 0 }, LIB)
        card_unit("k", "player1", { 5, 1, 0 }, RAIDER)
        card_unit("t", "player2", { 6.6, 1, 0 }, RAIDER, 2)
        activate("k")
        kill_by_attack("k", "t")
        assert.is_nil(State.units.t, "the ally's attack defeated the enemy: " .. chat())
        assert.are.equal(0, #offers)
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
    end)

    it("RS2b. an enemy dying in the enemy's activation (the Librarian's counterattack) offers nothing", function()
        local offers = answers(HEAL, "ally")
        State.players.player2.discard = { HEAL }
        card_unit("lib", "player1", { 0, 1, 0 }, LIB)
        State.units.lib.skills[#State.units.lib.skills + 1] = { name = "Counterattack", level = 1 }
        EffectRegistry.register_unit_skills("lib")
        card_unit("x", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        activate("x")
        Combat._die_override = 19
        Combat._die_override_persist = true
        Actions.perform_attack("x", "lib", "melee", function() end)
        Combat._die_override = nil
        Combat._die_override_persist = false
        assert.is_nil(State.units.x, chat())
        assert.are.equal(0, #offers)
    end)

    it("RS3. an ally defeated during the Librarian's activation offers nothing (enemies only)", function()
        local offers = answers(HEAL, "ally")
        State.players.player1.discard = { HEAL }
        board()
        State.units.ally.health = 0
        Combat.process_defeat("ally", nil, function() end)
        assert.are.equal(0, #offers)
    end)

    it("RS4. the list: basic and elite spells only -- no unique, no reaction-only swift, no unit card", function()
        local offers = answers("decline")
        State.players.player2.discard = { UNMAKE, WARD, RAIDER, HEAL, HEAL }
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(1, #offers, chat())
        assert.are.same({ HEAL, "decline" }, offered(offers[1]))
    end)

    it("RS4a. the door names why: a reaction-only swift, a unique spell, a unit card", function()
        State.players.player2.discard = { UNMAKE, WARD, RAIDER }
        board()
        assert.are.equal(
            "a reaction cannot be played out of a discard pile",
            Spells.cast_from_discard_refusal("player1", "player2", WARD, { extra_channel = true })
        )
        assert.are.equal("only a basic or elite spell", Spells.cast_from_discard_refusal("player1", "player2", UNMAKE))
        assert.are.equal("not a spell", Spells.cast_from_discard_refusal("player1", "player2", RAIDER))
        assert.are.equal("not in the discard pile", Spells.cast_from_discard_refusal("player1", "player2", HEAL))
    end)

    it("RS4b. nothing castable: no offer at all", function()
        local offers = answers(HEAL, "ally")
        State.players.player2.discard = { UNMAKE, WARD, RAIDER }
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(0, #offers)
    end)

    it("RS5. paid: a seat that cannot pay is not offered the spell", function()
        local offers = answers(HEAL, "ally")
        State.players.player2.discard = { HEAL }
        State.players.player1.echo = 1
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(0, #offers, chat())
        assert.are.equal(1, State.players.player1.echo)
    end)

    it("RS6. it ignores the one-channel limit, and the activation's channel count is unchanged after it", function()
        local offers = answers(HEAL, "ally")
        State.players.player2.discard = { HEAL }
        board()
        State.players.player1.hand = { HEAL, HEAL }
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.is_true(State.current_activation.channel_played)
        kill_by_attack("lib", "t")
        assert.are.equal(1, #offers, chat())
        assert.are.equal(1, count(State.players.player2.banish, HEAL), chat())
        assert.is_true(State.current_activation.channel_played)
        assert.are.equal(1, State.current_activation.channels_played_from_hand)
        assert.is_false(Spells.can_play_spell("player1", HEAL).valid, "the limit still holds for the hand")
    end)

    it("RS7. a cancelled (countered) spell stays in its owner's discard; the echo stays spent", function()
        answers(HEAL, "ally")
        table.insert(Spells.SPELL_PLAYED_REACTIONS, 1, {
            name = "s215_canceller",
            cancels = true,
            offer = function(_ctx, done)
                done({ cancelled = true, by = "test" })
            end,
        })
        State.players.player2.discard = { HEAL }
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(3, State.units.ally.health, "it did not resolve")
        assert.are.equal(1, count(State.players.player2.discard, HEAL), chat())
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
        assert.are.equal(0, count(State.players.player1.discard, HEAL))
        assert.are.equal(18, State.players.player1.echo)
    end)

    it(
        "RS8. the target picker cancelled: nothing played, nothing paid, the card is back in its owner's discard",
        function()
            local offers = answers(HEAL, nil)
            State.players.player2.discard = { HEAL }
            board()
            local done = kill_by_attack("lib", "t")
            assert.is_true(done, "the attack finished: " .. chat())
            assert.are.equal(1, #offers)
            assert.are.equal(1, count(State.players.player2.discard, HEAL))
            assert.are.equal(0, count(State.players.player1.hand, HEAL))
            assert.are.equal(20, State.players.player1.echo)
        end
    )

    it("RS9. declined: nothing moves", function()
        local offers = answers("decline")
        State.players.player2.discard = { HEAL }
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(1, #offers)
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.are.equal(20, State.players.player1.echo)
    end)

    it("RS10. a reload inside the cast (before payment) sends the card home, not to a banish pile", function()
        State.players.player1.hand = { HEAL }
        Spells.settle_cast_tails({
            {
                kind = "nested",
                player_key = "player1",
                plunder_card = HEAL,
                plunder_opponent = "player2",
                uncast_home = true,
                keys = {},
            },
        })
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
        assert.are.equal(0, count(State.players.player1.hand, HEAL))
    end)

    it("RS10b. the door's nested record carries uncast_home through Flow's plain copy", function()
        local rec_seen = nil
        State._decision_auto_resolver = function(d)
            if d.type == "ability_choice" and d.context and d.context.source == "Reclaim Spell" then
                return HEAL
            end
            if d.type == "action_select_spell_target" then
                rec_seen = Spells.open_cast_tails_record()
                return { target_id = "ally" }
            end
            return nil
        end
        State.players.player2.discard = { HEAL }
        board()
        kill_by_attack("lib", "t")
        assert.is_table(rec_seen, chat())
        local nested = nil
        for _, e in ipairs(rec_seen) do
            if e.kind == "nested" then
                nested = e
            end
        end
        assert.is_table(nested)
        assert.is_true(nested.uncast_home)
        assert.are.equal("player2", nested.plunder_opponent)
    end)
end)

-- =========================================================================
describe("S215 BOT -- the bot", function()
    local function offer_d(pk, names)
        local opts = {}
        for _, n in ipairs(names) do
            opts[#opts + 1] = { key = n, label = n }
        end
        opts[#opts + 1] = { key = "decline", label = "Decline", decline = true }
        return {
            type = "ability_choice",
            player_key = pk,
            context = { source = "Reclaim Spell", options = opts, default = "decline", data = { owner = "player2" } },
        }
    end

    it("B1. the bot plays a spell it would cast anyway, with the cast plan armed for its targets", function()
        board()
        local list = Bot.SPECIFIC.ability_choice(offer_d("player1", { HEAL }))
        assert.are.equal(HEAL, list[1].value)
        assert.truthy(list[1].before, "the plan recipe rides the answer")
    end)

    it("B2. it declines when the cast would break its echo reserve", function()
        board()
        State.players.player1.echo = 4
        local real = Bot.echo_reserve
        Bot.echo_reserve = function()
            return 3
        end
        local ok, list = pcall(Bot.SPECIFIC.ability_choice, offer_d("player1", { HEAL }))
        Bot.echo_reserve = real
        assert.is_true(ok, tostring(list))
        assert.are.equal("decline", list[1].value)
        assert.is_nil(list[1].before)
    end)

    it("B3. a generic answer exists (s81) and the Normal level answers the offer with the spell", function()
        local d = offer_d("player1", { HEAL })
        board()
        assert.is_table(Bot.GENERIC.ability_choice, "a generic answer exists")
        local list = Bot.SPECIFIC.ability_choice(d)
        assert.are.equal(HEAL, list[1].value)
    end)

    it("B4. Reclaim Spell has a PP.SKILL_TAGS row", function()
        assert.is_not_nil(Bot._PP.SKILL_TAGS["Reclaim Spell"])
    end)
end)

-- =========================================================================
-- Fix round (2026-12-08, two reviews of stages 3-5)
-- =========================================================================
local REVERSION = "Reversion" -- swift, elite, 3: cancel; the card returns to its OWNER's hand at the activation's end
local BINDINGS = "Dark Bindings" -- channel, elite, 2: exhaust a BASIC enemy
local DISCHARGE = "Liastrum Discharge" -- channel, basic, 3: 2 damage to an enemy (4 after a hit)

---The answers `answers` gives, plus: Blue answers the spell_play window with Reversion when it is offered.
local function answers_with_reversion(key, target)
    local offers, whispers = answers(key, target)
    local inner = State._decision_auto_resolver
    State._decision_auto_resolver = function(d)
        if d.type == "swift_reaction" then
            if d.player_key == "player2" then
                return { card_name = REVERSION }
            end
            return nil
        end
        return inner(d)
    end
    return offers, whispers
end

describe("S215 FX -- fix round", function()
    it(
        "FX1. Reversion against a reclaimed spell returns it to its OWNER's hand; the caster's own copy stays",
        function()
            local seen = {}
            Events.on("on_cards_banished", function(ev)
                seen[#seen + 1] = ev
            end, { source_id = "s215_watch" })
            answers_with_reversion(HEAL, "ally")
            State.players.player2.discard = { HEAL }
            State.players.player2.hand = { REVERSION }
            State.players.player1.discard = { HEAL } -- Red's own copy of the same name
            board()
            kill_by_attack("lib", "t")
            assert.are.equal(3, State.units.ally.health, "Reversion cancelled it: " .. chat())
            assert.are.equal(1, count(State.players.player2.discard, REVERSION), "Reversion was played: " .. chat())
            Actions.end_activation()
            assert.are.equal(1, count(State.players.player2.hand, HEAL), "back in its OWNER's hand: " .. chat())
            assert.are.equal(0, count(State.players.player2.discard, HEAL))
            assert.are.equal(0, count(State.players.player2.banish, HEAL), "a cancelled cast is not banished")
            assert.are.equal(1, count(State.players.player1.discard, HEAL), "Red's own copy did not move")
            assert.are.equal(0, count(State.players.player1.hand, HEAL))
            assert.are.equal(0, #seen, "no banish was reported")
        end
    )

    it("FX1b. Reversion against Spell Plunder's nested cast: the plundered card goes to its OWNER's hand", function()
        answers_with_reversion(nil, nil)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player2.discard = { HEAL }
        State.players.player2.hand = { REVERSION }
        State.players.player1.discard = { HEAL }
        activate("a")
        Spells._resolvers["spell_plunder"](
            Spells.DEFINITIONS["Spell Plunder"],
            { HEAL, "b" },
            "player1",
            function() end
        )
        assert.are.equal(4, State.units.b.health, "cancelled: " .. chat())
        Actions.end_activation()
        assert.are.equal(1, count(State.players.player2.hand, HEAL), chat())
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "Red's own copy did not move")
        assert.are.equal(0, count(State.players.player1.hand, HEAL))
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
    end)

    it("FX1c. Reversion against the caster's OWN spell still returns it to the caster's hand", function()
        answers_with_reversion(nil, nil)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("b", "player1", { 3, 1, 0 }, RAIDER, 4)
        State.players.player2.hand = { REVERSION }
        State.players.player1.hand = { HEAL }
        activate("a")
        Spells.play_spell("player1", HEAL, { "b" }, function() end)
        Actions.end_activation()
        assert.are.equal(1, count(State.players.player1.hand, HEAL), chat())
        assert.are.equal(0, count(State.players.player2.hand, HEAL))
    end)

    it("FX2. after a Reclaim cast the bot still offers its own spells this activation", function()
        answers(HEAL, "ally")
        State.players.player2.discard = { HEAL }
        board()
        State.players.player1.hand = { HEAL }
        local names = function()
            local out = {}
            for _, s in ipairs(Bot.castable_spells("player1", "lib")) do
                out[#out + 1] = s.card_name
            end
            return out
        end
        assert.are.same({ HEAL }, names(), "control: castable before the kill")
        kill_by_attack("lib", "t")
        assert.are.equal(1, count(State.players.player2.banish, HEAL), "the Reclaim cast resolved: " .. chat())
        assert.is_true(Spells.can_play_spell("player1", HEAL).valid, "the engine lets the seat cast")
        assert.are.same({ HEAL }, names(), "the bot's list agrees with the engine")
        -- a rules reader of "you played a spell this activation" (Spell Strike) still sees the Reclaim cast
        assert.is_true(State.current_activation.spells_played_by.player1 == true)
    end)

    it("FX2b. a spell played from the hand still ends the bot's one-spell budget (control)", function()
        answers(HEAL, "ally")
        board()
        State.players.player1.hand = { HEAL, HEAL }
        Spells.play_spell("player1", HEAL, { "ally" }, function() end)
        assert.are.equal(0, #Bot.castable_spells("player1", "lib"))
    end)

    it(
        "FX3. Reclaim lists only spells with a legal target now: Dark Bindings with no basic enemy (Raiders are elite)",
        function()
            local offers = answers("decline")
            State.players.player2.discard = { BINDINGS, HEAL }
            board()
            kill_by_attack("lib", "t")
            assert.are.equal(1, #offers, chat())
            assert.are.same({ HEAL, "decline" }, offered(offers[1]))
        end
    )

    it("FX3b. nothing with a target: no prompt at all", function()
        local offers = answers("decline")
        State.players.player2.discard = { BINDINGS }
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(0, #offers, chat())
    end)

    it("FX3c. control: with a basic enemy on the table Dark Bindings is listed", function()
        local offers = answers("decline")
        State.players.player2.discard = { BINDINGS }
        card_unit("e2", "player2", { 20, 1, 0 }, "Corpseleech") -- basic
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(1, #offers, chat())
        assert.are.same({ BINDINGS, "decline" }, offered(offers[1]))
    end)

    -- S216 (leftover L2): the slot-list arm of Spells.spell_target_live. Answer the Call's FIRST slot is a card_name
    -- slot over the CASTER's hand (a unit card); with no unit in hand it has no candidate and is not listed.
    it(
        "FX3d. a slot-list spell whose first slot has no candidate is not listed (Answer the Call, no unit in hand)",
        function()
            local offers = answers("decline")
            State.players.player2.discard = { "Answer the Call", HEAL }
            board()
            kill_by_attack("lib", "t")
            assert.are.equal(1, #offers, chat())
            assert.are.same({ HEAL, "decline" }, offered(offers[1]))
            assert.is_false(Spells.spell_target_live("player1", "Answer the Call"))
        end
    )

    it("FX3e. control: a unit card in the caster's hand makes Answer the Call listed", function()
        local offers = answers("decline")
        State.players.player2.discard = { "Answer the Call", HEAL }
        State.players.player1.hand = { "Corpseleech" }
        board()
        assert.is_true(Spells.spell_target_live("player1", "Answer the Call"))
        kill_by_attack("lib", "t")
        assert.are.equal(1, #offers, chat())
        assert.are.same({ "Answer the Call", HEAL, "decline" }, offered(offers[1]))
    end)

    it("FX4. Death's Whisper fires once per bearer: two of a seat's units in range, two looks", function()
        local _, whispers = answers("decline")
        card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
        card_unit("lb", "player1", { 6, 1, 0 }, LIB)
        card_unit("v", "player2", { 3, 1, 0 }, RAIDER, 1)
        State.units.v.health = 0
        Combat.process_defeat("v", nil, function() end)
        assert.are.equal(2, #whispers, chat())
        assert.are.equal("player1", whispers[1].player_key)
        assert.are.equal("player1", whispers[2].player_key)
    end)

    it("FX4b. only the bearers in range count: one in, one out, one look", function()
        local _, whispers = answers("decline")
        card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
        card_unit("lb", "player1", { 30, 1, 0 }, LIB)
        card_unit("v", "player2", { 3, 1, 0 }, RAIDER, 1)
        State.units.v.health = 0
        Combat.process_defeat("v", nil, function() end)
        assert.are.equal(1, #whispers, chat())
    end)

    it("FX4c. the second look sees the deck the first left: a card put on the bottom is not shown again", function()
        local shown = {}
        answers("decline")
        local inner = State._decision_auto_resolver
        State._decision_auto_resolver = function(d)
            if d.type == "deaths_whisper" then
                shown[#shown + 1] = d.context.card
                return { place = "bottom" }
            end
            return inner(d)
        end
        State.players.player1.deck = { "A", "B", "C" }
        local real = Bridge.move_deck_top_to_bottom
        Bridge.move_deck_top_to_bottom = function()
            return true
        end
        card_unit("ig", "player1", { 0, 1, 0 }, INGOR)
        card_unit("lb", "player1", { 6, 1, 0 }, LIB)
        card_unit("v", "player2", { 3, 1, 0 }, RAIDER, 1)
        State.units.v.health = 0
        local ok, err = pcall(Combat.process_defeat, "v", nil, function() end)
        Bridge.move_deck_top_to_bottom = real
        assert.is_true(ok, tostring(err))
        assert.are.same({ "A", "B" }, shown)
        assert.are.same({ "C", "A", "B" }, State.players.player1.deck)
    end)

    it("FX7. Molech's Augury does not fire for a Reclaim from the ENEMY's discard (\"your discard pile\")", function()
        answers(HEAL, "ally")
        local fired = {}
        Events.on("on_spell_played_from_discard", function(data)
            fired[#fired + 1] = data
        end, { source_id = "s215_watch_molech" })
        State.players.player2.discard = { HEAL }
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(1, count(State.players.player2.banish, HEAL), chat())
        assert.are.equal(0, #fired)
    end)
end)

describe("S215 FX -- Death's Whisper is armed at module load", function()
    it(
        "FX8. the listener is on the bus as the engine loads (a fresh game, the headless harness, the console)",
        function()
            local found = {}
            for _, h in ipairs(PRISTINE_EVENTS.handlers.on_unit_defeated or {}) do
                if type(h) == "table" and type(h.source_id) == "string" then
                    found[h.source_id] = true
                end
            end
            assert.is_true(found["legacy:deaths_whisper:player1"] == true, "player1's listener at load")
            assert.is_true(found["legacy:deaths_whisper:player2"] == true, "player2's listener at load")
        end
    )
end)

describe("S215 FX -- the offer's gates (review B3)", function()
    it("FX9. the offer's price label: '<spell> (<price> echo)', the engine's price", function()
        local offers = answers("decline")
        State.players.player2.discard = { HEAL, DISCHARGE }
        card_unit("e2", "player2", { 20, 1, 0 }, RAIDER) -- an enemy left for Liastrum Discharge
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(1, #offers, chat())
        local labels = {}
        for _, o in ipairs(offers[1].context.options) do
            labels[#labels + 1] = o.label
        end
        assert.are.same({ "Healing Light (2 echo)", "Liastrum Discharge (3 echo)", "Decline" }, labels)
    end)

    it("FX10. a stopped bot seat (on the roster, the loop not driving) is not offered Reclaim Spell", function()
        local offers = answers(HEAL, "ally")
        State.players.player2.discard = { HEAL }
        State.bot_players = { player1 = true }
        State.set_bot_driving(false)
        board()
        kill_by_attack("lib", "t")
        assert.are.equal(0, #offers, chat())
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.are.equal(20, State.players.player1.echo)
    end)

    it("FX11. the offer is live only in its own activation, with the Librarian on the table", function()
        answers("decline")
        local captured = nil
        local real = Templates.ability_choice
        Templates.ability_choice = function(o)
            if o.source == "Reclaim Spell" then
                captured = o
            end
            return real(o)
        end
        State.players.player2.discard = { HEAL }
        board()
        local ok, err = pcall(kill_by_attack, "lib", "t")
        Templates.ability_choice = real
        assert.is_true(ok, tostring(err))
        assert.is_table(captured, chat())
        assert.is_true(captured.live(), "live while its activation runs")
        local act = State.current_activation
        local copy = {}
        for k, v in pairs(act) do
            copy[k] = v
        end
        State.current_activation = copy
        assert.is_false(captured.live(), "another activation record: the moment has passed")
        State.current_activation = act
        local lib = State.units.lib
        State.units.lib = nil
        assert.is_false(captured.live(), "the Librarian gone: the moment has passed")
        State.units.lib = lib
    end)
end)

describe("S215 BOT -- the tie-break (review B3)", function()
    it("B5. two spells of one value tier: the costlier one (Liastrum Discharge 3 over Healing Light 2)", function()
        board()
        local opts = {
            { key = HEAL, label = HEAL },
            { key = DISCHARGE, label = DISCHARGE },
            { key = "decline", label = "Decline", decline = true },
        }
        local d = {
            type = "ability_choice",
            player_key = "player1",
            context = { source = "Reclaim Spell", options = opts, default = "decline", data = { owner = "player2" } },
        }
        local list = Bot.SPECIFIC.ability_choice(d)
        assert.are.equal(DISCHARGE, list[1].value)
        -- and the other order of the options gives the same answer
        d.context.options = { opts[2], opts[1], opts[3] }
        assert.are.equal(DISCHARGE, Bot.SPECIFIC.ability_choice(d)[1].value)
    end)
end)
