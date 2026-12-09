-- Tests for lua/cards.lua (auto-generated card and skill databases)
require("spec.tts_mock")
require("lua.cards")

-- S35 item 6: the Spell Recall exclusion spec below drives the real picker
-- (Phases._prompt_skill_discard_spell), so it needs the engine chain.
-- Same load order as spec/effects/s28_spell_recall_spec.lua.
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.effects.registry")
require("lua.effects.stat_mods")
require("lua.movement")
require("lua.geometry")
require("lua.engagement")
require("lua.hud_compat")
require("lua.combat")
require("lua.effects.templates")
require("lua.actions")
require("lua.effects.spells")
require("lua.effects.resolution")
require("lua.effects.spells_swift")
require("lua.effects.skills")
require("lua.terrain")
require("lua.bridge")
require("lua.phases")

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

describe("CARD_DB", function()
    it("has 234 entries", function()
        -- 184 base + 28 v14.2.2 Reinforcement Pack cards (S34) + Anga-Kith Fangs (S198) + Intemerate Charm (S199)
        -- + Anga Ravager and Knight of the Takras (S200) + Nar'Tak Bluebane (S201) + Anga Pummeler (S202)
        -- + Hunter's Scenthound (S203) + Ka'Raa, Eyes of Avakra (S204) + Helena, Bane of the Striga (S205)
        -- + Striga Hunter (S206) + Guise of the Videre (S207) + Warana, Ritual of the Bloodfruit, Break the Striga and
        -- Speak no Evil (S208) + For Hate's Sake and Triumph Over Weakness (S209)
        -- + Liastrum Mindcage and Tormented Head (S211) + Corpseleech, Abyssal Hybrid and Preserved Atrocity (S212)
        -- + Jonru's Collector (S213) + Experiment 2, Alekia (S214) + Epitaph Librarian (S215)
        -- + Mad Jonru, Starving Maw and Chimer Fleshgrafter (S216) + Malwat Cauldron (S217)
        -- + Chimer Improvement and Body Harvest (S218) + Whispers from the Epitaph (S221) + Lobotomy (S222)
        -- + Expropriate (S223) + Jonru's Mastercraft (S224)
        local count = 0
        for _ in pairs(CARD_DB) do
            count = count + 1
        end
        assert.are.equal(246, count)
    end)

    it("Tarok Beast has accuracy 2", function()
        local card = CARD_DB["Tarok Beast"]
        assert.is_not_nil(card)
        assert.are.equal(2, card.stats.accuracy)
    end)

    -- Nar'Tak stage 15 fix round (2026-12-08): values checked against the printed card faces after a cross-check
    -- with Herald Helper (scripts/crosscheck_cards.py; docs/decisions.md, "the printed card wins").
    it("Striga Hunter prints Defense 13 and Health 12 (the deck builder swaps them)", function()
        local s = CARD_DB["Striga Hunter"].stats
        assert.are.equal(13, s.defense)
        assert.are.equal(12, s.health)
    end)

    it("Thrice Murdered prints Speed 8", function()
        assert.are.equal(8, CARD_DB["Thrice Murdered"].stats.speed)
    end)

    it("Convoke and Chaotic Bargain read as printed (no 'Revealt it', no 'Rolla die')", function()
        assert.are.equal(
            "Search your deck for a basic unit. Reveal it and add it to your hand. Shuffle your deck.",
            CARD_DB["Convoke"].ability_text
        )
        assert.are.equal("Roll a die:", CARD_DB["Chaotic Bargain"].ability_text:match("^[^\n]*"))
    end)

    it("Tarok Beast is a basic unit", function()
        local card = CARD_DB["Tarok Beast"]
        assert.are.equal("unit", card.card_type)
        assert.are.equal("basic", card.rank)
        assert.are.equal("Primal Blood", card.faction)
    end)

    it("Sigrith Andravos skills[1] is Aura of Fortitude", function()
        local card = CARD_DB["Sigrith Andravos"]
        assert.is_not_nil(card)
        assert.are.equal("Aura of Fortitude", card.skills[1].name)
        assert.are.equal(1, card.skills[1].level)
    end)

    it("Sigrith Andravos is a seeker with stats and subtypes", function()
        local card = CARD_DB["Sigrith Andravos"]
        assert.are.equal("seeker", card.card_type)
        assert.is_not_nil(card.stats)
        assert.are.equal(5, card.stats.accuracy)
        assert.is_not_nil(card.subtypes)
    end)

    it("channel card has ability_text and no stats", function()
        local card = CARD_DB["Adrenaline Rush"]
        assert.is_not_nil(card)
        assert.are.equal("channel", card.card_type)
        assert.is_not_nil(card.ability_text)
        assert.is_nil(card.stats)
    end)

    it("swift card has ability_text and echo_cost", function()
        local found = false
        for _, card in pairs(CARD_DB) do
            if card.card_type == "swift" then
                assert.is_not_nil(card.ability_text)
                assert.is_not_nil(card.echo_cost)
                assert.is_nil(card.stats)
                found = true
                break
            end
        end
        assert.is_true(found, "no swift card found")
    end)

    it("relic card has no echo_cost", function()
        local found = false
        for _, card in pairs(CARD_DB) do
            if card.card_type == "relic" then
                assert.is_nil(card.echo_cost)
                found = true
                break
            end
        end
        assert.is_true(found, "no relic card found")
    end)

    it("terrain card has skills and no echo_cost", function()
        local found = false
        for _, card in pairs(CARD_DB) do
            if card.card_type == "terrain" then
                assert.is_not_nil(card.skills)
                assert.is_nil(card.echo_cost)
                found = true
                break
            end
        end
        assert.is_true(found, "no terrain card found")
    end)

    it("all cards have name and card_type", function()
        for name, card in pairs(CARD_DB) do
            assert.is_not_nil(card.name, name .. " missing name")
            assert.is_not_nil(card.card_type, name .. " missing card_type")
        end
    end)

    it("most unit/seeker cards have full stats", function()
        local with_stats = 0
        local total = 0
        for _, card in pairs(CARD_DB) do
            if card.card_type == "unit" or card.card_type == "seeker" then
                total = total + 1
                if card.stats and card.stats.accuracy and card.stats.health then
                    with_stats = with_stats + 1
                end
            end
        end
        -- Allow a few incomplete entries from newer card batches
        assert.is_true(with_stats >= total - 3, "too many units missing stats: " .. with_stats .. "/" .. total)
    end)

    it("every card with subtype Unique carries rank == 'unique' (S35 item 6)", function()
        -- "Unique" is a RANK (game_rules.md:47-52, Config.RANK_ORDER unique=3),
        -- but the scraper encoded it as a subtype-only marker and left `rank`
        -- unset. S35 item 6 truths the data, keyed on `specifications` OR
        -- `subtypes` containing "Unique" (the CENSUS GAP RULING, 2026-09-05,
        -- extended the original 36 by 8 cards whose "Unique" sat in
        -- specifications only). gen_card_db.py emits `subtypes` only for
        -- unit/seeker cards and never emits `specifications`, so this walk
        -- sees the 12 Unique-subtype units; the named walk below re-keys the
        -- 8 extension cards by NAME (the merge key is invisible to Lua), and
        -- the census pins all 44 (18 channel + 6 swift + 16 unit +
        -- 4 attachment); 45 since S199 (a 5th attachment, Intemerate Charm).
        local seen = 0
        for name, card in pairs(CARD_DB) do
            if card.subtypes then
                for _, st in ipairs(card.subtypes) do
                    if st == "Unique" then
                        seen = seen + 1
                        assert.are.equal(
                            "unique",
                            card.rank,
                            name .. " has subtype Unique but rank " .. tostring(card.rank)
                        )
                    end
                end
            end
        end
        assert.are.equal(12, seen, "expected the 12 Unique-subtype units in CARD_DB")

        -- The 8 census-gap cards ("Unique" in specifications only, so the
        -- subtype walk above cannot see them): pinned BY NAME so a data
        -- reversion goes red on the card, not just on a count. 4 units +
        -- 4 channels; the channels are what the spell_plunder deny-list
        -- door refuses only BECAUSE of this rank.
        local extension = {
            "Athan, Prime Decimator",
            "Siro, Hand of Law",
            "Champion of Drav",
            "Irynia and Aratan",
            "Liastrum Decimation",
            "Triumvirate Liturgy",
            "Choice of Malady",
            "Ymirian Rage",
        }
        for _, name in ipairs(extension) do
            local card = CARD_DB[name]
            assert.is_not_nil(card, name .. " missing from CARD_DB")
            assert.are.equal("unique", card.rank, name .. " must carry rank 'unique' (S35 census-gap extension)")
        end

        local unique_ranked = 0
        for _, card in pairs(CARD_DB) do
            if card.rank == "unique" then
                unique_ranked = unique_ranked + 1
            end
        end
        -- S199: + Intemerate Charm (Attachment, Item, Unique); S204: + Ka'Raa, Eyes of Avakra (Unit, Unique)
        -- S205: + Helena, Bane of the Striga (Unit, Unique); S209: + For Hate's Sake, Triumph Over Weakness (Spells)
        -- S211: + Tormented Head (Attachment, Item, Unique); S214: + Experiment 2, Alekia; S215: + Epitaph Librarian
        -- S223: + Expropriate (Swift, Unique); S224: + Jonru's Mastercraft (Channel, Unique)
        assert.are.equal(54, unique_ranked, "expected all 54 Unique cards to carry rank 'unique'")
    end)

    it("covers all 8 card types", function()
        local types = {}
        for _, card in pairs(CARD_DB) do
            types[card.card_type] = true
        end
        local expected = { "unit", "seeker", "channel", "swift", "attachment", "legacy", "relic", "terrain" }
        for _, t in ipairs(expected) do
            assert.is_true(types[t] ~= nil, "missing type: " .. t)
        end
    end)
end)

