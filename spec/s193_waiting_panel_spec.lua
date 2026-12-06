-- S193 stage 2A (lua/ui.lua): the online HUD.
--
--   2.2 / 6.12  the engineWaiting line for the seat that is NOT asked; never
--               during a reaction window; the roll prompts owned online;
--   O6          the action menu's skill / relic / legacy panels per seat;
--   2.3         the turn strip follows a turn-owner prompt's seat;
--   6.5         the per-step deploy hint;
--   6.2         "AP left: X of 2";
--   6.9         the Blue Human/Bot toggle hidden online with no bot seat;
--   6.1         the bid prompts name the gold square;
--   _prompt_owner_ok delegates the seat part to Bridge.seat_ok.
-- Hot seat stays as it was in every item; each block has a hot-seat example.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.movement")
require("lua.geometry")
require("lua.terrain")
require("lua.placement")
require("lua.phases")
require("lua.bridge")
require("lua.ui")

local attrs, calls, said
local seated

local function install()
    attrs, calls, said = {}, {}, {}
    seated = { Red = true, Blue = true }
    _G.UI.setAttribute = function(id, attr, value)
        attrs[id .. "." .. attr] = value
        table.insert(calls, { id = id, attr = attr, val = value })
    end
    _G.UI.setXml = function() end
    _G.UI.getXml = function()
        return ""
    end
    _G.printToAll = function(msg)
        table.insert(said, msg)
    end
    _G.broadcastToAll = function() end
    _G.Player = setmetatable({}, {
        __index = function(_, color)
            return { color = color, seated = seated[color] == true }
        end,
    })
end

local function online()
    State.hot_seat = false
end

local function show(d)
    State.pending_decision = d
    d.callback = d.callback or function() end
    d.context = d.context or {}
    UI_Decision.show(d)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.reset()
    install()
    UI_Decision.hide()
    UI_Decision.reset_seat_cue()
    attrs, calls = {}, {}
end)

after_each(function()
    pcall(function()
        UI_Decision._placement_pending = nil
        if UI_Decision.is_bid_confirm_active() then
            UI_Decision.resolve_bid_confirm("cancel")
        end
    end)
    _tts_mock.restore()
end)

