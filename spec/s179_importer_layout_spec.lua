-- S179: an imported deck's model tray (Setup.lay_out_imported_standees).
--
-- One idle standee per unit card of the seat's deck (duplicates included) plus
-- its seeker, each in the seat's tray with an origin GMNote: the importer
-- tile's own origin-less minis are adopted in place, the rest come from the
-- Miniature Pool (Bridge.take_standee_from_pool). Idempotent, never throws,
-- one chat line for the cards the pool has no mini of. Hooked into
-- Setup.commit_start_game for a seat whose selection is "none".

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("movement")
require("geometry")
require("engagement")
require("phases")
require("bridge")
require("ui")
require("setup")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    Setup._layout_in_flight = {}
    _tts_mock.restore()
end)

describe("S179 Setup.lay_out_imported_standees", function()
    local said, world, by_guid, pool_contents, takes

    local function place(guid, name, pos, notes)
        local rec = { pos = { pos[1], pos[2], pos[3] }, notes = notes }
        local o = _tts_mock.make_object({
            guid = guid,
            type = "Generic",
            getName = function()
                return name
            end,
            getGMNotes = function()
                return rec.notes or ""
            end,
            setGMNotes = function(n)
                rec.notes = n
            end,
            getPosition = function()
                return { x = rec.pos[1], y = rec.pos[2], z = rec.pos[3] }
            end,
        })
        o._rec = rec
        world[#world + 1] = o
        by_guid[guid] = o
        return o
    end

    -- A real pool card name per role, from CARD_DB (fixture shape matches).
    local UNIT_A, UNIT_B, SEEKER = nil, nil, nil

    before_each(function()
        State.init()
        said, world, by_guid, takes = {}, {}, {}, {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.getAllObjects = function()
            return world
        end
        Bridge._pool_pending_slots = {}
        Bridge._pool_taken = {}
        Setup._layout_in_flight = {}
        UNIT_A, UNIT_B, SEEKER = "Armored Revenant", "Citadel Crossbowman", "Sigrith Andravos"
        assert.are.equal("unit", CARD_DB[UNIT_A].card_type)
        assert.are.equal("unit", CARD_DB[UNIT_B].card_type)
        assert.are.equal("seeker", CARD_DB[SEEKER].card_type)
        pool_contents = {
            { guid = "pA1", nickname = UNIT_A .. " 1" },
            { guid = "pA2", nickname = UNIT_A .. " 2" },
            { guid = "pA3", nickname = UNIT_A .. " 3" },
            { guid = "pS1", nickname = SEEKER },
        }
        local pool = _tts_mock.make_object({
            guid = "9cd3b2",
            getObjects = function()
                return pool_contents
            end,
            takeObject = function(params)
                for i, info in ipairs(pool_contents) do
                    if info.guid == params.guid then
                        table.remove(pool_contents, i)
                        table.insert(takes, info.nickname)
                        local m = place(info.guid, info.nickname, {
                            params.position.x,
                            params.position.y,
                            params.position.z,
                        })
                        params.callback_function(m)
                        return m
                    end
                end
                return nil
            end,
        })
        _G.getObjectFromGUID = function(g)
            if g == "9cd3b2" then
                return pool
            end
            return by_guid[g]
        end
        State.players.player1.deck = { UNIT_A, UNIT_A, UNIT_B, "Answer the Call" }
        State.players.player1.seeker_card = SEEKER
        State.players.player1.color = "Red"
    end)

    local function count(list, name)
        local n = 0
        for _, v in ipairs(list) do
            if v == name then
                n = n + 1
            end
        end
        return n
    end

    it("one model per unit card (duplicates included) plus the seeker; one line for the missing card", function()
        local summary = Setup.lay_out_imported_standees("player1")
        assert.are.equal(4, summary.wanted, "2 x A, 1 x B, the seeker; the spell is not a unit")
        assert.are.equal(2, count(takes, UNIT_A .. " 1") + count(takes, UNIT_A .. " 2"))
        assert.are.equal(1, count(takes, SEEKER))
        assert.are.equal(3, #takes)
        assert.are.same({ UNIT_B }, summary.missing)
        local lines = 0
        for _, m in ipairs(said) do
            if tostring(m):find("no mini in the Miniature Pool", 1, true) then
                lines = lines + 1
                assert.truthy(tostring(m):find(UNIT_B, 1, true))
                assert.truthy(tostring(m):find("Red", 1, true))
            end
        end
        assert.are.equal(1, lines, "one chat line")
        assert.are.equal("Imported model tray", State._attention_last and State._attention_last.source, "attention")
        -- every laid-out model is in player1's tray, with an origin
        for _, o in ipairs(world) do
            assert.are.equal("player1", Bridge.standee_tray_owner(o))
        end
    end)

    it("is idempotent: a second run takes nothing and prints nothing new", function()
        Setup.lay_out_imported_standees("player1")
        local n_takes, n_said = #takes, #said
        local summary = Setup.lay_out_imported_standees("player1")
        assert.are.equal(n_takes, #takes, "no second take")
        assert.are.equal(3, summary.present)
        -- the missing card is still missing, and is said again only because the
        -- pool still has none (one line per run)
        assert.are.equal(n_said + 1, #said)
    end)

    it("a take still in flight counts: a second run in the same frames adds nothing", function()
        -- park the pool's callbacks
        local parked = {}
        local real = getObjectFromGUID("9cd3b2")
        real.takeObject = function(params)
            table.insert(parked, params)
            return {}
        end
        Setup.lay_out_imported_standees("player1")
        local first = #parked
        assert.are.equal(3, first)
        Setup.lay_out_imported_standees("player1")
        assert.are.equal(first, #parked, "nothing asked twice")
    end)

    it("adopts the importer's origin-less minis where they stand and takes only the rest", function()
        place("imp1", UNIT_A, { 20, 1, -17 })
        place("imp2", UNIT_B, { 22.5, 1, -17 })
        -- a mini on the battlefield is not the importer's: never adopted
        place("field", UNIT_A, { 5, 1, -5 })
        -- nor one on the other seat's side, by x or by z
        place("blue", UNIT_A, { -20, 1, 17 })
        place("blue_z", UNIT_A, { 20, 1, 17 })
        local summary = Setup.lay_out_imported_standees("player1")
        assert.are.equal(2, summary.adopted)
        assert.are.equal("origin:20.000,1.000,-17.000", by_guid.imp1._rec.notes)
        assert.are.equal("origin:22.500,1.000,-17.000", by_guid.imp2._rec.notes)
        assert.is_nil(by_guid.field._rec.notes)
        assert.is_nil(by_guid.blue._rec.notes)
        assert.is_nil(by_guid.blue_z._rec.notes)
        assert.are.equal(1, count(takes, UNIT_A .. " 1"), "only the second A from the pool")
        assert.are.equal(1, count(takes, SEEKER))
        assert.are.same({}, summary.missing)
    end)

    it("a model already in the seat's tray counts", function()
        place("t1", UNIT_A, { 16.5, 1.1, -17 }, "origin:16.500,1.100,-17.000")
        local summary = Setup.lay_out_imported_standees("player1")
        assert.are.equal(1, summary.present)
        assert.are.equal(1, count(takes, UNIT_A .. " 1"))
    end)

    it("a pool mini never lands within a base of an adopted importer mini", function()
        -- where the importer tile drops its first mini: OFF the tray grid
        -- (16.5 + 1.4 slots), so only the clearance keeps slots 1 and 2 free
        place("imp1", UNIT_A, { 20, 1, -17 })
        Setup.lay_out_imported_standees("player1")
        assert.are.equal(2, #takes)
        for _, o in ipairs(world) do
            if o ~= by_guid.imp1 then
                local p = o.getPosition()
                local dx, dz = p.x - 20, p.z + 17
                assert.is_true(dx * dx + dz * dz >= 4, "a take landed on the adopted mini")
            end
        end
    end)

    it("never throws", function()
        _G.getAllObjects = function()
            error("table gone")
        end
        assert.has_no.errors(function()
            Setup.lay_out_imported_standees("player1")
        end)
        Bridge.take_standee_from_pool = function()
            error("pool gone")
        end
        -- (the first run, blind to the table, took three minis: start clean)
        world = {}
        Setup._layout_in_flight = {}
        _G.getAllObjects = function()
            return world
        end
        local summary
        assert.has_no.errors(function()
            summary = Setup.lay_out_imported_standees("player1")
        end)
        assert.are.equal(3, #summary.missing)
        assert.has_no.errors(function()
            Setup.lay_out_imported_standees("nobody")
        end)
    end)

    -- Fix round P-F. Play Again in the UNCHANGED code tears the imported deck
    -- down (setup.lua _sweep_untracked_cards: Bridge._deck_guids, the deck a
    -- scan recorded; _sweep_piles: the deck / legacy / seeker slots), so a
    -- "none" seat must import again and the tile lays its minis out again (it
    -- also destructs its own previous assets, new_importer_script.lua:42-51).
    -- So an ADOPTED importer mini is destroyed with the rest of the game
    -- (_sweep_pool_standees: an origin GMNote, not pool-taken): kept.
    it("Play Again destroys an adopted importer mini, and bags a pool-taken one", function()
        local imp = place("imp1", UNIT_A, { 20, 1, -17 })
        Setup.lay_out_imported_standees("player1")
        assert.truthy(tostring(imp._rec.notes):find("origin:", 1, true), "adopted")
        local destroyed, bagged = {}, {}
        _G.destroyObject = function(o)
            destroyed[o.getGUID()] = true
        end
        getObjectFromGUID("9cd3b2").putObject = function(o)
            bagged[o.getGUID()] = true
        end
        Setup.teardown_previous_game()
        assert.is_true(destroyed.imp1 == true, "the adopted mini goes with the imported deck")
        assert.is_true(bagged.pS1 == true, "the pool's own mini goes back in the pool")
        assert.is_nil(destroyed.pS1)
    end)

    describe("the hook", function()
        local laid
        before_each(function()
            laid = {}
            Setup.populate_decks_from_table = function() end
            Bridge.spawn_bid_zones = function() end
            Bridge.refresh_hot_seat = function() end
            Phases.start_game = function() end
            Setup.lay_out_imported_standees = function(pk)
                table.insert(laid, pk)
            end
        end)

        it("Setup.commit_start_game lays out a 'none' seat only", function()
            Setup.select_seeker("red", "none")
            Setup.select_seeker("blue", "sigrith")
            Setup.commit_start_game()
            assert.are.same({ "player1" }, laid)
        end)

        it("both seats when both imported; neither for two precons", function()
            Setup.select_seeker("red", "none")
            Setup.select_seeker("blue", "none")
            Setup.commit_start_game()
            assert.are.same({ "player1", "player2" }, laid)
            laid = {}
            Setup.select_seeker("red", "auric")
            Setup.select_seeker("blue", "sigrith")
            Setup.commit_start_game()
            assert.are.same({}, laid)
        end)

        it("a layout that throws never blocks the game start", function()
            local started = false
            Phases.start_game = function()
                started = true
            end
            Setup.lay_out_imported_standees = function()
                error("boom")
            end
            Setup.select_seeker("red", "none")
            Setup.commit_start_game()
            assert.is_true(started)
        end)
    end)
end)
