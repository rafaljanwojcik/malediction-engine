-- S146 -- owner rulings of 2026-11-17, spec-first, every unit and spell a REAL
-- CARD_DB row.
--
--   R1  BRUTAL OUTBURST after the attack roll, on every attack roll. FAQ p17,
--       BRUTAL OUTBURST: "Q: Can I play this card after seeing my attack roll
--       result? A: Yes." S141 offered it on Actions.perform_attack only; the
--       owner: the same offer on retaliation free hits, Overwatch attacks and
--       granted attacks (_resolve_free_attack, the granted-AP attack, Fang) and
--       the retaliation path. Same conditions (no bot prompt, Reactions off,
--       not castable, inside a reaction window or a resolving spell).
--   R2  MARTYR'S BLESSING when the unit died to a spell. FAQ p34 (unconditional):
--       "Can the opponent play Brutal Outburst to defeat Unit A before that unit
--       is healed from Martyr's Blessing? A: Yes."; game_rules 7.2 "Swift spells
--       and abilities can interrupt any step of any resolution sequence". The
--       offer now opens while a spell resolves -- this one offer only.
--   R3  COUNTERATTACK / RIPOSTE answer the attacks made by Trial of Stone,
--       Rebounding Throw and Tempest Scepter ("Whenever a hit [graze] is scored
--       against this unit, it may retaliate after the damage resolves.").
--       Trial of Stone: first attack, its answer, the defender's return attack,
--       its answer.
--   R4  Standing behaviour pinned: no answer to a retaliation, no answer to an
--       answer; Riposte not on a critical graze; effects on the MASTER count
--       toward a Spirit Master attack.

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
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2
local REVENANT = "Armored Revenant" -- Cleave, Counterattack; ACC 2, DEF 12, HP 12, POW 4/2
local AURIC = "Auric Evenhand" -- Counterattack; ACC 4, DEF 13, HP 20, POW 5/3
local CUSTODIAN = "Brighthold Custodian" -- Distract, Riposte; ACC 2, DEF 11, HP 10
local XBOW = "Citadel Crossbowman" -- ACC 3, DEF 11, HP 8, RNG 8
local COMMANDER = "Warfront Commander" -- Battle Cry, Inspire 2
local WATCHER = "Arcane Sentinel" -- Overwatch 2; ACC 3, DEF 12, HP 10, RNG 10
local HERALD = "Herald of Salvation" -- Martyr's Blessing 5
local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, ACC 4, POW 5/3
local LONDRIEL = "Londriel, Spellwarden"
local OUTBURST = "Brutal Outburst"
local SWARM = "Ravenous Swarm"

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
local real_print, real_ret, real_resolve, real_resume
local swings, rolls, resumes

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
    swings = {}
    real_ret = Combat.resolve_retaliation
    Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
        table.insert(swings, { rid = rid, tid = tid, kind = kind or "retaliation" })
        return real_ret(rid, tid, cb, kind, opts)
    end
    rolls = {}
    real_resolve = Combat.resolve_attack
    Combat.resolve_attack = function(a, t, ty, dv, opts)
        local r = real_resolve(a, t, ty, dv, opts)
        if not (opts and opts.preview) then
            table.insert(rolls, { a = a, t = t, ret = (opts and opts.retaliation) == true, r = r })
        end
        return r
    end
    resumes = 0
    real_resume = Phases._resume_after_move
    Phases._resume_after_move = function()
        resumes = resumes + 1
    end
end)

