-- S292 -- engine fixes from the 72-game ring (faults72 verification: A.md A23, CD.md C4 and the
-- Vexillum loop, F.md F22 / F23, G.md's suspected Reload fault), and the fix round after its review: E1-E5,
-- A30, A36, and the owner's answers of 2026-12-24 (A Distract before Knockback's push, B = F28 Call Spellbound
-- pays its echo, C Dreadheart's Presence bars every attack, D Cleave after any melee kill).
--
-- Every unit is a REAL CARD_DB row; the cards' text is quoted at each block.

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
require("effects.active_relics")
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

local RAIDER = "Boneclaw Raider" -- elite, ACC 2, POW 4/2, DEF 12, HP 12, Dash, Nimble
local KNIGHT = "Knight of Astaris" -- Protection 1, HP 12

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

---A unit from its real CARD_DB row.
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
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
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

---An attack's damage context from `attacker`, with the scored result.
local function attack_ctx(attacker)
    return {
        source = "attack",
        source_unit_id = attacker,
        source_context = {
            attack_result = "hit",
            attack = { result_type = "hit" },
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
-- A23. Price of Devotion: "As an ally would suffer lethal damage, choose another ally within 6 inches to be
-- defeated. If the chosen ally is defeated, prevent the damage that would be dealt to the original target and it
-- recovers 5 health." Not offered when no OTHER ally of the seat is within 6".
-- ===========================================================================
describe("S292 A23 Price of Devotion needs another ally within 6 inches", function()
    local function board(other_x)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, RAIDER, 3)
        if other_x then
            card_unit("S", "player2", { other_x, 1, 0 }, RAIDER)
        end
        State.players.player2.hand = { "Price of Devotion" }
        State.players.player2.echo = 10
    end

    it("is not offered when the seat's only other ally is beyond 6 inches", function()
        board(30)
        local done = hit("T", 4, attack_ctx("A"))
        assert.is_nil(State.pending_decision, "no window: " .. chat())
        assert.are.equal(1, done)
        assert.are.equal(0, State.units.T.health)
        assert.are.equal(10, State.players.player2.echo)
    end)

    it("is not offered when the dying ally is the seat's only unit", function()
        board(nil)
        hit("T", 4, attack_ctx("A"))
        assert.is_nil(State.pending_decision)
    end)

    it("an ENEMY within 6 inches does not count (slot 2 is owned allies)", function()
        board(30)
        card_unit("E2", "player1", { 3, 1, 0 }, RAIDER)
        hit("T", 4, attack_ctx("A"))
        assert.is_nil(State.pending_decision)
    end)

    it("is still offered when another ally is within 6 inches (control)", function()
        board(4.5)
        hit("T", 4, attack_ctx("A"))
        assert.is_table(State.pending_decision, "offered")
        assert.are.equal("ally_lethal_damage", State.pending_decision.context.window_type)
    end)

    it("the offer check (SpellsSwift.is_reaction_live) answers the slot-2 question", function()
        board(30)
        local ctx = { target_id = "T", amount = 4 }
        assert.is_false(SpellsSwift.is_reaction_live("Price of Devotion", "ally_lethal_damage", ctx, "player2"))
        State.units.S.position = { 5, 1, 0 }
        assert.is_true(SpellsSwift.is_reaction_live("Price of Devotion", "ally_lethal_damage", ctx, "player2"))
    end)
end)

-- ===========================================================================
-- C4. Dreadheart's Presence: "Choose an enemy that is being activated. During this activation that enemy cannot
-- perform attacks." The menu offers no attack, charge, attack skill or Fang; a charge is refused BEFORE it moves.
-- ===========================================================================
describe("S292 C4 Dreadheart's Presence: no attack or charge is offered or begun", function()
    local MAULER = "Cabra Mauler" -- Wild Strike

    local function banned_activation()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 7, 1, 0 }, RAIDER)
        activate("M")
        State.current_activation.cannot_attack = true
    end

    it("a charge is refused before the unit moves: no AP spent, no move, no free hits", function()
        banned_activation()
        local ap0 = State.current_activation.ap
        Phases._action_execute({ action = "charge", destination = { 5.4, 1, 0 } })
        assert.are.same({ 0, 1, 0 }, State.units.M.position, "the charger did not move: " .. chat())
        assert.are.equal(ap0, State.current_activation.ap)
        assert.is_falsy(State.current_activation.charged_this_activation)
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        assert.is_truthy(chat():find("cannot attack this activation", 1, true))
    end)

    it("the charge door itself refuses (a pick's callback reaches it directly)", function()
        banned_activation()
        local ap0 = State.current_activation.ap
        Phases._action_charge_execute("M", "E", { 5.4, 1, 0 })
        assert.are.same({ 0, 1, 0 }, State.units.M.position)
        assert.are.equal(ap0, State.current_activation.ap)
    end)

    it("the activation gate refuses attack and charge, and nothing else", function()
        banned_activation()
        assert.is_string((Phases.action_gate_refusal("M", "attack")))
        assert.is_string((Phases.action_gate_refusal("M", "charge")))
        assert.is_nil((Phases.action_gate_refusal("M", "move")))
        assert.is_nil((Phases.action_gate_refusal("M", "spell")))
        State.current_activation.cannot_attack = nil
        assert.is_nil((Phases.action_gate_refusal("M", "attack")), "control")
    end)

    it("the menu paints no attack target and carries the flag for the HUD", function()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("M")
        assert.is_true(#Phases._get_valid_attack_targets("M") > 0, "fixture: E is in reach")
        State.current_activation.cannot_attack = true
        Phases._prompt_action({ quiet_point_done = true })
        local d = State.pending_decision
        assert.are.equal("action_choose_action", d and d.type)
        assert.are.equal(0, #d.context.targets)
        assert.is_true(d.context.cannot_attack)
    end)

    it("an attack skill (Wild Strike: 'This unit performs a melee attack') is not usable", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("M")
        assert.is_true(APSkills.can_use_skill("M", "Wild Strike").valid, "control")
        State.current_activation.cannot_attack = true
        local r = APSkills.can_use_skill("M", "Wild Strike")
        assert.is_false(r.valid)
        for _, s in ipairs(APSkills.get_available_skills("M") or {}) do
            assert.are_not.equal("Wild Strike", type(s) == "table" and (s.skill_name or s.name) or s)
        end
    end)

    it("Frenzied's 'must charge if able' does not compel a charge it cannot make", function()
        banned_activation()
        State.current_activation.frenzied_must_charge = true
        State.current_activation.cannot_attack = nil
        local compelled = Actions.frenzied_charge_required("M")
        State.current_activation.cannot_attack = true
        assert.is_false(Actions.frenzied_charge_required("M"))
        assert.is_true(compelled, "control: compelled without Dreadheart")
    end)

    it("Fang of the Damned's free attack is not offered and is refused", function()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("M", "Fang of the Damned") == true)
        activate("M")
        assert.is_true(#ActiveRelics.get_available("M") > 0, "control: offered")
        State.current_activation.cannot_attack = true
        assert.are.equal(0, #ActiveRelics.get_available("M"))
        local res
        Actions.use_fang("M", "E", "melee", function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.equal(12, State.units.M.health, "no self-damage")
    end)
end)

-- ===========================================================================
-- F22. Rules 4.2: "That player deploys ALL their units and items for the round"; game_sequence.md steps 21-23:
-- staging, placing, then equipping (auto-skipped only when neither an equip nor a swap is available). `done` at the
-- placing prompt used to end the seat's deploy and skip the equip step.
-- ===========================================================================
describe("S292 F22 'done' at deploy placing still leads to the item-equip step", function()
    local HELMET = "Horned Helmet"

    local function arm()
        State.current_phase = "deploy"
        State.round = 2
        State.deployment_zone = { player1 = 4, player2 = 1 }
        Phases.start_deploy_phase("player1")
        State.players.player1.echo = 40
        State.players.player1.hand = { RAIDER, HELMET }
        State.players.player2.hand = {}
        -- a unit already on the battlefield from an earlier round: the item's target
        card_unit("M", "player1", { -10, 1, -10 }, RAIDER)
    end

    it("unstages the unplaced unit, then raises deploy_equip_select for the same seat", function()
        assert.are.equal("attachment", CARD_DB[HELMET].card_type, "fixture: an item")
        arm()
        assert.is_true(Bridge.stage_unit("player1", RAIDER).valid)
        Phases._deploy_done_staging("player1")
        assert.are.equal("deploy_place", State.pending_decision and State.pending_decision.type)
        local echo = State.players.player1.echo
        State.resolve_decision("done")
        assert.are.equal("deploy_equip_select", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.equal("player1", State.deploy_state.active_deployer)
        local raiders = 0
        for _, c in ipairs(State.players.player1.hand) do
            if c == RAIDER then
                raiders = raiders + 1
            end
        end
        assert.are.equal(1, raiders, "the unplaced unit is back in the hand")
        assert.are.equal(echo + Bridge.effective_unit_cost("player1", RAIDER), State.players.player1.echo)
        -- and Done Equipping then hands the deploy over
        State.resolve_decision("done")
        assert.are.equal("player2", State.deploy_state.active_deployer)
    end)

    it("with no item in hand the equip step skips itself: the seat hands over at once", function()
        arm()
        State.players.player1.hand = { RAIDER }
        assert.is_true(Bridge.stage_unit("player1", RAIDER).valid)
        Phases._deploy_done_staging("player1")
        State.resolve_decision("done")
        assert.are.equal("player2", State.deploy_state.active_deployer)
        assert.are.equal("deploy_select", State.pending_decision and State.pending_decision.type)
    end)
end)

-- ===========================================================================
-- F23. Runefold Acquisition: "You may play basic or elite spells from your discard pile by spending 1 extra echo".
-- The door charges cost + 1 and runs the cast free, so a cancelled Runefold cast used to say "it was played without
-- spending echo".
-- ===========================================================================
describe("S292 F23 a cancelled Runefold cast says its echo was spent", function()
    local function lines_with(needle)
        local out = {}
        for _, s in ipairs(said) do
            if s:find(needle, 1, true) then
                out[#out + 1] = s
            end
        end
        return out
    end

    it("names the echo the Runefold door paid, never 'played without spending echo'", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("d", "player2", { 4, 1, 0 }, RAIDER)
        assert.is_true(Legacies.register("player1", "Runefold Acquisition"))
        State.players.player1.echo = 10
        State.players.player2.echo = 10
        State.players.player1.hand = {}
        State.players.player1.discard = { "Twin Flames" }
        State.players.player2.hand = { "Runefold Ward" }
        activate("x")
        local ok, why, price = Legacies.can_play_runefold("player1", "Twin Flames")
        assert.is_true(ok, "fixture: Runefold may cast it: " .. tostring(why))
        Legacies.play_runefold_spell("player1", "Twin Flames", { "d" }, function() end)
        for _ = 1, 20 do
            local pd = State.pending_decision
            if not pd then
                break
            end
            local counter = pd.type == "swift_reaction"
                and pd.player_key == "player2"
                and pd.context
                and pd.context.window_type == "spell_play"
            State.resolve_decision(counter and { card_name = "Runefold Ward" } or nil)
        end
        local s = chat()
        assert.are.equal(12, State.units.d.health, "PRECONDITION: Twin Flames was cancelled: " .. s)
        assert.are.equal(10 - price, State.players.player1.echo, "the Runefold price was paid")
        local cancel = lines_with("Twin Flames is cancelled -- it does not resolve (")
        assert.are.equal(1, #cancel, s)
        assert.is_nil(cancel[1]:find("without spending echo", 1, true), cancel[1])
        assert.is_truthy(
            cancel[1]:find("its " .. price .. " echo (paid through Runefold Acquisition) is spent", 1, true),
            cancel[1]
        )
        assert.is_nil(Spells._runefold_paid, "the marker is spent")
    end)
end)

-- ===========================================================================
-- Martyr's Vexillum (CD.md, "faults no pilot reported"): "This unit may absorb damage that would be dealt to an ally
-- within 3 inches." The handler walks every bearer; a bearer beyond 3" (or at 0 health) used to `return`, so a
-- second bearer later in the walk was never asked. The relic is unique, so this needs two copies (a copy effect).
-- Both id orders are tried, so the far bearer is walked first in one of them whatever pairs() order is.
-- ===========================================================================
describe("S292 Martyr's Vexillum: a far bearer does not hide a near one", function()
    local function absorb_offers(far_id, near_id)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, KNIGHT)
        card_unit(far_id, "player2", { 20, 1, 20 }, RAIDER)
        card_unit(near_id, "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment(far_id, "Martyr's Vexillum") == true)
        assert.is_true(EffectRegistry.equip_attachment(near_id, "Martyr's Vexillum") == true)
        local bearers = {}
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" and d.context and d.context.source_label == "Martyr's Vexillum" then
                bearers[#bearers + 1] = d.context.bearer_id
            end
            return nil
        end
        hit("T", 2, attack_ctx("A"))
        return bearers
    end

    for _, order in ipairs({ { "V1", "V2" }, { "V2", "V1" } }) do
        it("near bearer " .. order[2] .. " is offered the absorb (far bearer " .. order[1] .. ")", function()
            local bearers = absorb_offers(order[1], order[2])
            assert.are.same({ order[2] }, bearers, "offers: " .. table.concat(bearers, ",") .. " / " .. chat())
        end)
    end
end)

-- ===========================================================================
-- G.md "faults no pilot reported" #2 (suspected): Reload -- "This unit can perform only one ranged attack per
-- activation." Actions.perform_attack counts ranged attacks per ACTIVATION (`ranged_attacks`), whoever makes
-- them. Suspected: a second Reload unit's GRANTED shot in the same activation (Battle Cry) is refused.
-- Measured here: it is NOT -- a granted attack runs through Actions.execute_granted_attack, which neither reads
-- nor raises the counter. These examples pin that, and the active unit's own Reload gate as the control.
-- ===========================================================================
describe(
    "S292 Reload: a granted shot in another unit's activation is not refused by the per-activation count",
    function()
        local XBOW = "Citadel Crossbowman" -- Reload
        local COMMANDER = "Warfront Commander" -- Battle Cry

        local function board()
            card_unit("C", "player1", { 0, 1, 0 }, COMMANDER)
            card_unit("X1", "player1", { 2, 1, 0 }, XBOW)
            card_unit("X2", "player1", { -2, 1, 0 }, XBOW)
            card_unit("E", "player2", { 0, 1, 6 }, RAIDER)
            activate("C")
            local act = State.current_activation
            act.granted_actions = {
                { unit_id = "X1", action = "attack", source = "Battle Cry" },
                { unit_id = "X2", action = "attack", source = "Battle Cry" },
            }
            Combat._die_override = 10
            Combat._die_override_persist = true
            State._decision_auto_resolver = function()
                return nil
            end
        end

        it("two Reload crossbows each shoot through Battle Cry in the Commander's activation", function()
            board()
            assert.is_true(Combat.validate_ranged_attack("X1", "E").valid, "fixture: X1 can shoot E")
            assert.is_true(Combat.validate_ranged_attack("X2", "E").valid, "fixture: X2 can shoot E")
            State.current_activation.ranged_attacks = 1 -- as if a ranged attack was already made this activation
            local r1, r2
            Actions.execute_granted_attack("X1", "E", "ranged", function(r)
                r1 = r
            end)
            Actions.execute_granted_attack("X2", "E", "ranged", function(r)
                r2 = r
            end)
            assert.is_true(r1 and r1.valid ~= false, "X1: " .. tostring(r1 and r1.reason))
            assert.is_true(r2 and r2.valid ~= false, "X2: " .. tostring(r2 and r2.reason))
            assert.is_nil(chat():find("Reload: only one ranged attack", 1, true), chat())
        end)
    end
)

-- ===========================================================================
-- CD.md D21: Empower Spell -- "During this unit's activation, whenever a unit suffers damage from a spell you
-- play, it suffers 1 extra damage." The handler added the damage and said nothing, so a spell's damage line did
-- not add up. (Witchcraft, the same handler shape, too.)
-- ===========================================================================
describe("S292 D21 Empower Spell's extra damage is said", function()
    local SCHOLAR = "Conclave Scholar" -- Empower Spell 1

    it("one line names the skill, the bearer, the amount and the target", function()
        card_unit("S", "player1", { 0, 1, 0 }, SCHOLAR)
        card_unit("E", "player2", { 4, 1, 0 }, RAIDER)
        activate("S")
        local hp0 = State.units.E.health
        hit("E", 2, { source = "spell", source_context = { caster = "player1" } })
        assert.are.equal(hp0 - 3, State.units.E.health, "fixture: Empower Spell added 1")
        local s = chat()
        assert.is_truthy(s:find("Empower Spell of " .. SCHOLAR .. ": +1 spell damage to " .. RAIDER, 1, true), s)
    end)

    it("nothing is said when it does not apply (an attack's damage)", function()
        card_unit("S", "player1", { 0, 1, 0 }, SCHOLAR)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("S")
        hit("E", 2, attack_ctx("S"))
        assert.is_nil(chat():find("Empower Spell of", 1, true))
    end)
end)

-- ===========================================================================
-- F3a (owner ruling 2026-12-24, released from HELD): Divine Retribution -- "Whenever you fully prevent the damage
-- that would be dealt by an enemy attack against an ally you own, that ally may perform an attack against that
-- enemy." Rebounding Throw ("performs a ranged attack") and Trial of Stone's swings deal `source = "spell"` damage
-- marked `spell_attack`; a full prevention of one is answered. A spell's own damage is not.
-- ===========================================================================
describe("S292 F3a Divine Retribution answers a fully prevented spell-made attack", function()
    local function board()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("A")
        assert.is_true(Legacies.register("player2", "Divine Retribution"))
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "T", prevention = 5 }))
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            return nil
        end
        return seen
    end

    it("a Rebounding Throw's throw, fully prevented: the attack is offered", function()
        local seen = board()
        hit("T", 3, {
            source = "spell",
            source_unit_id = "A",
            source_context = { rebounding_throw = true, attack_type = "ranged" },
            spell_attack = true,
        })
        assert.are.equal(12, State.units.T.health, "fixture: the ward prevented all of it")
        local offered = false
        for _, t in ipairs(seen) do
            offered = offered or t == "divine_retribution"
        end
        assert.is_true(offered, "seen: " .. table.concat(seen, ",") .. " / " .. chat())
    end)

    it("a spell's own damage, fully prevented: not offered (no attack)", function()
        local seen = board()
        hit("T", 3, { source = "spell", source_unit_id = "A" })
        assert.are.equal(12, State.units.T.health)
        for _, t in ipairs(seen) do
            assert.are_not.equal("divine_retribution", t)
        end
    end)
end)

-- ===========================================================================
-- Owner, 2026-12-17 (docs/decisions.md, Cleave): "Not on Divine Retribution's attack." Rogarth (Cleave: "Whenever
-- this unit defeats a nearby enemy with a melee attack, it may perform a free melee attack") is the ally whose
-- damage is fully prevented; its Divine Retribution attack kills the attacker, a second enemy stands nearby.
-- ===========================================================================
describe("S292 a kill by Divine Retribution's attack gives no Cleave", function()
    local ROGARTH = "Rogarth, the Breaker" -- Cleave 1, POW 6/2

    local function board(attacker_health)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER, attacker_health)
        card_unit("A2", "player1", { 0, 1, 1.5 }, RAIDER)
        card_unit("R", "player2", { 1.5, 1, 0 }, ROGARTH)
        activate("A")
        assert.is_true(Legacies.register("player2", "Divine Retribution"))
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "R", prevention = 20 }))
        Combat._die_override = 20
        Combat._die_override_persist = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            if d.type == "divine_retribution" then
                return { attack = true }
            end
            return nil
        end
        return seen
    end

    local function count(seen, t)
        local n = 0
        for _, v in ipairs(seen) do
            n = n + ((v == t) and 1 or 0)
        end
        return n
    end

    it("the attack kills the attacker nearby: no Cleave prompt, no free attack", function()
        local seen = board(1)
        hit("R", 3, attack_ctx("A"))
        assert.are.equal(1, count(seen, "divine_retribution"), table.concat(seen, ",") .. " / " .. chat())
        assert.is_nil(State.units.A, "fixture: the Divine Retribution attack killed: " .. chat())
        assert.are.equal(0, count(seen, "cleave_attack"), table.concat(seen, ","))
        assert.are.equal(12, State.units.A2.health, chat())
        assert.is_falsy(chat():find("Cleave triggered", 1, true), chat())
    end)

    it("control: Rogarth's own melee kill of the same unit offers its Cleave", function()
        local seen = board(1)
        State.units.R.exhausted = false
        Actions._resolve_free_attack("R", "A", "melee", { roll = { reason = "overwatch" } }, function() end)
        assert.is_nil(State.units.A, chat())
        assert.are.equal(1, count(seen, "cleave_attack"), table.concat(seen, ","))
    end)
end)

-- ===========================================================================
-- F14 (owner ruling 2026-12-24, released from HELD): Cleave -- "Whenever this unit defeats a nearby enemy with a
-- melee attack, it may perform a free melee attack." No activation limit: a kill by a GRANTED attack in another
-- unit's activation (Battle Cry, Valorous Command, Adrenaline Rush) offers it, through the retaliation-kill path.
-- ===========================================================================
describe("S292 F14 Cleave after a kill by a granted attack in another unit's activation", function()
    local REVENANT = "Armored Revenant" -- Cleave
    local COMMANDER = "Warfront Commander" -- Battle Cry

    it("the granted attacker's seat is offered its Cleave attack", function()
        card_unit("C", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, RAIDER, 1)
        card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER)
        activate("C")
        State.current_activation.granted_actions = { { unit_id = "R", action = "attack", source = "Battle Cry" } }
        Combat._die_override = 20
        Combat._die_override_persist = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            return nil
        end
        assert.is_true(Combat.validate_melee_attack("R", "E1").valid, "fixture: R reaches E1")
        local res
        Actions.execute_granted_attack("R", "E1", "melee", function(r)
            res = r
        end)
        assert.is_nil(State.units.E1, "fixture: E1 was defeated: " .. chat())
        local offered = false
        for _, t in ipairs(seen) do
            offered = offered or t == "cleave_attack"
        end
        assert.is_true(offered, "seen: " .. table.concat(seen, ",") .. " / " .. chat())
        assert.is_table(res)
    end)
end)

-- ===========================================================================
-- CD.md D3 (owner ruling 2026-12-24, released from HELD): Thunderous Devastation -- "You may push the defender up
-- to X inches, where X is equal to the damage dealt by that attack." After Distract ("that hit becomes a critical
-- graze instead") X is the damage actually dealt, not the damage scored before Distract.
-- ===========================================================================
describe("S292 D3 Thunderous Devastation's push after Distract uses the damage dealt", function()
    local CUSTODIAN = "Brighthold Custodian" -- Distract, Riposte

    local function attack_with(distract)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.5, 1, 0 }, CUSTODIAN)
        activate("A")
        assert.is_table(
            Spells.arm_activation_effect("thunderous_devastation", { target_id = "A", player_key = "player1" })
        )
        local pushes = {}
        local saved = UI_Decision.show_knockback_prompt
        UI_Decision.show_knockback_prompt = function(opts)
            pushes[#pushes + 1] = opts.max_inches
            opts.on_resolve(0)
        end
        Combat._die_override = 14
        Combat._die_override_persist = true
        State._decision_auto_resolver = function(d)
            if d.type == "distract" then
                return { distract = distract }
            end
            return nil
        end
        local res
        local ok, err = pcall(Actions.perform_attack, "A", "D", "melee", function(r)
            res = r
        end)
        UI_Decision.show_knockback_prompt = saved
        assert(ok, err)
        return res, pushes
    end

    it("distracted: X is the critical graze's damage", function()
        local res, pushes = attack_with(true)
        assert.is_table(res)
        assert.are.equal("crit_hit", res.result_type, "fixture: Thunderous Devastation made it a critical hit")
        assert.is_true(res.distracted == true, "fixture: Distract converted it: " .. chat())
        local dealt = CARD_DB[CUSTODIAN]
            and (State.units.D and (Bridge._map_card_stats(CARD_DB[CUSTODIAN]).hp - State.units.D.health))
        assert.are.equal(1, #pushes, chat())
        assert.are.equal(dealt, pushes[1])
        assert.is_true(pushes[1] < res.damage, "less than the scored damage " .. tostring(res.damage))
    end)

    it("not distracted (control): X is the attack's damage, as before", function()
        local res, pushes = attack_with(false)
        assert.are.equal(1, #pushes, chat())
        assert.are.equal(res.damage, pushes[1])
    end)
end)

-- ===========================================================================
-- S292 fix round, ring E1. Dreadheart's Presence ("During this activation that enemy cannot perform attacks") holds
-- through the granted-attack doors, the granted-action prompts, the spells whose chosen ally performs an attack, and
-- the unit's own Last Wail action. Refused before any cost or card moves, naming Dreadheart's Presence.
-- ===========================================================================
describe("S292 E1 Dreadheart's Presence holds through granted and spell-made attacks", function()
    local MAULER = "Cabra Mauler" -- Wild Strike

    local function banned(card)
        card_unit("M", "player1", { 0, 1, 0 }, card or RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("M")
        State.current_activation.cannot_attack = true
        Combat._die_override = 19
        Combat._die_override_persist = true
        State._decision_auto_resolver = function()
            return nil
        end
    end

    it("Actions.attack_banned names only the active unit under the ban", function()
        banned()
        assert.is_true(Actions.attack_banned("M"))
        assert.is_false(Actions.attack_banned("E"))
        State.current_activation.cannot_attack = nil
        assert.is_false(Actions.attack_banned("M"))
    end)

    it("execute_granted_attack (Valorous Command on the banned unit) is refused; the grant stays open", function()
        banned()
        local ga = { unit_id = "M", action = "attack", source = "Valorous Command" }
        State.current_activation.granted_actions = { ga }
        local res
        Actions.execute_granted_attack("M", "E", "melee", function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.is_truthy(tostring(res.reason):find("Dreadheart's Presence", 1, true), tostring(res.reason))
        assert.are.equal(12, State.units.E.health)
        assert.is_falsy(ga.consumed)
    end)

    it("the granted-attack prompt skips the banned unit with a line naming the card; the drain goes on", function()
        banned()
        local ga = { unit_id = "M", action = "attack", source = "Valorous Command" }
        State.current_activation.granted_actions = { ga }
        local continued = 0
        Phases._prompt_granted_attack(ga, function()
            continued = continued + 1
        end)
        assert.are.equal(1, continued)
        assert.is_true(ga.skipped)
        assert.is_nil(State.pending_decision)
        assert.is_truthy(chat():find("cannot attack this activation (Dreadheart's Presence)", 1, true), chat())
    end)

    it("the attack-or-move prompt offers the banned unit no attack target, only the move", function()
        banned()
        local ga = { unit_id = "M", action = "attack_or_move", source = "Battle Cry" }
        State.current_activation.granted_actions = { ga }
        State._decision_auto_resolver = nil
        Phases._prompt_granted_choice(ga, function() end)
        local d = State.pending_decision
        assert.are.equal("action_granted_choose", d and d.type)
        assert.are.equal(0, #d.context.targets)
        assert.is_truthy(chat():find("it may only move", 1, true), chat())
    end)

    it("granted AP action (Adrenaline Rush): attack refused before the debit", function()
        banned()
        local ga = { unit_id = "M", action = "ap_action", ap_budget = 1, source = "Adrenaline Rush" }
        State.current_activation.granted_actions = { ga }
        local res
        Actions.execute_granted_ap_action("M", "attack", { target_id = "E", attack_type = "melee" }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.is_truthy(tostring(res.reason):find("Dreadheart's Presence", 1, true))
        assert.are.equal(1, ga.ap_budget)
        assert.is_falsy(ga.consumed)
        assert.are.equal(12, State.units.E.health)
    end)

    it("granted AP action: a charge (Unstoppable Rush) and an attack skill (Wild Strike) are refused too", function()
        banned(MAULER)
        local ga = { unit_id = "M", action = "ap_action", ap_budget = 2, allow_charge = true, allow_shift = true }
        State.current_activation.granted_actions = { ga }
        local r1, r2
        Actions.execute_granted_ap_action("M", "charge", { target_id = "E" }, function(r)
            r1 = r
        end)
        Actions.execute_granted_ap_action("M", "skill", { skill_name = "Wild Strike", targets = { "E" } }, function(r)
            r2 = r
        end)
        assert.is_false(r1.valid)
        assert.is_false(r2.valid)
        assert.is_truthy(tostring(r2.reason):find("Dreadheart's Presence", 1, true), tostring(r2.reason))
        assert.are.equal(2, ga.ap_budget)
        assert.are.equal(12, State.units.E.health)
    end)

    it("the granted AP prompt offers no attack, charge or attack skill; ending it hands back", function()
        banned(MAULER)
        local ga = { unit_id = "M", action = "ap_action", ap_budget = 2, allow_charge = true, allow_shift = true }
        State.current_activation.granted_actions = { ga }
        State._decision_auto_resolver = nil
        assert.is_true(#APSkills.get_grantable_skills("M", 2, ga) >= 0)
        local continued = 0
        Phases._run_granted_ap_action(ga, function()
            continued = continued + 1
        end)
        local d = State.pending_decision
        assert.are.equal("action_granted_ap_choose", d and d.type)
        assert.are.equal(0, #d.context.targets)
        assert.are.equal(0, #d.context.charge_targets)
        for _, s in ipairs(d.context.available_skills) do
            assert.are_not.equal("Wild Strike", s.skill_name)
        end
        State.resolve_decision("end_granted")
        assert.are.equal(1, continued)
        assert.is_nil(State.pending_decision)
    end)

    it(
        "an attack-or-charge-only grant (For Hate's Sake) on the banned unit closes at once: no prompt left open",
        function()
            banned()
            local ga =
                { unit_id = "M", action = "ap_action", ap_budget = 2, attack_or_charge = true, allow_charge = true }
            State.current_activation.granted_actions = { ga }
            State._decision_auto_resolver = nil
            local continued = 0
            Phases._run_granted_ap_action(ga, function()
                continued = continued + 1
            end)
            assert.are.equal(1, continued)
            assert.is_true(ga.closed)
            assert.is_nil(State.pending_decision)
        end
    )

    it("Valorous Command cannot choose the banned unit: refused before it is paid", function()
        banned()
        local def = Spells.DEFINITIONS["Valorous Command"]
        local ids = {}
        for _, t in ipairs(Phases._get_valid_spell_targets("player1", def) or {}) do
            ids[#ids + 1] = type(t) == "table" and (t.unit_id or t.id) or t
        end
        assert.are.same({}, ids)
        State.current_activation.cannot_attack = nil
        assert.are.equal(1, #Phases._get_valid_spell_targets("player1", def), "control: offered without the ban")
    end)

    for _, spell in ipairs({ "Trial of Stone", "Rebounding Throw" }) do
        it(spell .. ": the banned unit is not a legal attacker; no echo spent, the card stays in hand", function()
            banned()
            assert.is_true(EffectRegistry.equip_attachment("M", "Scout's Boots", nil, { reason = "transfer" }) and true)
            State.players.player1.echo = 10
            State.players.player1.hand = { spell }
            local slot1 = Spells.DEFINITIONS[spell].target_slots[1]
            assert.is_false(slot1.candidate_filter("M", {}, nil, "player1"))
            local got
            local ok = pcall(Spells.play_spell, "player1", spell, { "M", "E", "Scout's Boots" }, function(r)
                got = r
            end)
            assert.is_true(ok)
            assert.are.equal(10, State.players.player1.echo, chat())
            assert.are.same({ spell }, State.players.player1.hand)
            assert.are.equal(12, State.units.E.health)
            assert.is_true(got == nil or got.valid == false or got == false, "refused")
            State.current_activation.cannot_attack = nil
            assert.is_true(slot1.candidate_filter("M", {}, nil, "player1"), "control")
        end)
    end

    it("Last Wail in the unit's OWN activation carries the ban; another unit's does not", function()
        State.current_activation = { unit_id = "S", cannot_attack = true }
        assert.is_true(Actions.begin_sub_activation and true)
        card_unit("S", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("O", "player1", { 4, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "S", cannot_attack = true }
        Actions.begin_sub_activation("S", 2)
        assert.is_true(State.current_activation.cannot_attack)
        assert.is_true(Actions.attack_banned("S"))
        Actions.end_sub_activation()
        State.current_activation = { unit_id = "O", cannot_attack = true }
        Actions.begin_sub_activation("S", 2)
        assert.is_falsy(State.current_activation.cannot_attack)
        Actions.end_sub_activation()
    end)
end)

-- ===========================================================================
-- S292 fix round: E2 (a granted kill's Cleave line), E3 (Thunderous Devastation's push after Distract), E4 (the
-- charge door's refusal leaves charge mode), and the review's untested paths (Cleave after a granted-ACTION attack,
-- both Cleave no-target lines, the Witchcraft line, spell_attack on the late prevention path).
-- ===========================================================================
describe("S292 fix round: Cleave lines and the granted-action door", function()
    local REVENANT = "Armored Revenant" -- Cleave
    local COMMANDER = "Warfront Commander"

    local function granted_board(second_enemy)
        card_unit("C", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, RAIDER, 1)
        if second_enemy then
            card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER)
        end
        activate("C")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            return nil
        end
        return seen
    end

    it("E2: a granted kill with no second enemy says 'Cleave triggered', never '(retaliation)'", function()
        granted_board(false)
        State.current_activation.granted_actions = { { unit_id = "R", action = "attack", source = "Battle Cry" } }
        Actions.execute_granted_attack("R", "E1", "melee", function() end)
        assert.is_nil(State.units.E1, "fixture: the kill")
        local s = chat()
        assert.is_truthy(s:find("Cleave triggered by the kill, but no other enemy is within melee reach", 1, true), s)
        assert.is_nil(s:find("Cleave (retaliation)", 1, true), s)
    end)

    it("a kill by a granted ACTION's attack (Adrenaline Rush) offers Cleave", function()
        local seen = granted_board(true)
        local ga = { unit_id = "R", action = "ap_action", ap_budget = 1, source = "Adrenaline Rush" }
        State.current_activation.granted_actions = { ga }
        local res
        Actions.execute_granted_ap_action("R", "attack", { target_id = "E1", attack_type = "melee" }, function(r)
            res = r
        end)
        assert.is_nil(State.units.E1, "fixture: the kill: " .. chat())
        local offered = false
        for _, t in ipairs(seen) do
            offered = offered or t == "cleave_attack"
        end
        assert.is_true(offered, table.concat(seen, ",") .. " / " .. chat())
        assert.is_table(res)
    end)

    it("the active unit's Cleave with no one left in reach says so", function()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        activate("R")
        State.current_activation.free_melee_attack = true
        local after = 0
        Phases._drain_cleave_attacks("R", function()
            after = after + 1
        end)
        assert.are.equal(1, after)
        assert.is_truthy(
            chat():find(
                "Cleave triggered by the kill, but no other enemy is within melee reach: no free attack.",
                1,
                true
            ),
            chat()
        )
    end)

    it("a retaliation kill's Cleave with no one left in reach says '(retaliation)'", function()
        card_unit("R", "player2", { 0, 1, 0 }, REVENANT)
        local after = 0
        Phases._drain_retaliation_cleave("R", function()
            after = after + 1
        end)
        assert.are.equal(1, after)
        assert.is_truthy(chat():find("Cleave (retaliation) triggered by the kill", 1, true), chat())
    end)

    it("E4: the charge door's Dreadheart refusal leaves charge mode and disarms a charge skill", function()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 7, 1, 0 }, RAIDER)
        activate("M")
        State.current_activation.cannot_attack = true
        Phases._action_mode = "charge"
        Phases._charge_skill_armed = "Rushdown"
        Phases._action_charge_execute("M", "E", { 5.4, 1, 0 })
        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._charge_skill_armed)
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end)
end)

describe("S292 fix round: Witchcraft's line and spell_attack on the late prevention", function()
    it("Witchcraft names the skill, the bearer, the amount and the target", function()
        local SHAMAN = "Woe-Caster Shaman"
        card_unit("S", "player1", { 0, 1, 0 }, SHAMAN)
        card_unit("E", "player2", { 4, 1, 0 }, RAIDER)
        activate("S")
        local hp0 = State.units.E.health
        hit("E", 2, { source = "spell", source_context = { caster = "player1" } })
        assert.are.equal(hp0 - 3, State.units.E.health, "fixture: Witchcraft added 1")
        assert.is_truthy(chat():find("Witchcraft of " .. SHAMAN .. ": +1 spell damage to " .. RAIDER, 1, true), chat())
    end)

    it("a spell-made attack's lethal blow prevented by Price of Devotion offers Divine Retribution", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 1.5, 1, 0 }, RAIDER, 3)
        card_unit("S", "player2", { 4.5, 1, 0 }, RAIDER)
        activate("A")
        assert.is_true(Legacies.register("player2", "Divine Retribution"))
        State.players.player2.hand = { "Price of Devotion" }
        State.players.player2.echo = 10
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            if
                d.type == "swift_reaction"
                and d.player_key == "player2"
                and d.context
                and d.context.window_type == "ally_lethal_damage"
            then
                return { card_name = "Price of Devotion", targets = { "T", "S" } }
            end
            return nil
        end
        hit("T", 6, {
            source = "spell",
            source_unit_id = "A",
            source_context = { rebounding_throw = true, attack_type = "ranged" },
            spell_attack = true,
        })
        assert.is_nil(State.units.S, "fixture: S was sacrificed: " .. table.concat(seen, ",") .. " / " .. chat())
        assert.is_truthy(State.units.T and State.units.T.health > 0, "fixture: T was saved")
        local offered = false
        for _, t in ipairs(seen) do
            offered = offered or t == "divine_retribution"
        end
        assert.is_true(offered, table.concat(seen, ",") .. " / " .. chat())
    end)
end)

describe("S292 fix round E3: Thunderous Devastation's push after Distract", function()
    local CUSTODIAN = "Brighthold Custodian"

    local function resolve_distracted(dealt_to, not_distracted)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.5, 1, 0 }, CUSTODIAN)
        activate("A")
        assert.is_table(
            Spells.arm_activation_effect("thunderous_devastation", { target_id = "A", player_key = "player1" })
        )
        local scored = { result_type = "hit", damage = 4, bonus_damage = 0 }
        Events.fire("on_attack_result", { attacker_id = "A", target_id = "D", attack_type = "melee", result = scored })
        assert.are.equal("crit_hit", scored.result_type, "fixture: armed")
        scored.distracted = not not_distracted or nil
        scored.dealt_to = dealt_to
        local pushes = {}
        local saved = UI_Decision.show_knockback_prompt
        UI_Decision.show_knockback_prompt = function(opts)
            pushes[#pushes + 1] = opts.max_inches
            opts.on_resolve(0)
        end
        local data = { attacker_id = "A", target_id = "D", attack_type = "melee", result = scored, continuations = {} }
        Events.fire("on_attack_resolved", data)
        Events.drain_continuations(data.continuations, function() end, "on_attack_resolved")
        UI_Decision.show_knockback_prompt = saved
        return pushes, scored
    end

    it("a distracted hit that dealt 0 (a Ward took the critical graze): no push is offered", function()
        local pushes = resolve_distracted({ D = 0 })
        assert.are.same({}, pushes)
    end)

    it("a distracted hit pushes by the damage it dealt (here 1)", function()
        local pushes = resolve_distracted({ D = 1 })
        assert.are.same({ 1 }, pushes)
    end)

    -- Owner ruling 2026-12-24 (review E3b): the push ALWAYS uses the damage dealt.
    it("not distracted, fully prevented (0 dealt): no push is offered", function()
        local pushes = resolve_distracted({ D = 0 }, true)
        assert.are.same({}, pushes)
    end)

    it("not distracted, reduced (2 of the scored damage dealt): the push is 2", function()
        local pushes, scored = resolve_distracted({ D = 2 }, true)
        assert.is_true(scored.damage > 2, "fixture: more was scored than dealt")
        assert.are.same({ 2 }, pushes)
    end)

    it("not distracted, nothing booked: the scored damage, as before", function()
        local pushes, scored = resolve_distracted(nil, true)
        assert.are.same({ scored.damage }, pushes)
    end)

    it("nothing booked for the defender: X is the critical graze's figure (Templates.distract_damage)", function()
        local pushes, scored = resolve_distracted(nil)
        assert.are.same({ Templates.distract_damage(scored) }, pushes)
        assert.is_true(pushes[1] > 0)
    end)
end)

-- ===========================================================================
-- F28. Call Spellbound: "Search your deck for a Spellbound unit. You may PLAY it and deploy it within 6 inches.
-- Otherwise, reveal it and add it to your hand." To play a card is to pay its echo (docs/decisions.md, Deadly
-- Bargain: free cards say "without spending echo"). The deploy branch used to charge nothing.
-- ===========================================================================
describe("S292 F28 Call Spellbound's deploy pays the unit's echo", function()
    local GARGOYLE = "Spellbound Gargoyle"
    local NARIEV = "Nariev, Master of the Grotesque" -- Call Spellbound
    local saved_bridge = {}
    before_each(function()
        for _, k in ipairs({ "take_card_to_deployed_area", "take_deck_card_to_hand", "shuffle_deck" }) do
            saved_bridge[k] = Bridge[k]
        end
    end)
    after_each(function()
        for k, v in pairs(saved_bridge) do
            Bridge[k] = v
        end
        saved_bridge = {}
    end)

    local function caller(echo)
        State.players.player1.deck = { GARGOYLE, RAIDER }
        State.players.player1.echo = echo
        card_unit("N", "player1", { 0, 1, 0 }, NARIEV)
        activate("N")
        Bridge.take_card_to_deployed_area = function(_pk, _name, source, cb)
            if cb then
                cb(true, "CARD_CALLED", source)
            end
        end
        Bridge.take_deck_card_to_hand = function(_pk, _name, cb)
            if cb then
                cb(true)
            end
        end
        Bridge.shuffle_deck = function() end
    end

    it("deploying charges the card's printed echo", function()
        local cost = CARD_DB[GARGOYLE].echo_cost
        assert.is_true(cost > 0, "fixture: the Gargoyle costs echo")
        caller(10)
        local res
        APSkills.use_skill("N", "Call Spellbound", { GARGOYLE, "deploy" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.is_table(State.units[res.unit_id], "deployed")
        assert.are.equal(10 - cost, State.players.player1.echo)
    end)

    it("the mode prompt offers Deploy only when the seat can pay, and says the price", function()
        local cost = CARD_DB[GARGOYLE].echo_cost
        caller(cost)
        Phases._prompt_skill_call_spellbound_mode("N", "Call Spellbound", GARGOYLE)
        local d = State.pending_decision
        assert.is_true(d.context.deployable)
        assert.are.equal(cost, d.context.deploy_cost)
        State.pending_decision = nil
        State.players.player1.echo = cost - 1
        Phases._prompt_skill_call_spellbound_mode("N", "Call Spellbound", GARGOYLE)
        assert.is_false(State.pending_decision.context.deployable)
    end)

    it("unaffordable at resolution: the card's 'Otherwise' -- revealed and added to the hand", function()
        caller(0)
        local res
        APSkills.use_skill("N", "Call Spellbound", { GARGOYLE, "deploy" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid)
        assert.is_nil(res.unit_id)
        local in_hand = false
        for _, c in ipairs(State.players.player1.hand) do
            in_hand = in_hand or c == GARGOYLE
        end
        assert.is_true(in_hand, chat())
        assert.are.equal(0, State.players.player1.echo)
    end)
end)

-- ===========================================================================
-- Owner answers of 2026-12-24, item A. Distract ("Whenever a hit would be scored against this unit or a nearby ally,
-- you may exhaust this unit. If you do, that hit becomes a critical graze instead.") is asked BEFORE Knockback's push
-- ("Whenever this unit scores a hit, it may push the defender"): a converted hit is no hit, so no push. Asked once.
-- ===========================================================================
describe("S292 A Distract is asked before Knockback's push", function()
    local MAULER = "Cabra Mauler" -- Knockback
    local CUSTODIAN = "Brighthold Custodian" -- Distract

    local function attack(distract)
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("D", "player2", { 1.5, 1, 0 }, CUSTODIAN)
        activate("A")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            if d.type == "distract" then
                return { distract = distract }
            end
            if d.type == "knockback_decision" then
                return { distance = 0 }
            end
            return nil
        end
        local res
        local ok, err = pcall(Actions.perform_attack, "A", "D", "melee", function(r)
            res = r
        end)
        assert(ok, err)
        return res, seen
    end

    local function count(seen, t)
        local n, first = 0, nil
        for i, v in ipairs(seen) do
            if v == t then
                n = n + 1
                first = first or i
            end
        end
        return n, first
    end

    it("converted: asked once, no push offered, the critical graze's damage lands", function()
        local res, seen = attack(true)
        assert.are.equal("hit", res.result_type, "fixture: a hit was scored: " .. chat())
        assert.are.equal(1, (count(seen, "distract")), table.concat(seen, ","))
        assert.are.equal(0, (count(seen, "knockback_decision")), table.concat(seen, ","))
        assert.is_true(res.distracted == true)
        local hp = Bridge._map_card_stats(CARD_DB[CUSTODIAN]).hp
        assert.are.equal(hp - Templates.distract_damage(res), State.units.D.health, chat())
        assert.is_truthy(chat():find("into a critical graze, so there is no push", 1, true), chat())
    end)

    it("declined: asked once, BEFORE the push prompt; the full hit lands", function()
        local res, seen = attack(false)
        local nd, fd = count(seen, "distract")
        local nk, fk = count(seen, "knockback_decision")
        assert.are.equal(1, nd, table.concat(seen, ","))
        assert.are.equal(1, nk, table.concat(seen, ","))
        assert.is_true(fd < fk, "Distract before the push: " .. table.concat(seen, ","))
        assert.is_falsy(res.distracted)
        local hp = Bridge._map_card_stats(CARD_DB[CUSTODIAN]).hp
        assert.are.equal(hp - res.damage, State.units.D.health, chat())
    end)

    it("without Knockback, Distract is still asked once at the damage step (control)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.5, 1, 0 }, CUSTODIAN)
        activate("A")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            return d.type == "distract" and { distract = true } or nil
        end
        local res
        Actions.perform_attack("A", "D", "melee", function(r)
            res = r
        end)
        assert.are.equal(1, (count(seen, "distract")))
        assert.is_true(res.distracted == true)
    end)
end)

-- ===========================================================================
-- Owner answers of 2026-12-24, item C. Dreadheart's Presence: "During this activation that enemy cannot perform
-- attacks", and rules 6.6 call a retaliation "a reactive melee attack". The banned unit makes no retaliation (or free
-- hit), no Divine Retribution attack and no free attack of any kind this activation.
-- ===========================================================================
describe("S292 C the Dreadheart'd unit performs no attack of any kind", function()
    local function banned()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("M")
        State.current_activation.cannot_attack = true
        Combat._die_override = 19
        Combat._die_override_persist = true
    end

    it("no retaliation: the 'no retaliation occurred' terminal, with a line", function()
        banned()
        local got = "unset"
        Combat.resolve_retaliation("M", "E", function(r)
            got = r
        end)
        assert.is_nil(got)
        assert.are.equal(12, State.units.E.health)
        assert.is_truthy(chat():find("(Dreadheart's Presence) -- no retaliation", 1, true), chat())
        got = "unset"
        Combat.resolve_retaliation("M", "E", function(r)
            got = r
        end, "free_hit")
        assert.is_nil(got)
        assert.are.equal(12, State.units.E.health)
    end)

    it("the enemy's retaliation is unchanged (control)", function()
        banned()
        Combat.resolve_retaliation("E", "M", function() end)
        assert.is_true(State.units.M.health < 12, chat())
    end)

    it("no free attack (Cleave, Overwatch, a reactive charge all end in _resolve_free_attack)", function()
        banned()
        local res
        Actions._resolve_free_attack("M", "E", "melee", { source = "cleave_retaliation" }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.is_truthy(tostring(res.reason):find("Dreadheart's Presence", 1, true))
        assert.are.equal(12, State.units.E.health)
    end)

    it("Divine Retribution's attack is not offered to the banned unit", function()
        banned()
        assert.is_true(Legacies.register("player1", "Divine Retribution"))
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "M", prevention = 20 }))
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            return nil
        end
        hit("M", 3, attack_ctx("E"))
        for _, t in ipairs(seen) do
            assert.are_not.equal("divine_retribution", t)
        end
        assert.is_truthy(chat():find("Divine Retribution: ", 1, true), chat())
        assert.are.equal(12, State.units.E.health)
    end)
end)

-- ===========================================================================
-- Owner answers of 2026-12-24, item D. Cleave: "Whenever this unit defeats a nearby enemy with a melee attack, it may
-- perform a free melee attack." Any kill by a melee attack of a non-active Cleave bearer is answered, once; the
-- reactive charge and Cleave's own chain keep their own path.
-- ===========================================================================
describe("S292 D Cleave after any melee kill by a non-active unit", function()
    local REVENANT = "Armored Revenant"

    local function board()
        card_unit("C", "player2", { -8, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, RAIDER, 1)
        card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER)
        activate("C")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            return nil
        end
        return seen
    end

    local function cleaves(seen)
        local n = 0
        for _, t in ipairs(seen) do
            if t == "cleave_attack" then
                n = n + 1
            end
        end
        return n
    end

    it("an Overwatch-style free attack (no grant flag) that kills in melee offers Cleave once", function()
        local seen = board()
        Actions._resolve_free_attack("R", "E1", "melee", { roll = { reason = "overwatch" } }, function() end)
        assert.is_nil(State.units.E1, "fixture: the kill: " .. chat())
        assert.are.equal(1, cleaves(seen), table.concat(seen, ","))
    end)

    it("the reactive charge's attack is not answered twice by the trigger (its own path drives it)", function()
        local seen = board()
        Actions._resolve_free_attack("R", "E1", "melee", { source = "reactive_charge" }, function() end)
        assert.is_nil(State.units.E1)
        assert.are.equal(0, cleaves(seen), "the trigger leaves it to the charge pick: " .. table.concat(seen, ","))
    end)

    it("a ranged kill offers nothing", function()
        local seen = board()
        State.units.E1.position = { 0, 1, 8 }
        Actions._resolve_free_attack("R", "E1", "ranged", {}, function() end)
        assert.are.equal(0, cleaves(seen))
    end)
end)

-- ===========================================================================
-- A36. Reforge: "Choose an item of this unit's rank or lower from your discard pile. Play and equip it to an ally you
-- own within 6 inches". An item no ally can bear is not offered.
-- ===========================================================================
describe("S292 A36 Reforge offers only items an ally within range can bear", function()
    it("an item no ally can bear (the only ally engaged) is left out: back to the menu, with a line", function()
        local AURIC = "Auric Evenhand" -- the one Reforge card
        local HELMET = "Horned Helmet"
        card_unit("F", "player1", { 0, 1, 0 }, AURIC)
        activate("F")
        State.players.player1.discard = { HELMET }
        Phases._prompt_skill_reforge_item("F", "Reforge", APSkills.DEFINITIONS["Reforge"])
        local d = State.pending_decision
        assert.are.equal("action_select_skill_reforge_item", d and d.type, "control: offered when it can be borne")
        assert.are.equal(HELMET, d.context.valid_items[1].name)
        State.pending_decision = nil
        -- an enemy beside the caster: the only ally is engaged, so nothing can be equipped (the equip rules)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        Engagement.update()
        assert.are.equal(0, #Phases._get_reforge_targets("F", HELMET, 6), "fixture: no bearer")
        Phases._prompt_skill_reforge_item("F", "Reforge", APSkills.DEFINITIONS["Reforge"])
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        assert.is_truthy(chat():find("No item in the discard can be equipped by Reforge", 1, true), chat())
    end)
end)

-- ===========================================================================
-- A30. The attacker's after-roll swift step carries the known roll (additive context fields).
-- ===========================================================================
describe("S292 A30 the after-roll step carries the roll", function()
    it("die_value, roll_total, target_def and roll_result, as Combat.preview_attack reads them", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        local c = {}
        Combat.add_roll_facts("A", "E", { attack_type = "melee", die_value = 9 }, c)
        local p = Combat.preview_attack("A", "E", "melee", 9)
        assert.are.equal(9, c.die_value)
        assert.are.equal(p.total, c.roll_total)
        assert.are.equal(p.def, c.target_def)
        assert.are.equal(p.result_type, c.roll_result)
        local none = {}
        Combat.add_roll_facts("A", "E", nil, none)
        assert.are.same({}, none)
    end)

    it("the step offered after a retaliation's roll names them", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("A")
        local seen
        local real = SpellsSwift.offer_step_swifts
        SpellsSwift.offer_step_swifts = function(spec, done)
            seen = spec.context
            done()
        end
        Combat.after_roll_offer("A", "E", "retaliation", function() end, function() end, {
            attack_type = "melee",
            die_value = 12,
        })
        SpellsSwift.offer_step_swifts = real
        assert.are.equal(12, seen.die_value)
        assert.is_number(seen.roll_total)
        assert.is_number(seen.target_def)
        assert.is_string(seen.roll_result)
        assert.are.equal("retaliation", seen.attack_kind)
    end)
end)

-- ===========================================================================
-- S292 second fix round, review C1. Dreadheart's Presence ("During this activation that enemy cannot perform
-- attacks") follows the banned unit's activation while ANOTHER unit's Last Wail action is current inside it (S276:
-- "an action, not an activation" -- Actions.begin_sub_activation saves the banned activation in
-- Actions._saved_activation). No retaliation, free hit, free attack or Divine Retribution offer there; the ban ends
-- with that activation and does not come back in a later one or after a load.
-- ===========================================================================
describe("S292 C1 the ban holds while another unit's Last Wail action is current", function()
    local function banned_then_wail()
        card_unit("B", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("S", "player1", { 1.5, 1, 0 }, RAIDER)
        activate("B")
        State.current_activation.cannot_attack = true
        assert.is_true(Actions.begin_sub_activation("S", 2, { controlled_by = "player1" }))
        assert.are.equal("S", State.current_activation.unit_id, "fixture: S's Last Wail action is current")
        Combat._die_override = 19
        Combat._die_override_persist = true
    end

    it("attack_banned names the banned unit, and only it, inside the other unit's sub-activation", function()
        banned_then_wail()
        assert.is_true(Actions.attack_banned("B"))
        assert.is_false(Actions.attack_banned("S"))
    end)

    it("no retaliation and no free hit by the banned unit", function()
        banned_then_wail()
        local got = "unset"
        Combat.resolve_retaliation("B", "S", function(r)
            got = r
        end)
        assert.is_nil(got)
        assert.are.equal(12, State.units.S.health, chat())
        got = "unset"
        Combat.resolve_retaliation("B", "S", function(r)
            got = r
        end, "free_hit")
        assert.is_nil(got)
        assert.are.equal(12, State.units.S.health, chat())
        assert.is_truthy(chat():find("(Dreadheart's Presence) -- no", 1, true), chat())
    end)

    it("no free attack (Cleave, Overwatch, a reactive charge: Actions._resolve_free_attack)", function()
        banned_then_wail()
        local res
        Actions._resolve_free_attack("B", "S", "melee", { source = "cleave_retaliation" }, function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.equal(12, State.units.S.health)
    end)

    it("Divine Retribution's attack is not offered to the banned unit", function()
        banned_then_wail()
        assert.is_true(Legacies.register("player2", "Divine Retribution"))
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "B", prevention = 20 }))
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            return nil
        end
        hit("B", 3, attack_ctx("S"))
        for _, t in ipairs(seen) do
            assert.are_not.equal("divine_retribution", t, table.concat(seen, ","))
        end
        assert.is_truthy(chat():find("Divine Retribution: ", 1, true), chat())
        assert.are.equal(12, State.units.S.health)
    end)

    it("the ban ends with the banned activation and is not in the unit's next one", function()
        banned_then_wail()
        Actions.end_sub_activation()
        assert.is_true(Actions.attack_banned("B"), "still B's activation")
        Actions.end_activation()
        assert.is_false(Actions.attack_banned("B"))
        State.units.B.exhausted = false
        activate("B")
        assert.is_false(Actions.attack_banned("B"))
        assert.is_true(Actions.begin_sub_activation("S", 2, { controlled_by = "player1" }))
        assert.is_false(Actions.attack_banned("B"), "a later Last Wail inside an unbanned activation")
    end)

    it("a save and load inside the Last Wail action: the ban stays on B's activation, and ends with it", function()
        banned_then_wail()
        local rec = Flow.capture()
        local blob = State.serialize()
        Actions._saved_activation = nil
        Legacies._last_wail_active = false
        Flow._record = nil
        State.init()
        State.deserialize(blob)
        Flow.load_record(rec)
        Flow.settle_logical()
        assert.are.equal("B", State.current_activation and State.current_activation.unit_id)
        assert.is_true(Actions.attack_banned("B"))
        Actions.end_activation()
        assert.is_false(Actions.attack_banned("B"))
        Flow._record = nil
    end)
end)

-- ===========================================================================
-- S292 fourth fix round (verifier note 2): Fang of the Damned's door, its offer and APSkills.can_use_skill read the
-- ban through Actions.attack_banned, as every other door does, and print the shared reason. Inside the banned unit's
-- own Last Wail action (S276: "an action, not an activation", so during the banned activation) they hold the ban
-- from the saved activation itself, not only from the copy Actions.share_with_outer makes.
-- ===========================================================================
describe("S292 Fang and attack skills read the ban through Actions.attack_banned", function()
    local MAULER = "Cabra Mauler" -- Wild Strike

    it("Fang's refusal prints the shared Dreadheart's Presence reason", function()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("M", "Fang of the Damned") == true)
        activate("M")
        State.current_activation.cannot_attack = true
        local res
        Actions.use_fang("M", "E", "melee", function(r)
            res = r
        end)
        assert.is_false(res.valid)
        assert.are.equal(Actions.CANNOT_ATTACK_REASON, res.reason)
        assert.are.equal(12, State.units.M.health, "no self-damage")
    end)

    it("Wild Strike's refusal prints the shared reason", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("M")
        State.current_activation.cannot_attack = true
        local r = APSkills.can_use_skill("M", "Wild Strike")
        assert.is_false(r.valid)
        assert.are.equal(Actions.CANNOT_ATTACK_REASON, r.reason)
    end)

    ---M (banned) dies in its own activation and takes its Last Wail action: the sub-activation is M's, the saved
    ---activation M's banned one. `strip` drops the flag share_with_outer copied, so only the saved record carries it.
    local function own_wail(card, strip)
        card_unit("M", "player1", { 0, 1, 0 }, card)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        if card == RAIDER then
            assert.is_true(EffectRegistry.equip_attachment("M", "Fang of the Damned") == true)
        end
        activate("M")
        State.current_activation.cannot_attack = true
        assert.is_true(Actions.begin_sub_activation("M", 2, { controlled_by = "player1" }))
        assert.are.equal("M", State.current_activation.unit_id)
        if strip then
            State.current_activation.cannot_attack = nil
        end
        assert.is_true(Actions.attack_banned("M"), "fixture: the ban holds in the Last Wail action")
    end

    for _, strip in ipairs({ false, true }) do
        local how = strip and " (the saved activation's flag only)" or ""
        it("inside the unit's own Last Wail action: Fang is not offered and is refused" .. how, function()
            own_wail(RAIDER, strip)
            assert.are.equal(0, #ActiveRelics.get_available("M"))
            local res
            Actions.use_fang("M", "E", "melee", function(r)
                res = r
            end)
            assert.is_false(res.valid)
            assert.are.equal(Actions.CANNOT_ATTACK_REASON, res.reason)
            assert.are.equal(12, State.units.M.health, "no self-damage")
        end)

        it("inside the unit's own Last Wail action: Wild Strike is refused" .. how, function()
            own_wail(MAULER, strip)
            local r = APSkills.can_use_skill("M", "Wild Strike")
            assert.is_false(r.valid)
            assert.are.equal(Actions.CANNOT_ATTACK_REASON, r.reason)
        end)
    end

    it("control: an unbanned unit's own Last Wail action may use both", function()
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("M")
        assert.is_true(Actions.begin_sub_activation("M", 2, { controlled_by = "player1" }))
        assert.is_true(APSkills.can_use_skill("M", "Wild Strike").valid)
    end)
end)

-- ===========================================================================
-- S292 second fix round, review A1. Asked before Knockback's push, the Distract prompt shows -- and a bot reads --
-- the figure the damage-step prompt showed before the reorder: the attack's Devastate / Rend in, the defender's
-- reductions out (Templates.distract_figure), and nothing spent by reading it. Thundersteps (Devastate 3: "This unit
-- deals 3 extra damage on critical hits") is given Knockback by a real Horned Helmet (Knockback 4, Power 1).
-- Gateway Guardian has Resistance 1 ("suffers 1 fewer damage"). Brighthold Custodian carries Distract.
-- ===========================================================================
describe("S292 A1 the early Distract prompt names the damage the hit lands", function()
    local THUNDERSTEPS = "Thundersteps"
    local GUARDIAN = "Gateway Guardian"
    local CUSTODIAN = "Brighthold Custodian"
    local BERSERKER = "Bloodfrenzy Berserker" -- Devastate 2, Wild Strike

    local function knockback_attacker(id, card)
        card_unit(id, "player1", { 0, 1, 0 }, card)
        assert.is_true(EffectRegistry.equip_attachment(id, "Horned Helmet") == true, "fixture: the helmet")
        assert.is_true((EffectRegistry.effective_knockback(id) or 0) > 0, "fixture: Knockback from the item")
    end

    local function carriers(around)
        card_unit("C1", "player2", { around[1], 1, around[3] + 1.5 }, CUSTODIAN)
        card_unit("C2", "player2", { around[1], 1, around[3] - 1.5 }, CUSTODIAN)
    end

    local function script(distract_answer, push)
        local asked = {}
        local order = {}
        State._decision_auto_resolver = function(d)
            order[#order + 1] = d.type
            if d.type == "distract" then
                asked[#asked + 1] = { unit_id = d.unit_id, damage = d.context.damage }
                return distract_answer(d)
            end
            if d.type == "knockback_decision" then
                return { distance = push }
            end
            return nil
        end
        return asked, order
    end

    it("two carriers, a 2-inch push: each is asked, in order, with the damage that then lands", function()
        knockback_attacker("A", THUNDERSTEPS)
        card_unit("G", "player2", { 1.5, 1, 0 }, GUARDIAN)
        carriers({ 1.5, 1, 0 })
        activate("A")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local asked, order = script(function()
            return { distract = false }
        end, 2)
        local hp0, x0 = State.units.G.health, State.units.G.position[1]
        local res
        Actions.perform_attack("A", "G", "melee", function(r)
            res = r
        end)
        assert.are.equal("crit_hit", res.result_type, chat())
        assert.are.equal(3, res.rider_damage, "fixture: Devastate is in the hit: " .. chat())
        local landed = hp0 - State.units.G.health
        assert.are.equal(2, #asked, table.concat(order, ","))
        assert.are.equal("C1", asked[1].unit_id)
        assert.are.equal("C2", asked[2].unit_id)
        assert.are.equal(landed, asked[1].damage, chat())
        assert.are.equal(landed, asked[2].damage, chat())
        assert.are.equal(res.damage - 1, landed, "Resistance 1 took 1 off the hit, riders included")
        assert.is_true(State.units.G.position[1] > x0 + 1, "fixture: the push happened")
        local first_k
        for i, t in ipairs(order) do
            if t == "knockback_decision" then
                first_k = first_k or i
            end
        end
        assert.is_true(first_k ~= nil and first_k > 2, "both asked before the push: " .. table.concat(order, ","))
    end)

    it("a retaliation's Knockback hit: no rider in the figure (its path reads none), Resistance out", function()
        card_unit("G", "player2", { 1.5, 1, 0 }, GUARDIAN)
        knockback_attacker("A", THUNDERSTEPS)
        card_unit("C1", "player2", { 1.5, 1, 1.5 }, CUSTODIAN)
        activate("G")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local asked = script(function()
            return { distract = false }
        end, 0)
        local hp0 = State.units.G.health
        Combat.resolve_retaliation("A", "G", function() end)
        local landed = hp0 - State.units.G.health
        assert.are.equal(1, #asked, chat())
        assert.is_true(landed > 0, chat())
        assert.are.equal(landed, asked[1].damage, chat())
    end)

    it("a skill attack's Knockback hit (Wild Strike, Devastate 2): the figure is the damage that lands", function()
        knockback_attacker("A", BERSERKER)
        card_unit("G", "player2", { 1.5, 1, 0 }, GUARDIAN)
        card_unit("C1", "player2", { 1.5, 1, 1.5 }, CUSTODIAN)
        activate("A")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local asked = script(function()
            return { distract = false }
        end, 0)
        local hp0 = State.units.G.health
        local r
        APSkills.use_skill("A", "Wild Strike", { "G" }, function(x)
            r = x
        end)
        assert.is_true(type(r) == "table" and r.valid ~= false, chat())
        local landed = hp0 - State.units.G.health
        assert.are.equal(1, #asked, chat())
        assert.is_truthy(chat():find("Devastate adds 2 damage", 1, true), "fixture: the rider: " .. chat())
        assert.are.equal(landed, asked[1].damage, chat())
    end)

    it("reading the figure spends nothing: an armed Ward stays armed and still takes its share", function()
        knockback_attacker("A", THUNDERSTEPS)
        card_unit("G", "player2", { 1.5, 1, 0 }, GUARDIAN)
        card_unit("C1", "player2", { 1.5, 1, 1.5 }, CUSTODIAN)
        activate("A")
        assert.is_table(Spells.arm_activation_effect("prevent_damage", { target_id = "G", prevention = 2 }))
        Combat._die_override = 20
        Combat._die_override_persist = true
        local function ward_armed()
            for _, rec in ipairs(State.activation_spell_effects or {}) do
                if rec.kind == "prevent_damage" and rec.data.target_id == "G" then
                    return true
                end
            end
            return false
        end
        local armed_when_asked
        local asked = script(function()
            armed_when_asked = ward_armed()
            return { distract = false }
        end, 0)
        local hp0 = State.units.G.health
        local res
        Actions.perform_attack("A", "G", "melee", function(r)
            res = r
        end)
        local landed = hp0 - State.units.G.health
        assert.is_true(armed_when_asked, "the Ward was still armed when Distract was asked")
        assert.are.equal(res.damage - 1 - 2, landed, "Resistance 1 and the Ward's 2: " .. chat())
        assert.are.equal(landed, asked[1].damage)
        assert.is_false(ward_armed(), "the Ward was spent by the damage itself")
        local _, riders_said = chat():gsub("Devastate adds 3 damage", "")
        assert.are.equal(1, riders_said, "the rider line is said once, at the damage: " .. chat())
        assert.is_true(State.current_activation.rend_paid == nil or next(State.current_activation.rend_paid) == nil)
    end)

    -- The scripted bot converts only a lethal hit (M5.distract: damage >= health). Run the same Knockback crit with
    -- Distract asked before the push (now) and at the damage step (the order before S292,
    -- Templates.distract_before_push removed for the run): the bot is shown the same figure and makes the same choice.
    it(
        "the scripted bot makes the same convert choice as before the reorder (a hit lethal only with Devastate)",
        function()
            require("bot")
            local function run()
                knockback_attacker("A", THUNDERSTEPS)
                card_unit("T", "player2", { 1.5, 1, 0 }, RAIDER)
                carriers({ 1.5, 1, 0 })
                activate("A")
                Combat._die_override = 20
                Combat._die_override_persist = true
                local asked = script(function(d)
                    local a = Bot.decision_answers(d)[1]
                    return a and a.value or { distract = false }
                end, 0)
                local answers = {}
                local real = State._decision_auto_resolver
                State._decision_auto_resolver = function(d)
                    local v = real(d)
                    if d.type == "distract" then
                        answers[#answers + 1] = v and v.distract == true
                    end
                    return v
                end
                local res
                Actions.perform_attack("A", "T", "melee", function(r)
                    res = r
                end)
                return asked, answers, res, State.units.T and State.units.T.health
            end
            local asked_now, answers_now, res_now, hp_now = run()
            local saved = Templates.distract_before_push
            reset_all()
            said = {}
            Templates.distract_before_push = nil
            local ok, asked_old, answers_old, res_old, hp_old = pcall(run)
            Templates.distract_before_push = saved
            assert(ok, asked_old)
            assert.are.equal(3, res_now.rider_damage, "fixture: Devastate makes the hit lethal")
            assert.is_true(res_now.damage - 3 < 12, "fixture: lethal only with the rider")
            assert.are.equal(asked_old[1].damage, asked_now[1].damage, "the same figure")
            assert.are.same(answers_old, answers_now)
            assert.is_true(answers_now[1], "the bot converts the lethal hit")
            assert.are.equal(hp_old, hp_now)
            assert.are.equal(12 - Templates.distract_damage(res_now), hp_now)
            assert.is_true(res_old.distracted == true and res_now.distracted == true)
        end
    )
end)

-- ===========================================================================
-- S292 second fix round, review A2. Distract converted a Knockback attacker's hit before the push; a Rush of
-- Salvation absorber then takes the hit, which the converting carrier turns into the critical graze. The absorb line
-- names that figure, not the scored damage.
-- ===========================================================================
describe("S292 A2 the Rush of Salvation line names the damage after Distract's conversion", function()
    local MAULER = "Cabra Mauler" -- Knockback 4
    local CUSTODIAN = "Brighthold Custodian" -- Distract

    it("the attack action: the absorber's line says the critical graze, which is what it takes", function()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("D", "player2", { 1.5, 1, 0 }, RAIDER)
        card_unit("C", "player2", { 1.5, 1, 1.5 }, CUSTODIAN)
        card_unit("B", "player2", { 4, 1, 3 }, RAIDER)
        activate("A")
        State.players.player2.hand = { "Rush of Salvation" }
        State.players.player2.echo = 20
        Combat._die_override = 20
        Combat._die_override_persist = true
        local seen = {}
        local result
        Actions.perform_attack("A", "D", "melee", function(r)
            result = r
        end)
        assert.is_table(State.pending_decision, "Rush offered: " .. chat())
        State.resolve_decision({ card_name = "Rush of Salvation" })
        State.resolve_decision({ target_id = "B" })
        State.resolve_decision({ destination = { 1.5, 1, -1.5 } })
        for _ = 1, 6 do
            local d = State.pending_decision
            if not d then
                break
            end
            seen[#seen + 1] = d.type
            if d.type == "distract" then
                State.resolve_decision({ distract = true })
            elseif d.type == "knockback_decision" then
                State.resolve_decision({ distance = 0 })
            else
                break
            end
        end
        assert.are.equal("distract", seen[1], table.concat(seen, ","))
        assert.is_table(result, chat() .. " | " .. table.concat(seen, ","))
        assert.is_true(result.distracted == true, "fixture: converted before the push")
        local cg = Templates.distract_damage(result)
        assert.is_true(result.damage > cg, "fixture: the scored damage differs from the critical graze")
        assert.are.equal(12 - cg, State.units.B.health, chat())
        assert.is_truthy(chat():find("absorbs " .. cg .. " damage", 1, true), chat())
        assert.is_falsy(chat():find("absorbs " .. result.damage .. " damage", 1, true), chat())
    end)

    it("the shared door (Actions.apply_attack_damage: skill attacks): the same", function()
        card_unit("A", "player1", { 0, 1, 0 }, MAULER)
        card_unit("D", "player2", { 1.5, 1, 0 }, RAIDER)
        card_unit("C", "player2", { 1.5, 1, 1.5 }, CUSTODIAN)
        card_unit("B", "player2", { 1.5, 1, -1.5 }, RAIDER)
        activate("A")
        local attack = { result_type = "hit", damage = 5, distracted = true, _distract_pre = { asked = { C = true } } }
        attack._distract_pre.converted_by = "C"
        State.units.C.exhausted = true
        local done = false
        Actions.apply_attack_damage("A", "D", "B", { damage = 5 }, {
            source = "attack",
            source_unit_id = "A",
            source_context = { attack_result = "hit", attack = attack, attack_type = "melee" },
        }, function()
            done = true
        end)
        assert.is_true(done)
        local cg = Templates.distract_damage(attack)
        assert.are.equal(12 - cg, State.units.B.health, chat())
        assert.is_truthy(chat():find("absorbs " .. cg .. " damage", 1, true), chat())
    end)
end)

-- ===========================================================================
-- S292 second fix round, review D2 (owner answer D: Cleave fires on a kill by any melee attack, whatever granted it,
-- except Divine Retribution's attack). Trial of Stone: "An ally performs a melee attack. Then the defender performs a
-- melee attack against that ally." A Cleave bearer ("Whenever this unit defeats a nearby enemy with a melee attack,
-- it may perform a free melee attack") whose swing defeats a nearby enemy is offered its free attack, once.
-- Also the review's untested term: Cleave's own chain (free_source "cleave_retaliation") is not answered a second
-- time by the on_attack_resolved trigger.
-- ===========================================================================
describe("S292 D2 Cleave after a Trial of Stone swing; Cleave's chain is answered once", function()
    local REVENANT = "Armored Revenant" -- Cleave 1, Counterattack 1
    local ROGARTH = "Rogarth, the Breaker" -- Cleave 1, Dash 1, Devastate 2

    local function count(seen, t)
        local n = 0
        for _, v in ipairs(seen) do
            if v == t then
                n = n + 1
            end
        end
        return n
    end

    local function trial_seat(active_id)
        activate(active_id)
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        State.players.player1.deck = { RAIDER, RAIDER }
        State.players.player2.deck = { RAIDER, RAIDER }
        Combat._die_override = 20
        Combat._die_override_persist = true
        local seen, ctxs = {}, {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            if d.type == "cleave_attack" then
                ctxs[#ctxs + 1] = { unit_id = d.context.unit_id, seat = d.player_key }
            end
            return nil
        end
        return seen, ctxs
    end

    it("a non-active ally's swing defeats the defender: its Cleave is offered once, labelled 'Cleave'", function()
        card_unit("C", "player1", { -8, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, RAIDER, 1)
        card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER)
        local seen, ctxs = trial_seat("C")
        Spells.play_spell("player1", "Trial of Stone", { "R", "E1" })
        assert.is_nil(State.units.E1, "fixture: the swing killed: " .. chat())
        assert.are.equal(1, count(seen, "cleave_attack"), table.concat(seen, ","))
        assert.are.equal("R", ctxs[1].unit_id)
        assert.are.equal("player1", ctxs[1].seat)
        assert.is_falsy(chat():find("(retaliation)", 1, true), chat())
    end)

    it("the ACTIVE ally's swing kill: its Cleave through the activation's own drain, once", function()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, RAIDER, 1)
        card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER)
        local seen, ctxs = trial_seat("R")
        Spells.play_spell("player1", "Trial of Stone", { "R", "E1" })
        assert.is_nil(State.units.E1, chat())
        assert.are.equal(1, count(seen, "cleave_attack"), table.concat(seen, ","))
        assert.are.equal("R", ctxs[1].unit_id)
    end)

    it("the ACTIVE ally's Cleave attack kills again: one more prompt for that kill, not two", function()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, RAIDER, 1)
        card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER, 1)
        card_unit("E3", "player2", { -1.5, 1, 0 }, RAIDER)
        local seen = trial_seat("R")
        local inner = State._decision_auto_resolver
        State._decision_auto_resolver = function(d)
            inner(d)
            if d.type == "cleave_attack" and count(seen, "cleave_attack") == 1 then
                return { target_id = "E2", attack_type = "melee" }
            end
            return nil
        end
        Spells.play_spell("player1", "Trial of Stone", { "R", "E1" })
        assert.is_nil(State.units.E1, chat())
        assert.is_nil(State.units.E2, "fixture: the Cleave attack killed: " .. chat())
        assert.are.equal(2, count(seen, "cleave_attack"), table.concat(seen, ","))
    end)

    it("the defender's swing back defeats the ally: the defender's Cleave is offered to its seat", function()
        card_unit("C", "player1", { -8, 1, 0 }, RAIDER)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER, 1)
        card_unit("G", "player2", { 1.5, 1, 0 }, ROGARTH)
        card_unit("X", "player1", { 1.5, 1, 1.5 }, RAIDER)
        local seen, ctxs = trial_seat("C")
        Spells.play_spell("player1", "Trial of Stone", { "A", "G" })
        assert.is_not_nil(State.units.G, "fixture: the ally's swing did not kill: " .. chat())
        assert.is_nil(State.units.A, "fixture: the swing back killed: " .. chat())
        assert.are.equal(1, count(seen, "cleave_attack"), table.concat(seen, ","))
        assert.are.equal("G", ctxs[1].unit_id)
        assert.are.equal("player2", ctxs[1].seat)
    end)

    it("a swing that kills nothing offers no Cleave (control)", function()
        card_unit("C", "player1", { -8, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, ROGARTH)
        card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER)
        local seen = trial_seat("C")
        Spells.play_spell("player1", "Trial of Stone", { "R", "E1" })
        assert.is_not_nil(State.units.E1)
        assert.are.equal(0, count(seen, "cleave_attack"), table.concat(seen, ","))
    end)

    it("Cleave's own chain kill (free_source 'cleave_retaliation') raises one prompt per kill, not two", function()
        card_unit("C", "player2", { -8, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("E1", "player2", { 1.5, 1, 0 }, RAIDER, 1)
        card_unit("E2", "player2", { 0, 1, 1.5 }, RAIDER, 1)
        card_unit("E3", "player2", { -1.5, 1, 0 }, RAIDER)
        activate("C")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local seen = {}
        State._decision_auto_resolver = function(d)
            seen[#seen + 1] = d.type
            if d.type == "cleave_attack" and count(seen, "cleave_attack") == 1 then
                return { target_id = "E2", attack_type = "melee" }
            end
            return nil
        end
        Actions._resolve_free_attack("R", "E1", "melee", { roll = { reason = "overwatch" } }, function() end)
        assert.is_nil(State.units.E1, "fixture: the first kill: " .. chat())
        assert.is_nil(State.units.E2, "fixture: Cleave's attack killed too: " .. chat())
        assert.are.equal(2, count(seen, "cleave_attack"), table.concat(seen, ","))
    end)
end)

-- ===========================================================================
-- S292 third fix round (owner ruling 2026-12-24: the order follows the FAQ). A Trial of Stone swing ("An ally
-- performs a melee attack. Then the defender performs a melee attack against that ally.") that defeats a nearby
-- enemy -- a Rush of Salvation absorber -- while the unit it was made against survives the hit triggers both the
-- swinger's Cleave ("Whenever this unit defeats a nearby enemy with a melee attack, it may perform a free melee
-- attack.") and the attacked unit's Counterattack ("Whenever a hit is scored against this unit, it may retaliate
-- after the damage resolves."). July 2026 FAQ p35, CLEAVE + PROTECTION + COUNTERATTACK: "... therefore triggering
-- both Cleave and Counterattack, which of these abilities resolve first? A: The player with initiative chooses."
-- The existing 14.4 side prompt (`concurrent_trigger_side`) is asked; the swing back (the card's "Then") follows
-- both. Before this round the answer always went first and nothing was asked.
-- ===========================================================================
describe("S292 Trial of Stone: Cleave and Counterattack after one swing, the initiative seat orders them", function()
    local REVENANT = "Armored Revenant" -- Cleave 1, Counterattack 1
    local ROGARTH = "Rogarth, the Breaker" -- Cleave 1, Dash 1, Devastate 2
    local real_settle

    before_each(function()
        real_settle = Actions._attack_declared_settle
    end)
    after_each(function()
        Actions._attack_declared_settle = real_settle
    end)

    ---Rush of Salvation's absorb: on the first declared attack by `attacker` against `for_id`, the fields the reaction
    ---writes on the window's context (read by Actions._attack_declared_settle) name `absorber`.
    local function absorb(attacker, absorber, for_id)
        local used = false
        local inner = Actions._attack_declared_settle
        Actions._attack_declared_settle = function(ctx, target_id, redirected, on_done)
            if not used and ctx.attacker_id == attacker and target_id == for_id then
                used = true
                ctx.damage_absorber_id = absorber
                ctx.absorb_for_id = for_id
            end
            return inner(ctx, target_id, redirected, on_done)
        end
    end

    ---The first chat line (prompts are logged into the chat as "<<type unit seat>>") containing `needle`.
    local function line_of(needle)
        for i, l in ipairs(said) do
            if l:find(needle, 1, true) then
                return i
            end
        end
        return nil
    end

    ---Active unit C (player1) casts Trial of Stone; every prompt is logged in the chat; the side prompt is answered
    ---`side`.
    local function cast(ally, defender, side)
        card_unit("C", "player1", { -8, 1, 0 }, RAIDER)
        activate("C")
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        State.players.player1.deck = { RAIDER, RAIDER }
        State.players.player2.deck = { RAIDER, RAIDER }
        Combat._die_override = 20
        Combat._die_override_persist = true
        local sides = {}
        State._decision_auto_resolver = function(d)
            local uid = type(d.context) == "table" and d.context.unit_id or nil
            said[#said + 1] = "<<" .. tostring(d.type) .. " " .. tostring(uid) .. " " .. tostring(d.player_key) .. ">>"
            if d.type == "concurrent_trigger_side" then
                sides[#sides + 1] = d
                return side
            end
            return nil
        end
        Spells.play_spell("player1", "Trial of Stone", { ally, defender })
        return sides
    end

    local function setup_first_swing()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("D", "player2", { 1.5, 1, 0 }, REVENANT)
        card_unit("K", "player2", { 0, 1, 1.5 }, RAIDER, 1)
        absorb("R", "K", "D")
    end

    it("the side prompt is asked once, at the initiative seat, naming both triggers", function()
        setup_first_swing()
        local sides = cast("R", "D", "player2")
        assert.is_nil(State.units.K, "fixture: the absorber fell: " .. chat())
        assert.are.equal(1, #sides, chat())
        local d = sides[1]
        assert.are.equal("player1", d.player_key)
        assert.are.equal("player1", d.context.sides[1].player_key)
        assert.are.same({ "Cleave — " .. REVENANT }, d.context.sides[1].labels)
        assert.are.equal("player2", d.context.sides[2].player_key)
        assert.are.same({ "Counterattack — " .. REVENANT }, d.context.sides[2].labels)
    end)

    it("'Theirs first': the defender's Counterattack resolves before the ally's Cleave", function()
        setup_first_swing()
        cast("R", "D", "player2")
        local side = line_of("<<concurrent_trigger_side")
        local counter = line_of("Blue Armored Revenant retaliates vs")
        local cleave = line_of("<<cleave_attack R") or line_of("Cleave triggered by the kill")
        assert.is_not_nil(side, chat())
        assert.is_not_nil(counter, chat())
        assert.is_not_nil(cleave, chat())
        assert.is_true(side < counter and counter < cleave, chat())
    end)

    it("'Mine first': the ally's Cleave before the Counterattack, and before the swing back", function()
        setup_first_swing()
        local r_health_at_cleave = nil
        local inner_drain = Phases._drain_retaliation_cleave
        Phases._drain_retaliation_cleave = function(uid, after, opts)
            if uid == "R" then
                r_health_at_cleave = State.units.R and State.units.R.health
            end
            return inner_drain(uid, after, opts)
        end
        local r_max = State.units.R.max_health
        cast("R", "D", "player1")
        Phases._drain_retaliation_cleave = inner_drain
        local counter = line_of("Blue Armored Revenant retaliates vs")
        local cleave = line_of("<<cleave_attack R player1>>")
        assert.is_not_nil(counter, chat())
        assert.is_not_nil(cleave, chat())
        assert.is_true(cleave < counter, chat())
        -- neither the answer nor the swing back (the card's "Then") has hit R when its Cleave is offered
        assert.are.equal(r_max, r_health_at_cleave, chat())
    end)

    it("the swing back's kill: the defender's Cleave and the ally's Counterattack, ordered the same way", function()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("D", "player2", { 1.5, 1, 0 }, ROGARTH)
        card_unit("K", "player1", { 1.5, 1, 1.5 }, RAIDER, 1)
        -- the ally's swing is absorbed by Rogarth's healthy ally L (no kill, no Cleave), so Rogarth swings back;
        -- that swing is absorbed by R's ally K, which falls nearby Rogarth
        card_unit("L", "player2", { -1.5, 1, 0 }, ROGARTH)
        absorb("R", "L", "D")
        absorb("D", "K", "R")
        local sides = cast("R", "D", "player1")
        assert.is_not_nil(State.units.L, "fixture: the first absorber stands: " .. chat())
        assert.is_nil(State.units.K, "fixture: the swing back's absorber fell: " .. chat())
        assert.are.equal(1, #sides, chat())
        assert.are.same({ "Counterattack — " .. REVENANT }, sides[1].context.sides[1].labels)
        assert.are.same({ "Cleave — " .. ROGARTH }, sides[1].context.sides[2].labels)
        -- 'Mine first' (player1 holds the ally's Counterattack): R's answer before Rogarth's Cleave
        local counter = line_of("Red Armored Revenant retaliates vs")
        local cleave = line_of("<<cleave_attack D player2>>") or line_of("Cleave triggered by the kill")
        assert.is_not_nil(counter, chat())
        assert.is_not_nil(cleave, chat())
        assert.is_true(line_of("<<concurrent_trigger_side") < counter and counter < cleave, chat())
    end)

    it("a bot initiative seat is not asked: its side first (the default order)", function()
        setup_first_swing()
        State.bot_players = { player1 = true }
        local sides = cast("R", "D", "player2")
        assert.are.equal(0, #sides, chat())
        local counter = line_of("Blue Armored Revenant retaliates vs")
        local cleave = line_of("<<cleave_attack R") or line_of("Cleave triggered by the kill")
        assert.is_not_nil(counter, chat())
        assert.is_not_nil(cleave, chat())
        assert.is_true(cleave < counter, chat())
    end)

    it("no answer held (the defender has no Counterattack): no side prompt, Cleave as before (control)", function()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("D", "player2", { 1.5, 1, 0 }, ROGARTH)
        card_unit("K", "player2", { 0, 1, 1.5 }, RAIDER, 1)
        absorb("R", "K", "D")
        local sides = cast("R", "D", "player2")
        assert.is_nil(State.units.K, chat())
        assert.are.equal(0, #sides, chat())
        assert.is_not_nil(line_of("<<cleave_attack R player1>>"), chat())
    end)
end)

-- ===========================================================================
-- S292 third fix round: CLEAVE + PROTECTION for a Trial of Stone swing. July 2026 FAQ p35 (December FAQ, same
-- entry): "If a unit with Cleave attacks an enemy, and another enemy that is not nearby the attacker is defeated as a
-- result of using Protection to absorb the damage, does the attacker gain a free melee attack from its Cleave
-- ability? A: No. Follow-up Question: If ... another enemy that is nearby the attacker is defeated as a result of
-- using Protection to absorb the damage, does the attacker gain a free melee attack from its Cleave ability? A: Yes."
-- The swing fires no on_attack_resolved; the absorb's rule (Templates.absorber_fell_nearby) is the attack path's.
-- Before this round the swing only counted the unit its damage was applied to, so neither case gave Cleave.
-- ===========================================================================
describe("S292 Trial of Stone: a Protection absorber the swing defeats gives Cleave only when nearby", function()
    local ROGARTH = "Rogarth, the Breaker" -- Cleave 1, POW 6/2

    local function board(knight_pos)
        card_unit("C", "player1", { -8, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 0, 1, 0 }, ROGARTH)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("K", "player2", knight_pos, KNIGHT, 2) -- Protection 1, 2 health left
        activate("C")
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        State.players.player1.deck = { RAIDER, RAIDER }
        State.players.player2.deck = { RAIDER, RAIDER }
        Combat._die_override = 15
        Combat._die_override_persist = true
        local cleaves = { count = 0 }
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                return { absorb = true }
            end
            if d.type == "cleave_attack" and d.context.unit_id == "R" then
                cleaves.count = cleaves.count + 1
            end
            return nil
        end
        return cleaves
    end

    it("the Knight, nearby the swinger, absorbs and is defeated: Rogarth's Cleave is offered", function()
        local cleaves = board({ 1.0, 1, 1.4 })
        assert.is_true(Movement.is_within("R", "K", 1), "fixture: nearby the swinger")
        Spells.play_spell("player1", "Trial of Stone", { "R", "D" })
        assert.is_nil(State.units.K, "fixture: the Knight's absorb defeated it: " .. chat())
        assert.is_not_nil(State.units.D, "fixture: the defender survived (no kill of its own): " .. chat())
        assert.are.equal(1, cleaves.count, chat())
    end)

    it("control: the Knight NOT nearby the swinger is defeated absorbing: no Cleave", function()
        local cleaves = board({ 3.1, 1, 0 })
        assert.is_false(Movement.is_within("R", "K", 1), "fixture: not nearby the swinger")
        Spells.play_spell("player1", "Trial of Stone", { "R", "D" })
        assert.is_nil(State.units.K, "fixture: the Knight's absorb defeated it: " .. chat())
        assert.is_not_nil(State.units.D, chat())
        assert.are.equal(0, cleaves.count, chat())
        assert.is_falsy(chat():find("Cleave triggered", 1, true), chat())
    end)
end)

-- ===========================================================================
-- Owner ruling 2026-12-24 (docs/decisions.md, Cleave): a Martyr's Vexillum bearer ("This unit may absorb damage that
-- would be dealt to an ally within 3 inches") that dies absorbing a hit counts as the FAQ p35 CLEAVE + PROTECTION
-- absorber does: nearby the attacker gives Cleave ("Whenever this unit defeats a nearby enemy with a melee attack"),
-- not nearby gives none. On the normal attack path and on a Trial of Stone swing (Templates.absorber_fell_nearby).
-- Before the ruling the Vexillum absorb wrote neither flag, so neither path gave Cleave.
-- ===========================================================================
describe("S292 Martyr's Vexillum: a bearer that dies absorbing gives Cleave only when nearby", function()
    local ROGARTH = "Rogarth, the Breaker" -- Cleave 1, POW 6/2

    ---Rogarth (player1) at the origin, the defender D (Raider, player2) 1.6" away, the Vexillum bearer V (Raider,
    ---player2, 2 health left) at `bearer_pos`; `caster` set: the active unit is a far Raider casting Trial of Stone.
    local function board(bearer_pos, caster)
        if caster then
            card_unit("C", "player1", { -8, 1, 0 }, RAIDER)
        end
        card_unit("R", "player1", { 0, 1, 0 }, ROGARTH)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("V", "player2", bearer_pos, RAIDER, 2)
        assert.is_true(EffectRegistry.equip_attachment("V", "Martyr's Vexillum") == true)
        assert.is_true(Movement.is_within("V", "D", 3), "fixture: the bearer reaches the defender")
        activate(caster and "C" or "R")
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        State.players.player1.deck = { RAIDER, RAIDER }
        State.players.player2.deck = { RAIDER, RAIDER }
        Combat._die_override = 15
        Combat._die_override_persist = true
        local seen = { cleaves = 0, absorbs = 0 }
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" and d.context and d.context.source_label == "Martyr's Vexillum" then
                seen.absorbs = seen.absorbs + 1
                return { absorb = true }
            end
            if d.type == "cleave_attack" and d.context.unit_id == "R" then
                seen.cleaves = seen.cleaves + 1
            end
            return nil
        end
        return seen
    end

    local NEAR = { 1.0, 1, 1.4 }
    local FAR = { 3.1, 1, 0 }

    it("attack: the bearer, nearby the attacker, dies absorbing: Rogarth's Cleave is offered", function()
        local seen = board(NEAR, false)
        assert.is_true(Movement.is_within("R", "V", 1), "fixture: nearby the attacker")
        Actions.perform_attack("R", "D", "melee", function() end)
        assert.are.equal(1, seen.absorbs, chat())
        assert.is_nil(State.units.V, "fixture: the absorb defeated the bearer: " .. chat())
        assert.is_not_nil(State.units.D, "fixture: the defender survived: " .. chat())
        assert.are.equal(1, seen.cleaves, chat())
    end)

    it("attack, control: the bearer NOT nearby the attacker dies absorbing: no Cleave", function()
        local seen = board(FAR, false)
        assert.is_false(Movement.is_within("R", "V", 1), "fixture: not nearby the attacker")
        Actions.perform_attack("R", "D", "melee", function() end)
        assert.are.equal(1, seen.absorbs, chat())
        assert.is_nil(State.units.V, chat())
        assert.is_not_nil(State.units.D, chat())
        assert.are.equal(0, seen.cleaves, chat())
    end)

    it("Trial of Stone: the bearer, nearby the swinger, dies absorbing: Rogarth's Cleave is offered", function()
        local seen = board(NEAR, true)
        Spells.play_spell("player1", "Trial of Stone", { "R", "D" })
        assert.are.equal(1, seen.absorbs, chat())
        assert.is_nil(State.units.V, "fixture: the absorb defeated the bearer: " .. chat())
        assert.is_not_nil(State.units.D, "fixture: the defender survived: " .. chat())
        assert.are.equal(1, seen.cleaves, chat())
    end)

    it("Trial of Stone, control: the bearer NOT nearby the swinger dies absorbing: no Cleave", function()
        local seen = board(FAR, true)
        Spells.play_spell("player1", "Trial of Stone", { "R", "D" })
        assert.are.equal(1, seen.absorbs, chat())
        assert.is_nil(State.units.V, chat())
        assert.is_not_nil(State.units.D, chat())
        assert.are.equal(0, seen.cleaves, chat())
        assert.is_falsy(chat():find("Cleave triggered", 1, true), chat())
    end)
end)

-- ===========================================================================
-- Verifier additions (V_mutation.md): fixes the mutation run found with no regression cover.
-- ===========================================================================
describe("S292 verifier: Dreadheart's Presence on Valorous Command / For Hate's Sake's scripted door", function()
    require("effects.nartak_spells")

    local function banned_pair()
        card_unit("M", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("M")
        State.current_activation.cannot_attack = true
        State._decision_auto_resolver = function()
            return nil
        end
    end

    for _, spell in ipairs({ "Valorous Command", "For Hate's Sake" }) do
        it(spell .. ": the banned unit named on the scripted door is refused; nothing paid, the card stays", function()
            banned_pair()
            State.players.player1.echo = 10
            State.players.player1.hand = { spell }
            local ok = pcall(Spells.play_spell, "player1", spell, { "M" }, function() end)
            assert.is_true(ok)
            assert.are.equal(10, State.players.player1.echo, chat())
            assert.are.same({ spell }, State.players.player1.hand)
            assert.are.equal(0, #(State.current_activation.granted_actions or {}))
        end)
    end

    it("control: without the ban the same scripted Valorous Command is paid", function()
        banned_pair()
        State.current_activation.cannot_attack = nil
        State.players.player1.echo = 10
        State.players.player1.hand = { "Valorous Command" }
        pcall(Spells.play_spell, "player1", "Valorous Command", { "M" }, function() end)
        assert.is_true(State.players.player1.echo < 10, chat())
    end)

    it("For Hate's Sake's ally slot leaves out the banned unit (control: offered without the ban)", function()
        banned_pair()
        local f = Spells.DEFINITIONS["For Hate's Sake"].candidate_filter
        assert.is_false(f("M", {}, nil, "player1"))
        State.current_activation.cannot_attack = nil
        assert.is_true(f("M", {}, nil, "player1"))
    end)
end)

describe("S292 verifier: every caller hands the after-roll step its roll (A30)", function()
    local seen
    local real

    before_each(function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.5, 1, 0 }, RAIDER)
        activate("A")
        seen = nil
        real = SpellsSwift.offer_step_swifts
        SpellsSwift.offer_step_swifts = function(spec, done)
            if spec.step == "after_attack_roll" then
                seen = spec.context
            end
            done()
        end
    end)

    after_each(function()
        SpellsSwift.offer_step_swifts = real
    end)

    local function assert_roll(die)
        assert.is_table(seen, "the after-roll step was offered")
        assert.are.equal(die, seen.die_value)
        assert.is_number(seen.roll_total)
        assert.is_number(seen.target_def)
        assert.is_string(seen.roll_result)
    end

    it("the attack action (Actions.perform_attack)", function()
        Combat._die_override = 12
        Combat._die_override_persist = true
        Actions.perform_attack("A", "E", "melee", function() end)
        assert_roll(12)
    end)

    it("a retaliation / free hit (Combat.offer_after_roll_then)", function()
        Combat.offer_after_roll_then("A", "E", "retaliation", function() end, function() end)(12)
        assert_roll(12)
    end)

    it("an attack outside perform_attack (Actions.roll_windows_then)", function()
        Actions.roll_windows_then("A", "E", "melee", "free attack", function() end, function() end)(12)
        assert_roll(12)
    end)
end)
