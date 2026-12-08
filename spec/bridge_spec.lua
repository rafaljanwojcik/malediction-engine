require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("phases")
require("bidding")
require("bridge")
-- hud_compat.lua loads AFTER bridge.lua in lua/_build_order.txt, so bridge's
-- HudCompat calls are all existence-gated at runtime. Requiring it here is
-- what makes the bind-point HP-bar specs below exercise the real module
-- instead of silently skipping a nil HudCompat.
require("lua.hud_compat")
-- placement.lua now OWNS the four corner keep-out wedges; Bridge._render_
-- overlays only composes them in ("Bridge placement keep-out zones" below).
-- The composition point is existence-gated (`if Placement and ...`), so
-- without this require the layer is silently absent and every assertion about
-- it would be measuring an empty set -- including the one that says the amber
-- duplicate is gone, which would then pass for the wrong reason.
require("terrain")
require("placement")
-- Same argument as the placement require above, for the Ambush/Concealing
-- affordance: `Bridge._render_overlays` gates that whole ring block on
-- `Terrain and Geometry`. MEASURED 2026-08-16 -- without this line `Geometry`
-- is nil in this file, the block never executes, and every assertion about the
-- violet ring would pass against an empty set no matter what the code did.
require("geometry")

---Helper: create a mock deck object with spy-able methods.
---Provides a dot-callable getGUID closure so Bridge._resolve_deck's stale-
---reference checks pass through to the cached fast path.
---@return table mock deck with takeObject, putObject, shuffle, getObjects spies
local function make_mock_deck()
    local guid = "deck01"
    local deck = _tts_mock.make_object({
        type = "Deck",
        guid = guid,
        getGUID = function()
            return guid
        end,
    })
    -- Replace with stubs we can spy on
    deck.takeObject = function()
        return _tts_mock.make_object({ type = "Card" })
    end
    deck.putObject = function() end
    deck.shuffle = function() end
    return deck
end

---Helper: mock deck that models the LIVE locked-deck quirk (discovered
---2026-08-05, documented at bridge.lua:828-843 / 939-947): `putObject` on a
---LOCKED deck is a SILENT no-op -- it does not throw and does not return
---false, it simply inserts nothing. That is precisely why wrapping
---`putObject` in a `pcall` cannot detect the failure, and why the default
---`make_mock_deck` (whose putObject always "accepts") could never reproduce
---the bug.
---@param opts table|nil { guid=string, locked=boolean, sticky=boolean }
---  `sticky` models a deck whose lock CANNOT be cleared by setLock -- the
---  guard must then refuse rather than silently drop the cards.
---@return table deck, table contained, table lock_calls
local function make_lockable_mock_deck(opts)
    opts = opts or {}
    local guid = opts.guid or "lockdeck01"
    local locked = opts.locked == true
    local contained = {}
    local lock_calls = {}
    local deck = _tts_mock.make_object({
        type = "Deck",
        guid = guid,
        getGUID = function()
            return guid
        end,
        getLock = function()
            return locked
        end,
        setLock = function(v)
            table.insert(lock_calls, v)
            if not opts.sticky then
                locked = v == true
            end
        end,
        putObject = function(card)
            -- THE QUIRK: silently swallowed while locked.
            if locked then
                return
            end
            table.insert(contained, card)
        end,
        shuffle = function() end,
    })
    return deck, contained, lock_calls
end

---Helper: create a mock hand zone that returns given card objects.
---@param cards table[] Array of mock card objects
---@return table mock hand zone
local function make_mock_hand_zone(cards)
    return _tts_mock.make_object({
        guid = "hz0001",
        getObjects = function()
            return cards or {}
        end,
        getPosition = function()
            return { x = 0, y = 2, z = 0 }
        end,
    })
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

describe("Bridge", function()
    local original_getObjectFromGUID

    before_each(function()
        State.init()
        Events.reset()
        Bridge._deck_objects = {}
        original_getObjectFromGUID = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
    end)

    -- =========================================================
    -- set_deck_object / get_deck_object
    -- =========================================================

    describe("set_deck_object", function()
        it("stores and retrieves a deck object", function()
            local mock_deck = make_mock_deck()
            Bridge.set_deck_object("player1", mock_deck)
            assert.are.equal(mock_deck, Bridge.get_deck_object("player1"))
        end)

        it("returns nil for unset player", function()
            assert.is_nil(Bridge.get_deck_object("player1"))
        end)

        it("stores independently per player", function()
            local deck1 = make_mock_deck()
            local deck2 = make_mock_deck()
            Bridge.set_deck_object("player1", deck1)
            Bridge.set_deck_object("player2", deck2)
            assert.are.equal(deck1, Bridge.get_deck_object("player1"))
            assert.are.equal(deck2, Bridge.get_deck_object("player2"))
        end)
    end)

    -- =========================================================
    -- draw_card
    -- =========================================================

    describe("draw_card", function()
        it("updates logical state (hand grows, deck shrinks)", function()
            State.players.player1.deck = { "CardA", "CardB", "CardC" }
            Bridge.draw_card("player1")
            assert.are.equal(2, #State.players.player1.deck)
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("CardA", State.players.player1.hand[1])
        end)

        it("calls takeObject on stored physical deck", function()
            State.players.player1.deck = { "CardA", "CardB" }
            local mock_deck = make_mock_deck()
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)

            local take_spy = spy.on(mock_deck, "takeObject")

            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.draw_card("player1")
            assert.spy(take_spy).was.called(1)
        end)

        it("works without physical deck (graceful fallback)", function()
            State.players.player1.deck = { "CardA", "CardB" }
            -- No Bridge.set_deck_object called
            Bridge.draw_card("player1")
            assert.are.equal(1, #State.players.player1.deck)
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("CardA", State.players.player1.hand[1])
        end)

        it("registers drawn card GUID -> player_key via takeObject callback", function()
            State.players.player1.deck = { "CardA" }
            Bridge._card_owners = {}
            local mock_deck = make_mock_deck()
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)

            -- Replace takeObject so it invokes the callback_function synchronously
            -- with a mock card object that reports its GUID.
            mock_deck.takeObject = function(args)
                local drawn = _tts_mock.make_object({ type = "Card", guid = "phys-card-1" })
                if args and type(args.callback_function) == "function" then
                    args.callback_function(drawn)
                end
                return drawn
            end

            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.draw_card("player1")
            assert.equals("player1", Bridge._card_owners["phys-card-1"])
        end)

        it("takeObject uses flip=true so cards arrive face-up for the owner's hand bar", function()
            -- Faction decks sit face-down (Z=180). Cards drawn from a
            -- face-down deck must be flipped on takeObject so they enter
            -- the hand zone face-up (Z=0). With Hands=true on the zone, the
            -- owner's hand bar shows the face-up face; face-down cards with
            -- HideWhenFaceDown=true render as a generic back instead.
            State.players.player1.deck = { "CardA" }
            local mock_deck = make_mock_deck()
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)

            local captured_args
            mock_deck.takeObject = function(args)
                captured_args = args
                return _tts_mock.make_object({ type = "Card" })
            end

            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.draw_card("player1")
            assert.is_not_nil(captured_args)
            assert.is_true(
                captured_args.flip,
                "takeObject must flip so drawn cards arrive face-up; "
                    .. "otherwise the owner sees card backs in their hand bar"
            )
        end)
        -- =========================================================
        -- S40 / CA-46 hardening. Eight call sites across two modules (seven
        -- printed effect arms) now reach this function mid-game, where the arms
        -- below are ordinary rather than exotic: a draw effect firing on an
        -- already-empty engine deck, and a deck drawn to its last card.
        -- =========================================================

        it("returns the name of the card it drew, and nil when the engine deck is empty", function()
            State.players.player1.deck = { "CardA" }
            assert.are.equal("CardA", Bridge.draw_card("player1"))
            assert.is_nil(Bridge.draw_card("player1"))
        end)

        it("takes NO physical card when the engine deck is already empty", function()
            -- The deck box still holds cards -- a divergence someone else made.
            -- A draw that pops nothing logically must not deal a card the
            -- engine will never record: that is CA-46 with the sign flipped.
            State.players.player1.deck = {}
            local mock_deck = make_mock_deck()
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)
            local take_spy = spy.on(mock_deck, "takeObject")
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.draw_card("player1")

            assert.spy(take_spy).was.called(0)
            assert.is_true(State.players.player1.deck_empty_loss, "and the empty-deck loss still registers")
        end)

        -- =========================================================
        -- S40 review round: the take is BY NAME, not by position. Hammerhaft's
        -- Heritage draws from inside Barter and Call to Arms, in a window where
        -- the engine's list is deliberately AHEAD of the deck box, and a
        -- `top = true` take there deals a different card than the engine
        -- records. The tests up to the next header pin the primitive's new
        -- contract directly; the ones after it pin the last card.
        -- =========================================================

        it("takes the row whose NAME the engine drew, not the top row", function()
            -- Engine order A, B; box order B, A. A top-take would deal B while
            -- the engine records A.
            State.players.player1.deck = { "CardA", "CardB" }
            local mock_deck = _tts_mock.make_object({
                type = "Deck",
                guid = "deck01",
                getGUID = function()
                    return "deck01"
                end,
                _contained_objects = {
                    { Nickname = "CardB", GUID = "row_b" },
                    { Nickname = "CardA", GUID = "row_a" },
                },
            })
            local captured
            mock_deck.takeObject = function(args)
                captured = args
                return _tts_mock.make_object({ type = "Card" })
            end
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            assert.are.equal("CardA", Bridge.draw_card("player1"))

            assert.is_not_nil(captured)
            assert.are.equal("row_a", captured.guid, "the box is asked for the card the engine popped, by GUID")
            assert.is_nil(captured.top, "and NOT for whatever happens to be on top")
            assert.is_true(captured.flip, "still face-up into the hand bar")
        end)

        it("matches a REAL box row -- CardID plus CustomDeck, no Nickname -- through Config.map_card_id", function()
            -- Round-2 review: every other by-name test feeds Nickname rows,
            -- which is the fallback. A real TTS deck row carries a CardID and
            -- an empty Nickname; a Nickname-only _deck_row_name would leave
            -- the suite green and take the wrong card on every real deck.
            State.players.player1.deck = { "CardA" }
            local saved_map = Config.map_card_id
            Config.map_card_id = function(card_id, _custom)
                if card_id == 4102 then
                    return "CardA"
                elseif card_id == 4101 then
                    return "CardZ"
                end
                return nil
            end
            finally(function()
                Config.map_card_id = saved_map
            end)
            local mock_deck = _tts_mock.make_object({
                type = "Deck",
                guid = "deck01",
                getGUID = function()
                    return "deck01"
                end,
                _contained_objects = {
                    { CardID = 4101, CustomDeck = { [41] = {} }, Nickname = "", GUID = "row_z" },
                    { CardID = 4102, CustomDeck = { [41] = {} }, Nickname = "", GUID = "row_a" },
                },
            })
            local captured
            mock_deck.takeObject = function(args)
                captured = args
                return _tts_mock.make_object({ type = "Card" })
            end
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.draw_card("player1")

            assert.is_not_nil(captured)
            assert.are.equal("row_a", captured.guid, "the mapped CardID, not the top row and not the Nickname")
            assert.is_nil(captured.top)
        end)

        it("skips a matching row whose GUID is empty and takes the next copy -- the siblings' guard", function()
            State.players.player1.deck = { "CardA" }
            local mock_deck = _tts_mock.make_object({
                type = "Deck",
                guid = "deck01",
                getGUID = function()
                    return "deck01"
                end,
                _contained_objects = {
                    { Nickname = "CardA", GUID = "" },
                    { Nickname = "CardA", GUID = "row_a2" },
                },
            })
            local captured
            mock_deck.takeObject = function(args)
                captured = args
                return _tts_mock.make_object({ type = "Card" })
            end
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.draw_card("player1")

            assert.is_not_nil(captured)
            assert.are.equal("row_a2", captured.guid, "an empty GUID cannot be taken by; the next copy can")
        end)

        it("falls back to the top row, and SAYS SO, only when the box holds no such card", function()
            -- Reachable only when the two decks already disagree by content.
            State.players.player1.deck = { "CardA" }
            local mock_deck = _tts_mock.make_object({
                type = "Deck",
                guid = "deck01",
                getGUID = function()
                    return "deck01"
                end,
                _contained_objects = { { Nickname = "CardZ", GUID = "row_z" } },
            })
            local captured
            mock_deck.takeObject = function(args)
                captured = args
                return _tts_mock.make_object({ type = "Card" })
            end
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end
            local lines = {}
            _G.printToAll = function(msg)
                table.insert(lines, tostring(msg))
            end

            Bridge.draw_card("player1")

            assert.is_true(captured and captured.top == true, "the old positional take")
            assert.is_nil(captured.guid)
            local said = false
            for _, l in ipairs(lines) do
                if l:find("holds no 'CardA'", 1, true) then
                    said = true
                end
            end
            assert.is_true(said, "a silent fallback would hide a divergence that already exists")
        end)

        it(
            "SAYS SO when the box refuses the by-GUID take -- a nil return is a failure, never a silent success",
            function()
                -- Round-2 review. takeObject{ guid } can decline by returning nil
                -- without throwing (the sibling take_deck_card_to_attachment_slot
                -- names that mode). The logical pop has already happened, so a
                -- silent nil re-creates CA-46 one card at a time.
                State.players.player1.deck = { "CardA" }
                local mock_deck = _tts_mock.make_object({
                    type = "Deck",
                    guid = "deck01",
                    getGUID = function()
                        return "deck01"
                    end,
                    _contained_objects = { { Nickname = "CardA", GUID = "row_a" } },
                })
                mock_deck.takeObject = function()
                    return nil
                end
                local mock_hz = make_mock_hand_zone({})
                Bridge.set_deck_object("player1", mock_deck)
                _G.getObjectFromGUID = function(guid)
                    if guid == Config.GUIDS.red_hand_zone then
                        return mock_hz
                    end
                    if guid == "deck01" then
                        return mock_deck
                    end
                    return original_getObjectFromGUID(guid)
                end
                local lines = {}
                _G.printToAll = function(msg)
                    table.insert(lines, tostring(msg))
                end

                assert.are.equal("CardA", Bridge.draw_card("player1"), "the logical half still reports the draw")

                local said = false
                for _, l in ipairs(lines) do
                    if l:find("refused the take of 'CardA'", 1, true) then
                        said = true
                    end
                end
                assert.is_true(said, "the engine's hand now holds a card the box kept -- that must be said")
            end
        )

        it("distinguishes an UNREADABLE box from one that holds no such card, in the fallback beacon", function()
            -- Round-2 review: match_guid is nil on more than one path, and only
            -- one of them is a content divergence.
            State.players.player1.deck = { "CardA" }
            local mock_deck = _tts_mock.make_object({
                type = "Deck",
                guid = "deck01",
                getGUID = function()
                    return "deck01"
                end,
            })
            mock_deck.getData = function()
                error("stale wrapper")
            end
            local captured
            mock_deck.takeObject = function(args)
                captured = args
                return _tts_mock.make_object({ type = "Card" })
            end
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player1", mock_deck)
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end
            local lines = {}
            _G.printToAll = function(msg)
                table.insert(lines, tostring(msg))
            end

            Bridge.draw_card("player1")

            assert.is_true(captured and captured.top == true, "the positional fallback still deals a card")
            local unreadable, divergence = false, false
            for _, l in ipairs(lines) do
                if l:find("could not be read", 1, true) then
                    unreadable = true
                end
                if l:find("already disagreed", 1, true) then
                    divergence = true
                end
            end
            assert.is_true(unreadable, "an unreadable box is named as such")
            assert.is_false(divergence, "and is NOT reported as a content divergence that was never established")
        end)

        it("does not throw when the deck resolve itself faults -- the G1 path", function()
            -- Trial of Stone draws inside a Persist decision callback and Death's
            -- Call inside a continuations drain. Every sibling wraps the resolve.
            State.players.player1.deck = { "CardA" }
            Bridge._resolve_deck = function()
                error("stale wrapper")
            end
            local drawn
            assert.has_no.errors(function()
                drawn = Bridge.draw_card("player1")
            end)
            assert.are.equal("CardA", drawn)
            assert.are.same({ "CardA" }, State.players.player1.hand, "the logical half still happened")
        end)

        -- =========================================================
        -- The LAST card. TTS collapses a one-card Deck into a bare Card with a
        -- NEW GUID -- live-measured 2026-09-14: the old deck GUID is dead,
        -- `_resolve_deck` returns nil, and a `Card` sits at distance 0.00 from
        -- the deck home. `_resolve_deck`'s zone scan is Deck-only, so the
        -- S40 first draft's `type == "Card"` arm behind it was UNREACHABLE (the
        -- review round measured that too). These model what the table really
        -- holds: no cached deck, and a Card at the home in getAllObjects().
        -- =========================================================

        local function lone_card_at_home(guid, name, calls)
            return _tts_mock.make_object({
                type = "Card",
                guid = guid,
                getGUID = function()
                    return guid
                end,
                getName = function()
                    return name
                end,
                getPosition = function()
                    -- DECK_HOME_POSITIONS.player1 is (17, _, -13), bridge.lua.
                    return { x = 17, y = 0.96, z = -13 }
                end,
                setPositionSmooth = function(p)
                    table.insert(calls, p)
                end,
            })
        end

        it("draws a deck box that has collapsed to a lone Card at the deck home by moving that card", function()
            State.players.player1.deck = { "CardA" }
            Bridge._deck_guids = {}
            Bridge._deck_objects = {}
            Bridge._card_owners = {}
            local moved = {}
            local lone = lone_card_at_home("lone01", "CardA", moved)
            local takes = 0
            lone.takeObject = function()
                takes = takes + 1
                return _tts_mock.make_object({ type = "Card" })
            end
            local mock_hz = make_mock_hand_zone({})
            _G.getAllObjects = function()
                return { lone }
            end
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "lone01" then
                    return lone
                end
                return original_getObjectFromGUID(guid)
            end

            assert.are.equal("CardA", Bridge.draw_card("player1"))

            assert.are.equal(0, takes, "a bare Card has no takeObject in TTS -- the mock's is a decoy")
            assert.are.equal(1, #moved, "the card itself is moved to the hand zone")
            assert.are.equal("player1", Bridge._card_owners["lone01"])
            assert.is_nil(
                Bridge._deck_guids.player1,
                "no deck GUID is cached afterwards (none was resolvable before either)"
            )
        end)

        it("never takes from a DYING zero-row Deck -- it moves the lone Card instead (S41 L5-1)", function()
            -- 🔴 E.0c, and draw_card is the engine's highest-frequency taker. In
            -- the frame of the take that emptied the box `_resolve_deck` still
            -- answers the DYING wrapper: type "Deck", getQuantity() 0,
            -- ContainedObjects empty and READABLE. A takeObject on it throws a
            -- CLR NullReferenceException that BYPASSES pcall and silently aborts
            -- the rest of the caller. The take core learned that in S41; this
            -- function still walked into it, and S41 is what newly runs effect
            -- resolution inside that window.
            State.players.player1.deck = { "CardA" }
            Bridge._deck_guids = {}
            Bridge._deck_objects = {}
            Bridge._card_owners = {}
            local moved = {}
            local lone = lone_card_at_home("lone41z", "CardA", moved)
            local take_spy = spy.new(function()
                error("takeObject on a zero-row Deck -- a CLR NRE in TTS")
            end)
            local dying = _tts_mock.make_object({
                type = "Deck",
                guid = "dying41z",
                getData = function()
                    return { ContainedObjects = {} }
                end,
                getQuantity = function()
                    return 0
                end,
                getPosition = function()
                    return { x = 17, y = 1.01, z = -13 }
                end,
                takeObject = take_spy,
            })
            Bridge.set_deck_object("player1", dying)
            local mock_hz = make_mock_hand_zone({})
            _G.getAllObjects = function()
                return { dying, lone }
            end
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "dying41z" then
                    return dying
                end
                if guid == "lone41z" then
                    return lone
                end
                return original_getObjectFromGUID(guid)
            end

            assert.are.equal("CardA", Bridge.draw_card("player1"))

            assert.spy(take_spy).was_not.called()
            assert.are.equal(1, #moved, "the lone Card at the home is what moves to the hand zone")
            assert.are.equal("player1", Bridge._card_owners["lone41z"])
        end)

        it("treats an UNREADABLE zero-quantity wrapper as collapsed too (S41 N2)", function()
            -- 🔴 THE HALF THE FIRST FIX MISSED. `readable and #ContainedObjects
            -- == 0` cannot see a dying wrapper whose `getData` itself faults --
            -- and a stale TTS wrapper faulting on a property read is the
            -- documented CLR class this whole file is defensive about. That
            -- object then reached `takeObject{ top = true }`, which is the NRE.
            -- `_deck_object_is_collapsed` already answers this correctly for the
            -- rollback path; draw_card has to ask the same question.
            State.players.player1.deck = { "CardA" }
            Bridge._deck_guids = {}
            Bridge._deck_objects = {}
            Bridge._card_owners = {}
            local moved = {}
            local lone = lone_card_at_home("lone41y", "CardA", moved)
            local take_spy = spy.new(function()
                error("takeObject on a zero-row Deck -- a CLR NRE in TTS")
            end)
            local dying = _tts_mock.make_object({
                type = "Deck",
                guid = "dying41y",
                getData = function()
                    error("stale wrapper: getData faulted")
                end,
                getQuantity = function()
                    return 0
                end,
                getPosition = function()
                    return { x = 17, y = 1.01, z = -13 }
                end,
                takeObject = take_spy,
            })
            Bridge.set_deck_object("player1", dying)
            local mock_hz = make_mock_hand_zone({})
            _G.getAllObjects = function()
                return { dying, lone }
            end
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "dying41y" then
                    return dying
                end
                if guid == "lone41y" then
                    return lone
                end
                return original_getObjectFromGUID(guid)
            end

            assert.are.equal("CardA", Bridge.draw_card("player1"))

            assert.spy(take_spy).was_not.called()
            assert.are.equal(1, #moved, "the lone Card at the home is what moves to the hand zone")
        end)

        it(
            "ignores a Card that is merely NEAR the deck home -- the seat's parked legacy card sits 4.00 away",
            function()
                -- Round-2 review: DECK_HOME_RADIUS (8) was derived for Decks. A
                -- collapsed last card sits at 0.00 from the home (measured); the
                -- seat's legacy card is parked 4.00 away and must never be the
                -- candidate, whatever it is called.
                State.players.player1.deck = { "CardA" }
                Bridge._deck_guids = {}
                Bridge._deck_objects = {}
                local moved = {}
                local far = _tts_mock.make_object({
                    type = "Card",
                    guid = "legacy01",
                    getGUID = function()
                        return "legacy01"
                    end,
                    getName = function()
                        return "CardA"
                    end,
                    getPosition = function()
                        -- ASSET_POSITIONS.Red.legacy is (17, 0.96, -9): 4.00 from the home (17, -13).
                        return { x = 17, y = 0.96, z = -9 }
                    end,
                    setPositionSmooth = function(p)
                        table.insert(moved, p)
                    end,
                })
                local mock_hz = make_mock_hand_zone({})
                _G.getAllObjects = function()
                    return { far }
                end
                _G.getObjectFromGUID = function(guid)
                    if guid == Config.GUIDS.red_hand_zone then
                        return mock_hz
                    end
                    if guid == "legacy01" then
                        return far
                    end
                    return original_getObjectFromGUID(guid)
                end

                assert.are.equal("CardA", Bridge.draw_card("player1"))

                assert.are.equal(0, #moved, "a card 4.00 from the home is not the collapsed deck")
            end
        )

        it("leaves a lone Card alone, and says so, when it is not the card the engine drew", function()
            -- The sibling degenerate arm in Bridge.take_deck_card_to_hand checks
            -- the name for the same reason: a mismatched box must not hand out
            -- a card the engine did not name.
            State.players.player1.deck = { "CardA" }
            Bridge._deck_guids = {}
            Bridge._deck_objects = {}
            local moved = {}
            local lone = lone_card_at_home("lone02", "CardZ", moved)
            local mock_hz = make_mock_hand_zone({})
            _G.getAllObjects = function()
                return { lone }
            end
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "lone02" then
                    return lone
                end
                return original_getObjectFromGUID(guid)
            end
            local lines = {}
            _G.printToAll = function(msg)
                table.insert(lines, tostring(msg))
            end

            Bridge.draw_card("player1")

            assert.are.equal(0, #moved, "nothing moved")
            local said = false
            for _, l in ipairs(lines) do
                if l:find("not the 'CardA' the engine drew", 1, true) then
                    said = true
                end
            end
            assert.is_true(said)
        end)
    end)

    -- =========================================================
    -- draw_cards
    -- =========================================================

    describe("draw_cards", function()
        it("draws N cards", function()
            State.players.player1.deck = { "A", "B", "C", "D", "E" }
            Bridge.draw_cards("player1", 3)
            assert.are.equal(2, #State.players.player1.deck)
            assert.are.equal(3, #State.players.player1.hand)
            assert.are.equal("A", State.players.player1.hand[1])
            assert.are.equal("B", State.players.player1.hand[2])
            assert.are.equal("C", State.players.player1.hand[3])
        end)

        it("calls takeObject N times when deck object exists", function()
            State.players.player2.deck = { "X", "Y", "Z" }
            local mock_deck = make_mock_deck()
            local mock_hz = make_mock_hand_zone({})
            Bridge.set_deck_object("player2", mock_deck)

            local take_spy = spy.on(mock_deck, "takeObject")

            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.blue_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.draw_cards("player2", 2)
            assert.spy(take_spy).was.called(2)
            assert.are.equal(1, #State.players.player2.deck)
            assert.are.equal(2, #State.players.player2.hand)
        end)
    end)

    -- =========================================================
    -- return_hand_to_deck
    -- =========================================================

    describe("return_hand_to_deck", function()
        it("moves all hand cards to deck logically", function()
            State.players.player1.hand = { "A", "B", "C" }
            State.players.player1.deck = { "D" }
            Bridge.return_hand_to_deck("player1")
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(4, #State.players.player1.deck)
        end)

        it("calls putObject for each card in hand zone", function()
            State.players.player1.hand = { "A", "B" }
            State.players.player1.deck = {}

            local mock_deck = make_mock_deck()
            Bridge.set_deck_object("player1", mock_deck)

            local card1 = _tts_mock.make_object({
                type = "Card",
                guid = "c1",
                getName = function()
                    return "A"
                end,
            })
            local card2 = _tts_mock.make_object({
                type = "Card",
                guid = "c2",
                getName = function()
                    return "B"
                end,
            })
            local mock_hz = make_mock_hand_zone({ card1, card2 })

            local put_spy = spy.on(mock_deck, "putObject")

            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.return_hand_to_deck("player1")
            assert.spy(put_spy).was.called(2)
        end)

        it("skips non-Card objects in hand zone", function()
            State.players.player1.hand = { "A" }
            State.players.player1.deck = {}

            local mock_deck = make_mock_deck()
            Bridge.set_deck_object("player1", mock_deck)

            local card = _tts_mock.make_object({
                type = "Card",
                guid = "c1",
                getName = function()
                    return "A"
                end,
            })
            local token = _tts_mock.make_object({ type = "Generic", guid = "t1" })
            local mock_hz = make_mock_hand_zone({ card, token })

            local put_spy = spy.on(mock_deck, "putObject")

            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.return_hand_to_deck("player1")
            assert.spy(put_spy).was.called(1)
        end)

        it("works without physical deck (graceful fallback)", function()
            State.players.player1.hand = { "A", "B" }
            State.players.player1.deck = { "C" }
            Bridge.return_hand_to_deck("player1")
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(3, #State.players.player1.deck)
        end)

        -- =====================================================
        -- Lock guard (the live silent-no-op quirk).
        --
        -- This site is the worst place in the codebase for a silently
        -- unreturned card: the sole caller (Bidding._mulligan_round) follows
        -- this with Bridge.shuffle_deck, whose
        -- _resync_logical_deck_from_physical REPLACES the logical deck with
        -- the physical deck's ContainedObjects -- so cards that never made it
        -- back are erased from logical state too while the physical cards sit
        -- orphaned in the hand bar.
        -- =====================================================
        describe("lock guard (live-discovered)", function()
            local function wire(deck, hz)
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(guid)
                    if guid == Config.GUIDS.red_hand_zone then
                        return hz
                    end
                    if guid == deck.guid then
                        return deck
                    end
                    return original_getObjectFromGUID(guid)
                end
            end

            it("refuses and mutates NOTHING when a locked deck cannot be unlocked", function()
                State.players.player1.hand = { "A", "B" }
                State.players.player1.deck = { "D" }

                local deck, contained, lock_calls =
                    make_lockable_mock_deck({ guid = "stickydeck01", locked = true, sticky = true })
                local card1 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c1",
                    getName = function()
                        return "A"
                    end,
                })
                local card2 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c2",
                    getName = function()
                        return "B"
                    end,
                })
                wire(deck, make_mock_hand_zone({ card1, card2 }))

                local ok, reason = Bridge.return_hand_to_deck("player1")

                -- Logical state untouched: the hand is still the hand, so it
                -- still matches the two physical cards in the hand zone. The
                -- refusal happens BEFORE anything can diverge.
                assert.are.same({ "A", "B" }, State.players.player1.hand)
                assert.are.same({ "D" }, State.players.player1.deck)
                assert.are.equal(0, #contained)
                assert.is_false(ok)
                assert.is_string(reason)
                -- The deck is left exactly as we found it: still locked.
                assert.is_true(deck.getLock())
                assert.are.same({ false }, lock_calls)
            end)

            it("unlocks a locked deck, putObjects every card, then restores the PRIOR lock state", function()
                State.players.player1.hand = { "A", "B" }
                State.players.player1.deck = { "D" }

                local deck, contained, lock_calls = make_lockable_mock_deck({ guid = "lockeddeck01", locked = true })
                local card1 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c1",
                    getName = function()
                        return "A"
                    end,
                })
                local card2 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c2",
                    getName = function()
                        return "B"
                    end,
                })
                wire(deck, make_mock_hand_zone({ card1, card2 }))

                local ok = Bridge.return_hand_to_deck("player1")

                -- Both cards PHYSICALLY landed (pre-guard they were silently
                -- swallowed) -- logical and physical agree.
                assert.are.equal(2, #contained)
                assert.is_true(ok)
                assert.are.equal(0, #State.players.player1.hand)
                assert.are.equal(3, #State.players.player1.deck)
                -- Restored to the PRIOR state, not left unconditionally unlocked.
                assert.are.same({ false, true }, lock_calls)
                assert.is_true(deck.getLock())
            end)

            it("does not lock an unlocked deck afterwards", function()
                State.players.player1.hand = { "A", "B" }
                State.players.player1.deck = {}

                local deck, contained, lock_calls = make_lockable_mock_deck({ guid = "opendeck01", locked = false })
                local card1 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c1",
                    getName = function()
                        return "A"
                    end,
                })
                local card2 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c2",
                    getName = function()
                        return "B"
                    end,
                })
                wire(deck, make_mock_hand_zone({ card1, card2 }))

                local ok = Bridge.return_hand_to_deck("player1")

                assert.is_true(ok)
                assert.are.equal(2, #contained)
                assert.are.same({}, lock_calls)
                assert.is_false(deck.getLock())
            end)

            it("reports success and putObjects when the deck has no getLock method at all", function()
                State.players.player1.hand = { "A", "B" }
                State.players.player1.deck = {}

                local deck = make_mock_deck()
                local put_spy = spy.on(deck, "putObject")
                local card1 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c1",
                    getName = function()
                        return "A"
                    end,
                })
                local card2 = _tts_mock.make_object({
                    type = "Card",
                    guid = "c2",
                    getName = function()
                        return "B"
                    end,
                })
                wire(deck, make_mock_hand_zone({ card1, card2 }))

                local ok = Bridge.return_hand_to_deck("player1")

                assert.is_true(ok)
                assert.spy(put_spy).was.called(2)
                assert.are.equal(0, #State.players.player1.hand)
            end)
        end)
    end)

    -- =========================================================
    -- shuffle_deck
    -- =========================================================

    describe("shuffle_deck", function()
        it("calls Phases._shuffle_deck for logical shuffle", function()
            State.players.player1.deck = { "A", "B", "C", "D", "E" }
            local shuffle_spy = spy.on(Phases, "_shuffle_deck")
            Bridge.shuffle_deck("player1")
            assert.spy(shuffle_spy).was.called(1)
            assert.spy(shuffle_spy).was.called_with("player1")
            Phases._shuffle_deck:revert()
        end)

        it("calls deck_obj.shuffle() on physical deck", function()
            State.players.player1.deck = { "A", "B", "C" }
            local mock_deck = make_mock_deck()
            Bridge.set_deck_object("player1", mock_deck)

            _G.getObjectFromGUID = function(guid)
                if guid == "deck01" then
                    return mock_deck
                end
                return original_getObjectFromGUID(guid)
            end

            local shuffle_spy = spy.on(mock_deck, "shuffle")
            Bridge.shuffle_deck("player1")
            assert.spy(shuffle_spy).was.called(1)
        end)

        it("works without physical deck (graceful fallback)", function()
            State.players.player1.deck = { "A", "B", "C" }
            -- No physical deck set
            Bridge.shuffle_deck("player1")
            -- Should not error; logical deck is still shuffled
            assert.are.equal(3, #State.players.player1.deck)
        end)
    end)

    -- =========================================================
    -- move_deck_top_to_bottom (Phase C Task 1, simplification wave
    -- 2026-08-04): physical mirror of the engine's "look at top card, may
    -- place it on the bottom" reorder (Death's Whisper). Live-verified
    -- against a real 19-card face-down player deck (GUID 686312, probed
    -- twice): a single `deck.takeObject({ top = true, position = <BELOW
    -- the deck>, smooth = false })` call is enough -- TTS's own physics
    -- merges the taken top card back into the BOTTOM because it lands
    -- below the deck. Count preserved, deck GUID unchanged, both runs.
    -- This REPLACES the old getData()/manual-reorder/destroyObject/
    -- spawnObjectData rebuild (which existed only because putObject/
    -- group() were believed -- incorrectly -- not to land a card at the
    -- bottom) entirely, so every spec in this block that used to assert on
    -- the rebuild's own mechanics (spawn params, rotation fallback, cached
    -- reference updates via a respawn callback) is gone with it.
    -- =========================================================

    describe("move_deck_top_to_bottom", function()
        ---Build a deck mock with a fixed guid/position and a given
        ---ContainedObjects count (index 1 = top card, TTS convention). The
        ---new implementation never reads or reorders individual entries --
        ---it only needs the COUNT, for the `< 2 cards` no-op guard.
        local function make_mock_reorder_deck(contained, guid)
            return _tts_mock.make_object({
                type = "Deck",
                guid = guid or "reorderdeck01",
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    return { x = 20, y = 1.05, z = -10 }
                end,
            })
        end

        local original_spawnObjectData, original_destroyObject

        before_each(function()
            -- Isolate from any deck guid cached by an earlier describe block
            -- in this file -- Bridge._deck_guids is not reset by the outer
            -- before_each (only Bridge._deck_objects is), so a stale guid
            -- from an earlier test could otherwise resolve through the
            -- default getObjectFromGUID mock.
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            original_spawnObjectData = _G.spawnObjectData
            original_destroyObject = _G.destroyObject
        end)

        after_each(function()
            _G.spawnObjectData = original_spawnObjectData
            _G.destroyObject = original_destroyObject
        end)

        it(
            "issues a single takeObject({top=true, position=BELOW the deck's own y, smooth=false}) -- "
                .. "the live-verified drop-below merge is the entire mechanism, so it must be pinned "
                .. "exactly (2026-08-04 bridge probe against a real 19-card face-down deck)",
            function()
                local contained = {
                    { GUID = "cardA", Nickname = "CardA" },
                    { GUID = "cardB", Nickname = "CardB" },
                    { GUID = "cardC", Nickname = "CardC" },
                }
                local deck = make_mock_reorder_deck(contained)
                local take_spy = spy.new(function()
                    return _tts_mock.make_object({ type = "Card" })
                end)
                deck.takeObject = take_spy
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "reorderdeck01" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end

                local performed = Bridge.move_deck_top_to_bottom("player1")

                assert.is_true(performed, "finding 6: return value must report the mirror actually ran")
                assert.spy(take_spy).was.called(1)
                local args = take_spy.calls[1].vals[1]
                assert.is_true(args.top)
                assert.is_false(args.smooth)
                assert.are.equal(20, args.position.x)
                assert.are.equal(-10, args.position.z)
                -- Strictly BELOW the deck's own y (1.05) -- a position AT
                -- or ABOVE the deck merges the card back on TOP instead
                -- (the mechanism Bridge._reinsert_taken_card_into_deck's
                -- putObject staging relies on for the opposite direction).
                assert.is_true(args.position.y < 1.05)
            end
        )

        it("does not call destroyObject or spawnObjectData any more (the rebuild is gone)", function()
            local spawn_spy = spy.new(function() end)
            local destroy_spy = spy.new(function() end)
            _G.spawnObjectData = spawn_spy
            _G.destroyObject = destroy_spy

            local contained = {
                { GUID = "cardA", Nickname = "CardA" },
                { GUID = "cardB", Nickname = "CardB" },
            }
            local deck = make_mock_reorder_deck(contained)
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "reorderdeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            Bridge.move_deck_top_to_bottom("player1")

            assert.spy(spawn_spy).was_not.called()
            assert.spy(destroy_spy).was_not.called()
            -- The deck object is never replaced -- same instance, same
            -- GUID, still the cached reference.
            assert.are.equal(deck, Bridge.get_deck_object("player1"))
        end)

        it("does not call takeObject when the deck has fewer than 2 contained cards", function()
            local contained = { { GUID = "onlyone", Nickname = "OnlyOne" } }
            local deck = make_mock_reorder_deck(contained)
            local take_spy = spy.new(function()
                return _tts_mock.make_object({ type = "Card" })
            end)
            deck.takeObject = take_spy
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "reorderdeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local performed = Bridge.move_deck_top_to_bottom("player1")

            assert.is_false(performed, "finding 6: a no-op mirror must report it did not run")
            assert.spy(take_spy).was_not.called()
        end)

        -- =====================================================
        -- Task 6 review finding 6 ("Final fixes 2", 2026-08-05): a `false`
        -- return used to be indistinguishable across all no-op/fault paths
        -- -- Death's Whisper's own beacon hardcoded "deck is too small" for
        -- every one of them. A second return value (`reason`) lets the
        -- caller report the ACTUAL cause. Pinned per distinct path below;
        -- each reason string must differ from the others (a caller that
        -- prints it verbatim must not lie about which path was taken).
        -- =====================================================

        it("returns a distinct reason for a deck too small to reorder (<3 cards)", function()
            local contained = { { GUID = "onlyone", Nickname = "OnlyOne" } }
            local deck = make_mock_reorder_deck(contained)
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "reorderdeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local performed, reason = Bridge.move_deck_top_to_bottom("player1")

            assert.is_false(performed)
            assert.is_string(reason)
            assert.truthy(reason:find("3") or reason:find("small"), "reason must name the <3-cards cause")
        end)

        it("returns a distinct reason for a degenerate single-card deck (type == Card, not Deck)", function()
            local deck = _tts_mock.make_object({
                type = "Card",
                guid = "singlecarddeck2",
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "singlecarddeck2" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local performed, reason = Bridge.move_deck_top_to_bottom("player1")

            assert.is_false(performed)
            assert.is_string(reason)
            assert.truthy(
                reason:find("single") or reason:find("collapsed") or reason:find("same card"),
                "reason must name the degenerate-single-card cause, distinct from the <3-cards cause"
            )
        end)

        -- Task 6 review item 3 (2026-08-05): `ok_type` is false only when
        -- reading `.type` itself THROWS (a genuine fault -- e.g. stale
        -- userdata, per the project's own "TTS Stale Userdata" quirk), which
        -- is a different cause from `ok_type == true and deck_type ~=
        -- "Deck"` (a legitimate degenerate single-card deck, covered above).
        -- The two used to share one reason string, so a caller printing it
        -- verbatim reported "collapsed to a single card" for a fault that
        -- had nothing to do with the deck's real type.
        it("returns a fault-specific reason when reading deck_obj.type itself throws", function()
            local deck = _tts_mock.make_object({
                guid = "typefaultdeck",
            })
            -- Deliberately do not set `type` in overrides -- it is not a
            -- default field on the mock object, so it stays a genuinely
            -- missing key and a metatable __index can intercept it, forcing
            -- the SAME kind of throw a stale live-TTS reference would raise
            -- on `.type` access, without touching getGUID/getData/etc.
            setmetatable(deck, {
                __index = function(_, key)
                    if key == "type" then
                        error("simulated stale-userdata fault reading .type")
                    end
                    return nil
                end,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "typefaultdeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local performed, reason = Bridge.move_deck_top_to_bottom("player1")

            assert.is_false(performed)
            assert.is_string(reason)
            assert.falsy(
                reason:find("single") or reason:find("collapsed") or reason:find("same card"),
                "a genuine read fault must not reuse the degenerate-single-card path's text"
            )
            assert.truthy(
                reason:find("type"),
                "reason must name the actual fault (reading .type), not an unrelated path's cause"
            )
        end)

        it("returns a distinct reason when there is no physical deck to resolve at all", function()
            -- No Bridge.set_deck_object called for this player, and the
            -- zone scan finds nothing either. Save/restore getAllObjects --
            -- this describe block does not manage it in before_each/
            -- after_each (only the outer describe("Bridge", ...) manages
            -- getObjectFromGUID), so an unrestored override here would leak
            -- into every later test in this busted process.
            local original_getAllObjects = _G.getAllObjects
            _G.getAllObjects = function()
                return {}
            end
            _G.getObjectFromGUID = function()
                return nil
            end

            local performed, reason = Bridge.move_deck_top_to_bottom("player1")

            _G.getAllObjects = original_getAllObjects

            assert.is_false(performed)
            assert.is_string(reason)
            assert.truthy(
                reason:find("not found") or reason:find("resolve"),
                "reason must name the unresolvable-deck cause"
            )
        end)

        it("returns a distinct reason when takeObject itself faults", function()
            local contained = {
                { GUID = "cardA", Nickname = "CardA" },
                { GUID = "cardB", Nickname = "CardB" },
                { GUID = "cardC", Nickname = "CardC" },
            }
            local deck = make_mock_reorder_deck(contained, "reorderdeck_take_fault")
            deck.takeObject = function()
                error("simulated CLR fault on takeObject")
            end
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "reorderdeck_take_fault" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local performed, reason = Bridge.move_deck_top_to_bottom("player1")

            assert.is_false(performed)
            assert.is_string(reason)
            assert.truthy(reason:find("takeObject"), "reason must name the takeObject-fault cause")
        end)

        it("returns nil reason on success", function()
            local contained = {
                { GUID = "cardA", Nickname = "CardA" },
                { GUID = "cardB", Nickname = "CardB" },
                { GUID = "cardC", Nickname = "CardC" },
            }
            local deck = make_mock_reorder_deck(contained, "reorderdeck_success")
            deck.takeObject = function()
                return _tts_mock.make_object({ type = "Card" })
            end
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "reorderdeck_success" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local performed, reason = Bridge.move_deck_top_to_bottom("player1")

            assert.is_true(performed)
            assert.is_nil(reason)
        end)

        -- Fix round 3 (2026-08-04 Phase C final review), Finding 3: a
        -- 2-card deck is the one case the live probe never covered. Taking
        -- the top card leaves exactly 1 card behind, which TTS collapses
        -- into a bare Card object with a NEW GUID (the same collapse
        -- already asserted at bridge.lua:712, 796-798, 890) *before* the
        -- taken card merges back in -- unlike the >=2-cards-remaining case,
        -- the deck does not stay a `Deck` throughout the whole operation.
        -- The old destroy+respawn rebuild used to re-register the new GUID
        -- via Bridge.set_deck_object; this drop-below merge does not, so a
        -- stale cached GUID could point nowhere and the zone-scan fallback
        -- (which only matches obj.type=="Deck") would not find a lone Card
        -- either -- silently breaking every later Bridge.draw_card /
        -- shuffle_deck for this player. Skipping the rotation at exactly 2
        -- cards avoids creating that state at all: losing a "swap the only
        -- two cards" reorder is far cheaper than a stranded deck reference.
        it(
            "does not call takeObject on an exactly-2-card deck (skips the swap rather than risk "
                .. "a stale deck GUID from the unverified 2->1-card collapse)",
            function()
                local contained = {
                    { GUID = "cardA", Nickname = "CardA" },
                    { GUID = "cardB", Nickname = "CardB" },
                }
                local deck = make_mock_reorder_deck(contained)
                local take_spy = spy.new(function()
                    return _tts_mock.make_object({ type = "Card" })
                end)
                deck.takeObject = take_spy
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "reorderdeck01" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end

                local performed = Bridge.move_deck_top_to_bottom("player1")

                assert.is_false(
                    performed,
                    "finding 6: a 2-card deck's no-op must report it did not run, so callers pairing a "
                        .. "logical reorder with this mirror can skip the logical side too and stay in sync"
                )
                assert.spy(take_spy).was_not.called()
            end
        )

        it("no-ops on a degenerate single-card deck (type == Card, not Deck)", function()
            local take_spy = spy.new(function()
                return _tts_mock.make_object({ type = "Card" })
            end)
            local deck = _tts_mock.make_object({
                type = "Card",
                guid = "singlecarddeck",
                takeObject = take_spy,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "singlecarddeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            Bridge.move_deck_top_to_bottom("player1")

            assert.spy(take_spy).was_not.called()
        end)

        it("no-ops without a physical deck (graceful fallback, never throws)", function()
            -- No Bridge.set_deck_object called for this player.
            assert.has_no.errors(function()
                Bridge.move_deck_top_to_bottom("player1")
            end)
        end)

        it("never throws even when getData fails (CLR fault tolerance)", function()
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = "brokendeck",
                getData = function()
                    error("simulated CLR fault")
                end,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "brokendeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            assert.has_no.errors(function()
                Bridge.move_deck_top_to_bottom("player1")
            end)
        end)

        it("never throws, and never calls takeObject, when getPosition faults (CLR fault tolerance)", function()
            local contained = {
                { GUID = "cardA", Nickname = "CardA" },
                { GUID = "cardB", Nickname = "CardB" },
            }
            local take_spy = spy.new(function()
                return _tts_mock.make_object({ type = "Card" })
            end)
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = "brokenposdeck",
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    error("simulated CLR fault")
                end,
                takeObject = take_spy,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "brokenposdeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            assert.has_no.errors(function()
                Bridge.move_deck_top_to_bottom("player1")
            end)
            assert.spy(take_spy).was_not.called()
        end)

        it("never throws even when takeObject itself faults", function()
            local contained = {
                { GUID = "cardA", Nickname = "CardA" },
                { GUID = "cardB", Nickname = "CardB" },
            }
            local deck = make_mock_reorder_deck(contained)
            deck.takeObject = function()
                error("simulated CLR fault on takeObject")
            end
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "reorderdeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            assert.has_no.errors(function()
                Bridge.move_deck_top_to_bottom("player1")
            end)
        end)

        -- =====================================================
        -- Lock guard (live-discovered, 2026-08-05): driving the shipped
        -- functions against a REAL locked Deck in TTS showed insertion
        -- into a locked deck fails SILENTLY -- no throw, no error -- and
        -- this function used to return `true` anyway, stranding the taken
        -- card loose on the table while a caller pairing its own logical
        -- reorder to this return value (Death's Whisper) went ahead
        -- assuming the physical mirror had landed. Refusing before
        -- takeObject is what makes this safe: nothing ever leaves the
        -- deck, so nothing can be stranded.
        -- =====================================================
        describe("lock guard (live-discovered)", function()
            it(
                "refuses a locked deck and never calls takeObject "
                    .. "(load-bearing: this is what prevents the card loss)",
                function()
                    local contained = {
                        { GUID = "cardA", Nickname = "CardA" },
                        { GUID = "cardB", Nickname = "CardB" },
                        { GUID = "cardC", Nickname = "CardC" },
                    }
                    local deck = make_mock_reorder_deck(contained, "reorderdeck_locked")
                    deck.getLock = function()
                        return true
                    end
                    local take_spy = spy.new(function()
                        return _tts_mock.make_object({ type = "Card" })
                    end)
                    deck.takeObject = take_spy
                    Bridge.set_deck_object("player1", deck)
                    _G.getObjectFromGUID = function(g)
                        if g == "reorderdeck_locked" then
                            return deck
                        end
                        return original_getObjectFromGUID(g)
                    end

                    local performed, reason = Bridge.move_deck_top_to_bottom("player1")

                    assert.is_false(performed)
                    assert.is_string(reason)
                    assert.truthy(reason:find("lock"), "reason must name the lock cause")
                    assert.spy(take_spy).was_not.called()
                end
            )

            it("behaves exactly as before on an unlocked deck", function()
                local contained = {
                    { GUID = "cardA", Nickname = "CardA" },
                    { GUID = "cardB", Nickname = "CardB" },
                    { GUID = "cardC", Nickname = "CardC" },
                }
                local deck = make_mock_reorder_deck(contained, "reorderdeck_unlocked")
                deck.getLock = function()
                    return false
                end
                local take_spy = spy.new(function()
                    return _tts_mock.make_object({ type = "Card" })
                end)
                deck.takeObject = take_spy
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "reorderdeck_unlocked" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end

                local performed, reason = Bridge.move_deck_top_to_bottom("player1")

                assert.is_true(performed)
                assert.is_nil(reason)
                assert.spy(take_spy).was.called(1)
            end)

            it("does not break when the mock deck has no getLock method at all", function()
                local contained = {
                    { GUID = "cardA", Nickname = "CardA" },
                    { GUID = "cardB", Nickname = "CardB" },
                    { GUID = "cardC", Nickname = "CardC" },
                }
                -- Deliberately no getLock override on this deck -- older
                -- mocks / a wrapper that lacks the method entirely.
                local deck = make_mock_reorder_deck(contained, "reorderdeck_nolock")
                local take_spy = spy.new(function()
                    return _tts_mock.make_object({ type = "Card" })
                end)
                deck.takeObject = take_spy
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "reorderdeck_nolock" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end

                local performed = Bridge.move_deck_top_to_bottom("player1")

                assert.is_true(performed)
                assert.spy(take_spy).was.called(1)
            end)
        end)
    end)

    -- =========================================================
    -- take_deck_card_to_hand (Phase C Task 2 -- bridge primitive that
    -- Call the Fallen / Necromancy / Call Spellbound all build on: pull a
    -- named card out of a deck into the player's hand). Deck-scan pattern
    -- mirrors Bridge.move_card_from_discard_to_attachment_slot /
    -- move_card_from_discard_to_banish (getData().ContainedObjects, match
    -- on CardID then Nickname, takeObject the GUID). Deals via the
    -- existing Bridge.move_card_to_hand.
    -- =========================================================

    describe("take_deck_card_to_hand", function()
        local original_card_id_map
        local original_spawnObjectData, original_destroyObject, original_group

        before_each(function()
            -- Isolate from any deck guid cached by an earlier describe
            -- block (Bridge._deck_guids is not reset by the outer
            -- before_each -- only Bridge._deck_objects is).
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            -- Some later specs (resync_hand_from_physical, etc.) rely on
            -- the real CARD_ID_MAP loaded from card_id_map.lua -- restore
            -- it so the "matches by CardID" test's override doesn't leak.
            original_card_id_map = _G.CARD_ID_MAP
            _G.CARD_ID_MAP = _G.CARD_ID_MAP or {}
            -- The rollback path (round-2 findings 2/3) drives spawnObjectData
            -- / destroyObject / group -- save+restore so a test that spies on
            -- them doesn't leak into later describe blocks in this file
            -- (mirrors the move_deck_top_to_bottom describe block's pattern).
            original_spawnObjectData = _G.spawnObjectData
            original_destroyObject = _G.destroyObject
            original_group = _G.group
        end)

        after_each(function()
            _G.CARD_ID_MAP = original_card_id_map
            _G.spawnObjectData = original_spawnObjectData
            _G.destroyObject = original_destroyObject
            _G.group = original_group
        end)

        ---Build a mock Deck with fixed guid and ContainedObjects, plus a
        ---spy-able takeObject that returns a fresh card mock AND invokes
        ---the caller's callback_function synchronously with it (mirrors the
        ---draw_card spec's pattern at bridge_spec.lua:141-147 and, more
        ---importantly, proves the real implementation actually WIRES
        ---callback_function through -- round-1 review finding 1. A
        ---takeObject stub that ignores callback_function would silently
        ---hang any test relying on it, which is the point: it can no
        ---longer pass by taking a shortcut around the async contract).
        ---Returns the deck, the takeObject spy, and the taken card object
        ---(same instance every call, so a test can wire getObjectFromGUID
        ---to resolve its own guid explicitly instead of falling through to
        ---the mock's default auto-fabricating getObjectFromGUID).
        local function make_mock_search_deck(contained, opts)
            opts = opts or {}
            local guid = opts.guid or "searchdeck01"
            local taken_guid = opts.taken_guid or "takencard01"
            local taken_obj = _tts_mock.make_object({ guid = taken_guid })
            local take_spy = spy.new(function(args)
                if opts.take_returns_nil then
                    return nil
                end
                if args and type(args.callback_function) == "function" then
                    args.callback_function(taken_obj)
                end
                return taken_obj
            end)
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = guid,
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    return { x = 20, y = 1.05, z = -10 }
                end,
                takeObject = opts.take_override or take_spy,
            })
            return deck, take_spy, taken_obj
        end

        it("finds a named card by Nickname, takes it via callback_function, and deals it to hand", function()
            local contained = {
                { GUID = "c1guid", Nickname = "Distractor" },
                { GUID = "c2guid", Nickname = "TargetCard" },
            }
            local deck, take_spy = make_mock_search_deck(contained)
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "searchdeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

            assert.spy(take_spy).was.called(1)
            local args = take_spy.calls[1].vals[1]
            assert.are.equal("c2guid", args.guid)
            -- Face-down deck (z=180) needs y=90, not y=180, to spawn the
            -- card face-up (the draw_relic_to_unit quirk).
            assert.are.equal(90, args.rotation[2] or args.rotation.y)
            -- The plan-mandated shape: takeObject must be given a
            -- callback_function, not have its GUID work done off the
            -- synchronous return value (round-1 review finding 1).
            assert.is_function(args.callback_function)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            -- move_card_to_hand ran and recorded ownership.
            assert.are.equal("player1", Bridge._card_owners["takencard01"])
        end)

        it(
            "places the taken card using the takeObject callback_function's own object reference, "
                .. "not a same-frame GUID re-resolve (round-1 review finding 1)",
            function()
                local contained = { { GUID = "c1guid", Nickname = "TargetCard" } }
                local deck, _, taken_obj =
                    make_mock_search_deck(contained, { guid = "cbdeck01", taken_guid = "notyetresolvable01" })
                Bridge.set_deck_object("player1", deck)
                local place_spy = spy.on(taken_obj, "setPositionSmooth")
                _G.getObjectFromGUID = function(g)
                    if g == "cbdeck01" then
                        return deck
                    end
                    if g == "notyetresolvable01" then
                        -- The freshly spawned card is NOT resolvable by GUID
                        -- in this synchronous frame -- real TTS gives no
                        -- guarantee it is either. A correct implementation
                        -- must place the card via the object reference
                        -- takeObject's callback_function was handed, never
                        -- by re-resolving this GUID.
                        return nil
                    end
                    -- Falls through to the mock's default auto-fabricating
                    -- getObjectFromGUID for anything else (e.g. the static
                    -- hand zone guid) -- that fabrication is fine there,
                    -- it's the dynamically spawned card this test is
                    -- pinning down (round-1 review finding 4).
                    return original_getObjectFromGUID(g)
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                assert.spy(place_spy).was.called(1)
                assert.are.equal("player1", Bridge._card_owners["notyetresolvable01"])
            end
        )

        -- =====================================================
        -- Simplification wave (2026-08-04): `deck.putObject(card)` is
        -- live-verified to work for merging a card back into a deck (the
        -- same 2026-08-04 bridge probe that replaced
        -- Bridge.move_deck_top_to_bottom's rebuild). The old destroy+
        -- respawn rollback -- and the on_settled/Wait.time indirection it
        -- needed to report when it was actually done -- is gone;
        -- take_deck_card_to_hand's `finish` reports failure immediately
        -- again, the same shape fix round 1 originally had.
        -- =====================================================

        it(
            "reinserts the taken card via putObject when the hand zone can't be resolved after the "
                .. "take (round-1 finding 3)",
            function()
                local contained = {
                    { GUID = "c1guid", Nickname = "OtherCard" },
                    { GUID = "c2guid", Nickname = "TargetCard" },
                }
                local put_spy = spy.new(function() end)
                -- Distinct taken_guid: Bridge._card_owners is not reset by
                -- this describe block's before_each, and the default
                -- "takencard01" is set to "player1" by earlier specs in
                -- this file -- reusing it here would make the ownership
                -- assertion below pass for the wrong reason (leftover
                -- state, not this test's own behaviour).
                local deck, _, taken_obj =
                    make_mock_search_deck(contained, { guid = "nohandzonedeck01", taken_guid = "nohandzonecard01" })
                deck.putObject = put_spy
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "nohandzonedeck01" then
                        return deck
                    end
                    -- Deny the hand zone too -- simulates a genuinely
                    -- unresolvable hand zone (broken Config.GUIDS entry /
                    -- destroyed zone object).
                    return nil
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                -- putObject is fully synchronous -- cb reports failure
                -- right away, no deferred settle any more.
                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.is_nil(Bridge._card_owners["nohandzonecard01"])
                assert.spy(put_spy).was.called(1)
                -- `.refs` (not `.vals`) holds the ORIGINAL argument
                -- references -- luassert's spy deep-copies `.vals` for safe
                -- post-hoc inspection, so a reference-identity check against
                -- `.vals` always fails even when the real call received the
                -- exact same object (luassert/spy.lua's util.copyargs).
                assert.are.equal(taken_obj, put_spy.calls[1].refs[1])
            end
        )

        it(
            "reinserts the taken card via putObject when the taken card's GUID can't be read after "
                .. "removal (round-1 finding 3)",
            function()
                local contained = {
                    { GUID = "c1guid", Nickname = "OtherCard" },
                    { GUID = "c2guid", Nickname = "TargetCard" },
                }
                local faulty_card = _tts_mock.make_object({
                    guid = "faultycard01",
                    getGUID = function()
                        error("simulated stale wrapper CLR fault")
                    end,
                })
                local put_spy = spy.new(function() end)
                local deck = make_mock_search_deck(contained, {
                    guid = "rollbackdeck01",
                    take_override = function(args)
                        if args and type(args.callback_function) == "function" then
                            args.callback_function(faulty_card)
                        end
                        return faulty_card
                    end,
                })
                deck.putObject = put_spy
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "rollbackdeck01" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end

                local cb = spy.new(function() end)
                assert.has_no.errors(function()
                    Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)
                end)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.spy(put_spy).was.called(1)
                assert.are.equal(faulty_card, put_spy.calls[1].refs[1])
            end
        )

        it(
            "falls back to group() when the remaining deck has itself degenerated to a lone Card by "
                .. "the time the rollback runs (the same TTS convention Bridge.move_deck_top_to_bottom "
                .. "guards for can hit the rollback path too)",
            function()
                local contained = { { GUID = "c1guid", Nickname = "TargetCard" } }
                local faulty_card = _tts_mock.make_object({
                    guid = "degencard01",
                    getGUID = function()
                        error("simulated stale wrapper CLR fault")
                    end,
                })
                local remaining_card = _tts_mock.make_object({
                    type = "Card",
                    guid = "remainingcard01",
                })
                local deck = make_mock_search_deck(contained, {
                    guid = "degendeck01",
                    take_override = function(args)
                        -- Taking the only other card collapses this 2-card
                        -- deck into a lone remaining Card -- from here on,
                        -- re-resolving by GUID must find the Card, not a Deck.
                        _G.getObjectFromGUID = function(g)
                            if g == "degendeck01" then
                                return remaining_card
                            end
                            return original_getObjectFromGUID(g)
                        end
                        if args and type(args.callback_function) == "function" then
                            args.callback_function(faulty_card)
                        end
                        return faulty_card
                    end,
                })
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "degendeck01" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end
                local group_spy = spy.new(function() end)
                _G.group = group_spy

                local cb = spy.new(function() end)
                assert.has_no.errors(function()
                    Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)
                end)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.spy(group_spy).was.called(1)
                assert.are.equal(2, #group_spy.calls[1].vals[1])
            end
        )

        it(
            "re-resolves a FRESH deck wrapper for the rollback -- never the deck_obj captured in the "
                .. "initial resolve's closure (a stale wrapper CLR NullReferenceException there would "
                .. "bypass pcall)",
            function()
                local contained = { { GUID = "c1guid", Nickname = "TargetCard" } }
                local faulty_card = _tts_mock.make_object({
                    guid = "staleflowcard01",
                    getGUID = function()
                        error("simulated stale wrapper CLR fault on the taken card")
                    end,
                })
                local fresh_put_spy = spy.new(function() end)
                local fresh_deck = _tts_mock.make_object({
                    type = "Deck",
                    guid = "staleflowdeck01",
                    putObject = fresh_put_spy,
                })
                local stale_deck = _tts_mock.make_object({
                    type = "Deck",
                    guid = "staleflowdeck01",
                    getData = function()
                        return { ContainedObjects = contained }
                    end,
                    getPosition = function()
                        return { x = 20, y = 1.05, z = -10 }
                    end,
                    -- Trap: if the rollback ever touched the STALE
                    -- closure-captured wrapper instead of re-resolving, this
                    -- would fault (pcall-caught -- see the assertion below,
                    -- which instead proves the FRESH wrapper's putObject
                    -- ran, the real evidence a bare "no error" can't give).
                    putObject = function()
                        error("simulated stale wrapper CLR fault -- stale deck_obj touched after take")
                    end,
                    takeObject = function(args)
                        -- TTS destroys/recreates the deck GameObject the
                        -- moment this take collapses/consolidates it -- from
                        -- here on, getObjectFromGUID for the SAME guid
                        -- resolves a fresh wrapper, and the `stale_deck`
                        -- reference still closed over by
                        -- take_deck_card_to_hand's outer scope is stale.
                        _G.getObjectFromGUID = function(g)
                            if g == "staleflowdeck01" then
                                return fresh_deck
                            end
                            return original_getObjectFromGUID(g)
                        end
                        if args and type(args.callback_function) == "function" then
                            args.callback_function(faulty_card)
                        end
                        return faulty_card
                    end,
                })
                Bridge.set_deck_object("player1", stale_deck)
                _G.getObjectFromGUID = function(g)
                    if g == "staleflowdeck01" then
                        return stale_deck
                    end
                    return original_getObjectFromGUID(g)
                end

                local cb = spy.new(function() end)
                assert.has_no.errors(function()
                    Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)
                end)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                -- The rollback used the FRESH re-resolve, never the stale
                -- closure-captured wrapper.
                assert.spy(fresh_put_spy).was.called(1)
            end
        )

        it(
            "reports failure to cb SYNCHRONOUSLY once the rollback completes -- no deferred settle "
                .. "any more (that indirection existed only for the old destroy+respawn rebuild, which "
                .. "is gone: putObject is live-verified complete the moment the call returns)",
            function()
                local contained = {
                    { GUID = "c1guid", Nickname = "OtherCard" },
                    { GUID = "c2guid", Nickname = "TargetCard" },
                }
                local put_spy = spy.new(function() end)
                local deck = make_mock_search_deck(contained, { guid = "syncdeck01", taken_guid = "synccard01" })
                deck.putObject = put_spy
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "syncdeck01" then
                        return deck
                    end
                    -- Deny the hand zone -- forces the rollback path.
                    return nil
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                -- No callback_function/Wait.time hop to wait on any more --
                -- cb has ALREADY fired by the time take_deck_card_to_hand
                -- returns.
                assert.spy(put_spy).was.called(1)
                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
            end
        )

        -- =====================================================
        -- Bridge._reinsert_taken_card_into_deck's own behaviour, exercised
        -- directly for edge cases that are awkward to reach through
        -- take_deck_card_to_hand alone.
        -- =====================================================

        describe("_reinsert_taken_card_into_deck (direct)", function()
            local original_spawn2, original_destroy2, original_group2

            before_each(function()
                original_spawn2 = _G.spawnObjectData
                original_destroy2 = _G.destroyObject
                original_group2 = _G.group
                Bridge._deck_guids = { player1 = nil, player2 = nil }
                Bridge._deck_objects = {}
            end)

            after_each(function()
                _G.spawnObjectData = original_spawn2
                _G.destroyObject = original_destroy2
                _G.group = original_group2
            end)

            it(
                "merges the card into a real Deck via putObject, and calls neither destroyObject nor "
                    .. "spawnObjectData (the old rebuild is gone)",
                function()
                    local put_spy = spy.new(function() end)
                    local deck = _tts_mock.make_object({
                        type = "Deck",
                        guid = "directdeck01",
                        putObject = put_spy,
                    })
                    Bridge.set_deck_object("player1", deck)
                    _G.getObjectFromGUID = function(g)
                        if g == "directdeck01" then
                            return deck
                        end
                        return original_getObjectFromGUID(g)
                    end
                    local spawn_spy = spy.new(function() end)
                    local destroy_spy = spy.new(function() end)
                    _G.spawnObjectData = spawn_spy
                    _G.destroyObject = destroy_spy
                    local card = _tts_mock.make_object({ guid = "directcard01" })

                    Bridge._reinsert_taken_card_into_deck("player1", card)

                    assert.spy(put_spy).was.called(1)
                    -- `.refs` (not `.vals`) holds the ORIGINAL argument
                    -- references -- luassert's spy deep-copies `.vals`
                    -- (luassert/spy.lua's util.copyargs), so a reference-
                    -- identity check against `.vals` always fails.
                    assert.are.equal(card, put_spy.calls[1].refs[1])
                    assert.spy(spawn_spy).was_not.called()
                    assert.spy(destroy_spy).was_not.called()
                end
            )

            it("falls back to group() when the resolved object has degenerated to a lone Card", function()
                local remaining_card = _tts_mock.make_object({ type = "Card", guid = "remaining01" })
                Bridge.set_deck_object("player1", remaining_card)
                _G.getObjectFromGUID = function(g)
                    if g == "remaining01" then
                        return remaining_card
                    end
                    return original_getObjectFromGUID(g)
                end
                local group_spy = spy.new(function() end)
                _G.group = group_spy
                local card = _tts_mock.make_object({ guid = "directcard02" })

                Bridge._reinsert_taken_card_into_deck("player1", card)

                assert.spy(group_spy).was.called(1)
                -- `.refs[1]` is the ORIGINAL `{card, deck_obj}` table
                -- (luassert's spy only deep-copies `.vals`), so its own
                -- entries are the real object references too.
                local grouped = group_spy.calls[1].refs[1]
                assert.are.equal(card, grouped[1])
                assert.are.equal(remaining_card, grouped[2])
            end)

            it("parks the card visibly above the origin when no deck can be resolved at all", function()
                -- No Bridge.set_deck_object for this player -- nothing to
                -- merge into.
                local park_spy = spy.new(function() end)
                local card = _tts_mock.make_object({ guid = "directcard03", setPositionSmooth = park_spy })

                assert.has_no.errors(function()
                    Bridge._reinsert_taken_card_into_deck("player1", card)
                end)

                assert.spy(park_spy).was.called(1)
            end)

            it("SAYS SO when it parks a card at the origin (S41)", function()
                -- 🔴 The one exit that loses a card and told nobody. On a 2-card
                -- deck a failed second take lands here: the box is gone, the
                -- rollback has nowhere to put the card back, and before S41 the
                -- card simply appeared floating over the middle of the table with
                -- no line of chat to connect it to anything.
                local lines = {}
                _G.printToAll = function(msg)
                    table.insert(lines, tostring(msg))
                end
                local card = _tts_mock.make_object({ guid = "directcard05" })

                Bridge._reinsert_taken_card_into_deck("player1", card)

                local said = false
                for _, l in ipairs(lines) do
                    if l:find("origin", 1, true) then
                        said = true
                    end
                end
                assert.is_true(said, "a card parked at the table origin must be announced, not dropped silently")
            end)

            it("regroups with the lone Card at the deck home instead of parking at the origin (S41)", function()
                -- The better rollback, now that the collapse is understood: when
                -- the deck has degenerated to a bare Card the returning card can
                -- be grouped with it back into a real Deck -- the same fallback
                -- the `type ~= "Deck"` arm above already makes for a CACHED Card
                -- resolve, extended to the shape that actually happens (the deck
                -- GUID is dead, so the resolve answers nil and only the zone scan
                -- can find it).
                local original_getAllObjects = _G.getAllObjects
                finally(function()
                    _G.getAllObjects = original_getAllObjects
                end)
                local lone = _tts_mock.make_object({
                    type = "Card",
                    guid = "lonehome41",
                    getPosition = function()
                        return { x = 17, y = 0.95, z = -13 }
                    end,
                })
                _G.getAllObjects = function()
                    return { lone }
                end
                -- 🔴 The stub ANSWERS, because TTS does: `group` returns the
                -- object(s) it created, and S41 fix round 2 (L1-3) made that
                -- answer the evidence the rollback was handled. A stub returning
                -- nil models a group that formed nothing, which is the separate
                -- test below.
                local group_spy = spy.new(function()
                    return { _tts_mock.make_object({ guid = "regrouped41" }) }
                end)
                _G.group = group_spy
                local park_spy = spy.new(function() end)
                local card = _tts_mock.make_object({ guid = "directcard06", setPositionSmooth = park_spy })

                Bridge._reinsert_taken_card_into_deck("player1", card)

                assert.spy(group_spy).was.called(1)
                local grouped = group_spy.calls[1].refs[1]
                assert.are.equal(card, grouped[1])
                assert.are.equal(lone, grouped[2])
                assert.spy(park_spy).was_not.called("regrouped, so there is nothing to park")
            end)

            it("parks and BEACONS when group() groups nothing after all (S41 L1-3)", function()
                -- 🔴 The regroup arm returned as if it had handled the rollback
                -- whenever `pcall(group)` did not THROW -- so a group() that
                -- formed no deck (the objects gone, the call refused) skipped
                -- both the origin park and the "AND SAY SO" beacon two lines
                -- below it, and the card was lost silently. TTS answers a real
                -- group with the objects it created; nothing created means
                -- nothing handled.
                local original_getAllObjects = _G.getAllObjects
                finally(function()
                    _G.getAllObjects = original_getAllObjects
                end)
                local lines = {}
                _G.printToAll = function(msg)
                    table.insert(lines, tostring(msg))
                end
                local lone = _tts_mock.make_object({
                    type = "Card",
                    guid = "lonehome41b",
                    getPosition = function()
                        return { x = 17, y = 0.95, z = -13 }
                    end,
                })
                _G.getAllObjects = function()
                    return { lone }
                end
                _G.group = function()
                    return {}
                end
                local park_spy = spy.new(function() end)
                local card = _tts_mock.make_object({ guid = "directcard07", setPositionSmooth = park_spy })

                Bridge._reinsert_taken_card_into_deck("player1", card)

                assert.spy(park_spy).was.called(1, "a group that grouped nothing has not handled the rollback")
                local said = false
                for _, l in ipairs(lines) do
                    if l:find("origin", 1, true) then
                        said = true
                    end
                end
                assert.is_true(said, "and the lost card must still be announced")
            end)

            it("never putObjects a DYING zero-row Deck -- it regroups instead (S41 L5-3)", function()
                -- 🔴 The collapse shape the nil-resolve arm does NOT cover: for
                -- the rest of the take's own frame the dead box still types as
                -- "Deck", so a same-frame rollback walked past both collapse arms
                -- straight into `putObject` on the zero-row wrapper -- the object
                -- E.0c proved is fatal to touch with takeObject and which was
                -- never measured for putObject at all.
                local original_getAllObjects = _G.getAllObjects
                finally(function()
                    _G.getAllObjects = original_getAllObjects
                end)
                local put_spy = spy.new(function() end)
                local dying = _tts_mock.make_object({
                    type = "Deck",
                    guid = "dyingreinsert41",
                    getData = function()
                        return { ContainedObjects = {} }
                    end,
                    getQuantity = function()
                        return 0
                    end,
                    getPosition = function()
                        return { x = 17, y = 1.01, z = -13 }
                    end,
                    putObject = put_spy,
                })
                Bridge.set_deck_object("player1", dying)
                local lone = _tts_mock.make_object({
                    type = "Card",
                    guid = "lonehome41c",
                    getPosition = function()
                        return { x = 17, y = 0.95, z = -13 }
                    end,
                })
                _G.getAllObjects = function()
                    return { dying, lone }
                end
                _G.getObjectFromGUID = function(g)
                    if g == "dyingreinsert41" then
                        return dying
                    end
                    return original_getObjectFromGUID(g)
                end
                local group_spy = spy.new(function()
                    return { _tts_mock.make_object({ guid = "regrouped41c" }) }
                end)
                _G.group = group_spy
                local card = _tts_mock.make_object({ guid = "directcard08" })

                Bridge._reinsert_taken_card_into_deck("player1", card)

                assert.spy(put_spy).was_not.called("nothing may touch a zero-row wrapper")
                assert.spy(group_spy).was.called(1)
                local grouped = group_spy.calls[1].refs[1]
                assert.are.equal(card, grouped[1])
                assert.are.equal(lone, grouped[2], "the lone Card at the home is the deck now")
            end)

            it("never throws when putObject itself faults", function()
                local deck = _tts_mock.make_object({
                    type = "Deck",
                    guid = "faultyputdeck01",
                    putObject = function()
                        error("simulated CLR fault on putObject")
                    end,
                })
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "faultyputdeck01" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end
                local card = _tts_mock.make_object({ guid = "directcard04" })

                assert.has_no.errors(function()
                    Bridge._reinsert_taken_card_into_deck("player1", card)
                end)
            end)

            it("never throws when card_obj is nil", function()
                assert.has_no.errors(function()
                    Bridge._reinsert_taken_card_into_deck("player1", nil)
                end)
            end)

            -- =====================================================
            -- Lock guard (live-discovered, 2026-08-05): here the card is
            -- ALREADY out of the deck (this is take_deck_card_to_hand's
            -- rollback path) -- refusing would strand it, the opposite of
            -- what this function exists for. unlock -> putObject -> restore
            -- the previous lock state is the live-verified safe sequence
            -- (putObject is scripted and synchronous, so an immediate
            -- re-lock is safe here, unlike the merge in
            -- move_deck_top_to_bottom).
            -- =====================================================
            describe("lock guard (live-discovered)", function()
                it("unlocks, putObjects, and restores the lock to true on a locked deck", function()
                    local put_spy = spy.new(function() end)
                    local lock_calls = {}
                    local deck = _tts_mock.make_object({
                        type = "Deck",
                        guid = "lockeddeck01",
                        putObject = put_spy,
                        getLock = function()
                            return true
                        end,
                        setLock = function(v)
                            table.insert(lock_calls, v)
                        end,
                    })
                    Bridge.set_deck_object("player1", deck)
                    _G.getObjectFromGUID = function(g)
                        if g == "lockeddeck01" then
                            return deck
                        end
                        return original_getObjectFromGUID(g)
                    end
                    local card = _tts_mock.make_object({ guid = "lockedcard01" })

                    Bridge._reinsert_taken_card_into_deck("player1", card)

                    assert.spy(put_spy).was.called(1)
                    assert.are.same({ false, true }, lock_calls)
                end)

                it("does not lock an unlocked deck afterwards", function()
                    local put_spy = spy.new(function() end)
                    local lock_calls = {}
                    local deck = _tts_mock.make_object({
                        type = "Deck",
                        guid = "unlockeddeck01",
                        putObject = put_spy,
                        getLock = function()
                            return false
                        end,
                        setLock = function(v)
                            table.insert(lock_calls, v)
                        end,
                    })
                    Bridge.set_deck_object("player1", deck)
                    _G.getObjectFromGUID = function(g)
                        if g == "unlockeddeck01" then
                            return deck
                        end
                        return original_getObjectFromGUID(g)
                    end
                    local card = _tts_mock.make_object({ guid = "unlockedcard01" })

                    Bridge._reinsert_taken_card_into_deck("player1", card)

                    assert.spy(put_spy).was.called(1)
                    assert.are.same({}, lock_calls)
                end)

                it("restores the lock even when putObject throws", function()
                    local lock_calls = {}
                    local deck = _tts_mock.make_object({
                        type = "Deck",
                        guid = "faultlockeddeck01",
                        putObject = function()
                            error("simulated CLR fault on putObject")
                        end,
                        getLock = function()
                            return true
                        end,
                        setLock = function(v)
                            table.insert(lock_calls, v)
                        end,
                    })
                    Bridge.set_deck_object("player1", deck)
                    _G.getObjectFromGUID = function(g)
                        if g == "faultlockeddeck01" then
                            return deck
                        end
                        return original_getObjectFromGUID(g)
                    end
                    local card = _tts_mock.make_object({ guid = "faultlockedcard01" })

                    assert.has_no.errors(function()
                        Bridge._reinsert_taken_card_into_deck("player1", card)
                    end)

                    assert.are.same({ false, true }, lock_calls)
                end)

                it("does not break when the mock deck has no getLock method at all", function()
                    local put_spy = spy.new(function() end)
                    local deck = _tts_mock.make_object({
                        type = "Deck",
                        guid = "nolockdeck01",
                        putObject = put_spy,
                    })
                    Bridge.set_deck_object("player1", deck)
                    _G.getObjectFromGUID = function(g)
                        if g == "nolockdeck01" then
                            return deck
                        end
                        return original_getObjectFromGUID(g)
                    end
                    local card = _tts_mock.make_object({ guid = "nolockcard01" })

                    assert.has_no.errors(function()
                        Bridge._reinsert_taken_card_into_deck("player1", card)
                    end)
                    assert.spy(put_spy).was.called(1)
                end)
            end)
        end)

        it("matches by CardID when the entry has no Nickname", function()
            _G.CARD_ID_MAP = { ["500"] = "MappedCard" }
            local contained = {
                { GUID = "c1guid", CardID = "500" },
            }
            local deck = make_mock_search_deck(contained, { guid = "mappeddeck01", taken_guid = "takenmapped01" })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "mappeddeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "MappedCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
        end)

        it("callback(false, reason) when the name is not in the deck", function()
            local contained = {
                { GUID = "c1guid", Nickname = "SomethingElse" },
            }
            local deck, take_spy = make_mock_search_deck(contained, { guid = "missdeck01" })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "missdeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "NotThere", cb)

            assert.spy(take_spy).was_not.called()
            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
            assert.is_string(cb.calls[1].vals[2])
        end)

        it("callback(false, reason) when there is no deck object to resolve", function()
            -- No cached guid, and the default getAllObjects() zone-scan
            -- fallback finds nothing -- Bridge._resolve_deck returns nil.
            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "Anything", cb)

            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
            assert.is_string(cb.calls[1].vals[2])
        end)

        it("degenerate single-card deck (a bare Card object): moves it directly on a name match", function()
            local lone_card = _tts_mock.make_object({
                type = "Card",
                guid = "lonecard01",
                getName = function()
                    return "TargetCard"
                end,
            })
            Bridge.set_deck_object("player1", lone_card)
            _G.getObjectFromGUID = function(g)
                if g == "lonecard01" then
                    return lone_card
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            assert.are.equal("player1", Bridge._card_owners["lonecard01"])
        end)

        it(
            "clears the cached deck GUID/object after moving a degenerate single-card deck to hand "
                .. "(round-1 review finding 2)",
            function()
                local lone_card = _tts_mock.make_object({
                    type = "Card",
                    guid = "lonecard03",
                    getName = function()
                        return "TargetCard"
                    end,
                })
                Bridge.set_deck_object("player1", lone_card)
                _G.getObjectFromGUID = function(g)
                    if g == "lonecard03" then
                        return lone_card
                    end
                    return original_getObjectFromGUID(g)
                end
                -- Sanity: the cache is populated before the take, mirroring
                -- real play where a deck has been resolved/cached earlier.
                assert.are.equal("lonecard03", Bridge._deck_guids["player1"])

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                -- The deck is now empty: a cache still pointing at this (now
                -- relocated) card would make _resolve_deck -- and therefore
                -- Bridge.shuffle_deck -- keep treating the hand card as the
                -- deck.
                assert.is_nil(Bridge._deck_guids["player1"])
                assert.is_nil(Bridge._deck_objects["player1"])
            end
        )

        it("degenerate single-card deck: callback(false, reason) on a name mismatch", function()
            local lone_card = _tts_mock.make_object({
                type = "Card",
                guid = "lonecard02",
                getName = function()
                    return "SomeOtherCard"
                end,
            })
            Bridge.set_deck_object("player1", lone_card)
            _G.getObjectFromGUID = function(g)
                if g == "lonecard02" then
                    return lone_card
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
        end)

        it("never throws and calls back false when getData() faults (CLR fault tolerance)", function()
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = "brokensearchdeck",
                getData = function()
                    error("simulated CLR fault")
                end,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "brokensearchdeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)
            end)
            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
        end)

        it("never throws and calls back false when takeObject() faults", function()
            local contained = { { GUID = "c1guid", Nickname = "TargetCard" } }
            local deck = make_mock_search_deck(contained, {
                guid = "throwtakedeck",
                take_override = function()
                    error("simulated CLR fault on takeObject")
                end,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "throwtakedeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)
            end)
            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
        end)

        it("callback(false, reason) when takeObject() returns nil", function()
            local contained = { { GUID = "c1guid", Nickname = "TargetCard" } }
            local deck = make_mock_search_deck(contained, { guid = "niltakedeck", take_returns_nil = true })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "niltakedeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
            assert.is_string(cb.calls[1].vals[2])
        end)

        it("callback(false, reason) on nil/empty card_name and never throws", function()
            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_hand("player1", nil, cb)
            end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_hand("player1", "", cb)
            end)
            assert.spy(cb).was.called(2)
            assert.is_false(cb.calls[1].vals[1])
            assert.is_false(cb.calls[2].vals[1])
        end)

        it("defaults to a no-op callback when none is given and never throws", function()
            local contained = { { GUID = "c1guid", Nickname = "TargetCard" } }
            local deck = make_mock_search_deck(contained, { guid = "nocallbackdeck" })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "nocallbackdeck" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            assert.has_no.errors(function()
                Bridge.take_deck_card_to_hand("player1", "TargetCard", nil)
            end)
        end)

        -- =====================================================
        -- S41 / CA-47: THE COLLAPSED DECK, and why the degenerate arm above
        -- has never once run in a real game.
        --
        -- A one-card Deck does not stay a Deck. Live-measured 2026-09-14 on a
        -- real 2-card deck (.superpowers/sdd/s41-ca47-ca49/e0-measurements.md):
        -- the take that empties it leaves a bare `Card` carrying the ROW's own
        -- GUID, already in getAllObjects() at resting height, while the Deck's
        -- GUID dies. `_resolve_deck`'s zone scan is Deck-only, so the arm above
        -- -- which needs `_resolve_deck` to answer the Card -- is unreachable:
        -- the cached deck GUID resolves to nothing and nothing else ever hands
        -- back a Card.
        --
        -- "Collapsed" has THREE shapes, and only the third was known:
        --   (i)   `_resolve_deck` -> nil (a later frame);
        --   (ii)  a Deck-typed resolve with ZERO rows -- the DYING wrapper, in
        --         the same frame as the take that emptied it. takeObject on it
        --         throws a CLR NRE that bypasses pcall and silently aborts the
        --         rest of the callback, so it must never be called;
        --   (iii) `type ~= "Deck"`, the pre-existing arm.
        -- =====================================================

        describe("the collapsed deck (S41 CA-47)", function()
            local original_getAllObjects

            before_each(function()
                original_getAllObjects = _G.getAllObjects
                Bridge._deck_guids = { player1 = nil, player2 = nil }
                Bridge._deck_objects = {}
                Bridge._in_flight_take_guids = {}
            end)

            after_each(function()
                _G.getAllObjects = original_getAllObjects
                Bridge._in_flight_take_guids = {}
            end)

            ---A Card resting on the table at an explicit position, recording
            ---every move made on it. DECK_HOME_POSITIONS.player1 is (17, _, -13)
            ---(bridge.lua); a collapsed last card was measured at 0.00 from that
            ---home, resting y 0.95-1.00.
            local function card_at(guid, name, x, y, z, moves)
                return _tts_mock.make_object({
                    type = "Card",
                    guid = guid,
                    getName = function()
                        return name
                    end,
                    getPosition = function()
                        return { x = x, y = y, z = z }
                    end,
                    setLock = function() end,
                    setPositionSmooth = function(p)
                        table.insert(moves, p)
                    end,
                    setRotation = function() end,
                })
            end

            it("moves the lone Card at the deck home and clears the deck cache", function()
                local moves = {}
                local lone = card_at("lone41a", "TargetCard", 17, 0.95, -13, moves)
                -- M-4: the describe's before_each nils _deck_guids, so without
                -- this the `is_nil` below could not go red whatever the code did.
                -- Seed it with the DEAD box's guid, which is what the table really
                -- holds at this moment in play -- and make that guid resolve to
                -- nil, because a dead guid does. (tts_mock's default
                -- getObjectFromGUID fabricates an object for any guid, which would
                -- hand the take a typeless "deck" instead.)
                Bridge._deck_guids.player1 = "deadbox41a"
                Bridge._deck_objects.player1 = lone
                _G.getObjectFromGUID = function(g)
                    if g == "deadbox41a" then
                        return nil
                    end
                    return original_getObjectFromGUID(g)
                end
                _G.getAllObjects = function()
                    return { lone }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                assert.are.equal("lone41a", cb.calls[1].vals[3], "the guid is reported as the third argument")
                assert.are.equal(1, #moves, "the card itself is moved")
                assert.are.equal("player1", Bridge._card_owners["lone41a"])
                assert.is_nil(Bridge._deck_guids.player1, "the deck is gone -- the cache must not outlive it")
                assert.is_nil(Bridge._deck_objects.player1)
            end)

            it("refuses, and moves nothing, when the lone Card is a different card", function()
                local moves = {}
                local lone = card_at("lone41b", "SomethingElse", 17, 0.95, -13, moves)
                Bridge._deck_guids.player1 = "staledeck41"
                _G.getAllObjects = function()
                    return { lone }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.are.equal(0, #moves, "a card the caller did not ask for must stay where it is")
                assert.are.equal("staledeck41", Bridge._deck_guids.player1, "and the cache is not cleared")
            end)

            it("does NOT clear the cache when the placement itself fails", function()
                -- The cache clear says "this deck no longer exists". If the card
                -- never moved, it still does.
                local lone = _tts_mock.make_object({
                    type = "Card",
                    guid = "lone41c",
                    getName = function()
                        return "TargetCard"
                    end,
                    getPosition = function()
                        return { x = 17, y = 0.95, z = -13 }
                    end,
                    setLock = function() end,
                    setPositionSmooth = function()
                        error("TTS refused: the object is held")
                    end,
                    setRotation = function() end,
                })
                Bridge._deck_guids.player1 = "staledeck41c"
                _G.getAllObjects = function()
                    return { lone }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.are.equal("staledeck41c", Bridge._deck_guids.player1)
            end)

            it("ignores the seat's parked legacy card, 4.00 from the deck home", function()
                -- ASSET_POSITIONS.Red.legacy is (17, 0.96, -9). Same name, wrong
                -- object; LONE_CARD_HOME_RADIUS is 1.5 for exactly this reason.
                local moves = {}
                local legacy = card_at("legacy41", "TargetCard", 17, 0.96, -9, moves)
                _G.getAllObjects = function()
                    return { legacy }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.are.equal(0, #moves)
            end)

            it("ignores a card STAGED above the deck home by a take still in flight", function()
                -- 🔴 THE FIRST HALF OF THE CHAINED-TAKE TRAP. `takeObject` stages
                -- its card at deck_y + 3 with smooth = false, and the card is
                -- there, at the deck's own x/z, from the moment takeObject
                -- returns. Live-measured: it spawns at 3.98 and only falls to
                -- ~1.00 by frame 30. In the frame that matters it is 0.00 from
                -- the home and would win the scan outright -- so a second take
                -- chained off the first take's callback would "find" the card the
                -- first take just dealt and deal it a second time.
                -- LONE_CARD_MAX_Y = 2.0 is the band between the two heights.
                local moves = {}
                local staged = card_at("staged41", "TargetCard", 17, 3.98, -13, moves)
                _G.getAllObjects = function()
                    return { staged }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1], "a card in mid-air is not the deck")
                assert.are.equal(0, #moves, "and it must not be dealt a second time")
            end)

            it("skips a card whose take is still in flight even after it has settled", function()
                -- 🔴 THE SECOND HALF, and the DURABLE one. The y-band only
                -- separates the two heights inside the chain's own frame: by
                -- frame 30 the staged card rests at 1.00, the same height as the
                -- lone card. Bridge._in_flight_take_guids is what still tells
                -- them apart -- and the settled in-flight card here is placed
                -- CLOSER to the home than the real lone card, so "closest wins"
                -- picks it unless the skip is real.
                local in_flight_moves, lone_moves = {}, {}
                local in_flight = card_at("inflight41", "TargetCard", 17, 1.00, -13, in_flight_moves)
                local lone = card_at("lone41d", "TargetCard", 17.3, 0.95, -13.2, lone_moves)
                Bridge._in_flight_take_guids["inflight41"] = true
                _G.getAllObjects = function()
                    return { in_flight, lone }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                assert.are.equal("lone41d", cb.calls[1].vals[3])
                assert.are.equal(0, #in_flight_moves, "the card the other take is dealing must not move again")
                assert.are.equal(1, #lone_moves)
            end)

            it("skips a Card that is still SMOOTH-MOVING over the deck home (S41 L6-1)", function()
                -- 🔴 THE LIVE DEFECT, measured in the game on 2026-09-14 (E.4).
                -- `Bridge.draw_card` takes with `position = <hand zone>` and TTS's
                -- DEFAULT smooth, so TTS spawns the card AT THE DECK -- y ~= 1.0,
                -- distance 0.00 -- and glides it to the hand over ~30 frames. For
                -- all of those frames a drawn card is a lone-Card candidate at
                -- resting height, inside the y-band, tying at distance 0.00 --
                -- and draw_card never writes `_in_flight_take_guids`, so neither
                -- existing filter sees it. Measured outcome: a drawn card won the
                -- scan and the take reported "'Answer the Call' not found in
                -- deck" on a deck that was lying right there.
                -- isSmoothMoving() reads TRUE from the frame of the take until
                -- the card lands; the resting lone card reads FALSE.
                local drifting_moves, lone_moves = {}, {}
                local drifting = card_at("drifting41", "TargetCard", 17, 0.99, -13, drifting_moves)
                drifting.isSmoothMoving = function()
                    return true
                end
                local lone = card_at("lone41f", "TargetCard", 17.3, 0.95, -13.2, lone_moves)
                _G.getAllObjects = function()
                    return { drifting, lone }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                assert.are.equal("lone41f", cb.calls[1].vals[3], "a card TTS is still flying is never the deck")
                assert.are.equal(0, #drifting_moves, "and a card already on its way somewhere is not dealt again")
            end)

            it("does NOT reject a Card that has no isSmoothMoving method at all (S41 L6-1)", function()
                -- The other half of the same guard, and the reason it is pcall'd:
                -- absence is not rejection. Every other fixture in this suite, and
                -- any object TTS hands back without the method, must still be
                -- eligible -- a missing method may never mean "this is not the
                -- deck", which would take the collapse arms out of reach again.
                local moves = {}
                local lone = card_at("lone41g", "TargetCard", 17, 0.95, -13, moves)
                _G.getAllObjects = function()
                    return { lone }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                assert.are.equal(1, #moves)
            end)

            it("tells 'no Card at the home' apart from 'every candidate was rejected' (S41 L5-4)", function()
                -- 🔴 THE MIRROR READS THESE TWO OPPOSITE WAYS.
                -- `Bridge.NO_DECK_REASON` is HEADLESS: no physical layer at all,
                -- so the logical move stands and nothing is repaired. A Card that
                -- IS at the home and was REJECTED -- airborne, in flight, still
                -- gliding -- is a real divergence: the engine says the card left
                -- the deck and the table says it did not. Reported with the same
                -- string, it was recorded as `ok = true` with nothing moved and
                -- no beacon.
                local moves = {}
                local drifting = card_at("drifting41b", "TargetCard", 17, 0.99, -13, moves)
                drifting.isSmoothMoving = function()
                    return true
                end
                _G.getAllObjects = function()
                    return { drifting }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                local reason = cb.calls[1].vals[2]
                assert.is_string(reason)
                assert.is_nil(
                    string.find(reason, Bridge.NO_DECK_REASON, 1, true),
                    "a card that is right there is not 'no deck object' -- the mirror must repair, not shrug"
                )
                assert.are.equal(0, #moves)
            end)

            it("still reports NO_DECK_REASON when there is no Card at the home at all (S41 L5-4)", function()
                -- The headless direction, unchanged: every busted spec with no
                -- physical fixture lands here, and reporting a failure would turn
                -- every tutor into a no-op that still charges its echo.
                _G.getAllObjects = function()
                    return {}
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.is_not_nil(string.find(cb.calls[1].vals[2], Bridge.NO_DECK_REASON, 1, true))
            end)

            it("refuses a loose Card while the seat's LOGICAL deck still lists more (S41 L5-5)", function()
                -- 🔴 A NIL RESOLVE IS NOT PROOF OF A COLLAPSE. With a cold cache
                -- and the box dragged further than DECK_HOME_RADIUS (8) off home,
                -- `_resolve_deck` answers nil and this arm would consume ANY
                -- same-named Card within 1.5 of the home -- a card the seat just
                -- drew and set down, a card an opponent parked there. The
                -- engine's own list is the corroboration that costs nothing:
                -- every caller pops it before the mirror, so at the moment of a
                -- genuine last-card take it holds at most one entry.
                local moves = {}
                local loose = card_at("loose41", "TargetCard", 17, 0.95, -13, moves)
                _G.getAllObjects = function()
                    return { loose }
                end
                State.players.player1.deck = { "TargetCard", "B", "C", "D", "E" }

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.are.equal(0, #moves, "a five-card deck has no last card lying loose on the table")
                assert.is_nil(
                    string.find(cb.calls[1].vals[2], Bridge.NO_DECK_REASON, 1, true),
                    "and it is a divergence to repair, not a headless seat to shrug at"
                )
            end)

            it("keeps the in-flight mark until the TERMINAL has run, so a chained take sees it (S41 L5-2)", function()
                -- 🔴 THE ONE CASE THE TABLE EXISTS FOR, AND THE ORDERING DEFEATED
                -- IT. The mark was cleared one line BEFORE the `finish` that
                -- starts the next take, so during a chained take -- Choice of
                -- Brutality's second take, a legacy re-reading deck[1] -- the
                -- table was empty and only the y-band was guarding. The y-band
                -- separates a staged card from a resting one ONLY inside the
                -- chain's own frame: a staged card falls to ~1.00 by frame 30
                -- (E.0 finding 3), which is the lone card's own resting height,
                -- and TTS is free to deliver `callback_function` that late.
                -- Two rows of the SAME NAME, because with different names the
                -- name test would catch the mistake; with the same name the
                -- chain simply deals one card twice.
                local rows = {
                    { GUID = "dupe41a", Nickname = "TargetCard" },
                    { GUID = "dupe41b", Nickname = "TargetCard" },
                }
                local first_moves, second_moves = {}, {}
                local first = card_at("dupe41a", "TargetCard", 17, 1.00, -13, first_moves)
                local second = card_at("dupe41b", "TargetCard", 17.3, 0.95, -13.2, second_moves)
                local collapsed = false
                local box = _tts_mock.make_object({
                    type = "Deck",
                    guid = "dupedeck41",
                    getData = function()
                        return { ContainedObjects = collapsed and {} or rows }
                    end,
                    getQuantity = function()
                        return collapsed and 0 or #rows
                    end,
                    getPosition = function()
                        return { x = 17, y = 0.98, z = -13 }
                    end,
                    takeObject = function(args)
                        -- The take that leaves ONE row collapses the box: the
                        -- last row is a bare Card at the home from the instant
                        -- this returns, and the wrapper starts dying.
                        collapsed = true
                        if args and args.callback_function then
                            args.callback_function(first)
                        end
                        return first
                    end,
                })
                Bridge.set_deck_object("player1", box)
                _G.getAllObjects = function()
                    return { box, first, second }
                end
                _G.getObjectFromGUID = function(g)
                    if g == "dupedeck41" then
                        return box
                    end
                    return original_getObjectFromGUID(g)
                end
                -- Both copies are already out of the engine's list: the chain
                -- pops before it mirrors.
                State.players.player1.deck = {}

                local second_cb = spy.new(function() end)
                local first_cb = spy.new(function()
                    Bridge.take_deck_card_to_banish("player1", "TargetCard", second_cb)
                end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", first_cb)

                assert.spy(first_cb).was.called(1)
                assert.spy(second_cb).was.called(1)
                assert.is_true(second_cb.calls[1].vals[1])
                assert.are.equal("dupe41b", second_cb.calls[1].vals[3], "the chained take deals the OTHER copy")
                assert.are.equal(1, #first_moves, "the first copy is dealt exactly once")
                assert.are.equal(1, #second_moves)
            end)

            it("hands the lone Card OBJECT back as the fourth callback argument (S41 L6-2)", function()
                -- 🔴 WHY AN OBJECT AND NOT ONLY A GUID. A card a take has just
                -- spawned is not guaranteed resolvable by `getObjectFromGUID` in
                -- the frame it was taken -- that is the whole reason `place` is
                -- handed the object instead of re-resolving it. A caller that
                -- later has to put that card back (Chaotic Impulse's two
                -- put-it-back exits) had only the guid, and reduced the take to
                -- exactly the lookup the core avoids.
                local moves = {}
                local lone = card_at("lone41h", "TargetCard", 17, 0.95, -13, moves)
                _G.getAllObjects = function()
                    return { lone }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                -- `refs`, not `vals`: luassert deep-copies `vals`, so only `refs`
                -- can answer "the same object", which is the whole claim here.
                assert.are.equal(lone, cb.calls[1].refs[4], "the object itself comes back with the guid")
            end)

            it("finds the lone Card through the DYING zero-row Deck, and never takes from it", function()
                -- Shape (ii). Inside the callback of the take that emptied the
                -- deck, the cached GUID still resolves: type "Deck",
                -- getQuantity() 0, ContainedObjects EMPTY and readable. A
                -- takeObject on that wrapper throws a CLR NullReferenceException
                -- that bypasses pcall and silently aborts the rest of the
                -- callback, so a single call here is a failure, not a detail.
                local moves = {}
                local take_spy = spy.new(function() end)
                local dying = _tts_mock.make_object({
                    type = "Deck",
                    guid = "dying41",
                    getData = function()
                        return { ContainedObjects = {} }
                    end,
                    getQuantity = function()
                        return 0
                    end,
                    getPosition = function()
                        return { x = 17, y = 1.01, z = -13 }
                    end,
                    takeObject = take_spy,
                })
                Bridge.set_deck_object("player1", dying)
                local lone = card_at("lone41e", "TargetCard", 17, 0.95, -13, moves)
                _G.getAllObjects = function()
                    return { dying, lone }
                end
                _G.getObjectFromGUID = function(g)
                    if g == "dying41" then
                        return dying
                    end
                    return original_getObjectFromGUID(g)
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(take_spy).was_not.called()
                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                assert.are.equal("lone41e", cb.calls[1].vals[3])
                assert.are.equal(1, #moves)
                assert.is_nil(Bridge._deck_guids.player1)
            end)

            it("still says 'not found' for a zero-row Deck with no lone Card behind it", function()
                local dying = _tts_mock.make_object({
                    type = "Deck",
                    guid = "dying41b",
                    getData = function()
                        return { ContainedObjects = {} }
                    end,
                    getPosition = function()
                        return { x = 17, y = 1.01, z = -13 }
                    end,
                })
                Bridge.set_deck_object("player1", dying)
                _G.getAllObjects = function()
                    return { dying }
                end
                _G.getObjectFromGUID = function(g)
                    if g == "dying41b" then
                        return dying
                    end
                    return original_getObjectFromGUID(g)
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.spy(cb).was.called(1)
                assert.is_false(cb.calls[1].vals[1])
                assert.is_string(cb.calls[1].vals[2])
            end)

            it("records the row guid as in flight while a real take is open, and clears it after", function()
                -- The bookkeeping the skip above depends on. A guid left set
                -- would blind every later scan at that home for the session.
                local seen_during
                local contained = { { GUID = "rowguid41", Nickname = "TargetCard" } }
                local taken_obj = _tts_mock.make_object({ guid = "rowguid41" })
                local deck = _tts_mock.make_object({
                    type = "Deck",
                    guid = "inflightdeck41",
                    getData = function()
                        return { ContainedObjects = contained }
                    end,
                    getPosition = function()
                        return { x = 17, y = 0.98, z = -13 }
                    end,
                    takeObject = function(args)
                        seen_during = Bridge._in_flight_take_guids["rowguid41"]
                        if args and args.callback_function then
                            args.callback_function(taken_obj)
                        end
                        return taken_obj
                    end,
                })
                Bridge.set_deck_object("player1", deck)
                _G.getObjectFromGUID = function(g)
                    if g == "inflightdeck41" then
                        return deck
                    end
                    return original_getObjectFromGUID(g)
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

                assert.is_true(seen_during, "the row is marked in flight before takeObject is issued")
                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                assert.is_nil(Bridge._in_flight_take_guids["rowguid41"], "and unmarked once the callback is done")
            end)
        end)
    end)

    -- =========================================================
    -- S41 / CA-47: deck -> banish and deck -> discard.
    --
    -- Neither primitive existed. The only deck->anywhere physical take landed in
    -- the HAND zone, and the hand is a destination no banish or discard effect
    -- wants: something has to move the card out again, and a card parked there
    -- is a card the player can play. Choice of Brutality ("banish the other")
    -- and the legacy passives that bin the top card need the card to go
    -- straight to the pile.
    --
    -- DISCARD_POSITIONS.player1 = (20, 1.05, -13), BANISH_POSITIONS.player1 =
    -- (23, 1.05, -13), both stacked by 0.15 per card already on the pile.
    -- =========================================================

    describe("take_deck_card_to_banish / take_deck_card_to_discard (S41 CA-47)", function()
        local original_getAllObjects

        before_each(function()
            original_getAllObjects = _G.getAllObjects
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            Bridge._deck_objects = {}
            Bridge._in_flight_take_guids = {}
        end)

        after_each(function()
            _G.getAllObjects = original_getAllObjects
        end)

        ---A deck whose takeObject honours a `guid` row match and hands the card
        ---to callback_function, like the real one. `moves` records every
        ---placement the taken card receives.
        local function wire_deck(names, opts)
            opts = opts or {}
            local contained = {}
            for i, n in ipairs(names) do
                table.insert(contained, { GUID = string.format("row%03d", i), Nickname = n })
            end
            local moves, rotations = {}, {}
            local taken = _tts_mock.make_object({
                guid = "takenpile01",
                type = "Card",
                setLock = function() end,
                setPositionSmooth = function(p)
                    table.insert(moves, p)
                end,
                setRotation = function(r)
                    table.insert(rotations, r)
                end,
            })
            local take_spy = spy.new(function(args)
                if opts.take_returns_nil then
                    return nil
                end
                if args and type(args.callback_function) == "function" then
                    args.callback_function(taken)
                end
                return taken
            end)
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = "piledeck01",
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    return { x = 17, y = 0.98, z = -13 }
                end,
                takeObject = take_spy,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "piledeck01" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end
            return deck, take_spy, moves, rotations
        end

        it("banish: takes the named row and stacks it on the banish pile, face up", function()
            local _, take_spy, moves, rotations = wire_deck({ "Alpha", "TargetCard" })
            State.players.player1.banish = { "Older" }

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_banish("player1", "TargetCard", cb)

            assert.spy(take_spy).was.called(1)
            assert.are.equal("row002", take_spy.calls[1].vals[1].guid, "by NAME, not by position")
            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            assert.are.equal("takenpile01", cb.calls[1].vals[3], "the guid comes back as the third argument")
            assert.are.equal(1, #moves)
            assert.are.equal(23, moves[1].x)
            assert.are.equal(-13, moves[1].z)
            assert.are.equal(1.05 + 0.15, moves[1].y, "stacked above the one card already banished")
            assert.are.same({ x = 0, y = 0, z = 0 }, rotations[1], "banish lies face up")
        end)

        it("discard: takes the named row and stacks it on the discard pile", function()
            local _, _, moves, rotations = wire_deck({ "TargetCard", "Alpha" })
            State.players.player1.discard = { "One", "Two" }

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_discard("player1", "TargetCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            assert.are.equal(1, #moves)
            assert.are.equal(20, moves[1].x)
            assert.are.equal(-13, moves[1].z)
            assert.are.equal(1.05 + 2 * 0.15, moves[1].y, "stacked above the two cards already discarded")
            assert.are.same({ x = 0, y = 180, z = 0 }, rotations[1])
        end)

        it("hands the taken card OBJECT back as the fourth callback argument (S41 L6-2)", function()
            -- The normal-take arm of the same contract as the lone-Card one
            -- above: the object `callback_function` was handed, never a
            -- same-frame re-resolve of its guid.
            wire_deck({ "TargetCard" })

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_discard("player1", "TargetCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            assert.are.equal("takenpile01", cb.calls[1].vals[3])
            local obj = cb.calls[1].vals[4]
            assert.is_table(obj, "a caller that cannot re-resolve the guid still gets the card")
            assert.are.equal("takenpile01", obj.getGUID())
        end)

        it("reports FAILURE, and moves nothing, when takeObject declines", function()
            local _, _, moves = wire_deck({ "TargetCard" }, { take_returns_nil = true })

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_banish("player1", "TargetCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
            assert.is_string(cb.calls[1].vals[2])
            assert.are.equal(0, #moves)
        end)

        it("reports FAILURE when the name is not in the deck, without taking anything", function()
            local _, take_spy = wire_deck({ "Alpha", "Bravo" })

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_discard("player1", "TargetCard", cb)

            assert.spy(take_spy).was_not.called()
            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
        end)

        it("reports FAILURE on no deck and on an empty name, and never throws", function()
            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_banish("player1", "Anything", cb)
            end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_discard("player1", "", cb)
            end)
            assert.spy(cb).was.called(2)
            assert.is_false(cb.calls[1].vals[1])
            assert.is_false(cb.calls[2].vals[1])
        end)

        it("does not throw when the deck resolve itself faults -- the G1 path", function()
            -- Reachable from a spell resolver inside a decision callback under a
            -- continuations drain, where a throw re-advances the drain.
            Bridge._resolve_deck = function()
                error("stale wrapper")
            end

            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_discard("player1", "TargetCard", cb)
            end)
            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
        end)

        it("reaches the collapsed deck's last card too -- both piles share the core", function()
            local moves = {}
            local lone = _tts_mock.make_object({
                type = "Card",
                guid = "lonepile41",
                getName = function()
                    return "TargetCard"
                end,
                getPosition = function()
                    return { x = 17, y = 0.95, z = -13 }
                end,
                setLock = function() end,
                setPositionSmooth = function(p)
                    table.insert(moves, p)
                end,
                setRotation = function() end,
            })
            _G.getAllObjects = function()
                return { lone }
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_banish("player1", "TargetCard", cb)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            assert.are.equal(23, moves[1].x, "and it lands on the banish pile, not in the hand")
        end)

        it("reports SUCCESS when the card moved and only the rotation threw (M-8)", function()
            -- 🔴 One pcall used to wrap the move AND the rotation, and its result
            -- was the return value. A rotation that faults on a card that has
            -- already left for the pile reads as "the placement failed", and the
            -- core then calls _reinsert_taken_card_into_deck on a card in flight
            -- to the discard -- putObject'ing a card that is no longer where the
            -- rollback thinks it is. The old movers had the same combined pcall
            -- but threw the result away; making the return meaningful made this
            -- reachable.
            local contained = { { GUID = "rowrot", Nickname = "TargetCard" } }
            local moves = {}
            local taken = _tts_mock.make_object({
                guid = "takenrot41",
                type = "Card",
                setLock = function() end,
                setPositionSmooth = function(p)
                    table.insert(moves, p)
                end,
                setRotation = function()
                    error("TTS refused the rotation")
                end,
            })
            local put_spy = spy.new(function() end)
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = "rotdeck41",
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    return { x = 17, y = 0.98, z = -13 }
                end,
                putObject = put_spy,
                takeObject = function(args)
                    if args and args.callback_function then
                        args.callback_function(taken)
                    end
                    return taken
                end,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "rotdeck41" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_discard("player1", "TargetCard", cb)

            assert.are.equal(1, #moves, "the card really went to the pile")
            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1], "so the take SUCCEEDED -- the rotation is cosmetic")
            assert.spy(put_spy).was_not.called("and nothing tried to put it back in the deck")
        end)

        it("the HAND placer reports SUCCESS too when only the rotation threw (S41 L1-2)", function()
            -- 🔴 M-8 WAS FIXED ON ONE SIBLING ONLY. `_place_card_obj_on_pile`
            -- splits the move and the rotation; `Bridge._place_card_obj_in_hand`
            -- -- the destination all four production callers of
            -- take_deck_card_to_hand use -- still had them under one pcall, with
            -- its result alone deciding the return AND the ownership record. A
            -- card that reached the hand zone and then faulted on a cosmetic
            -- setRotation read as "the placement failed", and the core then
            -- putObject'd a card already in flight to the hand.
            local moves = {}
            local card = _tts_mock.make_object({
                type = "Card",
                guid = "handrot41",
                setLock = function() end,
                setPositionSmooth = function(p)
                    table.insert(moves, p)
                end,
                setRotation = function()
                    error("TTS refused the rotation")
                end,
            })
            local hand_zone = _tts_mock.make_object({
                guid = Config.GUIDS.red_hand_zone,
                getPosition = function()
                    return { x = 0, y = 1, z = -28 }
                end,
            })
            _G.getObjectFromGUID = function(g)
                if g == Config.GUIDS.red_hand_zone then
                    return hand_zone
                end
                return original_getObjectFromGUID(g)
            end

            local placed = Bridge._place_card_obj_in_hand("player1", card, "handrot41")

            assert.are.equal(1, #moves, "the card really went to the hand zone")
            assert.is_true(placed, "so the placement SUCCEEDED -- the rotation is cosmetic")
            assert.are.equal("player1", Bridge._card_owners["handrot41"], "and the owner is recorded")
        end)
    end)

    -- =========================================================
    -- S41: the hand LIFT in the two pile movers.
    --
    -- A card the TTS hand zone owns is re-laid-out by the zone the instant a
    -- plain setPositionSmooth tries to carry it away -- it snaps back into the
    -- hand bar and the move silently never happens (measured S40; the same
    -- workaround `_park_deployed_card`'s `lift_first` carries). Reachable now
    -- that a deck take can send one card to a pile while an earlier card of the
    -- same chain is still in the hand.
    -- =========================================================

    describe("move_card_to_discard / move_card_to_banish lift out of the hand zone (S41)", function()
        ---@return table card, table calls
        local function tracked_card(guid)
            local calls = {}
            local card = _tts_mock.make_object({
                type = "Card",
                guid = guid,
                setLock = function(v)
                    table.insert(calls, { name = "setLock", arg = v })
                end,
                setPosition = function(p)
                    table.insert(calls, { name = "setPosition", arg = p })
                end,
                setPositionSmooth = function(p)
                    table.insert(calls, { name = "setPositionSmooth", arg = p })
                end,
                setRotation = function() end,
            })
            return card, calls
        end

        local function names_of(calls)
            local out = {}
            for _, c in ipairs(calls) do
                table.insert(out, c.name)
            end
            return out
        end

        ---Put `held` in player1's hand zone and make `card` resolvable.
        local function wire_hand(card, held)
            local zone = _tts_mock.make_object({
                guid = Config.GUIDS.red_hand_zone,
                getObjects = function()
                    return held
                end,
                getPosition = function()
                    return { x = 0, y = 5, z = -28 }
                end,
            })
            _G.getObjectFromGUID = function(g)
                if g == Config.GUIDS.red_hand_zone then
                    return zone
                end
                if g == card.getGUID() then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
        end

        it("discard: unlocks and setPositions a hand-owned card before the smooth move", function()
            local card, calls = tracked_card("handcard41")
            wire_hand(card, { card })

            Bridge.move_card_to_discard("player1", "handcard41")

            assert.are.same({ "setLock", "setPosition", "setPositionSmooth" }, names_of(calls))
            assert.is_false(calls[1].arg, "unlocked first -- a locked card ignores setPosition too")
            assert.are.equal(20, calls[2].arg.x, "lifted straight to the pile, not to some staging point")
        end)

        it("banish: same lift", function()
            local card, calls = tracked_card("handcard41b")
            wire_hand(card, { card })

            Bridge.move_card_to_banish("player1", "handcard41b")

            assert.are.same({ "setLock", "setPosition", "setPositionSmooth" }, names_of(calls))
            assert.are.equal(23, calls[2].arg.x)
        end)

        it("does NOT lift a card the hand zone does not hold -- the control", function()
            -- The control matters: a lift on a table card is a teleport, and it
            -- would make the smooth move it is supposed to enable invisible.
            local card, calls = tracked_card("tablecard41")
            local other = _tts_mock.make_object({ guid = "someoneelse41" })
            wire_hand(card, { other })

            Bridge.move_card_to_discard("player1", "tablecard41")

            assert.are.same({ "setLock", "setPositionSmooth" }, names_of(calls))
        end)
    end)

    -- =========================================================
    -- S41: Bridge.pile_card_names -- a read-only census of a seat's pile.
    -- Two cards dropped on one slot merge into a Deck, so both shapes count.
    -- =========================================================

    describe("pile_card_names (S41)", function()
        local original_getAllObjects

        before_each(function()
            original_getAllObjects = _G.getAllObjects
        end)

        after_each(function()
            _G.getAllObjects = original_getAllObjects
        end)

        it("reads a loose Card sitting on the discard pile", function()
            _G.getAllObjects = function()
                return {
                    _tts_mock.make_object({
                        type = "Card",
                        guid = "d1",
                        getName = function()
                            return "Alpha"
                        end,
                        getPosition = function()
                            return { x = 20, y = 1.05, z = -13 }
                        end,
                    }),
                }
            end

            assert.are.same({ "Alpha" }, Bridge.pile_card_names("player1", "discard"))
        end)

        it("reads the rows of a merged Deck sitting on the banish pile", function()
            _G.getAllObjects = function()
                return {
                    _tts_mock.make_object({
                        type = "Deck",
                        guid = "b1",
                        getData = function()
                            return {
                                ContainedObjects = { { Nickname = "Alpha" }, { Nickname = "Bravo" } },
                            }
                        end,
                        getPosition = function()
                            return { x = 23, y = 1.2, z = -13 }
                        end,
                    }),
                }
            end

            assert.are.same({ "Alpha", "Bravo" }, Bridge.pile_card_names("player1", "banish"))
        end)

        it("ignores objects that are not on that pile, and unknown pile names", function()
            _G.getAllObjects = function()
                return {
                    _tts_mock.make_object({
                        type = "Card",
                        guid = "far",
                        getName = function()
                            return "Alpha"
                        end,
                        getPosition = function()
                            -- The DECK home, 3.00 away in x from the discard
                            -- pile -- and PILE_SCAN_TOL_XZ is 1.4 (fix round 1,
                            -- M-1: 2.0 made the discard and banish windows
                            -- overlap on [21, 22]).
                            return { x = 17, y = 0.98, z = -13 }
                        end,
                    }),
                }
            end

            assert.are.same({}, Bridge.pile_card_names("player1", "discard"))
            assert.are.same({}, Bridge.pile_card_names("player1", "hand"))
            assert.are.same({}, Bridge.pile_card_names("nobody", "discard"))
        end)

        it("returns an empty list, and never throws, when getAllObjects faults", function()
            _G.getAllObjects = function()
                error("simulated CLR fault")
            end

            local names
            assert.has_no.errors(function()
                names = Bridge.pile_card_names("player1", "banish")
            end)
            assert.are.same({}, names)
        end)

        -- Fix round 1 -- M-1.

        it("never reports ONE card on BOTH piles", function()
            -- 🔴 The discard (x=20) and the banish (x=23) are 3.0 apart, so a
            -- per-axis window of 2.0 spans [18,22] and [21,25] -- they OVERLAP on
            -- [21,22]. This read exists to reconcile the physical piles against
            -- the logical ones; a card counted twice makes them disagree in a way
            -- no repair can fix, and it is Stage 3's bot that reads it.
            _G.getAllObjects = function()
                return {
                    _tts_mock.make_object({
                        type = "Card",
                        guid = "between",
                        getName = function()
                            return "Alpha"
                        end,
                        getPosition = function()
                            return { x = 21.5, y = 1.05, z = -13 }
                        end,
                    }),
                }
            end

            local on_discard = Bridge.pile_card_names("player1", "discard")
            local on_banish = Bridge.pile_card_names("player1", "banish")

            assert.is_false(
                #on_discard > 0 and #on_banish > 0,
                "a card 1.5 from BOTH pile centres belongs to neither -- it must not be counted twice"
            )
        end)

        it("still reads a TALL pile -- a thirteenth card is not in mid-air", function()
            -- 🔴 THE REGRESSION THE OBVIOUS Y-FILTER WOULD HAVE CAUSED. Piles
            -- stack at 0.15 from a base of 1.05, so `y <= LONE_CARD_MAX_Y` (2.0)
            -- silently drops everything past the SIXTH card. A discard pile
            -- routinely holds more than six.
            _G.getAllObjects = function()
                return {
                    _tts_mock.make_object({
                        type = "Card",
                        guid = "high",
                        getName = function()
                            return "Alpha"
                        end,
                        getPosition = function()
                            -- 1.05 + 13 * 0.15
                            return { x = 20, y = 3.0, z = -13 }
                        end,
                    }),
                }
            end

            assert.are.same({ "Alpha" }, Bridge.pile_card_names("player1", "discard"))
        end)

        it("ignores a card floating far above the pile", function()
            _G.getAllObjects = function()
                return {
                    _tts_mock.make_object({
                        type = "Card",
                        guid = "floating",
                        getName = function()
                            return "Alpha"
                        end,
                        getPosition = function()
                            return { x = 20, y = 12, z = -13 }
                        end,
                    }),
                }
            end

            assert.are.same({}, Bridge.pile_card_names("player1", "discard"))
        end)
    end)

    -- =========================================================
    -- S41 fix round 1: the in-flight table's lifecycle and the reason strings.
    -- =========================================================

    describe("the in-flight take table (S41 fix round 1)", function()
        local original_getAllObjects

        before_each(function()
            original_getAllObjects = _G.getAllObjects
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            Bridge._deck_objects = {}
            Bridge._in_flight_take_guids = {}
        end)

        after_each(function()
            _G.getAllObjects = original_getAllObjects
            Bridge._in_flight_take_guids = {}
        end)

        ---A deck whose takeObject hands back a real object and NEVER calls back.
        local function silent_deck()
            local contained = { { GUID = "rowsilent", Nickname = "TargetCard" } }
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = "silentdeck41",
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    return { x = 17, y = 0.98, z = -13 }
                end,
                takeObject = function()
                    return _tts_mock.make_object({ guid = "rowsilent" })
                end,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "silentdeck41" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end
            return deck
        end

        it("unmarks a guid whose callback never arrives, instead of leaking it for the session", function()
            -- 🔴 M-2. Every synchronous exit and all four callback arms clear the
            -- mark, but "takeObject returned an object and TTS never called back"
            -- reaches none of them. A stale entry blinds the lone-Card scan for
            -- that GUID for the rest of the session -- silently, and the deck it
            -- blinds is the one the player is about to run out of.
            silent_deck()
            _tts_mock.wait_time_defer(true)

            Bridge.take_deck_card_to_hand("player1", "TargetCard", function() end)

            assert.is_true(Bridge._in_flight_take_guids["rowsilent"], "marked while the take is genuinely open")

            _tts_mock.wait_time_step()

            assert.is_nil(Bridge._in_flight_take_guids["rowsilent"], "and swept once it is plainly never coming")
        end)

        it("never throws when a spec has nil'd the in-flight table", function()
            -- M-3. The READ side is `type(...) == "table"` guarded; the write was
            -- not, and G1 says this path may never throw.
            silent_deck()
            Bridge._in_flight_take_guids = nil

            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)
            end)
            assert.is_table(Bridge._in_flight_take_guids, "and the table is put back")
        end)
    end)

    describe("take refusal wording (S41 fix round 1, M-5)", function()
        it("keeps take_deck_card_to_hand's original reason strings verbatim", function()
            -- The brief said arm (iii) and the placement arm were unchanged for
            -- the four existing callers. Two strings had in fact drifted.
            local lone_card = _tts_mock.make_object({
                type = "Card",
                guid = "lonewording41",
                getName = function()
                    return "TargetCard"
                end,
                setLock = function() end,
                setPositionSmooth = function()
                    error("TTS refused: the object is held")
                end,
            })
            Bridge.set_deck_object("player1", lone_card)
            _G.getObjectFromGUID = function(g)
                if g == "lonewording41" then
                    return lone_card
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

            assert.are.equal("could not move degenerate deck card to hand", cb.calls[1].vals[2])
        end)

        it("keeps the placement arm's original reason string verbatim", function()
            local contained = { { GUID = "rowword", Nickname = "TargetCard" } }
            local taken = _tts_mock.make_object({
                guid = "takenword41",
                setLock = function() end,
                setPositionSmooth = function()
                    error("TTS refused")
                end,
            })
            local deck = _tts_mock.make_object({
                type = "Deck",
                guid = "worddeck41",
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    return { x = 17, y = 0.98, z = -13 }
                end,
                putObject = function() end,
                takeObject = function(args)
                    if args and args.callback_function then
                        args.callback_function(taken)
                    end
                    return taken
                end,
            })
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "worddeck41" then
                    return deck
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)

            assert.is_false(cb.calls[1].vals[1])
            assert.are.equal("could not place taken card in hand zone", cb.calls[1].vals[2])
        end)

        it("names its OWN destination on the pile takers", function()
            local lone_card = _tts_mock.make_object({
                type = "Card",
                guid = "lonewording42",
                getName = function()
                    return "TargetCard"
                end,
                setLock = function() end,
                setPositionSmooth = function()
                    error("TTS refused: the object is held")
                end,
            })
            Bridge.set_deck_object("player1", lone_card)
            _G.getObjectFromGUID = function(g)
                if g == "lonewording42" then
                    return lone_card
                end
                return original_getObjectFromGUID(g)
            end

            local cb = spy.new(function() end)
            Bridge.take_deck_card_to_banish("player1", "TargetCard", cb)

            assert.is_false(cb.calls[1].vals[1])
            assert.is_truthy(
                cb.calls[1].vals[2]:find("banish", 1, true),
                "a reason that says 'to hand' about a banish sends the reader the wrong way"
            )
        end)
    end)

    -- =========================================================
    -- _resolve_deck zone-scan fallback: must not mistake the discard/
    -- banish pile for the deck (round-2 review finding 1)
    -- =========================================================

    describe("_resolve_deck zone-scan fallback (round-2 review finding 1)", function()
        local original_getAllObjects

        before_each(function()
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            Bridge._deck_objects = {}
            original_getAllObjects = _G.getAllObjects
        end)

        after_each(function()
            _G.getAllObjects = original_getAllObjects
        end)

        local function make_pile_deck(guid, position)
            return _tts_mock.make_object({
                type = "Deck",
                guid = guid,
                getPosition = function()
                    return position
                end,
            })
        end

        it(
            "does not return player1's discard pile as the deck when no real deck is cached/present "
                .. "(discard sits at DISCARD_POSITIONS.player1, z<-5 -- the same side of the table as the "
                .. "real deck, which is all the old zone scan checked)",
            function()
                local discard_pile = make_pile_deck("discardpile01", { x = 20, y = 1.05, z = -13 })
                _G.getAllObjects = function()
                    return { discard_pile }
                end

                assert.is_nil(Bridge._resolve_deck("player1"))
            end
        )

        it("does not return player1's banish pile as the deck", function()
            local banish_pile = make_pile_deck("banishpile01", { x = 23, y = 1.05, z = -13 })
            _G.getAllObjects = function()
                return { banish_pile }
            end

            assert.is_nil(Bridge._resolve_deck("player1"))
        end)

        it("does not return player2's discard or banish pile as player2's deck", function()
            local discard_pile = make_pile_deck("discardpile02p2", { x = -20, y = 1.05, z = 13 })
            local banish_pile = make_pile_deck("banishpile02p2", { x = -23, y = 1.05, z = 13 })
            _G.getAllObjects = function()
                return { discard_pile, banish_pile }
            end

            assert.is_nil(Bridge._resolve_deck("player2"))
        end)

        it("still finds the real deck via zone scan when it sits at the deck's own x position", function()
            local real_deck = make_pile_deck("realdeck01", { x = 17, y = 1.05, z = -13 })
            _G.getAllObjects = function()
                return { real_deck }
            end

            assert.are.equal(real_deck, Bridge._resolve_deck("player1"))
        end)

        it(
            "still resolves the real deck via zone scan after it has been dragged off its home x "
                .. "(finding 8, 2026-08-05 whole-branch review: players drag decks -- the earlier fix "
                .. "required the scan to land within 1.5 of x=17, so a deck nudged to x=15 -- nowhere "
                .. "near either decoy -- silently broke every physical deck op for the player with no "
                .. "beacon)",
            function()
                local dragged_deck = make_pile_deck("dragged01", { x = 15, y = 1.05, z = -13 })
                _G.getAllObjects = function()
                    return { dragged_deck }
                end

                assert.are.equal(dragged_deck, Bridge._resolve_deck("player1"))
            end
        )

        it(
            "does not resolve a merged pile resting in player1's deployed-card row as that seat's "
                .. "draw deck (the row MOVED; slot 11 is now inside DECK_HOME_RADIUS)",
            function()
                -- p1 slot 11 is (13.5, -19.5) and DECK_HOME_POSITIONS.player1
                -- is (17, -13): sqrt(3.5^2 + 6.5^2) = 7.38, inside
                -- DECK_HOME_RADIUS = 8. The nearest DECOY_X band (20) is 6.5
                -- away, far outside DECOY_X_EXCLUSION = 1.0, so that filter
                -- does not catch it either. Two cards dropped on one slot
                -- merge into a Deck-typed object, which makes this pile the
                -- ordinary consequence of a double-park rather than a corner.
                --
                -- Under the pre-move geometry the only in-radius slots were at
                -- x = 20 and 22.5, both sitting in a decoy band, so the
                -- exposure is NEW. Both assertions are needed: a scan that
                -- returns nil but caches the GUID anyway is just as fatal,
                -- because Bridge._deck_guids is the fast path for the rest of
                -- the session and draw_card would then deal the player their
                -- own deployed unit cards.
                local merged_row_pile = make_pile_deck("mergedrow01", { x = 13.5, y = 1.05, z = -19.5 })
                _G.getAllObjects = function()
                    return { merged_row_pile }
                end

                assert.is_nil(Bridge._resolve_deck("player1"))
                assert.is_nil(Bridge._deck_guids.player1)
            end
        )

        it("does not resolve a merged pile in player2's row either -- that seat mirrors exactly", function()
            -- p2 slot 11 is (-13.5, 19.5) against a deck home of (-17, 13):
            -- the same 7.38, the same miss on the decoy bands.
            local merged_row_pile = make_pile_deck("mergedrow02", { x = -13.5, y = 1.05, z = 19.5 })
            _G.getAllObjects = function()
                return { merged_row_pile }
            end

            assert.is_nil(Bridge._resolve_deck("player2"))
            assert.is_nil(Bridge._deck_guids.player2)
        end)

        it(
            "picks the real deck over decoy discard/banish piles when all three are present in the scan "
                .. "(round-2 finding 1: the old scan returned 'the first object with type==Deck and z<-5', "
                .. "so decoy ordering mattered -- it must not any more)",
            function()
                local discard_pile = make_pile_deck("discardpile03", { x = 20, y = 1.05, z = -13 })
                local banish_pile = make_pile_deck("banishpile03", { x = 23, y = 1.05, z = -13 })
                local real_deck = make_pile_deck("realdeck03", { x = 17, y = 1.05, z = -13 })
                -- Decoys ordered BEFORE the real deck -- a scan that still
                -- returned "the first Deck with z<-5" would return the
                -- discard pile here.
                _G.getAllObjects = function()
                    return { discard_pile, banish_pile, real_deck }
                end

                assert.are.equal(real_deck, Bridge._resolve_deck("player1"))
            end
        )

        it(
            "end-to-end: after take_deck_card_to_hand empties a degenerate single-card deck, "
                .. "shuffle_deck does not shuffle the discard pile (the exact Call the Fallen failure "
                .. "scenario the finding describes)",
            function()
                local lone_card = _tts_mock.make_object({
                    type = "Card",
                    guid = "lastcard01",
                    getName = function()
                        return "TargetCard"
                    end,
                })
                Bridge.set_deck_object("player1", lone_card)
                local discard_pile = make_pile_deck("discardpile04", { x = 20, y = 1.05, z = -13 })
                local discard_shuffle_spy = spy.new(function() end)
                discard_pile.shuffle = discard_shuffle_spy
                _G.getObjectFromGUID = function(g)
                    if g == "lastcard01" then
                        return lone_card
                    end
                    return original_getObjectFromGUID(g)
                end
                _G.getAllObjects = function()
                    return { discard_pile }
                end

                local cb = spy.new(function() end)
                Bridge.take_deck_card_to_hand("player1", "TargetCard", cb)
                assert.spy(cb).was.called(1)
                assert.is_true(cb.calls[1].vals[1])
                -- The cache is now nil (round-1 finding 2 fix) -- Call the
                -- Fallen's caller shuffles right after taking the card.
                Bridge.shuffle_deck("player1")

                assert.spy(discard_shuffle_spy).was_not.called()
            end
        )

        -- =====================================================
        -- Re-ruling wave (2026-08-04), R2: _try_zone_scan's `obj.type`
        -- read is touched on every enumerated object OUTSIDE any pcall
        -- (the exact line the round-2 "physical mirror fault" spec's own
        -- comment names as the CLR-NRE-bypasses-pcall risk,
        -- feedback_tts_stale_userdata). getAllObjects() can hand back a
        -- wrapper for an object TTS has already destroyed/recreated
        -- elsewhere; touching ANY field on that wrapper -- even a plain
        -- `.type` read, not a method call -- can fault. A real CLR
        -- NullReferenceException bypasses Lua pcall regardless of where
        -- it's placed, so this can't be proven against a genuine CLR
        -- fault from busted -- but the SAME observable contract
        -- (`_resolve_deck` must return nil, not throw, when a stale
        -- wrapper is in the scan) is reproducible with a plain Lua
        -- `setmetatable({}, { __index = error(...) })` proxy, the same
        -- technique `bridge_spec.lua`'s `detect_zone_card` "survives when
        -- getName/getNickname throw" spec already uses for the identical
        -- class of fault on a different call site.
        -- =====================================================

        it(
            "skips a destroyed-object wrapper that throws on `.type` access during the zone scan, "
                .. "instead of faulting the whole resolve (R2: stale wrapper CLR fault hardening)",
            function()
                local stale_wrapper = setmetatable({}, {
                    __index = function(_, key)
                        error("cannot access field " .. tostring(key) .. " -- object destroyed", 2)
                    end,
                })
                local real_deck = make_pile_deck("realdeck05", { x = 17, y = 1.05, z = -13 })
                _G.getAllObjects = function()
                    return { stale_wrapper, real_deck }
                end

                local resolved
                assert.has_no.errors(function()
                    resolved = Bridge._resolve_deck("player1")
                end)
                assert.are.equal(real_deck, resolved)
            end
        )

        it(
            "returns nil instead of throwing when the only object in the zone scan is a "
                .. "stale/destroyed wrapper (R2)",
            function()
                local stale_wrapper = setmetatable({}, {
                    __index = function(_, key)
                        error("cannot access field " .. tostring(key) .. " -- object destroyed", 2)
                    end,
                })
                _G.getAllObjects = function()
                    return { stale_wrapper }
                end

                local resolved
                assert.has_no.errors(function()
                    resolved = Bridge._resolve_deck("player1")
                end)
                assert.is_nil(resolved)
            end
        )
    end)

    -- =========================================================
    -- _resolve_deck zone-scan fallback: the relic deck is not a draw deck
    -- (CRITICAL, whole-branch review finding 1, 2026-08-05)
    --
    -- The finding-8 revision replaced "deck must sit within 1.5 of its own
    -- home x" with "deck must NOT sit within 1.0 of a known discard/banish
    -- decoy x" -- too permissive. The relic deck sits at x=-17 (player2's
    -- home x, not a decoy x for EITHER player) on player1's z-half
    -- (z=-7 < -5), so the decoy-exclusion-only test passed it straight
    -- through. Coordinates below are the controller's live measurements
    -- from the running game (progress.md / task-6-report.md finding 1).
    -- =========================================================

    describe("_resolve_deck zone-scan fallback: relic deck rejection (CRITICAL finding 1)", function()
        local original_getAllObjects

        before_each(function()
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            Bridge._deck_objects = {}
            original_getAllObjects = _G.getAllObjects
        end)

        after_each(function()
            _G.getAllObjects = original_getAllObjects
        end)

        local function make_pile_deck(guid, position)
            return _tts_mock.make_object({
                type = "Deck",
                guid = guid,
                getPosition = function()
                    return position
                end,
            })
        end

        -- Controller-measured live positions (authoritative).
        local player1_draw_deck_pos = { x = 17.0, y = 1.1, z = -13.0 }
        local player2_draw_deck_pos = { x = -17.0, y = 1.1, z = 13.0 }
        local relic_deck_pos = { x = -17.0, y = 2.9, z = -7.0 }
        local relic_deck_spare_pos = { x = -150.0, y = 1.8, z = 0.0 }

        it("resolves player1's real draw deck via zone scan at its live-measured position", function()
            local real_deck = make_pile_deck("686312", player1_draw_deck_pos)
            _G.getAllObjects = function()
                return { real_deck }
            end

            assert.are.equal(real_deck, Bridge._resolve_deck("player1"))
        end)

        it("resolves player2's real draw deck via zone scan at its live-measured position", function()
            local real_deck = make_pile_deck("6b4e8e", player2_draw_deck_pos)
            _G.getAllObjects = function()
                return { real_deck }
            end

            assert.are.equal(real_deck, Bridge._resolve_deck("player2"))
        end)

        it(
            "does NOT resolve the relic deck as player1's draw deck when the scan is the only "
                .. "candidate (the exact regression: relic sits at x=-17, z=-7 -- on player1's "
                .. "z<-5 half, nowhere near either decoy x)",
            function()
                local relic_deck = make_pile_deck("b850d4", relic_deck_pos)
                _G.getAllObjects = function()
                    return { relic_deck }
                end

                assert.is_nil(Bridge._resolve_deck("player1"))
            end
        )

        it("does NOT resolve the relic deck as player2's draw deck either", function()
            local relic_deck = make_pile_deck("b850d4", relic_deck_pos)
            _G.getAllObjects = function()
                return { relic_deck }
            end

            assert.is_nil(Bridge._resolve_deck("player2"))
        end)

        it("does NOT resolve the spare relic deck (x=-150) as either player's draw deck", function()
            local spare = make_pile_deck("05485f", relic_deck_spare_pos)
            _G.getAllObjects = function()
                return { spare }
            end

            assert.is_nil(Bridge._resolve_deck("player1"))
            assert.is_nil(Bridge._resolve_deck("player2"))
        end)

        it(
            "picks player1's real draw deck over the relic deck when both are present, even when "
                .. "the relic deck is enumerated FIRST (order must not matter -- this is the exact "
                .. "shape of the CRITICAL bug: _deck_guids.player1 unset, getAllObjects returns the "
                .. "relic deck before the real deck)",
            function()
                local relic_deck = make_pile_deck("b850d4", relic_deck_pos)
                local real_deck = make_pile_deck("686312", player1_draw_deck_pos)
                _G.getAllObjects = function()
                    return { relic_deck, real_deck }
                end

                assert.are.equal(real_deck, Bridge._resolve_deck("player1"))
                -- And the cache now holds the REAL deck's GUID, not the relic's.
                assert.are.equal("686312", Bridge._deck_guids.player1)
            end
        )

        it("does not cache the relic deck's GUID as player1's deck (permanent-cache half of the bug)", function()
            local relic_deck = make_pile_deck("b850d4", relic_deck_pos)
            _G.getAllObjects = function()
                return { relic_deck }
            end

            Bridge._resolve_deck("player1")

            assert.is_nil(Bridge._deck_guids.player1)
        end)

        it("still resolves a deck nudged a few units off home even with the relic deck also in scan", function()
            local nudged_deck = make_pile_deck("nudged01", { x = 15, y = 1.1, z = -13 })
            local relic_deck = make_pile_deck("b850d4", relic_deck_pos)
            _G.getAllObjects = function()
                return { relic_deck, nudged_deck }
            end

            assert.are.equal(nudged_deck, Bridge._resolve_deck("player1"))
        end)
    end)

    -- =========================================================
    -- Integration: mulligan uses Bridge when available
    -- =========================================================

    describe("mulligan integration", function()
        it("mulligan draws use Bridge.draw_cards", function()
            -- Fill deck with enough cards for mulligan
            local deck = {}
            for i = 1, 30 do
                table.insert(deck, "Card" .. i)
            end
            State.players.player1.deck = deck

            -- Auto-keep on first mulligan
            State._decision_auto_resolver = function(decision)
                if decision.type == "mulligan" then
                    return "keep"
                end
            end

            local draw_spy = spy.on(Bridge, "draw_cards")
            Bidding._mulligan_round("player1", 0, function() end)
            assert.spy(draw_spy).was.called(1)
            Bridge.draw_cards:revert()
        end)

        it("mulligan with reshuffles uses Bridge.return_hand_to_deck and Bridge.shuffle_deck", function()
            local deck = {}
            for i = 1, 30 do
                table.insert(deck, "Card" .. i)
            end
            State.players.player1.deck = deck

            -- Take mulligan once, then keep
            local call_count = 0
            State._decision_auto_resolver = function(decision)
                if decision.type == "mulligan" then
                    call_count = call_count + 1
                    if call_count == 1 then
                        return "mulligan"
                    end
                    return "keep"
                end
            end

            local return_spy = spy.on(Bridge, "return_hand_to_deck")
            local shuffle_spy = spy.on(Bridge, "shuffle_deck")

            Bidding._mulligan_round("player1", 0, function() end)

            assert.spy(return_spy).was.called(1)
            assert.spy(shuffle_spy).was.called(1)

            Bridge.return_hand_to_deck:revert()
            Bridge.shuffle_deck:revert()
        end)

        it("aborts the round -- no shuffle, no draw -- when return_hand_to_deck refuses", function()
            -- A locked physical deck makes return_hand_to_deck refuse with the
            -- hand still intact. Going on to shuffle_deck would BAKE IN the
            -- divergence: _resync_logical_deck_from_physical would overwrite
            -- the logical deck from the physical one, erasing the cards that
            -- are still sitting in the player's hand.
            local deck = {}
            for i = 1, 30 do
                table.insert(deck, "Card" .. i)
            end
            State.players.player1.deck = deck
            State.players.player1.hand = { "H1", "H2", "H3" }

            local original_return = Bridge.return_hand_to_deck
            Bridge.return_hand_to_deck = function()
                return false, "deck is locked"
            end
            local shuffle_spy = spy.on(Bridge, "shuffle_deck")
            local draw_spy = spy.on(Bridge, "draw_cards")
            State._decision_auto_resolver = function(decision)
                if decision.type == "mulligan" then
                    return "keep"
                end
            end

            local done = false
            Bidding._mulligan_round("player1", 1, function()
                done = true
            end)

            assert.is_true(done)
            assert.spy(shuffle_spy).was_not.called()
            assert.spy(draw_spy).was_not.called()
            -- The hand the player already had is untouched.
            assert.are.same({ "H1", "H2", "H3" }, State.players.player1.hand)
            assert.are.equal(30, #State.players.player1.deck)

            Bridge.shuffle_deck:revert()
            Bridge.draw_cards:revert()
            Bridge.return_hand_to_deck = original_return
            State._decision_auto_resolver = nil
        end)
    end)

    -- =========================================================
    -- spawn_bid_zones
    -- =========================================================

    describe("spawn_bid_zones", function()
        it("creates one shared ScriptingTrigger; both player keys map to its GUID", function()
            -- Bid acceptance is now a single battlefield-sized zone. Both
            -- _bid_zone_guids entries point at the same spawned GUID so the
            -- existing per-player accessor API keeps working without change.
            local spawned = {}
            _G.spawnObject = function(params)
                local obj = _tts_mock.make_object({
                    type = params.type,
                    guid = "bz_" .. (#spawned + 1),
                })
                table.insert(spawned, params)
                if params.callback_function then
                    params.callback_function(obj)
                end
                return obj
            end

            Bridge.spawn_bid_zones()

            assert.are.equal(1, #spawned)
            assert.are.equal("ScriptingTrigger", spawned[1].type)
            assert.is_not_nil(Bridge._bid_zone_guids.player1)
            assert.are.equal(Bridge._bid_zone_guids.player1, Bridge._bid_zone_guids.player2)
        end)

        it("is idempotent when zones already exist", function()
            -- First spawn
            local spawn_count = 0
            _G.spawnObject = function(params)
                spawn_count = spawn_count + 1
                local obj = _tts_mock.make_object({
                    type = params.type,
                    guid = "bz_" .. spawn_count,
                })
                if params.callback_function then
                    params.callback_function(obj)
                end
                return obj
            end

            -- getObjectFromGUID returns objects for stored GUIDs
            _G.getObjectFromGUID = function(guid)
                if guid and guid:match("^bz_") then
                    return _tts_mock.make_object({ guid = guid })
                end
                return original_getObjectFromGUID(guid)
            end

            Bridge.spawn_bid_zones()
            local first_count = spawn_count
            Bridge.spawn_bid_zones()
            assert.are.equal(first_count, spawn_count)
        end)
    end)

    -- =========================================================
    -- detect_zone_card
    -- =========================================================

    describe("detect_zone_card", function()
        it("finds card in player1 hand", function()
            State.players.player1.hand = { "Alpha", "Beta", "Gamma" }
            local card = _tts_mock.make_object({
                getName = function()
                    return "Beta"
                end,
            })
            local name, pk = Bridge.detect_zone_card("zone1", card)
            assert.are.equal("Beta", name)
            assert.are.equal("player1", pk)
        end)

        it("finds card in player2 hand", function()
            State.players.player2.hand = { "Delta", "Epsilon" }
            local card = _tts_mock.make_object({
                getName = function()
                    return "Epsilon"
                end,
            })
            local name, pk = Bridge.detect_zone_card("zone1", card)
            assert.are.equal("Epsilon", name)
            assert.are.equal("player2", pk)
        end)

        it("returns nil for unknown card", function()
            State.players.player1.hand = { "Alpha" }
            State.players.player2.hand = { "Beta" }
            local card = _tts_mock.make_object({
                getName = function()
                    return "Unknown"
                end,
            })
            local name, pk = Bridge.detect_zone_card("zone1", card)
            assert.is_nil(name)
            assert.is_nil(pk)
        end)

        it("returns nil for empty name", function()
            State.players.player1.hand = { "Alpha" }
            local card = _tts_mock.make_object({
                getName = function()
                    return ""
                end,
            })
            local name, pk = Bridge.detect_zone_card("zone1", card)
            assert.is_nil(name)
            assert.is_nil(pk)
        end)

        it("falls back to getNickname when getName is empty", function()
            State.players.player1.hand = { "NickCard" }
            local card = _tts_mock.make_object({
                getName = function()
                    return ""
                end,
                getNickname = function()
                    return "NickCard"
                end,
            })
            local name, pk = Bridge.detect_zone_card("zone1", card)
            assert.are.equal("NickCard", name)
            assert.are.equal("player1", pk)
        end)

        it("trims whitespace from card name", function()
            State.players.player1.hand = { "Trimmed" }
            local card = _tts_mock.make_object({
                getName = function()
                    return "  Trimmed  "
                end,
            })
            local name, pk = Bridge.detect_zone_card("zone1", card)
            assert.are.equal("Trimmed", name)
            assert.are.equal("player1", pk)
        end)

        it("handles duplicate card names across players (returns first match)", function()
            State.players.player1.hand = { "Shared" }
            State.players.player2.hand = { "Shared" }
            local card = _tts_mock.make_object({
                getName = function()
                    return "Shared"
                end,
            })
            local name, pk = Bridge.detect_zone_card("zone1", card)
            assert.are.equal("Shared", name)
            assert.are.equal("player1", pk) -- player1 searched first
        end)

        it("survives when getName/getNickname throw (TTS userdata quirk)", function()
            State.players.player1.hand = { "Alpha" }
            -- Simulate a TTS userdata proxy whose __index throws on missing fields
            local card = setmetatable({}, {
                __index = function(_, key)
                    error("cannot access field " .. key, 2)
                end,
            })
            local name, pk
            assert.has_no.errors(function()
                name, pk = Bridge.detect_zone_card("zone1", card)
            end)
            assert.is_nil(name)
            assert.is_nil(pk)
        end)

        it("resolves a dropped card by CardID via CARD_ID_MAP", function()
            State.init()
            CARD_ID_MAP[55501] = "CardID Test Unit"
            table.insert(State.players.player1.hand, "CardID Test Unit")

            local card = _tts_mock.make_object({
                guid = "physcard1",
                _card_id = 55501,
                -- deliberately leave getName/getNickname at the default "" to prove
                -- the CardID path is used instead of the string accessors.
            })

            local name, pk = Bridge.detect_zone_card("zone-guid", card)
            assert.equals("CardID Test Unit", name)
            assert.equals("player1", pk)
        end)

        it("falls back to getName when CardID is not in CARD_ID_MAP", function()
            State.init()
            table.insert(State.players.player2.hand, "Fallback Card")

            local card = _tts_mock.make_object({
                guid = "physcard2",
                _card_id = 42424242, -- not in CARD_ID_MAP
                getName = function()
                    return "Fallback Card"
                end,
            })

            local name, pk = Bridge.detect_zone_card("zone-guid", card)
            assert.equals("Fallback Card", name)
            assert.equals("player2", pk)
        end)

        it("prefers GUID-tagged owner over name-search when both hands share the name", function()
            -- Same-deck scenario: both players picked the same seeker so their
            -- hands contain identical card names. Name-search alone always
            -- returns player1 (search order). The physical card's GUID is the
            -- only reliable disambiguator, recorded at draw time.
            State.init()
            State.players.player1.hand = { "Shared Card" }
            State.players.player2.hand = { "Shared Card" }
            Bridge._card_owners = { ["owned-by-p2"] = "player2" }

            local card = _tts_mock.make_object({
                guid = "owned-by-p2",
                getName = function()
                    return "Shared Card"
                end,
            })

            local name, pk = Bridge.detect_zone_card("zone-guid", card)
            assert.equals("Shared Card", name)
            assert.equals("player2", pk)
        end)

        it("falls back to name-search when GUID is not tagged", function()
            State.init()
            State.players.player1.hand = { "Lone Card" }
            Bridge._card_owners = {}

            local card = _tts_mock.make_object({
                guid = "untracked-guid",
                getName = function()
                    return "Lone Card"
                end,
            })

            local name, pk = Bridge.detect_zone_card("zone-guid", card)
            assert.equals("Lone Card", name)
            assert.equals("player1", pk)
        end)

        it("resolves a seeker card not in hand via seeker_card slot", function()
            -- The seeker card lives at the seeker zone slot, not the hand.
            -- detect_zone_card must still resolve ownership when a player
            -- drags it onto the table during deploy phase.
            State.init()
            State.players.player1.hand = {}
            State.players.player1.seeker_card = "Auric Evenhand"
            Bridge._card_owners = { ["seeker-p1-guid"] = "player1" }

            local card = _tts_mock.make_object({
                guid = "seeker-p1-guid",
                getName = function()
                    return "Auric Evenhand"
                end,
            })

            local name, pk = Bridge.detect_zone_card("zone-guid", card)
            assert.equals("Auric Evenhand", name)
            assert.equals("player1", pk)
        end)

        it("resolves seeker via seeker_card without a GUID owner tag", function()
            -- Setup may run before _card_owners is populated for the seeker
            -- (or after a save/load). Name match against seeker_card alone
            -- is enough when no hand contains the name.
            State.init()
            State.players.player2.hand = {}
            State.players.player2.seeker_card = "Vorendal the Dreadheart"
            Bridge._card_owners = {}

            local card = _tts_mock.make_object({
                guid = "untagged-seeker",
                getName = function()
                    return "Vorendal the Dreadheart"
                end,
            })

            local name, pk = Bridge.detect_zone_card("zone-guid", card)
            assert.equals("Vorendal the Dreadheart", name)
            assert.equals("player2", pk)
        end)

        it("disambiguates duplicate-seeker by position when both players picked the same seeker", function()
            -- Both players chose "Sigrith Andravos" — seeker_card is the
            -- same string on both sides. _card_owners isn't tagged for the
            -- dropped card. detect_zone_card must fall back to physical
            -- position (closer to player1's vs player2's seeker zone) so
            -- the dropped seeker is attributed to the correct player.
            State.init()
            State.players.player1.seeker_card = "Sigrith Andravos"
            State.players.player2.seeker_card = "Sigrith Andravos"
            Bridge._card_owners = {}

            -- Card dropped on Red side (x > 0) → player1.
            local red_card = _tts_mock.make_object({
                guid = "red-seeker",
                getName = function()
                    return "Sigrith Andravos"
                end,
                getPosition = function()
                    return { x = 5, y = 1, z = -3 }
                end,
            })
            local _, pk_red = Bridge.detect_zone_card("zone-guid", red_card)
            assert.equals("player1", pk_red)

            -- Card dropped on Blue side (x < 0) → player2.
            local blue_card = _tts_mock.make_object({
                guid = "blue-seeker",
                getName = function()
                    return "Sigrith Andravos"
                end,
                getPosition = function()
                    return { x = -5, y = 1, z = 3 }
                end,
            })
            local _, pk_blue = Bridge.detect_zone_card("zone-guid", blue_card)
            assert.equals("player2", pk_blue)
        end)

        it("uses _card_owners over position when both are available (duplicate seeker)", function()
            -- A correctly-tagged seeker GUID always wins over the position
            -- heuristic — useful once setup correctly registers the GUID.
            State.init()
            State.players.player1.seeker_card = "Sigrith Andravos"
            State.players.player2.seeker_card = "Sigrith Andravos"
            Bridge._card_owners = { ["tagged-blue-seeker"] = "player2" }

            -- Position would suggest player1 (x > 0), but the GUID tag
            -- correctly identifies it as player2's.
            local card = _tts_mock.make_object({
                guid = "tagged-blue-seeker",
                getName = function()
                    return "Sigrith Andravos"
                end,
                getPosition = function()
                    return { x = 5, y = 1, z = -3 }
                end,
            })

            local _, pk = Bridge.detect_zone_card("zone-guid", card)
            assert.equals("player2", pk)
        end)
    end)

    -- =========================================================
    -- get_bid_zone_player
    -- =========================================================

    describe("get_bid_zone_player", function()
        it("maps GUID to player_key", function()
            Bridge._bid_zone_guids = { player1 = "bz_p1", player2 = "bz_p2" }
            assert.are.equal("player1", Bridge.get_bid_zone_player("bz_p1"))
            assert.are.equal("player2", Bridge.get_bid_zone_player("bz_p2"))
        end)

        it("returns nil for non-bid zone GUID", function()
            Bridge._bid_zone_guids = { player1 = "bz_p1", player2 = "bz_p2" }
            assert.is_nil(Bridge.get_bid_zone_player("other_guid"))
        end)

        it("returns nil when no zones are set", function()
            Bridge._bid_zone_guids = { player1 = nil, player2 = nil }
            assert.is_nil(Bridge.get_bid_zone_player("anything"))
        end)
    end)

    -- =========================================================
    -- highlight_bid_zone
    -- =========================================================

    describe("highlight_bid_zone", function()
        local vector_spy
        local original_set_vector_lines

        before_each(function()
            original_set_vector_lines = Global.setVectorLines
            vector_spy = spy.new(function() end)
            Global.setVectorLines = vector_spy -- luacheck: ignore 122
            Bridge._bid_zone_highlighted = { player1 = false, player2 = false }
        end)

        after_each(function()
            Global.setVectorLines = original_set_vector_lines -- luacheck: ignore 122
        end)

        it("draws one outline when activating a single zone", function()
            Bridge.highlight_bid_zone("player1", true)
            assert.spy(vector_spy).was.called(1)
            local lines = vector_spy.calls[1].vals[1]
            assert.are.equal(1, #lines)
            assert.are.equal(5, #lines[1].points, "rectangle closes with 5 points")
            assert.are.equal(0.2, lines[1].thickness)
        end)

        it("draws a single shared outline even when both per-player flags are set", function()
            -- Bid acceptance is now battlefield-wide (one shared zone), so the
            -- outline is drawn once regardless of which players are flagged.
            Bridge.highlight_bid_zone("player1", true)
            Bridge.highlight_bid_zone("player2", true)
            local last_call = vector_spy.calls[#vector_spy.calls].vals[1]
            assert.are.equal(1, #last_call)
        end)

        it("clears the outline when deactivating the only active zone", function()
            Bridge.highlight_bid_zone("player1", true)
            Bridge.highlight_bid_zone("player1", false)
            local last_call = vector_spy.calls[#vector_spy.calls].vals[1]
            assert.are.equal(0, #last_call)
        end)

        it("does nothing harmful when zone GUID is nil (vector lines are GUID-independent)", function()
            Bridge._bid_zone_guids = { player1 = nil, player2 = nil }
            Bridge.highlight_bid_zone("player1", true)
            assert.spy(vector_spy).was.called(1)
        end)
    end)

    -- =========================================================
    -- banish_bid_card
    -- =========================================================

    describe("banish_bid_card", function()
        it("calls setPositionSmooth to banish position", function()
            local pos_spy = spy.new(function() end)
            local rot_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                setPositionSmooth = pos_spy,
                setRotation = rot_spy,
            })

            Bridge.banish_bid_card("player1", card)
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            assert.are.equal(23, pos.x)
            assert.are.equal(1.05, pos.y)
            assert.are.equal(-13, pos.z)
        end)

        it("flips card face-up (rotation 0,0,0)", function()
            local rot_spy = spy.new(function() end)
            local card = _tts_mock.make_object({ setRotation = rot_spy })

            Bridge.banish_bid_card("player2", card)
            assert.spy(rot_spy).was.called(1)
            local rot = rot_spy.calls[1].vals[1]
            assert.are.equal(0, rot.x)
            assert.are.equal(0, rot.y)
            assert.are.equal(0, rot.z)
        end)
    end)

    -- =========================================================
    -- move_card_to_banish
    -- =========================================================

    describe("move_card_to_banish", function()
        before_each(function()
            -- Stub getObjectFromGUID to return our spy-able mock per call.
            -- Tests overwrite this in-place so the helper resolves card_obj.
            _G.getObjectFromGUID = function(_)
                return nil
            end
        end)

        it("moves card to player1 banish position", function()
            local pos_spy = spy.new(function() end)
            local rot_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                guid = "banished-card-1",
                setPositionSmooth = pos_spy,
                setRotation = rot_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "banished-card-1" then
                    return card
                end
            end

            Bridge.move_card_to_banish("player1", "banished-card-1")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            assert.are.equal(23, pos.x)
            assert.are.equal(-13, pos.z)
        end)

        it("moves card to player2 banish position", function()
            local pos_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                guid = "banished-card-2",
                setPositionSmooth = pos_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "banished-card-2" then
                    return card
                end
            end

            Bridge.move_card_to_banish("player2", "banished-card-2")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            assert.are.equal(-23, pos.x)
            assert.are.equal(13, pos.z)
        end)

        it("stacks via banish length offset", function()
            -- Three cards already banished — the next drop sits 3 * 0.15 above.
            State.players.player1.banish = { "Card1", "Card2", "Card3" }
            local pos_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                guid = "stacked-banish",
                setPositionSmooth = pos_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "stacked-banish" then
                    return card
                end
            end

            Bridge.move_card_to_banish("player1", "stacked-banish")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            assert.are.equal(1.05 + 3 * 0.15, pos.y)
        end)

        it("no-ops when card_guid is nil", function()
            assert.has_no.errors(function()
                Bridge.move_card_to_banish("player1", nil)
            end)
        end)

        it("no-ops when card_guid is empty string", function()
            assert.has_no.errors(function()
                Bridge.move_card_to_banish("player1", "")
            end)
        end)

        it("no-ops when getObjectFromGUID returns nil", function()
            _G.getObjectFromGUID = function(_)
                return nil
            end
            assert.has_no.errors(function()
                Bridge.move_card_to_banish("player1", "no-such-guid")
            end)
        end)
    end)

    -- =========================================================
    -- move_card_to_attachment_slot (Phase 2H-45)
    -- =========================================================

    describe("move_card_to_attachment_slot", function()
        before_each(function()
            _G.getObjectFromGUID = function(_)
                return nil
            end
        end)

        -- =========================================================
        -- S40: a HAND-OWNED attachment card must be lifted out of the hand
        -- zone before the smooth move, exactly as place_unit now lifts a
        -- hand-owned unit card. A dragged card has already left the hand; a
        -- scripted deploy-equip (Phases._deploy_equip_drop with a card still
        -- in the hand bar -- the bot's path) has not, and TTS re-lays a
        -- hand-owned card out inside the zone when it is only
        -- setPositionSmooth'd. Measured live 2026-09-14: the scripted equip's
        -- Great Shield rested at (4.38, 4.10, -28.00), inside player1's hand
        -- zone and relocked there, while the dock was (-14.00, 0.91, -22.00). CA-45 (dock), retracted.
        -- =========================================================

        local function dock_fixture(in_hand)
            State.units["u1"] = {
                owner = "player1",
                card_name = "X",
                position = { 10, 1, -5 },
                guid = "standeeguid",
                card_guid = "unitcardguid",
                attachments = {},
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = -8, y = 1.2, z = 7 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })
            local calls = {}
            local attach_card = _tts_mock.make_object({
                guid = "attachguid",
                setPosition = function(pos)
                    table.insert(calls, { "setPosition", pos })
                end,
                setPositionSmooth = function(pos)
                    table.insert(calls, { "setPositionSmooth", pos })
                end,
            })
            -- in_hand == true: the zone holds the card. false: the zone holds
            -- a DIFFERENT card, so "non-empty hand" cannot pass for "in hand".
            local other = _tts_mock.make_object({ guid = "attach_other" })
            local zone = make_mock_hand_zone(in_hand and { attach_card } or { other })
            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid" then
                    return unit_card
                elseif g == "attachguid" then
                    return attach_card
                elseif g == Config.GUIDS.red_hand_zone then
                    return zone
                end
            end
            return calls
        end

        -- S98 round 9 (owner, on the trailer: "The equipped bow has some weird artifact peeking through the main
        -- card, as if part of the bow card went above the unit card"). Measured live: a parked unit card rests on
        -- the mat at y = 0.964 and its docked item at 0.963 -- one plane, so the overlap flickers. A unit card lying
        -- on the mat is lifted by the dock offset and locked; the item then goes to the mat under it.
        it("lifts a unit card that rests on the mat over its item, once", function()
            State.units["u1"] = { owner = "player1", card_name = "X", card_guid = "unitcardguid", attachments = {} }
            local y, lifts, locks = 0.964, {}, {}
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = -14, y = y, z = -19.5 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
                setPosition = function(pos)
                    table.insert(lifts, pos)
                    y = pos.y or pos[2]
                end,
                setLock = function(on)
                    table.insert(locks, on)
                end,
            })
            local smooth = {}
            local attach_card = _tts_mock.make_object({
                guid = "attachguid",
                setPositionSmooth = function(pos)
                    table.insert(smooth, pos)
                end,
            })
            _G.getObjectFromGUID = function(g)
                return (g == "unitcardguid" and unit_card) or (g == "attachguid" and attach_card) or nil
            end

            Bridge.move_card_to_attachment_slot("u1", "attachguid")

            assert.are.equal(1, #lifts)
            assert.is_true(math.abs(lifts[1].y - (0.964 + Bridge.RELIC_ATTACH_Y_OFFSET)) < 1e-6)
            assert.are.equal(-14, lifts[1].x)
            assert.are.equal(true, locks[#locks])
            assert.is_true(math.abs(smooth[1].y - 0.964) < 1e-6)

            Bridge.move_card_to_attachment_slot("u1", "attachguid")
            assert.are.equal(1, #lifts)
            assert.is_true(math.abs(smooth[#smooth].y - 0.964) < 1e-6)
        end)

        it("lifts a HAND-OWNED attachment card out of the hand zone before the smooth move to the dock", function()
            local calls = dock_fixture(true)

            Bridge.move_card_to_attachment_slot("u1", "attachguid")

            assert.are.equal(
                "setPosition",
                calls[1] and calls[1][1],
                "an INSTANT lift comes first -- a smooth move alone is intercepted by the hand zone"
            )
            assert.are.equal("setPositionSmooth", calls[2] and calls[2][1])
            assert.are.same(calls[1][2], calls[2][2], "both aim at the dock")
        end)

        it(
            "does not lift an attachment card that is already out of the hand -- the drag's animation is kept",
            function()
                local calls = dock_fixture(false)

                Bridge.move_card_to_attachment_slot("u1", "attachguid")

                assert.are.equal(1, #calls)
                assert.are.equal("setPositionSmooth", calls[1][1])
            end
        )

        -- Live-TTS report 2026-05-20: parking the attachment next to the
        -- battlefield standee placed it on top of the play area. After
        -- routing to the unit card, the attachment overlapped the unit
        -- card too heavily. Per user request, mirror relic placement:
        -- slide under the unit card along the owner's table edge (-z for
        -- player1, +z for player2), Y barely below the card surface,
        -- match the card's rotation.
        it("docks under the unit card mirroring relic placement (player1 = -z, slight -y)", function()
            State.units["u1"] = {
                owner = "player1",
                card_name = "X",
                position = { 10, 1, -5 },
                guid = "standeeguid",
                card_guid = "unitcardguid",
                attachments = {},
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = -8, y = 1.2, z = 7 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })
            local pos_spy = spy.new(function() end)
            local rot_spy = spy.new(function() end)
            local attach_card = _tts_mock.make_object({
                guid = "attachguid",
                setPositionSmooth = pos_spy,
                setRotation = rot_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid" then
                    return unit_card
                elseif g == "attachguid" then
                    return attach_card
                end
            end
            Bridge.move_card_to_attachment_slot("u1", "attachguid")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            -- x matches the unit card x exactly.
            assert.are.equal(-8, pos.x)
            -- y just below unit card surface.
            assert.is_true(pos.y < 1.2 and pos.y >= 1.0)
            -- z slid toward player1's table edge (= -z direction).
            assert.is_true(pos.z < 7, "player1 attachment should slide to -z from unit card")
            -- Rotation matches the unit card facing.
            assert.spy(rot_spy).was.called(1)
            local rot = rot_spy.calls[1].vals[1]
            assert.are.equal(180, rot[2] or rot.y)
        end)

        it("player2 slides the attachment under in the +z direction", function()
            State.units["u2"] = {
                owner = "player2",
                card_name = "X",
                position = { 0, 1, 0 },
                guid = "standeeguid",
                card_guid = "unitcardguid",
                attachments = {},
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                getRotation = function()
                    return { x = 0, y = 0, z = 0 }
                end,
            })
            local pos_spy = spy.new(function() end)
            local attach_card = _tts_mock.make_object({
                guid = "attachguid",
                setPositionSmooth = pos_spy,
                setRotation = function() end,
            })
            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid" then
                    return unit_card
                elseif g == "attachguid" then
                    return attach_card
                end
            end
            Bridge.move_card_to_attachment_slot("u2", "attachguid")
            local pos = pos_spy.calls[1].vals[1]
            assert.is_true(pos.z > 0, "player2 should slide attachment to +z")
        end)

        -- S99: the second dock is an inch NEARER the unit card, not further out. Measured live: the board ends
        -- 3.75" behind the card row and a card is 3.5 long, so a card at 3.5 was pushed into the table's rim
        -- (Bridge.dock_offset, spec/s99_relic_dock_spec.lua). The example asserted "further along -z".
        it("second attachment docks an inch nearer the unit card than the first", function()
            -- Mirrors live flow: EffectRegistry.equip_attachment already
            -- pushed the new attachment into the list before move runs,
            -- so attachments here holds BOTH (prior + this one being moved).
            State.units["u1"] = {
                owner = "player1",
                card_name = "X",
                position = { 0, 1, 0 },
                guid = "standeeguid",
                card_guid = "unitcardguid",
                attachments = { "Prior", "ThisOne" },
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })
            local pos_spy = spy.new(function() end)
            local attach_card = _tts_mock.make_object({
                guid = "attachguid",
                setPositionSmooth = pos_spy,
                setRotation = function() end,
            })
            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid" then
                    return unit_card
                elseif g == "attachguid" then
                    return attach_card
                end
            end
            Bridge.move_card_to_attachment_slot("u1", "attachguid")
            local pos = pos_spy.calls[1].vals[1]
            assert.are.equal(-(Bridge.RELIC_ATTACH_Z_OFFSET - Bridge.DOCK_PITCH), pos.z)
        end)

        -- =====================================================
        -- S27 C1 -- the dock the CALLER names, not the one the count implies
        --
        -- The count-derived stack index above is correct only while this
        -- function is called ONCE per equip, immediately after that equip. The
        -- deploy SWAP breaks both halves of that: it runs BOTH equips first and
        -- only then dispatches the physical moves, so a unit that receives two
        -- attachments has `#attachments == 2` at BOTH calls. Both cards compute
        -- stack_index 1, both are sent to the same x/y/z, and the stack_index 0
        -- dock is left empty -- the player sees ONE card where the unit holds
        -- two, in the wrong slot, which is verbatim the complaint S27 exists to
        -- fix.
        --
        -- 🔴 And it is worse than cosmetic. The mover setLock(false)s before
        -- moving and only re-locks 60 frames later, so two coincident UNLOCKED
        -- Cards are exactly the state TTS auto-groups into a Deck -- after which
        -- getObjectFromGUID answers nil for BOTH bindings and neither card can
        -- ever be found again.
        -- =====================================================

        ---A unit whose card sits at the origin, carrying `n` attachments, plus
        ---a spied attachment card. Returns the position spy.
        ---@param n integer how many entries are already in unit.attachments
        ---@return table pos_spy
        local function unit_holding(n)
            local attachments = {}
            for i = 1, n do
                attachments[i] = "Att" .. i
            end
            State.units["u1"] = {
                owner = "player1",
                card_name = "X",
                position = { 0, 1, 0 },
                guid = "standeeguid",
                card_guid = "unitcardguid",
                attachments = attachments,
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })
            local pos_spy = spy.new(function() end)
            local attach_card = _tts_mock.make_object({
                guid = "attachguid",
                setPositionSmooth = pos_spy,
                setRotation = function() end,
            })
            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid" then
                    return unit_card
                elseif g == "attachguid" then
                    return attach_card
                end
            end
            return pos_spy
        end

        it("an explicit slot_index overrides the count-derived dock", function()
            -- Two attachments on the unit, but this card belongs in slot ONE.
            local pos_spy = unit_holding(2)

            Bridge.move_card_to_attachment_slot("u1", "attachguid", 1)

            local pos = pos_spy.calls[1].vals[1]
            assert.are.equal(
                -Bridge.RELIC_ATTACH_Z_OFFSET,
                pos.z,
                "slot 1 is the relic-style offset with no stacking -- deriving it from #attachments would send this "
                    .. "card to slot 2 and leave slot 1 empty"
            )
        end)

        it("two cards handed to one unit in a single dispatch land on DIFFERENT docks", function()
            -- Exactly the swap's shape: both equips have already landed, so
            -- both calls read the same #attachments.
            local pos_spy = unit_holding(2)

            Bridge.move_card_to_attachment_slot("u1", "attachguid", 1)
            Bridge.move_card_to_attachment_slot("u1", "attachguid", 2)

            local z1 = pos_spy.calls[1].vals[1].z
            local z2 = pos_spy.calls[2].vals[1].z
            assert.are_not.equal(z1, z2, "two coincident unlocked Cards are what TTS auto-groups into a Deck")
            assert.are.equal(-Bridge.RELIC_ATTACH_Z_OFFSET, z1)
            assert.are.equal(-(Bridge.RELIC_ATTACH_Z_OFFSET - Bridge.DOCK_PITCH), z2)
        end)

        it("keeps the count-derived dock when no slot_index is given", function()
            -- The equip path calls this once, straight after the equip, so the
            -- count IS the landing index there. That default must not move.
            local pos_spy = unit_holding(2)

            Bridge.move_card_to_attachment_slot("u1", "attachguid")

            assert.are.equal(-(Bridge.RELIC_ATTACH_Z_OFFSET - Bridge.DOCK_PITCH), pos_spy.calls[1].vals[1].z)
        end)

        it("ignores a slot_index that is not a positive number", function()
            local pos_spy = unit_holding(2)

            Bridge.move_card_to_attachment_slot("u1", "attachguid", 0)
            Bridge.move_card_to_attachment_slot("u1", "attachguid", "2")

            assert.are.equal(
                -(Bridge.RELIC_ATTACH_Z_OFFSET - Bridge.DOCK_PITCH),
                pos_spy.calls[1].vals[1].z,
                "a junk index falls back to the count rather than docking at a negative stack offset"
            )
            assert.are.equal(-(Bridge.RELIC_ATTACH_Z_OFFSET - Bridge.DOCK_PITCH), pos_spy.calls[2].vals[1].z)
        end)

        it("falls back to unit.position when card_guid is missing (legacy units)", function()
            State.units["u1"] = {
                owner = "player1",
                card_name = "X",
                position = { 10, 1, -5 },
                guid = "standeeguid",
                attachments = {},
            }
            local pos_spy = spy.new(function() end)
            local attach_card = _tts_mock.make_object({
                guid = "attachguid",
                setPositionSmooth = pos_spy,
                setRotation = function() end,
            })
            _G.getObjectFromGUID = function(g)
                if g == "attachguid" then
                    return attach_card
                end
            end
            Bridge.move_card_to_attachment_slot("u1", "attachguid")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            -- Falls back to standee position (no unit card to anchor to).
            assert.are.equal(10, pos.x)
        end)

        it("no-ops on nil/empty guid", function()
            assert.has_no.errors(function()
                Bridge.move_card_to_attachment_slot("u1", nil)
            end)
            assert.has_no.errors(function()
                Bridge.move_card_to_attachment_slot("u1", "")
            end)
        end)

        it("no-ops when target unit not found", function()
            assert.has_no.errors(function()
                Bridge.move_card_to_attachment_slot("missing_uid", "cardguid")
            end)
        end)
    end)

    -- =========================================================
    -- move_card_from_discard_to_attachment_slot (Phase 2H-46 — Reforge UI)
    -- =========================================================

    describe("move_card_from_discard_to_attachment_slot", function()
        before_each(function()
            _G.getObjectFromGUID = function(_)
                return nil
            end
            _G.CARD_ID_MAP = _G.CARD_ID_MAP or {}
        end)

        it("docks a free-Card attachment from the discard pile under the unit card", function()
            -- Unit set up with a card_guid that resolves to a unit-card object.
            State.units["u1"] = {
                owner = "player1",
                card_name = "X",
                position = { 10, 1, -5 },
                guid = "standeeguid",
                card_guid = "unitcardguid",
                attachments = { "ShieldFromDiscard" }, -- engine already pushed
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = -8, y = 1.2, z = 7 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })

            local pos_spy = spy.new(function() end)
            local rot_spy = spy.new(function() end)
            local lock_calls = {}
            local discard_card = _tts_mock.make_object({
                guid = "discardguid",
                tag = "Card",
                getPosition = function()
                    return { x = 20, y = 1.05, z = -13 } -- DISCARD_POSITIONS.player1
                end,
                setPositionSmooth = pos_spy,
                setRotation = rot_spy,
                setLock = function(b)
                    table.insert(lock_calls, b)
                end,
                getName = function()
                    return "ShieldFromDiscard"
                end,
            })
            -- Add a distractor card NOT at the discard slot.
            local distractor = _tts_mock.make_object({
                guid = "elsewhereguid",
                tag = "Card",
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                getName = function()
                    return "ShieldFromDiscard"
                end,
                setPositionSmooth = spy.new(function() end),
                setRotation = spy.new(function() end),
            })

            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid" then
                    return unit_card
                end
            end
            _G.getAllObjects = function()
                return { discard_card, distractor }
            end

            local ok = Bridge.move_card_from_discard_to_attachment_slot("player1", "ShieldFromDiscard", "u1")
            assert.is_true(ok)
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            -- Y just below the unit card's surface (1.2 - Y_OFFSET).
            assert.is_true(pos.y < 1.2 and pos.y >= 1.0)
            -- z slid toward player1's -z edge from the unit card's z=7.
            assert.is_true(pos.z < 7, "player1 should slide attachment to -z direction")
            -- Rotation matches the unit card facing (180).
            assert.spy(rot_spy).was.called(1)
            local rot = rot_spy.calls[1].vals[1]
            assert.are.equal(180, rot[2] or rot.y)
            -- Distractor far from the discard slot must not be touched.
            assert.spy(distractor.setPositionSmooth).was_not.called()
        end)

        it("pulls a card from a Deck at the discard slot via takeObject and docks it", function()
            State.units["u2"] = {
                owner = "player2",
                card_name = "X",
                position = { 0, 1, 0 },
                guid = "standeeguid",
                card_guid = "unitcardguid2",
                attachments = { "DeckItem" },
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid2",
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                getRotation = function()
                    return { x = 0, y = 0, z = 0 }
                end,
            })
            local take_spy = spy.new(function(_)
                return _tts_mock.make_object({ guid = "newcardguid" })
            end)
            local deck = _tts_mock.make_object({
                guid = "deckguid",
                tag = "Deck",
                getPosition = function()
                    return { x = -20, y = 1.05, z = 13 } -- DISCARD_POSITIONS.player2
                end,
                getData = function()
                    return {
                        ContainedObjects = {
                            { GUID = "deckcardguid", Nickname = "DeckItem" },
                        },
                    }
                end,
                takeObject = take_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid2" then
                    return unit_card
                end
            end
            _G.getAllObjects = function()
                return { deck }
            end

            local ok = Bridge.move_card_from_discard_to_attachment_slot("player2", "DeckItem", "u2")
            assert.is_true(ok)
            assert.spy(take_spy).was.called(1)
            local args = take_spy.calls[1].vals[1]
            assert.are.equal("deckcardguid", args.guid)
            -- player2 slides to +z from the unit card's z=0.
            assert.is_true(args.position.z > 0, "player2 should slide attachment to +z")
        end)

        it("returns false when no matching card is found in the discard pile", function()
            State.units["u1"] = {
                owner = "player1",
                card_name = "X",
                position = { 0, 1, 0 },
                guid = "standeeguid",
                card_guid = "unitcardguid",
                attachments = { "Missing" },
            }
            local unit_card = _tts_mock.make_object({
                guid = "unitcardguid",
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })
            local stray = _tts_mock.make_object({
                guid = "strayguid",
                tag = "Card",
                getPosition = function()
                    return { x = 20, y = 1.05, z = -13 }
                end,
                getName = function()
                    return "OtherItem"
                end,
                setPositionSmooth = spy.new(function() end),
                setRotation = spy.new(function() end),
            })
            _G.getObjectFromGUID = function(g)
                if g == "unitcardguid" then
                    return unit_card
                end
            end
            _G.getAllObjects = function()
                return { stray }
            end
            assert.is_false(Bridge.move_card_from_discard_to_attachment_slot("player1", "Missing", "u1"))
            assert.spy(stray.setPositionSmooth).was_not.called()
        end)

        it("returns false when the unit is not found", function()
            _G.getAllObjects = function()
                return {}
            end
            assert.is_false(Bridge.move_card_from_discard_to_attachment_slot("player1", "Anything", "missing"))
        end)

        it("returns false on nil/empty card name", function()
            assert.is_false(Bridge.move_card_from_discard_to_attachment_slot("player1", "", "u1"))
            assert.is_false(Bridge.move_card_from_discard_to_attachment_slot("player1", nil, "u1"))
        end)
    end)

    -- =========================================================
    -- move_attachment_card_to_discard (Phase 2H-46 — defeat fix)
    -- =========================================================

    describe("move_attachment_card_to_discard", function()
        before_each(function()
            State.players.player1.discard = {}
        end)

        it("locates the attachment card by name near the anchor and smooths it to the discard slot", function()
            local pos_spy = spy.new(function() end)
            local rot_spy = spy.new(function() end)
            local lock_calls = {}
            local card = _tts_mock.make_object({
                guid = "attg",
                tag = "Card",
                getPosition = function()
                    return { x = -8, y = 1.2, z = 6 } -- close to anchor below
                end,
                getName = function()
                    return "Feral Gauntlets"
                end,
                setPositionSmooth = pos_spy,
                setRotation = rot_spy,
                setLock = function(b)
                    table.insert(lock_calls, b)
                end,
            })
            _G.getAllObjects = function()
                return { card }
            end
            local ok = Bridge.move_attachment_card_to_discard(
                "player1",
                "Feral Gauntlets",
                { x = -8, y = 1.2, z = 7 } -- unit card pre-move pos
            )
            assert.is_true(ok)
            assert.spy(pos_spy).was.called(1)
            local target = pos_spy.calls[1].vals[1]
            -- player1 discard pos x=20, z=-13
            assert.are.equal(20, target.x)
            assert.are.equal(-13, target.z)
            -- Unlocked before move (attachments are locked at equip time).
            assert.are.equal(false, lock_calls[1])
        end)

        it("ignores cards far away from the anchor", function()
            local far_pos_spy = spy.new(function() end)
            local far = _tts_mock.make_object({
                guid = "farg",
                tag = "Card",
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
                getName = function()
                    return "Feral Gauntlets"
                end,
                setPositionSmooth = far_pos_spy,
                setRotation = spy.new(function() end),
                setLock = function() end,
            })
            _G.getAllObjects = function()
                return { far }
            end
            local ok = Bridge.move_attachment_card_to_discard("player1", "Feral Gauntlets", { x = -20, y = 1, z = 20 })
            assert.is_false(ok)
            assert.spy(far_pos_spy).was_not.called()
        end)

        it("returns false on missing player or card name", function()
            _G.getAllObjects = function()
                return {}
            end
            assert.is_false(Bridge.move_attachment_card_to_discard("player1", "", { x = 0, y = 1, z = 0 }))
            assert.is_false(Bridge.move_attachment_card_to_discard("player1", "X", nil))
            assert.is_false(Bridge.move_attachment_card_to_discard("ghost_player", "X", { x = 0, y = 1, z = 0 }))
        end)

        it("invoked from process_defeat — non-relic attachments end up at discard", function()
            -- Integration-flavor: combat.lua's process_defeat should now call
            -- this Bridge helper. We assert the helper exists and is callable
            -- with the same shape combat passes; the engine wiring is
            -- exercised separately under spec/combat_spec.lua's defeat tests.
            assert.is_function(Bridge.move_attachment_card_to_discard)
        end)

        -- ---------------------------------------------------------------
        -- The scan box is SPLIT PER AXIS, and both halves are load-bearing.
        --
        -- The two positional examples above are the reason this needed saying
        -- twice: they sit at dx 0 / dz 1 and dx 20 / dz 20 -- one dead centre,
        -- one twenty inches out. Neither straddles either tolerance, so both
        -- stay green when the box is collapsed back to a single 3.0 on both
        -- axes, which is exactly how the neighbour bug below survived to be
        -- found on a live table.
        --
        -- Two constants fix the geometry and neither is free to move:
        -- unit cards are pinned along the row on a DEPLOYED_CARD_OFFSET = 2.5
        -- pitch, and Bridge._compute_attachment_target docks the Nth
        -- attachment at the SAME x as its own unit card, slid
        -- RELIC_ATTACH_Z_OFFSET = 2.5 plus one inch per attachment already
        -- docked, toward the owner's table edge (-z for player1). So a
        -- NEIGHBOUR's first item is at dx 2.5 / dz 2.5 -- inside a 3.0 square,
        -- permanently, by construction.
        -- ---------------------------------------------------------------

        --- Red's deployed row: slots 0 and 1, and the z the whole row shares.
        local SLOT_0_X, SLOT_1_X, ROW_Z = -14, -11.5, -19.5
        local SLOT_0_ANCHOR = { x = SLOT_0_X, y = 1.05, z = ROW_Z }

        ---z of the `stack_index`-th attachment dock under a player1 unit card,
        ---mirroring Bridge._compute_attachment_target's arithmetic rather than
        ---restating its output, so this follows the engine if the slide moves.
        ---@param stack_index integer 0-based
        ---@return number
        local function dock_z(stack_index)
            return ROW_Z - (Bridge.RELIC_ATTACH_Z_OFFSET - stack_index * Bridge.DOCK_PITCH)
        end

        ---A named Card resting at (x, z) that records whether it was moved.
        ---Same shape as the examples above; the position is a parameter here
        ---because these examples are entirely ABOUT the position.
        local function docked_card(guid, name, x, z)
            local pos_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                guid = guid,
                tag = "Card",
                getPosition = function()
                    return { x = x, y = 1.0, z = z }
                end,
                getName = function()
                    return name
                end,
                setPositionSmooth = pos_spy,
                setRotation = spy.new(function() end),
                setLock = function() end,
            })
            card._pos_spy = pos_spy
            return card
        end

        it("reaches every attachment dock a legal loadout can produce, not just the first", function()
            -- Phases._slot_caps gives a Man-at-Arms bearer 2 items + 1 relic,
            -- and _compute_attachment_target's stack_index counts the relic --
            -- so three docks are reachable: dz 2.5, 3.5 and 4.5. A z reach
            -- that stops short of any of them does not fail loudly. The engine
            -- pushes the item into the logical discard regardless and the CARD
            -- stays on the table, under a unit that is no longer there.
            for stack_index = 0, 2 do
                local card = docked_card("own_dock_" .. stack_index, "Feral Gauntlets", SLOT_0_X, dock_z(stack_index))
                _G.getAllObjects = function()
                    return { card }
                end

                local ok = Bridge.move_attachment_card_to_discard("player1", "Feral Gauntlets", SLOT_0_ANCHOR)

                assert.is_true(
                    ok,
                    "the attachment at dock "
                        .. stack_index
                        .. " (dz "
                        .. tostring(ROW_Z - dock_z(stack_index))
                        .. ") was out of the scan's reach"
                )
                assert.spy(card._pos_spy).was.called(1)
            end
        end)

        it("discards the DEAD unit's item, not the neighbouring slot's copy of the same item", function()
            -- Owning two copies of an item is a normal deck and consecutive
            -- deploys always take consecutive slots, so this is the ordinary
            -- case rather than a corner. Under one 3.0 box the neighbour's
            -- item at dx 2.5 / dz 2.5 matches, and the scan returns on the
            -- FIRST name hit in getAllObjects order: the live probe discarded
            -- the SURVIVOR's card, stranded the dead unit's, and left the
            -- survivor's logical attachments listing an item whose physical
            -- card was gone.
            --
            -- The neighbour is FIRST in scan order deliberately. That is what
            -- makes this an assertion about the box rather than about luck.
            local neighbour = docked_card("nbr_item", "Iron Blade", SLOT_1_X, dock_z(0))
            local own = docked_card("own_item", "Iron Blade", SLOT_0_X, dock_z(0))
            _G.getAllObjects = function()
                return { neighbour, own }
            end

            local ok = Bridge.move_attachment_card_to_discard("player1", "Iron Blade", SLOT_0_ANCHOR)

            assert.is_true(ok)
            assert.spy(neighbour._pos_spy).was_not.called()
            assert.spy(own._pos_spy).was.called(1)
        end)

        it("cannot reach anything in the neighbouring slot's column, at the card or at any dock", function()
            -- One row pitch across is 2.5 in x against a 1.2 reach: 1.3 inches
            -- of margin, and that margin is what lets the z reach be widened
            -- to cover all three docks without pulling a neighbour in. Every
            -- object here carries the SEARCHED name on purpose, so what is
            -- measured is the box and not the name filter.
            local cases = {
                { label = "the neighbour's own unit card", z = ROW_Z },
                { label = "the neighbour's first item", z = dock_z(0) },
                { label = "the neighbour's second item", z = dock_z(1) },
                { label = "the neighbour's third item", z = dock_z(2) },
            }
            for i, case in ipairs(cases) do
                local intruder = docked_card("nbr_col_" .. i, "Iron Blade", SLOT_1_X, case.z)
                _G.getAllObjects = function()
                    return { intruder }
                end

                assert.is_false(
                    Bridge.move_attachment_card_to_discard("player1", "Iron Blade", SLOT_0_ANCHOR),
                    case.label .. " was matched from one slot over"
                )
                assert.spy(intruder._pos_spy).was_not.called()
            end
        end)

        it("is a reach, not an unbounded one: one inch past the furthest legal dock is out", function()
            -- The z half is widened deliberately and to a measured distance.
            -- This is the other end of that measurement, so "widen it until
            -- the report stops coming in" is not a fix anyone can land
            -- quietly: nothing a loadout can produce sits past dock 2.
            -- S99: the docks run inward now, so "past the furthest dock" is no
            -- longer dock_z(3) (that is 0.5" the OTHER side of the unit card,
            -- inside the box). The reach is kept at 5.0 for cards a save left
            -- at the old outward docks (3.5, 4.5); the point one inch past the
            -- furthest of those, 5.5, is spelled out.
            local too_far = docked_card("beyond_dock", "Iron Blade", SLOT_0_X, ROW_Z - 5.5)
            _G.getAllObjects = function()
                return { too_far }
            end

            assert.is_false(Bridge.move_attachment_card_to_discard("player1", "Iron Blade", SLOT_0_ANCHOR))
            assert.spy(too_far._pos_spy).was_not.called()
        end)
    end)

    -- =========================================================
    -- S27 B2 — bind the physical card to each attachment
    --
    -- Three primitives learn about card GUIDs, and each is a different
    -- third of the same round trip:
    --   * move_card_from_discard_to_attachment_slot HANDS OUT the GUID it
    --     just docked, so its caller can record the binding.
    --   * attach_relic_to_unit STAMPS the binding itself. It is the only
    --     path where the GUID is discovered AFTER the equip -- the deck
    --     draw learns it inside a takeObject callback -- so no caller can
    --     pass it to EffectRegistry.equip_attachment's third argument.
    --   * move_attachment_card_to_discard CONSUMES the binding, and must
    --     keep working without one: every save written before this feature
    --     carries attachments with no GUIDs at all.
    -- =========================================================

    describe("attachment card binding (S27 B2)", function()
        before_each(function()
            State.players.player1.discard = {}
            -- Nothing resolves and nothing is on the table unless a given
            -- example says so, so a spec can never pass off the tts_mock
            -- default (which answers EVERY guid with a fresh object).
            _G.getObjectFromGUID = function()
                return nil
            end
            _G.getAllObjects = function()
                return {}
            end
        end)

        describe("attach_relic_to_unit", function()
            ---A unit with no card_guid, so attach_relic_to_unit does its engine
            ---bookkeeping and then stops before any physical move. That is the
            ---point: the binding is not conditional on the move succeeding.
            ---@param attachments table|nil
            ---@param guids table|nil
            ---@return table unit
            local function unit_with(attachments, guids)
                State.units["u1"] = {
                    unit_id = "u1",
                    owner = "player1",
                    card_name = "X",
                    position = { 0, 1, 0 },
                    attachments = attachments,
                    attachment_guids = guids,
                }
                return State.units["u1"]
            end

            it("stamps the parallel attachment_guids entry, not just relic_card_guid", function()
                local unit = unit_with({ "Great Shield", "Everlasting Heart" })

                Bridge.attach_relic_to_unit("relic_card", "u1")

                assert.are.equal("relic_card", unit.relic_card_guid)
                assert.are.equal("relic_card", EffectRegistry.attachment_guid(unit, 2))
                assert.is_nil(EffectRegistry.attachment_guid(unit, 1))
                -- DENSE, and that is not tidiness. A hole JSON-encodes to a
                -- null that truncates the whole list on reload, and
                -- endgame.lua counts relics with ipairs(unit.attachments) --
                -- so a hole changes who wins the game.
                assert.are.equal(2, #unit.attachment_guids)
                assert.are.equal("", unit.attachment_guids[1])
            end)

            it("locates the relic by CARD_DB type rather than by list position", function()
                local unit = unit_with({ "Everlasting Heart", "Great Shield" })

                Bridge.attach_relic_to_unit("relic_card", "u1")

                assert.are.equal("relic_card", EffectRegistry.attachment_guid(unit, 1))
                assert.is_nil(EffectRegistry.attachment_guid(unit, 2))
                assert.are.equal(2, #unit.attachment_guids)
            end)

            it("binds even when the physical card cannot be resolved", function()
                -- getObjectFromGUID answers nil for everything in this block.
                -- relic_card_guid is deliberately set above that check already
                -- (a stale wrapper must not strand the relic); the positional
                -- binding is the same kind of bookkeeping and belongs with it.
                local unit = unit_with({ "Everlasting Heart" })

                Bridge.attach_relic_to_unit("relic_card", "u1")

                assert.are.equal("relic_card", EffectRegistry.attachment_guid(unit, 1))
            end)

            it("binds a relic CARD_DB does not classify to the slot equip just appended", function()
                -- Relic names are discovered from the physical relic deck's
                -- Nicknames, so an unclassified one is reachable. equip then
                -- counted it as an ITEM and combat.lua's defeat loop will
                -- discard it as one -- binding it is what makes that work.
                local unit = unit_with({ "Iron Blade" }) -- absent from CARD_DB

                Bridge.attach_relic_to_unit("relic_card", "u1")

                assert.are.equal("relic_card", EffectRegistry.attachment_guid(unit, 1))
            end)

            it("never binds over a slot that already carries a card", function()
                local unit = unit_with({ "Iron Blade" }, { "blade_card" })

                Bridge.attach_relic_to_unit("relic_card", "u1")

                assert.are.equal("blade_card", EffectRegistry.attachment_guid(unit, 1))
                assert.are.equal("relic_card", unit.relic_card_guid)
            end)

            it("never binds to a slot CARD_DB says is an item", function()
                -- Reachable: equip_attachment refuses with "relic slot full"
                -- and endgame.lua ignores the return value. Stamping here
                -- would put the RELIC's guid on an item's slot, so defeat
                -- would send the relic to the discard and strand the item.
                local unit = unit_with({ "Great Shield" })

                Bridge.attach_relic_to_unit("relic_card", "u1")

                assert.is_nil(EffectRegistry.attachment_guid(unit, 1))
                assert.are.equal("relic_card", unit.relic_card_guid)
            end)

            it("leaves attachment_guids absent on a unit carrying nothing", function()
                local unit = unit_with(nil)

                Bridge.attach_relic_to_unit("relic_card", "u1")

                assert.is_nil(unit.attachment_guids)
                assert.are.equal("relic_card", unit.relic_card_guid)
            end)
        end)

        describe("move_card_from_discard_to_attachment_slot", function()
            ---Seat a unit whose card resolves, so _compute_attachment_target
            ---produces a dock. Where that dock IS is asserted by the Phase
            ---2H-46 examples above; these examples are only about the GUID
            ---handed back.
            ---@param attachments table
            local function seat_unit(attachments)
                State.units["u1"] = {
                    unit_id = "u1",
                    owner = "player1",
                    card_name = "X",
                    position = { 0, 1, 0 },
                    card_guid = "unitcard",
                    attachments = attachments,
                }
                local unit_card = _tts_mock.make_object({
                    guid = "unitcard",
                    getPosition = function()
                        return { x = -14, y = 1.2, z = -19.5 }
                    end,
                    getRotation = function()
                        return { x = 0, y = 180, z = 0 }
                    end,
                })
                _G.getObjectFromGUID = function(g)
                    if g == "unitcard" then
                        return unit_card
                    end
                    return nil
                end
            end

            ---A Deck resting on player1's discard slot holding one named card.
            ---@param taken table|nil what its takeObject answers
            ---@return table
            local function discard_deck(taken)
                return _tts_mock.make_object({
                    guid = "discard_deck",
                    tag = "Deck",
                    getPosition = function()
                        return { x = 20, y = 1.05, z = -13 } -- DISCARD_POSITIONS.player1
                    end,
                    getData = function()
                        return {
                            ContainedObjects = { { GUID = "shield_card", Nickname = "Great Shield" } },
                        }
                    end,
                    takeObject = function()
                        return taken
                    end,
                })
            end

            it("hands back the GUID of a free Card it docked out of the pile", function()
                seat_unit({ "Great Shield" })
                local card = _tts_mock.make_object({
                    guid = "shield_card",
                    tag = "Card",
                    getPosition = function()
                        return { x = 20, y = 1.05, z = -13 }
                    end,
                    getName = function()
                        return "Great Shield"
                    end,
                    setPositionSmooth = spy.new(function() end),
                    setRotation = spy.new(function() end),
                    setLock = function() end,
                })
                _G.getAllObjects = function()
                    return { card }
                end

                local ok, guid = Bridge.move_card_from_discard_to_attachment_slot("player1", "Great Shield", "u1")

                -- SECOND value, not first: existing callers and specs assert
                -- the first is `true`.
                assert.is_true(ok)
                assert.are.equal("shield_card", guid)
            end)

            it("hands back the GUID of a card it took out of a Deck in the pile", function()
                seat_unit({ "Great Shield" })
                -- TTS preserves a contained object's GUID through takeObject,
                -- so the taken card carries the same one the Deck listed.
                _G.getAllObjects = function()
                    return { discard_deck(_tts_mock.make_object({ guid = "shield_card" })) }
                end

                local ok, guid = Bridge.move_card_from_discard_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_true(ok)
                assert.are.equal("shield_card", guid)
            end)

            it("falls back to the ContainedObjects GUID when takeObject answers nothing", function()
                -- takeObject is pcall-wrapped and its result is not guaranteed
                -- (MoonSharp reports a zero-return call as "void", not nil).
                -- Losing the object reference must not lose the binding.
                seat_unit({ "Great Shield" })
                _G.getAllObjects = function()
                    return { discard_deck(nil) }
                end

                local ok, guid = Bridge.move_card_from_discard_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_true(ok)
                assert.are.equal("shield_card", guid)
            end)

            it("returns false and NO guid when nothing matches", function()
                seat_unit({ "Great Shield" })
                _G.getAllObjects = function()
                    return {}
                end

                local ok, guid = Bridge.move_card_from_discard_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_false(ok)
                assert.is_nil(guid)
            end)
        end)

        describe("move_attachment_card_to_discard", function()
            ---@param guid string
            ---@param x number
            ---@param z number
            ---@return table card, table lock_calls
            local function named_card(guid, x, z)
                local lock_calls = {}
                local card = _tts_mock.make_object({
                    guid = guid,
                    tag = "Card",
                    getPosition = function()
                        return { x = x, y = 1.0, z = z }
                    end,
                    getName = function()
                        return "Great Shield"
                    end,
                    setPositionSmooth = spy.new(function() end),
                    setRotation = spy.new(function() end),
                    setLock = function(v)
                        table.insert(lock_calls, v)
                    end,
                })
                return card, lock_calls
            end

            local ANCHOR = { x = -14, y = 1.05, z = -19.5 }

            it("moves the BOUND card and never runs the positional scan", function()
                -- The scan is a heuristic over name plus position, and it is
                -- the thing that discarded a neighbour's copy on a live table.
                -- Given a GUID there is nothing left to guess: the decoy below
                -- sits exactly on the anchor's first dock -- the card the scan
                -- WOULD take -- while the bound card is forty inches away.
                local bound, lock_calls = named_card("bound_card", 40, 40)
                local decoy = named_card("decoy_card", ANCHOR.x, ANCHOR.z - 2.5)
                local scans = 0
                _G.getAllObjects = function()
                    scans = scans + 1
                    return { decoy }
                end
                _G.getObjectFromGUID = function(g)
                    if g == "bound_card" then
                        return bound
                    end
                    return nil
                end

                local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", ANCHOR, "bound_card")

                assert.is_true(ok)
                assert.spy(bound.setPositionSmooth).was.called(1)
                assert.spy(decoy.setPositionSmooth).was_not.called()
                assert.are.equal(0, scans)
                -- Attachment cards are setLock(true) ~60 frames after docking
                -- and a locked card ignores setPositionSmooth, so the GUID
                -- path has to unlock exactly like the scan path does.
                assert.are.equal(false, lock_calls[1])
                local target = bound.setPositionSmooth.calls[1].vals[1]
                assert.are.equal(20, target.x) -- player1 discard
                assert.are.equal(-13, target.z)
            end)

            it("moves the bound card with no anchor position at all", function()
                -- combat.lua's anchor comes from the unit card's pre-move
                -- position and falls back to unit.position; a unit with
                -- neither yields nil. A bound card still has to get home.
                local bound = named_card("bound_card", 40, 40)
                _G.getObjectFromGUID = function(g)
                    if g == "bound_card" then
                        return bound
                    end
                    return nil
                end

                local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", nil, "bound_card")

                assert.is_true(ok)
                assert.spy(bound.setPositionSmooth).was.called(1)
            end)

            it("falls back to the scan when the bound GUID no longer resolves", function()
                -- The card was destroyed, or the save predates the binding.
                -- Dropping the scan would turn either into a stranded card.
                local docked = named_card("docked_card", ANCHOR.x, ANCHOR.z - 2.5)
                _G.getAllObjects = function()
                    return { docked }
                end
                _G.getObjectFromGUID = function()
                    return nil
                end

                local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", ANCHOR, "ghost_card")

                assert.is_true(ok)
                assert.spy(docked.setPositionSmooth).was.called(1)
            end)

            it("falls back to the scan when no GUID is passed at all", function()
                local docked = named_card("docked_card", ANCHOR.x, ANCHOR.z - 2.5)
                _G.getAllObjects = function()
                    return { docked }
                end

                local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", ANCHOR)

                assert.is_true(ok)
                assert.spy(docked.setPositionSmooth).was.called(1)
            end)

            it("still refuses when it has neither a resolvable GUID nor an anchor", function()
                local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", nil, "ghost_card")
                assert.is_false(ok)
            end)
        end)
    end)

    -- =========================================================
    -- CA-41 (S39): the two deck<->dock primitives.
    --
    -- Two spell resolvers equip an attachment straight OUT OF THE DECK
    -- (`barter`, `call_to_arms`) and neither had a physical mirror, because
    -- neither direction existed:
    --   * deck -> dock. `move_card_from_discard_to_attachment_slot` above is
    --     the DISCARD-sourced twin and had no deck-sourced counterpart, so a
    --     deck-sourced equip docked nothing and bound no GUID.
    --   * dock -> deck. `Bridge._reinsert_taken_card_into_deck` takes a live
    --     card OBJECT that takeObject staged above the deck this frame, not the
    --     GUID of a docked, LOCKED card.
    --
    -- 🔴 THE COST IS NOT COSMETIC, and S38 measured it: after one Barter swap
    -- the engine's deck and the deck box disagree in BOTH directions at EQUAL
    -- TOTALS, so the next `Bridge.shuffle_deck` resync DELETES the swapped-out
    -- item and MINTS a duplicate of the tutored one.
    -- =========================================================

    describe("deck <-> attachment dock (CA-41, S39)", function()
        local unit_card

        before_each(function()
            -- Nothing resolves and nothing is on the table unless a given
            -- example says so, so a spec can never pass off the tts_mock
            -- default (which answers EVERY guid with a fresh object).
            _G.getObjectFromGUID = function()
                return nil
            end
            _G.getAllObjects = function()
                return {}
            end
            Bridge._deck_guids = { player1 = nil, player2 = nil }
            Bridge._deck_objects = {}
        end)

        ---Seat player1's `u1` with a resolvable unit card, so
        ---`Bridge._compute_attachment_target` produces a real dock. WHERE the
        ---dock is is asserted by the Phase 2H-46 examples above; these examples
        ---are about the card that lands on it.
        ---@param attachments table
        local function seat_unit(attachments)
            State.units["u1"] = {
                unit_id = "u1",
                owner = "player1",
                card_name = "X",
                position = { 0, 1, 0 },
                card_guid = "unitcard",
                attachments = attachments,
            }
            unit_card = _tts_mock.make_object({
                guid = "unitcard",
                getPosition = function()
                    return { x = -14, y = 1.2, z = -19.5 }
                end,
                getRotation = function()
                    return { x = 0, y = 180, z = 0 }
                end,
            })
        end

        ---A Deck object shaped like a real TTS Deck: `guid`-addressed
        ---takeObject, a lock that silently swallows `putObject` (the
        ---2026-08-05 live discovery), and a `putObject` that accepts a card it
        ---never handed out -- which is the whole dock->deck direction.
        ---@param names string[]
        ---@param opts table|nil { take_returns_nil=, defer_callback=, locked= }
        local function deck_of(names, opts)
            opts = opts or {}
            local contained = {}
            for i, n in ipairs(names) do
                table.insert(contained, { Nickname = n, GUID = string.format("dk%03d", i) })
            end
            local locked = opts.locked == true
            local parked = {}
            local deck
            deck = _tts_mock.make_object({
                guid = "deckp1",
                type = "Deck",
                tag = "Deck",
                getGUID = function()
                    return "deckp1"
                end,
                getData = function()
                    return { ContainedObjects = contained }
                end,
                getPosition = function()
                    return { x = 20, y = 1.05, z = -10 }
                end,
                getLock = function()
                    return locked
                end,
                setLock = function(v)
                    -- `sticky` models a deck whose lock CANNOT be cleared, so
                    -- the merge is refused for real rather than by a lock the
                    -- reinsert helper simply unlocks. Same device, and the same
                    -- reason, as make_lockable_mock_deck's above.
                    if not opts.sticky then
                        locked = v == true
                    end
                end,
                shuffle = function() end,
                takeObject = function(params)
                    deck._take_params = params
                    if opts.take_returns_nil then
                        return nil
                    end
                    params = params or {}
                    local idx
                    for i, c in ipairs(contained) do
                        if c.GUID == params.guid then
                            idx = i
                            break
                        end
                    end
                    if not idx then
                        return nil
                    end
                    local row = table.remove(contained, idx)
                    local card = _tts_mock.make_object({
                        guid = row.GUID,
                        setLock = spy.new(function() end),
                        setPosition = spy.new(function() end),
                        setPositionSmooth = spy.new(function() end),
                        setRotation = spy.new(function() end),
                    })
                    deck._last_taken = card
                    if params.callback_function then
                        if opts.defer_callback then
                            table.insert(parked, function()
                                params.callback_function(card)
                            end)
                        else
                            params.callback_function(card)
                        end
                    end
                    return card
                end,
                putObject = function(card)
                    -- THE LIVE QUIRK: a locked deck swallows this silently.
                    if locked then
                        return
                    end
                    local guid = card and card.getGUID and card.getGUID() or nil
                    if not guid then
                        return
                    end
                    table.insert(contained, 1, { Nickname = card._row_name or "?", GUID = guid })
                end,
            })
            deck._contained = contained
            deck._fire_parked = function()
                local due = parked
                parked = {}
                for _, fn in ipairs(due) do
                    fn()
                end
            end
            Bridge.set_deck_object("player1", deck)
            _G.getObjectFromGUID = function(g)
                if g == "deckp1" then
                    return deck
                end
                if g == "unitcard" then
                    return unit_card
                end
                return nil
            end
            return deck
        end

        local function names_in(deck)
            local out = {}
            for _, c in ipairs(deck._contained) do
                table.insert(out, c.Nickname)
            end
            return out
        end

        describe("Bridge.take_deck_card_to_attachment_slot", function()
            it("pulls the named card out of the deck box onto the unit's dock and hands back its GUID", function()
                seat_unit({ "Great Shield" })
                local deck = deck_of({ "Filler", "Great Shield", "Other" })

                local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_true(ok, "reason: " .. tostring(reason))
                assert.are.equal("dk002", guid, "the GUID is read off ContainedObjects BEFORE the take")
                assert.are.same({ "Filler", "Other" }, names_in(deck), "and the card really left the deck box")
            end)

            it("docks the card at the position _compute_attachment_target computes", function()
                seat_unit({ "Great Shield" })
                local deck = deck_of({ "Great Shield" })
                local slot = Bridge._compute_attachment_target("u1")

                Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                local args = deck._take_params
                assert.is_table(args, "takeObject was given a params table")
                assert.are.equal(slot.target.x, args.position.x)
                assert.are.equal(slot.target.y, args.position.y)
                assert.are.equal(slot.target.z, args.position.z)
            end)

            it("spawns the card FACE-UP out of a face-down deck, then squares it to the dock", function()
                -- 🔴 REVIEW-ROUND MAJOR, and the codebase already knew the rule.
                -- A deck lies FACE-DOWN (z = 180) and takeObject needs
                -- rotation.y = 90 -- not 180 -- to spawn a card face-up; y = 180
                -- lands a card showing only its back. bridge.lua's discard-Deck
                -- branch spells out the same distinction from the other side:
                -- "the discard lies face-UP ... so the card spawns at its final
                -- rotation -- the face-down-deck y = 90 quirk does not apply
                -- here." It applies here, and this take was passing the DOCK
                -- rotation as the SPAWN rotation, so every tutored attachment
                -- docked face-down.
                --
                -- The established shape (see _take_container_card) is two
                -- rotations: spawn with the quirk value, then apply the final
                -- one. TTS applies setRotation to a LOCKED object -- measured in
                -- the live VM 2026-08-15 -- so squaring it costs nothing.
                seat_unit({ "Great Shield" })
                local deck = deck_of({ "Great Shield" })
                local slot = Bridge._compute_attachment_target("u1")

                Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                local args = deck._take_params
                assert.are.equal(
                    90,
                    args.rotation[2] or args.rotation.y,
                    "the SPAWN rotation is the face-down-deck quirk value"
                )
                assert.spy(deck._last_taken.setRotation).was.called(1)
                local final = deck._last_taken.setRotation.calls[1].vals[1]
                assert.are.equal(
                    slot.rotation[2] or slot.rotation.y,
                    final[2] or final.y,
                    "and the card is then squared to the dock's own facing"
                )
            end)

            it("re-locks the docked card, the way the discard-sourced twin does", function()
                seat_unit({ "Great Shield" })
                local deck = deck_of({ "Great Shield" })

                Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                assert.spy(deck._last_taken.setLock).was.called_with(true)
            end)

            it("reports FAILURE when takeObject DECLINES by returning nil", function()
                -- S37's blocker class: `pcall` reports a THROW, not a decline,
                -- so a primitive that only pcall-wraps the take reports success
                -- on a silent no-op.
                seat_unit({ "Great Shield" })
                deck_of({ "Great Shield" }, { take_returns_nil = true })

                local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_false(ok)
                assert.is_nil(guid)
                assert.is_string(reason)
            end)

            it("reports FAILURE when the named card is not in the deck box at all", function()
                seat_unit({ "Great Shield" })
                deck_of({ "Filler", "Other" })

                local ok, guid = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_false(ok)
                assert.is_nil(guid)
            end)

            it("reports FAILURE when there is no deck object at all", function()
                seat_unit({ "Great Shield" })

                local ok = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_false(ok)
            end)

            it("reports FAILURE when the unit has no computable dock", function()
                deck_of({ "Great Shield" })

                local ok = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "ghost_unit")

                assert.is_false(ok)
            end)

            it("fires on_done from takeObject's own callback_function, not beside the call", function()
                -- The shuffle Barter runs at its terminal has to wait for the
                -- deck box to have actually changed; shuffling beside the take
                -- resyncs the card straight back.
                seat_unit({ "Great Shield" })
                local deck = deck_of({ "Great Shield" }, { defer_callback = true })
                local done = spy.new(function() end)
                -- The backstop is a real 5-second pause in TTS; parking it here
                -- is what lets the callback land first, as it does live.
                _tts_mock.wait_time_defer(true)

                Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

                assert.spy(done).was_not.called()
                deck._fire_parked()
                assert.spy(done).was.called(1)
                assert.is_true(done.calls[1].vals[1])

                _tts_mock.wait_time_step()
                assert.spy(done).was.called(1)
            end)

            it("fires on_done exactly once even when TTS never calls back", function()
                seat_unit({ "Great Shield" })
                deck_of({ "Great Shield" }, { defer_callback = true })
                local done = spy.new(function() end)
                _tts_mock.wait_time_defer(true)

                Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)
                assert.spy(done).was_not.called()

                _tts_mock.wait_time_step()

                assert.spy(done).was.called(1)
                assert.is_false(done.calls[1].vals[1], "the backstop reports failure so play can continue")
            end)

            it("fires on_done exactly once on a synchronous refusal", function()
                seat_unit({ "Great Shield" })
                local done = spy.new(function() end)

                Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

                assert.spy(done).was.called(1)
                assert.is_false(done.calls[1].vals[1])
            end)

            it("moves a deck that has DEGENERATED to a bare Card, and clears the deck cache", function()
                -- TTS renames a 1-card remainder into a Card with a new GUID:
                -- the card itself IS the deck, with no takeObject to walk. The
                -- cache must go with it, or _resolve_deck keeps treating a card
                -- now docked on a unit as player1's deck.
                seat_unit({ "Great Shield" })
                local lone = _tts_mock.make_object({
                    guid = "lonecard",
                    type = "Card",
                    getName = function()
                        return "Great Shield"
                    end,
                    setLock = spy.new(function() end),
                    setPositionSmooth = spy.new(function() end),
                    setRotation = spy.new(function() end),
                })
                Bridge.set_deck_object("player1", lone)
                _G.getObjectFromGUID = function(g)
                    if g == "lonecard" then
                        return lone
                    end
                    if g == "unitcard" then
                        return unit_card
                    end
                    return nil
                end

                local ok, guid = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_true(ok)
                assert.are.equal("lonecard", guid)
                assert.spy(lone.setPositionSmooth).was.called(1)
                assert.is_nil(Bridge._deck_guids["player1"])
                assert.is_nil(Bridge._deck_objects["player1"])
            end)

            it("reports FAILURE when the degenerate deck card cannot be moved", function()
                -- 🔴 REVIEW-ROUND MAJOR. The degenerate branch used to issue
                -- three pcall-wrapped, return-unchecked calls and then report
                -- success unconditionally -- while its sibling
                -- Bridge.take_deck_card_to_hand checks the move's return on the
                -- same branch. A "success" there binds a GUID to a card that
                -- never left the deck position.
                seat_unit({ "Great Shield" })
                local lone = _tts_mock.make_object({
                    guid = "lonecard",
                    type = "Card",
                    getName = function()
                        return "Great Shield"
                    end,
                    setLock = function() end,
                    setPositionSmooth = function()
                        error("TTS refused: the object is held")
                    end,
                    setRotation = function() end,
                })
                Bridge.set_deck_object("player1", lone)
                _G.getObjectFromGUID = function(g)
                    if g == "lonecard" then
                        return lone
                    end
                    if g == "unitcard" then
                        return unit_card
                    end
                    return nil
                end
                local done = spy.new(function() end)

                local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

                assert.is_false(ok)
                assert.is_nil(guid)
                assert.is_string(reason)
                assert.spy(done).was.called(1)
                assert.is_false(done.calls[1].vals[1])
                assert.are.equal(
                    "lonecard",
                    Bridge._deck_guids["player1"],
                    "and the deck cache is NOT invalidated -- the card is still the deck"
                )
            end)

            it("refuses a degenerate deck whose one card is NOT the one asked for", function()
                seat_unit({ "Great Shield" })
                local lone = _tts_mock.make_object({
                    guid = "lonecard",
                    type = "Card",
                    getName = function()
                        return "Something Else"
                    end,
                    setPositionSmooth = spy.new(function() end),
                })
                Bridge.set_deck_object("player1", lone)
                _G.getObjectFromGUID = function(g)
                    if g == "lonecard" then
                        return lone
                    end
                    if g == "unitcard" then
                        return unit_card
                    end
                    return nil
                end

                local ok = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

                assert.is_false(ok)
                assert.spy(lone.setPositionSmooth).was_not.called()
                assert.are.equal("lonecard", Bridge._deck_guids["player1"], "and the cache is left alone")
            end)
        end)

        describe("Bridge.move_attachment_card_to_deck", function()
            ---A docked, LOCKED attachment card sitting under a unit.
            ---@return table
            local function docked_card(guid)
                return _tts_mock.make_object({
                    guid = guid,
                    type = "Card",
                    setLock = spy.new(function() end),
                    setPosition = spy.new(function() end),
                    setPositionSmooth = spy.new(function() end),
                    setRotation = spy.new(function() end),
                })
            end

            it("puts the docked card back into the deck box", function()
                local deck = deck_of({ "Filler" })
                local card = docked_card("shield_card")
                local prev = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(g)
                    if g == "shield_card" then
                        return card
                    end
                    return prev(g)
                end

                local ok, reason = Bridge.move_attachment_card_to_deck("player1", "shield_card")

                assert.is_true(ok, "reason: " .. tostring(reason))
                assert.are.equal(2, #deck._contained, "the card really joined the deck box")
                assert.are.equal("shield_card", deck._contained[1].GUID)
            end)

            it("UNLOCKS the card before staging it -- a locked card ignores setPosition outright", function()
                deck_of({ "Filler" })
                local card = docked_card("shield_card")
                local prev = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(g)
                    if g == "shield_card" then
                        return card
                    end
                    return prev(g)
                end

                Bridge.move_attachment_card_to_deck("player1", "shield_card")

                assert.spy(card.setLock).was.called_with(false)
                assert.spy(card.setPosition).was.called(1)
            end)

            it("REGROUPS with a deck box that has degenerated to a lone Card", function()
                -- 🔴 S44 (D-18) INVERTS THIS EXAMPLE. It used to pin the S42
                -- review round's deliberate refusal, whose premise was that
                -- `group({card, deck})` consumes both objects into a new Deck
                -- with a new GUID and leaves nothing to verify against.
                -- MEASURED FALSE on a real table (S43 drive,
                -- docs/dev/driving_the_game.md §4.0.aa): `group()` RETURNS the
                -- new Deck in the SAME frame -- type "Deck", quantity 2, a fresh
                -- GUID that is neither source's -- so the return value IS what
                -- to verify against and the whole operation stays synchronous.
                --
                -- The lone Card must be at the seat's deck home for
                -- `_lone_deck_card_at_home` to treat it AS the deck (player1's
                -- home is 17, _, -13), and the engine's list must corroborate.
                -- spec/s44_d18_regroup_spec.lua carries the full matrix.
                State.players.player1.deck = { "Filler" }
                local lone = _tts_mock.make_object({
                    guid = "lonedeck",
                    type = "Card",
                    getPosition = function()
                        return { x = 17, y = 0.95, z = -13 }
                    end,
                    isSmoothMoving = function()
                        return false
                    end,
                })
                Bridge.set_deck_object("player1", lone)
                local card = docked_card("shield_card")
                local formed = _tts_mock.make_object({
                    guid = "freshdeck",
                    type = "Deck",
                    _contained_objects = { { GUID = "shield_card" }, { GUID = "lonedeck" } },
                    -- No real TTS Deck lacks getQuantity (L3-fixtures-3).
                    getQuantity = function()
                        return 2
                    end,
                })
                _G.getAllObjects = function()
                    return { lone }
                end
                _G.getObjectFromGUID = function(g)
                    if g == "lonedeck" then
                        return lone
                    end
                    if g == "shield_card" then
                        return card
                    end
                    if g == "freshdeck" then
                        return formed
                    end
                    return nil
                end
                local grouped = {}
                -- `_G.group` is NOT defined by spec/tts_mock.lua -- it is only
                -- listed in ISOLATED_MOCKS, so the file-level snapshot/restore
                -- puts it back to absent afterwards.
                _G.group = function(objs)
                    table.insert(grouped, objs)
                    return { formed }
                end

                local ok, reason = Bridge.move_attachment_card_to_deck("player1", "shield_card")

                assert.is_true(ok, "reason: " .. tostring(reason))
                assert.are.equal(1, #grouped)
                assert.are.equal(card, grouped[1][1], "the docked card is the first of the pair")
                assert.are.equal(lone, grouped[1][2])
                assert.spy(card.setLock).was.called_with(false)
                assert.spy(card.setPosition).was.called(1)
                assert.are.equal("freshdeck", Bridge._deck_guids["player1"], "and the fresh GUID is registered")
            end)

            it("reports FAILURE when the GUID does not resolve to anything", function()
                deck_of({ "Filler" })

                local ok, reason = Bridge.move_attachment_card_to_deck("player1", "ghost_card")

                assert.is_false(ok)
                assert.is_string(reason)
            end)

            it("reports FAILURE, and does not move the card, when there is no deck object at all", function()
                local card = docked_card("shield_card")
                _G.getObjectFromGUID = function(g)
                    if g == "shield_card" then
                        return card
                    end
                    return nil
                end

                local ok, reason = Bridge.move_attachment_card_to_deck("player1", "shield_card")

                assert.is_false(ok)
                assert.is_string(reason)
                assert.spy(card.setPosition).was_not.called()
                assert.spy(card.setLock).was_not.called()
            end)

            it("still lands when the deck box is merely LOCKED -- the reinsert helper unlocks it", function()
                -- The delegation is the point: Bridge._reinsert_taken_card_into_-
                -- deck already carries the unlock/put/relock, and a primitive
                -- that reimplemented the put would lose it silently.
                local deck = deck_of({ "Filler" }, { locked = true })
                local card = docked_card("shield_card")
                local prev = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(g)
                    if g == "shield_card" then
                        return card
                    end
                    return prev(g)
                end

                local ok, reason = Bridge.move_attachment_card_to_deck("player1", "shield_card")

                assert.is_true(ok, "reason: " .. tostring(reason))
                assert.are.equal("shield_card", deck._contained[1].GUID)
                assert.is_true(deck.getLock(), "and the deck's previous lock state is restored")
            end)

            it("PUTS THE CARD BACK where it came from when the merge is refused", function()
                -- 🔴 REVIEW-ROUND BLOCKER. The three EARLY refusals return before
                -- anything touches the card; the two LATE ones return after it
                -- has been unlocked, flung above the deck and putObject'd. The
                -- caller's rollback is documented "its card never left the dock"
                -- and acts on it -- so without this the swapped-out item was
                -- re-equipped logically while its physical card lay loose over
                -- the deck box, unlocked and never re-docked.
                --
                -- `false` must therefore mean NOTHING MOVED, which is the only
                -- reading a rollback can act on.
                local deck = deck_of({ "Filler" }, { locked = true, sticky = true })
                local card = docked_card("shield_card")
                local home = { x = -8, y = 1.2, z = 7 }
                card.getPosition = function()
                    return home
                end
                card.getLock = function()
                    return true
                end
                local prev = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(g)
                    if g == "shield_card" then
                        return card
                    end
                    return prev(g)
                end

                local ok = Bridge.move_attachment_card_to_deck("player1", "shield_card")

                assert.is_false(ok)
                assert.are.equal(1, #deck._contained, "the deck box did not take it")
                -- The LAST setPosition must be the home it started at, not the
                -- staging point above the deck.
                local pos_calls = card.setPosition.calls
                assert.is_true(#pos_calls >= 2, "staged, then put back")
                local last = pos_calls[#pos_calls].vals[1]
                assert.is_table(last, "the card was moved back at all")
                assert.are.equal(home.x, last.x)
                assert.are.equal(home.z, last.z)
                -- ...and re-locked, because a docked attachment is locked.
                local lock_calls = card.setLock.calls
                assert.is_true(
                    lock_calls[#lock_calls].vals[1] == true,
                    "and its lock is restored, or it drifts on the next bump"
                )
            end)

            it("reports FAILURE when the card did NOT land -- the deck swallowed the merge", function()
                -- 🔴 BY GUID, NEVER BY COUNT. This is the check that makes the
                -- caller's abort-and-keep-the-decks-in-agreement ruling
                -- possible: a silent no-op reported as success is exactly how a
                -- later resync deletes the card. Modelled with a lock that
                -- cannot be cleared -- the live-observed shape in which
                -- putObject refuses without throwing and without returning
                -- false, which is why a pcall cannot see it.
                local deck = deck_of({ "Filler" }, { locked = true, sticky = true })
                local card = docked_card("shield_card")
                local prev = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(g)
                    if g == "shield_card" then
                        return card
                    end
                    return prev(g)
                end

                local ok, reason = Bridge.move_attachment_card_to_deck("player1", "shield_card")

                assert.is_false(ok)
                assert.is_string(reason)
                assert.are.equal(1, #deck._contained, "and the deck box really did not take it")
            end)
        end)
    end)

    -- =========================================================
    -- spell card → discard auto-move (capture_spell_drop +
    -- on_spell_resolved handler)
    -- =========================================================

    describe("spell card auto-discard", function()
        local move_spy
        local orig_move

        before_each(function()
            Bridge._pending_spell_drop = nil
            orig_move = Bridge.move_card_to_discard
            move_spy = {}
            Bridge.move_card_to_discard = function(pk, guid)
                table.insert(move_spy, { pk = pk, guid = guid })
            end
        end)

        after_each(function()
            Bridge.move_card_to_discard = orig_move
            Bridge._pending_spell_drop = nil
        end)

        -- 🔴 EVERY capture here arms with THREE arguments, the way the one
        -- production caller (main._handle_action_card_drop) does, and every
        -- resolution carries the MATCHING {player_key, card_name} payload.
        -- These tests previously armed with two arguments and resolved with a
        -- bare `{}`, which took the no-name permissive branch of
        -- `Bridge._on_spell_resolved_move_card` -- a branch no production path
        -- can now produce. MEASURED 2026-08-16: with the two-argument form,
        -- breaking the match test outright (`if true then`, i.e. a NAMED
        -- capture is never consumed and the discard-on-resolve path is fully
        -- dead) left this file plus spec/s29_stranded_spell_card_spec.lua at
        -- 476 successes / 0 failures. Every assertion below was passing for a
        -- shape production does not produce.
        it("after capture, _on_spell_resolved_move_card moves the captured card", function()
            Bridge.capture_spell_drop("spell_guid_42", "player1", "Test Spell")
            Bridge._on_spell_resolved_move_card({ player_key = "player1", card_name = "Test Spell" })

            assert.are.equal(1, #move_spy)
            assert.are.equal("player1", move_spy[1].pk)
            assert.are.equal("spell_guid_42", move_spy[1].guid)
        end)

        it("without prior capture, _on_spell_resolved_move_card is a no-op (Runefold replay path)", function()
            Bridge._on_spell_resolved_move_card({ player_key = "player1", card_name = "Test Spell" })
            assert.are.equal(0, #move_spy)
        end)

        it("capture is single-use: handler clears pending state after firing", function()
            local resolution = { player_key = "player1", card_name = "Test Spell" }
            Bridge.capture_spell_drop("guid42", "player1", "Test Spell")
            Bridge._on_spell_resolved_move_card(resolution) -- consumes
            Bridge._on_spell_resolved_move_card(resolution) -- no pending state — no-op

            assert.are.equal(1, #move_spy)
        end)

        it("capture_spell_drop ignores nil/empty GUID", function()
            local resolution = { player_key = "player1", card_name = "Test Spell" }
            Bridge.capture_spell_drop(nil, "player1", "Test Spell")
            Bridge._on_spell_resolved_move_card(resolution)
            Bridge.capture_spell_drop("", "player1", "Test Spell")
            Bridge._on_spell_resolved_move_card(resolution)

            assert.are.equal(0, #move_spy)
        end)

        it("Events.fire on_spell_resolved triggers the registered handler", function()
            Bridge.register_event_handlers() -- re-register after Events.reset()
            Bridge.capture_spell_drop("guid42", "player1", "Test Spell")
            Events.fire("on_spell_resolved", { player_key = "player1", card_name = "Test Spell" })

            assert.are.equal(1, #move_spy)
            assert.are.equal("guid42", move_spy[1].guid)
        end)

        -- The consume rule itself, fenced from BOTH sides. S30 B1 narrowed the
        -- consume to the matching resolution because four emitters fire
        -- on_spell_resolved and one is the OPPONENT's reactive swift, resolving
        -- mid-flight of the caster's drag: it used to discard the caster's card
        -- AND disarm the capture, so the real resolution moments later moved
        -- nothing. Nothing in this file tested that until now.
        it("a NON-matching resolution neither moves the card nor disarms the capture", function()
            Bridge.capture_spell_drop("guid42", "player1", "Test Spell")

            -- The opponent's reactive swift, mid-drag.
            Bridge._on_spell_resolved_move_card({ player_key = "player2", card_name = "Spelleater" })
            -- The same seat's OTHER spell.
            Bridge._on_spell_resolved_move_card({ player_key = "player1", card_name = "Other Spell" })
            -- A payload with no identity at all.
            Bridge._on_spell_resolved_move_card({})

            assert.are.equal(0, #move_spy, "somebody else's resolution must not fly this card to the discard")
            assert.is_not_nil(Bridge._pending_spell_drop, "and must NOT disarm a capture that is still in flight")

            -- ...and the caster's own resolution still lands.
            Bridge._on_spell_resolved_move_card({ player_key = "player1", card_name = "Test Spell" })
            assert.are.equal(1, #move_spy)
            assert.are.equal("guid42", move_spy[1].guid)
            assert.is_nil(Bridge._pending_spell_drop)
        end)
    end)

    -- =========================================================
    -- Reactive-swift hand → discard wiring (Phase 2H-49)
    -- =========================================================

    describe("reactive-swift auto-discard", function()
        local discard_spy
        local orig_discard

        before_each(function()
            orig_discard = Bridge.discard_hand_card_by_name
            discard_spy = {}
            Bridge.discard_hand_card_by_name = function(pk, name)
                table.insert(discard_spy, { pk = pk, name = name })
                return true
            end
        end)

        after_each(function()
            Bridge.discard_hand_card_by_name = orig_discard
        end)

        it("source='reactive_swift' triggers discard_hand_card_by_name", function()
            Bridge._on_card_discarded_reactive_swift({
                player_key = "player1",
                card_name = "Neutralizing Ward",
                source = "reactive_swift",
            })
            assert.are.equal(1, #discard_spy)
            assert.are.equal("player1", discard_spy[1].pk)
            assert.are.equal("Neutralizing Ward", discard_spy[1].name)
        end)

        it("other sources (proactive spell, spelleater) are ignored", function()
            Bridge._on_card_discarded_reactive_swift({
                player_key = "player1",
                card_name = "Twin Flames",
                source = "spell_played",
            })
            Bridge._on_card_discarded_reactive_swift({
                player_key = "player1",
                card_name = "Drown in Oblivion",
                source = "spelleater",
            })
            assert.are.equal(0, #discard_spy)
        end)

        it("Events.fire on_card_discarded with reactive_swift triggers handler end-to-end", function()
            Bridge.register_event_handlers() -- re-register after Events.reset()
            Events.fire("on_card_discarded", {
                player_key = "player2",
                card_name = "Reversion",
                source = "reactive_swift",
            })
            assert.are.equal(1, #discard_spy)
            assert.are.equal("player2", discard_spy[1].pk)
            assert.are.equal("Reversion", discard_spy[1].name)
        end)
    end)

    -- =========================================================
    -- move_card_to_seeker_zone
    -- =========================================================

    describe("move_card_to_seeker_zone", function()
        before_each(function()
            _G.getObjectFromGUID = function(_)
                return nil
            end
        end)

        it("moves card to player1 seeker zone slot", function()
            local pos_spy = spy.new(function() end)
            local rot_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                guid = "seeker-home-1",
                setPositionSmooth = pos_spy,
                setRotation = rot_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "seeker-home-1" then
                    return card
                end
            end

            Bridge.move_card_to_seeker_zone("player1", "seeker-home-1")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            -- Matches setup.lua ASSET_POSITIONS.Red.seeker
            assert.are.equal(20, pos.x)
            assert.are.equal(-9, pos.z)
        end)

        it("moves card to player2 seeker zone slot", function()
            local pos_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                guid = "seeker-home-2",
                setPositionSmooth = pos_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "seeker-home-2" then
                    return card
                end
            end

            Bridge.move_card_to_seeker_zone("player2", "seeker-home-2")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            -- Matches setup.lua ASSET_POSITIONS.Blue.seeker
            assert.are.equal(-20, pos.x)
            assert.are.equal(9, pos.z)
        end)

        it("does not stack: y is constant regardless of seeker_zone length", function()
            State.players.player1.seeker_zone = { "PrevSeeker" }
            local pos_spy = spy.new(function() end)
            local card = _tts_mock.make_object({
                guid = "no-stack-test",
                setPositionSmooth = pos_spy,
            })
            _G.getObjectFromGUID = function(g)
                if g == "no-stack-test" then
                    return card
                end
            end

            Bridge.move_card_to_seeker_zone("player1", "no-stack-test")
            assert.spy(pos_spy).was.called(1)
            local pos = pos_spy.calls[1].vals[1]
            -- Single home slot — no length-based offset.
            assert.are.equal(0.96, pos.y)
        end)

        it("no-ops when card_guid is nil", function()
            assert.has_no.errors(function()
                Bridge.move_card_to_seeker_zone("player1", nil)
            end)
        end)

        it("no-ops when getObjectFromGUID returns nil", function()
            _G.getObjectFromGUID = function(_)
                return nil
            end
            assert.has_no.errors(function()
                Bridge.move_card_to_seeker_zone("player1", "no-such-guid")
            end)
        end)
    end)

    -- =========================================================
    -- store_bid_card / get_bid_card
    -- =========================================================

    describe("store_bid_card / get_bid_card", function()
        it("stores and retrieves a card object", function()
            local card = _tts_mock.make_object({ guid = "bid_card" })
            Bridge.store_bid_card("player1", card)
            assert.are.equal(card, Bridge.get_bid_card("player1"))
        end)

        it("clears reference after retrieval", function()
            local card = _tts_mock.make_object({ guid = "bid_card" })
            Bridge.store_bid_card("player1", card)
            Bridge.get_bid_card("player1")
            assert.is_nil(Bridge.get_bid_card("player1"))
        end)

        it("returns nil when nothing stored", function()
            Bridge._bid_card_objects = { player1 = nil, player2 = nil }
            assert.is_nil(Bridge.get_bid_card("player1"))
        end)

        it("stores independently per player", function()
            local card1 = _tts_mock.make_object({ guid = "c1" })
            local card2 = _tts_mock.make_object({ guid = "c2" })
            Bridge.store_bid_card("player1", card1)
            Bridge.store_bid_card("player2", card2)
            assert.are.equal(card1, Bridge.get_bid_card("player1"))
            assert.are.equal(card2, Bridge.get_bid_card("player2"))
        end)
    end)

    -- =========================================================
    -- return_bid_card_to_hand
    -- =========================================================

    describe("return_bid_card_to_hand", function()
        it("moves the card back to the hand zone position and clears the bid slot", function()
            local hand_pos = { x = 0, y = 2, z = -28 }
            local mock_hz = _tts_mock.make_object({
                guid = "hz",
                getPosition = function()
                    return hand_pos
                end,
            })
            _G.getObjectFromGUID = function(guid)
                if guid == Config.GUIDS.red_hand_zone then
                    return mock_hz
                end
                return original_getObjectFromGUID(guid)
            end

            local moved_to
            local card = _tts_mock.make_object({
                guid = "bidcard",
                setPositionSmooth = function(pos)
                    moved_to = pos
                end,
            })
            Bridge.store_bid_card("player1", card)

            Bridge.return_bid_card_to_hand("player1", card)

            assert.are.same(hand_pos, moved_to)
            assert.is_nil(Bridge.get_bid_card("player1"))
        end)

        it("handles a missing hand zone without erroring", function()
            _G.getObjectFromGUID = function()
                return nil
            end
            local card = _tts_mock.make_object({ guid = "bidcard2" })
            Bridge.store_bid_card("player2", card)

            assert.has_no.errors(function()
                Bridge.return_bid_card_to_hand("player2", card)
            end)
            -- Bid slot still cleared so we can't double-resolve.
            assert.is_nil(Bridge.get_bid_card("player2"))
        end)
    end)

    -- =========================================================
    -- _map_card_stats
    -- =========================================================

    describe("_map_card_stats", function()
        it("maps all CARD_DB stat names correctly", function()
            local card = {
                stats = {
                    accuracy = 5,
                    power_hit = 4,
                    power_graze = 2,
                    range = 8,
                    speed = 6,
                    defense = 13,
                    health = 12,
                },
            }
            local s = Bridge._map_card_stats(card)
            assert.are.equal(5, s.acc)
            assert.are.equal("4/2", s.pow)
            assert.are.equal(8, s.rng)
            assert.are.equal(6, s.spd)
            assert.are.equal(13, s.def)
            assert.are.equal(12, s.hp)
        end)

        it("handles missing stats with defaults", function()
            local card = { stats = {} }
            local s = Bridge._map_card_stats(card)
            assert.are.equal(0, s.acc)
            assert.are.equal("0/0", s.pow)
            assert.are.equal(0, s.rng)
            -- Speed deliberately has NO default — see the stationary-card specs
            -- below. An absent speed is the engine's "cannot move" sentinel.
            assert.is_nil(s.spd)
            assert.are.equal(3, s.def)
            assert.are.equal(5, s.hp)
        end)

        it("handles nil stats subtable", function()
            local card = {}
            local s = Bridge._map_card_stats(card)
            assert.are.equal(0, s.acc)
            assert.are.equal(5, s.hp)
        end)

        -- Stationary units (2 of 54 unit cards: Arcane Sentinel, Primal Totem)
        -- print NO speed stat at all. The engine already encodes "cannot move"
        -- as a nil/"-" speed: Movement.validate_move (movement.lua:326-329),
        -- validate_charge (:493) and validate_shift (:607) each reject it with
        -- "null speed stat". So the mapper must PRESERVE the absence — a
        -- fabricated default silently defeats that guard. Found in live play
        -- 2026-08-03: a deployed Arcane Sentinel could walk 4".
        it("leaves speed nil for a stationary card instead of inventing one", function()
            local card = {
                stats = { accuracy = 3, power_hit = 4, power_graze = 2, range = 10, defense = 12, health = 10 },
            }
            local s = Bridge._map_card_stats(card)
            assert.is_nil(s.spd)
        end)

        it("a unit built from a stationary card cannot move, charge or shift", function()
            local card = {
                stats = { accuracy = 3, power_hit = 4, power_graze = 2, range = 10, defense = 12, health = 10 },
            }
            State.units["sentry"] = {
                guid = "g_sentry",
                card_name = "Arcane Sentinel",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
                max_health = 10,
                conditions = {},
                attachments = {},
                stats = Bridge._map_card_stats(card),
                skills = {},
            }
            State.units["prey"] = {
                guid = "g_prey",
                card_name = "Test Unit",
                owner = "player2",
                position = { 3, 1, 0 },
                health = 10,
                max_health = 10,
                conditions = {},
                attachments = {},
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = {},
            }

            local moved = Movement.validate_move("sentry", { 1, 1, 0 })
            assert.is_false(moved.valid)
            assert.are.equal("null speed stat", moved.reason)

            local charged = Movement.validate_charge("sentry", "prey")
            assert.is_false(charged.valid)
            assert.are.equal("null speed stat", charged.reason)

            local shifted = Movement.validate_shift("sentry", { 1, 1, 0 })
            assert.is_false(shifted.valid)
            assert.are.equal("null speed stat", shifted.reason)

            State.units["sentry"] = nil
            State.units["prey"] = nil
        end)
    end)

    -- =========================================================
    -- get_deployable_cards
    -- =========================================================

    describe("get_deployable_cards", function()
        it("returns affordable unit/seeker cards", function()
            -- Inject a test unit into CARD_DB
            CARD_DB["TestUnit"] = { card_type = "unit", echo_cost = 5, name = "TestUnit", stats = {} }
            CARD_DB["TestSeeker"] = { card_type = "seeker", echo_cost = 3, name = "TestSeeker", stats = {} }
            State.players.player1.hand = { "TestUnit", "TestSeeker" }
            State.players.player1.echo = 10

            local result = Bridge.get_deployable_cards("player1")
            assert.are.equal(2, #result)
            assert.are.equal("TestUnit", result[1].card_name)
            assert.are.equal(5, result[1].echo_cost)
            assert.are.equal("TestSeeker", result[2].card_name)
        end)

        it("excludes non-unit card types", function()
            CARD_DB["TestSpell"] = { card_type = "channel", echo_cost = 2, name = "TestSpell" }
            State.players.player1.hand = { "TestSpell" }
            State.players.player1.echo = 10

            local result = Bridge.get_deployable_cards("player1")
            assert.are.equal(0, #result)
        end)

        it("excludes cards over echo budget", function()
            CARD_DB["ExpensiveUnit"] = { card_type = "unit", echo_cost = 20, name = "ExpensiveUnit", stats = {} }
            State.players.player1.hand = { "ExpensiveUnit" }
            State.players.player1.echo = 5

            local result = Bridge.get_deployable_cards("player1")
            assert.are.equal(0, #result)
        end)

        it("returns empty table when nothing deployable", function()
            State.players.player1.hand = {}
            State.players.player1.echo = 10

            local result = Bridge.get_deployable_cards("player1")
            assert.are.same({}, result)
        end)

        it("reports the Undertaker-discounted cost", function()
            CARD_DB["GraveUnit"] = {
                card_type = "unit",
                echo_cost = 6,
                name = "GraveUnit",
                skills = { { name = "Undertaker", level = 2 } },
                stats = {},
            }
            CARD_DB["DiscardU"] = { card_type = "unit", echo_cost = 3, name = "DiscardU" }
            State.players.player1.hand = { "GraveUnit" }
            State.players.player1.echo = 10
            State.players.player1.discard = { "DiscardU", "DiscardU" }

            local result = Bridge.get_deployable_cards("player1")
            assert.are.equal(1, #result)
            assert.are.equal(4, result[1].echo_cost) -- 6 - 2 discount
        end)

        it("includes a unit affordable only via the Undertaker discount", function()
            CARD_DB["GraveUnit2"] = {
                card_type = "unit",
                echo_cost = 6,
                name = "GraveUnit2",
                skills = { { name = "Undertaker", level = 2 } },
                stats = {},
            }
            CARD_DB["DiscardU2"] = { card_type = "unit", echo_cost = 3, name = "DiscardU2" }
            State.players.player1.hand = { "GraveUnit2" }
            State.players.player1.echo = 4 -- < base 6, == discounted 4
            State.players.player1.discard = { "DiscardU2", "DiscardU2" }

            local result = Bridge.get_deployable_cards("player1")
            assert.are.equal(1, #result)
            assert.are.equal("GraveUnit2", result[1].card_name)
        end)

        -- =====================================================
        -- S27-D3: the seeker is invisible to the deploy HUD
        -- =====================================================
        -- Reproduced live on an honestly-driven game at round-1 staging:
        -- get_deployable_cards('player1') returned 3 hand units while
        -- State.players.player1.seeker_card = "Sigrith Andravos" was staged
        -- successfully by the very next resolve_decision. The list walked
        -- `player.hand` only, but stage_unit accepts the seeker FROM THE
        -- SEEKER ZONE -- so the HUD's "N deployable" undercounted by one and
        -- the seeker looked undeployable.
        describe("S27-D3 — seeker from the seeker zone", function()
            before_each(function()
                CARD_DB["D3Seeker"] = { card_type = "seeker", echo_cost = 10, name = "D3Seeker", stats = {} }
                CARD_DB["D3Unit"] = { card_type = "unit", echo_cost = 3, name = "D3Unit", stats = {} }
                State.players.player1.hand = { "D3Unit" }
                State.players.player1.echo = 25
                State.players.player1.seeker_card = "D3Seeker"
                State.units = {}
            end)

            it("lists the seeker even though it is not in hand", function()
                local result = Bridge.get_deployable_cards("player1")
                assert.are.equal(2, #result, "hand unit + seeker")
                local names = {}
                for _, entry in ipairs(result) do
                    names[entry.card_name] = entry.echo_cost
                end
                assert.is_not_nil(names["D3Seeker"], "seeker missing from the deployable list")
                assert.are.equal(10, names["D3Seeker"])
            end)

            it("agrees with stage_unit: everything listed can actually be staged", function()
                State.deploy_state = { staged = { player1 = {}, player2 = {} } }
                local listed = Bridge.get_deployable_cards("player1")
                for _, entry in ipairs(listed) do
                    local ok = Bridge.stage_unit("player1", entry.card_name, nil, { 0, 1, 0 })
                    assert.is_true(
                        ok.valid,
                        entry.card_name .. " was listed but stage_unit refused: " .. tostring(ok.reason)
                    )
                end
            end)

            it("drops the seeker once it is already deployed as a live unit", function()
                State.units["seeker_live"] = { unit_id = "seeker_live", owner = "player1", card_name = "D3Seeker" }
                local result = Bridge.get_deployable_cards("player1")
                for _, entry in ipairs(result) do
                    assert.are_not.equal("D3Seeker", entry.card_name, "a deployed seeker must not be re-listed")
                end
                assert.are.equal(1, #result)
            end)

            it("drops the seeker when the player cannot afford it", function()
                State.players.player1.echo = 4 -- < the seeker's 10, >= the unit's 3
                local result = Bridge.get_deployable_cards("player1")
                assert.are.equal(1, #result)
                assert.are.equal("D3Unit", result[1].card_name)
            end)

            it("lists the seeker only once when it is somehow also in hand", function()
                State.players.player1.hand = { "D3Unit", "D3Seeker" }
                local result = Bridge.get_deployable_cards("player1")
                local seen = 0
                for _, entry in ipairs(result) do
                    if entry.card_name == "D3Seeker" then
                        seen = seen + 1
                    end
                end
                assert.are.equal(1, seen, "the seeker was listed twice")
            end)

            it("lists nothing extra when the player has no seeker recorded", function()
                State.players.player1.seeker_card = nil
                local result = Bridge.get_deployable_cards("player1")
                assert.are.equal(1, #result)
                assert.are.equal("D3Unit", result[1].card_name)
            end)
        end)
    end)

    -- =========================================================
    -- stage_unit (deploy phase: drag-to-stage)
    -- =========================================================

    describe("stage_unit", function()
        before_each(function()
            CARD_DB["StageTestUnit"] = {
                card_type = "unit",
                echo_cost = 3,
                name = "StageTestUnit",
                stats = {
                    accuracy = 1,
                    power_hit = 2,
                    power_graze = 1,
                    range = 0,
                    speed = 5,
                    defense = 8,
                    health = 6,
                },
            }
            CARD_DB["StageTestSeeker"] = {
                card_type = "seeker",
                echo_cost = 0,
                name = "StageTestSeeker",
                stats = {
                    accuracy = 2,
                    power_hit = 4,
                    power_graze = 2,
                    range = 0,
                    speed = 5,
                    defense = 12,
                    health = 18,
                },
            }
            State.players.player1.hand = { "StageTestUnit" }
            State.players.player1.echo = 10
            State.players.player1.seeker_card = "StageTestSeeker"
            State.deploy_state = { staged = { player1 = {}, player2 = {} } }
        end)

        it("stages a unit from hand: removes from hand, deducts echo, queues entry", function()
            local result = Bridge.stage_unit("player1", "StageTestUnit", nil, { 0, 1, 0 })
            assert.is_true(result.valid)
            assert.are.equal(0, #State.players.player1.hand)
            assert.are.equal(7, State.players.player1.echo) -- 10 - 3
            assert.are.equal(1, #State.deploy_state.staged.player1)
            assert.are.equal("StageTestUnit", State.deploy_state.staged.player1[1].card_name)
        end)

        it("stages a seeker without requiring it in hand", function()
            -- Seeker is NOT in hand — it lives at the seeker zone slot.
            -- stage_unit must accept it via State.players[pk].seeker_card.
            State.players.player1.hand = {} -- nothing in hand
            local result = Bridge.stage_unit("player1", "StageTestSeeker", nil, { 0, 1, 0 })
            assert.is_true(result.valid)
            assert.are.equal(1, #State.deploy_state.staged.player1)
            assert.are.equal("StageTestSeeker", State.deploy_state.staged.player1[1].card_name)
            -- Hand untouched.
            assert.are.equal(0, #State.players.player1.hand)
        end)

        it("rejects a seeker card not registered to this player", function()
            -- player1 has a different seeker_card; trying to stage someone
            -- else's seeker should fail without consuming echo.
            State.players.player1.seeker_card = "DifferentSeeker"
            State.players.player1.hand = {}
            local result = Bridge.stage_unit("player1", "StageTestSeeker", nil, { 0, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal(10, State.players.player1.echo) -- untouched
        end)

        it("rejects a seeker that is already deployed as a live unit", function()
            -- Seeker can't be deployed twice. If a State.units entry already
            -- exists with this player + card_name, the stage attempt fails.
            State.units["live_seeker"] = {
                owner = "player1",
                card_name = "StageTestSeeker",
                health = 10,
            }
            State.players.player1.hand = {}
            local result = Bridge.stage_unit("player1", "StageTestSeeker", nil, { 0, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal(10, State.players.player1.echo) -- untouched
        end)

        it("rejects when echo is insufficient (unit)", function()
            State.players.player1.echo = 1 -- < 3 cost
            local result = Bridge.stage_unit("player1", "StageTestUnit", nil, { 0, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal(1, State.players.player1.echo)
            assert.are.equal(1, #State.players.player1.hand) -- not removed
        end)

        it("rejects a unit not in hand", function()
            State.players.player1.hand = {} -- nothing to stage
            local result = Bridge.stage_unit("player1", "StageTestUnit", nil, { 0, 1, 0 })
            assert.is_false(result.valid)
        end)
    end)

    -- =========================================================
    -- deploy_unit
    -- =========================================================

    describe("deploy_unit", function()
        before_each(function()
            CARD_DB["Soldier"] = {
                card_type = "unit",
                echo_cost = 5,
                name = "Soldier",
                stats = {
                    accuracy = 3,
                    power_hit = 4,
                    power_graze = 2,
                    range = 0,
                    speed = 5,
                    defense = 10,
                    health = 8,
                },
                skills = { { name = "Shield", level = 1 } },
            }
            State.players.player1.hand = { "Soldier" }
            State.players.player1.echo = 10
            State.round = 1
            State.deployment_zone = nil
        end)

        -- S40 round 3: the atomic sibling parks on the same lift-first rule as
        -- place_unit. It validates that the card IS in the logical hand, so a
        -- scripted caller's card_obj is hand-owned by construction.
        local function recording_card(guid)
            local calls = {}
            local card = _tts_mock.make_object({
                guid = guid,
                getGUID = function()
                    return guid
                end,
                setPosition = function(pos)
                    table.insert(calls, { "setPosition", pos })
                end,
                setPositionSmooth = function(pos)
                    table.insert(calls, { "setPositionSmooth", pos })
                end,
            })
            return card, calls
        end

        it("lifts a HAND-OWNED card out of the hand zone before parking it in the row", function()
            Bridge._deployed_card_slots = { player1 = {}, player2 = {} }
            local card, calls = recording_card("du_card_hand")
            local zone = make_mock_hand_zone({ card })
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "du_card_hand" then
                    return card
                elseif g == Config.GUIDS.red_hand_zone then
                    return zone
                end
                return saved(g)
            end

            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 }, card)

            assert.is_true(r.valid)
            assert.are.equal("setPosition", calls[1] and calls[1][1], "an INSTANT lift comes first")
            assert.are.equal("setPositionSmooth", calls[2] and calls[2][1])
            assert.are.same(calls[1][2], calls[2][2], "both aim at the row slot")
        end)

        it("does not lift a card the hand zone does not hold -- a non-empty hand is not the same test", function()
            Bridge._deployed_card_slots = { player1 = {}, player2 = {} }
            local card, calls = recording_card("du_card_mat")
            local other = _tts_mock.make_object({ guid = "du_other" })
            local zone = make_mock_hand_zone({ other })
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "du_card_mat" then
                    return card
                elseif g == Config.GUIDS.red_hand_zone then
                    return zone
                end
                return saved(g)
            end

            Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 }, card)

            assert.are.equal(1, #calls)
            assert.are.equal("setPositionSmooth", calls[1][1])
        end)

        it("creates State.units entry on success", function()
            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            assert.is_true(r.valid)
            assert.is_not_nil(r.unit_id)
            local u = State.units[r.unit_id]
            assert.is_not_nil(u)
            assert.are.equal("Soldier", u.card_name)
            assert.are.equal("player1", u.owner)
        end)

        it("returns correct mapped stats", function()
            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            local u = State.units[r.unit_id]
            assert.are.equal(3, u.stats.acc)
            assert.are.equal("4/2", u.stats.pow)
            assert.are.equal(0, u.stats.rng)
            assert.are.equal(5, u.stats.spd)
            assert.are.equal(10, u.stats.def)
            assert.are.equal(8, u.stats.hp)
            assert.are.equal(8, u.health)
            assert.are.equal(8, u.max_health)
        end)

        it("removes card from hand", function()
            Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            assert.are.equal(0, #State.players.player1.hand)
        end)

        it("deducts echo", function()
            Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            assert.are.equal(5, State.players.player1.echo)
        end)

        it("fires on_unit_deployed event", function()
            local fired = nil
            Events.on("on_unit_deployed", function(data)
                fired = data
            end)
            Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            assert.is_not_nil(fired)
            assert.are.equal("Soldier", fired.card_name)
            assert.are.equal("player1", fired.owner)
            assert.are.equal("deploy_phase", fired.source)
        end)

        it("copies skills from card", function()
            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            local u = State.units[r.unit_id]
            assert.are.equal(1, #u.skills)
            assert.are.equal("Shield", u.skills[1].name)
            assert.are.equal(1, u.skills[1].level)
        end)

        it("sets deployed_this_round = true, exhausted = false", function()
            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            local u = State.units[r.unit_id]
            assert.is_true(u.deployed_this_round)
            assert.is_false(u.exhausted)
        end)

        it("fails for non-unit card type", function()
            CARD_DB["Heal"] = { card_type = "channel", echo_cost = 2, name = "Heal" }
            State.players.player1.hand = { "Heal" }
            local r = Bridge.deploy_unit("player1", "Heal", { 0, 1, 0 })
            assert.is_false(r.valid)
            assert.are.equal("card is not a unit or seeker", r.reason)
        end)

        it("fails for card not in hand", function()
            State.players.player1.hand = {}
            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            assert.is_false(r.valid)
            assert.are.equal("card not in hand", r.reason)
        end)

        it("fails for insufficient echo", function()
            State.players.player1.echo = 2
            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 })
            assert.is_false(r.valid)
            assert.are.equal("insufficient echo", r.reason)
        end)

        it("fails for card not found in database", function()
            State.players.player1.hand = { "Nonexistent" }
            local r = Bridge.deploy_unit("player1", "Nonexistent", { 0, 1, 0 })
            assert.is_false(r.valid)
            assert.are.equal("card not found in database", r.reason)
        end)

        it("works without physical card object", function()
            local r = Bridge.deploy_unit("player1", "Soldier", { 0, 1, 0 }, nil)
            assert.is_true(r.valid)
        end)
    end)

    -- =========================================================
    -- Undertaker (deploy-cost reduction)
    -- =========================================================

    describe("Undertaker echo discount", function()
        before_each(function()
            CARD_DB["GraveTestUnit"] = {
                card_type = "unit",
                echo_cost = 6,
                name = "GraveTestUnit",
                skills = { { name = "Undertaker", level = 2 } },
                stats = {
                    accuracy = 1,
                    power_hit = 2,
                    power_graze = 1,
                    range = 0,
                    speed = 5,
                    defense = 8,
                    health = 6,
                },
            }
            CARD_DB["DiscardUnit"] = { card_type = "unit", echo_cost = 3, name = "DiscardUnit" }
            CARD_DB["DiscardSpell"] = { card_type = "channel", echo_cost = 2, name = "DiscardSpell" }
            State.players.player1.hand = { "GraveTestUnit" }
            State.players.player1.echo = 10
            State.players.player1.discard = {}
            State.round = 1
            State.deployment_zone = nil
            State.deploy_state = { staged = { player1 = {}, player2 = {} } }
        end)

        it("deploy_unit charges 2 fewer echo with >= 2 units in discard", function()
            State.players.player1.discard = { "DiscardUnit", "DiscardUnit" }
            local r = Bridge.deploy_unit("player1", "GraveTestUnit", { 0, 1, 0 })
            assert.is_true(r.valid)
            assert.are.equal(6, State.players.player1.echo) -- 10 - (6 - 2)
        end)

        it("deploy_unit charges full cost with fewer than 2 units in discard", function()
            State.players.player1.discard = { "DiscardUnit" }
            local r = Bridge.deploy_unit("player1", "GraveTestUnit", { 0, 1, 0 })
            assert.is_true(r.valid)
            assert.are.equal(4, State.players.player1.echo) -- 10 - 6, no discount
        end)

        it("counts only unit cards in discard, not spells", function()
            -- One unit + two spells = only 1 unit; discount must NOT apply.
            State.players.player1.discard = { "DiscardUnit", "DiscardSpell", "DiscardSpell" }
            local r = Bridge.deploy_unit("player1", "GraveTestUnit", { 0, 1, 0 })
            assert.is_true(r.valid)
            assert.are.equal(4, State.players.player1.echo) -- 10 - 6, no discount
        end)

        it("affordability check uses the reduced cost", function()
            -- Only 4 echo, base cost 6 — without the discount this would fail,
            -- but 2 units in discard make the effective cost 4.
            State.players.player1.echo = 4
            State.players.player1.discard = { "DiscardUnit", "DiscardUnit" }
            local r = Bridge.deploy_unit("player1", "GraveTestUnit", { 0, 1, 0 })
            assert.is_true(r.valid)
            assert.are.equal(0, State.players.player1.echo)
        end)

        it("stage_unit charges 2 fewer echo with >= 2 units in discard", function()
            State.players.player1.discard = { "DiscardUnit", "DiscardUnit" }
            local r = Bridge.stage_unit("player1", "GraveTestUnit", nil, { 0, 1, 0 })
            assert.is_true(r.valid)
            assert.are.equal(6, State.players.player1.echo) -- 10 - (6 - 2)
        end)

        it("effective_unit_cost (UI accessor) returns the discounted cost", function()
            State.players.player1.discard = { "DiscardUnit", "DiscardUnit" }
            assert.are.equal(4, Bridge.effective_unit_cost("player1", "GraveTestUnit")) -- 6 - 2
        end)

        it("effective_unit_cost (UI accessor) returns full cost with < 2 units in discard", function()
            State.players.player1.discard = { "DiscardUnit" }
            assert.are.equal(6, Bridge.effective_unit_cost("player1", "GraveTestUnit"))
        end)
    end)

    -- =========================================================
    -- switch_seat_for_player (hot-seat)
    -- =========================================================

    describe("switch_seat_for_player", function()
        local player_mock
        local original_Player

        before_each(function()
            player_mock = {
                Red = { color = "Red", seated = false, changeColor = function() end },
                Blue = { color = "Blue", seated = false, changeColor = function() end },
            }
            original_Player = _G.Player
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return player_mock[color]
                end,
            })
        end)

        after_each(function()
            _G.Player = original_Player
        end)

        it("switches seat from Red to Blue when target is player2 and Blue is empty", function()
            State.hot_seat = true
            player_mock.Red.seated = true
            local s = spy.on(player_mock.Red, "changeColor")

            Bridge.switch_seat_for_player("player2")

            assert.spy(s).was.called(1)
            -- spy.calls[1].vals holds the positional args passed to the spy.
            -- changeColor is called as Player["Red"].changeColor("Blue") so
            -- vals[1] == "Blue" (no implicit self since we use `.` not `:`).
            assert.are.equal("Blue", s.calls[1].vals[1])
        end)

        it("is a noop when State.hot_seat is false", function()
            State.hot_seat = false
            player_mock.Red.seated = true
            local s = spy.on(player_mock.Red, "changeColor")

            Bridge.switch_seat_for_player("player2")

            assert.spy(s).was_not_called()
        end)

        it("is a noop when the target color is already seated (online play)", function()
            State.hot_seat = true
            player_mock.Red.seated = true
            player_mock.Blue.seated = true
            local s = spy.on(player_mock.Red, "changeColor")

            Bridge.switch_seat_for_player("player2")

            assert.spy(s).was_not_called()
        end)

        it("is a noop when nobody is seated at either player color", function()
            State.hot_seat = true
            local s_red = spy.on(player_mock.Red, "changeColor")
            local s_blue = spy.on(player_mock.Blue, "changeColor")

            Bridge.switch_seat_for_player("player2")

            assert.spy(s_red).was_not_called()
            assert.spy(s_blue).was_not_called()
        end)

        it("is a noop when the human is already sitting at the target color", function()
            State.hot_seat = true
            player_mock.Blue.seated = true
            local s = spy.on(player_mock.Blue, "changeColor")

            Bridge.switch_seat_for_player("player2")

            assert.spy(s).was_not_called()
        end)
    end)
end)

-- =========================================================
-- Bridge.detect_hot_seat / Bridge.refresh_hot_seat
--
-- State.hot_seat had no production writer other than State.init()'s
-- unconditional `true`, so the entire per-seat prompt layer in lua/ui.lua
-- (12 readers, all testing `State.hot_seat == false`) was structurally
-- unreachable. These pin the detection that turns it on -- and, just as
-- importantly, the four ways it must REFUSE to turn it on: a wrong `false`
-- paints a prompt for a colour nobody occupies, which is a silent freeze,
-- whereas a wrong `true` is just the behaviour that shipped for years.
-- =========================================================
describe("Bridge hot-seat detection", function()
    local original_Player
    local seated

    before_each(function()
        State.init()
        seated = { Red = false, Blue = false }
        original_Player = _G.Player
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return { color = color, seated = seated[color] == true }
            end,
        })
    end)

    after_each(function()
        _G.Player = original_Player
    end)

    it("both player seats occupied -> hot seat OFF", function()
        seated.Red = true
        seated.Blue = true
        assert.is_false(Bridge.detect_hot_seat())
        assert.is_false(Bridge.refresh_hot_seat())
        assert.is_false(State.hot_seat)
    end)

    it("one seat occupied -> stays hot seat", function()
        seated.Red = true
        assert.is_true(Bridge.detect_hot_seat())
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat)
    end)

    it("the OTHER single seat occupied -> stays hot seat", function()
        seated.Blue = true
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat)
    end)

    it("zero seats occupied (the solo-testing case) -> stays hot seat", function()
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat)
    end)

    it("recomputes DOWN again: two seated humans, then one leaves", function()
        seated.Red = true
        seated.Blue = true
        Bridge.refresh_hot_seat()
        assert.is_false(State.hot_seat)

        seated.Blue = false
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat, "one human left at the table must get every prompt back")
    end)

    it("a throwing seat lookup falls back to hot seat and does not propagate", function()
        -- Player is userdata in the live VM; a stale/destroyed seat reference
        -- throws a CLR NRE on plain indexing, which no type check predicts.
        _G.Player = setmetatable({}, {
            __index = function()
                error("boom: simulated CLR NRE reading a stale seat reference")
            end,
        })
        local ok, result = pcall(Bridge.detect_hot_seat)
        assert.is_true(ok, "detection must swallow its own failure: " .. tostring(result))
        assert.is_true(result)

        State.set_hot_seat(false)
        local ok_refresh = pcall(Bridge.refresh_hot_seat)
        assert.is_true(ok_refresh, "refresh must not throw out onto the load path")
        assert.is_true(State.hot_seat, "an unreadable seat map must resolve to hot seat, not stay false")
    end)

    it("an unconfigured player colour resolves to hot seat even with humans seated", function()
        seated.Red = true
        seated.Blue = true
        State.players.player2.color = nil
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat, "a prompt owner with no colour can never be gated to a seat")
    end)

    it("never leaves nil on the flag (ui.lua reads the literal `== false`)", function()
        -- Discriminating version. The previous shape set State.hot_seat = nil
        -- and then asserted is_true after a refresh -- which held whether or not
        -- State.set_hot_seat normalized anything, because detect_hot_seat
        -- returns `not both_seated` or the literal true and can never hand back
        -- a nil. So detection is stubbed to produce the one value the setter
        -- exists to absorb; the point is that refresh routes THROUGH the setter
        -- instead of assigning detection's result.
        --
        -- What a raw assignment would cost: nil on the flag reads as HOT SEAT at
        -- every ui.lua consumer (all 12 test `State.hot_seat == false`) and as
        -- ONLINE play at Bridge.switch_seat_for_player's `if not State.hot_seat`
        -- guard, so the seat never moves and the prompt is painted for a colour
        -- nobody is sitting at.
        local original_detect = Bridge.detect_hot_seat
        Bridge.detect_hot_seat = function()
            return nil
        end
        State.hot_seat = nil
        local returned = Bridge.refresh_hot_seat()
        Bridge.detect_hot_seat = original_detect

        assert.is_true(returned, "refresh must hand back the NORMALIZED value, not detection's raw result")
        assert.is_true(State.hot_seat, "a nil here makes ui.lua and switch_seat_for_player disagree")

        -- And the normalization is one-directional: a real `false` must survive.
        seated.Red = true
        seated.Blue = true
        assert.is_false(Bridge.refresh_hot_seat())
        assert.is_false(State.hot_seat)
    end)

    it("announces on a flip without depending on printToAll existing", function()
        -- setup.lua:838 justifies calling this bare on the start-game path with
        -- "refresh_hot_seat swallows its own failures and leaves hot seat on".
        -- detect_hot_seat pcalls its own seat reads and set_hot_seat is pure, so
        -- the announce was the only surface that could still throw out onto that
        -- path -- and it is reached exactly when the mode FLIPS, which is the
        -- moment a load-path abort is most expensive.
        local saved_print = _G.printToAll
        _G.printToAll = nil
        seated.Red = true
        seated.Blue = true

        local ok, err = pcall(Bridge.refresh_hot_seat)

        _G.printToAll = saved_print
        assert.is_true(ok, "the announce must not throw out onto the load path: " .. tostring(err))
        assert.is_false(State.hot_seat, "the flip must still be recorded even with no way to announce it")
    end)
end)

describe("Bridge.rim_distance_inches / within_rim", function()
    before_each(function()
        State.init()
        State.units = {
            a = { guid = "ga", position = { 0, 1, 0 }, owner = "player1" },
            b = { guid = "gb", position = { 5, 1, 0 }, owner = "player2" },
            c = { guid = "gc", position = { 20, 1, 0 }, owner = "player2" },
        }
    end)

    it("returns center distance minus both base radii (fallback 0.75 each)", function()
        -- center = 5", both radii 0.75 → rim = 5 - 1.5 = 3.5"
        local d = Bridge.rim_distance_inches("a", "b")
        assert.is_true(math.abs(d - 3.5) < 0.01)
    end)

    it("clamps at 0 when bases overlap", function()
        State.units.b.position = { 1, 1, 0 } -- center 1", bases 0.75+0.75 = 1.5 → negative
        local d = Bridge.rim_distance_inches("a", "b")
        assert.are.equal(0, d)
    end)

    it("returns math.huge for unknown units", function()
        assert.are.equal(math.huge, Bridge.rim_distance_inches("a", "missing"))
        assert.are.equal(math.huge, Bridge.rim_distance_inches("missing", "b"))
    end)

    it("within_rim reflects rim distance vs range", function()
        -- rim(a,b) = 3.5" → within 4" yes, within 3" no.
        assert.is_true(Bridge.within_rim("a", "b", 4))
        assert.is_false(Bridge.within_rim("a", "b", 3))
    end)

    it("rim is monotonically ≤ center distance (never stretches)", function()
        local rim = Bridge.rim_distance_inches("a", "c")
        local center = Movement.to_inches(Movement.distance(State.units.a.position, State.units.c.position))
        assert.is_true(rim <= center + 0.001)
    end)
end)

-- =========================================================================
-- Bridge.resync_hand_from_physical -- S28 #4
--
-- WHAT WAS WRONG WITH THE THREE SPECS THAT USED TO BE HERE. They set
-- `_G.Player` to a Lua TABLE, which sailed straight through the function's
-- `type(_G.Player) ~= "table"` gate and certified, in detail, a function that
-- COULD NOT RUN IN PRODUCTION: in TTS `Player` is USERDATA, so that gate was
-- always true and this returned 0 for its entire life. The stub was not
-- neutral -- it was the only reason the bug survived review.
--
-- The gate now matches the two already-repaired siblings in the same file
-- (`discard_hand_card_by_name`, `_deployed_take_from_hand`): a bare
-- `if not _G.Player`, then a pcall-wrapped index. So these specs feed it a
-- Player that is genuinely not a table.
-- =========================================================================

---A `Player` global that is genuinely NOT a Lua table -- what TTS hands us.
---
---Pure Lua cannot mint userdata, but it can borrow one: `io.tmpfile()` returns
---a fresh file handle (`type(x) == "userdata"`) whose metatable belongs to
---THAT HANDLE ALONE. Functions and threads share one metatable per type, so
---hijacking either would reach every function in the VM; a file handle does
---not, and io.stdout is untouched. Swapping its `__index` for a seat map
---reproduces the one property the old gate turned on: indexable, and not a
---table.
---
---WHAT THIS STILL CANNOT MODEL, AND WHERE THAT CLAIM BELONGS. TTS's `Player`
---can raise a CLR NullReferenceException that BYPASSES pcall entirely
---(docs/progress/phase_2h.md:693). Every pcall in resync_hand_from_physical is
---written against that hazard and no busted spec can prove it holds -- that
---one is an in-TTS scenario, not a unit test.
---The `restore` closure also clears `_G.Player`, so the fixture is
---SELF-CONTAINED rather than relying on the file-level `_tts_mock.restore()`
---to sweep up after it. Every caller here installs the handle as `_G.Player`;
---leaving that pointing at a closed file handle for whatever runs next is the
---kind of cross-test residue `busted --shuffle` finds and nothing else does.
---@param seats table Colour -> seat object
---@return userdata player, function restore Call `restore` when done
local function userdata_player(seats)
    local ud = io.tmpfile()
    if not ud then
        error("no userdata source available to model TTS's Player global")
    end
    local saved_mt = debug.getmetatable(ud)
    debug.setmetatable(ud, { __index = seats })
    return ud,
        function()
            debug.setmetatable(ud, saved_mt)
            pcall(function()
                ud:close()
            end)
            _G.Player = nil
        end
end

---A hand-zone card object whose CardID resolves through CARD_ID_MAP.
---@param card_id integer
---@param guid string
---@return table
local function zone_hand_card(card_id, guid)
    return {
        getData = function()
            return { CardID = card_id }
        end,
        getName = function()
            return ""
        end,
        getNickname = function()
            return ""
        end,
        getGUID = function()
            return guid
        end,
    }
end

---Install a userdata `Player` whose seats answer with the given hand contents.
---@param seats table Colour -> array of card objects
---@return userdata player, function restore
local function seat_hands(seats)
    local seat_map = {}
    for colour, cards in pairs(seats) do
        seat_map[colour] = {
            getHandObjects = function()
                return cards
            end,
        }
    end
    return userdata_player(seat_map)
end

describe("Bridge.resync_hand_from_physical", function()
    local restore_player

    before_each(function()
        State.init()
        restore_player = nil
    end)

    after_each(function()
        if restore_player then
            restore_player()
            restore_player = nil
        end
    end)

    local function install(seats)
        local player, restore = seat_hands(seats)
        restore_player = restore
        _G.Player = player
    end

    it("runs at all when Player is not a Lua table -- the whole point of the fix", function()
        -- The assertion that would have caught the original bug. The ONLY
        -- difference from the specs this replaces is that `Player` is userdata,
        -- and on that Player the old implementation returned 0 while reporting
        -- 2 for the table the old specs handed it.
        install({ Red = { zone_hand_card(8200, "card_a") } })
        assert.are.equal("userdata", type(_G.Player), "the fixture stopped modelling TTS")
        assert.are.equal(1, Bridge.resync_hand_from_physical("player1"))
    end)

    it("rebuilds the logical hand from physical hand-zone CardIDs", function()
        -- CARD_ID_MAP[8200] = "Armored Revenant" (lua/card_id_map.lua).
        install({ Red = { zone_hand_card(8200, "card_a"), zone_hand_card(8200, "card_b") } })
        State.players.player1.hand = { "Great Shield", "Healing Light" } -- desynced

        local n = Bridge.resync_hand_from_physical("player1")

        assert.are.equal(2, n)
        assert.are.equal("Armored Revenant", State.players.player1.hand[1])
        assert.are.equal("Armored Revenant", State.players.player1.hand[2])
    end)

    it("tags each resolved card's GUID to its owner", function()
        install({ Blue = { zone_hand_card(8200, "blue_card_1") } })
        Bridge._card_owners = {}

        Bridge.resync_hand_from_physical("player2")

        assert.are.equal("player2", Bridge._card_owners["blue_card_1"])
    end)

    it("skips unresolvable cards rather than creating phantom entries", function()
        install({
            Red = {
                zone_hand_card(99999999, "bad"), -- not in CARD_ID_MAP
                zone_hand_card(8200, "good"),
            },
        })

        local n = Bridge.resync_hand_from_physical("player1")

        assert.are.equal(1, n)
        assert.are.equal("Armored Revenant", State.players.player1.hand[1])
        assert.is_nil(State.players.player1.hand[2])
    end)

    it("leaves the hand alone when the seat is absent from Player", function()
        install({ Blue = {} }) -- no Red seat
        State.players.player1.hand = { "x" }

        assert.are.equal(0, Bridge.resync_hand_from_physical("player1"))
        assert.are.equal("x", State.players.player1.hand[1])
    end)

    it("leaves the hand alone when there is no Player global at all", function()
        _G.Player = nil
        State.players.player1.hand = { "x" }

        assert.are.equal(0, Bridge.resync_hand_from_physical("player1"))
        assert.are.equal("x", State.players.player1.hand[1])
    end)

    it("leaves the hand alone when the seat throws on getHandObjects", function()
        -- A stale seat wrapper. The pcall around getHandObjects is what stops
        -- this taking the caller down; the CLR-NRE variant of the same hazard
        -- is the part only an in-TTS run can settle.
        local player, restore = userdata_player({
            Red = {
                getHandObjects = function()
                    error("stale seat")
                end,
            },
        })
        restore_player = restore
        _G.Player = player
        State.players.player1.hand = { "x" }

        assert.are.equal(0, Bridge.resync_hand_from_physical("player1"))
        assert.are.equal("x", State.players.player1.hand[1])
    end)

    it("returns 0 for a player key that does not exist", function()
        install({ Red = { zone_hand_card(8200, "card_a") } })
        assert.are.equal(0, Bridge.resync_hand_from_physical("player9"))
    end)
end)

-- =========================================================================
-- detect_zone_card's drag-time recovery -- S28 #4, and it is now DELETED
--
-- Both of this function's speculative-resync specs used to live here, pinning
-- the recovery's behaviour. The recovery itself is gone (see the headstone in
-- `Bridge.detect_zone_card`), so what is pinned now is the SIMPLER and STRONGER
-- contract that replaced it: an unresolvable drop resolves NOTHING and TOUCHES
-- NOTHING.
--
-- Why that is the better contract, in one line: without the recovery an
-- unresolvable drop fails visibly and recoverably (main.lua's deploy handler
-- prints the card name and CardID; the card is still on the table). With it,
-- the same drop could strike cards out of an UNINVOLVED player's hand --
-- measured, in the review round that killed it -- and a hand short by one card
-- is still a plausible hand, so nothing surfaces the loss.
--
-- IDENTITY IS ASSERTED, not just contents. `assert.are.same` on a rebuilt table
-- would pass just as happily for a hand that had been REPLACED, and replacing
-- the table orphans every live `ctx.hand` alias (see the identity block below).
-- =========================================================================

describe("Bridge.detect_zone_card -- an unresolvable drop", function()
    local restore_player

    before_each(function()
        State.init()
        Bridge._card_owners = {}
        restore_player = nil
    end)

    after_each(function()
        if restore_player then
            restore_player()
            restore_player = nil
        end
    end)

    local function install(seats)
        local player, restore = seat_hands(seats)
        restore_player = restore
        _G.Player = player
    end

    it("returns nil, nil and leaves BOTH hands untouched -- contents and identity", function()
        -- The exact scenario the deleted recovery mishandled. Red physically
        -- holds a card that its logical hand does not list, so a resync WOULD
        -- have rebuilt player1's hand -- and, in the same pass, would have
        -- overwritten player2's hand with a rebuild nobody validated.
        install({
            Red = { zone_hand_card(8200, "still_in_hand") }, -- "Armored Revenant"
            Blue = {},
        })
        State.players.player1.hand = { "Great Shield", "Healing Light" }
        State.players.player2.hand = { "Amulet of Vigor" }
        local hand1, hand2 = State.players.player1.hand, State.players.player2.hand

        local dropped = _tts_mock.make_object({
            guid = "dropped",
            getName = function()
                return "Andravon"
            end,
        })
        local name, pk = Bridge.detect_zone_card("zone", dropped)

        assert.is_nil(name)
        assert.is_nil(pk)
        assert.are.same({ "Great Shield", "Healing Light" }, State.players.player1.hand)
        assert.are.same({ "Amulet of Vigor" }, State.players.player2.hand)
        assert.are.equal(hand1, State.players.player1.hand, "player1's hand table was swapped")
        assert.are.equal(hand2, State.players.player2.hand, "player2's hand table was swapped")
    end)

    it("refuses a card the PHYSICAL hand holds but no logical hand lists", function()
        -- The case the recovery existed to rescue, stated as the contract it
        -- now has: refuse it. The card is physically in Red's hand zone and in
        -- CARD_DB, and the drop STILL does not resolve, because the logical
        -- hand is the authority and no drop handler is entitled to overrule it
        -- on a guess.
        --
        -- This is also the exact shape of the measured data-loss finding that
        -- killed the recovery, so it is set up to reproduce it: the recovery
        -- resynced BOTH seats and, on success, committed BOTH rebuilds -- so
        -- player2's {Amulet of Vigor, Great Shield} was struck to empty against
        -- an empty Blue hand zone, while player1's recovery "succeeded". A
        -- player who touched nothing lost two cards. Any restored recovery
        -- fails BOTH assertion groups below.
        install({
            Red = { zone_hand_card(8200, "still_in_hand") },
            Blue = {}, -- Blue's physical zone is empty; its logical hand is not
        })
        State.players.player1.hand = {}
        State.players.player2.hand = { "Amulet of Vigor", "Great Shield" }
        local hand1, hand2 = State.players.player1.hand, State.players.player2.hand

        local dropped = _tts_mock.make_object({
            guid = "dropped",
            getName = function()
                return "Armored Revenant"
            end,
        })
        local name, pk = Bridge.detect_zone_card("zone", dropped)

        assert.is_nil(name, "a speculative hand rebuild has come back")
        assert.is_nil(pk)
        assert.are.same({}, State.players.player1.hand)
        assert.are.same(
            { "Amulet of Vigor", "Great Shield" },
            State.players.player2.hand,
            "the UNINVOLVED seat's hand was rebuilt from its physical zone"
        )
        assert.are.equal(hand1, State.players.player1.hand)
        assert.are.equal(hand2, State.players.player2.hand)
    end)
end)

-- =========================================================================
-- S28 #4 (Wave 2 drift finding) -- the hand table's IDENTITY is load-bearing
--
-- MOVED HERE from spec/s28_papercuts_spec.lua, which built `_G.Player` as a
-- plain Lua TABLE -- the exact fixture shape that let the original gate bug
-- survive its entire life, and which that file's own header lectures against.
-- These now run against `seat_hands` / `userdata_player` above, i.e. a `Player`
-- that is genuinely not a table.
--
-- `Bridge.resync_hand_from_physical` used to end with `player.hand = new_hand`,
-- REPLACING the table. Three places capture the hand table as a LIVE ALIAS into
-- a pending decision's context, and each says so in its own comment:
-- bidding.lua's mulligan context, effects/templates.lua ("Live ALIAS of the
-- hand ... the UI reads it at render time"), and ui.lua's reader ("ctx.hand is
-- a live ALIAS ... so the fallback resolves to the same table"), which PREFERS
-- the alias over a fresh lookup. Swap the table and every one of them is
-- orphaned.
-- =========================================================================

describe("Bridge.resync_hand_from_physical -- the hand table's identity", function()
    local restore_player

    before_each(function()
        State.init()
        restore_player = nil
    end)

    after_each(function()
        if restore_player then
            restore_player()
            restore_player = nil
        end
    end)

    local function install(seats)
        local player, restore = seat_hands(seats)
        restore_player = restore
        _G.Player = player
    end

    it("rewrites the SAME table rather than swapping in a new one", function()
        local alias = State.players.player1.hand
        for i = #alias, 1, -1 do
            alias[i] = nil
        end
        alias[1] = "Stale Card"

        -- CARD_ID_MAP: 3100 = "Great Shield", 9100 = "Healing Light".
        install({ Red = { zone_hand_card(3100, "g1"), zone_hand_card(9100, "g2") } })
        local n = Bridge.resync_hand_from_physical("player1")

        assert.are.equal(2, n)
        -- The alias a raised hand-picker is holding must see the new contents.
        assert.are.equal(
            alias,
            State.players.player1.hand,
            "the hand table was REPLACED, orphaning every ctx.hand alias"
        )
        assert.are.same({ "Great Shield", "Healing Light" }, alias)
    end)

    it("leaves no stale tail when the new hand is shorter", function()
        local alias = State.players.player1.hand
        for i = #alias, 1, -1 do
            alias[i] = nil
        end
        alias[1], alias[2], alias[3] = "A", "B", "C"

        install({ Red = { zone_hand_card(3100, "g1") } })
        Bridge.resync_hand_from_physical("player1")

        assert.are.equal(alias, State.players.player1.hand)
        assert.are.same({ "Great Shield" }, alias)
        assert.is_nil(alias[2], "a shorter rebuild must clear the tail, not leave B/C behind")
    end)

    it("does not throw when the seat has no hand table at all", function()
        -- The in-place rewrite INDEXES `player.hand`, where the replaced
        -- `player.hand = new_hand` assigned over it. Without the nil guard this
        -- is "attempt to get length of a nil value (field 'hand')" -- verified
        -- against the unguarded code before the guard went in.
        State.players.player1.hand = nil

        install({ Red = { zone_hand_card(3100, "g1") } })
        local ok, res = pcall(Bridge.resync_hand_from_physical, "player1")

        assert.is_true(ok, "a seat with no hand table made the in-place rewrite throw: " .. tostring(res))
        assert.are.equal(1, res)
        assert.are.same({ "Great Shield" }, State.players.player1.hand)
    end)
end)

describe("Bridge.discard_hand_card_by_name", function()
    local original_Player, original_getObjectFromGUID

    before_each(function()
        State.init()
        original_Player = _G.Player
        original_getObjectFromGUID = _G.getObjectFromGUID
    end)
    after_each(function()
        _G.Player = original_Player
        _G.getObjectFromGUID = original_getObjectFromGUID
    end)

    it("finds the named card in hand and dispatches move to discard", function()
        -- CardID 8200 → "Armored Revenant" per card_id_map.
        -- CardID 7100 → some other resolvable name. Pick anything; the test
        -- only cares the matching card_name is the one moved.
        local revenant_card = {
            getData = function()
                return { CardID = 8200 }
            end,
            getName = function()
                return ""
            end,
            getNickname = function()
                return ""
            end,
            getGUID = function()
                return "card_revenant"
            end,
        }
        local other_card = {
            getData = function()
                return { CardID = 8200 }
            end,
            getName = function()
                return ""
            end,
            getNickname = function()
                return ""
            end,
            getGUID = function()
                return "card_other"
            end,
        }
        _G.Player = {
            Red = {
                getHandObjects = function()
                    return { other_card, revenant_card }
                end,
            },
        }
        -- Spy on the physical move: stub getObjectFromGUID so we can capture
        -- which guid was moved.
        local moved_guid
        _G.getObjectFromGUID = function(guid)
            moved_guid = guid
            return {
                setPositionSmooth = function() end,
                setRotation = function() end,
            }
        end

        local ok = Bridge.discard_hand_card_by_name("player1", "Armored Revenant")
        assert.is_true(ok)
        -- Must have looked up a hand card by GUID. Either of the two would
        -- satisfy since both resolve to Armored Revenant via CardID 8200;
        -- the implementation may pick the first match.
        assert.is_truthy(moved_guid == "card_other" or moved_guid == "card_revenant")
    end)

    it("returns false when the named card is not in hand", function()
        _G.Player = {
            Red = {
                getHandObjects = function()
                    return {}
                end,
            },
        }
        local called = false
        _G.getObjectFromGUID = function()
            called = true
            return nil
        end

        local ok = Bridge.discard_hand_card_by_name("player1", "Nonexistent Card")
        assert.is_false(ok)
        assert.is_false(called, "should not look up GUIDs when no card matched")
    end)

    it("returns false when Player[color] is missing", function()
        _G.Player = {}
        local ok = Bridge.discard_hand_card_by_name("player1", "Anything")
        assert.is_false(ok)
    end)
end)

-- =========================================================
-- DEPLOYGATE -- the deployment gate the game ACTUALLY runs through.
--
-- game_rules.md:129 -- "Place model FULLY within your deployment zone (6"
-- quarter-circle from your corner)" -- is implemented by bridge.lua's
-- _full_base_in_zone, and the only way in is Bridge.validate_placement
-- (ui.lua:2735, the place-confirm dialog; bridge.lua:4709, place_unit).
--
-- Movement.is_in_deployment_zone LOOKS like that rule and is where the arc
-- specs used to live, but nothing in lua/ calls it outside the harness, so it
-- can be perfectly correct while the gate is broken. It was: on 2026-08-08 two
-- mutations of the reach line in _full_base_in_zone -- restoring the pre-fix
-- 5.30" effective reach, and `return false` so no drop is EVER inside any zone
-- -- each left the whole suite green at 3771/0. This block is what closes that
-- hole; the cases below are chosen to die under both of those mutations.
--
-- Fixtures are derived from Config.BATTLEFIELD_BOUNDS and the SIGN of the
-- corner, never from Config.DEPLOYMENT_CORNERS' magnitudes, so they cannot
-- drift along with the constant under test.
-- =========================================================
describe("Bridge.validate_placement deployment gate [DEPLOYGATE]", function()
    local B = Config.BATTLEFIELD_BOUNDS
    local R = Config.DEPLOYMENT_ZONE_RADIUS -- 6"
    -- FALLBACK_BASE_RADIUS_INCHES -- what _placed_standee_radius returns for a
    -- nil standee, which is the path every case here takes.
    local BASE_R = 0.75
    -- "FULLY within" means the BASE is inside, so the admissible distance for
    -- the model's CENTRE is the arc radius minus the base radius.
    local MAX_CENTRE = Movement.to_tts(R) - BASE_R

    ---The battlefield-tile corner zone `zone_id` deploys from. Only the SIGN of
    ---the Config entry is consulted; both magnitudes come from
    ---BATTLEFIELD_BOUNDS.
    ---@param zone_id integer
    ---@return number x
    ---@return number z
    local function corner_xz(zone_id)
        local c = Config.DEPLOYMENT_CORNERS[zone_id]
        local x = (c[1] > 0) and B.max_x or B.min_x
        local z = (c[3] > 0) and B.max_z or B.min_z
        return x, z
    end

    ---A point `t` from the tile corner, walked along that corner's diagonal
    ---into the board. The inset from BOTH board edges is t/sqrt(2), so for any
    ---t >= 1.07 the full-base-on-the-board half of the rule is already
    ---satisfied and the ARC is the only thing left deciding -- which is what
    ---these fixtures are for.
    ---@param zone_id integer
    ---@param t number distance from the corner
    ---@return table position
    local function along_diagonal(zone_id, t)
        local cx, cz = corner_xz(zone_id)
        local step = t / math.sqrt(2)
        local x = cx + ((cx > 0) and -step or step)
        local z = cz + ((cz > 0) and -step or step)
        return { x, 1, z }
    end

    before_each(function()
        State.init()
        -- Round 1: the arc is the ONLY way in. In round 2+ validate_placement
        -- falls back to the reinforcement rule, which would let a rejected drop
        -- through for an unrelated reason and blunt every assertion here.
        State.round = 1
        State.deployment_zone = { player1 = 1 }
    end)

    it("lets a player deploy into their own corner, from every corner", function()
        for zone_id = 1, 4 do
            State.deployment_zone = { player1 = zone_id }
            assert.are.equal(zone_id, Bridge._zone_id_for("player1"), "precondition: player1 owns zone " .. zone_id)
            local ok, reason = Bridge.validate_placement("player1", along_diagonal(zone_id, 3), nil)
            assert.is_true(
                ok,
                "zone " .. zone_id .. ': a drop 3" inside the arc must be legal, got ' .. tostring(reason)
            )
        end
    end)

    it("refuses a drop in the middle of the board", function()
        local ok, reason = Bridge.validate_placement("player1", { 0, 1, 0 }, nil)
        assert.is_false(ok)
        assert.is_truthy(reason, "a refusal must say why")
    end)

    it("refuses a drop in the enemy's corner", function()
        -- Zone 4 is diagonally opposite zone 1; player1, owning zone 1, must not
        -- be able to deploy there however well inside THAT arc the point sits.
        local ok = Bridge.validate_placement("player1", along_diagonal(4, 3), nil)
        assert.is_false(ok, "player1 deployed into the enemy deployment zone")
    end)

    it("reaches the full 6-inch arc, inset by the base radius, from every corner", function()
        -- Bisect the GATE itself for the furthest centre it will accept along
        -- the diagonal. Distance from the corner grows monotonically with t and
        -- the bounds half is satisfied across the whole search window, so the
        -- accept/reject boundary is a single point.
        for zone_id = 1, 4 do
            State.deployment_zone = { player1 = zone_id }
            local lo, hi = 1.5, 12
            assert.is_true(
                Bridge.validate_placement("player1", along_diagonal(zone_id, lo), nil),
                "zone " .. zone_id .. ": bisection seed must be accepted, or there is no boundary to find"
            )
            assert.is_false(
                Bridge.validate_placement("player1", along_diagonal(zone_id, hi), nil),
                "zone " .. zone_id .. ": bisection ceiling must be rejected"
            )
            for _ = 1, 40 do
                local mid = (lo + hi) / 2
                if Bridge.validate_placement("player1", along_diagonal(zone_id, mid), nil) then
                    lo = mid
                else
                    hi = mid
                end
            end
            assert.is_true(
                math.abs(lo - MAX_CENTRE) < 0.01,
                string.format(
                    'zone %d: the gate accepts centres up to %.2f" from the tile corner, expected %.2f"'
                        .. ' (%.2f" arc less the %.2f" base)',
                    zone_id,
                    lo,
                    MAX_CENTRE,
                    R,
                    BASE_R
                )
            )
        end
    end)

    it("accepts a centre just inside the base-inset arc and refuses one just outside", function()
        local inside = Bridge.validate_placement("player1", along_diagonal(1, MAX_CENTRE - 0.05), nil)
        assert.is_true(inside, 'a centre 0.05" inside the legal reach must be accepted')
        local outside = Bridge.validate_placement("player1", along_diagonal(1, MAX_CENTRE + 0.3), nil)
        assert.is_false(outside, 'a centre 0.30" past the legal reach must be refused')
    end)

    it("refuses a centre inside the arc whose base overhangs the board edge", function()
        -- The other half of "FULLY within": 2" along the x edge is deep inside
        -- the arc, but a centre only 0.5" from the z edge leaves 0.25" of the
        -- base hanging off the tile.
        local cx, cz = corner_xz(1)
        local x = cx + ((cx > 0) and -2 or 2)
        local z = cz + ((cz > 0) and -0.5 or 0.5)
        local ok = Bridge.validate_placement("player1", { x, 1, z }, nil)
        assert.is_false(ok, "a base hanging off the battlefield is not fully within the zone")
    end)
end)

describe("Bridge placement clamps", function()
    -- These helpers nudge a placement/move within a 0.5" tolerance so
    -- small-overshoot drops don't get rejected. Matches the pattern of
    -- Movement.clamp_to_speed for the speed-circle edge case.

    local corner_pos = Config.DEPLOYMENT_CORNERS[1] -- (+15, 0.95, +15), the battlefield tile's corner
    local BASE_R = 0.75 -- FALLBACK_BASE_RADIUS_INCHES when no standee is supplied
    local ARC_R = Config.DEPLOYMENT_ZONE_RADIUS -- 6"

    before_each(function()
        State.init()
        State.deployment_zone = { player1 = 1, player2 = 4 }
    end)

    describe("clamp_to_deployment_zone", function()
        it("passes through a position already inside the zone unchanged", function()
            local inside = { corner_pos[1] - 2, 1, corner_pos[3] - 2 }
            local out, clamped = Bridge.clamp_to_deployment_zone("player1", inside, nil)
            assert.is_false(clamped)
            assert.are.equal(inside[1], out[1])
            assert.are.equal(inside[3], out[3])
        end)

        it("projects a small arc-overshoot back onto the zone edge", function()
            -- Put center at arc_radius - base_radius + 0.3 from corner → overshoot 0.3 (within tolerance)
            local dx, dz = 3, 3
            local len = math.sqrt(dx * dx + dz * dz)
            local target_dist = ARC_R - BASE_R + 0.3
            local cx, cz = corner_pos[1], corner_pos[3]
            local pos = { cx - dx / len * target_dist, 1, cz - dz / len * target_dist }
            local out, clamped = Bridge.clamp_to_deployment_zone("player1", pos, nil)
            assert.is_true(clamped)
            local ndx, ndz = cx - out[1], cz - out[3]
            local new_dist = math.sqrt(ndx * ndx + ndz * ndz)
            assert.is_true(math.abs(new_dist - (ARC_R - BASE_R)) < 0.01)
        end)

        it("rejects an overshoot larger than the tolerance", function()
            local dx, dz = 3, 3
            local len = math.sqrt(dx * dx + dz * dz)
            local target_dist = ARC_R - BASE_R + 1.5 -- 1.5" overshoot > 0.5 tolerance
            local cx, cz = corner_pos[1], corner_pos[3]
            local pos = { cx - dx / len * target_dist, 1, cz - dz / len * target_dist }
            local out, clamped = Bridge.clamp_to_deployment_zone("player1", pos, nil)
            assert.is_nil(out)
            assert.is_false(clamped)
        end)

        it("clamps a base that pokes past the battlefield edge", function()
            -- z bound is +15; max center.z = 15 - BASE_R = 14.25. Use 14.55 → 0.3 overshoot.
            local pos = { corner_pos[1] - 2, 1, 14.55 }
            local out, clamped = Bridge.clamp_to_deployment_zone("player1", pos, nil)
            assert.is_true(clamped)
            assert.is_true(out[3] <= 15 - BASE_R + 0.001)
        end)
    end)

    describe("clamp_to_no_overlap", function()
        before_each(function()
            State.units = {
                other = {
                    guid = "other001",
                    position = { 0, 1, 0 },
                    owner = "player1",
                    stats = { hp = 1 },
                },
            }
        end)

        it("passes through a non-overlapping position unchanged", function()
            local pos = { 5, 1, 0 }
            local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
            assert.is_false(clamped)
            assert.are.equal(5, out[1])
        end)

        it("nudges away from a small overlap along the center vector", function()
            -- Overlap by 0.3" → within tolerance. After clamp, center_dist ≈ 2×BASE_R.
            local needed = BASE_R + BASE_R -- 1.5
            local pos = { needed - 0.3, 1, 0 } -- center_dist 1.2 → overlap 0.3
            local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
            assert.is_true(clamped)
            local new_dist = math.sqrt(out[1] * out[1] + out[3] * out[3])
            assert.is_true(math.abs(new_dist - needed) < 0.01)
        end)

        it("rejects overlap larger than the tolerance", function()
            local pos = { 0.1, 1, 0 } -- huge overlap
            local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
            assert.is_nil(out)
            assert.is_false(clamped)
        end)

        it("handles center-on-center drop deterministically", function()
            -- Exactly on top of another unit → overshoot = 2×BASE_R which is > tolerance.
            local pos = { 0, 1, 0 }
            local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
            assert.is_nil(out)
            assert.is_false(clamped)
        end)

        -- Phase 2H-29: husks participate in the no-overlap clamp the same
        -- way units do. Without this the player could drop a unit on top
        -- of a husk; the move would be rejected by validate_move's
        -- has_clear_charge_path, but only AFTER the standee tipped over
        -- against the husk in physics. Treating husks as first-class
        -- obstacles for the clamp lets small-overshoot drops nudge to
        -- rim-to-rim cleanly, and forces deep-overlap drops to reject
        -- before physics can settle awkwardly.
        describe("husks", function()
            -- Physical husk standee radius (read from TTS bounds via
            -- Bridge.get_base_radius in production). The Placement.HUSK_BASE_RADIUS
            -- constant of 0.4" is a logical placement-time value, NOT the
            -- physical base — see "uses TTS-bounds-derived radius" spec below.
            local HUSK_R = 0.75

            before_each(function()
                State.husks = {
                    h1 = { guid = "husk_guid_1", position = { 5, 1, 0 } },
                }
                -- Pre-seed the radius cache so the test doesn't need to
                -- mock getObjectFromGUID for every husk lookup.
                Bridge._base_radius_cache = { husk_guid_1 = HUSK_R }
            end)

            after_each(function()
                Bridge._base_radius_cache = {}
            end)

            it("nudges a unit away from a small husk overlap rim-to-rim", function()
                -- needed center-to-center = unit_r + husk_r = 0.75 + 0.4 = 1.15
                -- pos at center_dist 0.85 (= overlap 0.3, within 0.5 tolerance)
                local needed = 0.75 + HUSK_R
                local pos = { 5 - (needed - 0.3), 1, 0 }
                local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
                assert.is_true(clamped, "expected small husk overlap to clamp")
                assert.is_not_nil(out)
                local dx = out[1] - 5
                local dz = out[3] - 0
                local new_dist = math.sqrt(dx * dx + dz * dz)
                assert.is_true(
                    math.abs(new_dist - needed) < 0.01,
                    "expected center-dist " .. needed .. ", got " .. new_dist
                )
            end)

            it("rejects when dropped on top of a husk", function()
                local pos = { 5, 1, 0 } -- exact husk center
                local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
                assert.is_nil(out, "expected drop on husk to reject")
                assert.is_false(clamped)
            end)

            it("rejects deep overlap with a husk beyond clamp tolerance", function()
                local pos = { 5.1, 1, 0 } -- 0.1 from husk center → overlap 1.05 > 0.5
                local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
                assert.is_nil(out)
                assert.is_false(clamped)
            end)

            it("passes through a position cleanly outside any husk", function()
                local pos = { 8, 1, 0 } -- 3" from husk → no overlap
                local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
                assert.is_false(clamped)
                assert.are.equal(8, out[1])
            end)

            -- The Placement.HUSK_BASE_RADIUS = 0.4" constant is a logical
            -- placement-time value (used for keep-out polygons and contested
            -- halos). The actual physical husk standee base in TTS is
            -- larger — typically 0.75" like any other standee. The clamp
            -- must use the real bounds-derived radius via
            -- Bridge.get_base_radius so the rim-to-rim nudge matches what
            -- the player sees on the table.
            it("uses TTS-bounds-derived radius for husks with a GUID, not the 0.4 constant", function()
                local orig_get = getObjectFromGUID
                Bridge._base_radius_cache = {}
                State.husks = {
                    h_real = { guid = "husk_real_001", position = { 5, 1, 0 } },
                }
                _G.getObjectFromGUID = function(guid)
                    if guid == "husk_real_001" then
                        return {
                            getGUID = function()
                                return "husk_real_001"
                            end,
                            getBoundsNormalized = function()
                                -- 1.5" diameter standee → radius 0.75
                                return { size = { x = 1.5, y = 0.1, z = 1.5 } }
                            end,
                        }
                    end
                    return orig_get(guid)
                end

                -- Center-to-center 1.2" with bounds-radius 0.75 + unit 0.75 = 1.5 needed
                -- → overlap 0.3 (within 0.5 tolerance). Should clamp to 1.5.
                -- Under the OLD 0.4 constant, needed was 1.15 — 1.2 wouldn't even be flagged.
                local pos = { 5 - 1.2, 1, 0 }
                local out, clamped = Bridge.clamp_to_no_overlap(pos, nil)
                assert.is_true(clamped, "expected clamp to recognise larger husk base")
                assert.is_not_nil(out)
                local dx = out[1] - 5
                local new_dist = math.abs(dx)
                assert.is_true(
                    math.abs(new_dist - 1.5) < 0.01,
                    "expected center-dist 1.5 (rim-to-rim with 0.75 husk), got " .. new_dist
                )

                _G.getObjectFromGUID = orig_get
                Bridge._base_radius_cache = {}
            end)
        end)
    end)
end)

describe("Bridge.deploy_unit GUID persistence", function()
    before_each(function()
        State.init()
        State.current_phase = "deploy"
        State.round = 1
        -- The slot allocator's memory is a Bridge global, and nothing else
        -- resets it: State.init() does not touch it, so it survives from one
        -- `it` to the next WITHIN this file and a row left saturated by an
        -- earlier example silently changes what a later one allocates.
        -- (It does NOT leak across spec FILES -- busted insulates each file
        -- and resets package.loaded, so Bridge is rebuilt per file. Verified
        -- with a two-file probe; the hook is for within-file isolation only.)
        Bridge._deployed_card_slots = {}
    end)

    after_each(function()
        Bridge._deployed_card_slots = {}
    end)

    it("stores the physical card's GUID on the deployed unit", function()
        -- Minimal fake CARD_DB entry so deploy_unit accepts the card.
        CARD_DB = CARD_DB or {}
        CARD_DB["Phys Guid Test Unit"] = {
            card_type = "unit",
            echo_cost = 0,
            stats = { health = 5 },
            skills = {},
        }
        State.players.player1.echo = 0
        table.insert(State.players.player1.hand, "Phys Guid Test Unit")

        -- Override getGUID with a closure because the engine calls it via
        -- dot syntax (`obj.getGUID()`) and the default mock stub expects `self`.
        local card_obj = _tts_mock.make_object({
            guid = "physical-deadbeef",
            getGUID = function()
                return "physical-deadbeef"
            end,
        })
        local result = Bridge.deploy_unit("player1", "Phys Guid Test Unit", { 0, 1, 0 }, card_obj)

        assert.is_true(result.valid)
        local unit = State.units[result.unit_id]
        assert.is_not_nil(unit)
        assert.equals("physical-deadbeef", unit.guid)
    end)

    it("falls back to placeholder GUID when card_obj is nil", function()
        CARD_DB["Phys Guid Test Unit"] = CARD_DB["Phys Guid Test Unit"]
            or { card_type = "unit", echo_cost = 0, stats = { health = 5 }, skills = {} }
        State.players.player1.echo = 0
        table.insert(State.players.player1.hand, "Phys Guid Test Unit")

        local result = Bridge.deploy_unit("player1", "Phys Guid Test Unit", { 0, 1, 0 }, nil)

        assert.is_true(result.valid)
        local unit = State.units[result.unit_id]
        assert.equals("string", type(unit.guid))
        assert.matches("^guid_", unit.guid)
    end)

    -- ---------------------------------------------------------------
    -- The card half. Bridge.deploy_unit has NO production callers --
    -- phases.lua drives stage_unit + place_unit, and bridge.lua says so out
    -- loud -- but a guard that is dead today is a bug waiting for the day it
    -- goes live, and this function carries two of them: a hardcoded
    -- { 0, 0, 0 } rotation that lands Red's card upside-down among a row of
    -- cards at y = 180, and an `or { x = 0, y = 1.05, z = 0 }` fallback that
    -- drops the card in the middle of the battlefield the moment the row
    -- saturates and the allocator returns nil.
    -- ---------------------------------------------------------------

    ---A card that records its position and rotation writes.
    local function make_tracked_card(guid)
        local moves = {}
        local card = _tts_mock.make_object({
            guid = guid,
            getGUID = function()
                return guid
            end,
            setPosition = function(p)
                table.insert(moves, { pos = p })
            end,
            setPositionSmooth = function(p)
                table.insert(moves, { pos = p })
            end,
            setRotation = function(r)
                table.insert(moves, { rot = r })
            end,
        })
        card._moves = moves
        return card
    end

    local function stage_deploy_card()
        CARD_DB["Phys Guid Test Unit"] = CARD_DB["Phys Guid Test Unit"]
            or { card_type = "unit", echo_cost = 0, stats = { health = 5 }, skills = {} }
        State.players.player1.echo = 0
        table.insert(State.players.player1.hand, "Phys Guid Test Unit")
    end

    ---Where a tracked card came to rest, whatever the write kind.
    local function last_pos(card)
        for i = #card._moves, 1, -1 do
            if card._moves[i].pos then
                return card._moves[i].pos
            end
        end
        return nil
    end

    it("turns the deployed card to the owner's seat rotation, not a hardcoded zero", function()
        Bridge._deployed_card_slots = {}
        stage_deploy_card()
        local card = make_tracked_card("rot-deadbeef")

        local result = Bridge.deploy_unit("player1", "Phys Guid Test Unit", { 0, 1, 0 }, card)

        assert.is_true(result.valid)
        local rot
        for i = #card._moves, 1, -1 do
            if card._moves[i].rot then
                rot = card._moves[i].rot
                break
            end
        end
        assert.is_table(rot, "the card was never rotated at all")
        assert.are.equal(180, rot.y, "Red's row reads from the south seat; y = 0 is upside-down")
    end)

    it("leaves the card alone rather than dropping it at the table origin when the row is full", function()
        Bridge._deployed_card_slots = { player1 = {} }
        for slot = 0, 11 do
            Bridge._deployed_card_slots.player1[slot] = true
        end
        stage_deploy_card()
        local card = make_tracked_card("full-deadbeef")

        local result = Bridge.deploy_unit("player1", "Phys Guid Test Unit", { 0, 1, 0 }, card)

        assert.is_true(result.valid)
        assert.are.equal(0, #card._moves, "a saturated row must not fling the card onto the battlefield")
    end)

    it("binds the parked card as card_guid AND books the slot, so the next deploy takes the NEXT one", function()
        -- One guard in two halves, and either half alone reads out here as
        -- "the second card parked on top of the first" -- which is the merged
        -- Deck that strands both card_guids for the rest of the game.
        --
        -- Bridge._deployed_card_slots is pruned against unit.card_guid and
        -- nothing else: a slot stays booked only while a LIVE unit of that
        -- seat owns the card that went there. So booking the slot without
        -- binding card_guid drops the entry on the very next allocation, and
        -- binding card_guid without booking the slot never makes the entry at
        -- all. Both are asserted, because both are individually deletable and
        -- the position assertion alone cannot say which one went.
        --
        -- This function has no production callers today. That is the reason to
        -- pin it, not a reason to skip it: it has already shipped two guards
        -- that were dead only because nothing called them.
        Bridge._deployed_card_slots = {}
        _G.getAllObjects = function()
            return {}
        end

        stage_deploy_card()
        local first = make_tracked_card("row-guid-a")
        local r1 = Bridge.deploy_unit("player1", "Phys Guid Test Unit", { 0, 1, 0 }, first)
        assert.is_true(r1.valid)
        assert.are.equal(
            "row-guid-a",
            State.units[r1.unit_id].card_guid,
            "the physical card's GUID was never bound as card_guid, so the ledger cannot hold its slot"
        )
        assert.are.equal(
            "row-guid-a",
            (Bridge._deployed_card_slots.player1 or {})[0],
            "slot 0 was handed out and never booked against the card that took it"
        )

        stage_deploy_card()
        local second = make_tracked_card("row-guid-b")
        local r2 = Bridge.deploy_unit("player1", "Phys Guid Test Unit", { 0, 1, 0 }, second)
        assert.is_true(r2.valid)

        assert.are.equal(-14, last_pos(first).x)
        assert.are.equal(-11.5, last_pos(second).x, "the second deploy parked on top of the first")
    end)

    -- =========================================================
    -- Movement-range circle radius (reflects action mode)
    -- =========================================================
    describe("movement range circle", function()
        local vector_spy
        local original_set_vector_lines

        before_each(function()
            original_set_vector_lines = Global.setVectorLines
            vector_spy = spy.new(function() end)
            Global.setVectorLines = vector_spy -- luacheck: ignore 122
            State.units["u1"] = {
                guid = "u1_guid",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 6 },
            }
            Phases._action_mode = nil
        end)

        after_each(function()
            Global.setVectorLines = original_set_vector_lines -- luacheck: ignore 122
            Phases._action_mode = nil
            State.units = {}
            Bridge._movement_range = nil
        end)

        -- Circles emit 49 points (48 steps + closing). Other overlays have
        -- far fewer (rectangle: 5, deployment arc: ~17).
        local function find_circle(lines)
            for _, line in ipairs(lines) do
                if line.points and #line.points == 49 then
                    return line
                end
            end
            return nil
        end

        it("radius equals SPD in normal mode", function()
            Bridge.show_movement_range("u1")
            local lines = vector_spy.calls[#vector_spy.calls].vals[1]
            local circle = find_circle(lines)
            assert.is_truthy(circle, "circle should be rendered")
            -- Point at angle 0 sits at (cx+radius, y, cz). u1 is at (0,_,0).
            local p0 = circle.points[1]
            assert.are.equal(6, p0[1])
            assert.are.equal(0, p0[3])
        end)

        it("radius equals 2x SPD when charge mode is active", function()
            Phases._action_mode = "charge"
            Bridge.show_movement_range("u1")
            local lines = vector_spy.calls[#vector_spy.calls].vals[1]
            local circle = find_circle(lines)
            assert.is_truthy(circle, "circle should be rendered")
            local p0 = circle.points[1]
            assert.are.equal(12, p0[1])
            assert.are.equal(0, p0[3])
        end)

        -- =========================================================
        -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 3): a
        -- granted move with a max_inches cap (Relentless Surge: "moves up
        -- to 3 inches", regardless of the unit's own SPD) used to still
        -- paint the unit's FULL SPD circle here -- Bridge.show_movement_
        -- range(uid) took no cap argument at all. A fast unit (SPD well
        -- above the grant's cap) painted a misleadingly large,
        -- legal-looking circle; dropping the standee anywhere inside it
        -- silently snapped back to the real 3" cap with only a chat line.
        -- =========================================================
        it(
            "radius is capped to max_inches when it is smaller than SPD (fix round 1, finding 3 -- "
                .. "Relentless Surge on a fast unit)",
            function()
                -- u1 has SPD 6 (see before_each); a 3" grant cap must win.
                Bridge.show_movement_range("u1", 3)
                local lines = vector_spy.calls[#vector_spy.calls].vals[1]
                local circle = find_circle(lines)
                assert.is_truthy(circle, "circle should be rendered")
                local p0 = circle.points[1]
                assert.are.equal(3, p0[1])
                assert.are.equal(0, p0[3])
            end
        )

        it(
            "radius stays at SPD when max_inches is LARGER than SPD (the grant cap never expands "
                .. "reach past a slower unit's own SPD, matching Movement.validate_move's own SPD check)",
            function()
                -- u1 has SPD 6; a 10" grant cap must not paint a 10" circle.
                Bridge.show_movement_range("u1", 10)
                local lines = vector_spy.calls[#vector_spy.calls].vals[1]
                local circle = find_circle(lines)
                assert.is_truthy(circle, "circle should be rendered")
                local p0 = circle.points[1]
                assert.are.equal(6, p0[1])
                assert.are.equal(0, p0[3])
            end
        )

        it("omitting max_inches (single-argument call) preserves the exact pre-fix SPD-circle radius", function()
            Bridge.show_movement_range("u1")
            local lines = vector_spy.calls[#vector_spy.calls].vals[1]
            local circle = find_circle(lines)
            assert.is_truthy(circle, "circle should be rendered")
            local p0 = circle.points[1]
            assert.are.equal(6, p0[1])
            assert.are.equal(0, p0[3])
        end)
    end)
end)

---A mock Miniature Pool bag (Config.GUIDS.miniature_pool = "9cd3b2"; live:
---a Bag nicknamed "Miniature Pool" holding 132 minis whose Nicknames are the
---card name plus, for 107 of them, a " 1"/" 2"/" 3" suffix).
---
---`defer = true` models the REAL TTS contract: takeObject returns a
---placeholder immediately and fires `callback_function` LATER. A spec can
---then prove nothing is read off the synchronous return value.
---@param opts table|nil
---  contents            array of { guid=, name= } minis in the bag
---  defer               park callback_function until observed.settle() runs
---  callback_nil        fire callback_function with nil (TTS can do this)
---  take_returns_nil    takeObject returns nil
---  getObjects_faults   getObjects() raises
---  takeObject_faults   takeObject() raises
---@return table pool, table observed  observed = { takes, model, settle }
local function make_mock_pool(opts)
    opts = opts or {}
    local contents = opts.contents or {}
    local observed = {
        takes = {},
        model = { gm_notes = nil, position = nil, rotation = nil, lock_calls = {} },
    }
    local parked = {}
    local pool = _tts_mock.make_object({
        type = "Bag",
        guid = opts.guid or "9cd3b2",
        getName = function()
            return "Miniature Pool"
        end,
        getObjects = function()
            if opts.getObjects_faults then
                error("bag contents unreadable -- stale wrapper")
            end
            local out = {}
            for i, entry in ipairs(contents) do
                table.insert(out, {
                    index = i - 1,
                    guid = entry.guid,
                    -- Bag.getObjects() reports the SAVE-format name in
                    -- `name` and the user-facing nickname in `nickname`.
                    name = "Custom_Model",
                    nickname = entry.name,
                })
            end
            return out
        end,
    })
    pool.takeObject = function(params)
        if opts.takeObject_faults then
            error("takeObject faulted -- pool is a stale wrapper")
        end
        table.insert(observed.takes, params)
        local taken_guid, taken_name
        for _, entry in ipairs(contents) do
            if entry.guid == params.guid then
                taken_guid, taken_name = entry.guid, entry.name
            end
        end
        local model = _tts_mock.make_object({
            type = "Generic",
            guid = taken_guid or "unknown",
            getGUID = function()
                return taken_guid or "unknown"
            end,
            getName = function()
                return taken_name or ""
            end,
            getGMNotes = function()
                return observed.model.gm_notes or ""
            end,
            setGMNotes = function(notes)
                observed.model.gm_notes = notes
            end,
            setLock = function(v)
                table.insert(observed.model.lock_calls, v)
            end,
            setPosition = function(p)
                observed.model.position = p
            end,
            setRotation = function(r)
                observed.model.rotation = r
            end,
        })
        observed.model.obj = model
        local function fire()
            if params.callback_function then
                -- NOT `opts.callback_nil and nil or model`: in Lua that
                -- always yields `model`, so the fault case would silently
                -- test the happy path.
                local handed_back = model
                if opts.callback_nil then
                    handed_back = nil
                end
                params.callback_function(handed_back)
            end
        end
        if opts.defer then
            table.insert(parked, fire)
        else
            fire()
        end
        if opts.take_returns_nil then
            return nil
        end
        return model
    end
    observed.settle = function()
        local queued = parked
        parked = {}
        for _, fire in ipairs(queued) do
            fire()
        end
        return #queued
    end
    observed.pending = function()
        return #parked
    end
    return pool, observed
end

-- =============================================================
-- Bridge.claim_standee_for_card
--
-- The physical half of the summon path (Necromancy / Call Spellbound /
-- Spells._deploy_unit). Nothing is spawned: Bridge.return_standee_to_origin
-- deliberately parks a defeated unit's model back at its unpack grid slot
-- instead of bagging it, so a unit raised out of the discard already has an
-- idle standee on the table. This primitive finds it and claims it, and --
-- like Bridge.take_deck_card_to_hand -- must NEVER throw and must fire its
-- callback exactly once, because it is reachable from inside a decision
-- callback running under a continuations drain.
-- =============================================================

describe("Bridge.claim_standee_for_card", function()
    local original_getAllObjects
    local original_getObjectFromGUID
    local saved_flight_s

    ---@param opts table|nil
    ---  name, guid, type, gm_notes, held_by_color, position_faults,
    ---  at (where the model currently STANDS -- what getPosition reports;
    ---  distinct from observed.position, which records where the claim
    ---  MOVED it to), at_faults (getPosition raises).
    ---@return table obj, table observed  observed = { position, rotation, lock_calls }
    local function make_mock_standee(opts)
        opts = opts or {}
        local name = opts.name or "Citadel Crossbowman"
        local guid = opts.guid or "standee01"
        local observed = { position = nil, rotation = nil, lock_calls = {} }
        local obj = _tts_mock.make_object({
            type = opts.type or "Custom_Model",
            guid = guid,
            held_by_color = opts.held_by_color,
            getGUID = function()
                return guid
            end,
            getName = function()
                return name
            end,
            getGMNotes = function()
                return opts.gm_notes or ""
            end,
            getPosition = function()
                if opts.at_faults then
                    error("stale standee wrapper -- getPosition on a destroyed object")
                end
                return opts.at or { x = 0, y = 0, z = 0 }
            end,
            setLock = function(v)
                table.insert(observed.lock_calls, v)
            end,
            setPosition = function(p)
                if opts.position_faults then
                    error("stale standee wrapper -- object destroyed")
                end
                observed.position = p
            end,
            setRotation = function(r)
                observed.rotation = r
            end,
        })
        return obj, observed
    end

    ---A wrapper for an object TTS already destroyed: touching ANY field --
    ---even a plain `.type` read -- faults. Same technique the _resolve_deck
    ---zone-scan specs use for the identical class of fault.
    local function make_stale_wrapper()
        return setmetatable({}, {
            __index = function(_, key)
                error("cannot access field " .. tostring(key) .. " -- object destroyed", 2)
            end,
        })
    end

    local function scan_returns(objs)
        _G.getAllObjects = function()
            return objs
        end
    end

    ---Make Config.GUIDS.miniature_pool resolve to `pool`; every other GUID
    ---keeps the default mock behaviour.
    local function pool_returns(pool)
        _G.getObjectFromGUID = function(guid)
            if guid == Config.GUIDS.miniature_pool then
                return pool
            end
            return original_getObjectFromGUID(guid)
        end
    end

    before_each(function()
        State.init()
        Events.reset()
        original_getAllObjects = _G.getAllObjects
        original_getObjectFromGUID = _G.getObjectFromGUID
        -- In-flight tray reservations outlive a takeObject that never calls
        -- back (documented, bounded leak); clear them so slot numbering does
        -- not depend on which tests ran before this one.
        Bridge._pool_pending_slots = {}
        -- S98: these examples pin the claim's scan / rank / bind / record contract
        -- on mock standees that getObjectFromGUID cannot re-fetch, so the S98 claim
        -- FLIGHT (s98_glide_duration_spec) is switched off: the claim teleports
        -- as it did before, which is exactly what STANDEE_CLAIM_FLIGHT_S = 0 means.
        saved_flight_s = Bridge.STANDEE_CLAIM_FLIGHT_S
        Bridge.STANDEE_CLAIM_FLIGHT_S = 0
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
        _G.getObjectFromGUID = original_getObjectFromGUID
        Bridge.STANDEE_CLAIM_FLIGHT_S = saved_flight_s
    end)

    -- ---------------------------------------------------------
    -- Happy path
    -- ---------------------------------------------------------

    it("claims an idle standee, moves it to the position, and reports GUID + name exactly once", function()
        local standee, observed = make_mock_standee({ guid = "cc01" })
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 4, 1.1, -6 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("cc01", cb.calls[1].vals[2])
        assert.are.equal("Citadel Crossbowman", cb.calls[1].vals[3])
        assert.are.same({ x = 4, y = 1.1, z = -6 }, observed.position)
    end)

    it("unlocks the standee so the player can drag it like any other deployed model", function()
        local standee, observed = make_mock_standee({})
        scan_returns({ standee })

        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 })

        assert.are.same({ false }, observed.lock_calls)
    end)

    it("faces the standee the way its owner's camera looks (player1 y=0, player2 y=180)", function()
        local p1_standee, p1_observed = make_mock_standee({ guid = "p1s" })
        scan_returns({ p1_standee })
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 })
        assert.are.equal(0, p1_observed.rotation[2])

        local p2_standee, p2_observed = make_mock_standee({ guid = "p2s" })
        scan_returns({ p2_standee })
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player2", { 0, 1.1, 0 })
        assert.are.equal(180, p2_observed.rotation[2])
    end)

    it("accepts a keyed {x=,y=,z=} position as well as an array one", function()
        local standee, observed = make_mock_standee({})
        scan_returns({ standee })

        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { x = -3, y = 2, z = 7 })

        assert.are.same({ x = -3, y = 2, z = 7 }, observed.position)
    end)

    it("defaults the drop height to STANDEE_CLAIM_DEFAULT_Y when the position carries no y", function()
        local standee, observed = make_mock_standee({})
        scan_returns({ standee })

        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { x = 1, z = 2 })

        assert.are.equal(Bridge.STANDEE_CLAIM_DEFAULT_Y, observed.position.y)
    end)

    -- ---------------------------------------------------------
    -- Name matching (TTS duplicate suffix + mod-side typo aliases)
    -- ---------------------------------------------------------

    it("matches through TTS's ' <digits>' duplicate suffix", function()
        local standee = make_mock_standee({ name = "Citadel Crossbowman 3", guid = "cc03" })
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("cc03", cb.calls[1].vals[2])
        -- The FULL standee name comes back so the caller can rename the
        -- physical card to match, exactly as Bridge.place_unit does.
        assert.are.equal("Citadel Crossbowman 3", cb.calls[1].vals[3])
    end)

    it("matches a mod-side misspelled standee Nickname via STANDEE_NAME_ALIASES", function()
        -- The mod ships this standee as "Efigy of Chaos"; CARD_DB says
        -- "Effigy of Chaos". Without the alias the summon would find no
        -- model even though one is sitting idle in the tray.
        local standee = make_mock_standee({ name = "Efigy of Chaos 1", guid = "efc01" })
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Effigy of Chaos", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("efc01", cb.calls[1].vals[2])
    end)

    -- ---------------------------------------------------------
    -- Duplicate rule: never steal a living unit's model
    -- ---------------------------------------------------------

    it("does NOT claim a standee bound to a live unit -- it takes the idle duplicate instead", function()
        local alive, alive_observed = make_mock_standee({ name = "Citadel Crossbowman 1", guid = "alive01" })
        local idle = make_mock_standee({ name = "Citadel Crossbowman 2", guid = "idle02" })
        State.units.u_alive = {
            guid = "alive01",
            card_name = "Citadel Crossbowman",
            owner = "player1",
            position = { 0, 1, 0 },
            health = 5,
        }
        scan_returns({ alive, idle })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 5, 1.1, 5 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("idle02", cb.calls[1].vals[2])
        -- The living unit's model must not have been touched at all.
        assert.is_nil(alive_observed.position)
    end)

    it(
        "fails cleanly (exactly once) when every standee of that name is bound to a live unit -- "
            .. "both copies of the card are on the table",
        function()
            local first, first_observed = make_mock_standee({ name = "Citadel Crossbowman 1", guid = "alive01" })
            local second, second_observed = make_mock_standee({ name = "Citadel Crossbowman 2", guid = "alive02" })
            State.units.u_a = { guid = "alive01", card_name = "Citadel Crossbowman", owner = "player1" }
            State.units.u_b = { guid = "alive02", card_name = "Citadel Crossbowman", owner = "player2" }
            scan_returns({ first, second })

            local cb = spy.new(function() end)
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 5, 1.1, 5 }, cb)

            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
            assert.is_nil(cb.calls[1].vals[2])
            assert.are.equal("no idle standee found for 'Citadel Crossbowman'", cb.calls[1].vals[3])
            assert.is_nil(first_observed.position)
            assert.is_nil(second_observed.position)
        end
    )

    it("does not claim a standee bound to a husk", function()
        local standee, observed = make_mock_standee({ guid = "husk_model" })
        State.husks = { h1 = { guid = "husk_model", position = { 0, 1, 0 } } }
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.is_nil(observed.position)
    end)

    -- ---------------------------------------------------------
    -- Type filter: the unit's CARD carries the standee's name too
    -- ---------------------------------------------------------

    it(
        "never claims a Card that shares the standee's name -- Bridge.place_unit renames the physical "
            .. "unit card to the standee's full name, so a name-only scan would bind unit.guid to a card",
        function()
            local card, card_observed = make_mock_standee({
                type = "Card",
                name = "Citadel Crossbowman 1",
                guid = "card01",
            })
            scan_returns({ card })

            local cb = spy.new(function() end)
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1])
            assert.are.equal("no idle standee found for 'Citadel Crossbowman'", cb.calls[1].vals[3])
            assert.is_nil(card_observed.position)
        end
    )

    it("accepts a Figurine as well as a Custom_Model", function()
        local standee = make_mock_standee({ type = "Figurine", guid = "fig01" })
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("fig01", cb.calls[1].vals[2])
    end)

    -- ---------------------------------------------------------
    -- Generic: the runtime type EVERY standee in this mod reports
    --
    -- Measured live 2026-08-08 on a game driven Setup.start_standard ->
    -- two seekers -> confirm_seeker_selection -> unpack: 27 models on the
    -- table, and the whole-table type census was
    --   Bag=29 Block=4 Board=10 Card=22 Deck=4 Dice=6 Generic=83
    --   Infinite=2 Scripting=5 Tile=19   -- Custom_Model=0.
    -- The save JSON's `"Name": "Custom_Model"` is the SAVE-FORMAT name, a
    -- different thing from `obj.type` at runtime; reading it is what made
    -- the earlier analysis conclude the models were Custom_Model. So the
    -- { Custom_Model, Figurine } filter rejected every standee in the game
    -- and no claim could ever succeed -- the reason the standee layer has
    -- never worked.
    -- ---------------------------------------------------------

    it("claims a Generic standee -- the runtime type every model in this mod actually reports", function()
        local standee, observed = make_mock_standee({
            type = "Generic",
            name = "Twinblades Skirmisher 1",
            guid = "tbs01",
            gm_notes = "origin:16.500,1.100,-17.000",
            at = { x = 16.5, y = 1.1, z = -17 },
        })
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Twinblades Skirmisher", "player1", { 4, 1.1, -6 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("tbs01", cb.calls[1].vals[2])
        assert.are.same({ x = 4, y = 1.1, z = -6 }, observed.position)
    end)

    -- ---------------------------------------------------------
    -- ...but Generic is NOT a free pass. Husks and deploy-zone markers are
    -- Generic too, and binding unit.guid to a board prop is worse than the
    -- bug above. Both of the next two ask for the name COLLISION on
    -- purpose: it is only an accident of content that no card is called
    -- "Husk" today, so a spec that relies on the name not matching would be
    -- proving nothing about the guard. The deny-list is what rejects them.
    -- ---------------------------------------------------------

    it("never claims a Generic husk, even when the requested card name collides with it", function()
        -- The mod ships 8 husks, all nicknamed exactly "Husk" (save JSON),
        -- all Generic at runtime.
        local husk, husk_observed = make_mock_standee({ type = "Generic", name = "Husk", guid = "husk01" })
        scan_returns({ husk })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Husk", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.is_nil(husk_observed.position)
    end)

    it("never claims a Generic deploy-zone marker, even when the requested card name collides", function()
        -- Live sample: `Blue Deploy Zone@-159,3`, Generic. The save ships
        -- four: Red/Blue/Pink/White Deploy Zone.
        local zone, zone_observed = make_mock_standee({
            type = "Generic",
            name = "Blue Deploy Zone",
            guid = "zone01",
        })
        scan_returns({ zone })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Blue Deploy Zone", "player2", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.is_nil(zone_observed.position)
    end)

    it("picks the real standee out of a table of Generic props (husk, zone marker, unnamed)", function()
        local husk, husk_observed = make_mock_standee({ type = "Generic", name = "Husk", guid = "husk01" })
        local zone, zone_observed = make_mock_standee({
            type = "Generic",
            name = "Red Deploy Zone",
            guid = "zone01",
        })
        local nameless, nameless_observed = make_mock_standee({ type = "Generic", name = "", guid = "prop01" })
        local standee, observed = make_mock_standee({
            type = "Generic",
            name = "Citadel Crossbowman 2",
            guid = "cc02",
            gm_notes = "origin:16.500,1.100,-17.000",
            at = { x = 16.5, y = 1.1, z = -17 },
        })
        scan_returns({ husk, zone, nameless, standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 2, 1.1, 2 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("cc02", cb.calls[1].vals[2])
        assert.are.same({ x = 2, y = 1.1, z = 2 }, observed.position)
        assert.is_nil(husk_observed.position)
        assert.is_nil(zone_observed.position)
        assert.is_nil(nameless_observed.position)
    end)

    it("never claims a Generic model the engine has registered as an unplaced husk", function()
        -- State.husk_tray is GUID-keyed (Placement.capture_husk_tray). A
        -- husk still in the tray is NOT in State.husks, so the live-unit
        -- fold does not cover it -- and a mod-side rename would put it back
        -- in reach of the name scan.
        local husk, husk_observed = make_mock_standee({
            type = "Generic",
            name = "Citadel Crossbowman 1",
            guid = "trayhusk",
        })
        State.husk_tray = { trayhusk = { position = { x = 20, y = 1, z = 20 } } }
        scan_returns({ husk })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.is_nil(husk_observed.position)
    end)

    it("never claims a Generic model the engine has registered as a terrain piece", function()
        -- Terrain cards ARE cards, so a terrain piece can genuinely
        -- name-match a requested card. Live terrain reports Tile, but the
        -- engine's own registry is the reliable signal, not the type.
        local terrain, terrain_observed = make_mock_standee({
            type = "Generic",
            name = "Citadel Crossbowman",
            guid = "terrain01",
        })
        State.terrain_pieces = { { guid = "terrain01", card_name = "Citadel Crossbowman", position = { 0, 1, 0 } } }
        scan_returns({ terrain })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.is_nil(terrain_observed.position)
    end)

    it("skips a standee a player is currently holding rather than teleporting it out of their hand", function()
        local held, held_observed = make_mock_standee({
            name = "Citadel Crossbowman 1",
            guid = "held01",
            held_by_color = "Red",
        })
        local free = make_mock_standee({ name = "Citadel Crossbowman 2", guid = "free02" })
        scan_returns({ held, free })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.are.equal("free02", cb.calls[1].vals[2])
        assert.is_nil(held_observed.position)
    end)

    -- ---------------------------------------------------------
    -- Owner-pool preference (GMNotes origin), never an owner filter
    -- ---------------------------------------------------------

    it("prefers a standee from the owner's own model tray when both players field the same card", function()
        -- Setup.place_models grids Red/player1 at +x and Blue/player2 at -x
        -- and records the slot in GMNotes. The player1-pool model sorts
        -- FIRST by name, so a claim that ignored the pool would take it.
        local p1_model, p1_observed = make_mock_standee({
            name = "Citadel Crossbowman 1",
            guid = "redmodel",
            gm_notes = "origin:16.500,1.100,-17.000",
            at = { x = 16.5, y = 1.1, z = -17 },
        })
        local p2_model = make_mock_standee({
            name = "Citadel Crossbowman 2",
            guid = "bluemodel",
            gm_notes = "origin:-16.500,1.100,17.000",
            at = { x = -16.5, y = 1.1, z = 17 },
        })
        scan_returns({ p1_model, p2_model })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player2", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.are.equal("bluemodel", cb.calls[1].vals[2])
        assert.is_nil(p1_observed.position)
    end)

    it(
        "still claims an opponent-pool standee when that is the only idle one -- the pool is a "
            .. "preference, never a filter (a failed claim costs the summoned unit its model entirely)",
        function()
            local p1_model = make_mock_standee({
                name = "Citadel Crossbowman 1",
                guid = "redmodel",
                gm_notes = "origin:16.500,1.100,-17.000",
                at = { x = 16.5, y = 1.1, z = -17 },
            })
            scan_returns({ p1_model })

            local cb = spy.new(function() end)
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player2", { 0, 1.1, 0 }, cb)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            assert.are.equal("redmodel", cb.calls[1].vals[2])
        end
    )

    it("claims a standee with no GMNotes origin (spawned after setup) rather than failing", function()
        local standee = make_mock_standee({ guid = "no_origin", gm_notes = "" })
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("no_origin", cb.calls[1].vals[2])
    end)

    it("picks the lowest-numbered idle duplicate regardless of getAllObjects' enumeration order", function()
        local third = make_mock_standee({ name = "Citadel Crossbowman 3", guid = "cc03" })
        local first = make_mock_standee({ name = "Citadel Crossbowman 1", guid = "cc01" })
        local second = make_mock_standee({ name = "Citadel Crossbowman 2", guid = "cc02" })
        scan_returns({ third, first, second })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.are.equal("cc01", cb.calls[1].vals[2])
    end)

    -- ---------------------------------------------------------
    -- Placement preference (getPosition vs the GMNotes origin):
    --   parked at its slot > no origin recorded > standing on the board
    --
    -- Spells._deploy_unit still mints a synthetic `guid = "guid_" .. uid`
    -- for dimension_breach / answer_the_call / duplicate /
    -- decree_of_valcaris / deadly_bargain / mind_harvest, so those summons
    -- are logical-only and the only way to play one is for a human to stand
    -- a model on the board by hand. That proxy is bound to nothing in
    -- State.units, so the name + type + unbound tests alone would happily
    -- teleport it away and the earlier summon would silently lose its model.
    -- Like the owner-pool tier this ranks, never filters: a failed claim
    -- costs the summoned unit its model entirely.
    -- ---------------------------------------------------------

    it("prefers a standee parked at its tray slot over one a player stood on the battlefield", function()
        -- The measured Dimension Breach repro: the hand-placed proxy sorts
        -- FIRST by name, so a claim that ignored position would take it.
        local proxy, proxy_observed = make_mock_standee({
            name = "Stitched Corpse 1",
            guid = "proxy01",
            gm_notes = "origin:16.500,1.100,-17.000",
            at = { x = 0, y = 1.1, z = 0 },
        })
        local parked = make_mock_standee({
            name = "Stitched Corpse 2",
            guid = "parked02",
            gm_notes = "origin:19.000,1.100,-17.000",
            at = { x = 19, y = 1.1, z = -17 },
        })
        scan_returns({ proxy, parked })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Stitched Corpse", "player1", { 5, 1.1, 5 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("parked02", cb.calls[1].vals[2])
        -- The proxy is still standing where the player put it.
        assert.is_nil(proxy_observed.position)
    end)

    it(
        "still claims a standee standing on the battlefield when it is the only match -- placement is "
            .. "a preference, never a filter",
        function()
            local proxy = make_mock_standee({
                name = "Stitched Corpse 1",
                guid = "proxy01",
                gm_notes = "origin:16.500,1.100,-17.000",
                at = { x = 0, y = 1.1, z = 0 },
            })
            scan_returns({ proxy })

            local cb = spy.new(function() end)
            Bridge.claim_standee_for_card("Stitched Corpse", "player1", { 5, 1.1, 5 }, cb)

            assert.spy(cb).was.called(1)
            assert.is_true(cb.calls[1].vals[1])
            assert.are.equal("proxy01", cb.calls[1].vals[2])
        end
    )

    it("ranks an origin-less standee between a parked one and a battlefield one", function()
        local function fresh_trio()
            local parked = make_mock_standee({
                name = "Stitched Corpse 3",
                guid = "parked03",
                gm_notes = "origin:19.000,1.100,-17.000",
                at = { x = 19, y = 1.1, z = -17 },
            })
            local unknown = make_mock_standee({
                name = "Stitched Corpse 2",
                guid = "unknown02",
                gm_notes = "",
                at = { x = -4, y = 1.1, z = 8 },
            })
            local proxy = make_mock_standee({
                name = "Stitched Corpse 1",
                guid = "proxy01",
                gm_notes = "origin:16.500,1.100,-17.000",
                at = { x = 0, y = 1.1, z = 0 },
            })
            return parked, unknown, proxy
        end

        -- All three present: the parked one wins even though it sorts LAST
        -- by name.
        local parked, unknown, proxy = fresh_trio()
        scan_returns({ proxy, unknown, parked })
        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Stitched Corpse", "player1", { 5, 1.1, 5 }, cb)
        assert.are.equal("parked03", cb.calls[1].vals[2])

        -- Parked one gone: the origin-less standee outranks the proxy.
        local _, unknown2, proxy2 = fresh_trio()
        scan_returns({ proxy2, unknown2 })
        local cb2 = spy.new(function() end)
        Bridge.claim_standee_for_card("Stitched Corpse", "player1", { 5, 1.1, 5 }, cb2)
        assert.are.equal("unknown02", cb2.calls[1].vals[2])
    end)

    it("treats a standee that settled within the tolerance of its slot as parked, ignoring height", function()
        -- Models are dropped, not placed: they slide and bounce. The
        -- tolerance is horizontal only -- y carries no information about
        -- whether a model is in play, so a settled height must not
        -- un-park it.
        local drift = Bridge.STANDEE_PARKED_TOLERANCE * 0.5
        local settled = make_mock_standee({
            name = "Citadel Crossbowman 2",
            guid = "settled02",
            gm_notes = "origin:19.000,1.100,-17.000",
            at = { x = 19 + drift, y = 1.63, z = -17 },
        })
        local proxy, proxy_observed = make_mock_standee({
            name = "Citadel Crossbowman 1",
            guid = "proxy01",
            gm_notes = "origin:16.500,1.100,-17.000",
            at = { x = 2, y = 1.1, z = -3 },
        })
        scan_returns({ proxy, settled })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 5, 1.1, 5 }, cb)

        assert.spy(cb).was.called(1)
        assert.are.equal("settled02", cb.calls[1].vals[2])
        assert.is_nil(proxy_observed.position)
    end)

    it("takes the opponent-pool standee parked in its tray over an own-pool one standing on the board", function()
        -- Placement outranks the owner-pool tier: claiming from the wrong
        -- tray is cosmetic, while stealing a model a player is using as a
        -- proxy silently strips an existing unit of its only model.
        local own_pool_proxy, own_observed = make_mock_standee({
            name = "Citadel Crossbowman 1",
            guid = "bluemodel",
            gm_notes = "origin:-16.500,1.100,17.000",
            at = { x = 3, y = 1.1, z = 3 },
        })
        local other_pool_parked = make_mock_standee({
            name = "Citadel Crossbowman 2",
            guid = "redmodel",
            gm_notes = "origin:16.500,1.100,-17.000",
            at = { x = 16.5, y = 1.1, z = -17 },
        })
        scan_returns({ own_pool_proxy, other_pool_parked })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player2", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.are.equal("redmodel", cb.calls[1].vals[2])
        assert.is_nil(own_observed.position)
    end)

    it("treats a standee whose getPosition faults as origin-less rather than throwing or excluding it", function()
        local faulting = make_mock_standee({
            name = "Citadel Crossbowman 2",
            guid = "faulting02",
            gm_notes = "origin:19.000,1.100,-17.000",
            at_faults = true,
        })
        local proxy = make_mock_standee({
            name = "Citadel Crossbowman 1",
            guid = "proxy01",
            gm_notes = "origin:16.500,1.100,-17.000",
            at = { x = 0, y = 1.1, z = 0 },
        })
        scan_returns({ proxy, faulting })

        local cb = spy.new(function() end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 5, 1.1, 5 }, cb)
        end)
        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        -- Unknown (rank 2) still outranks a battlefield proxy (rank 3).
        assert.are.equal("faulting02", cb.calls[1].vals[2])
    end)

    it("keeps the parked tolerance inside half the setup grid pitch and outside the battlefield", function()
        -- setup.lua MODEL_CONFIG grids the trays at 2.5in; staying under
        -- half of that keeps two adjacent slots' parked zones disjoint.
        assert.is_true(Bridge.STANDEE_PARKED_TOLERANCE < 2.5 / 2)
        -- The nearest tray slot is |x| = 16.5 and the battlefield stops at
        -- |x| = 15, so no model actually in play can read as parked.
        assert.is_true(16.5 - Bridge.STANDEE_PARKED_TOLERANCE > Config.BATTLEFIELD_BOUNDS.max_x)
    end)

    -- ---------------------------------------------------------
    -- Clean failure: the caller keeps today's logical-only unit
    -- ---------------------------------------------------------

    it("reports 'no idle standee' exactly once when nothing on the table matches the name", function()
        local other = make_mock_standee({ name = "Grave Warden 1", guid = "gw01" })
        scan_returns({ other })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.is_nil(cb.calls[1].vals[2])
        assert.are.equal("no idle standee found for 'Citadel Crossbowman'", cb.calls[1].vals[3])
    end)

    it("reports 'no idle standee' on an empty table (the headless/busted default scan)", function()
        scan_returns({})

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
    end)

    it("rejects a missing/blank card_name exactly once", function()
        scan_returns({ make_mock_standee({}) })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card(nil, "player1", { 0, 1.1, 0 }, cb)
        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.are.equal("no card_name given", cb.calls[1].vals[3])

        local cb2 = spy.new(function() end)
        Bridge.claim_standee_for_card("", "player1", { 0, 1.1, 0 }, cb2)
        assert.spy(cb2).was.called(1)
        assert.are.equal("no card_name given", cb2.calls[1].vals[3])
    end)

    it("rejects an unusable position exactly once, without moving anything", function()
        local standee, observed = make_mock_standee({})
        scan_returns({ standee })

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", nil, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.are.equal("no position given for 'Citadel Crossbowman'", cb.calls[1].vals[3])
        assert.is_nil(observed.position)
    end)

    it("reports 'getAllObjects unavailable' when running outside TTS", function()
        _G.getAllObjects = nil

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.are.equal("getAllObjects unavailable", cb.calls[1].vals[3])
    end)

    -- ---------------------------------------------------------
    -- Never throws (reachable from a continuations drain)
    -- ---------------------------------------------------------

    it("does not let a getAllObjects fault escape -- it reports the failure instead", function()
        _G.getAllObjects = function()
            error("CLR fault enumerating objects")
        end

        local cb = spy.new(function() end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)
        end)
        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.are.equal("could not enumerate table objects", cb.calls[1].vals[3])
    end)

    it("skips a destroyed-object wrapper that throws on every field access, and claims the real standee", function()
        local standee = make_mock_standee({ guid = "real01" })
        scan_returns({ make_stale_wrapper(), standee })

        local cb = spy.new(function() end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)
        end)
        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("real01", cb.calls[1].vals[2])
    end)

    it("reports a clean failure (never throws) when the scan contains only stale wrappers", function()
        scan_returns({ make_stale_wrapper(), make_stale_wrapper() })

        local cb = spy.new(function() end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)
        end)
        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.are.equal("no idle standee found for 'Citadel Crossbowman'", cb.calls[1].vals[3])
    end)

    it("falls through to the next candidate when a standee's setPosition faults", function()
        local broken = make_mock_standee({
            name = "Citadel Crossbowman 1",
            guid = "broken01",
            position_faults = true,
        })
        local good = make_mock_standee({ name = "Citadel Crossbowman 2", guid = "good02" })
        scan_returns({ broken, good })

        local cb = spy.new(function() end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)
        end)
        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("good02", cb.calls[1].vals[2])
    end)

    it("reports 'could not move any idle standee' exactly once when every candidate's move faults", function()
        local broken = make_mock_standee({ guid = "broken01", position_faults = true })
        scan_returns({ broken })

        local cb = spy.new(function() end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)
        end)
        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.is_nil(cb.calls[1].vals[2])
        assert.are.equal("could not move any idle standee for 'Citadel Crossbowman'", cb.calls[1].vals[3])
    end)

    it("tolerates a nil callback on the success path (defaults to a no-op)", function()
        scan_returns({ make_mock_standee({}) })

        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, nil)
        end)
    end)

    it("tolerates a nil callback on every failure path (defaults to a no-op)", function()
        scan_returns({})
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, nil)
        end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card(nil, "player1", { 0, 1.1, 0 }, nil)
        end)
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", nil, nil)
        end)
        _G.getAllObjects = nil
        assert.has_no.errors(function()
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, nil)
        end)
    end)

    it("fires the callback exactly once on every outcome, success and failure alike", function()
        local scenarios = {
            {
                label = "success",
                setup = function()
                    scan_returns({ make_mock_standee({}) })
                end,
            },
            {
                label = "no match",
                setup = function()
                    scan_returns({ make_mock_standee({ name = "Grave Warden" }) })
                end,
            },
            {
                label = "bound to a live unit",
                setup = function()
                    State.units.u1 = { guid = "bound01", card_name = "Citadel Crossbowman" }
                    scan_returns({ make_mock_standee({ guid = "bound01" }) })
                end,
            },
            {
                label = "move faults",
                setup = function()
                    scan_returns({ make_mock_standee({ position_faults = true }) })
                end,
            },
            {
                label = "stale wrapper only",
                setup = function()
                    scan_returns({ make_stale_wrapper() })
                end,
            },
            {
                label = "scan faults",
                setup = function()
                    _G.getAllObjects = function()
                        error("CLR fault")
                    end
                end,
            },
            {
                label = "no getAllObjects",
                setup = function()
                    _G.getAllObjects = nil
                end,
            },
        }
        for _, scenario in ipairs(scenarios) do
            State.init()
            scenario.setup()
            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)
            end)
            assert.spy(cb).was.called(1)
        end
    end)

    -- ---------------------------------------------------------
    -- Miniature-pool fallback (the Deck Importer path's model source)
    --
    -- Skip-seekers players never run Setup.unpack_deck_box, so no model of
    -- theirs is ever placed and the table scan above has nothing to find --
    -- a second, independent gap. Before declaring failure the claim takes a
    -- mini out of Config.GUIDS.miniature_pool instead.
    -- ---------------------------------------------------------

    it("falls back to the miniature pool when no standee is on the table, and places the mini", function()
        scan_returns({})
        local pool, observed = make_mock_pool({
            contents = {
                { guid = "cc02", name = "Citadel Crossbowman 2" },
                { guid = "cc01", name = "Citadel Crossbowman 1" },
                { guid = "other", name = "Grave Warden 1" },
            },
        })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 3, 1.1, -4 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("cc01", cb.calls[1].vals[2], "lowest-numbered duplicate, deterministic")
        assert.are.equal("Citadel Crossbowman 1", cb.calls[1].vals[3])
        -- Taken to the owner's RESERVE tray slot...
        assert.are.equal(1, #observed.takes)
        assert.are.same({ x = 16.5, y = 1.1, z = -17 }, observed.takes[1].position)
        -- ...tagged with that slot as its origin, so return-on-defeat and
        -- the claim ranking both work for it...
        assert.are.equal("origin:16.500,1.100,-17.000", observed.model.gm_notes)
        -- ...and only then moved to the battlefield position asked for.
        assert.are.same({ x = 3, y = 1.1, z = -4 }, observed.model.position)
    end)

    it("gives player2 a slot in the opposite model tray", function()
        scan_returns({})
        local pool, observed = make_mock_pool({
            contents = { { guid = "cc01", name = "Citadel Crossbowman 1" } },
        })
        pool_returns(pool)

        Bridge.claim_standee_for_card("Citadel Crossbowman", "player2", { 0, 1.1, 0 })

        assert.are.same({ x = -16.5, y = 1.1, z = 17 }, observed.takes[1].position)
        assert.are.equal("origin:-16.500,1.100,17.000", observed.model.gm_notes)
    end)

    it("does NOT touch the pool when an idle standee is already on the table", function()
        local standee = make_mock_standee({ type = "Generic", guid = "onboard01" })
        scan_returns({ standee })
        local pool, observed = make_mock_pool({
            contents = { { guid = "cc01", name = "Citadel Crossbowman 1" } },
        })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.are.equal("onboard01", cb.calls[1].vals[2])
        assert.are.equal(0, #observed.takes)
    end)

    it("still reports the documented scan reason when the pool has no such mini either", function()
        scan_returns({})
        local pool = make_mock_pool({ contents = { { guid = "gw01", name = "Grave Warden 1" } } })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)

        assert.spy(cb).was.called(1)
        assert.is_false(cb.calls[1].vals[1])
        assert.are.equal("no idle standee found for 'Citadel Crossbowman'", cb.calls[1].vals[3])
    end)

    it("waits for takeObject's asynchronous callback -- it never reads the synchronous return", function()
        scan_returns({})
        local pool, observed = make_mock_pool({
            defer = true,
            contents = { { guid = "cc01", name = "Citadel Crossbowman 1" } },
        })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 6, 1.1, 6 }, cb)

        -- TTS has not spawned the model yet: nothing may be reported and
        -- nothing may have been moved.
        assert.spy(cb).was.called(0)
        assert.is_nil(observed.model.position)
        assert.are.equal(1, observed.pending())

        observed.settle()

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("cc01", cb.calls[1].vals[2])
        assert.are.same({ x = 6, y = 1.1, z = 6 }, observed.model.position)
    end)

    it("never throws and reports exactly once when the pool itself faults", function()
        local faults = {
            { label = "getObjects faults", opts = { getObjects_faults = true } },
            {
                label = "takeObject faults",
                opts = { takeObject_faults = true, contents = { { guid = "cc01", name = "Citadel Crossbowman 1" } } },
            },
            {
                label = "callback gets no model",
                opts = { callback_nil = true, contents = { { guid = "cc01", name = "Citadel Crossbowman 1" } } },
            },
        }
        for _, fault in ipairs(faults) do
            State.init()
            scan_returns({})
            local pool = make_mock_pool(fault.opts)
            pool_returns(pool)

            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 0, 1.1, 0 }, cb)
            end, fault.label)
            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1], fault.label)
        end
    end)
end)

-- =============================================================
-- Bridge.is_standee_object
--
-- The object-identity half of a claim, split out of the claim scan so it
-- can be exercised on its own. Types alone cannot decide it: the mod's
-- standees, its husks and its deploy-zone markers all report `Generic`.
-- =============================================================

describe("Bridge.is_standee_object", function()
    local function obj_of(otype, name, extra)
        local fields = {
            type = otype,
            guid = "o1",
            getName = function()
                return name
            end,
            getGMNotes = function()
                return (extra and extra.gm_notes) or ""
            end,
        }
        return _tts_mock.make_object(fields)
    end

    it("accepts a Generic model -- the runtime type every standee in this mod reports", function()
        assert.is_true(Bridge.is_standee_object(obj_of("Generic", "Twinblades Skirmisher 1")))
        assert.is_true(Bridge.is_standee_object(obj_of("Generic", "Primal Totem 3")))
        -- Unique models carry no duplicate suffix (25 of the 132 pool minis).
        assert.is_true(Bridge.is_standee_object(obj_of("Generic", "Auric Evenhand")))
    end)

    it("keeps accepting Custom_Model and Figurine -- other tables and hosts may differ", function()
        assert.is_true(Bridge.is_standee_object(obj_of("Custom_Model", "Citadel Crossbowman 1")))
        assert.is_true(Bridge.is_standee_object(obj_of("Figurine", "Citadel Crossbowman 1")))
    end)

    it("rejects every non-model type, including the unit's own renamed Card", function()
        for _, otype in ipairs({ "Card", "Deck", "Bag", "Tile", "Board", "Block", "Dice", "Infinite", "Scripting" }) do
            assert.is_false(Bridge.is_standee_object(obj_of(otype, "Citadel Crossbowman 1")), otype)
        end
    end)

    it("rejects the husk prop, suffixed or not", function()
        assert.is_false(Bridge.is_standee_object(obj_of("Generic", "Husk")))
        assert.is_false(Bridge.is_standee_object(obj_of("Generic", "Husk 2")))
    end)

    it("rejects every shipped deploy-zone marker", function()
        for _, colour in ipairs({ "Red", "Blue", "Pink", "White" }) do
            assert.is_false(Bridge.is_standee_object(obj_of("Generic", colour .. " Deploy Zone")), colour)
        end
    end)

    it("rejects an unnamed Generic prop", function()
        assert.is_false(Bridge.is_standee_object(obj_of("Generic", "")))
    end)

    it("returns false rather than throwing on nil and on a destroyed-object wrapper", function()
        assert.is_false(Bridge.is_standee_object(nil))
        local stale = setmetatable({}, {
            __index = function(_, key)
                error("cannot access field " .. tostring(key) .. " -- object destroyed", 2)
            end,
        })
        local ok, result
        assert.has_no.errors(function()
            ok, result = true, Bridge.is_standee_object(stale)
        end)
        assert.is_true(ok)
        assert.is_false(result)
    end)
end)

-- =============================================================
-- Bridge.take_standee_from_pool
--
-- The Deck Importer / skip-seekers path never runs Setup.unpack_deck_box
-- ("No seekers selected. Use the Deck Importer!", setup.lua), so nothing
-- ever places a model for that player -- a gap independent of the type
-- filter above. This primitive sources one from the Miniature Pool bag
-- (Config.GUIDS.miniature_pool = "9cd3b2"; live: a Bag holding 132 minis).
-- =============================================================

describe("Bridge.take_standee_from_pool", function()
    local original_getObjectFromGUID
    local original_getAllObjects

    local function pool_returns(pool)
        _G.getObjectFromGUID = function(guid)
            if guid == Config.GUIDS.miniature_pool then
                return pool
            end
            return original_getObjectFromGUID(guid)
        end
    end

    before_each(function()
        State.init()
        Events.reset()
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_getAllObjects = _G.getAllObjects
        _G.getAllObjects = function()
            return {}
        end
        Bridge._pool_pending_slots = {}
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        _G.getAllObjects = original_getAllObjects
    end)

    it("takes the matching mini to the owner's tray slot and tags it with that slot as its origin", function()
        local pool, observed = make_mock_pool({
            contents = {
                { guid = "vp02", name = "Valcarist Priest 2" },
                { guid = "vp01", name = "Valcarist Priest 1" },
                { guid = "ka03", name = "Knight of Astaris 3" },
            },
        })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("vp01", cb.calls[1].vals[2], "lowest-numbered duplicate first, deterministically")
        assert.are.equal("Valcarist Priest 1", cb.calls[1].vals[3])
        assert.are.equal(1, #observed.takes)
        assert.are.equal("vp01", observed.takes[1].guid)
        assert.are.same({ x = 16.5, y = 1.1, z = -17 }, observed.takes[1].position)
        -- Without this GMNote Bridge.return_standee_to_origin has nowhere to
        -- send the model on defeat, and _standee_placement_rank cannot tell
        -- a parked model from one standing on the battlefield.
        assert.are.equal("origin:16.500,1.100,-17.000", observed.model.gm_notes)
    end)

    it("hands the spawned object back so the caller need not re-resolve it", function()
        local pool, observed = make_mock_pool({ contents = { { guid = "vp01", name = "Valcarist Priest 1" } } })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)

        -- `.refs[4]` is the ORIGINAL object; luassert's `.vals` are deep
        -- copies, so an identity check against `vals` can never hold.
        assert.are.equal(observed.model.obj, cb.calls[1].refs[4])
    end)

    it("matches a mod-side misspelled pool Nickname via STANDEE_NAME_ALIASES", function()
        local pool = make_mock_pool({ contents = { { guid = "efc1", name = "Efigy of Chaos 1" } } })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.take_standee_from_pool("Effigy of Chaos", "player1", cb)

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("efc1", cb.calls[1].vals[2])
    end)

    it("gives the second take a different slot while the first is still in flight", function()
        -- takeObject is asynchronous: the first model is not on the table
        -- yet when the second call picks its slot, so a scan-only allocator
        -- would stack them both on slot 0.
        local pool, observed = make_mock_pool({
            defer = true,
            contents = {
                { guid = "vp01", name = "Valcarist Priest 1" },
                { guid = "vp02", name = "Valcarist Priest 2" },
            },
        })
        pool_returns(pool)

        Bridge.take_standee_from_pool("Valcarist Priest", "player1")
        Bridge.take_standee_from_pool("Valcarist Priest", "player1")

        assert.are.equal(2, #observed.takes)
        assert.are.same({ x = 16.5, y = 1.1, z = -17 }, observed.takes[1].position)
        assert.are.same({ x = 19, y = 1.1, z = -17 }, observed.takes[2].position)
    end)

    it("skips a tray slot that a placed model already reports as its origin", function()
        _G.getAllObjects = function()
            return {
                _tts_mock.make_object({
                    type = "Generic",
                    guid = "already",
                    getGMNotes = function()
                        return "origin:16.500,1.100,-17.000"
                    end,
                }),
            }
        end
        local pool, observed = make_mock_pool({ contents = { { guid = "vp01", name = "Valcarist Priest 1" } } })
        pool_returns(pool)

        Bridge.take_standee_from_pool("Valcarist Priest", "player1")

        assert.are.same({ x = 19, y = 1.1, z = -17 }, observed.takes[1].position)
    end)

    it("reports nothing synchronously -- the callback waits for takeObject's own callback", function()
        local pool, observed = make_mock_pool({
            defer = true,
            contents = { { guid = "vp01", name = "Valcarist Priest 1" } },
        })
        pool_returns(pool)

        local cb = spy.new(function() end)
        Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)

        assert.spy(cb).was.called(0)
        assert.is_nil(observed.model.gm_notes)

        observed.settle()

        assert.spy(cb).was.called(1)
        assert.is_true(cb.calls[1].vals[1])
        assert.are.equal("origin:16.500,1.100,-17.000", observed.model.gm_notes)
    end)

    it("fails cleanly, exactly once, on every unusable input and every TTS fault", function()
        local cases = {
            {
                label = "no card_name",
                run = function(cb)
                    pool_returns(make_mock_pool({ contents = { { guid = "vp01", name = "Valcarist Priest 1" } } }))
                    Bridge.take_standee_from_pool(nil, "player1", cb)
                end,
            },
            {
                label = "unknown owner",
                run = function(cb)
                    pool_returns(make_mock_pool({ contents = { { guid = "vp01", name = "Valcarist Priest 1" } } }))
                    Bridge.take_standee_from_pool("Valcarist Priest", "player9", cb)
                end,
            },
            {
                label = "mini not in the pool",
                run = function(cb)
                    pool_returns(make_mock_pool({ contents = { { guid = "ka03", name = "Knight of Astaris 3" } } }))
                    Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)
                end,
            },
            {
                label = "pool bag missing",
                run = function(cb)
                    _G.getObjectFromGUID = function()
                        return nil
                    end
                    Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)
                end,
            },
            {
                label = "getObjects faults",
                run = function(cb)
                    pool_returns(make_mock_pool({ getObjects_faults = true }))
                    Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)
                end,
            },
            {
                label = "takeObject faults",
                run = function(cb)
                    pool_returns(make_mock_pool({
                        takeObject_faults = true,
                        contents = { { guid = "vp01", name = "Valcarist Priest 1" } },
                    }))
                    Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)
                end,
            },
            {
                label = "takeObject returns nil and never calls back",
                run = function(cb)
                    pool_returns(make_mock_pool({
                        defer = true,
                        take_returns_nil = true,
                        contents = { { guid = "vp01", name = "Valcarist Priest 1" } },
                    }))
                    Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)
                end,
            },
            {
                label = "callback receives no model",
                run = function(cb)
                    pool_returns(make_mock_pool({
                        callback_nil = true,
                        contents = { { guid = "vp01", name = "Valcarist Priest 1" } },
                    }))
                    Bridge.take_standee_from_pool("Valcarist Priest", "player1", cb)
                end,
            },
        }
        for _, case in ipairs(cases) do
            local cb = spy.new(function() end)
            assert.has_no.errors(function()
                case.run(cb)
            end, case.label)
            assert.spy(cb).was.called(1)
            assert.is_false(cb.calls[1].vals[1], case.label)
            assert.is_nil(cb.calls[1].vals[2], case.label)
            assert.is_string(cb.calls[1].vals[3], case.label)
        end
    end)

    it("tolerates a nil callback on both the success and the failure path", function()
        pool_returns(make_mock_pool({ contents = { { guid = "vp01", name = "Valcarist Priest 1" } } }))
        assert.has_no.errors(function()
            Bridge.take_standee_from_pool("Valcarist Priest", "player1")
        end)
        assert.has_no.errors(function()
            Bridge.take_standee_from_pool("Nobody At All", "player1")
        end)
    end)
end)

describe("Bridge.standee_name_matches", function()
    it("matches an exact name", function()
        assert.is_true(Bridge.standee_name_matches("Citadel Crossbowman", "Citadel Crossbowman"))
    end)

    it("matches through TTS's duplicate ' <digits>' suffix", function()
        assert.is_true(Bridge.standee_name_matches("Citadel Crossbowman 12", "Citadel Crossbowman"))
    end)

    it("matches every mod-side Nickname typo listed in STANDEE_NAME_ALIASES", function()
        for typo, canonical in pairs(Bridge.STANDEE_NAME_ALIASES) do
            assert.is_true(Bridge.standee_name_matches(typo, canonical), typo .. " -> " .. canonical)
            assert.is_true(Bridge.standee_name_matches(typo .. " 2", canonical), typo .. " 2 -> " .. canonical)
        end
    end)

    it("rejects a different card and non-string input without throwing", function()
        assert.is_false(Bridge.standee_name_matches("Grave Warden 1", "Citadel Crossbowman"))
        assert.is_false(Bridge.standee_name_matches(nil, "Citadel Crossbowman"))
        assert.is_false(Bridge.standee_name_matches("Citadel Crossbowman", nil))
    end)
end)

-- =========================================================
-- S25 Stage B (D1 reorder): the placement keep-out layer, and a shape-agnostic
-- deployment-zone outline.
--
-- D1 moves terrain + husk placement AHEAD of the mulligan and the setup bid,
-- so while the player drops terrain NO deployment zone is assigned yet. But
-- Placement.validate_terrain_placement (and the husk check) still reject
-- overlap with ALL FOUR Config.DEPLOYMENT_CORNERS, and _deployment_zone_outline
-- returns nil for both players while State.deployment_zone is empty -- so
-- without a keep-out layer the player is asked to respect four 6" keep-outs
-- they cannot see.
--
-- WHO DRAWS IT: placement.lua, as a grey boundary arc plus red 45-degree
-- stripes (`Placement.build_keepout_hatch`); this file's job is the
-- COMPOSITION -- that Bridge._render_overlays puts that layer into the one
-- global line set, under the right gate, exactly once. The amber
-- `_zone_arc_outline` pass Bridge used to emit for these four corners is gone:
-- the hatch replaced it, and for one build both shipped. Measured on a single
-- render with both layers on: 4 amber arcs + 4 grey arcs + 30 stripes. The
-- amber and grey arcs are the SAME curve (same corner, same radius, same 24
-- steps, same tile clamp) separated only by 0.45 in y, which at table pitch
-- projects about 0.26" apart -- roughly one line width, so it read as a
-- doubled edge rather than as two overlays. Nothing in this block noticed:
-- every test here counted arcs of ONE colour. The tests below count what is
-- drawn ON each corner regardless of colour, which is the only shape of
-- assertion that sees a duplicate.
-- =========================================================
describe("Bridge placement keep-out zones", function()
    local vector_spy
    local original_set_vector_lines

    before_each(function()
        State.init()
        original_set_vector_lines = Global.setVectorLines
        vector_spy = spy.new(function() end)
        Global.setVectorLines = vector_spy -- luacheck: ignore 122
        Bridge._deployment_zones_visible = false
        Bridge._placement_keepout_zones_visible = false
        Bridge._movement_range = nil
        Bridge._bid_zone_highlighted = { player1 = false, player2 = false }
        Bridge._reinforcement_anchors = { player_key = nil, list = {} }
        -- Placement's OTHER two line families (drag-time keep-out rings, husk
        -- halos) ride the same composed set. They are module flags, not State,
        -- so an earlier spec file in the same busted process can leave them up
        -- and salt this block's counts.
        Placement._keepout_visible = false
        Placement._halos_visible = false
    end)

    after_each(function()
        Global.setVectorLines = original_set_vector_lines -- luacheck: ignore 122
        Bridge._deployment_zones_visible = false
        Bridge._placement_keepout_zones_visible = false
    end)

    local function last_lines()
        return vector_spy.calls[#vector_spy.calls].vals[1]
    end

    ---Lines whose RGB matches `color`. Alpha is ignored: several overlay
    ---families (Placement's own keep-out rings, the bid rectangle) emit
    ---3-component colors, and this file shares _G with whichever other spec
    ---files busted loaded first, so filtering by colour is the only stable way
    ---to isolate our layer from theirs.
    local function lines_colored(lines, color)
        local out = {}
        for _, ln in ipairs(lines) do
            local c = ln.color
            if c and c[1] == color[1] and c[2] == color[2] and c[3] == color[3] then
                table.insert(out, ln)
            end
        end
        return out
    end

    ---Index of the Config.DEPLOYMENT_CORNERS entry that every point of `line`
    ---sits near, or nil. Adjacent corners are 30" apart and the arc radius is
    ---6", so at most one corner can own a line. The 1" slack is legacy: it used
    ---to absorb the battlefield-edge clamp, which pushed arc endpoints past the
    ---nominal radius while the corners sat 0.7" outside the tile. Anchored on
    ---the tile corner nothing clamps, so every point is at exactly the radius --
    ---the slack is kept only because 6+1 is still nowhere near 30/2.
    local function owning_corner(line)
        for idx, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
            local all_near = true
            for _, p in ipairs(line.points) do
                local dx, dz = p[1] - corner[1], p[3] - corner[3]
                if math.sqrt(dx * dx + dz * dz) > Config.DEPLOYMENT_ZONE_RADIUS + 1 then
                    all_near = false
                    break
                end
            end
            if all_near then
                return idx
            end
        end
        return nil
    end

    ---True when `p` is strictly inside Config.BATTLEFIELD_BOUNDS AND strictly
    ---on the battlefield side of `corner` on both axes.
    ---
    ---owning_corner alone cannot see a wrong-quadrant sweep: an arc aimed away
    ---from the board clamps flat onto the two battlefield edges, and every
    ---clamped point is still well within DEPLOYMENT_ZONE_RADIUS + 1 of its
    ---corner. A degenerate edge-hugging arc therefore passes the proximity
    ---check. This is the assertion that does not -- and it still bites with the
    ---corner ON the tile boundary, where a wrong-quadrant sweep collapses onto
    ---the corner point itself and the strict `<` inequalities reject it.
    local function is_interior_to(p, corner)
        local b = Config.BATTLEFIELD_BOUNDS
        if not (p[1] > b.min_x and p[1] < b.max_x) then
            return false
        end
        if not (p[3] > b.min_z and p[3] < b.max_z) then
            return false
        end
        local inward_x
        if corner[1] > 0 then
            inward_x = p[1] < corner[1]
        else
            inward_x = p[1] > corner[1]
        end
        local inward_z
        if corner[3] > 0 then
            inward_z = p[3] < corner[3]
        else
            inward_z = p[3] > corner[3]
        end
        return inward_x and inward_z
    end

    ---RGB of the retired amber keep-out arc. Kept as a literal on purpose:
    ---the constant it came from (Bridge.KEEPOUT_ZONE_COLOR) was deleted with
    ---the layer, so this is the only remaining record of what must not come
    ---back. A resurrection under a different name still gets caught by the
    ---one-arc-per-corner count below; this catches the copy-paste revert.
    local RETIRED_AMBER = { 1, 0.65, 0.1 }

    local function is_seat_colored(line)
        for _, pk in ipairs({ "player1", "player2" }) do
            local c = Bridge.DEPLOY_ZONE_COLORS[pk]
            local lc = line.color
            if lc and lc[1] == c[1] and lc[2] == c[2] and lc[3] == c[3] then
                return true
            end
        end
        return false
    end

    ---Everything the keep-out layer contributes, split by shape: boundary arcs
    ---(polylines) and hatch stripes (2-point chords) -- the same split
    ---spec/placement_spec.lua uses on the builder's output.
    ---
    ---Selected by GEOMETRY (centred on a corner), not by colour, minus the two
    ---seat-coloured assigned-zone arcs. Colour-keyed selection is what let the
    ---amber duplicate hide: each layer's own test found its own four arcs and
    ---neither could see the other.
    ---@return table[] arcs, table[] stripes
    -- THREE fields share the corner layer, not two: a dark grey wash, red stripes
    -- over it, and the boundary arc. Both hatch fields are 2-point chords, so
    -- bucketing on point count alone put wash lines in `stripes` and made the
    -- positional `stripes[1].color` read the wrong field. Split the chords on
    -- colour instead -- red is the only family where r leads g by a wide margin.
    local function corner_layer(lines)
        local arcs, stripes, wash = {}, {}, {}
        for _, ln in ipairs(lines) do
            if owning_corner(ln) and not is_seat_colored(ln) then
                if #ln.points ~= 2 then
                    table.insert(arcs, ln)
                elseif ln.color[1] > ln.color[2] + 0.3 then
                    table.insert(stripes, ln)
                else
                    table.insert(wash, ln)
                end
            end
        end
        return arcs, stripes, wash
    end

    it("hatches every corner -- all four -- while no zone is assigned", function()
        assert.is_nil(State.deployment_zone, "precondition: the D1 window has no zone assigned yet")
        Bridge.show_placement_keepout_zones(true)
        local arcs, stripes = corner_layer(last_lines())
        assert.are.equal(4, #arcs, "one boundary arc per DEPLOYMENT_CORNERS entry")
        assert.is_true(
            #stripes >= 4 * 4,
            "the red fill is what makes a corner read as forbidden rather than as "
                .. "somebody's territory; got "
                .. #stripes
                .. " stripes across four corners"
        )
        local seen = {}
        for _, arc in ipairs(arcs) do
            local idx = owning_corner(arc)
            assert.is_truthy(idx, "each keep-out arc must be centred on a deployment corner")
            assert.is_nil(seen[idx], "two keep-out arcs drawn on the same corner")
            seen[idx] = true
        end
        for i = 1, #Config.DEPLOYMENT_CORNERS do
            assert.is_true(seen[i] == true, "no keep-out arc for corner " .. i)
        end
    end)

    -- REGRESSION, this fix round. The hatch was built to REPLACE the amber
    -- arc, but Bridge._render_overlays kept emitting its own four
    -- _zone_arc_outline lines under the identical gate, so both shipped: two
    -- arcs on the same curve 0.45 apart in y, reading as a doubled edge.
    -- Reverting the deletion in bridge.lua puts this test back to
    -- "4 amber lines, 2 arcs on corner 1".
    it("outlines each corner exactly ONCE -- no amber arc under the hatch", function()
        Bridge.show_placement_keepout_zones(true)
        local lines = last_lines()
        assert.are.equal(
            0,
            #lines_colored(lines, RETIRED_AMBER),
            "the amber keep-out arc was retired when the hatch took over; drawing both "
                .. 'puts two copies of the same curve 0.26" apart on screen'
        )
        local arcs = corner_layer(lines)
        local per_corner = {}
        for _, arc in ipairs(arcs) do
            local idx = owning_corner(arc)
            per_corner[idx] = (per_corner[idx] or 0) + 1
        end
        for i = 1, #Config.DEPLOYMENT_CORNERS do
            assert.are.equal(
                1,
                per_corner[i] or 0,
                "corner " .. i .. " is outlined by " .. tostring(per_corner[i] or 0) .. " arcs, expected exactly 1"
            )
        end
    end)

    -- Bridge.corner_arc_points picks its 90-degree sweep from the SIGNS of the
    -- corner. Get that quadrant wrong and the arc sweeps away from the board:
    -- every point clamps onto the two battlefield edges and the "arc" collapses
    -- into the corner itself -- a 6" keep-out the player cannot see, drawn over
    -- the exact ground they must avoid. Nothing else in this file would notice.
    -- Since the extraction this ALSO covers the hatch's boundary arc and the
    -- post-bid seat arcs: one helper, one quadrant rule, one test.
    it("sweeps INTO the battlefield -- every corner's arc has interior points", function()
        Bridge.show_placement_keepout_zones(true)
        local arcs = corner_layer(last_lines())
        assert.are.equal(4, #arcs)
        for _, arc in ipairs(arcs) do
            local idx = owning_corner(arc)
            assert.is_truthy(idx)
            local corner = Config.DEPLOYMENT_CORNERS[idx]
            local interior = 0
            for _, p in ipairs(arc.points) do
                if is_interior_to(p, corner) then
                    interior = interior + 1
                end
            end
            assert.is_true(
                interior > 0,
                "corner "
                    .. tostring(idx)
                    .. "'s arc never enters the battlefield -- base_angle picked "
                    .. "the wrong quadrant and the sweep clamped flat onto the edges"
            )
        end
    end)

    -- =========================================================
    -- DEPZONEARC -- the picture and the rule must be struck from the same
    -- centre. The zone is a 6" quarter-circle on the battlefield tile's corner
    -- (see spec/movement_spec.lua's DEPZONEARC block for the measurement), so a
    -- correct arc touches both adjacent board edges exactly
    -- DEPLOYMENT_ZONE_RADIUS from that corner. An anchor 0.7" diagonally
    -- outside the tile draws an arc that meets each edge 5.30" from the corner:
    -- still corner-shaped, still one arc per corner, still sweeping inward --
    -- every other test in this block passes it -- but a visibly smaller zone
    -- than the one printed on the board, and smaller than the one the rules
    -- grant. Reach is measured off BATTLEFIELD_BOUNDS, not off the anchor.
    -- =========================================================
    it("strikes each arc the full radius along both board edges [DEPZONEARC]", function()
        Bridge.show_placement_keepout_zones(true)
        local arcs = corner_layer(last_lines())
        assert.are.equal(4, #arcs)
        local b = Config.BATTLEFIELD_BOUNDS
        local R = Config.DEPLOYMENT_ZONE_RADIUS
        for _, arc in ipairs(arcs) do
            local idx = owning_corner(arc)
            assert.is_truthy(idx)
            local corner = Config.DEPLOYMENT_CORNERS[idx]
            local min_x, max_x = math.huge, -math.huge
            local min_z, max_z = math.huge, -math.huge
            for _, p in ipairs(arc.points) do
                min_x = math.min(min_x, p[1])
                max_x = math.max(max_x, p[1])
                min_z = math.min(min_z, p[3])
                max_z = math.max(max_z, p[3])
            end
            local reach_x = (corner[1] > 0) and (b.max_x - min_x) or (max_x - b.min_x)
            local reach_z = (corner[3] > 0) and (b.max_z - min_z) or (max_z - b.min_z)
            assert.is_true(
                math.abs(reach_x - R) < 0.05,
                string.format('corner %d: arc reaches %.2f" along the x edge, expected %.2f"', idx, reach_x, R)
            )
            assert.is_true(
                math.abs(reach_z - R) < 0.05,
                string.format('corner %d: arc reaches %.2f" along the z edge, expected %.2f"', idx, reach_z, R)
            )
        end
    end)

    -- The point of the whole layer: these corners belong to NOBODY yet, so
    -- nothing drawn on them may wear a seat colour, and the fill has to read
    -- as a prohibition. Asserted against the rendered lines rather than
    -- against a colour constant -- the constant is what got deleted.
    it("reads as forbidden ground, not as either seat's territory", function()
        Bridge.show_placement_keepout_zones(true)
        local lines = last_lines()
        local drawn_on_a_corner = 0
        for _, ln in ipairs(lines) do
            if owning_corner(ln) then
                drawn_on_a_corner = drawn_on_a_corner + 1
                assert.is_false(is_seat_colored(ln), "a keep-out line must not read as a player's territory")
            end
        end
        assert.is_true(drawn_on_a_corner > 0, "nothing was drawn on the corners at all")
        local arcs, stripes = corner_layer(lines)
        local a = arcs[1].color
        assert.is_true(
            math.abs(a[1] - a[2]) < 0.1 and math.abs(a[2] - a[3]) < 0.1,
            "the boundary arc must be neutral grey -- a coloured edge reads as an owner"
        )
        local h = stripes[1].color
        assert.is_true(h[1] > h[2] + 0.3 and h[1] > h[3] + 0.3, "the hatch stripes must read red")
    end)

    it("stops drawing once the zones are assigned, even if the flag is still on", function()
        Bridge.show_placement_keepout_zones(true)
        local arcs, stripes = corner_layer(last_lines())
        assert.are.equal(4, #arcs)
        assert.is_true(#stripes > 0)
        -- The bid assigns both zones and turns the per-player arcs on; the
        -- keep-out layer must yield rather than paint over them.
        State.deployment_zone = { player1 = 1, player2 = 4 }
        Bridge.show_deployment_zones(true)
        local lines = last_lines()
        local kept_arcs, kept_stripes = corner_layer(lines)
        assert.are.equal(
            0,
            #kept_arcs + #kept_stripes,
            "the keep-out layer must yield the whole corner to the assigned arcs"
        )
        assert.are.equal(0, #lines_colored(lines, RETIRED_AMBER))
        local owned = #lines_colored(lines, Bridge.DEPLOY_ZONE_COLORS.player1)
            + #lines_colored(lines, Bridge.DEPLOY_ZONE_COLORS.player2)
        assert.are.equal(2, owned, "both assigned arcs still render")
    end)

    it("clears the corner layer when switched off", function()
        Bridge.show_placement_keepout_zones(true)
        Bridge.show_placement_keepout_zones(false)
        local arcs, stripes = corner_layer(last_lines())
        assert.are.equal(0, #arcs + #stripes)
    end)

    -- =========================================================
    -- _deployment_zone_outline must survive the LEGACY integer shape.
    --
    -- Setup.choose_deployment_zone historically wrote a bare integer to
    -- State.deployment_zone; the outline builder indexes it per player key,
    -- and indexing a number is a HARD Lua error. Bridge._zone_id_for already
    -- normalises both shapes -- the overlay has to go through it. Before D1
    -- the overlay was never live during zone choice; now it is.
    -- =========================================================
    it("renders (not throws) when State.deployment_zone is a legacy integer", function()
        State.deployment_zone = 2
        local ok, err = pcall(function()
            Bridge.show_deployment_zones(true)
        end)
        assert.is_true(ok, "legacy integer deployment_zone must not throw: " .. tostring(err))
        local arcs = #lines_colored(last_lines(), Bridge.DEPLOY_ZONE_COLORS.player1)
            + #lines_colored(last_lines(), Bridge.DEPLOY_ZONE_COLORS.player2)
        assert.is_true(arcs > 0, "legacy integer must still paint an arc")
    end)

    it("renders the legacy integer's arc on that corner", function()
        State.deployment_zone = 2
        Bridge.show_deployment_zones(true)
        local arcs = lines_colored(last_lines(), Bridge.DEPLOY_ZONE_COLORS.player1)
        assert.is_true(#arcs > 0)
        assert.are.equal(2, owning_corner(arcs[1]))
    end)

    -- ...and the OTHER player must not be handed the same corner. The legacy
    -- branch used to return the bare integer for ANY player_key, so the overlay
    -- painted a red arc and a blue arc on one corner and Bridge.validate_
    -- placement let both armies deploy into it. A legacy save records no owner
    -- at all (State.deployment_player is not in State.serialize), so player1 is
    -- taken as the recorder and player2 gets the diagonal opposite -- the same
    -- pairing every live writer uses (bidding.lua:143, setup.lua:359).
    it("gives the two players DIFFERENT corners on the legacy integer shape", function()
        State.deployment_zone = 2
        assert.are.equal(2, Bridge._zone_id_for("player1"))
        assert.are.equal(3, Bridge._zone_id_for("player2"), "both players sharing a corner is not a deployment zone")

        Bridge.show_deployment_zones(true)
        local p1 = lines_colored(last_lines(), Bridge.DEPLOY_ZONE_COLORS.player1)
        local p2 = lines_colored(last_lines(), Bridge.DEPLOY_ZONE_COLORS.player2)
        assert.are.equal(1, #p1)
        assert.are.equal(1, #p2)
        assert.are_not.equal(
            owning_corner(p1[1]),
            owning_corner(p2[1]),
            "two seat-coloured arcs on one corner is the overlay telling both players the same lie"
        )
    end)
end)

-- =========================================================
-- D13: the 0.5" auto-nudge tolerance is one concept shared by terrain/husk
-- placement, the deploy drop and the move clamp.
-- Config.PLACEMENT_AUTOCORRECT_TOLERANCE is the single source of truth, and it
-- has to be read at CALL time -- these tests mutate it and require behaviour to
-- follow, so they cannot pass against a hardcoded 0.5.
--
-- NOTE the 0.001" epsilons in _check_no_stacking / _worst_overlap are a
-- DIFFERENT concept (float-comparison rejection guards) and are deliberately
-- not unified with this.
-- =========================================================
describe("Bridge autocorrect tolerance is read from Config", function()
    local corner_pos = Config.DEPLOYMENT_CORNERS[1]
    local BASE_R = 0.75 -- FALLBACK_BASE_RADIUS_INCHES when no standee is supplied
    local ARC_R = Config.DEPLOYMENT_ZONE_RADIUS

    ---Position `overshoot` inches outside player1's arc, on the corner->centre
    ---diagonal (so no battlefield-edge clamp interferes).
    local function pos_overshooting_arc(overshoot)
        local len = math.sqrt(2)
        local target_dist = ARC_R - BASE_R + overshoot
        return {
            corner_pos[1] - target_dist / len,
            1,
            corner_pos[3] - target_dist / len,
        }
    end

    before_each(function()
        State.init()
        State.deployment_zone = { player1 = 1, player2 = 4 }
    end)

    it("rejects a 1.0 inch arc overshoot at the default tolerance", function()
        local out = Bridge.clamp_to_deployment_zone("player1", pos_overshooting_arc(1.0), nil)
        assert.is_nil(out)
    end)

    it("accepts that same 1.0 inch overshoot when Config raises the tolerance", function()
        Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 1.5
        local out, clamped = Bridge.clamp_to_deployment_zone("player1", pos_overshooting_arc(1.0), nil)
        assert.is_not_nil(out, "a raised Config tolerance must widen the clamp window")
        assert.is_true(clamped)
    end)

    it("rejects a 0.3 inch overshoot when Config lowers the tolerance below it", function()
        Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 0.1
        local out = Bridge.clamp_to_deployment_zone("player1", pos_overshooting_arc(0.3), nil)
        assert.is_nil(out, "a lowered Config tolerance must narrow the clamp window")
    end)

    describe("clamp_to_no_overlap", function()
        before_each(function()
            State.units = {
                other = {
                    guid = "other001",
                    position = { 0, 1, 0 },
                    owner = "player1",
                    stats = { hp = 1 },
                },
            }
        end)

        it("rejects a 1.0 inch base overlap at the default tolerance", function()
            local out = Bridge.clamp_to_no_overlap({ BASE_R + BASE_R - 1.0, 1, 0 }, nil)
            assert.is_nil(out)
        end)

        it("accepts that same 1.0 inch overlap when Config raises the tolerance", function()
            Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 1.5
            local out, clamped = Bridge.clamp_to_no_overlap({ BASE_R + BASE_R - 1.0, 1, 0 }, nil)
            assert.is_not_nil(out)
            assert.is_true(clamped)
        end)

        it("rejects a 0.3 inch overlap when Config lowers the tolerance below it", function()
            Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 0.1
            local out = Bridge.clamp_to_no_overlap({ BASE_R + BASE_R - 0.3, 1, 0 }, nil)
            assert.is_nil(out)
        end)
    end)
end)

-- =========================================================
-- S25 Stage C (D12): the blind bid.
--
-- game_rules.md:102 / :117 -- "place one card face-down. Reveal
-- simultaneously". The reveal half already worked (both cards are flipped
-- face-up only after player 2's callback). These two functions close the two
-- PHYSICAL leaks either side of it:
--
--   * conceal_bid_card -- the bid zone is ONE shared trigger covering the
--     whole 15x15 battlefield (Bridge._bid_zone_guids maps both player keys
--     to the same spawned GUID), so a card dropped face-up sits in plain view
--     of the opponent from the moment it lands until the bidder presses
--     Confirm. That window is unbounded: it is exactly as long as the bidder
--     takes to decide.
--   * reveal_bid_cards -- the reveal used to happen inside
--     Bridge.banish_bid_card, which flips face-up and setPositionSmooth's to
--     the banish pile in consecutive statements, so nobody ever saw the
--     comparison they had just bid blind on.
--
-- ROTATION, not setInvisibleTo / setHiddenFrom. Those key on a SEAT COLOUR,
-- and Bridge.switch_seat_for_player relocates the single human between Red
-- and Blue between prompts -- a per-colour hide applied at drop time would
-- follow the seat, not the player, and hide the card from the wrong person.
-- =========================================================

describe("Bridge blind-bid concealment (S25 Stage C: D12)", function()
    ---A card stub that RECORDS its rotations, so a spec can tell "flipped
    ---face-down" from "flipped and then flipped back".
    ---@param opts table|nil { held=string|nil, y=number|nil }
    local function make_bid_card(opts)
        opts = opts or {}
        local rot = { x = 0, y = opts.y or 0, z = opts.z or 0 }
        local rotations = {}
        local moves = {}
        local card = _tts_mock.make_object({ type = "Card", guid = opts.guid or "bidcard" })
        card.held_by_color = opts.held
        card.getRotation = function()
            return { x = rot.x, y = rot.y, z = rot.z }
        end
        card.setRotation = function(r)
            rot = { x = r.x or r[1] or 0, y = r.y or r[2] or 0, z = r.z or r[3] or 0 }
            table.insert(rotations, { x = rot.x, y = rot.y, z = rot.z })
        end
        card.getPosition = function()
            return { x = 3, y = 1.5, z = -4 }
        end
        card.setPosition = function(p)
            table.insert(moves, p)
        end
        card.setPositionSmooth = function(p)
            table.insert(moves, p)
        end
        return card, rotations, moves
    end

    before_each(function()
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
    end)

    after_each(function()
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
    end)

    describe("conceal_bid_card", function()
        it("flips a face-up card face-down the moment it lands", function()
            local card, rotations = make_bid_card({ z = 0 })
            assert.is_true(Bridge.conceal_bid_card(card))
            assert.is_true(#rotations > 0, "nothing was rotated -- the card is still face-up on a shared zone")
            assert.are.equal(180, rotations[#rotations].z)
        end)

        it("preserves the card's yaw so it does not spin on the table", function()
            local card, rotations = make_bid_card({ z = 0, y = 90 })
            Bridge.conceal_bid_card(card)
            assert.are.equal(90, rotations[#rotations].y)
        end)

        it("re-issues the flip once a card still HELD by the dragger is released", function()
            -- TTS's drop-snap reverts any setRotation issued while
            -- held_by_color is set (the reason the confirm-time flip was
            -- written that way in the first place). A single flip at
            -- zone-entry time therefore loses the race for exactly the drops
            -- that matter -- the ones still in the player's grip.
            --
            -- This used to assert only `#held_rotations > #free_rotations`,
            -- and it passed for the wrong reason: spec/tts_mock.lua's
            -- Wait.condition ran its callback unconditionally, so the "second"
            -- flip was the mock firing immediately, WHILE THE CARD WAS STILL
            -- HELD -- precisely the flip the drop-snap eats. The mock now
            -- honours the predicate, so the release has to actually happen.
            local held_card, held_rotations = make_bid_card({ z = 0, held = "Red" })
            Bridge.store_bid_card("player1", held_card)
            Bridge.conceal_bid_card(held_card)
            assert.are.equal(
                1,
                #held_rotations,
                "expected exactly one flip at drop time -- 0 means the immediate flip never happened, 2 "
                    .. "means the deferred one fired while the card was still held (inverted release predicate)"
            )
            assert.are.equal(
                1,
                _tts_mock.wait_pending(),
                "no deferred flip was armed for a held card -- the drop-snap will undo the only one"
            )

            -- Still held: nothing may fire yet.
            assert.are.equal(0, _tts_mock.wait_settle())
            assert.are.equal(1, #held_rotations)

            held_card.held_by_color = ""
            assert.are.equal(1, _tts_mock.wait_settle(), "the release did not trigger the deferred flip")
            assert.are.equal(2, #held_rotations)
            assert.are.equal(180, held_rotations[#held_rotations].z)
        end)

        it("arms nothing extra for a card that was already settled when it landed", function()
            local free_card, free_rotations = make_bid_card({ z = 0 })
            Bridge.store_bid_card("player1", free_card)
            Bridge.conceal_bid_card(free_card)
            assert.are.equal(1, #free_rotations)
            assert.are.equal(0, _tts_mock.wait_pending(), "a settled card does not need a deferred re-flip")
        end)

        it("never issues a flip while the card is STILL HELD, however long the drag lasts", function()
            -- Wait.condition's 4th argument is timeoutFunc, and TTS calls it
            -- INSTEAD OF toRunFunc when the window expires. So when it fires
            -- the card is BY DEFINITION still held: the flip it issues is the
            -- one the drop-snap reverts, and because the registration is spent
            -- nothing further is scheduled. `Wait.condition(flip, cond, 10,
            -- flip)` therefore re-opens the exact leak conceal_bid_card exists
            -- to close.
            --
            -- 10 s is not a generous window. The bid zone is a 15x4x15 trigger
            -- centred at y=1.5, so a card held ~2 units above the table is
            -- already inside it: onObjectEnterZone fires at t=0, while the
            -- player is still hovering and comparing echo costs. Hover for 12 s
            -- and the card lands FACE-UP on a zone the opponent is looking at,
            -- and stays there until Confirm.
            local card, rotations = make_bid_card({ z = 0, held = "Red" })
            Bridge.store_bid_card("player1", card)
            Bridge.conceal_bid_card(card)
            local at_drop = #rotations

            local timed_out = _tts_mock.wait_timeout()

            assert.are.equal(
                0,
                timed_out,
                "a timeoutFunc ran -- TTS calls it INSTEAD of toRunFunc, so this flip lands while the card "
                    .. "is still held and nothing is left scheduled to redo it after the drop-snap"
            )
            assert.are.equal(at_drop, #rotations, "a rotation was issued while held_by_color was still set")
        end)

        it("still flips when the player finally lets go, long after any timeout window", function()
            -- The other half of the same defect: whatever happens at t=10, the
            -- release at t=12 must still produce the face-down flip. A
            -- flip-and-give-up timeout consumes the registration and leaves
            -- this unreachable.
            local card, rotations = make_bid_card({ z = 0, held = "Red" })
            Bridge.store_bid_card("player1", card)
            Bridge.conceal_bid_card(card)
            _tts_mock.wait_timeout()
            local at_expiry = #rotations

            card.held_by_color = ""
            assert.are.equal(
                1,
                _tts_mock.wait_settle(),
                "nothing was still armed once the timeout window passed -- the release can no longer flip "
                    .. "the card, so it settles face-up on the shared zone"
            )
            assert.is_true(#rotations > at_expiry, "the release issued no flip")
            assert.are.equal(180, rotations[#rotations].z)
        end)

        it("does NOT fire the deferred flip once the card has left the bid slot", function()
            -- The deferred flip was conditioned only on held_by_color
            -- clearing -- not on the card still BEING the stored bid card. Drag
            -- a card across the battlefield: zone entry fires while it is still
            -- held, so the deferred flip is armed. Think better of it, pull it
            -- back, release it near your hand. The pending Wait rotates it to
            -- z=180 wherever it now happens to be, and the player is holding a
            -- card they cannot read.
            local card, rotations = make_bid_card({ z = 0, held = "Red" })
            Bridge.store_bid_card("player1", card)
            Bridge.conceal_bid_card(card)
            Bridge.return_bid_card_to_hand("player1", card)
            local at_cancel = #rotations

            card.held_by_color = ""
            _tts_mock.wait_settle()

            assert.are.equal(
                at_cancel,
                #rotations,
                "the deferred flip fired on a card that is no longer the stored bid card -- it turns a "
                    .. "cancelled bid face-down in the player's own hand"
            )
        end)

        it("is idempotent: an already face-down card is not flipped face-up", function()
            local card, rotations = make_bid_card({ z = 180 })
            Bridge.conceal_bid_card(card)
            assert.are.equal(180, rotations[#rotations].z)
        end)

        it("survives a nil card and a card whose rotation API throws", function()
            assert.is_false(Bridge.conceal_bid_card(nil))
            local card = _tts_mock.make_object({ type = "Card" })
            card.getRotation = function()
                error("stale userdata")
            end
            assert.has_no.errors(function()
                Bridge.conceal_bid_card(card)
            end)
        end)
    end)

    describe("reveal_bid_cards", function()
        it("turns BOTH stored cards face-up", function()
            local c1, r1 = make_bid_card({ z = 180, guid = "c1" })
            local c2, r2 = make_bid_card({ z = 180, guid = "c2" })
            Bridge.store_bid_card("player1", c1)
            Bridge.store_bid_card("player2", c2)
            assert.are.equal(2, Bridge.reveal_bid_cards())
            assert.are.equal(0, r1[#r1].z)
            assert.are.equal(0, r2[#r2].z)
        end)

        it("does NOT carry either card away -- the reveal happens in place", function()
            -- S98 round 5: the flip lifts the card off the table and sets it
            -- back, so it writes positions -- all above the same spot, and
            -- the last one is where the card lay.
            local c1, _, m1 = make_bid_card({ z = 180, guid = "c1" })
            local c2, _, m2 = make_bid_card({ z = 180, guid = "c2" })
            Bridge.store_bid_card("player1", c1)
            Bridge.store_bid_card("player2", c2)
            Bridge.reveal_bid_cards()
            for _, moves in ipairs({ m1, m2 }) do
                for _, p in ipairs(moves) do
                    assert.are.equal(3, p.x, "the reveal carried the card sideways")
                    assert.are.equal(-4, p.z)
                    assert.is_true(p.y >= 1.5 - 1e-9, "the flip went through the table")
                end
                assert.is_true(#moves > 0)
                assert.are.equal(1.5, moves[#moves].y, "the card did not come back down")
            end
        end)

        -- S98 round 5 (owner, after the 60 fps take): "it immediately snaps
        -- them to front facing, instead of playing the card flip animation".
        it("TURNS the card over through the angles between, lifted clear of the table", function()
            local c1, r1, m1 = make_bid_card({ z = 180, y = 30, guid = "c1" })
            Bridge.store_bid_card("player1", c1)
            Bridge.reveal_bid_cards()
            assert.is_true(#r1 >= 5, "one rotation write: the card snapped face-up")
            local between, prev = 0, 180
            for _, r in ipairs(r1) do
                assert.are.equal(30, r.y, "the flip turned the card's yaw")
                assert.is_true(r.z <= prev + 1e-9, "the flip turned back on itself")
                prev = r.z
                if r.z > 20 and r.z < 160 then
                    between = between + 1
                end
            end
            assert.is_true(between >= 3, "no angle between face-down and face-up was shown")
            assert.are.equal(0, r1[#r1].z)
            local top = 0
            for _, p in ipairs(m1) do
                top = math.max(top, p.y)
            end
            -- a card edge-on needs half its width of air under its centre
            assert.is_true(top >= 1.5 + Bridge.BID_REVEAL_FLIP_LIFT - 0.05, "edge-on, the card was not lifted")
        end)

        it("a card already face-up is left as it lies", function()
            local c1, r1, m1 = make_bid_card({ z = 0, guid = "c1" })
            Bridge.store_bid_card("player1", c1)
            assert.are.equal(1, Bridge.reveal_bid_cards())
            assert.are.equal(0, #m1)
            assert.are.equal(0, r1[#r1].z)
            assert.are.equal(1, #r1)
        end)

        it("a card with no readable position still ends face-up (the write of old)", function()
            local c1, r1 = make_bid_card({ z = 180, guid = "c1" })
            c1.getPosition = function()
                error("stale userdata")
            end
            Bridge.store_bid_card("player1", c1)
            assert.are.equal(1, Bridge.reveal_bid_cards())
            assert.are.equal(0, r1[#r1].z)
        end)

        it("a card taken out of its bid slot mid-flip is not written again", function()
            local c1, r1 = make_bid_card({ z = 180, guid = "c1" })
            Bridge.store_bid_card("player1", c1)
            local writes = 0
            local set = c1.setRotation
            c1.setRotation = function(r)
                writes = writes + 1
                set(r)
                if writes == 2 then
                    Bridge._bid_card_objects.player1 = nil -- the banish took it
                end
            end
            Bridge.reveal_bid_cards()
            assert.are.equal(2, #r1, "the flip kept writing a card the banish had taken")
        end)

        it("does NOT consume the stored slots, so the banish that follows still finds the cards", function()
            -- The trap: Bridge.get_bid_card CLEARS the slot as it reads it.
            -- A reveal written on top of it leaves Bidding._banish_card with
            -- nothing to move, and both physical cards stay on the
            -- battlefield for the rest of the game.
            local c1 = make_bid_card({ z = 180, guid = "c1" })
            local c2 = make_bid_card({ z = 180, guid = "c2" })
            Bridge.store_bid_card("player1", c1)
            Bridge.store_bid_card("player2", c2)
            Bridge.reveal_bid_cards()
            assert.are.equal(c1, Bridge.get_bid_card("player1"))
            assert.are.equal(c2, Bridge.get_bid_card("player2"))
        end)

        it("reveals the one card present when only one side has bid", function()
            local c1, r1 = make_bid_card({ z = 180, guid = "c1" })
            Bridge.store_bid_card("player1", c1)
            assert.are.equal(1, Bridge.reveal_bid_cards())
            assert.are.equal(0, r1[#r1].z)
        end)

        it("is a no-op with nothing stored", function()
            assert.are.equal(0, Bridge.reveal_bid_cards())
        end)
    end)

    -- ---------------------------------------------------------------
    -- The CANCEL path.
    --
    -- D12 moved the flip from Confirm time to zone-entry time and did not
    -- update the undo. Every bid now arrives face-down, so every cancelled bid
    -- goes back face-down too unless return_bid_card_to_hand puts it right --
    -- and a card the player cannot read is worse than the leak D12 closed,
    -- because it lasts for the rest of the game rather than until Confirm.
    -- ---------------------------------------------------------------

    describe("return_bid_card_to_hand orientation", function()
        it("turns the card FACE-UP again -- a cancelled bid must be readable in hand", function()
            local card, rotations = make_bid_card({ z = 180, guid = "cancelled" })
            Bridge.store_bid_card("player1", card)
            Bridge.return_bid_card_to_hand("player1", card)
            assert.is_true(
                #rotations > 0,
                "nothing restored the orientation -- the player gets a face-down card back in their hand"
            )
            assert.are.equal(0, rotations[#rotations].z)
        end)

        it("preserves the card's yaw while restoring the face", function()
            local card, rotations = make_bid_card({ z = 180, y = 45, guid = "cancelled_yaw" })
            Bridge.store_bid_card("player2", card)
            Bridge.return_bid_card_to_hand("player2", card)
            assert.are.equal(45, rotations[#rotations].y)
        end)

        it("restores the face even when the hand zone cannot be found", function()
            -- The move is best-effort (a missing zone aborts it), but the
            -- orientation is not: the card is out of the bid slot either way,
            -- so leaving it face-down is never right.
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function()
                return nil
            end
            local card, rotations = make_bid_card({ z = 180, guid = "cancelled_nohz" })
            Bridge.store_bid_card("player1", card)
            Bridge.return_bid_card_to_hand("player1", card)
            _G.getObjectFromGUID = saved
            assert.is_true(#rotations > 0, "a missing hand zone skipped the orientation restore too")
            assert.are.equal(0, rotations[#rotations].z)
        end)

        it("survives a nil card and a card whose rotation API throws", function()
            assert.has_no.errors(function()
                Bridge.return_bid_card_to_hand("player1", nil)
            end)
            local card = _tts_mock.make_object({ type = "Card" })
            card.getRotation = function()
                error("stale userdata")
            end
            assert.has_no.errors(function()
                Bridge.return_bid_card_to_hand("player1", card)
            end)
        end)
    end)

    -- ---------------------------------------------------------------
    -- A SECOND drop into the shared bid zone.
    --
    -- The confirm dialog is module-local (UI_Decision's `_bid_confirm`), not a
    -- pending decision, so a second card dropped in the zone passes every
    -- guard in onObjectEnterZone and overwrites the stored slot. Card A is then
    -- orphaned on the battlefield while still in the player's LOGICAL hand.
    -- Pre-existing, but D12 makes A face-down, so neither player can even
    -- identify the stray.
    -- ---------------------------------------------------------------

    describe("a second card dropped in the shared bid zone", function()
        it("returns the first card to its owner instead of orphaning it face-down", function()
            local a, a_rot, a_moves = make_bid_card({ z = 180, guid = "A" })
            local b = make_bid_card({ z = 180, guid = "B" })
            Bridge.store_bid_card("player1", a)
            Bridge.store_bid_card("player1", b)

            assert.are.equal(b, Bridge._bid_card_objects.player1, "the new bid did not take the slot")
            assert.is_true(
                #a_moves > 0,
                "card A was left sitting on the battlefield, face-down, while still in the player's hand"
            )
            assert.are.equal(0, a_rot[#a_rot].z, "card A went home face-down and is now unidentifiable")
        end)

        it("re-storing the SAME object is a no-op -- a card can re-enter its own zone", function()
            local a, _, a_moves = make_bid_card({ z = 180, guid = "A" })
            Bridge.store_bid_card("player1", a)
            Bridge.store_bid_card("player1", a)
            assert.are.equal(0, #a_moves, "a card that re-entered the zone was thrown back to the hand")
            assert.are.equal(a, Bridge._bid_card_objects.player1)
        end)

        it("does not disturb the OTHER player's stored card", function()
            local a, _, a_moves = make_bid_card({ z = 180, guid = "A" })
            local b = make_bid_card({ z = 180, guid = "B" })
            Bridge.store_bid_card("player1", a)
            Bridge.store_bid_card("player2", b)
            assert.are.equal(0, #a_moves)
            assert.are.equal(a, Bridge._bid_card_objects.player1)
            assert.are.equal(b, Bridge._bid_card_objects.player2)
        end)
    end)
end)

-- =========================================================
-- Bind-point HP-bar initialisation.
--
-- A standee carries its OWN state.health inside the RSS_Model script, and
-- until now no engine path ever wrote it an absolute value -- every call was
-- a delta (HudCompat.modify_health). So the number a model showed when it
-- arrived on the battlefield was whatever it happened to be holding: its
-- baked save state, a previous occupant's leftovers, or a hand click on the
-- mod's own HP-bar onClick handler. Deploy and claim are the two moments the
-- engine decides "this model is now that unit", and they are therefore the
-- only moments it can establish the truth.
--
-- These specs assert the value the bar ENDS on, driven through the real
-- functions -- not that a sync function was called. A model mock that only
-- logged calls would stay green against a converge step that computed the
-- wrong delta, which is the entire failure class here.
-- =========================================================
describe("Bridge bind-point HP-bar initialisation", function()
    local original_getObjectFromGUID
    local original_getAllObjects
    local original_validate

    ---A stateful standee: runs the model script's own health arithmetic, so
    ---assertions can be made on the resulting bar rather than the call log.
    ---Mirrors spec/hud_compat_spec.lua's make_model; kept local because the
    ---two files share no helper module.
    local function make_health_standee(guid, name, current, max)
        local m = { current = current, max = max, calls = {} }
        m.obj = _tts_mock.make_object({
            type = "Custom_Model",
            guid = guid,
            getGUID = function()
                return guid
            end,
            getName = function()
                return name
            end,
            getGMNotes = function()
                return ""
            end,
            getPosition = function()
                return { x = 0, y = 0, z = 0 }
            end,
            setLock = function() end,
            setPosition = function() end,
            setRotation = function() end,
            call = function(fn, params)
                table.insert(m.calls, { fn = fn, params = params })
                if fn == "onSave" then
                    return JSON.encode({ state = { health = { current = m.current, max = m.max } } })
                elseif fn == "ModifyHealth" then
                    m.current = math.max(0, m.current + params.amount)
                elseif fn == "ModifyMaxHealth" then
                    m.max = math.max(0, m.max + params.amount)
                end
            end,
        })
        return m
    end

    local function count_calls(m, fn)
        local n = 0
        for _, c in ipairs(m.calls) do
            if c.fn == fn then
                n = n + 1
            end
        end
        return n
    end

    before_each(function()
        State.init()
        Events.reset()
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_getAllObjects = _G.getAllObjects
        original_validate = Bridge.validate_placement
        Bridge._pool_pending_slots = {}
        -- Real tables through JSON. tts_mock's JSON.decode returns an EMPTY
        -- table for every string, which would make read_health fail and send
        -- every one of these through the blind floor-and-restore path -- the
        -- exact-delta claims below would then never be exercised.
        local store = {}
        local n = 0
        _G.JSON = {
            encode = function(value)
                n = n + 1
                local key = "json#" .. n
                store[key] = value
                return key
            end,
            decode = function(str)
                if type(str) ~= "string" then
                    return nil
                end
                return store[str]
            end,
        }
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        _G.getAllObjects = original_getAllObjects
        Bridge.validate_placement = original_validate
        -- place_unit now allocates a deployed-row slot, and the allocator's
        -- memory is a Bridge global that nothing else in the harness clears.
        -- Leaving a saturated row behind would follow the run into every
        -- LATER example in this file -- the park assertions below are about
        -- which slot came back, so that is not a cosmetic leak.
        -- (Not a cross-FILE leak: busted insulates each spec file and resets
        -- package.loaded, so Bridge is rebuilt per file. Verified with a
        -- two-file probe. This hook is for within-file isolation.)
        Bridge._deployed_card_slots = {}
    end)

    describe("place_unit", function()
        ---Stage one card for a seat and neutralise position validation --
        ---deployment-zone geometry is a different function's contract and is
        ---covered by its own specs.
        ---
        ---`player_key` is a PARAMETER, not a constant, and that is the whole
        ---point: every place_unit example in this file used to stage into
        ---player1 and pass "player1", so the seat was the same literal on
        ---both sides of every assertion. A hardcoded seat inside place_unit
        ---was therefore indistinguishable from a correct one -- see the
        ---player2 park example below for what that let through.
        ---@param card_name string
        ---@param card_guid string|nil
        ---@param player_key string|nil defaults to "player1"
        local function stage(card_name, card_guid, player_key)
            player_key = player_key or "player1"
            State.deploy_state = { staged = { player1 = {}, player2 = {} } }
            table.insert(State.deploy_state.staged[player_key], {
                card_name = card_name,
                card_guid = card_guid,
            })
            Bridge.validate_placement = function()
                return true
            end
        end

        it("sets the dropped standee's bar to the unit's health and max", function()
            -- The model arrives holding the WRONG numbers, which is the
            -- normal case for anything the engine did not put there itself:
            -- a hand-dragged proxy, a model whose bar was clicked, a
            -- redeployed survivor. Herald is 18 HP in CARD_DB.
            local m = make_health_standee("std_h", "Herald of Salvation", 3, 9)
            local card = _tts_mock.make_object({ guid = "card_h" })
            _G.getObjectFromGUID = function(g)
                if g == "std_h" then
                    return m.obj
                elseif g == "card_h" then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_h")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid)
            assert.are.equal("std_h", State.units[r.unit_id].guid, "precondition: the standee is what got bound")
            assert.are.equal(18, m.current, "the bar must read the unit's health, not the model's leftovers")
            assert.are.equal(18, m.max)
        end)

        it("does not touch the model when it already agrees", function()
            local m = make_health_standee("std_h", "Herald of Salvation", 18, 18)
            _G.getObjectFromGUID = function(g)
                if g == "std_h" then
                    return m.obj
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", nil)

            Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.are.equal(0, count_calls(m, "ModifyHealth"))
            assert.are.equal(0, count_calls(m, "ModifyMaxHealth"))
        end)

        it("writes NO health to the physical card when no standee was dropped", function()
            -- With standee_obj nil, unit.guid falls back to the CARD's guid
            -- (bridge.lua's `standee_guid or entry.card_guid`). A card has no
            -- model script, so pushing health at it is a guaranteed miss --
            -- and worse, it makes a unit that HAS no model look like one that
            -- has a healthy one. The bind-point sync must gate on an actual
            -- standee, not on "unit.guid resolves to something".
            local card = make_health_standee("card_only", "Herald of Salvation", 3, 9)
            _G.getObjectFromGUID = function(g)
                if g == "card_only" then
                    return card.obj
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_only")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, nil)

            assert.is_true(r.valid)
            assert.are.equal("card_only", State.units[r.unit_id].guid, "precondition: the card guid is the fallback")
            assert.are.equal(0, count_calls(card, "ModifyHealth"))
            assert.are.equal(0, count_calls(card, "ModifyMaxHealth"))
            assert.are.equal(0, count_calls(card, "onSave"), "a card must not even be probed")
        end)

        -- =========================================================
        -- S40: the park must LIFT a hand-owned card first. A dragged card has
        -- already left the hand zone; a scripted deploy's card_obj has not,
        -- and TTS re-lays a hand-owned card out inside the zone when it is
        -- only setPositionSmooth'd (the doc block on _park_deployed_card, and
        -- the hand branch of take_card_to_deployed_area, already say so).
        -- Measured live 2026-09-14: after a scripted deploy both unit cards
        -- sat at (x, 3.70, -28), INSIDE player1's hand zone, locked, and the
        -- attachment dock 2.5" behind them landed inside the zone too, where
        -- the hand laid it out as a hand card. That was the whole of "CA-45 (dock)".
        -- =========================================================

        it("lifts a HAND-OWNED card out of the hand zone before parking it in the row", function()
            local calls = {}
            local card = _tts_mock.make_object({
                guid = "card_hand",
                setPosition = function(p)
                    table.insert(calls, { "setPosition", p })
                end,
                setPositionSmooth = function(p)
                    table.insert(calls, { "setPositionSmooth", p })
                end,
            })
            local zone = make_mock_hand_zone({ card })
            _G.getObjectFromGUID = function(g)
                if g == "card_hand" then
                    return card
                elseif g == Config.GUIDS.red_hand_zone then
                    return zone
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_hand")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, nil)

            assert.is_true(r.valid)
            assert.are.equal(
                "setPosition",
                calls[1] and calls[1][1],
                "an INSTANT lift comes first -- a smooth move alone is intercepted by the hand zone"
            )
            assert.are.equal("setPositionSmooth", calls[2] and calls[2][1])
            assert.are.same(calls[1][2], calls[2][2], "both aim at the row slot")
        end)

        it("does not lift a card that is already out of the hand -- the drag's own animation is kept", function()
            local calls = {}
            local card = _tts_mock.make_object({
                guid = "card_mat",
                setPosition = function(p)
                    table.insert(calls, { "setPosition", p })
                end,
                setPositionSmooth = function(p)
                    table.insert(calls, { "setPositionSmooth", p })
                end,
            })
            local other = _tts_mock.make_object({ guid = "card_other" })
            -- The zone holds a DIFFERENT card: the hand is non-empty, and
            -- the card being parked is not in it (round-3 review: "in the
            -- hand" and "the hand is non-empty" are different predicates).
            local zone = make_mock_hand_zone({ other })
            _G.getObjectFromGUID = function(g)
                if g == "card_mat" then
                    return card
                elseif g == Config.GUIDS.red_hand_zone then
                    return zone
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_mat")

            Bridge.place_unit("player1", 1, { 3, 1, 3 }, nil)

            assert.are.equal(1, #calls)
            assert.are.equal("setPositionSmooth", calls[1][1])
        end)

        it("reads the hand ZONE, not the seated player -- a bot's colour is never seated", function()
            -- Measured live 2026-09-14: Player["Red"].getHandObjects() DOES
            -- answer for an unseated colour, so this is belt-and-braces, not
            -- a repair -- the predicate consults the zone so it depends on
            -- neither seating nor the Player userdata. A Player that answers
            -- nothing must therefore change nothing.
            local calls = {}
            local card = _tts_mock.make_object({
                guid = "card_bot",
                setPosition = function(p)
                    table.insert(calls, { "setPosition", p })
                end,
                setPositionSmooth = function(p)
                    table.insert(calls, { "setPositionSmooth", p })
                end,
            })
            local zone = make_mock_hand_zone({ card })
            _G.getObjectFromGUID = function(g)
                if g == "card_bot" then
                    return card
                elseif g == Config.GUIDS.red_hand_zone then
                    return zone
                end
                return original_getObjectFromGUID(g)
            end
            _G.Player = setmetatable({}, {
                __index = function()
                    return {
                        getHandObjects = function()
                            return {} -- what TTS answers for an unseated colour
                        end,
                    }
                end,
            })
            stage("Herald of Salvation", "card_bot")

            Bridge.place_unit("player1", 1, { 3, 1, 3 }, nil)

            assert.are.equal("setPosition", calls[1] and calls[1][1], "lifted on the zone's word alone")
        end)

        -- ---------------------------------------------------------------
        -- Parking the deployed card.
        --
        -- The deployed-card row was reachable ONLY by summons. place_unit --
        -- the production deploy path, via Bridge.stage_unit -- touched the
        -- card exactly once, to rename it to match the standee, and never
        -- moved it; stage_unit deliberately leaves it at the drop position.
        -- So after five deploys a player had five unit cards scattered
        -- wherever they happened to have dragged them, which is the live
        -- complaint this row is supposed to answer.
        -- ---------------------------------------------------------------

        ---A physical unit card that records every position/rotation write,
        ---and separately every setName.
        ---
        ---Names go in their own list, NOT into `_moves`: the saturated-row
        ---example asserts `#card._moves == 0`, and the rename happens whether
        ---or not the park does, so folding the two together would make that
        ---assertion pass for the wrong reason.
        local function make_parked_card(guid)
            local moves = {}
            local names = {}
            local locks = {}
            local card = _tts_mock.make_object({
                guid = guid,
                tag = "Card",
                setPosition = function(p)
                    table.insert(moves, { pos = p })
                end,
                setPositionSmooth = function(p)
                    table.insert(moves, { pos = p })
                end,
                setRotation = function(r)
                    table.insert(moves, { rot = r })
                end,
                setName = function(n)
                    table.insert(names, n)
                end,
                setLock = function(v)
                    table.insert(locks, v)
                end,
            })
            card._moves = moves
            card._names = names
            card._locks = locks
            return card
        end

        local function last_of(card, key)
            for i = #card._moves, 1, -1 do
                if card._moves[i][key] then
                    return card._moves[i][key]
                end
            end
            return nil
        end

        it("parks the deployed card in its owner's row, face-up for that seat", function()
            Bridge._deployed_card_slots = {}
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_park", "Herald of Salvation 2", 18, 18)
            local card = make_parked_card("card_park")
            _G.getObjectFromGUID = function(g)
                if g == "std_park" then
                    return m.obj
                elseif g == "card_park" then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_park")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid)
            local pos = last_of(card, "pos")
            assert.is_table(pos, "the deployed card was never moved")
            assert.are.equal(-14, pos.x)
            assert.are.equal(-19.5, pos.z)
            local rot = last_of(card, "rot")
            assert.is_table(rot, "the card was moved but never turned to face its owner")
            assert.are.equal(180, rot.y, "Red reads its cards from the south seat")
            assert.are.equal(0, rot.z, "z = 0 is face-UP; a face-down deployed card is unreadable")
            assert.are.same({ true }, card._locks, "the parked card was left unlocked in a live-object lane")
        end)

        it("parks player2's card at THAT seat's base and rotation, not player1's", function()
            -- THE seat-blindness example. Every other place_unit assertion in
            -- this file passes "player1" AND stages into player1, so the seat
            -- is the same literal on both sides and place_unit could read it
            -- off a constant without anything noticing. Two mutations lived
            -- in that gap: `Bridge._deployed_card_target("player1")` /
            -- `DEPLOYED_CARD_ROTATIONS["player1"]` hardcoded, and a player2
            -- rotation of { 0, 180, 180 } (upside-down AND face-down).
            --
            -- In game the first one stamps a player2 card's GUID into
            -- Bridge._deployed_card_slots.player1, where the ledger prune
            -- (u.owner == player_key) never matches it: the slot is freed on
            -- Red's next deploy, Red's next card is dealt on top of Blue's,
            -- TTS merges the two into a Deck and both card_guids are
            -- stranded. Which is why the ledger is asserted here too, not
            -- just the landing coordinates.
            --
            -- BOTH seats' ledgers are seeded empty rather than left absent, so
            -- a seat-blind place_unit fails on the coordinates it got wrong
            -- rather than on an incidental "index a nil table" three lines
            -- later. The diagnosis should be the assertion, not the crash.
            Bridge._deployed_card_slots = { player1 = {}, player2 = {} }
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_park_p2", "Herald of Salvation 2", 18, 18)
            local card = make_parked_card("card_park_p2")
            _G.getObjectFromGUID = function(g)
                if g == "std_park_p2" then
                    return m.obj
                elseif g == "card_park_p2" then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_park_p2", "player2")

            local r = Bridge.place_unit("player2", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid)
            local pos = last_of(card, "pos")
            assert.is_table(pos, "the deployed card was never moved")
            assert.are.equal(14, pos.x, "player2's row starts at x = +14; -14 is Red's base")
            assert.are.equal(19.5, pos.z, "player2's row is at z = +19.5, in front of the north seat")
            local rot = last_of(card, "rot")
            assert.is_table(rot, "the card was moved but never turned to face its owner")
            assert.are.equal(0, rot.y, "Blue reads its cards from the north seat; y = 180 is Red's")
            assert.are.equal(0, rot.z, "z = 0 is face-UP; a face-down deployed card is unreadable")
            assert.are.equal(
                "card_park_p2",
                (Bridge._deployed_card_slots.player2 or {})[0],
                "Blue's slot was not booked against Blue's ledger"
            )
            assert.is_nil(
                (Bridge._deployed_card_slots.player1 or {})[0],
                "Blue's card booked a slot in RED's ledger -- the merged-Deck path"
            )
        end)

        it("renames the parked card to the standee's full name", function()
            -- The rename is what makes two copies of one card tellable apart
            -- once they are shoulder to shoulder in the row ("Citadel
            -- Crossbowman 1" vs "... 2"); the engine keeps the binding via
            -- card_guid, so nothing else fails if the rename is dropped and
            -- the row just becomes twelve identically-named cards. It was
            -- unpinned: deleting the setName call from place_unit left the
            -- whole suite green.
            Bridge._deployed_card_slots = {}
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_name", "Herald of Salvation 2", 18, 18)
            local card = make_parked_card("card_name")
            _G.getObjectFromGUID = function(g)
                if g == "std_name" then
                    return m.obj
                elseif g == "card_name" then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_name")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid)
            assert.are.same(
                { "Herald of Salvation 2" },
                card._names,
                "the parked card kept the generic card name instead of the standee's"
            )
        end)

        it("steps the second deploy one slot along instead of stacking it on the first", function()
            -- Two deploys in a row is the ordinary case, and two cards on one
            -- slot is the merged Deck that strands both card_guids.
            Bridge._deployed_card_slots = {}
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_park2", "Herald of Salvation 2", 18, 18)
            local first = make_parked_card("card_park_a")
            local second = make_parked_card("card_park_b")
            _G.getObjectFromGUID = function(g)
                if g == "std_park2" then
                    return m.obj
                elseif g == "card_park_a" then
                    return first
                elseif g == "card_park_b" then
                    return second
                end
                return original_getObjectFromGUID(g)
            end

            stage("Herald of Salvation", "card_park_a")
            Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)
            stage("Herald of Salvation", "card_park_b")
            Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            local first_pos, second_pos = last_of(first, "pos"), last_of(second, "pos")
            assert.is_table(first_pos, "the first deployed card was never moved")
            assert.is_table(second_pos, "the second deployed card was never moved")
            assert.are.equal(-14, first_pos.x)
            assert.are.equal(-11.5, second_pos.x)
        end)

        it("leaves the card exactly where it lies when the row is full", function()
            -- Saturation has no good answer, only an honest one. The
            -- allocator returns nil and the card stays put -- unlike the
            -- { 0, 1.05, 0 } fallback Bridge.deploy_unit carries, which drops
            -- it in the middle of the battlefield.
            Bridge._deployed_card_slots = { player1 = {} }
            for slot = 0, 11 do
                Bridge._deployed_card_slots.player1[slot] = true
            end
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_full", "Herald of Salvation 2", 18, 18)
            local card = make_parked_card("card_full")
            _G.getObjectFromGUID = function(g)
                if g == "std_full" then
                    return m.obj
                elseif g == "card_full" then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_full")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid, "a full row must not block the deploy itself")
            assert.are.equal(0, #card._moves, "a saturated row must not move the card anywhere")
        end)

        it("SAYS SO when the row is full, naming the seat, the cap and the card", function()
            -- Leaving the card where it lies is the honest degradation, but it
            -- is indistinguishable from the bug the row was built to fix: the
            -- player sees "player1 deploys X" in the chat, on_unit_deployed
            -- fires, and their card just sits wherever they dropped it. That
            -- was the original live complaint, and capping the row at twelve
            -- slots reintroduced it at unit 13 with no warning at all.
            --
            -- Red's tray alone holds 17 named standees and a two-seeker unpack
            -- places 27 models, so twelve IS exceedable in a normal game.
            local printed = {}
            _G.printToAll = function(msg)
                table.insert(printed, tostring(msg))
            end
            Bridge._deployed_card_slots = { player1 = {} }
            for slot = 0, 11 do
                Bridge._deployed_card_slots.player1[slot] = true
            end
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_warn", "Herald of Salvation 2", 18, 18)
            local card = make_parked_card("card_warn")
            _G.getObjectFromGUID = function(g)
                if g == "std_warn" then
                    return m.obj
                elseif g == "card_warn" then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_warn")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid)
            assert.are.equal(0, #card._moves, "precondition: a saturated row must not park the card")
            local warned = false
            for _, msg in ipairs(printed) do
                if
                    msg:find("player1", 1, true)
                    and msg:find("12", 1, true)
                    and msg:find("row is full", 1, true)
                    and msg:find("Herald of Salvation", 1, true)
                then
                    warned = true
                end
            end
            assert.is_true(warned, "the row saturated in silence; printed = " .. table.concat(printed, " | "))
        end)

        it("names the HAND BAR when the saturated row leaves a hand-owned card behind", function()
            -- S40 round 3: for a scripted deploy the card lies in the hand bar,
            -- and Bridge.stage_unit has already removed it from the engine's
            -- hand -- "left where it lies" would announce a tidy degradation
            -- while the table shows a card the engine does not have.
            local printed = {}
            _G.printToAll = function(msg)
                table.insert(printed, tostring(msg))
            end
            Bridge._deployed_card_slots = { player1 = {} }
            for slot = 0, 11 do
                Bridge._deployed_card_slots.player1[slot] = true
            end
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_warn2", "Herald of Salvation 2", 18, 18)
            local card = make_parked_card("card_warn2")
            local zone = make_mock_hand_zone({ card })
            _G.getObjectFromGUID = function(g)
                if g == "std_warn2" then
                    return m.obj
                elseif g == "card_warn2" then
                    return card
                elseif g == Config.GUIDS.red_hand_zone then
                    return zone
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_warn2")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid)
            local said = false
            for _, msg in ipairs(printed) do
                if msg:find("left in the hand bar", 1, true) then
                    said = true
                end
            end
            assert.is_true(said, "printed = " .. table.concat(printed, " | "))
        end)

        it("does NOT cry row-full on an ordinary park", function()
            -- The other half of the assertion above: a warning that always
            -- fires is not a warning. Without this, an unconditional print
            -- satisfies the saturated-row example and the player is told the
            -- row is full on every single deploy.
            local printed = {}
            _G.printToAll = function(msg)
                table.insert(printed, tostring(msg))
            end
            Bridge._deployed_card_slots = {}
            _G.getAllObjects = function()
                return {}
            end
            local m = make_health_standee("std_quiet", "Herald of Salvation 2", 18, 18)
            local card = make_parked_card("card_quiet")
            _G.getObjectFromGUID = function(g)
                if g == "std_quiet" then
                    return m.obj
                elseif g == "card_quiet" then
                    return card
                end
                return original_getObjectFromGUID(g)
            end
            stage("Herald of Salvation", "card_quiet")

            local r = Bridge.place_unit("player1", 1, { 3, 1, 3 }, m.obj)

            assert.is_true(r.valid)
            assert.is_table(last_of(card, "pos"), "precondition: this deploy must actually have parked")
            for _, msg in ipairs(printed) do
                assert.is_nil(msg:find("row is full", 1, true), "a successful park announced a full row: " .. msg)
            end
        end)
    end)

    describe("claim_standee_for_card", function()
        it("sets the claimed model's bar to the card it now represents", function()
            -- The claim's whole job is "this model is now that card". A model
            -- left over from a bigger unit -- or simply a different card's
            -- model claimed as a stand-in, which the claim scan explicitly
            -- permits -- otherwise keeps the wrong statline forever and every
            -- later delta is offset by the difference.
            local m = make_health_standee("cc_claim", "Citadel Crossbowman", 2, 20)
            _G.getAllObjects = function()
                return { m.obj }
            end

            local got
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 4, 1.1, -6 }, function(ok)
                got = ok
            end)

            assert.is_true(got, "precondition: the claim succeeded")
            assert.are.equal(8, m.current, "Citadel Crossbowman is 8 HP in CARD_DB")
            assert.are.equal(8, m.max)
        end)

        it("sets the bar on the pool-fallback path too", function()
            -- Same guarantee, other exit. A model straight out of the
            -- Miniature Pool usually carries its own card's numbers, but a
            -- name alias or a wrong-pool take does not, and the Deck-Importer
            -- player reaches the table ONLY through this path.
            local m = make_health_standee("pool_cc", "Citadel Crossbowman 2", 5, 30)
            _G.getAllObjects = function()
                return {}
            end
            local pool = _tts_mock.make_object({
                type = "Bag",
                guid = Config.GUIDS.miniature_pool,
                getObjects = function()
                    return { { guid = "pool_cc", name = "Citadel Crossbowman 2" } }
                end,
                takeObject = function(params)
                    if params and params.callback_function then
                        params.callback_function(m.obj)
                    end
                    return m.obj
                end,
            })
            _G.getObjectFromGUID = function(g)
                if g == Config.GUIDS.miniature_pool then
                    return pool
                end
                return original_getObjectFromGUID(g)
            end

            local got
            Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 4, 1.1, -6 }, function(ok)
                got = ok
            end)

            assert.is_true(got, "precondition: the pool fallback produced a model")
            assert.are.equal(8, m.current)
            assert.are.equal(8, m.max)
        end)

        it("leaves the bar alone for a card with no health in CARD_DB", function()
            -- Nothing invents a number. A claim for a name the database does
            -- not carry a statline for still places the model; it just does
            -- not pretend to know what the bar should read.
            local m = make_health_standee("nb_claim", "NoStatsToken", 4, 4)
            _G.getAllObjects = function()
                return { m.obj }
            end
            local saved = CARD_DB["NoStatsToken"]
            CARD_DB["NoStatsToken"] = { card_type = "unit", name = "NoStatsToken" }

            local got
            Bridge.claim_standee_for_card("NoStatsToken", "player1", { 4, 1.1, -6 }, function(ok)
                got = ok
            end)
            CARD_DB["NoStatsToken"] = saved

            assert.is_true(got)
            assert.are.equal(0, count_calls(m, "ModifyHealth"))
            assert.are.equal(4, m.current)
        end)
    end)
end)

-- =========================================================
-- Bridge.take_card_to_deployed_area (S25 Stage D, gap 2 -- card half)
--
-- Spells._deploy_unit never set `unit.card_guid`, so every summoned unit's
-- physical card stayed wherever it was: Combat.process_defeat's
-- move_card_to_discard / move_card_to_banish / move_card_to_seeker_zone all
-- take a card_guid and no-op on nil. This is the primitive that gives a
-- summon a real card object to bind.
--
-- Three sources, because the seven _deploy_unit call sites measurably use
-- three (grep `_deploy_unit`):
--   hand    -- dimension_breach, answer_the_call, decree_of_valcaris,
--              deadly_bargain, mind_harvest (the opponent's hand; owner ==
--              opponent). There is no soul_swap resolver -- grep _resolvers.
--   deck    -- duplicate (Phases._remove_from_deck pulled the logical copy)
--   discard -- back_for_more (spells_swift)
-- `source` is a HARD restriction, not a preference: a player holding a
-- second copy of the same card in hand must not have it stolen by a
-- deck-sourced summon.
-- =========================================================

describe("Bridge.take_card_to_deployed_area", function()
    local original_getObjectFromGUID
    local original_getAllObjects

    before_each(function()
        State.init()
        Events.reset()
        Bridge._deck_objects = {}
        Bridge._deck_guids = { player1 = nil, player2 = nil }
        -- The slot allocator remembers what it handed out; without this reset
        -- each test starts one slot further along than the last.
        Bridge._deployed_card_slots = {}
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_getAllObjects = _G.getAllObjects
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        -- Several tests below install their own table scan. Restoring it is
        -- load-bearing now that the slot allocator reads getAllObjects: a
        -- leaked discard-pile scan would put phantom cards in the row.
        _G.getAllObjects = original_getAllObjects
    end)

    ---A physical card that records every position/rotation write in order, so
    ---a spec can assert on the SEQUENCE (the hand-zone lift-out is an instant
    ---setPosition followed by a smooth move -- asserting only the final
    ---resting place cannot tell the two apart).
    local function make_card(guid, name)
        local moves = {}
        local card = _tts_mock.make_object({
            guid = guid,
            tag = "Card",
            getName = function()
                return name
            end,
            getData = function()
                return {}
            end,
            getPosition = function()
                return { x = 0, y = 1, z = 0 }
            end,
            setPosition = function(p)
                table.insert(moves, { kind = "instant", pos = p })
            end,
            setPositionSmooth = function(p)
                table.insert(moves, { kind = "smooth", pos = p })
            end,
            setRotation = function(r)
                table.insert(moves, { kind = "rotate", rot = r })
            end,
            setLock = function() end,
        })
        card._moves = moves
        return card
    end

    ---Put `cards` in player1's (Red) TTS hand zone.
    local function seat_hand(cards)
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return {
                    color = color,
                    getHandObjects = function()
                        if color == "Red" then
                            return cards
                        end
                        return {}
                    end,
                }
            end,
        })
    end

    ---Return the last position written to a card, whatever the write kind.
    local function final_pos(card)
        for i = #card._moves, 1, -1 do
            if card._moves[i].pos then
                return card._moves[i].pos
            end
        end
        return nil
    end

    local function last_rotation(card)
        for i = #card._moves, 1, -1 do
            if card._moves[i].rot then
                return card._moves[i].rot
            end
        end
        return nil
    end

    it("takes the named card out of the owner's hand zone and parks it in the deployed-card area", function()
        local card = make_card("handcard01", "Disgraced Kinship")
        seat_hand({ make_card("other01", "Dead-at-Arms"), card })

        local got = {}
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function(ok, guid, detail)
            got = { ok = ok, guid = guid, detail = detail }
        end)

        assert.is_true(got.ok)
        assert.are.equal("handcard01", got.guid)
        local pos = final_pos(card)
        assert.is_table(pos)
        -- DEPLOYED_CARD_POSITIONS.player1 = { -14, 1.05, -19.5, dir = 1 }. The
        -- row sits BELOW the battlefield in front of Red's seat and grows from
        -- that player's left (+x for the seat facing +z), so slot 0 is the
        -- leftmost card rather than the one nearest the deck column.
        assert.are.equal(-14, pos.x)
        assert.are.equal(-19.5, pos.z)
    end)

    it("lifts a hand card clear with an INSTANT setPosition before any smooth move", function()
        -- Live quirk (bridge.lua, Spelleater discard 2026-05-16): a hand-zone
        -- owned card is auto-arranged by TTS, so a bare setPositionSmooth is
        -- intercepted and the card snaps back into its slot. Asserting only
        -- the destination cannot see that -- the ORDER of the two writes is
        -- the whole fix.
        local card = make_card("handcard02", "Disgraced Kinship")
        seat_hand({ card })

        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function() end)

        local kinds = {}
        for _, m in ipairs(card._moves) do
            if m.kind == "instant" or m.kind == "smooth" then
                table.insert(kinds, m.kind)
            end
        end
        assert.is_true(#kinds >= 1, "the card was never moved at all")
        assert.are.equal("instant", kinds[1])
    end)

    it("orients the card so its text reads right-side-up for its owner's seat", function()
        local red = make_card("handcard03", "Disgraced Kinship")
        seat_hand({ red })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function() end)
        local rot = last_rotation(red)
        assert.is_table(rot)
        assert.are.equal(180, rot.y)
        -- z = 0 is face-UP. A face-down deployed card is unreadable.
        assert.are.equal(0, rot.z)
    end)

    it("stacks each deployed card one slot further along than the last", function()
        -- Two summons in a row. The slot is allocated against what is PARKED,
        -- so the second lands one DEPLOYED_CARD_OFFSET past the first --
        -- regardless of how many units either player happens to own.
        State.add_test_unit({ unit_id = "own1", owner = "player1" })
        State.add_test_unit({ unit_id = "own2", owner = "player1" })
        State.add_test_unit({ unit_id = "own3", owner = "player1" })
        State.add_test_unit({ unit_id = "enemy1", owner = "player2" })

        local first = make_card("handcard04", "Disgraced Kinship")
        seat_hand({ first })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function(_, guid)
            State.units["own1"].card_guid = guid
        end)
        assert.are.equal(-14, final_pos(first).x)

        local second = make_card("handcard05", "Disgraced Kinship")
        seat_hand({ second })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function(_, guid)
            State.units["own2"].card_guid = guid
        end)
        assert.are.equal(-14 + 2.5, final_pos(second).x)
    end)

    -- ---------------------------------------------------------------
    -- The slot allocator (S25 Stage D round-2 BLOCKER)
    --
    -- The slot used to be `owned unit count - 1`. That count FALLS when a
    -- unit dies and RISES again on the next summon, while the cards already
    -- parked in the area do not move -- so a death-then-summon cycle handed
    -- out an occupied slot, TTS merged the two cards into a Deck, and both
    -- units' card_guid stopped resolving. Combat.process_defeat's
    -- move_card_to_discard then silently no-opped for BOTH, stranding both
    -- physical cards forever: the merged Deck sits 3.0 from the discard slot,
    -- outside that scanner's 2.0 tolerance, so nothing can find it again.
    -- ---------------------------------------------------------------

    it("does not reuse a slot after a death-then-summon cycle drops the unit count", function()
        -- Reviewer's measured scenario. player1 owns one normally-deployed
        -- unit A whose card rests where the player dropped it, NOT in the
        -- deployed area. Summon D (count 2 -> old slot 1), kill A (count 1),
        -- summon E (count 2 -> old slot 1 AGAIN, on top of D).
        State.add_test_unit({ unit_id = "A", owner = "player1" })
        State.units["A"].card_guid = "cardA"

        local d_card = make_card("cardD", "Disgraced Kinship")
        seat_hand({ d_card })
        State.add_test_unit({ unit_id = "D", owner = "player1" })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function(_, guid)
            State.units["D"].card_guid = guid
        end)

        -- A is defeated: combat.lua removes the State.units entry.
        State.units["A"] = nil

        local e_card = make_card("cardE", "Disgraced Kinship")
        seat_hand({ e_card })
        State.add_test_unit({ unit_id = "E", owner = "player1" })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function(_, guid)
            State.units["E"].card_guid = guid
        end)

        local d_pos, e_pos = final_pos(d_card), final_pos(e_card)
        assert.is_table(d_pos)
        assert.is_table(e_pos)
        assert.is_not.equal(
            d_pos.x,
            e_pos.x,
            "two summoned cards landed on the same slot -- TTS merges them into a Deck"
        )
        assert.are.equal(-14, d_pos.x)
        assert.are.equal(-11.5, e_pos.x)
    end)

    it("steps past a slot a card is already resting on, even one no unit owns", function()
        -- A merged Deck, a card whose unit was never bound, a card a player
        -- dragged there by hand: State knows about none of them, and dropping
        -- a second card on top is what creates the stranded pile.
        local squatter = _tts_mock.make_object({
            guid = "squatter01",
            tag = "Deck",
            getPosition = function()
                return { x = -14, y = 1.05, z = -19.5 }
            end,
        })
        _G.getAllObjects = function()
            return { squatter }
        end

        local card = make_card("handcard06", "Disgraced Kinship")
        seat_hand({ card })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function() end)

        assert.are.equal(-11.5, final_pos(card).x)
    end)

    it("frees the slot again once the card that held it has left the area", function()
        local card = make_card("handcard07", "Disgraced Kinship")
        seat_hand({ card })
        State.add_test_unit({ unit_id = "u1", owner = "player1" })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function(_, guid)
            State.units["u1"].card_guid = guid
        end)
        assert.are.equal(-14, final_pos(card).x)

        -- Defeat: State entry gone, physical card moved to the discard, so
        -- neither the memory nor the table scan still sees it.
        State.units["u1"] = nil

        local later = make_card("handcard08", "Disgraced Kinship")
        seat_hand({ later })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function() end)
        assert.are.equal(-14, final_pos(later).x, "the emptied slot 0 must be reusable")
    end)

    it("keeps a slot reserved while its take is still in flight", function()
        -- The deck source waits on takeObject. Until that callback fires the
        -- card has not moved, so the table scan cannot see it -- a scan-only
        -- allocator would hand the same slot to a summon resolving in the
        -- same frame.
        local pending = {}
        local deck = _tts_mock.make_object({
            guid = "deck0003",
            type = "Deck",
            getPosition = function()
                return { x = 17, y = 1.05, z = -13 }
            end,
            getData = function()
                return { ContainedObjects = { { GUID = "indeck03", Nickname = "Disgraced Kinship" } } }
            end,
            takeObject = function(params)
                -- callback_function deliberately NOT fired: this is the frame
                -- in which TTS has not spawned the card yet.
                table.insert(pending, params)
                return _tts_mock.make_object({ guid = "indeck03" })
            end,
        })
        Bridge.set_deck_object("player1", deck)
        _G.getObjectFromGUID = function(g)
            if g == "deck0003" then
                return deck
            end
            return original_getObjectFromGUID(g)
        end

        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "deck", function() end)
        assert.are.equal(1, #pending, "the deck take never started")
        assert.are.equal(-14, pending[1].position.x)

        local card = make_card("handcard10", "Disgraced Kinship")
        seat_hand({ card })
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", function() end)
        assert.are.equal(-11.5, final_pos(card).x, "the in-flight slot 0 was handed out twice")
    end)

    it("finds a loose card sitting on the discard pile when the source is the discard", function()
        local card = make_card("discardcard01", "Disgraced Kinship")
        -- DISCARD_POSITIONS.player1 = { 20, 1.05, -13 }
        card.getPosition = function()
            return { x = 20, y = 1.05, z = -13 }
        end
        local decoy = make_card("decoy01", "Dead-at-Arms")
        decoy.getPosition = function()
            return { x = 20, y = 1.05, z = -13 }
        end
        _G.getAllObjects = function()
            return { decoy, card }
        end

        local got = {}
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "discard", function(ok, guid)
            got = { ok = ok, guid = guid }
        end)

        assert.is_true(got.ok)
        assert.are.equal("discardcard01", got.guid)
        assert.is_nil(final_pos(decoy), "the decoy card must not be touched")
        local pos = final_pos(card)
        assert.are.equal(-14, pos.x)
        assert.are.equal(-19.5, pos.z)
    end)

    it("pulls the card out of a STACKED discard by GUID when the pile has merged into a Deck", function()
        -- Two or more cards dropped on the same slot merge into a Deck
        -- object; the loose-Card branch above cannot see inside one.
        local taken = make_card("takenfromdiscard01", "Disgraced Kinship")
        local take_args
        local pile = _tts_mock.make_object({
            guid = "discardpile01",
            tag = "Deck",
            getPosition = function()
                return { x = 20, y = 1.2, z = -13 }
            end,
            getData = function()
                return {
                    ContainedObjects = {
                        { GUID = "inpile01", Nickname = "Dead-at-Arms" },
                        { GUID = "inpile02", Nickname = "Disgraced Kinship" },
                    },
                }
            end,
            takeObject = function(args)
                take_args = args
                if args and type(args.callback_function) == "function" then
                    args.callback_function(taken)
                end
                return taken
            end,
        })
        _G.getAllObjects = function()
            return { pile }
        end

        local got = {}
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "discard", function(ok, guid)
            got = { ok = ok, guid = guid }
        end)

        assert.is_table(take_args)
        assert.are.equal("inpile02", take_args.guid)
        assert.is_true(got.ok)
        assert.are.equal("takenfromdiscard01", got.guid)
    end)

    it("reads the taken card's GUID off takeObject's CALLBACK object, never the synchronous return", function()
        -- D-1 and D-2 both measured this independently tonight: 160 of the
        -- 552 model objects in the save share a GUID with another object, and
        -- TTS reassigns on spawn -- so a GUID captured off the synchronous
        -- return can resolve to nothing, or to the wrong twin.
        local cb_card = make_card("realguid01", "Disgraced Kinship")
        local decoy_return = make_card("staleguid99", "Disgraced Kinship")
        local deck = _tts_mock.make_object({
            guid = "deck0001",
            type = "Deck",
            getPosition = function()
                return { x = 17, y = 1.05, z = -13 }
            end,
            getData = function()
                return { ContainedObjects = { { GUID = "indeck01", Nickname = "Disgraced Kinship" } } }
            end,
            takeObject = function(args)
                if args and type(args.callback_function) == "function" then
                    args.callback_function(cb_card)
                end
                -- A DIFFERENT object comes back synchronously.
                return decoy_return
            end,
        })
        Bridge.set_deck_object("player1", deck)
        _G.getObjectFromGUID = function(g)
            if g == "deck0001" then
                return deck
            end
            if g == "realguid01" then
                -- Not resolvable in this frame -- real TTS gives no guarantee
                -- a freshly spawned card is. The implementation must use the
                -- object it was handed, not re-resolve the GUID.
                return nil
            end
            return original_getObjectFromGUID(g)
        end

        local got = {}
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "deck", function(ok, guid)
            got = { ok = ok, guid = guid }
        end)

        assert.is_true(got.ok)
        assert.are.equal("realguid01", got.guid)
        assert.is_not.equal("staleguid99", got.guid)
    end)

    it("takes the DECK copy even when the player is holding a second copy in hand", function()
        -- The Duplicate correctness case. Duplicate removes the logical copy
        -- from the deck (Phases._remove_from_deck); if the physical take
        -- grabbed the hand copy instead, the player would silently lose a
        -- card out of their hand and the deck would keep a phantom.
        local hand_copy = make_card("handcopy01", "Disgraced Kinship")
        seat_hand({ hand_copy })
        local deck_copy = make_card("deckcopy01", "Disgraced Kinship")
        local take_called = false
        local deck = _tts_mock.make_object({
            guid = "deck0002",
            type = "Deck",
            getPosition = function()
                return { x = 17, y = 1.05, z = -13 }
            end,
            getData = function()
                return { ContainedObjects = { { GUID = "indeck02", Nickname = "Disgraced Kinship" } } }
            end,
            takeObject = function(args)
                take_called = true
                if args and type(args.callback_function) == "function" then
                    args.callback_function(deck_copy)
                end
                return deck_copy
            end,
        })
        Bridge.set_deck_object("player1", deck)
        _G.getObjectFromGUID = function(g)
            if g == "deck0002" then
                return deck
            end
            return original_getObjectFromGUID(g)
        end

        local got = {}
        Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "deck", function(ok, guid)
            got = { ok = ok, guid = guid }
        end)

        assert.is_true(take_called, "the deck was never asked for the card")
        assert.are.equal("deckcopy01", got.guid)
        assert.is_nil(final_pos(hand_copy), "the hand copy must never be touched by a deck-sourced take")
    end)

    it("reports failure with a reason -- and never throws -- when no physical card exists anywhere", function()
        seat_hand({})
        _G.getAllObjects = function()
            return {}
        end

        local calls = 0
        local got = {}
        local ok_call = pcall(function()
            Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", nil, function(ok, guid, detail)
                calls = calls + 1
                got = { ok = ok, guid = guid, detail = detail }
            end)
        end)

        assert.is_true(ok_call, "take_card_to_deployed_area must never raise")
        assert.is_false(got.ok)
        assert.is_nil(got.guid)
        assert.is_string(got.detail)
        assert.are.equal(1, calls)
    end)

    it("survives a fully faulted TTS -- every accessor throwing -- and still resolves exactly once", function()
        _G.Player = setmetatable({}, {
            __index = function()
                error("Player is gone")
            end,
        })
        _G.getAllObjects = function()
            error("getAllObjects is gone")
        end
        _G.getObjectFromGUID = function()
            error("getObjectFromGUID is gone")
        end

        local calls = 0
        local last_ok
        local ok_call = pcall(function()
            Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", nil, function(ok)
                calls = calls + 1
                last_ok = ok
            end)
        end)

        assert.is_true(ok_call)
        assert.are.equal(1, calls)
        assert.is_false(last_ok)
    end)

    it("refuses a player_key with no deployed-card area rather than dropping the card at the origin", function()
        local got = {}
        Bridge.take_card_to_deployed_area("player9", "Disgraced Kinship", "hand", function(ok, guid, detail)
            got = { ok = ok, guid = guid, detail = detail }
        end)
        assert.is_false(got.ok)
        assert.is_string(got.detail)
    end)

    it("passes the ALLOCATOR's own reason through, rather than collapsing all three into one string", function()
        -- The example above is satisfied by any string at all, which is
        -- precisely how the collapse survived: this used to answer every
        -- refusal with "no deployed-card area for X" -- a claim that the row
        -- does not exist, when the usual truth is that it is full.
        --
        -- The one caller that reads this, Spells._bind_summoned_card, only
        -- beacons when the pcall THROWS. A false return was therefore
        -- completely silent: card_guid never got set, and Combat.process_defeat
        -- then returned on the nil guid and left the unit's card on the table
        -- for the rest of the game. The detail string is the only diagnosis
        -- anyone gets, so it has to be the true one.
        local function detail_for(player_key)
            local got
            Bridge.take_card_to_deployed_area(player_key, "Disgraced Kinship", "hand", function(ok, guid, why)
                got = { ok = ok, guid = guid, why = why }
            end)
            assert.is_false(got.ok)
            assert.is_nil(got.guid)
            return got.why
        end

        assert.are.equal("no row for player9", detail_for("player9"))

        Bridge._deployed_card_slots = { player1 = {} }
        for slot = 0, 11 do
            Bridge._deployed_card_slots.player1[slot] = true
        end
        _G.getAllObjects = function()
            return {}
        end
        assert.are.equal("row full", detail_for("player1"))

        Bridge._deployed_card_slots = {}
        Bridge.DEPLOYED_CARD_POSITIONS = { player1 = { 17, 1.05, -19.5, dir = 1 } }
        assert.are.equal("slot inside standee tray", detail_for("player1"))
    end)

    it("does not move a SECOND card when the caller's own callback throws", function()
        -- The scanners run under a pcall, so a callback that raises inside
        -- `finish` looks to the loop exactly like "this source found nothing".
        -- Without the resolved-latch check the loop then walks on to the next
        -- source and moves a second physical card for the same unit -- and the
        -- caller, whose callback already fired once, never learns of it.
        local hand_card = make_card("throwhand01", "Disgraced Kinship")
        seat_hand({ hand_card })
        local discard_card = make_card("throwdiscard01", "Disgraced Kinship")
        discard_card.getPosition = function()
            return { x = 20, y = 1.05, z = -13 }
        end
        _G.getAllObjects = function()
            return { discard_card }
        end

        local calls = 0
        local ok_call = pcall(function()
            Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", nil, function()
                calls = calls + 1
                error("the caller's callback blew up")
            end)
        end)

        assert.is_true(ok_call, "the throw must not escape the primitive")
        assert.are.equal(1, calls)
        assert.is_not_nil(final_pos(hand_card))
        assert.is_nil(final_pos(discard_card), "a second card was moved for the same unit")
    end)

    it("tolerates a nil callback", function()
        seat_hand({ make_card("handcard09", "Disgraced Kinship") })
        assert.has_no.errors(function()
            Bridge.take_card_to_deployed_area("player1", "Disgraced Kinship", "hand", nil)
        end)
    end)
end)

-- =========================================================
-- Bridge._deployed_card_target
--
-- The row's geometry, seat by seat. It used to live beside each player's deck
-- column (x = +/-20, z = +/-10) and march AWAY from the table centre, with the
-- direction derived from the sign of the base. That derivation is gone: the
-- row now sits BELOW the battlefield in front of its owner's seat
-- (z = -/+19.5) and grows from that player's LEFT, which is +x for Red (who
-- faces +z) and -x for Blue -- two seats whose bases are x = -14 and x = +14
-- but whose directions are +1 and -1, a pairing no sign-of-base rule can
-- express. Each base therefore carries its own `dir`.
--
-- The row is bounded on the far side by the reserve standee tray, whose
-- geometry is Bridge.STANDEE_POOL_GRID: Red's runs x = 16.5 .. 29 and Blue's
-- runs x = -16.5 .. -29 -- a mirror through the ORIGIN, not in z -- both with
-- rows at |z| = 17, 19.5, 22, 24.5. One of those rows shares a z-line with the
-- deployed row exactly, so nothing but the x cap keeps cards out of it, and
-- the single math.abs comparison that fences both racks must stay symmetric.
-- =========================================================

describe("Bridge._deployed_card_target", function()
    local original_getAllObjects
    local original_bases

    before_each(function()
        State.init()
        Bridge._deployed_card_slots = {}
        original_getAllObjects = _G.getAllObjects
        _G.getAllObjects = function()
            return {}
        end
        original_bases = Bridge.DEPLOYED_CARD_POSITIONS
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
        Bridge.DEPLOYED_CARD_POSITIONS = original_bases
    end)

    ---A card resting at (x, z) that the allocator's table scan will see.
    local function resting_card(guid, x, z, tag)
        return _tts_mock.make_object({
            guid = guid,
            tag = tag or "Card",
            getPosition = function()
                return { x = x, y = 1.05, z = z }
            end,
        })
    end

    ---The reserve standee tray's inner edge, on BOTH sides of the table.
    ---
    ---Bridge.STANDEE_POOL_GRID is the in-file source of truth for where the
    ---trays are, and it says player1 = { start = { 16.5, 1.1, -17 }, dx = 2.5 }
    ---and player2 = { start = { -16.5, 1.1, 17 }, dx = -2.5 }. Blue's tray is
    ---therefore a mirror THROUGH THE ORIGIN, not in z alone: it runs from
    ---x = -16.5 out to -29, on the NEGATIVE x side. (setup.lua's MODEL_CONFIG
    ---agrees, and so does every Blue reserve model in the shipped save.)
    ---
    ---That is why the keep-out is `math.abs(target.x) + half a card body`
    ---against ONE number and why the |x| symmetry is DELIBERATE: one line at
    ---16.5 fences both racks. A sign-aware "simplification" to
    ---`target.x >= 16.5` hands player2 a target at x = -18, inside Blue's own
    ---rack -- see the mis-set-base example below, whose player2 = -18 stanza
    ---is what pins it.
    ---
    ---One tray row per seat shares the deployed row's z EXACTLY (|z| = 19.5),
    ---so x is the only separation there is.
    local RESERVE_TRAY_MIN_X = 16.5

    ---Claim `n` consecutive slots for `player_key` and report the x of each.
    ---A nil target (row saturated) STOPS the walk instead of faulting, so a
    ---row that runs short shows up as a length mismatch rather than an
    ---index-a-nil crash three lines from the thing under test.
    local function walk_row(player_key, n)
        local xs = {}
        for i = 1, n do
            local target, slot = Bridge._deployed_card_target(player_key)
            if not target then
                break
            end
            table.insert(xs, target.x)
            Bridge._deployed_card_slots[player_key][slot] = "card" .. i
            State.add_test_unit({ unit_id = player_key .. "_u" .. i, owner = player_key })
            State.units[player_key .. "_u" .. i].card_guid = "card" .. i
        end
        return xs
    end

    it("pins the shipped base of each seat's row, direction included", function()
        -- The one place the measured table geometry is written down as an
        -- assertion. z = -/+19.5 is the gap between the battlefield edge
        -- (|z| = 15) and the hand zone (|z| from 25 to 31); x = -/+14 is the
        -- far side of the row from the standee tray. `dir` rides on the base
        -- entry rather than in a parallel table so a seat cannot be added
        -- without one.
        assert.are.same({ -14, 1.05, -19.5, dir = 1 }, Bridge.DEPLOYED_CARD_POSITIONS.player1)
        assert.are.same({ 14, 1.05, 19.5, dir = -1 }, Bridge.DEPLOYED_CARD_POSITIONS.player2)
    end)

    it("starts both seats on their own base slot", function()
        local p1 = Bridge._deployed_card_target("player1")
        assert.are.equal(-14, p1.x)
        assert.are.equal(-19.5, p1.z)
        local p2 = Bridge._deployed_card_target("player2")
        assert.are.equal(14, p2.x)
        assert.are.equal(19.5, p2.z)
    end)

    it("reports the slot index alongside the position", function()
        local _, slot = Bridge._deployed_card_target("player1")
        assert.are.equal(0, slot)
    end)

    -- S98 round 9 (owner, on the trailer: "the cards are moving around for unknown reason after they've been put on
    -- the table, then they end up separated with blank space"). A unit card a player dropped ON the row was counted
    -- as holding its own slot, so place_unit sent it to the next free one. The card being parked is not an occupant.
    it("does not count the card being parked as holding its own slot", function()
        _G.getAllObjects = function()
            return { resting_card("own01", -14, -19.5), resting_card("oth02", -11.5, -19.5) }
        end
        local _, taken = Bridge._deployed_card_target("player1")
        assert.are.equal(2, taken)
        local target, slot = Bridge._deployed_card_target("player1", "own01")
        assert.are.equal(0, slot)
        assert.are.equal(-14, target.x)
        local _, second = Bridge._deployed_card_target("player1", "oth02")
        assert.are.equal(1, second)
    end)

    it("marches player1's row rightward from the seat's left edge", function()
        assert.are.same({ -14, -11.5, -9, -6.5 }, walk_row("player1", 4))
    end)

    it("marches player2's row the OTHER way, because that seat's left is -x", function()
        -- Not derivable from the base: player2's base x is now POSITIVE (+14)
        -- and still steps negative. The old sign-of-base rule would return +1
        -- here and walk this row straight across the table into player1's.
        assert.are.same({ 14, 11.5, 9, 6.5 }, walk_row("player2", 4))
    end)

    -- REPLACES "never puts either seat's fourth card inside
    -- Config.BATTLEFIELD_BOUNDS" and "keeps a mis-set base clear of the
    -- battlefield". Both policed the battlefield-clearance clamp in
    -- _deployed_slot_position, and to be plain about it: THAT GUARD WAS
    -- DROPPED, not relocated. Nothing now checks a slot against
    -- Config.BATTLEFIELD_BOUNDS at all.
    --
    -- It was gated on the slot's z lying INSIDE Config.BATTLEFIELD_BOUNDS, and
    -- at the row's z of -/+19.5 that gate is never true -- so it had already
    -- switched itself off silently, and the first of those specs went vacuous
    -- with it: it passed for any x whatsoever, including one 40 inches off the
    -- table. Dropping a guard that cannot fire costs nothing, and the
    -- battlefield is no longer the neighbour that matters: the row sits below
    -- it, and the thing 3 inches off the far end of the row is the reserve
    -- standee tray. The two examples below are the tray guard that took its
    -- place; they are NOT a rewrite of the battlefield one.

    it("keeps every slot in a full row clear of the reserve standee tray", function()
        for _, pk in ipairs({ "player1", "player2" }) do
            Bridge._deployed_card_slots = {}
            State.init()
            local xs = walk_row(pk, 12)
            assert.are.equal(12, #xs, pk .. "'s row ran out of slots before 12 units could deploy")
            for slot, x in ipairs(xs) do
                assert.is_true(
                    math.abs(x) < RESERVE_TRAY_MIN_X,
                    pk .. " slot " .. (slot - 1) .. " landed in the standee tray at x=" .. x
                )
            end
            assert.are.equal(13.5, math.abs(xs[12]), pk .. "'s last slot must be the one nearest the tray")
        end
    end)

    it("returns nil once the row is full instead of marching the next card into the tray", function()
        -- 12 slots at the 2.5in pitch span x = -14 .. 13.5. Slot 12 would be
        -- 16 -- half a card body into the rack. Nil is the honest answer:
        -- Bridge.take_card_to_deployed_area reads it as "no area" and reports
        -- failure without touching the card, which leaves the card somewhere
        -- odd rather than shoving it through a standee tray.
        local xs = walk_row("player1", 40)
        assert.are.equal(12, #xs)
        local target, slot, reason = Bridge._deployed_card_target("player1")
        assert.is_nil(target)
        assert.is_nil(slot)
        assert.are.equal("row full", reason, "a saturated row must not report itself as a seat that does not exist")
    end)

    it("refuses a slot that a mis-set base would put inside the tray, at slot 0 or mid-row", function()
        -- Bridge.DEPLOYED_CARD_POSITIONS is writable, which is why the guard
        -- exists at all. The old backstop CLAMPED a bad base back onto the
        -- battlefield boundary, which silently collapsed every slot onto one
        -- spot -- and two cards on one spot is the merged Deck that strands
        -- both of them. Refusing loses nothing by comparison.
        Bridge.DEPLOYED_CARD_POSITIONS = {
            player1 = { 17, 1.05, -19.5, dir = 1 },
            player2 = { 14, 1.05, 19.5, dir = 1 },
        }
        local at_base, at_base_slot, at_base_reason = Bridge._deployed_card_target("player1")
        assert.is_nil(at_base, "slot 0 itself was inside the tray and was handed out anyway")
        assert.is_nil(at_base_slot)
        assert.are.equal("slot inside standee tray", at_base_reason, "the tray refusal must not read as 'row full'")

        -- player2's base is clear but its (deliberately wrong) direction walks
        -- it into the tray on the very next slot.
        local p2_first = Bridge._deployed_card_target("player2")
        assert.are.equal(14, p2_first.x)
        Bridge._deployed_card_slots.player2[0] = true
        local p2_second = Bridge._deployed_card_target("player2")
        assert.is_nil(p2_second, "slot 1 at x = 16.5 is the tray's inner edge")

        -- And the NEGATIVE-x half of it, which is the half nothing pinned.
        -- Blue's rack is a mirror THROUGH THE ORIGIN (x = -16.5 .. -29), not
        -- in z, so a base at x = -18 is inside Blue's own rack. Only the
        -- math.abs in the keep-out sees that: drop it and the comparison
        -- reads -18 + 1.2 = -16.8 >= 16.5, which is false, and the allocator
        -- hands out a slot on top of Blue's reserve models. Every other
        -- keep-out assertion here is on the +x side and survives that
        -- deletion, so this is the one that holds the symmetry in place.
        Bridge._deployed_card_slots = {}
        State.init()
        Bridge.DEPLOYED_CARD_POSITIONS = {
            player1 = { -14, 1.05, -19.5, dir = 1 },
            player2 = { -18, 1.05, 19.5, dir = -1 },
        }
        local p2_neg = Bridge._deployed_card_target("player2")
        assert.is_nil(p2_neg, "a base at x = -18 is inside Blue's own reserve rack and was handed out anyway")
    end)

    it("refuses a slot whose card BODY overhangs the rack, even when its centre does not", function()
        -- RIM test, not centre test. A card reaches DEPLOYED_CARD_HALF_WIDTH =
        -- 1.2 either side of its centre, so every centre in 15.3 .. 16.49 puts
        -- card body past the 16.5 rack line while the centre is still short of
        -- it -- a whole card-width band that a centre test hands out, landing
        -- the card on top of the reserve models.
        --
        -- The mis-set-base example above does NOT cover this and cannot: its
        -- bases are 17 and -18, which a centre test refuses too (17 >= 16.5,
        -- |-18| >= 16.5). Only a base inside the 1.2-inch overhang band tells
        -- a rim test and a centre test apart at all.
        Bridge.DEPLOYED_CARD_POSITIONS = { player1 = { 16, 1.05, -19.5, dir = 1 } }
        local overhang, overhang_slot, overhang_why = Bridge._deployed_card_target("player1")
        assert.is_nil(overhang, "a centre 0.5 short of the line still buries 0.7 of the card in the rack")
        assert.is_nil(overhang_slot)
        assert.are.equal("slot inside standee tray", overhang_why)

        -- Blue's rack is the same band mirrored THROUGH THE ORIGIN, so the rim
        -- has to be measured on |x| and not on x.
        Bridge._deployed_card_slots = {}
        Bridge.DEPLOYED_CARD_POSITIONS = { player2 = { -16, 1.05, 19.5, dir = -1 } }
        assert.is_nil(Bridge._deployed_card_target("player2"), "Blue's rack starts at x = -16.5, not at -17.7")

        -- ... and a base whose whole body clears the line is still handed out,
        -- so the refusal above is the rim arriving and not the guard souring.
        Bridge._deployed_card_slots = {}
        Bridge.DEPLOYED_CARD_POSITIONS = { player1 = { 15, 1.05, -19.5, dir = 1 } }
        local clear = Bridge._deployed_card_target("player1")
        assert.is_table(clear, "15 + 1.2 = 16.2 is entirely short of the rack and must still be dealt")
        assert.are.equal(15, clear.x)
    end)

    it("marches on ANY negative dir, not only on a literal -1", function()
        -- `dir` rides on a WRITABLE table, and "the other way" is something a
        -- future seat could plausibly be written as -2, or -0.5, or -1.0. The
        -- test used to be `base.dir == -1`, which reads every one of those as
        -- +1 -- so the row marches away from its seat, meets the keep-out on
        -- its second slot and dies there, having handed out exactly one card's
        -- worth of row. Nothing anywhere says so out loud.
        Bridge.DEPLOYED_CARD_POSITIONS = {
            player1 = { -14, 1.05, -19.5, dir = 1 },
            player2 = { 14, 1.05, 19.5, dir = -2 },
        }
        assert.are.same({ 14, 11.5, 9, 6.5 }, walk_row("player2", 4))
    end)

    it("skips a slot a resting Card already occupies", function()
        _G.getAllObjects = function()
            return { resting_card("parked01", -14, -19.5) }
        end
        assert.are.equal(-11.5, Bridge._deployed_card_target("player1").x)
    end)

    it("skips a slot a merged Deck occupies -- the object two stacked cards become", function()
        _G.getAllObjects = function()
            return { resting_card("merged01", -11.5, -19.5, "Deck") }
        end
        local target, slot = Bridge._deployed_card_target("player1")
        assert.are.equal(0, slot)
        assert.are.equal(-14, target.x)

        _G.getAllObjects = function()
            return { resting_card("parked02", -14, -19.5), resting_card("merged01", -11.5, -19.5, "Deck") }
        end
        assert.are.equal(-9, Bridge._deployed_card_target("player1").x)
    end)

    it("reads player2's occupancy along that seat's own direction", function()
        -- The scan turns a resting x back into a slot index, so it needs the
        -- same direction the allocator hands out. Derive it from the sign of
        -- the base -- as the row used to -- and player2's base of +14 gives
        -- +1: the card resting at 11.5 maps to slot -1, is discarded as
        -- out-of-range, and the allocator deals slot 1 straight onto it.
        _G.getAllObjects = function()
            return { resting_card("p2card0", 14, 19.5), resting_card("p2card1", 11.5, 19.5) }
        end
        assert.are.equal(9, Bridge._deployed_card_target("player2").x)
    end)

    it("ignores objects that merely sit near the row -- the discard pile is 6.5 away in z", function()
        -- DISCARD_POSITIONS.player1 = { 20, 1.05, -13 }; the row is at
        -- z = -19.5. The second object is the sharper case: 1.5 in z is
        -- outside the 1.2 slot tolerance by only 0.3, and it sits exactly on
        -- slot 0's x.
        _G.getAllObjects = function()
            return { resting_card("discard01", 20, -13), resting_card("nearmiss01", -14, -21) }
        end
        assert.are.equal(-14, Bridge._deployed_card_target("player1").x)
    end)

    -- REMOVED: "treats a seeker card parked in its zone as holding slot 0".
    -- SEEKER_ZONE_POSITIONS.player1 is { 20, 0.96, -9 } and slot 0 used to be
    -- (20, 1.05, -10) -- one inch apart, closer than a card is long, so a card
    -- dealt to slot 0 landed ON the parked seeker and TTS merged the two into
    -- a Deck. Reading the seeker as an occupant was the only defence available
    -- from here. The row now sits at (-14, 1.05, -19.5): 34 inches away in x
    -- and 10.5 in z, so the overlap the test existed to describe cannot
    -- happen, and an assertion about a seeker card would be asserting nothing.
    -- The general "any resting object holds its slot" rule below subsumes it
    -- if the two ever move back together.

    it("counts ANY resting object as holding a slot, not only Cards and Decks", function()
        -- The scan used to filter on tag == "Card" or "Deck". A standee, a
        -- token, a die -- anything else standing in the row was invisible, and
        -- the allocator dealt a card straight onto it. That matters more now
        -- than it did beside the deck column: the row runs across the open
        -- table between the battlefield and the player's hand, which is where
        -- loose objects actually end up.
        _G.getAllObjects = function()
            return { resting_card("standee01", -14, -19.5, "Generic") }
        end
        assert.are.equal(-11.5, Bridge._deployed_card_target("player1").x)

        _G.getAllObjects = function()
            return { resting_card("standee01", -14, -19.5, "Generic"), resting_card("die01", -11.5, -19.5, "Dice") }
        end
        assert.are.equal(-9, Bridge._deployed_card_target("player1").x)
    end)

    it("does not let one seat's parked cards push the other seat's row along", function()
        -- The two rows now share their whole x span (-14 .. 13.5) and are told
        -- apart by z alone, which they were not when they lived at x = +/-20.
        _G.getAllObjects = function()
            return { resting_card("p1card", -14, -19.5), resting_card("p1card2", -11.5, -19.5) }
        end
        assert.are.equal(14, Bridge._deployed_card_target("player2").x)
    end)

    it("survives a stale wrapper in getAllObjects instead of faulting the summon", function()
        local stale = setmetatable({}, {
            __index = function(_, key)
                error("cannot access field " .. tostring(key) .. " -- object destroyed", 2)
            end,
        })
        _G.getAllObjects = function()
            return { stale, resting_card("parked03", -14, -19.5) }
        end
        local target
        assert.has_no.errors(function()
            target = Bridge._deployed_card_target("player1")
        end)
        assert.are.equal(-11.5, target.x)
    end)

    it("returns nil for a player with no deployed-card area, and says WHICH nil it is", function()
        -- The third return value is the point. nil used to mean only "there is
        -- no such seat"; once the row was capped at twelve slots and every
        -- deployed unit (not just summons) started competing for them, the
        -- same nil also came to mean "full" and "that slot is in the standee
        -- tray". Callers that collapsed all three reported a saturated row as
        -- a seat that does not exist -- and Spells._bind_summoned_card, which
        -- only beacons when the call THROWS, reported nothing at all.
        --
        -- Note the capture into locals: written as
        -- `assert.is_nil(Bridge._deployed_card_target("player9"))` the reason
        -- string lands in luassert's FAILURE-MESSAGE argument, so the
        -- assertion passes while saying nothing about the reason at all.
        local t9, s9, why9 = Bridge._deployed_card_target("player9")
        assert.is_nil(t9)
        assert.is_nil(s9)
        assert.are.equal("no row for player9", why9)

        local tn, sn, whyn = Bridge._deployed_card_target(nil)
        assert.is_nil(tn)
        assert.is_nil(sn)
        assert.are.equal("no row for nil", whyn)
    end)

    it("is not driven by the owned-unit count at all", function()
        -- The removed convention: slot = (owned units) - 1. Six units, no
        -- parked cards, still slot 0 -- because a normally-deployed unit's
        -- card rests where the player dropped it, not in the row.
        for i = 1, 6 do
            State.add_test_unit({ unit_id = "counted" .. i, owner = "player1" })
        end
        assert.are.equal(-14, Bridge._deployed_card_target("player1").x)
    end)
end)

-- =========================================================
-- Every exit from the deployed-card row unlocks the card first
--
-- _park_deployed_card LOCKS a parked card 60 frames after the move, because
-- the row now runs across the open lane between the battlefield and the hand
-- zones -- where dice from every attack roll and knocked-over standees
-- actually come to rest. A card nudged more than DEPLOYED_CARD_SLOT_TOL out of
-- its slot is invisible to the occupancy scan, and the allocator re-deals that
-- slot on top of it.
--
-- The lock is only half of that change. These four functions are the ONLY ways
-- a card leaves the row, and every one of them opens with setLock(false). The
-- four unlocks are pinned HERE, together, because they are one fix and because
-- deleting any single one of them is silent: nothing fails, no message is
-- printed, and the failure mode is "this deployed unit's card is frozen on the
-- table for the rest of the game" -- which is strictly worse than never
-- locking at all.
--
-- Order matters as much as presence. Unlocking AFTER the move is the same
-- frozen card one frame later, so each example asserts the sequence and not
-- merely the call.
-- =========================================================

describe("Bridge deployed-row exits unlock the parked card", function()
    local original_getObjectFromGUID

    before_each(function()
        State.init()
        original_getObjectFromGUID = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
    end)

    ---A parked (and therefore LOCKED) row card that records its lock and move
    ---calls in ONE ordered log, so the sequence can be asserted rather than
    ---just the membership.
    local function locked_row_card(guid)
        local log = {}
        local card = _tts_mock.make_object({
            guid = guid,
            tag = "Card",
            getGUID = function()
                return guid
            end,
            setLock = function(v)
                table.insert(log, { lock = v })
            end,
            setPosition = function(p)
                table.insert(log, { pos = p })
            end,
            setPositionSmooth = function(p)
                table.insert(log, { pos = p })
            end,
            setRotation = function() end,
        })
        card._log = log
        return card
    end

    ---@param card table built by locked_row_card
    ---@param what string the function under test, for the failure message
    local function assert_unlocked_before_move(card, what)
        local unlocked_at, moved_at
        for i, entry in ipairs(card._log) do
            if entry.lock == false and not unlocked_at then
                unlocked_at = i
            elseif entry.pos and not moved_at then
                moved_at = i
            end
        end
        assert.is_not_nil(unlocked_at, what .. " moved a LOCKED row card without ever unlocking it")
        assert.is_not_nil(moved_at, what .. " never moved the card at all")
        assert.is_true(unlocked_at < moved_at, what .. " unlocked the card only AFTER moving it")
    end

    it("move_card_to_discard unlocks -- the ordinary defeat path out of the row", function()
        local card = locked_row_card("exit_discard")
        _G.getObjectFromGUID = function()
            return card
        end

        Bridge.move_card_to_discard("player1", "exit_discard")

        assert_unlocked_before_move(card, "move_card_to_discard")
    end)

    it("move_card_to_banish unlocks -- Reaper's Edge banishes straight out of the row", function()
        local card = locked_row_card("exit_banish")
        _G.getObjectFromGUID = function()
            return card
        end

        Bridge.move_card_to_banish("player1", "exit_banish")

        assert_unlocked_before_move(card, "move_card_to_banish")
    end)

    it("move_card_to_seeker_zone unlocks -- the return half of a seeker's round trip", function()
        -- Bridge.place_unit parks seekers in the row too, deliberately, so a
        -- defeated seeker's card is a locked row card like any other.
        local card = locked_row_card("exit_seeker")
        _G.getObjectFromGUID = function()
            return card
        end

        Bridge.move_card_to_seeker_zone("player1", "exit_seeker")

        assert_unlocked_before_move(card, "move_card_to_seeker_zone")
    end)

    it("move_card_to_hand unlocks, in _place_card_obj_in_hand -- the Everlasting Heart path", function()
        -- The sharpest of the four. Everlasting Heart (combat.lua's defeat
        -- sweep since S220) calls Bridge.move_card_to_hand on a LIVE deployed unit, so the card
        -- comes back out of the row while its unit is still on the table --
        -- and a card that will not leave lands in the hand zone never, with
        -- the player watching it not move.
        local card = locked_row_card("exit_hand")
        local hand_zone = _tts_mock.make_object({
            guid = "handzone_exit",
            getPosition = function()
                return { x = 0, y = 1, z = -28 }
            end,
        })
        _G.getObjectFromGUID = function(g)
            if g == Bridge._hand_zone_guids.player1 then
                return hand_zone
            end
            return card
        end

        assert.is_true(Bridge.move_card_to_hand("player1", "exit_hand"))

        assert_unlocked_before_move(card, "move_card_to_hand")
    end)
end)

-- =========================================================
-- Bridge.return_standee_to_origin
--
-- Every model the engine defeats goes through here, and until now NOTHING
-- drove it: every spec mention was a STUB of it. Mutation-proven -- changing
-- its parse prefix from "origin:" to "home:", so that every defeated model
-- misses its tray slot and falls through to the destroyObject tail on one of
-- the mod's finite shipped standees, left the suite fully green.
--
-- It became load-bearing at S25 Stage D: claims only started succeeding once
-- the type filter accepted `Generic`, so before that no model was ever bound
-- to a summon and the defeat path had nothing to send home.
-- =========================================================

describe("Bridge.return_standee_to_origin", function()
    local original_getObjectFromGUID
    local original_getAllObjects
    local original_destroyObject
    local destroyed

    before_each(function()
        State.init()
        Bridge._pool_pending_slots = {}
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_getAllObjects = _G.getAllObjects
        original_destroyObject = _G.destroyObject
        destroyed = {}
        _G.getAllObjects = function()
            return {}
        end
        _G.destroyObject = function(obj)
            table.insert(destroyed, obj)
        end
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        _G.getAllObjects = original_getAllObjects
        _G.destroyObject = original_destroyObject
    end)

    ---Source a REAL model the way the claim's pool fallback does, so the
    ---GMNote under test is the one take_standee_from_pool actually writes
    ---rather than a string this spec invented.
    ---@return table observed, table moves  moves = every setPositionSmooth
    local function pooled_model(owner, pool_opts)
        local pool, observed = make_mock_pool({ contents = { { guid = "vp01", name = "Valcarist Priest 1" } } })
        if pool_opts and pool_opts.putObject then
            pool.putObject = pool_opts.putObject
        end
        _G.getObjectFromGUID = function(guid)
            if guid == Config.GUIDS.miniature_pool then
                return pool
            end
            if guid == "vp01" then
                return observed.model.obj
            end
            return original_getObjectFromGUID(guid)
        end
        Bridge.take_standee_from_pool("Valcarist Priest", owner)
        local moves = {}
        observed.model.obj.setPositionSmooth = function(p)
            table.insert(moves, p)
        end
        return observed, moves
    end

    it("sends the model back to the tray slot its GMNote records", function()
        local observed, moves = pooled_model("player1")
        assert.are.equal("origin:16.500,1.100,-17.000", observed.model.gm_notes)

        local ok = Bridge.return_standee_to_origin("vp01")

        assert.is_true(ok)
        assert.are.equal(1, #moves, "the model was never moved home")
        assert.are.same({ 16.5, 1.1, -17 }, moves[1])
        assert.are.equal(0, #destroyed, "a shipped model was destroyed instead of parked")
    end)

    it("unlocks and straightens the model so it is re-claimable", function()
        local observed = pooled_model("player1")
        Bridge.return_standee_to_origin("vp01")
        assert.are.equal(false, observed.model.lock_calls[#observed.model.lock_calls])
        assert.are.same({ 0, 0, 0 }, observed.model.rotation)
    end)

    it("reads the SECOND player's tray slot off the note, not a hardcoded seat", function()
        local observed, moves = pooled_model("player2")
        assert.are.equal("origin:-16.500,1.100,17.000", observed.model.gm_notes)
        Bridge.return_standee_to_origin("vp01")
        assert.are.same({ -16.5, 1.1, 17 }, moves[1])
    end)

    it("bags a model with no origin rather than destroying it", function()
        local bagged = {}
        local observed, moves = pooled_model("player1", {
            putObject = function(obj)
                table.insert(bagged, obj)
            end,
        })
        -- Wipe the note: a model spawned outside Setup.place_models and
        -- outside the pool has no grid slot recorded.
        observed.model.gm_notes = nil

        local ok = Bridge.return_standee_to_origin("vp01")

        assert.is_true(ok)
        assert.are.equal(0, #moves)
        assert.are.equal(1, #bagged)
        assert.are.equal(0, #destroyed)
    end)

    it("refuses junk input instead of faulting the defeat path", function()
        assert.is_false(Bridge.return_standee_to_origin(nil))
        assert.is_false(Bridge.return_standee_to_origin(""))
        assert.is_false(Bridge.return_standee_to_origin(42))
    end)

    it("is still reachable under its old name", function()
        assert.are.equal(Bridge.return_standee_to_origin, Bridge.return_standee_to_pool)
    end)
end)

-- =========================================================
-- Bridge.release_claimed_standee (S25 Stage D round-2)
--
-- A claim can SOURCE a model out of the miniature pool, and that path is
-- asynchronous: the mini is out of the bag and standing on the battlefield
-- before the callback runs. Both callers re-check State.units[uid] inside
-- that callback -- the unit can be defeated while the take is in flight --
-- and when it is gone they just `return`. The model is then bound to nothing:
-- Combat.process_defeat and Spells._release_unit_model never see it, and
-- _standee_placement_rank scores it 3 (standing on the battlefield) so later
-- claims deprioritise it. Nothing in the engine can move it again.
-- =========================================================

describe("Bridge.release_claimed_standee", function()
    local original_getAllObjects
    local original_getObjectFromGUID
    local original_destroyObject
    local destroyed
    local saved_flight_s

    before_each(function()
        State.init()
        Bridge._claimed_standee_return = {}
        original_getAllObjects = _G.getAllObjects
        -- S98: these examples pin the claim's scan / rank / bind / record contract
        -- on mock standees that getObjectFromGUID cannot re-fetch, so the S98 claim
        -- FLIGHT (s98_glide_duration_spec) is switched off: the claim teleports
        -- as it did before, which is exactly what STANDEE_CLAIM_FLIGHT_S = 0 means.
        saved_flight_s = Bridge.STANDEE_CLAIM_FLIGHT_S
        Bridge.STANDEE_CLAIM_FLIGHT_S = 0
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_destroyObject = _G.destroyObject
        destroyed = {}
        _G.destroyObject = function(obj)
            table.insert(destroyed, obj)
        end
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
        _G.getObjectFromGUID = original_getObjectFromGUID
        _G.destroyObject = original_destroyObject
        Bridge.STANDEE_CLAIM_FLIGHT_S = saved_flight_s
    end)

    ---An idle standee parked at `at`, facing `yaw`, that records every move.
    local function idle_standee(at, yaw)
        local observed = { smooth = {}, instant = {}, rotations = {} }
        local obj = _tts_mock.make_object({
            type = "Generic",
            guid = "idle01",
            getGUID = function()
                return "idle01"
            end,
            getName = function()
                return "Citadel Crossbowman"
            end,
            getGMNotes = function()
                return string.format("origin:%.3f,%.3f,%.3f", at.x, at.y, at.z)
            end,
            getPosition = function()
                return { x = at.x, y = at.y, z = at.z }
            end,
            getRotation = function()
                return { x = 0, y = yaw, z = 0 }
            end,
            setLock = function() end,
            setPosition = function(p)
                table.insert(observed.instant, p)
            end,
            setPositionSmooth = function(p)
                table.insert(observed.smooth, p)
            end,
            setRotation = function(r)
                table.insert(observed.rotations, r)
            end,
        })
        _G.getAllObjects = function()
            return { obj }
        end
        _G.getObjectFromGUID = function(guid)
            if guid == "idle01" then
                return obj
            end
            return original_getObjectFromGUID(guid)
        end
        return obj, observed
    end

    it("puts a claimed model back exactly where it stood before the claim", function()
        local _, observed = idle_standee({ x = 16.5, y = 1.1, z = -17 }, 42)

        local claimed
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 4, 1.1, -6 }, function(ok, guid)
            claimed = ok and guid or nil
        end)
        assert.are.equal("idle01", claimed)
        assert.are.same({ x = 4, y = 1.1, z = -6 }, observed.instant[1])

        local returned = Bridge.release_claimed_standee("idle01")

        assert.is_true(returned)
        assert.are.equal(1, #observed.smooth)
        assert.are.same({ 16.5, 1.1, -17 }, observed.smooth[1])
        assert.are.same({ 0, 42, 0 }, observed.rotations[#observed.rotations])
        assert.are.equal(0, #destroyed, "a release is not a defeat -- never destroy the body")
    end)

    it("forgets the model once released, so a second release cannot move it again", function()
        idle_standee({ x = 16.5, y = 1.1, z = -17 }, 0)
        Bridge.claim_standee_for_card("Citadel Crossbowman", "player1", { 4, 1.1, -6 }, function() end)
        Bridge.release_claimed_standee("idle01")
        assert.is_nil(Bridge._claimed_standee_return["idle01"])
    end)

    it("falls back to the recorded tray slot when nothing knows where it stood", function()
        local _, observed = idle_standee({ x = 16.5, y = 1.1, z = -17 }, 0)
        -- No claim ran: a GUID from an earlier session, or a claim whose
        -- position read faulted.
        local returned = Bridge.release_claimed_standee("idle01")
        assert.is_true(returned)
        assert.are.same({ 16.5, 1.1, -17 }, observed.smooth[1])
    end)

    it("refuses junk input instead of faulting the summon path", function()
        assert.is_false(Bridge.release_claimed_standee(nil))
        assert.is_false(Bridge.release_claimed_standee(""))
        assert.is_false(Bridge.release_claimed_standee(42))
        assert.are.equal(0, #destroyed)
    end)
end)

-- =========================================================
-- S30 fix round F2 -- the Ambush/Concealing affordance must never draw at a
-- GUESSED base radius.
--
-- The violet ring is `Geometry.offset_polygon(poly, -r)`, and geometry.lua
-- defines a negative delta as INWARD -- so a SMALLER r leaves a LARGER
-- polygon, i.e. MORE promised ground. `Bridge._ambush_deploy_radius` used to
-- return FALLBACK_BASE_RADIUS_INCHES (0.75") on all six of its cannot-measure
-- exits, against a validator measuring the real ~1.15" base: byte-for-byte the
-- pre-S30 over-promise the ring block exists to remove, and nothing was
-- printed to say a fallback had been taken.
--
-- `Bridge._staged_has_ambush` reads the staged CARD name while this reads the
-- MODEL, so the two genuinely disagree: a Nickname outside
-- STANDEE_NAME_ALIASES, a standee still inside a container, `getAllObjects`
-- absent or faulting, a stale-userdata throw eaten by a pcall arm.
--
-- Contract fenced here: unmeasurable => nil => NO Concealing rings at all,
-- violet or red. Same safety direction the `ring()` helper already takes when
-- `offset_polygon` returns nil.
-- =========================================================
describe("Bridge ambush deploy radius (S30 F2)", function()
    -- Deathshroud Mire's fourth shipped texture variant -- the only one
    -- carrying BOTH `tall` and `short` regions, so the red keep-out family is
    -- populated too and "no rings at all" is a claim about both.
    local MIRE_VARIANT_4 =
        "https://steamusercontent-a.akamaihd.net/ugc/61457201438687008/4551783E3403FB0D151EF2EA2DA77D2EAB9E6180/"
    local HALF = 8
    -- The MEASURED base on this table, per the S30 B5 write-up. Deliberately
    -- NOT 0.75: a fixture using the fallback value could not tell the two radii
    -- apart, which is the whole defect.
    local REAL_BASE_R = 1.15

    local vector_spy
    local original_set_vector_lines
    local original_get_all_objects

    local function register_mire()
        Terrain.register_terrain({
            guid = "f2_mire",
            card_name = "Deathshroud Mire",
            owner = "player1",
            position = { 0, 0, 0 },
            footprint = Geometry.make_footprint({
                { { -HALF, -HALF }, { HALF, -HALF }, { HALF, HALF }, { -HALF, HALF } },
            }, { 0, 0 }, 0),
            rotation_y = 0,
            texture_url = MIRE_VARIANT_4,
        })
    end

    ---A standee TTS would hand back from getAllObjects: shared `Generic` type
    ---(the live-measured one -- see Bridge.is_standee_object), a real name, and
    ---a pre-seeded radius so no getBoundsNormalized call is needed.
    local function standee(name, guid, radius)
        guid = guid or "f2_standee"
        local obj = _tts_mock.make_object({ guid = guid, type = "Generic" })
        obj.getName = function()
            return name
        end
        obj.getGUID = function()
            return guid
        end
        Bridge._base_radius_cache[guid] = radius or REAL_BASE_R
        return obj
    end

    local function stage_ambush()
        State.deploy_state = {
            active_deployer = "player1",
            sub_phase = "placing",
            staged = { player1 = { { card_name = "Duskwood Prowler" } }, player2 = {} },
            done = { player1 = false, player2 = false },
        }
    end

    local function lines_colored(color)
        local last = vector_spy.calls[#vector_spy.calls].vals[1]
        local out = {}
        for _, ln in ipairs(last or {}) do
            local c = ln.color
            if c and c[1] == color[1] and c[2] == color[2] and c[3] == color[3] then
                table.insert(out, ln)
            end
        end
        return out
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        Bridge._base_radius_cache = {}
        Bridge._deployment_zones_visible = false
        Bridge._placement_keepout_zones_visible = false
        Bridge._movement_range = nil
        Bridge._bid_zone_highlighted = { player1 = false, player2 = false }
        Bridge._reinforcement_anchors = { player_key = nil, list = {} }
        Placement._keepout_visible = false
        Placement._halos_visible = false
        original_set_vector_lines = Global.setVectorLines
        vector_spy = spy.new(function() end)
        Global.setVectorLines = vector_spy -- luacheck: ignore 122
        original_get_all_objects = _G.getAllObjects
        register_mire()
        stage_ambush()
    end)

    after_each(function()
        Global.setVectorLines = original_set_vector_lines -- luacheck: ignore 122
        _G.getAllObjects = original_get_all_objects
        Bridge._base_radius_cache = {}
    end)

    describe("Bridge._ambush_deploy_radius", function()
        it("measures the staged Ambush card's own model", function()
            local model = standee("Duskwood Prowler")
            _G.getAllObjects = function()
                return { model }
            end
            assert.are.equal(REAL_BASE_R, Bridge._ambush_deploy_radius("player1"))
        end)

        it("takes the LARGEST base when several Ambush units are staged", function()
            State.deploy_state.staged.player1 = {
                { card_name = "Duskwood Prowler" },
                { card_name = "Duskwood Prowler" },
            }
            local small = standee("Duskwood Prowler", "small_one", 0.9)
            local big = standee("Duskwood Prowler", "big_one", 1.4)
            _G.getAllObjects = function()
                return { small, big }
            end
            assert.are.equal(1.4, Bridge._ambush_deploy_radius("player1"))
        end)

        it("returns nil -- NOT the 0.75 fallback -- when no matching model is on the table", function()
            _G.getAllObjects = function()
                return {}
            end
            assert.is_nil(Bridge._ambush_deploy_radius("player1"))
        end)

        it("returns nil when the staged card's model is named something unrecognised", function()
            -- A mod-side Nickname typo outside STANDEE_NAME_ALIASES. This is
            -- the case `Bridge._staged_has_ambush` cannot see: it reads the
            -- staged CARD name, which is perfectly correct.
            assert.is_true(Bridge._staged_has_ambush("player1"))
            _G.getAllObjects = function()
                return { standee("Dusk-Wood Prowlerr") }
            end
            assert.is_nil(Bridge._ambush_deploy_radius("player1"))
        end)

        it("returns nil when getAllObjects faults instead of answering", function()
            _G.getAllObjects = function()
                error("simulated CLR fault")
            end
            assert.is_nil(Bridge._ambush_deploy_radius("player1"))
        end)

        it("returns nil when getAllObjects is not even a function", function()
            _G.getAllObjects = nil
            assert.is_nil(Bridge._ambush_deploy_radius("player1"))
        end)
    end)

    describe("Bridge._render_overlays", function()
        it("rings the Concealing piece when the radius WAS measured", function()
            _G.getAllObjects = function()
                return { standee("Duskwood Prowler") }
            end
            Bridge._render_overlays()
            assert.are.equal(
                1,
                #lines_colored(Bridge.AMBUSH_DEPLOY_OUTLINE_COLOR),
                "fixture precondition: this setup CAN produce a violet ring"
            )
            assert.is_true(
                #lines_colored(Bridge.AMBUSH_DEPLOY_BLOCKED_COLOR) > 0,
                "fixture precondition: this setup CAN produce red keep-out rings"
            )
        end)

        it("draws NO Concealing rings when the radius could not be measured", function()
            _G.getAllObjects = function()
                return {}
            end
            Bridge._render_overlays()
            assert.are.equal(
                0,
                #lines_colored(Bridge.AMBUSH_DEPLOY_OUTLINE_COLOR),
                "a ring drawn at a guessed radius promises ground the validator refuses"
            )
            assert.are.equal(
                0,
                #lines_colored(Bridge.AMBUSH_DEPLOY_BLOCKED_COLOR),
                "the red rings are DILATED by r, so an under-measured r under-draws the forbidden ground too"
            )
        end)

        it("erodes by the MEASURED base, not by the 0.75 fallback", function()
            -- The strongest form of the fence: even if a future edit brought a
            -- fallback back, this pins the drawn ring to the radius the
            -- VALIDATOR will test with. A 1.15" erosion leaves a strictly
            -- smaller square than a 0.75" one.
            _G.getAllObjects = function()
                return { standee("Duskwood Prowler") }
            end
            Bridge._render_overlays()
            local ring = lines_colored(Bridge.AMBUSH_DEPLOY_OUTLINE_COLOR)[1]
            assert.is_not_nil(ring)
            local max_x = -math.huge
            for _, p in ipairs(ring.points) do
                max_x = math.max(max_x, p[1])
            end
            local expected = HALF - ((Movement and Movement.to_tts) and Movement.to_tts(REAL_BASE_R) or REAL_BASE_R)
            assert.is_true(
                math.abs(max_x - expected) < 0.01,
                string.format("ring must stop at %.3f (measured base), saw %.3f", expected, max_x)
            )
        end)
    end)
end)
