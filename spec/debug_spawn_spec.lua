require("config")
require("cards")
require("card_id_map")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("phases")
require("bidding")
require("bridge")

-- Helper: load the generated spawn DB the same way tts_mock loads card_id_map.
local function load_spawn_db()
    local f = loadfile("lua/data/card_spawn_db.lua")
    if f then
        f()
    end
end

require("debug_spawn")
load_spawn_db()
require("debug_overlay")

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

describe("DebugSpawn", function()
    local original_getObjectFromGUID
    local original_spawnObjectData

    before_each(function()
        State.init()
        original_getObjectFromGUID = _G.getObjectFromGUID
        original_spawnObjectData = _G.spawnObjectData
    end)

    after_each(function()
        _G.getObjectFromGUID = original_getObjectFromGUID
        _G.spawnObjectData = original_spawnObjectData
    end)

    describe("find", function()
        it("returns nil + empty candidates when query matches nothing", function()
            local entry, candidates = DebugSpawn.find("zzzzz nonexistent")
            assert.is_nil(entry)
            assert.is_table(candidates)
            assert.are.equal(0, #candidates)
        end)

        it("returns the entry when an exact name matches", function()
            assert.is_not_nil(CARD_SPAWN_DB["Amulet of Vigor"])
            local entry, candidates = DebugSpawn.find("Amulet of Vigor")
            assert.is_not_nil(entry)
            assert.are.equal(3400, entry.card_id)
            assert.is_nil(candidates)
        end)

        it("returns the entry when a case-insensitive substring uniquely matches", function()
            local entry = DebugSpawn.find("amulet of vigor")
            assert.is_not_nil(entry)
            assert.are.equal("Amulet of Vigor", entry.name or "Amulet of Vigor")
        end)

        it("returns nil + candidate list when the query is ambiguous", function()
            -- "amulet" is unique today, but "ar" should hit multiple entries.
            local entry, candidates = DebugSpawn.find("ar")
            assert.is_nil(entry)
            assert.is_table(candidates)
            assert.is_true(#candidates >= 2)
        end)
    end)

    describe("give", function()
        it("returns false + error when the card name is unknown", function()
            local ok, err = DebugSpawn.give("Nonexistent Card", "player1")
            assert.is_false(ok)
            assert.is_string(err)
        end)

        it("returns false + error when the hand zone GUID is missing", function()
            Bridge._hand_zone_guids = { player1 = nil, player2 = nil }
            local ok, err = DebugSpawn.give("Amulet of Vigor", "player1")
            assert.is_false(ok)
            assert.is_string(err)
        end)

        it("returns false + error when the hand zone object cannot be resolved", function()
            Bridge._hand_zone_guids = { player1 = "fakeguid", player2 = nil }
            _G.getObjectFromGUID = function()
                return nil
            end
            local ok, err = DebugSpawn.give("Amulet of Vigor", "player1")
            assert.is_false(ok)
            assert.is_string(err)
        end)

        it("does not call spawnObjectData when the dispatcher rejects a scope mismatch", function()
            -- Amulet of Vigor is an attachment; asking for it as `swift` must
            -- short-circuit before any spawn attempt.
            Bridge._hand_zone_guids = { player1 = "hz0001", player2 = "hz0002" }
            local spawn_called = false
            _G.spawnObjectData = function(_)
                spawn_called = true
                return _tts_mock.make_object({})
            end
            DebugOverlay.handle_chat("!give swift Amulet of Vigor", { color = "Red" })
            assert.is_false(spawn_called)
        end)

        it("does not call spawnObjectData when no player is given", function()
            Bridge._hand_zone_guids = { player1 = "hz0001", player2 = "hz0002" }
            local spawn_called = false
            _G.spawnObjectData = function(_)
                spawn_called = true
                return _tts_mock.make_object({})
            end
            DebugOverlay.handle_chat("!give attachment Amulet of Vigor", nil)
            assert.is_false(spawn_called)
        end)

        it("calls spawnObjectData with CardID + sprite metadata on the happy path", function()
            Bridge._hand_zone_guids = { player1 = "hz0001", player2 = "hz0002" }
            _G.getObjectFromGUID = function()
                return _tts_mock.make_object({
                    guid = "hz0001",
                    getPosition = function()
                        return { x = 10, y = 1, z = -5 }
                    end,
                })
            end
            local captured = nil
            _G.spawnObjectData = function(params)
                captured = params
                return _tts_mock.make_object({})
            end
            local ok, err = DebugSpawn.give("Amulet of Vigor", "player1")
            assert.is_true(ok)
            assert.is_nil(err)
            assert.is_table(captured)
            assert.is_table(captured.data)
            assert.are.equal("Card", captured.data.Name)
            assert.are.equal(3400, captured.data.CardID)
            assert.is_table(captured.data.CustomDeck)
            -- The CustomDeck must be keyed by the sheet_key string (per TTS quirk).
            local custom = captured.data.CustomDeck
            local sheet_key = next(custom)
            assert.are.equal("34", sheet_key)
            assert.is_string(custom[sheet_key].FaceURL)
            assert.is_true(#custom[sheet_key].FaceURL > 0)
            assert.is_string(custom[sheet_key].BackURL)
        end)

        it("appends the card to State.players[pk].hand from the spawn callback", function()
            Bridge._hand_zone_guids = { player1 = "hz0001", player2 = "hz0002" }
            State.players.player1.hand = {}
            _G.getObjectFromGUID = function()
                return _tts_mock.make_object({ guid = "hz0001" })
            end
            _G.spawnObjectData = function(params)
                -- Simulate TTS firing the callback immediately with the new card.
                if params.callback_function then
                    params.callback_function(_tts_mock.make_object({ guid = "newcard1" }))
                end
                return _tts_mock.make_object({ guid = "newcard1" })
            end
            local ok = DebugSpawn.give("Amulet of Vigor", "player1")
            assert.is_true(ok)
            assert.are.equal(1, #State.players.player1.hand)
            assert.are.equal("Amulet of Vigor", State.players.player1.hand[1])
            assert.are.equal("player1", Bridge._card_owners["newcard1"])
        end)
    end)
end)

-- S212 (tooling): the Seeker decks of November 2026 (Nar'Tak, Mad Jonru) are named only in
-- lua/card_id_map_overrides.lua, which scripts/gen_card_spawn_db.py did not read, so `!give` did not know them
-- ("unknown card: Triumph Over Weakness"). The generator now reads the overrides on top of card_id_map.lua and
-- leaves out the cards card_database.json still marks unsupported.
describe("DebugSpawn -- the spawn DB covers every supported in-scope card the mod holds", function()
    require("card_id_map_overrides")
    local SCOPE = { attachment = true, channel = true, swift = true, unit = true }

    it("G1. the Nar'Tak deck's cards and Mad Jonru's supported ones are spawnable", function()
        for _, name in ipairs({
            "Triumph Over Weakness",
            "Anga Pummeler",
            "Anga-Kith Fangs",
            "Speak no Evil",
            "Liastrum Mindcage",
            "Tormented Head",
            "Corpseleech",
            "Abyssal Hybrid",
            "Preserved Atrocity",
            -- S221 / S222 (Mad Jonru stages 9-10)
            "Whispers from the Epitaph",
            "Lobotomy",
            -- S223 / S224 (Mad Jonru stages 11-12)
            "Expropriate",
            "Jonru's Mastercraft",
        }) do
            assert.is_table(CARD_SPAWN_DB[name], name)
        end
        assert.are.equal(19600, CARD_SPAWN_DB["Triumph Over Weakness"].card_id)
        assert.are.equal(92830, CARD_SPAWN_DB["Preserved Atrocity"].card_id, "the highest of 92829 / 92830")
        assert.are.equal(92801, CARD_SPAWN_DB["Lobotomy"].card_id, "the highest of 92800 / 92801")
        assert.are.equal(92820, CARD_SPAWN_DB["Whispers from the Epitaph"].card_id, "the highest of 92819 / 92820")
        assert.are.equal(92821, CARD_SPAWN_DB["Expropriate"].card_id)
        assert.are.equal(92802, CARD_SPAWN_DB["Jonru's Mastercraft"].card_id)
    end)

    it("G2. a card the engine does not support is not in the spawn DB", function()
        -- S224: no card of the Mad Jonru deck is unsupported any more, so the rule is read over the whole DB: every
        -- spawn entry names a card CARD_DB carries (an unsupported card is left out of both by its generator).
        for name in pairs(CARD_SPAWN_DB) do
            assert.is_table(CARD_DB[name], name)
        end
        assert.is_nil(CARD_SPAWN_DB["S224 Synthetic Unsupported Card"])
    end)

    it(
        "G3. census: every CARD_ID_MAP name of an in-scope CARD_DB type is in CARD_SPAWN_DB, and nothing else",
        function()
            local missing = {}
            for _, name in pairs(CARD_ID_MAP) do
                local c = CARD_DB[name]
                if c and SCOPE[c.card_type] and not CARD_SPAWN_DB[name] then
                    missing[name] = true
                end
            end
            local extra = {}
            for name in pairs(CARD_SPAWN_DB) do
                local c = CARD_DB[name]
                if not (c and SCOPE[c.card_type]) then
                    extra[#extra + 1] = name
                end
            end
            assert.are.same({}, missing)
            assert.are.same({}, extra)
        end
    )

    it("G4. DebugSpawn.give hands Triumph Over Weakness to Red", function()
        State.init()
        Bridge._hand_zone_guids = { player1 = "hz0001", player2 = "hz0002" }
        State.players.player1.hand = {}
        local real_get, real_spawn = _G.getObjectFromGUID, _G.spawnObjectData
        local captured
        _G.getObjectFromGUID = function()
            return _tts_mock.make_object({ guid = "hz0001" })
        end
        _G.spawnObjectData = function(params)
            captured = params
            if params.callback_function then
                params.callback_function(_tts_mock.make_object({ guid = "newcard2" }))
            end
            return _tts_mock.make_object({ guid = "newcard2" })
        end
        local ok, err = DebugSpawn.give("Triumph Over Weakness", "player1")
        _G.getObjectFromGUID, _G.spawnObjectData = real_get, real_spawn
        assert.is_true(ok, tostring(err))
        assert.are.equal(19600, captured.data.CardID)
        assert.is_table(captured.data.CustomDeck["196"])
        assert.are.same({ "Triumph Over Weakness" }, State.players.player1.hand)
    end)
end)
