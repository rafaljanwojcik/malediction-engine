-- S266 fix 2 (triage #2): Deadly Bargain's Spirit slot.
--
-- Card text: "Banish a basic or elite ally you own. If you do, you may return
-- one unit from your discard to your hand. You may play one Spirit unit,
-- deploying it in place of the banished ally, and it equips any attachments the
-- banished ally had."
--
-- (a) The Spirit slot reads the hand, so a Spirit the same cast returns from
--     the discard must be offered there too (the clauses read in sequence).
-- (b) OWNER RULING 2026-12-18: the Spirit played this way COSTS ITS ECHO
--     ("play", as Answer the Call / Dimension Breach), so the slot offers only a
--     Spirit the seat can afford after paying for Deadly Bargain, the echo is
--     deducted, and declining stays possible.
-- Every unit and card below is its REAL CARD_DB row.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.legacies")
require("terrain")
require("endgame")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local MASHR = "Mashr" -- basic Human, echo 2
local GREED = "Tragedy of Greed" -- basic Spirit, echo 3
local SHADE = "Umberland Shade" -- basic Fallen Spirit, echo 3

describe("S266 -- Deadly Bargain's Spirit slot", function()
    local said

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        said = {}
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function card_unit(id, owner, pos, card_name)
        local card = CARD_DB[card_name]
        assert(card, "fixture drift: no CARD_DB row for " .. card_name)
        local stats = Bridge._map_card_stats(card)
        State.add_test_unit({
            unit_id = id,
            owner = owner,
            card_name = card_name,
            position = pos,
            stats = stats,
            max_health = stats.hp,
        })
        EffectRegistry.register_unit_skills(id)
        return id
    end

    local function board(echo)
        assert.are.equal(3, CARD_DB[GREED].echo_cost, "fixture drift: Tragedy of Greed's echo")
        assert.are.equal(3, CARD_DB[SHADE].echo_cost, "fixture drift: Umberland Shade's echo")
        card_unit("rc", "player1", { -8, 1, 0 }, MASHR)
        card_unit("ba", "player1", { 2, 1, 2 }, MASHR)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local res = Actions.begin_activation("rc")
        assert.is_true(res and res.valid or false)
        table.insert(State.players.player1.hand, "Deadly Bargain")
        State.players.player1.echo = echo
    end

    local function pending_type()
        return State.pending_decision and State.pending_decision.type
    end

    local function options()
        local out = {}
        for _, o in ipairs((State.pending_decision and State.pending_decision.context.options) or {}) do
            out[o.value] = true
        end
        return out
    end

    local function in_hand(name)
        for _, c in ipairs(State.players.player1.hand) do
            if c == name then
                return true
            end
        end
        return false
    end

    local function deployed(name)
        for uid, u in pairs(State.units) do
            if u.card_name == name then
                return uid
            end
        end
        return nil
    end

    it("D1. the Spirit the same cast returns from the discard is offered, deployed and paid for", function()
        board(5)
        table.insert(State.players.player1.discard, GREED)
        Phases._action_spell("player1", "Deadly Bargain", nil)
        assert.are.equal("action_select_spell_target", pending_type(), "slot 1: the ally to banish")
        State.resolve_decision({ target_id = "ba" })
        assert.are.equal("action_select_spell_slot_card_name", pending_type(), "slot 2: the discard return")
        assert.is_true(options()[GREED] == true)
        State.resolve_decision({ card_name = GREED })
        assert.are.equal("action_select_spell_slot_card_name", pending_type(), "slot 3 must be asked")
        assert.is_true(options()[GREED] == true, "the returned Spirit is offered")
        State.resolve_decision({ card_name = GREED })
        assert.is_nil(State.units.ba, "the ally is banished")
        local sp = deployed(GREED)
        assert.is_not_nil(sp, "the returned Spirit is deployed in its place")
        assert.is_false(in_hand(GREED), "it left the hand")
        assert.are.equal(0, State.players.player1.echo, "5 - 2 (Deadly Bargain) - 3 (the Spirit)")
    end)

    it("D2. a Spirit the seat cannot afford after the spell is not offered; the return still happens", function()
        board(4)
        table.insert(State.players.player1.discard, GREED)
        Phases._action_spell("player1", "Deadly Bargain", nil)
        State.resolve_decision({ target_id = "ba" })
        State.resolve_decision({ card_name = GREED })
        assert.are_not.equal(
            "action_select_spell_slot_card_name",
            pending_type(),
            "slot 3 has nothing affordable and skips"
        )
        assert.is_nil(deployed(GREED))
        assert.is_true(in_hand(GREED), "returned to the hand")
        assert.are.equal(2, State.players.player1.echo, "only the spell was paid")
    end)

    it("D3. a Spirit from the hand costs its echo", function()
        board(10)
        table.insert(State.players.player1.hand, SHADE)
        Phases._action_spell("player1", "Deadly Bargain", nil)
        State.resolve_decision({ target_id = "ba" })
        -- the discard holds no unit: slot 2 skips by itself
        assert.are.equal("action_select_spell_slot_card_name", pending_type())
        assert.is_true(options()[SHADE] == true)
        State.resolve_decision({ card_name = SHADE })
        assert.is_not_nil(deployed(SHADE))
        assert.are.equal(5, State.players.player1.echo, "10 - 2 - 3")
    end)

    it("D4. declining the Spirit stays possible and costs nothing more", function()
        board(10)
        table.insert(State.players.player1.hand, SHADE)
        Phases._action_spell("player1", "Deadly Bargain", nil)
        State.resolve_decision({ target_id = "ba" })
        State.resolve_decision("decline")
        assert.is_nil(State.units.ba)
        assert.is_nil(deployed(SHADE))
        assert.is_true(in_hand(SHADE))
        assert.are.equal(8, State.players.player1.echo)
    end)

    it("D5. a scripted array naming a Spirit the seat cannot pay for is refused at the payment seam", function()
        -- The Answer the Call shape (S74 `echo_reserve`): no payment leaves the
        -- Spirit's echo, so the cast is refused with nothing spent.
        board(3)
        table.insert(State.players.player1.hand, SHADE)
        local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", "", SHADE })
        assert.is_false(res and res.valid ~= false and true or false)
        assert.is_not_nil(State.units.ba, "nothing resolved")
        assert.is_nil(deployed(SHADE))
        assert.is_true(in_hand(SHADE))
        assert.is_true(in_hand("Deadly Bargain"), "the spell stays in hand")
        assert.are.equal(3, State.players.player1.echo, "nothing spent")
    end)

    it(
        "D5b. the resolver itself refuses an unaffordable Spirit, loud (a backstop for any door past the seam)",
        function()
            board(1)
            table.insert(State.players.player1.hand, SHADE)
            Spells._resolvers["deadly_bargain"](Spells.DEFINITIONS["Deadly Bargain"], { "ba", "", SHADE }, "player1")
            assert.is_nil(State.units.ba, "the banish has resolved")
            assert.is_nil(deployed(SHADE), "no Spirit is deployed")
            assert.is_true(in_hand(SHADE), "it stays in hand")
            assert.are.equal(1, State.players.player1.echo)
            local told = false
            for _, l in ipairs(said) do
                told = told or (l:find("Deadly Bargain", 1, true) and l:find("echo", 1, true)) ~= nil
            end
            assert.is_true(told, "the refusal is said")
        end
    )

    it("D6. the deployed Spirit still equips the banished ally's attachments", function()
        board(10)
        table.insert(State.players.player1.hand, SHADE)
        local ok = EffectRegistry.equip_attachment("ba", "Goredrinker Axe")
        assert.is_true(ok ~= false, "fixture: the item equips")
        Spells.play_spell("player1", "Deadly Bargain", { "ba", "", SHADE })
        local sp = deployed(SHADE)
        assert.is_not_nil(sp)
        local has = false
        for _, a in ipairs(State.units[sp].attachments or {}) do
            has = has or a == "Goredrinker Axe"
        end
        assert.is_true(has, "the item moved to the Spirit")
        assert.are.equal(5, State.players.player1.echo)
    end)
end)
