-- S73 (register RP-11): MYSTIC REVERBERATION -- the decision's plumbing.
--
-- Printed (Kar-Mamok, SKILL_DB): "While this unit is exhausted, whenever you
-- resolve a basic or elite spell that affects this unit, you may repeat its
-- effects on another unit within 6 inches."
--
-- This file fences the PROMPT only (Flow class, LOST_WHAT, the HUD prompt, the
-- card-pick panel, the Decline envelope, the reload notice). The listener that
-- raises it and the replay it drives live elsewhere (registry / skills /
-- Spells.replay_effect). Every decision below is HAND-BUILT in the raiser's
-- shape: { type = "mystic_reverberation", player_key = <owner>, context = {
-- card_name = <spell>, bearer_id = <Kar-Mamok uid>, entries = { { label, name =
-- uid }, ... } } } -- unit ids ride in `name` (the Dreadful Command / Essence
-- Burst precedent), so a slot click resolves { card_name = <uid> }. The
-- stats and labels here are invented; the REAL raise driven into this renderer
-- is spec/s73_f1_fixes_spec.lua D5 (S73 fix round, review drift D5).
--
-- Every example names the mutation it catches.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local TITLE = 'MYSTIC REVERBERATION — repeat Trample Through on another unit within 6"'
local EMPTY = 'MYSTIC REVERBERATION — no other unit within 6" can take Trample Through.'

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local function unit(id, owner, card_name)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = { 0, 1, 0 },
        skills = {},
        attachments = {},
        stats = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 },
        max_health = 10,
        card_name = card_name,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---The decision exactly as the raiser builds it.
---@param entries table[]|nil
local function decision(entries)
    return {
        type = "mystic_reverberation",
        player_key = "player1",
        context = {
            card_name = "Trample Through",
            bearer_id = "km",
            entries = entries or {
                { label = "Stitched Corpse", name = "ally_a" },
                { label = "Fleshripper", name = "ally_b" },
            },
        },
    }
end

