-- S174 (live drive 3, LD3-1): a remote seat's bid answer is refused as a bare
-- "unchanged" (setup bid, initiative bids; it cost the agent an initiative).
--
-- The path: the agent's bid answer is a row whose delivery is Bot._deliver_bid
-- (lua/agent_view.lua send_delivery): the card is CARRIED to the bid zone
-- (Bot._fly), the zone event raises the confirm dialog, the confirm resolves the
-- bid. Every exit of the carry that is not the bid going through -- another
-- writer took the card ("taken"), Bot.tick's latch cap ("abandoned"), a fault in
-- the zone event or the confirm ("failed"), a restart of the loop ("aborted") --
-- used to unwind the card to the hand and leave the decision pending, and the
-- remote watchdog then refused the answer as "unchanged" with no reason.
--
-- Now (bot.lua _deliver_bid remote_make): a remote seat's accepted bid is
-- always made -- the card where a confirmed bid leaves it (face-down at the
-- spot, unlocked, in the bid slot) and the bid resolved; the watchdog never runs
-- while that decision's carry is in flight; a refusal that still happens names
-- its reason. The bot's own (non-remote) bids are unchanged (spec/s98).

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

local RITES = "Rites of Might" -- channel 2: a non-unit card
local HEAL = "Healing Light"

local objs
local saved = {}
local sent

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

---Blue (player2) holds RITES as a physical card in its hand; the shared bid
---zone sits at the battlefield centre (the s98 world).
local function bid_world()
    State.players.player2.color = "Blue"
    State.players.player2.hand = { RITES, HEAL }
    local zone = {
        getGUID = function()
            return "s174zone"
        end,
        getPosition = function()
            return { x = 0, y = 1.5, z = 0 }
        end,
    }
    local card = { type = "Card", locked = false, destroyed = false, writes = {} }
    card.pos = { x = 6, y = 3, z = 21 }
    card.rot = { x = 0, y = 180, z = 0 }
    card.getGUID = function()
        return "s174bid"
    end
    card.getName = function()
        return RITES
    end
    card.getData = function()
        return { Nickname = RITES }
    end
    card.getPosition = function()
        return { x = card.pos.x, y = card.pos.y, z = card.pos.z }
    end
    card.getRotation = function()
        return { x = card.rot.x, y = card.rot.y, z = card.rot.z }
    end
    card.setRotation = function(r)
        card.rot = { x = r.x or r[1], y = r.y or r[2], z = r.z or r[3] }
    end
    card.setPosition = function(p)
        card.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        table.insert(card.writes, { x = card.pos.x, y = card.pos.y, z = card.pos.z })
    end
    card.setPositionSmooth = function(p)
        card.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        card.smooth_to = { card.pos.x, card.pos.y, card.pos.z }
    end
    card.setLock = function(b)
        card.locked = b
    end
    card.isDestroyed = function()
        return card.destroyed
    end
    Bridge._card_owners.s174bid = "player2"
    stub(Bridge, "_bid_zone_guids", { player1 = "s174zone", player2 = "s174zone" })
    stub(Bridge, "_hand_zone_guids", { player1 = "s174hand1", player2 = "s174hand" })
    stub(Bridge, "highlight_bid_zone", function() end)
    stub(Bridge, "conceal_bid_card", function() end)
    objs.s174zone = zone
    objs.s174bid = card
    objs.s174hand = {
        getPosition = function()
            return { x = 6, y = 3, z = 21 }
        end,
    }
    stub(
        _G,
        "Player",
        setmetatable({}, {
            __index = function(_, colour)
                return {
                    getHandObjects = function()
                        return (colour == "Blue" and not card.destroyed) and { card } or {}
                    end,
                }
            end,
        })
    )
    return card
end

