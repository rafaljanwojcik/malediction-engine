-- S81 (Stage 3 milestone 1, "Clash vs Bot"): the bot driven through the
-- engine's REAL prompts, headless -- a whole deploy turn and a whole
-- activation answered only by Bot.tick(), with nothing seeded but the board.
-- What this cannot show (the physical cards, the pool standees, the HUD) is
-- the session owner's live check.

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
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local SHIELDMAGE = "Akhenzan Shieldmage"

local said
local saved_print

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
    Phases._action_mode = nil
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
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

---Tick until `done()` or `n` ticks.
local function run(n, done)
    for _ = 1, n do
        if done() then
            return true
        end
        Bot.tick()
    end
    return done()
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot._attempts = {}
    Bot._stuck = {}
    Bot._watch = nil
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = saved_print
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

describe("S81 bot flow -- a whole activation through the real prompts", function()
    it("selects its unit, attacks the adjacent enemy, rolls its own die, and ends", function()
        State.current_phase = "action"
        State.initiative = "player1"
        State.bot_players = { player1 = true }
        card_unit("sm", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("rd", "player2", { 1.6, 1, 0 }, SHIELDMAGE)
        Engagement.update()
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        Phases._prompt_activate("player1")
        assert.are.equal("action_select_unit", State.pending_decision.type)
        local seen = {}
        local ok = run(40, function()
            local d = State.pending_decision
            if d then
                seen[d.type] = true
            end
            return State.units.sm.exhausted and State.current_activation == nil
        end)
        assert.is_true(ok, "the activation ran to its end")
        assert.is_true(seen.action_choose_action)
        assert.is_true(seen.die_roll, "the bot's attack asked for its die")
        assert.is_true(#(function()
            local out = {}
            for _, s in ipairs(said) do
                if s:find("rolls a virtual d20", 1, true) then
                    table.insert(out, s)
                end
            end
            return out
        end)() >= 1)
        for _, s in ipairs(said) do
            assert.is_nil(s:find("[Bot] stuck", 1, true), s)
            assert.is_nil(s:find("failed on", 1, true), s)
        end
    end)

    it("a lone unit far from the enemy moves toward it and ends", function()
        State.current_phase = "action"
        State.initiative = "player1"
        State.bot_players = { player1 = true }
        card_unit("sm", "player1", { -12, 1, -12 }, RAIDER)
        card_unit("rd", "player2", { 12, 1, 12 }, SHIELDMAGE)
        Engagement.update()
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = "player1"
        local before = Movement.to_inches(Movement.distance(State.units.sm.position, State.units.rd.position))
        Phases._prompt_activate("player1")
        local ok = run(40, function()
            return State.units.sm.exhausted and State.current_activation == nil
        end)
        assert.is_true(ok)
        local after = Movement.to_inches(Movement.distance(State.units.sm.position, State.units.rd.position))
        assert.is_true(after < before - 6, "two moves of SPD 6 closed the distance")
    end)
end)

describe("S81 bot flow -- a deploy turn through the real prompts", function()
    it("stages from its hand, places in its own zone, skips equip, and hands over", function()
        State.current_phase = "deploy"
        State.round = 1
        State.bot_players = { player2 = true }
        State.deployment_zone = { player1 = 4, player2 = 1 }
        State.players.player2.hand = { RAIDER, "Drown in Oblivion" }
        State.players.player2.echo = 10
        Phases.start_deploy_phase("player2")
        assert.are.equal("deploy_select", State.pending_decision.type)
        local ok = run(40, function()
            local d = State.pending_decision
            return d ~= nil and d.player_key == "player1"
        end)
        assert.is_true(ok, "the turn passed to the human")
        local mine = {}
        for uid, u in pairs(State.units) do
            if u.owner == "player2" then
                table.insert(mine, uid)
                assert.is_true(u.position[1] > 0 and u.position[3] > 0, "placed in zone 1")
            end
        end
        assert.are.equal(1, #mine, "the Raider was deployed")
        assert.are.equal(4, State.players.player2.echo, "6 echo spent")
        assert.are.same({ "Drown in Oblivion" }, State.players.player2.hand)
    end)
end)
