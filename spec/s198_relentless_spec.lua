-- S198 -- RELENTLESS (Nar'Tak stage 1) and the item that grants it, Anga-Kith Fangs.
--
-- Card text (Anga-Kith Fangs, Attachment / Item / Elite, 1 echo, Primal Blood): "This unit gains:
-- Accuracy +1: This unit gets +1 ACC. Relentless: Damage dealt by this unit cannot be prevented,
-- absorbed, or reduced."
-- (Anga Ravager prints Relentless too, with Rend 4; supported since S200, spec/s200_ravager_knight_spec.lua.)
--
-- Builder's rulings of 2026-12-07 (docs/decisions.md, "Rule rulings", owner may overturn):
--   1. Relentless beats every effect whose text says prevent, absorb, reduce or "fewer".
--   2. It does not beat effects that do not use those words: Persist ("survives with 1 health"),
--      Distract and Disembody (they change the attack's result), Diehard (a health floor).
--   3. Damage INCREASES still apply to Relentless damage.
--   4. A ward is not offered and not spent against Relentless damage.
--   5. Rend's and Devastate's extra damage is damage dealt by the attacking unit.
--   6. (fix round F2 + F3) Damage from a unit's own attack or own ability is dealt by that unit, "deals"
--      or "suffers" alike (Bombardment's splash, Dire, Noxious Fumes, Death Throes, Trapjaw Chain, ...);
--      a unit's damage to itself never is; spells, hazards and reflected damage (Retribution) are not.
--   7. (fix round F4) Caldera's Fist: no prompt for an item on the unit suffering a Relentless hit.
--   8. OVERTURNED by the owner on 2026-12-10 (fix round F5 had read Relentless once, when the damage
--      starts). FAQ p24-25, a destroyed item's bonus no longer applies to the attack: when the attacker's
--      Relentless comes only from an item and its own Caldera's Fist destroys that item during the hit, the
--      hit is no longer Relentless from that moment -- the +2 still applies, and the prevent / absorb /
--      reduce effects work as against a normal hit (Combat.relentless_lost; describe "R10" below).
--
-- The flag is computed once at the top of Combat.apply_damage (Combat.is_relentless on the
-- context's source unit) and carried on the pipeline payload and on both window contexts that
-- apply_damage opens. Every unit here is a REAL CARD_DB row; Relentless arrives through the real
-- equip path (EffectRegistry.equip_attachment of Anga-Kith Fangs) unless a test says otherwise.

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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local FANGS = "Anga-Kith Fangs"
local RAIDER = "Boneclaw Raider" -- elite, ACC 2, POW 4/2, DEF 12, HP 12, Dash, Nimble
local CORPSE = "Stitched Corpse" -- Resistance 1, HP 8
local SHADE = "Umberland Shade" -- Phasing, HP 10
local KAR = "Kar-Mamok" -- seeker, Shielded 2, HP 14
local KNIGHT = "Knight of Astaris" -- Protection 1, HP 12
local CUSTODIAN = "Brighthold Custodian" -- Distract, Riposte, HP 10
local DEAD = "Dead-at-Arms" -- Persist, HP 10
local MUQ = "Muq'Tovor, Bodybreaker" -- unique, ACC 4, POW 5/3, Rend 5
local GUARDIAN = "Gateway Guardian" -- unique, DEF 15, HP 16, Resistance 1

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
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

---A unit from its real CARD_DB row; `extra` appends printed skills (the Anga Ravager stand-in).
local function card_unit(id, owner, pos, card_name, health, extra)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Equip Anga-Kith Fangs through the engine's equip path; the unit then has Relentless.
local function fangs(id)
    local ok, why = EffectRegistry.equip_attachment(id, FANGS)
    assert.is_true(ok == true, "equip refused: " .. tostring(why))
    assert.is_truthy(EffectRegistry.has_skill(id, "Relentless"), "Fangs grant Relentless")
    return id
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

---Answer prompts by type from `answers` (a value or a function of the decision); record every type seen.
local function answer(answers)
    local seen = {}
    State._decision_auto_resolver = function(d)
        seen[#seen + 1] = d.type
        local a = answers and answers[d.type]
        if type(a) == "function" then
            return a(d)
        end
        return a
    end
    return seen
end

local function has(list, v)
    for _, x in ipairs(list) do
        if x == v then
            return true
        end
    end
    return false
end

---An attack's damage context from `attacker`, with the scored result.
local function attack_ctx(attacker, result_type, amount)
    return {
        source = "attack",
        source_unit_id = attacker,
        source_context = {
            attack_result = result_type or "hit",
            attack = { result_type = result_type or "hit", damage = amount },
            attack_type = "melee",
        },
    }
end

---Apply `amount` asynchronously and return how many times the tail ran.
local function hit(target, amount, ctx)
    local done = 0
    Combat.apply_damage(target, amount, ctx, function()
        done = done + 1
    end)
    return done
end

-- ===========================================================================
describe("S198 R0 -- the item and the skill", function()
    it("Anga-Kith Fangs is a supported card printing Accuracy 1 and Relentless 1", function()
        local cd = CARD_DB[FANGS]
        assert.is_table(cd, "Fangs is in CARD_DB")
        assert.are.equal("attachment", cd.card_type)
        assert.are.equal("elite", cd.rank)
        assert.is_table(SKILL_DB["Relentless"], "Relentless is in SKILL_DB")
        assert.is_true(EffectRegistry.is_skill_implemented("Relentless"))
        assert.is_false(EffectRegistry.attachment_implementation(FANGS).dead)
    end)

    it("equipping grants +1 ACC and Relentless; unequipping takes both away", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        local before = Combat.effective_stat("A", "acc")
        fangs("A")
        assert.are.equal(before + 1, Combat.effective_stat("A", "acc"))
        assert.is_true(Combat.is_relentless("A", "T"))
        assert.is_true(EffectRegistry.unequip_attachment("A", FANGS) ~= false)
        assert.is_falsy(EffectRegistry.has_skill("A", "Relentless"))
        assert.is_false(Combat.is_relentless("A", "T"))
        assert.are.equal(before, Combat.effective_stat("A", "acc"))
    end)

    it("a unit's own damage to itself is not Relentless (a cost it pays is not damage it deals)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        fangs("A")
        assert.is_false(Combat.is_relentless("A", "A"))
        assert.is_false(Combat.is_relentless(nil, "A"))
    end)
end)

-- ===========================================================================
describe("S198 R1 -- each mitigator: control reduces, Relentless lands in full", function()
    it("Resistance (suffers 1 fewer)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        hit("T", 4, attack_ctx("A"))
        assert.are.equal(5, State.units.T.health, "control: 4 - 1")
        State.units.T.health = 8
        fangs("A")
        assert.are.equal(1, hit("T", 4, attack_ctx("A")))
        assert.are.equal(4, State.units.T.health, "Relentless: all 4")
    end)

    it("Shielded (suffers 2 fewer while refreshed)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, KAR)
        hit("T", 5, attack_ctx("A"))
        assert.are.equal(11, State.units.T.health, "control: 5 - 2")
        State.units.T.health = 14
        fangs("A")
        hit("T", 5, attack_ctx("A"))
        assert.are.equal(9, State.units.T.health)
    end)

    it("Phasing (prevents a graze's damage)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, SHADE)
        hit("T", 2, attack_ctx("A", "graze", 2))
        assert.are.equal(10, State.units.T.health, "control: the graze is prevented")
        fangs("A")
        hit("T", 2, attack_ctx("A", "graze", 2))
        assert.are.equal(8, State.units.T.health)
    end)

    it("Guardian's Aegis aura (Resistance 1 for nearby allies)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("B", "Guardian's Aegis") == true)
        assert.is_true(Movement.is_within("B", "T", 1), "fixture: T is nearby the bearer")
        hit("T", 4, attack_ctx("A"))
        assert.are.equal(9, State.units.T.health, "control: 4 - 1")
        State.units.T.health = 12
        fangs("A")
        hit("T", 4, attack_ctx("A"))
        assert.are.equal(8, State.units.T.health)
    end)

    it("Protection (absorb): no absorb is offered against Relentless", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("P", "player2", { 3, 1, 0 }, KNIGHT)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        assert.is_true(Movement.is_within("P", "T", 1), "fixture: the protector is nearby")
        local seen = answer({ damage_absorb = { absorb = true } })
        hit("T", 4, attack_ctx("A"))
        assert.is_true(has(seen, "damage_absorb"), "control: absorb offered")
        assert.are.equal(12, State.units.T.health, "control: absorbed")
        State.units.P.health = 12
        fangs("A")
        seen = answer({ damage_absorb = { absorb = true } })
        assert.are.equal(1, hit("T", 4, attack_ctx("A")))
        assert.is_false(has(seen, "damage_absorb"), "Relentless: nothing to absorb")
        assert.are.equal(8, State.units.T.health)
        assert.are.equal(12, State.units.P.health)
    end)

    it("Martyr's Vexillum (absorb)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("V", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("V", "Martyr's Vexillum") == true)
        local seen = answer({ damage_absorb = { absorb = true } })
        hit("T", 4, attack_ctx("A"))
        assert.is_true(has(seen, "damage_absorb"), "control: Vexillum offers")
        assert.are.equal(12, State.units.T.health, "control: absorbed")
        fangs("A")
        seen = answer({ damage_absorb = { absorb = true } })
        hit("T", 4, attack_ctx("A"))
        assert.is_false(has(seen, "damage_absorb"))
        assert.are.equal(8, State.units.T.health)
    end)

    it("Andravon's Protection (discard to prevent up to 3)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        assert.is_true(Legacies.register("player2", "Andravon's Protection"))
        State.players.player2.hand = { RAIDER, RAIDER }
        local seen = answer({ andravons_protection = { card_name = RAIDER } })
        hit("T", 4, attack_ctx("A"))
        assert.is_true(has(seen, "andravons_protection"), "control: offered")
        assert.are.equal(11, State.units.T.health, "control: 3 prevented")
        State.units.T.health = 12
        fangs("A")
        seen = answer({ andravons_protection = { card_name = RAIDER } })
        hit("T", 4, attack_ctx("A"))
        assert.is_false(has(seen, "andravons_protection"), "Relentless: not offered")
        assert.are.equal(8, State.units.T.health)
        assert.are.equal(1, #State.players.player2.hand, "no card was discarded for nothing")
    end)

    it("Caldera's Fist (defender's seat): offered against a plain hit, not raised against a Relentless one", function()
        -- Fix round F4: with the "2 fewer" option gone, the defender's seat would be asked only whether
        -- to add 2 to the damage its own unit suffers; the prompt is not raised for that.
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, RAIDER)
        assert.is_true(Legacies.register("player2", "Caldera's Fist"))
        assert.is_true(EffectRegistry.equip_attachment("T", "Scout's Boots") == true)
        local offered
        local seen = answer({
            calderas_fist = function(d)
                offered = d.context.options
                return nil
            end,
        })
        hit("T", 4, attack_ctx("A"))
        assert.is_true(has(seen, "calderas_fist"), "control: offered")
        assert.are.equal(2, #offered, "control: -2 and +2")
        State.units.T.health = 12
        fangs("A")
        offered = nil
        seen = answer({
            calderas_fist = function(d)
                offered = d.context.options
                return { card_name = d.context.options[1].name }
            end,
        })
        assert.are.equal(1, hit("T", 4, attack_ctx("A")))
        assert.is_false(has(seen, "calderas_fist"), "not raised: its only option would be +2 on its own unit")
        assert.is_nil(offered, "no options were put to the defender's seat")
        assert.are.equal(8, State.units.T.health, "4, nothing reduced, nothing added")
        assert.is_true(has(State.units.T.attachments, "Scout's Boots"), "the item was not destroyed")
    end)

    it("Caldera's Fist (attacker's seat): the '+2' half is still offered on a Relentless hit and applies", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, RAIDER)
        assert.is_true(Legacies.register("player1", "Caldera's Fist"))
        fangs("A")
        local offered
        local seen = answer({
            calderas_fist = function(d)
                offered = d.context.options
                for _, o in ipairs(d.context.options) do
                    if o.label:find("Fangs", 1, true) then
                        return { card_name = o.name }
                    end
                end
                return nil
            end,
        })
        hit("T", 4, attack_ctx("A"))
        assert.is_true(has(seen, "calderas_fist"), "the attacker's +2 is still a choice")
        assert.are.equal(1, #offered, "only +2: " .. tostring(offered and offered[1] and offered[1].label))
        assert.is_truthy(offered[1].label:find("+2", 1, true), offered[1].label)
        assert.are.equal(6, State.units.T.health, "4 + 2 extra, nothing reduced")
    end)

    it("a ward (Ward of Valcaris) is not offered against Relentless damage", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Ward of Valcaris" }
        State.players.player2.echo = 10
        hit("T", 4, attack_ctx("A"))
        assert.is_table(State.pending_decision, "control: the window offers the ward")
        assert.are.equal("swift_reaction", State.pending_decision.type)
        State.resolve_decision(nil)
        State.units.T.health = 12
        fangs("A")
        local done = hit("T", 4, attack_ctx("A"))
        assert.is_nil(State.pending_decision, "Relentless: no ward offered")
        assert.are.equal(1, done)
        assert.are.equal(8, State.units.T.health)
        assert.are.equal(1, #State.players.player2.hand)
        assert.are.equal(10, State.players.player2.echo)
        assert.is_false(
            SpellsSwift.is_reaction_live(
                "Shield of Andravos",
                "damage_about_to_be_dealt",
                { target_id = "T", relentless = true },
                "player2"
            )
        )
        assert.is_false(
            SpellsSwift.is_reaction_live(
                "Resonant Guard",
                "damage_about_to_be_dealt",
                { target_id = "T", relentless = true },
                "player2"
            )
        )
    end)

    it("an armed ward is not spent by Relentless damage and still works on the next hit", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("C", "player1", { 0, 1, 3 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "T", prevention = 5 }))
        fangs("A")
        hit("T", 4, attack_ctx("A"))
        assert.are.equal(8, State.units.T.health, "Relentless: the ward did not prevent")
        hit("T", 4, attack_ctx("C"))
        assert.are.equal(8, State.units.T.health, "the ward is still armed and prevents the next hit")
    end)

    it("an armed Resonant Guard is not spent by Relentless damage", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("C", "player1", { 0, 1, 3 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("resonant_guard", { target_id = "T", spell_count = 3 }))
        fangs("A")
        hit("T", 4, attack_ctx("A"))
        assert.are.equal(8, State.units.T.health)
        hit("T", 4, attack_ctx("C"))
        assert.are.equal(7, State.units.T.health, "the guard prevents 3 of the next hit")
    end)

    it("Price of Devotion is not offered against lethal Relentless damage", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER, 3)
        card_unit("S", "player2", { 6, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Price of Devotion" }
        State.players.player2.echo = 10
        hit("T", 4, attack_ctx("A"))
        assert.is_table(State.pending_decision, "control: offered")
        assert.are.equal("ally_lethal_damage", State.pending_decision.context.window_type)
        State.resolve_decision(nil)
        State.units.T.health = 3
        fangs("A")
        local done = hit("T", 4, attack_ctx("A"))
        assert.is_nil(State.pending_decision, "Relentless: not offered")
        assert.are.equal(1, done)
        assert.are.equal(0, State.units.T.health, "the lethal blow lands")
        assert.is_false(
            SpellsSwift.is_reaction_live(
                "Price of Devotion",
                "ally_lethal_damage",
                { target_id = "T", relentless = true },
                "player2"
            )
        )
    end)

    it("Price of Devotion's resolver refuses a Relentless trigger even if answered", function()
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER, 3)
        card_unit("S", "player2", { 6, 1, 0 }, RAIDER)
        local ctx = { target_id = "T", amount = 4, relentless = true }
        local r = SpellsSwift._swift_resolvers["price_of_devotion"]({}, { "T", "S", 3 }, "player2", ctx, function() end)
        assert.is_falsy(r)
        assert.is_nil(ctx.damage_prevented)
        assert.is_table(State.units.S, "no ally was sacrificed")
    end)

    it("Rush of Salvation is not offered against a Relentless attacker, and its absorber is ignored", function()
        card_unit("A", "player1", { 0, 1, 0 }, "Akhenzan Shieldmage")
        card_unit("D", "player2", { 9.4, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 11, 1, 0 }, RAIDER, 3)
        fangs("A")
        assert.is_true(Combat.validate_ranged_attack("A", "D").valid, "fixture: the shot is legal")
        activate("A")
        State.players.player2.hand = { "Rush of Salvation" }
        State.players.player2.echo = 20
        die(20) -- a critical hit: 3 + 2 = 5
        local result
        Actions.perform_attack("A", "D", "ranged", function(r)
            result = r
        end)
        assert.is_nil(State.pending_decision, "Rush not offered: " .. chat())
        assert.is_table(result, chat())
        assert.are.equal(7, State.units.D.health, "the defender takes all 5")
        assert.are.equal(3, State.units.B.health)
        -- The damage site itself: an absorber named against a Relentless attacker is ignored.
        State.units.D.health = 12
        local n = 0
        Actions.apply_attack_damage("A", "D", "B", { damage = 4, result_type = "hit" }, attack_ctx("A"), function()
            n = n + 1
        end)
        assert.are.equal(1, n)
        assert.are.equal(8, State.units.D.health)
        assert.are.equal(3, State.units.B.health)
    end)

    ---The Rush of Salvation fixture of the test above: a Shieldmage shooting a Raider, a 3-health
    ---Raider nearby to run in. Returns the attack's result holder.
    local function rush_board()
        card_unit("A", "player1", { 0, 1, 0 }, "Akhenzan Shieldmage")
        card_unit("D", "player2", { 9.4, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 11, 1, 0 }, RAIDER, 3)
        assert.is_true(Combat.validate_ranged_attack("A", "D").valid, "fixture: the shot is legal")
        activate("A")
        State.players.player2.hand = { "Rush of Salvation" }
        State.players.player2.echo = 20
        die(20) -- a critical hit: 3 + 2 = 5
        local box = {}
        Actions.perform_attack("A", "D", "ranged", function(r)
            box.result = r
        end)
        return box
    end

    it("control: Rush of Salvation IS offered against the same attacker without Fangs, and absorbs", function()
        local box = rush_board()
        assert.is_table(State.pending_decision, "Rush offered: " .. chat())
        State.resolve_decision({ card_name = "Rush of Salvation" })
        State.resolve_decision({ target_id = "B" })
        State.resolve_decision({ destination = { 11.4, 1, 0 } })
        assert.is_table(box.result, chat())
        assert.is_nil(State.units.B, "the absorber took the 5")
        assert.are.equal(12, State.units.D.health)
    end)

    it("perform_attack's own gate: an absorber named before the attacker became Relentless is ignored", function()
        -- Not reachable from a seat (the window does not offer Rush against a Relentless attacker); this
        -- pins the damage-time gate in Actions.perform_attack on its own.
        local box = rush_board()
        assert.is_table(State.pending_decision, "Rush offered: " .. chat())
        State.resolve_decision({ card_name = "Rush of Salvation" })
        State.resolve_decision({ target_id = "B" })
        fangs("A")
        State.resolve_decision({ destination = { 11.4, 1, 0 } })
        assert.is_table(box.result, chat())
        assert.are.equal(3, State.units.B and State.units.B.health, "the absorber is ignored: " .. chat())
        assert.are.equal(7, State.units.D.health, "the defender takes all 5")
    end)

    -- S289 (December 2026 FAQ, ATTACK p12; owner): Devastate and Rend are part of the attack's damage
    -- (Templates.attack_riders), so the attack's own absorber gate covers them. Was: "the Rend / Devastate extra
    -- damage's own gate: a Rush absorber on the event is ignored" (their own on_attack_resolved apply is gone).
    it("Devastate rides no on_attack_resolved event any more (no damage of its own)", function()
        card_unit("M", "player1", { 0, 1, 0 }, "Rogarth, the Breaker", nil, { { name = "Relentless", level = 1 } })
        card_unit("D", "player2", { 1.6, 1, 0 }, GUARDIAN)
        Events.fire("on_attack_resolved", {
            attacker_id = "M",
            target_id = "D",
            attack_type = "melee",
            result = { result_type = "crit_hit", is_critical = true, damage = 8 },
        })
        assert.are.equal(16, State.units.D.health)
    end)

    it("Devastate's extra damage is the Relentless unit's damage (vs Resistance)", function()
        local function crit(relentless)
            card_unit("M", "player1", { 0, 1, 0 }, "Rogarth, the Breaker", nil, relentless and {
                { name = "Relentless", level = 1 },
            } or nil)
            card_unit("G", "player2", { 1.6, 1, 0 }, GUARDIAN)
            assert.is_true(Combat.validate_melee_attack("M", "G").valid, "fixture: the swing is legal")
            activate("M")
            die(20) -- a critical hit: POW 6 + 2 = 8, then Devastate 2
            Actions.perform_attack("M", "G", "melee", function() end)
            return State.units.G.health
        end
        -- S289: one instance with the attack (was 8 - 1 and 2 - 1)
        assert.are.equal(16 - 9, crit(false), "control: (8 + 2) - 1: " .. chat())
        reset_all()
        assert.are.equal(16 - 8 - 2, crit(true), "Relentless: 8 and 2 unreduced: " .. chat())
    end)
end)

-- ===========================================================================
describe("S198 R2 -- what Relentless does not beat", function()
    it("Persist still saves the unit at 1 health", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, DEAD)
        fangs("A")
        local seen = answer({ persist = { persist = true } })
        hit("T", 12, attack_ctx("A"))
        assert.is_true(has(seen, "persist"))
        assert.are.equal(1, State.units.T.health)
    end)

    it("Distract still turns the hit into a critical graze", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CUSTODIAN)
        fangs("A")
        local seen = answer({ distract = { distract = true } })
        hit("T", 4, attack_ctx("A"))
        assert.is_true(has(seen, "distract"))
        assert.are.equal(9, State.units.T.health, "a critical graze: 1")
    end)

    it("Diehard (a health floor) still holds the unit at 1", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER, 3)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("floor_health", { target_id = "T", floor = 1 }))
        fangs("A")
        hit("T", 6, attack_ctx("A"))
        assert.are.equal(1, State.units.T.health)
        assert.is_true(
            SpellsSwift.is_reaction_live(
                "Diehard",
                "damage_about_to_be_dealt",
                { target_id = "T", relentless = true },
                "player2"
            )
        )
    end)

    it("Disembody still turns a Relentless hit into a graze", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.5, 1, 0 }, RAIDER)
        fangs("A")
        assert.is_true(Combat.validate_melee_attack("A", "D").valid, "fixture: the swing is legal")
        activate("A")
        State.players.player2.hand = { "Disembody" }
        State.players.player2.echo = 10
        die(15) -- 15 + 3 ACC = 18 vs DEF 12: a hit, POW 4
        Actions.perform_attack("A", "D", "melee", function() end)
        assert.is_table(State.pending_decision, "Disembody offered: " .. chat())
        assert.are.equal("hit_scored", State.pending_decision.context.window_type)
        State.resolve_decision({ card_name = "Disembody", targets = { "D" } })
        local guard = 0
        while State.pending_decision and State.pending_decision.type ~= "action_choose_action" and guard < 5 do
            guard = guard + 1
            State.resolve_decision(nil)
        end
        assert.are.equal(10, State.units.D.health, "a graze: POW 2, unreduced: " .. chat())
    end)
end)

-- ===========================================================================
describe("S198 R3 -- increases still apply", function()
    it("Frailty adds to Relentless damage, and Resistance does not take it off", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("apply_frailty", { target_id = "T", frailty_level = 2 }))
        hit("T", 3, attack_ctx("A"))
        assert.are.equal(4, State.units.T.health, "control: 3 - 1 + 2")
        State.units.T.health = 8
        fangs("A")
        hit("T", 3, attack_ctx("A"))
        assert.are.equal(3, State.units.T.health, "Relentless: 3 + 2")
    end)
end)

