-- S32 Stage B: the `enemy_defeated` window converts, and Back for More ships.
--
-- WHAT IS UNDER TEST, IN THREE LAYERS.
--
-- 1. THE EMITTER. `Combat.process_defeat` fired `enemy_defeated` with a BARE
--    two-argument call, so check_timing_window's §52 guard short-circuited it
--    in every real game: the window has never once prompted at a table. The
--    conversion is the dual-armed shape combat.lua already uses for
--    `damage_about_to_be_dealt` -- a continuation when the caller passed one,
--    the EXACT two-argument call otherwise. `select("#", ...)` is the only way
--    to tell "two arguments" from "a third that happens to be nil", and that
--    distinction IS the no-regression contract for bare callers.
--
-- 2. THE DEF. Back for More gains a `card_name` slot over the caster's discard,
--    filtered to Fallen units and seekers -- the resolver's own predicate,
--    mirrored, so the picker cannot offer a card the resolver then rejects.
--
-- 3. 🔴 THE RELIC. The window fires BEFORE the relic return-to-deck and before
--    the attachment discard loop, and the card reads "the deployed unit equips
--    any relic the defeated unit had". Naively that means the relic ends up
--    BOTH on the new unit and at the bottom of the relic deck, with a husk on
--    the board for a relic nobody dropped -- a relic conjured from nothing,
--    claimable a second time. Ruled by the session owner 2026-08-17: a relic
--    that is TAKEN was never DROPPED, so §11's Losing Relics sequence does not
--    run at all -- no husk, no deck return, no -10, and the relic's echo cost
--    is not part of the killer's mastery award either.
--
-- ⚠️ AND THE FAILURE PATH IS TESTED, because this is the S31 Call-to-Arms shape
-- exactly: an `equip_attachment` whose failure return is discarded DESTROYS the
-- card. If the new bearer cannot hold the relic (Clumsy, no free slot), nothing
-- moves and the ordinary defeat sequence runs -- husk, deck, penalty.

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