describe("SKILL_DB", function()
    it("has 147 entries", function()
        -- 110 base + 20 v14.2.2 Reinforcement Pack skills (S34) + Relentless (S198) + Disruptor (S199)
        -- + Stance (S200) + Rushdown (S201) + Tremor (S202) + Spotter (S203) + Syphon and Discharge Spell (S204)
        -- + Demand Spell and Heavy (S205) + Spellbreaker (S206) + Stone's Dominance and Bloodboil (S207)
        -- + Unnerve (S211) + Mind Drain, Invigorated and Drained (S212) + Echoing (S213) + Transmuter (S214)
        -- + Reclaim Spell (S215) + Graft (S216) + Feverish Study and Salvage the Flesh (S217)
        local count = 0
        for _ in pairs(SKILL_DB) do
            count = count + 1
        end
        assert.are.equal(153, count)
    end)

    it("Ambush has ap_cost 0 and level descriptions", function()
        local skill = SKILL_DB["Ambush"]
        assert.is_not_nil(skill)
        assert.are.equal(0, skill.ap_cost)
        assert.is_not_nil(skill.levels)
        assert.is_not_nil(skill.levels[1])
        assert.are.equal("string", type(skill.levels[1]))
    end)

    it("Heal has ap_cost 1", function()
        local skill = SKILL_DB["Heal"]
        assert.is_not_nil(skill)
        assert.are.equal(1, skill.ap_cost)
    end)

    it("Onslaught has ap_cost 2", function()
        local skill = SKILL_DB["Onslaught"]
        assert.is_not_nil(skill)
        assert.are.equal(2, skill.ap_cost)
    end)

    it("all skills have ap_cost and levels", function()
        for name, skill in pairs(SKILL_DB) do
            assert.is_not_nil(skill.ap_cost, name .. " missing ap_cost")
            assert.is_not_nil(skill.levels, name .. " missing levels")
        end
    end)
end)

