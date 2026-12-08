-- S207 (Nar'Tak stage 10): the bot, the agent view and the HUD's words for Guise of the Videre.
--
-- Bot (plan ruling 12): Bloodboil discards the least valuable card when the attack is worth it (a likely kill, a
-- dead or unaffordable card for any damage, or expected damage of at least Bot.BLOODBOIL_DAMAGE and the card's cost)
-- and picks the ally with the best attack; Stone's Dominance's free draw is always taken.
-- Agent: the offer's info (CHOICE_INFO), the `bloodboil` mark, and the opponent's cast-row warning.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local GUISE = "Guise of the Videre"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12
local NARTAK = "Nar'Tak Bluebane" -- ACC 4, POW 6/2
local HEAL = "Healing Light"
local FILLER = "Valorous Command" -- channel, 2 echo

local said
local real_print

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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player2"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.deck = { FILLER, FILLER, FILLER }
    State.players.player2.deck = { FILLER, FILLER, FILLER }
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
end)

after_each(function()
    _G.printToAll = real_print
    State.set_bot_driving(false)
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function pending()
    return State.pending_decision
end

local function is_offer(d)
    return d ~= nil and d.type == "optional_discard" and d.context and d.context.source == "Bloodboil"
end

---Red (the bot seat when asked) holds Guise and FILLER; its Raider `x` is engaged with Blue's active Raider `a`.
local function board(opts)
    opts = opts or {}
    card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("a", "player2", { 1.6, 1, 0 }, RAIDER, opts.a_health)
    card_unit("b", "player2", { 10, 1, 25 }, RAIDER, 4)
    State.players.player1.legacy_card = GUISE
    EffectRegistry.register_legacy("player1", GUISE)
    State.players.player1.hand = { FILLER }
    State.players.player1.echo = opts.echo or 10
    State.players.player2.echo = 10
    State.players.player2.hand = { HEAL }
    activate("a")
end

local function cast()
    local got = {}
    Spells.play_spell("player2", HEAL, { "b" }, function(r)
        got[#got + 1] = r
    end)
    return got
end

local function answers(d)
    local f = Bot.SPECIFIC[d.type] or Bot._M5[d.type]
    return f(d)
end

-- =========================================================================
describe("S207 GB1 -- the bot's Bloodboil discard", function()
    it("GB1a. a likely kill (the active enemy at 3): discard the card", function()
        board({ a_health = 3 })
        cast()
        local d = pending()
        assert.is_true(is_offer(d), chat())
        local a = Bot._M5.optional_discard(d)
        assert.are.equal(1, #a)
        assert.are.same({ card_name = FILLER }, a[1].value)
    end)

    it("GB1b. control: no kill, an affordable card, little damage expected: decline", function()
        board({ echo = 10 })
        cast()
        local d = pending()
        assert.is_true(Bot._M5.expected_damage("x", "a", "melee") < Bot.BLOODBOIL_DAMAGE, "fixture: weak attack")
        assert.are.same({}, Bot._M5.optional_discard(d))
    end)

    it("GB1c. an unaffordable card goes for any damage", function()
        board({ echo = 0 })
        cast()
        local a = Bot._M5.optional_discard(pending())
        assert.are.equal(1, #a)
    end)

    it("GB1d. a strong attack (expected 4+) is worth an affordable card", function()
        board({ echo = 10 })
        State.units.x = nil
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        Engagement.update()
        State.players.player1.hand = { FILLER }
        assert.is_true(Bot._M5.expected_damage("x", "a", "melee") >= Bot.BLOODBOIL_DAMAGE, "fixture: strong attack")
        cast()
        local d = pending()
        assert.is_true(is_offer(d), chat())
        assert.are.equal(1, #Bot._M5.optional_discard(d))
    end)

    it("GB1e. a driven bot seat answers through Bot.tick: discards and attacks; the cast completes once", function()
        board({ a_health = 3 })
        State.bot_players = { player1 = true }
        State.set_bot_driving(true)
        local got = cast()
        assert.is_true(is_offer(pending()), chat())
        assert.is_true(Bot.owns(pending()))
        die(19)
        for _ = 1, 10 do
            if not (pending() and Bot.owns(pending())) then
                break
            end
            Bot.tick()
        end
        assert.are.equal(0, #State.players.player1.hand, chat())
        assert.is_nil(State.units.a, "the Raider's hit kills: " .. chat())
        assert.are.equal(1, #got)
    end)
end)

-- =========================================================================
describe("S207 GB2 -- the bot's other answers", function()
    -- Review fix F6b: the best ally placed LAST ("y") and FIRST ("w") by id, so
    -- neither "pick the first option" nor "pick the last option" passes.
    for _, best in ipairs({ "y", "w" }) do
        it("GB2a. the ally pick: the ally with the best attack on the active enemy (best id " .. best .. ")", function()
            board({ a_health = 6 })
            card_unit(best, "player1", { 1.6, 1, 1.6 }, NARTAK)
            cast()
            die(19)
            State.resolve_decision({ card_name = FILLER })
            local d = pending()
            assert.are.equal("Bloodboil", d and d.context.source, chat())
            local keys = {}
            for _, o in ipairs(d.context.options) do
                keys[#keys + 1] = o.key
            end
            assert.are.equal(2, #keys, "fixture: two allies offered")
            local a = Bot._M5.ability_choice(d)
            assert.are.equal(best, a[1].value)
        end)
    end

    it("GB2b. Stone's Dominance: the draw is taken", function()
        card_unit("x", "player1", { 0, 1, 0 }, NARTAK)
        card_unit("t", "player2", { 1.6, 1, 0 }, "Siro, Hand of Law")
        State.players.player1.legacy_card = GUISE
        EffectRegistry.register_legacy("player1", GUISE)
        activate("x")
        die(20)
        Actions.perform_attack("x", "t", "melee", function() end)
        local d = pending()
        assert.are.equal("Stone's Dominance", d and d.context.source, chat())
        local a = Bot._M5.ability_choice(d)
        assert.are.equal("draw", a[1].value)
    end)

    it("GB2c. the dispatcher reaches the Bloodboil branch", function()
        board({ a_health = 3 })
        cast()
        local a = answers(pending())
        assert.is_true(#a >= 1)
    end)
end)

-- =========================================================================
describe("S207 GB3 -- the agent view", function()
    local function view(seat)
        dofile("lua/agent_view.lua")
        AgentView.C.me = seat
    end

    it(
        "GB3a. the offer is marked and explained: the spell, the active enemy, the ally, what a decline keeps",
        function()
            board()
            cast()
            local d = pending()
            view("player1")
            local item = { pk = "player1", kind = "decision", decision = d }
            AgentView.options(item)
            local res = AgentView._l.describe(item)
            assert.is_true(res.bloodboil, "the mark core.py keys on")
            local info = tostring(res.info)
            assert.is_truthy(info:find("BLOODBOIL", 1, true), info)
            assert.is_truthy(info:find(HEAL, 1, true), info)
            assert.is_truthy(info:find(AgentView.code("a"), 1, true), info)
            assert.is_truthy(info:find(AgentView.code("x"), 1, true), info)
            assert.is_truthy(info:find("stays available", 1, true), info)
        end
    )

    it("GB3b. control: the cast-cost optional_discard is not marked", function()
        view("player1")
        local plain = {
            type = "optional_discard",
            player_key = "player1",
            context = { source = "Syphon", cast_cost = true, candidates = { FILLER } },
        }
        local item = { pk = "player1", kind = "decision", decision = plain }
        AgentView.options(item)
        assert.is_nil(AgentView._l.describe(item).bloodboil)
    end)

    it("GB3c. the caster's cast warning: Bloodboil may answer; never the enemy's hand", function()
        board()
        State.players.player1.hand = { "Drown in Oblivion" }
        view("player2")
        local w = AgentView.bloodboil_warning("player2") or ""
        assert.is_truthy(w:find("BLOODBOIL", 1, true), w)
        assert.is_truthy(w:find(AgentView.code("x"), 1, true), w)
        assert.is_nil(w:find("Drown in Oblivion", 1, true), w)
        assert.are.equal(w, AgentView.cast_reaction_warning("player2"))
        -- controls: an empty hand, no warning; the legacy's own side casting, no warning
        State.players.player1.hand = {}
        assert.is_nil(AgentView.bloodboil_warning("player2"))
        State.players.player1.hand = { FILLER }
        assert.is_nil(AgentView.bloodboil_warning("player1"))
    end)

    it("GB3d. the action menu puts it on every spell row", function()
        board()
        view("player2")
        local item = {
            pk = "player2",
            decision = { type = "action_choose_action", player_key = "player2", context = { unit_id = "a" } },
        }
        local real = Bot.answers
        Bot.answers = function()
            return {
                { value = { action = "spell", card_name = HEAL }, label = "cast " .. HEAL },
                { value = "end", label = "end activation" },
            }
        end
        local ok, out = pcall(AgentView.options, item)
        Bot.answers = real
        assert(ok, tostring(out))
        local cw = (AgentView.cur.cast_warning or {})[HEAL]
        assert.is_truthy(cw and cw:find("BLOODBOIL", 1, true), tostring(cw))
    end)

    it("GB3e. the ally pick's info names the active enemy", function()
        board()
        card_unit("y", "player1", { 1.6, 1, 1.6 }, RAIDER)
        cast()
        State.resolve_decision({ card_name = FILLER })
        local d = pending()
        assert.are.equal("Bloodboil", d and d.context.source, chat())
        view("player1")
        local item = { pk = "player1", kind = "decision", decision = d }
        AgentView.options(item)
        local info = tostring(AgentView._l.describe(item).info)
        assert.is_truthy(info:find("BLOODBOIL", 1, true), info)
        assert.is_truthy(info:find(AgentView.code("a"), 1, true), info)
    end)
end)
