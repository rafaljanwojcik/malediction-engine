-- S79 rulings (delegated): QK-a (game_rules 7.1 -- a quickened channel neither
-- is blocked by nor counts toward the one-channel limit) and EB-b (Enforce
-- Balance's "you" is the caster's hand without the card being cast). Setup
-- copied from spec/s79_f1_spec.lua.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
-- S209 review fix (F1): every spell file the build loads, so the QK4' fence below sees every definition.
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.soul_mimicry")
require("effects.convoke")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local SHIELDMAGE = "Akhenzan Shieldmage"
local RAIDER = "Boneclaw Raider"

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._pending_position_spell = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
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
        health = health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Red's Raider "sm" is the active unit (no damage-reducing skill, so a spell's
---damage lands whole); Blue's Shieldmage "rd" stands far off.
local function board()
    card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("rd", "player2", { 14, 1, 14 }, SHIELDMAGE)
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
end

local function activate(uid)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function give(pk, card, echo)
    table.insert(State.players[pk].hand, card)
    if echo then
        State.players[pk].echo = echo
    end
end

local function contains(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

local function pending()
    return State.pending_decision
end

local function ptype()
    return State.pending_decision and State.pending_decision.type or nil
end

local saved_print = nil
local said
local saved_discard_by_name

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    said = {}
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    saved_discard_by_name = Bridge.discard_hand_card_by_name
end)

after_each(function()
    _G.printToAll = saved_print
    Bridge.discard_hand_card_by_name = saved_discard_by_name
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S79 rulings -- QK-a: a quickened channel is neither blocked by nor counts toward the limit", function()
    local SWARM = "Ravenous Swarm"
    local CARCASS = "Consume Carcass"

    ---Red's own Raider ally "r2" for the Swarm's ally slot (12 health: nobody dies).
    local function red_board()
        board()
        card_unit("r2", "player1", { -4, 1, 0 }, RAIDER)
        activate("sm")
    end

    local function red_ally_defeated()
        table.insert(State.current_activation.defeated_allies, { unit_id = "x", card_name = RAIDER, owner = "player1" })
    end

    it("QK1. Red has cast a channel; a Red ally is defeated: Red's quickened Swarm is still castable", function()
        red_board()
        give("player1", SWARM, 20)
        give("player1", SWARM)
        local first = Spells.play_spell("player1", SWARM, { "rd", "r2" })
        assert.is_true(first.valid)
        assert.is_true(State.current_activation.channel_played)
        red_ally_defeated()
        assert.is_true(Spells.quicken_holds("player1", Spells.DEFINITIONS[SWARM]))
        local check = Spells.can_play_spell("player1", SWARM)
        assert.is_true(check.valid, tostring(check.reason))
        local second = Spells.play_spell("player1", SWARM, { "rd", "r2" })
        assert.is_true(second.valid, tostring(second.reason))
    end)

    it(
        "QK2. a quickened channel leaves channel_played / channels_played_from_hand alone; a normal one follows",
        function()
            red_board()
            red_ally_defeated()
            give("player1", SWARM, 20)
            give("player1", CARCASS)
            local before_from_hand = State.current_activation.channels_played_from_hand
            assert.is_true(Spells.quicken_holds("player1", Spells.DEFINITIONS[SWARM]))
            assert.is_true(Spells.play_spell("player1", SWARM, { "rd", "r2" }).valid)
            assert.is_not_true(State.current_activation.channel_played)
            assert.are.equal(before_from_hand, State.current_activation.channels_played_from_hand)
            assert.is_true(State.current_activation.spell_played)
            -- Consume Carcass is NOT quickened here (no unit card entered a discard),
            -- so it is the activation's one normal channel -- and still allowed.
            assert.is_false(Spells.quicken_holds("player1", Spells.DEFINITIONS[CARCASS]))
            local check = Spells.can_play_spell("player1", CARCASS)
            assert.is_true(check.valid, tostring(check.reason))
        end
    )

    it("QK3. an UNquickened second channel is still refused -- the gate is not gone", function()
        red_board()
        give("player1", SWARM, 20)
        give("player1", SWARM)
        give("player1", CARCASS)
        assert.is_true(Spells.play_spell("player1", SWARM, { "rd", "r2" }).valid)
        assert.is_true(State.current_activation.channel_played)
        assert.are.equal(1, State.current_activation.channels_played_from_hand)
        for _, name in ipairs({ SWARM, CARCASS }) do
            assert.is_false(Spells.quicken_holds("player1", Spells.DEFINITIONS[name]))
            local check = Spells.can_play_spell("player1", name)
            assert.is_false(check.valid, name)
            assert.are.equal("already played a channel this activation", check.reason)
        end
    end)

    -- QK4 (the proactive-swift door) is NOT writable: `_proactive_swift_after_payment`
    -- is reached only when `_swift_resolvers[def.effect]` exists, and no channel --
    -- quickened or not -- has a swift resolver (the quickened channels resolve in
    -- effects/spells.lua and effects/nartak_spells.lua). Its channel branch is dead
    -- code; this fence makes the day a channel gains a swift resolver go red, so
    -- that door gets its own cover. (S209 review fix F1: the branch marks the
    -- channel played all the same, s209_for_hates_sake_spec FH2.)
    it("QK4'. fence: no channel reaches the proactive-swift door (no channel has a swift resolver)", function()
        local quickened = 0
        for name, def in pairs(Spells.DEFINITIONS) do
            local card = CARD_DB[name]
            if card and card.card_type == "channel" then
                assert.is_nil(def.effect and SpellsSwift._swift_resolvers[def.effect], name)
            end
            if def.quicken then
                quickened = quickened + 1
                assert.are.equal("channel", card and card.card_type, name)
            end
        end
        -- Consume Carcass, Ravenous Swarm, For Hate's Sake (S209)
        assert.are.equal(3, quickened)
    end)
end)

