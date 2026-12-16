-- S75 batch 1 -- the INDEPENDENT VERIFIER's gap closers. Each example below was
-- written against a full-suite wrong-value mutation that left the whole suite
-- green on a copy of the final tree; each is green on the restored tree and red
-- under its mutation (the id in the title: V-<mutation id>). Real CARD_DB rows
-- and seat paths throughout; the two SYNTHETIC examples say so in their title.
--
--   V-E4  events.lua fire_ordered, the no-continuations branch still fires
--         `opts.also` (unreachable from production today: a unit pin).
--   V-E7  the also-handlers are SORTED with the event's own (registration).
--   V-A7/A8/A9/A10/K0/X17  `source_context.attack = result` on each damage
--         context -> Distract flags the result -> the outcome is `distracted`.
--   V-A12, V-K2..K7  each emitter's own stamp (Mockery hears the graze).
--   V-C11 Combat.retaliation_range for a ranged defender (its RNG).
--   V-P1/P5 Trial of Stone reports each swing's own result; a defender gone
--         before the ally's die still reports the ally's swing.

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
local MASARIN = "Masarin Deathsinger" -- Mockery 2, Jinx 1, rng 6
local ATHAN = "Athan, Prime Decimator" -- Repelled 4, Recoil 1, rng 12
local REVENANT = "Armored Revenant" -- Cleave 1, Counterattack 1
local CUSTODIAN = "Brighthold Custodian" -- Distract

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

---Record every on_attack_outcome payload (a spy, unowned, priority 4).
local function spy_outcomes()
    local log = {}
    Events.on("on_attack_outcome", function(d)
        table.insert(log, d)
    end, { source_id = "ver_spy_outcome", priority = 4 })
    return log
end