-- ===========================================================================
describe("S193 2.2: the waiting line", function()
    it("is declared in the engine HUD, hidden, with its text element", function()
        local xml = UI_Engine.get_xml()
        local at = xml:find('<Panel id="engineWaiting"', 1, true)
        assert.is_truthy(at)
        local hud_end = xml:find('<Panel id="engineVsBotMenu"', 1, true)
        assert.is_true(at < hud_end, "inside engineHud")
        local panel = xml:sub(at, xml:find("</Panel>", at, true))
        assert.is_truthy(panel:find('active="false"', 1, true))
        assert.is_truthy(panel:find('<Text id="engineWaitingText"', 1, true))
    end)

    it("online: Blue bidding -> Red's seat reads 'Blue is bidding', the prompt is Blue's", function()
        online()
        show({ type = "setup_bid", player_key = "player2" })
        assert.are.equal("Blue", attrs["enginePrompt.visibility"])
        assert.are.equal("true", attrs["engineWaiting.active"])
        assert.are.equal("Red", attrs["engineWaiting.visibility"])
        assert.are.equal("Blue is bidding", attrs["engineWaitingText.text"])
        assert.are.equal("Blue is bidding", UI_Decision.get_waiting())
    end)

    it("online: Red owning the prompt shows the line to Blue only", function()
        online()
        show({ type = "deploy_order", player_key = "player1", context = { initiative_player = "player1" } })
        assert.are.equal("Blue", attrs["engineWaiting.visibility"])
        assert.are.equal("Red is choosing who deploys first", UI_Decision.get_waiting())
    end)

    local CASES = {
        {
            { type = "action_first_activator", context = { initiative_player = "player2" } },
            "Blue is choosing who activates first",
        },
        { { type = "deploy_select", context = { deployable = {}, staged = {} } }, "Blue is deploying" },
        { { type = "deploy_place", context = { staged = {} } }, "Blue is deploying" },
        { { type = "initiative_bid_holder" }, "Blue is bidding" },
        { { type = "initiative_bid_challenger", context = { holder = "player1" } }, "Blue is bidding" },
        { { type = "mulligan", context = { hand = {} } }, "Blue is deciding on a mulligan" },
        { { type = "action_select_unit", context = { activatable = {} } }, "Blue is choosing a unit to activate" },
        { { type = "deployment_zone_choice" }, "Blue is choosing a deployment corner" },
        {
            { type = "setup_bid_tiebreak_roll", context = { label = "TERRAIN ORDER", roll_for = "player2" } },
            "Blue is rolling for terrain order",
        },
        {
            { type = "setup_bid_tiebreak_roll", context = { roll_for = "player2" } },
            "Blue is rolling to break the bid tie",
        },
        {
            {
                type = "die_roll",
                context = { reason = "attack", attacker_card = "Tarok Beast", target_card = "Knight" },
            },
            "Blue is rolling the d20 (Tarok Beast → Knight)",
        },
        {
            { type = "end_phase_claim_order", context = { initiative_player = "player2" } },
            "Blue is choosing who claims relics first",
        },
    }
    for _, case in ipairs(CASES) do
        it("names what Blue is doing: " .. case[2], function()
            online()
            _G.Setup = { create_deployment_buttons = function() end }
            _G.Combat = { await_player_roll = function() end }
            local d = case[1]
            d.player_key = "player2"
            show(d)
            assert.are.equal(case[2], UI_Decision.get_waiting())
            assert.are.equal("Red", attrs["engineWaiting.visibility"])
        end)
    end

    it("names the unit Blue is activating, through the action menu and its sub-steps", function()
        online()
        State.units.u9 = { unit_id = "u9", owner = "player2", card_name = "Tarok Beast" }
        State.current_activation = { unit_id = "u9", ap = 2 }
        show({ type = "action_choose_action", player_key = "player2", context = { ap = 2, unit_id = "u9" } })
        assert.are.equal("Blue is activating Tarok Beast", UI_Decision.get_waiting())
        show({ type = "action_select_spell_target", player_key = "player2", context = { valid_targets = {} } })
        assert.are.equal("Blue is activating Tarok Beast", UI_Decision.get_waiting())
    end)

    it("an action_ prompt of the seat that is NOT activating paints nothing (an opponent-answered slot)", function()
        online()
        State.units.u9 = { unit_id = "u9", owner = "player2", card_name = "Tarok Beast" }
        State.current_activation = { unit_id = "u9", ap = 2 }
        State.pending_decision = { type = "action_select_spell_slot_mode", player_key = "player1" }
        assert.is_nil(UI_Decision.waiting_text("player1"))
    end)

    it("placement: names the placing seat for terrain and husks (no pending decision)", function()
        online()
        State.placement = { stage = "terrain_1", turn = 2 }
        UI_Decision._show_placement_stage_banner()
        assert.are.equal("Blue is placing terrain", UI_Decision.get_waiting())
        assert.are.equal("Red", attrs["engineWaiting.visibility"])
        State.placement = { stage = "husks", turn = 1 }
        UI_Decision._show_placement_stage_banner()
        assert.are.equal("Red is placing a husk", UI_Decision.get_waiting())
        assert.are.equal("Blue", attrs["engineWaiting.visibility"])
    end)

    it("hot seat: never painted, and the roll prompts stay owner-less with the seat in the sentence", function()
        State.hot_seat = true
        show({ type = "setup_bid", player_key = "player2" })
        assert.is_nil(UI_Decision.get_waiting())
        assert.are.equal("false", attrs["engineWaiting.active"])
        _G.Combat = { await_player_roll = function() end }
        show({ type = "setup_bid_tiebreak_roll", player_key = "player2", context = { roll_for = "player2" } })
        assert.are.equal("", attrs["enginePrompt.visibility"])
        assert.is_nil(UI_Decision.get_seat_badge())
        assert.is_truthy(attrs["enginePromptText.text"]:find("Blue: roll your d20", 1, true))
        assert.is_nil(UI_Decision.get_waiting())
    end)

    it("online: the roll prompt is the roller's, its sentence leaves the seat to the badge", function()
        online()
        _G.Combat = { await_player_roll = function() end }
        show({
            type = "setup_bid_tiebreak_roll",
            player_key = "player1",
            context = { roll_for = "player2", label = "TERRAIN ORDER" },
        })
        assert.are.equal("Blue", attrs["enginePrompt.visibility"])
        assert.are.equal("P2 Blue", UI_Decision.get_seat_badge())
        assert.are.equal(
            "TERRAIN ORDER — roll your d20. Highest roll places terrain first.",
            attrs["enginePromptText.text"]
        )
        show({ type = "die_roll", player_key = "player1", context = { reason = "attack" } })
        assert.are.equal("ATTACK — roll your d20", attrs["enginePromptText.text"])
        show({ type = "end_phase_claim_order", player_key = "player2", context = { initiative_player = "player2" } })
        assert.are.equal("END PHASE — who claims first?", attrs["enginePromptText.text"])
    end)

    it("online with the roller's seat empty: falls open, keeps the seat in the sentence, no waiting line", function()
        online()
        seated.Blue = false
        _G.Combat = { await_player_roll = function() end }
        show({ type = "die_roll", player_key = "player2", context = { reason = "attack" } })
        assert.are.equal("", attrs["enginePrompt.visibility"])
        assert.is_truthy(attrs["enginePromptText.text"]:find("Blue: roll your d20", 1, true))
        assert.is_nil(UI_Decision.get_waiting())
    end)

    it("a bot seat's prompt paints no waiting line (its prompt already says it is thinking)", function()
        online()
        State.bot_players = { player2 = true }
        show({ type = "setup_bid", player_key = "player2" })
        assert.is_nil(UI_Decision.get_waiting())
        assert.are.equal("false", attrs["engineWaiting.active"])
    end)

    it("hide() takes the line down, and so does the fall back to hot seat", function()
        online()
        show({ type = "setup_bid", player_key = "player2" })
        assert.is_not_nil(UI_Decision.get_waiting())
        UI_Decision.hide()
        assert.is_nil(UI_Decision.get_waiting())
        assert.are.equal("false", attrs["engineWaiting.active"])
        assert.are.equal("", attrs["engineWaiting.visibility"])

        show({ type = "setup_bid", player_key = "player2" })
        assert.is_not_nil(UI_Decision.get_waiting())
        seated.Red = false
        local saved = Bridge.refresh_hot_seat
        Bridge.refresh_hot_seat = function()
            State.hot_seat = true
        end
        onPlayerDisconnect({ color = "Red" })
        Bridge.refresh_hot_seat = saved
        assert.is_nil(UI_Decision.get_waiting())
        assert.are.equal("false", attrs["engineWaiting.active"])
    end)
end)