-- =========================================================================
describe("S79 rulings -- EB-b: 'you' is the caster's hand without the cast card", function()
    local EB = "Enforce Balance"

    local function cast_eb(caster_hand, opp_hand)
        board()
        activate("sm")
        State.bot_players = { player2 = true } -- the opponent discards unprompted
        State.players.player1.hand = caster_hand
        State.players.player1.echo = 10
        State.players.player2.hand = opp_hand
        local r = Spells.play_spell("player1", EB, {})
        assert.is_true(r.valid, tostring(r.reason))
    end

    it("EB-b1. Enforce Balance + 2 others vs 5: the opponent ends with 2", function()
        cast_eb(
            { EB, "Shatter", "Second Wind" },
            { "Cabra Mauler", RAIDER, SHIELDMAGE, "Ravenous Swarm", "Consume Carcass" }
        )
        assert.are.equal(2, #State.players.player2.hand)
        assert.are.equal(3, #State.players.player2.discard)
        assert.are.same({ "Shatter", "Second Wind" }, State.players.player1.hand)
        assert.is_true(contains(State.players.player1.discard, EB))
    end)

    it("EB-b2. only Enforce Balance vs 3: the opponent ends with 0", function()
        cast_eb({ EB }, { "Cabra Mauler", RAIDER, SHIELDMAGE })
        assert.are.equal(0, #State.players.player2.hand)
        assert.are.same({}, State.players.player1.hand)
    end)

    it("EB-b3. the first prompt's remaining = opponent hand - (caster hand - 1)", function()
        board()
        activate("sm")
        State.players.player1.hand = { EB, "Shatter" }
        State.players.player1.echo = 10
        State.players.player2.hand = { "Cabra Mauler", RAIDER, SHIELDMAGE, "Second Wind" }
        Spells.play_spell("player1", EB, {})
        assert.are.equal("enforce_balance_discard", ptype())
        assert.are.equal("player2", pending().player_key)
        assert.are.equal(4 - (2 - 1), pending().context.remaining)
        State.resolve_decision({ card_name = "Second Wind" })
        assert.are.equal("enforce_balance_discard", ptype())
        assert.are.equal(3 - (2 - 1), pending().context.remaining)
    end)

    it("EB-b4. two copies in hand: only the cast one is left out", function()
        cast_eb({ EB, EB }, { "Cabra Mauler", RAIDER, SHIELDMAGE, "Second Wind" })
        assert.are.equal(1, #State.players.player2.hand)
        assert.are.same({ EB }, State.players.player1.hand)
    end)
end)
