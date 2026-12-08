-- S143 -- SPIRIT MASTER: the attack is made with the master's abilities, all of
-- them, and none of the Spirit's own. Every unit and item is a REAL CARD_DB row.
--
-- SKILL_DB "Spirit Master": "Another Spirit ally within 6 inches performs a
-- melee attack using this unit's ACC, POW, and abilities instead of its own."
-- July 2026 FAQ p31, SPIRIT MASTER: the master's attachment abilities pass to
-- the Spirit ("A: Yes"); the Spirit's own attachment abilities do not ("A: No").
-- Owner ruling 2026-11-16: effects that OTHERS put on the Spirit (enemy auras, a
-- spell such as Brutal Outburst's +3 ACC on the Spirit) still apply to that
-- attack; they are not the Spirit's own abilities.
--
-- S130 swapped the attachment abilities only. S143 swaps the PRINTED ones too,
-- runs the pair's validation with the master's abilities (Reach), lets others'
-- POW effects on the Spirit through, and keeps what emanates onto other units
-- (auras) with its bearer (EffectRegistry.spirit_master_stays).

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

local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, ACC 4, POW 5/3, a Spirit
local THRICE = "Thrice Murdered" -- a Spirit: Energy Drain 3, Flying, Phasing; ACC 4, POW 5/3, HP 15
local REVENANT = "Armored Revenant" -- a Spirit: Cleave, Counterattack; HP 12
local EPHER = "Epher, the Setting Sun" -- a Spirit: Reach 3, Sweep
local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2
local VORENDAL = "Vorendal, the Dreadheart" -- Aura of Fear
local COMMANDER = "Warfront Commander" -- Inspire (other allies within 6": +1 ACC)
local IRYNIA = "Irynia and Aratan" -- Aura of Swarm (other allies within 6" gain Swarm 1)
local HORNED_HELMET = "Horned Helmet" -- attachment: Knockback 4, Power 1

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

local real_print
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_print = _G.printToAll
    _G.printToAll = function() end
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

---A unit from its REAL CARD_DB row. `extra` appends skill records the unit
---holds by other means (S143 needs masters other than Griza: the only printed
---Spirit Master is Griza, whose other skill -- Soul Sacrifice -- is no attack
---ability, so a lent PRINTED attack ability can only be shown on a unit that
---holds Spirit Master beside one).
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

local SM = { { name = "Spirit Master", level = 1 } }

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

local function equip(uid, item)
    local ok, why = EffectRegistry.equip_attachment(uid, item, nil, { reason = "transfer" })
    assert.is_true(ok and true or false, "fixture: equip " .. item .. ": " .. tostring(why))
end

local function decline_all()
    State._decision_auto_resolver = function(d)
        if d.type == "knockback_decision" then
            return 0
        end
        return nil
    end
end

local function deep_copy(t)
    if type(t) ~= "table" then
        return t
    end
    local c = {}
    for k, v in pairs(t) do
        c[k] = deep_copy(v)
    end
    return c
end

---Read `fn()` at the attack's on_attack_resolved fire (priority 1: before every
---trigger) -- inside the loan.
local function spy_in_attack(fn)
    local seen = {}
    Events.on("on_attack_resolved", function()
        seen[#seen + 1] = fn()
    end, { source_id = "s143_spy", priority = 1 })
    return seen
end

-- ===========================================================================
describe("S143 OWN -- the Spirit's own PRINTED abilities are suspended for the attack", function()
    it("OWN1. Thrice Murdered's printed Energy Drain 3 does not heal it on a Spirit Master hit", function()
        -- "using this unit's ... abilities instead of its own". Pre-S143 the
        -- printed Energy Drain stayed live: 10 -> 13.
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, THRICE, 10)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        die(15) -- 15 + Griza's ACC 4 = 19 >= DEF 12: a hit for Griza's 5
        decline_all()
        local skills_before = deep_copy(State.units.P.skills)
        local order_before = deep_copy(EffectRegistry._by_unit.P)
        local seen = spy_in_attack(function()
            return {
                drain = EffectRegistry.has_skill("P", "Energy Drain"),
                flying = EffectRegistry.has_skill("P", "Flying"),
                phasing = EffectRegistry.has_skill("P", "Phasing"),
            }
        end)
        local res
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.equal(12 - 5, State.units.A.health)
        assert.are.equal(10, State.units.P.health, "no Energy Drain: the Spirit's own ability is suspended")
        -- S143 fix round: Phasing (graze immunity, the bearer's protection)
        -- stays with the Spirit through the window.
        assert.are.same({ { drain = false, flying = false, phasing = 1 } }, seen)
        -- restored exactly: levels, the serialized record, the registry order
        assert.are.equal(3, EffectRegistry.has_skill("P", "Energy Drain"))
        assert.are.equal(1, EffectRegistry.has_skill("P", "Phasing"))
        assert.are.same(skills_before, State.units.P.skills)
        assert.are.same(order_before, EffectRegistry._by_unit.P)
        assert.is_nil(next(EffectRegistry._suspended), "no suspension mark is left")
    end)

    it("OWN2. Armored Revenant's printed Cleave: no free attack after its Spirit Master kill", function()
        -- Cleave: "Whenever this unit defeats a nearby enemy with a melee
        -- attack, it may perform a free melee attack." The Revenant's own Cleave
        -- is not one of the master's abilities.
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER, 1)
        card_unit("B", "player2", { 3, 1, 1.6 }, RAIDER)
        activate("M")
        die(15)
        decline_all()
        local seen = spy_in_attack(function()
            return EffectRegistry.has_skill("P", "Cleave")
        end)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.is_nil(State.units.A, "the Spirit Master attack killed A")
        assert.are.same({ false }, seen)
        assert.are.equal(12, State.units.B.health, "no Cleave swing at B")
        assert.are.equal(1, EffectRegistry.has_skill("P", "Cleave"))
    end)
end)

-- ===========================================================================
describe("S143 LENT -- the master's PRINTED abilities ride the attack; 'this unit' is the Spirit", function()
    it("LENT1. a master holding Energy Drain 3: the attacking SPIRIT recovers 3, the master nothing", function()
        -- Thrice Murdered holding Spirit Master (fixture, see card_unit). Energy
        -- Drain: "Whenever this unit scores a hit that deals damage, it recovers
        -- 3 health." -- lent, the unit that scores the hit is the Spirit.
        card_unit("M", "player1", { 0, 1, 0 }, THRICE, 10, SM)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT, 6)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        die(15) -- 15 + 4 = 19: a hit for Thrice Murdered's 5
        decline_all()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 5, State.units.A.health)
        assert.are.equal(6 + 3, State.units.P.health, "the Spirit recovers")
        assert.are.equal(10, State.units.M.health, "the master does not")
        assert.is_false(EffectRegistry.has_skill("P", "Energy Drain"), "the loan ends with the attack")
    end)
end)

