-- Integration tests: end-to-end game flows exercising the full engine.
-- Loads ALL modules in build order.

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
require("hud_compat")
require("bridge")
require("ui")
require("test_harness")
-- main.lua last, matching lua/_build_order.txt. It is required (not optional)
-- because the s21ui.* / s24ui.* harness scenarios drive the REAL in-game UI
-- globals it defines (onObjectDrop, onUnitActivateClick, onDecisionBtn1, ...).
-- Without it those scenarios throw "attempt to call a nil value" the moment
-- the TestRunner legacy-registration guard tests below actually check whether
-- the scenario they named ran. main.lua has no load-time side effects: every
-- top-level statement is a function or local table definition.
require("main")

-- =========================================================
-- Helpers
-- =========================================================

-- Known card constants (verified in bidding_spec)
local COST_1 = "Amulet of Vigor" -- echo_cost = 1
local COST_3 = "Adrenaline Rush" -- echo_cost = 3
local COST_25 = "Andravon" -- echo_cost = 25

---Relic names in CARD_DB, sorted. pairs() order changes from run to run, and
---this spec used to take whichever relic came first: a carrier whose relic
---raises a prompt inside the attack (Everkeep Reliquary, 1 relic of 15) then
---failed "relic claim flow" about one run in fifteen (found in S140).
---@return string[]
local function sorted_relic_names()
    local names = {}
    for name, data in pairs(CARD_DB or {}) do
        if data.card_type == "relic" then
            table.insert(names, name)
        end
    end
    table.sort(names)
    return names
end

---Find a relic name from CARD_DB (the first by name).
---@return string|nil
local function find_relic_name()
    return sorted_relic_names()[1]
end

---Find N distinct relic names from CARD_DB (the first N by name).
---@param n number
---@return string[]
local function find_relic_names(n)
    local names = {}
    for i, name in ipairs(sorted_relic_names()) do
        if i > n then
            break
        end
        table.insert(names, name)
    end
    return names
end

---Fill a player's deck with filler cards.
---@param player_key string
---@param count number
local function fill_deck(player_key, count)
    for _ = 1, count do
        table.insert(State.players[player_key].deck, COST_1)
    end
end

---Set a player's hand to specific cards.
---@param player_key string
---@param cards string[]
local function set_hand(player_key, cards)
    State.players[player_key].hand = {}
    for _, c in ipairs(cards) do
        table.insert(State.players[player_key].hand, c)
    end
end

---Reset all modules with reset() functions.
local function reset_all()
    State.init()
    Events.reset()
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    if Spells and Spells.reset then
        Spells.reset()
    end
    if SpellsSwift and SpellsSwift.reset then
        SpellsSwift.reset()
    end
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

---Standard decision resolver for full game flows.
---Handles mulligan, setup bid, zone choice, initiative bid, end phase claims.
---@param opts? table {mulligan="keep"|"mulligan", initiative_bid="pass"|string}
---@return function resolver
local function make_game_resolver(opts)
    opts = opts or {}
    return function(d)
        if d.type == "mulligan" then
            return opts.mulligan or "keep"
        elseif d.type == "setup_bid" then
            if d.player_key == "player1" then
                return COST_1
            else
                return COST_3
            end
        elseif d.type == "setup_bid_choice" then
            return "initiative"
        elseif d.type == "deployment_zone_choice" then
            return 1
        elseif d.type == "initiative_bid_challenger" then
            return opts.initiative_bid or "pass"
        elseif d.type == "initiative_bid_holder" then
            return opts.initiative_holder_bid or "forfeit"
        elseif d.type == "end_phase_claim_order" then
            return State.initiative
        elseif d.type == "relic_claim" then
            return { pass = true }
        end
    end
end

-- =========================================================
-- Integration Tests
-- =========================================================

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

