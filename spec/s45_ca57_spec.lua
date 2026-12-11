-- S45 / CA-57: the relic display and the relic deck scan must resolve a card's
-- name by CardID, not by Nickname.
--
-- MEASURED LIVE 2026-09-26, on a fresh game driven through the mod's own
-- startup chain: EVERY relic card in the mod carries an EMPTY Nickname. A
-- relic's name is recoverable only from `getData().CardID` through
-- `Config.map_card_id` (the generated CARD_ID_MAP).
--
-- `Bridge.discover_relic_display` named each in-footprint candidate with
-- `obj.getName()` and required the result non-empty, so it found ZERO display
-- cards. Consequences, all observed:
--   * the "physical becomes the source of truth" branch (gated on
--     `#found == Config.RELIC_DISPLAY_SIZE`) never ran, so `State.relic_display`
--     and `State.relic_deck` kept `Endgame.init_relic_deck`'s logical shuffle --
--     the engine read Fang of the Damned / Trapjaw Chain / Tempest Scepter /
--     Umbral Cloak while the table showed Martyr's Vexillum / Boots of Celerity
--     / Ring of Time / Veilpiercer;
--   * `State.relic_display_guids` and `State.relic_display_slots` stayed empty,
--     so `Endgame.claim_relic`'s display arm found no `relic_card_guid` and
--     `Bridge.attach_relic_to_unit` never ran -- the claimed relic card stayed
--     in the display;
--   * `Bridge.show_relic_display_buttons`' getName fallback painted nothing, and
--     `Bridge.refill_relic_display_slot`'s callback bound nothing.
--
-- 🔴 THE FIXTURE IS THE POINT, and it is why this defect survived. Every card
-- below answers `getName() == ""` and `getNickname() == ""`, exactly as the
-- mod's relic cards do. A fixture that handed its cards nicknames would pass
-- against the BROKEN code and measure nothing at all.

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
require("terrain")
require("placement")
require("endgame")
require("phases")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
    State.init()
    -- Events and the registry are process-global across spec files, and the claim
    -- examples below fire `on_relic_claimed` and equip attachments for real.
    Events.reset()
    EffectRegistry.reset()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S45 CA-57: relic display/deck names resolve by CardID", function()
    local DECK_GUID = "rdeck01"
    -- The relic deck's live home (bridge.lua's scan comment: x = -17, z = -7).
    local DECK_X, DECK_Y, DECK_Z = -17, 1.5, -7

    -- Real relic CardIDs, read out of lua/card_id_map.lua. The first test
    -- asserts every one of them still maps through Config.map_card_id, so this
    -- file cannot pass on an invented id.
    local VEXILLUM = 14200 -- Martyr's Vexillum
    local BOOTS = 14600 -- Boots of Celerity
    local RING = 13600 -- Ring of Time
    local VEILPIERCER = 13700 -- Veilpiercer
    local CLOAK = 13900 -- Umbral Cloak
    local CHAIN = 14500 -- Trapjaw Chain

    -- The live display layout Setup produces: four cards in a column on the
    -- deck's +z side, aligned in x, at z = deck_z + {3, 6, 9, 12}.
    local DISPLAY_Z = { DECK_Z + 3, DECK_Z + 6, DECK_Z + 9, DECK_Z + 12 }

    ---The mod's own relic sheet URL, dumped out of `Mods/Workshop/3408533548.json`
    ---(all 15 relic rows carry a steamusercontent face). It is here because
    ---`Config.map_card_id` returns NIL for any card whose `CustomDeck` sheet FaceURL
    ---contains `cardeio-images` -- the Deck-Importer guard, and the one field that
    ---decides whether a real card resolves at all. A fixture with no `CustomDeck`
    ---never exercises that guard, so green on it was not evidence that a live relic
    ---resolves (S45 review, lens 3 MINOR-5).
    local RELIC_FACE_URL = "https://steamusercontent-a.akamaihd.net/ugc/relic_sheet/"

    ---An importer card's face, for the negative side of the same guard.
    local IMPORTER_FACE_URL = "https://cardeio-images.s3.amazonaws.com/some-card.png"

    ---One physical relic Card. `name` defaults to "" -- the mod's real state.
    ---@param opts table {guid, card_id, name, x, z, on_button, face_url}
    local function relic_card(opts)
        local o = {
            guid = opts.guid,
            type = "Card",
            getName = function()
                return opts.name or ""
            end,
            getNickname = function()
                return opts.name or ""
            end,
            getPosition = function()
                return { x = opts.x or DECK_X, y = 1.05, z = opts.z or DECK_Z }
            end,
        }
        if opts.card_id then
            o._card_id = opts.card_id
            -- The shared mock's getData() only ever answers CardID; a relic card in
            -- the mod also carries the CustomDeck sheet the importer guard reads.
            local card_id, face = opts.card_id, opts.face_url or RELIC_FACE_URL
            o.getData = function()
                return {
                    CardID = card_id,
                    CustomDeck = { ["145"] = { FaceURL = face, BackURL = face, NumWidth = 10, NumHeight = 7 } },
                }
            end
        end
        if opts.on_button then
            o.createButton = opts.on_button
        end
        return _tts_mock.make_object(o)
    end

    ---The relic deck box. `rows` become its ContainedObjects verbatim.
    ---`on_take` (optional) replaces takeObject.
    local function relic_deck(rows, on_take)
        local o = {
            guid = DECK_GUID,
            type = "Deck",
            _contained_objects = rows or {},
            getPosition = function()
                return { x = DECK_X, y = DECK_Y, z = DECK_Z }
            end,
        }
        if on_take then
            o.takeObject = on_take
        end
        return _tts_mock.make_object(o)
    end

    ---Point the TTS globals and Config at this table.
    local function install(cards, deck)
        local by_guid = { [DECK_GUID] = deck }
        local all = { deck }
        for _, c in ipairs(cards) do
            by_guid[c.guid] = c
            table.insert(all, c)
        end
        _G.getAllObjects = function()
            return all
        end
        _G.getObjectFromGUID = function(g)
            return by_guid[g]
        end
        Config.GUIDS.relic_deck_active = DECK_GUID
        return by_guid
    end

    ---The four-card display exactly as Setup lays it out: CardID only, no
    ---Nickname, no name.
    ---
    ---🔴 HANDED TO `getAllObjects()` OUT OF ORDER, on purpose (S45 review, lens 3
    ---MINOR-1). `discover_relic_display` sorts by x then z "so slot indices are
    ---deterministic across reloads", and TTS's `getAllObjects` order is not. A
    ---fixture inserted in ascending z made that sort a NO-OP: deleting it entirely
    ---left this whole file green (measured). Slot 3 also sits at a DIFFERENT x, so
    ---the x-primary key is exercised too -- it is the first term of the comparator
    ---and nothing else here would notice if it went away.
    local OFF_X = DECK_X - 1
    local function four_card_display()
        local c1 = relic_card({ guid = "c1", card_id = VEXILLUM, z = DISPLAY_Z[1] })
        local c2 = relic_card({ guid = "c2", card_id = BOOTS, z = DISPLAY_Z[2] })
        local c3 = relic_card({ guid = "c3", card_id = RING, x = OFF_X, z = DISPLAY_Z[3] })
        local c4 = relic_card({ guid = "c4", card_id = VEILPIERCER, z = DISPLAY_Z[4] })
        -- Sorted, this is {c3 (x-1), c1, c2, c4}: x first, then z.
        return { c2, c4, c1, c3 }
    end

    ---The slot the sort puts each card in, and the position it must record. Index
    ---1 is the lower x; 2..4 are the DECK_X column in ascending z.
    local SORTED = {
        { guid = "c3", name = "Ring of Time", x = OFF_X, z = DISPLAY_Z[3] },
        { guid = "c1", name = "Martyr's Vexillum", x = DECK_X, z = DISPLAY_Z[1] },
        { guid = "c2", name = "Boots of Celerity", x = DECK_X, z = DISPLAY_Z[2] },
        { guid = "c4", name = "Veilpiercer", x = DECK_X, z = DISPLAY_Z[4] },
    }

    describe("precondition: the fixture's CardIDs are real", function()
        it("every display CardID maps to a CARD_DB relic", function()
            local expected = {
                [VEXILLUM] = "Martyr's Vexillum",
                [BOOTS] = "Boots of Celerity",
                [RING] = "Ring of Time",
                [VEILPIERCER] = "Veilpiercer",
                [CLOAK] = "Umbral Cloak",
                [CHAIN] = "Trapjaw Chain",
            }
            for id, name in pairs(expected) do
                assert.are.equal(
                    name,
                    Config.map_card_id(id, nil),
                    "CardID " .. tostring(id) .. " no longer maps to " .. name .. " -- the fixture is invented"
                )
                assert.is_table(CARD_DB[name], name .. " is not in CARD_DB")
                assert.are.equal("relic", CARD_DB[name].card_type, name .. " is not a relic")
            end
        end)
    end)

    describe("Bridge.discover_relic_display", function()
        it("finds all four nickname-less display cards by CardID", function()
            local cards = four_card_display()
            install(cards, relic_deck({}))

            local found = Bridge.discover_relic_display()

            assert.are.equal(4, found, "a display of four empty-Nickname relic cards was not discovered")
        end)

        it("makes the physical display the source of truth for State.relic_display (setup only)", function()
            local cards = four_card_display()
            install(cards, relic_deck({}))
            -- Endgame.init_relic_deck's logical shuffle, which the physical
            -- table must overwrite.
            State.relic_display = { "Fang of the Damned", "Trapjaw Chain", "Tempest Scepter", "Umbral Cloak" }

            Bridge.discover_relic_display(true)

            -- In SORTED order: x first, then z.
            assert.are.same({
                "Ring of Time",
                "Martyr's Vexillum",
                "Boots of Celerity",
                "Veilpiercer",
            }, State.relic_display)
        end)

        it("binds each display card's GUID under its CardID-resolved name", function()
            local cards = four_card_display()
            install(cards, relic_deck({}))

            Bridge.discover_relic_display()

            assert.are.equal("c1", State.relic_display_guids["Martyr's Vexillum"])
            assert.are.equal("c2", State.relic_display_guids["Boots of Celerity"])
            assert.are.equal("c3", State.relic_display_guids["Ring of Time"])
            assert.are.equal("c4", State.relic_display_guids["Veilpiercer"])
        end)

        it("captures each slot's WHOLE position, in x-then-z order", function()
            local cards = four_card_display()
            install(cards, relic_deck({}))

            Bridge.discover_relic_display()

            assert.are.equal(4, #State.relic_display_slots)
            for i, expected in ipairs(SORTED) do
                -- x AND y AND z. Asserting only z left a discovery that recorded
                -- x = 0 for every slot fully green (measured), and
                -- `Bridge.refill_relic_display_slot` hands `takeObject` exactly
                -- these three numbers -- so the refilled relic walks to the middle
                -- of the board and the display keeps an empty slot.
                assert.are.same(
                    { expected.x, 1.05, expected.z },
                    State.relic_display_slots[i],
                    "slot " .. i .. " must be " .. expected.name .. "'s position, whole"
                )
            end
        end)

        it("reads State.relic_deck from CardID-only ContainedObjects rows (setup only)", function()
            local cards = four_card_display()
            install(
                cards,
                relic_deck({
                    { CardID = CLOAK },
                    { CardID = CHAIN },
                })
            )
            State.relic_deck = { "a wrong logical shuffle" }

            Bridge.discover_relic_display(true)

            assert.are.same({ "Umbral Cloak", "Trapjaw Chain" }, State.relic_deck)
        end)

        it("still resolves a card that has a Nickname but no CardID", function()
            local cards = four_card_display()
            -- Swap the fourth for a nickname-only card: the getName fallback.
            cards[4] = relic_card({ guid = "c4n", name = "Veilpiercer", z = DISPLAY_Z[4] })
            install(cards, relic_deck({}))

            local found = Bridge.discover_relic_display()

            assert.are.equal(4, found)
            assert.are.equal("c4n", State.relic_display_guids["Veilpiercer"])
        end)

        it("does not count a card whose CardID maps to nothing and whose name is empty", function()
            local cards = four_card_display()
            -- A stray unrecognised Card inside the scan footprint. If it were
            -- counted, #found would be 5 and the RELIC_DISPLAY_SIZE gate would
            -- refuse to sync the display at all.
            table.insert(cards, relic_card({ guid = "junk", card_id = 999999, z = DECK_Z + 5 }))
            install(cards, relic_deck({}))

            local found = Bridge.discover_relic_display(true)

            assert.are.equal(4, found)
            assert.is_nil(State.relic_display_guids["junk"])
            for name, guid in pairs(State.relic_display_guids) do
                assert.are_not.equal("junk", guid, "the unrecognised card was bound as " .. tostring(name))
            end
            assert.are.equal(4, #State.relic_display)
        end)

        it("does not resolve a card whose face is a carde.io importer sheet", function()
            -- The other side of `Config.map_card_id`'s importer guard, and the
            -- reason the fixtures above carry a CustomDeck at all. An importer card
            -- gets an arbitrary TTS CardID that can collide with a real mapped one
            -- (measured live 2026-09-05: an imported Warden's Lancer carried 17600 =
            -- Price of Devotion), so the guard reads the FaceURL and refuses. With
            -- no Nickname to fall back on, such a card names nothing and is not
            -- counted -- which is why a real display is unaffected: every relic
            -- sheet in the mod is a steamusercontent URL, and the relic deck is
            -- always cloned from the mod's own template even in an imported game.
            local cards = four_card_display()
            table.insert(
                cards,
                relic_card({ guid = "imported", card_id = CLOAK, z = DECK_Z + 5, face_url = IMPORTER_FACE_URL })
            )
            install(cards, relic_deck({}))

            local found = Bridge.discover_relic_display(true)

            assert.are.equal(4, found, "the importer card must not be counted as a fifth display card")
            assert.is_nil(State.relic_display_guids["Umbral Cloak"], "nor bound under the name its CardID claims")
        end)

        -- =========================================================
        -- S45 fix round: the re-sync is SETUP-ONLY, and a bad count commits
        -- nothing.
        -- =========================================================

        it("🔴 a render-time re-discovery leaves the logical lists alone, mid-claim", function()
            -- THE BLOCKER. `show_relic_display_buttons` re-discovers on every relic
            -- prompt render, one human click after a claim. At that moment the
            -- claimed card is STILL in the footprint (`setPositionSmooth` has not
            -- settled) and the refilled card is in flight at `rel_z = 0`, below
            -- RELIC_DISPLAY_SCAN_Z_MIN, with its deck row already taken. So the
            -- table shows the PRE-claim display, and a re-sync from it resurrected
            -- the claimed relic into State.relic_display -- while the claiming unit
            -- still wore it -- and deleted the refilled one from BOTH the display and
            -- the deck. A relic left engine state entirely, including snapshots.
            local cards = four_card_display()
            install(cards, relic_deck({ { CardID = CHAIN } }))
            -- The engine's post-claim view: Boots of Celerity went under a unit and
            -- Umbral Cloak was drawn into its slot and is mid-flight.
            State.relic_display = { "Ring of Time", "Martyr's Vexillum", "Umbral Cloak", "Veilpiercer" }
            State.relic_deck = { "Trapjaw Chain" }

            Bridge.discover_relic_display()

            assert.are.same(
                { "Ring of Time", "Martyr's Vexillum", "Umbral Cloak", "Veilpiercer" },
                State.relic_display,
                "the claimed relic must not come back and the in-flight refill must not vanish"
            )
            assert.are.same({ "Trapjaw Chain" }, State.relic_deck, "and the deck is the engine's, not the table's")
            -- The bindings ARE refreshed -- that is what this call is for (stale TTS
            -- wrappers). The stale entry for the claimed card is harmless because
            -- `Endgame.claim_relic` gates on `State.relic_display`, which no longer
            -- names it, and refuses with "relic not in display".
            assert.are.equal("c2", State.relic_display_guids["Boots of Celerity"])
            assert.are.equal(4, #State.relic_display_slots)
        end)

        it("keeps the slot list while a refill is in flight -- a short scan is not a short display", function()
            -- Found in a live game on the Workshop release, 2026-12-03. A relic prompt
            -- rendered after a claim: the claimed card had LEFT the footprint and its
            -- refill had not landed, so the scan found three cards while the engine's
            -- display listed four. The commit replaced the four slots with those three
            -- positions, the display list and the slot list were now one apart, and the
            -- next claim's refill was sent to a slot that still held a card. The two
            -- merged into a Deck (which the scan does not count) and neither could be
            -- claimed by click; the vacated slot stayed empty.
            local cards = four_card_display()
            install(cards, relic_deck({ { CardID = CHAIN } }))
            Bridge.discover_relic_display(true)
            assert.are.equal(4, #State.relic_display_slots)
            local vacated = { State.relic_display_slots[3][1], State.relic_display_slots[3][3] }

            -- Boots of Celerity (slot 3) was claimed and is gone from the table;
            -- Umbral Cloak was drawn into its place and is still in flight.
            local three = {}
            for _, c in ipairs(cards) do
                if c.guid ~= "c2" then
                    table.insert(three, c)
                end
            end
            install(three, relic_deck({ { CardID = CHAIN } }))
            State.relic_display = { "Ring of Time", "Martyr's Vexillum", "Umbral Cloak", "Veilpiercer" }

            local found = Bridge.discover_relic_display()

            assert.are.equal(3, found)
            assert.are.equal(4, #State.relic_display_slots, "the slot list must not shrink under a card in flight")
            assert.are.same(
                vacated,
                { State.relic_display_slots[3][1], State.relic_display_slots[3][3] },
                "slot 3 is still the place the claim vacated"
            )
            assert.are.equal("c4", State.relic_display_guids["Veilpiercer"], "the cards on the table stay bound")
            assert.are.equal("c3", State.relic_display_guids["Ring of Time"])
        end)

        it("keeps the slot list while a card it found is still sliding -- a point on a path is not a slot", function()
            -- Owner's game on the Mac, 2026-12-10. The scan can find the full count
            -- while the refill is inside the footprint but not yet at its slot.
            local cards = four_card_display()
            install(cards, relic_deck({ { CardID = CHAIN } }))
            Bridge.discover_relic_display(true)
            local before = State.relic_display_slots

            -- Boots (c2) was claimed; Umbral Cloak is flying in and is at z + 1.5.
            local now = {}
            for _, c in ipairs(cards) do
                if c.guid ~= "c2" then
                    table.insert(now, c)
                end
            end
            local flying = relic_card({ guid = "fly", card_id = CLOAK, z = DECK_Z + 1.5 })
            flying.isSmoothMoving = function()
                return true
            end
            table.insert(now, flying)
            install(now, relic_deck({ { CardID = CHAIN } }))
            State.relic_display = { "Ring of Time", "Martyr's Vexillum", "Umbral Cloak", "Veilpiercer" }

            local found = Bridge.discover_relic_display()

            assert.are.equal(4, found)
            assert.are.same(before, State.relic_display_slots, "no slot moves to a point on a flight path")
            assert.are.equal("fly", State.relic_display_guids["Umbral Cloak"], "the card in flight is still bound")
        end)

        it("keeps the bindings it HAS when it finds more cards than fit", function()
            -- Audit CA-7: nothing destroys the previous game's relic deck clone or
            -- its four display cards, so game 2 of a session scans both games' worth.
            -- `relic_display_guids` is keyed by NAME, so duplicates collide and the
            -- winner depends on getAllObjects order, and slots 5..8 would describe
            -- game 1's coordinates for `refill_relic_display_slot` to fire a fresh
            -- card at. Pre-CA-57 this was unreachable (no name resolved, so no key
            -- was ever written); CA-57 made it live, which is why the commit moved
            -- inside a count check.
            --
            -- The NON-EMPTY half of that check (S45 fix round 2, NB-2): with real
            -- bindings already in hand, half of two games' is worse than what we
            -- have, so they stay. The empty half is the example below.
            local cards = four_card_display()
            table.insert(cards, relic_card({ guid = "g1a", card_id = CLOAK, z = DECK_Z + 2 }))
            table.insert(cards, relic_card({ guid = "g1b", card_id = CHAIN, z = DECK_Z + 4 }))
            install(cards, relic_deck({}))
            State.relic_display_guids = { ["Boots of Celerity"] = "the_binding_from_setup" }
            State.relic_display_slots = { { 1, 1.05, 2 } }
            State.relic_display = { "Boots of Celerity" }
            State.relic_deck = { "Trapjaw Chain" }

            local found = Bridge.discover_relic_display(true)

            assert.are.equal(6, found, "precondition: the scan really did see two games' cards")
            assert.are.same(
                { ["Boots of Celerity"] = "the_binding_from_setup" },
                State.relic_display_guids,
                "half of two games' bindings is worse than the bindings we had"
            )
            assert.are.same({ { 1, 1.05, 2 } }, State.relic_display_slots)
            assert.are.same({ "Boots of Celerity" }, State.relic_display, "and the logical lists are untouched too")
            assert.are.same({ "Trapjaw Chain" }, State.relic_deck)
        end)

        it("binds an over-count scan ANYWAY when it holds no bindings at all -- game 2", function()
            -- 🔴 S45 fix round 2, NB-2. The arm above was written for game 2 of a
            -- session, and its own justification is false exactly there:
            -- `State.init()` -- which `Setup.reset_for_new_game` runs at the top of
            -- `Setup.start_standard` -- wipes both maps (state.lua:171-172), so in
            -- game 2 there are no old bindings to keep. Leaving them alone left
            -- them `{}` for the whole game: every display claim took the unbound
            -- arm, `Bridge.show_relic_display_buttons` fell through to its
            -- getAllObjects-by-name path over a name list that had not synced
            -- either (the sync gate is shut for #found == 8 too), and the amber
            -- CA-7 line printed on every relic prompt render. Half of two games'
            -- bindings genuinely IS better than none.
            -- (Re-review 2: on the LIVE game-2 path `Endgame.init_relic_deck`'s scan
            -- binds game 1's four BEFORE the over-count scan, so this arm is the
            -- defensive one; CA-7 stays open.)
            local cards = four_card_display()
            table.insert(cards, relic_card({ guid = "g1a", card_id = CLOAK, z = DECK_Z + 2 }))
            table.insert(cards, relic_card({ guid = "g1b", card_id = CHAIN, z = DECK_Z + 4 }))
            install(cards, relic_deck({}))
            local said = {}
            local prev_print = _G.printToAll
            _G.printToAll = function(msg)
                table.insert(said, tostring(msg))
            end
            finally(function()
                _G.printToAll = prev_print
            end)
            -- `State.init()`'s shape, which IS game 2's precondition.
            State.relic_display_guids = {}
            State.relic_display_slots = {}
            State.relic_display = { "Boots of Celerity" }
            State.relic_deck = { "Trapjaw Chain" }

            local found = Bridge.discover_relic_display(true)

            assert.are.equal(6, found, "precondition: the scan really did see two games' cards")
            assert.is_not_nil(next(State.relic_display_guids), "an empty map must be filled, not preserved")
            assert.are.equal(
                Config.RELIC_DISPLAY_SIZE,
                #State.relic_display_slots,
                "slots 5.. describe the PREVIOUS game's coordinates, and refill_relic_display_slot fires a fresh "
                    .. "card at exactly those three numbers"
            )
            -- Still not a sync: `#found ~= RELIC_DISPLAY_SIZE`, so the logical
            -- lists stay the engine's, as in the example above.
            assert.are.same({ "Boots of Celerity" }, State.relic_display)
            assert.are.same({ "Trapjaw Chain" }, State.relic_deck)
            local line = nil
            for _, msg in ipairs(said) do
                if msg:find("audit CA-7", 1, true) then
                    line = msg
                end
            end
            assert.is_not_nil(line, "lines seen: " .. table.concat(said, " | "))
            assert.is_not_nil(
                line:find("COLLIDE", 1, true),
                "the beacon has to say the name-keyed map COLLIDES on whatever duplicates it just bound, because "
                    .. "which copy survives depends on getAllObjects order: "
                    .. tostring(line)
            )
        end)

        it("still commits a display the deck ran dry on -- fewer than SIZE is legal", function()
            -- `<=`, not `==`: 15 relics, 4 slots, and every claim refills until the
            -- deck cannot. A three-card display still has to be clickable, so the
            -- bindings must commit. Only MORE than SIZE is evidence of two games.
            local cards = four_card_display()
            table.remove(cards) -- three left
            install(cards, relic_deck({}))
            State.relic_display_guids = { ["stale"] = "gone" }

            local found = Bridge.discover_relic_display()

            assert.are.equal(3, found)
            assert.is_nil(State.relic_display_guids["stale"], "the map is replaced, not merged")
            assert.are.equal(3, #State.relic_display_slots)
        end)

        it("the SETUP caller still syncs: Endgame.init_relic_deck reads the table", function()
            -- Driven through the real setup caller rather than by asserting an
            -- argument, so it goes red if that call site loses its flag.
            install(four_card_display(), relic_deck({ { CardID = CLOAK } }))

            Endgame.init_relic_deck({
                "Fang of the Damned",
                "Trapjaw Chain",
                "Tempest Scepter",
                "Umbral Cloak",
                "Ring of Time",
            })

            assert.are.same({
                "Ring of Time",
                "Martyr's Vexillum",
                "Boots of Celerity",
                "Veilpiercer",
            }, State.relic_display, "the logical shuffle is thrown away for what is actually on the table")
            assert.are.same({ "Umbral Cloak" }, State.relic_deck)
        end)
    end)

    describe("Bridge.refill_relic_display_slot", function()
        it("binds the drawn card's GUID under its CardID-resolved name", function()
            local cards = four_card_display()
            local drawn = nil
            local deck = relic_deck({ { CardID = CLOAK } }, function(params)
                drawn = relic_card({
                    guid = "refilled",
                    card_id = CLOAK,
                    x = params.position.x,
                    z = params.position.z,
                })
                if params.callback_function then
                    params.callback_function(drawn)
                end
                return drawn
            end)
            install(cards, deck)
            -- Reach the slots the honest way: discovery captures them.
            Bridge.discover_relic_display()
            assert.are.equal(4, #State.relic_display_slots, "precondition: no slot to refill")
            State.relic_display_guids = {}

            Bridge.refill_relic_display_slot(2)

            assert.is_not_nil(drawn, "precondition: takeObject never fired")
            assert.are.equal("refilled", State.relic_display_guids["Umbral Cloak"])
        end)

        -- Owner's game on the Mac, 2026-12-10: refilled relics landed on relics
        -- already lying in the display and stacked. The refill now picks a spot
        -- nothing rests on.
        describe("picks a free spot", function()
            local sent, real_wait_time

            ---A deck whose takeObject records where each card was sent and never
            ---reports a landing (no callback): the card is "in flight".
            local function flying_deck()
                return relic_deck({ { CardID = CLOAK }, { CardID = CHAIN } }, function(params)
                    table.insert(sent, { params.position.x, params.position.z })
                    return relic_card({ guid = "flying" .. #sent, card_id = CLOAK })
                end)
            end

            ---The four-card table without the cards whose guids are listed.
            local function without(cards, gone)
                local kept = {}
                for _, c in ipairs(cards) do
                    if not gone[c.guid] then
                        table.insert(kept, c)
                    end
                end
                return kept
            end

            before_each(function()
                sent = {}
                Bridge._relic_refill_reserved = {}
                -- The mock runs Wait.time at once; a reservation must outlive the call.
                real_wait_time = Wait.time
                rawset(Wait, "time", function() end)
            end)

            after_each(function()
                rawset(Wait, "time", real_wait_time)
                Bridge._relic_refill_reserved = {}
            end)

            it("goes to the spot the claimed card left, even when the slot asked for holds a card", function()
                local cards = four_card_display()
                install(cards, flying_deck())
                Bridge.discover_relic_display(true)
                -- The slot list is one off: index 2 points at the card in slot 3.
                State.relic_display_slots[2] = State.relic_display_slots[3]
                local vacated = Bridge.relic_card_spot("c1")
                assert.are.same({ x = DECK_X, y = 1.05, z = DISPLAY_Z[1], guid = "c1" }, vacated)

                Bridge.refill_relic_display_slot(2, vacated)

                assert.are.same({ { DECK_X, DISPLAY_Z[1] } }, sent)
            end)

            it("with no vacated spot, skips an occupied slot for a free one", function()
                local cards = four_card_display()
                install(cards, flying_deck())
                Bridge.discover_relic_display(true)
                -- c4 (slot 4) is gone from the table; the refill is asked for slot 2.
                install(without(cards, { c4 = true }), flying_deck())

                Bridge.refill_relic_display_slot(2)

                assert.are.same({ { DECK_X, DISPLAY_Z[4] } }, sent)
            end)

            it("keeps the slot asked for when it is free", function()
                local cards = four_card_display()
                install(cards, flying_deck())
                Bridge.discover_relic_display(true)
                install(without(cards, { c1 = true, c4 = true }), flying_deck())

                Bridge.refill_relic_display_slot(4)

                assert.are.same({ { DECK_X, DISPLAY_Z[4] } }, sent)
            end)

            it("two refills in a row do not share a spot while the first is in flight", function()
                local cards = four_card_display()
                install(cards, flying_deck())
                Bridge.discover_relic_display(true)
                install(without(cards, { c1 = true, c4 = true }), flying_deck())

                Bridge.refill_relic_display_slot(2)
                Bridge.refill_relic_display_slot(2)

                assert.are.same({ { DECK_X, DISPLAY_Z[1] }, { DECK_X, DISPLAY_Z[4] } }, sent)
            end)

            it("frees the spot again once the card has landed", function()
                local cards = four_card_display()
                local deck = relic_deck({ { CardID = CLOAK } }, function(params)
                    local card = relic_card({ guid = "landed", card_id = CLOAK })
                    params.callback_function(card)
                    return card
                end)
                install(without(cards, { c1 = true }), deck)
                State.relic_display_slots = { { DECK_X, 1.05, DISPLAY_Z[1] } }
                State.relic_display_guids = {}

                Bridge.refill_relic_display_slot(1)

                assert.are.same({}, Bridge._relic_refill_reserved)
            end)

            it("a card claimed while still flying in is replaced at the spot it was flying to", function()
                -- A bot claims within frames of a refill: the card it takes is at a
                -- point on its path, and its spot is still reserved for it.
                local cards = four_card_display()
                local in_flight = relic_card({ guid = "inbound", card_id = CLOAK, z = DECK_Z + 1.2 })
                in_flight.isSmoothMoving = function()
                    return true
                end
                local deck = relic_deck({ { CardID = CLOAK }, { CardID = CHAIN } }, function(params)
                    -- No callback: TTS calls it only when the card has landed.
                    table.insert(sent, { params.position.x, params.position.z })
                    return in_flight
                end)
                install(cards, deck)
                Bridge.discover_relic_display(true)
                local rest = without(cards, { c1 = true })
                table.insert(rest, in_flight)
                install(rest, deck)
                Bridge.refill_relic_display_slot(2)
                assert.are.same(
                    { { DECK_X, DISPLAY_Z[1] } },
                    sent,
                    "PRECONDITION: the first refill flies to c1's place"
                )
                assert.are.equal(1, #Bridge._relic_refill_reserved, "PRECONDITION: its spot is still reserved")

                Bridge.refill_relic_display_slot(2, Bridge.relic_card_spot("inbound"))

                assert.are.same({ DECK_X, DISPLAY_Z[1] }, sent[2])
            end)

            it("does not count a card that is sliding away as holding the spot", function()
                local cards = four_card_display()
                install(cards, flying_deck())
                Bridge.discover_relic_display(true)
                for _, c in ipairs(cards) do
                    if c.guid == "c1" then
                        c.isSmoothMoving = function()
                            return true
                        end
                    end
                end

                Bridge.refill_relic_display_slot(2)

                assert.are.same({ { DECK_X, DISPLAY_Z[1] } }, sent)
            end)

            it("does not use the vacated spot when another card rests on it", function()
                local cards = four_card_display()
                table.insert(cards, relic_card({ guid = "squatter", card_id = CHAIN, z = DISPLAY_Z[1] }))
                install(cards, flying_deck())
                State.relic_display_slots = {
                    { DECK_X, 1.05, DISPLAY_Z[1] },
                    { DECK_X, 1.05, DISPLAY_Z[2] + 20 },
                }

                Bridge.refill_relic_display_slot(1, { x = DECK_X, y = 1.05, z = DISPLAY_Z[1], guid = "c1" })

                assert.are.same({ { DECK_X, DISPLAY_Z[2] + 20 } }, sent)
            end)

            it("with a slot list gone wrong, finds the free place Setup dealt the display to", function()
                local cards = four_card_display()
                install(cards, flying_deck())
                Bridge.discover_relic_display(true)
                -- Every index points at Veilpiercer's card; c1's place is empty.
                local wrong = State.relic_display_slots[4]
                State.relic_display_slots = { wrong, wrong, wrong, wrong }
                install(without(cards, { c1 = true }), flying_deck())

                Bridge.refill_relic_display_slot(2)

                assert.are.same({ { DECK_X, DISPLAY_Z[1] } }, sent)
            end)

            it("a claimed card that could not be moved keeps its place; the refill goes beside the row", function()
                -- The claimer has no card to dock the relic under, so the relic card
                -- stays in the display: five cards, four places.
                install(four_card_display(), flying_deck())
                Bridge.discover_relic_display(true)
                local uid = State.add_test_unit({ unit_id = "claimer", owner = "player1", position = { 0, 1, 0 } })
                local hid = State.add_test_husk({ husk_id = "claim_husk", position = { 0.3, 1, 0.3 } })
                assert.is_true(Endgame.can_claim_relic(uid, hid).valid, "PRECONDITION: the claim is legal")

                assert.is_true(Endgame.claim_relic(uid, hid, { type = "display", relic_name = "Martyr's Vexillum" }))

                assert.are.same({ { DECK_X, DECK_Z + 15 } }, sent)
            end)

            it("falls back to the slot asked for when nothing is free", function()
                local cards = four_card_display()
                table.insert(cards, relic_card({ guid = "o1", card_id = CHAIN, z = DECK_Z + 15 }))
                table.insert(cards, relic_card({ guid = "o2", card_id = CLOAK, z = DECK_Z + 18 }))
                install(cards, flying_deck())
                State.relic_display_slots = {
                    { DECK_X, 1.05, DISPLAY_Z[1] },
                    { DECK_X, 1.05, DISPLAY_Z[2] },
                    { DECK_X, 1.05, DISPLAY_Z[3] },
                }

                Bridge.refill_relic_display_slot(3)

                assert.are.same({ { DECK_X, DISPLAY_Z[3] } }, sent)
            end)

            it("a claim sends its refill to where the claimed card lay", function()
                local cards = four_card_display()
                -- The claimer's own card, far from the display, for the relic to dock under.
                table.insert(cards, relic_card({ guid = "anchor", name = "Claimer", x = 40, z = 40 }))
                install(cards, flying_deck())
                Bridge.discover_relic_display(true)
                local uid = State.add_test_unit({ unit_id = "claimer", owner = "player1", position = { 0, 1, 0 } })
                State.units[uid].card_guid = "anchor"
                local hid = State.add_test_husk({ husk_id = "claim_husk", position = { 0.3, 1, 0.3 } })
                assert.is_true(Endgame.can_claim_relic(uid, hid).valid, "PRECONDITION: the claim is legal")
                -- A slot list that went wrong: every index points at Veilpiercer's card.
                local wrong = State.relic_display_slots[4]
                State.relic_display_slots = { wrong, wrong, wrong, wrong }

                -- Martyr's Vexillum is card c1, lying at DISPLAY_Z[1].
                assert.is_true(Endgame.claim_relic(uid, hid, { type = "display", relic_name = "Martyr's Vexillum" }))

                assert.are.same({ { DECK_X, DISPLAY_Z[1] } }, sent)
            end)
        end)
    end)

    describe("Bridge.show_relic_display_buttons", function()
        it("finds a nickname-less card in the name-scan fallback", function()
            local buttons = 0
            local card = relic_card({
                guid = "c1",
                card_id = VEILPIERCER,
                z = DISPLAY_Z[1],
                on_button = function()
                    buttons = buttons + 1
                end,
            })
            install({ card }, relic_deck({}))
            -- The fallback only runs when the GUID map is empty, so hold
            -- discovery off and clear the map.
            local saved = Bridge.discover_relic_display
            Bridge.discover_relic_display = function() end
            finally(function()
                Bridge.discover_relic_display = saved
            end)
            State.relic_display_guids = {}

            Bridge.show_relic_display_buttons({ "Veilpiercer" })

            assert.are.equal(1, buttons, "no Select button was painted on the CardID-only relic card")
        end)

        -- The second shape the fallback loop accepts. The CardID resolution is
        -- gated on `obj.type` being a Card purely to bound the getData() reads
        -- over the whole scene; every other object is still compared by
        -- getName, exactly as before CA-57. Without this test that `else` arm
        -- is invisible and a later "simplify to Cards only" would narrow the
        -- loop silently.
        it("still matches a non-Card object by getName", function()
            local buttons = 0
            local tile = _tts_mock.make_object({
                guid = "tile1",
                type = "Tile",
                getName = function()
                    return "Ring of Time"
                end,
                createButton = function()
                    buttons = buttons + 1
                end,
            })
            install({ tile }, relic_deck({}))
            local saved = Bridge.discover_relic_display
            Bridge.discover_relic_display = function() end
            finally(function()
                Bridge.discover_relic_display = saved
            end)
            State.relic_display_guids = {}

            Bridge.show_relic_display_buttons({ "Ring of Time" })

            assert.are.equal(1, buttons, "the non-Card getName arm of the fallback stopped matching")
        end)
    end)

    -- =========================================================
    -- S45 fix round: the display-slot bookkeeping CA-57 made live.
    -- =========================================================
    describe("Endgame.claim_relic, display arm", function()
        -- In SORTED order (x then z), which is the order discovery commits and
        -- therefore the order both State.relic_display and _slots are indexed by.
        local RELICS = { "Ring of Time", "Martyr's Vexillum", "Boots of Celerity", "Veilpiercer" }

        ---A unit and a husk within claim range of each other, plus a four-card
        ---display and slots captured the honest way (by discovery).
        ---@return string unit_id, string husk_id
        local function claimable()
            install(four_card_display(), relic_deck({ { CardID = CLOAK }, { CardID = CHAIN } }))
            Bridge.discover_relic_display(true)
            local uid = State.add_test_unit({ unit_id = "claimer", owner = "player1", position = { 0, 1, 0 } })
            local hid = State.add_test_husk({ husk_id = "claim_husk", position = { 0.3, 1, 0.3 } })
            assert.is_true(
                Endgame.can_claim_relic(uid, hid).valid,
                "PRECONDITION: the claim is legal -- an illegal one returns early and measures nothing"
            )
            return uid, hid
        end

        it("🔴 refills the slot the claim VACATED, keeping display and slots aligned", function()
            -- `display_slot_idx` is an index into State.relic_display that is then
            -- handed to `Bridge.refill_relic_display_slot` as an index into
            -- State.relic_display_slots. `Endgame.refill_display` APPENDS, so
            -- claiming index 2 of four used to leave the refill at index 4 while
            -- slot 2 physically held it: logical index 2 then named a different
            -- card from the one standing in slot 2, and the next claim fired a
            -- fresh card at an occupied slot (TTS stacks the two into a Deck,
            -- which the type gate then rejects -- `#found` drops and the display
            -- gate closes for good). `Phases._prompt_relic_swap` already inserted
            -- at the vacated index; this is the same shape.
            local uid, hid = claimable()
            local slot_2 = State.relic_display_slots[2]
            assert.are.same(RELICS, State.relic_display, "PRECONDITION: four cards, in sorted order")

            local ok = Endgame.claim_relic(uid, hid, { type = "display", relic_name = RELICS[2] })

            assert.is_true(ok)
            assert.are.equal(
                "Umbral Cloak",
                State.relic_display[2],
                "the refilled card must be AT index 2 -- appending puts it at 4 and desyncs the slot map"
            )
            assert.are.same(
                { RELICS[1], "Umbral Cloak", RELICS[3], RELICS[4] },
                State.relic_display,
                "and the other three keep their own indices"
            )
            assert.are.same(slot_2, State.relic_display_slots[2], "the slot map itself is untouched by a claim")
        end)

        it("says so when no physical card is bound, instead of reporting success in silence", function()
            -- Every ENGINE effect of the claim runs regardless -- the equip, the
            -- display removal, the refill, the husk removal, the mastery -- and
            -- claim_relic returns true. For the whole life of CA-57 (when
            -- relic_display_guids was empty in every game) that made a display
            -- claim read as a complete success while the card sat in the display,
            -- with no output at all.
            local said = {}
            local prev_print = _G.printToAll
            -- S193 (online fix 5.2): debug output; the State detail line is gated behind Config.DEBUG_BEACONS
            local prev_beacons = Config.DEBUG_BEACONS
            Config.DEBUG_BEACONS = true
            _G.printToAll = function(msg)
                table.insert(said, tostring(msg))
            end
            finally(function()
                _G.printToAll = prev_print
                Config.DEBUG_BEACONS = prev_beacons
            end)
            local uid, hid = claimable()
            State.relic_display_guids = {}

            local ok = Endgame.claim_relic(uid, hid, { type = "display", relic_name = RELICS[2] })

            assert.is_true(ok, "the engine half still succeeded -- that is exactly why it has to be said")
            local line = nil
            for _, msg in ipairs(said) do
                if msg:find("no physical card is bound", 1, true) then
                    line = msg
                end
            end
            assert.is_not_nil(line, "lines seen: " .. table.concat(said, " | "))
            assert.is_not_nil(line:find(RELICS[2], 1, true), "the line names the relic: " .. tostring(line))
            assert.is_not_nil(line:find(uid, 1, true), "and the unit: " .. tostring(line))
        end)

        it("does not print that line for a DECK claim, which has its own path", function()
            local said = {}
            local prev_print = _G.printToAll
            -- S193 (online fix 5.2): debug output; with the gate off this check would pass vacuously
            local prev_beacons = Config.DEBUG_BEACONS
            Config.DEBUG_BEACONS = true
            _G.printToAll = function(msg)
                table.insert(said, tostring(msg))
            end
            finally(function()
                _G.printToAll = prev_print
                Config.DEBUG_BEACONS = prev_beacons
            end)
            local uid, hid = claimable()

            Endgame.claim_relic(uid, hid, { type = "deck" })

            for _, msg in ipairs(said) do
                assert.is_nil(
                    msg:find("no physical card is bound", 1, true),
                    "deck claims draw their own card: " .. msg
                )
            end
        end)
    end)

    describe("a relic prompt's available_relics", function()
        it("is a COPY, so a claim cannot move the offer under an open prompt", function()
            -- `context.available_relics = State.relic_display` stored a REFERENCE to
            -- the LIVE list, and the engine mutates that list IN PLACE:
            -- `Endgame.claim_relic`'s display arm does `table.remove(...,
            -- found_idx)` plus an indexed insert, and `Phases._prompt_relic_swap`
            -- does the same pair. Through the alias, the offer a seat is looking at
            -- moves underneath it -- `ui.lua` paints the buttons from
            -- `ctx.available_relics or State.relic_display`, so a repaint after any
            -- such mutation offers a different set of relics than the prompt was
            -- raised with.
            --
            -- ⚠️ MEASURED CORRECTION to the review's stated mechanism (lens 4 F4
            -- said the hazard was that `Bridge.discover_relic_display` REPLACES the
            -- table): a copy is no defence against replacement, because the copy is
            -- exactly as much a different table as the alias was. Replacement is
            -- prevented at the source instead -- that discovery no longer rewrites
            -- `State.relic_display` without `sync_logical`. What the copy fixes is
            -- the in-place case, which is the one the engine actually performs, and
            -- reverting it to the alias goes RED here for that reason.
            State.relic_display = { "Ring of Time", "Veilpiercer", "Martyr's Vexillum" }
            State.add_test_unit({ unit_id = "claimer", owner = "player1", position = { 0, 1, 0 } })
            State.add_test_husk({ husk_id = "claim_husk", position = { 0.3, 1, 0.3 } })
            State.initiative = "player1"

            Endgame._claiming_round("player1", "player2", false, false, nil)
            assert.is_not_nil(State.pending_decision, "PRECONDITION: the relic_claim prompt was raised")
            assert.are.equal("relic_claim", State.pending_decision.type)
            local offered = State.pending_decision.context.available_relics
            assert.are.same(
                { "Ring of Time", "Veilpiercer", "Martyr's Vexillum" },
                offered,
                "PRECONDITION: the offer is what was in the display"
            )

            -- Exactly what a claim of index 1 does to that table.
            table.remove(State.relic_display, 1)
            table.insert(State.relic_display, 1, "Umbral Cloak")

            assert.are.same(
                { "Ring of Time", "Veilpiercer", "Martyr's Vexillum" },
                offered,
                "the offered list must be immutable for the life of the prompt"
            )
        end)
    end)
end)
