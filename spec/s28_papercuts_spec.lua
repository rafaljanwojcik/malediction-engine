-- =========================================================================
-- S28 Wave 2, Stage C -- the four papercuts.
--
-- #4  `Bridge.resync_hand_from_physical` was gated on
--     `type(_G.Player) == "table"`. In TTS `Player` is USERDATA, so that gate
--     could never pass and the function returned 0 for its entire life. The
--     repair, and the userdata-honest coverage of the resolution logic, live
--     in spec/bridge_spec.lua next to the sibling shape they copy. What is
--     pinned HERE is the half that is a main.lua behaviour: the pre-prompt
--     call site is DELETED rather than revived.
-- #9  `HudCompat.resync_health` had no production caller at all. Wired into
--     onLoad beside its twin -- and the test is that it is DEFERRED, because a
--     synchronous sweep runs before the per-model scripts' own onLoad, reads
--     nil health off every unit, scores every one `unresolved` and silently
--     does nothing while a "it was called" assertion passes.
-- #14 setup.lua's Blue `terrain` slot sat at x = +17, on RED's half of the
--     board, where every other Blue asset mirrors to -x. Zero in-game effect
--     (that key has no reader -- see the block for the proof), so the
--     deliverable is the mirror invariant, not the sign.
-- #15 `Bidding._peek_bid_card` reached into `Bridge._bid_card_objects`
--     directly, because the only public reader (`Bridge.get_bid_card`) CLEARS
--     the slot as it reads it. Stage C owns both files, so the accessor exists
--     now.
-- =========================================================================

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("bridge")
require("movement")
require("geometry")
require("engagement")
require("terrain")
require("placement")
require("hud_compat")
require("ui")
-- The REAL setup.lua, spelled the way spec/setup_spec.lua spells it: `require`
-- memoises per module NAME, so "setup" and "lua.setup" would load the file
-- twice and leave two different `Setup` tables racing for the global.
require("lua.setup")
-- main.lua last, matching lua/_build_order.txt. It has no load-time side
-- effects -- every top-level statement is a function or a local table -- but it
-- is what wires `State._on_pending_decision` and the onLoad HUD resyncs, which
-- is the whole subject of two blocks below.
require("main")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Contract: spec/tts_mock.lua.
--
-- ⚠ REPLACING a module global from a spec MUST be spelled `_G.Foo = ...`, never
-- a bare `Foo = ...`. busted runs spec chunks in an insulating child
-- environment, while `require`d engine chunks get the REAL `_G` as their
-- `_ENV` -- so a bare assignment lands somewhere the engine cannot see, and the
-- engine quietly goes on using the real module. It costs an hour every time,
-- because the spec's own reads of `Foo` DO see the stub and everything looks
-- wired. MUTATING a field of an existing global
-- (`Bridge.resync_hand_from_physical = ...`) is fine either way: the table
-- itself resolves through to the real one and is edited in place.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

-- =========================================================================
-- #4 -- the pre-prompt hand resync is deleted, not repaired in place
-- =========================================================================
--
-- WHY DELETE RATHER THAN LET THE REPAIRED FUNCTION RUN HERE. Two independent
-- reasons, and the second is the one that decides it:
--
--  1. It has been INERT since it was written -- `type(_G.Player) ~= "table"`
--     is always true in TTS -- so removing it is behaviour-neutral in the live
--     VM BY CONSTRUCTION. Nothing that ships today depends on it.
--  2. Repairing the gate would make it actively HARMFUL at this site. The hook
--     fires as the prompt is raised, which is exactly when a card may be
--     physically mid-flight out of the hand zone; `getHandObjects()` then
--     answers a hand SHORT by that card and the rebuild adopts the short
--     answer as truth. A short hand is not an empty hand, so no zero-guard can
--     catch it -- the card is simply gone from the logical hand, and the
--     prompt that triggered the resync is the one that then cannot offer it.
--     docs/log.md:873 records the same thing measured from the other end: the
--     one time the gate was repaired, `phases.refresh_full` went red because
--     the bid pre-prompt resync overwrote in-flight logical draws.
--
-- The drag-time sibling at bridge.lua's `detect_zone_card` is KEPT (and given
-- a commit-only-on-success guard there); it runs only after a card has already
-- failed to resolve against either hand, so it is a recovery of last resort
-- rather than a routine pre-flight.
-- =========================================================================

