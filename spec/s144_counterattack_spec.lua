-- S144 Q2 (round 7 U-7) -- Counterattack against a free / granted attack.
--
-- Card text (lua/cards.lua SKILL_DB["Counterattack"]): "Whenever a hit is
-- scored against this unit, it may retaliate after the damage resolves." It
-- names no attack kind.
-- July 2026 FAQ p15 ANDRAVON: "Q: Is the attack granted by Divine Retribution
-- a retaliation? A: No. ... Does that mean that the attack granted by Divine
-- Retribution against a unit with the Counterattack and/or Riposte abilities
-- would trigger that unit's respective ability? A: Yes." (built S125, pinned
-- by s125_july_faq_spec DR1-DR4.)
-- July 2026 FAQ p31 SPIRIT MASTER: "... that attack scores a hit against a
-- defender with Counterattack, does the defender perform their retaliation
-- against the unit with the ability or the Spirit who performed the attack?
-- A: The spirit who performed the attack."
-- game_rules.md section 6.6 Retaliation: "Cannot trigger further
-- retaliations." (no July source quoted for that line).
-- Older ruling R-13 (deferred_interactions.md): "a free attack (Cleave's
-- follow-up, Overwatch, Arcane Mirroring's mirrored basic attack) still
-- provokes none" -- below card text in the authority order.
--
-- Engine: Actions._resolve_free_attack (actions.lua) fires on_attack_resolved
-- with NO `retaliators` list and no `retaliate` option unless opts.provokes,
-- so the Counterattack template (templates.lua, effect "retaliate") appends
-- the bearer to a list nobody drains. Its callers: execute_granted_attack
-- (Battle Cry / Valorous Command / Dreadful Command / Arcane Mirroring),
-- Overwatch, the RETALIATION-Cleave drain (Phases._drain_retaliation_cleave),
-- and the reactive charge (opts.provokes = true: it does counter). The active
-- unit's own Cleave goes through Actions.perform_attack and DOES counter.
--
-- S145: _resolve_free_attack now seeds and drains `retaliators` for every
-- free attack (the `provokes` shape), so C2-C4 and C6 are answered.
--
-- Every unit a REAL CARD_DB row.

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

-- S145: the four S144 `known_bad` (pending) examples are fixed and live.

local REVENANT = "Armored Revenant" -- basic Spirit: Cleave, Counterattack; ACC 2, DEF 12, HP 12, POW 4/2
local AURIC = "Auric Evenhand" -- seeker: Counterattack; ACC 4, DEF 13, HP 20
local RAIDER = "Boneclaw Raider" -- elite, no skills that matter; ACC 2, DEF 12, HP 12
local XBOW = "Citadel Crossbowman" -- basic, ACC 3, RNG 8
local COMMANDER = "Warfront Commander" -- elite, Battle Cry
local WATCHER = "Arcane Sentinel" -- basic, Overwatch, RNG 10
local GRIZA = "Griza, Lingering Wound" -- seeker, Spirit Master
local SHADE = "Umberland Shade" -- basic Spirit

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

local real_print, real_ret, real_resume
local chat_lines = {}
local swings = {}
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_print = _G.printToAll
    chat_lines = {}
    _G.printToAll = function(m)
        table.insert(chat_lines, tostring(m))
    end
    -- Spy every retaliation (a Counterattack swing is kind "retaliation"; an
    -- engaged unit's provoked swing is "free_hit"), then run the real one.
    swings = {}
    real_ret = Combat.resolve_retaliation
    Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
        table.insert(swings, { rid = rid, tid = tid, kind = kind or "retaliation" })
        return real_ret(rid, tid, cb, kind, opts)
    end
    real_resume = Phases._resume_after_move
    Phases._resume_after_move = function() end
end)

