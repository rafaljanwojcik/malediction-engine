-- S193 stage S2B (online fix list 1.1 + 2.4): main.lua's doors and dice.
--
-- WHAT IS UNDER TEST.
--   * 1.1 dice: onObjectDrop and onObjectRandomize hand the acting colour to
--     Combat._on_die_settled, which (since S1) refuses a roll of the other
--     seat's die online. A nil colour (a scripted call) is still forwarded as
--     nil, and the bot's own rolls never come through here (a scripted
--     randomize() fires no onObjectRandomize, bot.lua Bot.DIE_SPOTS note).
--   * 1.1 doors: onSpellTargetClick, onClaimUnitClick, onRelicDisplayClick,
--     onToggleChargeMode and onToggleShiftMode answer only for the seat that
--     owns the pending decision (Bridge.seat_ok behind `_drop_owner_ok`, the
--     bot arm in front). A refused click changes nothing and the clicking
--     seat alone is told why.
--   * `_drop_owner_ok` delegates its seat half to Bridge.seat_ok: a nil
--     colour now falls open online (it used to be refused), the bot arm and
--     the third return are kept.
--   * 2.4: the card doors' refusal lines go to the acting seat only online
--     (Bridge.tell -> printToColor); hot seat and a nil colour still print to
--     everyone.
--
-- Every example is driven through the real global handler, the way a seat
-- (or the HUD button) calls it.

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

