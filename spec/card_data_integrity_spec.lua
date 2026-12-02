require("config")
require("cards")
require("card_id_map")

-- Card-name data must stay ASCII. Names are matched byte-for-byte against the
-- mod's standee / card Nickname (both authored in plain ASCII) during deploy
-- (see Bridge resolve-name → CARD_ID_MAP → CARD_DB, and Bridge.standee_name_matches
-- in lua/bridge.lua — the single source of truth since main.lua's private copy was
-- deleted).
-- A scrape that introduces curly/smart punctuation — or, worse, mojibake from a
-- mis-decoded UTF-8 round-trip — breaks the match and a standee can't be deployed.
-- (Regression: "Sek'Takar, Scarred Arsonist" was stored as "Sek<mojibake>Takar".)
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

describe("Card data integrity", function()
    local function has_non_ascii(s)
        for i = 1, #s do
            if string.byte(s, i) > 127 then
                return true
            end
        end
        return false
    end

    it("every CARD_DB card name is ASCII", function()
        for name, _ in pairs(CARD_DB) do
            assert.is_false(has_non_ascii(name), "non-ASCII CARD_DB name: " .. name)
        end
    end)

    it("every CARD_ID_MAP name is ASCII", function()
        for _, name in pairs(CARD_ID_MAP) do
            assert.is_false(has_non_ascii(name), "non-ASCII CARD_ID_MAP name: " .. name)
        end
    end)

    it("resolves Sek'Takar with a plain ASCII apostrophe in both maps", function()
        assert.is_not_nil(CARD_DB["Sek'Takar, Scarred Arsonist"])
        assert.equals("Sek'Takar, Scarred Arsonist", CARD_ID_MAP[17831])
    end)

    -- Every physical CardID must resolve to a real CARD_DB entry. A map value
    -- that isn't a CARD_DB key is a dangling CardID: dropping that sprite makes
    -- deploy fail with "card not found in database". Misspellings are the usual
    -- cause (e.g. CardID 11700 "Muq'Tovar" vs CARD_DB "Muq'Tovor").
    it("every CARD_ID_MAP name resolves to a CARD_DB key", function()
        local dangling = {}
        for cid, name in pairs(CARD_ID_MAP) do
            if CARD_DB[name] == nil then
                dangling[#dangling + 1] = tostring(cid) .. " => " .. name
            end
        end
        table.sort(dangling)
        assert.are.equal(0, #dangling, "dangling CardID(s) not in CARD_DB: " .. table.concat(dangling, ", "))
    end)
end)