-- ===========================================================================
describe("S143 REACH -- the pair is validated with the master's abilities", function()
    -- Reach: "This unit's melee attacks can target enemies within 3 inches."
    local function far_target()
        -- A raider ~2.5" rim-to-rim from the Spirit at x = 3: Reach 3 reaches,
        -- the plain 1" does not.
        card_unit("A", "player2", { 7.0, 1, 0 }, RAIDER)
        assert.is_true(Movement.is_within_distance("P", "A", 3), "fixture: within 3 inches")
        assert.is_false(Movement.is_within_distance("P", "A", 1), "fixture: not within 1 inch")
    end

    it("REACH1. Epher's OWN Reach 3 does not reach for Griza: refused, and never painted", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, EPHER)
        far_target()
        activate("M")
        die(15)
        assert.is_true(Combat.validate_melee_attack("P", "A").valid, "fixture: Epher's own attack reaches")
        assert.is_false(APSkills.spirit_master_pair_check("M", "P", "A").valid)
        assert.is_false(APSkills.is_valid_target("M", "Spirit Master", "P"), "the proxy is not painted")
        assert.is_false(APSkills.is_valid_target("M", "Spirit Master", "A"), "the enemy is not painted")
        assert.are.same({}, APSkills.spirit_master_second_targets("M", "P", { { unit_id = "A" } }))
        assert.are.same({}, APSkills.spirit_master_second_targets("M", "A", { { unit_id = "P" } }), "enemy first")
        local res
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)
        assert.is_false(res and res.valid)
        assert.are.equal(12, State.units.A.health)
        -- the view put everything back
        assert.are.equal(3, EffectRegistry.has_skill("P", "Reach"))
        assert.is_true(Combat.validate_melee_attack("P", "A").valid)
        assert.is_nil(next(EffectRegistry._suspended))
    end)

    it("REACH2. a master holding Reach 3 lends it: the Revenant reaches 2.5 inches", function()
        card_unit("M", "player1", { 0, 1, 0 }, EPHER, nil, SM)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        far_target()
        activate("M")
        die(15) -- 15 + Epher's ACC 3 = 18: a hit for 5
        decline_all()
        assert.is_false(Combat.validate_melee_attack("P", "A").valid, "fixture: the Revenant alone does not reach")
        assert.is_true(APSkills.is_valid_target("M", "Spirit Master", "P"))
        assert.are.same({ { unit_id = "A" } }, APSkills.spirit_master_second_targets("M", "P", { { unit_id = "A" } }))
        assert.are.same({ { unit_id = "P" } }, APSkills.spirit_master_second_targets("M", "A", { { unit_id = "P" } }))
        local res
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.equal(12 - 5, State.units.A.health)
        assert.is_false(EffectRegistry.has_skill("P", "Reach"))
    end)
