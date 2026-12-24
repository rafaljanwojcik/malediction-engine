-- S73 Stage B: MYSTIC REVERBERATION (Kar-Mamok, the liena precon's seeker).
--
-- "While this unit is exhausted, whenever you resolve a basic or elite spell
-- that affects this unit, you may repeat its effects on another unit within 6
-- inches." Zero engine code before S73 (it sat in UNIMPLEMENTED_SKILLS).
--
-- This file pins the listener (lua/effects/mystic_reverberation.lua) on the
-- seam Stage A1 built (Spells.slot_accepts / Spells.replay_effect /
-- `_walk_target_slots` opts.fixed / the on_spell_resolved payload fields) and
-- the prompt Stage A2 built (`mystic_reverberation`, Flow class B):
--
--   R. registration -- a BUILTIN skill, ONE engine-wide listener, no per-bearer
--      handler (so nothing leaks per defeat, register row RP-8's class);
--   G. the gate, one example per term (owner, rank, cancelled, alive,
--      `_defeating`, exhausted at the listener -- R2, affected, refused -- R3,
--      a legal substitute within 6" -- R1, once per resolution);
--   P. the prompt (shape, decline, junk, a stale pick, a bot seat);
--   C. the class dispatch, one real spell per class, and the fence that every
--      basic / elite DEFINITIONS row is in exactly one class;
--   X. the replay is not a cast (no echo, no on_spell_resolved -> no Essence
--      Burst chain), Spell Immunity on the substitute, a nested Rippling
--      Potential, the bearer defeated by the spell, two bearers, a reload;
--   T. A1's trap: a replayed SWIFT counts as a swift resolving for the three
--      action_resolved emitters.
--
-- Real CARD_DB units (Kar-Mamok by card name) and real Spells.DEFINITIONS.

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
-- S78: the pack channels' real defs (the build loads them after spells_swift),
-- so the CLASS fences below read what the game reads, not the S34 stubs.
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
require("effects.soul_mimicry") -- S78: its CLASS row is checked against its real def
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
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local real_prompt_action = Phases._prompt_action
local saved_print = nil

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    Phases._prompt_action = function() end
end)

after_each(function()
    State.set_bot_driving(false)
    _G.printToAll = saved_print
    Phases._prompt_action = real_prompt_action
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

-- =========================================================================
-- Fixtures
-- =========================================================================

local UNIT = "Boneclaw Raider" -- 12 HP, SPD 6, melee, no reaction to a heal or a spell hit

local function card_unit(id, owner, pos, opts)
    opts = opts or {}
    local card_name = opts.card_name or UNIT
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(opts.extra_skills or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = opts.health,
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
    local res = Actions.begin_activation(uid)
    assert(res and res.valid, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function cast(pk, name, targets)
    local got = {}
    local ret = Spells.play_spell(pk, name, targets, function(r)
        table.insert(got, r)
    end)
    return got, ret
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function entry_names(d)
    local out = {}
    for _, e in ipairs((d and d.context and d.context.entries) or {}) do
        table.insert(out, e.name)
    end
    return out
end

local function count_event(name)
    local n = { value = 0 }
    Events.on(name, function()
        n.value = n.value + 1
    end, { source_id = "s73b_probe_" .. name })
    return n
end

---Every raise of `mystic_reverberation` (set + enqueue), in order -- one per
---entry (enqueue_decision promotes into set_pending_decision: one prompt).
local function spy_raises()
    local seen = {}
    local seen_set = {}
    local real_set = State.set_pending_decision
    local real_enqueue = State.enqueue_decision
    State.set_pending_decision = function(entry, ...)
        if type(entry) == "table" and entry.type == "mystic_reverberation" and not seen_set[entry] then
            seen_set[entry] = true
            table.insert(seen, entry)
        end
        return real_set(entry, ...)
    end
    State.enqueue_decision = function(entry, ...)
        if type(entry) == "table" and entry.type == "mystic_reverberation" and not seen_set[entry] then
            seen_set[entry] = true
            table.insert(seen, entry)
        end
        return real_enqueue(entry, ...)
    end
    return seen
end

local function chat_spy()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function chat_count(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if l:find(needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function count_in(list, card)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == card then
            n = n + 1
        end
    end
    return n
end

-- Kar-Mamok (Red, 6/14) ACTIVE (so exhausted), a damaged Red ally 4" away, a
-- Red ally 20" away, a Blue enemy 4" away (not engaged), 20 echo each.
local function board()
    card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 6 })
    card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
    card_unit("far", "player1", { 0, 1, 20 }, { health = 4 })
    card_unit("e1", "player2", { 4, 1, 0 }, { health = 4 })
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.deck = { "Healing Light", "Healing Light", "Healing Light" }
    State.players.player2.deck = { "Healing Light", "Healing Light", "Healing Light" }
    Engagement.update()
    activate("k")
end

---A bare on_spell_resolved, for the gate terms no real cast can isolate.
local function fire(over)
    local p = {
        player_key = "player1",
        card_name = "Healing Light",
        card_type = "channel",
        targets = { "k" },
        cancelled = false,
        spell_cost = 2,
        healed_ids = { "k" },
        effect = "heal",
        dispatched_targets = { "k" },
        trigger_context = nil,
        affected = { k = { damage = 0, healed = 5 } },
    }
    for key, v in pairs(over or {}) do
        p[key] = v
    end
    Events.fire_async("on_spell_resolved", p, function() end)
    return p
end

-- =========================================================================
-- R. Registration
-- =========================================================================
describe("S73 MR: registration", function()
    it("R1. Mystic Reverberation is built in: out of UNIMPLEMENTED_SKILLS, a BUILTIN, implemented", function()
        assert.is_nil(EffectRegistry.UNIMPLEMENTED_SKILLS["Mystic Reverberation"])
        assert.is_true(EffectRegistry.BUILTIN_SKILLS["Mystic Reverberation"])
        assert.is_true(EffectRegistry.is_skill_implemented("Mystic Reverberation"))
    end)

    local function mr_handlers()
        local n = 0
        for _, h in ipairs(Events._handlers["on_spell_resolved"] or {}) do
            if h.source_id == MysticReverberation.SOURCE_ID then
                n = n + 1
            end
        end
        return n
    end

    it("R2. ONE engine-wide listener: reset twice, a rehydrate, a wiped bus + reset all leave exactly one", function()
        assert.is_not_nil(
            PRISTINE_EVENTS.handlers_by_source[MysticReverberation.SOURCE_ID],
            "registered at MODULE LOAD (the pristine snapshot TTS's onLoad captures carries it)"
        )
        assert.are.equal(1, mr_handlers())
        EffectRegistry.reset()
        EffectRegistry.reset()
        assert.are.equal(1, mr_handlers(), "reset is idempotent")
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(1, mr_handlers(), "rehydrate is idempotent")
        Events.reset()
        assert.are.equal(0, mr_handlers())
        EffectRegistry.reset()
        assert.are.equal(1, mr_handlers(), "EffectRegistry.reset re-arms it after a wiped bus (the harness's s21_env)")
        Events.reset()
        EffectRegistry.rehydrate_after_load()
        assert.are.equal(1, mr_handlers(), "and so does a reload's rehydrate")
    end)

    it("R3. no handler per bearer: deploying and defeating a Kar-Mamok leaves the bus unchanged", function()
        local before = #(Events._handlers["on_spell_resolved"] or {})
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok" })
        assert.are.equal(before, #(Events._handlers["on_spell_resolved"] or {}), "deploy adds none")
        Combat.process_defeat("k", nil, function() end)
        assert.is_nil(State.units.k)
        assert.are.equal(before, #(Events._handlers["on_spell_resolved"] or {}), "defeat leaks none")
    end)
end)

-- =========================================================================
-- G. The gate -- each term its own example
-- =========================================================================
describe("S73 MR: the gate", function()
    it("G0. the control: the owner's Healing Light on the exhausted Kar-Mamok raises the prompt", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
    end)

    it("G1. an ENEMY's spell on Kar-Mamok is ignored ('you resolve')", function()
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 10 })
        card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
        card_unit("e1", "player2", { 4, 1, 0 })
        State.units.k.exhausted = true -- Kar-Mamok activated earlier this round
        State.players.player2.echo = 20
        Engagement.update()
        activate("e1")
        hand("player2", "Forced March")
        local raises = spy_raises()
        local got = cast("player2", "Forced March", { "k" })
        assert.are.equal(8, State.units.k.health, "fixture: the spell landed on Kar-Mamok")
        assert.are.equal(0, #raises)
        assert.are.equal(1, #got)
    end)

    it("G2. a UNIQUE spell on Kar-Mamok is ignored (basic or elite only): Rites of Healing", function()
        board()
        hand("player1", "Rites of Healing")
        local raises = spy_raises()
        local got = cast("player1", "Rites of Healing", { "single", "k" })
        assert.is_true(got[1] and got[1].valid or false, "fixture: the unique cast resolved")
        assert.are.equal(14, State.units.k.health, "fixture: it healed Kar-Mamok")
        assert.are.equal(0, #raises)
    end)

    it("G3. a CANCELLED resolution is ignored even with Kar-Mamok in the dispatched slots", function()
        board()
        local raises = spy_raises()
        fire({ cancelled = true })
        assert.are.equal(0, #raises)
        fire({ cancelled = false })
        assert.are.equal(1, #raises, "the control: the same payload uncancelled raises")
    end)

    it(
        "G3b. a channel cast VOIDED by Kar-Mamok's Spell Immunity does not prompt (cancelled=false, {} dispatched)",
        function()
            card_unit("k", "player1", { 0, 1, 0 }, {
                card_name = "Kar-Mamok",
                health = 6,
                extra_skills = { { name = "Spell Immunity", level = 1 } }, -- a grant: Kar-Mamok prints none
            })
            card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
            State.players.player1.echo = 20
            Engagement.update()
            activate("k")
            hand("player1", "Healing Light")
            local raises = spy_raises()
            local payloads = {}
            Events.on("on_spell_resolved", function(d)
                table.insert(payloads, d)
            end, { source_id = "s73b_void_probe" })
            local got = cast("player1", "Healing Light", { "k" })
            assert.are.equal("spell_immunity", pending_type())
            State.resolve_decision({ ignore = true })
            assert.are.equal(6, State.units.k.health, "fixture: Kar-Mamok ignored the heal")
            assert.is_false(payloads[1].cancelled, "fixture: a channel void reports cancelled = false")
            assert.are.same({}, payloads[1].dispatched_targets, "fixture: and nothing dispatched")
            assert.are.equal(0, #raises)
            assert.are.equal(1, #got)
        end
    )

    it("G4a. a Kar-Mamok the spell DEFEATED does not reverberate (Forced March at 2 health)", function()
        board()
        State.units.k.health = 2
        hand("player1", "Forced March")
        local raises = spy_raises()
        cast("player1", "Forced March", { "k" })
        assert.is_nil(State.units.k, "fixture: the spell defeated Kar-Mamok")
        assert.are.equal(0, #raises)
    end)

    it("G4b. a Kar-Mamok mid-defeat (`_defeating`) does not reverberate", function()
        board()
        State.units.k._defeating = true
        local raises = spy_raises()
        fire()
        assert.are.equal(0, #raises)
    end)

    it("G4c. a Kar-Mamok at 0 health does not reverberate", function()
        board()
        State.units.k.health = 0
        local raises = spy_raises()
        fire()
        assert.are.equal(0, #raises)
    end)

    it("G5. a REFRESHED Kar-Mamok does not reverberate (another ally is the active unit)", function()
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 6 })
        card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
        State.players.player1.echo = 20
        Engagement.update()
        activate("a1")
        assert.is_false(State.units.k.exhausted == true, "fixture: Kar-Mamok is refreshed")
        hand("player1", "Healing Light")
        local raises = spy_raises()
        cast("player1", "Healing Light", { "k" })
        assert.are.equal(11, State.units.k.health, "fixture: healed")
        assert.are.equal(0, #raises)
    end)

    it("G6. a spell that does NOT affect Kar-Mamok is ignored (Healing Light on the ally)", function()
        board()
        hand("player1", "Healing Light")
        local raises = spy_raises()
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal(9, State.units.a1.health, "fixture: healed the ally")
        assert.are.equal(0, #raises)
    end)

    it("G7. R2 -- a Second Wind that REFRESHES Kar-Mamok cannot reverberate; one that does not, can", function()
        board()
        card_unit("e2", "player2", { 20, 1, -20 })
        card_unit("e3", "player2", { -20, 1, -20 })
        card_unit("e4", "player2", { -20, 1, 20 })
        hand("player1", "Second Wind")
        local raises = spy_raises()
        cast("player1", "Second Wind", { "k" })
        assert.is_false(State.units.k.exhausted, "fixture: 3 allies vs 4 enemies: refreshed")
        assert.are.equal(0, #raises)
    end)

    it("G7b. R2 control -- Second Wind that does NOT refresh (not outnumbered) offers the prompt", function()
        board()
        hand("player1", "Second Wind")
        local raises = spy_raises()
        cast("player1", "Second Wind", { "k" })
        assert.is_true(State.units.k.exhausted, "fixture: 3 allies vs 1 enemy: no refresh")
        assert.are.equal(1, #raises)
        assert.are.same({ "a1" }, entry_names(raises[1]))
    end)

    it("G8. R3 -- a refused spell prints ONE chat line and raises nothing", function()
        board()
        local lines = chat_spy()
        local raises = spy_raises()
        fire({
            card_name = "Somber Surrender",
            card_type = "swift",
            effect = "sacrifice_heal",
            dispatched_targets = { "k", "a1", 2 },
            affected = { k = { damage = 2, healed = 0 } },
        })
        assert.are.equal(0, #raises)
        assert.are.equal(1, chat_count(lines, "[Mystic Reverberation] Somber Surrender cannot be reverberated"))
    end)

    it("G8b. the refused line is printed only when every other term passed (here: no substitute)", function()
        board()
        State.units.a1.position = { 0, 1, 30 }
        Engagement.update()
        local lines = chat_spy()
        fire({
            card_name = "Somber Surrender",
            card_type = "swift",
            effect = "sacrifice_heal",
            dispatched_targets = { "k", "far", 2 },
        })
        assert.are.equal(0, chat_count(lines, "cannot be reverberated"))
    end)

    it(
        "G9. R1 -- only a LEGAL target for Kar-Mamok's slot within 6 inches: Healing Light offers allies only",
        function()
            board()
            hand("player1", "Healing Light")
            cast("player1", "Healing Light", { "k" })
            assert.are.same({ "a1" }, entry_names(State.pending_decision), "not the enemy, not the ally 20 inches away")
        end
    )

    it("G9b. R1 -- Forced March (any unit) offers the enemy too", function()
        board()
        hand("player1", "Forced March")
        cast("player1", "Forced March", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.same({ "a1", "e1" }, entry_names(State.pending_decision))
    end)

    it("G9c. no legal substitute within 6 inches -> no prompt", function()
        board()
        State.units.a1.position = { 0, 1, 30 }
        Engagement.update()
        hand("player1", "Healing Light")
        local raises = spy_raises()
        local got = cast("player1", "Healing Light", { "k" })
        assert.are.equal(0, #raises)
        assert.are.equal(1, #got, "the cast completed without a prompt")
    end)

    it("G11. a no_unit spell never reverberates, even with spell damage recorded on Kar-Mamok", function()
        board()
        local raises = spy_raises()
        fire({
            -- S78: was Crackling Trap, a no_unit stub until the pack channels
            -- were built (it is aoe now); Mind Harvest is still no_unit.
            card_name = "Mind Harvest",
            effect = "mind_harvest",
            dispatched_targets = {},
            -- S73 fix round: a victim is read off `requested_damage` (struck).
            affected = { k = { damage = 2, healed = 0, requested_damage = 2 } },
        })
        assert.are.equal(0, #raises)
        fire({
            card_name = "Forced March",
            effect = "damage_and_buff",
            dispatched_targets = {},
            affected = { k = { damage = 2, healed = 0, requested_damage = 2 } },
        })
        assert.are.equal(1, #raises, "the control: the same record under a classed spell is a victim")
    end)

    it("G10. once per spell resolution: one prompt, and answering it raises no second one", function()
        board()
        hand("player1", "Healing Light")
        local raises = spy_raises()
        cast("player1", "Healing Light", { "k" })
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(1, #raises)
        assert.is_nil(State.pending_decision)
    end)
end)

-- =========================================================================
-- P. The prompt
-- =========================================================================
describe("S73 MR: the prompt", function()
    it("P1. shape: player_key, card_name, bearer_id, entries (label + unit id), sorted", function()
        board()
        hand("player1", "Forced March")
        cast("player1", "Forced March", { "k" })
        local d = State.pending_decision
        assert.are.equal("mystic_reverberation", d.type)
        assert.are.equal("player1", d.player_key)
        assert.is_nil(d.player, "the seat rides in player_key (A2)")
        assert.are.equal("Forced March", d.context.card_name)
        assert.are.equal("k", d.context.bearer_id)
        assert.are.same({
            { label = "Boneclaw Raider", name = "a1" },
            { label = "Boneclaw Raider", name = "e1" },
        }, d.context.entries)
    end)

    it("P2. Decline repeats nothing; the cast completes once", function()
        board()
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "k" })
        assert.are.equal(0, #got, "the cast waits on the prompt")
        State.resolve_decision("decline")
        assert.are.equal(4, State.units.a1.health)
        assert.are.equal(1, #got)
        assert.is_nil(State.pending_decision)
    end)

    it("P3. a junk answer, and a unit not in the entries, decline", function()
        board()
        hand("player1", "Healing Light", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        State.resolve_decision(42)
        assert.are.equal(4, State.units.a1.health)
        assert.are.equal(4, State.units.far.health)
        State.units.k.health = 6
        State.current_activation.channel_played = false
        State.current_activation.channels_played_from_hand = 0
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision({ card_name = "far" })
        assert.are.equal(4, State.units.far.health, "out of range: not a legal pick")
        assert.are.equal(4, State.units.a1.health)
    end)

    it("P4. a pick no longer legal at ANSWER time declines (the ally moved out of range)", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        State.units.a1.position = { 0, 1, 30 }
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(4, State.units.a1.health)
        assert.is_nil(State.pending_decision)
    end)

    it("P5 (FLIPPED S92). a BOT seat is asked; its decline repeats nothing, the cast completes", function()
        State.set_bot_driving(true) -- the bot loop answers (M5-ctl-10)
        -- S92 (M5-ctl-3) FLIPPED: the engine's bot gate is gone -- a bot seat is
        -- asked like any seat and answers through the pending decision (Bot.tick).
        board()
        State.bot_players = { player1 = true }
        hand("player1", "Healing Light")
        local raises = spy_raises()
        local got = cast("player1", "Healing Light", { "k" })
        -- catches: the mystic_reverberation bot gate back
        assert.are.equal(1, #raises)
        State.resolve_decision("decline")
        assert.are.equal(4, State.units.a1.health)
        assert.are.equal(1, #got)
    end)

    it("P5u (undriven). a BOT seat is never asked: it declines, nothing repeats, the cast completes", function()
        -- S92 (M5-ctl-10): the roster marks the seat but no bot loop drives
        -- it, so the engine keeps the old gate -- the original pin, kept.
        board()
        State.bot_players = { player1 = true }
        hand("player1", "Healing Light")
        local raises = spy_raises()
        local got = cast("player1", "Healing Light", { "k" })
        assert.are.equal(0, #raises)
        assert.are.equal(4, State.units.a1.health)
        assert.are.equal(1, #got)
    end)

    it("P7. a clobbered offer is rescued and re-validated: a unit that left range is dropped", function()
        board()
        hand("player1", "Forced March")
        local got = cast("player1", "Forced March", { "k" })
        assert.are.same({ "a1", "e1" }, entry_names(State.pending_decision))
        local mr = State.pending_decision
        State.units.e1.position = { 30, 1, 0 }
        local answered = 0
        State.set_pending_decision({
            type = "die_roll",
            player_key = "player1",
            context = {},
            callback = function()
                answered = answered + 1
            end,
        })
        assert.are.equal("die_roll", pending_type(), "fixture: the offer was clobbered")
        State.resolve_decision(5)
        assert.are.equal(1, answered)
        assert.are.equal(mr, State.pending_decision, "the offer came back")
        assert.are.same({ "a1" }, entry_names(State.pending_decision), "re-validated: e1 left range")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(1, #got)
    end)

    it("P6. an unrenderable prompt (on_refused) declines and the cast completes once", function()
        board()
        State._on_pending_decision = function(d)
            if d.type == "mystic_reverberation" then
                error("render fault")
            end
        end
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "k" })
        assert.are.equal(4, State.units.a1.health)
        assert.are.equal(1, #got)
    end)
end)

-- =========================================================================
-- C. The class dispatch
-- =========================================================================
describe("S73 MR: the classes", function()
    it("C1. SWAP (Healing Light): the substitute is healed, echo charged once, the card discarded once", function()
        board()
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "k" })
        assert.are.equal(11, State.units.k.health, "the spell landed first")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.a1.health, "repeated on the ally: 4 + 5")
        assert.are.equal(1, #got)
        assert.is_true(got[1].valid)
        assert.are.equal(18, State.players.player1.echo, "2 echo, once")
        assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
        assert.are.equal(0, ResolutionStack.depth())
    end)

    local function trample_board()
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 0, 1, 4 })
        card_unit("e1", "player2", { 15, 1, -15 })
        State.players.player1.echo = 20
        State.players.player1.deck = { "Healing Light" }
        Engagement.update()
        activate("k")
    end

    it("C2a. SWAP+REWALK (Trample Through): the substitute is fixed, the POSITION is re-asked, it shifts", function()
        trample_board()
        hand("player1", "Trample Through")
        local got = cast("player1", "Trample Through", { "k", { -4, 1, 0 } })
        assert.are.same({ -4, 1, 0 }, State.units.k.position, "fixture: Kar-Mamok shifted")
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.same({ "a1" }, entry_names(State.pending_decision))
        State.resolve_decision({ card_name = "a1" })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_slot_position", d and d.type, "the destination is asked again")
        assert.are.equal("a1", d.context.unit_id, "for the SUBSTITUTE")
        State.resolve_decision({ destination = { 0, 1, 8 } })
        assert.are.same({ 0, 1, 8 }, State.units.a1.position, "the substitute shifted")
        assert.are.equal(1, #got)
        assert.are.equal(17, State.players.player1.echo, "3 echo, once")
        assert.are.equal(1, count_in(State.players.player1.discard, "Trample Through"))
        assert.is_nil(State.pending_decision)
    end)

    it("C2b. SWAP+REWALK, cancelling the re-asked position repeats nothing and completes once", function()
        trample_board()
        hand("player1", "Trample Through")
        local got = cast("player1", "Trample Through", { "k", { -4, 1, 0 } })
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal("action_select_spell_slot_position", pending_type())
        State.resolve_decision("cancel")
        assert.are.same({ 0, 1, 4 }, State.units.a1.position)
        assert.are.equal(1, #got)
    end)

    local function trial_board(with_s)
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("d", "player2", { 1.5, 1, 0 })
        if with_s then
            card_unit("s", "player1", { 1.5, 1, 1.5 })
        end
        card_unit("t", "player1", { -4, 1, 0 }) -- within 6 of Kar-Mamok, out of the defender's melee
        State.players.player1.echo = 20
        State.players.player1.deck = { "Healing Light", "Healing Light" }
        State.players.player2.deck = { "Healing Light", "Healing Light" }
        Engagement.update()
        activate("k")
    end

    it("C2c. Trial of Stone: the defender is RE-VALIDATED -- only an ally in its melee is offered", function()
        trial_board(true)
        hand("player1", "Trial of Stone")
        local got = cast("player1", "Trial of Stone", { "k", "d" })
        assert.are.equal("die_roll", pending_type())
        State.resolve_decision(1)
        assert.are.equal("die_roll", pending_type(), "the defender's swing")
        State.resolve_decision(1)
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.same({ "s" }, entry_names(State.pending_decision), "t is out of the defender's melee")
        local hp = State.units.d.health
        State.resolve_decision({ card_name = "s" })
        assert.are.equal("die_roll", pending_type(), "the substitute's attack, against the SAME defender")
        State.resolve_decision(20)
        assert.are.equal("die_roll", pending_type())
        State.resolve_decision(1)
        assert.is_true(State.units.d.health < hp, "the substitute hit the defender")
        assert.are.equal(1, #got)
        assert.are.equal(18, State.players.player1.echo, "2 echo, once")
    end)

    it("C2d. Trial of Stone: an ally out of the defender's melee is no substitute -> no prompt", function()
        trial_board(false)
        hand("player1", "Trial of Stone")
        local raises = spy_raises()
        local got = cast("player1", "Trial of Stone", { "k", "d" })
        State.resolve_decision(1)
        State.resolve_decision(1)
        assert.are.equal(0, #raises)
        assert.are.equal(1, #got)
    end)

    it("C3a. AOE ATOM (Heartstab Blast): Kar-Mamok a VICTIM -> its damage to the substitute, which dies", function()
        card_unit("a2", "player1", { 10, 1, 0 })
        card_unit("k", "player1", { 11.4, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("v", "player2", { 17, 1, 0 }, { health = 3 })
        card_unit("act", "player1", { -20, 1, -20 })
        State.players.player1.echo = 20
        Engagement.update()
        State.units.k.exhausted = true -- Kar-Mamok activated earlier this round
        activate("act")
        hand("player1", "Heartstab Blast")
        local got = cast("player1", "Heartstab Blast", { "a2" })
        assert.are.equal(11, State.units.k.health, "fixture: Kar-Mamok took the blast's 3")
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.same({ "a2", "v" }, entry_names(State.pending_decision), "any unit within 6 inches")
        State.resolve_decision({ card_name = "v" })
        assert.is_nil(State.units.v, "3 damage, through process_defeat")
        assert.are.equal(1, #got)
    end)

    it("C3c. AOE ATOM: exactly the damage Kar-Mamok took; an immune substitute is asked and spared", function()
        local function blast_board(sub_card, sub_health)
            card_unit("a2", "player1", { 10, 1, 0 })
            card_unit("k", "player1", { 11.4, 1, 0 }, { card_name = "Kar-Mamok" })
            card_unit("v", "player2", { 17, 1, 0 }, { card_name = sub_card, health = sub_health })
            card_unit("act", "player1", { -20, 1, -20 })
            State.players.player1.echo = 20
            Engagement.update()
            State.units.k.exhausted = true
            activate("act")
            hand("player1", "Heartstab Blast")
            cast("player1", "Heartstab Blast", { "a2" })
            assert.are.equal("mystic_reverberation", pending_type())
            State.resolve_decision({ card_name = "v" })
        end
        blast_board(UNIT, 5)
        assert.are.equal(2, State.units.v.health, "3 damage: the amount Kar-Mamok took")
        reset_all()
        blast_board("Gateway Guardian", 5)
        assert.are.equal("spell_immunity", pending_type(), "the substitute is asked")
        State.resolve_decision({ ignore = true })
        assert.are.equal(5, State.units.v.health)
        assert.is_nil(State.pending_decision)
    end)

    it("C3b. AOE (Heartstab Blast) with Kar-Mamok the ANCHOR: the blast is repeated around the substitute", function()
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 0, 1, 5 })
        card_unit("x", "player2", { 0, 1, 6.4 })
        State.players.player1.echo = 20
        Engagement.update()
        activate("k")
        hand("player1", "Heartstab Blast")
        cast("player1", "Heartstab Blast", { "k" })
        assert.are.equal(12, State.units.x.health, "fixture: x is not near Kar-Mamok")
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.x.health, "the blast around the substitute hit x")
        assert.are.equal(12, State.units.a1.health, "the anchor takes no damage")
    end)

    it("C4. MIRROR (Arcane Mirroring): the substitute repeats the mirrored attack, with the trigger", function()
        card_unit("E", "player2", { 0, 1, 0 })
        card_unit("T", "player1", { 0, 1, 1.4 })
        card_unit("k", "player1", { 0, 1, -1.4 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 1.4, 1, 0 })
        Engagement.update()
        State.units.k.exhausted = true -- Kar-Mamok activated earlier this round
        State.players.player1.echo = 10
        hand("player1", "Arcane Mirroring")
        activate("E")
        Combat._die_override = 10
        Combat._die_override_persist = true
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                State._decision_auto_resolver = nil
                return { card_name = "Arcane Mirroring", targets = { "k" } }
            end
            return nil
        end
        Phases._action_attack("E", "T", "melee")
        assert.are.equal("action_granted_attack_target", pending_type(), "Kar-Mamok's mirrored attack")
        local hp0 = State.units.E.health
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        local hp1 = State.units.E.health
        assert.is_true(hp1 < hp0, "fixture: Kar-Mamok's mirror hit")
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.equal("Arcane Mirroring", State.pending_decision.context.card_name)
        local names = entry_names(State.pending_decision)
        assert.is_true(names[1] == "T" and names[2] == "a1", "allies that can make the mirrored attack")
        State.resolve_decision({ card_name = "a1" })
        local d = State.pending_decision
        assert.are.equal("action_granted_attack_target", d and d.type, "the substitute's mirrored attack")
        assert.are.equal("a1", d.context.unit_id)
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        assert.is_true((State.units.E and State.units.E.health or 0) < hp1, "the substitute hit too")
        assert.are.equal(7, State.players.player1.echo, "3 echo, once")
        assert.are.equal(1, count_in(State.players.player1.discard, "Arcane Mirroring"))
        assert.are.equal(0, ResolutionStack.depth())
    end)

    -- -------------------------------------------------------------------
    -- The class fence
    -- -------------------------------------------------------------------
    local function basic_or_elite_rows()
        local out = {}
        for name in pairs(Spells.DEFINITIONS) do
            if Spells.is_basic_or_elite(CARD_DB[name]) then
                table.insert(out, name)
            end
        end
        table.sort(out)
        return out
    end

    local VALID = { swap = true, rewalk = true, part = true, aoe = true, mirror = true, refused = true, no_unit = true }

    it("F1. EVERY basic / elite DEFINITIONS row has exactly one class, and no class row is anything else", function()
        local rows = basic_or_elite_rows()
        assert.is_true(#rows >= 60, "only " .. #rows .. " rows -- the scan is broken")
        local missing, bad = {}, {}
        for _, n in ipairs(rows) do
            local cls = MysticReverberation.CLASS[n]
            if cls == nil then
                table.insert(missing, n)
            elseif not VALID[cls] then
                table.insert(bad, n .. "=" .. tostring(cls))
            end
        end
        assert.are.same({}, missing, "a basic/elite spell with no class falls through the dispatch")
        assert.are.same({}, bad)
        local extra = {}
        for n in pairs(MysticReverberation.CLASS) do
            if not (Spells.DEFINITIONS[n] and Spells.is_basic_or_elite(CARD_DB[n])) then
                table.insert(extra, n)
            end
        end
        table.sort(extra)
        assert.are.same({}, extra, "a class row for a spell that is not a basic/elite DEFINITIONS row")
        -- The class table IS the rank gate (the listener has no second one):
        -- the owner's unique spells have no row.
        assert.is_nil(MysticReverberation.CLASS["Rites of Healing"])
        assert.is_nil(MysticReverberation.CLASS["Rippling Potential"])
    end)

    it("F2. the REFUSED set is exactly the owner's R3 list", function()
        local refused = {}
        for n, cls in pairs(MysticReverberation.CLASS) do
            if cls == "refused" then
                table.insert(refused, n)
            end
        end
        table.sort(refused)
        assert.are.same({
            "Answer the Call",
            "Barter",
            "Call to Arms",
            -- S288 (December 2026 FAQ p49, MYSTIC REVERBERATION + CRACKLING TRAP: "A: No.")
            "Crackling Trap",
            -- S78 F2 (ruling MR-g): was no_unit on a bearer-rank argument.
            "Deadly Bargain",
            "Disembody",
            "Price of Devotion",
            "Rush of Salvation",
            "Shifting Winds",
            "Somber Surrender",
            -- S78 (P3, delegated): a two-ally relation with no single
            -- "repeat on another unit", and a slot-1 bearer loses its own
            -- Mystic Reverberation to the very effect.
            "Soul Mimicry",
        }, refused)
    end)

    it("F3. the per-class shapes: mirror = Arcane Mirroring only; rewalk has target_slots; wrappers no_unit", function()
        for n, cls in pairs(MysticReverberation.CLASS) do
            local def = Spells.DEFINITIONS[n]
            if cls == "mirror" then
                assert.are.equal("Arcane Mirroring", n)
            elseif cls == "rewalk" then
                assert.is_table(def.target_slots, n .. " is rewalk without target_slots")
            elseif cls == "part" then
                -- S73 fix round (owner ruling): only the bearer's part repeats.
                assert.is_table(def.target_slots, n .. " is part without target_slots")
                assert.is_not_nil(MysticReverberation.PART[n], n .. " is part with no PART field")
            end
            if Spells.DELEGATING_TARGET_EFFECTS[def.effect] or def.effect == "unimplemented" then
                assert.are.equal("no_unit", cls, n .. ": a wrapper / unimplemented row resolves nothing itself")
            end
        end
        assert.are.equal("swap", MysticReverberation.CLASS["Healing Light"])
        assert.are.equal("rewalk", MysticReverberation.CLASS["Trample Through"])
        assert.are.equal("rewalk", MysticReverberation.CLASS["Trial of Stone"])
        assert.are.equal("aoe", MysticReverberation.CLASS["Heartstab Blast"])
        assert.are.equal("aoe", MysticReverberation.CLASS["Nature's Wrath"])
        assert.are.equal("mirror", MysticReverberation.CLASS["Arcane Mirroring"])
    end)

    it("F4. every no_unit row's unit slots refuse EVERY caster-owned unit (any of them can be a bearer)", function()
        -- S78 F2 (ruling MR-g): Soul Mimicry lets any ally copy Mystic
        -- Reverberation, so "no_unit" may not rest on Kar-Mamok's rank or card
        -- type -- the slot must refuse a basic ally ("a1", the Raider) as well
        -- as Kar-Mamok himself. Deadly Bargain was the row this caught.
        board()
        card_unit("k2", "player1", { 0, 1, -3 }, { card_name = "Kar-Mamok" })
        for n, cls in pairs(MysticReverberation.CLASS) do
            if cls == "no_unit" then
                local def = Spells.DEFINITIONS[n]
                local n_slots = def.target_slots and #def.target_slots or 1
                for j = 1, n_slots do
                    for _, uid in ipairs({ "k", "a1" }) do
                        assert.is_false(
                            Spells.slot_accepts(n, "player1", j, uid, {}),
                            n .. " slot " .. j .. " accepts " .. uid .. " -- a possible bearer; it is not no_unit"
                        )
                    end
                end
            end
        end
    end)
end)

-- =========================================================================
-- X. The replay is not a cast; the edges
-- =========================================================================
describe("S73 MR: the replay", function()
    it("X1. no echo and NO on_spell_resolved from the replay -- so no Essence Burst chain", function()
        board()
        card_unit("x", "player2", { 0, 1, 5.4 }) -- engaged with the substitute, not with Kar-Mamok
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("a1", "x"), "fixture")
        assert.is_false(Engagement.is_engaged_with("k", "x"), "fixture")
        EffectRegistry.register_legacy("player1", "Ihreniv")
        local played = count_event("on_spell_played")
        local resolved = count_event("on_spell_resolved")
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.a1.health, "the replay healed the substitute")
        assert.are.equal(12, State.units.x.health, "no Essence Burst off the replay's heal")
        assert.are.equal(1, played.value)
        assert.are.equal(1, resolved.value)
        assert.are.equal(18, State.players.player1.echo)
    end)

    it("X2. Spell Immunity on the substitute: asked, and an ignore repeats nothing", function()
        board()
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        hand("player1", "Healing Light")
        local got = cast("player1", "Healing Light", { "k" })
        assert.are.same({ "a1", "g" }, entry_names(State.pending_decision))
        State.resolve_decision({ card_name = "g" })
        assert.are.equal("spell_immunity", pending_type())
        State.resolve_decision({ ignore = true })
        assert.are.equal(5, State.units.g.health)
        assert.are.equal(1, #got)
    end)

    it("X3. a NESTED cast by the owner (Rippling Potential -> Healing Light on Kar-Mamok) reverberates", function()
        board()
        State.players.player1.deck = { "Healing Light", "Valorous Command", "Second Wind" }
        hand("player1", "Rippling Potential")
        local raises = spy_raises()
        local got = cast("player1", "Rippling Potential", { "Healing Light", "Valorous Command", "Healing Light", "k" })
        assert.are.equal(11, State.units.k.health, "fixture: the nested Healing Light landed")
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.equal("Healing Light", State.pending_decision.context.card_name)
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.a1.health)
        assert.are.equal(1, #raises, "the unique wrapper's own resolution does not reverberate")
        assert.are.equal(1, #got)
    end)

    it("X3b. a NESTED Spell Plunder (elite wrapper) -> one prompt, for the nested spell only", function()
        board()
        State.players.player2.discard = { "Healing Light" }
        hand("player1", "Spell Plunder")
        local raises = spy_raises()
        local resolved = {}
        Events.on("on_spell_resolved", function(d)
            table.insert(resolved, d.card_name)
        end, { source_id = "s73b_plunder_probe" })
        local got = cast("player1", "Spell Plunder", { "Healing Light", "k" })
        assert.are.equal(11, State.units.k.health, "fixture: the plundered Healing Light landed")
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.equal("Healing Light", State.pending_decision.context.card_name)
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.a1.health)
        assert.are.same({ "Healing Light", "Spell Plunder" }, resolved, "fixture: two resolutions")
        assert.are.equal(1, #raises, "the wrapper's own resolution (Kar-Mamok in its dispatched array) is not one")
        assert.are.equal(1, #got)
    end)

    it("X4. two bearers (Deck Importer): each one hit by the blast is asked once", function()
        card_unit("a2", "player1", { 10, 1, 0 })
        card_unit("k", "player1", { 11.4, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("k2", "player1", { 8.6, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("v", "player2", { 15, 1, 3 })
        card_unit("act", "player1", { -20, 1, -20 })
        State.players.player1.echo = 20
        Engagement.update()
        State.units.k.exhausted = true
        State.units.k2.exhausted = true
        activate("act")
        hand("player1", "Heartstab Blast")
        local raises = spy_raises()
        local got = cast("player1", "Heartstab Blast", { "a2" })
        assert.are.equal("mystic_reverberation", pending_type())
        local first = State.pending_decision.context.bearer_id
        State.resolve_decision("decline")
        assert.are.equal("mystic_reverberation", pending_type())
        local second = State.pending_decision.context.bearer_id
        State.resolve_decision("decline")
        assert.are.same({ "k", "k2" }, { first, second })
        assert.are.equal(2, #raises)
        assert.are.equal(1, #got)
    end)

    it("X5. a reload at the prompt: class B, 'spell effect' named, nothing repeated, the menu re-raised", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        Phases._prompt_action = real_prompt_action
        local lines = chat_spy()
        local rec = Flow.capture()
        local saved = State.serialize()
        Bridge._pending_spell_drop = nil
        Phases._move_continuation = nil
        SpellsSwift.clear_open_reaction()
        Flow._record = nil
        State.init()
        State.deserialize(saved)
        Flow.load_record(rec)
        Flow.settle_logical()
        Flow.rehydrate_after_load()
        assert.are.equal(1, chat_count(lines, "Reloaded: Red's spell effect was abandoned."))
        assert.are.equal(4, State.units.a1.health, "the replay never happened")
        assert.are.equal(11, State.units.k.health, "the spell itself stays resolved")
        assert.are.equal("action_choose_action", pending_type())
    end)
end)

-- =========================================================================
-- T. A1's trap: a replayed SWIFT is a swift resolving
-- =========================================================================
describe("S73 MR: a replayed swift keeps the action_resolved window shut", function()
    local function trap_board()
        card_unit("A", "player1", { 0, 1, 0 })
        card_unit("E", "player2", { 0, 1, 1.4 })
        card_unit("X", "player2", { 1.4, 1, 1.4 })
        Engagement.update()
        activate("A")
        hand("player2", "Arcane Mirroring")
        State.players.player2.echo = 10
        Combat._die_override = 10
        Combat._die_override_persist = true
    end

    local function windows()
        local log = {}
        local orig = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window_type, ctx, on_done)
            if window_type == "action_resolved" then
                table.insert(log, ctx)
            end
            return orig(window_type, ctx, on_done)
        end
        return log
    end

    it("T1. under a spell_replay frame of a SWIFT, an attack opens no action_resolved window", function()
        trap_board()
        ResolutionStack.push({ type = "spell_replay", source_id = "Arcane Mirroring", context = {} })
        local log = windows()
        Actions.perform_attack("A", "E", "melee", function() end)
        assert.are.equal(0, #log)
        ResolutionStack.reset()
    end)

    it("T2. control: a spell_replay of a CHANNEL does not shut it (it never did)", function()
        trap_board()
        ResolutionStack.push({ type = "spell_replay", source_id = "Healing Light", context = {} })
        local log = windows()
        State._decision_auto_resolver = function()
            return "decline"
        end
        Actions.perform_attack("A", "E", "melee", function() end)
        assert.are.equal(1, #log)
        ResolutionStack.reset()
    end)

    ---A skill-less test unit: every CARD_DB melee body in reach carries Dash
    ---(a FREE move, which opens no window at all and would make T4 vacuous).
    local function plain_unit(id, owner, pos, skills, health)
        State.add_test_unit({
            unit_id = id,
            owner = owner,
            position = pos,
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
            skills = skills or {},
            max_health = 20,
            health = health or 20,
        })
        EffectRegistry.register_unit_skills(id)
    end

    local function move_board()
        plain_unit("M", "player1", { 0, 1, 0 })
        plain_unit("E", "player2", { 20, 1, 20 })
        Engagement.update()
        activate("M")
    end

    local function skill_board()
        plain_unit("H", "player1", { 0, 1, 0 }, { { name = "Heal", level = 2 } })
        plain_unit("W", "player1", { 3, 1, 0 }, {}, 5)
        plain_unit("E", "player2", { 20, 1, 20 })
        Engagement.update()
        activate("H")
    end

    it("T4. the MOVE emitter (phases.lua): under a replayed SWIFT, no window", function()
        move_board()
        local log = windows()
        ResolutionStack.push({ type = "spell_replay", source_id = "Arcane Mirroring", context = {} })
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal(0, #log)
        ResolutionStack.reset()
    end)

    it("T4b. the MOVE emitter: control -- under a replayed CHANNEL, the window opens", function()
        move_board()
        local log = windows()
        ResolutionStack.push({ type = "spell_replay", source_id = "Healing Light", context = {} })
        Phases._action_move("M", { 2, 1, 0 })
        assert.are.equal(1, #log)
        ResolutionStack.reset()
    end)

    it("T5. the SKILL emitter (phases.lua): under a replayed SWIFT, no window", function()
        skill_board()
        local log = windows()
        ResolutionStack.push({ type = "spell_replay", source_id = "Arcane Mirroring", context = {} })
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal(0, #log)
        ResolutionStack.reset()
    end)

    it("T5b. the SKILL emitter: control -- under a replayed CHANNEL, the window opens", function()
        skill_board()
        local log = windows()
        ResolutionStack.push({ type = "spell_replay", source_id = "Healing Light", context = {} })
        Phases._action_skill("H", "Heal", { "W" })
        assert.are.equal(1, #log)
        ResolutionStack.reset()
    end)

    it("T3. the predicate: a swift frame, a replay of a swift, not a replay of a channel", function()
        assert.is_false(Actions.is_resolving_swift())
        ResolutionStack.push({ type = "spell_replay", source_id = "Healing Light", context = {} })
        assert.is_false(Actions.is_resolving_swift())
        ResolutionStack.push({ type = "spell_replay", source_id = "Brutal Outburst", context = {} })
        assert.is_true(Actions.is_resolving_swift(), "Brutal Outburst is a swift CARD with a channel-table resolver")
        ResolutionStack.reset()
        ResolutionStack.push({ type = "swift", source_id = "Ward of Valcaris", context = {} })
        assert.is_true(Actions.is_resolving_swift())
        ResolutionStack.reset()
    end)
end)