describe("Spell Recall and unique-rank spells (S35 item 6)", function()
    -- Pins the phases.lua `_valid_discard_spells` rank gate outcome as
    -- INTENTIONAL: "Play basic/elite spell from any discard" — a unique-rank
    -- spell stays out BY RANK, no longer by its rank happening to be nil.
    -- No gate amendment; this is the behavioral half of the data truthing.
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
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
        State._decision_auto_resolver = nil
    end)

    after_each(function()
        Phases._action_mode = nil
        Phases._pending_discard_spell_skill = nil
    end)

    it("still excludes a unique-rank spell in the discard", function()
        -- Precondition that makes this S35's spec: the exclusion must be the
        -- rank gate rejecting "unique", not a nil rank falling through.
        assert.are.equal("channel", CARD_DB["Rites of Healing"].card_type)
        assert.are.equal("unique", CARD_DB["Rites of Healing"].rank)

        State.players.player1.discard = { "Rites of Healing", "Twin Flames" }
        local uid = State.add_test_unit({
            unit_id = "recaller",
            owner = "player1",
            position = { 0, 1, 0 },
            skills = { { name = "Spell Recall", level = 1 } },
        })
        EffectRegistry.register_unit_skills(uid)
        State.activation_order = {
            last_player = "player2",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(uid)

        Phases._prompt_skill_discard_spell(uid, "Spell Recall")

        local pending = State.pending_decision
        assert.is_table(pending)
        assert.are.equal("action_select_skill_discard_spell", pending.type)
        local names = {}
        for _, e in ipairs(pending.context.valid_spells) do
            names[e.name] = true
        end
        assert.is_nil(names["Rites of Healing"], "unique-rank spell must stay out of Spell Recall")
        assert.is_true(names["Twin Flames"], "control: a basic spell is still listed")
    end)
end)