end)

-- ===========================================================================
describe("S143 STAYS -- what emanates onto other units stays with its bearer", function()
    it("STAY1. the master's Aura of Fear does not start emanating from the Spirit", function()
        -- Aura of Fear: enemies within 6" of its BEARER get -2 ACC. B stands
        -- beyond 6" of the master and within 6" of the Spirit.
        card_unit("M", "player1", { -4, 1, 0 }, VORENDAL, nil, SM)
        card_unit("P", "player1", { 1.5, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 3.1, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 6.5, 1, 0 }, RAIDER)
        assert.is_true(Movement.is_within("M", "P", 6), "fixture: the proxy is in range")
        assert.is_false(Movement.is_within("M", "B", 6), "fixture: B is beyond the master's aura")
        assert.is_true(Movement.is_within("P", "B", 6), "fixture: B is within 6 of the Spirit")
        activate("M")
        die(15)
        decline_all()
        local b_acc = Combat.effective_stat("B", "acc")
        local seen = spy_in_attack(function()
            return Combat.effective_stat("B", "acc")
        end)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.same({ b_acc }, seen)
    end)

    it("STAY2. the Spirit's own Inspire keeps reaching its allies during the attack", function()
        -- A Warfront Commander made a Spirit (the spirit_type flag Umberland
        -- Lantern sets). Inspire: "While other allies are within 6 inches,
        -- they get +1 ACC" -- C keeps its +1 while the Spirit attacks.
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, COMMANDER)
        State.units.P.spirit_type = true
        card_unit("C", "player1", { 3, 1, 3 }, RAIDER)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        die(15)
        decline_all()
        local c_acc = Combat.effective_stat("C", "acc")
        local inspire = EffectRegistry.has_skill("P", "Inspire")
        assert.is_truthy(inspire, "fixture: the Commander prints Inspire")
        assert.are.equal(2 + inspire, c_acc, "fixture: C has Inspire's bonus")
        local seen = spy_in_attack(function()
            return Combat.effective_stat("C", "acc")
        end)
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.same({ c_acc }, seen)
    end)
end)

-- ===========================================================================
describe("S143 OTHERS -- effects others put on the Spirit still apply (owner ruling 2026-11-16)", function()
    it("OTH1. Brutal Outburst's +3 ACC on the Spirit stacks on the master's ACC", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        Spells.arm_activation_effect("damage_and_buff", {
            target_id = "P",
            buff_stat = "acc",
            buff_value = 3,
            spell_name = "Brutal Outburst",
        })
        die(6) -- 6 + 4 = 10 < 12 (a graze for 3); + 3 = 13: a hit for 5
        decline_all()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 5, State.units.A.health)
    end)

    it("OTH2. an ally's Aura of Swarm on the Spirit adds its +1 POW", function()
        -- Aura of Swarm: "Other allies within 6 inches gain Swarm 1" (Swarm:
        -- "+1 POW on attacks against enemies engaged with another ally"). Irynia
        -- is engaged with A and within 6" of the Spirit, beyond 6" of Griza --
        -- so only the Spirit carries the granted Swarm. Pre-S143 the pow_mod
        -- forwarder REPLACED the Spirit's pow_mod and erased it.
        card_unit("M", "player1", { -2.5, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("I", "player1", { 6.2, 1, 0 }, IRYNIA)
        assert.is_true(Movement.is_within("M", "P", 6), "fixture: the proxy is in range")
        assert.is_false(Movement.is_within("M", "I", 6), "fixture: Griza is beyond the aura")
        assert.is_true(Movement.is_within("P", "I", 6), "fixture: the Spirit is within the aura")
        activate("M")
        die(15) -- a hit: Griza's 5 + Swarm 1
        decline_all()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 6, State.units.A.health)
    end)
end)

