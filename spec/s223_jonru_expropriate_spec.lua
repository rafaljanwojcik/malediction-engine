-- S223 (Mad Jonru stage 11): Expropriate in lua/effects/jonru_spells.lua, the after-cancel step
-- (Spells.queue_after_cancel / Spells.run_after_cancel, run in every cast door) and the replay door's new options
-- (Spells.cast_from_discard: any_rank, grant_extra, banish_after = false) -- docs/dev/jonru_deck_plan.md row 11;
-- docs/decisions.md, "Mad Jonru deck stages 11-12".
--
--   Expropriate (swift, unique, 5): "As a spell is played, banish a card of its rank from your discard pile. If you
--   do, cancel that spell, then you may play that spell without spending echo."
--
-- Every card is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()
local REAL_PROMPT = Phases._prompt_action

local EXP = "Expropriate"
local HEAL = "Healing Light" -- channel, basic, 2: "An ally recovers 5 health."
local TWIN = "Twin Flames" -- channel, basic, 2: up to two enemies, 2 damage each
local PLUNDER = "Spell Plunder" -- channel, elite, 3
local NEUTRAL = "Neutralizing Ward" -- swift, elite, 3, reaction-only (a channel being played)
local LD = "Liastrum Decimation" -- channel, unique, X
local TRIUMPH = "Triumph Over Weakness" -- channel, unique, 3
local LEECH = "Corpseleech" -- unit, basic
local ATROCITY = "Preserved Atrocity" -- unit, elite
local COLLECTOR = "Jonru's Collector" -- unit, basic, Echoing
local RAIDER = "Boneclaw Raider"
local KNIGHT = "Knight of Astaris"

local said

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
    APSkills.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].deck = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 10
    end
    Bot._levels = {}
    Bot._cast_plan = nil
    State.set_bot_driving(false)
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    _G.__s223_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = _G.__s223_print
    Phases._prompt_action = REAL_PROMPT
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    State.bot_players = {}
    State.set_bot_driving(false)
    Actions._saved_activation = nil
    Flow._record = nil
    Bot._levels = {}
    Bot._cast_plan = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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

local function ptype()
    local d = State.pending_decision
    return d and d.type, d and d.player_key
end

local function option_values()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        out[#out + 1] = type(o) == "table" and (o.value or o.key) or o
    end
    table.sort(out)
    return out
end

---Red's Raider `a` (damaged, active), Blue's Knight `k` (damaged) far off. Red holds Healing Light; Blue holds
---Expropriate and a basic Corpseleech card in its discard pile.
local function board()
    card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 4)
    card_unit("k", "player2", { 12, 1, 12 }, KNIGHT, 4)
    State.players.player1.hand = { HEAL }
    State.players.player2.hand = { EXP }
    State.players.player2.discard = { LEECH }
    activate("a")
end

---Red casts Healing Light on `a`; Blue is offered Expropriate and plays it banishing `fodder`.
local function red_heals_blue_expropriates(fodder)
    Phases._action_spell("player1", HEAL, nil)
    assert.are.equal("action_select_spell_target", ptype(), chat())
    State.resolve_decision({ target_id = "a" })
    local t, seat = ptype()
    assert.are.equal("swift_reaction", t, chat())
    assert.are.equal("player2", seat)
    State.resolve_decision({ card_name = EXP })
    assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
    State.resolve_decision({ card_name = fodder or LEECH })
end

-- =========================================================================
describe("S223 E0 -- the card", function()
    it("E0a. a supported unique swift of 5 in the spell_play window, one discard slot", function()
        local c = CARD_DB[EXP]
        assert.is_table(c)
        assert.are.equal("swift", c.card_type)
        assert.are.equal("unique", c.rank)
        assert.are.equal(5, c.echo_cost)
        local def = Spells.DEFINITIONS[EXP]
        assert.are.equal("swift", def.spell_type)
        assert.are.equal(5, def.echo_cost)
        assert.are.equal("spell_play", def.timing.window)
        assert.are.equal("card_name", def.target_slots[1].kind)
        assert.are.equal("discard", def.target_slots[1].source)
        assert.is_true(SpellsSwift.is_reaction_only(EXP))
        assert.is_table(CARD_SPAWN_DB[EXP])
    end)
end)

