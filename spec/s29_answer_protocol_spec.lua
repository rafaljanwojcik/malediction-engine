-- S29: the typed multi-slot answer protocol.
--
-- Every test here drives the REAL seat path: Phases._action_spell(pk, name, nil)
-- and then answers each pending decision the way a click would. That is the
-- whole point. Every pre-existing spec for these five spells calls
-- Spells.play_spell with a hand-built targets array (spells_spec.lua:1561,
-- :2806, :3714, :3762, ...), which bypasses Phases._action_spell entirely --
-- which is precisely why five printed cards have been broken for months with a
-- fully green suite.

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
require("phases")
require("terrain")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S29 answer protocol", function()
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 5,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = opts.attachments or {},
            attachment_guids = opts.attachment_guids or {},
            deployed_this_round = false,
            -- stats.hp MUST agree with max_health. A fixture where they
            -- disagree looks harmless until an attachment granting Max Health
            -- triggers a stat recompute, which resets health from stats.hp --
            -- and then a damage assertion is measuring the recompute, not the
            -- damage.
            stats = opts.stats or {
                acc = 3,
                pow = "3/1",
                rng = 0,
                spd = 4,
                def = 3,
                hp = opts.max_health or 20,
            },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Answer the decision currently on screen, the way a seat click would.
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Cast a spell the way a seat does: the card is in hand, and the cast goes
    ---through Phases._action_spell with NO targets. Spells.can_play_spell
    ---requires the card in hand (spells.lua:628), so a spec that skips this is
    ---measuring a refusal, not the protocol.
    local function cast(pk, card_name)
        State.players[pk].hand = { card_name }
        Phases._action_spell(pk, card_name, nil)
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = nil, player1_done = false, player2_done = false }
        Bridge._unit_buttons = {}
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry. Stub them; the protocol under test is
        -- the answer composition, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        State.players.player1.echo = 30
        State.players.player2.echo = 30
    end)

    -- ============================================================
    -- 1. Demanifest / Duplicate -- the smoke test. No filter today,
    --    so no picker ever opens and the cast is a full-price no-op.
    -- ============================================================

    describe("single-slot spells that never opened a picker", function()
        it("Demanifest opens a target picker instead of silently doing nothing", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2")
            Actions.begin_activation(caster)

            cast("player1", "Demanifest")

            assert.is_not_nil(State.pending_decision, "Demanifest must raise a target picker")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
        end)

        it("Demanifest returns the picked enemy to hand", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { card_name = "Citadel Crossbowman" })
            Actions.begin_activation(caster)

            cast("player1", "Demanifest")
            answer({ target_id = "e1" })

            assert.is_nil(State.units["e1"], "the demanifested unit must leave the battlefield")
        end)

        it("Demanifest does not offer a Seeker, whose resolver would refuse it", function()
            -- The resolver guards on card.card_type == "seeker" (spells.lua:2283)
            -- and returns silently. At 6 echo -- the most expensive channel in
            -- the game -- a paintable-but-dead target is the worst case.
            local caster = make_unit("u1", "player1")
            make_unit("seek", "player2", { card_name = "Sigrith Andravos" })
            make_unit("e1", "player2", { card_name = "Citadel Crossbowman" })
            Actions.begin_activation(caster)

            cast("player1", "Demanifest")

            local offered = {}
            for _, entry in ipairs(State.pending_decision.context.valid_targets or {}) do
                offered[entry.unit_id] = true
            end
            assert.is_true(offered["e1"], "a normal enemy must be offered")
            assert.is_nil(offered["seek"], "a Seeker must not be offered to Demanifest")
        end)

        it("Duplicate opens a target picker restricted to the caster's own units", function()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1")
            make_unit("e1", "player2")
            Actions.begin_activation(caster)

            cast("player1", "Duplicate")

            assert.is_not_nil(State.pending_decision, "Duplicate must raise a target picker")
            local offered = {}
            for _, entry in ipairs(State.pending_decision.context.valid_targets or {}) do
                offered[entry.unit_id] = true
            end
            assert.is_true(offered["a1"], "an owned ally must be offered")
            assert.is_nil(offered["e1"], "an enemy must not be offered -- the deck searched is the caster's own")
        end)
    end)

    -- ============================================================
    -- 2. Rites of Healing -- the acceptance test for the whole protocol.
    --    Today the picker DOES open, the player pays 4 echo, and the unit
    --    id lands in the mode slot so nobody is healed.
    -- ============================================================

    describe("Rites of Healing (mode slot)", function()
        it("asks for a mode before asking for allies", function()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")

            assert.is_not_nil(State.pending_decision, "a prompt must be raised")
            assert.are.equal(
                "action_select_spell_slot_mode",
                State.pending_decision.type,
                "the FIRST question must be the mode, not a unit -- targets[1] is read as a mode string"
            )
        end)

        it("single mode heals one ally 10", function()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")
            answer({ card_name = "single" })
            answer({ target_id = "a1" })

            assert.are.equal(15, State.units["a1"].health, "the ally must actually be healed 10")
        end)

        it("multi mode heals up to three allies 5 each", function()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            make_unit("a2", "player1", { health = 5, max_health = 20 })
            make_unit("a3", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")
            answer({ card_name = "multi" })
            answer({ targets = { "a1", "a2", "a3" } })

            assert.are.equal(10, State.units["a1"].health)
            assert.are.equal(10, State.units["a2"].health)
            assert.are.equal(10, State.units["a3"].health)
        end)

        it("multi mode offers a cap of three, matching the resolver's own clamp", function()
            -- The resolver iterates i = 2, math.min(4, #targets) -- three allies.
            -- A picker that let a player select four would silently drop one.
            local caster = make_unit("u1", "player1")
            for i = 1, 5 do
                make_unit("a" .. i, "player1", { health = 5, max_health = 20 })
            end
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")
            answer({ card_name = "multi" })

            assert.are.equal(3, State.pending_decision.context.max_targets, "multi mode caps at three allies")
        end)

        it("charges echo only once, for the whole slot walk", function()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)
            State.players.player1.echo = 10

            cast("player1", "Rites of Healing")
            answer({ card_name = "single" })
            answer({ target_id = "a1" })

            assert.are.equal(6, State.players.player1.echo, "Rites of Healing costs 4 -- once, not per slot")
        end)
    end)

    -- ============================================================
    -- 3. Shatter -- the item slot, and reflow's first reachable caller.
    -- ============================================================

    describe("Shatter (item slot)", function()
        it("asks which item after the enemy is chosen", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Amulet of Vigor")

            cast("player1", "Shatter")
            answer({ target_id = "e1" })

            assert.is_not_nil(State.pending_decision, "an item slot must follow the unit slot")
            assert.are.equal("action_select_spell_slot_item", State.pending_decision.type)
        end)

        it("strips the chosen item and discards it", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Amulet of Vigor")

            cast("player1", "Shatter")
            answer({ target_id = "e1" })
            answer({ card_name = "Amulet of Vigor" })

            local still_equipped = false
            for _, name in ipairs(State.units["e1"].attachments or {}) do
                if name == "Amulet of Vigor" then
                    still_equipped = true
                end
            end
            assert.is_false(still_equipped, "the item must come off the unit")

            local in_discard = false
            for _, name in ipairs(State.players.player2.discard or {}) do
                if name == "Amulet of Vigor" then
                    in_discard = true
                end
            end
            assert.is_true(in_discard, "the stripped item must land in its owner's discard")
        end)

        it("still deals its 2 damage", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            -- Scout's Boots grants Hit and Run: no health and no defence term,
            -- so the 2 damage is the only thing moving this number.
            EffectRegistry.equip_attachment("e1", "Scout's Boots")

            cast("player1", "Shatter")
            answer({ target_id = "e1" })
            -- Pin the intermediate state: without this the test is green with
            -- the whole S29 protocol disabled, because Shatter keeps
            -- target_filter and the OLD one-slot path deals the same 2 damage.
            assert.are.equal("action_select_spell_slot_item", State.pending_decision.type)
            answer({ card_name = "Scout's Boots" })

            assert.are.equal(8, State.units["e1"].health)
        end)

        it("offers every non-relic item the target carries", function()
            local caster = make_unit("u1", "player1")
            -- Two item slots requires Man-at-Arms (_slot_caps, phases.lua):
            -- every other unit caps at one item, so a two-item fixture without
            -- it is a board state no game can produce.
            make_unit("e1", "player2", { health = 10, max_health = 10, skills = { "Man-at-Arms" } })
            Actions.begin_activation(caster)
            EffectRegistry.register_unit_skills("e1")
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            EffectRegistry.equip_attachment("e1", "Winged Sandals")

            cast("player1", "Shatter")
            answer({ target_id = "e1" })

            local offered = {}
            for _, entry in ipairs(State.pending_decision.context.options or {}) do
                offered[entry.value or entry] = true
            end
            assert.is_true(offered["Scout's Boots"], "first item must be offered")
            assert.is_true(offered["Winged Sandals"], "second item must be offered")
        end)

        it("skips the item slot entirely when the target carries nothing", function()
            -- Card text is "deal 2 damage AND destroy one of its equipped items".
            -- With no items the spell must degrade to plain damage rather than
            -- stalling on an empty picker.
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)

            cast("player1", "Shatter")
            answer({ target_id = "e1" })

            assert.are.equal(8, State.units["e1"].health, "damage must still land")
            if State.pending_decision then
                assert.are_not.equal(
                    "action_select_spell_slot_item",
                    State.pending_decision.type,
                    "no item slot may be raised for a target carrying no items"
                )
            end
        end)
    end)

    -- ============================================================
    -- 3b. The UI half. A decision type with no branch in
    --     UI_Decision.show is not hung -- it prints a refusal, returns
    --     false, and main.lua REFUSES it, so the cast silently unwinds
    --     and no player can answer. Engine-only coverage would miss that
    --     entirely, which is the S24 Stage 8 failure exactly.
    -- ============================================================

    describe("the slot prompts actually render", function()
        it("a mode slot has a render branch", function()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")

            assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type)
            assert.is_true(
                UI_Decision.show(State.pending_decision),
                "UI_Decision.show must MATCH the mode slot type -- false means the prompt is refused and lost"
            )
        end)

        it("an item slot has a render branch", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")

            cast("player1", "Shatter")
            answer({ target_id = "e1" })

            assert.are.equal("action_select_spell_slot_item", State.pending_decision.type)
            assert.is_true(
                UI_Decision.show(State.pending_decision),
                "UI_Decision.show must MATCH the item slot type -- false means the prompt is refused and lost"
            )
        end)

        it("both slot types can be declined from the HUD button", function()
            -- A card-pick type carries the bare string "decline" in slot 1 of
            -- DECISION_BTN_CHOICES. Without a row BOTH HUD buttons are dead
            -- (onDecisionBtn1 gates on `choices and choices[1]`), leaving a
            -- panel with no exit affordance.
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")
            assert.is_not_nil(State.pending_decision)

            -- Declining must cancel the whole walk, not cast a half-composed spell.
            answer("decline")
            assert.are.equal(5, State.units["a1"].health, "a declined walk must heal nobody")
        end)
    end)

    -- ============================================================
    -- 4. Spell Recall arity -- the picker collects N and the callback
    --    reads [1]. The player watches "2/2 selected" and one enemy burns.
    -- ============================================================

    describe("Spell Recall arity", function()
        it("a recalled Twin Flames damages BOTH chosen enemies", function()
            local caster = make_unit("u1", "player1", { skills = { "Spell Recall" } })
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            EffectRegistry.register_unit_skills(caster)
            State.players.player1.discard = { "Twin Flames" }
            Actions.begin_activation(caster)

            Phases._prompt_recall_spell_target(caster, "Spell Recall", "Twin Flames", "player1")
            answer({ targets = { "e1", "e2" } })

            assert.are.equal(8, State.units["e1"].health, "first chosen enemy must take 2")
            assert.are.equal(8, State.units["e2"].health, "second chosen enemy must ALSO take 2")
        end)
    end)

    -- ============================================================
    -- 5. Regression: the spells that already worked must not change.
    --    target_filter / max_targets stay as one-slot sugar.
    -- ============================================================

    describe("regression -- one-slot sugar is untouched", function()
        it("a plain single-target channel still resolves on one click", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { card_name = "Citadel Crossbowman" })
            Actions.begin_activation(caster)

            cast("player1", "Dark Bindings")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            answer({ target_id = "e1" })

            assert.is_true(State.units["e1"].exhausted, "Dark Bindings must still exhaust its target")
        end)

        it("Twin Flames still damages two enemies on a direct cast", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            make_unit("e2", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)

            cast("player1", "Twin Flames")
            answer({ targets = { "e1", "e2" } })

            assert.are.equal(8, State.units["e1"].health)
            assert.are.equal(8, State.units["e2"].health)
        end)

        it("a genuinely target-less channel still casts with no picker at all", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)

            cast("player1", "Death's Call")

            if State.pending_decision then
                assert.are_not.equal("action_select_spell_target", State.pending_decision.type)
                assert.are_not.equal("action_select_spell_slot_mode", State.pending_decision.type)
            end
        end)
    end)
    -- ============================================================
    -- 6. Review round. Every test below reddens a mutation the
    --    adversarial review demonstrated the first 21 could not see.
    -- ============================================================

    describe("review round -- defects the first pass missed", function()
        ---The hook lua/main.lua:385 installs in the real game. Without it
        ---UI_Decision.show never runs during a walk, so _show_card_pick_panel
        ---never runs, so CARD_PICK_TYPES[type] is never registered, so the
        ---slot-click gate is never exercised -- which is exactly why two
        ---mutations that break the ONLY button on a 4-echo card survived the
        ---first 21 tests. Bridge.switch_seat_for_player is deliberately
        ---omitted: main.lua calls it bare and it touches live TTS userdata.
        local function install_render_hook()
            State._on_pending_decision = function(d)
                if UI_Decision.show(d) == false then
                    State.clear_pending_decision()
                end
            end
        end

        after_each(function()
            State._on_pending_decision = nil
        end)

        it("Demanifest on the caster's own active unit leaves the seat with a prompt", function()
            -- BLOCKER, created by this session's own diff. Demanifest gained
            -- target_filter = "any_unit", which paints the active unit; the
            -- resolver then deletes it via Spells._return_unit_to_hand, which
            -- (unlike Combat's defeat path) never cleared State.current_activation.
            -- The handoff then returns false, _prompt_action early-returns, and
            -- the seat is left with no prompt, no queue entry and no error.
            local caster = make_unit("u1", "player1")
            make_unit("a2", "player1")
            Actions.begin_activation(caster)

            cast("player1", "Demanifest")
            answer({ target_id = "u1" })

            assert.is_nil(State.units["u1"], "the unit must still be returned to hand")
            assert.is_nil(
                State.current_activation,
                "deleting the ACTIVE unit must tear its activation down, or _prompt_action returns silently"
            )
            assert.is_not_nil(
                State.pending_decision,
                "the seat must be left holding a prompt -- this is the freeze the blocker describes"
            )
        end)

        it("Duplicate does not offer the caster's own Seeker", function()
            -- A deployed Seeker is never in State.players[pk].deck, so
            -- Phases._remove_from_deck always misses and the resolver hits its
            -- `return -- no copy in deck, graceful fail`. 5 echo, no unit, and
            -- nothing printed. This is the same class card_type_exclude was
            -- invented for eleven lines above, in the same diff.
            local caster = make_unit("u1", "player1", { card_name = "Citadel Crossbowman" })
            make_unit("sk", "player1", { card_name = "Sigrith Andravos" })
            Actions.begin_activation(caster)

            cast("player1", "Duplicate")

            local offered = {}
            for _, entry in ipairs(State.pending_decision.context.valid_targets or {}) do
                offered[entry.unit_id] = true
            end
            assert.is_true(offered["u1"], "a normal owned ally must be offered")
            assert.is_nil(offered["sk"], "the caster's own Seeker is a categorically dead pick")
        end)

        it("Shatter offers only enemies in its unit slot", function()
            -- Slot 2's exclude_relics was fenced; slot 1's filter was not.
            -- Mutating it to "any_unit" offered the caster's own ally AND the
            -- caster itself, for 2 damage plus an item destroy, with 4333
            -- assertions green.
            local caster = make_unit("u1", "player1")
            make_unit("ally2", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)

            cast("player1", "Shatter")

            local offered = {}
            for _, entry in ipairs(State.pending_decision.context.valid_targets or {}) do
                offered[entry.unit_id] = true
            end
            assert.is_true(offered["e1"], "the enemy must be offered")
            assert.is_nil(offered["ally2"], "an ally must never be offered to Shatter")
            assert.is_nil(offered["u1"], "the caster itself must never be offered to Shatter")
        end)

        it("Shatter never offers a relic -- the card says items", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            EffectRegistry.equip_attachment("e1", "Boots of Celerity") -- card_type "relic"

            cast("player1", "Shatter")
            answer({ target_id = "e1" })

            local offered = {}
            for _, e in ipairs(State.pending_decision.context.options or {}) do
                offered[e.value] = true
            end
            assert.is_true(offered["Scout's Boots"], "the item must be offered")
            assert.is_nil(offered["Boots of Celerity"], "a relic must never be offered to Shatter")
        end)

        it("single mode caps the ally slot at exactly one", function()
            local caster = make_unit("u1", "player1")
            for i = 1, 4 do
                make_unit("a" .. i, "player1", { health = 5, max_health = 20 })
            end
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")
            answer({ card_name = "single" })

            assert.are.equal(
                1,
                State.pending_decision.context.max_targets,
                "single mode heals ONE ally; a cap of 3 would render 0/3 and drop two picks"
            )
        end)

        it("declining a mode slot from the HUD button returns the seat and charges nothing", function()
            install_render_hook()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)
            State.players.player1.echo = 10

            cast("player1", "Rites of Healing")
            assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type)

            onDecisionBtn1(nil)

            assert.is_not_nil(State.pending_decision, "declining must leave a prompt, not a dead seat")
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(10, State.players.player1.echo, "a declined walk must charge nothing")
        end)

        it("a real slot click drives the mode panel end to end", function()
            -- panel -> onSwiftReactionBtn1Click -> UI_Decision.resolve({card_name})
            -- -> the walk's allow-list. This is the only test that exercises
            -- CARD_PICK_TYPES registration and the _card_pick_values map.
            install_render_hook()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)

            cast("player1", "Rites of Healing")
            onSwiftReactionBtn1Click(nil)

            assert.is_not_nil(State.pending_decision)
            assert.are.equal(
                "action_select_spell_target",
                State.pending_decision.type,
                "clicking slot 1 of the mode panel must advance the walk to the ally slot"
            )
        end)

        it("a real slot click drives the item panel end to end", function()
            install_render_hook()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")

            cast("player1", "Shatter")
            answer({ target_id = "e1" })
            assert.are.equal("action_select_spell_slot_item", State.pending_decision.type)

            onSwiftReactionBtn1Click(nil)

            local still = false
            for _, n in ipairs(State.units["e1"].attachments or {}) do
                if n == "Scout's Boots" then
                    still = true
                end
            end
            assert.is_false(still, "a real click on the item panel must strip the item")
        end)

        it("an answer that is not on the option list cancels instead of casting", function()
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)
            State.players.player1.echo = 10

            cast("player1", "Rites of Healing")
            answer({ card_name = "nonsense" })

            -- The load-bearing assertion. Echo and health are the SAME in both
            -- branches -- accepting the junk value does not cast, it advances
            -- the walk to the next slot, which has not charged anyone yet. So
            -- only the decision type can tell "cancelled" from "now composing
            -- a spell around a mode that does not exist". Verified unfenced
            -- without this line: deleting the allow-list check left the whole
            -- 4333-test suite green.
            assert.are.equal(
                "action_choose_action",
                State.pending_decision.type,
                "a junk answer must CANCEL the walk, not advance it to the next slot"
            )
            assert.are.equal(10, State.players.player1.echo, "a junk answer must not cast the spell")
            assert.are.equal(5, State.units["a1"].health)
        end)

        it("an empty pick on a mandatory unit slot cancels instead of casting a half-composed spell", function()
            -- Not reachable by a human click today (onDecisionBtn1 refuses a
            -- zero-length submission) but reachable by any programmatic driver
            -- -- which is exactly what Stage 3's bot is.
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)
            State.players.player1.echo = 10

            cast("player1", "Rites of Healing")
            answer({ card_name = "multi" })
            answer({ targets = {} })

            assert.are.equal(10, State.players.player1.echo, "an empty pick must not spend echo")
            assert.are.equal(5, State.units["a1"].health, "and must heal nobody")
        end)

        it("an unknown slot kind aborts instead of casting", function()
            local orig = Spells.DEFINITIONS["Rites of Healing"].target_slots
            Spells.DEFINITIONS["Rites of Healing"].target_slots = {
                { kind = "die_value", prompt = "not implemented yet" },
            }
            local caster = make_unit("u1", "player1")
            make_unit("a1", "player1", { health = 5, max_health = 20 })
            Actions.begin_activation(caster)
            State.players.player1.echo = 10

            cast("player1", "Rites of Healing")

            Spells.DEFINITIONS["Rites of Healing"].target_slots = orig
            assert.are.equal(10, State.players.player1.echo, "an unauthorable slot kind must not cast at full price")
        end)

        it("a refused render mid-walk hands the seat back rather than stranding it", function()
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)
            EffectRegistry.equip_attachment("e1", "Scout's Boots")
            State.players.player1.echo = 10

            -- Simulate the documented CLR/NRE render-fault class on the SECOND
            -- slot, after the player has already answered the first.
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_item" then
                    error("simulated render fault")
                end
            end

            cast("player1", "Shatter")
            answer({ target_id = "e1" })

            assert.is_not_nil(
                State.pending_decision,
                "a render fault at slot 2 must not strand a half-answered walk with no prompt"
            )
        end)

        it("a leading optional slot with no candidates aborts instead of recursing", function()
            -- finish() hands `answers` back to _action_spell, whose
            -- target_slots branch is tested FIRST -- so an empty array
            -- re-enters the walk synchronously. Measured as a stack overflow,
            -- not the "infinite re-prompt" the original comment claimed.
            -- Unreachable with the shipped defs; reachable the moment an
            -- author marks a LEADING slot optional, which is the documented
            -- pattern for the remaining spells.
            local def = Spells.DEFINITIONS["Shatter"]
            local orig = def.target_slots
            def.target_slots = {
                { kind = "unit", filter = "enemies", optional = true, prompt = "leading optional" },
            }
            local caster = make_unit("u1", "player1")
            Actions.begin_activation(caster)
            State.players.player1.echo = 10

            -- No player2 unit exists, so slot 1 yields no candidates, is
            -- skipped as optional, and finish() sees an empty answers array.
            local ok = pcall(cast, "player1", "Shatter")

            def.target_slots = orig
            assert.is_true(ok, "an empty slot walk must abort, not overflow the stack")
            assert.are.equal(10, State.players.player1.echo, "and must not cast at full price")
        end)

        it("the spell-target decision still identifies the spell by its real name", function()
            -- The walk passes slot.prompt in _prompt_spell_target's card_name
            -- parameter, which lands verbatim in context.card_name. Every other
            -- raiser of this type puts a genuine CARD_DB key there.
            local caster = make_unit("u1", "player1")
            make_unit("e1", "player2", { health = 10, max_health = 10 })
            Actions.begin_activation(caster)

            cast("player1", "Shatter")

            assert.are.equal(
                "Shatter",
                State.pending_decision.context.card_name,
                "context.card_name must stay a CARD_DB key, not a decorated prompt string"
            )
        end)
    end)
end)
