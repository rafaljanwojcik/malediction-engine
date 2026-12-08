-- S202 -- the bot and the agent with Anga Pummeler's Tremor (Nar'Tak stage 5).
--
--   B1  Bot.SKILL_KINDS.Tremor is "area": a skill-menu entry with no target, offered when it damages more enemy
--       health than own health and hits at least one enemy (Bot.tremor_gain). With the last AP, or with no attack to
--       make, it comes first; with 2 AP and an attack to make, the attack comes first (the push would carry the
--       enemy out of the Pummeler's reach) and Tremor is not offered.
--   B2  The damage-order prompt (Spells._damage_in_caster_order, context.order_pick): the bot lists every offered
--       unit, the enemies first, its own last.
--   B3  PP.SKILL_TAGS: Tremor "brawler"; Spotter "none".
--   B4  The agent view: the Tremor row names the units it would hit now; with none nearby it says it does nothing;
--       the order prompt says what it is, naming Tremor and its damage.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PUMMELER = "Anga Pummeler"
local RAIDER = "Boneclaw Raider" -- HP 12

local PRISTINE_EVENTS = Events.snapshot()

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate_door(uid)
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

---The activation's last AP, on the live activation and on the raised menu's context (the menu reads its own).
local function last_ap()
    State.current_activation.ap = 1
    State.pending_decision.context.ap = 1
end

local function answers(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        out[#out + 1] = a.value
    end
    return out
end

local function index_of_tremor(d)
    for i, v in ipairs(answers(d)) do
        if type(v) == "table" and v.action == "skill" and v.skill_name == "Tremor" then
            return i
        end
    end
    return nil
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
    State.round = 2
    State.current_phase = "action"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State.bot_players = {}
    State.initiative = "player1"
    State.active_player = "player2"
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
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

-- ===========================================================================
describe("S202 B1 -- the bot's menu and Tremor", function()
    it("Tremor is kind 'area' in the bot's skill table", function()
        assert.are.equal("area", Bot.SKILL_KINDS["Tremor"])
    end)

    it("two enemies nearby, the last AP: Tremor is the first answer", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player1", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        last_ap()
        assert.are.equal(1, index_of_tremor(State.pending_decision))
    end)

    it("2 AP and an attack to make: the attack first, Tremor not offered yet", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player1", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        assert.are.equal(2, State.current_activation.ap)
        local first = answers(State.pending_decision)[1]
        assert.are.equal("attack", type(first) == "table" and first.action or first)
        assert.is_nil(index_of_tremor(State.pending_decision))
    end)

    it("more own health than enemy health in the blast: not offered (control: the same board as enemies)", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        card_unit("A2", "player2", { 0, 1, -2.4 }, RAIDER)
        activate_door("P")
        last_ap()
        assert.is_nil(index_of_tremor(State.pending_decision))
        local g = Bot.tremor_gain("P", "player2")
        assert.are.same({ 2, 4, 1 }, { g.enemy, g.own, g.enemies })
        State.units.A2.owner = "player1"
        Bot.eval_reset()
        assert.are.equal(1, index_of_tremor(State.pending_decision))
    end)

    it("only own units nearby: not offered; nobody nearby: not offered", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER, 1)
        activate_door("P")
        last_ap()
        assert.is_nil(index_of_tremor(State.pending_decision))
        State.units.A1 = nil
        assert.is_nil(index_of_tremor(State.pending_decision))
    end)

    it("an enemy worn to 1 health counts 1, not the full 2", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER, 1)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        activate_door("P")
        local g = Bot.tremor_gain("P", "player2")
        assert.are.same({ 1, 2, 1 }, { g.enemy, g.own, g.enemies })
    end)
end)

-- ===========================================================================
describe("S202 B2 -- the bot's damage order", function()
    it("enemies first, its own unit last; every offered unit is listed", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        activate_door("P")
        State.resolve_decision({ action = "skill", skill_name = "Tremor" })
        local d = State.pending_decision
        assert.are.equal("action_select_spell_target", d and d.type)
        local got = {}
        for _, v in ipairs(answers(d)) do
            got[#got + 1] = type(v) == "table" and v.target_id or v
        end
        assert.are.same({ "E1", "A1" }, { got[1], got[2] }, table.concat(got, ","))
        State.resolve_decision(Bot.choose(d))
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        assert.are.equal(10, State.units.E1.health)
        assert.are.equal(10, State.units.A1.health)
    end)
end)

-- ===========================================================================
describe("S202 B3 -- positional tags", function()
    it("Tremor is a brawler's skill, Spotter places nobody; both units have a job", function()
        assert.are.equal("brawler", Bot._PP.SKILL_TAGS["Tremor"])
        assert.are.equal("none", Bot._PP.SKILL_TAGS["Spotter"])
        assert.is_true(Bot._PP.card_roles(PUMMELER).brawler ~= nil)
    end)
end)

-- ===========================================================================
describe("S202 B4 -- the agent view", function()
    local function tremor_row(AV)
        local out = AV.options({ pk = "player2", decision = State.pending_decision })
        for _, o in ipairs(out or {}) do
            if o.kind == "skill" and o.skill == "Tremor" then
                return o
            end
        end
        return nil
    end

    it("the Tremor row carries its text and names the units it hits now, own ones marked", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 2.3, 1, 0 }, RAIDER)
        card_unit("A1", "player2", { -2.3, 1, 0 }, RAIDER)
        activate_door("P")
        local AV = fresh_av()
        AV.C.me = "player2"
        local o = tremor_row(AV)
        assert.is_table(o, "a Tremor row")
        local t = tostring(o.text)
        assert.truthy(t:find("each other unit nearby", 1, true), t)
        assert.truthy(t:find("hits now:", 1, true), t)
        assert.truthy(t:find(AV.code("E1"), 1, true), t)
        assert.truthy(t:find(AV.code("A1") .. " (yours)", 1, true), t)
        assert.is_nil(o.why_not)
    end)

    it("nobody nearby: the row says it does nothing now", function()
        card_unit("P", "player2", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player1", { 6, 1, 0 }, RAIDER)
        activate_door("P")
        local AV = fresh_av()
        AV.C.me = "player2"
        local o = tremor_row(AV)
        assert.is_table(o)
        assert.are.equal(false, o.useful)
        assert.truthy(tostring(o.why_not):find("no other unit nearby", 1, true), tostring(o.why_not))
    end)

    it("the order prompt says what it is: Tremor's damage to every listed unit", function()
        local AV = fresh_av()
        local d = {
            type = "action_select_spell_target",
            player_key = "player2",
            context = {
                card_name = PUMMELER,
                prompt = "Tremor — choose the next unit to damage",
                valid_targets = {},
                mandatory = true,
                order_pick = { source = "Tremor", damage = 2 },
            },
        }
        local info = AV.prompt_info({ pk = "player2", kind = "decision", decision = d }, d, d.context, {})
        info = type(info) == "table" and table.concat(info, "\n") or tostring(info)
        assert.truthy(info:find("every listed unit takes 2 from Tremor", 1, true), info)
        assert.is_nil(info:find("played the spell", 1, true), info)
    end)
end)
