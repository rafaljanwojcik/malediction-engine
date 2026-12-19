-- S102: the bot plays two cards it used to hold forever (NORMAL and HARD;
-- Easy unchanged), each behind its own Bot.TUNE switch and Bot.tuned key.
--
--   deadly_bargain  Deadly Bargain banishes an own basic / elite ally that is
--                   lost anyway (Decaying at or under its level, or spent and
--                   engaged by a fresh enemy that kills it), denying the kill's
--                   mastery, deploying a Spirit (played at its echo since S266)
--                   and returning a unit card.
--   trial_of_stone  the S96 Trial of Stone plan, tightened: only a likely kill
--                   (no swing back), never the active unit with an attack of
--                   its own left, the swing back priced when the defender lives.
--
-- Each key off (Bot.TUNE_OFF[pk][key]) answers exactly as before. Every unit
-- and card is a REAL CARD_DB row; every cast runs the real resolver through
-- the engine's own prompts.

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
local UNCAGED = "Uncaged Experiment" -- unit, basic, 3 echo, 8 HP, melee 3/1
local BOAR = "Cursehost Boar" -- unit, basic, 2 echo, 6 HP, melee 3/1
local PENITENT = "Revalis Penitent" -- unit, elite, 5 echo, 9 HP, Decaying 2, no attack
local GREED = "Tragedy of Greed" -- unit, basic, 3 echo, a Spirit
local WRONGED = "Tragedy of the Wronged" -- unit, elite, 7 echo, a Spirit
local CUSTODIAN = "Brighthold Custodian" -- unit, basic, 5 echo (not a Spirit)
local KINSHIP = "Disgraced Kinship" -- unit, basic, 3 echo, 10 HP, Onslaught
local DEFILER = "Barrow Defiler" -- unit, UNIQUE (outside the card's basic / elite)
local RELIC = "Boots of Celerity" -- a real relic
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

-- ===========================================================================
-- Deadly Bargain
-- ===========================================================================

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

describe("S102 deadly_bargain -- the card and what a banish buys", function()
    it("the card text, its rank filter, and today's exclusion", function()
        local text = CARD_DB[DB].ability_text
        assert.is_truthy(text:find("Banish a basic or elite ally you own", 1, true))
        assert.is_truthy(text:find("return one unit from your discard to your hand", 1, true))
        assert.is_truthy(text:find("You may play one Spirit unit", 1, true))
        assert.are.equal("banishes an ally you own", Bot.spell_exclusion(DB))
        assert.is_true(EffectRegistry.card_has_subtype(CARD_DB[GREED], "Spirit"), "fixture: a real Spirit")
        assert.is_false(EffectRegistry.card_has_subtype(CARD_DB[CUSTODIAN], "Spirit"), "fixture: not a Spirit")
        assert.are.equal("unique", CARD_DB[DEFILER].rank)
    end)
end)

describe("S102 deadly_bargain -- the price is a unit lost anyway", function()
    it("a Decaying Penitent at or under its Decaying level: cast, the Spirit and the discard unit planned", function()
        bargain_board(PENITENT, 2, false)
        State.players.player2.hand = { DB, GREED, WRONGED, CUSTODIAN }
        State.players.player2.discard = { UNCAGED, CUSTODIAN, BOAR }
        local plan = bargain_plan()
        assert.is_not_nil(plan)
        assert.are.same({ "price" }, plan.picks)
        assert.are.equal(WRONGED, plan.cards[3], "the costliest Spirit in hand")
        assert.are.equal(CUSTODIAN, plan.cards[2], "the costliest unit card in the discard")
    end)

    it("the Decaying bar: 3 health over Decaying 2 is not doomed (no other reason) -> no cast", function()
        bargain_board(PENITENT, 3, false)
        State.players.player2.hand = { DB, GREED }
        assert.is_nil(bargain_plan())
        State.units.price.health = 2
        assert.is_not_nil(bargain_plan())
    end)

    it("spent and engaged by a fresh enemy that kills it: cast; nothing to return -> both card slots skip", function()
        bargain_board(UNCAGED, 2, true)
        State.units.price.exhausted = true
        local plan = bargain_plan()
        assert.is_not_nil(plan, "the denied kill alone (3 echo + threat) clears BARGAIN_MIN")
        assert.are.equal(false, plan.cards[2])
        assert.are.equal(false, plan.cards[3])
    end)

    it("not spent (it still activates): no cast", function()
        bargain_board(UNCAGED, 2, true)
        assert.is_nil(bargain_plan())
    end)

    it("the killer already activated (exhausted): no cast", function()
        bargain_board(UNCAGED, 2, true)
        State.units.price.exhausted = true
        State.units.foe.exhausted = true
        assert.is_nil(bargain_plan())
    end)

    it("healthy (the fresh enemy is unlikely to kill it): no cast, however much the banish would buy", function()
        bargain_board(UNCAGED, nil, true)
        State.units.price.exhausted = true
        State.players.player2.hand = { DB, WRONGED }
        State.players.player2.discard = { CUSTODIAN }
        local p = Bot.attacks_p_kill("foe", "price", "melee", 2) or 0
        assert.is_true(p > 0 and p < Bot.TUNE.BARGAIN_DOOM_P, "fixture: " .. tostring(p))
        assert.is_nil(bargain_plan())
    end)

    it("the doom bar is TUNE.BARGAIN_DOOM_P itself", function()
        bargain_board(UNCAGED, 4, true)
        State.units.price.exhausted = true
        local doom = Bot._M7.bargain_doom("price")
        assert.is_true(doom > 0 and doom < 1, "fixture: " .. tostring(doom))
        Bot.TUNE.BARGAIN_DOOM_P = doom
        finally(function()
            Bot.TUNE.BARGAIN_DOOM_P = 0.75
        end)
        assert.is_not_nil(bargain_plan())
        Bot.TUNE.BARGAIN_DOOM_P = doom + 1e-9
        assert.is_nil(bargain_plan())
    end)

    it("the active unit with AP left is not spent; at 0 AP it is", function()
        card_unit("me", "player2", { 0, 1, 0 }, UNCAGED, 2)
        card_unit("foe", "player1", { 1.6, 1, 0 }, RAIDER)
        State.players.player2.hand = { DB }
        activate("me")
        assert.is_nil(castable_names("player2", "me")[DB])
        State.current_activation.ap = 0
        local s = castable_names("player2", "me")[DB]
        assert.is_not_nil(s)
        assert.are.same({ "me" }, s.seeker_plan.picks)
        -- Last Wail's spirit (the active unit of that sub-activation) is
        -- borrowed: never the price.
        Legacies._last_wail_active = true
        finally(function()
            Legacies._last_wail_active = false
        end)
        assert.is_nil(castable_names("player2", "me")[DB])
    end)

    it("equal costs: the card first by name (Kinship before Uncaged, both 3 echo)", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.discard = { UNCAGED, KINSHIP, BOAR }
        assert.are.equal(KINSHIP, bargain_plan().cards[2])
    end)

    it("below BARGAIN_MIN (a 2-echo Boar, nothing to gain) no cast; a Spirit in hand makes it worth it", function()
        bargain_board(BOAR, 1, true)
        State.units.price.exhausted = true
        assert.is_true(Bot.kill_value("price", "player1") < Bot.TUNE.BARGAIN_MIN, "fixture")
        assert.is_nil(bargain_plan())
        -- Fix round (finding 6): a Spirit that would arrive into the same
        -- fight is worth nothing, so it does not tip this one ...
        State.players.player2.hand = { DB, GREED }
        assert.is_nil(bargain_plan())
        -- ... while a death that would win the opponent the game clears the
        -- bar alone. S268: the Spirit is played at its echo (S266 owner
        -- ruling), and one that arrives into the same fight is worth less than
        -- that echo, so the Spirit slot is declined.
        State.players.player1.mastery = 38
        assert.are.equal(false, bargain_plan().cards[3])
    end)

    it("a death that would win the opponent the game is the best price (a banish pays no mastery)", function()
        bargain_board(BOAR, 1, true)
        State.units.price.exhausted = true
        State.players.player1.mastery = 38
        assert.is_true(Bot.kill_value("price", "player1") >= Bot.KILL_WIN_BONUS, "fixture")
        assert.is_not_nil(bargain_plan())
    end)

    it("never a relic carrier, never a unique (the card's own rank filter)", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED }
        table.insert(State.units.price.attachments, RELIC)
        assert.are.equal("relic", CARD_DB[RELIC].card_type)
        assert.is_nil(bargain_plan(), "carrier")
        State.units.price.attachments = {}
        assert.is_not_nil(bargain_plan())
        State.units.price = nil
        card_unit("price", "player2", { 0, 1, 0 }, DEFILER, 1)
        State.units.price.exhausted = true
        card_unit("foe2", "player1", { 0, 1, 1.9 }, RAIDER)
        Engagement.update()
        assert.is_true(Bot._M7.bargain_doom("price") >= Bot.TUNE.BARGAIN_DOOM_P, "fixture: doomed")
        assert.is_nil(bargain_plan(), "unique")
    end)

    it("never a borrowed unit (the opponent's, under Entrap the Mind)", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED }
        State.units.price._entrapped_true_owner = "player1"
        assert.is_nil(bargain_plan())
    end)
