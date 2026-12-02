-- S82 (Stage 3 milestone 2, ruling BOT2-a): the bot rolls its seat's PHYSICAL
-- d20 at one fixed spot per seat and answers with the face that comes up; the
-- virtual d20 (S81 BOT-i) is only the fallback. Same harness as
-- spec/s81_bot_verifier_spec.lua, plus a fake die (TTS userdata is called with
-- `.`, so the fake's methods take no self).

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

local said
local saved_print
local saved = {}

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function raise(ty, pk, got, opts)
    opts = opts or {}
    local d = {
        type = ty,
        player_key = pk,
        context = opts.context or {},
        callback = function(choice)
            table.insert(got, choice == nil and "<nil>" or choice)
        end,
    }
    State.set_pending_decision(d)
    return d
end

local function fake_die(value)
    local die = { resting = false, value = value, dead = false, pos = nil, randomized = 0 }
    die.setPosition = function(p)
        die.pos = p
    end
    die.randomize = function()
        die.randomized = die.randomized + 1
    end
    die.getValue = function()
        return die.value
    end
    die.isDestroyed = function()
        return die.dead
    end
    return die
end

local dice
local function use_dice(red, blue)
    dice = { player1 = red, player2 = blue }
    stub(Bridge, "get_player_die", function(pk)
        return dice[pk]
    end)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = { player2 = true }
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    UI_Decision.reset_seat_cue()
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    _tts_mock.wait_time_defer(true)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.printToAll = saved_print
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- One pass of the die's flight: the minimum air time elapses, then it rests.
local function land(die)
    _tts_mock.wait_time_step()
    die.resting = true
    _tts_mock.wait_settle()
end

-- =========================================================================
describe("S82 BOT2-a -- the bot rolls its physical d20", function()
    it("tosses Blue's die from Blue's fixed spot and answers with the face that comes up", function()
        local blue = fake_die(14)
        use_dice(fake_die(3), blue)
        local got = {}
        raise("die_roll", "player2", got, { context = { reason = "attack" } })
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(1, blue.randomized)
        assert.are.same({ -5.0, 1.4 + Bot.DIE_LIFT, 16.5 }, blue.pos)
        assert.are.equal(0, #got, "nothing is answered while the die is in the air")
        land(blue)
        assert.are.same({ 14 }, got)
        assert.are.equal(1, #lines_with("Blue (Bot) rolls its d20 (attack): 14"))
        assert.are.equal(0, #lines_with("virtual"))
        assert.is_true(Bot._last_roll.physical)
        assert.is_nil(Bot._rolling)
    end)

    it("the red seat (bot vs bot) rolls the RED die at Red's spot", function()
        State.bot_players = { player1 = true }
        local red, blue = fake_die(7), fake_die(19)
        use_dice(red, blue)
        local got = {}
        raise("die_roll", "player1", got, { context = { reason = "attack" } })
        Bot.tick()
        assert.are.equal(1, red.randomized)
        assert.are.equal(0, blue.randomized)
        assert.are.same({ 5.0, 1.4 + Bot.DIE_LIFT, -16.5 }, red.pos)
        land(red)
        assert.are.same({ 7 }, got)
    end)

    it("holds the driver while the die is in the air: tick says 'rolling' and never re-sends", function()
        local blue = fake_die(9)
        use_dice(nil, blue)
        local got = {}
        raise("die_roll", "player2", got)
        assert.are.equal("acted", Bot.tick())
        for _ = 1, Bot.WATCH_TICKS * (Bot.DIE_REROLL_CAP + 2) do
            assert.are.equal("rolling", Bot.tick())
        end
        assert.are.equal(1, blue.randomized, "one toss, however long it flies")
        land(blue)
        assert.are.same({ 9 }, got)
    end)

    it("the terrain-order roll tosses the die of context.roll_for and disarms THAT seat's waiter", function()
        local red, blue = fake_die(2), fake_die(17)
        use_dice(red, blue)
        local human_waiter = function() end
        Combat._roll_waiters = { player1 = human_waiter, player2 = function() end }
        local got = {}
        raise(
            "setup_bid_tiebreak_roll",
            "player1",
            got,
            { context = { roll_for = "player2", label = "TERRAIN ORDER" } }
        )
        stub(Bot, "next_item", function()
            local d = State.pending_decision
            return d and { decision = d, pk = "player2" } or nil
        end)
        Bot.tick()
        assert.are.equal(1, blue.randomized)
        assert.are.equal(0, red.randomized)
        assert.is_nil(Combat._roll_waiters.player2)
        assert.are.equal(human_waiter, Combat._roll_waiters.player1)
        land(blue)
        assert.are.same({ 17 }, got)
        Combat._roll_waiters = {}
    end)
end)

-- =========================================================================
describe("S82 BOT2-a -- every failure falls back to the virtual d20", function()
    it("no die of the seat's tint: the virtual d20 at once, with the reason", function()
        use_dice(fake_die(4), nil)
        local got = {}
        raise("die_roll", "player2", got, { context = { reason = "attack" } })
        Bot.tick()
        assert.are.equal(1, #got)
        assert.is_true(got[1] >= 1 and got[1] <= 20)
        assert.are.equal(1, #lines_with("rolls a virtual d20 (attack; no d20 of its colour on the table)"))
        assert.is_false(Bot._last_roll.physical)
        assert.is_nil(Bot._rolling)
    end)

    it("a die that never rests: the timeout answers with the virtual d20, once", function()
        local blue = fake_die(11)
        use_dice(nil, blue)
        local got = {}
        raise("die_roll", "player2", got)
        Bot.tick()
        _tts_mock.wait_time_step()
        assert.are.equal(1, _tts_mock.wait_pending())
        assert.are.equal(1, _tts_mock.wait_timeout())
        assert.are.equal(1, #got)
        assert.are.equal(1, #lines_with("did not come to rest"))
        assert.is_nil(Bot._rolling)
    end)

    it("a die destroyed mid-flight: the virtual d20, and its face is never read", function()
        local blue = fake_die(12)
        use_dice(nil, blue)
        blue.getValue = function()
            error("read a dead handle")
        end
        local got = {}
        raise("die_roll", "player2", got)
        Bot.tick()
        _tts_mock.wait_time_step()
        blue.dead = true
        _tts_mock.wait_settle()
        assert.are.equal(1, #got)
        assert.are.equal(1, #lines_with("left the table mid-roll"))
    end)

    it("a face outside 1..20 is not an answer", function()
        for _, bad in ipairs({ 0, 21, 2.5, "x" }) do
            local blue = fake_die(bad)
            use_dice(nil, blue)
            local got = {}
            raise("die_roll", "player2", got)
            Bot._watch = nil
            Bot.tick()
            land(blue)
            assert.are.equal(1, #got, tostring(bad))
            assert.are_not.equal(bad, got[1], tostring(bad))
        end
        assert.are.equal(4, #lines_with("showed no face"))
    end)

    it("S95: a LOCKED die (a clone source) is not rolled: the virtual d20, with the reason", function()
        -- Live S95 soak: with the seat's cloned die gone, Bridge.get_player_die
        -- fell back to the locked off-table source; a locked die never tumbles,
        -- so both seats read 20 forever and the terrain-order tiebreak looped.
        local blue = fake_die(20)
        blue.locked = true
        use_dice(nil, blue)
        local got = {}
        raise("die_roll", "player2", got)
        Bot.tick()
        assert.are.equal(1, #got)
        assert.are.equal(0, blue.randomized, "a locked die is never tossed")
        assert.is_nil(blue.pos, "...nor moved onto the table")
        assert.are.equal(1, #lines_with("its d20 is locked"))
        assert.is_nil(Bot._rolling)
    end)

    it("a die that cannot be tossed: the virtual d20", function()
        local blue = fake_die(5)
        blue.randomize = function()
            error("no physics")
        end
        use_dice(nil, blue)
        local got = {}
        raise("die_roll", "player2", got)
        Bot.tick()
        assert.are.equal(1, #got)
        assert.are.equal(1, #lines_with("could not be rolled"))
        assert.is_nil(Bot._rolling)
    end)
end)

-- =========================================================================
describe("S82 BOT2-a -- the roll answers only the decision it was rolled for", function()
    it("a decision answered or replaced mid-flight: the landed face answers nothing, the latch drops", function()
        local blue = fake_die(6)
        use_dice(nil, blue)
        local got = {}
        local d = raise("die_roll", "player2", got)
        Bot.tick()
        local other = {}
        local d2 = raise("die_roll", "player2", other)
        assert.are_not.equal(d, d2)
        -- The latch drops and the NEW table gets its own toss; the first
        -- toss's landing is ignored (its token was superseded).
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(2, blue.randomized)
        land(blue)
        assert.are.equal(0, #got)
        assert.are.same({ 6 }, other)
        assert.are.equal(1, #lines_with("rolls its d20: 6"))
    end)

    it("answered elsewhere with no tick before the landing: the face never reaches the NEXT decision", function()
        -- Reaches ONLY the identity guard: the roll's token is still current
        -- (no tick ran, nothing restarted), but the table it was rolled for
        -- is gone and another one is pending.
        local blue = fake_die(6)
        use_dice(nil, blue)
        local got = {}
        raise("die_roll", "player2", got)
        Bot.tick()
        State.resolve_decision(13)
        local other = {}
        raise("die_roll", "player2", other)
        land(blue)
        assert.are.same({ 13 }, got)
        assert.are.equal(0, #other, "the landed face answered a decision it was not rolled for")
    end)

    it("Bot.stop mid-flight drops the roll: the landing answers nothing", function()
        local blue = fake_die(8)
        use_dice(nil, blue)
        local got = {}
        raise("die_roll", "player2", got)
        Bot.tick()
        Bot.stop()
        assert.is_nil(Bot._rolling)
        land(blue)
        assert.are.equal(0, #got)
    end)
end)
