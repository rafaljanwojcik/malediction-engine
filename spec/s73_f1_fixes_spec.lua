-- S73 FIXER F1: the review round's fixes to Mystic Reverberation and its seam.
--
--   A. Owner ruling (S73, after the build): a multi-part spell repeats ONLY
--      the bearer's part. "Repeat its effects on another unit" = only what
--      Kar-Mamok received -- Ravenous Swarm's 2 (not a second 4 on the enemy),
--      Consume Carcass's 3 (not a second banish), Dilemma of Fate's heal. The
--      three leave the "rewalk" class for "part": the amount the bearer
--      received (its `affected` record) dealt / healed on the substitute through
--      `Spells.replay_effect` opts.atom -- a replay frame, Spell Immunity on the
--      substitute, no on_spell_resolved.
--   B. The replay seam (revA-rules MINOR-1 / MINOR-2): a full stack refuses
--      before anything is dispatched or recorded; only the RESOLVER is trapped
--      -- a throw in the caller's own continuation propagates.
--   C. revA-cover's gaps, each with the reviewer's mutation named.
--   D. Drift: the real raise into the real renderer (D5); no spell resolver
--      reaches an action_resolved emitter (D7, measured unreachable).
--   E. The reload hole: a reload at a prompt raised from the on_spell_resolved
--      drain (Mystic Reverberation, Essence Burst, Dreadful Command, Warding
--      Insight) left the PAID spell card in the hand -- the cast's discard tail
--      was a closure. The open tail is now recorded and settled on load.
--   F. The chat line on a pick.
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
    end, { source_id = "s73f1_probe_" .. name })
    return n
end

local function capture_resolved()
    local payloads = {}
    Events.on("on_spell_resolved", function(d)
        table.insert(payloads, d)
    end, { source_id = "s73f1_probe_resolved" })
    return payloads
end

local function payload_for(payloads, card_name)
    for _, p in ipairs(payloads) do
        if p.card_name == card_name then
            return p
        end
    end
    return nil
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