-- ===========================================================================
describe("S198 R5 -- Rend's extra damage is the Relentless unit's damage", function()
    local function two_swings(attacker)
        card_unit("G", "player2", { 1.6, 1, 0 }, GUARDIAN)
        assert.is_true(Combat.validate_melee_attack(attacker, "G").valid, "fixture: the swing is legal")
        activate(attacker)
        die(15)
        Actions.perform_attack(attacker, "G", "melee", function() end)
        State.current_activation.ap = 1
        Actions.perform_attack(attacker, "G", "melee", function() end)
    end

    -- S289: Rend is part of the second hit's damage (was: a third instance, reduced on its own)
    it("control: Muq'Tovor without Fangs -- Resistance takes 1 off each of the two hits", function()
        card_unit("M", "player1", { 0, 1, 0 }, MUQ)
        two_swings("M")
        assert.are.equal(3, State.units.G.health, "16 - 4 - (10 - 1): " .. chat())
    end)

    it("Muq'Tovor with Fangs: both hits and Rend 5 land unreduced", function()
        card_unit("M", "player1", { 0, 1, 0 }, MUQ)
        fangs("M")
        two_swings("M")
        assert.are.equal(1, State.units.G.health, "16 - 5 - 5 - 5: " .. chat())
    end)

    it("a unit printing Relentless and Rend (the Anga Ravager shape, skills on the unit)", function()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER, nil, {
            { name = "Relentless", level = 1 },
            { name = "Rend", level = 3 },
        })
        assert.is_true(Combat.is_relentless("M", "G"))
        two_swings("M")
        assert.are.equal(5, State.units.G.health, "16 - 4 - 4 - 3: " .. chat())
    end)

    it("the Rend bonus apply carries the attacker as its source", function()
        card_unit("M", "player1", { 0, 1, 0 }, MUQ)
        local sources = {}
        Events.on("on_damage_about_to_be_dealt", function(p)
            sources[#sources + 1] = tostring(p.source_unit_id) .. ":" .. tostring(p.relentless == true)
        end, { source_id = "s198_probe", priority = 1 })
        fangs("M")
        two_swings("M")
        -- S289: two applies, Rend inside the second (was three)
        assert.are.same({ "M:true", "M:true" }, sources)
    end)
end)

