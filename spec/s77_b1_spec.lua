-- S77 builder B1 (D-3 batch 3): Sentinel, Unleash, Command Beast, and the
-- REACTIVE charge primitive both charges share (Phases.reactive_charge).
--
--   Sentinel 1 (Gilded Sentries): "Whenever an enemy resolves an attack, you may
--     exhaust this unit. If you do, it performs a charge against that enemy if able."
--   Unleash 1 (Discordant Voice): "Whenever an ally activates nearby this unit, you
--     may exhaust this unit. If you do, it may perform a charge if able."
--   Command Beast 1 (Irynia and Aratan): "Whenever this unit activates, a basic or
--     elite Beast ally you own within 6 inches may perform a move."
--
-- Delegated rulings (S77, session owner under the autonomous mandate):
--   RC-a one reactive-charge primitive, reusing the real charge's validation,
--        landing checks, free hits, move + on_move_resolved drain and a real
--        melee attack (Penance, on_attack_outcome / on_attack_resolved ordered,
--        Counterattack). No AP, no activation for the charger.
--   RC-b the destination: the drag charge has no prompt form, so the engine
--        computes it -- base contact on the charge line, else the melee-reach stop
--        (Movement.charge_landing_point).
--   RC-c offered only when valid at offer time; once accepted the exhaust stands
--        even if the charge has become invalid (one line).
--   RC-d the bearer: on the table, not exhausted, not the active unit; accepting
--        exhausts it.
--   SE-a Sentinel on on_attack_outcome, enemy attacker, retaliation ~= true,
--        queued (G35).  UN-a Unleash: an ally the bearer's owner owns starts its
--        activation within 1".  CB-a Command Beast: one Beast (basic / elite)
--        within 6" performs a granted move.  BOT: never asked.  RELOAD: class B.
--
-- Every carrier is its REAL CARD_DB row. The three declarations are deleted in
-- registry.lua; nothing here lifts them.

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

local SENTRIES = "Gilded Sentries" -- elite, Sentinel 1, Reach 2; acc 3 def 14 hp 14 pow 5/2 spd 5
local VOICE = "Discordant Voice" -- basic, Unleash 1, Dire 1; acc 1 def 10 hp 8 pow 3/1 spd 6
local IRYNIA = "Irynia and Aratan" -- unique, Command Beast 1, Aura of Swarm 1, Dash 1
local RAIDER = "Boneclaw Raider" -- acc 2 def 12 hp 12 pow 4/2 spd 6, Dash, Nimble
local REVENANT = "Armored Revenant" -- Cleave, Counterattack; def 12 hp 12
local TAROK = "Tarok Beast" -- basic Beast, spd 10
local BEHEMOTH = "Behemoth Khuyakine" -- elite Beast, spd 4
local RAPTOR = "Bloodfeast Raptor" -- UNIQUE Beast (not commandable)
local SCOURGE = "Expiatrine Scourge" -- Penance 2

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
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

local saved_print
local lines

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    State.set_bot_driving(false)
    _G.printToAll = saved_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Phases._reactive_chargers = {}
    Flow._record = nil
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

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function x_of(uid)
    local p = State.units[uid].position
    return p[1] or p.x
end

local function z_of(uid)
    local p = State.units[uid].position
    return p[3] or p.z
end

local function rim(a, b)
    local pa, pb = State.units[a].position, State.units[b].position
    local dx = (pa[1] or pa.x) - (pb[1] or pb.x)
    local dz = (pa[3] or pa.z) - (pb[3] or pb.z)
    return math.sqrt(dx * dx + dz * dz) - Movement.base_radius_of(a) - Movement.base_radius_of(b)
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

local function line_with(needle)
    for _, l in ipairs(lines) do
        if l:find(needle, 1, true) then
            return l
        end
    end
    return nil
end

---Answer every prompt from a table keyed by decision type (a function value is
---called with the entry); `die_roll` defaults to 15, anything else to {}.
---Records every type raised, in order, and every entry by type.
local log
local function auto(answers)
    answers = answers or {}
    log = { seen = {}, by_type = {} }
    State._decision_auto_resolver = function(entry)
        table.insert(log.seen, entry.type)
        log.by_type[entry.type] = log.by_type[entry.type] or {}
        table.insert(log.by_type[entry.type], entry)
        local a = answers[entry.type]
        if type(a) == "function" then
            return a(entry)
        end
        if a ~= nil then
            return a
        end
        if entry.type == "die_roll" then
            return 15
        end
        return {}
    end
