-- Tests for Phase 2H-7: End Phase UI
-- Covers claim order UI, relic claim (two-step) flow, click handlers,
-- relic source selection, win announcement overlay, and integration.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("engagement")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.spells")
require("endgame")
require("phases")
require("bidding")
require("bridge")
require("ui")

-- Stub Setup before main loads
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
_G.Setup.populate_decks_from_table = _G.Setup.populate_decks_from_table or function() end

require("main")

-- ============================================================
-- Helpers
-- ============================================================

---Create a minimal unit in State.units.
---@param uid string
---@param owner string
---@param opts table|nil
---@return string uid
local function make_unit(uid, owner, opts)
    opts = opts or {}
    State.units[uid] = {
        guid = opts.guid or ("guid_" .. uid),
        card_name = opts.card_name or uid,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        exhausted = opts.exhausted or false,
        health = opts.health or 5,
        max_health = opts.max_health or 5,
        conditions = {},
        attachments = opts.attachments or {},
        deployed_this_round = false,
        stats = opts.stats or { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
        skills = opts.skills or {},
    }
    return uid
end

---Create a minimal husk in State.husks.
---@param husk_id string
---@param opts table|nil
---@return string husk_id
local function make_husk(husk_id, opts)
    opts = opts or {}
    State.husks[husk_id] = {
        position = opts.position or { 0, 1, 0 },
        active = true,
    }
    return husk_id
end

---Find a relic name from CARD_DB.
local function find_relic_name()
    if CARD_DB then
        for name, data in pairs(CARD_DB) do
            if data.card_type == "relic" then
                return name
            end
        end
    end
    return nil
end

---Create a mock TTS object with closure-based getGUID (works with dot syntax).
---@param guid string
---@param extra table|nil Additional overrides
---@return table
local function make_obj(guid, extra)
    local obj = _tts_mock.make_object({ guid = guid })
    obj.getGUID = function()
        return guid
    end
    if extra then
        for k, v in pairs(extra) do
            obj[k] = v
        end
    end
    return obj
end

---Capture decisions for synchronous testing.
local function capture_decisions()
    local decisions = {}
    State._on_pending_decision = function(d)
        table.insert(decisions, d)
        UI_Decision.show(d)
    end
    return decisions
end

-- ============================================================
-- Tests
-- ============================================================

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("End Phase UI", function()
    local original_getObjectFromGUID
    local original_getAllObjects

    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        State.current_phase = "end_phase"
        State.initiative = "player1"
        State.active_player = "player1"
        State.relic_display = {}
        State.relic_deck = {}
        Bridge._unit_buttons = {}
        Bridge._bid_zone_guids = { player1 = nil, player2 = nil }
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }

        _G.HudCompat = _G.HudCompat or {}
        _G.HudCompat.set_activated = _G.HudCompat.set_activated or function() end
        _G.HudCompat.modify_health = _G.HudCompat.modify_health or function() end
        _G.HudCompat.modify_max_health = _G.HudCompat.modify_max_health or function() end

        original_getObjectFromGUID = _G.getObjectFromGUID
        original_getAllObjects = _G.getAllObjects
        _G.printToAll = spy.new(function() end)
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        _G.getAllObjects = original_getAllObjects
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
    end)

    -- =========================================================
    -- Claim order UI
    -- =========================================================

    describe("claim order UI", function()
        it("shows prompt for initiative player", function()
            capture_decisions()
            make_husk("h1", { position = { 0, 1, 0 } })
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            State.initiative = "player1"

            -- Use auto-resolver to capture + resolve immediately
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    return "player1"
                end
                return { pass = true }
            end

            Endgame.process_end_phase(function() end)
            -- The auto-resolver was called, meaning the decision was created
        end)

        it("btn1 resolves with initiative player key", function()
            local decisions = capture_decisions()
            make_husk("h1", { position = { 0, 1, 0 } })
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            State.initiative = "player1"

            Endgame.process_end_phase(function() end)

            -- Decision should be end_phase_claim_order
            assert.is_true(#decisions >= 1)
            local d = decisions[1]
            assert.are.equal("end_phase_claim_order", d.type)

            -- Simulate btn1 click → should resolve with "player1" (init_pk)
            local resolved_choice = nil
            local orig_resolve = State.resolve_decision
            State.resolve_decision = function(choice)
                resolved_choice = choice
                orig_resolve(choice)
            end
            onDecisionBtn1()
            assert.are.equal("player1", resolved_choice)
            State.resolve_decision = orig_resolve
        end)

        it("btn2 resolves with other player key", function()
            local decisions = capture_decisions()
            make_husk("h1", { position = { 0, 1, 0 } })
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            State.initiative = "player1"

            Endgame.process_end_phase(function() end)

            assert.is_true(#decisions >= 1)
            local d = decisions[1]
            assert.are.equal("end_phase_claim_order", d.type)

            local resolved_choice = nil
            local orig_resolve = State.resolve_decision
            State.resolve_decision = function(choice)
                resolved_choice = choice
                orig_resolve(choice)
            end
            onDecisionBtn2()
            assert.are.equal("player2", resolved_choice)
            State.resolve_decision = orig_resolve
        end)
    end)

    -- =========================================================
    -- Relic claim UI
    -- =========================================================

    describe("relic claim UI", function()
        it("shows claim prompt with claim buttons", function()
            capture_decisions()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            State.active_player = "player1"

            -- Resolve claim order to player1 claims first
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    State._decision_auto_resolver = nil
                    return "player1"
                end
            end

            Endgame.process_end_phase(function() end)

            -- After claim order resolves, should have relic_claim decision pending
            local d = State.pending_decision
            assert.is_not_nil(d)
            assert.are.equal("relic_claim", d.type)
            assert.are.equal("player1", d.player_key)
        end)

        it("pass button resolves with pass=true", function()
            capture_decisions()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            State.active_player = "player1"

            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    State._decision_auto_resolver = nil
                    return "player1"
                end
            end

            Endgame.process_end_phase(function() end)

            -- btn1 is "Pass"
            local resolved_choice = nil
            local orig_resolve = State.resolve_decision
            State.resolve_decision = function(choice)
                resolved_choice = choice
                orig_resolve(choice)
            end
            onDecisionBtn1()
            assert.is_table(resolved_choice)
            assert.is_true(resolved_choice.pass)
            State.resolve_decision = orig_resolve
        end)

        it("updates State.active_player when the claim turn switches players", function()
            -- Place units near separate husks so both can claim without
            -- enemy-near-husk blocking.
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            make_unit("u2", "player2", { position = { 20, 1, 20 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            make_husk("h2", { position = { 20, 1, 20 } })
            State.active_player = "player1"

            -- p1 claims first, then p2 gets a turn.
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    State._decision_auto_resolver = nil
                    return "player1"
                end
            end

            State._on_pending_decision = function(d)
                UI_Decision.show(d)
            end

            Endgame.process_end_phase(function() end)

            -- Player1 passes (btn1 = Pass)
            onDecisionBtn1()

            -- With the handoff overlay removed, hot-seat auto-switching is
            -- responsible for the physical seat change; the engine-side
            -- contract is just that active_player flips to the next player.
            assert.are.equal("player2", State.active_player)
        end)
    end)

    -- =========================================================
    -- Claim unit click
    -- =========================================================

    describe("onClaimUnitClick", function()
        it("validates phase and decision type", function()
            local obj = make_obj("guid_u1")
            State.current_phase = "action" -- wrong phase
            onClaimUnitClick(obj, "White", false)
            -- Should just return without error
        end)

        it("validates unit ownership", function()
            make_unit("u1", "player2", { guid = "guid_u1", position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })

            State.pending_decision = {
                type = "relic_claim",
                player_key = "player1",
                context = { claimable = { { unit_id = "u1", husk_id = "h1" } } },
                callback = function() end,
            }

            local obj = make_obj("guid_u1")
            onClaimUnitClick(obj, "White", false)
            -- Should print error and not resolve
            assert.spy(_G.printToAll).was.called()
        end)

        it("stores selection and transitions to source sub-step", function()
            make_unit("u1", "player1", { guid = "guid_u1", position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            State.relic_display = { "Test Relic" }
            State.active_player = "player1"

            State.pending_decision = {
                type = "relic_claim",
                player_key = "player1",
                context = {
                    claimable = { { unit_id = "u1", husk_id = "h1" } },
                    available_relics = { "Test Relic" },
                    deck_has_cards = true,
                },
                callback = function() end,
            }

            local obj = make_obj("guid_u1")
            onClaimUnitClick(obj, "White", false)

            -- Should transition to source sub-step
            assert.are.equal("source", UI_Decision.get_relic_claim_sub_step())
            local sel = UI_Decision.get_relic_claim_selection()
            assert.is_not_nil(sel)
            assert.are.equal("u1", sel.unit_id)
            assert.are.equal("h1", sel.husk_id)
        end)
    end)

    -- =========================================================
    -- Relic source UI
    -- =========================================================

    describe("relic source selection", function()
        it("onRelicDisplayClick resolves with display source", function()
            make_unit("u1", "player1", { guid = "guid_u1", position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            State.active_player = "player1"

            local resolved_choice = nil
            State.pending_decision = {
                type = "relic_claim",
                player_key = "player1",
                context = {
                    claimable = { { unit_id = "u1", husk_id = "h1" } },
                    available_relics = { "Test Relic" },
                    deck_has_cards = true,
                },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            -- Simulate claim click first
            local unit_obj = make_obj("guid_u1")
            onClaimUnitClick(unit_obj, "White", false)

            -- Add a relic display button entry manually
            Bridge._unit_buttons = {
                { guid = "relic_guid_1", btn_type = "relic_display", relic_name = "Test Relic" },
            }

            -- Click the relic display
            local relic_obj = make_obj("relic_guid_1")
            onRelicDisplayClick(relic_obj, "White", false)

            assert.is_not_nil(resolved_choice)
            assert.are.equal("u1", resolved_choice.unit_id)
            assert.are.equal("h1", resolved_choice.husk_id)
            assert.are.equal("display", resolved_choice.source.type)
            assert.are.equal("Test Relic", resolved_choice.source.relic_name)
        end)

        it("From Deck button resolves with deck source", function()
            make_unit("u1", "player1", { guid = "guid_u1", position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            State.active_player = "player1"

            local resolved_choice = nil
            State.pending_decision = {
                type = "relic_claim",
                player_key = "player1",
                context = {
                    claimable = { { unit_id = "u1", husk_id = "h1" } },
                    available_relics = { "Test Relic" },
                    deck_has_cards = true,
                },
                callback = function(choice)
                    resolved_choice = choice
                end,
            }

            -- Simulate claim click first
            local unit_obj = make_obj("guid_u1")
            onClaimUnitClick(unit_obj, "White", false)

            -- Click "From Deck" button (btn2)
            onDecisionBtn2()

            assert.is_not_nil(resolved_choice)
            assert.are.equal("u1", resolved_choice.unit_id)
            assert.are.equal("h1", resolved_choice.husk_id)
            assert.are.equal("deck", resolved_choice.source.type)
        end)

        it("onRelicDisplayClick ignores wrong sub-step", function()
            make_unit("u1", "player1", { position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })

            State.pending_decision = {
                type = "relic_claim",
                player_key = "player1",
                context = { claimable = {} },
                callback = function() end,
            }

            -- Not in source sub-step
            Bridge._unit_buttons = {
                { guid = "relic_guid_1", btn_type = "relic_display", relic_name = "Test Relic" },
            }
            local relic_obj = make_obj("relic_guid_1")
            onRelicDisplayClick(relic_obj, "White", false)
            -- Should not crash — just returns
        end)
    end)

    -- =========================================================
    -- Win announcement
    -- =========================================================

    describe("game-over overlay", function()
        it("show_game_over sets text and shows overlay", function()
            local attr_calls = {}
            local orig_setAttribute = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(attr_calls, { id = id, attr = attr, val = val })
            end

            UI_Decision.show_game_over("player1", "mastery")

            local found_winner = false
            local found_active = false
            for _, call in ipairs(attr_calls) do
                if call.id == "gameOverWinner" and call.attr == "text" then
                    assert.are.equal("Player 1 Wins!", call.val)
                    found_winner = true
                end
                if call.id == "gameOverOverlay" and call.attr == "active" and call.val == "true" then
                    found_active = true
                end
            end
            assert.is_true(found_winner)
            assert.is_true(found_active)

            _G.UI.setAttribute = orig_setAttribute
        end)

        it("show_game_over uses correct color for player2", function()
            local attr_calls = {}
            local orig_setAttribute = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(attr_calls, { id = id, attr = attr, val = val })
            end

            UI_Decision.show_game_over("player2", "relic_dominance")

            local found_color = false
            local found_reason = false
            for _, call in ipairs(attr_calls) do
                if call.id == "gameOverWinner" and call.attr == "color" then
                    assert.are.equal("#6BA3FF", call.val)
                    found_color = true
                end
                if call.id == "gameOverReason" and call.attr == "text" then
                    assert.are.equal("All relics controlled", call.val)
                    found_reason = true
                end
            end
            assert.is_true(found_color)
            assert.is_true(found_reason)

            _G.UI.setAttribute = orig_setAttribute
        end)

        it("onGameOverDismiss hides overlay", function()
            local attr_calls = {}
            local orig_setAttribute = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(attr_calls, { id = id, attr = attr, val = val })
            end

            onGameOverDismiss()

            local found = false
            for _, call in ipairs(attr_calls) do
                if call.id == "gameOverOverlay" and call.attr == "active" and call.val == "false" then
                    found = true
                end
            end
            assert.is_true(found)

            _G.UI.setAttribute = orig_setAttribute
        end)

        it("on_game_over event triggers overlay", function()
            -- Register the event handler (normally done in onLoad)
            Events.on("on_game_over", function(data)
                UI_Decision.show_game_over(data.winner, data.reason)
            end, { source_id = "test_game_over_ui", priority = 10 })

            local attr_calls = {}
            local orig_setAttribute = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, val)
                table.insert(attr_calls, { id = id, attr = attr, val = val })
            end

            Events.fire("on_game_over", { winner = "player2", reason = "empty_deck" })

            local found_overlay = false
            for _, call in ipairs(attr_calls) do
                if call.id == "gameOverOverlay" and call.attr == "active" and call.val == "true" then
                    found_overlay = true
                end
            end
            assert.is_true(found_overlay)

            _G.UI.setAttribute = orig_setAttribute
        end)
    end)

    -- =========================================================
    -- Integration
    -- =========================================================

    describe("integration", function()
        it("full claim flow: claim order → unit click → display click", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end

            make_unit("u1", "player1", { guid = "guid_u1", position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            State.relic_display = { relic_name }
            State.relic_deck = {}
            State.active_player = "player1"
            State.initiative = "player1"

            -- Resolve claim order automatically
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    State._decision_auto_resolver = nil
                    return "player1"
                end
            end

            Endgame.process_end_phase(function() end)

            -- Now pending decision is relic_claim for player1
            local d = State.pending_decision
            assert.is_not_nil(d)
            assert.are.equal("relic_claim", d.type)

            -- Step 1: click the unit
            local unit_obj = make_obj("guid_u1")
            onClaimUnitClick(unit_obj, "White", false)

            -- Should be in source sub-step
            assert.are.equal("source", UI_Decision.get_relic_claim_sub_step())

            -- Step 2: click a display relic
            Bridge._unit_buttons = {
                { guid = "relic_card_guid", btn_type = "relic_display", relic_name = relic_name },
            }
            local relic_obj = make_obj("relic_card_guid")
            onRelicDisplayClick(relic_obj, "White", false)

            -- Relic should be claimed
            local unit = State.units["u1"]
            local has_relic = false
            if unit and unit.attachments then
                for _, att in ipairs(unit.attachments) do
                    if att == relic_name then
                        has_relic = true
                    end
                end
            end
            assert.is_true(has_relic)
        end)

        it("no husks auto-advances via callback", function()
            State.husks = {}
            State.current_phase = "end_phase"

            local callback_called = false
            Endgame.process_end_phase(function()
                callback_called = true
            end)
            assert.is_true(callback_called)
        end)

        it("win during claims triggers game over", function()
            local relic_name = find_relic_name()
            if not relic_name then
                pending("no relic found in CARD_DB")
                return
            end

            make_unit("u1", "player1", { guid = "guid_u1", position = { 0, 1, 0 } })
            make_husk("h1", { position = { 0, 1, 0 } })
            State.relic_display = { relic_name }
            State.relic_deck = {}
            State.players.player1.mastery = 35
            State.active_player = "player1"
            State.initiative = "player1"

            -- Auto-resolve: claim order, then player1 claims
            State._decision_auto_resolver = function(data)
                if data.type == "end_phase_claim_order" then
                    return "player1"
                end
                if data.type == "relic_claim" and data.player_key == "player1" then
                    local ctx = data.context
                    if ctx.claimable and #ctx.claimable > 0 then
                        return {
                            unit_id = ctx.claimable[1].unit_id,
                            husk_id = ctx.claimable[1].husk_id,
                            source = { type = "display", relic_name = relic_name },
                        }
                    end
                end
                return { pass = true }
            end

            Endgame.process_end_phase()

            -- After claiming, mastery should be 45 (35 + 10), triggering win
            -- (relic_dominance may also trigger since all husks gone + p1 has only relic)
            assert.are.equal("game_over", State.current_phase)
            assert.is_not_nil(State.game_result)
            assert.are.equal("player1", State.game_result.winner)
        end)

        it("phases.advance passes callback so end phase auto-advances", function()
            State.husks = {}
            State.current_phase = "action"
            State.round = 1
            -- Provide enough deck cards so refresh draw doesn't trigger deck-empty loss
            State.players.player1.deck = { "c1", "c2", "c3", "c4" }
            State.players.player2.deck = { "c1", "c2", "c3", "c4" }

            local reached_refresh = false
            Events.on("on_phase_change", function(_, new)
                if new == "refresh" then
                    reached_refresh = true
                end
            end, { source_id = "test_auto_advance" })

            Phases.advance()

            -- Should have gone end_phase → (no husks, no win) → refresh
            assert.is_true(reached_refresh)
        end)
    end)
end)
