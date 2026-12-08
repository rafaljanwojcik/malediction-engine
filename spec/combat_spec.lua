require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("terrain")
require("engagement")
require("hud_compat")
require("endgame")
require("combat")
-- Full stack, required for the on_damage_prevented reaction-channel block at
-- the bottom of this file. That block drives a REAL Phases._action_attack (not
-- a hand-fired Events.fire) because the whole defect it pins is an ordering
-- one: the emitter versus the attack tail's own re-prompt. Nothing above this
-- line depends on these; mirrors spec/effects/legacies_spec.lua's list.
require("effects.templates")
require("effects.resolution")
require("actions")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("phases")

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

describe("Combat", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
    end)

    -- =========================================================
    -- parse_pow
    -- =========================================================

    describe("parse_pow", function()
        it("parses standard format", function()
            local p = Combat.parse_pow("5/2")
            assert.are.equal(5, p.hit)
            assert.are.equal(2, p.graze)
        end)

        it("parses single digit", function()
            local p = Combat.parse_pow("3/1")
            assert.are.equal(3, p.hit)
            assert.are.equal(1, p.graze)
        end)

        it("parses double digits", function()
            local p = Combat.parse_pow("12/8")
            assert.are.equal(12, p.hit)
            assert.are.equal(8, p.graze)
        end)

        it("parses zero/zero", function()
            local p = Combat.parse_pow("0/0")
            assert.are.equal(0, p.hit)
            assert.are.equal(0, p.graze)
        end)

        it("handles nil", function()
            local p = Combat.parse_pow(nil)
            assert.are.equal(0, p.hit)
            assert.are.equal(0, p.graze)
        end)

        it("handles dash", function()
            local p = Combat.parse_pow("-")
            assert.are.equal(0, p.hit)
            assert.are.equal(0, p.graze)
        end)
    end)

    -- =========================================================
    -- effective_stat
    -- =========================================================

    describe("effective_stat", function()
        it("returns acc from unit stats", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = 3, pow = "5/2", rng = 8, spd = 4, def = 12, hp = 10 },
            })
            assert.are.equal(3, Combat.effective_stat("u1", "acc"))
        end)

        it("returns def from unit stats", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 14, hp = 10 },
            })
            assert.are.equal(14, Combat.effective_stat("u1", "def"))
        end)

        it("returns spd from unit stats", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 6, def = 12, hp = 10 },
            })
            assert.are.equal(6, Combat.effective_stat("u1", "spd"))
        end)

        it("returns pow_hit parsed from pow string", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            assert.are.equal(5, Combat.effective_stat("u1", "pow_hit"))
        end)

        it("returns pow_graze parsed from pow string", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            assert.are.equal(2, Combat.effective_stat("u1", "pow_graze"))
        end)

        it("returns 0 for nil stat", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = nil, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            assert.are.equal(0, Combat.effective_stat("u1", "acc"))
        end)

        it("returns 0 for dash stat", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = 0, pow = "5/2", rng = "-", spd = 4, def = 12, hp = 10 },
            })
            assert.are.equal(0, Combat.effective_stat("u1", "rng"))
        end)

        it("returns 0 for nonexistent unit", function()
            assert.are.equal(0, Combat.effective_stat("nonexistent", "acc"))
        end)

        it("accepts context parameter", function()
            State.add_test_unit({
                unit_id = "u1",
                stats = { acc = 2, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            -- Context is a no-op in Phase 2C but should not error
            assert.are.equal(2, Combat.effective_stat("u1", "acc", { attack_type = "melee" }))
        end)
    end)

    -- =========================================================
    -- validate_melee_attack
    -- =========================================================

    describe("validate_melee_attack", function()
        it("valid: target within 1 inch with LoE", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 5, 1, 5 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 5.5, 1, 5 },
            })
            local result = Combat.validate_melee_attack("atk", "def")
            assert.is_true(result.valid)
        end)

        it("invalid: target beyond 1 inch", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 5, 1, 0 },
            })
            local result = Combat.validate_melee_attack("atk", "def")
            assert.is_false(result.valid)
            assert.are.equal("target out of melee range", result.reason)
        end)

        it("valid with Reach skill: target at 2.5 inches", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reach", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 2.5, 1, 0 },
            })
            local result = Combat.validate_melee_attack("atk", "def")
            assert.is_true(result.valid)
        end)

        it("invalid with Reach: target beyond 3 inches", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { "Reach" },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 3.5, 1, 0 },
            })
            local result = Combat.validate_melee_attack("atk", "def")
            assert.is_false(result.valid)
        end)

        it("invalid: target is friendly", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 5, 1, 5 },
            })
            State.add_test_unit({
                unit_id = "ally",
                owner = "player1",
                position = { 5.5, 1, 5 },
            })
            local result = Combat.validate_melee_attack("atk", "ally")
            assert.is_false(result.valid)
            assert.are.equal("cannot attack friendly unit", result.reason)
        end)

        it("invalid: attacker not found", function()
            State.add_test_unit({ unit_id = "def", owner = "player2", position = { 5, 1, 5 } })
            local result = Combat.validate_melee_attack("nonexistent", "def")
            assert.is_false(result.valid)
        end)

        it("invalid: target not found", function()
            State.add_test_unit({ unit_id = "atk", owner = "player1", position = { 5, 1, 5 } })
            local result = Combat.validate_melee_attack("atk", "nonexistent")
            assert.is_false(result.valid)
        end)

        it("invalid: LoE blocked", function()
            -- S65 (CA-14): the tagged Physics.cast ray layer is gone; a tall
            -- REGION blocks the line. Headless (no Bridge) melee range is a
            -- CENTRE distance, so the 0.3" bases stand 0.9" apart with a
            -- 0.1" x 3" wall in the 0.3" gap between their rims: every line to
            -- the target's rim (the S64 any-point trace) crosses it.
            State.add_test_unit({ unit_id = "atk", owner = "player1", position = { 5, 1, 5 }, base_radius = 0.3 })
            State.add_test_unit({ unit_id = "def", owner = "player2", position = { 5.9, 1, 5 }, base_radius = 0.3 })
            local poly = { { 5.4, 3.5 }, { 5.5, 3.5 }, { 5.5, 6.5 }, { 5.4, 6.5 } }
            Terrain.register_terrain({
                guid = "wall_combat",
                card_name = "Wall",
                position = { 5.45, 0, 5 },
                footprint = Geometry.make_footprint({ poly }, { 5.45, 5 }, 0),
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
            local result = Combat.validate_melee_attack("atk", "def")
            Terrain.reset()
            assert.is_false(result.valid)
            assert.are.equal("no line of effect", result.reason)
        end)
    end)

    -- =========================================================
    -- validate_ranged_attack
    -- =========================================================

    describe("validate_ranged_attack", function()
        it("valid: target within range with LoS", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 8, 1, 0 },
            })
            local result = Combat.validate_ranged_attack("atk", "def")
            assert.is_true(result.valid)
        end)

        it("invalid: target beyond range", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 2, pow = "4/2", rng = 5, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 8, 1, 0 },
            })
            local result = Combat.validate_ranged_attack("atk", "def")
            assert.is_false(result.valid)
            assert.are.equal("target out of range", result.reason)
        end)

        it("invalid: rng is 0 (melee only)", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 2, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            local result = Combat.validate_ranged_attack("atk", "def")
            assert.is_false(result.valid)
            assert.are.equal("no ranged capability", result.reason)
        end)

        -- S53 fix round 1: "-" is a null stat (Combat.printed_stat_is_null),
        -- so it gets the null reason; "no ranged capability" is the rng-0 case above.
        it("invalid: rng is dash", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 2, pow = "4/2", rng = "-", spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            local result = Combat.validate_ranged_attack("atk", "def")
            assert.is_false(result.valid)
            assert.are.equal("unit has no ranged stats", result.reason)
        end)

        it("invalid: target is friendly", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "ally",
                owner = "player1",
                position = { 5, 1, 0 },
            })
            local result = Combat.validate_ranged_attack("atk", "ally")
            assert.is_false(result.valid)
        end)

        it("invalid: LoS blocked", function()
            -- S65 (CA-14): a tall REGION, not a Physics.cast stub -- a 0.2" x
            -- 4" wall at x = 2.5 across the 0.75" bases' every line.
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                position = { 5, 1, 0 },
            })
            local poly = { { 2.4, -2 }, { 2.6, -2 }, { 2.6, 2 }, { 2.4, 2 } }
            Terrain.register_terrain({
                guid = "wall_combat",
                card_name = "Wall",
                position = { 2.5, 0, 0 },
                footprint = Geometry.make_footprint({ poly }, { 2.5, 0 }, 0),
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
            local result = Combat.validate_ranged_attack("atk", "def")
            Terrain.reset()
            assert.is_false(result.valid)
            assert.are.equal("no line of sight", result.reason)
        end)

        it("valid: attacker is engaged (ranged while engaged is allowed)", function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 2, pow = "4/2", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "melee_enemy",
                owner = "player2",
                -- S65 (CA-14): touching the shooter (centres 1.0", radii 0.75 +
                -- 0.25) and OFF the firing line -- a legal board. The old spot
                -- (0.5" away, 0.75" bases) overlapped the shooter by 1.0" and
                -- read clear only through the endpoint rule (the verifier);
                -- a touching enemy ON the line would screen the shot
                position = { 0, 1, 1.0 },
                base_radius = 0.25,
            })
            State.add_test_unit({
                unit_id = "ranged_target",
                owner = "player2",
                position = { 8, 1, 0 },
            })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("atk"))
            local result = Combat.validate_ranged_attack("atk", "ranged_target")
            assert.is_true(result.valid)
        end)

        it("invalid: attacker not found", function()
            State.add_test_unit({ unit_id = "def", owner = "player2", position = { 5, 1, 0 } })
            local result = Combat.validate_ranged_attack("nonexistent", "def")
            assert.is_false(result.valid)
        end)
    end)

    -- =========================================================
    -- resolve_attack
    -- =========================================================

    describe("resolve_attack", function()
        before_each(function()
            State.add_test_unit({
                unit_id = "atk",
                owner = "player1",
                stats = { acc = 3, pow = "5/2", rng = 8, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "def",
                owner = "player2",
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 13, hp = 8 },
            })
        end)

        it("natural 20 is crit hit", function()
            local r = Combat.resolve_attack("atk", "def", "melee", 20)
            assert.are.equal("crit_hit", r.result_type)
            assert.are.equal(7, r.damage) -- 5 + 2
            assert.is_true(r.is_critical)
        end)

        it("natural 1 is crit graze", function()
            local r = Combat.resolve_attack("atk", "def", "melee", 1)
            assert.are.equal("crit_graze", r.result_type)
            assert.are.equal(1, r.damage)
            assert.is_true(r.is_critical)
        end)

        it("roll + ACC >= DEF is hit", function()
            -- atk acc=3, def def=13. Roll 10: 10+3=13 >= 13 → hit
            local r = Combat.resolve_attack("atk", "def", "melee", 10)
            assert.are.equal("hit", r.result_type)
            assert.are.equal(5, r.damage)
            assert.is_false(r.is_critical)
        end)

        it("roll + ACC < DEF is graze", function()
            -- atk acc=3, def def=13. Roll 9: 9+3=12 < 13 → graze
            local r = Combat.resolve_attack("atk", "def", "melee", 9)
            assert.are.equal("graze", r.result_type)
            assert.are.equal(2, r.damage)
            assert.is_false(r.is_critical)
        end)

        it("nat 20 overrides even if total would miss", function()
            -- Even with acc=-10, a natural 20 is always a crit hit
            State.units["atk"].stats.acc = -10
            local r = Combat.resolve_attack("atk", "def", "melee", 20)
            assert.are.equal("crit_hit", r.result_type)
        end)

        it("nat 1 overrides even if total would hit", function()
            -- Even with acc=100, a natural 1 is always a crit graze
            State.units["atk"].stats.acc = 100
            local r = Combat.resolve_attack("atk", "def", "melee", 1)
            assert.are.equal("crit_graze", r.result_type)
            assert.are.equal(1, r.damage)
        end)

        it("returns correct total", function()
            local r = Combat.resolve_attack("atk", "def", "melee", 15)
            assert.are.equal(15, r.die_value)
            assert.are.equal(3, r.acc)
            assert.are.equal(18, r.total)
            assert.are.equal(13, r.def)
        end)
    end)

    -- =========================================================
    -- apply_damage
    -- =========================================================

    describe("apply_damage", function()
        it("reduces health by amount", function()
            State.add_test_unit({ unit_id = "u1", health = 10, max_health = 10 })
            Combat.apply_damage("u1", 3)
            assert.are.equal(7, State.units["u1"].health)
        end)

        it("clamps health at 0", function()
            State.add_test_unit({ unit_id = "u1", health = 2, max_health = 10 })
            Combat.apply_damage("u1", 5)
            assert.are.equal(0, State.units["u1"].health)
        end)

        it("zero amount is no-op", function()
            State.add_test_unit({ unit_id = "u1", health = 10, max_health = 10 })
            Combat.apply_damage("u1", 0)
            assert.are.equal(10, State.units["u1"].health)
        end)

        it("negative amount is no-op", function()
            State.add_test_unit({ unit_id = "u1", health = 10, max_health = 10 })
            Combat.apply_damage("u1", -3)
            assert.are.equal(10, State.units["u1"].health)
        end)

        it("fires on_damage_dealt event", function()
            State.add_test_unit({ unit_id = "u1", health = 10, max_health = 10 })
            local fired = false
            Events.on("on_damage_dealt", function(data)
                fired = true
                assert.are.equal("u1", data.target_id)
                assert.are.equal(3, data.amount)
                assert.are.equal(7, data.remaining_health)
            end)
            Combat.apply_damage("u1", 3)
            assert.is_true(fired)
        end)

        -- =========================================================
        -- on_lethal_damage continuations (Task B2). Mirrors the drain idiom
        -- already used for on_damage_about_to_be_dealt (this file) and
        -- Combat.process_defeat's on_unit_defeated drain: a handler may push
        -- function(done) onto payload.continuations to defer the rest of the
        -- death (HUD sync + on_damage_dealt + on_complete) until it calls
        -- done() -- e.g. to run a "Last Wail" style prompt before the tail.
        -- =========================================================
        describe("on_lethal_damage continuations", function()
            it("defers on_damage_dealt until a continuation calls done()", function()
                State.add_test_unit({ unit_id = "u1", health = 5, max_health = 10 })
                local held_done = nil
                Events.on("on_lethal_damage", function(data)
                    table.insert(data.continuations, function(done)
                        held_done = done
                    end)
                end)
                local dealt_fired = false
                Events.on("on_damage_dealt", function()
                    dealt_fired = true
                end)
                local completed = false
                Combat.apply_damage("u1", 5, {}, function()
                    completed = true
                end)

                assert.is_false(dealt_fired, "on_damage_dealt must wait for the continuation to call done()")
                assert.is_false(completed)
                assert.is_not_nil(
                    held_done,
                    "the handler's continuation must have been drained (received a done callback)"
                )

                held_done()

                assert.is_true(dealt_fired)
                assert.is_true(completed)
            end)

            it("a throwing continuation does not re-run the tail (on_damage_dealt fires exactly once)", function()
                State.add_test_unit({ unit_id = "u1", health = 5, max_health = 10 })
                Events.on("on_lethal_damage", function(data)
                    table.insert(data.continuations, function(done)
                        done()
                        error("boom -- simulated downstream throw after done() (mirrors S21: 40->32 HP double-fire)")
                    end)
                end)
                local dealt_count = 0
                Events.on("on_damage_dealt", function()
                    dealt_count = dealt_count + 1
                end)
                local complete_count = 0
                Combat.apply_damage("u1", 5, {}, function()
                    complete_count = complete_count + 1
                end)

                assert.are.equal(
                    1,
                    dealt_count,
                    "the tail must be one-shot guarded: a throw after done() must not re-run it"
                )
                assert.are.equal(1, complete_count)
            end)

            it("does not seed continuations for a synchronous (no on_complete) call", function()
                State.add_test_unit({ unit_id = "u1", health = 5, max_health = 10 })
                local seen_continuations = "unset"
                Events.on("on_lethal_damage", function(data)
                    seen_continuations = data.continuations
                end)
                Combat.apply_damage("u1", 5)
                assert.is_nil(
                    seen_continuations,
                    "sync callers (no on_complete) must not receive a continuations table nobody can drain"
                )
            end)

            it("non-lethal damage is unchanged: on_lethal_damage never fires, on_damage_dealt fires once", function()
                State.add_test_unit({ unit_id = "u1", health = 10, max_health = 10 })
                local lethal_fired = false
                Events.on("on_lethal_damage", function()
                    lethal_fired = true
                end)
                local dealt_count = 0
                Events.on("on_damage_dealt", function()
                    dealt_count = dealt_count + 1
                end)
                local completed = false
                Combat.apply_damage("u1", 3, {}, function()
                    completed = true
                end)

                assert.is_false(lethal_fired)
                assert.are.equal(1, dealt_count)
                assert.is_true(completed)
                assert.are.equal(7, State.units["u1"].health)
            end)
        end)

        -- =========================================================
        -- The lethal tail's physical HUD sync (A4 review, BLOCKER).
        --
        -- _after_lethal (combat.lua) pushes -amount to the model AFTER
        -- on_lethal_damage has fired. A handler on that event may take the unit
        -- out of State.units entirely and take ownership of its model --
        -- the Everlasting Heart's handler did (until S220: it reset the HP bar
        -- and parked the standee). Such a handler is synchronous, so the
        -- drain falls straight through to this tail and re-damaged the bar it
        -- had just restored. Both directions are pinned here because the
        -- ORDINARY lethal path is the dominant one and must keep syncing.
        -- =========================================================
        describe("lethal tail HUD sync", function()
            ---Record every obj.call the tail makes for `guid`.
            ---@return table calls
            local function watch_model(guid)
                local calls = {}
                local model = {
                    call = function(fn_name, params)
                        table.insert(calls, { fn = fn_name, params = params or {} })
                    end,
                }
                local orig_get = _G.getObjectFromGUID
                _G.getObjectFromGUID = function(g)
                    if g == guid then
                        return model
                    end
                    return orig_get(g)
                end
                return calls
            end

            it("syncs the model on an ordinary lethal hit (the dominant path)", function()
                State.add_test_unit({ unit_id = "u1", health = 4, max_health = 10, guid = "guid_ordinary" })
                local calls = watch_model("guid_ordinary")

                Combat.apply_damage("u1", 4, {})

                assert.are.equal(1, #calls, "the ordinary lethal path must still push the damage to the HUD")
                assert.are.equal("ModifyHealth", calls[1].fn)
                assert.are.equal(-4, calls[1].params.amount)
                assert.are.equal(0, State.units["u1"].health, "the unit is still in State -- defeat runs in the caller")
            end)

            it("skips the sync when an on_lethal_damage handler removed the unit from State", function()
                State.add_test_unit({ unit_id = "u1", health = 4, max_health = 10, guid = "guid_taken_over" })
                local calls = watch_model("guid_taken_over")
                -- A takeover handler's shape (the Everlasting Heart's until
                -- S220): the handler drops the unit and owns the model.
                Events.on("on_lethal_damage", function(data)
                    State.units[data.target_id] = nil
                end, { source_id = "spec:takeover", priority = 1 })

                local dealt = 0
                Events.on("on_damage_dealt", function()
                    dealt = dealt + 1
                end)

                Combat.apply_damage("u1", 4, {})

                assert.are.equal(0, #calls, "a model whose unit has left the table must not be re-damaged")
                assert.are.equal(1, dealt, "the rest of the tail is unaffected -- only the HUD sync is skipped")
            end)
        end)
    end)

    -- =========================================================
    -- check_defeat
    -- =========================================================

    describe("check_defeat", function()
        it("returns true when health is 0", function()
            State.add_test_unit({ unit_id = "u1", health = 0, max_health = 10 })
            assert.is_true(Combat.check_defeat("u1"))
        end)

        it("returns false when health is positive", function()
            State.add_test_unit({ unit_id = "u1", health = 5, max_health = 10 })
            assert.is_false(Combat.check_defeat("u1"))
        end)

        it("returns false for nonexistent unit", function()
            assert.is_false(Combat.check_defeat("nonexistent"))
        end)
    end)

    -- =========================================================
    -- process_defeat
    -- =========================================================

    describe("process_defeat", function()
        -- The HUD "Activated" flag lives on the standee, not in State, and
        -- nothing on the defeat path cleared it. A unit defeated while
        -- exhausted therefore went back to the reserve still flagged — and
        -- because ModifyCondition is a delta API, the next activation's
        -- set_activated(true) then read as "already armed". reset_health is
        -- the established precedent for cleaning model state on defeat.
        it("clears the standee's Activated HUD flag", function()
            local flag = nil
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid ~= "guid_hudflag" then
                    return orig(guid)
                end
                return {
                    getGUID = function()
                        return guid
                    end,
                    call = function(fn_name, params)
                        if fn_name == "ModifyCondition" and params.name == "Activated" then
                            flag = params.amount
                        end
                    end,
                }
            end
            State.add_test_unit({
                unit_id = "hudflag",
                guid = "guid_hudflag",
                owner = "player1",
                health = 0,
                exhausted = true,
            })
            Combat.process_defeat("hudflag", "killer")
            _G.getObjectFromGUID = orig
            assert.is_not_nil(flag, "defeat must clear the model's Activated flag")
            assert.is_true(flag < 0, "must use a clamped negative, not the amount=0 toggle branch")
        end)

        it("removes unit from State.units", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", health = 0 })
            Combat.process_defeat("u1", "killer")
            assert.is_nil(State.units["u1"])
        end)

        it("clears current_activation when the activating unit dies", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", health = 0 })
            State.current_activation = { unit_id = "u1", ap = 1 }
            Combat.process_defeat("u1", "killer")
            assert.is_nil(
                State.current_activation,
                "activator death must tear down current_activation so the next turn can begin"
            )
            -- last_player must be recorded so alternation still works.
            assert.are.equal("player1", State.activation_order.last_player)
        end)

        it("leaves current_activation alone when a non-activator dies", function()
            State.add_test_unit({ unit_id = "activator", owner = "player1" })
            State.add_test_unit({ unit_id = "victim", owner = "player2", health = 0 })
            State.current_activation = { unit_id = "activator", ap = 2 }
            Combat.process_defeat("victim", "activator")
            assert.is_truthy(State.current_activation)
            assert.are.equal("activator", State.current_activation.unit_id)
        end)

        it("awards mastery to opponent from CARD_DB", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Akhenzan Shieldmage",
                health = 0,
            })
            Combat.process_defeat("u1", "killer")
            -- Akhenzan Shieldmage has echo_cost = 7
            assert.are.equal(7, State.players.player2.mastery)
        end)

        it("moves standard unit card to discard", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Akhenzan Shieldmage",
                health = 0,
            })
            Combat.process_defeat("u1", "killer")
            assert.are.equal(1, #State.players.player1.discard)
            assert.are.equal("Akhenzan Shieldmage", State.players.player1.discard[1])
        end)

        it("moves seeker to seeker_zone instead of discard", function()
            -- Find a seeker name from CARD_DB
            local seeker_name = nil
            if CARD_DB then
                for name, data in pairs(CARD_DB) do
                    if data.card_type == "seeker" then
                        seeker_name = name
                        break
                    end
                end
            end
            if not seeker_name then
                pending("no seeker found in CARD_DB")
                return
            end
            State.add_test_unit({
                unit_id = "s1",
                owner = "player1",
                card_name = seeker_name,
                health = 0,
            })
            Combat.process_defeat("s1", "killer")
            assert.are.equal(0, #State.players.player1.discard)
            assert.is_true(#State.players.player1.seeker_zone > 0)
        end)

        it("dispatches seeker death to Bridge.move_card_to_seeker_zone", function()
            local seeker_name = nil
            if CARD_DB then
                for name, data in pairs(CARD_DB) do
                    if data.card_type == "seeker" then
                        seeker_name = name
                        break
                    end
                end
            end
            if not seeker_name then
                pending("no seeker found in CARD_DB")
                return
            end
            State.add_test_unit({
                unit_id = "s2",
                owner = "player1",
                card_name = seeker_name,
                health = 0,
            })
            State.units["s2"].card_guid = "seeker-card-guid"

            -- combat_spec doesn't require("bridge"); install a minimal Bridge
            -- spy table so combat's dispatch is observable. Save+restore the
            -- global so other tests aren't affected.
            local saved_Bridge = _G.Bridge
            local seeker_zone_calls = {}
            local discard_calls = {}
            _G.Bridge = {
                move_card_to_seeker_zone = function(pk, guid)
                    table.insert(seeker_zone_calls, { pk = pk, guid = guid })
                end,
                move_card_to_discard = function(pk, guid)
                    table.insert(discard_calls, { pk = pk, guid = guid })
                end,
            }

            Combat.process_defeat("s2", "killer")

            _G.Bridge = saved_Bridge

            assert.are.equal(1, #seeker_zone_calls)
            assert.are.equal("player1", seeker_zone_calls[1].pk)
            assert.are.equal("seeker-card-guid", seeker_zone_calls[1].guid)
            assert.are.equal(0, #discard_calls)
        end)

        it("dispatches Reaper's Edge banish to Bridge.move_card_to_banish", function()
            CARD_DB["BanishVictim"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            State.add_test_unit({
                unit_id = "killer",
                owner = "player1",
                attachments = { "Reaper's Edge" },
            })
            State.add_test_unit({
                unit_id = "victim",
                owner = "player2",
                card_name = "BanishVictim",
                health = 0,
            })
            State.units["victim"].card_guid = "victim-card-guid"

            local saved_Bridge = _G.Bridge
            local banish_calls = {}
            local discard_calls = {}
            _G.Bridge = {
                move_card_to_banish = function(pk, guid)
                    table.insert(banish_calls, { pk = pk, guid = guid })
                end,
                move_card_to_discard = function(pk, guid)
                    table.insert(discard_calls, { pk = pk, guid = guid })
                end,
            }

            Combat.process_defeat("victim", "killer")

            _G.Bridge = saved_Bridge

            assert.are.equal(1, #banish_calls)
            assert.are.equal("player2", banish_calls[1].pk)
            assert.are.equal("victim-card-guid", banish_calls[1].guid)
            assert.are.equal(0, #discard_calls)
        end)

        it("fires on_unit_defeated event", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", health = 0 })
            local fired_data = nil
            Events.on("on_unit_defeated", function(data)
                fired_data = data
            end)
            Combat.process_defeat("u1", "killer")
            assert.is_not_nil(fired_data)
            assert.are.equal("u1", fired_data.unit_id)
            assert.are.equal("killer", fired_data.killer_id)
        end)

        -- =========================================================
        -- killer_owner (Task B2). Card effects that read "whenever YOU
        -- defeat an enemy" need the killer's seat, but State.units[killer_id]
        -- is not reliable downstream -- it can already be nil by the time
        -- handlers run (e.g. a mutual Death Throes kill removes the killer's
        -- own unit first). killer_owner must be captured at process_defeat
        -- entry, while the killer is still guaranteed to be present.
        -- =========================================================
        it("captures killer_owner on the defeat payload for a normal kill", function()
            State.add_test_unit({ unit_id = "killer1", owner = "player2" })
            State.add_test_unit({ unit_id = "victim1", owner = "player1", health = 0 })
            local fired_data = nil
            Events.on("on_unit_defeated", function(data)
                fired_data = data
            end)
            Combat.process_defeat("victim1", "killer1")
            assert.is_not_nil(fired_data)
            assert.are.equal("player2", fired_data.killer_owner)
        end)

        it("captures killer_owner even when the killer is removed from State.units before handlers run", function()
            State.add_test_unit({ unit_id = "killer2", owner = "player2" })
            State.add_test_unit({ unit_id = "victim2", owner = "player1", health = 0 })
            local fired_data = nil
            Events.on("on_unit_defeated", function(data)
                -- Simulate a mutual Death Throes kill: the killer's own unit
                -- is already gone from State.units by the time this handler
                -- runs.
                State.units["killer2"] = nil
                fired_data = data
            end)
            Combat.process_defeat("victim2", "killer2")
            assert.is_not_nil(fired_data)
            assert.are.equal(
                "player2",
                fired_data.killer_owner,
                "killer_owner must be captured at entry, before any handler can remove the killer"
            )
        end)

        it("killer_owner is nil (no throw) for a killer-less death", function()
            State.add_test_unit({ unit_id = "victim3", owner = "player1", health = 0 })
            local fired_data = nil
            Events.on("on_unit_defeated", function(data)
                fired_data = data
            end)
            assert.has_no.errors(function()
                Combat.process_defeat("victim3", nil)
            end)
            assert.is_not_nil(fired_data)
            assert.is_nil(fired_data.killer_owner)
        end)

        it("cleans up event handlers for defeated unit", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", health = 0 })
            Events.on("on_some_event", function() end, { source_id = "u1" })
            assert.is_not_nil(Events._handlers_by_source["u1"])
            Combat.process_defeat("u1", "killer")
            assert.is_nil(Events._handlers_by_source["u1"])
        end)

        it("relic-carrier: owner loses mastery penalty", function()
            -- Find a relic name from CARD_DB
            local relic_name = nil
            if CARD_DB then
                for name, data in pairs(CARD_DB) do
                    if data.card_type == "relic" then
                        relic_name = name
                        break
                    end
                end
            end
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.players.player1.mastery = 20
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Akhenzan Shieldmage",
                health = 0,
                attachments = { relic_name },
            })
            Combat.process_defeat("u1", "killer")
            assert.are.equal(10, State.players.player1.mastery) -- 20 - 10
        end)

        it("relic-carrier: mastery penalty does not go below 0", function()
            local relic_name = nil
            if CARD_DB then
                for name, data in pairs(CARD_DB) do
                    if data.card_type == "relic" then
                        relic_name = name
                        break
                    end
                end
            end
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.players.player1.mastery = 3
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                health = 0,
                attachments = { relic_name },
            })
            Combat.process_defeat("u1", "killer")
            assert.are.equal(0, State.players.player1.mastery)
        end)

        -- A3 (S22 carry-over): the death-position capture built
        -- `{unit.position[1], unit.position[2], unit.position[3]}` raw — a
        -- silent {nil,nil,nil} once the carrier's position was ever the
        -- keyed {x=,y=,z=} shape a forced move leaves behind (this one is
        -- live: any relic carrier that was Knockback'd, Pulled, or
        -- Teleported before dying hits this path on defeat). The husk then
        -- spawns with a lost position instead of the death spot. No backing
        -- standee here (getObjectFromGUID stubbed to nil for this guid) so
        -- the engine's logical unit.position is what actually gets read —
        -- same "headless test" fallback the code comment describes; the mock
        -- object's default getPosition() otherwise always resolves and would
        -- paper over the bug.
        it("relic-carrier: captures the death position even when it's the keyed {x,y,z} shape", function()
            local relic_name = nil
            if CARD_DB then
                for name, data in pairs(CARD_DB) do
                    if data.card_type == "relic" then
                        relic_name = name
                        break
                    end
                end
            end
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                guid = "guid_no_standee",
                health = 0,
                attachments = { relic_name },
                position = { x = 4, y = 1, z = 6 },
            })
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_no_standee" then
                    return nil
                end
                return orig(guid)
            end

            local spawned
            Events.on("on_husk_spawned", function(data)
                spawned = data
            end, { source_id = "test_husk_spawn" })

            Combat.process_defeat("u1", "killer")

            _G.getObjectFromGUID = orig
            assert.is_not_nil(spawned)
            assert.are.equal(4, spawned.position[1])
            assert.are.equal(6, spawned.position[3])
            Events.off("test_husk_spawn")
        end)

        -- Item 2 (code review follow-up to A3): Movement.xyz(nil) returns
        -- nil,nil,nil, so `unit.position == nil` now makes death_pos an EMPTY
        -- table {} instead of raising. That table sails into
        -- Endgame.spawn_husk / endgame.lua:55 with no error and no log line —
        -- the husk lands at a nil position silently. We deliberately do NOT
        -- default the position (a different silent-wrong-data bug) or restore
        -- a hard throw (a throw here runs inside process_defeat's
        -- continuation drain and would re-advance the chain, re-running
        -- non-idempotent side effects — the exact S19 hazard the `finalized`
        -- guard exists to prevent). Instead the condition must be LOUD: a
        -- printToAll beacon naming the unit and the site.
        it("relic-carrier: nil position does not crash and is surfaced via a printToAll beacon", function()
            local relic_name = nil
            if CARD_DB then
                for name, data in pairs(CARD_DB) do
                    if data.card_type == "relic" then
                        relic_name = name
                        break
                    end
                end
            end
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                guid = "guid_no_standee",
                health = 0,
                attachments = { relic_name },
            })
            State.units["u1"].position = nil
            local orig = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                if guid == "guid_no_standee" then
                    return nil
                end
                return orig(guid)
            end

            local msgs = {}
            local saved_print = _G.printToAll
            _G.printToAll = function(m)
                table.insert(msgs, m)
            end

            local ok = pcall(Combat.process_defeat, "u1", "killer")

            _G.printToAll = saved_print
            _G.getObjectFromGUID = orig

            assert.is_true(ok, "a defeated relic-carrier with a nil position must not crash process_defeat")

            local beacon = nil
            for _, m in ipairs(msgs) do
                if type(m) == "string" and m:find("u1") then
                    beacon = m
                end
            end
            assert.is_not_nil(beacon, "a nil death position must be surfaced via printToAll, not vanish silently")
        end)

        it("handles unknown card gracefully", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Unknown Card That Does Not Exist",
                health = 0,
            })
            -- Should not error; mastery defaults to 0
            Combat.process_defeat("u1", "killer")
            assert.is_nil(State.units["u1"])
            assert.are.equal(0, State.players.player2.mastery)
        end)

        it("S121: does NOT include attachment echo cost in mastery (July 2026 RB p16)", function()
            -- S121: July 2026 RB p16 "When a unit is defeated, the opponent gains
            -- mastery equal to the defeated unit's cost." -- no attachment term.
            -- Find an attachment with echo_cost
            local att_name = nil
            if CARD_DB then
                for name, data in pairs(CARD_DB) do
                    if data.card_type == "attachment" and data.echo_cost and data.echo_cost > 0 then
                        att_name = name
                        break
                    end
                end
            end
            if not att_name then
                pending("no attachment with echo_cost found")
                return
            end
            local att_cost = CARD_DB[att_name].echo_cost
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                card_name = "Akhenzan Shieldmage",
                health = 0,
                attachments = { att_name },
            })
            Combat.process_defeat("u1", "killer")
            -- 7 (unit) only
            assert.is_true(att_cost > 0, "PRECONDITION: the kit costs echo")
            assert.are.equal(7, State.players.player2.mastery)
        end)

        -- ==================================================================
        -- Phase 2H-16: per-model HUD sync on death.
        -- The physical standee carries its own state.health.current inside
        -- the RSS_Model script — damage syncs via HudCompat.modify_health,
        -- but death never reset it. The standee returned to reserve showing
        -- e.g. 2/12, then its next deployment drifted from engine health.
        -- process_defeat must reset the standee's HP so the bar shows max
        -- as soon as it is back in the pool.
        -- ==================================================================

        it("resets the standee's physical HP to max before returning it", function()
            local reset_calls = {}
            local orig = HudCompat.reset_health
            HudCompat.reset_health = function(obj, max_health)
                table.insert(reset_calls, { obj = obj, max_health = max_health })
            end

            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                health = 0,
                max_health = 12,
                guid = "standee-guid",
            })
            Combat.process_defeat("u1", "killer")

            HudCompat.reset_health = orig
            assert.are.equal(
                1,
                #reset_calls,
                "process_defeat must reset the physical HP bar; "
                    .. "without it, redeployed standees drift from engine health"
            )
            assert.are.equal(12, reset_calls[1].max_health)
        end)

        it("skips the HP reset when the standee GUID cannot be resolved", function()
            local reset_calls = {}
            local orig_reset = HudCompat.reset_health
            local orig_get = _G.getObjectFromGUID
            HudCompat.reset_health = function(obj, max_health)
                table.insert(reset_calls, { obj = obj, max_health = max_health })
            end
            _G.getObjectFromGUID = function()
                return nil
            end

            State.add_test_unit({ unit_id = "u1", owner = "player1", health = 0, max_health = 12 })
            Combat.process_defeat("u1", "killer")

            HudCompat.reset_health = orig_reset
            _G.getObjectFromGUID = orig_get
            assert.are.equal(0, #reset_calls)
        end)

        -- =========================================================
        -- Async core (on_complete 3rd arg). When no on-defeat handler
        -- queues a deferred prompt, the whole defeat resolves
        -- synchronously and on_complete fires inline before
        -- process_defeat returns — identical to the 2-arg fast path.
        -- =========================================================

        it("calls on_complete synchronously after a normal defeat", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", health = 0 })
            local completed = false
            Combat.process_defeat("u1", "killer", function()
                completed = true
            end)
            assert.is_true(completed, "on_complete must fire for a synchronous defeat")
            assert.is_nil(State.units["u1"])
        end)

        it("calls on_complete even when the unit is already missing (early return)", function()
            local completed = false
            Combat.process_defeat("missing_unit", nil, function()
                completed = true
            end)
            assert.is_true(completed, "early-return must still keep the caller's chain alive")
        end)

        it("clears current_activation BEFORE on_complete fires when the active unit dies", function()
            State.add_test_unit({ unit_id = "u1", owner = "player1", health = 0 })
            State.current_activation = { unit_id = "u1", ap = 1 }
            local activation_at_complete = "unset"
            Combat.process_defeat("u1", "killer", function()
                activation_at_complete = State.current_activation
            end)
            assert.is_nil(
                activation_at_complete,
                "the activation handoff must be done before the caller's on_complete runs"
            )
        end)

        -- =========================================================
        -- S27 B3 — the defeat path must move the RIGHT physical card.
        --
        -- `unit.attachments` holds bare card NAMES, so before the GUID
        -- binding the only way Bridge.move_attachment_card_to_discard could
        -- find a card was to scan getAllObjects for a name match near the
        -- dead unit's card anchor. That scan is ambiguous by construction: a
        -- neighbour in the deployed row can carry a same-named item, and one
        -- unit can carry two copies of the same item (Man-at-Arms' second
        -- slot). `unit.attachment_guids` -- dense, "" = unbound, read through
        -- EffectRegistry.attachment_guid -- disambiguates it. This block pins
        -- that the defeat path actually hands the GUID over, that it indexes
        -- the GUID list by the attachment's own POSITION rather than by "how
        -- many cards have I moved so far", and that the unbound case is loud.
        -- =========================================================
        describe("attachment card GUID hand-off", function()
            local calls, beacons, saved_bridge, saved_print, bridge_result

            before_each(function()
                calls = {}
                beacons = {}
                -- What the Bridge reports back about the move. `true` = the
                -- card was found and moved (by GUID or by the name scan);
                -- `false` = neither found it, so a card is stranded on the
                -- table with no engine record of where.
                bridge_result = true
                saved_bridge = _G.Bridge
                saved_print = _G.printToAll
                -- combat_spec does not require("bridge"); a minimal spy table
                -- is enough because combat feature-detects every Bridge call.
                _G.Bridge = {
                    move_attachment_card_to_discard = function(pk, name, anchor, guid)
                        table.insert(calls, { pk = pk, name = name, anchor = anchor, guid = guid })
                        return bridge_result
                    end,
                }
                _G.printToAll = function(msg)
                    table.insert(beacons, tostring(msg))
                end
            end)

            after_each(function()
                _G.Bridge = saved_bridge
                _G.printToAll = saved_print
            end)

            ---First captured beacon containing every needle, or nil.
            ---@param needles string[]
            ---@return string|nil
            local function beacon_mentioning(needles)
                for _, m in ipairs(beacons) do
                    local hit = true
                    for _, n in ipairs(needles) do
                        if not m:find(n, 1, true) then
                            hit = false
                        end
                    end
                    if hit then
                        return m
                    end
                end
                return nil
            end

            ---@param attachments string[]
            ---@param guids string[]|nil nil = the pre-S27 save shape
            local function dead_unit_with(attachments, guids)
                State.add_test_unit({
                    unit_id = "u1",
                    owner = "player1",
                    health = 0,
                    position = { 4, 1, 6 },
                    attachments = attachments,
                })
                State.units["u1"].attachment_guids = guids
            end

            it("passes each attachment's bound card GUID as the 4th argument", function()
                dead_unit_with({ "Great Shield", "Feral Gauntlets" }, { "shield_guid", "gauntlets_guid" })

                Combat.process_defeat("u1", "killer")

                assert.are.equal(2, #calls)
                assert.are.equal("Great Shield", calls[1].name)
                assert.are.equal("shield_guid", calls[1].guid)
                assert.are.equal("Feral Gauntlets", calls[2].name)
                assert.are.equal("gauntlets_guid", calls[2].guid)
                -- The first three arguments must be untouched by the widening.
                assert.are.equal("player1", calls[1].pk)
                assert.are.equal(4, calls[1].anchor[1])
                assert.are.equal(6, calls[1].anchor[3])
            end)

            -- The relic is SKIPPED by the discard loop but still occupies a
            -- slot in `unit.attachments`, so the GUID index and a "cards moved
            -- so far" counter diverge the moment a relic sits ahead of an
            -- item. An implementation that counts moves hands the item the
            -- RELIC's GUID -- and the bridge would then fling the relic card,
            -- which the relic-return branch above is separately moving, into
            -- the discard pile.
            it("indexes the GUID list by attachment position, not by cards moved", function()
                dead_unit_with({ "Boots of Celerity", "Great Shield" }, { "relic_guid", "shield_guid" })

                Combat.process_defeat("u1", "killer")

                assert.are.equal(1, #calls, "the relic must not be discarded with the items")
                assert.are.equal("Great Shield", calls[1].name)
                assert.are.equal("shield_guid", calls[1].guid)
            end)

            it("still attempts the name-scan fallback for an unbound attachment", function()
                -- No attachment_guids field at all: the pre-S27 save shape.
                -- State.deserialize does no field defaulting, so this is
                -- exactly how a save written before the binding loads back.
                dead_unit_with({ "Great Shield" }, nil)

                Combat.process_defeat("u1", "killer")

                assert.are.equal(1, #calls, "an unbound attachment must still attempt the name-scan fallback")
                assert.is_nil(calls[1].guid)
            end)

            it('maps the "" sentinel to nil without disturbing the bound entry', function()
                dead_unit_with({ "Great Shield", "Feral Gauntlets" }, { "", "gauntlets_guid" })

                Combat.process_defeat("u1", "killer")

                assert.are.equal(2, #calls)
                assert.is_nil(calls[1].guid, 'the "" sentinel must never reach the Bridge')
                assert.are.equal("gauntlets_guid", calls[2].guid)
            end)

            -- =====================================================
            -- S27 FIX 4 — warn on the OUTCOME, not on what was merely
            -- unavailable.
            --
            -- The first cut of this warning fired on `not att_guid`, i.e. on
            -- the branch that almost always SUCCEEDS: unbound -> the Bridge
            -- name-scans the dock -> finds the card -> moves it. That is the
            -- state of every attachment equipped through Barter and Call to
            -- Arms, and of EVERY attachment in a game already in progress when
            -- an S27 build is pushed — so
            --
            -- ⚠️ THAT LIST SHRANK TWICE, and this copy went stale before it
            -- was corrected the first time (S28 Stage B review). "Rummage" has
            -- never existed in this repo at all; Reforge was fixed in S27;
            -- Decree of Valcaris and Deadly Bargain now snapshot {name, guid}
            -- pairs and equip three-arg (S28 B1); and transfer_attachments'
            -- discard fallback now passes the GUID (S28 B1).
            --
            -- ⚠️ AND S39 TOOK BARTER AND CALL TO ARMS OFF IT (CA-41). They no
            -- longer "remain unbound because they source the item from the
            -- DECK": Bridge.take_deck_card_to_attachment_slot pulls the card
            -- out of the box onto the dock and Phases.mirror_deck_equip binds
            -- the GUID it hands back. What still reaches the unbound branch is
            -- a legacy save, the headless case (no deck object at all), and the
            -- unbound-equip sites the audit records under CA-41's "out of
            -- scope". The authority is the corrected copy at lua/combat.lua's
            -- defeat sweep — keep this one matching it.
            -- it spammed both players with developer jargon on a non-event.
            -- Meanwhile the branch that genuinely strands a card (a bound
            -- GUID whose object is dead AND a scan that finds nothing, which
            -- the Bridge reports by returning false) printed nothing at all,
            -- because `att_guid` was non-nil.
            -- =====================================================
            it("warns when the Bridge reports it could not find the card", function()
                bridge_result = false
                dead_unit_with({ "Great Shield" }, { "dead_guid" })

                Combat.process_defeat("u1", "killer")

                assert.are.equal(1, #calls)
                assert.is_not_nil(
                    beacon_mentioning({ "u1", "Great Shield" }),
                    "a bound GUID whose object is gone and whose name scan missed strands a card — say so"
                )
            end)

            it("warns when an unbound attachment's name scan finds nothing either", function()
                bridge_result = false
                dead_unit_with({ "Great Shield" }, nil)

                Combat.process_defeat("u1", "killer")

                assert.is_not_nil(beacon_mentioning({ "u1", "Great Shield" }))
            end)

            it("stays quiet when the Bridge moved the card, bound or not", function()
                dead_unit_with({ "Great Shield" }, { "shield_guid" })

                Combat.process_defeat("u1", "killer")

                assert.is_nil(beacon_mentioning({ "u1", "Great Shield" }), "a card that was moved is not an orphan")
            end)

            it("stays quiet for an UNBOUND attachment the name scan moved", function()
                -- The regression this pins: every pre-S27 attachment, and
                -- every attachment equipped by a path that does not bind,
                -- takes this branch on every defeat. It is the normal case.
                dead_unit_with({ "Great Shield", "Feral Gauntlets" }, { "", "gauntlets_guid" })

                Combat.process_defeat("u1", "killer")

                assert.are.equal(0, #beacons, "the benign unbound-but-found case must not print to both players")
            end)
        end)

        -- =========================================================
        -- S27 FIX 2 — the relic-carrier defeat path must find the relic's
        -- physical card even when `unit.relic_card_guid` is absent or stale.
        --
        -- `relic_card_guid` is a SECOND copy of a fact `unit.attachment_guids`
        -- already holds, and only Bridge.attach_relic_to_unit writes it. Every
        -- path that MOVES a relic between units goes through
        -- EffectRegistry.unequip_attachment/equip_attachment, which carry the
        -- binding across and leave `relic_card_guid` untouched — so after the
        -- deploy-phase swap the receiving carrier has no field at all, and the
        -- giver keeps a field naming a card that is now under someone else.
        --
        -- The cost is permanent: Bridge.return_relic_to_deck is skipped, the
        -- relic card sits orphaned on the board, and Endgame.spawn_husk still
        -- pushes the relic NAME to the logical deck bottom — so the logical
        -- and physical relic decks disagree by one card for the rest of the
        -- game.
        -- =========================================================
        describe("relic card GUID on carrier defeat", function()
            local returned, beacons, saved_bridge, saved_print

            before_each(function()
                returned = {}
                beacons = {}
                saved_bridge = _G.Bridge
                saved_print = _G.printToAll
                _G.Bridge = {
                    return_relic_to_deck = function(guid)
                        table.insert(returned, guid)
                    end,
                    move_attachment_card_to_discard = function()
                        return true
                    end,
                }
                _G.printToAll = function(msg)
                    table.insert(beacons, tostring(msg))
                end
            end)

            after_each(function()
                _G.Bridge = saved_bridge
                _G.printToAll = saved_print
            end)

            ---@param needle string
            ---@return string|nil
            local function beacon_mentioning(needle)
                for _, m in ipairs(beacons) do
                    if m:find(needle, 1, true) then
                        return m
                    end
                end
                return nil
            end

            ---A carrier holding an ITEM in slot 1 and the relic in slot 2, so
            ---an implementation that reads `attachment_guids[1]`, or counts
            ---its way along, is caught rather than accidentally right.
            ---@param guids string[]|nil nil = the pre-S27 save shape
            ---@param relic_card_guid string|nil
            local function dead_carrier(guids, relic_card_guid)
                State.add_test_unit({
                    unit_id = "u1",
                    owner = "player1",
                    health = 0,
                    position = { 4, 1, 6 },
                    attachments = { "Great Shield", "Boots of Celerity" },
                })
                State.units["u1"].attachment_guids = guids
                State.units["u1"].relic_card_guid = relic_card_guid
            end

            it("returns the relic bound at the relic's own index, not slot 1", function()
                dead_carrier({ "shield_guid", "relic_guid" }, nil)

                Combat.process_defeat("u1", "killer")

                assert.are.same({ "relic_guid" }, returned)
            end)

            it("resolves the card after a deploy swap left no relic_card_guid", function()
                -- Exactly the shape _deploy_swap_execute produces on the
                -- RECEIVING unit: binding carried across by equip_attachment's
                -- third argument, field never written by anyone.
                dead_carrier({ "shield_guid", "relic_guid" }, nil)

                Combat.process_defeat("u1", "killer")

                assert.are.same({ "relic_guid" }, returned)
                assert.is_nil(beacon_mentioning("orphan"), "a resolvable card is not an orphan")
            end)

            it("prefers the binding over a STALE relic_card_guid", function()
                -- Two carriers swapping relics leaves BOTH fields naming the
                -- card that is now under the other unit. Trusting the field
                -- here yanks a live carrier's relic into the deck and orphans
                -- the dead one's — strictly worse than doing nothing.
                dead_carrier({ "shield_guid", "fresh_relic_guid" }, "stale_relic_guid")

                Combat.process_defeat("u1", "killer")

                assert.are.same({ "fresh_relic_guid" }, returned)
            end)

            it("falls back to relic_card_guid when the relic has no bound card", function()
                -- The Everkeep Reliquary swap's shape: it re-equips two-arg,
                -- so equip_attachment settles the new relic's binding to ""
                -- (never a hole), then writes the fresh field itself.
                dead_carrier({ "shield_guid", "" }, "everkeep_pick_guid")

                Combat.process_defeat("u1", "killer")

                assert.are.same({ "everkeep_pick_guid" }, returned)
            end)

            it("falls back to relic_card_guid on a save with no attachment_guids", function()
                dead_carrier(nil, "legacy_relic_guid")

                Combat.process_defeat("u1", "killer")

                assert.are.same({ "legacy_relic_guid" }, returned)
            end)

            it("warns, and returns nothing, only when neither names a card", function()
                dead_carrier({ "shield_guid", "" }, nil)

                Combat.process_defeat("u1", "killer")

                assert.are.equal(0, #returned, "no GUID means no card to return — do not guess")
                assert.is_not_nil(beacon_mentioning("orphan"))
            end)
        end)
    end)

    -- =========================================================
    -- roll_die
    -- =========================================================

    describe("roll_die", function()
        it("returns _die_override value", function()
            Combat._die_override = 17
            local got = nil
            Combat.roll_die("player1", function(val)
                got = val
            end)
            assert.are.equal(17, got)
        end)

        it("clears _die_override after use", function()
            Combat._die_override = 10
            Combat.roll_die("player1", function() end)
            assert.is_nil(Combat._die_override)
        end)

        it("calls callback with value", function()
            Combat._die_override = 5
            local called = false
            Combat.roll_die("player2", function(val)
                called = true
                assert.are.equal(5, val)
            end)
            assert.is_true(called)
        end)

        -- Phase 2H-17: die-roll prompts carry a reason (+ optional attacker/
        -- target card names) so the UI can render "SMITE — Red: roll your
        -- d20 (UnitX → EnemyY)" instead of the generic "ROLL".
        it("forwards context to pending_decision when no override", function()
            Combat._die_override = nil
            Combat.roll_die("player1", function() end, {
                reason = "smite",
                attacker_card = "Citadel Paladin",
                target_card = "Goblin",
            })
            local d = State.pending_decision
            assert.is_not_nil(d)
            assert.are.equal("die_roll", d.type)
            assert.are.equal("smite", d.context.reason)
            assert.are.equal("Citadel Paladin", d.context.attacker_card)
            assert.are.equal("Goblin", d.context.target_card)
            State.pending_decision = nil
        end)

        it("passes empty context table when omitted", function()
            Combat._die_override = nil
            Combat.roll_die("player1", function() end)
            assert.is_not_nil(State.pending_decision)
            assert.are.same({}, State.pending_decision.context)
            State.pending_decision = nil
        end)

        -- 2026-08-04 sweep Item 2: several call sites (e.g. Tempest
        -- Scepter's path_drain, effects/legacies.lua:~1572) are blocked
        -- inside a continuation reachable ONLY from this callback, and need
        -- a way to advance their own drain instead of stalling when the
        -- die_roll prompt can't be rendered. roll_die copies an optional
        -- context.on_refused onto the decision it raises so State's shared
        -- refusal mechanism (state.lua) reaches the call site.
        it("copies context.on_refused onto the die_roll decision it raises", function()
            Combat._die_override = nil
            local refused_called = false
            Combat.roll_die("player1", function() end, {
                on_refused = function()
                    refused_called = true
                end,
            })
            local d = State.pending_decision
            assert.is_not_nil(d)
            assert.is_function(d.on_refused)
            d.on_refused(d)
            assert.is_true(refused_called)
            State.pending_decision = nil
        end)
    end)

    -- =========================================================
    -- resolve_retaliation
    -- =========================================================

    describe("resolve_retaliation", function()
        it("deals damage to target", function()
            State.add_test_unit({
                unit_id = "ret",
                owner = "player2",
                position = { 5, 1, 5 },
                stats = { acc = 2, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player1",
                position = { 5.5, 1, 5 },
                health = 10,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            -- Force a hit: roll 10, acc 2, total 12 >= def 10 → hit, damage 4
            Combat._die_override = 10
            local result = nil
            Combat.resolve_retaliation("ret", "target", function(r)
                result = r
            end)
            assert.is_not_nil(result)
            assert.are.equal("hit", result.result_type)
            assert.are.equal(6, State.units["target"].health) -- 10 - 4
        end)

        it("triggers defeat if target health reaches 0", function()
            State.add_test_unit({
                unit_id = "ret",
                owner = "player2",
                position = { 5, 1, 5 },
                stats = { acc = 2, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player1",
                position = { 5.5, 1, 5 },
                health = 1,
                max_health = 10,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            -- Force crit graze: still 1 damage which kills target at 1 HP
            Combat._die_override = 1
            Combat.resolve_retaliation("ret", "target", function() end)
            assert.is_nil(State.units["target"]) -- defeated and removed
        end)

        it("fires on_retaliation_resolved event", function()
            State.add_test_unit({
                unit_id = "ret",
                owner = "player2",
                position = { 5, 1, 5 },
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player1",
                position = { 5.5, 1, 5 },
                health = 20,
                max_health = 20,
            })
            Combat._die_override = 10
            local fired = false
            Events.on("on_retaliation_resolved", function()
                fired = true
            end)
            Combat.resolve_retaliation("ret", "target", function() end)
            assert.is_true(fired)
        end)

        -- Phase 2H-50 §60 follow-up: live-TTS report 2026-05-26 — Knockback
        -- popup didn't appear on a free-hit. Root cause: resolve_retaliation
        -- called apply_damage directly without firing on_attack_hit_pre_damage,
        -- so the generic Knockback subscriber never saw the trigger. This
        -- spec drives the fix: a retaliator with Knockback 4 (Horned Helmet)
        -- must push the target before damage applies.
        it("fires on_attack_hit_pre_damage so Knockback triggers on a free hit", function()
            State.add_test_unit({
                unit_id = "ret",
                card_name = "Soldier",
                owner = "player2",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                card_name = "Runner",
                owner = "player1",
                position = { 1, 1, 0 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            EffectRegistry.equip_attachment("ret", "Horned Helmet") -- Knockback 4

            -- Force a hit (acc=5+helm power=6, die=15 → total 21 vs def 10).
            Combat._die_override = 15
            Combat.resolve_retaliation("ret", "target", function() end, "free_hit")

            -- Target should have been pushed 4" away from x=0 before
            -- damage applied (push fires pre-damage per game_rules.md:522).
            local pos = State.units["target"].position
            local target_x = pos.x or pos[1]
            assert.is_true(target_x > 4.5, "expected target pushed past x=4.5 on free hit, got " .. tostring(target_x))
        end)

        -- =========================================================
        -- S24 Stage 2: the retaliation die roll had no on_refused
        -- =========================================================
        -- `callback` is this function's only terminal on the rolled path
        -- (_post_retal -> _run_tail -> _finish, all inside the die callback),
        -- and every caller uses it to advance a sequential retaliation drain
        -- (actions.lua:564 / :774 / :1246 / :1665, phases.lua:915,
        -- effects/skills.lua:1500 / :1606). An unrenderable prompt is a
        -- REFUSAL, not a throw: set_pending_decision clears the slot, finds no
        -- on_refused and returns -- so before the fix the drain never advanced
        -- and the turn froze mid-chain with nothing printed (G1).
        describe("die-roll refusal (on_refused)", function()
            local function setup_pair()
                State.add_test_unit({
                    unit_id = "ret",
                    card_name = "Revenant",
                    owner = "player2",
                    position = { 5, 1, 5 },
                    stats = { acc = 20, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "target",
                    card_name = "Runner",
                    owner = "player1",
                    position = { 5.5, 1, 5 },
                    health = 10,
                    max_health = 10,
                    stats = { acc = 0, pow = "3/1", rng = 0, spd = 4, def = 1, hp = 10 },
                })
            end

            ---Make the die_roll prompt unrenderable, exactly as
            ---spec/effects/skills_spec.lua's on_refused specs do.
            local function break_die_prompt()
                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end
            end

            before_each(function()
                Combat._die_override = nil
                Combat._die_override_persist = false
                State._decision_auto_resolver = nil
                State._on_pending_decision = nil
                State.pending_decision = nil
            end)

            after_each(function()
                State._on_pending_decision = nil
                State.pending_decision = nil
            end)

            it("advances the caller's drain exactly once instead of freezing it", function()
                setup_pair()
                break_die_prompt()

                local calls = 0
                Combat.resolve_retaliation("ret", "target", function()
                    calls = calls + 1
                end, "retaliation")
                assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ retaliate = true }) -- S52: accept; the die prompt is broken

                assert.are.equal(1, calls, "the retaliation callback must fire exactly once, not zero (frozen chain)")
                assert.are.equal(10, State.units["target"].health, "no roll happened, so no damage was ever applied")
                assert.is_nil(State.pending_decision, "the unrenderable decision must not be left stuck in the slot")
            end)

            it("prints one player-visible line naming the effect", function()
                setup_pair()
                break_die_prompt()

                local msgs = {}
                local saved_print = _G.printToAll
                _G.printToAll = function(m)
                    table.insert(msgs, m)
                end

                Combat.resolve_retaliation("ret", "target", function() end, "free_hit")
                assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ retaliate = true }) -- S52: accept; the die prompt is broken

                _G.printToAll = saved_print

                local beacon = nil
                for _, m in ipairs(msgs) do
                    if type(m) == "string" and m:find("die roll could not be prompted", 1, true) then
                        beacon = m
                    end
                end
                assert.is_not_nil(beacon, "a silently lost retaliation is indistinguishable from 'nothing happened'")
                assert.is_truthy(beacon:find("Free hit", 1, true), "the beacon names the mechanic that was lost")
                assert.is_truthy(beacon:find("Revenant", 1, true))
                assert.is_truthy(beacon:find("Runner", 1, true))
            end)

            -- Deliberate ruling, checked against _run_tail: on this path no
            -- roll happened, so `target_was_defeated` is false and _run_tail
            -- reduces to _finish -- nothing (no Cleave drain) is skipped. What
            -- _finish would still do is fire on_retaliation_resolved with
            -- `result = nil`, announcing a swing that never happened to
            -- handlers Events.fire does NOT pcall. resolve_retaliation's own
            -- "retaliator no longer exists" early-out (combat.lua:1119-1124)
            -- already defines the terminal for "no retaliation occurred":
            -- callback(nil), no event. This matches it.
            it("does not announce on_retaliation_resolved for a swing that never happened", function()
                setup_pair()
                break_die_prompt()

                local fired = false
                Events.on("on_retaliation_resolved", function()
                    fired = true
                end, { source_id = "refusal_probe" })

                local got_result = "unset"
                Combat.resolve_retaliation("ret", "target", function(r)
                    got_result = r
                end, "retaliation")
                assert.are.equal("retaliation_offer", State.pending_decision and State.pending_decision.type)
                State.resolve_decision({ retaliate = true }) -- S52: accept; the die prompt is broken

                assert.is_false(fired, "no swing resolved, so no on_retaliation_resolved")
                assert.is_nil(got_result, "callback(nil) — the same terminal shape as the no-retaliator early-out")
                Events.off("refusal_probe")
            end)
        end)
    end)

    -- =========================================================
    -- S24 Stage 8 — on_damage_prevented as an async reaction channel
    -- =========================================================
    --
    -- MEASURED BEFORE (this exact scenario, driven through
    -- Phases._action_attack): the emitter fired BARE and apply_damage's
    -- on_complete ran on the very next statement, so the raise order was
    --     divine_retribution   -> player1   (painted, seat handed over)
    --     action_choose_action -> player2   (the attack tail, one statement on)
    -- i.e. the reaction was clobbered off the screen the instant it went up.
    -- `rescue_on_clobber` pushed it back onto the queue, where it stayed:
    -- the queue only promotes into an EMPTY slot and every production callback
    -- raises the next prompt, so it did not resurface until the following
    -- round's initiative bid — a reaction to an attack, answered in an
    -- unrelated context a round later.
    --
    -- MEASURED AFTER: only divine_retribution is raised; action_choose_action
    -- appears exactly once, and only once the reaction has resolved.
    --
    -- Every test here asserts the ORDER, not the presence. A spec that only
    -- checked "divine_retribution was raised" stayed green for the entire life
    -- of the bug — legacies_spec's own Divine Retribution block does exactly
    -- that, because its inline `_decision_auto_resolver` answers the prompt
    -- before the clobber can happen. Contract G8: assert the reaction.
    describe("on_damage_prevented as an async reaction channel", function()
        local raises

        ---Record the type of every decision that actually reaches the slot,
        ---in raise order. Deliberately NOT an auto-resolver: an auto-resolver
        ---answers inline and so cannot observe a clobber at all.
        local function record_raises()
            raises = {}
            State._on_pending_decision = function(d)
                table.insert(raises, d.type)
            end
        end

        ---@return number|nil index of the first `want` in `raises`
        local function pos_of(want)
            for i, v in ipairs(raises) do
                if v == want then
                    return i
                end
            end
            return nil
        end

        ---@return number occurrences of `want` in `raises`
        local function count_of(want)
            local n = 0
            for _, v in ipairs(raises) do
                if v == want then
                    n = n + 1
                end
            end
            return n
        end

        local function setup_activation(unit_id)
            State.current_activation = {
                unit_id = unit_id,
                ap = Config.AP_PER_ACTIVATION,
                channel_played = false,
                ranged_attacks = 0,
                spell_played = false,
                melee_hits = {},
                hits_scored_against = {},
                granted_actions = {},
                defeated_allies = {},
                hazardous_applied = {},
                skill_usage = {},
                protection_uses = {},
            }
        end

        ---player2's attacker (POW 2/1) swings at a player1 ally behind a
        ---ward-shaped PREVENTION (S125: was Resistance 5 -- a reduction, which
        ---the July 2026 FAQ says does not trigger Divine Retribution: "Does
        ---Divine Retribution trigger if the damage is fully reduced (such as by
        ---Resistance)? A: No."), so the hit is FULLY prevented. They stand 0.5" apart,
        ---so the ally can legally swing back and Divine Retribution's
        ---`can_strike` gate passes — without that the handler returns before
        ---ever raising, and the test would pass vacuously.
        local function setup_prevented_attack()
            State.add_test_unit({
                unit_id = "dr_ally",
                owner = "player1",
                position = { 0, 1, 0 },
                max_health = 10,
                stats = { acc = 5, pow = "6/2", rng = 0, spd = 4, def = 1, hp = 10 },
            })
            Events.on("on_damage_about_to_be_dealt", function(p)
                if p.target_id == "dr_ally" then
                    p.amount = 0
                end
            end, { source_id = "spec_dr_ward", priority = 2 })
            State.add_test_unit({
                unit_id = "dr_atk",
                owner = "player2",
                position = { 0.5, 1, 0 },
                max_health = 20,
                stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 1, hp = 20 },
            })
            EffectRegistry.register_unit_skills("dr_ally")
            Legacies.register("player1", "Divine Retribution")
            Engagement.update()
            State.active_player = "player2"
            setup_activation("dr_atk")
        end

        before_each(function()
            State._decision_auto_resolver = nil
            State.pending_decision = nil
            State._decision_queue = {}
            Legacies.reset()
        end)

        after_each(function()
            State._on_pending_decision = nil
            State.pending_decision = nil
            State._decision_queue = {}
            State.current_activation = nil
            Combat._die_override = nil
            Combat._die_override_persist = nil
            Events.off("spec_dr_ward")
        end)

        it("holds the attack tail until the reaction resolves", function()
            setup_prevented_attack()
            record_raises()
            Combat._die_override = 18

            Phases._action_attack("dr_atk", "dr_ally", "melee")

            assert.are.equal(10, State.units.dr_ally.health, "the ward fully prevented the POW-2 hit")
            assert.is_table(State.pending_decision, "the reaction owns the slot")
            assert.are.equal("divine_retribution", State.pending_decision.type)
            assert.are.equal("player1", State.pending_decision.player_key, "the defender's seat, not the attacker's")
            assert.are.equal(
                0,
                count_of("action_choose_action"),
                "BEFORE the fix the attack tail re-prompted here, one statement after the raise"
            )

            -- Decline: finish() -> done() -> the drain terminal -> apply_damage's
            -- on_complete -> the attack tail -> Phases._prompt_action().
            State.resolve_decision({ attack = false })

            assert.is_table(State.pending_decision)
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(1, count_of("action_choose_action"), "the tail ran exactly once")
            assert.is_true(
                pos_of("divine_retribution") < pos_of("action_choose_action"),
                "the tail's prompt must come strictly AFTER the reaction resolved"
            )
            assert.are.equal(20, State.units.dr_atk.health, "declining swings nothing")
            assert.are.equal(0, #State._decision_queue, "nothing stranded on the queue")
        end)

        it("resolves the free attack before the attack tail re-prompts", function()
            setup_prevented_attack()
            record_raises()
            Combat._die_override = 18
            Combat._die_override_persist = true

            Phases._action_attack("dr_atk", "dr_ally", "melee")
            assert.are.equal("divine_retribution", State.pending_decision.type)

            State.resolve_decision({ attack = true })

            assert.is_true(State.units.dr_atk.health < 20, "the defended ally — not another ally — struck back")
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(1, count_of("action_choose_action"))
            assert.is_true(pos_of("divine_retribution") < pos_of("action_choose_action"))
            assert.are.equal(0, #State._decision_queue)
        end)

        it("offers no continuations channel to a bare 3-arg caller", function()
            State.add_test_unit({
                unit_id = "victim",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Resistance", level = 5 } },
            })
            EffectRegistry.register_unit_skills("victim")

            local fired = 0
            local channel_bare, channel_async = "unset", "unset"
            Events.on("on_damage_prevented", function(data)
                fired = fired + 1
                if fired == 1 then
                    channel_bare = data.continuations
                else
                    channel_async = data.continuations
                end
            end, { source_id = "spec_prevented_probe" })

            Combat.apply_damage("victim", 2, { source = "attack" })
            assert.is_nil(State.pending_decision, "3-arg: nothing prompts, and the call is over when it returns")

            local completed = 0
            Combat.apply_damage("victim", 2, { source = "attack" }, function()
                completed = completed + 1
            end)

            assert.are.equal(2, fired)
            assert.is_nil(channel_bare, "3-arg has no on_complete to defer, so no channel is offered — unchanged")
            assert.is_table(channel_async, "4-arg seeds the channel")
            assert.are.equal(1, completed)
            assert.are.equal(10, State.units.victim.health)
            Events.off("spec_prevented_probe")
        end)

        it("leaves the bare 3-arg Divine Retribution path byte-identical", function()
            setup_prevented_attack()
            record_raises()

            -- The handler's own sync fallback (`run(function() end)`,
            -- legacies.lua:2015) still runs and still raises inline, exactly as
            -- before — the fix must not have moved bare callers onto the queue,
            -- where nothing would ever drain them.
            Combat.apply_damage("dr_ally", 2, { source = "attack", source_unit_id = "dr_atk" })

            assert.are.equal(1, count_of("divine_retribution"), "raised inline, during the call")
            assert.are.equal(0, count_of("action_choose_action"), "a bare caller has no tail — nothing re-prompts")
            assert.are.equal(10, State.units.dr_ally.health)
        end)

        it("fires on_complete exactly once on the prevented path", function()
            State.add_test_unit({
                unit_id = "victim",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Resistance", level = 5 } },
            })
            EffectRegistry.register_unit_skills("victim")

            local completed = 0
            Combat.apply_damage("victim", 2, { source = "attack" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "not zero (frozen tail), not twice (the S19 double-application shape)")
            assert.are.equal(10, State.units.victim.health)
        end)

        it("fires on_complete exactly once when a reaction defers on the channel", function()
            State.add_test_unit({
                unit_id = "victim",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Resistance", level = 5 } },
            })
            EffectRegistry.register_unit_skills("victim")

            local release
            Events.on("on_damage_prevented", function(data)
                table.insert(data.continuations, function(done)
                    release = done
                end)
            end, { source_id = "spec_deferring_probe" })

            local completed = 0
            Combat.apply_damage("victim", 2, { source = "attack" }, function()
                completed = completed + 1
            end)

            assert.is_function(release, "the handler got a real channel to defer on")
            assert.are.equal(0, completed, "the tail waits — this is the whole point of the change")

            release()
            assert.are.equal(1, completed)

            -- A second done() (a reaction that completes twice) must not re-run
            -- the caller's tail: drain_continuations' `done_ran` latch owns it.
            release()
            assert.are.equal(1, completed, "the terminal is one-shot")
            Events.off("spec_deferring_probe")
        end)

        it("still advances the tail exactly once when a deferred reaction throws", function()
            State.add_test_unit({
                unit_id = "victim",
                owner = "player1",
                max_health = 10,
                skills = { { name = "Resistance", level = 5 } },
            })
            EffectRegistry.register_unit_skills("victim")

            Events.on("on_damage_prevented", function(data)
                table.insert(data.continuations, function(_done)
                    error("simulated broken reaction")
                end)
            end, { source_id = "spec_throwing_probe" })

            local completed = 0
            Combat.apply_damage("victim", 2, { source = "attack" }, function()
                completed = completed + 1
            end)

            assert.are.equal(1, completed, "advance-on-failure (G1): a broken reaction skips itself, never stalls")
            Events.off("spec_throwing_probe")
        end)
    end)
end)

-- =========================================================
-- The damage push, measured on the BAR.
--
-- Every existing HUD spec in this tree asserts that obj.call was made with
-- some argument. None asserts the number the model ends on. An S24 live
-- session reported a deployed unit going 18 -> 14 in the engine while its
-- model still read 18/18, and the suite could not have caught it: a spec that
-- counts calls stays green against a push that lands on the wrong value, or
-- on the wrong object.
--
-- So this block runs the RSS_Model script's own health arithmetic in the mock
-- and asserts the resulting bar. The other half of the chain -- that the
-- deploy bind points the guid to the standee in the first place, and that the
-- bar is established there -- is pinned against the real Bridge.place_unit in
-- spec/bridge_spec.lua ("Bridge bind-point HP-bar initialisation"). It is not
-- driven from here on purpose: requiring `bridge` into this file turns
-- Movement's rim checks from the no-Bridge centre-distance fallback into real
-- base-radius reads, which flips at least one pre-existing Reach spec (line
-- ~222). That is a genuine defect in that spec, not something to paper over
-- by dragging the dependency in here.
-- =========================================================
describe("Combat damage reaches the physical bar", function()
    local original_getObjectFromGUID
    local original_beacons

    ---A standee that runs the model script's own health arithmetic, so the
    ---assertions below are on the bar, not on a call log.
    local function make_health_standee(current, max)
        local m = { current = current, max = max, calls = {} }
        m.obj = {
            call = function(fn, params)
                table.insert(m.calls, { fn = fn, params = params })
                if fn == "onSave" then
                    return JSON.encode({ state = { health = { current = m.current, max = m.max } } })
                elseif fn == "ModifyHealth" then
                    m.current = math.max(0, m.current + params.amount)
                elseif fn == "ModifyMaxHealth" then
                    m.max = math.max(0, m.max + params.amount)
                end
            end,
        }
        return m
    end

    before_each(function()
        State.init()
        Events.reset()
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_beacons = Config.DEBUG_BEACONS
        local store = {}
        local n = 0
        _G.JSON = {
            encode = function(value)
                n = n + 1
                local key = "json#" .. n
                store[key] = value
                return key
            end,
            decode = function(str)
                if type(str) ~= "string" then
                    return nil
                end
                return store[str]
            end,
        }
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        Config.DEBUG_BEACONS = original_beacons
    end)

    it("leaves the model on exactly the number the engine holds", function()
        local m = make_health_standee(18, 18)
        _G.getObjectFromGUID = function(g)
            if g == "std_herald" then
                return m.obj
            end
            return nil
        end
        State.add_test_unit({ unit_id = "herald", guid = "std_herald", health = 18, max_health = 18 })

        Combat.apply_damage("herald", 4, { source = "attack" })

        assert.are.equal(14, State.units.herald.health)
        assert.are.equal(14, m.current, "the S24 live symptom was a bar still reading 18 at this point")
        assert.are.equal(18, m.max, "damage must not touch max")
    end)

    it("keeps the bar in step across a sequence of hits", function()
        -- A single push landing correctly proves less than it looks: the
        -- delta API is additive, so an off-by-one or a double-apply only
        -- shows up once the pushes accumulate.
        local m = make_health_standee(20, 20)
        _G.getObjectFromGUID = function(g)
            if g == "std_seq" then
                return m.obj
            end
            return nil
        end
        State.add_test_unit({ unit_id = "u_seq", guid = "std_seq", health = 20, max_health = 20 })

        Combat.apply_damage("u_seq", 3, { source = "attack" })
        Combat.apply_damage("u_seq", 5, { source = "attack" })
        Combat.recover_health("u_seq", 2, { source = "spell" })

        assert.are.equal(14, State.units.u_seq.health)
        assert.are.equal(14, m.current)
    end)

    it("reports the miss when the unit's guid resolves to nothing", function()
        -- The failure that cost a whole session: the push is skipped in
        -- complete silence, so a stale bar is indistinguishable from a bar
        -- the engine believes it updated. Every summon minted by
        -- Spells._deploy_unit carries a synthetic guid and lands here.
        Config.DEBUG_BEACONS = true
        local said = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        State.add_test_unit({ unit_id = "logical_only", guid = "guid_logical_only", health = 10, max_health = 10 })

        Combat.apply_damage("logical_only", 4, { source = "attack" })

        assert.are.equal(6, State.units.logical_only.health, "the engine still applies the damage")
        local hit = nil
        for _, msg in ipairs(said) do
            local names_unit = type(msg) == "string" and msg:find("logical_only", 1, true)
            if names_unit and msg:find("guid_logical_only", 1, true) then
                hit = msg
            end
        end
        assert.is_truthy(hit, "the skipped HUD sync must name the unit and the guid that would not resolve")
    end)

    it("says nothing when an on_lethal_damage handler legitimately took the unit over", function()
        -- A takeover handler's shape (the Everlasting Heart's until S220): it removes the unit from State
        -- and owns the model from then on. The tail skips the sync ON PURPOSE
        -- there, so a warning would be a false alarm on the one path that is
        -- working as designed.
        Config.DEBUG_BEACONS = true
        local said = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        State.add_test_unit({ unit_id = "u_taken", guid = "guid_u_taken", health = 4, max_health = 10 })
        Events.on("on_lethal_damage", function(data)
            State.units[data.target_id] = nil
        end, { source_id = "spec:takeover", priority = 1 })

        Combat.apply_damage("u_taken", 4, {})
        Events.off("spec:takeover")

        for _, msg in ipairs(said) do
            if type(msg) == "string" then
                assert.is_nil(msg:find("u_taken", 1, true), "a handler-owned model must not be reported as a desync")
            end
        end
    end)

    it("stays silent when beacons are off", function()
        -- Ordinary play must not narrate every logical-only summon taking a
        -- hit. This is a diagnostic, gated like Bridge's own dbg helper.
        Config.DEBUG_BEACONS = false
        local said = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        State.add_test_unit({ unit_id = "quiet_one", guid = "guid_quiet_one", health = 10, max_health = 10 })

        Combat.apply_damage("quiet_one", 4, { source = "attack" })

        for _, msg in ipairs(said) do
            if type(msg) == "string" then
                assert.is_nil(msg:find("quiet_one", 1, true), "the desync notice must be beacon-gated")
            end
        end
    end)
end)
