-- Phase 2H-42: discard-spell picker UI for Spell Recall
-- Tests that when Spell Recall is activated without a chosen spell, the
-- engine queues an action_select_skill_discard_spell decision listing
-- valid spells in the activated unit's owner's discard.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("phases")
require("bridge")
require("ui")

_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
_G.Setup.populate_decks_from_table = _G.Setup.populate_decks_from_table or function() end

require("main")

local function make_unit(uid, owner, opts)
    opts = opts or {}
    State.units[uid] = {
        guid = opts.guid or ("guid_" .. uid),
        card_name = opts.card_name or uid,
        owner = owner,
        position = opts.position or { x = 0, y = 1, z = 0 },
        exhausted = false,
        health = opts.health or 10,
        max_health = opts.max_health or 10,
        conditions = {},
        attachments = {},
        deployed_this_round = false,
        stats = opts.stats or { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
        skills = opts.skills or { { name = "Spell Recall", level = 1 } },
    }
    EffectRegistry.register_unit_skills(uid)
    return uid
end

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("Phases discard-spell picker (Spell Recall)", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
        State._decision_auto_resolver = nil

        -- Register synthetic spell definitions for tests.
        _G.CARD_DB["NoTargetSpell"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
        _G.CARD_DB["TargetSpell"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
        _G.CARD_DB["ChampSpell"] = { card_type = "channel", rank = "champion", echo_cost = 5 }
        _G.CARD_DB["LegendarySpell"] = { card_type = "channel", rank = "legendary", echo_cost = 4 }
        _G.CARD_DB["NotASpell"] = { card_type = "unit", rank = "basic" }

        Spells.DEFINITIONS["NoTargetSpell"] = { effect = "test_no_target" }
        Spells.DEFINITIONS["TargetSpell"] = { effect = "test_with_target", target_filter = "enemies" }
        Spells.DEFINITIONS["ChampSpell"] = { effect = "test_champ" }
        Spells.DEFINITIONS["LegendarySpell"] = { effect = "test_legendary" }

        -- Resolver that records its invocation
        _G._test_no_target_calls = {}
        if Spells._resolvers then
            Spells._resolvers["test_no_target"] = function(_def, targets, player_key)
                table.insert(_G._test_no_target_calls, { targets = targets, player_key = player_key })
            end
            Spells._resolvers["test_with_target"] = function() end
            Spells._resolvers["test_champ"] = function() end
        end
    end)

    after_each(function()
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
        _G.CARD_DB["NoTargetSpell"] = nil
        _G.CARD_DB["TargetSpell"] = nil
        _G.CARD_DB["ChampSpell"] = nil
        _G.CARD_DB["LegendarySpell"] = nil
        _G.CARD_DB["NotASpell"] = nil
        if Spells.DEFINITIONS then
            Spells.DEFINITIONS["NoTargetSpell"] = nil
            Spells.DEFINITIONS["TargetSpell"] = nil
            Spells.DEFINITIONS["ChampSpell"] = nil
            Spells.DEFINITIONS["LegendarySpell"] = nil
        end
    end)

    it("_action_skill with Spell Recall + populated discard enters skill_pick_discard_spell mode", function()
        make_unit("recaller", "player1")
        State.players.player1.discard = { "NoTargetSpell", "TargetSpell", "ChampSpell", "LegendarySpell", "NotASpell" }
        Actions.begin_activation("recaller")

        Phases._action_skill("recaller", "Spell Recall")

        assert.are.equal("skill_pick_discard_spell", Phases._action_mode)
        assert.is_not_nil(State.pending_decision)
        assert.are.equal("action_select_skill_discard_spell", State.pending_decision.type)
        assert.are.equal("recaller", State.pending_decision.context.unit_id)
        assert.are.equal("Spell Recall", State.pending_decision.context.skill_name)
        local valid = State.pending_decision.context.valid_spells
        assert.is_not_nil(valid)
        -- Champion, legendary, and non-spell are filtered out per card text
        -- "basic/elite spell from any discard"; target and no-target basics
        -- remain.
        local names = {}
        for _, entry in ipairs(valid) do
            names[entry.name] = entry
        end
        assert.is_not_nil(names["NoTargetSpell"])
        assert.is_not_nil(names["TargetSpell"])
        assert.is_nil(names["ChampSpell"])
        assert.is_nil(names["LegendarySpell"])
        assert.is_nil(names["NotASpell"])
        assert.is_false(names["NoTargetSpell"].has_target)
        assert.is_true(names["TargetSpell"].has_target)
    end)

    it("picking a no-target spell calls its resolver and banishes the card", function()
        make_unit("recaller", "player1")
        State.players.player1.discard = { "NoTargetSpell" }
        Actions.begin_activation("recaller")
        local starting_ap = Actions.get_current_ap()

        Phases._action_skill("recaller", "Spell Recall")
        UI_Decision.resolve({ choice = "NoTargetSpell" })

        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_discard_spell_skill)
        assert.are.equal(0, #State.players.player1.discard)
        assert.are.equal(1, #State.players.player1.banish)
        assert.are.equal("NoTargetSpell", State.players.player1.banish[1])
        assert.are.equal(starting_ap - 2, Actions.get_current_ap())
        -- Resolver actually ran
        assert.is_true(#_G._test_no_target_calls >= 1)
        assert.are.equal("player1", _G._test_no_target_calls[1].player_key)
    end)

    -- Phase 2H-43 v2: target-needing recall opens a target picker chained
    -- after the discard picker (was: re-prompted with chat warning in v1).
    it("picking a target-needing spell opens an action_select_spell_target decision", function()
        make_unit("recaller", "player1")
        -- Provide a valid ally target (TargetSpell uses "enemies" filter, so add a player2 unit)
        make_unit("victim", "player2")
        State.players.player1.discard = { "TargetSpell" }
        Actions.begin_activation("recaller")
        local starting_ap = Actions.get_current_ap()

        Phases._action_skill("recaller", "Spell Recall")
        UI_Decision.resolve({ choice = "TargetSpell", from_player = "player1" })

        -- Picker mode cleared; AP not yet spent (waiting on target).
        -- Spell still in discard until target chosen + resolver runs.
        assert.is_not_nil(State.pending_decision)
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        assert.are.equal(1, #State.players.player1.discard)
        assert.are.equal(0, #State.players.player1.banish)
        assert.are.equal(starting_ap, Actions.get_current_ap())
    end)

    it("v2 full chain: pick target-needing spell → pick target → resolves + banishes", function()
        make_unit("recaller", "player1")
        make_unit("victim", "player2")
        State.players.player2.discard = { "TargetSpell" } -- recall from opponent's discard
        Actions.begin_activation("recaller")
        local starting_ap = Actions.get_current_ap()

        -- Mark target-spell resolver invocations
        _G._target_spell_calls = {}
        if Spells._resolvers then
            Spells._resolvers["test_with_target"] = function(_def, targets, player_key)
                table.insert(_G._target_spell_calls, { targets = targets, player_key = player_key })
            end
        end

        Phases._action_skill("recaller", "Spell Recall")
        UI_Decision.resolve({ choice = "TargetSpell", from_player = "player2" })
        -- Now a target picker should be pending.
        assert.are.equal("action_select_spell_target", State.pending_decision.type)
        -- Resolve with the victim as target_id.
        UI_Decision.resolve({ target_id = "victim" })

        -- Picker fully done; AP debited; opponent's spell banished.
        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_discard_spell_skill)
        assert.are.equal(0, #State.players.player2.discard)
        assert.are.equal(1, #State.players.player2.banish)
        assert.are.equal("TargetSpell", State.players.player2.banish[1])
        assert.are.equal(starting_ap - 2, Actions.get_current_ap())
        assert.is_true(#_G._target_spell_calls >= 1)
        -- Caster perspective: bearer plays the spell, so the inner resolver
        -- receives the bearer's owner (player1) as player_key — even though
        -- the card came from player2's discard.
        assert.are.equal("player1", _G._target_spell_calls[1].player_key)
        -- And the target list is the chosen unit
        assert.is_table(_G._target_spell_calls[1].targets)
        assert.are.equal("victim", _G._target_spell_calls[1].targets[1])
    end)

    it("cancel clears the picker mode and refunds AP (use_skill never ran)", function()
        make_unit("recaller", "player1")
        State.players.player1.discard = { "NoTargetSpell" }
        Actions.begin_activation("recaller")
        local starting_ap = Actions.get_current_ap()

        Phases._action_skill("recaller", "Spell Recall")
        assert.are.equal("skill_pick_discard_spell", Phases._action_mode)

        UI_Decision.resolve({ choice = "cancel" })

        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_discard_spell_skill)
        assert.are.equal(starting_ap, Actions.get_current_ap())
        assert.are.equal(1, #State.players.player1.discard)
        assert.are.equal(0, #State.players.player1.banish)
    end)

    it("empty discard or no eligible spells does not enter picker mode", function()
        make_unit("recaller", "player1")
        State.players.player1.discard = { "NotASpell", "ChampSpell" }
        Actions.begin_activation("recaller")

        Phases._action_skill("recaller", "Spell Recall")

        -- No picker queued because no eligible spells.
        assert.is_nil(Phases._action_mode)
        if State.pending_decision then
            assert.are_not.equal("action_select_skill_discard_spell", State.pending_decision.type)
        end
    end)

    -- Phase 2H-43 (Bug B fix): Spell Recall card text says "Play basic/elite
    -- spell from ANY discard" (docs/architecture/card_effects_tier_c.md:52).
    -- The picker must enumerate both players' discards, each entry tagged
    -- with from_player; the engine resolver already accepts targets[2] as
    -- from_player.
    it("enumerates BOTH players' discards with from_player tag", function()
        make_unit("recaller", "player1")
        State.players.player1.discard = { "NoTargetSpell" }
        State.players.player2.discard = { "TargetSpell" }
        Actions.begin_activation("recaller")

        Phases._action_skill("recaller", "Spell Recall")

        local valid = State.pending_decision.context.valid_spells
        local by_key = {}
        for _, e in ipairs(valid) do
            assert.is_not_nil(e.from_player, "every entry must carry a from_player tag")
            by_key[e.from_player .. "::" .. e.name] = e
        end
        assert.is_not_nil(by_key["player1::NoTargetSpell"], "own discard entry missing")
        assert.is_not_nil(by_key["player2::TargetSpell"], "opponent's discard entry missing")
    end)

    it("picking from opponent's discard banishes on opponent + spends bearer's AP", function()
        make_unit("recaller", "player1")
        State.players.player1.discard = {}
        State.players.player2.discard = { "NoTargetSpell" }
        Actions.begin_activation("recaller")
        local starting_ap = Actions.get_current_ap()

        Phases._action_skill("recaller", "Spell Recall")
        UI_Decision.resolve({ choice = "NoTargetSpell", from_player = "player2" })

        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_discard_spell_skill)
        assert.are.equal(0, #State.players.player2.discard)
        assert.are.equal(1, #State.players.player2.banish)
        assert.are.equal("NoTargetSpell", State.players.player2.banish[1])
        assert.are.equal(0, #State.players.player1.banish)
        assert.are.equal(starting_ap - 2, Actions.get_current_ap())
        assert.is_true(#_G._test_no_target_calls >= 1)
        -- Caster perspective: bearer plays the spell, so the inner resolver
        -- receives the bearer's owner as player_key (mirrors Spell Plunder,
        -- which plays the opponent's spell as the caster).
        assert.are.equal("player1", _G._test_no_target_calls[1].player_key)
    end)
end)