end

local function activate_sync(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

---The production seat door: Phases._action_activate (the async arm).
local function activate_door(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Engagement.update()
    Phases._action_activate(u.owner, uid)
end

local function attack(a, t, kind)
    local res
    local calls = 0
    Actions.perform_attack(a, t, kind or "melee", function(r)
        res = r
        calls = calls + 1
    end)
    return res, calls
end

-- =========================================================================
-- Sentinel board: Red "ra" (Boneclaw, the ACTIVE unit) attacks Blue "bt"
-- (Boneclaw) in melee at (2, 0). Blue's Gilded Sentries "gs" stands 8" up the
-- z axis from ra: rim 6.5" <= 2xSPD 10", line of sight straight down x = 0
-- (bt is 2" off the line, rim 1.25" from it). Nothing else on the table.
-- =========================================================================
local function sentinel_board(opts)
    opts = opts or {}
    card_unit("ra", "player1", { 0, 1, 0 }, opts.attacker or RAIDER, opts.attacker_health)
    card_unit("bt", "player2", { 2, 1, 0 }, RAIDER)
    card_unit("gs", "player2", opts.gs_pos or { 0, 1, 8 }, SENTRIES, opts.gs_health)
    Engagement.update()
    activate_sync("ra")
end

describe("S77 B1 -- the registry and the census", function()
    it("R1. the three skills are implemented (out of UNIMPLEMENTED_SKILLS, read as implemented)", function()
        for _, sn in ipairs({ "Sentinel", "Unleash", "Command Beast" }) do
            assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS[sn], sn)
            assert.is_true(EffectRegistry.is_skill_implemented(sn), sn)
        end
    end)

    it("R2. every new decision type is Flow class B", function()
        assert.are.equal("B", Flow.CLASS.sentinel)
        assert.are.equal("B", Flow.CLASS.unleash)
        assert.are.equal("B", Flow.CLASS.command_beast)
    end)

    it("R3. fixture facts: the carriers and Beasts are what the rulings assume", function()
        assert.are.equal("elite", CARD_DB[SENTRIES].rank)
        assert.are.equal("basic", CARD_DB[TAROK].rank)
        assert.are.equal("elite", CARD_DB[BEHEMOTH].rank)
        assert.are.equal("unique", CARD_DB[RAPTOR].rank)
        assert.is_true(EffectRegistry.card_has_subtype(TAROK, "Beast"))
        assert.is_true(EffectRegistry.card_has_subtype(RAPTOR, "Beast"))
        assert.is_false(EffectRegistry.card_has_subtype(RAIDER, "Beast"))
    end)
end)

-- =========================================================================
describe("S77 B1 -- Movement.charge_landing_point (RC-b)", function()
    it("M1. base contact on the charge line, inside 2xSPD, and the landing predicate accepts it", function()
        card_unit("gs", "player2", { 0, 1, 8 }, SENTRIES)
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        local dest = Movement.charge_landing_point("gs", "ra")
        assert.is_table(dest)
        assert.are.equal(0, dest[1])
        -- centre 8, radii 0.75 + 0.75, gap 0.01 -> 1.51 from ra's centre
        assert.is_true(math.abs(dest[3] - 1.51) < 1e-6, tostring(dest[3]))
        assert.is_true(Movement.validate_charge_destination("gs", "ra", dest).valid)
    end)

    it("M2. a bystander on the charge chord: no landing (the reach stop shares the chord)", function()
        card_unit("gs", "player2", { 0, 1, 8 }, SENTRIES)
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("by", "player1", { 0, 1, 4 }, RAIDER) -- in the way
        local dest, why = Movement.charge_landing_point("gs", "ra")
        assert.is_nil(dest)
        assert.is_string(why)
    end)

    it("M3. a bystander right next to the contact point: the melee-reach stop is chosen instead", function()
        card_unit("gs", "player2", { 0, 1, 8 }, SENTRIES)
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        -- by's base (r 0.75) at (1.1, 1.5): it clips the swept capsule's last
        -- half inch (contact at z 1.51) but not the reach stop at z 2.5.
        card_unit("by", "player1", { 1.2, 1, 1.4 }, RAIDER)
        local dest = Movement.charge_landing_point("gs", "ra")
        assert.is_table(dest)
        -- S128 amendment (RB p22 step 4 "to become in reach of performing a
        -- melee attack"): the reach stop is the charger's own reach -- Gilded
        -- Sentries' Reach 2 -- so z 0.75 + 0.75 + 2 = 3.5, not 2.5.
        assert.is_true(math.abs(dest[3] - 3.5) < 1e-6, tostring(dest[3]))
    end)

    it("M4. beyond 2xSPD: no landing", function()
        -- S128 amendment (RB p22 charge: 2xSPD + melee reach)
        card_unit("gs", "player2", { 0, 1, 15 }, SENTRIES) -- rim 13.5 > 10 + Reach 2
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        assert.is_nil((Movement.charge_landing_point("gs", "ra")))
    end)
end)

-- =========================================================================
describe("S77 B1 -- Sentinel (SE-a)", function()
    it("S1. an enemy's attack raises `sentinel` at the bearer owner's seat, naming the attacker", function()
        sentinel_board()
        auto({ sentinel = { charge = false } })
        local _, calls = attack("ra", "bt")
        assert.are.equal(1, calls, "the attacker's terminal ran once")
        assert.are.equal(1, count_of(log.seen, "sentinel"))
        local e = log.by_type.sentinel[1]
        assert.are.equal("player2", e.player_key)
        assert.are.equal("gs", e.context.unit_id)
        assert.are.equal("ra", e.context.target_id)
    end)

    it("S2. Charge: the bearer exhausts, lands in base contact with the attacker and hits it", function()
        sentinel_board()
        auto({ sentinel = { charge = true } })
        local _, calls = attack("ra", "bt")
        assert.are.equal(1, calls)
        assert.is_true(State.units.gs.exhausted == true, "the exhaust is paid")
        assert.are.equal(0, x_of("gs"))
        assert.is_true(math.abs(rim("gs", "ra") - Movement.CHARGE_CONTACT_GAP) < 1e-6, tostring(rim("gs", "ra")))
        -- 15 + acc 3 = 18 >= def 12: a hit for 5.
        assert.are.equal(12 - 5, State.units.ra.health)
        -- Two attack dice: ra's on bt, gs's charge.
        assert.are.equal(2, count_of(log.seen, "die_roll"))
        assert.is_truthy(line_with("Sentinel: Gilded Sentries charges Boneclaw Raider"))
        assert.is_nil(next(Phases._reactive_chargers), "the charging mark is cleared")
        -- No AP and no activation for the charger: ra is still the active unit.
        assert.are.equal("ra", State.current_activation.unit_id)
    end)

    it("S3. Decline: no exhaust, no move, no second die", function()
        sentinel_board()
        auto({ sentinel = { charge = false } })
        attack("ra", "bt")
        assert.is_falsy(State.units.gs.exhausted)
        assert.are.equal(8, z_of("gs"))
        assert.are.equal(1, count_of(log.seen, "die_roll"))
    end)

    it("S4. an exhausted bearer is not offered", function()
        sentinel_board()
        State.units.gs.exhausted = true
        auto()
        attack("ra", "bt")
        assert.are.equal(0, count_of(log.seen, "sentinel"))
        -- ...and the FIRE-time gate itself queues nothing (the run-time
        -- re-check would also drop it, so measure the queue directly).
        local q = { attacker_id = "ra", target_id = "bt", attack_type = "melee", continuations = {} }
        Events.fire("on_attack_outcome", q)
        assert.are.equal(0, #q.continuations)
    end)

    it("S5. an ALLY's attack is not offered (the bearer's current owner decides)", function()
        sentinel_board()
        State.units.gs.owner = "player1" -- an Entrapped Sentries now acts for Red
        auto()
        attack("ra", "bt")
        assert.are.equal(0, count_of(log.seen, "sentinel"))
        local q = { attacker_id = "ra", target_id = "bt", attack_type = "melee", continuations = {} }
        Events.fire("on_attack_outcome", q)
        assert.are.equal(0, #q.continuations, "the fire-time gate queues nothing")
    end)

    it("S6. out of 2xSPD: not offered (if able)", function()
        -- S128 amendment (RB p22 charge: 2xSPD + melee reach)
        sentinel_board({ gs_pos = { 0, 1, 15 } })
        auto()
        attack("ra", "bt")
        assert.are.equal(0, count_of(log.seen, "sentinel"))
    end)

    it("S7. a retaliation is not offered (SA-b); the same payload without the flag queues", function()
        sentinel_board()
        local p =
            { attacker_id = "ra", target_id = "bt", attack_type = "melee", retaliation = true, continuations = {} }
        Events.fire("on_attack_outcome", p)
        assert.are.equal(0, #p.continuations)
        local q =
            { attacker_id = "ra", target_id = "bt", attack_type = "melee", retaliation = false, continuations = {} }
        Events.fire("on_attack_outcome", q)
        assert.are.equal(1, #q.continuations)
    end)

    it("S8. a plain outcome fire (no continuations) raises and queues nothing", function()
        sentinel_board()
        auto()
        Combat.fire_attack_outcome("ra", "bt", "melee", { result_type = "hit" }, false)
        assert.are.equal(0, #log.seen)
        assert.is_nil(State.pending_decision)
    end)

    it("S9 (FLIPPED S92). a bot seat is asked; its decline leaves the bearer ready", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        sentinel_board()
        State.bot_players = { player2 = true }
        auto()
        attack("ra", "bt")
        -- catches: the sentinel bot gate back
        assert.are.equal(1, count_of(log.seen, "sentinel"))
        assert.is_falsy(State.units.gs.exhausted)
    end)

    it("S9u (undriven). a bot seat is never asked and declines", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        sentinel_board()
        State.bot_players = { player2 = true }
        auto()
        attack("ra", "bt")
        assert.are.equal(0, count_of(log.seen, "sentinel"))
        assert.is_falsy(State.units.gs.exhausted)
    end)

    it("S10. RC-c: accepted, but the charge is invalid when it resolves -- the exhaust stands, one line", function()
        sentinel_board()
        auto({
            sentinel = function()
                State.units.ra.position = { 0, 1, -12 } -- now 18.5" rim away
                return { charge = true }
            end,
        })
        attack("ra", "bt")
        assert.is_true(State.units.gs.exhausted == true)
        assert.are.equal(8, z_of("gs"), "no move")
        assert.are.equal(1, count_of(log.seen, "die_roll"), "no charge attack")
        assert.is_truthy(line_with("the exhaust stands"))
    end)

    it("S11. the charge kills the attacker: the attack terminal still runs once and the activation ends", function()
        sentinel_board({ attacker_health = 3 })
        auto({ sentinel = { charge = true } })
        local _, calls = attack("ra", "bt")
        assert.are.equal(1, calls)
        assert.is_nil(State.units.ra)
        assert.is_nil(State.current_activation)
    end)

    it("S12. RC-a: the charge's attack is a real attack -- Penance is offered to the charger", function()
        sentinel_board()
        local ok = EffectRegistry.equip_attachment("gs", SCOURGE)
        assert.is_truthy(ok)
        auto({ sentinel = { charge = true }, penance = { card_name = "2" } })
        attack("ra", "bt")
        assert.are.equal(1, count_of(log.seen, "penance"))
        assert.are.equal("player2", log.by_type.penance[1].player_key)
        assert.are.equal(14 - 2, State.units.gs.health, "the bearer suffered 2")
        assert.are.equal(12 - 7, State.units.ra.health, "5 + 2 extra")
    end)

    it("S13. RC-a: a Counterattack answers the charge's attack", function()
        sentinel_board({ attacker = REVENANT })
        auto({ sentinel = { charge = true } })
        attack("ra", "bt")
        -- ra's swing, gs's charge, ra's Counterattack.
        assert.are.equal(3, count_of(log.seen, "die_roll"))
        assert.is_true(State.units.gs.health < 14, "the Counterattack landed on the charger")
    end)

    it("S14. RC-a: an enemy engaged with the charger gets its free hit before the move", function()
        sentinel_board()
        -- Red "en" engaged with gs (rim 0.5): the charge provokes it.
        card_unit("en", "player1", { -2, 1, 8 }, RAIDER)
        Engagement.update()
        auto({ sentinel = { charge = true } })
        attack("ra", "bt")
        assert.are.equal(1, count_of(log.seen, "retaliation_offer"), "the free hit is offered (G16)")
        -- ra's swing, en's free hit, gs's charge.
        assert.are.equal(3, count_of(log.seen, "die_roll"))
        assert.is_true(State.units.gs.health < 14)
        assert.is_true(math.abs(rim("gs", "ra") - Movement.CHARGE_CONTACT_GAP) < 1e-6, "the charge went on")
    end)

    it("S15. Brutal Charge reads a reactive charge as 'performing a charge' (+2 POW)", function()
        sentinel_board()
        EffectRegistry._register_brutal_charge("player2")
        local charging_at_roll = nil
        auto({
            sentinel = { charge = true },
            die_roll = function(e)
                if e.context and e.context.attacker_card == SENTRIES then
                    charging_at_roll = Phases.is_charging("gs")
                end
                return 15
            end,
        })
        attack("ra", "bt")
        assert.is_true(charging_at_roll)
        assert.is_false(Phases.is_charging("gs"), "cleared after the charge")
        assert.are.equal(12 - 7, State.units.ra.health, "5 + Brutal Charge's 2")
    end)

    it("S16. owned priority 3 on on_attack_outcome, described 'Sentinel' (a G35 ordered trigger)", function()
        sentinel_board()
        local found = nil
        for _, h in ipairs(Events._sorted_handlers("on_attack_outcome")) do
            if h.description == "Sentinel" then
                found = h
            end
        end
        assert.is_table(found)
        assert.are.equal("player2", found.owner)
        assert.are.equal(3, found.priority)
    end)

    it("S18. a NESTED reactive charge that yields keeps the outer emitter's stashed continuation", function()
        sentinel_board()
        -- An outer emitter (the mover an Overwatch shot answered) has its own
        -- continuation stashed in the one slot when the Sentinel charges.
        local outer_ran = 0
        local outer = function()
            outer_ran = outer_ran + 1
        end
        Phases._move_continuation = outer
        -- The charge's own move raises a resumes_flow prompt (an Overwatch
        -- holder reacting to the CHARGER), which resumes through the slot.
        local raised = false
        Events.on("on_move_resolved", function(p)
            if p.unit_id ~= "gs" or raised then
                return
            end
            raised = true
            State.set_pending_decision({
                type = "overwatch",
                player_key = "player1",
                resumes_flow = true,
                context = {},
                callback = function()
                    Phases._resume_after_move("player1")
                end,
            })
        end, { source_id = "s77:fake_overwatch", priority = 5 })
        Combat._die_override = 15
        Combat._die_override_persist = true
        local done = nil
        State.units.gs.exhausted = true
        Phases.reactive_charge("gs", "ra", function(r)
            done = r
        end, { label = "Sentinel" })
        assert.is_true(raised)
        assert.is_nil(done, "the charge yielded to the prompt")
        State.resolve_decision({})
        assert.is_table(done)
        assert.is_true(done.valid)
        assert.are.equal(12 - 5, State.units.ra.health, "the charge attack ran after the prompt")
        assert.are.equal(outer, Phases._move_continuation, "the outer stash is back in the slot")
        assert.are.equal(0, outer_ran, "and was not run by the nested charge")
        Events.off("s77:fake_overwatch")
    end)

    it("S17. the active unit is never the charger (RC-d)", function()
        sentinel_board()
        assert.is_true(Phases.reactive_charge_ready("gs"))
        State.current_activation.unit_id = "gs"
        assert.is_false(Phases.reactive_charge_ready("gs"))
    end)
end)

-- =========================================================================
-- Unleash board: Red's Discordant Voice "dv" at the origin; Red ally "al"
-- (Boneclaw) 2.4" east -- rim 0.9", nearby. Blue "en" (Boneclaw) 8" south:
-- rim 6.5" <= 2xSPD 12", line of sight down x = 0.
-- =========================================================================
local function unleash_board(opts)
    opts = opts or {}
    card_unit("dv", "player1", { 0, 1, 0 }, VOICE)
    card_unit("al", "player1", opts.al_pos or { 2.4, 1, 0 }, RAIDER)
    card_unit("en", "player2", opts.en_pos or { 0, 1, -8 }, RAIDER)
    Engagement.update()
end

local function entry_names()
    local out = {}
    for _, e in ipairs((State.pending_decision.context or {}).entries or {}) do
        table.insert(out, e.name)
    end
    return out
end

describe("S77 B1 -- Unleash (UN-a)", function()
    it("U1. an ally activating within 1\" raises `unleash` at the bearer's seat, before the menu", function()
        unleash_board()
        activate_door("al")
        assert.are.equal("unleash", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.same({ "en" }, entry_names())
        assert.are.equal("al", State.current_activation.unit_id)
    end)

    it("U2. a pick: the bearer exhausts and charges that enemy; the ally's menu follows", function()
        unleash_board()
        activate_door("al")
        -- The die by override: an auto-resolver would also answer the menu.
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ card_name = "en" })
        assert.is_true(State.units.dv.exhausted == true)
        assert.is_true(math.abs(rim("dv", "en") - Movement.CHARGE_CONTACT_GAP) < 1e-6)
        -- 15 + acc 1 = 16 >= def 12: a hit for 3.
        assert.are.equal(12 - 3, State.units.en.health)
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal("al", State.current_activation.unit_id)
        assert.are.equal(2, State.current_activation.ap, "the ally's AP is untouched")
    end)

    it("U3. Decline: no exhaust, no move, the menu", function()
        unleash_board()
        activate_door("al")
        State.resolve_decision("decline")
        assert.is_falsy(State.units.dv.exhausted)
        assert.are.equal(0, z_of("dv"))
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("U4. a pick not on offer declines (junk, another unit)", function()
        unleash_board()
        activate_door("al")
        State.resolve_decision({ card_name = "al" })
        assert.is_falsy(State.units.dv.exhausted)
        assert.are.equal("action_choose_action", pending_type())
    end)

    it('U5. the ally 1.5" away (rim) is not nearby: no offer', function()
        unleash_board({ al_pos = { 3, 1, 0 } })
        activate_door("al")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("U6. the bearer's OWN activation is not 'an ally activates'", function()
        unleash_board()
        activate_door("dv")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("U7. an enemy activating nearby: no offer", function()
        unleash_board()
        State.units.al.owner = "player2"
        auto()
        activate_door("al")
        -- Measured on the raises: dv's Dire also answers an enemy activating
        -- nearby, so the pending slot alone would not tell.
        assert.are.equal(0, count_of(log.seen, "unleash"))
    end)

    it("U8. an exhausted bearer is not offered", function()
        unleash_board()
        State.units.dv.exhausted = true
        activate_door("al")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("U9. no enemy in charge range: not offered (if able)", function()
        -- S128 amendment (RB p22 charge: 2xSPD + melee reach)
        unleash_board({ en_pos = { 0, 1, -15.5 } }) -- rim 14.2 > 12 + 1
        activate_door("al")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("U10 (FLIPPED S92). a bot seat is asked; its decline leaves the bearer ready", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        unleash_board()
        State.bot_players = { player1 = true }
        local seen = {}
        State._decision_auto_resolver = function(e)
            table.insert(seen, e.type)
            return {}
        end
        activate_door("al")
        -- catches: the unleash bot gate back
        assert.are.equal(1, count_of(seen, "unleash"))
        assert.is_falsy(State.units.dv.exhausted)
    end)

    it("U10u (undriven). a bot seat is never asked", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        unleash_board()
        State.bot_players = { player1 = true }
        local seen = {}
        State._decision_auto_resolver = function(e)
            table.insert(seen, e.type)
            return {}
        end
        activate_door("al")
        assert.are.equal(0, count_of(seen, "unleash"))
        assert.is_falsy(State.units.dv.exhausted)
    end)

    it("U11. two chargeable enemies are both offered, sorted by id", function()
        unleash_board()
        card_unit("e0", "player2", { -6, 1, -6 }, RAIDER)
        Engagement.update()
        activate_door("al")
        assert.are.same({ "e0", "en" }, entry_names())
    end)

    it("U12. owned priority 3 on on_activation_start, described 'Unleash'", function()
        unleash_board()
        local found = nil
        for _, h in ipairs(Events._sorted_handlers("on_activation_start")) do
            if h.description == "Unleash" then
                found = h
            end
        end
        assert.is_table(found)
        assert.are.equal("player1", found.owner)
        assert.are.equal(3, found.priority)
    end)
end)

-- =========================================================================
-- Command Beast board: Red's Irynia "ia" at the origin; Red Tarok Beast "tb"
-- 5" east (rim 3.5"). Blue far away.
-- =========================================================================
local function beast_board()
    card_unit("ia", "player1", { 0, 1, 0 }, IRYNIA)
    card_unit("tb", "player1", { 5, 1, 0 }, TAROK)
    card_unit("en", "player2", { -12, 1, -12 }, RAIDER)
    Engagement.update()
end

describe("S77 B1 -- Command Beast (CB-a)", function()
    it("C1. the bearer's activation raises `command_beast` at its seat, naming the Beast", function()
        beast_board()
        activate_door("ia")
        assert.are.equal("command_beast", pending_type())
        assert.are.equal("player1", State.pending_decision.player_key)
        assert.are.same({ "tb" }, entry_names())
    end)

    it("C2. a pick hands the Beast the EXISTING granted move; it moves, is not exhausted; the menu follows", function()
        beast_board()
        activate_door("ia")
        State.resolve_decision({ card_name = "tb" })
        assert.are.equal("action_granted_move", pending_type())
        assert.are.equal("tb", State.pending_decision.context.unit_id)
        State.resolve_decision({ destination = { 5, 1, 6 } })
        assert.are.equal(6, z_of("tb"))
        assert.is_falsy(State.units.tb.exhausted)
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal("ia", State.current_activation.unit_id)
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("C3. Decline: nobody moves, the menu", function()
        beast_board()
        activate_door("ia")
        State.resolve_decision("decline")
        assert.are.equal(0, z_of("tb"))
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("C4. rank and subtype: unique and non-Beast excluded, elite and exhausted included", function()
        beast_board()
        card_unit("bh", "player1", { 0, 1, 5 }, BEHEMOTH)
        card_unit("rp", "player1", { 0, 1, -4 }, RAPTOR)
        card_unit("rd", "player1", { -4, 1, 0 }, RAIDER)
        State.units.tb.exhausted = true
        Engagement.update()
        activate_door("ia")
        assert.are.same({ "bh", "tb" }, entry_names())
    end)

    it('C5. outside 6" (rim): no offer', function()
        beast_board()
        State.units.tb.position = { 8, 1, 0 } -- rim 6.5
        activate_door("ia")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("C6. another unit activating does not trigger it", function()
        beast_board()
        activate_door("tb")
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("C7. an enemy Beast is not 'an ally you own'", function()
        beast_board()
        State.units.tb.owner = "player2"
        activate_door("ia")
        assert.are_not.equal("command_beast", pending_type())
    end)

    it("C8 (FLIPPED S92). a bot seat is asked", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        beast_board()
        State.bot_players = { player1 = true }
        local seen = {}
        State._decision_auto_resolver = function(e)
            table.insert(seen, e.type)
            return {}
        end
        activate_door("ia")
        -- catches: the command_beast bot gate back
        assert.are.equal(1, count_of(seen, "command_beast"))
    end)

    it("C8u (undriven). a bot seat is never asked", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        beast_board()
        State.bot_players = { player1 = true }
        local seen = {}
        State._decision_auto_resolver = function(e)
            table.insert(seen, e.type)
            return {}
        end
        activate_door("ia")
        assert.are.equal(0, count_of(seen, "command_beast"))
    end)

    it("C9. the grant is stamped as a door grant (a reload abandons it, flow.lua)", function()
        beast_board()
        activate_door("ia")
        State.resolve_decision({ card_name = "tb" })
        local ga = State.current_activation.granted_actions[#State.current_activation.granted_actions]
        assert.are.equal("tb", ga.unit_id)
        assert.are.equal("move", ga.action)
        assert.are.equal("command_beast", ga.door)
    end)
end)

-- =========================================================================
describe("S77 B1 -- the drag charge still works through the shared core", function()
    it("K1. an active unit's drag charge lands, spends 2 AP and attacks", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("bt", "player2", { 0, 1, -8 }, RAIDER)
        Engagement.update()
        activate_sync("ra")
        auto()
        Phases._action_charge_execute("ra", "bt", { 0, 1, -6.4 })
        assert.are.equal(-6.4, z_of("ra"))
        assert.are.equal(12 - 4, State.units.bt.health)
        assert.are.equal(0, State.current_activation.ap)
        assert.is_false(State.current_activation.is_charging)
    end)

    it("K2. a refused landing prints the historical 'Invalid charge:' line and spends nothing", function()
        card_unit("ra", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("bt", "player2", { 0, 1, -8 }, RAIDER)
        Engagement.update()
        activate_sync("ra")
        auto()
        Phases._action_charge_execute("ra", "bt", { 0, 1, -3 }) -- out of melee reach
        assert.is_truthy(line_with("Invalid charge: the landing is out of melee reach"))
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(0, z_of("ra"))
    end)
end)

-- =========================================================================
describe("S77 B1 -- reload (class B)", function()
    -- The s74 N10 JSON stand-in: rejects nothing JSON can carry, deep-copies.
    local store
    local function deep(v)
        if type(v) ~= "table" then
            return v
        end
        local out = {}
        for k, x in pairs(v) do
            out[k] = deep(x)
        end
        return out
    end

    before_each(function()
        store = {}
        local n = 0
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S77JSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            local v = store[s]
            if v == nil then
                return nil
            end
            return deep(v)
        end
    end)

    local function round_trip()
        local saved = onSave()
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        Legacies._last_wail_active = false
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        State._on_pending_decision = nil
        return saved
    end

    it("L1. a reload AT the Unleash offer: nothing exhausted, the menu re-derived, one notice", function()
        unleash_board()
        activate_door("al")
        assert.are.equal("unleash", pending_type())
        round_trip()
        assert.is_falsy(State.units.dv.exhausted)
        assert.are.equal("action_choose_action", pending_type())
        assert.is_truthy(line_with("Reloaded: Red's Unleash charge offer was abandoned."))
    end)

    it("L2. a reload AT the Command Beast offer: nobody moved, the menu re-derived, one notice", function()
        beast_board()
        activate_door("ia")
        assert.are.equal("command_beast", pending_type())
        round_trip()
        assert.are.equal(5, x_of("tb"))
        assert.are.equal("action_choose_action", pending_type())
        assert.is_truthy(line_with("Reloaded: Red's Command Beast offer was abandoned."))
    end)
end)

-- =========================================================================
describe("S77 B1 -- the HUD prompts", function()
    local texts, actives, saved_set

    before_each(function()
        texts, actives = {}, {}
        saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            elseif attr == "active" then
                actives[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
    end)

    local function no_seat_name(t)
        assert.is_nil(t:find("Red", 1, true), "the badge names the seat, never the sentence: " .. t)
        assert.is_nil(t:find("Blue", 1, true), t)
        assert.is_nil(t:find("player", 1, true), t)
    end

    it("H1. sentinel renders Charge / Decline and the two buttons resolve the field", function()
        local d = {
            type = "sentinel",
            player_key = "player2",
            context = { unit_id = "gs", card_name = SENTRIES, target_id = "ra", target_card = RAIDER },
        }
        assert.is_true(UI_Decision.show(d))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("SENTINEL", 1, true), t)
        assert.is_truthy(t:find(RAIDER, 1, true), t)
        no_seat_name(t)
        assert.are.equal("Charge", texts.enginePromptBtn1)
        assert.are.equal("Decline", texts.enginePromptBtn2)
        local got = {}
        State.set_pending_decision({
            type = "sentinel",
            player_key = "player2",
            context = d.context,
            callback = function(c)
                table.insert(got, c)
            end,
        })
        onDecisionBtn1({ color = "Blue" })
        assert.are.same({ charge = true }, got[1])
        State.set_pending_decision({
            type = "sentinel",
            player_key = "player2",
            context = d.context,
            callback = function(c)
                table.insert(got, c)
            end,
        })
        onDecisionBtn2({ color = "Blue" })
        assert.are.same({ charge = false }, got[2])
    end)

    it("H2. the real Unleash raise renders a target pick; a slot click charges", function()
        unleash_board()
        activate_door("al")
        local d = State.pending_decision
        assert.is_true(UI_Decision.show(d))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("UNLEASH", 1, true), t)
        no_seat_name(t)
        assert.are.equal("Decline", texts.enginePromptBtn1)
        assert.is_truthy((texts.engineSwiftReactionBtn1 or ""):find(RAIDER, 1, true))
        auto()
        onSwiftReactionBtn1Click({ color = "Red" })
        assert.is_true(State.units.dv.exhausted == true)
    end)

    it("H3. the real Command Beast raise renders a Beast pick; Decline on btn1", function()
        beast_board()
        activate_door("ia")
        local d = State.pending_decision
        assert.is_true(UI_Decision.show(d))
        local t = texts.enginePromptText or ""
        assert.is_truthy(t:find("COMMAND BEAST", 1, true), t)
        no_seat_name(t)
        assert.are.equal("Decline", texts.enginePromptBtn1)
        assert.are.equal("false", actives.enginePromptBtn2, "one button only")
        assert.is_truthy((texts.engineSwiftReactionBtn1 or ""):find(TAROK, 1, true))
        onSwiftReactionBtn1Click({ color = "Red" })
        assert.are.equal("action_granted_move", pending_type())
    end)

    it("H4. each renders from an empty context (the in-TTS render sweep)", function()
        for _, ty in ipairs({ "sentinel", "unleash", "command_beast" }) do
            assert.is_true(UI_Decision.show({ type = ty, player_key = "player1", context = {} }), ty)
        end
    end)
end)
