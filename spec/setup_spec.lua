-- Tests for lua/setup.lua
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.movement")
require("lua.geometry")
require("lua.terrain")
require("lua.placement")
require("lua.phases")
require("lua.ui")
-- Real Bridge, not a stub: Setup.commit_start_game's hot-seat recompute has
-- to be exercised through the actual detector, and without this require the
-- module would be present or absent depending on which OTHER spec file
-- busted happened to load first (fatal under --shuffle).
require("lua.bridge")
require("lua.setup")
require("lua.effects.registry")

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

describe("Setup", function()
    local cloned_objects

    before_each(function()
        State.init()
        Events.reset()
        cloned_objects = {}

        -- Track clone calls
        _G.getObjectFromGUID = function(guid)
            return {
                guid = guid,
                clone = function(params)
                    local pos = (params and params.position) or { 0, 0, 0 }
                    local obj = {
                        guid = guid .. "_clone",
                        getGUID = function()
                            return guid .. "_clone"
                        end,
                        getName = function()
                            if guid == "ed55e6" then
                                return "Mastery Tracker (Red)"
                            end
                            if guid == "bc4615" then
                                return "Mastery Tracker (Blue)"
                            end
                            return ""
                        end,
                        setRotation = function() end,
                        setLock = function() end,
                        lock = function() end,
                        getPosition = function()
                            return pos
                        end,
                        shuffle = function() end,
                        takeObject = function()
                            return {}
                        end,
                        createButton = function() end,
                        clearButtons = function() end,
                        getRotation = function()
                            return { x = 0, y = 0, z = 0 }
                        end,
                        setRotationSmooth = function() end,
                        setPositionSmooth = function() end,
                        getObjects = function()
                            return {}
                        end,
                        tag = "",
                        type = "",
                    }
                    table.insert(cloned_objects, { guid = guid, obj = obj })
                    return obj
                end,
                getPosition = function()
                    return { 0, 0, 0 }
                end,
                setPosition = function() end,
                lock = function() end,
                getRotation = function()
                    return { x = 0, y = 0, z = 0 }
                end,
                setRotationSmooth = function() end,
                createButton = function() end,
                clearButtons = function() end,
                getObjects = function()
                    return {}
                end,
            }
        end
        _G.UI.setAttribute = function() end
        _G.UI.setXml = function() end
        _G.UI.getXml = function()
            return ""
        end
    end)

    it("start_standard clones 20 objects", function()
        Setup.start_standard()
        -- 9 core + 4 faction boxes + 3 extras (dice, FAQ) + 4 reinforcement packs
        assert.are.equal(20, #cloned_objects)
    end)

    it("start_standard clones the four v14.2.2 reinforcement pack bags", function()
        Setup.start_standard()
        local guids = {}
        for _, entry in ipairs(cloned_objects) do
            guids[entry.guid] = true
        end
        assert.is_true(guids["667210"] ~= nil, "order pack cloned")
        assert.is_true(guids["57b675"] ~= nil, "legion pack cloned")
        assert.is_true(guids["1e6aa2"] ~= nil, "primal pack cloned")
        assert.is_true(guids["ce7da5"] ~= nil, "conclave pack cloned")
    end)

    it("start_standard falls back to the pre-November relic deck when the current one is absent", function()
        -- The official mod's 11 November 2026 update replaced the relic deck
        -- (GUID 05485f -> 5a4326). The dev save still holds the old one.
        local real = _G.getObjectFromGUID
        _G.getObjectFromGUID = function(guid)
            if guid == "5a4326" then
                return nil
            end
            return real(guid)
        end
        Setup.start_standard()
        local guids = {}
        for _, entry in ipairs(cloned_objects) do
            guids[entry.guid] = true
        end
        assert.is_true(guids["05485f"] ~= nil, "the older relic deck is cloned")
        assert.are.equal(20, #cloned_objects)
        assert.are.equal("05485f_clone", Config.GUIDS.relic_deck_active)
    end)

    it("start_standard clones expected GUIDs", function()
        Setup.start_standard()
        local guids = {}
        for _, entry in ipairs(cloned_objects) do
            guids[entry.guid] = true
        end
        assert.is_true(guids["2b3542"] ~= nil, "rulebook cloned")
        assert.is_true(guids["5a4326"] ~= nil, "relic deck cloned (the November 2026 mod's deck)")
        assert.is_nil(guids["05485f"], "the older relic deck is not cloned beside it")
        assert.is_true(guids["bb6351"] ~= nil, "initiative token cloned")
        assert.is_true(guids["ed55e6"] ~= nil, "red tracker cloned")
        assert.is_true(guids["bc4615"] ~= nil, "blue tracker cloned")
    end)

    it("start_standard stores tracker GUIDs in Config", function()
        Setup.start_standard()
        assert.are.equal("ed55e6_clone", Config.GUIDS.red_tracker_active)
        assert.are.equal("bc4615_clone", Config.GUIDS.blue_tracker_active)
    end)

    it("start_standard resets Placement engine state", function()
        local resetted = false
        local saved = Placement.reset
        Placement.reset = function()
            resetted = true
        end
        Setup.start_standard()
        Placement.reset = saved
        assert.is_true(resetted)
    end)

    it("show_deck_spawner positions spawner for Red", function()
        local set_pos = nil
        _G.getObjectFromGUID = function()
            return {
                setPosition = function(pos)
                    set_pos = pos
                end,
                lock = function() end,
            }
        end
        Setup.show_deck_spawner("Red")
        assert.is_not_nil(set_pos)
        assert.are.equal(0, set_pos[1])
        assert.are.equal(-28, set_pos[3])
    end)

    it("show_deck_spawner positions spawner for Blue", function()
        local set_pos = nil
        _G.getObjectFromGUID = function()
            return {
                setPosition = function(pos)
                    set_pos = pos
                end,
                lock = function() end,
            }
        end
        Setup.show_deck_spawner("Blue")
        assert.is_not_nil(set_pos)
        assert.are.equal(0, set_pos[1])
        assert.are.equal(28, set_pos[3])
    end)

    it("show_deck_spawner default kind summons the original carde.io tiles", function()
        local requested = {}
        _G.getObjectFromGUID = function(guid)
            table.insert(requested, guid)
            return { setPosition = function() end, lock = function() end }
        end
        Setup.show_deck_spawner("Red")
        Setup.show_deck_spawner("Blue")
        assert.are.same({ "ebd5b8", "827dd4" }, requested)
    end)

    it('show_deck_spawner "new" kind summons the v14.2.2 New Importer tiles', function()
        local requested = {}
        local set_pos = nil
        _G.getObjectFromGUID = function(guid)
            table.insert(requested, guid)
            return {
                setPosition = function(pos)
                    set_pos = pos
                end,
                lock = function() end,
            }
        end
        Setup.show_deck_spawner("Red", "new")
        Setup.show_deck_spawner("Blue", "new")
        assert.are.same({ "e1e9b1", "629d05" }, requested)
        -- Author's default (2p) branch uses the same positions as the old tiles.
        assert.are.equal(0, set_pos[1])
        assert.are.equal(28, set_pos[3])
    end)

    it("create_deployment_buttons creates 4 buttons", function()
        local buttons_created = 0
        _G.getObjectFromGUID = function()
            return {
                createButton = function()
                    buttons_created = buttons_created + 1
                end,
            }
        end
        Setup.create_deployment_buttons()
        assert.are.equal(4, buttons_created)
    end)

    -- S25 Stage B: this used to assert the BARE INTEGER write
    -- (State.deployment_zone == 2). Bridge's overlay indexes
    -- State.deployment_zone[player_key], so a bare integer is a hard Lua
    -- error the moment the overlay is live -- which the D1 reorder makes it.
    -- The write now uses the same per-player table shape bidding.lua produces.
    it("choose_deployment_zone stores zone in State as a per-player table", function()
        Setup.choose_deployment_zone(2, "Red")
        assert.are.equal("table", type(State.deployment_zone))
        assert.are.equal(2, State.deployment_zone.player1)
        -- Zones are diagonal-opposite pairs; bidding.lua assigns the other
        -- player the OPPOSITE_ZONE, and so must this legacy path or the
        -- opponent ends up with no zone at all.
        assert.are.equal(3, State.deployment_zone.player2)
        -- NOTE: State.deployment_player has ZERO readers anywhere in lua/ (only
        -- three writers: here and bidding.lua:283/:305) and it is NOT in
        -- State.serialize's list, so it does not survive a reload either. This
        -- assertion is NOT load-bearing behaviour -- it pins the field's SHAPE,
        -- because the one thing that would hurt is a second writer putting a
        -- TTS colour in a field the others fill with a player_key. If a reader
        -- ever appears, that reader is what should be tested; if none does,
        -- delete the field and these two assertions together.
        assert.are.equal("player1", State.deployment_player)
    end)

    it("choose_deployment_zone's write is readable by Bridge._zone_id_for", function()
        Setup.choose_deployment_zone(2, "Red")
        assert.are.equal(2, Bridge._zone_id_for("player1"))
        assert.are.equal(3, Bridge._zone_id_for("player2"))
    end)

    it("choose_deployment_zone maps Blue to player2", function()
        Setup.choose_deployment_zone(1, "Blue")
        assert.are.equal(1, State.deployment_zone.player2)
        assert.are.equal(4, State.deployment_zone.player1)
        -- Shape pin only -- see the note on the player1 case above.
        assert.are.equal("player2", State.deployment_player)
    end)

    it("confirm_seeker_selection drives the v14.2.2 importer panel, not the deprecated one", function()
        -- v14.2.2 moved deckSpawnerPanel onto playAgainPanel's slot (-20 -180);
        -- activating it now overlaps that panel. The importer flow must use
        -- deckNewSpawnerPanel, and the tooltip must describe the new full-URL
        -- import code (the New Importer tiles pass the pasted code verbatim
        -- to WebRequest.get).
        local set_attrs = {}
        local saved = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            set_attrs[id] = set_attrs[id] or {}
            set_attrs[id][attr] = value
        end
        Setup.select_seeker("red", "none")
        Setup.select_seeker("blue", "none")
        Setup.confirm_seeker_selection()
        _G.UI.setAttribute = saved

        assert.are.equal("true", set_attrs["deckNewSpawnerPanel"] and set_attrs["deckNewSpawnerPanel"]["active"])
        assert.is_nil(set_attrs["deckSpawnerPanel"], "deprecated panel must not be touched")
        local tip = set_attrs["tooltipText"] and set_attrs["tooltipText"]["text"] or ""
        assert.is_truthy(tip:find("Copy TTS Code", 1, true))
        assert.is_truthy(tip:find("URL input", 1, true))
    end)

    it("confirm_seeker_selection sets setup_ready pending decision after setup_started", function()
        Setup.select_seeker("red", "none")
        Setup.select_seeker("blue", "none")
        Setup.confirm_seeker_selection()
        assert.is_true(State.setup_started)
        assert.is_not_nil(State.pending_decision)
        assert.are.equal("setup_ready", State.pending_decision.type)
        assert.is_function(State.pending_decision.callback)
    end)

    it("setup_ready callback dispatches to Phases.start_game", function()
        Setup.select_seeker("red", "none")
        Setup.select_seeker("blue", "none")
        local calls = 0
        local orig = Phases.start_game
        Phases.start_game = function()
            calls = calls + 1
        end
        Setup.confirm_seeker_selection()
        local cb = State.pending_decision.callback
        cb()
        Phases.start_game = orig
        assert.are.equal(1, calls)
    end)

    it("setup_ready callback runs populate→spawn_bid_zones→start_game in order", function()
        -- Regression for the empty-deck error: deleting the old onAdvancePhase
        -- handler also dropped its three-step setup pipeline. Without
        -- populate_decks_from_table the logical State.players[*].deck arrays
        -- stay empty and Phases.start_game aborts at its empty-deck guard.
        Setup.select_seeker("red", "none")
        Setup.select_seeker("blue", "none")
        local order = {}
        local orig_populate = Setup.populate_decks_from_table
        local orig_start = Phases.start_game
        local orig_bridge = _G.Bridge
        Setup.populate_decks_from_table = function()
            table.insert(order, "populate")
        end
        Phases.start_game = function()
            table.insert(order, "start_game")
        end
        _G.Bridge = {
            spawn_bid_zones = function()
                table.insert(order, "spawn_bid_zones")
            end,
        }
        Setup.confirm_seeker_selection()
        State.pending_decision.callback()
        Setup.populate_decks_from_table = orig_populate
        Phases.start_game = orig_start
        _G.Bridge = orig_bridge

        assert.are.same({ "populate", "spawn_bid_zones", "start_game" }, order)
    end)

    it("reset_camera calls Player.lookAt with Config values", function()
        local looked_at = nil
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return {
                    color = color,
                    lookAt = function(params)
                        looked_at = params
                    end,
                }
            end,
        })
        Setup.reset_camera("Red")
        assert.is_not_nil(looked_at)
        assert.are.equal(Config.CAMERA.pitch, looked_at.pitch)
        assert.are.equal(Config.CAMERA.yaw_player1, looked_at.yaw)
    end)
end)