-- =========================================================================
describe("S223 E1 -- banish, cancel, replay", function()
    it("E1a. only cards of the played spell's rank are offered; the spell is cancelled; the replay is free", function()
        board()
        State.players.player2.discard = { LEECH, ATROCITY, COLLECTOR }
        Phases._action_spell("player1", HEAL, nil)
        State.resolve_decision({ target_id = "a" })
        assert.are.equal("swift_reaction", ptype(), chat())
        State.resolve_decision({ card_name = EXP })
        assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
        assert.are.same({ LEECH, COLLECTOR }, option_values(), "basic cards only (Healing Light is basic)")
        State.resolve_decision({ card_name = LEECH })
        -- the cancel
        assert.are.equal(4, State.units.a.health, "Healing Light did not resolve")
        assert.are.equal(8, State.players.player1.echo, "its caster's echo stays spent")
        assert.are.equal(5, State.players.player2.echo, "Expropriate paid")
        assert.are.equal(1, count(State.players.player2.banish, LEECH), "banished")
        assert.are.equal(0, count(State.players.player2.discard, LEECH))
        assert.are.equal(1, count(State.players.player2.discard, EXP))
        assert.is_truthy(chat():find("is cancelled", 1, true), chat())
        -- the offer
        local t, seat = ptype()
        assert.are.equal("ability_choice", t, chat())
        assert.are.equal("player2", seat)
        assert.are.equal(EXP, State.pending_decision.context.source)
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "the card is in its owner's pile")
        State.resolve_decision("replay")
        -- the replay: Blue's own target
        assert.are.equal("action_select_spell_target", ptype(), chat())
        assert.are.equal("player2", select(2, ptype()))
        State.resolve_decision({ target_id = "k" })
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.are.equal(9, State.units.k.health, "Blue's Knight recovers 5")
        assert.are.equal(4, State.units.a.health)
        assert.are.equal(5, State.players.player2.echo, "the replay costs no echo")
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "back in its owner's discard pile")
        assert.are.equal(0, count(State.players.player2.discard, HEAL))
        assert.are.equal(0, count(State.players.player2.hand, HEAL))
        assert.are.equal(0, count(State.players.player1.banish, HEAL), "never banished")
        local log = table.concat(GameLog.lines(), " | ")
        assert.is_truthy(log:find("banishes " .. LEECH, 1, true), log)
        assert.is_truthy(log:find("plays " .. HEAL, 1, true), log)
    end)

    it("E1b. no card of the rank in the discard pile: Expropriate is not offered", function()
        board()
        State.players.player2.discard = { ATROCITY }
        Phases._action_spell("player1", HEAL, nil)
        State.resolve_decision({ target_id = "a" })
        assert.are_not.equal("swift_reaction", ptype(), chat())
        assert.are.equal(9, State.units.a.health, "Healing Light resolves")
        assert.are.equal(1, count(State.players.player2.hand, EXP))
    end)

    it("E1c. declining the replay: the spell stays cancelled in its owner's discard pile", function()
        board()
        red_heals_blue_expropriates()
        assert.are.equal("ability_choice", ptype(), chat())
        State.resolve_decision("decline")
        assert.is_nil(State.pending_decision)
        assert.are.equal(4, State.units.a.health)
        assert.are.equal(4, State.units.k.health)
        assert.are.equal(1, count(State.players.player1.discard, HEAL))
        assert.is_truthy(chat():find("does not play " .. HEAL, 1, true), chat())
    end)

    it("E1d. the activation goes on after the replay: Red's unit still has its activation", function()
        board()
        red_heals_blue_expropriates()
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("a", State.current_activation and State.current_activation.unit_id)
        assert.is_falsy(State.current_activation._extra_channel_for, "the grant does not stay standing")
        assert.is_true(State.current_activation.channel_played == true, "Red's own channel counted")
    end)
end)

