require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("combat")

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

describe("StatMods", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
    end)

    -- Helper: create a unit, register skills, return unit_id
    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    -- =========================================================
    -- Pure stat mods
    -- =========================================================

    describe("pure stat mods", function()
        it("Power +1 applies to pow_mod", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Power", level = 1 } },
            })
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod"))
        end)

        it("Defense +2 applies to def", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Defense", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            assert.are.equal(14, Combat.effective_stat(uid, "def"))
        end)

        it("Speed +2 applies to spd", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Speed", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            assert.are.equal(6, Combat.effective_stat(uid, "spd"))
        end)

        it("Accuracy +2 applies to acc", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Accuracy", level = 2 } },
                stats = { acc = 3, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            assert.are.equal(5, Combat.effective_stat(uid, "acc"))
        end)

        it("Range +3 applies to rng", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Range", level = 3 } },
                stats = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 12, hp = 5 },
            })
            assert.are.equal(11, Combat.effective_stat(uid, "rng"))
        end)

        it("Max Health +5 applies to hp via effective_stat", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Max Health", level = 5 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 10 },
            })
            assert.are.equal(15, Combat.effective_stat(uid, "hp"))
        end)
    end)

    -- =========================================================
    -- Stacking
    -- =========================================================

    describe("stacking", function()
        -- S66 (G1): these two used to pin the SUM (2 and 15). game_rules.md
        -- section 5: "If altered by 2+ abilities with the same name, only the
        -- highest modifier applies" -- the fixtures were impossible boards
        -- under the printed rule, so the expectations flip, not the rule.
        it("same-name pow_mod skills do NOT stack: Power 1 + Power 1 = +1", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = {
                    { name = "Power", level = 1 },
                },
            })
            -- Add a second pow_mod source via attachment
            EffectRegistry.register({
                source_id = "u1:att:extra_power",
                unit_id = uid,
                skill_name = "Power",
                level = 1,
                source_type = "attachment",
                owner = "player1",
            })
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod"))
        end)

        it("Defense from unit + attachment: only the highest applies (1 + 2 -> +2)", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Defense", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            EffectRegistry.register({
                source_id = "u1:att:def_bonus",
                unit_id = uid,
                skill_name = "Defense",
                level = 2,
                source_type = "attachment",
                owner = "player1",
            })
            assert.are.equal(14, Combat.effective_stat(uid, "def"))
        end)

        it("different-name modifiers of one stat still add: Power 1 + Melee Expert 1 = +2 in melee", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = {
                    { name = "Power", level = 1 },
                    { name = "Melee Expert", level = 1 },
                },
            })
            local ctx = { attack_type = "melee", attacker_id = uid }
            assert.are.equal(2, Combat.effective_stat(uid, "pow_mod", ctx))
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod"))
        end)
    end)

    -- =========================================================
    -- Combat-context stat mods
    -- =========================================================

    describe("combat-context mods", function()
        it("Melee Expert +2 pow_mod only on melee attacks", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                skills = { { name = "Melee Expert", level = 2 } },
            })
            local melee_ctx = { attack_type = "melee", attacker_id = uid, defender_id = "u2" }
            local ranged_ctx = { attack_type = "ranged", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(2, Combat.effective_stat(uid, "pow_mod", melee_ctx))
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod", ranged_ctx))
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod")) -- no context
        end)

        it("Ranged Expert +1 pow_mod only on ranged attacks", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Ranged Expert", level = 1 } },
            })
            local ranged_ctx = { attack_type = "ranged", attacker_id = uid, defender_id = "u2" }
            local melee_ctx = { attack_type = "melee", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod", ranged_ctx))
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod", melee_ctx))
        end)

        it("Deadly Shot +1 pow_mod on ranged within half range", function()
            local uid = make_unit({
                unit_id = "u1",
                position = { 0, 1, 0 },
                skills = { { name = "Deadly Shot", level = 1 } },
                stats = { acc = 0, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 5 },
            })
            -- Target within half range (5")
            State.add_test_unit({
                unit_id = "u2",
                position = { 4, 1, 0 },
                owner = "player2",
            })
            local ctx = { attack_type = "ranged", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod", ctx))

            -- Target beyond half range
            State.units["u2"].position = { 8, 1, 0 }
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod", ctx))
        end)

        it("Ironclad +2 def when defending ranged", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Ironclad", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            local ranged_ctx = { attack_type = "ranged", attacker_id = "u2", defender_id = uid }
            local melee_ctx = { attack_type = "melee", attacker_id = "u2", defender_id = uid }
            assert.are.equal(14, Combat.effective_stat(uid, "def", ranged_ctx))
            assert.are.equal(12, Combat.effective_stat(uid, "def", melee_ctx))
        end)
    end)

    -- =========================================================
    -- Conditional stat mods
    -- =========================================================

    describe("conditional mods", function()
        it("Ambush +1 pow_mod when target is refreshed", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                skills = { { name = "Ambush", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                exhausted = false,
            })
            local ctx = { attack_type = "melee", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod", ctx))

            -- Target exhausted: no bonus
            State.units["u2"].exhausted = true
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod", ctx))
        end)

        it("Berserk +2 pow_mod when own health <= half HP", function()
            local uid = make_unit({
                unit_id = "u1",
                max_health = 10,
                health = 5,
                skills = { { name = "Berserk", level = 2 } },
            })
            local ctx = { attack_type = "melee", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(2, Combat.effective_stat(uid, "pow_mod", ctx))

            -- Above half HP
            State.units[uid].health = 6
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod", ctx))
        end)

        it("Swarm +1 pow_mod when target engaged with another ally", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Swarm", level = 1 } },
            })
            -- Target
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            -- Another ally engaged with target
            State.add_test_unit({
                unit_id = "u3",
                owner = "player1",
                position = { 0.5, 1, 0.5 },
            })
            Engagement.update()

            local ctx = { attack_type = "melee", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod", ctx))
        end)

        it("Swarm gives no bonus when no other ally is engaged", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Swarm", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            Engagement.update()

            local ctx = { attack_type = "melee", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod", ctx))
        end)

        it("Spell Strike +1 pow_mod when spell played this activation", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Spell Strike", level = 1 } },
            })
            State.current_activation = { unit_id = uid, ap = 2, spell_played = false }
            local ctx = { attack_type = "melee", attacker_id = uid, defender_id = "u2" }
            assert.are.equal(0, Combat.effective_stat(uid, "pow_mod", ctx))

            -- S79 F1 (SS-a): the per-seat record, read for the BEARER's owner.
            State.current_activation.spells_played_by = { [State.units[uid].owner] = true }
            assert.are.equal(1, Combat.effective_stat(uid, "pow_mod", ctx))
        end)
    end)

    -- =========================================================
    -- POW modifier integration with resolve_attack
    -- =========================================================

    describe("pow_mod in resolve_attack", function()
        it("applies pow_mod to normal hit damage", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                skills = { { name = "Power", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 5 },
            })
            -- die=10, acc=5, total=15, def=10 -> hit, damage = 4+1 = 5
            local result = Combat.resolve_attack(uid, "u2", "melee", 10)
            assert.are.equal("hit", result.result_type)
            assert.are.equal(5, result.damage)
        end)

        it("applies pow_mod to normal graze damage", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                skills = { { name = "Power", level = 1 } },
                stats = { acc = 0, pow = "4/2", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 15, hp = 5 },
            })
            -- die=10, acc=0, total=10, def=15 -> graze, damage = 2+1 = 3
            local result = Combat.resolve_attack(uid, "u2", "melee", 10)
            assert.are.equal("graze", result.result_type)
            assert.are.equal(3, result.damage)
        end)

        it("applies pow_mod ONCE on critical hit", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                skills = { { name = "Power", level = 2 } },
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({ unit_id = "u2", owner = "player2" })
            -- die=20 -> crit hit, damage = 5+2+2 = 9 (pow_mod applied once)
            local result = Combat.resolve_attack(uid, "u2", "melee", 20)
            assert.are.equal("crit_hit", result.result_type)
            assert.are.equal(9, result.damage)
        end)

        it("no pow_mod on critical graze", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                skills = { { name = "Power", level = 5 } },
                stats = { acc = 0, pow = "5/2", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({ unit_id = "u2", owner = "player2" })
            -- die=1 -> crit graze, damage = 1 (no modifiers)
            local result = Combat.resolve_attack(uid, "u2", "melee", 1)
            assert.are.equal("crit_graze", result.result_type)
            assert.are.equal(1, result.damage)
        end)

        it("Melee Expert applies on melee but not ranged", function()
            local uid = make_unit({
                unit_id = "u1",
                owner = "player1",
                skills = { { name = "Melee Expert", level = 2 } },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player2",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 5 },
            })
            -- Melee hit: 3+2=5
            local r_melee = Combat.resolve_attack(uid, "u2", "melee", 10)
            assert.are.equal(5, r_melee.damage)
            -- Ranged hit: 3+0=3
            local r_ranged = Combat.resolve_attack(uid, "u2", "ranged", 10)
            assert.are.equal(3, r_ranged.damage)
        end)
    end)

    -- =========================================================
    -- Effect deregistration removes modifiers
    -- =========================================================

    describe("deregistration", function()
        it("removing effect removes stat modifier", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Defense", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 12, hp = 5 },
            })
            assert.are.equal(14, Combat.effective_stat(uid, "def"))
            EffectRegistry.deregister(uid .. ":Defense")
            assert.are.equal(12, Combat.effective_stat(uid, "def"))
        end)
    end)
end)
