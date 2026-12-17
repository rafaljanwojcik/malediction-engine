-- S76 fixer FM: Penance (PN-4) at the attack sites outside actions.lua /
-- combat.lua, and SA-a for the two older ranged skill attacks.
--
-- PN-4 ("every attack the bearer performs counts") reaches the d20 of:
--   * effects/skills.lua -- Wild Strike, Smite, Onslaught (each attack), Sweep
--     (each attack), Overwhelm, Bombardment, Spirit Master's proxy attack, and
--     the S76 shared runner `_run_skill_attack` (Focused Blast, Fervor, Feign
--     Opening's own attack);
--   * effects/spells.lua -- Trial of Stone's two swings (the ally's, and the
--     defender's swing back), Rebounding Throw;
--   * effects/legacies.lua -- Divine Retribution's free attack, each Tempest
--     Scepter path attack.
-- One wrap per site: Combat.offer_penance(attacker, target, kind, proceed,
-- on_bearer_defeated), immediately before Combat.roll_die (PN-1).
--
-- Fixer readings (not in PN-1..7; recorded so a reviewer can contest them):
--   FM-1 THE SELF-KILL TERMINAL of a skill attack is
--        { valid = true, cancelled = true, self_defeated = true } -- the AP was
--        spent and the attack declared, so use_skill's refund wrapper (which
--        refunds only valid == false) gives nothing back; a temporary stat
--        handler the resolver registered before the roll (Wild Strike's -2
--        ACC, Smite's +2, Sweep's -2, Spirit Master's five forwarders) is
--        removed. A multi-attack skill (Onslaught, Sweep) stops at the dead
--        attack and reports the attacks that already landed.
--   FM-2 SPIRIT MASTER: the PROXY performs the attack (it is credited as the
--        attacker, R-S53-5's body), so the PROXY's Penance is offered, at its
--        owner's seat; the master's is not (the master performs no attack).
--   FM-3 TRIAL OF STONE: the ally killed by its own Penance never swings, so
--        there is no swing back and no comparison -- the trial ends, nobody
--        draws, no echo is refunded (the cast happened). The defender killed
--        by its own Penance before its swing back deals 0 -- the resolver's
--        null-stat no-swing arm, finish_trial(0): the ally's damage vs 0
--        decides the draw.
--   FM-4 REBOUNDING THROW: the thrower killed by its own Penance -- no throw,
--        the +2 POW handler removed, the item is not returned to hand (the
--        defeat already discarded it).
--   FM-5 TEMPEST SCEPTER: the bearer killed by its own Penance before a path
--        attack -- that path attack and every later one is skipped (the
--        drain's existing "attacker gone" skip).
--   FM-6 DIVINE RETRIBUTION: the attack type is decided BEFORE the offer (it
--        was decided inside the roll callback; the inputs are the same).
--   FM-7 FERVOR: a Penance self-kill does not give back the echo Fervor spent
--        for the attack -- the same "the action was declared, the cost stays
--        spent" reading as the AP (FV-a's refund is for an unrenderable roll
--        prompt only). Not separately pinned; contestable.
--
-- SA-a (S76 Q1 ruling, section 6.3 step 3): a RANGED skill attack provokes the
-- engaged enemies' free hits before the roll. Overwhelm and Bombardment now do
-- too, through the same `_ranged_free_hits` Q1's runner uses.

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
local MAULER = "Cabra Mauler" -- Wild Strike 1 (Knockback 4 is declared, inert); acc 3, pow 3/2
local RESEARCHER = "Reckless Researcher" -- Overwhelm 1; acc 3, def 11, hp 12, pow 3/2, rng 4
local ARSONIST = "Sek'Takar, Scarred Arsonist" -- Bombardment 3 (Pinpoint declared); acc 3, hp 16, pow 5/3, rng 8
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
    _G.printToAll = function() end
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

---Answer every prompt. `penance` takes the next answer of `answers` (a list,
---"decline" once it runs out); `die_roll` -> `die` (default 15); anything else
---{} (swing / default / decline). `seen` records each type, `rolls` each
---die_roll's reason, `offers` each penance entry, in order.
local log
local function auto(answers, die)
    log = { seen = {}, rolls = {}, offers = {} }
    local i = 0
    State._decision_auto_resolver = function(entry)
        table.insert(log.seen, entry.type)
        if entry.type == "penance" then
            table.insert(log.offers, entry)
            i = i + 1
            local a = answers and answers[i]
            if a == nil then
                return "decline"
            end
            return a
        end
        if entry.type == "die_roll" then
            table.insert(log.rolls, (entry.context and entry.context.reason) or "?")
            table.insert(log.seen, "die:" .. tostring((entry.context and entry.context.reason) or "?"))
            return die or 15
        end
        if entry.type == "divine_retribution" then
            return { attack = true }
        end
        return {}
    end
end

local function index_of(list, v)
    for i, x in ipairs(list) do
        if x == v then
            return i
        end
    end
    return nil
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

local function source_live(source_id)
    local list = Events._handlers_by_source[source_id]
    return list ~= nil and next(list) ~= nil
end

local function use(uid, skill, targets)
    local res
    APSkills.use_skill(uid, skill, targets, function(r)
        res = r
    end)
    assert.is_truthy(res, "the skill terminal ran")
    return res
end

-- =========================================================================
describe("S76 FM -- Penance on a SKILL attack (effects/skills.lua)", function()
    local function board(bearer_health)
        card_unit("pb", "player1", { 0, 1, 0 }, MAULER, bearer_health)
        card_unit("tg", "player2", { 2, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        activate("pb")
    end

    it("SK1. Wild Strike: the offer comes BEFORE the skill's die, at the bearer's seat, 0..2", function()
        board()
        auto({ "decline" })
        local res = use("pb", "Wild Strike", { "tg" })
        assert.is_true(res.valid)
        local ip, id = index_of(log.seen, "penance"), index_of(log.seen, "die:wild_strike")
        assert.is_truthy(ip, "penance was offered")
        assert.is_truthy(id, "the skill's die was rolled")
        assert.is_true(ip < id, "penance comes before the die")
        assert.are.equal(1, count_of(log.seen, "penance"))
        assert.are.equal("player1", log.offers[1].player_key)
        assert.are.equal("tg", log.offers[1].context.target_id)
        assert.are.equal(2, log.offers[1].context.max)
        -- 15 + 3 - 2 = 16 vs 12: a hit, 3 + Wild Strike's 2
        assert.are.equal(12 - 5, State.units.tg.health)
    end)

    it("SK2. Wild Strike: 2 paid -> the bearer suffers 2, the skill attack deals 2 extra", function()
        board()
        auto({ { card_name = "2" } })
        local res = use("pb", "Wild Strike", { "tg" })
        assert.is_true(res.valid)
        assert.are.equal(10, State.units.pb.health)
        assert.are.equal(12 - (3 + 2 + 2), State.units.tg.health, "hit 3 + Wild Strike 2 + Penance 2")
        assert.are.equal(2, res.bonus_damage)
        assert.is_false(source_live("wild_strike_acc:pb"), "the -2 ACC handler is gone after the attack")
    end)

    it("SK3. Wild Strike: a Penance self-kill -- no die, no damage, the -2 ACC handler removed, no refund", function()
        board(2)
        local ap0 = State.current_activation.ap
        auto({ { card_name = "2" } })
        local res = use("pb", "Wild Strike", { "tg" })
        assert.is_nil(State.units.pb, "the bearer is defeated")
        assert.is_nil(index_of(log.seen, "die:wild_strike"), "no die is rolled")
        assert.are.equal(12, State.units.tg.health, "the attack never happened")
        assert.is_true(res.valid, "valid: the skill fired (no refund)")
        assert.is_true(res.cancelled == true)
        assert.is_true(res.self_defeated == true)
        assert.is_false(source_live("wild_strike_acc:pb"), "the -2 ACC handler did not leak")
        if State.current_activation then
            assert.are.equal(ap0 - 1, State.current_activation.ap, "1 AP stays spent")
        end
    end)

    it("SK4. from the seat (Phases._action_skill): a Penance self-kill ends the activation and hands off", function()
        board(2)
        Combat._die_override = 15
        Combat._die_override_persist = true
        Phases._action_skill("pb", "Wild Strike", { "tg" })
        assert.are.equal("penance", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ card_name = "2" })
        assert.is_nil(State.units.pb)
        assert.is_nil(State.current_activation, "the activation is torn down")
        assert.are.equal(12, State.units.tg.health)
        local pd = State.pending_decision
        assert.is_truthy(pd, "the turn did not freeze: a next prompt is up")
        assert.are.equal("player2", pd.player_key, "handed to the other seat")
    end)

    it("SK5. Overwhelm (a ranged skill attack): offered, and its extra lands", function()
        card_unit("pb", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("tg", "player2", { 4, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        activate("pb")
        auto({ { card_name = "1" } })
        local res = use("pb", "Overwhelm", { "tg" })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(1, count_of(log.seen, "penance"))
        assert.are.equal(11, State.units.pb.health)
        assert.are.equal(12 - (3 + 1), State.units.tg.health, "hit 3 + Penance 1")
    end)

    it(
        "SK6. Spirit Master's PROXY attack offers the proxy's Penance (FM-2), and a proxy self-kill cleans up",
        function()
            card_unit("gm", "player1", { 0, 1, 0 }, "Griza, Lingering Wound")
            assert.is_truthy(EffectRegistry.has_skill("gm", "Spirit Master"), "fixture: Griza prints Spirit Master")
            card_unit("px", "player1", { 3, 1, 0 }, RAIDER, 2)
            State.units.px.spirit_type = true
            card_unit("tg", "player2", { 5, 1, 0 }, RAIDER)
            -- S130 amended: the Scourge sits on the MASTER. July 2026 FAQ p31,
            -- SPIRIT MASTER: the Spirit gains the abilities granted by the
            -- master's attachments ("A: Yes"), not by its own ("A: No") -- so
            -- the Penance is the master's item's, offered to the attacking proxy.
            equip("gm", SCOURGE)
            activate("gm")
            auto({ { card_name = "2" } })
            local res = use("gm", "Spirit Master", { "px", "tg" })
            assert.are.equal(1, count_of(log.seen, "penance"))
            assert.are.equal("px", log.offers[1].unit_id, "the proxy is the one asked")
            assert.is_nil(State.units.px, "the proxy killed itself")
            assert.are.equal(12, State.units.tg.health)
            assert.is_true(res.valid and res.cancelled == true and res.self_defeated == true)
            for _, src in ipairs({ "acc", "pow_hit", "pow_graze", "pow_mod", "bonus_damage" }) do
                assert.is_false(source_live("spirit_master_" .. src .. ":gm"), src .. " forwarder did not leak")
            end
            assert.is_truthy(State.current_activation, "the master's activation goes on")
        end
    )
end)

-- =========================================================================
-- One row per remaining skill-attack site: the same board run twice, once
-- declining and once paying 1 per attack. The difference in the defenders'
-- damage is exactly the Penance paid, and the offer precedes the skill's die.
describe("S76 FM -- every skill-attack site offers Penance before its die", function()
    local ROWS = {
        { skill = "Smite", carrier = "Sigrith Andravos", reason = "smite", targets = { "tg" } },
        { skill = "Onslaught", carrier = "Twinblades Skirmisher", reason = "onslaught", targets = { "tg" } },
        {
            skill = "Sweep",
            carrier = "Epher, the Setting Sun",
            reason = "sweep",
            targets = { "tg", "t2" },
            attacks = 2,
        },
        { skill = "Bombardment", carrier = ARSONIST, reason = "bombardment", targets = { "tg" }, at = 6 },
        {
            skill = "Focused Blast",
            carrier = "Athan, Prime Decimator",
            reason = "focused_blast",
            targets = { "tg" },
            at = 6,
        },
        -- S76 F2 (FV-a'): Fervor spends 1 (0 is no longer an attack); both runs
        -- spend it, so d1 - d0 is still exactly the Penance paid.
        { skill = "Fervor", carrier = "Siro, Hand of Law", reason = "fervor", targets = { "tg", 1 }, echo = 5 },
        { skill = "Feign Opening", carrier = "Champion of Drav", reason = "feign_opening", targets = { "tg" } },
    }

    ---A sturdy defender: the target's health is raised past any one attack so
    ---the paid and declined runs both leave it standing (a measured input, not
    ---the thing under test).
    local function sturdy(id, pos)
        card_unit(id, "player2", pos, RAIDER)
        State.units[id].max_health = 60
        State.units[id].health = 60
    end

    local function run(row, pay)
        reset_all()
        card_unit("pb", "player1", { 0, 1, 0 }, row.carrier)
        sturdy("tg", { row.at or 2, 1, 0 })
        if row.attacks then
            sturdy("t2", { 0, 1, 2 })
        end
        equip("pb", SCOURGE)
        if row.echo then
            State.players.player1.echo = row.echo
        end
        activate("pb")
        local answers = {}
        for i = 1, (row.attacks or 1) do
            answers[i] = pay and { card_name = "1" } or "decline"
        end
        auto(answers)
        local res = use("pb", row.skill, row.targets)
        assert.is_true(res.valid ~= false, row.skill .. ": " .. tostring(res.reason))
        local dealt = (60 - State.units.tg.health) + (row.attacks and (60 - State.units.t2.health) or 0)
        return dealt, log
    end

    for _, row in ipairs(ROWS) do
        it("SK8. " .. row.skill .. " (" .. row.carrier .. ")", function()
            local d0 = run(row, false)
            local d1, l1 = run(row, true)
            local n = row.attacks or 1
            assert.are.equal(n, count_of(l1.seen, "penance"), "one offer per attack")
            local ip, id = index_of(l1.seen, "penance"), index_of(l1.seen, "die:" .. row.reason)
            assert.is_truthy(id, "the skill rolled")
            assert.is_true(ip < id, "the offer precedes the skill's die")
            assert.are.equal("pb", l1.offers[1].unit_id)
            assert.are.equal(row.targets[1], l1.offers[1].context.target_id)
            assert.are.equal(n, d1 - d0, "the extra damage is exactly what was paid")
        end)
    end
end)

-- =========================================================================
describe("S76 FM -- Penance on a SPELL attack (effects/spells.lua)", function()
    ---`tg_x`: the target's x (default 2, engaged with pb -- Trial of Stone's melee). S259: a Rebounding Throw by
    ---an ENGAGED thrower now draws the target's free hit first, so the throw tests stand the target 4" off.
    local function cast_board(ally_health, tg_x)
        card_unit("pb", "player1", { 0, 1, 0 }, RAIDER, ally_health)
        card_unit("cst", "player1", { 0, 1, -12 }, RAIDER)
        card_unit("tg", "player2", { tg_x or 2, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        activate("cst")
        State.players.player1.echo = 30
        State.players.player1.deck = { "Healing Light", "Healing Light" }
        State.players.player2.deck = { "Healing Light", "Healing Light" }
    end

    it("SP1. Trial of Stone: the ally is offered before its swing; the extra lands on that swing", function()
        cast_board()
        table.insert(State.players.player1.hand, "Trial of Stone")
        auto({ { card_name = "2" } })
        Spells.play_spell("player1", "Trial of Stone", { "pb", "tg" })
        local ip, id = index_of(log.seen, "penance"), index_of(log.seen, "die:trial_of_stone")
        assert.is_truthy(ip, "penance was offered")
        assert.is_true(ip < id, "before the ally's die")
        assert.are.equal("pb", log.offers[1].unit_id)
        -- the ally: 2 self, then the defender's swing back hits for 4
        assert.are.equal(12 - 2 - 4, State.units.pb.health)
        assert.are.equal(12 - (4 + 2), State.units.tg.health, "hit 4 + Penance 2")
    end)

    it("SP2. Trial of Stone: the ally's Penance self-kill -- no swing, no swing back, no draw (FM-3)", function()
        cast_board(2)
        table.insert(State.players.player1.hand, "Trial of Stone")
        local h1, h2 = #State.players.player1.hand - 1, #State.players.player2.hand
        auto({ { card_name = "2" } })
        Spells.play_spell("player1", "Trial of Stone", { "pb", "tg" })
        assert.is_nil(State.units.pb)
        assert.are.equal(0, count_of(log.rolls, "trial_of_stone"), "no die at all")
        assert.are.equal(12, State.units.tg.health)
        assert.are.equal(h1, #State.players.player1.hand, "the caster draws nothing")
        assert.are.equal(h2, #State.players.player2.hand, "the defender draws nothing")
    end)

    it("SP3. Trial of Stone: the DEFENDER's swing back is its attack too -- offered at its seat", function()
        card_unit("al", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("cst", "player1", { 0, 1, -12 }, RAIDER)
        card_unit("pb", "player2", { 2, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        activate("cst")
        State.players.player1.echo = 30
        table.insert(State.players.player1.hand, "Trial of Stone")
        auto({ { card_name = "1" } })
        Spells.play_spell("player1", "Trial of Stone", { "al", "pb" })
        assert.are.equal(1, count_of(log.seen, "penance"))
        assert.are.equal("player2", log.offers[1].player_key)
        assert.are.equal("al", log.offers[1].context.target_id)
        assert.are.equal(12 - (4 + 1), State.units.al.health, "the swing back: hit 4 + Penance 1")
        assert.are.equal(12 - 4 - 1, State.units.pb.health, "the ally's hit 4 + its own Penance 1")
    end)

    it("SP3b. Trial of Stone: the DEFENDER's Penance self-kill -- it deals 0, the ally's hit wins the draw", function()
        card_unit("al", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("cst", "player1", { 0, 1, -12 }, RAIDER)
        -- S96 re-fixture: was 2 health, which the ally's 4 now kills FIRST under the sequential ruling (an impossible
        -- fixture under the new rule: Penance was never offered). 6 survives the hit (6 - 4 = 2); Penance 2 kills it.
        card_unit("pb", "player2", { 2, 1, 0 }, RAIDER, 6)
        equip("pb", SCOURGE)
        activate("cst")
        State.players.player1.echo = 30
        State.players.player1.deck = { "Healing Light", "Healing Light" }
        State.players.player2.deck = { "Healing Light", "Healing Light" }
        table.insert(State.players.player1.hand, "Trial of Stone")
        local h1 = #State.players.player1.hand - 1
        local h2 = #State.players.player2.hand
        auto({ { card_name = "2" } })
        Spells.play_spell("player1", "Trial of Stone", { "al", "pb" })
        assert.are.equal(1, count_of(log.seen, "penance"), "the defender's Penance was offered")
        assert.are.equal("player2", log.offers[1].player_key)
        assert.are.equal("pb", log.offers[1].unit_id)
        assert.is_nil(State.units.pb, "the defender killed itself")
        assert.are.equal(1, count_of(log.rolls, "trial_of_stone"), "only the ally's die")
        assert.are.equal(12, State.units.al.health, "no swing back")
        assert.are.equal(h1 + 1, #State.players.player1.hand, "4 > 0: the caster draws")
        assert.are.equal(h2, #State.players.player2.hand, "the dead defender's owner draws nothing")
    end)

    it("SP4. Rebounding Throw: a Penance self-kill -- no throw, the +2 POW handler removed (FM-4)", function()
        cast_board(2, 4)
        table.insert(State.players.player1.hand, "Rebounding Throw")
        auto({ { card_name = "2" } })
        Spells.play_spell("player1", "Rebounding Throw", { "pb", "tg", SCOURGE })
        assert.are.equal(1, count_of(log.seen, "penance"))
        assert.is_nil(State.units.pb)
        assert.are.equal(0, count_of(log.rolls, "rebounding_throw"))
        assert.are.equal(12, State.units.tg.health)
        assert.is_false(source_live("rebounding_pow:pb"), "the +2 POW handler did not leak")
        assert.is_nil(index_of(State.players.player1.hand, SCOURGE), "the item was not returned")
    end)

    it("SP5. Rebounding Throw: 1 paid -> 1 extra on the throw", function()
        cast_board(nil, 4)
        table.insert(State.players.player1.hand, "Rebounding Throw")
        auto({ { card_name = "1" } })
        Spells.play_spell("player1", "Rebounding Throw", { "pb", "tg", SCOURGE })
        assert.are.equal(11, State.units.pb.health)
        -- 15 + 2 = 17 vs 12: a hit -- 4, + Rebounding Throw's 2 POW (pow_mod),
        -- + Penance 1
        assert.are.equal(12 - (4 + 2 + 1), State.units.tg.health, "the extra landed")
        assert.are.equal(1, count_of(log.seen, "penance"))
    end)
end)

-- =========================================================================
describe("S76 FM -- Penance on a LEGACY attack (effects/legacies.lua)", function()
    it("LG1. Tempest Scepter: each path attack is offered; the extra lands on that path unit", function()
        card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST)
        card_unit("mid", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        equip("pb", "Tempest Scepter")
        activate("pb")
        auto({ "decline", { card_name = "2" } })
        local res
        Actions.perform_attack("pb", "en", "ranged", function(r)
            res = r
        end)
        assert.is_true(res and res.valid, res and res.reason)
        assert.are.equal(2, count_of(log.seen, "penance"), "the main attack AND the path attack")
        assert.are.equal("en", log.offers[1].context.target_id)
        assert.are.equal("mid", log.offers[2].context.target_id)
        assert.are.equal(16 - 2, State.units.pb.health)
        assert.are.equal(12 - 5, State.units.en.health, "the main hit: 5, no extra")
        assert.are.equal(12 - (5 + 2), State.units.mid.health, "the path hit: 5 + Penance 2")
    end)

    it("LG2. Tempest Scepter: a Penance self-kill before the path attack skips it (FM-5)", function()
        card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, 2)
        card_unit("mid", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER)
        equip("pb", SCOURGE)
        equip("pb", "Tempest Scepter")
        activate("pb")
        auto({ "decline", { card_name = "2" } })
        local res
        Actions.perform_attack("pb", "en", "ranged", function(r)
            res = r
        end)
        assert.is_truthy(res, "the attack terminal ran")
        assert.is_nil(State.units.pb)
        assert.are.equal(12, State.units.mid.health, "the path attack never rolled")
        assert.are.equal(0, count_of(log.rolls, "tempest_scepter"), "no path die")
    end)

    it(
        "LG3. Divine Retribution: the ally's free attack is offered; the extra lands; a self-kill swings nothing",
        function()
            Legacies.register("player2", "Divine Retribution")
            card_unit("pb", "player2", { 3, 1, 0 }, RAIDER)
            card_unit("pa", "player1", { 4.6, 1, 0 }, RAIDER)
            equip("pb", SCOURGE)
            auto({ { card_name = "2" } })
            Combat._die_override = nil
            Events.fire("on_damage_prevented", {
                target_id = "pb",
                original_amount = 4,
                source = "attack",
                source_unit_id = "pa",
            })
            assert.are.equal(1, count_of(log.seen, "penance"))
            assert.are.equal("pa", log.offers[1].context.target_id)
            -- FM-6: the type is decided before the offer, and the offer names it
            -- (pb at 3 reaches pa at 4.6: melee).
            assert.are.equal("melee", log.offers[1].context.attack_type)
            assert.are.equal(10, State.units.pb.health)
            assert.are.equal(12 - (4 + 2), State.units.pa.health, "hit 4 + Penance 2")

            -- the self-kill: a 2-health ally pays 2 and never swings
            reset_all()
            Legacies.register("player2", "Divine Retribution")
            card_unit("pb", "player2", { 3, 1, 0 }, RAIDER, 2)
            card_unit("pa", "player1", { 4.6, 1, 0 }, RAIDER)
            equip("pb", SCOURGE)
            auto({ { card_name = "2" } })
            -- Fired WITH a continuations list (the production emitters' shape),
            -- so the reaction's completion is observable: the self-kill must
            -- still reach `finish`, or the drain -- and the attack that raised
            -- it -- never completes.
            local payload = {
                target_id = "pb",
                original_amount = 4,
                source = "attack",
                source_unit_id = "pa",
                continuations = {},
            }
            Events.fire("on_damage_prevented", payload)
            local drained = false
            Events.drain_continuations(payload.continuations, function()
                drained = true
            end, "on_damage_prevented")
            assert.is_true(drained, "the Divine Retribution reaction completed")
            assert.is_nil(State.units.pb)
            assert.are.equal(0, count_of(log.rolls, "divine_retribution"))
            assert.are.equal(12, State.units.pa.health)
            assert.is_nil(State.pending_decision, "nothing stranded in the slot")
        end
    )
end)

-- =========================================================================
describe("S76 FM -- SA-a: Overwhelm and Bombardment provoke the engaged enemies' free hits", function()
    it("SA1. Overwhelm while engaged: the engaged enemy's free hit resolves BEFORE the skill's die", function()
        card_unit("rr", "player1", { 0, 1, 0 }, RESEARCHER)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER) -- engaged (melee reach)
        card_unit("tg", "player2", { 0, 1, 4 }, RAIDER) -- the ranged target
        activate("rr")
        assert.is_truthy(Engagement.is_engaged("rr"), "fixture: rr is engaged")
        auto()
        local res = use("rr", "Overwhelm", { "tg" })
        assert.is_true(res.valid, tostring(res.reason))
        local io = index_of(log.rolls, "overwhelm")
        assert.is_truthy(io, "the skill rolled")
        assert.is_true(io > 1, "a die (the free hit) rolled before the skill's: " .. table.concat(log.rolls, ","))
        assert.are.equal(12 - 4, State.units.rr.health, "the free hit landed (hit 4)")
        assert.are.equal(12 - 3, State.units.tg.health, "then the Overwhelm hit (3)")
    end)

    it("SA2. Bombardment while engaged: the free hit first; a free-hit kill cancels with no refund", function()
        card_unit("rr", "player1", { 0, 1, 0 }, ARSONIST, 4)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        card_unit("tg", "player2", { 0, 1, 6 }, RAIDER)
        activate("rr")
        assert.is_truthy(Engagement.is_engaged("rr"), "fixture: rr is engaged")
        local ap0 = State.current_activation.ap
        auto()
        local res = use("rr", "Bombardment", { "tg" })
        assert.is_nil(State.units.rr, "the free hit (4) killed the 4-health Arsonist")
        assert.is_nil(index_of(log.rolls, "bombardment"), "the skill never rolled")
        assert.are.equal(12, State.units.tg.health)
        assert.is_true(res.valid and res.cancelled == true, "cancelled, not refused")
        if State.current_activation then
            assert.are.equal(ap0 - 1, State.current_activation.ap)
        end
    end)

    it("SA3. Bombardment NOT engaged: no free hit, one die", function()
        card_unit("rr", "player1", { 0, 1, 0 }, ARSONIST)
        card_unit("tg", "player2", { 0, 1, 6 }, RAIDER)
        activate("rr")
        auto()
        local res = use("rr", "Bombardment", { "tg" })
        assert.is_true(res.valid)
        assert.are.same({ "bombardment" }, log.rolls)
        assert.are.equal(16, State.units.rr.health)
    end)
end)
