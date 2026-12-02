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

describe("CARD_ID_MAP", function()
    it("is defined as a non-empty table", function()
        assert.is_table(CARD_ID_MAP)
        local count = 0
        for _ in pairs(CARD_ID_MAP) do
            count = count + 1
        end
        assert.is_true(count > 50, "expected >50 entries, got " .. count)
    end)

    it("keys are integers and values are non-empty strings", function()
        for k, v in pairs(CARD_ID_MAP) do
            assert.equals("number", type(k))
            assert.equals(k, math.floor(k))
            assert.equals("string", type(v))
            assert.is_true(#v > 0, "empty name for CardID " .. tostring(k))
        end
    end)
end)