describe("S193 S2B: main.lua seat doors", function()
    local said -- printToAll messages
    local told -- { color, msg } printToColor calls
    local resolved -- UI_Decision.resolve payloads
    local seated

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
        _G.getSeatedPlayers = function()
            return colors
        end
    end

    local function told_to(color, needle)
        for _, t in ipairs(told) do
            if t.color == color and (not needle or t.msg:find(needle, 1, true)) then
                return true
            end
        end
        return false
    end

    local function said_any(needle)
        for _, m in ipairs(said) do
            if type(m) == "string" and m:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    local function standee(guid)
        return _tts_mock.make_object({ guid = guid, type = "Generic" })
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
        said, told, resolved = {}, {}, {}
        _G.printToAll = function(msg)
            table.insert(said, msg)
        end
        _G.printToColor = function(msg, color)
            table.insert(told, { color = color, msg = tostring(msg) })
        end
        UI_Decision.resolve = function(payload)
            table.insert(resolved, payload)
        end
        UI_Decision.show = function() end
        Bridge._render_overlays = function() end
        seat({ "Red", "Blue" })
        State.set_hot_seat(false)
    end)

    after_each(function()
        State.set_hot_seat(true)
    end)

    -- ------------------------------------------------------------------
    -- 1.1 dice
    -- ------------------------------------------------------------------
    describe("dice colour pass-through", function()
        local got
        before_each(function()
            got = {}
            Combat._on_die_settled = function(obj, color)
                table.insert(got, { obj = obj, color = color, n = color == nil and 0 or 1 })
            end
        end)

        it("onObjectRandomize forwards the rolling colour", function()
            local die = standee("die")
            onObjectRandomize(die, "Blue")
            assert.are.equal(1, #got)
            assert.are.equal("Blue", got[1].color)
        end)

        it("onObjectRandomize with no colour forwards nil (a scripted call)", function()
            local die = standee("die")
            onObjectRandomize(die)
            assert.are.equal(1, #got)
            assert.is_nil(got[1].color)
        end)

        it("onObjectDrop forwards the dropping colour", function()
            local die = standee("die")
            onObjectDrop("Red", die)
            assert.are.equal("Red", got[1].color)
        end)
    end)

    describe("dice end to end through Combat's owner gate", function()
        local answered
        local function red_die()
            local d = _tts_mock.make_object({ guid = "die_red", type = "Dice" })
            d.name = "Die_20"
            d.resting = true
            d.getColorTint = function()
                return { r = 1, g = 0, b = 0 }
            end
            d.getValue = function()
                return 17
            end
            d.isDestroyed = function()
                return false
            end
            return d
        end
        before_each(function()
            answered = {}
            Combat._roll_waiters = Combat._roll_waiters or {}
            Combat._roll_waiters.player1 = function(v)
                table.insert(answered, v)
            end
        end)

        it("online, Blue rolling Red's die does not answer Red's roll", function()
            onObjectRandomize(red_die(), "Blue")
            assert.are.equal(0, #answered)
            assert.is_true(told_to("Blue", "only Red can roll it"))
        end)

        it("online, Red rolling Red's die answers it", function()
            onObjectRandomize(red_die(), "Red")
            assert.are.same({ 17 }, answered)
        end)

        it("hot seat: any colour answers (unchanged)", function()
            State.set_hot_seat(true)
            onObjectRandomize(red_die(), "Blue")
            assert.are.same({ 17 }, answered)
        end)

        it("a nil colour answers online (scripted roll)", function()
            onObjectRandomize(red_die())
            assert.are.same({ 17 }, answered)
        end)
    end)

    -- ------------------------------------------------------------------
    -- 1.1 doors
    -- ------------------------------------------------------------------
    describe("onSpellTargetClick", function()
        local function pending()
            State.current_phase = "action"
            local uid = State.add_test_unit({ guid = "tgt", owner = "player2" })
            State.pending_decision = {
                type = "action_select_spell_target",
                player_key = "player1",
                context = { max_targets = 1, valid_targets = { { unit_id = uid } } },
            }
            return uid
        end

        it("refuses the other seat online and tells only that seat", function()
            pending()
            onSpellTargetClick(standee("tgt"), "Blue")
            assert.are.equal(0, #resolved)
            assert.is_true(told_to("Blue", "Red"))
            assert.are.equal(0, #said)
        end)

        it("resolves for the owner", function()
            local uid = pending()
            onSpellTargetClick(standee("tgt"), "Red")
            assert.are.same({ { target_id = uid } }, resolved)
        end)

        it("hot seat: the other colour still resolves (unchanged)", function()
            State.set_hot_seat(true)
            local uid = pending()
            onSpellTargetClick(standee("tgt"), "Blue")
            assert.are.same({ { target_id = uid } }, resolved)
        end)

        it("a nil colour still resolves online (scripted)", function()
            local uid = pending()
            onSpellTargetClick(standee("tgt"), nil)
            assert.are.same({ { target_id = uid } }, resolved)
        end)

        it("an unseated owner falls open (disconnect)", function()
            seat({ "Blue" })
            local uid = pending()
            onSpellTargetClick(standee("tgt"), "Blue")
            assert.are.same({ { target_id = uid } }, resolved)
        end)

        it("a coloured click on a BOT seat's prompt is refused even in hot seat", function()
            State.set_hot_seat(true)
            State.players.player1.is_bot = true
            local noted = {}
            UI_Decision.note_bot_click = function(pk)
                table.insert(noted, pk)
            end
            local saved_is_bot = State.is_bot
            State.is_bot = function(pk)
                return pk == "player1"
            end
            pending()
            onSpellTargetClick(standee("tgt"), "Red")
            State.is_bot = saved_is_bot
            assert.are.equal(0, #resolved)
            assert.are.same({ "player1" }, noted)
        end)
    end)

    describe("onClaimUnitClick", function()
        local selected
        local function pending()
            State.current_phase = "end_phase"
            local uid = State.add_test_unit({ guid = "claimer", owner = "player1" })
            State.pending_decision = {
                type = "relic_claim",
                player_key = "player1",
                context = { claimable = { { unit_id = uid, husk_id = "husk_1" } } },
            }
            selected = {}
            UI_Decision.set_relic_claim_selection = function(u, h)
                table.insert(selected, { u = u, h = h })
            end
            return uid
        end

        it("refuses the other seat online, privately", function()
            pending()
            onClaimUnitClick(standee("claimer"), "Blue")
            assert.are.equal(0, #selected)
            assert.is_true(told_to("Blue"))
            assert.are.equal(0, #said)
        end)

        it("selects for the owner", function()
            local uid = pending()
            onClaimUnitClick(standee("claimer"), "Red")
            assert.are.same({ { u = uid, h = "husk_1" } }, selected)
        end)

        it("hot seat unchanged", function()
            State.set_hot_seat(true)
            pending()
            onClaimUnitClick(standee("claimer"), "Blue")
            assert.are.equal(1, #selected)
        end)

        it("nil colour unchanged", function()
            pending()
            onClaimUnitClick(standee("claimer"), nil)
            assert.are.equal(1, #selected)
        end)
    end)

    describe("onRelicDisplayClick", function()
        local function pending()
            State.current_phase = "action"
            State.pending_decision = { type = "everkeep_reliquary", player_key = "player1" }
            Bridge._unit_buttons = { { guid = "relic_card", btn_type = "relic_display", relic_name = "Umbral Cloak" } }
        end

        it("refuses the other seat online, privately", function()
            pending()
            onRelicDisplayClick(standee("relic_card"), "Blue")
            assert.are.equal(0, #resolved)
            assert.is_true(told_to("Blue"))
            assert.are.equal(0, #said)
        end)

        it("resolves for the owner", function()
            pending()
            onRelicDisplayClick(standee("relic_card"), "Red")
            assert.are.same({ { relic_name = "Umbral Cloak" } }, resolved)
        end)

        it("hot seat and nil colour unchanged", function()
            pending()
            onRelicDisplayClick(standee("relic_card"), nil)
            State.set_hot_seat(true)
            onRelicDisplayClick(standee("relic_card"), "Blue")
            assert.are.equal(2, #resolved)
        end)
    end)

    describe("onToggleChargeMode / onToggleShiftMode", function()
        local function pending()
            State.current_phase = "action"
            local uid = State.add_test_unit({ guid = "act", owner = "player1" })
            -- S193 review R-S3: the real activation shape has no player_key.
            State.current_activation = { unit_id = uid, ap = 2 }
            State.pending_decision = { type = "action_choose_action", player_key = "player1", context = {} }
            UI_Decision.granted_mode_click = function()
                return false
            end
        end

        it("charge: refuses the other seat online, privately", function()
            pending()
            onToggleChargeMode({ color = "Blue" })
            assert.is_nil(Phases._action_mode)
            assert.is_true(told_to("Blue"))
            assert.are.equal(0, #said)
        end)

        it("charge: toggles for the owner", function()
            pending()
            onToggleChargeMode({ color = "Red" })
            assert.are.equal("charge", Phases._action_mode)
        end)

        it("shift: refuses the other seat online, privately", function()
            pending()
            onToggleShiftMode({ color = "Blue" })
            assert.is_nil(Phases._action_mode)
            assert.is_true(told_to("Blue"))
        end)

        it("shift: toggles for the owner", function()
            pending()
            onToggleShiftMode({ color = "Red" })
            assert.are.equal("shift", Phases._action_mode)
        end)

        it("hot seat and a nil player unchanged", function()
            pending()
            onToggleShiftMode(nil)
            assert.are.equal("shift", Phases._action_mode)
            State.set_hot_seat(true)
            onToggleShiftMode({ color = "Blue" })
            assert.is_nil(Phases._action_mode)
        end)

        it("the AP refusal line goes to the clicking seat only online", function()
            pending()
            State.current_activation.ap = 0
            onToggleChargeMode({ color = "Red" })
            assert.is_true(told_to("Red", "Cannot enter Charge mode"))
            assert.are.equal(0, #said)
        end)
    end)

    -- ------------------------------------------------------------------
    -- _drop_owner_ok delegates to Bridge.seat_ok
    -- ------------------------------------------------------------------
    describe("the standee door's seat predicate", function()
        it("consults Bridge.seat_ok with the dropping colour and the decision's owner", function()
            local calls = {}
            Bridge.seat_ok = function(color, owner)
                table.insert(calls, { color = color, owner = owner })
                return false, "Red"
            end
            local uid = State.add_test_unit({ guid = "red_active", owner = "player1", position = { 3, 1, 3 } })
            State.current_phase = "action"
            State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }

            onObjectDrop("Blue", standee("red_active"))

            assert.are.equal(0, #resolved, "the predicate's refusal is honoured")
            assert.is_true(#calls >= 1)
            assert.are.equal("Blue", calls[1].color)
            assert.are.equal("player1", calls[1].owner)
        end)

        it("a nil colour now falls open online (Bridge.seat_ok arm 2)", function()
            local uid = State.add_test_unit({ guid = "red_active", owner = "player1", position = { 3, 1, 3 } })
            State.current_phase = "action"
            State.current_activation = { unit_id = uid, player_key = "player1", ap = 2 }
            State.pending_decision = { type = "action_choose_action", player_key = "player1" }

            onObjectDrop(nil, standee("red_active"))

            assert.are.equal(1, #resolved)
            assert.are.equal("move", resolved[1].action)
        end)
    end)

    -- ------------------------------------------------------------------
    -- 2.4 card-door refusal lines go to the acting seat
    -- ------------------------------------------------------------------
    describe("2.4 card door lines", function()
        local function card(guid, name)
            local c = _tts_mock.make_object({ guid = guid, type = "Card" })
            c.getName = function()
                return name
            end
            return c
        end

        before_each(function()
            Bridge.move_card_to_hand = function()
                return true
            end
            State.current_phase = "deploy"
            State.players.player1.hand = { "Unmake" }
            Bridge._card_owners["c1"] = "player1"
            State.pending_decision = { type = "deploy_select", player_key = "player1" }
        end)

        it("deploy: 'Only unit/seeker cards' goes to the dropping seat online", function()
            onObjectDrop("Red", card("c1", "Unmake"))
            assert.is_true(told_to("Red", "Only unit/seeker cards"))
            assert.is_false(said_any("Only unit/seeker cards"))
        end)

        it("deploy: hot seat still prints to everyone", function()
            State.set_hot_seat(true)
            onObjectDrop("Red", card("c1", "Unmake"))
            assert.is_true(said_any("Only unit/seeker cards"))
        end)

        it("deploy: a nil colour still prints to everyone", function()
            onObjectDrop(nil, card("c1", "Unmake"))
            assert.is_true(said_any("Only unit/seeker cards"))
        end)

        it("action: 'Finish the current prompt first' goes to the dropping seat online", function()
            State.current_phase = "action"
            State.pending_decision = { type = "die_roll", player_key = "player1" }
            onObjectDrop("Blue", card("c1", "Unmake"))
            assert.is_true(told_to("Blue", "Finish the current prompt first"))
            assert.is_false(said_any("Finish the current prompt first"))
        end)

        it("action: 'Not your card' goes to the dropping seat online", function()
            State.current_phase = "action"
            State.pending_decision = { type = "action_choose_action", player_key = "player2" }
            onObjectDrop("Red", card("c1", "Unmake"))
            assert.is_true(told_to("Red", "Not your card"))
            assert.is_false(said_any("Not your card"))
        end)
    end)
end)
