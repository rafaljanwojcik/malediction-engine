-- S272 item 1: Deadly Bargain may play the Seeker from the Seeker zone when the
-- Seeker is a Spirit.
--
-- Card text: "Banish a basic or elite ally you own. If you do, you may return
-- one unit from your discard to your hand. You may play one Spirit unit,
-- deploying it in place of the banished ally, and it equips any attachments the
-- banished ally had."
--
-- Owner ruling (docs/decisions.md, top of "Owner rulings", 2026-12-19): "Deadly
-- Bargain may play the Seeker from the Seeker zone when she is a Spirit ... She
-- pays her echo, as any Spirit played this way." A Seeker "can be played from the
-- Seeker zone like a unit from hand" (game_rules §2.1) -- the rule Answer the
-- Call and Dimension Breach already follow (S103, `include_seeker` +
-- `_locate_played_unit`).
--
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
local SHADE = "Umberland Shade" -- basic Fallen Spirit, echo 3
local GRIZA = "Griza, Lingering Wound" -- Seeker, subtype Spirit, echo 10
local SIGRITH = "Sigrith Andravos" -- Seeker, not a Spirit, echo 10
local AXE = "Goredrinker Axe" -- item
local RELIC = "Boots of Celerity" -- relic

describe("S272 -- Deadly Bargain plays a Spirit Seeker from the Seeker zone", function()
    local said, takes, real_take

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
        takes = {}
        real_take = Bridge.take_card_to_deployed_area
        Bridge.take_card_to_deployed_area = function(pk, name, source, cb)
            table.insert(takes, { pk = pk, name = name, source = source })
            if cb then
                cb(true, "card_" .. name:gsub("[^%w]+", "_"), source)
            end
        end
    end)

    after_each(function()
        Bridge.take_card_to_deployed_area = real_take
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

    local function board(echo, seeker)
        assert.are.equal("seeker", CARD_DB[GRIZA].card_type, "fixture drift: Griza's type")
        assert.are.equal(10, CARD_DB[GRIZA].echo_cost, "fixture drift: Griza's echo")
        assert.is_true(EffectRegistry.card_has_subtype(GRIZA, "Spirit"), "fixture drift: Griza is a Spirit")
        assert.is_false(EffectRegistry.card_has_subtype(SIGRITH, "Spirit"), "fixture drift: Sigrith is no Spirit")
        card_unit("rc", "player1", { -8, 1, 0 }, MASHR)
        card_unit("ba", "player1", { 2, 1, 2 }, MASHR)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        local res = Actions.begin_activation("rc")
        assert.is_true(res and res.valid or false)
        State.players.player1.hand = { "Deadly Bargain" }
        State.players.player1.echo = echo
        State.players.player1.seeker_card = seeker or GRIZA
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

    local function deployed(name)
        for uid, u in pairs(State.units) do
            if u.card_name == name and u.owner == "player1" then
                return uid, u
            end
        end
        return nil, nil
    end

    local function has_att(uid, name)
        for _, a in ipairs((State.units[uid] and State.units[uid].attachments) or {}) do
            if a == name then
                return true
            end
        end
        return false
    end

    ---Cast through the seat's door up to the Spirit slot (slot 2 skips itself:
    ---the discard holds no unit).
    local function cast_to_spirit_slot()
        Phases._action_spell("player1", "Deadly Bargain", nil)
        assert.are.equal("action_select_spell_target", pending_type(), "slot 1: the ally to banish")
        State.resolve_decision({ target_id = "ba" })
    end

    it("Z1. the Spirit slot offers the Seeker from her zone when affordable (2 + 10)", function()
        board(12)
        cast_to_spirit_slot()
        assert.are.equal("action_select_spell_slot_card_name", pending_type(), "slot 3 must be asked")
        assert.are.equal(
            "Deadly Bargain -- deploy a Spirit in its place? (Cancel = skip)",
            State.pending_decision.context.prompt
        )
        assert.is_true(options()[GRIZA] == true, "Griza is offered from the Seeker zone")
    end)

    it("Z2. not offered when the seat cannot pay the spell and her echo", function()
        board(11)
        table.insert(State.players.player1.hand, SHADE)
        cast_to_spirit_slot()
        assert.are.equal("action_select_spell_slot_card_name", pending_type())
        assert.is_true(options()[SHADE] == true)
        assert.is_nil(options()[GRIZA], "11 echo cannot pay 2 + 10")
    end)

    it("Z3. a Seeker that is not a Spirit is never offered", function()
        board(30, SIGRITH)
        table.insert(State.players.player1.hand, SHADE)
        cast_to_spirit_slot()
        assert.are.equal("action_select_spell_slot_card_name", pending_type())
        assert.is_nil(options()[SIGRITH], "Sigrith is no Spirit")
        assert.is_true(options()[SHADE] == true)
        -- and a scripted array naming her is refused before payment
        State.pending_decision = nil
        local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", "", SIGRITH })
        assert.is_false(res and res.valid ~= false and true or false, "refused")
        assert.is_not_nil(State.units.ba)
        assert.is_nil(deployed(SIGRITH))
    end)

    it("Z4. not offered while she is on the battlefield", function()
        board(30)
        card_unit("griza_on_board", "player1", { -12, 1, 0 }, GRIZA)
        table.insert(State.players.player1.hand, SHADE)
        cast_to_spirit_slot()
        assert.is_nil(options()[GRIZA], "a deployed Seeker is not in her zone")
        assert.is_true(options()[SHADE] == true)
    end)

    it("Z5. choosing her deploys her in the ally's place from the Seeker zone, pays 2 + 10, hand untouched", function()
        board(30)
        table.insert(State.players.player1.hand, SHADE)
        cast_to_spirit_slot()
        State.resolve_decision({ card_name = GRIZA })
        assert.is_nil(State.units.ba, "the ally is banished")
        local uid, u = deployed(GRIZA)
        assert.is_not_nil(uid, "Griza is deployed")
        assert.is_near(2, u.position[1] or u.position.x, 0.0001, "in the banished ally's place")
        assert.are.equal(18, State.players.player1.echo, "30 - 2 - 10")
        assert.are.same({ SHADE }, State.players.player1.hand, "the hand is untouched (only the spell left it)")
        assert.are.equal(GRIZA, State.players.player1.seeker_card, "seeker_card stays, as a deploy")
        assert.are.equal(1, #takes)
        assert.are.equal("seeker_zone", takes[1].source, "her card comes out of the Seeker zone")
        assert.are.equal(GRIZA, takes[1].name)
    end)

    it("Z6. she equips the banished ally's item and takes its relic", function()
        board(30)
        assert.is_true(EffectRegistry.equip_attachment("ba", AXE) ~= false, "fixture: the item equips")
        assert.is_true(EffectRegistry.equip_attachment("ba", RELIC) ~= false, "fixture: the relic equips")
        assert.is_true(has_att("ba", AXE) and has_att("ba", RELIC), "fixture: the ally carries both")
        local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", "", GRIZA })
        assert.is_true(res == nil or res.valid ~= false, tostring(res and res.reason))
        local uid = deployed(GRIZA)
        assert.is_not_nil(uid)
        assert.is_true(has_att(uid, AXE), "the item moved to Griza")
        assert.is_true(has_att(uid, RELIC), "the relic moved to Griza")
        assert.are.equal(18, State.players.player1.echo)
    end)

    it("Z7. works again after she was defeated and returned to the zone", function()
        board(30)
        card_unit("ba2", "player1", { 4, 1, -4 }, MASHR)
        local res = Spells.play_spell("player1", "Deadly Bargain", { "ba", "", GRIZA })
        assert.is_true(res == nil or res.valid ~= false, tostring(res and res.reason))
        local uid = deployed(GRIZA)
        assert.is_not_nil(uid, "first deploy")
        Combat.process_defeat(uid)
        assert.is_nil(State.units[uid], "precondition: Griza was defeated")
        State.current_activation.channel_played = nil
        State.current_activation.channels_played_from_hand = 0
        State.players.player1.hand = { "Deadly Bargain" }
        State.players.player1.echo = 30
        takes = {}
        Phases._action_spell("player1", "Deadly Bargain", nil)
        State.resolve_decision({ target_id = "ba2" })
        assert.is_true(options()[GRIZA] == true, "back in the zone: offered again")
        State.resolve_decision({ card_name = GRIZA })
        assert.is_not_nil(deployed(GRIZA), "Griza deploys again")
        assert.are.equal(18, State.players.player1.echo)
        assert.are.equal("seeker_zone", takes[1] and takes[1].source)
    end)

    it("Z8. the hand Spirit path is unchanged: its card leaves the hand and is bound from the hand", function()
        board(30)
        table.insert(State.players.player1.hand, SHADE)
        cast_to_spirit_slot()
        State.resolve_decision({ card_name = SHADE })
        assert.is_not_nil(deployed(SHADE))
        assert.is_nil(deployed(GRIZA))
        assert.are.same({}, State.players.player1.hand)
        assert.are.equal(25, State.players.player1.echo)
        assert.are.equal("hand", takes[1] and takes[1].source)
    end)
end)
