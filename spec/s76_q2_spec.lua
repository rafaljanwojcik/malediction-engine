-- S76 builder Q2: Penance (level 2), the s56 fence's last dead attachment.
--
--   Expiatrine Scourge (attachment, 2 echo) -- Penance 2: "Whenever this unit
--   performs an attack, you may deal up to 2 damage to it. If you do, that
--   attack deals that much extra damage."
--
-- Delegated rulings (S76, owner mandate -- the recommended reading, recorded):
--   PN-1 WHEN. Immediately before the attack's d20 is rolled: after the
--        declaration, the attack_declared swift window (a Shifting Winds
--        redirect is final), the ranged-while-engaged free hits and the
--        "target still exists" check -- so the prompt names the defender the
--        die will be rolled against, and a bearer killed by a free hit is
--        never asked. The self-damage lands then, before the roll.
--   PN-2 MITIGATION. "Deal damage" goes through the normal damage pipeline
--        (Resistance, Shielded, empower ... apply). OVERTURNED by the session
--        owner (S76 F2, ruling PN-2'): the extra damage is the amount CHOSEN,
--        provided the bearer actually suffered at least 1 ("if you do": a
--        payment mitigated to 0 is not doing it -> +0). It used to be the
--        health delta. It is dealt through the SYNC (3-arg) apply_damage --
--        the Fang of the Damned precedent for a self-inflicted cost
--        (actions.lua, use_fang): no absorb prompt (Vexillum / Protection),
--        no Persist, no damage_about_to_be_dealt swift window between the
--        answer and the die. (The reason is to keep the gate one decision
--        wide; under PN-2' an absorb that took ALL of it would cancel the
--        bonus, which is why the sync path matters more, not less.)
--   PN-3 THE OFFER is 0 .. min(level, current health): Penance 2 -> up to 2,
--        never more than the bearer has. Choosing all of it kills the bearer;
--        the attack then does not happen (no die, no damage, no outcome
--        event) and the defeat credits no killer (the Fang precedent: a
--        self-kill credits nobody; mastery goes to the opponent as for any
--        defeat). An answer above the cap is clamped to it.
--   PN-4 WHICH ATTACKS. Every attack the bearer performs: its own attack
--        (charge included), a Cleave / Single Minded / granted / mirrored free
--        attack (Actions._resolve_free_attack), a granted-AP attack, Fang of
--        the Damned's free attack, and a retaliation or engagement free hit
--        (game_rules section 6.6: "a reactive melee attack"; the S75 Clean
--        Strike reading CS-a is the precedent -- "every attack the bearer
--        makes"). SKILL attacks (Wild Strike & co, effects/skills.lua), Trial
--        of Stone / Rebounding Throw (effects/spells.lua) and Divine
--        Retribution / Tempest Scepter's path attacks (effects/legacies.lua)
--        are attacks too, but roll their dice in files this builder does not
--        own -- they need the same one-call wrap (Combat.offer_penance) and
--        are reported in the hand-back, NOT covered here.
--   PN-5 THE PROMPT: decision type "penance" at the bearer OWNER's seat; the
--        answer is an amount -- { card_name = "1" | "2" } (the card-pick slot
--        click), { amount = n } or a number. Anything else ("decline", {},
--        junk) is 0. A bot seat is never asked and declines (the Necrophage
--        precedent: the "may" is declined). An unrenderable prompt declines.
--   PN-6 THE EXTRA DAMAGE rides the named bonus-damage channel
--        (Combat.resolve_attack's ONE `bonus_damage` read, S53 CA-31): it
--        lands on every result, the natural 1 included, and is returned in
--        `result.bonus_damage`. It is bound to THAT attack's defender and
--        spent by the real resolve (a preview reports it and leaves it up).
--   PN-7 RELOAD: Flow class B (contract G36). Raised mid-attack; its
--        continuation is a closure, so a reload loses the prompt (and the
--        attack's die with it). CORRECTED S76 F2 (PN-7'): this used to say
--        "as a lost die_roll already does" while the bearer's own attack
--        refunded its AP for a lost die_roll and NOT for a lost Penance offer
--        one step earlier. The offer now carries the die_roll's settle fields
--        (perform_attack / free / reason / attacker_id), and Flow settles the
--        two identically (spec/s76_f2_spec.lua M1). Nothing was dealt before
--        the answer.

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

local RAIDER = "Boneclaw Raider" -- acc 2, def 12, hp 12, pow 4/2, melee, no Clumsy
local SCOURGE = "Expiatrine Scourge" -- Penance 2, 2 echo
local AEGIS = "Guardian's Aegis" -- Resistance 1 (+ Shield Wall 2)

-- 🔴 THE UNIMPLEMENTED LIFT. Penance is still declared in
-- EffectRegistry.UNIMPLEMENTED_SKILLS (registry.lua, not this builder's file):
-- while it is, equipping the Scourge grants nothing. Every example lifts the
-- line and puts it back after. Once Fable deletes the line at merge this lift
-- saves nil and restores nil -- a no-op kept as a belt (the s75_p2 shape).
local saved_decl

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
    saved_decl = EffectRegistry.UNIMPLEMENTED_SKILLS["Penance"]
    EffectRegistry.UNIMPLEMENTED_SKILLS["Penance"] = nil -- the lift (see above)
    reset_all()
end)

after_each(function()
    State.set_bot_driving(false)
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    EffectRegistry.UNIMPLEMENTED_SKILLS["Penance"] = saved_decl -- the restore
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

---The Scourge bearer "pb" (player1) and its enemy "tg" (player2), melee range.
local function board(bearer_health, target_health)
    card_unit("pb", "player1", { 0, 1, 0 }, RAIDER, bearer_health)
    card_unit("tg", "player2", { 2, 1, 0 }, RAIDER, target_health)
    equip("pb", SCOURGE)
end

---Answer every prompt: `penance` with `penance_answer`, `die_roll` with `die`,
---anything else with {} (swing / default). Records every type raised, in order,
---and the last penance decision.
local log
local function auto(penance_answer, die)
    log = { seen = {}, penance = nil }
    State._decision_auto_resolver = function(entry)
        table.insert(log.seen, entry.type)
        if entry.type == "penance" then
            log.penance = entry
            return penance_answer
        end
        if entry.type == "die_roll" then
            return die or 15
        end
        return {}
    end
end

local function count_of(list, v)
    local n = 0
    for _, x in ipairs(list) do
        if x == v then
            n = n + 1
        end
    end
    return n
end

local function attack(a, t, kind)
    local res
    Actions.perform_attack(a, t, kind or "melee", function(r)
        res = r
    end)
    assert.is_truthy(res, "the attack terminal ran")
    return res
end

local function index_of(list, v)
    for i, x in ipairs(list) do
        if x == v then
            return i
        end
    end
    return nil
end

-- =========================================================================
describe("S76 Q2 -- Penance: the declaration", function()
    it("D1. Penance reads implemented (it has engine code)", function()
        assert.is_truthy(EffectRegistry.is_skill_implemented("Penance"))
        assert.is_truthy(Templates.DEFINITIONS["Penance"])
    end)

    it("D2. Expiatrine Scourge equips WHOLE and has_skill reads the printed level", function()
        local imp = EffectRegistry.attachment_implementation(SCOURGE)
        assert.is_false(imp.dead)
        assert.are.same({}, imp.missing)
        assert.are.same({ "Penance" }, imp.granted)
        card_unit("pb", "player1", { 0, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        assert.are.equal(2, EffectRegistry.has_skill("pb", "Penance"))
    end)
end)

-- =========================================================================
describe("S76 Q2 -- Penance: the bearer's own attack", function()
    it("P0. the prompt is raised at the bearer owner's seat, BEFORE the die, offering 0..2", function()
        board()
        activate("pb")
        auto("decline")
        attack("pb", "tg")
        local ip, id = index_of(log.seen, "penance"), index_of(log.seen, "die_roll")
        assert.is_truthy(ip, "penance was offered")
        assert.is_truthy(id, "the die was rolled")
        assert.is_true(ip < id, "penance comes before the die")
        assert.are.equal(1, count_of(log.seen, "penance"), "asked once per attack")
        assert.are.equal("player1", log.penance.player_key)
        assert.are.equal("pb", log.penance.unit_id)
        assert.are.equal(2, log.penance.context.max)
        assert.are.equal("tg", log.penance.context.target_id)
    end)

    it("P1. 0 chosen (decline): nothing is dealt, the attack deals its printed damage", function()
        board()
        activate("pb")
        auto("decline")
        local res = attack("pb", "tg")
        assert.is_true(res.valid)
        assert.are.equal(12, State.units.pb.health, "no self-damage")
        assert.are.equal(8, State.units.tg.health, "hit 4")
    end)

    it("P2. 1 chosen: the bearer suffers 1, the attack deals 1 extra", function()
        board()
        activate("pb")
        auto({ card_name = "1" })
        attack("pb", "tg")
        assert.are.equal(11, State.units.pb.health)
        assert.are.equal(7, State.units.tg.health, "hit 4 + 1")
    end)

    it("P3. 2 chosen: the bearer suffers 2, the attack deals 2 extra (result.bonus_damage)", function()
        board()
        activate("pb")
        local outcome
        Events.on("on_attack_outcome", function(d)
            outcome = d
        end, { source_id = "s76q2_outcome" })
        auto({ card_name = "2" })
        attack("pb", "tg")
        assert.are.equal(10, State.units.pb.health)
        assert.are.equal(6, State.units.tg.health, "hit 4 + 2")
        assert.is_truthy(outcome, "the G41 outcome event still fires")
        assert.are.equal(6, outcome.result.damage)
        assert.are.equal(2, outcome.result.bonus_damage)
        assert.are.equal("hit", outcome.result_type)
    end)

    it("P4. the extra damage lands on a natural 1 too (named extra damage, section 6.3)", function()
        board()
        activate("pb")
        auto({ amount = 2 }, 1)
        attack("pb", "tg")
        assert.are.equal(12 - (1 + 2), State.units.tg.health, "crit graze 1 + 2")
    end)

    it("P5. the offer is capped at the bearer's health", function()
        board(1)
        activate("pb")
        auto("decline")
        attack("pb", "tg")
        assert.are.equal(1, log.penance.context.max, "1 health -> up to 1")
        assert.are.same({ "1" }, log.penance.context.options)
    end)

    it("P5b. an answer above the cap is clamped to it (5 -> 2)", function()
        board()
        activate("pb")
        auto({ amount = 5 })
        attack("pb", "tg")
        assert.are.equal(10, State.units.pb.health)
        assert.are.equal(6, State.units.tg.health)
    end)

    it("P6. the bearer killed by its own Penance: no die, no damage, no outcome, no killer", function()
        board(2)
        activate("pb")
        local outcome_fired = false
        Events.on("on_attack_outcome", function()
            outcome_fired = true
        end, { source_id = "s76q2_outcome" })
        local killer = "unset"
        Events.on("on_unit_defeated", function(d)
            if d.unit_id == "pb" then
                killer = d.killer_id
            end
        end, { source_id = "s76q2_defeat" })
        auto({ card_name = "2" })
        local res = attack("pb", "tg")
        assert.is_nil(State.units.pb, "the bearer is defeated")
        assert.is_nil(index_of(log.seen, "die_roll"), "no die is rolled")
        assert.are.equal(12, State.units.tg.health, "the attack never happened")
        assert.is_false(outcome_fired)
        assert.is_nil(killer, "a self-kill credits nobody")
        assert.is_true(res.cancelled == true, "the attack is cancelled")
    end)

    it("P6b. from the seat (Phases._action_attack): a Penance self-kill ends the activation and hands off", function()
        board(2)
        activate("pb")
        Combat._die_override = 15
        Combat._die_override_persist = true
        Phases._action_attack("pb", "tg", "melee")
        assert.are.equal("penance", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "2" })
        assert.is_nil(State.units.pb)
        assert.is_nil(State.current_activation, "the activation is torn down")
        assert.are.equal(12, State.units.tg.health)
        local pd = State.pending_decision
        assert.is_truthy(pd, "the turn did not freeze: a next prompt is up")
        assert.are.equal("player2", pd.player_key, "handed to the other seat")
    end)

    -- AMENDED S76 F2 (ruling PN-2'): the extra is the amount CHOSEN once any
    -- was suffered -- this used to pin "deals 1 extra" (the health delta).
    it("P7. mitigation: Resistance 1 on the bearer -- choose 2, suffer 1, the attack deals 2 extra", function()
        board()
        equip("pb", AEGIS)
        activate("pb")
        auto({ card_name = "2" })
        attack("pb", "tg")
        assert.are.equal(11, State.units.pb.health, "2 - Resistance 1")
        assert.are.equal(6, State.units.tg.health, "hit 4 + the 2 chosen (1 was suffered)")
    end)

    it("P8 (FLIPPED S92). a bot seat is asked like any seat", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player1 = true }
        activate("pb")
        auto({ card_name = "2" })
        attack("pb", "tg")
        -- catches: the penance bot gate back
        assert.are.equal(1, count_of(log.seen, "penance"))
        assert.are.equal(10, State.units.pb.health, "the 2 it chose")
        assert.are.equal(6, State.units.tg.health, "hit 4 + 2")
    end)

    it("P8u (undriven). a bot seat is never asked and declines", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player1 = true }
        activate("pb")
        auto({ card_name = "2" })
        attack("pb", "tg")
        assert.are.equal(0, count_of(log.seen, "penance"))
        assert.are.equal(12, State.units.pb.health)
        assert.are.equal(8, State.units.tg.health)
    end)

    it("P9. an unrenderable prompt declines and the attack goes on", function()
        board()
        activate("pb")
        Combat._die_override = 15
        Combat._die_override_persist = true
        local res
        Actions.perform_attack("pb", "tg", "melee", function(r)
            res = r
        end)
        assert.are.equal("penance", State.pending_decision and State.pending_decision.type)
        local d = State.pending_decision
        State.pending_decision = nil
        d.on_refused(d)
        assert.is_truthy(res, "the attack finished")
        assert.are.equal(12, State.units.pb.health)
        assert.are.equal(8, State.units.tg.health)
    end)

    it("P10. answered through State.resolve_decision (the seat's click), junk reads as 0", function()
        board()
        activate("pb")
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("pb", "tg", "melee", function() end)
        assert.are.equal("penance", State.pending_decision.type)
        State.resolve_decision({ card_name = "banana" })
        assert.are.equal(12, State.units.pb.health)
        assert.are.equal(8, State.units.tg.health)
    end)

    -- AMENDED S76 F2: the title promised a second attack the body never made.
    -- It now makes it -- paid first, declined second -- and the second deals
    -- its printed damage only.
    it("P11. the extra is bound to THAT attack: a decline next attack carries nothing over", function()
        board()
        activate("pb")
        State.current_activation.ap = 4
        Combat._die_override = 15
        Combat._die_override_persist = true
        Actions.perform_attack("pb", "tg", "melee", function() end)
        State.resolve_decision({ card_name = "2" })
        assert.are.equal(6, State.units.tg.health)
        -- A preview after the attack shows no leftover bonus.
        assert.are.equal(4, Combat.preview_attack("pb", "tg", "melee", 15).damage)
        assert.is_nil(Combat.penance_pending("pb"))
        -- The second attack, declined: printed 4 only.
        local res
        Actions.perform_attack("pb", "tg", "melee", function(r)
            res = r
        end)
        assert.are.equal("penance", State.pending_decision and State.pending_decision.type)
        State.resolve_decision("decline")
        assert.is_truthy(res and res.valid, "the second attack resolved")
        assert.are.equal(2, State.units.tg.health, "6 - 4: nothing carried over")
        assert.are.equal(10, State.units.pb.health, "no second payment")
    end)

    it("P12. a preview between the answer and the roll reports the extra and does not spend it", function()
        board()
        card_unit("tg2", "player2", { 0, 1, 2 }, RAIDER)
        activate("pb")
        local previewed, other
        State._decision_auto_resolver = function(entry)
            if entry.type == "penance" then
                return { card_name = "2" }
            end
            if entry.type == "die_roll" then
                other = Combat.preview_attack("pb", "tg2", "melee", 15).damage
                previewed = Combat.preview_attack("pb", "tg", "melee", 15).damage
                return 15
            end
            return {}
        end
        attack("pb", "tg")
        assert.are.equal(4, other, "the extra is bound to the defender the offer named")
        assert.are.equal(6, previewed)
        assert.are.equal(6, State.units.tg.health, "the real attack still got it")
    end)
end)

-- =========================================================================
describe("S76 Q2 -- Penance: the other attacks the bearer performs", function()
    it("R1. a retaliation / free hit is an attack the bearer performs: offered, +extra", function()
        board()
        auto({ card_name = "2" })
        local done = false
        Combat.resolve_retaliation("pb", "tg", function()
            done = true
        end, "free_hit")
        assert.is_true(done)
        assert.are.equal(1, count_of(log.seen, "penance"))
        assert.is_true(index_of(log.seen, "retaliation_offer") < index_of(log.seen, "penance"))
        assert.are.equal(10, State.units.pb.health)
        assert.are.equal(6, State.units.tg.health)
    end)

    it("R2. a retaliating bearer killed by its own Penance never swings; the chain advances", function()
        board(1)
        auto({ card_name = "1" })
        local got = "unset"
        Combat.resolve_retaliation("pb", "tg", function(r)
            got = r
        end, "retaliation")
        assert.is_nil(State.units.pb)
        assert.is_nil(got, "the no-retaliation terminal: callback(nil)")
        assert.is_nil(index_of(log.seen, "die_roll"))
        assert.are.equal(12, State.units.tg.health)
    end)

    it("R3. a free attack (Actions._resolve_free_attack) is offered", function()
        board()
        auto({ card_name = "1" })
        local res
        Actions._resolve_free_attack("pb", "tg", "melee", nil, function(r)
            res = r
        end)
        assert.is_true(res.valid)
        assert.are.equal(11, State.units.pb.health)
        assert.are.equal(7, State.units.tg.health)
    end)

    it("R4. a free attack whose bearer dies to Penance reports self_defeated, no die", function()
        board(1)
        auto({ card_name = "1" })
        local res
        Actions._resolve_free_attack("pb", "tg", "melee", nil, function(r)
            res = r
        end)
        assert.is_nil(State.units.pb)
        assert.is_true(res.self_defeated == true)
        assert.is_nil(index_of(log.seen, "die_roll"))
        assert.are.equal(12, State.units.tg.health)
    end)

    it("R5. a granted-AP attack is offered", function()
        board()
        State.current_activation = {
            unit_id = "pb",
            ap = 2,
            skill_usage = {},
            granted_actions = { { unit_id = "pb", action = "ap_action", ap_budget = 2 } },
        }
        auto({ card_name = "2" })
        local res
        Actions.execute_granted_ap_action("pb", "attack", { target_id = "tg" }, function(r)
            res = r
        end)
        assert.is_true(res.valid)
        assert.are.equal(10, State.units.pb.health)
        assert.are.equal(6, State.units.tg.health)
    end)

    it("R6. a granted-AP attack whose bearer dies to Penance: no die, self_defeated", function()
        board(1)
        State.current_activation = {
            unit_id = "pb",
            ap = 2,
            skill_usage = {},
            granted_actions = { { unit_id = "pb", action = "ap_action", ap_budget = 2 } },
        }
        auto({ card_name = "1" })
        local res
        Actions.execute_granted_ap_action("pb", "attack", { target_id = "tg" }, function(r)
            res = r
        end)
        assert.is_nil(State.units.pb)
        assert.is_true(res.self_defeated == true)
        assert.is_nil(index_of(log.seen, "die_roll"))
    end)

    it("R7. Fang of the Damned's free attack is offered (after Fang's own 3)", function()
        board()
        table.insert(State.units.pb.attachments, "Fang of the Damned")
        activate("pb")
        auto({ card_name = "2" }, 5)
        local res
        Actions.use_fang("pb", "tg", "melee", function(r)
            res = r
        end)
        assert.is_true(res.valid)
        assert.are.equal(1, count_of(log.seen, "penance"))
        -- 12 - Fang 3 - Penance 2 = 7; die 5 + acc 2 = 7 < def 12 -> graze 2 + 2.
        assert.are.equal(7, State.units.pb.health)
        assert.are.equal(8, State.units.tg.health)
    end)

    it("R8. Fang's free attack whose bearer dies to Penance: no die, self_defeated", function()
        board(5)
        table.insert(State.units.pb.attachments, "Fang of the Damned")
        activate("pb")
        auto({ card_name = "2" }, 5)
        local res
        Actions.use_fang("pb", "tg", "melee", function(r)
            res = r
        end)
        assert.is_nil(State.units.pb)
        assert.is_true(res.self_defeated == true)
        assert.is_nil(index_of(log.seen, "die_roll"))
        assert.are.equal(12, State.units.tg.health)
    end)
end)

-- =========================================================================
describe("S76 Q2 -- Penance: reload", function()
    it("L1. the decision type is Flow class B", function()
        assert.are.equal("B", Flow.CLASS.penance)
    end)
end)