end)

describe("S102 deadly_bargain -- levels, the key and the spare status", function()
    it("Normal casts it too; Easy, the key off and the switch off do not (today)", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED }
        assert.is_not_nil(bargain_plan(), "Hard")
        Bot.set_level("player2", "normal")
        assert.is_not_nil(bargain_plan(), "Normal")
        Bot.set_level("player2", "easy")
        assert.is_nil(bargain_plan(), "Easy")
        Bot.set_level("player2", "normal")
        Bot.TUNE_OFF.player2 = { deadly_bargain = true }
        assert.is_nil(bargain_plan(), "Normal, key off")
        Bot.set_level("player2", "hard")
        assert.is_nil(bargain_plan(), "Hard, key off")
        Bot.TUNE_OFF.player2 = nil
        Bot.TUNE.DEADLY_BARGAIN = false
        assert.is_nil(bargain_plan(), "switch off")
    end)

    it("its spare status flips with the key, at Normal and Hard; Easy keeps it spare", function()
        assert.is_false(Bot.dead_for("player2", DB), "Hard")
        Bot.TUNE_OFF.player2 = { deadly_bargain = true }
        assert.is_true(Bot.dead_for("player2", DB), "Hard, key off: spare, as today")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "normal")
        assert.is_false(Bot.dead_for("player2", DB), "Normal")
        Bot.TUNE_OFF.player2 = { deadly_bargain = true }
        assert.is_true(Bot.dead_for("player2", DB), "Normal, key off")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "easy")
        assert.is_true(Bot.dead_for("player2", DB), "Easy")
        assert.is_true(Bot.m6_dead_spell(DB), "the level-free predicate is untouched")
    end)

    it("the whole cast through the seat's door: banished, the unit returned, the Spirit deployed in place", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED }
        State.players.player2.discard = { CUSTODIAN }
        local before_mastery = State.players.player1.mastery
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, DB) == 1
        end))
        tick_until(function()
            return State.pending_decision ~= nil and State.pending_decision.type == "action_choose_action"
        end)
        assert.is_nil(State.units.price, "the Penitent is off the board")
        assert.are.equal(1, count(State.players.player2.banish, PENITENT), "banished, not defeated")
        assert.are.equal(before_mastery, State.players.player1.mastery, "no mastery for a banish")
        assert.are.equal(1, count(State.players.player2.hand, CUSTODIAN), "the discard unit came back")
        assert.are.equal(0, count(State.players.player2.hand, GREED), "the Spirit left the hand")
        local spirit = nil
        for id, u in pairs(State.units) do
            if u.card_name == GREED and u.owner == "player2" then
                spirit = id
            end
        end
        assert.is_not_nil(spirit, "the Spirit is on the board")
        -- S266 (owner ruling 2026-12-18, R-17): the Spirit is PLAYED, so it costs
        -- its echo -- 2 for Deadly Bargain, 3 for Tragedy of Greed.
        assert.are.equal(15, State.players.player2.echo, "2 echo for the spell, 3 for the Spirit")
    end)

    it("a Seeker card offered in either card slot is declined (the plan names unit cards only)", function()
        local GRIZA = "Griza, Lingering Wound"
        assert.are.equal("seeker", CARD_DB[GRIZA].card_type)
        assert.is_true(EffectRegistry.card_has_subtype(CARD_DB[GRIZA], "Spirit"), "fixture: slot 3 offers it")
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GRIZA }
        State.players.player2.discard = { GRIZA }
        local plan = bargain_plan()
        assert.are.equal(false, plan.cards[2])
        assert.are.equal(false, plan.cards[3])
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, DB) == 1
        end))
        assert.is_nil(State.units.price, "banished")
        assert.are.equal(1, count(State.players.player2.discard, GRIZA), "slot 2 declined")
        assert.are.equal(1, count(State.players.player2.hand, GRIZA), "slot 3 declined")
        for _, u in pairs(State.units) do
            assert.are_not.equal(GRIZA, u.card_name, "no Seeker deployed in its place")
        end
    end)

    it("the whole cast with nothing to return or deploy: both card slots skip cleanly", function()
        bargain_board(UNCAGED, 2, true)
        State.units.price.exhausted = true
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, DB) == 1
        end))
        assert.is_nil(State.units.price)
        assert.are.equal(1, count(State.players.player2.banish, UNCAGED))
        assert.are.equal(15, State.players.player1.mastery, "the kill was denied")
    end)
end)

-- ===========================================================================
-- Trial of Stone
-- ===========================================================================

