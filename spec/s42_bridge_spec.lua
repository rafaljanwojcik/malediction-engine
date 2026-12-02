-- S42 Task A: the two bridge.lua carry-overs S41 left open.
--
-- A1. `Bridge.take_deck_card_to_attachment_slot` -- the deck->dock primitive
--     Barter and Call to Arms reach through `Phases.mirror_deck_equip` -- knew
--     only ONE of the three "the deck box collapsed" shapes S41 measured on a
--     real 2-card deck (.superpowers/sdd/s41-ca47-ca49/e0-measurements.md):
--
--       (i)   `Bridge._resolve_deck` answers nil -- a later frame, the deck's
--             own GUID already dead and a bare `Card` resting at the home;
--       (ii)  it answers a Deck with ZERO ContainedObjects rows -- the DYING
--             wrapper, in the same frame as the take that emptied it. A
--             `takeObject` on that wrapper throws a CLR NullReferenceException
--             that BYPASSES pcall, so nothing may ever call it;
--       (iii) it answers something that is not a Deck -- the pre-existing arm,
--             and (S41 measured) the unreachable one in practice.
--
--     The shared take core `_take_deck_card` grew (i) and (ii) in S41; this
--     primitive did not, so a tutored equip off the LAST card of a deck
--     reported "no deck object" or "not found in deck" and docked nothing.
--
-- A2. `Bridge.move_attachment_card_to_discard` had no HAND LIFT. S40 measured
--     that the TTS hand zone re-lays-out a card it owns the instant a plain
--     `setPositionSmooth` tries to carry it away -- the move silently never
--     happens. `_place_card_obj_on_pile` and `_park_deployed_card` both lift
--     first; this mover did not, so an attachment equipped by a SCRIPTED
--     deploy (the card is still in the hand bar -- and that is Stage 3's bot
--     path by construction) never left the hand when it was discarded.
--     S41 review L1-1, pre-existing.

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

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S42 bridge carry-overs", function()
    local unit_card

    before_each(function()
        State.init()
        Events.reset()
        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._deck_objects = {}
        Bridge._in_flight_take_guids = {}
        Bridge._card_owners = {}
        -- Strict by default: nothing is on the table and nothing resolves
        -- unless an example says so, so no example can pass off tts_mock's
        -- default getObjectFromGUID (which answers EVERY guid with a fresh
        -- throwaway object).
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
    end)

    after_each(function()
        Bridge._in_flight_take_guids = {}
    end)

    ---Seat player1's `u1` with a resolvable unit card so
    ---`Bridge._compute_attachment_target` produces a real dock.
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

    ---A Card resting on the table at an explicit position, recording every
    ---physical call made on it IN ORDER. DECK_HOME_POSITIONS.player1 is
    ---(17, _, -13) (bridge.lua); a collapsed last card was measured at 0.00
    ---from that home, resting y 0.95-1.00.
    ---@return table card, table calls
    local function card_at(guid, name, x, y, z)
        local calls = {}
        local card = _tts_mock.make_object({
            type = "Card",
            tag = "Card",
            guid = guid,
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = x, y = y, z = z }
            end,
            setLock = function(v)
                table.insert(calls, { name = "setLock", arg = v })
            end,
            setPosition = function(p)
                table.insert(calls, { name = "setPosition", arg = p })
            end,
            setPositionSmooth = function(p)
                table.insert(calls, { name = "setPositionSmooth", arg = p })
            end,
            setRotation = function(r)
                table.insert(calls, { name = "setRotation", arg = r })
            end,
        })
        return card, calls
    end

    ---@param calls table
    ---@return table names
    local function names_of(calls)
        local out = {}
        for _, c in ipairs(calls) do
            table.insert(out, c.name)
        end
        return out
    end

    ---@param calls table
    ---@param name string
    ---@return table first matching call entry, or nil
    local function first_call(calls, name)
        for _, c in ipairs(calls) do
            if c.name == name then
                return c
            end
        end
        return nil
    end

    ---Resolve exactly these guids, plus the seated unit card.
    ---@param map table<string, table>
    local function world(map)
        _G.getObjectFromGUID = function(g)
            if g == "unitcard" then
                return unit_card
            end
            return map[g]
        end
    end

    -- =========================================================
    -- A1. The three collapse shapes for take_deck_card_to_attachment_slot.
    -- =========================================================

    describe("take_deck_card_to_attachment_slot: the collapsed deck (S42)", function()
        it("shape (i): docks the lone Card at the home when the deck box no longer resolves", function()
            -- A later frame after the take that emptied the box: the Deck's
            -- own GUID is dead, `_resolve_deck`'s zone scan is Deck-only and
            -- answers nil, and the last card is lying at the home. Reporting
            -- "no deck object" here docks nothing and binds no GUID, while the
            -- engine has already put the item on the unit.
            seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local lone, calls = card_at("lone42a", "Great Shield", 17, 0.95, -13)
            Bridge._deck_guids.player1 = "deadbox42a"
            Bridge._deck_objects.player1 = lone
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42a = lone })
            local slot = Bridge._compute_attachment_target("u1")
            local done = spy.new(function() end)

            local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

            assert.is_true(ok, "reason: " .. tostring(reason))
            assert.are.equal("lone42a", guid, "the lone card's own GUID is what the caller binds")
            local moved = first_call(calls, "setPositionSmooth")
            assert.is_table(moved, "the card itself is what moves -- there is no takeObject to walk")
            assert.are.equal(slot.target.x, moved.arg.x)
            assert.are.equal(slot.target.y, moved.arg.y)
            assert.are.equal(slot.target.z, moved.arg.z)
            local rot = first_call(calls, "setRotation")
            assert.is_table(rot, "and it is squared to the dock's own facing")
            assert.are.equal(slot.rotation[2] or slot.rotation.y, rot.arg[2] or rot.arg.y)
            assert.is_nil(Bridge._deck_guids.player1, "the deck is gone -- the cache must not outlive it")
            assert.is_nil(Bridge._deck_objects.player1)
            assert.spy(done).was.called(1)
            assert.is_true(done.calls[1].vals[1])
        end)

        it("shape (ii): never takes from a DYING zero-row Deck -- it docks the lone Card instead", function()
            -- In the frame of the take that emptied the box `_resolve_deck`
            -- still answers the dying wrapper: type "Deck", getQuantity() 0,
            -- ContainedObjects empty and READABLE. takeObject on it throws a
            -- CLR NRE that bypasses pcall and silently aborts the caller.
            seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local lone, calls = card_at("lone42b", "Great Shield", 17, 0.95, -13)
            local take_spy = spy.new(function()
                error("takeObject on a zero-row Deck -- a CLR NRE in TTS")
            end)
            local dying = _tts_mock.make_object({
                type = "Deck",
                tag = "Deck",
                guid = "dying42b",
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
            _G.getAllObjects = function()
                return { dying, lone }
            end
            world({ dying42b = dying, lone42b = lone })
            local done = spy.new(function() end)

            local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

            assert.spy(take_spy).was_not.called()
            assert.is_true(ok, "reason: " .. tostring(reason))
            assert.are.equal("lone42b", guid)
            assert.is_table(first_call(calls, "setPositionSmooth"), "the lone Card at the home is what docks")
            assert.is_nil(Bridge._deck_guids.player1)
            assert.spy(done).was.called(1)
            assert.is_true(done.calls[1].vals[1])
        end)

        it("refuses, and moves nothing, when the lone Card is a different card", function()
            seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local lone, calls = card_at("lone42c", "Something Else", 17, 0.95, -13)
            Bridge._deck_guids.player1 = "deadbox42c"
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42c = lone })
            local done = spy.new(function() end)

            local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

            assert.is_false(ok)
            assert.is_nil(guid)
            assert.are.equal("'Great Shield' not found in deck", reason)
            assert.are.equal(0, #calls, "a card the caller did not ask for must stay where it is")
            assert.are.equal("deadbox42c", Bridge._deck_guids.player1, "and the cache is not cleared")
            assert.spy(done).was.called(1)
            assert.is_false(done.calls[1].vals[1])
        end)

        it("refuses a loose Card while the seat's LOGICAL deck still lists more", function()
            -- 🔴 A NIL RESOLVE IS NOT PROOF OF A COLLAPSE. A box dragged
            -- further than DECK_HOME_RADIUS (8) off home resolves to nil too,
            -- and this arm would then consume ANY same-named Card within 1.5
            -- of the home. Every caller pops the engine's list before the
            -- mirror, so at a genuine last-card take it holds at most one.
            seat_unit({ "Great Shield" })
            State.players.player1.deck = { "Great Shield", "B", "C" }
            local loose, calls = card_at("loose42d", "Great Shield", 17, 0.95, -13)
            Bridge._deck_guids.player1 = "deadbox42d"
            _G.getAllObjects = function()
                return { loose }
            end
            world({ loose42d = loose })

            local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

            assert.is_false(ok)
            assert.is_nil(guid)
            assert.is_string(reason)
            assert.is_not_nil(
                string.find(reason, "the engine still lists 3 cards", 1, true),
                "the corroboration reason, not a bare not-found: got " .. tostring(reason)
            )
            assert.are.equal(0, #calls, "a three-card deck has no last card lying loose on the table")
        end)

        it("skips a Card that is still SMOOTH-MOVING over the deck home and docks the resting one", function()
            -- The S41 live defect (E.4), reached through THIS door: a card
            -- `Bridge.draw_card` is still flying to the hand sits at the deck
            -- home, at resting height, unmarked, for ~30 frames.
            seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local drifting, drift_calls = card_at("drift42e", "Great Shield", 17, 0.99, -13)
            drifting.isSmoothMoving = function()
                return true
            end
            local lone, lone_calls = card_at("lone42e", "Great Shield", 17.3, 0.95, -13.2)
            Bridge._deck_guids.player1 = "deadbox42e"
            _G.getAllObjects = function()
                return { drifting, lone }
            end
            world({ drift42e = drifting, lone42e = lone })

            local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1")

            assert.is_true(ok, "reason: " .. tostring(reason))
            assert.are.equal("lone42e", guid, "a card TTS is still flying is never the deck")
            assert.are.equal(0, #drift_calls, "and a card already on its way somewhere is not docked")
            assert.is_table(first_call(lone_calls, "setPositionSmooth"))
        end)

        it("reports FAILURE, and keeps the cache, when the lone Card cannot be moved", function()
            -- The cache clear says "this deck no longer exists". If the card
            -- never moved, it still does -- and a "success" here binds a GUID
            -- to a card still lying at the deck home.
            seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local lone = _tts_mock.make_object({
                type = "Card",
                guid = "lone42f",
                getName = function()
                    return "Great Shield"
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
            Bridge._deck_guids.player1 = "deadbox42f"
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42f = lone })
            local done = spy.new(function() end)

            local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

            assert.is_false(ok)
            assert.is_nil(guid)
            assert.is_string(reason)
            assert.is_not_nil(
                string.find(reason, "could not move", 1, true),
                "the move's own refusal, not a not-found: got " .. tostring(reason)
            )
            assert.are.equal("deadbox42f", Bridge._deck_guids.player1, "the card is still the deck")
            assert.spy(done).was.called(1)
            assert.is_false(done.calls[1].vals[1])
        end)

        it("shape (iii) still docks a resolve that answers a bare Card, through the same move step", function()
            -- The pre-existing arm. `spec/bridge_spec.lua`'s "moves a deck that
            -- has DEGENERATED to a bare Card, and clears the deck cache" pins
            -- the same behaviour; this one additionally pins the ORDER the
            -- shared move step imposes, so the refactor cannot reorder the
            -- unlock, the move, the squaring and the re-lock.
            seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local lone, calls = card_at("lone42g", "Great Shield", 17, 0.95, -13)
            Bridge.set_deck_object("player1", lone)
            world({ lone42g = lone })
            local done = spy.new(function() end)

            local ok, guid, reason = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

            assert.is_true(ok, "reason: " .. tostring(reason))
            assert.are.equal("lone42g", guid)
            assert.are.same({ "setLock", "setPositionSmooth", "setRotation", "setLock" }, names_of(calls))
            assert.is_false(calls[1].arg, "unlocked first -- a locked card ignores setPositionSmooth")
            assert.is_true(calls[4].arg, "and re-locked once the move has settled")
            assert.is_nil(Bridge._deck_guids.player1)
            assert.is_nil(Bridge._deck_objects.player1)
            assert.spy(done).was.called(1)
        end)

        it("still pulls the named card out of a HEALTHY multi-card deck box", function()
            -- The regression guard for the refactor: the three collapse arms
            -- must not have changed what a real Deck does.
            seat_unit({ "Great Shield" })
            local rows = {
                { Nickname = "Filler", GUID = "dk001" },
                { Nickname = "Great Shield", GUID = "dk002" },
            }
            local taken
            local deck = _tts_mock.make_object({
                type = "Deck",
                tag = "Deck",
                guid = "deck42h",
                getData = function()
                    return { ContainedObjects = rows }
                end,
                getPosition = function()
                    return { x = 17, y = 1.05, z = -13 }
                end,
                takeObject = function(params)
                    taken = _tts_mock.make_object({
                        guid = params.guid,
                        setLock = spy.new(function() end),
                        setRotation = spy.new(function() end),
                    })
                    if params.callback_function then
                        params.callback_function(taken)
                    end
                    return taken
                end,
            })
            Bridge.set_deck_object("player1", deck)
            world({ deck42h = deck })
            local done = spy.new(function() end)

            local ok, guid = Bridge.take_deck_card_to_attachment_slot("player1", "Great Shield", "u1", done)

            assert.is_true(ok)
            assert.are.equal("dk002", guid, "the GUID is read off ContainedObjects BEFORE the take")
            assert.spy(done).was.called(1)
            assert.is_true(done.calls[1].vals[1])
            assert.are.equal("deck42h", Bridge._deck_guids.player1, "a healthy box is still the deck")
        end)
    end)

    -- =========================================================
    -- A2. The hand lift in move_attachment_card_to_discard.
    -- =========================================================

    describe("move_attachment_card_to_discard lifts out of the hand zone (S42)", function()
        ---Put `held` in player1's hand zone and resolve `map`.
        local function wire_hand(held, map)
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
                return map[g]
            end
        end

        local ANCHOR = { x = -14, y = 1.05, z = -19.5 }

        before_each(function()
            State.players.player1.discard = {}
        end)

        it("GUID path: an INSTANT setPosition comes before the smooth move for a hand-owned card", function()
            -- A scripted deploy leaves the unit's card -- and the attachment
            -- docked behind it -- INSIDE the seat's hand zone (measured S40).
            -- A bare setPositionSmooth on a card the zone owns is intercepted:
            -- the zone re-lays it out in the hand bar and the discard silently
            -- never happens.
            local card, calls = card_at("att42i", "Great Shield", -14, 1.0, -22)
            wire_hand({ card }, { att42i = card })

            local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", nil, "att42i")

            assert.is_true(ok)
            assert.are.same({ "setLock", "setPosition", "setPositionSmooth", "setRotation" }, names_of(calls))
            assert.is_false(calls[1].arg, "unlocked first -- a locked card ignores setPosition too")
            assert.are.equal(20, calls[2].arg.x, "lifted straight to the discard pile, not to a staging point")
            assert.are.equal(-13, calls[2].arg.z)
        end)

        it("GUID path: does NOT lift a card the hand zone does not hold -- the control", function()
            -- The control matters: a lift on a table card is a teleport, and
            -- it would make the smooth move it exists to enable invisible.
            local card, calls = card_at("att42j", "Great Shield", -14, 1.0, -22)
            local someone_else = _tts_mock.make_object({ guid = "other42j" })
            wire_hand({ someone_else }, { att42j = card })

            local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", nil, "att42j")

            assert.is_true(ok)
            assert.are.same({ "setLock", "setPositionSmooth", "setRotation" }, names_of(calls))
        end)

        it("scan path: a hand-owned card found by the positional scan is lifted too", function()
            -- The unbound fallback -- every save older than S27, and the four
            -- spell resolvers that re-equip without a GUID by design -- has to
            -- clear the hand zone exactly as the bound path does.
            local card, calls = card_at("att42k", "Great Shield", ANCHOR.x, 1.0, ANCHOR.z - 2.5)
            wire_hand({ card }, { att42k = card })
            _G.getAllObjects = function()
                return { card }
            end

            local ok = Bridge.move_attachment_card_to_discard("player1", "Great Shield", ANCHOR)

            assert.is_true(ok)
            assert.are.same({ "setLock", "setPosition", "setPositionSmooth", "setRotation" }, names_of(calls))
            assert.are.equal(20, calls[2].arg.x)
        end)
    end)
end)