describe("S28 #4 -- the decision hook no longer resyncs the hand", function()
    -- Every type that used to be in main.lua's HAND_SENSITIVE_DECISIONS set.
    local WAS_HAND_SENSITIVE = {
        "setup_bid",
        "initiative_bid_challenger",
        "initiative_bid_holder",
        "mulligan",
        "deploy_select",
        "deploy_equip_select",
    }

    it("raises a hand-sensitive prompt without touching resync_hand_from_physical", function()
        onLoad("")

        local resyncs = {}
        Bridge.resync_hand_from_physical = function(pk)
            table.insert(resyncs, pk)
            return 0
        end
        Bridge.switch_seat_for_player = function() end
        UI_Decision.show = function()
            return true
        end

        for _, dtype in ipairs(WAS_HAND_SENSITIVE) do
            State._on_pending_decision({ type = dtype, player_key = "player1", context = {} })
        end

        assert.are.same({}, resyncs, "the pre-prompt hand resync is back: it truncates a hand whose card is mid-flight")
    end)

    it("still hands the seat over before showing the prompt", function()
        -- The deletion must take the resync and NOTHING else out of the hook.
        onLoad("")

        local handed, shown = {}, {}
        Bridge.switch_seat_for_player = function(pk)
            table.insert(handed, pk)
        end
        UI_Decision.show = function(d)
            table.insert(shown, d.type)
            return true
        end

        State._on_pending_decision({ type = "setup_bid", player_key = "player2", context = {} })

        assert.are.same({ "player2" }, handed)
        assert.are.same({ "setup_bid" }, shown)
    end)
end)

-- =========================================================================
-- #9 -- the HP-bar resync gets a production caller, on a LATER frame
-- =========================================================================

describe("S28 #9 -- onLoad resyncs the HP bars", function()
    local called, deferred

    before_each(function()
        State.init()
        called = {}
        deferred = {}
        -- The stock mock runs Wait.frames INLINE, which would make "deferred"
        -- and "called synchronously" indistinguishable. Record instead.
        -- Swapping the whole table (spec/bidding_spec.lua sets the precedent)
        -- rather than assigning `Wait.frames`: `Wait` is a read_global, so
        -- luacheck rejects the field write. Everything but `frames` falls
        -- through to the stock mock; _tts_mock.restore puts the original back.
        local stock_wait = _G.Wait
        _G.Wait = setmetatable({
            frames = function(fn, n)
                table.insert(deferred, { run = fn, frames = n })
            end,
        }, { __index = stock_wait })
        _G.HudCompat = {
            resync_health = function()
                table.insert(called, "health")
                return 0, 0, 0
            end,
            resync_activated_labels = function()
                table.insert(called, "labels")
                return 0
            end,
        }
    end)

    it("does NOT sweep the bars inline -- a synchronous sweep reads nil off every model", function()
        -- The per-model scripts have not run their own onLoad yet when Global's
        -- onLoad body executes, so HudCompat.read_health answers nil for every
        -- unit, every unit scores `unresolved`, and the sweep silently does
        -- nothing. A spec asserting only "it was called" passes on exactly that
        -- broken wiring, which is why this assertion is the inverse one.
        onLoad("")
        assert.are.same({}, called, "a HUD resync ran inline during onLoad")
    end)

    it("schedules resync_health on a later frame, and the deferred callback really is it", function()
        onLoad("")

        local scheduled = nil
        for _, reg in ipairs(deferred) do
            called = {}
            reg.run()
            for _, c in ipairs(called) do
                if c == "health" then
                    scheduled = reg
                end
            end
        end

        assert.is_not_nil(scheduled, "no Wait.frames registration runs HudCompat.resync_health")
        assert.is_true(type(scheduled.frames) == "number", "Wait.frames was called without a frame count")
        assert.is_true(scheduled.frames >= 1, "a 0-frame defer is a synchronous call wearing a Wait")
    end)

    it("does not disturb the activated-label twin it sits beside", function()
        onLoad("")
        local saw_labels = false
        for _, reg in ipairs(deferred) do
            called = {}
            reg.run()
            for _, c in ipairs(called) do
                if c == "labels" then
                    saw_labels = true
                end
            end
        end
        assert.is_true(saw_labels, "the activated-marker resync stopped being scheduled")
    end)

    it("survives a HudCompat without the new function (build-order existence gate)", function()
        -- hud_compat.lua loads before main.lua, but every other cross-module
        -- call on this path is existence-gated and this one must be too --
        -- a stripped build that drops the module cannot take onLoad down.
        _G.HudCompat = {
            resync_activated_labels = function()
                return 0
            end,
        }
        assert.has_no.errors(function()
            onLoad("")
        end)
    end)
end)