-- ===========================================================================
describe("S143 LOAN -- the swap restores exactly", function()
    local function board()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        -- a spell-granted ability between the printed and the item entries, so
        -- the Spirit's own entries are NOT the whole list: a restore that
        -- appended them would put it first
        EffectRegistry.grant_skill("P", {
            source_id = "s143_spell:Resistance",
            skill_name = "Resistance",
            level = 1,
            source_type = "granted",
        })
        equip("P", HORNED_HELMET)
        equip("M", HORNED_HELMET)
    end

    it("LOAN1. the order of the Spirit's entries is the pre-loan order", function()
        board()
        local order = deep_copy(EffectRegistry._by_unit.P)
        local restore = EffectRegistry.lend_spirit_master_abilities("M", "P")
        assert.is_false(EffectRegistry.has_skill("P", "Cleave"))
        assert.are.equal(1, EffectRegistry.has_skill("P", "Resistance"), "a spell's grant is not suspended")
        assert.are.equal(4, EffectRegistry.has_skill("P", "Knockback"), "the master's helmet is lent")
        restore()
        restore() -- idempotent
        assert.are.same(order, EffectRegistry._by_unit.P)
        assert.are.equal(1, EffectRegistry.has_skill("P", "Cleave"))
        assert.are.equal(4, EffectRegistry.has_skill("P", "Knockback"))
    end)

    it("LOAN2. an item that leaves the Spirit during the loan does not come back", function()
        board()
        local restore = EffectRegistry.lend_spirit_master_abilities("M", "P")
        assert.is_true(EffectRegistry.unequip_attachment("P", HORNED_HELMET, nil, { reason = "destroy" }) and true)
        restore()
        assert.is_false(EffectRegistry.has_skill("P", "Knockback"))
        assert.are.equal(1, EffectRegistry.has_skill("P", "Cleave"))
    end)

    it("LOAN3. the view used by the pair test leaves the registry exactly as it was", function()
        board()
        local effects = {}
        for sid, e in pairs(EffectRegistry._effects) do
            effects[sid] = e
        end
        local list = EffectRegistry._by_unit.P
        local inside = EffectRegistry.with_spirit_master_view("M", "P", function()
            return { cleave = EffectRegistry.has_skill("P", "Cleave"), kb = EffectRegistry.has_skill("P", "Knockback") }
        end)
        assert.are.same({ cleave = false, kb = 4 }, inside)
        assert.are.equal(list, EffectRegistry._by_unit.P, "the same list object")
        for sid, e in pairs(effects) do
            assert.are.equal(e, EffectRegistry._effects[sid], sid)
        end
        for sid, _ in pairs(EffectRegistry._effects) do
            assert.is_truthy(effects[sid], "nothing added: " .. sid)
        end
        assert.is_nil(next(EffectRegistry._suspended))
    end)

    it("LOAN4. a save mid-loan holds only the units' own abilities; a reload rebuilds them", function()
        board()
        local before = deep_copy(State.units.P.skills)
        local restore = EffectRegistry.lend_spirit_master_abilities("M", "P")
        assert.are.same(before, State.units.P.skills, "the loan never writes unit.skills")
        -- a fresh VM: module tables empty, then onLoad's rehydrate
        local data = deep_copy(State.units)
        EffectRegistry.reset()
        Events.restore(PRISTINE_EVENTS)
        State.units = data
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(1, EffectRegistry.has_skill("P", "Cleave"))
        assert.are.equal(1, EffectRegistry.has_skill("P", "Counterattack"))
        assert.are.equal(4, EffectRegistry.has_skill("P", "Knockback"), "its own helmet")
        assert.is_nil(next(EffectRegistry._suspended))
        restore() -- the abandoned loan's restore is harmless
        assert.are.equal(1, EffectRegistry.has_skill("P", "Cleave"))
    end)

    it("LOAN5. an in-VM re-run of rehydrate mid-loan: own abilities back, no stale mark, no duplicate", function()
        board()
        local restore = EffectRegistry.lend_spirit_master_abilities("M", "P")
        EffectRegistry.rehydrate_after_load()
        assert.is_nil(next(EffectRegistry._suspended), "the abandoned loan's marks are cleared")
        assert.are.equal(1, EffectRegistry.has_skill("P", "Cleave"))
        restore()
        local n = 0
        for _, sid in ipairs(EffectRegistry._by_unit.P) do
            local e = EffectRegistry._effects[sid]
            if e and e.skill_name == "Cleave" then
                n = n + 1
            end
        end
        assert.are.equal(1, n)
    end)

    it("LOAN6. has_skill's fallback does not read a suspended PRINTED record", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        -- a printed record whose effect is not in the registry (an older save
        -- shape): the fallback walks unit.skills
        EffectRegistry.deregister("P:Counterattack")
        EffectRegistry._suspended["P:Counterattack"] = true
        assert.is_false(EffectRegistry.has_skill("P", "Counterattack"))
        EffectRegistry._suspended["P:Counterattack"] = nil
        assert.are.equal(1, EffectRegistry.has_skill("P", "Counterattack"))
    end)

    -- S203 fix round (F4): the movement query memo and the view. The master M holds a Spotter (an `extra` record);
    -- the view lends it to the Spirit P, which stands within 6" of the enemy T, so inside the view C's charge on T
    -- sees through the screen S; outside it, nobody of C's side with Spotter is within 6" of T (M is far away).
    local function memo_board()
        card_unit("M", "player1", { -20, 1, 10 }, GRIZA, nil, { { name = "Spotter", level = 1 } })
        card_unit("P", "player1", { 7, 1, 4 }, REVENANT)
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        Engagement.update()
    end
    local function charge_inside()
        return EffectRegistry.with_spirit_master_view("M", "P", function()
            return Movement.validate_charge("C", "T").valid
        end)
    end

    it("LOAN7. an answer computed inside the view never survives it (control: the view does lend Spotter)", function()
        memo_board()
        assert.is_false(Movement.validate_charge("C", "T").valid, "control: no memo, outside: refused")
        assert.is_true(charge_inside(), "control: no memo, inside: the lent Spotter covers T")
        assert.is_true(Movement.query_memo_open())
        local ok, err = pcall(function()
            assert.is_true(charge_inside())
            assert.is_false(Movement.validate_charge("C", "T").valid, "the inside acceptance leaked out of the view")
        end)
        Movement.query_memo_close()
        assert(ok, err)
    end)

    it("LOAN8. an answer from before the view is never served inside it", function()
        memo_board()
        assert.is_true(Movement.query_memo_open())
        local ok, err = pcall(function()
            assert.is_false(Movement.validate_charge("C", "T").valid)
            assert.is_true(charge_inside(), "the outside refusal was served inside the view")
            assert.is_false(Movement.validate_charge("C", "T").valid)
        end)
        Movement.query_memo_close()
        assert(ok, err)
    end)

    it("LOAN9. the view does not flush the open memo: an answer from before it is still served after", function()
        memo_board()
        assert.is_true(Movement.query_memo_open())
        local ok, err = pcall(function()
            assert.is_false(Movement.validate_charge("C", "T").valid)
            local memo = Movement._query_memo
            local hits = memo.hits
            charge_inside()
            assert.are.equal(memo, Movement._query_memo, "the same memo is open after the view")
            assert.is_false(Movement.validate_charge("C", "T").valid)
            assert.are.equal(hits + 1, Movement._query_memo.hits, "served from the memo, not recomputed")
            assert.is_nil(Movement._query_memo.flushes, "never flushed")
        end)
        Movement.query_memo_close()
        assert(ok, err)
    end)
end)

