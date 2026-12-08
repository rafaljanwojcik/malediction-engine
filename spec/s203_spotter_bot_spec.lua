-- S203 -- the bot and the agent with Hunter's Scenthound's Spotter (Nar'Tak stage 6).
--
--   B1  The bot's legal charges and shots come from the engine's doors (Bot.legal_actions:
--       Movement.charge_door_landing, Phases._get_valid_attack_targets), so a charge or a shot through a
--       screening unit is listed only while an allied Spotter is within 6" of the target. The enemy's Spotter
--       never helps.
--   B2  The bot's fire post (PP.fire_post) reads the same line-of-sight opts (Movement.los_opts_for): a post whose only
--       sight line crosses a unit counts with a covering Spotter.
--   B3  PP.SKILL_TAGS: Spotter "none"; the Scenthound still has a job tag (from its stats).
--   B4  The agent view: no unit is named as the blocker of a line the Spotter sees through
--       (AB.los_blockers_tail, AB.own_line_block_stop).
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local HOUND = "Hunter's Scenthound"
local ARCHER = "Deadeye Archer" -- RNG 8, Ranged Only
local RAIDER = "Boneclaw Raider" -- SPD 6

local PRISTINE_EVENTS = Events.snapshot()

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
end

local function card_unit(id, owner, pos, card_name)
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
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function begin(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Phases._action_activate(State.units[uid].owner, uid)
    assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
end

local function legal(uid, kind)
    local out = {}
    for _, a in ipairs(Bot.legal_actions(uid, { moves = false })) do
        if a.kind == kind then
            out[#out + 1] = a.target_id .. (a.attack_type and (":" .. a.attack_type) or "")
        end
    end
    table.sort(out)
    return out
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    APSkills.reset()
    Terrain.reset()
    State.round = 2
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.husks = {}
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player1"
    State._on_pending_decision = nil
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Phases._action_mode = nil
    Bot._skill_plan = nil
    Bot.eval_reset()
end)

after_each(function()
    State.set_bot_driving(false)
    State.pending_decision = nil
    State._decision_queue = {}
    State.current_activation = nil
    State.activation_spell_effects = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Bot._skill_plan = nil
    Movement.query_memo_close()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

-- ===========================================================================
describe("S203 B1 -- the bot's legal charges and shots", function()
    it("a charge through a screening unit is legal only with an allied Spotter near the target", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        begin("C")
        assert.are.same({ "S" }, legal("C", "charge"), "control: only the screen itself")
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        Bot.eval_reset()
        assert.are.same({ "S", "T" }, legal("C", "charge"))
    end)

    it("the enemy's Spotter does not open the charge", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        card_unit("H", "player2", { 7, 1, 4 }, HOUND)
        begin("C")
        assert.are.same({ "H", "S" }, legal("C", "charge"))
    end)

    it("a shot through a screening unit is legal only with an allied Spotter near the target", function()
        card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        begin("A")
        assert.are.same({ "S:ranged" }, legal("A", "attack"))
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        Bot.eval_reset()
        assert.are.same({ "S:ranged", "T:ranged" }, legal("A", "attack"))
    end)
end)

-- ===========================================================================
describe("S203 B2 -- the bot's fire post reads the engine's sight opts", function()
    it("a post whose sight line crosses a unit counts only with a covering Spotter", function()
        -- The Archer far off (out of range), the target T ringed by the Archer's OWN units (not targets): every
        -- post the planner tries has the ring on its line unless the Spotter lets it see past units.
        card_unit("A", "player1", { -12, 1, 0 }, ARCHER)
        card_unit("T", "player2", { 6, 1, 0 }, RAIDER)
        for k = 0, 7 do
            local a = k * math.pi / 4
            card_unit("W" .. k, "player1", { 6 + 1.7 * math.cos(a), 1, 1.7 * math.sin(a) }, RAIDER)
        end
        begin("A")
        local PP = Bot._PP
        local function post()
            Bot.eval_reset()
            local snap = PP.build_snapshot()
            local me = snap.by_uid["A"]
            local ok, g = pcall(PP.fire_post, "A", me, snap, State.units.A)
            assert.is_true(ok, tostring(g))
            return g
        end
        local without = post()
        card_unit("H", "player1", { 6, 1, 5 }, HOUND)
        local with = post()
        assert.are.equal("fire", with and with.id, "with the Spotter a fire post is found")
        assert.is_true(without == nil or without.id ~= "fire", "control: no fire post without it")
    end)
end)

-- ===========================================================================
describe("S203 B3 -- positional tags", function()
    it("Spotter places nobody; the Scenthound still has a job", function()
        assert.are.equal("none", Bot._PP.SKILL_TAGS["Spotter"])
        local roles = Bot._PP.card_roles(HOUND)
        local jobs = 0
        for _, k in ipairs({ "front", "striker", "brawler", "mobile", "shooter", "flanker", "claimer" }) do
            if roles[k] then
                jobs = jobs + 1
            end
        end
        assert.is_true(jobs > 0)
    end)
end)

-- ===========================================================================
describe("S203 B4 -- the agent view names no unit the Spotter sees past", function()
    it("AB.los_blockers_tail: the screen is named without the Spotter, nothing with it", function()
        card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        local AV = fresh_av()
        local before = AV.los_blockers_tail("A", "T")
        assert.truthy(before:find(AV.code("S"), 1, true), before)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        assert.are.equal("", AV.los_blockers_tail("A", "T"))
    end)

    it(
        "AB.own_line_block_stop: an own unit is not blamed for a line the Spotter sees past (a wall blocks it)",
        function()
            card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
            card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
            card_unit("S", "player1", { 3.5, 1, 0 }, RAIDER)
            local poly = { { 5.4, -3 }, { 5.6, -3 }, { 5.6, 3 }, { 5.4, 3 } }
            Terrain.register_terrain({
                guid = "w",
                card_name = "Wall",
                position = { 5.5, 0, 0 },
                footprint = Geometry.make_footprint({ poly }, { 5.5, 0 }, 0),
                regions = { { kind = "tall", polygon = poly } },
                skills = {},
            })
            local AV = fresh_av()
            local stop = AV.own_line_block_stop("A", "T", { 0, 1, 0 })
            assert.is_string(stop, "control: the own unit is named")
            card_unit("H", "player1", { 7, 1, 4 }, HOUND)
            assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason, "fixture: the wall")
            assert.is_nil(AV.own_line_block_stop("A", "T", { 0, 1, 0 }))
        end
    )
end)
