require("config")
require("cards")
require("state")
require("events")
require("bidding")
require("movement")
require("geometry")
-- The corner keep-out geometry (arc points, inward quadrant) lives in
-- bridge.lua and is shared with the per-player assigned-zone arcs, so the
-- hatch specs below have to run against the REAL Bridge -- a stub would hand
-- them their own geometry and stop measuring the thing both layers depend on.
-- bridge.lua loads before placement.lua in lua/_build_order.txt too.
require("bridge")
require("terrain")
require("placement")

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

describe("Placement", function()
    before_each(function()
        State.init()
        Events.reset()
        Terrain.reset()
        Placement.reset()
    end)

    describe("start()", function()
        it("sets stage to terrain_size_large with turn = the initiative holder", function()
            -- S66 (G8): the `initiative_player` alias is gone; State.initiative
            -- is the one field (the G13 write fence covers lua/, not specs)
            State.initiative = "player2"
            Placement.start()
            assert.are.equal("terrain_size_large", State.placement.stage)
            assert.are.equal(2, State.placement.turn)
        end)

        it("starts player 1 first when initiative is player1", function()
            State.initiative = "player1" -- S66 (G8): the alias is gone
            Placement.start()
            assert.are.equal(1, State.placement.turn)
        end)
    end)

    describe("complete()", function()
        it("fires on_placement_complete and sets stage=done", function()
            local fired = false
            Events.on("on_placement_complete", function()
                fired = true
            end, { source_id = "test" })
            Placement.complete()
            assert.is_true(fired)
            assert.are.equal("done", State.placement.stage)
        end)

        it("destructs unplaced tray pieces and the terrain bags", function()
            local destructed = {}
            local function mk(guid)
                return {
                    getGUID = function()
                        return guid
                    end,
                    destruct = function()
                        destructed[guid] = true
                    end,
                    getName = function()
                        return "Terrain"
                    end,
                    getPosition = function()
                        return { x = 0, y = 0, z = 0 }
                    end,
                    tag = "Bag",
                    type = "Bag",
                }
            end
            local saved_get = _G.getObjectFromGUID
            local saved_all = _G.getAllObjects
            local objs = {}
            for _, g in ipairs({ "tray_p1_1", "tray_p1_2", "tray_p2_1", "bag_p1", "bag_p2" }) do
                objs[g] = mk(g)
            end
            _G.getObjectFromGUID = function(g)
                return objs[g]
            end
            -- discover_terrain_bags scans getAllObjects for name="Terrain" tag="Bag".
            objs["bag_p1"].getPosition = function()
                return { x = 11, y = 0, z = -19 }
            end
            objs["bag_p2"].getPosition = function()
                return { x = -11, y = 0, z = 19 }
            end
            _G.getAllObjects = function()
                return { objs["bag_p1"], objs["bag_p2"] }
            end

            -- Two tray pieces for p1, one placed + one unplaced; one tray
            -- piece for p2, unplaced.
            State.terrain_trays.player1 = {
                terrain_1 = { guid = "tray_p1_1", tray_pos = { 0, 0, 0 }, size = "small" },
                terrain_2 = { guid = "tray_p1_2", tray_pos = { 0, 0, 0 }, size = "small" },
            }
            State.terrain_trays.player2 = {
                terrain_1 = { guid = "tray_p2_1", tray_pos = { 0, 0, 0 }, size = "small" },
            }
            -- tray_p1_1 was placed; tray_p1_2 and tray_p2_1 were not.
            State.terrain_pieces = { { guid = "tray_p1_1" } }

            Placement.complete()

            _G.getObjectFromGUID = saved_get
            _G.getAllObjects = saved_all

            assert.is_nil(destructed["tray_p1_1"]) -- placed, kept
            assert.is_true(destructed["tray_p1_2"]) -- unplaced, destructed
            assert.is_true(destructed["tray_p2_1"]) -- unplaced, destructed
            assert.is_true(destructed["bag_p1"]) -- empty bag, destructed
            assert.is_true(destructed["bag_p2"]) -- empty bag, destructed
        end)
    end)

    describe("discover_terrain_bags()", function()
        local function mk_bag(name, z, import_tag)
            return {
                tag = "Bag",
                type = "Bag",
                getName = function()
                    return name
                end,
                getPosition = function()
                    return { x = 0, y = 0, z = z }
                end,
                hasTag = function(t)
                    return t == import_tag
                end,
            }
        end

        it("maps vanilla Terrain bags to players by z sign", function()
            local a, b = mk_bag("Terrain", -19), mk_bag("Terrain", 19)
            local saved = _G.getAllObjects
            _G.getAllObjects = function()
                return { b, a }
            end
            local p1, p2 = Placement.discover_terrain_bags()
            _G.getAllObjects = saved
            assert.are.equal(a, p1)
            assert.are.equal(b, p2)
        end)

        it("finds imported bags by their Red/Blue Terrain tags regardless of name", function()
            -- The v14.2.2 New Importer clones a bag named after the terrain
            -- card ("Ancient Ruins", not "Terrain") and stamps a color tag.
            local red = mk_bag("Ancient Ruins", -19.5, "Red Terrain")
            local blue = mk_bag("Ancient Ruins", 19.5, "Blue Terrain")
            local saved = _G.getAllObjects
            _G.getAllObjects = function()
                return { blue, red }
            end
            local p1, p2 = Placement.discover_terrain_bags()
            _G.getAllObjects = saved
            assert.are.equal(red, p1)
            assert.are.equal(blue, p2)
        end)

        it("color tag outranks z position for imported bags", function()
            -- A dragged import bag may sit on the wrong half of the table;
            -- the tag is authoritative, z only classifies untagged bags.
            local red = mk_bag("Ancient Ruins", 5, "Red Terrain")
            local blue = mk_bag("Terrain", 19)
            local saved = _G.getAllObjects
            _G.getAllObjects = function()
                return { red, blue }
            end
            local p1, p2 = Placement.discover_terrain_bags()
            _G.getAllObjects = saved
            assert.are.equal(red, p1)
            assert.are.equal(blue, p2)
        end)
    end)

    describe("_advance_turn()", function()
        it("alternates within a stage", function()
            State.initiative = "player1" -- S66 (G8): the alias is gone
            Placement.start()
            assert.are.equal(1, State.placement.turn)
            Placement._advance_turn()
            assert.are.equal(2, State.placement.turn)
            Placement._advance_turn()
            assert.are.equal("terrain_size_medium", State.placement.stage)
        end)

        it("after husks stage, calls complete()", function()
            local done = false
            Events.on("on_placement_complete", function()
                done = true
            end, { source_id = "test" })
            State.placement.stage = "husks"
            State.placement._stage_placements = 0
            for _ = 1, 4 do
                Placement._advance_turn()
            end
            assert.is_true(done)
        end)

        it("transition into husks: second-terrain-placer goes first", function()
            State.initiative = "player1" -- S66 (G8): the alias is gone
            Placement.start()
            for _ = 1, 8 do
                Placement._advance_turn()
            end
            assert.are.equal("husks", State.placement.stage)
            assert.are.equal(2, State.placement.turn)
        end)
    end)

    describe("compute_terrain_tray_slots", function()
        it("returns 4 slot positions on the player's outer edge", function()
            local slots = Placement.compute_terrain_tray_slots("player1")
            assert.is_not_nil(slots.large)
            assert.is_not_nil(slots.medium)
            assert.is_not_nil(slots.small_1)
            assert.is_not_nil(slots.small_2)
            -- Player 1 strip on the south edge (z = battlefield_min_z - 4 = -19)
            assert.is_true(math.abs(slots.large[3] - -19) < 0.5)
        end)

        it("player2 mirrors to the opposite edge", function()
            local slots = Placement.compute_terrain_tray_slots("player2")
            assert.is_true(math.abs(slots.large[3] - 19) < 0.5)
        end)

        it("returns N indexed slots when count is non-default", function()
            local slots = Placement.compute_terrain_tray_slots("player1", 5)
            assert.is_not_nil(slots.terrain_1)
            assert.is_not_nil(slots.terrain_5)
            -- 5 slots span the battlefield width with a 2" gutter on each side
            assert.is_true(math.abs(slots.terrain_1[1] - -13) < 0.5)
            assert.is_true(math.abs(slots.terrain_5[1] - 13) < 0.5)
        end)

        it("with bag_x>0, all slots sit on the negative-x half", function()
            local slots = Placement.compute_terrain_tray_slots("player1", 5, 11)
            for _, key in ipairs({ "terrain_1", "terrain_2", "terrain_3", "terrain_4", "terrain_5" }) do
                assert.is_true(slots[key][1] < 0, "slot " .. key .. " should be negative-x")
            end
        end)

        it("with bag_x<0, all slots sit on the positive-x half", function()
            local slots = Placement.compute_terrain_tray_slots("player2", 5, -11)
            for _, key in ipairs({ "terrain_1", "terrain_2", "terrain_3", "terrain_4", "terrain_5" }) do
                assert.is_true(slots[key][1] > 0, "slot " .. key .. " should be positive-x")
            end
        end)
    end)

    describe("set_terrain_count", function()
        it("caps STAGES at PIECES_PER_PLAYER (4) even when bag has more", function()
            Placement.set_terrain_count(7)
            -- STAGES should be terrain_1..terrain_4, husks, done = 6 entries
            assert.are.equal(6, #Placement.STAGES)
            assert.are.equal("terrain_1", Placement.STAGES[1])
            assert.are.equal("terrain_4", Placement.STAGES[4])
            assert.are.equal("husks", Placement.STAGES[5])
            assert.are.equal(4, Placement._terrain_count)
        end)

        it("uses bag count when below the cap", function()
            Placement.set_terrain_count(3)
            assert.are.equal(5, #Placement.STAGES) -- 3 terrain + husks + done
            assert.are.equal("terrain_3", Placement.STAGES[3])
            assert.are.equal(3, Placement._terrain_count)
        end)

        -- S24 Stage 4. set_terrain_count REBINDS Placement.STAGES and
        -- _terrain_count as module state, and Placement.reset() used to leave
        -- both pointing at the previous game's list while seeding
        -- State.placement.stage FROM it -- so "reset to defaults" silently kept
        -- the old terrain count.
        --
        -- Not merely a test artifact: Placement.activate() calls reset() but
        -- only re-derives the count `if count > 0`, so a second game whose
        -- terrain trays read empty at that moment inherits the first game's
        -- STAGES; ui.lua's `_terrain_count or 4` fallback is shadowed the same
        -- way, and setup.lua calls reset() with no set_terrain_count() after it.
        it("reset() restores the default stage list and clears the count", function()
            Placement.set_terrain_count(3)
            assert.are.equal("terrain_1", Placement.STAGES[1], "precondition: the count is applied")

            Placement.reset()

            assert.are.equal(6, #Placement.STAGES, "a second game must not inherit a 3-piece list")
            assert.are.equal("terrain_size_large", Placement.STAGES[1])
            assert.is_nil(Placement._terrain_count, "a stale count shadows ui.lua's `or 4` fallback")
            assert.are.equal(
                "terrain_size_large",
                State.placement.stage,
                "the fresh state must be seeded from the DEFAULT list, not the polluted one"
            )
        end)
    end)

    describe("capture_terrain_tray", function()
        it("takes objects from the bag in size order, locks them, records tray entries", function()
            local taken_count = 0
            local locks = {}
            local function mk(name)
                local guid = name .. "_g"
                return {
                    getGUID = function()
                        return guid
                    end,
                    getName = function()
                        return name
                    end,
                    setLock = function(v)
                        locks[guid] = v
                    end,
                    setPositionSmooth = function() end,
                    getPosition = function()
                        return { 0, 0, 0 }
                    end,
                    getRotation = function()
                        return { 0, 0, 0 }
                    end,
                }
            end
            local bag = {
                getGUID = function()
                    return "bag1"
                end,
                takeObject = function(opts)
                    taken_count = taken_count + 1
                    local sizes = { "large", "medium", "small1", "small2" }
                    local o = mk(sizes[taken_count])
                    if opts.callback_function then
                        opts.callback_function(o)
                    end
                    return o
                end,
                destruct = function() end,
            }
            Placement.capture_terrain_tray(bag, "player1")
            assert.are.equal(4, taken_count)
            assert.is_not_nil(State.terrain_trays.player1.large)
            assert.are.equal("large_g", State.terrain_trays.player1.large.guid)
            -- Tray pieces are explicitly UNlocked (lock-on-confirm semantics).
            assert.is_false(locks["large_g"])
        end)
    end)

    describe("validate_terrain_placement", function()
        local function unit_square_at(cx, cz)
            return Geometry.make_footprint({
                { { cx - 1, cz - 1 }, { cx + 1, cz - 1 }, { cx + 1, cz + 1 }, { cx - 1, cz + 1 } },
            }, { cx, cz }, 0)
        end

        it("rejects pieces outside battlefield", function()
            local fp = unit_square_at(20, 0)
            local ok, reason = Placement.validate_terrain_placement(fp)
            assert.is_false(ok)
            assert.matches("battlefield", reason)
        end)

        it("rejects pieces overlapping a deployment zone", function()
            -- Deployment corner is at (15, 15) with radius 6. A 2x2 square at
            -- (13, 13) sits fully on the battlefield (vertices ≤ 14) but the
            -- nearest vertex (14, 14) is sqrt(2) ≈ 1.4" from the corner, well
            -- inside the zone radius. (Deliberately deep inside: the fixture
            -- that measures the zone's REACH is in the DEPZONEARC block above.)
            local fp = unit_square_at(13, 13)
            local ok, reason = Placement.validate_terrain_placement(fp)
            assert.is_false(ok)
            assert.matches("deployment", reason)
        end)

        it("rejects pieces within 3 inches of placed terrain", function()
            local existing = unit_square_at(0, 0)
            Terrain.register_terrain({ guid = "old", footprint = existing, position = { 0, 0, 0 } })
            local fp = unit_square_at(2.5, 0)
            local ok, reason = Placement.validate_terrain_placement(fp)
            assert.is_false(ok)
            assert.matches("3", reason)
        end)

        it("accepts a piece with all constraints satisfied", function()
            local fp = unit_square_at(0, 0)
            local ok, reason = Placement.validate_terrain_placement(fp)
            assert.is_true(ok)
            assert.is_nil(reason)
        end)
    end)

    -- =========================================================
    -- DEPZONEARC -- terrain and husk keep-outs are struck from the SAME 6"
    -- quarter-circle as the deployment zone, anchored on the battlefield tile's
    -- corner (see the matching block in spec/movement_spec.lua for the
    -- measurement). Both fixtures below sit on the corner->centre diagonal at a
    -- distance where the two candidate anchors DISAGREE -- an anchor 0.7"
    -- diagonally outside the tile sits 0.99" further back along that diagonal,
    -- so a piece 5.5" from the tile corner reads as 6.49" from it and slips
    -- through a 6" keep-out.
    -- =========================================================
    describe("deployment keep-out reach [DEPZONEARC]", function()
        local B = Config.BATTLEFIELD_BOUNDS
        local R = Config.DEPLOYMENT_ZONE_RADIUS

        ---A point `d` inches from zone 1's corner of the tile, on the
        ---corner->centre diagonal. Derived from BATTLEFIELD_BOUNDS, so the
        ---fixture does not move with the anchor under test.
        local function inward(d)
            local step = d / math.sqrt(2)
            return { B.max_x - step, B.max_z - step }
        end

        ---2x2 square whose corner-most vertex is exactly `v`.
        local function square_touching(v)
            local cx, cz = v[1] - 1, v[2] - 1
            return Geometry.make_footprint({
                { { cx - 1, cz - 1 }, { cx + 1, cz - 1 }, { cx + 1, cz + 1 }, { cx - 1, cz + 1 } },
            }, { cx, cz }, 0)
        end

        it("keeps terrain out to the full radius from the tile corner", function()
            local ok, reason = Placement.validate_terrain_placement(square_touching(inward(R - 0.5)))
            assert.is_false(ok, 'terrain 5.5" from the tile corner is inside the 6" deployment zone')
            assert.matches("deployment", reason)
        end)

        it("admits terrain just past the arc", function()
            local ok, reason = Placement.validate_terrain_placement(square_touching(inward(R + 0.3)))
            assert.is_true(ok, 'terrain 6.3" from the tile corner is clear of the zone')
            assert.is_nil(reason)
        end)

        it("keeps a husk out to the radius plus its base", function()
            local v = inward(R + Placement.HUSK_BASE_RADIUS - 0.1)
            local ok, reason = Placement.validate_husk_placement({ v[1], 1, v[2] })
            assert.is_false(ok, "a husk whose rim crosses the arc overlaps the deployment zone")
            assert.are.equal("overlaps deployment zone", reason)
        end)

        it("admits a husk whose rim clears the arc", function()
            local v = inward(R + Placement.HUSK_BASE_RADIUS + 0.1)
            local ok, reason = Placement.validate_husk_placement({ v[1], 1, v[2] })
            assert.is_true(ok)
            assert.is_nil(reason)
        end)
    end)

    describe("validate_husk_placement", function()
        it("rejects positions inside deployment zones", function()
            -- Dropped straight onto the corner. This is the fixture that pins
            -- validate_husk_placement's check ORDER: a husk centred on the
            -- corner breaks two rules at once (it is in the zone, and its base
            -- overhangs the board edge), and the deployment message is the more
            -- useful of the two, so the zone loop must run before the bounds
            -- check. Was {15.7, 1, 15.7} -- a point 0.99" off the mat entirely.
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local ok, reason = Placement.validate_husk_placement({ corner[1], 1, corner[3] })
            assert.is_false(ok)
            assert.are.equal("overlaps deployment zone", reason)
        end)

        it("rejects positions inside a tall region", function()
            local poly = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }
            local fp = Geometry.make_footprint({ poly }, { 0, 0 }, 0)
            Terrain.register_terrain({
                guid = "wall",
                footprint = fp,
                position = { 0, 0, 0 },
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
            local ok, reason = Placement.validate_husk_placement({ 0, 1, 0 })
            assert.is_false(ok)
            assert.matches("obstacle", reason)
        end)

        it("rejects positions less than 10 inches from placed husks", function()
            State.husks["h1"] = { position = { 0, 1, 0 }, relic_name = "x" }
            local ok, reason = Placement.validate_husk_placement({ 5, 1, 0 })
            assert.is_false(ok)
            assert.matches("10", reason)
        end)

        it("accepts a valid husk position", function()
            local ok, reason = Placement.validate_husk_placement({ 0, 1, 0 })
            assert.is_true(ok)
            assert.is_nil(reason)
        end)
    end)

    describe("project_terrain_to_legal", function()
        local function unit_square_at(cx, cz)
            return Geometry.make_footprint({
                { { cx - 1, cz - 1 }, { cx + 1, cz - 1 }, { cx + 1, cz + 1 }, { cx - 1, cz + 1 } },
            }, { cx, cz }, 0)
        end

        it("nudges a piece 0.3 outside battlefield back inside", function()
            -- 2x2 square at (14.3, 0): max-x vertex at 15.3, 0.3" over the edge.
            local fp = unit_square_at(14.3, 0)
            local corrected = Placement.project_terrain_to_legal(fp, 0)
            assert.is_not_nil(corrected)
            local ok = Placement.validate_terrain_placement(corrected)
            assert.is_true(ok)
        end)

        it("returns nil when violation exceeds tolerance", function()
            local fp = unit_square_at(20, 0)
            assert.is_nil(Placement.project_terrain_to_legal(fp, 0))
        end)

        it("nudges a piece slightly too close to existing terrain away", function()
            local existing = unit_square_at(0, 0)
            Terrain.register_terrain({ guid = "old", footprint = existing, position = { 0, 0, 0 } })
            -- 2x2 squares with centers 4.7" apart → edge gap 2.7" (0.3 short of 3) → tolerable
            local fp_close = unit_square_at(4.7, 0)
            local corrected = Placement.project_terrain_to_legal(fp_close, 0)
            assert.is_not_nil(corrected)
            -- centers 2.7" apart → edge gap 0.7" → 2.3 short → exceeds tolerance
            local fp_too_close = unit_square_at(2.7, 0)
            assert.is_nil(Placement.project_terrain_to_legal(fp_too_close, 0))
        end)
    end)

    describe("project_husk_to_legal", function()
        -- D11 (S25 Stage B): the husk-husk threshold is rim-to-rim, so the
        -- CENTRE threshold is 10" + 2 x HUSK_BASE_RADIUS = 10.8". "0.3 too
        -- close" is therefore 10.5", not 9.7".
        it("nudges husks 0.3 too close to another husk", function()
            State.husks["h1"] = { position = { 0, 1, 0 }, relic_name = "x" }
            local corrected = Placement.project_husk_to_legal({ 10.5, 1, 0 })
            assert.is_not_nil(corrected)
            local ok = Placement.validate_husk_placement(corrected)
            assert.is_true(ok)
        end)

        it("returns nil when violation exceeds tolerance", function()
            State.husks["h1"] = { position = { 0, 1, 0 }, relic_name = "x" }
            assert.is_nil(Placement.project_husk_to_legal({ 5, 1, 0 }))
        end)
    end)

    describe("on_drop_terrain", function()
        before_each(function()
            State.placement.stage = "terrain_size_large"
            State.terrain_trays.player1 = {
                large = { guid = "piece1", tray_pos = { -19, 1, -10 }, size = "large" },
            }
        end)

        it("legal drop sets pending_drop and fires on_pending_drop", function()
            local fired
            Events.on("on_pending_drop", function(d)
                fired = d
            end, { source_id = "test" })
            local fp = Geometry.make_footprint({
                { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } },
            }, { 0, 0 }, 0)
            Placement.on_drop_terrain("piece1", { 0, 1, 0 }, fp)
            assert.is_not_nil(State.placement.pending_drop)
            assert.are.equal("piece1", State.placement.pending_drop.guid)
            assert.is_not_nil(fired)
        end)

        -- Regression: UI_Decision.show_placement_confirm paints the prompt
        -- owner from payload.placing_player (mirrors the husk payload at
        -- on_drop_husk). Without it, the confirm dialog has no owner and the
        -- click gate is wide open -- either player can confirm/cancel the
        -- OTHER player's terrain drop in online play.
        it("legal drop sets placing_player from State.placement.turn (mirrors on_drop_husk)", function()
            local fp = Geometry.make_footprint({
                { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } },
            }, { 0, 0 }, 0)
            State.placement.turn = 1
            Placement.on_drop_terrain("piece1", { 0, 1, 0 }, fp)
            assert.are.equal("player1", State.placement.pending_drop.placing_player)

            State.placement.pending_drop = nil
            State.placement.turn = 2
            Placement.on_drop_terrain("piece1", { 0, 1, 0 }, fp)
            assert.are.equal("player2", State.placement.pending_drop.placing_player)
        end)

        it("illegal-beyond-tolerance returns piece to tray slot", function()
            local snap_pos
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "piece1" then
                    return {
                        setPositionSmooth = function(p)
                            snap_pos = p
                        end,
                        setLock = function() end,
                    }
                end
                return saved and saved(g)
            end
            local fp = Geometry.make_footprint({
                { { 19, -1 }, { 21, -1 }, { 21, 1 }, { 19, 1 } },
            }, { 20, 0 }, 0)
            Placement.on_drop_terrain("piece1", { 20, 1, 0 }, fp)
            _G.getObjectFromGUID = saved
            assert.is_not_nil(snap_pos)
            assert.is_nil(State.placement.pending_drop)
        end)
    end)

    describe("on_drop_husk", function()
        before_each(function()
            State.placement.stage = "husks"
            State.husk_tray["h1"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 }
        end)

        it("legal drop fires pending", function()
            local fired
            Events.on("on_pending_drop", function(d)
                fired = d
            end, { source_id = "test" })
            Placement.on_drop_husk("h1", { 0, 1, 0 })
            assert.is_not_nil(fired)
            assert.are.equal("husk", fired.kind)
        end)

        it("illegal-beyond-tolerance returns husk to tray", function()
            local snap_pos
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "h1" then
                    return {
                        setPositionSmooth = function(p)
                            snap_pos = p
                        end,
                        setLock = function() end,
                    }
                end
                return saved and saved(g)
            end
            State.husks["existing"] = { position = { 0, 1, 0 } }
            Placement.on_drop_husk("h1", { 5, 1, 0 })
            _G.getObjectFromGUID = saved
            assert.is_not_nil(snap_pos)
            assert.is_nil(State.placement.pending_drop)
        end)
    end)

    describe("confirm/cancel pending", function()
        it("confirm registers terrain, locks, advances turn", function()
            State.placement.stage = "terrain_size_large"
            State.placement.turn = 1
            State.placement._stage_placements = 0
            local fp = Geometry.make_footprint({
                { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } },
            }, { 0, 0 }, 0)
            State.placement.pending_drop = {
                guid = "piece1",
                kind = "terrain",
                footprint = fp,
                position = { 0, 1, 0 },
                rotation_y = 0,
            }
            local locked
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function()
                return {
                    setLock = function(v)
                        locked = v
                    end,
                }
            end
            Placement.confirm_pending()
            _G.getObjectFromGUID = saved
            assert.is_true(locked)
            assert.are.equal(1, #State.terrain_pieces)
            assert.is_nil(State.placement.pending_drop)
            assert.are.equal(2, State.placement.turn)
        end)

        it("cancel returns piece to tray, does not advance", function()
            State.placement.stage = "terrain_size_large"
            State.placement.turn = 1
            State.terrain_trays.player1 = { large = { guid = "piece1", tray_pos = { -19, 1, -10 } } }
            State.placement.pending_drop = { guid = "piece1", kind = "terrain", position = { 0, 1, 0 } }
            local moved_to
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function()
                return {
                    setPositionSmooth = function(p)
                        moved_to = p
                    end,
                    setLock = function() end,
                }
            end
            Placement.cancel_pending()
            _G.getObjectFromGUID = saved
            assert.is_nil(State.placement.pending_drop)
            assert.are.equal(-19, moved_to[1])
            assert.are.equal(1, State.placement.turn)
        end)
    end)

    describe("request_skip", function()
        it("both players' skip → advances directly to husks", function()
            State.placement.stage = "terrain_size_large"
            Placement.request_skip("player1")
            Placement.request_skip("player2")
            assert.are.equal("husks", State.placement.stage)
        end)

        it("only one player's skip → no advance", function()
            State.placement.stage = "terrain_size_large"
            Placement.request_skip("player1")
            assert.are.equal("terrain_size_large", State.placement.stage)
        end)

        it("first skip switches turn so the other player can decide", function()
            State.placement.stage = "terrain_size_large"
            State.placement.turn = 1
            Placement.request_skip("player1")
            assert.are.equal(2, State.placement.turn)
        end)

        it("repeat skip from same player is idempotent (no double turn-flip)", function()
            State.placement.stage = "terrain_size_large"
            State.placement.turn = 1
            Placement.request_skip("player1") -- p1 skip, turn → 2
            Placement.request_skip("player1") -- already flagged, no-op
            assert.are.equal(2, State.placement.turn)
        end)

        it("first skip fires on_placement_stage_change so HUD redraws", function()
            local fired = false
            State.placement.stage = "terrain_size_large"
            Events.on("on_placement_stage_change", function()
                fired = true
            end, { source_id = "test" })
            Placement.request_skip("player1")
            assert.is_true(fired)
        end)

        -- S239 FLIPPED (owner ruling, rules §3.2: terrain ends early only by
        -- agreement): a skip is a proposal. The three examples below pinned the
        -- overruled "a skip is I'm done" reading (the skipper passed over for the
        -- rest of terrain); they now pin the agreement rule.
        -- spec/s239_terrain_skip_agreement_spec.lua covers the rest.
        it("a placement answering a skip cancels it — the proposer is prompted again", function()
            State.placement.stage = "terrain_size_large"
            State.initiative = "player1" -- S66 (G8): the alias is gone
            State.placement.turn = 1
            State.placement._stage_placements = 0
            Placement.request_skip("player1") -- p1 proposes, turn → 2
            assert.is_true(State.placement.skip_request.p1)
            -- p2 places instead of confirming: the turn comes back to p1.
            Placement._advance_turn()
            assert.is_false(State.placement.skip_request.p1, "the placement cancelled the proposal")
            assert.are.equal(1, State.placement.turn, "p1 places its piece of this sub-stage")
        end)

        it("placement undoes a pending skip-rest", function()
            State.placement.stage = "terrain_size_large"
            State.placement.turn = 1
            Placement.request_skip("player1") -- p1 flagged, turn → 2
            assert.is_true(State.placement.skip_request.p1)
            Placement._advance_turn() -- p2 places
            assert.is_false(State.placement.skip_request.p1, "no skip survives the other seat's placement")
        end)

        it("after a cancelled skip, each terrain stage still needs both players' pieces", function()
            local first_stage = Placement.STAGES[1]
            State.placement.stage = first_stage
            State.placement.turn = 1
            Placement.request_skip("player1") -- p1 proposes
            -- p2 places at stage 1: the stage stays until p1 has placed too.
            Placement._advance_turn()
            assert.are.equal(first_stage, State.placement.stage)
            Placement._advance_turn() -- p1 places
            assert.are.equal(Placement.STAGES[2], State.placement.stage)
        end)
    end)

    describe("ownership guard at drop time", function()
        local function mk_obj(guid, x, z)
            return {
                getGUID = function()
                    return guid
                end,
                getPosition = function()
                    return { x = x, y = 1, z = z }
                end,
                setPositionSmooth = function() end,
                getRotation = function()
                    return { y = 0 }
                end,
                getBoundsNormalized = function()
                    return { size = { x = 2, y = 2, z = 2 } }
                end,
            }
        end

        it("rejects a drop of player2's piece when it's player1's turn", function()
            -- Set up two trays, both with one piece each.
            State.terrain_trays.player1 = {
                terrain_1 = { guid = "p1_piece", tray_pos = { -8, 1, -19 }, size = "small" },
            }
            State.terrain_trays.player2 = {
                terrain_1 = { guid = "p2_piece", tray_pos = { 8, 1, 19 }, size = "small" },
            }
            -- Open the drop channel the way the game does. Seeding `stage` by
            -- hand is NOT enough since the S25 Stage B review: only
            -- Placement.start() sets `_drops_open`, and without it this test
            -- would go green on the channel gate and never reach the ownership
            -- gate it is here to cover.
            Placement.start()
            State.placement.stage = "terrain_1"
            State.placement.turn = 1 -- player1's turn
            State.placement._activated = true

            -- Stub getObjectFromGUID for the snap-back path.
            local saved_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                return mk_obj(g, 0, 0)
            end
            -- Player1 drops player2's piece on the battlefield.
            local handled = Placement._handle_drop(mk_obj("p2_piece", 0, 0))
            _G.getObjectFromGUID = saved_get

            assert.is_true(handled) -- consumed (snapped back), didn't process
            assert.is_nil(State.placement.pending_drop) -- no pending drop created
        end)

        it("accepts a drop of the active player's own piece", function()
            State.terrain_trays.player1 = {
                terrain_1 = { guid = "p1_piece", tray_pos = { -8, 1, -19 }, size = "small" },
            }
            Placement.start() -- opens the drop channel; see the test above
            State.placement.stage = "terrain_1"
            State.placement.turn = 1
            State.placement._activated = true

            local saved_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                return mk_obj(g, 0, 0)
            end
            local handled = Placement._handle_drop(mk_obj("p1_piece", 0, 0))
            _G.getObjectFromGUID = saved_get

            assert.is_true(handled)
            assert.is_not_nil(State.placement.pending_drop)
            assert.are.equal("terrain", State.placement.pending_drop.kind)
        end)
    end)

    describe("spawn_husk_at", function()
        it("returns an unused tray husk's guid", function()
            State.husk_tray = {
                ["g1"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 },
                ["g2"] = { position = { x = 20, y = 1, z = 5 }, rotation_y = 0 },
            }
            local guid = Placement.spawn_husk_at({ 0, 1, 0 })
            assert.is_string(guid)
            assert.is_truthy(guid == "g1" or guid == "g2")
        end)

        it("skips husks already in use by State.husks", function()
            State.husk_tray = {
                ["g1"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 },
                ["g2"] = { position = { x = 20, y = 1, z = 5 }, rotation_y = 0 },
            }
            State.husks["existing"] = { guid = "g1", position = { 0, 1, 0 }, active = true }
            local guid = Placement.spawn_husk_at({ 0, 1, 0 })
            assert.are.equal("g2", guid)
        end)

        it("returns nil when every tray husk is in use", function()
            State.husk_tray = {
                ["g1"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 },
            }
            State.husks["e1"] = { guid = "g1", position = { 0, 1, 0 }, active = true }
            local guid = Placement.spawn_husk_at({ 0, 1, 0 })
            assert.is_nil(guid)
        end)

        it("calls setPositionSmooth on the chosen husk", function()
            State.husk_tray = {
                ["g1"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 },
            }
            local moved_to
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == "g1" then
                    return {
                        setLock = function() end,
                        setPositionSmooth = function(p)
                            moved_to = p
                        end,
                        setRotation = function() end,
                    }
                end
                return saved and saved(g)
            end
            Placement.spawn_husk_at({ 7, 1, 9 })
            _G.getObjectFromGUID = saved
            assert.is_table(moved_to)
            assert.are.equal(7, moved_to[1])
            assert.are.equal(9, moved_to[3])
        end)
    end)

    describe("capture_husk_tray", function()
        it("records each husk's current position+rotation without moving them", function()
            local moves = {}
            local function mk(guid, x, z)
                return {
                    getGUID = function()
                        return guid
                    end,
                    getPosition = function()
                        return { x = x, y = 1, z = z }
                    end,
                    getRotation = function()
                        return { x = 0, y = 45, z = 0 }
                    end,
                    setLock = function() end,
                    setPositionSmooth = function(p)
                        moves[guid] = p
                    end,
                }
            end
            local husks = { mk("h1", 20, 0), mk("h2", 20, 5), mk("h3", 20, 10), mk("h4", 20, -5) }
            Placement.capture_husk_tray(husks)
            local n = 0
            for _ in pairs(State.husk_tray) do
                n = n + 1
            end
            assert.are.equal(4, n)
            assert.are.equal(20, State.husk_tray["h1"].position.x)
            assert.are.equal(45, State.husk_tray["h1"].rotation_y)
            local moves_n = 0
            for _ in pairs(moves) do
                moves_n = moves_n + 1
            end
            assert.are.equal(0, moves_n)
        end)
    end)

    describe("keep-out and halo visualization", function()
        local original_set_vector_lines
        local last_lines

        before_each(function()
            original_set_vector_lines = Global.setVectorLines
            last_lines = nil
            Global.setVectorLines = function(lines) -- luacheck: ignore 122
                last_lines = lines
            end
        end)

        after_each(function()
            Global.setVectorLines = original_set_vector_lines -- luacheck: ignore 122
        end)

        local function tall_terrain_entry(cx, cz)
            local s = 1
            local poly = {
                { cx - s, cz - s },
                { cx + s, cz - s },
                { cx + s, cz + s },
                { cx - s, cz + s },
            }
            return {
                guid = "t1",
                card_name = "Tall",
                regions = { { kind = "tall", polygon = poly } },
                footprint = {
                    polygons = { poly },
                },
            }
        end

        local function short_terrain_entry(cx, cz)
            local entry = tall_terrain_entry(cx, cz)
            entry.regions[1].kind = "short"
            entry.guid = "short1"
            entry.card_name = "Short"
            return entry
        end

        describe("husk-stage keep-out lines", function()
            it('emits a 10" ring per placed husk', function()
                State.placement.stage = "husks"
                State.husks = {
                    h1 = { guid = "g1", position = { 5, 1, 5 } },
                    h2 = { guid = "g2", position = { -5, 1, -5 } },
                }
                Placement._show_keepout_lines()
                assert.is_not_nil(last_lines)
                assert.are.equal(2, #last_lines)
            end)

            it("includes a ring per tall region of every terrain piece", function()
                State.placement.stage = "husks"
                State.husks = {}
                State.terrain_pieces = { tall_terrain_entry(0, 0) }
                Placement._show_keepout_lines()
                assert.are.equal(1, #last_lines)
            end)

            -- D10 (S25 Stage B): short obstacles block husks too, so the
            -- overlay MUST draw them. This assertion used to be `0` -- the
            -- overlay and `validate_husk_placement` shared the same
            -- `kind == "tall"` filter, and both were wrong. They are changed
            -- together on purpose: an overlay that omits a region the
            -- validator rejects lies to the player about where they may drop.
            it("includes a ring per SHORT terrain region as well (D10)", function()
                State.placement.stage = "husks"
                State.husks = {}
                State.terrain_pieces = { short_terrain_entry(0, 0) }
                Placement._show_keepout_lines()
                assert.are.equal(1, #last_lines)
            end)

            -- The stage keep-out set covers husks and terrain ONLY. The four
            -- deployment corners are a separate layer with a different
            -- lifetime (the whole placement window, not just the drag) and a
            -- different gate -- see "deployment keep-out hatch" at the bottom
            -- of this file. It stays out of this count because `Bridge` is nil
            -- here, which is also how it behaves before `Placement.start`.
            it("omits deployment-zone corner circles (separate layer)", function()
                State.placement.stage = "husks"
                State.husks = {}
                State.terrain_pieces = {}
                Placement._show_keepout_lines()
                assert.are.equal(0, #last_lines)
            end)

            it("does not draw husk rings for terrain stages", function()
                State.placement.stage = "terrain_1"
                State.husks = {
                    h1 = { guid = "g1", position = { 5, 1, 5 } },
                }
                State.terrain_pieces = { tall_terrain_entry(3, 3) }
                Placement._show_keepout_lines()
                -- Terrain stage path: 3" ring around the one terrain piece.
                assert.are.equal(1, #last_lines)
            end)
        end)

        describe("contested halos", function()
            it("paints a halo per husk when complete() runs", function()
                State.husks = {
                    h1 = { guid = "g1", position = { 5, 1, 5 } },
                    h2 = { guid = "g2", position = { -5, 1, -5 } },
                }
                Placement.complete()
                assert.is_true(Placement._halos_visible)
                assert.is_not_nil(last_lines)
                assert.are.equal(4, #last_lines) -- two lines per husk: band + edge
                -- Alpha 0.5 sentinel — halo color is the only line type with 4
                -- color components.
                assert.are.equal(0.35, last_lines[1].color[4]) -- the band; the edge follows it
            end)

            it("refreshes when a husk is removed", function()
                State.husks = {
                    h1 = { guid = "g1", position = { 5, 1, 5 } },
                    h2 = { guid = "g2", position = { -5, 1, -5 } },
                }
                Placement.complete()
                assert.are.equal(4, #last_lines) -- two lines per husk: band + edge
                -- Simulate Endgame.remove_husk firing on_husk_removed.
                State.husks.h1 = nil
                Events.fire("on_husk_removed", { husk_id = "h1" })
                assert.are.equal(2, #last_lines) -- two lines per husk: band + edge
            end)

            it("hide_keepout_lines does not clear halos", function()
                State.husks = { h1 = { guid = "g1", position = { 0, 1, 0 } } }
                Placement.complete()
                State.placement.stage = "done"
                Placement._show_keepout_lines() -- triggers re-apply
                Placement._hide_keepout_lines()
                assert.is_true(Placement._halos_visible)
                assert.are.equal(2, #last_lines) -- two lines per husk: band + edge
                assert.are.equal(0.35, last_lines[1].color[4]) -- the band; the edge follows it
            end)

            it("Placement.reset clears both visibility flags", function()
                Placement._keepout_visible = true
                Placement._halos_visible = true
                Placement.reset()
                assert.is_false(Placement._keepout_visible)
                assert.is_false(Placement._halos_visible)
            end)

            it("halo opacity bumps to 0.7 when the husk overlaps a terrain footprint", function()
                State.terrain_pieces = {
                    {
                        guid = "t1",
                        footprint = Geometry.make_footprint(
                            { { { -2, -2 }, { 2, -2 }, { 2, 2 }, { -2, 2 } } },
                            { 0, 0 },
                            0
                        ),
                    },
                }
                State.husks = {
                    on_t = { guid = "g1", position = { 0, 1, 0 } }, -- inside terrain
                    off_t = { guid = "g2", position = { 10, 1, 10 } }, -- clear of terrain
                }
                -- Halo center now reads live obj.getPosition(); stub per-guid
                -- positions so each husk renders at its recorded coordinates.
                local saved_get = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(guid)
                    if guid == "g1" then
                        return {
                            getPosition = function()
                                return { x = 0, y = 1, z = 0 }
                            end,
                        }
                    elseif guid == "g2" then
                        return {
                            getPosition = function()
                                return { x = 10, y = 1, z = 10 }
                            end,
                        }
                    end
                end
                Placement.complete()
                _G.getObjectFromGUID = saved_get
                assert.are.equal(4, #last_lines) -- two lines per husk: band + edge
                local on_alpha, off_alpha
                for _, ln in ipairs(last_lines) do
                    -- Halo radius ≈ HUSK_BASE_RADIUS + HUSK_CLAIM_RANGE = 1.4.
                    -- On-terrain center is (0,_,0), first ring point ≈ (1.4,_,0).
                    -- Off-terrain center is (10,_,10), first point ≈ (11.4,_,10).
                    -- Each husk has two lines: the soft band (read here, by its width) and the edge.
                    local first_x = ln.points[1][1]
                    if ln.thickness > 0.2 then
                        if first_x < 5 then
                            on_alpha = ln.color[4]
                        else
                            off_alpha = ln.color[4]
                        end
                    end
                end
                assert.is_true(math.abs(on_alpha - 0.48) < 0.001, tostring(on_alpha))
                assert.is_true(math.abs(off_alpha - 0.35) < 0.001, tostring(off_alpha))
            end)

            it("halo radius equals HUSK_BASE_RADIUS + HUSK_CLAIM_RANGE (rim-to-rim)", function()
                State.husks = { h1 = { guid = "g1", position = { 0, 1, 0 } } }
                local saved_get = _G.getObjectFromGUID
                _G.getObjectFromGUID = function()
                    return {
                        getPosition = function()
                            return { x = 0, y = 1, z = 0 }
                        end,
                    }
                end
                Placement.complete()
                _G.getObjectFromGUID = saved_get
                assert.are.equal(2, #last_lines, "the band and the edge")
                -- First polyline point of a circle centered at origin sits at
                -- (radius, _, 0). The edge is the second line, and its OUTER
                -- rim (centre radius + half its width) is the claim range.
                local r = last_lines[2].points[1][1] + last_lines[2].thickness / 2
                local expected = (Placement.HUSK_BASE_RADIUS or 0.4) + (Config.HUSK_CLAIM_RANGE or 1)
                assert.is_true(math.abs(r - expected) < 0.001, "radius " .. r .. " != " .. expected)
            end)
        end)
    end)

    describe("confirm_pending terrain height from TTS tags", function()
        local function mk_obj(guid, tags)
            local tag_set = {}
            for _, t in ipairs(tags or {}) do
                tag_set[t] = true
            end
            return {
                getGUID = function()
                    return guid
                end,
                hasTag = function(name)
                    return tag_set[name] == true
                end,
                setLock = function() end,
            }
        end

        local function setup_pending(tags)
            local guid = "tp1"
            State.terrain_trays.player1 = {
                terrain_1 = {
                    guid = guid,
                    card_name = "Test",
                    owner = "player1",
                    size = "small",
                    tray_pos = { 0, 0, 0 },
                },
            }
            State.placement.pending_drop = {
                guid = guid,
                position = { 0, 1, 0 },
                rotation_y = 0,
                footprint = Geometry.make_footprint({ { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } } }, { 0, 0 }, 0),
                kind = "terrain",
            }
            local saved = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                if g == guid then
                    return mk_obj(g, tags)
                end
            end
            Placement.confirm_pending()
            _G.getObjectFromGUID = saved
            return State.terrain_pieces[#State.terrain_pieces]
        end

        it("synthesises a tall region covering the footprint when piece has tall_obstacle tag", function()
            local entry = setup_pending({ "tall_obstacle" })
            assert.is_not_nil(entry.regions)
            assert.are.equal(1, #entry.regions)
            assert.are.equal("tall", entry.regions[1].kind)
        end)

        it("synthesises a short region covering the footprint when piece has short_obstacle tag", function()
            local entry = setup_pending({ "short_obstacle" })
            assert.is_not_nil(entry.regions)
            assert.are.equal(1, #entry.regions)
            assert.are.equal("short", entry.regions[1].kind)
        end)

        it("leaves regions empty when piece has no obstacle tag (defers to arbitration)", function()
            local entry = setup_pending({})
            assert.are.equal(0, #entry.regions)
        end)
    end)

    describe("husk-on-unauthored-terrain arbitration", function()
        local function unit_square_terrain(cx, cz, kind)
            local poly = { { cx - 2, cz - 2 }, { cx + 2, cz - 2 }, { cx + 2, cz + 2 }, { cx - 2, cz + 2 } }
            local entry = {
                guid = "t1",
                card_name = "TestTerrain",
                regions = {},
                footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
            }
            if kind then
                table.insert(entry.regions, { kind = kind, polygon = poly })
            end
            return entry
        end

        before_each(function()
            State.placement.stage = "husks"
            State.husks = {}
            State.husk_tray["husk_a"] = { position = { x = 99, y = 1, z = 99 } }
        end)

        it("flags requires_arbitration when drop overlaps unauthored (no regions) terrain", function()
            State.terrain_pieces = { unit_square_terrain(0, 0, nil) }
            Placement.on_drop_husk("husk_a", { 0, 1, 0 })
            local pd = State.placement.pending_drop
            assert.is_not_nil(pd)
            assert.is_true(pd.requires_arbitration)
            assert.are.equal("TestTerrain", pd.arbitration_terrain)
        end)

        -- D10 (S25 Stage B) retired the short-region arbitration path: a
        -- short obstacle now REJECTS the husk outright, so a short-region
        -- overlap never reaches the arbitration prompt. Arbitration is left
        -- covering exactly the "we don't know what this piece is" case
        -- (a placed piece with no regions at all).
        it("a short region rejects the husk outright — never reaches arbitration (D10)", function()
            State.terrain_pieces = { unit_square_terrain(0, 0, "short") }
            Placement.on_drop_husk("husk_a", { 0, 1, 0 })
            assert.is_nil(State.placement.pending_drop)
        end)

        it("does not flag arbitration when drop is clear of all terrain", function()
            State.terrain_pieces = { unit_square_terrain(10, 10, nil) }
            Placement.on_drop_husk("husk_a", { 0, 1, 0 })
            local pd = State.placement.pending_drop
            assert.is_not_nil(pd)
            assert.is_falsy(pd.requires_arbitration)
        end)

        it("records the placing player so the UI can swap seats", function()
            State.terrain_pieces = { unit_square_terrain(0, 0, nil) }
            State.placement.turn = 2
            Placement.on_drop_husk("husk_a", { 0, 1, 0 })
            assert.are.equal("player2", State.placement.pending_drop.placing_player)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- D2: the terrain-order die roll
    --
    -- Under the Stage B reorder placement runs BEFORE mulligan and the setup
    -- bid, so initiative does not exist yet when terrain goes down. Rules S3
    -- (game_rules.md:73, :713): "Roll a die -> winner places first".
    -- =====================================================================
    describe("D2 terrain-order roll-off", function()
        ---Deterministic d20s. Values are consumed pk1, pk2, pk1, pk2 ...
        local function queue_rolls(values)
            local i = 0
            Bidding._die_roll_fn = function()
                i = i + 1
                return values[i]
            end
        end

        before_each(function()
            Bidding._die_roll_fn = nil
        end)

        it("activate() rolls off and records the winner on State.placement.first_turn", function()
            queue_rolls({ 3, 17 }) -- player2 wins
            Placement.activate({})
            assert.are.equal(2, State.placement.first_turn)
        end)

        it("the roll winner leads terrain placement, NOT the initiative holder", function()
            State.initiative = "player1" -- S66 (G8): the alias is gone
            queue_rolls({ 2, 20 }) -- player2 wins the roll
            Placement.activate({})
            assert.are.equal(2, State.placement.turn)
        end)

        it("re-rolls on a tie", function()
            queue_rolls({ 11, 11, 19, 4 }) -- tie, then player1
            Placement.activate({})
            assert.are.equal(1, State.placement.first_turn)
        end)

        it("first_turn survives a serialize/deserialize round-trip", function()
            queue_rolls({ 18, 2 })
            Placement.activate({})
            local data = State.serialize()
            State.placement = nil
            State.deserialize(data)
            assert.are.equal(1, State.placement.first_turn)
        end)

        it("the terrain->husks inversion follows the ROLL winner, not initiative", function()
            State.initiative = "player1" -- S66 (G8): the alias is gone
            queue_rolls({ 4, 15 }) -- player2 leads terrain
            Placement.activate({})
            assert.are.equal(2, State.placement.turn)
            -- 4 terrain sub-stages x 2 placements each.
            for _ = 1, 8 do
                Placement._advance_turn()
            end
            assert.are.equal("husks", State.placement.stage)
            -- The player who placed SECOND in terrain leads husks.
            assert.are.equal(1, State.placement.turn)
        end)

        it("request_skip's duplicate husk transition follows the roll winner too", function()
            State.initiative = "player1" -- S66 (G8): the alias is gone
            queue_rolls({ 4, 15 }) -- player2 leads terrain
            Placement.activate({})
            Placement.request_skip("player2")
            Placement.request_skip("player1")
            assert.are.equal("husks", State.placement.stage)
            assert.are.equal(1, State.placement.turn)
        end)

        it("each terrain sub-stage restarts with the roll winner", function()
            State.initiative = "player1" -- S66 (G8): the alias is gone
            queue_rolls({ 4, 15 }) -- player2 leads
            Placement.activate({})
            Placement._advance_turn()
            Placement._advance_turn()
            assert.are.equal(Placement.STAGES[2], State.placement.stage)
            assert.are.equal(2, State.placement.turn)
        end)

        it("falls through to start() when Bidding is not loaded", function()
            local saved = _G.Bidding
            _G.Bidding = nil -- luacheck: ignore 122
            State.initiative = "player2" -- S66 (G8): the alias is gone
            Placement.activate({})
            _G.Bidding = saved -- luacheck: ignore 122
            assert.is_nil(State.placement.first_turn)
            -- Degrades to the initiative holder, which is what keeps every
            -- pre-existing placement spec green.
            assert.are.equal(2, State.placement.turn)
            assert.are.equal(Placement.STAGES[1], State.placement.stage)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- D3: large -> medium -> small ordering
    --
    -- Enforced as an ORDERING over a measured size, never a stage-name match:
    -- `set_terrain_count` rebinds STAGES to terrain_1..K (erasing the
    -- size-named stages), and `entry.size` is derived from bag ORDINAL
    -- position, so in live play every piece is "piece_N" and carries no size
    -- information at all. The authoritative signal is the prefab's Transform
    -- scale (obj.getScale()). Scales below are the REAL shipped values for
    -- Noxious Fleshgardens out of data/terrain_textures.json.
    -- =====================================================================
    describe("D3 size ordering", function()
        -- large / medium / small / small / small
        local NOX = { 2.36214733, 1.76113939, 1.1523807, 1.05, 0.9997881 }

        local function area(s)
            return s * s
        end

        local function tray_of(scales, prefix)
            local t = {}
            for i, s in ipairs(scales) do
                t["terrain_" .. i] = {
                    guid = prefix .. i,
                    card_name = "Noxious Fleshgardens",
                    tray_pos = { -12 + i, 1, -19 },
                    size = "piece_" .. i,
                    size_area = area(s),
                    index = i,
                }
            end
            return t
        end

        local function square_at(cx, cz)
            return Geometry.make_footprint({
                { { cx - 1, cz - 1 }, { cx + 1, cz - 1 }, { cx + 1, cz + 1 }, { cx - 1, cz + 1 } },
            }, { cx, cz }, 0)
        end

        before_each(function()
            State.placement.stage = "terrain_1"
            State.placement.turn = 1
            State.terrain_trays.player1 = tray_of(NOX, "nox_")
        end)

        it("rejects the smallest piece while the large one is still unplaced", function()
            Placement.on_drop_terrain("nox_5", { 0, 1, 0 }, square_at(0, 0))
            assert.is_nil(State.placement.pending_drop)
        end)

        it("rejects medium before large", function()
            Placement.on_drop_terrain("nox_2", { 0, 1, 0 }, square_at(0, 0))
            assert.is_nil(State.placement.pending_drop)
        end)

        it("says why it refused", function()
            local msgs = {}
            local saved = _G.printToAll
            _G.printToAll = function(m) -- luacheck: ignore 122
                table.insert(msgs, tostring(m))
            end
            Placement.on_drop_terrain("nox_5", { 0, 1, 0 }, square_at(0, 0))
            _G.printToAll = saved -- luacheck: ignore 122
            local found = false
            for _, m in ipairs(msgs) do
                if m:find("largest") then
                    found = true
                end
            end
            assert.is_true(found)
        end)

        it("accepts the largest piece", function()
            Placement.on_drop_terrain("nox_1", { 0, 1, 0 }, square_at(0, 0))
            assert.is_not_nil(State.placement.pending_drop)
            assert.are.equal("nox_1", State.placement.pending_drop.guid)
        end)

        it("accepts any of the smalls inside the tie band once large+medium are down", function()
            -- 1.1524 / 1.05 / 0.9998 are visually interchangeable; the band
            -- must merge them or the player is told to eyeball a 13% linear
            -- difference between three "small" pieces.
            State.terrain_pieces = { { guid = "nox_1" }, { guid = "nox_2" } }
            Placement.on_drop_terrain("nox_5", { 0, 1, 0 }, square_at(0, 0))
            assert.is_not_nil(State.placement.pending_drop)
            assert.are.equal("nox_5", State.placement.pending_drop.guid)
        end)

        it("gates on the OWNER's tray only", function()
            -- player2 still holds their large. That must not block player1.
            State.terrain_trays.player2 = tray_of(NOX, "p2_")
            State.terrain_pieces = { { guid = "nox_1" }, { guid = "nox_2" } }
            Placement.on_drop_terrain("nox_5", { 0, 1, 0 }, square_at(0, 0))
            assert.is_not_nil(State.placement.pending_drop)
        end)

        it("is inert for tray entries with no recorded size (legacy saves / mocks)", function()
            State.terrain_trays.player1 = {
                large = { guid = "legacy_a", tray_pos = { -10, 1, -19 }, size = "large" },
                small = { guid = "legacy_b", tray_pos = { -5, 1, -19 }, size = "small" },
            }
            Placement.on_drop_terrain("legacy_b", { 0, 1, 0 }, square_at(0, 0))
            assert.is_not_nil(State.placement.pending_drop)
        end)

        it("capture_terrain_tray records size_area from the prefab's Transform scale", function()
            local scales = { 2.3, 1.6, 1.1 }
            local n = 0
            local bag = {
                getGUID = function()
                    return "bag1"
                end,
                getObjects = function()
                    return { {}, {}, {} }
                end,
                getPosition = function()
                    return { x = 11, y = 1, z = -19 }
                end,
                takeObject = function(opts)
                    n = n + 1
                    local s = scales[n]
                    local o = _tts_mock.make_object({ guid = "scaled_" .. n })
                    o.getScale = function()
                        return { x = s, y = 1, z = s }
                    end
                    if opts.callback_function then
                        opts.callback_function(o)
                    end
                    return o
                end,
            }
            Placement.capture_terrain_tray(bag, "player1")
            local e1 = State.terrain_trays.player1.terrain_1
            local e3 = State.terrain_trays.player1.terrain_3
            assert.is_not_nil(e1)
            assert.is_true(math.abs(e1.size_area - 2.3 * 2.3) < 1e-6)
            assert.is_true(math.abs(e3.size_area - 1.1 * 1.1) < 1e-6)
            -- The ordinal `size` field is untouched: turning "piece_3" into
            -- "small" would newly match Terrain.LEGACY_SIZE_RADIUS and swap a
            -- probed footprint for a 3.5" square.
            assert.are.equal("piece_3", e3.size)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- D9: husks must be ON the battlefield
    -- =====================================================================
    describe("D9 husk battlefield bounds", function()
        it("rejects a husk dropped off the mat", function()
            local ok, reason = Placement.validate_husk_placement({ 0, 1, 20 })
            assert.is_false(ok)
            assert.matches("battlefield", reason)
        end)

        it("is rim-aware at the edge", function()
            -- 14.5 + 0.4 = 14.9 (inside); 14.8 + 0.4 = 15.2 (over the edge).
            local ok_in = Placement.validate_husk_placement({ 14.5, 1, 0 })
            assert.is_true(ok_in)
            local ok_out, reason = Placement.validate_husk_placement({ 14.8, 1, 0 })
            assert.is_false(ok_out)
            assert.matches("battlefield", reason)
        end)

        it("project_husk_to_legal pulls a small overshoot back inside", function()
            local corrected = Placement.project_husk_to_legal({ 14.9, 1, 0 })
            assert.is_not_nil(corrected)
            local ok = Placement.validate_husk_placement(corrected)
            assert.is_true(ok)
        end)

        it("project_husk_to_legal refuses an overshoot beyond tolerance", function()
            assert.is_nil(Placement.project_husk_to_legal({ 16, 1, 0 }))
        end)

        -- Ships with the bounds check, not after it: without the envelope
        -- early-out every nudge of a husk inside its own off-mat tray would
        -- print a red rejection. Mirrors the terrain branch of _handle_drop.
        it("_handle_drop ignores a husk nudged around its off-mat tray", function()
            -- Placement.start() first: the envelope early-out this test covers
            -- runs BEFORE the channel and stage gates, and seeding `stage` by
            -- hand does not open the channel (S25 Stage B review). Without it
            -- the test would pass on the wrong branch.
            Placement.start()
            State.placement.stage = "husks"
            State.husk_tray["h_off"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 }
            local obj = {
                getGUID = function()
                    return "h_off"
                end,
                getPosition = function()
                    return { x = 20, y = 1, z = 0 }
                end,
            }
            assert.is_false(Placement._handle_drop(obj))
            assert.is_nil(State.placement.pending_drop)
        end)

        it("_handle_drop still consumes a husk dropped on the mat", function()
            Placement.start() -- opens the drop channel; see the test above
            State.placement.stage = "husks"
            State.husk_tray["h_on"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 }
            local obj = {
                getGUID = function()
                    return "h_on"
                end,
                getPosition = function()
                    return { x = 0, y = 1, z = 0 }
                end,
            }
            assert.is_true(Placement._handle_drop(obj))
            assert.is_not_nil(State.placement.pending_drop)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- D10: short obstacles block husks too
    -- =====================================================================
    describe("D10 short obstacles block husks", function()
        it("rejects a husk inside a SHORT region", function()
            local poly = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }
            Terrain.register_terrain({
                guid = "low_wall",
                card_name = "Low Wall",
                footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
                position = { 0, 0, 0 },
                regions = { { kind = "short", polygon = poly } },
                skills = {},
            })
            local ok, reason = Placement.validate_husk_placement({ 0, 1, 0 })
            assert.is_false(ok)
            assert.matches("obstacle", reason)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- D11: husk spacing is rim-to-rim (G6)
    --
    -- 10.4" and 10.9" are the discriminating pair: BOTH pass the old
    -- centre-to-centre reading, only 10.9" passes the rim-to-rim one.
    -- =====================================================================
    describe("D11 husk spacing rim-to-rim", function()
        before_each(function()
            State.husks["h1"] = { position = { 0, 1, 0 }, active = true }
        end)

        it('rejects 10.4" centre-to-centre (9.6" rim-to-rim)', function()
            local ok, reason = Placement.validate_husk_placement({ 10.4, 1, 0 })
            assert.is_false(ok)
            assert.matches("10", reason)
        end)

        it('accepts 10.9" centre-to-centre (10.1" rim-to-rim)', function()
            local ok = Placement.validate_husk_placement({ 10.9, 1, 0 })
            assert.is_true(ok)
        end)

        it("four husks still fit on the 30x30 board outside all four corner arcs", function()
            State.husks = {}
            local layout = { { 0, 1, 0 }, { 0, 1, 10.9 }, { 0, 1, -10.9 }, { 10.9, 1, 0 } }
            for i, p in ipairs(layout) do
                local ok, reason = Placement.validate_husk_placement(p)
                assert.is_true(ok, "husk " .. i .. " should be legal: " .. tostring(reason))
                State.husks["h" .. i] = { position = p, active = true }
            end
        end)

        it("the auto-correct push uses the same rim-aware threshold", function()
            local corrected = Placement.project_husk_to_legal({ 10.5, 1, 0 })
            assert.is_not_nil(corrected)
            local ok = Placement.validate_husk_placement(corrected)
            assert.is_true(ok)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- D13: one tolerance constant, and announce the nudge
    -- =====================================================================
    describe("D13 auto-correct tolerance", function()
        local function edge_square()
            -- 2x2 square centred at 14.3 -> max-x vertex 15.3, 0.3" over.
            return Geometry.make_footprint({
                { { 13.3, -1 }, { 15.3, -1 }, { 15.3, 1 }, { 13.3, 1 } },
            }, { 14.3, 0 }, 0)
        end

        it("reads the tolerance from Config at call time", function()
            assert.is_not_nil(Placement.project_terrain_to_legal(edge_square(), 0))
            Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 0.1
            assert.is_nil(Placement.project_terrain_to_legal(edge_square(), 0))
        end)

        it("keeps Placement.AUTOCORRECT_TOLERANCE as an alias of the Config value", function()
            assert.are.equal(Config.PLACEMENT_AUTOCORRECT_TOLERANCE, Placement.AUTOCORRECT_TOLERANCE)
        end)

        it("announces a terrain nudge (the deploy site already does)", function()
            State.placement.stage = "terrain_1"
            State.placement.turn = 1
            State.terrain_trays.player1 = {
                terrain_1 = { guid = "edge1", tray_pos = { -10, 1, -19 } },
            }
            local msgs = {}
            local saved = _G.printToAll
            _G.printToAll = function(m) -- luacheck: ignore 122
                table.insert(msgs, tostring(m))
            end
            Placement.on_drop_terrain("edge1", { 14.3, 1, 0 }, edge_square())
            _G.printToAll = saved -- luacheck: ignore 122
            assert.is_not_nil(State.placement.pending_drop)
            local found = false
            for _, m in ipairs(msgs) do
                if m:find("nudged") then
                    found = true
                end
            end
            assert.is_true(found, "expected a nudge announcement, got: " .. table.concat(msgs, " | "))
        end)

        it("announces a husk nudge", function()
            State.placement.stage = "husks"
            State.husk_tray["h2"] = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 }
            State.husks["h1"] = { position = { 0, 1, 0 }, active = true }
            local msgs = {}
            local saved = _G.printToAll
            _G.printToAll = function(m) -- luacheck: ignore 122
                table.insert(msgs, tostring(m))
            end
            Placement.on_drop_husk("h2", { 10.6, 1, 0 })
            _G.printToAll = saved -- luacheck: ignore 122
            assert.is_not_nil(State.placement.pending_drop)
            local found = false
            for _, m in ipairs(msgs) do
                if m:find("nudged") then
                    found = true
                end
            end
            assert.is_true(found, "expected a nudge announcement, got: " .. table.concat(msgs, " | "))
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- activate() lifecycle (two latent bugs)
    -- =====================================================================
    describe("activate() lifecycle", function()
        ---A roll fn that never ties (a constant would recurse forever).
        local function stable_roll()
            local i = 0
            Bidding._die_roll_fn = function()
                i = i + 1
                return (i % 2 == 1) and 12 or 5
            end
        end

        before_each(function()
            Bidding._die_roll_fn = nil
        end)

        -- Events.on appends unconditionally and does NOT dedupe on source_id,
        -- so the old code left one live "placement:activate_callback" per
        -- activate() call -- and _enter_deploy ran once per call.
        it("two activate() calls fire on_complete exactly once", function()
            stable_roll()
            local n = 0
            Placement.activate({
                on_complete = function()
                    n = n + 1
                end,
            })
            Placement.activate({
                on_complete = function()
                    n = n + 1
                end,
            })
            Placement.complete()
            assert.are.equal(1, n)
        end)

        it("complete() sets a serialized completed flag", function()
            Placement.complete()
            assert.is_true(State.placement.completed)
            local data = State.serialize()
            State.placement = nil
            State.deserialize(data)
            assert.is_true(State.placement.completed)
        end)

        -- A reload during mulligan / the setup bid re-raises setup_ready ->
        -- Setup.commit_start_game -> Phases.start_game. Under the Stage B
        -- order placement is already DONE by then, and activate()'s first two
        -- statements (Placement.reset + Terrain.reset) would wipe every placed
        -- piece out of engine state while the physical pieces stay locked.
        it("activate() after a completed placement is a no-op that still calls on_complete", function()
            stable_roll()
            Terrain.register_terrain({ guid = "t1", position = { 0, 0, 0 }, radius = 1 })
            assert.are.equal(1, #State.terrain_pieces)
            Placement.complete()
            local data = State.serialize()
            State.deserialize(data)

            local n = 0
            Placement.activate({
                on_complete = function()
                    n = n + 1
                end,
            })
            assert.are.equal(1, n)
            assert.are.equal(1, #State.terrain_pieces, "a reload must not wipe placed terrain")
            assert.are.equal("done", State.placement.stage)
        end)

        it("reset() clears the completed flag so a second game can place again", function()
            Placement.complete()
            assert.is_true(State.placement.completed)
            Placement.reset()
            assert.is_falsy(State.placement.completed)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B -- the four-corner keep-out overlay (contract G3)
    --
    -- D1 moved terrain + husk placement BEFORE the setup bid, so NEITHER
    -- player has a deployment zone while pieces are being dropped -- yet
    -- `validate_terrain_placement` and `validate_husk_placement` both still
    -- reject overlap with all FOUR `Config.DEPLOYMENT_CORNERS`. Before the
    -- reorder the two assigned zone arcs at least showed half of that;
    -- now `_deployment_zone_outline` returns nil for both players and the
    -- player would place blind against four invisible constraints.
    --
    -- `Bridge.show_placement_keepout_zones(bool)` draws them; Placement owns
    -- the switch. These tests assert the CALL, not the geometry (bridge_spec
    -- covers the arcs): the defect being guarded against is precisely a
    -- Bridge function that exists and is never called.
    -- =====================================================================
    describe("keep-out overlay wiring (G3)", function()
        local calls

        ---A roll fn that never ties (a constant would recurse forever).
        local function stable_roll()
            local i = 0
            Bidding._die_roll_fn = function()
                i = i + 1
                return (i % 2 == 1) and 12 or 5
            end
        end

        ---Last value handed to Bridge.show_placement_keepout_zones, or nil
        ---when it was never called at all (the pre-fix state).
        local function overlay_state()
            return calls[#calls]
        end

        ---Did the overlay ever go dark AFTER first coming up? "On for the
        ---whole placement window" is an interval claim, so checking the two
        ---endpoints is not enough.
        local function went_dark_since_start()
            local up = false
            for _, v in ipairs(calls) do
                if v then
                    up = true
                elseif up then
                    return true
                end
            end
            return false
        end

        before_each(function()
            Bidding._die_roll_fn = nil
            calls = {}
            -- This spec file does not require("bridge"); a recorder stub is
            -- all the wiring assertions need. `Bridge` is in tts_mock's
            -- ISOLATED_NAMES, so the file-level after_each restores it to
            -- absent.
            _G.Bridge = { -- luacheck: ignore 122
                show_placement_keepout_zones = function(active)
                    table.insert(calls, active and true or false)
                end,
            }
        end)

        it("raises the arcs when placement starts", function()
            stable_roll()
            Placement.activate({})
            assert.is_true(overlay_state(), "keep-out arcs must be up while pieces are being dropped")
        end)

        it("keeps them up across the whole terrain -> husks window", function()
            stable_roll()
            Placement.activate({})
            -- 4 terrain sub-stages x 2 placements each.
            for _ = 1, 8 do
                Placement._advance_turn()
            end
            assert.are.equal("husks", State.placement.stage)
            assert.is_true(overlay_state())
            assert.is_false(went_dark_since_start(), "the arcs must not blink off mid-placement")
        end)

        -- request_skip is NOT a separate exit from placement: two matching
        -- skips end the TERRAIN stages and jump to husks, where the same four
        -- keep-outs still apply (validate_husk_placement rejects the corners
        -- too). So this path must leave the overlay up, not take it down.
        it("keeps them up when both players skip the rest of terrain", function()
            stable_roll()
            Placement.activate({})
            Placement.request_skip("player1")
            Placement.request_skip("player2")
            assert.are.equal("husks", State.placement.stage)
            assert.is_true(overlay_state())
            assert.is_false(went_dark_since_start())
        end)

        it("drops them when placement completes", function()
            stable_roll()
            Placement.activate({})
            Placement.complete()
            assert.is_false(overlay_state(), "the arcs must not survive placement")
        end)

        -- Under D1 the on_placement_complete chain is the mulligan → setup
        -- bid continuation (phases.lua:199 registers it as activate()'s
        -- on_complete); the deployment corner is claimed inside the bid, so
        -- the real per-player zone arcs go up two decisions later, not in this
        -- callback. Ordering still matters: two zone overlays at once reads
        -- worse than none, so the keep-out layer has to be down before ANY
        -- listener runs -- not merely by the time complete() returns.
        it("drops them BEFORE on_placement_complete listeners run", function()
            stable_roll()
            Placement.activate({})
            local seen_by_listener = nil
            Events.on("on_placement_complete", function()
                seen_by_listener = overlay_state()
            end, { source_id = "test_keepout_order" })
            Placement.complete()
            assert.is_false(seen_by_listener, "deploy must never see the keep-out layer still up")
        end)

        -- Same path as the all-placed exit, reached the other way: husks
        -- auto-placed by the debug helper still routes through complete().
        it("drops them when the husk auto-placer finishes placement", function()
            stable_roll()
            Placement.activate({})
            State.placement.stage = "husks"
            State.husk_tray = { hk1 = {}, hk2 = {}, hk3 = {}, hk4 = {} }
            Placement.auto_place_husks()
            assert.are.equal("done", State.placement.stage)
            assert.is_false(overlay_state())
        end)

        it("drops them on reset() so no game inherits a stale overlay", function()
            stable_roll()
            Placement.activate({})
            Placement.reset()
            assert.is_false(overlay_state())
        end)

        it("no-ops without Bridge loaded (most specs run that way)", function()
            _G.Bridge = nil -- luacheck: ignore 122
            stable_roll()
            assert.has_no.errors(function()
                Placement.activate({})
                Placement.request_skip("player1")
                Placement.complete()
                Placement.reset()
            end)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B review -- the drop channel must stay shut across the D2 roll
    --
    -- `Placement.activate` is ASYNCHRONOUS: it runs reset() + tray capture +
    -- `set_terrain_count` (which already writes a terrain stage into
    -- `State.placement.stage`), then fires the two-player d20 roll, and only
    -- calls `Placement.start()` from the roll's callback. main.lua's drop
    -- router gates on `stage ~= "done"`, so for the whole width of that roll
    -- the channel was live -- with `turn` still at reset()'s seeded 1,
    -- `first_turn` unset and the tray pieces unlocked. Two reproduced
    -- outcomes:
    --   * drop -> roll lands -> Confirm: `start()` has nil'd `pending_drop`,
    --     so `confirm_pending()` early-returns and the tile sits unlocked on
    --     the battlefield, ABSENT from `State.terrain_pieces` and therefore
    --     invisible to every later terrain-spacing / husk keep-out / LoS /
    --     overlay check for the rest of the game;
    --   * drop -> Confirm -> roll lands: the piece registers, but `start()`
    --     then resets `_stage_placements`, so that player placed first no
    --     matter who won the roll (voiding D2) and the stage counter is off
    --     by one for the rest of the phase.
    --
    -- Both existing harnesses resolve the roll INLINE -- `Bidding._die_roll_fn`
    -- makes `roll_off` run `compare(fn(), fn())` synchronously, and
    -- `State._decision_auto_resolver` answers each prompt as it is raised --
    -- which collapses the window to ZERO width. That is exactly why no spec
    -- caught this. This block uses NEITHER hook and answers the two d20
    -- prompts by hand, after the drop attempt.
    -- =====================================================================
    describe("D2 roll window: the drop channel", function()
        local snapped
        local saved_get

        local function mk_obj(guid, x, z)
            return {
                getGUID = function()
                    return guid
                end,
                getPosition = function()
                    return { x = x, y = 1, z = z }
                end,
                setPositionSmooth = function() end,
                getRotation = function()
                    return { y = 0 }
                end,
                getBoundsNormalized = function()
                    return { size = { x = 2, y = 2, z = 2 } }
                end,
                setLock = function() end,
            }
        end

        before_each(function()
            -- Neither inline-resolve hook: the point of this block is to keep
            -- the roll PENDING across the drop attempt.
            Bidding._die_roll_fn = nil
            State._decision_auto_resolver = nil
            snapped = {}
            State.terrain_trays.player1 = {
                terrain_1 = { guid = "p1_piece", tray_pos = { -8, 1, -19 } },
            }
            State.terrain_trays.player2 = {
                terrain_1 = { guid = "p2_piece", tray_pos = { 8, 1, 19 } },
            }
            State.husk_tray = { husk_a = { position = { x = 20, y = 1, z = 0 }, rotation_y = 0 } }
            saved_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
                -- S263: each tray piece rests in its own slot (a piece left at
                -- the mat's centre is a stray, and blocks the other seat's drop).
                local home = ({ p1_piece = { -8, -19 }, p2_piece = { 8, 19 } })[g]
                local o = home and mk_obj(g, home[1], home[2]) or mk_obj(g, 0, 0)
                o.setPositionSmooth = function(pos)
                    snapped[g] = pos
                end
                return o
            end
        end)

        after_each(function()
            _G.getObjectFromGUID = saved_get -- luacheck: ignore 122
        end)

        ---Answer the two prompts `Bidding.roll_off` raises. Player 1 rolls
        ---first, so a high-then-low pair makes player1 the roll winner.
        local function land_the_rolls(r1, r2)
            State.resolve_decision(r1 or 17)
            State.resolve_decision(r2 or 4)
        end

        it("leaves the d20 prompt unanswered -- the window is real", function()
            Placement.activate({})
            assert.is_not_nil(State.pending_decision, "activate() must return with the roll still in flight")
            assert.are.equal("setup_bid_tiebreak_roll", State.pending_decision.type)
            assert.is_nil(State.placement.first_turn)
        end)

        it("refuses a terrain drop while the roll is still pending", function()
            Placement.activate({})
            local handled = Placement._handle_drop(mk_obj("p1_piece", 0, 0))
            assert.is_true(handled, "the refusal must consume the drop, not fall through to other routers")
            assert.is_nil(State.placement.pending_drop)
            assert.are.equal(0, #State.terrain_pieces)
        end)

        it("sends the refused terrain piece back to its tray", function()
            Placement.activate({})
            Placement._handle_drop(mk_obj("p1_piece", 0, 0))
            assert.is_not_nil(snapped["p1_piece"], "a refused piece must not be left standing on the battlefield")
        end)

        it("refuses a HUSK drop while the roll is still pending", function()
            Placement.activate({})
            local handled = Placement._handle_drop(mk_obj("husk_a", 0, 0))
            assert.is_true(handled)
            assert.is_nil(State.placement.pending_drop)
            assert.is_not_nil(snapped["husk_a"])
        end)

        it("leaves no orphan tile that later checks cannot see", function()
            Placement.activate({})
            Placement._handle_drop(mk_obj("p1_piece", 0, 0))
            land_the_rolls()
            Placement.confirm_pending()
            assert.are.equal(0, #State.terrain_pieces)
            assert.is_not_nil(snapped["p1_piece"], "the tile has to be off the mat, not merely unregistered")
        end)

        it("does not let a pre-roll drop steal the first placement from the roll winner", function()
            Placement.activate({})
            Placement._handle_drop(mk_obj("p1_piece", 0, 0))
            Placement.confirm_pending()
            land_the_rolls(4, 17) -- player2 wins
            assert.are.equal(2, State.placement.first_turn)
            assert.are.equal(0, #State.terrain_pieces, "player1 must not bank a piece before the roll lands")
            assert.are.equal(2, State.placement.turn)
            assert.are.equal(0, State.placement._stage_placements)
        end)

        it("accepts the same drop once both rolls have landed", function()
            Placement.activate({})
            land_the_rolls()
            assert.is_nil(State.pending_decision)
            assert.are.equal(1, State.placement.first_turn)
            assert.is_true(State.placement._drops_open)
            local handled = Placement._handle_drop(mk_obj("p1_piece", 0, 0))
            assert.is_true(handled)
            assert.is_not_nil(State.placement.pending_drop)
            assert.are.equal("terrain", State.placement.pending_drop.kind)
        end)

        -- SHOULD-FIX: the husk branch of `_handle_drop` carried only the
        -- battlefield-envelope early-out, with no stage check -- so all four
        -- husks could go down during any terrain sub-stage (and during the
        -- roll window above).
        it("refuses a husk dropped during a terrain sub-stage", function()
            Placement.activate({})
            land_the_rolls()
            assert.are.equal(Placement.STAGES[1], State.placement.stage)
            local handled = Placement._handle_drop(mk_obj("husk_a", 0, 0))
            assert.is_true(handled)
            assert.is_nil(State.placement.pending_drop)
            assert.is_not_nil(snapped["husk_a"])
        end)

        it("accepts that same husk once the husks stage is reached", function()
            Placement.activate({})
            land_the_rolls()
            State.placement.stage = "husks"
            local handled = Placement._handle_drop(mk_obj("husk_a", 0, 0))
            assert.is_true(handled)
            assert.is_not_nil(State.placement.pending_drop)
            assert.are.equal("husk", State.placement.pending_drop.kind)
        end)
    end)

    -- =====================================================================
    -- S25 Stage B review -- reload INSIDE the D2 roll window
    --
    -- `_drops_open` lives in `State.placement`, which state.lua deep-copies
    -- wholesale, so it survives save/load with no serializer change. That is
    -- what makes a reload after `start()` come back correctly OPEN -- and it
    -- is also what makes a reload DURING the roll come back shut with nothing
    -- left to open it: `State.pending_decision` is never serialized, so the
    -- d20 prompt whose callback would have run `start()` is gone.
    -- `rehydrate_after_reload` is the recovery, called from main.lua's onLoad.
    -- =====================================================================
    describe("rehydrate_after_reload", function()
        local calls

        before_each(function()
            Bidding._die_roll_fn = nil
            State._decision_auto_resolver = nil
            calls = {}
            _G.Bridge = { -- luacheck: ignore 122
                show_placement_keepout_zones = function(active)
                    table.insert(calls, active and true or false)
                end,
            }
        end)

        ---Round-trip State through the serializer and drop the (never
        ---serialized) pending decision, exactly as a TTS reload does.
        local function reload()
            local data = State.serialize()
            State.placement = nil
            State.pending_decision = nil
            State.deserialize(data)
        end

        it("_drops_open survives a serialize/deserialize round trip", function()
            Placement.start()
            assert.is_true(State.placement._drops_open)
            reload()
            assert.is_true(State.placement._drops_open)
        end)

        it("a save written inside the roll window comes back with the channel shut", function()
            State.terrain_trays.player1 = { terrain_1 = { guid = "p1_piece", tray_pos = { -8, 1, -19 } } }
            Placement.activate({})
            reload()
            assert.is_falsy(State.placement._drops_open)
        end)

        it("re-runs the roll so the channel cannot latch shut forever", function()
            State.terrain_trays.player1 = { terrain_1 = { guid = "p1_piece", tray_pos = { -8, 1, -19 } } }
            Placement.activate({})
            reload()

            assert.is_true(Placement.rehydrate_after_reload())
            assert.is_not_nil(State.pending_decision, "the lost d20 prompt has to be re-raised")
            assert.are.equal("setup_bid_tiebreak_roll", State.pending_decision.type)
            State.resolve_decision(17)
            State.resolve_decision(4)
            assert.is_true(State.placement._drops_open)
        end)

        it("leaves an already-open channel open and does not re-roll", function()
            Placement.start()
            State.placement._activated = true
            reload()

            assert.is_true(Placement.rehydrate_after_reload())
            assert.is_true(State.placement._drops_open)
            assert.is_nil(State.pending_decision, "a placement already under way must not be re-rolled")
        end)

        it("re-raises the four-corner keep-out overlay", function()
            Placement.start()
            State.placement._activated = true
            reload()
            calls = {}
            Placement.rehydrate_after_reload()
            assert.is_true(calls[#calls], "reload must put the four 6-inch corner keep-outs back on screen")
        end)

        it("is a no-op once placement is done", function()
            Placement.complete()
            calls = {}
            assert.is_false(Placement.rehydrate_after_reload())
            assert.are.equal(0, #calls)
            assert.is_nil(State.pending_decision)
        end)

        it("is a no-op when placement was never activated", function()
            assert.is_falsy(State.placement._activated)
            assert.is_false(Placement.rehydrate_after_reload())
            assert.are.equal(0, #calls)
        end)

        it("degrades to a direct start() in a Bidding-less build", function()
            local saved = _G.Bidding
            _G.Bidding = nil -- luacheck: ignore 122
            State.placement._activated = true
            State.placement.stage = "terrain_1"
            State.placement._drops_open = false
            Placement.rehydrate_after_reload()
            _G.Bidding = saved -- luacheck: ignore 122
            assert.is_true(State.placement._drops_open)
        end)
    end)

    -- =====================================================================
    -- Deployment keep-out HATCH (2026-08-09 live-verification finding)
    --
    -- The four corner keep-outs used to be ONE thin amber polyline each, and
    -- the player read them as "someone's territory" rather than "forbidden
    -- ground". The mod's own terrain art marks impassable regions with a grey
    -- wash + red diagonal stripes; these tests pin the same visual language.
    --
    -- The assertion that matters is the CLIPPING CONTRACT: every stripe
    -- endpoint must lie inside the quarter-disc. TTS vector lines have no
    -- fill, so the hatch is a set of straight chords that each have to be cut
    -- against a circle, two quadrant half-planes and the battlefield tile --
    -- six half-planes, any one of which is easy to drop. A stripe that
    -- escapes paints "forbidden" over ground that is perfectly legal, which
    -- is the same class of lie as the pre-D10 overlay that omitted short
    -- terrain (see "husk-stage keep-out lines" above).
    --
    -- The geometry is re-derived here rather than imported from the engine on
    -- purpose: a spec that asks the implementation what a quarter-disc is
    -- cannot catch the implementation being wrong about it.
    -- =====================================================================
    describe("deployment keep-out hatch", function()
        local EPS = 1e-6
        local R = Config.DEPLOYMENT_ZONE_RADIUS

        ---Signs of the two axes that point from a corner into the battlefield.
        local function inward(cx, cz)
            return (cx > 0) and -1 or 1, (cz > 0) and -1 or 1
        end

        ---Split a hatch line set into its boundary arc(s), its red stripes and
        ---its grey wash. A chord is a straight segment (exactly 2 points); the
        ---arc is the only polyline with more. The two chord FIELDS are told
        ---apart by colour, not by index, because the emission order is itself
        ---under test ("emits the wash BEFORE the red stripes" below) and a
        ---helper that assumed an order could not measure it.
        ---@return table[] arcs, table[] stripes (red), table[] wash (grey)
        local function split(lines)
            local arcs, stripes, wash = {}, {}, {}
            for _, ln in ipairs(lines) do
                if #ln.points ~= 2 then
                    table.insert(arcs, ln)
                elseif ln.color[1] > ln.color[2] + 0.3 then
                    table.insert(stripes, ln)
                else
                    table.insert(wash, ln)
                end
            end
            return arcs, stripes, wash
        end

        ---Every straight chord, both fields, in emission order. The clipping
        ---contract binds the wash exactly as hard as it binds the stripes --
        ---harder, in fact, since the wash is the thing that covers area -- so
        ---the clip tests below walk this rather than one field.
        local function chords(lines)
            local out = {}
            for _, ln in ipairs(lines) do
                if #ln.points == 2 then
                    table.insert(out, ln)
                end
            end
            return out
        end

        ---Unit direction of a straight chord, in the XZ plane.
        local function chord_dir(ln)
            local a, b = ln.points[1], ln.points[2]
            local dx, dz = b[1] - a[1], b[3] - a[3]
            local len = math.sqrt(dx * dx + dz * dz)
            return dx / len, dz / len
        end

        it("emits the boundary arc AND more than one interior stripe", function()
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local lines = Placement.build_keepout_hatch(corner[1], corner[3], R)
            local arcs, stripes = split(lines)
            assert.are.equal(1, #arcs, "the crisp boundary arc must survive the hatch")
            assert.is_true(#stripes > 1, "a single chord is not a hatch; got " .. #stripes)
        end)

        -- The boundary arc is struck from Bridge's corner geometry -- the same
        -- helper the post-bid seat arcs use -- so this file has to pin the arc
        -- and not just the stripes. Measured: with the quadrant rule broken,
        -- every one of the 25 arc points clamps onto the tile corner and the
        -- arc collapses to a dot, while the stripe tests above stay green
        -- (their `>= -EPS` inward checks pass trivially at dx = dz = 0). That
        -- mutant survived this file until this test existed.
        it("sweeps its boundary arc INTO the battlefield", function()
            local b = Config.BATTLEFIELD_BOUNDS
            for zone_id, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
                local cx, cz = corner[1], corner[3]
                local ix, iz = inward(cx, cz)
                local arcs = split(Placement.build_keepout_hatch(cx, cz, R))
                assert.are.equal(1, #arcs, "zone " .. zone_id .. " drew no boundary arc")
                local interior = 0
                for _, p in ipairs(arcs[1].points) do
                    local dx, dz = p[1] - cx, p[3] - cz
                    assert.is_true(
                        dx * dx + dz * dz <= R * R + EPS,
                        "zone " .. zone_id .. "'s arc leaves the " .. R .. '" zone'
                    )
                    local inside_tile = p[1] > b.min_x and p[1] < b.max_x and p[3] > b.min_z and p[3] < b.max_z
                    if inside_tile and dx * ix > 0 and dz * iz > 0 then
                        interior = interior + 1
                    end
                end
                assert.is_true(
                    interior > 0,
                    "zone "
                        .. zone_id
                        .. "'s boundary arc never enters the battlefield -- it swept "
                        .. "away from the board and clamped flat onto the corner, leaving "
                        .. "a keep-out with no visible edge"
                )
            end
        end)

        it("clips every stripe endpoint to the quarter-disc", function()
            for zone_id, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
                local cx, cz = corner[1], corner[3]
                local ix, iz = inward(cx, cz)
                local stripes = chords(Placement.build_keepout_hatch(cx, cz, R))
                assert.is_true(#stripes > 1, "zone " .. zone_id .. " drew no hatch")
                for i, ln in ipairs(stripes) do
                    for j, p in ipairs(ln.points) do
                        local dx, dz = p[1] - cx, p[3] - cz
                        local where = "zone " .. zone_id .. " stripe " .. i .. " point " .. j
                        assert.is_true(
                            dx * dx + dz * dz <= R * R + EPS,
                            where
                                .. " is "
                                .. string.format("%.3f", math.sqrt(dx * dx + dz * dz))
                                .. '" from the'
                                .. " corner, outside the "
                                .. R
                                .. '" zone'
                        )
                        assert.is_true(dx * ix >= -EPS, where .. " is on the wrong side of the corner in x")
                        assert.is_true(dz * iz >= -EPS, where .. " is on the wrong side of the corner in z")
                    end
                end
            end
        end)

        -- The test above is NOT enough on its own, and finding that out cost a
        -- mutation run: with the corners sitting exactly ON the tile corners
        -- (S25 moved them from +/-15.7 to +/-15), the tile clip and the
        -- quadrant clip are the SAME four half-planes. Deleting both quadrant
        -- constraints from the builder left that test green. Two clips that
        -- coincide under today's numbers are one clip with a spare -- so this
        -- test hands the builder bounds that cannot bind, leaving the quadrant
        -- edges as the only thing holding the wedge shape.
        it("clips to the quadrant even where the tile edge does not", function()
            local wide = { min_x = -1e3, max_x = 1e3, min_z = -1e3, max_z = 1e3 }
            for _, corner in ipairs({ { 9, 9 }, { -9, 9 }, { 9, -9 }, { -9, -9 } }) do
                local cx, cz = corner[1], corner[2]
                local ix, iz = inward(cx, cz)
                local stripes = chords(Placement.build_keepout_hatch(cx, cz, R, { bounds = wide }))
                assert.is_true(#stripes > 1, "corner (" .. cx .. "," .. cz .. ") drew no hatch")
                for i, ln in ipairs(stripes) do
                    for j, p in ipairs(ln.points) do
                        local dx, dz = p[1] - cx, p[3] - cz
                        local where = "corner (" .. cx .. "," .. cz .. ") stripe " .. i .. " point " .. j
                        assert.is_true(dx * dx + dz * dz <= R * R + EPS, where .. " escaped the disc")
                        assert.is_true(dx * ix >= -EPS, where .. " spilled into the next quadrant in x")
                        assert.is_true(dz * iz >= -EPS, where .. " spilled into the next quadrant in z")
                    end
                end
            end
        end)

        -- Symmetrically: pin the tile clip where it is the only thing binding.
        -- Corners anchored OUTSIDE the tile is not hypothetical -- it is what
        -- shipped until S25 -- and there the disc overhangs the board on two
        -- sides, so stripes have to be cut at the edge or they hang in space.
        it("clips every stripe endpoint to the battlefield tile", function()
            local b = Config.BATTLEFIELD_BOUNDS
            local overhang = 0.7
            for _, sx in ipairs({ 1, -1 }) do
                for _, sz in ipairs({ 1, -1 }) do
                    local cx = sx * (b.max_x + overhang)
                    local cz = sz * (b.max_z + overhang)
                    local stripes = chords(Placement.build_keepout_hatch(cx, cz, R))
                    assert.is_true(#stripes > 1, "corner (" .. cx .. "," .. cz .. ") drew no hatch")
                    for i, ln in ipairs(stripes) do
                        for _, p in ipairs(ln.points) do
                            local where = "corner (" .. cx .. "," .. cz .. ") stripe " .. i
                            assert.is_true(
                                p[1] >= b.min_x - EPS and p[1] <= b.max_x + EPS,
                                where .. " leaves the tile in x at " .. string.format("%.3f", p[1])
                            )
                            assert.is_true(
                                p[3] >= b.min_z - EPS and p[3] <= b.max_z + EPS,
                                where .. " leaves the tile in z at " .. string.format("%.3f", p[3])
                            )
                        end
                    end
                end
            end
        end)

        it("keeps the stripe count coarse enough to read as hatching", function()
            -- One global line set holds EVERY overlay, so the corner layer has
            -- to stay cheap. Lower bound: fewer than 4 stripes per corner
            -- reads as stray lines, not a fill. The wash is allowed to be
            -- denser than the stripes -- that is what makes it a wash -- but
            -- it is the single largest consumer of the shared line set, so it
            -- carries a ceiling of its own. Measured at the shipped tuning:
            -- 11/11/15/15 wash + 9/9/6/6 stripes + 4 arcs = 86 lines.
            local total = 0
            for _, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
                local arcs, stripes, wash = split(Placement.build_keepout_hatch(corner[1], corner[3], R))
                assert.is_true(#stripes >= 4, "too sparse to read as a fill: " .. #stripes)
                assert.is_true(#stripes <= 16, "too dense; it will blob at table zoom: " .. #stripes)
                assert.is_true(#wash <= 24, "wash is over its share of the global line set: " .. #wash)
                total = total + #arcs + #stripes + #wash
            end
            assert.is_true(total <= 100, "corner layer costs " .. total .. " lines")
        end)

        it("stripes and arc use different colours (red hatch on a grey edge)", function()
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local arcs, stripes = split(Placement.build_keepout_hatch(corner[1], corner[3], R))
            local arc_c, hatch_c = arcs[1].color, stripes[1].color
            assert.is_true(hatch_c[1] > hatch_c[2] + 0.3, "hatch must read as red")
            assert.is_true(
                math.abs(arc_c[1] - arc_c[2]) < 0.1 and math.abs(arc_c[2] - arc_c[3]) < 0.1,
                "arc must be grey"
            )
        end)

        -- ------------------------------------------------------------------
        -- The dark grey wash (2026-08-10 live-verification finding)
        --
        -- "They are better, but the whole area should be tinted dark grey" /
        -- "the opacity of the stripes and greyed area should be higher, now
        -- they are too translucent". The arc + sparse red diagonals read as a
        -- marked-up area, not as blocked ground.
        --
        -- TTS vector lines have no fill, so the tint is a SECOND hatch field
        -- of dark grey lines laid tight enough that adjacent lines touch. That
        -- makes three things load-bearing, and each has a test below:
        --   * the wash is clipped exactly as hard as the stripes (it covers
        --     area, so an escaped wash line is a much bigger lie than an
        --     escaped stripe) -- pinned by the shared `chords()` clip tests;
        --   * adjacent wash lines actually ABUT, or the "fill" is corduroy;
        --   * the wash is emitted first and drawn lower, or it paints over
        --     the stripes it is supposed to sit under.
        -- ------------------------------------------------------------------
        it("fills the wedge with a dark grey wash, not just stripes on bare board", function()
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local _, stripes, wash = split(Placement.build_keepout_hatch(corner[1], corner[3], R))
            assert.is_true(
                #wash > #stripes,
                "the wash has to be denser than the stripes it sits under, or it is "
                    .. "just more stripes; got "
                    .. #wash
                    .. " grey vs "
                    .. #stripes
                    .. " red"
            )
            local c = wash[1].color
            assert.is_true(
                c[1] < 0.35 and c[2] < 0.35 and c[3] < 0.35,
                "the wash must read as DARK grey; got " .. string.format("%.2f/%.2f/%.2f", c[1], c[2], c[3])
            )
            assert.is_true(
                math.abs(c[1] - c[2]) < 0.1 and math.abs(c[2] - c[3]) < 0.1,
                "the wash must be neutral grey, not a tinted colour"
            )
            assert.is_true(
                (c[4] or 1) >= 0.7,
                "wash alpha " .. tostring(c[4]) .. " is still translucent -- the table asked for MORE opacity"
            )
        end)

        it("raises the stripe opacity so the red still reads on top of the wash", function()
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local arcs, stripes = split(Placement.build_keepout_hatch(corner[1], corner[3], R))
            -- A 0.5-alpha red over a 0.75-alpha dark grey composites to a
            -- muddy maroon; the stripes have to stay saturated ON the wash.
            assert.is_true(
                (stripes[1].color[4] or 1) >= 0.85,
                "stripe alpha " .. tostring(stripes[1].color[4]) .. " will be swallowed by the wash under it"
            )
            assert.is_true(
                (arcs[1].color[4] or 1) >= 0.9,
                "the boundary is where legality flips -- it gets the crispest edge in the layer"
            )
        end)

        it("lays the wash lines close enough to touch, so the area reads as a fill", function()
            -- Thickness buys spacing: two ribbons of width T whose centrelines
            -- are T apart share an edge and leave no board showing between
            -- them. Measure the real centre-to-centre gap out of the emitted
            -- geometry rather than trusting the constant.
            for zone_id, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
                local cx, cz = corner[1], corner[3]
                local _, _, wash = split(Placement.build_keepout_hatch(cx, cz, R))
                assert.is_true(#wash >= 2, "zone " .. zone_id .. " drew no wash")
                local dx, dz = chord_dir(wash[1])
                local nx, nz = -dz, dx
                local offsets = {}
                for _, ln in ipairs(wash) do
                    table.insert(offsets, (ln.points[1][1] - cx) * nx + (ln.points[1][3] - cz) * nz)
                end
                table.sort(offsets)
                local gap = math.huge
                for i = 2, #offsets do
                    local g = offsets[i] - offsets[i - 1]
                    if g > 1e-6 and g < gap then
                        gap = g
                    end
                end
                assert.is_true(gap < math.huge, "zone " .. zone_id .. "'s wash lines all sit on one offset")
                assert.is_true(
                    wash[1].thickness >= gap - EPS,
                    "zone "
                        .. zone_id
                        .. ": wash lines are "
                        .. string.format("%.3f", gap)
                        .. '" apart but only '
                        .. string.format("%.3f", wash[1].thickness)
                        .. '" thick -- board shows through, so it reads as corduroy, not a wash'
                )
            end
        end)

        it("runs the wash ACROSS the red stripes", function()
            -- Two hatch fields in the SAME direction just look like one badly
            -- spaced field. Perpendicular fields read as stripes ON a tint.
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local _, stripes, wash = split(Placement.build_keepout_hatch(corner[1], corner[3], R))
            assert.is_true(#wash > 0, "no wash emitted")
            local rx, rz = chord_dir(stripes[1])
            local wx, wz = chord_dir(wash[1])
            assert.is_true(
                math.abs(rx * wx + rz * wz) < 0.2,
                "wash and stripes run "
                    .. string.format("%.0f", math.deg(math.acos(math.min(1, math.abs(rx * wx + rz * wz)))))
                    .. " degrees apart -- they will merge into one muddled direction"
            )
        end)

        it("emits the wash BEFORE the red stripes so the stripes draw on top", function()
            -- TTS draws one global line set in array order, so "under" is
            -- purely an ordering fact. The y values back it up: the wash sits
            -- lower than the stripes, and both clear the mat and terrain tops
            -- at y = 1.15 so nothing z-fights.
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local lines = Placement.build_keepout_hatch(corner[1], corner[3], R)
            local last_wash, first_red
            for i, ln in ipairs(lines) do
                if #ln.points == 2 then
                    if ln.color[1] > ln.color[2] + 0.3 then
                        first_red = first_red or i
                    else
                        last_wash = i
                    end
                end
            end
            assert.is_not_nil(last_wash, "no wash emitted")
            assert.is_not_nil(first_red, "no red stripes emitted")
            assert.is_true(
                last_wash < first_red,
                "wash line " .. last_wash .. " is emitted after red stripe " .. first_red .. " -- it will paint over it"
            )

            local _, stripes, wash = split(lines)
            assert.is_true(
                wash[1].points[1][2] < stripes[1].points[1][2],
                "the wash must hang below the stripes: wash y="
                    .. wash[1].points[1][2]
                    .. " stripes y="
                    .. stripes[1].points[1][2]
            )
            assert.is_true(wash[1].points[1][2] > 1.15 + EPS, "the wash would z-fight the mat / terrain tops at y=1.15")
        end)

        describe("render wiring", function()
            -- Drive the REAL Bridge into the pre-bid state rather than
            -- swapping a stub table in: `build_keepout_hatch` strikes its arc
            -- from Bridge's corner geometry, so a stub Bridge would satisfy
            -- the gate while quietly removing the thing under test.
            -- _tts_mock.restore() puts both fields back after each test.
            before_each(function()
                Bridge._placement_keepout_zones_visible = true -- luacheck: ignore 122
                Bridge._zone_id_for = function() -- luacheck: ignore 122
                    return nil
                end
            end)

            it("rides the whole placement window, not just the drag", function()
                Placement._keepout_visible = false
                Placement._halos_visible = false
                local lines = Placement._render_active_lines()
                assert.is_true(#lines >= 4 * 5, "expected four hatched corners; got " .. #lines .. " lines")
            end)

            it("yields the moment a deployment zone is assigned", function()
                Bridge._zone_id_for = function(player_key) -- luacheck: ignore 122
                    return player_key == "player1" and 1 or nil
                end
                assert.are.equal(0, #Placement._render_active_lines())
            end)

            it("draws nothing while Bridge's keep-out layer is down", function()
                Bridge._placement_keepout_zones_visible = false -- luacheck: ignore 122
                assert.are.equal(0, #Placement._render_active_lines())
            end)
        end)
    end)
end)