after_each(function()
    Combat.resolve_retaliation = real_ret
    Combat.resolve_attack = real_resolve
    Phases._resume_after_move = real_resume
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Bot.set_level("player1", nil)
    Bot.set_level("player2", nil)
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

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
    State.units[id].guid = "g_" .. id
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

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
            n = n + 1
        end
    end
    return n
end

local function hold_outburst(pk)
    State.players[pk].hand = { OUTBURST }
    State.players[pk].echo = 20
end

---Every `proactive_swift_window` is logged "<step>:<seat>" (and its context
---kept); `steps[step]` answers it (nil = Pass); a unit pick takes `unit_pick`;
---anything else nil (a retaliation_offer swings, a knockback declines).
local function driver(opts)
    local log = {}
    log.ctx = {}
    State._decision_auto_resolver = function(d)
        if d.type == "proactive_swift_window" then
            local step = d.context and d.context.step or "quiet"
            table.insert(log, step .. ":" .. tostring(d.player_key))
            table.insert(log.ctx, d.context)
            local name = opts.steps and opts.steps[step]
            if opts.cast_at and #log ~= opts.cast_at then
                name = nil
            end
            if name then
                return { card_name = name }
            end
            return nil
        elseif opts.answers and opts.answers[d.type] ~= nil then
            return opts.answers[d.type]
        elseif d.type == "action_select_spell_target" or d.type == "action_select_spell_slot_unit" then
            return { target_id = opts.unit_pick }
        elseif d.type == "knockback_decision" then
            return 0
        end
        return nil
    end
    return log
end

local function has(log, entry)
    for _, e in ipairs(log) do
        if e == entry then
            return true
        end
    end
    return false
end

---The last real resolve_attack by `a` against `t` (retaliation or not).
local function last_roll(a, t)
    local out = nil
    for _, r in ipairs(rolls) do
        if r.a == a and r.t == t then
            out = r
        end
    end
    return out
end

local function counters(rid, tid)
    local n = 0
    for _, s in ipairs(swings) do
        if s.rid == rid and s.tid == tid and s.kind == "retaliation" then
            n = n + 1
        end
    end
    return n
end

-- ===========================================================================
describe("S146 R1 -- Brutal Outburst after the attack roll on every attack roll", function()
    it("RET1. a retaliation free hit: the retaliator's seat is offered, the +3 ACC counts", function()
        -- X (player1) free-hits E (player2). die 9: 9 + 2 = 11 vs 12, a graze;
        -- with the +3, 14: a hit for 4.
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("E")
        die(9)
        hold_outburst("player1")
        State.players.player2.hand = {}
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "X" })
        local calls = 0
        Combat.resolve_retaliation("X", "E", function()
            calls = calls + 1
        end, "free_hit")
        assert.is_true(has(log, "after_attack_roll:player1"), "the free hitter's seat was offered: " .. chat())
        assert.are.equal("free hit", log.ctx[1].attack_kind)
        assert.are.equal(1, calls)
        local r = last_roll("X", "E")
        assert.are.equal(5, r.r.acc, chat())
        assert.are.equal("hit", r.r.result_type)
        assert.are.equal(12 - 4, State.units.E.health)
        assert.are.equal(12 - 2, State.units.X.health, "the Outburst's 2 on its own unit")
        assert.are.equal(1, count(State.players.player1.discard, OUTBURST))
    end)

    it("RET2. a Pass at the retaliation roll: scored as rolled, the card stays in hand", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("E")
        die(9)
        hold_outburst("player1")
        local log = driver({})
        Combat.resolve_retaliation("X", "E", function() end, "free_hit")
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal("graze", last_roll("X", "E").r.result_type)
        assert.are.equal(1, count(State.players.player1.hand, OUTBURST))
    end)

    it("RET3. a Counterattack answer to a paid attack: offered at the answer's roll", function()
        -- A (player2, Auric ACC 4) hits R (player1 Revenant): 9 + 4 = 13 vs 12.
        -- R answers: 9 + 2 = 11 vs Auric's 13, a graze; + 3: 14, a hit for 4.
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 1.6, 1, 0 }, AURIC)
        activate("A")
        die(9)
        hold_outburst("player1")
        State.players.player2.hand = {}
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "R" })
        local calls = 0
        Actions.perform_attack("A", "R", "melee", function()
            calls = calls + 1
        end)
        assert.are.equal(1, counters("R", "A"), "fixture: Counterattack answered: " .. chat())
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal("retaliation", log.ctx[1].attack_kind)
        local r = last_roll("R", "A")
        assert.is_true(r.ret, "the answer is a retaliation")
        assert.are.equal("hit", r.r.result_type, chat())
        assert.are.equal(20 - 4, State.units.A.health)
        assert.are.equal(1, calls, "the attack finished once")
    end)

    it("RET4. the Outburst defeats the retaliator: no swing, the retaliation ends once", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER, 2)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("E")
        die(9)
        hold_outburst("player1")
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "X" })
        local calls, got = 0, "unset"
        Combat.resolve_retaliation("X", "E", function(res)
            calls = calls + 1
            got = res
        end, "free_hit")
        assert.is_nil(State.units.X, chat())
        assert.are.equal(1, calls)
        assert.is_nil(got, "the 'no retaliation occurred' terminal")
        assert.is_nil(last_roll("X", "E"), "nothing was scored")
        assert.are.equal(12, State.units.E.health)
    end)

    it("RET5. the Outburst defeats the retaliation's target: no swing, ends once", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 2)
        activate("E")
        die(9)
        hold_outburst("player1")
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls = 0
        Combat.resolve_retaliation("X", "E", function()
            calls = calls + 1
        end, "free_hit")
        assert.is_nil(State.units.E, chat())
        assert.are.equal(1, calls)
        assert.is_nil(last_roll("X", "E"))
    end)

    it("OW1. an Overwatch shot: the holder's seat is offered, the +3 ACC counts", function()
        -- Sentinel W (player1, ACC 3) shoots the mover R (player2 Revenant, DEF
        -- 12). die 7: 10, a graze; + 3: 13, a hit.
        card_unit("W", "player1", { 0, 1, 0 }, WATCHER)
        card_unit("R", "player2", { 1.6, 1, 0 }, REVENANT)
        activate("R")
        die(7)
        hold_outburst("player1")
        State.players.player2.hand = {}
        Events.fire("on_move_resolved", { unit_id = "R", destination = State.units.R.position })
        assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type, chat())
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "W" })
        State.resolve_decision({ overwatch = true })
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal("Overwatch attack", log.ctx[1].attack_kind)
        assert.are.equal("hit", last_roll("W", "R").r.result_type, chat())
        assert.are.equal(1, resumes, "the mover resumes once")
    end)

    it("GR1. a Battle Cry granted attack: the attacker's seat is offered, the +3 ACC counts", function()
        card_unit("cmd", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("rv", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("cmd")
        table.insert(State.current_activation.granted_actions, { unit_id = "xb", action = "attack" })
        hold_outburst("player1")
        State.players.player2.hand = {}
        local acc0 =
            Combat.effective_stat("xb", "acc", { attack_type = "melee", attacker_id = "xb", defender_id = "rv" })
        die(12 - acc0 - 1) -- one short of a hit as rolled
        local done = 0
        Phases._drain_granted_actions(function()
            done = done + 1
        end)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "xb" })
        State.resolve_decision({ target_id = "rv", attack_type = "melee" })
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal("free attack", log.ctx[1].attack_kind)
        local r = last_roll("xb", "rv")
        assert.are.equal(acc0 + 3, r.r.acc, chat())
        assert.are.equal("hit", r.r.result_type)
        assert.are.equal(1, done)
    end)

    it("GR2. the Outburst defeats the granted attack's target: valid, cancelled, once", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("rv", "player2", { 1.6, 1, 0 }, RAIDER, 2)
        activate("xb")
        die(5)
        hold_outburst("player1")
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "rv" })
        local calls, got = 0, nil
        Actions._resolve_free_attack("xb", "rv", "melee", nil, function(res)
            calls = calls + 1
            got = res
        end)
        assert.is_nil(State.units.rv, chat())
        assert.are.equal(1, calls)
        assert.is_true(got.valid and got.cancelled == true, tostring(got.reason))
        assert.is_nil(last_roll("xb", "rv"))
    end)

    it("AP1. the granted-AP attack (Adrenaline Rush shape): offered, the +3 ACC counts", function()
        card_unit("cmd", "player1", { -6, 1, 0 }, RAIDER)
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("cmd")
        table.insert(State.current_activation.granted_actions, { unit_id = "X", action = "ap_action", ap_budget = 1 })
        die(9)
        hold_outburst("player1")
        State.players.player2.hand = {}
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "X" })
        local res = nil
        Actions.execute_granted_ap_action("X", "attack", { target_id = "E", attack_type = "melee" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason) .. " " .. chat())
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal("hit", last_roll("X", "E").r.result_type)
    end)

    it("UN1. the die is rolled before anyone is asked: Undo is gone at the offer", function()
        card_unit("cmd", "player1", { -6, 1, 0 }, RAIDER)
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("cmd")
        table.insert(State.current_activation.granted_actions, { unit_id = "X", action = "ap_action", ap_budget = 1 })
        die(9)
        hold_outburst("player1")
        State.push_undo("cmd")
        local at_offer = nil
        State._decision_auto_resolver = function(d)
            if d.type == "proactive_swift_window" then
                at_offer = State.undo_available
            end
            return nil
        end
        Actions.execute_granted_ap_action("X", "attack", { target_id = "E", attack_type = "melee" }, function() end)
        assert.is_false(at_offer, "the offer was raised after the undo was dropped: " .. chat())
    end)

    it("FG1. Fang of the Damned's free attack: offered, the +3 ACC counts", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        State.units.X.attachments = { "Fang of the Damned" }
        activate("X")
        die(9)
        hold_outburst("player1")
        State.players.player2.hand = {}
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "X" })
        local res = nil
        Actions.use_fang("X", "E", "melee", function(r)
            res = r
        end)
        assert.is_true(res and res.valid, tostring(res and res.reason) .. " " .. chat())
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal("hit", last_roll("X", "E").r.result_type)
    end)

    it("NO1. no offer: a bot seat at every level, Reactions off, no card held", function()
        for _, level in ipairs({ "easy", "normal", "hard" }) do
            reset_all()
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
            activate("E")
            die(9)
            hold_outburst("player1")
            Bot.set_level("player1", level)
            State.bot_players = { player1 = true }
            local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "X" })
            local calls = 0
            Combat.resolve_retaliation("X", "E", function()
                calls = calls + 1
            end, "free_hit")
            assert.is_false(has(log, "after_attack_roll:player1"), level)
            assert.are.equal(1, calls, level)
            Bot.set_level("player1", nil)
        end

        reset_all()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("E")
        die(9)
        hold_outburst("player1")
        State.players.player1.swift_prompts = false
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "X" })
        Combat.resolve_retaliation("X", "E", function() end, "free_hit")
        assert.is_false(has(log, "after_attack_roll:player1"), "Reactions off")

        reset_all()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("E")
        die(9)
        State.players.player1.hand = { "Shifting Winds" }
        State.players.player2.hand = { OUTBURST }
        State.players.player2.echo = 20
        log = driver({})
        Combat.resolve_retaliation("X", "E", function() end, "free_hit")
        assert.is_false(has(log, "after_attack_roll:player1"), "not held")
        assert.is_false(has(log, "after_attack_roll:player2"), "never the target's seat")
    end)

    it("BOT1. bot against bot: a paid attack and its Counterattack answer finish, nothing pending", function()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 1.6, 1, 0 }, AURIC)
        activate("A")
        die(15)
        hold_outburst("player1")
        hold_outburst("player2")
        Bot.set_level("player1", "hard")
        Bot.set_level("player2", "hard")
        State.bot_players = { player1 = true, player2 = true }
        local log = driver({})
        local calls = 0
        Actions.perform_attack("A", "R", "melee", function()
            calls = calls + 1
        end)
        assert.are.equal(1, calls, chat())
        assert.are.equal(1, counters("R", "A"))
        assert.are.equal(0, #log, "no seat was prompted")
    end)

    it("FL1. the prompt is census class B and its answer is one-shot (retaliation roll)", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("E")
        die(9)
        hold_outburst("player1")
        local calls = 0
        Combat.resolve_retaliation("X", "E", function()
            calls = calls + 1
        end, "free_hit")
        local d = State.pending_decision
        assert.are.equal("proactive_swift_window", d and d.type, chat())
        assert.are.equal("after_attack_roll", d.context.step)
        assert.are.equal("player1", d.player_key)
        assert.are.equal("B", Flow.capture().pending.class)
        local cb = d.callback
        State.resolve_decision(nil)
        assert.are.equal(1, calls)
        pcall(cb, { card_name = OUTBURST })
        assert.are.equal(1, calls)
        assert.are.equal(1, count(State.players.player1.hand, OUTBURST))
    end)

    it("UI1. the HUD sentence names the attack kind", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        local texts = {}
        local real = UI.setAttribute
        _G.UI.setAttribute = function(id, attr, value)
            if id == "enginePromptText" and attr == "text" then
                table.insert(texts, value)
            end
            return real(id, attr, value)
        end
        local cases = {
            { kind = "retaliation", want = "after Boneclaw Raider's retaliation roll, before the result" },
            { kind = "free hit", want = "after Boneclaw Raider's free hit roll, before the result" },
            { kind = "Overwatch attack", want = "after Boneclaw Raider's Overwatch attack roll, before the result" },
            { kind = nil, want = "after Boneclaw Raider's attack roll, before the result" },
        }
        for i, c in ipairs(cases) do
            UI_Decision._show_proactive_swift_window({
                type = "proactive_swift_window",
                player_key = "player1",
                context = {
                    step = "after_attack_roll",
                    unit_id = "X",
                    attack_kind = c.kind,
                    available_swifts = { OUTBURST },
                },
            })
            local t = tostring(texts[i])
            assert.is_truthy(t:find(c.want, 1, true), tostring(c.kind) .. ": " .. t)
        end
        _G.UI.setAttribute = real
    end)