-- ===========================================================================
describe("S193 2.2: a reaction window reads only the generic line (owner ruling 2026-12-06)", function()
    local REACTIONS = {
        "swift_reaction",
        "proactive_swift_window",
        "andravons_protection",
        "damage_absorb",
        "divine_retribution",
        "calderas_fist",
        "retaliation_offer",
        "overwatch",
        "spell_immunity",
        "jinx_discard",
        "persist",
        "distract",
        "sentinel",
        "warding_insight",
    }

    for _, t in ipairs(REACTIONS) do
        it(t .. " owned by the NON-active seat: the generic line", function()
            online()
            State.units.u1 = { unit_id = "u1", owner = "player1", card_name = "Knight" }
            State.current_activation = { unit_id = "u1", ap = 1 }
            State.pending_decision = { type = t, player_key = "player2", context = {} }
            assert.are.equal("Waiting for the other player", UI_Decision.waiting_text("player2"))
        end)

        it(t .. " owned by the ACTIVE seat: the generic line too (no 'is activating' line)", function()
            online()
            State.units.u1 = { unit_id = "u1", owner = "player1", card_name = "Knight" }
            State.current_activation = { unit_id = "u1", ap = 1 }
            State.pending_decision = { type = t, player_key = "player1", context = {} }
            assert.are.equal("Waiting for the other player", UI_Decision.waiting_text("player1"))
        end)
    end

    it("through the real show(): Red's own activation, Blue's swift window -> Red reads the generic line", function()
        online()
        State.units.u1 = { unit_id = "u1", owner = "player1", card_name = "Knight" }
        State.current_activation = { unit_id = "u1", ap = 1 }
        show({ type = "action_choose_action", player_key = "player1", context = { ap = 1, unit_id = "u1" } })
        assert.are.equal("Red is activating Knight", UI_Decision.get_waiting())
        show({ type = "swift_reaction", player_key = "player2", context = { available_swifts = { "Bone Shard" } } })
        assert.are.equal("Blue", attrs["enginePrompt.visibility"])
        assert.are.equal("Waiting for the other player", UI_Decision.get_waiting())
        assert.are.equal("Waiting for the other player", attrs["engineWaitingText.text"])
        assert.are.equal("Red", attrs["engineWaiting.visibility"])
        assert.are.equal("true", attrs["engineWaiting.active"])
    end)

    it("the generic line names no card, skill or kind of reaction", function()
        online()
        State.pending_decision =
            { type = "swift_reaction", player_key = "player2", context = { available_swifts = { "Bone Shard" } } }
        local text = UI_Decision.waiting_text("player2")
        assert.is_nil(text:find("Bone Shard", 1, true))
        assert.is_nil(text:lower():find("swift", 1, true))
        assert.is_nil(text:lower():find("react", 1, true))
    end)

    it("hot seat: no line for a reaction window either", function()
        State.hot_seat = true
        show({ type = "swift_reaction", player_key = "player2", context = { available_swifts = { "Bone Shard" } } })
        assert.is_nil(UI_Decision.get_waiting())
    end)

    it("a type nobody listed (a reaction added later) paints nothing: the texts are an allowlist", function()
        online()
        State.pending_decision = { type = "some_future_reaction", player_key = "player2", context = {} }
        assert.is_nil(UI_Decision.waiting_text("player2"))
    end)

    it("the reaction list and the text list never overlap", function()
        for t in pairs(UI_Decision.WAITING_GENERIC) do
            assert.is_nil(UI_Decision.WAITING_TEXTS[t], t)
            assert.is_nil(UI_Engine.TURN_OWNER_TYPES[t], t)
        end
    end)
end)

