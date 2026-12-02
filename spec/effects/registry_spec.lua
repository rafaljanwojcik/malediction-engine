require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")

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

describe("EffectRegistry", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
    end)

    -- =========================================================
    -- register / deregister lifecycle
    -- =========================================================

    describe("register", function()
        it("registers an effect and stores it", function()
            local ok = EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
                source_type = "skill",
                owner = "player1",
            })
            assert.is_true(ok)
            assert.is_not_nil(EffectRegistry._effects["u1:Power"])
        end)

        it("rejects duplicate source_id", function()
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            local ok = EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            assert.is_false(ok)
        end)

        it("rejects nil opts", function()
            assert.is_false(EffectRegistry.register(nil))
        end)

        it("rejects missing source_id or unit_id", function()
            assert.is_false(EffectRegistry.register({ unit_id = "u1" }))
            assert.is_false(EffectRegistry.register({ source_id = "x" }))
        end)

        it("tracks effect in _by_unit", function()
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            assert.are.equal(1, #EffectRegistry._by_unit["u1"])
            assert.are.equal("u1:Power", EffectRegistry._by_unit["u1"][1])
        end)
    end)

    describe("deregister", function()
        it("removes an effect", function()
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            EffectRegistry.deregister("u1:Power")
            assert.is_nil(EffectRegistry._effects["u1:Power"])
            assert.is_nil(EffectRegistry._by_unit["u1"])
        end)

        it("calls Events.off for the source", function()
            local handler_called = false
            Events.on("test_event", function()
                handler_called = true
            end, { source_id = "u1:Power" })
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            EffectRegistry.deregister("u1:Power")
            Events.fire("test_event")
            assert.is_false(handler_called)
        end)

        it("handles nonexistent source gracefully", function()
            assert.has_no.errors(function()
                EffectRegistry.deregister("nonexistent")
            end)
        end)
    end)

    describe("deregister_unit", function()
        it("removes all effects for a unit", function()
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            EffectRegistry.register({
                source_id = "u1:Defense",
                unit_id = "u1",
                skill_name = "Defense",
                level = 2,
            })
            EffectRegistry.deregister_unit("u1")
            assert.is_nil(EffectRegistry._effects["u1:Power"])
            assert.is_nil(EffectRegistry._effects["u1:Defense"])
            assert.is_nil(EffectRegistry._by_unit["u1"])
        end)

        it("does not affect other units", function()
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            EffectRegistry.register({
                source_id = "u2:Power",
                unit_id = "u2",
                skill_name = "Power",
                level = 1,
            })
            EffectRegistry.deregister_unit("u1")
            assert.is_not_nil(EffectRegistry._effects["u2:Power"])
        end)
    end)

    -- =========================================================
    -- has_skill
    -- =========================================================

    describe("has_skill", function()
        it("returns level from registry", function()
            EffectRegistry.register({
                source_id = "u1:Defense",
                unit_id = "u1",
                skill_name = "Defense",
                level = 2,
            })
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Defense"))
        end)

        it("returns false when skill not present", function()
            assert.is_false(EffectRegistry.has_skill("u1", "Flying"))
        end)

        it("falls back to unit.skills table format", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = { { name = "Flying", level = 1 } },
            })
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Flying"))
        end)

        it("falls back to unit.skills string format", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = { "Nimble" },
            })
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Nimble"))
        end)

        it("prefers registry over fallback", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = { { name = "Defense", level = 1 } },
            })
            EffectRegistry.register({
                source_id = "u1:Defense",
                unit_id = "u1",
                skill_name = "Defense",
                level = 2,
            })
            -- Registry has level 2, fallback has level 1
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Defense"))
        end)
    end)

    -- =========================================================
    -- get_effects
    -- =========================================================

    describe("get_effects", function()
        it("returns all effects for a unit", function()
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            EffectRegistry.register({
                source_id = "u1:Defense",
                unit_id = "u1",
                skill_name = "Defense",
                level = 2,
            })
            local effects = EffectRegistry.get_effects("u1")
            assert.are.equal(2, #effects)
        end)

        it("returns empty table for unknown unit", function()
            assert.are.same({}, EffectRegistry.get_effects("nonexistent"))
        end)
    end)

    -- =========================================================
    -- register_unit_skills
    -- =========================================================

    describe("register_unit_skills", function()
        it("registers all skills from unit.skills", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                skills = {
                    { name = "Power", level = 1 },
                    { name = "Defense", level = 2 },
                },
            })
            EffectRegistry.register_unit_skills("u1")
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Power"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Defense"))
            assert.are.equal(2, #EffectRegistry.get_effects("u1"))
        end)

        it("handles string-format skills", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = { "Flying", "Nimble" },
            })
            EffectRegistry.register_unit_skills("u1")
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Flying"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Nimble"))
        end)

        it("does nothing for unit with no skills", function()
            State.add_test_unit({ unit_id = "u1", skills = {} })
            EffectRegistry.register_unit_skills("u1")
            assert.are.same({}, EffectRegistry.get_effects("u1"))
        end)
    end)

    -- =========================================================
    -- equip_attachment / unequip_attachment
    -- =========================================================

    describe("equip_attachment", function()
        it("equips an attachment and merges skills", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                skills = {},
                attachments = {},
            })
            -- Reinforced Plate: Ironclad 2, Defense 2
            local ok, reason = EffectRegistry.equip_attachment("u1", "Reinforced Plate")
            assert.is_true(ok)
            assert.is_nil(reason)
            -- Check attachment was added
            assert.are.equal(1, #State.units["u1"].attachments)
            assert.are.equal("Reinforced Plate", State.units["u1"].attachments[1])
            -- Check skills were merged
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Defense"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Ironclad"))
        end)

        it("blocks equip when unit has Clumsy", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = { { name = "Clumsy", level = 1 } },
                attachments = {},
            })
            local ok, reason = EffectRegistry.equip_attachment("u1", "Feral Gauntlets")
            assert.is_false(ok)
            assert.are.equal("unit cannot equip attachments", reason)
        end)

        it("blocks equip when item slot full", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = {},
                attachments = { "Feral Gauntlets" },
            })
            local ok, reason = EffectRegistry.equip_attachment("u1", "Reinforced Plate")
            assert.is_false(ok)
            assert.are.equal("item slot full", reason)
        end)

        it("allows extra item with Man-at-Arms", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = { "Feral Gauntlets" },
            })
            local ok = EffectRegistry.equip_attachment("u1", "Reinforced Plate")
            assert.is_true(ok)
            assert.are.equal(2, #State.units["u1"].attachments)
        end)

        it("blocks third item even with Man-at-Arms", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = { "Feral Gauntlets", "Reinforced Plate" },
            })
            local ok, reason = EffectRegistry.equip_attachment("u1", "Scout's Boots")
            assert.is_false(ok)
            assert.are.equal("item slot full", reason)
        end)

        it("returns error for nonexistent unit", function()
            local ok, reason = EffectRegistry.equip_attachment("nonexistent", "Reinforced Plate")
            assert.is_false(ok)
            assert.are.equal("unit not found", reason)
        end)
    end)

    -- =========================================================
    -- Phase 2H-50 Session 1: attachment skill grants (real CARD_DB)
    -- Each card here is on the verification_attachments.md tracker.
    -- Tests confirm the production CARD_DB entry's `skills` array
    -- flows through equip_attachment and (a) registers each skill at
    -- the correct level, (b) lands its declarative effect (stat mod
    -- value, max-health bump). Trigger-firing semantics for Rend,
    -- Flying, Shield Wall etc. live in skills_spec / templates_spec /
    -- movement_spec / combat_spec — this block only verifies the
    -- equip path itself.
    -- =========================================================

    describe("attachment skill grants — Session 1 sweep", function()
        local function fire_stat(unit_id, stat_name, base)
            return Events.fire_pipeline("on_compute_stat", {
                unit_id = unit_id,
                stat_name = stat_name,
                value = base,
            }).value
        end

        it("Amulet of Vigor grants Max Health 3 and bumps health", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                max_health = 10,
                health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Amulet of Vigor"))
            assert.are.equal(3, EffectRegistry.has_skill("u1", "Max Health"))
            assert.are.equal(13, State.units["u1"].max_health)
            assert.are.equal(13, State.units["u1"].health)
            assert.are.equal(13, fire_stat("u1", "hp", 10))
        end)

        it("Feral Gauntlets grants Rend 3 and Accuracy 2", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Feral Gauntlets"))
            assert.are.equal(3, EffectRegistry.has_skill("u1", "Rend"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Accuracy"))
            assert.are.equal(2, fire_stat("u1", "acc", 0))
        end)

        it("Great Shield grants Shield Wall 1 and Defense 1 on bare unit", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Great Shield"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Shield Wall"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Defense"))
            assert.are.equal(4, fire_stat("u1", "def", 3))
        end)

        it("Great Shield upgrades existing Shield Wall and still grants Defense 1", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = { { name = "Shield Wall", level = 1 } },
                attachments = {},
            })
            EffectRegistry.register_unit_skills("u1")
            assert.is_true(EffectRegistry.equip_attachment("u1", "Great Shield"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Shield Wall"))
            -- "Instead" in the card text scopes only to the Shield Wall
            -- grant. Defense 1 lands in both branches.
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Defense"))
            assert.are.equal(4, fire_stat("u1", "def", 3))
        end)

        it("Great Shield unequip from upgraded unit deregisters Defense, downgrades Shield Wall", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = { { name = "Shield Wall", level = 1 } },
                attachments = {},
            })
            EffectRegistry.register_unit_skills("u1")
            EffectRegistry.equip_attachment("u1", "Great Shield")
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Shield Wall"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Defense"))
            assert.is_true(EffectRegistry.unequip_attachment("u1", "Great Shield"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Shield Wall"))
            assert.is_false(EffectRegistry.has_skill("u1", "Defense"))
        end)

        it("Reinforced Plate grants Ironclad 2 and Defense 2 (and Defense is unconditional)", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Reinforced Plate"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Ironclad"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Defense"))
            -- Defense (unconditional) lands on every def computation
            assert.are.equal(5, fire_stat("u1", "def", 3))
        end)

        it("Reinforced Plate Ironclad only adds def vs ranged attack", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            EffectRegistry.equip_attachment("u1", "Reinforced Plate")
            -- Melee defending: Defense 2 only, Ironclad skipped
            local melee_def = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "def",
                value = 3,
                context = { attack_type = "melee", defender_id = "u1" },
            }).value
            assert.are.equal(5, melee_def) -- 3 + 2 (Defense)
            -- Ranged defending: Defense 2 + Ironclad 2
            local ranged_def = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "def",
                value = 3,
                context = { attack_type = "ranged", defender_id = "u1" },
            }).value
            assert.are.equal(7, ranged_def) -- 3 + 2 (Defense) + 2 (Ironclad)
        end)

        it("Hunter's Bow grants Ranged Expert 1 and Range 3", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Hunter's Bow"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Ranged Expert"))
            assert.are.equal(3, EffectRegistry.has_skill("u1", "Range"))
            -- Range adds unconditionally to rng.
            assert.are.equal(3, fire_stat("u1", "rng", 0))
        end)

        it("Hunter's Bow Ranged Expert only adds pow_mod on ranged attack", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            EffectRegistry.equip_attachment("u1", "Hunter's Bow")
            -- Melee attacking: Ranged Expert skipped.
            local melee = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "pow_mod",
                value = 0,
                context = { attack_type = "melee", attacker_id = "u1" },
            }).value
            assert.are.equal(0, melee)
            -- Ranged attacking: +1 from Ranged Expert.
            local ranged = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "pow_mod",
                value = 0,
                context = { attack_type = "ranged", attacker_id = "u1" },
            }).value
            assert.are.equal(1, ranged)
        end)

        it("Ring of Vitality grants Regeneration 3 and heals at activation start", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                exhausted = false,
                health = 5,
                max_health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = {},
                attachments = {},
            })
            State.initiative = "player1"
            assert.is_true(EffectRegistry.equip_attachment("u1", "Ring of Vitality"))
            assert.are.equal(3, EffectRegistry.has_skill("u1", "Regeneration"))
            -- Start activation: Regeneration 3 fires on_activation_start.
            Actions.begin_activation("u1")
            assert.are.equal(8, State.units.u1.health) -- 5 + 3
        end)

        it("Goredrinker Axe grants Berserk 2 and Recoil 1", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                max_health = 10,
                health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Goredrinker Axe"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Berserk"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Recoil"))
            -- Berserk gated by own_half_hp: at full HP, pow_mod unchanged.
            local healthy = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "pow_mod",
                value = 0,
                context = { attack_type = "melee", attacker_id = "u1" },
            }).value
            assert.are.equal(0, healthy)
            -- Drop to half HP: Berserk 2 adds +2 pow_mod.
            State.units.u1.health = 5
            local wounded = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "pow_mod",
                value = 0,
                context = { attack_type = "melee", attacker_id = "u1" },
            }).value
            assert.are.equal(2, wounded)
        end)

        it("Sacred Prayerbook grants Inspire 2 and Pray 4", function()
            local source = State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                max_health = 10,
                health = 10,
                stats = { acc = 3, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
                skills = {},
                attachments = {},
            })
            State.add_test_unit({
                unit_id = "u2",
                owner = "player1",
                position = { 4, 1, 0 },
                stats = { acc = 3, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Sacred Prayerbook"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Inspire"))
            assert.are.equal(4, EffectRegistry.has_skill("u1", "Pray"))
            -- Inspire 2 stat_aura lifts other ally's acc by +2 within 6".
            assert.are.equal(5, Combat.effective_stat("u2", "acc"))
            -- Source itself does NOT receive own Inspire (other_allies target).
            assert.are.equal(3, Combat.effective_stat(source, "acc"))
        end)

        it("Scoundrel's Blade grants Swarm 1 and Accuracy 2", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 3, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            -- Add an engaged-ally target for Swarm condition coverage.
            State.add_test_unit({
                unit_id = "ally",
                owner = "player1",
                position = { 1, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 1.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Scoundrel's Blade"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Swarm"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Accuracy"))
            -- Accuracy 2 lifts base acc by +2 (unconditional).
            assert.are.equal(5, fire_stat("u1", "acc", 3))
            -- Swarm 1 conditional pow_mod: +1 vs enemy engaged with ally.
            Engagement.update()
            local pow = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "pow_mod",
                value = 0,
                context = { attack_type = "melee", attacker_id = "u1", defender_id = "enemy" },
            }).value
            assert.are.equal(1, pow)
        end)

        it("Scout's Boots grants Hit and Run 1 and Speed 2", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Scout's Boots"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Hit and Run"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Speed"))
            -- Speed 2 lifts effective spd from 4 → 6.
            assert.are.equal(6, fire_stat("u1", "spd", 4))
        end)

        it("Shadow Shroud grants Ambush 1", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            -- Refreshed enemy.
            State.add_test_unit({
                unit_id = "enemy_r",
                owner = "player2",
                position = { 1, 1, 0 },
                exhausted = false,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            -- Exhausted enemy (not refreshed).
            State.add_test_unit({
                unit_id = "enemy_e",
                owner = "player2",
                position = { 2, 1, 0 },
                exhausted = true,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Shadow Shroud"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Ambush"))
            -- Ambush 1: +1 pow_mod vs refreshed enemy.
            local pow_r = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "pow_mod",
                value = 0,
                context = { attack_type = "melee", attacker_id = "u1", defender_id = "enemy_r" },
            }).value
            assert.are.equal(1, pow_r)
            -- No bonus vs exhausted enemy.
            local pow_e = Events.fire_pipeline("on_compute_stat", {
                unit_id = "u1",
                stat_name = "pow_mod",
                value = 0,
                context = { attack_type = "melee", attacker_id = "u1", defender_id = "enemy_e" },
            }).value
            assert.are.equal(0, pow_e)
        end)

        it("Winged Sandals grants Flying 1 and Speed 2", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("u1", "Winged Sandals"))
            assert.are.equal(1, EffectRegistry.has_skill("u1", "Flying"))
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Speed"))
            assert.are.equal(6, fire_stat("u1", "spd", 4))
        end)

        -- Phase 2H-50 Session 2: regression for the bug found live with
        -- Winged Sandals — movement validators read `unit.stats.spd`
        -- directly, bypassing the on_compute_stat pipeline. Speed +2 from
        -- the equip never reached validate_move / validate_charge /
        -- validate_shift, and the move-range overlay drew at base SPD.
        -- These specs prove that after equip, those validators see the
        -- effective SPD (base + Speed level).
        it("Winged Sandals: validate_move accepts dist within base+Speed range", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            -- Before equip: 5" move rejected (>4 base)
            local before = Movement.validate_move("u1", { 5, 1, 0 })
            assert.is_false(before.valid)
            assert.are.equal("exceeds speed", before.reason)
            -- After equip: Speed 2 lifts effective SPD to 6, so 5" accepted
            EffectRegistry.equip_attachment("u1", "Winged Sandals")
            local after = Movement.validate_move("u1", { 5, 1, 0 })
            assert.is_true(after.valid)
            -- 7" still rejected (>6 effective)
            local far = Movement.validate_move("u1", { 7, 1, 0 })
            assert.is_false(far.valid)
        end)

        it("Winged Sandals: validate_shift respects effective SPD", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            assert.is_false(Movement.validate_shift("u1", { 5, 1, 0 }).valid)
            EffectRegistry.equip_attachment("u1", "Winged Sandals")
            assert.is_true(Movement.validate_shift("u1", { 5, 1, 0 }).valid)
        end)

        it("Winged Sandals: validate_charge respects effective SPD (2x reach)", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
                skills = {},
                attachments = {},
            })
            State.add_test_unit({
                unit_id = "t1",
                owner = "player2",
                position = { 10, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            -- Base SPD 4 → charge range 8. Target at 10" is out of reach.
            assert.is_false(Movement.validate_charge("u1", "t1").valid)
            -- Speed 2 → effective 6, charge range 12 → 10" target now in reach.
            EffectRegistry.equip_attachment("u1", "Winged Sandals")
            assert.is_true(Movement.validate_charge("u1", "t1").valid)
        end)
    end)

    describe("unequip_attachment", function()
        it("removes attachment and deregisters skills", function()
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                skills = {},
                attachments = {},
            })
            EffectRegistry.equip_attachment("u1", "Reinforced Plate")
            -- Verify skills are there
            assert.are.equal(2, EffectRegistry.has_skill("u1", "Defense"))

            local ok = EffectRegistry.unequip_attachment("u1", "Reinforced Plate")
            assert.is_true(ok)
            assert.are.equal(0, #State.units["u1"].attachments)
            -- Skills should be gone from both registry and unit.skills
            assert.is_false(EffectRegistry.has_skill("u1", "Defense"))
            assert.is_false(EffectRegistry.has_skill("u1", "Ironclad"))
        end)

        it("returns false for attachment not on unit", function()
            State.add_test_unit({
                unit_id = "u1",
                skills = {},
                attachments = {},
            })
            assert.is_false(EffectRegistry.unequip_attachment("u1", "Reinforced Plate"))
        end)
    end)

    -- =========================================================
    -- S27 B1: attachment_guids — the physical card behind each attachment
    --
    -- unit.attachment_guids is DENSE and parallel to unit.attachments, with
    -- "" meaning "no card bound". Nothing outside registry.lua may ever see
    -- that sentinel: EffectRegistry.attachment_guid is the only reader.
    -- =========================================================

    describe("attachment_guids (S27 B1)", function()
        local function unit(uid)
            return State.units[uid]
        end

        ---A genuine TTS save/load: only State.serialize's output survives.
        local function round_trip()
            local saved = State.serialize()
            State.init()
            Events.reset()
            EffectRegistry.reset()
            State.deserialize(saved)
        end

        -- ---- equip binds the third argument ----

        it("equip_attachment's optional 3rd arg binds the card GUID at that position", function()
            State.add_test_unit({ unit_id = "g1", owner = "player1", skills = {}, attachments = {} })
            assert.is_true(EffectRegistry.equip_attachment("g1", "Reinforced Plate", "aaa111"))
            assert.are.equal("Reinforced Plate", unit("g1").attachments[1])
            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("g1"), 1))
        end)

        it("a two-arg equip leaves attachment_guids absent entirely", function()
            State.add_test_unit({ unit_id = "g2", owner = "player1", skills = {}, attachments = {} })
            assert.is_true(EffectRegistry.equip_attachment("g2", "Reinforced Plate"))
            assert.is_nil(unit("g2").attachment_guids)
            assert.is_nil(EffectRegistry.attachment_guid(unit("g2"), 1))
        end)

        it("keeps the lists parallel when a bound equip is followed by an unbound one", function()
            State.add_test_unit({
                unit_id = "g3",
                owner = "player1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("g3", "Reinforced Plate", "aaa111"))
            assert.is_true(EffectRegistry.equip_attachment("g3", "Feral Gauntlets"))
            assert.are.equal(2, #unit("g3").attachments)
            assert.are.equal(2, #unit("g3").attachment_guids, "the GUID list must stay dense and parallel")
            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("g3"), 1))
            assert.is_nil(EffectRegistry.attachment_guid(unit("g3"), 2))
        end)

        it("binds both GUIDs when a Man-at-Arms unit carries two bound items", function()
            State.add_test_unit({
                unit_id = "g4",
                owner = "player1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("g4", "Reinforced Plate", "aaa111"))
            assert.is_true(EffectRegistry.equip_attachment("g4", "Feral Gauntlets", "bbb222"))
            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("g4"), 1))
            assert.are.equal("bbb222", EffectRegistry.attachment_guid(unit("g4"), 2))
        end)

        it("a refused equip writes no GUID", function()
            State.add_test_unit({
                unit_id = "g5",
                owner = "player1",
                skills = {},
                attachments = { "Feral Gauntlets" },
            })
            local ok, reason = EffectRegistry.equip_attachment("g5", "Reinforced Plate", "aaa111")
            assert.is_false(ok)
            assert.are.equal("item slot full", reason)
            assert.is_nil(unit("g5").attachment_guids)
        end)

        -- ---- the normalizer ----

        it("normalizes the legacy shape: attachments with no attachment_guids is all-unbound", function()
            State.add_test_unit({
                unit_id = "n1",
                owner = "player1",
                skills = {},
                attachments = { "Reinforced Plate", "Feral Gauntlets" },
            })
            assert.is_nil(unit("n1").attachment_guids)
            assert.is_nil(EffectRegistry.attachment_guid(unit("n1"), 1))
            assert.is_nil(EffectRegistry.attachment_guid(unit("n1"), 2))
        end)

        it("truncates a GUID list longer than the attachments list", function()
            State.add_test_unit({
                unit_id = "n2",
                owner = "player1",
                skills = {},
                attachments = { "Reinforced Plate" },
            })
            unit("n2").attachment_guids = { "aaa111", "bbb222", "ccc333" }
            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("n2"), 1))
            assert.is_nil(EffectRegistry.attachment_guid(unit("n2"), 2))
            assert.is_nil(EffectRegistry.attachment_guid(unit("n2"), 3))
            -- and the over-long tail is dropped the moment the lists are rebuilt
            assert.is_true(EffectRegistry.unequip_attachment("n2", "Reinforced Plate"))
            assert.are.equal(0, #unit("n2").attachments)
            assert.are.equal(0, #unit("n2").attachment_guids)
        end)

        it("pads a GUID list shorter than the attachments list", function()
            State.add_test_unit({
                unit_id = "n3",
                owner = "player1",
                skills = {},
                attachments = { "Reinforced Plate", "Feral Gauntlets" },
            })
            unit("n3").attachment_guids = { "aaa111" }
            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("n3"), 1))
            assert.is_nil(EffectRegistry.attachment_guid(unit("n3"), 2))
        end)

        it('never leaks the "" sentinel to a caller', function()
            State.add_test_unit({
                unit_id = "n4",
                owner = "player1",
                skills = {},
                attachments = { "Reinforced Plate" },
            })
            unit("n4").attachment_guids = { "" }
            assert.is_nil(EffectRegistry.attachment_guid(unit("n4"), 1))
        end)

        it("attachment_guid tolerates junk: nil unit, out-of-range and non-numeric index", function()
            State.add_test_unit({
                unit_id = "n5",
                owner = "player1",
                skills = {},
                attachments = { "Reinforced Plate" },
            })
            unit("n5").attachment_guids = { "aaa111" }
            assert.is_nil(EffectRegistry.attachment_guid(nil, 1))
            assert.is_nil(EffectRegistry.attachment_guid(unit("n5"), 0))
            assert.is_nil(EffectRegistry.attachment_guid(unit("n5"), 99))
            assert.is_nil(EffectRegistry.attachment_guid(unit("n5"), nil))
            -- a unit_id string is accepted as a convenience
            assert.are.equal("aaa111", EffectRegistry.attachment_guid("n5", 1))
        end)

        -- ---- unequip returns the GUID ----

        it("unequip_attachment returns true plus the removed GUID", function()
            State.add_test_unit({ unit_id = "u_g1", owner = "player1", skills = {}, attachments = {} })
            EffectRegistry.equip_attachment("u_g1", "Reinforced Plate", "aaa111")
            local ok, removed = EffectRegistry.unequip_attachment("u_g1", "Reinforced Plate")
            assert.is_true(ok)
            assert.are.equal("aaa111", removed)
            assert.are.equal(0, #unit("u_g1").attachments)
            assert.are.equal(0, #unit("u_g1").attachment_guids)
        end)

        it("unequip_attachment returns true plus nil for an unbound attachment", function()
            State.add_test_unit({ unit_id = "u_g2", owner = "player1", skills = {}, attachments = {} })
            EffectRegistry.equip_attachment("u_g2", "Reinforced Plate")
            local ok, removed = EffectRegistry.unequip_attachment("u_g2", "Reinforced Plate")
            assert.is_true(ok)
            assert.is_nil(removed)
        end)

        it("unequip_attachment still returns false for an attachment not on the unit", function()
            State.add_test_unit({ unit_id = "u_g3", owner = "player1", skills = {}, attachments = {} })
            local ok, removed = EffectRegistry.unequip_attachment("u_g3", "Reinforced Plate")
            assert.is_false(ok)
            assert.is_nil(removed)
        end)

        it("keeps the survivor's GUID aligned after removing the first of two items", function()
            State.add_test_unit({
                unit_id = "u_g4",
                owner = "player1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = {},
            })
            EffectRegistry.equip_attachment("u_g4", "Reinforced Plate", "aaa111")
            EffectRegistry.equip_attachment("u_g4", "Feral Gauntlets", "bbb222")
            local ok, removed = EffectRegistry.unequip_attachment("u_g4", "Reinforced Plate")
            assert.is_true(ok)
            assert.are.equal("aaa111", removed)
            assert.are.equal(1, #unit("u_g4").attachments)
            assert.are.equal("Feral Gauntlets", unit("u_g4").attachments[1])
            assert.are.equal("bbb222", EffectRegistry.attachment_guid(unit("u_g4"), 1))
        end)

        -- ---- Umberland Lantern: BOTH early returns ----

        it("Umberland Lantern binds its GUID despite equip's early return", function()
            State.add_test_unit({
                unit_id = "lan1",
                card_name = "Disgraced Kinship", -- basic rank: the Flying+Phasing branch
                owner = "player1",
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("lan1", "Umberland Lantern", "lantern_guid"))
            assert.is_truthy(EffectRegistry.has_skill("lan1", "Flying"))
            assert.are.equal("lantern_guid", EffectRegistry.attachment_guid(unit("lan1"), 1))
        end)

        it("Umberland Lantern returns its GUID despite unequip's early return", function()
            State.add_test_unit({
                unit_id = "lan2",
                card_name = "Disgraced Kinship",
                owner = "player1",
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("lan2", "Umberland Lantern", "lantern_guid"))
            local ok, removed = EffectRegistry.unequip_attachment("lan2", "Umberland Lantern")
            assert.is_true(ok)
            assert.are.equal("lantern_guid", removed)
            assert.are.equal(0, #unit("lan2").attachments)
            assert.are.equal(0, #unit("lan2").attachment_guids)
            assert.is_false(EffectRegistry.has_skill("lan2", "Flying"))
        end)

        -- ---- bind_attachment_guid: the write half (S27 C3) ----
        --
        -- equip's 3rd argument covers every caller that knows the GUID BEFORE
        -- the equip. Reforge cannot: Bridge derives the dock offset from
        -- #unit.attachments, so the equip has to run first and the card is only
        -- identified afterwards. Without a write-after-the-fact primitive the
        -- Reforged item stays unbound forever.

        it("binds a GUID onto an entry a two-arg equip left unbound", function()
            State.add_test_unit({ unit_id = "b1", owner = "player1", skills = {}, attachments = {} })
            assert.is_true(EffectRegistry.equip_attachment("b1", "Reinforced Plate"))
            assert.is_nil(
                EffectRegistry.attachment_guid(unit("b1"), 1),
                "precondition: the two-arg equip bound nothing"
            )

            local ok, previous = EffectRegistry.bind_attachment_guid("b1", 1, "aaa111")

            assert.is_true(ok)
            assert.is_nil(previous, "there was nothing there to replace")
            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("b1"), 1))
            assert.are.equal(1, #unit("b1").attachment_guids, "and the list is dense and parallel")
        end)

        it("binds the LAST entry without disturbing the first, and keeps the list dense", function()
            State.add_test_unit({
                unit_id = "b2",
                owner = "player1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("b2", "Reinforced Plate", "aaa111"))
            assert.is_true(EffectRegistry.equip_attachment("b2", "Feral Gauntlets"))

            assert.is_true(EffectRegistry.bind_attachment_guid("b2", 2, "bbb222"))

            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("b2"), 1))
            assert.are.equal("bbb222", EffectRegistry.attachment_guid(unit("b2"), 2))
            assert.are.equal(2, #unit("b2").attachment_guids)
            -- A hole here is the failure `_guid_list`'s comment measured: it
            -- serializes as `null` and the decode truncates the list at it.
            assert.are.same({ "aaa111", "bbb222" }, unit("b2").attachment_guids)
        end)

        it("hands back the GUID it replaced, so a clobber is visible to the caller", function()
            State.add_test_unit({ unit_id = "b3", owner = "player1", skills = {}, attachments = {} })
            EffectRegistry.equip_attachment("b3", "Reinforced Plate", "aaa111")

            local ok, previous = EffectRegistry.bind_attachment_guid("b3", 1, "ccc333")

            assert.is_true(ok)
            assert.are.equal("aaa111", previous, "the card that just lost its binding is still findable")
            assert.are.equal("ccc333", EffectRegistry.attachment_guid(unit("b3"), 1))
        end)

        it("clears a binding on nil or the empty string, and never leaks the sentinel", function()
            State.add_test_unit({ unit_id = "b4", owner = "player1", skills = {}, attachments = {} })
            EffectRegistry.equip_attachment("b4", "Reinforced Plate", "aaa111")

            local ok, previous = EffectRegistry.bind_attachment_guid("b4", 1, nil)

            assert.is_true(ok)
            assert.are.equal("aaa111", previous)
            assert.is_nil(EffectRegistry.attachment_guid(unit("b4"), 1))
            assert.are.equal(1, #unit("b4").attachment_guids, "cleared, not shortened")
            assert.are.equal("", unit("b4").attachment_guids[1])
        end)

        it("clearing a unit that never had a GUID list leaves the field absent (equip's rule)", function()
            State.add_test_unit({ unit_id = "b5", owner = "player1", skills = {}, attachments = {} })
            EffectRegistry.equip_attachment("b5", "Reinforced Plate")

            assert.is_true(EffectRegistry.bind_attachment_guid("b5", 1, ""))

            assert.is_nil(
                unit("b5").attachment_guids,
                "a two-arg-equipped unit stays exactly as pre-S27 shaped as it was: nothing to record"
            )
        end)

        it("refuses an index with no attachment behind it, and an unknown unit", function()
            State.add_test_unit({ unit_id = "b6", owner = "player1", skills = {}, attachments = {} })
            EffectRegistry.equip_attachment("b6", "Reinforced Plate")

            assert.is_false(EffectRegistry.bind_attachment_guid("b6", 2, "aaa111"), "one attachment, no slot 2")
            assert.is_false(EffectRegistry.bind_attachment_guid("b6", 0, "aaa111"))
            assert.is_false(EffectRegistry.bind_attachment_guid("b6", nil, "aaa111"))
            assert.is_false(EffectRegistry.bind_attachment_guid("nobody", 1, "aaa111"))
            assert.is_nil(unit("b6").attachment_guids, "and a refusal writes nothing")
        end)

        it("materialises the list on a pre-S27 unit that has attachments but no GUIDs", function()
            State.add_test_unit({
                unit_id = "b7",
                owner = "player1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = { "Reinforced Plate", "Feral Gauntlets" },
            })
            assert.is_nil(unit("b7").attachment_guids, "precondition: the legacy save shape")

            assert.is_true(EffectRegistry.bind_attachment_guid("b7", 2, "bbb222"))

            assert.are.same({ "", "bbb222" }, unit("b7").attachment_guids, "padded, dense, and parallel")
            assert.is_nil(EffectRegistry.attachment_guid(unit("b7"), 1))
            assert.are.equal("bbb222", EffectRegistry.attachment_guid(unit("b7"), 2))
        end)

        it("a bound-after-the-fact GUID rides the unequip out, so the card is still movable", function()
            State.add_test_unit({ unit_id = "b8", owner = "player1", skills = {}, attachments = {} })
            EffectRegistry.equip_attachment("b8", "Reinforced Plate")
            EffectRegistry.bind_attachment_guid("b8", 1, "aaa111")

            local ok, removed = EffectRegistry.unequip_attachment("b8", "Reinforced Plate")

            assert.is_true(ok)
            assert.are.equal("aaa111", removed, "this is what the deploy swap carries the card by")
        end)

        -- ---- persistence rides along on deep_copy ----

        it("attachment_guids survives a State.serialize/deserialize round-trip unchanged", function()
            State.add_test_unit({
                unit_id = "rt_g",
                owner = "player1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = {},
            })
            EffectRegistry.equip_attachment("rt_g", "Reinforced Plate", "aaa111")
            EffectRegistry.equip_attachment("rt_g", "Feral Gauntlets")

            round_trip()

            assert.are.equal(2, #unit("rt_g").attachments)
            assert.are.equal(2, #unit("rt_g").attachment_guids)
            assert.are.equal("aaa111", EffectRegistry.attachment_guid(unit("rt_g"), 1))
            assert.is_nil(EffectRegistry.attachment_guid(unit("rt_g"), 2))
        end)
    end)

    -- =========================================================
    -- Max Health sync
    -- =========================================================

    describe("Max Health sync", function()
        it("increases max_health and health on register", function()
            State.add_test_unit({
                unit_id = "u1",
                max_health = 10,
                health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            EffectRegistry.register({
                source_id = "u1:Max Health",
                unit_id = "u1",
                skill_name = "Max Health",
                level = 3,
            })
            assert.are.equal(13, State.units["u1"].max_health)
            assert.are.equal(13, State.units["u1"].health)
        end)

        it("decreases max_health and clamps health on deregister", function()
            State.add_test_unit({
                unit_id = "u1",
                max_health = 10,
                health = 10,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            EffectRegistry.register({
                source_id = "u1:Max Health",
                unit_id = "u1",
                skill_name = "Max Health",
                level = 5,
            })
            -- Take some damage
            State.units["u1"].health = 12
            -- Now deregister the +5 HP
            EffectRegistry.deregister("u1:Max Health")
            assert.are.equal(10, State.units["u1"].max_health)
            -- S128 amendment (owner call 2026-11-15; RB p27 "Health: A unit's
            -- health is their [HP] minus the damage they have suffered."): 3
            -- damage suffered stays suffered, so 12 -> 7, not a clamp to 10.
            assert.are.equal(7, State.units["u1"].health)
        end)

        it("clamps health to new max on deregister, keeping gained health", function()
            State.add_test_unit({
                unit_id = "u1",
                max_health = 10,
                health = 2,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            EffectRegistry.register({
                source_id = "u1:Max Health",
                unit_id = "u1",
                skill_name = "Max Health",
                level = 5,
            })
            -- Health goes to 7 (2 + 5)
            assert.are.equal(7, State.units["u1"].health)
            -- Deregister: max goes back to 10. S128 amendment (RB p27, owner
            -- call 2026-11-15): 8 damage suffered stays suffered -- 7 -> 2.
            EffectRegistry.deregister("u1:Max Health")
            assert.are.equal(10, State.units["u1"].max_health)
            assert.are.equal(2, State.units["u1"].health)
        end)
    end)

    -- =========================================================
    -- reset
    -- =========================================================

    describe("reset", function()
        it("clears all data", function()
            EffectRegistry.register({
                source_id = "u1:Power",
                unit_id = "u1",
                skill_name = "Power",
                level = 1,
            })
            EffectRegistry.reset()
            assert.are.same({}, EffectRegistry._effects)
            assert.are.same({}, EffectRegistry._by_unit)
        end)
    end)

    -- =========================================================
    -- Subtype predicate (G5) -- the one helper every "Fallen"/"Spirit"
    -- consumer must go through
    -- =========================================================

    describe("card_has_subtype", function()
        it("is true for a card carrying the subtype", function()
            assert.is_true(EffectRegistry.card_has_subtype(CARD_DB["Disgraced Kinship"], "Fallen"))
        end)

        it("accepts a card NAME as well as a card table", function()
            assert.is_true(EffectRegistry.card_has_subtype("Stitched Corpse", "Fallen"))
        end)

        it("is FALSE for a Legion-faction card without the subtype", function()
            -- The whole point: faction "Legion of the Fallen" contains the
            -- string "Fallen" but the card's subtypes are {Human}.
            assert.is_false(EffectRegistry.card_has_subtype("Disciple of Anush-Vah", "Fallen"))
        end)

        it("matches the Spirit subtype (the always-false half of the old bug)", function()
            -- No faction contains "Spirit", so string.find(card.faction,
            -- "Spirit") was false for every card in the database.
            assert.is_true(EffectRegistry.card_has_subtype("Umberland Shade", "Spirit"))
            assert.is_false(EffectRegistry.card_has_subtype("Disgraced Kinship", "Spirit"))
        end)

        it("returns false for unknown names, nil, and cards with no subtypes", function()
            assert.is_false(EffectRegistry.card_has_subtype("No Such Card", "Fallen"))
            assert.is_false(EffectRegistry.card_has_subtype(nil, "Fallen"))
            assert.is_false(EffectRegistry.card_has_subtype({ faction = "Legion of the Fallen" }, "Fallen"))
        end)
    end)

    describe("unit_has_subtype", function()
        it("resolves through the unit's card_name", function()
            State.add_test_unit({ unit_id = "u_fallen", card_name = "Disgraced Kinship" })
            State.add_test_unit({ unit_id = "u_human", card_name = "Disciple of Anush-Vah" })
            assert.is_true(EffectRegistry.unit_has_subtype("u_fallen", "Fallen"))
            assert.is_false(EffectRegistry.unit_has_subtype("u_human", "Fallen"))
        end)

        it("returns false for an unknown unit", function()
            assert.is_false(EffectRegistry.unit_has_subtype("nobody", "Fallen"))
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Legacy registration
    -- =========================================================

    describe("register_legacy", function()
        -- Undying Will reads "Fallen allies gain Persist 1". `Fallen` is a
        -- SUBTYPE (card.subtypes), never a faction (G5) -- so the old
        -- `string.find(card.faction, "Fallen")` gate matched the FACTION
        -- "Legion of the Fallen" and handed Persist 1 to all 36 Legion cards
        -- instead of the 10 that carry the subtype.
        --
        -- Fixtures are REAL production CARD_DB entries (require("cards") at
        -- the top of this file loads the generated database), not fabricated
        -- ones -- see "Fixture Shape Must Match CARD_DB". The OLD fixtures
        -- here were `faction = "Fallen"` with no `subtypes` at all, a shape
        -- no real card has, and they passed identically with the bug present
        -- and absent. Real cards used:
        --   Disgraced Kinship      unit / basic / Legion / subtypes {Fallen} (no native Persist)
        --   Stitched Corpse        unit / basic / Legion / subtypes {Fallen, Stitched}
        --   Disciple of Anush-Vah  unit / basic / Legion / subtypes {Human}  <- Legion, NOT Fallen
        --   Tarok Beast            unit / basic / Primal Blood / subtypes {Beast}
        describe("Undying Will", function()
            it("grants Persist to an existing ally carrying the Fallen subtype", function()
                State.add_test_unit({
                    unit_id = "fallen1",
                    card_name = "Disgraced Kinship",
                    owner = "player1",
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Undying Will")
                assert.is_truthy(EffectRegistry.has_skill("fallen1", "Persist"))
            end)

            it("does NOT grant Persist to a Legion ally without the Fallen subtype", function()
                -- Disciple of Anush-Vah is faction "Legion of the Fallen" but
                -- its subtypes are {Human}. The substring bug granted it
                -- Persist 1 -- a free survival skill it must not have.
                State.add_test_unit({
                    unit_id = "legion_human",
                    card_name = "Disciple of Anush-Vah",
                    owner = "player1",
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Undying Will")
                assert.is_false(EffectRegistry.has_skill("legion_human", "Persist"))
            end)

            it("does not grant Persist to an ally of another faction", function()
                State.add_test_unit({
                    unit_id = "primal1",
                    card_name = "Tarok Beast",
                    owner = "player1",
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Undying Will")
                assert.is_false(EffectRegistry.has_skill("primal1", "Persist"))
            end)

            it("does not grant Persist to an enemy Fallen unit", function()
                State.add_test_unit({
                    unit_id = "enemy_fallen",
                    card_name = "Disgraced Kinship",
                    owner = "player2",
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Undying Will")
                assert.is_false(EffectRegistry.has_skill("enemy_fallen", "Persist"))
            end)

            it("grants Persist on future deploy of a Fallen-subtype unit", function()
                EffectRegistry.register_legacy("player1", "Undying Will")

                State.add_test_unit({
                    unit_id = "new_fallen",
                    card_name = "Stitched Corpse",
                    owner = "player1",
                    skills = {},
                })
                Events.fire("on_unit_deployed", {
                    unit_id = "new_fallen",
                    card_name = "Stitched Corpse",
                    owner = "player1",
                })
                assert.is_truthy(EffectRegistry.has_skill("new_fallen", "Persist"))
            end)

            it("does NOT grant Persist on future deploy of a Legion non-Fallen unit", function()
                -- The on-deploy path shares grant_persist with the retroactive
                -- loop, so it has to be pinned separately: a fix applied to
                -- only one of the two would still leak Persist here.
                EffectRegistry.register_legacy("player1", "Undying Will")

                State.add_test_unit({
                    unit_id = "new_legion_human",
                    card_name = "Disciple of Anush-Vah",
                    owner = "player1",
                    skills = {},
                })
                Events.fire("on_unit_deployed", {
                    unit_id = "new_legion_human",
                    card_name = "Disciple of Anush-Vah",
                    owner = "player1",
                })
                assert.is_false(EffectRegistry.has_skill("new_legion_human", "Persist"))
            end)

            it("does not write a phantom Persist into the unit's skills array", function()
                -- unit.skills IS serialized (State.serialize -> units), so a
                -- wrong grant survives a save/load and gets re-registered by
                -- rehydrate_after_load -> register_unit_skills even after the
                -- legacy is gone. Assert on the array itself, not just the
                -- registry.
                State.add_test_unit({
                    unit_id = "legion_human2",
                    card_name = "Disciple of Anush-Vah",
                    owner = "player1",
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Undying Will")
                for _, s in ipairs(State.units["legion_human2"].skills) do
                    assert.are_not.equal("Persist", type(s) == "table" and s.name or s)
                end
            end)
        end)

        describe("Fevered Surge", function()
            it("grants Spell Strike to non-Seeker ally", function()
                _G.CARD_DB["Normal Unit"] = {
                    card_type = "unit",
                    rank = "basic",
                    faction = "Neutral",
                    skills = {},
                }
                State.add_test_unit({
                    unit_id = "normal1",
                    card_name = "Normal Unit",
                    owner = "player1",
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Fevered Surge")
                assert.is_truthy(EffectRegistry.has_skill("normal1", "Spell Strike"))
            end)

            it("upgrades existing Spell Strike", function()
                _G.CARD_DB["Striker"] = {
                    card_type = "unit",
                    rank = "basic",
                    faction = "Neutral",
                    skills = { { name = "Spell Strike", level = 1 } },
                }
                State.add_test_unit({
                    unit_id = "striker1",
                    card_name = "Striker",
                    owner = "player1",
                    skills = { { name = "Spell Strike", level = 1 } },
                })
                EffectRegistry.register_unit_skills("striker1")

                EffectRegistry.register_legacy("player1", "Fevered Surge")
                local level = EffectRegistry.has_skill("striker1", "Spell Strike")
                assert.are.equal(2, level)
            end)

            it("excludes Seeker units", function()
                _G.CARD_DB["My Seeker"] = {
                    card_type = "seeker",
                    rank = "seeker",
                    faction = "Neutral",
                    skills = {},
                }
                State.add_test_unit({
                    unit_id = "seeker1",
                    card_name = "My Seeker",
                    owner = "player1",
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Fevered Surge")
                assert.is_false(EffectRegistry.has_skill("seeker1", "Spell Strike"))
            end)
        end)

        describe("Brutal Charge", function()
            it("+2 POW during charge", function()
                _G.CARD_DB["Charger"] = {
                    card_type = "unit",
                    rank = "basic",
                    faction = "Neutral",
                    skills = {},
                }
                local uid = State.add_test_unit({
                    unit_id = "charger1",
                    card_name = "Charger",
                    owner = "player1",
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 6, def = 3, hp = 10 },
                    skills = {},
                })

                EffectRegistry.register_legacy("player1", "Brutal Charge")

                -- Without charging: normal POW
                local pow_hit = Combat.effective_stat(uid, "pow_hit")
                assert.are.equal(4, pow_hit)

                -- With charging: +2 on the virtual pow_mod (applied ONCE by
                -- resolve_attack, crit included -- S52 fix round), not on
                -- pow_hit/pow_graze separately (a crit used to gain +4).
                State.current_activation = { unit_id = uid, is_charging = true }
                assert.are.equal(4, Combat.effective_stat(uid, "pow_hit"))
                assert.are.equal(2, Combat.effective_stat(uid, "pow_graze"))
                assert.are.equal(2, Combat.effective_stat(uid, "pow_mod"))
                State.current_activation = nil
            end)

            it("applies Knockback 5 on charge attack via generic handler", function()
                _G.CARD_DB["Charger2"] = {
                    card_type = "unit",
                    rank = "basic",
                    faction = "Neutral",
                    skills = {},
                }
                State.add_test_unit({
                    unit_id = "charger2",
                    card_name = "Charger2",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 6, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "charge_target",
                    card_name = "Target",
                    owner = "player2",
                    position = { 0.5, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })

                EffectRegistry.register_legacy("player1", "Brutal Charge")

                -- Brutal Charge no longer registers its own KB handler;
                -- the generic Knockback subscriber (registered via
                -- EffectRegistry.reset → _register_knockback_generic)
                -- handles it via effective_knockback's Brutal-Charge
                -- conditional grant.
                State.current_activation = { unit_id = "charger2", is_charging = true }
                Combat._die_override = 15

                Events.fire("on_attack_hit_pre_damage", {
                    attacker_id = "charger2",
                    target_id = "charge_target",
                    attack_type = "melee",
                    result = { result_type = "hit", damage = 6 },
                })

                -- Target should have been pushed 5" away
                local target_pos = State.units["charge_target"].position
                local target_x = target_pos.x or target_pos[1]
                -- Was at 0.5, pushed 5 away from 0 → should be at 5.5
                assert.is_true(target_x > 5)
                State.current_activation = nil
            end)

            it("no effect during non-charge", function()
                _G.CARD_DB["Charger3"] = {
                    card_type = "unit",
                    rank = "basic",
                    faction = "Neutral",
                    skills = {},
                }
                local uid = State.add_test_unit({
                    unit_id = "charger3",
                    card_name = "Charger3",
                    owner = "player1",
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 6, def = 3, hp = 10 },
                })

                EffectRegistry.register_legacy("player1", "Brutal Charge")

                -- Without charging: normal POW
                State.current_activation = { unit_id = uid, is_charging = false }
                local pow_hit = Combat.effective_stat(uid, "pow_hit")
                assert.are.equal(4, pow_hit) -- no bonus
                State.current_activation = nil
            end)

            it("no Knockback when not charging (generic handler skips)", function()
                _G.CARD_DB["Charger4"] = {
                    card_type = "unit",
                    rank = "basic",
                    faction = "Neutral",
                    skills = {},
                }
                State.add_test_unit({
                    unit_id = "charger4",
                    card_name = "Charger4",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 6, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "charger4_target",
                    card_name = "Target",
                    owner = "player2",
                    position = { 0.5, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                EffectRegistry.register_legacy("player1", "Brutal Charge")

                -- No current_activation → Brutal-Charge conditional grant
                -- doesn't apply, base has_skill = 0 → effective = 0.
                Events.fire("on_attack_hit_pre_damage", {
                    attacker_id = "charger4",
                    target_id = "charger4_target",
                    attack_type = "melee",
                    result = { result_type = "hit", damage = 6 },
                })

                local pos = State.units["charger4_target"].position
                local target_x = pos.x or pos[1]
                assert.are.equal(0.5, target_x) -- unmoved
            end)

            -- S72 A1 (register RP-11 / D-9): every production caller of
            -- register_legacy passes the CARD name (setup.lua, rehydrate's
            -- player.legacy_card), i.e. "Storm's Eye" -- never the skill name.
            -- The examples above register "Brutal Charge" directly, a path
            -- production never takes, so they stayed green over a dead
            -- Knockback half. These register the real CARD_DB entry.
            describe("registered by CARD name (Storm's Eye, the production path)", function()
                before_each(function()
                    assert.is_table(CARD_DB["Storm's Eye"])
                    State.add_test_unit({
                        unit_id = "se_charger",
                        card_name = "Soldier",
                        owner = "player1",
                        position = { 0, 1, 0 },
                        stats = { acc = 5, pow = "4/2", rng = 0, spd = 6, def = 3, hp = 10 },
                        skills = {},
                    })
                    State.add_test_unit({
                        unit_id = "se_target",
                        card_name = "Target",
                        owner = "player2",
                        position = { 0.5, 1, 0 },
                        max_health = 20,
                        stats = { acc = 5, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                        skills = {},
                    })
                    EffectRegistry.register_legacy("player1", "Storm's Eye")
                end)

                after_each(function()
                    State.current_activation = nil
                    Combat._die_override = nil
                end)

                it("effective Knockback 5 for the owner's charging unit", function()
                    State.current_activation = { unit_id = "se_charger", is_charging = true }
                    assert.are.equal(5, EffectRegistry.effective_knockback("se_charger"))
                end)

                it("0 for the owner's unit when NOT charging", function()
                    State.current_activation = { unit_id = "se_charger", is_charging = false }
                    assert.are.equal(0, EffectRegistry.effective_knockback("se_charger"))
                    State.current_activation = nil
                    assert.are.equal(0, EffectRegistry.effective_knockback("se_charger"))
                end)

                it("0 for the OPPONENT's charging unit (the legacy is player1's)", function()
                    State.current_activation = { unit_id = "se_target", is_charging = true }
                    assert.are.equal(0, EffectRegistry.effective_knockback("se_target"))
                end)

                it("a charge hit by the owner's unit pushes the defender 5", function()
                    State.current_activation = { unit_id = "se_charger", is_charging = true }
                    Combat._die_override = 15

                    Events.fire("on_attack_hit_pre_damage", {
                        attacker_id = "se_charger",
                        target_id = "se_target",
                        attack_type = "melee",
                        result = { result_type = "hit", damage = 6 },
                    })

                    local pos = State.units["se_target"].position
                    local target_x = pos.x or pos[1]
                    -- Was at 0.5, pushed 5 away from 0 -> 5.5
                    assert.is_true(target_x > 5)
                end)
            end)

            -- S73 (verifier gap A15): every seat holds SOME seeker legacy, so
            -- the gate must discriminate the card, not merely find one. Ihreniv
            -- (griza's real CARD_DB legacy: Last Wail, Essence Burst) carries
            -- no Brutal Charge -- a charge by its owner's unit has no Knockback.
            describe("registered by a CARD without Brutal Charge (Ihreniv)", function()
                before_each(function()
                    assert.is_table(CARD_DB["Ihreniv"])
                    assert.is_false(EffectRegistry.card_has_skill("Ihreniv", "Brutal Charge"))
                    State.add_test_unit({
                        unit_id = "ih_charger",
                        card_name = "Soldier",
                        owner = "player1",
                        position = { 0, 1, 0 },
                        stats = { acc = 5, pow = "4/2", rng = 0, spd = 6, def = 3, hp = 10 },
                        skills = {},
                    })
                    EffectRegistry.register_legacy("player1", "Ihreniv")
                end)

                after_each(function()
                    State.current_activation = nil
                end)

                it("0 for the owner's CHARGING unit (S73 A15)", function()
                    State.current_activation = { unit_id = "ih_charger", is_charging = true }
                    assert.are.equal(0, EffectRegistry.effective_knockback("ih_charger"))
                end)
            end)
        end)

        -- =================================================================
        -- Generic Knockback handler (Phase 2H-50 §60)
        -- Single subscriber on on_attack_hit_pre_damage, gated on
        -- effective_knockback(attacker_id) > 0. Sources: attachment
        -- (Horned Helmet), unit-native skill, Brutal Charge conditional.
        -- =================================================================
        describe("generic Knockback handler", function()
            it("attachment-granted Knockback fires push on hit", function()
                State.add_test_unit({
                    unit_id = "kb_attacker",
                    card_name = "Soldier",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 5, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "kb_target",
                    card_name = "Target",
                    owner = "player2",
                    position = { 1, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })

                -- Horned Helmet grants Knockback 4 + Power 1
                EffectRegistry.equip_attachment("kb_attacker", "Horned Helmet")
                assert.are.equal(4, EffectRegistry.has_skill("kb_attacker", "Knockback"))
                assert.are.equal(4, EffectRegistry.effective_knockback("kb_attacker"))

                Events.fire("on_attack_hit_pre_damage", {
                    attacker_id = "kb_attacker",
                    target_id = "kb_target",
                    attack_type = "melee",
                    result = { result_type = "hit", damage = 5 },
                })

                local pos = State.units["kb_target"].position
                local target_x = pos.x or pos[1]
                -- Was at x=1, pushed 4" away from x=0 → ends near x=5
                assert.is_true(target_x > 4.5, "expected target pushed past x=4.5, got " .. tostring(target_x))
            end)

            it("skips push on graze / miss / crit_graze", function()
                State.add_test_unit({
                    unit_id = "kb_a2",
                    card_name = "Soldier",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 5, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "kb_t2",
                    card_name = "Target",
                    owner = "player2",
                    position = { 1, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                EffectRegistry.equip_attachment("kb_a2", "Horned Helmet")

                for _, rt in ipairs({ "graze", "crit_graze", "miss" }) do
                    Events.fire("on_attack_hit_pre_damage", {
                        attacker_id = "kb_a2",
                        target_id = "kb_t2",
                        attack_type = "melee",
                        result = { result_type = rt, damage = 1 },
                    })
                end

                local pos = State.units["kb_t2"].position
                local target_x = pos.x or pos[1]
                assert.are.equal(1, target_x) -- unmoved
            end)

            it("crit_hit triggers Knockback", function()
                State.add_test_unit({
                    unit_id = "kb_a3",
                    card_name = "Soldier",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 5, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "kb_t3",
                    card_name = "Target",
                    owner = "player2",
                    position = { 1, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                EffectRegistry.equip_attachment("kb_a3", "Horned Helmet")

                Events.fire("on_attack_hit_pre_damage", {
                    attacker_id = "kb_a3",
                    target_id = "kb_t3",
                    attack_type = "melee",
                    result = { result_type = "crit_hit", damage = 10 },
                })

                local pos = State.units["kb_t3"].position
                local target_x = pos.x or pos[1]
                assert.is_true(target_x > 4.5, "expected push on crit_hit, got x=" .. tostring(target_x))
            end)

            it("respects continuations queue + auto-resolver picked distance", function()
                State.add_test_unit({
                    unit_id = "kb_a4",
                    card_name = "Soldier",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 5, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "kb_t4",
                    card_name = "Target",
                    owner = "player2",
                    position = { 1, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                EffectRegistry.equip_attachment("kb_a4", "Horned Helmet") -- Knockback 4

                -- Auto-resolver picks distance 2 from the UI prompt.
                _G.UI_Decision = _G.UI_Decision or {}
                local prompted_max = nil
                _G.UI_Decision.show_knockback_prompt = function(opts)
                    prompted_max = opts.max_inches
                    opts.on_resolve(2)
                end

                local pre_event = {
                    attacker_id = "kb_a4",
                    target_id = "kb_t4",
                    attack_type = "melee",
                    result = { result_type = "hit", damage = 5 },
                    continuations = {},
                }
                Events.fire("on_attack_hit_pre_damage", pre_event)
                -- Drain the continuation queue.
                for _, cont in ipairs(pre_event.continuations) do
                    cont(function() end)
                end

                assert.are.equal(4, prompted_max)
                local pos = State.units["kb_t4"].position
                local target_x = pos.x or pos[1]
                -- Pushed 2" not 4" — was at x=1, ends near x=3
                assert.is_true(
                    target_x > 2.5 and target_x < 3.5,
                    'expected x near 3 (2" push), got ' .. tostring(target_x)
                )

                _G.UI_Decision.show_knockback_prompt = nil
            end)

            it("decline (0) does not push but still resolves the continuation", function()
                State.add_test_unit({
                    unit_id = "kb_a5",
                    card_name = "Soldier",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 5, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "kb_t5",
                    card_name = "Target",
                    owner = "player2",
                    position = { 1, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                EffectRegistry.equip_attachment("kb_a5", "Horned Helmet")

                _G.UI_Decision = _G.UI_Decision or {}
                _G.UI_Decision.show_knockback_prompt = function(opts)
                    opts.on_resolve(0) -- decline
                end

                local resumed = false
                local pre_event = {
                    attacker_id = "kb_a5",
                    target_id = "kb_t5",
                    attack_type = "melee",
                    result = { result_type = "hit", damage = 5 },
                    continuations = {},
                }
                Events.fire("on_attack_hit_pre_damage", pre_event)
                for _, cont in ipairs(pre_event.continuations) do
                    cont(function()
                        resumed = true
                    end)
                end

                assert.is_true(resumed, "continuation must call done() so attack lifecycle resumes")
                local pos = State.units["kb_t5"].position
                local target_x = pos.x or pos[1]
                assert.are.equal(1, target_x) -- unmoved

                _G.UI_Decision.show_knockback_prompt = nil
            end)

            it("no Knockback skill: handler is a no-op", function()
                State.add_test_unit({
                    unit_id = "no_kb_a",
                    card_name = "Soldier",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 5, def = 3, hp = 10 },
                })
                State.add_test_unit({
                    unit_id = "no_kb_t",
                    card_name = "Target",
                    owner = "player2",
                    position = { 1, 1, 0 },
                    max_health = 20,
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })

                Events.fire("on_attack_hit_pre_damage", {
                    attacker_id = "no_kb_a",
                    target_id = "no_kb_t",
                    attack_type = "melee",
                    result = { result_type = "hit", damage = 5 },
                })

                local pos = State.units["no_kb_t"].position
                local target_x = pos.x or pos[1]
                assert.are.equal(1, target_x)
            end)

            it("effective_knockback: Brutal Charge does NOT stack above baseline", function()
                State.add_test_unit({
                    unit_id = "bc_stack",
                    card_name = "Soldier",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    stats = { acc = 5, pow = "4/2", rng = 0, spd = 5, def = 3, hp = 10 },
                })
                EffectRegistry.equip_attachment("bc_stack", "Horned Helmet") -- KB 4
                EffectRegistry.register_legacy("player1", "Brutal Charge")
                State.current_activation = { unit_id = "bc_stack", is_charging = true }

                -- Brutal Charge grants conditional 5; baseline is 4.
                -- Conditional wins (max), result is 5 — not 4+5.
                assert.are.equal(5, EffectRegistry.effective_knockback("bc_stack"))

                State.current_activation = nil
                -- Without charging, only the baseline 4 applies.
                assert.are.equal(4, EffectRegistry.effective_knockback("bc_stack"))
            end)
        end)
    end)

    -- =========================================================
    -- Production bug fix: legacy effects were never registered in real
    -- play. setup.lua writes State.players[pk].legacy_card (state.lua's
    -- declared field); rehydrate_after_load read player.legacy_name,
    -- which nothing in lua/ ever sets. Result: every legacy effect
    -- (Relentless Surge, Call the Fallen, Death's Whisper's siblings,
    -- etc.) sat inert for the lifetime of a real game.
    -- =========================================================
    describe("rehydrate_after_load — legacy_card field (production bug fix)", function()
        it("registers a legacy from player.legacy_card", function()
            -- Real CARD_DB entry (Legion, basic, subtypes {Fallen}) — a
            -- fabricated `faction = "Fallen"` card is a shape no real card
            -- has and would keep passing if the subtype gate regressed.
            State.add_test_unit({
                unit_id = "fallen1",
                card_name = "Disgraced Kinship",
                owner = "player1",
                skills = {},
            })
            State.players.player1.legacy_card = "Undying Will"

            EffectRegistry.rehydrate_after_load()

            -- Not just "was register_legacy called" — the actual handler
            -- must exist and the effect must actually fire.
            assert.is_truthy(
                Events._handlers_by_source["legacy:undying_will:player1"],
                "on_unit_deployed handler must be registered"
            )
            assert.is_truthy(EffectRegistry.has_skill("fallen1", "Persist"))
        end)

        it("falls back to player.legacy_name when legacy_card is absent", function()
            State.add_test_unit({
                unit_id = "fallen2",
                card_name = "Disgraced Kinship",
                owner = "player1",
                skills = {},
            })
            State.players.player1.legacy_name = "Undying Will"

            EffectRegistry.rehydrate_after_load()

            assert.is_truthy(EffectRegistry.has_skill("fallen2", "Persist"))
        end)

        it("does not double-register when called twice", function()
            State.players.player1.legacy_card = "Undying Will"

            EffectRegistry.rehydrate_after_load()
            EffectRegistry.rehydrate_after_load()

            assert.are.equal(1, #State._legacy_effects.player1)
            local count = 0
            for _, h in ipairs(Events._handlers["on_unit_deployed"] or {}) do
                if h.source_id == "legacy:undying_will:player1" then
                    count = count + 1
                end
            end
            assert.are.equal(1, count, "rehydrate must not double-register the legacy handler")
        end)

        it(
            "does not duplicate State._legacy_effects[pk] across a VM reload"
                .. " (module-level guard wiped, State survives deserialize)",
            function()
                -- Mirrors the real onLoad sequence: State.init() clears
                -- _legacy_effects, then State.deserialize restores the saved
                -- array — but EffectRegistry._legacy_registered is a
                -- module-level table (not serialized), so a genuine VM
                -- reload starts it empty even though State._legacy_effects
                -- already has the entry from the prior session.
                State.players.player1.legacy_card = "Undying Will"
                State._legacy_effects.player1 = { "Undying Will" }

                EffectRegistry.rehydrate_after_load()

                assert.are.equal(
                    1,
                    #State._legacy_effects.player1,
                    "State._legacy_effects[pk] must not grow a duplicate entry on load"
                )
            end
        )
    end)

    describe("register_legacy idempotency (production bug fix)", function()
        it("registers once and appends to _legacy_effects once when called twice for the same player+legacy", function()
            EffectRegistry.register_legacy("player1", "Undying Will")
            EffectRegistry.register_legacy("player1", "Undying Will")

            assert.are.equal(1, #State._legacy_effects.player1)
            local count = 0
            for _, h in ipairs(Events._handlers["on_unit_deployed"] or {}) do
                if h.source_id == "legacy:undying_will:player1" then
                    count = count + 1
                end
            end
            assert.are.equal(1, count)
        end)

        it("gives two different players the same legacy card their own handler each", function()
            State.add_test_unit({ unit_id = "p1u", card_name = "Disgraced Kinship", owner = "player1", skills = {} })
            State.add_test_unit({ unit_id = "p2u", card_name = "Dead-at-Arms", owner = "player2", skills = {} })

            EffectRegistry.register_legacy("player1", "Undying Will")
            EffectRegistry.register_legacy("player2", "Undying Will")

            assert.is_truthy(Events._handlers_by_source["legacy:undying_will:player1"])
            assert.is_truthy(Events._handlers_by_source["legacy:undying_will:player2"])
            assert.is_truthy(EffectRegistry.has_skill("p1u", "Persist"))
            assert.is_truthy(EffectRegistry.has_skill("p2u", "Persist"))
        end)
    end)

    -- =========================================================
    -- transfer_attachments (Phase 2F-3)
    -- =========================================================

    describe("transfer_attachments", function()
        it("transfers all attachments from one unit to another", function()
            CARD_DB["Sword"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            State.init()
            Events.reset()
            EffectRegistry.reset()
            local u1 = State.add_test_unit({ unit_id = "u1", owner = "player1" })
            local u2 = State.add_test_unit({ unit_id = "u2", owner = "player1" })
            EffectRegistry.equip_attachment(u1, "Sword")
            assert.equals(1, #State.units[u1].attachments)

            local transferred = EffectRegistry.transfer_attachments(u1, u2)
            assert.equals(1, #transferred)
            assert.equals("Sword", transferred[1])
            assert.equals(0, #State.units[u1].attachments)
            assert.equals(1, #State.units[u2].attachments)
        end)

        it("excludes relics when exclude_relics is true", function()
            CARD_DB["Sword"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            CARD_DB["TestRelic"] = { card_type = "relic", skills = {}, echo_cost = 2 }
            State.init()
            Events.reset()
            EffectRegistry.reset()
            local u1 = State.add_test_unit({ unit_id = "u1", owner = "player1" })
            local u2 = State.add_test_unit({ unit_id = "u2", owner = "player1" })
            EffectRegistry.equip_attachment(u1, "Sword")
            EffectRegistry.equip_attachment(u1, "TestRelic")

            local transferred = EffectRegistry.transfer_attachments(u1, u2, { exclude_relics = true })
            assert.equals(1, #transferred)
            assert.equals("Sword", transferred[1])
            -- Relic stays on source
            assert.equals(1, #State.units[u1].attachments)
            assert.equals("TestRelic", State.units[u1].attachments[1])
        end)

        it("transfers only relics when relics_only is true", function()
            CARD_DB["Sword"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            CARD_DB["TestRelic"] = { card_type = "relic", skills = {}, echo_cost = 2 }
            State.init()
            Events.reset()
            EffectRegistry.reset()
            local u1 = State.add_test_unit({ unit_id = "u1", owner = "player1" })
            local u2 = State.add_test_unit({ unit_id = "u2", owner = "player1" })
            EffectRegistry.equip_attachment(u1, "Sword")
            EffectRegistry.equip_attachment(u1, "TestRelic")

            local transferred = EffectRegistry.transfer_attachments(u1, u2, { relics_only = true })
            assert.equals(1, #transferred)
            assert.equals("TestRelic", transferred[1])
            -- Non-relic stays on source
            assert.equals(1, #State.units[u1].attachments)
            assert.equals("Sword", State.units[u1].attachments[1])
        end)

        it("discards overflow when target slot is full", function()
            CARD_DB["Sword1"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            CARD_DB["Sword2"] = { card_type = "attachment", skills = {}, echo_cost = 1 }
            State.init()
            Events.reset()
            EffectRegistry.reset()
            local u1 = State.add_test_unit({ unit_id = "u1", owner = "player1" })
            local u2 = State.add_test_unit({ unit_id = "u2", owner = "player1" })
            EffectRegistry.equip_attachment(u1, "Sword1")
            EffectRegistry.equip_attachment(u2, "Sword2") -- fill u2's slot

            local transferred = EffectRegistry.transfer_attachments(u1, u2)
            assert.equals(0, #transferred) -- couldn't equip
            -- Overflow goes to owner's discard
            local found = false
            for _, c in ipairs(State.players.player1.discard) do
                if c == "Sword1" then
                    found = true
                end
            end
            assert.is_true(found)
        end)
    end)

    -- =========================================================
    -- Phase 2H-33 — _sync_max_health pushes deltas to HUD
    -- =========================================================

    describe("_sync_max_health HUD propagation (2H-33)", function()
        local hud_calls
        local saved_modify_max
        local saved_modify_health
        local saved_get_obj

        before_each(function()
            hud_calls = {}
            saved_modify_max = HudCompat.modify_max_health
            saved_modify_health = HudCompat.modify_health
            saved_get_obj = _G.getObjectFromGUID
            HudCompat.modify_max_health = function(_obj, amount)
                table.insert(hud_calls, { kind = "max", amount = amount })
            end
            HudCompat.modify_health = function(_obj, amount)
                table.insert(hud_calls, { kind = "current", amount = amount })
            end
            _G.getObjectFromGUID = function(_guid)
                return { _stub = true }
            end
        end)

        after_each(function()
            HudCompat.modify_max_health = saved_modify_max
            HudCompat.modify_health = saved_modify_health
            _G.getObjectFromGUID = saved_get_obj
        end)

        it("emits modify_max_health(+5) and modify_health(+5) on equip", function()
            CARD_DB["TestRelicMaxHP"] = {
                card_type = "relic",
                name = "TestRelicMaxHP",
                skills = { { name = "Max Health", level = 5 } },
            }
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                guid = "stub_guid",
                health = 12,
                max_health = 12,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 12 },
            })
            EffectRegistry.equip_attachment("u1", "TestRelicMaxHP")
            assert.are.equal(2, #hud_calls)
            assert.are.equal("max", hud_calls[1].kind)
            assert.are.equal(5, hud_calls[1].amount)
            assert.are.equal("current", hud_calls[2].kind)
            assert.are.equal(5, hud_calls[2].amount)
        end)

        it("emits the max write BEFORE the current write on unequip too", function()
            -- Order flipped deliberately (S24). It used to be current-first on
            -- the decrease path, justified by "drop current first so the next
            -- ModifyMaxHealth doesn't strand current above the new cap".
            -- There is no cap: every shipped ModifyHealth body is
            -- `state.health.current = math.max(0, current + amount)` -- a floor
            -- and nothing else (checked against all 468 model scripts in
            -- Mods/Workshop/3408533548.json.pristine.20260802).
            --
            -- What IS real is that on 390 of those 468 the max write also moves
            -- current, so the current write has to be the one that lands. Max
            -- first, then converge current against a fresh read: one rule, both
            -- directions, all three shipped script variants. See the model-side
            -- convergence tests below.
            CARD_DB["TestRelicMaxHP"] = {
                card_type = "relic",
                name = "TestRelicMaxHP",
                skills = { { name = "Max Health", level = 5 } },
            }
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                guid = "stub_guid",
                health = 12,
                max_health = 12,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 12 },
            })
            EffectRegistry.equip_attachment("u1", "TestRelicMaxHP")
            hud_calls = {} -- reset to capture only unequip calls
            EffectRegistry.unequip_attachment("u1", "TestRelicMaxHP")
            assert.are.equal(2, #hud_calls)
            assert.are.equal("max", hud_calls[1].kind)
            assert.are.equal(-5, hud_calls[1].amount)
            assert.are.equal("current", hud_calls[2].kind)
            assert.are.equal(-5, hud_calls[2].amount)
        end)

        it("does not emit HUD calls when delta is zero (idempotent re-register)", function()
            CARD_DB["TestRelicMaxHP"] = {
                card_type = "relic",
                name = "TestRelicMaxHP",
                skills = { { name = "Max Health", level = 5 } },
            }
            State.add_test_unit({
                unit_id = "u1",
                owner = "player1",
                guid = "stub_guid",
                health = 12,
                max_health = 12,
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 12 },
            })
            EffectRegistry.equip_attachment("u1", "TestRelicMaxHP")
            hud_calls = {}
            -- Manually invoke sync — it should detect new_max == old_max and emit nothing.
            EffectRegistry._sync_max_health("u1")
            assert.are.equal(0, #hud_calls)
        end)
    end)

    -- =========================================================
    -- S24 — _sync_max_health must converge the MODEL, not just the engine
    --
    -- The three tests above assert which deltas were EMITTED. That is exactly
    -- the shape of spec that let this bug ship: a sequence of individually
    -- plausible deltas can still land the bar on the wrong number, and a spec
    -- that only checks State.units[uid].health stays green through it. These
    -- run the real HudCompat against a STATEFUL fake of the shipped model
    -- script and assert what the player ends up reading.
    --
    -- It became load-bearing in Stage D: before it, a summoned unit's guid was
    -- the synthetic "guid_<uid>" and resolved to nothing, so every push here
    -- was a silent no-op. Now that claim_standee_for_card actually succeeds,
    -- these deltas hit a real standee.
    -- =========================================================

    describe("_sync_max_health model convergence (S24)", function()
        ---A JSON stand-in that round-trips real tables.
        ---
        ---spec/tts_mock.lua's JSON.decode returns an EMPTY table for every
        ---string, so HudCompat.read_health can never succeed against it and a
        ---spec built on it would only ever exercise the blind path. Same
        ---helper as spec/hud_compat_spec.lua's, for the same reason.
        local function install_json_passthrough()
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
        end

        ---A STATEFUL fake of one shipped RSS_Model script's health half.
        ---
        ---`variant` picks which of the THREE ModifyMaxHealth bodies the mod
        ---actually ships runs. Counted over the 468 model scripts in
        ---Mods/Workshop/3408533548.json.pristine.20260802:
        ---  * "max_only" (78) -- `state.health.max = max(0, max + amount)`,
        ---    current untouched.
        ---  * "mhm_unpatched" (390, as the Workshop ships them) -- the
        ---    `state.health.max` assignment is COMMENTED OUT. The body bumps
        ---    `state.health.current` by amount and accumulates a file-scope
        ---    `maxHealthMod`; SyncHealth renders
        ---    `current .. "/" .. (state.health.max + maxHealthMod)`. That is
        ---    the double-bump ModIntegrity check 1 counts.
        ---  * "mhm_patched" -- the same body after
        ---    scripts/fix_max_health_bump.py strips the current bump. This is
        ---    what the live mod and save hold today.
        ---
        ---Two properties are load-bearing and a laxer mock hides the bug:
        ---  * `displayed_max()` (what the player reads) is NOT `state.health.max`
        ---    on the mhm variants -- onSave serializes `state` only, and
        ---    maxHealthMod is not in it. So the engine cannot read the displayed
        ---    max back, and any fix that depends on reading it is wrong.
        ---  * neither ModifyHealth body clamps at max. Both are
        ---    `math.max(0, current + amount)`: a floor, no ceiling.
        ---@param base_max integer printed health on the reference card
        ---@param variant string "max_only" | "mhm_unpatched" | "mhm_patched"
        local function make_standee(base_max, variant)
            local m = { current = base_max, state_max = base_max, mod = 0, calls = {} }
            m.displayed_max = function()
                return m.state_max + m.mod
            end
            m.obj = {
                call = function(fn, params)
                    table.insert(m.calls, fn .. ":" .. tostring(params and params.amount))
                    if fn == "onSave" then
                        return JSON.encode({ state = { health = { current = m.current, max = m.state_max } } })
                    elseif fn == "ModifyHealth" then
                        m.current = math.max(0, m.current + params.amount)
                    elseif fn == "ModifyMaxHealth" then
                        if variant == "max_only" then
                            m.state_max = math.max(0, m.state_max + params.amount)
                        elseif params.amount >= 0 or m.mod > -m.state_max then
                            -- The shipped negative branch is gated on
                            -- `maxHealthMod > (state.health.max * -1)`.
                            m.mod = m.mod + params.amount
                            if variant == "mhm_unpatched" then
                                m.current = math.max(0, m.current + params.amount)
                            end
                        end
                    end
                end,
            }
            return m
        end

        ---Citadel Crossbowman (8 HP printed) with its standee bound.
        local function seed_crossbowman(variant)
            local m = make_standee(8, variant)
            State.add_test_unit({
                unit_id = "u_bow",
                owner = "player1",
                guid = "standee_bow",
                card_name = "Citadel Crossbowman",
                health = 8,
                max_health = 8,
                stats = { acc = 3, pow = "3/1", rng = 8, spd = 6, def = 11, hp = 8 },
            })
            _G.getObjectFromGUID = function()
                return m.obj
            end
            return m
        end

        before_each(function()
            install_json_passthrough()
        end)

        it("lands the bar on 11/11 on an UNPATCHED script -- the +3 was permanent drift", function()
            -- Measured pre-fix: ModifyMaxHealth:3 then ModifyHealth:3 on a
            -- script whose max write ALSO bumps current -> engine 11/11, bar
            -- 14/11. Every later write is a delta, so the +3 offset never
            -- comes back out.
            local m = seed_crossbowman("mhm_unpatched")
            EffectRegistry.equip_attachment("u_bow", "Amulet of Vigor")

            assert.are.equal(11, State.units["u_bow"].max_health)
            assert.are.equal(11, State.units["u_bow"].health)
            assert.are.equal(11, m.current, "the bar's current must match the engine, not double-count the bump")
            assert.are.equal(11, m.displayed_max())
        end)

        it("does not write current at all on an unpatched script -- the max write already moved it", function()
            local m = seed_crossbowman("mhm_unpatched")
            EffectRegistry.equip_attachment("u_bow", "Amulet of Vigor")

            local health_writes = 0
            for _, c in ipairs(m.calls) do
                if c:sub(1, 13) == "ModifyHealth:" then
                    health_writes = health_writes + 1
                end
            end
            assert.are.equal(0, health_writes, "the current correction must be computed AFTER the max write")
        end)

        it("lands the bar on 11/11 on a PATCHED script", function()
            local m = seed_crossbowman("mhm_patched")
            EffectRegistry.equip_attachment("u_bow", "Amulet of Vigor")
            assert.are.equal(11, m.current)
            assert.are.equal(11, m.displayed_max())
        end)

        it("lands the bar on 11/11 on the max-only script", function()
            local m = seed_crossbowman("max_only")
            EffectRegistry.equip_attachment("u_bow", "Amulet of Vigor")
            assert.are.equal(11, m.current)
            assert.are.equal(11, m.displayed_max())
        end)

        it("returns the bar to 8/8 when the attachment comes off, on every variant", function()
            for _, variant in ipairs({ "mhm_unpatched", "mhm_patched", "max_only" }) do
                State.init()
                EffectRegistry.reset()
                local m = seed_crossbowman(variant)
                EffectRegistry.equip_attachment("u_bow", "Amulet of Vigor")
                EffectRegistry.unequip_attachment("u_bow", "Amulet of Vigor")

                assert.are.equal(8, State.units["u_bow"].max_health, variant)
                assert.are.equal(8, m.current, variant .. ": current must come back down")
                assert.are.equal(8, m.displayed_max(), variant .. ": the displayed max must come back down")
            end
        end)

        it("does not fault the equip when the model's writes throw", function()
            -- _sync_max_health runs from equip/unequip, which are reached from
            -- decision callbacks; a throw there aborts a game action mid-flight
            -- and the engine numbers are already committed by this point.
            State.add_test_unit({
                unit_id = "u_bow",
                owner = "player1",
                guid = "standee_bow",
                health = 8,
                max_health = 8,
                stats = { acc = 3, pow = "3/1", rng = 8, spd = 6, def = 11, hp = 8 },
            })
            _G.getObjectFromGUID = function()
                return {
                    call = function()
                        error("stale userdata")
                    end,
                }
            end

            local ok = pcall(EffectRegistry.equip_attachment, "u_bow", "Amulet of Vigor")
            assert.is_true(ok, "a dead standee must not propagate out of equip_attachment")
            assert.are.equal(11, State.units["u_bow"].max_health)
        end)
    end)

    -- =========================================================
    -- A8 — granted-skill provenance survives the state round-trip
    --
    -- `unit.skills` IS serialized (State.serialize -> units).
    -- `EffectRegistry._effects` is NOT: it is a module-level table wiped by
    -- every VM reload. Before this, the only record that a skill had been
    -- GRANTED rather than printed on the card was the un-serialized effect
    -- entry's `source_type = "legacy"/"attachment"/"relic"`. So after a
    -- save/load, rehydrate_after_load -> register_unit_skills re-registered
    -- every grant under the NATIVE source_id ("<uid>:<name>", source_type
    -- "skill"): the provenance was gone, the granting source's own source_id
    -- no longer existed in _effects, and the skill could never be removed.
    --
    -- The fix is a serialization-surviving marker on the unit.skills entry
    -- (`granted_by = <source_id>`, `granted_type = <source_type>`) plus
    -- EffectRegistry.grant_skill / EffectRegistry.ungrant_skill.
    -- =========================================================

    describe("granted-skill provenance + ungrant_skill (A8)", function()
        ---First unit.skills entry matching a skill name.
        local function skill_entry(unit_id, skill_name)
            for _, s in ipairs(State.units[unit_id].skills) do
                if type(s) == "table" and s.name == skill_name then
                    return s
                end
            end
            return nil
        end

        ---How many unit.skills entries carry this skill name.
        local function count_entries(unit_id, skill_name)
            local n = 0
            for _, s in ipairs(State.units[unit_id].skills) do
                local sn = (type(s) == "table") and s.name or s
                if sn == skill_name then
                    n = n + 1
                end
            end
            return n
        end

        ---Simulate a genuine TTS save/load. The module-level tables (Events
        ---handlers, EffectRegistry._effects/_by_unit/_legacy_registered) do
        ---NOT survive a script reload; only State.serialize's output does.
        local function round_trip()
            local saved = State.serialize()
            State.init()
            Events.reset()
            EffectRegistry.reset()
            State.deserialize(saved)
            EffectRegistry.rehydrate_after_load()
        end

        -- THE spec that matters. Against the pre-fix code this is impossible:
        -- there is no marker to find and no ungrant_skill to call.
        it("un-grants a legacy-granted skill AFTER a serialize/deserialize round-trip", function()
            State.add_test_unit({
                unit_id = "rt_fallen",
                card_name = "Disgraced Kinship", -- real CARD_DB: basic, Legion, subtypes {Fallen}
                owner = "player1",
                skills = {},
            })
            EffectRegistry.register_legacy("player1", "Undying Will")
            assert.is_truthy(EffectRegistry.has_skill("rt_fallen", "Persist"))

            round_trip()

            -- The grant must still be identifiable AS a grant on the far side.
            local entry = skill_entry("rt_fallen", "Persist")
            assert.is_not_nil(entry)
            assert.are.equal("rt_fallen:legacy:Undying Will:Persist", entry.granted_by)

            assert.is_true(EffectRegistry.ungrant_skill("rt_fallen", "rt_fallen:legacy:Undying Will:Persist"))
            assert.is_false(EffectRegistry.has_skill("rt_fallen", "Persist"))
            assert.are.equal(0, count_entries("rt_fallen", "Persist"))
        end)

        it("stamps granted_by/granted_type on the grant at grant time", function()
            State.add_test_unit({
                unit_id = "mark1",
                card_name = "Disgraced Kinship",
                owner = "player1",
                skills = {},
            })
            EffectRegistry.register_legacy("player1", "Undying Will")
            local entry = skill_entry("mark1", "Persist")
            assert.is_not_nil(entry)
            assert.are.equal("mark1:legacy:Undying Will:Persist", entry.granted_by)
            assert.are.equal("legacy", entry.granted_type)
        end)

        it("never removes a NATIVE skill entry of the same name", function()
            State.add_test_unit({
                unit_id = "nat",
                owner = "player1",
                skills = { { name = "Persist", level = 1 } },
            })
            EffectRegistry.register_unit_skills("nat")
            assert.are.equal(1, EffectRegistry.has_skill("nat", "Persist"))

            -- A granting source_id must not touch the native entry...
            assert.is_false(EffectRegistry.ungrant_skill("nat", "nat:legacy:Undying Will:Persist"))
            assert.are.equal(1, EffectRegistry.has_skill("nat", "Persist"))
            assert.are.equal(1, count_entries("nat", "Persist"))

            -- ...and neither must the NATIVE source_id register_unit_skills
            -- used. An un-grant is only ever allowed to remove a grant.
            assert.is_false(EffectRegistry.ungrant_skill("nat", "nat:Persist"))
            assert.are.equal(1, EffectRegistry.has_skill("nat", "Persist"))
            assert.are.equal(1, count_entries("nat", "Persist"))
            assert.is_not_nil(EffectRegistry._effects["nat:Persist"])
        end)

        it("refcounts: two sources granting one skill are both tracked across a round-trip", function()
            State.add_test_unit({ unit_id = "rc", owner = "player1", skills = {} })
            assert.is_true(EffectRegistry.grant_skill("rc", {
                skill_name = "Flying",
                level = 1,
                source_id = "rc:att:Winged Sandals:Flying",
                source_type = "attachment",
            }))
            assert.is_true(EffectRegistry.grant_skill("rc", {
                skill_name = "Flying",
                level = 1,
                source_id = "rc:legacy:Skyborn:Flying",
                source_type = "legacy",
            }))
            assert.are.equal(2, count_entries("rc", "Flying"))

            round_trip()
            assert.are.equal(2, count_entries("rc", "Flying"))

            -- Dropping ONE source leaves the skill in play.
            assert.is_true(EffectRegistry.ungrant_skill("rc", "rc:att:Winged Sandals:Flying"))
            assert.is_truthy(EffectRegistry.has_skill("rc", "Flying"))
            assert.are.equal(1, count_entries("rc", "Flying"))

            -- Dropping the last source removes it.
            assert.is_true(EffectRegistry.ungrant_skill("rc", "rc:legacy:Skyborn:Flying"))
            assert.is_false(EffectRegistry.has_skill("rc", "Flying"))
            assert.are.equal(0, count_entries("rc", "Flying"))
        end)

        it("is idempotent per source: a live grant then a rehydrate does not stack", function()
            State.add_test_unit({
                unit_id = "rt2",
                card_name = "Disgraced Kinship",
                owner = "player1",
                skills = {},
            })
            State.players.player1.legacy_card = "Undying Will"
            EffectRegistry.register_legacy("player1", "Undying Will")
            assert.are.equal(1, count_entries("rt2", "Persist"))
            -- The legacy is still in play, so rehydrate re-runs register_legacy
            -- and grant_persist fires a second time on the same unit.
            round_trip()
            assert.are.equal(1, count_entries("rt2", "Persist"))
        end)

        it("Umberland Lantern's granted Flying/Phasing still unequip after a round-trip", function()
            State.add_test_unit({
                unit_id = "lantern",
                card_name = "Disgraced Kinship", -- basic rank → gets both Flying and Phasing
                owner = "player1",
                skills = {},
                attachments = {},
            })
            assert.is_true(EffectRegistry.equip_attachment("lantern", "Umberland Lantern"))
            assert.is_truthy(EffectRegistry.has_skill("lantern", "Flying"))
            assert.is_truthy(EffectRegistry.has_skill("lantern", "Phasing"))

            round_trip()

            assert.is_true(EffectRegistry.unequip_attachment("lantern", "Umberland Lantern"))
            assert.is_false(EffectRegistry.has_skill("lantern", "Flying"))
            assert.is_false(EffectRegistry.has_skill("lantern", "Phasing"))
            assert.are.equal(0, count_entries("lantern", "Flying"))
            assert.are.equal(0, count_entries("lantern", "Phasing"))
        end)

        it("unequip removes the ATTACHMENT's Defense entry, not a native one of the same name", function()
            -- Reinforced Plate grants Defense 2. The old removal walked
            -- unit.skills by NAME and dropped the FIRST match — the native
            -- entry — leaving the attachment's level-2 entry behind.
            State.add_test_unit({
                unit_id = "dual",
                owner = "player1",
                skills = { { name = "Defense", level = 1 } },
                attachments = {},
            })
            EffectRegistry.register_unit_skills("dual")
            assert.is_true(EffectRegistry.equip_attachment("dual", "Reinforced Plate"))
            assert.is_true(EffectRegistry.unequip_attachment("dual", "Reinforced Plate"))

            assert.are.equal(1, count_entries("dual", "Defense"))
            local e = skill_entry("dual", "Defense")
            assert.are.equal(1, e.level, "the surviving Defense entry must be the NATIVE level-1 one")
            assert.is_nil(e.granted_by)
            assert.are.equal(1, EffectRegistry.has_skill("dual", "Defense"))
        end)

        it("grant_skill rejects a missing unit, missing source_id or missing skill_name", function()
            State.add_test_unit({ unit_id = "g1", owner = "player1", skills = {} })
            assert.is_false(EffectRegistry.grant_skill("nobody", { skill_name = "Flying", source_id = "x" }))
            assert.is_false(EffectRegistry.grant_skill("g1", { skill_name = "Flying" }))
            assert.is_false(EffectRegistry.grant_skill("g1", { source_id = "x" }))
            assert.is_false(EffectRegistry.grant_skill("g1", nil))
        end)

        it("ungrant_skill is a safe no-op for an unknown unit or unknown source", function()
            State.add_test_unit({ unit_id = "g2", owner = "player1", skills = {} })
            assert.has_no.errors(function()
                assert.is_false(EffectRegistry.ungrant_skill("nobody", "whatever"))
                assert.is_false(EffectRegistry.ungrant_skill("g2", "g2:legacy:Nothing:Flying"))
                assert.is_false(EffectRegistry.ungrant_skill("g2", nil))
            end)
        end)
    end)

    -- =========================================================
    -- A8 review — the four cases the A8 block could not see
    --
    -- Every spec in the block above constructs a MARKED entry, so none of
    -- them can observe what happens to a grant written before the marker
    -- existed; and the refcount spec hand-writes two distinct source_ids
    -- rather than driving two real granting sources, so it cannot observe two
    -- sources that COMPUTE the same id. These four drive the real paths.
    -- =========================================================

    describe("A8 review — pre-marker saves, per-instance sources, reload-stable levels", function()
        ---How many unit.skills entries carry this skill name.
        local function count_entries(unit_id, skill_name)
            local n = 0
            for _, s in ipairs(State.units[unit_id].skills) do
                local sn = (type(s) == "table") and s.name or s
                if sn == skill_name then
                    n = n + 1
                end
            end
            return n
        end

        ---Simulate a genuine TTS save/load: only State.serialize's output
        ---survives; every module-level table is wiped.
        local function round_trip()
            local saved = State.serialize()
            State.init()
            Events.reset()
            EffectRegistry.reset()
            State.deserialize(saved)
            EffectRegistry.rehydrate_after_load()
        end

        -- ---- BLOCKER: unmarked (pre-marker) grants must still be removable ----

        it("unequip removes a PRE-MARKER (unmarked) grant — the shape an older onSave produced", function()
            -- Exactly what any build older than the provenance marker
            -- serialized: the attachment's skills merged into unit.skills with
            -- no granted_by, and the attachment name in unit.attachments.
            -- onLoad runs again on every Global re-push (main.lua:26), so this
            -- is the state of every attachment on the table when this build is
            -- pushed into a game already in progress.
            State.add_test_unit({
                unit_id = "old",
                owner = "player1",
                skills = { { name = "Defense", level = 2 } },
                attachments = { "Reinforced Plate" },
            })
            EffectRegistry.rehydrate_after_load()
            assert.are.equal(2, EffectRegistry.has_skill("old", "Defense"))

            assert.is_true(EffectRegistry.unequip_attachment("old", "Reinforced Plate"))
            assert.are.equal(0, count_entries("old", "Defense"))
            assert.is_false(EffectRegistry.has_skill("old", "Defense"))
            -- The native-id effect register_unit_skills built for the unmarked
            -- entry is stale now — its handlers must go with it, not linger
            -- until the next reload.
            assert.is_nil(EffectRegistry._effects["old:Defense"])

            -- ...and unit.skills must not resurrect it on the next load.
            round_trip()
            assert.are.equal(0, count_entries("old", "Defense"))
            assert.is_false(EffectRegistry.has_skill("old", "Defense"))
        end)

        it("the unmarked fallback never eats a skill PRINTED on the unit's own card", function()
            -- Spellbound Gargoyle prints Flying 1 (basic rank). Umberland
            -- Lantern's own "skill already present" guard therefore SKIPS the
            -- Flying grant and only grants Phasing — so on a pre-marker save
            -- the single unmarked Flying entry is the printed one and is not
            -- the Lantern's to take.
            State.add_test_unit({
                unit_id = "garg",
                card_name = "Spellbound Gargoyle",
                owner = "player1",
                skills = {
                    { name = "Flying", level = 1 },
                    { name = "Nimble", level = 1 },
                    { name = "Phasing", level = 1 },
                },
                attachments = { "Umberland Lantern" },
            })
            EffectRegistry.rehydrate_after_load()

            assert.is_true(EffectRegistry.unequip_attachment("garg", "Umberland Lantern"))
            assert.are.equal(0, count_entries("garg", "Phasing"), "the Lantern's unmarked Phasing must go")
            assert.are.equal(1, count_entries("garg", "Flying"), "the PRINTED Flying must survive")
            assert.are.equal(1, EffectRegistry.has_skill("garg", "Flying"))
        end)

        -- ---- Two copies of one item card are two granting sources ----

        it("two copies of one item card are two independent granting sources", function()
            -- Man-at-Arms grants a second item slot, so a unit really can carry
            -- two Reinforced Plates. Both copies used to compute the SAME
            -- source_id, so grant_skill's (name, source_id) dedupe swallowed
            -- the second copy and unequipping either one stripped Defense while
            -- the other was still equipped.
            State.add_test_unit({
                unit_id = "maa",
                owner = "player1",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = {},
            })
            EffectRegistry.register_unit_skills("maa")
            assert.is_true(EffectRegistry.equip_attachment("maa", "Reinforced Plate"))
            assert.is_true(EffectRegistry.equip_attachment("maa", "Reinforced Plate"))
            assert.are.equal(2, count_entries("maa", "Defense"))

            -- The per-instance ids must survive the round-trip too.
            round_trip()
            assert.are.equal(2, count_entries("maa", "Defense"))

            -- Dropping ONE copy leaves the other copy's Defense in play.
            assert.is_true(EffectRegistry.unequip_attachment("maa", "Reinforced Plate"))
            assert.are.equal(1, #State.units["maa"].attachments)
            assert.are.equal(1, count_entries("maa", "Defense"))
            assert.are.equal(2, EffectRegistry.has_skill("maa", "Defense"))

            -- Dropping the last copy removes it.
            assert.is_true(EffectRegistry.unequip_attachment("maa", "Reinforced Plate"))
            assert.are.equal(0, count_entries("maa", "Defense"))
            assert.is_false(EffectRegistry.has_skill("maa", "Defense"))
        end)

        -- ---- Fevered Surge: level must not climb on every reload ----

        it("Fevered Surge does not inflate its OWN grant's level on every reload", function()
            -- _legacy_registered is module-level and wiped by a reload, so
            -- rehydrate_after_load re-runs the retroactive loop against a unit
            -- that still carries last session's Spell Strike. has_skill is
            -- truthy, so the UPGRADE branch fires instead of grant_skill.
            State.add_test_unit({
                unit_id = "fs",
                card_name = "Disgraced Kinship",
                owner = "player1",
                skills = {},
            })
            State.players.player1.legacy_card = "Fevered Surge"
            EffectRegistry.register_legacy("player1", "Fevered Surge")
            assert.are.equal(1, EffectRegistry.has_skill("fs", "Spell Strike"))

            round_trip()
            assert.are.equal(1, EffectRegistry.has_skill("fs", "Spell Strike"))
            round_trip()
            round_trip()
            assert.are.equal(1, EffectRegistry.has_skill("fs", "Spell Strike"))
            assert.are.equal(1, count_entries("fs", "Spell Strike"))
        end)

        it("Fevered Surge upgrades a NATIVE Spell Strike once, not once per reload", function()
            -- The upgrade branch mutates an entry it did not create, so a
            -- granted_by check alone cannot see it — the bump needs its own
            -- serialized marker.
            State.add_test_unit({
                unit_id = "fsn",
                card_name = "Disgraced Kinship",
                owner = "player1",
                skills = { { name = "Spell Strike", level = 1 } },
            })
            State.players.player1.legacy_card = "Fevered Surge"
            EffectRegistry.register_unit_skills("fsn")
            EffectRegistry.register_legacy("player1", "Fevered Surge")
            assert.are.equal(2, EffectRegistry.has_skill("fsn", "Spell Strike"))

            round_trip()
            round_trip()
            assert.are.equal(2, EffectRegistry.has_skill("fsn", "Spell Strike"))
            assert.are.equal(1, count_entries("fsn", "Spell Strike"))
        end)

        -- ---- The marker must carry `condition` and cover EQUIP_EXTRAS ----

        it("Helm of Wrath's Resistance is still CONDITIONAL after a reload", function()
            -- register() whitelists `condition`, but the unit.skills entry did
            -- not carry it — so after a reload the bearer got UNCONDITIONAL
            -- damage reduction. Asserted through damage, not through the
            -- field, because the field being present is not the promise.
            State.add_test_unit({
                unit_id = "helm",
                owner = "player1",
                skills = {},
                attachments = {},
                health = 10,
                max_health = 10,
            })
            assert.is_true(EffectRegistry.equip_attachment("helm", "Helm of Wrath"))
            round_trip()

            local eff = EffectRegistry._effects["helm:att:Helm of Wrath:Resistance"]
            assert.is_not_nil(eff)
            assert.are.equal("own_half_hp", eff.condition)

            -- 10/10 is above half: no reduction (an unconditional Resistance 2
            -- would leave 9 here, and 8 on the next line).
            Combat.apply_damage("helm", 3)
            assert.are.equal(7, State.units["helm"].health)
            Combat.apply_damage("helm", 3)
            assert.are.equal(4, State.units["helm"].health)
            -- 4/10 is at or below half: reduction applies, 3 - 2 = 1.
            Combat.apply_damage("helm", 3)
            assert.are.equal(3, State.units["helm"].health)
        end)

        it("Guardian's Aegis's ally aura survives a reload and dies on unequip", function()
            -- The EQUIP_EXTRAS aura was registered with no unit.skills entry,
            -- so nothing about it was serialized and the aura silently died on
            -- the next load.
            State.add_test_unit({
                unit_id = "aeg",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = {},
                attachments = {},
            })
            State.add_test_unit({
                unit_id = "pal",
                owner = "player1",
                position = { 0.5, 1, 0 },
                health = 10,
                max_health = 10,
            })
            assert.is_true(EffectRegistry.equip_attachment("aeg", "Guardian's Aegis"))
            round_trip()

            assert.is_truthy(EffectRegistry.has_skill("aeg", "_GuardiansAegis_ResistAura"))
            Combat.apply_damage("pal", 5)
            assert.are.equal(6, State.units["pal"].health) -- 10 - (5 - 1)

            -- ...and unequip still takes it away.
            assert.is_true(EffectRegistry.unequip_attachment("aeg", "Guardian's Aegis"))
            assert.is_false(EffectRegistry.has_skill("aeg", "_GuardiansAegis_ResistAura"))
            Combat.apply_damage("pal", 5)
            assert.are.equal(1, State.units["pal"].health) -- full 5, no aura
        end)
    end)
end)