end)

-- ===========================================================================
describe("S146 R2 -- the Martyr's Blessing offer when the unit died to a spell", function()
    local function board()
        card_unit("B", "player1", { 0, 1, 0 }, HERALD, 1)
        card_unit("A", "player1", { 2.5, 1, 0 }, RAIDER, 2)
        card_unit("E", "player2", { -1.6, 1, 0 }, RAIDER)
        activate("E")
        die(19)
        State.players.player2.hand = { SWARM, OUTBURST }
        State.players.player2.echo = 20
        State.players.player1.hand = {}
    end

    it("MS1. Ravenous Swarm defeats the Herald: Outburst offered, A defeated before the heal", function()
        board()
        local log = driver({ steps = { martyrs_blessing = OUTBURST }, unit_pick = "A" })
        local calls = 0
        local r = Spells.play_spell("player2", SWARM, { "B", "E" }, function()
            calls = calls + 1
        end)
        assert.is_true(r and r.valid ~= false, tostring(r and r.reason))
        assert.is_nil(State.units.B, "fixture: the Swarm defeated B: " .. chat())
        assert.is_true(has(log, "martyrs_blessing:player2"), "offered inside the spell's resolution: " .. chat())
        assert.is_nil(State.units.A, "defeated before the heal: " .. chat())
        assert.are.equal(1, calls, "the outer spell finished exactly once")
        assert.are.equal(1, count(State.players.player2.discard, SWARM), "the outer card reached its pile")
        assert.are.equal(1, count(State.players.player2.discard, OUTBURST))
        assert.are.equal(0, #State.players.player2.hand)
        assert.are.equal(0, #Spells._open_tails, "no tail left open")
        assert.are.equal(0, ResolutionStack.depth(), "no frame left on the stack")
    end)

    it("MS2. a Pass inside the spell: the heal resolves, the outer spell finishes once", function()
        board()
        local log = driver({})
        local calls = 0
        Spells.play_spell("player2", SWARM, { "B", "E" }, function()
            calls = calls + 1
        end)
        assert.is_true(has(log, "martyrs_blessing:player2"), chat())
        assert.are.equal(7, State.units.A.health, "2 + 5")
        assert.are.equal(1, calls)
        assert.are.equal(1, count(State.players.player2.discard, SWARM))
        assert.are.equal(1, count(State.players.player2.hand, OUTBURST))
        assert.are.equal(0, #Spells._open_tails)
        assert.are.equal(0, ResolutionStack.depth())
    end)

    it("MS3. scoped: the after-roll offer still does not open inside a resolving spell", function()
        -- The Revenant's Counterattack answer to Trial of Stone's attack is a
        -- retaliation rolled INSIDE the spell's resolution: its seat (holding an
        -- Outburst) is not offered (R-9 unchanged for every step but R2's).
        card_unit("c", "player1", { -10, 1, 0 }, RAIDER)
        card_unit("au", "player1", { 0, 1, 0 }, AURIC)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT)
        activate("c")
        die(15)
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        hold_outburst("player2")
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "rv" })
        Spells.play_spell("player1", "Trial of Stone", { "au", "rv" })
        assert.are.equal(1, counters("rv", "au"), "fixture: the answer was rolled: " .. chat())
        assert.is_false(has(log, "after_attack_roll:player2"))
        assert.are.equal(1, count(State.players.player2.hand, OUTBURST))
    end)

    it("MS4. the dying Herald's own Protection is not offered against that Outburst (S147, driven live)", function()
        -- Live 2026-11-17: the Herald (Protection 3) was defeated, the Outburst
        -- at the Martyr's Blessing offer targeted the wounded ally, and the
        -- DEFEATED Herald's seat was asked whether the Herald absorbs it.
        board()
        driver({ steps = { martyrs_blessing = OUTBURST }, unit_pick = "A" })
        local inner = State._decision_auto_resolver
        local absorbs = {}
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                table.insert(absorbs, tostring(d.context and d.context.bearer_id))
                return { absorb = true }
            end
            return inner(d)
        end
        Spells.play_spell("player2", SWARM, { "B", "E" })
        assert.are.equal(0, #absorbs, "a defeated unit absorbs nothing: " .. table.concat(absorbs, ","))
        assert.is_nil(State.units.A, "A took the Outburst and is defeated before the heal: " .. chat())
    end)
end)

-- ===========================================================================
describe("S146 R3 -- Counterattack / Riposte answer the card attacks", function()
    it("TS1. Trial of Stone: attack, its answer, the return attack, its answer -- in that order", function()
        card_unit("c", "player1", { -10, 1, 0 }, RAIDER)
        card_unit("au", "player1", { 0, 1, 0 }, AURIC)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT)
        activate("c")
        die(15)
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        State.players.player2.hand = {}
        driver({})
        local calls = 0
        Spells.play_spell("player1", "Trial of Stone", { "au", "rv" }, function()
            calls = calls + 1
        end)
        local seq = {}
        for _, r in ipairs(rolls) do
            table.insert(seq, r.a .. ">" .. r.t .. (r.ret and ":answer" or ""))
        end
        assert.are.same({ "au>rv", "rv>au:answer", "rv>au", "au>rv:answer" }, seq, chat())
        -- au: 15 + 4 hits for 5 twice; rv: 15 + 2 hits for 4 twice.
        assert.are.equal(12 - 5 - 5, State.units.rv.health)
        assert.are.equal(20 - 4 - 4, State.units.au.health)
        assert.are.equal(1, calls, "the spell finished once")
    end)

    it("TS2. the ally's hit defeats the defender: no answer and no return attack", function()
        card_unit("c", "player1", { -10, 1, 0 }, RAIDER)
        card_unit("au", "player1", { 0, 1, 0 }, AURIC)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT, 3)
        activate("c")
        die(15)
        State.players.player1.hand = { "Trial of Stone" }
        State.players.player1.echo = 20
        driver({})
        Spells.play_spell("player1", "Trial of Stone", { "au", "rv" })
        assert.is_nil(State.units.rv)
        assert.are.equal(0, #swings, chat())
        assert.are.equal(1, #rolls)
    end)

    it(
        "TS3. Riposte answers the trial's GRAZE; the return graze against a unit with neither is not answered",
        function()
            card_unit("c", "player1", { -10, 1, 0 }, RAIDER)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("cu", "player2", { 1.6, 1, 0 }, CUSTODIAN)
            activate("c")
            die(7) -- X: 9 vs 11, a graze; cu: 9 vs 12, a graze
            State.players.player1.hand = { "Trial of Stone" }
            State.players.player1.echo = 20
            driver({})
            Spells.play_spell("player1", "Trial of Stone", { "X", "cu" })
            assert.are.equal("graze", last_roll("X", "cu").r.result_type, "fixture: a graze")
            assert.are.equal(1, counters("cu", "X"), chat())
            assert.are.equal(0, counters("X", "cu"))
        end
    )

    it("RT1. Rebounding Throw: a hit on a Counterattack unit within its reach is answered", function()
        -- S259: the thrower stands engaged with rv, so rv's free hit lands first (4) and the answer after (4):
        -- 30 health keeps the thrower standing for the item's return (before S259: no free hit, printed health).
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW, 30)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT)
        local ok = EffectRegistry.equip_attachment("xb", "Horned Helmet", nil, { reason = "transfer" })
        assert.is_true(ok and true or false, "fixture: equipped")
        activate("xb")
        die(15)
        State.players.player1.hand = { "Rebounding Throw" }
        State.players.player1.echo = 20
        driver({})
        local calls = 0
        Spells.play_spell("player1", "Rebounding Throw", { "xb", "rv", "Horned Helmet" }, function()
            calls = calls + 1
        end)
        assert.are.equal("hit", last_roll("xb", "rv").r.result_type, chat())
        assert.are.equal(1, counters("rv", "xb"), chat())
        assert.are.equal(1, count(State.players.player1.hand, "Horned Helmet"), "the item still comes back")
        assert.are.equal(1, calls)
    end)

    it("RT2. Rebounding Throw from outside the defender's melee reach: no answer", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("rv", "player2", { 4, 1, 0 }, REVENANT)
        EffectRegistry.equip_attachment("xb", "Horned Helmet", nil, { reason = "transfer" })
        activate("xb")
        die(15)
        State.players.player1.hand = { "Rebounding Throw" }
        State.players.player1.echo = 20
        driver({})
        Spells.play_spell("player1", "Rebounding Throw", { "xb", "rv", "Horned Helmet" })
        assert.are.equal("hit", last_roll("xb", "rv").r.result_type, chat())
        assert.are.equal(0, #swings)
    end)

    it("TP1. Tempest Scepter: an enemy on the line with Counterattack, within reach, answers", function()
        Legacies.register("player1", "Tempest Scepter")
        card_unit("lon", "player1", { 0, 1, 0 }, LONDRIEL)
        State.units.lon.attachments = { "Tempest Scepter" }
        card_unit("rv", "player2", { 0, 1, 1.6 }, REVENANT)
        card_unit("cu", "player2", { 0, 1, 9 }, CUSTODIAN)
        die(17)
        driver({})
        Events.fire("on_attack_resolved", { attacker_id = "lon", target_id = "cu", attack_type = "ranged" })
        assert.is_truthy(last_roll("lon", "rv"), "fixture: the path attack rolled: " .. chat())
        assert.are.equal(1, counters("rv", "lon"), chat())
    end)

    it("TP2. Tempest Scepter: an ALLY on the line is not answered (standing behaviour)", function()
        Legacies.register("player1", "Tempest Scepter")
        card_unit("lon", "player1", { 0, 1, 0 }, LONDRIEL)
        State.units.lon.attachments = { "Tempest Scepter" }
        card_unit("rv", "player1", { 0, 1, 1.6 }, REVENANT)
        card_unit("cu", "player2", { 0, 1, 9 }, CUSTODIAN)
        die(17)
        driver({})
        Events.fire("on_attack_resolved", { attacker_id = "lon", target_id = "cu", attack_type = "ranged" })
        assert.is_truthy(last_roll("lon", "rv"), chat())
        assert.are.equal(0, #swings)
    end)
end)

-- ===========================================================================
describe("S146 R4 -- standing behaviour pinned", function()
    it("NR1. a retaliation free hit is never answered by Counterattack", function()
        card_unit("E", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 1.6, 1, 0 }, REVENANT)
        activate("R")
        die(15)
        driver({})
        Combat.resolve_retaliation("E", "R", function() end, "free_hit")
        assert.are.equal("hit", last_roll("E", "R").r.result_type, "fixture: a hit")
        assert.are.equal(1, #swings, "only the free hit itself: " .. chat())
        Combat.resolve_retaliation("E", "R", function() end, "retaliation")
        assert.are.equal(2, #swings, "nor a triggered retaliation")
    end)

    it("NR2. an answer is not answered: two Counterattack units, one swing", function()
        card_unit("R", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 1.6, 1, 0 }, AURIC)
        activate("R")
        die(15)
        driver({})
        Actions.perform_attack("R", "A", "melee", function() end)
        assert.are.equal(1, counters("A", "R"), chat())
        assert.are.equal(0, counters("R", "A"))
        assert.are.equal(1, #swings)
    end)

    it("CG1. Riposte does not answer a critical graze (natural 1): paid and free attacks", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("cu", "player2", { 1.6, 1, 0 }, CUSTODIAN)
        activate("X")
        die(1)
        driver({})
        Actions.perform_attack("X", "cu", "melee", function() end)
        assert.are.equal("crit_graze", last_roll("X", "cu").r.result_type)
        assert.are.equal(0, #swings, chat())
        Actions._resolve_free_attack("X", "cu", "melee", nil, function() end)
        assert.are.equal(0, #swings, chat())
    end)

    it("SM1. effects others put on the MASTER count toward the Spirit Master attack", function()
        -- Griza ACC 4 vs Raider DEF 12. die 6: 10, a graze for 3. A +3 ACC
        -- on Griza: 13, a hit for 5; a granted Power 1 on Griza: +1.
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        Spells.arm_activation_effect("damage_and_buff", {
            target_id = "M",
            buff_stat = "acc",
            buff_value = 3,
            spell_name = "Brutal Outburst",
        })
        EffectRegistry.grant_skill("M", {
            source_id = "s146_spell:Power",
            skill_name = "Power",
            level = 1,
            source_type = "granted",
        })
        die(6)
        driver({})
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function() end)
        assert.are.equal(12 - 6, State.units.A.health, chat())
    end)
end)

-- ===========================================================================
-- S146 fix round (review MAJOR 1): the after-roll offer on the skill attacks,
-- Divine Retribution and the Tempest Scepter path attacks ("every attack
-- roll"). The seat of the ATTACKING unit; +3 ACC counts for that roll; a
-- removal by the Outburst ends that attack once, costs stay paid.
describe("S146 FX -- the after-roll offer on skill, Divine Retribution and Scepter rolls", function()
    local function skill(uid, name, targets)
        local calls, last = 0, nil
        APSkills.use_skill(uid, name, targets, function(r)
            calls = calls + 1
            last = r
        end)
        return calls, last
    end

    ---Board: `card` (player1) at the origin, an enemy Raider E at `epos`.
    local function one(card, epos, e_hp)
        card_unit("U", "player1", { 0, 1, 0 }, card)
        card_unit("E", "player2", epos or { 1.6, 1, 0 }, RAIDER, e_hp)
        activate("U")
        hold_outburst("player1")
        State.players.player2.hand = {}
    end

    local function offered_and_hit(log, kind, a, t)
        assert.is_true(has(log, "after_attack_roll:player1"), "offered: " .. chat())
        assert.are.equal(kind, log.ctx[1].attack_kind)
        local r = last_roll(a or "U", t or "E")
        assert.is_truthy(r, "rolled: " .. chat())
        assert.are.equal("hit", r.r.result_type, "the +3 ACC counted: " .. chat())
    end

    it("SK1. Wild Strike: offered to the attacker's seat; graze -> hit", function()
        one("Cabra Mauler") -- ACC 3 - 2; die 9: 10 vs 12; + 3: 13
        die(9)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local calls, res = skill("U", "Wild Strike", { "E" })
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.equal(1, calls)
        offered_and_hit(log, "Wild Strike attack")
    end)

    it("SK2. Wild Strike, the Outburst defeats the target: valid, cancelled, once; no ACC leak", function()
        one("Cabra Mauler", nil, 2)
        die(9)
        local ap0 = State.current_activation.ap
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls, res = skill("U", "Wild Strike", { "E" })
        assert.is_nil(State.units.E, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid and res.cancelled == true, tostring(res.reason))
        assert.is_true(State.current_activation.ap < ap0, "the AP stay spent")
        assert.is_nil(Events._handlers_by_source["wild_strike_acc:U"], "the -2 ACC handler is off")
        assert.is_nil(last_roll("U", "E"))
    end)

    it("SK3. Smite: offered; graze -> hit", function()
        one("Sigrith Andravos") -- ACC 5 + 2; die 3: 10 vs 12; + 3: 13
        die(3)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local _, res = skill("U", "Smite", { "E" })
        assert.is_true(res and res.valid, tostring(res and res.reason))
        offered_and_hit(log, "Smite attack")
    end)

    it("SK4. Onslaught: offered at the first roll; graze -> hit", function()
        one("Disgraced Kinship") -- ACC 2; die 9: 11 vs 12; + 3: 14
        die(9)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local _, res = skill("U", "Onslaught", { "E" })
        assert.is_true(res and res.valid, tostring(res and res.reason))
        offered_and_hit(log, "Onslaught attack")
    end)

    it("SK5. Onslaught, the Outburst defeats the first target: the sequence goes on to the next", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Disgraced Kinship")
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 2)
        card_unit("E2", "player2", { -1.6, 1, 0 }, RAIDER)
        activate("U")
        hold_outburst("player1")
        die(9)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls, res = skill("U", "Onslaught", { "E", "E2" })
        assert.is_nil(State.units.E, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_nil(last_roll("U", "E"), "the removed target's attack is not scored")
        assert.is_truthy(last_roll("U", "E2"), "the next attack rolled: " .. chat())
    end)

    it("SK6. Sweep: offered; graze -> hit", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Epher, the Setting Sun") -- ACC 3 - 2
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("E2", "player2", { -1.6, 1, 0 }, RAIDER)
        activate("U")
        hold_outburst("player1")
        die(9) -- 10 vs 12; + 3: 13
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local _, res = skill("U", "Sweep", { "E", "E2" })
        assert.is_true(res and res.valid, tostring(res and res.reason))
        offered_and_hit(log, "Sweep attack")
    end)

    it("SK7. Sweep, the Outburst defeats the first target: the second attack rolls, the -2 is off", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Epher, the Setting Sun")
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 2)
        card_unit("E2", "player2", { -1.6, 1, 0 }, RAIDER)
        activate("U")
        hold_outburst("player1")
        die(9)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls, res = skill("U", "Sweep", { "E", "E2" })
        assert.is_nil(State.units.E, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_truthy(last_roll("U", "E2"), chat())
        assert.is_nil(Events._handlers_by_source["sweep_acc:U"], "the -2 ACC handler is off")
    end)

    it("SK7b. Sweep, the Outburst defeats the SECOND target: ends once, the -2 is off", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Epher, the Setting Sun")
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER)
        card_unit("E2", "player2", { -1.6, 1, 0 }, RAIDER, 2)
        activate("U")
        hold_outburst("player1")
        die(9)
        -- Pass at the first roll, cast at the second.
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E2", cast_at = 2 })
        local calls, res = skill("U", "Sweep", { "E", "E2" })
        assert.is_nil(State.units.E2, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_truthy(last_roll("U", "E"), "the first attack was scored")
        assert.is_nil(last_roll("U", "E2"))
        assert.is_nil(Events._handlers_by_source["sweep_acc:U"], "the -2 ACC handler is off")
    end)

    it("SK8. Overwhelm: offered; graze -> hit", function()
        one("Reckless Researcher", { 3.5, 1, 0 }) -- ACC 3; die 7: 10; + 3: 13
        die(7)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local _, res = skill("U", "Overwhelm", { "E" })
        assert.is_true(res and res.valid, tostring(res and res.reason))
        offered_and_hit(log, "Overwhelm attack")
    end)

    it("SK9. Bombardment: offered; graze -> hit", function()
        one("Sek'Takar, Scarred Arsonist", { 5, 1, 0 }) -- ACC 3; die 7: 10; + 3: 13
        die(7)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local _, res = skill("U", "Bombardment", { "E" })
        assert.is_true(res and res.valid, tostring(res and res.reason))
        offered_and_hit(log, "Bombardment attack")
    end)

    it("SK10. Focused Blast (the shared skill-attack runner): offered; graze -> hit", function()
        one("Athan, Prime Decimator", { 6, 1, 0 }) -- ACC 4; die 6: 10; + 3: 13
        die(6)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local _, res = skill("U", "Focused Blast", { "E" })
        assert.is_true(res and res.valid, tostring(res and res.reason))
        offered_and_hit(log, "skill attack")
    end)

    it("SK11. Focused Blast, the Outburst defeats the target: valid, cancelled, once", function()
        one("Athan, Prime Decimator", { 6, 1, 0 }, 2)
        die(6)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls, res = skill("U", "Focused Blast", { "E" })
        assert.is_nil(State.units.E, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid and res.cancelled == true, tostring(res.reason))
        assert.is_nil(last_roll("U", "E"))
    end)

    it("SK12. a bot attacker: never prompted, the skill attack completes", function()
        one("Cabra Mauler")
        die(9)
        Bot.set_level("player1", "hard")
        State.bot_players = { player1 = true }
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local calls, res = skill("U", "Wild Strike", { "E" })
        assert.are.equal(0, #log)
        assert.are.equal(1, calls)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        assert.are.equal("graze", last_roll("U", "E").r.result_type)
    end)

    it("SM2. Spirit Master: the Spirit's seat is offered; the +3 on the Spirit counts", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        hold_outburst("player1")
        die(6) -- Griza ACC 4: 10 vs 12; + 3: 13, a hit for 5
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "P" })
        local calls, res = skill("M", "Spirit Master", { "P", "A" })
        assert.are.equal(1, calls)
        assert.is_true(res and res.valid, tostring(res and res.reason))
        offered_and_hit(log, "Spirit Master attack", "P", "A")
        assert.are.equal(12 - 5, State.units.A.health)
        assert.is_nil(next(EffectRegistry._open_loans), "the loan closed")
    end)

    it("SM3. Spirit Master, the Outburst defeats the target: the loan and forwarders close, once", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER, 2)
        activate("M")
        hold_outburst("player1")
        die(6)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "A" })
        local calls, res = skill("M", "Spirit Master", { "P", "A" })
        assert.is_nil(State.units.A, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid and res.cancelled == true, tostring(res.reason))
        assert.is_nil(next(EffectRegistry._open_loans), "the loan closed on the gone path")
        assert.is_nil(Events._handlers_by_source["spirit_master_acc:M"], "the forwarders are off")
        assert.is_truthy(EffectRegistry.has_skill("P", "Cleave"), "the Spirit's own Cleave is back")
    end)

    local function dr_board(en_hp)
        Legacies.register("player2", "Divine Retribution")
        card_unit("dr", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("en", "player1", { 1.6, 1, 0 }, RAIDER, en_hp)
        activate("en")
        hold_outburst("player2")
        State.players.player1.hand = {}
        die(9) -- dr ACC 2: 11 vs 12; + 3: 14
    end
    local function prevented()
        Events.fire(
            "on_damage_prevented",
            { target_id = "dr", original_amount = 4, source = "attack", source_unit_id = "en" }
        )
    end

    it("DR1. Divine Retribution's attack: the ally's seat is offered; graze -> hit", function()
        dr_board()
        local log = driver({
            steps = { after_attack_roll = OUTBURST },
            unit_pick = "dr",
            answers = { divine_retribution = { attack = true } },
        })
        prevented()
        assert.is_true(has(log, "after_attack_roll:player2"), chat())
        assert.are.equal("Divine Retribution attack", log.ctx[1].attack_kind)
        assert.are.equal("hit", last_roll("dr", "en").r.result_type, chat())
    end)

    it("DR2. Divine Retribution, the Outburst defeats its target: nothing scored, nothing pending", function()
        dr_board(2)
        driver({
            steps = { after_attack_roll = OUTBURST },
            unit_pick = "en",
            answers = { divine_retribution = { attack = true } },
        })
        -- The async shape: the reaction is a continuation of the damage drain,
        -- and its completion is that continuation's done().
        local ev = {
            target_id = "dr",
            original_amount = 4,
            source = "attack",
            source_unit_id = "en",
            continuations = {},
        }
        Events.fire("on_damage_prevented", ev)
        assert.are.equal(1, #ev.continuations, "fixture: the reaction queued")
        local done = 0
        ev.continuations[1](function()
            done = done + 1
        end)
        assert.is_nil(State.units.en, chat())
        assert.is_nil(last_roll("dr", "en"))
        assert.are.equal(1, done, "the reaction completed once")
        assert.is_nil(State.pending_decision, "the reaction finished")
    end)

    local function tp_board(rv_hp)
        Legacies.register("player1", "Tempest Scepter")
        card_unit("lon", "player1", { 0, 1, 0 }, LONDRIEL)
        State.units.lon.attachments = { "Tempest Scepter" }
        card_unit("rv", "player2", { 0, 1, 1.6 }, REVENANT, rv_hp)
        card_unit("r2", "player2", { 0, 1, 4 }, RAIDER)
        card_unit("cu", "player2", { 0, 1, 9 }, CUSTODIAN)
        activate("lon")
        hold_outburst("player1")
        State.players.player2.hand = {}
        die(7) -- Londriel ACC 4: 11 vs 12; + 3: 14
    end
    local function scepter()
        Events.fire("on_attack_resolved", { attacker_id = "lon", target_id = "cu", attack_type = "ranged" })
    end

    it("TP3. a Tempest Scepter path attack: the bearer's seat is offered; graze -> hit", function()
        tp_board()
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "lon" })
        scepter()
        assert.is_true(has(log, "after_attack_roll:player1"), chat())
        assert.are.equal("Tempest Scepter attack", log.ctx[1].attack_kind)
        assert.are.equal("hit", last_roll("lon", "rv").r.result_type, chat())
    end)

    it("TP4. the Outburst defeats a path unit: its attack is not scored, the next path attack rolls", function()
        tp_board(2)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "rv" })
        scepter()
        assert.is_nil(State.units.rv, chat())
        assert.is_nil(last_roll("lon", "rv"))
        assert.is_truthy(last_roll("lon", "r2"), "the path goes on: " .. chat())
    end)
