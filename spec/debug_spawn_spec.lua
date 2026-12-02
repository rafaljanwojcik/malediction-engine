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
