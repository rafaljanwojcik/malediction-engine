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
require("terrain")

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

describe("Terrain", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Terrain.reset()
    end)

    -- Helper: create a unit with skills registered
    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- Helper: set up activation for a unit
    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    -- =========================================================
    -- Core: registration and queries
    -- =========================================================

    describe("register_terrain", function()
        it("adds terrain piece to State.terrain_pieces", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                owner = "player1",
                position = { 5, 0, 5 },
            })
            assert.equals(1, #State.terrain_pieces)
            assert.equals("t1", State.terrain_pieces[1].guid)
            assert.equals("Starcast Halls", State.terrain_pieces[1].card_name)
        end)

        it("looks up skills from CARD_DB when not provided", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 5, 0, 5 },
            })
            -- Starcast Halls has Arcane 1
            assert.equals(1, #State.terrain_pieces[1].skills)
            assert.equals("Arcane", State.terrain_pieces[1].skills[1].name)
        end)

        it("uses provided skills over CARD_DB", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 5, 0, 5 },
                skills = { { name = "Boosting", level = 1 } },
            })
            assert.equals("Boosting", State.terrain_pieces[1].skills[1].name)
        end)

        it("synthesises a default-sized footprint when no size given", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test Terrain",
                position = { 0, 0, 0 },
                skills = {},
            })
            local entry = State.terrain_pieces[1]
            assert.is_not_nil(entry.footprint)
            assert.is_not_nil(entry.footprint.polygons)
        end)

        it("size=large produces a larger footprint than size=small", function()
            Terrain.register_terrain({
                guid = "tL",
                card_name = "Test",
                position = { 0, 0, 0 },
                size = "large",
                skills = {},
            })
            Terrain.register_terrain({
                guid = "tS",
                card_name = "Test",
                position = { 30, 0, 30 },
                size = "small",
                skills = {},
            })
            local large = State.terrain_pieces[1]
            local small = State.terrain_pieces[2]
            local large_extent = large.footprint.bounds.max_x - large.footprint.bounds.min_x
            local small_extent = small.footprint.bounds.max_x - small.footprint.bounds.min_x
            assert.is_true(large_extent > small_extent)
        end)

        it("explicit radius produces a footprint sized to that radius", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 0, 0, 0 },
                radius = 5,
                skills = {},
            })
            local entry = State.terrain_pieces[1]
            assert.equals(5, entry.radius)
            local b = entry.footprint.bounds
            local extent = b.max_x - b.min_x
            assert.is_true(math.abs(extent - 2 * Movement.to_tts(5)) < 1e-6)
        end)

        it("derives a footprint from TTS object bounds when available", function()
            local original_get = getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "tts_terrain" then
                    return {
                        guid = guid,
                        getBoundsNormalized = function()
                            return { size = { x = 10, y = 1, z = 8 }, center = { x = 0, y = 0, z = 0 } }
                        end,
                        getRotation = function()
                            return { x = 0, y = 0, z = 0 }
                        end,
                    }
                end
                return original_get(guid)
            end

            Terrain.register_terrain({
                guid = "tts_terrain",
                card_name = "Test",
                position = { 0, 0, 0 },
                skills = {},
            })

            local entry = State.terrain_pieces[1]
            local b = entry.footprint.bounds
            assert.is_true(math.abs((b.max_x - b.min_x) - 10) < 1e-6)
            assert.is_true(math.abs((b.max_z - b.min_z) - 8) < 1e-6)

            _G.getObjectFromGUID = original_get
        end)

        it("stores a polygon footprint whenever it registers a piece", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                owner = "player1",
                position = { 0, 0, 0 },
                size = "medium",
                skills = {},
            })
            local entry = State.terrain_pieces[1]
            assert.is_not_nil(entry.footprint)
            assert.is_not_nil(entry.footprint.polygons)
            assert.is_not_nil(entry.footprint.bounds)
        end)
    end)

    describe("is_on_terrain (polygon-aware)", function()
        it("returns false for a unit inside the OBB but outside the polygon", function()
            local fp = Geometry.make_footprint({
                { { 0, 0 }, { 4, 0 }, { 4, 2 }, { 2, 2 }, { 2, 4 }, { 0, 4 } },
            }, { 2, 2 }, 0)
            Terrain.register_terrain({
                guid = "tL",
                card_name = "Test L",
                owner = "player1",
                position = { 2, 0, 2 },
                footprint = fp,
                skills = {},
            })
            local entry = State.terrain_pieces[1]
            local uid = State.add_test_unit({ position = { 3, 0, 3 }, base_radius = 0.4 })
            assert.is_false(Terrain.is_on_terrain(uid, entry))
        end)
    end)

    describe("is_on_terrain", function()
        it("returns true when unit is within terrain radius", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 5, 0, 5 },
                radius = 3,
                skills = {},
            })
            local uid = make_unit({ unit_id = "u1", position = { 5, 1, 5 } })
            assert.is_true(Terrain.is_on_terrain(uid, State.terrain_pieces[1]))
        end)

        it("returns true at terrain edge", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 0, 0, 0 },
                radius = 3,
                skills = {},
            })
            -- At exactly radius distance (using to_tts conversion)
            local r = Movement.to_tts(3)
            local uid = make_unit({ unit_id = "u1", position = { r, 1, 0 } })
            assert.is_true(Terrain.is_on_terrain(uid, State.terrain_pieces[1]))
        end)

        it("returns false when unit is outside radius", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 0, 0, 0 },
                radius = 3,
                skills = {},
            })
            local r = Movement.to_tts(3) + 1
            local uid = make_unit({ unit_id = "u1", position = { r, 1, 0 } })
            assert.is_false(Terrain.is_on_terrain(uid, State.terrain_pieces[1]))
        end)

        it("returns false for nonexistent unit", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 0, 0, 0 },
                radius = 3,
                skills = {},
            })
            assert.is_false(Terrain.is_on_terrain("nonexistent", State.terrain_pieces[1]))
        end)

        -- Positions can come in two shapes: the array form {x, y, z} that
        -- normal moves and (as of A3, S22 carry-over) forced moves store, or
        -- the keyed form {x=, y=, z=} a live TTS getPosition() result (or
        -- any other external caller) can still hand in. Reading only the
        -- array indices yields {nil, nil} and throws in
        -- Geometry.circle_overlaps_footprint.
        it("handles the keyed {x,y,z} position shape written by forced moves", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 5, 0, 5 },
                radius = 3,
                skills = {},
            })
            local uid = make_unit({ unit_id = "u1", position = { 5, 1, 5 } })
            State.units[uid].position = { x = 5, y = 1, z = 5 }
            assert.is_true(Terrain.is_on_terrain(uid, State.terrain_pieces[1]))

            State.units[uid].position = { x = 500, y = 1, z = 500 }
            assert.is_false(Terrain.is_on_terrain(uid, State.terrain_pieces[1]))
        end)
    end)

    describe("get_terrain_at", function()
        it("returns all terrain pieces a unit overlaps", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test1",
                position = { 0, 0, 0 },
                radius = 3,
                skills = {},
            })
            Terrain.register_terrain({
                guid = "t2",
                card_name = "Test2",
                position = { 2, 0, 0 },
                radius = 3,
                skills = {},
            })
            local uid = make_unit({ unit_id = "u1", position = { 1, 1, 0 } })
            local terrains = Terrain.get_terrain_at(uid)
            assert.equals(2, #terrains)
        end)

        it("returns empty for unit not on any terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 100, 0, 100 },
                radius = 1,
                skills = {},
            })
            local uid = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local terrains = Terrain.get_terrain_at(uid)
            assert.equals(0, #terrains)
        end)
    end)

    describe("segment_blocked_by_region", function()
        local function _square_fp(cx, cz, half)
            return Geometry.make_footprint({
                {
                    { cx - half, cz - half },
                    { cx + half, cz - half },
                    { cx + half, cz + half },
                    { cx - half, cz + half },
                },
            }, { cx, cz }, 0)
        end

        local function _square_region(kind, cx, cz, half)
            return {
                kind = kind,
                polygon = {
                    { cx - half, cz - half },
                    { cx + half, cz - half },
                    { cx + half, cz + half },
                    { cx - half, cz + half },
                },
            }
        end

        it("returns blocked + entry when a tall region polygon crosses the segment", function()
            Terrain.register_terrain({
                guid = "wall",
                card_name = "Test",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 1),
                regions = { _square_region("tall", 5, 0, 1) },
                skills = {},
            })
            local blocked, entry = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true })
            assert.is_true(blocked)
            assert.is_not_nil(entry)
            assert.equals("wall", entry.guid)
        end)

        it("returns false when the only region in path is `short` and only `tall` is requested", function()
            Terrain.register_terrain({
                guid = "rock",
                card_name = "Test",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 1),
                regions = { _square_region("short", 5, 0, 1) },
                skills = {},
            })
            local blocked = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true })
            assert.is_false(blocked)
        end)

        it("returns blocked when `short` region is in path and both kinds are requested", function()
            Terrain.register_terrain({
                guid = "rock",
                card_name = "Test",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 1),
                regions = { _square_region("short", 5, 0, 1) },
                skills = {},
            })
            local blocked = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true, short = true })
            assert.is_true(blocked)
        end)

        it("returns false when piece has no regions (unauthored / pass-through)", function()
            Terrain.register_terrain({
                guid = "unknown",
                card_name = "Test",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 1),
                skills = {},
            })
            local blocked = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true, short = true })
            assert.is_false(blocked)
        end)

        it("does not block when ORIGIN sits inside the region (unit moving out)", function()
            Terrain.register_terrain({
                guid = "platform",
                card_name = "Test",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 2),
                regions = { _square_region("tall", 5, 0, 2) },
                skills = {},
            })
            -- Origin at (5, 0) is inside the region → unit can leave.
            local blocked = Terrain.segment_blocked_by_region({ 5, 1, 0 }, { 20, 1, 0 }, { tall = true })
            assert.is_false(blocked)
        end)

        it("BLOCKS when DESTINATION sits inside the region (unit moving into it)", function()
            Terrain.register_terrain({
                guid = "platform",
                card_name = "Test",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 2),
                regions = { _square_region("tall", 5, 0, 2) },
                skills = {},
            })
            -- Origin outside, destination at (5, 0) inside the region → blocked.
            local blocked = Terrain.segment_blocked_by_region({ 20, 1, 0 }, { 5, 1, 0 }, { tall = true })
            assert.is_true(blocked)
        end)
    end)

    describe("synthetic regions from tag_kind", function()
        local function _square_fp(cx, cz, half)
            return Geometry.make_footprint({
                {
                    { cx - half, cz - half },
                    { cx + half, cz - half },
                    { cx + half, cz + half },
                    { cx - half, cz + half },
                },
            }, { cx, cz }, 0)
        end

        it("tag_kind='tall' synthesises a tall region covering the full footprint", function()
            Terrain.register_terrain({
                guid = "wall",
                card_name = "Untagged",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 1),
                tag_kind = "tall",
                skills = {},
            })
            local entry = State.terrain_pieces[1]
            assert.equals(1, #entry.regions)
            assert.equals("tall", entry.regions[1].kind)
            local blocked = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true })
            assert.is_true(blocked)
        end)

        it("tag_kind='short' synthesises a short region (does not block tall-only checks)", function()
            Terrain.register_terrain({
                guid = "rock",
                card_name = "Untagged",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 1),
                tag_kind = "short",
                skills = {},
            })
            local blocked = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true })
            assert.is_false(blocked)
            blocked = Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true, short = true })
            assert.is_true(blocked)
        end)

        it("no tag_kind and no card-DB regions → empty regions list (pass-through)", function()
            Terrain.register_terrain({
                guid = "plain",
                card_name = "Untagged",
                position = { 5, 0, 0 },
                footprint = _square_fp(5, 0, 1),
                skills = {},
            })
            local entry = State.terrain_pieces[1]
            assert.equals(0, #entry.regions)
        end)
    end)

    describe("get_terrain_with_skill", function()
        it("returns terrain entry with matching skill", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Arcane", level = 1 } },
            })
            local uid = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local entry = Terrain.get_terrain_with_skill(uid, "Arcane")
            assert.is_not_nil(entry)
            assert.equals("t1", entry.guid)
        end)

        it("returns nil when skill not present on terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Boosting", level = 1 } },
            })
            local uid = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local entry = Terrain.get_terrain_with_skill(uid, "Arcane")
            assert.is_nil(entry)
        end)

        it("returns nil when unit not on terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Test",
                position = { 100, 0, 100 },
                radius = 1,
                skills = { { name = "Arcane", level = 1 } },
            })
            local uid = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local entry = Terrain.get_terrain_with_skill(uid, "Arcane")
            assert.is_nil(entry)
        end)
    end)

    -- =========================================================
    -- Terrain serialization
    -- =========================================================

    describe("serialization", function()
        it("terrain_pieces survive serialize/deserialize round-trip", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 5, 0, 5 },
                radius = 3,
                skills = { { name = "Arcane", level = 1 } },
            })

            local snapshot = State.serialize()
            State.init()
            assert.equals(0, #State.terrain_pieces)

            State.deserialize(snapshot)
            assert.equals(1, #State.terrain_pieces)
            assert.equals("t1", State.terrain_pieces[1].guid)
        end)
    end)

    -- =========================================================
    -- Boosting: +2 SPD
    -- =========================================================

    describe("Boosting", function()
        it("grants +2 SPD to units on Boosting terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Astarian Pathways",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Boosting", level = 1 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })

            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = uid,
                stat_name = "spd",
                value = 4,
            })
            assert.equals(6, payload.value)
        end)

        it("does not grant SPD to units off Boosting terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Astarian Pathways",
                position = { 100, 0, 100 },
                radius = 1,
                skills = { { name = "Boosting", level = 1 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })

            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = uid,
                stat_name = "spd",
                value = 4,
            })
            assert.equals(4, payload.value) -- no bonus
        end)

        it("only affects SPD, not other stats", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Astarian Pathways",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Boosting", level = 1 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                position = { 0, 1, 0 },
            })

            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = uid,
                stat_name = "acc",
                value = 2,
            })
            assert.equals(2, payload.value) -- no change
        end)
    end)

    -- =========================================================
    -- Arcane: channel cost -1
    -- =========================================================

    describe("Arcane", function()
        it("reduces channel echo cost by 1 when caster is on Arcane terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Arcane", level = 1 } },
            })
            local uid = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(uid)

            -- Healing Light normally costs 2
            local cost = Spells.get_echo_cost("player1", "Healing Light")
            assert.equals(1, cost) -- reduced by 1
        end)

        it("does not reduce below 0", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Arcane", level = 1 } },
            })
            -- Create a definition with cost 0 would need a fake spell
            -- Instead, test with Liastrum Stride (cost 1) — should go to 0
            local uid = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(uid)

            local cost = Spells.get_echo_cost("player1", "Liastrum Stride")
            assert.equals(0, cost)
        end)

        it("does not reduce swift spell costs", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Arcane", level = 1 } },
            })
            local uid = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(uid)

            -- Ward of Valcaris is swift, cost 3 — should not be reduced
            local cost = Spells.get_echo_cost("player1", "Ward of Valcaris")
            assert.equals(3, cost)
        end)

        it("no discount when caster is off Arcane terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 100, 0, 100 },
                radius = 1,
                skills = { { name = "Arcane", level = 1 } },
            })
            local uid = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(uid)

            local cost = Spells.get_echo_cost("player1", "Healing Light")
            assert.equals(2, cost) -- no discount
        end)

        it("discount applied in actual spell play (echo deducted correctly)", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Starcast Halls",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Arcane", level = 1 } },
            })
            local uid = make_unit({ unit_id = "u1", owner = "player1", position = { 0, 1, 0 } })
            activate_unit(uid)

            table.insert(State.players.player1.hand, "Healing Light")
            State.players.player1.echo = 5
            local ally = make_unit({ unit_id = "ally", owner = "player1", health = 3, max_health = 10 })

            Spells.play_spell("player1", "Healing Light", { ally })
            assert.equals(4, State.players.player1.echo) -- 5 - 1 (discounted from 2)
        end)
    end)

    -- =========================================================
    -- Hazardous: damage on activation/move
    -- =========================================================

    describe("Hazardous", function()
        it("deals damage when non-flying unit activates on terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
            })
            activate_unit(uid)

            assert.equals(7, State.units[uid].health) -- 10 - 3
        end)

        it("does not damage flying units on activation", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
                skills = { { name = "Flying", level = 1 } },
            })
            activate_unit(uid)

            assert.equals(10, State.units[uid].health) -- no damage
        end)

        it("does not damage units not on terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 100, 0, 100 },
                radius = 1,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
            })
            activate_unit(uid)

            assert.equals(10, State.units[uid].health) -- no damage
        end)

        it("deals damage when unit moves onto terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
            })

            -- Simulate move resolved event
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.equals(7, State.units[uid].health) -- 10 - 3
        end)

        it("flying units immune to hazardous on move", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
                skills = { { name = "Flying", level = 1 } },
            })

            Events.fire("on_move_resolved", { unit_id = uid })
            assert.equals(10, State.units[uid].health) -- no damage
        end)

        -- ---------------------------------------------------------
        -- Defeat pipeline: a Hazardous tick that zeroes HP must kill.
        -- Combat.apply_damage only zeroes health — the caller owes
        -- check_defeat + process_defeat. Without it the unit survives as a
        -- 0-HP ghost: no mastery, no discard, no standee return, no
        -- activation teardown, and it keeps activating and blocking
        -- placement. Precedents on the same event: effects/registry.lua
        -- (:407) and effects/templates.lua (:465).
        -- ---------------------------------------------------------

        it("defeats a unit reduced to 0 HP by the activation-start tick", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 3,
                max_health = 10,
            })
            activate_unit(uid)

            assert.is_nil(State.units[uid], "0-HP unit must be removed, not left as a ghost")
            assert.is_nil(State.current_activation, "defeat must tear down the activation")
            assert.equals(1, #State.players.player1.discard, "unit card must reach the discard pile")
        end)

        it("defeats a unit reduced to 0 HP by the move tick", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 50, 1, 50 },
                health = 3,
                max_health = 10,
            })
            activate_unit(uid) -- starts off the piece: no tick
            assert.equals(3, State.units[uid].health)

            State.units[uid].position = { 0, 1, 0 }
            Events.fire("on_move_resolved", { unit_id = uid })

            assert.is_nil(State.units[uid], "0-HP unit must be removed, not left as a ghost")
            assert.is_nil(State.current_activation, "defeat must tear down the activation")
            assert.equals(1, #State.players.player1.discard, "unit card must reach the discard pile")
        end)

        -- ---------------------------------------------------------
        -- Dedup: Hazardous is once per piece per activation. The
        -- activation-start site owns the ledger
        -- (State.current_activation.hazardous_applied[guid]); the move site
        -- must share it.
        -- ---------------------------------------------------------

        it("does not re-damage a unit that leaves and re-enters the same piece in one activation", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 50, 1, 50 },
                health = 10,
                max_health = 10,
            })
            activate_unit(uid) -- starts off the piece: no tick
            assert.equals(10, State.units[uid].health)

            -- Move onto the piece: first (and only) hit.
            State.units[uid].position = { 0, 1, 0 }
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.equals(7, State.units[uid].health)

            -- Move back off: no tick, and the ledger entry survives.
            State.units[uid].position = { 50, 1, 50 }
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.equals(7, State.units[uid].health)

            -- Re-enter the SAME piece in the SAME activation: no second hit.
            State.units[uid].position = { 0, 1, 0 }
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.equals(7, State.units[uid].health)
        end)

        it("applies one hit total when the unit starts on the piece and then moves within it", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
                max_health = 10,
            })
            activate_unit(uid) -- start-of-activation tick
            assert.equals(7, State.units[uid].health)

            -- Shuffling around inside the same piece is not a second entry.
            State.units[uid].position = { 1, 1, 1 }
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.equals(7, State.units[uid].health) -- 3 total, not 6
        end)

        it("still applies damage on a forced move made outside any activation", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
                max_health = 10,
            })
            -- No activation: a Knockback push during the OPPONENT's turn has
            -- no ledger to dedup against. Apply, don't crash, don't skip.
            State.current_activation = nil
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.equals(7, State.units[uid].health)
        end)

        -- The ledger dedups a piece PER UNIT, not per piece. SKILL_DB
        -- ["Hazardous"] reads "Once each activation, non-flying UNITS entering
        -- or starting their activation on this terrain suffer 3 damage" — the
        -- once-per-activation limit is scoped to each unit that touches the
        -- piece. Several units can touch one piece inside a single activation:
        -- the active unit plus anything it force-moves (Knockback push) or
        -- grants a move to (Battle Cry, Liastrum Stride). Keying the ledger by
        -- terrain GUID alone lets the first arrival eat the slot for everyone.
        it("damages a second unit entering the same piece in the same activation", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local a = make_unit({
                unit_id = "a1",
                owner = "player1",
                position = { 0, 1, 0 }, -- starts ON the piece
                health = 20,
                max_health = 20,
            })
            local b = make_unit({
                unit_id = "b1",
                owner = "player1",
                position = { 50, 1, 50 },
                health = 20,
                max_health = 20,
            })
            activate_unit(a)
            assert.equals(17, State.units[a].health, "activation-start tick claims the piece for a1")

            -- b1 is dragged onto the same piece during a1's activation.
            State.units[b].position = { 0, 1, 0 }
            Events.fire("on_move_resolved", { unit_id = b })
            assert.equals(17, State.units[b].health, "b1's own once-per-activation slot is untouched by a1's")

            -- ...and a1's slot is still spent, so a1 shuffling in place is free.
            State.units[a].position = { 1, 1, 1 }
            Events.fire("on_move_resolved", { unit_id = a })
            assert.equals(17, State.units[a].health)
        end)

        it("damages a second unit that starts the NEXT activation on the same piece", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local a = make_unit({
                unit_id = "a1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 20,
                max_health = 20,
            })
            local b = make_unit({
                unit_id = "b1",
                owner = "player2",
                position = { 0, 1, 0 },
                health = 20,
                max_health = 20,
            })
            activate_unit(a)
            assert.equals(17, State.units[a].health)
            Actions.end_activation()
            activate_unit(b)
            assert.equals(17, State.units[b].health)
        end)

        -- Forced movement (Knockback, Heartstab Blast, Teleport, Telekinesis)
        -- writes the array {x,y,z} shape (A3, S22 carry-over). Terrain.is_on_terrain
        -- still reads either shape (defence in depth) so the tick applies
        -- regardless of which position form the unit ends up carrying.
        -- S63 (CA-22): the unit used to START on the piece (x = 1 inside a
        -- +/-3 square) and be pushed 1" WITHIN it -- not an entry under the
        -- "entering" rule, so the fixture now starts off the piece (x = 5)
        -- and is pushed 3" onto it; the array-shape claim is unchanged.
        it("applies the tick when a unit is force-pushed onto the piece", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 3 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 5, 1, 0 },
                health = 10,
                max_health = 10,
            })
            State.current_activation = nil -- pushed during the opponent's turn

            Movement.force_push(uid, { 10, 1, 0 }, 3)

            -- A3 (S22 carry-over): Movement.clamp_to_bounds now returns the
            -- array shape, and force_push writes it straight onto
            -- unit.position — so the raw index reads through cleanly.
            assert.equals(2, State.units[uid].position[1], "force_push writes the array position shape")
            assert.equals(7, State.units[uid].health)
        end)

        -- ---------------------------------------------------------
        -- S24 Stage 5, STEP 2: dual-mode move tick.
        --
        -- The move tick used to run the 3-arg SYNCHRONOUS Combat.apply_damage,
        -- which never seeds payload.continuations, so the defer-pattern reactive
        -- skills (Persist / Protection / Distract) short-circuited and could not
        -- fire on a lethal terrain tick (the KNOWN GAP block at terrain.lua:554).
        -- Converting to the 4-arg async form ALONE silently DROPPED the damage:
        -- apply_damage returns while the survive prompt is open, Events.fire
        -- returns to the emitter's move tail, and the tail's
        -- Phases._prompt_action steals the single decision slot -- stranding the
        -- drain so the health decrement never runs.
        --
        -- The fix is the opt-in channel: the handler QUEUES onto
        -- data.continuations when the emitter offers one (the emitter then drains
        -- it before its own tail), and keeps the old inline path when it does
        -- not. Emitters offering the table: the six non-forced on_move_resolved
        -- sites (phases.lua _action_move / _action_charge_execute / _action_shift,
        -- actions.lua execute_granted_move / execute_granted_ap_action,
        -- spells.lua Trample Through). Still on the sync path: Movement.force_push
        -- / force_pull / teleport_unit, on_activation_start, and every spec or
        -- harness call that fires the event with a bare payload.
        -- ---------------------------------------------------------

        describe("continuations channel (Stage 5 STEP 2)", function()
            local function hazard_at_origin()
                Terrain.register_terrain({
                    guid = "t1",
                    card_name = "Noxious Fleshgardens",
                    position = { 0, 0, 0 },
                    radius = 3,
                    skills = { { name = "Hazardous", level = 3 } },
                })
            end

            it("queues instead of damaging inline when the emitter offers a continuations table", function()
                hazard_at_origin()
                local uid = make_unit({
                    unit_id = "u1",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 10,
                    max_health = 10,
                })

                local payload = { unit_id = uid, continuations = {} }
                Events.fire("on_move_resolved", payload)

                assert.equals(1, #payload.continuations, "the tick must be deferred onto the emitter's queue")
                assert.equals(10, State.units[uid].health, "no damage may land before the emitter drains")
            end)

            it("applies the damage once the emitter drains the queue", function()
                hazard_at_origin()
                local uid = make_unit({
                    unit_id = "u1",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 10,
                    max_health = 10,
                })

                local payload = { unit_id = uid, continuations = {} }
                Events.fire("on_move_resolved", payload)
                assert.equals(10, State.units[uid].health)

                local drained = false
                Events.drain_continuations(payload.continuations, function()
                    drained = true
                end)
                assert.is_true(drained, "the drain terminal must run")
                assert.equals(7, State.units[uid].health)
            end)

            it("runs the defeat pipeline through the drain on a lethal queued tick", function()
                hazard_at_origin()
                local uid = make_unit({
                    unit_id = "u1",
                    owner = "player1",
                    position = { 50, 1, 50 },
                    health = 3,
                    max_health = 10,
                })
                activate_unit(uid) -- starts off the piece: no tick
                State.units[uid].position = { 0, 1, 0 }

                local payload = { unit_id = uid, continuations = {} }
                Events.fire("on_move_resolved", payload)
                assert.is_not_nil(State.units[uid], "still alive: nothing resolves before the drain")

                local drained = false
                Events.drain_continuations(payload.continuations, function()
                    drained = true
                end)
                assert.is_true(drained)
                assert.is_nil(State.units[uid], "0-HP unit must be removed, not left as a ghost")
                assert.is_nil(State.current_activation, "defeat must tear down the activation")
                assert.equals(1, #State.players.player1.discard)
            end)

            it("behaves exactly as before when the emitter offers no continuations table", function()
                hazard_at_origin()
                local uid = make_unit({
                    unit_id = "u1",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 10,
                    max_health = 10,
                })

                local payload = { unit_id = uid }
                Events.fire("on_move_resolved", payload)

                assert.is_nil(payload.continuations, "the sync path must not invent a queue")
                assert.equals(7, State.units[uid].health, "damage lands inline on the sync fallback")
            end)

            -- ASSERT THE REACTION, NOT THE DAMAGE (engine_contracts G8). This is
            -- the whole point of the channel: a lethal terrain tick on a
            -- non-active unit must now be interposable by Persist. The bearer has
            -- to be a NON-active unit -- begin_activation exhausts the active one
            -- at actions.lua:139, so it could never pay Persist's cost (G6).
            it("raises the victim's Persist prompt on a lethal queued tick", function()
                hazard_at_origin()
                local active = make_unit({
                    unit_id = "active",
                    owner = "player1",
                    position = { 50, 1, 50 },
                    health = 10,
                    max_health = 10,
                })
                activate_unit(active)

                local victim = make_unit({
                    unit_id = "victim",
                    owner = "player2",
                    position = { 0, 1, 0 },
                    health = 3,
                    max_health = 10,
                    skills = { { name = "Persist", level = 1 } },
                })

                local payload = { unit_id = victim, continuations = {} }
                Events.fire("on_move_resolved", payload)
                assert.is_nil(State.pending_decision, "nothing may prompt before the emitter drains")

                local drained = false
                Events.drain_continuations(payload.continuations, function()
                    drained = true
                end)

                assert.is_not_nil(State.pending_decision, "the lethal terrain tick must reach Persist")
                assert.equals("persist", State.pending_decision.type)
                assert.equals("player2", State.pending_decision.player_key, "the prompt routes to the victim's seat")
                assert.is_false(drained, "the drain must wait on the prompt")
                assert.equals(3, State.units[victim].health, "damage must not land while the prompt is open")

                State.resolve_decision({ persist = true })

                assert.is_true(drained, "answering the prompt completes the drain")
                assert.equals(1, State.units[victim].health, "Persist survives at exactly 1 HP")
                assert.is_true(State.units[victim].exhausted)
            end)

            -- The sync fallback is the documented coverage boundary: no
            -- continuations table means Persist short-circuits and the unit dies.
            it("cannot reach Persist on the synchronous fallback path", function()
                hazard_at_origin()
                make_unit({ unit_id = "active", owner = "player1", position = { 50, 1, 50 }, max_health = 10 })
                activate_unit("active")
                local victim = make_unit({
                    unit_id = "victim",
                    owner = "player2",
                    position = { 0, 1, 0 },
                    health = 3,
                    max_health = 10,
                    skills = { { name = "Persist", level = 1 } },
                })

                Events.fire("on_move_resolved", { unit_id = victim })

                assert.is_nil(State.pending_decision, "the 3-arg path never seeds continuations")
                assert.is_nil(State.units[victim], "so the victim dies, as documented")
            end)

            -- Decision 1 (settled): claim_hazardous_tick fires at QUEUE time, so
            -- dedup semantics are identical to the old inline path. The accepted
            -- consequence is that a DROPPED continuation burns the (piece, unit)
            -- ledger slot -- Phases._resume_after_move discards a stashed
            -- continuation when the activation ended (the mover died to an
            -- Overwatch shot). "A queued continuation may never execute" is
            -- therefore a LEGAL outcome, and nothing may hold state that only
            -- done() releases.
            it("leaves no residue when a queued continuation is dropped and never run", function()
                hazard_at_origin()
                local uid = make_unit({
                    unit_id = "u1",
                    owner = "player1",
                    position = { 50, 1, 50 },
                    health = 10,
                    max_health = 10,
                })
                activate_unit(uid)
                State.units[uid].position = { 0, 1, 0 }

                local payload = { unit_id = uid, continuations = {} }
                Events.fire("on_move_resolved", payload)
                assert.equals(1, #payload.continuations)

                -- The emitter now drops the list wholesale — nothing below ever
                -- invokes the queued entry, so done() is never called.
                assert.is_nil(State.pending_decision, "no orphaned prompt")
                assert.equals(0, #State._decision_queue, "no orphaned queue entry")
                assert.is_false(State._draining_decision_queue, "no stuck drain latch")
                assert.is_not_nil(State.current_activation, "the activation is untouched")
                assert.equals(10, State.units[uid].health, "no damage landed")
                assert.is_falsy(State.units[uid]._defeating, "no half-open defeat")
            end)

            it("burns the ledger slot at queue time even if the continuation is dropped", function()
                hazard_at_origin()
                local uid = make_unit({
                    unit_id = "u1",
                    owner = "player1",
                    position = { 50, 1, 50 },
                    health = 10,
                    max_health = 10,
                })
                activate_unit(uid)
                State.units[uid].position = { 0, 1, 0 }

                Events.fire("on_move_resolved", { unit_id = uid, continuations = {} })
                assert.is_true(
                    State.current_activation.hazardous_applied["t1:" .. uid],
                    "the claim happens BEFORE the branch, so dedup is unchanged"
                )

                -- Accepted consequence: a later tick in the same activation is
                -- deduped away even though the dropped one never dealt damage.
                local payload = { unit_id = uid, continuations = {} }
                Events.fire("on_move_resolved", payload)
                assert.equals(0, #payload.continuations, "the slot is spent for the rest of the activation")
            end)

            it("does not queue for a flying unit", function()
                hazard_at_origin()
                local uid = make_unit({
                    unit_id = "u1",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 10,
                    max_health = 10,
                    skills = { { name = "Flying", level = 1 } },
                })

                local payload = { unit_id = uid, continuations = {} }
                Events.fire("on_move_resolved", payload)
                assert.equals(0, #payload.continuations)
                assert.equals(10, State.units[uid].health)
            end)
        end)
    end)

    -- =========================================================
    -- Concealing: deploy check
    -- =========================================================

    describe("Concealing", function()
        it("allows Ambush units to deploy on concealing terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 5 },
                radius = 3,
                skills = { { name = "Concealing", level = 1 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                position = { 5, 1, 5 },
                skills = { { name = "Ambush", level = 1 } },
            })

            assert.is_true(Terrain.can_deploy_on_concealing(uid, { 5, 1, 5 }))
        end)

        it("rejects non-Ambush units on concealing terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 5 },
                radius = 3,
                skills = { { name = "Concealing", level = 1 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                position = { 5, 1, 5 },
            })

            assert.is_false(Terrain.can_deploy_on_concealing(uid, { 5, 1, 5 }))
        end)

        it("rejects Ambush units not on concealing terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 100, 0, 100 },
                radius = 1,
                skills = { { name = "Concealing", level = 1 } },
            })
            local uid = make_unit({
                unit_id = "u1",
                position = { 0, 1, 0 },
                skills = { { name = "Ambush", level = 1 } },
            })

            assert.is_false(Terrain.can_deploy_on_concealing(uid, { 0, 1, 0 }))
        end)
    end)

    -- =========================================================
    -- Obscuring: LoS wrapper
    -- =========================================================

    describe("Obscuring", function()
        it("blocks LoS when neither unit is on terrain and terrain is between them", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 0 },
                radius = 2,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local u1 = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local u2 = make_unit({ unit_id = "u2", position = { 10, 1, 0 } })

            assert.is_true(Terrain.check_obscuring(u1, u2))
        end)

        it("does not block LoS when origin is on terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 0 },
                radius = 3,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local u1 = make_unit({ unit_id = "u1", position = { 5, 1, 0 } }) -- on terrain
            local u2 = make_unit({ unit_id = "u2", position = { 15, 1, 0 } })

            assert.is_false(Terrain.check_obscuring(u1, u2))
        end)

        it("blocks LoS when target is on terrain but origin is not", function()
            -- Per SKILL_DB["Obscuring"]: "Only units on this terrain can
            -- trace line of sight through it." The shooter (origin) must
            -- be on the terrain to see through it; a target hiding inside
            -- Obscuring is untargetable from outside.
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 0 },
                radius = 3,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local u1 = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local u2 = make_unit({ unit_id = "u2", position = { 5, 1, 0 } }) -- on terrain

            assert.is_true(Terrain.check_obscuring(u1, u2))
        end)

        it("does not block LoS when both units are on the same terrain", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 0 },
                radius = 3,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local u1 = make_unit({ unit_id = "u1", position = { 4, 1, 0 } }) -- on terrain
            local u2 = make_unit({ unit_id = "u2", position = { 6, 1, 0 } }) -- on terrain

            assert.is_false(Terrain.check_obscuring(u1, u2))
        end)

        it("does not block when terrain is not between units", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 0, 0, 10 },
                radius = 2,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local u1 = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local u2 = make_unit({ unit_id = "u2", position = { 10, 1, 0 } })

            assert.is_false(Terrain.check_obscuring(u1, u2))
        end)

        it("no blocking when no Obscuring terrain exists", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Astarian Pathways",
                position = { 5, 0, 0 },
                radius = 3,
                skills = { { name = "Boosting", level = 1 } },
            })
            local u1 = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local u2 = make_unit({ unit_id = "u2", position = { 10, 1, 0 } })

            assert.is_false(Terrain.check_obscuring(u1, u2))
        end)

        -- check_obscuring calls the (shape-tolerant) is_on_terrain first and
        -- then hands the very same raw unit positions to segment_crosses_terrain
        -- five lines later. Fixing only the first reader moved the throw down
        -- the same function instead of removing it.
        it("tolerates the keyed {x,y,z} shape a forced move leaves behind", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 0 },
                radius = 2,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local u1 = make_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local u2 = make_unit({ unit_id = "u2", position = { 10, 1, 0 } })

            -- Exactly what Movement.force_push / force_pull / teleport_unit
            -- write: Movement.clamp_to_bounds returns a keyed table with no
            -- array part, and nothing ever normalises it back.
            State.units[u1].position = { x = 0, y = 1, z = 0 }
            assert.is_true(Terrain.check_obscuring(u1, u2))

            State.units[u1].position = { 0, 1, 0 }
            State.units[u2].position = { x = 10, y = 1, z = 0 }
            assert.is_true(Terrain.check_obscuring(u1, u2))
        end)
    end)

    -- =========================================================
    -- Position-shape tolerance across every terrain reader
    -- =========================================================
    -- As of A3 (S22 carry-over) Movement.clamp_to_bounds returns the array
    -- {x,y,z} shape, so force_push / force_pull / teleport_unit no longer
    -- leave unit.position keyed. terrain.lua's _xz_point now delegates to
    -- Movement.xz_point (item 1, code review follow-up to A3), but stays in
    -- place as a second line of defence — any caller that still hands
    -- terrain.lua a keyed {x=,y=,z=} position (a live TTS getPosition()
    -- result, a spell target payload, ...) must not turn the next LoS/LoE
    -- test, or the action-prompt render that runs validate_ranged_attack
    -- against every enemy, into a hard Lua error.
    describe("keyed {x,y,z} position tolerance", function()
        local function _square_region(kind, cx, cz, half)
            return {
                kind = kind,
                polygon = {
                    { cx - half, cz - half },
                    { cx + half, cz - half },
                    { cx + half, cz + half },
                    { cx - half, cz + half },
                },
            }
        end

        local function _register_wall()
            Terrain.register_terrain({
                guid = "wall",
                card_name = "Test",
                position = { 5, 0, 0 },
                footprint = Geometry.make_footprint({
                    { { 4, -1 }, { 6, -1 }, { 6, 1 }, { 4, 1 } },
                }, { 5, 0 }, 0),
                regions = { _square_region("tall", 5, 0, 1) },
                skills = {},
            })
        end

        it("segment_blocked_by_region reads both shapes identically", function()
            _register_wall()
            assert.is_true(Terrain.segment_blocked_by_region({ 0, 1, 0 }, { 10, 1, 0 }, { tall = true }))
            assert.is_true(
                Terrain.segment_blocked_by_region({ x = 0, y = 1, z = 0 }, { 10, 1, 0 }, { tall = true }),
                "a pushed origin must still test the blocker, not throw"
            )
            assert.is_true(
                Terrain.segment_blocked_by_region({ 0, 1, 0 }, { x = 10, y = 1, z = 0 }, { tall = true }),
                "a pushed destination must still test the blocker, not throw"
            )
        end)

        it("segment_crosses_terrain reads both shapes identically", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 0 },
                radius = 2,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local entry = State.terrain_pieces[1]
            assert.is_true(Terrain.segment_crosses_terrain({ 0, 1, 0 }, { 10, 1, 0 }, entry))
            assert.is_true(Terrain.segment_crosses_terrain({ x = 0, y = 1, z = 0 }, { x = 10, y = 1, z = 0 }, entry))
        end)

        it("circle_overlaps_region reads both shapes identically", function()
            _register_wall()
            assert.is_true(Terrain.circle_overlaps_region({ 5, 1, 0 }, 0.5, { tall = true }))
            assert.is_true(Terrain.circle_overlaps_region({ x = 5, y = 1, z = 0 }, 0.5, { tall = true }))
        end)

        -- terrain.lua's module-local _xz_point is documented (and, per A3's
        -- own comment, load-bearing) as a thin delegating wrapper around
        -- Movement.xz_point. A local reimplementation that merely produces
        -- the same output is not a delegation — it leaves Movement.xz_point
        -- with zero engine callers and makes the surrounding comments false.
        -- Spy on Movement.xz_point itself, not just the return value.
        it("is_on_terrain's position read delegates through Movement.xz_point", function()
            _register_wall()
            local uid = make_unit({ unit_id = "spy_unit", position = { 5, 1, 0 } })
            local calls = 0
            local saved = Movement.xz_point
            Movement.xz_point = function(pos)
                calls = calls + 1
                return saved(pos)
            end
            Terrain.is_on_terrain(uid, State.terrain_pieces[1])
            Movement.xz_point = saved
            assert.is_true(calls > 0, "terrain.lua must route its xz-point reads through Movement.xz_point")
        end)

        it("can_deploy_on_concealing reads both shapes identically", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Concealing Thing",
                position = { 5, 0, 0 },
                radius = 3,
                skills = { { name = "Concealing", level = 1 } },
            })
            local uid = make_unit({ unit_id = "amb", position = { 0, 1, 0 }, skills = { { name = "Ambush" } } })
            assert.is_true(Terrain.can_deploy_on_concealing(uid, { 5, 1, 0 }))
            assert.is_true(Terrain.can_deploy_on_concealing(uid, { x = 5, y = 1, z = 0 }))
        end)

        -- The whole point: a Knockback push must not make the pushed unit's own
        -- action prompt throw. Phases._prompt_action runs
        -- Combat.validate_ranged_attack against every enemy, which reaches
        -- Terrain.check_obscuring.
        it("validate_ranged_attack survives a real force_push onto the array shape", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Deathshroud Mire",
                position = { 5, 0, 0 },
                radius = 2,
                skills = { { name = "Obscuring", level = 1 } },
            })
            local u1 = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 4, pow = "4/2", rng = 12, spd = 4, def = 3, hp = 10 },
                max_health = 10,
            })
            local u2 = make_unit({
                unit_id = "u2",
                owner = "player2",
                position = { 9, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                max_health = 10,
            })

            Movement.force_push(u1, { 5, 1, 0 }, 1)
            -- A3 (S22 carry-over): clamp_to_bounds now returns the array
            -- shape, so the raw index reads through instead of nil.
            assert.equals(-1, State.units[u1].position[1], "precondition: the push landed at the expected spot")

            local ok, res = pcall(Combat.validate_ranged_attack, u1, u2)
            assert.is_true(ok, "a pushed shooter must not throw when its attack is validated: " .. tostring(res))

            local ok2, res2 = pcall(Combat.validate_ranged_attack, u2, u1)
            assert.is_true(ok2, "a pushed target must not throw either: " .. tostring(res2))
        end)
    end)

    -- =========================================================
    -- Reset
    -- =========================================================

    describe("reset", function()
        it("clears terrain pieces and deregisters handlers", function()
            Terrain.register_terrain({
                guid = "t1",
                card_name = "Astarian Pathways",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Boosting", level = 1 } },
            })
            assert.equals(1, #State.terrain_pieces)

            Terrain.reset()
            assert.equals(0, #State.terrain_pieces)

            -- Boosting handler should be gone
            local uid = make_unit({
                unit_id = "u1",
                position = { 0, 1, 0 },
            })
            local payload = Events.fire_pipeline("on_compute_stat", {
                unit_id = uid,
                stat_name = "spd",
                value = 4,
            })
            assert.equals(4, payload.value) -- no bonus
        end)

        -- A2. State.terrain_pieces only exists once State.init() has run in
        -- this VM (state.lua:71), and Terrain.reset() walked it with no nil
        -- guard -- so calling reset() on a fresh VM threw. That matters because
        -- of WHERE it is called from: Placement.reset (placement.lua:866) and
        -- the test_harness sandbox wrappers, which invoke it OUTSIDE their own
        -- pcall. A throw here does not fail one line, it skips a whole
        -- teardown (see spec/test_harness_spec.lua).
        it("does not throw when State.init() has not run (terrain_pieces nil)", function()
            State.terrain_pieces = nil
            assert.has_no.errors(function()
                Terrain.reset()
            end)
            assert.are.same({}, State.terrain_pieces, "reset must still leave the field in its post-reset shape")
        end)
    end)

    -- =========================================================
    -- S27-D2: skill handlers die on load
    -- =========================================================
    -- `Terrain._register_skill_handlers` had exactly ONE production caller:
    -- `Terrain.register_terrain`, which only runs at DROP time via
    -- `Placement.confirm_pending`. Nothing on the load path called it again,
    -- so the Events subscriptions died with the VM while State.terrain_pieces
    -- (skills intact) deserialized fine. Reproduced live: terrain listeners
    -- 1 -> 0 across a reload with State.terrain_pieces still holding the
    -- Boosting piece.
    --
    -- BLAST RADIUS (corrects docs/architecture/game_sequence.md): Boosting
    -- (one on_compute_stat listener) AND Hazardous (on_activation_start +
    -- on_move_resolved) are the only skills that register listeners at all.
    -- Obscuring is POLLED via Terrain.check_obscuring and is unaffected; so
    -- are Arcane (polled by Spells.get_echo_cost) and Concealing (polled by
    -- deployment validation).
    describe("rehydrate_after_load (S27-D2)", function()
        ---Count live Events handler entries registered under a `terrain:*`
        ---source id. Walks the real handler lists rather than the by-source
        ---index, so a DOUBLE registration under one source id is visible.
        ---@return number
        local function terrain_listener_count()
            local n = 0
            for source_id, events in pairs(Events._handlers_by_source) do
                if string.sub(source_id, 1, 8) == "terrain:" then
                    for event_name, _ in pairs(events) do
                        for _, entry in ipairs(Events._handlers[event_name] or {}) do
                            if entry.source_id == source_id then
                                n = n + 1
                            end
                        end
                    end
                end
            end
            return n
        end

        ---Simulate what a Global-script re-push / save reload does: the Lua VM
        ---(and with it every Events subscription) is gone, State comes back
        ---from saved_data. Deliberately does NOT call the rehydrate entry
        ---point -- that is what each test drives.
        local function reload_vm()
            local saved = State.serialize()
            Events.reset()
            State.init()
            State.deserialize(saved)
        end

        local function register_boosting_piece()
            Terrain.register_terrain({
                guid = "d2_boost",
                card_name = "Astarian Pathways",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Boosting", level = 1 } },
            })
        end

        it("re-registers Boosting after a reload killed the subscription", function()
            register_boosting_piece()
            reload_vm()
            assert.are.equal(1, #State.terrain_pieces, "precondition: the piece survives the reload")
            assert.are.equal(0, terrain_listener_count(), "precondition: the reload killed the listeners")

            Terrain.rehydrate_after_load()

            local uid = make_unit({ unit_id = "d2u1", position = { 0, 1, 0 } })
            local payload = Events.fire_pipeline("on_compute_stat", { unit_id = uid, stat_name = "spd", value = 4 })
            assert.are.equal(6, payload.value, "Boosting +2 did not come back after rehydrate")
        end)

        it("re-registers both Hazardous listeners after a reload", function()
            Terrain.register_terrain({
                guid = "d2_haz",
                card_name = "Hazard Field",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Hazardous", level = 2 } },
            })
            reload_vm()
            Terrain.rehydrate_after_load()

            assert.are.equal(2, terrain_listener_count(), "Hazardous registers on_activation_start + on_move_resolved")

            local uid = make_unit({ unit_id = "d2u2", position = { 0, 1, 0 }, max_health = 10 })
            Events.fire("on_move_resolved", { unit_id = uid })
            assert.are.equal(8, State.units[uid].health, "Hazardous 2 damage did not fire after rehydrate")
        end)

        it("registers three listeners for a Boosting + Hazardous piece, matching reset's three offs", function()
            Terrain.register_terrain({
                guid = "d2_both",
                card_name = "Both",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Boosting", level = 1 }, { name = "Hazardous", level = 1 } },
            })
            reload_vm()
            Terrain.rehydrate_after_load()
            assert.are.equal(3, terrain_listener_count())
        end)

        it("is idempotent: re-running it does not double-register", function()
            register_boosting_piece()
            reload_vm()
            Terrain.rehydrate_after_load()
            local once = terrain_listener_count()
            Terrain.rehydrate_after_load()
            Terrain.rehydrate_after_load()
            assert.are.equal(
                once,
                terrain_listener_count(),
                "Events.on appends unconditionally -- no dedupe by source_id"
            )

            -- And the behaviour, not just the count: a doubled Boosting
            -- handler would stack to +4.
            local uid = make_unit({ unit_id = "d2u3", position = { 0, 1, 0 } })
            local payload = Events.fire_pipeline("on_compute_stat", { unit_id = uid, stat_name = "spd", value = 4 })
            assert.are.equal(6, payload.value, "Boosting stacked -- rehydrate double-registered")
        end)

        it("is idempotent when the handlers are still live (no reload in between)", function()
            register_boosting_piece()
            assert.are.equal(1, terrain_listener_count())
            Terrain.rehydrate_after_load()
            assert.are.equal(1, terrain_listener_count(), "rehydrate on a warm VM must replace, not append")
        end)

        it("registers nothing for Obscuring, which is polled and not a listener", function()
            Terrain.register_terrain({
                guid = "d2_obsc",
                card_name = "Fog Bank",
                position = { 0, 0, 0 },
                radius = 3,
                skills = { { name = "Obscuring", level = 1 } },
            })
            reload_vm()
            Terrain.rehydrate_after_load()
            assert.are.equal(0, terrain_listener_count(), "Obscuring is polled via Terrain.check_obscuring")
        end)

        it("does not throw on an empty or nil terrain list", function()
            assert.has_no.errors(function()
                Terrain.rehydrate_after_load()
            end)
            State.terrain_pieces = nil
            assert.has_no.errors(function()
                Terrain.rehydrate_after_load()
            end)
        end)

        it("skips a malformed entry rather than throwing the whole load path", function()
            State.terrain_pieces = {
                { guid = "d2_noskills", position = { 0, 0, 0 }, radius = 3 }, -- no `skills`
                false, -- not a table at all
                { position = { 0, 0, 0 }, radius = 3, skills = { "Boosting" } }, -- no guid
            }
            assert.has_no.errors(function()
                Terrain.rehydrate_after_load()
            end)
        end)

        it("leaves Terrain.reset able to tear down what rehydrate registered", function()
            register_boosting_piece()
            reload_vm()
            Terrain.rehydrate_after_load()
            assert.is_true(terrain_listener_count() > 0)
            Terrain.reset()
            assert.are.equal(0, terrain_listener_count(), "reset must still find every source id rehydrate used")
        end)
    end)
end)
