-- S34 Stage G, builder G2 -- the two defs behind the `roll` and `number` slot
-- kinds, the fortunes_favor resolver rewrite, the emptied suppression
-- register, and the ui.lua halves that let a seat actually answer a number
-- slot.
--
-- WHAT IS UNDER TEST. Data, one resolver, and the render layer's agreement
-- with the walk that already shipped (G1's branches):
--   * Fortune's Favor gains { roll, mode } target_slots -- S33's
--     roll-then-offer ruling: the two options cannot EXIST until the extra
--     die has been rolled, so the roll is its own slot and the offer is a
--     PURE function of answers + trigger_context;
--   * its resolver becomes positionally honest: targets[1] = the rolled
--     extra die, targets[2] = "original"/"new" -- and the ENGINE's own copy
--     (trigger_context.extra_die_value, stashed by the roll branch) outranks
--     the positional answer (answer_protocol.md par.9);
--   * SpellsSwift.SUPPRESSED_REACTIONS goes EMPTY -- the last card leaves the
--     register by deleting its one line;
--   * Somber Surrender gains { unit, unit-excluding-slot-1, number } slots,
--     closing its charges-and-lies shape (a targetless proactive cast used to
--     resolve short at full echo); the sacrifice_heal resolver is UNCHANGED;
--   * ui.lua renders action_select_spell_slot_number (show dispatch +
--     _show_spell_slot_number + DECISION_BTN_CHOICES row), and a click on the
--     shared card-pick panel resolves the NUMBER -- not its label string.
--
-- HOW THE WALK IS DRIVEN. Like spec/s34_position_defs_spec.lua: the real
-- Phases._walk_target_slots / Phases._action_spell / Actions.perform_attack,
-- answers through State.resolve_decision (the same seam the die waiter and
-- the panel click resolve through). The UI section additionally installs
-- main.lua's render hook and clicks the REAL global button handlers, because
-- the numeric round-trip through the panel is the seam that can silently
-- break: the walk's valid set keys the NUMBER, and a renderer that ever
-- routed the value through an XML attribute would resolve the STRING "3",
-- miss valid[3], and land every pick on cancel.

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
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("terrain")
require("endgame")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S34 roll/number defs and the number-slot UI", function()
    ---Every printToAll message, in order.
    local said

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
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units are logical-only (no TTS objects); the button painters would
        -- silently drop every entry. Under test is the def data, the walk's
        -- composition and the panel round-trip, not the standee buttons.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---@param opts? table
    ---@return string uid
    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---Set up an activation for a unit (the spells_spec helper, verbatim).
    ---@param unit_id string
    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    ---Give a player a card in hand and enough echo.
    ---@param player_key string
    ---@param card_name string
    ---@param echo? number
    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    ---@param expected_type string
    ---@param msg? string
    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    ---The hook lua/main.lua installs in the real game. Without it
    ---UI_Decision.show never runs during a walk, so _show_card_pick_panel
    ---never runs, so CARD_PICK_TYPES never registers the number type, so the
    ---slot-click gate is never exercised. Bridge.switch_seat_for_player is
    ---deliberately omitted: main.lua calls it bare and it touches live TTS
    ---userdata.
    local function install_render_hook()
        State._on_pending_decision = function(d)
            if UI_Decision.show(d) == false then
                State.clear_pending_decision()
            end
        end
    end

    -- ============================================================
    -- 1. The registers. SUPPRESSED_REACTIONS is EMPTY after this stage --
    --    the mechanism stays, the last entry leaves.
    -- ============================================================

    describe("the suppression register", function()
        it("SUPPRESSED_REACTIONS is the EXACT empty set", function()
            -- Not a membership probe: any future addition must be loud here,
            -- and so must a deletion of the table itself (the mechanism is
            -- kept -- it is the one place an unofferable card is named).
            assert.is_table(SpellsSwift.SUPPRESSED_REACTIONS, "the register table itself must survive")
            local remaining = {}
            for name in pairs(SpellsSwift.SUPPRESSED_REACTIONS) do
                table.insert(remaining, name)
            end
            assert.are.same({}, remaining, "the register empties in Stage G: Fortune's Favor got its slots")
        end)
    end)

    -- ============================================================
    -- 2. Fortune's Favor: the def shape, the pure offer, and the
    --    availability scan through the roll arm.
    -- ============================================================

    describe("Fortune's Favor def", function()
        it("carries the roll-then-offer slots and keeps its swift identity", function()
            local def = Spells.DEFINITIONS["Fortune's Favor"]
            assert.is_table(def)
            assert.are.equal("swift", def.spell_type)
            assert.are.equal(2, def.echo_cost)
            assert.are.equal("fortunes_favor", def.effect)
            assert.are.equal("after_attack_roll", def.timing and def.timing.window)
            assert.is_table(def.target_slots, "the def must be able to COLLECT what its resolver reads")
            assert.are.equal(2, #def.target_slots)
            assert.are.equal("roll", def.target_slots[1].kind, "the roll comes FIRST -- the offer depends on it")
            assert.are.equal("mode", def.target_slots[2].kind)
            assert.is_function(def.target_slots[2].options, "the offer is computed from the rolls, not authored")
        end)

        it("the mode options are a PURE function of answers[1] and trigger_context.die_value", function()
            local options = Spells.DEFINITIONS["Fortune's Favor"].target_slots[2].options
            local tc = { die_value = 5 }

            local got = options({ 14 }, { { 14 } }, tc)

            assert.are.equal(2, #got)
            assert.are.equal("original", got[1].value)
            assert.truthy(got[1].label:find("5", 1, true), "the original roll's NUMBER must be on the button")
            assert.are.equal("new", got[2].value)
            assert.truthy(got[2].label:find("14", 1, true), "the extra roll's NUMBER must be on the button")

            -- Called up to three times per offer (walk scan, prompt paint,
            -- liveness probe) -- a second call must answer identically and
            -- roll nothing.
            local again = options({ 14 }, { { 14 } }, tc)
            assert.are.same(got, again, "the options function must be pure -- it is called repeatedly")
            assert.are.equal(0, #said, "and it must not print or prompt")
        end)

        it("labels 'original' with the EFFECTIVE standing die on a stacked cast", function()
            -- S34 fix round [1], RULED: on a SECOND copy (chain re-check,
            -- same context table) option 1 must name the die the engine will
            -- actually deliver -- cast 1's new_die_value when there is one --
            -- and its value stays "original", read by the resolver as KEEP
            -- THE STANDING RESULT.
            local options = Spells.DEFINITIONS["Fortune's Favor"].target_slots[2].options
            local got = options({ 8 }, { { 8 } }, { die_value = 5, new_die_value = 15 })

            assert.are.equal("original", got[1].value, "the value stays 'original' -- keep the standing result")
            assert.truthy(
                got[1].label:find("15", 1, true),
                "the button must name the die the engine will deliver, got: " .. got[1].label
            )
            assert.truthy(got[2].label:find("8", 1, true), "cast 2's own extra on the other button: " .. got[2].label)
        end)

        it("is live at after_attack_roll -- the roll arm answers slot 1", function()
            make_unit({ unit_id = "att", owner = "player1", position = { 0, 0, 0 } })
            make_unit({ unit_id = "def1", owner = "player2", position = { 0.5, 0, 0 } })
            give_spell("player2", "Fortune's Favor", 10)
            local ctx = { attacker_id = "att", target_id = "def1", attack_type = "melee", die_value = 5 }

            assert.is_true(
                SpellsSwift.is_reaction_live("Fortune's Favor", "after_attack_roll", ctx, "player2"),
                "window open, card in hand, echo up, slot 1 a roll -- the card must be offered"
            )
        end)
    end)

    -- ============================================================
    -- 3. The fortunes_favor resolver rewrite: positional honesty and the
    --    payload-authority rule, sampled from BOTH directions.
    -- ============================================================

    describe("the fortunes_favor resolver", function()
        local resolver
        before_each(function()
            resolver = SpellsSwift._swift_resolvers["fortunes_favor"]
            assert.is_function(resolver)
        end)

        it('"new" substitutes the rolled extra die from targets[1] when the engine stashed nothing', function()
            local tc = { die_value = 5 }
            resolver(nil, { 7, "new" }, "player2", tc)
            assert.are.equal(7, tc.new_die_value, "the driver-fallback path: tonumber(targets[1])")
        end)

        it("prefers trigger_context.extra_die_value over the positional answer (par.9)", function()
            -- A driver (or Stage 3's bot) can fabricate targets[1]; the
            -- engine's own copy of the roll must win.
            local tc = { die_value = 5, extra_die_value = 7 }
            resolver(nil, { 20, "new" }, "player2", tc)
            assert.are.equal(7, tc.new_die_value, "the engine copy outranks the payload")
        end)

        it('"original" substitutes NOTHING', function()
            local tc = { die_value = 5, extra_die_value = 7 }
            resolver(nil, { 7, "original" }, "player2", tc)
            assert.is_nil(tc.new_die_value, "keeping the original roll means writing nothing at all")
        end)

        it("an absent choice substitutes NOTHING -- the old one-slot payload no longer substitutes", function()
            -- The S33-era scripted shape { <value> } must be inert now: under
            -- the old resolver it substituted targets[1], which is exactly the
            -- positional dishonesty this stage removes.
            local tc = { die_value = 5 }
            resolver(nil, { 15 }, "player2", tc)
            assert.is_nil(tc.new_die_value)
        end)

        it("tolerates a string die value from a driver", function()
            local tc = { die_value = 5 }
            resolver(nil, { "13", "new" }, "player2", tc)
            assert.are.equal(13, tc.new_die_value)
        end)

        it("survives a missing trigger_context", function()
            assert.has_no.errors(function()
                resolver(nil, { 7, "new" }, "player2", nil)
            end)
        end)

        it("consumes the engine stash ONCE -- cleared before use", function()
            -- S34 fix round [3]: the stash lives on the window's SHARED
            -- roll_ctx, and door 9's chain re-check skips the walk when a
            -- scripted slice supplies targets -- so a stash left behind here
            -- would silently replace the die a second cast's slice names.
            local tc = { die_value = 5, extra_die_value = 7 }
            resolver(nil, { 20, "new" }, "player2", tc)
            assert.are.equal(7, tc.new_die_value, "the engine copy still outranks the payload")
            assert.is_nil(tc.extra_die_value, "and is cleared at the moment it is consumed")
        end)

        it("clears the stash even when the choice keeps the standing result", function()
            local tc = { die_value = 5, extra_die_value = 7 }
            resolver(nil, { 7, "original" }, "player2", tc)
            assert.is_nil(tc.new_die_value)
            assert.is_nil(tc.extra_die_value, "an 'original' pick must not leave the roll lying around for cast 2")
        end)
    end)

    -- ============================================================
    -- 4. Fortune's Favor end to end through door 9: a REAL attack, the
    --    window, the walk's roll (via the override), the offer, and the
    --    emitter tail consuming new_die_value.
    -- ============================================================

    describe("Fortune's Favor through door 9", function()
        -- acc 5 / def 12 / pow 4/2 against 20 health: die 5 -> total 10 <
        -- 12 -> graze, 2 damage (18 left); die 15 -> total 20 >= 12 -> hit,
        -- 4 damage (16 left). The two outcomes differ, so the substitution
        -- is observable in the final health.
        local function attack_fixture()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 0, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            activate_unit(uid)
            make_unit({
                unit_id = "t1",
                owner = "player2",
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 20 },
                position = { 0.5, 0, 0 },
            })
            give_spell("player2", "Fortune's Favor", 10)
        end

        ---Auto-answer the window and the walk: name the card, force the
        ---walk's extra roll to `extra_roll`, then answer the mode slot with
        ---`mode_answer`. Pass nil to leave the mode prompt PENDING instead --
        ---the resolver then uninstalls itself at the window, because an
        ---installed auto resolver always invokes the callback (a nil return
        ---answers nil; it does not defer).
        ---@param extra_roll number
        ---@param mode_answer any
        ---@param seen? table captures the mode decision's context
        local function install_reaction_driver(extra_roll, mode_answer, seen)
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    -- The attack roll consumed the first override; arm the
                    -- SECOND for the walk's own roll slot, which raises on
                    -- the same Combat.roll_die seam.
                    Combat._die_override = extra_roll
                    if mode_answer == nil then
                        State._decision_auto_resolver = nil
                    end
                    return { card_name = "Fortune's Favor" }
                end
                if decision.type == "action_select_spell_slot_mode" then
                    if seen then
                        seen.context = decision.context
                    end
                    return mode_answer
                end
                return nil
            end
        end

        it('picking "new" resolves the attack with the substituted die', function()
            attack_fixture()
            local seen = {}
            install_reaction_driver(15, { card_name = "new" }, seen)

            Combat._die_override = 5
            Actions.perform_attack("u1", "t1", "melee", function() end)

            assert.are.equal(16, State.units.t1.health, "die 15 -> hit -> 4 damage: the extra roll was used")
            assert.are.equal(8, State.players.player2.echo, "the swift cost its 2 echo")
            assert.are.equal("Fortune's Favor", State.players.player2.discard[1])
            -- The offer the seat saw named both numbers.
            assert.is_table(seen.context, "fixture: the mode prompt must have been raised")
            local labels = {}
            for _, opt in ipairs(seen.context.options) do
                labels[opt.value] = opt.label
            end
            assert.truthy(labels.original:find("5", 1, true), "the original roll on its button: " .. labels.original)
            assert.truthy(labels.new:find("15", 1, true), "the extra roll on its button: " .. labels.new)
        end)

        it('picking "original" resolves the attack with the unchanged die', function()
            attack_fixture()
            install_reaction_driver(15, { card_name = "original" })

            Combat._die_override = 5
            Actions.perform_attack("u1", "t1", "melee", function() end)

            assert.are.equal(18, State.units.t1.health, "die 5 -> graze -> 2 damage: the original roll stood")
            assert.are.equal(8, State.players.player2.echo, "the card was still played at full price")
            assert.are.equal("Fortune's Favor", State.players.player2.discard[1])
        end)

        ---Drive TWO Fortune's Favor casts on ONE window (the chain re-check
        ---re-scans the responder's hand after each resolution; two copies are
        ---deck-legal for an elite). Per offer n: `slices[n]` supplies a
        ---scripted target slice (door 9 then SKIPS the walk), else
        ---`extras[n]` arms the override for the walk's own roll slot.
        ---`modes[n]` answers the nth mode prompt; `seen[n]` captures its
        ---context.
        ---@param spec table {extras, modes, slices?, seen?}
        local function install_two_cast_driver(spec)
            local offer_n = 0
            local mode_n = 0
            State._decision_auto_resolver = function(decision)
                if decision.type == "swift_reaction" then
                    offer_n = offer_n + 1
                    local reply = { card_name = "Fortune's Favor" }
                    if spec.slices and spec.slices[offer_n] then
                        reply.targets = spec.slices[offer_n]
                    elseif spec.extras and spec.extras[offer_n] then
                        Combat._die_override = spec.extras[offer_n]
                    end
                    return reply
                end
                if decision.type == "action_select_spell_slot_mode" then
                    mode_n = mode_n + 1
                    if spec.seen then
                        spec.seen[mode_n] = decision.context
                    end
                    return spec.modes and spec.modes[mode_n]
                end
                return nil
            end
        end

        it("a SECOND copy labels 'original' with the STANDING die and picking it keeps that die", function()
            -- S34 fix round [1]. Cast 1: die 5 -> extra 15 -> "new". The chain
            -- re-check offers cast 2 on the SAME context: its extra is 2, and
            -- its option 1 must read the EFFECTIVE standing die (15) -- not
            -- the raw original 5, which the engine would not deliver.
            -- Picking "original" keeps the standing 15.
            attack_fixture()
            give_spell("player2", "Fortune's Favor", 10)
            local seen = {}
            install_two_cast_driver({
                extras = { 15, 2 },
                modes = { { card_name = "new" }, { card_name = "original" } },
                seen = seen,
            })

            Combat._die_override = 5
            Actions.perform_attack("u1", "t1", "melee", function() end)

            assert.is_table(seen[2], "fixture: the second cast's mode prompt must have been raised")
            local labels = {}
            for _, opt in ipairs(seen[2].options) do
                labels[opt.value] = opt.label
            end
            assert.truthy(
                labels.original:find("15", 1, true),
                "the keep button names the standing die: " .. labels.original
            )
            assert.truthy(labels.new:find("2", 1, true), "cast 2's own extra on the other: " .. labels.new)
            assert.are.equal(16, State.units.t1.health, "the attack resolved at the standing 15 -> hit -> 4 damage")
            assert.are.equal(6, State.players.player2.echo, "both copies were played at full price")
            assert.are.equal(2, #State.players.player2.discard)
        end)

        it("a SECOND copy picking its own fresh extra substitutes THAT value", function()
            attack_fixture()
            give_spell("player2", "Fortune's Favor", 10)
            install_two_cast_driver({
                extras = { 15, 2 },
                modes = { { card_name = "new" }, { card_name = "new" } },
            })

            Combat._die_override = 5
            Actions.perform_attack("u1", "t1", "melee", function() end)

            assert.are.equal(18, State.units.t1.health, "die 2 -> total 7 < def 12 -> graze -> 2 damage")
            assert.are.equal(6, State.players.player2.echo)
        end)

        it("a scripted second-cast slice substitutes ITS die, never cast 1's stale stash", function()
            -- S34 fix round [3]. Cast 1 walks (stashing extra_die_value = 15
            -- on the shared roll_ctx); a driver answers the re-offer with the
            -- documented slice { 3, "new" } -- door 9 skips the walk, so no
            -- fresh stash. The payload named die 3 and the engine must
            -- deliver die 3.
            attack_fixture()
            give_spell("player2", "Fortune's Favor", 10)
            install_two_cast_driver({
                extras = { 15 },
                modes = { { card_name = "new" } },
                slices = { [2] = { 3, "new" } },
            })

            Combat._die_override = 5
            Actions.perform_attack("u1", "t1", "melee", function() end)

            assert.are.equal(18, State.units.t1.health, "die 3 -> total 8 < def 12 -> graze -- NOT the stale 15")
            assert.are.equal(6, State.players.player2.echo, "the scripted cast still played at full price")
            assert.are.equal(2, #State.players.player2.discard)
        end)

        it(
            "cancelling at the mode slot costs nothing and resumes the attack -- the ruled-acceptable wasted roll",
            function()
                -- The walk sits ABOVE the echo deduction (door 9 walks before
                -- _play_reactive_swift charges), so a responder who rolls the
                -- extra die and then cancels has spent nothing -- the roll is
                -- wasted theatre, RULED ACCEPTABLE by the session owner because
                -- echo-before-walk would break the no-cost cancel contract for
                -- every card.
                attack_fixture()
                local attack_result
                install_reaction_driver(15, nil)

                Combat._die_override = 5
                Actions.perform_attack("u1", "t1", "melee", function(r)
                    attack_result = r
                end)

                -- The walk is suspended at the mode prompt; the extra die has
                -- ALREADY been rolled and stashed.
                assert_pending("action_select_spell_slot_mode", "fixture: the offer must be on screen")
                assert.is_nil(attack_result, "the interrupted attack must still be waiting")

                State.resolve_decision("decline")

                assert.is_table(attack_result, "the emitter continuation must resume on the cancel")
                assert.are.equal(18, State.units.t1.health, "the attack resolved with the ORIGINAL die")
                assert.are.equal(10, State.players.player2.echo, "no echo was spent")
                assert.are.equal("Fortune's Favor", State.players.player2.hand[1], "the card stays in hand")
                assert.are.equal(0, #State.players.player2.discard, "and never reached the discard")
            end
        )
    end)

    -- ============================================================
    -- 5. Somber Surrender: the def shape, the ANOTHER-ally exclusion, the
    --    health-capped amount range, and the walk end to end -- the
    --    charges-and-lies regression this stage closes.
    -- ============================================================

    describe("Somber Surrender def", function()
        it("keeps the def-level owned_allies sugar AND carries the three slots", function()
            local def = Spells.DEFINITIONS["Somber Surrender"]
            assert.is_table(def)
            assert.are.equal("swift", def.spell_type)
            assert.are.equal(3, def.echo_cost)
            assert.are.equal("sacrifice_heal", def.effect)
            assert.is_nil(def.timing, "proactive: no timing window")
            assert.are.equal("owned_allies", def.target_filter, "has_target / Spell Recall listing read the sugar")
            assert.is_table(def.target_slots)
            assert.are.equal(3, #def.target_slots)
            assert.are.equal("unit", def.target_slots[1].kind)
            assert.are.equal("owned_allies", def.target_slots[1].filter, "the resolver requires owner == player_key")
            assert.are.equal("unit", def.target_slots[2].kind)
            assert.are.equal("owned_allies", def.target_slots[2].filter)
            assert.is_function(def.target_slots[2].candidate_filter, '"ANOTHER ally" -- slot 2 excludes slot 1')
            assert.are.equal("number", def.target_slots[3].kind)
            assert.are.equal(1, def.target_slots[3].min)
            assert.is_function(def.target_slots[3].max, '"up to its health" -- computed from slot 1\'s answer')
        end)

        it("slot 2's filter excludes exactly the ally slot 1 named", function()
            local cf = Spells.DEFINITIONS["Somber Surrender"].target_slots[2].candidate_filter
            assert.is_falsy(cf("a1", { "a1" }, { { "a1" } }, "player1", nil), "the same ally cannot receive")
            assert.is_truthy(cf("a2", { "a1" }, { { "a1" } }, "player1", nil), "another ally can")
        end)

        it("slot 3's max is the CURRENT health of slot 1's ally, and 0 when it is gone", function()
            make_unit({ unit_id = "a1", owner = "player1", health = 4, max_health = 10 })
            local max = Spells.DEFINITIONS["Somber Surrender"].target_slots[3].max
            assert.are.equal(4, max({ "a1" }, { { "a1" } }, nil))
            assert.are.equal(0, max({ "gone" }, { { "gone" } }, nil), "a vanished ally has no legal amount")
            assert.are.equal(0, max({}, {}, nil), "no answer, no amount")
        end)

        describe("the walk, end to end", function()
            local function cast_fixture()
                local caster = make_unit({ unit_id = "caster", owner = "player1", position = { -5, 1, 0 } })
                activate_unit(caster)
                make_unit({ unit_id = "a1", owner = "player1", health = 4, max_health = 10, position = { 0, 1, 0 } })
                make_unit({ unit_id = "a2", owner = "player1", health = 3, max_health = 10, position = { 2, 1, 0 } })
                give_spell("player1", "Somber Surrender", 10)
            end

            it("a targetless proactive cast PROMPTS instead of resolving short -- the regression", function()
                cast_fixture()

                Phases._action_spell("player1", "Somber Surrender", nil)

                assert_pending(
                    "action_select_spell_target",
                    "the pre-stage failure: no slots, so the cast resolved with empty targets at full echo"
                )
                assert.are.equal(10, State.players.player1.echo, "nothing is charged before the walk finishes")
                assert.are.equal(4, State.units.a1.health, "the resolver must not have run")
                assert.are.equal("Somber Surrender", State.players.player1.hand[1], "the card stays in hand")
            end)

            it("walks all three slots: pick A, pick B (A excluded), pick N -> A pays N, B gains N", function()
                cast_fixture()

                Phases._action_spell("player1", "Somber Surrender", nil)
                assert_pending("action_select_spell_target", "slot 1: the ally to damage")
                State.resolve_decision({ target_id = "a1" })

                assert_pending("action_select_spell_target", "slot 2: the ally that recovers")
                local offered = {}
                for _, entry in ipairs(State.pending_decision.context.valid_targets or {}) do
                    offered[entry.unit_id] = true
                end
                assert.is_nil(offered.a1, '"ANOTHER ally" -- slot 1\'s pick must not be offered again')
                assert.is_true(offered.a2 == true, "the other ally must be")
                State.resolve_decision({ target_id = "a2" })

                assert_pending("action_select_spell_slot_number", "slot 3: how much")
                local values = {}
                for _, opt in ipairs(State.pending_decision.context.options) do
                    table.insert(values, opt.value)
                end
                assert.are.same({ 1, 2, 3, 4 }, values, "1..health(a1), each a NUMBER")
                assert.are.equal("number", type(values[1]), "the value is numeric -- no resolver ever tonumber()s")
                State.resolve_decision({ card_name = 3 })

                assert.is_not_nil(State.units.a1, "a non-lethal sacrifice leaves the ally standing")
                assert.are.equal(1, State.units.a1.health, "a1 paid 3")
                assert.are.equal(6, State.units.a2.health, "a2 recovered 3")
                assert.are.equal(7, State.players.player1.echo, "the cast went through at full price exactly once")
                assert.are.equal("Somber Surrender", State.players.player1.discard[1])
            end)

            it("the panel's own MAX button is the lethal amount, and picking it DEFEATS the ally", function()
                -- S34 fix round [0], the blocker: the number slot offers
                -- amount == health, so the lethal cast is seat-reachable --
                -- and the sacrifice must then actually die (removed from
                -- State.units, on_unit_defeated fired), not linger at 0
                -- health, activatable and targetable.
                cast_fixture()
                local defeated = {}
                Events.on("on_unit_defeated", function(data)
                    table.insert(defeated, data.unit_id)
                end)

                Phases._action_spell("player1", "Somber Surrender", nil)
                State.resolve_decision({ target_id = "a1" })
                State.resolve_decision({ target_id = "a2" })
                assert_pending("action_select_spell_slot_number")
                local opts = State.pending_decision.context.options
                assert.are.equal(4, opts[#opts].value, "the panel's last button IS the lethal amount")
                State.resolve_decision({ card_name = 4 })

                assert.is_nil(State.units.a1, "a lethal sacrifice must REMOVE the ally")
                assert.are.same({ "a1" }, defeated, "through the real defeat pipeline, exactly once")
                assert.are.equal(7, State.units.a2.health, "a2 recovered the full 4")
                assert.are.equal(7, State.players.player1.echo, "the cast completed at full price")
                local found = false
                for _, c in ipairs(State.players.player1.discard) do
                    if c == "Somber Surrender" then
                        found = true
                    end
                end
                assert.is_true(found, "the swift itself still reaches the discard after the async defeat")
            end)

            it("a composed same-ally payload is a FULL no-op at full price -- the payload-refusal shape", function()
                -- S34 fix round [5]: the walk's slot-2 filter enforces
                -- "ANOTHER ally" for a seat, but Phases._action_spell with a
                -- composed targets array (a driver, replay, Stage 3's bot)
                -- skips the walk entirely. The resolver must carry the rule
                -- itself -- mirroring price_of_devotion's distinctness guard.
                cast_fixture()
                local heals = 0
                Events.on("on_health_recovered", function()
                    heals = heals + 1
                end)

                Phases._action_spell("player1", "Somber Surrender", { "a1", "a1", 2 })

                assert.are.equal(4, State.units.a1.health, "the ally's health must never even dip")
                assert.are.equal(0, heals, "no heal may fire -- a round-trip would still feed heal modifiers")
                assert.are.equal(7, State.players.player1.echo, "echo IS charged -- the standard payload refusal")
                assert.are.equal("Somber Surrender", State.players.player1.discard[1])
            end)
        end)
    end)

    -- ============================================================
    -- 5c. The die-roll waiter -- S34 fix round [4]. A die_roll resolved by
    --     a driver leaves that seat's physical-roll waiter armed; when that
    --     tint's d20 later settles, the stale waiter must NOT answer the
    --     next die_roll of another seat or purpose. Identity against the
    --     decision it was armed for, not type.
    -- ============================================================

    describe("the die-roll waiter", function()
        it("a waiter armed for a RESOLVED decision must not answer the next die_roll", function()
            install_render_hook()
            local got1, got2
            Combat.roll_die("player1", function(v)
                got1 = v
            end, { reason = "probe_one" })
            assert_pending("die_roll", "fixture: player1's roll prompt must be up")
            assert.is_function(Combat._roll_waiters.player1, "fixture: the physical waiter must be armed")

            -- A driver resolves the decision programmatically; the waiter
            -- stays armed (the leak under test).
            State.resolve_decision(11)
            assert.are.equal(11, got1)
            local stale = Combat._roll_waiters.player1
            assert.is_function(stale, "fixture: the leaked waiter this test exists for")

            -- The next die_roll belongs to the OTHER seat.
            Combat.roll_die("player2", function(v)
                got2 = v
            end, { reason = "probe_two" })
            assert_pending("die_roll")

            -- Player1's tinted d20 settles NOW.
            stale(17)

            assert.is_nil(got2, "the stale waiter must not resolve another seat's question")
            assert.is_not_nil(State.pending_decision, "player2's prompt must still be up")
            assert.are.equal("player2", State.pending_decision.player_key)

            -- And the RIGHT waiter still answers it.
            Combat._roll_waiters.player2(9)
            assert.are.equal(9, got2)
            assert.is_nil(State.pending_decision)
        end)

        it("Combat.reset disarms every roll waiter", function()
            Combat.await_player_roll("player1", function() end)
            assert.is_function(Combat._roll_waiters.player1)

            Combat.reset()

            assert.is_nil(next(Combat._roll_waiters), "a leftover waiter is a live callback into a dead flow")
        end)
    end)

    -- ============================================================
    -- 5b. The sacrifice_heal resolver -- the S34 fix round's blocker pair.
    --     [0]: a lethal sacrifice must DEFEAT the source (check_defeat +
    --     async process_defeat, the retribution shape), with the heal
    --     landing FIRST (order ruling: "recovers health equal to the damage
    --     suffered this way" is simultaneous -- the sacrifice's own on-defeat
    --     reactions must not interleave before the printed heal).
    --     [5]: "ANOTHER ally" is the resolver's rule too, not just the
    --     walk's slot-2 filter -- a composed-targets door (a driver, replay,
    --     Stage 3's bot) must not damage and heal the SAME ally.
    -- ============================================================

    describe("the sacrifice_heal resolver", function()
        local resolver
        before_each(function()
            resolver = SpellsSwift._swift_resolvers["sacrifice_heal"]
            assert.is_function(resolver)
        end)

        it("a lethal amount defeats the source -- async, heal first, resolver owns its done", function()
            -- A REAL CARD_DB unit (echo 3) so the defeat's mastery award is
            -- observable. add_test_unit directly -- no register_unit_skills,
            -- so Dead-at-Arms' Persist cannot interfere with the defeat.
            State.add_test_unit({
                unit_id = "sac1",
                owner = "player1",
                card_name = "Dead-at-Arms",
                health = 4,
                max_health = 10,
            })
            State.add_test_unit({ unit_id = "ben1", owner = "player1", health = 3, max_health = 10 })
            local heal_at_defeat
            Events.on("on_unit_defeated", function(data)
                if data.unit_id == "sac1" then
                    heal_at_defeat = State.units.ben1.health
                end
            end)
            local done_calls = 0
            local units_at_done
            local ret = resolver(nil, { "sac1", "ben1", 4 }, "player1", nil, function()
                done_calls = done_calls + 1
                units_at_done = State.units.sac1
            end)

            assert.is_true(ret, "the lethal path is ASYNC -- the resolver must own resolver_done")
            assert.are.equal(1, done_calls, "and drive it exactly once")
            assert.is_nil(State.units.sac1, "the source must be REMOVED, not left at 0 health and targetable")
            assert.is_nil(units_at_done, "resolver_done must fire only after the defeat completed")
            assert.are.equal(7, State.units.ben1.health, "the beneficiary recovers the FULL amount")
            assert.are.equal(7, heal_at_defeat, "ORDER RULING: the heal lands BEFORE the defeat processing")
            assert.are.equal(3, State.players.player2.mastery, "the opponent is awarded Dead-at-Arms' mastery")
            local in_discard = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Dead-at-Arms" then
                    in_discard = true
                end
            end
            assert.is_true(in_discard, "the defeated unit's card reaches its owner's discard")
        end)

        it("a non-lethal amount stays synchronous and leaves the source alive", function()
            State.add_test_unit({ unit_id = "sac1", owner = "player1", health = 4, max_health = 10 })
            State.add_test_unit({ unit_id = "ben1", owner = "player1", health = 3, max_health = 10 })
            local done_calls = 0
            local ret = resolver(nil, { "sac1", "ben1", 2 }, "player1", nil, function()
                done_calls = done_calls + 1
            end)

            assert.is_nil(ret, "no prompt, no defeat -- the dispatcher's own tail is exactly right")
            assert.are.equal(0, done_calls, "a synchronous resolver must not touch resolver_done")
            assert.are.equal(2, State.units.sac1.health)
            assert.are.equal(5, State.units.ben1.health)
        end)

        it("refuses the SAME ally as source and beneficiary -- before any mutation", function()
            State.add_test_unit({ unit_id = "sac1", owner = "player1", health = 4, max_health = 10 })
            local heals = 0
            Events.on("on_health_recovered", function()
                heals = heals + 1
            end)

            resolver(nil, { "sac1", "sac1", 2 }, "player1", nil, nil)

            assert.are.equal(4, State.units.sac1.health, "the ally's health must never even dip")
            assert.are.equal(0, heals, "and no heal may fire -- a round-trip would still feed heal modifiers")
        end)
    end)

    -- ============================================================
    -- 6. The ui.lua halves. Without the show-chain entry the raise is
    --    REFUSED ("no UI handler") and the cast unwinds with nothing on
    --    screen; without the DECISION_BTN_CHOICES row the Cancel button is
    --    dead; and the panel click must resolve the NUMBER end to end.
    -- ============================================================

    describe("the number slot's UI", function()
        it("UI_Decision.show reaches a renderer for action_select_spell_slot_number", function()
            local ok = UI_Decision.show({
                type = "action_select_spell_slot_number",
                player_key = "player1",
                context = {
                    card_name = "Probe",
                    prompt = "Probe -- how much?",
                    options = { { value = 1, label = "1" }, { value = 2, label = "2" } },
                },
            })

            assert.is_true(ok, "the show chain must dispatch the type, not refuse the prompt")
            assert.is_false(
                said_anything_about("no UI handler"),
                "a refused render loses the prompt and unwinds the cast; saw: " .. table.concat(said, " | ")
            )
        end)

        describe("driven through the real walk with main.lua's render hook", function()
            local function walk_to_number_prompt()
                local caster = make_unit({ unit_id = "caster", owner = "player1", position = { -5, 1, 0 } })
                activate_unit(caster)
                make_unit({ unit_id = "a1", owner = "player1", health = 4, max_health = 10, position = { 0, 1, 0 } })
                make_unit({ unit_id = "a2", owner = "player1", health = 3, max_health = 10, position = { 2, 1, 0 } })
                give_spell("player1", "Somber Surrender", 10)
                install_render_hook()

                Phases._action_spell("player1", "Somber Surrender", nil)
                State.resolve_decision({ target_id = "a1" })
                State.resolve_decision({ target_id = "a2" })
                assert_pending("action_select_spell_slot_number", "fixture: the number prompt must be up")
            end

            it("a REAL panel slot click resolves the NUMBER -- the round-trip that must not stringify", function()
                walk_to_number_prompt()

                -- Slot 2 carries the value 2 (options are 1..4 in order).
                -- The real handler resolves { card_name = _card_pick_values[2] },
                -- and _card_pick_values carries raw Lua values -- no XML
                -- round-trip. A renderer that stringified would resolve "2",
                -- miss valid[2], and cancel the cast instead of resolving it.
                onSwiftReactionBtn2Click(nil)

                -- The healthy end state: the cast resolved and the spell tail
                -- re-prompted the caster's action menu. A stringified value
                -- would instead leave the NUMBER prompt up (the amber
                -- re-prompt line) or cancel the cast with nothing spent.
                assert_pending("action_choose_action", "the click must ANSWER the prompt and finish the cast")
                assert.are.equal(2, State.units.a1.health, "a1 paid 2 -- the numeric value reached the resolver")
                assert.are.equal(5, State.units.a2.health, "a2 recovered 2")
                assert.are.equal(7, State.players.player1.echo)
                assert.are.equal("Somber Surrender", State.players.player1.discard[1])
            end)

            it("the HUD Cancel resolves through DECISION_BTN_CHOICES and unwinds with nothing spent", function()
                walk_to_number_prompt()

                onDecisionBtn1(nil)

                assert_pending("action_choose_action", "the seat is handed back to the action menu")
                assert.are.equal(4, State.units.a1.health, "nothing happened to the allies")
                assert.are.equal(3, State.units.a2.health)
                assert.are.equal(10, State.players.player1.echo, "no echo was spent")
                assert.are.equal("Somber Surrender", State.players.player1.hand[1], "the card stays in hand")
            end)
        end)
    end)
end)