-- ===========================================================================
-- S143 fix round. MAJOR 1: the window holds the target's DEFEAT, so damage that
-- is not the attack's own (a defeated target's Death Throes) lands inside it.
-- The Spirit's own protection and death abilities stay with it throughout; the
-- master's never reach it (EffectRegistry.spirit_master_stays).
local BOAR = "Cursehost Boar" -- Death Throes 3: 3 damage to all within 3" on its defeat; HP 6
local GREED = "Tragedy of Greed" -- a Spirit: Jinx; HP 8
local DEATHSINGER = "Masarin Deathsinger" -- Jinx
local FLESHRIPPER = "Fleshripper" -- Death Throes 4
local HERALD = "Herald of Salvation" -- Martyr's Blessing 5
local AEGIS = "Guardian's Aegis" -- relic: Resistance 1 (+ the nearby-allies aura)
local SCOURGE = "Expiatrine Scourge" -- attachment: Penance 2
local SCOUNDRELS_BLADE = "Scoundrel's Blade" -- attachment: Swarm 1, Accuracy 2

local function source_live(source_id)
    local list = Events._handlers_by_source[source_id]
    return list ~= nil and next(list) ~= nil
end

local function forwarders_off()
    for _, src in ipairs({ "acc", "pow_hit", "pow_graze", "pow_mod", "bonus_damage" }) do
        if source_live("spirit_master_" .. src .. ":M") then
            return false
        end
    end
    return true
