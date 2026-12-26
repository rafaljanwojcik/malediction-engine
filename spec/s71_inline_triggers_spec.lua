-- S71 / register D-22: THE THREE INLINE TRIGGERS QUEUE (game_rules.md section 14.4).
--
-- WHAT WAS WRONG. Events.fire_ordered (S66, G3) can only order a handler that
-- QUEUES a continuation: a "trigger" is a priority-3 owned handler that grew
-- payload.continuations while it ran. Energy Drain (on_attack_resolved),
-- Martyr's Blessing and Essence Binder (on_unit_defeated) acted INLINE during
-- the fire, so they were never captured and never offered: the heal / the
-- echo always landed before every queued trigger, whatever the owner wanted.
--
-- THE STAKES. Energy Drain + Recoil on one attacker: at full HP heal-first
-- wastes the heal (ends max - 1); at 1 HP Recoil-first kills the bearer.
-- Martyr's Blessing + Death Throes on one dying unit: a 1-HP ally within 3"
-- lives or dies by the order. Essence Binder + Liastrum Transmuter: the
-- Liastrum discount reads player.echo at DRAIN time, so Liastrum-first does
-- not see the Essence Binder echo.
--
-- WHAT THIS PINS. Gate at fire time, the effect queued as ONE thunk when the
-- emitter seeds a continuations table, the inline effect kept for a plain fire
-- (no table). Cleave / Hit and Run still set their flags inline.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    _tts_mock.restore()
end)

local STATS = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 }

