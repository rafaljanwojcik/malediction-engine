-- S46 Stage A: the PHYSICAL half of the new-game reset (audit CA-7, as a class).
--
-- `Setup.reset_for_new_game` was a LOGICAL reset only. A second game in one VM
-- (`confirmPlayAgain` -> start chain) inherited every object game 1 left on the
-- table, and three scanners then read those objects as game 2's:
--   * the relic-display scan bound game 1's four display cards (CA-7);
--   * `Placement.discover_husks` captured eight husks into a four-husk tray;
--   * `Setup.populate_decks_from_table` absorbed game 1's piles into game 2's
--     logical decks.
-- `Setup.teardown_previous_game()` destroys game 1's objects at the TOP of the
-- reset, before anything that wipes the state it reads.
--
-- THE FAKE WORLD follows four live measurements (2026-09-26):
--   * m1: on a DESTROYED object `isDestroyed()` / `getGUID()` are safe, but any
--     other read from a LATER frame is a CLR NRE that bypasses pcall. Modelled:
--     after `end_frame()` a gone fake's `getPosition` / `.type` / `setLock`
--     THROW and count in `_dead_reads`.
--   * m3: `destroyObject(x)` -- in the SAME call x is already absent from
--     `getAllObjects()` and `getObjectFromGUID` is nil; `getPosition` still
--     answers. Modelled exactly.
--   * m4: `putObject` into the (locked, x = 170) Miniature Pool -- the object
--     stays LISTED and RESOLVABLE for the rest of the frame, `isDestroyed()` true
--     at once; gone next frame. Modelled exactly.
--   * Beyond the NRE, `_dead_reads` also counts a `getPosition` / `.type` read on
--     anything this pass already destroyed or bagged, SAME frame: the teardown
--     promises to skip those before reading anything but the GUID (F3).
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.effects.registry")
require("lua.effects.stat_mods")
require("lua.phases")
require("lua.movement")
require("lua.geometry")
require("lua.engagement")
require("lua.combat")
require("lua.effects.templates")
require("lua.effects.resolution")
require("lua.actions")
require("lua.endgame")
require("lua.effects.spells")
require("lua.effects.spells_swift")
require("lua.effects.legacies")
require("lua.terrain")
require("lua.placement")
require("lua.bridge")
require("lua.bidding")
require("lua.hud_compat")
require("lua.ui")
require("lua.setup")
require("lua.setup_compat")

-- A CardID no real card uses, mapped for the duration of each test.
local RELIC_CARD_ID = 990001
local UNIT_CARD_ID = 990002
local RELIC_NAME = "Boots of Celerity"
local UNIT_NAME = "Citadel Crossbowman"

-- Every clone source start_standard reads.
local START_SOURCES = {
    "2b3542",
    "05485f",
    "bb6351",
    "ed55e6",
    "bc4615",
    "f47c55",
    "191117",
    "80dd5a",
    "689cd5",
    "6543df",
    "f1e2c7",
    "9c8cf0",
    "e1281a",
    "667210",
    "57b675",
    "1e6aa2",
    "ce7da5",
    "ad829c",
    "c3961f",
    "c73d38",
}

