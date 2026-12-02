-- S44 Stage A -- D-18: `Bridge.move_attachment_card_to_deck` REGROUPS with the
-- lone Card a collapsed deck box left at the seat's deck home, instead of
-- refusing on it.
--
-- The register row S42 opened and S43 carried: the primitive had TWO early
-- refusal arms for a collapsed box -- a nil `_resolve_deck`, and a resolve that
-- is not type "Deck" -- and the S42 review round put them there deliberately,
-- because `group()` consumes BOTH sources into a brand-new Deck with a NEW GUID
-- and `_deck_contains_guid` then had nothing to verify against.
--
-- 🔴 THAT PREMISE WAS MEASURED AND IS FALSE (docs/dev/driving_the_game.md
-- §4.0.aa, S43 live probe): `group({card_a, card_b})` RETURNS the new Deck in
-- the SAME frame -- type "Deck", quantity 2, a fresh GUID that is neither
-- source's -- and both source objects resolve to nil from that frame on. The
-- return value IS the thing to verify against, and nothing needs a frame wait.
-- So the primitive can do the job synchronously and its `(moved, reason)`
-- contract is unchanged (session ruling R-S44-1).
--
-- Every example here drives the REAL primitive over a hand-built collapse. The
-- `_G.group` each one installs returns `{ deck }` synchronously, which is the
-- measured shape; `_G.group` is NOT defined by spec/tts_mock.lua (it is only
-- listed in ISOLATED_MOCKS, so snapshot/restore puts it back to absent).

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

