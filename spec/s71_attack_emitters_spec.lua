-- S71 / register D-22: the eight unconverted on_attack_resolved emitters get
-- the S66 drain (the Fang shape).
--
-- WHAT WAS WRONG. Seven skill-attack resolvers (Wild Strike, Smite, Onslaught,
-- Sweep, Overwhelm, Bombardment, Spirit Master) and the granted-AP attack
-- (Adrenaline Rush / Unstoppable Rush / Last Wail) fired on_attack_resolved with
-- a plain Events.fire and no `retaliators` / `continuations`. Counterattack /
-- Riposte queued onto a list nobody read back (no retaliation, ever);
-- Devastate / Rend / Recoil took their sync fallback (no Persist / Protection
-- against the bonus damage); Pull raised its prompt inline and the emitter's
-- callback raised the next prompt over it; no section 14.4 order was offered;
-- and `melee_hits` / `hits_scored_against` were counted only in perform_attack,
-- so Rend could never fire from a skill attack.
--
-- WHAT THIS PINS. E1-E8 a Counterattack through each emitter; E9 Riposte;
-- E10 Devastate through apply_damage's continuations (Persist); E11 Pull not
-- clobbered; E12/E13 the side prompt; E14/E15 Onslaught's sequencing; E16/E17
-- Rend counted; E18 the range gate; E19 the one-shot terminal; E20 the fence;
-- E21 Actions.note_hit.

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
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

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
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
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
    _tts_mock.restore()
end)

local STATS = { acc = 5, pow = "7/3", rng = 0, spd = 5, def = 12, hp = 20 }

local function unit(id, owner, opts)
    opts = opts or {}
    local stats = {}
    for k, v in pairs(STATS) do
        stats[k] = v
    end
    for k, v in pairs(opts.stats or {}) do
        stats[k] = v
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        skills = opts.skills or {},
        attachments = {},
        stats = stats,
        max_health = opts.max_health or 20,
        health = opts.health or opts.max_health or 20,
        card_name = opts.card_name,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activation(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Actions.begin_activation(uid)
end

---Count on_retaliation_resolved fires (a swing that really resolved).
local function swing_spy()
    local s = { n = 0, by = {} }
    Events.on("on_retaliation_resolved", function(data)
        s.n = s.n + 1
        table.insert(s.by, data.retaliator_id .. ">" .. data.target_id)
    end, { source_id = "s71_spy_ret" })
    return s
end

---An auto-resolver that answers dice from `dice` (then `default_die`), the
---side prompt with `side`, Persist with yes, everything else with {} -- and
---logs every decision it was handed.
local function driver(opts)
    opts = opts or {}
    local log = {}
    local i = 0
    State._decision_auto_resolver = function(entry)
        table.insert(log, entry)
        if entry.type == "die_roll" then
            i = i + 1
            local d = opts.dice and opts.dice[i]
            return d or opts.default_die or 20
        end
        if entry.type == "concurrent_trigger_side" then
            return opts.side
        end
        if entry.type == "persist" then
            return { persist = true }
        end
        return {}
    end
    return log
end

---S289 (December 2026 FAQ, ATTACK p12): Devastate and Rend are part of the attack's damage now
---(Templates.attack_riders), no longer an on_attack_resolved trigger. The section 14.4 merge examples below used
---Devastate as the attacker's owned trigger; this stand-in is that trigger as it was (an owned, priority-3
---on_attack_resolved handler that queues `amount` damage on the defender on a critical hit), so the merge machinery
---they pin keeps its cover.
local function spec_rider(uid, amount)
    local owner = State.units[uid] and State.units[uid].owner
    Events.on("on_attack_resolved", function(data)
        if data.attacker_id ~= uid or not (data.result and data.result.result_type == "crit_hit") then
            return
        end
        local tid = data.target_id
        if type(data.continuations) ~= "table" or not State.units[tid] then
            return
        end
        table.insert(data.continuations, function(done)
            Combat.apply_damage(tid, amount, { source_unit_id = uid }, function()
                if State.units[tid] and Combat.check_defeat(tid) then
                    Combat.process_defeat(tid, uid, done)
                else
                    done()
                end
            end)
        end)
    end, { source_id = "s71_spec_rider:" .. uid, owner = owner, priority = 3, description = "Spec rider" })
end

local function of_type(log, t)
    local out = {}
    for _, e in ipairs(log) do
        if e.type == t then
            table.insert(out, e)
        end
    end
    return out
end