describe("Deployment zone callbacks", function()
    before_each(function()
        State.init()
        _G.getObjectFromGUID = function()
            return {
                getRotation = function()
                    return { x = 0, y = 0, z = 0 }
                end,
                clearButtons = function() end,
                setRotationSmooth = function() end,
                getObjects = function()
                    return {}
                end,
            }
        end
    end)

    -- These assert the ZONE ID that reaches Setup.choose_deployment_zone; the
    -- storage shape is a per-player table now (see the choose_deployment_zone
    -- tests above), so read the clicker's own slot rather than the field.
    it("onChooseDeploymentZone_1 passes zone 1", function()
        onChooseDeploymentZone_1(nil, "Blue")
        assert.are.equal(1, State.deployment_zone.player2)
    end)

    it("onChooseDeploymentZone_3 passes zone 3", function()
        onChooseDeploymentZone_3(nil, "Red")
        assert.are.equal(3, State.deployment_zone.player1)
    end)

    -- Two colour -> player_key maps used to disagree:
    -- _route_deployment_zone_click read not-Red as player2, while
    -- Setup.choose_deployment_zone read not-Blue as player1. So one White
    -- (spectator / GM / unseated host) click ROUTED as player2 and RECORDED as
    -- player1. Only Red and Blue are seats in the standard 2-player setup;
    -- anything else is rejected rather than folded into whichever player the
    -- particular call site happened to prefer.
    it("does not record a zone for a colour that is not a player seat", function()
        onChooseDeploymentZone_1(nil, "White")
        assert.is_nil(State.deployment_zone, "a spectator click must not deal out both deployment zones")
    end)

    it("does not let a non-seat colour answer a pending deployment_zone_choice", function()
        local resolved = nil
        State.set_pending_decision({
            type = "deployment_zone_choice",
            player_key = "player2",
            context = {},
            callback = function(choice)
                resolved = choice
            end,
        })

        onChooseDeploymentZone_1(nil, "White")

        assert.is_nil(resolved, "White answered the decision that belongs to Blue's seat")
        assert.is_not_nil(State.pending_decision, "the seat's own prompt must still be there to click")
        assert.are.equal("deployment_zone_choice", State.pending_decision.type)
    end)

    it("still lets the seat that owns the decision answer it", function()
        local resolved = nil
        State.set_pending_decision({
            type = "deployment_zone_choice",
            player_key = "player2",
            context = {},
            callback = function(choice)
                resolved = choice
            end,
        })

        onChooseDeploymentZone_1(nil, "Blue")

        assert.are.equal(1, resolved)
    end)
end)