describe("S32 the enemy_defeated window and Back for More", function()
    local said
    local ui_calls
    ---Husks spawned during the test: {position, relic_name}.
    local husks
    ---Relic GUIDs handed to Bridge.return_relic_to_deck.
    local returned_relics
    ---{relic_card_guid, unit_id} pairs handed to Bridge.attach_relic_to_unit.
    local docked

    ---A COSTED relic. Every shipped relic carries `echo_cost = nil`, so the
    ---mastery half of the ruling ("the killer's award excludes the relic they
    ---took") is unobservable against any of them -- 0 either way. A synthetic
    ---relic with a real cost is what lets that assertion go red at all. Named so
    ---nothing else in the engine keys off it.
    local RELIC = "S32 Test Relic"
    ---A real, COSTED, non-Fallen unit for the victim, so the killer's mastery
    ---award has a known base to measure the relic against.
    local VICTIM_CARD = "Knight of Astaris"

    ---A Fallen basic unit that really exists in CARD_DB.
    local FALLEN = "Dead-at-Arms"
    local FALLEN2 = "Umberland Shade"
    ---A unit with no Fallen subtype.
    local NOT_FALLEN = "Rageborn Brute"

    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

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

    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    local function assert_pending(expected_type, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(expected_type, State.pending_decision.type, msg)
    end

    local function option_values()
        local d = State.pending_decision
        local out = {}
        for _, opt in ipairs((d and d.context and d.context.options) or {}) do
            table.insert(out, type(opt) == "table" and opt.value or opt)
        end
        return out
    end

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---Every unit on the board whose card is `card_name`.
    local function units_named(card_name)
        local out = {}
        for uid, u in pairs(State.units) do
            if u.card_name == card_name then
                table.insert(out, uid)
            end
        end
        return out
    end

    ---Record every call to SpellsSwift.check_timing_window INCLUDING its
    ---argument count, and still run the real function.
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
        ui_calls = {}
        husks = {}
        returned_relics = {}
        docked = {}

        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        Endgame.spawn_husk = function(position, relic_name)
            table.insert(husks, { position = position, relic_name = relic_name })
            if relic_name then
                table.insert(State.relic_deck, relic_name)
            end
            return "husk_" .. tostring(#husks)
        end
        Bridge.return_relic_to_deck = function(guid)
            table.insert(returned_relics, guid)
            return true
        end
        Bridge.attach_relic_to_unit = function(guid, unit_id)
            table.insert(docked, { guid = guid, unit_id = unit_id })
            return true
        end
        Bridge.return_standee_to_origin = function()
            return true
        end
        Bridge.move_card_to_discard = function()
            return true
        end
        Bridge.move_card_to_seeker_zone = function()
            return true
        end
        Bridge.move_attachment_card_to_discard = function()
            return true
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
    -- 1. The emitter
    -- =====================================================================

    describe("the enemy_defeated emitter", function()
        it("keeps the EXACT two-argument call for a bare caller", function()
            local victim = make_unit("v1", "player1", { health = 1 })
            make_unit("k1", "player2")
            local calls, restore = spy_window()
            Combat.process_defeat(victim, "k1")
            restore()

            local seen = calls_for(calls, "enemy_defeated")
            assert.are.equal(1, #seen, "the window must still fire for a bare caller")
            assert.are.equal(2, seen[1].argc, "a bare caller passes TWO arguments, not a nil third")
            assert.is_nil(State.units[victim], "and the defeat completes synchronously")
        end)

        it("passes a continuation when the caller supplied on_complete", function()
            local victim = make_unit("v1", "player1", { health = 1 })
            make_unit("k1", "player2")
            local calls, restore = spy_window()
            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)
            restore()

            local seen = calls_for(calls, "enemy_defeated")
            assert.are.equal(1, #seen)
            assert.are.equal(3, seen[1].argc)
            assert.is_function(seen[1].on_done)
            assert.are.equal(1, done, "and the caller's tail still runs exactly once")
        end)

        it("carries the dead unit's id, card, owner, position, killer and attachments", function()
            local victim =
                make_unit("v1", "player1", { health = 1, card_name = "Shieldbearer", position = { 7, 1, 8 } })
            make_unit("k1", "player2")
            EffectRegistry.equip_attachment(victim, "Scout's Boots")
            local calls, restore = spy_window()
            Combat.process_defeat(victim, "k1", function() end)
            restore()

            local ctx = calls_for(calls, "enemy_defeated")[1].context
            assert.are.equal("v1", ctx.unit_id)
            assert.are.equal("Shieldbearer", ctx.card_name)
            assert.are.equal("player1", ctx.owner)
            assert.are.equal("k1", ctx.killer_id)
            assert.are.same({ 7, 1, 8 }, ctx.position)
            assert.are.same({ "Scout's Boots" }, ctx.attachments)
        end)

        it("SUSPENDS the rest of the defeat while the prompt is open", function()
            -- The whole point of the conversion. Before it, everything below the
            -- emitter ran one statement later, so a reaction that opened a picker
            -- was choosing a redeploy position for a unit already removed.
            local victim = make_unit("v1", "player1", { health = 1, card_name = FALLEN })
            make_unit("k1", "player2")
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { FALLEN }
            State.players.player2.echo = 10
            State.players.player2.mastery = 0

            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)

            assert_pending("swift_reaction", "the responder must be asked")
            assert.is_not_nil(State.units[victim], "the dying unit is still on the board across the prompt")
            assert.are.equal(0, count_in(State.players.player1.discard, FALLEN), "its card has not moved yet")
            assert.are.equal(0, State.players.player2.mastery, "no mastery has been awarded yet")
            assert.are.equal(0, done, "and the caller's tail has NOT run")

            answer(nil) -- Pass
            assert.is_nil(State.units[victim], "declining lets the defeat finish")
            assert.are.equal(1, count_in(State.players.player1.discard, FALLEN))
            assert.are.equal(1, done, "the tail runs exactly once")
        end)
    end)

    -- =====================================================================
    -- 2. The prompt arm
    -- =====================================================================

    describe("the swift_reaction headline", function()
        local function last_prompt_text()
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == "enginePromptText" and c.attr == "text" then
                    found = c.val
                end
            end
            return found
        end

        it("names the defeated unit and its killer, never the raw window id", function()
            make_unit("v1", "player1", { card_name = "Shieldbearer" })
            make_unit("k1", "player2", { card_name = "Rageborn Brute" })
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { FALLEN }
            State.players.player2.echo = 10

            SpellsSwift.check_timing_window("enemy_defeated", {
                unit_id = "v1",
                card_name = "Shieldbearer",
                owner = "player1",
                position = { 3, 1, 4 },
                killer_id = "k1",
                attachments = {},
            }, function() end)
            UI_Decision.show(State.pending_decision)

            local text = last_prompt_text()
            assert.is_string(text)
            assert.truthy(text:find("Shieldbearer", 1, true), "the defeated unit must be named: " .. text)
            assert.truthy(text:find("Rageborn Brute", 1, true), "its killer must be named: " .. text)
            assert.falsy(text:find("enemy_defeated", 1, true), "the raw window id must not reach the seat: " .. text)
        end)

        it("degrades to the dead unit's card name when the killer is gone", function()
            -- An environmental death, or a killer that died in the same
            -- exchange: _unit_label returns nil and the clause has to drop.
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { FALLEN }
            State.players.player2.echo = 10

            SpellsSwift.check_timing_window("enemy_defeated", {
                unit_id = "v1",
                card_name = "Shieldbearer",
                owner = "player1",
                position = { 3, 1, 4 },
                killer_id = nil,
                attachments = {},
            }, function() end)
            UI_Decision.show(State.pending_decision)

            local text = last_prompt_text()
            assert.is_string(text)
            assert.truthy(text:find("Shieldbearer", 1, true), "the victim survives the degrade: " .. text)
            assert.falsy(text:find("enemy_defeated", 1, true), text)
        end)
    end)

    -- =====================================================================
    -- 3. The def and the picker
    -- =====================================================================

    describe("Back for More's card_name slot", function()
        ---An enemy of player2 about to die, with Back for More in player2's hand.
        ---@param opts? table {discard?: string[], echo?: number}
        local function seed(opts)
            opts = opts or {}
            local victim =
                make_unit("v1", "player1", { health = 1, card_name = "Shieldbearer", position = { 6, 1, 9 } })
            make_unit("k1", "player2")
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = opts.discard or { FALLEN }
            State.players.player2.echo = opts.echo or 10
            return victim
        end

        it("offers only Fallen units and seekers from the responder's own discard", function()
            seed({ discard = { FALLEN, NOT_FALLEN, "Twin Flames", FALLEN2, FALLEN } })
            State.players.player1.discard = { FALLEN2 }

            Combat.process_defeat("v1", "k1", function() end)
            answer({ card_name = "Back for More" })

            assert_pending("action_select_spell_slot_card_name", "the slot must be walked")
            assert.are.equal("player2", State.pending_decision.player_key, "the RESPONDER answers, not the caster")
            local offered = option_values()
            table.sort(offered)
            assert.are.same({ FALLEN, FALLEN2 }, offered, "Fallen units only, de-duplicated, from player2's discard")
        end)

        it("deploys the named unit at the defeated enemy's position and charges echo once", function()
            local victim = seed()
            State.players.player2.echo = 10

            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })

            assert.is_nil(State.pending_decision, "nothing left to ask")
            local deployed = units_named(FALLEN)
            assert.are.equal(1, #deployed, "exactly one Fallen unit came back")
            local new_unit = State.units[deployed[1]]
            assert.are.equal("player2", new_unit.owner)
            assert.are.same({ 6, 1, 9 }, { new_unit.position[1], new_unit.position[2], new_unit.position[3] })
            assert.are.equal(0, count_in(State.players.player2.discard, FALLEN), "the card left the discard")
            assert.are.equal(1, count_in(State.players.player2.discard, "Back for More"), "the swift was discarded")
            assert.are.equal(0, count_in(State.players.player2.hand, "Back for More"))
            -- S126: + the unit's own 3 echo (July 2026 FAQ p16, BACK FOR MORE: "Q:
            -- Do I still have to spend echo to play the unit? A: Yes.").
            assert.are.equal(10 - 2 - CARD_DB[FALLEN].echo_cost, State.players.player2.echo, "2 echo, charged once")
            assert.are.equal(1, done)
            assert.is_nil(State.units[victim], "and the defeat completed")
        end)

        it("does not raise a picker when nothing in the discard qualifies", function()
            -- The scan must not offer the card at all: a reaction with no legal
            -- answer is an echo trap. (Stage C's liveness rule, exercised here
            -- through the shipped card rather than a probe.)
            seed({ discard = { NOT_FALLEN, "Twin Flames" } })
            local done = 0
            Combat.process_defeat("v1", "k1", function()
                done = done + 1
            end)

            assert.is_nil(State.pending_decision, "no legal Fallen card, so no offer")
            assert.are.equal(10, State.players.player2.echo)
            assert.are.equal(1, count_in(State.players.player2.hand, "Back for More"))
            assert.are.equal(1, done)
        end)

        it("Cancel on the picker costs nothing and lets the defeat finish", function()
            local victim = seed()
            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)
            answer({ card_name = "Back for More" })
            assert_pending("action_select_spell_slot_card_name")
            answer("cancel")

            assert.are.equal(10, State.players.player2.echo, "no echo spent on a cancelled pick")
            assert.are.equal(1, count_in(State.players.player2.hand, "Back for More"), "the card stays in hand")
            assert.are.equal(1, count_in(State.players.player2.discard, FALLEN), "the Fallen card stays in the discard")
            assert.are.equal(0, #units_named(FALLEN))
            assert.is_nil(State.units[victim], "the defeat still completes")
            assert.are.equal(1, done)
        end)
    end)

    -- =====================================================================
    -- 3b. The latches and the throw recovery (S32 review round)
    -- =====================================================================

    describe("the defeat cannot be lost", function()
        local function seed()
            local victim = make_unit("v1", "player1", { health = 1, card_name = "Shieldbearer" })
            make_unit("k1", "player2")
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { FALLEN }
            State.players.player2.echo = 10
            State.players.player2.mastery = 0
            return victim
        end

        it("runs the rest of the defeat EXACTLY ONCE when the window's continuation fires twice", function()
            -- 🔴 `after_window_ran` had no regression cover at all: the review
            -- replaced its guard body with a no-op and the whole suite stayed
            -- green. Without it a second delivery re-runs every non-idempotent
            -- statement in `_after_defeat_window` -- mastery twice, the card in
            -- the discard twice, a second husk, the owner charged -10 twice, the
            -- standee returned twice. The S19 hazard, exactly.
            --
            -- It is NOT redundant with `finalized`: that one guards RE-ENTRY into
            -- `_finalize_defeat` from the continuation drain, this one guards a
            -- double `deliver` out of check_timing_window.
            local victim = seed()
            State.players.player2.hand = {} -- no reaction: keep the path simple
            local original = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(window, ctx, on_done)
                local r = original(window, ctx, on_done)
                if window == "enemy_defeated" and on_done then
                    on_done({ responded = false }) -- the drain re-advancing
                end
                return r
            end
            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)
            SpellsSwift.check_timing_window = original

            assert.are.equal(1, count_in(State.players.player1.discard, "Shieldbearer"), "one card, one discard")
            assert.are.equal(1, done, "and one tail")
        end)

        it("opens the reaction window ONCE when a defeat continuation throws after resuming", function()
            -- 🔴 The `finalized` latch, measured for what it UNIQUELY buys rather
            -- than for what its comment claims. `_drain` pcalls each
            -- on_unit_defeated continuation, and a continuation that RESUMES the
            -- chain and THEN throws makes the drain advance twice — the S19
            -- hazard in its original shape.
            --
            -- ⚠️ FOR THE REST OF THE DEFEAT, `after_window_ran` ALREADY CATCHES
            -- IT: mutation testing showed that deleting `finalized` alone leaves
            -- mastery, the discard and the caller's tail all correct, because the
            -- second pass reaches `_after_defeat_window` and that latch turns it
            -- away. What `finalized` uniquely prevents is a second RAISE of the
            -- window itself, which sits above that latch — and a swift_reaction
            -- raised over a swift_reaction is a clobbered prompt whose caller is
            -- never chained back (state.lua's displacement branch rescues only
            -- `_queued` entries). So this is the assertion, and the previous one
            -- would have been theatre.
            local victim = seed()
            local raises = 0
            State._on_pending_decision = function(d)
                if d.type == "swift_reaction" then
                    raises = raises + 1
                end
            end
            Events.on("on_unit_defeated", function(payload)
                if payload.continuations then
                    table.insert(payload.continuations, function(resume)
                        resume()
                        error("a Death Throes handler that resumes and then throws")
                    end)
                end
            end, { source_id = "s32_drain_probe" })

            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)
            Events.off("s32_drain_probe")
            State._on_pending_decision = nil

            assert.are.equal(1, raises, "one defeat, one reaction window")
            assert_pending("swift_reaction")
            answer(nil)
            assert.are.equal(1, count_in(State.players.player1.discard, "Shieldbearer"), "one card, one discard")
            assert.are.equal(1, done, "and one tail")
        end)

        it("releases the caller when the reaction THROWS mid-resolution", function()
            -- 🔴 BLOCKER, found by the review. This callback runs inside
            -- State.resolve_decision, which pcalls it and re-advances NOTHING --
            -- so a throw anywhere in the reaction's own resolution used to end the
            -- defeat permanently. The throwing surface is wide and unguarded:
            -- Spells._deploy_unit fires on_unit_deployed through Events.fire
            -- (which does not pcall its handlers), equip_attachment invokes
            -- Legacies._handlers bare, and Bridge.attach_relic_to_unit touches
            -- live TTS userdata where a CLR NRE bypasses pcall.
            local victim = seed()
            local original = Spells._deploy_unit
            Spells._deploy_unit = function()
                error("simulated throw inside the reaction")
            end
            local done = 0
            Combat.process_defeat(victim, "k1", function()
                done = done + 1
            end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })
            Spells._deploy_unit = original

            assert.are.equal(1, done, "the interrupted action MUST continue")
            assert.is_nil(State.units[victim], "and the defeat must finish")
            assert.are.equal(1, count_in(State.players.player1.discard, "Shieldbearer"))
            assert.is_true(said_anything_about("failed mid-resolution"), "and the seat is told, not left guessing")
        end)
    end)

    -- =====================================================================
    -- 4. The relic
    -- =====================================================================

    describe("the defeated carrier's relic", function()
        ---A relic-carrying enemy of player2 about to die.
        local function seed_carrier(opts)
            opts = opts or {}
            CARD_DB[RELIC] = { name = RELIC, card_type = "relic", echo_cost = 4 }
            local victim = make_unit("v1", "player1", { health = 1, card_name = VICTIM_CARD, position = { 6, 1, 9 } })
            make_unit("k1", "player2")
            assert.is_true(EffectRegistry.equip_attachment(victim, RELIC, "relic_guid_1"))
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = opts.discard or { FALLEN }
            State.players.player2.echo = 10
            State.players.player1.mastery = 50
            State.players.player2.mastery = 0
            return victim
        end

        it("moves to the deployed unit and NOT to the relic deck", function()
            local victim = seed_carrier()
            Combat.process_defeat(victim, "k1", function() end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })

            local deployed = units_named(FALLEN)
            assert.are.equal(1, #deployed)
            assert.are.same({ RELIC }, State.units[deployed[1]].attachments, "the new bearer holds it")
            assert.are.equal(0, count_in(State.relic_deck, RELIC), "and it is NOT also in the relic deck")
            assert.are.equal(0, #husks, "a relic that was taken was never dropped, so no husk")
            assert.are.equal(0, #returned_relics, "and nothing was sent back to the deck")
        end)

        it("carries the physical card across and docks it under the new unit", function()
            local victim = seed_carrier()
            Combat.process_defeat(victim, "k1", function() end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })

            local deployed = units_named(FALLEN)[1]
            assert.are.equal(
                "relic_guid_1",
                EffectRegistry.attachment_guid(State.units[deployed], 1),
                "the binding moved with the name -- an unbound relic is a card nothing can ever move"
            )
            assert.are.equal(1, #docked, "and the card was physically slid under the new unit")
            assert.are.equal("relic_guid_1", docked[1].guid)
            assert.are.equal(deployed, docked[1].unit_id)
        end)

        it("suppresses the whole Losing Relics sequence, mastery included", function()
            local victim = seed_carrier()
            Combat.process_defeat(victim, "k1", function() end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })

            assert.are.equal(50, State.players.player1.mastery, "the owner keeps their 10: nothing was dropped")
            -- The victim's own echo cost only. The relic left `unit.attachments`
            -- inside the window, which is upstream of the award loop, so its 4
            -- is not part of it. The decline test below measures 5 + 4 = 9 on
            -- the same fixture, so this cannot pass by the two being equal.
            assert.are.equal(5, CARD_DB[VICTIM_CARD].echo_cost, "fixture drift guard")
            -- S126: + the relic-claim 10 (July 2026 FAQ p16, BACK FOR MORE: "Q:
            -- Does equipping a relic with this spell grant mastery? A: Yes.").
            assert.are.equal(
                5 + Config.RELIC_CLAIM_MASTERY_BONUS,
                State.players.player2.mastery,
                "the killer's award excludes the relic they took; the equip pays the claim"
            )
        end)

        it("runs the ORDINARY sequence when the reaction is declined", function()
            local victim = seed_carrier()
            Combat.process_defeat(victim, "k1", function() end)
            answer(nil) -- Pass

            assert.are.equal(1, #husks, "an undisturbed carrier defeat still places a husk")
            assert.are.same({ "relic_guid_1" }, returned_relics)
            assert.are.equal(40, State.players.player1.mastery, "and still costs the owner 10")
            -- S121: July 2026 RB p16 "the opponent gains mastery equal to the defeated unit's cost" -- no attachment
            -- term
            assert.are.equal(
                5,
                State.players.player2.mastery,
                "S121: the killer's award is the unit's cost only, relic or not -- the old contrast "
                    .. "that keeps the suppressed-award assertion above from passing vacuously"
            )
        end)

        it("leaves the relic alone when the new bearer CANNOT take it", function()
            -- 🔴 THE CALL-TO-ARMS SHAPE. `equip_attachment` returns false when
            -- the bearer is Clumsy or has no slot; a caller that discards that
            -- return has taken the relic off the dying unit and given it to
            -- nobody, and _after_defeat_window will no longer send it anywhere
            -- either. The card is then GONE.
            local victim = seed_carrier()
            local original_equip = EffectRegistry.equip_attachment
            EffectRegistry.equip_attachment = function(unit_id, name, guid)
                if name == RELIC and unit_id ~= victim then
                    return false, "no free slot"
                end
                return original_equip(unit_id, name, guid)
            end
            Combat.process_defeat(victim, "k1", function() end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })
            EffectRegistry.equip_attachment = original_equip

            local deployed = units_named(FALLEN)
            assert.are.equal(1, #deployed, "the redeploy still happened")
            assert.are.equal(0, #(State.units[deployed[1]].attachments or {}), "the new unit holds nothing")
            assert.are.equal(1, #husks, "so the ordinary sequence ran instead")
            assert.are.same({ "relic_guid_1" }, returned_relics)
            assert.is_true(said_anything_about(RELIC), "and the seat is told why the relic did not move")
        end)

        it("does NOT re-equip the relic on the window's chain re-check", function()
            -- 🔴 BLOCKER, found by the S32 review round. `check_timing_window`
            -- re-checks the SAME window after a reaction resolves, with the SAME
            -- `context` -- and `trigger_context.attachments` is the array
            -- `unit.attachments` pointed at when the window opened.
            -- `EffectRegistry.unequip_attachment` REPLACES that array rather than
            -- mutating it, so the stale list still names a relic that has already
            -- left. A second Back for More then found `live_index == nil`, fell
            -- back to `unit.relic_card_guid` (which nothing clears), equipped the
            -- relic onto a SECOND unit, and skipped the unequip because only the
            -- unequip was guarded on the index. Two units holding one relic, one
            -- physical card docked twice, and `Endgame.check_win_conditions`
            -- counting 2 relics where 1 exists -- which decides who WINS.
            local victim = seed_carrier({ discard = { FALLEN, FALLEN2 } })
            -- Two copies of an elite card is a legal deck (game_rules.md).
            State.players.player2.hand = { "Back for More", "Back for More" }
            State.players.player2.echo = 12
            State.units[victim].relic_card_guid = "relic_guid_1"

            Combat.process_defeat(victim, "k1", function() end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })
            -- The chain re-check re-offers the second copy.
            if State.pending_decision and State.pending_decision.type == "swift_reaction" then
                answer({ card_name = "Back for More" })
                answer({ card_name = FALLEN2 })
            end

            local holders = {}
            for uid, u in pairs(State.units) do
                for _, att in ipairs(u.attachments or {}) do
                    if att == RELIC then
                        table.insert(holders, uid)
                    end
                end
            end
            assert.are.equal(1, #holders, "exactly one unit may hold the relic, whatever the chain does")
            assert.are.equal(0, count_in(State.relic_deck, RELIC), "and it is still not in the deck")
            assert.are.equal(1, #docked, "one relic, one physical card, one dock")
        end)

        it("says so loudly when the transferred relic has no card GUID", function()
            -- 🔴 MAJOR, found by the S32 review. Switching off the defeat's relic
            -- branch also switched off the only place that warned about an
            -- UNBOUND relic. `_after_defeat_window` prints a loud "return it to
            -- the deck by hand" for exactly that case; with the transfer taken it
            -- no longer runs, so the physical card would sit on a dead unit's
            -- dock for the rest of the game in silence. Reachable: the Everkeep
            -- Reliquary swap leaves both bindings absent when the display card's
            -- GUID was never discovered, plus every pre-S27 relic.
            CARD_DB[RELIC] = { name = RELIC, card_type = "relic", echo_cost = 4 }
            local victim = make_unit("v1", "player1", { health = 1, card_name = VICTIM_CARD, position = { 6, 1, 9 } })
            make_unit("k1", "player2")
            assert.is_true(EffectRegistry.equip_attachment(victim, RELIC)) -- TWO-arg: unbound
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { FALLEN }
            State.players.player2.echo = 10

            Combat.process_defeat(victim, "k1", function() end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })

            local deployed = units_named(FALLEN)[1]
            assert.are.same({ RELIC }, State.units[deployed].attachments, "the engine still moves it")
            assert.are.equal(0, #docked, "but there is no card to dock")
            assert.is_true(
                said_anything_about("no card GUID"),
                "and a silent strand is worse than the diagnosed one it replaced: " .. table.concat(said, " | ")
            )
        end)

        it("does not touch a NON-relic attachment", function()
            local victim = make_unit("v1", "player1", { health = 1, card_name = "Shieldbearer" })
            make_unit("k1", "player2")
            EffectRegistry.equip_attachment(victim, "Scout's Boots", "item_guid_1")
            State.players.player2.hand = { "Back for More" }
            State.players.player2.discard = { FALLEN }
            State.players.player2.echo = 10

            Combat.process_defeat(victim, "k1", function() end)
            answer({ card_name = "Back for More" })
            answer({ card_name = FALLEN })

            local deployed = units_named(FALLEN)[1]
            assert.are.equal(0, #(State.units[deployed].attachments or {}), "only relics transfer")
            assert.are.equal(
                1,
                count_in(State.players.player1.discard, "Scout's Boots"),
                "the item still goes to its owner's discard"
            )
        end)
    end)
end)
