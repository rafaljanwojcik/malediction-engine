-- S32 Stage D: the proactive cast door closes on reaction-only swifts.
--
-- THE DEFECT, LIVE TODAY AND NOT A POST-MIGRATION HAZARD. `Spells.can_play_spell`
-- has no reaction-only gate at all, so a DRAGGED Curse of Lethargy resolves
-- against `State.current_activation` -- the CASTER's own -- and 3 echo buys the
-- caster -1 of their own AP. Dreadheart's Presence is the same shape, and every
-- ward registers a prevention handler for damage that is not coming.
--
-- 🔴 WINDOW-AWARE, NOT BLANKET, AND A BLANKET GATE BREAKS ECHO OF SARSTAN.
-- Echo tutors a swift out of the deck and calls `Spells.can_play_spell` on it
-- directly, and the cards it exists to fetch ARE reaction-only swifts -- its own
-- deck filter already restricts the search to `window == own_window`. A flat
-- refusal turns the card's headline clause into "cannot be played right now".
-- So the engine tracks which window is OPEN, and a reaction-only swift is
-- castable exactly while its own window is.
--
-- ⚠️ SAVE/RESTORE, NOT SET/CLEAR, because windows NEST: `_play_reactive_swift`
-- opens a `spell_play` window against the reaction being played, inside the
-- window that offered it. Clearing on the inner close would report the outer
-- window shut while it is still resolving -- which is exactly the moment Echo
-- of Sarstan asks. Same discipline `restore_free` already uses for
-- `_free_next_spell`.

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
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S32 the proactive cast gate", function()
    local said

    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_guid = opts.card_guid or ("card_" .. uid),
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 3, 1, 4 },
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

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        said = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        Bridge.show_spell_target_buttons = function(list)
            return #(list or {})
        end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =====================================================================

    it("refuses a reaction-only swift whose window is not open", function()
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        State.players.player1.hand = { "Curse of Lethargy" }
        State.players.player1.echo = 10

        local check = Spells.can_play_spell("player1", "Curse of Lethargy")
        assert.is_false(check.valid)
        assert.is_string(check.reason)
        assert.truthy(check.reason:find("reaction", 1, true), "the reason must say why: " .. check.reason)
    end)

    it("does not spend echo or AP on the refused cast", function()
        -- The live defect this closes: a dragged Curse of Lethargy resolved
        -- against the CASTER's own activation, so 3 echo bought -1 of their own
        -- AP.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        local ap_before = State.current_activation.ap
        State.players.player1.hand = { "Curse of Lethargy" }
        State.players.player1.echo = 10

        Spells.play_spell("player1", "Curse of Lethargy", {})

        assert.are.equal(10, State.players.player1.echo, "no echo spent")
        assert.are.equal(ap_before, State.current_activation.ap, "and the caster's own AP is untouched")
        assert.are.equal(1, #State.players.player1.hand, "the card stays in hand")
    end)

    it("still allows a PROACTIVE swift (any_time) and a channel", function()
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        State.players.player1.hand = { "Death Undone", "Twin Flames" }
        State.players.player1.echo = 10

        assert.is_true(Spells.can_play_spell("player1", "Death Undone").valid, "any_time is not a reaction window")
        assert.is_true(Spells.can_play_spell("player1", "Twin Flames").valid, "channels are unaffected")
    end)

    it("allows the reaction while its OWN window is open", function()
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        make_unit("e1", "player2")
        State.players.player1.hand = { "Ward of Valcaris" }
        State.players.player1.echo = 10

        local inside = nil
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                inside = Spells.can_play_spell("player1", "Ward of Valcaris")
                return nil -- decline; the probe above is the whole test
            end
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = "e1",
        }, function() end)

        assert.is_table(inside, "the window must have prompted at all")
        assert.is_true(inside.valid, "its own window is open, so the cast is legal: " .. tostring(inside.reason))
    end)

    it("refuses a reaction from a DIFFERENT window while one is open", function()
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        make_unit("e1", "player2")
        State.players.player1.hand = { "Ward of Valcaris", "Curse of Lethargy" }
        State.players.player1.echo = 10

        local other = nil
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                other = Spells.can_play_spell("player1", "Curse of Lethargy")
                return nil
            end
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = "e1",
        }, function() end)

        assert.is_table(other)
        assert.is_false(other.valid, "an open window does not unlock every reaction")
    end)

    it("closes the window again once it resolves", function()
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        make_unit("e1", "player2")
        State.players.player1.hand = { "Ward of Valcaris" }
        State.players.player1.echo = 10

        State._decision_auto_resolver = function()
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = "e1",
        }, function() end)

        assert.is_nil(SpellsSwift.open_reaction_window(), "the window must not stay open")
        assert.is_false(Spells.can_play_spell("player1", "Ward of Valcaris").valid)
    end)

    it("restores the OUTER window when a nested one closes", function()
        -- 🔴 SAVE/RESTORE, NOT SET/CLEAR. `_play_reactive_swift` opens a
        -- `spell_play` window against the reaction being played; if closing that
        -- inner window cleared the flag, Echo of Sarstan -- which asks
        -- can_play_spell from inside its own resolver, downstream of exactly
        -- that nested close -- would be told its own window had shut.
        local seen_inside = nil
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", { target_id = "nobody" }, function() end)
        -- The window above short-circuits (no such unit), so drive the nesting
        -- directly instead: an outer window that opens an inner one and probes
        -- after it closes.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        make_unit("e1", "player2")
        State.players.player1.hand = { "Ward of Valcaris" }
        State.players.player1.echo = 10

        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                return { card_name = "Ward of Valcaris" }
            end
            return nil
        end
        local original = SpellsSwift._swift_resolvers["prevent_damage"]
        SpellsSwift._swift_resolvers["prevent_damage"] = function(...)
            -- Runs AFTER the nested spell_play counter window has opened and
            -- closed, which is precisely where Echo of Sarstan asks.
            seen_inside = SpellsSwift.open_reaction_window()
            return original(...)
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = "e1",
        }, function() end)
        SpellsSwift._swift_resolvers["prevent_damage"] = original

        assert.are.equal(
            "damage_about_to_be_dealt",
            seen_inside,
            "the nested counter window must not report the outer one closed"
        )
        assert.is_nil(SpellsSwift.open_reaction_window(), "and everything unwinds cleanly")
    end)

    it("lets Echo of Sarstan cast the reaction-only swift it tutored", function()
        -- 🔴 THE CARD A BLANKET GATE BREAKS. Echo fires inside
        -- `damage_about_to_be_dealt`, searches the deck for a spell in THAT same
        -- window, and casts it free.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        make_unit("e1", "player2")
        State.players.player1.hand = { "Echo of Sarstan" }
        State.players.player1.deck = { "Ward of Valcaris" }
        State.players.player1.echo = 10

        -- 🔴 `echo_of_sarstan` IS THE DECISION TYPE ECHO RAISES, and the S32
        -- review measured that omitting it made this whole test vacuous: the
        -- auto-resolver returned nil, the search was DECLINED, the ward was never
        -- tutored, `can_play_spell` was never asked about it, and the only
        -- assertion — a grep for a string printed downstream of a SUCCESSFUL
        -- search — could not fail. Both Stage D window-holds could be deleted
        -- with this test green.
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                return { card_name = "Echo of Sarstan" }
            end
            if decision.type == "echo_of_sarstan" then
                return { card_name = "Ward of Valcaris" }
            end
            if decision.type == "action_select_spell_target" then
                return { target_id = caster }
            end
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = "e1",
        }, function() end)

        -- The tutored card really was searched out and really was cast.
        assert.are.equal(0, #State.players.player1.deck, "the ward left the deck")
        local in_discard = 0
        for _, c in ipairs(State.players.player1.discard) do
            if c == "Ward of Valcaris" then
                in_discard = in_discard + 1
            end
        end
        assert.are.equal(1, in_discard, "and it resolved, so it is in the discard")
        for _, msg in ipairs(said) do
            assert.falsy(
                type(msg) == "string" and msg:find("cannot be played right now", 1, true),
                "Echo's headline clause must not be refused by our own gate: " .. tostring(msg)
            )
        end
    end)

    -- S126: July 2026 FAQ p22, RETRIBUTION: "Q: Can I play Retribution before
    -- suffering damage? A: No." Retribution now answers `damage_suffered`
    -- (after the damage lands), so Echo of Sarstan -- "If an ally WOULD suffer
    -- damage", the damage_about_to_be_dealt window -- can no longer tutor it:
    -- its search keeps own-window reactions only.
    -- The context-threading property this example pinned now has no live card in
    -- that window (every other damage_about_to_be_dealt reaction reads its
    -- targets, never the context); s73_f1 C2 still pins Retribution's own read.
    it("S126: Echo of Sarstan's search no longer offers Retribution (not before the damage)", function()
        -- 🔴 THE COUNTEREXAMPLE THE REVIEW FOUND TO STAGE D's STATED GUARANTEE.
        -- Echo's nested cast goes through the PROACTIVE dispatch, which passed
        -- `trigger_context = nil` unconditionally — so a tutored **Retribution**
        -- (legal: same window, basic rank) charged 3 echo, revealed and moved the
        -- card, and did nothing at all, because `_swift_resolvers["retribution"]`
        -- reads `trigger_context` and NOTHING ELSE. A "charges and lies" card
        -- produced by the one door the gate deliberately leaves open.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        local enemy = make_unit("e1", "player2")
        State.players.player1.hand = { "Echo of Sarstan" }
        State.players.player1.deck = { "Retribution" }
        State.players.player1.echo = 10

        local seen_context = nil
        local original = SpellsSwift._swift_resolvers["retribution"]
        SpellsSwift._swift_resolvers["retribution"] = function(def, targets, pk, trigger_context, done)
            seen_context = trigger_context
            return original(def, targets, pk, trigger_context, done)
        end
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                return { card_name = "Echo of Sarstan" }
            end
            if decision.type == "echo_of_sarstan" then
                return { card_name = "Retribution" }
            end
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = enemy,
        }, function() end)
        SpellsSwift._swift_resolvers["retribution"] = original

        assert.is_nil(seen_context, "no Retribution resolved before the damage")
        assert.are.same({ "Retribution" }, State.players.player1.deck, "it stays in the deck")
    end)

    it("refuses a reaction whose open window belongs to the OTHER seat", function()
        -- 🔴 A window is ONE seat's chance to react. Matching the window NAME
        -- alone let the active player drag their own ward while the window was
        -- open at the defender's seat -- `Phases._action_spell` casts as
        -- `State.active_player`, which is not the responder.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        local defender = make_unit("d1", "player2")
        State.players.player1.hand = { "Ward of Valcaris" }
        State.players.player1.echo = 10
        State.players.player2.hand = {}

        local intruder = nil
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                intruder = Spells.can_play_spell("player1", "Ward of Valcaris")
                return nil
            end
            return nil
        end
        -- The window opens at player2 (the damaged unit's owner).
        State.players.player2.hand = { "Diehard" }
        State.players.player2.echo = 10
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = defender,
            amount = 3,
            source = "attack",
            source_unit_id = caster,
        }, function() end)

        assert.is_table(intruder, "the window must have prompted at all")
        assert.is_false(intruder.valid, "the other seat's window is not player1's to cast from")
        assert.truthy(intruder.reason:find("not yours", 1, true), intruder.reason)
    end)

    it("refuses the DRAG cleanly and sends the card home", function()
        -- The player-visible half. `Phases._action_spell` runs its own pre-cast
        -- legality gate before raising anything, so a dropped Curse of Lethargy
        -- must produce ONE message, fly the physical card back to hand, and
        -- return the seat to its action menu -- not a target picker for a cast
        -- that cannot happen, and not a card left lying on the battlefield.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        State.players.player1.hand = { "Curse of Lethargy" }
        State.players.player1.echo = 10

        local released = 0
        local real_release = Bridge.release_spell_drop
        Bridge.release_spell_drop = function()
            released = released + 1
            return real_release()
        end

        Phases._action_spell("player1", "Curse of Lethargy", nil)

        local refused = false
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find("Cannot cast Curse of Lethargy", 1, true) then
                refused = true
            end
        end
        assert.is_true(refused, "a silent refusal is indistinguishable from a broken engine")
        assert.are.equal(1, released, "the dragged card must be sent home exactly once")
        assert.are.equal(
            "action_choose_action",
            State.pending_decision and State.pending_decision.type,
            "and the seat gets its action menu back, not a picker"
        )
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(1, #State.players.player1.hand)
    end)

    it("refuses a reaction whose own timing FILTER rejects the open window's context", function()
        -- 🔴 CONFIRMED BY THE S32 ADJUDICATOR. The availability scan runs
        -- `def.timing.filter(context)` before offering a card; the gate did not.
        -- So a swift the scan would never have offered for THIS trigger was still
        -- castable proactively for as long as the window stayed open — the scan
        -- and the gate answering the same question differently, which is the
        -- shape this whole session exists to remove.
        --
        -- Retribution's filter is `ctx.source == "attack"`. A damage window whose
        -- source is anything else must not unlock it.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        make_unit("e1", "player2")
        State.players.player1.hand = { "Retribution" }
        State.players.player1.echo = 10

        local seen = {}
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                -- S126: Echo of Sarstan stands in for Retribution (whose window
                -- moved to damage_suffered, FAQ p22): same filter, same window.
                seen.check = Spells.can_play_spell("player1", "Echo of Sarstan")
                seen.offered = decision.context.available_swifts
                return nil
            end
            return nil
        end
        -- A SPELL-sourced damage window: Retribution's filter rejects it, so the
        -- scan will not offer it -- but something else must still open the window
        -- or there is nothing to test against. Echo of Sarstan shares the window
        -- and its filter rejects this source too, so use a bare probe instead:
        -- the window opens because the responder holds SOMETHING for it.
        State.players.player1.hand = { "Echo of Sarstan", "Ward of Valcaris" }
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "spell",
            source_unit_id = "e1",
        }, function() end)

        assert.is_table(seen.check, "the window must have prompted at all")
        assert.are.same({ "Ward of Valcaris" }, seen.offered, "the scan already refuses Echo of Sarstan here")
        assert.is_false(seen.check.valid, "and so must the gate -- one predicate, two places")
        assert.truthy(seen.check.reason:find("does not answer", 1, true), seen.check.reason)
    end)

    it("allows the same card when the filter DOES accept the trigger", function()
        -- The contrast that keeps the test above from passing vacuously.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        make_unit("e1", "player2")
        State.players.player1.hand = { "Retribution" }
        State.players.player1.echo = 10

        local seen = nil
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                seen = Spells.can_play_spell("player1", "Retribution")
                return nil
            end
            return nil
        end
        -- S126: Retribution's window is `damage_suffered` (FAQ p22).
        SpellsSwift.check_timing_window("damage_suffered", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = "e1",
        }, function() end)

        assert.is_table(seen)
        assert.is_true(seen.valid, tostring(seen.reason))
    end)

    it("refuses a Runefold replay of a reaction-only swift even while its window is open", function()
        -- 🔴 MAJOR, CONFIRMED BY THE ADJUDICATOR, and the comment it falsified was
        -- one this session wrote: Runefold's picker used a BLANKET exclusion while
        -- its rule gate inherited `can_play_spell`'s WINDOW-AWARE one, and the code
        -- claimed they could never disagree because "no reaction window is open at
        -- that moment". Measured otherwise: with a `damage_about_to_be_dealt`
        -- window open at the ACTIVE player (their own unit taking retaliation, a
        -- Death Throes splash) and `_runefold_available` set, the picker offered
        -- nothing while `can_play_runefold` returned TRUE and the cast went
        -- through -- echo spent, card banished.
        --
        -- Runefold replays a spell from your own DISCARD on your own turn. A
        -- reaction has nothing to react to there whatever else is open, so the
        -- rule half is a blanket refusal too, matching Spell Recall's resolver.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        State.current_activation._runefold_available = true
        State.players.player1.discard = { "Ward of Valcaris" }
        State.players.player1.echo = 30
        make_unit("e1", "player2")

        local seen_ok, seen_reason
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                seen_ok, seen_reason = Legacies.can_play_runefold("player1", "Ward of Valcaris")
                return nil
            end
            return nil
        end
        State.players.player1.hand = { "Diehard" }
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = "e1",
        }, function() end)

        assert.is_false(seen_ok, "the picker refuses it, so the rule must too")
        assert.is_string(seen_reason)
        assert.are.equal(
            0,
            #Legacies.get_runefold_spells("player1"),
            "and the two halves must be looking at the same rule"
        )
    end)

    it("keeps Runefold Acquisition from casting one out of the discard", function()
        -- The seat's half of this is Legacies.get_runefold_spells (S32 Stage A);
        -- this is the RULE's half, which `_can_free_cast` inherits by asking
        -- can_play_spell.
        local caster = make_unit("u1", "player1")
        Actions.begin_activation(caster)
        State.current_activation._runefold_available = true
        State.players.player1.discard = { "Ward of Valcaris" }
        State.players.player1.echo = 30

        local ok, reason = Legacies.can_play_runefold("player1", "Ward of Valcaris")
        assert.is_false(ok, "a reaction has nothing to react to on your own turn")
        assert.is_string(reason)
    end)
end)
