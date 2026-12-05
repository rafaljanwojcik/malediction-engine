require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("endgame")
require("phases")
require("geometry")
require("terrain")
require("placement")

-- Helper: find a relic name from CARD_DB
local function find_relic_name()
    if CARD_DB then
        for name, data in pairs(CARD_DB) do
            if data.card_type == "relic" then
                return name
            end
        end
    end
    return nil
end

-- Helper: find N distinct relic names from CARD_DB
local function find_relic_names(n)
    local names = {}
    if CARD_DB then
        for name, data in pairs(CARD_DB) do
            if data.card_type == "relic" then
                table.insert(names, name)
                if #names >= n then
                    break
                end
            end
        end
    end
    return names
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

describe("Endgame", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
    end)

    -- =========================================================
    -- Husk Tracking
    -- =========================================================

    describe("husk tracking", function()
        it("spawn_husk creates a husk in State.husks", function()
            local husk_id = Endgame.spawn_husk({ 5, 1, 5 }, "Test Relic")
            assert.is_not_nil(State.husks[husk_id])
            assert.is_true(State.husks[husk_id].active)
        end)

        it("spawn_husk copies position", function()
            local husk_id = Endgame.spawn_husk({ 3, 1, 7 }, "Test Relic")
            local husk = State.husks[husk_id]
            assert.are.equal(3, husk.position[1])
            assert.are.equal(7, husk.position[3])
        end)

        it("spawn_husk returns relic to bottom of relic_deck", function()
            State.relic_deck = { "Relic A" }
            Endgame.spawn_husk({ 0, 1, 0 }, "Relic B")
            assert.are.equal(2, #State.relic_deck)
            assert.are.equal("Relic B", State.relic_deck[2])
        end)

        it("spawn_husk fires on_husk_spawned event", function()
            local fired = false
            Events.on("on_husk_spawned", function(data)
                fired = true
                assert.is_not_nil(data.husk_id)
                assert.are.equal("Test Relic", data.relic_name)
            end, { source_id = "test_husk_spawned" })
            Endgame.spawn_husk({ 0, 1, 0 }, "Test Relic")
            assert.is_true(fired)
        end)

        it("remove_husk removes husk from State.husks", function()
            local husk_id = Endgame.spawn_husk({ 0, 1, 0 }, "Test Relic")
            assert.is_not_nil(State.husks[husk_id])
            Endgame.remove_husk(husk_id)
            assert.is_nil(State.husks[husk_id])
        end)

        it("remove_husk fires on_husk_removed event", function()
            local husk_id = Endgame.spawn_husk({ 0, 1, 0 }, "Test Relic")
            local fired = false
            Events.on("on_husk_removed", function(data)
                fired = true
                assert.are.equal(husk_id, data.husk_id)
            end, { source_id = "test_husk_removed" })
            Endgame.remove_husk(husk_id)
            assert.is_true(fired)
        end)

        it("remove_husk returns false for non-existent husk", function()
            assert.is_false(Endgame.remove_husk("nonexistent"))
        end)

        it("get_active_husks returns all active husk IDs", function()
            Endgame.spawn_husk({ 0, 1, 0 }, "A")
            Endgame.spawn_husk({ 1, 1, 1 }, "B")
            local husks = Endgame.get_active_husks()
            assert.are.equal(2, #husks)
        end)
    end)

    -- =========================================================
    -- Relic Display Management
    -- =========================================================

    describe("relic display management", function()
        it("init_relic_deck populates display and deck", function()
            local relics = { "R1", "R2", "R3", "R4", "R5", "R6" }
            Endgame.init_relic_deck(relics)
            assert.are.equal(4, #State.relic_display)
            assert.are.equal(2, #State.relic_deck)
        end)

        it("init_relic_deck handles fewer relics than display size", function()
            Endgame.init_relic_deck({ "R1", "R2" })
            assert.are.equal(2, #State.relic_display)
            assert.are.equal(0, #State.relic_deck)
        end)

        it("draw_from_relic_deck returns top card", function()
            State.relic_deck = { "Top", "Middle", "Bottom" }
            local drawn = Endgame.draw_from_relic_deck()
            assert.are.equal("Top", drawn)
            assert.are.equal(2, #State.relic_deck)
        end)

        it("draw_from_relic_deck returns nil when empty", function()
            State.relic_deck = {}
            assert.is_nil(Endgame.draw_from_relic_deck())
        end)

        it("refill_display draws from deck to fill display", function()
            State.relic_display = { "R1", "R2" }
            State.relic_deck = { "R5", "R6", "R7" }
            Endgame.refill_display()
            assert.are.equal(4, #State.relic_display)
            assert.are.equal(1, #State.relic_deck)
        end)

        it("refill_display stops when deck runs out", function()
            State.relic_display = { "R1" }
            State.relic_deck = { "R5" }
            Endgame.refill_display()
            assert.are.equal(2, #State.relic_display)
            assert.are.equal(0, #State.relic_deck)
        end)
    end)

    -- =========================================================
    -- Relic Claim Validation
    -- =========================================================

    describe("can_claim_relic", function()
        it("valid claim passes all checks", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0.5, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_true(result.valid)
        end)

        -- A7 regression guard. The husk-claim range is TWO-SIDED rim-to-rim:
        -- the claiming unit has a base AND so does the husk, so both radii come
        -- off the centre distance. This file does not require "bridge" (the
        -- tests around it use 0.5"-spaced positions and read centre-to-centre),
        -- so the rim path is driven by a stand-in returning bridge.lua's own
        -- FALLBACK_BASE_RADIUS_INCHES -- what the real Bridge.get_base_radius
        -- returns under busted anyway. `radius_calls` keeps the stand-in from
        -- being a silent no-op.
        --
        -- Geometry (HUSK_CLAIM_RANGE 1", unit base 0.75", husk base 0.4"):
        --   centre 2.0" -> rim 0.85" <= 1"  CLAIMABLE
        -- A one-sided read (2.0 - 0.75 = 1.25") would reject it, and a raw
        -- centre read (2.0") would too -- so this is the case that pins the
        -- husk radius in place.
        it("husk claim range is rim-to-rim on BOTH bases", function()
            local radius_calls = 0
            _G.Bridge = {
                get_base_radius = function()
                    radius_calls = radius_calls + 1
                    return 0.75
                end,
            }
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 2.0, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_true(result.valid, '2.0" centre = 0.85" rim once both bases come off')
            assert.is_true(radius_calls > 0, "the rim path must consult Bridge.get_base_radius")

            -- ...and it is still a bounded range: 2.5" centre = 1.35" rim.
            State.husks[h1].position = { 2.5, 1, 0 }
            local far = Endgame.can_claim_relic(u1, h1)
            assert.is_false(far.valid)
            assert.are.equal("unit too far from husk", far.reason)
        end)

        it("rejects non-existent unit", function()
            local h1 = State.add_test_husk({ husk_id = "h1" })
            local result = Endgame.can_claim_relic("missing", h1)
            assert.is_false(result.valid)
            assert.are.equal("unit not found", result.reason)
        end)

        it("rejects non-existent husk", function()
            local u1 = State.add_test_unit({ unit_id = "u1" })
            local result = Endgame.can_claim_relic(u1, "missing")
            assert.is_false(result.valid)
            assert.are.equal("husk not found", result.reason)
        end)

        it("rejects unit too far from husk", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 10, 1, 10 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("unit too far from husk", result.reason)
        end)

        it("rejects engaged unit", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            Engagement.update()
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("unit is engaged", result.reason)
        end)

        it("rejects when enemy near husk", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            -- Enemy near the husk but not engaged with u1
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 0.5, 1, 0.5 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0.3, 1, 0.3 },
            })
            -- Don't engage so u1 passes the engagement check
            -- but enemy is near the husk
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("enemy unit near husk", result.reason)
        end)

        it("rejects unit that already has a relic", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                attachments = { relic_name },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("unit already has a relic", result.reason)
        end)

        it("rejects Clumsy unit from claiming", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Clumsy", level = 1 } },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("unit has Clumsy", result.reason)
        end)

        it("Clumsy enemy contests husk (blocks claim via proximity)", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            -- Clumsy enemy near husk
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 0.3, 1, 0.3 },
                skills = { { name = "Clumsy", level = 1 } },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0.2, 1, 0.2 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("enemy unit near husk", result.reason)
        end)

        it("dead enemy does not block claim", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.add_test_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 0, 1, 0 },
                health = 0,
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_true(result.valid)
        end)

        it("dead unit cannot claim", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 0,
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("unit is dead", result.reason)
        end)
    end)

    -- =========================================================
    -- Relic Claim Execution
    -- =========================================================

    describe("claim_relic", function()
        it("claim from display equips relic and refills", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_display = { relic_name }
            State.relic_deck = { "Deck Relic" }

            local ok = Endgame.claim_relic(u1, h1, { type = "display", relic_name = relic_name })
            assert.is_true(ok)
            -- Relic equipped
            local unit = State.units[u1]
            assert.is_not_nil(unit.attachments)
            local has_relic = false
            for _, att in ipairs(unit.attachments) do
                if att == relic_name then
                    has_relic = true
                end
            end
            assert.is_true(has_relic)
            -- Display refilled from deck
            assert.are.equal(1, #State.relic_display)
            assert.are.equal("Deck Relic", State.relic_display[1])
        end)

        it("claim from deck does not refill display", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_display = { "Display Relic" }
            State.relic_deck = { relic_name, "Extra" }

            local ok = Endgame.claim_relic(u1, h1, { type = "deck" })
            assert.is_true(ok)
            -- Display untouched
            assert.are.equal(1, #State.relic_display)
            assert.are.equal("Display Relic", State.relic_display[1])
        end)

        it("claim removes husk", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_display = { relic_name }

            Endgame.claim_relic(u1, h1, { type = "display", relic_name = relic_name })
            assert.is_nil(State.husks[h1])
        end)

        it("claim awards mastery bonus", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.players.player1.mastery = 5
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_display = { relic_name }

            Endgame.claim_relic(u1, h1, { type = "display", relic_name = relic_name })
            assert.are.equal(15, State.players.player1.mastery)
        end)

        it("claim fires on_relic_claimed event", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local fired = false
            Events.on("on_relic_claimed", function(data)
                fired = true
                assert.are.equal("u1", data.unit_id)
                assert.are.equal(relic_name, data.relic_name)
                assert.are.equal("player1", data.owner)
            end, { source_id = "test_claimed" })

            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_display = { relic_name }

            Endgame.claim_relic(u1, h1, { type = "display", relic_name = relic_name })
            assert.is_true(fired)
        end)

        it("claim fails if validation fails", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 50, 1, 50 }, -- too far
            })
            State.relic_display = { relic_name }

            local ok, reason = Endgame.claim_relic(u1, h1, { type = "display", relic_name = relic_name })
            assert.is_false(ok)
            assert.are.equal("unit too far from husk", reason)
        end)

        it("claim from empty deck fails", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_deck = {}

            local ok, reason = Endgame.claim_relic(u1, h1, { type = "deck" })
            assert.is_false(ok)
            assert.are.equal("relic deck is empty", reason)
        end)

        it("claim from display fails if relic not in display", function()
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_display = {}

            local ok, reason = Endgame.claim_relic(u1, h1, { type = "display", relic_name = "Nonexistent" })
            assert.is_false(ok)
            assert.are.equal("relic not in display", reason)
        end)
    end)

    -- =========================================================
    -- Win Conditions: Relic Dominance
    -- =========================================================

    describe("win conditions: relic dominance", function()
        it("player1 wins with all relics and no husks", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                attachments = { relic_name },
            })
            State.husks = {}
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player1", result.winner)
            assert.are.equal("relic_dominance", result.reason)
        end)

        it("no dominance when relics split between players", function()
            local relics = find_relic_names(2)
            if #relics < 2 then
                pending("need 2 relics in CARD_DB")
                return
            end
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                attachments = { relics[1] },
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                attachments = { relics[2] },
            })
            State.husks = {}
            local result = Endgame.check_win_conditions()
            assert.is_nil(result)
        end)

        it("no dominance when husks remain", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                attachments = { relic_name },
            })
            State.add_test_husk({ husk_id = "h1" })
            local result = Endgame.check_win_conditions()
            assert.is_nil(result)
        end)

        it("no dominance when no relics equipped", function()
            State.husks = {}
            local result = Endgame.check_win_conditions()
            -- No relics at all = no dominance (mastery check applies)
            assert.is_nil(result)
        end)
    end)

    -- =========================================================
    -- Win Conditions: Mastery Threshold
    -- =========================================================

    describe("win conditions: mastery threshold", function()
        it("player1 wins at 40+ mastery", function()
            State.players.player1.mastery = 42
            State.players.player2.mastery = 30
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player1", result.winner)
            assert.are.equal("mastery", result.reason)
        end)

        it("player2 wins at 40+ when higher", function()
            State.players.player1.mastery = 35
            State.players.player2.mastery = 45
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player2", result.winner)
        end)

        it("both at 40+ — higher wins", function()
            State.players.player1.mastery = 40
            State.players.player2.mastery = 43
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player2", result.winner)
        end)

        it("both at 40+ tied — no winner", function()
            State.players.player1.mastery = 42
            State.players.player2.mastery = 42
            local result = Endgame.check_win_conditions()
            assert.is_nil(result)
        end)

        it("below 40 — no winner", function()
            State.players.player1.mastery = 30
            State.players.player2.mastery = 38
            local result = Endgame.check_win_conditions()
            assert.is_nil(result)
        end)
    end)

    -- =========================================================
    -- Win Conditions: Empty Deck
    -- =========================================================

    describe("win conditions: empty deck", function()
        it("empty deck loss detected by check_win_conditions", function()
            State.players.player1.deck_empty_loss = true
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player2", result.winner)
            assert.are.equal("empty_deck", result.reason)
        end)

        it("check_immediate_loss declares winner", function()
            State.players.player2.deck_empty_loss = true
            Endgame.check_immediate_loss()
            assert.are.equal("game_over", State.current_phase)
            assert.is_not_nil(State.game_result)
            assert.are.equal("player1", State.game_result.winner)
        end)

        it("check_immediate_loss fires on_game_over", function()
            local fired = false
            Events.on("on_game_over", function(data)
                fired = true
                assert.are.equal("player1", data.winner)
            end, { source_id = "test_game_over" })
            State.players.player2.deck_empty_loss = true
            Endgame.check_immediate_loss()
            assert.is_true(fired)
        end)

        it("check_immediate_loss does nothing when no loss", function()
            Endgame.check_immediate_loss()
            assert.are_not.equal("game_over", State.current_phase)
            assert.is_nil(State.game_result)
        end)

        -- S153 (owner ruling 2026-11-20, replaces R-S48-1's initiative holder):
        -- when BOTH players cannot draw, more MASTERY wins; equal is a draw.
        -- active_player is stale at refresh and decides nothing either.
        it("both decks empty: the mastery leader wins via check_immediate_loss", function()
            State.active_player = "player2"
            State.initiative = "player1"
            State.players.player2.mastery = 3
            State.players.player1.deck_empty_loss = true
            State.players.player2.deck_empty_loss = true
            Endgame.check_immediate_loss()
            assert.are.equal("game_over", State.current_phase)
            assert.are.equal("player2", State.game_result.winner)
        end)

        it("both decks empty: the mastery leader wins via check_win_conditions", function()
            State.active_player = "player1"
            State.initiative = "player2"
            State.players.player1.mastery = 3
            State.players.player1.deck_empty_loss = true
            State.players.player2.deck_empty_loss = true
            local result = Endgame.check_win_conditions()
            assert.is_not_nil(result)
            assert.are.equal("player1", result.winner)
            assert.are.equal("empty_deck", result.reason)
        end)

        it("max 1 relic per unit", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                attachments = { relic_name },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            local result = Endgame.can_claim_relic(u1, h1)
            assert.is_false(result.valid)
            assert.are.equal("unit already has a relic", result.reason)
        end)
    end)

    -- =========================================================
    -- declare_winner
    -- =========================================================

    describe("declare_winner", function()
        it("sets game_result and phase", function()
            Endgame.declare_winner("player1", "mastery")
            assert.are.equal("game_over", State.current_phase)
            assert.are.equal("player1", State.game_result.winner)
            assert.are.equal("mastery", State.game_result.reason)
        end)
    end)

    -- =========================================================
    -- End Phase Orchestration
    -- =========================================================

    describe("process_end_phase", function()
        it("no husks — calls callback directly", function()
            local called = false
            State.husks = {}
            Endgame.process_end_phase(function()
                called = true
            end)
            assert.is_true(called)
        end)

        it("no husks — checks win conditions", function()
            State.husks = {}
            State.players.player1.mastery = 50
            Endgame.process_end_phase()
            assert.are.equal("game_over", State.current_phase)
            assert.are.equal("player1", State.game_result.winner)
        end)

        it("with husks AND a valid claim — prompts for claim order", function()
            -- Phase 2H-31: prompt is skipped when no player has any
            -- valid claim (avoids friction when end phase is purely
            -- ceremonial). To exercise the prompt, place a unit near
            -- the husk so player1 has at least one valid claim.
            State.add_test_husk({ husk_id = "h1", position = { 0, 1, 0 } })
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0.3, 1, 0.3 },
            })
            local decision_received = false
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    decision_received = true
                    return State.initiative
                end
                return { pass = true } -- pass on any subsequent relic_claim prompt
            end
            Endgame.process_end_phase()
            assert.is_true(decision_received)
        end)

        it("with husks but NO valid claims — skips prompt entirely", function()
            -- Two husks far from any units; alternation would just have
            -- both players pass. Skip the order prompt and proceed.
            State.add_test_husk({ husk_id = "h1", position = { 50, 1, 50 } })
            local decision_received = false
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    decision_received = true
                end
                return { pass = true }
            end
            local done = false
            Endgame.process_end_phase(function()
                done = true
            end)
            assert.is_false(decision_received)
            assert.is_true(done)
        end)

        -- =========================================================
        -- The no-valid-claims diagnostic dump
        -- =========================================================
        --
        -- The dump exists for exactly one report: "the halo says I'm in range
        -- but the end phase gave me nothing". A number it prints that the
        -- engine did not use is therefore worse than printing nothing. It used
        -- to hand-roll the rim arithmetic beside can_claim_relic instead of
        -- reading it off the same primitive -- keeping a 0.5" base fallback
        -- that movement.lua had already corrected to bridge.lua's real
        -- FALLBACK_BASE_RADIUS_INCHES (0.75"), and subtracting rims in the
        -- Bridge-absent branch where the engine compared raw centres. Both
        -- drifts are pinned below.
        local function capture_dump()
            local lines = {}
            local saved = _G.printToAll
            -- S193 (online fix 5.2): debug output; the dump is gated behind Config.DEBUG_BEACONS
            local saved_beacons = Config.DEBUG_BEACONS
            Config.DEBUG_BEACONS = true
            _G.printToAll = function(msg)
                table.insert(lines, msg)
            end
            Endgame.process_end_phase(function() end)
            _G.printToAll = saved
            Config.DEBUG_BEACONS = saved_beacons
            return lines
        end

        local function dump_row(lines, unit_id, husk_id)
            for _, line in ipairs(lines) do
                if string.find(line, unit_id, 1, true) and string.find(line, husk_id, 1, true) then
                    return {
                        center = tonumber(string.match(line, "center=([%-%d%.]+)")),
                        unit_r = tonumber(string.match(line, "unit_r=([%-%d%.]+)")),
                        husk_r = tonumber(string.match(line, "husk_r=([%-%d%.]+)")),
                        rim = tonumber(string.match(line, " rim=([%-%d%.]+)")),
                        thresh = tonumber(string.match(line, "thresh=([%-%d%.]+)")),
                        valid = string.match(line, "valid=(%a+)"),
                        reason = string.match(line, "reason=(.+)$"),
                        raw = line,
                    }
                end
            end
            return nil
        end

        it("dump: printed rim vs threshold explains the printed verdict (Bridge absent)", function()
            _G.Bridge = nil
            State.add_test_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_husk({ husk_id = "h1", position = { 1.5, 1, 0 } })
            -- Precondition: this must be the RANGE rejection, not engagement,
            -- an enemy, Clumsy or an existing relic -- otherwise the numbers
            -- below would be irrelevant and the test would pass for the wrong
            -- reason.
            local check = Endgame.can_claim_relic("u1", "h1")
            assert.is_false(check.valid)
            assert.are.equal("unit too far from husk", check.reason)

            local row = dump_row(capture_dump(), "u1", "h1")
            assert.is_not_nil(row, "the dump must print a u1 -> h1 row")
            assert.are.equal("false", row.valid)
            assert.is_true(
                row.rim > row.thresh,
                string.format("rim %.2f is inside thresh %.2f yet valid=false: %s", row.rim, row.thresh, row.raw)
            )
        end)

        it("dump: prints the base radius the engine actually used for a guid-less unit", function()
            _G.Bridge = _G.Bridge or {}
            -- Mirrors bridge.lua: a nil/empty guid yields
            -- FALLBACK_BASE_RADIUS_INCHES (0.75"), never a smaller local default.
            Bridge.get_base_radius = function()
                return 0.75
            end
            local u1 = State.add_test_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            State.units[u1].guid = nil
            State.add_test_husk({ husk_id = "h1", position = { 2.2, 1, 0 } })
            -- 2.2 - 0.75 (unit) - 0.4 (husk) = 1.05" > 1" -> just out of range.
            local check = Endgame.can_claim_relic("u1", "h1")
            assert.is_false(check.valid)
            assert.are.equal("unit too far from husk", check.reason)

            local row = dump_row(capture_dump(), "u1", "h1")
            assert.is_not_nil(row, "the dump must print a u1 -> h1 row")
            assert.are.equal(0.75, row.unit_r)
            assert.is_true(
                math.abs(row.rim - 1.05) < 0.005,
                string.format("printed rim %.2f, engine measured 1.05: %s", row.rim, row.raw)
            )
            assert.are.equal("false", row.valid)
        end)

        it("alternating claims between players", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            -- Player 1 has a unit near husk 1
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            State.relic_display = { relic_name }
            State.relic_deck = {}

            local claim_count = 0
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    return "player1"
                end
                if data.type == "relic_claim" then
                    claim_count = claim_count + 1
                    if data.player_key == "player1" and #data.context.claimable > 0 then
                        return {
                            unit_id = data.context.claimable[1].unit_id,
                            husk_id = data.context.claimable[1].husk_id,
                            source = { type = "display", relic_name = relic_name },
                        }
                    end
                    return { pass = true }
                end
            end

            local done = false
            Endgame.process_end_phase(function()
                done = true
            end)
            assert.is_true(done or State.current_phase == "game_over")
            assert.are.equal(1, claim_count)
        end)

        it("both pass ends claiming", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
            })
            -- u1 is near h1 so has valid claim, but will pass

            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    return "player1"
                end
                return { pass = true }
            end

            local done = false
            Endgame.process_end_phase(function()
                done = true
            end)
            assert.is_true(done)
        end)

        it("no valid claims ends immediately", function()
            -- Husk exists but no units nearby
            State.add_test_husk({
                husk_id = "h1",
                position = { 50, 1, 50 },
            })
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })

            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    return "player1"
                end
                return { pass = true }
            end

            local done = false
            Endgame.process_end_phase(function()
                done = true
            end)
            assert.is_true(done)
        end)
    end)

    -- =========================================================
    -- Combat Integration
    -- =========================================================

    describe("combat integration", function()
        it("relic carrier defeat spawns husk", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.players.player1.mastery = 20
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Test Carrier",
                health = 0,
                attachments = { relic_name },
                position = { 3, 1, 4 },
            })

            local husk_spawned = false
            Events.on("on_husk_spawned", function()
                husk_spawned = true
            end, { source_id = "test_combat_husk" })

            Combat.process_defeat("u1", "killer")
            assert.is_true(husk_spawned)
        end)

        it("relic returns to deck bottom on carrier defeat", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.relic_deck = { "Existing" }
            State.players.player1.mastery = 20
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Test Carrier",
                health = 0,
                attachments = { relic_name },
                position = { 3, 1, 4 },
            })

            Combat.process_defeat("u1", "killer")
            assert.are.equal(relic_name, State.relic_deck[#State.relic_deck])
        end)

        it("carrier defeat deducts mastery", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.players.player1.mastery = 25
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Test Carrier",
                health = 0,
                attachments = { relic_name },
                position = { 3, 1, 4 },
            })

            Combat.process_defeat("u1", "killer")
            assert.are.equal(15, State.players.player1.mastery)
        end)
    end)

    -- =========================================================
    -- Phase 2H-31: Husk + relic physical lifecycle
    -- =========================================================

    describe("husk physical lifecycle", function()
        before_each(function()
            -- Populate the husk tray with 4 stable GUIDs so spawn_husk_at
            -- has something to pop. Mirrors what Placement.capture_husk_tray
            -- does at setup.
            State.husk_tray = {
                ["husk_guid_1"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 },
                ["husk_guid_2"] = { position = { x = 20, y = 1, z = 5 }, rotation_y = 0 },
                ["husk_guid_3"] = { position = { x = 20, y = 1, z = 10 }, rotation_y = 0 },
                ["husk_guid_4"] = { position = { x = 20, y = 1, z = -5 }, rotation_y = 0 },
            }
        end)

        it("spawn_husk consumes a tray husk and stores its guid", function()
            local husk_id = Endgame.spawn_husk({ 0, 1, 0 }, "Test Relic")
            assert.is_not_nil(husk_id)
            local entry = State.husks[husk_id]
            assert.is_not_nil(entry.guid)
            -- The chosen guid must be one of the tray entries.
            assert.is_not_nil(State.husk_tray[entry.guid])
        end)

        it("spawn_husk skips already-in-use tray husks", function()
            -- Pre-mark guid_1 in use; the next spawn must pick a different one.
            State.husks["existing"] = { guid = "husk_guid_1", position = { 0, 1, 0 }, active = true }
            local husk_id = Endgame.spawn_husk({ 0, 1, 0 }, "Test Relic")
            local entry = State.husks[husk_id]
            assert.are_not.equal("husk_guid_1", entry.guid)
        end)

        it("spawn_husk hard-errors when every tray husk is in use", function()
            -- Mark all four as in use.
            for i = 1, 4 do
                State.husks["used_" .. i] = { guid = "husk_guid_" .. i, position = { 0, 1, 0 }, active = true }
            end
            local before_relic_deck_len = #State.relic_deck
            local printed = nil
            local saved_print = _G.printToAll
            _G.printToAll = function(msg)
                printed = msg
            end
            local husk_id = Endgame.spawn_husk({ 0, 1, 0 }, "Should Not Land")
            _G.printToAll = saved_print
            assert.is_nil(husk_id)
            -- Relic NOT returned to deck on hard error
            assert.are.equal(before_relic_deck_len, #State.relic_deck)
            assert.is_string(printed)
            assert.is_truthy(string.find(printed, "Husk spawn aborted"))
        end)

        it("remove_husk calls Placement.return_husk_to_tray when guid present", function()
            local husk_id = Endgame.spawn_husk({ 0, 1, 0 }, "Test Relic")
            local entry = State.husks[husk_id]
            local returned = nil
            local saved = Placement.return_husk_to_tray
            Placement.return_husk_to_tray = function(guid)
                returned = guid
            end
            Endgame.remove_husk(husk_id)
            Placement.return_husk_to_tray = saved
            assert.are.equal(entry.guid, returned)
        end)

        it("remove_husk skips return_husk_to_tray when guid absent (legacy)", function()
            -- Insert a husk directly without going through spawn_husk (no guid).
            State.husks["legacy"] = { position = { 0, 1, 0 }, active = true }
            local called = false
            local saved = Placement.return_husk_to_tray
            Placement.return_husk_to_tray = function()
                called = true
            end
            Endgame.remove_husk("legacy")
            Placement.return_husk_to_tray = saved
            assert.is_false(called)
        end)
    end)

    describe("claim_relic physical dispatch", function()
        before_each(function()
            State.husk_tray = {
                ["husk_guid_1"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 },
            }
        end)

        it("display path: writes relic_card_guid and dispatches Bridge.attach_relic_to_unit", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.units[u1].card_guid = "unit_card_guid"
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
                guid = "husk_guid_1",
            })
            State.relic_display = { relic_name }
            State.relic_display_guids = { [relic_name] = "relic_card_xyz" }

            local attached_args
            local saved_attach = Bridge and Bridge.attach_relic_to_unit
            local saved_refill = Bridge and Bridge.refill_relic_display_slot
            _G.Bridge = _G.Bridge or {}
            Bridge.attach_relic_to_unit = function(card_guid, unit_id)
                attached_args = { card_guid = card_guid, unit_id = unit_id }
            end
            Bridge.refill_relic_display_slot = function() end

            Endgame.claim_relic(u1, h1, { type = "display", relic_name = relic_name })

            Bridge.attach_relic_to_unit = saved_attach
            Bridge.refill_relic_display_slot = saved_refill

            assert.is_table(attached_args)
            assert.are.equal("relic_card_xyz", attached_args.card_guid)
            assert.are.equal(u1, attached_args.unit_id)
            -- Display GUID for the claimed relic must be cleared.
            assert.is_nil(State.relic_display_guids[relic_name])
        end)

        it("display path: refill is dispatched with the vacated slot index", function()
            local relics = find_relic_names(2)
            if #relics < 2 then
                pending("need 2 relics in CARD_DB")
                return
            end
            local relic_name = relics[2] -- 2nd in display
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
                guid = "husk_guid_1",
            })
            State.relic_display = { relics[1], relic_name, "Other A", "Other B" }
            State.relic_display_guids = { [relic_name] = "card_2_guid" }

            local refill_idx
            local saved_refill = Bridge and Bridge.refill_relic_display_slot
            local saved_attach = Bridge and Bridge.attach_relic_to_unit
            _G.Bridge = _G.Bridge or {}
            Bridge.refill_relic_display_slot = function(i)
                refill_idx = i
            end
            Bridge.attach_relic_to_unit = function() end

            Endgame.claim_relic(u1, h1, { type = "display", relic_name = relic_name })

            Bridge.refill_relic_display_slot = saved_refill
            Bridge.attach_relic_to_unit = saved_attach

            assert.are.equal(2, refill_idx)
        end)

        it("deck path: dispatches Bridge.draw_relic_to_unit (no display refill)", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            local u1 = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            local h1 = State.add_test_husk({
                husk_id = "h1",
                position = { 0, 1, 0 },
                guid = "husk_guid_1",
            })
            State.relic_deck = { relic_name }

            local drawn_uid
            local refill_called = false
            local saved_draw = Bridge and Bridge.draw_relic_to_unit
            local saved_refill = Bridge and Bridge.refill_relic_display_slot
            _G.Bridge = _G.Bridge or {}
            Bridge.draw_relic_to_unit = function(uid)
                drawn_uid = uid
            end
            Bridge.refill_relic_display_slot = function()
                refill_called = true
            end

            Endgame.claim_relic(u1, h1, { type = "deck" })

            Bridge.draw_relic_to_unit = saved_draw
            Bridge.refill_relic_display_slot = saved_refill

            assert.are.equal(u1, drawn_uid)
            assert.is_false(refill_called)
        end)
    end)

    describe("combat hard-error path", function()
        it("relic-carrier defeat with no free tray husk does not lose the relic", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            -- Tray has one husk; pre-mark it in use to force underflow.
            State.husk_tray = {
                ["husk_guid_only"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 },
            }
            State.husks["already_out"] = { guid = "husk_guid_only", position = { 1, 1, 1 }, active = true }
            State.players.player1.mastery = 25
            State.relic_deck = { "Existing" }
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Test Carrier",
                health = 0,
                attachments = { relic_name },
                position = { 3, 1, 4 },
            })

            local saved_print = _G.printToAll
            _G.printToAll = function() end
            Combat.process_defeat("u1", "killer")
            _G.printToAll = saved_print

            -- Hard error: relic NOT appended to deck bottom.
            assert.are.equal(1, #State.relic_deck)
            assert.are.equal("Existing", State.relic_deck[1])
            -- Mastery penalty still applied (rule §11 — owner pays before
            -- spawn). Acceptable: the carrier's loss is recorded; the
            -- engine surfaces the failed spawn separately so a human can
            -- recover state manually.
            assert.are.equal(15, State.players.player1.mastery)
        end)
    end)
end)
