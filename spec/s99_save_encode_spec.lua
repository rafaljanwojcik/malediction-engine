-- S99 backlog item 5 (compute cost): the save.
--
-- Measured live (a bot-vs-bot game, round 4): TTS calls onSave about every 10
-- seconds (40 times in 432 s), and one save took 0.215 s with the game frozen
-- (worst 0.46). Where it went:
--   * JSON.encode of the state: 0.130 s, of which 0.095 s is `terrain_pieces`
--     -- 32 378 of the save's 40 467 characters, the terrain outlines, which do
--     not change once terrain is placed;
--   * EngineMode.on_save wrapping the engine's 40 000-character string inside
--     the combined save (escaping every quote in it): 0.060 s.
--
-- State.encode_save encodes `terrain_pieces` once and splices that text into
-- every later save for as long as the pieces are deep-equal to the ones it
-- encoded (0.025 s to compare, against 0.095 s to encode). EngineMode.on_save
-- returns its last text again when neither side's string changed.
--
-- The text must decode to exactly what a plain JSON.encode(data) decodes to.
require("config")
require("state")
require("events")
require("engine_mode")

---A small real JSON encoder / decoder pair (the mock's are placeholders).
local function enc(v)
    local t = type(v)
    if t == "nil" then
        return "null"
    elseif t == "number" or t == "boolean" then
        return tostring(v)
    elseif t == "string" then
        return '"'
            .. v:gsub('[%c"\\]', function(c)
                return string.format("\\u%04x", c:byte())
            end)
            .. '"'
    end
    local n = #v
    local is_array = n > 0
    for k in pairs(v) do
        if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then
            is_array = false
        end
    end
    local parts = {}
    if is_array then
        for i = 1, n do
            parts[i] = enc(v[i])
        end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do
        keys[#keys + 1] = tostring(k)
    end
    table.sort(keys)
    for i, k in ipairs(keys) do
        parts[i] = enc(k) .. ":" .. enc(v[k] == nil and v[tonumber(k)] or v[k])
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function dec(s)
    local pos = 1
    local value
    local function ws()
        pos = s:find("%S", pos) or (#s + 1)
    end
    local function str()
        local out = {}
        pos = pos + 1
        while s:sub(pos, pos) ~= '"' do
            local c = s:sub(pos, pos)
            if c == "\\" then
                out[#out + 1] = string.char(tonumber(s:sub(pos + 2, pos + 5), 16))
                pos = pos + 6
            else
                out[#out + 1] = c
                pos = pos + 1
            end
        end
        pos = pos + 1
        return table.concat(out)
    end
    function value()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            local o = {}
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "}" then
                pos = pos + 1
                return o
            end
            while true do
                ws()
                local k = str()
                ws()
                pos = pos + 1
                o[k] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "}" then
                    return o
                end
            end
        elseif c == "[" then
            local a = {}
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "]" then
                pos = pos + 1
                return a
            end
            while true do
                a[#a + 1] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "]" then
                    return a
                end
            end
        elseif c == '"' then
            return str()
        end
        local lit = s:match("^[%w%.%-%+]+", pos)
        pos = pos + #lit
        if lit == "true" then
            return true
        elseif lit == "false" then
            return false
        elseif lit == "null" then
            return nil
        end
        return tonumber(lit)
    end
    return value()
end

local function terrain(n, jitter)
    local out = {}
    for i = 1, n do
        out[i] = {
            guid = "t" .. i,
            name = "Piece " .. i,
            position = { i * 1.5, 1, -i + (jitter or 0) },
            footprint = { polygons = { { { 0, 0 }, { 1.25, 0 }, { 1.25, 2.5 }, { 0, 2.5 } } }, rotation_y = 90 },
        }
    end
    return out
end

local function data_with(pieces, round)
    return {
        round = round or 1,
        current_phase = "action",
        units = { u1 = { health = 7, owner = "player1" } },
        terrain_pieces = pieces,
        flow = { kind = "none" },
    }
end

describe("S99 -- State.encode_save", function()
    local real_encode, calls, had_pieces

    before_each(function()
        real_encode = JSON.encode
        calls = {}
        had_pieces = {}
        _G.JSON.encode = function(v)
            calls[#calls + 1] = v
            -- read NOW: encode_save puts the pieces back on the table afterwards
            had_pieces[#calls] = type(v) == "table" and v.terrain_pieces ~= nil
            return enc(v)
        end
        State._save_terrain_cache = nil
    end)

    after_each(function()
        _G.JSON.encode = real_encode
        State._save_terrain_cache = nil
    end)

    it("decodes to exactly what a plain encode decodes to", function()
        local d = data_with(terrain(4))
        assert.are.same(dec(enc(d)), dec(State.encode_save(d)))
    end)

    it("leaves the table it was given as it found it", function()
        local pieces = terrain(3)
        local d = data_with(pieces)
        State.encode_save(d)
        assert.are.equal(pieces, d.terrain_pieces)
    end)

    it("encodes unchanged terrain ONCE across saves, and still writes it into each save", function()
        local first = State.encode_save(data_with(terrain(4), 1))
        local terrain_encodes = 0
        for _, v in ipairs(calls) do
            if type(v) == "table" and v[1] and v[1].guid == "t1" then
                terrain_encodes = terrain_encodes + 1
            end
        end
        assert.are.equal(1, terrain_encodes)

        calls, had_pieces = {}, {}
        -- a later save: a fresh, deep-equal copy of the pieces (State.serialize deep-copies), other state moved on
        local second = State.encode_save(data_with(terrain(4), 2))
        assert.are.equal(1, #calls, "one encode: the rest")
        for i, v in ipairs(calls) do
            assert.is_false(type(v) == "table" and v[1] ~= nil and v[1].guid == "t1", "terrain was encoded again")
            assert.is_false(had_pieces[i], "the rest is encoded WITHOUT the pieces")
        end
        assert.are.same(4, #dec(second).terrain_pieces)
        assert.are.equal(2, dec(second).round)
        assert.are.equal(1, dec(first).round)
    end)

    it("a piece that changed in ANY field, however deep, is encoded again and saved as it now is", function()
        State.encode_save(data_with(terrain(4)))
        local moved = terrain(4)
        moved[3].footprint.polygons[1][2][1] = 9.75
        local out = dec(State.encode_save(data_with(moved)))
        assert.are.equal(9.75, out.terrain_pieces[3].footprint.polygons[1][2][1])
    end)

    it("a piece added, and a piece removed, are saved as they now are", function()
        State.encode_save(data_with(terrain(4)))
        assert.are.equal(5, #dec(State.encode_save(data_with(terrain(5)))).terrain_pieces)
        assert.are.equal(3, #dec(State.encode_save(data_with(terrain(3)))).terrain_pieces)
    end)

    it("a field removed from a piece is not served from the cache", function()
        State.encode_save(data_with(terrain(2)))
        local fewer = terrain(2)
        fewer[1].name = nil
        assert.is_nil(dec(State.encode_save(data_with(fewer))).terrain_pieces[1].name)
    end)

    it("no terrain (nil or empty): one plain encode of the whole table", function()
        local d = data_with(nil)
        local out = State.encode_save(d)
        assert.are.equal(1, #calls)
        assert.are.equal(d, calls[1])
        assert.are.equal(enc(d), out)
        calls = {}
        local e = data_with({})
        State.encode_save(e)
        assert.are.equal(1, #calls)
        assert.are.equal(e, calls[1])
    end)

    it("an encoder whose text cannot be spliced gets the plain single encode as its LAST call", function()
        -- a stub or a pretty-printing encoder: nothing is assumed about its text
        _G.JSON.encode = function(v)
            calls[#calls + 1] = v
            return "opaque"
        end
        local d = data_with(terrain(2))
        assert.are.equal("opaque", State.encode_save(d))
        assert.are.equal(d, calls[#calls])
        assert.is_table(calls[#calls].terrain_pieces)
    end)

    it("an encoder that throws on the pieces still throws to the caller (onSave's own fallback decides)", function()
        _G.JSON.encode = function(v)
            if type(v) == "table" and v[1] and v[1].guid then
                error("mixed table")
            end
            return enc(v)
        end
        assert.has_error(function()
            State.encode_save(data_with(terrain(2)))
        end)
    end)
end)

describe("S99 -- EngineMode.on_save reuses its text while neither side changed", function()
    local real_encode, wraps, keep

    before_each(function()
        real_encode = JSON.encode
        wraps = 0
        _G.JSON.encode = function(v)
            wraps = wraps + 1
            return enc(v)
        end
        keep = { author = EngineMode.author, engine = EngineMode.engine, enabled = EngineMode.enabled }
        EngineMode._save_memo = nil
    end)

    after_each(function()
        _G.JSON.encode = real_encode
        EngineMode.author, EngineMode.engine, EngineMode.enabled = keep.author, keep.engine, keep.enabled
        EngineMode._save_memo = nil
    end)

    local function sides(author_text, engine_text)
        EngineMode.author = {
            onSave = function()
                return author_text.v
            end,
        }
        EngineMode.engine = {
            onSave = function()
                return engine_text.v
            end,
        }
    end

    it("the same two strings: one wrap, the same text twice", function()
        local a, e = { v = '{"saved_main_menu":"false"}' }, { v = '{"round":2}' }
        sides(a, e)
        EngineMode.enabled = true
        local one = EngineMode.on_save()
        local two = EngineMode.on_save()
        assert.are.equal(1, wraps)
        assert.are.equal(one, two)
        assert.are.equal('{"round":2}', dec(one).engine)
        assert.is_true(dec(one).engine_mode.enabled)
    end)

    it("the engine's string changed: wrapped again, with the new string", function()
        local a, e = { v = "A" }, { v = '{"round":2}' }
        sides(a, e)
        EngineMode.enabled = true
        EngineMode.on_save()
        e.v = '{"round":3}'
        assert.are.equal('{"round":3}', dec(EngineMode.on_save()).engine)
        assert.are.equal(2, wraps)
    end)

    it("the author's string changed: wrapped again", function()
        local a, e = { v = "A" }, { v = "E" }
        sides(a, e)
        EngineMode.enabled = true
        EngineMode.on_save()
        a.v = "B"
        assert.are.equal("B", dec(EngineMode.on_save()).author)
        assert.are.equal(2, wraps)
    end)

    -- A mutation dropping the memo's `enabled` term stayed green on the example
    -- below: flipping the switch also changes the engine's string there (it is
    -- not written while off), so the string term caught it. Here ONLY the
    -- switch differs: the engine side has no onSave, so its part is nil both times.
    it("only the switch differs (no engine onSave): the saved flag follows it", function()
        EngineMode.author = {
            onSave = function()
                return "A"
            end,
        }
        EngineMode.engine = {}
        EngineMode.enabled = false
        assert.is_false(dec(EngineMode.on_save()).engine_mode.enabled)
        EngineMode.enabled = true
        assert.is_true(dec(EngineMode.on_save()).engine_mode.enabled)
        assert.are.equal(2, wraps)
    end)

    it("the switch flipped: wrapped again, and the engine's state is not written while off", function()
        local a, e = { v = "A" }, { v = "E" }
        sides(a, e)
        EngineMode.enabled = true
        EngineMode.on_save()
        EngineMode.enabled = false
        local off = dec(EngineMode.on_save())
        assert.is_false(off.engine_mode.enabled)
        assert.is_nil(off.engine)
        assert.are.equal(2, wraps)
    end)
end)
