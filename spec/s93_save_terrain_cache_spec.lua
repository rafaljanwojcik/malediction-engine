-- S93 (live soak, 2026-11-07): a saved game must encode after a Hazardous
-- terrain check. Terrain's `_blob_footprints` cache (terrain.lua, S63) is a
-- MIXED table (`_of` plus 1..n), and TTS's JSON encoder refuses mixed tables
-- ("cannot access field noKeyConversion of userdata<LuaObject>"), so onSave
-- threw on every autosave once any unit had entered a Hazardous piece. The
-- cache is runtime-only (rebuilt on demand); State.serialize must not carry it.
-- Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

require("config")
require("state")
require("events")
require("test_harness")

---True when `t` (or any table under it) mixes positive integer keys with
---other keys -- the shape TTS's JSON.encode rejects.
local function find_mixed(t, path, seen)
    seen = seen or {}
    if type(t) ~= "table" or seen[t] then
        return nil
    end
    seen[t] = true
    local has_int, has_other = false, false
    for k in pairs(t) do
        if type(k) == "number" and k >= 1 and k == math.floor(k) then
            has_int = true
        else
            has_other = true
        end
    end
    if has_int and has_other then
        return path
    end
    for k, v in pairs(t) do
        local hit = find_mixed(v, path .. "." .. tostring(k), seen)
        if hit then
            return hit
        end
    end
    return nil
end

describe("S93 save: the terrain blob-footprint cache stays out of State.serialize", function()
    local square = { { x = -1, z = -1 }, { x = 1, z = -1 }, { x = 1, z = 1 }, { x = -1, z = 1 } }

    before_each(function()
        State.init()
        local fp = { polygons = { square }, origin = { x = 0, y = 1, z = 0 }, rotation_y = 0 }
        State.terrain_pieces = {
            {
                guid = "t1",
                card_name = "Noxious Fleshgardens",
                owner = "player1",
                position = { x = 0, y = 1, z = 0 },
                footprint = fp,
                -- the cache exactly as terrain.lua `_blob_footprints` builds it
                _blob_footprints = { _of = fp, { polygons = { square }, origin = fp.origin, rotation_y = 0 } },
            },
        }
    end)

    it("SC1 drops the cache from the serialized piece and keeps the rest", function()
        local s = State.serialize()
        assert.is_nil(s.terrain_pieces[1]._blob_footprints)
        assert.equals("t1", s.terrain_pieces[1].guid)
        assert.equals("Noxious Fleshgardens", s.terrain_pieces[1].card_name)
        assert.is_table(s.terrain_pieces[1].footprint)
    end)

    it("SC2 the whole serialized state has no mixed table (TTS JSON would refuse it)", function()
        assert.is_nil(find_mixed(State.serialize(), "S"))
    end)

    it("SC3 the live entry keeps its cache (serialize does not mutate State)", function()
        State.serialize()
        assert.is_table(State.terrain_pieces[1]._blob_footprints)
        assert.is_table(State.terrain_pieces[1]._blob_footprints[1])
    end)
end)
