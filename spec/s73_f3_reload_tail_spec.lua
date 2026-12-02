-- S73 FIXER F3: the pre-resolution reload hole (owner ruling, settled).
--
-- A save-and-reload at ANY prompt raised after a cast is PAID but before its
-- resolver completes -- Spell Immunity, the counter window, Persist mid-damage,
-- Trial of Stone's die prompt -- used to leave the paid card in the HAND (its
-- echo spent: a free re-cast), and a recalled card in NO pile at all. F1's
-- tail record opened only at on_spell_resolved; F2's opened at dispatch only
-- for the delegating effects. Every door now opens its tail as soon as the
-- cast is paid and its resolution begins (after on_spell_played and the frame
-- push, before the counter window), and the terminal reuses that one record.
-- After a reload the card goes to the pile resolution would have put it in
-- (discard; banish for Spell Recall and Runefold), the echo stays spent, and
-- the rest of the effect is lost as before.
--
-- Every reload is a REAL one in main.lua's onLoad order (the s68 / F2 shape).
-- Real CARD_DB units and real Spells.DEFINITIONS throughout.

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
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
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
    _G.printToAll = saved_print
    Phases._prompt_action = real_prompt_action
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    ResolutionStack.reset()
    _tts_mock.restore()
end)

-- =========================================================================
-- Fixtures (the F2 harness, copied)
-- =========================================================================

local UNIT = "Boneclaw Raider" -- 12 HP, SPD 6, melee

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

local function count_in(list, card)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == card then
            n = n + 1
        end
    end
    return n
end

---Counts `on_card_discarded` for one card (any source).
local function discard_events(card)
    local n = { value = 0, sources = {} }
    Events.on("on_card_discarded", function(data)
        if data and data.card_name == card then
            n.value = n.value + 1
            table.insert(n.sources, data.source)
        end
    end, { source_id = "s73f3_probe_discard_" .. card })
    return n
end

---A real reload in main.lua's onLoad order (the s68 / F2 shape).
local function reload()
    Phases._prompt_action = real_prompt_action
    local rec = Flow.capture()
    local saved = State.serialize()
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    SpellsSwift.clear_open_reaction()
    Spells._open_tails = {}
    ResolutionStack.reset()
    Flow._record = nil
    State.init()
    State.deserialize(saved)
    Flow.load_record(rec)
    Flow.settle_logical()
    Flow.rehydrate_after_load()
end

-- Red's Boneclaw "k" ACTIVE, a Red ally a1 4" away, a Blue Boneclaw e1 4" away,
-- a Blue Gateway Guardian "gg" (Spell Immunity) far off, 20 echo each.
local function board()
    card_unit("k", "player1", { 0, 1, 0 })
    card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
    card_unit("e1", "player2", { 4, 1, 0 })
    card_unit("gg", "player2", { 20, 1, 20 }, { card_name = "Gateway Guardian" })
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    Engagement.update()
    activate("k")
end