describe("S73 MR -- the mystic_reverberation prompt", function()
    local texts, actives, saved_set, saved_print

    before_each(function()
        _tts_mock.snapshot()
        reset_all()
        texts, actives = {}, {}
        saved_set = _G.UI.setAttribute
        saved_print = _G.printToAll
        _G.UI.setAttribute = function(id, attr, val)
            if attr == "text" then
                texts[id] = val
            elseif attr == "active" then
                actives[id] = val
            end
        end
    end)

    after_each(function()
        _G.UI.setAttribute = saved_set
        _G.printToAll = saved_print
        State.pending_decision = nil
        Flow._record = nil
        _tts_mock.restore()
    end)

    -- =====================================================================
    describe("F. Flow", function()
        -- Mutation: delete the row (an unknown type also settles as B, so the
        -- row is asserted directly) / write "A" or "A*".
        it("F1. the type is class B", function()
            assert.are.equal("B", Flow.CLASS.mystic_reverberation)
        end)

        -- Mutation: a wrong class reaches the captured record. (Green before
        -- the build by design: an UNKNOWN type is also captured as "B" -- F1 is
        -- the row's own fence; this one catches a row written as "A" / "A*".)
        it("F2. a captured record classes the pending prompt B", function()
            State.pending_decision = decision()
            local rec = Flow.capture()
            assert.are.equal("mystic_reverberation", rec.pending and rec.pending.type)
            assert.are.equal("B", rec.pending.class)
            assert.are.equal("player1", rec.pending.player_key)
        end)

        -- Mutation: delete LOST_WHAT.mystic_reverberation (the line reads
        -- "mystic reverberation prompt") or write a wrong word ("spell cast").
        -- A real reload through main.lua's onLoad order: the prompt is lost,
        -- the active unit's menu comes back, the seat is named ONCE.
        it("F3. a reload at the prompt: 'Reloaded: Red's spell effect was abandoned.', the menu re-raised", function()
            unit("km", "player1", "Kar-Mamok")
            unit("ally_a", "player1")
            unit("ally_b", "player1")
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.active_player = "player1"
            Actions.begin_activation("km")
            local answered = 0
            local d = decision()
            d.callback = function()
                answered = answered + 1
            end
            State.set_pending_decision(d)
            assert.are.equal("mystic_reverberation", State.pending_decision and State.pending_decision.type)

            local lines = {}
            _G.printToAll = function(msg, color)
                table.insert(lines, { msg = tostring(msg), color = color })
            end
            local rec = Flow.capture()
            local saved = State.serialize()
            Phases._move_continuation = nil
            Phases._action_mode = nil
            SpellsSwift.clear_open_reaction()
            Flow._record = nil
            State.init()
            State.deserialize(saved)
            Flow.load_record(rec)
            Flow.settle_logical()
            Flow.rehydrate_after_load()

            local line = nil
            for _, l in ipairs(lines) do
                if l.msg:find("was abandoned", 1, true) then
                    line = l
                end
            end
            assert.is_not_nil(line, "no abandon notice")
            assert.are.equal("Reloaded: Red's spell effect was abandoned.", line.msg)
            assert.are.same({ r = 1, g = 0.7, b = 0.4 }, line.color)
            for _, l in ipairs(lines) do
                assert.is_nil(l.msg:find("Red: ", 1, true), "the seat is named once: " .. l.msg)
            end
            assert.are.equal(0, answered, "a lost prompt is not an answer")
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        end)
    end)

    -- =====================================================================
    describe("U. the HUD prompt", function()
        -- Mutation: delete the dispatch arm (show() returns false and main.lua
        -- refuses the decision); a wrong title / header string.
        it(
            "U1. show() dispatches it: the title names the spell, PICK A UNIT, Decline on btn1, one entry per unit",
            function()
                local ok = UI_Decision.show(decision())
                assert.is_true(ok, "false = show() fell through to the 'no UI handler' arm and main.lua refuses")
                assert.are.equal(TITLE, texts.enginePromptText)
                assert.are.equal("PICK A UNIT", texts.engineSwiftReactionTitle)
                assert.are.equal("Decline", texts.enginePromptBtn1)
                assert.are.equal("false", actives.enginePromptBtn2, "one button only")
                assert.are.equal("Stitched Corpse", texts.engineSwiftReactionBtn1)
                assert.are.equal("Fleshripper", texts.engineSwiftReactionBtn2)
            end
        )

        -- The badge names the seat; the sentence never does.
        it("U2. the sentence names no seat", function()
            UI_Decision.show(decision())
            local t = texts.enginePromptText or ""
            assert.is_truthy(t:find("MYSTIC REVERBERATION", 1, true), "nothing rendered -- the check below is vacuous")
            assert.is_nil(t:find("Red", 1, true), t)
            assert.is_nil(t:find("Player 1", 1, true), t)
            assert.is_nil(t:find("player1", 1, true), t)
        end)

        -- Mutation: the envelope row deleted (btn1 dead) or a wrong value
        -- ({ "accept" }, a table that carries card_name).
        it("U3. btn1 (Decline) resolves exactly 'decline'", function()
            local resolved, called = nil, false
            local d = decision()
            d.callback = function(c)
                called = true
                resolved = c
            end
            State.pending_decision = d
            UI_Decision.show(d)
            onDecisionBtn1({ color = "Red" })
            assert.is_true(called, "Decline resolved nothing -- the button is dead")
            assert.are.equal("decline", resolved)
        end)

        -- Mutation: the panel resolving the label (card name) instead of the
        -- unit id, or the type never registered in CARD_PICK_TYPES (a dead slot).
        it("U4. a pick resolves { card_name = <unit id> }, not the label", function()
            local resolved = nil
            local d = decision()
            d.callback = function(c)
                resolved = c
            end
            State.pending_decision = d
            UI_Decision.show(d)
            onSwiftReactionBtn2Click()
            assert.are.same({ card_name = "ally_b" }, resolved)
        end)

        -- An empty list: no panel, Decline the only control, the text says so.
        -- Mutation: drop the empty-list branch (the shared panel then prints its
        -- red "has no valid entries" fault line for a legitimately empty list).
        it("U5. an empty entries list renders Decline only, with the empty text and no fault line", function()
            local printed = {}
            _G.printToAll = function(msg)
                table.insert(printed, tostring(msg))
            end
            local ok = UI_Decision.show(decision({}))
            assert.is_true(ok)
            assert.are.equal(EMPTY, texts.enginePromptText)
            assert.are.equal("Decline", texts.enginePromptBtn1)
            assert.are.equal("false", actives.enginePromptBtn2, "one button only")
            assert.are.same({}, printed, "an empty list is not a render fault")
            local resolved = nil
            local d = decision({})
            d.callback = function(c)
                resolved = c
            end
            State.pending_decision = d
            onDecisionBtn1({ color = "Red" })
            assert.are.equal("decline", resolved)
        end)

        -- The in-TTS render sweep (s37ui) hands every type an EMPTY context.
        it("U6. renders from an empty context without throwing", function()
            local ok = UI_Decision.show({ type = "mystic_reverberation", player_key = "player1", context = {} })
            assert.is_true(ok)
            local t = texts.enginePromptText or ""
            assert.is_truthy(t:find("MYSTIC REVERBERATION", 1, true), t)
            assert.are.equal("Decline", texts.enginePromptBtn1)
        end)
    end)
end)
