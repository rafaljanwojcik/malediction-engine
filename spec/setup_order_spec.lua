-- S25 Stage B -- D1: the setup reorder, driven end to end.
--
-- WHY THIS IS A NEW FILE rather than a describe inside spec/phases_spec.lua:
-- phases_spec keeps its `require`s INSIDE `describe("Phases", ...)` (:14-28),
-- which is safe only while that file has exactly one top-level describe.
-- busted runs a describe body when it REACHES it, so a second top-level
-- sibling scheduled ahead of it would find every engine global nil -- green in
-- file order, red on most --shuffle seeds (contract G8; found in S24 in
-- main_spec and state_spec). This file therefore requires at FILE scope.
--
-- WHAT IT COVERS that nothing else did: the ENGINE-LEVEL start_game chain --
-- roll -> terrain -> husks -> mulligan -> setup bid -> corner -> deploy -- had
-- no end-to-end coverage anywhere in the suite. No spec called
-- Placement.activate through Phases.start_game, and phases_spec loads neither
-- Bidding nor Placement, so it takes the `if not Bidding` fall-through at
-- phases.lua:89 and never reaches this code at all. Here BOTH are loaded, so
-- the module hand-offs between them are exercised for real.
--
-- WHAT IT DOES NOT COVER -- do not read a green run here as "the setup works":
--   * the physical drop router. These tests call Placement.on_drop_terrain /
--     on_drop_husk directly with a hand-built footprint, which is downstream of
--     main.lua's onObjectDrop dispatch, of the terrain-vs-husk discrimination,
--     and of deriving a footprint from the live TTS object. A break in any of
--     those leaves every test in this file green.
--   * the UI half. ui.lua and bridge.lua are not loaded: no HUD prompt, no
--     stage banner, no keep-out arcs, no seat handoff is asserted anywhere
--     here (contract G3/G4 live in ui.lua's own specs and in TTS).
--   * the d20 itself. State._decision_auto_resolver answers the roll
--     synchronously, so the window between raising the roll and resolving it
--     has zero width in these tests and nothing that can only go wrong inside
--     that window is observable.
--
-- Placement runs on a DIFFERENT channel from decisions
-- (docs/architecture/game_sequence.md S3): it raises no decisions whatsoever,
-- only `State.placement.pending_drop` + `Events.fire("on_pending_drop")`. So
-- the terrain and husk steps below are driven as DROPS (on_drop_terrain /
-- on_drop_husk + confirm_pending -- spec/placement_spec.lua's idiom), never as
-- resolved decisions.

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
require("terrain")
require("placement")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S25 D1 -- setup order", function()
    -- Real CARD_DB names, echo_cost 1 vs 3, so the setup bid resolves without
    -- a tiebreak: player2 wins outright and the ONLY roll-off in the timeline
    -- is the terrain-order one.
    local BID_CHEAP = "Amulet of Vigor" -- echo_cost = 1
    local BID_RICH = "Adrenaline Rush" -- echo_cost = 3

    -- What the D2 roll is actually raised as. Read out of the source, not
    -- assumed: Bidding.roll_off raises one fixed decision type and the terrain
    -- roll is distinguished from a setup-bid tiebreak by context.label alone
    -- (bidding.lua:157, placement.lua:1052). A new type was deliberately not
    -- minted -- per G4 that would need a _show_ function plus a
    -- UI_Decision.show branch in ui.lua.
    local ROLL = "setup_bid_tiebreak_roll"
    local ROLL_LABEL = "TERRAIN ORDER"

    local decisions -- decision types, in the order they were raised
    local timeline -- the same, interleaved with placement milestones
    local roll_labels
    local board_at_corner_choice

    ---A 2x2 axis-aligned square footprint centred on (cx, cz).
    local function square(cx, cz)
        return Geometry.make_footprint({
            { { cx - 1, cz - 1 }, { cx + 1, cz - 1 }, { cx + 1, cz + 1 }, { cx - 1, cz + 1 } },
        }, { cx, cz }, 0)
    end

    local function husk_count()
        local n = 0
        for _ in pairs(State.husks or {}) do
            n = n + 1
        end
        return n
    end

    local function tray_entry(guid, owner)
        return {
            guid = guid,
            card_name = "",
            owner = owner,
            tray_pos = { (owner == "player2") and 10 or -10, 1, (owner == "player2") and 19 or -19 },
            size = "piece_1",
            -- D3 gate reads size_area; one piece per tray means it is always
            -- that tray's largest remaining, so the gate passes on both drops.
            size_area = 4,
            index = 1,
        }
    end

    before_each(function()
        State.init()
        Events.reset()
        Terrain.reset()
        Placement.reset()
        Bidding._die_roll_fn = nil

        decisions = {}
        timeline = {}
        roll_labels = {}
        board_at_corner_choice = nil

        for _ = 1, 20 do
            table.insert(State.players.player1.deck, BID_CHEAP)
            table.insert(State.players.player2.deck, BID_RICH)
        end

        -- One terrain piece per player: Placement.activate counts the tray and
        -- calls set_terrain_count(1), so STAGES becomes terrain_1 -> husks.
        State.terrain_trays.player1 = { terrain_1 = tray_entry("t_p1", "player1") }
        State.terrain_trays.player2 = { terrain_1 = tray_entry("t_p2", "player2") }
        State.husk_tray = {
            husk_1 = { position = { x = -18, y = 1, z = -18 } },
            husk_2 = { position = { x = -18, y = 1, z = 18 } },
            husk_3 = { position = { x = 18, y = 1, z = -18 } },
            husk_4 = { position = { x = 18, y = 1, z = 18 } },
        }

        Events.on("on_placement_started", function()
            table.insert(timeline, "placement_started")
        end, { source_id = "spec:setup_order_started" })
        Events.on("on_placement_complete", function()
            table.insert(timeline, "placement_complete")
        end, { source_id = "spec:setup_order_complete" })

        State._decision_auto_resolver = function(d)
            table.insert(decisions, d.type)
            table.insert(timeline, d.type)
            if d.type == ROLL then
                table.insert(roll_labels, d.context and d.context.label)
                -- player2 wins the terrain-order roll; distinct values so the
                -- roll-off never recurses.
                return (d.player_key == "player2") and 15 or 5
            elseif d.type == "mulligan" then
                return "keep"
            elseif d.type == "setup_bid" then
                return (d.player_key == "player1") and BID_CHEAP or BID_RICH
            elseif d.type == "setup_bid_choice" then
                return "initiative"
            elseif d.type == "deployment_zone_choice" then
                -- THE D1 measurement: what is on the board at the exact moment
                -- the corner is committed.
                board_at_corner_choice = { terrain = #State.terrain_pieces, husks = husk_count() }
                return 1
            end
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
    end)

    ---S85 fix round 1 (F1) FIXTURE AMENDMENT, not a rule change: a dropped
    ---piece IS where it was dropped. The default mock object reports (0,0,0)
    ---whatever happened to it, and since Placement.confirm_pending re-reads the
    ---live piece (a piece knocked away before the confirm is cancelled, not
    ---registered), an object that never "arrived" read as moved. The rule is
    ---right; the fixture was impossible.
    local function put_physically(guid, cx, cz)
        local prev = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
            local o = prev(g)
            if g == guid and type(o) == "table" then
                o.getPosition = function()
                    return { x = cx, y = 1, z = cz }
                end
            end
            return o
        end
    end

    ---Drive one terrain drop through the real drop channel.
    local function drop_terrain(guid, cx, cz)
        put_physically(guid, cx, cz)
        Placement.on_drop_terrain(guid, { cx, 1, cz }, square(cx, cz))
        assert.is_not_nil(State.placement.pending_drop, "terrain drop " .. guid .. " was refused")
        Placement.confirm_pending()
    end

    local function drop_husk(guid, cx, cz)
        put_physically(guid, cx, cz)
        Placement.on_drop_husk(guid, { cx, 1, cz })
        assert.is_not_nil(State.placement.pending_drop, "husk drop " .. guid .. " was refused")
        Placement.confirm_pending()
    end

    ---The physical half of setup: two terrain pieces (one each) then four
    ---husks. Positions are mutually legal -- 4" of clear space between the two
    ---footprints (>= 3" spacing), husks 14"+ apart (>= 10.8" centre-to-centre)
    ---and clear of both the 6" corner zones and the terrain.
    local function place_everything()
        drop_terrain("t_p2", -3, 0)
        drop_terrain("t_p1", 3, 0)
        drop_husk("husk_1", -7, -7)
        drop_husk("husk_2", 7, -7)
        drop_husk("husk_3", -7, 7)
        drop_husk("husk_4", 7, 7)
    end

    describe("Phases.start_game", function()
        it("enters placement FIRST and returns with the bid still ahead of it", function()
            Phases.start_game()

            -- Placement is live...
            assert.are.equal("terrain_1", State.placement.stage)
            assert.is_true(State.placement._activated)
            -- ...and nothing after it has run yet.
            assert.are.same({ ROLL, ROLL }, decisions)
            assert.are.equal("setup", State.current_phase)
            assert.are.equal(0, #State.players.player1.hand, "the mulligan draw must not have happened yet")
        end)

        it("raises the terrain-order roll labelled TERRAIN ORDER, for both seats", function()
            Phases.start_game()
            assert.are.same({ ROLL_LABEL, ROLL_LABEL }, roll_labels)
        end)

        it("lets the roll winner lead terrain, not the initiative holder", function()
            State.initiative = "player1"
            Phases.start_game()
            -- player2 rolled 15 against player1's 5.
            assert.are.equal(2, State.placement.first_turn)
            assert.are.equal(2, State.placement.turn)
            assert.are.equal("player1", State.initiative, "the setup bid has not run yet, so this is still the default")
        end)

        it("runs the whole setup in the rules order and reaches deploy", function()
            Phases.start_game()
            place_everything()

            assert.are.same({
                ROLL,
                ROLL,
                "mulligan",
                "mulligan",
                "setup_bid",
                "setup_bid",
                "setup_bid_choice",
                "deployment_zone_choice",
            }, decisions)
            assert.are.same({
                ROLL,
                ROLL,
                "placement_started",
                "placement_complete",
                "mulligan",
                "mulligan",
                "setup_bid",
                "setup_bid",
                "setup_bid_choice",
                "deployment_zone_choice",
            }, timeline)
            assert.are.equal("deploy", State.current_phase)
        end)

        -- =============================================================
        -- The assertion that IS D1.
        -- =============================================================
        it("has terrain AND husks on the board when the deployment corner is chosen", function()
            Phases.start_game()
            place_everything()

            assert.is_not_nil(board_at_corner_choice, "deployment_zone_choice was never raised")
            assert.are.equal(2, board_at_corner_choice.terrain, "the corner was committed before terrain was placed")
            assert.are.equal(4, board_at_corner_choice.husks, "the corner was committed before husks were placed")
        end)

        it("still hands both zones out once the corner is chosen", function()
            Phases.start_game()
            place_everything()
            -- player2 won the bid (echo 3 > 1) and took initiative, so player1
            -- picks the corner and player2 gets the diagonal opposite.
            assert.are.equal("player2", State.initiative)
            assert.are.equal(1, State.deployment_zone.player1)
            assert.are.equal(4, State.deployment_zone.player2)
        end)

        it("keeps the Placement-less fall-through: no Placement means straight to the bid", function()
            local saved = _G.Placement
            _G.Placement = nil -- luacheck: ignore 122
            Phases.start_game()
            _G.Placement = saved -- luacheck: ignore 122

            assert.are.same({
                "mulligan",
                "mulligan",
                "setup_bid",
                "setup_bid",
                "setup_bid_choice",
                "deployment_zone_choice",
            }, decisions)
            assert.are.equal("deploy", State.current_phase)
        end)
    end)

    -- =================================================================
    -- Re-entry guards. Under the Stage B order start_game is what ENTERS
    -- placement, and start_game is re-entered on any reload during setup
    -- (pending_decision is not serialized, so main.lua re-raises setup_ready
    -- -> Setup.commit_start_game -> Phases.start_game; game_sequence.md S4).
    -- A second Placement.activate would run Placement.reset() + Terrain.reset()
    -- and wipe State.terrain_pieces while the physical pieces stay locked on
    -- the mat.
    --
    -- Belt and braces: Placement.activate carries its own `completed` guard.
    -- These tests pin the phases.lua half specifically, by asserting activate
    -- is never REACHED -- so neither half alone is load-bearing.
    -- =================================================================
    describe("re-entry after a mid-setup reload", function()
        local function count_activate_calls()
            local calls = 0
            Placement.activate = function(opts)
                calls = calls + 1
                if opts and opts.on_complete then
                    opts.on_complete()
                end
            end
            return function()
                return calls
            end
        end

        it("does not call Placement.activate again once placement is completed", function()
            local calls = count_activate_calls()
            State.placement.stage = "done"
            State.placement.completed = true
            State.placement._activated = false

            Phases.start_game()

            assert.are.equal(0, calls(), "a completed placement must not be re-activated")
            assert.are.equal("mulligan", decisions[1], "the reload must resume at the mulligan, not at the roll")
            assert.are.equal("deploy", State.current_phase)
            -- Hands were empty going in, so this is one deal minus the bid card.
            -- Asserted because the sibling test below is about the case where
            -- they are NOT empty, and the two only mean something as a pair.
            assert.are.equal(Config.STARTING_HAND_SIZE - 1, #State.players.player1.hand)
            assert.are.equal(Config.STARTING_HAND_SIZE - 1, #State.players.player2.hand)
        end)

        it("does not deal a SECOND hand when the reload lands after the deal", function()
            State.placement.stage = "done"
            State.placement.completed = true
            State.placement._activated = false
            -- The restored save: placement finished and both hands were already
            -- dealt before the reload. This is the exact state a save taken
            -- during the mulligan or the setup bid comes back in.
            for _ = 1, Config.STARTING_HAND_SIZE do
                table.insert(State.players.player1.hand, BID_CHEAP)
                table.insert(State.players.player2.hand, BID_RICH)
            end
            local deck1 = #State.players.player1.deck
            local deck2 = #State.players.player2.deck

            Phases.start_game()

            assert.are.equal(
                Config.STARTING_HAND_SIZE - 1,
                #State.players.player1.hand,
                "the resume dealt a second full hand on top of the restored one"
            )
            assert.are.equal(
                Config.STARTING_HAND_SIZE - 1,
                #State.players.player2.hand,
                "the resume dealt a second full hand on top of the restored one"
            )
            assert.are.equal(deck1, #State.players.player1.deck, "the resume drew from player1's deck")
            assert.are.equal(deck2, #State.players.player2.deck, "the resume drew from player2's deck")
            assert.are.equal("deploy", State.current_phase)
        end)

        it("leaves already-placed terrain and husks alone (real activate)", function()
            State.placement.stage = "done"
            State.placement.completed = true
            State.terrain_pieces = { { guid = "t_p1", card_name = "Placed", footprint = square(3, 0) } }
            State.husks = { husk_1 = { guid = "husk_1", position = { -7, 1, -7 }, active = true } }

            Phases.start_game()

            assert.are.equal(1, #State.terrain_pieces, "re-entry wiped State.terrain_pieces")
            assert.are.equal(1, husk_count(), "re-entry wiped State.husks")
            assert.are.equal("deploy", State.current_phase)
        end)

        it("refuses to do anything while placement is still in flight", function()
            local calls = count_activate_calls()
            State.placement.stage = "terrain_1"
            State.placement._activated = true
            State.placement.completed = false

            Phases.start_game()

            assert.are.equal(0, calls(), "an in-flight placement must not be re-activated")
            assert.are.same({}, decisions, "a re-entry mid-placement must not restart the mulligan")
            assert.are.equal("setup", State.current_phase)

            -- ...but REFUSED must not mean ABANDONED. The refusal branch owns
            -- the continuation the reload destroyed, so finishing placement by
            -- hand still runs the rest of setup. Asserting only the refusal
            -- above is the "blocked, but is it still reachable?" hole.
            Events.fire("on_placement_complete", {})

            assert.are.equal("mulligan", decisions[1], "the refusal consumed the only continuation")
            assert.are.equal("deploy", State.current_phase)
        end)

        -- =============================================================
        -- The reload the guard above does NOT survive on its own.
        --
        -- State.placement is deep-copied by state.lua, so `stage`, `turn`,
        -- `_activated` and `completed` all come back. The Events subscription
        -- registered INSIDE Placement.activate does not: it is the one
        -- placement listener with no module-load registration
        -- (Placement._register_event_handlers, placement.lua:694, puts the
        -- husk-halo pair back; nothing puts this one back).
        -- =============================================================
        it("re-arms the continuation when the reload lands mid-placement", function()
            Phases.start_game()
            drop_terrain("t_p2", -3, 0) -- one tile down, then the lights go out

            -- THE RELOAD.
            Events.off("placement:activate_callback")
            -- main.lua re-raises setup_ready (pending_decision is not
            -- serialized) -> Setup.commit_start_game -> Phases.start_game.
            Phases.start_game()

            -- The gate still refuses, and placement keeps every bit of progress.
            assert.are.equal("terrain_1", State.placement.stage)
            assert.are.equal(1, #State.terrain_pieces)
            assert.are.same({ ROLL, ROLL }, decisions, "the re-entry must not re-roll or restart the mulligan")

            -- The player finishes placing by hand, exactly as they would have.
            drop_terrain("t_p1", 3, 0)
            drop_husk("husk_1", -7, -7)
            drop_husk("husk_2", 7, -7)
            drop_husk("husk_3", -7, 7)
            drop_husk("husk_4", 7, 7)

            assert.are.equal("deploy", State.current_phase, "the reload stranded the game in setup")
            assert.are.same({
                ROLL,
                ROLL,
                "mulligan",
                "mulligan",
                "setup_bid",
                "setup_bid",
                "setup_bid_choice",
                "deployment_zone_choice",
            }, decisions)
            assert.are.equal(Config.STARTING_HAND_SIZE - 1, #State.players.player1.hand, "no hand was ever dealt")
        end)

        it("puts the placement banner back, so the refusal leaves something on the HUD", function()
            Phases.start_game()
            drop_terrain("t_p2", -3, 0)
            Events.off("placement:activate_callback")
            Phases.start_game()

            local started = 0
            for _, entry in ipairs(timeline) do
                if entry == "placement_started" then
                    started = started + 1
                end
            end
            assert.are.equal(2, started, "the refusal branch must re-raise on_placement_started")
        end)

        it("re-arms exactly once across two reloads", function()
            Phases.start_game()
            drop_terrain("t_p2", -3, 0)
            Events.off("placement:activate_callback")
            Phases.start_game()
            -- A second reload does NOT clear the listener the first re-entry
            -- armed (a real reload would, but a re-entry with no reload -- two
            -- clicks of START GAME -- does not), so the re-arm has to displace
            -- its own handler rather than stack a second one. Events.on appends
            -- unconditionally and does not dedupe on source_id.
            Phases.start_game()

            drop_terrain("t_p1", 3, 0)
            drop_husk("husk_1", -7, -7)
            drop_husk("husk_2", 7, -7)
            drop_husk("husk_3", -7, 7)
            drop_husk("husk_4", 7, 7)

            local mulligans = 0
            for _, d in ipairs(decisions) do
                if d == "mulligan" then
                    mulligans = mulligans + 1
                end
            end
            assert.are.equal(2, mulligans, "the continuation ran more than once")
            assert.are.equal("deploy", State.current_phase)
        end)
    end)
end)
