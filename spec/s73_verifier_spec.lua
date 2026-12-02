-- S73 INDEPENDENT VERIFIER: the cover gaps found by re-running mutations on a
-- fresh copy of the final S73 tree (8103 / 0). Each example below was RED under
-- the named mutation and GREEN on the restored tree; the mutation id refers to
-- scratchpad/s73/verifier-report.md.
--
-- Real CARD_DB units, real Spells.DEFINITIONS, real casts through
-- Spells.play_spell (the seat's door) wherever a seat can reach the state.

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

local function entry_names(d)
    local out = {}
    for _, e in ipairs((d and d.context and d.context.entries) or {}) do
        table.insert(out, e.name)
    end
    return out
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

---A real reload in main.lua's onLoad order (the s68 / F1 shape).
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
-- Red ally 20" away, a Blue enemy 4" away, 20 echo each.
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

describe("S73 verifier: cover gaps", function()
    it("VR1. the bot test is asked of the CASTER's seat: a bot OPPONENT does not silence a human Kar-Mamok", function()
        board()
        State.bot_players = { player2 = true }
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type(), "the human caster is asked")
        assert.are.same({ "a1" }, entry_names(State.pending_decision))
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.a1.health, "4 + 5: repeated on the pick")
    end)

    -- The settle's physical move names the PILE OWNER (the recall banishes into
    -- the discard owner's banish), not the caster.
    it(
        "VR2. a reload at the MR prompt after recalling from the OPPONENT's discard moves the card in THEIR piles",
        function()
            card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 6 })
            card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
            card_unit("r", "player1", { -20, 1, -20 }, { extra_skills = { { name = "Spell Recall", level = 1 } } })
            card_unit("e1", "player2", { 20, 1, 20 })
            State.players.player1.echo = 20
            State.players.player2.discard = { "Healing Light" }
            Engagement.update()
            activate("r")
            State.units.k.exhausted = true
            APSkills.use_skill("r", "Spell Recall", { "Healing Light", "player2", { "k" } }, function() end)
            assert.are.equal("mystic_reverberation", pending_type(), "fixture: the prompt is up")
            local moved = {}
            local real_move = Bridge.move_card_from_discard_to_banish
            Bridge.move_card_from_discard_to_banish = function(owner, name)
                table.insert(moved, tostring(owner) .. ":" .. tostring(name))
            end
            reload()
            Bridge.move_card_from_discard_to_banish = real_move
            assert.are.equal(1, count_in(State.players.player2.banish, "Healing Light"), "the discard owner's banish")
            assert.are.same({ "player2:Healing Light" }, moved, "the physical card moves in the OWNER's piles")
        end
    )

    -- The listener is unowned at priority 3: it sorts AFTER the seat's owned
    -- priority-3 triggers (S73 B design decision 1), so on one resolution
    -- Essence Burst's pick comes first and the Mystic Reverberation pick second.
    it("VR3. Essence Burst (owned, priority 3) is asked BEFORE Mystic Reverberation on the same resolution", function()
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 6 })
        card_unit("a1", "player1", { 0, 1, 4 }, { health = 4 })
        card_unit("x1", "player2", { 0, 1, -1.4 })
        card_unit("x2", "player2", { -1.4, 1, 0 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        Engagement.update()
        activate("k")
        EffectRegistry.register_legacy("player1", "Ihreniv")
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("essence_burst", pending_type(), "the owned trigger is asked first")
        State.resolve_decision({ card_name = "x1" })
        assert.are.equal("mystic_reverberation", pending_type(), "then the reverberation")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(9, State.units.a1.health, "4 + 5")
        assert.is_nil(State.pending_decision)
    end)

    -- The offer is computed again when its queued run starts (G35): an
    -- earlier continuation on the same drain can take the only substitute away.
    -- Here Dreadful Command (owned, priority 3, before MR) moves the only unit
    -- within 6" out of range; the MR run then finishes WITHOUT a prompt.
    it("VR4. an offer emptied by an EARLIER continuation (Dreadful Command's move) raises nothing", function()
        card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok", health = 10 })
        card_unit("f", "player1", { 0, 1, 5.5 }, { card_name = "Stitched Corpse" })
        card_unit("e1", "player2", { 20, 1, 20 })
        State.players.player1.echo = 20
        State.players.player2.echo = 20
        Engagement.update()
        activate("k")
        Legacies.register("player1", "Dreadful Command")
        assert.is_true(Movement.is_within("k", "f", 6), "fixture: f is a legal substitute at listener time")
        local seen = {}
        State._decision_auto_resolver = function(d)
            table.insert(seen, d.type)
            if d.type == "dreadful_command" then
                return { card_name = "f" }
            elseif d.type == "action_granted_choose" then
                return { destination = { x = 0, y = 1, z = 8.5 } }
            end
            return nil
        end
        hand("player1", "Forced March")
        local got = cast("player1", "Forced March", { "k" })
        State._decision_auto_resolver = nil
        assert.are.equal(8, State.units.k.health, "fixture: Forced March struck Kar-Mamok for 2")
        assert.is_false(Movement.is_within("k", "f", 6), "fixture: Dreadful Command moved f out of range")
        assert.is_nil(State.pending_decision, "no empty Mystic Reverberation prompt")
        for _, t in ipairs(seen) do
            assert.are_not.equal("mystic_reverberation", t)
        end
        assert.are.equal(1, #got, "the cast completed")
    end)

    -- The nested-cast record restores EXACTLY the flags its door restores, with
    -- the values the door saved. Chaotic Impulse saves `channel_played` as it
    -- stood before the free cast (false here: Kar-Mamok has played no channel).
    it("VR5. Chaotic Impulse -> MR prompt -> reload: channel_played goes back to its SAVED value (unset)", function()
        Legacies.register("player1", "Chaotic Impulse")
        board()
        assert.is_falsy(State.current_activation.channel_played, "fixture: no channel played yet")
        State.players.player1.deck = { "Healing Light" }
        Events.fire("on_unit_defeated", { unit_id = "fallen", owner = "player1", card_name = "Citadel Crossbowman" })
        assert.are.equal("chaotic_impulse", pending_type(), "fixture: the reveal offers the free cast")
        State.resolve_decision({ play = true })
        State.resolve_decision({ target_id = "k" })
        assert.are.equal("mystic_reverberation", pending_type(), "fixture: the nested cast reverberates")
        reload()
        assert.is_falsy(
            State.current_activation.channel_played,
            "the saved (unset) value -- Kar-Mamok may still channel"
        )
        assert.is_nil(State.current_activation._free_next_spell)
    end)

    -- Echo of Sarstan's door restores ONLY `_free_next_spell` (a nested
    -- channel's own `channel_played` stands). A reload inside Echo's nested
    -- cast must not touch the ACTIVE player's channel bookkeeping.
    it("VR6. Echo of Sarstan -> MR prompt -> reload: Blue's channel bookkeeping is left alone", function()
        card_unit("E", "player2", { 0, 1, 0 })
        card_unit("k", "player1", { 0, 1, 1.4 }, { card_name = "Kar-Mamok" })
        card_unit("a1", "player1", { 3, 1, 3 })
        Engagement.update()
        State.units.k.exhausted = true
        State.players.player1.echo = 10
        State.players.player1.deck = { "Ward of Valcaris", "Mind Harvest" }
        hand("player1", "Echo of Sarstan")
        activate("E")
        -- Blue already played a channel from hand this activation (reachable:
        -- a cast before the attack).
        State.current_activation.channel_played = true
        State.current_activation.channels_played_from_hand = 1
        Combat._die_override = 15
        Combat._die_override_persist = true
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" and decision.player_key == "player1" then
                State._decision_auto_resolver = nil
                return { card_name = "Echo of Sarstan", targets = { "Ward of Valcaris", "k" } }
            end
            return nil
        end
        Phases._action_attack("E", "k", "melee")
        assert.are.equal("mystic_reverberation", pending_type(), "fixture: the nested Ward reverberates")
        reload()
        assert.is_true(State.current_activation.channel_played, "Blue's channel stands")
        assert.are.equal(1, State.current_activation.channels_played_from_hand)
        assert.is_nil(State.current_activation._free_next_spell, "Red's grant is gone")
    end)
end)

-- =========================================================================
-- Seam-level pins (labelled: no seat path produces these inputs today; each
-- pins a DEFENSIVE guard whose removal no other example notices)
-- =========================================================================
describe("S73 verifier: seam pins (synthetic inputs, labelled)", function()
    local saved_heal = nil
    before_each(function()
        saved_heal = Spells._resolvers.heal
    end)
    after_each(function()
        Spells._resolvers.heal = saved_heal
    end)

    -- SYNTHETIC: Healing Light's real def, its resolver swapped for one that
    -- suspends and then completes TWICE. replay_effect's own latch must call
    -- `done` once (its docstring: "runs EXACTLY ONCE").
    it("VS1. replay_effect calls done exactly once when an async resolver completes twice", function()
        board()
        local complete = nil
        Spells._resolvers.heal = function(_def, _targets, _pk, on_complete)
            complete = on_complete
            return true
        end
        local calls = 0
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function()
                calls = calls + 1
            end,
        })
        assert.is_function(complete, "fixture: the resolver suspended")
        complete()
        complete()
        assert.are.equal(1, calls, "done exactly once")
        assert.are.equal(0, ResolutionStack.depth(), "the replay frame popped once")
    end)

    -- SYNTHETIC: a resolver that leaves a frame of its own on top. The replay
    -- pops ITS frame only if it is still on top -- it never pops a frame it did
    -- not push.
    it("VS2. replay_effect never pops a frame it did not push", function()
        board()
        local stray = { type = "spell", source_id = "stray", context = {} }
        Spells._resolvers.heal = function()
            ResolutionStack.push(stray)
        end
        local done_n = 0
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function()
                done_n = done_n + 1
            end,
        })
        assert.are.equal(1, done_n)
        assert.are.equal(stray, ResolutionStack.peek(), "the resolver's own frame is left where it was")
    end)

    -- SYNTHETIC (P4's shape): the bearer is MID-DEFEAT when the pick is
    -- answered. `candidates` asks `_alive(bearer)` (health > 0, not
    -- `_defeating`), not mere presence in State.units: a bearer being defeated
    -- offers nothing, so the pick declines.
    it("VS3. a pick answered while the bearer is mid-defeat declines", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type(), "fixture")
        State.units.k._defeating = true
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(4, State.units.a1.health, "nothing repeated")
        assert.is_nil(State.pending_decision)
    end)

    -- API-level (the E-PR7 precedent): a nested record's flags are written back
    -- ONLY onto the activation the door scoped. A different current activation
    -- is left alone.
    it("VS4. settle_cast_tails restores a nested record's flags only on the SAME activation", function()
        board()
        local act = State.current_activation
        act._free_next_spell = "player1"
        act.channel_played = false
        Spells.settle_cast_tails({
            {
                kind = "nested",
                player_key = "player1",
                unit_id = "a1", -- NOT the current activation's unit (k)
                keys = { "_free_next_spell", "channel_played", "channels_played_from_hand" },
                saved = { channel_played = true, channels_played_from_hand = 1 },
            },
        })
        assert.are.equal("player1", act._free_next_spell, "a different activation's grant is untouched")
        assert.is_false(act.channel_played)
    end)
end)
