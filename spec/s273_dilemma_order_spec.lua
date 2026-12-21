-- S273: Dilemma of Fate -- the cost is paid BEFORE the opponent chooses.
--
-- Rules 7.3 (docs/reference/game_rules.md): "1. Declare spell and spend echo.
-- 2. Declare targets for the first sentence." Dilemma of Fate's first sentence
-- is "An opponent chooses an effect for you to resolve". The engine asked the
-- opponent first (the walk's mode slot, `answered_by = "opponent"`), then the
-- caster's target, and only then paid -- so the caster saw the choice and could
-- still cancel for free (the target prompt's Cancel, or a Soul Sacrifice
-- decline with too little echo). Measured in the Griza run 4 records (b4p s17:
-- "heal" seen, Soul Sacrifice declined, the card kept).
--
-- The fix: a slot that asks the OTHER seat, or reveals a hidden pile
-- (Phases.slot_commits_cast), is not prompted during the pre-payment walk. The
-- walk hands the door the answers so far; the door pays as it always has; the
-- cast's paid stage (Spells' _cast_after_payment, Spell Recall's resolver)
-- resumes the walk from that slot, COMMITTED -- every later prompt is compelled,
-- and an abort resolves the cast with what it has instead of refunding it.
--
-- Every path that reaches the opponent's prompt is driven through its real door.

require("config")
require("cards")
require("state")
require("events")
require("game_log")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("effects.legacies")
require("effects.active_relics")
require("phases")
require("terrain")
require("endgame")
require("bridge")
require("ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local DILEMMA = "Dilemma of Fate"

describe("S273 Dilemma of Fate: payment before the opponent's choice", function()
    local said
    ---Every decision RAISED, with what the caster had at that moment.
    local raises

    local function has_in(list, name)
        for _, c in ipairs(list or {}) do
            if c == name then
                return true
            end
        end
        return false
    end

    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = "guid_" .. uid,
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = opts.max_health or 20 },
            skills = opts.skills or {},
        }
        if opts.skills then
            EffectRegistry.register_unit_skills(uid)
        end
        return uid
    end

    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    local function assert_pending(dtype, pk, msg)
        assert.is_not_nil(State.pending_decision, msg)
        assert.are.equal(dtype, State.pending_decision.type, msg)
        if pk then
            assert.are.equal(pk, State.pending_decision.player_key, msg)
        end
    end

    ---The first raise of `dtype`, or nil.
    local function first_raise(dtype)
        for _, r in ipairs(raises) do
            if r.type == dtype then
                return r
            end
        end
        return nil
    end

    local function count(dtype)
        local n = 0
        for _, r in ipairs(raises) do
            if r.type == dtype then
                n = n + 1
            end
        end
        return n
    end

    before_each(function()
        State.init()
        Events.reset()
        GameLog.reset()
        GameLog.register()
        EffectRegistry.reset()
        Terrain.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        Phases._deferred_walks = {}

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 10
        State.players.player2.echo = 10

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        raises = {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        Bridge.move_card_to_hand = function()
            return true
        end
        Bridge.move_card_to_discard = function()
            return true
        end
        Bridge.move_card_from_discard_to_banish = function()
            return true
        end
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        State._on_pending_decision = function(d)
            local p1 = State.players.player1
            table.insert(raises, {
                type = d.type,
                player_key = d.player_key,
                echo = p1.echo,
                in_hand = has_in(p1.hand, DILEMMA),
                in_discard = has_in(p1.discard, DILEMMA),
                caster_hp = State.units.u1 and State.units.u1.health,
                mandatory = d.context and d.context.mandatory,
            })
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Phases._deferred_walks = {}
    end)

    ---Caster u1 (player1), a hurt ally a1, two enemies.
    local function seed(opts)
        opts = opts or {}
        make_unit("u1", "player1", { health = opts.caster_hp or 14, max_health = 14, skills = opts.skills })
        make_unit("a1", "player1", { health = 5, max_health = 20, position = { 10, 1, 0 } })
        make_unit("e1", "player2", { position = { 20, 1, 0 } })
        make_unit("e2", "player2", { position = { 30, 1, 0 } })
        Engagement.update()
        Actions.begin_activation("u1")
    end

    -- ============================================================
    -- 1. The hand cast (Phases._action_spell -- the menu and a card drop)
    -- ============================================================

    describe("hand cast", function()
        it("spends the echo and takes the card before the opponent is asked", function()
            seed()
            State.players.player1.hand = { DILEMMA }

            Phases._action_spell("player1", DILEMMA)

            local mode = first_raise("action_select_spell_slot_mode")
            assert.is_not_nil(mode, "the opponent's mode prompt must be raised")
            assert.are.equal("player2", mode.player_key, "the OPPONENT still chooses")
            assert.are.equal(7, mode.echo, "the 3 echo is spent BEFORE the opponent chooses")
            assert.is_false(mode.in_hand, "and the card has left the hand: the cast is committed")
            assert.are.equal(1, #raises, "nothing is asked of the caster before the opponent's choice")
        end)

        it("after the choice the caster's target cannot be cancelled; the spell resolves", function()
            seed()
            State.players.player1.hand = { DILEMMA }

            Phases._action_spell("player1", DILEMMA)
            answer({ card_name = "heal" })

            assert_pending("action_select_spell_target", "player1", "the caster picks the ally")
            assert.is_true(State.pending_decision.context.mandatory == true, "no Cancel is painted after the choice")
            answer("cancel")
            assert_pending("action_select_spell_target", "player1", "a cancel answer is asked again, not honoured")
            assert.are.equal(2, count("action_select_spell_target"))
            answer({ target_id = "a1" })

            assert.are.equal(13, State.units.a1.health, "the heal lands: 5 + 8")
            assert.are.equal(7, State.players.player1.echo)
            assert.is_true(has_in(State.players.player1.discard, DILEMMA), "and the card is discarded")
            assert.is_false(has_in(State.players.player1.hand, DILEMMA))
        end)

        it("the damage mode reaches the resolver with both enemies", function()
            seed()
            State.players.player1.hand = { DILEMMA }

            Phases._action_spell("player1", DILEMMA)
            answer({ card_name = "damage" })
            assert_pending("action_select_spell_target", "player1")
            assert.are.equal(2, State.pending_decision.context.max_targets)
            answer({ targets = { "e1", "e2" } })

            assert.are.equal(16, State.units.e1.health)
            assert.are.equal(16, State.units.e2.health)
            assert.are.equal(7, State.players.player1.echo)
        end)

        it("a cast that cannot be paid asks the opponent nothing", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            State.players.player1.echo = 2

            Phases._action_spell("player1", DILEMMA)

            assert.are.equal(0, count("action_select_spell_slot_mode"), "the opponent is not addressed")
            assert.is_true(has_in(State.players.player1.hand, DILEMMA), "the card stays in hand")
            assert.are.equal(2, State.players.player1.echo)
        end)
    end)

    -- ============================================================
    -- 2. Soul Sacrifice (Griza): the payment prompt comes first
    -- ============================================================

    describe("Soul Sacrifice", function()
        it("is asked before the opponent; a decline that cannot pay refuses the cast unseen", function()
            seed({ skills = { "Soul Sacrifice" } })
            State.players.player1.hand = { DILEMMA }
            State.players.player1.echo = 1

            Phases._action_spell("player1", DILEMMA)

            assert_pending("soul_sacrifice", "player1", "the payment is the first question")
            assert.are.equal(0, count("action_select_spell_slot_mode"), "no mode prompt before the payment")
            answer({ sacrifice = false })

            assert.are.equal(0, count("action_select_spell_slot_mode"), "a refused cast never reaches the opponent")
            assert.is_true(has_in(State.players.player1.hand, DILEMMA), "the card stays in hand")
            assert.are.equal(1, State.players.player1.echo)
            assert.are.equal(14, State.units.u1.health)
        end)

        it("paid with health, the opponent is asked next and the spell resolves", function()
            seed({ skills = { "Soul Sacrifice" } })
            State.players.player1.hand = { DILEMMA }
            State.players.player1.echo = 1

            Phases._action_spell("player1", DILEMMA)
            answer({ sacrifice = true })

            local mode = first_raise("action_select_spell_slot_mode")
            assert.is_not_nil(mode)
            assert.are.equal("player2", mode.player_key)
            assert.are.equal(11, mode.caster_hp, "the 3 health is paid before the choice")
            answer({ card_name = "damage" })
            answer({ targets = { "e1" } })

            assert.are.equal(16, State.units.e1.health)
            assert.are.equal(1, State.players.player1.echo)
            assert.is_true(has_in(State.players.player1.discard, DILEMMA))
        end)
    end)

    -- ============================================================
    -- 3. Runefold Acquisition (recast from the discard)
    -- ============================================================

    it("Runefold: the price is paid before the opponent's choice", function()
        Legacies.register("player1", "Runefold Acquisition")
        seed()
        State.players.player1.discard = { DILEMMA }
        State.players.player1.echo = 10

        Phases._prompt_runefold_pick("u1")
        answer({ card_name = DILEMMA })

        local mode = first_raise("action_select_spell_slot_mode")
        assert.is_not_nil(mode, "the opponent is asked")
        assert.are.equal("player2", mode.player_key)
        assert.are.equal(6, mode.echo, "Runefold's cost + 1 (4) is spent first")
        answer({ card_name = "heal" })
        assert_pending("action_select_spell_target", "player1")
        assert.is_true(State.pending_decision.context.mandatory == true)
        answer({ target_id = "a1" })

        assert.are.equal(13, State.units.a1.health)
        assert.is_true(has_in(State.players.player1.banish, DILEMMA), "Runefold banishes it after resolving")
    end)

    -- ============================================================
    -- 4. Spell Recall (recast from any discard, 2 AP)
    -- ============================================================

    it("Spell Recall: the AP is spent and the card has left the discard before the choice", function()
        seed({ skills = { "Spell Recall" } })
        State.players.player1.discard = { DILEMMA }
        local ap_before = State.current_activation.ap

        Phases._prompt_recall_spell_target("u1", "Spell Recall", DILEMMA, "player1")

        local mode = first_raise("action_select_spell_slot_mode")
        assert.is_not_nil(mode, "the opponent is asked")
        assert.are.equal("player2", mode.player_key)
        assert.is_false(mode.in_discard, "the recall has taken the card: the cast is committed")
        assert.are.equal(2, ap_before, "fixture: a fresh activation holds 2 AP")
        assert.are.equal(0, State.current_activation.ap, "the 2 AP are spent before the choice")
        answer({ card_name = "heal" })
        assert_pending("action_select_spell_target", "player1")
        assert.is_true(State.pending_decision.context.mandatory == true)
        answer({ target_id = "a1" })

        assert.are.equal(13, State.units.a1.health)
        assert.is_true(has_in(State.players.player1.banish, DILEMMA), "a recalled spell is banished")
    end)

    -- ============================================================
    -- 5. Echo of Sarstan (search, reveal, play free)
    -- ============================================================

    it("Echo of Sarstan: the tutored free cast is committed before the opponent's choice", function()
        seed()
        State.players.player1.deck = { DILEMMA }
        local tail = 0

        SpellsSwift.resolve_swift_effect(
            Spells.DEFINITIONS["Echo of Sarstan"],
            "Echo of Sarstan",
            { DILEMMA },
            "player1",
            nil,
            function()
                tail = tail + 1
            end
        )

        local mode = first_raise("action_select_spell_slot_mode")
        assert.is_not_nil(mode, "the opponent is asked")
        assert.are.equal("player2", mode.player_key)
        assert.is_false(mode.in_hand, "the free cast holds the card: it is played")
        answer({ card_name = "heal" })
        assert_pending("action_select_spell_target", "player1")
        assert.is_true(State.pending_decision.context.mandatory == true, "no free back-out after the choice")
        answer({ target_id = "a1" })

        assert.are.equal(13, State.units.a1.health)
        assert.are.equal(10, State.players.player1.echo, "free")
        assert.are.equal(1, tail, "Echo's own tail completes once")
    end)

    -- ============================================================
    -- 6. Spell Plunder (another seat's copy, played free)
    -- ============================================================

    it("Spell Plunder: the plundered Dilemma is committed before the opponent's choice", function()
        seed()
        State.players.player1.hand = { "Spell Plunder" }
        State.players.player2.discard = { DILEMMA }

        Phases._action_spell("player1", "Spell Plunder")
        assert_pending("action_select_spell_slot_card_name", "player1")
        answer({ card_name = DILEMMA })

        local mode = first_raise("action_select_spell_slot_mode")
        assert.is_not_nil(mode, "the opponent is asked")
        assert.are.equal("player2", mode.player_key)
        assert.are.equal(7, mode.echo, "Spell Plunder's 3 is spent; the plundered spell is free")
        answer({ card_name = "damage" })
        assert_pending("action_select_spell_target", "player1")
        assert.is_true(State.pending_decision.context.mandatory == true)
        answer({ targets = { "e1", "e2" } })

        assert.are.equal(16, State.units.e1.health)
        assert.are.equal(16, State.units.e2.health)
    end)

    -- ============================================================
    -- 7. A fully scripted cast is unchanged (the bot / Mystic Reverberation shape)
    -- ============================================================

    it("a scripted cast with every answer prompts nobody", function()
        seed()
        State.players.player1.hand = { DILEMMA }

        Phases._action_spell("player1", DILEMMA, { "heal", "a1" })

        assert.are.equal(0, #raises - count("action_choose_action"), "no slot prompt for a composed answer")
        assert.are.equal(13, State.units.a1.health)
        assert.are.equal(7, State.players.player1.echo)
    end)

    -- ============================================================
    -- 8. Mind Harvest: the same order problem (a hidden hand revealed before payment)
    -- ============================================================

    it("Mind Harvest: the opponent's hand is shown only after the cost is paid", function()
        seed()
        State.players.player1.hand = { "Mind Harvest" }
        State.players.player2.hand = { "Citadel Crossbowman" }

        Phases._action_spell("player1", "Mind Harvest")

        local reveal = first_raise("action_select_spell_slot_card_name")
        assert.is_not_nil(reveal, "the caster looks at the opponent's hand")
        assert.are.equal("player1", reveal.player_key)
        assert.are.equal(8, reveal.echo, "Mind Harvest's 2 echo is spent before the look")
    end)

    it("the committed walk asks nothing of a seat when the commit slot is pre-answered (fixed)", function()
        -- Mystic Reverberation's rewalk shape: every slot fixed, no prompt, no deferral.
        seed()
        local got = nil
        Phases._walk_target_slots("player1", DILEMMA, Spells.DEFINITIONS[DILEMMA], {
            fixed = { [1] = "heal", [2] = "a1" },
            on_targets = function(t)
                got = t
            end,
        })
        assert.are.same({ "heal", "a1" }, got)
        assert.are.equal(0, #raises)
        assert.is_false(Phases.has_deferred_walk(got))
    end)

    -- ============================================================
    -- S273 fix round
    -- ============================================================

    local function said_has(needle)
        for _, m in ipairs(said) do
            if tostring(m):find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    local function log_has(needle)
        for _, line in ipairs(GameLog.lines()) do
            if line:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    local function nrec()
        local n = 0
        for _ in pairs(Phases._deferred_walks) do
            n = n + 1
        end
        return n
    end

    ---Every on_spell_played fire: { card_name, targets = a COPY taken at fire time, ref = the table }.
    local function spy_played()
        local fires = {}
        Events.on("on_spell_played", function(p)
            local copy = {}
            for i, v in ipairs(p.targets or {}) do
                copy[i] = v
            end
            table.insert(fires, { card_name = p.card_name, targets = copy, ref = p.targets })
        end, { source_id = "s273_spy_played" })
        return fires
    end

    -- ------------------------------------------------------------
    -- F1: the opponent's compelled choice, never obtained after the payment
    -- ------------------------------------------------------------

    describe("F1 an unanswered opponent's choice takes the first option (developer's ruling)", function()
        it("X1: declines until the give-up -- the paid cast resolves 'heal', said in chat and the log", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            Phases._action_spell("player1", DILEMMA)
            local n = 0
            while State.pending_decision and State.pending_decision.type == "action_select_spell_slot_mode" do
                assert.is_true(n < 10, "the give-up must come")
                answer("cancel")
                n = n + 1
            end
            assert.are.equal(4, n, "three re-prompts, the fourth decline gives up")
            assert.is_true(said_has("still declined after 3 re-prompts"))
            assert.is_true(said_has("did not choose for Dilemma of Fate, so the first option was taken by default"))
            assert.is_true(
                log_has("did not choose for Dilemma of Fate, so the first option was taken by default"),
                "the game log says it in plain words"
            )
            assert_pending("action_select_spell_target", "player1", "the caster's own target is next")
            assert.is_true(State.pending_decision.context.mandatory == true)
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health, "the default (heal) resolved")
            assert.are.equal(20, State.units.e1.health)
            assert.are.equal(7, State.players.player1.echo)
            assert.is_true(has_in(State.players.player1.discard, DILEMMA))
        end)

        it("a junk answer, repeated, is taken by default too", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            Phases._action_spell("player1", DILEMMA)
            for _ = 1, 4 do
                answer({ card_name = "nonsense" })
            end
            assert_pending("action_select_spell_target", "player1")
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health)
        end)

        it("a prompt that cannot render at the opponent's seat is taken by default", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            local real = State._on_pending_decision
            State._on_pending_decision = function(d)
                real(d)
                if d.type == "action_select_spell_slot_mode" then
                    error("simulated render fault")
                end
            end
            Phases._action_spell("player1", DILEMMA)
            State._on_pending_decision = real
            assert.are.equal(1, count("action_select_spell_slot_mode"), "attempted once, not re-raised")
            assert.is_true(said_has("so the first option was taken by default"))
            assert_pending("action_select_spell_target", "player1")
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health)
        end)

        it("the caster's OWN list slot after the payment is not defaulted: its give-up ends the cast", function()
            local name = "S273 Caster Mode Probe"
            CARD_DB[name] = { name = name, card_type = "channel", rank = "basic", echo_cost = 2 }
            Spells.DEFINITIONS[name] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "dilemma_of_fate",
                target_slots = {
                    {
                        kind = "mode",
                        answered_by = "opponent",
                        mandatory = true,
                        options = { { value = "heal", label = "Heal" }, { value = "damage", label = "Damage" } },
                    },
                    {
                        kind = "mode",
                        prompt = "the caster's own pick",
                        options = { { value = "x", label = "X" }, { value = "y", label = "Y" } },
                    },
                },
            }
            seed()
            State.players.player1.hand = { name }
            Phases._action_spell("player1", name)
            answer({ card_name = "heal" })
            assert_pending("action_select_spell_slot_mode", "player1", "the caster's own slot, compelled after payment")
            for _ = 1, 4 do
                answer("cancel")
            end
            assert.is_false(said_has("taken by default"), "the caster is never answered for")
            assert.is_false(
                State.pending_decision ~= nil and State.pending_decision.type == "action_select_spell_slot_mode",
                "the give-up ends the walk"
            )
            assert.are.equal(8, State.players.player1.echo, "paid, not refunded")
            assert.is_false(has_in(State.players.player1.hand, name))
        end)

        it("before any payment nothing changes: a walk asked unpaid (no_defer) still unwinds", function()
            seed()
            local cancelled, got = 0, nil
            Phases._walk_target_slots("player1", DILEMMA, Spells.DEFINITIONS[DILEMMA], {
                no_defer = true,
                on_targets = function(t)
                    got = t
                end,
                on_cancel = function()
                    cancelled = cancelled + 1
                end,
            })
            for _ = 1, 4 do
                answer("cancel")
            end
            assert.are.equal(1, cancelled, "the unpaid walk aborts as before")
            assert.is_nil(got)
            assert.is_false(said_has("taken by default"))
        end)
    end)

    -- ------------------------------------------------------------
    -- F3: on_spell_played names the targets once they are known
    -- ------------------------------------------------------------

    describe("F3 on_spell_played (S276: at payment, before the counter window and the opponent's choice)", function()
        -- S276 (owner ruling 2026-12-21): the counter window opens right after the payment, before the opponent's
        -- choice, so `on_spell_played` -- "the spell is played and paid", before Spellbreaker and the counter window
        -- (docs/decisions.md) -- fires at payment for a held cast too, with the answers given so far (none).
        it("fires ONCE, at payment: before the counter window and the opponent's choice", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            local fires = spy_played()
            local hp_at_fire, counter_after = nil, nil
            Events.on("on_spell_played", function()
                hp_at_fire = State.units.a1.health
            end, { source_id = "s273_spy_hp" })
            local real_ctw = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(w, ctx, done)
                if w == "spell_play" then
                    counter_after = #fires
                end
                return real_ctw(w, ctx, done)
            end
            Phases._action_spell("player1", DILEMMA)
            assert.are.equal(1, #fires, "fired at payment, while the opponent is choosing")
            assert.are.same({}, fires[1].targets, "with no answer yet")
            assert.are.equal(1, counter_after, "the counter window has opened already, after the fire")
            answer({ card_name = "heal" })
            answer({ target_id = "a1" })
            SpellsSwift.check_timing_window = real_ctw
            assert.are.equal(1, #fires, "once")
            assert.are.equal(5, hp_at_fire, "before the spell resolves")
            assert.are.equal(13, State.units.a1.health)
            assert.is_true(log_has("casts Dilemma of Fate"), table.concat(GameLog.lines(), " | "))
        end)

        it("the damage mode names both enemies in the log (S276 fix round: on_spell_targets_declared)", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            Phases._action_spell("player1", DILEMMA)
            answer({ card_name = "damage" })
            answer({ targets = { "e1", "e2" } })
            assert.is_true(log_has("casts Dilemma of Fate"), table.concat(GameLog.lines(), " | "))
            assert.is_true(
                log_has("Red's Dilemma of Fate (damage) targets e1, e2"),
                table.concat(GameLog.lines(), " | ")
            )
        end)

        it("Spell Recall: fires once, at the recall's payment", function()
            seed({ skills = { "Spell Recall" } })
            State.players.player1.discard = { DILEMMA }
            local fires = spy_played()
            Phases._prompt_recall_spell_target("u1", "Spell Recall", DILEMMA, "player1")
            assert.are.equal(1, #fires)
            answer({ card_name = "heal" })
            answer({ target_id = "a1" })
            assert.are.equal(1, #fires)
            assert.are.equal(13, State.units.a1.health)
        end)

        it("a cast with no held walk still fires at payment, as before (a composed Dilemma)", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            local fires = spy_played()
            local seen_at_counter = nil
            local real_ctw = SpellsSwift.check_timing_window
            SpellsSwift.check_timing_window = function(w, ctx, done)
                if w == "spell_play" then
                    seen_at_counter = #fires
                end
                return real_ctw(w, ctx, done)
            end
            Phases._action_spell("player1", DILEMMA, { "heal", "a1" })
            SpellsSwift.check_timing_window = real_ctw
            assert.are.equal(1, #fires)
            assert.are.same({ "heal", "a1" }, fires[1].targets)
            assert.are.equal(1, seen_at_counter, "fired before the counter window, unchanged")
        end)
    end)

    -- ------------------------------------------------------------
    -- F4: one held cast per seat
    -- ------------------------------------------------------------

    describe("F4 a second cast while the first is held", function()
        it("X6: is refused, nothing spent, and the first cast goes on unharmed", function()
            seed({ skills = { "Soul Sacrifice" } })
            State.players.player1.hand = { DILEMMA, DILEMMA }
            State.players.player1.echo = 1
            Phases._action_spell("player1", DILEMMA)
            assert_pending("soul_sacrifice", "player1")
            -- S276 fix round: records are keyed by the cast's answers table, not by the seat
            local first = next(Phases._deferred_walks)
            assert.is_not_nil(first, "fixture: the first cast is held")
            local prompt = State.pending_decision
            State.players.player1.echo = 10

            Phases._action_spell("player1", DILEMMA)

            assert.is_true(said_has("is still being paid for"), table.concat(said, " | "))
            assert.are.equal(prompt, State.pending_decision, "the payment prompt is left alone")
            assert.are.equal(1, nrec(), "only the first record")
            assert.is_not_nil(Phases._deferred_walks[first], "the first record is kept")
            assert.are.equal(10, State.players.player1.echo, "nothing spent")
            assert.are.equal(2, #State.players.player1.hand)

            answer({ sacrifice = true })
            assert_pending("action_select_spell_slot_mode", "player2", "the first cast reaches the opponent")
            answer({ card_name = "heal" })
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health, "and resolves with its own answers")
            assert.are.equal(10, State.players.player1.echo)
            assert.are.equal(11, State.units.u1.health)
            assert.are.equal(1, #State.players.player1.hand, "one Dilemma played, one kept")
        end)

        it("a door that refused synchronously leaves no record: the next cast goes on", function()
            seed({ skills = { "Spell Recall" } })
            State.players.player1.discard = { DILEMMA }
            State.players.player1.hand = { DILEMMA }
            local real_ban = Spells.spell_ban
            Spells.spell_ban = function()
                return { unit_id = "nobody" }
            end
            Phases._prompt_recall_spell_target("u1", "Spell Recall", DILEMMA, "player1")
            Spells.spell_ban = real_ban
            assert.are.equal(0, count("action_select_spell_slot_mode"), "fixture: the recall was refused")
            -- S276 fix round 2: the walk drops an unpaid record its door leaves with no payment prompt up
            assert.are.equal(0, nrec(), "the refused recall's record is dropped when its door returns")
            if not (State.pending_decision and State.pending_decision.type == "action_choose_action") then
                Phases._prompt_action()
            end
            Phases._action_spell("player1", DILEMMA)
            assert.is_false(said_has("is still being paid for"), table.concat(said, " | "))
            assert_pending("action_select_spell_slot_mode", "player2", "the hand cast goes on")
            assert.are.equal(7, State.players.player1.echo)
        end)

        it("a record left over with the action menu up is not a held cast: the new cast goes on", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            local left = {}
            Phases._deferred_walks[left] =
                { pk = "player1", card_name = DILEMMA, answers = left, resume = function() end }
            Phases._prompt_action()
            assert_pending("action_choose_action", "player1")
            Phases._action_spell("player1", DILEMMA)
            assert_pending("action_select_spell_slot_mode", "player2")
            assert.are.equal(7, State.players.player1.echo)
        end)
    end)

    -- ------------------------------------------------------------
    -- F5: the swift doors and a skill's def.slots
    -- ------------------------------------------------------------

    describe("F5 doors that used not to resume", function()
        local PROBE = "S273 Probe Swift"
        local resolved

        local function probe_swift()
            CARD_DB[PROBE] = { name = PROBE, card_type = "swift", rank = "basic", echo_cost = 1 }
            Spells.DEFINITIONS[PROBE] = {
                spell_type = "swift",
                echo_cost = 1,
                effect = "s273_probe",
                target_slots = {
                    {
                        kind = "mode",
                        answered_by = "opponent",
                        mandatory = true,
                        options = { { value = "a", label = "A" }, { value = "b", label = "B" } },
                    },
                },
            }
            resolved = {}
            SpellsSwift._swift_resolvers["s273_probe"] = function(_def, targets, player_key)
                local copy = {}
                for i, v in ipairs(targets or {}) do
                    copy[i] = v
                end
                table.insert(resolved, { targets = copy, player_key = player_key })
            end
        end

        after_each(function()
            SpellsSwift._swift_resolvers["s273_probe"] = nil
        end)

        it("a swift cast from the hand resumes after the payment (_proactive_swift_after_payment)", function()
            seed()
            probe_swift()
            State.players.player1.hand = { PROBE }
            local fires = spy_played()
            Phases._action_spell("player1", PROBE)
            local mode = first_raise("action_select_spell_slot_mode")
            assert.is_not_nil(mode, "the opponent is asked")
            assert.are.equal("player2", mode.player_key)
            assert.are.equal(9, mode.echo, "paid first")
            assert.are.equal(1, #fires, "S276: on_spell_played at payment")
            answer({ card_name = "b" })
            assert.are.equal(1, #resolved, "the swift resolves")
            assert.are.same({ "b" }, resolved[1].targets)
            assert.are.equal(1, #fires)
            assert.are.equal(0, nrec())
        end)

        it("the proactive window door resumes a held walk with no answers yet (X7)", function()
            seed()
            probe_swift()
            State.players.player2.hand = { PROBE }
            local outcome = nil
            SpellsSwift._proactive_window_cast("player2", PROBE, function(cast)
                outcome = cast
            end)
            assert_pending("action_select_spell_slot_mode", "player1", "the window caster's opponent chooses")
            assert.are.equal(9, State.players.player2.echo, "paid first")
            answer({ card_name = "a" })
            assert.are.equal(1, #resolved)
            assert.are.same({ "a" }, resolved[1].targets)
            assert.are.equal("player2", resolved[1].player_key)
            assert.is_true(outcome == true, "the door reports the cast")
            assert.are.equal(0, nrec())
        end)

        it("the reactive door refuses a reveal_hidden slot before the echo, with no record", function()
            local name = "S273 Probe Reaction"
            CARD_DB[name] = { name = name, card_type = "swift", rank = "elite", echo_cost = 2 }
            Spells.DEFINITIONS[name] = {
                spell_type = "swift",
                echo_cost = 2,
                effect = "s273_probe",
                timing = { window = "spell_play" },
                target_slots = {
                    {
                        kind = "card_name",
                        source = "hand",
                        source_owner = "opponent",
                        reveal_hidden = true,
                        decline_skips = true,
                        skip_value = "",
                        prompt = "Look at their hand",
                    },
                },
            }
            resolved = {}
            SpellsSwift._swift_resolvers["s273_probe"] = function()
                table.insert(resolved, true)
            end
            State.players.player2.hand = { name }
            State.players.player1.hand = { "Bone Shard" }
            local delivered = {}
            SpellsSwift.check_timing_window(
                "spell_play",
                { player_key = "player1", card_name = "Bone Shard", card_type = "channel", targets = {} },
                function(r)
                    table.insert(delivered, r)
                end
            )
            assert_pending("swift_reaction", "player2", "fixture: the window offers the probe")
            answer({ card_name = name })

            assert.are.equal(0, count("action_select_spell_slot_card_name"), "the hand is never shown")
            assert.is_false(said_has("is looking at"), "no look is announced")
            assert.is_true(said_has("cannot be cast this way"), table.concat(said, " | "))
            assert.are.equal(10, State.players.player2.echo, "nothing spent")
            assert.are.equal(0, #resolved)
            assert.are.equal(0, nrec(), "no record left behind")
            assert.are.equal(1, #delivered)
            assert.is_false(delivered[1].responded == true)
        end)

        it("a skill's def.slots refuses a committing slot before the AP, with no record", function()
            seed()
            local real_slots = APSkills.skill_slots
            APSkills.skill_slots = function()
                return {
                    {
                        kind = "mode",
                        answered_by = "opponent",
                        options = { { value = "a", label = "A" }, { value = "b", label = "B" } },
                    },
                }
            end
            local ap = State.current_activation.ap
            local ok, err = pcall(Phases._prompt_skill_slots, "u1", "S273 Probe Skill")
            APSkills.skill_slots = real_slots
            assert.is_true(ok, tostring(err))
            assert.are.equal(0, count("action_select_spell_slot_mode"), "the opponent is never asked")
            assert.are.equal(ap, State.current_activation.ap, "no AP spent")
            assert.are.equal(0, nrec())
            assert_pending("action_choose_action", "player1", "back to the menu")
        end)
    end)

    -- ------------------------------------------------------------
    -- F6: the record is cleared; a skipped committing slot does not defer
    -- ------------------------------------------------------------

    describe("F6 the deferred record", function()
        it("M13: a resolved Dilemma leaves no deferred record", function()
            seed()
            State.players.player1.hand = { DILEMMA }
            local fires = spy_played()
            Phases._action_spell("player1", DILEMMA)
            answer({ card_name = "heal" })
            answer({ target_id = "a1" })
            assert.is_nil(next(Phases._deferred_walks), "no record left")
            assert.is_false(Phases.has_deferred_walk(fires[1].ref))
        end)

        it("a Soul Sacrifice decline that refuses the cast drops its record", function()
            seed({ skills = { "Soul Sacrifice" } })
            State.players.player1.hand = { DILEMMA }
            State.players.player1.echo = 1
            Phases._action_spell("player1", DILEMMA)
            assert.are.equal(1, nrec(), "held at the payment prompt")
            answer({ sacrifice = false })
            assert.is_nil(next(Phases._deferred_walks), "the refused cast's record is gone")
        end)

        it("M27: a skipped committing slot does not defer -- slot 2 is asked BEFORE payment, cancellable", function()
            local name = "S273 Skip Probe"
            CARD_DB[name] = { name = name, card_type = "channel", rank = "basic", echo_cost = 2 }
            Spells.DEFINITIONS[name] = {
                spell_type = "channel",
                echo_cost = 2,
                effect = "dilemma_of_fate",
                target_slots = {
                    {
                        kind = "mode",
                        answered_by = "opponent",
                        mandatory = true,
                        skip = function()
                            return true
                        end,
                        skip_value = "heal",
                        options = { { value = "heal", label = "Heal" }, { value = "damage", label = "Damage" } },
                    },
                    { kind = "unit", filter = "allies", prompt = "the ally" },
                },
            }
            seed()
            State.players.player1.hand = { name }
            Phases._action_spell("player1", name)

            assert.are.equal(0, count("action_select_spell_slot_mode"), "the skipped slot asks nobody")
            local t = first_raise("action_select_spell_target")
            assert.is_not_nil(t, "slot 2 is asked")
            assert.are.equal("player1", t.player_key)
            assert.are.equal(10, t.echo, "BEFORE the payment")
            assert.is_nil(t.mandatory, "with its Cancel")
            assert.are.equal(0, nrec(), "no deferral")
            answer("cancel")
            assert.are.equal(10, State.players.player1.echo, "a cancel spends nothing")
            assert.is_true(has_in(State.players.player1.hand, name), "and the card stays in hand")
        end)
    end)

    -- ------------------------------------------------------------
    -- The doors the review found correct only by reading
    -- ------------------------------------------------------------

    describe("Dilemma through the other doors", function()
        it("Rippling Potential: the free replay is committed before the opponent's choice", function()
            seed()
            State.players.player1.hand = { "Rippling Potential" }
            State.players.player1.deck = { DILEMMA, "Shatter" }
            Phases._action_spell("player1", "Rippling Potential")
            answer({ card_name = DILEMMA })
            answer({ card_name = "Shatter" })
            answer({ card_name = DILEMMA })
            local mode = first_raise("action_select_spell_slot_mode")
            assert.is_not_nil(mode, "the opponent is asked")
            assert.are.equal("player2", mode.player_key)
            assert.are.equal(5, mode.echo, "Rippling Potential's 5 is spent; the replay is free")
            answer({ card_name = "heal" })
            assert_pending("action_select_spell_target", "player1")
            assert.is_true(State.pending_decision.context.mandatory == true)
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health)
            assert.are.equal(0, nrec())
        end)

        it("Reclaim Spell (Spells.cast_from_discard): committed before the opponent's choice", function()
            seed()
            State.players.player1.discard = { DILEMMA }
            local result = nil
            Spells.cast_from_discard("player1", "player1", DILEMMA, {
                source = "Reclaim Spell",
                extra_channel = true,
            }, function(r)
                result = r
            end)
            local mode = first_raise("action_select_spell_slot_mode")
            assert.is_not_nil(mode, "the opponent is asked")
            assert.are.equal("player2", mode.player_key)
            assert.is_false(mode.in_discard, "the card has left the discard: the cast is committed")
            answer({ card_name = "heal" })
            assert_pending("action_select_spell_target", "player1")
            assert.is_true(State.pending_decision.context.mandatory == true)
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health)
            assert.is_true(result and result.valid == true, "the door reports the cast")
            assert.are.equal(0, nrec())
        end)

        it("Liastrum Transmuter: the discounted price is paid before the opponent's choice", function()
            seed()
            Legacies._register_liastrum_transmuter("player1")
            State.players.player1.hand = { DILEMMA }
            make_unit("far", "player2", { position = { 40, 1, 40 } })
            Events.fire("on_unit_defeated", { unit_id = "far", owner = "player2", killer_owner = "player1" })
            assert_pending("liastrum_transmuter", "player1", "fixture: the Transmuter offers its cast")
            answer({ card_name = DILEMMA })
            local mode = first_raise("action_select_spell_slot_mode")
            assert.is_not_nil(mode, "the opponent is asked")
            assert.are.equal("player2", mode.player_key)
            assert.is_true(mode.echo < 10, "the Transmuter's price is paid first")
            assert.is_false(mode.in_hand, "and the card is held")
            answer({ card_name = "heal" })
            assert_pending("action_select_spell_target", "player1")
            assert.is_true(State.pending_decision.context.mandatory == true)
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health)
            assert.are.equal(0, nrec())
        end)

        it("Chaotic Impulse: the revealed Dilemma is committed before the opponent's choice", function()
            seed()
            Legacies.register("player1", "Chaotic Impulse")
            State.players.player1.deck = { DILEMMA }
            Events.fire_async(
                "on_unit_defeated",
                { unit_id = "gone", owner = "player1", card_name = "Citadel Crossbowman" },
                function() end
            )
            assert_pending("chaotic_impulse", "player1", "fixture: the reveal offers the cast")
            answer({ play = true })
            local mode = first_raise("action_select_spell_slot_mode")
            assert.is_not_nil(mode, "the opponent is asked")
            assert.are.equal("player2", mode.player_key)
            assert.are.equal(7, mode.echo, "Dilemma's 3 is paid before the choice")
            assert.is_false(mode.in_hand, "and the card is held: the cast is committed")
            answer({ card_name = "heal" })
            assert_pending("action_select_spell_target", "player1")
            assert.is_true(State.pending_decision.context.mandatory == true)
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health)
            assert.are.equal(0, nrec())
        end)
    end)
end)
