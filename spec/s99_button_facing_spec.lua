-- S99 F2 (seen live, and in the release trailer at raw71 564 s): the Activate
-- button and the ACTIVATED marker on Red's own standees read upside down from
-- Red's seat, while Target on Blue's standees read upright.
--
-- Cause: a TTS object button is drawn in the OBJECT's frame. Red's standees
-- stand at yaw 0 and Blue's at yaw 180, and every button was created with no
-- rotation, so its text faced one fixed way per standee -- right for one seat's
-- models only. Measured: yaw 180 with no button rotation reads upright from the
-- south (Red's) side. So text is upright for a viewer when
--     standee yaw + button rotation = 180 (south, player1) or 0 (north, player2).
--
-- The viewer is the seat that has to click: the prompt's seat, or the human
-- when that seat is a bot.
require("config")
require("state")
require("events")
require("hud_compat")
require("bridge")

local function standee(yaw, sink)
    return _tts_mock.make_object({
        type = "Generic",
        getRotation = function()
            return { x = 0, y = yaw, z = 0 }
        end,
        createButton = function(params)
            sink[#sink + 1] = params
        end,
        getButtons = function()
            return {}
        end,
    })
end

local function yaw_of(params)
    local r = params and params.rotation
    return r and (r[2] or r.y) or nil
end

describe("S99 F2 -- standee buttons face the seat that reads them", function()
    local real_get

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        real_get = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = real_get
        _tts_mock.restore()
    end)

    describe("Bridge.button_facing", function()
        local cases = {
            { 0, "player1", 180 },
            { 180, "player1", 0 },
            { 0, "player2", 0 },
            { 180, "player2", 180 },
            { 90, "player1", 90 },
            { 90, "player2", 270 },
            { 270, "player1", 270 },
            { 359.98, "player1", 180 },
            { 180.02, "player1", 0 },
        }
        for _, c in ipairs(cases) do
            it(string.format("yaw %s read by %s -> %s", c[1], c[2], c[3]), function()
                local r = Bridge.button_facing(standee(c[1], {}), c[2])
                assert.are.equal(0, r[1])
                assert.are.equal(0, r[3])
                assert.is_true(math.abs(r[2] - c[3]) < 0.5 or math.abs(r[2] - c[3]) > 359.5, tostring(r[2]))
            end)
        end

        it("an object that cannot be read gets the old, unrotated button", function()
            local broken = _tts_mock.make_object({
                getRotation = function()
                    error("dead handle")
                end,
            })
            assert.are.same({ 0, 0, 0 }, Bridge.button_facing(broken, "player1"))
            assert.are.same({ 0, 0, 0 }, Bridge.button_facing(nil, "player1"))
        end)
    end)

    describe("Bridge.viewer_seat", function()
        it("is the seat of the prompt on screen", function()
            State.active_player = "player1"
            State.pending_decision = { type = "action_select_unit", player_key = "player2" }
            assert.are.equal("player2", Bridge.viewer_seat())
        end)

        it("a roll prompt's roll_for wins over its player_key", function()
            State.pending_decision =
                { type = "setup_bid_tiebreak_roll", player_key = "player1", context = { roll_for = "player2" } }
            assert.are.equal("player2", Bridge.viewer_seat())
        end)

        it("is the active seat when no prompt is up", function()
            State.pending_decision = nil
            State.active_player = "player2"
            assert.are.equal("player2", Bridge.viewer_seat())
        end)

        it("is the human when the prompt's seat is a bot", function()
            State.bot_players = { player2 = true }
            State.pending_decision = { type = "action_select_unit", player_key = "player2" }
            assert.are.equal("player1", Bridge.viewer_seat())
        end)

        it("stays on the prompt's seat when both seats are bots", function()
            State.bot_players = { player1 = true, player2 = true }
            State.pending_decision = { type = "action_select_unit", player_key = "player2" }
            assert.are.equal("player2", Bridge.viewer_seat())
        end)

        it("defaults to player1 on nonsense", function()
            State.pending_decision = nil
            State.active_player = nil
            assert.are.equal("player1", Bridge.viewer_seat())
        end)
    end)

    describe("the painters", function()
        local made, by_guid

        before_each(function()
            made = { red = {}, blue = {} }
            by_guid = { g_red = standee(0, made.red), g_blue = standee(180, made.blue) }
            _G.getObjectFromGUID = function(g)
                return by_guid[g]
            end
            State.units = {
                r1 = { owner = "player1", guid = "g_red", card_name = "Red Unit" },
                b1 = { owner = "player2", guid = "g_blue", card_name = "Blue Unit" },
            }
            State.active_player = "player1"
            State.pending_decision = { type = "action_select_unit", player_key = "player1" }
        end)

        it("Activate on Red's own standee (yaw 0) is turned for Red", function()
            Bridge.show_activate_buttons("player1", { { guid = "g_red", unit_id = "r1" } })
            assert.are.equal(1, #made.red)
            assert.are.equal("onUnitActivateClick", made.red[1].click_function)
            assert.are.equal(180, yaw_of(made.red[1]))
        end)

        it("Activate on Blue's own standee (yaw 180) is turned for Blue", function()
            State.pending_decision = { type = "action_select_unit", player_key = "player2" }
            Bridge.show_activate_buttons("player2", { { guid = "g_blue", unit_id = "b1" } })
            assert.are.equal(180, yaw_of(made.blue[1]))
        end)

        it("Target on an enemy standee faces the seat that attacks", function()
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }
            Bridge.show_attack_target_buttons({ { unit_id = "b1" } }, "attack")
            assert.are.equal(0, yaw_of(made.blue[1]), "Red reads Blue's standee: as it was")

            State.pending_decision = { type = "action_choose_action", player_key = "player2" }
            Bridge.show_attack_target_buttons({ { unit_id = "r1" } }, "attack")
            assert.are.equal(0, yaw_of(made.red[1]), "Blue reads Red's standee")
        end)

        it("a spell Target on an own standee faces the caster", function()
            State.pending_decision = { type = "action_select_spell_target", player_key = "player1" }
            Bridge.show_spell_target_buttons({ { unit_id = "r1" } })
            assert.are.equal("onSpellTargetClick", made.red[1].click_function)
            assert.are.equal(180, yaw_of(made.red[1]))
        end)

        it("Claim faces the claiming seat", function()
            State.pending_decision = { type = "relic_claim", player_key = "player1" }
            Bridge.show_claim_buttons("player1", { { unit_id = "r1" } })
            assert.are.equal("onClaimUnitClick", made.red[1].click_function)
            assert.are.equal(180, yaw_of(made.red[1]))
        end)

        it("a bot seat's prompt paints for the human", function()
            State.bot_players = { player2 = true }
            State.pending_decision = { type = "action_select_unit", player_key = "player2" }
            Bridge.show_activate_buttons("player2", { { guid = "g_blue", unit_id = "b1" } })
            assert.are.equal(0, yaw_of(made.blue[1]), "Red, the human, reads it")
        end)

        it("the ACTIVATED marker is turned the same way", function()
            assert.is_true(HudCompat._paint_activated_label(by_guid.g_red, true))
            assert.are.equal(1, #made.red)
            assert.are.equal(180, yaw_of(made.red[1]))
        end)
    end)
end)