local function unit(id, owner, opts)
    opts = opts or {}
    local stats = {}
    for k, v in pairs(STATS) do
        stats[k] = v
    end
    for k, v in pairs(opts.stats or {}) do
        stats[k] = v
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        skills = opts.skills or {},
        attachments = {},
        stats = stats,
        max_health = opts.max_health or 10,
        health = opts.health,
        card_name = opts.card_name,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activation(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Actions.begin_activation(uid)
end

---An auto-resolver that records every prompt in `seen` and answers the
---section 14.4 ORDER prompt by picking the option whose label starts with
---`first` (nil / no match -> "default", the handler order). Everything
---else gets `{}` (decline / default).
local function resolver(seen, first)
    return function(entry)
        table.insert(seen, entry)
        if entry.type == "concurrent_trigger_order" then
            if first then
                for _, o in ipairs(entry.context.options) do
                    if o.label:sub(1, #first) == first then
                        return { card_name = o.value }
                    end
                end
            end
            return "default"
        end
        return {}
    end
end

local function of_type(seen, t)
    local out = {}
    for _, e in ipairs(seen) do
        if e.type == t then
            table.insert(out, e)
        end
    end
    return out
end

local function labels(entry)
    local out = {}
    for _, o in ipairs(entry.context.options) do
        table.insert(out, o.label)
    end
    table.sort(out)
    return table.concat(out, " | ")
end

describe("S71 the inline triggers queue so section 14.4 can order them", function()
    -- =====================================================================
    describe("Energy Drain vs Recoil (perform_attack)", function()
        -- attacker T (player1): Energy Drain 2 + Recoil; a natural 20 is a crit
        -- hit for 10 on a 20-HP defender, which survives -- no retaliation, no
        -- defeat, only the attacker's two triggers
        local function setup(hp, skills)
            unit("T", "player1", {
                skills = skills or { { name = "Energy Drain", level = 2 }, { name = "Recoil", level = 1 } },
                stats = { acc = 5, pow = "7/3", def = 12 },
                max_health = 20,
                health = hp,
                card_name = "Fleshripper",
            })
            unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 20, health = 20 })
            activation("T")
            Combat._die_override = 20
            Combat._die_override_persist = true
        end

        it("I1. one concurrent_trigger_order at the attacker's seat naming both triggers", function()
            setup(20)
            local seen = {}
            State._decision_auto_resolver = resolver(seen, nil)
            local calls = 0
            Actions.perform_attack("T", "A", "melee", function()
                calls = calls + 1
            end)
            assert.are.equal(1, calls, "the attack callback ran once")
            local orders = of_type(seen, "concurrent_trigger_order")
            assert.are.equal(1, #orders, "one order prompt (two triggers, n - 1 = 1)")
            assert.are.equal(0, #of_type(seen, "concurrent_trigger_side"), "one seat: no side prompt")
            assert.are.equal("player1", orders[1].player_key)
            assert.are.equal("on_attack_resolved", orders[1].context.event)
            assert.are.equal("Energy Drain — Fleshripper | Recoil — Fleshripper", labels(orders[1]))
        end)

        it("I2. Recoil first at full HP -> 19 then the heal: the bearer ends at 20", function()
            setup(20)
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Recoil")
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal(1, #of_type(seen, "concurrent_trigger_order"))
            assert.are.equal(20, State.units.T.health)
        end)

        it("I3. Energy Drain first (and the default order) -> the heal is wasted: 19", function()
            setup(20)
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Energy Drain")
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal(1, #of_type(seen, "concurrent_trigger_order"))
            assert.are.equal(19, State.units.T.health)

            reset_all()
            setup(20)
            seen = {}
            State._decision_auto_resolver = resolver(seen, nil) -- "default"
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal(1, #of_type(seen, "concurrent_trigger_order"))
            assert.are.equal(19, State.units.T.health, "the default keeps the handler order: Energy Drain first")
        end)

        it("I4. at 1 HP, Recoil first kills the bearer; the heal thunk no-ops; the callback runs once", function()
            setup(1)
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Recoil")
            local calls = 0
            Actions.perform_attack("T", "A", "melee", function()
                calls = calls + 1
            end)
            assert.are.equal(1, #of_type(seen, "concurrent_trigger_order"))
            assert.is_nil(State.units.T, "Recoil resolved first and defeated the bearer")
            assert.are.equal(1, calls)
        end)

        it("I5. Energy Drain alone -> no prompt, the heal lands (control)", function()
            setup(15, { { name = "Energy Drain", level = 2 } })
            local seen = {}
            State._decision_auto_resolver = resolver(seen, nil)
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal(0, #of_type(seen, "concurrent_trigger_order"))
            assert.are.equal(0, #of_type(seen, "concurrent_trigger_side"))
            assert.are.equal(17, State.units.T.health)
        end)

        it("I5b. with a continuations table Energy Drain QUEUES one thunk and heals only when drained", function()
            unit("T", "player1", { skills = { { name = "Energy Drain", level = 2 } }, max_health = 20, health = 10 })
            local payload = {
                attacker_id = "T",
                target_id = "A",
                attack_type = "melee",
                result = { result_type = "hit", damage = 3 },
                continuations = {},
            }
            Events.fire_ordered("on_attack_resolved", payload)
            assert.are.equal(1, #payload.continuations, "one queued thunk")
            assert.are.equal(10, State.units.T.health, "nothing healed during the fire")
            Events.drain_continuations(payload.continuations)
            assert.are.equal(12, State.units.T.health)
        end)

        it("I5c. the gate stays at fire time: a miss queues nothing", function()
            unit("T", "player1", { skills = { { name = "Energy Drain", level = 2 } }, max_health = 20, health = 10 })
            local payload = {
                attacker_id = "T",
                target_id = "A",
                attack_type = "melee",
                result = { result_type = "miss", damage = 0 },
                continuations = {},
            }
            Events.fire_ordered("on_attack_resolved", payload)
            assert.are.equal(0, #payload.continuations)
        end)
    end)

    -- =====================================================================
    describe("Martyr's Blessing vs Death Throes (async process_defeat)", function()
        -- D (player2) dies holding Martyr's Blessing (heal 5) and Death Throes 2;
        -- B (player2) is a 1-HP ally 1" away; the killer K is far off.
        local function setup(skills)
            unit("K", "player1", { position = { 20, 1, 0 }, stats = { def = 16 } })
            unit("D", "player2", {
                position = { 1, 1, 0 },
                skills = skills or { { name = "Martyr's Blessing", level = 1 }, { name = "Death Throes", level = 2 } },
                health = 1,
                card_name = "Martyr",
            })
            unit("B", "player2", { position = { 2, 1, 0 }, health = 1, max_health = 10 })
        end

        local function kill_d()
            local finished = 0
            Combat.apply_damage("D", 5, { source = "test" }, function()
                if State.units.D and Combat.check_defeat("D") then
                    Combat.process_defeat("D", "K", function()
                        finished = finished + 1
                    end)
                end
            end)
            return finished
        end

        it("I6a. one concurrent_trigger_order at the dying unit's seat; heal first -> the ally lives", function()
            setup()
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Martyr's Blessing")
            assert.are.equal(1, kill_d(), "the defeat completed once")
            local orders = of_type(seen, "concurrent_trigger_order")
            assert.are.equal(1, #orders)
            assert.are.equal("player2", orders[1].player_key)
            assert.are.equal("on_unit_defeated", orders[1].context.event)
            assert.are.equal("Death Throes — Martyr | Martyr's Blessing — Martyr", labels(orders[1]))
            assert.is_nil(State.units.D)
            assert.is_truthy(State.units.B, "healed to 6 first, then Death Throes' 2")
            assert.are.equal(4, State.units.B.health)
        end)

        it("I6b. Death Throes first -> the 1-HP ally dies before the heal", function()
            setup()
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Death Throes")
            assert.are.equal(1, kill_d())
            assert.are.equal(1, #of_type(seen, "concurrent_trigger_order"))
            assert.is_nil(State.units.B, "Death Throes landed first")
        end)

        it("I7. Martyr's Blessing alone -> no prompt, the allies heal (control)", function()
            setup({ { name = "Martyr's Blessing", level = 1 } })
            local seen = {}
            State._decision_auto_resolver = resolver(seen, nil)
            assert.are.equal(1, kill_d())
            assert.are.equal(0, #of_type(seen, "concurrent_trigger_order"))
            assert.are.equal(6, State.units.B.health)
            assert.are.equal(10, State.units.K.health, "an enemy is not healed")
        end)

        it("I7b. with a continuations table Martyr's Blessing QUEUES one thunk and heals only when drained", function()
            -- (Cover-gap round: this example used to remove the dying unit by
            -- hand before the drain to "pin" fire-time collection. No player
            -- reaches that state -- process_defeat removes the unit in the
            -- finalize AFTER the drain -- so the step is gone; the reachable
            -- stake of fire-time collection is I7c.)
            setup({ { name = "Martyr's Blessing", level = 1 } })
            local payload = { unit_id = "D", owner = "player2", continuations = {} }
            Events.fire_ordered("on_unit_defeated", payload)
            assert.are.equal(1, #payload.continuations)
            assert.are.equal(1, State.units.B.health, "nothing healed during the fire")
            Events.drain_continuations(payload.continuations)
            assert.are.equal(6, State.units.B.health)
        end)

        it(
            'I7c. targets are collected at FIRE time: an ally pushed out of 3" by an earlier trigger is still healed',
            function()
                -- The reachable stake. K (player1) kills D during K's activation;
                -- D's Martyr's Blessing (player2) and K's owner's Liastrum
                -- Transmuter (player1) both trigger -> one side prompt at the
                -- initiative seat; player1 first -> Liastrum casts a discounted
                -- Heartstab Blast on K's ally KA, which deals 3 to D's ally B
                -- (nearby KA, not D) and pushes it 2" away from KA -- out of 3" of
                -- D. Then the heal: collected at fire time, B (in range when D
                -- died) is healed; a drain-time collection would miss it.
                -- Geometry (rim-to-rim, 0.75" fallback radius): D-B centre 4.4 ->
                -- rim 2.9 (in range); KA-B rim 0.5 (nearby); KA-D rim 3.33 (D is
                -- not hit); B pushed to z = 2 -> D-B rim 3.33 (out of range).
                unit("K", "player1", { position = { -10, 1, 0 } })
                unit("KA", "player1", { position = { 4.4, 1, -2 } })
                unit("D", "player2", {
                    position = { 0, 1, 0 },
                    skills = { { name = "Martyr's Blessing", level = 1 } },
                    health = 1,
                    card_name = "Martyr",
                })
                unit("B", "player2", { position = { 4.4, 1, 0 }, health = 4, max_health = 10 })
                Legacies._register_liastrum_transmuter("player1")
                activation("K")
                State.players.player1.echo = 0 -- Heartstab Blast 2, discounted to 0
                State.players.player1.hand = { "Heartstab Blast" }
                local seen = {}
                State._decision_auto_resolver = function(entry)
                    table.insert(seen, entry)
                    if entry.type == "concurrent_trigger_side" then
                        return "player1"
                    end
                    if entry.type == "liastrum_transmuter" then
                        return { card_name = "Heartstab Blast" }
                    end
                    if entry.type == "action_select_spell_target" then
                        return { target_id = "KA" }
                    end
                    return {}
                end
                assert.are.equal(1, kill_d())
                -- S236 (owner's ruling 2026-12-10, deliberately changed from "one side prompt"): Liastrum Transmuter is
                -- hand-gated, so asking the side question would tell its seat's hand; no question, the default
                -- order (the initiative side, player1, first)
                assert.are.equal(0, #of_type(seen, "concurrent_trigger_side"), "a hidden trigger: no side prompt")
                assert.are.equal(1, #of_type(seen, "liastrum_transmuter"), "the killer's trigger went first")
                -- fixture: the push carried B out of 3" of D (centre > 3 + 2 x 0.75)
                assert.is_true(
                    Movement.distance({ 0, 1, 0 }, State.units.B.position) > 4.5,
                    "B was pushed out of range"
                )
                assert.are.equal(6, State.units.B.health, "4 - Heartstab 3 + Martyr's 5: collected at fire time")
            end
        )
    end)

    -- =====================================================================
    describe("Essence Binder vs Liastrum Transmuter (async process_defeat)", function()
        -- U (player1, activating) holds Essence Binder 1; player1 owns
        -- Liastrum Transmuter. Liastrum Discharge costs 3, discounted to 1:
        -- at echo 0 it is affordable ONLY with the Essence Binder echo.
        local function setup()
            unit("U", "player1", {
                skills = { { name = "Essence Binder", level = 1 } },
                stats = { def = 16 },
                card_name = "Reaper",
            })
            unit("E", "player2", { position = { 1, 1, 0 }, health = 1 })
            -- S318 (triage7 A14): the Transmuter offers only a spell with a legal target; Liastrum Discharge aims at
            -- an enemy, so one must still stand once E is defeated
            unit("E2", "player2", { position = { 0, 1, 20 } })
            Legacies._register_liastrum_transmuter("player1")
            activation("U")
            State.players.player1.echo = 0
            State.players.player1.hand = { "Liastrum Discharge" }
        end

        local function kill_e()
            local finished = 0
            Combat.apply_damage("E", 5, { source = "test" }, function()
                if State.units.E and Combat.check_defeat("E") then
                    Combat.process_defeat("E", "U", function()
                        finished = finished + 1
                    end)
                end
            end)
            return finished
        end

        it("I8a. one order prompt at the seat; Essence Binder first -> Liastrum offers the discounted spell", function()
            setup()
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Essence Binder")
            assert.are.equal(1, kill_e())
            local orders = of_type(seen, "concurrent_trigger_order")
            assert.are.equal(1, #orders)
            assert.are.equal("player1", orders[1].player_key)
            assert.are.equal("Essence Binder — Reaper | Liastrum Transmuter", labels(orders[1]))
            local offers = of_type(seen, "liastrum_transmuter")
            assert.are.equal(1, #offers, "the echo was there when Liastrum looked")
            assert.are.same({ "Liastrum Discharge" }, offers[1].context.playable)
            assert.are.equal(1, State.players.player1.echo, "declined: the echo stays")
        end)

        it("I8b. Liastrum first -> it does not see the echo; the echo still lands after", function()
            setup()
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Liastrum")
            assert.are.equal(1, kill_e())
            assert.are.equal(1, #of_type(seen, "concurrent_trigger_order"))
            assert.are.equal(0, #of_type(seen, "liastrum_transmuter"), "no affordable spell at drain time")
            assert.are.equal(1, State.players.player1.echo)
        end)

        it(
            "I8d. an EMPTY hand: Liastrum does not queue, so no order prompt names a no-op (review A, the C8 rule)",
            function()
                setup()
                State.players.player1.hand = {}
                local seen = {}
                State._decision_auto_resolver = resolver(seen, "Essence Binder")
                assert.are.equal(1, kill_e())
                assert.are.equal(0, #of_type(seen, "concurrent_trigger_order"), "one trigger only: no order prompt")
                assert.are.equal(0, #of_type(seen, "liastrum_transmuter"))
                assert.are.equal(1, State.players.player1.echo, "Essence Binder still landed")
            end
        )

        it("I8e. a hand of units only: Liastrum does not queue either", function()
            setup()
            State.players.player1.hand = { "Citadel Crossbowman" }
            local seen = {}
            State._decision_auto_resolver = resolver(seen, "Essence Binder")
            assert.are.equal(1, kill_e())
            assert.are.equal(0, #of_type(seen, "concurrent_trigger_order"))
        end)

        it("I8c. with a continuations table Essence Binder QUEUES one thunk; the gates stay at fire time", function()
            unit("U", "player1", { skills = { { name = "Essence Binder", level = 2 } } })
            State.current_activation = { unit_id = "U", ap = 2 }
            State.players.player1.echo = 0
            local payload = { unit_id = "X", owner = "player2", continuations = {} }
            Events.fire_ordered("on_unit_defeated", payload)
            assert.are.equal(1, #payload.continuations)
            assert.are.equal(0, State.players.player1.echo, "no echo during the fire")
            -- the activation ending before the drain does not cancel the trigger
            State.current_activation = nil
            Events.drain_continuations(payload.continuations)
            assert.are.equal(2, State.players.player1.echo)
            -- an own-unit defeat: gated at fire time, nothing queued
            State.current_activation = { unit_id = "U", ap = 2 }
            local own = { unit_id = "Y", owner = "player1", continuations = {} }
            Events.fire_ordered("on_unit_defeated", own)
            assert.are.equal(0, #own.continuations)
        end)
    end)

    -- =====================================================================
    describe("the inline fallback and the inline fence", function()
        it("I9. a plain Events.fire (no continuations) still heals / adds echo during the fire", function()
            unit("T", "player1", { skills = { { name = "Energy Drain", level = 2 } }, max_health = 20, health = 10 })
            Events.fire("on_attack_resolved", {
                attacker_id = "T",
                target_id = "A",
                attack_type = "melee",
                result = { result_type = "hit", damage = 3 },
            })
            assert.are.equal(12, State.units.T.health, "Energy Drain inline")

            unit("D", "player2", { position = { 1, 1, 0 }, skills = { { name = "Martyr's Blessing", level = 1 } } })
            unit("B", "player2", { position = { 2, 1, 0 }, health = 1 })
            Events.fire("on_unit_defeated", { unit_id = "D", owner = "player2" })
            assert.are.equal(6, State.units.B.health, "Martyr's Blessing inline")

            unit("U", "player1", { position = { 9, 1, 0 }, skills = { { name = "Essence Binder", level = 3 } } })
            State.current_activation = { unit_id = "U", ap = 2 }
            State.players.player1.echo = 0
            Events.fire("on_unit_defeated", { unit_id = "X", owner = "player2" })
            assert.are.equal(3, State.players.player1.echo, "Essence Binder inline")
        end)

        it("I10. Cleave and Hit and Run both QUEUE (S132 / S130)", function()
            -- S130 amended: Hit and Run is offered at the defeat, never banked.
            -- SKILL_DB: "Whenever this unit defeats an enemy, it may perform a
            -- free move."; July 2026 FAQ p34, ONSLAUGHT + HIT AND RUN: the move
            -- comes "before performing their next Onslaught attack? A: Yes."
            -- S132 amended: Cleave queues too -- July 2026 FAQ p35, CLEAVE + HIT
            -- AND RUN: "... can I choose the order in which both abilities would
            -- resolve? A: Yes." -- so both are triggers of the ordered fire (the
            -- order prompt itself is raised when the drain reaches it).
            unit("T", "player1", {
                skills = { { name = "Cleave", level = 1 }, { name = "Hit and Run", level = 1 } },
            })
            State.current_activation = { unit_id = "T", ap = 2 }
            local payload = {
                attacker_id = "T",
                target_id = "A",
                attack_type = "melee",
                defeated = true,
                result = { result_type = "hit", damage = 5 },
                continuations = {},
            }
            Events.fire_ordered("on_attack_resolved", payload)
            -- two triggers -> fire_ordered folds their slices into ONE order step
            assert.are.equal(1, #payload.continuations, "one order step for the two triggers")
            assert.is_not_true(State.current_activation.free_melee_attack, "Cleave not banked")
            assert.is_not_true(State.current_activation.free_move, "not banked")
        end)
    end)
end)
