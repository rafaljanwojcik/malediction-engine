-- S42 fix round 1, F1: a Barter swap on a deck box that has COLLAPSED to a lone
-- Card, driven through the resolver rather than through the mirror directly.
--
-- 🔴 WHY THIS FILE EXISTS. `spec/s42_phases_gate_spec.lua` pins
-- `Phases.mirror_deck_unequip`'s widened gate by calling the mirror itself, with
-- a deck-list fixture chosen by the test. The review round measured that the
-- gate was INERT at its only production call site anyway: Barter used to
-- `table.insert(deck, returned)` on the line ABOVE the mirror while the tutored
-- `item_name` was still listed, so the engine's list held TWO entries at the
-- gate, `_lone_deck_card_at_home`'s corroboration (`#logical_deck > 1`, a
-- TAKE-direction rule -- "every caller pops the engine's deck list BEFORE the
-- mirror") refused the lone Card, `Bridge.deck_is_present` answered false and
-- the mirror took its HEADLESS arm and reported success. The silent card loss
-- the 2026-09-15 ruling widened the gate to close stayed open.
--
-- The fix keeps the shared rule and its premise true by making the one caller
-- that pushed before its mirror push AFTER it. This file is the regression: it
-- reaches the gate the way the game does, so it cannot be satisfied by a
-- deck-list state Barter never presents.
--
-- FIXTURE SHAPE from `spec/s42_ca48_spec.lua` (logical units, REAL CARD_DB rows
-- via `_G.CARD_DB` inserts, the scripted door `Spells.play_spell`) plus the lone
-- Card at the deck home from `spec/s42_phases_gate_spec.lua`'s `card_at`.
-- ⚠️ `Bridge.deck_is_present` is NOT stubbed: stubbing it would answer the gate's
-- question for it and the example could not see the corroboration, which is the
-- rule that actually decides this direction.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("effects.templates")
require("actions")
require("effects.spells")
require("effects.resolution")
require("effects.spells_swift")
require("effects.skills")
require("terrain")
require("bridge")
require("phases")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S42 F1: Barter on a collapsed deck box", function()
    local ITEM = "S42C Blade" -- the tutored card, basic
    local WORN = "S42C Greatblade" -- what the bearer gives up, elite
    local WORN_GUID = "s42c_worn"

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

    ---@param uid string
    ---@param opts? table
    ---@return string uid
    local function make_unit(uid, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = "guid_" .. uid,
            card_name = "Arcane Sentinel",
            owner = "player1",
            position = opts.position or { 0, 1, 0 },
            exhausted = false,
            health = 20,
            max_health = 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 10, spd = 4, def = 3, hp = 20 },
            skills = {},
        }
        return uid
    end

    ---A bare `Card` resting at player1's deck home (17, _, -13) -- collapse
    ---shape (i), measured at 0.00 from the home and resting y 0.95-1.00.
    ---@param guid string
    ---@param name string
    ---@return table card
    local function lone_card_at_home(guid, name)
        return _tts_mock.make_object({
            type = "Card",
            tag = "Card",
            guid = guid,
            getName = function()
                return name
            end,
            getPosition = function()
                return { x = 17, y = 0.95, z = -13 }
            end,
            isSmoothMoving = function()
                return false
            end,
        })
    end

    ---Cast Barter through the SCRIPTED door with the answers composed, and
    ---assert the cast was ACCEPTED -- a refused cast changes nothing, which
    ---satisfies every assertion below vacuously.
    ---@param targets any[]
    ---S130: targets = { item, return, ally } -- Barter's card text "You may
    ---return an item you own in play ... If you do, ... equip it": the return
    ---(the bearer's own WORN) is named by the caster, no longer automatic.
    local function cast_barter(targets)
        State.players.player1.hand = { "Barter" }
        local res = Spells.play_spell("player1", "Barter", targets)
        assert.is_true(
            res ~= nil and res.valid == true,
            "PRECONDITION: the cast was ACCEPTED (refused with: " .. tostring(res and res.reason) .. ")"
        )
        return res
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
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        Bridge._deck_guids = { player1 = nil, player2 = nil }
        Bridge._deck_objects = {}
        Bridge._in_flight_take_guids = {}
        Bridge._pending_spell_drop = nil
        Bridge._unit_buttons = {}
        -- Units here are logical-only, so the button painters would silently
        -- drop every entry.
        Bridge.show_spell_target_buttons = function() end
        Bridge.clear_unit_buttons = function() end

        _G.CARD_DB[ITEM] = { card_type = "attachment", name = ITEM, rank = "basic", echo_cost = 1, skills = {} }
        _G.CARD_DB[WORN] = { card_type = "attachment", name = WORN, rank = "elite", echo_cost = 2, skills = {} }

        said = {}
        -- _tts_mock snapshots _G.printToAll, so this cannot leak.
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- Strict by default: the shared mock answers EVERY guid with a fresh
        -- throwaway object, so an example could otherwise "resolve" a deck box
        -- that is not on the table.
        _G.getObjectFromGUID = function()
            return nil
        end
        _G.getAllObjects = function()
            return {}
        end
    end)

    after_each(function()
        Bridge._in_flight_take_guids = {}
        _G.CARD_DB[ITEM] = nil
        _G.CARD_DB[WORN] = nil
    end)

    ---The whole scenario: the box is gone, its last card (the tutored item) is
    ---lying at the home, and the bearer is at its item cap wearing a BOUND elite
    ---it must give up.
    ---@return string ally_id
    ---@return table put_spy
    ---@return table shuffle_spy
    local function collapsed_box_swap()
        local caster = make_unit("s42c_caster")
        local ally = make_unit("s42c_ally", { position = { 10, 1, 0 } })
        assert.is_true(
            EffectRegistry.equip_attachment(ally, WORN, WORN_GUID),
            "PRECONDITION: the bearer wears its own item, BOUND"
        )
        Engagement.update()
        Actions.begin_activation(caster)

        State.players.player1.deck = { ITEM }
        local lone = lone_card_at_home("s42c_lone", ITEM)
        _G.getAllObjects = function()
            return { lone }
        end

        -- ⚠️ A SYNTHETIC REFUSAL, NOT A COLLAPSE. This stub used to say "the
        -- primitive refuses a collapsed box cleanly"; S44 / D-18 removed that
        -- refusal -- the primitive REGROUPS a collapsed box now and reports
        -- success (see `the SUCCESS twin` below, which drives the real one).
        -- What the stub buys here is the OTHER half of the contract: the
        -- "primitive reports false -> Barter rolls the whole swap back" wiring,
        -- which is still reachable on every non-collapse failure (an unbound
        -- item, a card not on the table, a group that formed nothing). Keeping
        -- it stubbed also keeps these examples measuring the GATE rather than
        -- the primitive's internals.
        local put = spy.new(function()
            return false, "collapsed"
        end)
        Bridge.move_attachment_card_to_deck = put
        -- `settle()` is `Phases.shuffle_deck_if_synced`, and with no deck box
        -- resolving it takes the headless arm -- so this counts the settle.
        local real_shuffle = Phases._shuffle_deck
        local shuffled = spy.new(function(...)
            return real_shuffle(...)
        end)
        Phases._shuffle_deck = shuffled

        return ally, put, shuffled
    end

    it("opens the widened gate: the primitive is actually CALLED", function()
        -- 🔴 THE INERTNESS, MEASURED AT THE REAL CALL SITE. Before the fix the
        -- engine's deck list held { ITEM, WORN } at this moment -- the tutored
        -- item still listed plus `returned`, inserted one line above the mirror
        -- -- so the corroboration refused the lone Card and the gate closed.
        local ally, put = collapsed_box_swap()

        cast_barter({ ITEM, ally .. "|" .. WORN, ally })

        assert.spy(put).was.called(1)
    end)

    it("rolls the WHOLE swap back and says so, rather than succeeding headlessly", function()
        local ally, _, shuffled = collapsed_box_swap()

        cast_barter({ ITEM, ally .. "|" .. WORN, ally })

        assert.is_true(
            said_anything_about("the swap is off"),
            "the seat is told the swap is off: " .. table.concat(said, " | ")
        )
        assert.are.same({ WORN }, State.units[ally].attachments, "the bearer keeps its own item")
        assert.are.equal(
            WORN_GUID,
            EffectRegistry.attachment_guid(State.units[ally], 1),
            "and it is still BOUND -- the three-arg restore"
        )
        assert.spy(shuffled).was.called(1)
    end)

    it("leaves NO phantom entry in the engine's deck list", function()
        -- 🔴 THE HALF THE MOVED INSERT BUYS. With the insert above the mirror,
        -- an abort had to be undone by `restore_returned`'s
        -- `Phases._remove_from_deck` -- which removes the FIRST name match, so
        -- on a deck that legitimately held another copy of the same card it ate
        -- the wrong entry. With the insert below the mirror there is nothing to
        -- undo on this arm.
        local ally = collapsed_box_swap()

        cast_barter({ ITEM, ally .. "|" .. WORN, ally })

        assert.are.same(
            { ITEM },
            State.players.player1.deck,
            "the tutored item never left and the returned item never arrived"
        )
    end)

    it("charges the echo, exactly as the other refusal arms do", function()
        -- The abort is not a refund: the cast happened, the card resolved, and
        -- `settle()` is the only thing the arm owes.
        local ally = collapsed_box_swap()

        cast_barter({ ITEM, ally .. "|" .. WORN, ally })

        assert.are.equal(29, State.players.player1.echo, "Barter costs 1 echo and the abort does not give it back")
    end)

    it("a refused mirror does not EAT the deck's own second copy of the returned card", function()
        -- 🔴 THE SIBLING THE MOVED INSERT CREATED, AND CLOSED. `restore_returned`
        -- used to run `Phases._remove_from_deck(player_key, returned)` on every
        -- arm, because the caller had pushed `returned` above the mirror and an
        -- abort owed the list an undo. With the push moved below the mirror the
        -- unequip-refused arm never inserted anything -- and `_remove_from_deck`
        -- deletes the FIRST NAME MATCH, so running it anyway is not the harmless
        -- no-op it looks like on a deck that legitimately holds a second copy of
        -- the same card. It would delete a real card from the game, on the very
        -- arm whose whole purpose is "nothing moved".
        --
        -- Driven over a REAL deck box (no collapse) so the corroboration is not
        -- what decides the gate here: the primitive itself refuses.
        local caster = make_unit("s42c_caster3")
        local ally = make_unit("s42c_ally3", { position = { 10, 1, 0 } })
        assert.is_true(EffectRegistry.equip_attachment(ally, WORN, WORN_GUID))
        Engagement.update()
        Actions.begin_activation(caster)

        -- The seat's deck already holds its own copy of the very item the
        -- bearer is wearing -- ordinary for a basic/elite pair in a 30-card deck.
        State.players.player1.deck = { ITEM, WORN }
        local box = _tts_mock.make_object({ guid = "s42c_box3", type = "Deck", tag = "Deck" })
        Bridge._deck_guids.player1 = "s42c_box3"
        _G.getObjectFromGUID = function(g)
            if g == "s42c_box3" then
                return box
            end
            return nil
        end
        Bridge.move_attachment_card_to_deck = function()
            return false, "the deck box swallowed the merge"
        end

        cast_barter({ ITEM, ally .. "|" .. WORN, ally })

        assert.are.same({ WORN }, State.units[ally].attachments, "the bearer keeps its own item")
        assert.are.same(
            { ITEM, WORN },
            State.players.player1.deck,
            "and the deck's own second copy is UNTOUCHED -- an abort must not delete a card"
        )
    end)

    it("the SUCCESS twin: a collapsed box now SWAPS, through the real primitive", function()
        -- 🔴 S44 / D-18, AND THE REASON THIS EXAMPLE IS HERE RATHER THAN ON THE
        -- MIRROR. Review round L5-drift-4: every other collapsed-box example in
        -- this file stubs `Bridge.move_attachment_card_to_deck` away, and the
        -- D-18 spec's own end-to-end example calls `Phases.mirror_deck_unequip`
        -- directly with a deck list it chooses itself -- which is verbatim the
        -- inertness this file's header exists to prevent. Nothing drove the new
        -- SUCCESS path at its only production call site.
        --
        -- So: the real primitive, a real lone Card at the deck home, a `_G.group`
        -- that answers a Deck synchronously (the measured shape,
        -- docs/dev/driving_the_game.md §4.0.aa), and the whole resolver. If
        -- Barter's `table.insert(deck, returned)` ever moves back above the
        -- mirror, the engine's list holds two entries at the gate, the shared
        -- corroboration (`#logical_deck > 1`) refuses the lone Card in BOTH
        -- places it is now consulted, and this example goes red where the
        -- stubbed ones stay green.
        local caster = make_unit("s42c_caster4")
        local ally = make_unit("s42c_ally4", { position = { 10, 1, 0 } })
        assert.is_true(EffectRegistry.equip_attachment(ally, WORN, WORN_GUID))
        Engagement.update()
        Actions.begin_activation(caster)

        State.players.player1.deck = { ITEM }
        local lone = lone_card_at_home("s42c_lone4", ITEM)
        local docked = _tts_mock.make_object({
            type = "Card",
            tag = "Card",
            guid = WORN_GUID,
            getPosition = function()
                return { x = 10, y = 1.2, z = 0 }
            end,
        })
        local formed = _tts_mock.make_object({
            type = "Deck",
            tag = "Deck",
            guid = "s42c_fresh4",
            _contained_objects = { { GUID = WORN_GUID }, { GUID = "s42c_lone4" } },
            getQuantity = function()
                return 2
            end,
        })
        _G.getAllObjects = function()
            return { lone }
        end
        _G.getObjectFromGUID = function(g)
            if g == "s42c_lone4" then
                return lone
            end
            if g == WORN_GUID then
                return docked
            end
            if g == "s42c_fresh4" then
                return formed
            end
            return nil
        end
        local grouped = {}
        _G.group = function(objs)
            table.insert(grouped, objs)
            return { formed }
        end
        -- The deck->dock half is not what this example measures (same stub as
        -- the real-box control below).
        Bridge.take_deck_card_to_attachment_slot = function(_pk, _name, _uid, on_done)
            if on_done then
                on_done(true)
            end
            return true
        end
        -- The rollback's own signature: `restore_returned` re-equips with
        -- `{ reason = "rollback" }`. It must never be entered on this path.
        local real_equip = EffectRegistry.equip_attachment
        local rollbacks = 0
        EffectRegistry.equip_attachment = function(unit_or_id, name, guid, opts)
            if opts and opts.reason == "rollback" then
                rollbacks = rollbacks + 1
            end
            return real_equip(unit_or_id, name, guid, opts)
        end

        cast_barter({ ITEM, ally .. "|" .. WORN, ally })

        EffectRegistry.equip_attachment = real_equip
        assert.are.equal(1, #grouped, "the real primitive regrouped with the lone Card")
        assert.are.equal(0, rollbacks, "and Barter's restore_returned was never entered")
        assert.is_false(said_anything_about("the swap is off"), "nothing was aborted: " .. table.concat(said, " | "))
        assert.are.same({ ITEM }, State.units[ally].attachments, "the tutored item is on the ally")
        assert.are.same({ WORN }, State.players.player1.deck, "and the returned item is in the engine's list")
        assert.are.equal(29, State.players.player1.echo, "Barter costs 1 echo")
        assert.are.equal("s42c_fresh4", Bridge._deck_guids.player1, "the seat's deck GUID is the formed deck's")
    end)

    it("the control: a real deck box still swaps, and the primitive still runs", function()
        -- The widening must not turn an ordinary swap into an abort. Same
        -- scenario with a resolvable deck box instead of a lone Card.
        local caster = make_unit("s42c_caster2")
        local ally = make_unit("s42c_ally2", { position = { 10, 1, 0 } })
        assert.is_true(EffectRegistry.equip_attachment(ally, WORN, WORN_GUID))
        Engagement.update()
        Actions.begin_activation(caster)

        State.players.player1.deck = { ITEM }
        local box = _tts_mock.make_object({ guid = "s42c_box", type = "Deck", tag = "Deck" })
        Bridge._deck_guids.player1 = "s42c_box"
        _G.getObjectFromGUID = function(g)
            if g == "s42c_box" then
                return box
            end
            return nil
        end
        local put = spy.new(function()
            return true
        end)
        Bridge.move_attachment_card_to_deck = put
        -- The deck->dock half is not what this example measures.
        Bridge.take_deck_card_to_attachment_slot = function(_pk, _uid, _name, on_done)
            if on_done then
                on_done(true)
            end
            return true
        end

        cast_barter({ ITEM, ally .. "|" .. WORN, ally })

        assert.spy(put).was.called(1)
        assert.are.same({ ITEM }, State.units[ally].attachments, "the swap really happened")
        assert.are.same({ WORN }, State.players.player1.deck, "and the returned item is in the engine's list")
    end)
end)
