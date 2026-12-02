-- Phase 2H-37: Everkeep Reliquary is an ACTIVE relic (HUD relic-button →
-- swap prompt), not an auto-fire on_activation_start trigger. The prior
-- design clobbered itself against `_prompt_action`'s action_choose_action
-- prompt and (separately) didn't move the physical cards. Live report
-- 2026-05-16: user wants Everkeep to behave like Fang/Spelleater — button
-- under the unit's active-relic panel that opens the swap UI when clicked.

require("config")
require("cards")
require("state")
require("events")
require("movement")
require("engagement")
require("hud_compat")
require("combat")
require("actions")
require("effects.registry")
require("effects.stat_mods")
require("effects.templates")
require("effects.spells")
require("effects.legacies")
require("effects.active_relics")
require("endgame")
require("phases")
require("bidding")
require("bridge")
require("ui")

_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
_G.Setup.populate_decks_from_table = _G.Setup.populate_decks_from_table or function() end

require("main")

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
    if EffectRegistry and EffectRegistry.register_unit_skills then
        EffectRegistry.register_unit_skills(uid)
    end
    return uid
end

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

describe("Regression: Everkeep Reliquary as active relic", function()
    before_each(function()
        State.init()
        Events.reset()
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        State.current_phase = "action"
        State.initiative = "player1"
        State.active_player = "player1"
        State.activation_order = {
            last_player = "player2",
            player1_done = false,
            player2_done = false,
        }
        State._decision_auto_resolver = nil
        State.relic_display = { "Ring of Time", "Veilpiercer", "Martyr's Vexillum", "Reaper's Edge" }
        State.relic_deck = {}
    end)

    it("activating an Everkeep bearer raises action_choose_action (not auto-fire swap)", function()
        make_unit("herald", "player1", {
            attachments = { "Everkeep Reliquary" },
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            health = 10,
            max_health = 10,
        })

        Phases._action_activate("player1", "herald")

        assert.is_not_nil(State.pending_decision)
        assert.are.equal(
            "action_choose_action",
            State.pending_decision.type,
            "Everkeep should NOT clobber action_choose_action; got " .. tostring(State.pending_decision.type)
        )
    end)

    it("ActiveRelics surfaces an Everkeep button when bearer has it + display is non-empty", function()
        make_unit("herald", "player1", {
            attachments = { "Everkeep Reliquary" },
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            health = 10,
            max_health = 10,
        })
        Actions.begin_activation("herald")

        local buttons = ActiveRelics.get_available("herald")
        local found_everkeep = false
        for _, b in ipairs(buttons) do
            if b.relic_name == "Everkeep Reliquary" and b.kind == "relic_swap" then
                found_everkeep = true
            end
        end
        assert.is_true(found_everkeep, "expected an Everkeep relic_swap button; got " .. #buttons .. " button(s)")
    end)

    it("ActiveRelics suppresses the Everkeep button when display has no other relics", function()
        make_unit("herald", "player1", {
            attachments = { "Everkeep Reliquary" },
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            health = 10,
            max_health = 10,
        })
        State.relic_display = {}
        Actions.begin_activation("herald")

        local buttons = ActiveRelics.get_available("herald")
        for _, b in ipairs(buttons) do
            assert.are_not.equal(
                "Everkeep Reliquary",
                b.relic_name,
                "Everkeep button must not surface when relic_display is empty"
            )
        end
    end)

    it("ActiveRelics suppresses the Everkeep button after it has been used this activation", function()
        make_unit("herald", "player1", {
            attachments = { "Everkeep Reliquary" },
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            health = 10,
            max_health = 10,
        })
        Actions.begin_activation("herald")
        State.current_activation.everkeep_used = true

        local buttons = ActiveRelics.get_available("herald")
        for _, b in ipairs(buttons) do
            assert.are_not.equal(
                "Everkeep Reliquary",
                b.relic_name,
                "Everkeep button must not re-surface after everkeep_used = true"
            )
        end
    end)

    it("_prompt_relic_swap refills the slot from deck top, then puts Everkeep at deck bottom", function()
        make_unit("herald", "player1", {
            attachments = { "Everkeep Reliquary" },
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            health = 10,
            max_health = 10,
        })
        -- Non-empty deck so we can verify the refill draws the ORIGINAL
        -- top (FillerA) and not Everkeep itself.
        State.relic_deck = { "FillerA", "FillerB" }
        Actions.begin_activation("herald")

        Phases._prompt_relic_swap("herald", "Everkeep Reliquary")
        assert.are.equal("everkeep_reliquary", State.pending_decision.type)

        -- Veilpiercer was at slot 2 in the display.
        State.resolve_decision({ relic_name = "Veilpiercer" })

        local herald = State.units["herald"]
        local has_veilpiercer, has_everkeep = false, false
        for _, att in ipairs(herald.attachments or {}) do
            if att == "Veilpiercer" then
                has_veilpiercer = true
            end
            if att == "Everkeep Reliquary" then
                has_everkeep = true
            end
        end
        assert.is_true(has_veilpiercer, "expected Veilpiercer equipped after swap")
        assert.is_false(has_everkeep, "expected Everkeep removed after swap")

        -- Vacated slot must refill from the ORIGINAL top of the deck
        -- ("FillerA"), drawn BEFORE Everkeep is pushed onto the deck.
        assert.are.equal("FillerA", State.relic_display[2])

        -- Everkeep ends up at the BOTTOM of the deck (last index) to match
        -- Bridge.return_relic_to_deck's getData/spawnObjectData rebuild,
        -- which appends to the deck's ContainedObjects (= bottom in TTS).
        assert.are.equal(
            "Everkeep Reliquary",
            State.relic_deck[#State.relic_deck],
            "Everkeep must land at deck bottom; deck = { " .. table.concat(State.relic_deck, ", ") .. " }"
        )

        assert.is_true(State.current_activation.everkeep_used)
        assert.are.equal("action_choose_action", State.pending_decision.type)
    end)

    it("offers a COPY of the display, so a mutation of State.relic_display cannot move the offer", function()
        -- S45 fix round (lens 4 F4). `context.available_relics = State.relic_display`
        -- stored a REFERENCE to the live list, and both relic paths mutate that list
        -- in place -- `Endgame.claim_relic`'s display arm and this swap's own
        -- `table.remove` + indexed insert. Through the alias the prompt's offer moves
        -- underneath the seat, and `ui.lua` paints the buttons from
        -- `ctx.available_relics`, so a repaint after any such mutation offers a
        -- different set than the prompt was raised with. The equivalent for the
        -- end-phase claim prompt is in spec/s45_ca57_spec.lua.
        make_unit("herald", "player1", {
            attachments = { "Everkeep Reliquary" },
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            health = 10,
            max_health = 10,
        })
        Actions.begin_activation("herald")

        Phases._prompt_relic_swap("herald", "Everkeep Reliquary")
        assert.are.equal("everkeep_reliquary", State.pending_decision.type)
        local offered = State.pending_decision.context.available_relics
        assert.are.same(
            { "Ring of Time", "Veilpiercer", "Martyr's Vexillum", "Reaper's Edge" },
            offered,
            "PRECONDITION: the offer is the display as it stood"
        )

        table.remove(State.relic_display, 1)
        table.insert(State.relic_display, 1, "Umbral Cloak")

        assert.are.same(
            { "Ring of Time", "Veilpiercer", "Martyr's Vexillum", "Reaper's Edge" },
            offered,
            "the offered list must be immutable for the life of the prompt"
        )
    end)

    it("_prompt_relic_swap on Pass leaves state intact but continues the activation", function()
        make_unit("herald", "player1", {
            attachments = { "Everkeep Reliquary" },
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 10 },
            health = 10,
            max_health = 10,
        })
        Actions.begin_activation("herald")

        Phases._prompt_relic_swap("herald", "Everkeep Reliquary")
        State.resolve_decision("pass")

        local herald = State.units["herald"]
        local has_everkeep = false
        for _, att in ipairs(herald.attachments or {}) do
            if att == "Everkeep Reliquary" then
                has_everkeep = true
            end
        end
        assert.is_true(has_everkeep, "Pass keeps Everkeep equipped")
        assert.is_true(State.current_activation.everkeep_used, "Pass still consumes the per-activation use")

        assert.is_not_nil(State.pending_decision)
        assert.are.equal("action_choose_action", State.pending_decision.type)
    end)
end)