-- =========================================================================
describe("S223 E1r -- the resolver re-checks the pick", function()
    it("E1e. a card of another rank (or gone): nothing banished, no cancel mark, no step queued", function()
        State.players.player2.discard = { ATROCITY, LEECH }
        local ctx = { player_key = "player1", card_name = HEAL, card_type = "channel" }
        SpellsSwift._swift_resolvers.expropriate(Spells.DEFINITIONS[EXP], { ATROCITY }, "player2", ctx)
        assert.is_nil(ctx._expropriated, "an elite card for a basic spell")
        assert.are.equal(1, count(State.players.player2.discard, ATROCITY))
        assert.are.equal(0, #(Spells._after_cancel or {}))
        assert.is_truthy(chat():find("is not cancelled", 1, true), chat())
        -- control: the right rank
        SpellsSwift._swift_resolvers.expropriate(Spells.DEFINITIONS[EXP], { LEECH }, "player2", ctx)
        assert.are.same({ by = "player2" }, ctx._expropriated)
        assert.are.equal(1, #Spells._after_cancel)
    end)
end)

-- =========================================================================
describe("S223 E2 -- what can be replayed", function()
    it("E2a. a channel replay in the enemy's activation does not use the Expropriate seat's channel limit", function()
        board()
        red_heals_blue_expropriates()
        local act = State.current_activation
        assert.are.equal("player1", State.units[act.unit_id].owner, "Red's activation")
        assert.is_nil(Spells.cast_from_discard_refusal("player2", "player1", HEAL, JonruSpells.REPLAY_OPTS))
        assert.is_string(
            Spells.cast_from_discard_refusal("player2", "player1", HEAL, { free = true, extra_channel = true }),
            "without the extra-channel grant a channel is refused in the enemy's activation"
        )
        State.current_activation.channel_played = true
        assert.is_nil(
            Spells.cast_from_discard_refusal("player2", "player1", HEAL, JonruSpells.REPLAY_OPTS),
            "the limit is not read"
        )
    end)

    it("E2b. a unique spell: a unique card banished, the replay allowed (any rank)", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("k", "player2", { 3, 1, 3 }, KNIGHT)
        State.players.player1.hand = { LD }
        State.players.player2.hand = { EXP }
        State.players.player2.discard = { TRIUMPH, LEECH }
        activate("a")
        Phases._action_spell("player1", LD, nil)
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("action_select_spell_slot_number", ptype(), chat())
        State.resolve_decision({ card_name = 3 })
        assert.are.equal("swift_reaction", ptype(), chat())
        State.resolve_decision({ card_name = EXP })
        assert.are.same({ TRIUMPH }, option_values(), "unique only")
        State.resolve_decision({ card_name = TRIUMPH })
        assert.are.equal(1, count(State.players.player2.banish, TRIUMPH))
        assert.are.equal("ability_choice", ptype(), chat())
        assert.are.equal(1, count(State.players.player1.discard, LD))
        assert.are.equal(12, State.units.k.health, "cancelled")
        -- the replay, X chosen by Blue at no echo (Liastrum Decimation's free X range)
        State.resolve_decision("replay")
        assert.are.equal("action_select_spell_target", ptype(), chat())
        State.resolve_decision({ target_id = "a" })
        assert.are.equal("action_select_spell_slot_number", ptype(), chat())
        State.resolve_decision({ card_name = 2 })
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.are.equal(State.units.a.max_health - 2, State.units.a.health, "X = 2 to Red's Raider")
        assert.are.equal(5, State.players.player2.echo, "no echo for X")
        assert.are.equal(1, count(State.players.player1.discard, LD), "home, not banished (a unique replayed)")
    end)

    it("E2c. a reaction-only spell is cancelled but not replayed", function()
        -- Blue casts Healing Light in its own activation; Red answers with Neutralizing Ward; Blue expropriates the
        -- Ward.
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 4)
        card_unit("k", "player2", { 12, 1, 12 }, KNIGHT, 4)
        State.players.player2.hand = { HEAL, EXP }
        State.players.player1.hand = { NEUTRAL }
        State.players.player2.discard = { PLUNDER } -- elite, as the Ward
        activate("k")
        Phases._action_spell("player2", HEAL, nil)
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("swift_reaction", ptype(), chat())
        assert.are.equal("player1", select(2, ptype()))
        State.resolve_decision({ card_name = NEUTRAL })
        local t, seat = ptype()
        assert.are.equal("swift_reaction", t, chat())
        assert.are.equal("player2", seat)
        State.resolve_decision({ card_name = EXP })
        State.resolve_decision({ card_name = PLUNDER })
        assert.are.equal(1, count(State.players.player2.banish, PLUNDER))
        assert.are_not.equal("ability_choice", ptype(), "no replay offer for a reaction")
        assert.is_truthy(chat():find("cannot be played again", 1, true), chat())
        assert.are.equal(9, State.units.k.health, "the Ward was cancelled: Healing Light resolves")
        assert.are.equal(1, count(State.players.player1.discard, NEUTRAL))
    end)

    it("E2d. a free replay stays free under Disruptor (Spells.get_echo_cost's free cast)", function()
        board()
        red_heals_blue_expropriates()
        local act = State.current_activation
        act._free_next_spell = "player2"
        assert.are.equal(0, Spells.get_echo_cost("player2", HEAL))
        act._free_next_spell = nil
    end)

    it("E2e. Echoing on the banished card pays (Jonru's Collector banished from a pile: +2 to its owner)", function()
        board()
        State.players.player2.discard = { COLLECTOR }
        red_heals_blue_expropriates(COLLECTOR)
        assert.are.equal(1, count(State.players.player2.banish, COLLECTOR))
        assert.are.equal(7, State.players.player2.echo, "10 - 5 + 2 (Echoing)")
    end)
end)

-- =========================================================================
describe("S223 E3 -- the replay can be answered; the nested doors", function()
    it("E3a. the replay opens its own counter window: Red may cancel it", function()
        board()
        State.players.player1.hand = { HEAL, NEUTRAL }
        red_heals_blue_expropriates()
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        local t, seat = ptype()
        assert.are.equal("swift_reaction", t, chat())
        assert.are.equal("player1", seat)
        State.resolve_decision({ card_name = NEUTRAL })
        assert.are.equal(4, State.units.k.health, "the replay was cancelled")
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "home in its owner's pile")
        assert.are.equal(0, count(State.players.player2.discard, HEAL))
    end)

    it("E3b. a Spell Plunder cast is answered: the plundered card goes home first, then the replay", function()
        -- Red plunders Blue's Healing Light; Blue expropriates the nested cast and replays its own card.
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 4)
        card_unit("k", "player2", { 12, 1, 12 }, KNIGHT, 4)
        State.players.player1.hand = { PLUNDER }
        State.players.player2.hand = { EXP }
        State.players.player2.discard = { HEAL, LEECH }
        activate("a")
        Phases._action_spell("player1", PLUNDER, nil)
        assert.are.equal("action_select_spell_slot_card_name", ptype(), chat())
        State.resolve_decision({ card_name = HEAL })
        -- Plunder's own counter window first (Blue holds an elite? no: Expropriate needs an elite card)
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.are.equal("action_select_spell_target", ptype(), chat())
        State.resolve_decision({ target_id = "a" })
        assert.are.equal("swift_reaction", ptype(), chat())
        State.resolve_decision({ card_name = EXP })
        State.resolve_decision({ card_name = LEECH })
        assert.are.equal("ability_choice", ptype(), chat())
        assert.are.equal("player2", State.pending_decision.context.data.owner, "the card is Blue's own")
        assert.are.equal(1, count(State.players.player2.discard, HEAL), "home before the offer")
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.are.equal(9, State.units.k.health)
        assert.are.equal(4, State.units.a.health)
        assert.are.equal(1, count(State.players.player2.discard, HEAL))
        assert.are.equal(0, count(State.players.player1.discard, HEAL))
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
    end)

    it("E3d. a cast out of Blue's own pile (Reclaim Spell's door) is answered: Blue replays its own card", function()
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 4)
        card_unit("k", "player2", { 12, 1, 12 }, KNIGHT, 4)
        State.players.player2.hand = { EXP }
        State.players.player2.discard = { HEAL, LEECH }
        activate("a")
        local got = nil
        Spells.cast_from_discard(
            "player1",
            "player2",
            HEAL,
            { source = "Reclaim Spell", extra_channel = true },
            function(r)
                got = r
            end
        )
        assert.are.equal("action_select_spell_target", ptype(), chat())
        State.resolve_decision({ target_id = "a" })
        assert.are.equal("swift_reaction", ptype(), chat())
        State.resolve_decision({ card_name = EXP })
        State.resolve_decision({ card_name = LEECH })
        assert.are.equal("ability_choice", ptype(), chat())
        assert.are.equal("player2", State.pending_decision.context.data.owner)
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.are.equal(9, State.units.k.health, chat())
        assert.are.equal(4, State.units.a.health)
        assert.is_true(got and got.cancelled == true, "Reclaim Spell's cast reports the cancel")
        assert.are.equal(1, count(State.players.player2.discard, HEAL), "home in Blue's pile")
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
    end)

    it("E3c. the after-cancel step runs once and only for its cast", function()
        local ran = 0
        Spells.AFTER_CANCEL.s223_probe = function(_e, cont)
            ran = ran + 1
            cont()
        end
        Spells.queue_after_cancel({ kind = "s223_probe", caster = "player1", card = HEAL })
        local conts = 0
        Spells.run_after_cancel("player1", TWIN, "player1", function()
            conts = conts + 1
        end)
        assert.are.equal(0, ran, "another card")
        Spells.run_after_cancel("player1", HEAL, "player1", function()
            conts = conts + 1
        end)
        Spells.run_after_cancel("player1", HEAL, "player1", function()
            conts = conts + 1
        end)
        assert.are.equal(1, ran)
        assert.are.equal(3, conts)
        Spells.AFTER_CANCEL.s223_probe = nil
    end)
