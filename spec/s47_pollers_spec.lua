-- S47 (S46 carry-over 2): dead-handle cover for the two `Wait.condition` pollers
-- that read a TTS HANDLE every frame -- the bid-card release poll
-- (`Bridge.conceal_bid_card`) and the die-settle poll (`Combat._on_die_settled`).
--
-- The new-game teardown destroys game 1's dice and cards while these polls may
-- still be queued. Measured 2026-09-26 (m1): on a destroyed object only
-- `isDestroyed()` / `getGUID()` are safe from a later frame; any other method
-- or field read is a CLR NullReferenceException that BYPASSES pcall. The fakes
-- here follow spec/s46_teardown_spec.lua's F8 example: after `end_frame()` every
-- read but those two throws and counts in `_dead_reads`.
--
-- Both examples capture the (toRunFunc, conditionFunc) pair from a stubbed
-- `Wait.condition`, destroy the object, end the frame, and then drive the pair
-- the way TTS would on the next frame.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.effects.registry")
require("lua.effects.stat_mods")
require("lua.phases")
require("lua.movement")
require("lua.geometry")
require("lua.engagement")
require("lua.combat")
require("lua.bridge")

describe("S47 dead-handle pollers", function()
    local captured -- { run = fn, cond = fn } per Wait.condition call

    ---A handle that models m1. `fields` are read through __index (held_by_color,
    ---resting, name); every other method counts a dead read once `_gone`.
    local function fake(guid, fields, methods)
        local o = { _dead_reads = 0, _gone = false }
        local function touched()
            if o._gone then
                o._dead_reads = o._dead_reads + 1
                error("CLR NullReferenceException (dead handle, later frame)")
            end
        end
        setmetatable(o, {
            __index = function(_, k)
                if fields[k] ~= nil then
                    touched()
                    return fields[k]
                end
                return nil
            end,
        })
        o.getGUID = function()
            return guid
        end
        o.isDestroyed = function()
            return o._gone
        end
        for name, fn in pairs(methods or {}) do
            o[name] = function(...)
                touched()
                return fn(...)
            end
        end
        return o
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        captured = {}
        _G.Wait.condition = function(run, cond)
            table.insert(captured, { run = run, cond = cond })
        end
    end)

    after_each(function()
        Combat._roll_waiters = {}
        Bridge._bid_card_objects = { player1 = nil, player2 = nil }
        _tts_mock.restore()
    end)

    it("the bid-card release poll ends on a card the teardown destroyed, without touching it", function()
        local flips = 0
        local card = fake("bid1", { held_by_color = "Red" }, {
            getRotation = function()
                return { x = 0, y = 180, z = 0 }
            end,
            setRotation = function()
                flips = flips + 1
            end,
        })
        Bridge.store_bid_card("player1", card)

        assert.is_true(Bridge.conceal_bid_card(card))
        assert.are.equal(1, #captured, "fixture: the release poll was queued")
        assert.are.equal(1, flips, "fixture: the immediate conceal flip")
        assert.is_false(captured[1].cond(), "fixture: a held card keeps the poll waiting")

        card._gone = true -- destroyed, and the frame ended
        card._dead_reads = 0

        local ok_c, done = pcall(captured[1].cond)
        assert.is_true(ok_c, "the condition threw on a destroyed card: " .. tostring(done))
        assert.is_true(done, "the poll did not end on a destroyed card")
        assert.has_no.errors(captured[1].run)
        assert.are.equal(0, card._dead_reads, "the poll read a destroyed bid card")
        assert.are.equal(1, flips, "the release flip was issued on a destroyed card")
    end)

    it("the die-settle poll ends on a die the teardown destroyed, without calling the waiter", function()
        local waited = nil
        Combat._roll_waiters = {
            player1 = function(v)
                waited = v
            end,
        }
        local die = fake("die1", { name = "Die_20", resting = false }, {
            getColorTint = function()
                return { r = 1, g = 0, b = 0 }
            end,
            getValue = function()
                return 17
            end,
        })

        Combat._on_die_settled(die)
        assert.are.equal(1, #captured, "fixture: the settle poll was queued")
        assert.is_false(captured[1].cond(), "fixture: a rolling die keeps the poll waiting")

        die._gone = true -- destroyed, and the frame ended
        die._dead_reads = 0

        local ok_c, done = pcall(captured[1].cond)
        assert.is_true(ok_c, "the condition threw on a destroyed die: " .. tostring(done))
        assert.is_true(done, "the poll did not end on a destroyed die")
        assert.has_no.errors(captured[1].run)
        assert.are.equal(0, die._dead_reads, "the poll read a destroyed die")
        assert.is_nil(waited, "the waiter was called with a value from a destroyed die")
    end)
end)
