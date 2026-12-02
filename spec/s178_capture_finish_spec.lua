-- S178 speed fixes, the capture's `finish` (the final join of the snapshot text: about 100 KB, a few copies; 2 ms
-- median, 11-16 ms max native in the chained games). It used to run in the same frame as the last encode step;
-- now it is a step of its own (the next frame), so a frame holds at most one of them. A join of one string cannot be
-- cut by a time budget, so this is as far as `finish` goes under the capture's budget. The text is unchanged.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("phases")
require("movement")
require("geometry")
require("engagement")
require("bridge")
require("main")
require("bot")
require("agent_view")
require("agent_snapshot")

local SN = AgentSnapshot

describe("S178 the capture's finish runs in a frame of its own", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        AgentView.zz_finish_probe = { a = 1, b = { 2, 3 }, c = "x" }
    end)
    after_each(function()
        AgentView.zz_finish_probe = nil
        _tts_mock.restore()
    end)

    local function sliced(budget)
        local frames, frame = {}, 0
        local real_step, real_finish = SN.step, SN.finish
        local done_at, finish_at = nil, nil
        SN.step = function(job, b)
            local r = real_step(job, b)
            if r == "done" then
                done_at = frame
            end
            return r
        end
        SN.finish = function(job)
            finish_at = frame
            return real_finish(job)
        end
        local text = nil
        local ok, err = pcall(function()
            frame = 1
            SN.capture_async({ seat = "player2", facts = false }, function(fn)
                frames[#frames + 1] = fn
            end, function(t)
                text = t
            end, budget)
            while #frames > 0 do
                frame = frame + 1
                table.remove(frames, 1)()
            end
        end)
        SN.step, SN.finish = real_step, real_finish
        assert.is_true(ok, tostring(err))
        return text, done_at, finish_at
    end

    it("CF1. the last encode step and the finish are two frames; the text is the one-call capture's", function()
        local whole = SN.capture({ seat = "player2", facts = false })
        for _, budget in ipairs({ 7, 50, 100000 }) do
            local text, done_at, finish_at = sliced(budget)
            assert.are.equal(whole, text)
            assert.is_number(done_at)
            assert.is_number(finish_at)
            assert.is_true(finish_at > done_at, "finish in frame " .. finish_at .. ", last step in " .. done_at)
        end
    end)

    it("CF2. a cancelled capture does not finish; a finish that throws ends it with no text", function()
        local frames = {}
        local got = "none"
        local job = SN.capture_async({ seat = "player2", facts = false }, function(fn)
            frames[#frames + 1] = fn
        end, function(t)
            got = t
        end, 100000)
        -- the steps up to the last encode (the finish frame is then the one left), then cancel before it
        while #frames > 0 and not job.encoded do
            table.remove(frames, 1)()
        end
        assert.is_true(job.encoded)
        assert.are.equal(1, #frames)
        job.cancel = true
        while #frames > 0 do
            table.remove(frames, 1)()
        end
        assert.are.equal("none", got)
        -- a throwing finish
        local real = SN.finish
        SN.finish = function()
            error("boom")
        end
        got = "none"
        SN.capture_async({ seat = "player2", facts = false }, function(fn)
            frames[#frames + 1] = fn
        end, function(t)
            got = t
        end, 100000)
        local ok = pcall(function()
            while #frames > 0 do
                table.remove(frames, 1)()
            end
        end)
        SN.finish = real
        assert.is_true(ok)
        assert.is_nil(got)
    end)
end)
