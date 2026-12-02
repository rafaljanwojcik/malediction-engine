-- S28 Stage A, task A4 — Echo of Sarstan's async tail, and Arcane Mirroring.
--
-- THE FINDING (Echo, carry-over #8). `_swift_resolvers["echo_of_sarstan"]`
-- searched the deck, put a spell in hand and cast it with a THREE-argument
-- `Spells.play_spell` — no completion callback — then ran its own tail on the
-- very next statement:
--
--     Spells.play_spell(player_key, chosen, ...)
--     State.current_activation._free_next_spell = false
--
-- The nested cast can suspend (its own counter-spell window, its own Spell
-- Immunity walk, and anything either of those reaches), so that tail ran
-- UNDERNEATH the free cast: the free-cast flag was torn down while the free
-- cast was still resolving, and the swift's own dispatcher then discarded the
-- card and fired on_spell_resolved on top of a live prompt. Same defect class
-- and the same repair as Spell Plunder / Rippling Potential, which were fixed
-- on 2026-08-06 (effects/spells.lua).
--
-- THE OTHER HALF, and it is one fix not two. `_free_next_spell` was set to the
-- BLANKET `true`, which `Spells.get_echo_cost` reads as "free for everybody".
-- That was tolerable only while the nested cast could never open a live window
-- — a 3-arg `play_spell` short-circuits its counter window through
-- check_timing_window's §52 guard. Threading the tail through the callback
-- opens that window for real, and an unscoped flag then prices the OPPONENT's
-- counter-swift at 0 echo. So the scoping is not a nicety bolted onto the
-- completion fix; it is the half that stops the completion fix being a
-- regression. `Spells.get_echo_cost` documents the string form for exactly
-- this, and both channel-side delegating effects already use it.
--
-- ARCANE MIRRORING, never filed. `_swift_resolvers["arcane_mirroring"]` has
-- the same shape: everything after `Combat.roll_die` lives in a callback, the
-- resolver returned nothing, and the dispatcher therefore ran the caller's
-- tail while the die prompt was still on screen — the card reached the discard
-- before the mirrored attack existed. Its `on_refused` is the one place a
-- refusal can strand the new contract: once the resolver returns `true` it
-- OWNS `resolver_done`, so the branch that gives up on the die roll has to
-- call it too, exactly once (docs/architecture/engine_contracts.md).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("bridge")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("phases")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S28 A4 — Echo of Sarstan", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function activate_unit(unit_id)
        local unit = State.units[unit_id]
        State.activation_order = {
            last_player = (unit.owner == "player1") and "player2" or "player1",
            player1_done = false,
            player2_done = false,
        }
        Actions.begin_activation(unit_id)
    end

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---A player1 activation in progress (so `State.current_activation` exists
    ---and can carry the free-cast flag), plus a player2 ally for the free cast
    ---to target. `immune` gives that ally Spell Immunity, which is what makes
    ---the NESTED cast suspend: Spells._filter_immune_targets raises a
    ---`spell_immunity` prompt on the defender's seat and parks there.
    ---@param opts table|nil {immune = boolean}
    ---@return string ally unit id
    local function seed_echo_scenario(opts)
        opts = opts or {}
        local attacker = make_unit({
            unit_id = "echo_attacker",
            owner = "player1",
            position = { 0, 1, 0 },
            max_health = 10,
        })
        activate_unit(attacker)
        local ally = make_unit({
            unit_id = "echo_ally",
            owner = "player2",
            position = { 6, 1, 0 },
            max_health = 10,
            skills = opts.immune and { { name = "Spell Immunity", level = 1 } } or nil,
        })
        -- Ward of Valcaris: swift, ELITE, so the deck search matches it.
        table.insert(State.players.player2.deck, "Ward of Valcaris")
        State.players.player2.echo = 10
        State.players.player1.echo = 4
        return ally
    end

    ---Drive Echo through A1's shared dispatcher, which is the ONE place a
    ---swift's completion is defined. Counting the completion is the whole
    ---point: the tail under test IS `resolver_done`.
    local function play_echo(ally, counter)
        local echo_def = Spells.DEFINITIONS["Echo of Sarstan"]
        SpellsSwift.resolve_swift_effect(
            echo_def,
            "Echo of Sarstan",
            { "Ward of Valcaris", ally },
            "player2",
            nil,
            function()
                counter.n = counter.n + 1
            end
        )
    end

    -- =====================================================
    -- 1. The tail waits for the nested free cast
    -- =====================================================

    it("does not run its tail until the nested free cast completes", function()
        local ally = seed_echo_scenario({ immune = true })
        local tail = { n = 0 }

        play_echo(ally, tail)

        -- The nested Ward of Valcaris is parked on its target's Spell
        -- Immunity prompt: it has not resolved, been discarded or fired
        -- on_spell_resolved yet.
        assert.is_table(State.pending_decision, "the nested free cast must have suspended")
        assert.are.equal("spell_immunity", State.pending_decision.type)
        assert.are.equal("Ward of Valcaris", State.pending_decision.context.spell_name)

        assert.are.equal(0, tail.n, "Echo's tail ran UNDERNEATH its own free cast")
        assert.are.equal(
            "player2",
            State.current_activation._free_next_spell,
            "the free-cast flag must still be up while the free cast is still resolving"
        )

        State.resolve_decision({ ignore = false })

        assert.are.equal(1, tail.n, "the tail must run once the nested cast completes")
        assert.is_nil(State.current_activation._free_next_spell, "the flag must be torn down by the tail")
        assert.are.equal(1, count_in(State.players.player2.discard, "Ward of Valcaris"))
    end)

    it("runs the tail exactly once even if the nested completion fires twice", function()
        local ally = seed_echo_scenario()
        local tail = { n = 0 }

        -- Capture the completion Echo hands to play_spell. Reaching it twice
        -- is the shape every tail in this engine has to survive: these
        -- callbacks are reached from inside State.resolve_decision's pcall,
        -- where a throw downstream is swallowed and the raiser re-advances.
        local captured
        local original = Spells.play_spell
        Spells.play_spell = function(pk, cn, tg, cb)
            captured = cb
            return original(pk, cn, tg, cb)
        end
        finally(function()
            Spells.play_spell = original
        end)

        play_echo(ally, tail)

        assert.is_function(captured, "Echo must hand play_spell a completion, not cast three-arg")
        assert.are.equal(1, tail.n)

        captured({ valid = true })

        assert.are.equal(1, tail.n, "a second completion must not re-run the tail")
        assert.are.equal(1, count_in(State.players.player2.discard, "Ward of Valcaris"))
    end)

    -- =====================================================
    -- 2. The free-cast flag is scoped to the caster
    -- =====================================================

    it("scopes the free cast to its caster — the opponent's counter still costs echo", function()
        local ally = seed_echo_scenario()
        local tail = { n = 0 }

        -- player1 answers the nested cast's counter-spell window. Runefold
        -- Ward costs 4 and player1 holds exactly 4, so the card is OFFERED
        -- either way — only the DEDUCTION differs, which isolates the scoping
        -- from the availability scan.
        table.insert(State.players.player1.hand, "Runefold Ward")
        State.players.player1.echo = 4

        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                State._decision_auto_resolver = nil
                return { card_name = "Runefold Ward" }
            end
            return nil
        end

        play_echo(ally, tail)

        -- Asserted FIRST so a red run cannot be misread: the counter really
        -- was cast, and the only question is what it cost.
        assert.are.equal(1, count_in(State.players.player1.discard, "Runefold Ward"), "the counter was really played")
        assert.are.equal(
            0,
            State.players.player1.echo,
            "a blanket free-cast flag priced the OPPONENT's counter-swift at 0 echo"
        )
        assert.are.equal(10, State.players.player2.echo, "the caster's own free cast is still free")
        assert.are.equal(1, tail.n)
    end)

    it("restores the previous free-cast flag instead of clobbering it to false", function()
        local ally = seed_echo_scenario()
        local tail = { n = 0 }

        -- Something else already has a free cast in flight on this activation
        -- — a Spell Plunder or Rippling Potential replay, both of which use
        -- the same scoped string. Echo nests inside it and must hand it back.
        State.current_activation._free_next_spell = "player1"

        play_echo(ally, tail)

        assert.are.equal(1, tail.n)
        assert.are.equal(
            "player1",
            State.current_activation._free_next_spell,
            "Echo tore down an outer free cast's flag instead of restoring it"
        )
        assert.are.equal(10, State.players.player2.echo, "Echo's own nested cast was still free")
    end)

    -- =====================================================
    -- 3. The identity guard
    -- =====================================================

    it("is not released by a DIFFERENT spell resolving while its free cast is parked", function()
        local ally = seed_echo_scenario({ immune = true })
        local tail = { n = 0 }

        local p1_ally = make_unit({
            unit_id = "echo_p1_ally",
            owner = "player1",
            position = { 1, 1, 0 },
            max_health = 10,
        })
        table.insert(State.players.player1.hand, "Brutal Outburst")
        State.players.player1.echo = 10

        play_echo(ally, tail)
        assert.are.equal("spell_immunity", State.pending_decision.type)
        assert.are.equal(0, tail.n)

        -- (a) the broadcast channel. `on_spell_resolved` fires for every spell
        -- every player resolves; a tail wired to it — the obvious wrong
        -- alternative to play_spell's own callback — would be released here.
        Events.fire("on_spell_resolved", {
            player_key = "player1",
            card_name = "Shield of Andravos",
            card_type = "swift",
            targets = {},
        })
        Events.fire("on_card_discarded", {
            player_key = "player1",
            card_name = "Shield of Andravos",
            source = "spell_played",
        })
        assert.are.equal(0, tail.n, "a broadcast event must not satisfy Echo's wait")

        -- (b) a whole real cast by the other player, completing end to end
        -- while Echo's own free cast is still parked.
        --
        -- ⚠️ S32 STAGE D CHANGED WHICH CARD CAN STAND HERE, so say why. This used
        -- to be Shield of Andravos -- a REACTION-ONLY swift, which
        -- `can_play_spell` now refuses unless its own window is open AND the
        -- caster is that window's responder. Echo's window IS open (Echo is
        -- mid-resolution in it), but its responder is player2, and this cast is
        -- player1's: a window is one seat's chance to react, and matching the
        -- window name alone used to let the other seat cast from it. Brutal
        -- Outburst carries no `timing` at all, so it is a genuinely proactive
        -- cast by the other player -- which is all this half of the test wants.
        Spells.play_spell("player1", "Brutal Outburst", { p1_ally }, function() end)
        assert.are.equal(1, count_in(State.players.player1.discard, "Brutal Outburst"), "the other cast completed")
        assert.are.equal(0, tail.n, "another player's completed cast must not satisfy Echo's wait")
        assert.are.equal("spell_immunity", State.pending_decision.type, "Echo's own cast is still parked")

        State.resolve_decision({ ignore = false })
        assert.are.equal(1, tail.n)
    end)

    -- =====================================================
    -- 4. The synchronous paths still complete (no-regression)
    -- =====================================================

    it("still completes synchronously when the deck search finds nothing", function()
        local attacker = make_unit({ unit_id = "echo_attacker", owner = "player1", position = { 0, 1, 0 } })
        activate_unit(attacker)
        State.players.player2.echo = 10

        local tail = { n = 0 }
        SpellsSwift.resolve_swift_effect(
            Spells.DEFINITIONS["Echo of Sarstan"],
            "Echo of Sarstan",
            {},
            "player2",
            nil,
            function()
                tail.n = tail.n + 1
            end
        )

        assert.are.equal(1, tail.n, "an empty deck search must still complete the swift")
        assert.is_nil(State.pending_decision)
        assert.is_nil(State.current_activation._free_next_spell, "no free cast happened, so no flag may be left up")
    end)
end)

