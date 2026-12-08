-- S121 -- the engine brought up to the JULY 2026 rulebook (RB) and FAQ.
--
-- Every example below quotes the July text it enforces (document + page);
-- docs/reference/rules_july2026_diff.md carries the row-by-row comparison and
-- docs/reference/faq_july2026.md the FAQ verbatim. Real CARD_DB / SKILL_DB rows
-- throughout (Arcane Sentinel 4, Hunter's Bow 2, Veilpiercer, Londriel,
-- Gilded Sentries, Epher), logical units, headless Bridge stubs.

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
require("hud_compat")
require("bridge")
require("ui")

local PRISTINE_EVENTS = Events.snapshot()

local BOW = "Hunter's Bow" -- attachment, echo_cost 2
local SENTINEL = "Arcane Sentinel" -- unit, echo_cost 4
local RELIC = "Veilpiercer" -- a real relic row

local said

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Terrain.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.players.player1.echo = 30
    State.players.player2.echo = 30
    State.players.player1.mastery = 0
    State.players.player2.mastery = 0
    said = {}
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    _G.getObjectFromGUID = function()
        return nil
    end
    _G.getAllObjects = function()
        return {}
    end
    Bridge._deck_guids = { player1 = nil, player2 = nil }
    Bridge._in_flight_take_guids = {}
    Bridge.show_spell_target_buttons = function() end
    Bridge.show_attack_target_buttons = function() end
    Bridge.show_claim_buttons = function() end
    Bridge.clear_unit_buttons = function() end
    Bridge.move_attachment_card_to_discard = function()
        return true
    end
    Bridge.move_card_to_discard = function() end
    Bridge.move_card_to_banish = function() end
    Bridge.move_card_to_hand = function() end
    Bridge.return_standee_to_origin = function() end
    Bridge.return_relic_to_deck = function() end
    Bridge.spawn_husk = function() end
    Bridge.attach_relic_to_unit = function() end
    EffectRegistry.reflow_attachment_cards = function()
        return 0
    end
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    State._decision_auto_resolver = nil
    _tts_mock.restore()
end)