end)

-- =========================================================================
describe("S223 E4 -- save and reload", function()
    it(
        "E4a. a reload at the replay offer: the offer is abandoned with a notice, the card in its owner's pile",
        function()
            local store, n = {}, 0
            _G.JSON = _G.JSON or {}
            local real_enc, real_dec = _G.JSON.encode, _G.JSON.decode
            local function deep(v)
                if type(v) ~= "table" then
                    return v
                end
                local o = {}
                for k, x in pairs(v) do
                    o[k] = deep(x)
                end
                return o
            end
            _G.JSON.encode = function(t)
                n = n + 1
                store["k" .. n] = deep(t)
                return "k" .. n
            end
            _G.JSON.decode = function(s)
                return deep(store[s])
            end
            board()
            red_heals_blue_expropriates()
            assert.are.equal("ability_choice", ptype(), chat())
            local saved = onSave()
            Flow._record = nil
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            State.init()
            said = {}
            onLoad(saved)
            _G.JSON.encode, _G.JSON.decode = real_enc, real_dec
            assert.are.equal(1, count(State.players.player1.discard, HEAL), "in its owner's pile")
            assert.are.equal(0, count(State.players.player2.hand, HEAL))
            assert.are.equal(1, count(State.players.player2.banish, LEECH))
            assert.is_truthy(chat():find("Expropriate offer was abandoned", 1, true), chat())
        end
    )

    it("E4c. a reload at the replay's own counter window (paid): the card goes home, never banished", function()
        local store, n = {}, 0
        _G.JSON = _G.JSON or {}
        local real_enc, real_dec = _G.JSON.encode, _G.JSON.decode
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local o = {}
            for k, x in pairs(v) do
                o[k] = deep(x)
            end
            return o
        end
        _G.JSON.encode = function(t)
            n = n + 1
            store["k" .. n] = deep(t)
            return "k" .. n
        end
        _G.JSON.decode = function(x)
            return deep(store[x])
        end
        board()
        State.players.player1.hand = { HEAL, NEUTRAL }
        red_heals_blue_expropriates()
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("swift_reaction", ptype(), chat())
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        _G.JSON.encode, _G.JSON.decode = real_enc, real_dec
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "home in its owner's pile")
        assert.are.equal(0, count(State.players.player2.discard, HEAL))
        assert.are.equal(0, count(State.players.player1.banish, HEAL))
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
    end)

    it("E4b. a reload inside the replay (its target prompt): the card goes home, never banished", function()
        local store, n = {}, 0
        _G.JSON = _G.JSON or {}
        local real_enc, real_dec = _G.JSON.encode, _G.JSON.decode
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local o = {}
            for k, x in pairs(v) do
                o[k] = deep(x)
            end
            return o
        end
        _G.JSON.encode = function(t)
            n = n + 1
            store["k" .. n] = deep(t)
            return "k" .. n
        end
        _G.JSON.decode = function(s)
            return deep(store[s])
        end
        board()
        red_heals_blue_expropriates()
        State.resolve_decision("replay")
        assert.are.equal("action_select_spell_target", ptype(), chat())
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        onLoad(saved)
        _G.JSON.encode, _G.JSON.decode = real_enc, real_dec
        assert.are.equal(1, count(State.players.player1.discard, HEAL), "home in its owner's pile")
        assert.are.equal(0, count(State.players.player2.hand, HEAL))
        assert.are.equal(0, count(State.players.player1.banish, HEAL))
        assert.are.equal(0, count(State.players.player2.banish, HEAL))
    end)
