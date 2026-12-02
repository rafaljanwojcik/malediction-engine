-- S75 builder P2: FIVE printed skills that had zero engine code (they sat in
-- EffectRegistry.UNIMPLEMENTED_SKILLS).
--
--   Clean Strike 1 (Myrkosian Magnifier): "Whenever this unit scores a
--     critical graze, it becomes a graze instead."
--   Reap 2 (Oskarite Blade): "Whenever this unit defeats an enemy, you score 2
--     extra mastery."
--   Triumphant 1 (Champion of Drav): "Whenever this unit defeats an enemy, it
--     recovers health equal to the number of other units within 6 inches."
--   Mockery 2 (Masarin Deathsinger): "Whenever an enemy within 6 inches
--     resolves a graze, its owner loses 2 echo. If it's a critical graze, you
--     also draw a card."
--   Repelled 4 (Athan, Prime Decimator): "Whenever this unit resolves a ranged
--     attack, push it 4 inches away from the defender."
--
-- Delegated rulings (S75, owner mandate -- the recommended reading, recorded):
--   CS-a  Clean Strike converts at CLASSIFICATION (Combat.resolve_attack), on
--         every attack the bearer makes -- its own, a retaliation / free hit,
--         a skill attack -- and in a preview (same numbers). The result is a
--         NORMAL graze: POW and its modifiers apply (game_rules section 6.3's
--         "no POW modifiers" is a natural-1 rule, and the natural 1 is gone).
--         A graze is never upgraded to a hit even when 1 + ACC >= DEF.
--   CS-b  Distract's "that hit becomes a critical graze" is a defender
--         reaction in the DAMAGE pipeline after the bearer scored; Clean
--         Strike does not undo it.
--   RP-a  Reap and Triumphant read the engine's killer attribution
--         (process_defeat's killer_id) -- an attack, a retaliation, a free hit,
--         a skill attack. "An enemy" = the defeated unit's owner differs from
--         the killer's owner (captured at defeat entry). Reap's +N is the
--         printed level (G34: two copies give it once).
--   RP-b  Reap is paid inline at the defeat fire (mastery has no order
--         stake); Triumphant QUEUES on the async defeat (section 14.4 / G35:
--         a Death Throes splash in the same drain changes the count).
--   TR-a  Triumphant counts at RESOLUTION: every unit on the battlefield
--         other than the bearer, rim-to-rim within 6", EXCLUDING the defeated
--         unit (it is still in State.units during the drain but is leaving)
--         and any unit whose own defeat is unwinding. Friend or foe. No
--         counted unit -> no trigger queued (a no-op never raises an order
--         prompt).
--   MO-a  "Resolves a graze" = graze OR critical graze, on any attack the
--         enemy resolves -- every resolution path, through the single
--         on_attack_outcome event (S75 F2-1; superseded the original
--         on_attack_resolved + on_retaliation_resolved hooks, which missed
--         four paths). Measured bearer-to-attacker,
--         rim-to-rim, when the attack resolves. Echo floors at 0. The draw is
--         the Mockery owner's, through Phases.draw_card (the mirrored draw).
--         Inline (no order stake).
--   RE-a  Repelled fires on THIS unit's own ranged attacks only
--         (on_attack_outcome, attack_type "ranged", retaliation ~= true --
--         S75 F2-1); a retaliation is a
--         separate resolution and never pushes. Every result type pushes. The
--         push is the forced-push primitive (G30, stops on contact), the full
--         printed distance (no "up to" prompt), QUEUED so section 14.4 orders
--         it against the attack's other triggers. A defender defeated by the
--         attack is pushed away from its last position.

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

local RAIDER = "Boneclaw Raider" -- acc 2, def 12, hp 12, pow 4/2, melee
local CHAMPION = "Champion of Drav" -- Triumphant 1, acc 4, hp 16, pow 4/2
local MASARIN = "Masarin Deathsinger" -- Mockery 2, Jinx 1, rng 6
local ATHAN = "Athan, Prime Decimator" -- Repelled 4, Recoil 1, rng 12
local REVENANT = "Armored Revenant" -- Cleave 1, Counterattack 1
local BERSERKER = "Bloodfrenzy Berserker" -- Wild Strike 1 (a skill attack)
local BATTLEMASTER = "Astaris Battlemaster" -- Man-at-Arms 1
local BOAR = "Cursehost Boar" -- Death Throes 3
local MAGNIFIER = "Myrkosian Magnifier" -- Arcane Precision 1 + Clean Strike 1
local BLADE = "Oskarite Blade" -- Power 1 + Reap 2

-- The five names this builder implements. Written before the merge, when the
-- declaration still held them, so every example lifts the five lines and puts
-- them back after. Their lines are deleted since the S75 merge, so the lift is
-- now a no-op kept as a belt (it saves nil and restores nil).
local P2_SKILLS = { "Clean Strike", "Reap", "Triumphant", "Mockery", "Repelled" }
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
    -- The UNIMPLEMENTED gate (see P2_SKILLS above): lift it for these five.
    for _, sn in ipairs(P2_SKILLS) do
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
    for _, sn in ipairs(P2_SKILLS) do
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

---Answer every prompt with `{}` (decline / default order / swing), recording types.
local function auto(seen)
    State._decision_auto_resolver = function(entry)
        if seen then
            table.insert(seen, entry.type)
        end
        return {}
    end
end

local function attack(a, t, kind)
    local res
    Actions.perform_attack(a, t, kind or "melee", function(r)
        res = r
    end)
    assert.is_truthy(res, "the attack terminal ran")
    assert.is_true(res.valid, "the attack validated: " .. tostring(res.reason))
    return res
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

local function pos_x(uid)
    local p = State.units[uid].position
    return p[1] or p.x
end

local function pos_z(uid)
    local p = State.units[uid].position
    return p[3] or p.z
end

-- =========================================================================
describe("S75 P2 -- the declaration", function()
    it("D1. all five read implemented once their lines are gone", function()
        for _, sn in ipairs(P2_SKILLS) do
            assert.is_truthy(EffectRegistry.is_skill_implemented(sn), sn .. " must have engine code")
        end
    end)

    it("D2. the attachment-only carriers now equip WHOLE", function()
        -- Post-merge (S75 FM): P1 gave Arcane Precision code in the same
        -- session, so the Magnifier is missing nothing. The builder wrote
        -- { "Arcane Precision" } here against the pre-merge declaration.
        local mag = EffectRegistry.attachment_implementation(MAGNIFIER)
        assert.are.same({}, mag.missing)
        assert.are.same({ "Arcane Precision", "Clean Strike" }, mag.granted)
        assert.is_false(mag.dead)
        local blade = EffectRegistry.attachment_implementation(BLADE)
        assert.are.same({}, blade.missing)
        -- Astaris Battlemaster: Man-at-Arms, two item slots
        card_unit("u", "player1", { 0, 1, 0 }, BATTLEMASTER)
        equip("u", BLADE)
        equip("u", MAGNIFIER)
        assert.are.equal(2, EffectRegistry.has_skill("u", "Reap"))
        assert.are.equal(1, EffectRegistry.has_skill("u", "Clean Strike"))
        assert.are.equal(1, EffectRegistry.has_skill("u", "Arcane Precision"))
    end)
end)

-- =========================================================================
describe("S75 P2 -- Clean Strike (Myrkosian Magnifier)", function()
    local function board(with_magnifier)
        card_unit("cs", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        if with_magnifier then
            equip("cs", MAGNIFIER)
        end
    end

    it("CS1. a natural 1 by the bearer is a GRAZE for its full graze POW (2), through perform_attack", function()
        board(true)
        activate("cs")
        die(1)
        local res = attack("cs", "en")
        assert.are.equal("graze", res.result_type)
        assert.is_false(res.is_critical)
        assert.are.equal(2, res.damage)
        assert.are.equal(10, State.units.en.health, "12 - the graze 2")
    end)

    it("CS2. without the Magnifier the same 1 is a critical graze for exactly 1 (control)", function()
        board(false)
        activate("cs")
        die(1)
        local res = attack("cs", "en")
        assert.are.equal("crit_graze", res.result_type)
        assert.are.equal(1, res.damage)
        assert.are.equal(11, State.units.en.health)
    end)

    it("CS3. a 1 that would MEET defense is still a graze, never a hit (boundary)", function()
        board(true)
        -- acc 2 + 1 = 3; drop the defender's DEF to 3 so the total meets it
        State.units.en.stats.def = 3
        local r = Combat.resolve_attack("cs", "en", "melee", 1)
        assert.are.equal("graze", r.result_type)
        assert.are.equal(2, r.damage)
        -- and a 2 meeting DEF is the ordinary hit (the conversion is the 1 only)
        local r2 = Combat.resolve_attack("cs", "en", "melee", 2)
        assert.are.equal("hit", r2.result_type)
    end)

    it("CS4. a 20 stays a critical hit; a graze stays a graze", function()
        board(true)
        local r20 = Combat.resolve_attack("cs", "en", "melee", 20)
        assert.are.equal("crit_hit", r20.result_type)
        assert.are.equal(6, r20.damage)
        local r5 = Combat.resolve_attack("cs", "en", "melee", 5)
        assert.are.equal("graze", r5.result_type)
        assert.are.equal(2, r5.damage)
    end)

    it("CS5. POW modifiers apply to the converted graze (Oskarite Blade's Power 1)", function()
        -- Astaris Battlemaster (Man-at-Arms: two item slots, pow 4/2)
        card_unit("cs", "player1", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        equip("cs", MAGNIFIER)
        equip("cs", BLADE)
        local r = Combat.resolve_attack("cs", "en", "melee", 1)
        assert.are.equal("graze", r.result_type)
        assert.are.equal(3, r.damage, "graze 2 + Power 1")
    end)

    it("CS6. the preview reads the same conversion", function()
        board(true)
        local r = Combat.preview_attack("cs", "en", "melee", 1)
        assert.are.equal("graze", r.result_type)
        assert.are.equal(2, r.damage)
    end)

    it("CS7. a RETALIATION by the bearer converts too", function()
        board(true)
        die(1)
        local result
        Combat.resolve_retaliation("cs", "en", function(r)
            result = r
        end)
        assert.are.equal("graze", result.result_type)
        assert.are.equal(10, State.units.en.health)
    end)

    it("CS8. only the bearer's attacks: the enemy's 1 against the bearer stays a critical graze", function()
        board(true)
        local r = Combat.resolve_attack("en", "cs", "melee", 1)
        assert.are.equal("crit_graze", r.result_type)
        assert.are.equal(1, r.damage)
    end)
end)

-- =========================================================================
describe("S75 P2 -- Reap (Oskarite Blade)", function()
    local VICTIM_MASTERY = CARD_DB[RAIDER].echo_cost

    local function board()
        card_unit("rp", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("vi", "player2", { 2, 1, 0 }, RAIDER, 1)
        State.players.player1.mastery = 0
        State.players.player2.mastery = 0
    end

    it("R1. the bearer's attack kill scores the defeat mastery + 2", function()
        board()
        equip("rp", BLADE)
        activate("rp")
        die(20)
        local res = attack("rp", "vi")
        assert.is_true(res.defeated)
        assert.is_nil(State.units.vi)
        assert.are.equal(VICTIM_MASTERY + 2, State.players.player1.mastery)
        assert.are.equal(0, State.players.player2.mastery)
    end)

    it("R2. without the Blade: only the defeat mastery (control)", function()
        board()
        activate("rp")
        die(20)
        attack("rp", "vi")
        assert.are.equal(VICTIM_MASTERY, State.players.player1.mastery)
    end)

    it("R3. an ally's kill pays no Reap (killer is not the bearer)", function()
        board()
        equip("rp", BLADE)
        card_unit("al", "player1", { 0, 1, 3 }, RAIDER)
        State.units.al.position = { 2, 1, 2 }
        activate("al")
        die(20)
        attack("al", "vi")
        assert.is_nil(State.units.vi)
        assert.are.equal(VICTIM_MASTERY, State.players.player1.mastery)
    end)

    it("R4. a RETALIATION kill by the bearer pays Reap", function()
        board()
        equip("rp", BLADE)
        die(20)
        Combat.resolve_retaliation("rp", "vi", function() end)
        assert.is_nil(State.units.vi)
        assert.are.equal(VICTIM_MASTERY + 2, State.players.player1.mastery)
    end)

    it(
        "R4b. through the real door: an enemy hits the Blade-bearing Counterattacker and dies to the retaliation",
        function()
            card_unit("rv", "player1", { 0, 1, 0 }, REVENANT)
            card_unit("vi", "player2", { 2, 1, 0 }, RAIDER, 1)
            equip("rv", BLADE)
            State.players.player1.mastery = 0
            activate("vi")
            auto()
            die(15) -- 15 + 2 = 17 vs 12 -> a hit (4) on the 12-HP Revenant; the retaliation 15 + 2 kills
            attack("vi", "rv")
            assert.is_nil(State.units.vi, "the Counterattack killed the attacker")
            assert.are.equal(VICTIM_MASTERY + 2, State.players.player1.mastery)
        end
    )

    it("R5. a SKILL-ATTACK kill (Wild Strike) by a Blade bearer pays Reap", function()
        card_unit("bz", "player1", { 0, 1, 0 }, BERSERKER)
        card_unit("vi", "player2", { 2, 1, 0 }, RAIDER, 1)
        equip("bz", BLADE)
        activate("bz")
        auto()
        die(20)
        local res
        APSkills.use_skill("bz", "Wild Strike", { "vi" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "Wild Strike resolved")
        assert.is_nil(State.units.vi)
        assert.are.equal(VICTIM_MASTERY + 2, State.players.player1.mastery)
    end)

    it("R6. the bearer DEFEATED pays its killer nothing extra (the enemy's Reap is not ours)", function()
        board()
        equip("rp", BLADE)
        State.units.rp.health = 1
        activate("vi")
        die(20)
        attack("vi", "rp")
        assert.is_nil(State.units.rp)
        -- player2 scores Raider 6, and no Reap. S121: July 2026 RB p16 "the opponent gains mastery equal to the
        -- defeated unit's cost" -- no attachment term
        assert.are.equal(VICTIM_MASTERY, State.players.player2.mastery)
        assert.are.equal(0, State.players.player1.mastery)
    end)

    it("R7. an ALLY defeated with the bearer as killer is not an enemy: no Reap", function()
        board()
        equip("rp", BLADE)
        card_unit("al", "player1", { -2, 1, 0 }, RAIDER, 1)
        Combat.apply_damage("al", 1)
        Combat.process_defeat("al", "rp", function() end)
        assert.is_nil(State.units.al)
        assert.are.equal(0, State.players.player1.mastery)
        assert.are.equal(VICTIM_MASTERY, State.players.player2.mastery)
    end)

    it("R8. two Blades on a Man-at-Arms bearer pay Reap ONCE (G34)", function()
        card_unit("mm", "player1", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("vi", "player2", { 2, 1, 0 }, RAIDER, 1)
        equip("mm", BLADE)
        equip("mm", BLADE)
        activate("mm")
        die(20)
        attack("mm", "vi")
        assert.are.equal(VICTIM_MASTERY + 2, State.players.player1.mastery)
    end)

    it("R9. the unequip takes Reap with it", function()
        board()
        equip("rp", BLADE)
        EffectRegistry.unequip_attachment("rp", BLADE)
        activate("rp")
        die(20)
        attack("rp", "vi")
        assert.are.equal(VICTIM_MASTERY, State.players.player1.mastery)
    end)
end)

-- =========================================================================
describe("S75 P2 -- Triumphant (Champion of Drav)", function()
    -- ch (player1, 10/16) kills vi (player2, 1 HP) at 2"; a1 (ally) and e1
    -- (enemy) are 3.5" rim away; far is 10.5" away.
    local function board(opts)
        opts = opts or {}
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, opts.health or 10)
        card_unit("vi", "player2", { 2, 1, 0 }, RAIDER, 1)
        card_unit("a1", "player1", { 0, 1, 5 }, RAIDER)
        card_unit("e1", "player2", { -5, 1, 0 }, RAIDER)
        card_unit("far", "player2", { 0, 1, -12 }, RAIDER)
    end

    it("T1. the bearer's kill heals it by the OTHER units within 6\" (2), the victim not counted", function()
        board()
        activate("ch")
        auto()
        die(20)
        attack("ch", "vi")
        assert.is_nil(State.units.vi)
        assert.are.equal(12, State.units.ch.health)
    end)

    it('T2. rim boundary: exactly 6" counts, 6.1" does not', function()
        board()
        -- a1 at centre 7.5 = rim 6.0 (two 0.75\" bases); e1 at 7.6 = rim 6.1
        State.units.a1.position = { 0, 1, 7.5 }
        State.units.e1.position = { -7.6, 1, 0 }
        activate("ch")
        auto()
        die(20)
        attack("ch", "vi")
        assert.are.equal(11, State.units.ch.health)
    end)

    it("T3. another unit's kill heals nothing", function()
        board()
        State.units.a1.position = { 2, 1, 2 }
        activate("a1")
        auto()
        die(20)
        attack("a1", "vi")
        assert.is_nil(State.units.vi)
        assert.are.equal(10, State.units.ch.health)
    end)

    it("T4. a RETALIATION kill heals", function()
        board()
        auto()
        die(20)
        Combat.resolve_retaliation("ch", "vi", function() end)
        assert.is_nil(State.units.vi)
        assert.are.equal(12, State.units.ch.health)
    end)

    it("T5. capped at max health", function()
        board({ health = 15 })
        activate("ch")
        auto()
        die(20)
        attack("ch", "vi")
        assert.are.equal(16, State.units.ch.health)
    end)

    it('T6. nobody else within 6": no heal and no trigger queued', function()
        board()
        State.units.a1.position = { 12, 1, 12 }
        State.units.e1.position = { -12, 1, 12 }
        activate("ch")
        local seen = {}
        auto(seen)
        die(20)
        attack("ch", "vi")
        assert.are.equal(10, State.units.ch.health)
        assert.are.equal(0, count_of(seen, "concurrent_trigger_side"))
    end)

    it("T9. the bare (sync) defeat arm heals inline, the victim still excluded", function()
        board()
        Combat.apply_damage("vi", 1)
        Combat.process_defeat("vi", "ch")
        assert.is_nil(State.units.vi)
        assert.are.equal(12, State.units.ch.health)
    end)

    it("T10. Reap and Triumphant on one bearer: both, from one kill", function()
        board()
        -- Champion of Drav takes an Oskarite Blade (one item slot)
        equip("ch", BLADE)
        State.players.player1.mastery = 0
        activate("ch")
        auto()
        die(20)
        attack("ch", "vi")
        assert.are.equal(CARD_DB[RAIDER].echo_cost + 2, State.players.player1.mastery)
        assert.are.equal(12, State.units.ch.health)
    end)

    it("T7. counted at RESOLUTION: a Death Throes splash that kills a neighbour first shrinks the count", function()
        -- The victim is a Cursehost Boar (Death Throes 3, player2). It dies to
        -- the Champion; Blue holds initiative and both seats are bots, so the
        -- sorted order runs Blue's Death Throes BEFORE Red's Triumphant. The
        -- splash (3) kills e1 (1 HP) at 2.5" rim from the Boar, and hits the
        -- Champion for 3. Triumphant then counts a1 only.
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, 10)
        card_unit("vi", "player2", { 2, 1, 0 }, BOAR, 1)
        card_unit("a1", "player1", { 0, 1, 5 }, RAIDER)
        card_unit("e1", "player2", { 2, 1, -4 }, RAIDER, 1)
        State.initiative = "player2"
        State.bot_players = { player1 = true, player2 = true }
        activate("ch")
        -- the Boar's Dire 1 bites the engaged Champion as it activates
        assert.are.equal(9, State.units.ch.health, "fixture: Dire 1 at activation")
        auto()
        die(20)
        attack("ch", "vi")
        assert.is_nil(State.units.vi)
        assert.is_nil(State.units.e1, "the splash killed e1")
        assert.are.equal(9 - 3 + 1, State.units.ch.health, "-3 splash, +1 (a1 only)")
    end)

    it("T8. Red first (Red holds initiative): Triumphant counts BOTH before the splash", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, 10)
        card_unit("vi", "player2", { 2, 1, 0 }, BOAR, 1)
        card_unit("a1", "player1", { 0, 1, 5 }, RAIDER)
        card_unit("e1", "player2", { 2, 1, -4 }, RAIDER, 1)
        State.initiative = "player1"
        State.bot_players = { player1 = true, player2 = true }
        activate("ch")
        assert.are.equal(9, State.units.ch.health, "fixture: Dire 1 at activation")
        auto()
        die(20)
        attack("ch", "vi")
        assert.is_nil(State.units.e1)
        assert.are.equal(9 + 2 - 3, State.units.ch.health, "+2 (a1, e1), then -3 splash")
    end)
end)

-- =========================================================================
describe("S75 P2 -- Mockery (Masarin Deathsinger)", function()
    -- ms (player1) at the origin; Blue's attacker en at 3" centre (1.5" rim)
    -- attacks Red's target tg next to it.
    local function board()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("tg", "player1", { 5, 1, 0 }, RAIDER)
        State.players.player1.echo = 5
        State.players.player2.echo = 5
        State.players.player1.deck = { "Healing Light", "Healing Light" }
        State.players.player1.hand = {}
        State.players.player2.deck = { "Healing Light" }
        State.players.player2.hand = {}
    end

    it('MO1. an enemy within 6" resolves a graze: its owner loses 2 echo; no draw', function()
        board()
        activate("en")
        die(5) -- 5 + 2 = 7 vs 12 -> graze
        local res = attack("en", "tg")
        assert.are.equal("graze", res.result_type)
        assert.are.equal(3, State.players.player2.echo)
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(0, #State.players.player1.hand)
    end)

    it("MO2. a CRITICAL graze also draws the Mockery owner a card", function()
        board()
        activate("en")
        die(1)
        attack("en", "tg")
        assert.are.equal(3, State.players.player2.echo)
        assert.are.equal(1, #State.players.player1.hand)
        assert.are.equal(1, #State.players.player1.deck)
        assert.are.equal(0, #State.players.player2.hand, "the enemy draws nothing")
    end)

    it("MO3. a hit triggers nothing", function()
        board()
        activate("en")
        die(15)
        attack("en", "tg")
        assert.are.equal(5, State.players.player2.echo)
        assert.are.equal(0, #State.players.player1.hand)
    end)

    it('MO4. beyond 6" rim: nothing; exactly 6": fires', function()
        board()
        State.units.en.position = { 7.6, 1, 0 } -- rim 6.1
        State.units.tg.position = { 9.6, 1, 0 }
        activate("en")
        die(5)
        attack("en", "tg")
        assert.are.equal(5, State.players.player2.echo, '6.1" -> nothing')
        reset_all()
        board()
        State.units.en.position = { 7.5, 1, 0 } -- rim 6.0
        State.units.tg.position = { 9.5, 1, 0 }
        activate("en")
        die(5)
        attack("en", "tg")
        assert.are.equal(3, State.players.player2.echo, '6.0" -> fires')
    end)

    it("MO5. an ALLY's graze triggers nothing", function()
        board()
        card_unit("e2", "player2", { 7, 1, 0 }, RAIDER)
        activate("tg")
        die(5)
        attack("tg", "e2")
        assert.are.equal(5, State.players.player1.echo)
        assert.are.equal(5, State.players.player2.echo)
    end)

    it("MO6. echo floors at 0", function()
        board()
        State.players.player2.echo = 1
        activate("en")
        die(5)
        attack("en", "tg")
        assert.are.equal(0, State.players.player2.echo)
    end)

    it("MO7. an enemy RETALIATION that grazes triggers it (on_attack_outcome, retaliation = true)", function()
        board()
        die(5)
        Combat.resolve_retaliation("en", "tg", function() end)
        assert.are.equal(3, State.players.player2.echo)
    end)

    it("MO8. an enemy SKILL attack that grazes triggers it", function()
        board()
        card_unit("bz", "player2", { 3, 1, 2 }, BERSERKER)
        State.units.tg.position = { 5, 1, 2 }
        activate("bz")
        auto()
        die(5) -- 5 + 3 = 8 vs 12 -> graze
        local res
        APSkills.use_skill("bz", "Wild Strike", { "tg" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "Wild Strike resolved")
        assert.are.equal(3, State.players.player2.echo)
    end)

    it("MO9. Mockery attacked and grazed itself triggers", function()
        board()
        State.units.en.position = { 2, 1, 0 }
        activate("en")
        die(5)
        attack("en", "ms")
        assert.are.equal(3, State.players.player2.echo)
    end)

    it("MO10. a Clean Strike enemy's natural 1 is a plain graze: echo, but NO draw", function()
        board()
        equip("en", MAGNIFIER)
        activate("en")
        die(1)
        attack("en", "tg")
        assert.are.equal(3, State.players.player2.echo)
        assert.are.equal(0, #State.players.player1.hand)
    end)

    it('MO11. two Deathsingers within 6" each take 2 (different units, not a same-name stack)', function()
        board()
        card_unit("ms2", "player1", { 0, 1, 3 }, MASARIN)
        activate("en")
        die(5)
        attack("en", "tg")
        assert.are.equal(1, State.players.player2.echo)
    end)
end)

-- =========================================================================
describe("S75 P2 -- Repelled (Athan, Prime Decimator)", function()
    -- at (0,0) shooting en at (8,0): a push of 4" "away from the defender"
    -- is toward -x.
    local function board(en_health)
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER, en_health)
    end

    it('RE1. a ranged attack pushes the bearer 4" directly away from the defender', function()
        board()
        activate("at")
        auto()
        die(5)
        attack("at", "en", "ranged")
        assert.is_true(math.abs(pos_x("at") - -4) < 0.01, "x = " .. tostring(pos_x("at")))
        assert.is_true(math.abs(pos_z("at")) < 0.01)
    end)

    it("RE2. every result pushes (hit and natural 1)", function()
        board()
        activate("at")
        auto()
        die(15)
        attack("at", "en", "ranged")
        assert.is_true(math.abs(pos_x("at") - -4) < 0.01)
        reset_all()
        board()
        activate("at")
        auto()
        die(1)
        attack("at", "en", "ranged")
        assert.is_true(math.abs(pos_x("at") - -4) < 0.01)
    end)

    it("RE3. a MELEE attack does not push", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        activate("at")
        auto()
        die(5)
        attack("at", "en", "melee")
        assert.are.equal(0, pos_x("at"))
    end)

    it("RE4. a RETALIATION does not push", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        die(5)
        Combat.resolve_retaliation("at", "en", function() end)
        assert.are.equal(0, pos_x("at"))
    end)

    it("RE5. another unit's ranged attack does not push the bearer", function()
        board()
        card_unit("ms", "player1", { 0, 1, 4 }, MASARIN)
        State.units.en.position = { 4, 1, 4 }
        activate("ms")
        auto()
        die(5)
        attack("ms", "en", "ranged")
        assert.are.equal(0, pos_x("at"))
        assert.are.equal(0, pos_x("ms"))
    end)

    it("RE6. a defender DEFEATED by the shot: pushed away from where it stood", function()
        board(1)
        activate("at")
        auto()
        die(20)
        attack("at", "en", "ranged")
        assert.is_nil(State.units.en)
        assert.is_true(math.abs(pos_x("at") - -4) < 0.01, "x = " .. tostring(pos_x("at")))
    end)

    it("RE7. the push stops on contact (G30)", function()
        board()
        card_unit("bk", "player1", { -3, 1, 0 }, RAIDER)
        activate("at")
        auto()
        die(5)
        attack("at", "en", "ranged")
        -- stopped with the bases touching: centre gap 1.5
        assert.is_true(pos_x("at") > -1.6 and pos_x("at") < -1.4, "x = " .. tostring(pos_x("at")))
    end)

    it("RE8. Repelled and Recoil both queue: the owner is asked to order them (section 14.4)", function()
        board()
        activate("at")
        local seen = {}
        auto(seen)
        die(5)
        attack("at", "en", "ranged")
        assert.are.equal(1, count_of(seen, "concurrent_trigger_order"))
        assert.are.equal(CARD_DB[ATHAN].stats.health - 1, State.units.at.health, "Recoil still landed")
    end)
end)
