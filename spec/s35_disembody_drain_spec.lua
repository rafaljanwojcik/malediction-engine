-- S35 Stage A Item 1: Disembody's end-of-activation granted move.
--
-- Card: "Play when an enemy scores a hit against an ally: the hit becomes a
-- graze instead. At the end of this activation, the ally may move up to its
-- SPD without provoking retaliation."
--
-- Pins, per the S35 Stage A design (item 1):
--  * The grant lives in State.end_of_activation_grants — OUTSIDE
--    State.current_activation — so it survives every production site that
--    nils the activation without running Actions.end_activation (combat.lua's
--    active-unit-defeated teardown being the driven one here).
--  * Timing split: the mid-action drain (Phases._drain_granted_actions) never
--    sees the entry, so the DEFENDER's move can no longer interrupt the
--    attacker's activation mid-action.
--  * The drain point is Phases._action_after_activation — after the
--    activation teardown, before the seat advance / Phases.advance() (R1.2).
--  * Decline ("may") skips; a dead granted ally skips; multiple grants drain
--    sequentially; the executed move honours no_retaliation.
--  * Spells.has_granted_action / consume_granted_action find entries in the
--    second list even when current_activation is nil (the drain-time query),
--    and SKIP terminal (consumed OR skipped) entries — with two same-unit
--    grants, decline #1 then accept #2 must consume the accepted entry
--    (S35 fix round, ASYNC-1).
--  * R1.2's both-done arm: a round-final activation raises the drain prompt
--    while current_phase is still "action"; Phases.advance runs exactly
--    once, strictly after the resolve (S35 fix round, SQ-4).
--  * R1.1 (ruling): the move validates against post-cleanup (unbuffed) SPD —
--    asserted only indirectly here (the move validates at all after
--    on_activation_end); the ruling is recorded at the drain.
--
-- Harness note: no State._decision_auto_resolver — with it armed, EVERY
-- decision resolves inline (a nil answer becomes callback(nil), the
-- unrecognised-answer path). Prompts here must stay PENDING so the specs can
-- assert on them, so decisions are answered manually via
-- State.resolve_decision (the s33_stage_b shape), and raises are counted by
-- wrapping State.set_pending_decision.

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