-- ===========================================================================
describe("S193 O6: the action panels are the prompt owner's", function()
    local PANELS = { "engineSkills", "engineActiveRelics", "engineLegacies" }

    it("are on the restricted-panel list (repainted on seat changes, reset on load)", function()
        local listed = {}
        for _, id in ipairs(UI_Decision.VISIBILITY_PANEL_IDS) do
            listed[id] = true
        end
        for _, id in ipairs(PANELS) do
            assert.is_true(listed[id] == true, id)
        end
    end)

    it("online: painted for the owner's colour only", function()
        online()
        show({
            type = "action_choose_action",
            player_key = "player1",
            context = { ap = 2, available_skills = { { skill_name = "Cleave", ap_cost = 1 } } },
        })
        for _, id in ipairs(PANELS) do
            assert.are.equal("Red", attrs[id .. ".visibility"], id)
        end
        assert.are.equal("true", attrs["engineSkills.active"])
    end)

    it("hot seat: unrestricted", function()
        State.hot_seat = true
        show({ type = "action_choose_action", player_key = "player1", context = { ap = 2 } })
        for _, id in ipairs(PANELS) do
            assert.are.equal("", attrs[id .. ".visibility"], id)
        end
    end)

    it("online: the other seat cannot fold the owner's skills panel; the owner can", function()
        online()
        show({
            type = "action_choose_action",
            player_key = "player1",
            context = { ap = 2, available_skills = { { skill_name = "Cleave", ap_cost = 1 } } },
        })
        assert.is_false(UI_Decision._is_skill_panel_expanded())
        onSkillsToggle({ color = "Blue" })
        assert.is_false(UI_Decision._is_skill_panel_expanded())
        onSkillsToggle({ color = "Red" })
        assert.is_true(UI_Decision._is_skill_panel_expanded())
    end)
end)

-- ===========================================================================
describe("S193 2.3: the turn strip follows a turn-owner prompt", function()
    local function strip()
        return attrs["engineActivePlayer.text"]
    end

    it("deploy order held by Blue reads P2 Turn while active_player is still P1", function()
        State.active_player = "player1"
        show({ type = "deploy_order", player_key = "player2", context = { initiative_player = "player2" } })
        assert.are.equal("P2 Turn", strip())
    end)

    it("first activator held by Blue reads P2 Turn", function()
        State.active_player = "player1"
        show({ type = "action_first_activator", player_key = "player2", context = { initiative_player = "player2" } })
        assert.are.equal("P2 Turn", strip())
    end)

    it("a reaction prompt never moves it", function()
        State.active_player = "player1"
        State.pending_decision = { type = "swift_reaction", player_key = "player2", context = {} }
        UI_Engine.update()
        assert.are.equal("P1 Turn", strip())
        State.pending_decision = { type = "andravons_protection", player_key = "player2", context = {} }
        UI_Engine.update()
        assert.are.equal("P1 Turn", strip())
    end)

    it("the placing seat during placement", function()
        State.active_player = "player1"
        State.pending_decision = nil
        State.placement = { stage = "terrain_1", turn = 2, _drops_open = true }
        UI_Engine.update()
        assert.are.equal("P2 Turn", strip())
    end)
end)

