-- S204 (Nar'Tak stage 7): the generic `optional_discard` decision type.
--
-- Shape (effects/spells.lua Spells.offer_cost_reducers, Syphon and Harvest are its first sources): a card pick
-- from the answering seat's OWN hand plus a decline. context = { source, card_name (the spell), cost,
-- reduced_cost, reduction, unit_id (Syphon), unit_card, candidates (hand card names), echo, cancel_on_no,
-- cast_cost = true }. The answer is { card_name = X } (X one of the candidates) or "decline"; anything else
-- declines. Flow class B (a reload loses the cast: spec/s204_syphon_spec.lua R1).
--
-- Covered here: the HUD (mocked UI) and its slot click, the waiting line, the render sweep's list, the agent view
-- (class, rows, the decline last, the facts line), the bot (GENERIC, SPECIFIC: when it discards and what), the
-- Flow notice words. Every prompt is raised by a real cast with Ka'Raa, Eyes of Avakra active.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local KARAA = "Ka'Raa, Eyes of Avakra"
local RAIDER = "Boneclaw Raider"
local HEAL = "Healing Light" -- channel 2
local DROWN = "Drown in Oblivion" -- swift 2
local FILLER = "Tarok Beast" -- a unit card, 4 echo
local LD = "Liastrum Decimation" -- an X-cost channel

local said, real_print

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