end

local jinxes
local function log_jinx()
    jinxes = 0
    State._decision_auto_resolver = function(d)
        if d.type == "knockback_decision" then
            return 0
        end
        if d.type == "jinx_discard" then
            jinxes = jinxes + 1
            local h = State.players[d.player_key].hand
            return { card_name = h[1] }
        end
        return nil
    end
end

describe("S143 DEATH -- a defeated target's Death Throes meets the Spirit's OWN abilities", function()
    local function boar_board(master_card, master_extra, proxy_card, proxy_hp)
        card_unit("M", "player1", { 0, 1, 0 }, master_card, nil, master_extra)
        card_unit("P", "player1", { 3, 1, 0 }, proxy_card, proxy_hp)
        card_unit("A", "player2", { 4.6, 1, 0 }, BOAR, 1)
        assert.is_false(Movement.is_within("M", "A", 3), "fixture: the master is clear of the Death Throes")
        assert.is_true(Movement.is_within("P", "A", 3), "fixture: the Spirit is in it")
        State.players.player2.hand = { "Healing Light" }
        State.players.player1.hand = { "Healing Light" }
    end

    it("DTH1. Tragedy of Greed killed by the Boar's Death Throes fires its OWN Jinx", function()
        boar_board(GRIZA, nil, GREED, 2)
        activate("M")
        die(15)
        log_jinx()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.is_nil(State.units.A, "the attack killed the Boar")
        assert.is_nil(State.units.P, "its Death Throes killed the Spirit")
        assert.are.equal(1, jinxes, "the Spirit's own Jinx")
        assert.is_nil(next(EffectRegistry._suspended))
    end)

    it("DTH2. a master's Jinx does not fire when the Spirit dies in the window", function()
        boar_board(DEATHSINGER, SM, REVENANT, 2)
        activate("M")
        die(15)
        log_jinx()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.is_nil(State.units.P, "fixture: the Spirit died")
        assert.are.equal(0, jinxes)
    end)

    it("DTH3. a Fleshripper Spirit's OWN Death Throes fires when it dies in the window", function()
        boar_board(GRIZA, nil, FLESHRIPPER, 2)
        State.units.P.spirit_type = true
        assert.is_true(Movement.is_within("M", "P", 3), "fixture: the master is in the Spirit's Death Throes")
        activate("M")
        die(15)
        log_jinx()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.is_nil(State.units.P, "fixture: the Spirit died")
        assert.are.equal(14 - 4, State.units.M.health, "the Spirit's own Death Throes 4")
    end)

    local function blessing_board(master_card, master_extra, proxy_card)
        card_unit("M", "player1", { 0, 1, 3 }, master_card, nil, master_extra)
        card_unit("P", "player1", { 3, 1, 0 }, proxy_card, 2)
        card_unit("A", "player2", { 4.6, 1, 0 }, BOAR, 1)
        card_unit("C", "player1", { -0.5, 1, 0 }, RAIDER, 5)
        assert.is_true(Movement.is_within("M", "P", 6), "fixture: the proxy is in range")
        assert.is_true(Movement.is_within("P", "C", 3), "fixture: C is within 3 of the Spirit")
        assert.is_false(Movement.is_within("A", "C", 3), "fixture: C is clear of the Boar's Death Throes")
    end

    it("DTH4. a Herald Spirit's OWN Martyr's Blessing heals its ally when it dies in the window", function()
        blessing_board(GRIZA, nil, HERALD)
        State.units.P.spirit_type = true
        activate("M")
        die(15)
        log_jinx()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.is_nil(State.units.P, "fixture: the Spirit died")
        assert.are.equal(5 + 5, State.units.C.health)
    end)

    it("DTH5. a master's Martyr's Blessing does not fire from the Spirit", function()
        blessing_board(HERALD, SM, REVENANT)
        activate("M")
        die(15)
        log_jinx()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.is_nil(State.units.P, "fixture: the Spirit died")
        assert.are.equal(5, State.units.C.health)
    end)

    it("DTH6. the Spirit's OWN Guardian's Aegis Resistance takes 1 off the Death Throes", function()
        boar_board(GRIZA, nil, REVENANT)
        equip("P", AEGIS)
        activate("M")
        die(15)
        log_jinx()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 2, State.units.P.health)
    end)

    it("DTH7. the master's Guardian's Aegis Resistance does not protect the Spirit", function()
        boar_board(GRIZA, nil, REVENANT)
        equip("M", AEGIS)
        assert.is_false(Movement.is_within("M", "P", 1), "fixture: the Aegis aura (nearby) does not reach")
        activate("M")
        die(15)
        log_jinx()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 3, State.units.P.health)
    end)