-- =========================================================
-- Production bug fix: legacy card effects were never registered in a
-- real game. setup.lua assigns State.players[pk].legacy_card mid-session
-- when the legacy card is found in the seeker deck box, but nothing
-- called EffectRegistry.register_legacy at that site — the effect only
-- became live after a save/load round-trip through rehydrate_after_load.
-- This spec drives Setup.unpack_deck_box's legacy-card extraction path
-- directly and asserts the granted effect (Undying Will -> Persist) is
-- live immediately, with no reload in between.
-- =========================================================
describe("Setup.unpack_deck_box — legacy registration (production bug fix)", function()
    local original_getObjectFromGUID

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        original_getObjectFromGUID = _G.getObjectFromGUID
        _G.CARD_DB = _G.CARD_DB or {}
        CARD_ID_MAP[900001] = "Test Legacy Card XYZ"
        CARD_DB["Test Legacy Card XYZ"] = {
            card_type = "legacy",
            echo_cost = 0,
            skills = { { name = "Undying Will", level = 1 } },
        }
        -- `Fallen` is a SUBTYPE, never a faction (G5) — this fixture used to
        -- read `faction = "Fallen"` with no `subtypes`, a shape no real card
        -- has, and Undying Will's old substring gate matched it by accident.
        CARD_DB["Fallen Fighter"] = {
            card_type = "unit",
            rank = "basic",
            faction = "Legion of the Fallen",
            subtypes = { "Fallen" },
            skills = {},
        }
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        CARD_ID_MAP[900001] = nil
        CARD_DB["Test Legacy Card XYZ"] = nil
        CARD_DB["Fallen Fighter"] = nil
    end)

    it("registers the legacy's effect at setup time, without waiting for a reload", function()
        -- Pre-existing Fallen ally: Undying Will's retroactive grant fires
        -- at registration time, so seeing it get Persist proves the
        -- handler ran DURING unpack_deck_box, not on some later reload.
        State.add_test_unit({
            unit_id = "fallen1",
            card_name = "Fallen Fighter",
            owner = "player1",
            skills = {},
        })

        local deck_obj = {
            getData = function()
                return {
                    ContainedObjects = {
                        { CardID = 900001, GUID = "legacycard_g" },
                    },
                }
            end,
            takeObject = function(opts)
                local card_obj = {
                    getGUID = function()
                        return "legacycard_out_g"
                    end,
                }
                if opts.callback_function then
                    opts.callback_function(card_obj)
                end
                return card_obj
            end,
            shuffle = function() end,
        }

        local bag = {
            getObjects = function()
                return { { name = "Deck", guid = "deckguid" } }
            end,
            takeObject = function(opts)
                if opts.callback_function then
                    opts.callback_function(deck_obj)
                end
                return deck_obj
            end,
            destruct = function() end,
        }

        local source = {
            clone = function(_opts)
                return bag
            end,
        }

        _G.getObjectFromGUID = function(_guid)
            return source
        end

        local completed = false
        Setup.unpack_deck_box("sourceguid", "Red", function()
            completed = true
        end)

        assert.is_true(completed)
        assert.are.equal("Test Legacy Card XYZ", State.players.player1.legacy_card)

        -- The bug: without the setup-time register_legacy call, this is
        -- false until a save/load round-trip runs rehydrate_after_load.
        assert.is_truthy(EffectRegistry.has_skill("fallen1", "Persist"))
    end)

    it(
        "still reaches finalize_item()/on_complete when register_legacy throws"
            .. " (review finding #3: setup must not hang with no Start-the-Game prompt)",
        function()
            -- The setup-site register_legacy call sits inside the deck
            -- takeObject callback, on the path that must reach
            -- finalize_item() -> on_complete -> confirm_seeker_selection's
            -- pending_unpacks decrement -> _maybe_show_setup_ready. If it
            -- throws unguarded, the whole callback aborts right there and
            -- setup hangs with no "Start the Game" prompt. The sibling
            -- Placement.capture_terrain_tray call is pcall-wrapped for the
            -- same reason; register_legacy must be too.
            local original_register_legacy = EffectRegistry.register_legacy
            EffectRegistry.register_legacy = function()
                error("boom: simulated register_legacy failure")
            end

            local deck_obj = {
                getData = function()
                    return {
                        ContainedObjects = {
                            { CardID = 900001, GUID = "legacycard_g" },
                        },
                    }
                end,
                takeObject = function(opts)
                    local card_obj = {
                        getGUID = function()
                            return "legacycard_out_g"
                        end,
                    }
                    if opts.callback_function then
                        opts.callback_function(card_obj)
                    end
                    return card_obj
                end,
                shuffle = function() end,
            }

            local bag = {
                getObjects = function()
                    return { { name = "Deck", guid = "deckguid" } }
                end,
                takeObject = function(opts)
                    if opts.callback_function then
                        opts.callback_function(deck_obj)
                    end
                    return deck_obj
                end,
                destruct = function() end,
            }

            local source = {
                clone = function(_opts)
                    return bag
                end,
            }

            _G.getObjectFromGUID = function(_guid)
                return source
            end

            -- Restore the throwing stub BEFORE asserting. busted shares one Lua
            -- state across spec files, so an assertion failure here used to skip
            -- the restore at the end of the block and leak a permanently-throwing
            -- register_legacy into every later file — burying the one real
            -- failure under unrelated cascading errors.
            local completed = false
            local ok_run, err_run = pcall(function()
                Setup.unpack_deck_box("sourceguid", "Red", function()
                    completed = true
                end)
            end)
            EffectRegistry.register_legacy = original_register_legacy

            assert.is_true(ok_run, "unpack_deck_box must not raise when register_legacy throws: " .. tostring(err_run))
            assert.is_true(completed, "finalize_item()/on_complete must still fire even when register_legacy throws")
        end
    )
