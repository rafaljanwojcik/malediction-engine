-- S35 Stage A, steps 3 and 4 -- Rush of Salvation and Trample Through learn
-- real MOVE-legality, and the two fall-open/half-resolve holes around them
-- close. This file is SHARED by both steps:
--
--   * Step 3 (the Rush bundle, this half): 5a -- the two Rush filters REFUSE
--     on a nil trigger context instead of falling open (a reaction-only swift
--     has no attack to respond to on the proactive-listing probe); 5b --
--     rush_absorb refuses a nil destination BEFORE any mutation ("If it does
--     [move], it absorbs" -- no move, no absorb); 4c -- the run is validated
--     as a real move via Movement.validate_move's new additive
--     `opts.max_inches` (tall terrain blocks the path, models/husks block the
--     swept base, the destination must not overlap an obstacle, Flying
--     bypasses), mirrored clause-for-clause between the position_filter and
--     the resolver.
--   * Step 4 (the Trample bundle) appends its effective-SPD and
--     terrain-only-line sections below.
--
-- THE AGREEMENT DOCTRINE from spec/s34_position_defs_spec.lua applies:
-- filter-accept implies resolver-effect, filter-refuse implies the resolver
-- silently drops the same answer -- so every new clause is sampled from BOTH
-- sides, filter AND resolver.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("geometry")
require("terrain")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S35 Rush/Trample move-legality bounds", function()
    ---Every printToAll message, in order.
    local said

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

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
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        said = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units are logical-only (no TTS objects); the button painters would
        -- silently drop every entry. Under test are the def clauses and their
        -- agreement with the resolvers, not the button layer.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    ---@param opts? table
    ---@return string uid
    local function make_unit(opts)
        local uid = State.add_test_unit(opts or {})
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    ---Set up an activation for a unit (the spells_spec helper, verbatim).
    ---@param unit_id string
    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    ---Give a player a card in hand and enough echo.
    ---@param player_key string
    ---@param card_name string
    ---@param echo? number
    local function give_spell(player_key, card_name, echo)
        table.insert(State.players[player_key].hand, card_name)
        State.players[player_key].echo = echo or 10
    end

    ---Register a terrain piece with an explicit square footprint (the
    ---movement_spec helper). center/half are in TTS units; `kind` synthesises
    ---a single full-footprint region of that kind ("tall" or "short").
    local function register_square_terrain(opts)
        local cx, cz = opts.center[1], opts.center[2]
        local h = opts.half or 1.0
        -- S80 (CA-15): `half_z` stretches the square into a wall along z.
        local hz = opts.half_z or h
        local poly = { { cx - h, cz - hz }, { cx + h, cz - hz }, { cx + h, cz + hz }, { cx - h, cz + hz } }
        local fp = Geometry.make_footprint({ poly }, { cx, cz }, 0)
        local regions = nil
        if opts.kind then
            regions = { { kind = opts.kind, polygon = poly } }
        end
        Terrain.register_terrain({
            guid = opts.guid or "tt",
            card_name = opts.card_name or "Test Terrain",
            position = { cx, 0, cz },
            footprint = fp,
            regions = regions,
            skills = {},
        })
    end

    -- ============================================================
    -- 1. Movement.validate_move gains an ADDITIVE third param:
    --    opts.max_inches replaces the SPD bound and NOTHING else.
    --    (4c plumbing -- the primitive both Rush layers reuse.)
    -- ============================================================

    describe("Movement.validate_move opts.max_inches", function()
        it("accepts a destination past SPD but within max_inches", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 0, 0 }, stats = { spd = 4 } })
            assert.is_false(
                Movement.validate_move("u1", { 6, 0, 0 }).valid,
                'control: without opts the SPD bound refuses 6" at spd 4'
            )
            local r = Movement.validate_move("u1", { 6, 0, 0 }, { max_inches = 8 })
            assert.is_true(r.valid, "max_inches = 8 must replace the SPD bound: " .. tostring(r.reason))
        end)

        it("refuses a destination past max_inches", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 0, 0 }, stats = { spd = 4 } })
            local r = Movement.validate_move("u1", { 9, 0, 0 }, { max_inches = 8 })
            assert.is_false(r.valid)
            assert.are.equal("exceeds speed", r.reason)
        end)

        it("replaces ONLY the SPD bound -- a tall region still blocks the run", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 0, 0 }, stats = { spd = 4 } })
            -- S80 (CA-15): a 20"-long wall, not a 1" block -- a move may now
            -- curve round a block within max_inches (s80_ca15_spec G1).
            register_square_terrain({ guid = "wall", center = { 3, 0 }, half = 0.5, half_z = 10, kind = "tall" })
            local r = Movement.validate_move("u1", { 6, 0, 0 }, { max_inches = 8 })
            assert.is_false(r.valid)
            assert.are.equal(
                'path blocked -- no path within 8"',
                r.reason,
                "the LoE clause must be the one refusing, not the SPD bound"
            )
        end)

        it("omitted opts is byte-identical at the SPD boundary", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 0, 0 }, stats = { spd = 4 } })
            assert.is_true(Movement.validate_move("u1", { 4, 0, 0 }).valid)
            local r = Movement.validate_move("u1", { 4.1, 0, 0 })
            assert.is_false(r.valid)
            assert.are.equal("exceeds speed", r.reason)
        end)
    end)

    -- ============================================================
    -- 2. 5a -- the Rush filters refuse on a nil trigger context.
    --    A reaction-only swift has no attack to respond to on the
    --    proactive-listing probe; falling open offered (and door 9
    --    then walked) a cast whose every legitimate path threads
    --    the real ctx (S33 Stage F).
    -- ============================================================

    describe("Rush of Salvation refuses a nil trigger context (5a)", function()
        it("position_filter refuses a drop -- without throwing -- naming the card", function()
            make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
            make_unit({ unit_id = "a1", owner = "player2", position = { 2, 0, 0 } })
            local pf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[2].position_filter

            local ok, accepted, reason = pcall(pf, { 2.4, 0, 0 }, { "a1" }, {}, "player2", nil)

            assert.is_true(ok, "the filter must not throw on a nil trigger context")
            assert.is_false(accepted and true or false, "and must refuse, not fall open")
            assert.truthy(
                reason and reason:find("Rush of Salvation", 1, true),
                "the reason must name the card; got: " .. tostring(reason)
            )
        end)

        it("a proactive cast dispatched with no ctx is refused at slot 1 with nothing spent", function()
            -- The reachable shape: the responder DRAGS the card instead of
            -- answering the swift offer. Phases._action_spell's walk dispatch
            -- threads NO trigger_context (phases.lua door 9's proactive
            -- branch), so with the old fall-open slot 1 offered every ally
            -- and the walk went on to collect a cast. Post-5a the slot has
            -- no candidates and the walk aborts before anything is charged.
            local e1 = make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
            activate_unit(e1)
            make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
            make_unit({ unit_id = "a1", owner = "player2", position = { 5, 0, 0 } })
            give_spell("player2", "Rush of Salvation", 10)
            -- Open the window HONESTLY so can_play_spell's reaction-only gate
            -- passes and the refusal under test is the slot's, not the gate's.
            SpellsSwift.check_timing_window(
                "attack_declared",
                { target_id = "d1", attacker_id = e1, attack_type = "melee" },
                function() end
            )
            assert.is_table(State.pending_decision, "fixture: the window must offer the card")
            assert.are.equal("swift_reaction", State.pending_decision.type, "fixture: the swift offer is up")

            Phases._action_spell("player2", "Rush of Salvation", nil)

            assert.is_true(
                said_anything_about("No valid targets"),
                "slot 1 must find no candidates on a nil ctx; saw: " .. table.concat(said, " | ")
            )
            if State.pending_decision then
                assert.are_not.equal(
                    "action_select_spell_target",
                    State.pending_decision.type,
                    "the absorber picker must never be raised on a nil ctx"
                )
            end
            assert.are.equal(10, State.players.player2.echo, "nothing spent")
            assert.are.same({ 5, 0, 0 }, State.units.a1.position, "no unit moved")
            assert.is_true(#State.players.player2.hand == 1, "the card stays in hand")
        end)
    end)

    -- ============================================================
    -- 3. 5b -- rush_absorb refuses a nil destination BEFORE any
    --    mutation. "If it does [move], it absorbs": no move, no
    --    absorb -- the old shape skipped the move but still
    --    absorbed, a free absorb with no run for a scripted
    --    one-target cast (door 9's full-targets slice).
    -- ============================================================

    describe("rush_absorb with a nil destination (5b)", function()
        it("neither moves nor absorbs", function()
            make_unit({ unit_id = "d1", owner = "player2", position = { 0.5, 0, 0 } })
            make_unit({ unit_id = "a1", owner = "player2", position = { 2, 0, 0 } })
            local ctx = { target_id = "d1" }

            SpellsSwift._swift_resolvers["rush_absorb"](
                Spells.DEFINITIONS["Rush of Salvation"],
                { "a1" },
                "player2",
                ctx
            )

            assert.are.same({ 2, 0, 0 }, State.units.a1.position, "no destination, no move")
            assert.is_nil(ctx.damage_absorber_id, "and no absorb -- the absorb is conditional on the move")
            assert.is_nil(ctx.new_target_id)
        end)
    end)

    -- ============================================================
    -- 4. 4c -- the Rush run is a real MOVE. A destination behind a
    --    tall region is refused at both layers for a ground unit
    --    and allowed for a Flying one (validate_move's own bypass),
    --    which pins the reuse rather than a re-transcription.
    -- ============================================================

    describe("the Rush run must be move-legal (4c)", function()
        ---Defender at the origin, absorber 5" out, a tall wall astride the
        ---straight run (x in [3,4]); the drop is 3" of travel finishing with
        ---rims 0.5" from the defender -- legal by BOTH pre-existing clauses,
        ---so only the new path clause can refuse it.
        local ctx
        local function wall_fixture(absorber_opts)
            make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
            make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
            local opts = absorber_opts or {}
            opts.unit_id = "a1"
            opts.owner = "player2"
            opts.position = { 5, 0, 0 }
            make_unit(opts)
            -- S80 (CA-15): a 20"-long wall -- the Rush run may now curve round
            -- a 1" block, so only a wall no detour within 2xSPD passes refuses.
            register_square_terrain({ guid = "wall", center = { 3.5, 0 }, half = 0.5, half_z = 10, kind = "tall" })
            ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
        end

        it("position_filter refuses a destination whose straight run crosses a tall region", function()
            wall_fixture()
            local pf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[2].position_filter

            local accepted, reason = pf({ 2, 0, 0 }, { "a1" }, {}, "player2", ctx)

            assert.is_false(accepted and true or false, "the run crosses the wall; a move cannot")
            assert.truthy(
                reason and reason:find("Rush of Salvation", 1, true),
                "the reason must name the card; got: " .. tostring(reason)
            )
        end)

        it("the resolver drops the same wall-crossed run unmoved (mirror invariant)", function()
            wall_fixture()

            SpellsSwift._swift_resolvers["rush_absorb"](
                Spells.DEFINITIONS["Rush of Salvation"],
                { "a1", { 2, 0, 0 } },
                "player2",
                ctx
            )

            assert.are.same({ 5, 0, 0 }, State.units.a1.position, "filter-refuse implies resolver-no-op")
            assert.is_nil(ctx.damage_absorber_id, "and no absorb")
            assert.is_nil(ctx.new_target_id)
        end)

        it("a Flying absorber runs over the wall: filter accepts AND the resolver moves it", function()
            wall_fixture({ skills = { "Flying" } })
            local dest = { 2, 0, 0 }
            local pf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[2].position_filter

            assert.is_true(
                pf(dest, { "a1" }, {}, "player2", ctx) and true or false,
                "validate_move's Flying bypass must be inherited, not re-derived"
            )

            SpellsSwift._swift_resolvers["rush_absorb"](
                Spells.DEFINITIONS["Rush of Salvation"],
                { "a1", dest },
                "player2",
                ctx
            )
            assert.are.same(dest, State.units.a1.position, "filter-accept implies resolver-effect")
            assert.are.equal("a1", ctx.damage_absorber_id, "the absorber takes the damage (S55 R-S55-1)")
            assert.is_nil(ctx.new_target_id, "the attack itself is NOT redirected")
        end)
    end)

    -- ============================================================
    -- 4bis. Fix round GM-1 -- Rush slot 1 refuses the raw nil/"-"
    --    stationary sentinel, exactly Trample slot 1's shape. Without
    --    it the filter OFFERED an adjacent speed-less ally (effective
    --    SPD 0 -> max_move 0, and the reach slack covers adjacency)
    --    while slot 2's 4c clause (Movement.validate_move's null-speed
    --    sentinel) refused its EVERY destination, own position
    --    included -- a slot-1/slot-2 mirror break and a 3-echo dead
    --    end. The sentinel stays RAW for the same reason as Trample's:
    --    effective_stat returns 0 for nil/"-" and would conflate
    --    "stationary" with "debuffed to 0".
    --    SESSION OWNER'S RULING (2026-09-06): the pre-S35 "stationary
    --    absorber absorbs in place" path is rules-correct to KILL --
    --    "perform a move" is something a stationary unit cannot do.
    -- ============================================================

    describe("Rush slot 1 refuses a stationary absorber (fix round GM-1)", function()
        local ctx

        ---Attacker, defender, and a speed-less absorber ADJACENT to the
        ---defender -- the exact shape the pre-fix filter offered.
        ---@param absorber_stats table
        local function totem_fixture(absorber_stats)
            make_unit({ unit_id = "e1", owner = "player1", position = { -3, 0, 0 } })
            make_unit({ unit_id = "d1", owner = "player2", position = { 0, 0, 0 } })
            make_unit({
                unit_id = "a1",
                owner = "player2",
                position = { 1.5, 0, 0 }, -- rims touching: inside the reach slack at max_move 0
                stats = absorber_stats,
            })
            ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
        end

        it("candidate_filter refuses a speed-less absorber -- missing stat AND the '-' sentinel", function()
            -- The Primal Totem shape: REAL stationary rows carry no speed
            -- key at all (stats = { defense, health }) -- missing IS the
            -- sentinel, not absent data.
            totem_fixture({ def = 8, hp = 8 })
            local cf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[1].candidate_filter

            assert.is_false(
                cf("a1", {}, {}, "player2", ctx) and true or false,
                "slot 2 refuses this unit's every destination; slot 1 must not offer it"
            )

            State.units.a1.stats = { spd = "-", def = 8, hp = 8 }
            assert.is_false(cf("a1", {}, {}, "player2", ctx) and true or false, "'-' is the same sentinel as nil")
        end)

        it("the resolver drops the same cast unmoved and unabsorbed (mirror invariant)", function()
            totem_fixture({ def = 8, hp = 8 })

            SpellsSwift._swift_resolvers["rush_absorb"](
                Spells.DEFINITIONS["Rush of Salvation"],
                { "a1", { 1.5, 0, 0 } }, -- absorb-in-place: the absorber's own position
                "player2",
                ctx
            )

            assert.are.same({ 1.5, 0, 0 }, State.units.a1.position)
            assert.is_nil(
                ctx.damage_absorber_id,
                "no move, no absorb -- the in-place path died with 4c's validate_move clause (ruled rules-correct)"
            )
            assert.is_nil(ctx.new_target_id)
        end)
    end)

    -- ============================================================
    -- 5. 4a -- the Trample shift bound is EFFECTIVE SPD. Slot 2 and
    --    the resolver both read Combat.effective_stat (the shape
    --    Movement.validate_shift uses); the nil/"-" stationary
    --    sentinel stays on the RAW stat FIRST, because effective_stat
    --    returns 0 for "-" and would conflate "stationary" with
    --    "0 after debuffs".
    -- ============================================================

    describe("Trample Through bounds are effective SPD (4a)", function()
        local def, pf

        before_each(function()
            def = Spells.DEFINITIONS["Trample Through"]
            pf = def.target_slots[2].position_filter
        end)

        ---Forced-March-style stat mod: a bare on_compute_stat handler,
        ---the same pipeline shape spells.lua's own SPD buffs register.
        ---@param uid string
        ---@param delta number
        local function mod_spd(uid, delta)
            Events.on("on_compute_stat", function(p)
                if p.unit_id == uid and p.stat_name == "spd" then
                    p.value = p.value + delta
                end
            end, { source_id = "spec:trample_spd:" .. uid, priority = 3 })
        end

        it('a +3 SPD buff: raw+1" is offered by the filter AND moved by the resolver', function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            mod_spd("tt", 3) -- raw 4 -> effective 7
            local dest = { 5, 1, 0 } -- raw+1": the old raw read refused this point

            assert.is_true(
                pf(dest, { "tt" }, { { "tt" } }, "player1", nil) and true or false,
                "the filter must measure the buffed SPD"
            )

            Spells._resolvers["trample_through"](def, { "tt", dest }, "player1", function() end)
            assert.are.same(dest, State.units.tt.position, "filter-accept implies resolver-effect")
        end)

        it('a +3 SPD buff: effective+0.1" is refused by BOTH layers', function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            mod_spd("tt", 3) -- raw 4 -> effective 7
            local dest = { 7.1, 1, 0 }

            local ok, reason = pf(dest, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false, "the buffed bound is 7, not open-ended")
            assert.is_string(reason, "the refusal must say which bound failed")

            Spells._resolvers["trample_through"](def, { "tt", dest }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt.position, "the resolver dropped the same point silently")
        end)

        it("a -2 SPD debuff: a raw-legal point past effective SPD is refused by BOTH layers", function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            mod_spd("tt", -2) -- raw 4 -> effective 2
            local dest = { 3, 1, 0 } -- raw-legal (<= 4), effective-illegal (> 2)

            local ok, reason = pf(dest, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false, "a debuff must shrink the bound -- the raw read let this through")
            assert.is_string(reason)

            Spells._resolvers["trample_through"](def, { "tt", dest }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt.position, "filter-refuse implies resolver-no-op")
        end)

        it("control: the stationary sentinel stays RAW -- a debuffed-to-0 ally is still offered at slot 1", function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            mod_spd("tt", -4) -- effective 0, raw 4: a zero-length shift is still legal
            local cf = def.target_slots[1].candidate_filter

            assert.is_true(
                cf("tt", {}, {}, "player1", nil) and true or false,
                "candidacy is the raw sentinel; an effective read's 0 would conflate stationary with debuffed"
            )
        end)
    end)

    -- ============================================================
    -- 6. 4b -- the trample line is blocked by TERRAIN (tall or
    --    short), never by units (the card: "a shift that can pass
    --    over and trace LoS through any unit"), and the ally cannot
    --    finish inside an obstacle. Movement.has_shift_los is already
    --    the terrain-only line (its ray loop skips los = unit/husk
    --    hits); the destination clause is validate_shift's own
    --    Terrain.circle_overlaps_region check. NOTE the mock's
    --    Physics.cast is inert ({}), so these pin the GEOMETRIC
    --    terrain layer -- the same one live play depends on for
    --    authored regions.
    -- ============================================================

    describe("the trample line is terrain-blocked, unit-waived (4b)", function()
        local def, pf

        before_each(function()
            def = Spells.DEFINITIONS["Trample Through"]
            pf = def.target_slots[2].position_filter
        end)

        it("a tall region astride the line: filter refuses naming the card, resolver touches nothing", function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "vic", owner = "player2", position = { 1, 1, 0 } })
            register_square_terrain({ guid = "wall", center = { 2.5, 0 }, half = 0.5, kind = "tall" })
            local dest = { 4, 1, 0 } -- within SPD; the line crosses x[2,3]
            local hp_before = State.units.vic.health

            local ok, reason = pf(dest, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false, "the line crosses the wall; a shift cannot")
            assert.truthy(
                reason and reason:find("Trample Through", 1, true),
                "the reason must name the card; got: " .. tostring(reason)
            )

            Spells._resolvers["trample_through"](def, { "tt", dest }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt.position, "refusal is a no-op BEFORE mutation")
            assert.are.equal(hp_before, State.units.vic.health, "the gate sits before the trample enumeration")
        end)

        it("a short region blocks the line too (shift legality, not LoE)", function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            register_square_terrain({ guid = "hedge", center = { 2.5, 0 }, half = 0.5, kind = "short" })
            local dest = { 4, 1, 0 }

            local ok, reason = pf(dest, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false, "short terrain blocks a shift line just like tall")
            assert.is_string(reason)

            Spells._resolvers["trample_through"](def, { "tt", dest }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt.position, "filter-refuse implies resolver-no-op")
        end)

        it("control: a unit standing on the line blocks nothing -- both layers allow, damage lands", function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            make_unit({ unit_id = "vic", owner = "player2", position = { 2, 1, 0 } })
            local dest = { 4, 1, 0 }
            local hp_before = State.units.vic.health

            assert.is_true(
                pf(dest, { "tt" }, { { "tt" } }, "player1", nil) and true or false,
                "units are waived by the card's own words"
            )

            Spells._resolvers["trample_through"](def, { "tt", dest }, "player1", function() end)
            assert.are.same(dest, State.units.tt.position, "the ally completes its shift over the unit")
            assert.are.equal(hp_before - 3, State.units.vic.health, "and the trampled unit takes the 3")
        end)

        it("the ally cannot finish inside an obstacle: a clipped destination is refused by BOTH layers", function()
            make_unit({ unit_id = "tt", owner = "player1", position = { 0, 1, 0 } })
            -- Region x[4.5,5.5]: the line to 3.9 stops short of it, but the
            -- 0.75" base at the destination reaches x=4.65 and clips it.
            register_square_terrain({ guid = "rubble", center = { 5, 0 }, half = 0.5, kind = "short" })
            local dest = { 3.9, 1, 0 }

            local ok, reason = pf(dest, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false, "the base circle overlaps the region")
            assert.truthy(
                reason and reason:find("Trample Through", 1, true),
                "the reason must name the card; got: " .. tostring(reason)
            )

            Spells._resolvers["trample_through"](def, { "tt", dest }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt.position, "filter-refuse implies resolver-no-op")
        end)
    end)
end)