local function make_unit(uid, owner, opts)
    opts = opts or {}
    State.units[uid] = {
        guid = "guid_" .. uid,
        card_name = opts.card_name or SENTINEL,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        exhausted = false,
        health = opts.health or 20,
        max_health = opts.health or 20,
        conditions = {},
        attachments = {},
        attachment_guids = {},
        deployed_this_round = opts.deployed_this_round or false,
        stats = opts.stats or { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = opts.health or 20 },
        -- Not Arcane Sentinel's printed list: it carries Clumsy, which refuses
        -- every equip (the s53 fixture's choice).
        skills = opts.skills or {},
        base_radius = opts.base_radius or 0.5,
    }
    EffectRegistry.register_unit_skills(uid)
    return uid
end

local function cast(pk, name, targets)
    State.players[pk].hand = { name }
    local res = Spells.play_spell(pk, name, targets)
    assert.is_true(
        res ~= nil and res.valid == true,
        "PRECONDITION: " .. name .. " accepted: " .. tostring(res and res.reason)
    )
    return res
end

local function count_in(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

---A 0.2" wide TALL wall along z at x = 0 (s64's fixture shape).
local function wall()
    local poly = { { -0.1, -3 }, { 0.1, -3 }, { 0.1, 3 }, { -0.1, 3 } }
    Terrain.register_terrain({
        guid = "s121_wall",
        card_name = "S121 Wall",
        position = { 0, 0, 0 },
        footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

-- =====================================================================
-- Row 1. FAQ p4 Errata ITEMS: "In this version of the rules (July 2026),
-- destroying items does not grant mastery." FAQ p22 SHATTER: "If my opponent
-- destroys an item equipped to one of my units, does my opponent gain
-- mastery? A: No." FAQ p25 WILL OF THE FORGE: "If I destroy my own item, does
-- my opponent gain mastery? A: No."
-- =====================================================================
describe("S121 row 1 (FAQ p4/p22/p25): destroying an item grants no mastery", function()
    it("Shatter destroys the bow; NOBODY gains mastery", function()
        local caster = make_unit("s121_caster", "player1")
        local victim = make_unit("s121_victim", "player2", { position = { 4, 1, 0 } })
        assert.is_true(EffectRegistry.equip_attachment(victim, BOW, nil, { reason = "play" }))
        Engagement.update()
        Actions.begin_activation(caster)
        cast("player1", "Shatter", { victim, BOW })
        assert.are.equal(0, #State.units[victim].attachments, "PRECONDITION: the bow came off")
        assert.are.equal(
            1,
            count_in(State.players.player2.discard, BOW),
            "RB p16: the item goes to its owner's discard"
        )
        assert.are.equal(0, State.players.player1.mastery)
        assert.are.equal(0, State.players.player2.mastery)
    end)

    it("a `destroy` item event pays no seat (own item, FAQ p25)", function()
        EffectRegistry.fire_item_destroyed("s121_u", BOW, "player1", "destroy")
        EffectRegistry.fire_item_destroyed("s121_u", BOW, "player2", nil)
        assert.are.equal(0, State.players.player1.mastery)
        assert.are.equal(0, State.players.player2.mastery)
        assert.is_nil(Combat.award_item_destroyed_mastery, "the S53 award function is gone")
    end)
end)

-- =====================================================================
-- Row 2. RB p16: "When a unit is defeated, the opponent gains mastery equal to
-- the defeated unit's cost." (no attachment term)
-- =====================================================================
describe("S121 row 2 (RB p16): defeat mastery is the unit's cost only", function()
    it("Combat.defeat_mastery reads the card's echo cost", function()
        assert.are.equal(4, CARD_DB[SENTINEL].echo_cost, "PRECONDITION: the real row costs 4")
        assert.are.equal(4, Combat.defeat_mastery(SENTINEL))
        assert.are.equal(0, Combat.defeat_mastery("S121 No Such Card"))
    end)

    it("a bearer killed with a 2-cost bow pays 4, not 6", function()
        local attacker = make_unit("s121_att", "player1")
        local victim = make_unit("s121_dying", "player2", { position = { 3, 1, 0 }, health = 5 })
        assert.is_true(EffectRegistry.equip_attachment(victim, BOW, nil, { reason = "play" }))
        Combat.apply_damage(victim, 50, { source = "attack", source_unit_id = attacker }, function() end)
        Combat.process_defeat(victim, attacker)
        assert.is_nil(State.units[victim], "PRECONDITION: defeated")
        assert.are.equal(4, State.players.player1.mastery)
    end)

    it("Gift of Flesh's half is half of the unit's cost: floor(4 / 2) = 2", function()
        local caster = make_unit("s121_caster", "player1")
        local ally = make_unit("s121_ally", "player1", { position = { 10, 1, 0 } })
        assert.is_true(EffectRegistry.equip_attachment(ally, BOW, nil, { reason = "play" }))
        Engagement.update()
        Actions.begin_activation(caster)
        cast("player1", "Gift of Flesh", { ally })
        assert.is_nil(State.units[ally], "PRECONDITION: sacrificed")
        assert.are.equal(2, State.players.player2.mastery)
    end)
end)

-- =====================================================================
-- Row 3. RB p16: "A unit must claim a relic if all four of these conditions
-- are true: ... • The unit is not already equipped with a relic." FAQ p14
-- RELICS: "Can a unit intentionally not claim a relic even though it is able
-- to? A: No."
-- =====================================================================
describe("S121 row 3 (RB p16, FAQ p14): a claim is mandatory", function()
    before_each(function()
        make_unit("s121_claimer", "player1", { position = { 1.5, 1, 0 } })
        State.add_test_husk({ husk_id = "s121_h1", position = { 0, 1, 0 } })
        State.relic_display = { RELIC }
        State.relic_deck = {}
        Engagement.update()
    end)

    it("a Pass is refused and re-prompted, never ending the turn", function()
        local done = false
        Endgame._claiming_round("player1", "player2", false, false, function()
            done = true
        end)
        assert.are.equal("relic_claim", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ pass = true })
        assert.are.equal("relic_claim", State.pending_decision and State.pending_decision.type, "re-prompted")
        assert.are.equal("player1", State.pending_decision.player_key, "the SAME seat")
        assert.is_false(done)
        assert.are.equal(0, State.players.player1.mastery)
    end)

    it("a seat that keeps refusing has the claim made for it (+10)", function()
        Endgame._claiming_round("player1", "player2", false, false, function() end)
        for _ = 1, Endgame.MAX_CLAIM_REPROMPTS + 1 do
            if State.pending_decision and State.pending_decision.type == "relic_claim" then
                State.resolve_decision(nil)
            end
        end
        assert.are.equal(1, count_in(State.units.s121_claimer.attachments, RELIC), "the relic was claimed")
        assert.are.equal(10, State.players.player1.mastery)
    end)

    it("the fourth condition: a unit already carrying a relic cannot claim", function()
        table.insert(State.units.s121_claimer.attachments, "Tempest Scepter")
        local check = Endgame.can_claim_relic("s121_claimer", "s121_h1")
        assert.is_false(check.valid)
        assert.are.equal("unit already has a relic", check.reason)
    end)
end)

-- =====================================================================
-- Row 4. RB p17: "When a unit equipped with a relic is defeated (or removed
-- from the battlefield for any other reason), remove its model from the
-- battlefield and place a husk onto the battlefield, centered on the defeated
-- unit's previous position. Return that relic card to the bottom of the relic
-- deck, and the unit's owner loses 10 mastery." FAQ p19 DEMANIFEST: "... lose
-- the 10 mastery from that relic? A: Yes."
-- =====================================================================
describe("S121 row 4 (RB p17, FAQ p19): a relic carrier removed by Demanifest", function()
    it("loses 10, the relic reaches the deck bottom, and the husk is CENTRED on it", function()
        local caster = make_unit("s121_caster", "player1")
        local carrier = make_unit("s121_carrier", "player2", { position = { 6, 1, 2 } })
        assert.is_true(EffectRegistry.equip_attachment(carrier, RELIC, nil, { reason = "play" }))
        State.players.player2.mastery = 15
        Engagement.update()
        Actions.begin_activation(caster)
        cast("player1", "Demanifest", { carrier })
        assert.is_nil(State.units[carrier], "PRECONDITION: returned to hand")
        assert.are.equal(5, State.players.player2.mastery, "15 - 10")
        assert.are.equal(RELIC, State.relic_deck[#State.relic_deck], "bottom of the relic deck")
        local husk = nil
        for _, h in pairs(State.husks) do
            husk = h
        end
        assert.is_not_nil(husk, "a husk was placed")
        local hx, _, hz = Movement.xyz(husk.position)
        assert.are.equal(6, hx)
        assert.are.equal(2, hz)
    end)
end)

describe("S121 row 4 (RB p17, FAQ p20): an Everlasting Heart carrier IS defeated -- its owner loses 10", function()
    it("the Heart returns the card to hand AND costs its owner 10 mastery", function()
        local HEART = "Everlasting Heart"
        assert.are.equal("relic", CARD_DB[HEART].card_type, "PRECONDITION: a relic row")
        local uid = make_unit("s121_heart", "player1", { card_name = "Knight of Astaris", health = 3 })
        assert.is_true(EffectRegistry.equip_attachment(uid, HEART, "s121_heart_guid", { reason = "play" }))
        State.units[uid].relic_card_guid = "s121_heart_guid"
        State.players.player1.mastery = 15
        State.relic_deck = {}
        -- S220: the damage, then the defeat (as every production caller runs it);
        -- the carrier is defeated by Combat.process_defeat, its card to hand.
        Combat.apply_damage(uid, 50, { source = "attack" }, function()
            if Combat.check_defeat(uid) then
                Combat.process_defeat(uid, nil, function() end)
            end
        end)
        assert.is_nil(State.units[uid], "PRECONDITION: the carrier left the table")
        assert.are.equal(5, State.players.player1.mastery, "15 - 10")
        assert.are.equal(5, State.players.player2.mastery, "the unit's 5, RB p16")
        assert.are.same({ "Knight of Astaris" }, State.players.player1.hand, "the card returns to hand")
    end)
end)

-- =====================================================================
-- Row 5. RB p11: "Whenever a spell, action, ability, or effect requires a
-- measurement, it also requires LoE." RB p27: "Nearby: Within 1" and in LoE."
-- =====================================================================
describe("S121 row 5 (RB p11, p27): measurements require line of effect", function()
    it("Movement.is_within is refused across a tall wall; the distance half is not", function()
        make_unit("s121_a", "player1", { position = { -0.75, 1, 0 } })
        make_unit("s121_b", "player2", { position = { 0.75, 1, 0 } })
        assert.is_true(Movement.is_within("s121_a", "s121_b", 1), "PRECONDITION: in reach with no wall")
        wall()
        assert.is_true(Movement.is_within_distance("s121_a", "s121_b", 1))
        assert.is_false(Movement.is_within("s121_a", "s121_b", 1))
        assert.is_false(Movement.is_within("s121_b", "s121_a", 1), "symmetric")
    end)

    it("Movement.is_within_position is refused across the wall", function()
        make_unit("s121_a", "player1", { position = { -0.75, 1, 0 } })
        assert.is_true(Movement.is_within_position("s121_a", { 0.75, 1, 0 }, 1, 0.5))
        wall()
        assert.is_false(Movement.is_within_position("s121_a", { 0.75, 1, 0 }, 1, 0.5))
    end)

    it("RB p16 'nearby a husk': no claim across the wall", function()
        make_unit("s121_claimer", "player1", { position = { -0.75, 1, 0 } })
        State.add_test_husk({ husk_id = "s121_h1", position = { 0.75, 1, 0 } })
        Engagement.update()
        assert.is_true(Endgame.can_claim_relic("s121_claimer", "s121_h1").valid, "PRECONDITION: claimable")
        wall()
        local check = Endgame.can_claim_relic("s121_claimer", "s121_h1")
        assert.is_false(check.valid)
        assert.are.equal("unit too far from husk", check.reason)
    end)

    -- AMENDED S123 (owner ruling 2026-11-15, "change it then, according to
    -- rulebook"): this example asserted engagement stayed distance-only on RB
    -- p27. The owner ruled for RB p11 -- "Nearby enemy units (within 1") and
    -- line of effect (LoE) are considered engaged in melee combat." -- so it
    -- now asserts the opposite. Full cover: spec/s123_owner_rulings_spec.lua.
    it("engagement needs LoE (RB p11; owner ruling 2026-11-15): not engaged across the wall", function()
        make_unit("s121_a", "player1", { position = { -0.75, 1, 0 } })
        make_unit("s121_b", "player2", { position = { 0.75, 1, 0 } })
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("s121_a", "s121_b"), "PRECONDITION: engaged with no wall")
        wall()
        Engagement.update()
        assert.is_false(Engagement.is_engaged_with("s121_a", "s121_b"))
    end)
end)

-- =====================================================================
-- Row 6. RB p9: "To deploy a reinforcement, place your unit on the
-- battlefield nearby (within 1" and in LoE) any unengaged unit you own."
-- =====================================================================
describe("S121 row 6 (RB p9): a reinforcement needs LoE to its anchor", function()
    it("refused across a tall wall, accepted without it", function()
        make_unit("s121_anchor", "player1", { position = { -1, 1, 0 } })
        Engagement.update()
        assert.is_true(Movement.validate_reinforcement({ 1, 1, 0 }, "player1", 0.5).valid, "PRECONDITION")
        wall()
        assert.is_false(Movement.validate_reinforcement({ 1, 1, 0 }, "player1", 0.5).valid)
    end)
end)

-- =====================================================================
-- Row 8. FAQ p5 erratum ENTRAP THE MIND: "Clarified that the spell does not
-- create a separate activation." Card: "... it is an ally while using its
-- actions and abilities. Then, return that unit to its owner's control." FAQ
-- p20: "Does the enemy become an ally I own while I control it? A: No, just an
-- ally." / "Does this spell exhaust the unit? A: No."
-- =====================================================================
describe("S121 row 8 (FAQ p5, p20): Entrap the Mind", function()
    it("carries the erratum text", function()
        assert.are.equal(Legacies.ENTRAP_THE_MIND_ERRATUM_TEXT, CARD_DB["Entrap the Mind"].ability_text)
        assert.is_truthy(CARD_DB["Entrap the Mind"].ability_text:find("Then, return that unit", 1, true))
    end)

    it("a controlled enemy is an ally but NOT an ally you own", function()
        make_unit("s121_foe", "player2", { position = { 4, 1, 0 } })
        local u = State.units.s121_foe
        u.owner = "player1"
        u._entrapped_true_owner = "player2"
        assert.is_true(Spells.is_valid_target("s121_foe", "player1", { target_filter = "allies" }))
        assert.is_false(Spells.is_valid_target("s121_foe", "player1", { target_filter = "owned_allies" }))
    end)

    it("the resolver hands its resolver_done on (control returns after the 2AP) and does not exhaust", function()
        local seen = nil
        local real = Legacies.resolve_entrap_the_mind
        Legacies.resolve_entrap_the_mind = function(pk, tid, on_done)
            seen = { pk = pk, tid = tid, on_done = on_done }
            return true
        end
        local done = function() end
        local async = Spells._resolvers["entrap_the_mind"]({}, { "s121_foe" }, "player1", done)
        Legacies.resolve_entrap_the_mind = real
        assert.is_true(async)
        assert.are.equal(done, seen.on_done)
    end)

    it("a started Entrap leaves the target refreshed", function()
        local caster = make_unit("s121_caster", "player1")
        make_unit("s121_foe", "player2", { position = { 4, 1, 0 } })
        Actions.begin_activation(caster)
        assert.is_true(Legacies.resolve_entrap_the_mind("player1", "s121_foe"))
        assert.is_false(State.units.s121_foe.exhausted)
    end)
end)

-- =====================================================================
-- Row 9. RB p13: "Retaliation is a melee attack that is performed as a
-- reaction to certain actions performed by engaged enemies." RB p27:
-- "Retaliation: A reactive melee attack." SKILL_DB Reach: "This unit's melee
-- attacks can target enemies within 2 inches." (level 3: "3 inches").
-- =====================================================================
describe("S121 row 9 (RB p13, p27): retaliation reach is melee reach", function()
    it("a ranged Riposte defender (Londriel, RNG 8) reaches 1 inch", function()
        local id = make_unit("s121_londriel", "player1", {
            card_name = "Londriel, Spellwarden",
            stats = { acc = 3, pow = "3/1", rng = 8, spd = 4, def = 3, hp = 20 },
        })
        assert.are.equal(1, Combat.retaliation_range(id))
    end)

    it("Reach 2 (Gilded Sentries) reaches 2 inches, Reach 3 (Epher) 3", function()
        local g = make_unit("s121_g", "player1", { skills = { { name = "Reach", level = 2 } } })
        local e = make_unit("s121_e", "player1", { skills = { { name = "Reach", level = 3 } } })
        assert.are.equal(2, Combat.retaliation_range(g))
        assert.are.equal(3, Combat.retaliation_range(e))
        assert.are.equal(2, Combat.melee_reach(g))
    end)
end)

-- =====================================================================
-- Row 10. RB p10: "Units enter play refreshed."
-- =====================================================================
describe("S121 row 10 (RB p10): units enter play refreshed", function()
    it("Spells._deploy_unit deploys refreshed by default", function()
        local uid = Spells._deploy_unit("player1", SENTINEL, { 5, 1, 5 }, { card_source = "hand" })
        assert.is_false(State.units[uid].exhausted)
    end)

    it("a card whose text says 'exhausted' still says so (Mind Harvest)", function()
        assert.is_truthy(CARD_DB["Mind Harvest"].ability_text:find("deploy it exhausted", 1, true))
        local uid = Spells._deploy_unit("player2", SENTINEL, { 5, 1, 5 }, { exhausted = true })
        assert.is_true(State.units[uid].exhausted)
    end)
end)
