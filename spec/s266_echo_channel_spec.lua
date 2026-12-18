-- S266 fix 4 (triage #6): Echo of Sarstan plays a revealed CHANNEL in the
-- enemy's activation.
--
-- Card text: "If an ally would suffer damage from an attack, search your deck
-- for a basic or elite spell and reveal it. Add it to your hand. Shuffle your
-- deck. Play the revealed spell without spending echo."
-- OWNER RULING 2026-12-18: the revealed spell is played anyway, including a
-- channel during the enemy's activation. For this one source only; the rule
-- that channels are cast in your own activation stays for everything else.
-- Every unit and card is its REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite melee, RNG 0
local XBOW = "Citadel Crossbowman" -- basic, RNG 8
local DISCHARGE = "Liastrum Discharge" -- basic channel: 2 damage to an enemy
local COMMAND = "Valorous Command" -- basic channel: an ally that can attack performs an attack
local FILLER = "Healing Light"
local BIG = 40

local said
local real_print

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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
    State.round = 2
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].deck = { FILLER, FILLER }
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
    end
    Combat._die_override = 19
    Combat._die_override_persist = true
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Phases._prompt_action = function() end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State.remote_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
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
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    State.initiative = State.units[uid].owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function count(list, name)
    local k = 0
    for _, v in ipairs(list or {}) do
        if v == name then
            k = k + 1
        end
    end
    return k
end

---Answer every prompt with `answer(pd)` until nothing (or the action menu) is pending.
local function drive(answer)
    local seen = {}
    for _ = 1, 40 do
        local pd = State.pending_decision
        if not pd or pd.type == "action_choose_action" or pd.type == "action_select_unit" then
            break
        end
        seen[#seen + 1] = pd.type .. "@" .. tostring(pd.player_key)
        State.resolve_decision(answer(pd))
    end
    return seen
end

---Blue answers the damage window with Echo, picks `pick`, and (for a target
---picker) the first offered target; every other prompt passes.
local function echo_answers(pick, log)
    return function(pd)
        if pd.type == "swift_reaction" and pd.player_key == "player2" then
            local w = pd.context and pd.context.window_type
            if w == "damage_about_to_be_dealt" then
                log.offered = (log.offered or 0) + 1
                log.ap_at_window = State.current_activation and State.current_activation.ap
                return { card_name = "Echo of Sarstan" }
            end
            return nil
        end
        if pd.type == "echo_of_sarstan" then
            return { card_name = pick }
        end
        if pd.type == "action_select_spell_target" and pd.player_key == "player2" then
            log.target_asked = (log.target_asked or 0) + 1
            local vt = pd.context and pd.context.valid_targets or {}
            return { target_id = vt[1] and vt[1].unit_id }
        end
        return nil
    end
end

describe("S266 -- Echo of Sarstan: a revealed channel is played in the enemy's activation", function()
    it("E1. a targeted channel is cast free, targets chosen by the caster; the attack's damage still lands", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER, BIG)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, BIG)
        activate("x")
        State.players.player2.hand = { "Echo of Sarstan" }
        State.players.player2.deck = { DISCHARGE, FILLER }
        local ap_after = {}
        Events.on("on_spell_resolved", function(p)
            if p and p.card_name == DISCHARGE then
                ap_after.v = State.current_activation and State.current_activation.ap
                ap_after.unit = State.current_activation and State.current_activation.unit_id
            end
        end, { source_id = "spec:s266_echo" })
        local log = {}
        local calls = 0
        Actions.perform_attack("x", "d", "melee", function()
            calls = calls + 1
        end)
        local seen = drive(echo_answers(DISCHARGE, log))
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, log.offered, s)
        assert.are.equal(1, log.target_asked, "the caster chose the channel's target: " .. s)
        assert.are.equal(BIG - 2, State.units.x.health, "Liastrum Discharge dealt 2 to x: " .. s)
        assert.are.equal(1, count(State.players.player2.discard, DISCHARGE), "it was played: " .. s)
        assert.are.equal(0, count(State.players.player2.hand, DISCHARGE), s)
        assert.are.equal(17, State.players.player2.echo, "only Echo's own 3 echo: the channel is free")
        assert.is_true(State.units.d.health < BIG, "the attack's damage still resolved afterwards: " .. s)
        assert.are.equal(1, calls, s)
        assert.are.equal("x", State.current_activation and State.current_activation.unit_id, "x's activation")
        assert.are.equal("x", ap_after.unit, "cast inside x's activation")
        assert.are.equal(log.ap_at_window, ap_after.v, "a spell is not an activation action: x's AP untouched")
        assert.is_nil(State.current_activation._extra_channel_for, "the one-cast grant is gone")
        assert.is_nil(State.current_activation._free_next_spell, "the free flag is handed back")
    end)

    it("E2. a channel with no legal target stays in hand, and the log says so", function()
        -- Blue's only unit is the melee Raider d, shot from 6": nobody of Blue's
        -- can attack, so Valorous Command has no target.
        card_unit("x", "player1", { 0, 1, 0 }, XBOW, BIG)
        card_unit("d", "player2", { 6, 1, 0 }, RAIDER, BIG)
        activate("x")
        assert.is_true(Combat.validate_ranged_attack("x", "d").valid, "PRECONDITION: x can shoot d")
        State.players.player2.hand = { "Echo of Sarstan" }
        State.players.player2.deck = { COMMAND, FILLER }
        local log = {}
        local calls = 0
        Actions.perform_attack("x", "d", "ranged", function()
            calls = calls + 1
        end)
        local seen = drive(echo_answers(COMMAND, log))
        local s = table.concat(seen, ", ") .. "\n" .. chat()
        assert.are.equal(1, log.offered, s)
        assert.are.equal(1, count(State.players.player2.hand, COMMAND), "it stays in hand: " .. s)
        assert.are.equal(0, count(State.players.player2.discard, COMMAND), s)
        assert.is_truthy(chat():find(COMMAND .. " was not cast", 1, true) or chat():find("stays in hand", 1, true), s)
        assert.are.equal(17, State.players.player2.echo)
        assert.is_true(State.units.d.health < BIG, "the shot still lands: " .. s)
        assert.are.equal(1, calls, s)
        assert.is_nil(State.current_activation._extra_channel_for)
    end)

    it("E3. the grant is Echo's alone: a channel in hand is still refused in the enemy's activation", function()
        card_unit("x", "player1", { 0, 1, 0 }, RAIDER, BIG)
        card_unit("d", "player2", { 1.6, 1, 0 }, RAIDER, BIG)
        activate("x")
        State.players.player2.hand = { DISCHARGE }
        local check = Spells.can_play_spell("player2", DISCHARGE)
        assert.is_false(check.valid)
        assert.are.equal("not your unit's activation", check.reason)
    end)
end)
