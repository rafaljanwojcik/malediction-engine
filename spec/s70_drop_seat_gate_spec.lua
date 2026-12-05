-- S70 -- B-7: the PHYSICAL answer channel's seat gate on EVERY standee door.
--
-- WHAT IS UNDER TEST. main.lua's `onObjectDrop(player_color, obj)` receives
-- the colour of the seat that let go of the object. S35 Stage D fix round F2
-- added `_drop_owner_ok(d, player_color)` -- the mirror of ui.lua's
-- `_prompt_owner_ok`, the predicate every HUD click channel shares -- and
-- applied it to ONE door: the free-position target marker. The anchored
-- spell-position door, the granted-move door, the active unit's own
-- move / shift / charge / Teleport door and the deploy placement door stayed
-- colour-blind: whoever dropped the standee resolved the decision for the
-- seat that owed the answer (register row B-7).
--
-- THE CONTRACT (unchanged from F2): the gate falls OPEN in hot seat (the
-- project default), for an owner with no configured colour, and for an owner
-- whose colour nobody occupies -- so the ordinary table is byte-identical.
-- Only when a real human is seated at the owner's colour does the dropping
-- colour have to match. A wrong-seat drop is IGNORED, not refused into the
-- flow: the decision survives for the seat that owes it, the standee goes
-- home, and one amber line names the owed seat.
--
-- Every door is driven through the real global handler with a duck-typed
-- standee, the way s30 / s34 / s35 drive their doors. The predicate itself is
-- a main.lua local, so its arms are pinned here through the active-unit
-- door (the door a wrong seat can do the most damage with: it commits a MOVE).
--
-- The RIGHT-seat examples are counterweights: they pass with no gate at all
-- and bite only on OVER-gating (a colour not threaded through, a gate that
-- refuses the owner). The wrong-seat examples are the ones a missing gate
-- turns red. The world-space unit buttons (onUnitActivateClick /
-- onUnitTargetClick), the third physical channel, are gated the same way
-- (S70 review N-5) and pinned at the end.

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
require("phases")
require("bidding")
require("bridge")
require("terrain")
require("placement")
require("ui")
-- Stub Setup before main loads (main.lua calls Setup.init_ui).
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S70 the standee drop seat gate (B-7)", function()
    ---Every printToAll message, in order.
    local said
    ---Every UI_Decision.resolve payload, in order.
    local resolved
    ---Every UI_Decision.show_place_confirm call, in order.
    local confirms

    ---Install a Player table where exactly `seated_colors` are occupied.
    ---@param seated_colors string[]
    local function seat(seated_colors)
        local set = {}
        for _, c in ipairs(seated_colors) do
            set[c] = true
        end
        local players = {}
        for _, c in ipairs({ "Red", "Blue", "White", "Green", "Grey" }) do
            players[c] = { color = c, seated = set[c] == true }
        end
        _G.Player = players
        _G.getSeatedPlayers = function()
            return seated_colors
        end
    end

    ---A duck-typed standee at (9, 1, 9) that records every setPositionSmooth.
    ---@param guid string
    ---@param name string|nil
    ---@return table obj
    ---@return table smooth every destination handed to setPositionSmooth
    local function standee(guid, name)
        local smooth = {}
        local obj = _tts_mock.make_object({
            guid = guid,
            type = "Generic",
            getPosition = function()
                return { x = 9, y = 1, z = 9 }
            end,
        })
        obj.getName = function()
            return name or ""
        end
        obj.setPositionSmooth = function(pos)
            table.insert(smooth, pos)
        end
        return obj, smooth
    end

    ---How many chat lines contain `needle` (plain find).
    ---@param needle string
    ---@return integer
    local function count(needle)
        local n = 0
        for _, msg in ipairs(said) do
            if type(msg) == "string" and msg:find(needle, 1, true) then
                n = n + 1
            end
        end
        return n
    end

    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Terrain.reset()
        Placement.reset()
        State.placement.stage = "done"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Phases._action_mode = nil
        Phases._pending_position_skill = nil
        Phases._pending_position_spell = nil
        said, resolved, confirms = {}, {}, {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        -- S193 (online fix 2.4): online, a door's refusal line goes to the acting
        -- seat only (Bridge.tell -> printToColor); it is still one line said.
        _G.printToColor = function(msg)
            table.insert(said, msg)
        end
        UI_Decision.resolve = function(payload)
            table.insert(resolved, payload)
        end
        -- Online play, both colours occupied: the one configuration in
        -- which the gate can bite.
        seat({ "Red", "Blue" })
        State.set_hot_seat(false)
    end)

    after_each(function()
        State.set_hot_seat(true)
    end)

    -- ------------------------------------------------------------------
    -- Fixtures, one per door.
    -- ------------------------------------------------------------------

    ---Red's activated unit at its action menu.
    ---@return string uid
    local function active_menu()
        local uid = State.add_test_unit({ guid = "red_active", owner = "player1", position = { 3, 1, 3 } })
        State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
        State.pending_decision = { type = "action_choose_action", player_key = "player1" }
        return uid
    end

    describe("the active unit's own move door", function()
        it("IGNORES a wrong-seat drop: no move, the standee goes home, one amber line names the owed seat", function()
            local uid = active_menu()
            local obj, smooth = standee("red_active")

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #resolved, "a wrong-seat drag must not commit a move")
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, #smooth, "the standee is sent home")
            assert.are.same(State.units[uid].position, smooth[1])
            assert.are.equal(1, count("Red's to move"), "saw: " .. table.concat(said, " | "))
        end)

        it("still resolves the move for the right seat", function()
            active_menu()
            local obj, smooth = standee("red_active")

            onObjectDrop("Red", obj)

            assert.are.equal(1, #resolved)
            assert.are.equal("move", resolved[1].action)
            assert.are.same({ 9, 1, 9 }, resolved[1].destination)
            assert.are.equal(0, #smooth)
            assert.are.equal(0, #said, "saw: " .. table.concat(said, " | "))
        end)

        -- The predicate's three fall-open arms, each one on its own.
        it("falls OPEN in hot seat: one human answers for both seats", function()
            active_menu()
            State.set_hot_seat(true)
            local obj = standee("red_active")

            onObjectDrop("Blue", obj)

            assert.are.equal(1, #resolved)
            assert.are.equal(0, #said)
        end)

        -- Mutation-EQUIVALENT by construction (review I-1): with no colour the
        -- unseated arm reads Player[nil] and falls open too, so deleting this
        -- arm cannot go red. Kept as the documented contract, not as cover.
        it("falls OPEN for an owner with no configured colour", function()
            active_menu()
            State.players.player1.color = nil
            local obj = standee("red_active")

            onObjectDrop("Blue", obj)

            assert.are.equal(1, #resolved)
            assert.are.equal(0, #said)
        end)

        it("falls OPEN when nobody occupies the owner's colour (the bot / disconnect shape)", function()
            active_menu()
            seat({ "Blue" })
            local obj = standee("red_active")

            onObjectDrop("Blue", obj)

            assert.are.equal(1, #resolved)
            assert.are.equal(0, #said)
        end)
    end)

    describe("the Teleport position door (skill_pick_position)", function()
        local function teleport_pick()
            local uid = active_menu()
            Phases._action_mode = "skill_pick_position"
            Phases._pending_position_skill = { unit_id = uid, skill_name = "Teleport" }
            State.pending_decision = { type = "action_select_skill_position", player_key = "player1" }
            return uid
        end

        it("ignores a wrong-seat drop and keeps the pick pending", function()
            local uid = teleport_pick()
            local obj, smooth = standee("red_active")

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #resolved)
            assert.are.equal("action_select_skill_position", State.pending_decision.type)
            assert.are.equal(1, #smooth)
            assert.are.same(State.units[uid].position, smooth[1])
            assert.are.equal(1, count("Red's to move"), "saw: " .. table.concat(said, " | "))
        end)

        it("resolves the destination for the right seat", function()
            teleport_pick()
            local obj = standee("red_active")

            onObjectDrop("Red", obj)

            assert.are.equal(1, #resolved)
            assert.are.same({ 9, 1, 9 }, resolved[1].destination)
            assert.are.equal(0, #said)
        end)
    end)

    describe("the granted-move door", function()
        local function granted()
            local active = State.add_test_unit({ guid = "red_leader", owner = "player1", position = { 0, 1, 0 } })
            local ally = State.add_test_unit({ guid = "red_ally", owner = "player1", position = { 4, 1, 4 } })
            State.current_activation = { unit_id = active, player_key = "player1", ap = 1 }
            Phases._action_mode = "granted_move"
            State.pending_decision = {
                type = "action_granted_move",
                player_key = "player1",
                context = { unit_id = ally },
            }
            return ally
        end

        it("ignores a wrong-seat drop of the granted ally", function()
            local ally = granted()
            local obj, smooth = standee("red_ally")

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #resolved)
            assert.are.equal("action_granted_move", State.pending_decision.type)
            assert.are.equal(1, #smooth)
            assert.are.same(State.units[ally].position, smooth[1])
            assert.are.equal(1, count("Red's to move"), "saw: " .. table.concat(said, " | "))
        end)

        it("resolves the granted move for the right seat", function()
            granted()
            local obj = standee("red_ally")

            onObjectDrop("Red", obj)

            assert.are.equal(1, #resolved)
            assert.are.same({ 9, 1, 9 }, resolved[1].destination)
            assert.are.equal(0, #said)
        end)

        -- Review I-4: the other two decision shapes the granted drag serves.
        it("ignores a wrong-seat drop under the granted-AP move sub-action (action_granted_ap_choose)", function()
            local ally = granted()
            Phases._action_mode = "granted_ap_move"
            State.pending_decision = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = { unit_id = ally },
            }
            local obj, smooth = standee("red_ally")

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #resolved)
            assert.are.equal("action_granted_ap_choose", State.pending_decision.type)
            assert.are.equal(1, #smooth)
            assert.are.equal(1, count("Red's to move"), "saw: " .. table.concat(said, " | "))
        end)

        it("ignores a wrong-seat drop under the attack-or-move choice (action_granted_choose)", function()
            local ally = granted()
            State.pending_decision = {
                type = "action_granted_choose",
                player_key = "player1",
                context = { unit_id = ally },
            }
            local obj, smooth = standee("red_ally")

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #resolved)
            assert.are.equal("action_granted_choose", State.pending_decision.type)
            assert.are.equal(1, #smooth)
            assert.are.equal(1, count("Red's to move"), "saw: " .. table.concat(said, " | "))
        end)
    end)

    describe("the anchored spell-position door (a reaction: the RESPONDER owns it)", function()
        local function anchored()
            local active = State.add_test_unit({ guid = "red_caster", owner = "player1", position = { 0, 1, 0 } })
            local anchor = State.add_test_unit({ guid = "blue_anchor", owner = "player2", position = { -4, 1, -4 } })
            State.current_activation = { unit_id = active, player_key = "player1", ap = 2 }
            Phases._action_mode = "spell_pick_position"
            Phases._pending_position_spell = { unit_id = anchor }
            State.pending_decision = { type = "action_select_spell_slot_position", player_key = "player2" }
            return anchor
        end

        it("ignores the ACTIVE player's drag of the responder's anchor", function()
            local anchor = anchored()
            local obj, smooth = standee("blue_anchor")

            onObjectDrop("Red", obj)

            assert.are.equal(0, #resolved)
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal(1, #smooth)
            assert.are.same(State.units[anchor].position, smooth[1])
            assert.are.equal(1, count("Blue's to move"), "saw: " .. table.concat(said, " | "))
        end)

        it("resolves the slot for the responder", function()
            anchored()
            local obj = standee("blue_anchor")

            onObjectDrop("Blue", obj)

            assert.are.equal(1, #resolved)
            assert.are.same({ 9, 1, 9 }, resolved[1].destination)
            assert.are.equal(0, #said)
        end)

        -- Review N-2: the gate sits before the per-door unit checks, so the
        -- ACTIVE player's own unit reaches it while the opponent owes the
        -- slot. That drag was a silent snap-back before the gate and must stay
        -- one -- "That unit is Blue's to move" would be false.
        it("stays SILENT for a standee the live door would not accept (the active player's own unit)", function()
            anchored()
            local active = "red_caster"
            local obj, smooth = standee("red_caster")

            onObjectDrop("Red", obj)

            assert.are.equal(0, #resolved)
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            assert.are.equal(1, #smooth, "snapped back")
            assert.are.same(State.units[Bridge.find_unit_by_guid(active)].position, smooth[1])
            assert.are.equal(0, #said, "no line about whose unit it is; saw: " .. table.concat(said, " | "))
        end)
    end)

    describe("the deploy placement door", function()
        local function placing()
            State.current_phase = "deploy"
            State.deploy_state = { staged = { player1 = { { card_name = "Sigrith Andravos" } }, player2 = {} } }
            State.pending_decision = { type = "deploy_place", player_key = "player1" }
            UI_Decision.is_place_confirm_active = function()
                return false
            end
            UI_Decision.show_place_confirm = function(pk, idx, card_name, obj)
                table.insert(confirms, { pk = pk, idx = idx, card_name = card_name, obj = obj })
            end
        end

        it("ignores a wrong-seat drop: no place-confirm, the standee snaps back to where it was picked up", function()
            placing()
            local obj, smooth = standee("sig_standee", "Sigrith Andravos")
            -- The snap-back reads the pickup cache, so pick it up first.
            obj.getPosition = function()
                return { x = -20, y = 1, z = -20 }
            end
            onObjectPickUp("Blue", obj)
            obj.getPosition = function()
                return { x = 9, y = 1, z = 9 }
            end

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #confirms, "a wrong-seat drag must not open the place-confirm")
            assert.are.equal("deploy_place", State.pending_decision.type)
            assert.are.equal(1, #smooth, "the standee snaps back")
            assert.are.equal(-20, smooth[1].x or smooth[1][1])
            assert.are.equal(1, count("Red's to place"), "saw: " .. table.concat(said, " | "))
        end)

        it("opens the place-confirm for the right seat", function()
            placing()
            local obj, smooth = standee("sig_standee", "Sigrith Andravos")

            onObjectDrop("Red", obj)

            assert.are.equal(1, #confirms)
            assert.are.equal("player1", confirms[1].pk)
            assert.are.equal(1, confirms[1].idx)
            assert.are.equal(0, #smooth)
            assert.are.equal(0, #said, "saw: " .. table.concat(said, " | "))
        end)

        -- Review N-1: the handler is reached for EVERY non-Card drop. Only a
        -- drop that would have DONE something is gated; the waiting seat's own
        -- deck, dice and tokens keep their old paths.
        it("leaves a wrong-seat drop of a NAMELESS non-standee object alone (silent, no snap)", function()
            placing()
            local obj, smooth = standee("blue_deck", "")
            obj.type = "Deck"

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #confirms)
            assert.are.equal(0, #smooth, "not snapped")
            assert.are.equal(0, #said, "silent; saw: " .. table.concat(said, " | "))
        end)

        it("ignores a wrong-seat re-drop of the IN-CONFIRM standee (Confirm would read its position)", function()
            placing()
            UI_Decision.is_place_confirm_active = function()
                return true
            end
            UI_Decision.get_place_confirm = function()
                return {
                    player_key = "player1",
                    staged_idx = 1,
                    card_name = "Sigrith Andravos",
                    standee_guid = "sig_standee",
                }
            end
            local obj, smooth = standee("sig_standee", "Sigrith Andravos")
            onObjectPickUp("Blue", obj)

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #confirms)
            assert.are.equal(1, #smooth, "snapped back to the pickup point")
            assert.are.equal(1, count("Red's to place"), "saw: " .. table.concat(said, " | "))
        end)

        it("leaves the right seat's re-drop of the in-confirm standee alone (it refines the position)", function()
            placing()
            UI_Decision.is_place_confirm_active = function()
                return true
            end
            UI_Decision.get_place_confirm = function()
                return {
                    player_key = "player1",
                    staged_idx = 1,
                    card_name = "Sigrith Andravos",
                    standee_guid = "sig_standee",
                }
            end
            local obj, smooth = standee("sig_standee", "Sigrith Andravos")
            onObjectPickUp("Red", obj)

            onObjectDrop("Red", obj)

            assert.are.equal(0, #confirms, "no second confirm")
            assert.are.equal(0, #smooth, "not snapped")
            assert.are.equal(0, #said)
        end)

        it("leaves a wrong-seat drop of some OTHER object during the place-confirm alone", function()
            placing()
            UI_Decision.is_place_confirm_active = function()
                return true
            end
            UI_Decision.get_place_confirm = function()
                return {
                    player_key = "player1",
                    staged_idx = 1,
                    card_name = "Sigrith Andravos",
                    standee_guid = "sig_standee",
                }
            end
            local obj, smooth = standee("blue_token", "Some Token")
            onObjectPickUp("Blue", obj)

            onObjectDrop("Blue", obj)

            assert.are.equal(0, #smooth)
            assert.are.equal(0, #said, "silent; saw: " .. table.concat(said, " | "))
        end)
    end)

    describe("the world-space unit buttons (review N-5)", function()
        it("onUnitActivateClick ignores a wrong-seat click silently", function()
            local uid = State.add_test_unit({ guid = "red_pick", owner = "player1", position = { 1, 1, 1 } })
            State.pending_decision = { type = "action_select_unit", player_key = "player1" }
            local obj = standee("red_pick")

            onUnitActivateClick(obj, "Blue", false)

            assert.are.equal(0, #resolved, "the opponent must not pick Red's activation")
            assert.are.equal("action_select_unit", State.pending_decision.type)
            assert.are.equal(0, #said, "silent, as the HUD's click channel is; saw: " .. table.concat(said, " | "))
            assert.is_not_nil(uid)
        end)

        it("onUnitActivateClick still resolves for the right seat", function()
            local uid = State.add_test_unit({ guid = "red_pick", owner = "player1", position = { 1, 1, 1 } })
            State.pending_decision = { type = "action_select_unit", player_key = "player1" }

            onUnitActivateClick(standee("red_pick"), "Red", false)

            assert.are.equal(1, #resolved)
            assert.are.equal(uid, resolved[1].unit_id)
        end)

        it("onUnitTargetClick ignores a wrong-seat click on an attack target silently", function()
            active_menu()
            State.add_test_unit({ guid = "blue_target", owner = "player2", position = { 5, 1, 3 } })
            Bridge._unit_buttons = {}

            onUnitTargetClick(standee("blue_target"), "Blue", false)

            assert.are.equal(0, #resolved, "the opponent must not declare Red's attack")
            assert.are.equal("action_choose_action", State.pending_decision.type)
            assert.are.equal(0, #said)
        end)

        it("onUnitTargetClick still declares the attack for the right seat", function()
            active_menu()
            local target = State.add_test_unit({ guid = "blue_target", owner = "player2", position = { 5, 1, 3 } })
            Bridge._unit_buttons = {}

            onUnitTargetClick(standee("blue_target"), "Red", false)

            assert.are.equal(1, #resolved)
            assert.are.equal("attack", resolved[1].action)
            assert.are.equal(target, resolved[1].target_id)
        end)

        it("onUnitTargetClick falls OPEN in hot seat", function()
            active_menu()
            State.add_test_unit({ guid = "blue_target", owner = "player2", position = { 5, 1, 3 } })
            Bridge._unit_buttons = {}
            State.set_hot_seat(true)

            onUnitTargetClick(standee("blue_target"), "Blue", false)

            assert.are.equal(1, #resolved)
        end)
    end)
end)
