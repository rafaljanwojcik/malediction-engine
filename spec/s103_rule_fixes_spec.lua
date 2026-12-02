-- S103 rule fixes, spec-first. Every unit is a REAL CARD_DB row.
--
--   R1  Distract: "Whenever a hit would be scored against this unit or a NEARBY
--       ally" -- nearby is within 1", rim to rim (game_rules.md "Nearby").
--       The handler measured 6".
--   R2  Protection: "absorb damage that would be dealt to a NEARBY ally" --
--       the Templates.DEFINITIONS range was 6. Martyr's Vexillum prints its own
--       "within 3 inches" and keeps it.
--   R3  Phasing: "Whenever a graze is scored against this unit, it prevents the
--       damage." A Tempest Scepter path attack and the Divine Retribution free
--       attack are attacks that score a graze, but their damage reached the
--       pipeline with no source_context.attack_result, so Phasing never saw it.
--   R4  Entrap the Mind: "choose a non-Seeker enemy" -- the picker painted the
--       enemy Seeker (the fix lives in effects/spells.lua; see the pending).
--
-- Geometry: bridge is loaded, so Movement.is_within is rim to rim and every
-- standee with no live object reads the 0.75" fallback radius. Two bases whose
-- centres are D apart are (D - 1.5)" apart rim to rim.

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
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1, Resistance 1, ACC 2, RNG 8
local GUARDIAN = "Gateway Guardian" -- Protection 2
local HERALD = "Herald of Salvation" -- Protection 3
local CUSTODIAN = "Brighthold Custodian" -- Distract
local SHRIEKERS = "Murder of Shriekers" -- Phasing 1, DEF 12, HP 6
local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2, melee
local VEXILLUM = "Martyr's Vexillum" -- absorb for an ally "within 3 inches"
local POLINORE = "Polinore, Prime Archivist" -- a Seeker

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

---A unit built from its REAL CARD_DB row: stats and printed skills.
local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function equip(uid, card)
    local ok, why = EffectRegistry.equip_attachment(uid, card)
    assert(ok, "equip " .. card .. " failed: " .. tostring(why))
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

---Fire the pre-damage pipeline the way Combat.apply_damage does and return how
---many reactions queued onto its continuations, recording their decision types.
local function queued(target_id, amount, source_context)
    local payload = Events.fire_pipeline("on_damage_about_to_be_dealt", {
        target_id = target_id,
        amount = amount,
        original_amount = amount,
        source_context = source_context,
        continuations = {},
    })
    return #payload.continuations
end

local function has_skill(card_name, skill, level)
    for _, s in ipairs(CARD_DB[card_name].skills or {}) do
        if s.name == skill and (level == nil or s.level == level) then
            return true
        end
    end
    return false
end

-- ===========================================================================
describe("S103 R1 -- Distract reaches a NEARBY ally only (1 inch, rim to rim)", function()
    local HIT = { attack_result = "hit" }

    it("the fixture is the real card", function()
        assert.is_true(has_skill(CUSTODIAN, "Distract"))
    end)

    it("an ally 0.9 inch away (rim) is covered", function()
        card_unit("cu", "player1", { 0, 1, 0 }, CUSTODIAN)
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        assert.are.equal(1, queued("al", 4, HIT))
    end)

    it("an ally exactly 1 inch away (rim) is covered", function()
        card_unit("cu", "player1", { 0, 1, 0 }, CUSTODIAN)
        card_unit("al", "player1", { 2.5, 1, 0 }, RAIDER)
        assert.are.equal(1, queued("al", 4, HIT))
    end)

    it("an ally 1.1 inches away (rim) is NOT covered", function()
        card_unit("cu", "player1", { 0, 1, 0 }, CUSTODIAN)
        card_unit("al", "player1", { 2.6, 1, 0 }, RAIDER)
        assert.are.equal(0, queued("al", 4, HIT))
    end)

    it("an ally 4 inches away (inside the old 6) is NOT covered", function()
        card_unit("cu", "player1", { 0, 1, 0 }, CUSTODIAN)
        card_unit("al", "player1", { 5.5, 1, 0 }, RAIDER)
        assert.are.equal(0, queued("al", 4, HIT))
    end)

    it("siblings: the bearer itself is covered at any range; an enemy and a graze never are", function()
        card_unit("cu", "player1", { 0, 1, 0 }, CUSTODIAN)
        card_unit("en", "player2", { 2.4, 1, 0 }, RAIDER)
        assert.are.equal(1, queued("cu", 4, HIT), "the bearer")
        assert.are.equal(0, queued("en", 4, HIT), "an enemy")
        card_unit("al", "player1", { 0, 1, 2.4 }, RAIDER)
        assert.are.equal(0, queued("al", 2, { attack_result = "graze" }), "a graze is not a hit")
    end)
end)

