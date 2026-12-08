-- Tests for lua/ui.lua (engine HUD)
require("spec.tts_mock")
require("lua.config")
-- CARD_DB: the D7 swap-target width budget is driven by the widest UNIT name
-- the pool can produce (see widest_unit_name), so this file's prompt sizing
-- depends on the card data being loaded, not on whichever spec file happened
-- to require it first.
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.movement")
require("lua.geometry")
require("lua.terrain")
require("lua.placement")
require("lua.phases")
require("lua.ui")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    -- The five direct-call confirm dialogs latch state that snapshot()/
    -- restore() CANNOT reach: _bid_confirm / _deploy_confirm / _place_confirm
    -- / _equip_confirm are file-local upvalues inside lua/ui.lua, not fields
    -- on the UI_Decision table. onDecisionBtn1/2 consult all five (ui.lua
    -- :3487-3517 / :3572-3592) BEFORE they ever look at
    -- State.pending_decision, so one test that ends mid-confirm hijacks every
    -- later button test in the file -- it resolves the stale dialog and
    -- returns. Clear them here, before restore() puts the real
    -- UI_Decision.resolve back for the next test.
    --
    -- pcall'd, and restore() runs UNCONDITIONALLY afterwards (S24 Stage 4
    -- review, MAJOR): these are real production calls, and busted stops a hook
    -- at its first error. An unguarded throw here would skip restore() and
    -- silently switch the isolation harness OFF for the remainder of the file
    -- -- turning one failure into a cascade with no indication of the cause.
    -- Same guarded-terminal rule the engine follows (G1): guard the work, run
    -- the terminal no matter what.
    local ok, err = pcall(function()
        UI_Decision._placement_pending = nil
        if UI_Decision.is_bid_confirm_active() then
            UI_Decision.resolve_bid_confirm("cancel")
        end
        if UI_Decision.is_deploy_confirm_active() then
            UI_Decision.resolve_deploy_confirm("cancel")
        end
        if UI_Decision.is_place_confirm_active() then
            UI_Decision.resolve_place_confirm("cancel")
        end
        if UI_Decision.is_equip_confirm_active() then
            UI_Decision.resolve_equip_confirm("cancel")
        end
    end)
    _tts_mock.restore()
    if not ok then
        error(err)
    end
end)

