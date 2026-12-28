-- S358 (step 13 fault M45, game 016): Martyr's Blessing's heal carried no context, so the heal line named no cause
-- and read as the enemy's spell healing (it was printed amid a Liastrum Discharge).
--
-- `Templates`' on_defeat `aoe_heal` arm (Martyr's Blessing, the only user) called `Combat.recover_health(tid, 5)`
-- with no context, on both its arms (the queued async one and the sync fallback). Now it passes the shape the other
-- skill heals pass (Regeneration: `{ source = "skill", skill_name = ... }`) plus the dying bearer as
-- `source_unit_id`, which `Combat.recover_health` forwards to on_heal_amount and on_health_recovered (the game log's
-- cause, the agent view's heal source).
--
-- Every fixture unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, POW 4/2, HP 12
local HERALD = "Herald of Salvation" -- Martyr's Blessing 5 (allies within 3"), DEF 13
local FILLER = "Valorous Command"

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
    State.initiative = "player2"
    State.active_player = "player2"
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

---Every heal A gets: the on_health_recovered payload and the on_heal_amount payload.
local function heal_spy(uid)
    local seen = { recovered = {}, amount = {} }
    Events.on("on_health_recovered", function(p)
        if p.unit_id == uid then
            seen.recovered[#seen.recovered + 1] = p
        end
    end, { source_id = "spec:s358_spy", priority = 9 })
    Events.on("on_heal_amount", function(p)
        if p.unit_id == uid then
            seen.amount[#seen.amount + 1] = { source = p.source, skill_name = p.skill_name, by = p.source_unit_id }
        end
    end, { source_id = "spec:s358_spy", priority = 9 })
    return seen
end

---B (Red), a 1-health Herald of Salvation; A, its 2-health ally 2.5" away; E (Blue) is in melee with B.
local function board()
    card_unit("B", "player1", { 0, 1, 0 }, HERALD, 1)
    card_unit("A", "player1", { 2.5, 1, 0 }, RAIDER, 2)
    card_unit("E", "player2", { -1.6, 1, 0 }, RAIDER)
    assert.is_true(Movement.is_within("B", "A", 3), "PRECONDITION: A within 3 of B")
end

local function assert_named(seen)
    assert.are.equal(1, #seen.recovered, chat())
    local p = seen.recovered[1]
    assert.are.equal(5, p.amount)
    assert.are.equal("skill", p.source)
    assert.are.equal("Martyr's Blessing", p.skill_name)
    assert.are.equal("B", p.source_unit_id, "the dying bearer is the heal's source")
    assert.are.same({ source = "skill", skill_name = "Martyr's Blessing", by = "B" }, seen.amount[1])
end

describe("S358 M45 -- Martyr's Blessing's heal names its source", function()
    it("MH1. B defeated by an attack (the queued arm): A's heal carries the skill and its bearer", function()
        board()
        activate("E")
        Combat._die_override = 19
        Combat._die_override_persist = true
        local seen = heal_spy("A")
        Actions.perform_attack("E", "B", "melee", function() end)
        drive()
        assert.is_nil(State.units.B, "PRECONDITION: B defeated\n" .. chat())
        assert.are.equal(7, State.units.A.health, "2 + 5")
        assert_named(seen)
    end)

    it("MH2. a direct on_unit_defeated fire (the sync arm): the same context", function()
        board()
        local seen = heal_spy("A")
        Events.fire("on_unit_defeated", { unit_id = "B" })
        assert.are.equal(7, State.units.A.health, "2 + 5")
        assert_named(seen)
    end)
end)
