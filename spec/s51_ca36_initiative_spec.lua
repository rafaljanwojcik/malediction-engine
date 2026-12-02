-- S51 Stage 2a -- CA-36: initiative has ONE writer, and the token moves to the holder.
--
-- The defect (docs/architecture/stage2_completeness_audit.md CA-36): five
-- production paths wrote `State.initiative`, only two of them fired
-- `on_initiative_changed`, and NOTHING listened for it -- so the physical
-- Initiative token sat on its neutral home at (-22, 1, 0) for the whole game.
-- The setup-bid choice (both branches) and Seize the Initiative were silent.
--
-- These examples drive the REAL writers (the setup-bid decisions, the Seize
-- resolver) and assert the observable the claim names: the event, and the
-- token's setPositionSmooth target. The source-scan half of the fence is
-- spec/s51_initiative_write_fence_spec.lua.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("endgame")
require("bidding")
require("setup")
require("ui")
-- main.lua defines the TTS lifecycle globals (onLoad/onSave); the reload case
-- below drives the real onLoad rehydration block headlessly, like main_spec.
require("main")

local COST_1 = "Amulet of Vigor" -- echo_cost = 1
local COST_25 = "Andravon" -- echo_cost = 25

local function set_hand(player_key, cards)
    State.players[player_key].hand = {}
    for _, c in ipairs(cards) do
        table.insert(State.players[player_key].hand, c)
    end
end

---A fake world: objects by GUID, a listing, a destroy log. Every object spies
---the calls the mover makes, in order.
local world, order, destroyed

---@param spec table {guid, name, x, z}
local function fake(spec)
    local o = {
        _calls = {},
        _gone = false,
        _pos = { x = spec.x or 0, y = 1, z = spec.z or 0 },
    }
    local function log(entry)
        table.insert(o._calls, entry)
    end
    o.getGUID = function()
        return spec.guid
    end
    o.getName = function()
        return spec.name or ""
    end
    o.getPosition = function()
        return { x = o._pos.x, y = o._pos.y, z = o._pos.z }
    end
    o.isDestroyed = function()
        return o._gone
    end
    o.setLock = function(v)
        log({ "setLock", v })
    end
    o.setPositionSmooth = function(pos, collide, fast)
        log({ "setPositionSmooth", pos, collide, fast })
    end
    world[spec.guid] = o
    table.insert(order, spec.guid)
    return o
end

