-- S268 fix round (item 8): Deadly Bargain's bot plan, rule-driven correction only.
--
-- S266 made the Spirit PLAYED (it costs its echo; the slot offers only one the
-- seat can afford after the spell) and offered the unit slot 2 returns. The plan
-- still treated the Spirit as deployed free and named the dearest Spirit even
-- when the slot would not offer it. Fixture header copied from s102_bot_cards_spec.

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
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- unit, elite, 6 echo, 12 HP, ACC 2, DEF 12, melee 4/2
local BOAR = "Cursehost Boar" -- unit, basic, 2 echo, 6 HP, melee 3/1
local PENITENT = "Revalis Penitent" -- unit, elite, 5 echo, 9 HP, Decaying 2, no attack
local GREED = "Tragedy of Greed" -- unit, basic, 3 echo, a Spirit
local WRONGED = "Tragedy of the Wronged" -- unit, elite, 7 echo, a Spirit
local DB = "Deadly Bargain"
local TRIAL = "Trial of Stone"

local saved = {}
local SWITCHES = { "DEADLY_BARGAIN", "TRIAL_OF_STONE" }
local shipped = {}
for _, k in ipairs(SWITCHES) do
    shipped[k] = Bot.TUNE[k]
end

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
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.initiative = "player2"
    State.active_player = "player2"
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function castable_names(pk, uid)
    local out = {}
    for _, s in ipairs(Bot.castable_spells(pk, uid)) do
        out[s.card_name] = s
    end
    return out
end

local function tick_until(pred, n)
    for _ = 1, n or 60 do
        if pred() then
            return true
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return pred()
end

local function count(list, name)
    local n = 0
    for _, c in ipairs(list or {}) do
        if c == name then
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
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    Phases._pending_position_spell = nil
    Phases._move_continuation = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.round = 3
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 20
    State.players.player2.echo = 20
    State.players.player1.mastery = 15
    State.players.player2.mastery = 0
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bot.set_level("player2", "hard")
    if Bot._P then
        Bot._P.cache = nil
    end
    UI_Decision.hide()
    Combat._die_override = 15
    Combat._die_override_persist = true
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    for _, k in ipairs(SWITCHES) do
        Bot.TUNE[k] = shipped[k]
    end
    Bot.HARD.SEEKER_SPELLS[TRIAL] = false
    Bot.stop()
    Bot.TUNE_OFF = {}
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

---The bot's active Raider far away; `price` (a unit of `card`, `hp`) is the
---candidate; an enemy Raider stands engaged with it when `engaged`.
local function bargain_board(card, hp, engaged)
    card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
    card_unit("price", "player2", { 0, 1, 0 }, card, hp)
    if engaged then
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
    else
        card_unit("foe", "player1", { 16, 1, 16 }, RAIDER)
    end
    State.players.player2.hand = { DB }
    activate("me")
end

local function bargain_plan()
    local s = castable_names("player2", "me")[DB]
    return s and s.seeker_plan
end

describe("S268 deadly_bargain -- the plan follows the engine's Spirit slot (rule-driven only)", function()
    it("B1. it names only a Spirit the slot would offer: the dearest one it cannot afford is passed over", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED, WRONGED }
        -- 2 for the spell leaves 4: Tragedy of the Wronged (7) is not offered, Greed (3) is.
        State.players.player2.echo = 6
        local slot3 = Spells.DEFINITIONS[DB].target_slots[3]
        assert.is_false(slot3.card_filter(CARD_DB[WRONGED], WRONGED, {}, nil, "player2"), "fixture: not offered")
        assert.is_true(slot3.card_filter(CARD_DB[GREED], GREED, {}, nil, "player2"), "fixture: offered")
        local plan = bargain_plan()
        assert.is_not_nil(plan)
        assert.are.equal(GREED, plan.cards[3])
    end)

    it("B2. the Spirit is played at its echo: it adds nothing to the plan's value", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB }
        local without = bargain_plan()
        assert.is_not_nil(without, "fixture: the doomed Penitent clears the bar alone")
        State.players.player2.hand = { DB, WRONGED }
        local with = bargain_plan()
        assert.is_not_nil(with)
        assert.are.equal(without.value, with.value, "no free deploy any more")
    end)

    it("B3. the unit the cast returns can be the Spirit", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB }
        State.players.player2.discard = { GREED }
        local plan = bargain_plan()
        assert.is_not_nil(plan)
        assert.are.equal(GREED, plan.cards[2])
        assert.are.equal(GREED, plan.cards[3])
    end)

    it("B4. B3 through the seat's door: the returned Spirit is deployed and paid for", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB }
        State.players.player2.discard = { GREED }
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, DB) == 1
        end))
        local spirit = nil
        for id, u in pairs(State.units) do
            if u.card_name == GREED and u.owner == "player2" then
                spirit = id
            end
        end
        assert.is_not_nil(spirit, "the returned Spirit is on the board")
        assert.are.equal(15, State.players.player2.echo, "2 for the spell, 3 for the Spirit")
    end)

    it("B5. a Spirit arriving into the same fight (exposed) is declined: it would cost its echo for nothing", function()
        bargain_board(BOAR, 1, true)
        State.units.price.exhausted = true
        State.players.player1.mastery = 38
        State.players.player2.hand = { DB, GREED }
        local plan = bargain_plan()
        assert.is_not_nil(plan)
        assert.are.equal(false, plan.cards[3])
    end)
end)
