-- S193 review fixes, stage F1 (main.lua, combat.lua, placement.lua).
--
--   R-S2  dice tamper: once the owner's roll is armed, the other seat must not
--         be able to decide it -- a non-owner pickup of the tumbling die
--         cancels the settle (the owner rolls again), a non-owner's number
--         typed on an engine die is refused, and a non-owner's refused roll
--         cancels an in-flight settle too.
--   R-D2  Combat._die_roller_ok and Placement._online_seat_refuses delegate to
--         Bridge.seat_ok (placement keeps its bot arm).
--   R-S3  the Charge/Shift toggles belong to the ACTIVE UNIT's owner
--         (State.current_activation has no player_key).
--   R-S6  the card doors refuse a card dropped by a colour that is not its
--         owner's seat.
--   R-RG1 the other seat's drop of the standee being place-confirmed snaps it
--         back to the confirm spot, not to the tray.
--   R-H2a a dragged spell is not revealed before the cast is accepted.
--   R-H6  the lines to the active seat during the quiet-point window name no
--         swift.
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

describe("S193 F1 review fixes", function()
    local said, told, resolved, seated, polls
    local saved = {}

    local function seat(colors)
        seated = {}
        for _, c in ipairs(colors) do
            seated[c] = true
        end
        local players = {}
        for _, c in ipairs({ "Red", "Blue", "White" }) do
            players[c] = {
                color = c,
                seated = seated[c] == true,
                getHandObjects = function()
                    return {}
                end,
            }
        end
        _G.Player = players
    end

    local function told_to(color, needle)
        for _, t in ipairs(told) do
            if t.color == color and (not needle or t.msg:find(needle, 1, true)) then
                return true
            end
        end
        return false
    end

    local function any_line(needle)
        for _, m in ipairs(said) do
            if m:find(needle, 1, true) then
                return true
            end
        end
        for _, t in ipairs(told) do
            if t.msg:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    local function obj(guid, otype, pos)
        local o = _tts_mock.make_object({ guid = guid, type = otype or "Generic" })
        o.pos = pos or { x = 0, y = 1, z = 0 }
        o.getPosition = function()
            return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
        end
        o.getRotation = function()
            return { x = 0, y = 0, z = 0 }
        end
        o.setPositionSmooth = function(p)
            o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        o.setRotationSmooth = function() end
        return o
    end

    local function card(guid, name)
        local c = obj(guid, "Card")
        c.getName = function()
            return name
        end
        return c
    end

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Combat.reset()
        Placement.reset()
        State.placement.stage = "done"
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Phases._action_mode = nil
        said, told, resolved, polls = {}, {}, {}, {}
        saved = {
            seat_ok = Bridge.seat_ok,
            reveal_card = Bridge.reveal_card,
            move_card_to_hand = Bridge.move_card_to_hand,
            capture_spell_drop = Bridge.capture_spell_drop,
            return_standee_to_origin = Bridge.return_standee_to_origin,
            is_standee_object = Bridge.is_standee_object,
            standee_tray_owner = Bridge.standee_tray_owner,
            is_bot = State.is_bot,
        }
        _G.printToAll = function(msg)
            table.insert(said, tostring(msg))
        end
        _G.printToColor = function(msg, color)
            table.insert(told, { color = color, msg = tostring(msg) })
        end
        _G.Wait.condition = function(run, cond)
            table.insert(polls, { run = run, cond = cond })
        end
        UI_Decision.resolve = function(payload)
            table.insert(resolved, payload)
        end
        UI_Decision.show = function() end
        Bridge._render_overlays = function() end
        Bridge.move_card_to_hand = function()
            return true
        end
        Bridge.capture_spell_drop = function() end
        seat({ "Red", "Blue" })
        State.set_hot_seat(false)
    end)

    after_each(function()
        for k, v in pairs(saved) do
            if k == "is_bot" then
                State.is_bot = v
            else
                Bridge[k] = v
            end
        end
        Combat._roll_waiters = {}
        State.set_hot_seat(true)
    end)

    -- ------------------------------------------------------------------
    -- R-S2: dice tamper
    -- ------------------------------------------------------------------
    describe("R-S2 dice tamper", function()
        local waited, die

        local function red_die()
            local d = obj("die_red", "Dice")
            d.name = "Die_20"
            d.resting = false
            d.value = 5
            d.getColorTint = function()
                return { r = 1, g = 0, b = 0 }
            end
            d.getValue = function()
                return d.value
            end
            d.isDestroyed = function()
                return false
            end
            return d
        end

        ---Let every live poll run the way TTS does once the die rests.
        local function rest(value)
            die.resting = true
            die.value = value
            local live = polls
            polls = {}
            for _, p in ipairs(live) do
                if p.cond() then
                    p.run()
                end
            end
        end

        before_each(function()
            waited = {}
            die = red_die()
            Combat._roll_waiters = {
                player1 = function(v)
                    Combat._roll_waiters.player1 = nil
                    table.insert(waited, v)
                end,
            }
        end)

        it("Blue picking up Red's tumbling die cancels the settle; Red rolls again", function()
            onObjectRandomize(die, "Red")
            onObjectPickUp("Blue", die)
            rest(20)
            assert.are.same({}, waited, "Blue's placed face must not be Red's roll")
            assert.is_not_nil(Combat._roll_waiters.player1, "Red's roll is still awaited")
            assert.is_true(told_to("Blue", "Red"), "Blue is told whose die it is")
            assert.is_true(told_to("Red", "roll"), "Red is told to roll again")
            assert.are.equal(0, #said)
            -- Red's fresh roll is taken.
            die.resting = false
            onObjectRandomize(die, "Red")
            rest(8)
            assert.are.same({ 8 }, waited)
        end)

        it("Blue's refused roll of Red's tumbling die cancels the in-flight settle", function()
            onObjectRandomize(die, "Red")
            onObjectRandomize(die, "Blue")
            rest(20)
            assert.are.same({}, waited)
            assert.is_not_nil(Combat._roll_waiters.player1)
        end)

        it("a number typed by Blue on Red's die is refused and cancels the settle", function()
            onObjectRandomize(die, "Red")
            assert.is_true(onObjectNumberTyped(die, "Blue", 20) == true, "TTS default (set the face) is blocked")
            rest(20)
            assert.are.same({}, waited)
            assert.is_true(told_to("Blue", "Red"))
        end)

        it("a number typed by Blue on Red's die is refused even with no roll armed", function()
            Combat._roll_waiters = {}
            assert.is_true(onObjectNumberTyped(die, "Blue", 20) == true)
        end)

        it("Red typing on Red's own die keeps TTS's default", function()
            assert.is_nil((onObjectNumberTyped(die, "Red", 20)))
        end)

        it("a number typed on something that is not an engine die keeps the default", function()
            assert.is_nil((onObjectNumberTyped(obj("tok"), "Blue", 3)))
        end)

        it("Red picking up Red's own die leaves the settle alone", function()
            onObjectRandomize(die, "Red")
            onObjectPickUp("Red", die)
            rest(13)
            assert.are.same({ 13 }, waited)
        end)

        it("Blue picking up Red's die with no roll armed changes nothing and says nothing", function()
            Combat._roll_waiters = {}
            onObjectPickUp("Blue", die)
            assert.are.equal(0, #told)
            assert.are.equal(0, #said)
        end)

        it("hot seat: Blue's pickup and typing change nothing", function()
            State.set_hot_seat(true)
            onObjectRandomize(die, "Red")
            onObjectPickUp("Blue", die)
            assert.is_nil((onObjectNumberTyped(die, "Blue", 20)))
            rest(17)
            assert.are.same({ 17 }, waited)
        end)

        it("a nil-colour pickup (scripted) leaves the settle alone", function()
            onObjectRandomize(die, "Red")
            onObjectPickUp(nil, die)
            rest(4)
            assert.are.same({ 4 }, waited)
        end)

        it("falls open when Red's colour is unseated (bot seat, disconnect)", function()
            seat({ "Blue" })
            onObjectRandomize(die, "Red")
            onObjectPickUp("Blue", die)
            assert.is_nil((onObjectNumberTyped(die, "Blue", 20)))
            rest(6)
            assert.are.same({ 6 }, waited)
        end)
    end)

    -- ------------------------------------------------------------------
    -- R-D2: one predicate
    -- ------------------------------------------------------------------
    describe("R-D2 the die and placement gates delegate to Bridge.seat_ok", function()
        local calls
        before_each(function()
            calls = {}
            -- Refuses even the owner's own colour: only a delegating gate can
            -- refuse Red on Red's die / Red's placement turn.
            Bridge.seat_ok = function(color, owner)
                table.insert(calls, { color = color, owner = owner })
                return false, "Purple"
            end
        end)

        it("Combat._die_roller_ok asks Bridge.seat_ok with the roller and the die's seat", function()
            local ok, owner_color = Combat._die_roller_ok("player1", "Red")
            assert.is_false(ok)
            assert.are.equal("Purple", owner_color)
            assert.are.same({ { color = "Red", owner = "player1" } }, calls)
        end)

        it("Placement._online_seat_refuses asks Bridge.seat_ok with the dropper and the turn seat", function()
            State.placement.turn = 2
            local refuse, turn_color = Placement._online_seat_refuses("Blue")
            assert.is_true(refuse)
            assert.are.equal("Purple", turn_color)
            assert.are.same({ { color = "Blue", owner = "player2" } }, calls)
        end)

        it("Placement keeps its bot arm in front (a bot turn is the S85 gate's)", function()
            State.placement.turn = 2
            State.is_bot = function(pk)
                return pk == "player2"
            end
            assert.is_false((Placement._online_seat_refuses("Red")))
            assert.are.same({}, calls)
        end)

        it("Placement still lets a nil colour through without asking", function()
            assert.is_false((Placement._online_seat_refuses(nil)))
        end)
    end)

    -- ------------------------------------------------------------------
    -- R-S3: Charge/Shift toggles belong to the active unit's owner
    -- ------------------------------------------------------------------
    describe("R-S3 Charge/Shift toggle seat", function()
        local function activate_red()
            State.current_phase = "action"
            local uid = State.add_test_unit({ guid = "act", owner = "player1" })
            -- The real shape (actions.lua start_activation): no player_key.
            State.current_activation = { unit_id = uid, ap = 2 }
            UI_Decision.granted_mode_click = function()
                return false
            end
            return uid
        end

        it("no pending decision: Blue cannot toggle Red's active unit", function()
            activate_red()
            State.pending_decision = nil
            onToggleChargeMode({ color = "Blue" })
            assert.is_nil(Phases._action_mode)
            assert.is_true(told_to("Blue", "Red"))
        end)

        it("an opponent-owned prompt mid-activation: Blue is refused, Red toggles", function()
            activate_red()
            State.pending_decision = { type = "swift_reaction", player_key = "player2", context = {} }
            onToggleShiftMode({ color = "Blue" })
            assert.is_nil(Phases._action_mode, "the prompt's owner is not the unit's owner")
            onToggleShiftMode({ color = "Red" })
            assert.are.equal("shift", Phases._action_mode)
        end)

        it("Red's own action prompt: Red toggles Charge", function()
            activate_red()
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            onToggleChargeMode({ color = "Red" })
            assert.are.equal("charge", Phases._action_mode)
        end)
    end)

    -- ------------------------------------------------------------------
    -- R-S6: card doors check the dropping colour against the card's seat
    -- ------------------------------------------------------------------
    describe("R-S6 card doors", function()
        before_each(function()
            State.players.player1.hand = { "Unmake", "Akhenzan Shieldmage" }
            State.players.player2.hand = { "Arcane Mirroring" }
            Bridge._card_owners["c1"] = "player1"
            Bridge._card_owners["u1"] = "player1"
            Bridge._card_owners["c2"] = "player2"
        end)

        it("action: Blue dropping Red's spell on Red's prompt does not cast it", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            onObjectDrop("Blue", card("c1", "Unmake"))
            assert.are.equal(0, #resolved)
            assert.is_true(told_to("Blue", "Not your card"))
        end)

        it("action: Red's own drop casts; hot seat and nil colour unchanged", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            onObjectDrop("Red", card("c1", "Unmake"))
            onObjectDrop(nil, card("c1", "Unmake"))
            State.set_hot_seat(true)
            onObjectDrop("Blue", card("c1", "Unmake"))
            assert.are.equal(3, #resolved)
        end)

        it("proactive window: Red dropping Blue's offered swift does not cast it", function()
            State.current_phase = "action"
            State.pending_decision = {
                type = "proactive_swift_window",
                player_key = "player2",
                context = { available_swifts = { "Arcane Mirroring" } },
            }
            onObjectDrop("Red", card("c2", "Arcane Mirroring"))
            assert.are.equal(0, #resolved)
            onObjectDrop("Blue", card("c2", "Arcane Mirroring"))
            assert.are.equal(1, #resolved)
        end)

        it("swift_reaction: Red dropping Blue's offered swift does not answer it", function()
            State.current_phase = "action"
            State.pending_decision = {
                type = "swift_reaction",
                player_key = "player2",
                context = { available_swifts = { "Arcane Mirroring" } },
            }
            onObjectDrop("Red", card("c2", "Arcane Mirroring"))
            assert.are.equal(0, #resolved)
            assert.is_true(told_to("Red", "Not your card"))
            onObjectDrop("Blue", card("c2", "Arcane Mirroring"))
            assert.are.equal(1, #resolved)
        end)

        it("deploy: Blue dropping Red's unit card opens no deploy confirm", function()
            local shown = 0
            UI_Decision.show_deploy_confirm = function()
                shown = shown + 1
            end
            State.current_phase = "deploy"
            State.players.player1.echo = 99
            State.pending_decision = { type = "deploy_select", player_key = "player1" }
            onObjectDrop("Blue", card("u1", "Akhenzan Shieldmage"))
            assert.are.equal(0, shown)
            assert.is_true(told_to("Blue", "Not your card"))
            onObjectDrop("Red", card("u1", "Akhenzan Shieldmage"))
            assert.are.equal(1, shown)
        end)

        it("deploy equip: Blue dropping Red's attachment does not start Red's equip", function()
            local equips = 0
            local saved_equip = Phases._deploy_equip_drop
            Phases._deploy_equip_drop = function()
                equips = equips + 1
            end
            State.players.player1.hand = { "Amulet of Vigor" }
            Bridge._card_owners["a1"] = "player1"
            State.current_phase = "deploy"
            State.pending_decision = { type = "deploy_equip_select", player_key = "player1" }
            onObjectDrop("Blue", card("a1", "Amulet of Vigor"))
            local refused = equips
            onObjectDrop("Red", card("a1", "Amulet of Vigor"))
            Phases._deploy_equip_drop = saved_equip
            assert.are.equal(0, refused)
            assert.is_true(told_to("Blue", "Not your card"))
            assert.are.equal(1, equips)
        end)
    end)

    -- ------------------------------------------------------------------
    -- R-RG1: the in-confirm standee goes back to the confirm spot
    -- ------------------------------------------------------------------
    describe("R-RG1 place confirm", function()
        it("Blue's drop of Red's in-confirm standee snaps it back to the confirm spot", function()
            local to_tray = 0
            Bridge.return_standee_to_origin = function()
                to_tray = to_tray + 1
            end
            Bridge.is_standee_object = function()
                return true
            end
            Bridge.standee_tray_owner = function()
                return "player1"
            end
            State.current_phase = "deploy"
            State.deploy_state = { staged = { player1 = { { card_name = "Akhenzan Shieldmage" } } } }
            State.pending_decision = { type = "deploy_place", player_key = "player1" }
            UI_Decision.is_place_confirm_active = function()
                return true
            end
            UI_Decision.get_place_confirm = function()
                return { player_key = "player1", standee_guid = "st1" }
            end
            local st = obj("st1", "Generic", { x = 4, y = 1, z = -12 })
            onObjectPickUp("Blue", st)
            st.pos = { x = 9, y = 1, z = 9 }
            onObjectDrop("Blue", st)
            assert.are.equal(0, to_tray, "not sent to the tray")
            assert.are.same({ x = 4, y = 1, z = -12 }, st.pos, "back on the confirm spot")
            assert.is_true(told_to("Blue", "Red"))
        end)
    end)

    -- ------------------------------------------------------------------
    -- R-H2a: no reveal before the cast is accepted
    -- ------------------------------------------------------------------
    describe("R-H2a no early reveal", function()
        local reveals
        before_each(function()
            reveals = 0
            Bridge.reveal_card = function()
                reveals = reveals + 1
            end
            State.players.player1.hand = { "Unmake" }
            State.players.player2.hand = { "Arcane Mirroring" }
            Bridge._card_owners["c1"] = "player1"
            Bridge._card_owners["c2"] = "player2"
            State.current_phase = "action"
        end)

        it("the action-phase spell drop does not reveal the card itself", function()
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            onObjectDrop("Red", card("c1", "Unmake"))
            assert.are.equal(1, #resolved)
            assert.are.equal(0, reveals)
        end)

        it("the quiet-point window's drop does not reveal the card itself", function()
            State.pending_decision = {
                type = "proactive_swift_window",
                player_key = "player2",
                context = { available_swifts = { "Arcane Mirroring" } },
            }
            onObjectDrop("Blue", card("c2", "Arcane Mirroring"))
            assert.are.equal(1, #resolved)
            assert.are.equal(0, reveals)
        end)
    end)

    -- ------------------------------------------------------------------
    -- R-H6: the active seat is not told a swift is in play
    -- ------------------------------------------------------------------
    describe("R-H6 quiet-point window lines", function()
        before_each(function()
            State.current_phase = "action"
            State.pending_decision = {
                type = "proactive_swift_window",
                player_key = "player2",
                context = { available_swifts = { "Arcane Mirroring" } },
            }
        end)

        it("a standee drag by the active seat names no swift", function()
            local uid = State.add_test_unit({ guid = "red_u", owner = "player1", position = { 3, 1, 3 } })
            State.current_activation = { unit_id = uid, ap = 2 }
            onObjectDrop("Red", obj("red_u"))
            assert.is_true(told_to("Red", "Waiting for the other player"))
            assert.is_false(any_line("swift"))
        end)

        it("a card drop by the active seat names no swift", function()
            State.players.player1.hand = { "Unmake" }
            Bridge._card_owners["c1"] = "player1"
            onObjectDrop("Red", card("c1", "Unmake"))
            assert.are.equal(0, #resolved)
            assert.is_true(told_to("Red"))
            assert.is_false(any_line("swift"))
        end)
    end)
end)