local function trial_board(foe_hp)
    card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
    card_unit("ally", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("foe", "player1", { 1.6, 1, 0 }, UNCAGED, foe_hp)
    State.players.player2.hand = { TRIAL }
    State.players.player2.deck = { BOAR, BOAR }
    activate("me")
end

local function trial_plan()
    local s = castable_names("player2", "me")[TRIAL]
    return s and s.seeker_plan
end

describe("S102 trial_of_stone -- the tightened plan", function()
    it("the card: a melee attack, THEN the defender swings back", function()
        local text = CARD_DB[TRIAL].ability_text
        assert.is_truthy(text:find("An ally performs a melee attack. Then the defender performs", 1, true))
        assert.are.equal("the ally is attacked back", Bot.spell_exclusion(TRIAL))
    end)

    it("a likely kill: cast on the pair; the kill lands, nothing swings back, the caster draws", function()
        trial_board(2)
        local _, p = Bot._H.plain("ally", "foe", "melee", 1)
        assert.is_true(p >= Bot.TUNE.TRIAL_KILL_P, "fixture: " .. tostring(p))
        local plan = trial_plan()
        assert.is_not_nil(plan)
        assert.are.same({ "ally", "foe" }, plan.picks)
        local hand = #State.players.player2.hand
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, TRIAL) == 1
        end))
        local f = State.units.foe
        assert.is_true(f == nil or f.health <= 0, "the defender died")
        assert.are.equal(12, State.units.ally.health, "no swing back")
        assert.are.equal(hand, #State.players.player2.hand, "Trial left the hand, the draw came in")
    end)

    it("no likely kill: no cast -- where the S96 plan (old switch on, key off) cast it", function()
        trial_board(4)
        local _, p = Bot._H.plain("ally", "foe", "melee", 1)
        assert.is_true(p < Bot.TUNE.TRIAL_KILL_P, "fixture: " .. tostring(p))
        assert.is_nil(trial_plan())
        Bot.HARD.SEEKER_SPELLS[TRIAL] = true
        Bot.TUNE_OFF.player2 = { trial_of_stone = true }
        assert.is_not_nil(trial_plan(), "the S96 plan casts this one")
    end)

    it("the kill bar is TRIAL_KILL_P itself", function()
        trial_board(2)
        local _, p = Bot._H.plain("ally", "foe", "melee", 1)
        Bot.TUNE.TRIAL_KILL_P = p
        finally(function()
            Bot.TUNE.TRIAL_KILL_P = 0.75
        end)
        assert.is_not_nil(trial_plan())
        Bot.TUNE.TRIAL_KILL_P = p + 1e-9
        assert.is_nil(trial_plan())
    end)

    it("the active unit with an attack of its own left is not the ally; with its AP spent it is", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 1.6, 1, 0 }, UNCAGED, 2)
        State.players.player2.hand = { TRIAL }
        State.players.player2.deck = { BOAR } -- (fix round: the kill's draw is paid, M7.deck_safe)
        activate("me")
        assert.is_nil(castable_names("player2", "me")[TRIAL], "its own attack does the same, for no echo")
        State.current_activation.ap = 0
        assert.are.same({ "me", "foe" }, castable_names("player2", "me")[TRIAL].seeker_plan.picks)
        Legacies._last_wail_active = true -- Last Wail's spirit: borrowed, never the ally
        finally(function()
            Legacies._last_wail_active = false
        end)
        assert.is_nil(castable_names("player2", "me")[TRIAL])
    end)

    it("the swing back is priced: a defender that survives and hurts comes off the value", function()
        trial_board(2)
        local H = Bot._H
        local v, p = H.plain("ally", "foe", "melee", 1)
        local back = Bot.attack_profile("foe", "ally", "melee")
        local net = v - (1 - p) * H.value("foe", "ally", back.p_kill, back.e_dealt)
        -- Fix round (finding 4): the bar is Bot.TUNE's (Normal and Hard share it).
        Bot.TUNE.TRIAL_MIN, v = net, Bot.TUNE.TRIAL_MIN
        finally(function()
            Bot.TUNE.TRIAL_MIN = v
        end)
        assert.is_not_nil(trial_plan(), "at the net value itself")
        Bot.TUNE.TRIAL_MIN = net + 1e-6
        assert.is_nil(trial_plan(), "the net, not the ally's score alone")
    end)

    it("a fragile ally is never sent, even on a sure kill (a ward it cannot see keeps the defender up)", function()
        trial_board(1)
        State.units.ally.health = 2
        local _, p = Bot._H.plain("ally", "foe", "melee", 1)
        local back = Bot.attack_profile("foe", "ally", "melee")
        assert.is_true(p >= 0.99, "fixture: a sure kill")
        assert.is_true(back.p_kill >= Bot.TUNE.TRIAL_RISK_P, "fixture: the swing back would kill it")
        assert.is_nil(trial_plan())
        State.units.ally.health = 12
        Bot.eval_reset() -- (the profiles are per decision)
        assert.is_not_nil(trial_plan())
    end)

    it("never the Seeker as the ally", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("kar", "player2", { 0, 1, 0 }, "Kar-Mamok")
        card_unit("foe", "player1", { 2.2, 1, 0 }, UNCAGED, 1)
        State.players.player2.hand = { TRIAL }
        activate("me")
        assert.is_true(Combat.validate_melee_attack("kar", "foe").valid, "fixture: in reach")
        assert.is_nil(trial_plan())
    end)

    it("Normal casts it too; Easy, the key off and the switch off do not (today)", function()
        trial_board(2)
        assert.is_not_nil(trial_plan(), "Hard")
        Bot.set_level("player2", "normal")
        assert.is_not_nil(trial_plan(), "Normal")
        Bot.set_level("player2", "easy")
        assert.is_nil(trial_plan(), "Easy")
        Bot.set_level("player2", "normal")
        Bot.TUNE_OFF.player2 = { trial_of_stone = true }
        assert.is_nil(trial_plan(), "Normal, key off")
        Bot.set_level("player2", "hard")
        assert.is_nil(trial_plan(), "Hard, key off (the S96 switch ships off)")
        Bot.TUNE_OFF.player2 = nil
        Bot.TUNE.TRIAL_OF_STONE = false
        assert.is_nil(trial_plan(), "switch off")
    end)

    it("its spare status flips with the key, at Normal and Hard; Easy keeps it spare", function()
        assert.is_false(Bot.dead_for("player2", TRIAL), "Hard")
        Bot.TUNE_OFF.player2 = { trial_of_stone = true }
        assert.is_true(Bot.dead_for("player2", TRIAL), "Hard, key off: spare, as today")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "normal")
        assert.is_false(Bot.dead_for("player2", TRIAL), "Normal")
        Bot.TUNE_OFF.player2 = { trial_of_stone = true }
        assert.is_true(Bot.dead_for("player2", TRIAL), "Normal, key off")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "easy")
        assert.is_true(Bot.dead_for("player2", TRIAL), "Easy")
    end)
end)

-- ===========================================================================
-- Echo of Sarstan
-- ===========================================================================

local ECHO = "Echo of Sarstan"
local SOMBER = "Somber Surrender"
local WARD = "Ward of Valcaris"

local function activate_human(uid)
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

