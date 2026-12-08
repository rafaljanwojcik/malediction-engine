-- S201 -- the bot and the agent with Nar'Tak Bluebane's Rushdown (Nar'Tak stage 4).
--
--   B1  Bot.SKILL_KINDS.Rushdown is "charge": never a skill-menu entry of its own; instead every menu charge of a
--       unit that can use Rushdown names it (`skill_name = "Rushdown"`), so the bot prefers Rushdown over a plain
--       charge (the same 2 AP and charge, a hit earns one more melee attack). A unit without it charges plainly.
--   B2  The bot, driving the seat, charges with Rushdown on a hit and answers the extra-attack prompt with its usual
--       attack choice (Bot.SPECIFIC.cleave_attack): it attacks.
--   B3  PP.SKILL_TAGS: Rushdown "brawler", Disruptor "none".
--   B4  The agent view: the menu's charge rows name Rushdown (label, text, the answer sent), no plain "skill Rushdown"
--       row; the extra-attack prompt lists its targets and says what the prompt is.
--
-- Every unit is a REAL CARD_DB row.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local NARTAK = "Nar'Tak Bluebane"
local RAIDER = "Boneclaw Raider" -- ACC 2, POW 4/2, DEF 12, HP 12, SPD 6

local PRISTINE_EVENTS = Events.snapshot()

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
end

local function card_unit(id, owner, pos, card_name, health, drop)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        if not (drop and drop[s.name]) then
            table.insert(skills, { name = s.name, level = s.level })
        end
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

local function order_for(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
end

local function activate_door(uid)
    order_for(uid)
    Phases._action_activate(State.units[uid].owner, uid)
    assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
end

---Nar'Tak as `N` of player2 at the origin, the Raider `E` of player1 out of melee reach ahead (worn down to 4, so
---the bot's charge kills it), engaged by the Raider ally `A`. `drop` leaves printed skills out (a Nar'Tak without
---Rushdown is the control: the same unit, the same evaluation, no skill).
local function board(drop)
    card_unit("N", "player2", { 0, 1, 0 }, NARTAK, nil, drop)
    card_unit("E", "player1", { 9, 1, 0 }, RAIDER, 4)
    card_unit("A", "player2", { 9, 1, 1.6 }, RAIDER)
    assert.is_true(Movement.validate_charge("N", "E").valid, "fixture: E can be charged")
end

local function charge_values(d)
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "charge" then
            out[#out + 1] = v
        end
    end
    return out
end

local function skill_answers(d, name)
    local n = 0
    for _, a in ipairs(Bot.decision_answers(d)) do
        local v = a.value
        if type(v) == "table" and v.action == "skill" and v.skill_name == name then
            n = n + 1
        end
    end
    return n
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
    Phases._charge_skill_armed = nil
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
    Phases._charge_skill_armed = nil
    Bot._skill_plan = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
end)

-- ===========================================================================
describe("S201 B1 -- the bot's menu charges with Rushdown", function()
    it("Rushdown is kind 'charge' in the bot's skill table", function()
        assert.are.equal("charge", Bot.SKILL_KINDS["Rushdown"])
    end)

    it("every menu charge of Nar'Tak names Rushdown; no plain skill entry", function()
        board()
        activate_door("N")
        local ch = charge_values(State.pending_decision)
        assert.is_true(#ch >= 1, "fixture: the bot offers a charge")
        for _, v in ipairs(ch) do
            assert.are.equal("Rushdown", v.skill_name)
        end
        assert.are.equal(0, skill_answers(State.pending_decision, "Rushdown"))
    end)

    it("with 1 AP left no charge is offered at all (control: the plain charge rows need 2 too)", function()
        board()
        activate_door("N")
        State.current_activation.ap = 1
        assert.are.equal(0, #charge_values(State.pending_decision))
    end)

    it("a unit without Rushdown charges plainly", function()
        board({ Rushdown = true })
        activate_door("N")
        local ch = charge_values(State.pending_decision)
        assert.is_true(#ch >= 1, "fixture: the bot offers a charge")
        for _, v in ipairs(ch) do
            assert.is_nil(v.skill_name)
        end
    end)
end)

-- ===========================================================================
describe("S201 B2 -- the bot answers the extra-attack prompt with its attack choice", function()
    it("the Rushdown prompt: Bot.choose attacks the enemy in reach", function()
        board()
        activate_door("N")
        Combat._die_override = 10
        Combat._die_override_persist = true
        local v = nil
        for _, cv in ipairs(charge_values(State.pending_decision)) do
            v = v or cv
        end
        assert.is_table(v, "fixture: the bot charges")
        -- E back to full health, so the charge's hit leaves it standing for the extra attack
        State.units.E.health = 12
        State.resolve_decision(v)
        if State.pending_decision and State.pending_decision.type == "action_charge_pick_target" then
            State.resolve_decision({ target_id = "E" })
        end
        local d = State.pending_decision
        assert.are.equal("cleave_attack", d and d.type)
        assert.are.equal("Rushdown", d.context.source)
        assert.are.same({ target_id = "E", attack_type = "melee" }, Bot.choose(d))
    end)
end)

-- ===========================================================================
describe("S201 B3 -- positional tags", function()
    it("Rushdown is a brawler's skill, Disruptor places nobody", function()
        assert.are.equal("brawler", Bot._PP.SKILL_TAGS["Rushdown"])
        assert.are.equal("none", Bot._PP.SKILL_TAGS["Disruptor"])
        assert.is_true(Bot._PP.card_roles(NARTAK).brawler ~= nil)
    end)
end)

-- ===========================================================================
describe("S201 B4 -- the agent view", function()
    it("the menu's charge rows name Rushdown; no plain 'skill Rushdown' row", function()
        board()
        activate_door("N")
        local AV = fresh_av()
        AV.C.me = "player2"
        local out = AV.options({ pk = "player2", decision = State.pending_decision })
        local charges, plain = 0, 0
        for _, o in ipairs(out or {}) do
            if o.kind == "charge" then
                charges = charges + 1
                assert.truthy(tostring(o.label):find("Rushdown", 1, true), o.label)
                assert.truthy(tostring(o.text):find("If it scores a hit", 1, true), tostring(o.text))
                local v = o.send
                if v == nil and o.i then
                    v = (AV.cur.list[o.i] or {}).value
                end
                assert.are.equal("Rushdown", v and v.skill_name, o.label)
            elseif o.kind == "skill" and o.skill == "Rushdown" then
                plain = plain + 1
            end
        end
        assert.are.equal(1, charges, "one charge row for E (the bot's and the engine's lists are one row)")
        assert.are.equal(0, plain)
    end)

    it("a charge the bot does not keep (E at full health, alone): the engine's charge row sends Rushdown", function()
        board()
        State.units.E.health = 12
        State.units.A = nil
        Engagement.update()
        activate_door("N")
        assert.are.equal(0, #charge_values(State.pending_decision), "fixture: the bot does not charge here")
        local AV = fresh_av()
        AV.C.me = "player2"
        local out = AV.options({ pk = "player2", decision = State.pending_decision })
        local rows = 0
        for _, o in ipairs(out or {}) do
            if o.kind == "charge" then
                rows = rows + 1
                assert.truthy(tostring(o.label):find("[Rushdown]", 1, true), o.label)
                assert.are.equal("Rushdown", o.send and o.send.skill_name, o.label)
            end
        end
        assert.are.equal(1, rows)
    end)

    it("a unit without Rushdown: the charge rows are plain (control)", function()
        board({ Rushdown = true })
        activate_door("N")
        local AV = fresh_av()
        AV.C.me = "player2"
        local out = AV.options({ pk = "player2", decision = State.pending_decision })
        local charges = 0
        for _, o in ipairs(out or {}) do
            if o.kind == "charge" then
                charges = charges + 1
                assert.is_nil(tostring(o.label):find("Rushdown", 1, true), o.label)
            end
        end
        assert.is_true(charges >= 1, "a charge row")
    end)

    it("the extra-attack prompt: the enemy as a target row and a line naming Rushdown", function()
        board()
        State.units.E.health = 12
        activate_door("N")
        Combat._die_override = 10
        Combat._die_override_persist = true
        State.resolve_decision({
            action = "charge",
            destination = {
                9 - 0.3 - Movement.base_radius_of(State.units.N) - Movement.base_radius_of(State.units.E),
                1,
                0,
            },
            skill_name = "Rushdown",
        })
        local d = State.pending_decision
        assert.are.equal("cleave_attack", d and d.type)
        local AV = fresh_av()
        AV.C.me = "player2"
        local out = AV.options({ pk = "player2", decision = d })
        local has_e, has_decline = false, false
        for _, o in ipairs(out or {}) do
            if o.target == AV.code("E") then
                has_e = true
            end
            if o.kind == "decline" or o.label == "decline" then
                has_decline = true
            end
        end
        assert.is_true(has_e, "the enemy is a row")
        assert.is_true(has_decline, "decline is a row")
        local info = AV.prompt_info({ pk = "player2", decision = d }, d, d.context)
        assert.truthy(tostring(info):find("RUSHDOWN", 1, true), tostring(info))
    end)
end)
