require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
-- Actions.execute_granted_attack consumes its grant via Spells.
require("effects.spells")
-- S24 Stage 2: the _resolve_free_attack refusal is pinned END-TO-END through
-- the real retaliation-Cleave chain (Combat.resolve_retaliation -> kill ->
-- Phases._drain_retaliation_cleave -> Actions._resolve_free_attack), so the
-- real drain — not a stub — has to be loaded. combat.lua's Cleave injection
-- gates on `Phases and Phases._drain_retaliation_cleave` being present.
require("phases")
-- S24 Stage 5: the granted-move emitters are pinned against the REAL
-- asynchronous on_move_resolved handler (the Hazardous terrain tick), not a
-- hand-rolled stand-in — a fake handler cannot show that the shipped one
-- actually defers. Requiring it here also makes the load order deterministic
-- under `busted --shuffle` instead of depending on terrain_spec having run.
require("terrain")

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

describe("Actions", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
    end)

    -- =========================================================
    -- can_activate
    -- =========================================================

    describe("can_activate", function()
        it("valid: refreshed unit, correct player, action phase", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            local result = Actions.can_activate("u1")
            assert.is_true(result.valid)
        end)

        it("invalid: not action phase", function()
            State.current_phase = "deploy"
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            local result = Actions.can_activate("u1")
            assert.is_false(result.valid)
            assert.are.equal("not in action phase", result.reason)
        end)

        it("invalid: unit is exhausted", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = true })
            State.initiative = "player1"
            local result = Actions.can_activate("u1")
            assert.is_false(result.valid)
            assert.are.equal("unit is exhausted", result.reason)
        end)

        it("invalid: wrong player's turn (alternating)", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            -- Player 1 just activated, so it's player 2's turn
            State.activation_order.last_player = "player1"
            local result = Actions.can_activate("u1")
            assert.is_false(result.valid)
            assert.are.equal("not this player's turn to activate", result.reason)
        end)

        it("invalid: activation already in progress", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
            local result = Actions.can_activate("u2")
            assert.is_false(result.valid)
            assert.are.equal("activation already in progress", result.reason)
        end)

        it("invalid: unit not found", function()
            local result = Actions.can_activate("nonexistent")
            assert.is_false(result.valid)
            assert.are.equal("unit not found", result.reason)
        end)

        it("invalid: player is done (all units exhausted)", function()
            -- Only player1 unit, already exhausted
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = true })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"
            -- Player 1 has no refreshed units
            local result = Actions.can_activate("u1")
            assert.is_false(result.valid)
        end)
    end)

    -- =========================================================
    -- begin_activation
    -- =========================================================

    describe("begin_activation", function()
        it("sets current_activation with correct unit_id and AP", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            local result = Actions.begin_activation("u1")
            assert.is_true(result.valid)
            assert.is_not_nil(State.current_activation)
            assert.are.equal("u1", State.current_activation.unit_id)
            assert.are.equal(Config.AP_PER_ACTIVATION, State.current_activation.ap)
        end)

        it("exhausts unit", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
            assert.is_true(State.units["u1"].exhausted)
        end)

        it("fires on_activation_start event", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            local fired = false
            Events.on("on_activation_start", function(data)
                fired = true
                assert.are.equal("u1", data.unit_id)
            end)
            Actions.begin_activation("u1")
            assert.is_true(fired)
        end)

        it("returns valid=false when can_activate fails", function()
            State.current_phase = "deploy"
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            local result = Actions.begin_activation("u1")
            assert.is_false(result.valid)
        end)

        it("sets channel_played to false", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
            assert.is_false(State.current_activation.channel_played)
        end)

        it("sets charged_this_activation to false", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
            assert.is_false(State.current_activation.charged_this_activation)
        end)

        it("snapshots frenzied_must_charge true when Frenzied, unengaged, and a charge is available", function()
            State.add_test_unit({ unit_id = "frz", owner = "player1", position = { 0, 1, 0 }, skills = { "Frenzied" } })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            assert.is_true(State.current_activation.frenzied_must_charge)
        end)

        it("snapshots frenzied_must_charge false when already engaged", function()
            State.add_test_unit({ unit_id = "frz", owner = "player1", position = { 0, 1, 0 }, skills = { "Frenzied" } })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 0.5, 1, 0 } })
            State.initiative = "player1"
            Engagement.update()
            Actions.begin_activation("frz")
            assert.is_false(State.current_activation.frenzied_must_charge)
        end)

        it("snapshots frenzied_must_charge false when no enemy is chargeable at start", function()
            State.add_test_unit({ unit_id = "frz", owner = "player1", position = { 0, 1, 0 }, skills = { "Frenzied" } })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 20, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            assert.is_false(State.current_activation.frenzied_must_charge)
        end)

        it("snapshots frenzied_must_charge false for a non-Frenzied unit", function()
            State.add_test_unit({ unit_id = "plain", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("plain")
            assert.is_false(State.current_activation.frenzied_must_charge)
        end)
    end)

    -- =========================================================
    -- frenzied_charge_required — the single compulsion predicate, shared by
    -- the proactive action-blocking (phases) and the end_activation backstop.
    -- Snapshot-driven (frenzied_must_charge set at begin_activation) so that
    -- moving around in range cannot escape it; the dynamic ap/can_charge_any
    -- terms are a soft-lock guard only (drop the compulsion if a charge has
    -- genuinely become impossible).
    -- =========================================================

    describe("frenzied_charge_required", function()
        local function start_compelled()
            State.add_test_unit({ unit_id = "frz", owner = "player1", position = { 0, 1, 0 }, skills = { "Frenzied" } })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
        end

        it("true when compelled and not yet charged", function()
            start_compelled()
            assert.is_true(Actions.frenzied_charge_required("frz"))
        end)

        it("false after the unit has charged this activation", function()
            start_compelled()
            State.current_activation.charged_this_activation = true
            assert.is_false(Actions.frenzied_charge_required("frz"))
        end)

        it("false when AP can no longer afford a charge (soft-lock guard)", function()
            start_compelled()
            State.current_activation.ap = 0
            assert.is_false(Actions.frenzied_charge_required("frz"))
        end)

        it("false for a non-Frenzied unit", function()
            State.add_test_unit({ unit_id = "plain", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("plain")
            assert.is_false(Actions.frenzied_charge_required("plain"))
        end)

        it("false when there is no active activation", function()
            assert.is_false(Actions.frenzied_charge_required("frz"))
        end)
    end)

    -- =========================================================
    -- end_activation
    -- =========================================================

    describe("end_activation", function()
        it("clears current_activation", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
            Actions.end_activation()
            assert.is_nil(State.current_activation)
        end)

        it("records last_player for alternating", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
            Actions.end_activation()
            assert.are.equal("player1", State.activation_order.last_player)
        end)

        it("fires on_activation_end event", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
            local fired = false
            Events.on("on_activation_end", function(data)
                fired = true
                assert.are.equal("u1", data.unit_id)
            end)
            Actions.end_activation()
            assert.is_true(fired)
        end)

        it("returns valid=false when no activation active", function()
            local result = Actions.end_activation()
            assert.is_false(result.valid)
            assert.are.equal("no active activation", result.reason)
        end)
    end)

    -- =========================================================
    -- Frenzied charge compulsion (end_activation gate)
    -- SKILL_DB["Frenzied"] clause 2: "during its activation, if this unit
    -- is not engaged, it must charge an enemy if able." Reactive gate:
    -- refuse to end the activation (and explain why) until the unit has
    -- charged, is engaged, or no completable charge exists.
    -- =========================================================

    describe("Frenzied charge compulsion", function()
        it("blocks end when compelled and not yet charged", function()
            State.add_test_unit({
                unit_id = "frz",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Frenzied" },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            local result = Actions.end_activation()
            assert.is_false(result.valid)
            assert.are.equal("Frenzied: must charge an enemy", result.reason)
            assert.is_not_nil(State.current_activation)
        end)

        it("allows end after the unit has charged this activation", function()
            State.add_test_unit({
                unit_id = "frz",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Frenzied" },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            State.current_activation.charged_this_activation = true
            local result = Actions.end_activation()
            assert.is_true(result.valid)
            assert.is_nil(State.current_activation)
        end)

        it("allows end when the unit is engaged at activation end", function()
            State.add_test_unit({
                unit_id = "frz",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Frenzied" },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 0.5, 1, 0 } })
            State.initiative = "player1"
            Engagement.update()
            Actions.begin_activation("frz")
            local result = Actions.end_activation()
            assert.is_true(result.valid)
            assert.is_nil(State.current_activation)
        end)

        it("allows end when no enemy is within charge range", function()
            State.add_test_unit({
                unit_id = "frz",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Frenzied" },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 20, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            local result = Actions.end_activation()
            assert.is_true(result.valid)
            assert.is_nil(State.current_activation)
        end)

        it("allows end when an enemy is in range but the approach is blocked (no soft-lock)", function()
            State.add_test_unit({
                unit_id = "frz",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Frenzied" },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 6, 1, 0 } })
            -- Ally squarely mid-segment: validate_charge passes but the
            -- straight-line approach is blocked, so can_charge_any is false.
            State.add_test_unit({ unit_id = "wall", owner = "player1", position = { 2, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            local result = Actions.end_activation()
            assert.is_true(result.valid)
            assert.is_nil(State.current_activation)
        end)

        it("allows end when AP is insufficient to afford a charge", function()
            State.add_test_unit({
                unit_id = "frz",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Frenzied" },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            -- Enemy is reachable, but the unit has spent all its AP — a charge
            -- costs Config.AP_COST_SHIFT, so it is not "able" to charge.
            State.current_activation.ap = 0
            local result = Actions.end_activation()
            assert.is_true(result.valid)
            assert.is_nil(State.current_activation)
        end)

        it("still blocks when AP exactly covers a charge", function()
            State.add_test_unit({
                unit_id = "frz",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Frenzied" },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("frz")
            State.current_activation.ap = Config.AP_COST_SHIFT
            local result = Actions.end_activation()
            assert.is_false(result.valid)
            assert.are.equal("Frenzied: must charge an enemy", result.reason)
        end)

        it("does not gate a non-Frenzied unit", function()
            State.add_test_unit({ unit_id = "plain", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            State.initiative = "player1"
            Actions.begin_activation("plain")
            local result = Actions.end_activation()
            assert.is_true(result.valid)
            assert.is_nil(State.current_activation)
        end)
    end)

    -- =========================================================
    -- Phase 2H-33 — damage persists across activation
    -- (regression: previously, rehydrate_after_load fired at every
    -- begin_activation, deregistering and re-registering Max Health,
    -- which resets unit.health to (base + bonus) on every activation,
    -- silently full-healing damaged units before Regeneration runs.)
    -- =========================================================

    describe("damage persists across activation (2H-33)", function()
        it("does not full-heal a damaged unit on activation", function()
            CARD_DB["Everlasting Heart"] = CARD_DB["Everlasting Heart"]
                or {
                    card_type = "relic",
                    name = "Everlasting Heart",
                    skills = {
                        { level = 3, name = "Regeneration" },
                        { level = 5, name = "Max Health" },
                    },
                }
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                exhausted = false,
                health = 12,
                max_health = 12,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 12 },
            })
            State.initiative = "player1"
            EffectRegistry.equip_attachment("u1", "Everlasting Heart")
            -- Equip pushed health to 17/17 (Max Health 5).
            State.units.u1.health = 14 -- simulate 3 damage taken
            Actions.begin_activation("u1")
            -- Without the rehydrate-removal fix, health would jump to 17.
            -- With the fix, Regeneration L3 heals +3 → 14 + 3 = 17 (capped),
            -- but the *starting* health going into the regen handler must
            -- still reflect the 3 damage taken.
            assert.are.equal(17, State.units.u1.max_health)
            -- Final health after regen: 14 + 3 = 17 (full).
            assert.are.equal(17, State.units.u1.health)
        end)

        it("preserves health when damage exceeds Regeneration", function()
            CARD_DB["Everlasting Heart"] = CARD_DB["Everlasting Heart"]
                or {
                    card_type = "relic",
                    name = "Everlasting Heart",
                    skills = {
                        { level = 3, name = "Regeneration" },
                        { level = 5, name = "Max Health" },
                    },
                }
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                exhausted = false,
                health = 12,
                max_health = 12,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 12 },
            })
            State.initiative = "player1"
            EffectRegistry.equip_attachment("u1", "Everlasting Heart")
            State.units.u1.health = 8 -- 9 damage taken
            Actions.begin_activation("u1")
            -- Regen heals +3 → 8 + 3 = 11. NOT 17 (which would be a full heal
            -- caused by the now-removed rehydrate cycle).
            assert.are.equal(11, State.units.u1.health)
            assert.are.equal(17, State.units.u1.max_health)
        end)
    end)

    -- =========================================================
    -- spend_ap / has_ap / get_current_ap
    -- =========================================================

    describe("AP management", function()
        before_each(function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.initiative = "player1"
            Actions.begin_activation("u1")
        end)

        it("spend 1 from 2 leaves 1", function()
            local ok = Actions.spend_ap(1)
            assert.is_true(ok)
            assert.are.equal(1, Actions.get_current_ap())
        end)

        it("spend 2 from 2 leaves 0", function()
            local ok = Actions.spend_ap(2)
            assert.is_true(ok)
            assert.are.equal(0, Actions.get_current_ap())
        end)

        it("cannot spend more than available", function()
            local ok, reason = Actions.spend_ap(3)
            assert.is_false(ok)
            assert.are.equal("insufficient AP", reason)
            assert.are.equal(2, Actions.get_current_ap()) -- unchanged
        end)

        it("has_ap returns true when sufficient", function()
            assert.is_true(Actions.has_ap(1))
            assert.is_true(Actions.has_ap(2))
        end)

        it("has_ap returns false when insufficient", function()
            assert.is_false(Actions.has_ap(3))
            Actions.spend_ap(2)
            assert.is_false(Actions.has_ap(1))
        end)

        it("get_current_ap returns 0 when no activation", function()
            Actions.end_activation()
            assert.are.equal(0, Actions.get_current_ap())
        end)
    end)

    -- =========================================================
    -- perform_attack (melee)
    -- =========================================================

    describe("perform_attack melee", function()
        before_each(function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 5, 1, 5 },
                exhausted = false,
                stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 5.5, 1, 5 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            State.initiative = "player1"
            Actions.begin_activation("atk")
        end)

        it("full melee attack resolves: spends AP, rolls die, applies damage", function()
            Combat._die_override = 15 -- 15+3=18 >= 10 → hit, damage 5
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            assert.is_not_nil(result)
            assert.is_true(result.valid)
            assert.are.equal("hit", result.result_type)
            assert.are.equal(5, result.damage)
            assert.are.equal(5, State.units["def"].health) -- 10 - 5
            assert.are.equal(1, Actions.get_current_ap()) -- 2 - 1
        end)

        it("rejects if insufficient AP", function()
            Actions.spend_ap(2) -- exhaust all AP
            Combat._die_override = 15
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.are.equal("insufficient AP", result.reason)
        end)

        it("rejects if melee validation fails (target too far)", function()
            State.units["def"].position = { 20, 1, 5 } -- way too far
            Combat._die_override = 15
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.are.equal("target out of melee range", result.reason)
            -- AP should be refunded
            assert.are.equal(2, Actions.get_current_ap())
        end)

        it("correct damage on crit hit", function()
            Combat._die_override = 20 -- crit hit: 5 + 2 = 7
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            assert.are.equal("crit_hit", result.result_type)
            assert.are.equal(7, result.damage)
            assert.are.equal(3, State.units["def"].health) -- 10 - 7
        end)

        it("target defeat triggers process_defeat", function()
            State.units["def"].health = 3 -- will die from any hit
            Combat._die_override = 15 -- hit, damage 5
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            assert.is_true(result.defeated)
            assert.is_nil(State.units["def"]) -- removed
        end)

        it("fires on_attack_resolved event", function()
            Combat._die_override = 10
            local fired = false
            Events.on("on_attack_resolved", function()
                fired = true
            end)
            Actions.perform_attack("atk", "def", "melee", function() end)
            assert.is_true(fired)
        end)

        -- Item 3 (code review follow-up): perform_attack pushes an undo
        -- snapshot and spends AP before the attack can resolve. If the
        -- target stops existing between attack_declared and the die roll
        -- (killed by another effect, a swift card, etc.) it hits the
        -- "target no longer exists" cancel with State.current_activation
        -- still LIVE. Because the activation is live, Phases._action_attack
        -- re-prompts directly (_drain_cleave_attacks / _prompt_action)
        -- instead of routing through Phases._action_after_activation — so
        -- the A1 funnel clear never runs and the undo snapshot stays armed,
        -- letting the player rewind the spent AP.
        it("clears undo when the target is killed between declaration and resolution", function()
            Events.on("on_attack_declared", function(data)
                State.units[data.target_id] = nil
            end)

            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)

            assert.is_not_nil(result)
            assert.is_true(result.cancelled)
            assert.are.equal("target no longer exists", result.reason)
            assert.is_false(
                State.undo_available,
                "the undo snapshot must not survive a mid-attack target disappearance"
            )
        end)

        it("an attack that kills a Death-Throes unit routes the AoE through a neighbor's Persist", function()
            -- def has Death Throes; a Persist neighbor stands in the AoE. When
            -- the attack kills def, the on-defeat AoE must flow through
            -- process_defeat's async path so the neighbor's survive-prompt fires
            -- (a silent gap before process_defeat became async — the attack path
            -- called process_defeat with no on_complete, so the AoE took the bare
            -- sync loop and the neighbor died unprompted).
            State.units["def"].health = 3 -- dies from the hit
            State.units["def"].skills = { { name = "Death Throes", level = 4 } }
            EffectRegistry.register_unit_skills("def")

            local persister = State.add_test_unit({
                unit_id = "dt_neighbor",
                owner = "player2",
                position = { 6, 1, 5 }, -- within 3" of def (at 5.5)
                max_health = 4, -- Death Throes 4 is otherwise lethal
                skills = { { name = "Persist", level = 1 } },
            })
            EffectRegistry.register_unit_skills(persister)

            State._decision_auto_resolver = function()
                return { persist = true }
            end
            Combat._die_override = 15 -- hit, damage 5 → kills def (hp 3)
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end)
            State._decision_auto_resolver = nil

            assert.is_true(result.defeated)
            assert.is_nil(State.units["def"])
            assert.is_truthy(State.units[persister], "Persist neighbor survives the on-defeat AoE")
            assert.are.equal(1, State.units[persister].health)
            assert.is_true(State.units[persister].exhausted)
        end)
    end)

    -- =========================================================
    -- perform_attack (ranged)
    -- =========================================================

    describe("perform_attack ranged", function()
        it("full ranged attack resolves correctly", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                exhausted = false,
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 8, 1, 0 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.initiative = "player1"
            Actions.begin_activation("atk")
            Combat._die_override = 15 -- 15+2=17 >= 12 → hit, damage 4
            local result = nil
            Actions.perform_attack("atk", "def", "ranged", function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal("hit", result.result_type)
            assert.are.equal(6, State.units["def"].health)
        end)

        it("ranged while engaged triggers retaliation first", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                exhausted = false,
                health = 20,
                max_health = 20,
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 20 },
            })
            State.add_test_unit({
                unit_id = "melee_enemy",
                owner = "player2",
                -- S65 (CA-14): touching the shooter (centres 1.0", radii 0.75 +
                -- 0.25) and OFF the firing line -- a legal board. The old spot
                -- (0.5" away, 0.75" bases) overlapped the shooter by 1.0" and
                -- read clear only through the endpoint rule (the verifier);
                -- a touching enemy ON the line would screen the shot
                position = { 0, 1, 1.0 },
                base_radius = 0.25,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "ranged_target",
                owner = "player2",
                position = { 8, 1, 0 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("atk"))

            State.initiative = "player1"
            Actions.begin_activation("atk")

            -- Retaliation still flows through Combat.roll_die (stubbed to
            -- return 5). The ranged attack itself now flows through the
            -- pending-decision `attack_roll` path and reads Combat._die_override
            -- as the deterministic fast-path — flip it to 15 once retaliation
            -- resolves so the follow-up attack picks it up.
            Combat._die_override = nil
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_pkey, cb)
                cb(5)
            end

            local retaliation_fired = false
            Events.on("on_retaliation_resolved", function()
                retaliation_fired = true
                Combat._die_override = 15
            end)

            local result = nil
            Actions.perform_attack("atk", "ranged_target", "ranged", function(r)
                result = r
            end)
            assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ retaliate = true }) -- S52 CA-26: take the offered hit

            Combat.roll_die = orig_roll
            Combat._die_override = nil

            assert.is_true(retaliation_fired)
            assert.is_true(result.valid)
            -- Attacker took retaliation damage before the ranged attack resolved
        end)

        it("attacker defeated by retaliation cancels attack", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                exhausted = false,
                health = 1,
                max_health = 10,
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "melee_enemy",
                owner = "player2",
                -- S65 (CA-14): touching the shooter (centres 1.0", radii 0.75 +
                -- 0.25) and OFF the firing line -- a legal board. The old spot
                -- (0.5" away, 0.75" bases) overlapped the shooter by 1.0" and
                -- read clear only through the endpoint rule (the verifier);
                -- a touching enemy ON the line would screen the shot
                position = { 0, 1, 1.0 },
                base_radius = 0.25,
                stats = { acc = 5, pow = "6/3", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "ranged_target",
                owner = "player2",
                position = { 8, 1, 0 },
                health = 10,
                max_health = 10,
            })
            Engagement.update()

            State.initiative = "player1"
            Actions.begin_activation("atk")

            -- Retaliation roll: guaranteed kill (crit graze = 1 damage, enough to kill 1 HP atk)
            Combat._die_override = nil
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_, cb)
                cb(1) -- crit graze = 1 damage, kills attacker at 1 HP
            end

            local result = nil
            Actions.perform_attack("atk", "ranged_target", "ranged", function(r)
                result = r
            end)
            assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ retaliate = true }) -- S52 CA-26: take the offered hit

            Combat.roll_die = orig_roll

            assert.is_true(result.valid)
            assert.is_true(result.cancelled)
            -- Target should be unharmed
            assert.are.equal(10, State.units["ranged_target"].health)
        end)

        -- ==============================================================
        -- Phase 2H-16: stale engagement at perform_attack entry.
        -- In live TTS, Engagement.update() is not called after deploy or
        -- at the start of the action phase, so _engaged_pairs is empty
        -- when the first ranged attack fires. Retaliation checks must
        -- still trigger — perform_attack has to refresh engagement
        -- before Engagement.check_retaliation.
        -- ==============================================================

        it("ranged while engaged retaliates even when engagement was never pre-updated", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                exhausted = false,
                health = 20,
                max_health = 20,
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 20 },
            })
            State.add_test_unit({
                unit_id = "melee_enemy",
                owner = "player2",
                -- S65 (CA-14): touching the shooter (centres 1.0", radii 0.75 +
                -- 0.25) and OFF the firing line -- a legal board. The old spot
                -- (0.5" away, 0.75" bases) overlapped the shooter by 1.0" and
                -- read clear only through the endpoint rule (the verifier);
                -- a touching enemy ON the line would screen the shot
                position = { 0, 1, 1.0 },
                base_radius = 0.25,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "ranged_target",
                owner = "player2",
                position = { 8, 1, 0 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            -- Deliberately NO Engagement.update() here — simulates the
            -- stale-pairs condition present after deploy in live TTS.
            assert.is_false(Engagement.is_engaged("atk"))

            State.initiative = "player1"
            Actions.begin_activation("atk")

            Combat._die_override = nil
            local orig_roll = Combat.roll_die
            Combat.roll_die = function(_pk, cb)
                cb(5)
            end

            local retaliation_fired = false
            Events.on("on_retaliation_resolved", function()
                retaliation_fired = true
                Combat._die_override = 15
            end)

            Actions.perform_attack("atk", "ranged_target", "ranged", function() end)
            assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ retaliate = true }) -- S52 CA-26: take the offered hit

            Combat.roll_die = orig_roll
            Combat._die_override = nil

            assert.is_true(
                retaliation_fired,
                "perform_attack must refresh engagement so retaliation fires against a ranged-while-engaged attacker"
            )
        end)
    end)

    -- =========================================================
    -- Single Minded free-action API (Sweep S9)
    -- =========================================================
    -- SKILL_DB["Single Minded"]: "During this unit's activation, it can only
    -- perform either move or attack actions. It may perform a free action of
    -- that kind." The flag is set on activation; these tests cover the
    -- free-action plumbing (commit-on-consume) that the gate in phases.lua
    -- drives. The free move/attack is "free-first" (mirrors Dash): the first
    -- action of the committed kind costs 0 AP.

    describe("Single Minded free-action API", function()
        before_each(function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 5, 1, 5 },
                exhausted = false,
                stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 5.5, 1, 5 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            State.initiative = "player1"
            Actions.begin_activation("atk")
            State.current_activation.single_minded = true
        end)

        it("has_free_move is true when SM uncommitted and free unused", function()
            assert.is_true(Actions.has_free_move())
        end)

        it("has_free_move is false once SM committed to attack", function()
            State.current_activation.sm_choice = "attack"
            assert.is_false(Actions.has_free_move())
        end)

        it("has_free_move is false once SM free already used", function()
            State.current_activation.sm_free_used = true
            assert.is_false(Actions.has_free_move())
        end)

        it("use_free_move consumes SM free and commits move-kind", function()
            assert.is_true(Actions.use_free_move())
            assert.is_true(State.current_activation.sm_free_used)
            assert.are.equal("move", State.current_activation.sm_choice)
            -- Free is now spent: no second free move.
            assert.is_false(Actions.has_free_move())
        end)

        it("sm_free_attack_available is true when uncommitted and free unused", function()
            assert.is_true(Actions.sm_free_attack_available("atk"))
        end)

        it("sm_free_attack_available is false once committed to move", function()
            State.current_activation.sm_choice = "move"
            assert.is_false(Actions.sm_free_attack_available("atk"))
        end)

        it("sm_free_attack_available is false once SM free already used", function()
            State.current_activation.sm_free_used = true
            assert.is_false(Actions.sm_free_attack_available("atk"))
        end)

        it("perform_attack {free=true} skips AP and consumes the free on a valid attack", function()
            Combat._die_override = 15 -- hit
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end, { free = true })
            assert.is_true(result.valid)
            -- AP untouched (free action).
            assert.are.equal(2, Actions.get_current_ap())
            -- Free consumed, committed to attack-kind.
            assert.is_true(State.current_activation.sm_free_used)
            assert.are.equal("attack", State.current_activation.sm_choice)
        end)

        it("perform_attack {free=true} leaves the free unconsumed on an invalid attack", function()
            State.units["def"].position = { 20, 1, 5 } -- out of melee reach
            Combat._die_override = 15
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end, { free = true })
            assert.is_false(result.valid)
            -- Free NOT consumed; unit not locked.
            assert.is_falsy(State.current_activation.sm_free_used)
            assert.is_nil(State.current_activation.sm_choice)
            -- AP untouched (no spend, no refund).
            assert.are.equal(2, Actions.get_current_ap())
        end)

        it("perform_attack without opts still spends AP (charge path unaffected)", function()
            Combat._die_override = 15
            Actions.perform_attack("atk", "def", "melee", function() end)
            assert.are.equal(1, Actions.get_current_ap()) -- 2 - 1
        end)
    end)

    -- =========================================================
    -- Cleave free-attack API (TODO 6, S13)
    -- =========================================================
    -- Cleave's on-attack-resolved handler sets free_melee_attack on a melee
    -- kill; the immediate-prompt flow (Phases._drain_cleave_attacks) fires the
    -- granted free attack through perform_attack with {free=true, cleave=true}.
    -- That path must skip AP, consume the one-shot grant on a valid attack, and
    -- NOT touch the Single Minded flags (Cleave carriers aren't single-minded).

    describe("Cleave free-attack API", function()
        before_each(function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 5, 1, 5 },
                exhausted = false,
                stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 5.5, 1, 5 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            State.initiative = "player1"
            Actions.begin_activation("atk")
            State.current_activation.free_melee_attack = true
        end)

        it("perform_attack {free, cleave} skips AP and consumes the Cleave grant", function()
            Combat._die_override = 15 -- hit, def survives
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end, { free = true, cleave = true })
            assert.is_true(result.valid)
            -- AP untouched (free action).
            assert.are.equal(2, Actions.get_current_ap())
            -- Cleave grant consumed (one-shot).
            assert.is_false(Actions.has_free_melee_attack())
        end)

        it("perform_attack {free, cleave} does not set Single Minded flags on a non-SM unit", function()
            Combat._die_override = 15
            Actions.perform_attack("atk", "def", "melee", function() end, { free = true, cleave = true })
            assert.is_nil(State.current_activation.sm_choice)
            assert.is_falsy(State.current_activation.sm_free_used)
        end)

        it("perform_attack {free, cleave} leaves the grant intact on an invalid attack", function()
            State.units["def"].position = { 20, 1, 5 } -- out of melee reach
            Combat._die_override = 15
            local result = nil
            Actions.perform_attack("atk", "def", "melee", function(r)
                result = r
            end, { free = true, cleave = true })
            assert.is_false(result.valid)
            -- Grant NOT consumed (consume is gated behind validation); AP untouched.
            assert.is_true(Actions.has_free_melee_attack())
            assert.are.equal(2, Actions.get_current_ap())
        end)
    end)

    -- =========================================================
    -- deduct_echo
    -- =========================================================

    describe("deduct_echo", function()
        it("deducts from player echo", function()
            State.players.player1.echo = 10
            local ok = Actions.deduct_echo("player1", 3)
            assert.is_true(ok)
            assert.are.equal(7, State.players.player1.echo)
        end)

        it("rejects if insufficient echo", function()
            State.players.player1.echo = 2
            local ok, reason = Actions.deduct_echo("player1", 5)
            assert.is_false(ok)
            assert.are.equal("insufficient echo", reason)
            assert.are.equal(2, State.players.player1.echo) -- unchanged
        end)

        it("rejects invalid player", function()
            local ok, reason = Actions.deduct_echo("player3", 5)
            assert.is_false(ok)
            assert.are.equal("invalid player", reason)
        end)

        it("fires on_echo_spent event", function()
            State.players.player1.echo = 10
            local fired = false
            Events.on("on_echo_spent", function(data)
                fired = true
                assert.are.equal("player1", data.player_key)
                assert.are.equal(3, data.amount)
            end)
            Actions.deduct_echo("player1", 3)
            assert.is_true(fired)
        end)
    end)

    -- =========================================================
    -- Alternating activations
    -- =========================================================

    describe("alternating activations", function()
        it("first activation goes to initiative player", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"
            assert.are.equal("player1", Actions.get_next_activating_player())
        end)

        -- =========================================================
        -- D5 (game_rules.md:148): the first activation of the round goes to
        -- whoever the initiative holder chose, recorded on
        -- State.activation_order.first_activator by
        -- Phases._prompt_first_activator. Only the `last_player == nil`
        -- branch consults it -- the done short-circuits and the alternation
        -- above it are untouched.
        -- =========================================================
        it("first activation goes to the CHOSEN player, not automatically the initiative holder", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"
            State.activation_order.first_activator = "player2"
            assert.are.equal("player2", Actions.get_next_activating_player())
        end)

        it("falls back to the initiative holder when no choice was recorded", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player2"
            assert.is_nil(State.activation_order.first_activator)
            assert.are.equal("player2", Actions.get_next_activating_player())
        end)

        it("the recorded choice is spent once alternation starts", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"
            State.activation_order.first_activator = "player2"
            State.activation_order.last_player = "player2"
            assert.are.equal("player1", Actions.get_next_activating_player())
        end)

        it("a done player still short-circuits the recorded choice", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = true })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"
            State.activation_order.first_activator = "player1"
            assert.are.equal("player2", Actions.get_next_activating_player())
        end)

        -- The hazard, at unit level (the end-to-end twin lives in
        -- spec/phases_spec.lua's D5 block). Forcing the order by pre-writing
        -- last_player would satisfy every ordering assertion above while
        -- silently closing the Seize the Initiative window for the whole game.
        it("the chosen first activator still opens the first_activator_declared swift window", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"
            State.activation_order.first_activator = "player2"
            assert.is_nil(State.activation_order.last_player, "precondition: the choice must not touch last_player")

            local windows = {}
            _G.SpellsSwift = {
                check_timing_window = function(name)
                    table.insert(windows, name)
                end,
            }
            local result = Actions.begin_activation("u2")
            assert.is_true(result.valid, "the chosen player could not activate: " .. tostring(result.reason))
            -- FIRST, not merely present: begin_activation opens the
            -- first_activator_declared window before any state mutation, ahead
            -- of the enemy_activation_start / action_phase_any windows it also
            -- fires.
            assert.are.equal(
                "first_activator_declared",
                windows[1],
                "the Seize the Initiative window did not open on the chosen first activation"
            )
        end)

        it("after player1 activates, player2 goes next", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.activation_order.last_player = "player1"
            assert.are.equal("player2", Actions.get_next_activating_player())
        end)

        it("after player2 activates, player1 goes next", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.activation_order.last_player = "player2"
            assert.are.equal("player1", Actions.get_next_activating_player())
        end)

        it("player with no refreshed units is skipped", function()
            -- Player1 has no refreshed units, player2 does
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = true })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            assert.are.equal("player2", Actions.get_next_activating_player())
        end)

        it("both players done returns nil", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = true })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = true })
            assert.is_nil(Actions.get_next_activating_player())
        end)

        it("cannot activate when it's opponent's turn", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.activation_order.last_player = "player1"
            -- It's player2's turn; player1 cannot activate
            local result = Actions.can_activate("u1")
            assert.is_false(result.valid)
            assert.are.equal("not this player's turn to activate", result.reason)
        end)

        it("full alternating cycle works", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"

            -- Player1 activates first
            assert.is_true(Actions.begin_activation("u1").valid)
            Actions.end_activation()
            assert.are.equal("player1", State.activation_order.last_player)

            -- Player2 activates next
            assert.is_true(Actions.begin_activation("u2").valid)
            Actions.end_activation()
            assert.are.equal("player2", State.activation_order.last_player)

            -- Both exhausted → action phase should be detected as complete
            assert.is_nil(Actions.get_next_activating_player())
        end)

        it("fires on_action_phase_complete when both done", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", exhausted = false })
            State.add_test_unit({ unit_id = "u2", owner = "player2", exhausted = false })
            State.initiative = "player1"

            local phase_complete = false
            Events.on("on_action_phase_complete", function()
                phase_complete = true
            end)

            Actions.begin_activation("u1")
            Actions.end_activation()
            assert.is_false(phase_complete) -- player2 still has units

            Actions.begin_activation("u2")
            Actions.end_activation()
            assert.is_true(phase_complete) -- both done now
        end)
    end)

    -- =========================================================
    -- Free-attack damage pipeline (S21 Part 3b)
    -- =========================================================
    -- Actions._resolve_free_attack applies damage through the 3-ARG SYNC form
    -- of Combat.apply_damage, while Actions.perform_attack uses the 4-ARG ASYNC
    -- form. The 3-arg form leaves payload.continuations nil, and both Persist
    -- (effects/templates.lua:810) and Protection (:868) early-return without it
    -- — so no reactive save can fire against ANY free attack. Switching to the
    -- 4-arg form (threading the existing _after_defeat tail as on_complete,
    -- exactly as perform_attack threads _post_damage) closes the gap for all
    -- three callers: Actions.execute_granted_attack, the retaliation-Cleave
    -- drain (Phases._drain_retaliation_cleave) and the new Overwatch shot.
    describe("_resolve_free_attack damage pipeline", function()
        local saved_roll

        before_each(function()
            saved_roll = Combat.roll_die
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            Combat._die_override = nil
        end)

        after_each(function()
            Combat.roll_die = saved_roll
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            Combat._die_override = nil
            State.current_activation = nil
        end)

        ---@param opts table
        ---@return string unit_id
        local function make_unit(opts)
            local uid = State.add_test_unit(opts)
            EffectRegistry.register_unit_skills(uid)
            return uid
        end

        ---Attacker deals exactly the defender's full HP on a hit, so the
        ---defender's Persist is the only thing standing between it and defeat.
        local function setup_persist_pair()
            make_unit({
                unit_id = "fa_atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "10/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "fa_tgt",
                owner = "player2",
                max_health = 10,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = { { name = "Persist", level = 1 } },
            })
        end

        it("lets the defender's Persist fire against a free attack", function()
            Combat._die_override = 18
            setup_persist_pair()

            local finished = false
            Actions._resolve_free_attack("fa_atk", "fa_tgt", "melee", nil, function()
                finished = true
            end)

            assert.is_not_nil(State.pending_decision, "the 3-arg apply_damage leaves payload.continuations nil")
            assert.are.equal("persist", State.pending_decision.type)
            assert.is_false(finished, "the attack must suspend until the Persist prompt resolves")

            State.resolve_decision({ persist = true })

            assert.is_not_nil(State.units["fa_tgt"], "Persist must keep the bearer alive")
            assert.are.equal(1, State.units["fa_tgt"].health)
            assert.is_true(State.units["fa_tgt"].exhausted)
            assert.is_true(finished)
        end)

        it("lets the defender's Persist fire against a granted attack", function()
            Combat._die_override = 18
            setup_persist_pair()
            State.current_activation = {
                unit_id = "fa_atk",
                ap = 2,
                skill_usage = {},
                granted_actions = { { unit_id = "fa_atk", action = "attack" } },
            }

            Actions.execute_granted_attack("fa_atk", "fa_tgt", "melee", function() end)

            assert.is_not_nil(State.pending_decision, "granted attacks share the same free-attack core")
            assert.are.equal("persist", State.pending_decision.type)

            State.resolve_decision({ persist = true })

            assert.is_not_nil(State.units["fa_tgt"])
            assert.are.equal(1, State.units["fa_tgt"].health)
            assert.is_true(State.units["fa_tgt"].exhausted)
        end)

        -- Found live 2026-08-05: the user reported that Last Wail's parting
        -- attack did NOT trigger the defender's Persist, while the normal
        -- attack path and the free-attack path both did. Last Wail routes
        -- through Actions.execute_granted_ap_action (the AP sub-activation
        -- shared with Adrenaline Rush / Unstoppable Rush), whose attack branch
        -- called the 3-arg Combat.apply_damage. apply_damage seeds the
        -- `continuations` table only when an on_complete is supplied
        -- (`async_ok = on_complete ~= nil`, combat.lua:397), so the defer-pattern
        -- reactive skills had nowhere to suspend and silently never fired.
        -- S21 converted _resolve_free_attack for exactly this reason and missed
        -- this third call site. Pre-existing: it also broke Persist against
        -- Adrenaline Rush / Unstoppable Rush attacks.
        it("lets the defender's Persist fire against a granted AP-action attack", function()
            Combat._die_override = 18
            setup_persist_pair()
            State.current_activation = {
                unit_id = "fa_atk",
                ap = 2,
                skill_usage = {},
                granted_actions = { { unit_id = "fa_atk", action = "ap_action", ap_budget = 2 } },
            }

            local finished = false
            Actions.execute_granted_ap_action("fa_atk", "attack", { target_id = "fa_tgt" }, function()
                finished = true
            end)

            assert.is_not_nil(State.pending_decision, "the 3-arg apply_damage leaves payload.continuations nil")
            assert.are.equal("persist", State.pending_decision.type)
            assert.is_false(finished, "the attack must suspend until the Persist prompt resolves")

            State.resolve_decision({ persist = true })

            assert.is_not_nil(State.units["fa_tgt"], "Persist must keep the bearer alive")
            assert.are.equal(1, State.units["fa_tgt"].health)
            assert.is_true(State.units["fa_tgt"].exhausted)
            assert.is_true(finished, "the caller's callback must still run exactly once afterwards")
        end)

        -- Contract for the currently-unused `_opts` parameter: it carries the
        -- Combat.roll_die metadata under `_opts.roll`, merged over today's
        -- hardcoded defaults. Overwatch needs it so the die prompt reads
        -- "overwatch" instead of "granted_attack"; every omitted field (and a
        -- nil _opts entirely) keeps the existing value.
        it("_opts.roll overrides the die-prompt reason and defaults to granted_attack", function()
            local contexts = {}
            Combat.roll_die = function(player_key, callback, context)
                table.insert(contexts, context)
                return saved_roll(player_key, callback, context)
            end
            make_unit({
                unit_id = "opt_atk",
                owner = "player1",
                card_name = "Arcane Sentinel",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "opt_tgt",
                owner = "player2",
                card_name = "Footman",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
            })

            Combat._die_override = 18
            Actions._resolve_free_attack(
                "opt_atk",
                "opt_tgt",
                "melee",
                { roll = { reason = "overwatch" } },
                function() end
            )
            assert.are.equal(1, #contexts)
            assert.are.equal("overwatch", contexts[1].reason)
            -- Fields the caller did not override keep today's values.
            assert.are.equal("melee", contexts[1].attack_type)
            assert.are.equal("Arcane Sentinel", contexts[1].attacker_card)
            assert.are.equal("Footman", contexts[1].target_card)

            Combat._die_override = 18
            Actions._resolve_free_attack("opt_atk", "opt_tgt", "melee", nil, function() end)
            assert.are.equal(2, #contexts)
            assert.are.equal("granted_attack", contexts[2].reason, "nil _opts must stay back-compatible")
        end)

        ---Plain attacker/target pair, no reactive skills. Attacker one-shots
        ---nothing: 20 HP target, 3/1 POW.
        local function setup_plain_pair()
            make_unit({
                unit_id = "fa2_atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "fa2_tgt",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
            })
        end

        -- Every other dice-rolled damage path drops the undo snapshot the
        -- moment the die is thrown (Actions.perform_attack, actions.lua:594
        -- "Point of no return"; _apply_skill_attack_damage, effects/skills.lua
        -- :395). _resolve_free_attack did not, so an Overwatch shot resolved
        -- inside the MOVER's still-live undo window: _resume_after_move falls
        -- through to _prompt_action, which renders "Undo Last" off
        -- State.undo_available, and one click rewinds the damage AND the
        -- holder's exhaust. Same exposure for granted attacks and the
        -- retaliation-Cleave drain, which share this helper.
        it("clears the undo snapshot once the die is rolled", function()
            Combat._die_override = 18
            setup_plain_pair()
            State.push_undo()
            assert.is_true(State.undo_available)

            Actions._resolve_free_attack("fa2_atk", "fa2_tgt", "melee", nil, function() end)

            assert.is_true(State.units["fa2_tgt"].health < 20, "precondition: the shot actually landed")
            assert.is_false(State.undo_available, "a resolved free attack must not be undoable")
        end)

        it("leaves undo alone when the attack never reaches the die", function()
            setup_plain_pair()
            State.push_undo()

            local res
            Actions._resolve_free_attack("fa2_atk", "fa2_tgt", "bogus", nil, function(r)
                res = r
            end)

            assert.is_false(res.valid)
            assert.is_true(State.undo_available, "nothing was committed — the snapshot is still good")
        end)

        -- perform_attack seeds `continuations` on its on_attack_resolved payload
        -- and drains it before the attack callback (actions.lua:738, 770-796).
        -- _resolve_free_attack fired the same event with no such table, which
        -- forces every deferred subscriber (Tempest Scepter, Pull, Devastate /
        -- Rend / Recoil) onto its inline fallback. For Overwatch that fallback
        -- raises a prompt one statement before the attack callback runs
        -- Phases._resume_after_move → _prompt_action, which overwrites it.
        it("seeds a continuations table on on_attack_resolved", function()
            Combat._die_override = 18
            setup_plain_pair()

            local seen
            Events.on("on_attack_resolved", function(d)
                seen = d
            end, { source_id = "fa2_probe" })

            Actions._resolve_free_attack("fa2_atk", "fa2_tgt", "melee", nil, function() end)

            assert.is_not_nil(seen, "precondition: on_attack_resolved fired")
            assert.is_table(seen.continuations, "deferred subscribers need a table to queue onto")
        end)

        it("drains on_attack_resolved continuations before the attack callback", function()
            Combat._die_override = 18
            setup_plain_pair()

            local order = {}
            local release
            Events.on("on_attack_resolved", function(d)
                if d.continuations then
                    table.insert(d.continuations, function(done)
                        table.insert(order, "continuation")
                        release = done
                    end)
                end
            end, { source_id = "fa2_defer" })

            local finished = false
            Actions._resolve_free_attack("fa2_atk", "fa2_tgt", "melee", nil, function()
                table.insert(order, "callback")
                finished = true
            end)

            assert.are.same({ "continuation" }, order, "the callback must wait for the continuation")
            assert.is_false(finished)

            release()

            assert.are.same({ "continuation", "callback" }, order)
            assert.is_true(finished)
        end)

        -- S21 Part 3b moved this helper onto the 4-arg async apply_damage, which
        -- puts the whole tail INSIDE Combat.apply_damage's continuation-drain
        -- pcall whenever a reactive skill calls done() inline (Persist on
        -- non-lethal damage). A throw anywhere downstream is swallowed by that
        -- pcall and the drain re-advances, replaying the tail. Guard it one-shot,
        -- exactly as Combat.process_defeat (`finalized`, combat.lua:708) and
        -- Combat.resolve_retaliation (`tail_ran`/`finished`, :1049/:1056) do.
        it("never replays the tail when a downstream handler throws", function()
            Combat._die_override = 18
            make_unit({
                unit_id = "fa3_atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "fa3_tgt",
                owner = "player2",
                max_health = 40,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 1, hp = 40 },
            })

            -- Stand-in for Persist / Protection: a pre-damage continuation that
            -- resolves inline, so on_complete runs inside the drain's pcall.
            Events.on("on_damage_about_to_be_dealt", function(p)
                if p.continuations then
                    table.insert(p.continuations, function(done)
                        done()
                    end)
                end
            end, { source_id = "fa3_inline_cont" })

            local damage_events = 0
            Events.on("on_damage_dealt", function()
                damage_events = damage_events + 1
            end, { source_id = "fa3_dmg" })
            local resolved_events = 0
            Events.on("on_attack_resolved", function()
                resolved_events = resolved_events + 1
            end, { source_id = "fa3_res" })

            local callback_calls = 0
            Actions._resolve_free_attack("fa3_atk", "fa3_tgt", "melee", nil, function()
                callback_calls = callback_calls + 1
                if callback_calls == 1 then
                    error("downstream handler blew up")
                end
            end)

            assert.are.equal(1, callback_calls, "the attack callback must run exactly once")
            assert.are.equal(1, resolved_events, "on_attack_resolved must fire exactly once")
            assert.are.equal(1, damage_events, "damage must be applied exactly once")
            assert.are.equal(36, State.units["fa3_tgt"].health, "40 HP - 4 POW, applied once")
        end)
    end)

    -- =========================================================
    -- use_fang undo leak (S22)
    -- =========================================================
    -- perform_attack clears undo at the die roll (:594) and
    -- _resolve_free_attack at :990, but use_fang never cleared undo on its
    -- success path. A player could use Fang, see the self-damage and the
    -- target's damage, then undo — rewinding the 3 self-damage, the target's
    -- damage, and the fang_used flag. Same exploit class as the Onslaught
    -- undo leak (S12).

    describe("use_fang undo leak (S22)", function()
        before_each(function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
                max_health = 10,
                attachments = { "Fang of the Damned" },
                stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.initiative = "player1"
            Actions.begin_activation("atk")
        end)

        -- S50 W9 (4) FLIPPED this example. It used to pin that an invalid
        -- target was discovered only AFTER the 3 self-damage, fang_used and
        -- clear_undo had all been committed (result.valid + attack_failed,
        -- health 7) -- i.e. it pinned the defect. The target is now validated
        -- BEFORE anything is committed, so nothing is spent and the undo
        -- window an earlier move armed survives. The clear_undo point of no
        -- return stays pinned by the full-attack example below.
        it("refuses an invalid target BEFORE the self-damage: nothing spent, undo intact", function()
            -- Simulate an undo snapshot armed earlier in the activation (e.g.
            -- by a move).
            State.push_undo()
            assert.is_true(State.undo_available)

            local result = nil
            Actions.use_fang("atk", "no_such_unit", "melee", function(r)
                result = r
            end)

            assert.is_false(result.valid)
            assert.are.equal(10, State.units["atk"].health, "no self-damage for a refused target")
            assert.is_falsy(State.current_activation.fang_used, "fang_used must not burn on a refused target")
            assert.is_true(State.undo_available, "nothing was committed, so the earlier undo window survives")
        end)

        it("clears undo on a full successful Fang attack", function()
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 0.5, 1, 0 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })

            State.push_undo()
            assert.is_true(State.undo_available)

            Combat._die_override = 15
            local result = nil
            Actions.use_fang("atk", "def", "melee", function(r)
                result = r
            end)

            assert.is_true(result.valid)
            assert.is_true(State.current_activation.fang_used)
            assert.are.equal(10, State.units["atk"].health, "10 - 3 self-damage + 5 recover-on-hit, capped at max")
            assert.is_false(
                State.undo_available,
                "undo must not survive a resolved Fang attack (self-damage + target damage + fang_used)"
            )
        end)
    end)

    -- =========================================================
    -- use_fang reaction channel + cost/refusal terminals (S24)
    -- =========================================================
    -- Actions.use_fang carried the LAST unconverted single-target attack
    -- damage call: a 3-arg Combat.apply_damage, which leaves
    -- payload.continuations nil (`async_ok = on_complete ~= nil`,
    -- combat.lua:397) and therefore makes Persist (effects/templates.lua:822),
    -- Protection (:893) and Distract early-return without ever prompting. The
    -- same bug was fixed in _resolve_free_attack (S21) and
    -- execute_granted_ap_action (S23); Fang was missed by both sweeps.
    --
    -- Asserting that a Fang attack "resolved" proves nothing here — that is
    -- exactly how this shipped three times. These specs assert the REACTION is
    -- raised.
    describe("use_fang reaction channel (S24)", function()
        before_each(function()
            State._on_pending_decision = nil
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            Combat._die_override = nil
        end)

        after_each(function()
            State._on_pending_decision = nil
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            Combat._die_override = nil
            State.current_activation = nil
        end)

        ---@param opts table
        ---@return string unit_id
        local function make_unit(opts)
            local uid = State.add_test_unit(opts)
            EffectRegistry.register_unit_skills(uid)
            return uid
        end

        ---Activated Fang bearer (20 HP, so the >3 self-damage gate passes)
        ---versus a defender whose Persist is the ONLY thing between it and
        ---defeat: 10 POW into exactly 10 HP. The bearer is the active unit and
        ---is therefore already exhausted (begin_activation, actions.lua:139),
        ---so the Persist that fires can only be the defender's.
        local function setup_fang_vs_persist()
            make_unit({
                unit_id = "fang_atk",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 20,
                max_health = 20,
                attachments = { "Fang of the Damned" },
                stats = { acc = 5, pow = "10/2", rng = 0, spd = 4, def = 12, hp = 20 },
            })
            make_unit({
                unit_id = "fang_tgt",
                owner = "player2",
                position = { 0.5, 1, 0 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = { { name = "Persist", level = 1 } },
            })
            State.initiative = "player1"
            Actions.begin_activation("fang_atk")
        end

        -- S24 Stage 1 review (MAJOR). use_fang's terminal `callback(result)` was
        -- bare while its sibling _resolve_free_attack wraps the identical
        -- terminal in a one-shot `_finish` (:1039-1048). use_fang's own
        -- resolve_continuations drain is advance-on-failure: it pcalls each
        -- entry and, on failure, calls resolve_continuations(index + 1) again.
        -- A continuation that chains forward INLINE therefore runs the terminal
        -- from inside that pcall, so a throw downstream of callback() is
        -- swallowed and the drain re-advances -> callback twice -> a double
        -- _action_after_activation / Phases.advance.
        --
        -- The continuation MUST be pushed from on_attack_resolved, not
        -- on_damage_about_to_be_dealt: the latter is absorbed by combat.lua's
        -- own `applied` / `tail_ran` guards, so it does not reproduce.
        it("never replays the terminal when a downstream handler throws", function()
            setup_fang_vs_persist()
            Combat._die_override = 18

            Events.on("on_attack_resolved", function(e)
                if e.continuations then
                    table.insert(e.continuations, function(done)
                        done()
                    end)
                end
            end, { source_id = "fang_inline_cont" })

            local resolved_events = 0
            Events.on("on_attack_resolved", function()
                resolved_events = resolved_events + 1
            end, { source_id = "fang_res" })

            local callback_calls = 0
            Actions.use_fang("fang_atk", "fang_tgt", "melee", function()
                callback_calls = callback_calls + 1
                if callback_calls == 1 then
                    error("downstream handler blew up")
                end
            end)

            if State.pending_decision then
                State.resolve_decision({ persist = true })
            end

            assert.are.equal(1, callback_calls, "the Fang callback must run exactly once")
            assert.are.equal(1, resolved_events, "on_attack_resolved must fire exactly once")
        end)

        -- S24 Stage 1 review (MINOR 3): pins the RULING that Fang's self-damage
        -- is a paid cost, not absorbable damage. Stage 1 briefly made it async;
        -- the review found that opening payload.continuations also opens
        -- Martyr's Vexillum, which has no exhausted guard (legacies.lua:2227)
        -- and no per-activation cap -- so a Vexillum ally within 3" would negate
        -- Fang's printed cost for free, every activation, forever.
        --
        -- This spec fails the moment anyone re-converts the self-damage to the
        -- 4-arg form without first resolving the open rules question recorded in
        -- docs/progress/phase_2k.md.
        it("does not offer an absorb prompt against Fang's self-damage cost", function()
            setup_fang_vs_persist()
            make_unit({
                unit_id = "fang_ally",
                owner = "player1",
                position = { 0.4, 1, 0 },
                health = 20,
                max_health = 20,
                stats = { acc = 3, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
                skills = { { name = "Protection", level = 1 } },
            })
            Combat._die_override = 18

            Actions.use_fang("fang_atk", "fang_tgt", "melee", function() end)

            -- The only prompt reachable here is the DEFENDER's Persist against
            -- the follow-up attack -- never an absorb against the cost itself.
            if State.pending_decision then
                assert.are_not.equal(
                    "damage_absorb",
                    State.pending_decision.type,
                    "a printed cost must not be absorbable -- Vexillum would negate Fang for free"
                )
            end
            assert.are.equal(17, State.units["fang_atk"].health, "the 3 self-damage is paid, not soaked")
        end)

        it("lets the defender's Persist fire against a Fang attack", function()
            setup_fang_vs_persist()
            Combat._die_override = 18

            local finished = false
            local result
            Actions.use_fang("fang_atk", "fang_tgt", "melee", function(r)
                result = r
                finished = true
            end)

            assert.is_not_nil(State.pending_decision, "a 3-arg apply_damage leaves payload.continuations nil")
            assert.are.equal("persist", State.pending_decision.type)
            assert.is_false(finished, "the Fang attack must suspend until the Persist prompt resolves")

            State.resolve_decision({ persist = true })

            assert.is_not_nil(State.units["fang_tgt"], "Persist must keep the bearer alive")
            assert.are.equal(1, State.units["fang_tgt"].health)
            assert.is_true(State.units["fang_tgt"].exhausted)
            assert.is_true(finished, "the caller's callback must still run exactly once afterwards")
            assert.is_true(result.valid)
        end)

        -- Combat.apply_damage only zeroes health; it never removes a unit. The
        -- old `if not State.units[unit_id]` guard after the bare
        -- apply_damage(unit_id, 3) could therefore NEVER be true, so Fang's
        -- self_defeated branch was dead code and a bearer that died paying the
        -- cost went on to swing anyway with health 0.
        it("processes the bearer's defeat when the self-damage cost kills it, and does not attack", function()
            setup_fang_vs_persist()

            -- The >3 health gate makes lethality unlikely but not impossible:
            -- an on_damage_about_to_be_dealt handler can amplify the 3. This
            -- stands in for any such handler.
            Events.on("on_damage_about_to_be_dealt", function(p)
                if p.target_id == "fang_atk" then
                    p.amount = 999
                end
            end, { source_id = "fang_cost_amp" })

            local defeated_ids = {}
            Events.on("on_unit_defeated", function(p)
                table.insert(defeated_ids, p.unit_id)
            end, { source_id = "fang_defeat_probe" })

            local rolls = 0
            local saved_roll = Combat.roll_die
            Combat.roll_die = function(pk, cb, ctx)
                rolls = rolls + 1
                return saved_roll(pk, cb, ctx)
            end

            Combat._die_override = 18
            local result
            Actions.use_fang("fang_atk", "fang_tgt", "melee", function(r)
                result = r
            end)
            Combat.roll_die = saved_roll

            assert.is_not_nil(result, "the caller's callback must still run")
            assert.is_true(result.self_defeated, "the bearer died paying Fang's cost")
            assert.is_nil(State.units["fang_atk"], "check_defeat + process_defeat must actually remove the bearer")
            assert.are.same({ "fang_atk" }, defeated_ids, "on_unit_defeated must fire for the bearer")
            assert.are.equal(0, rolls, "a bearer that died paying the cost must not go on to roll an attack")
            assert.are.equal(10, State.units["fang_tgt"].health, "the free attack must not happen")
        end)

        -- `callback` is the ONLY terminal on Fang's roll path, so a die prompt
        -- that cannot be rendered used to strand the whole activation with no
        -- error on screen. Mirrors main.lua's wired hook throwing in live TTS
        -- (e.g. a stale-userdata access) — set_pending_decision clears the slot
        -- and calls decision.on_refused, which Fang never supplied.
        it("does not strand the caller when the die prompt cannot be rendered", function()
            setup_fang_vs_persist()
            State._on_pending_decision = function(d)
                if d.type == "die_roll" then
                    error("simulated HUD render failure")
                end
            end

            local calls = 0
            local result
            Actions.use_fang("fang_atk", "fang_tgt", "melee", function(r)
                calls = calls + 1
                result = r
            end)

            State._on_pending_decision = nil

            assert.are.equal(1, calls, "callback must run EXACTLY once (0 = frozen activation, 2 = double-resolved)")
            assert.is_false(result.valid, "a refused roll is a clean failure, not a resolved attack")
            assert.is_string(result.reason)
            assert.is_nil(State.pending_decision, "the unrenderable prompt must not stay slotted")
            assert.are.equal(
                17,
                State.units["fang_atk"].health,
                "the 3 self-damage and clear_undo already fired -- the refusal reports honestly, it does not rewind"
            )
            assert.are.equal(10, State.units["fang_tgt"].health, "no roll happened, so no damage happened")
        end)

        -- Review finding 4: the reason built by the on_refused above is the
        -- only record of the loss, and use_fang's only caller
        -- (Phases._prompt_relic_attack_target, phases.lua:~2218) signs the
        -- callback `function(_result)` and discards it. The bearer took 3
        -- self-damage and nothing else ever happened -- SILENTLY. The beacon
        -- lives in the on_refused rather than at the caller because that
        -- caller is shared with the success path.
        it("prints one player-visible line when the die prompt cannot be rendered", function()
            setup_fang_vs_persist()
            State._on_pending_decision = function(d)
                if d.type == "die_roll" then
                    error("simulated HUD render failure")
                end
            end

            local msgs = {}
            local saved_print = _G.printToAll
            _G.printToAll = function(m)
                table.insert(msgs, m)
            end

            Actions.use_fang("fang_atk", "fang_tgt", "melee", function() end)

            _G.printToAll = saved_print
            State._on_pending_decision = nil

            local beacon = nil
            for _, m in ipairs(msgs) do
                if type(m) == "string" and m:find("Fang of the Damned", 1, true) then
                    beacon = m
                end
            end
            assert.is_not_nil(beacon, "a silently lost Fang attack is indistinguishable from 'nothing was available'")
            assert.is_truthy(beacon:find("die roll could not be prompted", 1, true))
            assert.is_truthy(
                beacon:find("self-damage has already applied", 1, true),
                "the player must be told the cost was paid for nothing"
            )
        end)
    end)

    -- =========================================================
    -- S24 Stage 2: die-roll refusals on the main attack paths
    -- =========================================================
    -- The S24 Stage 1 on_refused sweep skipped the three highest-traffic
    -- attack paths in the game. All three are the "terminal is callback-only"
    -- shape: an unrenderable `die_roll` prompt is a REFUSAL, not a throw, so
    -- State.set_pending_decision clears the slot, finds no on_refused and
    -- returns -- the callback is never reached, and the turn freezes with
    -- NOTHING printed (G1). Combat.resolve_retaliation's own hole is pinned in
    -- spec/combat_spec.lua.
    describe("die-roll refusal (on_refused) on the attack paths", function()
        ---Make the die_roll prompt unrenderable, exactly as
        ---spec/effects/skills_spec.lua's on_refused specs do. Everything else
        ---(cleave_attack, persist, ...) still renders normally.
        local function break_die_prompt()
            State._on_pending_decision = function(d)
                if d.type == "die_roll" then
                    error("UI hook blew up rendering the die_roll prompt")
                end
            end
        end

        ---@return table msgs, function restore
        local function capture_print()
            local msgs = {}
            local saved_print = _G.printToAll
            _G.printToAll = function(m)
                table.insert(msgs, m)
            end
            return msgs, function()
                _G.printToAll = saved_print
            end
        end

        local function find_beacon(msgs, needle)
            for _, m in ipairs(msgs) do
                if type(m) == "string" and m:find(needle, 1, true) then
                    return m
                end
            end
            return nil
        end

        before_each(function()
            Combat._die_override = nil
            Combat._die_override_persist = false
            State._decision_auto_resolver = nil
            State._on_pending_decision = nil
            State.pending_decision = nil
            State.initiative = "player1"
            State.active_player = "player1"
        end)

        after_each(function()
            State._on_pending_decision = nil
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            State.current_activation = nil
            Combat._die_override = nil
            Combat._die_override_persist = false
        end)

        -- ---------- 1. Actions.perform_attack (actions.lua:~835) ----------
        describe("Actions.perform_attack", function()
            before_each(function()
                State.add_test_unit({
                    unit_id = "atk",
                    card_name = "Knight",
                    owner = "player1",
                    position = { 5, 1, 5 },
                    exhausted = false,
                    stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "def",
                    card_name = "Runner",
                    owner = "player2",
                    position = { 5.5, 1, 5 },
                    health = 10,
                    max_health = 10,
                    stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
                })
                Actions.begin_activation("atk")
            end)

            it("calls back EXACTLY once with a result table instead of freezing the turn", function()
                break_die_prompt()

                local calls = 0
                local result
                Actions.perform_attack("atk", "def", "melee", function(r)
                    calls = calls + 1
                    result = r
                end)

                assert.are.equal(1, calls, "0 = frozen turn (the pre-fix behaviour), 2 = double-resolved")
                assert.is_table(result, "Phases._action_attack reads result.valid / result.reason off a table")
                assert.is_false(result.valid)
                assert.is_string(result.reason)
                assert.are.equal(10, State.units["def"].health, "no roll happened, so no damage was ever applied")
                assert.is_nil(State.pending_decision, "the unrenderable decision must not be left stuck in the slot")
            end)

            it("refunds the AP, exactly as the validation-failure branches do", function()
                break_die_prompt()

                Actions.perform_attack("atk", "def", "melee", function() end)

                assert.are.equal(2, Actions.get_current_ap(), "no attack happened, so the AP comes back")
            end)

            it("drops the undo snapshot (on_attack_declared and any provoked free hit already fired)", function()
                break_die_prompt()

                Actions.perform_attack("atk", "def", "melee", function() end)

                assert.is_false(
                    State.undo_available,
                    "same reasoning as the post-retaliation cancel at actions.lua:576-587"
                )
            end)

            it("prints one player-visible line naming the effect", function()
                break_die_prompt()
                local msgs, restore = capture_print()

                Actions.perform_attack("atk", "def", "melee", function() end)

                restore()
                local beacon = find_beacon(msgs, "die roll could not be prompted")
                assert.is_not_nil(beacon, "a silently lost attack is indistinguishable from 'nothing happened'")
                assert.is_truthy(beacon:find("Attack", 1, true))
                assert.is_truthy(beacon:find("Knight", 1, true))
                assert.is_truthy(beacon:find("Runner", 1, true))
            end)
        end)

        -- --- Idiom back-fill: Actions.execute_granted_ap_action (:~1376) ---
        -- This on_refused already existed (S23) but was SILENT, and its caller
        -- (Phases._drain_granted_free_actions, phases.lua:3349) signs the
        -- callback `function(_result)` and discards the reason -- so a Last
        -- Wail / Adrenaline Rush grant simply evaporated on screen.
        describe("Actions.execute_granted_ap_action", function()
            it("refunds the grant AND prints one player-visible line", function()
                State.add_test_unit({
                    unit_id = "ga_caster",
                    card_name = "Caster",
                    owner = "player1",
                    position = { 0, 1, 0 },
                })
                State.add_test_unit({
                    unit_id = "ga_ally",
                    card_name = "Fighter",
                    owner = "player1",
                    position = { 3, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "ga_enemy",
                    card_name = "Brute",
                    owner = "player2",
                    health = 20,
                    max_health = 20,
                    position = { 3.5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                Actions.begin_activation("ga_caster")
                table.insert(State.current_activation.granted_actions, {
                    unit_id = "ga_ally",
                    action = "ap_action",
                    ap_budget = 1,
                })

                break_die_prompt()
                local msgs, restore = capture_print()

                local calls = 0
                local result
                Actions.execute_granted_ap_action("ga_ally", "attack", {
                    target_id = "ga_enemy",
                    attack_type = "melee",
                }, function(r)
                    calls = calls + 1
                    result = r
                end)

                restore()

                assert.are.equal(1, calls)
                assert.is_false(result.valid)
                assert.are.equal(20, State.units["ga_enemy"].health, "no roll happened, so no damage")
                local beacon = find_beacon(msgs, "die roll could not be prompted")
                assert.is_not_nil(beacon, "the caller discards result.reason, so the refusal must print for itself")
                assert.is_truthy(beacon:find("Granted attack", 1, true))
                assert.is_truthy(beacon:find("Fighter", 1, true))
                assert.is_truthy(beacon:find("Brute", 1, true))
            end)
        end)

        -- ------- 2. Actions._resolve_free_attack (actions.lua:~1108) -------
        describe("Actions._resolve_free_attack", function()
            local function make_unit(opts)
                local uid = State.add_test_unit(opts)
                EffectRegistry.register_unit_skills(uid)
                return uid
            end

            it("calls back EXACTLY once with a TABLE (the Cleave drain reads result.defeated)", function()
                make_unit({
                    unit_id = "fr_atk",
                    card_name = "Revenant",
                    owner = "player2",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "fr_tgt",
                    card_name = "Scout",
                    owner = "player1",
                    position = { 0.5, 1, 0 },
                    health = 10,
                    max_health = 10,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                break_die_prompt()

                local calls = 0
                local result = "unset"
                Actions._resolve_free_attack("fr_atk", "fr_tgt", "melee", nil, function(r)
                    calls = calls + 1
                    result = r
                end)

                assert.are.equal(1, calls, "0 = the caller's chain never advances")
                assert.is_table(result, "a nil result would blow up any caller that reads result.defeated")
                assert.is_false(result.valid)
                assert.is_nil(result.defeated)
                assert.are.equal(10, State.units["fr_tgt"].health)
                assert.is_nil(State.pending_decision)
            end)

            it("prints one player-visible line naming the free attack that was lost", function()
                make_unit({
                    unit_id = "fr_atk",
                    card_name = "Revenant",
                    owner = "player2",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "fr_tgt",
                    card_name = "Scout",
                    owner = "player1",
                    position = { 0.5, 1, 0 },
                    health = 10,
                    max_health = 10,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                break_die_prompt()
                local msgs, restore = capture_print()

                Actions._resolve_free_attack(
                    "fr_atk",
                    "fr_tgt",
                    "melee",
                    { roll = { reason = "overwatch" } },
                    function() end
                )

                restore()
                local beacon = find_beacon(msgs, "die roll could not be prompted")
                assert.is_not_nil(beacon)
                assert.is_truthy(beacon:find("overwatch", 1, true), "the beacon names WHICH free attack was lost")
                assert.is_truthy(beacon:find("Revenant", 1, true))
                assert.is_truthy(beacon:find("Scout", 1, true))
            end)

            -- Overwatch (effects/templates.lua, the `overwatch_pow:` handler)
            -- registers a temporary "+2 POW" on_compute_stat handler (pow_mod
            -- since S53) and tears it down
            -- with Events.off(pow_source) INSIDE the free-attack callback. A
            -- refusal that never reached the callback therefore left that
            -- handler on the holder for the REST OF THE GAME. Reaching the
            -- callback is the whole fix -- no extra teardown is needed on the
            -- refusal path. This drives that exact shape.
            --
            -- ⚠️ TEARDOWN ONLY. The handler below is a hand-copy, so this
            -- example pins nothing about which stat production writes; that is
            -- pinned by spec/s53_bonus_damage_spec.lua (g)'s graze example.
            it("reaches the caller's teardown, so Overwatch's temporary +2 POW handler cannot leak", function()
                make_unit({
                    unit_id = "ow_holder",
                    card_name = "Sentinel",
                    owner = "player2",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "5/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "ow_mover",
                    card_name = "Scout",
                    owner = "player1",
                    position = { 0.5, 1, 0 },
                    health = 10,
                    max_health = 10,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                break_die_prompt()

                local pow_source = "overwatch_pow:ow_holder"
                Events.on("on_compute_stat", function(p)
                    if p.unit_id ~= "ow_holder" then
                        return
                    end
                    -- S53: Overwatch's +2 rides pow_mod (R-S52-5), mirrored here.
                    if p.stat_name == "pow_mod" then
                        p.value = p.value + 2
                    end
                end, { source_id = pow_source, priority = 3 })
                assert.are.equal(2, Combat.effective_stat("ow_holder", "pow_mod"), "the +2 is live before the shot")

                local torn_down = false
                Actions._resolve_free_attack(
                    "ow_holder",
                    "ow_mover",
                    "melee",
                    { roll = { reason = "overwatch" } },
                    function()
                        Events.off(pow_source)
                        torn_down = true
                    end
                )

                assert.is_true(torn_down, "the callback IS Overwatch's teardown site")
                assert.are.equal(
                    0,
                    Combat.effective_stat("ow_holder", "pow_mod"),
                    "the temporary +2 POW handler must not survive a refused prompt"
                )
            end)

            -- END-TO-END, not unit-level: perform_attack -> post-hit
            -- Combat.resolve_retaliation -> kill -> Phases.
            -- _drain_retaliation_cleave (phases.lua:2807) -> here. That drain's
            -- after_fn is combat.lua's `_finish` (on_retaliation_resolved + the
            -- resolve_retaliation callback), reachable ONLY from this
            -- callback, so a refusal used to leave resolve_retaliations never
            -- advancing and Phases._action_after_activation never firing --
            -- turn frozen mid enemy-activation, nothing printed.
            it("retaliation-Cleave: a refused free-attack roll still completes the retaliation", function()
                make_unit({
                    unit_id = "cl_ret",
                    card_name = "Revenant",
                    owner = "player2",
                    position = { 0, 1, 0 },
                    health = 12,
                    max_health = 12,
                    skills = { { name = "Cleave", level = 1 } },
                    stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
                })
                make_unit({
                    unit_id = "cl_victim",
                    card_name = "Victim",
                    owner = "player1",
                    position = { 0.5, 1, 0 },
                    health = 1,
                    max_health = 1,
                    stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
                })
                make_unit({
                    unit_id = "cl_next",
                    card_name = "Bystander",
                    owner = "player1",
                    position = { 0, 1, 0.5 },
                    health = 20,
                    max_health = 20,
                    stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
                })

                -- One-shot override: the RETALIATION swing rolls 20 (and kills,
                -- arming Cleave); the free attack that follows finds no
                -- override left and raises the real prompt, which then fails.
                Combat._die_override = 20
                Combat._die_override_persist = false

                local cleave_prompts = 0
                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    elseif d.type == "cleave_attack" then
                        cleave_prompts = cleave_prompts + 1
                        State.resolve_decision({ target_id = "cl_next", attack_type = "melee" })
                    end
                end

                local retal_resolved = false
                Events.on("on_retaliation_resolved", function()
                    retal_resolved = true
                end, { source_id = "cleave_refusal_probe" })

                local msgs, restore = capture_print()
                local chain_advanced = 0
                Combat.resolve_retaliation("cl_ret", "cl_victim", function()
                    chain_advanced = chain_advanced + 1
                end, "retaliation")
                restore()
                Events.off("cleave_refusal_probe")

                assert.is_nil(State.units["cl_victim"], "the retaliation itself resolved and killed")
                assert.are.equal(1, cleave_prompts, "Cleave was granted and the free attack was chosen")
                assert.are.equal(
                    1,
                    chain_advanced,
                    "resolve_retaliation's callback -- the caller's drain -- must advance EXACTLY once "
                        .. "(0 = the frozen turn this fix removes)"
                )
                assert.is_true(retal_resolved, "on_retaliation_resolved must still fire for the swing that DID happen")
                assert.are.equal(
                    20,
                    State.units["cl_next"].health,
                    "no roll happened, so the free attack dealt nothing"
                )
                assert.is_nil(State.pending_decision, "nothing left stuck in the single decision slot")
                assert.is_not_nil(
                    find_beacon(msgs, "die roll could not be prompted"),
                    "the lost Cleave free attack must be announced, not silently dropped"
                )
            end)
        end)
    end)

    -- =========================================================
    -- S24 Stage 5 STEP 3: the on_move_resolved continuations channel,
    -- driven through the two GRANTED-move emitters.
    --
    -- Actions.execute_granted_move and the move branch of
    -- Actions.execute_granted_ap_action now fire on_move_resolved with a
    -- `continuations` table and drain it BEFORE their tail, so a handler that
    -- must suspend on a player prompt — today the Hazardous terrain tick — can
    -- defer instead of resolving inline (and instead of being silently skipped,
    -- which is what the 3-arg Combat.apply_damage did to Persist / Protection /
    -- Distract).
    --
    -- WHY THESE TWO SITES CARRY THE STAGE. On a normal self-move the mover IS
    -- the activating unit, exhausted at begin_activation (actions.lua:139), so
    -- its own Persist can never pay the cost — those emitters mostly unlock
    -- Protection. A GRANTED move is made by a still-refreshed ally, which is
    -- where Persist genuinely becomes reachable on a lethal terrain tick.
    --
    -- Everything below drives the REAL emitter and the REAL handler. A spec
    -- that fires on_move_resolved itself proves nothing here: it cannot see
    -- whether the emitter offered the queue, whether it drained it, or whether
    -- it ran its tail too early.
    -- =========================================================

    describe("on_move_resolved continuations (granted moves)", function()
        local HAZARD_LEVEL = 3

        local function make_unit(opts)
            local uid = State.add_test_unit(opts)
            EffectRegistry.register_unit_skills(uid)
            return uid
        end

        ---Hazardous 3 over the 6"x6" square centred on the origin.
        ---`regions = {}` keeps it a pure damage piece: a tall/short region would
        ---make Movement.validate_move reject the destination and the move under
        ---test would never happen.
        local function hazard_at_origin()
            Terrain.register_terrain({
                guid = "haz",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                regions = {},
                skills = { { name = "Hazardous", level = HAZARD_LEVEL } },
            })
        end

        ---Activate a granter well clear of the hazard and hand a refreshed ally
        ---a grant. The ally starts at {4,1,0} — outside the piece even with its
        ---0.4" rim — and every test moves it to the centre, {0,1,0}.
        ---@param action string "move" (execute_granted_move) or "ap_action"
        ---@param mover_opts table add_test_unit options for the ally
        ---@return string mover_id
        local function seed_grant(action, mover_opts)
            hazard_at_origin()
            make_unit({
                unit_id = "granter",
                card_name = "Caster",
                owner = "player1",
                position = { 40, 1, 40 },
                health = 10,
                max_health = 10,
            })

            mover_opts.unit_id = "mover"
            mover_opts.card_name = mover_opts.card_name or "Runner"
            mover_opts.owner = mover_opts.owner or "player1"
            mover_opts.position = mover_opts.position or { 4, 1, 0 }
            mover_opts.max_health = mover_opts.max_health or 10
            -- spd 6 so the 4" walk onto the hazard clears validate_move with
            -- room to spare; the default 4 sits exactly on the limit.
            mover_opts.stats = mover_opts.stats or { acc = 0, pow = "2/1", rng = 0, spd = 6, def = 3, hp = 10 }
            local mover = make_unit(mover_opts)

            State.initiative = "player1"
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            Actions.begin_activation("granter")
            table.insert(State.current_activation.granted_actions, {
                unit_id = mover,
                action = action,
                ap_budget = 2,
            })
            return mover
        end

        ---Stand-in for Overwatch: an on_move_resolved handler that takes the
        ---single decision slot INLINE, during the fire, with `resumes_flow`.
        local function inline_resumes_flow_raiser()
            Events.on("on_move_resolved", function()
                State.set_pending_decision({
                    type = "die_roll",
                    player_key = "player2",
                    resumes_flow = true,
                    callback = function() end,
                })
            end, { source_id = "spec_inline_raiser", priority = 2 })
        end

        -- ---------------------------------------------------------
        -- 1. Actions.execute_granted_move
        -- ---------------------------------------------------------

        describe("Actions.execute_granted_move", function()
            it("defers the Hazardous tick onto the queue and drains it before the tail", function()
                local mover = seed_grant("move", { health = 10 })

                -- Priority 4 = after the terrain handler (priority 3), so this
                -- observes the state the fire leaves behind.
                local queued_at_fire, health_at_fire
                Events.on("on_move_resolved", function(data)
                    queued_at_fire = data.continuations and #data.continuations
                    health_at_fire = State.units[mover].health
                end, { source_id = "spec_probe", priority = 4 })

                local calls, health_at_callback = 0, nil
                Actions.execute_granted_move(mover, { 0, 1, 0 }, function(r)
                    calls = calls + 1
                    health_at_callback = State.units[mover].health
                    assert.is_true(r.valid)
                end)

                assert.are.equal(1, queued_at_fire, "the emitter must OFFER the queue and the tick must defer onto it")
                assert.are.equal(10, health_at_fire, "no damage may land while the fire is still running")
                assert.are.equal(1, calls, "the tail runs exactly once")
                assert.are.equal(7, health_at_callback, "the tail must run AFTER the drain, not beside it")
                assert.are.equal(7, State.units[mover].health)
            end)

            -- THE REACHABILITY CLAIM THIS WHOLE STAGE EXISTS FOR. Assert the
            -- REACTION, not the damage: before the channel the lethal tick ran
            -- through the 3-arg apply_damage, payload.continuations stayed nil,
            -- and Persist's handler early-returned — the ally just died.
            it("raises the moving ally's Persist prompt on a lethal Hazardous tick", function()
                local mover = seed_grant("move", {
                    health = HAZARD_LEVEL, -- exactly lethal
                    skills = { { name = "Persist", level = 1 } },
                })

                assert.are.equal("granter", State.current_activation.unit_id)
                assert.is_false(
                    State.units[mover].exhausted,
                    "the mover is NOT the activating unit, so it is still refreshed and can pay Persist's cost"
                )

                local calls = 0
                Actions.execute_granted_move(mover, { 0, 1, 0 }, function()
                    calls = calls + 1
                end)

                assert.is_not_nil(State.pending_decision, "the lethal terrain tick must reach Persist")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key, "routed to the MOVER's seat")
                assert.are.equal(0, calls, "the granted-action drain must WAIT on the prompt, not resume over it")
                assert.are.equal(HAZARD_LEVEL, State.units[mover].health, "no damage while the prompt is open")

                State.resolve_decision({ persist = true })

                assert.are.equal(1, calls, "answering the prompt completes the drain and runs the tail exactly once")
                assert.are.equal(1, State.units[mover].health, "Persist survives at exactly 1 HP")
                assert.is_true(State.units[mover].exhausted, "and pays by exhausting")
                assert.is_not_nil(State.current_activation, "the granter's activation is untouched")
            end)

            -- The other half of the lethal case: no Persist, so the mover just
            -- dies INSIDE the drain. process_defeat is itself async now (the
            -- tick threads `done` into its 3-arg form), so the risk here is a
            -- silent freeze — a drain that never reaches its terminal leaves the
            -- granted-action chain hanging with no error printed.
            it("still completes the drain and the tail when the tick kills the mover", function()
                local mover = seed_grant("move", { health = HAZARD_LEVEL })

                local calls = 0
                Actions.execute_granted_move(mover, { 0, 1, 0 }, function()
                    calls = calls + 1
                end)

                assert.is_nil(State.units[mover], "the 0-HP mover must be removed, not left as a ghost")
                assert.are.equal(1, calls, "0 = the granted-action chain froze mid-drain")
                assert.is_nil(State.pending_decision, "nothing left stuck in the single decision slot")
                assert.is_not_nil(State.current_activation, "the GRANTER's activation survives its ally's death")
                assert.are.equal("granter", State.current_activation.unit_id)
            end)

            -- FAILURE MODE A (S19 shape). Events.drain_continuations is
            -- advance-on-failure, and the Hazardous tick resolves INLINE when it
            -- is not lethal — so the tail runs inside the drain's own pcall. A
            -- throw in the tail is swallowed and would re-advance the drain,
            -- calling the granted-action drain's callback a SECOND time.
            it("runs the tail exactly once even when the tail itself throws", function()
                local mover = seed_grant("move", { health = 10 })

                local calls = 0
                Actions.execute_granted_move(mover, { 0, 1, 0 }, function()
                    calls = calls + 1
                    error("the caller's drain blew up downstream of the move")
                end)

                assert.are.equal(1, calls, "2 = double prompt / double handoff, the regression this guard exists for")
                assert.are.equal(7, State.units[mover].health, "and the tick still applied exactly once")
            end)

            -- ORDER RULE. Overwatch raises INLINE during the fire while
            -- Hazardous DEFERS. What yields is therefore the DRAIN, not the bare
            -- tail: draining straight after the fire would put a Persist prompt
            -- over the live Overwatch prompt — the same single-slot clobber, one
            -- layer up.
            it("yields the DRAIN (not just the tail) to an inline resumes_flow raiser", function()
                local mover = seed_grant("move", { health = 10 })
                inline_resumes_flow_raiser()

                local calls = 0
                Actions.execute_granted_move(mover, { 0, 1, 0 }, function()
                    calls = calls + 1
                end)

                assert.is_not_nil(Phases._move_continuation, "the outstanding work must be stashed, not dropped")
                assert.are.equal("die_roll", State.pending_decision.type, "the inline raiser still owns the slot")
                assert.are.equal(10, State.units[mover].health, "the queued tick has NOT run yet")
                assert.are.equal(0, calls)

                -- The raiser's chain ends; the real machinery pops the stash.
                State.clear_pending_decision()
                Phases._resume_after_move("player1")

                assert.are.equal(7, State.units[mover].health, "the drain runs after the inline chain, not before")
                assert.are.equal(1, calls)
                assert.is_nil(Phases._move_continuation)
            end)

            -- The stashed closure is a queue-runner, not a plain tail: the
            -- one-shot terminal inside Events.drain_continuations guards
            -- `on_done` only, so re-entering the scheduler would re-run every
            -- queued continuation and tick the hazard twice.
            it("cannot double-apply the queued tick if the stashed continuation is re-entered", function()
                local mover = seed_grant("move", { health = 10 })
                inline_resumes_flow_raiser()

                local calls = 0
                Actions.execute_granted_move(mover, { 0, 1, 0 }, function()
                    calls = calls + 1
                end)

                local stashed = Phases._move_continuation
                assert.is_function(stashed)
                State.clear_pending_decision()

                stashed()
                stashed()

                assert.are.equal(7, State.units[mover].health, "4 = the tick applied twice")
                assert.are.equal(1, calls)
            end)

            it("still calls back exactly once when nothing defers", function()
                -- No terrain at all: the fire has no async handler, the queue
                -- drains empty, and the tail runs inline as it always did.
                make_unit({ unit_id = "granter", owner = "player1", position = { 40, 1, 40 }, max_health = 10 })
                local mover = make_unit({
                    unit_id = "mover",
                    owner = "player1",
                    position = { 4, 1, 0 },
                    max_health = 10,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 6, def = 3, hp = 10 },
                })
                State.initiative = "player1"
                State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
                Actions.begin_activation("granter")
                table.insert(State.current_activation.granted_actions, { unit_id = mover, action = "move" })

                local calls, result = 0, nil
                Actions.execute_granted_move(mover, { 0, 1, 0 }, function(r)
                    calls = calls + 1
                    result = r
                end)

                assert.are.equal(1, calls)
                assert.is_true(result.valid)
                assert.are.equal(0, State.units[mover].position[1], "the move still landed")
            end)
        end)

        -- ---------------------------------------------------------
        -- 2. Actions.execute_granted_ap_action, move branch
        -- ---------------------------------------------------------

        describe("Actions.execute_granted_ap_action (move branch)", function()
            it("defers the Hazardous tick onto the queue and drains it before the tail", function()
                local mover = seed_grant("ap_action", { health = 10 })

                local queued_at_fire
                Events.on("on_move_resolved", function(data)
                    queued_at_fire = data.continuations and #data.continuations
                end, { source_id = "spec_probe", priority = 4 })

                local calls, health_at_callback = 0, nil
                Actions.execute_granted_ap_action(mover, "move", { destination = { 0, 1, 0 } }, function(r)
                    calls = calls + 1
                    health_at_callback = State.units[mover].health
                    assert.is_true(r.valid)
                end)

                assert.are.equal(1, queued_at_fire, "this emitter must offer the queue too")
                assert.are.equal(1, calls)
                assert.are.equal(7, health_at_callback, "the tail must run AFTER the drain")
            end)

            it("raises the moving ally's Persist prompt on a lethal Hazardous tick", function()
                local mover = seed_grant("ap_action", {
                    health = HAZARD_LEVEL,
                    skills = { { name = "Persist", level = 1 } },
                })

                local calls = 0
                Actions.execute_granted_ap_action(mover, "move", { destination = { 0, 1, 0 } }, function()
                    calls = calls + 1
                end)

                assert.is_not_nil(State.pending_decision, "the sub-activation's lethal tick must reach Persist")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key)
                assert.are.equal(0, calls, "the sub-activation must not resume over the prompt")
                assert.are.equal(HAZARD_LEVEL, State.units[mover].health)

                State.resolve_decision({ persist = true })

                assert.are.equal(1, calls)
                assert.are.equal(1, State.units[mover].health)
                assert.is_true(State.units[mover].exhausted)
            end)

            it("runs the tail exactly once even when the tail itself throws", function()
                local mover = seed_grant("ap_action", { health = 10 })

                local calls = 0
                Actions.execute_granted_ap_action(mover, "move", { destination = { 0, 1, 0 } }, function()
                    calls = calls + 1
                    error("the sub-activation's step loop blew up")
                end)

                assert.are.equal(1, calls, "2 = the sub-activation resumed twice")
                assert.are.equal(7, State.units[mover].health)
            end)

            it("yields the DRAIN (not just the tail) to an inline resumes_flow raiser", function()
                local mover = seed_grant("ap_action", { health = 10 })
                inline_resumes_flow_raiser()

                local calls = 0
                Actions.execute_granted_ap_action(mover, "move", { destination = { 0, 1, 0 } }, function()
                    calls = calls + 1
                end)

                assert.is_not_nil(Phases._move_continuation)
                assert.are.equal(10, State.units[mover].health, "the queued tick has NOT run yet")
                assert.are.equal(0, calls)

                State.clear_pending_decision()
                Phases._resume_after_move("player1")

                assert.are.equal(7, State.units[mover].health)
                assert.are.equal(1, calls)
            end)
        end)
    end)
end)