-- ===========================================================================
-- The Arial metrics ui_spec measures prompt text with (spec/ui_spec.lua, the
-- S26 pixel budget), cut down to what these strings use.
local ARIAL_1000 = {}
do
    local by_width = {
        { 191, "'" },
        { 222, "ijl" },
        { 278, " !.,/:;I[]ft\\" },
        { 333, "()-`r" },
        { 500, "Jcksvxyz" },
        { 556, "#$0123456789?_Labdeghnopqu" },
        { 584, "+<=>~" },
        { 611, "FTZ" },
        { 667, "&ABEKPSVXY" },
        { 722, "CDHNRUw" },
        { 778, "GOQ" },
        { 833, "Mm" },
        { 944, "W" },
    }
    for _, row in ipairs(by_width) do
        for k = 1, #row[2] do
            ARIAL_1000[row[2]:sub(k, k)] = row[1]
        end
    end
    ARIAL_1000["\226\128\148"] = 1000
end

local function text_width(s, size)
    local total, i = 0, 1
    while i <= #s do
        local b = s:byte(i)
        local len = b >= 0xE0 and 3 or (b >= 0xC0 and 2 or 1)
        local g = s:sub(i, i + len - 1)
        assert(ARIAL_1000[g], "no metric for <" .. g .. "> in " .. s)
        total = total + ARIAL_1000[g]
        i = i + len
    end
    return total * size / 1000
end

local function line_count(s, box, size)
    local lines, cur = 0, nil
    for word in s:gmatch("%S+") do
        local cand = cur and (cur .. " " .. word) or word
        if cur == nil or text_width(cand, size) <= box then
            cur = cand
        else
            lines = lines + 1
            cur = word
        end
    end
    return lines + (cur and 1 or 0)
end

-- enginePrompt: 680 wide, padding 6 -> 668; badge 86, a button 140, gaps 8.
local BOX_BADGE_ONLY = 668 - 86 - 8
local BOX_ONE_BUTTON = 668 - 86 - 140 - 2 * 8
-- engineHintText: 520 wide, padding 6 -> 508, fontSize 13, ONE line.
local HINT_BOX = 520 - 12

describe("S193 6.5: the deploy hint per step", function()
    local function hint_for(t)
        State.current_phase = "deploy"
        State.pending_decision = t and { type = t, player_key = "player1", context = {} } or nil
        UI_Engine.update()
        return attrs["engineHintText.text"]
    end

    it("staging, placing and equipping each get their own line", function()
        assert.are.equal("Drag unit cards onto your zone, then click Done Staging", hint_for("deploy_select"))
        assert.are.equal("Drop each standee into your zone arc, then Confirm Placement", hint_for("deploy_place"))
        assert.are.equal(UI_Engine.DEPLOY_HINTS.equipping, hint_for("deploy_equip_select"))
        assert.are.equal(UI_Engine.DEPLOY_HINTS.equipping, hint_for("deploy_swap_source"))
        assert.is_truthy(UI_Engine.DEPLOY_HINTS.equipping:find("Done Equipping", 1, true))
    end)

    it("no step pending keeps the phase line, and it no longer says 'click Pass'", function()
        local text = hint_for(nil)
        assert.is_nil(text:find("click Pass", 1, true))
        assert.are.equal(1, line_count(text, HINT_BOX, 13), text)
    end)

    it("each fits the one-line hint box", function()
        for step, text in pairs(UI_Engine.DEPLOY_HINTS) do
            assert.are.equal(1, line_count(text, HINT_BOX, 13), step .. ": " .. text)
        end
    end)
end)