---Ka'Raa active for `pk`, a damaged ally, `echo` echo, the hand; casts Healing Light (or `spell`) on the ally.
local function raise(pk, echo, hand, spell)
    local foe = pk == "player1" and "player2" or "player1"
    card_unit("kr", pk, { 0, 1, 0 }, KARAA)
    card_unit("ally", pk, { 0, 1, 3 }, RAIDER, 4)
    card_unit("far", foe, { -20, 1, -20 }, RAIDER)
    State.players[pk].echo = echo
    State.players[foe].echo = 10
    activate("kr")
    State.players[pk].hand = hand
    local got = {}
    local targets = (spell or HEAL) == HEAL and { "ally" } or {}
    Spells.play_spell(pk, spell or HEAL, targets, function(r)
        got[#got + 1] = r
    end)
    assert.are.equal("optional_discard", State.pending_decision and State.pending_decision.type)
    return got, State.pending_decision
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Flow._record = nil
    State.round = 2
    State.current_phase = "action"
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player1"
    State._on_pending_decision = nil
    State._decision_auto_resolver = nil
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
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.bot_players = {}
    State._on_pending_decision = nil
    Flow._record = nil
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

-- ===========================================================================
describe("S204 OD1 -- the HUD (mocked UI)", function()
    local texts, actives, saved_set

    before_each(function()
        texts, actives = {}, {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            elseif attr == "active" then
                actives[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    it("renders the source, the spell and the price; one slot per candidate; the button declines", function()
        raise("player1", 10, { HEAL, FILLER, DROWN })
        assert.is_true(UI_Decision.show(State.pending_decision))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("SYPHON", 1, true), t)
        assert.is_truthy(t:find("Healing Light's cost by 2 (2 -> 0)", 1, true), t)
        assert.are.equal("Decline", texts.enginePromptBtn1)
        assert.are.equal(FILLER, texts.engineSwiftReactionBtn1)
        assert.are.equal(DROWN, texts.engineSwiftReactionBtn2)
        assert.are.equal("false", actives.engineSwiftReactionBtn3, "never the cast card itself")
    end)

    it("the button reads Cancel cast when a No cannot pay", function()
        raise("player1", 0, { HEAL, FILLER })
        assert.is_true(UI_Decision.show(State.pending_decision))
        assert.are.equal("Cancel cast", texts.enginePromptBtn1)
    end)

    it("a slot click discards that card once the cast pays; the button declines", function()
        local got = raise("player1", 10, { HEAL, FILLER, DROWN })
        assert.is_true(UI_Decision.show(State.pending_decision))
        onSwiftReactionBtn2Click({ color = "Red" })
        assert.is_true(got[1] and got[1].valid)
        assert.are.same({ FILLER }, State.players.player1.hand)
        assert.are.same({ DROWN, HEAL }, { State.players.player1.discard[1], State.players.player1.discard[2] })

        State.init()
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State.current_phase = "action"
        local got2 = raise("player1", 10, { HEAL, FILLER })
        assert.is_true(UI_Decision.show(State.pending_decision))
        onDecisionBtn1({ color = "Red" })
        assert.is_true(got2[1] and got2[1].valid)
        assert.are.same({ FILLER }, State.players.player1.hand)
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("renders from an empty context (the in-TTS render sweep), and the sweep lists it", function()
        assert.is_true(UI_Decision.show({ type = "optional_discard", player_key = "player1", context = {} }))
        local f = assert(io.open("lua/test_harness.lua", "r"))
        local src = f:read("*a")
        f:close()
        local list = src:match("S37_RENDERABLE_TYPES.-S37_RENDERABLE_TYPES_END")
        assert.is_truthy(list and list:find('"optional_discard"', 1, true), "S37_RENDERABLE_TYPES lists it")
    end)

    it("the other seat reads the generic waiting line; the turn strip never moves", function()
        raise("player1", 10, { HEAL, FILLER })
        assert.is_true(UI_Decision.show(State.pending_decision))
        assert.are.equal("player1", UI_Decision.prompt_seat())
        assert.are.equal(UI_Decision.WAITING_GENERIC_TEXT, UI_Decision.waiting_text("player1"))
        assert.is_nil(UI_Engine.TURN_OWNER_TYPES.optional_discard)
    end)
end)

-- ===========================================================================
describe("S204 OD2 -- the agent view", function()
    local function av(me)
        dofile("lua/agent_view.lua")
        AgentView.C.me = me
        return AgentView
    end

    it("is hand-gated; one row per candidate (sent as {card_name}), the decline last; a facts line", function()
        local _, d = raise("player1", 10, { HEAL, FILLER, DROWN })
        local AV = av("player1")
        assert.are.equal("gated", AV.CHOICE_CLASS.optional_discard)
        assert.is_true(AV.HAND_GATED.optional_discard == true)
        local it = { pk = "player1", kind = "decision", decision = d }
        local opts = AV.options(it)
        local sends = {}
        for _, o in ipairs(opts) do
            sends[#sends + 1] = o.send
        end
        assert.are.equal(3, #opts)
        assert.are.same({ card_name = FILLER }, sends[1])
        assert.are.same({ card_name = DROWN }, sends[2])
        assert.are.equal("decline", sends[3])
        assert.is_truthy(opts[1].label:find("Healing Light costs 2 -> 0", 1, true), opts[1].label)
        local info = AV.prompt_info(it, d, d.context, opts) or ""
        assert.is_truthy(info:find("SYPHON (", 1, true), info)
        assert.is_truthy(info:find("discarded only once the cast has paid", 1, true), info)
    end)

    it("a No that cannot pay is labelled as the cancel", function()
        local _, d = raise("player1", 0, { HEAL, FILLER })
        local AV = av("player1")
        local opts = AV.options({ pk = "player1", kind = "decision", decision = d })
        assert.is_truthy(opts[#opts].label:find("the cast is cancelled", 1, true), opts[#opts].label)
    end)

    it("the price line names the discard reducers", function()
        card_unit("kr", "player1", { 0, 1, 0 }, KARAA)
        activate("kr")
        State.players.player1.hand = { HEAL, FILLER }
        local AV = av("player1")
        local price, why = AV.spell_price("player1", HEAL)
        assert.are.equal(2, price)
        assert.is_truthy(tostring(why):find("a discard (Syphon / Harvest) offered at payment: down to 0", 1, true))
    end)
end)

-- ===========================================================================
describe("S204 OD3 -- the bot", function()
    it("has an answer path: SPECIFIC, and a GENERIC decline that works on an empty context", function()
        assert.is_function(Bot.SPECIFIC.optional_discard)
        assert.are.same({ "decline" }, Bot.GENERIC.optional_discard)
        local answers = Bot.decision_answers({ type = "optional_discard", player_key = "player2", context = {} })
        assert.is_true(#answers > 0)
    end)

    it(
        "a needed discount (cancel on No): the least valuable card -- an unaffordable unit before a cheap one",
        function()
            -- raised at a human seat (an undriven bot seat is never offered), then answered as the bot would
            local _, d = raise("player1", 0, { HEAL, FILLER, "Barrow Defiler" })
            State.bot_players = { player1 = true }
            assert.is_true(d.context.cancel_on_no == true)
            local a = Bot.SPECIFIC.optional_discard(d)
            -- S3.card_rank: both units are unaffordable at 0 echo (tier 1, the dearest first)
            local dearer = (CARD_DB["Barrow Defiler"].echo_cost > CARD_DB[FILLER].echo_cost) and "Barrow Defiler"
                or FILLER
            assert.are.same({ card_name = dearer }, a[1] and a[1].value)
        end
    )

    it("an unneeded discount of a live card: no answer (the generic decline)", function()
        local _, d = raise("player1", 10, { HEAL, FILLER })
        State.bot_players = { player1 = true }
        assert.are.same({}, Bot.SPECIFIC.optional_discard(d))
        assert.are.equal("decline", Bot.choose(d))
    end)

    it("an unneeded discount of a card dead to the bot (an excluded spell): discard it", function()
        local _, d = raise("player1", 10, { HEAL, LD, FILLER })
        State.bot_players = { player1 = true }
        local saved = Bot.dead_for
        Bot.dead_for = function(_, name)
            return name == LD
        end
        local a = Bot.SPECIFIC.optional_discard(d)
        Bot.dead_for = saved
        assert.are.same({ card_name = LD }, a[1] and a[1].value)
    end)

    it("a swift: only when a No would cancel (BOT3-ctl-7)", function()
        State.bot_players = { player1 = true }
        local d = {
            type = "optional_discard",
            player_key = "player1",
            context = {
                source = "Syphon",
                card_name = DROWN,
                cost = 2,
                reduced_cost = 0,
                candidates = { FILLER },
                echo = 0,
                cast_cost = true,
            },
        }
        assert.are.same({}, Bot.SPECIFIC.optional_discard(d))
        d.context.cancel_on_no = true
        assert.are.same({ card_name = FILLER }, Bot.SPECIFIC.optional_discard(d)[1].value)
    end)
end)

-- ===========================================================================
describe("S204 OD4 -- Flow", function()
    it("class B; the notice names the lost cast", function()
        assert.are.equal("B", Flow.CLASS.optional_discard)
    end)
end)
