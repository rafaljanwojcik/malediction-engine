-- S93 (Stage 3 milestone 6, stage 1): the bot mulligans and contests initiative.
--
-- Rulings:
--   M6-own-2  Normal and Hard only; Easy keeps "keep" / "pass" / "forfeit".
--   M6S1-6    MULLIGAN: one redraw (never a second) of an opening hand holding
--             fewer than Bot.M6S1.MULLIGAN_MIN_UNITS (2) unit cards the seat
--             can pay for by round 2 (echo now + round 2's refresh - its
--             seeker's cost while the seeker is off the board). An unset echo
--             tracker counts every unit as payable.
--   M6S1-7    INITIATIVE BID: challenger and holder alike bid only when BEHIND
--             on mastery, and only with a SPARE card (a channel / swift the bot
--             never casts -- Bot.spell_exclusion -- that is not a reaction-only
--             swift); the costliest such card. A bid costs a CARD, not echo.
--
-- Every fixture is a REAL CARD_DB row. Each example names what it catches.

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

local SEEKER = "Sigrith Andravos" -- 10 echo
local KNIGHT = "Knight of Astaris" -- unit, 5
local XBOW = "Citadel Crossbowman" -- unit, 3
local HERALD = "Herald of Salvation" -- unit, 8
local COMMANDER = "Warfront Commander" -- unit, 6
local HEAL = "Healing Light" -- channel 2, castable (not spare)
local RITES = "Rites of Might" -- channel 2, excluded: spare
local BALANCE = "Enforce Balance" -- channel 3, excluded: spare
local WARD = "Ward of Valcaris" -- swift 3, reaction-only: NOT spare
local SHIELD = "Great Shield" -- attachment

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function first(d)
    local a = Bot.decision_answers(d)[1]
    return a and a.value
end

local function mulligan_d(hand, count)
    return { type = "mulligan", player_key = "player1", context = { mulligan_count = count or 0, hand = hand } }
end

local function bid_d(kind)
    return { type = kind, player_key = "player1", context = {} }
end

local saved_pace

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Spells.reset()
    SpellsSwift.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player1 = true }
    State.players.player1.seeker_card = SEEKER
    State.players.player1.echo = 25
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Bot._levels = {}
    Bot._level_hits = {}
    Bot._answer_counts = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    State.set_bot_driving(true)
    saved_pace = Bot.PACE_TICKS
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(UI_Engine, "update", function() end)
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
    _tts_mock.restore()
end)