---Drive every bot-seat prompt through the bot's own driver (Bot.tick: the
---answers' `before` hooks arm the plans, as in play); the types seen.
local function drive_bot(max)
    local seen, last = {}, nil
    for _ = 1, max or 60 do
        local d = State.pending_decision
        if not d or d.player_key ~= "player2" then
            break
        end
        if d ~= last then
            table.insert(seen, d.type)
            last = d
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return seen
end

---The human's Raider swings at the bot's wounded Disgraced Kinship (3 of 10
---health: the 4-damage hit kills it); the bot's Boar (6) stands apart. (Not
---the Custodian: its Distract would turn the hit into a graze.)
local function echo_board(deck)
    card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
    card_unit("D", "player2", { 1.6, 1, 0 }, KINSHIP, 3)
    card_unit("B", "player2", { 8, 1, 8 }, BOAR)
    State.players.player2.hand = { ECHO }
    State.players.player2.deck = deck or { SOMBER, BOAR }
    activate_human("A")
end

---The bot's reaction to the damage window of A's hit on D (`amount`).
---(Spells.can_play_spell is stubbed valid here, as the S100 verdicts do: a
---reaction-only swift is castable only while its window is really open;
---the full drive below runs the real window.)
local function echo_verdict(amount, source)
    local real = Spells.can_play_spell
    Spells.can_play_spell = function()
        return { valid = true }
    end
    local ok, a = pcall(Bot.reaction_answers, {
        type = "swift_reaction",
        player_key = "player2",
        context = {
            window_type = "damage_about_to_be_dealt",
            trigger_context = {
                source = source or "attack",
                source_unit_id = "A",
                target_id = "D",
                amount = amount or 4,
            },
            available_swifts = { ECHO },
        },
    })
    Spells.can_play_spell = real
    assert(ok, a)
    return a[1]
end

describe("S102 echo_of_sarstan -- the reaction, only to save a unit", function()
    before_each(function()
        Bot._running = true
        stub(SpellsSwift, "bot_reaction_chooser", function(pk, ctx)
            return Bot.reaction_choice(pk, ctx)
        end)
        Bot._M7.echo_pending = nil
    end)
    after_each(function()
        Bot._running = false
        Bot._M7.echo_pending = nil
    end)

    it("the card, its window, and the fetchable list from the real deck", function()
        assert.is_truthy(CARD_DB[ECHO].ability_text:find("search your deck for a basic or elite spell", 1, true))
        assert.are.equal("damage_about_to_be_dealt", Spells.DEFINITIONS[ECHO].timing.window)
        State.players.player2.deck =
            { SOMBER, "Dilemma of Fate", "Deadly Bargain", "Pact of Demise", WARD, SOMBER, "Shield of Andravos" }
        assert.are.equal("unique", CARD_DB["Shield of Andravos"].rank, "fixture: a unique ward")
        -- Dilemma / Deadly Bargain: channels (refused mid-attack); Pact and
        -- the Shield: unique (outside the search).
        assert.are.same({ SOMBER, WARD }, Bot._M7.echo_fetchable("player2"))
    end)

    it("a lethal hit, Somber Surrender in the deck: Echo, the fetch, and the whole save through the prompts", function()
        echo_board()
        assert.are.equal(ECHO, echo_verdict(4).value.card_name)
        local done = { calls = 0 }
        Actions.perform_attack("A", "D", "melee", function(r)
            done.calls = done.calls + 1
            done.result = r
        end)
        local seen = drive_bot()
        assert.are.same({
            "echo_of_sarstan",
            "action_select_spell_target",
            "action_select_spell_target",
            "action_select_spell_slot_number",
        }, seen)
        assert.are.equal(1, done.calls, "the attack completed")
        assert.is_not_nil(State.units.D, "the Kinship lived")
        assert.are.equal(1, State.units.D.health, "3 + 2 healed - 4")
        assert.are.equal(4, State.units.B.health, "the donor paid the 2")
        assert.are.equal(17, State.players.player2.echo, "3 for Echo, Somber free")
        assert.are.equal(1, count(State.players.player2.discard, SOMBER))
        assert.are.equal(1, count(State.players.player2.discard, ECHO))
    end)

    it("a ward in the deck is fetched first and lands on the defender", function()
        echo_board({ SOMBER, WARD })
        local a = echo_verdict(4)
        a.before()
        assert.are.equal(WARD, Bot._M7.echo_pending.card)
        assert.are.equal("D", Bot._M7.echo_pending.nested.point_plan.unit_pick)
    end)

    it("a ward that does not save (it prevents too little) is passed over for Somber", function()
        echo_board({ SOMBER, WARD })
        -- A pricier defender (a Raider at 3) and a donor that can give 6.
        State.units.D, State.units.B = nil, nil
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER, 3)
        card_unit("B", "player2", { 8, 1, 8 }, UNCAGED)
        local prevention = Spells.DEFINITIONS[WARD].prevention_amount
        assert.are.equal(5, prevention, "fixture: the card's own prevention")
        local a = echo_verdict(3 + prevention)
        assert.is_not_nil(a)
        a.before()
        assert.are.equal(SOMBER, Bot._M7.echo_pending.card, "the ward leaves a lethal hit")
    end)

    it("the ward path through the prompts: fetched, aimed at the defender, the hit prevented", function()
        echo_board({ WARD, BOAR })
        local done = { calls = 0 }
        Actions.perform_attack("A", "D", "melee", function()
            done.calls = done.calls + 1
        end)
        assert.are.same({ "echo_of_sarstan", "action_select_spell_target" }, drive_bot())
        assert.are.equal(1, done.calls, "the attack completed")
        assert.are.equal(3, State.units.D.health, "the 4 was prevented (Ward: 5)")
        assert.are.equal(6, State.units.B.health, "nobody else paid")
        assert.are.equal(1, count(State.players.player2.discard, WARD))
    end)

    it("not lethal: no Echo (a ward in the deck included)", function()
        echo_board({ SOMBER, WARD })
        assert.is_nil(echo_verdict(2))
        assert.is_not_nil(echo_verdict(3), "3 kills the 3-health Kinship")
    end)

    it("not an attack (a spell's damage): no Echo", function()
        echo_board({ SOMBER, WARD })
        assert.is_nil(echo_verdict(4, "spell"))
    end)

    it("nothing in the deck saves it: no Echo (a channel would only go to hand)", function()
        echo_board({ "Dilemma of Fate", "Deadly Bargain" })
        assert.is_nil(echo_verdict(4))
    end)

    it("Somber cannot save: the donor is engaged, worth more, or too thin -> no Echo", function()
        echo_board()
        State.units.B.position = { 1.6, 1, 1.9 }
        Engagement.update()
        assert.is_true(Engagement.is_engaged("B"), "fixture")
        assert.is_nil(echo_verdict(4), "engaged donor")
        State.units.B = nil
        card_unit("B", "player2", { 8, 1, 8 }, WRONGED)
        Engagement.update()
        assert.is_true(Bot.kill_value("B", "player1") > Bot.kill_value("D", "player1"), "fixture")
        assert.is_nil(echo_verdict(4), "a donor worth more")
        State.units.B = nil
        card_unit("B", "player2", { 8, 1, 8 }, BOAR, 3)
        assert.is_nil(echo_verdict(4), "a donor that would drop under SACRIFICE_MARGIN")
        State.units.B.health = 4
        assert.is_not_nil(echo_verdict(4), "4 - 2 keeps the margin")
    end)

    it("a Decaying donor first (it loses that health anyway), even over a cheaper one", function()
        echo_board()
        State.units.D = nil
        card_unit("D", "player2", { 1.6, 1, 0 }, RAIDER, 3)
        card_unit("P", "player2", { -8, 1, 8 }, PENITENT)
        assert.is_true(Bot.kill_value("P", "player1") > Bot.kill_value("B", "player1"), "fixture: the Boar is cheaper")
        local a = echo_verdict(4)
        a.before()
        assert.are.same({ "P", "D" }, Bot._M7.echo_pending.nested.seeker_plan.picks)
        assert.are.equal(2, Bot._M7.echo_pending.nested.seeker_plan.amount)
    end)

    it("the heal is capped by the missing health: a hit that needs more than it misses -> no Echo", function()
        echo_board()
        State.units.D.max_health = 4
        assert.is_nil(echo_verdict(4), "it misses 1, it needs 2")
    end)

    it("the chain re-check: a ward already armed on the defender -> no second Echo", function()
        echo_board()
        table.insert(State.activation_spell_effects, { kind = "prevent_damage", data = { target_id = "D" } })
        assert.is_nil(echo_verdict(4))
    end)

    it("unaffordable: no Echo; a save does not keep the deploy reserve", function()
        echo_board()
        State.players.player2.echo = 2
        assert.is_nil(echo_verdict(4))
        State.players.player2.echo = 3
        State.players.player2.hand = { ECHO, RAIDER }
        Bot.set_level("player2", "normal") -- (Normal's reserve: the cheapest unit card)
        assert.is_true(Bot.echo_reserve("player2") > 0, "fixture: a 6-echo unit in hand")
        assert.is_not_nil(echo_verdict(4))
    end)

    it("Normal plays it too; Easy, the key off and the switch off do not (today)", function()
        echo_board()
        Bot.set_level("player2", "normal")
        assert.is_not_nil(echo_verdict(4), "Normal")
        Bot.TUNE_OFF.player2 = { echo_of_sarstan = true }
        assert.is_nil(echo_verdict(4), "Normal, key off")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "easy")
        assert.is_nil(echo_verdict(4), "Easy")
        Bot.set_level("player2", "hard")
        Bot.TUNE.ECHO_OF_SARSTAN = false
        finally(function()
            Bot.TUNE.ECHO_OF_SARSTAN = true
        end)
        assert.is_nil(echo_verdict(4), "switch off")
    end)

    it("the pick prompt with no plan, another card, or another seat gets nothing: the generic decline", function()
        local d = { type = "echo_of_sarstan", player_key = "player2", context = { matches = { SOMBER } } }
        assert.are.same({}, Bot._M7.echo_pick_answers(d))
        Bot._M7.echo_pending = { pk = "player2", card = WARD, nested = {} }
        assert.are.same({}, Bot._M7.echo_pick_answers(d))
        Bot._M7.echo_pending = { pk = "player1", card = SOMBER, nested = {} }
        assert.are.same({}, Bot._M7.echo_pick_answers(d))
    end)

    it("its spare status (Hard) flips with the key AND the deck: spare with nothing to fetch", function()
        State.players.player2.deck = { SOMBER }
        assert.is_false(Bot.dead_for("player2", ECHO), "Hard, a save in the deck")
        State.players.player2.deck = { "Dilemma of Fate" }
        assert.is_true(Bot.dead_for("player2", ECHO), "nothing to fetch: spare, as today")
        State.players.player2.deck = { SOMBER }
        Bot.TUNE_OFF.player2 = { echo_of_sarstan = true }
        assert.is_true(Bot.dead_for("player2", ECHO), "key off: spare, as today")
    end)