-- =========================================================================
-- #14 -- the seat asset slots mirror across the centre line
-- =========================================================================
--
-- WHY THE SIGN ITSELF IS A CLARITY FIX AND NOTHING MORE. `ASSET_POSITIONS` is
-- file-local to setup.lua and is read in exactly three places:
--   * `assets.terrain_bag` (setup.lua ~1204),
--   * `assets.deck`        (setup.lua ~1227),
--   * `assets[item.slot]`  (setup.lua ~1308), where `item.slot` is whatever
--     `classify_seeker_deck_card` returned -- and that function's only three
--     exits are "legacy", "seeker" and nil.
-- So `terrain` and `die` have NO reader anywhere in the engine: Blue's terrain
-- slot has never positioned anything, on either half of the board. Verified by
-- reading all three call sites, not inferred from the name.
--
-- Which is exactly why the SPEC is the deliverable. The next reader to give
-- `terrain` a reader (the placement layer is the obvious claimant) inherits
-- whatever the table says, and a wrong sign that has been harmless for a year
-- is the kind that ships.
-- =========================================================================

describe("S28 #14 -- ASSET_POSITIONS mirrors across the centre line", function()
    local SLOTS = { "deck", "legacy", "seeker", "terrain", "die", "terrain_bag" }
    local A

    before_each(function()
        -- A small internal accessor rather than a source-text scrape or a
        -- re-declared copy of the table: a copy would pass forever no matter
        -- what setup.lua actually holds, which is the failure mode this whole
        -- block exists to prevent. Read-only by convention -- it hands back the
        -- live table, and nothing here mutates it.
        A = Setup._asset_positions()
    end)

    it("both seats carry exactly the same six slots", function()
        assert.is_table(A.Red)
        assert.is_table(A.Blue)
        for _, slot in ipairs(SLOTS) do
            assert.is_table(A.Red[slot], "Red is missing the " .. slot .. " slot")
            assert.is_table(A.Blue[slot], "Blue is missing the " .. slot .. " slot")
        end
        local red_n, blue_n = 0, 0
        for _ in pairs(A.Red) do
            red_n = red_n + 1
        end
        for _ in pairs(A.Blue) do
            blue_n = blue_n + 1
        end
        assert.are.equal(#SLOTS, red_n, "Red has a slot this spec does not know about")
        assert.are.equal(#SLOTS, blue_n, "Blue has a slot this spec does not know about")
    end)

    it("mirrors x and z, and keeps the same height, for every slot", function()
        for _, slot in ipairs(SLOTS) do
            local r = A.Red[slot].position
            local b = A.Blue[slot].position
            assert.are.equal(-r[1], b[1], slot .. ": Blue.x must be -Red.x")
            assert.are.equal(r[2], b[2], slot .. ": the two seats sit at the same height")
            assert.are.equal(-r[3], b[3], slot .. ": Blue.z must be -Red.z")
        end
    end)

    it("keeps every seat asset on its OWN half of the board", function()
        -- The reading that names the bug in one line: Red is the +x half.
        for _, slot in ipairs(SLOTS) do
            assert.is_true(A.Red[slot].position[1] > 0, slot .. ": Red slot is not on the +x half")
            assert.is_true(A.Blue[slot].position[1] < 0, slot .. ": Blue slot is not on the -x half")
        end
    end)

    it("deliberately does NOT mirror the rotations", function()
        -- Pitch and roll are shared -- those are how the object lies, not which
        -- way it faces.
        for _, slot in ipairs(SLOTS) do
            assert.are.equal(A.Red[slot].rotation[1], A.Blue[slot].rotation[1], slot .. ": pitch must match")
            assert.are.equal(A.Red[slot].rotation[3], A.Blue[slot].rotation[3], slot .. ": roll must match")
        end
        -- The y-facing is per slot and is pinned LITERALLY, because "mirror" is
        -- the wrong model for it and the next reader has to see that before
        -- "fixing" the asymmetry:
        --   * the three card slots face the seated player, 180 apart;
        --   * terrain and the terrain bag are flat and have no facing at all,
        --     so both seats read 0 -- an axis-flip here would be noise;
        --   * the die is a SETTLED pose, and 176.83 is not 180: it is the
        --     rotation a physical d20 was left at, not a computed mirror.
        local Y_FACING = {
            deck = { 180, 0 },
            legacy = { 180, 0 },
            seeker = { 180, 0 },
            terrain = { 0, 0 },
            die = { 0, 176.83 },
            terrain_bag = { 0, 0 },
        }
        for slot, pair in pairs(Y_FACING) do
            assert.are.equal(pair[1], A.Red[slot].rotation[2], slot .. ": Red y-facing")
            assert.are.equal(pair[2], A.Blue[slot].rotation[2], slot .. ": Blue y-facing")
        end
    end)
end)

-- =========================================================================
-- #15 -- reading the stored bid card WITHOUT consuming it
-- =========================================================================

describe("S28 #15 -- Bridge.peek_bid_card", function()
    before_each(function()
        State.init()
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
    end)

    it("returns the stored object and leaves it in the slot", function()
        local card = { tag = "p1-bid" }
        Bridge.store_bid_card("player1", card)

        assert.are.equal(card, Bridge.peek_bid_card("player1"))
        assert.are.equal(card, Bridge.peek_bid_card("player1"), "the first peek consumed the slot")
        assert.are.equal(card, Bridge.get_bid_card("player1"), "the banish that follows lost its object")
    end)

    it("is nil-safe on an empty slot and on a key that is not a seat", function()
        assert.is_nil(Bridge.peek_bid_card("player1"))
        assert.is_nil(Bridge.peek_bid_card("player9"))
        assert.is_nil(Bridge.peek_bid_card(nil))
    end)

    it("leaves get_bid_card's clear-on-read alone", function()
        -- Load-bearing, and easy to 'tidy' away: Bidding._banish_card_physical
        -- is idempotent ONLY because the second call finds an empty slot, and
        -- that is what makes it safe behind a Wait whose one-shot guard is the
        -- sole promise it runs once (bidding.lua's own comment says so).
        local card = { tag = "p1-bid" }
        Bridge.store_bid_card("player1", card)
        assert.are.equal(card, Bridge.get_bid_card("player1"))
        assert.is_nil(Bridge.get_bid_card("player1"))
    end)
end)

describe("S28 #15 -- Bidding._peek_bid_card routes through the accessor", function()
    before_each(function()
        State.init()
    end)

    it("uses Bridge.peek_bid_card when the Bridge has one", function()
        local asked = {}
        _G.Bridge = {
            peek_bid_card = function(pk)
                table.insert(asked, pk)
                return { pk = pk }
            end,
        }
        local obj = Bidding._peek_bid_card("player2")
        assert.are.same({ "player2" }, asked)
        assert.are.equal("player2", obj.pk)
    end)

    it("falls back to the slot table for a Bridge mock that predates the accessor", function()
        -- Two mocks in spec/bidding_spec.lua define neither `peek_bid_card` nor
        -- `_bid_card_objects`, and a third defines only the latter. A bare
        -- `Bridge.peek_bid_card(pk)` would throw on all three.
        local card = { tag = "legacy-mock" }
        _G.Bridge = { _bid_card_objects = { player1 = card } }
        assert.are.equal(card, Bidding._peek_bid_card("player1"))
    end)

    it("returns nil, without throwing, for a Bridge that has neither", function()
        _G.Bridge = {
            get_bid_card = function()
                return nil
            end,
        }
        local ok, res = pcall(Bidding._peek_bid_card, "player1")
        assert.is_true(ok, "a Bridge mock without the accessor made _peek_bid_card throw")
        assert.is_nil(res)
    end)

    it("returns nil when there is no Bridge at all", function()
        _G.Bridge = nil
        assert.is_nil(Bidding._peek_bid_card("player1"))
    end)

    it("still records the bid card through the non-consuming read", function()
        -- The end-to-end point of the accessor: _record_bid_card must be able
        -- to name the object WITHOUT disarming the banish that comes later.
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
        local card = {
            getGUID = function()
                return "bid-guid-1"
            end,
        }
        Bridge.store_bid_card("player1", card)

        assert.is_true(Bidding._record_bid_card("player1", "Great Shield"))
        assert.are.equal("bid-guid-1", State.players.player1.bid_card.guid)
        assert.are.equal("Great Shield", State.players.player1.bid_card.card_name)
        assert.are.equal(card, Bridge.get_bid_card("player1"), "recording the bid consumed the physical card")
    end)
end)

-- =========================================================================
-- #4 (S28 Wave 2 drift finding) -- the hand table's IDENTITY is load-bearing
--
-- MOVED to spec/bridge_spec.lua, next to the resync block, in the S28 Wave 2
-- fix round. The two specs that were here built `_G.Player` as a plain Lua
-- TABLE -- which is precisely the fixture shape this file's own header (#4,
-- top) blames for letting the `type(_G.Player) == "table"` gate bug survive its
-- entire life. Pinning the identity contract on that fixture reproduced the
-- original mistake one block below the paragraph warning about it.
--
-- They now run in spec/bridge_spec.lua under
-- `Bridge.resync_hand_from_physical -- the hand table's identity`, built with
-- that file's `seat_hands` / `userdata_player` helpers, i.e. against a `Player`
-- that is genuinely not a table.
-- =========================================================================