describe("S93 M -- the bot's mulligan", function()
    it("M1. Normal: one early unit -> mulligan; two -> keep", function()
        -- catches: the M1 "keep" still first (no mulligan answer)
        assert.are.equal("mulligan", first(mulligan_d({ KNIGHT, HEAL, RITES, BALANCE, WARD, SHIELD, HEAL })))
        -- catches: a "no unit at all" rule (MIN 1) instead of MIN 2
        assert.are.equal("keep", first(mulligan_d({ KNIGHT, XBOW, RITES, BALANCE, WARD, SHIELD, HEAL })))
    end)

    it("M2. Easy keeps; Hard mulligans", function()
        local h = { KNIGHT, HEAL, RITES, BALANCE, WARD, SHIELD, HEAL }
        Bot.set_level("player1", "easy")
        -- catches: the mulligan applied to Easy (M6-own-2)
        assert.are.equal("keep", first(mulligan_d(h)))
        assert.is_true((Bot._level_hits.player1 or {}).mulligan ~= nil, "the Easy branch is on the canary")
        Bot.set_level("player1", "hard")
        assert.are.equal("mulligan", first(mulligan_d(h)))
    end)

    it("M3. never a second mulligan", function()
        -- catches: the mulligan_count gate missing (a 6-card hand redrawn again)
        assert.are.equal("keep", first(mulligan_d({ KNIGHT, HEAL, RITES, BALANCE, WARD, SHIELD }, 1)))
    end)

    it("M4. a unit the seat cannot pay for by round 2 is not an early unit", function()
        -- Budget at 12 echo: 12 + 4 (round 2) - 10 (the seeker) = 6.
        State.players.player1.echo = 12
        local h = { HERALD, COMMANDER, HEAL, RITES, BALANCE, WARD, SHIELD }
        -- catches: the budget test missing (8 and 6 counted as early)
        -- (the Commander at 6 is payable, the Herald at 8 is not -> 1 early)
        assert.are.equal("mulligan", first(mulligan_d(h)))
        State.players.player1.echo = 20
        assert.are.equal("keep", first(mulligan_d(h)))
        -- 14 + 4 (round 2) - 10 = 8: both payable only with round 2's refresh.
        State.players.player1.echo = 14
        -- catches: the round-2 refresh left out of the budget
        assert.are.equal("keep", first(mulligan_d(h)))
        -- The seeker already on the board is not owed: 12 + 4 = 16 covers both.
        State.players.player1.echo = 12
        State.add_test_unit({ unit_id = "sk", owner = "player1", card_name = SEEKER })
        -- catches: the seeker's cost charged while it is deployed
        assert.are.equal("keep", first(mulligan_d(h)))
        -- An unset tracker never sends a hand back.
        State.units.sk = nil
        State.players.player1.echo = 0
        assert.are.equal("keep", first(mulligan_d({ KNIGHT, XBOW, HEAL, RITES, BALANCE, WARD, SHIELD })))
    end)

    it("M6. no hand to judge -> keep", function()
        -- catches: an empty / missing hand read as "zero early units"
        assert.are.equal("keep", first(mulligan_d({})))
        assert.are.equal("keep", first({ type = "mulligan", player_key = "player1", context = {} }))
    end)

    it("M7. the Easy canary is bumped only when Normal would have mulliganed (#6)", function()
        Bot.set_level("player1", "easy")
        first(mulligan_d({ KNIGHT, XBOW, HEAL, RITES, BALANCE, WARD, SHIELD }))
        -- catches: a canary bumped on every Easy mulligan prompt
        assert.is_nil((Bot._level_hits.player1 or {}).mulligan)
        first(mulligan_d({ KNIGHT, HEAL, RITES, BALANCE, WARD, SHIELD, HEAL }))
        assert.is_true((Bot._level_hits.player1 or {}).mulligan ~= nil)
    end)

    it("M5. the real prompt: the bot's tick answers 'mulligan' through the resolve, and it is counted", function()
        local got = nil
        State.players.player1.hand = { KNIGHT, HEAL, RITES, BALANCE, WARD, SHIELD, HEAL }
        State.set_pending_decision({
            type = "mulligan",
            player_key = "player1",
            context = { mulligan_count = 0, hand = State.players.player1.hand },
            callback = function(choice)
                got = choice
            end,
        })
        Bot._cooldown = 0
        Bot.tick()
        assert.are.equal("mulligan", got)
        assert.are.equal(1, Bot._answer_counts.m6_mulligan_normal)
    end)
end)