-- ===========================================================================
describe("S198 R6 -- damage with no source unit is unaffected", function()
    it("spell and terrain damage are still reduced", function()
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        hit("T", 3, { source = "spell" })
        assert.are.equal(6, State.units.T.health)
        hit("T", 3, { source = "terrain" })
        assert.are.equal(4, State.units.T.health)
    end)

    it("the flag rides the payload and both window contexts only for a Relentless source", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER, 3)
        fangs("A")
        local wins = {}
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(w, ctx, on_done)
            wins[w] = ctx and ctx.relentless
            return real(w, ctx, on_done)
        end
        local flags = {}
        Events.on("on_damage_about_to_be_dealt", function(p)
            flags[#flags + 1] = p.relentless == true
        end, { source_id = "s198_probe", priority = 1 })
        hit("T", 4, attack_ctx("A"))
        SpellsSwift.check_timing_window = real
        assert.is_true(wins.damage_about_to_be_dealt == true)
        assert.is_true(wins.ally_lethal_damage == true)
        assert.are.same({ true }, flags)
        card_unit("U", "player2", { 6, 1, 0 }, RAIDER)
        flags = {}
        hit("U", 2, { source = "spell" })
        assert.are.same({ false }, flags)
    end)
end)

-- ===========================================================================
describe("S198 R7 -- census of the damage pipeline's handlers", function()
    -- Every place in the shipped engine that registers on on_damage_about_to_be_dealt, by file, with its
    -- Relentless class: "beaten" (returns early or offers less on payload.relentless), "kept" (rules text
    -- does not prevent, absorb or reduce), "increase". A new registration makes the count differ and this
    -- goes red: decide its class, gate it if it is beaten, and add it here.
    local CENSUS = {
        ["effects/templates.lua"] = {
            { "damage_reduction (Resistance, Shielded)", "beaten" },
            { "damage_reduction_aura (Guardian's Aegis)", "beaten" },
            { "graze_immunity (Phasing)", "beaten" },
            { "empower_damage (Empower Spell)", "increase" },
            { "witchcraft (Witchcraft)", "increase" },
            { "interactive_persist (Persist)", "kept" },
            { "interactive_protection (Protection)", "beaten" },
            { "interactive_distract (Distract)", "kept" },
        },
        ["effects/legacies.lua"] = {
            { "Andravon's Protection", "beaten" },
            { "Caldera's Fist (its -2 option; +2 and the destroyed-item recompute kept)", "beaten" },
            { "Martyr's Vexillum", "beaten" },
            -- S289 (December 2026 FAQ p26): a Spirit acting through Last Wail is not defeated again by a retaliation
            -- (health floored at 1, as Diehard): not a prevention
            { "Last Wail's retaliation floor", "kept" },
        },
        ["effects/spells.lua"] = {
            { "apply_frailty (Writhing Pain)", "increase" },
            -- S235: the defender ignores the spell (Spell Immunity), not a prevention, so Relentless leaves it
            { "rites_of_might's Spell Immunity question (S235)", "kept" },
        },
        ["effects/spells_swift.lua"] = {
            { "prevent_damage (Ward of Valcaris, Shield of Andravos)", "beaten" },
            { "floor_health (Diehard)", "kept" },
            { "resonant_guard (Resonant Guard)", "beaten" },
        },
    }

    local function count_registrations(text)
        local n = 0
        for _ in text:gmatch('on%s*%(%s*"on_damage_about_to_be_dealt"') do
            n = n + 1
        end
        for _ in text:gmatch('on_recipe%s*%(%s*"on_damage_about_to_be_dealt"') do
            n = n + 1
        end
        return n
    end

    -- Fix round F8, the census's limit: it counts LITERAL registrations. A registration whose event name
    -- is a variable gets past it. Those are pinned here per file with what each one is, so a NEW one
    -- (in any shipped file) makes the count differ and goes red -- it must then be read by hand: does
    -- it ever register on on_damage_about_to_be_dealt, and if so, what is its class? What this still
    -- cannot see: a registration split over lines with the event name on the next line, or made
    -- through an alias of Events.on (none exist today).
    local VARIABLE_NAME_REGISTRATIONS = {
        -- Events.on_recipe's own body (it forwards to Events.on); its callers are counted above.
        ["events.lua"] = 1,
        -- Templates.register_effect's local `on` wrapper; its callers are counted above (`on("...`).
        ["effects/templates.lua"] = 1,
        -- the agent journal (AV.journal_register over AV.JOURNAL_EVENTS, which lists
        -- on_damage_about_to_be_dealt): an observer -- it records the payload, changes nothing.
        ["agent_view.lua"] = 1,
    }

    local function count_variable_registrations(text)
        local n = 0
        for line in text:gmatch("[^\r\n]+") do
            if not line:match("^%s*function") and not line:match("^%s*%-%-") then
                for _ in line:gmatch("Events%.on%s*%(%s*[%a_]") do
                    n = n + 1
                end
                for _ in line:gmatch("Events%.on_recipe%s*%(%s*[%a_]") do
                    n = n + 1
                end
            end
        end
        return n
    end

    it("every shipped module's registrations are classified", function()
        local f = assert(io.open("lua/_build_order.txt", "r"))
        local order = f:read("*a")
        f:close()
        local found, variable = {}, {}
        for line in order:gmatch("[^\r\n]+") do
            local name = line:match("^%s*(.-)%s*$")
            if name ~= "" and name ~= "test_harness.lua" then
                local h = io.open("lua/" .. name, "r")
                if h then
                    local text = h:read("*a")
                    h:close()
                    local n = count_registrations(text)
                    if n > 0 then
                        found[name] = n
                    end
                    local v = count_variable_registrations(text)
                    if v > 0 then
                        variable[name] = v
                    end
                end
            end
        end
        for name, n in pairs(found) do
            assert.is_table(CENSUS[name], name .. " registers " .. n .. " damage-pipeline handler(s) unclassified")
            assert.are.equal(#CENSUS[name], n, name .. ": a handler was added or removed; classify it for Relentless")
        end
        for name in pairs(CENSUS) do
            assert.is_not_nil(found[name], name .. " no longer registers on the pipeline; update the census")
        end
        for name, v in pairs(variable) do
            assert.are.equal(
                VARIABLE_NAME_REGISTRATIONS[name],
                v,
                name .. ": a registration through a variable event name was added or removed; read it by hand"
            )
        end
        for name in pairs(VARIABLE_NAME_REGISTRATIONS) do
            assert.is_not_nil(variable[name], name .. ": its pinned variable-name registration is gone")
        end
    end)

    it(
        "a board holding every beaten mitigator at once lets Relentless land in full, nothing offered or spent",
        function()
            card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER, 5)
            card_unit("P", "player2", { 3, 1, 0 }, KNIGHT)
            card_unit("V", "player2", { 4.5, 1, 1.5 }, RAIDER)
            card_unit("B", "player2", { 6, 1, 0 }, RAIDER)
            assert.is_true(EffectRegistry.equip_attachment("V", "Martyr's Vexillum") == true)
            assert.is_true(EffectRegistry.equip_attachment("B", "Guardian's Aegis") == true)
            assert.is_true(Legacies.register("player2", "Andravon's Protection"))
            assert.is_true(Legacies.register("player2", "Caldera's Fist"))
            assert.is_true(EffectRegistry.equip_attachment("T", "Scout's Boots") == true)
            State.players.player2.hand = { RAIDER, "Ward of Valcaris", "Resonant Guard", "Price of Devotion" }
            State.players.player2.discard = { "Ward of Valcaris", "Ward of Valcaris" }
            State.players.player2.echo = 20
            activate("A")
            assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "T", prevention = 5 }))
            assert.is_table(Spells.arm_activation_effect("resonant_guard", { target_id = "T", spell_count = 2 }))
            fangs("A")
            local offered = {}
            local seen = answer({
                calderas_fist = function(d)
                    for _, o in ipairs(d.context.options) do
                        offered[#offered + 1] = o.label
                    end
                    return nil
                end,
            })
            local done = hit("T", 6, attack_ctx("A"))
            assert.are.equal(1, done)
            assert.is_nil(State.pending_decision)
            for _, t in ipairs(seen) do
                assert.is_true(t == "calderas_fist", "nothing but Caldera's +2 is offered; saw " .. t)
            end
            for _, label in ipairs(offered) do
                assert.is_falsy(label:find("-2", 1, true), "no '2 fewer': " .. label)
            end
            assert.are.equal(0, State.units.T.health, "5 - 6: nothing taken off, Price of Devotion not offered")
            assert.are.equal(4, #State.players.player2.hand, "no discard, no swift played")
            assert.are.equal(20, State.players.player2.echo)
            local armed = 0
            for _, rec in ipairs(State.activation_spell_effects or {}) do
                if rec.kind == "prevent_damage" or rec.kind == "resonant_guard" then
                    armed = armed + 1
                end
            end
            assert.are.equal(2, armed, "both armed preventions are still there")
        end
    )
end)

