-- TODO 8 regression: Cleave must fire on a RETALIATION kill, not just on the
-- bearer's own-activation attack. Armored Revenant carries Counterattack +
-- Cleave: an enemy attacks it, the Counterattack kills the attacker, and
-- Cleave should then grant the Revenant — a NON-ACTIVE unit owned by the
-- NON-ACTIVE player — an immediate free melee attack against another nearby
-- enemy.
--
-- Two root causes closed here:
--  (a) Combat.resolve_retaliation never fired on_attack_resolved, so the
--      own-activation Cleave handler (registered on on_attack_resolved) was
--      never reached on a retaliation kill.
--  (b) The own-activation drain (_drain_cleave_attacks) is bound to
--      State.current_activation; a retaliator has none. The combat injection
--      detects Cleave on the retaliation kill path and runs a non-active drain
--      (Phases._drain_retaliation_cleave) instead.
--
-- Decisions locked in for this build:
--  1. The free attack does NOT provoke a counter-retaliation (resolved via the
--     execute_granted_attack core, _resolve_free_attack).
--  2. It chains: a free-attack kill grants another free attack (driven off
--     result.defeated, since a non-active unit has no current_activation flag).
--  3. Both retaliation kinds trigger it — skill "retaliation" (Counterattack)
--     and engagement "free_hit" — same shared _post_retal path, no kind gate.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("phases")
require("bidding")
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
        position = opts.position or { 0, 1, 0 },
        exhausted = opts.exhausted or false,
        health = opts.health or 5,
        max_health = opts.max_health or 5,
        conditions = {},
        attachments = opts.attachments or {},
        deployed_this_round = false,
        stats = opts.stats or { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
        skills = opts.skills or {},
    }
    if EffectRegistry and EffectRegistry.register_unit_skills then
        EffectRegistry.register_unit_skills(uid)
    end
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

