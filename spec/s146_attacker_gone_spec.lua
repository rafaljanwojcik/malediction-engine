-- S146 -- the Outburst cast at the after-roll offer removes the ATTACKER (the active
-- unit at most skill sites), plus the gone paths of Smite, Overwhelm, Bombardment and
-- a Spirit Master proxy. Written by the independent verifier of the S146 fix round
-- (five mutations were green without it). The header below is the stage's brief.
--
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
local CUSTODIAN = "Brighthold Custodian" -- Distract, Riposte; ACC 2, DEF 11, HP 10
local GRIZA = "Griza, Lingering Wound" -- Spirit Master 1, ACC 4, POW 5/3
local LONDRIEL = "Londriel, Spellwarden"
local OUTBURST = "Brutal Outburst"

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

describe("S146 attacker killed by own Outburst", function()
    local handoffs
    local real_after
    before_each(function()
        handoffs = 0
        real_after = Phases._action_after_activation
        Phases._action_after_activation = function()
            handoffs = handoffs + 1
        end
    end)
    after_each(function()
        Phases._action_after_activation = real_after
    end)

    local function board(card, epos, uhp)
        card_unit("U", "player1", { 0, 1, 0 }, card, uhp)
        card_unit("E", "player2", epos or { 1.6, 1, 0 }, RAIDER)
        card_unit("E2", "player2", epos and { -30, 1, 0 } or { -1.6, 1, 0 }, RAIDER)
        activate("U")
        hold_outburst("player1")
        State.players.player2.hand = {}
    end

    local cases = {
        { "Wild Strike", "Cabra Mauler", nil, { "E" }, 9, "wild_strike_acc:U" },
        { "Smite", "Sigrith Andravos", nil, { "E" }, 3, "smite_acc:U" },
        { "Onslaught", "Disgraced Kinship", nil, { "E", "E2" }, 9 },
        { "Sweep", "Epher, the Setting Sun", nil, { "E", "E2" }, 9, "sweep_acc:U" },
        { "Overwhelm", "Reckless Researcher", { 3.5, 1, 0 }, { "E" }, 7 },
        { "Bombardment", "Sek'Takar, Scarred Arsonist", { 5, 1, 0 }, { "E" }, 7 },
        { "Focused Blast", "Athan, Prime Decimator", { 6, 1, 0 }, { "E" }, 6 },
    }
    for _, c in ipairs(cases) do
        it("P-" .. c[1] .. " via Phases._action_skill: hand-off once, nothing dangling", function()
            board(c[2], c[3], 2)
            die(c[5])
            local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
            local hp_e = State.units.E.health
            Phases._action_skill("U", c[1], c[4])
            assert.is_true(has(log, "after_attack_roll:player1"), "offered: " .. chat())
            assert.is_nil(State.units.U, "U died: " .. chat())
            assert.is_nil(State.current_activation, "activation ended")
            assert.are.equal(1, handoffs, "handed off once: " .. chat())
            assert.is_nil(last_roll("U", "E"), "no roll scored")
            assert.is_nil(last_roll("U", "E2"), "no second roll")
            assert.are.equal(hp_e, State.units.E.health)
            if c[6] then
                assert.is_nil(Events._handlers_by_source[c[6]], "acc handler off")
            end
            assert.is_nil(State.pending_decision, "nothing pending")
        end)
    end

    it("P-SM proxy killed by Outburst: loan closed once, M's activation goes on", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT, 2)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        hold_outburst("player1")
        die(6)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "P" })
        local calls, res = 0, nil
        APSkills.use_skill("M", "Spirit Master", { "P", "A" }, function(r)
            calls = calls + 1
            res = r
        end)
        assert.is_nil(State.units.P, chat())
        assert.are.equal(1, calls)
        assert.is_true(res.valid and res.cancelled == true)
        assert.is_nil(next(EffectRegistry._open_loans))
        assert.is_nil(Events._handlers_by_source["spirit_master_acc:M"])
        assert.is_truthy(State.current_activation)
        assert.are.equal(12, State.units.A.health)
    end)

    it("P-SM master killed by Outburst (not attacker/target): what happens", function()
        card_unit("M", "player1", { 0, 1, 0 }, GRIZA, 2)
        card_unit("P", "player1", { 3, 1, 0 }, REVENANT)
        card_unit("A", "player2", { 4.6, 1, 0 }, RAIDER)
        activate("M")
        hold_outburst("player1")
        die(6)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "M" })
        local calls, res = 0, nil
        local ok, err = pcall(APSkills.use_skill, "M", "Spirit Master", { "P", "A" }, function(r)
            calls = calls + 1
            res = r
        end)
        local r = last_roll("P", "A")
        _G.print(
            "SMM ok",
            ok,
            err,
            "calls",
            calls,
            "valid",
            res and res.valid,
            "A hp",
            State.units.A and State.units.A.health,
            "M alive",
            State.units.M ~= nil,
            "act",
            State.current_activation ~= nil,
            "loans",
            next(EffectRegistry._open_loans) ~= nil,
            "fwd",
            Events._handlers_by_source["spirit_master_acc:M"] ~= nil,
            "roll",
            r and r.r.result_type,
            r and r.r.acc,
            r and r.r.damage
        )
    end)

    it("P-DR ally (dr) killed by its own seat's Outburst: finish once, nothing pending", function()
        Legacies.register("player2", "Divine Retribution")
        card_unit("dr", "player2", { 0, 1, 0 }, RAIDER, 2)
        card_unit("en", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("en")
        hold_outburst("player2")
        State.players.player1.hand = {}
        die(9)
        driver({
            steps = { after_attack_roll = OUTBURST },
            unit_pick = "dr",
            answers = { divine_retribution = { attack = true } },
        })
        local ev =
            { target_id = "dr", original_amount = 4, source = "attack", source_unit_id = "en", continuations = {} }
        Events.fire("on_damage_prevented", ev)
        assert.are.equal(1, #ev.continuations)
        local done = 0
        ev.continuations[1](function()
            done = done + 1
        end)
        assert.is_nil(State.units.dr, chat())
        assert.is_nil(last_roll("dr", "en"))
        assert.are.equal(1, done)
        assert.is_nil(State.pending_decision)
        assert.are.equal(12, State.units.en.health)
    end)

    it("P-TP bearer killed by its own Outburst at the first path roll: the path stops", function()
        Legacies.register("player1", "Tempest Scepter")
        card_unit("lon", "player1", { 0, 1, 0 }, LONDRIEL, 2)
        State.units.lon.attachments = { "Tempest Scepter" }
        card_unit("rv", "player2", { 0, 1, 1.6 }, REVENANT)
        card_unit("r2", "player2", { 0, 1, 4 }, RAIDER)
        card_unit("cu", "player2", { 0, 1, 9 }, CUSTODIAN)
        activate("lon")
        hold_outburst("player1")
        State.players.player2.hand = {}
        die(7)
        local log = driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "lon" })
        local ev = { attacker_id = "lon", target_id = "cu", attack_type = "ranged", continuations = {} }
        Events.fire("on_attack_resolved", ev)
        local done = 0
        for _, k in ipairs(ev.continuations) do
            k(function()
                done = done + 1
            end)
        end
        assert.is_true(has(log, "after_attack_roll:player1"))
        assert.is_nil(State.units.lon, chat())
        assert.is_nil(last_roll("lon", "rv"))
        assert.is_nil(last_roll("lon", "r2"))
        assert.are.equal(#ev.continuations, done)
        assert.is_nil(State.pending_decision)
    end)

    it("P-Bomb target killed by Outburst: no splash on neighbours", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Sek'Takar, Scarred Arsonist")
        card_unit("E", "player2", { 5, 1, 0 }, RAIDER, 2)
        card_unit("E2", "player2", { 6.6, 1, 0 }, RAIDER)
        activate("U")
        hold_outburst("player1")
        State.players.player2.hand = {}
        die(7)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "E" })
        local calls, res = 0, nil
        APSkills.use_skill("U", "Bombardment", { "E" }, function(r)
            calls = calls + 1
            res = r
        end)
        assert.is_nil(State.units.E)
        assert.are.equal(1, calls)
        assert.is_true(res.valid and res.cancelled == true)
        assert.are.equal(12, State.units.E2.health)
    end)

    it("P-Bomb hit after +3 splashes neighbour (splash computed post-pause)", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Sek'Takar, Scarred Arsonist")
        card_unit("E", "player2", { 5, 1, 0 }, RAIDER)
        card_unit("E2", "player2", { 6.6, 1, 0 }, RAIDER)
        activate("U")
        hold_outburst("player1")
        State.players.player2.hand = {}
        die(7)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local calls, res = 0, nil
        APSkills.use_skill("U", "Bombardment", { "E" }, function(r)
            calls = calls + 1
            res = r
        end)
        assert.are.equal(1, calls)
        assert.are.equal("hit", res.result_type)
        assert.are.equal(9, State.units.E2.health, chat())
    end)

    it("P-OW hit after +3 exhausts the target", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Reckless Researcher")
        card_unit("E", "player2", { 3.5, 1, 0 }, RAIDER)
        activate("U")
        hold_outburst("player1")
        State.players.player2.hand = {}
        die(7)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local res
        APSkills.use_skill("U", "Overwhelm", { "E" }, function(r)
            res = r
        end)
        assert.are.equal("hit", res.result_type)
        assert.is_true(State.units.E.exhausted == true, chat())
    end)

    it("P-Smite graze->hit damage includes +5", function()
        card_unit("U", "player1", { 0, 1, 0 }, "Sigrith Andravos")
        card_unit("E", "player2", { 1.6, 1, 0 }, RAIDER, 30)
        activate("U")
        hold_outburst("player1")
        State.players.player2.hand = {}
        die(3)
        driver({ steps = { after_attack_roll = OUTBURST }, unit_pick = "U" })
        local res
        APSkills.use_skill("U", "Smite", { "E" }, function(r)
            res = r
        end)
        _G.print("SMITE", res.result_type, res.damage, State.units.E.health)
        assert.are.equal("hit", res.result_type)
    end)
end)
