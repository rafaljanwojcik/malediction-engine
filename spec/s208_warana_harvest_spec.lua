-- S208 (Nar'Tak stage 11): Warana's Harvest 2 on the real card.
--
--   Warana: "... Harvest 2: Whenever you play a spell, you may discard this card. If you do, reduce the cost of that
--   spell by 2."
--
-- Stage 7 built Harvest against a fixture (spec/s204_syphon_spec.lua: Drown in Oblivion given `harvest = 2` for one
-- example). This spec runs the same rule on Warana's own definition (`Spells.DEFINITIONS.Warana.harvest = 2`): the
-- offer at the cast-cost seam (Spells.offer_cost_reducers), one offer per OTHER copy in hand, the card being played
-- never its own discard (owner ruling 2026-11-16), Syphon first then Harvest, and the affordability readers.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local WARANA = "Warana"
local KARAA = "Ka'Raa, Eyes of Avakra"
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light" -- channel 2
local UNMAKE = "Unmake" -- channel 5
local DROWN = "Drown in Oblivion" -- swift 2
local FILLER = "Tarok Beast"

local said, saved_print

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Spells.reset()
    SpellsSwift.reset()
    ResolutionStack.reset()
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = saved_print
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name, health)
    card_name = card_name or RAIDER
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

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function cast(pk, name, targets)
    local got = {}
    Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got
end

local function recorder()
    local seen = {}
    State._on_pending_decision = function(d)
        table.insert(seen, d)
    end
    return seen
end

local function count_type(seen, src)
    local n = 0
    for _, d in ipairs(seen) do
        if d.type == "optional_discard" and (src == nil or (d.context and d.context.source == src)) then
            n = n + 1
        end
    end
    return n
end

---A Red Raider `act` active (no Syphon), a damaged Red ally `ally`, a Blue target `tgt`. Red has `echo`.
local function board(echo, opts)
    opts = opts or {}
    card_unit("act", "player1", { 0, 1, -4 }, opts.karaa and KARAA or RAIDER)
    card_unit("ally", "player1", { 0, 1, 3 }, RAIDER, 4)
    card_unit("tgt", "player2", { -3, 1, 0 })
    State.players.player1.echo = echo or 10
    State.players.player2.echo = 10
    activate("act")
end

describe("S208 Warana's Harvest 2 (the real card)", function()
    it("H1. the definition carries the keyword: Spells.harvest_level reads 2; a card without it reads 0", function()
        assert.are.equal(2, Spells.harvest_level(WARANA))
        assert.are.equal(0, Spells.harvest_level(HEAL), "control")
        assert.are.equal(0, Spells.harvest_level("Break the Striga"), "control: Striga prints no Harvest")
    end)

    it("H2. one copy in hand: a Yes discards it and the spell costs 2 less (Healing Light 2 -> 0)", function()
        board(10)
        hand("player1", HEAL, WARANA)
        local got = cast("player1", HEAL, { "ally" })
        local d = State.pending_decision
        assert.are.equal("optional_discard", d and d.type)
        assert.are.equal("Harvest", d.context.source)
        assert.are.same({ WARANA }, d.context.candidates)
        assert.are.equal(2, d.context.cost)
        assert.are.equal(0, d.context.reduced_cost)
        State.resolve_decision({ card_name = WARANA })
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.discard, WARANA))
        assert.are.equal(0, count(State.players.player1.hand, WARANA))
    end)

    it("H2b. decline: full price, Warana stays in hand", function()
        board(10)
        hand("player1", HEAL, WARANA)
        local got = cast("player1", HEAL, { "ally" })
        State.resolve_decision("decline")
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(8, State.players.player1.echo)
        assert.are.equal(1, count(State.players.player1.hand, WARANA))
    end)

    it("H3. two copies: one offer each (Unmake 5 -> 3 -> 1)", function()
        board(10)
        hand("player1", UNMAKE, WARANA, WARANA)
        local seen = recorder()
        local got = cast("player1", UNMAKE, { "tgt" })
        State.resolve_decision({ card_name = WARANA })
        assert.are.equal("optional_discard", State.pending_decision and State.pending_decision.type)
        assert.are.equal(3, State.pending_decision.context.cost)
        State.resolve_decision({ card_name = WARANA })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(2, count_type(seen, "Harvest"))
        assert.are.equal(9, State.players.player1.echo)
        assert.are.equal(2, count(State.players.player1.discard, WARANA))
    end)

    it("H4. Warana is never discarded for itself: one copy, no offer; two copies, the OTHER copy", function()
        board(10)
        hand("player1", WARANA)
        local seen = recorder()
        local got = cast("player1", WARANA, { "act" })
        assert.are.equal(0, count_type(seen, "Harvest"))
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(8, State.players.player1.echo)

        reset_all()
        board(10)
        hand("player1", WARANA, WARANA)
        local seen2 = recorder()
        local got2 = cast("player1", WARANA, { "act" })
        assert.are.equal("Harvest", State.pending_decision and State.pending_decision.context.source)
        assert.are.same({ WARANA }, State.pending_decision.context.candidates)
        State.resolve_decision({ card_name = WARANA })
        assert.is_true(got2[1] and got2[1].valid)
        assert.are.equal(1, count_type(seen2, "Harvest"))
        assert.are.equal(10, State.players.player1.echo, "Warana 2 - 2")
        assert.are.equal(2, count(State.players.player1.discard, WARANA), "the cast copy and the Harvest copy")
    end)

    it("H5. a swift too (Drown in Oblivion), on either player's activation", function()
        board(10)
        hand("player2", DROWN, WARANA)
        local got = cast("player2", DROWN, {})
        local d = State.pending_decision
        assert.are.equal("Harvest", d and d.context.source)
        assert.are.equal("player2", d.player_key)
        State.resolve_decision({ card_name = WARANA })
        assert.is_true(got[1] and got[1].valid, tostring(got[1] and got[1].reason))
        assert.are.equal(10, State.players.player2.echo)
    end)

    it("H6. Syphon and Harvest: Syphon asked first, then Warana (Unmake 5 -> 3 -> 1)", function()
        board(10, { karaa = true })
        hand("player1", UNMAKE, FILLER, WARANA)
        local got = cast("player1", UNMAKE, { "tgt" })
        assert.are.equal("Syphon", State.pending_decision.context.source)
        assert.are.same({ FILLER, WARANA }, State.pending_decision.context.candidates)
        State.resolve_decision({ card_name = FILLER })
        assert.are.equal("Harvest", State.pending_decision.context.source)
        State.resolve_decision({ card_name = WARANA })
        assert.is_true(got[1] and got[1].valid)
        assert.are.equal(9, State.players.player1.echo)
    end)

    it("H7. affordability counts every Warana: Unmake 5 at 1 echo with two copies; not with one", function()
        board(1)
        hand("player1", UNMAKE, WARANA, WARANA)
        assert.are.equal(1, Spells.catalyst_min_cost("player1", 5, UNMAKE))
        assert.is_true(Spells.can_play_spell("player1", UNMAKE).valid)
        State.players.player1.hand = { UNMAKE, WARANA }
        assert.are.equal(3, Spells.catalyst_min_cost("player1", 5, UNMAKE))
        assert.is_false(Spells.can_play_spell("player1", UNMAKE).valid)
    end)
end)
