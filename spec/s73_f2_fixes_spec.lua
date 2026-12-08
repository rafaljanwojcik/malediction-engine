-- S73 FIXER F2: the second review round's fixes to Mystic Reverberation.
--
--   A. revB-rules MAJOR-1 (owner ruling): a replay repeats the effect ON THE
--      UNIT only. A player-level clause -- Resonant Guard's "you gain echo
--      equal to that amount" -- is not "its effects on another unit", and the
--      replay is not a cast. Spells.is_replaying() gates it.
--   B. revB-rules MAJOR-2: a reload at any prompt inside a NESTED cast
--      (Rippling Potential, Spell Plunder; the pre-S73 hole at the nested
--      picker). The wrapper's tail is opened when its resolver is dispatched,
--      and the nested door records its activation flags and (Spell Plunder)
--      the stolen card; a reload settles all of it.
--   C. revB-rules MINOR-1: the replayed spell's own `timing.filter`.
--   D. revB-rules MINOR-2: "repeated on" prints only after the replay applied.
--   E. revB-cover: the probes PR1-PR11 lifted, and the six proposed examples
--      (G6, G7, G8, G13, G16, G17), each red under the reviewer's mutation.
--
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
-- S78: the pack spells' real defs live in their own files (the S34 stubs are gone).
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
require("effects.soul_mimicry")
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

local function count_event(name)
    local n = { value = 0 }
    Events.on(name, function()
        n.value = n.value + 1
    end, { source_id = "s73f2_probe_" .. name })
    return n
end

---A real reload in main.lua's onLoad order (the s68 / X5 shape): the record
---and the save are taken, the module state a fresh VM would NOT have is
---cleared, then load_record -> settle_logical -> rehydrate_after_load.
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

-- Kar-Mamok (Red, 6/14) ACTIVE (so exhausted), a damaged Red ally 4" away, a
-- Red ally 20" away, a Blue enemy 4" away (not engaged), 20 echo each.
local function board()
    card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 6 })
    card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
    card_unit("far", "player1", { 0, 1, 20 }, { health = 4 })
    card_unit("e1", "player2", { 4, 1, 0 })
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.deck = { "Healing Light", "Healing Light", "Healing Light" }
    State.players.player2.deck = { "Healing Light", "Healing Light", "Healing Light" }
    Engagement.update()
    activate("k")
end

local function act_flags()
    local a = State.current_activation
    return {
        free = a and a._free_next_spell,
        channel_played = a and a.channel_played,
        from_hand = a and a.channels_played_from_hand,
    }
end

-- Drive a reactive swift on Red's seat: answer the first swift_reaction
-- offered to player1 with `card_name` on `targets`.
local function auto_swift(card_name, targets)
    State._decision_auto_resolver = function(decision)
        if decision.type == "swift_reaction" and decision.player_key == "player1" then
            State._decision_auto_resolver = nil
            return { card_name = card_name, targets = targets }
        end
        return nil
    end
end

local function shield_on(uid)
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        if rec.kind == "resonant_guard" and rec.data and rec.data.target_id == uid then
            return rec.data.spell_count
        end
    end
    return nil
end

-- =========================================================================
-- A. revB-rules MAJOR-1: the replay repeats the effect ON THE UNIT only --
--    a player-level clause (echo) is not "its effects on another unit".
-- =========================================================================
describe("S73 F2 A: no player-level clause on a replay", function()
    it("A1. Resonant Guard reverberated: the substitute is shielded, the caster gains NO second echo", function()
        card_unit("E", "player2", { 0, 1, 0 })
        card_unit("k", "player1", { 0, 1, 1.4 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 3, 1, 3 })
        Engagement.update()
        State.units.k.exhausted = true -- Kar-Mamok activated earlier this round
        State.players.player1.echo = 10
        State.players.player1.discard = { "Healing Light", "Trial of Stone", "Mind Harvest" }
        hand("player1", "Resonant Guard")
        activate("E")
        Combat._die_override = 15
        Combat._die_override_persist = true
        auto_swift("Resonant Guard", { "k" })
        Phases._action_attack("E", "k", "melee")
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.equal(10, State.players.player1.echo, "fixture: cost 3, the cast's own gain of X = 3")
        assert.is_true(count_in(entry_names(State.pending_decision), "a1") == 1, "fixture: a1 is offered")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(3, shield_on("a1"), "the prevention is repeated on the substitute (X = 3)")
        assert.are.equal(10, State.players.player1.echo, "the echo clause is the PLAYER's: not repeated")
    end)

    it("A2. the replay seam itself: Resonant Guard replayed grants no echo; a real cast still does", function()
        board()
        State.players.player1.discard = { "Healing Light", "Trial of Stone" }
        local e0 = State.players.player1.echo
        local res = nil
        Spells.replay_effect({
            card_name = "Resonant Guard",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function(r)
                res = r
            end,
        })
        assert.is_true(res and res.replayed, "fixture: replayed")
        assert.are.equal(2, shield_on("a1"))
        assert.are.equal(e0, State.players.player1.echo, "a replay is not a cast: no echo")
        -- control: the resolver dispatched OUTSIDE a replay still pays it
        SpellsSwift._swift_resolvers["resonant_guard"](Spells.DEFINITIONS["Resonant Guard"], { "k" }, "player1")
        assert.are.equal(e0 + 2, State.players.player1.echo, "control: the clause itself is intact")
    end)

    it("A3. Gift of Flesh replayed (seam level; a seeker is refused, so no Kar-Mamok reaches it): no echo", function()
        board()
        local e0 = State.players.player1.echo
        local m0 = State.players.player2.mastery
        local res = nil
        Spells.replay_effect({
            card_name = "Gift of Flesh",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function(r)
                res = r
            end,
        })
        assert.is_true(res and res.replayed, "fixture: replayed")
        assert.is_nil(State.units.a1, "the unit part: the substitute is defeated")
        assert.is_true(State.players.player2.mastery > m0, "the defeat's mastery (its 'instead') stands")
        assert.are.equal(e0, State.players.player1.echo, "the echo clause is the PLAYER's: not repeated")
    end)
end)

