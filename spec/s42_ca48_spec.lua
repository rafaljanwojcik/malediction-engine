-- S42 Task C / CA-48: the emptied-deck window Call to Arms used to open around
-- its own equip.
--
-- THE SHAPE. `_resolvers["call_to_arms"]` pops cards off the ENGINE's deck list
-- until it finds an attachment, and those popped non-attachments ("revealed")
-- are put back at the bottom afterwards. Until S42 the put-back ran AFTER the
-- equip -- and `EffectRegistry.equip_attachment` fires `on_item_equipped`, which
-- Hammerhaft's Heritage answers with `Phases.draw_card`. So for the whole of the
-- equip the engine's deck was missing every revealed card, and when the tutored
-- item was the LAST listed card the list was EMPTY: `Phases._draw_card` set
-- `deck_empty_loss` and, outside setup, `Endgame.check_immediate_loss` declared
-- the game over -- over cards that were about to be put back, one line later.
--
-- Pre-existing rather than an S40 regression: the logical-only draw
-- (`Phases._draw_card`) emptied the same list and set the same flag before the
-- draw was mirrored.
--
-- 🔴 WHY THE OBSERVABLE IS `deck_empty_loss` AND NOT THE WINNER. The flag is set
-- by `Phases._draw_card` (phases.lua ~11533) unconditionally; the
-- `Endgame.check_immediate_loss` call beside it is gated on
-- `State.current_phase ~= "setup"`. These tests run in the action phase, so BOTH
-- are observable -- the flag is asserted because it is the thing the transient
-- window sets, and the winner is asserted alongside it because that is what a
-- seat would actually have seen.
--
-- FIXTURE SHAPE is `spec/s31_wave1_defs_spec.lua`'s Call to Arms block (logical
-- units, REAL CARD_DB names, the scripted door `Spells.play_spell`), plus the
-- one thing that block never had: a registered Hammerhaft's Heritage, the way
-- `spec/effects/legacies_spec.lua` and `spec/s37_deck_mirror_spec.lua` register
-- it -- `Legacies.register(player_key, "Hammerhaft's Heritage")`.

require("config")
require("cards")
require("state")
require("events")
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