describe("S193 6.2: the AP bar", function()
    it("reads 'AP left: X of 2'", function()
        State.units.u9 = { unit_id = "u9", owner = "player1", card_name = "Tarok Beast" }
        State.current_activation = { unit_id = "u9", ap = 1 }
        UI_Engine.update()
        assert.are.equal("Tarok Beast  |  AP left: 1 of 2", attrs["engineActivationInfo.text"])
    end)
end)

describe("S193 6.9: the Blue Human/Bot toggle", function()
    it("hides online when no seat is a bot", function()
        online()
        UI_Engine.update()
        assert.are.equal("false", attrs["engineBotToggle.active"])
    end)

    it("shows online with a bot seat", function()
        online()
        State.bot_players = { player2 = true }
        UI_Engine.update()
        assert.are.equal("true", attrs["engineBotToggle.active"])
    end)

    it("shows in hot seat (unchanged)", function()
        State.hot_seat = true
        UI_Engine.update()
        assert.are.equal("true", attrs["engineBotToggle.active"])
    end)
end)

describe("S193 6.1: the bid prompts name the gold square", function()
    local SQUARE = "the gold square in the middle of the battlefield"

    it("setup bid, challenger and holder all say where the card goes", function()
        _G.Bridge = { highlight_bid_zone = function() end }
        UI_Decision._show_setup_bid_cards({ type = "setup_bid", player_key = "player1" })
        local setup = attrs["enginePromptText.text"]
        UI_Decision._show_initiative_bid_challenger({
            type = "initiative_bid_challenger",
            player_key = "player1",
            context = { holder = "player2" },
        })
        local challenger = attrs["enginePromptText.text"]
        UI_Decision._show_initiative_bid_holder({ type = "initiative_bid_holder", player_key = "player2" })
        local holder = attrs["enginePromptText.text"]
        for _, text in ipairs({ setup, challenger, holder }) do
            assert.is_truthy(text:find(SQUARE, 1, true), text)
        end
        assert.is_truthy(challenger:find("P2 holds initiative", 1, true))
        assert.is_truthy(holder:find("face-down", 1, true), "D12: the holder is told the bid is face-down")
    end)

    it("each fits two lines of its prompt box", function()
        assert.is_true(line_count(UI_Decision.BID_TEXTS.setup, BOX_BADGE_ONLY, 14) <= 2)
        assert.is_true(
            line_count(
                "INITIATIVE BID — P2 holds initiative. " .. UI_Decision.BID_TEXTS.challenger,
                BOX_ONE_BUTTON,
                14
            ) <= 2
        )
        assert.is_true(line_count(UI_Decision.BID_TEXTS.holder, BOX_ONE_BUTTON, 14) <= 2)
    end)
end)

-- ===========================================================================
describe("S193: _prompt_owner_ok delegates the seat part to Bridge.seat_ok", function()
    local function pending_red()
        show({ type = "action_choose_action", player_key = "player1", context = { ap = 2 } })
    end

    it("asks Bridge.seat_ok with the clicking colour and the prompt owner", function()
        online()
        pending_red()
        local seen = {}
        local real = Bridge.seat_ok
        Bridge.seat_ok = function(c, o)
            table.insert(seen, { c, o })
            return real(c, o)
        end
        local resolved = false
        State.pending_decision.callback = function()
            resolved = true
        end
        onDecisionBtn1({ color = "Blue" })
        assert.is_false(resolved, "the wrong seat is refused")
        assert.are.same({ { "Blue", "player1" } }, seen)
        onDecisionBtn1({ color = "Red" })
        assert.is_true(resolved)
        Bridge.seat_ok = real
    end)

    it("still refuses a click with no colour online while the owner is seated (ui_spec pins it)", function()
        online()
        pending_red()
        local resolved = false
        State.pending_decision.callback = function()
            resolved = true
        end
        onDecisionBtn1(nil)
        assert.is_false(resolved)
    end)

    it("the bot arm runs first, in hot seat too", function()
        State.hot_seat = true
        State.bot_players = { player1 = true }
        pending_red()
        local resolved = false
        State.pending_decision.callback = function()
            resolved = true
        end
        onDecisionBtn1({ color = "Red" })
        assert.is_false(resolved)
    end)

    it("hot seat: any colour answers (unchanged)", function()
        State.hot_seat = true
        pending_red()
        local resolved = false
        State.pending_decision.callback = function()
            resolved = true
        end
        onDecisionBtn1({ color = "Blue" })
        assert.is_true(resolved)
    end)
end)
