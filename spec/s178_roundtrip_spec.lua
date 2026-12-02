-- S178 (review A tests): the snapshot codec round trip as a property. Nasty values -- aliasing, cycles, sparse
-- arrays, numeric-looking string keys, float / boolean / table keys, inf / -inf / nan / -0, long strings, every
-- control character, weak tables -- planted under a shipped root, captured, decoded and materialized: the graph
-- that comes back is the same graph (one table per table, the same sharing, the same keys and values).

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

---Same graph: a bijection between the tables of `a` and `b` that keeps every key and value.
local function same_graph(a, b, map, rmap, path)
    if type(a) ~= type(b) then
        return false, path .. ": " .. type(a) .. " vs " .. type(b)
    end
    if type(a) == "number" then
        if a ~= a then
            return b ~= b, path .. ": nan"
        end
        if a == 0 and b == 0 and (1 / a) ~= (1 / b) then
            return false, path .. ": the sign of zero"
        end
        return a == b, path .. ": " .. tostring(a) .. " vs " .. tostring(b)
    end
    if type(a) ~= "table" then
        return a == b, path .. ": " .. tostring(a) .. " vs " .. tostring(b)
    end
    if map[a] ~= nil or rmap[b] ~= nil then
        return map[a] == b and rmap[b] == a, path .. ": sharing differs"
    end
    map[a], rmap[b] = b, a
    local ma, mb = getmetatable(a), getmetatable(b)
    if (ma and ma.__mode) ~= (mb and mb.__mode) then
        return false, path .. ": weak mode"
    end
    local na, nb = 0, 0
    for k, v in pairs(a) do
        na = na + 1
        local kb = k
        if type(k) == "table" then
            kb = map[k]
            if kb == nil then
                -- a table key not seen yet: find its image among b's table keys
                for k2 in pairs(b) do
                    if type(k2) == "table" and rmap[k2] == nil then
                        local ok = same_graph(k, k2, map, rmap, path .. ".<key>")
                        if ok then
                            kb = k2
                            break
                        end
                    end
                end
            end
        end
        if kb == nil or b[kb] == nil then
            return false, path .. ": key " .. tostring(k) .. " missing"
        end
        local ok, why = same_graph(v, b[kb], map, rmap, path .. "." .. tostring(k))
        if not ok then
            return false, why
        end
    end
    for _ in pairs(b) do
        nb = nb + 1
    end
    return na == nb, path .. ": " .. na .. " keys vs " .. nb
end

local function nasty(seed)
    math.randomseed(seed)
    local ctrl = {}
    for c = 0, 31 do
        ctrl[#ctrl + 1] = string.char(c)
    end
    local shared = { "shared", n = seed }
    local v = {
        sparse = { [1] = "a", [3] = "c", [10] = "j", [1000000] = "far" },
        numstr = { ["1"] = "string one", [1] = "number one", ["01"] = "zero one", ["1.5"] = "s", [1.5] = "f" },
        boolkey = { [true] = "t", [false] = "f" },
        specials = { inf = math.huge, ninf = -math.huge, nan = 0 / 0, negzero = -0.0, tiny = 5e-324, big = 1e308 },
        floats = { 0.1 + 0.2, 1 / 3, 2 ^ 53 + 1, -2.75, 123456789.125 },
        long = string.rep("x", 70000) .. "end",
        controls = table.concat(ctrl) .. '"\\/' .. "\127" .. "é" .. "\239\187\191",
        a = shared,
        b = { inner = shared, again = shared },
        weak = setmetatable({ k = shared }, { __mode = "k" }),
    }
    v.cycle = { name = "cycle" }
    v.cycle.self = v.cycle
    v.cycle.up = v
    local tk = { "table key" }
    v.tkeys = { [tk] = "by table", [shared] = "by shared" }
    for i = 1, 20 + (seed % 7) do
        v["r" .. i] = (i % 3 == 0) and shared or { i = i, f = i / 7, s = tostring(i) }
    end
    return v
end

describe("S178 the snapshot codec round trip", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        SN.baseline()
    end)
    after_each(function()
        AgentView.zz_roundtrip = nil
        _tts_mock.restore()
    end)

    for seed = 1, 3 do
        it("RT" .. seed .. ". a nasty value comes back as the same graph (seed " .. seed .. ")", function()
            local v = nasty(seed)
            AgentView.zz_roundtrip = v
            -- (round 4, E-B: a root's field ships only with a rule; the test's own field is given one)
            SN.ALLOW.AgentView.zz_roundtrip = true
            SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
            local text = SN.capture({ seat = "player2", facts = false })
            SN.ALLOW.AgentView.zz_roundtrip = nil
            SN.class_memo_reset() -- (shuffle) the rule memo must not outlive this edit
            local g = SN.decode(text)
            assert.is_table(g, "the text decodes")
            local out = SN.materialize(g)
            local back = out["AgentView.zz_roundtrip"]
            assert.is_table(back)
            local ok, why = same_graph(v, back, {}, {}, "v")
            assert.is_true(ok, why)
        end)
    end

    it("RT4. the sliced capture gives the same text as the one-call capture", function()
        AgentView.zz_roundtrip = nasty(4)
        local whole = SN.capture({ seat = "player2", facts = false })
        local steps, text = {}, nil
        SN.capture_async({ seat = "player2", facts = false }, function(fn)
            steps[#steps + 1] = fn
        end, function(t)
            text = t
        end, 7)
        while #steps > 0 do
            table.remove(steps, 1)()
        end
        assert.are.equal(whole, text)
    end)
end)