-- =========================================================================
-- 1. The channel door
-- =========================================================================
describe("S73 F3 channel door: a reload before the resolver completes", function()
    it("CH1. at a Spell Immunity prompt: the paid card is discarded, not left in hand", function()
        board()
        hand("player1", "Unmake")
        local ev = discard_events("Unmake")
        local got = cast("player1", "Unmake", { "gg" })
        assert.are.equal("spell_immunity", pending_type(), "fixture: the cast is suspended before its resolver")
        assert.are.equal(0, #got, "fixture: the cast has not completed")
        assert.are.equal(15, State.players.player1.echo, "fixture: the cast is paid (5)")
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Unmake"), "the paid card is not left in hand")
        assert.are.equal(1, count_in(p1.discard, "Unmake"), "it reached the pile resolution would have put it in")
        assert.are.equal(15, p1.echo, "the echo stays spent")
        assert.are.equal(1, ev.value, "on_card_discarded once")
        assert.are.same({ "spell_played" }, ev.sources)
        assert.are.equal(16, State.units.gg.health, "the rest of the effect is lost")
    end)

    it("CH1c. live control: answered, the card is discarded exactly once and no tail is left open", function()
        board()
        hand("player1", "Unmake")
        local ev = discard_events("Unmake")
        local got = cast("player1", "Unmake", { "gg" })
        assert.are.equal("spell_immunity", pending_type())
        assert.are.equal(1, #Spells._open_tails, "the tail is open across the pre-resolution prompt")
        State.resolve_decision({ ignore = true })
        assert.are.equal(1, #got, "the cast completed")
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Unmake"))
        assert.are.equal(1, count_in(p1.discard, "Unmake"))
        assert.are.equal(1, ev.value, "on_card_discarded once")
        assert.are.same({}, Spells._open_tails, "the terminal closed the SAME record (no second one leaked)")
        -- A later reload has nothing to settle: no second move.
        reload()
        assert.are.equal(1, count_in(State.players.player1.discard, "Unmake"))
        assert.are.equal(1, ev.value)
    end)

    it("CH2. at Trial of Stone's die prompt (mid-resolver): discarded", function()
        board()
        State.units.e1 = nil
        card_unit("e1", "player2", { 0, 1, 1.4 })
        Engagement.update()
        assert.is_true(Engagement.is_engaged_with("k", "e1"), "fixture: engaged")
        hand("player1", "Trial of Stone")
        local ev = discard_events("Trial of Stone")
        cast("player1", "Trial of Stone", { "k", "e1" })
        assert.are.equal("die_roll", pending_type(), "fixture: the resolver waits on a die")
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Trial of Stone"))
        assert.are.equal(1, count_in(p1.discard, "Trial of Stone"))
        assert.are.equal(18, p1.echo)
        assert.are.equal(1, ev.value)
    end)

    it("CH3. at the counter window (raised after payment, before dispatch): discarded", function()
        board()
        hand("player1", "Unmake")
        hand("player2", "Neutralizing Ward")
        local ev = discard_events("Unmake")
        cast("player1", "Unmake", { "e1" })
        assert.are.equal("swift_reaction", pending_type(), "fixture: Blue is offered the counter")
        assert.are.equal("player2", State.pending_decision.player_key)
        reload()
        local p1, p2 = State.players.player1, State.players.player2
        assert.are.equal(0, count_in(p1.hand, "Unmake"))
        assert.are.equal(1, count_in(p1.discard, "Unmake"), "the live counter path discards too")
        assert.are.equal(15, p1.echo)
        assert.are.equal(1, ev.value)
        assert.are.equal(1, count_in(p2.hand, "Neutralizing Ward"), "the unplayed counter is untouched")
        assert.are.equal(20, p2.echo)
    end)

    it("CH3c. live control: countered, the card is discarded exactly once", function()
        board()
        hand("player1", "Unmake")
        hand("player2", "Neutralizing Ward")
        local ev = discard_events("Unmake")
        local got = cast("player1", "Unmake", { "e1" })
        assert.are.equal("swift_reaction", pending_type())
        State.resolve_decision({ card_name = "Neutralizing Ward" })
        assert.are.equal(1, #got)
        assert.is_true(got[1].cancelled, "fixture: countered")
        assert.are.equal(1, count_in(State.players.player1.discard, "Unmake"))
        assert.are.equal(1, count_in(State.players.player2.discard, "Neutralizing Ward"))
        assert.are.equal(1, ev.value)
        assert.are.same({}, Spells._open_tails)
    end)

    it("CH4. at a Persist prompt mid-damage: discarded", function()
        board()
        State.units.e1 = nil
        card_unit("e1", "player2", { 4, 1, 0 }, { card_name = "Dead-at-Arms", health = 2 })
        Engagement.update()
        hand("player1", "Unmake")
        local ev = discard_events("Unmake")
        local got = cast("player1", "Unmake", { "e1" })
        assert.are.equal("persist", pending_type(), "fixture: the damage resolver waits on Persist")
        assert.are.equal(0, #got)
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Unmake"))
        assert.are.equal(1, count_in(p1.discard, "Unmake"))
        assert.are.equal(15, p1.echo)
        assert.are.equal(1, ev.value)
    end)
end)

-- =========================================================================
-- 2. Spell Recall
-- =========================================================================
describe("S73 F3 Spell Recall: a reload before the recalled resolver completes", function()
    -- Writhing Pain (elite): Unmake is unique, and a recall takes basic / elite only.
    local function recall_board()
        card_unit("r", "player1", { -20, 1, -20 }, { extra_skills = { { name = "Spell Recall", level = 1 } } })
        card_unit("gg", "player2", { 20, 1, 20 }, { card_name = "Gateway Guardian" })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        State.players.player1.discard = { "Writhing Pain" }
        Engagement.update()
        activate("r")
    end

    it("RC1. at a Spell Immunity prompt: the recalled card is BANISHED (it had left the discard)", function()
        recall_board()
        local ev = discard_events("Writhing Pain")
        APSkills.use_skill("r", "Spell Recall", { "Writhing Pain", "player1", { "gg" } }, function() end)
        assert.are.equal("spell_immunity", pending_type(), "fixture: the recalled cast is suspended")
        assert.are.same({}, State.players.player1.discard, "fixture: the card has left the discard")
        reload()
        local p1 = State.players.player1
        assert.are.same({ "Writhing Pain" }, p1.banish, "the recall's own terminal: banished")
        assert.are.same({}, p1.discard)
        assert.are.same({}, p1.hand)
        assert.are.equal(0, ev.value, "a banish fires no discard event")
    end)

    it("RC1c. live control: answered, banished exactly once and no tail is left open", function()
        recall_board()
        local done = 0
        APSkills.use_skill("r", "Spell Recall", { "Writhing Pain", "player1", { "gg" } }, function()
            done = done + 1
        end)
        assert.are.equal("spell_immunity", pending_type())
        assert.are.equal(1, #Spells._open_tails, "the recall's tail is open across the prompt")
        State.resolve_decision({ ignore = true })
        assert.are.equal(1, done)
        assert.are.same({ "Writhing Pain" }, State.players.player1.banish)
        assert.are.same({}, State.players.player1.discard)
        assert.are.same({}, Spells._open_tails)
        reload()
        assert.are.same({ "Writhing Pain" }, State.players.player1.banish, "a later reload moves nothing")
    end)
end)

-- =========================================================================
-- 3. The reactive swift door
-- =========================================================================
describe("S73 F3 reactive swift: a reload before the resolver completes", function()
    local function reactive_board()
        card_unit("E", "player2", { 0, 1, 0 })
        card_unit("g", "player1", { 0, 1, 1.4 }, { card_name = "Gateway Guardian" })
        card_unit("p1b", "player1", { -30, 1, 30 })
        Engagement.update()
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        hand("player1", "Resonant Guard")
        activate("E")
        Combat._die_override = 15
        Combat._die_override_persist = true
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" and decision.player_key == "player1" then
                State._decision_auto_resolver = nil
                return { card_name = "Resonant Guard", targets = { "g" } }
            end
            return nil
        end
    end

    it("RS1. at the swift's own Spell Immunity prompt: discarded", function()
        reactive_board()
        local ev = discard_events("Resonant Guard")
        Phases._action_attack("E", "g", "melee")
        assert.are.equal("spell_immunity", pending_type(), "fixture: the reactive swift is suspended")
        assert.are.equal(17, State.players.player1.echo, "fixture: paid (3)")
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Resonant Guard"))
        assert.are.equal(1, count_in(p1.discard, "Resonant Guard"))
        assert.are.equal(17, p1.echo)
        assert.are.equal(1, ev.value)
        assert.are.same({ "reactive_swift" }, ev.sources)
    end)

    it("RS1c. live control: answered, discarded exactly once and no tail is left open", function()
        reactive_board()
        local ev = discard_events("Resonant Guard")
        Phases._action_attack("E", "g", "melee")
        assert.are.equal("spell_immunity", pending_type())
        assert.are.equal(1, #Spells._open_tails)
        State.resolve_decision({ ignore = true })
        assert.are.equal(1, count_in(State.players.player1.discard, "Resonant Guard"))
        assert.are.equal(0, count_in(State.players.player1.hand, "Resonant Guard"))
        assert.are.equal(1, ev.value)
        assert.are.same({}, Spells._open_tails)
    end)

    it("RS2. at the swift's own (nested) counter window: discarded", function()
        reactive_board()
        hand("player2", "Runefold Ward")
        local ev = discard_events("Resonant Guard")
        Phases._action_attack("E", "g", "melee")
        assert.are.equal("swift_reaction", pending_type(), "fixture: Blue is offered the counter")
        assert.are.equal("player2", State.pending_decision.player_key)
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Resonant Guard"))
        assert.are.equal(1, count_in(p1.discard, "Resonant Guard"))
        assert.are.equal(1, ev.value)
        assert.are.equal(1, count_in(State.players.player2.hand, "Runefold Ward"))
    end)
end)

-- =========================================================================
-- 4. The proactive swift door
-- =========================================================================
describe("S73 F3 proactive swift: a reload before the resolver completes", function()
    local function proactive_board()
        board()
        card_unit("g", "player1", { -4, 1, 0 }, { card_name = "Gateway Guardian" })
        hand("player1", "Somber Surrender")
    end

    it("PS1. at a Spell Immunity prompt: discarded", function()
        proactive_board()
        local ev = discard_events("Somber Surrender")
        local got = cast("player1", "Somber Surrender", { "g", "a1", 3 })
        assert.are.equal("spell_immunity", pending_type(), "fixture: the proactive swift is suspended")
        assert.are.equal(0, #got)
        assert.are.equal(17, State.players.player1.echo, "fixture: paid (3)")
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Somber Surrender"))
        assert.are.equal(1, count_in(p1.discard, "Somber Surrender"))
        assert.are.equal(17, p1.echo)
        assert.are.equal(1, ev.value)
        assert.are.same({ "spell_played" }, ev.sources)
    end)

    it("PS1c. live control: answered, discarded exactly once and no tail is left open", function()
        proactive_board()
        local ev = discard_events("Somber Surrender")
        local got = cast("player1", "Somber Surrender", { "g", "a1", 3 })
        assert.are.equal("spell_immunity", pending_type())
        assert.are.equal(1, #Spells._open_tails)
        State.resolve_decision({ ignore = true })
        assert.are.equal(1, #got)
        assert.are.equal(1, count_in(State.players.player1.discard, "Somber Surrender"))
        assert.are.equal(1, ev.value)
        assert.are.same({}, Spells._open_tails)
    end)
end)

-- =========================================================================
-- 5. Nothing opens before the cost is paid; nothing leaks out of a throw
-- =========================================================================
describe("S73 F3: no tail before payment, none leaked", function()
    it("N1. a cast refused for too little echo opens no tail; the card stays in hand", function()
        board()
        State.players.player1.echo = 1
        hand("player1", "Unmake")
        local got = cast("player1", "Unmake", { "e1" })
        assert.is_false(got[1].valid)
        assert.are.same({}, Spells._open_tails)
        assert.are.equal(1, count_in(State.players.player1.hand, "Unmake"))
        reload()
        assert.are.equal(1, count_in(State.players.player1.hand, "Unmake"), "a reload moves nothing")
        assert.are.same({}, State.players.player1.discard)
    end)

    it("N2. at the soul_sacrifice prompt (BEFORE payment) no tail is open; a reload leaves the card in hand", function()
        card_unit("gz", "player1", { 0, 1, 0 }, { card_name = "Griza, Lingering Wound" })
        card_unit("e1", "player2", { 4, 1, 0 })
        State.players.player1.echo = 20
        Engagement.update()
        activate("gz")
        hand("player1", "Unmake")
        cast("player1", "Unmake", { "e1" })
        assert.are.equal("soul_sacrifice", pending_type(), "fixture: the cost prompt")
        assert.are.same({}, Spells._open_tails, "not paid yet: no tail")
        reload()
        assert.are.equal(1, count_in(State.players.player1.hand, "Unmake"))
        assert.are.same({}, State.players.player1.discard)
        assert.are.equal(20, State.players.player1.echo)
    end)

    it("N3. Runefold: a resolver that THROWS leaves no tail open (no card manufactured on a later reload)", function()
        board()
        State.players.player1.discard = { "Writhing Pain" }
        State.players.player1.echo = 10
        State.current_activation._runefold_available = true
        local real = Spells._resolvers["apply_frailty"]
        Spells._resolvers["apply_frailty"] = function()
            error("probe: resolver exploded")
        end
        local ok, res = pcall(Legacies.play_runefold_spell, "player1", "Writhing Pain", { "e1" }, function() end)
        Spells._resolvers["apply_frailty"] = real
        assert.is_true(ok, tostring(res))
        assert.is_false(res.valid, "fixture: the throw is reported as a refusal")
        assert.are.equal(1, count_in(State.players.player1.discard, "Writhing Pain"), "fixture: restored")
        assert.are.same({}, Spells._open_tails, "the stranded nested tail is dropped with the restore")
        reload()
        assert.are.equal(1, count_in(State.players.player1.discard, "Writhing Pain"), "no second copy")
        assert.are.same({}, State.players.player1.banish)
    end)

    it("N4. the settle never manufactures a card: a from-hand tail whose card is not in hand moves nothing", function()
        board()
        local ev = discard_events("Unmake")
        Spells.settle_cast_tails({
            {
                player_key = "player1",
                card_name = "Unmake",
                from_hand = true,
                pile = "discard",
                pile_owner = "player1",
                source = "spell_played",
            },
        })
        assert.are.same({}, State.players.player1.discard)
        assert.are.equal(0, ev.value)
        -- control: the same record with the card in hand settles it
        hand("player1", "Unmake")
        Spells.settle_cast_tails({
            {
                player_key = "player1",
                card_name = "Unmake",
                from_hand = true,
                pile = "discard",
                pile_owner = "player1",
                source = "spell_played",
            },
        })
        assert.are.same({ "Unmake" }, State.players.player1.discard)
        assert.are.same({}, State.players.player1.hand)
        assert.are.equal(1, ev.value)
    end)
end)
