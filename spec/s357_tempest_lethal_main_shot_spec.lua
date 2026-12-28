-- S357 (step 13 fault M28, game 010 p1): Tempest Scepter made no path attacks when its main shot DEFEATED the target.
--
-- The card: "Whenever this unit performs a ranged attack, it resolves a free ranged attack against each unit through
-- which line of sight was traced." FAQ p31 (docs/decisions.md, TEMPEST SCEPTER): the extras trigger "after checking
-- if the target is valid"; owner: "the extras happen only if the main attack still happens". A main shot that kills
-- its target still happened, and its line of sight was still traced through the path units.
--
-- The fault: `Legacies._register_tempest_scepter`'s on_attack_resolved handler read the line's far end from
-- `State.units[data.target_id]`, and on_attack_resolved fires after the defeat removed that unit, so a lethal main
-- shot returned before scanning the line.
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local ARSONIST = "Sek'Takar, Scarred Arsonist" -- unique, ACC 3, RNG 8
local FILLER = "Valorous Command"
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
        State.players[pk].deck = { FILLER, FILLER, FILLER }
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
    end
    Combat._die_override = nil
    Combat._die_override_persist = false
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
    State.set_bot_driving(false)
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    State.remote_players = {}
    Flow._record = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._move_continuation = nil
    Phases._move_continuation_owns_handoff = nil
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

local function drive(limit)
    for _ = 1, limit or 40 do
        local pd = State.pending_decision
        if not pd or pd.type == "action_choose_action" or pd.type == "action_select_unit" then
            break
        end
        State.resolve_decision(nil)
    end
end

---Red's pb (Tempest Scepter) shoots Blue's en at 8" (health `en_health`); `mid` (Blue's) stands on the line at 4"
---and `off` (Blue's) stands 3" off the line, level with mid.
local function board(en_health)
    card_unit("pb", "player1", { 0, 1, 0 }, ARSONIST, BIG)
    card_unit("mid", "player2", { 4, 1, 0 }, RAIDER, BIG)
    card_unit("off", "player2", { 4, 1, 3 }, RAIDER, BIG)
    card_unit("en", "player2", { 8, 1, 0 }, RAIDER, en_health)
    local ok, why = EffectRegistry.equip_attachment("pb", "Tempest Scepter")
    assert(ok, tostring(why))
    activate("pb")
    assert.is_true(Combat.validate_ranged_attack("pb", "en").valid, "PRECONDITION: pb can shoot en")
end

local function shoot()
    local calls = { n = 0 }
    Actions.perform_attack("pb", "en", "ranged", function()
        calls.n = calls.n + 1
    end)
    return calls
end

describe("S357 M28 -- a lethal Tempest Scepter main shot still attacks the units on its line", function()
    it("TL1. the main shot defeats en: mid, on the line, is still attacked and damaged", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board(1)
        local calls = shoot()
        drive()
        assert.is_nil(State.units.en, "PRECONDITION: the main shot defeated en\n" .. chat())
        assert.is_true(State.units.mid.health < BIG, "mid, on the traced line, takes its path attack\n" .. chat())
        assert.are.equal(BIG, State.units.off.health, "off, beside the line, is not attacked")
        assert.are.equal(1, calls.n)
    end)

    it("TL2. the line is the one traced to en where en stood (its position at the shot), not a later one", function()
        -- en is lethal-shot; mid stands on the segment to en's position at the shot. A unit beyond en on the same
        -- bearing (12") is not on the segment and is not attacked.
        Combat._die_override = 19
        Combat._die_override_persist = true
        card_unit("beyond", "player2", { 12, 1, 0 }, RAIDER, BIG)
        board(1)
        shoot()
        drive()
        assert.is_nil(State.units.en)
        assert.is_true(State.units.mid.health < BIG, chat())
        assert.are.equal(BIG, State.units.beyond.health, "a unit past the target is not on the traced line")
    end)

    it("TL3. control: a non-lethal main shot attacks mid as before", function()
        Combat._die_override = 19
        Combat._die_override_persist = true
        board(BIG)
        shoot()
        drive()
        assert.is_not_nil(State.units.en)
        assert.is_true(State.units.mid.health < BIG, chat())
        assert.are.equal(BIG, State.units.off.health)
    end)
end)
