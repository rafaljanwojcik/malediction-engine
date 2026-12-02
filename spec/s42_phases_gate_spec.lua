-- S42 Task D: the collapsed-deck gate in front of the two deck mirrors, and
-- Spelleater's unguarded bridge call.
--
-- D1. `Phases.mirror_deck_equip` / `Phases.mirror_deck_unequip` both open with
--     `_has_deck_object(player_key)`, which is `pcall(Bridge._resolve_deck, pk)`
--     truthy and nothing else. `_resolve_deck`'s zone-scan fallback is
--     DECK-ONLY, so on collapse shape (i) -- the box already gone, a bare `Card`
--     resting at the seat's deck home -- it answers nil and the mirror takes its
--     HEADLESS arm: reports success, docks nothing, binds no GUID and says
--     nothing. That is CA-41's own silent failure mode, and it is what makes
--     S42 Task A's shape-(i) arm in `Bridge.take_deck_card_to_attachment_slot`
--     dead code in the live game.
--
--     The fix is a name-agnostic presence predicate -- `Bridge.deck_is_present`
--     -- that counts a usable lone Card at the home as "the deck is present",
--     corroborated against the engine's own list exactly as
--     `_locate_lone_deck_card` corroborates it.
--
--     🔴 BOTH GATES ARE NOW WIDENED (session ruling, 2026-09-15, overturning
--     Task D's original decision to leave the unequip gate narrow). With the
--     narrow gate, a Barter swap on a collapsed box reported headless SUCCESS
--     for the returned half while its physical card stayed docked on a unit that
--     no longer carried it -- a later resync deleted that card from the game
--     outright (the S39 measurement). Task D had reasoned that opening the
--     unequip gate onto a primitive that could only refuse buys nothing but a
--     beacon; the ruling was that a visible refusal still beats a silent card
--     loss (this codebase's Finding-6 doctrine).
--
--     ⚠️ HISTORY, NOT TODAY'S BEHAVIOUR. S44 / D-18 removed the refusal the
--     paragraph above argues about: `Bridge.move_attachment_card_to_deck` now
--     REGROUPS a collapsed box (`_lone_deck_card_at_home` + `group({card,
--     lone})` + a re-registered deck GUID, all synchronous), because the premise
--     the refusal rested on -- "group() consumes both objects, leaving
--     `_deck_contains_guid` nothing to verify against" -- was measured false in
--     the S43 drive (docs/dev/driving_the_game.md §4.0.aa). So the widened gate
--     now buys a real MIRROR rather than a clean refusal, and the two examples
--     below assert the regroup, not the refusal that this header used to name.
--     The gate's own claim -- that the call gets through instead of answering a
--     headless `true` -- is what they still pin, and it is unchanged.
--
-- D2. `Actions.use_spelleater` (actions.lua:2496) called
--     `Bridge.discard_hand_card_by_name` BARE, inside an activation flow, ahead
--     of the state writes and the callback. Every legacies.lua site wraps the
--     same class of call in `guarded_bridge_call` (legacies.lua:47) precisely so
--     a bridge fault cannot skip what follows it.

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
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("bridge")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S42 Task D", function()
    local unit_card

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._deck_objects = {}
        Bridge._in_flight_take_guids = {}
        -- Strict by default, the same rule spec/s42_bridge_spec.lua sets: the
        -- shared mock answers EVERY guid with a fresh throwaway object, so an
        -- example could otherwise "resolve" a card that is not on the table.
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

    ---Seat `u1` with a resolvable unit card so
    ---`Bridge._compute_attachment_target` produces a real dock.
    ---@param attachments table
    ---@return string unit_id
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
        return "u1"
    end

    ---A Card resting on the table at an explicit position.
    ---DECK_HOME_POSITIONS.player1 is (17, _, -13); a collapsed last card was
    ---measured at 0.00 from that home, resting y 0.95-1.00.
    ---@param guid string
    ---@param name string
    ---@param x number
    ---@param y number
    ---@param z number
    ---@param gliding? boolean model a card still smooth-moving over the home
    ---@return table card, table calls
    local function card_at(guid, name, x, y, z, gliding)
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
            isSmoothMoving = function()
                return gliding == true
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

    ---@param calls table
    ---@param name string
    ---@return table|nil
    local function first_call(calls, name)
        for _, c in ipairs(calls) do
            if c.name == name then
                return c
            end
        end
        return nil
    end

    ---Wrap a Bridge function in a spy that still calls the real one, so an
    ---example measures BOTH "the gate let it through" and "the primitive did
    ---the job". `_tts_mock.restore()` puts the original back.
    ---@param name string
    ---@return table spy
    local function spy_on_bridge(name)
        local real = Bridge[name]
        local s = spy.new(function(...)
            return real(...)
        end)
        Bridge[name] = s
        return s
    end

    local function capture_prints()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        return lines
    end

    local function any_line_matches(lines, needle)
        for _, l in ipairs(lines) do
            if string.find(l, needle, 1, true) then
                return true
            end
        end
        return false
    end

    -- =========================================================
    -- D1. The gate.
    -- =========================================================

    describe("the collapsed-deck gate in front of the deck mirrors", function()
        it("mirror_deck_equip docks the lone Card when the deck box no longer resolves", function()
            -- Collapse shape (i): a later frame after the take that emptied the
            -- box. `_resolve_deck` answers nil -- its zone-scan fallback is
            -- Deck-only -- and the seat's last card is lying at the home. Today
            -- the mirror's headless arm reports SUCCESS and moves nothing,
            -- which is exactly CA-41.
            local uid = seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local lone, calls = card_at("lone42d", "Great Shield", 17, 0.95, -13)
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42d = lone })
            local slot = Bridge._compute_attachment_target(uid)
            local taken = spy_on_bridge("take_deck_card_to_attachment_slot")
            local done = spy.new(function() end)

            local ok = Phases.mirror_deck_equip("player1", uid, "Great Shield", "[S42 D1] the tutored item", done)

            assert.is_true(ok)
            assert.spy(taken).was.called(1)
            local moved = first_call(calls, "setPositionSmooth")
            assert.is_table(moved, "the lone card itself is what moves onto the dock")
            assert.are.equal(slot.target.x, moved.arg.x)
            assert.are.equal(slot.target.z, moved.arg.z)
            assert.are.equal(
                "lone42d",
                EffectRegistry.attachment_guid(State.units[uid], 1),
                "and it is BOUND -- an unbound attachment is a card no later swap or defeat can move"
            )
            assert.spy(done).was.called(1)
            assert.is_true(done.calls[1].vals[1])
        end)

        it("mirror_deck_equip stays headless when nothing at all is at the deck home", function()
            -- The control the widening must not break: with no deck box AND no
            -- card at the home there is no physical layer, so the logical equip
            -- IS the state. Refusing here turns a deck-sourced equip into a
            -- no-op that still charges echo.
            local uid = seat_unit({ "Great Shield" })
            State.players.player1.deck = {}
            local taken = spy_on_bridge("take_deck_card_to_attachment_slot")
            local done = spy.new(function() end)

            local ok = Phases.mirror_deck_equip("player1", uid, "Great Shield", "[S42 D1] headless", done)

            assert.is_true(ok)
            assert.spy(taken).was_not.called()
            assert.is_nil(EffectRegistry.attachment_guid(State.units[uid], 1))
            assert.spy(done).was.called(1)
            assert.is_true(done.calls[1].vals[1])
        end)

        it("mirror_deck_equip stays headless when a loose Card is at the home but the engine lists more", function()
            -- 🔴 THE CORROBORATION RULE DECIDES THIS, and the decision is
            -- HEADLESS rather than REFUSED. A nil resolve plus an engine list
            -- holding 2+ cards is not a collapsed box: it is a box the player
            -- has dragged further than DECK_HOME_RADIUS off home, or hidden,
            -- with some unrelated same-named card lying near the home. The card
            -- at the home is NOT the deck (`_locate_lone_deck_card`'s own
            -- rule), so there is nothing this mirror may move -- and that is
            -- the headless situation, not a divergence to repair.
            --
            -- Refusing instead would make Barter and Call to Arms print "the
            -- swap is off" and charge nothing whenever a stray card happens to
            -- rest near the deck home, which is the no-op-that-still-costs-echo
            -- collapse `Phases.mirror_deck_equip`'s own doc block forbids.
            local uid = seat_unit({ "Great Shield" })
            State.players.player1.deck = { "Great Shield", "Alpha", "Charlie" }
            local lone, calls = card_at("stray42d", "Great Shield", 17, 0.95, -13)
            _G.getAllObjects = function()
                return { lone }
            end
            world({ stray42d = lone })
            local taken = spy_on_bridge("take_deck_card_to_attachment_slot")
            local done = spy.new(function() end)

            local ok = Phases.mirror_deck_equip("player1", uid, "Great Shield", "[S42 D1] uncorroborated", done)

            assert.is_true(ok, "headless, not refused")
            assert.spy(taken).was_not.called()
            assert.is_nil(first_call(calls, "setPositionSmooth"), "and the stray card is not touched")
            assert.is_nil(EffectRegistry.attachment_guid(State.units[uid], 1))
            assert.spy(done).was.called(1)
        end)

        it("mirror_deck_unequip WIDENS the gate too (session ruling, 2026-09-15)", function()
            -- 🔴 THE RULING OVERTURNS TASK D'S ASYMMETRY. Opening this gate
            -- onto `Bridge.move_attachment_card_to_deck` bought the primitive's
            -- own clean REFUSAL, which Barter's sole call site turns into a full
            -- rollback and a player-visible "the swap is off" (spells.lua
            -- ~6848-6868). That beats reporting headless success here and
            -- leaving the returned card docked on a unit that no longer carries
            -- it, which a later resync deletes from the game silently
            -- (Finding-6: a silent physical no-op is worse than the card
            -- visibly doing nothing).
            --
            -- 🔴 S44 (D-18) TURNS THAT REFUSAL INTO A MIRROR, and the gate is
            -- what makes the improvement reachable at all: the primitive now
            -- REGROUPS the docked card with the lone Card, so the swap goes
            -- through instead of rolling back. The gate's own claim -- that the
            -- call gets through rather than answering a headless `true` -- is
            -- unchanged and is what `put` still measures.
            --
            -- 🔴 THE DECK LIST IS BARTER'S REAL ONE -- S42 review round F1. This
            -- example used to set `deck = {}`, a state the gate's only
            -- production caller cannot present, which isolated it from the
            -- corroboration rule that actually decides this direction (see the
            -- guard below). At the call site the engine's list holds the
            -- still-listed TUTORED item and nothing else, because Barter now
            -- inserts `returned` AFTER this mirror rather than before it.
            -- spec/s42_barter_collapse_spec.lua drives the whole resolver over
            -- the same collapse; this example keeps the mirror itself pinned.
            seat_unit({})
            State.players.player1.deck = { "S42 Tutored Blade" }
            local lone = card_at("lone42e", "S42 Tutored Blade", 17, 0.95, -13)
            local docked = card_at("docked42e", "S42 Greatblade", -14, 1.2, -19.5)
            local formed = _tts_mock.make_object({
                type = "Deck",
                tag = "Deck",
                guid = "fresh42e",
                _contained_objects = { { GUID = "docked42e" }, { GUID = "lone42e" } },
                -- No real TTS Deck lacks getQuantity (review round L3-fixtures-3).
                getQuantity = function()
                    return 2
                end,
            })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42e = lone, docked42e = docked })
            _G.group = function()
                world({ fresh42e = formed })
                return { formed }
            end
            -- The spy WRAPS the real primitive and still calls it, so this
            -- measures both halves: the gate let the call through (count), and
            -- the primitive did the job (return).
            local put = spy_on_bridge("move_attachment_card_to_deck")

            local ok = Phases.mirror_deck_unequip("player1", "u1", "S42 Greatblade", "docked42e")

            assert.is_true(ok, "S44: the primitive regroups now, so the mirror succeeds")
            assert.spy(put).was.called(1)
            assert.are.equal("fresh42e", Bridge._deck_guids.player1)
        end)

        it("mirror_deck_unequip stays headless when the engine still lists TWO cards", function()
            -- 🔴 THE DECIDING RULE FOR THIS DIRECTION, PINNED -- S42 review
            -- round F1. `_lone_deck_card_at_home`'s corroboration refuses a lone
            -- Card whenever the engine's list holds more than one entry, and
            -- `Bridge.deck_is_present` shares it, so the gate above opens ONLY
            -- on a one-entry list. This is the pre-fix Barter shape: the tutored
            -- item still listed plus `returned`, inserted on the line above the
            -- mirror. It closed the widened gate at the only call site in the
            -- game -- the mirror answered headless `true` over a collapsed box
            -- and the returned card stayed docked -- which is why the caller now
            -- inserts AFTER the mirror instead.
            --
            -- The rule itself is correct and stays: a nil resolve plus a list of
            -- 2+ is a box dragged off home with a stray card near it, not a
            -- collapse. What changed is the caller, not the rule.
            seat_unit({})
            State.players.player1.deck = { "S42 Tutored Blade", "S42 Greatblade" }
            local lone = card_at("lone42e2", "S42 Tutored Blade", 17, 0.95, -13)
            local docked = card_at("docked42e2", "S42 Greatblade", -14, 1.2, -19.5)
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42e2 = lone, docked42e2 = docked })
            local put = spy_on_bridge("move_attachment_card_to_deck")

            local ok = Phases.mirror_deck_unequip("player1", "u1", "S42 Greatblade", "docked42e2")

            assert.is_true(ok, "uncorroborated: headless, exactly as the equip mirror answers it")
            assert.spy(put).was_not.called()
        end)

        it("mirror_deck_unequip stays headless when nothing at all is at the deck home", function()
            -- The control the widening must not break: no box AND no card at
            -- the deck home is genuinely headless (busted, a Deck-Importer
            -- game before unpack), so the primitive must not be called at all.
            seat_unit({})
            State.players.player1.deck = {}
            local put = spy_on_bridge("move_attachment_card_to_deck")

            local ok = Phases.mirror_deck_unequip("player1", "u1", "S42 Greatblade", "docked42x")

            assert.is_true(ok, "headless -- there is no physical layer to refuse against")
            assert.spy(put).was_not.called()
        end)

        -- 🔴 S44 (D-18) FLIPS BOTH EXAMPLES BELOW, AND THE PREMISE THEY PINNED.
        -- They used to assert the two early refusals, on the reasoning that
        -- `group()` consumes both objects into a new Deck with a new GUID and
        -- leaves `_deck_contains_guid` nothing to verify against. MEASURED FALSE
        -- in the S43 live drive (docs/dev/driving_the_game.md §4.0.aa):
        -- `group()` RETURNS the new Deck in the same frame, type "Deck",
        -- quantity 2, fresh GUID. So the primitive regroups, synchronously, and
        -- the widened gate above now buys a real mirror rather than a clean
        -- refusal. spec/s44_d18_regroup_spec.lua carries the full matrix; these
        -- two keep the SHAPES pinned here, next to the gate they justify.
        --
        -- `_G.group` is not defined by spec/tts_mock.lua (only listed in
        -- ISOLATED_MOCKS), so each example installs its own and snapshot/restore
        -- puts it back to absent.
        it("move_attachment_card_to_deck REGROUPS a collapsed box -- nil resolve", function()
            State.players.player1.deck = {}
            local lone = card_at("lone42f", "S42 Greatblade", 17, 0.95, -13)
            local docked, docked_calls = card_at("docked42f", "S42 Greatblade", -14, 1.2, -19.5)
            local formed = _tts_mock.make_object({
                type = "Deck",
                tag = "Deck",
                guid = "fresh42f",
                _contained_objects = { { GUID = "docked42f" }, { GUID = "lone42f" } },
                getQuantity = function()
                    return 2
                end,
            })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42f = lone, docked42f = docked })
            local grouped = {}
            _G.group = function(objs)
                table.insert(grouped, objs)
                world({ fresh42f = formed })
                return { formed }
            end

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked42f")

            assert.is_true(moved, "reason: " .. tostring(reason))
            assert.are.equal(1, #grouped)
            assert.are.equal(docked, grouped[1][1], "the docked card first, the lone card second")
            assert.are.equal(lone, grouped[1][2])
            local unlock = first_call(docked_calls, "setLock")
            assert.is_table(unlock, "the docked card IS touched now -- unlocked...")
            assert.is_false(unlock.arg)
            assert.is_table(first_call(docked_calls, "setPosition"), "...and lifted onto the lone card")
            assert.are.equal("fresh42f", Bridge._deck_guids.player1, "and the fresh GUID is registered")
        end)

        it("move_attachment_card_to_deck REGROUPS a resolve that has degenerated to a bare Card too", function()
            -- The second shape: the seat's cached deck GUID names the collapsed
            -- card, so `_resolve_deck` answers a `Card` rather than nil. The
            -- stale cache is what makes the re-registration load-bearing here.
            State.players.player1.deck = {}
            local lone = card_at("lone42k", "S42 Greatblade", 17, 0.95, -13)
            local docked, docked_calls = card_at("docked42k", "S42 Greatblade", -14, 1.2, -19.5)
            local formed = _tts_mock.make_object({
                type = "Deck",
                tag = "Deck",
                guid = "fresh42k",
                _contained_objects = { { GUID = "docked42k" }, { GUID = "lone42k" } },
                getQuantity = function()
                    return 2
                end,
            })
            Bridge._deck_guids.player1 = "lone42k"
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42k = lone, docked42k = docked })
            local grouped = {}
            _G.group = function(objs)
                table.insert(grouped, objs)
                world({ fresh42k = formed })
                return { formed }
            end

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked42k")

            assert.is_true(moved, "reason: " .. tostring(reason))
            assert.are.equal(1, #grouped)
            assert.is_table(first_call(docked_calls, "setPosition"))
            assert.are.equal("fresh42k", Bridge._deck_guids.player1, "the dead GUID is replaced, not chased")
        end)
    end)

    -- =========================================================
    -- D1.1. Bridge.deck_is_present -- the name-agnostic predicate.
    -- =========================================================

    describe("Bridge.deck_is_present", function()
        it("is true for a deck box that resolves", function()
            local box = _tts_mock.make_object({ guid = "box42", type = "Deck" })
            Bridge._deck_guids.player1 = "box42"
            world({ box42 = box })

            assert.is_true(Bridge.deck_is_present("player1"))
        end)

        it("is true for a collapsed box: a resting Card at the home the engine's list corroborates", function()
            State.players.player1.deck = { "Great Shield" }
            local lone = card_at("lone42g", "Great Shield", 17, 0.95, -13)
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42g = lone })

            assert.is_true(Bridge.deck_is_present("player1"), "a bare Card at the home IS that seat's deck")
        end)

        it("is NAME-AGNOSTIC -- presence is not a tutor lookup", function()
            -- `_locate_lone_deck_card` answers "is the lone card the one I
            -- asked for"; this answers "is there a deck at all". Folding the
            -- name test in would make the gate refuse every equip whose item is
            -- not the last card, which is the headless arm all over again.
            State.players.player1.deck = { "Something Else" }
            local lone = card_at("lone42h", "Something Else", 17, 0.95, -13)
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42h = lone })

            assert.is_true(Bridge.deck_is_present("player1"))
        end)

        it("is false when there is no box and nothing at the home", function()
            State.players.player1.deck = {}

            assert.is_false(Bridge.deck_is_present("player1"))
        end)

        it("is false when the only Card at the home is still SMOOTH-MOVING", function()
            -- E.4's live defect: `Bridge.draw_card` leaves `smooth` at its
            -- default, so TTS spawns the drawn card AT the deck home at resting
            -- height and glides it away over ~30 frames. For those frames it is
            -- a candidate at distance 0.00 -- and it is not the deck.
            State.players.player1.deck = { "Great Shield" }
            local flying = card_at("fly42i", "Great Shield", 17, 0.95, -13, true)
            _G.getAllObjects = function()
                return { flying }
            end
            world({ fly42i = flying })

            assert.is_false(Bridge.deck_is_present("player1"))
        end)

        it("is false when the engine's own list still holds more than one card", function()
            State.players.player1.deck = { "Alpha", "Bravo", "Charlie" }
            local lone = card_at("lone42j", "Alpha", 17, 0.95, -13)
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone42j = lone })

            assert.is_false(Bridge.deck_is_present("player1"), "a loose card beside a hidden box is not the deck")
        end)

        it("never throws when _resolve_deck faults", function()
            Bridge._resolve_deck = function()
                error("stale userdata")
            end
            State.players.player1.deck = {}
            local present
            assert.has_no.errors(function()
                present = Bridge.deck_is_present("player1")
            end)
            assert.is_false(present)
        end)
    end)

    -- =========================================================
    -- D2. Spelleater's mirror.
    -- =========================================================

    describe("Actions.use_spelleater guards its bridge mirror", function()
        local function bearer()
            local uid = State.add_test_unit({
                unit_id = "s42_spelleater",
                owner = "player1",
                max_health = 20,
                health = 10,
                position = { 0, 1, 0 },
                attachments = { "Spelleater Mask" },
            })
            State.players.player1.hand = { "Twin Flames", "Healing Light" }
            State.activation_order = {
                last_player = "player2",
                player1_done = false,
                player2_done = false,
            }
            Actions.begin_activation(uid)
            return uid
        end

        it("still records the use, heals and reports when the physical discard throws", function()
            -- 🔴 THE THROW USED TO ESCAPE. `Bridge.discard_hand_card_by_name`
            -- ran bare at actions.lua:2496, ahead of `spelleater_used`,
            -- `Combat.recover_health` and the callback -- so a fault in the
            -- physical mirror silently cancelled the whole ability AFTER the
            -- card had already left the logical hand, and the relic could then
            -- be used a second time in the same activation.
            local uid = bearer()
            Bridge.discard_hand_card_by_name = function()
                error("stale userdata on the hand card")
            end
            local result

            Actions.use_spelleater(uid, "Twin Flames", function(r)
                result = r
            end)

            assert.is_table(result, "the callback must still fire")
            assert.is_true(result.valid)
            assert.are.equal(15, State.units[uid].health)
            assert.is_true(State.current_activation.spelleater_used, "and the once-per-activation cap still latches")
        end)

        it("says so in chat rather than swallowing the fault", function()
            local uid = bearer()
            Bridge.discard_hand_card_by_name = function()
                error("stale userdata on the hand card")
            end
            local lines = capture_prints()

            Actions.use_spelleater(uid, "Twin Flames", function() end)

            assert.is_true(
                any_line_matches(lines, "[Spelleater]"),
                "a silent swallow leaves a card in the hand bar that the engine says is discarded: "
                    .. table.concat(lines, " | ")
            )
        end)

        it("still calls the mirror on the happy path", function()
            local uid = bearer()
            local discarded = spy.new(function() end)
            Bridge.discard_hand_card_by_name = discarded

            Actions.use_spelleater(uid, "Twin Flames", function() end)

            -- S92 fix round: a third argument (the arrival stamp) rides along.
            assert.spy(discarded).was.called_with("player1", "Twin Flames", match._)
            assert.are.equal(15, State.units[uid].health)
        end)
    end)
end)