-- ===========================================================================
describe("S75 verifier -- events.lua opts.also", function()
    it("V-E4 (SYNTHETIC events). no continuations table: the `also` events still fire, same payload", function()
        -- No production emitter reaches this branch (all nine on_attack_resolved
        -- emitters seed `continuations = {}`); pinned as a unit contract.
        local main_seen, also_seen = 0, nil
        Events.on("ver_main", function()
            main_seen = main_seen + 1
        end, { source_id = "ver_e4a" })
        Events.on("ver_also", function(p)
            also_seen = p
        end, { source_id = "ver_e4b" })
        local payload = { tag = "x" }
        Events.fire_ordered("ver_main", payload, { also = { "ver_also" } })
        assert.are.equal(1, main_seen)
        assert.are.equal(payload, also_seen, "the also event got the SAME payload")
    end)

    it(
        "V-E7. the merged outcome handlers SORT with the attack's own (registration order): Recoil before Repelled",
        function()
            -- Athan's printed order is Focused Blast, Recoil, Repelled: Recoil
            -- (on_attack_resolved) registers before Repelled (on_attack_outcome),
            -- so the one 14.4 block offers Recoil first and the default answer
            -- keeps that order. Appending the outcome handlers outside the sort
            -- would offer Repelled first.
            card_unit("at", "player1", { 0, 1, 0 }, ATHAN)
            card_unit("en", "player2", { 8, 1, 0 }, RAIDER)
            activate("at")
            local offers = {}
            State._decision_auto_resolver = function(entry)
                if entry.type == "concurrent_trigger_order" then
                    for _, o in ipairs(entry.context.options) do
                        table.insert(offers, tostring(o.label) .. "|" .. tostring(o.source_id))
                    end
                end
                return {}
            end
            die(5)
            attack("at", "en", "ranged")
            assert.are.equal(2, #offers, table.concat(offers, " ; "))
            assert.is_truthy(string.find(offers[1], "Recoil", 1, true), table.concat(offers, " ; "))
            assert.is_truthy(string.find(offers[2], "Repelled", 1, true), table.concat(offers, " ; "))
        end
    )
end)

-- ===========================================================================
-- Distract -> `distracted` on every damage context that carries the attack
-- (`source_context.attack = result`), one example per door. The board: the
-- Red Deathsinger (Mockery 2) at 0, a Blue Raider at 3, the Red Custodian
-- (Distract) at 4.6 as the target. A Distracted hit is a critical graze for
-- Mockery: Blue loses 2 echo AND Red draws.
describe("S75 verifier -- the distracted flag on each attack door", function()
    local function board(attacker_card)
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("en", "player2", { 3, 1, 0 }, attacker_card or RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, CUSTODIAN)
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        State.players.player2.echo = 5
    end
    local function distract_yes()
        State._decision_auto_resolver = function(entry)
            if entry.type == "distract" then
                return { distract = true }
            end
            return {}
        end
    end
    local function assert_distracted(log, hp0)
        assert.are.equal(1, hp0 - State.units.tg.health, "Distract: exactly 1 damage")
        assert.is_true(#log >= 1, "an outcome fired")
        assert.is_true(log[1].distracted, "the outcome reports distracted")
        assert.are.equal(3, State.players.player2.echo, "Mockery: the echo loss")
        assert.are.equal(1, #State.players.player1.hand, "Mockery: AND the draw")
    end

    it("V-A8. a free attack (Actions._resolve_free_attack)", function()
        board()
        activate("en")
        distract_yes()
        die(19)
        local log = spy_outcomes()
        local hp0 = State.units.tg.health
        local res
        Actions._resolve_free_attack("en", "tg", "melee", nil, function(r)
            res = r
        end)
        assert.is_true(res and res.valid ~= false, "resolved: " .. tostring(res and res.reason))
        assert_distracted(log, hp0)
    end)

    it("V-A10. a Fang of the Damned attack (Actions.use_fang)", function()
        board()
        State.units.en.attachments = { "Fang of the Damned" }
        activate("en")
        distract_yes()
        die(19)
        local log = spy_outcomes()
        local hp0 = State.units.tg.health
        local res
        Actions.use_fang("en", "tg", "melee", function(r)
            res = r
        end)
        assert.is_true(res and res.valid ~= false, "resolved: " .. tostring(res and res.reason))
        assert_distracted(log, hp0)
    end)

    local function granted(target)
        card_unit("x2", "player2", { 3, 1, 8 }, RAIDER)
        activate("x2")
        table.insert(State.current_activation.granted_actions, {
            unit_id = "en",
            action = "ap_action",
            ap_budget = 1,
        })
        local res
        Actions.execute_granted_ap_action("en", "attack", { target_id = target }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "the granted attack resolved: " .. tostring(res and res.reason))
    end

    it("V-A9. a granted-AP attack (Actions.execute_granted_ap_action)", function()
        board()
        distract_yes()
        die(19)
        local log = spy_outcomes()
        local hp0 = State.units.tg.health
        granted("tg")
        assert_distracted(log, hp0)
    end)

    it("V-A12. a granted-AP attack that GRAZES: Mockery's echo loss, no draw (the stamped result_type)", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER)
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        State.players.player2.echo = 5
        auto()
        die(5) -- 5 + 2 = 7 vs 12: a graze
        local log = spy_outcomes()
        granted("tg")
        assert.are.equal("graze", log[1].result_type)
        assert.are.equal(3, State.players.player2.echo)
        assert.are.equal(0, #State.players.player1.hand)
    end)

    it("V-K0. a skill attack (Wild Strike -> the shared skill-attack damage helper)", function()
        board("Bloodfrenzy Berserker")
        activate("en")
        distract_yes()
        die(19)
        local log = spy_outcomes()
        local hp0 = State.units.tg.health
        local res
        APSkills.use_skill("en", "Wild Strike", { "tg" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, "Wild Strike resolved")
        assert_distracted(log, hp0)
    end)

    it("V-A7. a hit ABSORBED by Rush of Salvation onto a Distract carrier flags distracted", function()
        -- The s55 melee geometry: A swings at D; B (the Custodian) runs to
        -- (1.2, 2.0) and absorbs the hit; B's own Distract converts it.
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 3.5, 1, 1.5 }, CUSTODIAN)
        activate("A")
        table.insert(State.players.player2.hand, "Rush of Salvation")
        State.players.player2.echo = 20
        die(19)
        local log = spy_outcomes()
        local b0, d0 = State.units.B.health, State.units.D.health
        local result
        Actions.perform_attack("A", "D", "melee", function(r)
            result = r
        end)
        State.resolve_decision({ card_name = "Rush of Salvation" })
        State.resolve_decision({ target_id = "B" })
        State.resolve_decision({ destination = { 1.2, 1, 2.0 } })
        assert.are.equal("distract", State.pending_decision and State.pending_decision.type, "B is offered Distract")
        State.resolve_decision({ distract = true })
        assert.is_table(result, "the attack completed")
        assert.are.equal(1, b0 - State.units.B.health, "the absorber took the distracted 1")
        assert.are.equal(d0, State.units.D.health)
        assert.is_true(log[1].distracted, "the outcome reports distracted")
    end)
end)

describe("S75 verifier -- Combat.retaliation_range", function()
    it("V-C11. S121: a ranged defender's reach is its MELEE reach (Masarin: 1, not its 6 RNG)", function()
        -- S121: July 2026 RB p13 "Retaliation is a melee attack that is performed as a reaction to certain actions
        -- performed by engaged enemies."; RB p27 "Retaliation: A reactive melee attack." The January ranged-defender-
        -- at-its-RNG clause has no July source.
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("rd", "player2", { 20, 1, 0 }, RAIDER)
        assert.are.equal(6, Combat.effective_stat("ms", "rng"), "PRECONDITION: Masarin's rng")
        assert.are.equal(Config.MELEE_RANGE, Combat.retaliation_range("ms"))
        assert.are.equal(Config.MELEE_RANGE, Combat.retaliation_range("rd"))
    end)
end)

-- ===========================================================================
-- Each skill-attack resolver stamps its own on_attack_resolved payload. One
-- example per resolver: an enemy skill attack that GRAZES (die 2, never a
-- natural 1) within 6" of the Red Deathsinger costs Blue echo. Real carriers.
describe("S75 verifier -- every skill-attack resolver reports its graze to Mockery", function()
    local CASES = {
        { "K2", "Smite", "Sigrith Andravos" },
        { "K3", "Onslaught", "Twinblades Skirmisher" },
        { "K4", "Sweep", "Epher, the Setting Sun", two = true },
        -- S76 AMENDED (fixer FM, ruling SA-a): the two RANGED skill attacks
        -- now provoke the engaged enemies' free hits before the roll, and `tg`
        -- (4.6) is engaged with `en` (3) -- so tg's free hit resolves an
        -- outcome FIRST. `free_hit` marks the case; the skill attack's own
        -- outcome is then the SECOND, and is the one this example pins.
        { "K5", "Overwhelm", "Reckless Researcher", free_hit = true },
        { "K6", "Bombardment", "Sek'Takar, Scarred Arsonist", free_hit = true },
    }
    for _, c in ipairs(CASES) do
        it("V-" .. c[1] .. ". " .. c[2] .. " (" .. c[3] .. ")", function()
            card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
            card_unit("en", "player2", { 3, 1, 0 }, c[3])
            card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER, 12)
            local targets = { "tg" }
            if c.two then
                card_unit("t2", "player1", { 3, 1, 1.6 }, RAIDER, 12)
                targets = { "tg", "t2" }
            end
            State.players.player1.deck = { "Healing Light", "Healing Light" }
            State.players.player1.hand = {}
            State.players.player2.echo = 5
            activate("en")
            auto()
            die(2)
            local log = spy_outcomes()
            local res
            APSkills.use_skill("en", c[2], targets, function(r)
                res = r
            end)
            assert.is_true(res and res.valid ~= false, c[2] .. " resolved: " .. tostring(res and res.reason))
            local first = 1
            if c.free_hit then
                assert.are.equal("tg", log[1].attacker_id, "the SA-a free hit resolved first")
                first = 2
            end
            assert.is_true(#log >= first, "an outcome fired")
            assert.are.equal("en", log[first].attacker_id)
            assert.is_true(State.players.player2.echo < 5, "Mockery charged Blue: " .. State.players.player2.echo)
            assert.are.equal("graze", log[first].result_type, "the outcome reports the graze")
        end)
    end

    it("V-K7. Spirit Master: the PROXY's graze (Griza, Lingering Wound + a spirit)", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("gz", "player2", { 3, 1, 3 }, "Griza, Lingering Wound")
        card_unit("px", "player2", { 3, 1, 0 }, RAIDER)
        State.units.px.spirit_type = true
        card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER, 12)
        State.players.player2.echo = 5
        activate("gz")
        auto()
        die(2)
        local log = spy_outcomes()
        local res
        APSkills.use_skill("gz", "Spirit Master", { "px", "tg" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid ~= false, "resolved: " .. tostring(res and res.reason))
        assert.is_true(State.players.player2.echo < 5, "Mockery charged Blue: " .. State.players.player2.echo)
        assert.are.equal("graze", log[1] and log[1].result_type, "the outcome reports the proxy graze")
    end)
end)

-- ===========================================================================
describe("S75 verifier -- Trial of Stone reports each swing's OWN result", function()
    -- en (Blue) and tg (Red) trade swings; the dice answer the two die_roll
    -- prompts in order (no override), so the swings can differ.
    local function board()
        card_unit("cst", "player2", { 0, 1, 12 }, RAIDER)
        card_unit("en", "player2", { 3, 1, 0 }, RAIDER)
        card_unit("tg", "player1", { 4.6, 1, 0 }, RAIDER)
        activate("cst")
        table.insert(State.players.player2.hand, "Trial of Stone")
        State.players.player2.echo = 30
        State.players.player2.deck = { "Healing Light", "Healing Light" }
        State.players.player1.deck = { "Healing Light", "Healing Light" }
    end
    local function dice(seq)
        local i = 0
        State._decision_auto_resolver = function(entry)
            if entry.type == "die_roll" then
                i = i + 1
                return seq[i]
            end
            return {}
        end
    end

    it("V-P1. the ally's HIT and the defender's GRAZE are reported as such, in that order", function()
        board()
        dice({ 15, 5 }) -- en: 15 + 2 = 17 vs 12 hit; tg: 5 + 2 = 7 graze
        local log = spy_outcomes()
        Spells.play_spell("player2", "Trial of Stone", { "en", "tg" })
        assert.are.equal(2, #log)
        assert.are.equal("en", log[1].attacker_id)
        assert.are.equal("hit", log[1].result_type)
        assert.are.equal("tg", log[2].attacker_id)
        assert.are.equal("graze", log[2].result_type)
    end)

    it(
        "V-P5. defender gone before the ally's die resolves: the swing ends as a removal does (SYNTHETIC removal)",
        function()
            board()
            local log = spy_outcomes()
            local calls = 0
            Spells.play_spell("player2", "Trial of Stone", { "en", "tg" }, function()
                calls = calls + 1
            end)
            assert.are.equal("die_roll", State.pending_decision and State.pending_decision.type, "the ally's die is up")
            -- Synthetic: the defender leaves the battlefield while the die is up.
            State.units.tg = nil
            State.resolve_decision(15)
            -- AMENDED S258 (owner, 2026-12-16): "any attack is an attack" -- the swing now goes through the
            -- shared after-roll step (Actions.roll_windows_then), which ends an attack whose target left
            -- while the die was up, as every other attack does: no result, no outcome (was: 1 outcome, the
            -- ally's swing resolved against the missing defender). The cast still ends once.
            assert.are.equal(0, #log, "no outcome for a swing whose target left")
            assert.are.equal(1, calls, "the cast ended once")
        end
    )
end)

describe("S75 verifier -- the retaliation door (Combat.resolve_retaliation's damage context)", function()
    it("V-X17. a Blue Counterattack HIT that Red's Custodian Distracts is a critical graze for Mockery", function()
        card_unit("ms", "player1", { 0, 1, 0 }, MASARIN)
        card_unit("rv", "player2", { 3, 1, 0 }, REVENANT)
        card_unit("tg", "player1", { 4.6, 1, 0 }, CUSTODIAN)
        State.players.player1.deck = { "Healing Light" }
        State.players.player1.hand = {}
        State.players.player2.echo = 5
        State._decision_auto_resolver = function(entry)
            if entry.type == "distract" then
                return { distract = true }
            end
            return {}
        end
        die(19)
        local log = spy_outcomes()
        local hp0 = State.units.tg.health
        local got
        Combat.resolve_retaliation("rv", "tg", function(r)
            got = r
        end)
        assert.is_table(got, "the retaliation swung")
        assert.are.equal("hit", got.result_type)
        assert.are.equal(1, hp0 - State.units.tg.health, "Distract: exactly 1")
        assert.is_true(log[1].retaliation)
        assert.is_true(log[1].distracted, "the outcome reports distracted")
        assert.are.equal(3, State.players.player2.echo)
        assert.are.equal(1, #State.players.player1.hand)
    end)
end)
