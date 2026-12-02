-- S75 batch 1, fixer F2: the review findings on the S75 skills, spec-first.
--
-- Delegated owner rulings (S75, autonomous mandate), recorded:
--   F2-1  ONE narrow event, `on_attack_outcome`, fires at EVERY attack
--         resolution: a unit's own attack (every on_attack_resolved emitter,
--         merged into that SAME ordered fire so section 14.4 still orders its
--         triggers against the rest), a retaliation / free hit (beside
--         on_retaliation_resolved), and the four paths that fire neither --
--         Trial of Stone (both swings), Rebounding Throw, the Divine
--         Retribution free attack, Tempest Scepter's path attacks. Payload:
--         attacker_id, target_id, attack_type, result, result_type,
--         distracted, retaliation. The four paths do NOT start firing
--         on_attack_resolved / on_retaliation_resolved (converting an emitter
--         turns every listener on). A preview never fires it. Mockery and
--         Repelled listen to it; Repelled stays "the bearer's own ranged
--         attacks only, a retaliation never pushes".
--   F2-2  A triggered melee retaliation (kind "retaliation": Counterattack,
--         Riposte, ...) re-checks the queue-time reach when it RESOLVES. If
--         the section 14.4 order pushed the provoker out of it first, the
--         retaliation does not happen, with one chat line. The engagement
--         free hits (kind "free_hit") resolve immediately and are unchanged.
--   F2-3  Mockery treats a Distracted hit as a critical graze (the echo loss
--         AND the draw), read off `result.distracted`, which Distract sets;
--         `result_type` is unchanged. Clean Strike never undoes Distract.
--   F2-5  A Clean Strike natural 1 is a graze, so Thunderous Devastation
--         upgrades it to a hit.
--   F2-6  Triumphant does not count a unit whose own defeat is unwinding.
--   F2-9  Under Entrap the Mind, Reap pays the controlling seat and Arcane
--         Precision reads the controller's discard (both follow the unit's
--         current owner) -- recorded as code comments, no example.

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
local BOAR = "Cursehost Boar" -- Death Throes 3
local MAGNIFIER = "Myrkosian Magnifier" -- Arcane Precision 1 + Clean Strike 1
local CUSTODIAN = "Brighthold Custodian" -- Distract
local IRYNIA = "Irynia and Aratan" -- Aura of Swarm 1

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

---Record every on_attack_outcome payload (a spy, unowned, priority 4).
local function spy_outcomes()
    local log = {}
    Events.on("on_attack_outcome", function(d)
        table.insert(log, d)
    end, { source_id = "f2_spy_outcome", priority = 4 })
    return log
end

---Capture chat lines.
local function capture_chat()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function any_line(lines, needle)
    for _, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            return true
        end
    end
    return false
end