-- =========================================================================
-- B. revB-rules MAJOR-2: a reload at any prompt inside a NESTED cast.
-- =========================================================================
describe("S73 F2 B: the nested-cast reload", function()
    it(
        "B1. Rippling Potential -> nested Healing Light -> MR prompt -> reload: both cards discarded, flags back",
        function()
            board()
            State.players.player1.deck = { "Healing Light", "Trample Through", "Mind Harvest" }
            hand("player1", "Rippling Potential")
            local discards = count_event("on_card_discarded")
            cast("player1", "Rippling Potential", { "Healing Light", "Trample Through", "Healing Light", "k" })
            assert.are.equal("mystic_reverberation", pending_type())
            assert.are.equal(15, State.players.player1.echo, "fixture: 5 paid, the nested cast free")
            local before = discards.value
            reload()
            local p1 = State.players.player1
            assert.are.equal(0, count_in(p1.hand, "Rippling Potential"), "the wrapper is not left in hand")
            assert.are.equal(1, count_in(p1.discard, "Rippling Potential"))
            assert.are.equal(1, count_in(p1.discard, "Healing Light"))
            assert.are.same({ "Trample Through" }, p1.hand, "the searched, uncast card stays in hand")
            assert.are.equal(15, p1.echo, "paid once, not refunded")
            assert.are.equal(2, discards.value - before, "each settled discard fires its event once")
            local f = act_flags()
            assert.is_nil(f.free, "the nested cast's free grant does not survive")
            assert.is_true(f.channel_played == true, "Rippling Potential WAS this activation's channel")
            assert.are.equal(1, f.from_hand)
            assert.is_true(Spells.get_echo_cost("player1", "Trample Through") > 0, "no free cast afterwards")
            assert.are.equal("action_choose_action", pending_type())
            assert.is_nil(Spells.open_cast_tails_record(), "nothing left open")
        end
    )

    it(
        "B2. Rippling Potential -> reload at the NESTED picker (pre-S73): the wrapper discarded, no free cast",
        function()
            board()
            State.players.player1.deck = { "Healing Light", "Trample Through", "Mind Harvest" }
            hand("player1", "Rippling Potential")
            cast("player1", "Rippling Potential", { "Healing Light", "Trample Through", "Healing Light" })
            assert.is_not_nil(State.pending_decision, "fixture: the nested cast's own picker is up")
            assert.is_true(pending_type() ~= "mystic_reverberation")
            assert.are.equal("player1", State.current_activation._free_next_spell, "fixture: the free grant is up")
            reload()
            local p1 = State.players.player1
            assert.are.equal(0, count_in(p1.hand, "Rippling Potential"))
            assert.are.equal(1, count_in(p1.discard, "Rippling Potential"))
            assert.are.equal(1, count_in(p1.hand, "Healing Light"), "not cast: it stays in hand (the cancel's reading)")
            assert.are.equal(1, count_in(p1.hand, "Trample Through"))
            assert.are.equal(15, p1.echo)
            local f = act_flags()
            assert.is_nil(f.free, "no free cast after the reload")
            assert.is_true(f.channel_played == true, "a second channel cannot be played")
            assert.are.equal(1, f.from_hand)
            assert.are.equal(2, Spells.get_echo_cost("player1", "Healing Light"), "Healing Light costs its printed 2")
        end
    )

    it(
        "B3. Spell Plunder -> plundered Healing Light -> MR prompt -> reload: the stolen card goes to its OWNER",
        function()
            board()
            State.players.player2.discard = { "Healing Light" }
            hand("player1", "Spell Plunder")
            cast("player1", "Spell Plunder", { "Healing Light", "k" })
            assert.are.equal("mystic_reverberation", pending_type())
            local echo = State.players.player1.echo
            reload()
            local p1, p2 = State.players.player1, State.players.player2
            assert.are.same({}, p1.hand, "neither card is left in the caster's hand")
            assert.are.same(
                { "Spell Plunder" },
                p1.discard,
                "the wrapper discarded; the stolen card is NOT the caster's"
            )
            assert.are.same({ "Healing Light" }, p2.banish, "banished to its owner, as the live terminal does")
            assert.are.same({}, p2.discard)
            assert.are.equal(echo, p1.echo)
            local f = act_flags()
            assert.is_nil(f.free)
            assert.is_true(f.channel_played == true)
            assert.are.equal(1, f.from_hand)
        end
    )

    it("B4. Spell Plunder -> reload at the NESTED picker: banished unplayed (the cancel's reading)", function()
        board()
        State.players.player2.discard = { "Healing Light" }
        hand("player1", "Spell Plunder")
        cast("player1", "Spell Plunder", { "Healing Light" })
        assert.is_not_nil(State.pending_decision, "fixture: the plundered card's own picker is up")
        -- S138 (owner ruling): the resolving Spell Plunder itself is out of the
        -- hand (the fixture listed it there).
        assert.are.same({ "Healing Light" }, State.players.player1.hand, "fixture: stolen into hand")
        reload()
        local p1, p2 = State.players.player1, State.players.player2
        assert.are.same({}, p1.hand)
        assert.are.same({ "Spell Plunder" }, p1.discard)
        assert.are.same({ "Healing Light" }, p2.banish)
        assert.is_nil(act_flags().free)
    end)

    it(
        "B5. the duplicate-name hazard: the caster's OWN Healing Light in their discard is not the one banished",
        function()
            board()
            State.players.player1.discard = { "Healing Light" }
            State.players.player2.discard = { "Healing Light" }
            hand("player1", "Spell Plunder")
            cast("player1", "Spell Plunder", { "Healing Light" })
            reload()
            local p1, p2 = State.players.player1, State.players.player2
            assert.are.same({}, p1.hand, "the stolen copy left the hand")
            assert.are.equal(1, count_in(p1.discard, "Healing Light"), "the caster's own copy stays")
            assert.are.equal(1, count_in(p2.banish, "Healing Light"))
        end
    )

    it("B6. control, no reload: the live terminals close every record they opened", function()
        board()
        State.players.player2.discard = { "Healing Light" }
        hand("player1", "Spell Plunder")
        local got = cast("player1", "Spell Plunder", { "Healing Light", "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision("decline")
        assert.are.equal(1, #got)
        assert.is_nil(Spells.open_cast_tails_record())
        assert.are.same({ "Spell Plunder" }, State.players.player1.discard)
        assert.are.same({ "Healing Light" }, State.players.player2.banish)
        assert.is_nil(act_flags().free)
    end)

    it(
        "B7. Spell Recall of a Spell Plunder -> nested cast -> MR prompt -> reload: wrapper banished, stolen card home",
        function()
            card_unit("r", "player1", { -20, 1, -20 }, { extra_skills = { { name = "Spell Recall", level = 1 } } })
            card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 6 })
            card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
            State.players.player1.echo = 20
            State.players.player1.discard = { "Spell Plunder" }
            State.players.player2.discard = { "Healing Light" }
            Engagement.update()
            State.units.k.exhausted = true
            activate("r")
            APSkills.use_skill(
                "r",
                "Spell Recall",
                { "Spell Plunder", "player1", { "Healing Light", "k" } },
                function() end
            )
            assert.are.equal("mystic_reverberation", pending_type(), "fixture: the nested Healing Light reverberates")
            reload()
            local p1, p2 = State.players.player1, State.players.player2
            assert.are.same({ "Spell Plunder" }, p1.banish, "the recall's own terminal: banished")
            assert.are.same({}, p1.discard)
            assert.are.same({}, p1.hand)
            assert.are.same({ "Healing Light" }, p2.banish)
            assert.is_nil(act_flags().free)
        end
    )
end)

-- =========================================================================
-- C. revB-rules MINOR-1: the replayed spell's own timing filter.
-- =========================================================================
describe("S73 F2 C: the timing filter", function()
    local function am_board(e_health)
        card_unit("E", "player2", { 0, 1, 0 }, { health = e_health })
        card_unit("E2", "player2", { 3, 1, 0 })
        card_unit("T", "player1", { 0, 1, 1.4 })
        card_unit("k", "player1", { 0, 1, -1.4 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 1.6, 1, 0 })
        card_unit("p2b", "player2", { 30, 1, 30 })
        card_unit("p1b", "player1", { -30, 1, 30 })
        Engagement.update()
        State.units.k.exhausted = true
        State.players.player1.echo = 10
        hand("player1", "Arcane Mirroring")
        activate("E")
        Combat._die_override = 15
        Combat._die_override_persist = true
        Phases._prompt_action = real_prompt_action
        auto_swift("Arcane Mirroring", { "k" })
        Phases._action_attack("E", "T", "melee")
        assert.are.equal("action_granted_attack_target", pending_type(), "fixture: Kar-Mamok's mirror")
    end

    it(
        "C1. Kar-Mamok's mirrored attack KILLS the active actor: no live activation -> no candidate -> no prompt",
        function()
            am_board(1)
            local raises = {}
            local real_set = State.set_pending_decision
            State.set_pending_decision = function(dd, ...)
                table.insert(raises, dd and dd.type or "nil")
                return real_set(dd, ...)
            end
            local lines = chat_spy()
            State.resolve_decision({ target_id = "E", attack_type = "melee" })
            State.set_pending_decision = real_set
            assert.is_nil(State.units.E, "fixture: the actor died")
            assert.is_nil(State.current_activation, "fixture: its activation ended")
            assert.are.equal(0, count_in(raises, "mystic_reverberation"), "nothing the substitute could do")
            assert.are.equal(0, chat_count(lines, "repeated on"))
            assert.are.equal(1, count_in(State.players.player1.discard, "Arcane Mirroring"))
        end
    )

    it("C2. a pick made after the activation ended (ANSWER time) declines; the replay is never dispatched", function()
        am_board(nil)
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        assert.are.equal("mystic_reverberation", pending_type(), "fixture: offered while E's activation is live")
        -- SYNTHETIC: no seat path ends the actor's activation while this
        -- prompt is up; the term under test is the answer-time re-check.
        State.current_activation = nil
        local replays = 0
        local real_replay = Spells.replay_effect
        Spells.replay_effect = function(opts)
            replays = replays + 1
            return real_replay(opts)
        end
        State.resolve_decision({ card_name = "a1" })
        Spells.replay_effect = real_replay
        assert.are.equal(0, replays)
        assert.is_true(pending_type() ~= "action_granted_attack_target")
    end)
end)

-- =========================================================================
-- D. revB-rules MINOR-2: the "repeated on" line follows the replay.
-- =========================================================================
describe("S73 F2 D: the chat line is honest", function()
    for _, case in ipairs({ { "junk", { foo = 1 } }, { "nil", nil } }) do
        it("D1. a re-asked Trample Through position answered with " .. case[1] .. ": no 'repeated on' line", function()
            card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok" })
            card_unit("a1", "player1", { 0, 1, 4 })
            card_unit("e1", "player2", { 15, 1, -15 })
            State.players.player1.echo = 20
            State.players.player1.deck = { "Healing Light" }
            Engagement.update()
            activate("k")
            hand("player1", "Trample Through")
            Phases._prompt_action = real_prompt_action
            Phases._action_spell("player1", "Trample Through", { "k", { -4, 1, 0 } })
            assert.are.equal("mystic_reverberation", pending_type())
            local lines = chat_spy()
            State.resolve_decision({ card_name = "a1" })
            State.resolve_decision(case[2])
            local guard = 0
            while pending_type() and pending_type() ~= "action_choose_action" and guard < 3 do
                State.resolve_decision("cancel")
                guard = guard + 1
            end
            assert.are.same({ 0, 1, 4 }, State.units.a1.position, "fixture: the substitute never moved")
            assert.are.equal(0, chat_count(lines, "repeated on"))
            assert.are.equal(1, count_in(State.players.player1.discard, "Trample Through"))
        end)
    end

    it("D2. an IMMUNE substitute: the ignore is announced, no 'repeated on' line", function()
        board()
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        local lines = chat_spy()
        State.resolve_decision({ card_name = "g" })
        assert.are.equal("spell_immunity", pending_type(), "fixture: the substitute is asked")
        State.resolve_decision({ ignore = true })
        assert.are.equal(5, State.units.g.health)
        assert.are.equal(0, chat_count(lines, "repeated on"))
    end)

    it("D3. a pick prints the line AFTER the effect landed, once", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        local at_print = {}
        _G.printToAll = function(msg)
            if tostring(msg):find("repeated on", 1, true) then
                table.insert(at_print, State.units.a1.health)
            end
        end
        State.resolve_decision({ card_name = "a1" })
        assert.are.same({ 9 }, at_print, "printed once, with the substitute already healed")
    end)
end)

-- =========================================================================
-- E. revB-cover: the lifted probes (PR1-PR11) and the six proposed examples.
-- =========================================================================
describe("S73 F2 E: revB-cover gaps", function()
    it("E-PR1. the 6-inch boundary, rim-to-rim: rim 5.9 is offered, rim 6.1 is not", function()
        board()
        -- fallback base radius 0.75 each: centre 7.4 = rim 5.9; centre 7.6 = rim 6.1
        card_unit("edge_in", "player1", { 0, 1, -7.4 }, { health = 4 })
        card_unit("edge_out", "player1", { -7.6, 1, 0 }, { health = 4 })
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        local names = entry_names(State.pending_decision)
        assert.are.equal(1, count_in(names, "edge_in"), "rim 5.9 is within 6")
        assert.are.equal(0, count_in(names, "edge_out"), "rim 6.1 is not")
    end)

    it("E-PR2. a substitute mid-defeat is not offered", function()
        board()
        State.units.a1._defeating = true
        card_unit("a2", "player1", { 4, 1, 4 }, { health = 4 })
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.same({ "a2" }, entry_names(State.pending_decision))
    end)

    it("E-PR3. a { target_id = uid } answer is accepted (the shared target-pick shape)", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        State.resolve_decision({ target_id = "a1" })
        assert.are.equal(9, State.units.a1.health)
    end)

    it("E-PR4. a BOT seat: MR's decline does not chain back to the menu inside the drain", function()
        board()
        State.bot_players = { player1 = true }
        local menu = 0
        Phases._prompt_action = function()
            menu = menu + 1
        end
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal(0, menu)
    end)

    it("E-PR5. settle: a recall from the OPPONENT's discard banishes into the opponent's pile (seam)", function()
        board()
        Spells.settle_cast_tails({
            {
                player_key = "player1",
                card_name = "Healing Light",
                from_hand = false,
                pile = "banish",
                pile_owner = "player2",
            },
        })
        assert.are.equal(1, count_in(State.players.player2.banish, "Healing Light"))
        assert.are.equal(0, count_in(State.players.player1.banish, "Healing Light"))
    end)

    it("E-PR5b. the same through a REAL recall of the opponent's card and a real reload", function()
        card_unit("r", "player1", { -20, 1, -20 }, { extra_skills = { { name = "Spell Recall", level = 1 } } })
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("x1", "player2", { 0, 1, 1.4 })
        card_unit("x2", "player2", { 1.4, 1, 0 })
        State.players.player1.echo = 20
        State.players.player2.discard = { "Healing Light" }
        Engagement.update()
        activate("r")
        EffectRegistry.register_legacy("player1", "Ihreniv")
        APSkills.use_skill("r", "Spell Recall", { "Healing Light", "player2", { "a1" } }, function() end)
        assert.are.equal("essence_burst", pending_type(), "fixture: a drain prompt holds the recall's tail")
        reload()
        assert.are.equal(1, count_in(State.players.player2.banish, "Healing Light"), "the discard OWNER's banish")
        assert.are.equal(0, count_in(State.players.player1.banish, "Healing Light"))
    end)

    it("E-PR6. settle: one copy leaves the hand, not every copy (seam)", function()
        board()
        State.players.player1.hand = { "Healing Light", "Second Wind", "Healing Light" }
        Spells.settle_cast_tails({
            {
                player_key = "player1",
                card_name = "Healing Light",
                from_hand = true,
                pile = "discard",
                pile_owner = "player1",
            },
        })
        assert.are.equal(1, count_in(State.players.player1.hand, "Healing Light"))
    end)

    it("E-PR6b. the same through a real cast with a second copy in hand and a real reload", function()
        board()
        hand("player1", "Healing Light", "Second Wind", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        reload()
        assert.are.equal(1, count_in(State.players.player1.hand, "Healing Light"), "the other copy stays")
        assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
    end)

    it("E-PR7. close_cast_tail closes ITS record (nested tails)", function()
        local a = Spells.open_cast_tail({
            player_key = "player1",
            card_name = "Healing Light",
            from_hand = true,
            pile = "discard",
        })
        local b =
            Spells.open_cast_tail({ player_key = "player2", card_name = "Diehard", from_hand = true, pile = "discard" })
        Spells.close_cast_tail(b)
        local rec = Spells.open_cast_tails_record()
        assert.are.equal(1, #rec)
        assert.are.equal("Healing Light", rec[1].card_name)
        Spells.close_cast_tail(a)
    end)

    it("E-PR8. a lethal part atom credits NO killer", function()
        board()
        State.units.a1.health = 2
        local killers = {}
        Events.on("on_unit_defeated", function(d)
            if d.unit_id == "a1" then
                table.insert(killers, d.killer_id or "none")
            end
        end, { source_id = "s73f2_probe_defeat" })
        hand("player1", "Ravenous Swarm")
        cast("player1", "Ravenous Swarm", { "e1", "k" })
        State.resolve_decision({ card_name = "a1" })
        assert.are.same({ "none" }, killers)
    end)

    it("E-PR9. Spells.reset clears the open tails", function()
        Spells.open_cast_tail({
            player_key = "player1",
            card_name = "Healing Light",
            from_hand = true,
            pile = "discard",
        })
        Spells.reset()
        assert.is_nil(Spells.open_cast_tails_record())
    end)

    it("E-PR10. Empower Healing on the active Kar-Mamok does not inflate the PRINTED part amount", function()
        board()
        State.units.k.health = 2
        State.units.a1.health = 1
        table.insert(State.units.k.skills, { name = "Empower Healing", level = 1 })
        EffectRegistry.register_unit_skills("k")
        hand("player1", "Dilemma of Fate")
        cast("player1", "Dilemma of Fate", { "heal", "k" })
        assert.are.equal(11, State.units.k.health, "fixture: 8 + Empower 1")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(10, State.units.a1.health, "1 + printed 8 + its own Empower 1")
    end)

    it("E-PR11. the MENU door (Phases._action_spell, real _prompt_action): one menu after the pick", function()
        board()
        Phases._prompt_action = real_prompt_action
        hand("player1", "Healing Light")
        Phases._action_spell("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.a1.health)
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(0, #(State._decision_queue or {}))
        assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
    end)

    -- ---- the six proposed-but-unbuilt examples ----

    it(
        "E-G6. the rescue's EMPTY arm: the only candidate gone when the clobbered offer returns -> cast completes",
        function()
            board()
            hand("player1", "Healing Light")
            local got = cast("player1", "Healing Light", { "k" })
            assert.are.same({ "a1" }, entry_names(State.pending_decision), "fixture: one candidate")
            State.units.a1.position = { 0, 1, 30 }
            State.set_pending_decision({
                type = "die_roll",
                player_key = "player1",
                context = {},
                callback = function() end,
            })
            assert.are.equal("die_roll", pending_type(), "fixture: the offer was clobbered")
            State.resolve_decision(5)
            assert.is_true(pending_type() ~= "mystic_reverberation", "no empty pick panel")
            assert.are.equal(1, #got, "the cast completed once")
            assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
        end
    )

    it("E-G7. the after-activation hand-off names the seat ACTIVE at the raise (Blue), not the caster", function()
        card_unit("E", "player2", { 0, 1, 0 })
        card_unit("T", "player1", { 0, 1, 1.4 })
        card_unit("k", "player1", { 0, 1, -1.4 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 1.4, 1, 0 })
        Engagement.update()
        State.units.k.exhausted = true
        State.players.player1.echo = 10
        hand("player1", "Arcane Mirroring")
        activate("E")
        Combat._die_override = 15
        Combat._die_override_persist = true
        auto_swift("Arcane Mirroring", { "k" })
        Phases._action_attack("E", "T", "melee")
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        assert.are.equal("mystic_reverberation", pending_type())
        assert.is_not_nil(State.units.E, "fixture: Kar-Mamok's hit did not kill")
        State.units.E.health = 1 -- the substitute's mirrored hit is lethal
        local seats = {}
        local real_after = Phases._action_after_activation
        Phases._action_after_activation = function(pk, ...)
            table.insert(seats, pk)
            return real_after(pk, ...)
        end
        State.resolve_decision({ card_name = "a1" })
        State.resolve_decision({ target_id = "E", attack_type = "melee" })
        Phases._action_after_activation = real_after
        assert.is_nil(State.units.E, "fixture: the substitute killed the active unit")
        assert.are.same({ "player2" }, seats, "Blue's activation ended: ONE hand-off, Blue's")
        assert.is_not_nil(State.pending_decision, "the next activation is asked for")
    end)

    it("E-G8. the cast WAITS on a suspended victim atom (an immune substitute's prompt)", function()
        card_unit("a2", "player1", { 10, 1, 0 })
        card_unit("k", "player1", { 11.4, 1, 0 }, { card_name = "Kar-Mamok" })
        card_unit("v", "player2", { 17, 1, 0 }, { card_name = "Gateway Guardian", health = 5 })
        card_unit("act", "player1", { -20, 1, -20 })
        State.players.player1.echo = 20
        Engagement.update()
        State.units.k.exhausted = true
        activate("act")
        hand("player1", "Heartstab Blast")
        local got = cast("player1", "Heartstab Blast", { "a2" })
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision({ card_name = "v" })
        assert.are.equal("spell_immunity", pending_type(), "fixture: the substitute is asked")
        assert.are.equal(0, #got, "the cast is still open")
        -- S138 (owner ruling): out of the hand while it resolves; "not yet
        -- discarded" reads off the discard (it read off the hand).
        assert.are.equal(0, count_in(State.players.player1.hand, "Heartstab Blast"))
        assert.are.equal(0, count_in(State.players.player1.discard, "Heartstab Blast"), "not yet discarded")
        State.resolve_decision({ ignore = false })
        assert.are.equal(1, #got)
        assert.are.equal(1, count_in(State.players.player1.discard, "Heartstab Blast"))
    end)

    it(
        "E-G13. the REAL replay frame marks a replayed swift as resolving (Arcane Mirroring's mirrored prompt)",
        function()
            card_unit("E", "player2", { 0, 1, 0 })
            card_unit("T", "player1", { 0, 1, 1.4 })
            card_unit("k", "player1", { 0, 1, -1.4 }, { card_name = "Kar-Mamok" })
            card_unit("a1", "player1", { 1.4, 1, 0 })
            Engagement.update()
            State.units.k.exhausted = true
            State.players.player1.echo = 10
            hand("player1", "Arcane Mirroring")
            activate("E")
            Combat._die_override = 10
            Combat._die_override_persist = true
            auto_swift("Arcane Mirroring", { "k" })
            Phases._action_attack("E", "T", "melee")
            State.resolve_decision({ target_id = "E", attack_type = "melee" })
            assert.are.equal("mystic_reverberation", pending_type())
            assert.is_false(Actions.is_resolving_swift(), "fixture: the original swift's frame is gone")
            State.resolve_decision({ card_name = "a1" })
            assert.are.equal("action_granted_attack_target", pending_type(), "fixture: the substitute's mirror")
            assert.is_true(Actions.is_resolving_swift(), "the replay frame names the swift it replays")
        end
    )

    it("E-G16. a DRAGGED card: the settle runs before the drop's release -> the card flies to the discard", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        Bridge._pending_spell_drop = { guid = "hl-guid", player_key = "player1", card_name = "Healing Light" }
        local to_discard, released = {}, 0
        local real_move, real_release = Bridge.move_card_to_discard, Bridge.release_spell_drop
        Bridge.move_card_to_discard = function(pk, guid)
            table.insert(to_discard, tostring(pk) .. ":" .. tostring(guid))
        end
        Bridge.release_spell_drop = function()
            released = released + 1
        end
        reload()
        Bridge.move_card_to_discard, Bridge.release_spell_drop = real_move, real_release
        assert.are.same({ "player1:hl-guid" }, to_discard, "the physical card follows the logical one")
        assert.are.equal(0, released, "never flown back to the hand")
    end)

    it(
        "E-G17. a class-A prompt inside the drain (the replayed mirror's granted attack): the tail still settles",
        function()
            card_unit("E", "player2", { 0, 1, 0 })
            card_unit("T", "player1", { 0, 1, 1.4 })
            card_unit("k", "player1", { 0, 1, -1.4 }, { card_name = "Kar-Mamok" })
            card_unit("a1", "player1", { 1.4, 1, 0 })
            Engagement.update()
            State.units.k.exhausted = true
            State.players.player1.echo = 10
            hand("player1", "Arcane Mirroring")
            activate("E")
            Combat._die_override = 10
            Combat._die_override_persist = true
            auto_swift("Arcane Mirroring", { "k" })
            Phases._action_attack("E", "T", "melee")
            State.resolve_decision({ target_id = "E", attack_type = "melee" })
            State.resolve_decision({ card_name = "a1" })
            assert.are.equal("action_granted_attack_target", pending_type(), "fixture: a class-A prompt is pending")
            Combat._die_override = nil
            Combat._die_override_persist = false
            reload()
            assert.are.equal(0, count_in(State.players.player1.hand, "Arcane Mirroring"), "not a free re-cast")
            assert.are.equal(1, count_in(State.players.player1.discard, "Arcane Mirroring"))
        end
    )
end)

describe("S73 F2 B (Echo of Sarstan): the third nested door, a reactive swift wrapper", function()
    local function echo_board(targets)
        card_unit("E", "player2", { 0, 1, 0 })
        card_unit("k", "player1", { 0, 1, 1.4 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 3, 1, 3 })
        Engagement.update()
        State.units.k.exhausted = true
        State.players.player1.echo = 10
        State.players.player1.deck = { "Ward of Valcaris", "Mind Harvest" }
        hand("player1", "Echo of Sarstan")
        activate("E")
        Combat._die_override = 15
        Combat._die_override_persist = true
        auto_swift("Echo of Sarstan", targets)
        Phases._action_attack("E", "k", "melee")
    end

    it(
        "B8. Echo -> tutored Ward of Valcaris on Kar-Mamok -> MR prompt -> reload: both discarded, the grant gone",
        function()
            echo_board({ "Ward of Valcaris", "k" })
            assert.are.equal("mystic_reverberation", pending_type(), "fixture: the nested Ward reverberates")
            assert.are.equal("player1", State.current_activation._free_next_spell, "fixture: Echo's grant is up")
            reload()
            local p1 = State.players.player1
            assert.are.equal(0, count_in(p1.hand, "Echo of Sarstan"), "the wrapper is not left in hand")
            assert.are.equal(1, count_in(p1.discard, "Echo of Sarstan"))
            assert.are.equal(1, count_in(p1.discard, "Ward of Valcaris"))
            assert.are.equal(0, count_in(p1.hand, "Ward of Valcaris"))
            assert.is_nil(act_flags().free, "Blue's activation does not keep Red's free grant")
        end
    )

    it("B9. Echo -> reload at the tutored card's own PICKER: Echo discarded, the tutored card stays in hand", function()
        echo_board({ "Ward of Valcaris" })
        assert.is_not_nil(State.pending_decision, "fixture: the tutored card's picker")
        assert.is_true(pending_type() ~= "mystic_reverberation")
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Echo of Sarstan"))
        assert.are.equal(1, count_in(p1.discard, "Echo of Sarstan"))
        assert.are.equal(1, count_in(p1.hand, "Ward of Valcaris"), "not cast: it stays in hand (the cancel's reading)")
        assert.is_nil(act_flags().free)
    end)
end)

describe("S73 F2 B (the legacy free-cast doors): the same grant, the same reload", function()
    it(
        "B10. Runefold -> a Healing Light out of the discard on Kar-Mamok -> MR prompt -> reload: banished, grant gone",
        function()
            board()
            State.players.player1.discard = { "Healing Light" }
            State.current_activation._runefold_available = true -- the legacy's own arming (Legacies' Runefold hook)
            local res = Legacies.play_runefold_spell("player1", "Healing Light", { "k" }, function() end)
            assert.is_true(res == nil or res.valid ~= false, "fixture: the Runefold cast is legal")
            assert.are.equal("mystic_reverberation", pending_type())
            reload()
            local p1 = State.players.player1
            assert.are.equal(1, count_in(p1.banish, "Healing Light"), "banished after resolving, as the door does live")
            assert.are.equal(0, count_in(p1.discard, "Healing Light"))
            assert.are.equal(0, count_in(p1.hand, "Healing Light"))
            assert.is_nil(act_flags().free, "no free cast afterwards")
        end
    )

    it("B11. Liastrum Transmuter -> the discounted cast on Kar-Mamok -> MR prompt -> reload: the grant gone", function()
        Legacies.register("player1", "Liastrum Transmuter")
        board()
        card_unit("fallen", "player2", { 30, 1, 30 }, { health = 1 })
        State.players.player1.hand = { "Healing Light" }
        Events.fire("on_unit_defeated", { unit_id = "fallen", owner = "player2", killer_owner = "player1" })
        assert.are.equal("liastrum_transmuter", pending_type(), "fixture: the legacy offers the cast")
        State.resolve_decision({ card_name = "Healing Light" })
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("mystic_reverberation", pending_type(), "fixture: the nested cast reverberates")
        assert.are.equal("player1", State.current_activation._free_next_spell, "fixture: the grant is up")
        reload()
        assert.is_true(not act_flags().free, "no free cast afterwards")
        assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
    end)

    it("B12. Chaotic Impulse -> the revealed card on Kar-Mamok -> MR prompt -> reload: the grant gone", function()
        Legacies.register("player1", "Chaotic Impulse")
        board()
        State.players.player1.deck = { "Healing Light" }
        Events.fire("on_unit_defeated", { unit_id = "fallen", owner = "player1", card_name = "Citadel Crossbowman" })
        assert.are.equal("chaotic_impulse", pending_type(), "fixture: the reveal offers the free cast")
        State.resolve_decision({ play = true })
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("mystic_reverberation", pending_type(), "fixture: the nested cast reverberates")
        -- S125 (FAQ July 2026 EFFIGY OF CHAOS: "do I still need to spend echo to
        -- play it? A: Yes."): Chaotic Impulse is no longer a free cast, so there
        -- is no free grant to leak; the extra-channel grant was spent by the
        -- payment.
        assert.is_nil(State.current_activation._free_next_spell, "S125: no free grant at all")
        assert.is_nil(State.current_activation._extra_channel_for, "S125: the one-cast grant is spent")
        reload()
        assert.is_nil(act_flags().free, "no free cast afterwards")
        assert.is_nil(State.current_activation and State.current_activation._extra_channel_for)
        assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
    end)
end)

-- =========================================================================
-- F. Fences for the comment claims and the item-1 audit.
-- =========================================================================
describe("S73 F2 F: fences", function()
    it(
        "F-D3. every rewalk def's slots are unit / position / item (FIXED_KINDS' mode / context are unreached)",
        function()
            local allowed = { unit = true, position = true, item = true }
            for name, cls in pairs(MysticReverberation.CLASS) do
                if cls == "rewalk" then
                    local def = Spells.DEFINITIONS[name]
                    for j, slot in ipairs(def.target_slots or {}) do
                        assert.is_true(
                            allowed[slot.kind] == true,
                            name .. " slot " .. j .. " is a " .. tostring(slot.kind)
                        )
                    end
                end
            end
        end
    )

    it("F-A. every replayable resolver that writes a player's echo asks Spells.is_replaying first", function()
        local function read(path)
            local f = assert(io.open(path, "r"))
            local t = f:read("*a")
            f:close()
            return t
        end
        local src = read("lua/effects/spells.lua")
            .. "\n"
            .. read("lua/effects/spells_swift.lua")
            .. "\n"
            .. read("lua/effects/pack_spells_a.lua") -- S78
            .. "\n"
            .. read("lua/effects/pack_spells_b.lua") -- S78
            .. "\n"
            .. read("lua/effects/nartak_spells.lua") -- S208
            .. "\n"
            .. read("lua/effects/jonru_spells.lua") -- S218
        local checked = 0
        for name, cls in pairs(MysticReverberation.CLASS) do
            if cls ~= "refused" and cls ~= "no_unit" and cls ~= "part" then
                local effect = Spells.DEFINITIONS[name].effect
                local head = '_resolvers["' .. effect .. '"] = function'
                local s = src:find(head, 1, true)
                assert.is_not_nil(s, "resolver source for " .. effect)
                local e = src:find("\nend\n", s, true)
                local body = src:sub(s, e)
                if body:find("%.echo%s*=") then
                    checked = checked + 1
                    assert.is_not_nil(body:find("is_replaying()", 1, true), name .. " gains echo on a replay")
                end
            end
        end
        assert.are.equal(2, checked, "Resonant Guard and Gift of Flesh are the two echo clauses")
    end)
end)

describe("S73 F2 B (more corners)", function()
    it("B13. control, no reload: a completed Rippling Potential leaves no record open", function()
        board()
        State.players.player1.deck = { "Healing Light", "Trample Through", "Mind Harvest" }
        hand("player1", "Rippling Potential")
        local got = cast("player1", "Rippling Potential", { "Healing Light", "Trample Through", "Healing Light", "k" })
        State.resolve_decision("decline")
        assert.are.equal(1, #got)
        assert.is_nil(Spells.open_cast_tails_record(), "the door's record closed with its terminal")
        assert.is_nil(act_flags().free)
    end)

    it("B14. the stolen card RESTS in the discard after the nested tail: the caster's own HAND copy is kept", function()
        board()
        State.players.player2.discard = { "Healing Light" }
        hand("player1", "Healing Light", "Spell Plunder")
        cast("player1", "Spell Plunder", { "Healing Light", "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        reload()
        local p1, p2 = State.players.player1, State.players.player2
        assert.are.same({ "Healing Light" }, p1.hand, "the caster's own copy stays in hand")
        assert.are.same({ "Spell Plunder" }, p1.discard)
        assert.are.same({ "Healing Light" }, p2.banish)
    end)

    it("B9b. Echo through the PROACTIVE swift door (a driver, inside its open window) -> picker -> reload", function()
        -- DRIVER PATH, labelled: a reaction-only swift reaches the proactive
        -- emitter only while its own window is open and its caster is the
        -- responder (S32 Stage D). A seat answers the window through the
        -- REACTIVE emitter (B8 / B9); a script calling Spells.play_spell from
        -- the window -- Stage 3's bot -- takes this door.
        card_unit("E", "player2", { 0, 1, 0 })
        card_unit("k", "player1", { 0, 1, 1.4 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 3, 1, 3 })
        Engagement.update()
        State.units.k.exhausted = true
        State.players.player1.echo = 10
        State.players.player1.deck = { "Ward of Valcaris", "Mind Harvest" }
        hand("player1", "Echo of Sarstan")
        activate("E")
        Combat._die_override = 15
        Combat._die_override_persist = true
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" and decision.player_key == "player1" then
                State._decision_auto_resolver = nil
                Spells.play_spell("player1", "Echo of Sarstan", { "Ward of Valcaris" }, function() end)
                return nil
            end
            return nil
        end
        Phases._action_attack("E", "k", "melee")
        assert.are.equal("action_select_spell_target", pending_type(), "fixture: the tutored Ward's picker")
        assert.are.equal("player1", State.current_activation._free_next_spell, "fixture: Echo's grant is up")
        reload()
        local p1 = State.players.player1
        assert.are.equal(0, count_in(p1.hand, "Echo of Sarstan"), "the wrapper is not left in hand")
        assert.are.equal(1, count_in(p1.discard, "Echo of Sarstan"))
        assert.are.equal(1, count_in(p1.hand, "Ward of Valcaris"))
        assert.is_nil(act_flags().free)
    end)
end)

describe("S73 F2 C (a faulting filter)", function()
    -- MINIMAL DEF, labelled: the only reachable row with a timing filter is
    -- Arcane Mirroring, whose filter cannot throw on a real trigger (a table),
    -- and whose slot's candidate_filter refuses every unit on a nil one
    -- (Spells.mirror_candidate_ok) -- so the "a faulting filter offers
    -- nothing" arm is pinned on a copy of Healing Light with a throwing filter.
    it("C3. a timing filter that THROWS offers nothing", function()
        board()
        local def = {}
        for key, v in pairs(Spells.DEFINITIONS["Healing Light"]) do
            def[key] = v
        end
        def.timing = {
            window = "any_time",
            filter = function()
                error("probe: a faulting filter")
            end,
        }
        Spells.DEFINITIONS["Zz Probe"] = def
        local ok, out = pcall(MysticReverberation.candidates, {
            player_key = "player1",
            card_name = "Zz Probe",
            dispatched_targets = { "k" },
        }, "k", "slot", 1)
        Spells.DEFINITIONS["Zz Probe"] = nil
        assert.is_true(ok, tostring(out))
        assert.are.same({}, out)
        -- control: the same def with a passing filter offers the ally
        def.timing.filter = function()
            return true
        end
        Spells.DEFINITIONS["Zz Probe"] = def
        local out2 = MysticReverberation.candidates({
            player_key = "player1",
            card_name = "Zz Probe",
            dispatched_targets = { "k" },
        }, "k", "slot", 1)
        Spells.DEFINITIONS["Zz Probe"] = nil
        assert.are.same({ "a1" }, out2, "control: the filter is the only thing refusing")
    end)
end)

describe("S73 F2 B (Runefold, before the nested cast resolved)", function()
    -- S73 F3 FLIPPED (owner ruling: the pre-resolution reload hole). This used
    -- to pin the hole -- the nested Healing Light left in HAND, paid, nothing
    -- banished. The nested cast's tail now opens at payment, so the reload
    -- settles it to the discard and Runefold's record then banishes THAT copy
    -- (the pile resolution would have reached); the caster's other copy stays.
    it("B10b. a reload at the nested cast's Spell Immunity prompt banishes the cast copy only", function()
        board()
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        State.players.player1.discard = { "Healing Light", "Healing Light" }
        State.current_activation._runefold_available = true -- the legacy's own arming
        Legacies.play_runefold_spell("player1", "Healing Light", { "g" }, function() end)
        assert.are.equal("spell_immunity", pending_type(), "fixture: the nested cast is suspended before resolving")
        reload()
        local p1 = State.players.player1
        assert.are.equal(1, count_in(p1.banish, "Healing Light"), "the cast copy reaches Runefold's banish")
        assert.are.equal(1, count_in(p1.discard, "Healing Light"), "the caster's OTHER copy is not banished")
        assert.are.equal(0, count_in(p1.hand, "Healing Light"), "the paid card is not left in hand")
        assert.is_nil(act_flags().free)
    end)
end)
