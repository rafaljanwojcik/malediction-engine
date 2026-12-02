-- S30 wave 2: four defects found AFTER the build round -- one live in TTS, three
-- reported by the build agents as out-of-scope in the code they had just read.
--
-- W1 is the only one of the four that a human saw. Driving a real game from a
-- clean push through setup -> deploy, the engine HUD banner read
-- "Round: 1 | Phase: ACTION | P2 Turn" while the prompt directly beneath it read
-- "P1 Red -- FIRST ACTIVATION -- you hold initiative: who activates first?".
-- Both are true statements about different variables, and the player is told to
-- act by one and told it is not their turn by the other.
--
-- W2/W3 are the recall door's SUGAR branch, which S30's A2a left untouched
-- because the brief only asked for the slots branch. W4 is a hole in the walk
-- itself that no shipped def reaches yet, fenced here so it cannot ship silently
-- the first time a def is migrated carrying a def-level legality filter.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("effects.active_relics")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S30 wave 2", function()
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = opts.max_health or 20 },
            skills = opts.skills or {},
        }
        return uid
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        State.players.player1.echo = 30
        State.players.player2.echo = 30
        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Bridge.move_card_to_hand = function()
            return true
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- ============================================================
    -- W1. The HUD banner names State.active_player; the first-activator prompt
    --     is addressed to State.initiative. On the deploy -> action transition
    --     nothing writes active_player until start_action_phase, which runs
    --     AFTER this prompt is answered -- so for the whole life of the prompt
    --     the banner still carries whichever seat deployed last.
    --
    --     MEASURED LIVE 2026-08-16 on a clean push driven through the mod's own
    --     startup chain: banner "P2 Turn", prompt "P1 Red", pending player_key
    --     player1, State.active_player player2, State.initiative player1.
    -- ============================================================

    describe("W1 -- the first-activator prompt and the HUD banner", function()
        it("names the initiative holder as the active seat while the prompt is up", function()
            State.current_phase = "action"
            State.initiative = "player1"
            -- The leftover from deploy: player2 was the last active deployer.
            State.active_player = "player2"
            State.activation_order = { last_player = nil, player1_done = false, player2_done = false }

            Phases._prompt_first_activator()

            assert.is_not_nil(State.pending_decision, "the prompt must be up")
            assert.are.equal("action_first_activator", State.pending_decision.type)
            assert.are.equal(
                "player1",
                State.pending_decision.player_key,
                "the prompt is addressed to the initiative holder"
            )
            assert.are.equal(
                State.pending_decision.player_key,
                State.active_player,
                "the HUD banner reads State.active_player, so it must not contradict the seat being asked"
            )
        end)

        it("still leaves last_player nil so the Seize the Initiative window can open", function()
            -- The one thing that must NOT change. Actions.begin_activation gates
            -- that swift window on activation_order.last_player == nil; writing
            -- it here would produce the same activation order while silently
            -- disabling the window for the whole game, with nothing printed.
            State.current_phase = "action"
            State.initiative = "player2"
            State.active_player = "player1"
            State.activation_order = { last_player = nil, player1_done = false, player2_done = false }

            Phases._prompt_first_activator()

            assert.is_nil(State.activation_order.last_player, "last_player must stay nil")
            assert.are.equal("player2", State.active_player, "and the initiative holder is the active seat")
        end)
    end)

    -- ============================================================
    -- W2/W3. Phases._prompt_recall_spell_target's TARGET_FILTER branch. S30's
    --        A2a routed the slots branch through the walk and gave it an
    --        on_refused; the sugar branch beside it still had neither.
    -- ============================================================

    describe("W2/W3 -- the recall door's target_filter branch", function()
        ---Drive the WHOLE chain a seat drives -- action prompt, skill, discard
        ---picker, then the recall target picker -- rather than calling the door
        ---directly. That matters twice over:
        ---  * the picker mode is set by _prompt_skill_discard_spell, not by the
        ---    fixture, so a leaked teardown is observable at all;
        ---  * the action_choose_action prompt is DISPLACED when the discard
        ---    picker is raised, which is exactly the thing that decides whether
        ---    a refused render here is a freeze or merely untidy. Calling the
        ---    door directly answers a different question and I got a different
        ---    answer doing it.
        ---    ⚠️ S30 fix round: this used to say "displaced onto
        ---    State._decision_queue", which is NOT what happens and matters,
        ---    because it is the reason a refusal here is a freeze rather than a
        ---    tidy-up. State.set_pending_decision only rescues a displaced entry
        ---    that is `_queued` AND opted into `rescue_on_clobber`;
        ---    action_choose_action is raised plainly by Phases._prompt_action,
        ---    so it is DROPPED outright and nothing will ever re-raise it.
        ---The discard picker's answer shape is { choice = <spell>, from_player }
        ---(phases.lua's callback tests `choice.choice`); `{ card_name = ... }`
        ---silently falls through to its cancel tail and never reaches this door.
        local function seed_recall()
            local caster = make_unit("u1", "player1", { skills = { "Spell Recall" } })
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            EffectRegistry.register_unit_skills(caster)
            State.current_phase = "action"
            State.initiative = "player1"
            State.active_player = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            -- Twin Flames is target_filter-only, so it takes the sugar branch.
            State.players.player1.discard = { "Twin Flames" }
            Actions.begin_activation(caster)
            Phases._prompt_action()
            return caster
        end

        local function pick_twin_flames(caster)
            Phases._prompt_skill_discard_spell(caster, "Spell Recall")
            State.resolve_decision({ choice = "Twin Flames", from_player = "player1" })
        end

        it("W2: a refused render leaves the seat a prompt instead of freezing it", function()
            local caster = seed_recall()
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_target" then
                    error("simulated render fault")
                end
            end

            pick_twin_flames(caster)

            assert.is_not_nil(State.pending_decision, "a refused render must not strand the recall seat")
            assert.are.equal("action_choose_action", State.pending_decision.type)
        end)

        it("W2: and does not leak the picker mode this door owns", function()
            -- _prompt_skill_discard_spell deliberately leaves _action_mode set
            -- when it chains here and documents this function as the owner of
            -- the teardown. Every other exit clears it; the refusal path had no
            -- exit at all. A leaked "skill_pick_discard_spell" routes the
            -- player's next drag into a sub-flow that no longer exists.
            local caster = seed_recall()
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_target" then
                    error("simulated render fault")
                end
            end

            pick_twin_flames(caster)

            assert.is_nil(Phases._action_mode, "picker mode must not leak past a refused render")
            assert.is_nil(Phases._pending_discard_spell_skill, "nor may the pending skill")
        end)

        it("W3: a fault in the button painter still reaches set_pending_decision", function()
            -- Bridge.show_spell_target_buttons touches live TTS userdata, whose
            -- documented CLR/NRE class bypasses an unguarded call. Thrown from
            -- here it escaped BEFORE set_pending_decision, so no decision existed
            -- to refuse and no on_refused to recover through -- and because this
            -- door is only ever reached from inside a decision callback, that
            -- throw is swallowed by resolve_decision's pcall. The seat is left
            -- with the discard picker already cleared and nothing raised.
            -- Phases._prompt_spell_target pcalls the identical call for exactly
            -- this reason; this door did not.
            local caster = seed_recall()
            Bridge.show_spell_target_buttons = function()
                error("simulated CLR fault in the button painter")
            end

            pick_twin_flames(caster)

            assert.is_not_nil(State.pending_decision, "set_pending_decision must always be reached")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
        end)

        it("W3: a fault computing the target list hands the seat back cleanly", function()
            -- Distinct from "no valid targets" ON PURPOSE. The zero-length case
            -- re-opens the discard picker saying "choose a different spell",
            -- which would be a lie about a transient fault -- the exact
            -- indistinguishability _walk_target_slots' own header warns about.
            local caster = seed_recall()
            local saved = Phases._get_valid_spell_targets
            finally(function()
                Phases._get_valid_spell_targets = saved
            end)
            Phases._get_valid_spell_targets = function()
                error("simulated fault computing targets")
            end

            pick_twin_flames(caster)

            assert.is_not_nil(State.pending_decision, "a compute fault must not strand the seat")
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.is_nil(Phases._action_mode, "and must not leak the picker mode either")
        end)
    end)

    -- ============================================================
    -- W4. The walk's per-slot `synth` carried only the SLOT's legality filters.
    --     A def that declares faction_filter / rank_filter / card_type_exclude
    --     at DEF level keeps them on the sugar path (_get_valid_spell_targets
    --     reads def.*) and silently loses them on the walk path -- the same
    --     "one card, two rules" shape S30 exists to close, one level down.
    --     No shipped def reaches it yet; this fences it before one does.
    -- ============================================================

    describe("W4 -- def-level legality filters on the walk path", function()
        local PROBE = "S30 def-level filter probe"

        local function seed_probe(extra)
            make_unit("u1", "player1", { card_name = "Valcarist Priest" })
            make_unit("e1", "player2", { card_name = "Citadel Crossbowman", health = 10, max_health = 10 })
            make_unit("e2", "player2", { card_name = "Sigrith Andravos", health = 10, max_health = 10 })
            State.current_phase = "action"
            State.initiative = "player1"
            State.active_player = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation("u1")

            local def = {
                spell_type = "channel",
                echo_cost = 1,
                effect = "damage",
                damage = 1,
                -- The sugar is kept exactly as every migrated def keeps it.
                target_filter = "enemies",
                target_slots = { { kind = "unit", filter = "enemies", prompt = PROBE } },
            }
            for k, v in pairs(extra or {}) do
                def[k] = v
            end
            Spells.DEFINITIONS[PROBE] = def
            table.insert(State.players.player1.hand, PROBE)
            -- S31 finding 1 (the _action_spell pre-check). These four tests
            -- used to register a def and a hand card but NO CARD_DB row, so the
            -- cast they drive was never legal -- `Spells.can_play_spell` refuses
            -- it with "card not found in database". They passed only because
            -- _action_spell raised its picker BEFORE consulting can_play_spell;
            -- the pre-check now runs first, and without a row the walk correctly
            -- never starts. The probe therefore needs the same synthetic CARD_DB
            -- row spec/bridge_spec.lua already gives its synthetic cards.
            --
            -- ⚠️ DO NOT "fix" a future failure here by deleting the pre-check.
            -- What changed was the fixture, not the rule: the rule is that an
            -- illegal cast raises no prompt (fenced in
            -- spec/s31_closeout_spec.lua).
            CARD_DB[PROBE] = { name = PROBE, card_type = "channel", echo_cost = 1 }
            return def
        end

        local function offered_ids()
            local ids = {}
            for _, t in ipairs(((State.pending_decision or {}).context or {}).valid_targets or {}) do
                table.insert(ids, type(t) == "table" and t.unit_id or t)
            end
            table.sort(ids)
            return ids
        end

        after_each(function()
            Spells.DEFINITIONS[PROBE] = nil
            CARD_DB[PROBE] = nil
        end)

        it("honours a def-level card_type_exclude", function()
            -- CARD_DB card_type of "Sigrith Andravos" is "seeker"; "Citadel
            -- Crossbowman" is "unit". Both are enemies of player1, so slot 1's
            -- own filter cannot tell them apart -- only the def-level exclude can.
            assert.are.equal("seeker", CARD_DB["Sigrith Andravos"].card_type)
            assert.are.equal("unit", CARD_DB["Citadel Crossbowman"].card_type)
            seed_probe({ card_type_exclude = "seeker" })

            Phases._action_spell("player1", PROBE)

            assert.is_not_nil(State.pending_decision, "the walk must raise slot 1")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            assert.are.same({ "e1" }, offered_ids(), "the seeker must not be offered on the walk path")
        end)

        it("honours a def-level rank_filter", function()
            -- S30 fix round F5(a). REWRITTEN because the old shape was VACUOUS.
            -- MEASURED: replacing the loop's only assertion with
            -- `assert.is_true(false)` still gave 9/0 -- the loop body never ran.
            -- The old filter value was `elite`, and neither seeded enemy is
            -- elite (`Citadel Crossbowman` is basic, `Sigrith Andravos` is
            -- legendary), so the walk took its no-candidates abort and
            -- offered_ids() returned {}. Green meant "the walk raised nothing",
            -- which is indistinguishable from a broken filter propagation, or
            -- from a throw.
            --
            -- `legendary` leaves exactly e2 legal, so the assertion can take the
            -- strong positive form its two siblings already use.
            assert.are.equal("basic", CARD_DB["Citadel Crossbowman"].rank)
            assert.are.equal("legendary", CARD_DB["Sigrith Andravos"].rank)
            seed_probe({ rank_filter = "legendary" })

            Phases._action_spell("player1", PROBE)

            assert.is_not_nil(State.pending_decision, "the walk must raise slot 1")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            assert.are.same({ "e2" }, offered_ids(), "only the rank the def names may be offered on the walk path")
        end)

        it("honours a def-level faction_filter, which matches a SUBTYPE as well as a faction", function()
            -- S30 fix round F7. MEASURED: reverting ONLY the
            -- `faction_filter ... or def.faction_filter` fallback left the full
            -- suite green, while its rank twin DID redden -- so of the three
            -- legality filters W4 forwards, one had no cover at all.
            --
            -- Not interchangeable with the rank case. Spells.passes_faction_filter
            -- matches an exact FACTION *or* a SUBTYPE, and the one shipped user
            -- (Mend the Dead) filters on "Fallen", which is a SUBTYPE. So the
            -- fixture pairs an ally whose faction is "Legion of the Fallen" AND
            -- whose subtypes carry "Fallen" with one that is neither -- the
            -- exact case an exact-faction-only reimplementation gets wrong.
            assert.is_true(EffectRegistry.card_has_subtype(CARD_DB["Dead-at-Arms"], "Fallen"))
            assert.are.equal("Legion of the Fallen", CARD_DB["Dead-at-Arms"].faction)
            -- Valcarist Priest DOES carry a subtype ("Human"), just not this one
            -- -- so the negative half tests the subtype MATCH, not the absence
            -- of a subtypes table.
            assert.is_false(EffectRegistry.card_has_subtype(CARD_DB["Valcarist Priest"], "Fallen"))
            seed_probe({
                faction_filter = "Fallen",
                target_filter = "allies",
                target_slots = { { kind = "unit", filter = "allies", prompt = PROBE } },
            })
            make_unit("a1", "player1", { card_name = "Dead-at-Arms" })
            make_unit("a2", "player1", { card_name = "Valcarist Priest" })

            Phases._action_spell("player1", PROBE)

            assert.is_not_nil(State.pending_decision, "the walk must raise slot 1")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            assert.are.same({ "a1" }, offered_ids(), "only the subtype-carrying ally may be offered on the walk path")
        end)

        it("lets the slot override the def, so a slot filter still wins", function()
            -- The precedence contract: slot first, def as the fallback. Without
            -- this half, adding the fallback would make a slot that deliberately
            -- narrows differently from its parent unenforceable.
            local def = seed_probe({ card_type_exclude = "seeker" })
            def.target_slots[1].card_type_exclude = "unit"

            Phases._action_spell("player1", PROBE)

            assert.are.same({ "e2" }, offered_ids(), "the SLOT's exclude wins over the def's")
        end)
    end)
end)