describe("S44 D-18: the deck-return primitive regroups with a lone Card", function()
    -- DECK_HOME_POSITIONS.player1 is (17, _, -13); a collapsed last card was
    -- measured at 0.00 from that home, resting y 0.95-1.00.
    local HOME_X, HOME_Y, HOME_Z = 17, 0.95, -13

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
        -- Strict by default: the shared mock answers EVERY guid with a fresh
        -- throwaway object, so an example could otherwise "resolve" a card that
        -- is not on the table (spec/s37_deck_mirror_spec.lua:2676-2678).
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

    ---A Card with every mutator recorded, so an example can assert both what
    ---was done to it and what was NOT.
    ---@param guid string
    ---@param opts table|nil { name=, pos=, locked=, gliding= }
    ---@return table card, table calls
    local function make_card(guid, opts)
        opts = opts or {}
        local pos = opts.pos or { x = -14, y = 1.2, z = -19.5 }
        local calls = {}
        local card = _tts_mock.make_object({
            type = "Card",
            tag = "Card",
            guid = guid,
            getName = function()
                return opts.name or "S44 Greatblade"
            end,
            getPosition = function()
                return { x = pos.x, y = pos.y, z = pos.z }
            end,
            getLock = function()
                return opts.locked == true
            end,
            isSmoothMoving = function()
                return opts.gliding == true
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

    ---The bare Card a collapsed box leaves at the seat's deck home.
    ---@param guid string
    ---@param name string
    ---@param opts table|nil
    ---@return table card, table calls
    local function lone_card_at_home(guid, name, opts)
        opts = opts or {}
        opts.name = name
        opts.pos = { x = HOME_X, y = HOME_Y, z = HOME_Z }
        return make_card(guid, opts)
    end

    ---The Deck `group()` hands back: a fresh GUID that is neither source's, and
    ---ContainedObjects holding both.
    ---
    ---🔴 `getQuantity` IS ON BY DEFAULT, answering 2 -- review round L3-fixtures-3.
    ---No real TTS Deck lacks the method, and a fixture that omits it cannot tell
    ---a GUID verify from a count verify: with `getQuantity` absent everywhere,
    ---hoisting the count above `_deck_contains_guid` left the whole suite green.
    ---`opts.quantity` sets another answer (0 is the shape the S44 live drive
    ---measured in the frame of the swap); `opts.no_quantity` models a host that
    ---genuinely has no such method.
    ---@param guid string
    ---@param contained table|nil rows, or nil for an UNREADABLE deck
    ---@param opts table|nil { quantity=, no_quantity= }
    ---@return table
    local function formed_deck(guid, contained, opts)
        opts = opts or {}
        local fields = {
            type = "Deck",
            tag = "Deck",
            guid = guid,
            getPosition = function()
                return { x = HOME_X, y = 1.05, z = HOME_Z }
            end,
        }
        if contained then
            fields._contained_objects = contained
        end
        if not opts.no_quantity then
            local qty = opts.quantity or 2
            fields.getQuantity = function()
                return qty
            end
        end
        return _tts_mock.make_object(fields)
    end

    ---Capture the `[Bridge]` beacons this call prints. The confirmation arm is
    ---a BEACON, never a return value (ruling R-S44-5), so this is the only
    ---observable the verify has.
    ---@return table lines
    local function capture_prints()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        return lines
    end

    ---@param lines table
    ---@return boolean
    local function said_unconfirmed(lines)
        for _, l in ipairs(lines) do
            if string.find(l, "could not confirm it in this frame", 1, true) then
                return true
            end
        end
        return false
    end

    ---Install `_G.group`. `answer(objs)` returns whatever the example wants
    ---`group()` to answer; omit it to fault instead.
    ---@param answer function|nil
    ---@return table calls every argument list group() was handed
    local function install_group(answer)
        local calls = {}
        _G.group = function(objs)
            table.insert(calls, objs)
            if not answer then
                error("TTS refused the group")
            end
            return answer(objs)
        end
        return calls
    end

    ---Resolve exactly these guids and nothing else.
    ---@param map table<string, table>
    local function world(map)
        _G.getObjectFromGUID = function(g)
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

    ---@param calls table
    ---@param name string
    ---@return table|nil
    local function last_call(calls, name)
        local found
        for _, c in ipairs(calls) do
            if c.name == name then
                found = c
            end
        end
        return found
    end

    -- =========================================================
    -- The two shapes that used to refuse.
    -- =========================================================

    describe("the regroup", function()
        it("regroups when _resolve_deck answers nil -- collapse shape (i)", function()
            -- A later frame after the take that emptied the box: the Deck
            -- GameObject is gone, its last card is lying at the home, and
            -- `_resolve_deck`'s zone-scan fallback is Deck-only so it answers
            -- nil. The engine's list holds exactly the one card -- Barter's own
            -- shape at the mirror, since it inserts `returned` AFTER the call.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44a", "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked44a")
            local formed = formed_deck("fresh44a", { { GUID = "docked44a" }, { GUID = "lone44a" } })
            local consumed = false
            _G.getAllObjects = function()
                if consumed then
                    return { formed }
                end
                return { lone }
            end
            world({ lone44a = lone, docked44a = docked })
            local group_calls = install_group(function()
                -- 🔴 THE MEASURED SHAPE: both sources are gone from this frame
                -- on and only the fresh GUID resolves.
                consumed = true
                world({ fresh44a = formed })
                return { formed }
            end)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44a")

            assert.is_true(moved, "reason: " .. tostring(reason))
            assert.is_nil(reason)
            assert.are.equal(1, #group_calls, "grouped exactly once")
            assert.are.equal(2, #group_calls[1])
            assert.are.equal(docked, group_calls[1][1], "the DOCKED card is the first of the pair")
            assert.are.equal(lone, group_calls[1][2], "the lone card is the second")
            local unlock = first_call(docked_calls, "setLock")
            assert.is_table(unlock, "the docked card is unlocked -- a locked card ignores setPosition")
            assert.is_false(unlock.arg)
            local lift = first_call(docked_calls, "setPosition")
            assert.is_table(lift, "and lifted above the lone card before the group")
            assert.are.equal(HOME_X, lift.arg.x)
            assert.are.equal(HOME_Z, lift.arg.z)
            assert.is_true(lift.arg.y > HOME_Y, "above it, not on it")
        end)

        it("REGISTERS the formed deck, so the next resolve does not chase the dead GUID", function()
            -- 🔴 THE POSTCONDITION THE REGISTER NAMED. `group()` gives the new
            -- Deck a GUID that is neither source's, so a primitive that regroups
            -- without refreshing `Bridge._deck_guids` leaves the seat's cached
            -- deck GUID naming an object TTS has destroyed -- and every later
            -- physical deck op for that seat then falls through to a full
            -- `getAllObjects` walk, or finds nothing at all.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44b", "S44 Tutored Blade")
            local docked = make_card("docked44b")
            local formed = formed_deck("fresh44b", { { GUID = "docked44b" }, { GUID = "lone44b" } })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44b = lone, docked44b = docked })
            install_group(function()
                world({ fresh44b = formed })
                return { formed }
            end)

            local moved = Bridge.move_attachment_card_to_deck("player1", "docked44b")

            assert.is_true(moved)
            assert.are.equal("fresh44b", Bridge._deck_guids.player1, "the FRESH guid, not the lone card's")
            assert.are.equal(formed, Bridge._deck_objects.player1)
        end)

        it("regroups when the resolve has degenerated to a bare Card -- collapse shape (ii)", function()
            -- The seat's cached deck GUID names the collapsed card itself, so
            -- `_resolve_deck` answers a `Card` rather than nil. This was the
            -- SECOND refusal arm, and the one a partial fix walks straight into.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44c", "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked44c")
            local formed = formed_deck("fresh44c", { { GUID = "docked44c" }, { GUID = "lone44c" } })
            Bridge._deck_guids.player1 = "lone44c"
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44c = lone, docked44c = docked })
            local group_calls = install_group(function()
                world({ fresh44c = formed })
                return { formed }
            end)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44c")

            assert.is_true(moved, "reason: " .. tostring(reason))
            assert.are.equal(1, #group_calls)
            assert.are.equal(docked, group_calls[1][1])
            assert.are.equal(lone, group_calls[1][2])
            assert.are.equal("fresh44c", Bridge._deck_guids.player1, "and the stale cache is replaced")
            assert.is_table(first_call(docked_calls, "setPosition"))
        end)

        it("is SILENT when the formed deck's rows confirm the card by GUID", function()
            -- (a) The clean confirmation. The beacon is the whole observable of
            -- the verify now, so "no beacon" is the assertion that a healthy
            -- regroup says nothing to the seat.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44d0", "S44 Tutored Blade")
            local docked = make_card("docked44d0")
            local formed = formed_deck("fresh44d0", { { GUID = "docked44d0" }, { GUID = "lone44d0" } })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44d0 = lone, docked44d0 = docked })
            install_group(function()
                world({ fresh44d0 = formed })
                return { formed }
            end)
            local lines = capture_prints()

            local moved = Bridge.move_attachment_card_to_deck("player1", "docked44d0")

            assert.is_true(moved)
            assert.are.equal(0, #lines, "a confirmed merge is silent: " .. table.concat(lines, " | "))
        end)

        it("confirms on the COUNT when the rows answer false -- an empty row list is not a failure", function()
            -- 🔴 (b), AND THE SHAPE THE HEDGE WAS WRITTEN FOR (review round
            -- L1-d18-2). `_deck_contained` returns an EMPTY `ContainedObjects`
            -- table as-is, so `_deck_contains_guid` answers `false`, NOT `nil` --
            -- rows TTS has not serialized yet look exactly like "the card is
            -- not in there". A deck formed one statement ago out of two named
            -- objects cannot honestly hold zero rows, so the count is consulted
            -- on `false` as well as on `nil`, and the answer is success.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44d", "S44 Tutored Blade")
            local docked = make_card("docked44d")
            local formed = formed_deck("fresh44d", {}, { quantity = 2 })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44d = lone, docked44d = docked })
            install_group(function()
                world({ fresh44d = formed })
                return { formed }
            end)
            local lines = capture_prints()

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44d")

            assert.is_true(moved, "reason: " .. tostring(reason))
            assert.is_nil(reason)
            assert.are.equal(0, #lines, "and silently: the count settled it: " .. table.concat(lines, " | "))
        end)

        it("confirms on the COUNT when the rows are readable but name other cards", function()
            -- The same arm reached the other way: the rows ARE serialized and
            -- this GUID is not among them. Still `true` -- the group answered a
            -- Deck, so the card is inside it and a `false` here would describe
            -- nothing that exists (ruling R-S44-5).
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44d2", "S44 Tutored Blade")
            local docked = make_card("docked44d2")
            local formed = formed_deck("fresh44d2", { { GUID = "somebody" }, { GUID = "lone44d2" } })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44d2 = lone, docked44d2 = docked })
            install_group(function()
                world({ fresh44d2 = formed })
                return { formed }
            end)
            local lines = capture_prints()

            local moved = Bridge.move_attachment_card_to_deck("player1", "docked44d2")

            assert.is_true(moved)
            assert.are.equal(0, #lines)
        end)
    end)

    -- =========================================================
    -- What still refuses, and refuses before touching the card.
    -- =========================================================

    describe("the refusals that survive", function()
        it("still refuses when the engine's list holds more than one card", function()
            -- `_lone_deck_card_at_home`'s corroboration: a nil resolve plus a
            -- list of 2+ is a box dragged off home with a stray card near it,
            -- not a collapse. The loose card is NOT the deck, so there is
            -- nothing to regroup with.
            State.players.player1.deck = { "S44 Tutored Blade", "S44 Greatblade" }
            local lone = lone_card_at_home("lone44e", "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked44e")
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44e = lone, docked44e = docked })
            local group_calls = install_group(function()
                return {}
            end)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44e")

            assert.is_false(moved)
            assert.are.equal(
                "a loose card at player1's deck home is not the deck -- the engine still lists 2 cards",
                reason
            )
            assert.are.same({}, docked_calls, "and NOTHING was done to the docked card")
            assert.are.equal(0, #group_calls)
        end)

        it("still refuses when the only card at the home is unusable", function()
            -- In flight: another take owns it. `_lone_card_is_usable` rejects
            -- it, the scan counted a candidate, and that is a real divergence
            -- rather than the headless answer -- so the reason says so.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44f", "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked44f")
            Bridge._in_flight_take_guids = { lone44f = true }
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44f = lone, docked44f = docked })
            local group_calls = install_group(function()
                return {}
            end)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44f")

            assert.is_false(moved)
            assert.are.equal(Bridge.LONE_CARD_UNUSABLE_REASON .. " for player1", reason)
            assert.are.same({}, docked_calls)
            assert.are.equal(0, #group_calls)
        end)

        it("still reports the HEADLESS reason when nothing at all is at the deck home", function()
            -- The control the regroup must not break: no box AND no card is a
            -- Deck-Importer game before unpack, and the wording is what
            -- Phases.mirror_deck_unequip's beacon shows the player.
            State.players.player1.deck = {}
            local docked, docked_calls = make_card("docked44g")
            world({ docked44g = docked })
            install_group(function()
                return {}
            end)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44g")

            assert.is_false(moved)
            assert.are.equal(Bridge.NO_DECK_REASON .. " for player1", reason)
            assert.are.same({}, docked_calls)
        end)

        it("reports the LOCATOR's divergence, not the generic wording, on a bare-Card resolve", function()
            -- Shape (ii) with the engine listing two cards: the resolve is a
            -- Card, the locator refuses with a reason of its own, and that
            -- reason wins. "The box has collapsed" and "the loose card at the
            -- home is not the deck" need different remedies, and only the
            -- wording tells them apart.
            State.players.player1.deck = { "S44 Tutored Blade", "S44 Greatblade" }
            local lone = lone_card_at_home("lone44h", "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked44h")
            Bridge._deck_guids.player1 = "lone44h"
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44h = lone, docked44h = docked })

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44h")

            assert.is_false(moved)
            assert.is_string(reason)
            assert.is_true(
                string.find(reason, "still lists 2 cards", 1, true) ~= nil,
                "the locator's own divergence wins over the generic wording: " .. tostring(reason)
            )
            assert.are.same({}, docked_calls)
        end)

        it("keeps the COLLAPSED-BOX wording when a Card resolves but no candidate is at the home", function()
            -- The other half of the same branch, and the reason the original
            -- string is kept: the seat's cached GUID names a Card that is NOT at
            -- the deck home (dragged away, or never was the deck), so the
            -- locator has no candidate to report on and the generic collapse
            -- wording is what the caller's beacon shows.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local stray = make_card("stray44h2", { pos = { x = 0, y = 1, z = 0 } })
            local docked, docked_calls = make_card("docked44h2")
            Bridge._deck_guids.player1 = "stray44h2"
            _G.getAllObjects = function()
                return {}
            end
            world({ stray44h2 = stray, docked44h2 = docked })

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44h2")

            assert.is_false(moved)
            assert.are.equal("the deck box has collapsed to a single card, so the move cannot be confirmed", reason)
            assert.are.same({}, docked_calls)
        end)

        it("refuses BEFORE touching the card when there is no group() at all", function()
            -- 🔴 FAULT-INJECTED GUARD. Headless busted, and any TTS-less host:
            -- `group` is simply absent. Without this arm the card is unlocked
            -- and flung above the deck home first and the fault is only caught
            -- afterwards -- which is the "false means nothing moved" contract
            -- broken for the one situation that can never work.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44i", "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked44i")
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44i = lone, docked44i = docked })
            _G.group = nil

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44i")

            assert.is_false(moved)
            assert.is_string(reason)
            assert.are.same({}, docked_calls, "nothing moved -- the rollback acts on that")
        end)

        it("refuses when the card it was asked to return IS the lone card", function()
            -- 🔴 FAULT-INJECTED GUARD, and the one that loses a card outright:
            -- `group({c, c})` has no defined answer, and a bound attachment
            -- whose physical card has been dragged onto the deck home resolves
            -- to the very object the locator picks. `_regroup_or_park_taken_-
            -- card` carries the same `lone ~= card_obj` test for the same
            -- reason.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone, lone_calls = lone_card_at_home("lone44j", "S44 Tutored Blade")
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44j = lone })
            local group_calls = install_group(function()
                return {}
            end)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "lone44j")

            assert.is_false(moved)
            assert.is_string(reason)
            assert.are.equal(0, #group_calls, "grouping an object with itself is never attempted")
            assert.are.same({}, lone_calls)
        end)

        it("still refuses a GUID that resolves to nothing, and says so", function()
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44k", "S44 Tutored Blade")
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44k = lone })
            local group_calls = install_group(function()
                return {}
            end)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "ghost44k")

            assert.is_false(moved)
            assert.are.equal("card ghost44k is not on the table", reason)
            assert.are.equal(0, #group_calls)
        end)
    end)

    -- =========================================================
    -- The group itself failing: `false` must still mean nothing moved.
    -- =========================================================

    describe("when the group does not form a deck", function()
        ---@param answer function|nil
        ---@return boolean moved, string|nil reason, table docked_calls, table home
        local function drive_failing_group(answer, guid_stem)
            State.players.player1.deck = { "S44 Tutored Blade" }
            local home = { x = -8, y = 1.2, z = 7 }
            local lone = lone_card_at_home("lone" .. guid_stem, "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked" .. guid_stem, { pos = home, locked = true })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ ["lone" .. guid_stem] = lone, ["docked" .. guid_stem] = docked })
            install_group(answer)

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked" .. guid_stem)
            return moved, reason, docked_calls, home
        end

        it("puts the card back -- position AND lock -- when group() faults", function()
            local moved, reason, calls, home = drive_failing_group(nil, "44l")

            assert.is_false(moved)
            assert.is_true(
                string.find(tostring(reason), "regrouping with the lone card failed", 1, true) ~= nil,
                "the reason must name the regroup, not the deck: " .. tostring(reason)
            )
            local last_pos = last_call(calls, "setPosition")
            assert.is_table(last_pos, "the card was staged, so it must be put back")
            assert.are.equal(home.x, last_pos.arg.x)
            assert.are.equal(home.z, last_pos.arg.z)
            local relock = last_call(calls, "setLock")
            assert.is_true(relock.arg == true, "and re-locked, or it drifts on the next bump")
        end)

        it("puts the card back when group() forms nothing", function()
            local moved, reason, calls, home = drive_failing_group(function()
                return {}
            end, "44m")

            assert.is_false(moved)
            assert.is_string(reason)
            local last_pos = last_call(calls, "setPosition")
            assert.are.equal(home.x, last_pos.arg.x)
            assert.are.equal(home.z, last_pos.arg.z)
            assert.is_true(last_call(calls, "setLock").arg == true)
        end)

        it("puts the card back when group() answers something that is not a Deck", function()
            -- 🔴 THE RESULT IS THE EVIDENCE, NOT THE ABSENCE OF A THROW
            -- (`_regroup_or_park_taken_card`'s own doctrine). A `group` that
            -- returned the sources unchanged would otherwise read as success.
            local not_a_deck = make_card("notadeck44n")
            local moved, reason, calls, home = drive_failing_group(function()
                return { not_a_deck }
            end, "44n")

            assert.is_false(moved)
            assert.is_string(reason)
            local last_pos = last_call(calls, "setPosition")
            assert.are.equal(home.x, last_pos.arg.x)
            assert.are.equal(home.z, last_pos.arg.z)
        end)
    end)

    -- =========================================================
    -- The verify is a BEACON, never a return value (ruling R-S44-5).
    -- =========================================================

    describe("verification after a successful group", function()
        it("falls back to the formed deck's quantity when its rows cannot be read", function()
            -- `_deck_contains_guid` answers nil for a deck whose getData()
            -- carries no ContainedObjects. The group itself SUCCEEDED, and the
            -- formed deck says it holds two cards -- the two that went into it
            -- -- so this is a confirmation, not a guess, and nothing is said.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44o", "S44 Tutored Blade")
            local docked = make_card("docked44o")
            local formed = formed_deck("fresh44o", nil, { quantity = 2 })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44o = lone, docked44o = docked })
            install_group(function()
                world({ fresh44o = formed })
                return { formed }
            end)
            local lines = capture_prints()

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44o")

            assert.is_true(moved, "reason: " .. tostring(reason))
            assert.are.equal(0, #lines)
        end)

        it("BEACONS, and still reports success, when neither the rows nor the count can see it", function()
            -- 🔴 (c), AND THIS IS THE NORMAL LIVE OUTCOME, not an edge. Measured
            -- on the real table in the S44 drive: in the frame of the swap the
            -- formed deck answered `getQuantity()` 0 and both source cards still
            -- resolved, because the tutored take re-collapses the formed deck in
            -- that same frame; a frame later the returned card was lying at the
            -- deck home as the new lone Card. "I cannot confirm it in this
            -- frame" says nothing about whether the merge worked -- so it is one
            -- amber line, and `true`.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44p", "S44 Tutored Blade")
            local docked = make_card("docked44p")
            local formed = formed_deck("fresh44p", nil, { quantity = 0 })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44p = lone, docked44p = docked })
            install_group(function()
                world({ fresh44p = formed })
                return { formed }
            end)
            local lines = capture_prints()

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44p")

            assert.is_true(moved, "the card IS in the formed deck -- a false here is a lie the caller acts on")
            assert.is_nil(reason)
            assert.are.equal(1, #lines, "exactly ONE line: " .. table.concat(lines, " | "))
            assert.is_true(said_unconfirmed(lines), lines[1] or "<nothing>")
        end)

        it("BEACONS when the host has no getQuantity at all", function()
            -- The same arm on a host whose Deck wrapper lacks the method
            -- entirely. Every other fixture in this file carries `getQuantity`
            -- because no real TTS Deck lacks it (review round L3-fixtures-3);
            -- this is the deliberate exception.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44p2", "S44 Tutored Blade")
            local docked = make_card("docked44p2")
            local formed = formed_deck("fresh44p2", nil, { no_quantity = true })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44p2 = lone, docked44p2 = docked })
            install_group(function()
                world({ fresh44p2 = formed })
                return { formed }
            end)
            local lines = capture_prints()

            local moved = Bridge.move_attachment_card_to_deck("player1", "docked44p2")

            assert.is_true(moved)
            assert.is_true(said_unconfirmed(lines), table.concat(lines, " | "))
        end)

        it("does NOT put the card back after a group that succeeded", function()
            -- 🔴 FAULT-INJECTED GUARD. Once `group()` has answered a Deck, both
            -- sources are GONE: the wrapper the primitive is holding names an
            -- object TTS destroyed, so `setPosition` on it either does nothing
            -- or -- worse -- lands on whatever now answers that GUID. The card
            -- is inside the new deck; only the CONFIRMATION failed.
            --
            -- Add `put_card_back()` before that `return true` and this goes red
            -- on the position.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local home = { x = -8, y = 1.2, z = 7 }
            local lone = lone_card_at_home("lone44q", "S44 Tutored Blade")
            local docked, docked_calls = make_card("docked44q", { pos = home, locked = true })
            -- Unconfirmable: no rows, and the count answers 0 (the live shape).
            local formed = formed_deck("fresh44q", nil, { quantity = 0 })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44q = lone, docked44q = docked })
            install_group(function()
                world({ fresh44q = formed })
                return { formed }
            end)
            capture_prints()

            local moved = Bridge.move_attachment_card_to_deck("player1", "docked44q")

            assert.is_true(moved)
            local last_pos = last_call(docked_calls, "setPosition")
            assert.is_table(last_pos, "it was staged for the group")
            assert.are.equal(HOME_X, last_pos.arg.x, "and the LAST move is still the stage, not the dock")
            assert.are.equal(HOME_Z, last_pos.arg.z)
            local relock = last_call(docked_calls, "setLock")
            assert.is_false(relock.arg, "and it is not re-locked either -- there is nothing left to lock")
        end)

        it("REGISTERS the formed deck before verifying, or the verify chases a dead GUID", function()
            -- 🔴 FAULT-INJECTED GUARD, isolated on purpose. The zone-scan
            -- fallback inside `_resolve_deck` is BLINDED here (`getAllObjects`
            -- answers nothing once the group has run) so this example measures
            -- the cache refresh and nothing else. In a live game the Deck-typed
            -- scan would usually find the formed deck lying at the home as well,
            -- which is exactly why the refresh needs its own example: without it
            -- the primitive's correctness rests on a full-table walk that can
            -- pick a different pile.
            --
            -- The return is `true` either way now (ruling R-S44-5), so the
            -- BEACON is what measures this: the deck's rows name the card, but
            -- its count answers 0, so the merge can only be confirmed through a
            -- resolve that reaches the FORMED deck. Delete
            -- `Bridge.set_deck_object(player_key, formed_deck)` and the stale
            -- GUID resolves to nil, the rows read nil, the count says 0, and the
            -- amber line fires.
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44r", "S44 Tutored Blade")
            local docked = make_card("docked44r")
            local formed = formed_deck("fresh44r", { { GUID = "docked44r" }, { GUID = "lone44r" } }, { quantity = 0 })
            Bridge._deck_guids.player1 = "lone44r"
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44r = lone, docked44r = docked })
            install_group(function()
                -- Both sources gone; only the fresh GUID answers, and the scan
                -- sees nothing.
                world({ fresh44r = formed })
                _G.getAllObjects = function()
                    return {}
                end
                return { formed }
            end)
            local lines = capture_prints()

            local moved, reason = Bridge.move_attachment_card_to_deck("player1", "docked44r")

            assert.is_true(moved, "reason: " .. tostring(reason))
            assert.are.equal("fresh44r", Bridge._deck_guids.player1)
            assert.are.equal(
                0,
                #lines,
                "the formed deck was resolvable, so nothing was said: " .. table.concat(lines, " | ")
            )
        end)
    end)

    -- =========================================================
    -- The call site the register named.
    -- =========================================================

    describe("Phases.mirror_deck_unequip over a collapsed box", function()
        it("now MIRRORS instead of refusing -- D-18 closed at Barter's call site", function()
            -- The end-to-end claim. The gate was widened in S42 to let the call
            -- through onto a primitive that could only refuse; with the regroup
            -- the mirror answers true and Barter's swap no longer aborts
            -- whenever the seat is down to its last card.
            State.units["s44_u"] = {
                unit_id = "s44_u",
                owner = "player1",
                card_name = "X",
                position = { 0, 1, 0 },
                attachments = {},
            }
            State.players.player1.deck = { "S44 Tutored Blade" }
            local lone = lone_card_at_home("lone44s", "S44 Tutored Blade")
            local docked = make_card("docked44s")
            local formed = formed_deck("fresh44s", { { GUID = "docked44s" }, { GUID = "lone44s" } })
            _G.getAllObjects = function()
                return { lone }
            end
            world({ lone44s = lone, docked44s = docked })
            install_group(function()
                world({ fresh44s = formed })
                return { formed }
            end)
            local lines = {}
            _G.printToAll = function(msg)
                table.insert(lines, tostring(msg))
            end

            local ok = Phases.mirror_deck_unequip("player1", "s44_u", "S44 Greatblade", "docked44s")

            assert.is_true(ok, "the D-18 refusal is gone at the call site the register named")
            assert.are.equal(0, #lines, "and no amber beacon: nothing failed: " .. table.concat(lines, " | "))
            assert.are.equal("fresh44s", Bridge._deck_guids.player1)
        end)
    end)
end)
