-- S33 Stages D and E.
--
-- D — `ally_lethal_damage` (`combat.lua`), the awkward one. It is NOT a copy of
-- the other seven: it fired THREE LINES AFTER `cur.health` was written, so
-- converting it means MOVING THE FIRE, not adding an argument. The window now
-- fires on the PREDICTION (`pre_damage_health - amount <= 0`) rather than on the
-- observed `cur.health <= 0`, and a new latch owns the write itself.
--
-- 🔴 That hoist is what finally lets Price of Devotion do what it says. Printed:
-- "…Prevent the damage that would be dealt to the original target, and it
-- recovers 5 health." With the fire below the write, "prevent" could only ever
-- be simulated after the fact by restoring the captured health. With the write
-- inside the continuation, the damage can genuinely not happen — and the seat
-- never sees its ally flash to 0.
--
-- E — the eight `ui.lua` swift_reaction headline arms. Without them the
-- responder is asked to spend echo and a card under the headline
-- `SWIFT REACTION — after_attack_roll (1 available)`. The rule is stated in
-- ui.lua itself: each converted window gains its arm in the same change.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("lua.ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S33 Stage D — ally_lethal_damage", function()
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
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function spy_window()
        local calls = {}
        local original = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(...)
            local argc = select("#", ...)
            local window_type, context, on_done = ...
            table.insert(calls, { argc = argc, window = window_type, context = context, on_done = on_done })
            return original(window_type, context, on_done)
        end
        return calls, function()
            SpellsSwift.check_timing_window = original
        end
    end

    local function calls_for(calls, window)
        local out = {}
        for _, c in ipairs(calls) do
            if c.window == window then
                table.insert(out, c)
            end
        end
        return out
    end

    it("keeps the EXACT two-argument call for a three-arg (bare) caller", function()
        local calls, restore = spy_window()
        make_unit({ unit_id = "v", owner = "player1", health = 3, max_health = 10 })
        Combat.apply_damage("v", 5, { source = "spell" })
        restore()

        local got = calls_for(calls, "ally_lethal_damage")
        assert.are.equal(1, #got)
        assert.are.equal(2, got[1].argc)
    end)

    it("passes a continuation for a four-arg (CPS) caller", function()
        local calls, restore = spy_window()
        make_unit({ unit_id = "v", owner = "player1", health = 3, max_health = 10 })
        Combat.apply_damage("v", 5, { source = "spell" }, function() end)
        restore()

        local got = calls_for(calls, "ally_lethal_damage")
        assert.are.equal(1, #got)
        assert.are.equal(3, got[1].argc)
        assert.is_function(got[1].on_done)
    end)

    it("does not fire when the damage is not lethal", function()
        local calls, restore = spy_window()
        make_unit({ unit_id = "v", owner = "player1", health = 9, max_health = 10 })
        Combat.apply_damage("v", 3, { source = "spell" }, function() end)
        restore()
        assert.are.equal(0, #calls_for(calls, "ally_lethal_damage"))
    end)

    it("fires BEFORE the health write, so the responder sees the ally alive", function()
        -- The hoist. Until S33 the window fired three lines after
        -- `cur.health = math.max(0, pre - amount)`, so the prompt was raised over
        -- a board where the ally was already at 0.
        local health_at_offer = nil
        make_unit({ unit_id = "v", owner = "player1", health = 4, max_health = 10 })
        table.insert(State.players.player1.hand, "Price of Devotion")
        State.players.player1.echo = 20
        make_unit({ unit_id = "friend", owner = "player1", position = { 1, 1, 0 } })
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                health_at_offer = State.units.v.health
            end
        end

        Combat.apply_damage("v", 9, { source = "spell" }, function() end)

        assert.are.equal(4, health_at_offer, "the ally was already written to 0 when the window opened")
    end)

    it("carries pre_damage_health in the trigger context", function()
        local calls, restore = spy_window()
        make_unit({ unit_id = "v", owner = "player1", health = 4, max_health = 10 })
        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        restore()

        local got = calls_for(calls, "ally_lethal_damage")
        assert.are.equal(1, #got)
        assert.are.equal(4, got[1].context.pre_damage_health)
        assert.are.equal(9, got[1].context.amount)
    end)

    it("suspends the damage until the responder answers, then applies it", function()
        make_unit({ unit_id = "v", owner = "player1", health = 4, max_health = 10 })
        table.insert(State.players.player1.hand, "Price of Devotion")
        State.players.player1.echo = 20
        make_unit({ unit_id = "friend", owner = "player1", position = { 1, 1, 0 } })

        local prompts = {}
        State._on_pending_decision = function(d)
            if d.type == "swift_reaction" then
                table.insert(prompts, d)
            end
        end

        local done = false
        Combat.apply_damage("v", 9, { source = "spell" }, function()
            done = true
        end)

        assert.are.equal(1, #prompts, "the window never reached the responder")
        assert.is_false(done, "the damage tail ran underneath an open reaction window")

        State.resolve_decision(nil) -- pass

        assert.is_true(done, "passing the window did not resume the damage")
        assert.are.equal(0, State.units.v.health, "a passed window must still apply the damage")
    end)

    it("honours a prevented answer: the damage never lands", function()
        -- The contract the hoist buys, and what Price of Devotion's printed text
        -- asks for. Driven here through the context directly so the assertion is
        -- about the WINDOW's contract rather than about one card's resolver.
        make_unit({ unit_id = "v", owner = "player1", health = 4, max_health = 10 })
        local original = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window_type, context, on_done)
            if window_type == "ally_lethal_damage" then
                context.damage_prevented = true
                if on_done then
                    on_done({ responded = true })
                    return
                end
                return { responded = true }
            end
            return original(window_type, context, on_done)
        end

        local done = false
        Combat.apply_damage("v", 9, { source = "spell" }, function()
            done = true
        end)
        SpellsSwift.check_timing_window = original

        assert.is_true(done, "a prevented lethal blow never released its caller")
        assert.are.equal(4, State.units.v.health, "the damage landed anyway")
        assert.is_false(Combat.check_defeat("v"))
    end)

    it("lets Price of Devotion save the ally by sacrificing another", function()
        make_unit({ unit_id = "v", owner = "player1", health = 4, max_health = 10 })
        make_unit({ unit_id = "friend", owner = "player1", position = { 1, 1, 0 }, health = 5, max_health = 5 })
        table.insert(State.players.player1.hand, "Price of Devotion")
        State.players.player1.echo = 20
        State._on_pending_decision = function() end

        Combat.apply_damage("v", 9, { source = "spell" }, function() end)
        State.resolve_decision({ card_name = "Price of Devotion", targets = { "v", "friend", 4 } })

        assert.is_nil(State.units.friend, "the sacrifice was not defeated")
        assert.is_not_nil(State.units.v, "the saved ally died anyway")
        assert.are.equal(9, State.units.v.health, "prevented damage + 5 recovery should leave 4 + 5")
    end)
end)

describe("S33 Stage E — the swift_reaction headline arms", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
    end)

    ---Capture the headline `UI_Decision._show_swift_reaction` paints.
    local function headline_for(window_type, trigger)
        local captured = nil
        local saved_panel = UI_Decision._show_swift_reaction_panel
        UI_Decision._show_swift_reaction_panel = function() end
        -- `_G.UI` rather than `UI`: luacheck treats the bare global as read-only.
        -- Same idiom spec/ui_spec.lua uses to capture setAttribute calls.
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            if id == "enginePromptText" and attr == "text" then
                captured = value
            end
            if saved_set then
                return saved_set(id, attr, value)
            end
        end
        local ok, err = pcall(UI_Decision._show_swift_reaction, {
            context = {
                window_type = window_type,
                trigger_context = trigger,
                available_swifts = { "Some Card" },
            },
        })
        _G.UI.setAttribute = saved_set
        UI_Decision._show_swift_reaction_panel = saved_panel
        assert(ok, "_show_swift_reaction threw: " .. tostring(err))
        return captured
    end

    before_each(function()
        State.add_test_unit({ unit_id = "atk", owner = "player1", card_name = "Ashen Vanguard" })
        State.add_test_unit({ unit_id = "def", owner = "player2", card_name = "Bone Reaper" })
        State.add_test_unit({ unit_id = "ally", owner = "player2", card_name = "Grave Warden" })
    end)

    local WINDOWS = {
        {
            window = "attack_declared",
            trigger = { attacker_id = "atk", target_id = "def", attack_type = "ranged" },
        },
        {
            window = "after_attack_roll",
            trigger = { attacker_id = "atk", target_id = "def", attack_type = "melee", die_value = 14 },
        },
        {
            window = "hit_scored",
            trigger = { attacker_id = "atk", target_id = "def", attack_type = "melee", result = { damage = 4 } },
        },
        {
            window = "action_resolved",
            trigger = { actor_id = "atk", target_id = "def", action_type = "attack", attack_type = "melee" },
        },
        -- S57 / CA-39: the window's two new trigger kinds.
        { window = "action_resolved", trigger = { actor_id = "atk", action_type = "move", ap_cost = 1 } },
        {
            window = "action_resolved",
            trigger = { actor_id = "atk", action_type = "skill", skill_name = "Heal", level = 2, ap_cost = 1 },
        },
        { window = "enemy_activation_start", trigger = { unit_id = "atk" } },
        { window = "action_phase_any", trigger = { unit_id = "atk" } },
        { window = "first_activator_declared", trigger = { unit_id = "atk" } },
        { window = "ally_lethal_damage", trigger = { target_id = "def", amount = 7, pre_damage_health = 4 } },
    }

    for _, case in ipairs(WINDOWS) do
        it("reads as English rather than the raw identifier for " .. case.window, function()
            local headline = headline_for(case.window, case.trigger)
            assert.is_string(headline, "no headline was painted for " .. case.window)
            assert.is_nil(
                headline:find(case.window, 1, true),
                "the seat is reading the raw window identifier: " .. tostring(headline)
            )
            assert.is_not_nil(headline:find("SWIFT REACTION", 1, true))
        end)

        it("degrades without throwing on an empty trigger for " .. case.window, function()
            local ok, headline = pcall(headline_for, case.window, {})
            assert.is_true(ok, "an empty trigger context threw for " .. case.window)
            assert.is_string(headline)
        end)
    end

    it("names both units in the attack_declared headline", function()
        local headline = headline_for("attack_declared", { attacker_id = "atk", target_id = "def" })
        assert.is_not_nil(headline:find("Ashen Vanguard", 1, true))
        assert.is_not_nil(headline:find("Bone Reaper", 1, true))
    end)

    it("names the roll in the after_attack_roll headline", function()
        local headline = headline_for("after_attack_roll", { attacker_id = "atk", target_id = "def", die_value = 14 })
        assert.is_not_nil(headline:find("14", 1, true), "the die value is the whole point of this window")
    end)
end)
