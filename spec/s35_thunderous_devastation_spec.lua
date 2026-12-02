-- S35 Stage A Item 3: Thunderous Devastation + the on_attack_result seam.
--
-- Card (CARD_DB): "During this activation on an ally's next attack:
--  - If it scores a graze, it becomes a hit instead.
--  - If it scores a hit, it becomes a critical hit instead. You may push the
--    defender up to X inches, where X is equal to the damage dealt by that
--    attack."
--
-- Pins, per docs/specs design (S35 Stage A, item 3):
--  * on_attack_result fires SYNCHRONOUSLY between Combat.resolve_attack and
--    everything that reads the result -- the chat line, the hit_scored window
--    (keyed off result_type), melee-hit tracking, and damage application --
--    in ALL FOUR attack pipelines: Actions.perform_attack,
--    Actions._resolve_free_attack, Actions.execute_granted_ap_action's attack
--    arm and Actions.use_fang (the last two per the CS-2 ruling, S35 fix
--    round: a granted-AP / Fang attack is still "an ally's attack").
--  * Rulings bound: R3.1 push only on the hit->crit arm (not graze->hit, not a
--    natural crit); R3.2 the buff is consumed by the ally's next attack
--    whatever its result; R3.3 X = final result.damage at on_attack_resolved;
--    R3.4 retaliation/mirrored rolls excluded (no fire site there).
--  * Resolver-side ownership guard at the scripted door (phase_2r.md 7b class).
--  * Cleanup rides Spells._activation_effects (Events.off across event names).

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
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("placement")
require("phases")
require("ui")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 Thunderous Devastation", function()
    local decisions
    local knockback_answer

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

        -- Record every raised decision; answer knockback prompts with the
        -- per-test distance (0 = decline). Everything else falls through.
        decisions = {}
        knockback_answer = 0
        State._decision_auto_resolver = function(d)
            table.insert(decisions, d)
            if d.type == "knockback_decision" then
                return knockback_answer
            end
            return nil
        end

        -- Attacker (the buffed ally): acc 3, pow 5/2 -> hit 5, graze 2, crit 7.
        State.add_test_unit({
            unit_id = "atk",
            owner = "player1",
            position = { 5, 1, 5 },
            health = 10,
            max_health = 10,
            stats = { acc = 3, pow = "5/2", rng = 0, spd = 4, def = 10, hp = 10 },
        })
        -- Defender: def 10, so die 5 (total 8) grazes and die 15 (total 18) hits.
        State.add_test_unit({
            unit_id = "def",
            owner = "player2",
            position = { 5.5, 1, 5 },
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        -- A second player1 ally, adjacent to the defender (for granted attacks).
        -- S62 (CA-17): it used to stand at (6, 5), half an inch BEHIND the
        -- defender on the push line with the bases overlapping, and a push now
        -- stops on contact -- the R3.3 push read 0". Same adjacency, beside the
        -- line instead (rim 0.5" from the defender at (5.5, 5)).
        State.add_test_unit({
            unit_id = "ally2",
            owner = "player1",
            position = { 5.5, 1, 7 },
            health = 10,
            max_health = 10,
            stats = { acc = 3, pow = "4/1", rng = 0, spd = 4, def = 10, hp = 10 },
        })

        State.initiative = "player1"
        State.activation_order = {
            last_player = "player2",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation("atk")
    end)

    local function cast_thunderous(target_id)
        table.insert(State.players.player1.hand, "Thunderous Devastation")
        State.players.player1.echo = 10
        return Spells.play_spell("player1", "Thunderous Devastation", { target_id })
    end

    local function attack(die_value, attacker_id, target_id)
        Combat._die_override = die_value
        local result
        Actions.perform_attack(attacker_id or "atk", target_id or "def", "melee", function(r)
            result = r
        end)
        return result
    end

    local function free_attack(die_value, attacker_id, target_id)
        Combat._die_override = die_value
        local result
        Actions._resolve_free_attack(attacker_id, target_id, "melee", nil, function(r)
            result = r
        end)
        return result
    end

    local function knockback_prompts()
        local found = {}
        for _, d in ipairs(decisions) do
            if d.type == "knockback_decision" then
                table.insert(found, d)
            end
        end
        return found
    end

    it("upgrades the buffed ally's graze to a hit with hit damage, and offers no push (R3.1)", function()
        cast_thunderous("atk")
        local lines = {}
        local orig_print = printToAll
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        local result = attack(5) -- 5+3=8 < def 10 -> graze without the buff
        _G.printToAll = orig_print
        assert.is_not_nil(result)
        assert.is_true(result.valid)
        assert.are.equal("hit", result.result_type)
        assert.are.equal(5, result.damage) -- pow_hit 5 + pow_mod 0, not graze 2
        assert.is_falsy(result.is_critical)
        assert.are.equal(15, State.units["def"].health)
        assert.are.equal(0, #knockback_prompts()) -- push only on the hit->crit arm
        -- CS-6: the upgrade announces itself at the table.
        local announce
        for _, line in ipairs(lines) do
            if line:find("[Thunderous Devastation]", 1, true) then
                announce = line
            end
        end
        assert.is_not_nil(announce, "expected a [Thunderous Devastation] chat line announcing the upgrade")
        assert.is_truthy(announce:find("graze upgraded to hit", 1, true))
    end)

    it("upgrades a hit to a crit: crit damage, chat line and melee-hit tracking see the upgrade", function()
        cast_thunderous("atk")
        local lines = {}
        local orig_print = printToAll
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        local result = attack(15) -- 15+3=18 >= 10 -> hit without the buff
        _G.printToAll = orig_print

        assert.are.equal("crit_hit", result.result_type)
        assert.are.equal(7, result.damage) -- pow_hit 5 + pow_graze 2 + pow_mod 0
        assert.is_true(result.is_critical)
        assert.are.equal(13, State.units["def"].health)
        -- Tracking sees the upgraded result (seam sits before the tail reads it).
        assert.are.equal(1, State.current_activation.melee_hits["def"])
        -- The chat line prints the upgraded classification, not the raw one.
        local combat_line
        for _, line in ipairs(lines) do
            if line:find("d20=15", 1, true) then
                combat_line = line
            end
        end
        assert.is_not_nil(combat_line, "expected a combat chat line for the d20=15 attack")
        assert.is_truthy(combat_line:find("crit_hit", 1, true))
        assert.is_truthy(combat_line:find("damage=7", 1, true))
        -- CS-6: the upgrade announces itself at the table.
        local announce
        for _, line in ipairs(lines) do
            if line:find("[Thunderous Devastation]", 1, true) then
                announce = line
            end
        end
        assert.is_not_nil(announce, "expected a [Thunderous Devastation] chat line announcing the upgrade")
        assert.is_truthy(announce:find("hit upgraded to critical hit", 1, true))
    end)

    -- S35 verifier round (M10/MX1): every other fixture here runs at pow_mod 0,
    -- which left the `+ pow_mod` term of BOTH H1 damage recomputes without a
    -- witness — dropping it stayed suite-green. These two pin it with a live
    -- on_compute_stat modifier (a persistent handler, so it survives
    -- Combat.resolve_attack's own read and is still standing for H1's).
    local function mod_pow(uid, delta)
        Events.on("on_compute_stat", function(p)
            if p.unit_id == uid and p.stat_name == "pow_mod" then
                p.value = p.value + delta
            end
        end, { source_id = "spec:thunderous_pow_mod:" .. uid, priority = 3 })
    end

    it("the graze->hit recompute carries a live pow_mod (+1: damage 6, not 5)", function()
        cast_thunderous("atk")
        mod_pow("atk", 1)
        local result = attack(5) -- graze without the buff
        assert.are.equal("hit", result.result_type)
        assert.are.equal(6, result.damage) -- pow_hit 5 + pow_mod 1
        assert.are.equal(14, State.units["def"].health)
    end)

    it("the hit->crit recompute carries a live pow_mod (+1: damage 8, not 7)", function()
        cast_thunderous("atk")
        mod_pow("atk", 1)
        local result = attack(15) -- hit without the buff
        assert.are.equal("crit_hit", result.result_type)
        assert.are.equal(8, result.damage) -- pow_hit 5 + pow_graze 2 + pow_mod 1
        assert.are.equal(12, State.units["def"].health)
    end)

    it("an upgraded hit opens the hit_scored window (Disembody can respond)", function()
        cast_thunderous("atk")
        local windows = {}
        local orig_ctw = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window, ctx, cb)
            table.insert(windows, window)
            return orig_ctw(window, ctx, cb)
        end
        attack(5) -- graze -> upgraded to hit BEFORE the window check
        SpellsSwift.check_timing_window = orig_ctw

        local saw_hit_scored = false
        for _, w in ipairs(windows) do
            if w == "hit_scored" then
                saw_hit_scored = true
            end
        end
        assert.is_true(saw_hit_scored, "expected the upgraded hit to open the hit_scored window")
    end)

    it("an unbuffed graze does not open the hit_scored window (control)", function()
        local windows = {}
        local orig_ctw = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window, ctx, cb)
            table.insert(windows, window)
            return orig_ctw(window, ctx, cb)
        end
        local result = attack(5)
        SpellsSwift.check_timing_window = orig_ctw

        assert.are.equal("graze", result.result_type)
        for _, w in ipairs(windows) do
            assert.is_not.equal("hit_scored", w)
        end
    end)

    it("is consumed by the next attack whatever its result: a natural crit uses it up (R3.2)", function()
        cast_thunderous("atk")
        local first = attack(20) -- natural crit: no upgrade possible, no push (R3.1)
        assert.are.equal("crit_hit", first.result_type)
        assert.are.equal(0, #knockback_prompts())

        local second = attack(15) -- would be crit if the buff survived
        assert.are.equal("hit", second.result_type)
        assert.are.equal(5, second.damage)
    end)

    it("one attack only: the second attack is untouched", function()
        cast_thunderous("atk")
        local first = attack(5)
        assert.are.equal("hit", first.result_type)

        local second = attack(5)
        assert.are.equal("graze", second.result_type)
        assert.are.equal(2, second.damage) -- pow_graze 2 + pow_mod 0
    end)

    it("expires at activation end (activation-effects cleanup)", function()
        cast_thunderous("atk")
        assert.is_not_nil(Events._handlers_by_source["spell:thunderous_devastation:atk"])
        Actions.end_activation()
        assert.is_nil(Events._handlers_by_source["spell:thunderous_devastation:atk"])

        -- The unconsumed buff is gone: a later free attack is untouched.
        local result = free_attack(5, "atk", "def")
        assert.are.equal("graze", result.result_type)
    end)

    it("offers a push up to the damage dealt on the hit->crit arm and pushes away from the attacker (R3.3)", function()
        cast_thunderous("atk")
        knockback_answer = 3
        attack(15) -- upgraded crit, damage 7; defender survives at 13

        local prompts = knockback_prompts()
        assert.are.equal(1, #prompts)
        assert.are.equal(7, prompts[1].context.max_inches) -- X = final result.damage
        assert.are.equal("player1", prompts[1].player_key)

        -- Defender at (5.5,5), attacker at (5,5): away = +x, 3" -> x ~= 8.5.
        local pos = State.units["def"].position
        local x = pos.x or pos[1]
        local z = pos.z or pos[3]
        assert.is_true(math.abs(x - 8.5) < 0.4, 'expected defender pushed ~3" along +x, got x=' .. tostring(x))
        assert.is_true(math.abs(z - 5) < 0.4, "expected defender to stay on z=5, got z=" .. tostring(z))
    end)

    it("no push when the defender is defeated by the attack", function()
        State.units["def"].health = 5 -- crit for 7 kills
        cast_thunderous("atk")
        knockback_answer = 3
        local result = attack(15)

        assert.are.equal("crit_hit", result.result_type)
        assert.is_nil(State.units["def"])
        assert.are.equal(0, #knockback_prompts())
    end)

    -- S35 fix round CS-1 (RULED): the decision CONTEXT carries the TRUE
    -- uncapped X (the scripted/bot door may push the full damage), but the
    -- physical panel stops at 5 buttons -- so the TEXT beside them prints the
    -- capped number, says why, and one chat line repeats it.
    describe("knockback prompt text vs the 5-button panel (CS-1)", function()
        local ui_calls
        local chat_lines

        local function render(d)
            ui_calls = {}
            chat_lines = {}
            local orig_set = UI.setAttribute
            local orig_print = printToAll
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(ui_calls, { id = id, attr = attr, val = val })
            end
            _G.printToAll = function(msg)
                table.insert(chat_lines, tostring(msg))
            end
            UI_Decision._show_knockback_decision(d)
            _G.UI.setAttribute = orig_set
            _G.printToAll = orig_print
        end

        local function prompt_text()
            local text
            for _, c in ipairs(ui_calls) do
                if c.id == "enginePromptText" and c.attr == "text" then
                    text = c.val
                end
            end
            return text or ""
        end

        it('caps the visible text at 5" with the damage note and exactly one chat line when X > 5', function()
            cast_thunderous("atk")
            knockback_answer = 0
            attack(15) -- upgraded crit, damage 7 -> knockback decision, TRUE X = 7
            local prompts = knockback_prompts()
            assert.are.equal(1, #prompts)
            assert.are.equal(7, prompts[1].context.max_inches) -- context keeps the TRUE X

            render(prompts[1]) -- render the SAME decision the real flow raised

            local text = prompt_text()
            assert.is_truthy(text:find('up to 5"', 1, true), "expected the capped number in: " .. text)
            assert.is_truthy(text:find('panel caps at 5"; damage was 7', 1, true), "expected the cap note in: " .. text)
            assert.is_falsy(text:find('up to 7"', 1, true), "the uncapped number must not show beside 0..5 buttons")

            local cap_lines = 0
            for _, line in ipairs(chat_lines) do
                if line:find('panel caps at 5"; damage was 7', 1, true) then
                    cap_lines = cap_lines + 1
                end
            end
            assert.are.equal(1, cap_lines, "expected exactly one chat line about the cap")

            -- All five distance buttons stay live at the cap.
            local btn5
            for _, c in ipairs(ui_calls) do
                if c.id == "engineKnockbackBtn5" and c.attr == "active" then
                    btn5 = c.val
                end
            end
            assert.are.equal("true", btn5)
        end)

        it("prints the true number, no note and no chat line when X fits the panel (control)", function()
            render({
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "atk", target_id = "def", max_inches = 3 },
            })
            local text = prompt_text()
            assert.is_truthy(text:find('up to 3"', 1, true), "expected the true number in: " .. text)
            assert.is_falsy(text:find("panel caps", 1, true), "no cap note when X fits the panel")
            assert.are.equal(0, #chat_lines)
        end)
    end)

    it("a granted free attack by the buffed ally is also upgraded", function()
        cast_thunderous("ally2")
        local result = free_attack(5, "ally2", "def") -- 5+3=8 < 10 -> graze unbuffed
        assert.is_true(result.valid)
        assert.are.equal("hit", result.result_type)
        assert.are.equal(4, result.damage) -- ally2 pow_hit 4
        assert.are.equal(16, State.units["def"].health)
    end)

    -- S35 fix round CS-2 (RULED): a granted-AP attack (Adrenaline Rush /
    -- Unstoppable Rush / Last Wail) and a Fang of the Damned attack are still
    -- "an ally's attack" -- the on_attack_result seam fires there too, so the
    -- buff upgrades AND is consumed at those sites instead of leaking onto a
    -- wrong later attack (R3.2 violation).
    it("a granted-AP attack by the buffed ally is upgraded and consumes the buff (CS-2)", function()
        cast_thunderous("ally2")
        table.insert(State.current_activation.granted_actions, {
            unit_id = "ally2",
            action = "ap_action",
            ap_budget = 1,
        })
        Combat._die_override = 5 -- 5+3=8 < 10 -> graze unbuffed
        local result
        Actions.execute_granted_ap_action("ally2", "attack", {
            target_id = "def",
            attack_type = "melee",
        }, function(r)
            result = r
        end)
        assert.is_not_nil(result)
        assert.is_true(result.valid)
        assert.are.equal("hit", result.result_type)
        assert.are.equal(4, result.damage) -- ally2 pow_hit 4 + pow_mod 0
        assert.are.equal(16, State.units["def"].health)

        -- R3.2: consumed THERE -- a later free attack is untouched.
        local second = free_attack(5, "ally2", "def")
        assert.are.equal("graze", second.result_type)
    end)

    it("a Fang of the Damned attack by the buffed bearer is upgraded and consumes the buff (CS-2)", function()
        State.units["atk"].attachments = { "Fang of the Damned" }
        cast_thunderous("atk")
        Combat._die_override = 5 -- 5+3=8 < 10 -> graze unbuffed
        local result
        Actions.use_fang("atk", "def", "melee", function(r)
            result = r
        end)
        assert.is_not_nil(result)
        assert.is_true(result.valid)
        assert.are.equal("hit", result.result_type)
        assert.are.equal(5, result.damage) -- atk pow_hit 5 + pow_mod 0
        assert.are.equal(15, State.units["def"].health)
        -- The upgraded HIT feeds Fang's own recover-5: 10 -3 self-damage,
        -- then +5 capped at max_health 10.
        assert.are.equal(10, State.units["atk"].health)

        -- R3.2: consumed THERE -- a later free attack is untouched.
        local second = free_attack(5, "atk", "def")
        assert.are.equal("graze", second.result_type)
    end)

    it("a non-owned target is refused at the scripted door: nothing registered, enemy untouched", function()
        cast_thunderous("def") -- enemy: the picker would never offer this
        assert.is_nil(Events._handlers_by_source["spell:thunderous_devastation:def"])

        -- The enemy's own next attack is not upgraded.
        local result = free_attack(5, "def", "atk") -- 5+0=5 < def 10 -> graze
        assert.are.equal("graze", result.result_type)
    end)

    it("a cast with no target neither throws nor registers anything", function()
        table.insert(State.players.player1.hand, "Thunderous Devastation")
        State.players.player1.echo = 10
        assert.has_no.errors(function()
            Spells.play_spell("player1", "Thunderous Devastation", {})
        end)
        for source_id in pairs(Events._handlers_by_source) do
            assert.is_falsy(source_id:find("thunderous_devastation", 1, true))
        end
    end)
end)