end)

-- ===========================================================================
-- MAJOR 2 / MINOR 3: the master's figure folds BY NAME with what others put on
-- the Spirit (game_rules.md section 5: "If altered by 2+ abilities with the
-- same name, only the highest modifier applies").
describe("S143 NAME -- one ability name counts once across the master and the Spirit", function()
    it("NAME1. one Aura of Swarm reaching both Griza and the Spirit: +1 POW, not +2", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("I", "player1", { 6.2, 1, 0 }, IRYNIA)
        assert.is_true(Movement.is_within("M", "I", 6), "fixture: the aura reaches Griza")
        assert.is_true(Movement.is_within("P", "I", 6), "fixture: and the Spirit")
        activate("M")
        die(15)
        decline_all()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - (5 + 1), State.units.A.health)
    end)

    it("NAME2. the master's own Swarm beside the aura's Swarm on the Spirit: +1 POW", function()
        card_unit("M", "player1", { -2.5, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("I", "player1", { 6.2, 1, 0 }, IRYNIA)
        assert.is_false(Movement.is_within("M", "I", 6), "fixture: Griza is beyond the aura")
        equip("M", SCOUNDRELS_BLADE)
        activate("M")
        die(15)
        decline_all()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - (5 + 1), State.units.A.health)
    end)

    it("NAME3. one Warfront Commander Inspire reaching both: the Spirit's ACC is 4 + Inspire once", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("W", "player1", { 1.5, 1, 2.5 }, COMMANDER)
        local inspire = EffectRegistry.has_skill("W", "Inspire")
        assert.are.equal(4 + inspire, Combat.effective_stat("M", "acc"), "fixture: Inspire reaches Griza")
        assert.are.equal(2, inspire, "fixture: Inspire 2")
        activate("M")
        -- d5: ACC 6 reads 11 < DEF 12, a graze for 3; a double-counted ACC 8
        -- would read 13, a hit for 5. (The forwarders are off by
        -- on_attack_resolved, so the roll's outcome is the measurement.)
        die(5)
        decline_all()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 3, State.units.A.health)
    end)

    it("NAME4. one enemy Aura of Fear reaching both: the Spirit's ACC is 4 - 2", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        card_unit("V", "player2", { 1.5, 1, 4 }, VORENDAL)
        assert.are.equal(4 - 2, Combat.effective_stat("M", "acc"), "fixture: the aura reaches Griza")
        activate("M")
        -- d10: ACC 2 reads 12 >= DEF 12, a hit for 5; a double-counted ACC 0
        -- would read 10, a graze for 3.
        die(10)
        decline_all()
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 5, State.units.A.health)
    end)
end)

