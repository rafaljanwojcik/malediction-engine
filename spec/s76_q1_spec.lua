-- S76 builder Q1 (D-3 batch 2): SIX reinforcement-pack AP skills that had zero
-- engine code (they sat in EffectRegistry.UNIMPLEMENTED_SKILLS).
--
--   Focused Blast 1, 2 AP (Athan, Prime Decimator): "This unit performs a
--     ranged attack with +6 RNG that deals 5 extra damage."
--   Fervor 2, 1 AP (Siro, Hand of Law): "You may spend up to 2 echo. If you do,
--     this unit performs an attack that deals that much extra damage."
--   Feign Opening 1, 1 AP (Champion of Drav): "Choose an enemy to retaliate
--     against this unit. This unit performs an attack against that enemy that
--     deals extra damage equal to the damage suffered by the retaliation."
--   Overrun 2, 2 AP (Murder of Shriekers): "This unit performs a move that can
--     pass over units and husks. Deal 2 damage to each unit it passes over this
--     way."
--   Relocate 2, 2 AP (Behemoth Khuyakine): "Place this unit anywhere within 12
--     inches of its current position ignoring obstacles. Deal 2 damage to each
--     other nearby unit. Provokes retaliation."
--   Soul Tithe 3, 1 AP (Siro, Hand of Law): "Deal up to 3 damage to another
--     ally you own within 6 inches. If you do, gain echo equal to the damage
--     suffered this way."
--
-- Delegated rulings (S76, owner mandate -- the recommended reading, recorded):
--   FB-a  The 5 extra damage lands on EVERY result -- hit, graze, critical hit
--         and critical graze -- exactly as Smite's identical "deals 5 extra
--         damage" does (game_rules section 6.3: a natural 1 takes no POW
--         modifiers but "deal bonus damage" effects still apply).
--   FB-b  "+6 RNG" widens THIS attack's range check only (effective RNG + 6,
--         rim-to-rim); no lingering stat modifier is registered.
--   SA-a  A skill attack that is RANGED provokes the engaged enemies' free hits
--         before the roll (section 6.3 step 3 / the FAQ), as a basic ranged
--         attack does. NOTE: the two older ranged skill attacks (Overwhelm,
--         Bombardment) did NOT -- reported to the session owner; S76 fixer FM
--         made them consistent (spec/s76_fm_spec.lua SA1-SA3).
--   FV-a  OVERTURNED by the session owner (S76 F2, ruling FV-a'): "If you do"
--         -- spending 0 is not doing it, so there is no attack. The amount is
--         1..min(2, echo); a seat with 0 echo cannot use Fervor (not offered,
--         refused before AP). The echo is spent after the target validates and
--         before the roll; a refused roll prompt gives it back.
--   FV-b  "An attack" = melee when the target is in melee reach (and the unit
--         can melee), otherwise ranged -- the basic attack picker's own melee
--         preference (Phases._get_valid_attack_targets).
--   FO-a  The chosen enemy must be able to retaliate: it has melee stats and
--         this unit is within its retaliation reach (Combat.retaliation_range,
--         the engine's one triggered-retaliation formula) -- AND this unit must
--         be able to attack it. The retaliation is a kind "retaliation" swing
--         (offer, forfeit, the S75 reach re-check all apply). A forfeit = 0
--         damage suffered, and the attack still happens with +0.
--   FO-b  "Damage suffered" = the health this unit lost to the retaliation
--         (after mitigation). If the retaliation defeats this unit, there is
--         no attack (cancelled; the activation hands off).
--   OV-a  Overrun is a MOVE: up to SPD (centre travel), the engaged enemies'
--         free hits first (Engagement "move": Nimble exempts), a non-forced
--         on_move_resolved with traversal "base" (Hazardous, Overwatch). Its
--         path ignores units and husks; terrain still blocks a walker (a flyer
--         passes everything anyway). It cannot END on a model or region, or
--         off the battlefield (Movement.place_point_ok).
--   OV-b  "Each unit it passes over" = every unit, friend or foe, whose base
--         the mover's swept base overlaps along the straight chord (the move
--         layer's one straight-capsule rule, G28). Husks take nothing (not
--         units). 2 damage each, nearest first, a non-attack "skill" source.
--         AMENDED S76 F2 (OV-b'): the damage lands right after the position
--         write and BEFORE on_move_resolved (the passing already happened --
--         an Overwatch kill of the mover can no longer cancel it; it used to
--         land after the move resolved). A free hit that pushes the mover
--         interrupts the move: no move, no damage.
--   RL-a  "Within 12 inches of its current position" = the base CENTRE moves
--         at most 12" (the Place's own reference point, section 14.5). A drop
--         up to 0.5" past is pulled onto the 12" circle, as a move's is.
--   RL-b  "Nearby" = within 1" (game_rules glossary), rim-to-rim from the
--         unit's base at its NEW position, friend or foe, never itself. The
--         Place needs room (G30); the free hits resolve first (the Teleport
--         precedent, def.provokes_retaliation).
--   ST-a  The ally is another unit the caster's owner owns, rim-to-rim within
--         6". The amount is 1..3 (not capped by the ally's health). Echo gained
--         = the health the ally actually lost (after mitigation, floored at
--         0). Killing the ally is allowed (process_defeat).
--   GR-a  Fervor and Soul Tithe (a multi-slot picker) are refused inside a
--         granted-AP sub-activation, as the other bespoke pickers are; Focused
--         Blast and Feign Opening are grantable (unit-target picker).
--
-- The UNIMPLEMENTED lift: written BEFORE the merge deletes the six lines, so
-- every example lifts them in before_each and restores them in after_each.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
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

local ATHAN = "Athan, Prime Decimator" -- Focused Blast 1, acc 4, pow 5/2, rng 12, hp 12
local SIRO = "Siro, Hand of Law" -- Fervor 2, Soul Tithe 3, acc 3, pow 4/2, rng 6, hp 16
local CHAMPION = "Champion of Drav" -- Feign Opening 1, acc 4, def 13, pow 4/2, hp 16
local SHRIEKERS = "Murder of Shriekers" -- Overrun 2, Flying, Phasing, spd 8, hp 6
local BEHEMOTH = "Behemoth Khuyakine" -- Relocate 2, Resistance 1, Clumsy, hp 14
local RAIDER = "Boneclaw Raider" -- acc 2, def 12, hp 12, pow 4/2, melee

local Q1_SKILLS = { "Focused Blast", "Fervor", "Feign Opening", "Overrun", "Relocate", "Soul Tithe" }
local saved_decl = {}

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
    -- The UNIMPLEMENTED gate: lift the six names (the merge deletes their
    -- lines; until then the declaration still holds them). Restored below.
    for _, sn in ipairs(Q1_SKILLS) do
        saved_decl[sn] = EffectRegistry.UNIMPLEMENTED_SKILLS[sn]
        EffectRegistry.UNIMPLEMENTED_SKILLS[sn] = nil
    end
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    for _, sn in ipairs(Q1_SKILLS) do
        EffectRegistry.UNIMPLEMENTED_SKILLS[sn] = saved_decl[sn]
    end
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

local function die(v)
    Combat._die_override = v
    Combat._die_override_persist = true
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

---Answer the incidental prompts (trigger order, a retaliation offer) inline as
---they are raised; every prompt under test is answered by the example itself.
local function answer_incidental(extra)
    State._on_pending_decision = function(d)
        local a = extra and extra[d.type]
        if a == nil and d.type == "concurrent_trigger_order" then
            a = {}
        end
        if a ~= nil then
            if type(a) == "function" then
                a = a(d)
            end
            State.resolve_decision(a)
        end
    end
end

---The production seat door: Phases._action_activate, then the skill menu.
local function door(uid, skill_name)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Engagement.update()
    Phases._action_activate(u.owner, uid)
    assert.are.equal("action_choose_action", pending_type())
    local offered = false
    for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
        if s.skill_name == skill_name then
            offered = true
        end
    end
    assert.is_true(offered, skill_name .. " is offered in the skill menu")
    State.resolve_decision({ action = "skill", skill_name = skill_name })
end

local function target_ids()
    local out = {}
    for _, t in ipairs((State.pending_decision.context or {}).valid_targets or {}) do
        out[t.unit_id] = true
    end
    return out
end

local function option_values()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        table.insert(out, type(o) == "table" and o.value or o)
    end
    return out
end

---Every on_attack_outcome, in order.
local function outcomes()
    local list = {}
    Events.on("on_attack_outcome", function(p)
        table.insert(list, {
            attacker_id = p.attacker_id,
            target_id = p.target_id,
            attack_type = p.attack_type,
            result_type = p.result_type,
            retaliation = p.retaliation,
        })
    end, { source_id = "s76_q1_outcomes" })
    return list
end

local function ap()
    return State.current_activation and State.current_activation.ap
end

-- =========================================================================
describe("S76 Q1 -- the declaration", function()
    it("D1. all six read implemented (APSkills.DEFINITIONS), at their printed AP cost", function()
        local cost = {
            ["Focused Blast"] = 2,
            ["Fervor"] = 1,
            ["Feign Opening"] = 1,
            ["Overrun"] = 2,
            ["Relocate"] = 2,
            ["Soul Tithe"] = 1,
        }
        for _, sn in ipairs(Q1_SKILLS) do
            assert.is_truthy(EffectRegistry.is_skill_implemented(sn), sn .. " must have engine code")
            assert.are.equal(cost[sn], APSkills.DEFINITIONS[sn].ap_cost, sn .. " AP cost")
            assert.are.equal(cost[sn], SKILL_DB[sn].ap_cost, sn .. " agrees with the printed cost")
        end
    end)

    it("D2. GR-a: the slot-walk skills are refused inside a grant, the unit-target ones are not", function()
        assert.is_truthy(APSkills.grant_refusal(APSkills.DEFINITIONS["Fervor"], 2))
        assert.is_truthy(APSkills.grant_refusal(APSkills.DEFINITIONS["Soul Tithe"], 2))
        assert.is_truthy(APSkills.grant_refusal(APSkills.DEFINITIONS["Overrun"], 2))
        assert.is_truthy(APSkills.grant_refusal(APSkills.DEFINITIONS["Relocate"], 2))
        assert.is_nil(APSkills.grant_refusal(APSkills.DEFINITIONS["Focused Blast"], 2))
        assert.is_nil(APSkills.grant_refusal(APSkills.DEFINITIONS["Feign Opening"], 1))
    end)
end)

-- =========================================================================
describe("S76 Q1 -- Focused Blast (Athan, Prime Decimator)", function()
    local function board(target_x, target_health)
        card_unit("at", "player1", { -12, 1, 0 }, ATHAN)
        card_unit("en", "player2", { target_x, 1, 0 }, RAIDER, target_health)
    end

    it("FB1. +6 RNG: an enemy at rim 15.5 (beyond RNG 12) is offered; a hit deals 5 + 5", function()
        board(5)
        local seen = outcomes()
        answer_incidental()
        die(15) -- 15 + 4 = 19 >= 12: hit
        door("at", "Focused Blast")
        assert.are.equal("action_select_skill_target", pending_type())
        assert.is_true(target_ids().en, "the enemy beyond printed RNG is offered")
        State.resolve_decision({ target_id = "en" })
        assert.are.equal(2, State.units.en.health, "12 - (5 + 5)")
        assert.are.equal(0, ap(), "2 AP spent")
        assert.are.equal(1, #seen, "G41: one outcome")
        assert.are.equal("at", seen[1].attacker_id)
        assert.are.equal("ranged", seen[1].attack_type)
        assert.are.equal("hit", seen[1].result_type)
        assert.is_false(seen[1].retaliation)
    end)

    it("FB2. FB-a: a graze still deals 5 extra (2 + 5)", function()
        board(5)
        answer_incidental()
        die(2) -- 2 + 4 = 6 < 12: graze
        door("at", "Focused Blast")
        State.resolve_decision({ target_id = "en" })
        assert.are.equal(5, State.units.en.health, "12 - (2 + 5)")
    end)

    it("FB3. FB-a: a critical graze takes the extra too (1 + 5); a critical hit sums both POW + 5", function()
        board(5)
        answer_incidental()
        die(1)
        door("at", "Focused Blast")
        State.resolve_decision({ target_id = "en" })
        assert.are.equal(6, State.units.en.health, "12 - (1 + 5)")

        reset_all()
        board(5, 12)
        answer_incidental()
        die(20)
        door("at", "Focused Blast")
        State.resolve_decision({ target_id = "en" })
        assert.is_nil(State.units.en, "5 + 2 + 5 = 12: defeated")
    end)

    it("FB4. boundary: rim 18.0 is offered, rim 18.1 is not (nothing to target, no AP spent)", function()
        board(7.5) -- centre 19.5, rim 18.0
        answer_incidental()
        die(15)
        door("at", "Focused Blast")
        assert.are.equal("action_select_skill_target", pending_type())
        assert.is_true(target_ids().en)

        reset_all()
        board(7.6) -- rim 18.1
        door("at", "Focused Blast")
        assert.are.equal("action_choose_action", pending_type(), "no valid target: back to the menu")
        assert.are.equal(2, ap(), "nothing spent")
    end)

    it("FB5. a defeated target: the outcome fires, the unit leaves the board", function()
        board(5, 9)
        local seen = outcomes()
        answer_incidental()
        die(15)
        door("at", "Focused Blast")
        State.resolve_decision({ target_id = "en" })
        assert.is_nil(State.units.en)
        assert.are.equal(1, #seen)
    end)

    it("FB6. SA-a: engaged, the blast provokes the engaged enemy's free hit BEFORE the roll", function()
        board(5)
        -- rim 0.5 from Athan, OFF the sight line (a unit on it would block LoS, G33)
        card_unit("adj", "player2", { -12, 1, 2 }, RAIDER)
        local seen = outcomes()
        answer_incidental()
        die(15) -- raider 15 + 2 = 17 >= 13: hit 4 on Athan
        door("at", "Focused Blast")
        State.resolve_decision({ target_id = "en" })
        assert.are.equal("adj", seen[1].attacker_id, "the free hit resolved first")
        assert.is_true(seen[1].retaliation)
        assert.are.equal("at", seen[2].attacker_id)
        assert.are.equal(2, State.units.en.health, "the blast still landed")
        assert.is_true(State.units.at.health <= 12 - 4, "Athan took the free hit")
    end)

    it("FB8. GR-a: inside a granted-AP sub-action the +6 RNG target is offered and the blast lands", function()
        board(5)
        card_unit("act", "player1", { -12, 1, 6 }, RAIDER) -- the activated unit; Athan is the granted ally
        answer_incidental()
        die(15)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("act")
        local entry = { unit_id = "at", action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry)
        local res
        Actions.execute_granted_ap_action(
            "at",
            "skill",
            { skill_name = "Focused Blast", targets = { "en" } },
            function(r)
                res = r
            end
        )
        assert.is_truthy(res)
        assert.is_true(res.valid ~= false, tostring(res.reason))
        assert.are.equal(2, State.units.en.health, "12 - (5 + 5)")
        assert.are.equal(2, State.current_activation.ap, "the active unit's AP is untouched")
    end)

    it("FB7. a friendly unit is never offered", function()
        board(5)
        card_unit("fr", "player1", { 0, 1, 6 }, RAIDER)
        door("at", "Focused Blast")
        assert.is_nil(target_ids().fr)
        assert.is_true(target_ids().en)
    end)
end)

-- =========================================================================
describe("S76 Q1 -- Fervor (Siro, Hand of Law)", function()
    local function board(en_x, echo)
        card_unit("si", "player1", { 0, 1, 0 }, SIRO)
        card_unit("en", "player2", { en_x or 2, 1, 0 }, RAIDER)
        State.players.player1.echo = echo or 5
    end

    it("FV1. spend 2: the walk asks the target, then the amount; a hit deals 4 + 2", function()
        board(2, 5)
        local seen = outcomes()
        answer_incidental()
        die(15) -- 15 + 3 = 18 >= 12
        door("si", "Fervor")
        assert.are.equal("action_select_spell_target", pending_type())
        State.resolve_decision({ target_id = "en" })
        assert.are.equal("action_select_spell_slot_number", pending_type())
        -- S76 F2 (FV-a'): the amount is 1..min(2, echo) -- 0 is no longer offered.
        assert.are.same({ 1, 2 }, option_values())
        State.resolve_decision({ card_name = 2 })
        assert.are.equal(6, State.units.en.health, "12 - (4 + 2)")
        assert.are.equal(3, State.players.player1.echo, "2 echo spent")
        assert.are.equal(1, ap(), "1 AP spent")
        assert.are.equal(1, #seen, "G41")
        assert.are.equal("melee", seen[1].attack_type, "FV-b: in melee reach -> melee")
        assert.are.equal("si", seen[1].attacker_id)
    end)

    -- S76 F2: FV2 / FV3 AMENDED for the owner's ruling FV-a' (spending 0 = no
    -- attack). They used to pin "spend 0 still attacks" and "0 echo -> {0}".
    it("FV2. FV-a': a composed spend of 0 is refused -- no attack, nothing spent", function()
        board(2, 5)
        local seen = outcomes()
        answer_incidental()
        die(15)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("si")
        local res
        APSkills.use_skill("si", "Fervor", { "en", 0 }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.equal(12, State.units.en.health, "no attack")
        assert.are.equal(5, State.players.player1.echo, "no echo spent")
        assert.are.equal(2, ap(), "the AP is refunded")
        assert.are.equal(0, #seen)
    end)

    it("FV3. the amount is capped by echo: 1 echo -> {1}; 0 echo -> Fervor is not offered", function()
        board(2, 1)
        door("si", "Fervor")
        State.resolve_decision({ target_id = "en" })
        assert.are.same({ 1 }, option_values())

        reset_all()
        board(2, 0)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Engagement.update()
        Phases._action_activate("player1", "si")
        assert.are.equal("action_choose_action", pending_type())
        for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
            assert.are_not.equal("Fervor", s.skill_name, "not offered with 0 echo")
        end
        local res
        APSkills.use_skill("si", "Fervor", { "en", 1 }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.equal("not enough echo", res.reason)
        assert.are.equal(2, ap(), "refused before any AP was spent")
    end)

    it("FV4. FV-b: an enemy out of melee reach but inside RNG 6 is a RANGED attack", function()
        board(6, 5) -- rim 4.5
        local seen = outcomes()
        answer_incidental()
        die(15)
        door("si", "Fervor")
        State.resolve_decision({ target_id = "en" })
        State.resolve_decision({ card_name = 1 })
        assert.are.equal(7, State.units.en.health, "12 - (4 + 1)")
        assert.are.equal("ranged", seen[1].attack_type)
    end)

    it("FV5. out of RNG: nothing to target, nothing spent", function()
        board(8, 5) -- rim 6.5
        door("si", "Fervor")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(2, ap())
        assert.are.equal(5, State.players.player1.echo)
    end)

    it("FV6. a composed over-spend (3, or more than the echo) is refused, AP and echo untouched", function()
        board(2, 1)
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("si")
        local res
        APSkills.use_skill("si", "Fervor", { "en", 3 }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        APSkills.use_skill("si", "Fervor", { "en", 2 }, function(r)
            res = r
        end)
        assert.is_false(res.valid, "2 > the 1 echo held")
        assert.are.equal(2, ap())
        assert.are.equal(1, State.players.player1.echo)
        assert.are.equal(12, State.units.en.health)
    end)

    it("FV7. a critical graze takes the extra too (1 + 2)", function()
        board(2, 5)
        answer_incidental()
        die(1)
        door("si", "Fervor")
        State.resolve_decision({ target_id = "en" })
        State.resolve_decision({ card_name = 2 })
        assert.are.equal(9, State.units.en.health, "12 - (1 + 2)")
    end)
end)

-- =========================================================================
describe("S76 Q1 -- Feign Opening (Champion of Drav)", function()
    local function board(en_x, champ_health)
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, champ_health)
        card_unit("en", "player2", { en_x or 2, 1, 0 }, RAIDER)
    end

    it("FO1. the enemy retaliates first; the attack adds the damage suffered (4 + 4)", function()
        board(2)
        local seen = outcomes()
        answer_incidental()
        die(15) -- raider 17 >= 13: 4 on the Champion; Champion 19 >= 12: hit 4 + 4
        door("ch", "Feign Opening")
        assert.are.equal("action_select_skill_target", pending_type())
        assert.is_true(target_ids().en)
        State.resolve_decision({ target_id = "en" })
        assert.are.equal(12, State.units.ch.health, "16 - 4 (the retaliation)")
        assert.are.equal(4, State.units.en.health, "12 - (4 + 4)")
        assert.are.equal(1, ap())
        assert.are.equal(2, #seen, "G41: the retaliation and the attack")
        assert.are.equal("en", seen[1].attacker_id)
        assert.is_true(seen[1].retaliation)
        assert.are.equal("ch", seen[2].attacker_id)
        assert.is_false(seen[2].retaliation)
        assert.are.equal("melee", seen[2].attack_type)
    end)

    it("FO2. FO-b: the bonus is the damage SUFFERED -- a graze retaliation (2) adds 2", function()
        board(2)
        answer_incidental()
        -- the retaliation rolls 5 (5 + 2 = 7 < 13: graze 2), the attack rolls 15
        local rolls = { 5, 15 }
        Combat._die_override = nil
        answer_incidental({
            die_roll = function()
                return table.remove(rolls, 1)
            end,
            retaliation_offer = { retaliate = true },
        })
        door("ch", "Feign Opening")
        State.resolve_decision({ target_id = "en" })
        assert.are.equal(14, State.units.ch.health, "16 - 2")
        assert.are.equal(6, State.units.en.health, "12 - (4 + 2)")
    end)

    -- S125 (FAQ July 2026 FEIGN OPENING): "Q: Can a unit forgo its retaliation
    -- from this ability? A: No." -- ruling FO-a's forfeit is overridden: the
    -- retaliation_offer is never raised, so a seat answering "forfeit" is never
    -- asked and the retaliation swings (was: 0 suffered, the attack at +0).
    it("FO3. Feign Opening's retaliation cannot be forfeited: no offer, the swing lands, the attack adds it", function()
        board(2)
        local offers = 0
        answer_incidental({
            die_roll = 15,
            retaliation_offer = function()
                offers = offers + 1
                return { retaliate = false }
            end,
        })
        door("ch", "Feign Opening")
        State.resolve_decision({ target_id = "en" })
        assert.are.equal(0, offers, "the offer is never raised")
        local suffered = 16 - State.units.ch.health
        assert.is_true(suffered > 0, "the retaliation landed")
        assert.are.equal(12 - (4 + suffered), State.units.en.health, "the attack adds the damage suffered")
    end)

    it("FO4. FO-a: an enemy out of its own reach is not offered (nothing spent)", function()
        board(4) -- rim 2.5: out of the raider's 1" reach
        door("ch", "Feign Opening")
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(2, ap())
    end)

    it("FO5. FO-b: the retaliation defeats the Champion -> no attack, the activation hands off", function()
        board(2, 3)
        local seen = outcomes()
        answer_incidental()
        die(15)
        door("ch", "Feign Opening")
        State.resolve_decision({ target_id = "en" })
        assert.is_nil(State.units.ch)
        assert.are.equal(12, State.units.en.health, "no attack")
        assert.are.equal(1, #seen, "only the retaliation")
        assert.is_true(
            State.current_activation == nil or State.current_activation.unit_id ~= "ch",
            "the dead unit's activation ended"
        )
    end)

    it("FO7. FO-a: an enemy with no melee stats (Murder of Shriekers) cannot retaliate -> not offered", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION)
        card_unit("ms", "player2", { 2, 1, 0 }, SHRIEKERS) -- rim 0.5: the Champion can hit it
        assert.is_true(Combat.validate_melee_attack("ch", "ms").valid, "fixture: attackable")
        door("ch", "Feign Opening")
        assert.are.equal("action_choose_action", pending_type(), "nothing to target")
        assert.are.equal(2, ap())
    end)

    it("FO6. a friendly unit is never offered", function()
        board(2)
        card_unit("fr", "player1", { 0, 1, 2 }, RAIDER)
        door("ch", "Feign Opening")
        assert.is_nil(target_ids().fr)
    end)
end)

-- =========================================================================
describe("S76 Q1 -- Overrun (Murder of Shriekers)", function()
    local function board()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        card_unit("e1", "player2", { -3, 1, 0 }, RAIDER) -- on the chord
        -- an ally 1.2in off the chord: a rim overlap (< 0.75 + 0.75), not a centre crossing
        card_unit("a1", "player1", { -1, 1, 1.2 }, RAIDER)
        card_unit("off", "player2", { -3, 1, 4 }, RAIDER) -- off the chord
    end

    it("OV1. the move passes over two units (friend and foe): 2 each; the bystander is untouched", function()
        board()
        answer_incidental()
        door("ms", "Overrun")
        assert.are.equal("action_select_skill_position", pending_type())
        State.resolve_decision({ destination = { 2, 1, 0 } })
        local p = State.units.ms.position
        assert.are.equal(2, p[1] or p.x)
        assert.are.equal(10, State.units.e1.health)
        assert.are.equal(10, State.units.a1.health)
        assert.are.equal(12, State.units.off.health)
        assert.are.equal(0, ap(), "2 AP")
    end)

    it("OV2. beyond SPD 8 is refused (re-armed, nothing spent); 0.4 past is pulled onto 8", function()
        board()
        door("ms", "Overrun")
        State.resolve_decision({ destination = { 3.5, 1, 0 } }) -- 9.5
        assert.are.equal("action_select_skill_position", pending_type(), "re-armed")
        assert.are.equal(2, ap())
        assert.are.equal(-6, State.units.ms.position[1])
        State.resolve_decision({ destination = { 2.4, 1, 0 } }) -- 8.4: pulled to 8
        assert.is_true(math.abs((State.units.ms.position[1] or 0) - 2) < 0.01, "pulled onto the SPD circle")
    end)

    it("OV3. it cannot END on a model", function()
        board()
        door("ms", "Overrun")
        State.resolve_decision({ destination = { -1, 1, 1.2 } })
        assert.are.equal("action_select_skill_position", pending_type())
        assert.are.equal(2, ap())
        assert.are.equal(12, State.units.e1.health)
    end)

    it("OV4. a passed-over unit at 2 health is defeated", function()
        board()
        State.units.e1.health = 2
        answer_incidental()
        door("ms", "Overrun")
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.is_nil(State.units.e1)
        assert.are.equal(10, State.units.a1.health)
    end)

    it("OV5. OV-a: an engaged enemy gets its free hit before the move", function()
        card_unit("ms", "player1", { 0, 1, 0 }, SHRIEKERS)
        card_unit("adj", "player2", { -2, 1, 0 }, RAIDER) -- rim 0.5, behind the move
        local seen = outcomes()
        answer_incidental()
        die(15) -- 17 >= 12: 4 on the Shriekers
        door("ms", "Overrun")
        State.resolve_decision({ destination = { 6, 1, 0 } })
        assert.are.equal(1, #seen, "the free hit")
        assert.are.equal("adj", seen[1].attacker_id)
        assert.are.equal(2, State.units.ms.health, "6 - 4")
        assert.are.equal(6, State.units.ms.position[1], "then it moved")
        assert.are.equal(12, State.units.adj.health, "not passed over")
    end)

    it("OV7. OV-b: it passes over a husk (no damage, not refused) but cannot end on one", function()
        card_unit("ms", "player1", { -6, 1, 0 }, SHRIEKERS)
        State.add_test_husk({ husk_id = "h1", position = { -2, 1, 0 } })
        answer_incidental()
        door("ms", "Overrun")
        State.resolve_decision({ destination = { -2, 1, 0 } })
        assert.are.equal("action_select_skill_position", pending_type(), "ending on the husk is refused")
        assert.are.equal(2, ap())
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.are.equal(2, State.units.ms.position[1], "passed over it")
        assert.is_truthy(State.husks.h1, "the husk is untouched")
    end)

    it("OV8. a free hit that defeats the mover cancels the move: no damage dealt", function()
        card_unit("ms", "player1", { 0, 1, 0 }, SHRIEKERS, 3)
        card_unit("adj", "player2", { -2, 1, 0 }, RAIDER)
        card_unit("e1", "player2", { 3, 1, 0 }, RAIDER) -- on the chord
        answer_incidental()
        die(15)
        door("ms", "Overrun")
        State.resolve_decision({ destination = { 6, 1, 0 } })
        assert.is_nil(State.units.ms)
        assert.are.equal(12, State.units.e1.health)
    end)

    it("OV6. the move fires a non-forced on_move_resolved with traversal 'base'", function()
        board()
        local moves = {}
        Events.on("on_move_resolved", function(p)
            table.insert(moves, p)
        end, { source_id = "s76_q1_moves" })
        answer_incidental()
        door("ms", "Overrun")
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.are.equal(1, #moves)
        assert.are.equal("ms", moves[1].unit_id)
        assert.is_falsy(moves[1].forced)
        assert.are.equal("base", moves[1].traversal)
    end)
end)

-- =========================================================================
describe("S76 Q1 -- Relocate (Behemoth Khuyakine)", function()
    local function board()
        card_unit("bh", "player1", { -5, 1, 0 }, BEHEMOTH)
        card_unit("e1", "player2", { 6.8, 1, 0 }, RAIDER) -- rim 0.3 from (5,0)
        card_unit("a1", "player1", { 5, 1, 2.2 }, RAIDER) -- rim 0.7 from (5,0)
        card_unit("far", "player2", { 5, 1, -5 }, RAIDER) -- rim 3.5
    end

    it("RL1. placed 10in away: each OTHER nearby unit (friend or foe) takes 2; the far one does not", function()
        board()
        answer_incidental()
        door("bh", "Relocate")
        assert.are.equal("action_select_skill_position", pending_type())
        State.resolve_decision({ destination = { 5, 1, 0 } })
        assert.are.equal(5, State.units.bh.position[1])
        assert.are.equal(10, State.units.e1.health)
        assert.are.equal(10, State.units.a1.health)
        assert.are.equal(12, State.units.far.health)
        assert.are.equal(14, State.units.bh.health, "never itself")
        assert.are.equal(0, ap())
    end)

    it("RL2. RL-a: 12.6in is refused (nothing spent); 12.3in is pulled onto 12", function()
        board()
        answer_incidental()
        door("bh", "Relocate")
        State.resolve_decision({ destination = { -5, 1, 12.6 } }) -- 12.6 > 12 + 0.5
        assert.are.equal("action_select_skill_position", pending_type())
        assert.are.equal(2, ap())
        assert.are.equal(0, State.units.bh.position[3])
        State.resolve_decision({ destination = { -5, 1, 12.3 } }) -- 12.3: pulled onto 12
        assert.is_true(math.abs(State.units.bh.position[3] - 12) < 0.01, "pulled to 12")
        assert.are.equal(0, ap())
    end)

    it("RL3. Provokes retaliation: an engaged enemy's free hit resolves BEFORE the place", function()
        board()
        card_unit("adj", "player2", { -7, 1, 0 }, RAIDER)
        local seen = outcomes()
        answer_incidental()
        die(15) -- 17 >= 12: 4, Resistance 1 -> 3
        door("bh", "Relocate")
        State.resolve_decision({ destination = { 5, 1, 0 } })
        assert.are.equal("adj", seen[1].attacker_id)
        assert.is_true(State.units.bh.health < 14, "the free hit landed")
        assert.are.equal(5, State.units.bh.position[1])
        assert.are.equal(12, State.units.adj.health, "the old neighbour is not nearby the new spot")
    end)

    it("RL4. a nearby unit at 2 health is defeated", function()
        board()
        State.units.e1.health = 2
        answer_incidental()
        door("bh", "Relocate")
        State.resolve_decision({ destination = { 5, 1, 0 } })
        assert.is_nil(State.units.e1)
    end)

    it("RL6. a free hit that defeats the Behemoth cancels the Place: nobody nearby is hit", function()
        board()
        State.units.bh.health = 2
        card_unit("adj", "player2", { -7, 1, 0 }, RAIDER)
        answer_incidental()
        die(15)
        door("bh", "Relocate")
        State.resolve_decision({ destination = { 5, 1, 0 } })
        assert.is_nil(State.units.bh)
        assert.are.equal(12, State.units.e1.health)
    end)

    it("RL7. RL-b: a short hop (2in) -- the Behemoth is never 'nearby' itself", function()
        card_unit("bh", "player1", { -5, 1, 0 }, BEHEMOTH)
        answer_incidental()
        door("bh", "Relocate")
        State.resolve_decision({ destination = { -3, 1, 0 } })
        assert.are.equal(-3, State.units.bh.position[1])
        assert.are.equal(14, State.units.bh.health)
    end)

    it("RL5. G30: no room (a model at the point) is refused before anything is spent", function()
        board()
        door("bh", "Relocate")
        State.resolve_decision({ destination = { 5, 1, -5 } })
        assert.are.equal("action_select_skill_position", pending_type())
        assert.are.equal(2, ap())
    end)
end)

-- =========================================================================
describe("S76 Q1 -- Soul Tithe (Siro, Hand of Law)", function()
    local function board()
        card_unit("si", "player1", { 0, 1, 0 }, SIRO)
        card_unit("al", "player1", { 4, 1, 0 }, RAIDER) -- rim 2.5
        card_unit("far", "player1", { 8, 1, 0 }, RAIDER) -- rim 6.5
        card_unit("en", "player2", { 0, 1, 3 }, RAIDER) -- rim 1.5, an enemy
        State.players.player1.echo = 1
    end

    it("ST1. 3 damage to the ally -> +3 echo", function()
        board()
        answer_incidental()
        door("si", "Soul Tithe")
        assert.are.equal("action_select_spell_target", pending_type())
        local ids = target_ids()
        assert.is_true(ids.al)
        assert.is_nil(ids.far, "6.5in is out of range")
        assert.is_nil(ids.en, "an enemy is not an ally")
        assert.is_nil(ids.si, "ANOTHER ally")
        State.resolve_decision({ target_id = "al" })
        assert.are.equal("action_select_spell_slot_number", pending_type())
        assert.are.same({ 1, 2, 3 }, option_values())
        State.resolve_decision({ card_name = 3 })
        assert.are.equal(9, State.units.al.health)
        assert.are.equal(4, State.players.player1.echo, "1 + 3")
        assert.are.equal(1, ap())
    end)

    it("ST2. ST-a: echo = damage SUFFERED -- Resistance 1 on the ally makes 3 into 2", function()
        board()
        card_unit("bh", "player1", { -4, 1, 0 }, BEHEMOTH) -- Resistance 1
        answer_incidental()
        door("si", "Soul Tithe")
        State.resolve_decision({ target_id = "bh" })
        State.resolve_decision({ card_name = 3 })
        assert.are.equal(12, State.units.bh.health, "14 - 2")
        assert.are.equal(3, State.players.player1.echo, "1 + 2")
    end)

    it("ST3. killing the ally is allowed; echo = the health it actually lost", function()
        board()
        State.units.al.health = 2
        answer_incidental()
        door("si", "Soul Tithe")
        State.resolve_decision({ target_id = "al" })
        State.resolve_decision({ card_name = 3 })
        assert.is_nil(State.units.al, "defeated")
        assert.are.equal(3, State.players.player1.echo, "1 + 2 (only 2 health to lose)")
    end)

    it("ST4. a composed enemy / far / self target is refused, AP untouched", function()
        board()
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("si")
        for _, bad in ipairs({ { "en", 3 }, { "far", 3 }, { "si", 3 }, { "al", 4 }, { "al", 0 } }) do
            local res
            APSkills.use_skill("si", "Soul Tithe", bad, function(r)
                res = r
            end)
            assert.is_false(res.valid, "refused: " .. bad[1] .. " " .. tostring(bad[2]))
        end
        assert.are.equal(2, ap())
        assert.are.equal(1, State.players.player1.echo)
        assert.are.equal(12, State.units.al.health)
    end)
end)