-- ===========================================================================
describe("S198 R8 -- damage from a unit's own abilities is damage dealt by that unit", function()
    -- Builder's ruling (fix round F2 + F3, docs/decisions.md): a unit's own attack or one of its own
    -- abilities deals the damage it causes, whether the text says "deals" or "suffers". Each case: the
    -- bearer without Relentless (control: Resistance takes 1 off), then with it (all of it lands).
    local function with_relentless(on)
        return on and { { name = "Relentless", level = 1 } } or nil
    end

    it("Bombardment's splash", function()
        local function bombard(on)
            card_unit("S", "player1", { 0, 1, 0 }, "Sek'Takar, Scarred Arsonist", nil, with_relentless(on))
            card_unit("D", "player2", { 6, 1, 0 }, RAIDER)
            card_unit("C", "player2", { 7.6, 1, 0 }, CORPSE)
            activate("S")
            die(18)
            local result
            APSkills.use_skill("S", "Bombardment", { "D" }, function(r)
                result = r
            end)
            assert.is_true(result and result.valid, chat())
            return State.units.C.health
        end
        assert.are.equal(8 - 2, bombard(false), "control: 3 - 1: " .. chat())
        reset_all()
        assert.are.equal(8 - 3, bombard(true), "Relentless: all 3: " .. chat())
    end)

    it("Dire (an engaged enemy suffers damage as it activates)", function()
        local function dire(on)
            card_unit("R", "player1", { 0, 1, 0 }, "Bloodfeast Raptor", nil, with_relentless(on))
            card_unit("C", "player2", { 1.5, 1, 0 }, CORPSE)
            activate("C")
            return State.units.C.health
        end
        assert.are.equal(8 - 2, dire(false), "control: Dire 3 - 1: " .. chat())
        reset_all()
        assert.are.equal(8 - 3, dire(true), "Relentless: all 3: " .. chat())
    end)

    it("Noxious Fumes (an enemy within 6 inches is dealt damage as it activates)", function()
        local function fumes(on)
            card_unit("P", "player1", { 0, 1, 0 }, "Revalis Penitent", nil, with_relentless(on))
            card_unit("C", "player2", { 4, 1, 0 }, CORPSE)
            activate("C")
            return State.units.C.health
        end
        assert.are.equal(8 - 1, fumes(false), "control: 2 - 1: " .. chat())
        reset_all()
        assert.are.equal(8 - 2, fumes(true), "Relentless: all 2: " .. chat())
    end)

    it("Death Throes, on both arms of the defeat (with and without a completion)", function()
        local function throes(on, async)
            card_unit("B", "player1", { 0, 1, 0 }, "Cursehost Boar", 1, with_relentless(on))
            card_unit("C", "player2", { 1.5, 1, 0 }, CORPSE)
            State.units.B.health = 0
            if async then
                Combat.process_defeat("B", nil, function() end)
            else
                Combat.process_defeat("B", nil)
            end
            assert.is_nil(State.units.B, "fixture: the Boar is defeated")
            return State.units.C.health
        end
        assert.are.equal(8 - 2, throes(false, true), "control (async): 3 - 1: " .. chat())
        reset_all()
        assert.are.equal(8 - 3, throes(true, true), "Relentless (async): all 3: " .. chat())
        reset_all()
        assert.are.equal(8 - 2, throes(false, false), "control (sync): 3 - 1: " .. chat())
        reset_all()
        assert.are.equal(8 - 3, throes(true, false), "Relentless (sync): all 3: " .. chat())
    end)

    it("Trapjaw Chain (an enemy it pulls into engagement suffers 3), on both arms", function()
        local function trapjaw(on, async)
            card_unit("J", "player1", { 0, 1, 0 }, RAIDER, nil, with_relentless(on))
            assert.is_true(EffectRegistry.equip_attachment("J", "Trapjaw Chain") == true)
            card_unit("C", "player2", { 1.5, 1, 0 }, CORPSE)
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with("C", "J"), "fixture: pulled into engagement")
            local ev = {
                unit_id = "C",
                forced = true,
                force_type = "pull",
                puller_id = "J",
                was_engaged_with_puller = false,
                continuations = async and {} or nil,
            }
            Events.fire("on_move_resolved", ev)
            if async then
                local i = 0
                local function drain()
                    i = i + 1
                    if ev.continuations[i] then
                        ev.continuations[i](drain)
                    end
                end
                drain()
            end
            return State.units.C.health
        end
        assert.are.equal(8 - 2, trapjaw(false, true), "control (async): 3 - 1: " .. chat())
        reset_all()
        assert.are.equal(8 - 3, trapjaw(true, true), "Relentless (async): all 3: " .. chat())
        reset_all()
        assert.are.equal(8 - 2, trapjaw(false, false), "control (sync): 3 - 1: " .. chat())
        reset_all()
        assert.are.equal(8 - 3, trapjaw(true, false), "Relentless (sync): all 3: " .. chat())
    end)

    it("a unit's damage to itself is still not Relentless (Recoil-type self damage)", function()
        card_unit("P", "player1", { 0, 1, 0 }, "Revalis Penitent", nil, {
            { name = "Relentless", level = 1 },
            { name = "Resistance", level = 1 },
        })
        activate("P")
        assert.are.equal(
            CARD_DB["Revalis Penitent"] and Bridge._map_card_stats(CARD_DB["Revalis Penitent"]).hp - 1,
            State.units.P.health,
            "Decaying 2 less its own Resistance 1: " .. chat()
        )
    end)