end)

-- =========================================================
-- Setup.commit_start_game -- the guarded-terminal rule.
--
-- commit_start_game runs from the setup_ready decision callback, which
-- State.resolve_decision pcalls (state.lua:628-634) AFTER it has already
-- nil'd State.pending_decision (state.lua:572). So a bare throw anywhere in
-- this function printed one red "[decision callback failed]" line and left
-- the seat with NOTHING clickable: no bid zones, no mulligan, no way to
-- retry. The game was bricked in setup until a full reload.
--
-- The two steps take OPPOSITE decisions, on purpose:
--   * the deck scan aborts and re-raises the prompt (a partial scan that
--     reaches Phases.start_game bakes a logical/physical deck divergence in
--     permanently -- see the Setup.populate_decks_from_table doc block);
--   * spawn_bid_zones warns and continues (onLoad re-spawns the zones, and
--     its failure must not block the phase machine).
-- =========================================================
describe("Setup.commit_start_game — guarded scan", function()
    local make = _tts_mock.make_object
    local original_getAllObjects
    local original_bridge
    local original_start_game
    local started

    ---Build a Deck object holding `count` distinct cards in `player_key`'s zone.
    ---@param guid string
    ---@param z number Table z (< -5 = player1, > 5 = player2)
    ---@param count integer
    ---@return table
    local function make_deck(guid, z, count)
        local contained = {}
        for i = 1, count do
            table.insert(contained, { CardID = 970000 + i, GUID = guid .. i, Nickname = "Guarded Card " .. i })
        end
        return make({
            type = "Deck",
            guid = guid,
            getGUID = function()
                return guid
            end,
            getPosition = function()
                return { x = 0, y = 1, z = z }
            end,
            _contained_objects = contained,
        })
    end

    ---An object whose very first accessor throws, standing in for the stale /
    ---destroyed userdata a getAllObjects() snapshot can hand back (a CLR NRE
    ---in live TTS).
    local function make_stale_object()
        return {
            getGUID = function()
                error("boom: simulated stale userdata in getAllObjects snapshot")
            end,
        }
    end

    before_each(function()
        State.init()
        Events.reset()
        original_getAllObjects = _G.getAllObjects
        original_bridge = _G.Bridge
        original_start_game = Phases.start_game
        started = 0
        Phases.start_game = function()
            started = started + 1
        end
        _G.Bridge = {
            spawn_bid_zones = function() end,
            set_deck_object = function() end,
        }
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
        _G.Bridge = original_bridge
        Phases.start_game = original_start_game
        State.pending_decision = nil
    end)

    it("does not start the game and re-raises a clickable setup_ready prompt when the deck scan throws", function()
        _G.getAllObjects = function()
            return { make_deck("guardred1", -13, 3), make_stale_object() }
        end

        local ok, err = pcall(Setup.commit_start_game)

        assert.is_true(ok, "commit_start_game must not raise when the deck scan throws: " .. tostring(err))
        assert.equals(0, started, "a partial deck scan must NOT be carried into Phases.start_game")
        assert.is_not_nil(
            State.pending_decision,
            "the setup_ready prompt must be re-raised — the seat has nothing "
                .. "clickable otherwise (resolve_decision already cleared the slot)"
        )
        assert.equals("setup_ready", State.pending_decision.type)
        assert.equals("player1", State.pending_decision.player_key)
        assert.is_function(State.pending_decision.callback)
    end)

    it("does not double the logical deck when the re-raised prompt is clicked and the retry succeeds", function()
        -- The whole point of the precondition: populate_decks_from_table only
        -- table.inserts, so without a reset the retry appends a second copy of
        -- every card the aborted scan already recorded.
        local scans = 0
        _G.getAllObjects = function()
            scans = scans + 1
            if scans == 1 then
                return { make_deck("guardred2", -13, 3), make_stale_object() }
            end
            return { make_deck("guardred2", -13, 3), make_deck("guardblue2", 13, 2) }
        end

        Setup.commit_start_game()
        assert.is_not_nil(State.pending_decision, "expected the re-raised setup_ready prompt to retry through")

        -- The player clicks "Start the Game" again; the stale object is gone.
        State.pending_decision.callback()

        assert.equals(2, scans)
        assert.equals(3, #State.players.player1.deck, "retry must replace the partial scan, not append to it")
        assert.equals(2, #State.players.player2.deck)
        assert.equals(1, started, "the successful retry must start the game")
    end)

    it("still starts the game when Bridge.spawn_bid_zones throws", function()
        _G.getAllObjects = function()
            return { make_deck("guardred3", -13, 2), make_deck("guardblue3", 13, 2) }
        end
        _G.Bridge.spawn_bid_zones = function()
            error("boom: simulated spawn_bid_zones failure")
        end

        local ok, err = pcall(Setup.commit_start_game)

        assert.is_true(ok, "commit_start_game must not raise when spawn_bid_zones throws: " .. tostring(err))
        assert.equals(1, started, "bid-zone spawn is cosmetic (onLoad re-spawns it) — it must not block start_game")
        assert.is_nil(State.pending_decision, "a bid-zone fault must not abort setup or re-raise the prompt")
    end)
end)

-- =========================================================
-- Setup.commit_start_game -- hot-seat detection at game start.
--
-- main.lua's onLoad recompute runs at LOAD time, which is exactly when the
-- seat map is least informative: the host normally loads the mod alone and
-- the second human joins afterwards. Game start is the first moment both
-- players are certainly present, and the last one before the per-seat
-- prompt layer starts mattering.
-- =========================================================
describe("Setup.commit_start_game — hot-seat detection at game start", function()
    local make = _tts_mock.make_object
    local original_getAllObjects, original_start_game, original_spawn_bid_zones, original_set_deck_object
    local original_Player
    local seated
    local started

    local function make_deck(guid, z, count)
        local contained = {}
        for i = 1, count do
            table.insert(contained, { CardID = 980000 + i, GUID = guid .. i, Nickname = "Seat Card " .. i })
        end
        return make({
            type = "Deck",
            guid = guid,
            getGUID = function()
                return guid
            end,
            getPosition = function()
                return { x = 0, y = 1, z = z }
            end,
            _contained_objects = contained,
        })
    end

    before_each(function()
        State.init()
        Events.reset()
        started = 0
        original_getAllObjects = _G.getAllObjects
        original_start_game = Phases.start_game
        -- Stub only the two physical side effects; Bridge.refresh_hot_seat
        -- itself stays REAL -- it is the thing under test.
        original_spawn_bid_zones = Bridge.spawn_bid_zones
        original_set_deck_object = Bridge.set_deck_object
        Bridge.spawn_bid_zones = function() end
        Bridge.set_deck_object = function() end
        Phases.start_game = function()
            started = started + 1
        end
        _G.getAllObjects = function()
            return { make_deck("seatred", -13, 2), make_deck("seatblue", 13, 2) }
        end

        seated = { Red = false, Blue = false }
        original_Player = _G.Player
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return { color = color, seated = seated[color] == true }
            end,
        })
    end)

    after_each(function()
        _G.getAllObjects = original_getAllObjects
        _G.Player = original_Player
        Phases.start_game = original_start_game
        Bridge.spawn_bid_zones = original_spawn_bid_zones
        Bridge.set_deck_object = original_set_deck_object
        State.pending_decision = nil
    end)

    it("two humans who joined AFTER load are detected when the game starts", function()
        -- State.init()'s pre-detection default is what the load-path
        -- recompute would have left behind for a host sitting alone.
        assert.is_true(State.hot_seat, "precondition: hot seat is the pre-detection default")
        seated.Red = true
        seated.Blue = true

        Setup.commit_start_game()

        assert.equals(1, started, "precondition: the game must actually have started")
        assert.is_false(State.hot_seat, "both seats occupied at game start must turn the per-seat layer on")
    end)

    it("solo start leaves hot seat ON", function()
        Setup.commit_start_game()

        assert.equals(1, started)
        assert.is_true(State.hot_seat)
    end)

    it("one seat occupied at game start leaves hot seat ON", function()
        seated.Blue = true

        Setup.commit_start_game()

        assert.is_true(State.hot_seat)
    end)

    it("recomputes BEFORE the phase machine hands out its first prompt", function()
        -- Ordering matters: Phases.start_game raises the mulligan/bid
        -- prompts, and ui.lua paints their per-seat visibility from
        -- State.hot_seat at paint time. A recompute placed after
        -- start_game() would leave the very first prompts of the game
        -- painted under the wrong mode.
        seated.Red = true
        seated.Blue = true
        local hot_seat_when_started = nil
        Phases.start_game = function()
            started = started + 1
            hot_seat_when_started = State.hot_seat
        end

        Setup.commit_start_game()

        assert.equals(1, started)
        assert.is_false(hot_seat_when_started, "start_game ran before the seat map had been consulted")
    end)

    it("an unreadable seat map does not abort the game start", function()
        _G.Player = setmetatable({}, {
            __index = function()
                error("boom: simulated CLR NRE reading a stale seat reference")
            end,
        })

        local ok, err = pcall(Setup.commit_start_game)

        assert.is_true(ok, "hot-seat detection must never block start_game: " .. tostring(err))
        assert.equals(1, started)
        assert.is_true(State.hot_seat)
    end)
end)

