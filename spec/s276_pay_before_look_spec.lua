-- S276 (owner rulings 2026-12-21): pay before looking, and the counter window right after payment.
--
-- Rules 7.3: "1. Declare spell and spend echo. 2. Declare targets for the first sentence."
--
--   Ruling 3: a spell that looks at its caster's own deck top or rolls a die as part of its cast pays its cost
--             BEFORE the look or the roll, and cannot be cancelled for a refund after it (S273 did this for a
--             slot the opponent answers and a hidden hand; the S34 "roll before echo" ruling of Fortune's Favor is
--             overruled). The cards: Hunter's Sense, Choice of Brutality, Rewrite Destiny (a look at the deck
--             top), Chaotic Bargain and Fortune's Favor (a die roll).
--   Ruling 4: the `spell_play` counter window opens right after the payment, before the opponent's choice, the
--             reveal, the look or the roll. A countered spell does not resolve, nobody chooses, nothing is shown,
--             and the cost stays spent.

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

local function has_in(list, name)
    for _, c in ipairs(list or {}) do
        if c == name then
            return true
        end
    end
    return false
end

describe("S276 pay before looking; the counter window after payment", function()
    local raises
    local rolls
    local real_roll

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
            stats = opts.stats or { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = opts.max_health or 20 },
            skills = opts.skills or {},
        }
        EffectRegistry.register_unit_skills(uid)
        return uid
    end

    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    local function first_raise(dtype, pk)
        for _, r in ipairs(raises) do
            if r.type == dtype and (pk == nil or r.player_key == pk) then
                return r
            end
        end
        return nil
    end

    local function index_of(dtype, pk)
        for i, r in ipairs(raises) do
            if r.type == dtype and (pk == nil or r.player_key == pk) then
                return i
            end
        end
        return nil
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
        State.players.player1.hand = {}
        State.players.player2.hand = {}
        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        raises = {}
        rolls = {}
        _G.printToAll = function() end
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
        Bridge.show_attack_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
        Combat._die_override = 4
        Combat._die_override_persist = true
        real_roll = Combat.roll_die
        Combat.roll_die = function(pk, cb, ctx)
            table.insert(rolls, {
                pk = pk,
                p1_echo = State.players.player1.echo,
                p2_echo = State.players.player2.echo,
            })
            return real_roll(pk, cb, ctx)
        end
        State._on_pending_decision = function(d)
            table.insert(raises, {
                type = d.type,
                player_key = d.player_key,
                p1_echo = State.players.player1.echo,
                p2_echo = State.players.player2.echo,
                mandatory = d.context and d.context.mandatory,
            })
        end
    end)

    after_each(function()
        Combat.roll_die = real_roll
        Combat._die_override = nil
        Combat._die_override_persist = false
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Phases._deferred_walks = {}
    end)

    local function seed()
        make_unit("u1", "player1", { position = { 0, 1, 0 } })
        make_unit("a1", "player1", { health = 5, position = { 10, 1, 0 } })
        make_unit("e1", "player2", { position = { 20, 1, 0 } })
        make_unit("e2", "player2", { position = { 30, 1, 0 } })
        Engagement.update()
        assert.is_true(Actions.begin_activation("u1").valid, "fixture: u1 activates")
    end

    -- ============================================================
    -- Ruling 3: a look at the caster's own deck top
    -- ============================================================

    describe("ruling 3: the look at the deck top comes after the payment", function()
        it("Hunter's Sense: 2 echo spent and the card held before the top 3 are shown; no Cancel after", function()
            seed()
            State.players.player1.hand = { "Hunter's Sense" }
            State.players.player1.deck = { "Shatter", "Bone Shard", "Twin Flames", "Gift of Flesh" }
            Phases._action_spell("player1", "Hunter's Sense")
            local look = first_raise("action_select_spell_slot_card_name", "player1")
            assert.is_not_nil(look, "the top 3 are shown")
            assert.are.equal(8, look.p1_echo, "paid before the look")
            assert.is_false(has_in(State.players.player1.hand, "Hunter's Sense"), "the card is held: committed")
            assert.is_true(look.mandatory == true, "no Cancel once the cards are shown")
            answer({ card_name = "Bone Shard" })
            assert.is_true(has_in(State.players.player1.hand, "Bone Shard"))
            assert.is_true(has_in(State.players.player1.discard, "Hunter's Sense"))
        end)

        it("Hunter's Sense with an empty deck: nothing to look at, refused before the payment (unchanged)", function()
            seed()
            State.players.player1.hand = { "Hunter's Sense" }
            State.players.player1.deck = {}
            Phases._action_spell("player1", "Hunter's Sense")
            assert.is_nil(first_raise("action_select_spell_slot_card_name", "player1"))
            assert.are.equal(10, State.players.player1.echo, "nothing spent")
            assert.is_true(has_in(State.players.player1.hand, "Hunter's Sense"), "the card stays in hand")
        end)

        it("Choice of Brutality: 3 echo spent before the top 2 are shown", function()
            seed()
            State.players.player1.hand = { "Choice of Brutality" }
            State.players.player1.deck = { "Shatter", "Bone Shard", "Twin Flames" }
            Phases._action_spell("player1", "Choice of Brutality")
            local look = first_raise("action_select_spell_slot_card_name", "player1")
            assert.is_not_nil(look, "the top 2 are shown")
            assert.are.equal(7, look.p1_echo, "paid before the look")
            assert.is_false(has_in(State.players.player1.hand, "Choice of Brutality"))
        end)

        it("Rewrite Destiny: 2 echo spent before the arrangement (which names the top 2) is shown", function()
            seed()
            State.players.player1.hand = { "Rewrite Destiny" }
            State.players.player1.deck = { "Shatter", "Bone Shard", "Twin Flames" }
            Phases._action_spell("player1", "Rewrite Destiny")
            local look = first_raise("action_select_spell_slot_mode", "player1")
            assert.is_not_nil(look, "the arrangement is asked")
            assert.are.equal(8, look.p1_echo, "paid before the look")
            assert.is_false(has_in(State.players.player1.hand, "Rewrite Destiny"))
            answer({ card_name = "both_bottom" })
            assert.are.equal("Twin Flames", State.players.player1.deck[1], "the two went to the bottom")
        end)
    end)

    -- ============================================================
    -- Ruling 3: a die roll
    -- ============================================================

    describe("ruling 3: the die is rolled after the payment", function()
        it("Chaotic Bargain: 2 echo spent before its die is rolled", function()
            seed()
            State.players.player1.hand = { "Chaotic Bargain" }
            State.players.player1.deck = { "Shatter", "Bone Shard", "Twin Flames" }
            Phases._action_spell("player1", "Chaotic Bargain")
            assert.are.equal(1, #rolls, "one die rolled")
            assert.are.equal(8, rolls[1].p1_echo, "paid before the roll")
            assert.is_true(has_in(State.players.player1.discard, "Chaotic Bargain"))
            assert.are.equal(2, #State.players.player1.hand, "even (4): two cards drawn")
        end)

        it("Fortune's Favor (a reaction): 2 echo spent before the extra die; its choice has no Cancel", function()
            make_unit("att", "player1", { position = { 0, 1, 0 } })
            make_unit("def", "player2", { position = { 1.6, 1, 0 } })
            Engagement.update()
            assert.is_true(Actions.begin_activation("att").valid)
            State.players.player2.hand = { "Fortune's Favor" }
            Actions.perform_attack("att", "def", "melee", function() end)
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key)
            local before = #rolls
            answer({ card_name = "Fortune's Favor" })
            assert.are.equal(before + 1, #rolls, "the extra die is rolled")
            assert.are.equal(8, rolls[#rolls].p2_echo, "paid before the extra die")
            assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type)
            assert.is_true(State.pending_decision.context.mandatory == true, "no Cancel after the roll")
            answer("cancel")
            assert.are.equal("action_select_spell_slot_mode", State.pending_decision.type, "asked again")
            answer({ card_name = "new" })
            assert.are.equal(8, State.players.player2.echo)
            assert.is_true(has_in(State.players.player2.discard, "Fortune's Favor"))
        end)
    end)

    -- ============================================================
    -- Ruling 4: the counter window right after the payment
    -- ============================================================

    describe("ruling 4: the counter window opens right after the payment", function()
        it("Dilemma of Fate countered: the opponent never chooses; the cost stays spent", function()
            seed()
            State.players.player1.hand = { "Dilemma of Fate" }
            State.players.player2.hand = { "Neutralizing Ward" }
            Phases._action_spell("player1", "Dilemma of Fate")
            local offer = first_raise("swift_reaction", "player2")
            assert.is_not_nil(offer, "the counter window opens")
            assert.are.equal(7, offer.p1_echo, "after the payment")
            assert.is_nil(first_raise("action_select_spell_slot_mode"), "before the opponent's choice")
            answer({ card_name = "Neutralizing Ward" })
            assert.is_nil(first_raise("action_select_spell_slot_mode"), "a countered Dilemma asks nobody")
            assert.are.equal(7, State.players.player1.echo, "the cost stays spent")
            assert.is_true(has_in(State.players.player1.discard, "Dilemma of Fate"))
            assert.are.equal(5, State.units.a1.health, "nothing resolved")
            assert.is_nil(next(Phases._deferred_walks), "no held walk left behind")
        end)

        it("Dilemma of Fate not countered: the counter window comes first, then the choice, then the spell", function()
            seed()
            State.players.player1.hand = { "Dilemma of Fate" }
            State.players.player2.hand = { "Neutralizing Ward" }
            Phases._action_spell("player1", "Dilemma of Fate")
            answer({ pass = true })
            local window_at = index_of("swift_reaction", "player2")
            local choice_at = index_of("action_select_spell_slot_mode", "player2")
            assert.is_not_nil(window_at)
            assert.is_not_nil(choice_at, "after a pass the opponent chooses")
            assert.is_true(window_at < choice_at, "the window before the choice")
            answer({ card_name = "heal" })
            answer({ target_id = "a1" })
            assert.are.equal(13, State.units.a1.health)
            assert.are.equal(10, State.players.player2.echo, "the Ward was not played")
        end)

        it("Mind Harvest countered: the opponent's hand is never shown", function()
            seed()
            State.players.player1.hand = { "Mind Harvest" }
            State.players.player2.hand = { "Neutralizing Ward", "Citadel Crossbowman" }
            Phases._action_spell("player1", "Mind Harvest")
            assert.is_not_nil(first_raise("swift_reaction", "player2"), "the counter window opens")
            answer({ card_name = "Neutralizing Ward" })
            assert.is_nil(first_raise("action_select_spell_slot_card_name", "player1"), "no look at the hand")
            assert.are.equal(8, State.players.player1.echo, "the cost stays spent")
            assert.is_true(has_in(State.players.player1.discard, "Mind Harvest"))
        end)

        it("Hunter's Sense countered: the deck top is never shown", function()
            seed()
            State.players.player1.hand = { "Hunter's Sense" }
            State.players.player1.deck = { "Shatter", "Bone Shard", "Twin Flames" }
            State.players.player2.hand = { "Neutralizing Ward" }
            Phases._action_spell("player1", "Hunter's Sense")
            answer({ card_name = "Neutralizing Ward" })
            assert.is_nil(first_raise("action_select_spell_slot_card_name", "player1"), "no look")
            assert.are.equal(8, State.players.player1.echo)
            assert.are.equal(3, #State.players.player1.deck)
        end)

        it("Chaotic Bargain countered: no die is rolled", function()
            seed()
            State.players.player1.hand = { "Chaotic Bargain" }
            State.players.player1.deck = { "Shatter", "Bone Shard" }
            State.players.player2.hand = { "Neutralizing Ward" }
            Phases._action_spell("player1", "Chaotic Bargain")
            answer({ card_name = "Neutralizing Ward" })
            assert.are.equal(0, #rolls, "no roll")
            assert.are.equal(8, State.players.player1.echo)
            assert.are.equal(0, #State.players.player1.hand, "nothing drawn")
        end)

        it("M12: the proactive swift door -- a held roll countered: no roll, the record dropped (synthetic)", function()
            -- No shipped swift cast from the hand holds a walk; a synthetic one with a roll slot covers the door.
            local PROBE = "S276 Probe Roll Swift"
            CARD_DB[PROBE] = { name = PROBE, card_type = "swift", rank = "basic", echo_cost = 1 }
            Spells.DEFINITIONS[PROBE] = {
                spell_type = "swift",
                echo_cost = 1,
                effect = "s276_probe",
                target_slots = { { kind = "roll", prompt = "probe roll" } },
            }
            local resolved = 0
            SpellsSwift._swift_resolvers["s276_probe"] = function()
                resolved = resolved + 1
            end
            seed()
            State.players.player1.hand = { PROBE }
            State.players.player2.hand = { "Runefold Ward" }
            Phases._action_spell("player1", PROBE)
            assert.are.equal(9, State.players.player1.echo, "paid")
            assert.are.equal(0, #rolls, "not rolled before the counter window")
            answer({ card_name = "Runefold Ward" })
            SpellsSwift._swift_resolvers["s276_probe"] = nil
            Spells.DEFINITIONS[PROBE] = nil
            CARD_DB[PROBE] = nil
            assert.are.equal(0, #rolls, "a countered swift rolls nothing")
            assert.are.equal(0, resolved)
            assert.is_nil(next(Phases._deferred_walks), "its record is dropped")
        end)

        it("an ordinary cast is unchanged: its targets are asked before the payment, then the window", function()
            seed()
            State.players.player1.hand = { "Unmake" }
            State.players.player2.hand = { "Neutralizing Ward" }
            Phases._action_spell("player1", "Unmake")
            local target = first_raise("action_select_spell_target", "player1")
            assert.is_not_nil(target)
            assert.are.equal(10, target.p1_echo, "an ordinary target is still asked before the payment")
        end)
    end)
end)
