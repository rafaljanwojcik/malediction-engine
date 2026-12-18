-- S266 fix 3 (triage #16): Pact of Demise's first slot.
--
-- Card text: "Defeat a non-Seeker ally you own and an enemy of the same rank or
-- lower that are engaged with each other." Slot 1 listed every owned non-Seeker
-- ally, so an ally with no enemy the pact could take was paintable and only
-- slot 2 refused. Slot 1 now lists only allies with at least one legal partner;
-- with none on the board the walk refuses before anything is spent.
-- Every unit is its REAL CARD_DB row.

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
require("terrain")
require("endgame")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local MASHR = "Mashr" -- basic
local WRONGED = "Tragedy of the Wronged" -- elite

describe("S266 -- Pact of Demise slot 1", function()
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

    local function open(echo)
        assert.are.equal("basic", CARD_DB[MASHR].rank, "fixture drift")
        assert.are.equal("elite", CARD_DB[WRONGED].rank, "fixture drift")
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        local res = Actions.begin_activation("rc")
        assert.is_true(res and res.valid or false)
        table.insert(State.players.player1.hand, "Pact of Demise")
        State.players.player1.echo = echo
    end

    local function listed()
        local out = {}
        local pd = State.pending_decision
        for _, e in ipairs((pd and pd.context and pd.context.valid_targets) or {}) do
            out[e.unit_id] = true
        end
        return out
    end

    it("K1. lists only allies engaged with an enemy of the same rank or lower", function()
        card_unit("rc", "player1", { -12, 1, 0 }, MASHR)
        card_unit("a1", "player1", { 0, 1, 0 }, MASHR) -- engaged with e1 (basic)
        card_unit("e1", "player2", { 1.6, 1, 0 }, MASHR)
        card_unit("a2", "player1", { 0, 1, 10 }, MASHR) -- engaged with nothing
        card_unit("a3", "player1", { 10, 1, 0 }, MASHR) -- engaged only with an elite
        card_unit("e3", "player2", { 11.6, 1, 0 }, WRONGED)
        open(10)
        assert.is_true(Engagement.is_engaged_with("a1", "e1"), "fixture")
        assert.is_true(Engagement.is_engaged_with("a3", "e3"), "fixture")
        Phases._action_spell("player1", "Pact of Demise", nil)
        assert.are.equal("action_select_spell_target", State.pending_decision and State.pending_decision.type)
        local got = listed()
        assert.is_true(got.a1 == true, "a1 has a legal partner")
        assert.is_nil(got.a2, "a2 is engaged with nothing")
        assert.is_nil(got.a3, "a3's only enemy outranks it")
        assert.is_nil(got.rc, "the caster is engaged with nothing")
    end)

    it("K2. no legal pair on the board: the cast is refused before anything is spent", function()
        card_unit("rc", "player1", { -12, 1, 0 }, MASHR)
        card_unit("a2", "player1", { 0, 1, 10 }, MASHR)
        card_unit("a3", "player1", { 10, 1, 0 }, MASHR)
        card_unit("e3", "player2", { 11.6, 1, 0 }, WRONGED)
        open(10)
        Phases._action_spell("player1", "Pact of Demise", nil)
        assert.are_not.equal("action_select_spell_target", State.pending_decision and State.pending_decision.type)
        assert.are.equal(10, State.players.player1.echo, "nothing spent")
        local in_hand = false
        for _, c in ipairs(State.players.player1.hand) do
            in_hand = in_hand or c == "Pact of Demise"
        end
        assert.is_true(in_hand, "the card stays in hand")
        assert.is_not_nil(State.units.a3)
        assert.is_not_nil(State.units.e3)
    end)
end)
