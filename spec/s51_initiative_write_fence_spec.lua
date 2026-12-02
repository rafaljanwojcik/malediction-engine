-- S51 Stage 2a -- CA-36: THE SOURCE-SCAN FENCE on `State.initiative` writes.
--
-- `Bidding.set_initiative` is the ONE production writer of `State.initiative`:
-- it fires `on_initiative_changed`, which is what moves the physical Initiative
-- token (`Bridge._on_initiative_changed`) and repaints the HUD. Before S51 three
-- of five writers wrote the field raw and fired nothing, so the token never
-- moved. A raw write is SILENT at runtime -- the engine is right, the table is
-- wrong -- which is the argument for a source scan over one more behavioural
-- test: this covers the writer nobody has written yet.
--
-- Exempt, deliberately and only:
--   * lua/state.lua -- `State.init` seeds the field and `State.deserialize`
--     restores it. Events-free on purpose: a load is not a transfer.
--   * lua/test_harness.lua -- in-TTS fixture seeds.
--   * the body of `Bidding.set_initiative` itself, in lua/bidding.lua.
-- The behavioural half is spec/s51_ca36_initiative_spec.lua.
--
-- The same fence guards `State.initiative_assigned` (S51 F1: "somebody HOLDS
-- initiative" -- the HUD [INIT] marker and the token sync read it). Same
-- writers, same exemptions.
--
-- WHAT IS MATCHED: three shapes of write -- dot form (`State.initiative =`),
-- bracket form (`State["initiative"] =`) and `rawset(State, "initiative", ...)`
-- -- on the comment-stripped, JOINED file text, so a write split across lines
-- (`State.initiative\n    = x`) is still one match.
-- WHAT IS NOT: an alias (`local S = State; S.initiative = x`), a computed key
-- (`State[k] = x`), or a write through `_G`. A source scan cannot follow a
-- value; those are left to review and to the behavioural spec.

require("config")
require("state")

-- Line-level dot-form pattern (the anti-vacuity check and the writer body).
local WRITE = "State%.initiative%s*=[^=]"

---Write patterns over the JOINED, comment-stripped text, per field. `%f[^%w_]`
---ends the field name so `initiative` never matches `initiative_assigned` or
---`initiative_player` (each field gets its own patterns).
---@param field string
---@return string[]
local function write_patterns(field)
    return {
        "State%s*%.%s*" .. field .. "%f[^%w_]%s*=[^=]",
        "State%s*%[%s*[\"']" .. field .. "[\"']%s*%]%s*=[^=]",
        "rawset%(%s*State%s*,%s*[\"']" .. field .. "[\"']",
    }
end

local FIELDS = { "initiative", "initiative_assigned" }
local EXEMPT_FILES = { ["lua/state.lua"] = true, ["lua/test_harness.lua"] = true }
local WRITER_FILE = "lua/bidding.lua"
local WRITER_HEAD = "^function%s+Bidding%.set_initiative%s*%("

---@param path string
---@return string
local function must_read(path)
    local fh = io.open(path, "r")
    assert.is_not_nil(fh, "could not read " .. path .. " -- the scan cannot run, so it must not pass")
    local src = fh:read("*a")
    fh:close()
    return src
end

---Split preserving empty lines (line numbers are the report).
local function split_lines(src)
    local lines = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Blank comment-only lines and cut trailing comments, index-preserving. Prose
---that names the pattern (this file's own subject is documented in several
---modules) must not count as a write.
local function code_lines(rel)
    local raw = split_lines(must_read(rel))
    local out = {}
    for i = 1, #raw do
        out[i] = raw[i]:match("^%s*%-%-") and "" or (raw[i]:gsub("%-%-.*$", ""))
    end
    return out
end

---Every `.lua` under lua/, recursively (the s45 fence idiom), with the build
---order as the fallback and as a subset check.
local function engine_files()
    local seen, files = {}, {}
    if type(io.popen) == "function" then
        local cmd = (package.config:sub(1, 1) == "\\") and [[dir /b /s lua\*.lua]] or [[find lua -name "*.lua"]]
        local ok, ph = pcall(io.popen, cmd)
        if ok and ph then
            local out = ph:read("*a") or ""
            ph:close()
            for line in out:gmatch("[^\r\n]+") do
                local norm = line:gsub("\\", "/")
                local rel = norm:match("^lua/.+%.lua$") and norm or nil
                if not rel then
                    local at, from = nil, 1
                    while true do
                        local s = norm:find("/lua/", from, true)
                        if not s then
                            break
                        end
                        at, from = s, s + 1
                    end
                    if at and norm:sub(-4) == ".lua" then
                        rel = norm:sub(at + 1)
                    end
                end
                if rel and not seen[rel] then
                    seen[rel], files[#files + 1] = true, rel
                end
            end
        end
    end
    for rel in must_read("lua/_build_order.txt"):gmatch("[^\r\n]+") do
        rel = rel:match("^%s*(.-)%s*$")
        if rel ~= "" and rel:sub(1, 1) ~= "#" and rel:sub(-4) == ".lua" then
            rel = "lua/" .. rel
            if not seen[rel] then
                seen[rel], files[#files + 1] = true, rel
            end
        end
    end
    table.sort(files)
    return files
end

---Comment-stripped source as ONE string, with a line-start offset table so a
---match position maps back to a line number. Block comments `--[[ ]]` and
---line comments are blanked; string contents are left alone (prose naming
---the pattern lives in comments in this tree, not strings).
---@param rel string
---@return string text, number[] starts
local function joined_code(rel)
    -- Block comments first, on the RAW text (newlines kept, so line numbers
    -- hold); then the per-line stripping code_lines does.
    local raw = must_read(rel):gsub("\r\n", "\n")
    raw = raw:gsub("%-%-%[(=*)%[.-%]%1%]", function(c)
        return (c:gsub("[^\n]", " "))
    end)
    local lines = {}
    for line in (raw .. "\n"):gmatch("(.-)\n") do
        lines[#lines + 1] = line:match("^%s*%-%-") and "" or (line:gsub("%-%-.*$", ""))
    end
    local src = table.concat(lines, "\n")
    local starts = { 1 }
    for pos in src:gmatch("()\n") do
        starts[#starts + 1] = pos + 1
    end
    return src, starts
end

---@param starts number[]
---@param pos number
---@return number
local function line_of(starts, pos)
    local line = 1
    for i = 1, #starts do
        if starts[i] <= pos then
            line = i
        else
            break
        end
    end
    return line
end

---Every write to `State.<field>` in `rel`, as line numbers.
---@param rel string
---@param field string
---@return number[]
local function writes_in(rel, field)
    local src, starts = joined_code(rel)
    local out = {}
    for _, pat in ipairs(write_patterns(field)) do
        local from = 1
        while true do
            local s0, e0 = src:find(pat, from)
            if not s0 then
                break
            end
            out[#out + 1] = line_of(starts, s0)
            from = e0 + 1
        end
    end
    table.sort(out)
    return out
end

---The [first, last] line range of `Bidding.set_initiative`'s body: from its
---`function` line to the first column-0 `end` after it.
local function writer_range()
    local lines = code_lines(WRITER_FILE)
    for i = 1, #lines do
        if lines[i]:find(WRITER_HEAD) then
            for j = i + 1, #lines do
                if lines[j]:match("^end%s*$") then
                    return i, j
                end
            end
        end
    end
    return nil, nil
end

describe("S51 CA-36: the source-scan fence on State.initiative writes", function()
    it("reads the whole engine (anti-vacuity)", function()
        local files = engine_files()
        assert.is_true(#files >= 30, "the file listing came back a stub: " .. #files)
        local have = {}
        for _, f in ipairs(files) do
            have[f] = true
        end
        assert.is_true(have[WRITER_FILE] and have["lua/effects/spells_swift.lua"] and true or false)
    end)

    it("still matches the shape it is looking for (the exempt files hold writes)", function()
        local n = 0
        for _, rel in ipairs({ "lua/state.lua", "lua/test_harness.lua" }) do
            for _, line in ipairs(code_lines(rel)) do
                if line:find(WRITE) then
                    n = n + 1
                end
            end
        end
        assert.is_true(n >= 3, "the write pattern stopped matching even in the exempt files: " .. n)
        assert.is_nil(("State.initiative == x"):find(WRITE), "a comparison must not read as a write")
    end)

    it("the joined-text patterns catch every write shape, and only writes", function()
        local function hits(text, field)
            local n = 0
            for _, pat in ipairs(write_patterns(field)) do
                if text:find(pat) then
                    n = n + 1
                end
            end
            return n
        end
        assert.are.equal(1, hits("State.initiative = x", "initiative"))
        assert.are.equal(1, hits("State.initiative\n    = x", "initiative"), "a write split across lines")
        assert.are.equal(1, hits('State["initiative"] = x', "initiative"))
        assert.are.equal(1, hits("State [ 'initiative' ]= x", "initiative"))
        assert.are.equal(1, hits('rawset(State, "initiative", x)', "initiative"))
        assert.are.equal(1, hits("State.initiative_assigned = true", "initiative_assigned"))
        assert.are.equal(1, hits('State["initiative_assigned"] = true', "initiative_assigned"))
        assert.are.equal(0, hits("State.initiative == x", "initiative"), "a comparison")
        assert.are.equal(0, hits("State.initiative_assigned = true", "initiative"), "a different field")
        assert.are.equal(0, hits("State.initiative_player = nil", "initiative"), "a different field")
        assert.are.equal(0, hits('State["initiative"] == x', "initiative"), "a bracket comparison")
        -- The stripper: a block comment naming the write is not a write.
        local tmp = os.tmpname()
        local fh = io.open(tmp, "w")
        fh:write('--[[\nState.initiative = x\n]]\nlocal y = 1\n-- State["initiative"] = x\n')
        fh:close()
        local ok, res = pcall(writes_in, tmp, "initiative")
        os.remove(tmp)
        assert.is_true(ok, tostring(res))
        assert.are.same({}, res, "a comment was read as a write")
    end)

    it("the exempt files still hold initiative_assigned writes (the field pattern is live)", function()
        assert.is_true(#writes_in("lua/state.lua", "initiative_assigned") >= 2, "State.init / deserialize")
    end)

    it("has exactly one writer body, and it writes", function()
        local first, last = writer_range()
        assert.is_not_nil(first, "Bidding.set_initiative is gone from " .. WRITER_FILE)
        local lines = code_lines(WRITER_FILE)
        local writes = 0
        for i = first, last do
            if lines[i]:find(WRITE) then
                writes = writes + 1
            end
        end
        assert.are.equal(1, writes, "the one writer should hold exactly one write")
        local flag_writes = 0
        for _, ln in ipairs(writes_in(WRITER_FILE, "initiative_assigned")) do
            if ln >= first and ln <= last then
                flag_writes = flag_writes + 1
            end
        end
        assert.are.equal(1, flag_writes, "the one writer should mark initiative as held exactly once")
    end)

    it("has NO raw State.initiative write anywhere else in lua/", function()
        local first, last = writer_range()
        local hits = {}
        for _, rel in ipairs(engine_files()) do
            if not EXEMPT_FILES[rel] then
                local lines = code_lines(rel)
                for i = 1, #lines do
                    local in_writer = rel == WRITER_FILE and first and i >= first and i <= last
                    if not in_writer and lines[i]:find(WRITE) then
                        hits[#hits + 1] = rel .. ":" .. i
                    end
                end
            end
        end
        assert.are.same(
            {},
            hits,
            "State.initiative is written raw -- no on_initiative_changed fires, so the physical token and the "
                .. "HUD never learn. Call Bidding.set_initiative(holder, reason) instead"
        )
    end)

    it("has NO raw write -- dot, bracket, rawset, or split across lines -- of either field anywhere else", function()
        local first, last = writer_range()
        local hits = {}
        for _, rel in ipairs(engine_files()) do
            if not EXEMPT_FILES[rel] then
                for _, field in ipairs(FIELDS) do
                    for _, ln in ipairs(writes_in(rel, field)) do
                        local in_writer = rel == WRITER_FILE and first and ln >= first and ln <= last
                        if not in_writer then
                            hits[#hits + 1] = rel .. ":" .. ln .. " (" .. field .. ")"
                        end
                    end
                end
            end
        end
        assert.are.same(
            {},
            hits,
            "State.initiative / State.initiative_assigned is written outside Bidding.set_initiative -- the "
                .. "token and the HUD never learn. Call Bidding.set_initiative(holder, reason) instead"
        )
    end)
end)