end)

-- ===========================================================================
-- S102 fix round
-- ===========================================================================

local CHAOTIC = "Chaotic Bargain"

---Run `fn` and return the seat's level canary afterwards (cleared first).
local function hits_of(pk, fn)
    for k in pairs(Bot._level_hits) do
        Bot._level_hits[k] = nil
    end
    fn()
    return Bot._level_hits[pk]
end

describe("S102 fix 1 -- never a cast that decks the caster out", function()
    it("the cards: the draws the guard reads", function()
        assert.is_truthy(CARD_DB[TRIAL].ability_text:find("dealt the highest damage draws a card", 1, true))
        assert.is_truthy(CARD_DB[CHAOTIC].ability_text:find("draw two cards", 1, true))
        assert.is_nil(Bot._M7.DECK_DRAWS[ECHO], "a search draws nothing")
    end)

    it("Trial with an empty deck is never planned (the kill's draw is an immediate loss), Normal and Hard", function()
        trial_board(2)
        State.players.player2.deck = {}
        assert.is_nil(trial_plan(), "Hard")
        Bot.set_level("player2", "normal")
        assert.is_nil(trial_plan(), "Normal")
    end)

    it("one card in the deck pays the one draw", function()
        trial_board(2)
        State.players.player2.deck = { BOAR }
        assert.is_not_nil(trial_plan())
    end)

    it("the whole turn with an empty deck: no cast, no loss (the reviewer's R2)", function()
        trial_board(2)
        State.players.player2.deck = {}
        Phases._prompt_action()
        tick_until(function()
            return count(State.players.player2.discard, TRIAL) == 1 or State.game_result ~= nil
        end, 30)
        assert.is_nil(State.game_result, "the bot did not deck itself out")
        assert.are.equal(1, count(State.players.player2.hand, TRIAL))
    end)

    it("the ordinary list too (key deck_out): Chaotic Bargain's two draws; key off and Easy as before", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("foe", "player1", { 16, 1, 16 }, RAIDER)
        State.players.player2.hand = { CHAOTIC, BOAR }
        State.players.player2.deck = { BOAR, BOAR }
        activate("me")
        Bot.set_level("player2", "normal")
        assert.is_not_nil(castable_names("player2", "me")[CHAOTIC], "fixture: Normal casts it")
        State.players.player2.deck = { BOAR }
        assert.is_nil(castable_names("player2", "me")[CHAOTIC], "the even roll draws two")
        Bot.set_level("player2", "hard")
        assert.is_nil(castable_names("player2", "me")[CHAOTIC], "Hard")
        Bot.TUNE_OFF.player2 = { deck_out = true }
        assert.is_not_nil(castable_names("player2", "me")[CHAOTIC], "key off: as before")
        Bot.TUNE_OFF.player2 = nil
        Bot.set_level("player2", "easy")
        State.players.player2.deck = {}
        assert.is_not_nil(castable_names("player2", "me")[CHAOTIC], "Easy: unchanged")
    end)

    it("Echo of Sarstan's search draws nothing: a one-card deck still answers", function()
        echo_board()
        Bot._running = true
        stub(Spells, "can_play_spell", function()
            return { valid = true }
        end)
        local d = {
            type = "swift_reaction",
            player_key = "player2",
            context = {
                window_type = "damage_about_to_be_dealt",
                trigger_context = { source = "attack", source_unit_id = "A", target_id = "D", amount = 4 },
                available_swifts = { ECHO },
            },
        }
        State.players.player2.deck = { SOMBER }
        assert.are.equal(ECHO, Bot.reaction_answers(d)[1].value.card_name)
        Bot._running = false
    end)
end)

