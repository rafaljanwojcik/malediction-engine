-- S34 Stage G -- the `roll` and `number` slot kinds, at walk level.
--
-- WHAT IS UNDER TEST. `Phases._walk_target_slots` gains two more slot kinds:
--
--   * `roll` -- the answer is a die value produced by an ACTUAL roll raised
--     mid-walk on the `Combat.roll_die` seam (which honours
--     `Combat._die_override` for tests and renders the EXISTING `die_roll`
--     decision). The roll is its own slot so a later slot's `options` can be a
--     PURE function of `answers`: an options function is called up to three
--     times per offer (walk scan, prompt paint, liveness probe), so rolling
--     inside one is either impure or rolls a die during a scan of a card the
--     seat never plays.
--   * `number` -- the answer is an integer picked from [min..max] (each a
--     literal or a function of the answers so far; min defaults to 1),
--     rendered as one button per amount on the SHARED paginating card-pick
--     panel via `Phases._prompt_spell_slot_choice`, decision type
--     `action_select_spell_slot_number` -- so mandatory / the decline
--     re-raise / the bounded streak all ride along.
--
-- HOW EVERY TEST DRIVES IT. `Phases._walk_target_slots` directly, with
-- synthetic defs, the way spec/s34_position_slot_spec.lua drives the position
-- kind -- because the WALK branches are the thing under test, not any shipped
-- card's def and not the UI renderer. Every answer arrives through
-- `State.resolve_decision`, which is the same seam the die waiter and the
-- panel click resolve through. No render assertions.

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

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S34 roll and number target slots", function()
    ---Every printToAll message, in order.
    local said
    ---Which walk terminal ran, in order: "targets" / "cancel" / "refused".
    local log
    ---The answers array on_targets received, or nil while none has.
    local got_answers

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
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
        State._on_pending_decision = nil
        said = {}
        log = {}
        got_answers = nil
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---The walk's three terminals, logged so every test can assert WHICH ran.
    ---@param extra? table merged over the defaults (e.g. trigger_context)
    ---@return table
    local function walk_opts(extra)
        local opts = {
            -- S276 (owner ruling 2026-12-21, pay before looking): a roll slot commits the cast and is asked after
            -- the payment (Phases.slot_commits_cast); these bare walks pin the slot itself, so they ask it now.
            no_defer = true,
            on_targets = function(t)
                got_answers = t
                table.insert(log, "targets")
            end,
            on_cancel = function()
                table.insert(log, "cancel")
            end,
            on_refused = function()
                table.insert(log, "refused")
            end,
        }
        for k, v in pairs(extra or {}) do
            opts[k] = v
        end
        return opts
    end

    ---Answer the decision currently on screen, the way the die waiter or a
    ---panel click would.
    ---@param choice any
    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    ---Assert what is on screen. The is_not_nil half matters: on the
    ---pre-Stage-G code the walk ABORTS at the unsupported kind, so a bare
    ---`.type` read would report a nil index instead of naming the slot that
    ---never opened.
    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---@param slot table
    ---@return table def
    local function one_slot_def(slot)
        return { target_slots = { slot } }
    end

    ---A leading mode slot, so a following slot's index is genuinely 2.
    ---@return table slot
    local function lead_mode_slot()
        return {
            kind = "mode",
            prompt = "Probe -- choose one",
            options = { { value = "go", label = "Go" } },
        }
    end

    -- ============================================================
    -- 1. The roll slot. Raised on the Combat.roll_die seam: with the
    --    override cleared the EXISTING die_roll decision is pending, with
    --    the context fields the renderer reads; with the override set the
    --    value lands synchronously and no prompt appears at all.
    -- ============================================================

    describe("the roll slot kind", function()
        it("raises die_roll at the walk's own seat with the fields the renderer reads", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "roll", prompt = "Probe -- roll the extra die" }),
                walk_opts()
            )

            assert.is_false(
                said_anything_about("Unsupported target slot kind"),
                "roll must be an IMPLEMENTED kind, not one that falls off the end of the walk"
            )
            assert_pending("die_roll", "a roll slot raises the EXISTING die_roll decision, not a new type")
            local d = State.pending_decision
            assert.are.equal("player1", d.player_key, "the walk's own seat rolls -- no card routes a roll")
            assert.are.equal("Probe", d.context.reason, "_show_die_roll builds its headline label from context.reason")
            assert.are.equal("Probe -- roll the extra die", d.context.prompt)
            assert.is_function(d.context.on_refused, "the refusal escape hatch rides on the CONTEXT")
            assert.are.equal(
                d.context.on_refused,
                d.on_refused,
                "Combat.roll_die lifts context.on_refused onto the decision itself -- "
                    .. "without it a refused render strands the walk"
            )
        end)

        it("the rolled value lands in the answers at the slot's own index", function()
            local tc = { window_type = "after_attack_roll" }
            local def = { target_slots = { lead_mode_slot(), { kind = "roll", prompt = "Probe -- roll" } } }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts({ trigger_context = tc }))
            assert_pending("action_select_spell_slot_mode", "fixture: the mode slot must open first")
            answer({ card_name = "go" })
            assert_pending("die_roll")

            answer(14)

            assert.are.same({ "targets" }, log, "the walk must finish, not cancel")
            assert.are.same({ "go", 14 }, got_answers, "the die value is answers[2] -- the roll slot's own index")
            assert.are.equal(14, tc.extra_die_value, "the physical path stashes the payload-authority copy too")
        end)

        it("_die_override lands the value SYNCHRONOUSLY -- no die_roll prompt at all", function()
            Combat._die_override = 17
            local def = { target_slots = { { kind = "roll", prompt = "Probe -- roll" }, lead_mode_slot() } }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts())

            -- The walk stepped STRAIGHT past the roll: slot 2's prompt is up.
            assert_pending("action_select_spell_slot_mode", "the override must short-circuit before any raise")
            answer({ card_name = "go" })

            assert.are.same({ "targets" }, log)
            assert.are.same({ 17, "go" }, got_answers, "the overridden value is answers[1]")
        end)

        it("stashes the value on trigger_context.extra_die_value -- the engine's own copy", function()
            Combat._die_override = 11
            local tc = { window_type = "after_attack_roll" }
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "roll", prompt = "p" }),
                walk_opts({ trigger_context = tc })
            )

            assert.are.same({ "targets" }, log)
            assert.are.equal(11, tc.extra_die_value, "answer_protocol §9: the resolver prefers this over the payload")
            assert.are.equal(11, got_answers[1], "and the positional answer still carries it as the driver fallback")
        end)

        it("survives a walk with no trigger_context table", function()
            Combat._die_override = 9
            Phases._walk_target_slots("player1", "Probe", one_slot_def({ kind = "roll", prompt = "p" }), walk_opts())

            assert.are.same({ "targets" }, log, "no trigger context means nowhere to stash -- never a crash")
            assert.are.same({ 9 }, got_answers)
        end)

        it("a nil die answer cancels LOUDLY instead of silently skipping the slot", function()
            -- The F3 one-entry-short disease, at the roll slot: an auto
            -- resolver that does not handle die_roll (state.lua invokes
            -- callback(choice) with whatever it returned, nil included) or a
            -- driver's bare State.resolve_decision(nil) used to ride
            -- accept({ nil }) -- the slot contributed NOTHING, the answers
            -- array came up one entry short, and every later slot read the
            -- wrong index. A non-answer is a CANCELLATION: loud, and nothing
            -- spent.
            local def = { target_slots = { lead_mode_slot(), { kind = "roll", prompt = "Probe -- roll" } } }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts())
            answer({ card_name = "go" })
            assert_pending("die_roll")

            answer(nil)

            assert.are.same({ "cancel" }, log, "a nil die value must cancel the walk, never skip the slot")
            assert.is_nil(got_answers, "nothing may be accepted -- least of all a one-entry-short answers array")
            assert.is_true(
                said_anything_about("not a die value"),
                "the rejection must be printed -- a silent evaporating cast reads as an engine failure; saw: "
                    .. table.concat(said, " | ")
            )
            assert.is_nil(State.pending_decision, "no prompt may be left up")
        end)

        it("a string die value from a driver is COERCED to the number, stash included", function()
            local tc = { window_type = "after_attack_roll" }
            local def = { target_slots = { lead_mode_slot(), { kind = "roll", prompt = "Probe -- roll" } } }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts({ trigger_context = tc }))
            answer({ card_name = "go" })
            assert_pending("die_roll")

            answer("20")

            assert.are.same({ "targets" }, log)
            assert.are.equal(20, got_answers[2], "the positional answer is the NUMBER 20")
            assert.are.equal("number", type(got_answers[2]), "coerced, not the string the driver sent")
            assert.are.equal(20, tc.extra_die_value)
            assert.are.equal(
                "number",
                type(tc.extra_die_value),
                "the payload-authority stash must be typed like the driver fallback it outranks"
            )
        end)

        it("refuses answered_by = opponent loudly instead of routing the roll", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "roll", prompt = "p", answered_by = "opponent" }),
                walk_opts()
            )

            assert.is_true(
                said_anything_about("is a roll slot and cannot be answered by another seat"),
                "an unsupported FIELD on a supported kind deserves the same noise as an unsupported kind; saw: "
                    .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log)
            assert.is_nil(State.pending_decision, "no die_roll prompt may be raised at either seat")
        end)

        it("a refused render routes through context.on_refused to the caller's on_refused", function()
            -- Fail the render of exactly this decision type, the way the
            -- CLR/NRE class does in TTS: State.set_pending_decision pcalls
            -- this hook, and a throw clears the slot and fires the decision's
            -- own on_refused -- which Combat.roll_die lifted off the context.
            State._on_pending_decision = function(d)
                if d.type == "die_roll" then
                    error("simulated render fault")
                end
            end
            Phases._walk_target_slots("player1", "Probe", one_slot_def({ kind = "roll", prompt = "p" }), walk_opts())

            assert.are.same({ "refused" }, log, "a refused render is not a cancellation and is not a cast")
            assert.is_nil(got_answers, "nothing may be accepted")
        end)
    end)

    -- ============================================================
    -- 2. The number slot. Raised through the SHARED
    --    Phases._prompt_spell_slot_choice, so the decision type, the valid
    --    set, mandatory and the streak machinery are all the mode branch's
    --    -- what is new is the numeric range and its failure arms.
    -- ============================================================

    describe("the number slot kind", function()
        it("raises action_select_spell_slot_number with one numbered option per legal amount", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 2, max = 4, prompt = "Probe -- how much?" }),
                walk_opts()
            )

            assert.is_false(
                said_anything_about("Unsupported target slot kind"),
                "number must be an IMPLEMENTED kind, not one that falls off the end of the walk"
            )
            assert_pending("action_select_spell_slot_number", "a number slot must raise its own decision type")
            local d = State.pending_decision
            assert.are.equal("player1", d.player_key)
            assert.are.equal("Probe", d.context.card_name, "context.card_name stays the SPELL's CARD_DB key")
            assert.are.equal("Probe -- how much?", d.context.prompt)
            assert.is_nil(d.context.mandatory, "an ordinary slot carries no mandatory flag")
            assert.are.equal(3, #d.context.options)
            for idx, n in ipairs({ 2, 3, 4 }) do
                assert.are.equal(n, d.context.options[idx].value, "the VALUE is the number itself")
                assert.are.equal(tostring(n), d.context.options[idx].label, "the label is its string")
            end
        end)

        it("min defaults to 1", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", max = 2, prompt = "p" }),
                walk_opts()
            )

            assert_pending("action_select_spell_slot_number")
            local values = {}
            for _, opt in ipairs(State.pending_decision.context.options) do
                table.insert(values, opt.value)
            end
            assert.are.same({ 1, 2 }, values)
        end)

        it("a pick accepts the NUMBER into the answers -- not its label", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = 3, prompt = "p" }),
                walk_opts()
            )
            assert_pending("action_select_spell_slot_number")

            answer({ card_name = 2 })

            assert.are.same({ "targets" }, log)
            assert.are.equal(2, got_answers[1], "the amount itself is the slot's answer")
            assert.are.equal("number", type(got_answers[1]), "a NUMBER, so resolvers never tonumber() a label")
        end)

        it("min and max may be functions of (answers, per_slot, trigger_context)", function()
            local seen
            local tc = { bonus = 1 }
            local def = {
                target_slots = {
                    lead_mode_slot(),
                    {
                        kind = "number",
                        prompt = "Probe -- how much?",
                        min = function()
                            return 2
                        end,
                        max = function(answers, per_slot, trigger_context)
                            seen = { answers, per_slot, trigger_context }
                            return (answers[1] == "go" and 3 or 0) + trigger_context.bonus
                        end,
                    },
                },
            }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts({ trigger_context = tc }))
            answer({ card_name = "go" })

            assert_pending("action_select_spell_slot_number")
            local values = {}
            for _, opt in ipairs(State.pending_decision.context.options) do
                table.insert(values, opt.value)
            end
            assert.are.same({ 2, 3, 4 }, values, "min 2 and max (3 + 1) = 4, both computed")
            assert.are.equal("go", seen[1][1], "the flat answers so far")
            assert.are.equal("go", seen[2][1][1], "then per_slot")
            assert.are.equal(tc, seen[3], "then the trigger context, F-thread convention")
        end)

        it("a THROWING max aborts even on an optional slot -- a throw is not an empty range", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({
                    kind = "number",
                    min = 1,
                    max = function()
                        error("author typo")
                    end,
                    prompt = "p",
                    optional = true,
                }),
                walk_opts()
            )

            assert.is_true(
                said_anything_about("Could not compute the number range for Probe"),
                "the F3 doctrine: a fault must be named as one; saw: " .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log, "optional must mean 'computed cleanly and empty', never 'threw'")
        end)

        it("a THROWING min aborts the same way", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({
                    kind = "number",
                    min = function()
                        error("author typo")
                    end,
                    max = 3,
                    prompt = "p",
                }),
                walk_opts()
            )

            assert.is_true(said_anything_about("Could not compute the number range for Probe"))
            assert.are.same({ "cancel" }, log)
        end)

        it("a missing max aborts loudly -- an authoring mistake, not a rules outcome", function()
            Phases._walk_target_slots("player1", "Probe", one_slot_def({ kind = "number", prompt = "p" }), walk_opts())

            assert.is_true(
                said_anything_about("has a non-number amount range"),
                "a def with no max must be named as broken, not skipped; saw: " .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log)
        end)

        it("a non-number max aborts the same way", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = "seven", prompt = "p" }),
                walk_opts()
            )

            assert.is_true(said_anything_about("has a non-number amount range"))
            assert.are.same({ "cancel" }, log)
        end)

        it("max < min SKIPS an optional slot, contributing nothing", function()
            local def = {
                target_slots = {
                    lead_mode_slot(),
                    { kind = "number", min = 2, max = 1, prompt = "p", optional = true },
                },
            }
            Phases._walk_target_slots("player1", "Probe", def, walk_opts())
            answer({ card_name = "go" })

            assert.are.same({ "targets" }, log, "an empty OPTIONAL range must be skipped, not aborted")
            assert.are.same({ "go" }, got_answers, "the skipped slot contributes nothing")
            assert.is_false(said_anything_about("No legal amount"))
        end)

        it("max < min ABORTS a required slot by name", function()
            -- The Somber Surrender shape: a max that computes to 0 (an ally at
            -- 0 health) against the default min of 1.
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({
                    kind = "number",
                    max = function()
                        return 0
                    end,
                    prompt = "p",
                }),
                walk_opts()
            )

            assert.is_true(
                said_anything_about("No legal amount for Probe"),
                "an empty range on a required slot must abort by name; saw: " .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log)
        end)

        it("a ONE-VALUE range raises exactly one option and the pick casts", function()
            -- The Somber Surrender shape at the boundary: an ally at 1 health
            -- gives the range [1..1] -- one legal amount is still a legal
            -- cast, not an empty range (kills the `max_v < min_v` -> `<=`
            -- mutation the S34 review measured as uncaught).
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = 1, prompt = "p" }),
                walk_opts()
            )

            assert_pending("action_select_spell_slot_number", "one legal amount must raise, not abort")
            assert.is_false(said_anything_about("No legal amount"))
            assert.are.equal(1, #State.pending_decision.context.options)
            assert.are.equal(1, State.pending_decision.context.options[1].value)

            answer({ card_name = 1 })

            assert.are.same({ "targets" }, log)
            assert.are.same({ 1 }, got_answers)
        end)

        it("a NaN bound aborts through the non-number-range arm -- never a dead prompt", function()
            -- NaN passes a bare type() check and every comparison guard
            -- (NaN < min is false), and `for n = min, NaN` then runs zero
            -- iterations -- the prompt would rise over an EMPTY options list,
            -- the documented dead-looking backstop. An unrepresentable bound
            -- is the same authoring mistake as a string, named the same way.
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = 0 / 0, prompt = "p" }),
                walk_opts()
            )

            assert.is_true(
                said_anything_about("has a non-number amount range"),
                "NaN must be rejected as loudly as a string bound; saw: " .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log)
        end)

        it("an INFINITE max aborts the same way instead of building an unbounded button list", function()
            -- Written AFTER the guard landed, deliberately: pre-fix this was
            -- not a red but a hang (`for n = 1, math.huge` never terminates),
            -- so the NaN sibling above carried the observed red for the
            -- non-finite class. Lua division by zero yields inf without
            -- throwing, so the faulted arm never catches it either.
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = math.huge, prompt = "p" }),
                walk_opts()
            )

            assert.is_true(
                said_anything_about("has a non-number amount range"),
                "an unbounded range must be refused as an authoring mistake; saw: " .. table.concat(said, " | ")
            )
            assert.are.same({ "cancel" }, log)
        end)

        it("fractional bounds floor to the branch's integer contract", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1.5, max = 3.7, prompt = "p" }),
                walk_opts()
            )

            assert_pending("action_select_spell_slot_number")
            local values = {}
            for _, opt in ipairs(State.pending_decision.context.options) do
                table.insert(values, opt.value)
            end
            assert.are.same({ 1, 2, 3 }, values, "floored bounds -- whole-amount buttons, never 1.5/2.5/3.5")
        end)

        it("mandatory rides the shared machinery: a decline re-raises instead of aborting", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = 2, prompt = "p", mandatory = true }),
                walk_opts()
            )
            assert_pending("action_select_spell_slot_number")
            assert.is_true(State.pending_decision.context.mandatory, "the compelled flag rides the context")

            answer("decline")

            assert_pending("action_select_spell_slot_number", "a compelled slot may not be declined away")
            assert.are.same({}, log, "no terminal may run on the decline")

            answer({ card_name = 2 })

            assert.are.same({ "targets" }, log, "the re-raised slot must still accept")
            assert.are.equal(2, got_answers[1])
        end)

        it("an out-of-range number cancels rather than casts", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = 3, prompt = "p" }),
                walk_opts()
            )

            answer({ card_name = 5 })

            assert.are.same({ "cancel" }, log, "5 is outside the valid set the walk built from the range")
            assert.is_nil(got_answers, "nothing may be accepted")
        end)

        it("a decline aborts silently on an ordinary slot", function()
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = 3, prompt = "p" }),
                walk_opts()
            )

            answer("decline")

            assert.are.same({ "cancel" }, log)
            assert.are.equal(0, #said, "a cancellation is not an engine failure -- nothing is printed")
        end)

        it("a refused render reaches the caller's on_refused", function()
            State._on_pending_decision = function(d)
                if d.type == "action_select_spell_slot_number" then
                    error("simulated render fault")
                end
            end
            Phases._walk_target_slots(
                "player1",
                "Probe",
                one_slot_def({ kind = "number", min = 1, max = 3, prompt = "p" }),
                walk_opts()
            )

            assert.are.same({ "refused" }, log, "a refused render is not a cancellation and is not a cast")
        end)
    end)

    -- ============================================================
    -- 3. The two registers. BUILT_SLOT_KINDS is the scan's mirror of the
    --    walk (the s33 fence derives the set relationship; these rows pin
    --    the two new entries by name), and _slot_has_candidates is its
    --    mirror for candidacy.
    -- ============================================================

    describe("the two registers", function()
        it("BUILT_SLOT_KINDS names both new kinds", function()
            assert.is_true(
                SpellsSwift.BUILT_SLOT_KINDS.roll == true,
                "a def leading with a roll slot would be suppressed by the availability scan"
            )
            assert.is_true(
                SpellsSwift.BUILT_SLOT_KINDS.number == true,
                "a def leading with a number slot would be suppressed by the availability scan"
            )
        end)

        it("_slot_has_candidates: a roll slot is always answerable", function()
            -- ⚠️ Like the position arm, this CANNOT fail first: an
            -- unrecognised kind already falls open to true at the bottom of
            -- the probe. Pinned anyway so a future arm that tries to COMPUTE
            -- an answer and gets it wrong in the withholding direction has
            -- one test to argue with.
            assert.is_true(Phases._slot_has_candidates("player1", {}, { kind = "roll", prompt = "p" }))
        end)

        it("_slot_has_candidates: a number slot answers max >= min", function()
            assert.is_true(Phases._slot_has_candidates("player1", {}, { kind = "number", min = 1, max = 3 }))
            assert.is_false(
                Phases._slot_has_candidates("player1", {}, { kind = "number", min = 2, max = 1 }),
                "an empty range is unanswerable -- agreement with the walk, not the fall-open guess"
            )
        end)

        it("_slot_has_candidates: number's min default and field functions resolve through the probe", function()
            assert.is_true(
                Phases._slot_has_candidates("player1", {}, { kind = "number", max = 1 }),
                "min defaults to 1"
            )
            assert.is_false(
                Phases._slot_has_candidates("player1", {}, { kind = "number", max = 0 }),
                "max 0 against the default min of 1 is empty"
            )
            assert.is_true(
                Phases._slot_has_candidates("player1", {}, {
                    kind = "number",
                    max = function(_answers, _per_slot, trigger_context)
                        return (trigger_context and trigger_context.n) or 0
                    end,
                }, { n = 2 }),
                "the probe must hand a max FUNCTION the trigger context, exactly as the walk does"
            )
        end)

        it("_slot_has_candidates: a faulted or non-number max falls open", function()
            assert.is_true(
                Phases._slot_has_candidates("player1", {}, {
                    kind = "number",
                    max = function()
                        error("x")
                    end,
                }),
                "a fault falls open -- a wrong false hides a held card with nothing printed"
            )
            assert.is_true(
                Phases._slot_has_candidates("player1", {}, { kind = "number", max = "seven" }),
                "an authoring mistake is named loudly by the walk at raise time, not hidden here"
            )
        end)
    end)
end)
