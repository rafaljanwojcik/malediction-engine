-- S53 Stage 1 -- CA-28 (ranged half) + CA-29: the printed card is the null sentinel.
--
-- game_rules.md §5 + FAQ: a stat printed "–" (null) can NEVER be used and no
-- effect can alter it; a stat printed 0 CAN be raised by an effect (the Range
-- skill on Hunter's Bow: +1 RNG per level, the bow grants Range 3).
--
-- Production collapses a missing CARD_DB range/accuracy/power to 0 in
-- Bridge._map_card_stats, so unit.stats.rng is the NUMBER 0 for Discordant
-- Voice / Paxos Gorehorn / Shriekers / Totem / Penitent. The fixtures below
-- give exactly that (rng = 0) with the REAL card_name, so only the printed
-- card (CARD_DB[card_name].stats) can tell a null from a 0.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    if Spells and Spells.reset then
        Spells.reset()
    end
    if SpellsSwift and SpellsSwift.reset then
        SpellsSwift.reset()
    end
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = 20
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

---Bridge-shaped stats (engine keys). Bridge._map_card_stats collapses a
---printed-null range/accuracy/power to 0, but passes speed through with NO
---default (`spd = s.speed`): a card that prints no SPD (Primal Totem) gets
---spd = nil. So spd follows the printed card when `card_name` is in CARD_DB
---with a stats table, and defaults to 6 only for a card the DB does not know.
---@param o table|nil overrides
---@param card_name string|nil
local function stats(o, card_name)
    o = o or {}
    local card = card_name and _G.CARD_DB[card_name]
    local spd = o.spd
    if spd == nil then
        if card and type(card.stats) == "table" then
            spd = card.stats.speed
        else
            spd = 6
        end
    end
    return {
        acc = o.acc or 1,
        pow = o.pow or "3/1",
        rng = o.rng or 0,
        spd = spd,
        def = o.def or 10,
        hp = o.hp or 20,
    }
end

---@param id string
---@param owner string
---@param pos table
---@param opts table|nil { stats, skills, card_name }
local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        max_health = 20,
        health = 20,
        stats = opts.stats or stats(nil, opts.card_name),
        skills = opts.skills or {},
        attachments = {},
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Equip Hunter's Bow the production way (EffectRegistry.equip_attachment).
local function bow(id)
    local ok, reason = EffectRegistry.equip_attachment(id, "Hunter's Bow")
    assert.is_true(ok, "fixture: the bow must equip: " .. tostring(reason))
    assert.are.equal(3, EffectRegistry.has_skill(id, "Range"), "fixture: the bow grants Range 3")
end

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

---A at the origin, FOE 2.5" rim away on +x (beyond 1" melee, inside 3" bow).
local FOE_POS = { 4, 1, 0 }

local function assert_foe_geometry(id)
    assert.is_false(Movement.is_within(id, "FOE", Config.MELEE_RANGE), "PRECONDITION: beyond melee")
    assert.is_true(Movement.is_within(id, "FOE", 3), "PRECONDITION: inside the bow's 3 inches")
    assert.is_false(Movement.is_within(id, "FOE", 2), "PRECONDITION: outside 2 inches")
end

local function ranged_entries(targets)
    local n = 0
    for _, t in ipairs(targets) do
        if t.attack_type == "ranged" then
            n = n + 1
        end
    end
    return n
end

---Wrap Events.fire_pipeline: count on_compute_stat calls for one stat; call through.
local function spy_compute(stat_name)
    local spy = { calls = 0 }
    local orig = Events.fire_pipeline
    Events.fire_pipeline = function(event, payload, ...)
        if event == "on_compute_stat" and type(payload) == "table" and payload.stat_name == stat_name then
            spy.calls = spy.calls + 1
        end
        return orig(event, payload, ...)
    end
    spy.restore = function()
        Events.fire_pipeline = orig
    end
    return spy
end

describe("S53 CA-28: a printed-null RNG can never make a ranged attack", function()
    before_each(function()
        reset_all()
    end)

    it("(a) Discordant Voice wearing Hunter's Bow at 2.5 inches: every door refuses", function()
        unit("DV", "player1", { 0, 1, 0 }, { card_name = "Discordant Voice" })
        unit("FOE", "player2", FOE_POS)
        bow("DV")
        assert_foe_geometry("DV")

        local r = Combat.validate_ranged_attack("DV", "FOE")
        assert.is_false(r.valid)
        assert.are.equal("unit has no ranged stats", r.reason)

        assert.are.equal(0, ranged_entries(Phases._get_valid_attack_targets("DV")), "the picker offers no ranged entry")

        open_activation("DV")
        local got
        Actions.perform_attack("DV", "FOE", "ranged", function(res)
            got = res
        end)
        assert.is_false(got and got.valid)
        assert.are.equal("unit has no ranged stats", got.reason)
        assert.are.equal(2, State.current_activation.ap, "the AP is refunded")
        assert.are.equal(20, State.units.FOE.health)
    end)

    it("(c) control: Armored Revenant (prints range 0) wearing the bow CAN shoot at 2.5 inches", function()
        unit("AR", "player1", { 0, 1, 0 }, { card_name = "Armored Revenant" })
        unit("FOE", "player2", FOE_POS)
        bow("AR")
        assert_foe_geometry("AR")

        assert.are.equal(3, Combat.effective_stat("AR", "rng"), "0 + Range 3")
        assert.is_true(Combat.validate_ranged_attack("AR", "FOE").valid)
        assert.are.equal(1, ranged_entries(Phases._get_valid_attack_targets("AR")), "the picker offers it")
    end)

    it("(g) the two reasons are distinct: null vs zero, both without a bow", function()
        unit("DV", "player1", { 0, 1, 0 }, { card_name = "Discordant Voice" })
        unit("AR", "player1", { 0, 1, 8 }, { card_name = "Armored Revenant" })
        unit("FOE", "player2", FOE_POS)
        assert.are.equal("unit has no ranged stats", Combat.validate_ranged_attack("DV", "FOE").reason)
        assert.are.equal("no ranged capability", Combat.validate_ranged_attack("AR", "FOE").reason)
    end)

    it("(g2) null ACC / POW alone also bar a ranged attack (Shriekers, with a buffed rng)", function()
        -- Shriekers prints no range, no accuracy, no power. has_ranged_stats
        -- needs all three; pin the acc/pow terms with fixture cards that null
        -- exactly one of them and print a positive range.
        local fixtures = {
            ["S53 No Acc"] = { name = "S53 No Acc", card_type = "unit", stats = { range = 6, power_hit = 3 } },
            ["S53 No Pow"] = { name = "S53 No Pow", card_type = "unit", stats = { range = 6, accuracy = 2 } },
            ["S53 All"] = { name = "S53 All", card_type = "unit", stats = { range = 6, accuracy = 2, power_hit = 3 } },
        }
        for name, card in pairs(fixtures) do
            _G.CARD_DB[name] = card
        end
        finally(function()
            for name in pairs(fixtures) do
                _G.CARD_DB[name] = nil
            end
        end)
        unit("NOACC", "player1", { 0, 1, 0 }, { card_name = "S53 No Acc", stats = stats({ rng = 6 }) })
        -- All three sit inside 6" of FOE, so the ONLY thing between NOACC /
        -- NOPOW and a valid shot is the null term under test (controls below).
        unit("NOPOW", "player1", { 0, 1, 3 }, { card_name = "S53 No Pow", stats = stats({ rng = 6 }) })
        unit("ALL", "player1", { 0, 1, -3 }, { card_name = "S53 All", stats = stats({ rng = 6 }) })
        unit("FOE", "player2", FOE_POS)
        for _, id in ipairs({ "NOACC", "NOPOW", "ALL" }) do
            assert.is_true(Movement.is_within(id, "FOE", 6), "PRECONDITION: " .. id .. " is inside 6 inches")
        end
        assert.are.equal("unit has no ranged stats", Combat.validate_ranged_attack("NOACC", "FOE").reason)
        assert.are.equal("unit has no ranged stats", Combat.validate_ranged_attack("NOPOW", "FOE").reason)
        assert.is_true(Combat.validate_ranged_attack("ALL", "FOE").valid)
        assert.is_false(Combat.has_ranged_stats("NOACC"))
        assert.is_false(Combat.has_ranged_stats("NOPOW"))
        assert.is_true(Combat.has_ranged_stats("ALL"))

        -- Controls: print the missing stat on the SAME fixture and the SAME
        -- unit at the SAME spot becomes valid -- the null term was the only gate.
        fixtures["S53 No Acc"].stats.accuracy = 2
        fixtures["S53 No Pow"].stats.power_hit = 3
        assert.is_true(Combat.validate_ranged_attack("NOACC", "FOE").valid)
        assert.is_true(Combat.validate_ranged_attack("NOPOW", "FOE").valid)
    end)

    it("(h) the skill picker: Overwhelm on Discordant Voice wearing the bow offers no target", function()
        unit("DV", "player1", { 0, 1, 0 }, { card_name = "Discordant Voice" })
        unit("AR", "player1", { 0, 1, 8 }, { card_name = "Armored Revenant" })
        unit("FOE", "player2", FOE_POS)
        bow("DV")
        local def = APSkills.DEFINITIONS["Overwhelm"]
        assert.are.equal("overwhelm", def and def.effect, "PRECONDITION: Overwhelm is a ranged-combat skill")
        assert.are.same({}, Phases._get_valid_skill_targets("DV", "Overwhelm", def))
    end)
end)

describe("S53 CA-29: no effect alters a printed-null stat", function()
    before_each(function()
        reset_all()
    end)

    it("(b) Primal Totem with Range 3: effective rng is 0 and on_compute_stat never fires for rng", function()
        unit("PT", "player1", { 0, 1, 0 }, {
            card_name = "Primal Totem",
            stats = stats({ acc = 0, pow = "0/0" }, "Primal Totem"),
            skills = { { name = "Range", level = 3 } },
        })
        assert.are.equal(3, EffectRegistry.has_skill("PT", "Range"), "PRECONDITION")
        local spy = spy_compute("rng")
        local v = Combat.effective_stat("PT", "rng")
        spy.restore()
        assert.are.equal(0, v)
        assert.are.equal(0, spy.calls, "the pipeline is not consulted for a null stat")
    end)

    it("(b2) the bow on Discordant Voice: effective rng 0; acc/pow (printed) still run the pipeline", function()
        unit("DV", "player1", { 0, 1, 0 }, { card_name = "Discordant Voice" })
        bow("DV")
        assert.are.equal(0, Combat.effective_stat("DV", "rng"))
        local spy = spy_compute("acc")
        Combat.effective_stat("DV", "acc")
        spy.restore()
        assert.are.equal(1, spy.calls, "a printed stat still fires on_compute_stat")
    end)

    it("(e) not judged null: a card_name outside CARD_DB, and a CARD_DB entry with no stats table", function()
        unit("SX", "player1", { 0, 1, 0 }, { card_name = "SOLDIER_X", skills = { { name = "Range", level = 3 } } })
        assert.is_nil(_G.CARD_DB["SOLDIER_X"], "PRECONDITION")
        assert.are.equal(3, Combat.effective_stat("SX", "rng"))
        assert.is_false(Combat.printed_stat_is_null("SX", "rng"))

        _G.CARD_DB["__fixture_no_stats"] = { name = "__fixture_no_stats", card_type = "unit" }
        finally(function()
            _G.CARD_DB["__fixture_no_stats"] = nil
        end)
        unit("NS", "player1", { 0, 1, 8 }, {
            card_name = "__fixture_no_stats",
            skills = { { name = "Range", level = 3 } },
        })
        local got = {
            null = Combat.printed_stat_is_null("NS", "rng"),
            rng = Combat.effective_stat("NS", "rng"),
            melee = Combat.has_melee_stats("NS"),
            ranged = Combat.has_ranged_stats("NS"),
        }
        _G.CARD_DB["__fixture_no_stats"] = nil
        assert.is_false(got.null)
        assert.are.equal(3, got.rng)
        assert.is_true(got.melee)
        assert.is_true(got.ranged)
    end)

    it("printed_stat_is_null: the name map, the virtual stat and unknown names", function()
        unit("DV", "player1", { 0, 1, 0 }, { card_name = "Discordant Voice" })
        unit("PT", "player1", { 0, 1, 8 }, { card_name = "Primal Totem" })
        assert.is_true(Combat.printed_stat_is_null("DV", "rng"))
        assert.is_false(Combat.printed_stat_is_null("DV", "acc"))
        assert.is_false(Combat.printed_stat_is_null("DV", "pow_hit"))
        assert.is_false(Combat.printed_stat_is_null("DV", "pow_graze"))
        assert.is_false(Combat.printed_stat_is_null("DV", "spd"))
        assert.is_false(Combat.printed_stat_is_null("DV", "def"))
        assert.is_false(Combat.printed_stat_is_null("DV", "hp"))
        assert.is_true(Combat.printed_stat_is_null("PT", "acc"))
        assert.is_true(Combat.printed_stat_is_null("PT", "pow_hit"))
        assert.is_true(Combat.printed_stat_is_null("PT", "pow_graze"))
        assert.is_true(Combat.printed_stat_is_null("PT", "spd"))
        assert.is_false(Combat.printed_stat_is_null("PT", "def"))
        assert.is_false(Combat.printed_stat_is_null("PT", "hp"))
        assert.is_false(Combat.printed_stat_is_null("PT", "pow_mod"), "the virtual stat")
        assert.is_false(Combat.printed_stat_is_null("PT", "bonus_damage"), "an unknown name")
        assert.is_false(Combat.printed_stat_is_null("PT", "nonsense"), "an unknown name")
        assert.is_false(Combat.printed_stat_is_null("NOBODY", "rng"))
    end)

    it("(d) Counterattack: a null-RNG defender wearing the bow retaliates at melee range only", function()
        local function fixture(card_name)
            reset_all()
            unit("FOE", "player1", { 0, 1, 0 }, { stats = stats({ rng = 6, acc = 0, pow = "1/0" }) })
            unit("DEF", "player2", { 4, 1, 0 }, {
                card_name = card_name,
                stats = stats({ def = 30 }, card_name),
                skills = { { name = "Counterattack", level = 1 } },
            })
            bow("DEF")
            Engagement.update()
            open_activation("FOE")
            local log = {}
            local orig = Combat.resolve_retaliation
            Combat.resolve_retaliation = function(r, t, cb, kind)
                table.insert(log, { retaliator = r, kind = kind })
                return orig(r, t, cb, kind)
            end
            Actions.perform_attack("FOE", "DEF", "ranged", function() end)
            Combat.resolve_retaliation = orig
            return log
        end

        -- Discordant Voice: defender_rng resolves to 0 -> melee range (1") ->
        -- the attacker 2.5" away is out of reach, no retaliation.
        local dv = fixture("Discordant Voice")
        assert.are.equal(0, Combat.effective_stat("DEF", "rng"), "defender_rng resolved as 0")
        assert.are.equal(0, #dv, "the null-RNG defender cannot counter at range")

        -- S121: the bow's +3 RNG no longer extends a retaliation either.
        -- S121: July 2026 RB p13 "Retaliation is a melee attack that is performed as a reaction to certain actions
        -- performed by engaged enemies."; RB p27 "Retaliation: A reactive melee attack." The January ranged-defender-
        -- at-its-RNG clause has no July source.
        local ar = fixture("Armored Revenant")
        assert.are.equal(3, Combat.effective_stat("DEF", "rng"))
        assert.are.equal(0, #ar, "a retaliation is a melee attack: 1 inch, whatever the RNG")
    end)
end)

describe("S53: has_melee_stats is pinned (R-S52-6 unchanged)", function()
    before_each(function()
        reset_all()
    end)

    it("(f) Shriekers false, Armored Revenant true, a non-CARD_DB name true, a missing unit false", function()
        unit("SH", "player1", { 0, 1, 0 }, { card_name = "Murder of Shriekers" })
        unit("AR", "player1", { 0, 1, 4 }, { card_name = "Armored Revenant" })
        unit("SX", "player1", { 0, 1, 8 }, { card_name = "SOLDIER_X" })
        assert.is_false(Combat.has_melee_stats("SH"))
        assert.is_true(Combat.has_melee_stats("AR"))
        assert.is_true(Combat.has_melee_stats("SX"))
        assert.is_false(Combat.has_melee_stats("NOBODY"))
        assert.is_false(Combat.has_ranged_stats("SH"))
        assert.is_true(Combat.has_ranged_stats("AR"))
        assert.is_true(Combat.has_ranged_stats("SX"))
        assert.is_false(Combat.has_ranged_stats("NOBODY"))
    end)
end)

describe("S53 fix round 1", function()
    before_each(function()
        reset_all()
    end)

    it("F1. an explicit '-' in unit.stats is null: same vocabulary as a printed null", function()
        -- Not in CARD_DB, so only unit.stats can say "null". Production never
        -- emits "-" (the bridge maps to numbers); fixtures do.
        unit("DASH", "player1", { 0, 1, 0 }, {
            card_name = "S53 Dash",
            stats = { acc = 1, pow = "-", rng = "-", spd = 6, def = 10, hp = 20 },
            skills = { { name = "Range", level = 3 } },
        })
        unit("FOE", "player2", FOE_POS)
        assert.is_nil(_G.CARD_DB["S53 Dash"], "PRECONDITION")
        assert.is_true(Combat.printed_stat_is_null("DASH", "rng"))
        assert.is_true(Combat.printed_stat_is_null("DASH", "pow_hit"))
        assert.is_true(Combat.printed_stat_is_null("DASH", "pow_graze"))
        assert.is_false(Combat.printed_stat_is_null("DASH", "acc"))
        assert.is_false(Combat.has_ranged_stats("DASH"))
        assert.is_false(Combat.has_melee_stats("DASH"))
        assert.are.equal("unit has no ranged stats", Combat.validate_ranged_attack("DASH", "FOE").reason)
        local spy = spy_compute("rng")
        assert.are.equal(0, Combat.effective_stat("DASH", "rng"))
        spy.restore()
        assert.are.equal(0, spy.calls, "a '-' stat is never handed to the pipeline")
    end)

    it("F3. pow_graze maps to power_graze, not power_hit", function()
        _G.CARD_DB["S53 No Graze"] = {
            name = "S53 No Graze",
            card_type = "unit",
            stats = { accuracy = 1, power_hit = 3, range = 0 },
        }
        finally(function()
            _G.CARD_DB["S53 No Graze"] = nil
        end)
        unit("NG", "player1", { 0, 1, 0 }, { card_name = "S53 No Graze" })
        assert.is_true(Combat.printed_stat_is_null("NG", "pow_graze"))
        assert.is_false(Combat.printed_stat_is_null("NG", "pow_hit"))
    end)

    it("FR2. def maps to defense and hp maps to health (each nulled alone, and both printed)", function()
        local all = { accuracy = 1, defense = 8, health = 8, power_hit = 3, power_graze = 1, range = 0, speed = 5 }
        local function without(key)
            local s = {}
            for k, v in pairs(all) do
                if k ~= key then
                    s[k] = v
                end
            end
            return s
        end
        local fixtures = {
            ["S53 No Def"] = { name = "S53 No Def", card_type = "unit", stats = without("defense") },
            ["S53 No HP"] = { name = "S53 No HP", card_type = "unit", stats = without("health") },
            ["S53 Def HP"] = { name = "S53 Def HP", card_type = "unit", stats = without(nil) },
        }
        for name, card in pairs(fixtures) do
            _G.CARD_DB[name] = card
        end
        finally(function()
            for name in pairs(fixtures) do
                _G.CARD_DB[name] = nil
            end
        end)
        unit("ND", "player1", { 0, 1, 0 }, { card_name = "S53 No Def" })
        unit("NH", "player1", { 0, 1, 4 }, { card_name = "S53 No HP" })
        unit("BOTH", "player1", { 0, 1, 8 }, { card_name = "S53 Def HP" })
        assert.is_true(Combat.printed_stat_is_null("ND", "def"))
        assert.is_false(Combat.printed_stat_is_null("ND", "hp"))
        assert.is_true(Combat.printed_stat_is_null("NH", "hp"))
        assert.is_false(Combat.printed_stat_is_null("NH", "def"))
        assert.is_false(Combat.printed_stat_is_null("BOTH", "def"))
        assert.is_false(Combat.printed_stat_is_null("BOTH", "hp"))
    end)

    it("F4. ranged_eligibility on a missing unit: unit not found", function()
        assert.are.same({ valid = false, reason = "unit not found" }, Combat.ranged_eligibility("NOBODY"))
    end)

    it("F2. Deadly Shot reads the EFFECTIVE rng: a printed-0 unit with the bow gets it within 1.5 inches", function()
        unit("AR", "player1", { 0, 1, 0 }, {
            card_name = "Armored Revenant",
            skills = { { name = "Deadly Shot", level = 1 } },
        })
        unit("NEAR", "player2", { 2.5, 1, 0 })
        unit("FAR", "player2", { 0, 1, 3.5 })
        bow("AR")
        assert.is_true(Movement.is_within("AR", "NEAR", 1.5), "PRECONDITION: NEAR inside half of 3")
        assert.is_false(Movement.is_within("AR", "FAR", 1.5), "PRECONDITION: FAR outside half of 3")
        assert.is_true(Movement.is_within("AR", "FAR", 3), "PRECONDITION: FAR inside the bow's 3")
        local near = { attack_type = "ranged", attacker_id = "AR", defender_id = "NEAR" }
        local far = { attack_type = "ranged", attacker_id = "AR", defender_id = "FAR" }
        -- Ranged Expert 1 (the bow) always; Deadly Shot 1 only within rng/2.
        assert.are.equal(2, Combat.effective_stat("AR", "pow_mod", near), "Ranged Expert 1 + Deadly Shot 1")
        assert.are.equal(1, Combat.effective_stat("AR", "pow_mod", far), "Ranged Expert 1 only")
    end)

    it("F7a. Heal's range_stat: a printed-null RNG has no Heal target at all", function()
        unit("PT", "player1", { 0, 1, 0 }, {
            card_name = "Primal Totem",
            skills = { { name = "Heal", level = 1 } },
        })
        unit("ADJ", "player1", { 2, 1, 0 })
        open_activation("PT")
        assert.is_true(Movement.is_within("PT", "ADJ", 1), "PRECONDITION: ADJ is adjacent")
        assert.is_false(APSkills.is_valid_target("PT", "Heal", "ADJ"), "null RNG: no Heal target, however close")
        assert.are.same({}, Phases._get_valid_skill_targets("PT", "Heal", APSkills.DEFINITIONS["Heal"]))
    end)

    -- AMENDED S123 (owner ruling 2026-11-15): Heal reads "An ally nearby or
    -- within RNG", so a printed-0 RNG reaches NEARBY (1"), not the old 6"
    -- fallback. The example asserted the 6" fallback; it now asserts 1".
    it('F7b. Heal\'s range_stat: a printed-0 RNG reaches nearby (1"), not 6" (owner ruling 2026-11-15)', function()
        unit("AR", "player1", { 0, 1, 20 }, {
            card_name = "Armored Revenant",
            skills = { { name = "Heal", level = 1 } },
        })
        unit("IN1", "player1", { 2, 1, 20 })
        unit("IN6", "player1", { 6, 1, 20 })
        open_activation("AR")
        assert.is_true(Movement.is_within("AR", "IN1", 1), "PRECONDITION")
        assert.is_false(Movement.is_within("AR", "IN6", 1), "PRECONDITION")
        assert.is_true(Movement.is_within("AR", "IN6", 6), "PRECONDITION")
        assert.is_true(APSkills.is_valid_target("AR", "Heal", "IN1"), "printed 0: nearby")
        assert.is_false(APSkills.is_valid_target("AR", "Heal", "IN6"), "no 6-inch fallback")
    end)
end)