end)

-- ===========================================================================
describe("S198 R9 -- Trial of Stone: each swing is the swinging unit's damage", function()
    local function trial(ally_card, defender_card, relentless_on)
        card_unit("a", "player1", { 0, 1, 0 }, ally_card, nil, relentless_on == "a" and {
            { name = "Relentless", level = 1 },
        } or nil)
        card_unit("d", "player2", { 1.6, 1, 0 }, defender_card, nil, relentless_on == "d" and {
            { name = "Relentless", level = 1 },
        } or nil)
        activate("a")
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        State.players.player1.deck = { RAIDER, RAIDER }
        State.players.player2.deck = { RAIDER, RAIDER }
        die(15)
        local res = Spells.play_spell("player1", "Trial of Stone", { "a", "d" })
        assert.is_true(res and res.valid ~= false, chat())
    end

    it("the ally's swing: a Relentless ally's 4 lands in full on a Resistance defender", function()
        trial(RAIDER, CORPSE, nil)
        assert.are.equal(8 - 3, State.units.d.health, "control: 4 - 1: " .. chat())
        reset_all()
        trial(RAIDER, CORPSE, "a")
        assert.are.equal(8 - 4, State.units.d.health, "Relentless: all 4: " .. chat())
    end)

    it("the defender's swing: a Relentless defender's 4 lands in full on a Resistance ally", function()
        trial(CORPSE, RAIDER, nil)
        assert.are.equal(8 - 3, State.units.a.health, "control: 4 - 1: " .. chat())
        reset_all()
        trial(CORPSE, RAIDER, "d")
        assert.are.equal(8 - 4, State.units.a.health, "Relentless: all 4: " .. chat())
    end)
end)

