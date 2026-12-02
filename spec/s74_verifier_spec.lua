-- S74 INDEPENDENT VERIFIER: cover gaps found by re-running wrong-value
-- mutations over the S74 diff on a fresh copy of the tree (scratchpad
-- s74/vmut.py; each example names the mutation it catches and quotes it).
--
-- Real CARD_DB rows and the real seat door (Phases._action_activate) where a
-- seat path reaches the claim. Examples marked SYNTHETIC drive a state no
-- seat path reaches today (a decision already holding the slot when the
-- Necrophage offer is raised, the bare sync arm, a direct listener call) --
-- they pin a guard the production arm never exercises.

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
require("effects.mystic_reverberation")
require("effects.necrophage")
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

local DEFILER = "Barrow Defiler"
local SHAMAN = "Spirit Shaman" -- Battle Cry 1, Heal 2
local MUQ = "Muq'Tovor, Bodybreaker" -- Regeneration 3, Rend 5
local THAUMITE = "Thaumite Mercenary"
local RAIDER = "Boneclaw Raider"
local PENITENT = "Revalis Penitent" -- Noxious Fumes 2: an enemy within 6" activates -> 2 damage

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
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
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

---Red's Defiler "bd", a Red ally "al" 2" away, a Blue Boneclaw "en" far off.
---Discards: Red {Muq'Tovor, Healing Light}, Blue {Spirit Shaman, Thaumite}.
local function board(opts)
    opts = opts or {}
    card_unit("bd", "player1", { 0, 1, 0 }, DEFILER)
    card_unit("al", "player1", { 2, 1, 0 }, RAIDER, 4)
    card_unit("en", "player2", { 20, 1, 20 }, RAIDER)
    State.players.player1.discard = opts.p1_discard or { MUQ, "Healing Light" }
    State.players.player2.discard = opts.p2_discard or { SHAMAN, THAUMITE }
    State.players.player1.banish = {}
    State.players.player2.banish = {}
    Engagement.update()
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
end

local function activate_door(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    Phases._action_activate(u.owner, uid)
end

local function entry_names()
    local out = {}
    for _, e in ipairs((State.pending_decision.context or {}).entries or {}) do
        table.insert(out, e.name)
    end
    return out
end

---Every raise (set + enqueue) during `fn`, by type.
local function raises_during(fn)
    local seen = {}
    local real_set = State.set_pending_decision
    local real_enqueue = State.enqueue_decision
    State.set_pending_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_set(entry, ...)
    end
    State.enqueue_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_enqueue(entry, ...)
    end
    local ok, err = pcall(fn)
    State.set_pending_decision = real_set
    State.enqueue_decision = real_enqueue
    assert(ok, err)
    return seen
end

local function has_value(list, v)
    for _, x in ipairs(list) do
        if x == v then
            return true
        end
    end
    return false
end

local real_banish_mirror = Bridge.move_card_from_discard_to_banish
local saved_print = nil

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    saved_print = _G.printToAll
    Bridge.move_card_from_discard_to_banish = function()
        return true
    end
end)

after_each(function()
    Bridge.move_card_from_discard_to_banish = real_banish_mirror
    _G.printToAll = saved_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.pending_decision = nil
    State.game_result = nil
    Flow._record = nil
    ResolutionStack.reset()
    _tts_mock.restore()
end)

---SYNTHETIC: a decision holding the slot, so the offer is QUEUED behind it.
local function block_slot()
    State.set_pending_decision({ type = "die_roll", player_key = "player2", callback = function() end })
    assert.are.equal("die_roll", pending_type(), "fixture: the slot is held")
end

---SYNTHETIC: Red's Defiler's activation is live (the bare sync arm, with no
---candidate so nothing is raised), then the discards are seeded and the slot
---held, and the seat-1 listener body runs on the sync arm: the offer queues.
local function queued_offer(p2_discard)
    board({ p1_discard = {}, p2_discard = {} })
    Actions.begin_activation("bd")
    assert.is_nil(State.pending_decision, "fixture: no candidate, nothing raised")
    assert.are.equal("bd", State.current_activation and State.current_activation.unit_id)
    State.players.player2.discard = p2_discard
    block_slot()
    Necrophage._on_activation_start("player1", { unit_id = "bd" })
    assert.are.equal("die_roll", pending_type(), "fixture: the offer queued behind the held slot")
    assert.are.equal(1, #State._decision_queue)
end

---Release the held slot: the queue promotes (revalidate runs here).
local function release_slot()
    State.resolve_decision(nil)
end

-- =========================================================================
describe("S74 VERIFIER -- Necrophage's physical banish", function()
    -- Mutation M11: `if not ok then` -> `if false then` (the throw branch of
    -- the Bridge mirror's pcall) stayed GREEN on the full suite.
    it("V1. a mirror that THROWS is contained: one warning names the card, the banish and the copy stand", function()
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        Bridge.move_card_from_discard_to_banish = function()
            error("table card gone (spec)")
        end
        board()
        activate_door("bd")
        State.resolve_decision({ card_name = Necrophage.key("player2", SHAMAN) })
        local warnings = {}
        for _, l in ipairs(lines) do
            if l:find("[Necrophage] the physical banish of " .. SHAMAN .. " failed", 1, true) then
                table.insert(warnings, l)
            end
        end
        assert.are.equal(1, #warnings, "lines: " .. table.concat(lines, " | "))
        assert.is_truthy(warnings[1]:find("table card gone", 1, true), "the error rides the line")
        assert.are.same({ SHAMAN }, State.players.player2.banish, "the logical banish stands")
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Heal"), "the copy still lands")
        assert.are.equal("action_choose_action", pending_type())
    end)
end)

-- =========================================================================
describe("S74 VERIFIER -- N9: no candidate is no trigger, for a HUMAN seat too", function()
    -- Mutation M23: the listener's `#Necrophage.candidates() == 0` early
    -- return -> `if false then` stayed GREEN: D3 reads only that no
    -- `necrophage` prompt is raised, and F1b only reads a BOT seat (which the
    -- bot test returns for anyway). A human seat's queued no-op is a captured
    -- section 14.4 trigger, so it forces a side-order prompt.
    it("V2. a human Defiler with every discard empty, beside a Blue Noxious Fumes: no side-order prompt", function()
        board({ p1_discard = {}, p2_discard = {} })
        card_unit("pen", "player2", { -4, 1, 0 }, PENITENT)
        Engagement.update()
        local seen = raises_during(function()
            activate_door("bd")
        end)
        assert.is_false(has_value(seen, "concurrent_trigger_side"), "raised: " .. table.concat(seen, ","))
        assert.is_false(has_value(seen, "necrophage"))
        assert.are.equal(12, State.units.bd.health, "fixture: the Fumes struck (14 - 2)")
        assert.are.equal("action_choose_action", pending_type())
    end)
end)

-- =========================================================================
describe("S74 VERIFIER -- N9: a QUEUED offer revalidates at promotion (SYNTHETIC)", function()
    -- Mutation M29: revalidate's `#entries == 0` -> `if false then` stayed
    -- GREEN (run() re-checks the candidates before the enqueue, which shadows
    -- it whenever the slot is free).
    it("V3. the last candidate leaves the discard while the offer waits: nothing is raised, the menu is", function()
        queued_offer({ SHAMAN })
        State.players.player2.discard = {}
        release_slot()
        assert.are_not.equal("necrophage", pending_type(), "an offer with nothing to pick was raised")
        assert.are.equal("action_choose_action", pending_type())
    end)

    -- Mutation M28: `entry.context.entries = entries` deleted stayed GREEN.
    it("V4. a candidate that reaches a discard while the offer waits is on the list it shows", function()
        queued_offer({ SHAMAN })
        table.insert(State.players.player1.discard, MUQ)
        release_slot()
        assert.are.equal("necrophage", pending_type())
        assert.are.same({ Necrophage.key("player1", MUQ), Necrophage.key("player2", SHAMAN) }, entry_names())
    end)

    -- Mutation M30: revalidate's `not activation_live()` check deleted stayed
    -- GREEN (the callback's own live check then declines the pick, but the
    -- seat is shown an offer for an activation that is over).
    it("V5. the activation ends while the offer waits: the offer is dropped, never shown", function()
        queued_offer({ SHAMAN })
        State.current_activation = nil
        release_slot()
        assert.are_not.equal("necrophage", pending_type(), "an offer for an ended activation was raised")
        assert.are.same({ SHAMAN }, State.players.player2.discard)
    end)
end)

-- =========================================================================
describe("S74 VERIFIER -- the bare sync arm's terminal (SYNTHETIC: harness / spec callers only)", function()
    -- Mutation M35: the finish()'s `Phases._handoff_if_activation_ended(pk)`
    -- test -> `if false then` stayed GREEN. With the activation over, the
    -- menu branch is skipped too, so nothing hands the seat on: a freeze.
    it("V6. the activation ends under the offer; the decline hands the seat on", function()
        board()
        Actions.begin_activation("bd")
        assert.are.equal("necrophage", pending_type())
        local handoffs = 0
        local real = Phases._action_after_activation
        Phases._action_after_activation = function(...)
            handoffs = handoffs + 1
            return real(...)
        end
        local ok, err = pcall(function()
            State.end_activation_if_active("bd")
            assert.is_nil(State.current_activation, "fixture: the activation is over")
            State.resolve_decision("decline")
        end)
        Phases._action_after_activation = real
        assert(ok, err)
        assert.are.equal(1, handoffs)
        assert.are.equal("action_select_unit", pending_type(), "the next activation is offered")
    end)

    -- Mutation M34: `if not thunk_arm and raise_returned and` -> `if not
    -- thunk_arm and` stayed GREEN. An offer answered INSIDE its own enqueue
    -- (the auto-resolver) was never raised, so its caller still owns the menu:
    -- the terminal must not raise one as well.
    it("V7. an offer answered inside its enqueue (auto-resolver) raises no menu of its own", function()
        board()
        local menus = 0
        local real = Phases._prompt_action
        Phases._prompt_action = function(...)
            menus = menus + 1
            return real(...)
        end
        State._decision_auto_resolver = function()
            return { card_name = Necrophage.key("player2", SHAMAN) }
        end
        local ok, err = pcall(Actions.begin_activation, "bd")
        State._decision_auto_resolver = nil
        Phases._prompt_action = real
        assert(ok, err)
        assert.are.equal(2, EffectRegistry.has_skill("bd", "Heal"), "fixture: the auto pick committed")
        assert.are.equal(0, menus)
    end)
end)

-- =========================================================================
describe("S74 VERIFIER -- the hand-unit reserve and Consume Carcass's warning", function()
    -- Mutation P11: `_hand_unit_reserve`'s `or card.card_type == "seeker"`
    -- dropped stayed GREEN. Both unit filters ADMIT a seeker card (card_type
    -- "seeker"), so the reserve must price one too -- a seeker's echo is 10.
    -- SYNTHETIC input: no measured seat path puts a seeker card in a hand.
    it("V8. the reserve of a seeker card is its echo cost, for both channels", function()
        local seeker = "Kar-Mamok"
        assert.are.equal("seeker", CARD_DB[seeker].card_type, "fixture drift")
        assert.are.equal(10, CARD_DB[seeker].echo_cost, "fixture drift")
        for _, spell in ipairs({ "Dimension Breach", "Answer the Call" }) do
            local reserve = Spells.DEFINITIONS[spell].echo_reserve
            assert.are.equal(10, reserve({ seeker, { 5, 1, 5 } }, "player1"), spell)
            assert.are.equal(3, reserve({ "Liastrum Accumulator", { 5, 1, 5 } }, "player1"), spell .. " (a unit)")
        end
    end)

    -- Mutation C06: the throw's text dropped from the Consume Carcass warning
    -- (`.. (ok_mv and "" or (": " .. tostring(moved)))` -> `.. ""`) stayed
    -- GREEN: CC3 reads only that a "[Consume Carcass]" line exists.
    it("V9. a THROWING table mirror: the Consume Carcass warning carries the error", function()
        card_unit("r1", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("ally", "player1", { 3, 1, 0 }, RAIDER, 2)
        card_unit("p2u", "player2", { -20, 1, -20 }, RAIDER)
        State.players.player1.echo = 10
        Engagement.update()
        Actions.begin_activation("r1")
        table.insert(State.players.player2.discard, RAIDER)
        table.insert(State.players.player1.hand, "Consume Carcass")
        Bridge.move_card_from_discard_to_banish = function()
            error("no such card on the table (spec)")
        end
        local lines = {}
        _G.printToAll = function(msg)
            table.insert(lines, tostring(msg))
        end
        local r = Spells.play_spell("player1", "Consume Carcass", { "player2", RAIDER, "ally" })
        assert.is_true(r and r.valid, tostring(r and r.reason))
        assert.are.same({ RAIDER }, State.players.player2.banish)
        local hit = nil
        for _, l in ipairs(lines) do
            if l:find("[Consume Carcass]", 1, true) then
                hit = l
            end
        end
        assert.is_string(hit, table.concat(lines, " | "))
        assert.is_truthy(hit:find("no such card on the table", 1, true), hit)
        assert.is_truthy(hit:find(RAIDER, 1, true), hit)
    end)
end)
