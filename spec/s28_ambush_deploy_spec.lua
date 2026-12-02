-- =========================================================================
-- S28 Wave 3, Stage D -- Ambush units deploy on Concealing terrain (#6).
--
-- `SKILL_DB["Concealing"]` reads "Units with Ambush may use this terrain as a
-- deploy zone." Nothing on the deployment path ever checked it:
-- `Terrain.can_deploy_on_concealing` existed with ZERO production callers, and
-- it could not have been wired in as written -- it takes a `unit_id`, and at
-- validation time the unit DOES NOT EXIST YET (deployment validates a staged
-- entry; `State.units[uid]` is created afterwards, in `Bridge.place_unit`).
--
-- The real gate is `Bridge.validate_placement`, so that is where the branch
-- goes -- BEFORE the round->=2 reinforcement escape hatch, because Ambush is a
-- round-1 rule.
--
-- game_rules.md:515 gives Ambush three clauses:
--   "Can deploy on concealing terrain. Can deploy engaged. Cannot deploy
--    partially inside terrain."
-- Clause 1 and clause 3 are BOTH enforced here. Clause 2 is vacuous -- see the
-- "clause 2 is already true" block at the bottom for the proof.
--
-- Fixtures are the REAL `CARD_DB["Deathshroud Mire"]` (the only Concealing card
-- in the game) and REAL Ambush bearers. Mire ships `tall` AND `short` region
-- polygons INSIDE its own footprint, so "inside the footprint" is not the same
-- question as "on legal ground", and the fixture points below were measured
-- against the shipped variant-4 polygons rather than invented.
-- =========================================================================

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bridge")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("terrain")
require("placement")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S28-D ambush deploy", function()
    -- Deathshroud Mire's FOURTH shipped texture variant. Picked deliberately:
    -- it is the only one of the five carrying BOTH `tall` and `short` regions,
    -- so one fixture covers the whole obstacle predicate.
    local MIRE_VARIANT_4 =
        "https://steamusercontent-a.akamaihd.net/ugc/61457201438687008/4551783E3403FB0D151EF2EA2DA77D2EAB9E6180/"

    -- Half-extent of the square footprint the fixture mounts the texture on.
    -- `Terrain.register_terrain` derives size_x/size_z from the footprint
    -- bounds, so every (u,v) below maps through x = (0.5-u)*16, z = (v-0.5)*16.
    local HALF = 8
    local BASE_R = 0.75 -- bridge.lua's FALLBACK_BASE_RADIUS_INCHES

    -- Measured against the shipped variant-4 polygons (see header):
    local P_CLEAR = { 0, 1, 0 } -- inside, clear of every region
    local P_TALL = { -3.2, 1, -5.92 } -- centre inside region 1 (kind = "tall")
    local P_SHORT = { 5.84, 1, 3.84 } -- centre inside region 5 (kind = "short")
    local P_PARTIAL = { -7.6, 1, -6.0 } -- clear of regions, base crosses x = -8
    local P_NUDGED = { -7.0, 1, -6.0 } -- same spot, base fully inside

    local function square_fp(cx, cz, half)
        return Geometry.make_footprint({
            { { cx - half, cz - half }, { cx + half, cz - half }, { cx + half, cz + half }, { cx - half, cz + half } },
        }, { cx, cz }, 0)
    end

    ---Register a REAL Deathshroud Mire piece: card-DB skills (Concealing +
    ---Obscuring) and card-DB region polygons, resolved by texture_url exactly
    ---the way `Placement.confirm_pending` resolves them in production.
    local function register_mire(cx, cz, guid)
        cx, cz = cx or 0, cz or 0
        Terrain.register_terrain({
            guid = guid or "mire_1",
            card_name = "Deathshroud Mire",
            owner = "player1",
            position = { cx, 0, cz },
            footprint = square_fp(cx, cz, HALF),
            rotation_y = 0,
            texture_url = MIRE_VARIANT_4,
        })
        return State.terrain_pieces[#State.terrain_pieces]
    end

    local function make_standee(name, guid)
        guid = guid or "standee_1"
        -- S30 fix round: `type` is REQUIRED. _tts_mock.make_object defaults to no
        -- type, and Bridge.is_standee_object rejects a typeless object -- so before
        -- S30 no standee built here was ever visible to a getAllObjects scan.
        -- "Generic" is the live-measured runtime type of every standee on the table
        -- (S25: the old Custom_Model/Figurine filter rejected all 27 of them).
        local obj = _tts_mock.make_object({ guid = guid, type = "Generic" })
        obj.getName = function()
            return name
        end
        Bridge._base_radius_cache[guid] = BASE_R
        return obj
    end

    local function stage(player_key, ...)
        local list = {}
        for _, card_name in ipairs({ ... }) do
            table.insert(list, { card_name = card_name })
        end
        State.deploy_state = {
            active_deployer = player_key,
            sub_phase = "placing",
            staged = { player1 = {}, player2 = {} },
            done = { player1 = false, player2 = false },
        }
        State.deploy_state.staged[player_key] = list
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Terrain.reset()
        Placement.reset()
        Bridge._base_radius_cache = {}
        Bridge._reinforcement_anchors = { player_key = nil, list = {} }
        Bridge._movement_range = nil
        Bridge._bid_zone_highlighted = { player1 = false, player2 = false }
        Bridge._deployment_zones_visible = false
        State.round = 1
        State.deployment_zone = { player1 = 1, player2 = 4 }
    end)

    -- =========================================================
    -- 1. EffectRegistry.card_has_skill
    -- =========================================================

    describe("EffectRegistry.card_has_skill", function()
        it("reads a skill off a CARD_DB entry table", function()
            assert.is_truthy(EffectRegistry.card_has_skill(CARD_DB["Duskwood Prowler"], "Ambush"))
            assert.are.equal(2, EffectRegistry.card_has_skill(CARD_DB["Duskwood Prowler"], "Ambush"))
        end)

        it("accepts a card NAME as well, like card_has_subtype", function()
            assert.is_truthy(EffectRegistry.card_has_skill("Sestinar, the Silent", "Ambush"))
            assert.is_truthy(EffectRegistry.card_has_skill("Farsight Ambusher", "Ambush"))
        end)

        it("is false for a real unit that does not carry the skill", function()
            assert.is_false(EffectRegistry.card_has_skill("Barrow Defiler", "Ambush"))
        end)

        it("is false for nil / non-table / skill-less cards", function()
            assert.is_false(EffectRegistry.card_has_skill(nil, "Ambush"))
            assert.is_false(EffectRegistry.card_has_skill("No Such Card", "Ambush"))
            assert.is_false(EffectRegistry.card_has_skill(42, "Ambush"))
            assert.is_false(EffectRegistry.card_has_skill({ name = "x" }, "Ambush"))
        end)

        it("tolerates the bare-string skill shape test fixtures use", function()
            assert.is_truthy(EffectRegistry.card_has_skill({ skills = { "Ambush" } }, "Ambush"))
        end)

        it("sees Ambush on Shadow Shroud -- the attachment that can never use it", function()
            -- Documented limitation, not a defect: equip runs AFTER placement,
            -- so an attachment-granted Ambush cannot reach the deploy gate.
            assert.is_truthy(EffectRegistry.card_has_skill("Shadow Shroud", "Ambush"))
            assert.are.equal("attachment", CARD_DB["Shadow Shroud"].card_type)
        end)
    end)

    -- =========================================================
    -- 2. Geometry.circle_inside_footprint
    -- =========================================================

    describe("Geometry.circle_inside_footprint", function()
        local fp
        before_each(function()
            fp = square_fp(0, 0, 4) -- x,z in [-4, 4]
        end)

        it("is true when the whole circle clears every edge", function()
            assert.is_true(Geometry.circle_inside_footprint({ 0, 0 }, 1, fp))
        end)

        it("is FALSE when the centre is inside but the rim crosses an edge", function()
            -- This is the difference from circle_overlaps_footprint, which is
            -- true here. game_rules.md:515 -- "Cannot deploy partially inside
            -- terrain."
            assert.is_true(Geometry.circle_overlaps_footprint({ 3.5, 0 }, 1, fp))
            assert.is_false(Geometry.circle_inside_footprint({ 3.5, 0 }, 1, fp))
        end)

        it("is false when the centre is outside", function()
            assert.is_false(Geometry.circle_inside_footprint({ 5, 0 }, 0.1, fp))
        end)

        it("degenerates to point_in_footprint at radius 0", function()
            assert.are.equal(
                Geometry.point_in_footprint({ 2, 2 }, fp),
                Geometry.circle_inside_footprint({ 2, 2 }, 0, fp)
            )
            assert.are.equal(
                Geometry.point_in_footprint({ 9, 9 }, fp),
                Geometry.circle_inside_footprint({ 9, 9 }, 0, fp)
            )
        end)

        it("handles a multi-polygon footprint per component, matching point_in_footprint", function()
            local multi = Geometry.make_footprint({
                { { -6, -1 }, { -2, -1 }, { -2, 1 }, { -6, 1 } },
                { { 2, -1 }, { 6, -1 }, { 6, 1 }, { 2, 1 } },
            }, { 0, 0 }, 0)
            -- Fully inside the SECOND component.
            assert.is_true(Geometry.circle_inside_footprint({ 4, 0 }, 0.9, multi))
            -- Dead centre of the gap: outside both.
            assert.is_false(Geometry.circle_inside_footprint({ 0, 0 }, 0.1, multi))
            -- Centre in the first component, rim over its edge into the gap.
            assert.is_false(Geometry.circle_inside_footprint({ -2.5, 0 }, 0.9, multi))
        end)
    end)

    -- =========================================================
    -- 2b. Geometry.offset_polygon -- the primitive the rings rest on
    -- =========================================================

    describe("Geometry.offset_polygon", function()
        local CCW_SQUARE = { { -4, -4 }, { 4, -4 }, { 4, 4 }, { -4, 4 } }

        ---Distance from p to the nearest point of the polygon's boundary.
        local function dist_to_boundary(p, poly)
            local best = math.huge
            local n = #poly
            for i = 1, n do
                best = math.min(best, Geometry._point_to_segment_distance_sq(p, poly[i], poly[i % n + 1]))
            end
            return math.sqrt(best)
        end

        it("erodes a convex polygon EXACTLY", function()
            -- Erosion of a convex polygon by a disk is the intersection of its
            -- inward-offset edge half-planes, which is what a miter join builds.
            -- Every footprint this engine produces is convex.
            local eroded = Geometry.offset_polygon(CCW_SQUARE, -1)
            assert.is_not_nil(eroded)
            assert.are.equal(4, #eroded)
            for _, v in ipairs(eroded) do
                assert.is_true(math.abs(math.abs(v[1]) - 3) < 1e-9, tostring(v[1]))
                assert.is_true(math.abs(math.abs(v[2]) - 3) < 1e-9, tostring(v[2]))
            end
        end)

        it("gives the same answer on a CLOCKWISE ring", function()
            -- Authored region polygons come both ways; orientation is recovered
            -- from the signed area, not assumed.
            local cw = { { -4, 4 }, { 4, 4 }, { 4, -4 }, { -4, -4 } }
            local eroded = Geometry.offset_polygon(cw, -1)
            assert.is_not_nil(eroded)
            for _, v in ipairs(eroded) do
                assert.is_true(math.abs(math.abs(v[1]) - 3) < 1e-9)
                assert.is_true(math.abs(math.abs(v[2]) - 3) < 1e-9)
            end
        end)

        it("ROUNDS an acute convex corner instead of spiking off it", function()
            -- A 20-degree apex. One miter vertex would sit 1/sin(10 deg) = 5.76
            -- from the apex -- a spike six times the offset distance, all of it
            -- ground the ring would forbid for nothing. The arc replaces it with
            -- tangent segments that hug the true rounding to 1/cos(7.5 deg).
            local apex = { 0, 0 }
            local half = math.rad(10)
            local spike = {
                apex,
                { 10 * math.cos(half), 10 * math.sin(half) },
                { 10 * math.cos(half), -10 * math.sin(half) },
            }
            local grown = Geometry.offset_polygon(spike, 1)
            assert.is_not_nil(grown)
            local near = {}
            for _, v in ipairs(grown) do
                local d = math.sqrt((v[1] - apex[1]) ^ 2 + (v[2] - apex[2]) ^ 2)
                -- Every vertex is still OUTSIDE the true offset, which is the
                -- half of the contract that keeps the ring honest.
                assert.is_true(d >= 1 - 1e-9, string.format("vertex %.4f from apex", d))
                if d < 3 then
                    table.insert(near, d)
                end
            end
            -- A miter would put ONE vertex at 5.76 and none of these here.
            assert.is_true(#near >= 8, "the apex must be rounded, not mitered: " .. tostring(#near))
            for _, d in ipairs(near) do
                assert.is_true(d <= 1.02, string.format("apex vertex reached %.3f, want <= 1.02", d))
            end
        end)

        it("refuses a ring whose offset crosses itself", function()
            -- The even-odd point test reads a doubled-back lobe as OUTSIDE the
            -- polygon, so a self-intersecting keep-out ring has a hole in it.
            -- Deathshroud Mire's first tall region produced exactly that.
            local bowtie = { { 0, 0 }, { 4, 4 }, { 4, 0 }, { 0, 4 } }
            assert.is_false(Geometry.polygon_is_simple(bowtie))
            assert.is_true(Geometry.polygon_is_simple(CCW_SQUARE))
        end)

        it("welds tracing hairs away rather than refusing the whole polygon", function()
            -- A 0.04" hair on an 8" square turns nearly 180 degrees; its miter
            -- runs tens of inches and used to sink the polygon to the bounding
            -- box. The welded result must still contain the true dilation.
            local haired = { { -4, -4 }, { 4, -4 }, { 4.02, -3.98 }, { 4, -3.96 }, { 4, 4 }, { -4, 4 } }
            local grown = Geometry.offset_polygon(haired, 1)
            assert.is_not_nil(grown, "the hair must not sink the polygon")
            for _, v in ipairs(haired) do
                assert.is_true(
                    Geometry.point_in_polygon(v, grown),
                    string.format("original vertex %.2f,%.2f fell outside the dilation", v[1], v[2])
                )
                assert.is_true(dist_to_boundary(v, grown) >= 1 - 1e-6)
            end
        end)

        it("returns nil for degenerate input rather than a broken ring", function()
            assert.is_nil(Geometry.offset_polygon({ { 0, 0 }, { 1, 1 } }, 1))
            assert.is_nil(Geometry.offset_polygon(nil, 1))
            assert.is_nil(Geometry.offset_polygon(CCW_SQUARE, nil))
            -- Collinear: zero area, no inside to offset.
            assert.is_nil(Geometry.offset_polygon({ { 0, 0 }, { 1, 0 }, { 2, 0 } }, 1))
            -- Eroding past the middle inverts the ring.
            assert.is_nil(Geometry.offset_polygon(CCW_SQUARE, -5))
        end)
    end)

    -- =========================================================
    -- 3. Terrain.concealing_deploy_ok  (position-based)
    -- =========================================================

    describe("Terrain.concealing_deploy_ok", function()
        it("allows a full base on clear ground inside a Concealing footprint", function()
            register_mire()
            assert.is_true(Terrain.concealing_deploy_ok(P_CLEAR, BASE_R))
        end)

        it("refuses a base that is only PARTIALLY inside the footprint", function()
            register_mire()
            assert.is_false(Terrain.concealing_deploy_ok(P_PARTIAL, BASE_R))
            -- Same spot nudged 0.6" inward is legal -- proving the ONLY
            -- difference is the partial overlap.
            assert.is_true(Terrain.concealing_deploy_ok(P_NUDGED, BASE_R))
        end)

        it("refuses a tall region inside the piece's own footprint", function()
            register_mire()
            assert.is_false(Terrain.concealing_deploy_ok(P_TALL, BASE_R))
        end)

        it("refuses a short region too, not just tall", function()
            register_mire()
            assert.is_false(Terrain.concealing_deploy_ok(P_SHORT, BASE_R))
        end)

        it("refuses ground with no Concealing piece on it at all", function()
            register_mire(40, 40, "far_mire")
            assert.is_false(Terrain.concealing_deploy_ok({ 0, 1, 0 }, BASE_R))
        end)

        it("accepts the keyed {x=,y=,z=} position shape", function()
            register_mire()
            assert.is_true(Terrain.concealing_deploy_ok({ x = 0, y = 1, z = 0 }, BASE_R))
        end)

        it("reuses Placement._is_obstacle_region rather than a second kind list", function()
            register_mire()
            local calls = 0
            local saved = Placement._is_obstacle_region
            Placement._is_obstacle_region = function(region)
                calls = calls + 1
                return saved(region)
            end
            Terrain.concealing_deploy_ok(P_CLEAR, BASE_R)
            Placement._is_obstacle_region = saved
            assert.is_true(calls > 0, "the obstacle predicate must have exactly one copy")
        end)

        it("can_deploy_on_concealing DELEGATES to it instead of duplicating it", function()
            register_mire()
            local uid = State.add_test_unit({
                unit_id = "amb",
                position = P_CLEAR,
                skills = { { name = "Ambush", level = 1 } },
            })
            EffectRegistry.register_unit_skills(uid)
            local seen = nil
            local saved = Terrain.concealing_deploy_ok
            Terrain.concealing_deploy_ok = function(pos, r)
                seen = { pos, r }
                return saved(pos, r)
            end
            local ok = Terrain.can_deploy_on_concealing(uid, P_CLEAR)
            Terrain.concealing_deploy_ok = saved
            assert.is_true(ok)
            assert.is_not_nil(seen, "the unit-id entry point must not be dead code")
        end)
    end)

    -- =========================================================
    -- 4. Bridge.validate_placement -- the real gate
    -- =========================================================

    describe("Bridge.validate_placement", function()
        it("allows an Ambush unit onto Concealing terrain in ROUND 1", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")
            local ok, reason = Bridge.validate_placement("player1", P_CLEAR, standee)
            assert.is_true(ok, tostring(reason))
        end)

        it("refuses a NON-Ambush unit on the very same tile", function()
            register_mire()
            stage("player1", "Barrow Defiler")
            local standee = make_standee("Barrow Defiler")
            local ok = Bridge.validate_placement("player1", P_CLEAR, standee)
            assert.is_false(ok)
        end)

        it("refuses an Ambush unit whose base is only partly on the terrain", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")
            assert.is_false(Bridge.validate_placement("player1", P_PARTIAL, standee))
            assert.is_true(Bridge.validate_placement("player1", P_NUDGED, standee))
        end)

        it("refuses an Ambush unit standing in the mire's own rocks", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")
            assert.is_false(Bridge.validate_placement("player1", P_TALL, standee))
            assert.is_false(Bridge.validate_placement("player1", P_SHORT, standee))
        end)

        it("resolves the card through the SAME matcher the drop handler uses", function()
            -- The mod ships this standee with a typo Nickname; the drop handler
            -- resolves it via Bridge.STANDEE_NAME_ALIASES, and so must the gate.
            register_mire()
            stage("player1", "Farsight Ambusher")
            local standee = make_standee("Fasrsight Ambusher")
            assert.is_true(Bridge.validate_placement("player1", P_CLEAR, standee))
        end)

        it("accepts an explicit card_name, so a standee-less caller still gets the gate", function()
            -- Bridge.place_unit passes the staged entry's own name; a headless
            -- driver (bridge exec / the Stage 3 bot) has no standee at all.
            register_mire()
            stage("player1", "Duskwood Prowler")
            assert.is_true(Bridge.validate_placement("player1", P_CLEAR, nil, "Duskwood Prowler"))
            assert.is_false(Bridge.validate_placement("player1", P_CLEAR, nil, "Barrow Defiler"))
            -- ...and without one, a nil standee cannot resolve a card.
            assert.is_false(Bridge.validate_placement("player1", P_CLEAR, nil))
        end)

        it("tolerates TTS's duplicate-model ' 2' suffix", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler 2")
            assert.is_true(Bridge.validate_placement("player1", P_CLEAR, standee))
        end)

        it("does not let the OTHER player deploy onto it off their staged list", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")
            assert.is_false(Bridge.validate_placement("player2", P_CLEAR, standee))
        end)

        -- ---- regression: the normal paths are untouched ----

        it("still accepts a plain in-zone drop", function()
            stage("player1", "Barrow Defiler")
            local standee = make_standee("Barrow Defiler")
            assert.is_true(Bridge.validate_placement("player1", { 12, 1, 12 }, standee))
        end)

        it("still refuses open ground with the original reason", function()
            stage("player1", "Barrow Defiler")
            local standee = make_standee("Barrow Defiler")
            local ok, reason = Bridge.validate_placement("player1", { 0, 1, 0 }, standee)
            assert.is_false(ok)
            assert.are.equal("standee base not fully inside deployment zone", reason)
        end)

        it("still refuses an Ambush unit on open ground", function()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")
            assert.is_false(Bridge.validate_placement("player1", { 0, 1, 0 }, standee))
        end)

        it("keeps the ambush diagnostic in ROUND 2, not just round 1", function()
            -- Round >= 2 falls through to the reinforcement check and used to
            -- return its rejection unconditionally, throwing away the ambush
            -- diagnostic computed one statement earlier. A player who overhung
            -- the mire in round 2 was told only "no reinforcement anchor" -- the
            -- one message that cannot tell them to nudge 0.6" inward.
            register_mire()
            stage("player1", "Duskwood Prowler")
            State.round = 2
            local standee = make_standee("Duskwood Prowler")
            local ok, reason = Bridge.validate_placement("player1", P_PARTIAL, standee)
            assert.is_false(ok)
            assert.is_truthy(tostring(reason):find("partly inside"), tostring(reason))
            assert.is_truthy(tostring(reason):find("Deathshroud Mire"), tostring(reason))
        end)

        it("still stacks-checks an ambush drop", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")
            Bridge._base_radius_cache["blocker"] = BASE_R
            State.add_test_unit({ unit_id = "blocker", guid = "blocker", position = P_CLEAR })
            local ok, reason = Bridge.validate_placement("player1", P_CLEAR, standee)
            assert.is_false(ok)
            assert.is_truthy(tostring(reason):find("overlap"))
        end)
    end)

    -- =========================================================
    -- 5. The clamp must not drag a legal ambush drop
    -- =========================================================

    describe("Bridge.clamp_to_deployment_zone", function()
        -- A point 5.55" from the player-1 corner (15, 15) along the diagonal.
        -- max_center = DEPLOYMENT_ZONE_RADIUS(6) - base(0.75) = 5.25, so the
        -- overshoot is 0.30" -- INSIDE DEPLOY_CLAMP_TOLERANCE, which is exactly
        -- the band where the clamp silently moves the standee.
        local D = 5.55 / math.sqrt(2)
        local EDGE_POS = { 15 - D, 1, 15 - D }

        it("normally drags a near-miss back inside the arc (unchanged)", function()
            stage("player1", "Barrow Defiler")
            local standee = make_standee("Barrow Defiler")
            local clamped, did = Bridge.clamp_to_deployment_zone("player1", EDGE_POS, standee)
            assert.is_true(did)
            assert.is_not_nil(clamped)
        end)

        it("leaves the position alone when it is already a legal ambush deploy", function()
            register_mire(15 - D, 15 - D, "edge_mire")
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")
            local clamped, did = Bridge.clamp_to_deployment_zone("player1", EDGE_POS, standee)
            assert.is_false(did, "a legal ambush drop must not be clamped")
            assert.are.equal(EDGE_POS[1], clamped[1])
            assert.are.equal(EDGE_POS[3], clamped[3])
        end)

        it("still clamps a NON-Ambush unit standing on the same Concealing tile", function()
            register_mire(15 - D, 15 - D, "edge_mire")
            stage("player1", "Barrow Defiler")
            local standee = make_standee("Barrow Defiler")
            local _, did = Bridge.clamp_to_deployment_zone("player1", EDGE_POS, standee)
            assert.is_true(did)
        end)
    end)

    -- =========================================================
    -- 6. Affordance -- the violet outline
    -- =========================================================

    describe("the Concealing affordance outline", function()
        local vector_spy
        local original
        local original_get_all

        local function lines_colored(want)
            local last = vector_spy.calls[#vector_spy.calls].vals[1]
            local out = {}
            for _, ln in ipairs(last) do
                if ln.color and ln.color[1] == want[1] and ln.color[2] == want[2] and ln.color[3] == want[3] then
                    table.insert(out, ln)
                end
            end
            return out
        end

        local function violet_lines()
            return lines_colored(Bridge.AMBUSH_DEPLOY_OUTLINE_COLOR)
        end

        local function blocked_lines()
            return lines_colored(Bridge.AMBUSH_DEPLOY_BLOCKED_COLOR)
        end

        before_each(function()
            original = Global.setVectorLines
            vector_spy = spy.new(function() end)
            Global.setVectorLines = vector_spy -- luacheck: ignore 122
            -- 🔴 S30 fix round. Six tests in this block used to pass for the WRONG
            -- REASON. The affordance now measures the staged Ambush unit's own
            -- model (Bridge._ambush_deploy_radius) and draws NOTHING when it
            -- cannot find one -- where before it silently eroded by the 0.75"
            -- FALLBACK. This block stages an Ambush card but never put a model in
            -- the world, so every geometric expectation below was being compared
            -- against a radius the engine had GUESSED, not measured. Put the model
            -- on the table at exactly the BASE_R those expectations were computed
            -- against, and they become assertions about the real contract.
            original_get_all = _G.getAllObjects
            _G.getAllObjects = function()
                return { make_standee("Duskwood Prowler", "prowler_standee") }
            end
        end)

        after_each(function()
            Global.setVectorLines = original -- luacheck: ignore 122
            _G.getAllObjects = original_get_all
        end)

        it("draws the Concealing footprint while an Ambush unit is staged", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()
            local lines = violet_lines()
            assert.are.equal(1, #lines)
            assert.is_true(#lines[1].points >= 4)
            local pts = lines[1].points
            assert.are.equal(pts[1][1], pts[#pts][1], "outline closes")
            assert.are.equal(pts[1][3], pts[#pts][3], "outline closes")
        end)

        it("draws nothing when the deployer has no Ambush unit staged", function()
            register_mire()
            stage("player1", "Barrow Defiler")
            Bridge._render_overlays()
            assert.are.equal(0, #violet_lines())
        end)

        it("draws nothing outside the placing sub-phase", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            State.deploy_state.sub_phase = "staging"
            Bridge._render_overlays()
            assert.are.equal(0, #violet_lines())
        end)

        it("follows the ACTIVE deployer, not whoever has an Ambush unit", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            State.deploy_state.active_deployer = "player2"
            State.deploy_state.staged.player2 = { { card_name = "Barrow Defiler" } }
            Bridge._render_overlays()
            assert.are.equal(0, #violet_lines())
        end)

        it("draws nothing with no deploy state at all", function()
            register_mire()
            State.deploy_state = nil
            Bridge._render_overlays()
            assert.are.equal(0, #violet_lines())
        end)

        it("also rings the piece's own tall/short regions, so the ring cannot lie", function()
            -- Deathshroud Mire variant 4 ships 3 tall + 2 short regions INSIDE
            -- its footprint. A violet ring with nothing inside it would tell the
            -- player they may drop on the rocks that concealing_deploy_ok
            -- refuses -- exactly the failure placement.lua's obstacle-predicate
            -- comment records.
            register_mire()
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()
            assert.are.equal(5, #blocked_lines())
        end)

        it("reads the blocked rings through Placement._is_obstacle_region", function()
            -- Not a private `kind == "tall"` list: the overlay and the validator
            -- must move together or the overlay lies again.
            register_mire()
            stage("player1", "Duskwood Prowler")
            local saved = Placement._is_obstacle_region
            Placement._is_obstacle_region = function()
                return false
            end
            Bridge._render_overlays()
            local n = #blocked_lines()
            Placement._is_obstacle_region = saved
            assert.are.equal(0, n)
        end)

        it("draws no blocked rings when the affordance itself is off", function()
            register_mire()
            stage("player1", "Barrow Defiler")
            Bridge._render_overlays()
            assert.are.equal(0, #blocked_lines())
        end)

        -- ---- the contract: drawn => accepted ----
        --
        -- `Terrain.concealing_deploy_ok` tests a BASE of radius r, not a point.
        -- So the legal ground is the footprint ERODED by r and the forbidden
        -- ground is each obstacle region DILATED by r. Drawing the raw polygons
        -- promises the player the whole rim of the piece and the whole rim of
        -- every rock -- 41.2% of the drawn area was refused on the shipped
        -- variant-4 Mire at the standard 0.75" base. This is the property that
        -- stops the ring drifting from the predicate again.

        ---Rebuild the {x, z} polygon a drawn vector line encodes. The renderer
        ---repeats the first point to close the ring, so the tail is dropped.
        local function poly_of(line)
            local out = {}
            for i = 1, #line.points - 1 do
                table.insert(out, { line.points[i][1], line.points[i][3] })
            end
            return out
        end

        ---Sweep a grid over the piece and split it four ways. STEP is
        ---deliberately not a divisor of the fixture's 16" square (and the sweep
        ---starts off-lattice) so no sample lands exactly on a polygon edge,
        ---where `point_in_polygon` is documented as arbitrary.
        local STEP = 0.23
        local function sweep()
            local violet, red = violet_lines(), blocked_lines()
            local vpolys, rpolys = {}, {}
            for _, ln in ipairs(violet) do
                table.insert(vpolys, poly_of(ln))
            end
            for _, ln in ipairs(red) do
                table.insert(rpolys, poly_of(ln))
            end
            local res = { drawn = 0, accepted = 0, over = 0, under = 0, worst = nil }
            local x = -HALF - 1.07
            while x <= HALF + 1 do
                local z = -HALF - 1.07
                while z <= HALF + 1 do
                    local drawn = false
                    for _, p in ipairs(vpolys) do
                        if Geometry.point_in_polygon({ x, z }, p) then
                            drawn = true
                            break
                        end
                    end
                    if drawn then
                        for _, p in ipairs(rpolys) do
                            if Geometry.point_in_polygon({ x, z }, p) then
                                drawn = false
                                break
                            end
                        end
                    end
                    local ok = Terrain.concealing_deploy_ok({ x, 1, z }, BASE_R)
                    if drawn then
                        res.drawn = res.drawn + 1
                    end
                    if ok then
                        res.accepted = res.accepted + 1
                    end
                    if drawn and not ok then
                        res.over = res.over + 1
                        res.worst = res.worst or { x, z }
                    end
                    if ok and not drawn then
                        res.under = res.under + 1
                    end
                    z = z + STEP
                end
                x = x + STEP
            end
            return res
        end

        it("never draws ground the validator refuses", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()
            local r = sweep()
            assert.is_true(r.drawn > 500, "the sweep must actually cover drawn ground, saw " .. tostring(r.drawn))
            assert.are.equal(
                0,
                r.over,
                string.format(
                    "%d of %d drawn samples are REFUSED by concealing_deploy_ok (first at %s)",
                    r.over,
                    r.drawn,
                    r.worst and string.format("%.2f, %.2f", r.worst[1], r.worst[2]) or "?"
                )
            )
        end)

        it("still draws most of the ground the validator accepts", function()
            -- The other half of the contract: an erosion that drew nothing
            -- would satisfy the implication above and be useless. The residue
            -- is the miter approximation over-drawing the red rings at the
            -- rocks' convex corners; 15% of the accepted area is the budget.
            register_mire()
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()
            local r = sweep()
            assert.is_true(r.accepted > 500, "fixture sanity: " .. tostring(r.accepted))
            assert.is_true(
                r.under <= 0.15 * r.accepted,
                string.format("%d of %d accepted samples are not drawn", r.under, r.accepted)
            )
        end)

        it("rings a NEIGHBOURING piece's rocks too, because the validator does", function()
            -- concealing_deploy_ok scans the obstacle regions of EVERY
            -- registered piece, not just the Concealing one. A second piece
            -- overlapping the mire would otherwise leave violet ground the
            -- validator refuses.
            register_mire()
            Terrain.register_terrain({
                guid = "rock_next_door",
                card_name = "Neighbour",
                owner = "player1",
                position = { 4, 0, -4 },
                footprint = square_fp(4, -4, 2),
                regions = {
                    { kind = "tall", polygon = { { 2, -6 }, { 6, -6 }, { 6, -2 }, { 2, -2 } } },
                },
            })
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()
            local r = sweep()
            assert.are.equal(0, r.over, string.format("%d drawn samples refused", r.over))
        end)

        -- ---- the refusal path: draw NOTHING, never the raw polygon ----
        --
        -- G12. When `Geometry.offset_polygon` refuses the erosion, the
        -- affordance draws no violet ring at all. The tempting alternative --
        -- fall back to the raw footprint polygon, the way
        -- `_dilated_keepout_ring` legitimately falls back to a grown bounding
        -- box -- points the WRONG WAY. A keep-out ring may over-cover; an
        -- affordance ring may not. Falling back to the raw polygon is exactly
        -- the 41.2%-of-the-drawn-area-refused bug the eroded ring was
        -- introduced to fix. Under-drawing is safe; over-drawing is the bug.
        --
        -- Neither sweep above catches this: the Mire's own 16" footprint erodes
        -- cleanly at a 0.75" base, so the fallback branch is never entered by
        -- any fixture in this file. It needs a piece the erosion actually
        -- refuses.

        it("draws NO violet ring when the erosion is refused, rather than a raw one", function()
            -- A Concealing piece narrower than the deployer's own base. Eroding
            -- a 1" square by the 0.75" base radius throws every vertex through
            -- the centre and out the far side, so offset_polygon refuses it --
            -- and it is right to: no base of that radius fits on this piece.
            local tiny = { { -0.5, -0.5 }, { 0.5, -0.5 }, { 0.5, 0.5 }, { -0.5, 0.5 } }
            assert.is_nil(Geometry.offset_polygon(tiny, -BASE_R), "fixture precondition: this erosion IS refused")

            Terrain.register_terrain({
                guid = "tiny_mire",
                card_name = "Deathshroud Mire",
                owner = "player1",
                position = { 0, 0, 0 },
                footprint = square_fp(0, 0, 0.5),
                rotation_y = 0,
            })
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()

            assert.are.equal(0, #violet_lines(), "a raw-polygon fallback would promise the whole 1-inch square")
            assert.is_false(
                Terrain.concealing_deploy_ok({ 0, 1, 0 }, BASE_R),
                "and every point of that square is ground the validator refuses"
            )
        end)

        -- ---- the gate ONE STEP UPSTREAM, found by the Wave 3 final verifier ----
        --
        -- Everything above pins the SHAPE of the violet ring. Nothing pinned
        -- WHICH PIECES get one. Mutating the renderer's
        -- `Terrain._has_skill(entry, "Concealing")` test to `true` left the whole
        -- suite green at 4295/0 -- because every fixture in this file either
        -- registers only Deathshroud Mires, or (the neighbour fixture) buries
        -- its non-Concealing piece under a red keep-out ring that hides the
        -- spurious violet one from the sweep.
        --
        -- That is the SAME over-promise class G12 exists to prevent, one gate
        -- upstream and worse: it would advertise Ambush deploy ground on
        -- ORDINARY terrain, where no Ambush unit may deploy at all.
        -- ---- the rings must clear the terrain prefab ----
        --
        -- MEASURED IN THE LIVE VM on a real Deathshroud Mire placed through the
        -- real drop path: the piece's top surface is at y = 1.150 (bounds
        -- centre 1.100 + size.y/2 = 0.050). The rings first shipped at
        -- DEPLOY_ZONE_OUTLINE_Y = 1.10 -- 0.05" INSIDE the prefab -- so the
        -- violet ring was drawn under the art and was completely invisible.
        -- The whole affordance was unusable on the only terrain it describes,
        -- and no busted spec could see it: the mock has no art and no depth.
        --
        -- This pins the one number that fixed it. 1.6 is placement.lua's own
        -- KEEPOUT_Y, i.e. the height this codebase already uses for a line that
        -- has to clear a terrain prefab.
        it("draws the rings ABOVE the terrain prefab, not inside it", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()

            assert.is_true(
                Bridge.AMBUSH_DEPLOY_OUTLINE_Y > 1.15,
                "a real Mire's top surface measured 1.150 in the live VM; a ring at or below that is buried"
            )

            local vlines = violet_lines()
            assert.is_true(#vlines > 0, "fixture precondition: a violet ring was drawn")
            local seen = 0
            for _, l in ipairs(vlines) do
                for _, pt in ipairs(l.points or {}) do
                    seen = seen + 1
                    assert.are.equal(
                        Bridge.AMBUSH_DEPLOY_OUTLINE_Y,
                        pt[2],
                        "every violet vertex must sit at the cleared height"
                    )
                end
            end
            -- ...and the red keep-out rings share it, or they would sink instead.
            for _, l in ipairs(blocked_lines()) do
                for _, pt in ipairs(l.points or {}) do
                    seen = seen + 1
                    assert.are.equal(Bridge.AMBUSH_DEPLOY_OUTLINE_Y, pt[2], "red rings must clear the prefab too")
                end
            end
            assert.is_true(seen > 0)
        end)

        it("rings ONLY Concealing pieces -- ordinary terrain gets no violet ring", function()
            -- A plain piece with no skills, far from anything, so no keep-out
            -- ring can cover for a spurious violet one.
            Terrain.register_terrain({
                guid = "plain_rock",
                card_name = "Astarian Pathways",
                owner = "player1",
                position = { 30, 0, 30 },
                footprint = square_fp(30, 30, 8),
                rotation_y = 0,
            })
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()

            assert.are.equal(0, #violet_lines(), "ordinary terrain must not be advertised as an Ambush deploy zone")
            -- ...and the engine agrees: its centre is not a legal ambush drop.
            assert.is_false(
                Terrain.concealing_deploy_ok({ 30, 1, 30 }, BASE_R),
                "fixture precondition: this piece is not Concealing"
            )
        end)

        it("still rings the pieces it CAN erode, and only those", function()
            register_mire(0, 0, "big_mire")
            Terrain.register_terrain({
                guid = "tiny_mire",
                card_name = "Deathshroud Mire",
                owner = "player1",
                position = { 30, 0, 30 },
                footprint = square_fp(30, 30, 0.5),
                rotation_y = 0,
            })
            stage("player1", "Duskwood Prowler")
            Bridge._render_overlays()

            local lines = violet_lines()
            assert.are.equal(1, #lines, "one ring for the piece that eroded, none for the piece that did not")
            assert.is_false(
                Geometry.point_in_polygon({ 30, 30 }, poly_of(lines[1])),
                "and the ring that IS drawn must not have grown to cover the refused piece"
            )
        end)
    end)

    -- =========================================================
    -- 7. Clause 2 -- "Can deploy engaged" is VACUOUS, not work
    -- =========================================================

    describe("game_rules.md:515 clause 2 needs no code", function()
        it("a unit can be deployed straight INTO engagement", function()
            -- Engagement is a property of units already on the table. The
            -- deploying unit does not exist yet, so there is nothing to be
            -- engaged. The proof has to run the deploy to completion and then
            -- ask: a drop 1.6" centre-to-centre from an enemy (0.10" rim-to-rim,
            -- inside Config.ENGAGEMENT_RANGE = 1") both validates AND lands a
            -- unit that Engagement.update immediately marks as engaged.
            --
            -- The earlier form of this test ended on
            --   Engagement.is_engaged("foe") == false or State.units.foe ~= nil
            -- whose right disjunct is unconditionally true two lines after
            -- add_test_unit created that very unit. It could not fail.
            stage("player1", "Barrow Defiler")
            local standee = make_standee("Barrow Defiler")
            Bridge._base_radius_cache["foe"] = BASE_R
            State.add_test_unit({
                unit_id = "foe",
                guid = "foe",
                owner = "player2",
                position = { 12, 1, 13.6 },
            })
            Engagement.update()
            assert.is_false(Engagement.is_engaged("foe"), "precondition: the enemy starts unengaged")

            local res = Bridge.place_unit("player1", 1, { 12, 1, 12 }, standee)
            assert.is_true(res.valid, tostring(res.reason))
            Engagement.update()
            assert.is_true(Engagement.is_engaged(res.unit_id), "the freshly deployed unit is engaged")
            assert.is_true(Engagement.is_engaged_with(res.unit_id, "foe"))
        end)
    end)

    -- =========================================================
    -- 8. End to end -- Bridge.place_unit, not just the predicate
    -- =========================================================

    describe("Bridge.place_unit onto Concealing terrain", function()
        it("deploys an Ambush unit for real and registers Ambush on it", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")

            local res = Bridge.place_unit("player1", 1, P_CLEAR, standee)

            assert.is_true(res.valid, tostring(res.reason))
            local unit = State.units[res.unit_id]
            assert.is_not_nil(unit)
            assert.are.equal(P_CLEAR[1], unit.position[1])
            assert.are.equal(P_CLEAR[3], unit.position[3])
            assert.are.equal("Duskwood Prowler", unit.card_name)
            assert.are.equal("player1", unit.owner)
            assert.is_truthy(EffectRegistry.has_skill(res.unit_id, "Ambush"))
            assert.are.equal(0, #State.deploy_state.staged.player1, "the staged entry is consumed")
        end)

        it("refuses the same call in the mire's rocks, and stages nothing", function()
            register_mire()
            stage("player1", "Duskwood Prowler")
            local standee = make_standee("Duskwood Prowler")

            local res = Bridge.place_unit("player1", 1, P_TALL, standee)

            assert.is_false(res.valid)
            assert.is_nil(res.unit_id)
            assert.are.equal(1, #State.deploy_state.staged.player1, "the staged entry survives a refusal")
        end)
    end)

    -- =========================================================
    -- 9. A ROTATED piece must keep its regions on the piece
    -- =========================================================

    describe("rotated terrain region mapping", function()
        ---Register the same Mire with its footprint physically rotated by
        ---`deg`, exactly as `Placement.confirm_pending` does: the footprint is
        ---world-space (already rotated) and `rotation_y` is read live off the
        ---TTS object.
        local function register_rotated_mire(deg)
            local fp = Geometry.transform_footprint(square_fp(0, 0, HALF), { 0, 0 }, deg)
            Terrain.register_terrain({
                guid = "mire_rot",
                card_name = "Deathshroud Mire",
                owner = "player1",
                position = { 0, 0, 0 },
                footprint = fp,
                rotation_y = deg,
                texture_url = MIRE_VARIANT_4,
            })
            return State.terrain_pieces[#State.terrain_pieces]
        end

        ---How many authored region vertices ended up OFF the piece they belong to.
        local function vertices_outside(entry)
            local fp = Terrain._ensure_footprint(entry)
            local out, total = 0, 0
            for _, region in ipairs(entry.regions or {}) do
                for _, v in ipairs(region.polygon) do
                    total = total + 1
                    if not Geometry.point_in_footprint(v, fp) then
                        out = out + 1
                    end
                end
            end
            return out, total
        end

        it("un-rotates the footprint before deriving the texture extents", function()
            -- Geometry.make_footprint caches the AABB of ALREADY-ROTATED world
            -- polygons, so a 16" square reads 22.63" wide at 45 degrees. Feeding
            -- that to the (u,v) -> local mapping scales every authored polygon
            -- by sqrt(2) about the piece centre.
            local fp45 = Geometry.transform_footprint(square_fp(0, 0, HALF), { 0, 0 }, 45)
            assert.is_true(math.abs((fp45.bounds.max_x - fp45.bounds.min_x) - 16 * math.sqrt(2)) < 1e-6)

            local sx, sz = Geometry.unrotated_extents(fp45, 45)
            assert.is_true(math.abs(sx - 16) < 1e-6, tostring(sx))
            assert.is_true(math.abs(sz - 16) < 1e-6, tostring(sz))
        end)

        it("is a no-op at 0 degrees", function()
            local fp0 = square_fp(0, 0, HALF)
            local sx, sz = Geometry.unrotated_extents(fp0, 0)
            assert.is_true(math.abs(sx - 16) < 1e-9, tostring(sx))
            assert.is_true(math.abs(sz - 16) < 1e-9, tostring(sz))
        end)

        it("keeps a rotated piece's regions inside it, as it does at 0 degrees", function()
            local at0 = register_rotated_mire(0)
            local out0, total0 = vertices_outside(at0)
            assert.are.equal(64, total0, "fixture sanity: variant 4 ships 64 region vertices")
            assert.is_true(out0 <= 1, "baseline at 0 degrees: " .. tostring(out0))

            Terrain.reset()
            local at45 = register_rotated_mire(45)
            local out45, total45 = vertices_outside(at45)
            assert.are.equal(total0, total45)
            assert.is_true(out45 <= out0, string.format("%d of %d vertices off the piece at 45 deg", out45, total45))
        end)

        it("scales regions off the prefab however the footprint is described", function()
            -- Same piece, three descriptions: unrotated; rotated with a
            -- world-space (already rotated) footprint, which is what
            -- Placement.confirm_pending hands over; and the legacy shape where
            -- the footprint is axis-aligned at rotation_y = 0 but the caller
            -- separately reports the piece as turned. Rotation preserves area,
            -- so all three must produce region polygons of the SAME area.
            -- Reading the world AABB doubled it at 45 degrees.
            local base = register_rotated_mire(0)
            local a0 = math.abs(Geometry.polygon_signed_area(base.regions[1].polygon))
            assert.is_true(a0 > 1, "fixture sanity: " .. tostring(a0))

            Terrain.reset()
            local rotated = register_rotated_mire(45)
            local a45 = math.abs(Geometry.polygon_signed_area(rotated.regions[1].polygon))

            Terrain.reset()
            Terrain.register_terrain({
                guid = "mire_legacy",
                card_name = "Deathshroud Mire",
                owner = "player1",
                position = { 0, 0, 0 },
                footprint = square_fp(0, 0, HALF), -- axis-aligned, rotation_y = 0
                rotation_y = 45, -- ...but the piece is reported as turned
                texture_url = MIRE_VARIANT_4,
            })
            local legacy = State.terrain_pieces[#State.terrain_pieces]
            local a_legacy = math.abs(Geometry.polygon_signed_area(legacy.regions[1].polygon))

            assert.is_true(math.abs(a45 - a0) < 1e-6, string.format("rotated %.4f vs %.4f", a45, a0))
            assert.is_true(math.abs(a_legacy - a0) < 1e-6, string.format("legacy %.4f vs %.4f", a_legacy, a0))
        end)

        it("keeps the deploy predicate answering the same way under rotation", function()
            -- The Mire's centre is clear of every rock at any rotation, and a
            -- point just outside the 16" square's rotated corner never is.
            register_rotated_mire(45)
            assert.is_true(Terrain.concealing_deploy_ok({ 0, 1, 0 }, BASE_R))
            assert.is_false(Terrain.concealing_deploy_ok({ 0, 1, 11.5 }, BASE_R))
        end)
    end)
end)

-- =========================================================================
-- S28 Wave 3 -- the `Geometry.offset_polygon` refusals the violet ring rests on
--
-- The affordance's safety argument is one sentence: "drawn implies accepted",
-- and it holds only because `offset_polygon` returns nil rather than a wrong
-- answer whenever the miter construction stops being trustworthy. The sweeps in
-- the affordance block cannot see those refusals -- the shipped Deathshroud Mire
-- erodes cleanly at a 0.75" base, so none of its guards is ever reached from
-- there. The Wave 3 verifier measured exactly that: reverting the bow-tie guard
-- changed NOTHING on a 0.05" sweep through the renderer.
--
-- So they are pinned here, at the level where they are observable: one polygon
-- per guard, each chosen so that guard is the ONLY thing refusing it (measured
-- by reverting each guard in turn against a 3,600-shape x 160-delta sweep -- the
-- other four all still return a polygon for these inputs), plus a control that
-- the same shape offsets fine when it is not asked to do something impossible.
-- =========================================================================

describe("Geometry.offset_polygon refusals", function()
    -- A 10x10 square with a V cut into its top edge: 2.5" wide at the rim,
    -- apex at (5, 5). Concave, which is the shape class authored region
    -- polygons actually come in.
    local V_NOTCH = { { 0, 0 }, { 10, 0 }, { 10, 10 }, { 6.25, 10 }, { 5, 5 }, { 3.75, 10 }, { 0, 10 } }

    -- A 100"-long, 2"-tall sliver. The apex interior angle is about 1.15
    -- degrees, so sin(half) is about 0.010 -- well under MIN_MITER_SIN's 0.2.
    local SLIVER = { { 0, 0 }, { 100, 1 }, { 100, -1 } }
    local BLUNT = { { 0, 0 }, { 100, 60 }, { 100, -60 } }

    local SQUARE_2 = { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }
    local SQUARE_1 = { { -0.5, -0.5 }, { 0.5, -0.5 }, { 0.5, 0.5 }, { -0.5, 0.5 } }

    -- G4 -- the bow-tie guard
    it("refuses an erosion whose ring doubles back through itself", function()
        -- Eroding the V-notch by 1.75" drives the notch apex to (5.00, -2.01):
        -- 2" BELOW the shape's own bottom edge. The ring is a bow-tie. Every
        -- other guard passes it -- the winding survives, the area shrinks from
        -- 93.75 to a positive number, and each vertex is a clean 1.75" from the
        -- two edges it was built against -- so `polygon_is_simple` is the only
        -- thing standing between the caller and a ring whose even-odd fill
        -- reads the doubled-back lobe as OUTSIDE the polygon. That is the hole
        -- the shipped Deathshroud Mire keep-out ring had a base sitting in.
        assert.is_nil(Geometry.offset_polygon(V_NOTCH, -1.75))
    end)

    it("still erodes the same notch by an amount that stays simple", function()
        local ok = Geometry.offset_polygon(V_NOTCH, -0.5)
        assert.is_table(ok, "the guard must not refuse an honest erosion of the same shape")
        assert.is_true(Geometry.polygon_is_simple(ok))
        assert.is_true(math.abs(Geometry.polygon_signed_area(ok)) < math.abs(Geometry.polygon_signed_area(V_NOTCH)))
    end)

    -- G13 -- MIN_MITER_SIN
    it("refuses a corner too sharp to miter", function()
        -- The apex's miter point sits |delta| / sin(half) = 0.1 / 0.010 = 10"
        -- inside a shape that is 2" tall: a spike that resembles nothing the
        -- caller asked for. It passes every area test (the ring shrinks, the
        -- winding holds) and passes the distance test too, because a miter
        -- vertex is exactly |delta| from BOTH edges it was built from however
        -- absurd the angle.
        assert.is_nil(Geometry.offset_polygon(SLIVER, -0.1))
    end)

    it("erodes the same triangle once its apex is blunt", function()
        local ok = Geometry.offset_polygon(BLUNT, -0.1)
        assert.is_table(ok, "a 62-degree apex is well inside MIN_MITER_SIN")
        assert.are.equal(3, #ok)
    end)

    -- G14 -- the area sanity checks
    it("refuses an erosion that collapses the polygon onto its own centre", function()
        -- A 2" square eroded by 1": every vertex lands on the origin, the ring
        -- has zero area, and `area1 * area0 <= 0` is the only guard that says
        -- so. The distance test passes -- the origin really is 1" from all four
        -- edges -- and a degenerate ring is trivially "simple".
        assert.is_nil(Geometry.offset_polygon(SQUARE_2, -1))
        assert.is_table(Geometry.offset_polygon(SQUARE_2, -0.5), "and a 0.5-inch erosion of it is fine")
    end)

    it("refuses an erosion that comes out the far side LARGER than it went in", function()
        -- A 1" square eroded by 3.5". Each corner is thrown 4.95" along its
        -- bisector, past the centre and out the other side, and lands 3.5"+
        -- clear of every original edge -- so the distance test passes. The
        -- winding is preserved (each corner maps to the diagonally opposite
        -- one, two positions around a four-cycle), so the sign test passes. The
        -- result is a clean, simple 6" square of area 36 where an erosion was
        -- asked for. "An eroded ring must shrink" is the only thing that
        -- notices.
        assert.is_nil(Geometry.offset_polygon(SQUARE_1, -3.5))
        assert.is_table(Geometry.offset_polygon(SQUARE_1, -0.2), "and a 0.2-inch erosion of it is fine")
    end)

    -- The dilation twin, `delta > 0 and |area1| <= |area0|`, is NOT pinned, and
    -- deliberately so: a 3,600-shape x 160-delta mutation sweep found no input
    -- for which it is the deciding guard. Every dilation whose even-odd area
    -- collapses is a bow-tie, and `polygon_is_simple` refuses those five lines
    -- later on its own. A spec here could only restate the implementation, so
    -- it is recorded rather than written. See the S28 Wave 3 handoff.

    it("is unchanged by delta = 0 and refuses degenerate input", function()
        assert.is_nil(Geometry.offset_polygon(nil, 1))
        assert.is_nil(Geometry.offset_polygon({ { 0, 0 }, { 1, 0 } }, 1))
        assert.is_nil(Geometry.offset_polygon(SQUARE_2, "1"))
        assert.are.equal(4, #Geometry.offset_polygon(SQUARE_2, 0))
    end)
end)
