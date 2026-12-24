-- S78 (D-3 batch 4, builder P1): six Reinforcement Pack channels leave the
-- S34 `effect = "unimplemented"` stubs -- Liastrum Decimation, Twisted Charity,
-- Horrific Archery, Raptor's Lift, Ymirian Rage, Crackling Trap
-- (lua/effects/pack_spells_a.lua; the X-cost seam in effects/spells.lua).
--
-- Delegated rulings LD-a/b, TC-a, HA-a, RP-a, YR-a, CK-a (the module header; renamed from KT-a in S78 F1).
-- Every fixture unit is built from its REAL CARD_DB row.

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
require("effects.pack_spells_a")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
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

local LD = "Liastrum Decimation"
local TC = "Twisted Charity"
local HA = "Horrific Archery"
local RL = "Raptor's Lift"
local YR = "Ymirian Rage"
local CT = "Crackling Trap"

local RAIDER = "Boneclaw Raider" -- elite, 12 HP, RNG 0, SPD 6
local VOICE = "Discordant Voice" -- basic, 8 HP, prints NO range
local ACCUM = "Liastrum Accumulator" -- basic, 8 HP, Spell Focus 1 + Catalyst 2
local KAR = "Kar-Mamok" -- seeker, 14 HP, Mystic Reverberation
local RAPTOR = "Bloodfeast Raptor" -- unique, prints Flying
local AEGIS = "Guardian's Aegis" -- relic
local REAPER = "Reaper's Edge" -- relic
local EVERKEEP = "Everkeep Reliquary" -- relic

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
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    local unit = State.units[uid]
    State.activation_order = {
        last_player = (unit.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Actions.begin_activation(uid)
end

local function give(pk, card_name, echo)
    table.insert(State.players[pk].hand, card_name)
    State.players[pk].echo = echo
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function option_values()
    local out = {}
    for _, o in ipairs((State.pending_decision.context or {}).options or {}) do
        table.insert(out, type(o) == "table" and o.value or o)
    end
    return out
end

local function valid_ids()
    local out = {}
    for _, t in ipairs((State.pending_decision.context or {}).valid_targets or {}) do
        table.insert(out, t.unit_id)
    end
    table.sort(out)
    return out
end

local function has_value(list, v)
    for _, x in ipairs(list or {}) do
        if x == v then
            return true
        end
    end
    return false
end

local lines
local real = {}

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    lines = {}
    real.print = _G.printToAll
    real.draw = Bridge.draw_relic_to_unit
    real.ret = Bridge.return_relic_to_deck
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = real.print
    Bridge.draw_relic_to_unit = real.draw
    Bridge.return_relic_to_deck = real.ret
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

---Red's caster "c" (a Raider) at the origin, active; Blue's "e" (a Raider) 10" away.
local function duel(echo)
    card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("e", "player2", { 10, 1, 0 }, RAIDER)
    Engagement.update()
    activate("c")
    State.players.player1.echo = echo or 10
end

-- =========================================================================
describe("S78 P1 -- the six defs leave the S34 stubs", function()
    it("D1. none is unimplemented, and each has a resolver", function()
        for _, name in ipairs({ LD, TC, HA, RL, YR, CT }) do
            local def = Spells.DEFINITIONS[name]
            assert.is_table(def, name)
            assert.are_not.equal("unimplemented", def.effect, name)
            assert.is_function(Spells._resolvers[def.effect], name)
            assert.are.equal("channel", def.spell_type, name)
        end
    end)

    it("D2. the printed costs (LD's def number is the X-cost sentinel 0)", function()
        assert.are.equal(0, Spells.DEFINITIONS[LD].echo_cost)
        assert.are.equal("X", CARD_DB[LD].echo_cost, "fixture drift")
        for name, cost in pairs({ [TC] = 3, [HA] = 2, [RL] = 1, [YR] = 3, [CT] = 4 }) do
            assert.are.equal(cost, Spells.DEFINITIONS[name].echo_cost, name)
            assert.are.equal(cost, CARD_DB[name].echo_cost, name .. " fixture drift")
        end
    end)

    -- AMENDED S288 (December 2026 FAQ p49, MYSTIC REVERBERATION + CRACKLING TRAP: "... can I deal damage to another
    -- unit within 6"? A: No."): CT is "refused" (was "aoe"); its unit answers stay victims (K8).
    it("D3. MR classes: TC / HA / RL swap, CT refused with victim slots; the two uniques have none", function()
        assert.are.equal("swap", MysticReverberation.CLASS[TC])
        assert.are.equal("swap", MysticReverberation.CLASS[HA])
        assert.are.equal("swap", MysticReverberation.CLASS[RL])
        assert.are.equal("refused", MysticReverberation.CLASS[CT])
        assert.is_true(MysticReverberation.VICTIM_SLOTS[CT])
        assert.is_nil(MysticReverberation.CLASS[LD])
        assert.is_nil(MysticReverberation.CLASS[YR])
        assert.are.equal("unique", CARD_DB[LD].rank)
        assert.are.equal("unique", CARD_DB[YR].rank)
    end)

    it("D4. the multi-slot filings: LD / YR anchors, CT a flat victim tail", function()
        assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.liastrum_decimation)
        assert.is_true(Spells.ANCHOR_TARGET_EFFECTS.ymirian_rage)
        assert.is_nil(Spells.ANCHOR_TARGET_EFFECTS.crackling_trap)
    end)
end)

-- =========================================================================
describe("S78 P1 -- Liastrum Decimation (LD-a / LD-b)", function()
    it("L1. the price is the chosen X; no X prices at the minimum, 1", function()
        duel(10)
        assert.are.equal(4, Spells.get_echo_cost("player1", LD, 4))
        assert.are.equal(1, Spells.get_echo_cost("player1", LD))
        assert.are.equal(1, Spells.get_echo_cost("player1", LD, 0))
        assert.are.equal(1, Spells.get_echo_cost("player1", LD, 2.5))
        assert.are.equal(1, Spells.get_echo_cost("player1", LD, "6"))
    end)

    it("L2. damage boundary: X = 5 deals 5, X = 6 deals 8 (LD-b)", function()
        assert.are.equal(5, PackSpellsA.ld_damage(5))
        assert.are.equal(8, PackSpellsA.ld_damage(6))
        assert.are.equal(1, PackSpellsA.ld_damage(1))
        assert.are.equal(12, PackSpellsA.ld_damage(10))
    end)

    it("L3. X = 5 through the real door: 5 echo, 5 damage", function()
        duel(10)
        give("player1", LD, 10)
        local res = Spells.play_spell("player1", LD, { "e", 5 })
        assert.is_true(res.valid)
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(7, State.units.e.health)
        assert.is_true(has_value(State.players.player1.discard, LD))
    end)

    it("L4. X = 6 through the real door: 6 echo, 8 damage", function()
        duel(10)
        give("player1", LD, 10)
        Spells.play_spell("player1", LD, { "e", 6 })
        assert.are.equal(4, State.players.player1.echo)
        assert.are.equal(4, State.units.e.health)
    end)

    it("L5. a modifier lowers the PRICE, never the damage (Spell Focus: X = 6 costs 5, deals 8)", function()
        duel(10)
        State.current_activation.spell_focus_active = true
        assert.are.equal(5, Spells.get_echo_cost("player1", LD, 6))
        give("player1", LD, 10)
        Spells.play_spell("player1", LD, { "e", 6 })
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(4, State.units.e.health)
    end)

    it("L6. a cast naming no legal X is refused BEFORE payment", function()
        duel(10)
        give("player1", LD, 10)
        for _, bad in ipairs({ {}, { "e" }, { "e", 0 }, { "e", 2.5 }, { "e", "6" }, { "e", -3 } }) do
            local res = Spells.play_spell("player1", LD, bad)
            assert.is_false(res.valid)
            assert.matches("X must be", res.reason)
            assert.are.equal(10, State.players.player1.echo)
            assert.are.equal(12, State.units.e.health)
            assert.is_true(has_value(State.players.player1.hand, LD))
        end
    end)

    it("L7. X above what the seat holds is refused as insufficient echo", function()
        duel(4)
        give("player1", LD, 4)
        local res = Spells.play_spell("player1", LD, { "e", 5 })
        assert.is_false(res.valid)
        assert.are.equal("insufficient echo", res.reason)
        assert.are.equal(4, State.players.player1.echo)
    end)

    it("L8. the X range offers exactly what is affordable: echo 4 -> 1..4, echo 0 -> uncastable", function()
        duel(4)
        assert.are.equal(4, PackSpellsA.ld_max_x("player1"))
        State.players.player1.echo = 0
        assert.are.equal(0, PackSpellsA.ld_max_x("player1"))
        give("player1", LD, 0)
        assert.are.equal("insufficient echo", Spells.can_play_spell("player1", LD).reason)
    end)

    it("L9. Spell Focus widens the range by 1 (echo 4 -> X up to 5)", function()
        duel(4)
        State.current_activation.spell_focus_active = true
        assert.are.equal(5, PackSpellsA.ld_max_x("player1"))
    end)

    it("L10. a free-cast flag is lowered for the range read and restored", function()
        duel(3)
        State.current_activation._free_next_spell = "player1"
        assert.are.equal(3, PackSpellsA.ld_max_x("player1"))
        assert.are.equal("player1", State.current_activation._free_next_spell)
    end)

    it("L11. Catalyst: echo 4 + one Catalyst bearer -> X up to 6; the cast pays 4 and deals 8", function()
        card_unit("c", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("cat", "player1", { 3, 1, 0 }, ACCUM)
        card_unit("e", "player2", { 20, 1, 0 }, RAIDER)
        Engagement.update()
        activate("c")
        give("player1", LD, 4)
        assert.are.equal(6, PackSpellsA.ld_max_x("player1"))
        local got = nil
        Spells.play_spell("player1", LD, { "e", 6 }, function(r)
            got = r
        end)
        assert.are.equal("catalyst", pending_type())
        State.resolve_decision({ exhaust = true })
        assert.is_true(got and got.valid)
        assert.are.equal(0, State.players.player1.echo)
        assert.are.equal(4, State.units.e.health)
        assert.is_true(State.units.cat.exhausted)
    end)

    it("L12. from the seat: enemy picker, then the X picker 1..echo, then damage", function()
        duel(4)
        give("player1", LD, 4)
        Phases._action_spell("player1", LD, {})
        assert.are.equal("action_select_spell_target", pending_type())
        assert.are.same({ "e" }, valid_ids(), "enemies only")
        State.resolve_decision({ targets = { "e" } })
        assert.are.equal("action_select_spell_slot_number", pending_type())
        assert.are.same({ 1, 2, 3, 4 }, option_values())
        State.resolve_decision({ card_name = 3 })
        assert.are.equal(1, State.players.player1.echo)
        assert.are.equal(9, State.units.e.health)
    end)

    it("L13. the picker never offers an ally (enemies only)", function()
        duel(10)
        card_unit("a", "player1", { 2, 1, 0 }, RAIDER)
        give("player1", LD, 10)
        Phases._action_spell("player1", LD, {})
        assert.is_false(has_value(valid_ids(), "a"))
        assert.is_false(has_value(valid_ids(), "c"))
    end)
end)

-- =========================================================================
describe("S78 P1 -- Twisted Charity (TC-a)", function()
    local plate

    local function charity_board(target_health)
        duel(10)
        card_unit("t", "player2", { 4, 1, 0 }, RAIDER, target_health)
        plate = {}
        HudCompat.set_activated = function(obj, flag)
            table.insert(plate, { obj = obj ~= nil, flag = flag })
        end
    end

    it("T1. recovered 5 -> healed to HP and exhausted, with the HUD mark", function()
        charity_board(7)
        give("player1", TC, 10)
        Spells.play_spell("player1", TC, { "t" })
        assert.are.equal(12, State.units.t.health)
        assert.is_true(State.units.t.exhausted)
        assert.are.same({ { obj = true, flag = true } }, plate, "the HUD Activated mark, once")
        assert.are.equal(7, State.players.player1.echo)
    end)

    it("T2. recovered 4 -> healed to HP, NOT exhausted", function()
        charity_board(8)
        give("player1", TC, 10)
        Spells.play_spell("player1", TC, { "t" })
        assert.are.equal(12, State.units.t.health)
        assert.is_false(State.units.t.exhausted == true)
        assert.are.same({}, plate)
    end)

    it("T3. a heal blocked to 0 recovers nothing and does not exhaust", function()
        charity_board(2)
        Events.on("on_heal_amount", function(p)
            p.amount = 0
        end, { source_id = "test_block_heal", priority = 5 })
        give("player1", TC, 10)
        Spells.play_spell("player1", TC, { "t" })
        assert.are.equal(2, State.units.t.health)
        assert.is_false(State.units.t.exhausted == true)
    end)

    it("T4. exhaust reads what was ACTUALLY recovered: a heal cut to 4 does not exhaust", function()
        charity_board(2)
        Events.on("on_heal_amount", function(p)
            p.amount = math.min(p.amount, 4)
        end, { source_id = "test_cap_heal", priority = 5 })
        give("player1", TC, 10)
        Spells.play_spell("player1", TC, { "t" })
        assert.are.equal(6, State.units.t.health)
        assert.is_false(State.units.t.exhausted == true)
    end)

    it("T5. the picker: any side, refreshed only, never a Seeker", function()
        charity_board(5)
        card_unit("x", "player2", { 6, 1, 0 }, RAIDER, 3)
        State.units.x.exhausted = true
        card_unit("k", "player1", { -4, 1, 0 }, KAR, 3)
        card_unit("a", "player1", { -6, 1, 0 }, RAIDER, 3)
        give("player1", TC, 10)
        Phases._action_spell("player1", TC, {})
        assert.are.equal("action_select_spell_target", pending_type())
        -- "c" is the active unit: exhausted at activation start, not refreshed.
        assert.are.same({ "a", "e", "t" }, valid_ids())
    end)

    it("T6. a scripted exhausted or Seeker target gets nothing", function()
        charity_board(5)
        State.units.t.exhausted = true
        give("player1", TC, 10)
        Spells.play_spell("player1", TC, { "t" })
        assert.are.equal(5, State.units.t.health)
        card_unit("k", "player1", { -4, 1, 0 }, KAR, 3)
        give("player1", TC, 10)
        State.current_activation.channel_played = false
        Spells.play_spell("player1", TC, { "k" })
        assert.are.equal(3, State.units.k.health)
    end)

    it("T7. a unit at full health recovers nothing and stays refreshed", function()
        charity_board(nil)
        give("player1", TC, 10)
        Spells.play_spell("player1", TC, { "t" })
        assert.are.equal(12, State.units.t.health)
        assert.is_false(State.units.t.exhausted == true)
    end)
end)

-- =========================================================================
describe("S78 P1 -- Horrific Archery (HA-a)", function()
    it("H1. 2 damage and +6 RNG until the activation ends", function()
        duel(10)
        give("player1", HA, 10)
        Spells.play_spell("player1", HA, { "e" })
        assert.are.equal(10, State.units.e.health)
        assert.are.equal(6, Combat.effective_stat("e", "rng"))
        Actions.end_activation()
        assert.are.equal(0, Combat.effective_stat("e", "rng"))
    end)

    it("H2. a unit that prints no range gains nothing usable", function()
        duel(10)
        card_unit("v", "player2", { 4, 1, 0 }, VOICE)
        give("player1", HA, 10)
        Spells.play_spell("player1", HA, { "v" })
        assert.are.equal(6, State.units.v.health)
        assert.are.equal(0, Combat.effective_stat("v", "rng"))
        assert.is_false(Combat.has_ranged_stats("v"))
    end)

    it("H3. a lethal hit arms no buff", function()
        duel(10)
        State.units.e.health = 2
        give("player1", HA, 10)
        Spells.play_spell("player1", HA, { "e" })
        assert.is_nil(State.units.e)
        assert.are.same({}, State.activation_spell_effects)
    end)

    it("H4. the record survives a reload (it is the damage_and_buff kind)", function()
        duel(10)
        give("player1", HA, 10)
        Spells.play_spell("player1", HA, { "e" })
        Events.off(State.activation_spell_effects[1].sid)
        assert.are.equal(0, Combat.effective_stat("e", "rng"))
        Spells.rehydrate_activation_effects()
        assert.are.equal(6, Combat.effective_stat("e", "rng"))
    end)
end)

-- =========================================================================
describe("S78 P1 -- Raptor's Lift (RP-a)", function()
    it("R1. an owned ally gets +3 SPD and Flying until the activation ends", function()
        duel(10)
        card_unit("a", "player1", { -4, 1, 0 }, RAIDER)
        give("player1", RL, 10)
        Spells.play_spell("player1", RL, { "a" })
        assert.are.equal(9, Combat.effective_stat("a", "spd"))
        assert.is_true(Movement.is_flying("a"))
        assert.are.equal(9, State.players.player1.echo)
        Actions.end_activation()
        assert.are.equal(6, Combat.effective_stat("a", "spd"))
        assert.is_false(Movement.is_flying("a"))
    end)

    it("R2. the active unit itself is a legal ally", function()
        duel(10)
        give("player1", RL, 10)
        Phases._action_spell("player1", RL, {})
        assert.are.equal("action_select_spell_target", pending_type())
        assert.are.same({ "c" }, valid_ids(), "owned allies only: never the enemy")
        State.resolve_decision({ targets = { "c" } })
        assert.is_true(Movement.is_flying("c"))
        assert.are.equal(9, Combat.effective_stat("c", "spd"))
    end)

    it("R3. a scripted enemy gets nothing", function()
        duel(10)
        give("player1", RL, 10)
        Spells.play_spell("player1", RL, { "e" })
        assert.is_false(Movement.is_flying("e"))
        assert.are.equal(6, Combat.effective_stat("e", "spd"))
    end)

    it("R4. a unit that prints Flying keeps it after the spell's ends", function()
        duel(10)
        card_unit("r", "player1", { -4, 1, 0 }, RAPTOR)
        give("player1", RL, 10)
        Spells.play_spell("player1", RL, { "r" })
        Actions.end_activation()
        assert.is_true(Movement.is_flying("r"))
        assert.are.equal(10, Combat.effective_stat("r", "spd"))
    end)

    it("R5. an activation that ends without on_activation_end still revokes Flying", function()
        duel(10)
        card_unit("a", "player1", { -4, 1, 0 }, RAIDER)
        give("player1", RL, 10)
        Spells.play_spell("player1", RL, { "a" })
        Spells.abandon_activation_effects()
        assert.is_false(Movement.is_flying("a"))
    end)

    it("R6. a reload with no live activation drops the grant (the abandon hook)", function()
        duel(10)
        card_unit("a", "player1", { -4, 1, 0 }, RAIDER)
        give("player1", RL, 10)
        Spells.play_spell("player1", RL, { "a" })
        State.current_activation = nil
        Spells.rehydrate_activation_effects()
        assert.is_false(Movement.is_flying("a"))
    end)

    it("R7. a reload mid-activation keeps the copy, and it still ends with the activation", function()
        duel(10)
        card_unit("a", "player1", { -4, 1, 0 }, RAIDER)
        give("player1", RL, 10)
        Spells.play_spell("player1", RL, { "a" })
        for _, rec in ipairs(State.activation_spell_effects) do
            Events.off(rec.sid)
        end
        Spells.rehydrate_activation_effects()
        assert.is_true(Movement.is_flying("a"))
        assert.are.equal(9, Combat.effective_stat("a", "spd"))
        Actions.end_activation()
        assert.is_false(Movement.is_flying("a"))
    end)
end)

-- =========================================================================
describe("S78 P1 -- Ymirian Rage (YR-a)", function()
    local draws, returns

    local function rage_board(relics, deck)
        duel(10)
        card_unit("t", "player2", { 4, 1, 0 }, RAIDER)
        for _, r in ipairs(relics or {}) do
            assert(EffectRegistry.equip_attachment("t", r, "g_" .. r, { reason = "transfer" }), "fixture: " .. r)
        end
        State.units.t.relic_card_guid = relics and relics[1] and ("g_" .. relics[1]) or nil
        State.relic_deck = deck or { REAPER, EVERKEEP }
        draws, returns = {}, {}
        Bridge.draw_relic_to_unit = function(uid)
            table.insert(draws, uid)
        end
        Bridge.return_relic_to_deck = function(guid)
            table.insert(returns, guid)
        end
        State.players.player1.mastery = 3
        State.players.player2.mastery = 4
    end

    local function husk_count()
        local n = 0
        for _ in pairs(State.husks) do
            n = n + 1
        end
        return n
    end

    it("Y1. no relic: 5 damage, the relic question is never asked", function()
        rage_board({})
        give("player1", YR, 10)
        Phases._action_spell("player1", YR, {})
        State.resolve_decision({ targets = { "t" } })
        assert.are_not.equal("action_select_spell_slot_mode", pending_type(), "no relic prompt")
        assert.are.equal(7, State.units.t.health)
        assert.is_true(has_value(State.players.player1.discard, YR), "the cast completed")
        assert.are.same({ REAPER, EVERKEEP }, State.relic_deck)
        assert.are.same({}, draws)
    end)

    it("Y2. one relic, returned: it goes to the BOTTOM, the unit equips the TOP; no mastery, no husk", function()
        rage_board({ AEGIS })
        give("player1", YR, 10)
        Phases._action_spell("player1", YR, {})
        State.resolve_decision({ targets = { "t" } })
        assert.are.equal("action_select_spell_slot_mode", pending_type())
        assert.are.same({ AEGIS, "" }, option_values())
        State.resolve_decision({ card_name = AEGIS })
        -- 5 spell damage through the normal path: the Aegis's Resistance 1 is
        -- still equipped when it lands (the relic leaves AFTER the damage).
        assert.are.equal(8, State.units.t.health)
        assert.are.same({ REAPER }, State.units.t.attachments)
        assert.are.same({ EVERKEEP, AEGIS }, State.relic_deck)
        assert.are.equal(3, State.players.player1.mastery)
        assert.are.equal(4, State.players.player2.mastery)
        assert.are.equal(0, husk_count())
        assert.are.same({ "t" }, draws, "the top card goes under the unit")
        assert.are.same({ "g_" .. AEGIS }, returns, "the old card goes to the deck")
        assert.is_false(EffectRegistry.has_skill("t", "Shield Wall") and true or false)
    end)

    it("Y3. one relic, kept: nothing moves", function()
        rage_board({ AEGIS })
        give("player1", YR, 10)
        Spells.play_spell("player1", YR, { "t", "" })
        assert.are.same({ AEGIS }, State.units.t.attachments)
        assert.are.same({ REAPER, EVERKEEP }, State.relic_deck)
        assert.are.same({}, draws)
        assert.are.same({}, returns)
    end)

    it("Y4. a lethal hit: no swap (the relic follows the defeat rules)", function()
        rage_board({ AEGIS })
        State.units.t.health = 4 -- 5 less the Aegis's Resistance 1 is lethal
        give("player1", YR, 10)
        Spells.play_spell("player1", YR, { "t", AEGIS })
        assert.is_nil(State.units.t)
        assert.are.same({}, draws)
        assert.are.equal(REAPER, State.relic_deck[1], "the top card was never drawn")
    end)

    it("Y5. an empty relic deck: the unit claims its own relic back and the card never moves", function()
        rage_board({ AEGIS }, {})
        give("player1", YR, 10)
        Spells.play_spell("player1", YR, { "t", AEGIS })
        assert.are.same({ AEGIS }, State.units.t.attachments)
        assert.are.same({}, State.relic_deck)
        assert.are.same({}, draws)
        assert.are.same({}, returns)
        assert.are.equal("g_" .. AEGIS, State.units.t.relic_card_guid)
    end)

    it("Y6. a scripted relic it does not hold changes nothing", function()
        rage_board({ AEGIS })
        give("player1", YR, 10)
        Spells.play_spell("player1", YR, { "t", REAPER })
        assert.are.same({ AEGIS }, State.units.t.attachments)
        assert.are.same({ REAPER, EVERKEEP }, State.relic_deck)
    end)

    it("Y7. 'any of' is at most one: a unit cannot hold a second relic", function()
        rage_board({ AEGIS })
        assert.is_false((EffectRegistry.equip_attachment("t", REAPER, nil, { reason = "transfer" })))
        assert.are.equal(1, #PackSpellsA.equipped_relics("t"))
    end)

    it("Y8. any unit is a target, the caster's own included", function()
        rage_board({})
        give("player1", YR, 10)
        Phases._action_spell("player1", YR, {})
        assert.are.same({ "c", "e", "t" }, valid_ids())
    end)
end)

-- =========================================================================
describe("S78 P1 -- Crackling Trap (CK-a)", function()
    -- Rim to rim: husk base 0.4", unit base 0.75" -> rim 3.0" at a centre
    -- distance of 4.15".
    local function trap_board()
        duel(10)
        State.add_test_husk({ husk_id = "husk_1", position = { 20, 1, 0 } })
        State.add_test_husk({ husk_id = "husk_2", position = { -20, 1, -20 } })
        card_unit("in3", "player2", { 24.15, 1, 0 }, RAIDER) -- rim exactly 3.0"
        card_unit("out", "player2", { 20, 1, 4.25 }, RAIDER) -- rim 3.1"
        card_unit("ally", "player1", { 17, 1, 0 }, RAIDER, 4) -- rim 1.85", 4 HP
        card_unit("foe", "player2", { 20, 1, -2 }, VOICE)
        Engagement.update()
    end

    it("K1. the 3-inch boundary: 3.0 in, 3.1 out", function()
        trap_board()
        assert.is_true(PackSpellsA.ct_in_range("in3", "husk_1"))
        assert.is_false(PackSpellsA.ct_in_range("out", "husk_1"))
        assert.are.same({ "ally", "foe", "in3" }, PackSpellsA.ct_victims("husk_1"))
        assert.are.same({}, PackSpellsA.ct_victims("husk_2"))
    end)

    it("K2. from the seat: a husk, then any of the units in range, friend or foe", function()
        trap_board()
        give("player1", CT, 10)
        Phases._action_spell("player1", CT, {})
        assert.are.equal("action_select_spell_slot_mode", pending_type())
        assert.are.same({ "husk_1", "husk_2" }, option_values())
        State.resolve_decision({ card_name = "husk_1" })
        assert.are.equal("action_select_spell_target", pending_type())
        assert.are.same({ "ally", "foe", "in3" }, valid_ids())
        assert.are.equal(3, State.pending_decision.context.max_targets)
        State.resolve_decision({ targets = { "in3", "foe" } })
        assert.are.equal(8, State.units.in3.health)
        assert.are.equal(4, State.units.foe.health)
        assert.are.equal(4, State.units.ally.health, "not chosen: untouched")
        assert.are.equal(12, State.units.out.health)
        assert.are.equal(6, State.players.player1.echo)
    end)

    it("K3. a lethal 4 defeats the unit through the normal path", function()
        trap_board()
        give("player1", CT, 10)
        Spells.play_spell("player1", CT, { "husk_1", "ally", "in3" })
        assert.is_nil(State.units.ally)
        assert.are.equal(8, State.units.in3.health)
    end)

    it("K4. a scripted victim out of range, a duplicate or a junk husk deals nothing extra", function()
        trap_board()
        give("player1", CT, 10)
        Spells.play_spell("player1", CT, { "husk_1", "out", "in3", "in3" })
        assert.are.equal(12, State.units.out.health)
        assert.are.equal(8, State.units.in3.health)
        give("player1", CT, 10)
        State.current_activation.channel_played = false
        Spells.play_spell("player1", CT, { "husk_9", "foe" })
        assert.are.equal(8, State.units.foe.health)
    end)

    it("K5. a husk nobody stands near still casts (the unit slot is optional)", function()
        trap_board()
        give("player1", CT, 10)
        Phases._action_spell("player1", CT, {})
        State.resolve_decision({ card_name = "husk_2" })
        assert.are_not.equal("action_select_spell_target", pending_type(), "nobody to pick")
        assert.are.equal(6, State.players.player1.echo)
        assert.is_true(has_value(State.players.player1.discard, CT))
    end)

    it("K6. damage lands in unit-id order, whatever the click order", function()
        trap_board()
        local order = {}
        Events.on("on_damage_dealt", function(p)
            table.insert(order, p.target_id)
        end, { source_id = "test_order", priority = 5 })
        give("player1", CT, 10)
        Spells.play_spell("player1", CT, { "husk_1", "in3", "foe" })
        assert.are.same({ "foe", "in3" }, order)
    end)

    it("K7. no husk on the table: the walk refuses before anything is spent", function()
        duel(10)
        give("player1", CT, 10)
        Phases._action_spell("player1", CT, {})
        assert.are.equal(10, State.players.player1.echo)
        assert.is_true(has_value(State.players.player1.hand, CT))
    end)

    it("K8. MR: a Kar-Mamok struck by the trap is a VICTIM, never a slot", function()
        local role, n = MysticReverberation.bearer_role({
            card_name = CT,
            dispatched_targets = { "husk_1", "x", "k" },
            affected = { k = { requested_damage = 4 } },
        }, "k")
        assert.are.equal("victim", role)
        assert.are.equal(4, n)
        -- the control: a swap spell with the same record is a slot
        role = MysticReverberation.bearer_role({
            card_name = HA,
            dispatched_targets = { "k" },
            affected = { k = { requested_damage = 2 } },
        }, "k")
        assert.are.equal("slot", role)
    end)
end)