describe("Integration", function()
    before_each(function()
        reset_all()
    end)

    -- =========================================================
    -- Test 1: Full game to mastery win
    -- =========================================================

    it("full game: setup through mastery win", function()
        -- Fill decks (player2 with COST_3 so bid resolver can find it)
        fill_deck("player1", 30)
        for _ = 1, 30 do
            table.insert(State.players.player2.deck, COST_3)
        end

        State._decision_auto_resolver = make_game_resolver()

        -- Start game: mulligan → setup bid → deploy phase
        Phases.start_game()
        assert.are.equal("deploy", State.current_phase)
        assert.are.equal(1, State.round)

        -- Both players have hands (7 drawn - 1 bid = 6 each)
        assert.are.equal(6, #State.players.player1.hand)
        assert.are.equal(6, #State.players.player2.hand)

        -- Player2 won setup bid (COST_3 > COST_1) and chose initiative
        assert.are.equal("player2", State.initiative)

        -- Advance to action phase
        Phases.advance()
        assert.are.equal("action", State.current_phase)

        -- Place units for combat (initiative player2 activates first)
        local u1 = State.add_test_unit({
            unit_id = "attacker",
            owner = "player2",
            card_name = COST_1,
            position = { 0, 1, 0 },
            stats = { acc = 20, def = 5, spd = 5, rng = 1, pow = "5/2", hp = 10 },
            health = 10,
        })
        local u2 = State.add_test_unit({
            unit_id = "defender",
            owner = "player1",
            card_name = COST_1,
            position = { 0.5, 1, 0 },
            stats = { acc = 10, def = 5, spd = 5, rng = 1, pow = "3/1", hp = 3 },
            health = 3,
        })
        Engagement.update()

        -- Set mastery near threshold
        State.players.player2.mastery = 38

        -- Force die roll to always hit (crit)
        Combat._die_override = 20
        Combat._die_override_persist = true

        -- Activate and attack
        local act_result = Actions.begin_activation(u1)
        assert.is_true(act_result.valid)

        local attack_done = false
        Actions.perform_attack(u1, u2, "melee", function(result)
            attack_done = true
            assert.is_true(result.valid)
        end)
        assert.is_true(attack_done)

        -- Defender should be defeated (3 HP, hit for 5+)
        assert.is_nil(State.units[u2])

        -- Mastery gained: 38 + echo_cost of defender (1) = 39
        -- Check that mastery increased (player2 gets mastery for defeating player1's unit)
        assert.is_true(State.players.player2.mastery > 38)

        -- End activation
        Actions.end_activation()

        -- Mark both players as done
        State.activation_order.player1_done = true
        State.activation_order.player2_done = true

        -- Push mastery above 40 so end phase triggers win
        State.players.player2.mastery = 42

        -- Advance to end phase — process_end_phase auto-checks win conditions
        Phases.advance()
        assert.are.equal("game_over", State.current_phase)
        assert.is_not_nil(State.game_result)
        assert.are.equal("player2", State.game_result.winner)
        assert.are.equal("mastery", State.game_result.reason)
    end)

    -- =========================================================
    -- Test 2: Relic claim flow end-to-end
    -- =========================================================

    it("relic claim flow: defeat carrier, husk spawns, claim in end phase", function()
        local relic_name = find_relic_name()
        if not relic_name then
            pending("no relic found in CARD_DB")
            return
        end

        State.current_phase = "action"
        State.round = 1
        State.initiative = "player1"
        State.activation_order = {
            last_player = nil,
            player1_done = false,
            player2_done = false,
        }

        -- Relic display with available relics
        local relics = find_relic_names(4)
        State.relic_display = {}
        for i = 1, math.min(#relics, 4) do
            table.insert(State.relic_display, relics[i])
        end
        State.relic_deck = {}

        -- Place attacker and relic-carrier defender
        local u1 = State.add_test_unit({
            unit_id = "killer",
            owner = "player1",
            card_name = COST_1,
            position = { 0, 1, 0 },
            stats = { acc = 20, def = 5, spd = 5, rng = 1, pow = "10/5", hp = 10 },
            health = 10,
        })
        State.add_test_unit({
            unit_id = "carrier",
            owner = "player2",
            card_name = COST_1,
            position = { 0.5, 1, 0 },
            stats = { acc = 10, def = 5, spd = 5, rng = 1, pow = "3/1", hp = 2 },
            health = 2,
            attachments = { relic_name },
        })
        Engagement.update()

        State.players.player2.mastery = 10

        -- Force crit hit
        Combat._die_override = 20
        Combat._die_override_persist = true

        -- Activate and attack
        Actions.begin_activation(u1)
        local attack_done = false
        Actions.perform_attack(u1, "carrier", "melee", function(result)
            attack_done = true
            assert.is_true(result.valid)
        end)
        assert.is_true(attack_done)

        -- Carrier should be defeated → husk should spawn
        assert.is_nil(State.units["carrier"])

        -- Verify husk was spawned
        local husk_ids = Endgame.get_active_husks()
        assert.is_true(#husk_ids > 0, "at least one husk should exist")

        -- Relic should be at bottom of relic deck
        assert.is_true(#State.relic_deck > 0, "relic returned to deck")
        assert.are.equal(relic_name, State.relic_deck[#State.relic_deck])

        -- Carrier owner lost mastery penalty
        assert.are.equal(0, State.players.player2.mastery)

        -- End activation, advance to end phase
        Actions.end_activation()
        State.activation_order.player1_done = true
        State.activation_order.player2_done = true

        -- Set mastery before claim
        local pre_claim_mastery = State.players.player1.mastery

        -- Set up decision resolver for end phase claiming
        local claim_relic = State.relic_display[1] or relics[1]
        State._decision_auto_resolver = function(d)
            if d.type == "end_phase_claim_order" then
                return "player1"
            elseif d.type == "relic_claim" then
                if d.player_key == "player1" and d.context and d.context.claimable and #d.context.claimable > 0 then
                    return {
                        unit_id = d.context.claimable[1].unit_id,
                        husk_id = d.context.claimable[1].husk_id,
                        source = { type = "display", relic_name = claim_relic },
                    }
                end
                return { pass = true }
            end
        end

        -- Process end phase
        Endgame.process_end_phase()

        -- After claiming, mastery should increase by RELIC_CLAIM_MASTERY_BONUS
        assert.are.equal(pre_claim_mastery + Config.RELIC_CLAIM_MASTERY_BONUS, State.players.player1.mastery)

        -- Unit should have a relic equipped
        local killer_unit = State.units[u1]
        assert.is_not_nil(killer_unit)
        local has_relic = false
        if killer_unit.attachments then
            for _, att in ipairs(killer_unit.attachments) do
                local att_data = CARD_DB and CARD_DB[att]
                if att_data and att_data.card_type == "relic" then
                    has_relic = true
                    break
                end
            end
        end
        assert.is_true(has_relic, "killer should have a relic equipped")
    end)

    -- =========================================================
    -- Test 3: Initiative bid during refresh
    -- =========================================================

    it("initiative bid during refresh transfers initiative", function()
        State.current_phase = "end_phase"
        State.round = 1
        State.initiative = "player1"

        -- Fill decks for refresh draw
        fill_deck("player1", 10)
        fill_deck("player2", 10)

        -- Give hands with bidding cards (refresh draws 2 more each)
        set_hand("player1", { COST_1 })
        set_hand("player2", { COST_25 })

        -- Player2 (challenger) bids high, player1 (holder) bids low
        State._decision_auto_resolver = function(d)
            if d.type == "initiative_bid_challenger" then
                return COST_25 -- player2 bids high
            elseif d.type == "initiative_bid_holder" then
                return COST_1 -- player1 bids low
            end
        end

        -- Advance from end_phase → refresh (triggers initiative bid)
        Phases.advance()

        -- Initiative should transfer to player2
        assert.are.equal("player2", State.initiative)

        -- Both bid cards should be banished
        assert.are.equal(1, #State.players.player1.banish)
        assert.are.equal(1, #State.players.player2.banish)

        -- Echo gained from refresh (round 2: min(2*2, 10) = 4)
        assert.are.equal(4, State.players.player1.echo)
        assert.are.equal(4, State.players.player2.echo)

        -- Round incremented
        assert.are.equal(2, State.round)
    end)

    -- =========================================================
    -- Test 4: Empty deck loss
    -- =========================================================

    it("empty deck during refresh triggers loss", function()
        State.current_phase = "end_phase"
        State.round = 1
        State.initiative = "player1"

        -- Player 1 has only 1 card in deck (refresh draws 2 → deck empties)
        State.players.player1.deck = { COST_1 }
        fill_deck("player2", 10)

        -- Decision resolver: pass on initiative bid
        State._decision_auto_resolver = function(d)
            if d.type == "initiative_bid_challenger" then
                return "pass"
            end
        end

        -- Advance → refresh → draw → deck empties
        Phases.advance()

        -- Player 1 should lose (deck empty)
        assert.are.equal("game_over", State.current_phase)
        assert.is_not_nil(State.game_result)
        assert.are.equal("player2", State.game_result.winner)
        assert.are.equal("empty_deck", State.game_result.reason)
    end)

    -- =========================================================
    -- Test 5: Multi-round game (3 rounds)
    -- =========================================================

    it("multi-round game with combat across 3 rounds", function()
        -- Fill decks generously (player2 with COST_3 for bidding)
        fill_deck("player1", 40)
        for _ = 1, 40 do
            table.insert(State.players.player2.deck, COST_3)
        end

        State._decision_auto_resolver = make_game_resolver()

        -- Start game
        Phases.start_game()
        assert.are.equal("deploy", State.current_phase)
        assert.are.equal(1, State.round)

        -- Force deterministic combat
        Combat._die_override = 20
        Combat._die_override_persist = true

        -- === Round 1 ===
        Phases.advance() -- deploy → action
        assert.are.equal("action", State.current_phase)

        -- Place units
        local p1_units = {}
        local p2_units = {}
        for i = 1, 3 do
            local uid = "p1_u" .. i
            p1_units[i] = State.add_test_unit({
                unit_id = uid,
                owner = "player1",
                card_name = COST_1,
                position = { i * 2, 1, 0 },
                stats = { acc = 15, def = 5, spd = 5, rng = 1, pow = "6/3", hp = 4 },
                health = 4,
            })
        end
        for i = 1, 3 do
            local uid = "p2_u" .. i
            p2_units[i] = State.add_test_unit({
                unit_id = uid,
                owner = "player2",
                card_name = COST_1,
                position = { i * 2 + 0.5, 1, 0 },
                stats = { acc = 15, def = 5, spd = 5, rng = 1, pow = "6/3", hp = 4 },
                health = 4,
            })
        end
        Engagement.update()

        -- Player 1 activates unit 1, attacks unit 1 of player 2
        Actions.begin_activation(p1_units[1])
        Actions.perform_attack(p1_units[1], p2_units[1], "melee", function() end)
        Actions.end_activation()

        -- Player 2 activates unit 2 (unit 1 may be damaged/dead)
        if State.units[p2_units[2]] and not State.units[p2_units[2]].exhausted then
            Actions.begin_activation(p2_units[2])
            Actions.perform_attack(p2_units[2], p1_units[2], "melee", function() end)
            Actions.end_activation()
        end

        -- Mark remaining as done
        State.activation_order.player1_done = true
        State.activation_order.player2_done = true

        -- Advance to end phase — no husks, so auto-advances through to
        -- refresh, then the initiative-bid completion auto-advances to
        -- deploy (Bidding is loaded; the auto-resolver pass-passes through).
        Phases.advance()
        assert.are.equal("deploy", State.current_phase)
        assert.are.equal(2, State.round)

        -- Mastery accumulated from defeats (verified at end)

        Phases.advance() -- deploy → action
        assert.are.equal("action", State.current_phase)

        -- Add fresh units for round 2
        local r2_u1 = State.add_test_unit({
            unit_id = "r2_p1",
            owner = "player1",
            card_name = COST_1,
            position = { -2, 1, 0 },
            stats = { acc = 15, def = 5, spd = 5, rng = 1, pow = "6/3", hp = 4 },
            health = 4,
        })
        local r2_u2 = State.add_test_unit({
            unit_id = "r2_p2",
            owner = "player2",
            card_name = COST_1,
            position = { -1.5, 1, 0 },
            stats = { acc = 15, def = 5, spd = 5, rng = 1, pow = "6/3", hp = 4 },
            health = 4,
        })
        Engagement.update()

        Actions.begin_activation(r2_u1)
        Actions.perform_attack(r2_u1, r2_u2, "melee", function() end)
        Actions.end_activation()

        State.activation_order.player1_done = true
        State.activation_order.player2_done = true

        Phases.advance() -- action → end_phase → refresh → bidding → deploy
        assert.are.equal("deploy", State.current_phase)

        -- === Round 3 ===
        assert.are.equal(3, State.round)

        Phases.advance() -- deploy → action
        assert.are.equal("action", State.current_phase)

        -- Verify state consistency across 3 rounds
        assert.is_true(State.round >= 3, "should be round 3 or later")

        -- Mastery should have accumulated (defeats in rounds 1 and 2)
        local total_mastery = State.players.player1.mastery + State.players.player2.mastery
        assert.is_true(total_mastery > 0, "mastery should have accumulated from defeats")

        -- Echo should have accumulated (refresh grants echo)
        assert.is_true(State.players.player1.echo > 0, "player1 should have echo")
        assert.is_true(State.players.player2.echo > 0, "player2 should have echo")

        -- No crashes, game still in valid state
        assert.is_not_nil(State.current_phase)
        assert.is_nil(State.game_result)
    end)

    -- =========================================================
    -- TestRunner legacy-registration guard (review finding #1)
    -- =========================================================

    describe("TestRunner legacy-registration guard", function()
        -- test_harness.lua's S18/S21 scenario wrappers (persist_env, s21_env,
        -- s21ui_env) already save and restore
        -- EffectRegistry._relic_legacy_registered around their inner
        -- EffectRegistry.reset() so a `run_test all` pass can't wipe the live
        -- guard out from under the running session. _legacy_registered needs
        -- the exact same treatment: seed a probe key, run a real registered
        -- scenario through the wrapper, and confirm the probe survived. Without
        -- the fix this fails because the wrapper resets _legacy_registered to
        -- {} and never restores it -- which in the live game (the user runs
        -- tests from a table button, in the same VM as the live session) lets
        -- the next register_legacy() for that player stack a second copy of
        -- every legacy handler.
        --
        -- The wrapper restores whether the body passes, fails or throws, so in
        -- principle the body's outcome is irrelevant to the property under
        -- test. In practice it is NOT irrelevant: if the named scenario does
        -- not run at all the probe survives for free and the test proves
        -- nothing, so expect_probe_survives below insists the scenario ran
        -- clean. Name only scenarios that are green under busted.
        ---Format the inner scenario's failed ctx assertions so a red run names
        ---what actually broke instead of just "expected 1, got 0".
        ---@param row table one TestRunner result row
        ---@return string
        local function failed_assertion_labels(row)
            local out = {}
            for _, a in ipairs(row.assertions or {}) do
                if not a.passed then
                    local label = tostring(a.label) .. " (expected " .. tostring(a.expected)
                    label = label .. ", got " .. tostring(a.actual) .. ")"
                    table.insert(out, label)
                end
            end
            if #out == 0 then
                return "<no failed ctx assertion recorded>"
            end
            return table.concat(out, "; ")
        end

        ---Seed a probe key, run one real registered scenario through its
        ---wrapper, and confirm the wrapper restored _legacy_registered.
        ---
        ---The return value of TestRunner.run is NOT optional to check. An
        ---unknown scenario name is not an error: test_harness.lua:212-221
        ---returns `{ summary = { total = 1, passed = 0, failed = 1 },
        ---results = { { test = filter, passed = false,
        ---error = "Test not found: <name>" } } }`. In that case the wrapper
        ---never ran, so the seeded probe survives trivially and the final
        ---assertion is a tautology -- a rename, a typo, or the
        ---`if Terrain and EffectRegistry and APSkills and UI_Decision then`
        ---registration guard (test_harness.lua:1774) going false would each
        ---turn these three tests green-for-nothing. So assert first that the
        ---scenario existed, ran, and passed; only then that the probe survived.
        local function expect_probe_survives(test_name, probe_key)
            EffectRegistry._legacy_registered[probe_key] = true

            local res = TestRunner.run(test_name)

            -- 1. The scenario exists and exactly one of them was selected.
            assert.is_table(res, "TestRunner.run must return a result table")
            assert.is_table(res.summary, "result must carry a summary")
            assert.is_table(res.results, "result must carry a results list")
            assert.are.equal(1, res.summary.total, "exactly one scenario must have been selected by " .. test_name)
            assert.are.equal(1, #res.results, "exactly one result row expected for " .. test_name)

            local row = res.results[1]
            assert.are.equal(test_name, row.test, "the result row must be for the requested scenario")

            -- 2. It ran without throwing, and without the not-found sentinel.
            assert.is_nil(row.error, "scenario '" .. test_name .. "' did not run cleanly: " .. tostring(row.error))

            -- 3. Its body actually executed assertions. A not-found row has no
            --    assertions field at all, and a wrapper that bailed before the
            --    body would record zero.
            assert.is_table(row.assertions, "a scenario that really ran records an assertions list")
            assert.is_true(#row.assertions > 0, "scenario '" .. test_name .. "' recorded no assertions -- did it run?")

            -- 4. And it passed.
            assert.is_true(row.passed, "scenario '" .. test_name .. "' failed: " .. failed_assertion_labels(row))
            assert.are.equal(
                1,
                res.summary.passed,
                "scenario '" .. test_name .. "' must pass: " .. failed_assertion_labels(row)
            )
            assert.are.equal(0, res.summary.failed, "no scenario may fail in this run")

            -- 5. Only now is the probe meaningful.
            assert.is_true(
                EffectRegistry._legacy_registered[probe_key],
                "EffectRegistry._legacy_registered must survive the wrapper's inner EffectRegistry.reset()"
            )
        end

        it("persist_env preserves a pre-existing entry", function()
            expect_probe_survives("spells.persist_single_damage", "_probe:persist_env")
        end)

        it("s21_env preserves a pre-existing entry", function()
            expect_probe_survives("s21.hazardous_lethal_defeats", "_probe:s21_env")
        end)

        -- s21ui.persist_decline_click, not one of the s21ui.hazard_lethal_drop_*
        -- scenarios the earlier version of this test named: those assert
        -- `s21ui_seat() == State.players.player2.color`, i.e. that the PHYSICAL
        -- TTS seat followed the handoff. getSeatedPlayers() is empty under
        -- spec/tts_mock.lua, so they can only ever go green in-game -- which is
        -- precisely why the old vacuous assertion never noticed. Any
        -- s21ui_env-wrapped scenario exercises the wrapper's
        -- EffectRegistry.reset() at test_harness.lua:1811 and the restore at
        -- :1845 equally well, so pick one that is honest under busted.
        it("s21ui_env preserves a pre-existing entry", function()
            expect_probe_survives("s21ui.persist_decline_click", "_probe:s21ui_env")
        end)
    end)
end)
