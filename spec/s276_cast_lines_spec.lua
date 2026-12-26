-- S276 fix round (A-S1, A-S2): a held cast's targets and die reach the readers once its held slots are answered.
--
-- `on_spell_played` fires at the payment for every cast (the order ruling of 2026-12-21: the counter window comes
-- right after the payment), so a held cast's answers (Dilemma of Fate's units, Chaotic Bargain's die) are not on it.
-- The door fires `on_spell_targets_declared` once those slots are answered (Spells.fire_targets_declared), and the
-- game log, the cue glow and the agent mirror's lines read it. A non-held cast fires nothing more; a countered held
-- cast has only its payment-time line. Driven through real casts.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local CB = "Chaotic Bargain"
local DILEMMA = "Dilemma of Fate"

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = {},
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

describe("S276 fix round: a held cast's targets and die in the cast lines", function()
    local AV
    local real_print

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        GameLog.reset()
        GameLog.register()
        Phases._deferred_walks = {}
        State.round = 3
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        card_unit("R", "player1", { 6, 1, 0 }, RAIDER, 3)
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("U", "player2", { 0, 1, 20 }, RAIDER)
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.deck = { "Shatter", "Unmake", "Gift of Flesh" }
        State.players.player2.hand = {}
        real_print = _G.printToAll
        _G.printToAll = function() end
        AV = fresh_av()
        AV.C.me = "player2"
        AV.install("player2")
        AV.C.log = {}
        AV.install_claim_log()
        Engagement.update()
        assert(Actions.begin_activation("R").valid)
        Combat._die_override = 3
        Combat._die_override_persist = true
    end)

    after_each(function()
        _G.printToAll = real_print
        if Events and Events.off then
            Events.off("agent_view_journal")
        end
        Combat._die_override = nil
        Combat._die_override_persist = false
        State.bot_players = {}
        State.pending_decision = nil
        State.current_activation = nil
        Phases._deferred_walks = {}
        _tts_mock.restore()
    end)

    local function log_text()
        return table.concat(AV.C.log, " | ")
    end

    local function game_log()
        return table.concat(GameLog.lines(), " | ")
    end

    it("Chaotic Bargain: the die rolled after the payment is in the mirror's line and the journal", function()
        State.players.player1.hand = { CB, "Twin Flames" }
        Phases._action_spell("player1", CB)
        assert.are.equal("action_select_spell_slot_card_name", State.pending_decision.type, "odd: the discard")
        State.resolve_decision({ card_name = "Twin Flames" })
        assert.truthy(
            log_text():find("Chaotic Bargain (rolled 3: odd: discard a card, then draw 1)", 1, true),
            log_text()
        )
        local journal = table.concat(AV.journal_events("player2"), " | ")
        assert.truthy(journal:find("(rolled 3: odd", 1, true), journal)
    end)

    it(
        "Dilemma of Fate: the units the caster picks after the choice are named in the log, the mirror, the journal",
        function()
            State.players.player1.hand = { DILEMMA }
            Phases._action_spell("player1", DILEMMA)
            State.resolve_decision({ card_name = "damage" })
            State.resolve_decision({ targets = { "T", "U" } })
            assert.truthy(
                game_log():find("Red's Dilemma of Fate (damage) targets Boneclaw Raider, Boneclaw Raider", 1, true),
                game_log()
            )
            assert.truthy(log_text():find("'s Dilemma of Fate (damage) targets", 1, true), log_text())
            assert.truthy(log_text():find("\1T\1 (Boneclaw Raider), \1U\1 (Boneclaw Raider)", 1, true), log_text())
            local journal = table.concat(AV.journal_events("player2"), " | ")
            assert.truthy(journal:find("player1's Dilemma of Fate (damage) on", 1, true), journal)
        end
    )

    it("Spell Recall of Dilemma of Fate: the targets line after the opponent's choice", function()
        State.units.R.skills = { { name = "Spell Recall", level = 1 } }
        EffectRegistry.register_unit_skills("R")
        State.players.player1.discard = { DILEMMA }
        Phases._prompt_recall_spell_target("R", "Spell Recall", DILEMMA, "player1")
        assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type)
        State.resolve_decision({ card_name = "damage" })
        State.resolve_decision({ targets = { "T", "U" } })
        assert.truthy(game_log():find("Red's Dilemma of Fate (damage) targets", 1, true), game_log())
        assert.truthy(log_text():find("'s Dilemma of Fate (damage) targets", 1, true), log_text())
    end)

    it("a cast that is not held fires no second line", function()
        State.players.player1.hand = { "Unmake" }
        Phases._action_spell("player1", "Unmake", { "T" })
        -- S314 (triage6 L1, amended on purpose): the view's cast line holds a channel's targets until it resolves
        -- (its counter window shows none, S289): ONE targets line, at the resolve; the engine's log has none
        local lt = log_text()
        local _, n = lt:gsub(" targets ", "")
        assert.are.equal(1, n, lt)
        assert.is_nil(lt:find("casts Unmake (channel) on", 1, true), lt)
        assert.is_nil(game_log():find(" targets ", 1, true), game_log())
    end)

    it("a countered held cast has only its payment-time line", function()
        State.players.player1.hand = { DILEMMA }
        State.players.player2.hand = { "Neutralizing Ward" }
        Phases._action_spell("player1", DILEMMA)
        assert.are.equal("swift_reaction", State.pending_decision.type)
        State.resolve_decision({ card_name = "Neutralizing Ward" })
        assert.is_nil(log_text():find("'s Dilemma of Fate targets", 1, true), log_text())
        assert.is_nil(game_log():find(" targets ", 1, true), game_log())
    end)
end)