describe("S28 A4 — Arcane Mirroring", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Combat._die_override = nil
        Combat._die_override_persist = false
    end)

    local function make_unit(opts)
        opts = opts or {}
        local uid = State.add_test_unit(opts)
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---player1's `am_actor` just resolved a 1AP attack; player2's `am_ally`
    ---stands beside it and can melee it back. Deliberately non-lethal (pow 3
    ---into 10 HP) so the mirrored attack's own defeat machinery stays out of
    ---the measurement. S57 / CA-39: the actor is ACTIVATED (the mirror's grant
    ---lives in its activation) and the mirror asks the caster for a target
    ---first (R-S57-1 §2) -- `pick_actor` answers it with the actor, so the
    ---die prompt the attack depends on is the next thing on screen.
    local function seed_mirror()
        make_unit({
            unit_id = "am_actor",
            owner = "player1",
            max_health = 10,
            position = { 0, 1, 0 },
            stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 10 },
        })
        make_unit({
            unit_id = "am_ally",
            owner = "player2",
            max_health = 10,
            position = { 0.5, 1, 0 },
            stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
        })
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        Actions.begin_activation("am_actor")
        table.insert(State.players.player2.hand, "Arcane Mirroring")
        State.players.player2.echo = 10
    end

    local function mirror_context()
        return {
            actor_id = "am_actor",
            action_type = "attack",
            attack_type = "melee",
            target_id = "am_ally",
            result = {},
            ap_cost = 1,
        }
    end

    local function pick_actor()
        assert.is_table(State.pending_decision, "the mirror must ask the caster for a target")
        assert.are.equal("action_granted_attack_target", State.pending_decision.type)
        State.resolve_decision({ target_id = "am_actor", attack_type = "melee" })
    end

    ---Fire the action_resolved window the way Actions.perform_attack does and
    ---elect Arcane Mirroring. The auto-resolver retires itself the moment it
    ---has answered, so the target prompt and then the die_roll prompt raised
    ---INSIDE the mirrored attack land in State.pending_decision for real.
    local function trigger_mirror()
        State._decision_auto_resolver = function(decision)
            if decision.type == "swift_reaction" then
                State._decision_auto_resolver = nil
                return { card_name = "Arcane Mirroring", targets = { "am_ally" } }
            end
            return nil
        end
        SpellsSwift.check_timing_window("action_resolved", mirror_context())
        pick_actor()
    end

    -- =====================================================
    -- 5. The tail waits for the mirrored attack
    -- =====================================================

    it("does not discard the card until the mirrored attack's die roll resolves", function()
        seed_mirror()

        trigger_mirror()

        assert.is_table(State.pending_decision, "the mirrored attack must be waiting on its die roll")
        assert.are.equal("die_roll", State.pending_decision.type)
        -- S138 (owner ruling): out of the hand while it resolves, so "not yet
        -- discarded" reads off the discard pile (it read off the hand).
        assert.are.equal(0, count_in(State.players.player2.hand, "Arcane Mirroring"))
        assert.are.equal(
            0,
            count_in(State.players.player2.discard, "Arcane Mirroring"),
            "the swift was discarded before the attack it pays for had happened"
        )
        assert.are.equal(0, count_in(State.players.player2.discard, "Arcane Mirroring"))
        assert.are.equal(10, State.units["am_actor"].health, "no roll yet, so no mirrored damage yet")

        State.resolve_decision(18)

        assert.are.equal(0, count_in(State.players.player2.hand, "Arcane Mirroring"))
        assert.are.equal(1, count_in(State.players.player2.discard, "Arcane Mirroring"))
        -- die 18 + acc 5 = 23 >= def 3 -> hit, pow_hit 3
        assert.are.equal(7, State.units["am_actor"].health)
    end)

    it("claims resolver_done and completes exactly once on the happy path", function()
        seed_mirror()
        local tail = { n = 0 }

        local returned = SpellsSwift._swift_resolvers["arcane_mirroring"](
            Spells.DEFINITIONS["Arcane Mirroring"],
            { "am_ally" },
            "player2",
            mirror_context(),
            function()
                tail.n = tail.n + 1
            end
        )

        assert.is_true(returned, "a resolver that parks on a prompt must claim ownership of resolver_done")
        pick_actor()
        assert.are.equal("die_roll", State.pending_decision.type)
        assert.are.equal(0, tail.n, "the tail ran while the die prompt was still on screen")

        State.resolve_decision(18)

        assert.are.equal(1, tail.n)
        assert.are.equal(7, State.units["am_actor"].health)
    end)

    -- =====================================================
    -- 6. The refusal path completes EXACTLY once
    -- =====================================================

    it("completes exactly once when the die prompt cannot be rendered", function()
        seed_mirror()
        local tail = { n = 0 }

        local captured = {}
        State._on_pending_decision = function(d)
            if d.type == "die_roll" then
                captured.decision = d
                error("simulated HUD render failure")
            end
        end

        local msgs = {}
        local saved_print = _G.printToAll
        _G.printToAll = function(m)
            table.insert(msgs, m)
        end

        SpellsSwift.resolve_swift_effect(
            Spells.DEFINITIONS["Arcane Mirroring"],
            "Arcane Mirroring",
            { "am_ally" },
            "player2",
            mirror_context(),
            function()
                tail.n = tail.n + 1
            end
        )
        pick_actor()

        _G.printToAll = saved_print

        assert.is_not_nil(captured.decision, "the die prompt must have been attempted")
        assert.is_function(captured.decision.on_refused)

        local beacons = 0
        for _, m in ipairs(msgs) do
            if type(m) == "string" and m:find("(arcane_mirroring): die roll could not be prompted", 1, true) then
                beacons = beacons + 1
            end
        end
        assert.are.equal(1, beacons, "the player paid for the swift; a silently lost mirror looks like a miss")

        assert.are.equal(
            1,
            tail.n,
            "a refused prompt must not strand the caller (0) and must not double-complete it (2)"
        )
        assert.is_nil(State.pending_decision, "the unrenderable prompt must not stay slotted")
        assert.are.equal(0, #State._decision_queue, "nothing may be stranded in the queue")
        assert.are.equal(10, State.units["am_actor"].health, "no roll happened, so no mirrored damage")
    end)

    it("completes exactly once, through the DISPATCHER, when the mirror is rejected", function()
        seed_mirror()
        local tail = { n = 0 }

        -- S57 / CA-39: a move IS mirrored now; the rejection that keeps this
        -- pin honest is an ally the caster does not own.
        State.units["am_ally"].owner = "player1"

        SpellsSwift.resolve_swift_effect(
            Spells.DEFINITIONS["Arcane Mirroring"],
            "Arcane Mirroring",
            { "am_ally" },
            "player2",
            mirror_context(),
            function()
                tail.n = tail.n + 1
            end
        )

        assert.are.equal(1, tail.n, "the early-return paths must stay SYNCHRONOUS (return nothing)")
        assert.is_nil(State.pending_decision)
        assert.are.equal(10, State.units["am_actor"].health)
    end)
end)