describe("S102 fix 2 -- a Decaying unit is doomed only when it really dies", function()
    it("beside another Penitent (Bestow Regeneration 2 in range) it heals first and lives: no doom", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("price", "player2", { 0, 1, 0 }, PENITENT, 2)
        card_unit("pen2", "player2", { 3, 1, 0 }, PENITENT)
        card_unit("foe", "player1", { 16, 1, 16 }, RAIDER)
        State.units.price.exhausted = true
        State.players.player2.hand = { DB, GREED }
        activate("me")
        assert.are.equal(0, Bot._M7.bargain_doom("price"))
        assert.is_nil(castable_names("player2", "me")[DB])
        -- The engine agrees: the price's own next activation (the async arm,
        -- the bot's own trigger order) heals 2 and then decays 2.
        Actions.end_activation()
        State.pending_decision = nil
        State.units.price.exhausted = false
        State.current_activation = nil
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        Bot._running = true
        State._bot_driving = true
        Actions.begin_activation("price", function() end)
        for _ = 1, 20 do
            if not State.pending_decision then
                break
            end
            Bot._cooldown = 0
            Bot.tick()
        end
        Bot._running = false
        State._bot_driving = false
        assert.is_not_nil(State.units.price, "it survived its activation")
        assert.are.equal(2, State.units.price.health)
    end)

    it("the other Penitent out of Bestow's 6 inches: doomed again", function()
        card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
        card_unit("price", "player2", { 0, 1, 0 }, PENITENT, 2)
        card_unit("pen2", "player2", { 10, 1, 0 }, PENITENT)
        card_unit("foe", "player1", { 16, 1, 16 }, RAIDER)
        State.players.player2.hand = { DB, GREED }
        activate("me")
        assert.are.equal(1, Bot._M7.bargain_doom("price"))
        assert.is_not_nil(castable_names("player2", "me")[DB])
    end)

    it("its own Regeneration (Ring of Vitality, Regeneration 3) saves it: no doom", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED }
        assert.are.equal("attachment", CARD_DB["Ring of Vitality"].card_type)
        EffectRegistry.equip_attachment("price", "Ring of Vitality")
        assert.is_truthy(EffectRegistry.has_skill("price", "Regeneration"), "fixture: equipped")
        assert.are.equal(0, Bot._M7.bargain_doom("price"))
        assert.is_nil(bargain_plan())
    end)

    it("spent, it lives to the end phase: never while it would claim a relic there", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED }
        State.husks.h = { guid = "g_h", position = { 1.6, 1, 0 }, active = true }
        State.units.price.exhausted = true
        assert.is_true(Endgame.can_claim_relic("price", "h").valid, "fixture: a claimant")
        assert.is_nil(bargain_plan(), "spent: it claims at this round's end phase")
        State.units.price.exhausted = false
        assert.is_not_nil(bargain_plan(), "refreshed: it decays to death before the end phase")
    end)

    it("nor while it denies an enemy's claim (an enemy that wants a relic at the same husk)", function()
        bargain_board(PENITENT, 1, false)
        State.players.player2.hand = { DB, GREED }
        State.husks.h = { guid = "g_h", position = { 1.6, 1, 0 }, active = true }
        State.units.foe.position = { 3.5, 1, 0 }
        Engagement.update()
        State.units.price.exhausted = true
        assert.is_false(Engagement.is_engaged("price"), "fixture: not engaged")
        assert.are.equal("enemy unit near husk", Endgame.can_claim_relic("foe", "h").reason, "fixture: denied")
        assert.is_nil(bargain_plan())
        State.husks.h = nil
        assert.is_not_nil(bargain_plan(), "no husk, nothing to deny")
    end)
end)

describe("S102 fix 6 -- the engaged doom and the Spirit's exposure", function()
    it("an own refreshed unit that kills the threatening enemy first: not doomed", function()
        bargain_board(UNCAGED, 2, true)
        State.units.price.exhausted = true
        State.units.foe.health = 2
        card_unit("ally", "player2", { 1.6, 1, 1.7 }, RAIDER)
        Engagement.update()
        local p = Bot.attacks_p_kill("ally", "foe", "melee", 2)
        assert.is_true(p >= Bot.TUNE.BARGAIN_DOOM_P, "fixture: the ally kills it " .. tostring(p))
        assert.are.equal(0, Bot._M7.bargain_doom("price"))
        assert.is_nil(bargain_plan())
        State.units.ally.exhausted = true
        assert.is_true(Bot._M7.bargain_doom("price") >= Bot.TUNE.BARGAIN_DOOM_P, "a spent ally kills nothing")
        assert.is_not_nil(bargain_plan())
    end)

    it(
        "the free Spirit arrives into the same fight: worth nothing while an engaged enemy is still to strike",
        function()
            bargain_board(UNCAGED, 2, true)
            State.units.price.exhausted = true
            State.players.player2.hand = { DB, GREED }
            local M7 = Bot._M7
            assert.are.equal(1, M7.spirit_exposure("player2", "price", GREED, { "foe" }))
            -- S112 (key "place_commit"): the foe still reaches the spot, so
            -- the step-7 read prices the Spirit as exposed; this pins the
            -- S102 rule itself (no listed threat: the full cost).
            Bot.TUNE_OFF.player2 = { place_commit = true }
            assert.are.equal(0, M7.spirit_exposure("player2", "price", GREED, {}), "no threat: the full cost")
            Bot.TUNE_OFF.player2 = nil
            local plan = bargain_plan()
            local want = M7.bargain_doom("price") * Bot.kill_value("price", "player1")
            assert.is_true(math.abs(plan.value - want) < 1e-9, tostring(plan.value) .. " vs " .. tostring(want))
        end
    )

    it(
        "a Decaying price far from every enemy: the Spirit is still named, and adds nothing (played at its echo)",
        function()
            bargain_board(PENITENT, 1, false)
            State.players.player2.hand = { DB, GREED }
            -- S268: S266's owner ruling makes the Spirit PLAYED (it costs its 3
            -- echo); its full cost less that echo is 0, where it used to add 3.
            local plan = bargain_plan()
            assert.are.equal(1 * Bot.kill_value("price", "player1"), plan.value)
            assert.are.equal(GREED, plan.cards[3])
        end
    )

    it("the plan writes nothing to State.units (no probe unit, no rawset)", function()
        bargain_board(UNCAGED, 2, true)
        State.units.price.exhausted = true
        State.players.player2.hand = { DB, GREED, WRONGED }
        local real = State.units
        local writes = {}
        local proxy = setmetatable({}, {
            __index = real,
            __newindex = function(_, k, v)
                table.insert(writes, tostring(k))
                real[k] = v
            end,
            __pairs = function()
                return next, real, nil
            end,
        })
        local raw = rawset
        local raws = 0
        _G.rawset = function(t, k, v) -- luacheck: ignore 121
            if t == real or t == proxy then
                raws = raws + 1
            end
            return raw(t, k, v)
        end
        local before = {}
        for k, v in pairs(real) do
            before[k] = v
        end
        State.units = proxy
        local ok, plan = pcall(Bot._M7.bargain_plan, "player2")
        State.units = real
        _G.rawset = raw -- luacheck: ignore 121
        assert.is_true(ok, tostring(plan))
        assert.is_not_nil(plan, "fixture: the plan ran its whole Spirit read")
        assert.are.same({}, writes)
        assert.are.equal(0, raws)
        local n = 0
        for k, v in pairs(real) do
            n = n + 1
            assert.are.equal(before[k], v, k)
        end
        local m = 0
        for _ in pairs(before) do
            m = m + 1
        end
        assert.are.equal(m, n)
    end)
