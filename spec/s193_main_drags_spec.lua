-- S193 stage S2B (online fix list 3.1 + 3.2): standees cannot be dragged
-- freely online.
--
-- WHAT IS UNDER TEST.
--   * 3.1 deploy: an UNREGISTERED tray standee (a unit model with a recorded
--     tray origin, Bridge.standee_tray_owner) let go by a seat during the
--     deploy phase goes home (Bridge.return_standee_to_origin) unless it is a
--     drop the placing door accepts: the placing seat's staged-name match
--     (opens the place-confirm) or its re-drop of the in-confirm standee.
--   * 3.2 table: during the action phase a REGISTERED standee that got past
--     the placement lock (the active unit, the granted ally, the slot anchor)
--     and is dropped while no decision, or a decision that takes no standee,
--     is pending goes back to its engine position (unit.position). It used to
--     stay where it fell.
--   * engine moves (push / pull / dislocate go through Bridge.move_unit) are
--     not drags: no onObjectDrop, the engine position follows the move, and a
--     later stray drag goes back to the NEW position.
--   * hot seat and a nil colour are unchanged throughout.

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

describe("S193 S2B 3.1 / 3.2: standee drags", function()
    local homed -- guids sent to Bridge.return_standee_to_origin
    local confirms
    local resolved

    local function seat(colors)
        local set = {}
        for _, c in ipairs(colors) do
            set[c] = true
        end
        local players = {}
        for _, c in ipairs({ "Red", "Blue" }) do
            players[c] = {
                color = c,
                seated = set[c] == true,
                getHandObjects = function()
                    return {}
                end,
            }
        end
        _G.Player = players
        _G.getSeatedPlayers = function()
            return colors
        end
    end

    ---A tray standee (a Figurine with a recorded tray origin on Red's side).
    local function tray_standee(guid, name, origin_x)
        local smooth = {}
        local obj = _tts_mock.make_object({ guid = guid, type = "Figurine" })
        obj.getName = function()
            return name
        end
        obj.getGMNotes = function()
            return string.format("origin:%.3f,1.100,-20.000", origin_x or 30)
        end
        obj.getPosition = function()
            return { x = 2, y = 1, z = 2 }
        end
        obj.setPositionSmooth = function(p)
            table.insert(smooth, p)
        end
        return obj, smooth
    end

    local function generic(guid, at, otype)
        local smooth = {}
        local obj = _tts_mock.make_object({ guid = guid, type = otype or "Generic" })
        obj.getPosition = function()
            return at or { x = 9, y = 1, z = 9 }
        end
        obj.setPositionSmooth = function(p)
            table.insert(smooth, p)
        end
        return obj, smooth
    end

    before_each(function()
        State.init()
        Events.reset()
        Placement.reset()
        State.placement.stage = "done"
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        Phases._action_mode = nil
        homed, confirms, resolved = {}, {}, {}
        _G.printToAll = function() end
        _G.printToColor = function() end
        Bridge.return_standee_to_origin = function(guid)
            table.insert(homed, guid)
            return true
        end
        UI_Decision.resolve = function(p)
            table.insert(resolved, p)
        end
        UI_Decision.is_place_confirm_active = function()
            return false
        end
        UI_Decision.get_place_confirm = function()
            return nil
        end
        UI_Decision.show_place_confirm = function(pk, idx, name)
            table.insert(confirms, { pk = pk, idx = idx, name = name })
        end
        seat({ "Red", "Blue" })
        State.set_hot_seat(false)
    end)

    after_each(function()
        State.set_hot_seat(true)
    end)

    -- ------------------------------------------------------------------
    -- 3.1
    -- ------------------------------------------------------------------
    describe("3.1 deploy: tray standees stay in the tray", function()
        local function deploying(dtype)
            State.current_phase = "deploy"
            State.deploy_state = { staged = { player1 = { { card_name = "Knight" } }, player2 = {} } }
            State.pending_decision = { type = dtype or "deploy_select", player_key = "player1" }
        end

        it("a tray standee dropped while staging (deploy_select) goes home", function()
            deploying("deploy_select")
            onObjectDrop("Red", tray_standee("k1", "Knight"))
            assert.are.same({ "k1" }, homed)
        end)

        it("a tray standee dropped with no decision pending goes home", function()
            deploying()
            State.pending_decision = nil
            onObjectDrop("Blue", tray_standee("k1", "Knight"))
            assert.are.same({ "k1" }, homed)
        end)

        it("a tray standee dropped during the equip step goes home", function()
            deploying("deploy_equip_select")
            onObjectDrop("Red", tray_standee("k1", "Knight"))
            assert.are.same({ "k1" }, homed)
        end)

        it("the placing seat's staged-name drop opens the place-confirm and stays", function()
            deploying("deploy_place")
            onObjectDrop("Red", tray_standee("k1", "Knight"))
            assert.are.equal(1, #confirms)
            assert.are.same({}, homed)
        end)

        it("the other seat's drop of that standee goes home to its tray origin", function()
            deploying("deploy_place")
            onObjectDrop("Blue", tray_standee("k1", "Knight"))
            assert.are.equal(0, #confirms)
            assert.are.same({ "k1" }, homed)
        end)

        it("a staged-name MISMATCH by the placing seat goes home to its tray origin", function()
            deploying("deploy_place")
            onObjectDrop("Red", tray_standee("p1", "Priest"))
            assert.are.equal(0, #confirms)
            assert.are.same({ "p1" }, homed)
        end)

        it("the placing seat's re-drop of the IN-CONFIRM standee stays (it refines the spot)", function()
            deploying("deploy_place")
            UI_Decision.is_place_confirm_active = function()
                return true
            end
            UI_Decision.get_place_confirm = function()
                return { player_key = "player1", staged_idx = 1, card_name = "Knight", standee_guid = "k1" }
            end
            onObjectDrop("Red", tray_standee("k1", "Knight"))
            assert.are.same({}, homed)
        end)

        it("during a place-confirm, ANOTHER tray standee goes home", function()
            deploying("deploy_place")
            UI_Decision.is_place_confirm_active = function()
                return true
            end
            UI_Decision.get_place_confirm = function()
                return { player_key = "player1", staged_idx = 1, card_name = "Knight", standee_guid = "k1" }
            end
            onObjectDrop("Red", tray_standee("k2", "Knight"))
            assert.are.same({ "k2" }, homed)
        end)

        it("an object with no tray origin (a token, a die) is left alone", function()
            deploying("deploy_select")
            local o = generic("token")
            onObjectDrop("Red", o)
            assert.are.same({}, homed)
        end)

        it("a named model with NO tray origin (never unpacked into a tray) is left alone", function()
            deploying("deploy_select")
            local o = tray_standee("m1", "Knight")
            o.getGMNotes = function()
                return ""
            end
            onObjectDrop("Red", o)
            assert.are.same({}, homed)
        end)

        it("a REGISTERED unit's standee is not homed to the tray (the placement lock owns it)", function()
            deploying("deploy_select")
            State.add_test_unit({ guid = "k1", owner = "player1", position = { 4, 1, 4 } })
            local o, smooth = tray_standee("k1", "Knight")
            onObjectDrop("Red", o)
            assert.are.same({}, homed)
            assert.are.same({ { 4, 1, 4 } }, smooth)
        end)

        it("hot seat: a tray standee dropped while staging stays (unchanged)", function()
            State.set_hot_seat(true)
            deploying("deploy_select")
            onObjectDrop("Red", tray_standee("k1", "Knight"))
            assert.are.same({}, homed)
        end)

        it("a nil colour: unchanged", function()
            deploying("deploy_select")
            onObjectDrop(nil, tray_standee("k1", "Knight"))
            assert.are.same({}, homed)
        end)
    end)

    -- ------------------------------------------------------------------
    -- 3.2
    -- ------------------------------------------------------------------
    describe("3.2 action phase: a stray drag of a registered standee goes back", function()
        local uid
        before_each(function()
            State.current_phase = "action"
            uid = State.add_test_unit({ guid = "act", owner = "player1", position = { 3, 1, 3 } })
            State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
        end)

        it("no decision pending: back to unit.position", function()
            State.pending_decision = nil
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.same({ { 3, 1, 3 } }, smooth)
            assert.are.equal(0, #resolved)
        end)

        it("a decision that takes no standee (die_roll): back to unit.position", function()
            State.pending_decision = { type = "die_roll", player_key = "player1" }
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.same({ { 3, 1, 3 } }, smooth)
            assert.are.equal(0, #resolved)
        end)

        it("the active unit's own move still resolves (the exemption is kept)", function()
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.equal(1, #resolved)
            assert.are.equal("move", resolved[1].action)
            assert.are.same({}, smooth)
        end)

        it("an unregistered object is still left alone", function()
            State.pending_decision = nil
            local o, smooth = generic("prop")
            onObjectDrop("Red", o)
            assert.are.same({}, smooth)
        end)

        -- Owner fix (2026-12-08): seen twice in a vs-bot game (State.hot_seat
        -- is true there) -- the active unit dragged while Stance's
        -- ability_choice was up stayed where it fell, lying on another unit.
        -- A coloured release of a registered standee now goes back in hot
        -- seat too; a nil-colour (scripted) drop is still left alone.
        it("hot seat: a coloured drop during a decision that takes no standee goes back", function()
            State.set_hot_seat(true)
            State.pending_decision = { type = "die_roll", player_key = "player1" }
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.same({ { 3, 1, 3 } }, smooth)
            assert.are.equal(0, #resolved)
        end)

        it("hot seat (vs bot): the active unit dragged during Stance's ability_choice goes back, told once", function()
            State.set_hot_seat(true)
            local told = {}
            Bridge.tell = function(color, msg)
                table.insert(told, { color = color, msg = msg })
            end
            State.pending_decision =
                { type = "ability_choice", player_key = "player1", context = { source = "Stance", options = {} } }
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.same({ { 3, 1, 3 } }, smooth)
            assert.are.same({ 3, 1, 3 }, State.units[uid].position, "the engine position is unchanged")
            assert.are.equal(0, #resolved)
            assert.are.equal(1, #told, "one line")
            assert.are.equal("Red", told[1].color)
            assert.is_truthy(told[1].msg:find("Finish the current prompt first", 1, true), told[1].msg)
        end)

        it("hot seat: a coloured drop with no decision pending goes back", function()
            State.set_hot_seat(true)
            State.pending_decision = nil
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.same({ { 3, 1, 3 } }, smooth)
        end)

        it("hot seat: the active unit's own move still resolves", function()
            State.set_hot_seat(true)
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.equal(1, #resolved)
            assert.are.same({}, smooth)
        end)

        ---Every line a drop prints, whichever channel it takes.
        local function capture_lines()
            local lines = {}
            Bridge.tell = function(_color, msg)
                table.insert(lines, msg)
            end
            _G.printToAll = function(msg)
                table.insert(lines, msg)
            end
            _G.printToColor = function(msg)
                table.insert(lines, msg)
            end
            return lines
        end

        -- Review round 3b, item 1: an engine d20 dropped during die_roll (or
        -- any other unregistered object: a prop, a token) reaches the "prompt
        -- takes no standee" branch. It gets neither a move nor the line.
        for _, hot in ipairs({ true, false }) do
            for _, dtype in ipairs({ "die_roll", "ability_choice" }) do
                for _, kind in ipairs({ "Dice", "Generic", "Tile" }) do
                    local what = (hot and "hot seat" or "online") .. ", " .. dtype .. ", a " .. kind
                    it(what .. ": an unregistered object gets no move and no line", function()
                        State.set_hot_seat(hot)
                        local lines = capture_lines()
                        State.pending_decision = { type = dtype, player_key = "player1", context = {} }
                        local o, smooth = generic("prop", nil, kind)
                        onObjectDrop("Red", o)
                        assert.are.same({}, smooth)
                        assert.are.same({}, lines, "no line for an unregistered object")
                        State.pending_decision = nil
                        onObjectDrop("Red", o)
                        assert.are.same({}, smooth)
                        assert.are.same({}, lines)
                    end)
                end
            end
        end

        -- Review round 3b, item 2: TTS fires pickup + drop for a plain
        -- left-click. A standee that did not leave its engine position is
        -- not a stray drag: no line, no needless smooth move -- in hot seat
        -- and online, with a prompt that takes no standee and with none.
        for _, hot in ipairs({ true, false }) do
            local where = hot and "hot seat" or "online"
            it(where .. ": a click on the active standee during a prompt: no line, no move", function()
                State.set_hot_seat(hot)
                local lines = capture_lines()
                State.pending_decision =
                    { type = "ability_choice", player_key = "player1", context = { source = "Stance", options = {} } }
                -- lifted by the pickup, a hair off in x / z
                local o, smooth = generic("act", { x = 3.02, y = 2.4, z = 2.97 })
                onObjectDrop("Red", o)
                assert.are.same({}, smooth)
                assert.are.same({}, lines)
                assert.are.equal(0, #resolved)
            end)

            it(where .. ": a click with no decision pending: no move", function()
                State.set_hot_seat(hot)
                local lines = capture_lines()
                State.pending_decision = nil
                local o, smooth = generic("act", { x = 3, y = 1, z = 3 })
                onObjectDrop("Red", o)
                assert.are.same({}, smooth)
                assert.are.same({}, lines)
            end)

            it(where .. ": a real drag during a prompt goes back, told once", function()
                State.set_hot_seat(hot)
                local lines = capture_lines()
                State.pending_decision = { type = "die_roll", player_key = "player1" }
                local o, smooth = generic("act", { x = 3.5, y = 1, z = 3 })
                onObjectDrop("Red", o)
                assert.are.same({ { 3, 1, 3 } }, smooth)
                assert.are.equal(1, #lines)
                assert.is_truthy(lines[1]:find("Finish the current prompt first", 1, true), lines[1])
            end)

            it(where .. ": a real drag with no decision pending goes back, silently", function()
                State.set_hot_seat(hot)
                local lines = capture_lines()
                State.pending_decision = nil
                local o, smooth = generic("act", { x = 3, y = 1, z = 2.5 })
                onObjectDrop("Red", o)
                assert.are.same({ { 3, 1, 3 } }, smooth)
                assert.are.same({}, lines)
            end)
        end

        it("a nil colour: unchanged", function()
            State.pending_decision = nil
            local o, smooth = generic("act")
            onObjectDrop(nil, o)
            assert.are.same({}, smooth)
        end)

        it("hot seat, a nil colour (a scripted drop): unchanged", function()
            State.set_hot_seat(true)
            State.pending_decision = { type = "ability_choice", player_key = "player1", context = {} }
            local o, smooth = generic("act")
            onObjectDrop(nil, o)
            assert.are.same({}, smooth)
            State.pending_decision = nil
            onObjectDrop(nil, o)
            assert.are.same({}, smooth)
        end)

        it("online: the decision branch says the same line", function()
            local told = {}
            Bridge.tell = function(color, msg)
                table.insert(told, { color = color, msg = msg })
            end
            State.pending_decision = { type = "die_roll", player_key = "player1" }
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.same({ { 3, 1, 3 } }, smooth)
            assert.are.equal(1, #told)
            assert.is_truthy(told[1].msg:find("Finish the current prompt first", 1, true), told[1].msg)
        end)

        it("an ENGINE move (push / pull / dislocate) is not a drag and moves the snap-back target", function()
            State.pending_decision = { type = "die_roll", player_key = "player1" }
            local along = {}
            Bridge.move_standee_along = function(guid, pos)
                table.insert(along, { guid = guid, pos = pos })
            end
            local drops = 0
            local real_drop = onObjectDrop
            _G.onObjectDrop = function(...)
                drops = drops + 1
                return real_drop(...)
            end

            Bridge.move_unit(uid, { 6, 1, 6 })

            _G.onObjectDrop = real_drop
            assert.are.equal(0, drops, "an engine move never goes through the drop door")
            assert.are.same({ 6, 1, 6 }, State.units[uid].position)
            assert.are.equal(1, #along)
            assert.are.equal(6, along[1].pos.x)

            -- A later stray drag goes back to where the ENGINE put it.
            local o, smooth = generic("act")
            onObjectDrop("Red", o)
            assert.are.same({ { 6, 1, 6 } }, smooth)
        end)
    end)
end)