-- ===========================================================================
describe("S198 R10 -- owner's ruling 2026-12-10: the attacker's Caldera's Fist destroys its Fangs", function()
    -- FAQ p24-25 (a destroyed item's bonus no longer applies to the attack). When the attacker's Relentless
    -- comes only from Anga-Kith Fangs and its own seat's Caldera's Fist destroys the Fangs during the hit, the
    -- hit is not Relentless from that moment: the +2 applies, and the prevent / absorb / reduce effects work
    -- as against a normal hit. Printed Relentless, or another surviving source, keeps it.

    ---Answer the attacker's Caldera's Fist with the "+2" option naming `item` (nil: decline). Returns the
    ---list of prompt types seen and a box with the options the attacker's seat was offered.
    local function caldera_picks(item, extra)
        local box = {}
        local answers = extra or {}
        answers.calderas_fist = function(d)
            if d.player_key ~= "player1" then
                local f = extra and extra.defender_caldera
                return f and f(d) or nil
            end
            box.offered = d.context.options
            if not item then
                return nil
            end
            for _, o in ipairs(d.context.options) do
                if o.label:find(item, 1, true) and o.label:find("+2", 1, true) then
                    return { card_name = o.name }
                end
            end
            return nil
        end
        return answer(answers), box
    end

    local function caldera_board(target_card, target_health)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, target_card, target_health)
        assert.is_true(Legacies.register("player1", "Caldera's Fist"))
        fangs("A")
    end

    it("(a) Fangs destroyed for +2: the defender's Resistance reduces the hit (4 + 2 - 1)", function()
        caldera_board(CORPSE)
        local seen = caldera_picks(FANGS)
        assert.are.equal(1, hit("T", 4, attack_ctx("A")))
        assert.is_true(has(seen, "calderas_fist"), "the attacker's seat was asked")
        assert.is_false(has(State.units.A.attachments, FANGS), "the Fangs were destroyed")
        assert.is_false(Combat.is_relentless("A", "T"), "A no longer has Relentless")
        assert.are.equal(8 - 5, State.units.T.health, "4 + 2 extra - 1 Resistance: " .. chat())
    end)

    it("(a) Shielded reduces it too (5 + 2 - 2)", function()
        caldera_board(KAR)
        caldera_picks(FANGS)
        hit("T", 5, attack_ctx("A"))
        assert.are.equal(14 - 5, State.units.T.health, chat())
    end)

    it("(a) an armed ward prevents the rest of the hit and is spent", function()
        caldera_board(RAIDER)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "T", prevention = 5 }))
        caldera_picks(FANGS)
        hit("T", 4, attack_ctx("A"))
        assert.are.equal(12 - 1, State.units.T.health, "4 + 2 - 5 prevented: " .. chat())
        local armed = 0
        for _, rec in ipairs(State.activation_spell_effects or {}) do
            if rec.kind == "prevent_damage" then
                armed = armed + 1
            end
        end
        assert.are.equal(0, armed, "the ward was spent")
    end)

    it("(a) Protection is offered after the destruction and absorbs the hit", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("P", "player2", { 3, 1, 0 }, KNIGHT)
        card_unit("T", "player2", { 4.5, 1, 0 }, RAIDER)
        assert.is_true(Movement.is_within("P", "T", 1), "fixture: the protector is nearby")
        assert.is_true(Legacies.register("player1", "Caldera's Fist"))
        fangs("A")
        local seen = caldera_picks(FANGS, { damage_absorb = { absorb = true } })
        assert.are.equal(1, hit("T", 4, attack_ctx("A")))
        local ci, ai
        for i, t in ipairs(seen) do
            if t == "calderas_fist" and not ci then
                ci = i
            elseif t == "damage_absorb" and not ai then
                ai = i
            end
        end
        assert.is_truthy(ci, "Caldera's Fist asked")
        assert.is_truthy(ai, "absorb offered once the hit is no longer Relentless: " .. table.concat(seen, ","))
        assert.is_true(ci < ai, "the absorb comes after the destruction")
        assert.are.equal(12, State.units.T.health, "the protector took it")
        assert.is_true(State.units.P.health < 12, "the protector absorbed the 6")
    end)

    it("(a) the re-raised absorb comes before a Persist already queued (spliced after Caldera's Fist)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("P", "player2", { 3, 1, 0 }, KNIGHT)
        card_unit("T", "player2", { 4.5, 1, 0 }, DEAD, 5)
        assert.is_true(Movement.is_within("P", "T", 1), "fixture: the protector is nearby")
        assert.is_true(Legacies.register("player1", "Caldera's Fist"))
        fangs("A")
        local seen = caldera_picks(FANGS, { damage_absorb = { absorb = true }, persist = { persist = true } })
        hit("T", 4, attack_ctx("A"))
        local order = {}
        for _, t in ipairs(seen) do
            if t == "damage_absorb" or t == "persist" then
                order[#order + 1] = t
            end
        end
        assert.are.equal("damage_absorb", order[1], "absorb first: " .. table.concat(seen, ","))
        assert.are.equal(5, State.units.T.health, "the protector took the 6; Persist had nothing to save")
    end)

    it("(a) Price of Devotion is offered against the now non-Relentless lethal hit", function()
        caldera_board(RAIDER, 5)
        card_unit("S", "player2", { 3, 1, 0 }, RAIDER)
        State.players.player2.hand = { "Price of Devotion" }
        State.players.player2.echo = 10
        local windows = {}
        caldera_picks(FANGS, {
            swift_reaction = function(d)
                windows[#windows + 1] = d.context.window_type
                return nil -- declined
            end,
        })
        local done = hit("T", 4, attack_ctx("A"))
        assert.is_true(has(windows, "ally_lethal_damage"), "Price of Devotion offered: " .. chat())
        assert.are.equal(1, done)
        assert.are.equal(0, State.units.T.health, "declined: 4 + 2 lands")
    end)

    it("(b) a printed-Relentless attacker destroying another item stays Relentless", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER, nil, { { name = "Relentless", level = 1 } })
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        assert.is_true(Legacies.register("player1", "Caldera's Fist"))
        assert.is_true(EffectRegistry.equip_attachment("A", "Scout's Boots") == true)
        caldera_picks("Scout's Boots")
        hit("T", 4, attack_ctx("A"))
        assert.is_false(has(State.units.A.attachments, "Scout's Boots"), "the Boots were destroyed")
        assert.are.equal(8 - 6, State.units.T.health, "4 + 2, nothing reduced: " .. chat())
    end)

    it("(b) a printed-Relentless attacker destroying its Fangs stays Relentless (another source survives)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER, nil, { { name = "Relentless", level = 1 } })
        card_unit("T", "player2", { 1.5, 1, 0 }, CORPSE)
        assert.is_true(Legacies.register("player1", "Caldera's Fist"))
        fangs("A")
        caldera_picks(FANGS)
        hit("T", 4, attack_ctx("A"))
        assert.is_false(has(State.units.A.attachments, FANGS))
        assert.is_true(Combat.is_relentless("A", "T"))
        assert.are.equal(8 - 6, State.units.T.health, "4 + 2, nothing reduced: " .. chat())
    end)

    it("(c) the attacker declines Caldera's Fist and keeps the Fangs: still Relentless", function()
        caldera_board(CORPSE)
        local seen, box = caldera_picks(nil)
        hit("T", 4, attack_ctx("A"))
        assert.is_true(has(seen, "calderas_fist"))
        assert.is_table(box.offered)
        assert.is_true(has(State.units.A.attachments, FANGS))
        assert.are.equal(8 - 4, State.units.T.health, "4, nothing reduced: " .. chat())
    end)

    it("the defender's Caldera's Fist: offered with '2 fewer' when the attacker's prompt drains first", function()
        -- Both seats hold the legacy; same priority, so the initiative seat's handler (and continuation)
        -- comes first. Attacker's seat (player1) has the initiative: its destruction ends Relentless, and
        -- the defender's own prompt then comes with both options.
        State.initiative = "player1"
        caldera_board(RAIDER)
        assert.is_true(Legacies.register("player2", "Caldera's Fist"))
        assert.is_true(EffectRegistry.equip_attachment("T", "Scout's Boots") == true)
        local def_offered
        caldera_picks(FANGS, {
            defender_caldera = function(d)
                def_offered = d.context.options
                for _, o in ipairs(d.context.options) do
                    if o.label:find("-2", 1, true) then
                        return { card_name = o.name }
                    end
                end
            end,
        })
        hit("T", 4, attack_ctx("A"))
        assert.is_table(def_offered, "the defender's seat was asked: " .. chat())
        assert.are.equal(2, #def_offered, "-2 and +2")
        assert.are.equal(12 - 4, State.units.T.health, "4 + 2 - 2: " .. chat())
    end)

    it("the defender's Caldera's Fist: not asked when its prompt drains before the attacker's", function()
        State.initiative = "player2"
        caldera_board(RAIDER)
        assert.is_true(Legacies.register("player2", "Caldera's Fist"))
        assert.is_true(EffectRegistry.equip_attachment("T", "Scout's Boots") == true)
        local def_asked = false
        caldera_picks(FANGS, {
            defender_caldera = function()
                def_asked = true
            end,
        })
        hit("T", 4, attack_ctx("A"))
        assert.is_false(def_asked, "the hit was still Relentless when the defender's prompt came up")
        assert.is_true(has(State.units.T.attachments, "Scout's Boots"))
        assert.are.equal(12 - 6, State.units.T.health, "4 + 2: " .. chat())
    end)

    ---A probe at priority 1 that keeps the pipeline payload and the continuations table it was fired with.
    local function payload_probe()
        local box = {}
        Events.on("on_damage_about_to_be_dealt", function(pl)
            if not box.payload then
                box.payload, box.continuations = pl, pl.continuations
            end
        end, { source_id = "s198_r10_probe", priority = 1 })
        return box
    end

    it("the re-run leaves the payload's continuations table the one the drain owns", function()
        caldera_board(CORPSE)
        local box = payload_probe()
        caldera_picks(FANGS)
        hit("T", 4, attack_ctx("A"))
        assert.are.equal(8 - 5, State.units.T.health, chat())
        assert.is_table(box.continuations)
        assert.is_true(rawequal(box.continuations, box.payload.continuations), "restored after the re-run")
    end)

    it("a tagged handler that throws in the re-run: the drain still completes, the rest still re-run", function()
        caldera_board(CORPSE)
        local box = payload_probe()
        local thrown = 0
        Events.on("on_damage_about_to_be_dealt", function(pl)
            if pl.relentless then
                return
            end
            thrown = thrown + 1
            error("s198 probe: a tagged handler throws")
        end, { source_id = "s198_r10_thrower", priority = 2, relentless_beaten = true })
        caldera_picks(FANGS)
        local done = hit("T", 4, attack_ctx("A"))
        assert.are.equal(1, thrown, "the thrower ran once, in the re-run")
        assert.are.equal(1, done, "the damage drain completed: " .. chat())
        assert.is_nil(State.pending_decision)
        assert.is_false(has(State.units.A.attachments, FANGS), "the Fangs were destroyed")
        assert.are.equal(8 - 5, State.units.T.health, "4 + 2 - 1: Resistance still re-ran: " .. chat())
        assert.is_true(rawequal(box.continuations, box.payload.continuations), "restored after the throw")
        assert.truthy(chat():find("s198 probe", 1, true), "the failure is reported in chat: " .. chat())
    end)

    it("every handler Relentless beats (but Caldera's Fist) is tagged for the re-run", function()
        local expect = { ["effects/templates.lua"] = 4, ["effects/legacies.lua"] = 2, ["effects/spells_swift.lua"] = 2 }
        for name, n in pairs(expect) do
            local h = assert(io.open("lua/" .. name, "r"))
            local text = h:read("*a")
            h:close()
            local c = 0
            for _ in text:gmatch("relentless_beaten = true") do
                c = c + 1
            end
            assert.are.equal(n, c, name)
        end
    end)
end)