describe("Regression: Cleave fires on a retaliation kill (TODO 8)", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = {
            last_player = nil,
            player1_done = false,
            player2_done = false,
        }
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
    end)

    after_each(function()
        Combat._die_override = nil
        Combat._die_override_persist = false
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- A player2 retaliator carrying Cleave + lethal melee pow, in melee reach
    -- of two player1 enemies: a 1-HP "victim" (the retaliation target, dies to
    -- the swing) and a healthy "enemy2" (the Cleave free-attack target).
    local function setup_retaliator_and_two_enemies()
        make_unit("retaliator", "player2", {
            position = { 0, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Counterattack", level = 1 }, { name = "Cleave", level = 1 } },
            stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        make_unit("victim", "player1", {
            position = { 0.5, 1, 0 },
            health = 1,
            max_health = 1,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
        })
        make_unit("enemy2", "player1", {
            position = { 0, 1, 0.5 },
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
        })
    end

    it("fires the Cleave free-attack prompt after a melee retaliation kill", function()
        setup_retaliator_and_two_enemies()
        Combat._die_override = 20
        Combat._die_override_persist = true

        local decisions = {}
        State._on_pending_decision = function(d)
            table.insert(decisions, d)
        end

        Combat.resolve_retaliation("retaliator", "victim", function() end, "retaliation")

        assert.is_nil(State.units["victim"], "victim should be defeated by the retaliation")

        local cleave_dec
        for _, d in ipairs(decisions) do
            if d.type == "cleave_attack" then
                cleave_dec = d
            end
        end
        assert.is_truthy(cleave_dec, "Cleave free-attack prompt should fire after the retaliation kill")
        assert.are.equal("player2", cleave_dec.player_key)
        local found = false
        for _, t in ipairs(cleave_dec.context.targets) do
            if t.unit_id == "enemy2" then
                found = true
            end
        end
        assert.is_true(found, "the retaliator's other melee enemy should be offered as a Cleave target")
    end)

    it("prompts the non-active retaliating player, not the active player", function()
        setup_retaliator_and_two_enemies()
        Combat._die_override = 20
        Combat._die_override_persist = true

        Combat.resolve_retaliation("retaliator", "victim", function() end, "retaliation")

        assert.are.equal("player1", State.active_player, "active player is unchanged")
        assert.is_truthy(State.pending_decision)
        assert.are.equal("cleave_attack", State.pending_decision.type)
        assert.are.equal(
            "player2",
            State.pending_decision.player_key,
            "the non-active retaliating player owns the Cleave decision"
        )
    end)

    it("chains: a free-attack kill grants another free attack", function()
        make_unit("retaliator", "player2", {
            position = { 0, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Cleave", level = 1 } },
            stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        make_unit("enemy2", "player1", {
            position = { 0.5, 1, 0 },
            health = 1,
            max_health = 1,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
        })
        make_unit("enemy3", "player1", {
            position = { 0, 1, 0.5 },
            health = 1,
            max_health = 1,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
        })

        Combat._die_override = 20
        Combat._die_override_persist = true

        local cleave_prompts = 0
        State._decision_auto_resolver = function(d)
            if d.type == "cleave_attack" then
                cleave_prompts = cleave_prompts + 1
                local t = d.context.targets[1]
                return { target_id = t.unit_id, attack_type = t.attack_type or "melee" }
            end
            return nil
        end

        local after_called = false
        Phases._drain_retaliation_cleave("retaliator", function()
            after_called = true
        end)

        assert.is_nil(State.units["enemy2"], "first free-attack target defeated")
        assert.is_nil(State.units["enemy3"], "chained free-attack target defeated")
        assert.are.equal(2, cleave_prompts, "Cleave should re-prompt after the first kill")
        assert.is_true(after_called, "drain completes after the chain")
    end)

    it("drops cleanly with no melee enemy and still completes the retaliation", function()
        make_unit("retaliator", "player2", {
            position = { 0, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Cleave", level = 1 } },
            stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        -- The only enemy is the one the retaliation kills.
        make_unit("victim", "player1", {
            position = { 0.5, 1, 0 },
            health = 1,
            max_health = 1,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
        })

        Combat._die_override = 20
        Combat._die_override_persist = true

        local retal_resolved = false
        Events.on("on_retaliation_resolved", function()
            retal_resolved = true
        end, { source_id = "t4" })

        local decisions = {}
        State._on_pending_decision = function(d)
            table.insert(decisions, d)
        end

        Combat.resolve_retaliation("retaliator", "victim", function() end, "retaliation")

        for _, d in ipairs(decisions) do
            assert.are_not.equal("cleave_attack", d.type, "no Cleave prompt when no melee enemy remains")
        end
        assert.is_true(retal_resolved, "retaliation still completes (on_retaliation_resolved fired)")
        Events.off("t4")
    end)

    it("decline fires no free attack but still completes the retaliation", function()
        setup_retaliator_and_two_enemies()
        Combat._die_override = 20
        Combat._die_override_persist = true

        local retal_resolved = false
        Events.on("on_retaliation_resolved", function()
            retal_resolved = true
        end, { source_id = "t5" })

        local cleave_prompts = 0
        State._decision_auto_resolver = function(d)
            if d.type == "cleave_attack" then
                cleave_prompts = cleave_prompts + 1
                return "decline"
            end
            return nil
        end

        Combat.resolve_retaliation("retaliator", "victim", function() end, "retaliation")

        assert.are.equal(1, cleave_prompts, "the Cleave prompt is raised (and then declined)")
        assert.is_truthy(State.units["enemy2"], "bystander untouched after decline")
        assert.are.equal(20, State.units["enemy2"].health, "no free-attack damage on decline")
        assert.is_true(retal_resolved, "retaliation still completes after decline")
        Events.off("t5")
    end)

    -- S145 AMENDED (was "does not provoke a counter-retaliation", R-13): SKILL_DB
    -- "Counterattack" "Whenever a hit is scored against this unit, it may
    -- retaliate after the damage resolves." names no attack kind, so the Cleave
    -- free attack IS answered: the lethal counter defeats the retaliator, and
    -- the retaliation still completes exactly once.
    it("the Cleave free attack is answered by the target's Counterattack (S145)", function()
        make_unit("retaliator", "player2", {
            position = { 0, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Cleave", level = 1 } },
            stats = { acc = 20, pow = "8/4", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        make_unit("victim", "player1", {
            position = { 0.5, 1, 0 },
            health = 1,
            max_health = 1,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
        })
        -- The Cleave target survives (high HP) AND carries Counterattack with
        -- lethal pow: the counter (S145) defeats the retaliator (12 HP).
        make_unit("countertarget", "player1", {
            position = { 0, 1, 0.5 },
            health = 100,
            max_health = 100,
            skills = { { name = "Counterattack", level = 1 } },
            stats = { acc = 20, pow = "100/50", rng = 0, spd = 4, def = 3, hp = 100 },
        })

        Combat._die_override = 20
        Combat._die_override_persist = true

        State._decision_auto_resolver = function(d)
            if d.type == "cleave_attack" then
                return { target_id = "countertarget", attack_type = "melee" }
            end
            return nil
        end

        local completed = 0
        Combat.resolve_retaliation("retaliator", "victim", function()
            completed = completed + 1
        end, "retaliation")

        assert.is_nil(State.units["retaliator"], "the Counterattack answered the Cleave attack and defeated it")
        assert.are.equal(1, completed, "the retaliation completes exactly once")
        assert.is_truthy(State.units["countertarget"], "high-HP cleave target survives the free attack")
        assert.is_true(State.units["countertarget"].health < 100, "cleave target took the free-attack damage")
    end)

    it("hands off to the next player after the retaliation Cleave chain resolves", function()
        -- Extends the carrier-killed contract: the retaliator ALSO carries
        -- Cleave, so the new injection runs and raises a real Cleave decision
        -- mid-retaliation. Once that free attack resolves, the activation
        -- handoff (active unit already dead) must still fire — the injection
        -- must not strand the chain.
        make_unit("weak", "player1", {
            position = { 0, 1, 0 },
            health = 1,
            max_health = 12,
            stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        make_unit("retaliator", "player2", {
            position = { 0.5, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Counterattack", level = 1 }, { name = "Cleave", level = 1 } },
            stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        -- A surviving player1 enemy in melee reach: the Cleave free-attack
        -- target, raised as a real (async) decision before the handoff.
        make_unit("ally2", "player1", {
            position = { 0, 1, 0.5 },
            health = 50,
            max_health = 50,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 50 },
        })
        make_unit("red2", "player2", {
            position = { 5, 1, 5 },
            health = 5,
            max_health = 5,
        })

        Engagement.update()

        Combat._die_override = 20
        Combat._die_override_persist = true

        Actions.begin_activation("weak")
        assert.is_not_nil(State.current_activation)

        local cleave_prompts = 0
        local saw_activate_prompt = false
        State._decision_auto_resolver = function(d)
            if d.type == "cleave_attack" then
                cleave_prompts = cleave_prompts + 1
                return { target_id = "ally2", attack_type = "melee" }
            elseif d.type == "action_select_unit" and d.player_key == "player2" then
                saw_activate_prompt = true
            end
            return nil
        end

        Phases._action_attack("weak", "retaliator", "melee")

        assert.is_nil(State.units["weak"], "active unit defeated by Counterattack")
        assert.is_nil(State.current_activation, "activation cleared on bearer defeat")
        assert.are.equal(1, cleave_prompts, "the retaliation Cleave decision was raised and resolved")
        assert.is_truthy(State.units["ally2"], "high-HP cleave target survived the free attack")
        assert.is_true(
            saw_activate_prompt,
            "next-player activation prompt must fire once the retaliation Cleave chain resolves"
        )
    end)

    -- 2026-08-04 sweep Item 1: _drain_retaliation_cleave's decision has no
    -- on_refused, and its completion (after_fn == combat.lua's _finish,
    -- reachable ONLY from inside the decision's callback) drives the whole
    -- retaliation/attack chain onward (on_retaliation_resolved + the
    -- resolve_retaliation callback). combat.lua's own pcall around the
    -- drain call only advances on a THROW; a render failure is a refusal,
    -- not a throw, so without on_refused the chain stalls silently.
    it(
        "a render failure (on_refused) on the Cleave prompt still completes the retaliation " .. "instead of stalling",
        function()
            setup_retaliator_and_two_enemies()
            Combat._die_override = 20
            Combat._die_override_persist = true

            State._on_pending_decision = function(d)
                if d.type == "cleave_attack" then
                    error("UI hook blew up rendering the cleave_attack prompt")
                end
            end

            local retal_resolved = false
            Events.on("on_retaliation_resolved", function()
                retal_resolved = true
            end, { source_id = "t7" })

            local retaliation_callback = 0
            Combat.resolve_retaliation("retaliator", "victim", function()
                retaliation_callback = retaliation_callback + 1
            end, "retaliation")

            assert.are.equal(
                1,
                retaliation_callback,
                "resolve_retaliation's own callback must fire exactly once despite the refused prompt"
            )
            assert.is_true(retal_resolved, "on_retaliation_resolved must fire despite the refused Cleave prompt")
            assert.is_nil(State.pending_decision, "the unrenderable decision must not be left stuck in the slot")
            Events.off("t7")
            State._on_pending_decision = nil
        end
    )

    it("also fires on an engagement free-hit kill (not just skill retaliation)", function()
        make_unit("retaliator", "player2", {
            position = { 0, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Cleave", level = 1 } },
            stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        make_unit("victim", "player1", {
            position = { 0.5, 1, 0 },
            health = 1,
            max_health = 1,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 1, hp = 1 },
        })
        make_unit("enemy2", "player1", {
            position = { 0, 1, 0.5 },
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "0/0", rng = 0, spd = 4, def = 3, hp = 20 },
        })

        Combat._die_override = 20
        Combat._die_override_persist = true

        local decisions = {}
        State._on_pending_decision = function(d)
            table.insert(decisions, d)
        end

        Combat.resolve_retaliation("retaliator", "victim", function() end, "free_hit")

        local cleave_dec
        for _, d in ipairs(decisions) do
            if d.type == "cleave_attack" then
                cleave_dec = d
            end
        end
        assert.is_truthy(cleave_dec, "Cleave should fire on a free-hit kill too (no kind gate)")
        assert.are.equal("player2", cleave_dec.player_key)
    end)
end)