end)

describe("S102 fix 3 / 4 -- a Normal seat: no canary, no Hard tunable, memoised reads", function()
    it("Normal never bumps the canary with Deadly Bargain, Trial and Echo in hand", function()
        trial_board(2)
        card_unit("price", "player2", { -8, 1, 8 }, PENITENT, 1)
        State.players.player2.hand = { TRIAL, DB, GREED }
        Bot.set_level("player2", "normal")
        local t = hits_of("player2", function()
            assert.is_not_nil(castable_names("player2", "me")[TRIAL])
            assert.is_not_nil(castable_names("player2", "me")[DB])
        end)
        assert.is_nil(t, "the castable listing")
    end)

    it("Normal never bumps the canary in the Echo window; Hard bumps its own tag", function()
        echo_board()
        Bot.set_level("player2", "normal")
        local t = hits_of("player2", function()
            assert.are.equal(ECHO, echo_verdict(4).value.card_name)
        end)
        assert.is_nil(t, "the Echo window")
        Bot.set_level("player2", "hard")
        t = hits_of("player2", function()
            echo_verdict(4)
        end)
        assert.is_true((t and t.echo_of_sarstan or 0) > 0, "Hard still bumps its own tag")
    end)

    it("the plans read Bot.TUNE, never Bot.HARD (Normal)", function()
        trial_board(2)
        card_unit("price", "player2", { -8, 1, 8 }, PENITENT, 1)
        State.players.player2.hand = { TRIAL, DB, GREED }
        Bot.set_level("player2", "normal")
        local hard = Bot.HARD
        Bot.HARD = setmetatable({}, {
            __index = function(_, k)
                error("Bot.HARD." .. tostring(k) .. " read by a Normal plan")
            end,
        })
        local ok, err = pcall(function()
            local M7 = Bot._M7
            assert.is_not_nil(M7.trial_plan("player2", "me"))
            assert.is_not_nil(M7.bargain_plan("player2"))
        end)
        Bot.HARD = hard
        assert.is_true(ok, tostring(err))
        assert.are.equal(Bot.HARD.TRIAL_MIN, Bot.TUNE.TRIAL_MIN, "the S96 name keeps its value")
        assert.are.equal(Bot.HARD.RETALIATION_RISK_P, Bot.TUNE.TRIAL_RISK_P)
        assert.are.equal(Bot.HARD.CLAIM_DENY_VALUE, Bot.TUNE.TRIAL_CLAIM_DENY)
    end)

    it("the claimants read is memoised for a Normal seat too (one husk scan per plan)", function()
        trial_board(2)
        State.husks.h = { guid = "g_h", position = { 30, 1, 30 }, active = true }
        Bot.set_level("player2", "normal")
        local scans = 0
        local real = Endgame.get_active_husks
        stub(Endgame, "get_active_husks", function()
            scans = scans + 1
            return real()
        end)
        assert.is_not_nil(trial_plan())
        assert.are.equal(1, scans, "one husk scan for the whole plan")
    end)
end)

describe("S102 fix 5 -- a planned card is live for its first copy only", function()
    it("one copy is live, a second is spare (Normal and Hard); Easy spare as before", function()
        for _, lvl in ipairs({ "normal", "hard" }) do
            Bot.set_level("player2", lvl)
            for _, name in ipairs({ DB, TRIAL }) do
                State.players.player2.hand = { name }
                assert.is_false(Bot.dead_for("player2", name), lvl .. " one " .. name)
                State.players.player2.hand = { name, name }
                assert.is_true(Bot.dead_for("player2", name), lvl .. " two " .. name)
                Bot.TUNE_OFF.player2 = { deadly_bargain = true, trial_of_stone = true }
                assert.is_true(Bot.dead_for("player2", name), lvl .. " key off " .. name)
                State.players.player2.hand = { name }
                assert.is_true(Bot.dead_for("player2", name), lvl .. " key off, one " .. name)
                Bot.TUNE_OFF.player2 = nil
            end
        end
        Bot.set_level("player2", "easy")
        State.players.player2.hand = { DB }
        assert.is_true(Bot.dead_for("player2", DB))
    end)

    it("the initiative bid (Normal behind, Hard always): the second copy is bid, a lone one never", function()
        State.players.player1.mastery = 15
        for _, lvl in ipairs({ "normal", "hard" }) do
            Bot.set_level("player2", lvl)
            State.players.player2.hand = { DB, BOAR }
            assert.is_nil(Bot._M6S1.initiative_card("player2"), lvl .. " lone copy")
            State.players.player2.hand = { DB, DB, BOAR }
            assert.are.equal(DB, Bot._M6S1.initiative_card("player2"), lvl .. " second copy")
        end
    end)

    it("the discard rank and Spelleater: tier 0 / eaten only with two copies held", function()
        card_unit("me", "player2", { 0, 1, 0 }, RAIDER, 5)
        local S2, S3 = Bot._M6S2, Bot._M6S3
        for _, lvl in ipairs({ "normal", "hard" }) do
            Bot.set_level("player2", lvl)
            State.players.player2.hand = { TRIAL, BOAR }
            assert.are_not.equal(0, (S3.card_rank(TRIAL, 20, true, "player2")), lvl)
            assert.is_nil(S2.spelleater_pick("me", "player2"), lvl)
            State.players.player2.hand = { TRIAL, TRIAL, BOAR }
            assert.are.equal(0, (S3.card_rank(TRIAL, 20, true, "player2")), lvl)
            assert.are.equal(TRIAL, S2.spelleater_pick("me", "player2"), lvl)
        end
    end)

    it("the mulligan counts units only: the planned cards never change its verdict", function()
        local M6S1, H = Bot._M6S1, Bot._H
        for _, lvl in ipairs({ "normal", "hard" }) do
            Bot.set_level("player2", lvl)
            local f = (lvl == "hard") and H.mulligan_verdict or M6S1.mulligan_verdict
            local planned = f("player2", { hand = { DB, DB, TRIAL, BOAR } })
            local plain = f("player2", { hand = { "Unmake", "Unmake", "Unmake", BOAR } })
            assert.are.equal(plain, planned, lvl)
        end
    end)
end)