describe("UI_Engine", function()
    local ui_calls

    before_each(function()
        State.init()
        Events.reset()
        ui_calls = {}
        -- Capture UI.setAttribute calls
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        _G.UI.setXml = function() end
        _G.UI.getXml = function()
            return "<Panel />"
        end
    end)

    it("init calls UI.setXml with engine XML appended", function()
        local xml_set = nil
        _G.UI.setXml = function(xml)
            xml_set = xml
        end
        UI_Engine.init()
        assert.is_not_nil(xml_set)
        assert.truthy(xml_set:find("engineHud"))
        assert.truthy(xml_set:find("enginePrompt"))
        assert.truthy(xml_set:find("engineSkills"))
    end)

    it("init no longer emits the deleted top-row buttons", function()
        local xml_set = nil
        _G.UI.setXml = function(xml)
            xml_set = xml
        end
        UI_Engine.init()
        assert.is_nil(xml_set:find("engineButtons"))
        assert.is_nil(xml_set:find("engineAdvancePhase"))
        assert.is_nil(xml_set:find("engineEndActivation"))
        assert.is_nil(xml_set:find("enginePassPlayer"))
    end)

    it("show sets engineHud active to true", function()
        UI_Engine.show()
        assert.are.equal(1, #ui_calls)
        assert.are.equal("engineHud", ui_calls[1].id)
        assert.are.equal("active", ui_calls[1].attr)
        assert.are.equal("true", ui_calls[1].val)
    end)

    it("hide sets engineHud active to false", function()
        UI_Engine.hide()
        assert.are.equal(1, #ui_calls)
        assert.are.equal("engineHud", ui_calls[1].id)
        assert.are.equal("false", ui_calls[1].val)
    end)

    it("update sets round text from State", function()
        State.round = 3
        UI_Engine.update()
        local found = false
        for _, c in ipairs(ui_calls) do
            if c.id == "engineRound" and c.attr == "text" then
                assert.are.equal("Round: 3", c.val)
                found = true
            end
        end
        assert.is_true(found, "engineRound text not set")
    end)

    it("update sets phase text", function()
        State.current_phase = "action"
        UI_Engine.update()
        local found = false
        for _, c in ipairs(ui_calls) do
            if c.id == "enginePhase" and c.attr == "text" then
                assert.are.equal("Phase: ACTION", c.val)
                found = true
            end
        end
        assert.is_true(found, "enginePhase text not set")
    end)

    it("update sets active player text", function()
        State.active_player = "player2"
        UI_Engine.update()
        local found = false
        for _, c in ipairs(ui_calls) do
            if c.id == "engineActivePlayer" and c.attr == "text" then
                assert.are.equal("P2 Turn", c.val)
                found = true
            end
        end
        assert.is_true(found, "active player text not set")
    end)

    it("update sets player echo and mastery", function()
        State.players.player1.echo = 4
        State.players.player1.mastery = 12
        State.players.player2.echo = 6
        State.players.player2.mastery = 8
        UI_Engine.update()
        local p1_found, p2_found = false, false
        for _, c in ipairs(ui_calls) do
            if c.id == "engineP1Info" and c.attr == "text" then
                -- S51 / CA-36: State.init() seeds initiative = "player1" but
                -- leaves initiative_assigned false -- nobody HOLDS it before
                -- the setup bid, so no [INIT] marker on either cell.
                assert.are.equal("P1  Echo: 4  Mastery: 12", c.val)
                p1_found = true
            end
            if c.id == "engineP2Info" and c.attr == "text" then
                assert.are.equal("P2  Echo: 6  Mastery: 8", c.val)
                p2_found = true
            end
        end
        assert.is_true(p1_found, "P1 info not set")
        assert.is_true(p2_found, "P2 info not set")
    end)

    it("update sets hint text for each phase", function()
        for _, phase in ipairs({ "setup", "refresh", "deploy", "action", "end_phase", "game_over" }) do
            State.current_phase = phase
            ui_calls = {}
            UI_Engine.update()
            local found = false
            for _, c in ipairs(ui_calls) do
                if c.id == "engineHintText" and c.attr == "text" then
                    assert.is_true(#c.val > 0, "hint text empty for " .. phase)
                    found = true
                end
            end
            assert.is_true(found, "engineHintText not set for " .. phase)
        end
    end)

    -- =========================================================
    -- C#8. "setup" is not one situation. Under the S25 Stage B order it spans
    -- the terrain-order roll, terrain placement, husk placement, two
    -- mulligans, the setup bid, the bid winner's choice and the deployment
    -- corner -- and every one of them got the same sentence, "Load decks and
    -- select seekers, then click Start the Game", which stops being true the
    -- instant the game starts. A screenshot pass (2026-08-13) caught it live:
    -- the hint was still offering to start a game that was already running,
    -- during terrain placement.
    --
    -- 🔴 RESOLUTION ORDER: the pending DECISION first, `Placement.drops_open()`
    -- second, and `State.placement.stage` never on its own. placement.lua:1543
    -- documents why: `activate()` writes a terrain stage BEFORE the
    -- asynchronous D2 terrain-order roll, so between activate() and start()
    -- the stage says "terrain_1" while the drop channel is shut and the actual
    -- situation is "roll your d20". A stage-first resolver tells the player to
    -- drag terrain they are not yet allowed to drop -- reproducing, in the
    -- hint line, the exact bug that made main.lua's `stage ~= "done"` drop
    -- gate wrong.
    -- =========================================================
    describe("the setup hint tracks the sub-state (C#8)", function()
        ---@return string
        local function hint()
            ui_calls = {}
            UI_Engine.update()
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == "engineHintText" and c.attr == "text" then
                    found = c.val
                end
            end
            assert.is_not_nil(found, "no hint was painted at all")
            return found
        end

        before_each(function()
            State.current_phase = "setup"
            State.pending_decision = nil
            State.placement = nil
        end)

        it("before the game starts, still says how to start it", function()
            assert.truthy(hint():find("Start the Game", 1, true), hint())
        end)

        it("the setup_ready prompt keeps the start instruction", function()
            State.pending_decision = { type = "setup_ready", player_key = "player1", context = {} }
            assert.truthy(hint():find("Start the Game", 1, true), hint())
        end)

        it("🔴 the terrain-order roll wins over the terrain stage underneath it", function()
            -- The window placement.lua:1543 describes: stage already reads a
            -- terrain stage, the drop channel is still SHUT, and what the
            -- player must actually do is roll a d20.
            State.placement = { stage = "terrain_1", turn = 1, _drops_open = false }
            State.pending_decision = {
                type = "setup_bid_tiebreak_roll",
                player_key = "player1",
                context = { label = "TERRAIN ORDER", roll_for = "player1" },
            }
            local h = hint()
            assert.truthy(h:find("d20", 1, true), "the hint ignores the roll it is standing in: " .. h)
            assert.is_nil(
                h:lower():find("drag", 1, true),
                "the hint tells the player to drag terrain the drop channel will refuse: " .. h
            )
        end)

        it("the bid tiebreak roll is not the terrain-order roll", function()
            State.pending_decision = {
                type = "setup_bid_tiebreak_roll",
                player_key = "player1",
                context = { roll_for = "player1" },
            }
            local h = hint()
            assert.truthy(h:find("d20", 1, true), h)
            assert.is_nil(h:lower():find("terrain", 1, true), "an unlabelled roll-off is the BID tiebreak: " .. h)
        end)

        it("terrain placement, once the drop channel is actually open", function()
            State.placement = { stage = "terrain_1", turn = 1, _drops_open = true }
            local h = hint()
            assert.truthy(h:lower():find("terrain", 1, true), h)
            assert.truthy(h:find("Skip rest", 1, true), "the way OUT of terrain placement is unmentioned: " .. h)
        end)

        it("husk placement is its own sub-state", function()
            State.placement = { stage = "husks", turn = 1, _drops_open = true }
            local h = hint()
            assert.truthy(h:lower():find("husk", 1, true), h)
            assert.is_nil(h:find("Skip rest", 1, true), "husks cannot be skipped -- all four are placed: " .. h)
        end)

        it("does NOT read the stage without the channel", function()
            -- The same stage string, the same absence of a decision, and the
            -- only difference is the channel. A resolver keyed on the stage
            -- cannot tell these two apart.
            State.placement = { stage = "terrain_1", turn = 1, _drops_open = true }
            local open = hint()
            State.placement._drops_open = false
            local shut = hint()
            assert.are_not.equal(open, shut, "the hint is reading State.placement.stage on its own: " .. open)
        end)

        it("mulligan", function()
            State.pending_decision = {
                type = "mulligan",
                player_key = "player1",
                context = { mulligan_count = 0, hand = {} },
            }
            assert.truthy(hint():lower():find("mulligan", 1, true), hint())
        end)

        it("the setup bid", function()
            State.pending_decision = { type = "setup_bid", player_key = "player1", context = {} }
            local h = hint()
            assert.truthy(h:lower():find("bid", 1, true), h)
            assert.truthy(h:lower():find("face%-down"), "the bid is blind, and that is the whole mechanic: " .. h)
        end)

        it("the bid winner's choice", function()
            State.pending_decision = {
                type = "setup_bid_choice",
                player_key = "player1",
                context = { options = { "deployment_zone", "initiative" } },
            }
            local h = hint():lower()
            assert.truthy(h:find("initiative", 1, true), h)
            assert.truthy(h:find("corner", 1, true) or h:find("zone", 1, true), h)
        end)

        it("the deployment corner", function()
            State.pending_decision = { type = "deployment_zone_choice", player_key = "player1", context = {} }
            assert.truthy(hint():lower():find("corner", 1, true), hint())
        end)

        it("every sub-state says something different", function()
            local seen = {}
            local states = {
                ready = function() end,
                terrain_order = function()
                    State.placement = { stage = "terrain_1", _drops_open = false }
                    State.pending_decision = { type = "setup_bid_tiebreak_roll", context = { label = "TERRAIN ORDER" } }
                end,
                terrain = function()
                    State.placement = { stage = "terrain_1", _drops_open = true }
                end,
                husks = function()
                    State.placement = { stage = "husks", _drops_open = true }
                end,
                bid_tiebreak = function()
                    State.pending_decision = { type = "setup_bid_tiebreak_roll", context = {} }
                end,
                mulligan = function()
                    State.pending_decision = { type = "mulligan", context = {} }
                end,
                setup_bid = function()
                    State.pending_decision = { type = "setup_bid", context = {} }
                end,
                bid_choice = function()
                    State.pending_decision = { type = "setup_bid_choice", context = {} }
                end,
                zone = function()
                    State.pending_decision = { type = "deployment_zone_choice", context = {} }
                end,
            }
            for name, setup in pairs(states) do
                State.pending_decision = nil
                State.placement = nil
                setup()
                local h = hint()
                assert.is_nil(
                    seen[h],
                    "two setup sub-states share a hint (" .. tostring(seen[h]) .. " / " .. name .. "): " .. h
                )
                seen[h] = name
            end
        end)

        it("a sub-state the resolver does not know still gets a hint", function()
            -- HINT_TEXTS.setup is no longer a string, and the reader must not
            -- paint a table (or an empty line) when it falls off the end.
            State.pending_decision = { type = "some_future_setup_prompt", player_key = "player1", context = {} }
            local h = hint()
            assert.is_string(h)
            assert.is_true(#h > 0, "the hint line went blank on an unrecognised setup decision")
        end)

        it("the other phases are untouched by the setup split", function()
            State.current_phase = "action"
            assert.truthy(hint():find("End Activation", 1, true), hint())
        end)
    end)

    it("the XML placeholder hint does not name a button deleted in 2H-22", function()
        -- engineHintText's `text=` attribute is what shows between UI.setXml
        -- and the first UI_Engine.update(). It still advertised "Advance
        -- Phase", a button the 2H-22 HUD slim-down deleted -- so the very
        -- first thing a fresh table said was to press something that is not
        -- there. The three globals are already asserted gone above; this is
        -- the last place the name survived.
        --
        -- Reads the ATTRIBUTE, not the whole document: the XML carries prose
        -- comments, and one of them has to be able to say which button was
        -- removed without failing the test that removed it.
        local xml_set = nil
        _G.UI.setXml = function(xml)
            xml_set = xml
        end
        UI_Engine.init()
        local placeholder = xml_set:match('id="engineHintText".-text="([^"]*)"')
        assert.is_not_nil(placeholder, "engineHintText has no text= placeholder at all")
        assert.is_nil(
            placeholder:find("Advance Phase", 1, true),
            "the placeholder hint names a deleted button: " .. placeholder
        )
    end)
end)

describe("removed top-row HUD globals", function()
    -- The Phase 2H-22 HUD slim-down deleted the engineButtons row.
    -- These globals must no longer exist; their phase/activation/seat
    -- duties are handled by setup_ready prompt, the prompt panel's
    -- End Activation button, and Phases._action_after_activation
    -- auto-swap respectively.
    it("onAdvancePhase global is removed", function()
        assert.is_nil(_G.onAdvancePhase)
    end)

    it("onEndActivation global is removed", function()
        assert.is_nil(_G.onEndActivation)
    end)

    it("onPassToPlayer global is removed", function()
        assert.is_nil(_G.onPassToPlayer)
    end)
end)

describe("UI_Decision", function()
    local ui_calls

    before_each(function()
        State.init()
        Events.reset()
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        _G.UI.setXml = function() end
        _G.UI.getXml = function()
            return ""
        end
        _G.Bridge = nil
    end)

    local function find_call(id, attr)
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                return c
            end
        end
        return nil
    end

    -- Like find_call but returns the LAST matching call — needed when a
    -- handler sets an attribute more than once (e.g. _show_hud_prompt hides
    -- engineSkills, then _show_skill_panel re-activates it). Suffixed to avoid
    -- shadowing the per-describe `find_last_call` locals defined further down.
    local function find_last_call_shared(id, attr)
        local found = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c
            end
        end
        return found
    end

    it("_show_setup_ready activates enginePrompt with Start the Game btn1 and no btn2", function()
        local d = {
            type = "setup_ready",
            player_key = "player1",
            context = {},
        }
        UI_Decision._show_setup_ready(d)
        local prompt = find_call("enginePrompt", "active")
        assert.is_not_nil(prompt)
        assert.are.equal("true", prompt.val)
        local text = find_call("enginePromptText", "text")
        assert.is_not_nil(text)
        assert.truthy(text.val:find("Start the Game"))
        local btn1 = find_call("enginePromptBtn1", "text")
        assert.is_not_nil(btn1)
        assert.are.equal("Start the Game", btn1.val)
        local btn2_active = find_call("enginePromptBtn2", "active")
        assert.is_not_nil(btn2_active)
        assert.are.equal("false", btn2_active.val)
    end)

    -- S25 Stage B review (G3): after D1 this button no longer begins the
    -- mulligan. It runs the deck scan, then Phases.start_game ->
    -- Placement.activate, whose FIRST act is the D2 terrain-order d20 roll-off
    -- (placement.lua:1052); terrain and husk placement follow, and only then
    -- the mulligan and the setup bid. The pre-D1 wording ("...to begin mulligan
    -- and bid") was the first sentence a player read about the new sequence, it
    -- named the wrong step, and it handed them a die-roll prompt nothing had
    -- mentioned.
    it("_show_setup_ready describes the POST-D1 order -- terrain roll first, mulligan later", function()
        UI_Decision._show_setup_ready({
            type = "setup_ready",
            player_key = "player1",
            context = {},
        })
        local text = find_call("enginePromptText", "text")
        assert.is_not_nil(text)
        local lower = text.val:lower()
        local terrain_at = lower:find("terrain")
        assert.is_truthy(terrain_at, "the prompt must say the button starts terrain placement: " .. text.val)
        assert.is_truthy(lower:find("roll"), "the very next prompt is a d20 roll-off -- say so before it appears")
        local mulligan_at = lower:find("mulligan")
        if mulligan_at then
            assert.is_true(
                mulligan_at > terrain_at,
                "mulligan must be described as coming AFTER terrain, not as what the button begins"
            )
        end
    end)

    it("setup_ready btn1 resolves to start_game choice", function()
        local resolved_choice = nil
        State.pending_decision = {
            type = "setup_ready",
            player_key = "player1",
            context = {},
            callback = function(c)
                resolved_choice = c
            end,
        }
        onDecisionBtn1()
        assert.are.equal("start_game", resolved_choice)
    end)

    it("UI_Decision.show dispatches setup_ready to _show_setup_ready", function()
        local d = {
            type = "setup_ready",
            player_key = "player1",
            context = {},
        }
        UI_Decision.show(d)
        local btn1 = find_call("enginePromptBtn1", "text")
        assert.is_not_nil(btn1)
        assert.are.equal("Start the Game", btn1.val)
    end)

    it("_show_mulligan activates enginePrompt with text and two buttons", function()
        local d = {
            type = "mulligan",
            player_key = "player1",
            context = { hand = { "A", "B", "C" }, mulligan_count = 1 },
        }
        UI_Decision._show_mulligan(d)
        local prompt = find_call("enginePrompt", "active")
        assert.is_not_nil(prompt)
        assert.are.equal("true", prompt.val)
        local text = find_call("enginePromptText", "text")
        assert.is_not_nil(text)
        assert.truthy(text.val:find("MULLIGAN"))
        assert.truthy(text.val:find("3 cards"))
        local btn1 = find_call("enginePromptBtn1", "text")
        assert.is_not_nil(btn1)
        assert.are.equal("Keep Hand", btn1.val)
        local btn2 = find_call("enginePromptBtn2", "text")
        assert.is_not_nil(btn2)
        assert.are.equal("Mulligan", btn2.val)
    end)

    it("_show_setup_bid_cards activates prompt with text only (no buttons)", function()
        local d = { type = "setup_bid", player_key = "player1", context = {} }
        UI_Decision._show_setup_bid_cards(d)
        local prompt = find_call("enginePrompt", "active")
        assert.is_not_nil(prompt)
        assert.are.equal("true", prompt.val)
        local text = find_call("enginePromptText", "text")
        assert.truthy(text.val:find("SETUP BID"))
        local btn1 = find_call("enginePromptBtn1", "active")
        assert.is_not_nil(btn1)
        assert.are.equal("false", btn1.val)
        local btn2 = find_call("enginePromptBtn2", "active")
        assert.is_not_nil(btn2)
        assert.are.equal("false", btn2.val)
    end)

    it("_show_setup_bid_choice shows two-button choice", function()
        local d = { type = "setup_bid_choice", player_key = "player1", context = {} }
        UI_Decision._show_setup_bid_choice(d)
        local btn1 = find_call("enginePromptBtn1", "text")
        assert.are.equal("Deployment Zone", btn1.val)
        local btn2 = find_call("enginePromptBtn2", "text")
        assert.are.equal("Initiative", btn2.val)
    end)

    it("_show_initiative_bid_challenger shows Pass button and prompt text", function()
        local d = { type = "initiative_bid_challenger", player_key = "player1", context = {} }
        UI_Decision._show_initiative_bid_challenger(d)
        local text = find_call("enginePromptText", "text")
        assert.truthy(text.val:find("INITIATIVE BID"))
        local btn1 = find_call("enginePromptBtn1", "text")
        assert.are.equal("Pass", btn1.val)
        local btn2_active = find_call("enginePromptBtn2", "active")
        assert.are.equal("false", btn2_active.val)
    end)

    it("_show_initiative_bid_holder shows a Forfeit button", function()
        local d = { type = "initiative_bid_holder", player_key = "player2", context = {} }
        UI_Decision._show_initiative_bid_holder(d)
        local text = find_call("enginePromptText", "text")
        assert.truthy(text.val:find("INITIATIVE DEFENSE", 1, true))
        local btn1 = find_call("enginePromptBtn1", "text")
        assert.are.equal("Forfeit", btn1.val)
    end)

    -- S25 Stage C (D12). This test asserted the OPPOSITE until 2026-08-08: it
    -- required "Flame Strike" to appear in the prompt. That was pinning an
    -- unconditional breach of game_rules.md:102 / :117 ("place one card
    -- face-down. Reveal simultaneously") -- and a text leak is strictly worse
    -- than a face-up card on the table, because a player can decline to look
    -- at the table but not at their own prompt.
    --
    -- The context field is gone at source (bidding.lua), but the renderer is
    -- fed one here anyway: a renderer that only stays clean because its caller
    -- stopped supplying the value is one merge away from leaking again, and
    -- nothing else in the file would notice.
    it("_show_initiative_bid_holder NEVER prints the challenger's card, even if handed one", function()
        UI_Decision._show_initiative_bid_holder({
            type = "initiative_bid_holder",
            player_key = "player2",
            context = { challenger = "player1", challenger_card = "Flame Strike" },
        })
        local text = find_call("enginePromptText", "text")
        assert.is_nil(
            text.val:find("Flame Strike", 1, true),
            "the holder's prompt names the face-down challenger bid: " .. text.val
        )
    end)

    it("_show_initiative_bid_holder says the challenger's bid is face-down", function()
        UI_Decision._show_initiative_bid_holder({
            type = "initiative_bid_holder",
            player_key = "player2",
            context = { challenger = "player1" },
        })
        local text = find_call("enginePromptText", "text")
        assert.truthy(
            text.val:lower():find("face-down", 1, true),
            "a holder who is not told the bid is hidden reads the missing name as a bug: " .. text.val
        )
    end)

    -- S25 Stage B: Bidding.roll_off is generic, and Placement reuses the
    -- setup_bid_tiebreak_roll decision type for the D2 terrain-order roll --
    -- which, under the reordered setup, is the FIRST thing a player sees,
    -- before any bid exists to be tied. context.label (Bidding.roll_off's
    -- opts.label, "TERRAIN ORDER" from placement.lua) has to reach the prompt
    -- or the player is told they are breaking a tie that has not happened.
    -- S99 F4 (seen live): Answer the Call's spot prompt read "drag Sigrith
    -- Andravos to the destination" -- the ally, while what arrives is the unit
    -- from the hand. A slot may say what its drag marks (context.drag_goal).
    describe("_show_spell_slot_position drag instruction (S99 F4)", function()
        before_each(function()
            State.units = State.units or {}
            State.units.f4_ally = { card_name = "Sigrith Andravos", owner = "player1" }
        end)

        after_each(function()
            State.units.f4_ally = nil
        end)

        it("ends with 'to the destination' by default", function()
            UI_Decision._show_spell_slot_position({
                type = "action_select_spell_slot_position",
                context = { prompt = "Probe (bound)", unit_id = "f4_ally" },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(
                text.val:find("Probe (bound) — drag Sigrith Andravos to the destination", 1, true),
                text.val
            )
        end)

        it("ends with the slot's drag_goal when it has one", function()
            local goal = "to where the new unit arrives"
            UI_Decision._show_spell_slot_position({
                type = "action_select_spell_slot_position",
                context = { prompt = "Probe (bound)", unit_id = "f4_ally", drag_goal = goal },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(
                text.val:find("Probe (bound) — drag Sigrith Andravos to where the new unit arrives", 1, true),
                text.val
            )
            assert.is_nil(text.val:find("to the destination", 1, true), text.val)
        end)
    end)

    describe("_show_setup_bid_tiebreak_roll label branch (S25 Stage B / D2)", function()
        it("renders the terrain-order wording when context.label is supplied", function()
            UI_Decision._show_setup_bid_tiebreak_roll({
                type = "setup_bid_tiebreak_roll",
                player_key = "player1",
                context = { roll_for = "player1", label = "TERRAIN ORDER" },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("TERRAIN ORDER"))
            assert.truthy(text.val:find("roll your d20"))
            -- The player must learn WHAT the roll decides, not just that it happened.
            assert.truthy(text.val:lower():find("terrain first"))
            assert.is_nil(text.val:find("TIEBREAK"))
        end)

        it("keeps the TIEBREAK wording when no label is supplied", function()
            UI_Decision._show_setup_bid_tiebreak_roll({
                type = "setup_bid_tiebreak_roll",
                player_key = "player2",
                context = { roll_for = "player2" },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("TIEBREAK"))
            assert.truthy(text.val:find("roll your d20"))
            assert.is_nil(text.val:lower():find("terrain"))
        end)

        -- ROLL_OFF_STAKES is keyed on the label string, so a future roll-off
        -- (or a reworded one) lands here. It must still say what the roll is
        -- for rather than falling back to a bare "roll your d20".
        it("a labelled roll-off with no stakes entry still states the rule", function()
            UI_Decision._show_setup_bid_tiebreak_roll({
                type = "setup_bid_tiebreak_roll",
                player_key = "player1",
                context = { roll_for = "player1", label = "SOME FUTURE ROLL" },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("SOME FUTURE ROLL"))
            assert.truthy(text.val:find("Highest roll wins"))
        end)
    end)

    it("resolve hides enginePrompt and forwards the choice", function()
        local resolved_choice = nil
        State.pending_decision = {
            type = "setup_bid_choice",
            player_key = "player1",
            context = {},
            callback = function(c)
                resolved_choice = c
            end,
        }
        UI_Decision.resolve("initiative")
        local prompt = find_call("enginePrompt", "active")
        assert.is_not_nil(prompt)
        assert.are.equal("false", prompt.val)
        assert.are.equal("initiative", resolved_choice)
    end)

    it("onDecisionCard1-7 globals no longer exist", function()
        for i = 1, 7 do
            assert.is_nil(_G["onDecisionCard" .. i])
        end
    end)

    it("ENGINE_XML contains prompt element IDs", function()
        local xml = UI_Engine.get_xml()
        assert.truthy(xml:find("enginePrompt"))
        assert.truthy(xml:find("enginePromptText"))
        assert.truthy(xml:find("enginePromptBtn1"))
        assert.truthy(xml:find("enginePromptBtn2"))
    end)

    it("_show_deploy_select shows prompt with deployable count and echo", function()
        State.players.player1.echo = 8
        local d = {
            type = "deploy_select",
            player_key = "player1",
            context = { deployable = { { card_name = "A", echo_cost = 3 }, { card_name = "B", echo_cost = 5 } } },
        }
        UI_Decision._show_deploy_select(d)
        local text = find_call("enginePromptText", "text")
        assert.is_not_nil(text)
        assert.truthy(text.val:find("DEPLOY"))
        assert.truthy(text.val:find("2 deployable"))
        assert.truthy(text.val:find("8 echo"))
        local btn1 = find_call("enginePromptBtn1", "text")
        assert.are.equal("Pass", btn1.val)
        local btn2 = find_call("enginePromptBtn2", "active")
        assert.are.equal("false", btn2.val)
    end)

    it("deploy_select btn1 resolves done_staging (Phases handler maps to pass when 0 staged)", function()
        local resolved_choice = nil
        State.pending_decision = {
            type = "deploy_select",
            player_key = "player1",
            context = { deployable = {}, staged = {} },
            callback = function(c)
                resolved_choice = c
            end,
        }
        onDecisionBtn1()
        assert.are.equal("done_staging", resolved_choice)
    end)

    it("UI_Decision.get_xml returns game-over overlay only, no handoff/dialog/card panels", function()
        local xml = UI_Decision.get_xml()
        assert.truthy(xml:find("gameOverOverlay"))
        assert.is_nil(xml:find("decisionHandoff"))
        assert.is_nil(xml:find("decisionDialog"))
        assert.is_nil(xml:find("decisionCard"))
    end)

    describe("skill panel", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        it("shows the panel collapsed by default for available skills", function()
            UI_Decision._show_skill_panel({
                { skill_name = "Heal", ap_cost = 1, level = 3 },
                { skill_name = "Smite", ap_cost = 2, level = 1 },
            })
            local panel_active = find_last_call("engineSkills", "active")
            assert.is_not_nil(panel_active)
            assert.are.equal("true", panel_active.val)

            -- Toggle button labeled with the count and a collapsed-arrow.
            local toggle_text = find_last_call("engineSkillsToggle", "text")
            assert.is_not_nil(toggle_text)
            assert.truthy(toggle_text.val:find("Skills %(2%)"))
            assert.truthy(toggle_text.val:find("▶"))

            -- Skill buttons are populated with their labels …
            local btn1_text = find_last_call("engineSkillBtn1", "text")
            assert.are.equal("Heal (1 AP)", btn1_text.val)
            local btn2_text = find_last_call("engineSkillBtn2", "text")
            assert.are.equal("Smite (2 AP)", btn2_text.val)

            -- … but inactive (hidden) until the user toggles open.
            local btn1_active = find_last_call("engineSkillBtn1", "active")
            assert.are.equal("false", btn1_active.val)
            local btn2_active = find_last_call("engineSkillBtn2", "active")
            assert.are.equal("false", btn2_active.val)

            assert.is_false(UI_Decision._is_skill_panel_expanded())
        end)

        it("hides the panel when there are no skills", function()
            UI_Decision._show_skill_panel({})
            local panel_active = find_last_call("engineSkills", "active")
            assert.is_not_nil(panel_active)
            assert.are.equal("false", panel_active.val)
        end)

        it("expanding via toggle activates skill buttons and flips the arrow", function()
            UI_Decision._show_skill_panel({
                { skill_name = "Heal", ap_cost = 1 },
                { skill_name = "Smite", ap_cost = 2 },
            })

            UI_Decision._toggle_skill_panel()

            assert.is_true(UI_Decision._is_skill_panel_expanded())
            local toggle_text = find_last_call("engineSkillsToggle", "text")
            assert.truthy(toggle_text.val:find("▼"))
            -- Both populated slots become active.
            assert.are.equal("true", find_last_call("engineSkillBtn1", "active").val)
            assert.are.equal("true", find_last_call("engineSkillBtn2", "active").val)
            -- Empty slots stay hidden.
            assert.are.equal("false", find_last_call("engineSkillBtn3", "active").val)

            -- Toggling again collapses.
            UI_Decision._toggle_skill_panel()
            assert.is_false(UI_Decision._is_skill_panel_expanded())
            assert.are.equal("false", find_last_call("engineSkillBtn1", "active").val)
        end)

        it("registers skill_name per slot for click resolution", function()
            UI_Decision._show_skill_panel({
                { skill_name = "Heal", ap_cost = 1 },
                { skill_name = "Smite", ap_cost = 2 },
            })
            assert.are.equal("Heal", UI_Decision._skill_slot(1))
            assert.are.equal("Smite", UI_Decision._skill_slot(2))
            assert.is_nil(UI_Decision._skill_slot(3))
        end)

        it("supports up to 6 populated skill slots when expanded", function()
            UI_Decision._show_skill_panel({
                { skill_name = "S1", ap_cost = 1 },
                { skill_name = "S2", ap_cost = 1 },
                { skill_name = "S3", ap_cost = 1 },
                { skill_name = "S4", ap_cost = 1 },
                { skill_name = "S5", ap_cost = 1 },
                { skill_name = "S6", ap_cost = 1 },
            })
            UI_Decision._toggle_skill_panel()

            for i = 1, 6 do
                local id = "engineSkillBtn" .. i
                local text_call = find_last_call(id, "text")
                assert.is_not_nil(text_call, "expected text setAttribute for " .. id)
                assert.are.equal("S" .. i .. " (1 AP)", text_call.val)
                local active_call = find_last_call(id, "active")
                assert.is_not_nil(active_call, "expected active setAttribute for " .. id)
                assert.are.equal("true", active_call.val)
                assert.are.equal("S" .. i, UI_Decision._skill_slot(i))
            end

            -- Toggle text reports the count without an overflow hint.
            local toggle_text = find_last_call("engineSkillsToggle", "text")
            assert.is_not_nil(toggle_text)
            assert.truthy(toggle_text.val:find("Skills %(6%)"))
            assert.is_nil(toggle_text.val:find("hidden"))
        end)

        it("re-showing the panel resets to collapsed even if previously expanded", function()
            UI_Decision._show_skill_panel({
                { skill_name = "Smite", ap_cost = 2 },
            })
            UI_Decision._toggle_skill_panel()
            assert.is_true(UI_Decision._is_skill_panel_expanded())

            -- Simulate the next action_choose_action prompt re-populating.
            UI_Decision._show_skill_panel({
                { skill_name = "Smite", ap_cost = 2 },
            })
            assert.is_false(UI_Decision._is_skill_panel_expanded())
        end)

        it("onSkillsToggle no-ops when no skills are registered", function()
            UI_Decision._show_skill_panel({})
            assert.has_no.errors(function()
                onSkillsToggle()
            end)
            assert.is_false(UI_Decision._is_skill_panel_expanded())
        end)

        it("onSkillBtn1Click resolves action_choose_action with skill action", function()
            local resolved
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = { unit_id = "u1" },
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_skill_panel({
                { skill_name = "Smite", ap_cost = 2 },
            })

            onSkillBtn1Click()

            assert.is_not_nil(resolved)
            assert.are.equal("skill", resolved.action)
            assert.are.equal("Smite", resolved.skill_name)
        end)

        it("onSkillBtn1Click resolves action_granted_ap_choose with skill action (Phase 2H-53)", function()
            local resolved
            State.pending_decision = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = { unit_id = "ally" },
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_skill_panel({
                { skill_name = "Heal", ap_cost = 1 },
            })

            onSkillBtn1Click()

            assert.is_not_nil(resolved)
            assert.are.equal("skill", resolved.action)
            assert.are.equal("Heal", resolved.skill_name)
        end)

        it("onSkillBtn1Click is a no-op when no decision is pending", function()
            State.pending_decision = nil
            UI_Decision._show_skill_panel({
                { skill_name = "Smite", ap_cost = 2 },
            })
            assert.has_no.errors(function()
                onSkillBtn1Click()
            end)
        end)

        it("onSkillBtnNClick is a no-op for an empty slot", function()
            local resolved
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_skill_panel({
                { skill_name = "Smite", ap_cost = 2 },
            })
            onSkillBtn4Click() -- slot 4 was never populated
            assert.is_nil(resolved)
        end)

        it("collapsed panel sets engineSkills width to button-sized (160)", function()
            UI_Decision._show_skill_panel({
                { skill_name = "Heal", ap_cost = 1 },
                { skill_name = "Smite", ap_cost = 2 },
            })
            local w = find_last_call("engineSkills", "width")
            assert.is_not_nil(w)
            assert.are.equal("160", w.val)
        end)

        it("expanding the panel grows engineSkills width above the collapsed size", function()
            UI_Decision._show_skill_panel({
                { skill_name = "Heal", ap_cost = 1 },
                { skill_name = "Smite", ap_cost = 2 },
            })
            UI_Decision._toggle_skill_panel()
            local w_call = find_last_call("engineSkills", "width")
            assert.is_not_nil(w_call)
            local w_expanded = tonumber(w_call.val)
            assert.is_not_nil(w_expanded)
            assert.is_true(
                w_expanded > 160,
                "expanded width should exceed collapsed (160) but was " .. tostring(w_expanded)
            )
        end)

        it("collapsing again returns engineSkills width to 160", function()
            UI_Decision._show_skill_panel({
                { skill_name = "Heal", ap_cost = 1 },
            })
            UI_Decision._toggle_skill_panel() -- expand
            UI_Decision._toggle_skill_panel() -- collapse again
            local w = find_last_call("engineSkills", "width")
            assert.is_not_nil(w)
            assert.are.equal("160", w.val)
        end)

        it("expanded width scales with populated skill count", function()
            UI_Decision._show_skill_panel({
                { skill_name = "S1", ap_cost = 1 },
            })
            UI_Decision._toggle_skill_panel()
            local w_one = tonumber(find_last_call("engineSkills", "width").val)

            UI_Decision._show_skill_panel({
                { skill_name = "S1", ap_cost = 1 },
                { skill_name = "S2", ap_cost = 1 },
                { skill_name = "S3", ap_cost = 1 },
            })
            UI_Decision._toggle_skill_panel()
            local w_three = tonumber(find_last_call("engineSkills", "width").val)

            assert.is_true(
                w_three > w_one,
                "3-skill expanded width should exceed 1-skill expanded width (1=" .. w_one .. ", 3=" .. w_three .. ")"
            )
        end)
    end)

    describe("bid confirmation", function()
        after_each(function()
            -- Clear any leftover confirm state between tests.
            if UI_Decision.is_bid_confirm_active() then
                UI_Decision.resolve_bid_confirm("cancel")
            end
        end)

        it("show_bid_confirm shows card name with Confirm + Return buttons", function()
            UI_Decision.show_bid_confirm("player1", "FireBolt", nil)
            assert.is_true(UI_Decision.is_bid_confirm_active())
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("FireBolt"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.are.equal("Confirm", btn1.val)
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.are.equal("Return to Hand", btn2.val)
        end)

        it("onDecisionBtn1 during bid-confirm resolves the bid with the card name", function()
            local resolved_choice
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player1",
                callback = function(c)
                    resolved_choice = c
                end,
            }
            UI_Decision.show_bid_confirm("player1", "Spellcast", nil)

            onDecisionBtn1()

            assert.are.equal("Spellcast", resolved_choice)
            assert.is_false(UI_Decision.is_bid_confirm_active())
        end)

        it("onDecisionBtn2 during bid-confirm returns the card and leaves bid decision pending", function()
            local resolved_choice
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player1",
                callback = function(c)
                    resolved_choice = c
                end,
            }
            _G.Bridge = {
                return_bid_card_to_hand = function() end,
                highlight_bid_zone = function() end,
            }
            UI_Decision.show_bid_confirm("player1", "Strike", nil)

            onDecisionBtn2()

            assert.is_nil(resolved_choice, "bid must not resolve on cancel")
            assert.is_false(UI_Decision.is_bid_confirm_active())
            assert.is_not_nil(State.pending_decision, "original bid decision must still be pending")
        end)

        it("onDecisionBtn1 flips a face-up bid card to face-down before resolving", function()
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player1",
                callback = function() end,
            }
            local applied_rot = nil
            local card = {
                getRotation = function()
                    return { x = 0, y = 90, z = 0 }
                end,
                setRotation = function(_, rot)
                    applied_rot = rot
                end,
            }
            -- Lua method-call sugar: obj.setRotation(rot) becomes obj.setRotation(obj, rot).
            -- But production code uses obj.setRotation(rot) — so our mock needs to match that.
            card.setRotation = function(rot)
                applied_rot = rot
            end
            UI_Decision.show_bid_confirm("player1", "Strike", card)

            onDecisionBtn1()

            assert.is_not_nil(applied_rot, "face-up card must have its rotation set")
            assert.are.equal(180, applied_rot.z)
            assert.are.equal(90, applied_rot.y, "Y preserved so the card's facing direction is kept")
        end)

        it("onDecisionBtn1 leaves an already-face-down bid card alone", function()
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player1",
                callback = function() end,
            }
            local set_called = false
            local card = {
                getRotation = function()
                    return { x = 0, y = 90, z = 180 }
                end,
                setRotation = function()
                    set_called = true
                end,
            }
            UI_Decision.show_bid_confirm("player1", "Strike", card)

            onDecisionBtn1()

            assert.is_false(set_called, "already face-down cards should not be re-rotated")
        end)

        it("onDecisionBtn2 during bid-confirm calls Bridge.return_bid_card_to_hand", function()
            local return_args
            State.pending_decision = {
                type = "setup_bid",
                player_key = "player2",
                callback = function() end,
            }
            _G.Bridge = {
                return_bid_card_to_hand = function(pk, obj)
                    return_args = { pk = pk, obj = obj }
                end,
                highlight_bid_zone = function() end,
            }
            local fake_card = { _id = "card_handle" }
            UI_Decision.show_bid_confirm("player2", "Strike", fake_card)

            onDecisionBtn2()

            assert.are.equal("player2", return_args.pk)
            assert.are.equal(fake_card, return_args.obj)
        end)
    end)

    describe("deploy confirmation cancel routing", function()
        local saved_card_db
        before_each(function()
            saved_card_db = _G.CARD_DB
            _G.CARD_DB = {
                CancelTestUnit = { card_type = "unit", echo_cost = 3 },
                CancelTestSeeker = { card_type = "seeker", echo_cost = 0 },
            }
        end)
        after_each(function()
            _G.CARD_DB = saved_card_db
        end)

        it("routes a canceled seeker back to its seeker zone slot", function()
            -- Spy on Bridge.move_card_to_seeker_zone and the legacy
            -- return_bid_card_to_hand helper. Cancel must call the seeker
            -- helper, NOT the hand-zone helper.
            local seeker_zone_calls = {}
            local hand_calls = {}
            _G.Bridge = {
                move_card_to_seeker_zone = function(pk, guid)
                    table.insert(seeker_zone_calls, { pk = pk, guid = guid })
                end,
                return_bid_card_to_hand = function(pk, obj)
                    table.insert(hand_calls, { pk = pk, obj = obj })
                end,
            }
            local card_obj = _tts_mock.make_object({ guid = "seeker-card-guid" })
            UI_Decision.show_deploy_confirm("player1", "CancelTestSeeker", card_obj, { 0, 1, 0 })

            UI_Decision.resolve_deploy_confirm("cancel")

            assert.are.equal(1, #seeker_zone_calls)
            assert.are.equal("player1", seeker_zone_calls[1].pk)
            assert.are.equal("seeker-card-guid", seeker_zone_calls[1].guid)
            assert.are.equal(0, #hand_calls)
        end)

        it("routes a canceled unit back to the hand zone (unchanged behavior)", function()
            local seeker_zone_calls = {}
            local hand_calls = {}
            _G.Bridge = {
                move_card_to_seeker_zone = function(pk, guid)
                    table.insert(seeker_zone_calls, { pk = pk, guid = guid })
                end,
                return_bid_card_to_hand = function(pk, obj)
                    table.insert(hand_calls, { pk = pk, obj = obj })
                end,
            }
            local card_obj = _tts_mock.make_object({ guid = "unit-card-guid" })
            UI_Decision.show_deploy_confirm("player2", "CancelTestUnit", card_obj, { 0, 1, 0 })

            UI_Decision.resolve_deploy_confirm("cancel")

            assert.are.equal(1, #hand_calls)
            assert.are.equal("player2", hand_calls[1].pk)
            assert.are.equal(0, #seeker_zone_calls)
        end)
    end)

    -- =========================================================
    -- Equip confirm prompt (Phase 2H-45)
    -- =========================================================
    describe("equip confirm prompt", function()
        local saved_card_db
        local saved_resolve
        local resolved
        before_each(function()
            saved_card_db = _G.CARD_DB
            _G.CARD_DB = {
                ["TestItem"] = { card_type = "attachment", echo_cost = 2, rank = "basic", name = "TestItem" },
            }
            State.units["u_target"] = { owner = "player1", card_name = "TestUnit", attachments = {} }
            saved_resolve = UI_Decision.resolve
            resolved = nil
            UI_Decision.resolve = function(choice)
                resolved = choice
            end
        end)
        after_each(function()
            _G.CARD_DB = saved_card_db
            State.units["u_target"] = nil
            UI_Decision.resolve = saved_resolve
        end)

        it("show_equip_confirm stores the payload and emits enginePromptText", function()
            local card_obj = _tts_mock.make_object({ guid = "card-eq-1" })
            UI_Decision.show_equip_confirm("player1", "TestItem", "u_target", card_obj)
            assert.is_true(UI_Decision.is_equip_confirm_active())
            local saw_text
            for _, c in ipairs(ui_calls) do
                if c.id == "enginePromptText" and c.attr == "text" then
                    saw_text = c.val
                end
            end
            assert.is_not_nil(saw_text)
            assert.truthy(saw_text:find("TestItem"))
        end)

        it("resolve_equip_confirm('confirm') forwards card_name+target+card_obj via UI_Decision.resolve", function()
            local card_obj = _tts_mock.make_object({ guid = "card-eq-2" })
            UI_Decision.show_equip_confirm("player1", "TestItem", "u_target", card_obj)
            UI_Decision.resolve_equip_confirm("confirm")
            assert.is_not_nil(resolved)
            assert.are.equal("TestItem", resolved.card_name)
            assert.are.equal("u_target", resolved.target_id)
            assert.is_truthy(resolved.confirmed)
            assert.is_false(UI_Decision.is_equip_confirm_active())
        end)

        it("resolve_equip_confirm('cancel') clears state and resolves with cancel", function()
            local card_obj = _tts_mock.make_object({ guid = "card-eq-3" })
            UI_Decision.show_equip_confirm("player1", "TestItem", "u_target", card_obj)
            UI_Decision.resolve_equip_confirm("cancel")
            assert.are.equal("cancel", resolved)
            assert.is_false(UI_Decision.is_equip_confirm_active())
        end)
    end)

    describe("placement confirm prompt", function()
        it("show_placement_confirm stores the payload", function()
            UI_Decision.show_placement_confirm({
                guid = "piece1",
                kind = "terrain",
                position = { 0, 1, 0 },
            })
            assert.is_not_nil(UI_Decision._placement_pending)
            assert.are.equal("piece1", UI_Decision._placement_pending.guid)
        end)

        it("resolve_placement_confirm('confirm') delegates to Placement.confirm_pending", function()
            local called
            local saved = Placement.confirm_pending
            Placement.confirm_pending = function()
                called = true
            end
            UI_Decision._placement_pending = { guid = "x", kind = "terrain" }
            UI_Decision.resolve_placement_confirm("confirm")
            Placement.confirm_pending = saved
            assert.is_true(called)
            assert.is_nil(UI_Decision._placement_pending)
        end)

        it("resolve_placement_confirm('cancel') delegates to Placement.cancel_pending", function()
            local called
            local saved = Placement.cancel_pending
            Placement.cancel_pending = function()
                called = true
            end
            UI_Decision._placement_pending = { guid = "x", kind = "terrain" }
            UI_Decision.resolve_placement_confirm("cancel")
            Placement.cancel_pending = saved
            assert.is_true(called)
        end)

        it("on_skip_terrain_click calls Placement.request_skip", function()
            local skipped
            local saved = Placement.request_skip
            Placement.request_skip = function(p)
                skipped = p
            end
            UI_Decision.on_skip_terrain_click("player1")
            Placement.request_skip = saved
            assert.are.equal("player1", skipped)
        end)
    end)

    -- ============================================================
    -- Audit Item 1: UI_Decision.show has no terminal else
    -- ============================================================
    -- An unrecognized decision type must not render nothing silently: it
    -- has to warn loudly AND report failure to the caller so a queued
    -- promotion can be refused (see main_spec.lua for the drain-continues
    -- integration coverage) instead of parking the whole decision queue
    -- behind an invisible prompt.
    describe("Audit Item 1: UI_Decision.show terminal else", function()
        local saved_print
        before_each(function()
            saved_print = _G.printToAll
        end)
        after_each(function()
            _G.printToAll = saved_print
        end)

        it("returns false and warns loudly for an unrecognized decision type", function()
            local warned_msg
            _G.printToAll = function(msg)
                warned_msg = msg
            end
            local ok = UI_Decision.show({
                type = "totally_unhandled_decision_type",
                player_key = "player1",
                context = {},
            })
            assert.is_false(ok)
            assert.is_not_nil(warned_msg, "expected a loud no-handler warning")
            assert.truthy(warned_msg:find("totally_unhandled_decision_type"))
        end)

        it("returns true for a recognized decision type", function()
            local ok = UI_Decision.show({
                type = "setup_ready",
                player_key = "player1",
                context = {},
            })
            assert.is_true(ok)
        end)

        it("an unrecognized type does not touch the enginePrompt panel at all", function()
            local ok = UI_Decision.show({
                type = "another_bogus_type",
                player_key = "player1",
                context = {},
            })
            assert.is_false(ok)
            assert.is_nil(find_call("enginePrompt", "active"))
        end)
    end)

    -- ============================================================
    -- Task B4: per-player prompt targeting
    -- ============================================================
    describe("Task B4: per-player prompt targeting", function()
        local original_Player
        local player_mock

        before_each(function()
            player_mock = {
                Red = { color = "Red", seated = true },
                Blue = { color = "Blue", seated = true },
            }
            original_Player = _G.Player
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return player_mock[color]
                end,
            })
        end)

        after_each(function()
            _G.Player = original_Player
            -- These tests drive the five direct-call confirm dialogs, whose
            -- module-local state (_bid_confirm / _deploy_confirm / etc. and
            -- UI_Decision._placement_pending) lives OUTSIDE State and so
            -- survives State.init() in the next test's before_each. A test
            -- that ends mid-confirm (e.g. asserting a wrong-colour click was
            -- ignored, so the dialog is still active) must not leak that
            -- into later tests -- they'd short-circuit on this stale confirm
            -- before ever reaching their own decision.
            UI_Decision._placement_pending = nil
            if UI_Decision.is_bid_confirm_active() then
                UI_Decision.resolve_bid_confirm("cancel")
            end
            if UI_Decision.is_deploy_confirm_active() then
                UI_Decision.resolve_deploy_confirm("cancel")
            end
            if UI_Decision.is_place_confirm_active() then
                UI_Decision.resolve_place_confirm("cancel")
            end
            if UI_Decision.is_equip_confirm_active() then
                UI_Decision.resolve_equip_confirm("cancel")
            end
        end)

        -- Drives the real Placement.on_drop_terrain path so these confirm-
        -- dialog tests exercise the payload shape the engine actually
        -- produces -- { guid, position, rotation_y, footprint, kind =
        -- "terrain" }, with no invented placing_player of its own. (A prior
        -- version of this file hand-rolled a payload with a fabricated
        -- placing_player field, which passed vacuously: it validated
        -- show_placement_confirm's handling of a shape the engine never
        -- emits, and would have stayed green through the "terrain confirm
        -- has no owner" bug -- see Placement.on_drop_terrain.)
        local function make_terrain_drop(turn)
            State.placement.turn = turn
            local fp = Geometry.make_footprint({
                { { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } },
            }, { 0, 0 }, 0)
            Placement.on_drop_terrain("piece1", { 0, 1, 0 }, fp)
            return State.placement.pending_drop
        end

        -- Last-matching-call lookup (visibility/active can be set more than
        -- once per prompt; the last write is what TTS actually renders).
        local function find_last(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        describe("visibility (client-side, half 1)", function()
            -- A5: this used to assert "no visibility write AT ALL" in
            -- hot-seat play. _show_hud_prompt's write now has an
            -- unconditional `else` clearing the attribute, for the same
            -- one-way-latch reason the three card-pick popups' clears were
            -- made unconditional in S24 (see the "visibility latch" describe
            -- below). `""` is the XmlUI default meaning "visible to
            -- everyone", so writing it where nothing was written before is a
            -- behavioural no-op. What must still never happen in hot-seat
            -- play is a RESTRICTION: a colour, which with one human at the
            -- table can only ever hide the prompt from somebody.
            it('hot_seat true: writes the harmless "" clear, never a colour restriction', function()
                State.hot_seat = true
                UI_Decision.show({ type = "action_choose_action", player_key = "player1", context = {} })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v, "the clear must be unconditional -- a gated clear is a latch")
                assert.are.equal("", v.val)
            end)

            it("hot_seat false: writes the owner's seat colour (player1 -> Red)", function()
                State.hot_seat = false
                UI_Decision.show({ type = "action_choose_action", player_key = "player1", context = {} })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("Red", v.val)
            end)

            it("hot_seat false: writes the owner's seat colour (player2 -> Blue)", function()
                State.hot_seat = false
                UI_Decision.show({ type = "action_choose_action", player_key = "player2", context = {} })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("Blue", v.val)
            end)

            it("hot_seat false: nil player_key defaults to empty string (everyone)", function()
                State.hot_seat = false
                UI_Decision.show({ type = "action_select_unit", context = {} })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("", v.val)
            end)

            it("hot_seat false: owner colour with nobody seated there defaults to empty string", function()
                State.hot_seat = false
                player_mock.Red.seated = false
                UI_Decision.show({ type = "action_choose_action", player_key = "player1", context = {} })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("", v.val)
            end)

            -- S193 (6.12) amended the next three: ONLINE the roll prompts are
            -- owned by their seat (the other seat gets the waiting line, not
            -- the owner's text on a button-less banner). Hot seat keeps them
            -- global: spec/s193_waiting_panel_spec.lua pins that half.
            it("die_roll is owned by its roller online", function()
                State.hot_seat = false
                UI_Decision.show({ type = "die_roll", player_key = "player1", context = {} })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("Red", v.val)
            end)

            it("end_phase_claim_order is owned by its player_key online", function()
                State.hot_seat = false
                UI_Decision.show({ type = "end_phase_claim_order", player_key = "player1", context = {} })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("Red", v.val)
            end)

            it("setup_bid_tiebreak_roll is owned by its roller (roll_for) online", function()
                State.hot_seat = false
                UI_Decision.show({
                    type = "setup_bid_tiebreak_roll",
                    player_key = "player1",
                    context = { roll_for = "player2" },
                })
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("Blue", v.val)
            end)

            it("hide() resets visibility to empty string when hot_seat is false", function()
                State.hot_seat = false
                UI_Decision.show({ type = "action_choose_action", player_key = "player1", context = {} })
                UI_Decision.hide()
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v)
                assert.are.equal("", v.val)
            end)

            -- Audit Item 3: the reset used to be guarded by the SAME
            -- condition as the write (hot_seat == false), making it a
            -- one-way latch -- once a colour was painted, nothing cleared
            -- it if hot_seat later flipped back to true (State.init() does
            -- this unconditionally on every onLoad). The reset must be
            -- UNCONDITIONAL: hide() always clears visibility back to "",
            -- regardless of the CURRENT hot_seat value.
            it("hide() resets visibility to empty string even when hot_seat is true (Item 3)", function()
                State.hot_seat = true
                UI_Decision.show({ type = "action_choose_action", player_key = "player1", context = {} })
                UI_Decision.hide()
                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v, "hide() must always write a visibility reset, hot_seat or not")
                assert.are.equal("", v.val)
            end)

            -- Regression for the exact latch scenario the audit proved:
            -- paint under hot_seat == false (writes "Red"), then hot_seat
            -- flips back to true BEFORE the decision resolves/hides (e.g. a
            -- reload runs State.init(), which sets hot_seat = true
            -- unconditionally). hide() must still clear the stale colour.
            it("Item 3: hide() clears a stale visibility left over after hot_seat flips back to true", function()
                State.hot_seat = false
                UI_Decision.show({ type = "action_choose_action", player_key = "player1", context = {} })
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)

                State.hot_seat = true
                UI_Decision.hide()

                assert.are.equal("", find_last("enginePrompt", "visibility").val)
            end)

            describe("the five direct-call confirm dialogs", function()
                it("show_bid_confirm targets the bidder", function()
                    State.hot_seat = false
                    UI_Decision.show_bid_confirm("player2", "Strike", nil)
                    assert.are.equal("Blue", find_last("enginePrompt", "visibility").val)
                end)

                it("show_deploy_confirm targets the deployer", function()
                    State.hot_seat = false
                    _G.CARD_DB = { U = { card_type = "unit", echo_cost = 1 } }
                    UI_Decision.show_deploy_confirm("player1", "U", nil, { 0, 1, 0 })
                    assert.are.equal("Red", find_last("enginePrompt", "visibility").val)
                    _G.CARD_DB = nil
                end)

                it("show_place_confirm targets the placer", function()
                    State.hot_seat = false
                    local standee = _tts_mock.make_object({ guid = "standee-1" })
                    UI_Decision.show_place_confirm("player1", 0, "Unit", standee)
                    assert.are.equal("Red", find_last("enginePrompt", "visibility").val)
                end)

                it("show_equip_confirm targets the equipper", function()
                    State.hot_seat = false
                    UI_Decision.show_equip_confirm("player2", "Item", "u1", nil)
                    assert.are.equal("Blue", find_last("enginePrompt", "visibility").val)
                end)

                it("show_placement_confirm (plain drop) targets the placing player", function()
                    State.hot_seat = false
                    UI_Decision.show_placement_confirm(make_terrain_drop(2))
                    assert.are.equal("Blue", find_last("enginePrompt", "visibility").val)
                end)

                it("show_placement_confirm (husk arbitration) targets the OPPONENT, not the placer", function()
                    State.hot_seat = false
                    UI_Decision.show_placement_confirm({
                        guid = "husk1",
                        kind = "husk",
                        requires_arbitration = true,
                        placing_player = "player1",
                        position = { 0, 1, 0 },
                    })
                    assert.are.equal("Blue", find_last("enginePrompt", "visibility").val)
                end)
            end)
        end)

        describe("click gate (server-side, half 2)", function()
            it("hot_seat true: a click from the wrong colour still resolves (byte-identical)", function()
                State.hot_seat = true
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                onDecisionBtn1({ color = "Blue" })
                assert.is_not_nil(resolved)
            end)

            it("hot_seat false: a click from the wrong colour is ignored", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                onDecisionBtn1({ color = "Blue" })
                assert.is_nil(resolved)
                assert.is_not_nil(State.pending_decision, "decision must remain pending after a wrong-colour click")
            end)

            it("hot_seat false: a click from the right colour resolves", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                onDecisionBtn1({ color = "Red" })
                assert.is_not_nil(resolved)
            end)

            it("end_phase_claim_order ignores gating even under hot_seat false", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "end_phase_claim_order",
                    context = { initiative_player = "player1" },
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                onDecisionBtn1({ color = "Purple" })
                assert.is_not_nil(resolved)
            end)

            it(
                "onDecisionBtn1 takes the Player instance as arg1 -- a bare string in arg2 (the old "
                    .. "createButton-style call) does NOT gate, so that shape can't silently come back",
                function()
                    State.hot_seat = false
                    local resolved
                    State.pending_decision = {
                        type = "action_choose_action",
                        player_key = "player1", -- owner colour: Red
                        context = {},
                        callback = function(c)
                            resolved = c
                        end,
                    }
                    UI_Decision.show(State.pending_decision)
                    -- Old (obj, player_color) positional shape: "Red" lands in arg2,
                    -- which the handler no longer reads at all -- arg1 (the Player
                    -- instance) is nil here, so the click must be rejected even
                    -- though the string in arg2 matches the owner's colour.
                    onDecisionBtn1(nil, "Red")
                    assert.is_nil(resolved)
                    assert.is_not_nil(State.pending_decision)
                end
            )

            it("is a no-op when called with no arguments (test_harness.lua drives it this way)", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                onDecisionBtn1()
                assert.is_nil(resolved)
                assert.is_not_nil(State.pending_decision)
            end)

            it("an unseated owner leaves the click gate open (half 1 and half 2 must agree it's global)", function()
                State.hot_seat = false
                player_mock.Red.seated = false
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red, unseated (bot play / idle)
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                -- Half 1 falls back to visibility "" (everyone can see it) --
                -- half 2 must fall back the same way, or the prompt becomes
                -- actionable by nobody: a deadlock.
                assert.are.equal("", find_last("enginePrompt", "visibility").val)
                onDecisionBtn1({ color = "Blue" })
                assert.is_not_nil(resolved)
            end)

            describe("the five direct-call confirm dialogs", function()
                it("bid_confirm: wrong colour ignored, right colour resolves", function()
                    State.hot_seat = false
                    local resolved
                    State.pending_decision = {
                        type = "setup_bid",
                        player_key = "player1",
                        callback = function(c)
                            resolved = c
                        end,
                    }
                    UI_Decision.show_bid_confirm("player1", "Strike", nil)

                    onDecisionBtn1({ color = "Blue" })
                    assert.is_nil(resolved)
                    assert.is_true(UI_Decision.is_bid_confirm_active())

                    onDecisionBtn1({ color = "Red" })
                    assert.are.equal("Strike", resolved)
                end)

                it("deploy_confirm: wrong colour ignored", function()
                    State.hot_seat = false
                    _G.CARD_DB = { U = { card_type = "unit", echo_cost = 1 } }
                    UI_Decision.show_deploy_confirm("player2", "U", nil, { 0, 1, 0 })

                    onDecisionBtn1({ color = "Red" })

                    assert.is_true(UI_Decision.is_deploy_confirm_active())
                    _G.CARD_DB = nil
                end)

                it("place_confirm: wrong colour ignored", function()
                    State.hot_seat = false
                    local standee = _tts_mock.make_object({ guid = "standee-2" })
                    UI_Decision.show_place_confirm("player1", 0, "Unit", standee)

                    onDecisionBtn2({ color = "Blue" })

                    assert.is_true(UI_Decision.is_place_confirm_active())
                end)

                it("equip_confirm: wrong colour ignored", function()
                    State.hot_seat = false
                    UI_Decision.show_equip_confirm("player1", "Item", "u1", nil)

                    onDecisionBtn2({ color = "Blue" })

                    assert.is_true(UI_Decision.is_equip_confirm_active())
                end)

                it("placement_confirm: wrong colour ignored, right colour (the placer) delegates", function()
                    State.hot_seat = false
                    local called = false
                    local saved = Placement.confirm_pending
                    Placement.confirm_pending = function()
                        called = true
                    end
                    UI_Decision.show_placement_confirm(make_terrain_drop(2))

                    onDecisionBtn1({ color = "Red" })
                    assert.is_false(called)
                    assert.is_not_nil(UI_Decision._placement_pending)

                    onDecisionBtn1({ color = "Blue" })
                    assert.is_true(called)

                    Placement.confirm_pending = saved
                end)
            end)
        end)

        -- Regression coverage for the sixth _show_hud_prompt call site
        -- (_show_placement_stage_banner), which bypasses UI_Decision.show()
        -- just like the five confirm dialogs above but repaints repeatedly
        -- as placement alternates turns -- so a stale owner from a PRIOR
        -- turn's confirm dialog must not leak into the next turn's banner.
        describe("placement stage banner ownership", function()
            it("banner repaint for player2's turn re-targets away from a stale player1 owner", function()
                State.hot_seat = false
                -- A placement confirm for player1 sets the owner to Red...
                UI_Decision.show_placement_confirm(make_terrain_drop(1))
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)
                -- Resolved elsewhere (e.g. the drop lands) before the next
                -- turn's banner repaints -- clears the confirm-dialog branch
                -- that onDecisionBtn1 checks ahead of the skip-terrain one.
                UI_Decision._placement_pending = nil

                -- ...then the stage banner repaints for player2's turn. The
                -- owner must follow the turn, not stay stuck on player1/Red.
                State.placement = { stage = "terrain_size_large", turn = 2, _activated = true }
                UI_Decision._show_placement_stage_banner()
                assert.are.equal("Blue", find_last("enginePrompt", "visibility").val)

                local called_with
                local saved = Placement.request_skip
                Placement.request_skip = function(p)
                    called_with = p
                end
                onDecisionBtn1({ color = "Red" })
                assert.is_nil(called_with, "Red must not be able to skip player2's turn")
                onDecisionBtn1({ color = "Blue" })
                assert.are.equal("player2", called_with)
                Placement.request_skip = saved
            end)

            it("stage == done clears the owner so a stale owner cannot block whatever prompt comes next", function()
                State.hot_seat = false
                UI_Decision.show_placement_confirm({
                    guid = "piece1",
                    kind = "terrain",
                    placing_player = "player1",
                    position = { 0, 1, 0 },
                })
                UI_Decision._placement_pending = nil
                State.placement = { stage = "done", turn = 2 }
                UI_Decision._show_placement_stage_banner()

                -- Simulate a decision surfacing without going through
                -- UI_Decision.show() (e.g. a race with a handler that sets
                -- State.pending_decision directly) -- if the owner were
                -- still stuck on player1/Red, this click from Blue would be
                -- wrongly rejected.
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                onDecisionBtn1({ color = "Blue" })
                assert.is_not_nil(resolved)
            end)
        end)

        -- ============================================================
        -- Audit Item 4: visibility (paint-time) and the click gate
        -- (click-time) are evaluated at different TIMES. Sharing a
        -- predicate closes the VALUE gap but not the TIME gap: if the
        -- owner's seat changes between paint and the next click (a
        -- disconnect, a seat swap), the panel keeps showing the stale
        -- colour -- visible to nobody, since nobody is that colour anymore.
        -- FIX: onPlayerChangeColor / onPlayerConnect / onPlayerDisconnect
        -- re-paint the live prompt's visibility whenever the seat map
        -- changes.
        -- ============================================================
        describe("Audit Item 4: seat-change repaints a stale prompt visibility", function()
            it("onPlayerDisconnect repaints a stale owner-only prompt to global visibility", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)

                -- Red disconnects; nothing else in the system repaints the
                -- panel on its own.
                player_mock.Red.seated = false
                onPlayerDisconnect({ color = "Red" })

                assert.are.equal("", find_last("enginePrompt", "visibility").val)
            end)

            it("onPlayerChangeColor repaints when the owner's seat colour changes underneath the prompt", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)

                player_mock.Red.seated = false
                onPlayerChangeColor("Red")

                assert.are.equal("", find_last("enginePrompt", "visibility").val)
            end)

            it("onPlayerConnect also triggers the shared repaint", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)

                player_mock.Red.seated = false
                onPlayerConnect({ color = "Blue" })

                assert.are.equal("", find_last("enginePrompt", "visibility").val)
            end)

            -- A5: the paint now emits the harmless "" clear in hot-seat play
            -- (see the half-1 describe above), so what this asserts is that
            -- neither the paint nor the repaint ever puts a RESTRICTION on
            -- the panel while one human is at the table.
            it("never paints a restriction when hot_seat is true", function()
                State.hot_seat = true
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                assert.are.equal("", find_last("enginePrompt", "visibility").val)

                assert.has_no.errors(function()
                    onPlayerDisconnect({ color = "Red" })
                end)
                assert.are.equal("", find_last("enginePrompt", "visibility").val)
            end)

            it("is a no-op when there is no pending decision", function()
                State.hot_seat = false
                State.pending_decision = nil
                assert.has_no.errors(function()
                    onPlayerDisconnect({ color = "Red" })
                end)
                assert.is_nil(find_last("enginePrompt", "visibility"))
            end)

            it("closes the deadlock end-to-end: repainted panel and click gate agree again", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)

                player_mock.Red.seated = false
                onPlayerDisconnect({ color = "Red" })
                assert.are.equal("", find_last("enginePrompt", "visibility").val)

                onDecisionBtn1({ color = "Blue" })
                assert.is_not_nil(resolved)
            end)
        end)

        -- ============================================================
        -- S24: the same three callbacks are the only moments the SEAT
        -- MAP can change, so they are also where State.hot_seat is
        -- re-derived. Before this, the flag was fixed at load and at
        -- game start, so a second human joining mid-game stayed in
        -- hot-seat mode until the next reload.
        --
        -- Bridge is not required by this spec file, so
        -- _repaint_prompt_visibility's `if Bridge and
        -- Bridge.refresh_hot_seat` guard is false for every test above --
        -- which is exactly why none of them changed behaviour. These
        -- tests install a stub to drive the branch deliberately.
        -- ============================================================
        describe("S24: seat changes re-derive hot_seat", function()
            local original_Bridge
            local stubbed = false

            local function stub_bridge(refresh)
                if not stubbed then
                    original_Bridge = _G.Bridge
                    stubbed = true
                end
                _G.Bridge = { refresh_hot_seat = refresh }
            end

            after_each(function()
                if stubbed then
                    _G.Bridge = original_Bridge
                    stubbed = false
                end
            end)

            it("a second human joining mid-game turns the per-seat layer on", function()
                -- The game started solo, so the flag says hot seat...
                State.hot_seat = true
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                -- A5: hot-seat play emits the harmless "" clear, not a colour.
                assert.are.equal("", find_last("enginePrompt", "visibility").val)

                -- ...until someone sits down at the second seat.
                stub_bridge(function()
                    State.hot_seat = false
                end)
                onPlayerConnect({ color = "Blue" })

                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)
            end)

            it("the online -> hot-seat transition clears a latched colour restriction", function()
                -- Two humans, so the panel is painted Red-only.
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)

                -- Blue leaves. The flag flips back to hot seat, after which
                -- this function stops writing -- so the Red-only restriction
                -- would LATCH onto a prompt the remaining human must answer.
                stub_bridge(function()
                    State.hot_seat = true
                end)
                onPlayerDisconnect({ color = "Blue" })

                assert.are.equal("", find_last("enginePrompt", "visibility").val)
            end)

            it("solo play never restricts the panel: the flag was true and stays true", function()
                State.hot_seat = true
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)

                local recomputed = false
                stub_bridge(function()
                    recomputed = true
                    State.hot_seat = true
                end)
                onPlayerDisconnect({ color = "Blue" })

                -- The recompute must still RUN (that is the whole point) --
                -- it just must never leave a colour restriction behind. A5:
                -- the paint emits the harmless "" clear, so assert on the
                -- VALUE, not on the absence of a write.
                assert.is_true(recomputed)
                assert.are.equal("", find_last("enginePrompt", "visibility").val)
            end)

            it("a throwing refresh_hot_seat does not propagate out of a TTS callback", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)

                local attempted = false
                stub_bridge(function()
                    attempted = true
                    error("seat lookup exploded")
                end)

                assert.has_no.errors(function()
                    onPlayerDisconnect({ color = "Red" })
                end)
                -- Assert the throw was actually REACHED. Without this the test
                -- passes just as happily when the recompute is not wired up at
                -- all -- "no error raised" is true of code that does nothing.
                assert.is_true(attempted)
                -- and the repaint the callback exists for still happened
                assert.is_not_nil(find_last("enginePrompt", "visibility"))
            end)
        end)

        -- ============================================================
        -- Audit Item 5: owner assignment and the visibility write used to
        -- live in different places (show()'s prologue vs _show_hud_prompt).
        -- Any decision type with no render branch flipped the click-gate
        -- owner while repainting nothing, stranding the PREVIOUS, still-
        -- visible prompt: visible to its real owner, but no longer
        -- clickable by them.
        -- ============================================================
        describe("Audit Item 5: owner assignment only moves when a prompt actually renders", function()
            it("an unrecognized type does not move the click-gate owner off the still-visible prior prompt", function()
                State.hot_seat = false
                local resolved
                local d1 = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                State.pending_decision = d1
                UI_Decision.show(d1)
                assert.are.equal("Red", find_last("enginePrompt", "visibility").val)

                -- A second decision of an unrecognized type, owned by a
                -- DIFFERENT player, is dispatched through show() directly
                -- (simulating a second State.set_pending_decision raise)
                -- but renders nothing.
                local ok =
                    UI_Decision.show({ type = "totally_unhandled_type_b4", player_key = "player2", context = {} })
                assert.is_false(ok)

                -- The still-visible FIRST prompt (owned by Red) must
                -- remain clickable by Red -- if the owner silently moved
                -- to Blue underneath it, this click would be wrongly
                -- rejected and the panel would deadlock (visible to Red,
                -- actionable only by Blue).
                onDecisionBtn1({ color = "Red" })
                assert.are.equal("end", resolved)
            end)
        end)

        -- ============================================================
        -- Audit Item 6: the popup panels (swift-reaction, spell-pick,
        -- discard-pick, knockback, skills, active-relics) were unscoped
        -- (no visibility) and their slot dispatchers were ungated -- an
        -- opponent could both see hidden-information popups (hand cards)
        -- and click a slot to resolve someone else's decision.
        -- ============================================================
        describe("Audit Item 6: popup visibility + click gates", function()
            it("engineSwiftReaction gets the prompt's visibility when shown, cleared when hidden", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "swift_reaction",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_swift_reaction_panel({ "Bone Shard" })
                assert.are.equal("Red", find_last("engineSwiftReaction", "visibility").val)

                UI_Decision.hide()
                assert.are.equal("", find_last("engineSwiftReaction", "visibility").val)
            end)

            it("engineSpellPick gets the prompt's visibility when shown, cleared when hidden", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_use_spelleater",
                    player_key = "player2", -- Blue
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_spell_pick_panel({ "Firebolt" })
                assert.are.equal("Blue", find_last("engineSpellPick", "visibility").val)

                UI_Decision.hide()
                assert.are.equal("", find_last("engineSpellPick", "visibility").val)
            end)

            it("engineDiscardPick gets the prompt's visibility when shown, cleared when hidden", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_select_skill_discard_spell",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_discard_pick_panel({ { name = "Ember Lance" } })
                assert.are.equal("Red", find_last("engineDiscardPick", "visibility").val)

                UI_Decision.hide()
                assert.are.equal("", find_last("engineDiscardPick", "visibility").val)
            end)

            -- This used to assert "no visibility write AT ALL" in hot-seat
            -- play. The CLEARS are now unconditional (they had to be -- a
            -- clear gated on the same condition as the write is a one-way
            -- latch, see the "visibility latch" describe below), so hot-seat
            -- play does emit `visibility=""`. That is the XmlUI default
            -- meaning "visible to everyone" -- writing it where nothing was
            -- written before is a behavioural no-op, exactly the argument
            -- UI_Decision.hide()'s already-unconditional enginePrompt reset
            -- makes. What must still never happen in hot-seat play is a
            -- RESTRICTION: a colour, which with one human at the table can
            -- only ever hide a panel from somebody.
            it('hot_seat true: the popups get the harmless "" clear, never a colour restriction', function()
                State.hot_seat = true
                State.pending_decision = {
                    type = "swift_reaction",
                    player_key = "player1",
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_swift_reaction_panel({ "Bone Shard" })
                UI_Decision._show_spell_pick_panel({ "Firebolt" })
                UI_Decision._show_discard_pick_panel({ { name = "Ember Lance" } })
                UI_Decision.hide()

                local restricted = { engineSwiftReaction = true, engineSpellPick = true, engineDiscardPick = true }
                for _, c in ipairs(ui_calls) do
                    if c.attr == "visibility" and restricted[c.id] then
                        assert.are.equal(
                            "",
                            c.val,
                            c.id .. ' was restricted to "' .. tostring(c.val) .. '" with one human at the table'
                        )
                    end
                end
            end)

            it(
                "a NEW prompt's default-hide pass also clears a leftover engineSpellPick/engineDiscardPick visibility",
                function()
                    State.hot_seat = false
                    State.pending_decision = {
                        type = "action_use_spelleater",
                        player_key = "player2", -- Blue
                        context = {},
                        callback = function() end,
                    }
                    UI_Decision.show(State.pending_decision)
                    UI_Decision._show_spell_pick_panel({ "Firebolt" })
                    assert.are.equal("Blue", find_last("engineSpellPick", "visibility").val)

                    -- A new, unrelated prompt shows WITHOUT resolving the
                    -- spelleater decision first (e.g. a decision-queue drain
                    -- promoting straight over it) -- _show_hud_prompt's
                    -- default-hide pass must still clear the stale visibility.
                    UI_Decision.show({ type = "action_choose_action", player_key = "player1", context = {} })
                    assert.are.equal("", find_last("engineSpellPick", "visibility").val)
                end
            )

            it("onSkillBtnNClick gates on the prompt owner", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_skill_panel({ { skill_name = "Smite", ap_cost = 2 } })

                onSkillBtn1Click({ color = "Blue" })
                assert.is_nil(resolved)

                onSkillBtn1Click({ color = "Red" })
                assert.is_not_nil(resolved)
                assert.are.equal("Smite", resolved.skill_name)
            end)

            -- S93 (M6-ctl-1): the relic button now RESOLVES the menu with the
            -- relic verb (Phases._action_execute -> Phases._action_relic does the
            -- dispatch), so these two read the verb the menu callback receives
            -- instead of stubbing the relic prompt the handler used to call.
            it("onRelicBtnNClick gates on the prompt owner", function()
                State.hot_seat = false
                State.units["ru1"] = {
                    guid = "g_ru1",
                    card_name = "Test",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 5,
                }
                State.current_activation = { unit_id = "ru1" }
                local resolved = nil
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = { unit_id = "ru1" },
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_active_relic_panel({
                    {
                        button_id = "fang_melee",
                        relic_name = "Fang of the Damned",
                        kind = "attack",
                        attack_type = "melee",
                        label = "Fang",
                    },
                })

                onRelicBtn1Click({ color = "Blue" })
                assert.is_nil(resolved)
                assert.is_not_nil(State.pending_decision)

                onRelicBtn1Click({ color = "Red" })
                assert.are.same({ action = "relic", relic_button = "fang_melee" }, resolved)
            end)

            it("onRelicBtnNClick with no player (hot_seat true) still resolves -- baseline regression", function()
                State.hot_seat = true
                State.units["ru2"] = {
                    guid = "g_ru2",
                    card_name = "Test",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 5,
                }
                State.current_activation = { unit_id = "ru2" }
                local resolved = nil
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = { unit_id = "ru2" },
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_active_relic_panel({
                    {
                        button_id = "fang_melee",
                        relic_name = "Fang of the Damned",
                        kind = "attack",
                        attack_type = "melee",
                        label = "Fang",
                    },
                })

                onRelicBtn1Click()
                assert.are.same({ action = "relic", relic_button = "fang_melee" }, resolved)
            end)

            -- Audit Item 7: the relic button must take the pending
            -- action_choose_action decision out of the slot WITHOUT leaving a
            -- stale `_queued = true` on it (a LATER displacement could then
            -- spuriously "rescue" an entry that already left the system).
            -- S93 (M6-ctl-1): the button now RESOLVES the menu with the relic
            -- verb, and State.resolve_decision clears `_queued` before the
            -- callback runs -- so this pins both halves of the current path.
            it("Item 7: a relic click resolves the menu with the relic verb and clears its _queued flag", function()
                State.units["ru3"] = {
                    guid = "g_ru3",
                    card_name = "Test",
                    owner = "player1",
                    position = { 0, 1, 0 },
                    health = 5,
                }
                State.current_activation = { unit_id = "ru3" }
                local resolved = nil
                local queued_at_callback = "unset"
                local abandoned
                abandoned = {
                    type = "action_choose_action",
                    player_key = "player1",
                    context = { unit_id = "ru3" },
                    _queued = true,
                    callback = function(c)
                        resolved = c
                        queued_at_callback = abandoned._queued
                    end,
                }
                State.pending_decision = abandoned
                UI_Decision._show_active_relic_panel({
                    {
                        button_id = "fang_melee",
                        relic_name = "Fang of the Damned",
                        kind = "attack",
                        attack_type = "melee",
                        label = "Fang",
                    },
                })

                onRelicBtn1Click()

                assert.are.same({ action = "relic", relic_button = "fang_melee" }, resolved)
                assert.is_nil(queued_at_callback, "cleared BEFORE the callback runs")
                assert.is_nil(State.pending_decision)
                assert.is_nil(abandoned._queued, "abandoned entry's _queued flag must be cleared, not left stale")
            end)

            it("onSpellPickBtnNClick gates on the prompt owner", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "action_use_spelleater",
                    player_key = "player2", -- Blue
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_spell_pick_panel({ "Firebolt" })

                onSpellPickBtn1Click({ color = "Red" })
                assert.is_nil(resolved)

                onSpellPickBtn1Click({ color = "Blue" })
                assert.are.same({ spell_name = "Firebolt" }, resolved)
            end)

            it("onSwiftReactionBtnNClick gates on the prompt owner", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "swift_reaction",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_swift_reaction_panel({ "Bone Shard" })

                onSwiftReactionBtn1Click({ color = "Blue" })
                assert.is_nil(resolved)

                onSwiftReactionBtn1Click({ color = "Red" })
                assert.are.same({ card_name = "Bone Shard" }, resolved)
            end)

            it("onKnockbackBtnNClick gates on the prompt owner", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "knockback_decision",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_knockback_panel(3)

                onKnockbackBtn2Click({ color = "Blue" })
                assert.is_nil(resolved)

                onKnockbackBtn2Click({ color = "Red" })
                assert.are.equal(2, resolved)
            end)

            it("onDiscardPickBtnNClick gates on the prompt owner", function()
                State.hot_seat = false
                local resolved
                State.pending_decision = {
                    type = "action_select_skill_discard_spell",
                    player_key = "player2", -- Blue
                    context = {},
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_discard_pick_panel({ { name = "Ember Lance", from_player = "player2" } })

                onDiscardPickBtn1Click({ color = "Red" })
                assert.is_nil(resolved)

                onDiscardPickBtn1Click({ color = "Blue" })
                assert.are.same({ choice = "Ember Lance", from_player = "player2" }, resolved)
            end)
        end)

        -- ============================================================
        -- The visibility latch, on ALL FOUR restricted panels.
        --
        -- enginePrompt's clear was already unconditional; the three
        -- card-pick popups' clears were gated on the SAME `State.hot_seat
        -- == false` as their writes. That was harmless only while nothing
        -- could set hot_seat = false. A real writer arms the latch:
        --
        --   two humans -> hot_seat = false -> a card-pick panel paints
        --   visibility = "Red" -> Red disconnects (or the table reloads
        --   with one human, which setup.lua calls the NORMAL flow) ->
        --   hot_seat flips back to true -> every clear is now skipped, so
        --   "Red" sticks. A visibility naming an unoccupied seat is
        --   visible to NOBODY, and it survives a Global re-push because
        --   main.lua only reset enginePrompt.
        --
        -- Every card pick, swift reaction, spell pick and discard pick for
        -- the rest of the session would then be invisible to the only
        -- human at the table. A spec asserting only enginePrompt stays
        -- green through all of that -- which is how it shipped.
        -- ============================================================
        describe("visibility latch: all four restricted panels", function()
            local original_Bridge
            local stubbed = false

            local function stub_bridge(refresh)
                if not stubbed then
                    original_Bridge = _G.Bridge
                    stubbed = true
                end
                _G.Bridge = { refresh_hot_seat = refresh }
            end

            after_each(function()
                if stubbed then
                    _G.Bridge = original_Bridge
                    stubbed = false
                end
            end)

            ---Raise a Red-owned prompt and paint all three card-pick popups
            ---under it, so every restricted panel carries a restriction.
            local function paint_all_four_for_red()
                State.pending_decision = {
                    type = "swift_reaction",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_swift_reaction_panel({ "Bone Shard" })
                UI_Decision._show_spell_pick_panel({ "Firebolt" })
                UI_Decision._show_discard_pick_panel({ { name = "Ember Lance" } })
            end

            local function assert_all_cleared(context)
                for _, id in ipairs(UI_Decision.VISIBILITY_PANEL_IDS) do
                    local v = find_last(id, "visibility")
                    assert.is_not_nil(v, context .. ": " .. id .. " never got a visibility write at all")
                    assert.are.equal(
                        "",
                        v.val,
                        context .. ": " .. id .. ' is latched to "' .. tostring(v.val) .. '" -- visible to nobody'
                    )
                end
            end

            it("hide() clears all four even after the flag has flipped back to hot seat", function()
                State.hot_seat = false
                paint_all_four_for_red()
                for _, id in ipairs(UI_Decision.VISIBILITY_PANEL_IDS) do
                    assert.are.equal("Red", find_last(id, "visibility").val, "precondition: " .. id .. " painted Red")
                end

                -- Red leaves / the table reloads with one human: State.init()
                -- re-forces hot seat, but the runtime XmlUI attribute survives.
                State.hot_seat = true
                UI_Decision.hide()

                assert_all_cleared("hide() after the flag flipped back")
            end)

            -- A5: the last LATCHING WRITE. enginePrompt's clear (hide() and
            -- the repaint arm) was already unconditional, but the WRITE in
            -- _show_hud_prompt had no unconditional `else` beside it -- so a
            -- prompt re-SHOWN after the flag flipped back to hot seat kept
            -- whatever colour the online paint left behind.
            --
            -- The re-show with NO intervening hide() is the whole point, and
            -- it is not a contrived sequence: a decision-queue drain promotes
            -- the next entry straight over the live prompt via
            -- UI_Decision.show, and _show_hud_prompt's own default-hide pass
            -- exists precisely because that path skips hide(). Insert a
            -- hide() here and the test passes against the unfixed code,
            -- because hide()'s clear was never the gated one.
            it("a re-show with no intervening hide() clears a latched enginePrompt restriction", function()
                State.hot_seat = false
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player1", -- Red
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                assert.are.equal(
                    "Red",
                    find_last("enginePrompt", "visibility").val,
                    "precondition: enginePrompt painted Red"
                )

                -- Red leaves, or the table reloads / the Global script is
                -- re-pushed: State.init() re-forces hot_seat = true, while the
                -- runtime XmlUI attribute survives untouched.
                State.hot_seat = true

                -- The next decision paints itself over the live prompt. No
                -- hide(), no repaint callback -- just show().
                State.pending_decision = {
                    type = "action_choose_action",
                    player_key = "player2", -- Blue
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)

                local v = find_last("enginePrompt", "visibility")
                assert.is_not_nil(v, "enginePrompt never got a visibility write at all")
                assert.are.equal(
                    "",
                    v.val,
                    'enginePrompt is latched to "' .. tostring(v.val) .. '" -- visible to nobody'
                )
            end)

            it("the online -> hot-seat repaint arm clears all four, not just enginePrompt", function()
                State.hot_seat = false
                paint_all_four_for_red()

                player_mock.Red.seated = false
                stub_bridge(function()
                    State.hot_seat = true
                end)
                onPlayerDisconnect({ color = "Red" })

                assert_all_cleared("the disconnect repaint")
            end)

            it("a card-pick panel painted AFTERWARDS is not pinned to the seat that emptied", function()
                State.hot_seat = false
                paint_all_four_for_red()

                -- The seat map changes without any repaint running (a reload
                -- or a Global re-push: State.init() re-forces hot_seat = true).
                State.hot_seat = true
                player_mock.Blue.seated = false

                -- The NEXT decision raises its own popups. In hot-seat play
                -- these write no visibility at all, so the clear on the way
                -- in is the only thing standing between the remaining human
                -- and a panel restricted to a seat nobody occupies.
                State.pending_decision = {
                    type = "swift_reaction",
                    player_key = "player1",
                    context = {},
                    callback = function() end,
                }
                UI_Decision.show(State.pending_decision)
                UI_Decision._show_swift_reaction_panel({ "Bone Shard" })
                UI_Decision._show_spell_pick_panel({ "Firebolt" })
                UI_Decision._show_discard_pick_panel({ { name = "Ember Lance" } })

                for _, id in ipairs({ "engineSwiftReaction", "engineSpellPick", "engineDiscardPick" }) do
                    local v = find_last(id, "visibility")
                    assert.is_not_nil(v, id .. " never got a visibility write at all")
                    assert.are.equal(
                        "",
                        v.val,
                        "the NEW " .. id .. ' panel is pinned to "' .. tostring(v.val) .. '" -- an empty seat'
                    )
                end
            end)

            -- The mirror direction: the hot-seat -> online arm. A card-pick
            -- panel painted while only one human was seated carries NO
            -- restriction (the writes are skipped entirely in hot-seat play),
            -- and before this fix nothing added one when the flag flipped --
            -- so a friend sitting down mid-game could read the panel listing
            -- the other player's HAND. That is the hidden-information leak
            -- Audit Item 6 exists to prevent, reached from the other side.
            it("a second human joining mid-game gets a restriction applied to the card-pick popups", function()
                State.hot_seat = true
                paint_all_four_for_red()
                for _, id in ipairs({ "engineSwiftReaction", "engineSpellPick", "engineDiscardPick" }) do
                    local painted = find_last(id, "visibility")
                    -- Hot-seat play writes no RESTRICTION (only the harmless
                    -- "" clear on the way in), so the panel the newcomer is
                    -- about to be able to see is currently unrestricted.
                    assert.are.equal(
                        "",
                        painted and painted.val or "",
                        "precondition: hot-seat play must not restrict " .. id
                    )
                end

                stub_bridge(function()
                    State.hot_seat = false
                end)
                onPlayerConnect({ color = "Blue" })

                for _, id in ipairs(UI_Decision.VISIBILITY_PANEL_IDS) do
                    local v = find_last(id, "visibility")
                    assert.is_not_nil(v, id .. " stayed unrestricted -- the newcomer can read it")
                    assert.are.equal(
                        "Red",
                        v.val,
                        id .. " must be restricted to the prompt owner once a second human is seated"
                    )
                end
            end)
        end)
    end)

    -- ============================================================
    -- Phase 2H-41: position-picker prompt for Teleport-style skills
    -- ============================================================

    describe("_show_action_select_skill_position (Phase 2H-41)", function()
        it("sets HUD prompt text mentioning the skill and a Cancel button", function()
            local d = {
                type = "action_select_skill_position",
                player_key = "player1",
                context = { unit_id = "u1", skill_name = "Teleport" },
            }
            UI_Decision._show_action_select_skill_position(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Teleport"))
            assert.truthy(text.val:find("drag"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("false", btn2_active.val)
        end)

        it("hides engineSkills and engineActiveRelics panels", function()
            local d = {
                type = "action_select_skill_position",
                player_key = "player1",
                context = { unit_id = "u1", skill_name = "Teleport" },
            }
            UI_Decision._show_action_select_skill_position(d)
            local skills_active = find_call("engineSkills", "active")
            assert.is_not_nil(skills_active)
            assert.are.equal("false", skills_active.val)
            local relics_active = find_call("engineActiveRelics", "active")
            assert.is_not_nil(relics_active)
            assert.are.equal("false", relics_active.val)
        end)

        it("btn1 (Cancel) resolves the decision with the string 'cancel'", function()
            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_skill_position",
                player_key = "player1",
                context = { unit_id = "u1", skill_name = "Teleport" },
                callback = function(c)
                    resolved_choice = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("cancel", resolved_choice)
        end)

        it("UI_Decision.show dispatches action_select_skill_position", function()
            local d = {
                type = "action_select_skill_position",
                player_key = "player1",
                context = { unit_id = "u1", skill_name = "Teleport" },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
        end)
    end)

    -- ============================================================
    -- Phase 2H-42: discard-spell picker for Spell Recall / Ring of Time
    -- ============================================================

    describe("_show_action_select_skill_discard_spell (Phase 2H-42)", function()
        local function find_last_call(id, attr)
            local last = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    last = c
                end
            end
            return last
        end

        it("sets HUD prompt text and Cancel button (no btn2)", function()
            local d = {
                type = "action_select_skill_discard_spell",
                player_key = "player1",
                context = {
                    unit_id = "u1",
                    skill_name = "Spell Recall",
                    valid_spells = {
                        { name = "Fireball", has_target = false },
                        { name = "Smite", has_target = true },
                    },
                },
            }
            UI_Decision._show_action_select_skill_discard_spell(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Spell Recall"))
            assert.truthy(text.val:find("recall"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("false", btn2_active.val)
        end)

        it("populates slot buttons with spell names and (needs target) suffix", function()
            local d = {
                type = "action_select_skill_discard_spell",
                player_key = "player1",
                context = {
                    unit_id = "u1",
                    skill_name = "Spell Recall",
                    valid_spells = {
                        { name = "Fireball", has_target = false },
                        { name = "Smite", has_target = true },
                    },
                },
            }
            UI_Decision._show_action_select_skill_discard_spell(d)
            local btn1_text = find_last_call("engineDiscardPickBtn1", "text")
            assert.is_not_nil(btn1_text)
            assert.are.equal("Fireball", btn1_text.val)
            local btn2_text = find_last_call("engineDiscardPickBtn2", "text")
            assert.is_not_nil(btn2_text)
            -- Phase 2H-43 v2: target-needing slots are clickable now (chain
            -- a target picker after the discard pick), so the suffix changes
            -- to "(pick target)" and interactable is true.
            assert.are.equal("Smite (pick target)", btn2_text.val)
            local btn2_inter = find_last_call("engineDiscardPickBtn2", "interactable")
            assert.is_not_nil(btn2_inter)
            assert.are.equal("true", btn2_inter.val)
            local panel_active = find_last_call("engineDiscardPick", "active")
            assert.is_not_nil(panel_active)
            assert.are.equal("true", panel_active.val)
        end)

        it("hides engineSkills and engineActiveRelics panels", function()
            local d = {
                type = "action_select_skill_discard_spell",
                player_key = "player1",
                context = {
                    unit_id = "u1",
                    skill_name = "Spell Recall",
                    valid_spells = { { name = "Fireball", has_target = false } },
                },
            }
            UI_Decision._show_action_select_skill_discard_spell(d)
            local skills_active = find_call("engineSkills", "active")
            assert.is_not_nil(skills_active)
            assert.are.equal("false", skills_active.val)
            local relics_active = find_call("engineActiveRelics", "active")
            assert.is_not_nil(relics_active)
            assert.are.equal("false", relics_active.val)
        end)

        it("btn1 (Cancel) resolves the decision with {choice='cancel'}", function()
            local resolved_choice = nil
            State.pending_decision = {
                type = "action_select_skill_discard_spell",
                player_key = "player1",
                context = {
                    unit_id = "u1",
                    skill_name = "Spell Recall",
                    valid_spells = { { name = "Fireball", has_target = false } },
                },
                callback = function(c)
                    resolved_choice = c
                end,
            }
            onDecisionBtn1()
            assert.is_table(resolved_choice)
            assert.are.equal("cancel", resolved_choice.choice)
        end)

        it("UI_Decision.show dispatches action_select_skill_discard_spell", function()
            local d = {
                type = "action_select_skill_discard_spell",
                player_key = "player1",
                context = {
                    unit_id = "u1",
                    skill_name = "Spell Recall",
                    valid_spells = { { name = "Fireball", has_target = false } },
                },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
            local btn1_text = find_last_call("engineDiscardPickBtn1", "text")
            assert.is_not_nil(btn1_text)
            assert.are.equal("Fireball", btn1_text.val)
        end)
    end)

    -- ============================================================
    -- Phase 2H-46: Reforge picker chain (item + target prompts)
    -- ============================================================

    describe("Reforge picker prompts (Phase 2H-46)", function()
        local function find_last_call(id, attr)
            local last = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    last = c
                end
            end
            return last
        end

        it("_show_action_select_skill_reforge_item paints HUD + discard panel + hides skill panels", function()
            local d = {
                type = "action_select_skill_reforge_item",
                player_key = "player1",
                context = {
                    unit_id = "caster",
                    skill_name = "Reforge",
                    valid_items = {
                        { name = "Great Shield", has_target = false, from_player = "player1" },
                    },
                },
            }
            UI_Decision._show_action_select_skill_reforge_item(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Reforge"))
            assert.truthy(text.val:find("item"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
            local slot1 = find_last_call("engineDiscardPickBtn1", "text")
            assert.is_not_nil(slot1)
            assert.are.equal("Great Shield", slot1.val)
            local skills_active = find_call("engineSkills", "active")
            assert.is_not_nil(skills_active)
            assert.are.equal("false", skills_active.val)
        end)

        it("discard-pick slot click resolves action_select_skill_reforge_item with {choice=item}", function()
            local resolved_choice = nil
            UI_Decision._show_action_select_skill_reforge_item({
                type = "action_select_skill_reforge_item",
                player_key = "player1",
                context = {
                    unit_id = "caster",
                    skill_name = "Reforge",
                    valid_items = {
                        { name = "Great Shield", has_target = false, from_player = "player1" },
                    },
                },
            })
            State.pending_decision = {
                type = "action_select_skill_reforge_item",
                player_key = "player1",
                context = {
                    unit_id = "caster",
                    skill_name = "Reforge",
                    valid_items = {
                        { name = "Great Shield", has_target = false, from_player = "player1" },
                    },
                },
                callback = function(c)
                    resolved_choice = c
                end,
            }
            onDiscardPickBtn1Click()
            assert.is_table(resolved_choice)
            assert.are.equal("Great Shield", resolved_choice.choice)
            assert.are.equal("player1", resolved_choice.from_player)
        end)

        it("_show_action_select_skill_reforge_target paints HUD with item name + valid count", function()
            local d = {
                type = "action_select_skill_reforge_target",
                player_key = "player1",
                context = {
                    unit_id = "caster",
                    skill_name = "Reforge",
                    item_name = "Great Shield",
                    valid_targets = {
                        { unit_id = "ally1", card_name = "Warrior", attack_type = "reforge" },
                        { unit_id = "ally2", card_name = "Mage", attack_type = "reforge" },
                    },
                },
            }
            UI_Decision._show_action_select_skill_reforge_target(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Reforge"))
            assert.truthy(text.val:find("Great Shield"))
            assert.truthy(text.val:find("2"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
        end)

        it("UI_Decision.show dispatches both reforge decision types", function()
            UI_Decision.show({
                type = "action_select_skill_reforge_item",
                player_key = "player1",
                context = {
                    unit_id = "caster",
                    skill_name = "Reforge",
                    valid_items = { { name = "Great Shield", has_target = false, from_player = "player1" } },
                },
            })
            local text1 = find_last_call("enginePromptText", "text")
            assert.is_not_nil(text1)
            assert.truthy(text1.val:find("item"))

            UI_Decision.show({
                type = "action_select_skill_reforge_target",
                player_key = "player1",
                context = {
                    unit_id = "caster",
                    skill_name = "Reforge",
                    item_name = "Great Shield",
                    valid_targets = {},
                },
            })
            local text2 = find_last_call("enginePromptText", "text")
            assert.is_not_nil(text2)
            assert.truthy(text2.val:find("ally"))
        end)
    end)

    describe("_show_pull_decision (Phase 2H-50 §60 follow-up)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        before_each(function()
            State.units["pull_b"] = {
                guid = "g1",
                card_name = "Trapjaw Carrier",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 8,
                max_health = 10,
                exhausted = false,
                stats = {},
                skills = {},
                attachments = {},
                conditions = {},
            }
            State.units["pull_t"] = {
                guid = "g2",
                card_name = "Reaver",
                owner = "player2",
                position = { 4, 1, 0 },
                health = 6,
                max_health = 8,
                exhausted = false,
                stats = {},
                skills = {},
                attachments = {},
                conditions = {},
            }
        end)

        it("paints engineKnockback panel with PULL title + Decline + 1..N (N=3 hides btn4/5)", function()
            local d = {
                type = "pull_decision",
                player_key = "player1",
                context = { bearer_id = "pull_b", target_id = "pull_t", max_inches = 3 },
            }
            UI_Decision._show_pull_decision(d)
            local panel = find_last_call("engineKnockback", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            local title = find_last_call("engineKnockbackTitle", "text")
            assert.is_not_nil(title)
            assert.are.equal("PULL", title.val)
            local prompt = find_last_call("enginePromptText", "text")
            assert.is_not_nil(prompt)
            assert.is_truthy(prompt.val:match("Pull"))
            assert.is_truthy(prompt.val:match("Trapjaw Carrier"))
            assert.is_truthy(prompt.val:match("Reaver"))
            -- Decline always active, 1..3 active, 4 and 5 inactive
            for _, i in ipairs({ 0, 1, 2, 3 }) do
                local btn = find_last_call("engineKnockbackBtn" .. i, "active")
                assert.is_not_nil(btn, "expected active state for btn" .. i)
                assert.are.equal("true", btn.val, "btn" .. i .. " should be active")
            end
            for _, i in ipairs({ 4, 5 }) do
                local btn = find_last_call("engineKnockbackBtn" .. i, "active")
                assert.is_not_nil(btn)
                assert.are.equal("false", btn.val)
            end
        end)

        it("UI_Decision.show dispatches pull_decision to the panel handler", function()
            local d = {
                type = "pull_decision",
                player_key = "player1",
                context = { bearer_id = "pull_b", target_id = "pull_t", max_inches = 4 },
            }
            UI_Decision.show(d)
            local panel = find_last_call("engineKnockback", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            local title = find_last_call("engineKnockbackTitle", "text")
            assert.is_not_nil(title)
            assert.are.equal("PULL", title.val)
        end)

        it("clicking btn3 resolves pull_decision with distance 3; btn0 resolves with 0", function()
            local resolved
            State.pending_decision = {
                type = "pull_decision",
                player_key = "player1",
                context = { bearer_id = "pull_b", target_id = "pull_t", max_inches = 4 },
                callback = function(c)
                    resolved = c
                end,
            }
            onKnockbackBtn3Click()
            assert.are.equal(3, resolved)

            State.pending_decision = {
                type = "pull_decision",
                player_key = "player1",
                context = { bearer_id = "pull_b", target_id = "pull_t", max_inches = 4 },
                callback = function(c)
                    resolved = c
                end,
            }
            onKnockbackBtn0Click()
            assert.are.equal(0, resolved)
        end)

        it("show_pull_prompt routes on_resolve callback through resolve()", function()
            local got_distance = nil
            UI_Decision.show_pull_prompt({
                bearer_id = "pull_b",
                target_id = "pull_t",
                max_inches = 3,
                standoff = 1.75,
                on_resolve = function(d)
                    got_distance = d
                end,
            })
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("pull_decision", State.pending_decision.type)
            onKnockbackBtn2Click()
            assert.are.equal(2, got_distance)
        end)

        -- 2026-08-03 second re-audit Item 2: show_knockback_prompt /
        -- show_pull_prompt run as continuations under advance-on-failure
        -- drains (actions.lua's _fire_pre_damage, Combat.resolve_retaliation,
        -- actions.lua's on_attack_resolved drains) whose completion is
        -- reachable only from inside the decision's callback -- the same
        -- defer-pattern shape as Persist / Protection / Distract. Without
        -- on_refused, a render failure drops the decision silently and the
        -- caller's done() never fires, stalling the drain forever (MEASURED
        -- in combat_spec.lua / action_ui_spec.lua: a retaliation's damage
        -- never applies). on_refused must resolve with distance 0.
        it(
            "show_knockback_prompt's on_refused resolves with distance 0 when the decision cannot be rendered",
            function()
                local got_distance = "not called"
                State._on_pending_decision = function(d)
                    if d.type == "knockback_decision" then
                        error("simulated HUD render failure")
                    end
                end

                UI_Decision.show_knockback_prompt({
                    attacker_id = "kb_att",
                    target_id = "kb_def",
                    max_inches = 3,
                    on_resolve = function(d)
                        got_distance = d
                    end,
                })

                State._on_pending_decision = nil

                assert.are.equal(
                    0,
                    got_distance,
                    "on_refused must resolve with 0 (no knockback) so the stalled drain can advance"
                )
                assert.is_nil(State.pending_decision)
            end
        )

        it("show_pull_prompt's on_refused resolves with distance 0 when the decision cannot be rendered", function()
            local got_distance = "not called"
            State._on_pending_decision = function(d)
                if d.type == "pull_decision" then
                    error("simulated HUD render failure")
                end
            end

            UI_Decision.show_pull_prompt({
                bearer_id = "pull_b",
                target_id = "pull_t",
                max_inches = 3,
                standoff = 1.75,
                on_resolve = function(d)
                    got_distance = d
                end,
            })

            State._on_pending_decision = nil

            assert.are.equal(
                0,
                got_distance,
                "on_refused must resolve with 0 (no pull) so the stalled drain can advance"
            )
            assert.is_nil(State.pending_decision)
        end)

        -- 2026-08-04 sweep Item 5: on_refused for both prompts was `function()
        -- opts.on_resolve(0) end` with no nil guard. A caller that omits
        -- on_resolve makes a refused decision throw INSIDE state.lua's own
        -- pcall around on_refused -- it never escapes, but it silently
        -- reverts to the pre-fix stall (only a beacon, no advance). Both
        -- current production callers pass on_resolve, so this was latent.
        it("show_knockback_prompt's on_refused does not throw when the caller omitted on_resolve", function()
            State._on_pending_decision = function(d)
                if d.type == "knockback_decision" then
                    error("simulated HUD render failure")
                end
            end
            local saved_print = _G.printToAll
            local refuse_failed_msg
            _G.printToAll = function(msg)
                if type(msg) == "string" and msg:find("%[on_refused failed%]") then
                    refuse_failed_msg = msg
                end
            end

            UI_Decision.show_knockback_prompt({
                attacker_id = "kb_att_noresolve",
                target_id = "kb_def_noresolve",
                max_inches = 3,
                -- on_resolve intentionally omitted
            })

            _G.printToAll = saved_print
            State._on_pending_decision = nil

            assert.is_nil(refuse_failed_msg, "a missing on_resolve must not make the refusal path throw")
            assert.is_nil(State.pending_decision)
        end)

        it("show_pull_prompt's on_refused does not throw when the caller omitted on_resolve", function()
            State._on_pending_decision = function(d)
                if d.type == "pull_decision" then
                    error("simulated HUD render failure")
                end
            end
            local saved_print = _G.printToAll
            local refuse_failed_msg
            _G.printToAll = function(msg)
                if type(msg) == "string" and msg:find("%[on_refused failed%]") then
                    refuse_failed_msg = msg
                end
            end

            UI_Decision.show_pull_prompt({
                bearer_id = "pull_b_noresolve",
                target_id = "pull_t_noresolve",
                max_inches = 3,
                standoff = 1.75,
                -- on_resolve intentionally omitted
            })

            _G.printToAll = saved_print
            State._on_pending_decision = nil

            assert.is_nil(refuse_failed_msg, "a missing on_resolve must not make the refusal path throw")
            assert.is_nil(State.pending_decision)
        end)
    end)

    describe("hide() popup cleanup (Phase 2H-43)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        it("hides engineSpellPick so the Spelleater popup doesn't linger", function()
            UI_Decision.hide()
            local panel = find_last_call("engineSpellPick", "active")
            assert.is_not_nil(panel)
            assert.are.equal("false", panel.val)
        end)

        it("hides engineDiscardPick so the Spell Recall popup doesn't linger", function()
            UI_Decision.hide()
            local panel = find_last_call("engineDiscardPick", "active")
            assert.is_not_nil(panel)
            assert.are.equal("false", panel.val)
        end)

        it("hides engineSwiftReaction so the swift popup doesn't linger (Phase 2H-49)", function()
            UI_Decision.hide()
            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel)
            assert.are.equal("false", panel.val)
        end)
    end)

    describe("the drag-charge pick prompt (S201 fix round)", function()
        local function last_text()
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == "enginePromptText" and c.attr == "text" then
                    found = c.val
                end
            end
            return found or ""
        end

        it("a plain charge says CHARGE", function()
            ui_calls = {}
            UI_Decision._show_action_charge_pick_target({
                type = "action_charge_pick_target",
                player_key = "player1",
                context = { unit_id = "u1", candidates = { "e1", "e2" } },
            })
            assert.truthy(last_text():find("CHARGE — pick target (2 in reach)", 1, true), last_text())
        end)

        it("a charge skill's pick names the skill (RUSHDOWN)", function()
            ui_calls = {}
            UI_Decision._show_action_charge_pick_target({
                type = "action_charge_pick_target",
                player_key = "player1",
                context = { unit_id = "u1", candidates = { "e1", "e2" }, skill_name = "Rushdown" },
            })
            assert.truthy(last_text():find("RUSHDOWN — pick target (2 in reach)", 1, true), last_text())
            assert.is_nil(last_text():find("CHARGE", 1, true), last_text())
        end)
    end)

    describe("_show_hud_prompt default-hide list (Task B3 piece 2)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        -- _show_action_everkeep_reliquary is a plain _show_hud_prompt caller
        -- that does NOT re-show the swift-reaction/knockback panels
        -- afterwards, so it isolates _show_hud_prompt's default-hide list
        -- from any panel-specific re-show.
        it("hides a stale engineSwiftReaction popup left over from a prior prompt", function()
            UI.setAttribute("engineSwiftReaction", "active", "true")
            ui_calls = {}
            UI_Decision._show_action_everkeep_reliquary({ type = "everkeep_reliquary", context = {} })
            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel)
            assert.are.equal("false", panel.val)
        end)

        it("hides a stale engineKnockback popup (and its 6 buttons) left over from a prior prompt", function()
            UI.setAttribute("engineKnockback", "active", "true")
            ui_calls = {}
            UI_Decision._show_action_everkeep_reliquary({ type = "everkeep_reliquary", context = {} })
            local panel = find_last_call("engineKnockback", "active")
            assert.is_not_nil(panel)
            assert.are.equal("false", panel.val)
            for i = 0, 5 do
                local btn = find_last_call("engineKnockbackBtn" .. i, "active")
                assert.is_not_nil(btn, "expected engineKnockbackBtn" .. i .. " to be hidden")
                assert.are.equal("false", btn.val)
            end
        end)

        -- Review-fix regression (minor): hiding the panel (via
        -- _hide_reactive_popups, which _show_hud_prompt now always calls)
        -- must also clear the swift-reaction slot map, or a click delivered
        -- after the panel is hidden -- e.g. a race where the click event was
        -- already queued -- can still resolve the pending decision with a
        -- stale card_name even though nothing is visibly clickable anymore.
        it(
            "clears stale swift-reaction slot data so a leftover click cannot resolve "
                .. "after a new prompt hides the panel",
            function()
                local resolved = false
                State.pending_decision = {
                    type = "swift_reaction",
                    player_key = "player2",
                    context = {
                        window_type = "spell_play",
                        trigger_context = { player_key = "player1", card_name = "Twin Flames" },
                        available_swifts = { "Neutralizing Ward" },
                    },
                    callback = function()
                        resolved = true
                    end,
                }
                UI_Decision._show_swift_reaction(State.pending_decision)
                -- A new prompt fires without going through UI_Decision.hide()
                -- first -- exactly the decision-queue-drain shape Task B3
                -- piece 2 targets.
                UI_Decision._show_action_everkeep_reliquary({ type = "everkeep_reliquary", context = {} })
                onSwiftReactionBtn1Click()
                assert.is_false(resolved, "a click on the now-hidden panel must not resolve a stale slot")
            end
        )
    end)

    describe("swift_reaction picker (Phase 2H-49)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        it("UI_Decision.show dispatches swift_reaction to _show_swift_reaction", function()
            local d = {
                type = "swift_reaction",
                player_key = "player2",
                context = {
                    window_type = "spell_play",
                    trigger_context = { player_key = "player1", card_name = "Twin Flames" },
                    available_swifts = { "Neutralizing Ward" },
                },
            }
            UI_Decision.show(d)
            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            local btn1_text = find_last_call("engineSwiftReactionBtn1", "text")
            assert.is_not_nil(btn1_text)
            assert.are.equal("Neutralizing Ward", btn1_text.val)
            local btn1_active = find_last_call("engineSwiftReactionBtn1", "active")
            assert.is_not_nil(btn1_active)
            assert.are.equal("true", btn1_active.val)
            -- Slot 2 should be inactive (only one swift available).
            local btn2_active = find_last_call("engineSwiftReactionBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("false", btn2_active.val)
            -- HUD prompt should mention the casting opponent and offer Pass on btn2.
            local prompt = find_last_call("enginePromptText", "text")
            assert.is_not_nil(prompt)
            assert.is_truthy(prompt.val:match("Twin Flames"))
            local pass_btn = find_last_call("enginePromptBtn2", "text")
            assert.is_not_nil(pass_btn)
            assert.are.equal("Pass", pass_btn.val)
        end)

        it("clicking a swift slot resolves the decision with {card_name=...}", function()
            local resolved
            State.pending_decision = {
                type = "swift_reaction",
                player_key = "player2",
                context = {
                    window_type = "spell_play",
                    trigger_context = { player_key = "player1", card_name = "Twin Flames" },
                    available_swifts = { "Neutralizing Ward", "Runefold Ward" },
                },
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_swift_reaction(State.pending_decision)
            onSwiftReactionBtn1Click()
            assert.are.same({ card_name = "Neutralizing Ward" }, resolved)
        end)

        it("clicking Pass (btn2) resolves the decision with nil", function()
            local fired = false
            local resolved_with_nil = false
            State.pending_decision = {
                type = "swift_reaction",
                player_key = "player2",
                context = {
                    window_type = "spell_play",
                    trigger_context = { player_key = "player1", card_name = "Twin Flames" },
                    available_swifts = { "Neutralizing Ward" },
                },
                callback = function(c)
                    fired = true
                    if c == nil then
                        resolved_with_nil = true
                    end
                end,
            }
            UI_Decision._show_swift_reaction(State.pending_decision)
            onDecisionBtn2()
            assert.is_true(fired)
            assert.is_true(resolved_with_nil)
        end)

        it("clicking an inactive (empty) slot does not resolve the decision", function()
            local fired = false
            State.pending_decision = {
                type = "swift_reaction",
                player_key = "player2",
                context = {
                    window_type = "spell_play",
                    trigger_context = { player_key = "player1", card_name = "Twin Flames" },
                    available_swifts = { "Neutralizing Ward" },
                },
                callback = function()
                    fired = true
                end,
            }
            UI_Decision._show_swift_reaction(State.pending_decision)
            onSwiftReactionBtn3Click() -- slot 3 is empty
            assert.is_false(fired)
        end)
    end)

    describe("_show_card_pick_panel generic picker (Task B3 piece 1)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        local saved_print
        before_each(function()
            saved_print = _G.printToAll
        end)
        after_each(function()
            _G.printToAll = saved_print
        end)

        it("sets the title and populates plain-string entries as swift-reaction slots", function()
            UI_Decision._show_card_pick_panel("PICK A THING", { "Alpha", "Beta" })
            local title = find_last_call("engineSwiftReactionTitle", "text")
            assert.is_not_nil(title)
            assert.are.equal("PICK A THING", title.val)
            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            assert.are.equal("Alpha", find_last_call("engineSwiftReactionBtn1", "text").val)
            assert.are.equal("Beta", find_last_call("engineSwiftReactionBtn2", "text").val)
            assert.are.equal("false", find_last_call("engineSwiftReactionBtn3", "active").val)
        end)

        it("accepts table entries with a .name field", function()
            UI_Decision._show_card_pick_panel("PICK", { { name = "Gamma" } })
            assert.are.equal("Gamma", find_last_call("engineSwiftReactionBtn1", "text").val)
        end)

        it("table entries prefer .label over .name when both are present", function()
            UI_Decision._show_card_pick_panel("PICK", { { label = "Displayed", name = "internal_id" } })
            assert.are.equal("Displayed", find_last_call("engineSwiftReactionBtn1", "text").val)
        end)

        -- =========================================================
        -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 2): more
        -- than SWIFT_REACTION_MAX_SLOTS (6) entries used to be silently
        -- TRUNCATED -- entries past #6 were permanently unreachable, only a
        -- chat-log warning noted it. Config.STARTING_HAND_SIZE is 7 and no
        -- hand-size limit exists anywhere, so Relentless Surge's "discard
        -- ANY card in hand" offer hit this on literally the first
        -- activation of every game. Now: slot 6 becomes a "More" control
        -- that pages through the rest instead of a 6th real entry, so every
        -- entry is reachable (just not all on one screen).
        -- =========================================================
        it("warns via printToAll and pages (instead of truncating) when given more than 6 entries", function()
            local warned = false
            _G.printToAll = function()
                warned = true
            end
            UI_Decision._show_card_pick_panel("PICK", { "1", "2", "3", "4", "5", "6", "7" })
            assert.is_true(warned, "expected an overflow warning")
            -- Page 1: 5 real entries (1..5) + slot 6 is the "More" control,
            -- NOT the literal 6th entry -- "6" and "7" must both still be
            -- reachable via paging, not truncated off.
            assert.are.equal("1", find_last_call("engineSwiftReactionBtn1", "text").val)
            assert.are.equal("5", find_last_call("engineSwiftReactionBtn5", "text").val)
            local more_label = find_last_call("engineSwiftReactionBtn6", "text").val
            assert.truthy(more_label:find("More"), "slot 6 must be the More control, not a truncated 6th entry")
        end)

        it("every entry beyond the first page is reachable by clicking the More slot (no double-resolve)", function()
            local resolved
            State.pending_decision = {
                type = "test_pick_paging",
                player_key = "player1",
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_card_pick_panel(
                "PICK",
                { "1", "2", "3", "4", "5", "6", "7" },
                { decision_type = "test_pick_paging" }
            )

            -- Clicking More must NOT resolve the decision -- it only
            -- advances the page.
            onSwiftReactionBtn6Click()
            assert.is_nil(resolved, "the More slot must not resolve the decision")

            -- Page 2 now shows entries 6 and 7 in slots 1 and 2.
            assert.are.equal("6", find_last_call("engineSwiftReactionBtn1", "text").val)
            assert.are.equal("7", find_last_call("engineSwiftReactionBtn2", "text").val)

            onSwiftReactionBtn2Click()
            assert.are.same({ card_name = "7" }, resolved, "a real slot click on page 2 resolves the RIGHT entry")
        end)

        it("More wraps back to page 1 after the last page", function()
            State.pending_decision = {
                type = "test_pick_wrap",
                player_key = "player1",
                callback = function() end,
            }
            UI_Decision._show_card_pick_panel(
                "PICK",
                { "1", "2", "3", "4", "5", "6", "7" },
                { decision_type = "test_pick_wrap" }
            )
            onSwiftReactionBtn6Click() -- page 1 -> page 2
            assert.truthy(find_last_call("engineSwiftReactionBtn6", "text").val:find("2/2"))
            onSwiftReactionBtn6Click() -- page 2 -> wraps back to page 1
            assert.are.equal("1", find_last_call("engineSwiftReactionBtn1", "text").val)
            assert.truthy(find_last_call("engineSwiftReactionBtn6", "text").val:find("1/2"))
        end)

        it("exactly 6 entries still fits on one page -- no More control, unchanged from before this fix", function()
            UI_Decision._show_card_pick_panel("PICK", { "1", "2", "3", "4", "5", "6" })
            assert.are.equal("6", find_last_call("engineSwiftReactionBtn6", "text").val)
        end)

        it("a stale More control from a prior paginated render does not survive a later <= 6-entry render", function()
            State.pending_decision = {
                type = "test_pick_stale_more",
                player_key = "player1",
                callback = function() end,
            }
            UI_Decision._show_card_pick_panel(
                "PICK A",
                { "1", "2", "3", "4", "5", "6", "7" },
                { decision_type = "test_pick_stale_more" }
            )
            UI_Decision._show_card_pick_panel("PICK B", { "Alpha", "Beta" }, { decision_type = "test_pick_stale_more" })
            -- Clicking slot 6 now must be a no-op (inactive/empty), not
            -- silently paginate a decision that is no longer paginated.
            local resolved = "untouched"
            State.pending_decision.callback = function(c)
                resolved = c
            end
            onSwiftReactionBtn6Click()
            assert.are.equal("untouched", resolved, "slot 6 has no value on a 2-entry render; the click is a no-op")
        end)

        it("registers opts.decision_type so its slot clicks resolve the decision", function()
            local resolved
            State.pending_decision = {
                type = "test_pick_type",
                player_key = "player1",
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_card_pick_panel("PICK", { "Chosen" }, { decision_type = "test_pick_type" })
            onSwiftReactionBtn1Click()
            assert.are.same({ card_name = "Chosen" }, resolved)
        end)

        -- Review-fix regression (major): the resolved value must be the
        -- entry's .name, NOT the decorated .label shown on the button.
        -- _show_discard_pick_panel (the sibling picker this task pointed
        -- at) keeps these separate on purpose -- .label decorates display
        -- only, the resolved value stays clean.
        it(
            "resolves the entry's .name, not the decorated .label, when both are present (Task B3 review fix)",
            function()
                local resolved
                State.pending_decision = {
                    type = "test_pick_type_2",
                    player_key = "player1",
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision._show_card_pick_panel(
                    "PICK",
                    { { label = "Bone Shard (2 echo)", name = "Bone Shard" } },
                    { decision_type = "test_pick_type_2" }
                )
                assert.are.equal("Bone Shard (2 echo)", find_last_call("engineSwiftReactionBtn1", "text").val)
                onSwiftReactionBtn1Click()
                assert.are.same({ card_name = "Bone Shard" }, resolved)
            end
        )

        -- Review-fix regression (minor): plain-string entries and
        -- .name-only entries must still resolve correctly through the same
        -- value path (not just the .label + .name combo above).
        it("resolves a plain-string entry as itself", function()
            local resolved
            State.pending_decision = {
                type = "test_pick_type_3",
                player_key = "player1",
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_card_pick_panel("PICK", { "Alpha" }, { decision_type = "test_pick_type_3" })
            onSwiftReactionBtn1Click()
            assert.are.same({ card_name = "Alpha" }, resolved)
        end)

        it("resolves a .name-only table entry as its .name", function()
            local resolved
            State.pending_decision = {
                type = "test_pick_type_4",
                player_key = "player1",
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_card_pick_panel("PICK", { { name = "Gamma" } }, { decision_type = "test_pick_type_4" })
            onSwiftReactionBtn1Click()
            assert.are.same({ card_name = "Gamma" }, resolved)
        end)

        -- Review-fix regression (minor): the plain swift_reaction path must
        -- keep resolving through _swift_reaction_slots -- _card_pick_values
        -- is reset empty by _show_swift_reaction_panel outside of
        -- _show_card_pick_panel, so the fallback must still fire.
        it("plain swift_reaction (not routed through _show_card_pick_panel) still resolves via the slot map", function()
            local resolved
            State.pending_decision = {
                type = "swift_reaction",
                player_key = "player1",
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_swift_reaction_panel({ "Neutralizing Ward" })
            onSwiftReactionBtn1Click()
            assert.are.same({ card_name = "Neutralizing Ward" }, resolved)
        end)

        -- Review-fix regression (minor), updated for Audit Item 2: empty
        -- entries must not silently hide the panel and strand the pending
        -- decision unwarned -- AND must not leave a PRIOR prompt's rendered
        -- popup (slot buttons + resolved values) live underneath the new,
        -- unrendered decision. The n==0 path must actively hide/clear the
        -- panel (not merely skip writing to it) and report failure via its
        -- return value.
        it("warns, hides the panel, and returns false when entries is empty", function()
            local warned = false
            _G.printToAll = function()
                warned = true
            end
            local ok = UI_Decision._show_card_pick_panel("PICK", {})
            assert.is_true(warned, "expected a no-valid-entries warning")
            assert.is_false(ok)
            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel, "the empty-entries path must actively hide the panel, not skip writing it")
            assert.are.equal("false", panel.val)
        end)

        it("_show_card_pick_panel returns true when it actually renders", function()
            local ok = UI_Decision._show_card_pick_panel("PICK", { "Alpha" })
            assert.is_true(ok)
        end)

        -- Audit Item 2 (proven by probe): a pick_B decision must never
        -- resolve with pick_A's stale card value. Before the fix, the n==0
        -- path (1) never cleared _card_pick_values / the slot buttons left
        -- by pick_A, and (2) registered pick_B in CARD_PICK_TYPES BEFORE
        -- the early return -- so a slot click passed pick_B's gate and
        -- resolved with pick_A's leftover "Bone Shard".
        it(
            "an empty pick_B render after a populated pick_A does not resolve pick_B with pick_A's stale card",
            function()
                UI_Decision._show_card_pick_panel(
                    "PICK A",
                    { { label = "Bone Shard (2 echo)", name = "Bone Shard" } },
                    { decision_type = "audit_pick_A" }
                )

                local saved_print_inner = _G.printToAll
                _G.printToAll = function() end
                UI_Decision._show_card_pick_panel("PICK B", {}, { decision_type = "audit_pick_B" })
                _G.printToAll = saved_print_inner

                local resolved
                State.pending_decision = {
                    type = "audit_pick_B",
                    player_key = "player1",
                    callback = function(c)
                        resolved = c
                    end,
                }
                onSwiftReactionBtn1Click()
                assert.is_nil(resolved, "pick_B must not resolve with pick_A's stale slot value")
            end
        )

        -- Review-fix regression (minor): a table entry with neither .label
        -- nor .name must not silently create a hole -- it is skipped (with
        -- a warning) and later valid entries are packed densely.
        it("skips a table entry with neither .label nor .name and packs later entries densely", function()
            local warned = false
            _G.printToAll = function()
                warned = true
            end
            UI_Decision._show_card_pick_panel("PICK", { {}, "Beta" })
            assert.is_true(warned, "expected a warning for the invalid entry")
            assert.are.equal("Beta", find_last_call("engineSwiftReactionBtn1", "text").val)
        end)

        it("a decision type NOT registered in CARD_PICK_TYPES does not resolve on slot click", function()
            local fired = false
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player1",
                callback = function()
                    fired = true
                end,
            }
            UI_Decision._show_swift_reaction_panel({ "Whatever" })
            onSwiftReactionBtn1Click()
            assert.is_false(fired)
        end)
    end)

    describe("knockback_decision picker (Phase 2H-50 §60)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        before_each(function()
            State.units["kb_att"] = {
                guid = "g_att",
                card_name = "Charger",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 10,
                max_health = 10,
                exhausted = false,
                stats = {},
                skills = {},
                attachments = {},
                conditions = {},
            }
            State.units["kb_def"] = {
                guid = "g_def",
                card_name = "Crossbowman",
                owner = "player2",
                position = { 2, 1, 0 },
                health = 8,
                max_health = 8,
                exhausted = false,
                stats = {},
                skills = {},
                attachments = {},
                conditions = {},
            }
        end)

        -- Owner's report from a game on the Workshop release, 2026-12-03: a unit with
        -- both Knockback and Pull (Momentum Weaver) showed the push prompt first and
        -- the pull only after a Decline, and read as "it only lets me knock back".
        it("says the pull is asked next when the attacker also has Pull", function()
            -- This file does not load the registry: a stand-in for the one call.
            local saved = _G.EffectRegistry
            _G.EffectRegistry = {
                has_skill = function(unit_id, skill_name)
                    -- The real function answers the skill's LEVEL (a number), or nil.
                    if unit_id == "kb_att" and skill_name == "Pull" then
                        return 5
                    end
                    return nil
                end,
            }
            local d = {
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "kb_att", target_id = "kb_def", max_inches = 4 },
            }
            UI_Decision._show_knockback_decision(d)
            _G.EffectRegistry = saved
            local prompt = find_last_call("enginePromptText", "text")
            assert.is_truthy(prompt.val:match("also has Pull"), prompt.val)
            assert.is_truthy(prompt.val:match("ranged hit"), "the pull only follows a ranged hit")
            local title = find_last_call("engineKnockbackTitle", "text")
            assert.are.equal("KNOCKBACK (Pull is asked after)", title.val)
        end)

        it("says nothing about a pull when the attacker has no Pull", function()
            local saved = _G.EffectRegistry
            _G.EffectRegistry = {
                has_skill = function()
                    return nil
                end,
            }
            local d = {
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "kb_att", target_id = "kb_def", max_inches = 4 },
            }
            UI_Decision._show_knockback_decision(d)
            _G.EffectRegistry = saved
            local prompt = find_last_call("enginePromptText", "text")
            assert.is_falsy(prompt.val:match("Pull"), prompt.val)
            local title = find_last_call("engineKnockbackTitle", "text")
            assert.are.equal("KNOCKBACK", title.val)
        end)

        it("paints HUD prompt + activates Decline + 1..N buttons (N=4 hides btn5)", function()
            local d = {
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "kb_att", target_id = "kb_def", max_inches = 4 },
            }
            UI_Decision._show_knockback_decision(d)
            local panel = find_last_call("engineKnockback", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            local prompt = find_last_call("enginePromptText", "text")
            assert.is_not_nil(prompt)
            assert.is_truthy(prompt.val:match("Knockback"))
            assert.is_truthy(prompt.val:match("Charger"))
            assert.is_truthy(prompt.val:match("Crossbowman"))
            -- Decline always active, 1..4 active, 5 inactive
            for _, i in ipairs({ 0, 1, 2, 3, 4 }) do
                local btn = find_last_call("engineKnockbackBtn" .. i, "active")
                assert.is_not_nil(btn, "expected active state for btn" .. i)
                assert.are.equal("true", btn.val, "btn" .. i .. " should be active")
            end
            local btn5 = find_last_call("engineKnockbackBtn5", "active")
            assert.is_not_nil(btn5)
            assert.are.equal("false", btn5.val)
        end)

        it("UI_Decision.show dispatches knockback_decision to the panel handler", function()
            local d = {
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "kb_att", target_id = "kb_def", max_inches = 2 },
            }
            UI_Decision.show(d)
            local panel = find_last_call("engineKnockback", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
        end)

        it("clicking btn3 resolves decision with distance 3; btn0 resolves with 0", function()
            local resolved
            State.pending_decision = {
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "kb_att", target_id = "kb_def", max_inches = 4 },
                callback = function(c)
                    resolved = c
                end,
            }
            onKnockbackBtn3Click()
            assert.are.equal(3, resolved)

            State.pending_decision = {
                type = "knockback_decision",
                player_key = "player1",
                context = { attacker_id = "kb_att", target_id = "kb_def", max_inches = 4 },
                callback = function(c)
                    resolved = c
                end,
            }
            onKnockbackBtn0Click()
            assert.are.equal(0, resolved)
        end)

        it("show_knockback_prompt routes on_resolve callback through resolve()", function()
            local got_distance = nil
            UI_Decision.show_knockback_prompt({
                attacker_id = "kb_att",
                target_id = "kb_def",
                max_inches = 3,
                on_resolve = function(d)
                    got_distance = d
                end,
            })
            assert.is_not_nil(State.pending_decision)
            assert.are.equal("knockback_decision", State.pending_decision.type)
            onKnockbackBtn2Click()
            assert.are.equal(2, got_distance)
        end)

        it("hide() turns off the engineKnockback panel and all 6 buttons", function()
            UI_Decision.hide()
            local panel = find_last_call("engineKnockback", "active")
            assert.is_not_nil(panel)
            assert.are.equal("false", panel.val)
            for i = 0, 5 do
                local btn = find_last_call("engineKnockbackBtn" .. i, "active")
                assert.is_not_nil(btn)
                assert.are.equal("false", btn.val)
            end
        end)
    end)

    -- ============================================================
    -- Phase 2H-51: granted free-action prompts (drive a non-active ally)
    -- ============================================================

    describe("granted-action prompts", function()
        it("_show_action_granted_attack_target sets prompt text + Decline btn1, no btn2", function()
            local d = {
                type = "action_granted_attack_target",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", targets = { { unit_id = "foe" } } },
            }
            UI_Decision._show_action_granted_attack_target(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("GRANTED ATTACK"))
            assert.truthy(text.val:find("Footman"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("false", btn2_active.val)
        end)

        it("UI_Decision.show dispatches action_granted_attack_target", function()
            local d = {
                type = "action_granted_attack_target",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", targets = {} },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
        end)

        it("onDecisionBtn1 resolves action_granted_attack_target with 'decline'", function()
            local resolved = nil
            State.pending_decision = {
                type = "action_granted_attack_target",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("decline", resolved)
        end)

        it("_show_action_granted_move sets prompt text + Decline btn1, no btn2", function()
            local d = {
                type = "action_granted_move",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", no_retaliation = false },
            }
            UI_Decision._show_action_granted_move(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("GRANTED MOVE"))
            assert.truthy(text.val:find("Footman"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.are.equal("false", btn2_active.val)
        end)

        -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 3): the
        -- grant's max_inches cap was invisible in the prompt text too --
        -- "drag to destination" with no indication the destination is
        -- capped well below the unit's own SPD.
        it(
            "mentions the max_inches cap in the prompt text when the grant carries one (fix round 1, finding 3)",
            function()
                local d = {
                    type = "action_granted_move",
                    player_key = "player1",
                    context = { unit_id = "ally", card_name = "Footman", max_inches = 3 },
                }
                UI_Decision._show_action_granted_move(d)
                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find('3"'), 'prompt text must mention the 3" cap: ' .. tostring(text.val))
            end
        )

        it("says nothing about a cap when the grant does not carry max_inches (unchanged pre-fix text)", function()
            local d = {
                type = "action_granted_move",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman" },
            }
            UI_Decision._show_action_granted_move(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.are.equal("GRANTED MOVE — Footman — drag to destination", text.val)
        end)

        it("UI_Decision.show dispatches action_granted_move", function()
            local d = {
                type = "action_granted_move",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman" },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
        end)

        it("onDecisionBtn1 resolves action_granted_move with 'decline'", function()
            local resolved = nil
            State.pending_decision = {
                type = "action_granted_move",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("decline", resolved)
        end)

        it("_show_action_granted_ap_choose shows the live AP budget + End btn1, hides skill/relic panels", function()
            local d = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", ap_budget = 2, targets = {} },
            }
            UI_Decision._show_action_granted_ap_choose(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            -- S151 review U1 (amended on purpose): a one-action grant says so.
            assert.truthy(text.val:find("(1 action, 2 AP)", 1, true))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("End", btn1.val)
            -- shift/skill not offered: the skills + active-relics panels stay hidden.
            local skills = find_call("engineSkills", "active")
            assert.is_not_nil(skills)
            assert.are.equal("false", skills.val)
            local relics = find_call("engineActiveRelics", "active")
            assert.is_not_nil(relics)
            assert.are.equal("false", relics.val)
        end)

        it("UI_Decision.show dispatches action_granted_ap_choose", function()
            local d = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", ap_budget = 1, targets = {} },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("End", btn1.val)
        end)

        it("onDecisionBtn1 resolves action_granted_ap_choose with 'end_granted'", function()
            local resolved = nil
            State.pending_decision = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("end_granted", resolved)
        end)

        -- Phase 2H-52: Battle Cry attack-OR-move combined choice prompt.
        it("_show_action_granted_choose: attack-or-move prompt, Decline btn1, panels hidden", function()
            local d = {
                type = "action_granted_choose",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", targets = {}, no_retaliation = false },
            }
            UI_Decision._show_action_granted_choose(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Footman"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
            local skills = find_call("engineSkills", "active")
            assert.is_not_nil(skills)
            assert.are.equal("false", skills.val)
            local relics = find_call("engineActiveRelics", "active")
            assert.is_not_nil(relics)
            assert.are.equal("false", relics.val)
        end)

        it("UI_Decision.show dispatches action_granted_choose", function()
            local d = {
                type = "action_granted_choose",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", targets = {} },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
        end)

        it("onDecisionBtn1 resolves action_granted_choose with 'decline'", function()
            local resolved = nil
            State.pending_decision = {
                type = "action_granted_choose",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("decline", resolved)
        end)

        -- Phase 2H-53: skills offered inside the granted-AP sub-activation.
        it("_show_action_granted_ap_choose populates the skill panel from context.available_skills", function()
            local d = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = {
                    unit_id = "ally",
                    card_name = "Footman",
                    ap_budget = 2,
                    targets = {},
                    available_skills = { { skill_name = "Heal", level = 1, ap_cost = 1 } },
                },
            }
            UI_Decision._show_action_granted_ap_choose(d)
            -- Skill panel is shown + populated (no longer force-hidden).
            local skills = find_last_call_shared("engineSkills", "active")
            assert.is_not_nil(skills)
            assert.are.equal("true", skills.val)
            local btn1 = find_last_call_shared("engineSkillBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Heal (1 AP)", btn1.val)
            -- Active-relic panel stays hidden.
            local relics = find_last_call_shared("engineActiveRelics", "active")
            assert.is_not_nil(relics)
            assert.are.equal("false", relics.val)
        end)

        it("_show_action_granted_ap_choose hides the skill panel when no skills are grantable", function()
            local d = {
                type = "action_granted_ap_choose",
                player_key = "player1",
                context = {
                    unit_id = "ally",
                    card_name = "Footman",
                    ap_budget = 1,
                    targets = {},
                    available_skills = {},
                },
            }
            UI_Decision._show_action_granted_ap_choose(d)
            local skills = find_last_call_shared("engineSkills", "active")
            assert.is_not_nil(skills)
            assert.are.equal("false", skills.val)
        end)

        it("_show_action_granted_ap_skill_target shows Cancel btn1 and hides skill/relic panels", function()
            local d = {
                type = "action_granted_ap_skill_target",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", skill_name = "Heal", valid_targets = {} },
            }
            UI_Decision._show_action_granted_ap_skill_target(d)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Heal"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
            local skills = find_last_call_shared("engineSkills", "active")
            assert.is_not_nil(skills)
            assert.are.equal("false", skills.val)
            local relics = find_last_call_shared("engineActiveRelics", "active")
            assert.is_not_nil(relics)
            assert.are.equal("false", relics.val)
        end)

        it("_show_action_granted_ap_skill_target multi mode shows Done + Cancel with count", function()
            local d = {
                type = "action_granted_ap_skill_target",
                player_key = "player1",
                context = {
                    unit_id = "ally",
                    card_name = "Footman",
                    skill_name = "Sweep",
                    valid_targets = { { unit_id = "a" }, { unit_id = "b" } },
                    max_targets = 2,
                    min_targets = 2,
                    selected = { "a" },
                },
            }
            UI_Decision._show_action_granted_ap_skill_target(d)
            local text = find_call("enginePromptText", "text")
            assert.truthy(text.val:find("1/2"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.truthy(btn1.val:find("Done"))
            local btn2 = find_last_call_shared("enginePromptBtn2", "active")
            assert.are.equal("true", btn2.val)
        end)

        it("UI_Decision.show dispatches action_granted_ap_skill_target", function()
            local d = {
                type = "action_granted_ap_skill_target",
                player_key = "player1",
                context = { unit_id = "ally", card_name = "Footman", skill_name = "Heal", valid_targets = {} },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Cancel", btn1.val)
        end)

        it("onDecisionBtn1 resolves action_granted_ap_skill_target with 'cancel'", function()
            local resolved = nil
            State.pending_decision = {
                type = "action_granted_ap_skill_target",
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("cancel", resolved)
        end)
    end)

    describe("Distract prompt (TODO 5)", function()
        it("_show_distract renders the prompt with Yes/No buttons", function()
            State.units["dh"] = { card_name = "Skirmisher", owner = "player1", health = 8 }
            State.units["dt"] = { card_name = "Footman", owner = "player1", health = 6 }
            local d = {
                type = "distract",
                unit_id = "dh",
                context = { target_id = "dt", damage = 7 },
            }
            UI_Decision._show_distract(d)
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Distract"))
            assert.truthy(text.val:find("Skirmisher"))
            assert.truthy(text.val:find("Footman"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Yes", btn1.val)
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            assert.are.equal("No", btn2.val)
        end)

        it("UI_Decision.show dispatches distract", function()
            State.units["dh"] = { card_name = "Skirmisher", owner = "player1", health = 8 }
            local d = {
                type = "distract",
                unit_id = "dh",
                context = { target_id = "dh", damage = 5 },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Yes", btn1.val)
        end)

        it("onDecisionBtn1 resolves distract with { distract = true }", function()
            local resolved = nil
            State.pending_decision = {
                type = "distract",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.is_table(resolved)
            assert.is_true(resolved.distract)
        end)

        it("onDecisionBtn2 resolves distract with { distract = false }", function()
            local resolved = nil
            State.pending_decision = {
                type = "distract",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn2()
            assert.is_table(resolved)
            assert.is_false(resolved.distract)
        end)
    end)

    describe("Persist prompt (Stage 1)", function()
        it("_show_persist renders the prompt with Yes/No buttons", function()
            State.units["ph"] = { card_name = "Deadeye Archer", owner = "player1", health = 10 }
            local d = {
                type = "persist",
                unit_id = "ph",
                player_key = "player1",
                context = { target_id = "ph", amount = 10 },
            }
            UI_Decision._show_persist(d)
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Persist"))
            assert.truthy(text.val:find("Deadeye Archer"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Yes", btn1.val)
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            assert.are.equal("No", btn2.val)
        end)

        it("UI_Decision.show dispatches persist", function()
            State.units["ph"] = { card_name = "Deadeye Archer", owner = "player1", health = 10 }
            local d = {
                type = "persist",
                unit_id = "ph",
                player_key = "player1",
                context = { target_id = "ph", amount = 10 },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Yes", btn1.val)
        end)

        it("onDecisionBtn1 resolves persist with { persist = true }", function()
            local resolved = nil
            State.pending_decision = {
                type = "persist",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.is_table(resolved)
            assert.is_true(resolved.persist)
        end)

        it("onDecisionBtn2 resolves persist with { persist = false }", function()
            local resolved = nil
            State.pending_decision = {
                type = "persist",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn2()
            assert.is_table(resolved)
            assert.is_false(resolved.persist)
        end)
    end)

    describe("Overwatch prompt (S21 Part 3)", function()
        -- Overwatch is raised from inside on_move_resolved for the NON-active
        -- holder. Modelled on Persist throughout: a plain Yes/No HUD prompt,
        -- resolved through DECISION_BTN_CHOICES.overwatch. The envelopes are
        -- tables ({overwatch=true|false}) rather than bare booleans for the
        -- same reason as persist/distract — onDecisionBtn2 only fires for a
        -- truthy choices[2], so a plain `false` would make the No button dead.
        it("_show_overwatch renders the prompt with Yes/No buttons", function()
            State.units["ow_h"] = { card_name = "Arcane Sentinel", owner = "player1", health = 10 }
            State.units["ow_m"] = { card_name = "Footman", owner = "player2", health = 6 }
            local d = {
                type = "overwatch",
                unit_id = "ow_h",
                player_key = "player1",
                context = { mover_id = "ow_m" },
            }
            UI_Decision._show_overwatch(d)
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("Overwatch"))
            assert.truthy(text.val:find("Arcane Sentinel"))
            assert.truthy(text.val:find("Footman"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Yes", btn1.val)
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            assert.are.equal("No", btn2.val)
        end)

        it("UI_Decision.show dispatches overwatch", function()
            State.units["ow_h"] = { card_name = "Arcane Sentinel", owner = "player1", health = 10 }
            State.units["ow_m"] = { card_name = "Footman", owner = "player2", health = 6 }
            local d = {
                type = "overwatch",
                unit_id = "ow_h",
                player_key = "player1",
                resumes_flow = true,
                context = { mover_id = "ow_m" },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1, "UI_Decision.show has no overwatch branch — nothing is painted")
            assert.are.equal("Yes", btn1.val)
        end)

        it("onDecisionBtn1 resolves overwatch with { overwatch = true }", function()
            local resolved = nil
            State.pending_decision = {
                type = "overwatch",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.is_table(resolved)
            assert.is_true(resolved.overwatch)
        end)

        it("onDecisionBtn2 resolves overwatch with { overwatch = false }", function()
            local resolved = nil
            State.pending_decision = {
                type = "overwatch",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn2()
            assert.is_table(resolved)
            assert.is_false(resolved.overwatch)
        end)
    end)

    -- =========================================================
    -- S25 Stage C: the two turn-order prompts the rules give the initiative
    -- player and the engine used to hardwire.
    --   D4 deploy_order            (game_rules.md:120)
    --   D5 action_first_activator  (game_rules.md:148)
    -- Both follow end_phase_claim_order: the DECISION_BTN_CHOICES entry is
    -- REMAPPED at render time from the live initiative holder, so btn1 is
    -- always "me" and btn2 always "the opponent" whichever seat holds
    -- initiative. Table envelopes (G4) -- the callbacks test choice.first.
    -- =========================================================
    describe("turn-order prompts (S25 Stage C: D4 / D5)", function()
        ---Render the prompt, then click, and return what the callback got.
        ---Going through the real _show_ first is the whole point: the static
        ---DECISION_BTN_CHOICES literal is the player1-has-initiative case, so
        ---a click test that skipped the render would pass for player1 no
        ---matter what the render does.
        ---@param show function
        ---@param dtype string
        ---@param init_pk string
        ---@param btn function
        local function render_then_click(show, dtype, init_pk, btn)
            State.initiative = init_pk
            local other_pk = init_pk == "player1" and "player2" or "player1"
            local d = {
                type = dtype,
                player_key = init_pk,
                context = { initiative_player = init_pk, other_player = other_pk },
            }
            show(d)
            local resolved = nil
            State.pending_decision = {
                type = dtype,
                player_key = init_pk,
                context = d.context,
                callback = function(c)
                    resolved = c
                end,
            }
            btn()
            return resolved
        end

        it("_show_deploy_order renders a two-button prompt in the house style", function()
            UI_Decision._show_deploy_order({
                type = "deploy_order",
                player_key = "player1",
                context = { initiative_player = "player1", other_player = "player2" },
            })
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("DEPLOY ORDER"), "house style is SCREAMING NAME — <situation>: " .. text.val)
            assert.truthy(text.val:find("first"), text.val)
            local btn1 = find_call("enginePromptBtn1", "text")
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn1)
            assert.is_not_nil(btn2)
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.are.equal("true", btn2_active.val, "the second option must be clickable, not a dead button")
        end)

        it("_show_action_first_activator names DEFER on the second button", function()
            UI_Decision._show_action_first_activator({
                type = "action_first_activator",
                player_key = "player1",
                context = { initiative_player = "player1", other_player = "player2" },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(
                text.val:find("FIRST ACTIVATION"),
                "house style is SCREAMING NAME — <situation>: " .. text.val
            )
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            -- The rules word the second option "or defers". It IS choosing the
            -- opponent to go first, so it is a label, not a third state -- and
            -- the label has to say so or the player will hunt for a third
            -- button that does not exist.
            assert.truthy(btn2.val:lower():find("defer"), "btn2 must be labelled as the defer option: " .. btn2.val)
        end)

        it("UI_Decision.show dispatches deploy_order", function()
            UI_Decision.show({
                type = "deploy_order",
                player_key = "player1",
                context = { initiative_player = "player1", other_player = "player2" },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text, "UI_Decision.show has no deploy_order branch — nothing is painted")
            assert.truthy(text.val:find("DEPLOY ORDER"))
        end)

        it("UI_Decision.show dispatches action_first_activator", function()
            UI_Decision.show({
                type = "action_first_activator",
                player_key = "player2",
                context = { initiative_player = "player2", other_player = "player1" },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text, "UI_Decision.show has no action_first_activator branch — nothing is painted")
            assert.truthy(text.val:find("FIRST ACTIVATION"))
        end)

        it("deploy_order btn1 picks the initiative holder, btn2 the opponent (initiative = player1)", function()
            local c1 = render_then_click(UI_Decision._show_deploy_order, "deploy_order", "player1", onDecisionBtn1)
            assert.is_table(c1)
            assert.are.equal("player1", c1.first)
            local c2 = render_then_click(UI_Decision._show_deploy_order, "deploy_order", "player1", onDecisionBtn2)
            assert.is_table(c2)
            assert.are.equal("player2", c2.first)
        end)

        -- The remap test that matters: with player2 holding initiative the
        -- static literal is wrong for BOTH buttons.
        it("deploy_order buttons are remapped when player2 holds initiative", function()
            local c1 = render_then_click(UI_Decision._show_deploy_order, "deploy_order", "player2", onDecisionBtn1)
            assert.is_table(c1)
            assert.are.equal("player2", c1.first, "btn1 must always mean 'I go first' for the seat being asked")
            local c2 = render_then_click(UI_Decision._show_deploy_order, "deploy_order", "player2", onDecisionBtn2)
            assert.is_table(c2)
            assert.are.equal("player1", c2.first)
        end)

        -- G4 item 3, the post-render half: whatever the last render wrote, BOTH
        -- slots must still be table envelopes and must name different players.
        -- A bare value in slot 2 makes btn2 dead (`if choices[2]`) -- the S21
        -- Overwatch bug.
        --
        -- Asserts the SHAPE, not the two player keys, and deliberately so:
        -- DECISION_BTN_CHOICES is a ui.lua upvalue that _tts_mock cannot reach
        -- and the render-time remap overwrites it in place, so by the time this
        -- test runs an earlier render in this block has already replaced the
        -- load-time literal -- pinning exact keys here would measure test order.
        -- Which seat lands in which slot after a render is the remap tests
        -- above; the LOAD-TIME literal is pinned in spec/main_spec.lua, in a
        -- file that never renders either prompt.
        local function envelope_from(dtype, btn)
            local resolved = nil
            State.pending_decision = {
                type = dtype,
                player_key = "player1",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            btn()
            return resolved
        end

        it("both types keep both buttons alive with table envelopes", function()
            for _, dtype in ipairs({ "deploy_order", "action_first_activator" }) do
                local c1 = envelope_from(dtype, onDecisionBtn1)
                assert.is_table(c1, dtype .. " has no DECISION_BTN_CHOICES entry — btn1 is a dead button")
                assert.is_string(c1.first, dtype .. " btn1 must carry a { first = ... } envelope, not a bare value")

                local c2 = envelope_from(dtype, onDecisionBtn2)
                assert.is_table(c2, dtype .. " slot 2 is empty or falsy — btn2 is a dead button")
                assert.is_string(c2.first, dtype .. " btn2 must carry a { first = ... } envelope, not a bare value")

                assert.are_not.equal(c1.first, c2.first, dtype .. " both buttons pick the same player")
            end
        end)

        it("action_first_activator btn1/btn2 resolve { first = ... } for either initiative holder", function()
            local a1 = render_then_click(
                UI_Decision._show_action_first_activator,
                "action_first_activator",
                "player1",
                onDecisionBtn1
            )
            assert.is_table(a1)
            assert.are.equal("player1", a1.first)
            local a2 = render_then_click(
                UI_Decision._show_action_first_activator,
                "action_first_activator",
                "player2",
                onDecisionBtn1
            )
            assert.is_table(a2)
            assert.are.equal("player2", a2.first)
            local a3 = render_then_click(
                UI_Decision._show_action_first_activator,
                "action_first_activator",
                "player2",
                onDecisionBtn2
            )
            assert.is_table(a3)
            assert.are.equal("player1", a3.first)
        end)

        -- G4: every prompt owned by one seat sets player_key so main.lua hands
        -- the seat over. These two are NOT in UI_Decision.show's
        -- globally-visible exemption list (end_phase_claim_order / die_roll /
        -- setup_bid_tiebreak_roll) -- those are shared spectacles, this is one
        -- player's decision. The owner is only observable from outside through
        -- the online-play visibility write, so read it there.
        describe("prompt ownership", function()
            local original_Player

            before_each(function()
                original_Player = _G.Player
                _G.Player = setmetatable({}, {
                    __index = function(_, color)
                        return { color = color, seated = true }
                    end,
                })
                State.hot_seat = false
            end)

            after_each(function()
                _G.Player = original_Player
            end)

            local function last_visibility()
                local found = nil
                for _, c in ipairs(ui_calls) do
                    if c.id == "enginePrompt" and c.attr == "visibility" then
                        found = c
                    end
                end
                return found
            end

            it("deploy_order is restricted to the seat being asked", function()
                UI_Decision.show({
                    type = "deploy_order",
                    player_key = "player2",
                    context = { initiative_player = "player2", other_player = "player1" },
                })
                local v = last_visibility()
                assert.is_not_nil(v)
                assert.are.equal(State.players.player2.color, v.val)
            end)

            it("action_first_activator is restricted to the seat being asked", function()
                UI_Decision.show({
                    type = "action_first_activator",
                    player_key = "player2",
                    context = { initiative_player = "player2", other_player = "player1" },
                })
                local v = last_visibility()
                assert.is_not_nil(v)
                assert.are.equal(State.players.player2.color, v.val)
            end)
        end)
    end)

    -- =========================================================
    -- Prompt-text PIXEL budget (S26 fix round).
    --
    -- The bound that governs enginePromptText is a WIDTH IN PIXELS, and the
    -- box is not one width -- it depends on how many siblings are active,
    -- because a HorizontalLayout drops inactive children AND their gap. So a
    -- character-count assertion, or any assertion comparing the two arms of a
    -- conditional prompt to each other, is measuring the wrong quantity: the
    -- two arms never render at the same width, so "arm B is only N chars
    -- longer than arm A" says nothing about whether arm B fits.
    --
    -- From the XmlUI at the top of lua/ui.lua: enginePrompt is width 680,
    -- padding 6 (=> 668 content), HorizontalLayout spacing 8, height 50.
    -- Children that can be active while an equip prompt is up:
    --   enginePromptOwner  preferredWidth 86  -- the seat badge. ALWAYS on
    --                      here: _paint_seat_cue activates it whenever
    --                      _current_prompt_owner is set, and every decision
    --                      prompt has a player_key.
    --   enginePromptText   flexibleWidth 1    -- takes what is left
    --   enginePromptBtn1   preferredWidth 140 -- "Done Equipping"
    --   enginePromptBtn2   preferredWidth 140 -- "Swap Attachments", swap arm only
    -- (enginePromptModeCharge/Shift are forced inactive by _show_hud_prompt.)
    --
    -- TTS Text neither auto-shrinks nor ellipsizes. Overflow just clips, in
    -- silence -- which is why this has to be asserted rather than eyeballed:
    -- the failure mode is invisible in-game and invisible in a screenshot of
    -- the OTHER arm.
    local FONT_SIZE = 14
    local PROMPT_W, PROMPT_PAD, PROMPT_H, SPACING = 680, 6, 50, 8
    local BADGE_W, BTN_W = 86, 140
    local CONTENT_W = PROMPT_W - 2 * PROMPT_PAD -- 668
    -- 3 active children => 2 gaps; 4 active children => 3 gaps.
    local BOX_NO_SWAP = CONTENT_W - BADGE_W - BTN_W - 2 * SPACING -- 426
    local BOX_SWAP = CONTENT_W - BADGE_W - 2 * BTN_W - 3 * SPACING -- 278
    -- Unity lays 14px text on ~17px lines; the panel's content height is
    -- 50 - 12 = 38, so two lines show and the third is cut.
    local LINE_H = 17
    local MAX_LINES = math.floor((PROMPT_H - 2 * PROMPT_PAD) / LINE_H) -- 2

    -- Adobe AFM advance widths for Arial, in 1/1000 em, grouped by width.
    -- FONT ASSUMPTION: Arial metrics. TTS renders Text in Unity's default
    -- sans, which is metrically Arial/Liberation Sans.
    --
    -- CALIBRATION: this table scores the live-confirmed no-swap arm's first
    -- line at 424.0 of its 426px box -- it predicts "fits" for the one string
    -- a screenshot proved fits, and does so within 0.5% of that line's
    -- boundary, which is a tight check on the metrics being right.
    --
    -- That 424.0/426 is NOT the budget, though: what clips is the number of
    -- LINES, and greedy wrap redistributes words across them, so a longer
    -- string re-breaks instead of immediately spilling.
    --
    -- The mirror-image trap is that the leftover on an EARLIER line is not
    -- spendable either. Greedy wrap breaks before the first word that would
    -- overflow, so text appended to a prompt lands on the LAST line and
    -- nothing already placed moves back to fill L1. Only the last line's
    -- leftover is headroom; adding the lines' leftovers together (or taking
    -- the string away from MAX_LINES * box) describes a packing no string can
    -- reach. Measured slack before a third line:
    --   no-swap arm ~205px (~6 words).
    --   swap arm    ~41px, i.e. ONE short word -- L2 is 236.6 of 278, and
    --               L1's 25.1px of unused width is unreachable. (This said
    --               "~68px (~2 words)" until 2026-08-10 -- a whole-box
    --               capacity number, whichever way it was reached, not a
    --               slack; +2 words does in fact spill to 3 lines.)
    local ARIAL_1000 = {}
    do
        local by_width = {
            { 191, "'" },
            { 222, "ijl" },
            { 260, "|" },
            { 278, " !.,/:;I[]ft\\" },
            { 333, "()-`r" },
            { 334, "{}" },
            { 355, '"' },
            { 389, "*" },
            { 469, "^" },
            { 500, "Jcksvxyz" },
            { 556, "#$0123456789?_Labdeghnopqu" },
            { 584, "+<=>~" },
            { 611, "FTZ" },
            { 667, "&ABEKPSVXY" },
            { 722, "CDHNRUw" },
            { 778, "GOQ" },
            { 833, "Mm" },
            { 889, "%" },
            { 944, "W" },
            { 1015, "@" },
        }
        for _, row in ipairs(by_width) do
            local width, chars = row[1], row[2]
            for k = 1, #chars do
                ARIAL_1000[chars:sub(k, k)] = width
            end
        end
        -- Multi-byte glyphs the house style actually uses.
        ARIAL_1000["\226\128\148"] = 1000 -- em dash, the "SCREAMING NAME -- x" separator
        ARIAL_1000["\226\128\147"] = 556 -- en dash
        ARIAL_1000["\226\128\156"] = 333 -- left double quote
        ARIAL_1000["\226\128\157"] = 333 -- right double quote
    end

    ---Split a UTF-8 string into glyphs (Lua 5.2 strings are bytes).
    ---@param s string
    ---@return table
    local function glyphs(s)
        local out = {}
        local i = 1
        while i <= #s do
            local b = s:byte(i)
            local len = 1
            if b >= 0xF0 then
                len = 4
            elseif b >= 0xE0 then
                len = 3
            elseif b >= 0xC0 then
                len = 2
            end
            table.insert(out, s:sub(i, i + len - 1))
            i = i + len
        end
        return out
    end

    ---Rendered width of a string in pixels at the prompt's font size.
    ---HARD-ERRORS on an unmetered glyph: scoring an unknown character as 0 is
    ---how a width spec silently stops measuring the thing it exists to measure.
    ---@param s string
    ---@return number
    local function text_width(s)
        local total = 0
        for _, g in ipairs(glyphs(s)) do
            local adv = ARIAL_1000[g]
            assert(adv, "no Arial metric for glyph <" .. g .. "> in: " .. s .. " -- add it, do not measure it as zero")
            total = total + adv
        end
        return total * FONT_SIZE / 1000
    end

    ---Greedy word wrap, the algorithm Unity's Text uses: break before the word
    ---that would overflow. Returns the lines the player would actually see,
    ---in order -- anything past MAX_LINES is what gets clipped.
    ---@param s string
    ---@param box number
    ---@return table
    local function wrap_lines(s, box)
        local lines, cur = {}, nil
        for word in s:gmatch("%S+") do
            local cand = cur and (cur .. " " .. word) or word
            if cur == nil or text_width(cand) <= box then
                cur = cand
            else
                table.insert(lines, cur)
                cur = word
            end
        end
        if cur then
            table.insert(lines, cur)
        end
        return lines
    end

    ---Assert a prompt string fits its box in at most MAX_LINES lines, and say
    ---exactly which words the player loses when it does not.
    ---@param s string
    ---@param box number
    ---@param label string
    local function assert_fits(s, box, label)
        local lines = wrap_lines(s, box)
        if #lines <= MAX_LINES then
            return
        end
        local report = {}
        for i, line in ipairs(lines) do
            local mark = i <= MAX_LINES and "VISIBLE" or "CLIPPED"
            table.insert(report, ("\n  %s L%d (%.1fpx): %s"):format(mark, i, text_width(line), line))
        end
        error(
            ("%s overflows its %dpx box: %.1fpx of text wraps to %d lines, only %d show.%s"):format(
                label,
                box,
                text_width(s),
                #lines,
                MAX_LINES,
                table.concat(report)
            ),
            2
        )
    end

    ---The text box the prompt that was JUST painted actually gets, read off the
    ---render rather than assumed. enginePromptBtn2 costs its 140px preferred
    ---width AND the 8px gap beside it, so the same sentence has two different
    ---budgets depending only on whether the handler asked for a second button.
    ---Asserting against the wrong one is precisely the S26 mistake this harness
    ---exists to stop repeating.
    ---@return number
    local function painted_box()
        local btn2 = find_call("enginePromptBtn2", "active")
        -- _show_hud_prompt writes this attribute unconditionally, so a nil here
        -- means no prompt was painted at all, not "btn2 is off".
        assert(btn2, "no enginePromptBtn2 write in this render -- nothing painted, so there is no box to budget")
        return btn2.val == "true" and BOX_SWAP or BOX_NO_SWAP
    end

    ---The widest unit name the card pool can feed into a prompt.
    ---
    ---By RENDERED WIDTH, not character count: the two disagree in general (a
    ---"Wm"-heavy short name outruns a long thin one) and it is pixels that
    ---clip. Read out of CARD_DB so the budget tracks the pool -- a card added
    ---by scripts/gen_card_db.py with a longer name re-aims these assertions by
    ---itself, where a frozen literal would quietly keep measuring 2026's
    ---answer. pairs() order is undefined, so the scan breaks ties by name to
    ---stay deterministic.
    ---@return string
    local function widest_unit_name()
        local best, best_w = nil, -1
        for name, card in pairs(CARD_DB) do
            if card.card_type == "unit" then
                local w = text_width(name)
                if w > best_w or (w == best_w and name < best) then
                    best, best_w = name, w
                end
            end
        end
        assert(
            best,
            "no unit cards in CARD_DB -- lua/cards.lua is not loaded, and this budget would silently "
                .. "measure a fixture instead of the card pool"
        )
        return best
    end

    -- =========================================================
    -- S25 Stage C: D7, the deploy-phase attachment swap.
    --
    -- Three surfaces:
    --   * deploy_equip_select grows a SECOND button (the swap entry point).
    --     It has to be conditional -- offering "Swap" with no legal pair is the
    --     same dead UX the zero-attachments auto-skip exists to avoid.
    --   * deploy_swap_source / deploy_swap_target are new decision types, so
    --     they need a _show_, a UI_Decision.show branch, a DECISION_BTN_CHOICES
    --     entry with TABLE envelopes, and player_key ownership (contract G4).
    -- =========================================================
    describe("deploy attachment swap prompts (S25 Stage C: D7)", function()
        before_each(function()
            -- The five direct-call confirm dialogs latch module-local state
            -- that State.init() cannot reach, and onDecisionBtn1/2 consult all
            -- five BEFORE State.pending_decision. A test elsewhere that ends
            -- mid-confirm would otherwise hijack the clicks below.
            UI_Decision._placement_pending = nil
            if UI_Decision.is_bid_confirm_active() then
                UI_Decision.resolve_bid_confirm("cancel")
            end
            if UI_Decision.is_deploy_confirm_active() then
                UI_Decision.resolve_deploy_confirm("cancel")
            end
            if UI_Decision.is_place_confirm_active() then
                UI_Decision.resolve_place_confirm("cancel")
            end
            if UI_Decision.is_equip_confirm_active() then
                UI_Decision.resolve_equip_confirm("cancel")
            end
        end)

        ---@param dtype string
        ---@param btn function
        ---@param ctx table|nil
        ---@return any
        local function click(dtype, btn, ctx)
            local resolved = nil
            State.pending_decision = {
                type = dtype,
                player_key = "player1",
                context = ctx or {},
                callback = function(c)
                    resolved = c
                end,
            }
            btn()
            return resolved
        end

        it("_show_deploy_equip_select offers Swap as btn2 when a swap is available", function()
            UI_Decision._show_deploy_equip_select({
                type = "deploy_equip_select",
                player_key = "player1",
                context = { sub_phase = "item_equip", can_swap = true, has_attachment = true },
            })
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("true", btn2_active.val, "the swap entry point must be clickable, not a dead button")
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            assert.truthy(btn2.val:lower():find("swap"), "btn2 must say what it does: " .. tostring(btn2.val))
        end)

        it("_show_deploy_equip_select hides btn2 when no swap is available", function()
            UI_Decision._show_deploy_equip_select({
                type = "deploy_equip_select",
                player_key = "player1",
                context = { sub_phase = "item_equip", can_swap = false, has_attachment = true },
            })
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal(
                "false",
                btn2_active.val,
                'offering "Swap" with no legal pair is the dead UX the auto-skip exists to avoid'
            )
        end)

        -- S26 live (2026-08-09), reversing an S25 Stage C review assertion
        -- that used to sit here ("offering the swap adds NOT ONE CHARACTER to
        -- the text"). The Stage C
        -- review optimised the sentence for width and bet that the button
        -- label alone would carry the affordance. Live, it did not: with
        -- can_swap the panel showed a "Swap Attachments" button beside a
        -- sentence that describes only the drop-a-card path, and the user's
        -- first reaction on finding the button was to ask whether they were
        -- supposed to press it. A path that needs no card in hand at all did
        -- not exist as far as the prompt was concerned.
        --
        -- So the text is CONDITIONAL now, and the width lesson survives as a
        -- BOUND rather than a ban: the no-swap arm is byte-for-byte untouched
        -- (the common case must not churn), and the swap arm must name the
        -- button verbatim without running away from the length a screenshot
        -- proved fits with the seat badge on.
        it("the equip prompt advertises the swap by name when one is available", function()
            local function text_for(can_swap)
                -- Pin echo: it is interpolated into the text, so a value left
                -- behind by another test would make this a width measurement
                -- of whatever ran last. Two digits is the realistic worst
                -- case (starting echo is ~10-20 per game_rules.md), and every
                -- Arial digit is the same 556 units wide, so the exact number
                -- does not matter -- only the digit count does.
                State.players.player1.echo = 16
                -- find_call returns the FIRST match, so the two renders must
                -- not share a buffer.
                ui_calls = {}
                UI_Decision._show_deploy_equip_select({
                    type = "deploy_equip_select",
                    player_key = "player1",
                    context = { sub_phase = "item_equip", can_swap = can_swap, has_attachment = true },
                })
                return find_call("enginePromptText", "text").val
            end

            local without_swap = text_for(false)
            local with_swap = text_for(true)

            assert.are_not.equal(
                without_swap,
                with_swap,
                "both arms read identically, so the swap button sits beside a sentence that never mentions it"
            )
            assert.truthy(
                with_swap:lower():find("swap attachments", 1, true),
                'the swap arm must name the button label verbatim ("Swap Attachments"), got: ' .. with_swap
            )
            -- Contract G4: prompt text is "SCREAMING NAME - <situation>".
            -- The seat token inside the parentheses went in C#7 (the badge
            -- names the seat); the sub-phase label did not, because "EQUIP
            -- ITEMS" is what distinguishes this DEPLOY prompt from the
            -- STAGING and PLACING ones.
            assert.truthy(
                with_swap:find("^DEPLOY %(EQUIP ITEMS%)"),
                "the swap arm dropped the G4 screaming name: " .. with_swap
            )
            -- The width bound, per arm, in PIXELS at each arm's OWN box.
            --
            -- This replaces a relative assertion (#with_swap <= #without_swap
            -- + 8) that could not see the defect it was written to catch. Two
            -- reasons it was measuring nothing:
            --   1. It compared the arms to EACH OTHER, so both could grow past
            --      their boxes together and stay green.
            --   2. It treated the arms as sharing a budget. They do not. The
            --      swap arm renders with a SECOND 140px button active, and a
            --      HorizontalLayout drops inactive children and their gap --
            --      so the swap arm's box is 278px against the no-swap arm's
            --      426px. A screenshot of the no-swap arm fitting is evidence
            --      about the 426px layout and says nothing about the 278px one.
            --      The string it green-lit clipped its last line in-game.
            assert_fits(without_swap, BOX_NO_SWAP, "the no-swap equip arm")
            assert_fits(with_swap, BOX_SWAP, "the swap equip arm")
            -- ...and the button itself is untouched: this adds a signpost, it
            -- does not move the affordance into the sentence.
            assert.are.equal("true", find_call("enginePromptBtn2", "active").val)
            assert.are.equal("Swap Attachments", find_call("enginePromptBtn2", "text").val)
        end)

        -- =====================================================
        -- C#3 (2026-08-14). `context.has_attachment` has ridden on this
        -- decision since phases.lua computed it for the auto-skip, and had
        -- ZERO readers here -- so BOTH arms above were also shown to a player
        -- holding no attachment at all, telling them to "Drop an attachment"
        -- as the only instruction on screen. That is an instruction they
        -- cannot follow, and the exits they DO have (Done Equipping; the Swap
        -- button) went unmentioned.
        --
        -- It is not a rare corner. `Phases._prompt_deploy_equip` auto-skips
        -- only when there is neither an attachment NOR a swap, so:
        --   * has_attachment=false, can_swap=true is a NORMAL prompt -- the
        --     player is asked precisely because the swap exists.
        --   * has_attachment=false, can_swap=false is reached through
        --     `{ after_action = true }`, which every equip / swap exit passes
        --     (phases.lua:5410, :5835, :5839) -- i.e. it is exactly what the
        --     player sees after the equip that emptied their hand.
        -- So the branch is 2x2, and each cell is budgeted at ITS OWN box: the
        -- can_swap cells render with a second 140px button and get 278px, the
        -- others get 426px.
        --
        -- These cases are the whole proof of C#3. The three tests above all
        -- hardcode has_attachment = true and would keep passing against the
        -- one-dimensional branch they were written for.
        -- =====================================================
        ---@param can_swap boolean
        ---@param has_attachment boolean
        ---@return string
        local function equip_text(can_swap, has_attachment)
            State.players.player1.echo = 16
            ui_calls = {}
            UI_Decision._show_deploy_equip_select({
                type = "deploy_equip_select",
                player_key = "player1",
                context = { sub_phase = "item_equip", can_swap = can_swap, has_attachment = has_attachment },
            })
            return find_call("enginePromptText", "text").val
        end

        it("does not tell an empty-handed player to drop a card when no swap exists", function()
            local text = equip_text(false, false)
            assert.is_nil(
                text:lower():find("drop", 1, true),
                "the player holds no attachment; a prompt whose only instruction is to drop one "
                    .. "cannot be obeyed: "
                    .. text
            )
            assert.truthy(
                text:find("Done Equipping", 1, true),
                "with nothing to drop and no swap, the button is the only exit -- name it verbatim: " .. text
            )
            assert.truthy(text:find("^DEPLOY %(EQUIP ITEMS%)"), "the G4 screaming name is missing: " .. text)
            -- btn1 only, so the 426px box.
            assert.are.equal("false", find_call("enginePromptBtn2", "active").val)
            assert_fits(text, BOX_NO_SWAP, "the empty-hand / no-swap equip arm")
        end)

        it("points an empty-handed player at the swap when one exists", function()
            local text = equip_text(true, false)
            assert.is_nil(
                text:lower():find("drop", 1, true),
                "the player holds no attachment, so the drop path is not open to them: " .. text
            )
            assert.truthy(
                text:find("Swap Attachments", 1, true),
                "the only path this player HAS is the swap; name the button verbatim: " .. text
            )
            assert.truthy(text:find("^DEPLOY %(EQUIP ITEMS%)"), "the G4 screaming name is missing: " .. text)
            -- btn2 is on, so this cell is budgeted at the tight 278px box.
            assert.are.equal("true", find_call("enginePromptBtn2", "active").val)
            assert_fits(text, BOX_SWAP, "the empty-hand / swap equip arm")
        end)

        it("is a 2x2 branch: all four cells say something different", function()
            -- A guard against collapsing the new cells back into the old ones
            -- by aliasing. Every pair differs, so no cell is a duplicate of
            -- another wearing a different condition.
            local cells = {
                ["swap=F,att=T"] = equip_text(false, true),
                ["swap=T,att=T"] = equip_text(true, true),
                ["swap=F,att=F"] = equip_text(false, false),
                ["swap=T,att=F"] = equip_text(true, false),
            }
            local seen = {}
            for key, text in pairs(cells) do
                assert.is_nil(
                    seen[text],
                    "two cells of the 2x2 render identically: "
                        .. tostring(seen[text])
                        .. " / "
                        .. key
                        .. " -> "
                        .. text
                )
                seen[text] = key
            end
        end)

        it("a missing has_attachment flag is treated as an empty hand", function()
            -- The flag is supplied by the only producer (phases.lua:5385), so
            -- this pins the FAILURE DIRECTION rather than a live path: a
            -- context that lost the field must degrade to the arm that tells
            -- the player about the buttons, never to the arm that tells them
            -- to drop a card they may not hold.
            ui_calls = {}
            UI_Decision._show_deploy_equip_select({
                type = "deploy_equip_select",
                player_key = "player1",
                context = { sub_phase = "item_equip", can_swap = false },
            })
            local text = find_call("enginePromptText", "text").val
            assert.is_nil(text:lower():find("drop", 1, true), text)
        end)

        it("deploy_equip_select btn2 resolves a { swap = true } envelope", function()
            local c2 = click("deploy_equip_select", onDecisionBtn2)
            assert.is_table(c2, "deploy_equip_select slot 2 is missing or falsy — btn2 is a dead button")
            assert.is_true(c2.swap, "the callback tests choice.swap; a bare value would be true for { x = false }")
        end)

        it("deploy_equip_select btn1 still says done", function()
            assert.are.equal("done", click("deploy_equip_select", onDecisionBtn1))
        end)

        it("_show_deploy_swap_source renders in the house style", function()
            UI_Decision._show_deploy_swap_source({
                type = "deploy_swap_source",
                player_key = "player1",
                context = { valid_targets = { { unit_id = "u1", card_name = "Cabra Mauler" } } },
            })
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("SWAP"), "house style is SCREAMING NAME — <situation>: " .. text.val)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.truthy(btn1.val:lower():find("cancel"))
            -- The equip prompt above is not the only surface of D7, and it was
            -- the only budgeted one. Both pickers paint btn1 ("Cancel") only,
            -- so their box is the no-swap 426 -- but painted_box() reads that
            -- off the render, so adding a second button here re-aims the
            -- assertion instead of invalidating it.
            --
            -- The one interpolated value is the source count, and every Arial
            -- digit is 556 units wide, so only its DIGIT COUNT can move this:
            -- +1 digit costs 7.8px against ~331px of leftover on the last line.
            assert_fits(text.val, painted_box(), "the swap SOURCE picker")
        end)

        it("_show_deploy_swap_target names the source unit", function()
            -- Driven with the WIDEST name the card pool can produce, not a
            -- short fixture. This prompt interpolates an UNBOUNDED string:
            -- source_name comes straight from State.units[...].card_name
            -- (phases.lua:5575), so the fixture is the only thing standing
            -- between the width budget below and the real worst case. The
            -- fixture that used to sit here, "Cabra Mauler", is 114px narrower
            -- than what the pool can hand this prompt -- enough that a whole
            -- extra WORD in the sentence stays green under it and clips under
            -- the real names.
            local source = widest_unit_name()
            UI_Decision._show_deploy_swap_target({
                type = "deploy_swap_target",
                player_key = "player1",
                context = { source_id = "u1", source_name = source, valid_targets = {} },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("SWAP"), "house style is SCREAMING NAME — <situation>: " .. text.val)
            assert.truthy(
                -- Plain find: card names carry commas and apostrophes, and one
                -- day a Lua pattern character.
                text.val:find(source, 1, true),
                "the player has to know which unit they are swapping WITH: " .. text.val
            )
            -- Tightest of the three D7 surfaces at 426px: today's widest name
            -- ("Nariev, Master of the Grotesque") lands the last line at
            -- 375.8, about one name-word from clipping ", or Cancel" -- the
            -- half of the sentence that says how to back out.
            assert_fits(text.val, painted_box(), "the swap TARGET picker")
        end)

        it("UI_Decision.show dispatches deploy_swap_source", function()
            UI_Decision.show({
                type = "deploy_swap_source",
                player_key = "player1",
                context = { valid_targets = {} },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text, "UI_Decision.show has no deploy_swap_source branch — nothing is painted")
        end)

        it("UI_Decision.show dispatches deploy_swap_target", function()
            UI_Decision.show({
                type = "deploy_swap_target",
                player_key = "player1",
                context = { source_id = "u1", source_name = "Cabra Mauler", valid_targets = {} },
            })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text, "UI_Decision.show has no deploy_swap_target branch — nothing is painted")
        end)

        it("both swap pickers cancel through a table envelope", function()
            for _, dtype in ipairs({ "deploy_swap_source", "deploy_swap_target" }) do
                local c1 = click(dtype, onDecisionBtn1)
                assert.is_table(c1, dtype .. " has no DECISION_BTN_CHOICES entry — btn1 is a dead button")
                assert.is_true(c1.cancel, dtype .. " btn1 must carry { cancel = true }, not a bare value")
            end
        end)

        -- G4 item 4. Both pickers are one seat's decision during that seat's
        -- deploy turn, so neither joins UI_Decision.show's globally-visible
        -- exemption list. The owner is only observable from outside through the
        -- online-play visibility write, so read it there.
        describe("prompt ownership", function()
            local original_Player

            before_each(function()
                original_Player = _G.Player
                _G.Player = setmetatable({}, {
                    __index = function(_, color)
                        return { color = color, seated = true }
                    end,
                })
                State.hot_seat = false
            end)

            after_each(function()
                _G.Player = original_Player
            end)

            local function last_visibility()
                local found = nil
                for _, c in ipairs(ui_calls) do
                    if c.id == "enginePrompt" and c.attr == "visibility" then
                        found = c
                    end
                end
                return found
            end

            it("deploy_swap_source is restricted to the seat being asked", function()
                UI_Decision.show({
                    type = "deploy_swap_source",
                    player_key = "player2",
                    context = { valid_targets = {} },
                })
                local v = last_visibility()
                assert.is_not_nil(v)
                assert.are.equal(State.players.player2.color, v.val)
            end)

            it("deploy_swap_target is restricted to the seat being asked", function()
                UI_Decision.show({
                    type = "deploy_swap_target",
                    player_key = "player2",
                    context = { source_id = "u1", source_name = "Cabra Mauler", valid_targets = {} },
                })
                local v = last_visibility()
                assert.is_not_nil(v)
                assert.are.equal(State.players.player2.color, v.val)
            end)
        end)
    end)

    -- =========================================================
    -- C#7 (user ruling, 2026-08-14): the seat is named ONCE.
    --
    -- The seat badge (enginePromptOwner) sits immediately left of the prompt
    -- text and says "P1 Red" / "P2 Blue" on every owned prompt. The twelve
    -- builders below each baked a second copy of that same fact into the
    -- SENTENCE -- "DEPLOY (P1 STAGING)", "ACTION — Player 1: ...", "RELIC
    -- CLAIM — Player 2: ..." -- so the panel read "P1 Red | ... Player 1 ...".
    -- The first defect a screenshot pass found (2026-08-13) was exactly this
    -- double-naming on the placement banner.
    --
    -- THE TEST IS SEAT-INVARIANCE, not a string match on "P%d". A regex for
    -- the token would pass the moment someone wrote "Player One" or moved the
    -- number into a suffix; rendering the SAME situation for both seats and
    -- demanding byte-identical text cannot be satisfied by any text that
    -- carries the seat, whatever spelling it uses.
    --
    -- The second half is the load-bearing one: the badge must still be
    -- painted, and must still name the two seats DIFFERENTLY. Stripping the
    -- text without that is not "say it once", it is "say it never".
    --
    -- DELIBERATELY NOT IN THIS SWEEP (verified individually, see the
    -- companion tests):
    --   * die_roll, setup_bid_tiebreak_roll, end_phase_claim_order --
    --     UI_Decision.show forces _current_prompt_owner = nil for all three
    --     (ui.lua's owner-less branch), so they paint NO badge. They are the
    --     only prompts in the game where the sentence is the sole identifier.
    --   * _show_swift_reaction -- names the CASTER while the badge names the
    --     RESPONDER. The two naming DIFFERENT seats is the information.
    --   * the btn2 labels ("P2 deploys first", "Defer: P2 first", "P2 claims
    --     first") -- they name the OTHER seat, which no badge ever shows.
    -- =========================================================
    describe("owned prompts name the seat once, and it is the badge (C#7)", function()
        local original_Setup

        before_each(function()
            -- _show_deployment_zone_choice spawns the four corner buttons via
            -- Setup, which this file does not load -- but busted shares one
            -- Lua state across spec files, so the real module can be sitting
            -- on _G from another file and would reach for table objects that
            -- do not exist in this harness.
            original_Setup = _G.Setup
            _G.Setup = nil
            -- Anything the builders interpolate must be seat-INDEPENDENT, or
            -- the comparison below measures the fixture rather than the text.
            State.players.player1.echo = 7
            State.players.player2.echo = 7
        end)

        after_each(function()
            _G.Setup = original_Setup
        end)

        ---Render one builder for one seat; return its prompt text and badge.
        ---Routed through UI_Decision.show, NOT the _show_ builder directly:
        ---the badge is painted from `_current_prompt_owner`, and only show()
        ---sets it. Calling the builder on its own leaves whatever the previous
        ---test owned in place, which makes the badge half of this sweep read
        ---history instead of this render.
        ---@param dtype string
        ---@param pk string
        ---@param ctx table|nil
        ---@return string text, string|nil badge
        local function render(dtype, pk, ctx)
            ui_calls = {}
            assert.is_true(
                UI_Decision.show({ type = dtype, player_key = pk, context = ctx or {} }),
                "UI_Decision.show has no branch for " .. dtype
            )
            local t = find_call("enginePromptText", "text")
            assert.is_not_nil(t, "nothing was painted at all")
            local b = find_last_call_shared("enginePromptOwner", "text")
            return t.val, b and b.val or nil
        end

        -- Every owned builder that used to bake a seat into its sentence.
        -- `ctx_for` takes the seat so the two renders describe the SAME
        -- situation from each seat -- the turn-order pair read the initiative
        -- holder out of context, and it is always the seat being asked
        -- (phases.lua:4524 and :533 both set player_key = init_pk).
        local CASES = {
            { "deployment_zone_choice", "deployment_zone_choice" },
            {
                "deploy_select",
                "deploy_select",
                function()
                    return { deployable = { "a", "b" }, staged = {} }
                end,
            },
            {
                "deploy_equip_select (no swap)",
                "deploy_equip_select",
                function()
                    return { sub_phase = "item_equip", can_swap = false, has_attachment = true }
                end,
            },
            {
                "deploy_equip_select (swap)",
                "deploy_equip_select",
                function()
                    return { sub_phase = "item_equip", can_swap = true, has_attachment = true }
                end,
            },
            {
                "deploy_equip_target",
                "deploy_equip_target",
                function()
                    return { item_name = "Ring of Vitality" }
                end,
            },
            {
                "deploy_swap_source",
                "deploy_swap_source",
                function()
                    return { valid_targets = { { unit_id = "u1" } } }
                end,
            },
            {
                "deploy_swap_target",
                "deploy_swap_target",
                function()
                    return { source_id = "u1", source_name = "Cabra Mauler" }
                end,
            },
            {
                "deploy_place",
                "deploy_place",
                function()
                    return { staged = { { card_name = "Cabra Mauler" } } }
                end,
            },
            {
                "action_select_unit",
                "action_select_unit",
                function()
                    return { activatable = { "u1", "u2" } }
                end,
            },
            {
                "deploy_order",
                "deploy_order",
                function(pk)
                    return { initiative_player = pk }
                end,
            },
            {
                "action_first_activator",
                "action_first_activator",
                function(pk)
                    return { initiative_player = pk }
                end,
            },
            {
                "relic_claim",
                "relic_claim",
                function()
                    return { claimable = { { unit_id = "u1" } } }
                end,
            },
            -- S52 CA-26: owned at the retaliator's seat, so the badge names it.
            {
                "retaliation_offer",
                "retaliation_offer",
                function()
                    return { kind = "free_hit", retaliator_card = "Brute", target_card = "Knight" }
                end,
            },
            -- S79 (R-28): the quiet-point window, owned at the NON-active
            -- seat; its sentence names the active UNIT, never a seat.
            {
                "proactive_swift_window",
                "proactive_swift_window",
                function()
                    return { unit_id = "u1", available_swifts = { "Drown in Oblivion" } }
                end,
            },
            -- S79 F1 (EB-a): Enforce Balance's discard, at the OPPONENT's seat.
            {
                "enforce_balance_discard",
                "enforce_balance_discard",
                function()
                    return { remaining = 1, entries = { { name = "Shatter", label = "Shatter" } } }
                end,
            },
        }

        for _, case in ipairs(CASES) do
            local label, dtype, ctx_for = case[1], case[2], case[3]

            it(label .. " reads the same from either seat", function()
                local t1 = render(dtype, "player1", ctx_for and ctx_for("player1") or nil)
                local t2 = render(dtype, "player2", ctx_for and ctx_for("player2") or nil)
                assert.are.equal(
                    t1,
                    t2,
                    label
                        .. " still names the seat in its own sentence, beside a badge that already does: \n  P1: "
                        .. t1
                        .. "\n  P2: "
                        .. t2
                )
            end)

            it(label .. " still identifies the seat, through the badge", function()
                local _, b1 = render(dtype, "player1", ctx_for and ctx_for("player1") or nil)
                local _, b2 = render(dtype, "player2", ctx_for and ctx_for("player2") or nil)
                assert.is_not_nil(b1, label .. " painted no badge -- stripping the text makes it anonymous")
                assert.are_not.equal(b1, b2, label .. " badges both seats identically: " .. tostring(b1))
            end)
        end

        -- The exemptions, verified rather than taken from the briefing. Each
        -- is checked for BOTH halves: no badge is painted, and the seat is
        -- therefore still in the sentence.
        --
        -- The three do not name the seat the same way. die_roll and the
        -- roll-off name the seat COLOUR of whoever must roll; claim order
        -- names the initiative holder in "Player N" form, and that is NOT
        -- d.player_key (State.initiative is). So the expected token is per
        -- case rather than one fuzzy predicate that would pass on the "2" in
        -- "d20".
        it("the three badge-less prompts keep their seat name -- they have nothing else", function()
            State.players.player2.color = "Blue"
            State.initiative = "player2"
            for _, case in ipairs({
                { { type = "die_roll", player_key = "player2", context = { reason = "attack" } }, "Blue" },
                { { type = "setup_bid_tiebreak_roll", player_key = "player2", context = {} }, "Blue" },
                { { type = "end_phase_claim_order", player_key = "player2", context = {} }, "Player 2" },
            }) do
                local d, token = case[1], case[2]
                ui_calls = {}
                UI_Decision.show(d)
                assert.are.equal(
                    "false",
                    find_last_call_shared("enginePromptOwner", "active").val,
                    d.type .. " paints a badge after all -- then it should be stripped like the rest"
                )
                local text = find_call("enginePromptText", "text").val
                assert.truthy(
                    text:find(token, 1, true),
                    d.type .. " has no badge AND no seat in its text -- nobody can tell whose it is: " .. text
                )
            end
        end)

        it("swift_reaction still names the CASTER, which is not the seat the badge names", function()
            -- The badge says P1 (the responder). The sentence says who is
            -- casting. Collapsing that to one name loses the contrast that IS
            -- the information.
            ui_calls = {}
            UI_Decision._show_swift_reaction({
                type = "swift_reaction",
                player_key = "player1",
                context = {
                    window_type = "spell_play",
                    trigger_context = { player_key = "player2", card_name = "Ember Lance" },
                    available_swifts = { "Counterspell" },
                },
            })
            local text = find_call("enginePromptText", "text").val
            assert.truthy(text:find("P2", 1, true), "the responder cannot tell who is casting at them: " .. text)
        end)

        it("the turn-order buttons still name the OTHER seat, which no badge shows", function()
            ui_calls = {}
            UI_Decision._show_deploy_order({
                type = "deploy_order",
                player_key = "player1",
                context = { initiative_player = "player1" },
            })
            assert.truthy(find_call("enginePromptBtn2", "text").val:find("P2", 1, true))
        end)
    end)

    -- =========================================================
    -- C#8, the width half. Lives in THIS describe, next to the prompt budget,
    -- because the Arial metric table and the greedy-wrap model are here and
    -- there must be exactly one of each.
    --
    -- engineHint is a different box from enginePrompt: width 520, padding 6
    -- (=> 508 content), height 38, padding 6 (=> 26 content), and its Text is
    -- fontSize 13, not 14. 26px of content height holds ONE 13px line
    -- (13 * 17/14 ~= 15.8), so the hint has no second line to spill into --
    -- it clips, silently, exactly like the prompt does.
    --
    -- The metric helpers above are calibrated at fontSize 14. Glyph advances
    -- are linear in font size, so wrapping 13px text in a 508px box is
    -- arithmetically identical to wrapping 14px text in a 508 * 14/13 box,
    -- and reusing them that way beats keeping a second copy of the table.
    -- =========================================================
    describe("the setup hint fits the hint panel (C#8)", function()
        local HINT_BOX_13 = 520 - 2 * 6
        local HINT_BOX = HINT_BOX_13 * FONT_SIZE / 13

        ---Paint one setup sub-state and return the hint line it produced.
        ---@param setup function
        ---@return string
        local function hint_for(setup)
            State.current_phase = "setup"
            State.pending_decision = nil
            State.placement = nil
            setup()
            ui_calls = {}
            UI_Engine.update()
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == "engineHintText" and c.attr == "text" then
                    found = c.val
                end
            end
            assert.is_not_nil(found, "no hint painted")
            return found
        end

        local SUB_STATES = {
            ready = function() end,
            terrain_order_roll = function()
                State.placement = { stage = "terrain_1", _drops_open = false }
                State.pending_decision = { type = "setup_bid_tiebreak_roll", context = { label = "TERRAIN ORDER" } }
            end,
            terrain = function()
                State.placement = { stage = "terrain_1", _drops_open = true }
            end,
            husks = function()
                State.placement = { stage = "husks", _drops_open = true }
            end,
            bid_tiebreak_roll = function()
                State.pending_decision = { type = "setup_bid_tiebreak_roll", context = {} }
            end,
            mulligan = function()
                State.pending_decision = { type = "mulligan", context = {} }
            end,
            setup_bid = function()
                State.pending_decision = { type = "setup_bid", context = {} }
            end,
            setup_bid_choice = function()
                State.pending_decision = { type = "setup_bid_choice", context = {} }
            end,
            deployment_zone_choice = function()
                State.pending_decision = { type = "deployment_zone_choice", context = {} }
            end,
        }

        it("every setup sub-state hint is ONE line in the 508px panel", function()
            for name, setup in pairs(SUB_STATES) do
                local text = hint_for(setup)
                local lines = wrap_lines(text, HINT_BOX)
                assert.are.equal(
                    1,
                    #lines,
                    ("the %s hint wraps to %d lines in a panel that shows 1 (%.1fpx of 13px text in %dpx): %s"):format(
                        name,
                        #lines,
                        text_width(text) * 13 / FONT_SIZE,
                        HINT_BOX_13,
                        text
                    )
                )
            end
        end)
    end)

    -- S92 fix round: the attention notice takes the SAME one-line box.
    describe("the attention hint fits the hint panel (S92, ruling M5-ctl-1)", function()
        local HINT_BOX_13 = 520 - 2 * 6
        local HINT_BOX = HINT_BOX_13 * FONT_SIZE / 13
        local LONG_CARD = "Nariev, Master of the Grotesque" -- the longest CARD_DB name (31)
        local CASES = {
            { card = LONG_CARD, believed = "in the deck; its card is still on Countess Morrida Umberland" },
            {
                card = LONG_CARD,
                believed = "equipped to Countess Morrida Umberland; its card is on the dead unit's dock",
            },
            { card = "Sek'Takar, Scarred Arsonist", believed = "in player2's hand, not on the discard pile" },
            {
                class = "gave_up",
                card = "hammerhafts_heritage_draw",
                believed = "an answer kept being rejected; no prompt is up",
            },
            {
                card = "Vengeance and Retribution",
                believed = "Vengeance and Retribution still on unit_12; Great Shield on no unit (was unit_13's)",
            },
            {
                source = "Relic return",
                card = "relic_guid_0123456789abcdef",
                believed = "in the relic deck; its card could not be found",
            },
        }

        it("every realistic attention line is ONE line in the 508px box at fontSize 13", function()
            for _, info in ipairs(CASES) do
                local text = UI_Engine.attention_hint_text(info)
                local lines = wrap_lines(text, HINT_BOX)
                assert.are.equal(
                    1,
                    #lines,
                    ("wraps to %d lines (%.1fpx of 13px text in %dpx): %s"):format(
                        #lines,
                        text_width(text) * 13 / FONT_SIZE,
                        HINT_BOX_13,
                        text
                    )
                )
                assert.is_true(#UI_Engine._glyphs(text) <= UI_Engine.ATTENTION_HINT_MAX, text)
                -- `believed` is KEPT: at least its first word survives the trim.
                local first_word = info.believed:match("^(%S+)")
                assert.is_truthy(text:find(" — " .. first_word, 1, true), "believed was dropped: " .. text)
            end
        end)

        it("the cap is what makes it fit: an untrimmed long line would wrap", function()
            local info = CASES[2]
            local raw = "Table check: " .. info.card .. " — " .. info.believed
            assert.is_true(#wrap_lines(raw, HINT_BOX) > 1, "PRECONDITION: the raw line is too long for one line")
        end)
    end)

    describe("Death's Whisper prompt (Phase C Task 1 / C1)", function()
        it("_show_deaths_whisper renders the prompt with the peeked card and Bottom/Keep on top buttons", function()
            local d = {
                type = "deaths_whisper",
                player_key = "player1",
                context = { card = "Ember Lance" },
            }
            UI_Decision._show_deaths_whisper(d)
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("DEATH'S WHISPER"))
            assert.truthy(text.val:find("Ember Lance"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Bottom", btn1.val)
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            assert.are.equal("Keep on top", btn2.val)
        end)

        it("UI_Decision.show dispatches deaths_whisper", function()
            local d = {
                type = "deaths_whisper",
                player_key = "player1",
                context = { card = "Ember Lance" },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1, "UI_Decision.show has no deaths_whisper branch — nothing is painted")
            assert.are.equal("Bottom", btn1.val)
        end)

        it("onDecisionBtn1 resolves deaths_whisper with { place = 'bottom' }", function()
            local resolved = nil
            State.pending_decision = {
                type = "deaths_whisper",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.is_table(resolved)
            assert.are.equal("bottom", resolved.place)
        end)

        it("onDecisionBtn2 resolves deaths_whisper with { place = 'top' }", function()
            local resolved = nil
            State.pending_decision = {
                type = "deaths_whisper",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn2()
            assert.is_table(resolved)
            assert.are.equal("top", resolved.place)
        end)
    end)

    describe("Call the Fallen prompt (Phase C Task 3 / C2)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        it("_show_call_the_fallen renders the HUD prompt and the card-pick panel", function()
            local d = {
                type = "call_the_fallen",
                player_key = "player1",
                context = { matches = { "Stitched Corpse", "Fleshripper" } },
            }
            UI_Decision._show_call_the_fallen(d)

            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("CALL THE FALLEN"))
            assert.truthy(text.val:find("2"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
            -- btn2 must not be active — Decline is the only HUD button; the
            -- pick itself comes from the card-pick panel's slot clicks.
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("false", btn2_active.val)

            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            assert.are.equal("Stitched Corpse", find_last_call("engineSwiftReactionBtn1", "text").val)
            assert.are.equal("Fleshripper", find_last_call("engineSwiftReactionBtn2", "text").val)
        end)

        it("UI_Decision.show dispatches call_the_fallen", function()
            local d = {
                type = "call_the_fallen",
                player_key = "player1",
                context = { matches = { "Stitched Corpse" } },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1, "UI_Decision.show has no call_the_fallen branch — nothing is painted")
            assert.are.equal("Decline", btn1.val)
        end)

        it("onDecisionBtn1 resolves call_the_fallen with 'decline'", function()
            local resolved = nil
            State.pending_decision = {
                type = "call_the_fallen",
                context = { matches = { "Stitched Corpse" } },
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("decline", resolved)
        end)

        it("a swift-reaction slot click resolves call_the_fallen with { card_name = ... }", function()
            local resolved = nil
            State.pending_decision = {
                type = "call_the_fallen",
                player_key = "player1",
                context = { matches = { "Stitched Corpse", "Fleshripper" } },
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_call_the_fallen(State.pending_decision)
            onSwiftReactionBtn2Click()
            assert.are.same({ card_name = "Fleshripper" }, resolved)
        end)
    end)

    -- =========================================================
    -- Liastrum Transmuter prompt (Phase C Task 4 / C3). Finding 10
    -- (2026-08-05 whole-branch review): this was the only one of the five
    -- Phase C reactive prompts with NO ui_spec coverage at all -- everything
    -- below only existed as the s23ui in-TTS harness scenario. Mirrors the
    -- Call the Fallen block above (same HUD-prompt + card-pick-panel shape),
    -- plus a G4-specific pin: the picker entry decorates its label with the
    -- discounted cost but must resolve with the BARE card name.
    -- =========================================================
    describe("Liastrum Transmuter prompt (Phase C Task 4 / C3)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        local saved_card_db
        before_each(function()
            saved_card_db = _G.CARD_DB
            _G.CARD_DB = {
                ["Deadly Bargain"] = { card_type = "channel", echo_cost = 4 },
            }
        end)
        after_each(function()
            _G.CARD_DB = saved_card_db
        end)

        it("_show_liastrum_transmuter renders the HUD prompt and the discounted card-pick panel", function()
            local d = {
                type = "liastrum_transmuter",
                player_key = "player1",
                context = { playable = { "Deadly Bargain" }, discount = 2 },
            }
            UI_Decision._show_liastrum_transmuter(d)

            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("LIASTRUM TRANSMUTER"))
            assert.truthy(text.val:find("2 fewer echo"))
            assert.truthy(text.val:find("1 available"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
            -- btn2 must not be active — Decline is the only HUD button; the
            -- pick itself comes from the card-pick panel's slot clicks.
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("false", btn2_active.val)

            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            -- G4: the entry decorates its label with the DISCOUNTED cost
            -- (4 - 2 = 2) -- the slot button must show the decorated text.
            -- The companion slot-click spec below is what would catch a
            -- future edit collapsing { label, name } into a bare string.
            assert.are.equal("Deadly Bargain (2)", find_last_call("engineSwiftReactionBtn1", "text").val)
        end)

        it("UI_Decision.show dispatches liastrum_transmuter", function()
            local d = {
                type = "liastrum_transmuter",
                player_key = "player1",
                context = { playable = { "Deadly Bargain" }, discount = 2 },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1, "UI_Decision.show has no liastrum_transmuter branch — nothing is painted")
            assert.are.equal("Decline", btn1.val)
        end)

        it("onDecisionBtn1 resolves liastrum_transmuter with 'decline'", function()
            local resolved = nil
            State.pending_decision = {
                type = "liastrum_transmuter",
                context = { playable = { "Deadly Bargain" }, discount = 2 },
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("decline", resolved)
        end)

        it(
            "a swift-reaction slot click resolves liastrum_transmuter with { card_name = <bare name> }, "
                .. "NOT the decorated label (G4: label decorates display only, entry.name is the value "
                .. "the decision resolves with — a future edit collapsing {label, name} to a plain "
                .. "string would resolve with the decorated '...(2)' text instead, which this catches)",
            function()
                local resolved = nil
                State.pending_decision = {
                    type = "liastrum_transmuter",
                    player_key = "player1",
                    context = { playable = { "Deadly Bargain" }, discount = 2 },
                    callback = function(c)
                        resolved = c
                    end,
                }
                UI_Decision._show_liastrum_transmuter(State.pending_decision)
                onSwiftReactionBtn1Click()
                assert.are.same({ card_name = "Deadly Bargain" }, resolved)
            end
        )
    end)

    describe("Relentless Surge prompt (Phase C Task 5 / C4)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        it("_show_relentless_surge renders the HUD prompt and a card-pick panel of the live hand", function()
            State.players.player1.hand = { "Card1", "Card2" }
            local d = {
                type = "relentless_surge",
                player_key = "player1",
                context = { unit_id = "u1", card_name = "Tragedy of Greed" },
            }
            UI_Decision._show_relentless_surge(d)

            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("RELENTLESS SURGE"))
            assert.truthy(text.val:find("Tragedy of Greed"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
            -- btn2 must not be active — Decline is the only HUD button; the
            -- discard pick itself comes from the card-pick panel's slot
            -- clicks, same convention as Call the Fallen / Liastrum
            -- Transmuter.
            local btn2_active = find_call("enginePromptBtn2", "active")
            assert.is_not_nil(btn2_active)
            assert.are.equal("false", btn2_active.val)

            local panel = find_last_call("engineSwiftReaction", "active")
            assert.is_not_nil(panel)
            assert.are.equal("true", panel.val)
            assert.are.equal("Card1", find_last_call("engineSwiftReactionBtn1", "text").val)
            assert.are.equal("Card2", find_last_call("engineSwiftReactionBtn2", "text").val)
        end)

        it("reads the hand LIVE from State (not a stale context snapshot)", function()
            State.players.player1.hand = { "OnlyCard" }
            local d = {
                type = "relentless_surge",
                player_key = "player1",
                context = { unit_id = "u1", card_name = "unit" },
            }
            UI_Decision._show_relentless_surge(d)
            assert.are.equal("OnlyCard", find_last_call("engineSwiftReactionBtn1", "text").val)
        end)

        it("UI_Decision.show dispatches relentless_surge", function()
            State.players.player1.hand = { "Card1" }
            local d = {
                type = "relentless_surge",
                player_key = "player1",
                context = { unit_id = "u1", card_name = "unit" },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1, "UI_Decision.show has no relentless_surge branch — nothing is painted")
            assert.are.equal("Decline", btn1.val)
        end)

        it("onDecisionBtn1 resolves relentless_surge with 'decline'", function()
            local resolved = nil
            State.pending_decision = {
                type = "relentless_surge",
                context = { unit_id = "u1", card_name = "unit" },
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("decline", resolved)
        end)

        it("a swift-reaction slot click resolves relentless_surge with { card_name = ... }", function()
            State.players.player1.hand = { "Card1", "Card2" }
            local resolved = nil
            State.pending_decision = {
                type = "relentless_surge",
                player_key = "player1",
                context = { unit_id = "u1", card_name = "unit" },
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_relentless_surge(State.pending_decision)
            onSwiftReactionBtn2Click()
            assert.are.same({ card_name = "Card2" }, resolved)
        end)

        -- Fix round 1 (finding 2): a FULL Config.STARTING_HAND_SIZE (7)
        -- starting hand -- the concrete worst case the finding names ("on
        -- the very first activation of a game the player holds 7+ cards")
        -- -- every card must be reachable, including the 7th, which the OLD
        -- 6-slot truncation made permanently unselectable.
        it("every card in a full 7-card starting hand is reachable, including the 7th (fix round 1)", function()
            State.players.player1.hand = { "C1", "C2", "C3", "C4", "C5", "C6", "C7" }
            assert.are.equal(Config.STARTING_HAND_SIZE, #State.players.player1.hand)
            local resolved = nil
            State.pending_decision = {
                type = "relentless_surge",
                player_key = "player1",
                context = { unit_id = "u1", card_name = "unit" },
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision._show_relentless_surge(State.pending_decision)

            -- "C7" is on page 2 -- unreachable before this fix.
            onSwiftReactionBtn6Click() -- More: page 1 -> page 2
            assert.are.equal("C6", find_last_call("engineSwiftReactionBtn1", "text").val)
            assert.are.equal("C7", find_last_call("engineSwiftReactionBtn2", "text").val)
            onSwiftReactionBtn2Click()
            assert.are.same({ card_name = "C7" }, resolved)
        end)
    end)

    describe("Last Wail prompt (Phase C Task 6 / C5)", function()
        -- Modelled on Persist/Overwatch: a plain Yes/No HUD prompt, resolved
        -- through DECISION_BTN_CHOICES.last_wail. Table envelopes
        -- ({last_wail=true|false}) rather than bare booleans for the same
        -- reason as persist/overwatch/distract — onDecisionBtn2 only fires
        -- for a truthy choices[2], so a plain `false` would leave the No
        -- button unable to resolve anything. The action itself (attack /
        -- move / skill, up to 2 AP) reuses the EXISTING
        -- action_granted_ap_choose UI — no new action UI here.
        it("_show_last_wail renders the prompt with the card name and Yes/No buttons", function()
            local d = {
                type = "last_wail",
                player_key = "player1",
                context = { unit_id = "sp1", card_name = "Armored Revenant", ap = 2 },
            }
            UI_Decision._show_last_wail(d)
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("LAST WAIL"))
            assert.truthy(text.val:find("Armored Revenant"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Yes", btn1.val)
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            assert.are.equal("No", btn2.val)
        end)

        it("UI_Decision.show dispatches last_wail", function()
            local d = {
                type = "last_wail",
                player_key = "player1",
                context = { unit_id = "sp1", card_name = "Armored Revenant", ap = 2 },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1, "UI_Decision.show has no last_wail branch — nothing is painted")
            assert.are.equal("Yes", btn1.val)
        end)

        it("onDecisionBtn1 resolves last_wail with { last_wail = true }", function()
            local resolved = nil
            State.pending_decision = {
                type = "last_wail",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.is_table(resolved)
            assert.is_true(resolved.last_wail)
        end)

        it("onDecisionBtn2 resolves last_wail with { last_wail = false }", function()
            local resolved = nil
            State.pending_decision = {
                type = "last_wail",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn2()
            assert.is_table(resolved)
            assert.is_false(resolved.last_wail)
        end)
    end)

    describe("Cleave free-attack prompt (TODO 6)", function()
        it("_show_cleave_attack renders the prompt with a Decline button", function()
            local d = {
                type = "cleave_attack",
                player_key = "player1",
                context = { unit_id = "rev", card_name = "Armored Revenant", targets = { { unit_id = "e1" } } },
            }
            UI_Decision._show_cleave_attack(d)
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("CLEAVE"))
            assert.truthy(text.val:find("Armored Revenant"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
        end)

        it("UI_Decision.show dispatches cleave_attack", function()
            local d = {
                type = "cleave_attack",
                player_key = "player1",
                context = { unit_id = "rev", card_name = "Armored Revenant", targets = {} },
            }
            UI_Decision.show(d)
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Decline", btn1.val)
        end)

        it("onDecisionBtn1 resolves cleave_attack with 'decline'", function()
            local resolved = nil
            State.pending_decision = {
                type = "cleave_attack",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            onDecisionBtn1()
            assert.are.equal("decline", resolved)
        end)
    end)

    describe("Spell Immunity prompt (S24 Stage 6)", function()
        -- Raised at spell RESOLUTION time by Spells._filter_immune_targets --
        -- after the counter-spell window, before the resolver runs -- once per
        -- target of the cast that has the skill, at the DEFENDER's seat.
        --
        -- Until this stage "spell_immunity" was an ORPHAN decision type: no
        -- DECISION_BTN_CHOICES entry, no render handler, no dispatch branch. A
        -- prompt of that type fell through UI_Decision.show's chain to the
        -- `if not handler` arm, which prints "[no UI handler for decision type
        -- spell_immunity] -- refusing this prompt" and returns false, and
        -- main.lua treats a false return as a refusal. The engine could be
        -- perfectly correct and the skill would still never fire from a seat.
        -- Each of the three pieces is pinned below.
        local function make_decision()
            return {
                type = "spell_immunity",
                unit_id = "si_h",
                player_key = "player2",
                context = { spell_name = "Twin Flames", target_id = "si_h" },
            }
        end

        before_each(function()
            State.units["si_h"] = { card_name = "Gateway Guardian", owner = "player2", health = 8 }
        end)

        it("_show_spell_immunity renders the holder, the spell, and Ignore/Allow", function()
            UI_Decision._show_spell_immunity(make_decision())
            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("SPELL IMMUNITY"))
            assert.truthy(text.val:find("Gateway Guardian"))
            -- The spell name is not decoration: the same holder can be offered
            -- this choice twice in one activation, and "ignore it" is only
            -- answerable if you know what "it" is.
            assert.truthy(text.val:find("Twin Flames"))
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1)
            assert.are.equal("Ignore", btn1.val)
            local btn2 = find_call("enginePromptBtn2", "text")
            assert.is_not_nil(btn2)
            assert.are.equal("Allow", btn2.val)
        end)

        it("degrades to labels instead of erroring when the unit and context are missing", function()
            -- A render that throws leaves the decision parked in the single
            -- slot with nothing on screen, which stalls the whole cast.
            UI_Decision._show_spell_immunity({ type = "spell_immunity", unit_id = "si_ghost" })
            local text = find_call("enginePromptText", "text")
            assert.is_not_nil(text)
            assert.truthy(text.val:find("si_ghost"))
            assert.are.equal("Ignore", find_call("enginePromptBtn1", "text").val)
        end)

        it("UI_Decision.show dispatches spell_immunity instead of refusing it", function()
            local ok = UI_Decision.show(make_decision())
            assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
            local btn1 = find_call("enginePromptBtn1", "text")
            assert.is_not_nil(btn1, "UI_Decision.show has no spell_immunity branch -- nothing is painted")
            assert.are.equal("Ignore", btn1.val)
        end)

        it("is owner-scoped to the DEFENDER's seat, not globally visible", function()
            -- The holder is normally the non-active opponent, so this prompt
            -- belongs to whoever owns it -- prompting the caster instead was
            -- exactly the shape of the S22 Distract live bug. "" here would
            -- mean the type had been added to UI_Decision.show's
            -- globally-visible exception list (die_roll / end_phase_claim_order
            -- / setup_bid_tiebreak_roll), where it does not belong.
            local original_Player = _G.Player
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return { color = color, seated = true }
                end,
            })
            State.hot_seat = false
            UI_Decision.show(make_decision())
            _G.Player = original_Player
            local v = find_last_call_shared("enginePrompt", "visibility")
            assert.is_not_nil(v)
            assert.are.equal("Blue", v.val, "player2 (the holder's owner) is Blue")
        end)

        it("onDecisionBtn1 resolves spell_immunity with { ignore = true }", function()
            local resolved = nil
            local d = make_decision()
            d.callback = function(c)
                resolved = c
            end
            State.pending_decision = d
            onDecisionBtn1()
            assert.is_table(resolved)
            assert.is_true(resolved.ignore)
        end)

        it("onDecisionBtn2 (Allow) must NOT make the target immune", function()
            local resolved, engine_saw = nil, nil
            local d = make_decision()
            d.callback = function(c)
                resolved = c
                -- The predicate Spells.check_spell_immunity applies to this
                -- answer, byte for byte (lua/effects/spells.lua). Mirrored here
                -- so the regression is caught at the UI layer, where it is
                -- introduced, rather than only where it is felt.
                engine_saw = type(c) == "table" and c.ignore == true
            end
            State.pending_decision = d
            onDecisionBtn2()

            -- Two separate defects are pinned by these three assertions.
            -- (1) A bare `false` in DECISION_BTN_CHOICES slot 2 makes
            --     onDecisionBtn2's `if choices[2]` never fire: nothing
            --     resolves, `resolved` stays nil, "Allow" is a DEAD button and
            --     the only way out of the prompt is to ignore the spell.
            -- (2) An engine callback written `if choice then` reads this
            --     envelope as YES -- the S21 Overwatch "the No button shoots"
            --     defect, here "the Allow button makes you immune".
            assert.is_table(resolved, "Allow resolved nothing -- the button is dead")
            assert.is_false(resolved.ignore)
            assert.is_false(engine_saw, "Allow must never make the target immune")
        end)

        it("the two buttons resolve to opposite answers", function()
            local answers = {}
            for _, click in ipairs({ onDecisionBtn1, onDecisionBtn2 }) do
                local d = make_decision()
                d.callback = function(c)
                    table.insert(answers, type(c) == "table" and c.ignore == true)
                end
                State.pending_decision = d
                click()
            end
            assert.are.same({ true, false }, answers)
        end)
    end)

    -- =========================================================
    -- S24 Stage 8: the orphan legacy decision prompts.
    --
    -- Ten decision types raised by lua/effects/legacies.lua had NO render
    -- path at all: no _show_ handler, no UI_Decision.show branch, no
    -- DECISION_BTN_CHOICES entry. A prompt of any of those types fell
    -- through show()'s dispatch chain to the `if not handler` arm, which
    -- prints "[no UI handler for decision type X] -- refusing this prompt"
    -- and returns false -- and main.lua treats a false return as a REFUSAL.
    -- So these reactions were silently LOST, not hung: the engine could be
    -- perfectly correct and the legacy would still never fire from a seat.
    -- Exactly the shape spell_immunity was in before S24 Stage 6.
    --
    -- Two of the ten are absent from this block ON PURPOSE, and the sweep at
    -- the bottom pins that reasoning so it can't rot:
    --   * entrap_the_mind -- the engine sweep DELETED the bespoke type and
    --     routed the effect through Phases._run_granted_ap_action, so it
    --     renders on the EXISTING action_granted_ap_choose UI. A branch for
    --     it here would be dead code, so its absence is asserted, not
    --     assumed.
    --   * soul_tethering became THREE chained types, so it gets three
    --     handlers rather than one.
    --
    -- Per type this block pins three things:
    --   (1) UI_Decision.show returns true and paints -- i.e. it reaches the
    --       real handler, not the "no UI handler" fallback;
    --   (2) the REAL onDecisionBtn1 / onDecisionBtn2 globals resolve it;
    --   (3) THE ENVELOPE REGRESSION: the decline button ("No" / "Discard" /
    --       "Keep on top" / "Decline") must produce the DECLINE outcome, not
    --       the accept one. Two distinct defects live here, and both have
    --       shipped before -- a bare `false` in DECISION_BTN_CHOICES slot 2
    --       makes onDecisionBtn2's `if choices[2]` never fire, so the second
    --       button is DEAD and the prompt can only be answered "yes" (S21
    --       Overwatch: the No button fired the shot; spell_immunity: the
    --       Allow button was dead); and an engine callback written
    --       `if choice then` reads a `{ x = false }` envelope as YES. Each
    --       type below therefore mirrors its OWN engine predicate, byte for
    --       byte from lua/effects/legacies.lua, so the regression is caught
    --       at the UI layer where it is introduced.
    -- =========================================================
    describe("Orphan legacy decision prompts (S24 Stage 8)", function()
        local function find_last_call(id, attr)
            local found = nil
            for _, c in ipairs(ui_calls) do
                if c.id == id and c.attr == attr then
                    found = c
                end
            end
            return found
        end

        ---Click a real HUD button against a freshly-installed decision and
        ---report BOTH what resolved and whether anything resolved at all.
        ---`called` is the dead-button detector: a bare-boolean regression
        ---resolves nothing, and `nil` on its own is indistinguishable from a
        ---legitimate nil answer without it.
        ---@return any resolved, boolean called
        local function click_resolve(click, d)
            local resolved, called = nil, false
            d.callback = function(c)
                resolved = c
                called = true
            end
            State.pending_decision = d
            click()
            return resolved, called
        end

        describe("Andravon's Protection", function()
            local function make_decision()
                return {
                    type = "andravons_protection",
                    player_key = "player1",
                    context = {
                        target_id = "ap_ally",
                        damage = 5,
                        prevent = 3,
                        hand = { "Card1", "Card2" },
                    },
                }
            end

            before_each(function()
                State.units["ap_ally"] = { card_name = "Footman", owner = "player1", health = 6 }
            end)

            it("renders the HUD prompt, the defended ally, and the hand as a card-pick panel", function()
                UI_Decision._show_andravons_protection(make_decision())

                local prompt = find_call("enginePrompt", "active")
                assert.is_not_nil(prompt)
                assert.are.equal("true", prompt.val)
                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find("ANDRAVON'S PROTECTION", 1, true))
                -- The amount it WILL prevent and the amount incoming: the
                -- engine offers no sub-pick, so "up to 3" would promise a
                -- choice that never arrives.
                assert.truthy(text.val:find("prevent 3 of 5 dmg", 1, true))
                -- The ally is named. This fires on EVERY damage instance,
                -- including consecutive ticks of one AoE across several of
                -- your units -- "prevent 3 of 5" is unanswerable without it.
                assert.truthy(text.val:find("Footman", 1, true))

                assert.are.equal("Decline", find_call("enginePromptBtn1", "text").val)
                -- Decline is the ONLY HUD button; the discard comes from a
                -- slot click. Same convention as Call the Fallen.
                assert.are.equal("false", find_call("enginePromptBtn2", "active").val)

                assert.are.equal("true", find_last_call("engineSwiftReaction", "active").val)
                assert.are.equal("Card1", find_last_call("engineSwiftReactionBtn1", "text").val)
                assert.are.equal("Card2", find_last_call("engineSwiftReactionBtn2", "text").val)
            end)

            it("falls back to the live hand when the context carries no alias", function()
                State.players.player1.hand = { "LiveCard" }
                local d = make_decision()
                d.context.hand = nil
                UI_Decision._show_andravons_protection(d)
                assert.are.equal("LiveCard", find_last_call("engineSwiftReactionBtn1", "text").val)
            end)

            it("says so instead of showing a phantom list when the hand is empty", function()
                -- _show_card_pick_panel returns false and hides the panel. If
                -- the HUD text still says "discard a card", the player is
                -- reading a prompt about a list that isn't on screen and has
                -- to guess that Decline is the only live control.
                local d = make_decision()
                d.context.hand = {}
                UI_Decision._show_andravons_protection(d)
                assert.are.equal("false", find_last_call("engineSwiftReaction", "active").val)
                local text = find_last_call("enginePromptText", "text")
                assert.truthy(text.val:find("no card left to discard", 1, true))
                assert.are.equal("Decline", find_last_call("enginePromptBtn1", "text").val)
            end)

            it("UI_Decision.show dispatches it instead of refusing it", function()
                local ok = UI_Decision.show(make_decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                local btn1 = find_call("enginePromptBtn1", "text")
                assert.is_not_nil(btn1, "no andravons_protection branch -- nothing is painted")
                assert.are.equal("Decline", btn1.val)
            end)

            it("a card-pick slot click resolves with { card_name = ... }", function()
                local resolved = nil
                State.pending_decision = make_decision()
                State.pending_decision.callback = function(c)
                    resolved = c
                end
                UI_Decision._show_andravons_protection(State.pending_decision)
                onSwiftReactionBtn2Click()
                assert.are.same({ card_name = "Card2" }, resolved)
            end)

            it("ENVELOPE: Decline must not discard a card", function()
                local resolved, called = click_resolve(onDecisionBtn1, make_decision())
                assert.is_true(called, "Decline resolved nothing -- the button is dead")
                -- The engine predicate, byte for byte (legacies.lua): a
                -- discard happens only for a table carrying card_name.
                local engine_saw = type(resolved) == "table" and resolved.card_name ~= nil
                assert.is_false(engine_saw, "Decline must never discard a card")
            end)
        end)

        describe("Caldera's Fist", function()
            local function make_decision()
                return {
                    type = "calderas_fist",
                    player_key = "player1",
                    context = {
                        unit_id = "cf_u",
                        item_name = "Runed Blade",
                        is_attack = true,
                        damage = 5,
                        options = {
                            { label = "Runed Blade (+2 dmg)", name = "cf1" },
                            { label = "Runed Blade (-2 dmg)", name = "cf2" },
                        },
                    },
                }
            end

            it("renders the HUD prompt and the engine's flattened option list VERBATIM", function()
                UI_Decision._show_calderas_fist(make_decision())

                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find("CALDERA'S FIST", 1, true))
                assert.truthy(text.val:find("5-dmg hit", 1, true))
                assert.are.equal("Decline", find_call("enginePromptBtn1", "text").val)
                assert.are.equal("false", find_call("enginePromptBtn2", "active").val)

                -- The engine flattened (item x sign) into ctx.options with an
                -- opaque key in `name` and looks the answer up in a
                -- closure-local map keyed by exactly those strings. The
                -- LABELS must be shown as given and the VALUES resolved as
                -- given -- rebuilding the list here would have to reproduce
                -- that mapping, and a mismatch resolves as a decline.
                assert.are.equal("Runed Blade (+2 dmg)", find_last_call("engineSwiftReactionBtn1", "text").val)
                assert.are.equal("Runed Blade (-2 dmg)", find_last_call("engineSwiftReactionBtn2", "text").val)
            end)

            it("resolves the OPAQUE OPTION KEY, never the decorated label", function()
                local resolved = nil
                State.pending_decision = make_decision()
                State.pending_decision.callback = function(c)
                    resolved = c
                end
                UI_Decision._show_calderas_fist(State.pending_decision)
                onSwiftReactionBtn2Click()
                assert.are.same({ card_name = "cf2" }, resolved)
            end)

            it("UI_Decision.show dispatches it instead of refusing it", function()
                local ok = UI_Decision.show(make_decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                assert.are.equal("Decline", find_call("enginePromptBtn1", "text").val)
            end)

            it("ENVELOPE: Decline must not destroy an item", function()
                local resolved, called = click_resolve(onDecisionBtn1, make_decision())
                assert.is_true(called, "Decline resolved nothing -- the button is dead")
                -- Engine predicate: `choice and choice.card_name and by_key[choice.card_name]`.
                local engine_saw = type(resolved) == "table" and resolved.card_name ~= nil
                assert.is_false(engine_saw, "Decline must never destroy an item")
            end)
        end)

        describe("Divine Retribution", function()
            local function make_decision()
                return {
                    type = "divine_retribution",
                    player_key = "player1",
                    context = {
                        retaliator_id = "dr_ally",
                        target_id = "dr_enemy",
                        retaliator_card = "Shield Bearer",
                        target_card = "Raider",
                    },
                }
            end

            it("renders <retaliator> may strike <target> with Yes/No", function()
                UI_Decision._show_divine_retribution(make_decision())
                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find("DIVINE RETRIBUTION", 1, true))
                -- Direction matters and is easy to invert: context.target_id
                -- is the ENEMY ATTACKER being struck, retaliator_id is the
                -- defended ally doing the striking.
                assert.truthy(text.val:find("Shield Bearer may strike Raider", 1, true))
                assert.are.equal("Yes", find_call("enginePromptBtn1", "text").val)
                assert.are.equal("No", find_call("enginePromptBtn2", "text").val)
            end)

            it("degrades to unit lookups and then to ids instead of throwing", function()
                State.units["dr_ally"] = { card_name = "Shield Bearer", owner = "player1", health = 6 }
                local d = make_decision()
                d.context.retaliator_card = nil
                d.context.target_card = nil
                UI_Decision._show_divine_retribution(d)
                local text = find_call("enginePromptText", "text")
                assert.truthy(text.val:find("Shield Bearer may strike dr_enemy", 1, true))
            end)

            it("UI_Decision.show dispatches it instead of refusing it", function()
                local ok = UI_Decision.show(make_decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                assert.are.equal("Yes", find_call("enginePromptBtn1", "text").val)
            end)

            it("onDecisionBtn1 (Yes) resolves { attack = true }", function()
                local resolved, called = click_resolve(onDecisionBtn1, make_decision())
                assert.is_true(called)
                assert.is_table(resolved)
                assert.is_true(resolved.attack)
            end)

            it("ENVELOPE: No must not swing", function()
                local resolved, called = click_resolve(onDecisionBtn2, make_decision())
                -- With a bare `false` in slot 2 nothing resolves at all and
                -- the only exit from the prompt is to attack -- the S21
                -- Overwatch defect exactly.
                assert.is_true(called, "No resolved nothing -- the button is dead")
                assert.is_false(resolved.attack)
                -- Engine predicate: `if not choice or not choice.attack then finish`.
                local engine_saw = type(resolved) == "table" and resolved.attack == true
                assert.is_false(engine_saw, "No must never swing")
            end)

            it("the two buttons resolve to opposite answers", function()
                local answers = {}
                for _, click in ipairs({ onDecisionBtn1, onDecisionBtn2 }) do
                    local d = make_decision()
                    d.callback = function(c)
                        table.insert(answers, type(c) == "table" and c.attack == true)
                    end
                    State.pending_decision = d
                    click()
                end
                assert.are.same({ true, false }, answers)
            end)
        end)

        describe("Dreadful Command", function()
            local function make_decision()
                return {
                    type = "dreadful_command",
                    player_key = "player1",
                    context = {
                        eligible = { "dc_a", "dc_b" },
                        entries = {
                            { label = "Stitched Corpse", name = "dc_a" },
                            { label = "Fleshripper", name = "dc_b" },
                        },
                    },
                }
            end

            it("renders the HUD prompt and an ally picker labelled by card name", function()
                UI_Decision._show_dreadful_command(make_decision())
                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find("DREADFUL COMMAND", 1, true))
                assert.truthy(text.val:find("2 eligible", 1, true))
                assert.are.equal("Decline", find_call("enginePromptBtn1", "text").val)
                assert.are.equal("false", find_call("enginePromptBtn2", "active").val)
                assert.are.equal("Stitched Corpse", find_last_call("engineSwiftReactionBtn1", "text").val)
                assert.are.equal("Fleshripper", find_last_call("engineSwiftReactionBtn2", "text").val)
            end)

            it("resolves the UNIT ID, not the displayed card name", function()
                -- The panel resolves entry.name; unit ids ride there so the
                -- ally pick needs no unit-target buttons and no
                -- onUnitTargetClick branch.
                local resolved = nil
                State.pending_decision = make_decision()
                State.pending_decision.callback = function(c)
                    resolved = c
                end
                UI_Decision._show_dreadful_command(State.pending_decision)
                onSwiftReactionBtn2Click()
                assert.are.same({ card_name = "dc_b" }, resolved)
            end)

            it("UI_Decision.show dispatches it instead of refusing it", function()
                local ok = UI_Decision.show(make_decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                assert.are.equal("Decline", find_call("enginePromptBtn1", "text").val)
            end)

            it("ENVELOPE: Decline must not command an ally", function()
                local resolved, called = click_resolve(onDecisionBtn1, make_decision())
                assert.is_true(called, "Decline resolved nothing -- the button is dead")
                -- Engine predicate: `choice and (choice.ally_id or choice.card_name)`.
                local engine_saw = type(resolved) == "table" and (resolved.ally_id or resolved.card_name) ~= nil
                assert.is_false(engine_saw, "Decline must never grant an ally an action")
            end)
        end)

        describe("Warding Insight", function()
            local function make_decision()
                return {
                    type = "warding_insight",
                    player_key = "player1",
                    context = { card = "Ember Lance" },
                }
            end

            it("renders the peeked card with Bottom / Keep on top", function()
                UI_Decision._show_warding_insight(make_decision())
                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find("WARDING INSIGHT", 1, true))
                assert.truthy(text.val:find("Ember Lance", 1, true))
                assert.are.equal("Bottom", find_call("enginePromptBtn1", "text").val)
                assert.are.equal("Keep on top", find_call("enginePromptBtn2", "text").val)
            end)

            it("UI_Decision.show dispatches it instead of refusing it", function()
                local ok = UI_Decision.show(make_decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                assert.are.equal("Bottom", find_call("enginePromptBtn1", "text").val)
            end)

            it("onDecisionBtn1 (Bottom) resolves { place = 'bottom' }", function()
                local resolved, called = click_resolve(onDecisionBtn1, make_decision())
                assert.is_true(called)
                assert.are.equal("bottom", resolved.place)
            end)

            it("ENVELOPE: Keep on top must not rotate the deck", function()
                local resolved, called = click_resolve(onDecisionBtn2, make_decision())
                assert.is_true(called, "Keep on top resolved nothing -- the button is dead")
                assert.are.equal("top", resolved.place)
                -- Engine predicate: `choice and choice.place == "bottom"`.
                local engine_saw = type(resolved) == "table" and resolved.place == "bottom"
                assert.is_false(engine_saw, "Keep on top must never bottom the card")
            end)
        end)

        describe("Molech's Augury", function()
            -- NAMED BLOCKER: this prompt is UNREACHABLE in a real game. The
            -- legacy listens on on_spell_played_from_discard, whose only
            -- Events.fire lives inside Legacies.play_runefold_spell -- a
            -- function with ZERO callers anywhere in lua/. Runefold
            -- Acquisition is not wired to a seat. These tests therefore prove
            -- the render path is CORRECT, not that the legacy can fire; the
            -- reachability pin itself lives in spec/effects/legacies_spec.lua.
            local function make_decision()
                return {
                    type = "molechs_augury",
                    player_key = "player1",
                    context = { card = "Bone Shard" },
                }
            end

            it("renders the revealed card with Discard / Keep on top", function()
                UI_Decision._show_molechs_augury(make_decision())
                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find("MOLECH'S AUGURY", 1, true))
                assert.truthy(text.val:find("Bone Shard", 1, true))
                assert.are.equal("Discard", find_call("enginePromptBtn1", "text").val)
                assert.are.equal("Keep on top", find_call("enginePromptBtn2", "text").val)
            end)

            it("UI_Decision.show dispatches it instead of refusing it", function()
                local ok = UI_Decision.show(make_decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                assert.are.equal("Discard", find_call("enginePromptBtn1", "text").val)
            end)

            it("onDecisionBtn1 (Discard) resolves { place = 'discard' }", function()
                local resolved, called = click_resolve(onDecisionBtn1, make_decision())
                assert.is_true(called)
                assert.are.equal("discard", resolved.place)
            end)

            it("ENVELOPE: Keep on top must not discard the card", function()
                local resolved, called = click_resolve(onDecisionBtn2, make_decision())
                assert.is_true(called, "Keep on top resolved nothing -- the button is dead")
                assert.are.equal("top", resolved.place)
                -- Engine predicate: `choice and choice.place == "discard"`.
                local engine_saw = type(resolved) == "table" and resolved.place == "discard"
                assert.is_false(engine_saw, "Keep on top must never discard the revealed card")
            end)
        end)

        describe("Chaotic Impulse", function()
            local function make_decision()
                return {
                    type = "chaotic_impulse",
                    player_key = "player1",
                    context = { card = "Ember Lance" },
                }
            end

            -- S131: the decline no longer discards (owner ruling 2026-11-15, S126:
            -- an unplayed revealed spell stays on top) and the cast is paid (FAQ p20
            -- EFFIGY OF CHAOS "do I still need to spend echo to play it? A: Yes.").
            it("renders the revealed spell with Play / Keep on top", function()
                UI_Decision._show_chaotic_impulse(make_decision())
                local text = find_call("enginePromptText", "text")
                assert.is_not_nil(text)
                assert.truthy(text.val:find("CHAOTIC IMPULSE", 1, true))
                assert.truthy(text.val:find("Ember Lance", 1, true))
                assert.are.equal("Play", find_call("enginePromptBtn1", "text").val)
                assert.are.equal("Keep on top", find_call("enginePromptBtn2", "text").val)
            end)

            it("UI_Decision.show dispatches it instead of refusing it", function()
                local ok = UI_Decision.show(make_decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                assert.are.equal("Play", find_call("enginePromptBtn1", "text").val)
            end)

            it("Play carries NO targets -- the engine opens the existing target picker", function()
                -- A HUD button can never fill choice.targets, so a wiring that
                -- tried to would cast every targeted spell at nothing. The
                -- envelope must stay a bare intent.
                local resolved, called = click_resolve(onDecisionBtn1, make_decision())
                assert.is_true(called)
                assert.is_true(resolved.play)
                assert.is_nil(resolved.targets)
            end)

            it("ENVELOPE: Discard must not play the spell", function()
                local resolved, called = click_resolve(onDecisionBtn2, make_decision())
                assert.is_true(called, "Discard resolved nothing -- the button is dead")
                assert.is_false(resolved.play)
                -- Engine predicate: `if not (choice and choice.play) then discard`.
                local engine_saw = type(resolved) == "table" and resolved.play == true
                assert.is_false(engine_saw, "Discard must never free-cast the revealed spell")
            end)
        end)

        describe("Soul Tethering (3 chained steps)", function()
            local function step1()
                return {
                    type = "soul_tethering",
                    player_key = "player1",
                    context = {
                        discardable = { "Stitched Corpse", "Fleshripper" },
                        allies = { "st_a" },
                        entries = {
                            { label = "Stitched Corpse", name = "Stitched Corpse" },
                            { label = "Fleshripper", name = "Fleshripper" },
                        },
                    },
                }
            end

            local function step2()
                return {
                    type = "soul_tethering_ally",
                    player_key = "player1",
                    context = {
                        card_name = "Stitched Corpse",
                        allies = { "st_a", "st_b" },
                        entries = {
                            { label = "Bone Golem", name = "st_a" },
                            { label = "Grave Warden", name = "st_b" },
                        },
                    },
                }
            end

            local function step3()
                return {
                    type = "soul_tethering_skill",
                    player_key = "player1",
                    context = {
                        card_name = "Stitched Corpse",
                        ally_id = "st_a",
                        skills = { "Cleave", "Persist" },
                        entries = {
                            { label = "Cleave", name = "Cleave" },
                            { label = "Persist", name = "Persist" },
                        },
                    },
                }
            end

            before_each(function()
                State.units["st_a"] = { card_name = "Bone Golem", owner = "player1", health = 8 }
                State.units["st_b"] = { card_name = "Grave Warden", owner = "player1", health = 8 }
            end)

            it("step 1 renders the discardable Fallen cards", function()
                UI_Decision._show_soul_tethering(step1())
                local text = find_call("enginePromptText", "text")
                assert.truthy(text.val:find("SOUL TETHERING", 1, true))
                assert.truthy(text.val:find("discard a basic Fallen unit card", 1, true))
                assert.are.equal("Decline", find_call("enginePromptBtn1", "text").val)
                assert.are.equal("false", find_call("enginePromptBtn2", "active").val)
                assert.are.equal("Stitched Corpse", find_last_call("engineSwiftReactionBtn1", "text").val)
            end)

            it("step 2 renders the allies and names the discarded card", function()
                UI_Decision._show_soul_tethering_ally(step2())
                local text = find_call("enginePromptText", "text")
                assert.truthy(text.val:find("SOUL TETHERING", 1, true))
                assert.truthy(text.val:find("Stitched Corpse", 1, true))
                assert.are.equal("Bone Golem", find_last_call("engineSwiftReactionBtn1", "text").val)
                assert.are.equal("Grave Warden", find_last_call("engineSwiftReactionBtn2", "text").val)
            end)

            it("step 2 resolves the UNIT ID, not the displayed card name", function()
                local resolved = nil
                State.pending_decision = step2()
                State.pending_decision.callback = function(c)
                    resolved = c
                end
                UI_Decision._show_soul_tethering_ally(State.pending_decision)
                onSwiftReactionBtn2Click()
                assert.are.same({ card_name = "st_b" }, resolved)
            end)

            it("step 3 renders the abilities and names both card and recipient", function()
                UI_Decision._show_soul_tethering_skill(step3())
                local text = find_call("enginePromptText", "text")
                assert.truthy(text.val:find("SOUL TETHERING", 1, true))
                assert.truthy(text.val:find("Stitched Corpse", 1, true))
                assert.truthy(text.val:find("Bone Golem", 1, true))
                assert.are.equal("Cleave", find_last_call("engineSwiftReactionBtn1", "text").val)
                assert.are.equal("Persist", find_last_call("engineSwiftReactionBtn2", "text").val)
            end)

            it("UI_Decision.show dispatches all three steps instead of refusing them", function()
                for _, d in ipairs({ step1(), step2(), step3() }) do
                    ui_calls = {}
                    local ok = UI_Decision.show(d)
                    assert.is_true(ok, d.type .. ": show() fell through to the 'no UI handler' arm")
                    assert.are.equal("Decline", find_call("enginePromptBtn1", "text").val)
                end
            end)

            it("ENVELOPE: Decline at ANY step must not commit that step", function()
                -- One dead or mis-enveloped step is enough to strand the
                -- chain: every exit is supposed to route through the engine's
                -- single `resume`, and a step that resolves nothing never
                -- reaches it.
                for _, d in ipairs({ step1(), step2(), step3() }) do
                    local resolved, called = click_resolve(onDecisionBtn1, d)
                    assert.is_true(called, d.type .. ": Decline resolved nothing -- the button is dead")
                    -- Engine predicates: step 1 `choice and choice.card_name`,
                    -- steps 2/3 `choice and (choice.ally_id or choice.card_name)`
                    -- / `(choice.skill_name or choice.card_name)`.
                    local engine_saw = type(resolved) == "table"
                        and (resolved.card_name or resolved.ally_id or resolved.skill_name) ~= nil
                    assert.is_false(engine_saw, d.type .. ": Decline must never commit the step")
                end
            end)
        end)

        -- =========================================================
        -- The sweep. One list, checked two ways: every type the engine can
        -- raise must render, and a type that genuinely has no handler must
        -- still be refused -- otherwise the first assertion is vacuous (a
        -- show() that returned true unconditionally would pass it).
        -- =========================================================
        describe("no legacy decision type is left unrenderable", function()
            local RAISED_BY_LEGACIES = {
                { type = "andravons_protection", context = { damage = 5, prevent = 3, hand = { "C" } } },
                {
                    type = "calderas_fist",
                    context = { damage = 5, options = { { label = "Blade (+2 dmg)", name = "cf1" } } },
                },
                {
                    type = "divine_retribution",
                    context = { retaliator_card = "Ally", target_card = "Enemy" },
                },
                {
                    type = "dreadful_command",
                    context = { eligible = { "u1" }, entries = { { label = "Corpse", name = "u1" } } },
                },
                { type = "warding_insight", context = { card = "Ember Lance" } },
                { type = "molechs_augury", context = { card = "Bone Shard" } },
                { type = "chaotic_impulse", context = { card = "Ember Lance" } },
                {
                    type = "soul_tethering",
                    context = { entries = { { label = "Corpse", name = "Corpse" } } },
                },
                {
                    type = "soul_tethering_ally",
                    context = { card_name = "Corpse", entries = { { label = "Ally", name = "u1" } } },
                },
                {
                    type = "soul_tethering_skill",
                    context = {
                        card_name = "Corpse",
                        ally_id = "u1",
                        entries = { { label = "Cleave", name = "Cleave" } },
                    },
                },
            }

            it("every type renders, and every render leaves a live HUD button", function()
                for _, spec in ipairs(RAISED_BY_LEGACIES) do
                    ui_calls = {}
                    local ok = UI_Decision.show({
                        type = spec.type,
                        player_key = "player1",
                        context = spec.context,
                    })
                    assert.is_true(ok, spec.type .. ": show() fell through to the 'no UI handler' arm")
                    local btn1 = find_call("enginePromptBtn1", "active")
                    assert.is_not_nil(btn1, spec.type .. ": nothing was painted")
                    assert.are.equal("true", btn1.val, spec.type .. ": no live HUD button -- unanswerable")
                    -- A rendered prompt with no DECISION_BTN_CHOICES entry is
                    -- a painted button that resolves nothing.
                    local resolved, called = nil, false
                    State.pending_decision = {
                        type = spec.type,
                        player_key = "player1",
                        context = spec.context,
                        callback = function(c)
                            resolved = c
                            called = true
                        end,
                    }
                    onDecisionBtn1()
                    assert.is_true(called, spec.type .. ": btn1 has no DECISION_BTN_CHOICES entry -- dead button")
                    assert.is_not_nil(resolved, spec.type .. ": btn1 resolved nil")
                end
            end)

            it("entrap_the_mind is deliberately NOT a decision type any more", function()
                -- The engine sweep deleted the bespoke type and routed the
                -- effect onto Phases._run_granted_ap_action, so it renders on
                -- the EXISTING action_granted_ap_choose UI. A branch here
                -- would be dead code -- and its presence would mean somebody
                -- re-added the hand-rolled 1-attack-or-1-teleport flow that
                -- ignored the 2 AP budget, skills, and validate_move.
                assert.is_nil(UI_Decision._show_entrap_the_mind)
                assert.is_false(UI_Decision.show({ type = "entrap_the_mind", player_key = "player1", context = {} }))
                -- ...and the UI it now uses does render.
                assert.is_true(UI_Decision.show({
                    type = "action_granted_ap_choose",
                    player_key = "player1",
                    context = { unit_id = "u1", card_name = "Thrall", ap_left = 2 },
                }))
            end)

            it("an unknown type is still refused (so the sweep above is not vacuous)", function()
                assert.is_false(UI_Decision.show({ type = "no_such_decision_type", player_key = "player1" }))
            end)
        end)
    end)

    -- =========================================================
    -- jinx_discard (S24 Stage 9). Jinx's text names no chooser, so the
    -- OPPONENT picks which card to discard, from their own hand -- the engine
    -- used to take hand[#hand] with no prompt at all. The discard is
    -- MANDATORY ("each opponent discards a card", no "may"), which is why
    -- there is no Decline: btn1 is the last-card fallback, not an escape.
    -- =========================================================
    describe("jinx_discard prompt", function()
        local function make_decision(hand)
            return {
                type = "jinx_discard",
                player_key = "player2",
                context = {
                    source_label = "Tragedy of Greed",
                    hand = hand or { "Card A", "Card B", "Card C" },
                },
            }
        end

        it("renders the HUD prompt and the discarder's hand on the SHARED card-pick panel", function()
            UI_Decision._show_jinx_discard(make_decision())

            local prompt = find_call("enginePrompt", "active")
            assert.is_not_nil(prompt)
            assert.are.equal("true", prompt.val)
            local text = find_call("enginePromptText", "text")
            assert.truthy(text.val:find("JINX", 1, true))
            assert.truthy(text.val:find("Tragedy of Greed", 1, true), "the defeated bearer is named")
            assert.truthy(text.val:find("MUST", 1, true), "the prompt says the discard is mandatory")

            -- No Decline. btn1 is the fallback; btn2 does not exist.
            assert.are.equal("Discard last card", find_call("enginePromptBtn1", "text").val)
            assert.are.equal("false", find_call("enginePromptBtn2", "active").val)

            -- The shared swift-reaction/card-pick panel, not a new picker.
            assert.are.equal("true", find_last_call_shared("engineSwiftReaction", "active").val)
            assert.are.equal("DISCARD A CARD", find_last_call_shared("engineSwiftReactionTitle", "text").val)
            assert.are.equal("Card A", find_last_call_shared("engineSwiftReactionBtn1", "text").val)
            assert.are.equal("Card B", find_last_call_shared("engineSwiftReactionBtn2", "text").val)
            assert.are.equal("Card C", find_last_call_shared("engineSwiftReactionBtn3", "text").val)
        end)

        it("UI_Decision.show dispatches it instead of refusing it", function()
            local ok = UI_Decision.show(make_decision())
            assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
            assert.are.equal("Discard last card", find_call("enginePromptBtn1", "text").val)
        end)

        it("a slot click resolves the card in THAT slot, not the last one in hand", function()
            local resolved = nil
            State.pending_decision = make_decision()
            State.pending_decision.callback = function(c)
                resolved = c
            end
            UI_Decision._show_jinx_discard(State.pending_decision)
            -- Slot 2 = "Card B"; "Card C" is last. A spec that clicked the
            -- last slot could not tell the fix from the bug it replaces.
            onSwiftReactionBtn2Click()
            assert.are.same({ card_name = "Card B" }, resolved)
        end)

        it("ENVELOPE: btn1 is live and resolves a table the engine reads as 'no pick'", function()
            local resolved, called = nil, false
            State.pending_decision = make_decision()
            State.pending_decision.callback = function(c)
                resolved = c
                called = true
            end
            UI_Decision._show_jinx_discard(State.pending_decision)
            onDecisionBtn1()
            assert.is_true(called, "btn1 resolved nothing -- the button is dead")
            -- The engine predicate, byte for byte (effects/templates.lua):
            -- `type(choice) == "table" and choice.card_name or nil`, and a nil
            -- card_name is the mandatory last-card fallback.
            assert.are.equal("table", type(resolved))
            assert.is_nil(resolved.card_name, "btn1 must not name a card -- it IS the fallback")
        end)

        it("falls back to the live hand when the context carries no alias", function()
            State.players.player2.hand = { "LiveCard" }
            local d = make_decision()
            d.context.hand = nil
            UI_Decision._show_jinx_discard(d)
            assert.are.equal("LiveCard", find_last_call_shared("engineSwiftReactionBtn1", "text").val)
        end)

        it("says so instead of showing a phantom list when the hand is empty", function()
            UI_Decision._show_jinx_discard(make_decision({}))
            assert.are.equal("false", find_last_call_shared("engineSwiftReaction", "active").val)
            local text = find_last_call_shared("enginePromptText", "text")
            assert.truthy(text.val:find("no card to discard", 1, true))
            -- Still ANSWERABLE. An unanswerable prompt holds process_defeat's
            -- continuation drain open forever, which is the freeze this whole
            -- decision type is shaped to avoid.
            assert.are.equal("true", find_last_call_shared("enginePromptBtn1", "active").val)
            assert.are.equal("OK", find_last_call_shared("enginePromptBtn1", "text").val)
        end)

        it("is owned by the DISCARDING player, so the panel is restricted to their seat", function()
            local original_Player = _G.Player
            local player_mock = {
                Red = { color = "Red", seated = true },
                Blue = { color = "Blue", seated = true },
            }
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return player_mock[color]
                end,
            })
            State.hot_seat = false
            UI_Decision.show(make_decision())
            _G.Player = original_Player

            -- player2 is Blue. The panel lists that player's own hand, and the
            -- whole point of the ruling is that the BEARER's owner neither
            -- sees it nor picks from it.
            assert.are.equal("Blue", find_last_call_shared("enginePrompt", "visibility").val)
            assert.are.equal("Blue", find_last_call_shared("engineSwiftReaction", "visibility").val)
        end)
    end)
end)

-- =========================================================
-- S25 Stage C: the seat-identity cue.
--
-- THE FAILURE THIS EXISTS FOR, in full, because the shape of the fix follows
-- from it. One melee exchange raised TWO andravons_protection prompts -- both
-- players held the legacy and damage flowed both ways. The two prompts were
-- textually identical, the hot-seat hand-off between them was invisible, and
-- the user answered them differently in the belief that they had answered one
-- prompt twice by mistake. That produced a detailed, convincing bug report
-- against code that was behaving correctly, and nearly cost a whole debugging
-- session.
--
-- So there are two halves and they fix different things:
--   * the BADGE says whose question is on screen (a separate element, not a
--     text prefix). It was built beside twelve builders that each baked a
--     player number into their own sentence, plus a placement banner writing
--     "Player 1 (Red)" in full, so the panel double-named every seat. C#7
--     (2026-08-14) stripped all of them: the badge is now the ONLY thing that
--     names the seat on an owned prompt, which is asserted by the "owned
--     prompts name the seat once" sweep further down;
--   * the TOAST is the actual fix: it fires on the HAND-OFF, so a player
--     staring at the table rather than the HUD still learns the question
--     moved to the other seat.
--
-- The toast has to be its own signal because the only existing hand-off cue
-- is the chat line inside Bridge.switch_seat_for_player -- and that function
-- returns early when the target seat is already occupied, i.e. it prints
-- NOTHING in exactly the two-seated-humans case.
-- =========================================================

describe("prompt seat-identity cue (S25 Stage C)", function()
    local ui_calls
    local toasts

    before_each(function()
        State.init()
        Events.reset()
        ui_calls = {}
        toasts = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        _G.UI.setXml = function() end
        _G.UI.getXml = function()
            return ""
        end
        _G.broadcastToAll = function(msg, color)
            table.insert(toasts, { msg = msg, color = color })
        end
        _G.Bridge = nil
        -- The cue's two trackers are file-local upvalues in lua/ui.lua, which
        -- _tts_mock.snapshot() cannot reach (see its own "WHAT IT DOES NOT
        -- COVER"). Re-arm them per test, or the first test in the file to
        -- paint a badge silences every later toast assertion.
        UI_Decision.reset_seat_cue()
    end)

    after_each(function()
        UI_Decision.reset_seat_cue()
    end)

    local function find_last(id, attr)
        local found = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c
            end
        end
        return found
    end

    local function mulligan_for(pk)
        return { type = "mulligan", player_key = pk, context = { mulligan_count = 0, hand = {} } }
    end

    describe("the badge element", function()
        it("ships in the HUD XML, so the attribute writes have something to land on", function()
            local xml_set = nil
            _G.UI.setXml = function(xml)
                xml_set = xml
            end
            UI_Engine.init()
            assert.is_not_nil(xml_set)
            assert.truthy(
                xml_set:find("enginePromptOwner", 1, true),
                "UI.setAttribute on an id that is not in the XML is a silent no-op -- the badge would never appear"
            )
        end)

        it("names the owner's seat when a prompt has one", function()
            State.players.player2.color = "Blue"
            UI_Decision.show(mulligan_for("player2"))
            local badge = find_last("enginePromptOwner", "text")
            assert.is_not_nil(badge, "no badge was painted for an owned prompt")
            assert.truthy(badge.val:find("2", 1, true), "the badge does not identify the player: " .. badge.val)
            assert.truthy(badge.val:find("Blue", 1, true), "the badge does not name the seat: " .. badge.val)
            assert.are.equal("true", find_last("enginePromptOwner", "active").val)
        end)

        it("distinguishes the two seats -- the whole point", function()
            UI_Decision.show(mulligan_for("player1"))
            local p1 = find_last("enginePromptOwner", "text").val
            ui_calls = {}
            UI_Decision.show(mulligan_for("player2"))
            local p2 = find_last("enginePromptOwner", "text").val
            assert.are_not.equal(p1, p2, "both seats got the same badge -- it cannot tell the two prompts apart")
        end)

        it("is CLEARED, not latched, when the next prompt has no single owner", function()
            -- Same rule as the visibility attribute: a badge naming the wrong
            -- seat is the identical bug class to a visibility restriction
            -- naming a seat nobody occupies -- worse here, because it is
            -- affirmatively misleading rather than merely invisible.
            UI_Decision.show(mulligan_for("player1"))
            ui_calls = {}
            UI_Decision.show({ type = "die_roll", player_key = "player2", context = { reason = "attack" } })
            assert.are.equal("false", find_last("enginePromptOwner", "active").val)
            assert.are.equal("", find_last("enginePromptOwner", "text").val)
        end)

        it("is cleared by UI_Decision.hide()", function()
            UI_Decision.show(mulligan_for("player1"))
            ui_calls = {}
            UI_Decision.hide()
            assert.are.equal("false", find_last("enginePromptOwner", "active").val)
            assert.are.equal("", find_last("enginePromptOwner", "text").val)
        end)

        it("covers the confirm dialogs, which bypass UI_Decision.show entirely", function()
            -- One of the seven _show_hud_prompt call sites that never reach
            -- show()'s dispatch. Putting the badge in _show_hud_prompt rather
            -- than in show() is what makes them free.
            State.players.player1.color = "Red"
            UI_Decision.show_bid_confirm("player1", "Some Card", nil)
            assert.are.equal("true", find_last("enginePromptOwner", "active").val)
            assert.truthy(find_last("enginePromptOwner", "text").val:find("Red", 1, true))
        end)

        it("covers the placement stage banner, which repaints per turn", function()
            State.placement = { stage = "husks", turn = 2 }
            State.players.player2.color = "Blue"
            UI_Decision._show_placement_stage_banner()
            assert.are.equal("true", find_last("enginePromptOwner", "active").val)
            assert.truthy(find_last("enginePromptOwner", "text").val:find("Blue", 1, true))
        end)

        it("degrades to the player number when the seat colour is unconfigured", function()
            State.players.player2.color = nil
            UI_Decision.show(mulligan_for("player2"))
            local badge = find_last("enginePromptOwner", "text")
            assert.are.equal("true", find_last("enginePromptOwner", "active").val)
            assert.truthy(badge.val:find("2", 1, true), "the badge lost the player identity too: " .. badge.val)
        end)
    end)

    describe("the hand-off toast", function()
        it("fires ONCE for a hand-off", function()
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts, "no hand-off announcement at all")
        end)

        it("two prompts for the SAME owner produce exactly ONE toast", function()
            -- The spam guard. Every activation repaints its prompt several
            -- times (confirm dialogs, re-shows after a cancel, decision-queue
            -- drains); a toast per repaint would make the signal worthless
            -- within one turn, which is worse than not having it.
            UI_Decision.show(mulligan_for("player1"))
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts, "the toast fires on every repaint, not on the hand-off")
        end)

        it("two prompts for DIFFERENT owners produce TWO toasts", function()
            UI_Decision.show(mulligan_for("player1"))
            UI_Decision.show(mulligan_for("player2"))
            assert.are.equal(2, #toasts, "the second seat's prompt went up with no hand-off announcement")
        end)

        it("names the incoming seat", function()
            State.players.player2.color = "Blue"
            UI_Decision.show(mulligan_for("player2"))
            assert.truthy(
                toasts[1].msg:find("Blue", 1, true),
                "the toast does not say whose turn it is: " .. toasts[1].msg
            )
        end)

        it("the reported bug: two identical prompts, one per player, are told apart", function()
            -- andravons_protection, both players holding the legacy in one
            -- melee exchange. The prompt TEXT is identical; only the owner
            -- differs, and before this the difference was invisible.
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
            State.players.player1.hand = { "Card A" }
            State.players.player2.hand = { "Card B" }
            local function prompt(pk)
                return {
                    type = "andravons_protection",
                    player_key = pk,
                    context = { damage = 5, prevent = 3, target_id = "u1" },
                }
            end
            UI_Decision.show(prompt("player1"))
            local first_badge = find_last("enginePromptOwner", "text").val
            ui_calls = {}
            UI_Decision.show(prompt("player2"))
            local second_badge = find_last("enginePromptOwner", "text").val
            assert.are_not.equal(first_badge, second_badge)
            assert.are.equal(2, #toasts, "the seat changed mid-exchange with nothing announced")
        end)

        it("an owner-less prompt in between does NOT re-arm the toast", function()
            -- P1 -> a globally-visible die roll -> P1 is not a hand-off: the
            -- question never left that seat. Re-arming on the nil owner would
            -- toast on the way back and reintroduce the spam this guard
            -- exists to prevent, on the single most common interleaving in
            -- the game (every attack raises a die_roll).
            UI_Decision.show(mulligan_for("player1"))
            UI_Decision.show({ type = "die_roll", player_key = "player1", context = { reason = "attack" } })
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts, "a die roll between two of the same player's prompts re-toasted")
        end)

        it("an owner-less prompt that MOVED the seat re-arms the toast (S50: end_phase_claim_order)", function()
            -- S50 CA-12 gave end_phase_claim_order a player_key, so main.lua's
            -- decision hook now hands the hot-seat human to the initiative
            -- holder's seat for it -- while UI_Decision.show still renders it
            -- owner-less. P2 -> claim order (P1 holds initiative: the human
            -- moves to P1) -> P2 is TWO hand-offs, and the second one must
            -- still announce itself.
            UI_Decision.show(mulligan_for("player2"))
            UI_Decision.show({
                type = "end_phase_claim_order",
                player_key = "player1",
                context = { initiative_player = "player1" },
            })
            UI_Decision.show(mulligan_for("player2"))
            assert.are.equal(2, #toasts, "the seat came back to P2 with no SEAT HAND-OFF line")
        end)

        it("an owner-less prompt for the SAME seat still does not re-arm the toast", function()
            UI_Decision.show(mulligan_for("player1"))
            UI_Decision.show({
                type = "end_phase_claim_order",
                player_key = "player1",
                context = { initiative_player = "player1" },
            })
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts, "the question never left P1's seat, yet it re-toasted")
        end)

        it("(S50 Stage 1b G5b) an owner-less prompt with NO player_key does not re-arm the toast", function()
            -- The `d.player_key and` guard on the re-arm: a prompt that names no
            -- seat moves nobody, so P1 -> it -> P1 is not a hand-off.
            UI_Decision.show(mulligan_for("player1"))
            -- end_phase_claim_order rather than die_roll: the die-roll handler
            -- needs a player_key to name the roller, the claim-order handler
            -- falls back to context.initiative_player.
            UI_Decision.show({ type = "end_phase_claim_order", context = { initiative_player = "player1" } })
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts, "a seatless prompt between two P1 prompts re-toasted")
        end)

        it("fires in ONLINE play too, where the switch_seat_for_player chat line does not", function()
            -- bridge.lua's hand-off print sits after an early return taken
            -- whenever the target colour is already seated -- i.e. it never
            -- runs in a two-human game, which is the game where the players
            -- cannot see each other's screens and need the cue most.
            --
            -- THE SEATS MUST BE STUBBED. tts_mock's default Player returns
            -- seated = false for every colour, so this used to assert online
            -- behaviour in a game with nobody online -- and it passed only
            -- because the badge ignored the seat map that _prompt_owner_ok and
            -- _prompt_visibility_color both consult. It was pinning that
            -- divergence, not catching it. "Two humans, both seated" is the
            -- case the sentence above describes, so say so.
            local original_Player = _G.Player
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return { color = color, seated = true }
                end,
            })
            State.hot_seat = false
            UI_Decision.show(mulligan_for("player1"))
            UI_Decision.show(mulligan_for("player2"))
            _G.Player = original_Player
            assert.are.equal(2, #toasts)
        end)

        it("does not throw when broadcastToAll is missing", function()
            _G.broadcastToAll = nil
            assert.has_no.errors(function()
                UI_Decision.show(mulligan_for("player1"))
            end)
        end)

        it("UI_Decision.get_seat_badge reports what was painted, with no getAttribute round-trip", function()
            -- UI.setAttribute is asynchronous: a getAttribute in the same exec
            -- returns the PREVIOUS value, so neither a spec nor a live in-TTS
            -- scenario can read the badge back off the panel. This accessor is
            -- how the harness scenario checks it instead.
            State.players.player2.color = "Blue"
            UI_Decision.show(mulligan_for("player2"))
            assert.are.equal(find_last("enginePromptOwner", "text").val, UI_Decision.get_seat_badge())
            UI_Decision.hide()
            assert.is_nil(UI_Decision.get_seat_badge())
        end)
    end)

    -- =====================================================
    -- The badge must not be a THIRD ownership predicate.
    --
    -- There were deliberately two, _prompt_visibility_color (half 1, cosmetic)
    -- and _prompt_owner_ok (half 2, the click gate), sharing ONE resolution --
    -- _prompt_owner_color -- so they could never disagree about what "no single
    -- owner" means. That shared resolution has three nil arms: no player_key, a
    -- player_key mapping to no configured colour, and an owner colour NOBODY IS
    -- SEATED AT. The badge originally tested only the first, which made it a
    -- third predicate that disagreed with the other two on the remaining two
    -- arms -- and disagreed in the worst direction, since a badge is
    -- affirmatively wrong rather than merely invisible.
    -- =====================================================
    describe("the badge resolves ownership the way the click gate does", function()
        local original_Player

        ---Seat exactly one colour; everything else is empty.
        ---@param seated_color string|nil
        local function seat_only(seated_color)
            original_Player = original_Player or _G.Player
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return { color = color, seated = color == seated_color }
                end,
            })
        end

        after_each(function()
            if original_Player then
                _G.Player = original_Player
                original_Player = nil
            end
        end)

        it("online: an owner nobody is seated at gets NO badge -- somebody else is the one who CAN answer", function()
            -- The whole divergence in one test, with both other predicates
            -- measured as preconditions. player2 is Blue; nobody is at Blue (a
            -- disconnect, or the Stage 3 bot -- _prompt_owner_color's own doc
            -- calls this a live scenario). Half 1 opens the panel to EVERYONE
            -- and half 2 accepts the Red human's click, both correctly: Red is
            -- then the only person who can answer. A "P2 Blue" badge and a
            -- "the prompt on screen is yours" toast tell that person the
            -- opposite.
            State.hot_seat = false
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
            seat_only("Red")

            local resolved
            State.pending_decision = {
                type = "action_choose_action",
                player_key = "player2",
                context = {},
                callback = function(c)
                    resolved = c
                end,
            }
            UI_Decision.show(State.pending_decision)

            assert.are.equal(
                "",
                find_last("enginePrompt", "visibility").val,
                "precondition: half 1 must have opened the panel to everyone"
            )
            assert.is_nil(
                UI_Decision.get_seat_badge(),
                "the badge named a seat neither of the other two predicates enforces"
            )
            assert.are.equal("false", find_last("enginePromptOwner", "active").val)

            -- S31 review round. This line used to read `assert.are.equal(0, #toasts)`.
            -- It is NARROWED, not relaxed: the property S25 Stage C named in its
            -- own failure message -- "the only player who can act was told the
            -- question is not theirs" -- is asserted verbatim below, and the
            -- badge half of the rule is untouched (the two assertions above still
            -- demand no badge at all).
            --
            -- What changed underneath is that case 3 now says something TRUE
            -- instead of saying nothing. S31 added `answered_by = "opponent"`,
            -- the first prompt in this engine whose entire purpose is that the
            -- choice be made AGAINST the caster; with the owner's seat empty the
            -- caster answers it silently and the rule inverts. The old
            -- "the prompt on screen is yours" toast was the lie S25 removed --
            -- "open to whoever answers it" is not, and a seat that is told
            -- nothing at all is how the inversion got shipped.
            assert.are.equal(1, #toasts, "case 3 must disclose that the seat is empty")
            assert.is_truthy(
                toasts[1].msg:find("SEAT EMPTY", 1, true),
                "the disclosure must name the empty seat, not announce a hand-off: " .. toasts[1].msg
            )
            assert.is_nil(
                toasts[1].msg:find("is yours", 1, true),
                "the only player who can act was told the question is not theirs: " .. toasts[1].msg
            )

            onDecisionBtn1({ color = "Red" })
            assert.is_not_nil(resolved, "precondition: half 2 must have accepted the Red click")
        end)

        it("(S50 Stage 1b G5a) the re-arm compares SEATS: an unseated owner's suffix is stripped", function()
            -- The toast key for an owner whose seat is empty is
            -- "player1|unseated". An owner-less prompt naming the SAME seat
            -- (die_roll for player1) did not move it, so the next player1
            -- prompt must stay silent -- which holds only because the re-arm
            -- strips the "|unseated" suffix before comparing.
            State.hot_seat = false
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
            seat_only("Blue")
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts, "precondition: the empty seat is disclosed once")
            assert.is_truthy(toasts[1].msg:find("SEAT EMPTY", 1, true), "precondition: " .. toasts[1].msg)
            UI_Decision.show({ type = "die_roll", player_key = "player1", context = { reason = "attack" } })
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts, "a same-seat die roll re-armed the toast")
        end)

        it("online: an owner whose player_key maps to no configured colour gets no badge either", function()
            -- Second nil arm of the same shared resolution. The old badge
            -- degraded to a bare "P2" here, which is the same lie with the
            -- colour filed off: the panel is open to everyone.
            State.hot_seat = false
            State.players.player2.color = nil
            seat_only("Red")
            UI_Decision.show(mulligan_for("player2"))
            assert.is_nil(UI_Decision.get_seat_badge())
            assert.are.equal("false", find_last("enginePromptOwner", "active").val)
            assert.are.equal(0, #toasts)
        end)

        it("online: an owner whose seat IS occupied still gets both halves of the cue", function()
            -- The change must narrow the badge to the enforced case, not
            -- blanket-clear it.
            State.hot_seat = false
            State.players.player2.color = "Blue"
            seat_only("Blue")
            UI_Decision.show(mulligan_for("player2"))
            assert.are.equal(
                "Blue",
                find_last("enginePrompt", "visibility").val,
                "precondition: half 1 must have restricted the panel to Blue"
            )
            local badge = UI_Decision.get_seat_badge()
            assert.is_not_nil(badge)
            assert.truthy(badge:find("Blue", 1, true), badge)
            assert.are.equal(1, #toasts)
        end)

        it("hot seat: the badge survives an unseated owner colour, and that asymmetry is deliberate", function()
            -- NOT symmetric with the three online arms above, on purpose.
            -- Neither other predicate consults _prompt_owner_color in hot-seat
            -- play at all: _prompt_owner_ok short-circuits to true on its FIRST
            -- line (State.hot_seat ~= false) and the visibility write lives
            -- inside `if State.hot_seat == false`. So there is nothing here for
            -- the badge to disagree with -- and one human answering for both
            -- seats is never told "not yours", they are both.
            --
            -- Meanwhile hot seat is the regime this cue was built for AND the
            -- regime where the owner's colour is routinely empty at paint time:
            -- Bridge.switch_seat_for_player relocates the single human on the
            -- statement immediately before the paint, and TTS reports a
            -- COMPLETED colour change asynchronously through onPlayerChangeColor
            -- (this file subscribes to it precisely because the change is not
            -- observable inline). Gate the hot-seat badge on `seated` and it
            -- goes dark at exactly the hand-off it exists to announce.
            State.hot_seat = true
            State.players.player2.color = "Blue"
            seat_only("Red")
            UI_Decision.show(mulligan_for("player2"))
            local badge = UI_Decision.get_seat_badge()
            assert.is_not_nil(badge, "the hot-seat hand-off cue went dark ON the hand-off")
            assert.truthy(badge:find("Blue", 1, true), tostring(badge))
            assert.are.equal(1, #toasts)
        end)

        -- Sharing _prompt_owner_color closes the VALUE gap (what "no single
        -- owner" means). It does not close the TIME gap, which is what
        -- _repaint_prompt_visibility exists for: the owner's seat can empty
        -- BETWEEN paint and click. Now that the badge reads the seat map, it
        -- inherits that gap and has to be repainted from the same callbacks --
        -- otherwise a disconnect leaves visibility "" (open to everyone) beside
        -- a badge still naming the seat that just emptied, which is the
        -- original bug rebuilt one callback later.
        it("online: a seat emptying AFTER the paint clears the badge, like it clears the restriction", function()
            State.hot_seat = false
            State.players.player2.color = "Blue"
            seat_only("Blue")
            UI_Decision.show(mulligan_for("player2"))
            State.pending_decision = { type = "mulligan", player_key = "player2", context = {} }
            assert.is_not_nil(UI_Decision.get_seat_badge(), "precondition: the badge named Blue")

            seat_only("Red") -- Blue disconnects
            onPlayerChangeColor("Red")

            assert.are.equal("", find_last("enginePrompt", "visibility").val, "precondition: the restriction lifted")
            assert.is_nil(UI_Decision.get_seat_badge(), "the badge still names the seat that emptied")
        end)

        it("online -> hot seat: the badge comes BACK, because it stops being seat-gated", function()
            State.hot_seat = false
            State.players.player2.color = "Blue"
            seat_only("Red") -- nobody at Blue: online, so no badge
            UI_Decision.show(mulligan_for("player2"))
            State.pending_decision = { type = "mulligan", player_key = "player2", context = {} }
            assert.is_nil(UI_Decision.get_seat_badge(), "precondition: online + unseated owner paints nothing")

            -- The second human leaves; Bridge.refresh_hot_seat re-derives the
            -- flag from the live seat map on exactly these callbacks.
            _G.Bridge = {
                refresh_hot_seat = function()
                    State.hot_seat = true
                end,
            }
            onPlayerChangeColor("Red")
            _G.Bridge = nil

            local badge = UI_Decision.get_seat_badge()
            assert.is_not_nil(badge, "hot seat is where the cue matters most and it stayed dark")
            assert.truthy(badge:find("Blue", 1, true), tostring(badge))
        end)
    end)

    -- =====================================================
    -- One clear, not N hand-copied setAttribute pairs. Same argument as
    -- UI_Decision.VISIBILITY_PANEL_IDS, which is exported with the comment "so
    -- main.lua's onLoad reset cannot drift from this list" -- and which the
    -- badge clear was then written right next to, three times, by hand.
    -- =====================================================
    describe("every path clears the badge through the one shared clear", function()
        ---Swap in a counting wrapper around the shared clear, run `body`, and
        ---put the real one back even if the body throws.
        ---@param body function
        ---@return integer
        local function count_clears(body)
            local real = UI_Decision.clear_seat_badge
            local n = 0
            UI_Decision.clear_seat_badge = function()
                n = n + 1
                real()
            end
            local ok, err = pcall(body)
            UI_Decision.clear_seat_badge = real
            assert.is_true(ok, tostring(err))
            return n
        end

        it("UI_Decision.hide() does not carry its own copy", function()
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, count_clears(UI_Decision.hide))
        end)

        it("the owner-less repaint does not carry its own copy", function()
            UI_Decision.show(mulligan_for("player1"))
            local n = count_clears(function()
                UI_Decision.show({ type = "die_roll", player_key = "player2", context = { reason = "attack" } })
            end)
            assert.is_true(n >= 1, "_paint_seat_cue's owner-less branch clears the badge with inline literals")
        end)
    end)

    -- =====================================================
    -- Three paths hide enginePrompt WITHOUT going through UI_Decision.hide().
    -- Nothing is visible either way (the badge is a child of the panel they
    -- just hid), so the only observable is UI_Decision.get_seat_badge() -- and
    -- that is precisely the accessor the in-TTS harness reads, BECAUSE
    -- setAttribute is async and a same-exec getAttribute returns the previous
    -- value. Left stale, any scenario asserting "no badge after placement"
    -- passes or fails on history.
    -- =====================================================
    describe("the three placement paths that hide the prompt directly", function()
        -- Captured at FILE-LOAD time. This describe's before_each calls
        -- Events.reset(), which drops every module-load subscription, so firing
        -- the event inside a test would prove nothing about what ui.lua
        -- registered. Describe bodies all run during collection, before any
        -- before_each, so the registry is still pristine right here.
        local registered_complete
        for _, entry in ipairs((Events._handlers and Events._handlers["on_placement_complete"]) or {}) do
            if entry.source_id == "ui:placement_complete" then
                registered_complete = entry.fn
            end
        end

        it("_show_placement_stage_banner's done branch clears the label, not just the panel", function()
            UI_Decision.show(mulligan_for("player1"))
            assert.is_not_nil(UI_Decision.get_seat_badge(), "precondition: a badge is on screen")
            State.placement = { stage = "done" }
            UI_Decision._show_placement_stage_banner()
            assert.is_nil(
                UI_Decision.get_seat_badge(),
                "get_seat_badge() still names the seat of a prompt that is no longer on screen"
            )
        end)

        it("resolve_placement_confirm clears the label when nothing is left driving the panel", function()
            UI_Decision.show(mulligan_for("player1"))
            assert.is_not_nil(UI_Decision.get_seat_badge(), "precondition: a badge is on screen")
            -- stage == "done" takes the `elseif not State.pending_decision`
            -- arm; a table (not nil) so Placement.cancel_pending can read
            -- State.placement.pending_drop and early-return.
            State.placement = { stage = "done" }
            State.pending_decision = nil
            UI_Decision._placement_pending = nil
            UI_Decision.resolve_placement_confirm("cancel")
            assert.is_nil(UI_Decision.get_seat_badge())
        end)

        it("the on_placement_complete listener -- the exact closure ui.lua registered -- clears the label", function()
            assert.is_not_nil(
                registered_complete,
                'no handler with source_id "ui:placement_complete" was registered at module load'
            )
            UI_Decision.show(mulligan_for("player1"))
            assert.is_not_nil(UI_Decision.get_seat_badge(), "precondition: a badge is on screen")
            registered_complete()
            assert.is_nil(UI_Decision.get_seat_badge())
        end)
    end)

    -- =====================================================
    -- The toast fires from _show_hud_prompt, the chokepoint EVERY in-TTS
    -- harness scenario reaches, and the scenarios alternate seats by design --
    -- so `run_test all` buried its own output under "SEAT HAND-OFF" lines from
    -- every scenario that hands off. Only two of the new scenarios stub
    -- broadcastToAll; a gate cannot be forgotten by scenario forty-one.
    -- =====================================================
    describe("the toast during in-TTS harness runs", function()
        local saved_TestRunner
        local had_TestRunner

        before_each(function()
            had_TestRunner = _G.TestRunner ~= nil
            saved_TestRunner = _G.TestRunner
        end)

        after_each(function()
            if had_TestRunner then
                _G.TestRunner = saved_TestRunner
            else
                _G.TestRunner = nil
            end
        end)

        it("stays silent while the harness is running -- but the BADGE still paints", function()
            _G.TestRunner = { _running = true }
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(0, #toasts, "run_test all buries its own results under SEAT HAND-OFF lines")
            assert.is_not_nil(
                UI_Decision.get_seat_badge(),
                "the badge is what the harness scenario asserts on -- silencing chat must not silence it"
            )
        end)

        it("is not silenced once the harness is idle", function()
            _G.TestRunner = { _running = false }
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts)
        end)

        it("is not silenced when there is no harness at all (a shipped game)", function()
            _G.TestRunner = nil
            UI_Decision.show(mulligan_for("player1"))
            assert.are.equal(1, #toasts)
        end)
    end)

    -- =====================================================
    -- The placement banner and the badge sit SIDE BY SIDE in the same panel
    -- during placement.
    --
    -- These two tests used to demand the banner NAME the seat ("(Green)",
    -- "Player 1"), because it once hardcoded "Player 1 (Red)" / "Player 2
    -- (Blue)" and the bug being pinned was the banner disagreeing with the
    -- badge. C#7 settles that disagreement the other way, on a user ruling:
    -- the two elements cannot contradict each other if only ONE of them names
    -- the seat. A screenshot pass (2026-08-13) had already flagged the result
    -- as a defect -- the panel read "P1 Red" immediately beside "Player 1
    -- (Red): place a terrain piece".
    --
    -- So the assertions move rather than disappear: the seat must still be
    -- identifiable at the banner (that was the point), and it must be
    -- identifiable exactly once.
    -- =====================================================
    describe("the placement banner leaves the seat to the badge (C#7)", function()
        it("says what to place, and lets the badge say who is placing", function()
            State.placement = { stage = "husks", turn = 2 }
            State.players.player2.color = "Green"
            UI_Decision._show_placement_stage_banner()
            local text = find_last("enginePromptText", "text").val
            assert.is_nil(text:find("Green", 1, true), "the banner repeats the seat the badge names: " .. text)
            assert.is_nil(text:find("Player", 1, true), "the banner repeats the seat the badge names: " .. text)
            assert.truthy(text:find("husk", 1, true), "the banner stopped saying what to place: " .. text)
            -- ...and the seat is still on screen, once, two elements to the left.
            assert.truthy(
                (UI_Decision.get_seat_badge() or ""):find("Green", 1, true),
                "nothing on the panel names the seat now: " .. tostring(UI_Decision.get_seat_badge())
            )
        end)

        it("reads the same on either turn -- the badge is what changes", function()
            State.placement = { stage = "husks", turn = 1 }
            UI_Decision._show_placement_stage_banner()
            local t1 = find_last("enginePromptText", "text").val
            local b1 = UI_Decision.get_seat_badge()
            ui_calls = {}
            State.placement = { stage = "husks", turn = 2 }
            UI_Decision._show_placement_stage_banner()
            local t2 = find_last("enginePromptText", "text").val
            assert.are.equal(t1, t2, "the banner still carries the turn holder in its text: " .. t1 .. " / " .. t2)
            assert.are_not.equal(b1, UI_Decision.get_seat_badge(), "the badge no longer tracks the turn holder")
        end)

        it("the terrain banner still counts the pieces", function()
            State.placement = { stage = "husks", turn = 1 }
            State.placement.stage = Placement.STAGES[1]
            UI_Decision._show_placement_stage_banner()
            local text = find_last("enginePromptText", "text").val
            assert.is_nil(text:find("Player", 1, true), "the terrain banner repeats the seat: " .. text)
            assert.truthy(text:find("terrain", 1, true), text)
            assert.truthy(text:find("of", 1, true), "the K-of-N progress readout went with the seat name: " .. text)
        end)
    end)
end)

-- ============================================================
-- S32 -- THE COMPELLED PROMPT, AT THE RENDERER.
--
-- `context.mandatory` is the engine's "this answer cannot be declined"
-- (Dilemma of Fate's opponent-facing mode pick, Barter's ally pick past the
-- ruling's point of no return). The ENGINE half -- a decline answer re-raises
-- the slot instead of aborting the walk -- is fenced by the two S31 def specs.
-- This block is the VISIBLE half, and it had no cover at all: MEASURED, every
-- one of the three guards below could be reverted with the whole suite still
-- green.
--
-- 🔴 WHY THAT MATTERS RATHER THAN BEING TIDINESS. Without the suppression the
-- decline button is still painted; pressing it costs the seat four clicks (the
-- engine re-raises three times, then gives up through the ordinary cancel) and
-- lands exactly where the ruling said it may not -- so the annulment the rule
-- removed is still reachable, just slower. And without the disclosure line a
-- compelled prompt is a sentence with no button under it and nothing on screen
-- saying why.
--
-- ⚠️ THE THIRD GUARD PULLS THE OTHER WAY, WHICH IS WHY IT IS HERE. When the
-- card-pick panel paints NOTHING, the repaint deliberately restores the button
-- -- a prompt with a suppressed decline AND no panel has no live control at
-- all, which is a freeze and strictly worse than the decline. Reverting it also
-- left the suite green.
-- ============================================================
describe("compelled prompts paint no decline (S32)", function()
    local ui_calls

    before_each(function()
        State.init()
        Events.reset()
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        _G.UI.setXml = function() end
        _G.UI.getXml = function()
            return ""
        end
        _G.Bridge = nil
    end)

    ---The LAST write of one attribute. Last, not first: `_show_pick_prompt`
    ---paints the HUD, then repaints it when the panel rendered nothing, and it
    ---is the state the seat is left in that decides whether they can answer.
    ---@param id string
    ---@param attr string
    ---@return table|nil
    local function find_last(id, attr)
        local found = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c
            end
        end
        return found
    end

    ---@param id string
    ---@param attr string
    ---@return string
    local function last_val(id, attr)
        local c = find_last(id, attr)
        assert.is_not_nil(c, "nothing ever wrote " .. id .. "." .. attr)
        return c.val
    end

    ---A unit-slot picker decision, the shape Phases._prompt_spell_target builds.
    ---@param opts table {max_targets?, mandatory?, selected?}
    ---@return table
    local function target_decision(opts)
        return {
            type = "action_select_spell_target",
            player_key = "player1",
            context = {
                card_name = "Barter",
                prompt = "Barter -- equip the item to which ally?",
                valid_targets = { { unit_id = "u1" }, { unit_id = "a1" } },
                max_targets = opts.max_targets or 1,
                selected = opts.selected or {},
                mandatory = opts.mandatory,
            },
        }
    end

    describe("the unit-slot picker (_show_action_select_spell_target)", function()
        it("paints a Cancel when the pick is NOT compelled", function()
            -- The control. Without it the suppression test below is satisfied
            -- by a renderer that never paints a decline for anybody.
            UI_Decision._show_action_select_spell_target(target_decision({}))
            assert.are.equal("true", last_val("enginePromptBtn1", "active"))
            assert.are.equal("Cancel", last_val("enginePromptBtn1", "text"))
        end)

        it("suppresses btn1 at single arity, where btn1 IS the Cancel", function()
            -- 🔴 THE VISIBLE HALF OF THE NO-DECLINE RULING. With the button
            -- still painted the seat has a four-click route back to the
            -- annulment the ruling removed: the engine re-raises three times
            -- and then gives up through the ordinary cancel.
            UI_Decision._show_action_select_spell_target(target_decision({ mandatory = true }))
            assert.are.equal("false", last_val("enginePromptBtn1", "active"))
        end)

        it("suppresses btn2 -- NOT btn1 -- at multi arity, where btn1 is Done", function()
            -- 🔴 WHICH BUTTON IT IS DEPENDS ON THE ARITY, AND GETTING IT
            -- BACKWARDS DELETES THE ONLY WAY TO SUBMIT. Above max_targets 1,
            -- btn1 is the multi-select DONE button (special-cased in
            -- onDecisionBtn1) and the Cancel has moved to btn2. A suppression
            -- that always hid btn1 would leave the decline live AND make a
            -- two-target compelled slot unanswerable.
            UI_Decision._show_action_select_spell_target(target_decision({ max_targets = 2, mandatory = true }))
            assert.are.equal("true", last_val("enginePromptBtn1", "active"), "Done must survive -- it is the submit")
            assert.truthy(
                last_val("enginePromptBtn1", "text"):find("Done", 1, true),
                "and it must still be the Done button: " .. last_val("enginePromptBtn1", "text")
            )
            assert.are.equal("false", last_val("enginePromptBtn2", "active"), "the Cancel is btn2 at this arity")
        end)

        it("says on screen that the pick cannot be declined", function()
            -- 🔴 THE ONLY THING STOPPING A BUTTONLESS PROMPT FROM READING AS
            -- BROKEN. This picker has no list panel of its own -- the answer
            -- comes from red Target buttons painted on the standees -- so with
            -- the Cancel gone the HUD is one line of text and nothing else. The
            -- line is appended to the prompt rather than painted as its own
            -- element, because the panel has exactly one text field.
            UI_Decision._show_action_select_spell_target(target_decision({ mandatory = true }))
            local text = last_val("enginePromptText", "text")
            assert.truthy(text:find("cannot be declined", 1, true), "no disclosure on the compelled prompt: " .. text)

            ui_calls = {}
            UI_Decision._show_action_select_spell_target(target_decision({}))
            local plain = last_val("enginePromptText", "text")
            assert.is_nil(
                plain:find("cannot be declined", 1, true),
                "and an ordinary pick must NOT claim it is compelled: " .. plain
            )
        end)
    end)

    describe("the three LIST slot pickers (_show_pick_prompt)", function()
        ---A mode-slot decision. The mode renderer is the cheapest of the three
        ---that route through `_show_pick_prompt`; item and card_name pass
        ---`ctx.mandatory` through the identical seventh argument.
        ---@param opts table {mandatory?, options?}
        ---@return table
        local function mode_decision(opts)
            return {
                type = "action_select_spell_slot_mode",
                player_key = "player2",
                context = {
                    card_name = "Dilemma of Fate",
                    prompt = "Dilemma of Fate -- choose an effect",
                    options = opts.options or {
                        { value = "heal", label = "Recover 8 health" },
                        { value = "damage", label = "Deal 4 damage" },
                    },
                    mandatory = opts.mandatory,
                },
            }
        end

        it("paints a Cancel when the choice is NOT compelled", function()
            UI_Decision._show_spell_slot_mode(mode_decision({}))
            assert.are.equal("true", last_val("enginePromptBtn1", "active"))
            assert.are.equal("Cancel", last_val("enginePromptBtn1", "text"))
        end)

        it("drops the decline button when the choice IS compelled", function()
            -- The panel entries become the only way to answer, which is what
            -- makes suppressing the button legal here at all.
            UI_Decision._show_spell_slot_mode(mode_decision({ mandatory = true }))
            assert.are.equal("false", last_val("enginePromptBtn1", "active"))
        end)

        it("says on screen that the choice cannot be declined", function()
            UI_Decision._show_spell_slot_mode(mode_decision({ mandatory = true }))
            local text = last_val("enginePromptText", "text")
            assert.truthy(text:find("cannot be declined", 1, true), "no disclosure on the compelled prompt: " .. text)
        end)

        it("KEEPS the button when the panel paints nothing, compelled or not", function()
            -- 🔴 THE GUARD THAT PULLS THE OTHER WAY, AND IT IS NOT AN
            -- OVERSIGHT. `_show_card_pick_panel` returns false when it painted
            -- nothing; the HUD prompt is then the only thing on screen, and a
            -- suppressed decline beside an empty panel is a prompt with NO LIVE
            -- CONTROL -- a freeze, strictly worse than the decline the ruling
            -- removed. So the repaint deliberately passes the ORIGINAL label,
            -- not the suppressed one.
            --
            -- ⚠️ REACHING HERE MEANS THE RENDER FAILED, not that the seat is
            -- being let off: the walk aborts (or, on an `optional` slot, skips)
            -- before ever raising over an empty option list. Pressing the
            -- restored button is answered by the engine's bounded re-raise --
            -- three more attempts to paint, then the ordinary teardown -- which
            -- is unreachable if nothing can answer at all.
            --
            -- The fixture is an entry the panel cannot resolve a LABEL from,
            -- which is the real shape of the failure (`{ value = answers[1] }`
            -- after an earlier optional slot skipped and left answers[1] nil),
            -- not a zero-length list -- `#options == 0` is not the panel's
            -- paintability predicate.
            UI_Decision._show_spell_slot_mode(mode_decision({ mandatory = true, options = { {} } }))

            local text = last_val("enginePromptText", "text")
            assert.truthy(
                text:find("no option is available", 1, true),
                "fixture: the panel must have failed to paint, or this proves nothing: " .. text
            )
            assert.are.equal(
                "true",
                last_val("enginePromptBtn1", "active"),
                "a compelled prompt with an empty panel must keep its one live control"
            )
            assert.are.equal("Cancel", last_val("enginePromptBtn1", "text"))
        end)
    end)
end)

-- =========================================================
-- S50 Stage 1b (V19): the HUD strip names the seat the claim-order prompt
-- addresses. Live capture 2026-10-02: "P2 Turn" beside "END PHASE -- Player 1:
-- who claims first?" (and "P1 Turn" beside Player 2's prompt in round 2).
-- State.active_player was stale from the last activation.
--
-- DESIGN PINNED: mirror UI_Decision._show_relic_claim -- the claim-order
-- handler writes State.active_player = the seat its own text names (the
-- initiative holder) and repaints through UI_Engine.update(). Safe because the
-- claim-order prompt is raised ONLY when some unit can claim (the pre-check in
-- Endgame.process_end_phase), so its answer always reaches a relic_claim raise,
-- whose handler overwrites active_player with the claimant before anything else
-- reads it -- the same write S30 W1 made for action_first_activator.
-- =========================================================
describe("S50 V19: the HUD strip during end_phase_claim_order", function()
    local ui_calls

    before_each(function()
        State.init()
        Events.reset()
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        _G.UI.setXml = function() end
        _G.UI.getXml = function()
            return ""
        end
        _G.broadcastToAll = function() end
        _G.Bridge = nil
        UI_Decision.reset_seat_cue()
    end)

    after_each(function()
        UI_Decision.reset_seat_cue()
    end)

    local function last_val(id, attr)
        local found = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c.val
            end
        end
        return found
    end

    local CASES = {
        { holder = "player1", stale = "player2", text = "P1 Turn", color = "#FF6B6B", prompt = "Player 1" },
        { holder = "player2", stale = "player1", text = "P2 Turn", color = "#6BA3FF", prompt = "Player 2" },
    }
    for _, c in ipairs(CASES) do
        it(c.holder .. " holds initiative, the strip was stale on " .. c.stale .. ": it names " .. c.holder, function()
            State.current_phase = "end_phase"
            State.initiative = c.holder
            State.active_player = c.stale
            local d = {
                type = "end_phase_claim_order",
                player_key = c.holder,
                context = { initiative_player = c.holder },
                callback = function() end,
            }
            State.pending_decision = d
            UI_Decision.show(d)

            local prompt = last_val("enginePromptText", "text") or ""
            assert.truthy(prompt:find(c.prompt, 1, true), "fixture: the prompt names " .. c.prompt .. ": " .. prompt)
            assert.are.equal(c.text, last_val("engineActivePlayer", "text"), "the strip names the other seat")
            assert.are.equal(c.color, last_val("engineActivePlayer", "color"))
            assert.are.equal(c.holder, State.active_player)

            -- A later repaint while the prompt is still up keeps agreeing.
            ui_calls = {}
            UI_Engine.update()
            assert.are.equal(c.text, last_val("engineActivePlayer", "text"))
        end)
    end
end)