after_each(function()
    Combat.resolve_retaliation = real_ret
    Phases._resume_after_move = real_resume
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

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

local function die(n)
    Combat._die_override = n
    Combat._die_override_persist = true
end

local function chat()
    return table.concat(chat_lines, " | ")
end

---Counterattack swings: `rid` retaliating (kind "retaliation") against `tid`.
local function counters(rid, tid)
    local n = 0
    for _, s in ipairs(swings) do
        if s.rid == rid and s.tid == tid and s.kind == "retaliation" then
            n = n + 1
        end
    end
    return n
end

---Answer every prompt: retaliation offers yes ({}), the Cleave pick `cleave_target`.
local function drive(cleave_target)
    State._decision_auto_resolver = function(entry)
        if entry.type == "cleave_attack" then
            return { target_id = cleave_target }
        end
        return {}
    end
end

describe("S144 Q2 -- Counterattack against free / granted attacks (U-7)", function()
    it("C0. control: a PAID melee hit on a Counterattack bearer is answered", function()
        card_unit("att", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rev", "player2", { 1.6, 1, 0 }, REVENANT)
        activate("att")
        drive()
        die(15) -- 15 + 2 vs DEF 12: a hit, 4 damage; the bearer survives
        Actions.perform_attack("att", "rev", "melee", function() end)
        assert.are.equal(12 - 4, State.units.rev.health, chat())
        assert.are.equal(1, counters("rev", "att"), chat())
    end)

    it("C1. today: a RETALIATION free hit on a Counterattack bearer is not answered (text vs GR 6.6)", function()
        -- The bearer is the active unit and provoked (moved / shot while
        -- engaged); the engaged enemy's free hit scores a hit. Counterattack's
        -- text would answer it; game_rules 6.6 "Cannot trigger further
        -- retaliations" says no. The engine follows 6.6 (on_retaliation_resolved
        -- never reaches the Counterattack template). Pinned, NOT judged: owner.
        card_unit("rev", "player2", { 0, 1, 0 }, REVENANT)
        card_unit("eng", "player1", { 1.6, 1, 0 }, RAIDER)
        activate("rev")
        drive()
        die(15)
        Combat.resolve_retaliation("eng", "rev", function() end, "free_hit")
        assert.are.equal(12 - 4, State.units.rev.health, "the free hit landed: " .. chat())
        assert.are.equal(0, counters("rev", "eng"), chat())
    end)

    local function granted_board()
        card_unit("cmd", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("rev", "player2", { 1.6, 1, 0 }, REVENANT)
        activate("cmd")
        die(15) -- 15 + 3 vs DEF 12: a hit, 3 damage
    end
    local function grant(action)
        local entry = { unit_id = "xb", action = action }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    -- S145: live (S144 pending: a granted attack never reached Counterattack;
    -- _resolve_free_attack drained no retaliators).
    it("C2. Valorous Command's granted MELEE hit on a Counterattack bearer is answered", function()
        granted_board()
        local entry = grant("attack")
        Phases._prompt_granted_attack(entry, function() end)
        drive() -- after the grant prompt: the resolver answers the offers it raises
        State.resolve_decision({ target_id = "rev", attack_type = "melee" })
        assert.are.equal(12 - 3, State.units.rev.health, "the granted hit landed: " .. chat())
        assert.are.equal(1, counters("rev", "xb"), chat())
    end)

    -- S145: live (S144 pending: a granted attack never reached Counterattack;
    -- _resolve_free_attack drained no retaliators).
    it("C3. Battle Cry's attack-or-move: the melee hit is answered", function()
        granted_board()
        local entry = grant("attack_or_move")
        Phases._prompt_granted_choice(entry, function() end)
        drive()
        State.resolve_decision({ target_id = "rev", attack_type = "melee" })
        assert.are.equal(12 - 3, State.units.rev.health, chat())
        assert.are.equal(1, counters("rev", "xb"), chat())
    end)

    -- S145: FLIPPED. S144 pinned 0 here (no answer); Counterattack's text
    -- ("Whenever a hit is scored against this unit, it may retaliate after the
    -- damage resolves.") names no attack kind. Now: answered once, after the
    -- granted damage (the counter-swing lands on the granted attacker).
    it("C3b. a granted hit is answered ONCE, after its damage (was: no answer)", function()
        granted_board()
        local entry = grant("attack")
        Phases._prompt_granted_attack(entry, function() end)
        drive()
        State.resolve_decision({ target_id = "rev", attack_type = "melee" })
        assert.are.equal(12 - 3, State.units.rev.health, chat())
        assert.are.equal(1, counters("rev", "xb"), chat())
        assert.is_true(State.units.xb.health < State.units.xb.max_health, "the counter-swing landed: " .. chat())
    end)

    -- S145: live (S144 pending: an Overwatch hit never reached Counterattack).
    it("C4. an Overwatch melee hit on a Counterattack mover that ended nearby is answered", function()
        card_unit("w", "player1", { 0, 1, 0 }, WATCHER)
        card_unit("rev", "player2", { 1.6, 1, 0 }, REVENANT)
        Engagement.update()
        die(15) -- 15 + 3 vs DEF 12, melee (preferred when nearby): 4 + 2
        Events.fire("on_move_resolved", { unit_id = "rev", destination = State.units.rev.position })
        assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type, chat())
        drive()
        State.resolve_decision({ overwatch = true })
        assert.is_true(State.units.rev.health < 12, "the Overwatch hit landed: " .. chat())
        assert.are.equal(1, counters("rev", "w"), chat())
    end)

    it("C5. the ACTIVE unit's Cleave free attack (Actions.perform_attack) is answered", function()
        card_unit("cl", "player1", { 0, 1, 0 }, REVENANT)
        card_unit("vic", "player2", { 1.6, 1, 0 }, RAIDER, 1)
        card_unit("au", "player2", { 0, 1, 1.6 }, AURIC)
        activate("cl")
        drive("au")
        die(15) -- kills vic; then 15 + 2 vs DEF 13 on Auric: a hit, 4 damage
        Actions.perform_attack("cl", "vic", "melee", function() end)
        assert.is_nil(State.units.vic, "the first attack defeated the victim: " .. chat())
        assert.are.equal(20 - 4, State.units.au.health, "the Cleave attack landed: " .. chat())
        assert.are.equal(1, counters("au", "cl"), chat())
    end)

    -- S145: live (S144 pending: a retaliation-Cleave free attack never reached
    -- Counterattack, Phases._drain_retaliation_cleave).
    it("C6. a RETALIATING unit's Cleave free attack on a Counterattack bearer is answered", function()
        -- The mover (active, p1) is 1 hp; the non-active Revenant's
        -- retaliation defeats it; Cleave offers a free melee attack on
        -- Auric (p1, nearby, Counterattack).
        card_unit("mv", "player1", { 0, 1, 0 }, RAIDER, 1)
        card_unit("cl", "player2", { 1.6, 1, 0 }, REVENANT)
        card_unit("au", "player1", { 1.6, 1, 1.6 }, AURIC)
        activate("mv")
        drive("au")
        die(15)
        Combat.resolve_retaliation("cl", "mv", function() end, "free_hit")
        assert.is_nil(State.units.mv, "the retaliation defeated the mover: " .. chat())
        assert.are.equal(20 - 4, State.units.au.health, "the Cleave attack landed: " .. chat())
        assert.are.equal(1, counters("au", "cl"), chat())
    end)

    it("C7. Spirit Master: the defender answers the SPIRIT that attacked (FAQ p31)", function()
        card_unit("m", "player1", { 0, 1, 0 }, GRIZA)
        card_unit("p", "player1", { 3, 1, 0 }, SHADE)
        card_unit("au", "player2", { 4.6, 1, 0 }, AURIC)
        assert.is_true(EffectRegistry.card_has_subtype(SHADE, "Spirit"), "fixture: a Spirit")
        activate("m")
        drive()
        die(15) -- Griza's ACC 4: 19 vs DEF 13, POW 5
        APSkills.use_skill("m", "Spirit Master", { "p", "au" }, function() end)
        assert.are.equal(20 - 5, State.units.au.health, "the Spirit's hit landed: " .. chat())
        assert.are.equal(1, counters("au", "p"), chat())
        assert.are.equal(0, counters("au", "m"), chat())
    end)
end)