describe("S35 Disembody end-of-activation drain", function()
    local raised
    local orig_set_pending

    local function count_type(dtype)
        local n = 0
        for _, r in ipairs(raised) do
            if r.type == dtype then
                n = n + 1
            end
        end
        return n
    end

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

        -- Count every decision raise without changing behavior.
        raised = {}
        orig_set_pending = State.set_pending_decision
        State.set_pending_decision = function(d)
            if type(d) == "table" then
                table.insert(raised, { type = d.type, player_key = d.player_key })
            end
            return orig_set_pending(d)
        end

        -- Attacker (the active unit): acc 5, pow 6/2 -> a die of 15 hits DEF 10.
        State.add_test_unit({
            unit_id = "atk",
            owner = "player1",
            position = { 5, 1, 5 },
            health = 10,
            max_health = 10,
            stats = { acc = 5, pow = "6/2", rng = 0, spd = 4, def = 12, hp = 10 },
        })
        -- Defender (Disembody's granted ally), engaged with the attacker:
        -- centers 2" apart = 0.5" rim-to-rim at the 0.75" default base radius
        -- (overlapping bases would block every move in the swept-path check).
        State.add_test_unit({
            unit_id = "def",
            owner = "player2",
            position = { 7, 1, 5 },
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "6/2", rng = 0, spd = 4, def = 10, hp = 20 },
        })
        -- A second player2 unit, far away, so the post-activation seat handoff
        -- always has somewhere to land (action_select_unit at player2).
        State.add_test_unit({
            unit_id = "p2b",
            owner = "player2",
            position = { 20, 1, 5 },
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
        })

        State.players.player2.echo = 10
        table.insert(State.players.player2.hand, "Disembody")

        State.initiative = "player1"
        State.activation_order = {
            last_player = "player2",
            player1_done = false,
            player2_done = false,
        }
        Engagement.update()
        Actions.begin_activation("atk")
    end)

    after_each(function()
        if orig_set_pending then
            State.set_pending_decision = orig_set_pending
        end
    end)

    ---Melee attack by "atk" that scores a hit (die 15 + acc 5 vs DEF 10);
    ---player2 answers the hit_scored swift prompt with Disembody.
    local function attack_with_disembody(target_id)
        Combat._die_override = 15
        local result
        Actions.perform_attack("atk", target_id or "def", "melee", function(r)
            result = r
        end)
        assert.are.equal(
            "swift_reaction",
            State.pending_decision and State.pending_decision.type,
            "scenario precondition: the hit_scored swift prompt must be up"
        )
        State.resolve_decision({ card_name = "Disembody" })
        -- A second playable copy re-opens the same window; decline it ("pass"
        -- is the legal scripted answer shape for swift_reaction).
        if State.pending_decision and State.pending_decision.type == "swift_reaction" then
            State.resolve_decision("pass")
        end
        assert.is_table(result)
        assert.is_true(result.valid)
        assert.is_true(result.converted_to_graze, "Disembody did not fire — scenario cannot pin the drain")
        return result
    end

    ---End the activation the way a seat does: raise the action prompt, answer
    ---it with { action = "end" }.
    local function end_via_prompt()
        Phases._prompt_action()
        assert.are.equal(
            "action_choose_action",
            State.pending_decision and State.pending_decision.type,
            "scenario precondition: the action prompt must be up"
        )
        State.resolve_decision({ action = "end" })
    end

    it("the Disembody grant is invisible to the mid-action drain", function()
        attack_with_disembody()

        local done = false
        Phases._drain_granted_actions(function()
            done = true
        end)

        assert.are.equal(0, count_type("action_granted_move"), "the mid-action drain must not prompt the grant")
        assert.is_true(done, "the mid-action drain must fall straight through to its after_fn")
        assert.is_nil(State.pending_decision)
        -- The grant itself is alive, waiting for the activation to end.
        assert.is_not_nil(Spells.has_granted_action("def", "move"))
    end)

    it("ending the activation raises action_granted_move at the DEFENDER's seat with no_retaliation", function()
        attack_with_disembody()
        end_via_prompt()

        local d = State.pending_decision
        assert.is_table(d)
        assert.are.equal("action_granted_move", d.type)
        assert.are.equal("player2", d.player_key)
        assert.are.equal("def", d.context.unit_id)
        assert.is_true(d.context.no_retaliation)
        -- The activation is genuinely over before the prompt goes up (R1.2's
        -- drain point: after teardown, before the seat advance).
        assert.is_nil(State.current_activation)
        assert.are.equal(0, count_type("action_select_unit"), "the seat advance must WAIT for the drain")
    end)

    it("decline skips the move and the seat handoff still happens exactly once", function()
        attack_with_disembody()
        end_via_prompt()
        assert.are.equal("action_granted_move", State.pending_decision.type)

        local before_pos = State.units["def"].position
        local bx = before_pos.x or before_pos[1]
        State.resolve_decision("decline")

        local after_pos = State.units["def"].position
        assert.are.equal(bx, after_pos.x or after_pos[1], "a declined move must not relocate the ally")
        assert.are.equal("action_select_unit", State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal(1, count_type("action_select_unit"), "exactly one seat handoff")
        assert.are.equal(1, count_type("action_granted_move"), "the declined grant is not re-prompted")
        assert.are.equal(0, #State.end_of_activation_grants, "the terminal branch clears the list")
    end)

    it("a destination executes the move with no retaliation free-hit and clears the grant", function()
        attack_with_disembody()

        local ret_calls = 0
        local orig_ret = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(...)
            ret_calls = ret_calls + 1
            return orig_ret(...)
        end

        end_via_prompt()
        assert.are.equal("action_granted_move", State.pending_decision.type)
        -- def (SPD 4) is engaged with atk (0.5" rim-to-rim); 4" straight away
        -- breaks engagement, which WOULD provoke a free hit were the grant
        -- not no_retaliation.
        State.resolve_decision({ destination = { 11, 1, 5 } })
        Combat.resolve_retaliation = orig_ret

        local pos = State.units["def"].position
        assert.are.equal(11, pos.x or pos[1])
        assert.are.equal(5, pos.z or pos[3])
        assert.are.equal(0, ret_calls, "no_retaliation: the granted move provokes no free hit")
        assert.is_nil(Spells.has_granted_action("def", "move"), "the grant is consumed")
        assert.are.equal(0, #State.end_of_activation_grants, "the terminal branch clears the list")
        assert.are.equal("action_select_unit", State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
    end)

    it("a granted ally dead by activation end is skipped", function()
        attack_with_disembody()
        assert.is_table(State.end_of_activation_grants)
        assert.are.equal(1, #State.end_of_activation_grants)

        -- The ally dies before the activation ends (any later damage source).
        State.units["def"].health = 0
        Combat.process_defeat("def")
        assert.is_nil(State.units["def"])

        end_via_prompt()

        assert.are.equal(0, count_type("action_granted_move"), "a dead ally's grant must be skipped, not prompted")
        assert.are.equal("action_select_unit", State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal(0, #State.end_of_activation_grants)
    end)

    it("two queued grants drain sequentially", function()
        table.insert(State.players.player2.hand, "Disembody")
        -- Bring p2b adjacent (0.5" rim-to-rim, legal bases) so the second
        -- melee attack (and its Disembody) is genuinely reachable.
        State.units["p2b"].position = { 5, 1, 7 }
        Engagement.update()

        attack_with_disembody("def")
        attack_with_disembody("p2b")
        assert.are.equal(2, #State.end_of_activation_grants)

        end_via_prompt()

        assert.are.equal("action_granted_move", State.pending_decision.type)
        assert.are.equal("def", State.pending_decision.context.unit_id, "insertion order: def's grant first")
        State.resolve_decision("decline")

        assert.are.equal("action_granted_move", State.pending_decision.type)
        assert.are.equal("p2b", State.pending_decision.context.unit_id, "then p2b's grant")
        State.resolve_decision("decline")

        assert.are.equal("action_select_unit", State.pending_decision.type)
        assert.are.equal(2, count_type("action_granted_move"))
    end)

    it("declining one of two SAME-unit grants then accepting the other consumes the accepted entry", function()
        -- ASYNC-1 regression (S35 fix round): two Disembody grants on ONE
        -- ally (rank elite — two copies are deck-legal). consume_granted_action
        -- is a first-match scan; without `not ga.skipped` in its predicate it
        -- consumes the DECLINED entry, leaves the accepted one live, and the
        -- drain re-prompts — one accepted grant yielding a second move.
        table.insert(State.players.player2.hand, "Disembody")
        attack_with_disembody("def")
        attack_with_disembody("def")
        assert.are.equal(2, #State.end_of_activation_grants)
        local g1 = State.end_of_activation_grants[1]
        local g2 = State.end_of_activation_grants[2]

        local move_calls = 0
        local orig_move = Actions.execute_granted_move
        Actions.execute_granted_move = function(...)
            move_calls = move_calls + 1
            return orig_move(...)
        end

        end_via_prompt()
        assert.are.equal("action_granted_move", State.pending_decision.type)
        State.resolve_decision("decline")

        assert.are.equal("action_granted_move", State.pending_decision.type, "the second same-unit grant is prompted")
        State.resolve_decision({ destination = { 11, 1, 5 } })
        Actions.execute_granted_move = orig_move

        local pos = State.units["def"].position
        assert.are.equal(11, pos.x or pos[1], "the accepted move executes")
        assert.are.equal(1, move_calls, "exactly one move")
        assert.are.equal(2, count_type("action_granted_move"), "no third prompt: the ACCEPTED entry was consumed")
        assert.is_true(g1.skipped, "the declined entry stays skipped")
        assert.is_falsy(g1.consumed, "consume must not take the declined entry")
        assert.is_true(g2.consumed, "consume takes the accepted entry")
        assert.are.equal(0, #State.end_of_activation_grants, "both entries terminal: the drain clears the list")
        assert.are.equal("action_select_unit", State.pending_decision.type)
        assert.are.equal(1, count_type("action_select_unit"), "exactly one seat handoff")
    end)

    it("a round-final activation drains the granted move BEFORE Phases.advance (R1.2)", function()
        -- SQ-4: the shipped specs all keep p2b refreshed, so the drain's
        -- continuation always lands on a seat handoff — the both-done arm
        -- (drain prompt first, Phases.advance strictly after resolve) was
        -- unpinned. Stub shape from action_ui_spec "advances phase when both
        -- players done".
        attack_with_disembody()
        -- Make this the round's LAST activation: every other unit is
        -- exhausted ("atk" was exhausted at begin_activation), so once it
        -- ends both players are done.
        State.units["def"].exhausted = true
        State.units["p2b"].exhausted = true

        local advance_calls = 0
        local orig_advance = Phases.advance
        Phases.advance = function()
            advance_calls = advance_calls + 1
            return "end_phase"
        end

        end_via_prompt()

        assert.are.equal(
            "action_granted_move",
            State.pending_decision and State.pending_decision.type,
            "the drain prompt must be raised on the both-done path too"
        )
        assert.are.equal("action", State.current_phase, "still in the action phase while the prompt is up")
        assert.are.equal(0, advance_calls, "Phases.advance must WAIT for the drain")

        State.resolve_decision({ destination = { 11, 1, 5 } })
        Phases.advance = orig_advance

        local pos = State.units["def"].position
        assert.are.equal(11, pos.x or pos[1], "the round-final granted move still executes")
        assert.are.equal(1, advance_calls, "the phase advances exactly once, strictly after the resolve")
        assert.are.equal(0, count_type("action_select_unit"), "no seat handoff on the both-done path")
    end)

    it("the grant survives the active unit dying mid-pipeline", function()
        attack_with_disembody()

        -- The attacker then leaves engagement on a real move and dies to the
        -- engagement-leaving free hit: Combat.process_defeat's teardown nils
        -- State.current_activation WITHOUT Actions.end_activation ever
        -- running, and the move tail reaches _action_after_activation.
        State.units["atk"].health = 2
        Combat._die_override = 15
        Combat._die_override_persist = true
        Phases._action_execute({ action = "move", destination = { 1, 1, 5 } })
        Combat._die_override_persist = false
        Combat._die_override = nil

        assert.is_nil(State.units["atk"], "precondition: the free hit killed the attacker")
        assert.is_nil(State.current_activation)

        local d = State.pending_decision
        assert.is_table(d)
        assert.are.equal("action_granted_move", d.type, "the grant must survive the mid-pipeline teardown")
        assert.are.equal("player2", d.player_key)
        assert.are.equal("def", d.context.unit_id)
    end)

    it("consume_granted_action finds and consumes end-of-activation grants with no live activation", function()
        State.current_activation = nil
        State.end_of_activation_grants = {
            { unit_id = "def", action = "move", no_retaliation = true, source = "Disembody" },
        }

        local found = Spells.has_granted_action("def", "move")
        assert.is_table(found)
        assert.is_true(found.no_retaliation)

        local consumed = Spells.consume_granted_action("def", "move")
        assert.is_table(consumed)
        assert.is_true(consumed.consumed)
        assert.is_nil(Spells.has_granted_action("def", "move"))
        assert.is_nil(Spells.consume_granted_action("def", "move"))
    end)

    it("has/consume_granted_action skip SKIPPED entries in both lists", function()
        -- ASYNC-1's predicate fix, pinned at the query level for all four
        -- loops: a skipped (declined) entry is terminal and must be invisible
        -- to both queries, in the activation list AND the end-of-activation
        -- list.
        State.current_activation = {
            unit_id = "atk",
            granted_actions = {
                { unit_id = "p2b", action = "move", skipped = true },
                { unit_id = "p2b", action = "move", tag = "accepted" },
            },
        }

        local found = Spells.has_granted_action("p2b", "move")
        assert.is_table(found)
        assert.are.equal("accepted", found.tag, "has: the skipped activation-list entry must be invisible")
        local consumed = Spells.consume_granted_action("p2b", "move")
        assert.are.equal("accepted", consumed.tag, "consume: the skipped activation-list entry must be invisible")
        assert.is_nil(Spells.has_granted_action("p2b", "move"))

        State.current_activation = nil
        State.end_of_activation_grants = {
            { unit_id = "def", action = "move", skipped = true },
            { unit_id = "def", action = "move", tag = "accepted" },
        }

        found = Spells.has_granted_action("def", "move")
        assert.is_table(found)
        assert.are.equal("accepted", found.tag, "has: the skipped end-of-activation entry must be invisible")
        consumed = Spells.consume_granted_action("def", "move")
        assert.are.equal("accepted", consumed.tag, "consume: the skipped end-of-activation entry must be invisible")
        assert.is_nil(Spells.has_granted_action("def", "move"))
    end)
end)