describe("S93 B -- the bot's initiative bid", function()
    -- S107 (amended): key "bid_stake" bids by the stake of going first
    -- (PP.bid_card, spec/s107_round_plan_spec.lua); the M6 habit rule pinned
    -- here is the key-off answer.
    before_each(function()
        Bot.TUNE_OFF = { player1 = { bid_stake = true }, player2 = { bid_stake = true } }
    end)
    after_each(function()
        Bot.TUNE_OFF = {}
    end)

    local function behind()
        State.players.player1.mastery = 4
        State.players.player2.mastery = 10
    end

    it("B1. Normal challenger behind on mastery bids its costliest SPARE card", function()
        behind()
        State.players.player1.hand = { HEAL, RITES, BALANCE, WARD, KNIGHT }
        -- catches: the M1 "pass"; a castable or reaction card bid (Ward is 3 too)
        assert.are.equal(BALANCE, first(bid_d("initiative_bid_challenger")))
        State.players.player1.hand = { HEAL, RITES, WARD, KNIGHT }
        assert.are.equal(RITES, first(bid_d("initiative_bid_challenger")))
    end)

    it("B2. not behind -> pass; no spare card -> pass", function()
        State.players.player1.hand = { HEAL, RITES, BALANCE, WARD, KNIGHT }
        State.players.player1.mastery = 10
        State.players.player2.mastery = 10
        -- catches: "behind" read as <= (an even race bids)
        assert.are.equal("pass", first(bid_d("initiative_bid_challenger")))
        behind()
        State.players.player1.hand = { HEAL, WARD, KNIGHT, SHIELD }
        -- catches: any non-unit card bid when nothing is spare
        assert.are.equal("pass", first(bid_d("initiative_bid_challenger")))
    end)

    it("B3. the holder contests by the same rule, else forfeits", function()
        behind()
        State.players.player1.hand = { HEAL, RITES }
        assert.are.equal(RITES, first(bid_d("initiative_bid_holder")))
        State.players.player1.mastery = 12
        assert.are.equal("forfeit", first(bid_d("initiative_bid_holder")))
    end)

    it("B4. Easy passes and forfeits; Hard bids", function()
        behind()
        State.players.player1.hand = { RITES }
        Bot.set_level("player1", "easy")
        -- catches: the bid applied to Easy (M6-own-2)
        assert.are.equal("pass", first(bid_d("initiative_bid_challenger")))
        assert.are.equal("forfeit", first(bid_d("initiative_bid_holder")))
        Bot.set_level("player1", "hard")
        assert.are.equal(RITES, first(bid_d("initiative_bid_challenger")))
    end)

    it("B6. the Easy canary is bumped only when Normal would have bid (#6)", function()
        Bot.set_level("player1", "easy")
        State.players.player1.hand = { RITES }
        State.players.player1.mastery = 10
        State.players.player2.mastery = 10
        first(bid_d("initiative_bid_challenger"))
        -- catches: a canary bumped on every Easy bid prompt
        assert.is_nil((Bot._level_hits.player1 or {}).initiative_bid)
        behind()
        first(bid_d("initiative_bid_challenger"))
        assert.is_true((Bot._level_hits.player1 or {}).initiative_bid ~= nil)
    end)

    it(
        "B7. the PHYSICAL door: the hand card lands on the bid zone, the zone event fires, the confirm is pressed (#2)",
        function()
            behind()
            State.players.player1.color = "Red"
            State.players.player1.hand = { HEAL, RITES }
            State.initiative = "player2"
            -- The zone, off-centre so a hard-coded point cannot pass.
            local zone = {
                getGUID = function()
                    return "s93zone"
                end,
                getPosition = function()
                    return { x = 2, y = 3, z = -1 }
                end,
            }
            local landed = nil
            local card = {
                type = "Card",
                getGUID = function()
                    return "s93bid"
                end,
                getName = function()
                    return RITES
                end,
                getData = function()
                    return { Nickname = RITES }
                end,
                getRotation = function()
                    return { x = 0, y = 0, z = 180 }
                end,
                setRotation = function() end,
                setPosition = function(p)
                    landed = p
                end,
                setPositionSmooth = function() end,
            }
            Bridge._card_owners.s93bid = "player1"
            stub(Bridge, "_bid_zone_guids", { player1 = "s93zone", player2 = "s93zone" })
            stub(Bridge, "highlight_bid_zone", function() end)
            stub(Bridge, "conceal_bid_card", function() end)
            local real_get = getObjectFromGUID
            stub(_G, "getObjectFromGUID", function(g)
                if g == "s93zone" then
                    return zone
                end
                -- S98: the card is now CARRIED (Bot._fly re-resolves its GUID
                -- before every write), so it must resolve like a live one.
                if g == "s93bid" then
                    return card
                end
                return real_get(g)
            end)
            stub(
                _G,
                "Player",
                setmetatable({}, {
                    __index = function(_, colour)
                        return {
                            getHandObjects = function()
                                return colour == "Red" and { card } or {}
                            end,
                        }
                    end,
                })
            )
            local entered, confirms, fallbacks = 0, 0, 0
            local real_enter, real_confirm = onObjectEnterZone, UI_Decision.resolve_bid_confirm
            stub(_G, "onObjectEnterZone", function(...)
                entered = entered + 1
                return real_enter(...)
            end)
            stub(UI_Decision, "resolve_bid_confirm", function(...)
                confirms = confirms + 1
                return real_confirm(...)
            end)
            local real_resolve = Bot._resolve
            stub(Bot, "_resolve", function(...)
                fallbacks = fallbacks + 1
                return real_resolve(...)
            end)
            Bidding.start_initiative_bid(function() end)
            Bot._cooldown = 0
            Bot.tick()
            -- catches: the bid reaching the engine by the card-name fallback
            assert.are.equal(1, entered, "the zone event fired")
            assert.are.equal(1, confirms, "the bid confirm was pressed")
            assert.are.equal(0, fallbacks, "no card-name fallback")
            -- catches: the card placed at a fixed board point, not on the zone.
            -- S98: it lands on open ground on Red's OWN half (-z), measured
            -- from the zone centre: the first Bot.bid_spot (row 5, column 0).
            assert.are.same({ 2, Bot.BID_LAND_Y, -1 - Bot.BID_SPOT_ROWS[1] }, landed)
            assert.are.equal("initiative_bid_holder", State.pending_decision and State.pending_decision.type)
            assert.are.equal(1, Bot._answer_counts.m6_bid_challenger_normal)
        end
    )

    it("B5. the real bid: the challenger's card reaches the holder's prompt, and is counted", function()
        behind()
        State.players.player1.hand = { HEAL, RITES }
        State.initiative = "player2"
        Bidding.start_initiative_bid(function() end)
        assert.are.equal("initiative_bid_challenger", State.pending_decision.type)
        Bot._cooldown = 0
        Bot.tick()
        -- catches: the bid card never delivered (the challenger still asked)
        assert.are.equal("initiative_bid_holder", State.pending_decision and State.pending_decision.type)
        assert.are.equal("player2", State.pending_decision.player_key)
        assert.are.equal(1, Bot._answer_counts.m6_bid_challenger_normal)
    end)

    -- M6 final fix round: the m6_bid_* counters count an ACCEPTED bid only.
    it("B6. a REFUSED bid is not counted: the engine re-asks the same seat", function()
        behind()
        State.players.player1.hand = { HEAL, RITES }
        State.initiative = "player2"
        Bidding.start_initiative_bid(function() end)
        local d = State.pending_decision
        assert.are.equal("initiative_bid_challenger", d.type)
        local ans = Bot.decision_answers(d)[1]
        assert.are.equal("m6_bid_challenger_normal", ans.count_tag, "fixture: the bot bids")
        -- The card leaves the hand between the answer and its delivery: the
        -- engine refuses it (not a card in the hand) and re-raises.
        local hand = State.players.player1.hand
        for i = #hand, 1, -1 do
            if hand[i] == ans.value then
                table.remove(hand, i)
            end
        end
        assert.is_true(Bot._act({ decision = d, pk = "player1" }, ans), "delivered without a fault")
        local p = State.pending_decision
        assert.are.equal("initiative_bid_challenger", p and p.type, "re-asked")
        assert.are.equal("player1", p.player_key)
        assert.are_not.equal(d, p)
        assert.is_nil(Bot._answer_counts.m6_bid_challenger_normal)
    end)
end)
