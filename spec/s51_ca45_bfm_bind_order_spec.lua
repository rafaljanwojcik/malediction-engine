-- S51 / CA-45: Back for More docks the relic only once the summoned card is bound.
--
-- THE DEFECT. `back_for_more` (effects/spells_swift.lua) summons the dead
-- unit's card back with `Spells._deploy_unit` -> `Spells._bind_summoned_card`
-- -> `Bridge.take_card_to_deployed_area`. When the discard pile has merged into
-- a Deck object the card comes out through takeObject, whose callback -- the
-- ONLY place `unit.card_guid` is written -- fires on a LATER frame. The
-- resolver used to call `Bridge.attach_relic_to_unit(relic_guid, new_id)`
-- straight after `_deploy_unit` returned, i.e. before the new unit had a card,
-- so the physical dock found no anchor and the relic card stayed on the dead
-- unit's dock (the bridge's amber "move it manually" guard). Engine state was
-- right; the table was wrong.
--
-- THE CLAIM UNDER TEST IS AN ORDER, so `Bridge.attach_relic_to_unit` is the
-- REAL function here, wrapped in a call-recording spy -- s32_back_for_more_spec
-- replaces it outright, which is why it could never see this.
--
-- The engine half (the relic leaving the dead unit's `attachments` and joining
-- the new one's) stays SYNCHRONOUS: relic counting for the win check must not
-- wait on a frame. Only the physical dock waits for the bind.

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

describe("S51 CA-45 Back for More docks the relic after the summoned card is bound", function()
    local RELIC = "S51 Test Relic"
    local RELIC_GUID = "relic_guid_ca45"
    local VICTIM_CARD = "Knight of Astaris"
    local FALLEN = "Dead-at-Arms"
    ---player2's discard pile spot (bridge.lua DISCARD_POSITIONS.player2).
    local DISCARD_P2 = { x = -20, y = 1.05, z = 13 }

    local said
    ---Every amber/other line printed: { msg, color }.
    local printed
    ---Calls into the REAL Bridge.attach_relic_to_unit: { guid, unit_id, card_guid_at_call }.
    local docks
    ---Where the relic card object was physically sent.
    local relic_moves
    ---Objects getObjectFromGUID can resolve, by GUID.
    local world
    ---The takeObject callback captured off the merged discard Deck.
    local captured_take
    ---The `position` that takeObject was asked to spawn the card at.
    local captured_take_pos

    local function make_unit(uid, owner, opts)
        opts = opts or {}
        State.units[uid] = {
            guid = "guid_" .. uid,
            card_guid = "card_" .. uid,
            card_name = opts.card_name or uid,
            owner = owner,
            position = opts.position or { 3, 1, 4 },
            exhausted = false,
            health = opts.health or 20,
            max_health = 20,
            conditions = {},
            attachments = {},
            attachment_guids = {},
            deployed_this_round = false,
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 20 },
            skills = {},
        }
        return uid
    end

    local function answer(choice)
        assert.is_not_nil(State.pending_decision, "expected a pending decision to answer")
        State.resolve_decision(choice)
    end

    local function units_named(card_name)
        local out = {}
        for uid, u in pairs(State.units) do
            if u.card_name == card_name then
                table.insert(out, uid)
            end
        end
        return out
    end

    ---A physical card object the bridge can bind and dock against.
    ---
    ---🔴 S51 fix round (F2): MODELS TTS'S SMOOTH MOVE HONESTLY. Only an instant
    ---`setPosition` changes what `getPosition` reports; `setPositionSmooth`
    ---records where the card is GOING (`card.smooth_targets`) but the card is
    ---still where it was on the frame the move was issued -- which is what TTS
    ---does (bridge.lua `_lone_card_is_usable`: objects read mid-flight during a
    ---smooth move). The earlier fake teleported on `setPositionSmooth`, which is
    ---the only reason the loose-card dock read a deployed-row anchor here while
    ---it read the DISCARD spot on a real table.
    local function make_card(guid, name, pos)
        local card
        card = {
            smooth_targets = {},
            tag = "Card",
            getGUID = function()
                return guid
            end,
            getName = function()
                return name
            end,
            getNickname = function()
                return name
            end,
            getData = function()
                return { Nickname = name }
            end,
            getPosition = function()
                return pos
            end,
            getRotation = function()
                return { x = 0, y = 0, z = 0 }
            end,
            setLock = function() end,
            setPosition = function(p)
                pos = { x = p.x, y = p.y, z = p.z }
            end,
            setPositionSmooth = function(p)
                table.insert(card.smooth_targets, { x = p.x, y = p.y, z = p.z })
            end,
            isSmoothMoving = function()
                return #card.smooth_targets > 0
            end,
            setRotation = function() end,
            isDestroyed = function()
                return false
            end,
        }
        world[guid] = card
        return card
    end

    ---A discard pile that has MERGED into a Deck: the take is asynchronous.
    local function make_discard_deck()
        return {
            tag = "Deck",
            getGUID = function()
                return "discard_deck_p2"
            end,
            getPosition = function()
                return DISCARD_P2
            end,
            getData = function()
                return { ContainedObjects = { { Nickname = FALLEN, GUID = "fallen_in_deck" } } }
            end,
            takeObject = function(params)
                captured_take = params.callback_function
                captured_take_pos = params.position
                return {}
            end,
            setLock = function() end,
        }
    end

    local function amber_move_lines()
        local n = 0
        for _, p in ipairs(printed) do
            if
                type(p.msg) == "string"
                and (p.msg:find("Move it manually", 1, true) or p.msg:find("Move it by hand", 1, true))
            then
                n = n + 1
            end
        end
        return n
    end

    ---The deployed-row slot the bridge WILL reserve for player2's next card,
    ---asked of the real allocator before the cast (asking does not reserve).
    local function expected_slot(table_objects)
        _G.getAllObjects = function()
            return table_objects
        end
        local target = Bridge._deployed_card_target("player2")
        assert.is_table(target, "precondition: player2 has a free deployed slot")
        assert.is_true(math.abs(target.z) > 18, "precondition: the slot is in the deployed row, not at the discard")
        return target
    end

    ---Seed a relic-carrying player1 unit about to die, with player2 holding
    ---Back for More and a Fallen unit in the discard, then cast it.
    local function cast_back_for_more(table_objects)
        CARD_DB[RELIC] = { name = RELIC, card_type = "relic", echo_cost = 4 }
        local victim = make_unit("v1", "player1", { health = 1, card_name = VICTIM_CARD, position = { 6, 1, 9 } })
        make_unit("k1", "player2")
        assert.is_true(EffectRegistry.equip_attachment(victim, RELIC, RELIC_GUID))
        State.players.player2.hand = { "Back for More" }
        State.players.player2.discard = { FALLEN }
        State.players.player2.echo = 10
        _G.getAllObjects = function()
            return table_objects
        end

        Combat.process_defeat(victim, "k1", function() end)
        answer({ card_name = "Back for More" })
        answer({ card_name = FALLEN })

        local deployed = units_named(FALLEN)
        assert.are.equal(1, #deployed, "the redeploy happened")
        return deployed[1], victim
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
        Bridge._deployed_card_slots = {}

        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.players.player1.echo = 30
        State.players.player2.echo = 30

        said = {}
        printed = {}
        docks = {}
        relic_moves = {}
        world = {}
        captured_take = nil
        captured_take_pos = nil

        _G.printToAll = function(msg, color)
            table.insert(said, msg)
            table.insert(printed, { msg = msg, color = color })
        end
        _G.UI.setAttribute = function() end

        -- The relic card itself, sitting on the dying unit's dock.
        world[RELIC_GUID] = {
            tag = "Card",
            getGUID = function()
                return RELIC_GUID
            end,
            setLock = function() end,
            setPositionSmooth = function(pos)
                table.insert(relic_moves, pos)
            end,
            setRotation = function() end,
            getPosition = function()
                return { x = 0, y = 1, z = 0 }
            end,
            isDestroyed = function()
                return false
            end,
        }
        _G.getObjectFromGUID = function(guid)
            return world[guid]
        end

        Endgame.spawn_husk = function()
            return "husk"
        end
        Bridge.return_relic_to_deck = function()
            return true
        end
        Bridge.return_standee_to_origin = function()
            return true
        end
        Bridge.claim_standee_for_card = function() end
        Bridge.move_card_to_discard = function()
            return true
        end
        Bridge.move_card_to_seeker_zone = function()
            return true
        end
        Bridge.move_attachment_card_to_discard = function()
            return true
        end
        Bridge.show_spell_target_buttons = function(list)
            return #(list or {})
        end
        Bridge.clear_unit_buttons = function() end

        -- THE SPY WRAPS THE REAL FUNCTION: the dock's own observable (where
        -- the relic card is sent) is what proves it found an anchor.
        local real_attach = Bridge.attach_relic_to_unit
        Bridge.attach_relic_to_unit = function(guid, unit_id)
            local u = State.units[unit_id]
            table.insert(docks, { guid = guid, unit_id = unit_id, card_guid_at_call = u and u.card_guid })
            return real_attach(guid, unit_id)
        end
    end)

    after_each(function()
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        CARD_DB[RELIC] = nil
    end)

    -- =====================================================================
    -- 1. The deferred bind: engine moves now, the card waits
    -- =====================================================================

    it("S92: an UNBOUND relic (no GUID anywhere) raises a Back for More desync for the casting seat", function()
        CARD_DB[RELIC] = { name = RELIC, card_type = "relic", echo_cost = 4 }
        local victim = make_unit("v1", "player1", { health = 1, card_name = VICTIM_CARD, position = { 6, 1, 9 } })
        make_unit("k1", "player2")
        assert.is_true(EffectRegistry.equip_attachment(victim, RELIC))
        State.units[victim].relic_card_guid = nil
        State.players.player2.hand = { "Back for More" }
        State.players.player2.discard = { FALLEN }
        State.players.player2.echo = 10
        _G.getAllObjects = function()
            return { make_discard_deck() }
        end

        Combat.process_defeat(victim, "k1", function() end)
        answer({ card_name = "Back for More" })
        answer({ card_name = FALLEN })

        assert.are.equal(1, #units_named(FALLEN), "PRECONDITION: the redeploy happened")
        local hit = nil
        for _, a in ipairs(State._attention_log) do
            if a.source == "Back for More" then
                hit = a
            end
        end
        assert.is_table(hit, "a Back for More attention was raised")
        assert.are.equal("desync", hit.class)
        assert.are.equal(RELIC, hit.card)
        assert.are.equal("player2", hit.seat)
        assert.are.equal(1, amber_move_lines())
    end)

    it("moves the relic in the ENGINE at once but does not dock before the card is bound", function()
        local new_id, victim = cast_back_for_more({ make_discard_deck() })

        assert.is_function(captured_take, "precondition: the merged discard took the async takeObject path")
        assert.is_nil(State.units[new_id].card_guid, "precondition: the bind has not landed yet")
        assert.are.same({ RELIC }, State.units[new_id].attachments, "the engine transfer is synchronous")
        local dead = State.units[victim]
        assert.are.equal(0, #((dead and dead.attachments) or {}), "and the dead unit holds nothing")
        assert.are.equal(0, #docks, "but the physical dock waits for the card")
        assert.are.equal(0, #relic_moves, "so the relic card has not moved")
        assert.are.equal(0, amber_move_lines(), "and nothing has told the seat to move it by hand")
    end)

    it("docks exactly once, under the new unit's card, when the take callback lands", function()
        local discard_deck = make_discard_deck()
        local slot = expected_slot({ discard_deck })
        local new_id = cast_back_for_more({ discard_deck })
        assert.is_function(captured_take)
        -- F3: the take spawns the card AT the reserved deployed slot -- not
        -- somewhere a later move has to fix. The taken card below is built at
        -- that very position, so the dock's anchor is what the code chose.
        assert.is_table(captured_take_pos, "takeObject was given a spawn position")
        assert.are.equal(slot.x, captured_take_pos.x)
        assert.are.equal(slot.z, captured_take_pos.z)

        captured_take(make_card("fallen_card_guid", FALLEN, captured_take_pos))

        assert.are.equal("fallen_card_guid", State.units[new_id].card_guid, "the bind landed")
        assert.are.equal(1, #docks, "docked exactly once")
        assert.are.equal(RELIC_GUID, docks[1].guid)
        assert.are.equal(new_id, docks[1].unit_id)
        assert.are.equal("fallen_card_guid", docks[1].card_guid_at_call, "and only AFTER the card was bound")
        assert.are.equal(1, #relic_moves, "the relic card was physically sent")
        -- player2's cards dock toward +z: slot z + RELIC_ATTACH_Z_OFFSET.
        assert.are.equal(slot.x, relic_moves[1].x)
        assert.are.equal(slot.z + Bridge.RELIC_ATTACH_Z_OFFSET, relic_moves[1].z)
        assert.are.equal(0, amber_move_lines(), "and no 'move it by hand' line")
    end)

    it("does not dock onto a unit that left play while the take was in flight", function()
        local new_id = cast_back_for_more({ make_discard_deck() })
        State.units[new_id] = nil

        captured_take(make_card("fallen_card_guid", FALLEN, captured_take_pos))

        assert.are.equal(0, #docks)
        assert.are.equal(0, #relic_moves)
    end)

    it("does not dock a relic that came OFF the new unit while the take was in flight (F4)", function()
        local new_id = cast_back_for_more({ make_discard_deck() })
        assert.are.same({ RELIC }, State.units[new_id].attachments, "precondition: the relic was transferred")
        assert.is_true(EffectRegistry.unequip_attachment_at(new_id, 1, RELIC, { reason = "transfer" }))
        assert.are.equal(0, #(State.units[new_id].attachments or {}), "precondition: and is now gone again")

        assert.has_no.errors(function()
            captured_take(make_card("fallen_card_guid", FALLEN, captured_take_pos))
        end)

        assert.are.equal("fallen_card_guid", State.units[new_id].card_guid, "the card still binds")
        assert.are.equal(0, #docks, "but the relic is no longer this unit's to dock")
        assert.are.equal(0, #relic_moves)
        assert.is_nil(State.units[new_id].relic_card_guid, "and no bookkeeping was re-stamped onto it")
    end)

    it("does not dock when the relic's slot is now bound to a DIFFERENT card (F4, the GUID term)", function()
        -- Reaches only the guid half of the guard: the NAME is still in
        -- `attachments`, but the positional binding points at another card.
        local new_id = cast_back_for_more({ make_discard_deck() })
        assert.are.same({ RELIC }, State.units[new_id].attachments, "precondition: the name is still held")
        State.units[new_id].attachment_guids[1] = "some_other_card_guid"

        captured_take(make_card("fallen_card_guid", FALLEN, captured_take_pos))

        assert.are.equal("fallen_card_guid", State.units[new_id].card_guid, "the card still binds")
        assert.are.equal(0, #docks, "this relic card is not the one in the slot -- no dock")
        assert.are.equal(0, #relic_moves)
    end)

    -- =====================================================================
    -- 3. The bind fails
    -- =====================================================================

    it("does not dock before a failing bind resolves, then says ONCE to move it by hand", function()
        local new_id = cast_back_for_more({ make_discard_deck() })
        assert.are.equal(0, #docks, "nothing before the take resolves")

        captured_take(nil) -- TTS handed back no card

        assert.is_nil(State.units[new_id].card_guid, "the bind failed")
        -- The bridge is still called once, AFTER the bind resolved: its
        -- engine-side bookkeeping (relic_card_guid, the positional binding) is
        -- "independent of physical-move success" by its own contract, and its
        -- no-card guard is the one amber line asserted below.
        assert.are.equal(1, #docks, "one bookkeeping call, after the failure resolved")
        assert.is_nil(docks[1].card_guid_at_call)
        assert.are.equal(RELIC_GUID, State.units[new_id].relic_card_guid)
        assert.are.equal(0, #relic_moves, "the relic card was not sent anywhere")
        assert.are.equal(1, amber_move_lines(), "exactly one amber line: " .. table.concat(said, " | "))
        assert.are.same({ RELIC }, State.units[new_id].attachments, "the engine transfer stands")
    end)

    -- =====================================================================
    -- 4. The synchronous (loose-card) bind still docks
    -- =====================================================================

    it("docks at once when the bind is synchronous (a loose card on the discard)", function()
        -- 🔴 F2: with an HONEST smooth move (see make_card), a card that was
        -- only setPositionSmooth'd still reports the discard spot on the frame
        -- the dock reads it. The dock must anchor on the deployed slot.
        local loose = make_card("fallen_loose_guid", FALLEN, { x = DISCARD_P2.x, y = 1.05, z = DISCARD_P2.z })
        local slot = expected_slot({ loose })
        local new_id = cast_back_for_more({ loose })

        assert.is_nil(captured_take, "precondition: no takeObject on this path")
        assert.are.equal("fallen_loose_guid", State.units[new_id].card_guid)
        assert.are.equal(1, #docks, "docked exactly once, with no frame to wait for")
        assert.are.equal("fallen_loose_guid", docks[1].card_guid_at_call)
        assert.are.equal(1, #relic_moves)
        assert.are_not.equal(
            DISCARD_P2.z + Bridge.RELIC_ATTACH_Z_OFFSET,
            relic_moves[1].z,
            "the relic was NOT docked under the discard pile"
        )
        assert.are.equal(slot.x, relic_moves[1].x, "it was docked under the deployed slot")
        assert.are.equal(slot.z + Bridge.RELIC_ATTACH_Z_OFFSET, relic_moves[1].z)
        assert.are.equal(0, amber_move_lines())
    end)

    -- =====================================================================
    -- 5. on_bound is one-shot
    -- =====================================================================

    describe("Spells._bind_summoned_card's on_bound", function()
        local original_take

        before_each(function()
            original_take = Bridge.take_card_to_deployed_area
            make_unit("u1", "player2", { card_name = FALLEN })
            State.units.u1.card_guid = nil
        end)

        after_each(function()
            Bridge.take_card_to_deployed_area = original_take
        end)

        it("fires exactly once even if the bridge callback is invoked twice", function()
            Bridge.take_card_to_deployed_area = function(_pk, _name, _src, cb)
                cb(true, "first_guid")
                cb(true, "second_guid")
            end
            local calls = {}
            Spells._bind_summoned_card("u1", "player2", FALLEN, "discard", function(success, guid)
                table.insert(calls, { success = success, guid = guid })
            end)
            assert.are.equal(1, #calls)
            assert.is_true(calls[1].success)
            assert.are.equal("first_guid", calls[1].guid)
            assert.are.equal("first_guid", State.units.u1.card_guid, "the second callback did not overwrite the bind")
        end)

        it("fires once with success when the bridge resolves and THEN throws (F5b)", function()
            Bridge.take_card_to_deployed_area = function(_pk, _name, _src, cb)
                cb(true, "g")
                error("boom")
            end
            local calls = {}
            assert.has_no.errors(function()
                Spells._bind_summoned_card("u1", "player2", FALLEN, "discard", function(success, guid)
                    table.insert(calls, { success = success, guid = guid })
                end)
            end)
            assert.are.equal(1, #calls, "the throw after resolving did not fire a second, failing report")
            assert.is_true(calls[1].success)
            assert.are.equal("g", calls[1].guid)
            assert.are.equal("g", State.units.u1.card_guid)
        end)

        it("contains a throwing on_bound: the card stays bound and ONE red line is printed (F5a)", function()
            Bridge.take_card_to_deployed_area = function(_pk, _name, _src, cb)
                cb(true, "bound_guid")
            end
            local calls = 0
            assert.has_no.errors(function()
                Spells._bind_summoned_card("u1", "player2", FALLEN, "discard", function()
                    calls = calls + 1
                    error("follow-up exploded")
                end)
            end)
            assert.are.equal(1, calls)
            assert.are.equal("bound_guid", State.units.u1.card_guid, "the fault did not unbind the card")
            local lines = 0
            for _, p in ipairs(printed) do
                if type(p.msg) == "string" and p.msg:find("card-bound follow-up failed", 1, true) then
                    lines = lines + 1
                end
            end
            assert.are.equal(1, lines, "exactly one 'card-bound follow-up failed' line: " .. table.concat(said, " | "))
        end)

        it("reports failure exactly once when the bridge call throws", function()
            Bridge.take_card_to_deployed_area = function()
                error("boom")
            end
            local calls = {}
            Spells._bind_summoned_card("u1", "player2", FALLEN, "discard", function(success)
                table.insert(calls, success)
            end)
            assert.are.same({ false }, calls)
        end)

        it("reports failure when the unit is gone by the time the card lands", function()
            local held
            Bridge.take_card_to_deployed_area = function(_pk, _name, _src, cb)
                held = cb
            end
            local calls = {}
            Spells._bind_summoned_card("u1", "player2", FALLEN, "discard", function(success)
                table.insert(calls, success)
            end)
            State.units.u1 = nil
            held(true, "late_guid")
            assert.are.same({ false }, calls)
        end)

        it("still works with no on_bound at all (every pre-S51 caller)", function()
            Bridge.take_card_to_deployed_area = function(_pk, _name, _src, cb)
                cb(true, "g1")
            end
            assert.has_no.errors(function()
                Spells._bind_summoned_card("u1", "player2", FALLEN, "discard")
            end)
            assert.are.equal("g1", State.units.u1.card_guid)
        end)

        it("is forwarded by _deploy_unit's opts.on_card_bound", function()
            Bridge.take_card_to_deployed_area = function(_pk, _name, _src, cb)
                cb(true, "deployed_guid")
            end
            local got
            local uid = Spells._deploy_unit("player2", FALLEN, { 1, 1, 1 }, {
                card_source = "discard",
                on_card_bound = function(success, guid)
                    got = { success = success, guid = guid }
                end,
            })
            assert.is_string(uid, "_deploy_unit still returns the uid synchronously")
            assert.are.same({ success = true, guid = "deployed_guid" }, got)
        end)
    end)
end)
