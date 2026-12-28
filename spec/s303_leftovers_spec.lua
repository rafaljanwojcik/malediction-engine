-- S303 (planeval10 leftovers, triage 9a): EXPOSURE names what an enemy's Pull or Knockback can do to a unit this
-- round: the unit moved by force to where other enemies can reach it. Every fixture unit is a REAL CARD_DB row.
-- Card and rules text relied on:
--   * Momentum Weaver: Pull 5, Knockback 5. Pull: "Whenever this unit scores a ranged hit, ... pull the defender up to
--     X inches" toward it (templates.lua _do_pull_prompt: the standoff base + base + 0.25"; Movement.force_pull);
--     Knockback: "Whenever this unit scores a hit, ... push the defender up to X inches" away (Movement.force_push).
--     Both stop at the first base or obstacle in the line (Movement.forced_move_stop, rules 14.5).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S303_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic, SPD 6, melee, hp 6
local WEAVER = "Momentum Weaver" -- elite, RNG 10, Pull 5, Knockback 5

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State.remote_players = {}
    State.relic_deck = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.current_activation = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

describe("S303 9a: EXPOSURE's tail for a pull or a push into other enemies' reach", function()
    before_each(fresh)
    after_each(teardown)

    it("9a. a Weaver's Pull 5 brings the unit into a Mashr's charge: the tail names the pull and the figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("w", "player2", { 0, 1, 9 }, WEAVER)
        card_unit("x", "player2", { 4, 1, 14 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local ex = AV.exposure("m")
        assert.truthy(ex and ex.now, "PRECONDITION: the Weaver can shoot it this round")
        for _, b in ipairs(ex.now.by) do
            assert.is_nil(b:find("^" .. AV.code("x")), "PRECONDITION: the Mashr cannot reach it where it stands")
        end
        assert.truthy(ex.forced, "a forced-movement tail: " .. tostring(ex.text))
        assert.truthy(ex.forced:find("COULD with Pull 5 from " .. AV.code("w"), 1, true), ex.forced)
        assert.truthy(ex.forced:find(AV.code("x") .. " melee", 1, true), ex.forced)
        assert.truthy(tostring(ex.text):find(ex.forced, 1, true), "said in the line: " .. tostring(ex.text))
        assert.are.same({ 0, 1, 0 }, State.units.m.position, "the unit is put back")
    end)

    it("9a control. no other enemy gains reach by it: no tail", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("w", "player2", { 0, 1, 9 }, WEAVER)
        card_unit("x", "player2", { 4, 1, 30 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local ex = AV.exposure("m")
        assert.truthy(ex and ex.now, "PRECONDITION")
        assert.is_nil(ex.forced, tostring(ex.forced))
    end)

    it("9a control. a melee attacker without Pull or Knockback: no tail", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("y", "player2", { 0, 1, 5 }, MASHR)
        card_unit("x", "player2", { 4, 1, 14 }, MASHR)
        Engagement.update()
        local AV = view("player1")
        local ex = AV.exposure("m")
        assert.truthy(ex and ex.now, "PRECONDITION")
        assert.is_nil(ex.forced, tostring(ex.forced))
    end)
end)