end)

-- =========================================================================
describe("S223 E5 -- the bot", function()
    local CRACKLE = "Crackling Trap" -- channel, elite, 4

    local function seat(pk, level)
        State.bot_players = { [pk] = true }
        State.set_bot_driving(true)
        Bot.set_level(pk, level)
    end

    it("E5a. the fodder: a card with Echoing first, then the cheapest, of the spell's rank only", function()
        State.players.player2.discard = { LEECH, COLLECTOR, ATROCITY, PLUNDER }
        assert.are.equal(COLLECTOR, Bot.expropriate_fodder("player2", HEAL), "Echoing pays 2 back")
        assert.are.equal(PLUNDER, Bot.expropriate_fodder("player2", CRACKLE), "elite: the 3 before the 6")
        assert.is_nil(Bot.expropriate_fodder("player2", LD), "no unique card")
    end)

    ---Red casts Crackling Trap (elite, 4) at Blue's Knight; Blue (a bot at `level`) holds Expropriate and an elite
    ---Spell Plunder and Preserved Atrocity in its discard pile. Blue answers through its own policy (the silent
    ---reaction chooser, then Bot.decision_answers for its prompts).
    local function trap_vs_bot(level)
        card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 4)
        card_unit("k", "player2", { 3, 1, 3 }, KNIGHT, 4)
        State.players.player1.hand = { CRACKLE }
        State.players.player2.hand = { EXP }
        State.players.player2.discard = { ATROCITY, PLUNDER }
        State.players.player2.echo = 15
        activate("a")
        seat("player2", level)
        Bot._running = true
        local real_husks = PackSpellsA.active_husks
        local real_range = PackSpellsA.ct_in_range
        local real_victims = PackSpellsA.ct_victims
        PackSpellsA.active_husks = function()
            return { "h1" }
        end
        PackSpellsA.ct_in_range = function(uid)
            return uid == "k"
        end
        PackSpellsA.ct_victims = function()
            return { "k" }
        end
        State._decision_auto_resolver = function(dd)
            if dd.player_key ~= "player2" then
                -- Red's own walk, scripted: the husk, then Blue's Knight
                if dd.type == "action_select_spell_slot_mode" then
                    return { card_name = "h1" }
                elseif dd.type == "action_select_spell_target" then
                    return { targets = { "k" } }
                end
                return "decline"
            end
            local a = Bot.decision_answers(dd)[1]
            if not a then
                return nil
            end
            if a.before then
                a.before()
            end
            return a.value
        end
        local ok, err = pcall(function()
            Phases._action_spell("player1", CRACKLE, nil)
        end)
        PackSpellsA.active_husks, PackSpellsA.ct_in_range, PackSpellsA.ct_victims = real_husks, real_range, real_victims
        Bot._running = false
        assert(ok, err)
    end

    for _, level in ipairs({ "normal", "hard" }) do
        it("E5b. " .. level .. ": a costly enemy spell is expropriated, banishing the planned card", function()
            trap_vs_bot(level)
            assert.are.equal(1, count(State.players.player2.banish, PLUNDER), chat())
            assert.are.equal(0, count(State.players.player2.banish, ATROCITY))
            assert.are.equal(4, State.units.k.health, "Crackling Trap cancelled: no damage to Blue's Knight")
            assert.are.equal(1, count(State.players.player1.discard, CRACKLE), chat())
            assert.are.equal(10, State.players.player2.echo, "5 paid; the replay (a trap at Red) is free")
        end)
    end

    it("E5c. easy: never answers a spell (unchanged)", function()
        trap_vs_bot("easy")
        assert.are.equal(0, count(State.players.player2.banish, PLUNDER))
        assert.are.equal(1, count(State.players.player2.hand, EXP))
    end)

    it("E5d. the replay offer: replay when the bot would cast the spell, else decline", function()
        board()
        red_heals_blue_expropriates()
        seat("player2", "normal")
        local d = State.pending_decision
        assert.are.equal("ability_choice", d.type)
        local ans = Bot.decision_answers(d)
        assert.are.equal("replay", ans[1].value, "Blue's Knight is damaged: a heal is worth casting")
        State.units.k.health = State.units.k.max_health
        ans = Bot.decision_answers(d)
        assert.are.equal("decline", ans[1].value, "no ally to heal: decline")
    end)
end)