-- ===========================================================================
describe("S103 R2 -- Protection absorbs for a NEARBY ally only; Vexillum keeps 3 inches", function()
    it("the fixtures are the real cards, levels 1-3", function()
        assert.is_true(has_skill(SHIELDMAGE, "Protection", 1))
        assert.is_true(has_skill(GUARDIAN, "Protection", 2))
        assert.is_true(has_skill(HERALD, "Protection", 3))
    end)

    for _, row in ipairs({ { SHIELDMAGE, 1 }, { GUARDIAN, 2 }, { HERALD, 3 } }) do
        local name, lvl = row[1], row[2]
        it(name .. " (Protection " .. lvl .. "): 0.9 and 1.0 inch covered, 1.1 and 4 inches not", function()
            card_unit("pr", "player1", { 0, 1, 0 }, name)
            card_unit("a1", "player1", { 2.4, 1, 0 }, RAIDER)
            card_unit("a2", "player1", { 0, 1, 2.5 }, RAIDER)
            card_unit("a3", "player1", { -2.6, 1, 0 }, RAIDER)
            card_unit("a4", "player1", { 0, 1, -5.5 }, RAIDER)
            assert.are.equal(1, queued("a1", 4), "0.9 inch")
            assert.are.equal(1, queued("a2", 4), "1.0 inch")
            assert.are.equal(0, queued("a3", 4), "1.1 inches")
            assert.are.equal(0, queued("a4", 4), "4 inches (inside the old 6)")
        end)
    end

    it("end to end: a nearby ally's damage is absorbed by the Shieldmage", function()
        State._decision_auto_resolver = function()
            return { absorb = true }
        end
        card_unit("pr", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("al", "player1", { 2.4, 1, 0 }, RAIDER)
        local pr0, al0 = State.units.pr.health, State.units.al.health
        Combat.apply_damage("al", 4, nil, function() end)
        -- S126: the Shieldmage's own Resistance 1 reduces what it absorbs (July
        -- 2026 FAQ p34, PROTECTION + RESISTANCE: "If a unit with Protection
        -- also has Resistance, does it reduce the damage it absorbs? A: Yes.").
        assert.are.equal(pr0 - 3, State.units.pr.health)
        assert.are.equal(al0, State.units.al.health)
    end)

    it("end to end: an ally 2 inches away takes its own damage (no prompt)", function()
        local asked = false
        State._decision_auto_resolver = function()
            asked = true
            return { absorb = true }
        end
        card_unit("pr", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("al", "player1", { 3.5, 1, 0 }, RAIDER)
        local pr0, al0 = State.units.pr.health, State.units.al.health
        Combat.apply_damage("al", 4, nil, function() end)
        assert.is_false(asked)
        assert.are.equal(pr0, State.units.pr.health)
        assert.are.equal(al0 - 4, State.units.al.health)
    end)

    it("sibling: an enemy is never protected", function()
        card_unit("pr", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("en", "player2", { 2.4, 1, 0 }, RAIDER)
        assert.are.equal(0, queued("en", 4))
    end)

    it("sibling: Martyr's Vexillum keeps its printed 3 inches (2.9 covered, 3.1 not)", function()
        assert.is_truthy(string.find(CARD_DB[VEXILLUM].ability_text, "within 3 inches", 1, true))
        -- equip_attachment arms the relic's legacy handler itself
        -- (EffectRegistry._ensure_relic_legacies); a second Legacies.register
        -- would queue the absorb twice.
        card_unit("vx", "player1", { 0, 1, 0 }, RAIDER)
        equip("vx", VEXILLUM)
        card_unit("a1", "player1", { 4.4, 1, 0 }, RAIDER)
        card_unit("a2", "player1", { -4.6, 1, 0 }, RAIDER)
        assert.are.equal(1, queued("a1", 4), "2.9 inches")
        assert.are.equal(0, queued("a2", 4), "3.1 inches")
    end)
end)

-- ===========================================================================
describe("S103 R3 -- Phasing prevents a graze scored by a free attack", function()
    it("the fixture is the real card", function()
        assert.is_true(has_skill(SHRIEKERS, "Phasing"))
    end)

    local function tempest(die_value)
        card_unit("sm", "player1", { 0, 1, 0 }, SHIELDMAGE)
        card_unit("ph", "player2", { 4, 1, 0 }, SHRIEKERS)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER)
        equip("sm", "Tempest Scepter")
        activate("sm")
        State._decision_auto_resolver = function()
            return {}
        end
        die(die_value)
        local res
        Actions.perform_attack("sm", "en", "ranged", function(r)
            res = r
        end)
        assert.is_truthy(res and res.valid, "the attack validated")
    end

    it("a Tempest Scepter path attack that GRAZES the Phasing unit deals nothing", function()
        tempest(5) -- 5 + 2 = 7 vs DEF 12: a graze
        assert.are.equal(6, State.units.ph.health)
    end)

    it("sibling: a Tempest path attack that HITS the Phasing unit still deals its damage", function()
        tempest(15) -- 15 + 2 = 17 vs DEF 12: a hit, POW 3
        assert.is_true(State.units.ph.health < 6)
    end)

    it("sibling: a Tempest path critical graze (natural 1) still deals 1", function()
        tempest(1)
        assert.are.equal(5, State.units.ph.health)
    end)

    it("a Divine Retribution free attack that GRAZES a Phasing unit deals nothing", function()
        Legacies.register("player2", "Divine Retribution")
        card_unit("dr", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("ph", "player1", { 1.6, 1, 0 }, SHRIEKERS)
        State._decision_auto_resolver = function(entry)
            if entry.type == "divine_retribution" then
                return { attack = true }
            end
            return {}
        end
        die(5) -- 5 + 2 = 7 vs DEF 12: a graze
        Events.fire("on_damage_prevented", {
            target_id = "dr",
            original_amount = 4,
            source = "attack",
            source_unit_id = "ph",
        })
        assert.are.equal(6, State.units.ph.health)
    end)

    it("sibling: a Divine Retribution free attack that HITS a Phasing unit still lands", function()
        Legacies.register("player2", "Divine Retribution")
        card_unit("dr", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("ph", "player1", { 1.6, 1, 0 }, SHRIEKERS)
        State._decision_auto_resolver = function(entry)
            if entry.type == "divine_retribution" then
                return { attack = true }
            end
            return {}
        end
        die(15)
        Events.fire("on_damage_prevented", {
            target_id = "dr",
            original_amount = 4,
            source = "attack",
            source_unit_id = "ph",
        })
        assert.are.equal(2, State.units.ph.health, "POW 4 hit")
    end)
end)

-- ===========================================================================
describe("S103 R4 -- Entrap the Mind never offers a Seeker", function()
    it("the resolver already refuses a Seeker (the scripted door)", function()
        card_unit("cst", "player1", { 0, 1, -12 }, RAIDER)
        card_unit("po", "player2", { 0, 1, 0 }, POLINORE)
        activate("cst")
        assert.are.equal("seeker", CARD_DB[POLINORE].card_type)
        assert.is_false(Legacies.resolve_entrap_the_mind("player1", "po"))
    end)

    -- PENDING: the fix is one line in effects/spells.lua (owned by another
    -- agent this session): `card_type_exclude = "seeker"` on
    -- Spells.DEFINITIONS["Entrap the Mind"]. Verified RED before parking.
    it("the picker paints the enemy Raider and NOT the enemy Seeker", function()
        card_unit("cst", "player1", { 0, 1, -12 }, RAIDER)
        card_unit("po", "player2", { 0, 1, 0 }, POLINORE)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        activate("cst")
        local ids = Phases._get_valid_spell_targets("player1", Spells.DEFINITIONS["Entrap the Mind"])
        local set = {}
        for _, id in ipairs(ids or {}) do
            set[type(id) == "table" and id.unit_id or id] = true
        end
        assert.is_true(set.en == true, "the non-Seeker enemy is offered")
        assert.is_nil(set.po, "the Seeker is not offered")
    end)
end)