-- ===========================================================================
describe("S75 F2-1 -- on_attack_outcome fires on the paths that fire neither attack event", function()
    it("MO-TRIAL. an enemy Trial of Stone swing that GRAZES within 6 of the Deathsinger costs 2 echo", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("cst", "player2", { 0, 1, 12 }, RAIDER)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER)
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        activate("cst")
        table.insert(State.players.player2.hand, "Trial of Stone")
        State.players.player2.echo = 30
        State.players.player2.deck = { "Healing Light", "Healing Light" }
        auto()
        die(5) -- 5 + 2 = 7 vs 12: both swings graze
        local log = spy_outcomes()
        local tg0, en0 = State.units.tg.health, State.units.en.health
        Spells.play_spell("player2", "Trial of Stone", { "en", "tg" })
        assert.are.equal(tg0 - 2, State.units.tg.health, "the ally's graze landed")
        assert.are.equal(en0 - 2, State.units.en.health, "the defender's graze landed")
        local cost = CARD_DB["Trial of Stone"].echo_cost
        -- en (Blue) grazed within 6" of the Red Deathsinger: Blue loses 2.
        -- tg's graze is Red's own unit -- not an enemy of the bearer.
        assert.are.equal(30 - cost - 2, State.players.player2.echo)
        assert.are.equal(0, #State.players.player1.hand, "a plain graze draws nothing")
        assert.are.equal(2, #log, "one outcome per swing")
        assert.are.equal("en", log[1].attacker_id)
        assert.are.equal("tg", log[1].target_id)
        assert.are.equal("melee", log[1].attack_type)
        assert.are.equal("graze", log[1].result_type)
        assert.is_false(log[1].retaliation)
        assert.is_false(log[1].distracted)
        assert.are.equal("tg", log[2].attacker_id)
        assert.are.equal("en", log[2].target_id)
    end)

    it("RP-THROW. Rebounding Throw makes Athan resolve a ranged attack: Repelled pushes 4 away", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("cst", "player1", { 0, 1, -12 }, RAIDER)
        card_unit("en", "player2", { 5, 1, 0 }, RAIDER)
        equip("at", MAGNIFIER)
        activate("cst")
        table.insert(State.players.player1.hand, "Rebounding Throw")
        State.players.player1.echo = 30
        auto()
        die(15)
        local log = spy_outcomes()
        local en0 = State.units.en.health
        Spells.play_spell("player1", "Rebounding Throw", { "at", "en", MAGNIFIER })
        assert.is_true(State.units.en.health < en0, "the throw landed")
        assert.are.equal(-4, pos_x("at"), "pushed the full 4 inches away from the defender")
        assert.are.equal(1, #log)
        assert.are.equal("ranged", log[1].attack_type)
        assert.are.equal("at", log[1].attacker_id)
    end)

    it("RP-TEMPEST. Athan's Tempest Scepter path attack is a ranged attack too: two pushes", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("mid", "player2", { 4, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER)
        equip("at", "Tempest Scepter")
        activate("at")
        auto()
        die(15)
        local log = spy_outcomes()
        local mid0 = State.units.mid.health
        local pushes = 0
        Events.on("on_move_resolved", function(d)
            if d.unit_id == "at" then
                pushes = pushes + 1
            end
        end, { source_id = "f2_moves" })
        attack("at", "en", "ranged")
        assert.is_true(State.units.mid.health < mid0, "the path attack landed")
        assert.are.equal(2, pushes, "the main attack AND the path attack each push")
        assert.are.equal(2, #log, "one outcome per resolved attack")
        assert.are.equal("en", log[1].target_id)
        assert.are.equal("mid", log[2].target_id)
        assert.is_true(pos_x("at") <= -8 + 0.001, "two 4-inch pushes: " .. tostring(pos_x("at")))
    end)

    it("DR. the Divine Retribution free attack resolves an outcome (an enemy graze costs Mockery echo)", function()
        Legacies.register("player2", "Divine Retribution")
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("dr", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("pa", "player1", { 4.6, 1, 0 }, RAIDER)
        State.players.player2.echo = 5
        State._decision_auto_resolver = function(entry)
            if entry.type == "divine_retribution" then
                return { attack = true }
            end
            return {}
        end
        die(5) -- 5 + 2 = 7 vs 12: a graze
        local log = spy_outcomes()
        local pa0 = State.units.pa.health
        Events.fire("on_damage_prevented", {
            target_id = "dr",
            original_amount = 4,
            source = "attack",
            source_unit_id = "pa",
        })
        assert.are.equal(pa0 - 2, State.units.pa.health, "the free attack grazed")
        assert.are.equal(1, #log)
        assert.are.equal("dr", log[1].attacker_id)
        assert.are.equal("pa", log[1].target_id)
        assert.is_false(log[1].retaliation, "Divine Retribution is an attack, not a retaliation")
        assert.are.equal(3, State.players.player2.echo, "Mockery: Blue's graze within 6 costs 2")
    end)

    it("a preview never fires it; a normal attack fires it ONCE; a retaliation fires it marked", function()
        card_unit("at", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT)
        local log = spy_outcomes()
        Combat.preview_attack("at", "rv", "melee", 5)
        assert.are.equal(0, #log, "a preview is not a resolution")
        activate("at")
        auto()
        die(15) -- a hit: Counterattack answers hits
        attack("at", "rv")
        -- at's hit, then Revenant's Counterattack.
        assert.are.equal(2, #log)
        assert.are.equal("at", log[1].attacker_id)
        assert.is_false(log[1].retaliation)
        assert.are.equal("rv", log[2].attacker_id)
        assert.is_true(log[2].retaliation)
        assert.are.equal("melee", log[2].attack_type)
    end)

    -- The merged emitters each pass `also`: one example per door, so dropping
    -- it from any one of them goes red (a Blue critical graze within 6 of the
    -- Red Deathsinger costs 2 echo AND draws Red a card).
    local function mockery_board(attacker_card)
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("en", "player2", { 3, 1, 0 }, attacker_card or RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER)
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        State.players.player2.echo = 5
    end
    local function assert_mockery_crit(log)
        assert.are.equal(3, State.players.player2.echo, "the echo loss")
        assert.are.equal(1, #State.players.player1.hand, "the draw")
        assert.are.equal("en", log[1].attacker_id)
        assert.are.equal("crit_graze", log[1].result_type)
    end

    it("SK. a skill attack (Wild Strike, Actions.attack_resolved_opts) fires it", function()
        mockery_board("Bloodfrenzy Berserker")
        activate("en")
        auto()
        die(1)
        local log = spy_outcomes()
        local res
        APSkills.use_skill("en", "Wild Strike", { "tg" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "Wild Strike resolved")
        assert_mockery_crit(log)
    end)

    it("FREE. a free attack (Actions._resolve_free_attack) fires it", function()
        mockery_board()
        activate("en")
        auto()
        die(1)
        local log = spy_outcomes()
        local res
        Actions._resolve_free_attack("en", "tg", "melee", nil, function(r)
            res = r
        end)
        assert.is_true(res and res.valid ~= false, "the free attack resolved: " .. tostring(res and res.reason))
        assert_mockery_crit(log)
    end)

    it("FANG. a Fang of the Damned attack (Actions.use_fang) fires it", function()
        mockery_board()
        State.units.en.attachments = { "Fang of the Damned" }
        activate("en")
        auto()
        die(1)
        local log = spy_outcomes()
        local res
        Actions.use_fang("en", "tg", "melee", function(r)
            res = r
        end)
        assert.is_true(res and res.valid ~= false, "Fang resolved: " .. tostring(res and res.reason))
        assert_mockery_crit(log)
    end)

    it("Repelled never pushes on a retaliation, even one reported as ranged", function()
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("en", "player2", { 8, 1, 0 }, RAIDER)
        Events.fire("on_attack_outcome", {
            attacker_id = "at",
            target_id = "en",
            attack_type = "ranged",
            result = { result_type = "hit" },
            result_type = "hit",
            distracted = false,
            retaliation = true,
        })
        assert.are.equal(0, pos_x("at"))
        Events.fire("on_attack_outcome", {
            attacker_id = "at",
            target_id = "en",
            attack_type = "ranged",
            result = { result_type = "hit" },
            result_type = "hit",
            distracted = false,
            retaliation = false,
        })
        assert.are.equal(-4, pos_x("at"), "control: the same payload as its own attack pushes")
    end)
end)

-- ===========================================================================
describe("S75 F2-2 -- a triggered retaliation re-checks reach when it resolves", function()
    -- Athan shoots the ADJACENT Revenant: the engaged free hit first (it
    -- resolves immediately), then Repelled's push and the Counterattack are
    -- two owned triggers of different seats -- the initiative seat goes first.
    local function run(initiative)
        card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT)
        State.initiative = initiative
        State.bot_players = { player1 = true, player2 = true }
        activate("at")
        auto()
        local lines = capture_chat()
        local calls = {}
        local real = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(rid, tid, cb, kind)
            local rec = { kind = kind }
            table.insert(calls, rec)
            return real(rid, tid, function(result)
                rec.result = result
                if cb then
                    cb(result)
                end
            end, kind)
        end
        die(15)
        attack("at", "rv", "ranged")
        Combat.resolve_retaliation = real
        return calls, lines
    end

    it("RP-CTR1. Red (Athan) first: the push takes Athan out of reach -- the Counterattack fizzles", function()
        local calls, lines = run("player1")
        assert.are.equal(2, #calls)
        assert.are.equal("free_hit", calls[1].kind)
        assert.is_truthy(calls[1].result, "the free hit swung")
        assert.are.equal("retaliation", calls[2].kind)
        assert.is_nil(calls[2].result, "the Counterattack did not happen")
        assert.are.equal(-4, pos_x("at"))
        assert.are.equal(
            12 - calls[1].result.damage - 1,
            State.units.at.health,
            "only the free hit (and Recoil 1) landed"
        )
        assert.is_true(any_line(lines, "out of reach"), "one chat line says why")
    end)

    it("RP-CTR2. Blue (Revenant) first: the Counterattack lands, then the push", function()
        local calls = run("player2")
        assert.are.equal(2, #calls)
        assert.is_truthy(calls[2].result, "the Counterattack swung")
        assert.are.equal(-4, pos_x("at"))
        assert.are.equal(
            12 - calls[1].result.damage - calls[2].result.damage - 1,
            State.units.at.health,
            "both swings and Recoil 1"
        )
    end)

    it("a retaliation still in reach at resolution swings (no displacement, Counterattack alone)", function()
        card_unit("at", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT)
        activate("at")
        auto()
        die(15) -- a hit: Counterattack answers hits
        local hp0 = State.units.at.health
        attack("at", "rv")
        assert.is_true(State.units.at.health < hp0, "the Counterattack landed")
    end)
end)

-- ===========================================================================
describe("S75 F2-3 -- Mockery and Distract", function()
    it("MO-DISTRACT. an enemy hit converted by Distract is a critical graze for Mockery", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, CUSTODIAN)
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        State.players.player2.echo = 5
        activate("en")
        State._decision_auto_resolver = function(entry)
            if entry.type == "distract" then
                return { distract = true }
            end
            return {}
        end
        die(19)
        local log = spy_outcomes()
        local hp0 = State.units.tg.health
        local res = attack("en", "tg", "melee")
        assert.are.equal("hit", res.result_type, "result_type is untouched")
        assert.are.equal(1, hp0 - State.units.tg.health, "Distract: exactly 1 damage")
        assert.are.equal(3, State.players.player2.echo, "the echo loss")
        assert.are.equal(1, #State.players.player1.hand, "AND the draw")
        assert.is_true(log[1].distracted)
        assert.are.equal("hit", log[1].result_type)
    end)

    it("control: the same hit NOT distracted costs Mockery nothing", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, CUSTODIAN)
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        State.players.player2.echo = 5
        activate("en")
        State._decision_auto_resolver = function(entry)
            if entry.type == "distract" then
                return { distract = false }
            end
            return {}
        end
        die(19)
        attack("en", "tg", "melee")
        assert.are.equal(5, State.players.player2.echo)
        assert.are.equal(0, #State.players.player1.hand)
    end)

    it("CS-DISTRACT. Clean Strike never undoes Distract: a distracted hit deals 1", function()
        card_unit("cs", "player2", { 3, 1, 0 }, RAIDER)
        equip("cs", MAGNIFIER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, CUSTODIAN)
        activate("cs")
        State._decision_auto_resolver = function(entry)
            if entry.type == "distract" then
                return { distract = true }
            end
            return {}
        end
        die(19)
        local hp0 = State.units.tg.health
        local res = attack("cs", "tg", "melee")
        assert.are.equal("hit", res.result_type)
        assert.are.equal(1, hp0 - State.units.tg.health)
    end)
end)

-- ===========================================================================
describe("S75 F2-4 -- Aura of Swarm is rim-to-rim with the real Bridge", function()
    -- Bridge is loaded: Movement.is_within -> Bridge.within_rim, and a
    -- standee-less unit's base radius is the 0.75" fallback, so rim = centre
    -- - 1.5. Irynia 7.4" centre-to-centre from a1 is 5.9" rim-to-rim: within
    -- 6. A centre-distance reading would call it out of range.
    local function board(d)
        card_unit("a1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("a2", "player1", { 1.6, 1, 1.6 }, RAIDER)
        card_unit("ia", "player1", { -d, 1, 0 }, IRYNIA)
        Engagement.update()
    end
    local function swing()
        return Combat.effective_stat("a1", "pow_mod", { attack_type = "melee", attacker_id = "a1", defender_id = "en" })
    end

    it("AS-RIM. 7.4 centre (5.9 rim) grants; 7.6 centre (6.1 rim) does not", function()
        assert.is_true(Bridge.within_rim ~= nil, "the real Bridge is loaded")
        board(7.4)
        assert.are.equal(5.9, math.floor(Bridge.rim_distance_inches("ia", "a1") * 10 + 0.5) / 10)
        assert.are.equal(1, swing(), "rim 5.9 is within 6")
        reset_all()
        board(7.6)
        assert.are.equal(0, swing(), "rim 6.1 is not")
    end)
end)

-- ===========================================================================
describe("S75 F2-5 -- Thunderous Devastation on a Clean Strike natural 1", function()
    local function run(with_magnifier)
        card_unit("cs", "player1", { 0, 1, 0 }, RAIDER)
        if with_magnifier then
            equip("cs", MAGNIFIER)
        end
        card_unit("tg", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("cs")
        table.insert(State.players.player1.hand, "Thunderous Devastation")
        State.players.player1.echo = 30
        auto()
        Spells.play_spell("player1", "Thunderous Devastation", { "cs" })
        die(1)
        local hp0 = State.units.tg.health
        local res = attack("cs", "tg")
        return res, hp0 - State.units.tg.health
    end

    it("TD-CS. the converted graze is upgraded to a hit, per the card", function()
        local res, dmg = run(true)
        assert.are.equal("hit", res.result_type)
        assert.are.equal(4, dmg, "Raider POW 4 on a hit")
    end)

    -- S126: AMENDED BY THE JULY 2026 FAQ p24, THUNDEROUS DEVASTATION: "Q: Does
    -- this spell turn a critical graze into a hit? A: Yes." (overrides R3.2's
    -- "a natural crit_graze uses it up with no upgrade").
    it("without Clean Strike the natural 1 is a critical graze, which TD ALSO upgrades to a hit", function()
        local res, dmg = run(false)
        assert.are.equal("hit", res.result_type)
        assert.are.equal(4, dmg, "Raider POW 4 on a hit")
    end)
end)

-- ===========================================================================
describe("S75 F2-6 -- Triumphant does not count a unit whose defeat is unwinding", function()
    it("TR-DEF. a unit mid-defeat (still in State.units, _defeating) is not counted", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, 10)
        card_unit("vi", "player2", { 2, 1, 0 }, RAIDER, 1)
        card_unit("ok", "player1", { 0, 1, -3 }, RAIDER)
        card_unit("dy", "player2", { 0, 1, 3 }, RAIDER, 1)
        -- dy's own defeat is unwinding (two units defeated together): it is
        -- still in State.units and leaving.
        State.units.dy._defeating = true
        activate("ch")
        auto()
        die(20)
        attack("ch", "vi")
        assert.is_nil(State.units.vi)
        assert.are.equal(11, State.units.ch.health, "counts ok only: +1")
    end)
end)

-- ===========================================================================
describe("S75 F2-7 -- the revR2 probes, lifted", function()
    it("P-MO-l. a graze that DEFEATS the Mockery bearer triggers nothing and throws nothing", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN, 1)
        card_unit("en", "player2", { 2, 1, 0 }, RAIDER)
        State.players.player1.echo = 5
        State.players.player2.echo = 5
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        activate("en")
        auto()
        die(5) -- 5 + 2 = 7 vs Masarin DEF -> a graze (2) on a 1-HP bearer
        local res = attack("en", "ms")
        assert.are.equal("graze", res.result_type)
        assert.is_nil(State.units.ms, "the graze killed the bearer")
        assert.are.equal(5, State.players.player2.echo, "a dead bearer's Mockery does not fire")
    end)

    it("P-TR-e. a Triumphant that would count nobody queues nothing beside a Death Throes", function()
        card_unit("ch", "player1", { 0, 1, 0 }, CHAMPION, 16)
        card_unit("vi", "player2", { 2, 1, 0 }, BOAR, 1)
        activate("ch")
        local seen = {}
        auto(seen)
        die(20)
        attack("ch", "vi")
        assert.is_nil(State.units.vi)
        assert.are.equal(0, count_of(seen, "concurrent_trigger_side"), table.concat(seen, ","))
        assert.are.equal(0, count_of(seen, "concurrent_trigger_order"), table.concat(seen, ","))
    end)
end)

-- ===========================================================================
describe("S75 F2-8 -- Mockery's chat line", function()
    it("names the def's range and the echo ACTUALLY lost (the floor)", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER)
        State.players.player2.echo = 1
        activate("en")
        auto()
        die(5)
        local lines = capture_chat()
        attack("en", "tg")
        assert.are.equal(0, State.players.player2.echo)
        assert.is_true(any_line(lines, "loses 1 echo"), table.concat(lines, "\n"))
        assert.is_false(any_line(lines, "loses 2 echo"))
        assert.is_true(any_line(lines, 'within 6"'))
    end)

    it("the range in the line is the def's, not a literal 6", function()
        local def = Templates.DEFINITIONS["Mockery"]
        local saved = def.range
        def.range = 8
        local ok, err = pcall(function()
            card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
            card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
            card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER)
            State.players.player2.echo = 5
            activate("en")
            auto()
            die(5)
            local lines = capture_chat()
            attack("en", "tg")
            assert.is_true(any_line(lines, 'within 8"'), table.concat(lines, "\n"))
        end)
        def.range = saved
        assert(ok, err)
    end)
end)
