-- S182 State.UNDO_DIRECT: State.undo_is_clean's clean case answered on the live tables (State._undo_direct_foreign)
-- instead of on a fresh State.serialize(). A pure speedup: with the switch off the function is the pre-S182 one
-- (serialize, then the unchanged _undo_has_foreign / _undo_first_foreign), so every example asks BOTH and asserts the
-- same (clean, why) -- on allowed changes, foreign ones, the places the walk must give up (a metatable, a cycle, a
-- replaced serialize), and the terrain entries' dropped _blob_footprints.
--
--   UD1  census: UNDO_ROOTS holds exactly the root keys State.serialize writes, each read the same way (as is,
--        deep_copy, or the terrain copy) -- read from state.lua's own source, so a key added there fails here.
--   UD2  each single change, allowed or foreign, on a populated state: the same answer both ways.
--   UD3  seeded random combinations of changes: the same answer both ways.
--   UD4  the give-up cases: the old path's own answer (including its "footprint check failed" for a cycle).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local function both()
    State.UNDO_DIRECT = false
    local a1, a2 = State.undo_is_clean()
    State.UNDO_DIRECT = true
    local b1, b2 = State.undo_is_clean()
    return a1, a2, b1, b2
end

local function populate()
    State.init()
    State.current_phase = "action"
    State.units = {
        mover = { owner = "player1", health = 5, position = { 1, 1, 1 }, stats = { spd = 6 }, attachments = { "A" } },
        other = { owner = "player2", health = 4, position = { 3, 1, -2 }, stats = { spd = 5 }, attachments = {} },
    }
    State.husks = { h1 = { position = { 0, 1, 4 }, active = true } }
    State.players = State.players or {}
    State.players.player1 = State.players.player1 or {}
    State.players.player1.hand = { "Card A", "Card B" }
    State.players.player1.swift_prompts = { x = true }
    State.players.player2 = State.players.player2 or {}
    State.players.player2.hand = { "Card C" }
    State.current_activation = { unit_id = "mover", ap = 2, dash_used = false, spells_played_by = {} }
    State.terrain_pieces = {
        {
            name = "rock",
            position = { 2, 1, 2 },
            regions = { { kind = "tall", polygon = { { 0, 0 }, { 1, 0 }, { 1, 1 } } } },
            _blob_footprints = { _of = "fp", { polygons = {} } },
        },
    }
    State.hot_seat = { player1 = true }
    State.push_undo("mover")
end

-- each change: a name and a function that applies it to the live state
local CHANGES = {
    { "nothing", function() end },
    {
        "mover position (allowed)",
        function()
            State.units.mover.position = { 2, 1, 2 }
        end,
    },
    {
        "mover position in place (allowed)",
        function()
            State.units.mover.position[1] = 9
        end,
    },
    {
        "activation ap (allowed)",
        function()
            State.current_activation.ap = 1
        end,
    },
    {
        "activation dash_used (allowed)",
        function()
            State.current_activation.dash_used = true
        end,
    },
    {
        "hot_seat (allowed)",
        function()
            State.hot_seat = { player2 = true }
        end,
    },
    {
        "swift_prompts (allowed)",
        function()
            State.players.player1.swift_prompts.y = 1
        end,
    },
    {
        "terrain _blob_footprints (dropped by the copy)",
        function()
            State.terrain_pieces[1]._blob_footprints = { _of = "other" }
        end,
    },
    {
        "terrain _blob_footprints removed",
        function()
            State.terrain_pieces[1]._blob_footprints = nil
        end,
    },
    {
        "other position (foreign)",
        function()
            State.units.other.position = { 3, 1, -1 }
        end,
    },
    {
        "mover health (foreign)",
        function()
            State.units.mover.health = 4
        end,
    },
    {
        "a card drawn (foreign)",
        function()
            table.insert(State.players.player1.hand, "Card D")
        end,
    },
    {
        "a new activation key (foreign)",
        function()
            State.current_activation.charged = true
        end,
    },
    {
        "spells_played_by (foreign)",
        function()
            State.current_activation.spells_played_by.player1 = true
        end,
    },
    {
        "a unit removed (foreign)",
        function()
            State.units.other = nil
        end,
    },
    {
        "a unit added (foreign)",
        function()
            State.units.new = { owner = "player1", health = 1 }
        end,
    },
    {
        "the round (foreign)",
        function()
            State.round = State.round + 1
        end,
    },
    {
        "a terrain field (foreign)",
        function()
            State.terrain_pieces[1].name = "boulder"
        end,
    },
    {
        "a husk spent (foreign)",
        function()
            State.husks.h1.active = false
        end,
    },
    {
        "a number turned string (foreign)",
        function()
            State.units.mover.health = "5"
        end,
    },
    {
        "a table turned scalar (foreign)",
        function()
            State.units.other.attachments = 0
        end,
    },
    {
        "the mover's attachments (foreign)",
        function()
            State.units.mover.attachments[1] = "B"
        end,
    },
    {
        "a _blob_footprints key outside a terrain entry (foreign: only the entries' is dropped)",
        function()
            State.units.other._blob_footprints = 1
        end,
    },
    {
        "undo_mover cleared (the position becomes foreign)",
        function()
            State.units.mover.position = { 5, 1, 5 }
            State.undo_mover = nil
        end,
    },
}

