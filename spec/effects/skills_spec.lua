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
require("effects.skills")
require("terrain")
require("bridge")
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

describe("Passive skill checks", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
    end)

    -- =========================================================
    -- Nimble
    -- =========================================================

    describe("Nimble", function()
        it("prevents retaliation on move", function()
            State.add_test_unit({
                unit_id = "nimble_unit",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Nimble", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            Engagement.update()

            local retaliators = Engagement.get_retaliators("nimble_unit", "move")
            assert.are.equal(0, #retaliators)
        end)

        it("still provokes retaliation on ranged attack", function()
            State.add_test_unit({
                unit_id = "nimble_unit",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Nimble", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            Engagement.update()

            local retaliators = Engagement.get_retaliators("nimble_unit", "ranged_attack")
            assert.are.equal(1, #retaliators)
        end)

        -- S139 (owner, 2026-11-16): "It doesnt take free hit, charge first
        -- part is still movement" -- overrides R-S52-3. Card: "This unit can
        -- move without provoking retaliation."
        it("does not provoke retaliation on charge (the charge's first part is movement)", function()
            State.add_test_unit({
                unit_id = "nimble_unit",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Nimble", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            Engagement.update()

            local retaliators = Engagement.get_retaliators("nimble_unit", "charge")
            assert.are.equal(0, #retaliators)
            assert.are.equal(1, #Engagement.get_retaliators("nimble_unit", "skill"), "a provoking skill still provokes")
        end)
    end)

    -- =========================================================
    -- Boots of Celerity
    -- =========================================================

    describe("Boots of Celerity", function()
        it("prevents retaliation on any action", function()
            State.add_test_unit({
                unit_id = "boots_unit",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = {},
                attachments = { "Boots of Celerity" },
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            Engagement.update()

            assert.are.equal(0, #Engagement.get_retaliators("boots_unit", "move"))
            assert.are.equal(0, #Engagement.get_retaliators("boots_unit", "ranged_attack"))
            assert.are.equal(0, #Engagement.get_retaliators("boots_unit", "charge"))
        end)
    end)

    -- =========================================================
    -- Ranged Only
    -- =========================================================

    describe("Ranged Only", function()
        it("blocks melee attacks", function()
            State.add_test_unit({
                unit_id = "ranged_only",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Ranged Only", level = 1 } },
                stats = { acc = 0, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })

            local result = Combat.validate_melee_attack("ranged_only", "target")
            assert.is_false(result.valid)
            assert.are.equal("unit can only perform ranged attacks", result.reason)
        end)

        it("does not block ranged attacks", function()
            State.add_test_unit({
                unit_id = "ranged_only",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Ranged Only", level = 1 } },
                stats = { acc = 0, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 5, 1, 0 },
            })

            local result = Combat.validate_ranged_attack("ranged_only", "target")
            assert.is_true(result.valid)
        end)
    end)

    -- =========================================================
    -- Reload
    -- =========================================================

    describe("Reload", function()
        it("allows first ranged attack", function()
            State.add_test_unit({
                unit_id = "reloader",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reload", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 5 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 5, 1, 0 },
            })
            Actions.begin_activation("reloader")
            Combat._die_override = 15

            local done = false
            Actions.perform_attack("reloader", "target", "ranged", function(result)
                assert.is_true(result.valid)
                done = true
            end)
            assert.is_true(done)
        end)

        it("blocks second ranged attack in same activation", function()
            State.add_test_unit({
                unit_id = "reloader",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reload", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 20, hp = 20 },
            })
            Actions.begin_activation("reloader")
            Combat._die_override = 10

            -- First ranged attack
            local first_done = false
            Actions.perform_attack("reloader", "target", "ranged", function(result)
                assert.is_true(result.valid)
                first_done = true
            end)
            assert.is_true(first_done)

            -- Second ranged attack should be blocked
            Combat._die_override = 10
            local second_done = false
            Actions.perform_attack("reloader", "target", "ranged", function(result)
                assert.is_false(result.valid)
                assert.are.equal("Reload: only one ranged attack per activation", result.reason)
                second_done = true
            end)
            assert.is_true(second_done)
        end)

        it("counter resets on new activation", function()
            State.add_test_unit({
                unit_id = "reloader",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reload", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            -- First activation: set ranged_attacks
            Actions.begin_activation("reloader")
            assert.are.equal(0, State.current_activation.ranged_attacks)
            State.current_activation.ranged_attacks = 1
            Actions.end_activation()

            -- Second activation: counter should be fresh
            State.units["reloader"].exhausted = false
            State.activation_order.last_player = nil
            State.activation_order.player1_done = false
            Actions.begin_activation("reloader")
            assert.are.equal(0, State.current_activation.ranged_attacks)
        end)

        it("does not limit melee attacks", function()
            State.add_test_unit({
                unit_id = "reloader",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reload", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 10, spd = 4, def = 12, hp = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 20, hp = 20 },
            })
            Actions.begin_activation("reloader")
            Combat._die_override = 10

            -- First ranged attack
            Actions.perform_attack("reloader", "target", "ranged", function() end)

            -- Melee attack should still work (Reload only limits ranged)
            Combat._die_override = 10
            local melee_done = false
            Actions.perform_attack("reloader", "target", "melee", function(result)
                assert.is_true(result.valid)
                melee_done = true
            end)
            assert.is_true(melee_done)
        end)
    end)

    -- =========================================================
    -- Clumsy (via equip_attachment)
    -- =========================================================

    describe("Clumsy", function()
        it("blocks attachment equip", function()
            State.add_test_unit({
                unit_id = "clumsy_unit",
                skills = { { name = "Clumsy", level = 1 } },
                attachments = {},
            })
            local ok, reason = EffectRegistry.equip_attachment("clumsy_unit", "Feral Gauntlets")
            assert.is_false(ok)
            assert.are.equal("unit cannot equip attachments", reason)
        end)
    end)

    -- =========================================================
    -- Man-at-Arms (via equip_attachment)
    -- =========================================================

    describe("Man-at-Arms", function()
        it("allows two item slots", function()
            State.add_test_unit({
                unit_id = "soldier",
                skills = { { name = "Man-at-Arms", level = 1 } },
                attachments = {},
            })
            local ok1 = EffectRegistry.equip_attachment("soldier", "Feral Gauntlets")
            assert.is_true(ok1)
            local ok2 = EffectRegistry.equip_attachment("soldier", "Reinforced Plate")
            assert.is_true(ok2)
            assert.are.equal(2, #State.units["soldier"].attachments)
        end)
    end)

    -- =========================================================
    -- Rally (reinforce while engaged)
    -- =========================================================

    describe("Rally", function()
        it("allows reinforcement near engaged unit with Rally", function()
            State.add_test_unit({
                unit_id = "rally_unit",
                owner = "player1",
                position = { 5, 1, 5 },
                deployed_this_round = false,
                skills = { { name = "Rally", level = 1 } },
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 5.5, 1, 5 },
            })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("rally_unit"))

            -- S58 (CA-21): rim-to-rim -- 2.2" centre is rim 0.7.
            local result = Movement.validate_reinforcement({ 5, 1, 7.2 }, "player1")
            assert.is_true(result.valid)
        end)

        it("still rejects without Rally when engaged", function()
            State.add_test_unit({
                unit_id = "normal_unit",
                owner = "player1",
                position = { 5, 1, 5 },
                deployed_this_round = false,
                skills = {},
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 5.5, 1, 5 },
            })
            Engagement.update()

            local result = Movement.validate_reinforcement({ 5, 1, 5.5 }, "player1")
            assert.is_false(result.valid)
        end)
    end)

    -- =========================================================
    -- Pinpoint (LoS through units)
    -- =========================================================

    describe("Pinpoint", function()
        it("ignores unit blockers for LoS", function()
            -- has_los with ignore_units option
            local result = Movement.has_los({ 0, 1, 0 }, { 10, 1, 0 }, {}, { ignore_units = true })
            -- Default Physics.cast returns {} (no hits), so always clear
            assert.is_true(result.clear)
        end)

        it("without ignore_units, unit blockers block LoS", function()
            -- This test uses the normal has_los path
            local result = Movement.has_los({ 0, 1, 0 }, { 10, 1, 0 }, {})
            assert.is_true(result.clear) -- no hits from mock, so clear
        end)
    end)

    -- =========================================================
    -- Flying (via EffectRegistry)
    -- =========================================================

    describe("Flying via EffectRegistry", function()
        it("has_skill fallback detects Flying from unit skills", function()
            State.add_test_unit({
                unit_id = "flyer",
                skills = { { name = "Flying", level = 1 } },
            })
            assert.are.equal(1, EffectRegistry.has_skill("flyer", "Flying"))
        end)
    end)

    -- =========================================================
    -- Reach (via EffectRegistry)
    -- =========================================================

    describe("Reach via EffectRegistry", function()
        it("allows melee at 2.5 inches with Reach", function()
            State.add_test_unit({
                unit_id = "reacher",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reach", level = 3 } },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 2.5, 1, 0 },
            })
            local result = Combat.validate_melee_attack("reacher", "target")
            assert.is_true(result.valid)
        end)
    end)
end)

-- =========================================================
-- Phase 2E-1: AP-Cost Skills, Passives, Attachments, Relics
-- =========================================================

describe("Phase 2E-1", function()
    -- Helper: create a unit, register skills, return unit_id
    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function allow_activation(player_key)
        State.activation_order = {
            last_player = (player_key == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
    end

    local function activate(unit_id)
        local unit = State.units[unit_id]
        allow_activation(unit.owner)
        Actions.begin_activation(unit_id)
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
    end)

    -- =========================================================
    -- APSkills framework
    -- =========================================================

    describe("APSkills framework", function()
        it("rejects if unit not activated", function()
            make_unit({ unit_id = "u1", skills = { { name = "Heal", level = 2 } } })
            assert.is_false(APSkills.can_use_skill("u1", "Heal").valid)
        end)

        it("rejects if unit lacks skill", function()
            local uid = make_unit({ unit_id = "u1" })
            activate(uid)
            assert.is_false(APSkills.can_use_skill(uid, "Heal").valid)
        end)

        it("rejects if insufficient AP", function()
            local uid = make_unit({ unit_id = "u1", skills = { { name = "Heal", level = 2 } } })
            activate(uid)
            State.current_activation.ap = 0
            assert.is_false(APSkills.can_use_skill(uid, "Heal").valid)
        end)

        it("returns valid with level", function()
            local uid = make_unit({ unit_id = "u1", skills = { { name = "Heal", level = 3 } } })
            activate(uid)
            assert.is_true(APSkills.can_use_skill(uid, "Heal").valid)
            assert.are.equal(3, APSkills.can_use_skill(uid, "Heal").level)
        end)

        it("use_skill spends AP and fires event", function()
            local uid = make_unit({ unit_id = "u1", skills = { { name = "Spell Focus", level = 1 } } })
            activate(uid)
            local fired = false
            Events.on("on_skill_used", function(data)
                fired = true
                assert.are.equal("Spell Focus", data.skill_name)
            end, { source_id = "test" })

            APSkills.use_skill(uid, "Spell Focus", {}, function() end)
            assert.is_true(fired)
            assert.are.equal(Config.AP_PER_ACTIVATION - 1, State.current_activation.ap)
        end)

        it("get_available_skills lists usable skills", function()
            local uid = make_unit({
                unit_id = "u1",
                skills = { { name = "Heal", level = 2 }, { name = "Pray", level = 3 } },
            })
            activate(uid)
            local avail = APSkills.get_available_skills(uid)
            assert.are.equal(2, #avail)
        end)
    end)

    -- =========================================================
    -- Heal
    -- =========================================================

    describe("Heal", function()
        it("recovers health equal to skill level", function()
            local healer = make_unit({
                unit_id = "healer",
                skills = { { name = "Heal", level = 3 } },
                stats = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 3, hp = 5 },
            })
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = 10,
                health = 5,
                position = { 2, 1, 0 },
            })
            activate(healer)
            local result
            APSkills.use_skill(healer, "Heal", { ally }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(8, State.units[ally].health)
        end)

        it("once-per-ally prevents healing same ally twice", function()
            local healer = make_unit({
                unit_id = "healer",
                skills = { { name = "Heal", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 3, hp = 5 },
            })
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = 10,
                health = 3,
                position = { 2, 1, 0 },
            })
            activate(healer)
            APSkills.use_skill(healer, "Heal", { ally }, function() end)
            assert.is_false(APSkills.is_valid_target(healer, "Heal", ally))
        end)

        it("allows healing different allies", function()
            local healer = make_unit({
                unit_id = "healer",
                skills = { { name = "Heal", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 3, hp = 5 },
            })
            make_unit({ unit_id = "a1", owner = "player1", max_health = 10, health = 3, position = { 2, 1, 0 } })
            make_unit({ unit_id = "a2", owner = "player1", max_health = 10, health = 4, position = { 3, 1, 0 } })
            activate(healer)
            APSkills.use_skill(healer, "Heal", { "a1" }, function() end)
            APSkills.use_skill(healer, "Heal", { "a2" }, function() end)
            assert.are.equal(5, State.units["a1"].health)
            assert.are.equal(6, State.units["a2"].health)
        end)

        it("rejects enemy targets", function()
            local healer = make_unit({
                unit_id = "healer",
                skills = { { name = "Heal", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 8, spd = 4, def = 3, hp = 5 },
            })
            make_unit({ unit_id = "enemy", owner = "player2", position = { 2, 1, 0 } })
            activate(healer)
            assert.is_false(APSkills.is_valid_target(healer, "Heal", "enemy"))
        end)

        it("rejects out-of-range targets", function()
            local healer = make_unit({
                unit_id = "healer",
                skills = { { name = "Heal", level = 2 } },
                stats = { acc = 0, pow = "2/1", rng = 6, spd = 4, def = 3, hp = 5 },
            })
            make_unit({ unit_id = "ally", owner = "player1", position = { Movement.to_tts(8), 1, 0 } })
            activate(healer)
            assert.is_false(APSkills.is_valid_target(healer, "Heal", "ally"))
        end)
    end)

    -- =========================================================
    -- Battle Cry
    -- =========================================================

    describe("Battle Cry", function()
        it("records an attack-or-move choice grant (player picks at drain time)", function()
            CARD_DB["Commander"] = { rank = "elite", card_type = "unit", echo_cost = 3 }
            CARD_DB["Soldier"] = { rank = "basic", card_type = "unit", echo_cost = 2 }
            local cmd = make_unit({
                unit_id = "cmd",
                skills = { { name = "Battle Cry", level = 1 } },
                card_name = "Commander",
            })
            make_unit({ unit_id = "soldier", owner = "player1", card_name = "Soldier", position = { 2, 1, 0 } })
            activate(cmd)

            -- The seat UI only supplies the ally; Battle Cry's "attack OR move"
            -- is the granting player's choice, resolved when the grant drains.
            APSkills.use_skill(cmd, "Battle Cry", { "soldier" }, function() end)
            assert.is_not_nil(Spells.has_granted_action("soldier", "attack_or_move"))
            assert.is_nil(Spells.has_granted_action("soldier", "attack"))
        end)

        it("rejects target of higher rank", function()
            -- 🔴 S35 F10: the fixture used to be `rank = "champion"`, a rank NO
            -- CARD IN CARD_DB CARRIES (measured: basic 58 / elite 71 / unique
            -- 44 / legendary 24). It passed only because the gate's own stale
            -- table happened to know that invented word. Both now read
            -- Config.RANK_ORDER, so the fixture has to speak the real
            -- vocabulary -- and `unique` is exactly the rank the old table
            -- dropped through its `or 0` tail.
            CARD_DB["BasicUnit"] = { rank = "basic", card_type = "unit", echo_cost = 2 }
            CARD_DB["UniqueUnit"] = { rank = "unique", card_type = "unit", echo_cost = 5 }
            local cmd = make_unit({
                unit_id = "cmd",
                skills = { { name = "Battle Cry", level = 1 } },
                card_name = "BasicUnit",
            })
            make_unit({ unit_id = "champ", owner = "player1", card_name = "UniqueUnit", position = { 2, 1, 0 } })
            activate(cmd)
            assert.is_false(APSkills.is_valid_target(cmd, "Battle Cry", "champ"))
        end)

        it("once-per-ally prevents targeting same ally twice", function()
            CARD_DB["Commander"] = { rank = "elite", card_type = "unit", echo_cost = 3 }
            CARD_DB["Soldier"] = { rank = "basic", card_type = "unit", echo_cost = 2 }
            local cmd = make_unit({
                unit_id = "cmd",
                skills = { { name = "Battle Cry", level = 1 } },
                card_name = "Commander",
            })
            make_unit({ unit_id = "soldier", owner = "player1", card_name = "Soldier", position = { 2, 1, 0 } })
            activate(cmd)
            APSkills.use_skill(cmd, "Battle Cry", { "soldier", "attack" }, function() end)
            assert.is_false(APSkills.is_valid_target(cmd, "Battle Cry", "soldier"))
        end)
    end)

    -- =========================================================
    -- Curse
    -- =========================================================

    describe("Curse", function()
        it("drains echo per nearby enemy", function()
            local caster = make_unit({ unit_id = "caster", skills = { { name = "Curse", level = 3 } } })
            -- S52 CA-25: e1 sits 1.1" rim-to-rim, NOT engaged -- Curse provokes
            -- the engagement free hit now, which this example is not about.
            make_unit({ unit_id = "e1", owner = "player2", position = { 2.6, 1, 0 } })
            make_unit({ unit_id = "e2", owner = "player2", position = { 3, 1, 0 } })
            State.players.player2.echo = 5
            activate(caster)

            APSkills.use_skill(caster, "Curse", {}, function() end)
            assert.are.equal(3, State.players.player2.echo)
        end)

        it("respects cap per activation", function()
            local caster = make_unit({ unit_id = "caster", skills = { { name = "Curse", level = 2 } } })
            -- S52 CA-25: not engaged (see "drains echo per nearby enemy").
            make_unit({ unit_id = "e1", owner = "player2", position = { 2.6, 1, 0 } })
            make_unit({ unit_id = "e2", owner = "player2", position = { 3, 1, 0 } })
            make_unit({ unit_id = "e3", owner = "player2", position = { 4, 1, 0 } })
            State.players.player2.echo = 10
            activate(caster)

            APSkills.use_skill(caster, "Curse", {}, function() end)
            assert.are.equal(8, State.players.player2.echo) -- cap 2

            assert.is_false(APSkills.can_use_skill(caster, "Curse").valid)
        end)
    end)

    -- =========================================================
    -- Pray
    -- =========================================================

    describe("Pray", function()
        it("gains echo per nearby ally", function()
            local caster = make_unit({ unit_id = "caster", skills = { { name = "Pray", level = 4 } } })
            make_unit({ unit_id = "a1", owner = "player1", position = { 2, 1, 0 } })
            make_unit({ unit_id = "a2", owner = "player1", position = { 3, 1, 0 } })
            State.players.player1.echo = 3
            activate(caster)

            APSkills.use_skill(caster, "Pray", {}, function() end)
            assert.are.equal(5, State.players.player1.echo)
        end)

        it("does not count self", function()
            local caster = make_unit({ unit_id = "caster", skills = { { name = "Pray", level = 4 } } })
            State.players.player1.echo = 3
            activate(caster)

            APSkills.use_skill(caster, "Pray", {}, function() end)
            assert.are.equal(3, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Spell Focus
    -- =========================================================

    describe("Spell Focus", function()
        it("sets flag and reduces next spell cost by 1", function()
            local uid = make_unit({ unit_id = "u1", skills = { { name = "Spell Focus", level = 1 } } })
            activate(uid)
            APSkills.use_skill(uid, "Spell Focus", {}, function() end)
            assert.is_true(State.current_activation.spell_focus_active)

            local cost = Spells.get_echo_cost("player1", "Healing Light")
            assert.are.equal(1, cost) -- 2 - 1
        end)

        it("flag consumed after playing a spell", function()
            local uid = make_unit({ unit_id = "u1", skills = { { name = "Spell Focus", level = 1 } } })
            activate(uid)
            State.current_activation.spell_focus_active = true
            State.players.player1.echo = 5
            table.insert(State.players.player1.hand, "Healing Light")
            make_unit({ unit_id = "ally", owner = "player1", max_health = 10, health = 5, position = { 2, 1, 0 } })

            Spells.play_spell("player1", "Healing Light", { "ally" })
            assert.is_false(State.current_activation.spell_focus_active)
        end)
    end)

    -- =========================================================
    -- Wild Strike
    -- =========================================================

    describe("Wild Strike", function()
        it("performs melee attack with -2 ACC and +2 damage on hit", function()
            Combat._die_override = 15
            local uid = make_unit({
                unit_id = "striker",
                skills = { { name = "Wild Strike", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            local enemy = make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Wild Strike", { enemy }, function(r)
                result = r
            end)
            -- ACC 5-2=3, roll 15+3=18 vs DEF 10 => hit, pow_hit=3 + bonus=2 = 5
            assert.is_true(result.valid)
            assert.are.equal(15, State.units[enemy].health)
        end)

        it("no bonus damage on graze", function()
            Combat._die_override = 2
            local uid = make_unit({
                unit_id = "striker",
                skills = { { name = "Wild Strike", level = 1 } },
                stats = { acc = 0, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            local enemy = make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 15, hp = 20 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Wild Strike", { enemy }, function() end)
            assert.are.equal(18, State.units[enemy].health) -- 20 - 2
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: this die roll is reachable from inside an advance-
        -- on-failure drain (Last Wail's parting-shot skill) via
        -- APSkills.use_skill_from_grant, which shares this same resolver.
        -- Before this fix, no roll happened, so nothing refunded and the
        -- caller's callback never fired -- exactly the G1 hole the
        -- granted-attack die roll was fixed for in fix round 1
        -- (actions.lua:1343-1361).
        it(
            "refuses gracefully when the die_roll prompt cannot be rendered (on_refused): "
                .. "refunds AP, cleans up the ACC modifier, and calls back instead of stranding the caller",
            function()
                local uid = make_unit({
                    unit_id = "striker",
                    skills = { { name = "Wild Strike", level = 1 } },
                    stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
                })
                local enemy = make_unit({
                    unit_id = "enemy",
                    owner = "player2",
                    max_health = 20,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                activate(uid)
                local ap_before = State.current_activation.ap

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Wild Strike", { enemy }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid)
                assert.are.equal(ap_before, State.current_activation.ap, "AP cost was refunded")
                assert.are.equal(20, State.units[enemy].health, "no roll happened, so no damage was ever applied")
                assert.are.equal(
                    5,
                    Combat.effective_stat(uid, "acc"),
                    "the -2 ACC modifier registered before the roll must not leak past a refused prompt"
                )

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Granted action execution
    -- =========================================================

    describe("granted actions", function()
        it("execute_granted_attack performs attack without AP cost", function()
            Combat._die_override = 18
            make_unit({
                unit_id = "ally",
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            local cmd = make_unit({ unit_id = "cmd" })
            activate(cmd)
            table.insert(State.current_activation.granted_actions, {
                unit_id = "ally",
                action = "attack",
            })

            local result
            Actions.execute_granted_attack("ally", "enemy", "melee", function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(16, State.units["enemy"].health) -- ACC5, roll18+5=23>10 hit, 4 dmg
        end)

        it("fires on_attack_resolved with granted flag", function()
            Combat._die_override = 15
            make_unit({ unit_id = "ally", stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 } })
            make_unit({ unit_id = "enemy", owner = "player2", max_health = 20, position = { 0.5, 1, 0 } })
            local cmd = make_unit({ unit_id = "cmd" })
            activate(cmd)
            table.insert(State.current_activation.granted_actions, { unit_id = "ally", action = "attack" })

            local event_data
            Events.on("on_attack_resolved", function(data)
                event_data = data
            end, { source_id = "test" })

            Actions.execute_granted_attack("ally", "enemy", "melee", function() end)
            assert.is_true(event_data.granted)
        end)

        it("fails without a grant", function()
            make_unit({ unit_id = "ally" })
            make_unit({ unit_id = "enemy", owner = "player2", position = { 0.5, 1, 0 } })
            local cmd = make_unit({ unit_id = "cmd" })
            activate(cmd)

            local result
            Actions.execute_granted_attack("ally", "enemy", "melee", function(r)
                result = r
            end)
            assert.is_false(result.valid)
        end)

        it("_resolve_free_attack performs a 0-AP attack with no grant or current_activation", function()
            -- The shared free-attack core (extracted from execute_granted_attack)
            -- must stand alone: no granted-action grant, no current_activation
            -- (it is also driven by Cleave-on-retaliation for a non-active unit).
            Combat._die_override = 18
            make_unit({
                unit_id = "lone",
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            assert.is_nil(State.current_activation)

            local event_data
            Events.on("on_attack_resolved", function(data)
                event_data = data
            end, { source_id = "test_free_attack" })

            local result
            Actions._resolve_free_attack("lone", "enemy", "melee", { source = "cleave_retaliation" }, function(r)
                result = r
            end)

            assert.is_true(result.valid)
            assert.are.equal(16, State.units["enemy"].health) -- ACC5, roll18+5=23>10 hit, 4 dmg
            assert.is_truthy(event_data)
            assert.is_true(event_data.granted)
            Events.off("test_free_attack")
        end)

        it("execute_granted_move moves unit", function()
            make_unit({
                unit_id = "ally",
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 6, def = 3, hp = 5 },
            })
            -- cmd off the ally's straight-line path so the new §6.2 rim-swept
            -- unit-pass-through check doesn't reject the move.
            local cmd = make_unit({ unit_id = "cmd", position = { 0, 1, 5 } })
            activate(cmd)
            table.insert(State.current_activation.granted_actions, {
                unit_id = "ally",
                action = "move",
                no_retaliation = true,
            })

            local result
            Actions.execute_granted_move("ally", { 2, 1, 0 }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(2, State.units["ally"].position[1])
        end)
    end)

    -- =========================================================
    -- Granted-AP skill use (Adrenaline / Unstoppable Rush) — Phase 2H-53
    -- =========================================================
    describe("use_skill_from_grant", function()
        it("fires on_skill_used and does not touch current_activation.ap", function()
            local healer = make_unit({
                unit_id = "healer",
                owner = "player1",
                skills = { { name = "Heal", level = 2 } },
            })
            local ally = make_unit({ unit_id = "wounded", owner = "player1", position = { 0, 1, 2 } })
            State.units[ally].health = 1
            -- An unrelated active unit holds the turn; its AP must stay intact.
            local cmd = make_unit({ unit_id = "cmd", owner = "player1", position = { 0, 1, 6 } })
            activate(cmd)
            local ap_before = State.current_activation.ap

            local fired
            Events.on("on_skill_used", function(data)
                fired = data.skill_name
            end, { source_id = "test" })

            local entry = { unit_id = "healer", action = "ap_action", ap_budget = 0, consumed = true }
            APSkills.use_skill_from_grant(healer, "Heal", { ally }, entry, function() end)

            assert.are.equal("Heal", fired)
            assert.are.equal(ap_before, State.current_activation.ap)
        end)

        it("refunds the AP cost to entry.ap_budget and clears consumed on valid=false", function()
            State.players.player1.discard = { "RankyElite" }
            _G.CARD_DB["RankyElite"] = { card_type = "attachment", rank = "elite" }
            _G.CARD_DB["BasicTarget"] = { card_type = "unit", rank = "basic" }

            -- S164 (amended): Reforge reads the CASTER's rank (the card, and the July 2026 FAQ: "The unit using
            -- this ability"); the rejection comes from a basic reforger, whatever the target's rank
            local reforger = make_unit({
                unit_id = "reforger",
                owner = "player1",
                position = { 0, 1, 0 },
                card_name = "BasicTarget",
                skills = { { name = "Reforge", level = 1 } },
            })
            local target = make_unit({
                unit_id = "rtarget",
                owner = "player1",
                position = { 0, 1, 2 },
                card_name = "BasicTarget",
            })
            -- Simulate the caller having already debited the 2-AP Reforge from a
            -- budget of 2 (so budget=0, consumed=true after debit).
            local entry = { unit_id = "reforger", action = "ap_action", ap_budget = 0, consumed = true }

            local result
            APSkills.use_skill_from_grant(reforger, "Reforge", { "RankyElite", target }, entry, function(r)
                result = r
            end)

            assert.is_false(result.valid)
            assert.are.equal(2, entry.ap_budget) -- refunded
            assert.is_false(entry.consumed)
        end)

        it("does NOT refund on cancelled=true and runs the retaliation chain before the resolver", function()
            local healer = make_unit({
                unit_id = "h2",
                owner = "player1",
                skills = { { name = "Heal", level = 2 } },
            })
            local ally = make_unit({ unit_id = "w2", owner = "player1", position = { 0, 1, 2 } })
            State.units[ally].health = 1

            local saved_eng = Engagement.check_retaliation
            local saved_resolve = Combat.resolve_retaliation
            local ret_ran = false
            Engagement.check_retaliation = function()
                return { retaliators = { "foe" } }
            end
            -- Retaliation kills the healer before the resolver runs → cancelled.
            Combat.resolve_retaliation = function(_r, _uid, cb, _mode)
                ret_ran = true
                State.units["h2"] = nil
                cb()
            end

            local entry = { unit_id = "h2", action = "ap_action", ap_budget = 0, consumed = true }
            local result
            APSkills.use_skill_from_grant(healer, "Heal", { ally }, entry, function(r)
                result = r
            end)

            Engagement.check_retaliation = saved_eng
            Combat.resolve_retaliation = saved_resolve

            assert.is_true(ret_ran)
            assert.is_true(result.cancelled)
            -- cancelled = "the skill fired with null payoff" → no refund.
            assert.are.equal(0, entry.ap_budget)
            assert.is_true(entry.consumed)
        end)
    end)

    describe("get_grantable_skills", function()
        it("includes owned + affordable skills, sorted by name", function()
            local uid = make_unit({
                unit_id = "g1",
                owner = "player1",
                skills = { { name = "Heal", level = 1 }, { name = "Smite", level = 1 } },
            })
            local list = APSkills.get_grantable_skills(uid, 2)
            assert.are.equal(2, #list)
            assert.are.equal("Heal", list[1].skill_name) -- sorted
            assert.are.equal("Smite", list[2].skill_name)
            assert.are.equal(1, list[1].ap_cost)
            assert.are.equal(2, list[2].ap_cost)
        end)

        it("excludes too-expensive skills for the budget", function()
            local uid = make_unit({
                unit_id = "g2",
                owner = "player1",
                skills = { { name = "Heal", level = 1 }, { name = "Smite", level = 1 } },
            })
            local list = APSkills.get_grantable_skills(uid, 1)
            assert.are.equal(1, #list)
            assert.are.equal("Heal", list[1].skill_name)
        end)

        it("excludes unowned skills", function()
            local uid = make_unit({ unit_id = "g3", owner = "player1", skills = { { name = "Heal", level = 1 } } })
            local list = APSkills.get_grantable_skills(uid, 2)
            for _, e in ipairs(list) do
                assert.are_not.equal("Smite", e.skill_name)
            end
        end)

        it("excludes exotic-target skills (Teleport / Spell Recall / Reforge)", function()
            local uid = make_unit({
                unit_id = "g4",
                owner = "player1",
                skills = {
                    { name = "Teleport", level = 1 },
                    { name = "Spell Recall", level = 1 },
                    { name = "Reforge", level = 1 },
                },
            })
            local list = APSkills.get_grantable_skills(uid, 2)
            assert.are.equal(0, #list)
        end)

        it("excludes cap_per_level (Curse / Pray), spell_focus, and battle_cry", function()
            local uid = make_unit({
                unit_id = "g5",
                owner = "player1",
                skills = {
                    { name = "Curse", level = 1 },
                    { name = "Pray", level = 1 },
                    { name = "Spell Focus", level = 1 },
                    { name = "Battle Cry", level = 1 },
                },
            })
            local list = APSkills.get_grantable_skills(uid, 2)
            assert.are.equal(0, #list)
        end)
    end)

    -- =========================================================
    -- Dual Spell
    -- =========================================================

    describe("Dual Spell", function()
        it("allows second channel from hand", function()
            local uid = make_unit({ unit_id = "caster", skills = { { name = "Dual Spell", level = 1 } } })
            activate(uid)
            State.players.player1.echo = 10
            table.insert(State.players.player1.hand, "Healing Light")
            table.insert(State.players.player1.hand, "Twin Flames")
            make_unit({ unit_id = "ally", owner = "player1", max_health = 10, health = 5, position = { 2, 1, 0 } })
            make_unit({ unit_id = "enemy", owner = "player2", max_health = 10, position = { 2, 1, 0 } })

            assert.is_true(Spells.play_spell("player1", "Healing Light", { "ally" }).valid)
            assert.is_true(Spells.play_spell("player1", "Twin Flames", { "enemy" }).valid)
        end)

        it("blocks third channel", function()
            local uid = make_unit({ unit_id = "caster", skills = { { name = "Dual Spell", level = 1 } } })
            activate(uid)
            State.players.player1.echo = 20
            table.insert(State.players.player1.hand, "Healing Light")
            table.insert(State.players.player1.hand, "Twin Flames")
            table.insert(State.players.player1.hand, "Unmake")
            make_unit({ unit_id = "a1", owner = "player1", max_health = 10, health = 5, position = { 2, 1, 0 } })
            make_unit({ unit_id = "e1", owner = "player2", max_health = 10, position = { 2, 1, 0 } })

            Spells.play_spell("player1", "Healing Light", { "a1" })
            Spells.play_spell("player1", "Twin Flames", { "e1" })
            assert.is_false(Spells.can_play_spell("player1", "Unmake").valid)
        end)

        it("without Dual Spell, second channel blocked", function()
            make_unit({ unit_id = "caster" })
            activate("caster")
            State.players.player1.echo = 10
            table.insert(State.players.player1.hand, "Healing Light")
            table.insert(State.players.player1.hand, "Twin Flames")
            make_unit({ unit_id = "a1", owner = "player1", max_health = 10, health = 5, position = { 2, 1, 0 } })

            Spells.play_spell("player1", "Healing Light", { "a1" })
            assert.is_false(Spells.can_play_spell("player1", "Twin Flames").valid)
        end)
    end)

    -- =========================================================
    -- Empower Spell
    -- =========================================================

    describe("Empower Spell", function()
        it("adds +1 damage to spell damage during own activation", function()
            local uid = make_unit({ unit_id = "caster", skills = { { name = "Empower Spell", level = 1 } } })
            activate(uid)
            State.players.player1.echo = 10
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20, position = { 2, 1, 0 } })
            table.insert(State.players.player1.hand, "Unmake")

            Spells.play_spell("player1", "Unmake", { enemy })
            assert.are.equal(9, State.units[enemy].health) -- 20 - (10+1)
        end)

        it("does not boost non-spell damage", function()
            local uid = make_unit({ unit_id = "caster", skills = { { name = "Empower Spell", level = 1 } } })
            activate(uid)
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20 })
            Combat.apply_damage(enemy, 5)
            assert.are.equal(15, State.units[enemy].health)
        end)

        it("does not boost during another unit's activation", function()
            make_unit({ unit_id = "emp", skills = { { name = "Empower Spell", level = 1 } } })
            local other = make_unit({ unit_id = "other" })
            activate(other)
            State.players.player1.echo = 10
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20, position = { 2, 1, 0 } })
            table.insert(State.players.player1.hand, "Unmake")

            Spells.play_spell("player1", "Unmake", { enemy })
            assert.are.equal(10, State.units[enemy].health) -- 20 - 10, no empower
        end)
    end)

    -- =========================================================
    -- Empower Healing
    -- =========================================================

    describe("Empower Healing", function()
        it("adds +1 to spell healing during own activation", function()
            local uid = make_unit({ unit_id = "caster", skills = { { name = "Empower Healing", level = 1 } } })
            activate(uid)
            State.players.player1.echo = 10
            local ally = make_unit({
                unit_id = "ally",
                owner = "player1",
                max_health = 20,
                health = 10,
                position = { 2, 1, 0 },
            })
            table.insert(State.players.player1.hand, "Healing Light")

            Spells.play_spell("player1", "Healing Light", { ally })
            assert.are.equal(16, State.units[ally].health) -- 10 + (5+1)
        end)

        it("boosts non-spell ally healing during own activation", function()
            -- Rules text: "whenever an ally unit recovers health, it recovers
            -- 1 extra health" — not scoped to spells (unlike Empower Spell).
            local uid = make_unit({ unit_id = "caster", skills = { { name = "Empower Healing", level = 1 } } })
            activate(uid)
            local ally = make_unit({ unit_id = "ally", owner = "player1", max_health = 20, health = 10 })
            Combat.recover_health(ally, 5)
            assert.are.equal(16, State.units[ally].health) -- 10 + (5+1)
        end)

        it("does not boost enemy healing during own activation", function()
            local uid = make_unit({ unit_id = "caster", skills = { { name = "Empower Healing", level = 1 } } })
            activate(uid)
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20, health = 10 })
            Combat.recover_health(enemy, 5)
            assert.are.equal(15, State.units[enemy].health)
        end)

        it("does not boost ally healing outside own activation", function()
            make_unit({ unit_id = "caster", skills = { { name = "Empower Healing", level = 1 } } })
            -- caster is NOT activated
            local ally = make_unit({ unit_id = "ally", owner = "player1", max_health = 20, health = 10 })
            Combat.recover_health(ally, 5)
            assert.are.equal(15, State.units[ally].health)
        end)
    end)

    -- =========================================================
    -- Witchcraft
    -- =========================================================

    describe("Witchcraft", function()
        it("adds +1 spell damage during own activation", function()
            local uid = make_unit({
                unit_id = "witch",
                skills = { { name = "Witchcraft", level = 1 } },
                max_health = 10,
                health = 10,
            })
            activate(uid)
            State.players.player1.echo = 10
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20, position = { 2, 1, 0 } })
            table.insert(State.players.player1.hand, "Unmake")

            Spells.play_spell("player1", "Unmake", { enemy })
            assert.are.equal(9, State.units[enemy].health) -- 20 - (10+1)
        end)

        it("adds +2 spell damage while bearer at or below half HP", function()
            local uid = make_unit({
                unit_id = "witch",
                skills = { { name = "Witchcraft", level = 1 } },
                max_health = 10,
                health = 5, -- <= floor(10/2)
            })
            activate(uid)
            State.players.player1.echo = 10
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20, position = { 2, 1, 0 } })
            table.insert(State.players.player1.hand, "Unmake")

            Spells.play_spell("player1", "Unmake", { enemy })
            assert.are.equal(8, State.units[enemy].health) -- 20 - (10+1+1)
        end)

        it("does not boost non-spell damage", function()
            local uid = make_unit({
                unit_id = "witch",
                skills = { { name = "Witchcraft", level = 1 } },
                max_health = 10,
                health = 10,
            })
            activate(uid)
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20 })
            Combat.apply_damage(enemy, 5)
            assert.are.equal(15, State.units[enemy].health) -- no bonus on melee/direct damage
        end)

        it("does not boost spell damage outside own activation", function()
            make_unit({
                unit_id = "witch",
                skills = { { name = "Witchcraft", level = 1 } },
                max_health = 10,
                health = 5,
            })
            local other = make_unit({ unit_id = "other" })
            activate(other) -- a different unit is active
            State.players.player1.echo = 10
            local enemy = make_unit({ unit_id = "enemy", owner = "player2", max_health = 20, position = { 2, 1, 0 } })
            table.insert(State.players.player1.hand, "Unmake")

            Spells.play_spell("player1", "Unmake", { enemy })
            assert.are.equal(10, State.units[enemy].health) -- 20 - 10, no witchcraft
        end)
    end)

    -- =========================================================
    -- Frenzied
    -- =========================================================

    describe("Frenzied", function()
        it("blocks non-Frenzied ally from activating", function()
            make_unit({ unit_id = "frenz", skills = { { name = "Frenzied", level = 1 } } })
            make_unit({ unit_id = "normal" })
            allow_activation("player1")
            local check = Actions.can_activate("normal")
            assert.is_false(check.valid)
            assert.truthy(string.find(check.reason, "Frenzied"))
        end)

        it("allows Frenzied unit to activate", function()
            make_unit({ unit_id = "frenz", skills = { { name = "Frenzied", level = 1 } } })
            make_unit({ unit_id = "normal" })
            allow_activation("player1")
            assert.is_true(Actions.can_activate("frenz").valid)
        end)

        it("allows normal after Frenzied exhausted", function()
            make_unit({ unit_id = "frenz", skills = { { name = "Frenzied", level = 1 } }, exhausted = true })
            make_unit({ unit_id = "normal" })
            allow_activation("player1")
            assert.is_true(Actions.can_activate("normal").valid)
        end)

        it("only constrains same-owner", function()
            make_unit({ unit_id = "frenz", owner = "player1", skills = { { name = "Frenzied", level = 1 } } })
            make_unit({ unit_id = "p2u", owner = "player2" })
            allow_activation("player2")
            assert.is_true(Actions.can_activate("p2u").valid)
        end)
    end)

    -- =========================================================
    -- Great Shield
    -- =========================================================

    describe("Great Shield", function()
        it("grants Shield Wall 1 when unit has none", function()
            CARD_DB["Great Shield"] = {
                card_type = "attachment",
                echo_cost = 1,
                skills = { { name = "Shield Wall", level = 1 } },
            }
            local uid = make_unit({ unit_id = "u1" })
            assert.is_true(EffectRegistry.equip_attachment(uid, "Great Shield"))
            assert.truthy(EffectRegistry.has_skill(uid, "Shield Wall"))
        end)

        it("upgrades Shield Wall level", function()
            CARD_DB["Great Shield"] = {
                card_type = "attachment",
                echo_cost = 1,
                skills = { { name = "Shield Wall", level = 1 } },
            }
            local uid = make_unit({ unit_id = "u1", skills = { { name = "Shield Wall", level = 1 } } })
            EffectRegistry.equip_attachment(uid, "Great Shield")
            assert.are.equal(2, EffectRegistry.has_skill(uid, "Shield Wall"))
        end)

        it("downgrades on unequip", function()
            CARD_DB["Great Shield"] = {
                card_type = "attachment",
                echo_cost = 1,
                skills = { { name = "Shield Wall", level = 1 } },
            }
            local uid = make_unit({ unit_id = "u1", skills = { { name = "Shield Wall", level = 1 } } })
            EffectRegistry.equip_attachment(uid, "Great Shield")
            EffectRegistry.unequip_attachment(uid, "Great Shield")
            assert.are.equal(1, EffectRegistry.has_skill(uid, "Shield Wall"))
        end)
    end)

    -- =========================================================
    -- Umberland Lantern
    -- =========================================================

    describe("Umberland Lantern", function()
        it("grants Flying to elite unit", function()
            CARD_DB["Umberland Lantern"] = { card_type = "attachment", echo_cost = 3, skills = {} }
            CARD_DB["EliteUnit"] = { rank = "elite", card_type = "unit", echo_cost = 3 }
            local uid = make_unit({ unit_id = "u1", card_name = "EliteUnit" })
            EffectRegistry.equip_attachment(uid, "Umberland Lantern")
            assert.truthy(EffectRegistry.has_skill(uid, "Flying"))
            assert.falsy(EffectRegistry.has_skill(uid, "Phasing"))
            assert.is_true(State.units[uid].spirit_type)
        end)

        it("grants Flying and Phasing to basic unit", function()
            CARD_DB["Umberland Lantern"] = { card_type = "attachment", echo_cost = 3, skills = {} }
            CARD_DB["BasicUnit"] = { rank = "basic", card_type = "unit", echo_cost = 2 }
            local uid = make_unit({ unit_id = "u1", card_name = "BasicUnit" })
            EffectRegistry.equip_attachment(uid, "Umberland Lantern")
            assert.truthy(EffectRegistry.has_skill(uid, "Flying"))
            assert.truthy(EffectRegistry.has_skill(uid, "Phasing"))
        end)

        it("no Flying for champion", function()
            CARD_DB["Umberland Lantern"] = { card_type = "attachment", echo_cost = 3, skills = {} }
            CARD_DB["ChampionUnit"] = { rank = "champion", card_type = "unit", echo_cost = 5 }
            local uid = make_unit({ unit_id = "u1", card_name = "ChampionUnit" })
            EffectRegistry.equip_attachment(uid, "Umberland Lantern")
            assert.falsy(EffectRegistry.has_skill(uid, "Flying"))
            assert.is_true(State.units[uid].spirit_type)
        end)

        it("removes skills on unequip", function()
            CARD_DB["Umberland Lantern"] = { card_type = "attachment", echo_cost = 3, skills = {} }
            CARD_DB["BasicUnit"] = { rank = "basic", card_type = "unit", echo_cost = 2 }
            local uid = make_unit({ unit_id = "u1", card_name = "BasicUnit" })
            EffectRegistry.equip_attachment(uid, "Umberland Lantern")
            EffectRegistry.unequip_attachment(uid, "Umberland Lantern")
            assert.falsy(EffectRegistry.has_skill(uid, "Flying"))
            assert.falsy(EffectRegistry.has_skill(uid, "Phasing"))
            assert.is_nil(State.units[uid].spirit_type)
        end)
    end)

    -- =========================================================
    -- Reaper's Edge
    -- =========================================================

    describe("Reaper's Edge", function()
        it("banishes non-Seeker enemies on defeat", function()
            CARD_DB["EnemyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            make_unit({ unit_id = "killer", attachments = { "Reaper's Edge" } })
            make_unit({ unit_id = "victim", owner = "player2", card_name = "EnemyUnit", health = 0 })
            Combat.process_defeat("victim", "killer")
            local in_banish = false
            for _, c in ipairs(State.players.player2.banish) do
                if c == "EnemyUnit" then
                    in_banish = true
                end
            end
            assert.is_true(in_banish)
        end)

        it("does not banish seekers", function()
            CARD_DB["SeekerUnit"] = { card_type = "seeker", rank = "seeker", echo_cost = 5 }
            make_unit({ unit_id = "killer", attachments = { "Reaper's Edge" } })
            make_unit({ unit_id = "victim", owner = "player2", card_name = "SeekerUnit", health = 0 })
            Combat.process_defeat("victim", "killer")
            assert.are.equal(0, #State.players.player2.banish)
        end)

        it("does not banish own units", function()
            CARD_DB["AllyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            make_unit({ unit_id = "killer", attachments = { "Reaper's Edge" } })
            make_unit({ unit_id = "victim", owner = "player1", card_name = "AllyUnit", health = 0 })
            Combat.process_defeat("victim", "killer")
            assert.are.equal(0, #State.players.player1.banish)
            assert.are.equal(1, #State.players.player1.discard)
        end)
    end)

    -- =========================================================
    -- Essence Binder (Phase 2H-32)
    -- =========================================================

    describe("Essence Binder", function()
        local function activation_of(uid)
            State.current_activation = { unit_id = uid, ap = 2 }
        end

        it("grants echo to bearer's owner when an enemy dies during bearer's activation", function()
            CARD_DB["EnemyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            local killer = make_unit({ unit_id = "killer" })
            EffectRegistry.equip_attachment(killer, "Reaper's Edge")
            make_unit({ unit_id = "victim", owner = "player2", card_name = "EnemyUnit", health = 0 })
            State.players.player1.echo = 0
            activation_of(killer)
            Combat.process_defeat("victim", "killer")
            -- Reaper's Edge gives Essence Binder level 3
            assert.are.equal(3, State.players.player1.echo)
        end)

        it("uses skill level (level 2 → 2 echo)", function()
            CARD_DB["EnemyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            local killer = make_unit({
                unit_id = "killer",
                skills = { { name = "Essence Binder", level = 2 } },
            })
            make_unit({ unit_id = "victim", owner = "player2", card_name = "EnemyUnit", health = 0 })
            State.players.player1.echo = 0
            activation_of(killer)
            Combat.process_defeat("victim", "killer")
            assert.are.equal(2, State.players.player1.echo)
        end)

        it("does not fire when the defeat happens outside bearer's activation", function()
            CARD_DB["EnemyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            local bearer = make_unit({ unit_id = "bearer" })
            EffectRegistry.equip_attachment(bearer, "Reaper's Edge")
            make_unit({ unit_id = "other", owner = "player1" })
            make_unit({ unit_id = "victim", owner = "player2", card_name = "EnemyUnit", health = 0 })
            State.players.player1.echo = 0
            activation_of("other") -- a different unit is activating
            Combat.process_defeat("victim", "other")
            assert.are.equal(0, State.players.player1.echo)
        end)

        it("does not fire when an ally is defeated", function()
            CARD_DB["AllyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            local bearer = make_unit({ unit_id = "bearer" })
            EffectRegistry.equip_attachment(bearer, "Reaper's Edge")
            make_unit({ unit_id = "ally_victim", owner = "player1", card_name = "AllyUnit", health = 0 })
            State.players.player1.echo = 0
            activation_of(bearer)
            Combat.process_defeat("ally_victim", nil)
            assert.are.equal(0, State.players.player1.echo)
        end)

        it("does not fire when there is no current activation", function()
            CARD_DB["EnemyUnit"] = { card_type = "unit", rank = "basic", echo_cost = 3 }
            local bearer = make_unit({ unit_id = "bearer" })
            EffectRegistry.equip_attachment(bearer, "Reaper's Edge")
            make_unit({ unit_id = "victim", owner = "player2", card_name = "EnemyUnit", health = 0 })
            State.players.player1.echo = 0
            State.current_activation = nil
            Combat.process_defeat("victim", "bearer")
            assert.are.equal(0, State.players.player1.echo)
        end)
    end)

    -- =========================================================
    -- Everlasting Heart — relic-granted Regeneration sanity check
    -- (Phase 2H-32 — confirms equip_attachment registers relic skills.)
    -- =========================================================

    describe("Everlasting Heart relic skills", function()
        -- Equipping Everlasting Heart grants Regeneration 3 AND Max Health 5.
        -- Max Health bumps unit.max_health and unit.health on equip;
        -- Regeneration recovers level health on each on_activation_start.
        it("registers both Regeneration and Max Health on equip", function()
            local uid = make_unit({ unit_id = "bearer", health = 5, max_health = 10, stats = { hp = 10 } })
            EffectRegistry.equip_attachment(uid, "Everlasting Heart")
            assert.are.equal(3, EffectRegistry.has_skill(uid, "Regeneration"))
            assert.are.equal(5, EffectRegistry.has_skill(uid, "Max Health"))
            -- Max Health pushes max_health 10 → 15 and adds +5 current.
            assert.are.equal(15, State.units[uid].max_health)
            assert.are.equal(10, State.units[uid].health)
        end)

        it("Regeneration heals level on activation, capped at max_health", function()
            local uid = make_unit({ unit_id = "bearer", health = 5, max_health = 10, stats = { hp = 10 } })
            EffectRegistry.equip_attachment(uid, "Everlasting Heart")
            -- Damage the bearer back below max so we can observe the heal.
            State.units[uid].health = 5
            Events.fire("on_activation_start", { unit_id = uid })
            assert.are.equal(8, State.units[uid].health)
            -- Cap at max: heal from 14 should clamp to 15.
            State.units[uid].health = 14
            Events.fire("on_activation_start", { unit_id = uid })
            assert.are.equal(15, State.units[uid].health)
        end)
    end)

    -- =========================================================
    -- Veilpiercer
    -- =========================================================

    describe("Veilpiercer", function()
        it("ignores Obscuring for ranged attacks when equipped as relic", function()
            State.terrain_pieces = {
                {
                    position = { 10, 1, 0 },
                    radius = 2,
                    skills = { { name = "Obscuring", level = 1 } },
                },
            }
            make_unit({
                unit_id = "attacker",
                attachments = { "Veilpiercer" },
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 30, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "target",
                owner = "player2",
                position = { 20, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            assert.is_true(Combat.validate_ranged_attack("attacker", "target").valid)
        end)

        it('Range L3 on melee (rng=0) unit grants ranged capability at 3"', function()
            -- Per game_rules.md §5: "RNG 0 = melee only but can gain range
            -- from effects." FAQ: "A unit with RNG 0 that gains bonus range
            -- CAN perform ranged attacks." Equipping Veilpiercer (Range L3)
            -- on a melee unit should make it ranged at 3".
            _G.CARD_DB = _G.CARD_DB or {}
            _G.CARD_DB["Veilpiercer"] = {
                card_type = "relic",
                skills = { { name = "Ranged Expert", level = 2 }, { name = "Range", level = 3 } },
            }
            local uid = make_unit({
                unit_id = "melee_bearer",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            EffectRegistry.equip_attachment(uid, "Veilpiercer")
            make_unit({
                unit_id = "target_2in",
                owner = "player2",
                position = { 2, 1, 0 }, -- 2 inches away, within 3" effective rng
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            assert.is_true(Combat.validate_ranged_attack("melee_bearer", "target_2in").valid)
        end)

        it('RNG "-" (null) blocks ranged attacks even with Range buff', function()
            -- Per game_rules.md §5: Null stats CANNOT be altered.
            _G.CARD_DB = _G.CARD_DB or {}
            _G.CARD_DB["Veilpiercer"] = {
                card_type = "relic",
                skills = { { name = "Range", level = 3 } },
            }
            local uid = make_unit({
                unit_id = "null_rng",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = "-", spd = 4, def = 3, hp = 5 },
            })
            EffectRegistry.equip_attachment(uid, "Veilpiercer")
            make_unit({
                unit_id = "target_close",
                owner = "player2",
                position = { 2, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            local result = Combat.validate_ranged_attack("null_rng", "target_close")
            assert.is_false(result.valid)
            -- S53 fix round 1: an explicit "-" is a null stat, same vocabulary
            -- as a printed null ("no ranged capability" is a buffable 0).
            assert.are.equal("unit has no ranged stats", result.reason)
        end)

        it("Obscuring blocks without Veilpiercer", function()
            State.terrain_pieces = {
                {
                    position = { 10, 1, 0 },
                    radius = 2,
                    skills = { { name = "Obscuring", level = 1 } },
                },
            }
            make_unit({
                unit_id = "attacker",
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "3/1", rng = 30, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "target",
                owner = "player2",
                position = { 20, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 10 },
            })
            assert.is_false(Combat.validate_ranged_attack("attacker", "target").valid)
        end)
    end)

    -- =========================================================
    -- Smite (Phase 2E-2)
    -- =========================================================

    describe("Smite", function()
        it("performs melee attack with +2 ACC and +5 damage on hit", function()
            Combat._die_override = 15
            local uid = make_unit({
                unit_id = "smiter",
                skills = { { name = "Smite", level = 1 } },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            local enemy = make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Smite", { enemy }, function(r)
                result = r
            end)
            -- ACC 3+2=5, roll 15+5=20 vs DEF 10 => hit, pow_hit=4 + bonus=5 = 9
            assert.is_true(result.valid)
            assert.are.equal(21, State.units[enemy].health) -- 30 - 9
        end)

        it("+5 damage also on graze", function()
            Combat._die_override = 2
            local uid = make_unit({
                unit_id = "smiter",
                skills = { { name = "Smite", level = 1 } },
                stats = { acc = 0, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            local enemy = make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 15, hp = 30 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Smite", { enemy }, function() end)
            -- roll 2+2(acc+2)=4 vs DEF 15 => graze, pow_graze=2 + bonus=5 = 7
            assert.are.equal(23, State.units[enemy].health) -- 30 - 7
        end)

        it("costs 2 AP", function()
            Combat._die_override = 15
            local uid = make_unit({
                unit_id = "smiter",
                skills = { { name = "Smite", level = 1 } },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)
            assert.are.equal(2, Actions.get_current_ap())

            APSkills.use_skill(uid, "Smite", { "enemy" }, function() end)
            assert.are.equal(0, Actions.get_current_ap())
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: see Wild Strike's identical on_refused spec above.
        it(
            "refuses gracefully when the die_roll prompt cannot be rendered (on_refused): "
                .. "refunds AP, cleans up the ACC modifier, and calls back instead of stranding the caller",
            function()
                local uid = make_unit({
                    unit_id = "smiter",
                    skills = { { name = "Smite", level = 1 } },
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 5 },
                })
                local enemy = make_unit({
                    unit_id = "enemy",
                    owner = "player2",
                    max_health = 30,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 30 },
                })
                activate(uid)
                local ap_before = State.current_activation.ap

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Smite", { enemy }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid)
                assert.are.equal(ap_before, State.current_activation.ap, "AP cost was refunded")
                assert.are.equal(30, State.units[enemy].health, "no roll happened, so no damage was ever applied")
                assert.are.equal(
                    3,
                    Combat.effective_stat(uid, "acc"),
                    "the +2 ACC modifier registered before the roll must not leak past a refused prompt"
                )

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Teleport (Phase 2E-2)
    -- =========================================================

    describe("Teleport", function()
        it("moves unit to target position", function()
            local uid = make_unit({
                unit_id = "tp_unit",
                skills = { { name = "Teleport", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Teleport", { { 10, 1, 5 } }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- A3 (S22 carry-over): Movement.teleport_unit now leaves the
            -- unit's position array-indexable.
            assert.are.equal(10, State.units[uid].position[1])
            assert.are.equal(5, State.units[uid].position[3])
        end)

        it("costs 2 AP", function()
            local uid = make_unit({
                unit_id = "tp_unit",
                skills = { { name = "Teleport", level = 1 } },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Teleport", { { 5, 1, 5 } }, function() end)
            assert.are.equal(0, Actions.get_current_ap())
        end)
    end)

    -- =========================================================
    -- Swap Spellbound (Phase 2E-2)
    -- =========================================================

    describe("Swap Spellbound", function()
        it("costs 1 AP (DEFINITIONS is the engine source of truth for the panel + charge)", function()
            -- S8 data fix: scrape gave ap_cost 0; the skill costs 1 AP. Same
            -- class as the Bombardment 0→1 fix (S7). DEFINITIONS drives both the
            -- panel label (get_available_skills) and the spend (use_skill).
            assert.are.equal(1, APSkills.DEFINITIONS["Swap Spellbound"].ap_cost)
        end)

        it("swaps positions with a Spellbound ally", function()
            CARD_DB["SpellboundAlly"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Spellbound" },
            }
            local uid = make_unit({
                unit_id = "swapper",
                skills = { { name = "Swap Spellbound", level = 1 } },
                position = { 0, 1, 0 },
            })
            local ally = make_unit({
                unit_id = "sb_ally",
                owner = "player1",
                card_name = "SpellboundAlly",
                position = { 5, 1, 5 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Swap Spellbound", { ally }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- swapper moved to (5,1,5), ally moved to (0,1,0)
            assert.are.equal(5, State.units[uid].position[1] or State.units[uid].position.x)
            assert.are.equal(0, State.units[ally].position[1] or State.units[ally].position.x)
        end)

        it("rejects non-Spellbound target", function()
            CARD_DB["NormalAlly"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Human" },
            }
            local uid = make_unit({
                unit_id = "swapper",
                skills = { { name = "Swap Spellbound", level = 1 } },
            })
            make_unit({
                unit_id = "normal",
                owner = "player1",
                card_name = "NormalAlly",
                position = { 3, 1, 0 },
            })
            activate(uid)

            assert.is_false(APSkills.is_valid_target(uid, "Swap Spellbound", "normal"))
        end)

        it("rejects out-of-range Spellbound ally", function()
            CARD_DB["SpellboundFar"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Spellbound" },
            }
            local uid = make_unit({
                unit_id = "swapper",
                skills = { { name = "Swap Spellbound", level = 1 } },
                position = { 0, 1, 0 },
            })
            make_unit({
                unit_id = "far_sb",
                owner = "player1",
                card_name = "SpellboundFar",
                position = { 12, 1, 0 },
            })
            activate(uid)

            assert.is_false(APSkills.is_valid_target(uid, "Swap Spellbound", "far_sb"))
        end)

        it("spends 1 AP when used", function()
            CARD_DB["SpellboundAlly2"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Spellbound" },
            }
            local uid = make_unit({
                unit_id = "swapper",
                skills = { { name = "Swap Spellbound", level = 1 } },
                position = { 0, 1, 0 },
            })
            make_unit({
                unit_id = "sb2",
                owner = "player1",
                card_name = "SpellboundAlly2",
                position = { 5, 1, 0 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Swap Spellbound", { "sb2" }, function() end)
            assert.are.equal(1, Actions.get_current_ap()) -- 2 AP - 1 (S8: cost 1, was 0)
        end)
    end)

    -- =========================================================
    -- Onslaught (Phase 2E-2)
    -- =========================================================

    describe("Onslaught", function()
        it("DEFINITIONS carries multi_target metadata (≤3, repeats allowed)", function()
            local mt = APSkills.DEFINITIONS["Onslaught"].multi_target
            assert.is_not_nil(mt)
            assert.are.equal(3, mt.max)
            assert.are.equal(1, mt.min)
            assert.is_false(mt.distinct)
        end)

        it("performs up to 3 sequential melee attacks", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({
                unit_id = "onslaughter",
                skills = { { name = "Onslaught", level = 1 } },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            local e1 = make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })

            activate(uid)
            local result
            APSkills.use_skill(uid, "Onslaught", { e1, e1, e1 }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(3, #result.attacks)
            -- 3 hits of 4 damage each = 12 total
            assert.are.equal(18, State.units[e1].health) -- 30 - 12
        end)

        it("stops early on nil target", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({
                unit_id = "onslaughter",
                skills = { { name = "Onslaught", level = 1 } },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })

            activate(uid)
            local result
            APSkills.use_skill(uid, "Onslaught", { "e1", nil, nil }, function(r)
                result = r
            end)
            assert.are.equal(1, #result.attacks)
        end)

        it("can target different enemies", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({
                unit_id = "onslaughter",
                skills = { { name = "Onslaught", level = 1 } },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            make_unit({
                unit_id = "e2",
                owner = "player2",
                max_health = 20,
                position = { 0, 1, 0.5 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Onslaught", { "e1", "e2", "e1" }, function(r)
                result = r
            end)
            assert.are.equal(3, #result.attacks)
            assert.are.equal(12, State.units["e1"].health) -- 20 - 4 - 4
            assert.are.equal(16, State.units["e2"].health) -- 20 - 4
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: this die roll is reachable from inside an advance-on-
        -- failure drain. Unlike Wild Strike/Smite, Onslaught is a SEQUENCE
        -- (up to 3 attacks) -- a refusal partway through must NOT report
        -- valid=false (which would refund the whole skill's 2 AP even
        -- though the first attack already landed real damage). It must
        -- stop the sequence and report what happened so far, mirroring the
        -- "ran out of valid targets" early returns already in this
        -- resolver.
        it(
            "a refused die_roll partway through the sequence stops cleanly, preserving the "
                .. "attacks that already landed and NOT refunding the AP already spent",
            function()
                local uid = make_unit({
                    unit_id = "onslaughter",
                    skills = { { name = "Onslaught", level = 1 } },
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                local e1 = make_unit({
                    unit_id = "e1",
                    owner = "player2",
                    max_health = 30,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
                })
                activate(uid)

                -- First roll lands normally (single-shot override, not
                -- persisted); the SECOND roll's decision is then refused.
                Combat._die_override = 18

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Onslaught", { e1, e1, e1 }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_true(result.valid, "the first attack landed -- this is not a whole-skill rejection")
                assert.are.equal(1, #result.attacks, "only the first (landed) attack is reported")
                assert.are.equal(26, State.units[e1].health, "exactly one 4-damage hit landed") -- 30 - 4
                assert.are.equal(0, Actions.get_current_ap(), "no refund -- the skill DID fire, with a real hit")

                State._on_pending_decision = nil
            end
        )

        -- Fix round 3 (2026-08-04 Phase C final review), Finding 1: the
        -- on_refused spec above only ever exercised index > 1 (an already-
        -- landed first attack). Refusing the FIRST die_roll leaves
        -- `results` empty -- zero attacks landed -- so this must report
        -- valid=false and let use_skill's own refund path return the full
        -- AP, mirroring a resolver rejection. Reporting valid=true here (as
        -- the old code did) burned the whole 2 AP for literally nothing.
        it(
            "a refused die_roll on the FIRST attack reports valid=false and refunds the full AP "
                .. "spent (zero attacks landed)",
            function()
                local uid = make_unit({
                    unit_id = "onslaughter",
                    skills = { { name = "Onslaught", level = 1 } },
                    stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                local e1 = make_unit({
                    unit_id = "e1",
                    owner = "player2",
                    max_health = 30,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
                })
                activate(uid)

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Onslaught", { e1, e1, e1 }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid, "zero attacks landed -- this IS a whole-skill rejection")
                assert.are.equal(30, State.units[e1].health, "no attack ever rolled")
                assert.are.equal(2, Actions.get_current_ap(), "full AP refund -- nothing happened")

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Skill-attack damage pipeline (Distract trigger + undo commit)
    -- Combat skills (Onslaught et al.) must route damage through the SAME
    -- pipeline as a basic attack: on_damage_about_to_be_dealt reactions
    -- (Distract / Protection) fire, and the action commits (undo dropped).
    -- =========================================================

    describe("skill-attack damage pipeline", function()
        it("Onslaught hits trigger the defender's Distract (skill damage is a Hit)", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            State._decision_auto_resolver = function()
                return { distract = true }
            end
            local uid = make_unit({
                unit_id = "onslaughter",
                skills = { { name = "Onslaught", level = 1 } },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                skills = { { name = "Distract", level = 1 } },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)
            APSkills.use_skill(uid, "Onslaught", { "e1" }, function() end)
            -- One 4-dmg hit, converted to a critical graze (1) by the defender's
            -- Distract; the defender exhausts to do it.
            assert.are.equal(29, State.units["e1"].health)
            assert.is_true(State.units["e1"].exhausted)
            State._decision_auto_resolver = nil
        end)

        it("Onslaught clears undo after committing (no revert / AP refund, like a basic attack)", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({
                unit_id = "onslaughter",
                skills = { { name = "Onslaught", level = 1 } },
                stats = { acc = 3, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 30,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)
            -- S50: same vacuity as Smite below -- arm a move's undo point first.
            State.push_undo(uid)
            assert.is_true(State.undo_available, "fixture: a move's undo point is armed")
            APSkills.use_skill(uid, "Onslaught", { "e1" }, function() end)
            assert.is_false(State.undo_available)
        end)

        it("Smite clears undo after committing", function()
            Combat._die_override = 15
            local uid = make_unit({
                unit_id = "smiter",
                skills = { { name = "Smite", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "smite_enemy",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)
            -- S50 (V11): arm a move's undo point first -- since R-S50-1 no skill
            -- pushes one, so without it this passed with no clear at all.
            State.push_undo(uid)
            assert.is_true(State.undo_available, "fixture: a move's undo point is armed")
            local res
            APSkills.use_skill(uid, "Smite", { "smite_enemy" }, function(r)
                res = r
            end)
            assert.is_true(res and res.valid ~= false, "fixture: Smite must resolve, not refuse")
            assert.is_false(State.undo_available)
        end)

        -- S50 CA-10 (ruling R-S50-1): FLIPPED. This used to pin the opposite --
        -- that a non-combat skill pushed a snapshot and stayed undoable. Undo
        -- then rewound the healed HP logically while the HP bar kept it. Only a
        -- move is undoable now; spec/s50_undo_footprint_spec.lua owns the rule.
        it("non-combat skills (Heal) do NOT arm undo — only a move is undoable (S50 CA-10)", function()
            local healer = make_unit({
                unit_id = "healer_undo",
                skills = { { name = "Heal", level = 2 } },
            })
            local ally = make_unit({
                unit_id = "ally_undo",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 1 },
            })
            State.units[ally].health = 5
            activate(healer)
            local res
            APSkills.use_skill(healer, "Heal", { ally }, function(r)
                res = r
            end)
            assert.is_true(res and res.valid, "fixture: the Heal must actually resolve")
            assert.are.equal(7, State.units[ally].health, "fixture: Heal 2 landed")
            assert.is_false(State.undo_available, "a skill must not push an undo snapshot")
        end)
    end)

    -- =========================================================
    -- Sweep (Phase 2E-2)
    -- =========================================================

    describe("Sweep", function()
        it("DEFINITIONS carries multi_target metadata (exactly 2, distinct)", function()
            local mt = APSkills.DEFINITIONS["Sweep"].multi_target
            assert.is_not_nil(mt)
            assert.are.equal(2, mt.max)
            assert.are.equal(2, mt.min)
            assert.is_true(mt.distinct)
        end)

        it("performs 2 melee attacks at -2 ACC", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({
                unit_id = "sweeper",
                skills = { { name = "Sweep", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            make_unit({
                unit_id = "e2",
                owner = "player2",
                max_health = 20,
                position = { 0, 1, 0.5 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Sweep", { "e1", "e2" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(2, #result.attacks)
            -- ACC 5-2=3, roll 18+3=21 vs DEF 10 = hit, 3 damage each
            assert.are.equal(17, State.units["e1"].health)
            assert.are.equal(17, State.units["e2"].health)
        end)

        it("rejects same target", function()
            local uid = make_unit({
                unit_id = "sweeper",
                skills = { { name = "Sweep", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "e1",
                owner = "player2",
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Sweep", { "e1", "e1" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
        end)

        it("costs 1 AP", function()
            Combat._die_override = 18
            Combat._die_override_persist = true
            local uid = make_unit({
                unit_id = "sweeper",
                skills = { { name = "Sweep", level = 1 } },
                stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "e1",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            make_unit({
                unit_id = "e2",
                owner = "player2",
                max_health = 20,
                position = { 0, 1, 0.5 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Sweep", { "e1", "e2" }, function() end)
            assert.are.equal(1, Actions.get_current_ap()) -- 2 - 1
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: same reasoning as Onslaught's on_refused spec above --
        -- a sequence, not a single attack -- plus the -2 ACC modifier
        -- registered before the roll must not leak.
        it(
            "a refused die_roll on the second (last) attack stops cleanly, preserving the first "
                .. "attack, NOT refunding the AP already spent, and cleaning up the ACC modifier",
            function()
                local uid = make_unit({
                    unit_id = "sweeper",
                    skills = { { name = "Sweep", level = 1 } },
                    stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "e1",
                    owner = "player2",
                    max_health = 20,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                make_unit({
                    unit_id = "e2",
                    owner = "player2",
                    max_health = 20,
                    position = { 0, 1, 0.5 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                activate(uid)

                -- First roll lands normally (single-shot override, not
                -- persisted); the SECOND roll's decision is then refused.
                Combat._die_override = 18

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Sweep", { "e1", "e2" }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_true(result.valid, "the first attack landed -- this is not a whole-skill rejection")
                assert.are.equal(1, #result.attacks, "only the first (landed) attack is reported")
                assert.are.equal(17, State.units["e1"].health, "exactly one 3-damage hit landed") -- 20 - 3
                assert.are.equal(20, State.units["e2"].health, "the second attack never rolled")
                -- 2 - 1
                assert.are.equal(1, Actions.get_current_ap(), "no refund -- the skill DID fire, with a real hit")
                assert.are.equal(
                    5,
                    Combat.effective_stat(uid, "acc"),
                    "the -2 ACC modifier registered before the roll must not leak past a refused prompt"
                )

                State._on_pending_decision = nil
            end
        )

        -- Fix round 3 (2026-08-04 Phase C final review), Finding 2: same
        -- gap as Onslaught's -- the existing on_refused spec above only
        -- ever refused the SECOND (last) roll, after the first landed.
        -- Refusing the FIRST leaves `results` empty; this must report
        -- valid=false so the full 1 AP comes back, and the -2 ACC modifier
        -- registered before the roll must still be cleaned up.
        it(
            "a refused die_roll on the FIRST attack reports valid=false, refunds the full AP "
                .. "spent, and cleans up the ACC modifier",
            function()
                local uid = make_unit({
                    unit_id = "sweeper",
                    skills = { { name = "Sweep", level = 1 } },
                    stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "e1",
                    owner = "player2",
                    max_health = 20,
                    position = { 0.5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                make_unit({
                    unit_id = "e2",
                    owner = "player2",
                    max_health = 20,
                    position = { 0, 1, 0.5 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                activate(uid)

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Sweep", { "e1", "e2" }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid, "zero attacks landed -- this IS a whole-skill rejection")
                assert.are.equal(20, State.units["e1"].health, "no attack ever rolled")
                assert.are.equal(20, State.units["e2"].health, "no attack ever rolled")
                assert.are.equal(2, Actions.get_current_ap(), "full AP refund -- nothing happened")
                assert.are.equal(
                    5,
                    Combat.effective_stat(uid, "acc"),
                    "the -2 ACC modifier registered before the roll must not leak past a refused prompt"
                )

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Overwhelm (Phase 2E-2)
    -- =========================================================

    describe("Overwhelm", function()
        it("exhausts lower-rank defender on hit", function()
            Combat._die_override = 18
            CARD_DB["OW_User"] = { card_type = "unit", rank = "elite", echo_cost = 3 }
            CARD_DB["OW_Target"] = { card_type = "unit", rank = "basic", echo_cost = 2 }
            local uid = make_unit({
                unit_id = "ow_user",
                card_name = "OW_User",
                skills = { { name = "Overwhelm", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "ow_target",
                owner = "player2",
                card_name = "OW_Target",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Overwhelm", { "ow_target" }, function() end)
            assert.is_true(State.units["ow_target"].exhausted)
        end)

        -- S259 (owner, 2026-12-17): Overwhelm exhausts on every result, a graze included (the card names no
        -- result). Was "does not exhaust on graze"; spec/s259_rulings_1217_spec.lua OW1 / OW2.
        it("exhausts on a graze too", function()
            Combat._die_override = 2
            CARD_DB["OW_User2"] = { card_type = "unit", rank = "elite", echo_cost = 3 }
            CARD_DB["OW_Target2"] = { card_type = "unit", rank = "basic", echo_cost = 2 }
            local uid = make_unit({
                unit_id = "ow_user",
                card_name = "OW_User2",
                skills = { { name = "Overwhelm", level = 1 } },
                stats = { acc = 0, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "ow_target",
                owner = "player2",
                card_name = "OW_Target2",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 15, hp = 30 },
            })
            activate(uid)

            local res = nil
            APSkills.use_skill(uid, "Overwhelm", { "ow_target" }, function(r)
                res = r
            end)
            assert.are.equal("graze", res and res.result_type, "fixture: a graze")
            assert.is_true(State.units["ow_target"].exhausted)
        end)

        it("does not exhaust higher-rank defender", function()
            -- 🔴 S35 F10: was `rank = "champion"`, which names no card in
            -- CARD_DB. `unique` is a real rank and is the one the old
            -- `{ basic, elite, champion, seeker }` table scored as 0 through
            -- its `or 0` tail -- i.e. the case that was actually broken.
            Combat._die_override = 18
            CARD_DB["OW_User3"] = { card_type = "unit", rank = "basic", echo_cost = 2 }
            CARD_DB["OW_Target3"] = { card_type = "unit", rank = "unique", echo_cost = 5 }
            local uid = make_unit({
                unit_id = "ow_user",
                card_name = "OW_User3",
                skills = { { name = "Overwhelm", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "ow_target",
                owner = "player2",
                card_name = "OW_Target3",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Overwhelm", { "ow_target" }, function() end)
            assert.is_false(State.units["ow_target"].exhausted)
        end)

        it("exhausts via the Activated condition, not a physical standee rotation", function()
            -- Regression (S8): the exhaust branch physically rotated the
            -- defender's standee 90° (obj.setRotation). Normal activation marks
            -- exhaustion with only the "Activated" HUD condition (HudCompat.
            -- set_activated) and never tips the standee — Overwhelm must match.
            Combat._die_override = 18
            CARD_DB["OW_UserR"] = { card_type = "unit", rank = "elite", echo_cost = 3 }
            CARD_DB["OW_TargetR"] = { card_type = "unit", rank = "basic", echo_cost = 2 }
            local uid = make_unit({
                unit_id = "ow_user",
                card_name = "OW_UserR",
                skills = { { name = "Overwhelm", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "ow_target",
                owner = "player2",
                card_name = "OW_TargetR",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)

            local rotated = false
            local target_guid = State.units["ow_target"].guid
            local saved_gofg = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                local obj = saved_gofg(guid)
                if guid == target_guid then
                    obj.setRotation = function()
                        rotated = true
                    end
                end
                return obj
            end

            APSkills.use_skill(uid, "Overwhelm", { "ow_target" }, function() end)
            _G.getObjectFromGUID = saved_gofg

            assert.is_true(State.units["ow_target"].exhausted)
            assert.is_false(rotated)
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: same shape as Wild Strike/Smite's on_refused spec --
        -- single attack, no temporary modifier to clean up here.
        it(
            "refuses gracefully when the die_roll prompt cannot be rendered (on_refused): "
                .. "refunds AP and calls back instead of stranding the caller",
            function()
                CARD_DB["OW_UserRef"] = { card_type = "unit", rank = "elite", echo_cost = 3 }
                CARD_DB["OW_TargetRef"] = { card_type = "unit", rank = "basic", echo_cost = 2 }
                local uid = make_unit({
                    unit_id = "ow_user",
                    card_name = "OW_UserRef",
                    skills = { { name = "Overwhelm", level = 1 } },
                    stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
                })
                make_unit({
                    unit_id = "ow_target",
                    owner = "player2",
                    card_name = "OW_TargetRef",
                    max_health = 30,
                    position = { 5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
                })
                activate(uid)
                local ap_before = State.current_activation.ap

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Overwhelm", { "ow_target" }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid)
                assert.are.equal(ap_before, State.current_activation.ap, "AP cost was refunded")
                assert.are.equal(30, State.units["ow_target"].health, "no roll happened, so no damage was ever applied")
                assert.is_false(State.units["ow_target"].exhausted, "no roll happened, so no exhaust check ran")

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Bombardment (Phase 2E-2)
    -- =========================================================

    describe("Bombardment", function()
        it("deals splash damage on hit to units within 3 inches of defender", function()
            Combat._die_override = 18
            local uid = make_unit({
                unit_id = "bomber",
                skills = { { name = "Bombardment", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            local enemy = make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            -- Nearby unit within 3" of defender
            local bystander = make_unit({
                unit_id = "bystander",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 2 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            -- Far unit outside 3"
            make_unit({
                unit_id = "far_unit",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 10 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Bombardment", { enemy }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- Main target: 4 hit damage
            assert.are.equal(26, State.units[enemy].health) -- 30 - 4
            -- Bystander: 3 splash damage
            assert.are.equal(17, State.units[bystander].health) -- 20 - 3
            -- Far unit: no splash
            assert.are.equal(20, State.units["far_unit"].health)
        end)

        it("splashed Persist bearer survives at 1 HP (splash routes through apply_damage_seq)", function()
            Combat._die_override = 18
            State._decision_auto_resolver = function()
                return { persist = true }
            end
            local uid = make_unit({
                unit_id = "bomber",
                skills = { { name = "Bombardment", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            local enemy = make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            -- Persist bystander within 3" with only 3 HP — splash would defeat it.
            local bystander = make_unit({
                unit_id = "p_bystander",
                owner = "player2",
                max_health = 20,
                health = 3,
                position = { 5, 1, 2 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                skills = { { name = "Persist", level = 1 } },
            })
            activate(uid)
            local result
            APSkills.use_skill(uid, "Bombardment", { enemy }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- Splash 3 would defeat the 3-HP bystander; Persist saves at 1.
            assert.is_not_nil(State.units[bystander], "splashed Persist bearer survived")
            assert.are.equal(1, State.units[bystander].health)
            Combat._die_override = nil
            State._decision_auto_resolver = nil
        end)

        it("no splash on graze", function()
            Combat._die_override = 2
            local uid = make_unit({
                unit_id = "bomber",
                skills = { { name = "Bombardment", level = 1 } },
                stats = { acc = 0, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 15, hp = 30 },
            })
            local bystander = make_unit({
                unit_id = "bystander",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 2 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Bombardment", { "target" }, function() end)
            -- Graze damage to target
            assert.are.equal(28, State.units["target"].health) -- 30 - 2
            -- No splash
            assert.are.equal(20, State.units[bystander].health)
        end)

        it("splash includes friendlies near defender", function()
            Combat._die_override = 18
            local uid = make_unit({
                unit_id = "bomber",
                skills = { { name = "Bombardment", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
                position = { -5, 1, 0 },
            })
            make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            -- Friendly ally near defender
            local friendly = make_unit({
                unit_id = "friendly",
                owner = "player1",
                max_health = 20,
                position = { 5, 1, 1 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Bombardment", { "target" }, function() end)
            -- Friendly takes splash
            assert.are.equal(17, State.units[friendly].health) -- 20 - 3
        end)

        it("costs 1 AP", function()
            Combat._die_override = 18
            local uid = make_unit({
                unit_id = "bomber",
                skills = { { name = "Bombardment", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 30,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Bombardment", { "target" }, function() end)
            assert.are.equal(1, Actions.get_current_ap()) -- 1 AP cost (2 - 1)
        end)

        it("splash is measured rim-to-rim, not center-to-center", function()
            Combat._die_override = 18
            local uid = make_unit({
                unit_id = "bomber",
                skills = { { name = "Bombardment", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 20, spd = 4, def = 3, hp = 10 },
                position = { -10, 1, 0 },
            })
            make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 30,
                position = { 0, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            -- Center 4" from the defender → outside 3" center-to-center, but
            -- rim-to-rim (4 - 0.75 - 0.75 = 2.5") is within 3" → must be hit.
            local rim_victim = make_unit({
                unit_id = "rim_victim",
                owner = "player2",
                max_health = 20,
                position = { 4, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            -- Center 5" → rim 3.5" > 3" → must NOT be hit.
            local out_victim = make_unit({
                unit_id = "out_victim",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            APSkills.use_skill(uid, "Bombardment", { "target" }, function() end)
            assert.are.equal(17, State.units[rim_victim].health) -- 20 - 3 splash
            assert.are.equal(20, State.units[out_victim].health) -- rim 3.5" → no splash
        end)

        it("splash still hits nearby units when the shot defeats the primary", function()
            Combat._die_override = 18
            local uid = make_unit({
                unit_id = "bomber",
                skills = { { name = "Bombardment", level = 1 } },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
            })
            -- Primary target dies to the 4-damage hit
            make_unit({
                unit_id = "target",
                owner = "player2",
                max_health = 30,
                health = 3, -- 4 hit damage is lethal
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
            })
            -- Bystander within 3" of the (now-defeated) defender must still take splash
            local bystander = make_unit({
                unit_id = "bystander",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 2 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Bombardment", { "target" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_nil(State.units["target"]) -- primary defeated by the shot
            assert.are.equal(17, State.units[bystander].health) -- 20 - 3 splash still applied
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: same shape as Overwhelm's on_refused spec above -- the
        -- splash never runs since it depends on a resolved attack result.
        it(
            "refuses gracefully when the die_roll prompt cannot be rendered (on_refused): "
                .. "refunds AP and calls back instead of stranding the caller",
            function()
                local uid = make_unit({
                    unit_id = "bomber",
                    skills = { { name = "Bombardment", level = 1 } },
                    stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 10 },
                })
                local enemy = make_unit({
                    unit_id = "target",
                    owner = "player2",
                    max_health = 30,
                    position = { 5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 30 },
                })
                local bystander = make_unit({
                    unit_id = "bystander",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 2 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                activate(uid)
                local ap_before = State.current_activation.ap

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Bombardment", { enemy }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid)
                assert.are.equal(ap_before, State.current_activation.ap, "AP cost was refunded")
                assert.are.equal(30, State.units[enemy].health, "no roll happened, so no damage was ever applied")
                assert.are.equal(20, State.units[bystander].health, "no roll happened, so no splash was ever applied")

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Spirit Master (Phase 2E-2)
    -- =========================================================

    describe("Spirit Master", function()
        it("uses master's ACC and POW for proxy attack", function()
            Combat._die_override = 18
            CARD_DB["SpiritUnit"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Spirit" },
            }
            local uid = make_unit({
                unit_id = "master",
                skills = { { name = "Spirit Master", level = 1 } },
                stats = { acc = 8, pow = "6/3", rng = 0, spd = 4, def = 3, hp = 10 },
                position = { 0, 1, 0 },
            })
            make_unit({
                unit_id = "spirit",
                owner = "player1",
                card_name = "SpiritUnit",
                stats = { acc = 1, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 5 },
                position = { 3, 1, 0 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spirit Master", { "spirit", "enemy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- Master's ACC=8, roll 18+8=26 vs DEF 10 = hit, master's pow_hit=6
            assert.are.equal(14, State.units["enemy"].health) -- 20 - 6
        end)

        it("validates Spirit subtype", function()
            CARD_DB["NonSpiritUnit"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Human" },
            }
            local uid = make_unit({
                unit_id = "master",
                skills = { { name = "Spirit Master", level = 1 } },
                stats = { acc = 8, pow = "6/3", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "non_spirit",
                owner = "player1",
                card_name = "NonSpiritUnit",
                position = { 3, 1, 0 },
                stats = { acc = 1, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spirit Master", { "non_spirit", "enemy" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("Spirit", result.reason)
        end)

        it("validates range from proxy position", function()
            Combat._die_override = 18
            CARD_DB["SpiritFar"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Spirit" },
            }
            local uid = make_unit({
                unit_id = "master",
                skills = { { name = "Spirit Master", level = 1 } },
                stats = { acc = 8, pow = "6/3", rng = 0, spd = 4, def = 3, hp = 10 },
                position = { 0, 1, 0 },
            })
            make_unit({
                unit_id = "spirit",
                owner = "player1",
                card_name = "SpiritFar",
                stats = { acc = 1, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 5 },
                position = { 3, 1, 0 },
            })
            -- Enemy is near spirit but far from master — attack uses proxy position
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spirit Master", { "spirit", "enemy" }, function(r)
                result = r
            end)
            -- Proxy (spirit) is in melee range of enemy — should work
            assert.is_true(result.valid)
        end)

        it("cleans up stat overrides after attack", function()
            Combat._die_override = 18
            CARD_DB["SpiritClean"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Spirit" },
            }
            local uid = make_unit({
                unit_id = "master",
                skills = { { name = "Spirit Master", level = 1 } },
                stats = { acc = 8, pow = "6/3", rng = 0, spd = 4, def = 3, hp = 10 },
            })
            make_unit({
                unit_id = "spirit",
                owner = "player1",
                card_name = "SpiritClean",
                stats = { acc = 2, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 5 },
                position = { 3, 1, 0 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                max_health = 20,
                position = { 3.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)
            APSkills.use_skill(uid, "Spirit Master", { "spirit", "enemy" }, function() end)

            -- After skill, spirit's ACC should be back to its own base
            local spirit_acc = Combat.effective_stat("spirit", "acc")
            assert.are.equal(2, spirit_acc)
        end)

        it("validates proxy range to master (6 inches)", function()
            CARD_DB["SpiritRange"] = {
                card_type = "unit",
                rank = "basic",
                echo_cost = 2,
                subtypes = { "Spirit" },
            }
            local uid = make_unit({
                unit_id = "master",
                skills = { { name = "Spirit Master", level = 1 } },
                stats = { acc = 8, pow = "6/3", rng = 0, spd = 4, def = 3, hp = 10 },
                position = { 0, 1, 0 },
            })
            make_unit({
                unit_id = "spirit",
                owner = "player1",
                card_name = "SpiritRange",
                position = { 8, 1, 0 }, -- > 6" from master
                stats = { acc = 1, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 5 },
            })
            make_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 8.5, 1, 0 },
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spirit Master", { "spirit", "enemy" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("out of range", result.reason)
        end)

        -- Fix round 2 (2026-08-04 Phase C Task 6 / Last Wail review),
        -- Finding 1: same shape as Wild Strike/Smite's on_refused spec
        -- above, but three temporary stat overrides (ACC + both POW bands)
        -- to clean up instead of one.
        it(
            "refuses gracefully when the die_roll prompt cannot be rendered (on_refused): "
                .. "refunds AP, cleans up all three stat overrides, and calls back instead of "
                .. "stranding the caller",
            function()
                CARD_DB["SpiritRefused"] = {
                    card_type = "unit",
                    rank = "basic",
                    echo_cost = 2,
                    subtypes = { "Spirit" },
                }
                local uid = make_unit({
                    unit_id = "master",
                    skills = { { name = "Spirit Master", level = 1 } },
                    stats = { acc = 8, pow = "6/3", rng = 0, spd = 4, def = 3, hp = 10 },
                    position = { 0, 1, 0 },
                })
                make_unit({
                    unit_id = "spirit",
                    owner = "player1",
                    card_name = "SpiritRefused",
                    stats = { acc = 2, pow = "1/1", rng = 0, spd = 4, def = 3, hp = 5 },
                    position = { 3, 1, 0 },
                })
                make_unit({
                    unit_id = "enemy",
                    owner = "player2",
                    max_health = 20,
                    position = { 3.5, 1, 0 },
                    stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 10, hp = 20 },
                })
                activate(uid)
                local ap_before = State.current_activation.ap

                State._on_pending_decision = function(d)
                    if d.type == "die_roll" then
                        error("UI hook blew up rendering the die_roll prompt")
                    end
                end

                local result
                APSkills.use_skill(uid, "Spirit Master", { "spirit", "enemy" }, function(r)
                    result = r
                end)

                assert.is_not_nil(result, "callback fired exactly once, not stranded")
                assert.is_false(result.valid)
                assert.are.equal(ap_before, State.current_activation.ap, "AP cost was refunded")
                assert.are.equal(20, State.units["enemy"].health, "no roll happened, so no damage was ever applied")
                assert.are.equal(2, Combat.effective_stat("spirit", "acc"), "the ACC override must not leak")
                assert.are.equal(1, Combat.effective_stat("spirit", "pow_hit"), "the POW-hit override must not leak")
                assert.are.equal(
                    1,
                    Combat.effective_stat("spirit", "pow_graze"),
                    "the POW-graze override must not leak"
                )

                State._on_pending_decision = nil
            end
        )
    end)

    -- =========================================================
    -- Phase 2E-3: Reforge
    -- =========================================================

    describe("Reforge", function()
        it("equips attachment from discard onto ally", function()
            -- Put an attachment in discard
            State.players.player1.discard = { "Test Shield" }
            _G.CARD_DB["Test Shield"] =
                { card_type = "attachment", rank = "basic", skills = { { name = "Resistance", level = 1 } } }

            local uid = make_unit({
                unit_id = "reforger",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reforge", level = 1 } },
            })
            local target = make_unit({
                unit_id = "target_unit",
                owner = "player1",
                position = { 0, 1, 2 },
                card_name = "Basic Unit",
            })
            _G.CARD_DB["Basic Unit"] = { card_type = "unit", rank = "basic" }
            activate(uid)

            local result
            APSkills.use_skill(uid, "Reforge", { "Test Shield", target }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(0, #State.players.player1.discard)
            assert.is_true(#State.units[target].attachments > 0)
        end)

        it("rejects non-attachment cards", function()
            State.players.player1.discard = { "Some Unit" }
            _G.CARD_DB["Some Unit"] = { card_type = "unit", rank = "basic" }

            local uid = make_unit({
                unit_id = "reforger2",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reforge", level = 1 } },
            })
            local target = make_unit({
                unit_id = "target2",
                owner = "player1",
                position = { 0, 1, 2 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Reforge", { "Some Unit", target }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
        end)

        -- Live regression 2026-05-22: Reforge spent AP even when the resolver
        -- rejected the target (rank mismatch / out of range / etc.), so the
        -- player lost turn economy on a failed click. APSkills.use_skill now
        -- refunds the AP cost whenever the resolver returns valid=false.
        it("refunds AP when the resolver rejects the action", function()
            State.players.player1.discard = { "RankyElite" }
            _G.CARD_DB["RankyElite"] = { card_type = "attachment", rank = "elite" }
            _G.CARD_DB["BasicTarget"] = { card_type = "unit", rank = "basic" }

            -- S164 (amended): the reforger's own rank decides (a basic reforger, the July 2026 FAQ REFORGE item)
            local uid = make_unit({
                unit_id = "reforger3",
                owner = "player1",
                position = { 0, 1, 0 },
                card_name = "BasicTarget",
                skills = { { name = "Reforge", level = 1 } },
            })
            local target = make_unit({
                unit_id = "target3",
                owner = "player1",
                position = { 0, 1, 2 },
                card_name = "BasicTarget",
            })
            activate(uid)
            local ap_before = State.current_activation.ap

            local result
            APSkills.use_skill(uid, "Reforge", { "RankyElite", target }, function(r)
                result = r
            end)

            assert.is_false(result.valid, "an elite item Reforged by a basic unit must be rejected")
            assert.are.equal(ap_before, State.current_activation.ap, "AP must be refunded when resolver rejects")
        end)

        -- Live confirmation 2026-05-22: legendary-rank seekers (Auric, etc.)
        -- must accept elite items. The resolver's rank table previously
        -- mapped "legendary" to nil → 0, failing the gate.
        it("accepts elite item on legendary-rank seeker", function()
            State.players.player1.discard = { "EliteItem" }
            _G.CARD_DB["EliteItem"] = { card_type = "attachment", rank = "elite" }
            _G.CARD_DB["LegendarySeeker"] = { card_type = "seeker", rank = "legendary" }

            local uid = make_unit({
                unit_id = "reforger4",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Reforge", level = 1 } },
            })
            local target = make_unit({
                unit_id = "seeker4",
                owner = "player1",
                position = { 0, 1, 2 },
                card_name = "LegendarySeeker",
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Reforge", { "EliteItem", target }, function(r)
                result = r
            end)
            assert.is_true(result.valid, "elite item must equip on legendary seeker")
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Necromancy
    -- =========================================================

    -- Necromancy raises a *basic Fallen* unit from the discard. `Fallen` is a
    -- SUBTYPE (card.subtypes), never a faction (G5) -- the old
    -- `string.find(card.faction, "Fallen")` gate matched the FACTION "Legion
    -- of the Fallen", so any basic Legion unit could be raised.
    --
    -- Fixtures are REAL production CARD_DB entries (require("cards") loads the
    -- generated database) -- see "Fixture Shape Must Match CARD_DB". The old
    -- `faction = "Fallen"` fixtures here had no `subtypes` at all and passed
    -- identically with the bug present and absent. Real cards used:
    --   Disgraced Kinship      unit / basic / Legion / subtypes {Fallen}
    --   Disciple of Anush-Vah  unit / basic / Legion / subtypes {Human}  <- Legion, NOT Fallen
    --   Tarok Beast            unit / basic / Primal Blood / subtypes {Beast}
    --   Fleshripper            unit / elite / Legion / subtypes {Fallen, Stitched}
    describe("Necromancy", function()
        it("deploys a basic Fallen-subtype unit from discard", function()
            State.players.player1.discard = { "Disgraced Kinship" }

            local uid = make_unit({
                unit_id = "necromancer",
                owner = "player1",
                position = { 5, 1, 5 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_not_nil(result.unit_id)
            assert.are.equal(0, #State.players.player1.discard)
            -- New unit should exist
            assert.is_not_nil(State.units[result.unit_id])
            assert.are.equal("Disgraced Kinship", State.units[result.unit_id].card_name)
        end)

        it("REJECTS a basic Legion unit that lacks the Fallen subtype", function()
            -- Disciple of Anush-Vah: faction "Legion of the Fallen", rank
            -- basic, subtypes {Human}. It clears every other gate, so the
            -- subtype predicate is the only thing that can stop it.
            State.players.player1.discard = { "Disciple of Anush-Vah" }

            local uid = make_unit({
                unit_id = "necromancer2",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disciple of Anush-Vah" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("Fallen", result.reason)
            -- The card stays in the discard and no unit is raised
            assert.are.equal(1, #State.players.player1.discard)
            for _, u in pairs(State.units) do
                assert.are_not.equal("Disciple of Anush-Vah", u.card_name)
            end
        end)

        it("rejects a unit from another faction", function()
            State.players.player1.discard = { "Tarok Beast" }

            local uid = make_unit({
                unit_id = "necromancer2b",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Tarok Beast" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("Fallen", result.reason)
        end)

        it("rejects non-basic unit", function()
            State.players.player1.discard = { "Fleshripper" }

            local uid = make_unit({
                unit_id = "necromancer3",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Fleshripper" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("basic", result.reason)
        end)

        -- A3 (S22 carry-over): the resolver built the new unit's spawn
        -- position with `unit.position[1] + 1` — arithmetic on a raw index
        -- that crashes ("attempt to perform arithmetic on a nil value") once
        -- the caster's position is the keyed {x=,y=,z=} shape a forced move
        -- leaves behind. Latent today (Phases._skill_needs_target has no
        -- target_filter for Necromancy, so the picker never reaches this
        -- resolver) but the resolver itself is directly callable via
        -- APSkills.use_skill and must not crash once a target-filter lands.
        it("spawns the raised unit even when the caster's position is keyed (post-force-move shape)", function()
            State.players.player1.discard = { "Disgraced Kinship" }

            local uid = make_unit({
                unit_id = "necromancer4",
                owner = "player1",
                position = { 5, 1, 5 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)
            -- Simulate a force-moved caster: Movement.clamp_to_bounds used to
            -- leave this keyed shape on unit.position.
            State.units[uid].position = { x = 5, y = 1, z = 5 }

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_not_nil(State.units[result.unit_id])
            -- 5 + 1.75, not 5 + 1: the offset is now two base radii (0.75 each,
            -- Bridge.FALLBACK_BASE_RADIUS_INCHES) plus a 0.25" rim gap. The old
            -- `+1` was justified by a "base radius is 0.5" comment describing a
            -- constant that exists nowhere in the engine, and put half an inch of
            -- one base inside the other.
            assert.are.equal(6.75, State.units[result.unit_id].position[1])
            assert.are.equal(5, State.units[result.unit_id].position[3])
        end)

        -- =========================================================
        -- Summon placement (S24 Stage 7 review, HIGH #1)
        -- =========================================================
        --
        -- The summon spot was never validated: `_summon_position` returned
        -- {ux + 1, uy, uz} unconditionally -- no bounds clamp, no overlap check,
        -- no occupancy test -- and Bridge._place_claimed_standee then did a bare
        -- obj.setPosition() there. Harmless while summons were logical-only;
        -- Stage 7 gave them a real Custom_Model.
        --
        -- Measured on the pre-fix code (caster 5,1,5; blocker already at 6,1,5):
        --   SUMMON POS = 6,5   BLOCKER POS = 6,5   rim(summon, blocker) = 0
        --   Bridge.clamp_to_no_overlap at the summon spot -> nil
        --     (its "unclampable, reject" verdict, which nothing ever asked for)
        --
        -- Bridge.rim_distance_inches is math.max(0, ...)-clamped, so it can never
        -- witness an overlap. Measure the raw rim instead.
        ---@return number inches; negative means the two bases interpenetrate
        local function raw_rim(a_id, b_id)
            local pa, pb = State.units[a_id].position, State.units[b_id].position
            local dx = (pa[1] or pa.x) - (pb[1] or pb.x)
            local dz = (pa[3] or pa.z) - (pb[3] or pb.z)
            -- 2 x Bridge.FALLBACK_BASE_RADIUS_INCHES; nothing in a spec has a
            -- readable getBoundsNormalized, so both bases are 0.75.
            return math.sqrt(dx * dx + dz * dz) - 1.5
        end
        -- The engine's own overlap epsilon (Bridge._worst_overlap uses
        -- `center_dist < needed - 0.001`), so a rim-touching clamp result lands
        -- at -0.0000x rather than exactly 0.
        local EPS = 0.001

        it("does not stack the raised unit on a blocker sitting in the default spot", function()
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_blocked",
                owner = "player1",
                position = { 5, 1, 5 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            -- Owned by player1 on purpose: Necromancy has provokes_retaliation,
            -- and an ENEMY parked 0.25" rim-to-rim from the caster would fire a
            -- free hit before the resolver ran. This spec is about placement.
            local blocker = make_unit({
                unit_id = "necro_blocker",
                owner = "player1",
                position = { 6.75, 1, 5 },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            local raised_id = result.unit_id
            assert.is_not_nil(State.units[raised_id])
            assert.is_true(raw_rim(raised_id, blocker) >= -EPS, "must not overlap the blocker's base")
            assert.is_true(raw_rim(raised_id, uid) >= -EPS, "must not overlap the caster's base")
            -- Still "deployed nearby": within 1" RIM-TO-RIM of the caster (G6).
            assert.is_true(Movement.is_within(raised_id, uid, 1), "raised nearby, per the card text")
        end)

        -- Config.BATTLEFIELD_BOUNDS.max_x is 15, so a caster at x >= 14 used to
        -- put its summon off the table entirely. The clamp insets by the FULL
        -- base, not just the centre (Movement.clamp_to_bounds clamps the centre
        -- and still leaves half a standee over the edge).
        it("keeps a raised unit at the battlefield edge fully in bounds", function()
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_edge",
                owner = "player1",
                position = { 14.2, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            local pos = State.units[result.unit_id].position
            local b = Config.BATTLEFIELD_BOUNDS
            assert.is_true(pos[1] + 0.75 <= b.max_x + EPS, "base fully inside max_x")
            assert.is_true(pos[1] - 0.75 >= b.min_x - EPS, "base fully inside min_x")
            assert.is_true(pos[3] + 0.75 <= b.max_z + EPS, "base fully inside max_z")
            assert.is_true(pos[3] - 0.75 >= b.min_z - EPS, "base fully inside min_z")
            assert.is_true(raw_rim(result.unit_id, uid) >= -EPS, "and still clear of the caster")
        end)

        -- The deliberate no-space verdict. The card is still in the discard when
        -- the spot is chosen, so a boxed-in caster must reject BEFORE the removal:
        -- never destroy the card, never drop a collider on top of another one.
        it("rejects the raise (card kept, AP refunded) when the caster is boxed in", function()
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_boxed",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            -- One body on every candidate the search tries: three rings (rim gaps
            -- 0.25 / 0.6 / 1.0 over a 1.5" base separation) x eight bearings.
            -- Allies again, for the provokes_retaliation reason above.
            local ring = 0
            for _, r in ipairs({ 1.5 + 0.25, 1.5 + 0.6, 1.5 + 1.0 }) do
                for _, dir in ipairs({
                    { 1, 0 },
                    { 0.7071, 0.7071 },
                    { 0, 1 },
                    { -0.7071, 0.7071 },
                    { -1, 0 },
                    { -0.7071, -0.7071 },
                    { 0, -1 },
                    { 0.7071, -0.7071 },
                }) do
                    ring = ring + 1
                    make_unit({
                        unit_id = "necro_wall_" .. ring,
                        owner = "player1",
                        position = { dir[1] * r, 1, dir[2] * r },
                    })
                end
            end
            activate(uid)
            local ap_before = State.current_activation.ap

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("no legal space", result.reason)
            assert.are.same({ "Disgraced Kinship" }, State.players.player1.discard, "card never left the discard")
            assert.are.equal(ap_before, State.current_activation.ap, "AP refunded")
        end)

        -- B2: `card.stats.hp` is nil for every real CARD_DB entry (stats nest
        -- as {accuracy, power_hit, ..., health}), so every raised unit used to
        -- get the 5-HP fallback and a statline of nils, regardless of the card.
        it("maps real CARD_DB stats through Bridge._map_card_stats, not the 5-HP fallback", function()
            State.players.player1.discard = { "Dead-at-Arms" }
            local uid = make_unit({
                unit_id = "necro_stats",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Dead-at-Arms" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            local raised = State.units[result.unit_id]
            assert.are.equal(10, raised.health)
            assert.are.equal(10, raised.max_health)
            assert.are.equal(6, raised.stats.spd)
            assert.are.equal("3/1", raised.stats.pow)
            assert.are.equal(12, raised.stats.def)
        end)

        -- B3: `skills = card.skills` aliased the shared CARD_DB table.
        it("deep-copies the card's skills instead of aliasing the CARD_DB table", function()
            State.players.player1.discard = { "Stitched Corpse" }
            local uid = make_unit({
                unit_id = "necro_skills",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Stitched Corpse" }, function(r)
                result = r
            end)
            local raised = State.units[result.unit_id]
            assert.are_not.equal(CARD_DB["Stitched Corpse"].skills, raised.skills)
            assert.are.equal(3, #raised.skills)
            table.insert(raised.skills, { name = "Injected", level = 9 })
            assert.are.equal(3, #CARD_DB["Stitched Corpse"].skills)
        end)

        -- "Without spending echo" — a future refactor onto Bridge.deploy_unit
        -- (which DOES charge echo and requires the card in HAND) must not
        -- silently introduce a cost.
        it("costs no echo", function()
            State.players.player1.discard = { "Disgraced Kinship" }
            State.players.player1.echo = 7
            local uid = make_unit({
                unit_id = "necro_echo",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function() end)
            assert.are.equal(7, State.players.player1.echo)
        end)

        -- The physical half. Bridge.return_standee_to_origin parks a defeated
        -- unit's model back at its tray slot rather than destroying it, so
        -- raising a unit CLAIMS an idle standee; the returned GUID replaces
        -- the synthetic "guid_<uid>" placeholder every summon used to keep.
        it("binds the claimed standee's GUID onto the raised unit", function()
            local claim_args
            Bridge.claim_standee_for_card = function(card_name, owner, position, cb)
                claim_args = { card_name = card_name, owner = owner, position = position }
                cb(true, "STANDEE1", card_name)
            end
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_claim",
                owner = "player1",
                position = { 2, 1, 3 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal("STANDEE1", State.units[result.unit_id].guid)
            assert.are.equal("Disgraced Kinship", claim_args.card_name)
            assert.are.equal("player1", claim_args.owner)
            -- 2 + 1.75 (two 0.75" base radii + a 0.25" rim gap), not 2 + 1.
            assert.are.equal(3.75, claim_args.position[1])
        end)

        -- MEDIUM #3: the claimed model was never told the unit is exhausted.
        -- _build_summoned_unit sets exhausted = true and every OTHER exhaust path
        -- pairs that with HudCompat.set_activated (Actions.begin_activation,
        -- actions.lua:147) -- the claim path did not, so the raised standee
        -- rendered READY while the engine refused to activate it, self-correcting
        -- only at the end-of-round refresh. HudCompat.set_activated's own doc
        -- block names this exact failure.
        it("S121: clears the claimed standee's mark, matching the unit's REFRESHED flag", function()
            -- S121: July 2026 RB p10 "Units enter play refreshed." (no summon text here says "exhausted")
            local hud_calls = {}
            Bridge.claim_standee_for_card = function(_card_name, _owner, _position, cb)
                cb(true, "STANDEE_HUD", "Disgraced Kinship")
            end
            local saved_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                return _tts_mock.make_object({
                    guid = guid,
                    call = function(fn, args)
                        table.insert(hud_calls, { guid = guid, fn = fn, args = args })
                    end,
                })
            end

            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_hud",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            _G.getObjectFromGUID = saved_get

            assert.is_true(result.valid)
            assert.is_false(State.units[result.unit_id].exhausted, "RB p10: a summon enters play refreshed")
            -- set_activated is a clear-then-set pair; the -99 clear is what keeps
            -- it idempotent on a second-hand model (see its doc block: a bare
            -- amount=1 on a model already at 1 overflows to 2 and renders
            -- UN-activated). Both halves must land on the CLAIMED guid.
            local on_claimed = {}
            for _, c in ipairs(hud_calls) do
                if c.guid == "STANDEE_HUD" and c.fn == "ModifyCondition" and c.args.name == "Activated" then
                    table.insert(on_claimed, c.args.amount)
                end
            end
            assert.are.same({ -99 }, on_claimed)
        end)

        -- A failed claim is a SUPPORTED outcome (the mod may simply have no
        -- idle model): the unit is still raised, logical-only, exactly as
        -- every summon behaved before the primitive existed. Restoring the
        -- card here would duplicate it — the unit already exists.
        it("still raises the unit (and does not restore the card) when no standee can be claimed", function()
            Bridge.claim_standee_for_card = function(_card_name, _owner, _position, cb)
                cb(false, nil, "no idle standee found")
            end
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_noclaim",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_not_nil(State.units[result.unit_id])
            assert.are.equal(0, #State.players.player1.discard, "no phantom copy restored")
        end)

        -- Guarded terminal: a THROW out of the standee claim must not strand
        -- the resolver's callback — the UI driver would never re-prompt and
        -- the activation would freeze with no error visible to the player.
        it("still completes when the standee claim throws", function()
            Bridge.claim_standee_for_card = function()
                error("simulated TTS fault")
            end
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_claimthrow",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            assert.has_no.errors(function()
                APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                    result = r
                end)
            end)
            assert.is_not_nil(result, "callback still reached")
            assert.is_true(result.valid)
            assert.is_not_nil(State.units[result.unit_id])
        end)

        -- =========================================================
        -- The CARD half of the claim (S24 Stage D review)
        -- =========================================================
        --
        -- The skills summon idiom bound a standee and never a card:
        -- `grep -c card_guid lua/effects/skills.lua` returned 0, so every raised
        -- unit kept card_guid = nil and every consumer of it silently no-oped.
        -- Two of them are visible at the table:
        --   * Bridge.attach_relic_to_unit returns early on `not unit.card_guid`
        --     after printing "No card bound for unit ...; relic stays at its
        --     current position", so a raised unit that claims a relic in the end
        --     phase leaves the relic in the display slot;
        --   * Combat's banish/discard card moves take a card_guid and return
        --     immediately on nil, so a raised unit killed by Reaper's Edge is
        --     banished logically while its card sits on the discard pile.
        -- Spells._deploy_unit (Dimension Breach, Back for More, ...) has bound
        -- its card since S24 Stage 7, so the two summon idioms disagreed on the
        -- same table. This is the third implementation joining them.
        it("binds the raised unit's physical card, taken from the DISCARD", function()
            local bind_args
            Bridge.claim_standee_for_card = function(_card_name, _owner, _position, cb)
                cb(true, "STANDEE_CARDBIND", "Disgraced Kinship")
            end
            Bridge.take_card_to_deployed_area = function(pk, card_name, source, cb)
                bind_args = { pk = pk, card_name = card_name, source = source }
                cb(true, "CARD_NECRO", source)
            end

            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_cardbind",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal("CARD_NECRO", State.units[result.unit_id].card_guid)
            assert.is_not_nil(bind_args, "the card bind must actually be attempted")
            assert.are.equal("player1", bind_args.pk)
            assert.are.equal("Disgraced Kinship", bind_args.card_name)
            -- `source` is a HARD restriction, not a preference: the logical copy
            -- came out of the DISCARD, and a fallback across piles would steal a
            -- duplicate the player is holding in hand.
            assert.are.equal("discard", bind_args.source)
        end)

        -- A failed card bind is a supported outcome (Deck-Importer game, a card
        -- with no physical copy): the unit is raised and fully playable, it just
        -- has no card object — exactly the pre-fix behaviour for every summon.
        it("still raises the unit when the physical card cannot be bound", function()
            Bridge.take_card_to_deployed_area = function(_pk, _card_name, _source, cb)
                cb(false, nil, "no physical copy")
            end
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_cardbind_fail",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            assert.has_no.errors(function()
                APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                    result = r
                end)
            end)
            assert.is_true(result.valid)
            assert.is_nil(State.units[result.unit_id].card_guid)
        end)

        -- =========================================================
        -- The async claim never converged the bar (S24 Stage D review)
        -- =========================================================
        --
        -- Bridge._place_claimed_standee badges the model's bar to the card's
        -- CARD_DB health, which is correct only at the INSTANT of the claim. On
        -- the miniature-pool path the claim resolves a frame later (takeObject),
        -- and anything that adjusts max_health in that window pushes its delta
        -- at the still-synthetic "guid_<uid>" and has it silently dropped. The
        -- callback bound the real GUID and never converged the bar, and
        -- HudCompat.resync_health has no production caller — so the model read
        -- the printed statline forever. Same fix, same shape, as
        -- Spells._claim_summoned_standee.
        it("converges the HP bar onto the real GUID when the claim resolves late", function()
            local pending_cb
            Bridge.claim_standee_for_card = function(_card_name, _owner, _position, cb)
                pending_cb = cb
            end
            local hud_calls = {}
            local saved_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(guid)
                return _tts_mock.make_object({
                    guid = guid,
                    call = function(fn, args)
                        table.insert(hud_calls, { guid = guid, fn = fn, args = args })
                    end,
                })
            end

            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_converge",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_function(pending_cb, "the pool path resolves a frame later")

            -- The window: an attachment equipped onto the fresh unit bumps its
            -- max health while the claim is still in flight.
            local raised = State.units[result.unit_id]
            raised.max_health = raised.max_health + 4
            raised.health = raised.health + 4
            local converged_max, converged_current = raised.max_health, raised.health

            pending_cb(true, "STANDEE_LATE", "Disgraced Kinship")
            _G.getObjectFromGUID = saved_get

            assert.are.equal("STANDEE_LATE", raised.guid)
            -- The mock model has no readable onSave, so HudCompat.set_health
            -- takes its BLIND path: floor then restore, max pair before the
            -- current pair. Both must land on the CLAIMED guid.
            local maxes, currents = {}, {}
            for _, c in ipairs(hud_calls) do
                if c.guid == "STANDEE_LATE" and c.fn == "ModifyMaxHealth" then
                    table.insert(maxes, c.args.amount)
                elseif c.guid == "STANDEE_LATE" and c.fn == "ModifyHealth" then
                    table.insert(currents, c.args.amount)
                end
            end
            assert.are.same({ -9999, converged_max }, maxes)
            assert.are.same({ -9999, converged_current }, currents)
        end)

        -- A pool claim that lands after the unit is gone used to `return`, which
        -- left a real mini -- pulled from the mod's finite 132-mini pool --
        -- parked on the battlefield forever, bound to nothing and scored as "on
        -- the battlefield" by the claim ranking, so every later claim
        -- deprioritised it. The origin GMNote is written by the time the
        -- callback fires, so the park lands it back in its tray slot.
        it("returns a claimed mini to its origin when the unit vanished mid-claim", function()
            local pending_cb
            Bridge.claim_standee_for_card = function(_card_name, _owner, _position, cb)
                pending_cb = cb
            end
            local returned = {}
            Bridge.return_standee_to_origin = function(guid)
                table.insert(returned, guid)
            end

            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_orphan",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_function(pending_cb)

            -- A reaction defeated the raised unit inside the takeObject window.
            State.units[result.unit_id] = nil
            assert.has_no.errors(function()
                pending_cb(true, "POOL_MINI", "Disgraced Kinship")
            end)
            assert.are.same({ "POOL_MINI" }, returned)
        end)

        -- Rollback hole: the resolver used to table.remove the card from the
        -- discard BEFORE building the unit, so a fault in between destroyed
        -- the card and produced nothing. Everything fallible now runs first;
        -- if the raise cannot happen the card must still be in the discard.
        it("leaves the card in the discard when the raise is rejected", function()
            State.players.player1.discard = { "Fleshripper" } -- elite, not basic
            local uid = make_unit({
                unit_id = "necro_reject",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Necromancy", { "Fleshripper" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.are.equal(1, #State.players.player1.discard)
            assert.are.equal("Fleshripper", State.players.player1.discard[1])
        end)

        -- The ordering pin. The resolver used to remove the card from the
        -- discard BEFORE reading its stats; Bridge._map_card_stats now runs in
        -- that window, so a fault there would have destroyed the card AND
        -- produced no unit. Everything fallible runs first, so a fault in the
        -- unit build leaves the discard exactly as it was.
        it("does not consume the discard card when building the unit faults", function()
            Bridge._map_card_stats = function()
                error("simulated stat-mapper fault")
            end
            State.players.player1.discard = { "Disgraced Kinship" }
            local uid = make_unit({
                unit_id = "necro_buildfault",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Necromancy", level = 1 } },
            })
            activate(uid)

            pcall(function()
                APSkills.use_skill(uid, "Necromancy", { "Disgraced Kinship" }, function() end)
            end)
            assert.are.equal(1, #State.players.player1.discard, "card must not vanish")
            assert.are.equal("Disgraced Kinship", State.players.player1.discard[1])
            for _, u in pairs(State.units) do
                assert.are_not.equal("Disgraced Kinship", u.card_name)
            end
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Spell Recall
    -- =========================================================

    describe("Spell Recall", function()
        it("plays spell from discard and banishes it", function()
            State.players.player1.discard = { "Twin Flames" }

            local uid = make_unit({
                unit_id = "recaller",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(0, #State.players.player1.discard)
            assert.are.equal(1, #State.players.player1.banish)
            assert.are.equal("Twin Flames", State.players.player1.banish[1])
        end)

        it("rejects champion rank spells", function()
            State.players.player1.discard = { "Champ Spell" }
            _G.CARD_DB["Champ Spell"] = { card_type = "channel", rank = "champion", echo_cost = 5 }

            local uid = make_unit({
                unit_id = "recaller2",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Champ Spell", "player1" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            -- Phase 2H-43: rejection reason is now the broader "basic/elite"
            -- allow-list message (replaces the pre-2H-43 "champion"-only deny).
            assert.matches("basic or elite", result.reason)
        end)

        -- Phase 2H-43: rank filter is "basic OR elite", not "anything but
        -- champion". Mirror Spell Plunder's check so a legendary channel
        -- can't be recalled either.
        it("rejects legendary-rank spells", function()
            State.players.player1.discard = { "Legendary Spell" }
            _G.CARD_DB["Legendary Spell"] = { card_type = "channel", rank = "legendary", echo_cost = 4 }

            local uid = make_unit({
                unit_id = "recaller_legendary",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Legendary Spell", "player1" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            -- Cleanup
            _G.CARD_DB["Legendary Spell"] = nil
        end)

        it("rejects non-spell cards", function()
            State.players.player1.discard = { "Basic Unit" }
            _G.CARD_DB["Basic Unit"] = { card_type = "unit", rank = "basic" }

            local uid = make_unit({
                unit_id = "recaller3",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spell Recall", { "Basic Unit", "player1" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
        end)

        -- Phase 2H-42: resolver must actually invoke the spell's resolver,
        -- not just fire on_spell_played. The pre-2H-42 implementation only
        -- fired the event when the spell HAD no resolver — meaning that
        -- spells with proper resolvers were effectively no-ops on recall.
        it("invokes the spell's own resolver during recall", function()
            _G.CARD_DB["RecallableSpell"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
            Spells.DEFINITIONS["RecallableSpell"] = { effect = "test_recall_marker" }
            local resolver_calls = {}
            if Spells._resolvers then
                Spells._resolvers["test_recall_marker"] = function(_def, targets, player_key)
                    table.insert(resolver_calls, { targets = targets, player_key = player_key })
                end
            end

            State.players.player1.discard = { "RecallableSpell" }
            local uid = make_unit({
                unit_id = "recaller_resolver",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local played_events = {}
            local resolved_events = {}
            Events.on("on_spell_played", function(d)
                table.insert(played_events, d)
            end, { source = "spec_recall_played" })
            Events.on("on_spell_resolved", function(d)
                table.insert(resolved_events, d)
            end, { source = "spec_recall_resolved" })

            local result
            APSkills.use_skill(uid, "Spell Recall", { "RecallableSpell", "player1" }, function(r)
                result = r
            end)

            assert.is_true(result.valid)
            assert.are.equal(1, #resolver_calls)
            assert.are.equal("player1", resolver_calls[1].player_key)
            assert.is_true(#played_events >= 1)
            assert.is_true(#resolved_events >= 1)

            -- Cleanup
            _G.CARD_DB["RecallableSpell"] = nil
            Spells.DEFINITIONS["RecallableSpell"] = nil
            if Spells._resolvers then
                Spells._resolvers["test_recall_marker"] = nil
            end
        end)

        -- =====================================================
        -- S24 Stage 9 — Molech's Augury reachability
        -- =====================================================
        -- `on_spell_played_from_discard` had exactly one emitter,
        -- Legacies.play_runefold_spell, which at the time had zero callers — so
        -- the legacy that listens on it was correct, specced, UI-wired and
        -- unreachable. Spell Recall is a discard-play a player can reach from a
        -- seat, so it raises the trigger.
        --
        -- ⚠️ CORRECTED IN S41: play_runefold_spell no longer has zero callers.
        -- lua/ui.lua's Runefold pick reaches `Phases._prompt_runefold_pick`
        -- (lua/phases.lua), which calls it, so the event has TWO live emitters. The reaction-side spec (which asserts
        -- the legacy's prompt, not the recall) lives in
        -- spec/effects/legacies_spec.lua; these two pin the EMITTER: its gate,
        -- its payload and its position in the tail.
        it("fires on_spell_played_from_discard when the pile is the caster's own", function()
            _G.CARD_DB["RecallOwnPile"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
            Spells.DEFINITIONS["RecallOwnPile"] = { effect = "test_own_pile_marker" }
            if Spells._resolvers then
                Spells._resolvers["test_own_pile_marker"] = function() end
            end

            local fires = {}
            local banished_at_fire
            Events.on("on_spell_played_from_discard", function(d)
                table.insert(fires, d)
                banished_at_fire = State.players.player1.banish[1]
            end, { source_id = "spec:recall_own_pile" })

            State.players.player1.discard = { "RecallOwnPile" }
            local uid = make_unit({
                unit_id = "recaller_own_pile",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spell Recall", { "RecallOwnPile", "player1" }, function(r)
                result = r
            end)

            assert.is_true(result.valid)
            assert.are.equal(1, #fires)
            -- Payload shape is the runefold emitter's, because that is what the
            -- Molech's Augury handler reads.
            assert.are.equal("player1", fires[1].player_key)
            assert.are.equal("RecallOwnPile", fires[1].card_name)
            -- "After you RESOLVE a spell played from your discard pile": the
            -- fire sits after the banish, same as the runefold emitter.
            assert.are.equal("RecallOwnPile", banished_at_fire)

            _G.CARD_DB["RecallOwnPile"] = nil
            Spells.DEFINITIONS["RecallOwnPile"] = nil
            if Spells._resolvers then
                Spells._resolvers["test_own_pile_marker"] = nil
            end
        end)

        -- Molech's Augury reads "a spell played from YOUR discard pile"; Spell
        -- Recall reads "from ANY discard pile". Recalling out of the opponent's
        -- pile is a legal recall that must NOT raise the trigger.
        it("does not fire on_spell_played_from_discard for another player's pile", function()
            _G.CARD_DB["RecallTheirPile"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
            Spells.DEFINITIONS["RecallTheirPile"] = { effect = "test_their_pile_marker" }
            if Spells._resolvers then
                Spells._resolvers["test_their_pile_marker"] = function() end
            end

            local fires = 0
            Events.on("on_spell_played_from_discard", function()
                fires = fires + 1
            end, { source_id = "spec:recall_their_pile" })

            State.players.player2.discard = { "RecallTheirPile" }
            local uid = make_unit({
                unit_id = "recaller_their_pile",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spell Recall", { "RecallTheirPile", "player2" }, function(r)
                result = r
            end)

            -- The recall itself must have happened, or this passes for the
            -- wrong reason: a rejected recall fires nothing either.
            assert.is_true(result.valid)
            assert.are.equal("RecallTheirPile", State.players.player2.banish[1])
            assert.are.equal(0, fires)

            _G.CARD_DB["RecallTheirPile"] = nil
            Spells.DEFINITIONS["RecallTheirPile"] = nil
            if Spells._resolvers then
                Spells._resolvers["test_their_pile_marker"] = nil
            end
        end)

        -- Phase 2H-43 (Bug A fix): the resolver must drive the physical
        -- discard→banish movement of the TTS card. Engine state alone leaves
        -- the card visually in the discard pile (no capture_spell_drop fires
        -- on recall, so the on_spell_resolved listener can't move it).
        it("calls Bridge.move_card_from_discard_to_banish(from_player, card_name)", function()
            _G.CARD_DB["RecallPhysSpell"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
            Spells.DEFINITIONS["RecallPhysSpell"] = { effect = "test_phys_marker" }
            if Spells._resolvers then
                Spells._resolvers["test_phys_marker"] = function() end
            end

            local bridge_calls = {}
            local saved = Bridge.move_card_from_discard_to_banish
            Bridge.move_card_from_discard_to_banish = function(from_player, card_name)
                table.insert(bridge_calls, { from_player = from_player, card_name = card_name })
            end

            State.players.player2.discard = { "RecallPhysSpell" }
            local uid = make_unit({
                unit_id = "recaller_phys",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Spell Recall", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Spell Recall", { "RecallPhysSpell", "player2" }, function(r)
                result = r
            end)

            assert.is_true(result.valid)
            assert.are.equal(1, #bridge_calls)
            assert.are.equal("player2", bridge_calls[1].from_player)
            assert.are.equal("RecallPhysSpell", bridge_calls[1].card_name)

            Bridge.move_card_from_discard_to_banish = saved
            _G.CARD_DB["RecallPhysSpell"] = nil
            Spells.DEFINITIONS["RecallPhysSpell"] = nil
            if Spells._resolvers then
                Spells._resolvers["test_phys_marker"] = nil
            end
        end)

        -- =====================================================
        -- Spell Immunity (game_rules.md:530) on a RECALLED spell.
        --
        -- Spell Recall dispatches Spells._resolvers[def.effect] directly, so
        -- the gate that lives inside Spells.play_spell never ran at all: a
        -- Ring of Time bearer recalling Twin Flames at a Spell-Immune unit
        -- measured State.pending_decision == nil and the victim at 28 of 30
        -- health. No prompt was ever raised, through a fully wired seat flow
        -- (Phases._action_skill -> _prompt_skill_discard_spell ->
        -- _prompt_recall_spell_target -> APSkills.use_skill).
        --
        -- The gate is MIRRORED here rather than routed through play_spell:
        -- play_spell would double-fire on_spell_played/on_spell_resolved
        -- (this resolver fires them itself), re-run can_play_spell against a
        -- card that is in a DISCARD not a hand, spend echo, and burn the
        -- activation's one-channel slot.
        --
        -- These specs never set State._decision_auto_resolver — they drive
        -- the real single decision slot and assert the REACTION.
        -- =====================================================
        describe("Spell Immunity gate", function()
            local function make_immune(opts)
                opts.skills = { { name = "Spell Immunity", level = 1 } }
                return make_unit(opts)
            end

            local function recaller(id)
                local uid = make_unit({
                    unit_id = id,
                    owner = "player1",
                    position = { 0, 1, 0 },
                    skills = { { name = "Spell Recall", level = 1 } },
                })
                activate(uid)
                return uid
            end

            it("raises the prompt at the DEFENDER's seat for a recalled channel", function()
                State.players.player1.discard = { "Twin Flames" }
                local victim = make_immune({
                    unit_id = "si_rc_v1",
                    owner = "player2",
                    max_health = 30,
                    position = { 4, 1, 0 },
                })
                local uid = recaller("si_rc_c1")

                local result
                APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1", { victim } }, function(r)
                    result = r
                end)

                assert.is_nil(result, "the cast must suspend, not complete, while the defender decides")
                assert.is_table(State.pending_decision)
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal("Twin Flames", State.pending_decision.context.spell_name)
                assert.are.equal("player2", State.pending_decision.player_key, "prompt belongs to the defender")
                assert.are.equal(victim, State.pending_decision.unit_id)

                State.resolve_decision({ ignore = false })
            end)

            it("deals no damage when the recalled spell is ignored", function()
                State.players.player1.discard = { "Twin Flames" }
                local victim = make_immune({
                    unit_id = "si_rc_v2",
                    owner = "player2",
                    max_health = 30,
                    position = { 4, 1, 0 },
                })
                local uid = recaller("si_rc_c2")

                local result
                APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1", { victim } }, function(r)
                    result = r
                end)
                State.resolve_decision({ ignore = true })

                assert.are.equal(30, State.units[victim].health, "the measured repro left this at 28")
                assert.is_true(result.valid)
                assert.are.same({ "Twin Flames" }, State.players.player1.banish, "the spell was still recalled")
            end)

            it("still resolves normally when the defender declines to ignore", function()
                State.players.player1.discard = { "Twin Flames" }
                local victim = make_immune({
                    unit_id = "si_rc_v3",
                    owner = "player2",
                    max_health = 30,
                    position = { 4, 1, 0 },
                })
                local uid = recaller("si_rc_c3")

                APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1", { victim } }, function() end)

                -- Asserted before resolving so this cannot pass through the
                -- wrong door: with no gate at all the damage lands anyway and
                -- resolve_decision on an empty slot is a no-op.
                assert.are.equal("spell_immunity", State.pending_decision.type)
                State.resolve_decision({ ignore = false })

                assert.are.equal(28, State.units[victim].health)
            end)

            it("holds the banish tail until the immunity prompt is answered", function()
                State.players.player1.discard = { "Twin Flames" }
                local victim = make_immune({
                    unit_id = "si_rc_v4",
                    owner = "player2",
                    max_health = 30,
                    position = { 4, 1, 0 },
                })
                local uid = recaller("si_rc_c4")

                local resolved_events = {}
                Events.on("on_spell_resolved", function(d)
                    table.insert(resolved_events, d)
                end, { source = "spec_recall_si_resolved" })
                local bridge_calls = 0
                local saved = Bridge.move_card_from_discard_to_banish
                Bridge.move_card_from_discard_to_banish = function()
                    bridge_calls = bridge_calls + 1
                end

                local result
                APSkills.use_skill(uid, "Spell Recall", { "Twin Flames", "player1", { victim } }, function(r)
                    result = r
                end)

                -- Parked on the DEFENDER's prompt. A straight-line tail would
                -- banish the card and hand control back to the UI driver here,
                -- which re-prompts the CASTER on top of a decision the
                -- defender has not answered — the S17 single-slot soft-lock,
                -- and the same ownership defect fixed in spell_plunder.
                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(0, #resolved_events, "on_spell_resolved must not fire mid-prompt")
                assert.are.equal(0, #State.players.player1.banish)
                assert.are.equal(0, bridge_calls, "the physical card must not move mid-prompt")
                assert.is_nil(result, "APSkills.use_skill must not complete mid-prompt")

                State.resolve_decision({ ignore = true })

                assert.are.equal(1, #resolved_events)
                assert.are.same({ "Twin Flames" }, State.players.player1.banish)
                assert.are.equal(1, bridge_calls)
                assert.is_true(result.valid)

                Bridge.move_card_from_discard_to_banish = saved
            end)

            it("aborts the WHOLE resolver when a recalled ANCHOR ignores (Corpse Explosion)", function()
                State.players.player1.discard = { "Corpse Explosion" }
                local sacrifice = make_immune({
                    unit_id = "si_rc_anchor",
                    owner = "player1",
                    max_health = 10,
                    position = { 5, 1, 0 },
                })
                local bystander = make_unit({
                    unit_id = "si_rc_bystander",
                    owner = "player2",
                    max_health = 20,
                    position = { 5, 1, 2 },
                })
                local uid = recaller("si_rc_c5")

                local result
                APSkills.use_skill(uid, "Spell Recall", { "Corpse Explosion", "player1", { sacrifice } }, function(r)
                    result = r
                end)

                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal("player1", State.pending_decision.player_key, "the anchor's own seat decides")
                State.resolve_decision({ ignore = true })

                -- game_rules.md:537 — "neither the AoE damage nor the defeat
                -- occurs". Dropping the anchor out of the array is NOT the
                -- same as ignoring the spell.
                assert.is_not_nil(State.units[sacrifice], "the anchor must NOT be defeated")
                assert.are.equal(10, State.units[sacrifice].health)
                assert.are.equal(20, State.units[bystander].health, "no AoE damage")
                -- The spell was still RECALLED: the tail still banishes it.
                assert.is_true(result.valid)
                assert.are.same({ "Corpse Explosion" }, State.players.player1.banish)
            end)

            it("lets the NESTED cast gate a recalled DELEGATING spell (Spell Plunder)", function()
                -- S35 item 6: the plundered card used to be "Unmake", which
                -- passed spell_plunder's deny-list rank gate only because it
                -- carried no rank. Unmake is rank "unique" now (data truthing),
                -- so the fixture is Twin Flames — a genuinely basic channel.
                State.players.player1.discard = { "Spell Plunder" }
                table.insert(State.players.player2.discard, "Twin Flames")
                local victim = make_immune({
                    unit_id = "si_rc_dl",
                    owner = "player2",
                    max_health = 20,
                    position = { 4, 1, 0 },
                })
                local uid = recaller("si_rc_c6")

                local prompts = {}
                State._on_pending_decision = function(d)
                    if d.type == "spell_immunity" then
                        table.insert(prompts, tostring(d.context.spell_name))
                    end
                end

                local result
                local recall_targets = { "Spell Plunder", "player1", { "Twin Flames", victim } }
                APSkills.use_skill(uid, "Spell Recall", recall_targets, function(r)
                    result = r
                end)

                assert.are.equal("spell_immunity", State.pending_decision.type)
                assert.are.equal(
                    "Twin Flames",
                    State.pending_decision.context.spell_name,
                    "the prompt names the spell actually resolving, never the wrapper that replayed it"
                )
                assert.is_nil(result, "the recall tail must wait for the NESTED cast")
                assert.are.equal(0, #State.players.player1.banish)

                State.resolve_decision({ ignore = true })
                State._on_pending_decision = nil

                assert.is_nil(State.pending_decision, "exactly one prompt for one effect")
                assert.are.same({ "Twin Flames" }, prompts)
                assert.are.equal(20, State.units[victim].health)
                assert.is_true(result.valid)
                assert.are.same({ "Spell Plunder" }, State.players.player1.banish)
                assert.are.same({ "Twin Flames" }, State.players.player2.banish, "the plundered card goes to its owner")
            end)

            it("keeps the on_spell_played -> resolver -> on_spell_resolved ordering", function()
                _G.CARD_DB["RecallOrderSpell"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
                Spells.DEFINITIONS["RecallOrderSpell"] = { effect = "test_recall_order" }
                local log = {}
                Spells._resolvers["test_recall_order"] = function()
                    table.insert(log, "resolver")
                end
                Events.on("on_spell_played", function()
                    table.insert(log, "played")
                end, { source = "spec_ro_played" })
                Events.on("on_spell_resolved", function()
                    table.insert(log, "resolved")
                end, { source = "spec_ro_resolved" })

                State.players.player1.discard = { "RecallOrderSpell" }
                local uid = recaller("si_rc_c7")

                local result
                APSkills.use_skill(uid, "Spell Recall", { "RecallOrderSpell", "player1" }, function(r)
                    result = r
                end)

                assert.is_true(result.valid)
                assert.are.same({ "played", "resolver", "resolved" }, log)

                _G.CARD_DB["RecallOrderSpell"] = nil
                Spells.DEFINITIONS["RecallOrderSpell"] = nil
                Spells._resolvers["test_recall_order"] = nil
            end)

            it("waits for an ASYNC resolver's completion before running the tail", function()
                _G.CARD_DB["RecallAsyncSpell"] = { card_type = "channel", rank = "basic", echo_cost = 0 }
                Spells.DEFINITIONS["RecallAsyncSpell"] = { effect = "test_recall_async" }
                local release
                Spells._resolvers["test_recall_async"] = function(_d, _t, _pk, resolver_done)
                    release = resolver_done
                    return true
                end
                local resolved = 0
                Events.on("on_spell_resolved", function()
                    resolved = resolved + 1
                end, { source = "spec_ra_resolved" })

                State.players.player1.discard = { "RecallAsyncSpell" }
                local uid = recaller("si_rc_c8")

                local result
                APSkills.use_skill(uid, "Spell Recall", { "RecallAsyncSpell", "player1" }, function(r)
                    result = r
                end)

                -- Every damage resolver returns true and completes from a
                -- deferred Persist/Protection continuation; a recalled Spell
                -- Plunder completes only when its nested cast does. Without a
                -- completion to hand over, the recall tail ran immediately —
                -- and the resolvers that call resolver_done() BARE threw on
                -- the nil. Measured on the pre-fix code: recalling Shatter
                -- (a basic channel) raised "attempt to call a nil value
                -- (upvalue 'resolver_done')" at spells.lua:1542, and because
                -- the tail never ran the card was left in NEITHER pile —
                -- removed from the discard, never added to the banish.
                assert.is_function(release, "the recall must hand the resolver a completion to own")
                assert.are.equal(0, resolved)
                assert.is_nil(result)
                assert.are.equal(0, #State.players.player1.banish)

                release()
                assert.are.equal(1, resolved)
                assert.is_true(result.valid)
                assert.are.same({ "RecallAsyncSpell" }, State.players.player1.banish)

                release()
                assert.are.equal(1, resolved, "the tail is one-shot guarded (G7)")

                _G.CARD_DB["RecallAsyncSpell"] = nil
                Spells.DEFINITIONS["RecallAsyncSpell"] = nil
                Spells._resolvers["test_recall_async"] = nil
            end)
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Call Spellbound
    -- =========================================================

    -- Fixtures are REAL production CARD_DB entries (see "Fixture Shape Must
    -- Match CARD_DB"). The invented ones this block used to carry
    -- ("Spellbound Golem"/"Spellbound Wisp", flat stats = {acc=,hp=,...}) are
    -- a shape no real card has, which is exactly why the stat bug below stayed
    -- alive for four releases: every assertion passed identically with the bug
    -- present and absent. Real cards used:
    --   Spellbound Gargoyle  unit / basic / Conclave / subtypes {Abomination, Spellbound} / spd 8, hp 8
    --   Arcane Sentinel      unit / basic / Conclave / subtypes {Construct, Spellbound}   / NO speed printed
    --   Uncaged Experiment   unit / basic / faction NULL / subtypes {Beast, Spellbound}
    --   Disgraced Kinship    unit / basic / Legion / subtypes {Fallen}  <- not Spellbound
    describe("Call Spellbound", function()
        -- S292 (ring F28, owner 2026-12-24): playing the card costs its echo; the seat can pay.
        before_each(function()
            State.players.player1.echo = 20
        end)

        ---Record Bridge mirror calls instead of reaching the live table. In
        ---busted Bridge._resolve_deck finds no deck object, so the REAL
        ---take_deck_card_to_hand reports failure and the resolver's repair path
        ---undoes the hand insert -- correct behaviour, but it makes the happy
        ---path untestable without a stub.
        local function stub_bridge(take_succeeds)
            local calls = {}
            Bridge.take_deck_card_to_hand = function(pk, card_name, cb)
                table.insert(calls, { "take", pk, card_name })
                if cb then
                    cb(take_succeeds, take_succeeds and nil or "no deck object")
                end
            end
            Bridge.shuffle_deck = function(pk)
                table.insert(calls, { "shuffle", pk })
            end
            return calls
        end

        ---Deploy-branch twin of stub_bridge (S24 Stage D review).
        ---
        ---The deploy branch no longer routes its card through
        ---Phases._mirror_deck_card_to_battlefield (deck -> hand zone -> timed
        ---retries onto the DISCARD PILE). That detour was a FOURTH summon
        ---mechanism, it bound nothing, and it parked the card on the discard
        ---while the unit it belongs to was alive on the battlefield -- a player
        ---reading the table saw a card that had "been in the discard the whole
        ---time it was in play", and any physical-discard scan (this file's own
        ---Necromancy card bind, Back for More) could pick it up while it was
        ---still deployed. The card now goes where every other summoned unit's
        ---card goes: the owner's deployed-card area, bound via card_guid.
        local function stub_bridge_deploy(take_succeeds)
            local calls = {}
            Bridge.take_card_to_deployed_area = function(pk, card_name, source, cb)
                table.insert(calls, { "take", pk, card_name, source })
                if cb then
                    cb(take_succeeds, take_succeeds and "CARD_CALLED" or nil, take_succeeds and source or "no copy")
                end
            end
            Bridge.shuffle_deck = function(pk)
                table.insert(calls, { "shuffle", pk })
            end
            return calls
        end

        it("deploys Spellbound unit from deck", function()
            State.players.player1.deck = { "Footman", "Spellbound Gargoyle", "Tarok Beast" }

            local uid = make_unit({
                unit_id = "caller",
                owner = "player1",
                position = { 5, 1, 5 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local deployed_event
            Events.on("on_unit_deployed", function(d)
                deployed_event = d
            end)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_not_nil(deployed_event)
            assert.are.equal("Spellbound Gargoyle", deployed_event.card_name)
            assert.are.equal("call_spellbound", deployed_event.source)
            assert.is_not_nil(deployed_event.position)
            -- Deck should be shuffled (only 2 cards remain)
            assert.are.equal(2, #State.players.player1.deck)
        end)

        -- B2': the resolver read `card.stats.hp` and assigned the RAW CARD_DB
        -- table as unit.stats. Real entries nest stats as
        -- {accuracy, power_hit, power_graze, range, speed, defense, health},
        -- so `.hp` was always nil -> every called unit got the 5-HP fallback,
        -- and `.acc/.pow/.rng/.def` were all nil. Bridge._map_card_stats is the
        -- one canonical mapper.
        it("maps real CARD_DB stats through Bridge._map_card_stats, not the 5-HP fallback", function()
            State.players.player1.deck = { "Spellbound Gargoyle" }
            local uid = make_unit({
                unit_id = "caller_stats",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            local new_unit = State.units[result.unit_id]
            assert.is_not_nil(new_unit)
            assert.are.equal(8, new_unit.health)
            assert.are.equal(8, new_unit.max_health)
            assert.are.equal(8, new_unit.stats.spd)
            assert.are.equal(1, new_unit.stats.acc)
            assert.are.equal("3/1", new_unit.stats.pow)
            assert.are.equal(12, new_unit.stats.def)
        end)

        -- G5: two unit cards print NO speed, and nil IS the "cannot move"
        -- sentinel Movement.validate_move gates on. Arcane Sentinel is in Call
        -- Spellbound's legal pool, so this path must not default it.
        it("preserves Arcane Sentinel's nil speed (the stationary sentinel)", function()
            State.players.player1.deck = { "Arcane Sentinel" }
            local uid = make_unit({
                unit_id = "caller_sentinel",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Arcane Sentinel", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_nil(State.units[result.unit_id].stats.spd)
        end)

        -- B3': `skills = card.skills` aliased the shared CARD_DB table, so any
        -- later mutation of unit.skills (Fevered Surge does exactly that) would
        -- corrupt the card database for every other copy of the card.
        it("deep-copies the card's skills instead of aliasing the CARD_DB table", function()
            State.players.player1.deck = { "Spellbound Gargoyle" }
            local uid = make_unit({
                unit_id = "caller_skills",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            local new_unit = State.units[result.unit_id]
            assert.are_not.equal(CARD_DB["Spellbound Gargoyle"].skills, new_unit.skills)
            assert.are.equal(2, #new_unit.skills)
            table.insert(new_unit.skills, { name = "Injected", level = 9 })
            assert.are.equal(2, #CARD_DB["Spellbound Gargoyle"].skills)
        end)

        -- The pool is NOT faction-scoped: Uncaged Experiment has faction null.
        it("accepts a Spellbound card with a null faction (Uncaged Experiment)", function()
            State.players.player1.deck = { "Uncaged Experiment" }
            local uid = make_unit({
                unit_id = "caller_nullfaction",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Uncaged Experiment", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
        end)

        it("adds to hand from deck, revealing it and mirroring take-then-shuffle", function()
            local calls = stub_bridge(true)
            State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }
            State.players.player1.hand = {}

            local uid = make_unit({
                unit_id = "caller2",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "hand" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("Spellbound Gargoyle", State.players.player1.hand[1])
            -- Physical mirror: take BEFORE shuffle (Bridge.shuffle_deck resyncs
            -- the logical deck FROM the physical one, so the order matters).
            assert.are.equal(2, #calls)
            assert.are.equal("take", calls[1][1])
            assert.are.equal("Spellbound Gargoyle", calls[1][3])
            assert.are.equal("shuffle", calls[2][1])
        end)

        -- Template failure repair (legacies.lua:499-553): on a failed physical
        -- take the card is still in the physical deck, so the logical hand
        -- insert must be undone and the card bottomed -- otherwise the logical
        -- game holds a card the physical table never handed over.
        it("repairs the desync when the physical take fails", function()
            local calls = stub_bridge(false)
            State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }
            State.players.player1.hand = {}

            local uid = make_unit({
                unit_id = "caller_repair",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "hand" }, function() end)
            assert.are.equal(0, #State.players.player1.hand, "hand insert rolled back")
            local back_in_deck = false
            for _, c in ipairs(State.players.player1.deck) do
                if c == "Spellbound Gargoyle" then
                    back_in_deck = true
                end
            end
            assert.is_true(back_in_deck, "card put back on the deck")
            assert.are.equal("shuffle", calls[2][1], "shuffle still runs after the repair")
        end)

        -- HIGH #2. The DEPLOY branch used to run NEITHER bridge helper, on the
        -- reasoning that no primitive moves a card from the deck to the
        -- deployed-card area and that Bridge.shuffle_deck's physical->logical
        -- resync would put the called card back. Both premises were true and the
        -- conclusion was still wrong: Phases._shuffle_deck (logical-only
        -- Fisher-Yates) ran on BOTH branches, so the physical deck kept the card
        -- AND its original order while the logical deck lost the card AND was
        -- reshuffled. Measured on the pre-fix code, seeded 8-card deck:
        --   physical: Footman, Bone Shard, Spellbound Gargoyle, Tarok Beast, ...
        --   logical : Footman, Stitched Corpse, Fleshripper, Great Shield, ...
        --   Bridge.shuffle_deck calls: 0   first divergence at index 2
        -- Bridge.draw_card pops the logical top and takes the PHYSICAL top, so
        -- every later draw handed the player a card the engine had not drawn.
        it("runs the physical deck mirror on the deploy branch, take before shuffle", function()
            local calls = stub_bridge_deploy(true)
            State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }

            local uid = make_unit({
                unit_id = "caller_mirror",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function() end)
            assert.are.equal(2, #calls)
            assert.are.equal("take", calls[1][1])
            assert.are.equal("Spellbound Gargoyle", calls[1][3])
            -- Ordering is load-bearing: Bridge.shuffle_deck rebuilds the logical
            -- deck FROM the physical one, so shuffling first would re-add the card.
            assert.are.equal("shuffle", calls[2][1])
        end)

        -- S24 Stage D review. The deploy branch is the third implementation of
        -- the summon idiom and was the only one that bound no card at all. It
        -- also used a mechanism of its own -- Phases._mirror_deck_card_to_battlefield,
        -- deck -> hand zone -> timed discard_hand_card_by_name retries -- which
        -- left the card face-up on the DISCARD PILE while its unit was alive on
        -- the battlefield. Two consequences, both visible at the table: a player
        -- reading the discard sees a card that was never discarded, and any scan
        -- of the PHYSICAL discard (Necromancy's own card bind above, Back for
        -- More) can pull it while the unit is still deployed. The card now goes
        -- to the owner's deployed-card area, exactly where Bridge.place_unit and
        -- Spells._deploy_unit put theirs.
        it("binds the called unit's card into the deployed-card area, not the discard pile", function()
            local calls = stub_bridge_deploy(true)
            local discarded = {}
            Bridge.discard_hand_card_by_name = function(pk, card_name)
                table.insert(discarded, { pk, card_name })
                return true
            end
            local hand_takes = 0
            Bridge.take_deck_card_to_hand = function(_pk, _card_name, cb)
                hand_takes = hand_takes + 1
                if cb then
                    cb(true)
                end
            end
            State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }

            local uid = make_unit({
                unit_id = "caller_cardbind",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal("CARD_CALLED", State.units[result.unit_id].card_guid)
            -- `source` is a HARD restriction: the logical copy came out of the
            -- DECK (Phases._remove_from_deck just took it), and a fallback into
            -- the hand would steal a duplicate the player is holding.
            assert.are.equal("deck", calls[1][4])
            -- The hand-zone detour is gone with it: no take-to-hand, no
            -- discard-pile park, no Wait.time retries.
            assert.are.equal(0, hand_takes, "the card never transits the hand zone")
            assert.are.same({}, discarded, "and never lands on the discard pile")
        end)

        -- End-to-end on the divergence itself, with a physical deck that really
        -- loses the card and a shuffle that really resyncs from it (the shape
        -- Bridge.shuffle_deck has against a live table). Pre-fix, the logical deck
        -- was a reshuffled 7-card list and the physical one still held all 8.
        it("leaves the logical and physical decks in agreement after a deploy", function()
            local physical = {
                "Footman",
                "Bone Shard",
                "Spellbound Gargoyle",
                "Tarok Beast",
                "Stitched Corpse",
                "Fleshripper",
                "Great Shield",
                "Disgraced Kinship",
            }
            State.players.player1.deck = {}
            for _, c in ipairs(physical) do
                table.insert(State.players.player1.deck, c)
            end

            Bridge.take_card_to_deployed_area = function(_pk, card_name, _source, cb)
                for i, c in ipairs(physical) do
                    if c == card_name then
                        -- takeObject removes from the container synchronously;
                        -- only the spawn callback is late.
                        table.remove(physical, i)
                        cb(true, "CARD_AGREE", "deck")
                        return
                    end
                end
                cb(false, nil, "not in deck")
            end
            Bridge.shuffle_deck = function(pk)
                -- What the real one does: physical shuffle, then
                -- _resync_logical_deck_from_physical REPLACES the logical deck.
                local out = {}
                for _, c in ipairs(physical) do
                    table.insert(out, c)
                end
                State.players[pk].deck = out
            end

            local uid = make_unit({
                unit_id = "caller_agree",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(7, #physical, "the card left the PHYSICAL deck")
            assert.are.same(physical, State.players.player1.deck, "logical deck matches physical, card for card")
            for _, c in ipairs(State.players.player1.deck) do
                assert.are_not.equal("Spellbound Gargoyle", c, "and the deployed card is in neither")
            end
        end)

        -- Failure path. The physical take can fail (no deck object, unreadable
        -- contents) AFTER the unit is already on the battlefield and its
        -- on_unit_deployed has fired -- nothing can un-summon it. Bridge.shuffle_deck
        -- then resyncs the card back into the LOGICAL deck, which would leave the
        -- engine holding a card that is simultaneously a unit on the table; the
        -- occurrence reconcile drops that re-added copy.
        it("does not re-add the deployed card to the logical deck when the physical take fails", function()
            local physical = { "Footman", "Spellbound Gargoyle", "Tarok Beast" }
            State.players.player1.deck = { "Footman", "Spellbound Gargoyle", "Tarok Beast" }

            Bridge.take_card_to_deployed_area = function(_pk, _card_name, _source, cb)
                cb(false, nil, "no deck object")
            end
            Bridge.shuffle_deck = function(pk)
                local out = {}
                for _, c in ipairs(physical) do
                    table.insert(out, c)
                end
                State.players[pk].deck = out
            end

            local uid = make_unit({
                unit_id = "caller_takefail",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_not_nil(State.units[result.unit_id], "the unit is on the battlefield")
            for _, c in ipairs(State.players.player1.deck) do
                assert.are_not.equal("Spellbound Gargoyle", c, "no phantom copy back in the deck")
            end
            assert.are.equal(2, #State.players.player1.deck)
        end)

        -- Guarded terminal (G1): the mirror is reachable from a skill resolver
        -- running inside a decision callback under a continuations drain, so a
        -- faulting Bridge must not strand the resolver's own callback.
        it("still completes the deploy when the physical mirror throws", function()
            Bridge.take_card_to_deployed_area = function()
                error("simulated TTS fault")
            end
            State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }

            local uid = make_unit({
                unit_id = "caller_mirrorthrow",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            assert.has_no.errors(function()
                APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                    result = r
                end)
            end)
            assert.is_not_nil(result, "callback still reached")
            assert.is_true(result.valid)
            assert.is_not_nil(State.units[result.unit_id])
        end)

        it("rejects non-Spellbound card", function()
            State.players.player1.deck = { "Disgraced Kinship" }

            local uid = make_unit({
                unit_id = "caller3",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Disgraced Kinship", "deploy" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("Spellbound", result.reason)
            assert.are.equal(1, #State.players.player1.deck, "rejected card stays in the deck")
        end)

        -- The resolver had no card_type check at all, so a Spellbound card
        -- that isn't a unit would have been "deployed" as a State.units entry.
        it("rejects deploying a Spellbound card that is not a unit, leaving the deck intact", function()
            _G.CARD_DB["Spellbound Sigil"] = {
                card_type = "channel",
                rank = "basic",
                subtypes = { "Spellbound" },
            }
            State.players.player1.deck = { "Spellbound Sigil" }

            local uid = make_unit({
                unit_id = "caller_nonunit",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Sigil", "deploy" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("unit", result.reason)
            assert.are.equal(1, #State.players.player1.deck)
            _G.CARD_DB["Spellbound Sigil"] = nil
        end)

        -- A3 (S22 carry-over): same class of bug as Necromancy — the
        -- resolver's default deploy spot is `unit.position[1] + 1`, which
        -- crashes once the caster's position is the keyed {x=,y=,z=} shape a
        -- forced move leaves behind.
        it("deploys at the fallback spot even when the caster's position is keyed (post-force-move shape)", function()
            State.players.player1.deck = { "Footman", "Spellbound Gargoyle", "Tarok Beast" }

            local uid = make_unit({
                unit_id = "caller4",
                owner = "player1",
                position = { 5, 1, 5 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)
            -- Simulate a force-moved caster: Movement.clamp_to_bounds used to
            -- leave this keyed shape on unit.position.
            State.units[uid].position = { x = 5, y = 1, z = 5 }

            local deployed_event
            Events.on("on_unit_deployed", function(d)
                deployed_event = d
            end)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.is_not_nil(deployed_event)
            -- 5 + 1.75; see the Necromancy twin for why the old `+1` was an
            -- overlap rather than a touch.
            assert.are.equal(6.75, State.units[deployed_event.unit_id].position[1])
            assert.are.equal(5, State.units[deployed_event.unit_id].position[3])
        end)

        -- Same placement contract as Necromancy: an explicit targets[3] spot is a
        -- REQUEST, not a command -- it goes through the same clamp, and an
        -- illegal one falls back to the ring search rather than dropping a
        -- collider on top of an occupied square.
        it("clamps an explicit deploy position that overlaps an existing unit", function()
            State.players.player1.deck = { "Spellbound Gargoyle" }
            local uid = make_unit({
                unit_id = "caller_explicit",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            local squatter = make_unit({
                unit_id = "caller_squatter",
                owner = "player1",
                position = { 4, 1, 0 },
            })
            activate(uid)

            local result
            local targets = { "Spellbound Gargoyle", "deploy", { 4, 1, 0 } }
            APSkills.use_skill(uid, "Call Spellbound", targets, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            local pos = State.units[result.unit_id].position
            local dx, dz = pos[1] - 4, pos[3] - 0
            assert.is_true(
                math.sqrt(dx * dx + dz * dz) - 1.5 >= -0.001,
                "the summon must not land inside the squatter's base"
            )
            assert.is_not_nil(State.units[squatter], "and the squatter is untouched")
        end)

        it("keeps a called unit at the battlefield edge fully in bounds", function()
            State.players.player1.deck = { "Spellbound Gargoyle" }
            local uid = make_unit({
                unit_id = "caller_edge",
                owner = "player1",
                position = { 14.2, 1, -14.2 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_true(result.valid)
            local pos = State.units[result.unit_id].position
            local b = Config.BATTLEFIELD_BOUNDS
            assert.is_true(pos[1] + 0.75 <= b.max_x + 0.001)
            assert.is_true(pos[3] - 0.75 >= b.min_z - 0.001)
        end)

        -- Deliberate no-space verdict: reject BEFORE Phases._remove_from_deck, so
        -- the card stays in the deck and the AP comes back.
        it("rejects the deploy (card kept in deck) when the caster is boxed in", function()
            State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }
            local uid = make_unit({
                unit_id = "caller_boxed",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            local ring = 0
            for _, r in ipairs({ 1.5 + 0.25, 1.5 + 0.6, 1.5 + 1.0 }) do
                for _, dir in ipairs({
                    { 1, 0 },
                    { 0.7071, 0.7071 },
                    { 0, 1 },
                    { -0.7071, 0.7071 },
                    { -1, 0 },
                    { -0.7071, -0.7071 },
                    { 0, -1 },
                    { 0.7071, -0.7071 },
                }) do
                    ring = ring + 1
                    make_unit({
                        unit_id = "caller_wall_" .. ring,
                        owner = "player1",
                        position = { dir[1] * r, 1, dir[2] * r },
                    })
                end
            end
            activate(uid)

            local result
            APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("no legal space", result.reason)
            assert.are.equal(2, #State.players.player1.deck, "card never left the deck")
        end)

        -- Ordering pin, same as Necromancy's: the summoned entry is built
        -- BEFORE Phases._remove_from_deck, so a fault in the build cannot
        -- swallow the card.
        it("does not consume the deck card when building the unit faults", function()
            Bridge._map_card_stats = function()
                error("simulated stat-mapper fault")
            end
            State.players.player1.deck = { "Spellbound Gargoyle", "Footman" }
            local uid = make_unit({
                unit_id = "caller_buildfault",
                owner = "player1",
                position = { 0, 1, 0 },
                skills = { { name = "Call Spellbound", level = 1 } },
            })
            activate(uid)

            pcall(function()
                APSkills.use_skill(uid, "Call Spellbound", { "Spellbound Gargoyle", "deploy" }, function() end)
            end)
            local still_in_deck = false
            for _, c in ipairs(State.players.player1.deck) do
                if c == "Spellbound Gargoyle" then
                    still_in_deck = true
                end
            end
            assert.is_true(still_in_deck, "card must not vanish")
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Fang of the Damned (relic)
    -- =========================================================

    describe("Fang of the Damned", function()
        it("self-damage + attack + heal on hit", function()
            Combat._die_override = 15
            local uid = make_unit({
                unit_id = "fang_bearer",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 },
                attachments = { "Fang of the Damned" },
            })
            local enemy_id = make_unit({
                unit_id = "fang_target",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            Actions.use_fang(uid, enemy_id, "melee", function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- Self: 20 - 3 = 17, then +5 on hit = 20 (capped at max_health=20)
            -- Actually: 20 - 3 = 17, then recover 5 = 22 capped to 20
            assert.are.equal(20, State.units[uid].health)
            -- Enemy: hit → pow_hit 4, so damage = 4
            assert.are.equal(16, State.units[enemy_id].health)
        end)

        it("once per activation cap", function()
            Combat._die_override = 15
            local uid = make_unit({
                unit_id = "fang_bearer2",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 },
                attachments = { "Fang of the Damned" },
            })
            make_unit({
                unit_id = "fang_target2",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
            })
            activate(uid)

            Actions.use_fang(uid, "fang_target2", "melee", function() end)

            local result
            Actions.use_fang(uid, "fang_target2", "melee", function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("already used", result.reason)
        end)

        it("no heal on graze", function()
            Combat._die_override = 1 -- crit graze
            local uid = make_unit({
                unit_id = "fang_bearer3",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 },
                attachments = { "Fang of the Damned" },
            })
            make_unit({
                unit_id = "fang_target3",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            Actions.use_fang(uid, "fang_target3", "melee", function() end)
            -- Self: 20 - 3 = 17, crit graze (not hit), no heal
            assert.are.equal(17, State.units[uid].health)
        end)

        it("ranged path: hits a distant target through the ranged pipeline", function()
            Combat._die_override = 15
            local uid = make_unit({
                unit_id = "fang_bearer_ranged",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 10, spd = 4, def = 3, hp = 20 },
                attachments = { "Fang of the Damned" },
            })
            local enemy_id = make_unit({
                unit_id = "fang_target_ranged",
                owner = "player2",
                max_health = 20,
                position = { 5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            Actions.use_fang(uid, enemy_id, "ranged", function(r)
                result = r
            end)
            assert.is_true(result.valid)
            -- Self: 20 - 3 = 17, then +5 on hit = 20 (capped)
            assert.are.equal(20, State.units[uid].health)
            -- Enemy: ranged hit → pow_hit 4, damage 4
            assert.are.equal(16, State.units[enemy_id].health)
        end)

        it("rejects invalid attack_type", function()
            local uid = make_unit({
                unit_id = "fang_bearer_invalid",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 },
                attachments = { "Fang of the Damned" },
            })
            make_unit({
                unit_id = "fang_target_invalid",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
            })
            activate(uid)

            local result
            Actions.use_fang(uid, "fang_target_invalid", "spell", function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("attack_type", result.reason)
        end)

        it("triggers Counterattack retaliation from the target", function()
            -- Bearer attacks via Fang; target has Counterattack and should
            -- retaliate, dealing damage back to the bearer. Phase 2H-36
            -- regression: use_fang fired on_attack_resolved but never drained
            -- data.retaliators, so Counterattack appended a retaliator that
            -- nobody ever resolved.
            Combat._die_override = 15
            Combat._die_override_persist = true
            local uid = make_unit({
                unit_id = "fang_bearer_ret",
                owner = "player1",
                max_health = 30,
                health = 20,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 30 },
                attachments = { "Fang of the Damned" },
            })
            make_unit({
                unit_id = "fang_target_counter",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 10, pow = "6/3", rng = 0, spd = 4, def = 10, hp = 20 },
                skills = { { name = "Counterattack", level = 1 } },
            })
            activate(uid)

            local result
            Actions.use_fang(uid, "fang_target_counter", "melee", function(r)
                result = r
            end)

            Combat._die_override_persist = false

            assert.is_true(result.valid)
            -- Bearer HP: 20 - 3 (self) + 5 (heal on hit) = 22, then
            -- retaliation hits for 6 → 16. We assert the retaliation actually
            -- landed: bearer must be below the pre-retaliation total of 22.
            assert.is_truthy(State.units[uid], "bearer should not be removed by tested damages")
            assert.is_true(
                State.units[uid].health < 22,
                "expected Counterattack retaliation to damage bearer; got HP=" .. tostring(State.units[uid].health)
            )
        end)

        it("rejects when bearer health <= 3 (would self-kill)", function()
            local uid = make_unit({
                unit_id = "fang_low_hp",
                owner = "player1",
                max_health = 20,
                health = 3,
                position = { 0, 1, 0 },
                stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 20 },
                attachments = { "Fang of the Damned" },
            })
            make_unit({
                unit_id = "fang_low_hp_target",
                owner = "player2",
                max_health = 20,
                position = { 0.5, 1, 0 },
                stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 10, hp = 20 },
            })
            activate(uid)

            local result
            Actions.use_fang(uid, "fang_low_hp_target", "melee", function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("health", result.reason)
            -- HP must remain unchanged — no self-damage applied when refused.
            assert.are.equal(3, State.units[uid].health)
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Spelleater Mask (relic)
    -- =========================================================

    describe("Spelleater Mask", function()
        it("discards spell + recovers 5 health", function()
            local uid = make_unit({
                unit_id = "spelleater_bearer",
                owner = "player1",
                max_health = 20,
                health = 10,
                position = { 0, 1, 0 },
                attachments = { "Spelleater Mask" },
            })
            State.players.player1.hand = { "Twin Flames", "Healing Light" }
            activate(uid)

            local result
            Actions.use_spelleater(uid, "Twin Flames", function(r)
                result = r
            end)
            assert.is_true(result.valid)
            assert.are.equal(15, State.units[uid].health)
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("Healing Light", State.players.player1.hand[1])
        end)

        it("rejects non-spell card", function()
            _G.CARD_DB["Regular Attachment"] = { card_type = "attachment", rank = "basic" }
            local uid = make_unit({
                unit_id = "spelleater2",
                owner = "player1",
                max_health = 20,
                position = { 0, 1, 0 },
                attachments = { "Spelleater Mask" },
            })
            State.players.player1.hand = { "Regular Attachment" }
            activate(uid)

            local result
            Actions.use_spelleater(uid, "Regular Attachment", function(r)
                result = r
            end)
            assert.is_false(result.valid)
        end)

        it("once per activation cap", function()
            local uid = make_unit({
                unit_id = "spelleater3",
                owner = "player1",
                max_health = 20,
                health = 5,
                position = { 0, 1, 0 },
                attachments = { "Spelleater Mask" },
            })
            State.players.player1.hand = { "Twin Flames", "Healing Light" }
            activate(uid)

            Actions.use_spelleater(uid, "Twin Flames", function() end)

            local result
            Actions.use_spelleater(uid, "Healing Light", function(r)
                result = r
            end)
            assert.is_false(result.valid)
            assert.matches("already used", result.reason)
        end)
    end)

    -- =========================================================
    -- Phase 2E-3: Trapjaw Chain (relic passive)
    -- =========================================================

    describe("Trapjaw Chain", function()
        it("deals 3 damage when pulled enemy ends engaged", function()
            _G.CARD_DB["Trapjaw Chain"] = {
                card_type = "relic",
                skills = { { name = "Pull", level = 6 }, { name = "Range", level = 6 } },
            }
            local uid = make_unit({
                unit_id = "trapjaw_bearer",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
            })
            EffectRegistry.equip_attachment(uid, "Trapjaw Chain")
            local enemy_id = make_unit({
                unit_id = "pulled_enemy",
                owner = "player2",
                max_health = 10,
                position = { 0.5, 1, 0 }, -- within engagement range
            })
            -- Update engagement so they're registered as engaged
            Engagement.update()
            -- Simulate pull move resolved
            Events.fire("on_move_resolved", {
                unit_id = enemy_id,
                destination = { 0.5, 1, 0 },
                forced = true,
                force_type = "pull",
                -- S69 S2b fixture amendment: Trapjaw bites only on a pull BY ITS BEARER
                -- that makes the enemy BECOME engaged ("...by being pulled by it").
                -- The one production pull (templates.lua's Pull skill, via
                -- Movement.force_pull) always names the puller and the pre-slide
                -- engagement; a payload without them can no longer occur.
                puller_id = uid,
                was_engaged_with_puller = false,
            })
            -- Enemy should take 3 damage from Trapjaw
            assert.are.equal(7, State.units[enemy_id].health)
        end)

        it("does not trigger on non-pull movement", function()
            _G.CARD_DB["Trapjaw Chain"] = {
                card_type = "relic",
                skills = { { name = "Pull", level = 6 } },
            }
            local uid = make_unit({
                unit_id = "trapjaw_bearer2",
                owner = "player1",
                max_health = 10,
                position = { 0, 1, 0 },
            })
            EffectRegistry.equip_attachment(uid, "Trapjaw Chain")
            local enemy_id = make_unit({
                unit_id = "pushed_enemy",
                owner = "player2",
                max_health = 10,
                position = { 0.5, 1, 0 },
            })
            -- Regular move (not forced/pull)
            Events.fire("on_move_resolved", {
                unit_id = enemy_id,
                destination = { 0.5, 1, 0 },
            })
            assert.are.equal(10, State.units[enemy_id].health)
        end)

        -- S24 Stage 5, STEP 2 free rider. Trapjaw's tick had the identical shape
        -- to the Hazardous move tick — 3-arg apply_damage + 2-arg process_defeat
        -- inside an on_move_resolved handler — so it had the identical gap: the
        -- pulled enemy is a NON-active unit (it is being yanked during someone
        -- else's activation), i.e. exactly the unit that could still pay Persist's
        -- exhaust cost, and it never got the chance. Now dual-mode: defer onto
        -- data.continuations when the emitter offers one, inline otherwise.
        describe("continuations channel (Stage 5 STEP 2)", function()
            local function equip_trapjaw(bearer_pos)
                _G.CARD_DB["Trapjaw Chain"] = {
                    card_type = "relic",
                    skills = { { name = "Pull", level = 6 }, { name = "Range", level = 6 } },
                }
                local uid = make_unit({
                    unit_id = "trap_bearer",
                    owner = "player1",
                    max_health = 10,
                    position = bearer_pos or { 0, 1, 0 },
                })
                EffectRegistry.equip_attachment(uid, "Trapjaw Chain")
                return uid
            end

            local function pull_payload(enemy_id)
                return {
                    unit_id = enemy_id,
                    destination = { 0.5, 1, 0 },
                    forced = true,
                    force_type = "pull",
                    -- S69 S2b fixture amendment: Trapjaw bites only on a pull BY
                    -- ITS BEARER that makes the enemy BECOME engaged. The one
                    -- production pull (templates.lua's Pull skill, via
                    -- Movement.force_pull) always names both; a payload without
                    -- them can no longer occur.
                    puller_id = "trap_bearer",
                    was_engaged_with_puller = false,
                    continuations = {},
                }
            end

            it("queues instead of damaging inline when the emitter offers a continuations table", function()
                equip_trapjaw()
                local enemy_id = make_unit({
                    unit_id = "trap_target",
                    owner = "player2",
                    max_health = 10,
                    position = { 0.5, 1, 0 },
                })
                Engagement.update()

                local payload = pull_payload(enemy_id)
                Events.fire("on_move_resolved", payload)

                assert.are.equal(1, #payload.continuations)
                assert.are.equal(10, State.units[enemy_id].health, "no damage before the emitter drains")
            end)

            it("applies the 3 damage once the emitter drains the queue", function()
                equip_trapjaw()
                local enemy_id = make_unit({
                    unit_id = "trap_target",
                    owner = "player2",
                    max_health = 10,
                    position = { 0.5, 1, 0 },
                })
                Engagement.update()

                local payload = pull_payload(enemy_id)
                Events.fire("on_move_resolved", payload)

                local drained = false
                Events.drain_continuations(payload.continuations, function()
                    drained = true
                end)
                assert.is_true(drained)
                assert.are.equal(7, State.units[enemy_id].health)
            end)

            it("keeps the synchronous path when the emitter offers no continuations table", function()
                equip_trapjaw()
                local enemy_id = make_unit({
                    unit_id = "trap_target",
                    owner = "player2",
                    max_health = 10,
                    position = { 0.5, 1, 0 },
                })
                Engagement.update()

                local payload = {
                    unit_id = enemy_id,
                    destination = { 0.5, 1, 0 },
                    forced = true,
                    force_type = "pull",
                    -- S69 S2b fixture amendment (see pull_payload above).
                    puller_id = "trap_bearer",
                    was_engaged_with_puller = false,
                }
                Events.fire("on_move_resolved", payload)

                assert.is_nil(payload.continuations, "the sync path must not invent a queue")
                assert.are.equal(7, State.units[enemy_id].health, "damage lands inline, exactly as before")
            end)

            it("runs the defeat through the drain and credits the bearer as killer", function()
                local bearer = equip_trapjaw()
                local enemy_id = make_unit({
                    unit_id = "trap_target",
                    owner = "player2",
                    health = 3,
                    max_health = 10,
                    position = { 0.5, 1, 0 },
                })
                Engagement.update()

                local killer
                Events.on("on_unit_defeated", function(data)
                    killer = data.killer_id
                end)

                local payload = pull_payload(enemy_id)
                Events.fire("on_move_resolved", payload)
                assert.is_not_nil(State.units[enemy_id], "nothing resolves before the drain")

                local drained = false
                Events.drain_continuations(payload.continuations, function()
                    drained = true
                end)
                assert.is_true(drained)
                assert.is_nil(State.units[enemy_id])
                assert.are.equal(bearer, killer, "the Trapjaw bearer keeps the kill credit")
            end)

            -- ASSERT THE REACTION, NOT THE DAMAGE. The pulled unit is not the
            -- active one, so it is still refreshed and CAN pay Persist's cost.
            it("raises the pulled unit's Persist prompt on a lethal queued tick", function()
                equip_trapjaw()
                local enemy_id = make_unit({
                    unit_id = "trap_target",
                    owner = "player2",
                    health = 3,
                    max_health = 10,
                    position = { 0.5, 1, 0 },
                    skills = { { name = "Persist", level = 1 } },
                })
                Engagement.update()

                local payload = pull_payload(enemy_id)
                Events.fire("on_move_resolved", payload)
                assert.is_nil(State.pending_decision, "nothing may prompt before the emitter drains")

                local drained = false
                Events.drain_continuations(payload.continuations, function()
                    drained = true
                end)

                assert.is_not_nil(State.pending_decision, "the lethal trap tick must reach Persist")
                assert.are.equal("persist", State.pending_decision.type)
                assert.are.equal("player2", State.pending_decision.player_key)
                assert.is_false(drained, "the drain must wait on the prompt")

                State.resolve_decision({ persist = true })

                assert.is_true(drained)
                assert.are.equal(1, State.units[enemy_id].health)
                assert.is_true(State.units[enemy_id].exhausted)
            end)

            it("does not queue when the pulled unit ends outside engagement", function()
                equip_trapjaw()
                local enemy_id = make_unit({
                    unit_id = "trap_target",
                    owner = "player2",
                    max_health = 10,
                    position = { 50, 1, 50 },
                })
                Engagement.update()

                local payload = pull_payload(enemy_id)
                Events.fire("on_move_resolved", payload)
                assert.are.equal(0, #payload.continuations)
                assert.are.equal(10, State.units[enemy_id].health)
            end)
        end)
    end)
end)