local function source(rel)
    local f = assert(io.open(rel, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

-- The Counterattack bearer every E1-E8 example attacks: melee-only, 40 HP so
-- no single crit kills it.
local function bearer(pos, skill)
    return unit("A", "player2", {
        position = pos or { 1, 1, 0 },
        skills = { { name = skill or "Counterattack", level = 1 } },
        stats = { acc = 4, pow = "5/3", def = 16 },
        max_health = 40,
    })
end

describe("S71 D-22 -- the eight on_attack_resolved emitters drain", function()
    describe("E1-E8. a Counterattack bearer retaliates through each emitter", function()
        local function crits()
            Combat._die_override = 20
            Combat._die_override_persist = true
        end

        it("E1. Wild Strike", function()
            unit("T", "player1", { skills = { { name = "Wild Strike", level = 1 } } })
            bearer()
            activation("T")
            crits()
            local s = swing_spy()
            local res
            APSkills.use_skill("T", "Wild Strike", { "A" }, function(r)
                res = r
            end)
            assert.is_true(res and res.valid, "the skill resolved")
            assert.are.equal(1, s.n, "the Counterattack swung")
            assert.are.equal(12, State.units.T.health, "20 - the 5+3 crit retaliation")
        end)

        it("E2. Smite", function()
            unit("T", "player1", { skills = { { name = "Smite", level = 1 } } })
            bearer()
            activation("T")
            crits()
            local s = swing_spy()
            APSkills.use_skill("T", "Smite", { "A" }, function() end)
            assert.are.equal(1, s.n)
            assert.are.equal(12, State.units.T.health)
        end)

        it("E3. Onslaught", function()
            unit("T", "player1", { skills = { { name = "Onslaught", level = 1 } } })
            bearer()
            activation("T")
            crits()
            local s = swing_spy()
            APSkills.use_skill("T", "Onslaught", { "A" }, function() end)
            assert.are.equal(1, s.n)
            assert.are.equal(12, State.units.T.health)
        end)

        it("E4. Sweep (the bearer is the first of the two targets)", function()
            unit("T", "player1", { skills = { { name = "Sweep", level = 1 } } })
            bearer()
            unit("B", "player2", { position = { -1, 1, 0 }, max_health = 40 })
            activation("T")
            crits()
            local s = swing_spy()
            local res
            APSkills.use_skill("T", "Sweep", { "A", "B" }, function(r)
                res = r
            end)
            assert.are.equal(2, #res.attacks, "both attacks resolved")
            assert.are.equal(1, s.n)
            assert.are.equal(12, State.units.T.health)
        end)

        it("E5. Overwhelm (ranged, the bearer within its 1-inch reach)", function()
            unit("T", "player1", { skills = { { name = "Overwhelm", level = 1 } }, stats = { rng = 8 } })
            bearer()
            activation("T")
            crits()
            local s = swing_spy()
            APSkills.use_skill("T", "Overwhelm", { "A" }, function() end)
            -- S76 AMENDED (fixer FM, ruling SA-a): a ranged skill attack by an
            -- ENGAGED unit now provokes the engaged enemies' free hits before
            -- the roll -- and a melee Counterattack bearer within its 1-inch
            -- reach is, by construction, engaged with the attacker. So A swings
            -- twice: the SA-a free hit, then the Counterattack this example
            -- pins (both fire on_retaliation_resolved). Each is a 5+3 crit.
            assert.are.equal(2, s.n, "the SA-a free hit + the Counterattack")
            assert.are.same({ "A>T", "A>T" }, s.by)
            assert.are.equal(20 - 8 - 8, State.units.T.health)
        end)

        it("E6. Bombardment (ranged, the bearer within its 1-inch reach)", function()
            unit("T", "player1", { skills = { { name = "Bombardment", level = 1 } }, stats = { rng = 8 } })
            bearer()
            activation("T")
            crits()
            local s = swing_spy()
            APSkills.use_skill("T", "Bombardment", { "A" }, function() end)
            -- S132: the splash is now a trigger of the hit (July 2026 FAQ p33,
            -- BOMBARDMENT + PULL: "does its owner choose in which order both
            -- abilities resolve? A: Yes."), so the splash (T's seat) and the
            -- Counterattack (A's seat) are concurrent: rulebook 14.4 "Different
            -- owners -> initiative player chooses WHICH PLAYER resolves ALL their
            -- effects first." The initiative seat puts the splash first, as before.
            assert.are.equal("concurrent_trigger_side", State.pending_decision and State.pending_decision.type)
            State.resolve_decision("player1")
            -- S76 AMENDED (fixer FM, ruling SA-a): the SA-a free hit first (see
            -- E5), then the Counterattack this example pins.
            assert.are.equal(2, s.n, "the SA-a free hit + the Counterattack")
            -- the splash (3) also lands on T, within 3" of the defender
            assert.are.equal(1, State.units.T.health, "20 - 8 free hit - 3 splash - 8 retaliation")
        end)

        it("E7. Spirit Master (the PROXY takes the retaliation)", function()
            unit("M", "player1", { position = { -3, 1, 0 }, skills = { { name = "Spirit Master", level = 1 } } })
            unit("P", "player1", { position = { 0, 1, 0 } })
            State.units.P.spirit_type = true
            bearer()
            activation("M")
            crits()
            local s = swing_spy()
            local res
            APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
                res = r
            end)
            assert.is_true(res and res.valid, "the proxy attack resolved: " .. tostring(res and res.reason))
            assert.are.equal(1, s.n)
            assert.are.same({ "A>P" }, s.by)
            assert.are.equal(12, State.units.P.health)
            assert.are.equal(20, State.units.M.health)
        end)

        it("E8. the granted-AP attack (Adrenaline Rush / Unstoppable Rush / Last Wail)", function()
            unit("X", "player1", { position = { -6, 1, 0 } })
            unit("G", "player1", { position = { 0, 1, 0 } })
            bearer()
            activation("X")
            table.insert(State.current_activation.granted_actions, {
                unit_id = "G",
                action = "ap_action",
                ap_budget = 1,
            })
            crits()
            local s = swing_spy()
            local res
            Actions.execute_granted_ap_action("G", "attack", { target_id = "A" }, function(r)
                res = r
            end)
            assert.is_true(res and res.valid, "the granted attack resolved: " .. tostring(res and res.reason))
            assert.are.equal(1, s.n)
            assert.are.equal(12, State.units.G.health)
        end)
    end)

    it("E9. Riposte answers a Wild Strike graze", function()
        unit("T", "player1", { skills = { { name = "Wild Strike", level = 1 } } })
        bearer(nil, "Riposte")
        activation("T")
        -- attack die 2: 2 + (5 - 2) = 5 vs 16 -> graze; the retaliation die 20 -> crit
        local log = driver({ dice = { 2, 20 } })
        local s = swing_spy()
        APSkills.use_skill("T", "Wild Strike", { "A" }, function() end)
        assert.are.equal(1, #of_type(log, "retaliation_offer"), "the Riposte bearer was offered the swing")
        assert.are.equal(1, s.n)
        assert.are.equal(12, State.units.T.health)
    end)

    it("E10. Devastate's bonus through Smite runs through apply_damage's continuations (Persist answers)", function()
        unit("T", "player1", { skills = { { name = "Smite", level = 1 }, { name = "Devastate", level = 3 } } })
        -- Smite crit: 7 + 3 + 5 = 15 -> 16 HP leaves 1; Devastate's 3 is lethal
        unit("A", "player2", {
            position = { 1, 1, 0 },
            skills = { { name = "Persist", level = 1 } },
            stats = { def = 16 },
            max_health = 30,
            health = 16,
        })
        activation("T")
        local log = driver({ default_die = 20 })
        APSkills.use_skill("T", "Smite", { "A" }, function() end)
        assert.are.equal(1, #of_type(log, "persist"), "the Persist prompt was raised for Devastate's bonus")
        assert.is_truthy(State.units.A, "the bearer survived")
        assert.are.equal(1, State.units.A.health)
    end)

    it("E11. Pull's prompt raised by an Overwhelm hit is not clobbered by the resolver's callback", function()
        unit("T", "player1", {
            skills = { { name = "Overwhelm", level = 1 }, { name = "Pull", level = 3 } },
            stats = { rng = 8 },
        })
        unit("A", "player2", { position = { 5, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local calls = 0
        APSkills.use_skill("T", "Overwhelm", { "A" }, function()
            calls = calls + 1
            -- stands in for the action menu the real caller raises next
            State.set_pending_decision({ type = "s71_next_prompt", player_key = "player1", callback = function() end })
        end)
        assert.is_truthy(State.pending_decision, "a prompt is live")
        assert.are.equal("pull_decision", State.pending_decision.type, "the Pull prompt is the live one")
        assert.are.equal(0, calls, "the callback waits for the Pull")
        State.resolve_decision(0)
        assert.are.equal(1, calls, "the callback ran once, after the Pull")
        assert.are.equal("s71_next_prompt", State.pending_decision and State.pending_decision.type)
    end)

    -- S289: the attacker's owned trigger is the spec rider (Devastate as it was; see spec_rider).
    describe("E12-E13. an attacker's owned trigger vs Counterattack (defender) through Wild Strike", function()
        local function setup()
            unit("T", "player1", {
                skills = { { name = "Wild Strike", level = 1 } },
                card_name = "Thundersteps",
            })
            spec_rider("T", 3)
            -- Wild Strike crit: 7 + 3 + 2 = 12 -> 15 HP leaves 3; Devastate's 3 kills
            unit("A", "player2", {
                position = { 1, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                stats = { acc = 4, pow = "5/3", def = 16 },
                max_health = 30,
                health = 15,
                card_name = "Auric Evenhand",
            })
            activation("T")
            Combat._die_override = 20
            Combat._die_override_persist = true
        end

        it("E12. ONE side prompt at the initiative seat; mine first kills before the swing", function()
            setup()
            local log = driver({ side = "player1" })
            local s = swing_spy()
            local calls = 0
            APSkills.use_skill("T", "Wild Strike", { "A" }, function()
                calls = calls + 1
            end)
            local sides = of_type(log, "concurrent_trigger_side")
            assert.are.equal(1, #sides, "one side prompt")
            assert.are.equal("player1", sides[1].player_key)
            assert.are.equal("on_attack_resolved", sides[1].context.event)
            assert.is_nil(State.units.A, "Devastate killed the defender first")
            assert.are.equal(0, s.n, "no swing from a dead defender")
            assert.are.equal(20, State.units.T.health)
            assert.are.equal(1, calls)
        end)

        it("E13. theirs first: the retaliation lands, then Devastate kills", function()
            setup()
            driver({ side = "player2" })
            local s = swing_spy()
            APSkills.use_skill("T", "Wild Strike", { "A" }, function() end)
            assert.are.equal(1, s.n, "the retaliation swung")
            assert.are.equal(12, State.units.T.health)
            assert.is_nil(State.units.A, "then Devastate killed the defender")
        end)
    end)

    it("E14. Onslaught: attack 2's die is rolled only after attack 1's retaliation resolved", function()
        unit("T", "player1", { skills = { { name = "Onslaught", level = 1 } }, max_health = 40 })
        bearer()
        activation("T")
        local log = driver({ default_die = 20 })
        APSkills.use_skill("T", "Onslaught", { "A", "A" }, function() end)
        local seq = {}
        for _, e in ipairs(log) do
            if e.type == "die_roll" then
                table.insert(seq, e.player_key .. ":" .. tostring(e.context and e.context.reason))
            end
        end
        assert.are.same({
            "player1:onslaught",
            "player2:retaliation",
            "player1:onslaught",
            "player2:retaliation",
        }, seq)
    end)

    it("E15. a retaliation that kills the Onslaught attacker after attack 1 ends the loop", function()
        unit("T", "player1", { skills = { { name = "Onslaught", level = 1 } }, health = 1 })
        bearer()
        activation("T")
        local log = driver({ default_die = 20 })
        local calls, res = 0, nil
        APSkills.use_skill("T", "Onslaught", { "A", "A", "A" }, function(r)
            calls = calls + 1
            res = r
        end)
        assert.is_nil(State.units.T, "the retaliation killed the attacker")
        assert.are.equal(1, calls, "the callback ran once")
        assert.are.equal(1, #res.attacks)
        local onslaught_dice = 0
        for _, e in ipairs(of_type(log, "die_roll")) do
            if e.context and e.context.reason == "onslaught" then
                onslaught_dice = onslaught_dice + 1
            end
        end
        assert.are.equal(1, onslaught_dice, "no second Onslaught die")
    end)

    it("E16. Rend 3 fires on Onslaught's second hit against the same target", function()
        unit("T", "player1", { skills = { { name = "Onslaught", level = 1 }, { name = "Rend", level = 3 } } })
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        APSkills.use_skill("T", "Onslaught", { "A", "A" }, function() end)
        assert.are.equal(17, State.units.A.health, "40 - 10 - (10 + Rend 3)")
    end)

    it("E17. Rend fires on a Wild Strike hit after a paid melee attack hit the same target", function()
        unit("T", "player1", { skills = { { name = "Wild Strike", level = 1 }, { name = "Rend", level = 3 } } })
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        Actions.perform_attack("T", "A", "melee", function() end)
        assert.are.equal(30, State.units.A.health, "the paid attack: 40 - 10")
        APSkills.use_skill("T", "Wild Strike", { "A" }, function() end)
        assert.are.equal(15, State.units.A.health, "30 - (12 + Rend 3)")
    end)

    describe("E18. Bombardment into a melee-only Counterattack bearer: the section 15 range gate", function()
        it("out of the bearer's reach: no retaliation", function()
            unit("T", "player1", { skills = { { name = "Bombardment", level = 1 } }, stats = { rng = 10 } })
            bearer({ 6, 1, 0 })
            activation("T")
            Combat._die_override = 20
            Combat._die_override_persist = true
            local s = swing_spy()
            APSkills.use_skill("T", "Bombardment", { "A" }, function() end)
            assert.are.equal(30, State.units.A.health, "the shot landed: 40 - 10")
            assert.are.equal(0, s.n)
            assert.are.equal(20, State.units.T.health)
        end)

        it("within the bearer's reach: it retaliates", function()
            unit("T", "player1", { skills = { { name = "Bombardment", level = 1 } }, stats = { rng = 10 } })
            bearer({ 1, 1, 0 })
            activation("T")
            Combat._die_override = 20
            Combat._die_override_persist = true
            local s = swing_spy()
            APSkills.use_skill("T", "Bombardment", { "A" }, function() end)
            -- S132: the splash (T's seat) and the Counterattack (A's seat) are
            -- concurrent triggers of the hit (FAQ p33 BOMBARDMENT + PULL;
            -- rulebook 14.4) -- the initiative seat orders the sides.
            if State.pending_decision and State.pending_decision.type == "concurrent_trigger_side" then
                State.resolve_decision("player1")
            end
            -- S76 AMENDED (fixer FM, ruling SA-a): within the bearer's reach T
            -- is engaged with it, so the SA-a free hit swings first; the
            -- Counterattack this example pins is the SECOND swing. Out of reach
            -- (above) there is neither.
            assert.are.equal(2, s.n, "the SA-a free hit + the Counterattack")
        end)
    end)

    it("E19. the one-shot terminal: a continuation that throws after done() calls back exactly once", function()
        unit("T", "player1", { skills = { { name = "Wild Strike", level = 1 } } })
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local ran = 0
        Events.on("on_attack_resolved", function(data)
            if data.continuations then
                table.insert(data.continuations, function(done)
                    ran = ran + 1
                    done()
                    error("s71 boom after done")
                end)
            end
        end, { source_id = "s71_thrower", owner = "player1", priority = 3 })
        local calls = 0
        APSkills.use_skill("T", "Wild Strike", { "A" }, function()
            calls = calls + 1
        end)
        assert.are.equal(1, ran, "the continuation was drained")
        assert.are.equal(1, calls, "the callback ran exactly once")
    end)

    it("E19b. perform_attack's terminal is one-shot too (review C-1): a throw after done() calls back once", function()
        unit("T", "player1")
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local ran = 0
        Events.on("on_attack_resolved", function(data)
            if data.continuations then
                table.insert(data.continuations, function(done)
                    ran = ran + 1
                    done()
                    error("s71 boom after done")
                end)
            end
        end, { source_id = "s71_thrower", owner = "player1", priority = 3 })
        local calls = 0
        Actions.perform_attack("T", "A", "melee", function()
            calls = calls + 1
        end)
        assert.are.equal(1, ran, "the continuation was drained")
        assert.are.equal(1, calls, "the attack callback ran exactly once")
    end)

    it("E23. a free attack's melee hit counts for Rend (review C-3)", function()
        unit("T", "player1", { skills = { { name = "Rend", level = 3 } } })
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        Actions._resolve_free_attack("T", "A", "melee", nil, function() end)
        assert.are.equal(1, Actions.melee_hits_by("T", "A"), "the free hit was counted")
        assert.are.equal(1, State.current_activation.hits_scored_against.A)
        Actions._resolve_free_attack("T", "A", "melee", nil, function() end)
        assert.are.equal(2, Actions.melee_hits_by("T", "A"))
        assert.are.equal(40 - 10 - 13, State.units.A.health, "the second free hit carried Rend's 3")
    end)

    -- Independent verifier (S71) G1: E23 pinned only the free attack; Fang's own
    -- note_hit (actions.lua, use_fang's hit branch) had no cover -- without it a
    -- Rend bearer's paid hit followed by a Fang hit never fires Rend, and the Fang
    -- hit is invisible to Liastrum Discharge.
    it("E23b. a Fang hit counts for Rend and Liastrum Discharge (verifier G1)", function()
        unit("T", "player1", { skills = { { name = "Rend", level = 3 } } })
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        State.units.T.attachments = { "Fang of the Damned" }
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local res
        Actions.use_fang("T", "A", "melee", function(r)
            res = r
        end)
        assert.is_true(res and res.valid, res and res.reason)
        assert.are.equal(1, Actions.melee_hits_by("T", "A"), "the Fang hit was counted")
        assert.are.equal(1, State.current_activation.hits_scored_against.A)
        -- End to end: the paid hit after the Fang hit is the SECOND melee hit.
        Actions.perform_attack("T", "A", "melee", function() end)
        assert.are.equal(2, Actions.melee_hits_by("T", "A"))
        assert.are.equal(40 - 10 - 13, State.units.A.health, "the paid hit after Fang carried Rend's 3")
    end)

    it("E20. fence: no bare on_attack_resolved fire is left in actions.lua or effects/skills.lua", function()
        local a = source("lua/actions.lua")
        local k = source("lua/effects/skills.lua")
        local bare = select(2, a:gsub('Events%.fire%("on_attack_resolved"', ""))
            + select(2, k:gsub('Events%.fire%("on_attack_resolved"', ""))
        assert.are.equal(0, bare)
        local ordered_a = select(2, a:gsub('Events%.fire_ordered%("on_attack_resolved"', ""))
        local ordered_k = select(2, k:gsub('Events%.fire_ordered%("on_attack_resolved"', ""))
        -- S77 B1 AMENDED 4 -> 5 and 9 -> 10 drains: the free attack's
        -- `opts.provokes` arm (the reactive charge's bundled attack, which a
        -- Counterattack answers) is a second ordered fire + drain inside
        -- Actions._resolve_free_attack, in the granted-AP attack's shape.
        -- S145 AMENDED 5 -> 4 (drains unchanged at 10): SKILL_DB
        -- "Counterattack" "Whenever a hit is scored against this unit, it may
        -- retaliate after the damage resolves." names no attack kind (FAQ p15
        -- ANDRAVON: a granted attack triggers it), so EVERY free attack now
        -- takes the `provokes` arm; the free attack's second, non-provoking
        -- ordered fire (and its inline drain) is gone.
        assert.are.equal(4, ordered_a, "perform_attack, the free attack, Fang, the granted attack")
        -- S76 AMENDED 7 -> 8 and 8 -> 9 drains: Q1 (D-3 batch 2) added ONE
        -- shared skill-attack runner, `_run_skill_attack` (effects/skills.lua),
        -- that Focused Blast, Fervor and Feign Opening's own attack all route
        -- through -- one ordered fire and one drain for three skills, in the
        -- same Fang shape. The intent is unchanged: every skill-attack fire is
        -- ordered and drains through the shared helper, and a new one must be
        -- counted here on purpose.
        -- AMENDED S258 (owner, 2026-12-16): "any attack is an attack regardless if its granted" -- every skill
        -- attack (the seven own resolvers too) now runs through the ONE shared driver, which opens the attack
        -- windows: 8 -> 1 ordered fire, 10 -> 3 drains (actions.lua's 2 + the driver's 1).
        assert.are.equal(1, ordered_k, "the shared skill-attack driver _run_skill_attack (_skill_attack_tail)")
        -- calls only: the definition line is `function Actions.drain_attack_resolved(`
        local drains = select(2, k:gsub("\n%s+Actions%.drain_attack_resolved%(", ""))
            + select(2, a:gsub("\n%s+Actions%.drain_attack_resolved%(", ""))
        assert.are.equal(3, drains, "each drain through the shared helper")
    end)

    describe("E21. Actions.note_hit", function()
        local function fresh()
            unit("T", "player1")
            activation("T")
            return State.current_activation
        end

        it("a graze bumps neither counter", function()
            local ca = fresh()
            Actions.note_hit("T", "A", "melee", { result_type = "graze" })
            Actions.note_hit("T", "A", "melee", { result_type = "crit_graze" })
            assert.is_nil(ca.melee_hits.A)
            assert.is_nil(ca.hits_scored_against.A)
        end)

        it("a melee hit bumps both", function()
            local ca = fresh()
            Actions.note_hit("T", "A", "melee", { result_type = "hit" })
            Actions.note_hit("T", "A", "melee", { result_type = "crit_hit" })
            assert.are.equal(2, ca.melee_hits.A)
            assert.are.equal(2, ca.hits_scored_against.A)
        end)

        it("a ranged hit bumps only hits_scored_against", function()
            local ca = fresh()
            Actions.note_hit("T", "A", "ranged", { result_type = "hit" })
            assert.is_nil(ca.melee_hits.A)
            assert.are.equal(1, ca.hits_scored_against.A)
        end)

        it("no activation: a no-op, never a throw", function()
            State.current_activation = nil
            assert.has_no.errors(function()
                Actions.note_hit("T", "A", "melee", { result_type = "hit" })
            end)
        end)

        it("another attacker's melee hit is counted under THAT attacker, not the activated unit", function()
            local ca = fresh()
            Actions.note_hit("G", "A", "melee", { result_type = "hit" })
            assert.is_nil(ca.melee_hits.A, "the activated unit's own count is untouched")
            assert.are.equal(1, ca.melee_hits_by.G.A)
            assert.are.equal(1, ca.hits_scored_against.A, "Liastrum Discharge's count is shared")
            assert.are.equal(1, Actions.melee_hits_by("G", "A"))
            assert.are.equal(0, Actions.melee_hits_by("T", "A"))
        end)
    end)

    describe(
        "E22. Rend counts the ATTACKER's own hits (a granted ally's hit is not the activated unit's second)",
        function()
            -- S289 (December 2026 FAQ, ATTACK p12): Rend is read at the attack's damage site
            -- (Templates.attack_riders), BEFORE that hit is counted -- so each hit is asked before its note_hit.
            local function rend_fire(attacker, target)
                local extra = Templates.attack_riders(attacker, target, "melee", { result_type = "hit", damage = 5 })
                return (extra > 0) and 1 or 0
            end

            it("the activated unit's hit does not make a granted ally's FIRST hit a second", function()
                unit("T", "player1")
                unit("G", "player1", { position = { -1, 1, 0 }, skills = { { name = "Rend", level = 3 } } })
                unit("A", "player2", { position = { 1, 1, 0 }, max_health = 40 })
                activation("T")
                Actions.note_hit("T", "A", "melee", { result_type = "hit" })
                assert.are.equal(0, rend_fire("G", "A"), "G's first hit of its own: no Rend")
                Actions.note_hit("G", "A", "melee", { result_type = "hit" })
                assert.are.equal(1, rend_fire("G", "A"), "G's own second hit: Rend")
            end)

            it("a granted ally's hit does not make the activated Rend bearer's FIRST hit a second", function()
                unit("T", "player1", { skills = { { name = "Rend", level = 3 } } })
                unit("G", "player1", { position = { -1, 1, 0 } })
                unit("A", "player2", { position = { 1, 1, 0 }, max_health = 40 })
                activation("T")
                Actions.note_hit("G", "A", "melee", { result_type = "hit" })
                assert.are.equal(0, rend_fire("T", "A"), "T's first hit of its own: no Rend")
                Actions.note_hit("T", "A", "melee", { result_type = "hit" })
                assert.are.equal(1, rend_fire("T", "A"))
            end)
        end
    )

    -- =====================================================================
    -- S71 cover-gap round (lens B #1-#7). Each example below was shown RED
    -- under the named mutation of THAT emitter before it was kept.
    -- =====================================================================

    describe("E24. the section 14.4 merge through the other seven emitters (lens B #1)", function()
        -- Devastate (the attacker's, on a crit) vs Counterattack (the
        -- defender's): ONE concurrent_trigger_side at the initiative seat, and
        -- "mine first" kills the defender before it swings. With `retaliators
        -- = {}` or `Actions.attack_resolved_opts(...)` dropped from the
        -- emitter, the Counterattack is not captured (fire_ordered's
        -- merge_rets needs both at fire time), no side prompt is raised and the
        -- retaliation runs first, outside the merge. The defender's HP is the
        -- emitter's crit damage + 3, so only Devastate's 3 kills it.
        -- Overwhelm / Bombardment: the bearer is a MELEE Counterattack bearer
        -- within its 1" reach of the ranged attacker (the E5 / E18 placement).
        local function defender(dmg)
            unit("A", "player2", {
                position = { 1, 1, 0 },
                skills = { { name = "Counterattack", level = 1 } },
                stats = { acc = 4, pow = "5/3", def = 16 },
                max_health = 40,
                health = dmg + 3,
            })
        end
        -- S289: the attacker's owned trigger is the spec rider (Devastate as it was; see spec_rider).

        local ROWS = {
            {
                name = "Smite",
                dmg = 15, -- 7 + 3 + Smite's 5
                attacker = "T",
                hp = 20,
                build = function()
                    unit("T", "player1", { skills = { { name = "Smite", level = 1 } } })
                    spec_rider("T", 3)
                    activation("T")
                end,
                go = function(cb)
                    APSkills.use_skill("T", "Smite", { "A" }, cb)
                end,
            },
            {
                name = "Onslaught",
                dmg = 10,
                attacker = "T",
                hp = 20,
                build = function()
                    unit("T", "player1", { skills = { { name = "Onslaught", level = 1 } } })
                    spec_rider("T", 3)
                    activation("T")
                end,
                go = function(cb)
                    APSkills.use_skill("T", "Onslaught", { "A" }, cb)
                end,
            },
            {
                name = "Sweep",
                dmg = 10,
                attacker = "T",
                hp = 20,
                build = function()
                    unit("T", "player1", { skills = { { name = "Sweep", level = 1 } } })
                    spec_rider("T", 3)
                    unit("B", "player2", { position = { -1, 1, 0 }, max_health = 40 })
                    activation("T")
                end,
                go = function(cb)
                    APSkills.use_skill("T", "Sweep", { "A", "B" }, cb)
                end,
            },
            {
                name = "Overwhelm",
                dmg = 10,
                attacker = "T",
                -- S76 AMENDED (SA-a): the engaged bearer's free hit (a 5+3 crit)
                -- lands BEFORE the roll; the merge under test is unchanged.
                free_hits = 1,
                hp = 20 - 8,
                build = function()
                    unit("T", "player1", { skills = { { name = "Overwhelm", level = 1 } }, stats = { rng = 8 } })
                    spec_rider("T", 3)
                    activation("T")
                end,
                go = function(cb)
                    APSkills.use_skill("T", "Overwhelm", { "A" }, cb)
                end,
            },
            {
                name = "Bombardment",
                dmg = 10,
                attacker = "T",
                -- S76 AMENDED (SA-a): the engaged bearer's free hit (8) first.
                free_hits = 1,
                hp = 17 - 8, -- the 3 splash lands on T, within 3" of the defender
                build = function()
                    unit("T", "player1", {
                        skills = { { name = "Bombardment", level = 1 } },
                        stats = { rng = 8 },
                    })
                    spec_rider("T", 3)
                    activation("T")
                end,
                go = function(cb)
                    APSkills.use_skill("T", "Bombardment", { "A" }, cb)
                end,
            },
            {
                name = "Spirit Master",
                dmg = 10,
                -- S143 AMENDED: Devastate moved to the MASTER, as this comment
                -- foresaw. SKILL_DB "Spirit Master": the Spirit "performs a melee
                -- attack using this unit's ACC, POW, and abilities instead of its
                -- own" -- the master's printed Devastate is lent to the proxy
                -- (keyed on data.attacker_id, the proxy) and the proxy's own is
                -- suspended. The merge under test does not care whose.
                attacker = "P",
                hp = 20,
                build = function()
                    unit("M", "player1", {
                        position = { -3, 1, 0 },
                        skills = { { name = "Spirit Master", level = 1 } },
                    })
                    unit("P", "player1", { position = { 0, 1, 0 } })
                    spec_rider("P", 3)
                    State.units.P.spirit_type = true
                    activation("M")
                end,
                go = function(cb)
                    APSkills.use_skill("M", "Spirit Master", { "P", "A" }, cb)
                end,
            },
            {
                name = "the granted-AP attack",
                dmg = 10,
                attacker = "G",
                hp = 20,
                build = function()
                    unit("X", "player1", { position = { -6, 1, 0 } })
                    unit("G", "player1", { position = { 0, 1, 0 } })
                    spec_rider("G", 3)
                    activation("X")
                    table.insert(State.current_activation.granted_actions, {
                        unit_id = "G",
                        action = "ap_action",
                        ap_budget = 1,
                    })
                end,
                go = function(cb)
                    Actions.execute_granted_ap_action("G", "attack", { target_id = "A" }, cb)
                end,
            },
        }

        for _, row in ipairs(ROWS) do
            it(row.name .. ": ONE side prompt at the initiative seat; mine first kills before the swing", function()
                row.build()
                defender(row.dmg)
                Combat._die_override = 20
                Combat._die_override_persist = true
                local log = driver({ side = "player1" })
                local s = swing_spy()
                local calls = 0
                row.go(function()
                    calls = calls + 1
                end)
                local sides = of_type(log, "concurrent_trigger_side")
                assert.are.equal(1, #sides, row.name .. ": one side prompt (the merge)")
                assert.are.equal("player1", sides[1].player_key, row.name)
                assert.are.equal("on_attack_resolved", sides[1].context.event, row.name)
                assert.is_nil(State.units.A, row.name .. ": Devastate killed the defender first")
                -- S76: `free_hits` counts the SA-a pre-roll free hit (the two
                -- ranged rows); the Counterattack swing is still zero.
                assert.are.equal(row.free_hits or 0, s.n, row.name .. ": no swing from a dead defender")
                assert.are.equal(
                    row.hp,
                    State.units[row.attacker].health,
                    row.name .. ": attacker untouched by the Counterattack"
                )
                assert.are.equal(1, calls, row.name)
            end)
        end
    end)

    describe("E25. the resolver's callback waits for an ASYNC continuation (lens B #2)", function()
        -- An owned priority-3 handler queues ONE continuation that keeps `done`
        -- in a captured variable instead of calling it: a prompt still on
        -- screen. The resolver's tail must not run until it is released. (The
        -- synchronous auto-resolver cannot tell a tail inside on_done from one
        -- run right after the drain call; this can.)
        local function holder()
            local h = { held = nil, armed = false }
            Events.on("on_attack_resolved", function(data)
                if h.armed or not data.continuations then
                    return
                end
                h.armed = true
                table.insert(data.continuations, function(done)
                    h.held = done
                end)
            end, { source_id = "s71_holder", owner = "player1", priority = 3 })
            return h
        end
        local function target()
            unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        end

        local ROWS = {
            {
                name = "Wild Strike",
                go = function(cb)
                    unit("T", "player1", { skills = { { name = "Wild Strike", level = 1 } } })
                    target()
                    activation("T")
                    APSkills.use_skill("T", "Wild Strike", { "A" }, cb)
                end,
            },
            {
                name = "Smite",
                go = function(cb)
                    unit("T", "player1", { skills = { { name = "Smite", level = 1 } } })
                    target()
                    activation("T")
                    APSkills.use_skill("T", "Smite", { "A" }, cb)
                end,
            },
            {
                name = "the granted-AP attack",
                go = function(cb)
                    unit("X", "player1", { position = { -6, 1, 0 } })
                    unit("G", "player1", { position = { 0, 1, 0 } })
                    target()
                    activation("X")
                    table.insert(State.current_activation.granted_actions, {
                        unit_id = "G",
                        action = "ap_action",
                        ap_budget = 1,
                    })
                    Actions.execute_granted_ap_action("G", "attack", { target_id = "A" }, cb)
                end,
            },
        }

        for _, row in ipairs(ROWS) do
            it(row.name .. ": no callback while the continuation holds done; exactly one after", function()
                driver({ default_die = 20 })
                local h = holder()
                local calls = 0
                row.go(function()
                    calls = calls + 1
                end)
                assert.is_function(h.held, row.name .. ": the continuation was reached and is holding")
                assert.are.equal(0, calls, row.name .. ": the tail waits for the held continuation")
                h.held()
                assert.are.equal(1, calls, row.name .. ": the tail ran once, after the release")
            end)
        end

        it("Onslaught: attack 2's die is not raised while attack 1's continuation holds", function()
            unit("T", "player1", { skills = { { name = "Onslaught", level = 1 } } })
            target()
            activation("T")
            local log = driver({ default_die = 20 })
            local h = holder()
            local calls = 0
            APSkills.use_skill("T", "Onslaught", { "A", "A" }, function()
                calls = calls + 1
            end)
            local function onslaught_dice()
                local n = 0
                for _, e in ipairs(of_type(log, "die_roll")) do
                    if e.context and e.context.reason == "onslaught" then
                        n = n + 1
                    end
                end
                return n
            end
            assert.is_function(h.held)
            assert.are.equal(1, onslaught_dice(), "attack 2 waits")
            assert.are.equal(0, calls)
            h.held()
            assert.are.equal(2, onslaught_dice(), "attack 2 rolled after the release")
            assert.are.equal(1, calls)
        end)
    end)

    describe("E26. the attacker-alive gate in attack_resolved_opts' retaliation thunk (lens B #3)", function()
        -- A 1-HP Recoil bearer Wild-Strikes a Counterattack bearer; the side
        -- prompt answered "mine first" -> Recoil kills the attacker -> the
        -- MERGED retaliation thunk must just advance: no die at the defender's
        -- seat, no swing at a defeated unit.
        --
        -- The drain's own gate (`drain_retaliators`' `not State.units[
        -- attacker_id]`) is EQUIVALENT today and is deliberately not pinned:
        -- every handler that writes `retaliators` (templates.lua's retaliate
        -- effect) is OWNED at priority 3, so fire_ordered captures it; with two
        -- or more triggers the retaliators are spliced out of `retaliators`
        -- into the ordered continuations, and with one trigger the list holds
        -- that single retaliator -- and no on_attack_resolved handler kills the
        -- attacker INLINE any more (Recoil / Energy Drain queue since S71), so
        -- the attacker is always alive when the drain reaches its first
        -- retaliator. It becomes live only if an UNOWNED or non-priority-3
        -- retaliator writer is ever added.
        it("Recoil first kills the attacker: the merged retaliation never rolls or swings", function()
            unit("T", "player1", {
                skills = { { name = "Wild Strike", level = 1 }, { name = "Recoil", level = 1 } },
                health = 1,
            })
            bearer()
            activation("T")
            local log = driver({ side = "player1", default_die = 20 })
            local s = swing_spy()
            local calls = 0
            APSkills.use_skill("T", "Wild Strike", { "A" }, function()
                calls = calls + 1
            end)
            assert.are.equal(1, #of_type(log, "concurrent_trigger_side"), "the merge offered the side prompt")
            assert.is_nil(State.units.T, "Recoil defeated the attacker first")
            assert.are.equal(0, s.n, "no swing at a defeated attacker")
            for _, e in ipairs(of_type(log, "die_roll")) do
                assert.are_not.equal(
                    "retaliation",
                    e.context and e.context.reason,
                    "no retaliation die was raised at " .. tostring(e.player_key)
                )
            end
            assert.are.equal(1, calls)
        end)
    end)

    describe("E27. note_hit through each emitter (lens B #4)", function()
        local function crits()
            Combat._die_override = 20
            Combat._die_override_persist = true
        end
        local function target(id, pos)
            unit(id or "A", "player2", { position = pos or { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        end
        local REND = { name = "Rend", level = 3 }

        it("Smite: Rend fires on a Smite hit after a paid melee hit on the same target", function()
            unit("T", "player1", { skills = { { name = "Smite", level = 1 }, REND } })
            target()
            activation("T")
            crits()
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal(30, State.units.A.health, "the paid attack: 40 - 10")
            -- fixture: Smite costs 2 AP and the paid attack spent 1 of the 2
            State.current_activation.ap = 2
            local res = nil
            APSkills.use_skill("T", "Smite", { "A" }, function(r)
                res = r
            end)
            assert.is_true(res and res.valid, "Smite resolved: " .. tostring(res and res.reason))
            assert.are.equal(12, State.units.A.health, "30 - (15 + Rend 3)")
        end)

        it("Sweep: Rend fires on the Sweep hit against the target hit before, not the fresh one", function()
            unit("T", "player1", { skills = { { name = "Sweep", level = 1 }, REND } })
            target("A")
            target("B", { -1, 1, 0 })
            activation("T")
            crits()
            Actions.perform_attack("T", "A", "melee", function() end)
            APSkills.use_skill("T", "Sweep", { "A", "B" }, function() end)
            assert.are.equal(17, State.units.A.health, "40 - 10 - (10 + Rend 3)")
            assert.are.equal(30, State.units.B.health, "B's first hit: no Rend")
        end)

        it("the granted-AP attack: an ally's two granted hits -- Rend on its own second", function()
            unit("X", "player1", { position = { -6, 1, 0 } })
            unit("G", "player1", { position = { 0, 1, 0 }, skills = { REND } })
            target()
            activation("X")
            for _ = 1, 2 do
                table.insert(State.current_activation.granted_actions, {
                    unit_id = "G",
                    action = "ap_action",
                    ap_budget = 1,
                })
            end
            crits()
            local r1, r2 = nil, nil
            Actions.execute_granted_ap_action("G", "attack", { target_id = "A" }, function(r)
                r1 = r
            end)
            Actions.execute_granted_ap_action("G", "attack", { target_id = "A" }, function(r)
                r2 = r
            end)
            assert.is_true(r1 and r1.valid, "grant 1: " .. tostring(r1 and r1.reason))
            assert.is_true(r2 and r2.valid, "grant 2: " .. tostring(r2 and r2.reason))
            assert.are.equal(17, State.units.A.health, "40 - 10 - (10 + Rend 3)")
        end)

        it("the per-attacker split end to end: the activated unit's hit is not a granted Rend ally's first", function()
            unit("X", "player1", { position = { 0, 1, 1 } })
            unit("G", "player1", { position = { 0, 1, -1 }, skills = { REND } })
            target()
            activation("X")
            table.insert(State.current_activation.granted_actions, {
                unit_id = "G",
                action = "ap_action",
                ap_budget = 1,
            })
            crits()
            Actions.perform_attack("X", "A", "melee", function() end)
            assert.are.equal(30, State.units.A.health, "X's paid hit: 40 - 10")
            local r = nil
            Actions.execute_granted_ap_action("G", "attack", { target_id = "A" }, function(res)
                r = res
            end)
            assert.is_true(r and r.valid, "the granted attack resolved: " .. tostring(r and r.reason))
            assert.are.equal(20, State.units.A.health, "G's FIRST hit on A: 30 - 10, no Rend")
        end)

        it("Spirit Master: the proxy's hit is counted under the proxy, and for Liastrum", function()
            unit("M", "player1", { position = { -3, 1, 0 }, skills = { { name = "Spirit Master", level = 1 } } })
            unit("P", "player1", { position = { 0, 1, 0 } })
            State.units.P.spirit_type = true
            target()
            activation("M")
            crits()
            APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
            assert.are.equal(1, Actions.melee_hits_by("P", "A"), "the proxy's melee hit")
            assert.are.equal(1, State.current_activation.hits_scored_against.A)
        end)

        for _, name in ipairs({ "Overwhelm", "Bombardment" }) do
            it(name .. ": a ranged hit counts for Liastrum Discharge, not for Rend", function()
                unit("T", "player1", { skills = { { name = name, level = 1 } }, stats = { rng = 8 } })
                target("A", { 5, 1, 0 })
                activation("T")
                crits()
                APSkills.use_skill("T", name, { "A" }, function() end)
                assert.are.equal(1, State.current_activation.hits_scored_against.A, name)
                assert.are.equal(0, Actions.melee_hits_by("T", "A"), name)
            end)
        end
    end)

    it("E28. Sweep's -2 ACC holds through BOTH attacks' drains and is gone after the callback (lens B #5)", function()
        unit("T", "player1", { skills = { { name = "Sweep", level = 1 } } })
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        unit("B", "player2", { position = { -1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local reads = {}
        Events.on("on_attack_resolved", function(data)
            if data.continuations then
                table.insert(data.continuations, function(done)
                    table.insert(reads, Combat.effective_stat("T", "acc"))
                    done()
                end)
            end
        end, { source_id = "s71_acc_reader", owner = "player1", priority = 3 })
        local calls = 0
        APSkills.use_skill("T", "Sweep", { "A", "B" }, function()
            calls = calls + 1
        end)
        assert.are.equal(1, calls)
        assert.are.same({ 3, 3 }, reads, "5 - 2 inside attack 1's AND attack 2's drain")
        assert.are.equal(5, Combat.effective_stat("T", "acc"), "removed after the final tail")
    end)

    it("E29. a continuation that throws BEFORE done() is beaconed and the drain advances (lens B #6)", function()
        unit("T", "player1", { skills = { { name = "Wild Strike", level = 1 } } })
        unit("A", "player2", { position = { 1, 1, 0 }, stats = { def = 16 }, max_health = 40 })
        activation("T")
        Combat._die_override = 20
        Combat._die_override_persist = true
        local printed = {}
        _G.printToAll = function(msg)
            table.insert(printed, tostring(msg))
        end
        local after = 0
        Events.on("on_attack_resolved", function(data)
            if data.continuations then
                table.insert(data.continuations, function(_done)
                    error("s71 boom before done")
                end)
                table.insert(data.continuations, function(done)
                    after = after + 1
                    done()
                end)
            end
        end, { source_id = "s71_thrower", owner = "player1", priority = 3 })
        local calls = 0
        APSkills.use_skill("T", "Wild Strike", { "A" }, function()
            calls = calls + 1
        end)
        assert.are.equal(1, after, "the next continuation still ran")
        assert.are.equal(1, calls, "the callback ran exactly once")
        local beaconed = false
        for _, m in ipairs(printed) do
            if
                m:find("on_attack_resolved continuation #1 failed", 1, true) and m:find("s71 boom before done", 1, true)
            then
                beaconed = true
            end
        end
        assert.is_true(beaconed, "the throw was beaconed: " .. table.concat(printed, " / "))
    end)

    it(
        "E30. Spirit Master: the MERGED retaliation (theirs first) hits the proxy, not the master (lens B #7)",
        function()
            -- S143 AMENDED: Devastate on the MASTER (see E24's Spirit Master
            -- row) -- "using this unit's ACC, POW, and abilities instead of its
            -- own": the master's printed Devastate rides the proxy's attack.
            unit("M", "player1", {
                position = { -3, 1, 0 },
                skills = { { name = "Spirit Master", level = 1 } },
            })
            unit("P", "player1", { position = { 0, 1, 0 } })
            State.units.P.spirit_type = true
            -- S289: the spec rider stands in for Devastate (see spec_rider)
            spec_rider("P", 3)
            bearer()
            activation("M")
            Combat._die_override = 20
            Combat._die_override_persist = true
            local log = driver({ side = "player2" })
            local s = swing_spy()
            APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
            assert.are.equal(1, #of_type(log, "concurrent_trigger_side"), "Devastate + Counterattack: the merge")
            assert.are.same({ "A>P" }, s.by)
            assert.are.equal(12, State.units.P.health, "the proxy took the 5 + 3 crit retaliation")
            assert.are.equal(20, State.units.M.health, "the master is untouched")
            assert.are.equal(27, State.units.A.health, "40 - 10 - Devastate 3, after the swing")
        end
    )
end)

-- S99 F3 (seen live): Smite defeated its target and Fang of the Damned hit, and
-- the chat showed only "<n> was rolled by Red". A plain attack and a
-- retaliation write a result line; a skill attack and Fang's free attack wrote
-- none. Every roll a player makes says what it did.
describe("S99 F3 -- a skill attack and Fang's attack write their result to the chat", function()
    local lines

    local function result_lines()
        local out = {}
        for _, l in ipairs(lines) do
            if l:find("d20=", 1, true) and l:find("damage=", 1, true) then
                out[#out + 1] = l
            end
        end
        return out
    end

    before_each(function()
        lines = {}
        _G.printToAll = function(msg)
            lines[#lines + 1] = tostring(msg)
        end
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    it("Wild Strike: one line, with the damage the skill dealt (its +2 included)", function()
        unit("T", "player1", { skills = { { name = "Wild Strike", level = 1 } }, card_name = "Striker" })
        unit("A", "player2", { position = { 1, 1, 0 }, max_health = 40, card_name = "Dummy" })
        activation("T")
        local before = State.units.A.health
        APSkills.use_skill("T", "Wild Strike", { "A" }, function() end)

        local got = result_lines()
        assert.are.equal(1, #got, table.concat(lines, " | "))
        assert.truthy(got[1]:find("Striker", 1, true), got[1])
        assert.truthy(got[1]:find("Dummy", 1, true), got[1])
        assert.truthy(got[1]:find("skill attack", 1, true), got[1])
        local dealt = before - State.units.A.health
        assert.is_true(dealt > 0)
        assert.truthy(got[1]:find("damage=" .. dealt, 1, true), got[1] .. " / dealt " .. dealt)
    end)

    it("Smite: one line", function()
        unit("T", "player1", { skills = { { name = "Smite", level = 1 } }, card_name = "Striker" })
        unit("A", "player2", { position = { 1, 1, 0 }, max_health = 40, card_name = "Dummy" })
        activation("T")
        APSkills.use_skill("T", "Smite", { "A" }, function() end)

        assert.are.equal(1, #result_lines(), table.concat(lines, " | "))
    end)

    it("Fang of the Damned: one line", function()
        unit("T", "player1", { card_name = "Striker" })
        unit("A", "player2", { position = { 1, 1, 0 }, max_health = 40, card_name = "Dummy" })
        State.units.T.attachments = { "Fang of the Damned" }
        activation("T")
        Actions.use_fang("T", "A", "melee", function() end)

        local got = result_lines()
        assert.are.equal(1, #got, table.concat(lines, " | "))
        assert.truthy(got[1]:find("Fang of the Damned", 1, true), got[1])
    end)

    it("a plain attack still writes exactly one line (no double print)", function()
        unit("T", "player1", { card_name = "Striker" })
        unit("A", "player2", { position = { 1, 1, 0 }, max_health = 40, card_name = "Dummy" })
        activation("T")
        Actions.perform_attack("T", "A", "melee", function() end)

        assert.are.equal(1, #result_lines(), table.concat(lines, " | "))
    end)
end)