-- =========================================================
-- S25 Stage B (D1 reorder): Setup.choose_deployment_zone must refuse to
-- mirror a board that already has placements on it.
--
-- The legacy standalone handler rotates the battlefield 180 degrees for zones
-- 3/4 and mirrors EVERY terrain tile and husk through the origin
-- (setPositionSmooth{-x, y, -z}). Today it runs before anything is placed, so
-- it is harmless. Under the D1 order terrain and husks are already down and
-- already validated, and their engine-side State.terrain_pieces /
-- State.husks positions are NOT mirrored with them -- so every subsequent
-- spacing, keep-out and line-of-effect check would be run against coordinates
-- that no longer describe where the physical pieces are.
--
-- Guarded rather than deleted: _route_deployment_zone_click still falls
-- through here whenever there is no pending deployment_zone_choice (a stale
-- battlefield button, the debug path, a reload that dropped
-- pending_decision), and nothing else performs the zone-3/4 battlefield
-- rotation or the terrain lock.
-- =========================================================
describe("Setup.choose_deployment_zone board-mirror guard", function()
    local terrain_obj
    local battlefield
    local mirrored
    local battlefield_rotated

    before_each(function()
        State.init()
        Events.reset()
        mirrored = {}
        battlefield_rotated = 0

        terrain_obj = {
            guid = "terrain01",
            tag = "Tile",
            type = "Tile",
            getName = function()
                return "Ruined Wall"
            end,
            getRotation = function()
                return { x = 0, y = 0, z = 0 }
            end,
            getPosition = function()
                return { x = 5, y = 1, z = 5 }
            end,
            setRotationSmooth = function() end,
            setPositionSmooth = function(pos)
                table.insert(mirrored, pos)
            end,
            setLock = function() end,
        }

        battlefield = {
            guid = Config.GUIDS.battlefield,
            getRotation = function()
                return { x = 0, y = 0, z = 0 }
            end,
            setRotationSmooth = function()
                battlefield_rotated = battlefield_rotated + 1
            end,
            createButton = function() end,
            clearButtons = function() end,
        }

        _G.getObjectFromGUID = function(guid)
            if guid == Config.GUIDS.battlefield then
                return battlefield
            end
            if guid == Config.GUIDS.main_zone then
                return {
                    getObjects = function()
                        return { terrain_obj }
                    end,
                }
            end
            return nil
        end
    end)

    it("mirrors terrain for a zone-3 pick on an EMPTY board (guard is conditional)", function()
        -- Red + zone 3 => target yaw 0, current 0... so force the rotating
        -- branch with Blue, whose base yaw is 0 and zone-3 target is 180.
        Setup.choose_deployment_zone(3, "Blue")
        assert.are.equal(1, battlefield_rotated, "empty board still rotates")
        assert.are.equal(1, #mirrored, "empty board still mirrors terrain objects")
    end)

    it("refuses to mirror when State.terrain_pieces is already populated", function()
        State.terrain_pieces = { { guid = "terrain01", position = { 5, 1, 5 } } }

        Setup.choose_deployment_zone(3, "Blue")

        assert.are.equal(0, #mirrored, "placed terrain must never be moved out from under State")
        assert.are.equal(0, battlefield_rotated, "the battlefield must not rotate under placed terrain")
    end)

    it("refuses to mirror when husks are already placed", function()
        State.husks = { { guid = "husk01", position = { 3, 1, 3 } } }

        Setup.choose_deployment_zone(3, "Blue")

        assert.are.equal(0, #mirrored)
        assert.are.equal(0, battlefield_rotated)
    end)

    it("refuses to mirror once placement has finished", function()
        State.placement = { stage = "done", turn = 1 }

        Setup.choose_deployment_zone(3, "Blue")

        assert.are.equal(0, #mirrored)
        assert.are.equal(0, battlefield_rotated)
    end)

    it("still records the zone when the mirror is refused", function()
        State.terrain_pieces = { { guid = "terrain01", position = { 5, 1, 5 } } }

        Setup.choose_deployment_zone(3, "Blue")

        assert.are.equal(3, State.deployment_zone.player2)
        assert.are.equal(2, State.deployment_zone.player1)
    end)

    it("says so loudly when it refuses", function()
        State.terrain_pieces = { { guid = "terrain01", position = { 5, 1, 5 } } }
        local said = {}
        local orig = _G.printToAll
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end

        Setup.choose_deployment_zone(3, "Blue")

        _G.printToAll = orig
        local found = false
        for _, msg in ipairs(said) do
            if msg:lower():find("rotat") or msg:lower():find("mirror") then
                found = true
            end
        end
        assert.is_true(found, "a silent refusal looks like a broken button")
    end)

    -- ...but only when a rotation was actually on the cards. `frozen` used to be
    -- computed and PRINTED before the `math.abs(current - target) > 1` test, so
    -- Blue picking zone 1 or 2 (target yaw 0, battlefield already at 0) was told
    -- the board had NOT been rotated because mirroring would corrupt every
    -- engine position -- an alarm about board corruption on half the zone
    -- choices, in a flow where nothing was ever going to move. The other tests
    -- in this block all use Blue + zone 3, a genuinely rotating case, so none of
    -- them can see it.
    it("stays quiet when no rotation was going to happen anyway", function()
        State.terrain_pieces = { { guid = "terrain01", position = { 5, 1, 5 } } }
        local said = {}
        local orig = _G.printToAll
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end

        Setup.choose_deployment_zone(1, "Blue")

        _G.printToAll = orig
        assert.are.equal(0, #mirrored, "precondition: nothing moves on a zone-1 Blue pick")
        assert.are.equal(0, battlefield_rotated, "precondition: yaw is already the target")
        for _, msg in ipairs(said) do
            assert.is_nil(
                msg:lower():find("mirror"),
                "announced a suppressed mirror that was never going to run: " .. msg
            )
        end
    end)
end)