describe("S102 fix 7 -- the Normal paths end to end, through the real prompts", function()
    it("Deadly Bargain at Normal: banished, the unit returned, the Spirit deployed in place", function()
        bargain_board(PENITENT, 1, false)
        Bot.set_level("player2", "normal")
        State.players.player2.hand = { DB, GREED }
        State.players.player2.discard = { CUSTODIAN }
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, DB) == 1
        end))
        tick_until(function()
            return State.pending_decision ~= nil and State.pending_decision.type == "action_choose_action"
        end)
        assert.is_nil(State.units.price)
        assert.are.equal(1, count(State.players.player2.banish, PENITENT))
        assert.are.equal(15, State.players.player1.mastery, "no mastery for a banish")
        assert.are.equal(1, count(State.players.player2.hand, CUSTODIAN))
        local spirit = nil
        for id, u in pairs(State.units) do
            if u.card_name == GREED and u.owner == "player2" then
                spirit = id
            end
        end
        assert.is_not_nil(spirit, "the Spirit is on the board")
    end)

    it("Trial of Stone at Normal: the kill lands, nothing swings back, the caster draws", function()
        trial_board(2)
        Bot.set_level("player2", "normal")
        local hand = #State.players.player2.hand
        Phases._prompt_action()
        assert.is_true(tick_until(function()
            return count(State.players.player2.discard, TRIAL) == 1
        end))
        local f = State.units.foe
        assert.is_true(f == nil or f.health <= 0, "the defender died")
        assert.are.equal(12, State.units.ally.health, "no swing back")
        assert.are.equal(hand, #State.players.player2.hand, "Trial left the hand, the draw came in")
        assert.are.equal(1, #State.players.player2.deck)
        assert.is_nil(State.game_result)
    end)

    it("Echo of Sarstan at Normal: the fetch and the whole Somber save", function()
        Bot._running = true
        stub(SpellsSwift, "bot_reaction_chooser", function(pk, ctx)
            return Bot.reaction_choice(pk, ctx)
        end)
        Bot._M7.echo_pending = nil
        echo_board()
        Bot.set_level("player2", "normal")
        local done = { calls = 0 }
        Actions.perform_attack("A", "D", "melee", function()
            done.calls = done.calls + 1
        end)
        local seen = drive_bot()
        Bot._running = false
        Bot._M7.echo_pending = nil
        assert.are.same({
            "echo_of_sarstan",
            "action_select_spell_target",
            "action_select_spell_target",
            "action_select_spell_slot_number",
        }, seen)
        assert.are.equal(1, done.calls, "the attack completed")
        assert.are.equal(1, State.units.D.health, "3 + 2 healed - 4")
        assert.are.equal(4, State.units.B.health, "the donor paid the 2")
        assert.are.equal(1, count(State.players.player2.discard, SOMBER))
    end)
end)

describe("S102 fix round -- the cover the mutations asked for", function()
    it("the Trial plan keeps its own deck guard with key deck_out off", function()
        trial_board(2)
        State.players.player2.deck = {}
        Bot.TUNE_OFF.player2 = { deck_out = true }
        assert.is_nil(trial_plan())
    end)

    it("a Martyr's Vexillum on the unit itself heals 2 first while another ally is within 3 inches: no doom", function()
        bargain_board(PENITENT, 2, false)
        State.players.player2.hand = { DB, GREED }
        card_unit("near", "player2", { 2.5, 1, 0 }, RAIDER)
        EffectRegistry.equip_attachment("price", "Martyr's Vexillum")
        assert.are.equal(1, count(State.units.price.attachments, "Martyr's Vexillum"), "fixture: carried")
        assert.are.equal(0, Bot._M7.bargain_doom("price"))
        State.units.near.position = { 9, 1, 0 }
        assert.are.equal(1, Bot._M7.bargain_doom("price"), "no other ally within its 3 inches: no Regeneration")
    end)

    it(
        "a Martyr's Vexillum on ANOTHER own unit heals this one nothing (the bearer regenerates, not its neighbours)",
        function()
            bargain_board(PENITENT, 2, false)
            State.players.player2.hand = { DB, GREED }
            card_unit("vex", "player2", { 2.5, 1, 0 }, RAIDER)
            EffectRegistry.equip_attachment("vex", "Martyr's Vexillum")
            assert.are.equal(1, Bot._M7.bargain_doom("price"))
        end
    )

    it(
        "a Guardian's Aegis aura (Resistance 1, adjacent) leaves Decaying 2 only 1: a 2-health Penitent lives",
        function()
            bargain_board(PENITENT, 2, false)
            State.players.player2.hand = { DB, GREED }
            card_unit("aegis", "player2", { 1.6, 1, 0 }, RAIDER)
            EffectRegistry.equip_attachment("aegis", "Guardian's Aegis")
            assert.are.equal(0, Bot._M7.bargain_doom("price"))
            State.units.price.health = 1
            assert.are.equal(1, Bot._M7.bargain_doom("price"), "1 health: the 1 still kills it")
        end
    )

    it(
        "an ENGAGED spent Penitent still denies the claim of an enemy at its husk (engaged units cannot hold)",
        function()
            card_unit("me", "player2", { -14, 1, -14 }, RAIDER)
            card_unit("price", "player2", { 0, 1, 0 }, PENITENT, 1)
            card_unit("foe", "player1", { 3.5, 1, 0 }, RAIDER)
            card_unit("foe2", "player1", { -1.6, 1, 0 }, RAIDER)
            State.units.foe2.exhausted = true
            State.players.player2.hand = { DB, GREED }
            State.husks.h = { guid = "g_h", position = { 1.6, 1, 0 }, active = true }
            activate("me")
            State.units.price.exhausted = true
            assert.is_true(Engagement.is_engaged("price"), "fixture: engaged (by the spent foe2)")
            assert.is_nil(Bot._H.held_husk("price"), "fixture: an engaged unit holds nothing")
            assert.are.equal("enemy unit near husk", Endgame.can_claim_relic("foe", "h").reason, "fixture: denied")
            assert.are.equal(0, Bot._M7.bargain_doom("price"))
            State.husks.h = nil
            assert.are.equal(1, Bot._M7.bargain_doom("price"), "no husk: doomed")
        end
    )

    it("a Hard seat still bumps its m7_cast tag for the shared plans", function()
        trial_board(2)
        local t = hits_of("player2", function()
            assert.is_not_nil(trial_plan())
        end)
        assert.is_true((t and t.m7_cast or 0) > 0)
    end)
end)
