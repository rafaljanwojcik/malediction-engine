-- S268 fix round after the S266 review: Deadly Bargain's Spirit slot.
--
-- Card text: "Banish a basic or elite ally you own. If you do, you may return
-- one unit from your discard to your hand. You may play one Spirit unit,
-- deploying it in place of the banished ally, and it equips any attachments the
-- banished ally had."
--
--   H. Spells.hand_reserved keeps the slot-3 Spirit out of a Syphon / Catalyst
--      discard only when the hand copy is the one played: a Spirit the same cast
--      returns from the discard covers it.
--   S. a scripted slot-3 answer the hand cannot supply (the Seeker card, which
--      is not in the hand) is refused with a true reason, nothing spent.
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
local GRIZA = "Griza, Lingering Wound" -- a Seeker, subtype Spirit, echo 10

describe("S268 -- Deadly Bargain fixes", function()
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
        card_unit("rc", "player1", { -8, 1, 0 }, MASHR)
        card_unit("ba", "player1", { 2, 1, 2 }, MASHR)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local res = Actions.begin_activation("rc")
        assert.is_true(res and res.valid or false)
        table.insert(State.players.player1.hand, "Deadly Bargain")
        State.players.player1.echo = echo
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

    describe("H. the hand reservation", function()
        it("H1. a Spirit played from the hand is reserved", function()
            board(10)
            table.insert(State.players.player1.hand, GREED)
            assert.are.same({ GREED }, Spells.hand_reserved("player1", "Deadly Bargain", { "ba", "", GREED }))
        end)

        it("H2. the Spirit the same cast returns from the discard covers it: the hand copy stays free", function()
            board(10)
            table.insert(State.players.player1.hand, GREED)
            table.insert(State.players.player1.discard, GREED)
            assert.are.same({}, Spells.hand_reserved("player1", "Deadly Bargain", { "ba", GREED, GREED }))
        end)

        it("H3. a returned card of ANOTHER name covers nothing", function()
            board(10)
            table.insert(State.players.player1.hand, GREED)
            table.insert(State.players.player1.discard, SHADE)
            assert.are.same({ GREED }, Spells.hand_reserved("player1", "Deadly Bargain", { "ba", SHADE, GREED }))
        end)

        it("H4. a slot-2 name the discard does not hold returns nothing and covers nothing", function()
            board(10)
            table.insert(State.players.player1.hand, GREED)
            assert.are.same({ GREED }, Spells.hand_reserved("player1", "Deadly Bargain", { "ba", GREED, GREED }))
        end)
    end)

    describe("S. a scripted Spirit the hand cannot supply", function()
        it(
            "S1. the Seeker card (a Spirit) is refused for what it is, not as insufficient echo; nothing spent",
            function()
                board(5)
                assert.is_true(EffectRegistry.card_has_subtype(GRIZA, "Spirit"), "fixture drift: Griza is a Spirit")
                local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", "", GRIZA })
                assert.is_false(res and res.valid ~= false and true or false, "refused")
                assert.are_not.equal("insufficient echo", res and res.reason)
                assert.is_truthy(res and res.reason and res.reason:find("hand", 1, true), tostring(res and res.reason))
                assert.is_not_nil(State.units.ba, "nothing resolved")
                assert.is_true(in_hand("Deadly Bargain"), "the spell stays in hand")
                assert.are.equal(5, State.players.player1.echo, "nothing spent")
            end
        )

        it("S2. with echo to spare the same answer is refused too (it used to banish and deploy nothing)", function()
            board(20)
            local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", "", GRIZA })
            assert.is_false(res and res.valid ~= false and true or false, "refused")
            assert.is_not_nil(State.units.ba, "the ally is not banished")
            assert.is_nil(deployed(GRIZA))
            assert.are.equal(20, State.players.player1.echo, "nothing spent")
        end)

        it("S3. a Spirit the cast returns first is not refused (the clauses read in sequence)", function()
            board(10)
            table.insert(State.players.player1.discard, GREED)
            local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", GREED, GREED })
            assert.is_true(res == nil or res.valid ~= false, tostring(res and res.reason))
            assert.is_not_nil(deployed(GREED))
            assert.are.equal(5, State.players.player1.echo, "10 - 2 - 3")
        end)

        it("S5. a Spirit in the discard that slot 2 does NOT return is refused before payment", function()
            board(10)
            table.insert(State.players.player1.discard, GREED)
            table.insert(State.players.player1.discard, SHADE)
            for _, answer in ipairs({ { "ba", "", GREED }, { "ba", SHADE, GREED } }) do
                local res = Spells.play_spell("player1", "Deadly Bargain", answer)
                assert.is_false(res and res.valid ~= false and true or false, "refused: " .. tostring(answer[2]))
                assert.is_truthy(res and res.reason and res.reason:find("hand", 1, true), tostring(res and res.reason))
                assert.is_not_nil(State.units.ba, "the ally is still on the table")
                assert.is_nil(deployed(GREED))
                assert.are.equal(10, State.players.player1.echo, "nothing spent")
                assert.is_true(in_hand("Deadly Bargain"), "the spell stays in hand")
            end
        end)

        it("S6. slot 2 naming a Spirit the discard does not hold returns nothing: slot 3 is refused", function()
            board(10)
            local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", GREED, GREED })
            assert.is_false(res and res.valid ~= false and true or false, "refused")
            assert.is_not_nil(State.units.ba, "the ally is still on the table")
            assert.are.equal(10, State.players.player1.echo, "nothing spent")
        end)

        it("S4. a skipped Spirit slot is never refused", function()
            board(10)
            local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", "", "" })
            assert.is_true(res == nil or res.valid ~= false, tostring(res and res.reason))
            assert.is_nil(State.units.ba)
            assert.are.equal(8, State.players.player1.echo)
        end)
    end)
end)