-- =========================================================================
describe("S223 E6 -- the agent view", function()
    it("E6a. the hand note names the ranks the discard pile answers; the offer has its text; public slot", function()
        dofile("lua/agent_view.lua")
        local AB = AgentView
        State.players.player2.hand = { EXP }
        State.players.player2.discard = { LEECH, ATROCITY }
        local n = AB.jonru_notes("player2")[EXP]
        assert.is_truthy(n:find("now: basic, elite", 1, true), n)
        assert.is_truthy(n:find("reaction only", 1, true), n)
        assert.is_nil((AB.jonru_notes("player1") or {})[EXP], "only the holder's own hand")
        local ctx = { source = EXP, data = { spell = HEAL, owner = "player1" }, options = { { key = "replay" } } }
        assert.is_truthy(AB.CHOICE_INFO.ability_choice(nil, nil, ctx):find("EXPROPRIATE: " .. HEAL, 1, true))
        assert.are.equal("public", AB.choice_class("action_select_spell_slot_card_name", { card_name = EXP }))
    end)
end)

-- =========================================================================
-- S223 fix round (independent review of stages 11-12): Warding Insight (F1), the agent seat's rows (F2), the reload
-- between the cancel and the offer (F4), the wording (F5) and the review's test gaps (m01-m03, m05, m10, m11, m14, m22,
-- m24, m28).
describe("S223 FX -- the fix round", function()
    local function seat(pk, level)
        State.bot_players = { [pk] = true }
        State.set_bot_driving(true)
        Bot.set_level(pk, level)
    end

    local function json_store()
        local store, n = {}, 0
        _G.JSON = _G.JSON or {}
        local real_enc, real_dec = _G.JSON.encode, _G.JSON.decode
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local o = {}
            for k, x in pairs(v) do
                o[k] = deep(x)
            end
            return o
        end
        _G.JSON.encode = function(t)
            n = n + 1
            store["k" .. n] = deep(t)
            return "k" .. n
        end
        _G.JSON.decode = function(x)
            return deep(store[x])
        end
        return function()
            _G.JSON.encode, _G.JSON.decode = real_enc, real_dec
        end
    end

    local function reload()
        local saved = onSave()
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.init()
        said = {}
        onLoad(saved)
    end

    ---Blue holds Warding Insight (Ark of Lamentation's legacy) and a deck; counts its prompts.
    local function warding(prompts)
        State.players.player2.deck = { LEECH, HEAL }
        Legacies.register("player2", "Warding Insight")
        State._on_pending_decision = function(d)
            if d and d.type == "warding_insight" then
                prompts[#prompts + 1] = d.player_key
            end
        end
    end

    it("FX1. F1: Warding Insight triggers once on an Expropriate cancel (declined replay)", function()
        board()
        local prompts = {}
        warding(prompts)
        red_heals_blue_expropriates()
        assert.are.equal("warding_insight", ptype(), chat())
        State.resolve_decision({ place = "top" })
        assert.are.equal("ability_choice", ptype(), "then the replay offer: " .. chat())
        State.resolve_decision("decline")
        assert.is_nil(State.pending_decision, chat())
        assert.are.same({ "player2" }, prompts, "exactly once")
        assert.are.equal(4, State.units.a.health, "Healing Light stays cancelled")
    end)

    it("FX2. F1: with the replay too, exactly once (the replayed Healing Light prevents nothing)", function()
        board()
        local prompts = {}
        warding(prompts)
        red_heals_blue_expropriates()
        State.resolve_decision({ place = "bottom" })
        assert.are.equal("ability_choice", ptype(), chat())
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.is_nil(State.pending_decision, chat())
        assert.are.equal(9, State.units.k.health)
        assert.are.same({ "player2" }, prompts, "exactly once")
    end)

    it("FX3. F1 / m14: an Expropriate that banishes nothing cancels nothing and triggers no Warding Insight", function()
        board()
        local prompts = {}
        warding(prompts)
        local real_can = State.can_banish_to
        State.can_banish_to = function()
            return false
        end
        local ok, err = pcall(red_heals_blue_expropriates)
        State.can_banish_to = real_can
        assert(ok, err)
        assert.are.equal(1, count(State.players.player2.discard, LEECH), "the card stays in the discard pile")
        assert.are.equal(0, count(State.players.player2.banish, LEECH))
        assert.are.equal(9, State.units.a.health, "Healing Light resolves")
        assert.are.same({}, prompts)
        assert.is_truthy(chat():find("Healing Light is not cancelled", 1, true), chat())
    end)

    it(
        "FX4. F4: a reload between the cancel and the offer (Warding Insight's prompt) says the offer is lost",
        function()
            local restore = json_store()
            board()
            State.players.player2.color = "Blue"
            local prompts = {}
            warding(prompts)
            red_heals_blue_expropriates()
            assert.are.equal("warding_insight", ptype(), chat())
            State._on_pending_decision = nil
            reload()
            restore()
            local want = "Reloaded: Blue's Expropriate replay of " .. HEAL .. " was lost"
            assert.is_truthy(chat():find(want, 1, true), chat())
            assert.are.equal(1, count(State.players.player1.discard, HEAL), "in its owner's pile")
            assert.are.equal(1, count(State.players.player2.banish, LEECH))
        end
    )

    it("FX5. m03: the reload notice at the offer names the Expropriate seat and the spell", function()
        local restore = json_store()
        board()
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        red_heals_blue_expropriates()
        assert.are.equal("ability_choice", ptype(), chat())
        reload()
        restore()
        local want = "Reloaded: Blue's Expropriate offer was abandoned: " .. HEAL .. " stays cancelled"
        assert.is_truthy(chat():find(want, 1, true), chat())
    end)

    it("FX6. m01 / m02: the banished card moves physically from the Expropriate seat's own pile", function()
        board()
        local moves = {}
        local real_mv = Bridge.move_card_from_discard_to_banish
        Bridge.move_card_from_discard_to_banish = function(pk, name)
            moves[#moves + 1] = { pk, name }
        end
        local ok, err = pcall(red_heals_blue_expropriates)
        Bridge.move_card_from_discard_to_banish = real_mv
        assert(ok, err)
        assert.are.same({ { "player2", LEECH } }, moves)
    end)

    it("FX7. m10 / m24 / m28: the offer's default, the chat's seat, the game log's source", function()
        board()
        red_heals_blue_expropriates()
        assert.are.equal("decline", State.pending_decision.context.default)
        local log = table.concat(GameLog.lines(), " | ")
        assert.is_truthy(log:find(EXP .. ": " .. GameLog.seat("player2") .. " banishes " .. LEECH, 1, true), log)
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        local want = "[Expropriate] " .. GameLog.seat("player2") .. " plays " .. HEAL .. " without spending echo."
        assert.is_truthy(chat():find(want, 1, true), chat())
    end)

    it("FX8. m11: an undriven bot seat is not offered the replay (it declines silently)", function()
        board()
        State.players.player1.discard = { HEAL }
        State.bot_players = { player2 = true }
        State.set_bot_driving(false)
        local conts = 0
        JonruSpells.expropriate_replay(
            { caster = "player1", card = HEAL, by = "player2", owner = "player1" },
            function()
                conts = conts + 1
            end
        )
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, conts)
        -- control: a driven seat is offered
        State.set_bot_driving(true)
        JonruSpells.expropriate_replay(
            { caster = "player1", card = HEAL, by = "player2", owner = "player1" },
            function()
                conts = conts + 1
            end
        )
        assert.are.equal("ability_choice", ptype())
    end)

    it("FX9. m05: holding a plain counter too, the bot counters first and keeps Expropriate", function()
        local CRACKLE = "Crackling Trap"
        for _, both in ipairs({ true, false }) do
            reset_all()
            said = {}
            card_unit("a", "player1", { 0, 1, 0 }, RAIDER, 4)
            card_unit("k", "player2", { 3, 1, 3 }, KNIGHT, 4)
            State.players.player1.hand = { CRACKLE }
            State.players.player2.hand = both and { EXP, NEUTRAL } or { EXP }
            State.players.player2.discard = { ATROCITY, PLUNDER }
            State.players.player2.echo = 15
            activate("a")
            seat("player2", "normal")
            Bot._running = true
            local real = { PackSpellsA.active_husks, PackSpellsA.ct_in_range, PackSpellsA.ct_victims }
            PackSpellsA.active_husks = function()
                return { "h1" }
            end
            PackSpellsA.ct_in_range = function(uid)
                return uid == "k"
            end
            PackSpellsA.ct_victims = function()
                return { "k" }
            end
            State._decision_auto_resolver = function(dd)
                if dd.player_key ~= "player2" then
                    if dd.type == "action_select_spell_slot_mode" then
                        return { card_name = "h1" }
                    elseif dd.type == "action_select_spell_target" then
                        return { targets = { "k" } }
                    end
                    return "decline"
                end
                local a = Bot.decision_answers(dd)[1]
                if not a then
                    return nil
                end
                if a.before then
                    a.before()
                end
                return a.value
            end
            local ok, err = pcall(Phases._action_spell, "player1", CRACKLE, nil)
            PackSpellsA.active_husks, PackSpellsA.ct_in_range, PackSpellsA.ct_victims = real[1], real[2], real[3]
            Bot._running = false
            State._decision_auto_resolver = nil
            assert(ok, err)
            if both then
                assert.are.equal(
                    1,
                    count(State.players.player2.discard, NEUTRAL),
                    "the plain counter first: " .. chat()
                )
                assert.are.equal(1, count(State.players.player2.hand, EXP), "Expropriate kept")
                assert.are.equal(0, count(State.players.player2.banish, PLUNDER))
            else
                assert.are.equal(1, count(State.players.player2.banish, PLUNDER), "control: Expropriate alone")
            end
        end
    end)

    it("FX10. F5: a cancelled FREE replay does not say its echo was spent", function()
        board()
        State.players.player1.hand = { HEAL, NEUTRAL }
        red_heals_blue_expropriates()
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("swift_reaction", ptype(), chat())
        said = {}
        State.resolve_decision({ card_name = NEUTRAL })
        assert.is_truthy(chat():find(HEAL .. " is cancelled -- it does not resolve", 1, true), chat())
        assert.is_nil(chat():find("its echo are spent", 1, true), chat())
        assert.is_truthy(chat():find("played without spending echo", 1, true), chat())
    end)

    it("FX11. F5: a ping-pong says '... goes back to its owner's discard pile' once", function()
        board()
        State.players.player1.hand = { HEAL, EXP }
        State.players.player1.discard = { LEECH }
        State.players.player1.echo = 15
        red_heals_blue_expropriates()
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("swift_reaction", ptype(), chat())
        assert.are.equal("player1", select(2, ptype()))
        State.resolve_decision({ card_name = EXP })
        State.resolve_decision({ card_name = LEECH })
        assert.are.equal("ability_choice", ptype(), chat())
        State.resolve_decision("replay")
        State.resolve_decision({ target_id = "a" })
        if ptype() == "swift_reaction" then
            State.resolve_decision("decline")
        end
        assert.are.equal(9, State.units.a.health, chat())
        local n = 0
        for _ in chat():gmatch("goes back to its owner's discard pile") do
            n = n + 1
        end
        assert.are.equal(1, n, chat())
        assert.are.equal(1, count(State.players.player1.discard, HEAL))
    end)

    it(
        "FX12. F2: the bot's own replay row (arm_plan at the offer, in Red's activation) is valid for the agent",
        function()
            dofile("lua/agent_view.lua")
            dofile("lua/agent_snapshot.lua")
            board()
            red_heals_blue_expropriates()
            seat("player2", "normal")
            local d = State.pending_decision
            local ans = Bot.decision_answers(d)[1]
            assert.are.equal("replay", ans.value)
            local r = Bot.recipe_of(ans.before)
            assert.are.equal("arm_plan", r.name)
            local function row(args)
                local tag = setmetatable({ name = "arm_plan", args = args }, AgentSnapshot.RECIPE_MT)
                return pcall(AgentView.row_from_data, { pk = "player2", decision = d }, {
                    o = { label = ans.label, i = 1 },
                    a = { label = ans.label, value = ans.value, before = tag },
                }, "player2")
            end
            local ok, err = row(r.args)
            assert.is_true(ok, tostring(err))
            -- refused: a plan for another card than the offered one
            assert.is_false((row({ n = 2, "player2", TWIN })))
            -- Reclaim Spell's offer (raised in the seat's own activation: here none): one of the cards it offers
            -- (control: one it does not)
            State.current_activation = nil
            State.pending_decision = {
                type = "ability_choice",
                player_key = "player2",
                context = { source = "Reclaim Spell", options = { { key = HEAL }, { key = "decline" } } },
            }
            d = State.pending_decision
            assert.is_true((row({ n = 2, "player2", HEAL })))
            assert.is_false((row({ n = 2, "player2", TWIN })))
            -- any other ability_choice: never
            d.context.source = "Stance"
            assert.is_false((row({ n = 2, "player2", HEAL })))
            State.pending_decision = nil
        end
    )

    it("FX14. F5: the view marks the real replay offer for core.py (expropriate)", function()
        board()
        red_heals_blue_expropriates()
        assert.are.equal("ability_choice", ptype(), chat())
        dofile("lua/agent_view.lua")
        AgentView.C.me = "player2"
        local item = { pk = "player2", kind = "decision", decision = State.pending_decision }
        AgentView.options(item)
        assert.is_true(AgentView._l.describe(item).expropriate)
        assert.is_nil(AgentView._l.describe(item).spellbreaker)
    end)

    it("FX13. m22: the offer's text says the replay is free", function()
        dofile("lua/agent_view.lua")
        local ctx = { source = EXP, data = { spell = HEAL, owner = "player1" }, options = { { key = "replay" } } }
        local t = AgentView.CHOICE_INFO.ability_choice(nil, nil, ctx)
        assert.is_truthy(t:find("is cancelled. You may play it now without spending echo", 1, true), t)
    end)
end)

-- =========================================================================
-- S224 second fix pass (F-A): the reactive swift door -- the nested counters' window of a reply carries no card name.
describe("S223 FA -- the reply's own counters' window", function()
    it(
        "Expropriate's banished card reads as hidden in the nested spell_play context; the banish still lands",
        function()
            board()
            local seen = {}
            local real = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(w, ctx, ...)
                if w == "spell_play" then
                    seen[#seen + 1] = ctx
                end
                return real(w, ctx, ...)
            end
            local ok, err = pcall(red_heals_blue_expropriates)
            SpellsSwift.check_timing_window = real
            assert(ok, err)
            local nested = nil
            for _, c in ipairs(seen) do
                if c.card_name == EXP then
                    nested = c
                end
            end
            assert.is_table(nested, chat())
            assert.is_nil(nested.targets, "S289 (December 2026 FAQ pp27-29): no targets in the counter window")
            assert.are.equal(1, count(State.players.player2.banish, LEECH), "the resolver still had its pick")
        end
    )
end)

-- =========================================================================
-- S224 second fix pass: cover gap M18 -- the "another seat's offer" guard of RECIPE_CHECK.arm_plan.
describe("S223 CG -- arm_plan at the other seat's Expropriate offer", function()
    it("M18. Red (the activation's owner) cannot arm a plan at Blue's offer; Blue can", function()
        board()
        red_heals_blue_expropriates()
        assert.are.equal("ability_choice", ptype(), chat())
        assert.are.equal("player2", select(2, ptype()))
        local fit, why = Bot.RECIPE_CHECK.arm_plan({ n = 2, "player1", HEAL }, "player1")
        assert.is_false(fit)
        assert.are.equal("another seat's offer", why)
        assert.is_true((Bot.RECIPE_CHECK.arm_plan({ n = 2, "player2", HEAL }, "player2")), "control: the offer's seat")
    end)
end)
