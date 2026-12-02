-- S94 (Stage 3 milestone 6, stage 4): the Hard retune.
--
-- Rulings (each measured in the match harness; numbers in the M6 S4 report):
--   M6-S4-1  a HARD seat buys an item at deploy only out of the echo past the
--            cheapest unit card in its hand (Normal's M2 deploy reserve). Hard's
--            in-round reserve (H.echo_reserve: the cheapest unit less next
--            round's income) is for spells cast THIS round; an item is spent
--            echo that a reinforcement next round needed (measured: Hard
--            equipped 194 items / 200 games on the thin reserve, 128 on this).
--   M6-S4-2  a HARD seat bids its costliest SPARE card (one the bot never
--            plays) for initiative whenever it holds one, as challenger and as
--            holder, not only when behind on mastery (H.initiative_card).
--   M6-S4-3  a HARD seat holding initiative lets the opponent deploy first
--            (Bot.HARD.DEPLOY_SECOND).
--   M6-S4-4  a HARD seat redraws an opening hand with fewer than three early
--            units (Bot.HARD.MULLIGAN_MIN_UNITS = 3; Normal keeps 2).
--
-- Every fixture is a REAL CARD_DB row; Normal and Easy are pinned unchanged
-- here too (the 15 golden fingerprints, spec/helpers/s89_golden.lua, pin the
-- rest of Normal).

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

local SHIELD = "Great Shield" -- basic item, 1 echo: Shield Wall 1, Defense 1 (guard)
local KNIGHT = "Knight of Astaris" -- basic, 12 HP, melee
local RAIDER = "Boneclaw Raider" -- elite, 12 HP, POW 4, melee
local BEAST = "Tarok Beast" -- unit card, 2 echo

local saved = {}
local said
local drops, clicks, confirms

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function hand(pk, ...)
    for _, c in ipairs({ ... }) do
        table.insert(State.players[pk].hand, c)
    end
end

local function ptype()
    return State.pending_decision and State.pending_decision.type
end

local function tick_until(pred, n)
    for _ = 1, n or 30 do
        if pred() then
            return true
        end
        Bot._cooldown = 0
        Bot.tick()
    end
    return pred()
end

---Physical hand objects for the seat at `colour`: one fake card per logical
---hand card (the bot finds its card by name, as live).
local guid_n = 0
local hand_objects_on = true
local function fake_player()
    return setmetatable({}, {
        __index = function(_, colour)
            return {
                color = colour,
                seated = false,
                getHandObjects = function()
                    if not hand_objects_on then
                        return {}
                    end
                    local pk = nil
                    for _, k in ipairs({ "player1", "player2" }) do
                        if State.players[k].color == colour then
                            pk = k
                        end
                    end
                    local out = {}
                    for _, name in ipairs((pk and State.players[pk].hand) or {}) do
                        guid_n = guid_n + 1
                        local g = "s93c" .. guid_n
                        Bridge._card_owners[g] = pk
                        table.insert(out, {
                            type = "Card",
                            getGUID = function()
                                return g
                            end,
                            getName = function()
                                return name
                            end,
                            getData = function()
                                return { Nickname = name }
                            end,
                            getPosition = function()
                                return { x = 0, y = 1, z = 0 }
                            end,
                            getRotation = function()
                                return { x = 0, y = 0, z = 0 }
                            end,
                            setPosition = function() end,
                            setPositionSmooth = function() end,
                            setRotation = function() end,
                        })
                    end
                    return out
                end,
            }
        end,
    })
end

---Open the bot's (player1) item_equip sub-phase the way the deploy turn does.
local function open_equip()
    State.current_phase = "deploy"
    State.deploy_state = {
        active_deployer = "player1",
        sub_phase = "item_equip",
        staged = { player1 = {}, player2 = {} },
        done = { player1 = false, player2 = false },
        swapped = { player1 = {}, player2 = {} },
    }
    State.active_player = "player1"
    Phases._prompt_deploy_equip("player1")
end

---Run the bot until its equip turn is over (the seat handed off).
local function run_equips()
    return tick_until(function()
        return State.deploy_state == nil or State.deploy_state.done.player1 == true
    end, 40)
end

local function bearer_of(item)
    for uid, u in pairs(State.units) do
        for _, a in ipairs(u.attachments or {}) do
            local n = type(a) == "table" and (a.card_name or a.name) or a
            if n == item then
                return uid
            end
        end
    end
    return nil
end

local saved_pace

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
    Flow._record = nil
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player1 = true }
    State.players.player1.color = "Red"
    State.players.player2.color = "Blue"
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    State.players.player1.echo = 10
    State.players.player2.echo = 10
    State.round = 2
    Bot._levels = {}
    Bot._level_hits = {}
    Bot._answer_counts = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    -- State.init restarts the resolve counter, so the previous example's
    -- watch would read as "the engine asked again" (a spec-only artifact).
    Bot._watch = nil
    State.set_bot_driving(true)
    saved_pace = Bot.PACE_TICKS
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    said = {}
    drops, clicks, confirms = 0, 0, 0
    hand_objects_on = true
    stub(_G, "Player", fake_player())
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(UI_Engine, "update", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "move_card_to_attachment_slot", function() end)
    stub(Bridge, "return_bid_card_to_hand", function() end)
    -- The opponent's deploy turn after the hand-off is not under test.
    stub(Phases, "_prompt_deploy_stage", function() end)
    -- The human doors, spied and called through.
    local real_drop, real_click, real_confirm = onObjectDrop, onUnitTargetClick, UI_Decision.resolve_equip_confirm
    stub(_G, "onObjectDrop", function(...)
        drops = drops + 1
        return real_drop(...)
    end)
    stub(_G, "onUnitTargetClick", function(...)
        clicks = clicks + 1
        return real_click(...)
    end)
    stub(UI_Decision, "resolve_equip_confirm", function(...)
        confirms = confirms + 1
        return real_confirm(...)
    end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot.PACE_TICKS = saved_pace
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    State.deploy_state = nil
    _tts_mock.restore()
end)

describe("S94 M6-S4-1 -- Hard keeps the cheapest unit's echo when it buys an item", function()
    local function board()
        card_unit("knight", "player1", { 0, 1, 4 }, KNIGHT)
        card_unit("foe", "player2", { 0, 1, -2 }, RAIDER)
    end

    it("R1. Hard, 2 echo, a 2-echo unit in hand: no item (the in-round reserve would have bought it)", function()
        -- S100 stage 2 AMENDMENT: this pins the M6-S4-1 reserve itself; the
        -- S100 "cheap_items" lever (an item that does not delay the cheapest
        -- unit: 2 - 1 + 6 >= 2 here) would buy the Shield, so it is off.
        Bot.TUNE_OFF.player1 = { cheap_items = true }
        finally(function()
            Bot.TUNE_OFF.player1 = nil
        end)
        board()
        hand("player1", SHIELD, BEAST)
        State.players.player1.echo = 2
        Bot.set_level("player1", "hard")
        -- precondition: Hard's in-round reserve is 0 here (2 less round 3's
        -- income), so the OLD rule bought the Shield.
        assert.are.equal(0, Bot._H.echo_reserve("player1"))
        -- catches: the item plan reading Hard's in-round reserve
        assert.are.equal(0, #Bot.equip_plan("player1"))
        assert.are.equal(2, Bot._H.item_reserve("player1"))
    end)

    it("R2. Hard, 3 echo: the Shield is bought and the unit's 2 echo kept", function()
        board()
        hand("player1", SHIELD, BEAST)
        State.players.player1.echo = 3
        Bot.set_level("player1", "hard")
        local plan = Bot.equip_plan("player1")
        -- catches: a reserve one too high (the unit plus the item, or +1)
        assert.are.equal(1, #plan)
        assert.are.equal(SHIELD, plan[1].item)
        assert.are.equal("knight", plan[1].target_id)
    end)

    it("R3. Hard with no unit card in hand keeps nothing back", function()
        board()
        hand("player1", SHIELD)
        State.players.player1.echo = 1
        Bot.set_level("player1", "hard")
        assert.are.equal(0, Bot._H.item_reserve("player1"))
        assert.are.equal(1, #Bot.equip_plan("player1"))
    end)

    it("R4. the whole equip turn at 2 echo: Hard answers Done -- no drop, echo kept", function()
        -- S100 stage 2 AMENDMENT: this pins the M6-S4-1 reserve itself; the
        -- S100 "cheap_items" lever (an item that does not delay the cheapest
        -- unit: 2 - 1 + 6 >= 2 here) would buy the Shield, so it is off.
        Bot.TUNE_OFF.player1 = { cheap_items = true }
        finally(function()
            Bot.TUNE_OFF.player1 = nil
        end)
        board()
        hand("player1", SHIELD, BEAST)
        State.players.player1.echo = 2
        Bot.set_level("player1", "hard")
        open_equip()
        assert.are.equal("deploy_equip_select", ptype(), "precondition: the equip panel is up")
        assert.is_true(run_equips())
        assert.is_nil(bearer_of(SHIELD))
        assert.are.equal(0, drops)
        assert.are.equal(2, State.players.player1.echo)
        assert.is_nil(Bot._answer_counts.m6_equip_hard)
    end)

    it("R5. Normal and Easy are unchanged by the Hard rule", function()
        board()
        hand("player1", SHIELD, BEAST)
        State.players.player1.echo = 3
        assert.are.equal(1, #Bot.equip_plan("player1"), "Normal: the Shield (3 - 1 >= 2)")
        State.players.player1.echo = 2
        assert.are.equal(0, #Bot.equip_plan("player1"), "Normal: none at 2")
        Bot.set_level("player1", "easy")
        assert.are.equal(1, #Bot.equip_plan("player1"), "Easy: no reserve (EASY.NO_RESERVE)")
    end)
end)

local RITES = "Rites of Might" -- channel 2, excluded from the bot's casts: spare
local BALANCE = "Enforce Balance" -- channel 3, excluded: spare
local HEAL = "Healing Light" -- channel 2, castable: not spare
local WARD = "Ward of Valcaris" -- swift 3, reaction-only: not spare

local function first_answer(d)
    local a = Bot.decision_answers(d)[1]
    return a and a.value
end

local function bid_d(kind)
    return { type = kind, player_key = "player1", context = {} }
end

describe("S94 M6-S4-2 -- Hard contests initiative with any spare card", function()
    -- S107 (amended): key "bid_stake" bids by the stake of going first
    -- (PP.bid_card, spec/s107_round_plan_spec.lua); the M6 habit rule pinned
    -- here is the key-off answer.
    before_each(function()
        Bot.TUNE_OFF = { player1 = { bid_stake = true }, player2 = { bid_stake = true } }
    end)
    after_each(function()
        Bot.TUNE_OFF = {}
    end)

    it("Q1. Hard AHEAD on mastery still bids its costliest spare card, as challenger and as holder", function()
        State.players.player1.mastery = 12
        State.players.player2.mastery = 4
        State.players.player1.hand = { HEAL, RITES, BALANCE, WARD, KNIGHT }
        Bot.set_level("player1", "hard")
        -- catches: Hard bidding only when behind (the Normal M6S1-7 rule)
        assert.are.equal(BALANCE, first_answer(bid_d("initiative_bid_challenger")))
        assert.are.equal(BALANCE, first_answer(bid_d("initiative_bid_holder")))
        -- an even race too
        State.players.player2.mastery = 12
        assert.are.equal(BALANCE, first_answer(bid_d("initiative_bid_challenger")))
    end)

    it("Q2. Hard never bids a card it plays: no spare card -> pass / forfeit", function()
        State.players.player1.mastery = 12
        State.players.player2.mastery = 4
        State.players.player1.hand = { HEAL, WARD, KNIGHT, SHIELD }
        Bot.set_level("player1", "hard")
        -- catches: a castable / reaction / unit / item card bid
        assert.are.equal("pass", first_answer(bid_d("initiative_bid_challenger")))
        assert.are.equal("forfeit", first_answer(bid_d("initiative_bid_holder")))
    end)

    it("Q3. Normal keeps M6S1-7 (ahead -> pass) and Easy keeps pass", function()
        State.players.player1.mastery = 12
        State.players.player2.mastery = 4
        State.players.player1.hand = { RITES }
        assert.are.equal("pass", first_answer(bid_d("initiative_bid_challenger")))
        assert.are.equal("forfeit", first_answer(bid_d("initiative_bid_holder")))
        Bot.set_level("player1", "easy")
        State.players.player2.mastery = 20
        assert.are.equal("pass", first_answer(bid_d("initiative_bid_challenger")))
    end)
end)

describe("S94 M6-S4-3 -- Hard, holding initiative, deploys second", function()
    local function order_d()
        return {
            type = "deploy_order",
            player_key = "player1",
            context = { initiative_player = "player1", other_player = "player2" },
        }
    end

    it("O1. Hard answers 'opponent first'; Normal and Easy still go first", function()
        Bot.set_level("player1", "hard")
        -- catches: Hard deploying first (it then places blind to the enemy's units)
        assert.are.same({ first = "player2" }, first_answer(order_d()))
        Bot.set_level("player1", "normal")
        assert.are.same({ first = "player1" }, first_answer(order_d()))
        Bot.set_level("player1", "easy")
        assert.are.same({ first = "player1" }, first_answer(order_d()))
    end)

    it("O2. the real prompt: the bot's tick starts the deploy phase with the opponent", function()
        Bot.set_level("player1", "hard")
        State.initiative = "player1"
        local first_deployer = nil
        stub(Phases, "start_deploy_phase", function(pk)
            first_deployer = pk
        end)
        Phases._prompt_deploy_order()
        assert.are.equal("deploy_order", ptype(), "precondition: the deploy-order prompt is up")
        assert.is_true(tick_until(function()
            return first_deployer ~= nil
        end))
        assert.are.equal("player2", first_deployer)
    end)
end)

describe("S94 M6-S4-4 -- Hard mulligans an opening hand with fewer than three early units", function()
    local function mulligan_d(h, count)
        return { type = "mulligan", player_key = "player1", context = { mulligan_count = count or 0, hand = h } }
    end

    it("U1. two early units: Hard redraws, Normal keeps", function()
        local h = { KNIGHT, BEAST, HEAL, RITES, BALANCE, WARD, SHIELD }
        Bot.set_level("player1", "hard")
        -- catches: Hard reading Normal's MULLIGAN_MIN_UNITS (2)
        assert.are.equal("mulligan", first_answer(mulligan_d(h)))
        Bot.set_level("player1", "normal")
        assert.are.equal("keep", first_answer(mulligan_d(h)))
    end)

    it("U2. three early units: Hard keeps; never a second mulligan; an unpayable unit is not early", function()
        Bot.set_level("player1", "hard")
        -- catches: a minimum of 4 (or a "<=" test)
        assert.are.equal("keep", first_answer(mulligan_d({ KNIGHT, BEAST, RAIDER, HEAL, RITES, WARD, SHIELD })))
        -- catches: the mulligan_count gate lost on the Hard path
        assert.are.equal("keep", first_answer(mulligan_d({ KNIGHT, BEAST, HEAL, RITES, WARD, SHIELD }, 1)))
        -- 1 echo + round 2's refresh (4) pays the 5-echo Knight but not the
        -- 6-echo Raider: two early units.
        State.players.player1.echo = 1
        -- catches: the Hard verdict skipping M6S1.early_units' budget
        assert.are.equal("mulligan", first_answer(mulligan_d({ KNIGHT, BEAST, RAIDER, HEAL, RITES, WARD, SHIELD })))
    end)
end)
