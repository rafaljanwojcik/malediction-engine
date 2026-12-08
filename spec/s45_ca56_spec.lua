-- S45 / CA-56 -- THE HUSK SPAWNS BEFORE THE RELIC CARD IS PHYSICALLY RETURNED.
--
-- `Combat.lose_relic_on_defeat` has two halves that must agree, and they live in
-- different layers:
--
--   * the LOGICAL return -- `table.insert(State.relic_deck, relic_name)`, which
--     is NOT in combat.lua at all. It is a tail of `Endgame.spawn_husk`;
--   * the PHYSICAL return -- `Bridge.return_relic_to_deck(relic_guid)`, which
--     rebuilds the real deck object with the relic Card appended at the bottom.
--
-- Before S45 the PHYSICAL half ran first. That is safe only if the logical half
-- cannot refuse, and it can: `Endgame.spawn_husk` returns nil WITHOUT pushing the
-- name when `Placement.spawn_husk_at` finds `State.husk_tray` populated and every
-- husk in it already in `State.husks` (it prints "[Engine] Husk spawn aborted: no
-- free husk in tray. No husk spawned and the relic was NOT returned to the
-- deck."). On that
-- arm the physical deck held a relic the engine list lacked, and the two decks
-- disagreed by one card for the REST OF THE GAME -- every later
-- `Endgame.draw_from_relic_deck` / `refill_relic_display` read off by one. S44 hit
-- it live driving a seeded relic carrier.
--
-- ⚠️ THE ABORT IS NARROW, and the narrowness is why this survived every existing
-- test. `Endgame.spawn_husk` does NOT refuse on an EMPTY tray -- headless
-- (`State.husk_tray` nil or `{}`, which is what `State.init()` leaves) it spawns a
-- logical husk with `guid = nil` and pushes the name as usual. So the whole of
-- spec/combat_spec.lua's "relic card GUID on carrier defeat" block, and every
-- relic example in spec/endgame_spec.lua, runs down the arm where the order
-- cannot matter. ONLY "tray populated AND every husk in use" aborts, and no spec
-- built that fixture. Hence this file.
--
-- RULING R-S45-2: HUSK FIRST. Spawn the husk, and mirror it physically only once
-- `Endgame.spawn_husk` has actually returned an id. When it refuses, leave the
-- relic card where it is (under the dead carrier's card slot), change nothing in
-- either deck, and say so in one line naming the relic and the carrier -- a
-- recoverable, visible, one-card mess beats a silent permanent desync.
-- `effects/legacies.lua`'s Everlasting Heart already had this order.
--
-- WHAT IS MEASURED HERE, and why the spy is shaped the way it is: the defect is
-- an ORDER defect, so a spy that records only "was I called, and with what GUID"
-- is blind to it. `Bridge.return_relic_to_deck` is stubbed to record, AT CALL
-- TIME, the number of entries in `State.husks` and the TAIL of
-- `State.relic_deck`. Under the fixed order both are already settled when the
-- physical move is dispatched; under the old order both read empty. That is the
-- only assertion in this file that can tell the two orders apart.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("endgame")
require("phases")
require("terrain")
require("placement")
require("bridge")
-- The SECOND site of this defect (see the last describe). Loading it here rather
-- than adding a husk-tray fixture to spec/effects/legacies_spec.lua keeps both
-- halves of CA-56 in one file, and that file has no `Placement` -- which is the
-- module whose tray check is the only thing that can make `Endgame.spawn_husk`
-- refuse.
require("effects.legacies")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S45 CA-56: the husk spawns before the relic card is physically returned", function()
    local RELIC = "S45 Reliquary" -- card_type = "relic"
    local ITEM = "S45 Buckler" -- a plain attachment, occupying slot 1
    local BEARER_CARD = "Arcane Sentinel" -- a REAL unit row, so the equip gates read something

    ---Every `Bridge.return_relic_to_deck` call, in order. Each entry carries the
    ---state the call was dispatched AGAINST, not just its argument -- see the
    ---header: this is what makes the order observable.
    ---@type table[]
    local returns

    ---Every printToAll line, in order.
    ---@type string[]
    local said

    ---GUID -> live object. Strict: the shared mock answers EVERY guid with a
    ---fresh throwaway, which would silently enable the standee branch inside
    ---`lose_relic_on_defeat` for guids that are not on any table.
    ---@type table<string, table>
    local objects

    ---@return integer
    local function husk_count()
        local n = 0
        for _ in pairs(State.husks) do
            n = n + 1
        end
        return n
    end

    ---@return string|nil the last card pushed to the logical relic deck
    local function relic_deck_tail()
        return State.relic_deck[#State.relic_deck]
    end

    ---@param needle string
    ---@return string|nil the first line containing `needle`
    local function said_matching(needle)
        for _, line in ipairs(said) do
            if line:find(needle, 1, true) then
                return line
            end
        end
        return nil
    end

    ---A dead relic carrier: ITEM bound in slot 1, RELIC bound in slot 2, so an
    ---implementation that reads `attachment_guids[1]` is caught rather than
    ---accidentally right (the shape spec/combat_spec.lua:1589 uses).
    ---@return table unit
    local function dead_carrier()
        State.add_test_unit({
            unit_id = "u1",
            owner = "player1",
            card_name = BEARER_CARD,
            health = 0,
            position = { 4, 1, 6 },
            attachments = { ITEM, RELIC },
        })
        State.units["u1"].attachment_guids = { "s45_item_guid", "s45_relic_guid" }
        return State.units["u1"]
    end

    ---Fill the tray with `n` husk standees and put EVERY ONE of them in use, the
    ---only fixture on which `Endgame.spawn_husk` refuses.
    ---
    ---Built to match `Placement.spawn_husk_at` exactly (placement.lua:2419-2438):
    ---`in_use` is keyed by `husk.guid` over `pairs(State.husks)`, and a tray guid
    ---is free only when it is absent from that set. So each tray guid needs a
    ---`State.husks` entry CARRYING IT as `.guid` -- an entry with no guid (which
    ---is what a headless spawn mints) would leave the tray husk free.
    ---@param n integer
    local function exhaust_husk_tray(n)
        State.husk_tray = {}
        for i = 1, n do
            local guid = "s45_tray_husk_" .. i
            State.husk_tray[guid] = { position = { x = 20, y = 1, z = i }, rotation_y = 0 }
            State.add_test_husk({ husk_id = "s45_live_husk_" .. i, guid = guid })
        end
    end

    ---PRECONDITION probe. Asserts the fixture really is the refusing one BEFORE
    ---the example under test looks at anything -- a tray fixture that does NOT
    ---abort makes every "nothing happened" assertion below pass vacuously.
    ---Restores `State.relic_deck` and the husk count afterwards so the probe
    ---leaves no trace, and clears `said` so the probe's own Endgame beacon cannot
    ---be mistaken for the Combat one.
    local function assert_spawn_husk_refuses()
        local deck_before = #State.relic_deck
        local husks_before = husk_count()
        local probe = Endgame.spawn_husk({ 0, 1, 0 }, "S45 precondition probe")
        assert.is_nil(probe, "PRECONDITION: Endgame.spawn_husk must REFUSE on an exhausted tray")
        assert.are.equal(
            deck_before,
            #State.relic_deck,
            "PRECONDITION: a refused spawn pushes nothing to the logical relic deck"
        )
        assert.are.equal(husks_before, husk_count(), "PRECONDITION: a refused spawn adds no husk")
        said = {}
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Terrain.reset()
        Combat.reset()

        State.current_phase = "action"
        State.players.player1.mastery = 20
        State.players.player2.mastery = 20

        returns = {}
        Bridge.return_relic_to_deck = function(guid)
            table.insert(returns, {
                guid = guid,
                husks = husk_count(),
                deck_len = #State.relic_deck,
                deck_tail = relic_deck_tail(),
            })
            return true
        end
        Bridge.move_attachment_card_to_discard = function()
            return true
        end

        _G.CARD_DB[ITEM] = { card_type = "attachment", name = ITEM, rank = "basic", echo_cost = 1, skills = {} }
        -- ⚠️ `rank` / `echo_cost` are NOT on any real relic row (`Umbral Cloak`,
        -- lua/cards.lua, has `card_type`, `name`, `skills` only). Nothing here reads
        -- either -- `lose_relic_on_defeat` tests `card_type == "relic"` and nothing
        -- else -- so they cannot move a result; drop them if a relic gate is ever
        -- written against `rank`, or this fixture will hand it a fake pass.
        _G.CARD_DB[RELIC] = { card_type = "relic", name = RELIC, rank = "unique", echo_cost = 5, skills = {} }

        objects = {}
        _G.getObjectFromGUID = function(guid)
            return objects[guid]
        end
        _G.getAllObjects = function()
            return {}
        end

        said = {}
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end
    end)

    after_each(function()
        _G.CARD_DB[ITEM] = nil
        _G.CARD_DB[RELIC] = nil
    end)

    -- =========================================================
    -- The abort arm -- THE defect. Nothing physical may move.
    -- =========================================================
    describe("the husk spawn refuses (tray populated, every husk in use)", function()
        it("does not physically return the relic, and changes neither deck", function()
            exhaust_husk_tray(4)
            assert_spawn_husk_refuses()

            local unit = dead_carrier()
            local husks_before = husk_count()

            local lost = Combat.lose_relic_on_defeat("u1", unit)

            assert.is_true(lost, "a relic carrier was still carrying a relic -- the defeat is still a relic loss")
            assert.are.equal(
                0,
                #returns,
                "the PHYSICAL return must not run when the LOGICAL push was refused -- "
                    .. "that is the desync (got: "
                    .. tostring(returns[1] and returns[1].guid)
                    .. ")"
            )
            assert.are.equal(0, #State.relic_deck, "the logical relic deck is unchanged")
            assert.are.equal(husks_before, husk_count(), "no husk was added")
        end)

        it("still charges the owner the §11 mastery penalty -- a defeat is a defeat", function()
            exhaust_husk_tray(4)
            assert_spawn_husk_refuses()
            local unit = dead_carrier()

            Combat.lose_relic_on_defeat("u1", unit)

            assert.are.equal(
                20 - Config.RELIC_CARRIER_MASTERY_PENALTY,
                State.players.player1.mastery,
                "the husk is what failed, not the defeat -- the owner still loses the relic-carrier penalty"
            )
        end)

        it("names the relic, its card and the carrier in one recoverable-state line", function()
            exhaust_husk_tray(4)
            assert_spawn_husk_refuses()
            local unit = dead_carrier()

            Combat.lose_relic_on_defeat("u1", unit)

            -- ⚠️ MATCH ON THE `[Combat]` PREFIX. TWO lines say "Husk spawn
            -- aborted" on this arm: `Endgame.spawn_husk`'s own pre-existing
            -- "[Engine] Husk spawn aborted: no free husk in tray…" (which names
            -- neither the relic nor the carrier — it cannot, it was handed a
            -- name and a position only), and the new Combat one. An unprefixed
            -- search finds the Engine line first and then fails on the relic
            -- name, which is exactly what it did before this comment existed.
            local line = said_matching("[Combat] Husk spawn aborted")
            assert.is_not_nil(
                line,
                "the abort must be reported by Combat, naming what is where -- lines seen: "
                    .. table.concat(said, " | ")
            )
            assert.is_not_nil(line:find(RELIC, 1, true), "the line names the relic: " .. tostring(line))
            assert.is_not_nil(line:find("s45_relic_guid", 1, true), "the line names its card GUID: " .. tostring(line))
            assert.is_not_nil(line:find("u1", 1, true), "the line names the carrier: " .. tostring(line))

            -- 🔴 AND IT MUST NOT TELL THE PLAYER TO PUT THE CARD BACK. The first
            -- cut of this line ended "Free a husk (Endgame.remove_husk) and return
            -- it by hand", which is wrong twice: `Endgame.remove_husk` is exposed by
            -- no chat command (so R-S45-2's "recoverable" promise named a lever the
            -- audience cannot pull), and a player who drops the card into the deck
            -- box makes the physical deck hold a relic `State.relic_deck` lacks --
            -- the CA-56 desync itself, now player-inflicted and silent.
            assert.is_nil(
                line:find("return it by hand", 1, true),
                "on this arm NEITHER deck moved: returning the card by hand RECREATES CA-56: " .. tostring(line)
            )
            assert.is_nil(
                line:find("Endgame.remove_husk", 1, true),
                "a chat line must not name a Lua function nobody can call: " .. tostring(line)
            )
            assert.is_not_nil(
                line:find("Claim a relic from a husk", 1, true),
                "it must name the action a seat CAN take: " .. tostring(line)
            )
            assert.is_not_nil(
                line:find("no engine list", 1, true),
                "and say what state the relic is in: " .. tostring(line)
            )

            assert.is_not_nil(
                said_matching("[Engine] Husk spawn aborted"),
                "Endgame's own beacon is unchanged -- the Combat line ADDS the relic/carrier detail, "
                    .. "it does not replace the upstream report"
            )
        end)

        it("does not print the 'Returning relic' beacon for a move it did not make", function()
            exhaust_husk_tray(4)
            assert_spawn_husk_refuses()
            local unit = dead_carrier()
            -- S193 (online fix 5.2): beacons on, so the absence below is not vacuous.
            Config.DEBUG_BEACONS = true

            Combat.lose_relic_on_defeat("u1", unit)

            assert.is_nil(
                said_matching("Returning relic"),
                "the physical-move beacon must not announce a move that was suppressed"
            )
        end)
    end)

    -- =========================================================
    -- The ordinary arm -- the husk is already settled when the card flies.
    -- =========================================================
    describe("the husk spawn succeeds", function()
        it("dispatches the physical return exactly once, AFTER the husk and the logical push", function()
            State.husk_tray = { s45_free_husk = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            local unit = dead_carrier()

            local lost = Combat.lose_relic_on_defeat("u1", unit)

            assert.is_true(lost)
            assert.are.equal(1, #returns, "the relic card is walked to the deck exactly once")
            assert.are.equal("s45_relic_guid", returns[1].guid, "by the GUID bound at the RELIC's own index")
            assert.are.equal(
                1,
                returns[1].husks,
                "the husk entry ALREADY existed when the card was dispatched (0 = the pre-S45 order)"
            )
            assert.are.equal(
                RELIC,
                returns[1].deck_tail,
                "the relic name was ALREADY at the logical deck bottom when the card was dispatched "
                    .. "(nil = the pre-S45 order)"
            )
            assert.are.equal(RELIC, relic_deck_tail(), "and it is still there afterwards")
            assert.are.equal(1, husk_count(), "exactly one husk for the one dead carrier")
        end)

        it("keeps the 'Returning relic' beacon text unchanged", function()
            State.husk_tray = { s45_free_husk = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            local unit = dead_carrier()
            -- S193 (online fix 5.2): the GUID beacon prints only with DEBUG_BEACONS.
            Config.DEBUG_BEACONS = true

            Combat.lose_relic_on_defeat("u1", unit)

            local line = said_matching("Returning relic")
            assert.is_not_nil(line, "lines seen: " .. table.concat(said, " | "))
            assert.is_not_nil(line:find("to deck on carrier defeat", 1, true), tostring(line))
        end)

        it("keeps the unbound-relic orphan beacon, and returns nothing, when no GUID names a card", function()
            State.husk_tray = { s45_free_husk = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            local unit = dead_carrier()
            -- The pre-S27 shape: a relic in the list with no card behind it.
            unit.attachment_guids = { "s45_item_guid", "" }
            unit.relic_card_guid = nil

            Combat.lose_relic_on_defeat("u1", unit)

            assert.are.equal(0, #returns, "no GUID means no card to return -- do not guess")
            assert.is_not_nil(said_matching("orphaned"), "lines seen: " .. table.concat(said, " | "))
            assert.are.equal(
                RELIC,
                relic_deck_tail(),
                "the husk spawned and the NAME still reached the deck -- only the card is missing"
            )
        end)
    end)

    -- =========================================================
    -- The S44 banish shape: the caller names the relic, and nobody is punished.
    -- =========================================================
    describe("opts.relic + penalty = false (Deadly Bargain's banish AND Decree's refused relic)", function()
        ---The banish path has already STRIPPED the kit by the time it knows a
        ---Spirit did not take the relic, so `unit.attachments` is empty and only
        ---the caller's snapshot entry names the relic.
        ---
        ---S45 added a SECOND caller of exactly this shape in the same commit --
        ---Decree of Valcaris' refused relic (`effects/spells.lua`, R-S45-1) -- so
        ---both arms ride on this block. The one difference is at the caller, not
        ---here: Decree passes its husk position through
        ---`Endgame.free_husk_position_near` because its square is still occupied.
        ---@return table unit
        local function stripped_carrier()
            State.add_test_unit({
                unit_id = "u2",
                owner = "player1",
                card_name = BEARER_CARD,
                health = 0,
                position = { 7, 1, 2 },
                attachments = {},
            })
            State.units["u2"].attachment_guids = {}
            return State.units["u2"]
        end

        it("keeps the husk-first order and charges no penalty", function()
            State.husk_tray = { s45_free_husk = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            local unit = stripped_carrier()

            local lost = Combat.lose_relic_on_defeat("u2", unit, nil, {
                penalty = false,
                relic = { name = RELIC, guid = "s45_snapshot_guid" },
            })

            assert.is_true(lost)
            assert.are.equal(20, State.players.player1.mastery, "a banish is not a defeat -- no §11 penalty")
            assert.are.equal(1, #returns)
            assert.are.equal("s45_snapshot_guid", returns[1].guid, "by the GUID the caller's snapshot carried")
            assert.are.equal(1, returns[1].husks, "husk first (0 = the pre-S45 order)")
            assert.are.equal(RELIC, returns[1].deck_tail, "logical push first (nil = the pre-S45 order)")
        end)

        it("suppresses the physical return on the abort arm too, and still charges no penalty", function()
            exhaust_husk_tray(4)
            assert_spawn_husk_refuses()
            local unit = stripped_carrier()

            local lost = Combat.lose_relic_on_defeat("u2", unit, nil, {
                penalty = false,
                relic = { name = RELIC, guid = "s45_snapshot_guid" },
            })

            assert.is_true(lost)
            assert.are.equal(0, #returns, "the banish's relic must not reach the physical deck alone either")
            assert.are.equal(0, #State.relic_deck)
            assert.are.equal(20, State.players.player1.mastery)
            assert.is_not_nil(said_matching("[Combat] Husk spawn aborted"), "lines seen: " .. table.concat(said, " | "))
        end)

        it("carries the caller's event word into the abort line and the no-GUID line", function()
            -- The remaining two of the three lines `opts.event_label` reaches. The
            -- "Returning relic" line is covered on the real callers
            -- (spec/s44_ca51_ca53_spec.lua's banish, spec/s45_ca55_spec.lua's return
            -- to hand) and its DEFAULT by "keeps the 'Returning relic' beacon text
            -- unchanged" above -- which is why the default must stay exactly
            -- "defeat".
            exhaust_husk_tray(4)
            assert_spawn_husk_refuses()
            local unit = stripped_carrier()

            Combat.lose_relic_on_defeat("u2", unit, nil, {
                penalty = false,
                relic = { name = RELIC, guid = "s45_snapshot_guid" },
                event_label = "banish",
            })

            local abort = said_matching("[Combat] Husk spawn aborted")
            assert.is_not_nil(abort, "lines seen: " .. table.concat(said, " | "))
            assert.is_not_nil(abort:find("carrier banish", 1, true), tostring(abort))

            -- Now the no-GUID arm, on a tray that lets the husk spawn.
            State.husks = {}
            State.husk_tray = { s45_free_husk = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            said = {}
            Combat.lose_relic_on_defeat("u2", unit, nil, {
                penalty = false,
                relic = { name = RELIC },
                event_label = "banish",
            })

            local orphan = said_matching("orphaned")
            assert.is_not_nil(orphan, "lines seen: " .. table.concat(said, " | "))
            assert.is_not_nil(orphan:find("left play (banish)", 1, true), tostring(orphan))
            assert.is_nil(orphan:find("defeated with relic", 1, true), "a banish is not a defeat: " .. tostring(orphan))
        end)
    end)

    -- =========================================================
    -- THE SECOND SITE. `Combat.lose_relic_on_defeat` was not the only place that
    -- spawned a husk for a relic and then mirrored the card physically: the
    -- Everlasting Heart's handler did too, until S220. Since S220 the Heart's
    -- carrier is defeated by Combat.process_defeat, so its husk and relic
    -- return ARE `lose_relic_on_defeat`'s; these examples pin that the gate
    -- still holds on that route (one site now, not two).
    -- =========================================================
    describe("Everlasting Heart (the same ordering, the same abort)", function()
        ---The Heart's carrier, at 0 HP with the Heart bound to a card.
        ---
        ---`CARD_DB["Everlasting Heart"]` is the REAL relic row (lua/cards.lua) --
        ---not injected -- so the defeat's own `card_type` reads see what live play
        ---sees; the bearer is the same real unit row the rest of this file uses.
        ---@return string unit_id
        local function heart_carrier()
            State.add_test_unit({
                unit_id = "u3",
                owner = "player1",
                card_name = BEARER_CARD,
                health = 0,
                position = { 2, 1, 9 },
                attachments = { "Everlasting Heart" },
            })
            State.units["u3"].attachment_guids = { "s45_heart_card" }
            State.units["u3"].relic_card_guid = "s45_heart_card"
            assert.are.equal(
                "relic",
                CARD_DB["Everlasting Heart"] and CARD_DB["Everlasting Heart"].card_type,
                "PRECONDITION: the real Everlasting Heart row is a relic"
            )
            return "u3"
        end

        it("🔴 CA-56 in its second site: an aborted husk suppresses the physical return here too", function()
            -- MEASURED in review (lens 2 MAJOR-2): this site already had the
            -- husk-first ORDER, and combat.lua's new comment pointed at it as the
            -- precedent -- but it DISCARDED `Endgame.spawn_husk`'s return value and
            -- flew the Heart card into the physical deck unconditionally. So after
            -- CA-56 was "closed" in combat.lua, the identical desync was still
            -- shipping one file over, reachable by exactly the same tray state.
            exhaust_husk_tray(4)
            assert_spawn_husk_refuses()
            local uid = heart_carrier()

            Combat.process_defeat(uid, nil, function() end)

            assert.is_nil(State.units[uid], "PRECONDITION: the carrier was defeated off the table")
            assert.are.same(
                { BEARER_CARD },
                State.players.player1.hand,
                "PRECONDITION: and its card still reached the hand -- only the RELIC halves are gated"
            )
            assert.are.equal(
                0,
                #returns,
                "the Heart card must not fly to the physical deck when the logical push was refused (got: "
                    .. tostring(returns[1] and returns[1].guid)
                    .. ")"
            )
            assert.are.equal(0, #State.relic_deck, "and the logical deck is unchanged, as combat.lua's arm leaves it")
            -- S220: the abort is reported by the one site that spawns husks.
            local line = said_matching("[Combat] Husk spawn aborted")
            assert.is_not_nil(line, "the abort is reported by the site that made it: " .. table.concat(said, " | "))
            assert.is_not_nil(line:find("Everlasting Heart", 1, true), tostring(line))
            assert.is_not_nil(line:find("s45_heart_card", 1, true), "the line names the card GUID: " .. tostring(line))
            assert.is_not_nil(line:find(uid, 1, true), "and the carrier: " .. tostring(line))
        end)

        it("the control: with a free husk the Heart card still flies to the deck", function()
            -- Without this the gate above could be satisfied by a site that never
            -- returns the card at all, which is a different defect.
            State.husk_tray = { s45_free_husk = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            local uid = heart_carrier()

            Combat.process_defeat(uid, nil, function() end)

            assert.are.equal(1, #returns, "the ordinary arm is untouched")
            assert.are.equal("s45_heart_card", returns[1].guid)
            assert.are.equal("Everlasting Heart", relic_deck_tail(), "and the name is at the deck bottom")
            assert.are.equal(
                1,
                returns[1].husks,
                "husk first here as well (0 = the card was dispatched before the spawn settled)"
            )
            assert.is_nil(said_matching("Husk spawn aborted"), "nothing was aborted")
        end)
    end)

    -- =========================================================
    -- The headless fallback arm: no Endgame module at all.
    -- =========================================================
    describe("no Endgame module (the on_husk_spawn_needed fallback)", function()
        it("fires the event and returns the card unconditionally, as before S45", function()
            State.husk_tray = { s45_free_husk = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            local unit = dead_carrier()

            local needed = {}
            Events.on("on_husk_spawn_needed", function(data)
                table.insert(needed, data)
            end, { source_id = "s45_ca56_fallback_watch" })

            local saved_endgame = _G.Endgame
            _G.Endgame = nil
            local ok, err = pcall(function()
                return Combat.lose_relic_on_defeat("u1", unit)
            end)
            _G.Endgame = saved_endgame

            assert.is_true(ok, "the fallback arm must not throw: " .. tostring(err))
            assert.are.equal(1, #needed, "the event is the only husk request this arm can make")
            assert.are.equal(RELIC, needed[1].relic_name)
            assert.are.equal(
                1,
                #returns,
                "an event cannot report a refusal, so there is nothing to condition on -- mirror unconditionally"
            )
            assert.are.equal("s45_relic_guid", returns[1].guid)
            assert.is_nil(said_matching("[Combat] Husk spawn aborted"), "nothing was aborted -- do not cry abort here")
        end)
    end)
end)
