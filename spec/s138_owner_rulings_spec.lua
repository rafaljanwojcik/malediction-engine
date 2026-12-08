-- S138 -- two owner rulings (2026-11-16), spec-first, every unit a REAL CARD_DB
-- row.
--
--   H  A spell that is being resolved cannot be discarded (round 7 E3 / U-13):
--      the spell is not in its caster's hand while it resolves. Jinx ("When
--      this unit is defeated, each opponent discards a card.") fired inside
--      Ravenous Swarm's resolution listed that Ravenous Swarm. Mechanism: the
--      cast door takes ONE copy out of `hand` when its tail record opens (the
--      cast is paid), and the tail puts it on its pile; every hand read inside
--      the resolution (a discard prompt, its fallback, a hand count, the bot)
--      therefore cannot see it. The channel door, both swift doors, and a
--      Runefold cast (a card played from the discard through the hand) alike.
--   G  A GRANTED ranged attack by an engaged unit provokes retaliation (FAQ p11
--      "Can units make ranged attacks while engaged? A: Yes, provoking
--      retaliation.", round 7 U-15). Supersedes the older ruling that a granted
--      attack never provokes, for this case only: Actions.execute_granted_attack
--      (Battle Cry, Valorous Command, Dreadful Command, Arcane Mirroring) now
--      opens the engaged free hits through Actions.ranged_free_hits_then, the
--      mechanism the granted-AP attack has used since S76. A granted melee
--      attack and every granted move are unchanged.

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

local XBOW = "Citadel Crossbowman" -- basic, RNG 8, melee and ranged
local RAIDER = "Boneclaw Raider" -- elite, 12 HP, melee only
local COMMANDER = "Warfront Commander" -- elite, Battle Cry
local JINXER = "Masarin Deathsinger" -- Jinx
local SWARM = "Ravenous Swarm" -- channel 3: 4 to an enemy, 2 to an ally
local LIGHT = "Healing Light" -- channel 2, basic
local OUTBURST = "Brutal Outburst" -- a proactive swift
local WINDS = "Shifting Winds" -- a reactive swift (attack_declared)
local PRIEST = "Valcarist Priest" -- a unit card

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

local real_print
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_print = _G.printToAll
    _G.printToAll = function() end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Bot.set_level("player1", nil)
    Bot.set_level("player2", nil)
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name, health, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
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

local function pending_type()
    return State.pending_decision and State.pending_decision.type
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

local function copy(list)
    local out = {}
    for i, c in ipairs(list or {}) do
        out[i] = c
    end
    return out
end

---Replace the counter-spell window with a probe: it reads `pk`'s hand at the
---moment the window opens (the cast is paid, its resolution has begun) and
---answers `answer` synchronously. Returns the reads and a restore function.
local function probe_counter_window(pk, answer)
    local reads = {}
    local real = SpellsSwift.check_timing_window
    SpellsSwift.check_timing_window = function(window, ctx, on_done)
        if window == "spell_play" then
            table.insert(reads, copy(State.players[pk].hand))
            if on_done then
                on_done(answer)
            end
            return answer
        end
        return real(window, ctx, on_done)
    end
    return reads, function()
        SpellsSwift.check_timing_window = real
    end
end

-- =========================================================================
-- H. A spell being resolved is not in its caster's hand
-- =========================================================================

describe("S138 H -- a spell being resolved cannot be discarded (owner ruling, round 7 U-13)", function()
    local function swarm_board(hand)
        card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("ally", "player1", { -4, 1, 0 }, RAIDER)
        card_unit("jinx", "player2", { 8, 1, 0 }, JINXER, 2)
        activate("caster")
        local p1 = State.players.player1
        p1.hand = hand
        p1.discard = {}
        p1.echo = 10
        State.players.player2.hand = {}
    end

    it("H1. Jinx inside Ravenous Swarm: the prompt does not list the Swarm, and a pick naming it falls back", function()
        -- {Priest, Swarm}: the old fallback (the LAST card) and the stale pick
        -- both took the Swarm.
        swarm_board({ PRIEST, SWARM })
        local done = nil
        Spells.play_spell("player1", SWARM, { "jinx", "ally" }, function(r)
            done = r
        end)
        assert.are.equal("jinx_discard", pending_type(), "fixture: the 4 damage defeated the Jinx bearer")
        assert.are.equal("player1", State.pending_decision.player_key)
        local offered = State.pending_decision.context.hand
        assert.are.equal(0, count(offered, SWARM), "the resolving Swarm is not offered (round 7 E3)")
        assert.are.same({ PRIEST }, State.players.player1.hand, "a hand count during the resolution excludes it")
        assert.is_nil(done, "the cast is still resolving")

        State.resolve_decision({ card_name = SWARM })
        local p1 = State.players.player1
        assert.are.same({}, p1.hand)
        assert.are.equal(1, count(p1.discard, PRIEST), "the Jinx discard took the card actually held")
        assert.are.equal(1, count(p1.discard, SWARM), "the Swarm reached the discard once, by its own tail")
        assert.is_true(done and done.valid == true, "the cast finished")
    end)

    it("H2. the auto / bot answer (the fallback) cannot take the resolving spell either", function()
        swarm_board({ PRIEST, SWARM })
        Spells.play_spell("player1", SWARM, { "jinx", "ally" }, function() end)
        assert.are.equal("jinx_discard", pending_type())
        State.resolve_decision({ auto = true })
        local p1 = State.players.player1
        assert.are.equal(1, count(p1.discard, PRIEST))
        assert.are.equal(1, count(p1.discard, SWARM))
        assert.are.same({}, p1.hand)
    end)

    it("H3. a second copy in hand stays pickable; one copy resolves, one is still held after", function()
        swarm_board({ SWARM, SWARM })
        Spells.play_spell("player1", SWARM, { "jinx", "ally" }, function() end)
        assert.are.same({ SWARM }, State.players.player1.hand, "only the cast copy left the hand")
        State.resolve_decision({ auto = true })
        local p1 = State.players.player1
        assert.are.same({}, p1.hand, "the Jinx took the OTHER copy")
        assert.are.equal(2, count(p1.discard, SWARM))
    end)

    it("H4. a save mid-resolution settles the card onto the discard once and never takes a hand copy", function()
        swarm_board({ SWARM, PRIEST, SWARM })
        Spells.play_spell("player1", SWARM, { "jinx", "ally" }, function() end)
        assert.are.equal("jinx_discard", pending_type())
        local rec = Spells.open_cast_tails_record()
        assert.is_table(rec)
        -- A fresh VM: the module state is gone, State came back from the save.
        Spells._open_tails = {}
        Spells.settle_cast_tails(rec)
        local p1 = State.players.player1
        assert.are.equal(1, count(p1.discard, SWARM), "the cast copy settled onto the discard")
        assert.are.equal(1, count(p1.hand, SWARM), "the other copy is still in hand")
        assert.are.equal(1, count(p1.hand, PRIEST))
    end)

    it("H5. a channel's counter window (its resolution begun) reads the hand without it", function()
        card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
        activate("caster")
        local p1 = State.players.player1
        p1.hand = { LIGHT, PRIEST }
        p1.discard = {}
        p1.echo = 10
        local reads, restore = probe_counter_window("player1", nil)
        local ok, err = pcall(Spells.play_spell, "player1", LIGHT, { "caster" }, function() end)
        restore()
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, #reads)
        assert.are.same({ PRIEST }, reads[1])
        assert.are.same({ PRIEST }, p1.hand)
        assert.are.equal(1, count(p1.discard, LIGHT))
    end)

    it("H6. a countered channel still reaches the discard exactly once", function()
        card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
        activate("caster")
        local p1 = State.players.player1
        p1.hand = { LIGHT, LIGHT }
        p1.discard = {}
        p1.echo = 10
        local _, restore = probe_counter_window("player1", { cancelled = true })
        local res = nil
        local ok, err = pcall(Spells.play_spell, "player1", LIGHT, { "caster" }, function(r)
            res = r
        end)
        restore()
        assert.is_true(ok, tostring(err))
        assert.is_true(res and res.cancelled == true)
        assert.are.same({ LIGHT }, p1.hand)
        assert.are.same({ LIGHT }, p1.discard)
    end)

    it("H7. a PROACTIVE swift is out of the hand while it resolves", function()
        card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player2", { 6, 1, 0 }, RAIDER)
        activate("caster")
        local p1 = State.players.player1
        p1.hand = { OUTBURST, PRIEST }
        p1.discard = {}
        p1.echo = 10
        local reads, restore = probe_counter_window("player1", { cancelled = true })
        local ok, err = pcall(Spells.play_spell, "player1", OUTBURST, { "foe" }, function() end)
        restore()
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, #reads, "fixture: the swift opened its counter window")
        assert.are.same({ PRIEST }, reads[1])
        assert.are.same({ PRIEST }, p1.hand)
        assert.are.same({ OUTBURST }, p1.discard)
    end)

    it(
        "H8. a REACTIVE swift is out of the hand while it resolves (Shifting Winds at its Spell Immunity prompt)",
        function()
            card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
            card_unit("def", "player2", { 6, 1, 0 }, RAIDER)
            card_unit("redir", "player1", { 6, 1, 3 }, RAIDER, nil, { { name = "Spell Immunity", level = 1 } })
            activate("xb")
            local p2 = State.players.player2
            p2.hand = { WINDS, PRIEST, WINDS }
            p2.discard = {}
            p2.echo = 10
            local ctx = { target_id = "def", attacker_id = "xb", attack_type = "ranged" }
            SpellsSwift.check_timing_window("attack_declared", ctx, function() end)
            assert.are.equal("swift_reaction", pending_type())
            State.resolve_decision({ card_name = WINDS, targets = { "redir" } })
            assert.are.equal("spell_immunity", pending_type(), "fixture: the resolution suspended on the target")
            assert.are.equal(1, count(p2.hand, WINDS), "the cast copy is out; the other copy is still held")
            assert.are.equal(1, SpellsSwift.free_copies("player2", WINDS), "one copy is still castable, as before")
            State.resolve_decision({ ignore = true })
            assert.are.equal(1, count(p2.hand, WINDS))
            assert.are.equal(1, count(p2.discard, WINDS))
        end
    )

    it("H11. Demand Confession's reveal list skips nothing more once the cast copy is held", function()
        State.players.player1.hand = { "Demand Confession", PRIEST }
        Spells._open_tails = {
            {
                player_key = "player1",
                card_name = "Demand Confession",
                from_hand = true,
                held = true,
                pile = "discard",
                pile_owner = "player1",
            },
        }
        local opts = PackSpellsB.reveal_options("player1")
        Spells._open_tails = {}
        assert.are.same({ "Demand Confession", PRIEST }, opts, "the OTHER copy is a card actually held")
    end)

    describe("Runefold Acquisition (a spell played from the discard)", function()
        local function runefold_board()
            Legacies.register("player1", "Runefold Acquisition")
            card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
            activate("caster")
            local p1 = State.players.player1
            p1.hand = { PRIEST }
            p1.discard = { LIGHT }
            p1.banish = {}
            p1.echo = 10
            return p1
        end

        it("H9. it is in no hand while it resolves, and is banished after", function()
            local p1 = runefold_board()
            local reads, restore = probe_counter_window("player1", nil)
            local res = nil
            local ok, err = pcall(Legacies.play_runefold_spell, "player1", LIGHT, { "caster" }, function(r)
                res = r
            end)
            restore()
            assert.is_true(ok, tostring(err))
            assert.is_true(res and res.valid == true, tostring(res and res.reason))
            assert.are.same({ { PRIEST } }, reads)
            assert.are.same({ PRIEST }, p1.hand)
            assert.are.same({}, p1.discard)
            assert.are.same({ LIGHT }, p1.banish)
        end)

        it("H10. a cast that throws mid-resolution puts the card back in the discard and refunds", function()
            local p1 = runefold_board()
            local real = Spells._resolvers.heal
            Spells._resolvers.heal = function()
                error("boom")
            end
            local res = nil
            local ok, err = pcall(Legacies.play_runefold_spell, "player1", LIGHT, { "caster" }, function(r)
                res = r
            end)
            Spells._resolvers.heal = real
            assert.is_true(ok, tostring(err))
            assert.is_true(res and res.valid == false)
            assert.are.same({ PRIEST }, p1.hand)
            assert.are.same({ LIGHT }, p1.discard, "the stranded card is not lost")
            assert.are.equal(10, p1.echo, "the surcharge is refunded")
            assert.are.equal(0, #Spells._open_tails)
        end)
    end)
end)

-- =========================================================================
-- F. S138 fix round: a cast that throws never strands its held card
-- =========================================================================

describe("S138 F -- a held card stranded by a throw goes back to the hand (fix round)", function()
    local WARD = "Ward of Valcaris" -- swift, elite: Echo of Sarstan finds it
    local restore_window = nil

    ---The counter window throws: the cast is paid and its card held by then.
    local function throw_in_counter_window()
        local real = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window, ctx, on_done)
            if window == "spell_play" then
                error("boom (counter window)")
            end
            return real(window, ctx, on_done)
        end
        restore_window = function()
            SpellsSwift.check_timing_window = real
        end
    end
    after_each(function()
        if restore_window then
            restore_window()
            restore_window = nil
        end
    end)

    it(
        "F1. Echo of Sarstan: its free cast throws -- the tutored card is in hand, the flag back, one completion",
        function()
            card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("ward_ally", "player2", { 6, 1, 0 }, RAIDER)
            activate("caster")
            local p2 = State.players.player2
            p2.hand = {}
            p2.discard = {}
            p2.deck = { WARD }
            p2.echo = 10
            throw_in_counter_window()
            local done = 0
            local ok, err = pcall(
                SpellsSwift.resolve_swift_effect,
                Spells.DEFINITIONS["Echo of Sarstan"],
                "Echo of Sarstan",
                { WARD, "ward_ally" },
                "player2",
                nil,
                function()
                    done = done + 1
                end
            )
            restore_window()
            assert.is_true(ok, tostring(err))
            assert.are.equal(1, done, "Echo completes once")
            assert.are.same({ WARD }, p2.hand, "the found card is not lost")
            assert.are.equal(0, #Spells._open_tails, "no stranded tail")
            assert.are.equal(0, Spells.held_copies("player2", WARD))
            assert.is_nil(State.current_activation._free_next_spell, "the free grant is not left standing")
        end
    )

    it("F2. a REACTIVE swift that throws mid-resolution is back in hand, not counted as held", function()
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("def", "player2", { 6, 1, 0 }, RAIDER)
        activate("xb")
        local p2 = State.players.player2
        p2.hand = { WINDS, PRIEST, WINDS }
        p2.discard = {}
        p2.echo = 10
        local ctx = { target_id = "def", attacker_id = "xb", attack_type = "ranged" }
        SpellsSwift.check_timing_window("attack_declared", ctx, function() end)
        assert.are.equal("swift_reaction", pending_type())
        throw_in_counter_window()
        State.resolve_decision({ card_name = WINDS, targets = { "def" } })
        restore_window()
        assert.are.equal(2, count(p2.hand, WINDS), "the cast copy came back")
        assert.are.equal(0, count(p2.discard, WINDS))
        assert.are.equal(0, Spells.held_copies("player2", WINDS))
        assert.are.equal(0, #Spells._open_tails)
    end)

    it("F3. the bot's quiet-point cast that throws returns its held card", function()
        card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("bot_u", "player2", { 8, 1, 0 }, RAIDER)
        activate("caster")
        State.bot_players = { player2 = true }
        local p2 = State.players.player2
        p2.hand = { OUTBURST }
        p2.discard = {}
        p2.echo = 10
        local real_chooser = SpellsSwift.bot_proactive_chooser
        local real_prompt = Phases._prompt_spell_target
        SpellsSwift.bot_proactive_chooser = function()
            return OUTBURST
        end
        Phases._prompt_spell_target = function(_pk, _card, _def, opts)
            opts.on_targets({ "caster" })
        end
        throw_in_counter_window()
        local ok, err = pcall(SpellsSwift.offer_proactive_window, "player1", "caster", {
            on_pass = function() end,
            on_cast = function() end,
        })
        restore_window()
        SpellsSwift.bot_proactive_chooser = real_chooser
        Phases._prompt_spell_target = real_prompt
        assert.is_true(ok, tostring(err))
        assert.are.same({ OUTBURST }, p2.hand, "the stranded swift is back in hand")
        assert.are.equal(0, #Spells._open_tails)
    end)

    it("F4. a REPLAYED Rippling Potential whose nested cast throws: the card back in hand, the flags back", function()
        card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
        activate("caster")
        local p1 = State.players.player1
        p1.hand = {}
        p1.discard = {}
        p1.deck = { LIGHT, SWARM }
        p1.echo = 10
        local act = State.current_activation
        act.channel_played = true
        act.channels_played_from_hand = 1
        throw_in_counter_window()
        local res = nil
        local ok, err = pcall(Spells.replay_effect, {
            card_name = "Rippling Potential",
            player_key = "player1",
            targets = { LIGHT, SWARM, LIGHT, "caster" },
            done = function(r)
                res = r
            end,
        })
        restore_window()
        assert.is_true(ok, tostring(err))
        assert.is_true(res and res.replayed == false and res.reason == "error", "fixture: the replay threw")
        assert.are.equal(1, count(p1.hand, LIGHT), "the nested cast's card is not lost")
        assert.are.equal(1, count(p1.hand, SWARM))
        assert.are.equal(0, #Spells._open_tails)
        assert.is_nil(act._free_next_spell, "the nested door's free grant is put back")
        assert.is_true(act.channel_played == true, "and its channel flags")
        assert.are.equal(1, act.channels_played_from_hand)
    end)

    it("F5. a held card no catch returned goes back to the hand at the activation's end", function()
        card_unit("caster", "player1", { 0, 1, 0 }, RAIDER)
        activate("caster")
        local p1 = State.players.player1
        p1.hand = { LIGHT, PRIEST }
        p1.discard = {}
        p1.echo = 10
        throw_in_counter_window()
        -- A top-level cast: nothing between it and the throw catches it.
        local ok = pcall(Spells.play_spell, "player1", LIGHT, { "caster" }, function() end)
        restore_window()
        assert.is_false(ok, "fixture: the throw reached the caller")
        assert.are.same({ PRIEST }, p1.hand, "fixture: the card is held")
        assert.are.equal(0, SpellsSwift.free_copies("player1", LIGHT), "fixture: its frame still spends it")
        local ended = Actions.end_activation()
        assert.is_true(ended.valid, tostring(ended.reason))
        assert.are.equal(1, count(p1.hand, LIGHT), "back in hand")
        assert.are.equal(0, count(p1.discard, LIGHT))
        assert.are.equal(0, #Spells._open_tails, "the stale record is gone")
        assert.are.equal(1, SpellsSwift.free_copies("player1", LIGHT), "and it does not count twice")
    end)
end)

-- =========================================================================
-- G. A granted ranged attack by an engaged unit provokes
-- =========================================================================

describe("S138 G -- a granted RANGED attack by an engaged unit provokes (owner ruling, FAQ p11)", function()
    local free_hits, real_ret
    local function spy_retaliation(on_hit)
        free_hits = 0
        real_ret = Combat.resolve_retaliation
        Combat.resolve_retaliation = function(ret, attacker, cb, kind)
            if kind == "free_hit" then
                free_hits = free_hits + 1
            end
            if on_hit then
                on_hit(ret, attacker)
            end
            cb()
        end
    end
    after_each(function()
        if real_ret then
            Combat.resolve_retaliation = real_ret
            real_ret = nil
        end
    end)

    local function board(xb_pos)
        card_unit("cmd", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("xb", "player1", xb_pos or { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 1.6, 1, 0 }, RAIDER)
        activate("cmd")
    end

    local function grant(action)
        local entry = { unit_id = "xb", action = action }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    it("G1. Valorous Command's granted ranged shot provokes the engaged foe's free hit, then is made", function()
        board()
        assert.is_true(Engagement.is_engaged("xb"), "fixture: engaged")
        local entry = grant("attack")
        local continued = 0
        Phases._prompt_granted_attack(entry, function()
            continued = continued + 1
        end)
        spy_retaliation()
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ target_id = "foe", attack_type = "ranged" })
        assert.are.equal(1, free_hits, "one free hit before the roll")
        assert.is_true(entry.consumed == true)
        assert.are.equal(1, continued, "the drain resumed once")
        assert.is_true(State.units.foe.health < State.units.foe.max_health, "the shot was made")
    end)

    it("G2. Battle Cry's attack-or-move: the ranged answer provokes too", function()
        board()
        local entry = grant("attack_or_move")
        local continued = 0
        Phases._prompt_granted_choice(entry, function()
            continued = continued + 1
        end)
        spy_retaliation()
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ target_id = "foe", attack_type = "ranged" })
        assert.are.equal(1, free_hits)
        assert.are.equal(1, continued)
        assert.is_true(State.units.foe.health < State.units.foe.max_health)
    end)

    it("G3. a granted MELEE attack still provokes nothing", function()
        board()
        local entry = grant("attack")
        Phases._prompt_granted_attack(entry, function() end)
        spy_retaliation()
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ target_id = "foe", attack_type = "melee" })
        assert.are.equal(0, free_hits)
        assert.is_true(State.units.foe.health < State.units.foe.max_health)
    end)

    it("G4. an UNENGAGED granted shot provokes nothing", function()
        card_unit("cmd", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("xb", "player1", { 0, 1, 0 }, XBOW)
        card_unit("foe", "player2", { 6, 1, 0 }, RAIDER)
        activate("cmd")
        assert.is_false(Engagement.is_engaged("xb"))
        local entry = grant("attack")
        Phases._prompt_granted_attack(entry, function() end)
        spy_retaliation()
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ target_id = "foe", attack_type = "ranged" })
        assert.are.equal(0, free_hits)
        assert.is_true(State.units.foe.health < State.units.foe.max_health)
    end)

    it("G5. a free hit that kills the shooter ends the grant cleanly: no roll, one continuation", function()
        board()
        local entry = grant("attack")
        local rolls = 0
        local real_roll = Combat.roll_die
        Combat.roll_die = function(...)
            rolls = rolls + 1
            return real_roll(...)
        end
        spy_retaliation(function(_ret, attacker)
            State.units[attacker] = nil
        end)
        local res = nil
        local ok, err = pcall(Actions.execute_granted_attack, "xb", "foe", "ranged", function(r)
            res = r
        end)
        Combat.roll_die = real_roll
        assert.is_true(ok, tostring(err))
        assert.are.equal(1, free_hits)
        assert.are.equal(0, rolls, "the shot is never rolled")
        assert.is_true(res and res.valid == true and res.cancelled == true, "valid, cancelled: the grant is spent")
        assert.are.equal(State.units.foe.max_health, State.units.foe.health)
        assert.is_true(entry.consumed == true)
    end)

    it("G6. through the prompt, a lethal free hit ends the grant with ONE continuation and no freeze", function()
        board()
        local entry = grant("attack")
        local continued = 0
        Phases._prompt_granted_attack(entry, function()
            continued = continued + 1
        end)
        spy_retaliation(function(_ret, attacker)
            State.units[attacker] = nil
        end)
        State.resolve_decision({ target_id = "foe", attack_type = "ranged" })
        assert.are.equal(1, free_hits)
        assert.are.equal(1, continued)
        assert.is_true(entry.consumed == true)
        assert.are.equal(State.units.foe.max_health, State.units.foe.health)
    end)

    it("G10. a free hit that removes the TARGET cancels: no roll, the grant spent, one continuation", function()
        board()
        local entry = grant("attack")
        local continued = 0
        Phases._prompt_granted_attack(entry, function()
            continued = continued + 1
        end)
        local rolls = 0
        local real_roll = Combat.roll_die
        Combat.roll_die = function(...)
            rolls = rolls + 1
            return real_roll(...)
        end
        local results = {}
        local real_exec = Actions.execute_granted_attack
        Actions.execute_granted_attack = function(u, t, at, cb, o)
            return real_exec(u, t, at, function(r)
                table.insert(results, r)
                cb(r)
            end, o)
        end
        spy_retaliation(function()
            State.units.foe = nil
        end)
        State.resolve_decision({ target_id = "foe", attack_type = "ranged" })
        Actions.execute_granted_attack = real_exec
        Combat.roll_die = real_roll
        assert.are.equal(1, free_hits)
        assert.are.equal(0, rolls, "the shot is never rolled")
        assert.are.equal(1, #results)
        assert.is_true(results[1].valid == true and results[1].cancelled == true, "valid, cancelled")
        assert.are.equal("target no longer exists", results[1].reason)
        assert.is_true(entry.consumed == true)
        assert.are.equal(1, continued, "the drain resumed once")
    end)

    it("G11. the shot refused AFTER the free hits (pushed out of range) is spent and SAID", function()
        board()
        local entry = grant("attack")
        local continued = 0
        Phases._prompt_granted_attack(entry, function()
            continued = continued + 1
        end)
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        spy_retaliation(function()
            State.units.foe.position = { 60, 1, 0 }
        end)
        local raised = 0
        local real_raise = Phases._prompt_granted_attack
        Phases._prompt_granted_attack = function(...)
            raised = raised + 1
            return real_raise(...)
        end
        State.resolve_decision({ target_id = "foe", attack_type = "ranged" })
        Phases._prompt_granted_attack = real_raise
        assert.are.equal(1, free_hits)
        assert.are.equal(0, raised, "no re-prompt: the grant is spent")
        assert.is_true(entry.consumed == true)
        assert.are.equal(1, continued)
        assert.are.equal(State.units.foe.max_health, State.units.foe.health)
        local said = 0
        for _, l in ipairs(lines) do
            if l:find("Granted attack refused:", 1, true) and l:find("the granted attack is spent", 1, true) then
                said = said + 1
            end
        end
        assert.are.equal(1, said, "one chat line names the refusal")
    end)

    describe("the bot prices a granted shot from contact like its own (key contact_shot)", function()
        local function bot_answers(pk)
            local d = {
                type = "action_granted_attack_target",
                player_key = pk,
                context = { unit_id = "xb", targets = Phases._get_granted_attack_targets("xb") },
            }
            local out = {}
            for _, a in ipairs(Bot.SPECIFIC.action_granted_attack_target(d)) do
                local v = a.value
                if type(v) == "table" and v.target_id then
                    out[v.target_id .. ":" .. tostring(v.attack_type)] = true
                end
            end
            return out
        end

        it("G7. a shot whose free hit can kill the shooter is not answered at Normal / Hard; Easy keeps it", function()
            board()
            State.units.xb.health = 1
            local H = Bot._H
            H.reset()
            assert.is_false(H.contact_shot_ok("xb", "foe", 1), "fixture: the shot is not worth the free hit")
            local normal = bot_answers("player1")
            assert.is_nil(normal["foe:ranged"], "Normal drops the provoking shot")
            assert.is_true(normal["foe:melee"] == true, "the melee pair stays")
            Bot.set_level("player1", "hard")
            H.reset()
            assert.is_nil(bot_answers("player1")["foe:ranged"], "Hard drops it")
            Bot.set_level("player1", "easy")
            assert.is_true(bot_answers("player1")["foe:ranged"] == true, "Easy keeps walking in")
        end)

        it("G9. a granted shot is priced as ONE shot, not the AP-left count", function()
            board()
            local H = Bot._H
            H.reset()
            local real_count = H.plain_count
            local asked = 0
            H.plain_count = function(...)
                asked = asked + 1
                return real_count(...)
            end
            local ok, err = pcall(H.contact_shot_ok, "xb", "foe", 1)
            H.plain_count = real_count
            assert.is_true(ok, tostring(err))
            assert.are.equal(0, asked, "the shot count is given, not derived")
        end)

        it("G12. the bot's granted prompt prices the shot as ONE (shots = 1 reaches contact_shot_ok)", function()
            board()
            local H = Bot._H
            H.reset()
            local real_ok = H.contact_shot_ok
            local asked = {}
            H.contact_shot_ok = function(uid, tid, shots)
                table.insert(asked, { uid, tid, shots })
                return real_ok(uid, tid, shots)
            end
            local ok, err = pcall(bot_answers, "player1")
            H.contact_shot_ok = real_ok
            assert.is_true(ok, tostring(err))
            assert.are.equal(1, #asked, "fixture: the engaged ranged pair is priced")
            assert.are.same({ "xb", "foe", 1 }, asked[1])
        end)

        it("G8. an unengaged granted shot is answered as before", function()
            card_unit("cmd", "player1", { -6, 1, 0 }, COMMANDER)
            card_unit("xb", "player1", { 0, 1, 0 }, XBOW, 1)
            card_unit("foe", "player2", { 6, 1, 0 }, RAIDER)
            activate("cmd")
            Bot._H.reset()
            assert.is_true(bot_answers("player1")["foe:ranged"] == true)
        end)
    end)
end)