-- =========================================================================
-- A. Multi-part spells repeat only the bearer's part (owner ruling)
-- =========================================================================
describe("S73 F1 A: the bearer's part", function()
    it("A1. Ravenous Swarm: the substitute ally takes 2 -- no second 4 on the enemy, no slot re-asked", function()
        board()
        hand("player1", "Ravenous Swarm")
        local got = cast("player1", "Ravenous Swarm", { "e1", "k" })
        assert.are.equal(8, State.units.e1.health, "fixture: the enemy took 4")
        assert.are.equal(4, State.units.k.health, "fixture: Kar-Mamok took 2")
        assert.are.equal("mystic_reverberation", pending_type())
        assert.are.same({ "a1" }, entry_names(State.pending_decision), "R1: an ally (the bearer's slot), in range")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(2, State.units.a1.health, "the substitute took the 2 Kar-Mamok took")
        assert.are.equal(8, State.units.e1.health, "the enemy is NOT hit a second time")
        assert.is_nil(State.pending_decision, "nothing re-asked")
        assert.are.equal(1, #got)
        assert.are.equal(17, State.players.player1.echo, "3 echo, once")
        assert.are.equal(1, count_in(State.players.player1.discard, "Ravenous Swarm"))
        assert.are.equal(0, ResolutionStack.depth())
    end)

    it("A2. Consume Carcass: the substitute heals 3 -- no second banish, the card slot is not re-asked", function()
        board()
        State.players.player1.discard = { "Boneclaw Raider" }
        hand("player1", "Consume Carcass")
        local got = cast("player1", "Consume Carcass", { "player1", "Boneclaw Raider", "k" })
        assert.are.equal(9, State.units.k.health, "fixture: Kar-Mamok recovered 3")
        assert.are.equal(1, count_in(State.players.player1.banish, "Boneclaw Raider"), "fixture: banished once")
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision({ card_name = "a1" })
        assert.is_nil(State.pending_decision, "the card slot is NOT re-asked")
        assert.are.equal(7, State.units.a1.health, "the substitute recovered 3")
        assert.are.equal(1, count_in(State.players.player1.banish, "Boneclaw Raider"), "no second banish")
        assert.are.equal(1, #got)
        assert.are.equal(1, count_in(State.players.player1.discard, "Consume Carcass"))
    end)

    it("A3. Dilemma of Fate (heal): the substitute heals 8", function()
        board()
        hand("player1", "Dilemma of Fate")
        cast("player1", "Dilemma of Fate", { "heal", "k" })
        assert.are.equal(14, State.units.k.health, "fixture: Kar-Mamok recovered 8")
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(12, State.units.a1.health, "4 + 8")
        assert.is_nil(State.pending_decision)
    end)

    -- Follow-up ruling (owner, S73): the PRINTED amount -- "repeat its effects"
    -- applies the spell's effect afresh to the substitute; the substitute's own
    -- cap / mitigation then applies through the normal heal / damage path.
    it("A4. PRINTED, not received: Kar-Mamok's heal capped at 4 still repeats as 8", function()
        board()
        State.units.k.health = 10
        hand("player1", "Dilemma of Fate")
        cast("player1", "Dilemma of Fate", { "heal", "k" })
        assert.are.equal(14, State.units.k.health, "fixture: capped at 14, 4 recovered")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(12, State.units.a1.health, "4 + 8")
    end)

    it("A5. a full-health Kar-Mamok that was healed (Consume Carcass) still reverberates the printed 3", function()
        board()
        State.units.k.health = 14
        State.players.player1.discard = { "Boneclaw Raider" }
        hand("player1", "Consume Carcass")
        local got = cast("player1", "Consume Carcass", { "player1", "Boneclaw Raider", "k" })
        assert.are.equal("mystic_reverberation", pending_type(), "he was in the heal's slot: affected")
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(7, State.units.a1.health, "4 + 3")
        assert.are.equal(1, #got, "the cast completed")
    end)

    it("A5c. the resolver never applied the bearer's part (nothing to banish, so no heal): no prompt", function()
        board()
        State.players.player1.discard = { "Stitched Corpse" }
        hand("player1", "Consume Carcass")
        local got = cast("player1", "Consume Carcass", { "player1", "Boneclaw Raider", "k" })
        assert.are.equal(6, State.units.k.health, "fixture: the named card was not there, nothing healed")
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, #got)
    end)

    it("A5b. Dilemma of Fate on a FULL-health Kar-Mamok: prompt; the substitute heals 8, capped by ITS max", function()
        board()
        State.units.k.health = 14
        State.units.a1.health = 10
        hand("player1", "Dilemma of Fate")
        cast("player1", "Dilemma of Fate", { "heal", "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(12, State.units.a1.health, "10 + 8, capped at the substitute's 12")
    end)

    -- The AoE VICTIM, printed: Kar-Mamok's 3 is fully ABSORBED (a Gateway
    -- Guardian's Protection), so he received 0 -- he was still in the blast.
    -- (Kar-Mamok's own Shielded 2 cannot show this: it applies only while he
    -- is REFRESHED, and Mystic Reverberation only while he is EXHAUSTED at
    -- resolution -- R2: the two conditions never hold together.)
    it(
        "A10. AoE victim, PRINTED: Kar-Mamok's hit absorbed to 0 still repeats the blast's 3 on the substitute",
        function()
            card_unit("a2", "player1", { 10, 1, 0 })
            card_unit("k", "player1", { 11.4, 1, 0 }, { card_name = "Kar-Mamok" })
            card_unit("v", "player2", { 17, 1, 0 }, { health = 5 })
            -- S103: Protection reaches a NEARBY ally (1", was 6"): 0.9" from Kar-Mamok,
            -- 1.28" from a2 -- still outside the Heartstab blast, as (13, 5) was.
            card_unit("g", "player1", { 11.4, 1, 2.4 }, { card_name = "Gateway Guardian" })
            card_unit("act", "player1", { -20, 1, -20 })
            State.players.player1.echo = 20
            Engagement.update()
            State.units.k.exhausted = true
            activate("act")
            hand("player1", "Heartstab Blast")
            cast("player1", "Heartstab Blast", { "a2" })
            assert.are.equal("damage_absorb", pending_type(), "fixture: the Guardian offers to absorb Kar-Mamok's 3")
            State.resolve_decision({ absorb = true })
            assert.are.equal(14, State.units.k.health, "fixture: Kar-Mamok received nothing")
            assert.are.equal("mystic_reverberation", pending_type(), "he was in the blast: affected")
            State.resolve_decision({ card_name = "v" })
            assert.are.equal(2, State.units.v.health, "the printed 3, not the 0 he received")
        end
    )

    -- Ruling 2 (owner, S73): an AoE CENTRED on Kar-Mamok repeats the whole
    -- blast around the substitute (being the centre IS his part).
    it(
        "A11. AoE ANCHOR: the whole blast is repeated around the substitute; the original victims are not re-hit",
        function()
            card_unit("k", "player1", { 0, 1, 0 }, { card_name = "Kar-Mamok" })
            card_unit("near_k", "player2", { 1.4, 1, 0 })
            card_unit("a1", "player1", { 0, 1, 5 })
            card_unit("x", "player2", { 0, 1, 6.4 })
            State.players.player1.echo = 20
            Engagement.update()
            activate("k")
            hand("player1", "Heartstab Blast")
            cast("player1", "Heartstab Blast", { "k" })
            local near_hp = State.units.near_k.health
            assert.are.equal(9, near_hp, "fixture: the blast around Kar-Mamok hit near_k")
            assert.are.equal(12, State.units.x.health, "fixture: x is not near Kar-Mamok")
            State.resolve_decision({ card_name = "a1" })
            assert.are.equal(9, State.units.x.health, "the blast around the substitute hit x")
            assert.are.equal(near_hp, State.units.near_k.health, "near_k (not near the substitute) is not hit again")
        end
    )

    it("A6. the substitute's Spell Immunity is asked (slot 2, not targets[1]); an ignore repeats nothing", function()
        board()
        -- S103: Protection reaches a NEARBY ally (1", was 6"): 0.9" from Kar-Mamok.
        card_unit("g", "player1", { -2.4, 1, 0 }, { card_name = "Gateway Guardian", health = 5 })
        hand("player1", "Ravenous Swarm")
        cast("player1", "Ravenous Swarm", { "e1", "k" })
        -- The Guardian's Protection (nearby, 1") offers to absorb Kar-Mamok's 2.
        assert.are.equal("damage_absorb", pending_type(), "fixture: Protection is offered first")
        State.resolve_decision({ absorb = false })
        assert.are.equal(4, State.units.k.health, "fixture: Kar-Mamok took the 2")
        assert.are.same({ "a1", "g" }, entry_names(State.pending_decision))
        State.resolve_decision({ card_name = "g" })
        local d = State.pending_decision
        assert.are.equal("spell_immunity", d and d.type)
        assert.are.equal("g", d.context.target_id, "the SUBSTITUTE is asked")
        State.resolve_decision({ ignore = true })
        assert.are.equal(5, State.units.g.health)
        assert.are.equal(8, State.units.e1.health)
        assert.is_nil(State.pending_decision)
    end)

    it("A7. the part replay is not a cast: no echo, no on_spell_resolved; recorded on a spell_replay frame", function()
        board()
        local resolved = count_event("on_spell_resolved")
        local tops = {}
        Events.on("on_damage_dealt", function(p)
            local top = ResolutionStack.peek()
            tops[p.target_id or p.unit_id or "?"] = top and top.type or "none"
        end, { source_id = "s73f1_top" })
        hand("player1", "Ravenous Swarm")
        cast("player1", "Ravenous Swarm", { "e1", "k" })
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(1, resolved.value, "the cast's own resolution only")
        assert.are.equal(17, State.players.player1.echo)
        assert.are.equal("spell_replay", tops.a1, "the substitute's damage lands on the replay's frame")
    end)

    it("A8. a lethal part is defeated through process_defeat (no killer)", function()
        board()
        State.units.a1.health = 2
        hand("player1", "Ravenous Swarm")
        cast("player1", "Ravenous Swarm", { "e1", "k" })
        State.resolve_decision({ card_name = "a1" })
        assert.is_nil(State.units.a1, "defeated")
        assert.are.equal(0, ResolutionStack.depth())
    end)

    it(
        "A9. the classes: the three are `part`; Trial of Stone / Trample Through / Telekinesis / Rebounding stay",
        function()
            assert.are.equal("part", MysticReverberation.CLASS["Ravenous Swarm"])
            assert.are.equal("part", MysticReverberation.CLASS["Consume Carcass"])
            assert.are.equal("part", MysticReverberation.CLASS["Dilemma of Fate"])
            assert.are.equal("rewalk", MysticReverberation.CLASS["Trial of Stone"])
            assert.are.equal("rewalk", MysticReverberation.CLASS["Trample Through"])
            assert.are.equal("rewalk", MysticReverberation.CLASS["Telekinesis"])
            assert.are.equal("rewalk", MysticReverberation.CLASS["Rebounding Throw"])
            assert.are.equal("rewalk", MysticReverberation.CLASS["Shatter"])
        end
    )
end)

-- =========================================================================
-- B. The replay seam: stack full; only the resolver is trapped
-- =========================================================================
describe("S73 F1 B: Spells.replay_effect", function()
    it("B1. a FULL stack refuses before dispatch: nothing healed, nothing recorded below, done(false)", function()
        board()
        local below = nil
        for _ = 1, ResolutionStack.MAX_DEPTH do
            below = {
                type = "spell",
                source_id = "Healing Light",
                context = Spells.cast_frame_context("player1", "Healing Light", 2),
            }
            assert.is_true(ResolutionStack.push(below))
        end
        local calls = {}
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(4, State.units.a1.health, "nothing dispatched")
        assert.is_nil(below.context.affected.a1, "nothing recorded on the frame below")
        assert.are.same({}, below.context.healed)
        assert.are.equal(1, #calls)
        assert.is_false(calls[1].replayed)
        assert.are.equal("stack full", calls[1].reason)
        assert.are.equal(ResolutionStack.MAX_DEPTH, ResolutionStack.depth(), "nobody's frame popped")
    end)

    it("B2. a SYNC channel replay: a throw in the caller's continuation propagates, not 'replaying failed'", function()
        board()
        local lines = chat_spy()
        local calls = 0
        local ok, err = pcall(Spells.replay_effect, {
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function()
                calls = calls + 1
                error("caller tail blew up")
            end,
        })
        assert.is_false(ok, "the caller's own throw must reach the caller")
        assert.is_truthy(tostring(err):find("caller tail blew up", 1, true))
        assert.are.equal(0, chat_count(lines, "replaying Healing Light failed"), "not misreported as the resolver")
        assert.are.equal(1, calls)
        assert.are.equal(9, State.units.a1.health)
        assert.are.equal(0, ResolutionStack.depth(), "the frame popped BEFORE done")
    end)

    it("B3. a SYNC swift replay (Diehard): the same -- the caller's throw propagates", function()
        board()
        local lines = chat_spy()
        local calls = 0
        local ok = pcall(Spells.replay_effect, {
            card_name = "Diehard",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function()
                calls = calls + 1
                error("caller tail blew up")
            end,
        })
        assert.is_false(ok)
        assert.are.equal(0, chat_count(lines, "replaying Diehard failed"))
        assert.are.equal(1, calls)
    end)

    it("B4. control: a resolver that THROWS is still trapped, printed and finished false", function()
        board()
        local lines = chat_spy()
        local real = Spells._resolvers.heal
        Spells._resolvers.heal = function()
            error("resolver blew up")
        end
        local calls = {}
        local ok = pcall(Spells.replay_effect, {
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        Spells._resolvers.heal = real
        assert.is_true(ok)
        assert.are.equal(1, chat_count(lines, "replaying Healing Light failed"))
        assert.are.equal(1, #calls)
        assert.is_false(calls[1].replayed)
        assert.are.equal("error", calls[1].reason)
        assert.are.equal(0, ResolutionStack.depth())
    end)

    it("B5. an ATOM with a full stack refuses the same way", function()
        board()
        for _ = 1, ResolutionStack.MAX_DEPTH do
            ResolutionStack.push({ type = "spell", source_id = "x", context = { affected = {}, healed = {} } })
        end
        local calls = {}
        Spells.replay_effect({
            card_name = "Ravenous Swarm",
            player_key = "player1",
            targets = { "e1", "a1" },
            substitute_id = "a1",
            atom = { kind = "damage", amount = 2 },
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(4, State.units.a1.health)
        assert.are.equal("stack full", calls[1] and calls[1].reason)
    end)

    it("B6. an ATOM records on the replay's own frame: a damage atom and a heal atom, done once each", function()
        board()
        local calls = {}
        Spells.replay_effect({
            card_name = "Ravenous Swarm",
            player_key = "player1",
            targets = { "e1", "a1" },
            substitute_id = "a1",
            atom = { kind = "damage", amount = 2 },
            done = function(r)
                table.insert(calls, r)
            end,
        })
        Spells.replay_effect({
            card_name = "Consume Carcass",
            player_key = "player1",
            targets = { "player1", "Boneclaw Raider", "far" },
            substitute_id = "far",
            atom = { kind = "heal", amount = 3 },
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(2, #calls)
        assert.is_true(calls[1].replayed)
        assert.are.equal(2, calls[1].affected.a1 and calls[1].affected.a1.damage)
        assert.is_nil(calls[1].affected.e1, "never the spell's other part")
        assert.are.equal(12, State.units.e1.health)
        assert.are.equal(3, calls[2].affected.far and calls[2].affected.far.healed)
        assert.are.equal(7, State.units.far.health)
        assert.are.equal(0, ResolutionStack.depth())
    end)
end)

-- =========================================================================
-- C. revA-cover's gaps (each names the reviewer's mutation)
-- =========================================================================
describe("S73 F1 C: cover gaps", function()
    -- G-2 / E3: the proactive payload's INHERITED trigger_context.
    -- S126: July 2026 FAQ p22, RETRIBUTION: "Q: Can I play Retribution before
    -- suffering damage? A: No." Retribution now answers `damage_suffered`
    -- (after the damage lands), so Echo of Sarstan -- "If an ally WOULD suffer
    -- damage", the damage_about_to_be_dealt window -- can no longer tutor it:
    -- its search keeps own-window reactions only.
    it("C1 (G-2, S126). Echo of Sarstan no longer tutors Retribution: it is not castable before the damage", function()
        local caster = card_unit("u1", "player1", { 0, 1, 0 })
        activate(caster)
        local enemy = card_unit("e1", "player2", { 20, 1, 20 })
        State.players.player1.hand = { "Echo of Sarstan" }
        State.players.player1.deck = { "Retribution" }
        State.players.player1.echo = 10
        local payloads = capture_resolved()
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                return { card_name = "Echo of Sarstan" }
            end
            if decision.type == "echo_of_sarstan" then
                return { card_name = "Retribution" }
            end
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = enemy,
        }, function() end)
        assert.is_nil(payload_for(payloads, "Retribution"), "no Retribution was cast before the damage")
        assert.are.same({ "Retribution" }, State.players.player1.deck, "it stays in the deck")
    end)

    -- G-1 / C4: a REACTIVE swift's spell damage is recorded.
    it("C2 (G-1). a reactive Retribution records its damage on the swift frame: affected[attacker].damage", function()
        local caster = card_unit("u1", "player1", { 0, 1, 0 })
        activate(caster)
        local enemy = card_unit("e1", "player2", { 20, 1, 20 })
        State.players.player1.hand = { "Retribution" }
        State.players.player1.echo = 10
        local payloads = capture_resolved()
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                return { card_name = "Retribution" }
            end
            return nil
        end
        -- S126: Retribution's window is `damage_suffered` (FAQ p22).
        SpellsSwift.check_timing_window("damage_suffered", {
            target_id = caster,
            amount = 3,
            source = "attack",
            source_unit_id = enemy,
        }, function() end)
        local p = payload_for(payloads, "Retribution")
        assert.is_true(p and p.reactive == true, "the reactive door")
        assert.are.equal(3, p.affected[enemy] and p.affected[enemy].damage)
    end)

    -- G-3 / S1: slot_accepts' 6th parameter.
    it(
        "C3 (G-3). slot_accepts(Arcane Mirroring) reads the trigger: engaged ally yes, nil ctx no, unengaged no",
        function()
            card_unit("k", "player1", { -20, 1, -20 }, { card_name = "Kar-Mamok" })
            card_unit("a", "player1", { 0, 1, 0 })
            card_unit("e", "player2", { 0, 1, 1.4 })
            card_unit("lone", "player1", { 15, 1, 15 })
            Engagement.update()
            local ctx = { action_type = "attack", attack_type = "melee", ap_cost = 1 }
            assert.is_true(Spells.slot_accepts("Arcane Mirroring", "player1", 1, "a", {}, ctx))
            assert.is_false(Spells.slot_accepts("Arcane Mirroring", "player1", 1, "a", {}, nil))
            assert.is_false(Spells.slot_accepts("Arcane Mirroring", "player1", 1, "lone", {}, ctx))
        end
    )

    -- G-4 / S3: a non-unit slot answers false.
    it("C4 (G-4). slot_accepts on a non-unit slot (Trample Through's position) is false", function()
        board()
        assert.is_false(Spells.slot_accepts("Trample Through", "player1", 2, "a1", { "k" }))
    end)

    -- G-5 / R1: a substitute outside slot 1, at the seam.
    it("C5 (G-5). replay Ravenous Swarm {e1, g}, substitute g: the prompt names g; an ignore spares e1", function()
        board()
        card_unit("g", "player1", { -4, 1, 0 }, { card_name = "Gateway Guardian", health = 5 })
        local calls = {}
        Spells.replay_effect({
            card_name = "Ravenous Swarm",
            player_key = "player1",
            targets = { "e1", "g" },
            substitute_id = "g",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        local d = State.pending_decision
        assert.are.equal("spell_immunity", d and d.type)
        assert.are.equal("g", d.context.target_id)
        State.resolve_decision({ ignore = true })
        assert.are.equal(12, State.units.e1.health)
        assert.are.equal(1, #calls)
        assert.is_false(calls[1].replayed)
    end)

    -- G-6 / R3 + R4: the swift arm, sync.
    it("C6 (G-6). a SYNC swift replay (Diehard): the floor lands on the substitute, done once, depth 0", function()
        board()
        local calls = {}
        Spells.replay_effect({
            card_name = "Diehard",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal(1, #calls)
        assert.is_true(calls[1].replayed)
        assert.are.equal(0, ResolutionStack.depth())
        Combat.apply_damage("a1", 50, { source = "attack" })
        assert.is_true((State.units.a1 and State.units.a1.health or 0) >= 1, "Diehard's floor holds on the substitute")
    end)

    -- G-6 / R3 + R4: the swift arm, ASYNC, with the trigger.
    it("C7 (G-6). an ASYNC swift replay (Arcane Mirroring, move): done waits on the mirrored prompt", function()
        card_unit("act", "player1", { -20, 1, -20 })
        card_unit("a", "player1", { 0, 1, 0 })
        card_unit("e", "player2", { 20, 1, 20 })
        activate("act")
        local calls = {}
        Spells.replay_effect({
            card_name = "Arcane Mirroring",
            player_key = "player1",
            targets = { "a" },
            trigger_context = { action_type = "move", actor_id = "e", ap_cost = 1 },
            substitute_id = "a",
            done = function(r)
                table.insert(calls, r)
            end,
        })
        assert.are.equal("action_granted_move", pending_type(), "the substitute's mirrored move is asked")
        assert.are.equal(0, #calls, "done waits on the prompt")
        assert.are.equal("spell_replay", ResolutionStack.peek() and ResolutionStack.peek().type)
        State.resolve_decision("decline")
        assert.are.equal(1, #calls)
        assert.are.equal(0, ResolutionStack.depth())
    end)

    -- G-7 / R5: the frame pops BEFORE done.
    it("C8 (G-7). inside done the replay's frame is already off the stack (the parent is on top)", function()
        board()
        local parent = {
            type = "spell",
            source_id = "Healing Light",
            context = Spells.cast_frame_context("player1", "Healing Light", 2),
        }
        ResolutionStack.push(parent)
        local seen = "unset"
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "a1" },
            substitute_id = "a1",
            done = function()
                seen = ResolutionStack.peek()
            end,
        })
        assert.are.equal(parent, seen)
    end)

    -- G-8 / R6: the ignore's chat line.
    it("C9 (G-8). an ignored replay prints the Spell Immunity line", function()
        board()
        card_unit("g", "player1", { 0, 1, -4 }, { card_name = "Gateway Guardian", health = 5 })
        local lines = chat_spy()
        Spells.replay_effect({
            card_name = "Healing Light",
            player_key = "player1",
            targets = { "g" },
            substitute_id = "g",
            done = function() end,
        })
        State.resolve_decision({ ignore = true })
        assert.are.equal(1, chat_count(lines, "Gateway Guardian ignores Healing Light (Spell Immunity)"))
    end)

    local function walk(card, fixed, tc, out)
        local def = Spells.DEFINITIONS[card]
        Phases._walk_target_slots("player1", card, def, {
            fixed = fixed,
            trigger_context = tc,
            on_targets = function(t)
                out.targets = t
                table.insert(out, "targets")
            end,
            on_cancel = function()
                table.insert(out, "cancel")
            end,
            on_refused = function()
                table.insert(out, "refused")
            end,
        })
    end

    -- G-9 / W1: a fixed MODE is validated.
    it("C10 (G-9). Dilemma of Fate: a legal fixed mode is accepted unasked; an unknown mode cancels", function()
        board()
        local out = {}
        walk("Dilemma of Fate", { [1] = "heal", [2] = "a1" }, nil, out)
        assert.are.equal(1, #out)
        assert.are.equal("targets", out[1])
        assert.are.same({ "heal", "a1" }, out.targets)
        assert.is_nil(State.pending_decision, "the opponent is not asked")
        local bad = {}
        -- The refusal must come from SLOT 1's own mode check: slot 2's filter
        -- reads slot 1's answer and would refuse an unknown mode too, so the
        -- outcome alone cannot tell the two gates apart -- the message can.
        local lines = chat_spy()
        walk("Dilemma of Fate", { [1] = "no_such_mode", [2] = "a1" }, nil, bad)
        assert.are.same({ "cancel" }, bad)
        assert.are.equal(1, chat_count(lines, "the fixed answer for target slot 1 is not legal"))
    end)

    -- G-11 / W5: an illegal fixed answer is a CANCEL, not a refusal.
    it("C11 (G-11). an illegal fixed unit goes to on_cancel even with on_refused supplied", function()
        board()
        local out = {}
        walk("Trample Through", { [1] = "e1" }, nil, out)
        assert.are.same({ "cancel" }, out)
    end)

    -- G-12 / W7: a fixed CONTEXT slot -- the caller's value wins.
    it("C12 (G-12). Price of Devotion: a fixed context value replaces the trigger's field", function()
        card_unit("v", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("friend", "player1", { 0, 1, 3 })
        local out = {}
        walk(
            "Price of Devotion",
            { [1] = "v", [2] = "friend", [3] = 7 },
            { target_id = "v", pre_damage_health = 4 },
            out
        )
        assert.are.equal(1, #out)
        assert.are.equal("targets", out[1])
        assert.are.same({ "v", "friend", 7 }, out.targets)
    end)

    -- G-10 / W2: a FREE position cannot be pre-answered.
    it("C13 (G-10). Cataclysmic Blast: a fixed FREE position is refused (cancel)", function()
        board()
        local out = {}
        walk("Cataclysmic Blast", { [1] = { 0, 1, 0 } }, nil, out)
        assert.are.same({ "cancel" }, out)
    end)

    -- G-10 / W3: the missing-anchor refusal. No SHIPPED def reaches it (every
    -- anchored position slot follows a mandatory unit slot, and each shipped
    -- position_filter refuses a missing unit itself), so this is the seam's
    -- generic guard pinned on a minimal def: an OPTIONAL unit slot that finds
    -- no candidate is skipped, leaving the position slot with no anchor.
    it("C13b (G-10). a fixed anchored position with NO anchor (its unit slot skipped) is refused", function()
        card_unit("e1", "player2", { 4, 1, 0 })
        local def = {
            spell_type = "channel",
            echo_cost = 1,
            effect = "telekinesis",
            target_slots = {
                { kind = "unit", filter = "allies", optional = true, prompt = "an ally (optional)" },
                { kind = "position", prompt = "where" },
            },
        }
        local out = {}
        Phases._walk_target_slots("player1", "S73 F1 probe", def, {
            fixed = { [2] = { 0, 1, 3 } },
            on_targets = function()
                table.insert(out, "targets")
            end,
            on_cancel = function()
                table.insert(out, "cancel")
            end,
        })
        assert.are.same({ "cancel" }, out)
    end)

    -- G-13 / U2: the empty-entries branch hides a stale pick panel. EQUIVALENT
    -- under the reviewer's mutation (measured S73 F1): every show runs
    -- _show_hud_prompt's default-hide pass (_hide_reactive_popups), which hides
    -- engineSwiftReaction and clears its slots on its own -- the branch's
    -- explicit hide is redundant. Kept as the behavioural pin.
    it("C14 (G-13). an empty MR prompt after a populated pick panel hides the panel", function()
        local actives = {}
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "active" then
                actives[id] = val
            end
        end
        local function mr(entries)
            return {
                type = "mystic_reverberation",
                player_key = "player1",
                context = { card_name = "Healing Light", bearer_id = "k", entries = entries },
            }
        end
        UI_Decision.show(mr({ { label = "Boneclaw Raider", name = "a1" }, { label = "Boneclaw Raider", name = "a2" } }))
        local shown = actives.engineSwiftReaction
        UI_Decision.show(mr({}))
        local after = actives.engineSwiftReaction
        _G.UI.setAttribute = saved_set
        assert.are.equal("true", shown, "fixture: the populated prompt showed the panel")
        assert.are.equal("false", after, "the empty prompt hid it")
    end)
end)

-- =========================================================================
-- D. Drift
-- =========================================================================
describe("S73 F1 D: drift", function()
    it("D5. the REAL raise renders: title, PICK A UNIT, one button per entry, a click repeats the spell", function()
        board()
        hand("player1", "Healing Light")
        local texts = {}
        local saved_set = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            end
        end
        cast("player1", "Healing Light", { "k" })
        local d = State.pending_decision
        assert.are.equal("mystic_reverberation", d and d.type)
        local ok = UI_Decision.show(d)
        _G.UI.setAttribute = saved_set
        assert.is_true(ok)
        assert.are.equal(
            'MYSTIC REVERBERATION — repeat Healing Light on another unit within 6"',
            texts.enginePromptText
        )
        assert.are.equal("PICK A UNIT", texts.engineSwiftReactionTitle)
        assert.are.equal("Boneclaw Raider", texts.engineSwiftReactionBtn1)
        onSwiftReactionBtn1Click()
        assert.are.equal(9, State.units.a1.health, "the panel's click reached the raiser's callback")
    end)

    -- D3: the reaction-offer probe now evaluates a unit slot through the walk's
    -- own synth (Phases._unit_slot_synth). Behaviour-identical on every
    -- shipped def (the S73 F1 sweep: 2484 probes, 0 differences); the existing
    -- slot-walk / reaction-offer specs pin the trigger threading. This pins the
    -- header's FALL-OPEN for a synth the walk would abort on -- an authoring
    -- fault no shipped def has, so a minimal def is the only way to reach it.
    it("D3. the probe falls OPEN where the walk's synth refuses (a non-function candidate_filter)", function()
        card_unit("a1", "player1", { 0, 1, 0 })
        local slot = { kind = "unit", filter = "allies", candidate_filter = "not a function" }
        assert.is_true(Phases._slot_has_candidates("player1", {}, slot, nil))
        local none = { kind = "unit", filter = "enemies" }
        assert.is_false(Phases._slot_has_candidates("player1", {}, none, nil), "control: no enemy on the board")
    end)

    -- D7: a PROACTIVE swift's frame is typed "spell", so it escapes the three
    -- `is_resolving_swift` gates. MEASURED unreachable: the three emitters
    -- (Actions.perform_attack, _action_move's tail, _action_skill's callback)
    -- all require the ACTIVE unit's PAID 1-AP action, and no spell resolver
    -- calls any of them -- every spell-driven action goes through a granted
    -- door that raises no window. This fence goes red the day a resolver does.
    it("D7. no spell resolver calls an action_resolved emitter (so the 'spell'-typed frame cannot leak one)", function()
        local offenders = {}
        for _, path in ipairs({ "lua/effects/spells.lua", "lua/effects/spells_swift.lua" }) do
            local fh = assert(io.open(path, "r"))
            local n = 0
            for line in fh:lines() do
                n = n + 1
                local code = line:gsub("%-%-.*$", "")
                if
                    code:find("perform_attack%s*%(")
                    or code:find("_action_move%s*%(")
                    or code:find("_action_skill%s*%(")
                    or code:find("_action_attack%s*%(")
                then
                    table.insert(offenders, path .. ":" .. n)
                end
            end
            fh:close()
        end
        assert.are.same({}, offenders)
    end)
end)

-- =========================================================================
-- E. The reload hole: a prompt raised from the on_spell_resolved drain
-- =========================================================================
describe("S73 F1 E: a reload inside the on_spell_resolved drain settles the cast's discard", function()
    it("E1. mystic_reverberation: the paid card goes to the discard, not back to a free re-cast", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        -- S138 (owner ruling): the resolving card is out of the hand; the
        -- pending tail reads off the discard (it read off the hand).
        assert.are.equal(0, count_in(State.players.player1.hand, "Healing Light"))
        assert.are.equal(0, count_in(State.players.player1.discard, "Healing Light"), "fixture: the tail is pending")
        local lines = chat_spy()
        reload()
        assert.are.equal(0, count_in(State.players.player1.hand, "Healing Light"), "not a free re-cast")
        assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
        assert.are.equal(18, State.players.player1.echo, "paid once, not refunded")
        assert.are.equal(1, chat_count(lines, "Reloaded: Red's spell effect was abandoned."))
        assert.are.equal("action_choose_action", pending_type())
    end)

    it("E2. essence_burst: the same hole, the same settle", function()
        card_unit("c", "player1", { -20, 1, -20 })
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("x1", "player2", { 0, 1, 1.4 })
        card_unit("x2", "player2", { 1.4, 1, 0 })
        State.players.player1.echo = 20
        Engagement.update()
        activate("c")
        EffectRegistry.register_legacy("player1", "Ihreniv")
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "a1" })
        assert.are.equal("essence_burst", pending_type())
        reload()
        assert.are.equal(0, count_in(State.players.player1.hand, "Healing Light"))
        assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
    end)

    it("E3. dreadful_command: the same hole, the same settle", function()
        card_unit("c", "player1", { -20, 1, -20 })
        card_unit("f", "player1", { 0, 1, 0 }, { card_name = "Stitched Corpse" })
        card_unit("x1", "player2", { 10, 1, 10 })
        State.players.player1.echo = 20
        Engagement.update()
        activate("c")
        assert.is_true(EffectRegistry.card_has_subtype(CARD_DB["Stitched Corpse"], "Fallen"), "fixture")
        Legacies.register("player1", "Dreadful Command")
        hand("player1", "Forced March")
        cast("player1", "Forced March", { "x1" })
        assert.are.equal("dreadful_command", pending_type())
        reload()
        assert.are.equal(0, count_in(State.players.player1.hand, "Forced March"))
        assert.are.equal(1, count_in(State.players.player1.discard, "Forced March"))
    end)

    it("E4. warding_insight (a REACTIVE swift, Diehard): the same hole; the reactive tail's source", function()
        local e = card_unit("e", "player2", { 20, 1, 20 })
        activate(e)
        card_unit("a1", "player1", { 0, 1, 0 })
        State.players.player1.echo = 20
        State.players.player1.deck = { "Healing Light", "Healing Light" }
        Legacies.register("player1", "Warding Insight")
        hand("player1", "Diehard")
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                State._decision_auto_resolver = nil
                return { card_name = "Diehard", targets = { "a1" } }
            end
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = "a1",
            amount = 3,
            source = "attack",
            source_unit_id = e,
        }, function() end)
        assert.are.equal("warding_insight", pending_type())
        local discards = {}
        Events.on("on_card_discarded", function(p)
            table.insert(discards, p.card_name .. ":" .. tostring(p.source))
        end, { source_id = "s73f1_discards" })
        reload()
        assert.are.equal(0, count_in(State.players.player1.hand, "Diehard"))
        assert.are.equal(1, count_in(State.players.player1.discard, "Diehard"))
        assert.are.same({ "Diehard:reactive_swift" }, discards, "the reactive source moves the physical card")
    end)

    it("E4b. essence_burst off a PROACTIVE swift (Somber Surrender): the same hole, the same settle", function()
        card_unit("c", "player1", { -20, 1, -20 })
        card_unit("src", "player1", { 20, 1, -20 }, { health = 10 })
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("x1", "player2", { 0, 1, 1.4 })
        card_unit("x2", "player2", { 1.4, 1, 0 })
        State.players.player1.echo = 20
        Engagement.update()
        activate("c")
        EffectRegistry.register_legacy("player1", "Ihreniv")
        hand("player1", "Somber Surrender")
        cast("player1", "Somber Surrender", { "src", "a1", 3 })
        assert.are.equal("essence_burst", pending_type())
        reload()
        assert.are.equal(0, count_in(State.players.player1.hand, "Somber Surrender"))
        assert.are.equal(1, count_in(State.players.player1.discard, "Somber Surrender"))
    end)

    it("E4c. essence_burst off SPELL RECALL: the recalled card is banished, not lost", function()
        card_unit("r", "player1", { -20, 1, -20 }, { extra_skills = { { name = "Spell Recall", level = 1 } } })
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 4 })
        card_unit("x1", "player2", { 0, 1, 1.4 })
        card_unit("x2", "player2", { 1.4, 1, 0 })
        State.players.player1.echo = 20
        State.players.player1.discard = { "Healing Light" }
        -- A second copy IN HAND: the recall's tail never touches the hand, so
        -- the settle must not either.
        State.players.player1.hand = { "Healing Light" }
        Engagement.update()
        activate("r")
        EffectRegistry.register_legacy("player1", "Ihreniv")
        APSkills.use_skill("r", "Spell Recall", { "Healing Light", "player1", { "a1" } }, function() end)
        assert.are.equal("essence_burst", pending_type())
        local moved = {}
        local real_move = Bridge.move_card_from_discard_to_banish
        Bridge.move_card_from_discard_to_banish = function(owner, name)
            table.insert(moved, owner .. ":" .. name)
        end
        reload()
        Bridge.move_card_from_discard_to_banish = real_move
        assert.are.same({ "player1:Healing Light" }, moved, "the physical card follows")
        assert.are.equal(0, count_in(State.players.player1.discard, "Healing Light"))
        assert.are.equal(
            1,
            count_in(State.players.player1.banish, "Healing Light"),
            "banished, as the recall's tail does"
        )
        assert.are.same({ "Healing Light" }, State.players.player1.hand, "the hand copy is untouched")
    end)

    it("E5. Cursed Resolve sees the settled discard (the tail's on_card_discarded is fired once)", function()
        board()
        local discards = {}
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        assert.are.equal("mystic_reverberation", pending_type())
        Events.on("on_card_discarded", function(p)
            table.insert(discards, p.card_name .. ":" .. tostring(p.source))
        end, { source_id = "s73f1_discards" })
        reload()
        assert.are.same({ "Healing Light:spell_played" }, discards)
    end)

    it(
        "E6. no double discard: a drain that completes normally closes its tail (nothing settles on a later reload)",
        function()
            board()
            hand("player1", "Healing Light", "Healing Light")
            cast("player1", "Healing Light", { "k" })
            State.resolve_decision("decline")
            assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"))
            assert.are.same({}, Spells._open_tails, "the tail closed")
            reload()
            assert.are.equal(1, count_in(State.players.player1.discard, "Healing Light"), "not discarded twice")
            assert.are.equal(1, count_in(State.players.player1.hand, "Healing Light"), "the second copy stays in hand")
        end
    )

    it("E6b. every emitter closes its tail when its drain completes (channel, reactive, proactive, recall)", function()
        local caster = card_unit("c", "player1", { -20, 1, -20 }, {
            extra_skills = { { name = "Spell Recall", level = 1 } },
        })
        card_unit("src", "player1", { 20, 1, -20 }, { health = 10 })
        card_unit("a1", "player1", { 0, 1, 0 }, { health = 4 })
        local e = card_unit("e", "player2", { 20, 1, 20 })
        State.players.player1.echo = 30
        activate(caster)
        -- channel
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "a1" })
        assert.are.same({}, Spells._open_tails, "channel")
        -- proactive swift
        hand("player1", "Somber Surrender")
        cast("player1", "Somber Surrender", { "src", "a1", 3 })
        assert.are.same({}, Spells._open_tails, "proactive")
        -- reactive swift
        hand("player1", "Diehard")
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                State._decision_auto_resolver = nil
                return { card_name = "Diehard", targets = { "a1" } }
            end
            return nil
        end
        SpellsSwift.check_timing_window("damage_about_to_be_dealt", {
            target_id = "a1",
            amount = 3,
            source = "attack",
            source_unit_id = e,
        }, function() end)
        assert.are.equal(1, count_in(State.players.player1.discard, "Diehard"), "fixture: the reaction resolved")
        assert.are.same({}, Spells._open_tails, "reactive")
        -- Spell Recall
        APSkills.use_skill(caster, "Spell Recall", { "Healing Light", "player1", { "a1" } }, function() end)
        assert.are.equal(1, count_in(State.players.player1.banish, "Healing Light"), "fixture: the recall resolved")
        assert.are.same({}, Spells._open_tails, "recall")
    end)

    it("E7. the record carries the open tail as plain data", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        local rec = Flow.capture()
        assert.are.same({
            {
                player_key = "player1",
                card_name = "Healing Light",
                from_hand = true,
                -- S138 (owner ruling): the card is held out of the hand.
                held = true,
                pile = "discard",
                pile_owner = "player1",
                source = "spell_played",
            },
        }, rec.module.open_spell_tails)
    end)
end)

-- =========================================================================
-- F. The pick's chat line
-- =========================================================================
describe("S73 F1 F: the chat line", function()
    it("F1. a pick prints '[Mystic Reverberation] <spell> repeated on <unit>.' once", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        local lines = chat_spy()
        State.resolve_decision({ card_name = "a1" })
        assert.are.equal(1, chat_count(lines, "[Mystic Reverberation] Healing Light repeated on Boneclaw Raider."))
    end)

    it("F2. a decline prints no such line", function()
        board()
        hand("player1", "Healing Light")
        cast("player1", "Healing Light", { "k" })
        local lines = chat_spy()
        State.resolve_decision("decline")
        assert.are.equal(0, chat_count(lines, "[Mystic Reverberation]"))
    end)
end)