local function check(tag)
    local a1, a2, b1, b2 = both()
    assert.are.equal(a1, b1, tag .. ": clean")
    -- a stack overflow names the line it hit, which depends on the stack depth at the throw: the same failure
    if type(a2) == "string" and a2:find("stack overflow", 1, true) then
        assert.is_truthy(type(b2) == "string" and b2:find("stack overflow", 1, true), tag .. ": why")
        assert.is_truthy(b2:find("^undo footprint check failed: "), tag .. ": why")
    else
        assert.are.equal(a2, b2, tag .. ": why")
    end
    return a1
end

describe("S182 State.UNDO_DIRECT: undo_is_clean without serialize on the clean path", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        State.UNDO_DIRECT = true
        _tts_mock.restore()
    end)

    it("UD1. UNDO_ROOTS is State.serialize's own root list (read from state.lua)", function()
        local f = assert(io.open("lua/state.lua", "r"))
        local src = f:read("*a")
        f:close()
        local body = src:match("\nfunction State%.serialize%(%)\n(.-)\nend\n")
        assert.is_string(body)
        local seen = {}
        for line in body:gmatch("[^\n]+") do
            local key, rhs = line:match("^%s*([%w_]+)%s*=%s*(.-),%s*$")
            if key then
                local kind = nil
                if rhs == "State." .. key then
                    kind = 1
                elseif rhs == "deep_copy(State." .. key .. ")" then
                    kind = 2
                elseif rhs == "_serializable_terrain_pieces()" then
                    kind = 3
                end
                assert(kind, "State.serialize reads " .. key .. " as `" .. rhs .. "`: teach UNDO_ROOTS that shape")
                seen[#seen + 1] = { key, kind }
            end
        end
        assert.are.same(seen, State._undo_roots())
        assert.is_true(#seen >= 26)
    end)

    it("UD2. every single change: the same (clean, why) both ways", function()
        local clean, dirty = 0, 0
        for _, c in ipairs(CHANGES) do
            populate()
            c[2]()
            if check(c[1]) then
                clean = clean + 1
            else
                dirty = dirty + 1
            end
        end
        assert.is_true(clean >= 8, "clean " .. clean)
        assert.is_true(dirty >= 12, "dirty " .. dirty)
    end)

    it("UD3. seeded combinations: the same answer both ways", function()
        local s = 182
        local function rnd()
            s = (s * 1103515245 + 12345) % 2147483648
            return s / 2147483648
        end
        local clean = 0
        for round = 1, 300 do
            populate()
            local k = 1 + math.floor(rnd() * 3)
            for _ = 1, k do
                CHANGES[1 + math.floor(rnd() * #CHANGES)][2]()
            end
            if check("combination " .. round) then
                clean = clean + 1
            end
        end
        assert.is_true(clean > 10, "clean " .. clean)
    end)

    it("UD4. the give-up cases answer as the old path does", function()
        -- a metatable on a live unit
        populate()
        State.units.other = setmetatable({}, { __index = State.units.other })
        check("metatable (foreign)")
        populate()
        local u = State.units.other
        State.units.other = setmetatable({}, {
            __index = u,
            __pairs = function()
                return next, u, nil
            end,
        })
        check("metatable read through __pairs")
        -- a cycle outside the footprint: the old serialize never returns (its pcall answers "failed")
        populate()
        State.units.other.self = State.units.other
        local c1 = check("cycle")
        assert.is_false(c1)
        -- a cycle inside an allowed subtree (the mover's position)
        populate()
        State.units.mover.position.me = State.units.mover.position
        assert.is_false(check("cycle in the allowed position"))
        -- a cycle in a dropped _blob_footprints
        populate()
        local b = State.terrain_pieces[1]._blob_footprints
        b.loop = b
        assert.is_false(check("cycle in a blob"))
        -- a replaced serialize is honoured
        populate()
        local real = State.serialize
        State.serialize = function()
            local t = real()
            t.round = -1
            return t
        end
        local ok, err = pcall(function()
            assert.is_nil(State._undo_direct_foreign(State.undo_snapshot))
            check("replaced serialize")
        end)
        State.serialize = real
        assert(ok, err)
        -- no snapshot
        State.clear_undo()
        check("no snapshot")
    end)
end)