describe("S46 teardown of the previous game's objects", function()
    local world -- guid -> fake object
    local order -- guids in insertion order, so getAllObjects is deterministic
    local destroyed -- guids passed to destroyObject, in call order
    local bagged -- guids passed to the Miniature Pool's putObject
    local events -- "destroy:<guid>" / "clear_unit_buttons", in call order
    local prints
    local debug_button_calls
    local saved_map
    local saved_guids
    local next_guid

    local function live(guid)
        local o = world[guid]
        if o and not o._gone and o._state ~= "destroyed" then
            return o
        end
        return nil
    end

    ---@param opts table guid, x, y, z, name, type, card_id, rows, gm, nil_pos
    local function fake(opts)
        local o = { _dead_reads = 0, _pos_reads = 0 }
        local guid = opts.guid
        local otype = opts.type or "Generic"
        local function touched()
            -- A read on something this pass destroyed / bagged, or on a gone one.
            if o._state or o._gone then
                o._dead_reads = o._dead_reads + 1
            end
            if o._gone then
                error("CLR NullReferenceException (dead handle, later frame)")
            end
        end
        setmetatable(o, {
            __index = function(_, k)
                if k == "type" or k == "tag" then
                    touched()
                    return otype
                end
                return nil
            end,
        })
        o.getGUID = function()
            return guid
        end
        o.isDestroyed = function()
            return o._gone == true or o._state ~= nil
        end
        o.getPosition = function()
            o._pos_reads = o._pos_reads + 1
            touched()
            if opts.nil_pos then
                return nil
            end
            return { x = opts.x or 0, y = opts.y or 1, z = opts.z or 0 }
        end
        o.getName = function()
            return opts.name or ""
        end
        o.getNickname = o.getName
        o.getGMNotes = function()
            return opts.gm or ""
        end
        o.setGMNotes = function(v)
            opts.gm = v
        end
        o.getData = function()
            local d = {}
            if opts.card_id then
                d.CardID = opts.card_id
            end
            if opts.rows then
                d.ContainedObjects = opts.rows
            end
            return d
        end
        o.getRotation = function()
            return { x = 0, y = 0, z = 0 }
        end
        o.setRotation = function() end
        o.setLock = function()
            touched()
        end
        o.lock = function() end
        o.setPosition = function() end
        o.setPositionSmooth = function() end
        o.shuffle = function() end
        o.takeObject = function()
            return nil
        end
        o.getObjects = function()
            return opts.contents or {}
        end
        o.createButton = function() end
        o.clearButtons = function() end
        o.getButtons = function()
            return {}
        end
        o.clone = function(params)
            next_guid = next_guid + 1
            local p = (params and params.position) or { 0, 0, 0 }
            local at = opts.clone_at or p
            return fake({
                guid = string.format("cl%04d", next_guid),
                x = at[1],
                y = at[2],
                z = at[3],
                name = opts.name,
                type = opts.type,
                card_id = opts.card_id,
                rows = opts.rows,
                gm = opts.gm,
            })
        end
        world[guid] = o
        table.insert(order, guid)
        return o
    end

    ---The end of the frame: destroyed and bagged objects are gone for good.
    local function end_frame()
        for _, o in pairs(world) do
            if o._state then
                o._state = nil
                o._gone = true
            end
        end
    end

    local function destroyed_set()
        local s = {}
        for _, g in ipairs(destroyed) do
            s[g] = (s[g] or 0) + 1
        end
        return s
    end

    local function total_dead_reads()
        local n, who = 0, {}
        for g, o in pairs(world) do
            if o._dead_reads > 0 then
                n = n + o._dead_reads
                table.insert(who, g)
            end
        end
        table.sort(who)
        return n, table.concat(who, ",")
    end

    local function teardown_beacons()
        local out = {}
        for _, m in ipairs(prints) do
            if type(m) == "string" and m:find("[Setup] Teardown of the previous game", 1, true) then
                table.insert(out, m)
            end
        end
        return out
    end

    local function add_pool()
        -- The real Miniature Pool: x = 170, Locked (measured). putObject per m4.
        local pool = fake({ guid = Config.GUIDS.miniature_pool, x = 170, name = "Miniature Pool", type = "Bag" })
        pool.locked = true
        pool.putObject = function(obj)
            table.insert(bagged, obj.getGUID())
            obj._state = "bagged"
        end
        return pool
    end

    ---A standee taken from the real pool this game.
    local function pool_standee(guid, x, z, extra)
        local o = fake({ guid = guid, x = x, z = z, name = UNIT_NAME, type = "Custom_Model", gm = extra })
        Bridge._pool_taken[guid] = true
        return o
    end

    local function seed_start_sources(overrides)
        overrides = overrides or {}
        for _, g in ipairs(START_SOURCES) do
            if not live(g) then
                local o = overrides[g] or {}
                o.guid = g
                o.x = o.x or -151
                o.name = o.name or ("src " .. g)
                fake(o)
            end
        end
    end

    local function clone_guids()
        local out = {}
        for _, g in ipairs(order) do
            if g:match("^cl%d+$") then
                table.insert(out, g)
            end
        end
        return out
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        world, order, destroyed, bagged, prints, events = {}, {}, {}, {}, {}, {}
        debug_button_calls = {}
        next_guid = 0
        Bridge._pool_taken = {}
        Bridge._card_owners = {}
        Bridge._claimed_standee_return = {}
        Bridge._deck_guids = { player1 = nil, player2 = nil }

        saved_map = {}
        CARD_ID_MAP = CARD_ID_MAP or {}
        saved_map[RELIC_CARD_ID] = CARD_ID_MAP[RELIC_CARD_ID]
        saved_map[UNIT_CARD_ID] = CARD_ID_MAP[UNIT_CARD_ID]
        CARD_ID_MAP[RELIC_CARD_ID] = RELIC_NAME
        CARD_ID_MAP[UNIT_CARD_ID] = UNIT_NAME
        saved_guids = {
            relic_deck_active = Config.GUIDS.relic_deck_active,
            red_tracker_active = Config.GUIDS.red_tracker_active,
            blue_tracker_active = Config.GUIDS.blue_tracker_active,
        }

        _G.getAllObjects = function()
            local out = {}
            for _, g in ipairs(order) do
                local o = live(g)
                if o then
                    table.insert(out, o)
                end
            end
            return out
        end
        _G.getObjectFromGUID = function(guid)
            return live(guid)
        end
        -- m3: gone from listing and resolution at once, position still answers.
        _G.destroyObject = function(obj)
            local g = obj.getGUID()
            table.insert(destroyed, g)
            table.insert(events, "destroy:" .. g)
            obj._state = "destroyed"
        end
        _G.printToAll = function(msg)
            table.insert(prints, msg)
        end
        _G.create_battlefield_debug_buttons = function()
            table.insert(debug_button_calls, "debug")
        end

        add_pool()
        -- The battlefield, whose buttons sweep 7 rebuilds.
        local bf = fake({ guid = Config.GUIDS.battlefield, x = 0, name = "Battlefield", type = "Tile" })
        bf.clearButtons = function()
            table.insert(debug_button_calls, "clear")
        end
        -- The mod's relic template, off-table. Never touched.
        fake({
            guid = Config.GUIDS.relic_deck_template,
            x = -150,
            name = "Relics",
            type = "Deck",
            rows = { { CardID = RELIC_CARD_ID }, { CardID = RELIC_CARD_ID } },
        })
    end)

    after_each(function()
        CARD_ID_MAP[RELIC_CARD_ID] = saved_map[RELIC_CARD_ID]
        CARD_ID_MAP[UNIT_CARD_ID] = saved_map[UNIT_CARD_ID]
        for k, v in pairs(saved_guids) do
            Config.GUIDS[k] = v
        end
        _G.create_battlefield_debug_buttons = nil
        _tts_mock.restore()
    end)

    -- Sweep 1 -------------------------------------------------------------
    it(
        "destroys the relic family by CardID -- the deck clone and the display cards -- and forgets the active deck",
        function()
            fake({ guid = "rdeck1", x = -17, z = -7, type = "Deck", rows = { { CardID = RELIC_CARD_ID } } })
            fake({ guid = "rcard1", x = -17, z = -4, type = "Card", card_id = RELIC_CARD_ID })
            fake({ guid = "rcard2", x = -17, z = -1, type = "Card", card_id = RELIC_CARD_ID })
            fake({ guid = "bystand", x = -17, z = 2, type = "Card", card_id = UNIT_CARD_ID })
            Config.GUIDS.relic_deck_active = "rdeck1"

            Setup.teardown_previous_game()

            local d = destroyed_set()
            assert.are.equal(1, d.rdeck1, "game 1's relic deck clone survived")
            assert.are.equal(1, d.rcard1, "a game-1 display card survived")
            assert.are.equal(1, d.rcard2, "a game-1 display card survived")
            assert.is_nil(d.bystand, "a non-relic card was destroyed by the relic sweep")
            assert.is_nil(d[Config.GUIDS.relic_deck_template], "the off-table relic TEMPLATE was destroyed")
            assert.is_nil(Config.GUIDS.relic_deck_active, "relic_deck_active still names game 1's dead deck")
        end
    )

    -- F15: the Deck arm's negative. Sweep 1 is a TABLE-WIDE scan, so this
    -- predicate is all that stands between it and every Deck at |x| < 100.
    it("leaves a Deck of UNIT cards alone even though sweep 1 scans every Deck on the table", function()
        fake({
            guid = "udeck",
            x = 5,
            z = 5,
            type = "Deck",
            rows = { { CardID = UNIT_CARD_ID }, { CardID = UNIT_CARD_ID } },
        })

        Setup.teardown_previous_game()

        assert.is_nil(destroyed_set().udeck, "a Deck with no relic row was destroyed as a relic")
    end)

    -- Sweep 2 (and the emptied list) -----------------------------------------
    it("destroys every object start_standard cloned, never a source, and empties the list", function()
        seed_start_sources()

        Setup.start_standard()
        local clones = clone_guids()
        assert.are.equal(20, #clones, "fixture: start_standard should have cloned 20 objects")
        -- One of them already destroyed during play, frames ago: its handle is
        -- dead and its position must NOT be read.
        local dead = world[clones[3]]
        dead._gone = true
        destroyed = {}

        Setup.reset_for_new_game()

        local d = destroyed_set()
        for i, g in ipairs(clones) do
            if i ~= 3 then
                assert.are.equal(1, d[g], "clone " .. g .. " survived into game 2")
            end
        end
        assert.is_nil(d[clones[3]], "an already-destroyed clone was destroyed again")
        assert.are.equal(0, dead._dead_reads, "a DEAD handle was read (a CLR NRE live)")
        for g, o in pairs(world) do
            if not g:match("^cl%d+$") then
                assert.is_nil(d[g], "a non-clone " .. g .. " was destroyed (" .. tostring(o.getName()) .. ")")
            end
        end

        -- Emptied: the clones are REVIVED (their destroys never land), so their
        -- handles are live and `isDestroyed()` cannot be what stops a second
        -- destroy -- only an emptied `cloned_objects` can. The relic deck clone
        -- stays dead: sweep 1 would (rightly) find a revived one by CardID.
        for _, o in pairs(world) do
            if o._state == "destroyed" and Bridge.is_relic_object(o) then
                o._gone = true
            end
            o._state = nil
        end
        destroyed = {}
        assert.has_no.errors(function()
            Setup.reset_for_new_game()
        end)
        assert.are.equal(
            0,
            #destroyed,
            "a second reset destroyed " .. table.concat(destroyed, ",") .. " -- cloned_objects was not emptied"
        )
    end)

    -- F13: a standee sweep 2 destroyed is not ALSO bagged by sweep 3.
    it("destroys a tracked-clone standee once and never bags it, even pool-marked and bound to a unit", function()
        seed_start_sources({
            ["6543df"] = { type = "Custom_Model", name = UNIT_NAME, gm = "origin:1,1,1" },
            ["f1e2c7"] = { type = "Custom_Model", name = UNIT_NAME, gm = "origin:2,1,2" },
        })
        Setup.start_standard()
        local marked, bound
        for _, g in ipairs(clone_guids()) do
            if world[g].getGMNotes() == "origin:1,1,1" then
                marked = g
            elseif world[g].getGMNotes() == "origin:2,1,2" then
                bound = g
            end
        end
        assert.is_string(marked, "fixture: the origin-marked clone")
        assert.is_string(bound, "fixture: the bound clone")
        Bridge._pool_taken[marked] = true
        Bridge._pool_taken[bound] = true
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = bound }
        destroyed = {}

        Setup.teardown_previous_game()

        local d = destroyed_set()
        assert.are.equal(1, d[marked])
        assert.are.equal(1, d[bound])
        assert.are.same({}, bagged, "a standee sweep 2 destroyed was also bagged")
    end)

    -- F11 -------------------------------------------------------------------
    it("destroys the two *_tracker_active trackers when nothing tracks them, and forgets both", function()
        fake({ guid = "trk1", x = 11, z = -16.5, name = "Mastery Tracker (Red)" })
        fake({ guid = "trk2", x = -11, z = 16.5, name = "Mastery Tracker (Blue)" })
        Config.GUIDS.red_tracker_active = "trk1"
        Config.GUIDS.blue_tracker_active = "trk2"

        Setup.teardown_previous_game()

        local d = destroyed_set()
        assert.are.equal(1, d.trk1)
        assert.are.equal(1, d.trk2)
        assert.is_nil(Config.GUIDS.red_tracker_active)
        assert.is_nil(Config.GUIDS.blue_tracker_active)
    end)

    -- S96 F2 ----------------------------------------------------------------
    it("destroys a d20 Bridge.get_player_die healed onto the table, and forgets it", function()
        fake({ guid = "heal1", x = 5, z = -16.5, name = "Die_20" })
        fake({ guid = "keep1", x = -5, z = 16.5, name = "Die_20" })
        Bridge._healed_dice = { heal1 = "player1" }

        Setup.teardown_previous_game()

        local d = destroyed_set()
        assert.are.equal(1, d.heal1, "the healed stand-in is a clone of game 1: it goes")
        assert.is_nil(d.keep1, "a die nobody healed is not this sweep's to touch")
        assert.are.same({}, Bridge._healed_dice)
    end)

    -- The refusal set (F14) --------------------------------------------------
    it("refuses every refusal-set GUID reached through a GUID door, even ON the table", function()
        -- All ON-table, so only the refusal set can stop them (not the |x| gate).
        world[Config.GUIDS.relic_deck_template] = nil
        fake({
            guid = Config.GUIDS.relic_deck_template,
            x = 5,
            type = "Deck",
            rows = { { CardID = RELIC_CARD_ID } },
        })
        fake({ guid = "6543df", x = 6, name = "Legion box" }) -- FACTION_BOXES
        fake({ guid = "a68ad4", x = 7, name = "Sigrith box" }) -- SEEKER_LIST
        fake({ guid = "2b3542", x = 8, name = "Rulebook" }) -- SETUP_OBJECTS
        Bridge._card_owners = {
            [Config.GUIDS.battlefield] = "player1",
            ["6543df"] = "player1",
            ["a68ad4"] = "player2",
        }
        State.terrain_pieces = { { guid = Config.GUIDS.relic_deck_template }, { guid = "2b3542" } }

        Setup.teardown_previous_game()

        local d = destroyed_set()
        assert.is_nil(d[Config.GUIDS.battlefield], "the battlefield (Config.GUIDS) was destroyed")
        assert.is_nil(d[Config.GUIDS.relic_deck_template], "the relic template (Config.GUIDS) was destroyed")
        assert.is_nil(d["6543df"], "a FACTION_BOXES source was destroyed")
        assert.is_nil(d["a68ad4"], "a SEEKER_LIST box was destroyed")
        assert.is_nil(d["2b3542"], "a SETUP_OBJECTS source was destroyed")
    end)

    it("refuses anything at |x| >= 100 even when a tracked GUID resolves it", function()
        fake({ guid = "farcard", x = 145, type = "Card", card_id = UNIT_CARD_ID })
        fake({ guid = "farcar2", x = -100, type = "Card", card_id = UNIT_CARD_ID })
        Bridge._card_owners = { farcard = "player1", farcar2 = "player2" }

        Setup.teardown_previous_game()

        local d = destroyed_set()
        assert.is_nil(d.farcard, "an off-table (x=145) object was destroyed")
        assert.is_nil(d.farcar2, "an off-table (x=-100) object was destroyed")
    end)

    -- Sweep 3 + ORDER -------------------------------------------------------
    it("bags a unit's pool-sourced standee in the pool, not destroyed (and runs BEFORE State.init)", function()
        -- No origin marker and not a tracked clone: the only thing that names
        -- this model as game 1's is State.units -- which State.init() wipes.
        pool_standee("pstand", 8, -3)
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "pstand" }

        Setup.reset_for_new_game()

        assert.are.same({ "pstand" }, bagged, "the pool-sourced standee was not bagged")
        assert.is_nil(destroyed_set().pstand, "a pool-sourced standee was DESTROYED -- the pool loses a model")
    end)

    it("bags a claimed standee and an unbound origin-marked pool standee left on the table", function()
        pool_standee("clmd", 4, 4)
        Bridge._claimed_standee_return = { clmd = { position = { 0, 1, 0 } } }
        -- take_standee_from_pool writes an origin marker too (the tray slot), so
        -- a pool standee whose unit is gone is still recognisable by it.
        pool_standee("orph", 20, -20, "origin:20.000,1.100,-20.000")
        -- A husk is not a standee: neither bagged nor destroyed here.
        fake({ guid = "husk9", x = -20, z = 0, name = "Husk", type = "Custom_Model" })

        Setup.teardown_previous_game()

        table.sort(bagged)
        assert.are.same({ "clmd", "orph" }, bagged)
        assert.is_nil(destroyed_set().husk9)
    end)

    -- F4: only models taken from the REAL pool go back into it.
    it("destroys a stray standee that did not come from the pool, and bags one that did", function()
        fake({ guid = "stray", x = 8, z = -3, name = UNIT_NAME, type = "Custom_Model" })
        fake({ guid = "rsave", x = 16.5, z = -17, name = UNIT_NAME, type = "Generic", gm = "origin:16.5,1.1,-17" })
        pool_standee("fromp", 9, -3)
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "stray" }
        State.units.u2 = { id = "u2", owner = "player1", name = UNIT_NAME, guid = "fromp" }

        Setup.teardown_previous_game()

        local d = destroyed_set()
        assert.are.same({ "fromp" }, bagged, "the real pool received a model it never gave out")
        assert.are.equal(1, d.stray, "a unit's non-pool standee survived")
        assert.are.equal(1, d.rsave, "a restored save's origin-marked (unpacked) standee survived")
    end)

    -- F1: a unit deployed with no model binds its CARD as `guid`.
    it("never bags a unit's CARD bound as its guid (no-standee deploy); sweep 4 destroys it", function()
        fake({ guid = "c1", x = 12, z = -18, type = "Card", card_id = UNIT_CARD_ID })
        Bridge._pool_taken.c1 = true
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "c1", card_guid = "c1" }
        -- The is_standee_object term alone: a CARD reached through the claimed door.
        fake({ guid = "c4", x = 13, z = -18, type = "Card", card_id = UNIT_CARD_ID })
        Bridge._pool_taken.c4 = true
        Bridge._claimed_standee_return = { c4 = { position = { 0, 1, 0 } } }
        Bridge._card_owners = { c4 = "player1" }
        -- The guid == card_guid term alone: a standee-typed object bound as both.
        pool_standee("sc", 14, -18)
        State.units.u3 = { id = "u3", owner = "player1", name = UNIT_NAME, guid = "sc", card_guid = "sc" }
        -- Positive twin: a real standee bound as guid is still bagged.
        pool_standee("s2", 15, -18)
        State.units.u2 = { id = "u2", owner = "player1", name = UNIT_NAME, guid = "s2", card_guid = "c2" }

        Setup.teardown_previous_game()

        local d = destroyed_set()
        assert.are.same({ "s2" }, bagged)
        assert.are.equal(1, d.c1, "the unit's card was not destroyed exactly once")
        assert.are.equal(1, d.c4, "the claimed CARD was not destroyed exactly once")
        assert.are.equal(1, d.sc, "the object bound as guid AND card_guid was not destroyed as the card")
    end)

    -- N1: the ONE production writer of Bridge._pool_taken ---------------------
    it("bags a model the REAL take_standee_from_pool handed out (standees_bagged=1, destroyed=0)", function()
        local pool = world[Config.GUIDS.miniature_pool]
        pool.getObjects = function()
            return { { name = UNIT_NAME, nickname = UNIT_NAME, guid = "pm1" } }
        end
        pool.takeObject = function(params)
            local p = params.position or {}
            local model = fake({ guid = "pm1", x = p.x or 0, z = p.z or 0, name = UNIT_NAME, type = "Custom_Model" })
            if params.callback_function then
                params.callback_function(model)
            end
            return model
        end
        local got
        Bridge.take_standee_from_pool(UNIT_NAME, "player1", function(ok, guid)
            got = ok and guid or nil
        end)
        assert.are.equal("pm1", got, "fixture: the take succeeded")
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = got }

        Setup.teardown_previous_game()

        assert.are.same({ "pm1" }, bagged)
        -- Pruned AS it is bagged: in this same frame the model still resolves
        -- (m4), so only the bag-time prune can have removed the record.
        assert.is_nil(Bridge._pool_taken.pm1, "a bagged model is still recorded as out of the pool")
        local b = teardown_beacons()[1]
        assert.truthy(b:find("standees_bagged=1 standees_destroyed=0", 1, true), b)
    end)

    -- N2: PLAY AGAIN runs the reset TWICE ------------------------------------
    it("keeps a pool model it could not bag through BOTH resets of a PLAY AGAIN chain", function()
        world[Config.GUIDS.miniature_pool] = nil
        pool_standee("pkeep", 8, -3, "origin:8.000,1.100,-3.000")
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "pkeep" }

        Setup.reset_for_new_game() -- confirmPlayAgain
        end_frame()
        Setup.reset_for_new_game() -- start_standard

        assert.is_nil(destroyed_set().pkeep, "the second reset destroyed the pool's model")
        assert.is_not_nil(live("pkeep"), "the pool's model is gone from the table")
        assert.is_true(Bridge._pool_taken.pkeep == true, "the second reset forgot the model is the pool's")
        local b = teardown_beacons()
        assert.are.equal(2, #b)
        for _, line in ipairs(b) do
            assert.truthy(line:find("standees_destroyed=0", 1, true), line)
        end
    end)

    it("bags a pool model once across both resets and forgets it afterwards", function()
        pool_standee("pback", 8, -3, "origin:8.000,1.100,-3.000")
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "pback" }

        Setup.reset_for_new_game()
        end_frame()
        Setup.reset_for_new_game()

        assert.are.same({ "pback" }, bagged)
        assert.is_nil(destroyed_set().pback)
        assert.is_nil(Bridge._pool_taken.pback, "a bagged model is still recorded as out of the pool")
    end)

    it("forgets a pool record whose model no longer resolves at all", function()
        Bridge._pool_taken.vanished = true

        Setup.teardown_previous_game()

        assert.is_nil(Bridge._pool_taken.vanished)
    end)

    -- R1: one model, three doors, a putObject that throws -> counted ONCE ------
    it("counts a pool model whose putObject fails once, however many doors reach it", function()
        local pool = world[Config.GUIDS.miniature_pool]
        local attempts = 0
        pool.putObject = function()
            attempts = attempts + 1
            error("putObject refused")
        end
        pool_standee("pfail", 8, -3, "origin:8.000,1.100,-3.000")
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "pfail" }
        Bridge._claimed_standee_return = { pfail = { position = { 0, 1, 0 } } }

        Setup.teardown_previous_game()

        assert.are.equal(1, attempts, "putObject was retried by a later door")
        local line
        for _, m in ipairs(prints) do
            if m:find("could not be put back", 1, true) then
                line = m
            end
        end
        assert.are.equal(
            "[Setup] Teardown: 1 pool standee(s) could not be put back in the Miniature Pool -- left on the table",
            line
        )
        assert.is_nil(destroyed_set().pfail, "a pool model was destroyed after a failed putObject")
        assert.is_true(Bridge._pool_taken.pfail == true, "the failed model lost its pool record")
    end)

    -- R2: the missing-pool line is silent when nothing was left ---------------
    it("stays silent about the missing pool when no pool model was on the table", function()
        world[Config.GUIDS.miniature_pool] = nil

        Setup.teardown_previous_game()

        for _, m in ipairs(prints) do
            assert.is_nil(m:find("Miniature Pool not found", 1, true), m)
        end
    end)

    -- F5 --------------------------------------------------------------------
    it("leaves pool standees on the table, says so, when the Miniature Pool does not resolve", function()
        world[Config.GUIDS.miniature_pool] = nil
        pool_standee("pstand", 8, -3)
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "pstand" }

        Setup.teardown_previous_game()

        assert.are.same({}, bagged)
        assert.is_nil(destroyed_set().pstand, "a pool model was DESTROYED because the pool was missing")
        local warned = false
        for _, m in ipairs(prints) do
            if m == "[Setup] Teardown: Miniature Pool not found -- pool standees left on the table" then
                warned = true
            end
        end
        assert.is_true(warned, "no missing-pool warning")
    end)

    -- F18 (1), (2), (7) -----------------------------------------------------
    it("does not bag an off-table standee or a refusal-set GUID bound to a unit", function()
        pool_standee("farst", 150, 0)
        pool_standee("2b3542", 5, 5)
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "farst" }
        State.units.u2 = { id = "u2", owner = "player1", name = UNIT_NAME, guid = "2b3542" }

        Setup.teardown_previous_game()

        assert.are.same({}, bagged)
        assert.are.same({}, destroyed)
    end)

    it("does not destroy a model it bagged when a later GUID door (hand owners) reaches it", function()
        pool_standee("both", 8, -3)
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "both" }
        Bridge._card_owners = { both = "player1" }

        Setup.teardown_previous_game()

        assert.are.same({ "both" }, bagged)
        assert.is_nil(destroyed_set().both, "a model mid-flight into the pool (m4) was destroyed")
    end)

    -- S47 (S46 carry-over 1): the LEFT analogue of the bagged case. A pool model
    -- with no pool to go back to is left on the table; a later GUID door -- here
    -- the hand-owner door of sweep 4, which CAN reach a standee GUID -- must not
    -- then destroy it, and must not count it a second time.
    it("does not destroy a pool model it LEFT on the table when a later GUID door (hand owners) reaches it", function()
        world[Config.GUIDS.miniature_pool] = nil
        pool_standee("leftb", 8, -3)
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, guid = "leftb" }
        Bridge._card_owners = { leftb = "player1" }

        Setup.teardown_previous_game()

        assert.are.same({}, bagged)
        assert.is_nil(destroyed_set().leftb, "a pool model LEFT on the table (no pool) was destroyed by a later door")
        assert.is_true(Bridge._pool_taken.leftb == true, "the left model lost its pool record")
        local warnings = 0
        for _, m in ipairs(prints) do
            if m == "[Setup] Teardown: Miniature Pool not found -- pool standees left on the table" then
                warnings = warnings + 1
            end
        end
        assert.are.equal(1, warnings, "missing-pool warning count")
        local beacon = teardown_beacons()[1]
        assert.is_truthy(beacon:find("standees_destroyed=0 cards=0 ", 1, true), beacon)
    end)

    -- Sweep 4 ---------------------------------------------------------------
    it("destroys untracked cards by GUID: hand owners, deployed row, attachments, relic card, hand zone", function()
        fake({ guid = "hand1", x = 3, z = -28, type = "Card" })
        fake({ guid = "row1", x = 12, z = -18, type = "Card" })
        fake({ guid = "att1", x = 13, z = -18, type = "Card" })
        fake({ guid = "rel1", x = 14, z = -18, type = "Card" })
        fake({ guid = "inhand", x = 1, z = 28, type = "Card" })
        fake({ guid = "tile", x = 2, z = 28, type = "Tile" })
        fake({ guid = "dk1", x = 5, z = 5, type = "Deck", rows = { { CardID = UNIT_CARD_ID } } })
        local zone = fake({ guid = Config.GUIDS.blue_hand_zone, x = 0, z = 28, type = "ScriptingTrigger" })
        zone.getObjects = function()
            return { world.inhand, world.tile }
        end
        Bridge._card_owners = { hand1 = "player1" }
        Bridge._deck_guids = { player1 = "dk1" }
        State.units.u1 = {
            id = "u1",
            owner = "player1",
            name = UNIT_NAME,
            card_guid = "row1",
            attachment_guids = { "att1" },
            relic_card_guid = "rel1",
        }

        Setup.teardown_previous_game()

        local d = destroyed_set()
        for _, g in ipairs({ "hand1", "row1", "att1", "rel1", "inhand", "dk1" }) do
            assert.are.equal(1, d[g], g .. " survived into game 2")
        end
        assert.is_nil(d[Config.GUIDS.blue_hand_zone], "the hand ZONE itself was destroyed")
        assert.is_nil(d.tile, "a non-card (Tile) in a hand zone was destroyed")
    end)

    it("does not destroy an object whose position cannot be read", function()
        fake({ guid = "nopos", type = "Card", nil_pos = true })
        Bridge._card_owners = { nopos = "player1" }

        Setup.teardown_previous_game()

        assert.is_nil(destroyed_set().nopos)
    end)

    -- Sweep 5 ---------------------------------------------------------------
    it("destroys what sits on the piles and the seat's asset slots, and nothing beside them", function()
        fake({ guid = "disc1", x = 20, y = 1.2, z = -13, type = "Card", card_id = UNIT_CARD_ID })
        fake({ guid = "ban2", x = -23, y = 1.2, z = 13, type = "Deck", rows = { { CardID = UNIT_CARD_ID } } })
        fake({ guid = "deckp1", x = 17, y = 1.1, z = -13, type = "Card", card_id = UNIT_CARD_ID })
        fake({ guid = "leg2", x = -17, y = 1, z = 9, type = "Card", card_id = UNIT_CARD_ID })
        fake({ guid = "seek1", x = 20, y = 0.96, z = -9, type = "Card", card_id = UNIT_CARD_ID })
        fake({ guid = "mid", x = 0, y = 1, z = 0, type = "Card", card_id = UNIT_CARD_ID })
        fake({ guid = "label", x = 20, y = 1.2, z = -13, type = "3DText", name = "Discard" })

        Setup.teardown_previous_game()

        local d = destroyed_set()
        for _, g in ipairs({ "disc1", "ban2", "deckp1", "leg2", "seek1" }) do
            assert.are.equal(1, d[g], g .. " survived -- populate_decks_from_table would absorb it into game 2")
        end
        assert.is_nil(d.mid, "a card away from every anchor was destroyed")
        assert.is_nil(d.label, "a pile LABEL (not a card) was destroyed")
    end)

    -- F3: nothing destroyed or bagged this pass is read again ----------------
    it("never reads position or type off what this pass already destroyed or bagged", function()
        -- A tracked clone sitting on a pile anchor (game 1's start chain; its own
        -- reset runs frames before this teardown, hence end_frame).
        seed_start_sources({ ["2b3542"] = { type = "Card", clone_at = { 20, 1.2, -13 } } })
        Setup.start_standard()
        end_frame()
        destroyed = {}
        -- A dealt card both owned (sweep 4, door 1) and in the hand zone (door 5).
        fake({ guid = "dealt", x = 1, z = 28, type = "Card" })
        local zone = fake({ guid = Config.GUIDS.blue_hand_zone, x = 0, z = 28, type = "ScriptingTrigger" })
        zone.getObjects = function()
            return { world.dealt }
        end
        Bridge._card_owners = { dealt = "player2" }
        -- A pool model standing on the other seat's discard: bagged in sweep 3,
        -- still LISTED when sweep 5 scans that anchor (m4).
        pool_standee("onpile", -20, 13)
        State.units.u1 = { id = "u1", owner = "player2", name = UNIT_NAME, guid = "onpile" }
        for _, o in pairs(world) do
            o._dead_reads = 0
        end

        Setup.teardown_previous_game()

        local n, who = total_dead_reads()
        assert.are.equal(0, n, "read after destroy/bag on: " .. who)
        assert.are.same({ "onpile" }, bagged)
        assert.are.equal(1, destroyed_set().dealt)
    end)

    it("takes the unit buttons off BEFORE the first destroy", function()
        fake({ guid = "ter1", x = 2, z = 2, name = "Ruin" })
        State.terrain_pieces = { { guid = "ter1" } }
        local real = Bridge.clear_unit_buttons
        Bridge.clear_unit_buttons = function()
            table.insert(events, "clear_unit_buttons")
            return real()
        end

        local ok, err = pcall(Setup.reset_for_new_game)
        Bridge.clear_unit_buttons = real

        assert.is_true(ok, tostring(err))
        assert.are.equal("clear_unit_buttons", events[1], table.concat(events, " "))
        assert.are.equal("destroy:ter1", events[2], table.concat(events, " "))
    end)

    -- Sweep 6 ---------------------------------------------------------------
    it("destroys placed terrain, unplaced tray terrain, and the husks game 1 tracked", function()
        fake({ guid = "ter1", x = 2, z = 2, name = "Ruin" })
        fake({ guid = "ter2", x = 17, z = -2, name = "Mire" })
        fake({ guid = "husk1", x = 5, z = 5, name = "Husk" })
        fake({ guid = "husk2", x = -20, z = 2.5, name = "Husk" })
        State.terrain_pieces = { { guid = "ter1" } }
        State.terrain_trays = { player1 = { a = { guid = "ter2" } }, player2 = {} }
        State.husks = { husk_1 = { guid = "husk1", active = true } }
        State.husk_tray = { husk2 = { position = { x = -20, y = 1, z = 2.5 } } }

        Setup.teardown_previous_game()

        local d = destroyed_set()
        for _, g in ipairs({ "ter1", "ter2", "husk1", "husk2" }) do
            assert.are.equal(1, d[g], g .. " survived into game 2")
        end
    end)

    -- Sweep 7 ---------------------------------------------------------------
    it("clears the battlefield's buttons and re-creates the persistent debug set, in that order", function()
        Setup.teardown_previous_game()

        assert.are.same({ "clear", "debug" }, debug_button_calls)
    end)

    -- F9: PLAY AGAIN during the seeker unpack --------------------------------
    it("destroys the seeker-box clone and every object a stale unpack take hands back after a reset", function()
        local takes = {}
        local box = fake({ guid = "a68ad4", x = -151, name = "Sigrith box", type = "Bag" })
        box.clone = function()
            local bag = fake({ guid = "bagcl", x = -45, z = -30, name = "Sigrith", type = "Bag" })
            bag.getObjects = function()
                return {
                    { name = "Models", nickname = "Models", guid = "mb" },
                    { name = "Terrain", nickname = "Terrain", guid = "tb" },
                    { name = "Deck", nickname = "Deck", guid = "dk" },
                    { name = "Odd", nickname = "Odd", guid = "od" },
                }
            end
            bag.takeObject = function(params)
                table.insert(takes, params)
            end
            return bag
        end

        Setup.unpack_deck_box("a68ad4", "Red", function() end)
        assert.are.equal(4, #takes, "fixture: four takes queued")
        destroyed = {}

        Setup.reset_for_new_game()
        assert.are.equal(1, destroyed_set().bagcl, "the seat's box clone survived the reset")

        destroyed = {}
        for i, params in ipairs(takes) do
            local obj = fake({ guid = "taken" .. i, x = -50, z = -30 + i })
            params.callback_function(obj)
        end

        local d = destroyed_set()
        for i = 1, 4 do
            assert.are.equal(1, d["taken" .. i], "a stale take's object " .. i .. " was left on the table")
        end
    end)

    -- F8: a deferred re-lock on an object the teardown destroyed -------------
    it("the relic-attach re-lock does not touch a relic card destroyed before it fires", function()
        local queued = {}
        _G.Wait.frames = function(fn)
            table.insert(queued, fn)
        end
        fake({ guid = "row1", x = 12, z = -18, type = "Card", card_id = UNIT_CARD_ID })
        local relic = fake({ guid = "rel1", x = -17, z = -4, type = "Card", card_id = RELIC_CARD_ID })
        State.units.u1 = { id = "u1", owner = "player1", name = UNIT_NAME, card_guid = "row1" }

        Bridge.attach_relic_to_unit("rel1", "u1")
        assert.is_true(#queued >= 1, "fixture: the re-lock was queued")
        _G.destroyObject(relic)
        end_frame()
        relic._dead_reads = 0

        for _, fn in ipairs(queued) do
            assert.has_no.errors(fn)
        end
        assert.are.equal(0, relic._dead_reads, "the deferred tail touched a destroyed relic card")
    end)

    -- Idempotence, beacon, headless ----------------------------------------
    it("is idempotent: each object destroyed once, and a second call destroys nothing", function()
        fake({ guid = "rcard1", x = -17, z = -4, type = "Card", card_id = RELIC_CARD_ID })
        fake({ guid = "disc1", x = 20, y = 1.2, z = -13, type = "Card", card_id = UNIT_CARD_ID })
        Bridge._card_owners = { disc1 = "player1" }
        State.terrain_pieces = { { guid = "disc1" } }

        Setup.teardown_previous_game()
        assert.are.equal(2, #destroyed, "each object destroyed exactly once across the sweeps")
        end_frame()
        destroyed = {}

        assert.has_no.errors(function()
            Setup.teardown_previous_game()
        end)
        assert.are.equal(0, #destroyed)
    end)

    it("emits exactly one [Setup] summary beacon carrying every per-sweep count", function()
        -- Distinct counts per key so a swapped argument is visible.
        fake({ guid = "rc1", x = -17, z = -4, type = "Card", card_id = RELIC_CARD_ID }) -- relics = 1
        fake({ guid = "trk1", x = 11, z = -16.5 })
        fake({ guid = "trk2", x = -11, z = 16.5 })
        Config.GUIDS.red_tracker_active = "trk1" -- clones = 2
        Config.GUIDS.blue_tracker_active = "trk2"
        for i = 1, 3 do -- standees_bagged = 3
            pool_standee("pb" .. i, 30 + i, 0)
            State.units["ub" .. i] = { id = "ub" .. i, owner = "player1", name = UNIT_NAME, guid = "pb" .. i }
        end
        for i = 1, 4 do -- standees_destroyed = 4
            fake({ guid = "sd" .. i, x = 40 + i, z = 0, name = UNIT_NAME, type = "Custom_Model" })
            State.units["ud" .. i] = { id = "ud" .. i, owner = "player1", name = UNIT_NAME, guid = "sd" .. i }
        end
        Bridge._card_owners = {}
        for i = 1, 5 do -- cards = 5
            fake({ guid = "hc" .. i, x = 50 + i, z = 0, type = "Card" })
            Bridge._card_owners["hc" .. i] = "player1"
        end
        -- piles = 6: six loose cards on player1's discard
        for i = 1, 6 do
            fake({ guid = "pc" .. i, x = 20, y = 1 + i * 0.15, z = -13, type = "Card", card_id = UNIT_CARD_ID })
        end
        State.terrain_pieces = {}
        for i = 1, 7 do -- terrain = 7
            fake({ guid = "tp" .. i, x = 60 + i, z = 0 })
            table.insert(State.terrain_pieces, { guid = "tp" .. i })
        end
        State.husk_tray = {}
        for i = 1, 8 do -- husks = 8
            fake({ guid = "hk" .. i, x = 70 + i, z = 0, name = "Husk" })
            State.husk_tray["hk" .. i] = { position = { x = 0, y = 1, z = 0 } }
        end

        Setup.teardown_previous_game()

        local b = teardown_beacons()
        assert.are.same({
            "[Setup] Teardown of the previous game: relics=1 clones=2 standees_bagged=3 standees_destroyed=4 "
                .. "cards=5 piles=6 terrain=7 husks=8 buttons=reset",
        }, b)
    end)

    it("is a no-op headless (no getAllObjects)", function()
        fake({ guid = "ter1", x = 2, z = 2, name = "Ruin" })
        State.terrain_pieces = { { guid = "ter1" } }
        _G.getAllObjects = nil

        assert.has_no.errors(function()
            Setup.teardown_previous_game()
        end)
        assert.are.equal(0, #destroyed)
        assert.are.equal(0, #debug_button_calls)
        assert.are.equal(0, #teardown_beacons())
    end)

    it("runs at the top of reset_for_new_game, before Terrain.reset and State.init", function()
        local seen = {}
        local real_teardown = Setup.teardown_previous_game
        local real_terrain_reset = Terrain.reset
        local real_init = State.init
        Setup.teardown_previous_game = function()
            table.insert(seen, "teardown")
        end
        Terrain.reset = function()
            table.insert(seen, "terrain_reset")
        end
        State.init = function()
            table.insert(seen, "state_init")
            return real_init()
        end
        local ok, err = pcall(Setup.reset_for_new_game)
        Setup.teardown_previous_game = real_teardown
        Terrain.reset = real_terrain_reset
        State.init = real_init
        assert.is_true(ok, tostring(err))
        assert.are.same({ "teardown", "terrain_reset", "state_init" }, seen)
    end)
end)
