require("effects.resolution")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("ResolutionStack", function()
    before_each(function()
        ResolutionStack.reset()
    end)

    it("push/pop/peek basic operations", function()
        local entry = { type = "spell", source_id = "test", context = {} }
        assert.is_true(ResolutionStack.push(entry))
        assert.equals(entry, ResolutionStack.peek())
        assert.equals(entry, ResolutionStack.pop())
        assert.is_nil(ResolutionStack.peek())
        assert.is_nil(ResolutionStack.pop())
    end)

    it("tracks depth correctly", function()
        assert.equals(0, ResolutionStack.depth())
        ResolutionStack.push({ type = "a", source_id = "1", context = {} })
        assert.equals(1, ResolutionStack.depth())
        ResolutionStack.push({ type = "b", source_id = "2", context = {} })
        assert.equals(2, ResolutionStack.depth())
        ResolutionStack.pop()
        assert.equals(1, ResolutionStack.depth())
    end)

    it("is_resolving matches type on stack", function()
        ResolutionStack.push({ type = "spell", source_id = "s1", context = {} })
        ResolutionStack.push({ type = "swift", source_id = "s2", context = {} })
        assert.is_true(ResolutionStack.is_resolving("spell"))
        assert.is_true(ResolutionStack.is_resolving("swift"))
        assert.is_false(ResolutionStack.is_resolving("attack"))
    end)

    it("reset clears the stack", function()
        ResolutionStack.push({ type = "a", source_id = "1", context = {} })
        ResolutionStack.push({ type = "b", source_id = "2", context = {} })
        ResolutionStack.reset()
        assert.equals(0, ResolutionStack.depth())
        assert.is_nil(ResolutionStack.peek())
    end)

    it("MAX_DEPTH enforcement rejects push when full", function()
        for i = 1, ResolutionStack.MAX_DEPTH do
            assert.is_true(ResolutionStack.push({ type = "x", source_id = tostring(i), context = {} }))
        end
        assert.equals(ResolutionStack.MAX_DEPTH, ResolutionStack.depth())
        assert.is_false(ResolutionStack.push({ type = "overflow", source_id = "extra", context = {} }))
        assert.equals(ResolutionStack.MAX_DEPTH, ResolutionStack.depth())
    end)

    it("nested push/pop maintains LIFO ordering", function()
        local e1 = { type = "a", source_id = "1", context = {} }
        local e2 = { type = "b", source_id = "2", context = {} }
        local e3 = { type = "c", source_id = "3", context = {} }
        ResolutionStack.push(e1)
        ResolutionStack.push(e2)
        ResolutionStack.push(e3)
        assert.equals(e3, ResolutionStack.pop())
        assert.equals(e2, ResolutionStack.pop())
        assert.equals(e1, ResolutionStack.pop())
    end)
end)
