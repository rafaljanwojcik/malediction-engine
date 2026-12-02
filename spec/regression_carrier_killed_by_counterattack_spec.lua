-- Phase 2H-37 regression: when an activated relic-carrier is killed by
-- a post-hit Counterattack retaliation, the engine must complete the
-- activation handoff (State.current_activation cleared, next player
-- prompted to activate) instead of freezing.
--
-- Live report (2026-05-16): Blue's Knight of Astaris carrying Reaper's
-- Edge attacked, Red's Warfront Commander Counterattack lethally hit
-- the Knight, husk spawned and relic returned to deck — but no next
-- activation prompt appeared. UI froze.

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

describe("Regression: relic-carrier killed by post-hit Counterattack", function()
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
            last_player = nil,
            player1_done = false,
            player2_done = false,
        }
        State._decision_auto_resolver = nil
    end)

    it("activation hands off to next player after bearer dies to Counterattack", function()
        -- Blue (player1) Knight stand-in, 1 HP, carries a relic name.
        make_unit("knight", "player1", {
            position = { 0, 1, 0 },
            health = 1,
            max_health = 12,
            attachments = { "Reaper's Edge" },
            stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        -- Red (player2) defender with Counterattack, ample HP.
        make_unit("redcounter", "player2", {
            position = { 0.5, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Counterattack", level = 1 } },
            stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        -- A unit Red can be prompted to activate after Blue's bearer dies.
        make_unit("red2", "player2", {
            position = { 5, 1, 5 },
            health = 5,
            max_health = 5,
        })

        Engagement.update()

        -- Force every die in this scenario to roll 20 → hit, ample damage.
        Combat._die_override = 20
        Combat._die_override_persist = true

        Actions.begin_activation("knight")
        assert.is_not_nil(State.current_activation)

        -- Capture every pending_decision raised after the attack.
        local decisions = {}
        State._on_pending_decision = function(d)
            table.insert(decisions, d)
        end

        -- Drive through Phases._action_attack so we go through the same
        -- handoff wrapper the in-game click handler uses (this is the
        -- code path the user actually triggered).
        Phases._action_attack("knight", "redcounter", "melee")

        -- The original target should survive (Counterattack has lethal
        -- pow + die override 20 vs def 3 — Knight at 1 HP dies first
        -- on the retaliation), so the bearer is dead.
        assert.is_nil(State.units["knight"], "bearer should be defeated by retaliation")
        assert.is_nil(State.current_activation, "activation should be cleared on bearer defeat")

        -- The engine MUST have prompted the next player (Red) to activate.
        local saw_activate_prompt = false
        for _, d in ipairs(decisions) do
            if d.type == "action_select_unit" and d.player_key == "player2" then
                saw_activate_prompt = true
            end
        end
        assert.is_true(
            saw_activate_prompt,
            "engine froze: no action_select_unit prompt for player2 after bearer was killed. "
                .. "Decisions seen: "
                .. tostring(#decisions)
        )

        Combat._die_override = nil
        Combat._die_override_persist = false
        State._on_pending_decision = nil
    end)

    it("activation still hands off when an on_unit_defeated handler throws", function()
        -- This is the regression that matches the user's live freeze: in
        -- TTS, some sub-step of Combat.process_defeat (a Bridge call,
        -- a HudCompat call, or an on_unit_defeated handler) throws and
        -- the retaliation callback chain dies. Events.fire (lua/events.lua:97)
        -- does NOT pcall-wrap handlers, so any throw bubbles all the way up
        -- through resolve_retaliation and silently strands the activation.
        --
        -- Contract: the bearer MUST end up removed from State.units,
        -- State.current_activation MUST be cleared, and the next player
        -- MUST be prompted to activate — regardless of whether any single
        -- handler or Bridge call inside process_defeat raises.
        make_unit("knight", "player1", {
            position = { 0, 1, 0 },
            health = 1,
            max_health = 12,
            attachments = { "Reaper's Edge" },
            stats = { acc = 5, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        make_unit("redcounter", "player2", {
            position = { 0.5, 1, 0 },
            health = 12,
            max_health = 12,
            skills = { { name = "Counterattack", level = 1 } },
            stats = { acc = 20, pow = "10/5", rng = 0, spd = 4, def = 3, hp = 12 },
        })
        make_unit("red2", "player2", {
            position = { 5, 1, 5 },
            health = 5,
            max_health = 5,
        })

        Engagement.update()

        -- Register a misbehaving on_unit_defeated handler that simulates
        -- a Bridge / HudCompat throw inside process_defeat.
        Events.on("on_unit_defeated", function(_data)
            error("simulated TTS-side throw inside on_unit_defeated handler")
        end, { source_id = "test_bad_handler", priority = 99 })

        Combat._die_override = 20
        Combat._die_override_persist = true

        Actions.begin_activation("knight")
        local decisions = {}
        State._on_pending_decision = function(d)
            table.insert(decisions, d)
        end

        Phases._action_attack("knight", "redcounter", "melee")

        assert.is_nil(State.units["knight"], "bearer must be removed even when defeat handler throws")
        assert.is_nil(State.current_activation, "current_activation must be cleared even when defeat handler throws")

        local saw_activate_prompt = false
        for _, d in ipairs(decisions) do
            if d.type == "action_select_unit" and d.player_key == "player2" then
                saw_activate_prompt = true
            end
        end
        assert.is_true(
            saw_activate_prompt,
            "engine froze: no next-player prompt after a throwing on_unit_defeated handler. "
                .. "Decisions seen: "
                .. tostring(#decisions)
        )

        Combat._die_override = nil
        Combat._die_override_persist = false
        State._on_pending_decision = nil
        Events.off("test_bad_handler")
    end)
end)