end)

-- ===========================================================================
describe("S146 fix round -- the minors", function()
    it("GA1. the granted-AP attack's gone path: valid, cancelled, called back once", function()
        card_unit("cmd", "player1", { -6, 1, 0 }, RAIDER)
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 2)
        activate("cmd")
        table.insert(State.current_activation.granted_actions, { unit_id = "X", action = "ap_action", ap_budget = 1 })
        die(9)
        hold_outburst("player1")
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls, res = 0, nil
        Actions.execute_granted_ap_action("X", "attack", { target_id = "E", attack_type = "melee" }, function(r)
            calls = calls + 1
            res = r
        end)
        assert.is_nil(State.units.E, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
    end)

    it("FG2. Fang's gone path: valid, cancelled, called back once", function()
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 2)
        State.units.X.attachments = { "Fang of the Damned" }
        activate("X")
        die(9)
        hold_outburst("player1")
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls, res = 0, nil
        Actions.use_fang("X", "E", "melee", function(r)
            calls = calls + 1
            res = r
        end)
        assert.is_nil(State.units.E, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid == true and res.cancelled == true, tostring(res.reason))
    end)

    it("RT3. Rebounding Throw: a thrower the answer defeats loses the item (answer before the return)", function()
        -- S259: the thrower stands engaged with rv, so rv's free hit (4) lands before the throw: 6 health survives
        -- it and falls to the answer (4) after the throw (before S259: 2 health, no free hit).
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW, 6)
        card_unit("rv", "player2", { 1.6, 1, 0 }, REVENANT)
        EffectRegistry.equip_attachment("xb", "Horned Helmet", nil, { reason = "transfer" })
        activate("xb")
        die(15)
        State.players.player1.hand = { "Rebounding Throw" }
        State.players.player1.echo = 20
        driver({})
        local calls = 0
        Spells.play_spell("player1", "Rebounding Throw", { "xb", "rv", "Horned Helmet" }, function()
            calls = calls + 1
        end)
        assert.are.equal(1, counters("rv", "xb"), chat())
        assert.is_nil(State.units.xb, "the answer defeated the thrower: " .. chat())
        assert.are.equal(0, count(State.players.player1.hand, "Horned Helmet"), "not returned to the hand")
        assert.are.equal(1, calls)
    end)
end)