---Blue is a REMOTE seat (a bot seat whose choices the agent makes) with the
---agent side's bid row: the card carried (Bot._deliver_bid), as AV's.
local function remote_blue()
    State.bot_players = { player2 = true }
    State.remote_players = { player2 = true }
    Bot.set_remote_options(function()
        return {
            {
                label = "bid " .. RITES,
                kind = "bid",
                value = RITES,
                deliver = function(dd)
                    Bot._deliver_bid(dd, RITES)
                end,
            },
        }
    end)
    Bot.set_remote_sink(function(p)
        table.insert(sent, p)
    end)
end

local function setup_bid_prompt()
    local got = {}
    State.set_pending_decision({
        type = "setup_bid",
        player_key = "player2",
        context = {},
        callback = function(choice)
            table.insert(got, choice)
        end,
    })
    return got
end

local function step_until(pred, cap)
    for _ = 1, cap or 400 do
        if pred and pred() then
            return
        end
        if _tts_mock.wait_time_pending() == 0 then
            return
        end
        _tts_mock.wait_time_step()
    end
end

---The packet sent, then the agent's answer "1" (the bid), delivered.
local function answer_bid()
    assert.are.equal("remote", Bot.tick())
    assert.are.equal(1, #sent, "PRECONDITION: the bid reached the agent")
    local ok, why = Bot.remote_answer(sent[1].id, sent[1].gen, { code = "1" })
    assert.is_true(ok, tostring(why))
    assert.is_not_nil(Bot._bidding, "PRECONDITION: the card is being carried")
    assert.is_true(Bot._bidding.remote, "PRECONDITION: the carry is the remote seat's")
end

---Where a confirmed bid leaves the card: face-down at the spot, unlocked, in
---the seat's bid slot.
local function left_as_confirmed(card, why)
    assert.are.equal(card, Bridge._bid_card_objects.player2, why .. ": in the bid slot")
    assert.are.equal(180, card.rot.z, why .. ": face-down")
    assert.is_false(card.locked, why .. ": unlocked")
    local spot = Bot._last_bid.spot
    assert.are.same(
        { spot[1], Bot.BID_LAND_Y, spot[2] },
        { card.pos.x, card.pos.y, card.pos.z },
        why .. ": at the spot"
    )
end

---Ticks past the watch: no refusal reaches the agent.
local function no_refusal(why)
    for _ = 1, Bot.WATCH_TICKS + 3 do
        Bot.tick()
    end
    assert.are.equal(1, #sent, why .. ": no packet after the answer (no refusal)")
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.terrain_pieces = {}
    objs = {}
    sent = {}
    _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
        local o = objs[g]
        if o and o.destroyed then
            return nil
        end
        return o
    end
    _G.printToAll = function() end -- luacheck: ignore 122
    Bot._answer_counts = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot._remote_reset()
    Bot._carrying = nil
    Bot._bidding = nil
    Bot._last_bid = nil
    Bot._watch = nil
    Bot._cooldown = 0
    State.set_bot_driving(true)
    stub(Bot, "PACE_TICKS", 0)
    UI_Decision.hide()
    UI_Decision.reset_pending_confirms()
    stub(UI_Engine, "update", function() end)
    _tts_mock.wait_time_defer(true)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.set_remote_sink(nil)
    Bot.set_remote_options(nil)
    Bot._remote_reset()
    Bot._bidding = nil
    State.remote_players = {}
    State.bot_players = {}
    State.pending_decision = nil
    State.set_bot_driving(false)
    UI_Decision.reset_pending_confirms()
    Bridge._bid_card_objects.player1 = nil
    Bridge._bid_card_objects.player2 = nil
    Bridge._card_owners.s174bid = nil
    _tts_mock.restore()
end)

describe("S174 LD3-1: a remote seat's bid answer always ends in the bid being made", function()
    it("B1. the healthy carry: confirmed through the dialog, no refusal", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        answer_bid()
        step_until(function()
            return #got > 0
        end)
        assert.are.same({ RITES }, got)
        assert.are.equal("confirmed", Bot._last_bid.outcome)
        assert.is_nil(Bot._last_bid.fallback)
        left_as_confirmed(card, "confirmed")
        no_refusal("confirmed")
    end)

    it("B2. another writer takes the card mid-flight: the bid is made, the card as a confirmed bid's", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        answer_bid()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        card.pos = { x = 6, y = 3, z = 21 } -- the hand took it back
        step_until(nil)
        -- catches: "taken" left the decision pending and the watchdog refused "unchanged"
        assert.are.same({ RITES }, got)
        assert.are.equal("resolved", Bot._last_bid.outcome)
        assert.are.equal("taken", Bot._last_bid.fallback)
        assert.is_nil(Bot._bidding)
        left_as_confirmed(card, "taken")
        no_refusal("taken")
    end)

    it("B3. Bot.tick's latch cap mid-flight (a slow table): the bid is made", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        answer_bid()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        local bd = Bot._bidding
        bd.ticks = Bot.BID_TICK_CAP
        bd.seen_writes = bd.fl.writes
        Bot.tick()
        -- catches: "abandoned" unwinding the card to the hand with the decision pending
        assert.are.same({ RITES }, got)
        assert.are.equal("abandoned", Bot._last_bid.fallback)
        assert.are.equal("resolved", Bot._last_bid.outcome, "the tick keeps the bid's own record")
        left_as_confirmed(card, "abandoned")
        local n = #card.writes
        step_until(nil)
        assert.are.equal(n, #card.writes, "the flight stopped")
        assert.are.same({ RITES }, got, "made once")
        no_refusal("abandoned")
    end)

    it("B4. the zone event throws: the bid is made", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        stub(_G, "onObjectEnterZone", function()
            error("spec: the zone handler broke")
        end)
        answer_bid()
        step_until(nil)
        assert.are.same({ RITES }, got)
        assert.are.equal("failed", Bot._last_bid.fallback)
        left_as_confirmed(card, "failed")
        no_refusal("failed")
    end)

    it("B5. the dialog's confirm throws: the dialog is cleared and the bid is made by name", function()
        bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        local real_confirm = UI_Decision.resolve_bid_confirm
        stub(UI_Decision, "resolve_bid_confirm", function(choice)
            if choice == "confirm" then
                error("spec: the confirm broke")
            end
            return real_confirm(choice)
        end)
        answer_bid()
        step_until(nil)
        assert.are.same({ RITES }, got)
        assert.are.equal("failed", Bot._last_bid.fallback)
        assert.is_false(UI_Decision.is_bid_confirm_active(), "no dialog left to confirm another card")
        no_refusal("confirm failed")
    end)

    it("B6. the loop restarted mid-flight (Bot._gen moved), the seat still remote: the bid is made", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        answer_bid()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        Bot._gen = Bot._gen + 1
        step_until(nil)
        assert.are.same({ RITES }, got)
        assert.are.equal("aborted", Bot._last_bid.fallback)
        left_as_confirmed(card, "aborted")
    end)

    it("B7. the zone event raised no dialog: the card goes into the bid slot before the bid by name", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        stub(_G, "onObjectEnterZone", function() end)
        answer_bid()
        step_until(function()
            return #got > 0
        end)
        assert.are.same({ RITES }, got)
        assert.are.equal("resolved", Bot._last_bid.outcome)
        -- catches: a card bid by name left face-down on the table outside the slot (never recorded, never banished)
        left_as_confirmed(card, "no dialog")
    end)

    it("B8. the seat handed to a human mid-flight: unwound as before (no bid for the human)", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        answer_bid()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        State.bot_players = {}
        step_until(nil)
        assert.are.equal(0, #got)
        assert.are.equal("aborted", Bot._last_bid.outcome)
        assert.is_nil(Bot._last_bid.fallback)
        assert.are.same({ 6, 3, 21 }, { card.pos.x, card.pos.y, card.pos.z }, "back in the hand")
        assert.are.equal(0, card.rot.z, "face-up")
    end)

    it("B9. a remote carry whose latch another bid replaced goes back to the hand, never frozen", function()
        local card = bid_world()
        remote_blue()
        local got = setup_bid_prompt()
        answer_bid()
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        assert.is_true(card.locked, "PRECONDITION: in flight, locked")
        local d = State.pending_decision
        Bot._bidding = { token = {}, pk = "player2", decision = d, ticks = 0 }
        step_until(nil)
        assert.are.equal(0, #got, "the replacing bid makes the bid, not this one")
        assert.is_false(card.locked)
        assert.are.same({ 6, 3, 21 }, { card.pos.x, card.pos.y, card.pos.z })
        Bot._bidding = nil
    end)

    it("B10. the watchdog never refuses while that decision's carry is in flight", function()
        bid_world()
        remote_blue()
        setup_bid_prompt()
        answer_bid()
        local cur = Bot._remote.cur
        assert.is_true(cur.delivered, "PRECONDITION: the answer is out")
        local item = Bot.next_item()
        for _ = 1, Bot.WATCH_TICKS * 3 do
            Bot._remote_step(item, cur.key)
        end
        -- catches: the watch counting (and refusing "unchanged") during a slow carry
        assert.are.equal(1, #sent)
        assert.are.equal(0, cur.wait)
    end)

    it("B11. a bid that still cannot be made is refused with its reason, never a bare 'unchanged'", function()
        local card = bid_world()
        remote_blue()
        setup_bid_prompt()
        stub(_G, "onObjectEnterZone", function() end)
        stub(Bot, "_resolve", function()
            error("spec: the bid door broke")
        end)
        answer_bid()
        step_until(nil)
        assert.are.equal(2, #sent, "one refusal")
        assert.is_true(sent[2].refused)
        assert.truthy(sent[2].reason:find("the bid failed", 1, true), sent[2].reason)
        assert.truthy(sent[2].reason:find("spec: the bid door broke", 1, true), sent[2].reason)
        -- nothing was bid: the card is back in the hand, face-up, the slot clear
        assert.are.equal("failed", Bot._last_bid.outcome)
        assert.is_nil(Bridge._bid_card_objects.player2)
        assert.are.equal(0, card.rot.z, "face-up")
        assert.are.same({ 6, 3, 21 }, card.smooth_to, "sent to the hand")
    end)

    it("B12. the watchdog's reason names a bid carry that ended on the decision", function()
        local d = { type = "setup_bid", player_key = "player2" }
        Bot._last_bid = { pk = "player2", decision = d, outcome = "stale" }
        local why = Bot._RM.unchanged_reason({ decision = d, pk = "player2" })
        assert.are.equal(
            "unchanged: the bid card's carry ended (stale) and the bid was not made; nothing was spent: "
                .. "answer the bid again",
            why
        )
        local other = Bot._RM.unchanged_reason({ decision = { type = "x" }, pk = "player2" })
        assert.are.equal(
            "unchanged: the answer was carried out, but the same decision was still pending 3 s later",
            other
        )
    end)

    it("B13. the bot's OWN bid taken mid-flight is unchanged: left there, nothing made", function()
        local card = bid_world()
        State.bot_players = { player2 = true }
        -- the M6 habit rule (the cheapest non-unit card, RITES), as spec/s98
        stub(Bot, "TUNE_OFF", { player1 = { bid_stake = true }, player2 = { bid_stake = true } })
        local got = setup_bid_prompt()
        assert.are.equal("acted", Bot.tick())
        assert.is_false(Bot._bidding.remote)
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        card.pos = { x = -4, y = 1.1, z = 12 }
        step_until(nil)
        assert.are.equal("taken", Bot._last_bid.outcome)
        assert.are.equal(0, #got)
        assert.are.same({ -4, 1.1, 12 }, { card.pos.x, card.pos.y, card.pos.z })
    end)
end)