local function calls_named(o, name)
    local out = {}
    for _, c in ipairs(o._calls) do
        if c[1] == name then
            table.insert(out, c)
        end
    end
    return out
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.reset()
    Bridge.register_event_handlers()
    State._decision_auto_resolver = nil
    Bidding._die_roll_fn = nil
    world, order, destroyed = {}, {}, {}
    Config.GUIDS.initiative_token_active = nil
    Bridge._initiative_token_guid = nil
    _G.getAllObjects = function()
        local out = {}
        for _, g in ipairs(order) do
            if world[g] and not world[g]._gone then
                table.insert(out, world[g])
            end
        end
        return out
    end
    _G.getObjectFromGUID = function(guid)
        local o = world[guid]
        if o and not o._gone then
            return o
        end
        return nil
    end
    _G.destroyObject = function(obj)
        table.insert(destroyed, obj.getGUID())
        obj._gone = true
    end
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S51 CA-36: Bidding.set_initiative is the one writer", function()
    it("fires on_initiative_changed exactly once with {old_holder, new_holder, reason} on a change", function()
        local seen = {}
        Events.on("on_initiative_changed", function(d)
            table.insert(seen, d)
        end)
        State.initiative = "player1"

        local changed = Bidding.set_initiative("player2", "contest")

        assert.is_true(changed)
        assert.are.equal("player2", State.initiative)
        assert.are.equal(1, #seen)
        assert.are.same({ old_holder = "player1", new_holder = "player2", reason = "contest" }, seen[1])
    end)

    it("is a no-op -- returns false and fires NOTHING -- when the holder is unchanged", function()
        local n = 0
        Events.on("on_initiative_changed", function()
            n = n + 1
        end)
        State.initiative = "player2"

        local changed = Bidding.set_initiative("player2", "seize")

        assert.is_false(changed)
        assert.are.equal("player2", State.initiative)
        assert.are.equal(0, n, "an unchanged holder must not twitch the token")
    end)

    it("refuses a holder that is not a seat, writing nothing", function()
        local n = 0
        Events.on("on_initiative_changed", function()
            n = n + 1
        end)
        State.initiative = "player1"

        assert.is_false(Bidding.set_initiative("Red", "seize"))
        assert.is_false(Bidding.set_initiative(nil, "seize"))
        assert.are.equal("player1", State.initiative)
        assert.are.equal(0, n)
    end)

    it("fires on an unchanged holder only when forced (the setup bid)", function()
        local seen = {}
        Events.on("on_initiative_changed", function(d)
            table.insert(seen, d)
        end)
        State.initiative = "player1"

        assert.is_true(Bidding.set_initiative("player1", "setup_bid_choice", true))
        assert.are.equal(1, #seen)
        assert.are.same({ old_holder = "player1", new_holder = "player1", reason = "setup_bid_choice" }, seen[1])
    end)

    -- F1: State.initiative_assigned is the ONE "somebody holds initiative"
    -- predicate (HUD marker, token sync). Set on every write, forced or not.
    it("sets State.initiative_assigned on every write -- forced or not -- and not on a no-op", function()
        assert.is_false(State.initiative_assigned, "fixture: State.init must leave it unassigned")
        State.initiative = "player1"
        assert.is_false(Bidding.set_initiative("player1", "seize"))
        assert.is_false(State.initiative_assigned, "a no-op (nothing written) marked initiative as held")
        assert.is_false(Bidding.set_initiative("Red", "seize"))
        assert.is_false(State.initiative_assigned, "a refused non-seat marked initiative as held")

        assert.is_true(Bidding.set_initiative("player1", "setup_bid_choice", true))
        assert.is_true(State.initiative_assigned, "the forced setup-bid write did not mark initiative as held")

        State.initiative_assigned = false
        assert.is_true(Bidding.set_initiative("player2", "contest"))
        assert.is_true(State.initiative_assigned, "an unforced change did not mark initiative as held")
    end)
end)

describe("S51 CA-36: the real writers go through set_initiative", function()
    ---Drive the real setup bid: `bidder` wins with COST_25, then answers `choice`.
    local function drive_setup_bid(winner, choice)
        set_hand("player1", { COST_1, COST_25 })
        set_hand("player2", { COST_1, COST_25 })
        State._decision_auto_resolver = function(d)
            if d.type == "setup_bid" then
                return (d.player_key == winner) and COST_25 or COST_1
            elseif d.type == "setup_bid_choice" then
                return choice
            elseif d.type == "deployment_zone_choice" then
                return 1
            end
        end
        local done = false
        Bidding.start_setup_bid(function()
            done = true
        end)
        assert.is_true(done, "fixture: the setup bid did not complete")
    end

    local function capture()
        local seen = {}
        Events.on("on_initiative_changed", function(d)
            table.insert(seen, d)
        end)
        return seen
    end

    it("setup bid, winner takes initiative -> reason setup_bid_choice (player2 wins: a real change)", function()
        local seen = capture()
        drive_setup_bid("player2", "initiative")
        assert.are.equal("player2", State.initiative)
        assert.are.equal(1, #seen)
        assert.are.same({ old_holder = "player1", new_holder = "player2", reason = "setup_bid_choice" }, seen[1])
    end)

    it("setup bid, winner takes the zone -> loser holds, reason setup_bid_remainder (player1 wins)", function()
        local seen = capture()
        drive_setup_bid("player1", "deployment_zone")
        assert.are.equal("player2", State.initiative)
        assert.are.equal(1, #seen)
        assert.are.same({ old_holder = "player1", new_holder = "player2", reason = "setup_bid_remainder" }, seen[1])
    end)

    it(
        "setup bid that leaves initiative on player1 STILL fires (forced): the token must leave its neutral home",
        function()
            -- State.init seeds "player1", so this is not a change of the field. It
            -- is the first time anybody holds initiative (§3.7), and without the
            -- event the token stays at (-22, 1, 0) while P1 holds it.
            local seen = capture()
            drive_setup_bid("player1", "initiative")
            assert.are.equal("player1", State.initiative)
            assert.are.equal(1, #seen, "the setup bid gave player1 initiative and the token never heard")
            assert.are.same({ old_holder = "player1", new_holder = "player1", reason = "setup_bid_choice" }, seen[1])
            assert.is_true(State.initiative_assigned, "the setup bid did not mark initiative as held")

            seen = capture()
            State.init()
            drive_setup_bid("player2", "deployment_zone")
            assert.are.equal("player1", State.initiative)
            assert.are.equal(1, #seen)
            assert.are.equal("setup_bid_remainder", seen[1].reason)
            assert.is_true(State.initiative_assigned)
        end
    )

    -- TA-5: the seize is NOT forced. A caster who already holds initiative
    -- changes nothing, so nothing fires and the token does not twitch.
    it("Seize by the seat that already holds initiative fires nothing and moves no token", function()
        local seen = capture()
        local tok = fake({ guid = "tokS", name = "Initiative", x = 2, z = -16.5 })
        Config.GUIDS.initiative_token_active = "tokS"
        State.initiative = "player1"
        State.initiative_assigned = true
        local ctx = {}
        SpellsSwift._swift_resolvers["seize_initiative"](nil, {}, "player1", ctx)
        assert.are.equal("player1", State.initiative)
        assert.are.equal(0, #seen, "a seize by the holder fired on_initiative_changed")
        assert.are.equal(0, #calls_named(tok, "setPositionSmooth"), "a seize by the holder moved the token")
        assert.is_true(ctx.initiative_seized, "fixture: the resolver did not run")
    end)

    it("Seize the Initiative fires with reason seize", function()
        local seen = capture()
        State.initiative = "player1"
        local ctx = {}
        SpellsSwift._swift_resolvers["seize_initiative"](nil, {}, "player2", ctx)
        assert.are.equal("player2", State.initiative)
        assert.are.equal(1, #seen)
        assert.are.same({ old_holder = "player1", new_holder = "player2", reason = "seize" }, seen[1])
        assert.is_true(ctx.initiative_seized)
    end)
end)

-- Literal, NOT read back from Bridge.INITIATIVE_TOKEN_POSITIONS: a swapped
-- table must turn the move examples red, not just the pin.
local SPOT = { player1 = { 2.0, 1.0, -16.5 }, player2 = { -2.0, 1.0, 16.5 } }

describe("S51 CA-36: the Bridge moves the physical token", function()
    it("pins the measured seat positions", function()
        assert.are.same({ 2.0, 1.0, -16.5 }, Bridge.INITIATIVE_TOKEN_POSITIONS.player1)
        assert.are.same({ -2.0, 1.0, 16.5 }, Bridge.INITIATIVE_TOKEN_POSITIONS.player2)
    end)

    for _, seat in ipairs({ "player1", "player2" }) do
        it("moves the token to " .. seat .. "'s spot on the event -- unlock, move, relock, in that order", function()
            local tok = fake({ guid = "tok1", name = "Initiative", x = 0 })
            Config.GUIDS.initiative_token_active = "tok1"
            State.initiative = (seat == "player1") and "player2" or "player1"

            Bidding.set_initiative(seat, "contest")

            local moves = calls_named(tok, "setPositionSmooth")
            assert.are.equal(1, #moves, "the token was not moved exactly once")
            assert.are.same(SPOT[seat], moves[1][2])
            assert.are.same({ "setLock", false }, tok._calls[1], "the token must be unlocked BEFORE it moves")
            assert.are.equal("setPositionSmooth", tok._calls[2][1])
            assert.are.same({ "setLock", true }, tok._calls[#tok._calls], "the token was not relocked after the move")
        end)
    end

    it("finds the token BY NAME when the GUID key is nil (a reloaded VM), and never the x = -155 source", function()
        -- The storage source is listed FIRST so a scan without the |x| filter
        -- would pick it.
        local source = fake({ guid = "bb6351", name = "Initiative", x = -155 })
        local tok = fake({ guid = "tok2", name = "Initiative", x = -22 })
        State.initiative = "player1"

        Bidding.set_initiative("player2", "contest")

        assert.are.equal(0, #source._calls, "the off-table storage SOURCE was moved")
        assert.are.equal(1, #calls_named(tok, "setPositionSmooth"))
        assert.are.equal(tok, Bridge.find_initiative_token())
    end)

    it("returns nil -- and the event raises nothing -- when only the storage source exists", function()
        local source = fake({ guid = "bb6351", name = "Initiative", x = -155 })
        assert.is_nil(Bridge.find_initiative_token(), "the storage source at x = -155 was chosen")
        State.initiative = "player1"
        assert.has_no.errors(function()
            Bidding.set_initiative("player2", "contest")
        end)
        assert.are.equal(0, #source._calls)
    end)

    it("is silent with no token at all", function()
        State.initiative = "player1"
        assert.is_nil(Bridge.find_initiative_token())
        assert.has_no.errors(function()
            Bidding.set_initiative("player2", "contest")
            Bridge.sync_initiative_token()
        end)
    end)

    -- F3: the KEYED branch. The decoy carries the same name at x = 0 and is
    -- listed FIRST, so a scan-only lookup picks the decoy; only the
    -- Config.GUIDS.initiative_token_active branch reaches K.
    it("prefers the token named by Config.GUIDS.initiative_token_active over a same-named decoy", function()
        local decoy = fake({ guid = "decoy", name = "Initiative", x = 0 })
        local k = fake({ guid = "tokK", name = "Initiative", x = -22 })
        Config.GUIDS.initiative_token_active = "tokK"
        State.initiative = "player1"

        Bidding.set_initiative("player2", "contest")

        assert.are.equal(0, #calls_named(decoy, "setPositionSmooth"), "the same-named decoy was moved")
        local moves = calls_named(k, "setPositionSmooth")
        assert.are.equal(1, #moves, "the keyed token was not moved")
        assert.are.same(SPOT.player2, moves[1][2])
    end)

    it("drops a cached GUID whose object is gone and re-resolves by name", function()
        local first = fake({ guid = "tokA", name = "Initiative", x = 0 })
        assert.are.equal(first, Bridge.find_initiative_token())
        first._gone = true
        local second = fake({ guid = "tokB", name = "Initiative", x = 0 })
        assert.are.equal(second, Bridge.find_initiative_token())
    end)

    -- F1 / ENG-3: the gate is State.initiative_assigned, NOT State.deployment_zone.
    -- The bid forces set_initiative one prompt BEFORE the zone is written, so a
    -- reload in that window has a holder and no zones.
    it("sync_initiative_token moves the token once initiative is assigned, even with no zone yet", function()
        local tok = fake({ guid = "tok3", name = "Initiative", x = 7 })
        State.initiative = "player2"
        State.initiative_assigned = true
        State.deployment_zone = {}

        Bridge.sync_initiative_token()

        local moves = calls_named(tok, "setPositionSmooth")
        assert.are.equal(1, #moves)
        assert.are.same(SPOT.player2, moves[1][2])
    end)

    it(
        "sync_initiative_token leaves the token on its neutral home BEFORE the setup bid (nobody holds it yet)",
        function()
            local tok = fake({ guid = "tok4", name = "Initiative", x = -22 })
            -- State.init: initiative = "player1" (a seed, not a holder), no zones.
            Bridge.sync_initiative_token()
            assert.are.equal(0, #calls_named(tok, "setPositionSmooth"), "the token jumped to P1 before any bid")
        end
    )

    -- ENG-3 (a): the legacy Setup.choose_deployment_zone writes zones with NO
    -- initiative assignment. Zones alone are not a holder.
    it("sync_initiative_token is a no-op while initiative is unassigned, even when zones exist", function()
        local tok = fake({ guid = "tok6", name = "Initiative", x = -22 })
        State.initiative = "player1"
        State.deployment_zone = { player1 = 1, player2 = 4 }
        assert.is_false(State.initiative_assigned)
        Bridge.sync_initiative_token()
        assert.are.equal(0, #calls_named(tok, "setPositionSmooth"), "zones alone moved the token to the seed")
    end)

    it("a full setup bid moves the token to the holder even when the holder is the seeded player1", function()
        local tok = fake({ guid = "tok5", name = "Initiative", x = -22 })
        Config.GUIDS.initiative_token_active = "tok5"
        set_hand("player1", { COST_1, COST_25 })
        set_hand("player2", { COST_1, COST_25 })
        State._decision_auto_resolver = function(d)
            if d.type == "setup_bid" then
                return (d.player_key == "player1") and COST_25 or COST_1
            elseif d.type == "setup_bid_choice" then
                return "initiative"
            elseif d.type == "deployment_zone_choice" then
                return 1
            end
        end
        Bidding.start_setup_bid(function() end)

        local moves = calls_named(tok, "setPositionSmooth")
        assert.are.equal(1, #moves)
        assert.are.same(SPOT.player1, moves[1][2])
    end)
end)

describe("S51 CA-36: setup bookkeeping for the token clone", function()
    it("start_standard records the initiative-token clone's GUID", function()
        -- Only the token source resolves; every other SETUP_OBJECT is missing
        -- (a printed warning, not a fault).
        local src = fake({ guid = "bb6351", name = "Initiative", x = -155 })
        src.clone = function()
            local c = fake({ guid = "tokclone", name = "Initiative", x = -22 })
            c.setRotation = function() end
            return c
        end
        Setup.start_standard()
        assert.are.equal("tokclone", Config.GUIDS.initiative_token_active)
    end)

    it("the teardown destroys the token named by initiative_token_active and forgets the key", function()
        fake({ guid = "tokT", name = "Initiative", x = 2, z = -16.5 })
        Config.GUIDS.initiative_token_active = "tokT"

        Setup.teardown_previous_game()

        assert.are.same(
            { "tokT" },
            (function()
                local out = {}
                for _, g in ipairs(destroyed) do
                    if g == "tokT" then
                        table.insert(out, g)
                    end
                end
                return out
            end)()
        )
        assert.is_nil(Config.GUIDS.initiative_token_active)
    end)

    it("the teardown reaches the token BY NAME after a reload (key nil), and never the storage source", function()
        fake({ guid = "bb6351", name = "Initiative", x = -155 })
        fake({ guid = "tokR", name = "Initiative", x = -2, z = 16.5 })

        Setup.teardown_previous_game()

        local d = {}
        for _, g in ipairs(destroyed) do
            d[g] = true
        end
        assert.is_true(d.tokR == true, "a reloaded game's token survived into game 2")
        assert.is_nil(d.bb6351, "the storage SOURCE was destroyed")
    end)
end)

-- S51 follow-up: the HUD's [INIT] marker repaints on the event. Before this,
-- nothing called UI_Engine.update() after a per-round bid (the continuation is
-- Phases.advance) or after Seize (_prompt_activate's non-queued branch), so the
-- marker was stale through the deploy_order prompt / the seizer's picker.
describe("S51 CA-36: on_initiative_changed repaints the HUD", function()
    local function count_updates()
        local box = { n = 0 }
        UI_Engine.update = function()
            box.n = box.n + 1
        end
        return box
    end

    it("calls UI_Engine.update exactly once per initiative change", function()
        local box = count_updates()
        State.initiative = "player1"

        Bidding.set_initiative("player2", "contest")

        assert.are.equal(1, box.n, "the HUD was not repainted when initiative changed hands")
    end)

    it("repaints on a FORCED event too (old_holder == new_holder: the setup bid, when [INIT] first appears)", function()
        local box = count_updates()
        State.initiative = "player1"

        Bidding.set_initiative("player1", "setup_bid_choice", true)

        assert.are.equal(1, box.n)
    end)

    it("does not repaint on a no-op (nothing fired)", function()
        local box = count_updates()
        State.initiative = "player2"
        Bidding.set_initiative("player2", "seize")
        assert.are.equal(0, box.n)
    end)

    it("a throwing UI_Engine.update does not unwind set_initiative, and the token still moved", function()
        local tok = fake({ guid = "tokU", name = "Initiative", x = 0 })
        Config.GUIDS.initiative_token_active = "tokU"
        UI_Engine.update = function()
            error("boom: HUD repaint fault")
        end
        State.initiative = "player1"

        local changed
        assert.has_no.errors(function()
            changed = Bidding.set_initiative("player2", "contest")
        end)

        assert.is_true(changed)
        assert.are.equal("player2", State.initiative)
        assert.are.equal(1, #calls_named(tok, "setPositionSmooth"), "the repaint fault took the token move down")
    end)
end)

---Capture UI.setAttribute "text" writes; returns (calls, last-by-id).
local function capture_ui_text()
    local ui_calls = {}
    _G.UI.setAttribute = function(id, attr, val)
        table.insert(ui_calls, { id = id, attr = attr, val = val })
    end
    return function(id)
        local v = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == "text" then
                v = c.val
            end
        end
        return v
    end
end

-- F2: the repaint is CHECKED, not counted. Real UI_Engine.update, real Bridge
-- listener, no manual update() -- if set_initiative wrote State.initiative
-- AFTER Events.fire, the listener would repaint the OLD holder.
describe("S51 CA-36: the event's repaint shows the NEW holder", function()
    it("set_initiative(player2) leaves [INIT] on the P2 cell and off the P1 cell, with no manual update", function()
        local last = capture_ui_text()
        State.initiative = "player1"
        State.initiative_assigned = true

        Bidding.set_initiative("player2", "contest")

        local p1, p2 = last("engineP1Info"), last("engineP2Info")
        assert.is_not_nil(p2, "the event did not repaint the HUD")
        assert.are.equal("  [INIT]", p2:sub(-8), "the new holder's cell is not marked: " .. tostring(p2))
        assert.is_nil(p1:find("[INIT]", 1, true), "the old holder's cell kept the marker: " .. tostring(p1))
    end)

    it("the forced setup-bid write marks the winner from an unassigned start", function()
        local last = capture_ui_text()
        -- State.init: seed player1, unassigned -- no marker yet.
        UI_Engine.update()
        assert.is_nil(last("engineP1Info"):find("[INIT]", 1, true), "P1 was marked before any bid")

        Bidding.set_initiative("player1", "setup_bid_choice", true)

        assert.are.equal("  [INIT]", last("engineP1Info"):sub(-8))
        assert.is_nil(last("engineP2Info"):find("[INIT]", 1, true))
    end)
end)

-- S51 follow-up: a MID-GAME reload puts the token back where State.initiative
-- says. Config.GUIDS is not saved (the key is nil after a reload), State.initiative
-- and State.deployment_zone are; the token is found by name. Driven through the
-- real onLoad rehydration block, the way main_spec drives it.
describe("S51 CA-36: onLoad re-syncs the Initiative token after a reload", function()
    before_each(function()
        local captured = nil
        _G.JSON.encode = function(val)
            captured = val
            return "ENCODED"
        end
        _G.JSON.decode = function(str)
            if str == "ENCODED" then
                return captured
            end
            return nil
        end
        _G.printToAll = function() end
    end)

    it("moves the token to the saved holder's spot (player2) on a mid-game reload", function()
        State.current_phase = "action"
        State.initiative = "player2"
        State.initiative_assigned = true
        State.deployment_zone = { player1 = 1, player2 = 4 }
        local saved = onSave()
        State.init()
        Config.GUIDS.initiative_token_active = nil
        Bridge._initiative_token_guid = nil
        -- Wherever the save left it: not on either seat's spot.
        local tok = fake({ guid = "tokL", name = "Initiative", x = -22 })

        onLoad(saved)

        assert.are.equal("player2", State.initiative, "fixture: the save did not restore the holder")
        local moves = calls_named(tok, "setPositionSmooth")
        assert.are.equal(1, #moves, "the reload never put the token back on the holder's spot")
        assert.are.same(SPOT.player2, moves[1][2])
    end)

    -- F1 / ENG-3 (b): the setup bid assigns initiative one prompt BEFORE the
    -- zone choice writes State.deployment_zone. A reload in that window has a
    -- holder and no zones; the serialized flag carries it.
    it("moves the token on a reload in the mid-zone-choice window (assigned, no zones yet)", function()
        State.current_phase = "setup"
        State.setup_started = true
        State.initiative = "player2"
        State.initiative_assigned = true
        State.deployment_zone = {}
        local saved = onSave()
        State.init()
        Config.GUIDS.initiative_token_active = nil
        Bridge._initiative_token_guid = nil
        local tok = fake({ guid = "tokZ", name = "Initiative", x = -22 })

        onLoad(saved)

        assert.is_true(State.initiative_assigned, "the save did not carry initiative_assigned")
        local moves = calls_named(tok, "setPositionSmooth")
        assert.are.equal(1, #moves, "a reload between the bid and the zone choice left the token on its home")
        assert.are.same(SPOT.player2, moves[1][2])
    end)

    it("leaves the token on its neutral home on a reload BEFORE the setup bid", function()
        State.current_phase = "setup"
        State.setup_started = true
        local saved = onSave()
        State.init()
        Config.GUIDS.initiative_token_active = nil
        local tok = fake({ guid = "tokP", name = "Initiative", x = -22 })

        onLoad(saved)

        assert.are.equal(0, #calls_named(tok, "setPositionSmooth"), "the token jumped to P1 before any bid")
    end)

    it("a throwing sync does not take the setup_ready rehydration below it down", function()
        State.current_phase = "setup"
        State.setup_started = true
        local saved = onSave()
        State.init()
        Bridge.sync_initiative_token = function()
            error("boom: token sync fault")
        end

        assert.has_no.errors(function()
            onLoad(saved)
        end)

        assert.is_not_nil(State.pending_decision, "the sync fault skipped the rest of the rehydration block")
        assert.are.equal("setup_ready", State.pending_decision.type)
    end)
end)