describe("S42 CA-48: Call to Arms puts the revealed cards back BEFORE the equip", function()
    ---The two non-attachments the reveal loop walks past, and the item it stops
    ---on. Real CARD_DB rows: a fixture whose names have no row makes
    ---`card.card_type` nil and the reveal loop then never stops at all.
    local SPELL_A = "Twin Flames" -- channel
    local SPELL_B = "Unmake" -- channel
    local ITEM = "Scout's Boots" -- attachment

    ---Every printToAll message, in order.
    local said

    ---@param needle string
    ---@return boolean
    local function said_anything_about(needle)
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    ---Build a unit whose stats.hp agrees with max_health, with a REAL CARD_DB
    ---card_name (Call to Arms' slot-2 filter and the equip's own cap both read
    ---card data, and a nameless fixture makes every such read nil).
    ---@param uid string
    ---@param owner string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = opts.guid or ("guid_" .. uid),
            card_name = opts.card_name or "Arcane Sentinel",
            owner = owner,
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = opts.health or 20,
            max_health = opts.max_health or 20,
            conditions = {},
            attachments = opts.attachments or {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = {
                acc = 3,
                pow = "3/1",
                rng = 10,
                spd = 4,
                def = 3,
                hp = opts.max_health or 20,
            },
            skills = opts.skills or {},
        }
        return uid
    end

    ---Caster mid-activation (Call to Arms is a channel cast from one) plus the
    ---ally that takes the item.
    ---@return string ally_id
    local function seed_board()
        local caster = make_unit("u1", "player1", { position = { 0, 1, 0 } })
        make_unit("a1", "player1", { position = { 10, 1, 0 } })
        Engagement.update()
        Actions.begin_activation(caster)
        return "a1"
    end

    ---Cast through the SCRIPTED door with the answers already composed -- the
    ---same door `spec/s31_wave1_defs_spec.lua`'s resolver tests use, and the one
    ---Stage 3's bot will use. The picker walk is not what is under test here.
    ---@param targets any[]
    local function cast(targets)
        State.players.player1.hand = { "Call to Arms" }
        Spells.play_spell("player1", "Call to Arms", targets)
    end

    ---The deck's contents with the ORDER thrown away.
    ---
    ---⚠️ ORDER IS NOT ASSERTABLE AFTER THE CAST, and an order assertion here is
    ---the flaky kind. Both of Call to Arms' terminals shuffle -- the equip
    ---branch through `Phases.mirror_deck_equip`'s completion, the hand branch
    ---through `Phases.mirror_deck_take_to_hand` -- and with no physical deck
    ---behind the mock those degrade to a logical Fisher-Yates. MEASURED: the
    ---first draft of this file asserted `{ SPELL_A, SPELL_B }` on the hand
    ---branch and came back `{ SPELL_B, SPELL_A }`. What the restore has to
    ---guarantee is CONTENT; the one ordering claim that IS deterministic is the
    ---draw itself, which happens before any terminal, and it is asserted
    ---directly in the first test.
    ---@param pk string
    ---@return string[] sorted
    local function deck_contents(pk)
        local out = {}
        for _, c in ipairs(State.players[pk].deck) do
            table.insert(out, c)
        end
        table.sort(out)
        return out
    end

    ---Answer Hammerhaft's Heritage's S43 "may draw?" prompt with YES, INLINE.
    ---
    ---🔴 THE TIMING IS THE CLAIM. CA-48 is about the window in which the reveal
    ---loop has emptied the engine's deck list, and what the legacy does INSIDE
    ---that window. S43 turned the draw into a prompt raised through
    ---`State.enqueue_decision`; answering it after the cast returns would put
    ---the draw on the far side of Call to Arms' terminal -- which SHUFFLES, so
    ---the deterministic "deck[1] at the draw is the first revealed card" claim
    ---below would become a lottery over the permutations (this file's own
    ---`deck_contents` comment records that trap, measured).
    ---
    ---`State._decision_auto_resolver` restores exactly the pre-S43 timing:
    ---`enqueue_decision` bypasses the queue and answers synchronously from
    ---inside `EffectRegistry.equip_attachment`. The block's before_each still
    ---leaves it nil, so only the examples that opt in see it -- and the prompt
    ---itself, with the real queue, is covered by its own example below.
    local function answer_draw_yes()
        State._decision_auto_resolver = function(d)
            if d and d.type == "hammerhafts_heritage_draw" then
                return { draw = true }
            end
            return nil
        end
    end

    ---Assert the game did not end on an empty deck.
    ---@param msg string
    local function assert_no_deck_out(msg)
        assert.is_not_true(
            State.players.player1.deck_empty_loss,
            msg .. " -- deck_empty_loss was set during the equip's transient window"
        )
        -- 🔴 `State.game_result`, NOT `State.game_over` -- S42 review round F3.
        -- This line used to read `State.game_over`, which the engine writes
        -- NOWHERE: `grep -rn "State.game_over" lua/` returns nothing, so the
        -- assertion could never fail and the half of this file's header that
        -- promises "the winner is asserted alongside it" was unpinned.
        -- `Endgame.declare_winner` (endgame.lua:519-520) writes BOTH observables
        -- a seat would have: `State.game_result` and `State.current_phase`.
        -- `State.init()` clears the first to nil, and these tests run in the
        -- action phase, so both are live here.
        assert.is_nil(State.game_result, msg .. " -- the game was declared over")
        assert.are.equal("action", State.current_phase, msg .. " -- the phase left action for game_over")
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Terrain.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Spells.reset()
        SpellsSwift.reset()
        Legacies.reset()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        said = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Units here are logical-only (no TTS objects), so the button painters
        -- would silently drop every entry.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    it("a Hammerhaft seat whose tutored item is the LAST listed card does not deck out", function()
        -- 🔴 CA-48 ITSELF. The reveal loop pops both spells and then the item,
        -- leaving the engine's list EMPTY; the equip fires the legacy's draw
        -- inside that window. Before S42 this cast ended the game.
        seed_board()
        Legacies.register("player1", "Hammerhaft's Heritage")
        answer_draw_yes()
        State.players.player1.deck = { SPELL_A, SPELL_B, ITEM }

        cast({ "play", "a1" })

        assert_no_deck_out("the two revealed spells were coming straight back")
        assert.are.same({ ITEM }, State.units["a1"].attachments, "PRECONDITION: the item was equipped")
        -- The cast copy left the hand in post_resolved, so whatever is left is
        -- the legacy's draw and nothing else.
        assert.are.equal(1, #State.players.player1.hand, "the legacy drew exactly one card")
        local drawn = State.players.player1.hand[1]
        assert.is_true(
            drawn == SPELL_A or drawn == SPELL_B,
            "the drawn card must be one of the two revealed spells, got " .. tostring(drawn)
        )
        -- Restored at the BOTTOM in reveal order, so the first revealed card is
        -- deck[1] at the draw. Pinned exactly, not loosely: the looser claim
        -- above would hold for either order and this is the one that says which
        -- card a seat actually gets.
        assert.are.equal(SPELL_A, drawn, "deck[1] at the draw is the first revealed card")
        assert.are.same({ SPELL_B }, State.players.player1.deck, "and the other revealed spell is still in the deck")
    end)

    it("the control: the item is NOT last, so nothing was ever popped past it", function()
        -- Same seat, same legacy, no reveal at all -- the shape that worked
        -- before the loop moved and must still work after.
        seed_board()
        Legacies.register("player1", "Hammerhaft's Heritage")
        answer_draw_yes()
        State.players.player1.deck = { ITEM, SPELL_A }

        cast({ "play", "a1" })

        assert_no_deck_out("nothing was revealed, so nothing had to come back")
        assert.are.same({ ITEM }, State.units["a1"].attachments, "PRECONDITION: the item was equipped")
        assert.are.same({ SPELL_A }, State.players.player1.hand, "the legacy drew the card under the item")
        assert.are.same({}, State.players.player1.deck)
    end)

    it("the control: no Hammerhaft seat, item last -- no draw, and the deck holds both spells", function()
        -- Without the legacy nothing fires inside the equip at all, so this is
        -- the pure restore: the two revealed spells are back at the bottom and
        -- the hand is empty once the cast copy has gone to the discard.
        seed_board()
        State.players.player1.deck = { SPELL_A, SPELL_B, ITEM }

        cast({ "play", "a1" })

        assert_no_deck_out("no legacy, so no draw could empty anything")
        assert.are.same({ ITEM }, State.units["a1"].attachments, "PRECONDITION: the item was equipped")
        assert.are.same({}, State.players.player1.hand, "nothing drew")
        -- Sorted: "Twin Flames" < "Unmake".
        assert.are.same({ SPELL_A, SPELL_B }, deck_contents("player1"), "both revealed spells are back")
    end)

    -- 🔴 S43 / CA-50, IN THIS FILE'S OWN FIXTURE. The three examples above run
    -- the draw inline (see `answer_draw_yes`) because CA-48's claim is about
    -- WHEN it happens. This one leaves the queue real -- the block's before_each
    -- default -- and asks what the SEAT sees: a prompt, raised from inside the
    -- transient window, that has not drawn anything yet.
    it("the tutored item raises the draw PROMPT, and declining it costs nothing", function()
        seed_board()
        Legacies.register("player1", "Hammerhaft's Heritage")
        State.players.player1.deck = { SPELL_A, SPELL_B, ITEM }

        cast({ "play", "a1" })

        assert_no_deck_out("the prompt draws nothing by itself, so nothing can empty the deck")
        assert.are.same({ ITEM }, State.units["a1"].attachments, "PRECONDITION: the item was equipped")
        local d = State.pending_decision
        assert.is_not_nil(d, "playing an item is exactly the trigger, and the card says 'may'")
        assert.are.equal("hammerhafts_heritage_draw", d.type)
        assert.are.equal("player1", d.player_key)
        assert.are.equal(ITEM, d.context.item_name)
        assert.are.equal(0, #State.players.player1.hand, "the cast copy left in post_resolved and nothing drew")

        State.resolve_decision({ draw = false })

        assert.are.equal(0, #State.players.player1.hand, "declining draws nothing")
        assert.are.same({ SPELL_A, SPELL_B }, deck_contents("player1"), "and both revealed spells are still there")
    end)

    it("the HAND degrade branch still works with the item last", function()
        -- `choice == "hand"` never equips, so the legacy never fires -- the
        -- branch the moved loop could most easily have broken, because the
        -- hand insert and its mirror sit BELOW the restore.
        seed_board()
        Legacies.register("player1", "Hammerhaft's Heritage")
        State.players.player1.deck = { SPELL_A, SPELL_B, ITEM }

        cast({ "hand" })

        assert_no_deck_out("the hand branch draws nothing")
        assert.are.same({}, State.units["a1"].attachments, "nothing was equipped")
        assert.are.same({ ITEM }, State.players.player1.hand, "the item went to the hand, as the card offers")
        assert.are.same({ SPELL_A, SPELL_B }, deck_contents("player1"), "and the revealed spells are back")
        assert.is_false(said_anything_about("cannot equip"), table.concat(said, " | "))
    end)
end)