-- ===========================================================================
-- MINOR 4 / MINOR 5: every exit of the window closes the loan.
describe("S143 EXIT -- every way out of the window restores the Spirit", function()
    local function board()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, THRICE, 2)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
    end

    it("EXIT1. the die prompt refused", function()
        board()
        activate("M")
        State._on_pending_decision = function(d)
            if d.type == "die_roll" then
                error("render refused")
            end
        end
        local res
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)
        State._on_pending_decision = nil
        assert.is_false(res and res.valid)
        assert.are.equal(3, EffectRegistry.has_skill("P", "Energy Drain"))
        assert.is_nil(next(EffectRegistry._suspended))
        assert.is_true(forwarders_off())
    end)

    it("EXIT2. the Spirit's lent Penance kills it before the die", function()
        board()
        equip("M", SCOURGE)
        activate("M")
        State._decision_auto_resolver = function(d)
            if d.type == "penance" then
                return { card_name = "2" }
            end
            return nil
        end
        local res
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)
        assert.is_nil(State.units.P, "fixture: the Spirit paid 2 and died")
        assert.is_true(res and res.cancelled == true)
        assert.is_nil(next(EffectRegistry._suspended))
        assert.is_nil(next(EffectRegistry._open_loans))
        assert.is_true(forwarders_off())
    end)

    it("EXIT3. a Counterattack against the Spirit meets the Spirit's own abilities", function()
        -- FAQ p31: the retaliation is against "The spirit who performed the
        -- attack"; it is the defender's attack, after the Spirit Master attack.
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, THRICE)
        card_unit("A", "player2", { 4.6, 1, 0 }, REVENANT)
        equip("M", HORNED_HELMET)
        activate("M")
        die(15)
        decline_all()
        local seen = {}
        Events.on("on_retaliation_resolved", function()
            seen[#seen + 1] = {
                drain = EffectRegistry.has_skill("P", "Energy Drain"),
                kb = EffectRegistry.has_skill("P", "Knockback"),
            }
        end, { source_id = "s143_ret_spy", priority = 1 })
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.same({ { drain = 3, kb = false } }, seen)
    end)

    it("EXIT4. an error thrown inside the window closes the loan before it is re-raised", function()
        board()
        activate("M")
        die(15)
        decline_all()
        local real = Combat.resolve_attack
        Combat.resolve_attack = function()
            error("s143 seeded throw")
        end
        pcall(APSkills.use_skill, "M", "Spirit Master", { "P", "A" }, function() end)
        Combat.resolve_attack = real
        assert.are.equal(3, EffectRegistry.has_skill("P", "Energy Drain"))
        assert.is_nil(next(EffectRegistry._suspended))
        assert.is_nil(next(EffectRegistry._open_loans))
        assert.is_true(forwarders_off())
    end)

    it("EXIT5. a window stranded on an unanswered die prompt is closed at activation end", function()
        board()
        activate("M")
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type, "fixture: stranded")
        assert.is_false(EffectRegistry.has_skill("P", "Energy Drain"), "fixture: the loan is open")
        Events.fire("on_activation_end", { unit_id = "M" })
        assert.are.equal(3, EffectRegistry.has_skill("P", "Energy Drain"))
        assert.is_nil(next(EffectRegistry._suspended))
        assert.is_nil(next(EffectRegistry._open_loans))
        assert.is_true(forwarders_off())
    end)
end)

describe("S143 KEEP -- the Spirit's own non-attack stats and death skills stay through the window", function()
    it("KEEP1. a Reinforced Plate's Defense and a Mashr Spirit's Convoke Fallen are live in the window", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, "Mashr")
        State.units.P.spirit_type = true
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        equip("P", "Reinforced Plate")
        local def = Combat.effective_stat("P", "def")
        activate("M")
        die(15)
        decline_all()
        local seen = spy_in_attack(function()
            return {
                def = Combat.effective_stat("P", "def"),
                convoke = EffectRegistry.has_skill("P", "Convoke Fallen"),
            }
        end)
        local res
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.same({ { def = def, convoke = 1 } }, seen)
    end)
end)

describe("S143 KEEP -- the Spirit's own Persist and Spell Immunity stay through the window", function()
    it("KEEP2. a Dead-at-Arms Spirit wearing a Spelleater Mask keeps both in the window", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, "Dead-at-Arms")
        State.units.P.spirit_type = true
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        equip("P", "Spelleater Mask")
        activate("M")
        die(15)
        decline_all()
        local seen = spy_in_attack(function()
            return {
                persist = EffectRegistry.has_skill("P", "Persist"),
                immune = EffectRegistry.has_skill("P", "Spell Immunity"),
            }
        end)
        local res
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.same({ { persist = 1, immune = 1 } }, seen)
    end)
end)
