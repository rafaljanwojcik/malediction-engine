-- S37 Tier B -- TWO STANDING FENCES. NEITHER IS A BUG HUNT.
--
-- 🔴 READ THIS BEFORE READING A GREEN RESULT AS "the sweep found nothing".
-- The measurement was already done, once, by hand (S37): 72 decision types are
-- raised across 77 engine sites, 71 of them have a dispatch arm in
-- UI_Decision.show, the 72nd (`soul_tethering_resume`) is exempt BY
-- CONSTRUCTION rather than by oversight, and nothing is rendered that is never
-- raised. Every literal XML id the engine writes is declared in XML the engine
-- itself installs, bar seven ids that belong to the mod's own XmlUI.
--
-- These specs exist to keep that true as the engine grows. A green run means
-- the fence is intact, NOT that a search came up empty. The failure this
-- guards against is a FUTURE one: a new decision type raised with no arm, or a
-- new (or mistyped) element id written into a document that has no such
-- element. Both fail silently in TTS -- an unrendered decision prints one chat
-- line and refuses the prompt; a bad setAttribute id does nothing at all.
--
-- ⚠️ THIS HALF IS THE ONLY HALF THAT CAN SEE A *NEW* TYPE. Its in-TTS twin
-- (`s37ui.every_decision_type_renders`, lua/test_harness.lua) enumerates the
-- arms and renders each one, so a type with no arm is simply absent from the
-- list it walks and cannot be missed by it. Only a scan of the RAISE sites
-- closes that direction. The two are complementary; neither replaces the other.
--
-- Everything here is a SET RELATIONSHIP derived from source, never a list of
-- literals -- a hand-maintained list of 72 type names would be exactly the
-- thing that rots. The one hardcoded list (the seven mod-owned ids) is proved
-- against mod_extracts/xml_ui.xml rather than asserted, and the one exemption
-- (`soul_tethering_resume`) is proved against its own raise site.

-- =========================================================
-- Source access. Paths are relative to the busted cwd (the repo root), the
-- same idiom spec/s33_mutation_fixes_spec.lua and spec/s35_micro_guards_spec
-- .lua established. A file that cannot be opened FAILS rather than skipping:
-- a guard that cannot go red is the thing these specs exist to stop being.
-- =========================================================

---@param path string
---@return string|nil
local function read_file(path)
    local fh = io.open(path, "r")
    if not fh then
        return nil
    end
    local src = fh:read("*a")
    fh:close()
    return src
end

---@param path string
---@return string
local function must_read(path)
    local src = read_file(path)
    assert.is_not_nil(src, "could not read " .. path .. " -- the scan cannot run, so it must not pass")
    return src
end

---Split preserving EMPTY lines. `gmatch("[^\n]+")` silently drops them, which
---shifts every line number after the first blank line -- measured while
---building this spec, and the reason the window scan below is index-based.
---@param src string
---@return string[]
local function split_lines(src)
    local lines = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Every module the TTS build concatenates, read out of lua/_build_order.txt
---rather than globbed or hand-listed: that file IS the definition of "the
---engine" for scripts/build_lua.py, so a module added to the build is
---automatically added to these fences.
---@return string[] repo-relative paths
local function engine_files()
    local order = must_read("lua/_build_order.txt")
    local files = {}
    for rel in order:gmatch("[^\r\n]+") do
        rel = rel:match("^%s*(.-)%s*$")
        if rel ~= "" and rel:sub(-4) == ".lua" then
            files[#files + 1] = "lua/" .. rel
        end
    end
    assert.is_true(#files > 20, "lua/_build_order.txt yielded only " .. #files .. " modules -- the scan is broken")
    return files
end

---@param t table<string, any>
---@return string[] sorted keys
local function sorted_keys(t)
    local out = {}
    for k in pairs(t) do
        out[#out + 1] = k
    end
    table.sort(out)
    return out
end

describe("S37 fence 1 -- every decision type the engine raises can be rendered", function()
    -- The two calls that put a decision in front of a player. Plain-text
    -- matched (string.find with `plain`), never as a Lua pattern: the dots
    -- would otherwise match any character.
    local RAISE_CALLS = { "State.set_pending_decision(", "State.enqueue_decision(" }

    -- How far past the call line to look for the payload's `type =` field.
    -- Measured on the shipped tree: every literal raise puts it on the NEXT
    -- line, and the two indirect ones within four. Six is slack, not need.
    local WINDOW = 6

    ---🔴 THE ONLY TYPE ALLOWED TO HAVE NO ARM, and it is a scheduling shim
    ---rather than a prompt. `soul_tethering_resume` is enqueued purely so the
    ---chain-back to Phases._prompt_action runs at the TAIL of the decision
    ---queue, once the slot is free. Its `revalidate` does the work inline and
    ---returns false unconditionally, and BOTH promote paths gate on that
    ---(lua/state.lua:1328, the auto-resolver branch; lua/state.lua:1447, the
    ---drain's promote step), so the entry is dropped before anything could
    ---render it. Giving it an arm would be dead code in UI_Decision.show.
    ---
    ---The exemption is PROVED below against the raise site, not asserted here
    ----- otherwise this table is just a place to park the next real defect.
    local RENDER_EXEMPT = {
        soul_tethering_resume = "queue-tail scheduling shim; revalidate always returns false, so it never promotes",
    }

    ---A payload whose `type` is not a literal. Each entry must resolve to the
    ---literal type names it can carry, DERIVED FROM SOURCE. An indirection
    ---this table does not know about fails the spec loudly rather than being
    ---skipped -- an unresolvable raise is exactly the hole the fence is for.
    local INDIRECTIONS = {
        -- lua/bidding.lua's roll-off helper names its type once, in a
        -- file-local, and raises it from a shared body.
        ROLL_DECISION_TYPE = function()
            local src = must_read("lua/bidding.lua")
            local found = {}
            for t in src:gmatch('ROLL_DECISION_TYPE%s*=%s*"([%w_]+)"') do
                found[#found + 1] = t
            end
            return found
        end,
        -- Phases._prompt_spell_slot_choice is ONE raiser shared by every
        -- non-unit slot kind of the multi-slot answer protocol; the literal
        -- lives at each call site's second argument.
        decision_type = function()
            local found = {}
            for _, path in ipairs(engine_files()) do
                local src = read_file(path)
                if src then
                    for line in src:gmatch("[^\r\n]+") do
                        if line:find("_prompt_spell_slot_choice(", 1, true) then
                            local t = line:match('"([%w_]+)"')
                            if t then
                                found[#found + 1] = t
                            end
                        end
                    end
                end
            end
            return found
        end,
    }

    ---Walk every engine module and collect the decision types raised.
    ---@return table<string, string> literal type -> "file:line" of first sighting
    ---@return table[] indirect { expr, file, line }
    local function scan_raised()
        local literal, indirect = {}, {}
        for _, path in ipairs(engine_files()) do
            local lines = split_lines(must_read(path))
            for i, line in ipairs(lines) do
                local is_raise = false
                -- Skip the DEFINITIONS in state.lua and any doc comment that
                -- merely names the function.
                if not line:match("^%s*%-%-") and not line:match("^%s*function State%.") then
                    for _, call in ipairs(RAISE_CALLS) do
                        if line:find(call, 1, true) then
                            is_raise = true
                            break
                        end
                    end
                end
                if is_raise then
                    for j = i, math.min(i + WINDOW, #lines) do
                        local rhs = lines[j]:match("^%s*type%s*=%s*(.-)%s*,?%s*$")
                        if rhs then
                            local lit = rhs:match('^"([%w_]+)"$')
                            if lit then
                                literal[lit] = literal[lit] or (path .. ":" .. j)
                            else
                                indirect[#indirect + 1] = { expr = rhs, file = path, line = j }
                            end
                            break
                        end
                    end
                end
            end
        end
        return literal, indirect
    end

    ---The dispatch chain in UI_Decision.show: a `d.type == "..."` test whose
    ---very next line assigns `handler`. Both halves are required -- ui.lua has
    ---six OTHER `d.type == "..."` comparisons (the owner-less trio at
    ---ui.lua:1875, and five behavioural checks further down) that are not
    ---dispatch arms at all.
    ---@return table<string, boolean>
    local function scan_arms()
        local lines = split_lines(must_read("lua/ui.lua"))
        local arms = {}
        for i, line in ipairs(lines) do
            local t = line:match('^%s*if d%.type == "([%w_]+)" then%s*$')
                or line:match('^%s*elseif d%.type == "([%w_]+)" then%s*$')
            if t and lines[i + 1] and lines[i + 1]:match("^%s*handler%s*=") then
                arms[t] = true
            end
        end
        return arms
    end

    ---Every type raised anywhere, with the indirect raisers resolved.
    ---@return table<string, string> type -> where it came from
    local function raised_types()
        local literal, indirect = scan_raised()
        local out = {}
        for t, where in pairs(literal) do
            out[t] = where
        end
        for _, ind in ipairs(indirect) do
            local resolver = INDIRECTIONS[ind.expr]
            assert.is_not_nil(
                resolver,
                "unresolvable decision raise at "
                    .. ind.file
                    .. ":"
                    .. ind.line
                    .. " -- `type = "
                    .. ind.expr
                    .. "` is not a literal and spec/s37_render_coverage_spec.lua does not know how to resolve it. "
                    .. "Add a resolver to INDIRECTIONS that DERIVES the literal names from source; do not delete "
                    .. "this assertion, it is the only thing standing between an indirect raise and no coverage."
            )
            local names = resolver()
            assert.is_true(
                #names > 0,
                "the resolver for `" .. ind.expr .. "` found no literal type names -- it has gone stale"
            )
            for _, t in ipairs(names) do
                out[t] = out[t] or (ind.file .. ":" .. ind.line .. " via " .. ind.expr)
            end
        end
        return out
    end

    it("finds enough raise sites and dispatch arms for the scan to mean anything", function()
        -- The anti-broken-scan floor. Without it a pattern that stopped
        -- matching would leave both sets empty and every assertion below would
        -- pass vacuously -- which is how a fence rots into decoration.
        local raised = raised_types()
        local arms = scan_arms()
        assert.is_true(
            #sorted_keys(raised) >= 60,
            "only "
                .. #sorted_keys(raised)
                .. " decision types found by the raise scan (expected ~72) -- "
                .. "the source scan has broken, not the engine"
        )
        assert.is_true(
            #sorted_keys(arms) >= 60,
            "only "
                .. #sorted_keys(arms)
                .. " dispatch arms found in UI_Decision.show (expected ~71) -- "
                .. 'the `if d.type == "x" then` / next-line `handler =` scan has broken, not the engine'
        )
    end)

    it("every raised type has a dispatch arm in UI_Decision.show", function()
        local raised = raised_types()
        local arms = scan_arms()
        local missing = {}
        for _, t in ipairs(sorted_keys(raised)) do
            if not arms[t] and not RENDER_EXEMPT[t] then
                missing[#missing + 1] = t .. " (raised at " .. raised[t] .. ")"
            end
        end
        assert.are.equal(
            "",
            table.concat(missing, "; "),
            "these decision types are raised but UI_Decision.show has no arm for them. In TTS that prints "
                .. '"[no UI handler for decision type X]" and REFUSES the prompt -- the flow that raised it '
                .. "unwinds with nothing on screen. Add an `elseif d.type == ...` arm plus a `_show_` handler "
                .. "in lua/ui.lua"
        )
    end)

    it("every dispatch arm answers a type something actually raises", function()
        -- The other direction: a handler for a type no raiser produces is dead
        -- code that reads as coverage. Measured zero on the shipped tree.
        local raised = raised_types()
        local arms = scan_arms()
        local orphans = {}
        for _, t in ipairs(sorted_keys(arms)) do
            if not raised[t] then
                orphans[#orphans + 1] = t
            end
        end
        assert.are.equal(
            "",
            table.concat(orphans, "; "),
            "UI_Decision.show has arms for these types but nothing raises them -- either a raiser was deleted "
                .. "and the arm was left behind, or a new raiser uses an indirection INDIRECTIONS cannot resolve"
        )
    end)

    it("pins the in-TTS sweep's hand-written type list against the dispatch chain", function()
        -- 🔴 THIS IS WHAT MAKES THE IN-TTS TWIN TRUSTWORTHY.
        -- `s37ui.every_decision_type_renders` cannot read source (TTS has no
        -- file I/O), so it walks a literal array of the 71 types. An array
        -- like that rots the moment an arm is added and nobody remembers to
        -- add it here -- and it rots SILENTLY, because the sweep would still
        -- render everything it knows about and report green. Reading the array
        -- out of the harness and demanding it equal the dispatch chain closes
        -- that: the two can no longer drift apart without this going red.
        local src = must_read("lua/test_harness.lua")
        local open = src:find("S37_RENDERABLE_TYPES_BEGIN", 1, true)
        local close = src:find("S37_RENDERABLE_TYPES_END", 1, true)
        assert.is_not_nil(open, "the S37_RENDERABLE_TYPES_BEGIN marker is gone from lua/test_harness.lua")
        assert.is_not_nil(close, "the S37_RENDERABLE_TYPES_END marker is gone from lua/test_harness.lua")
        assert.is_true(close > open, "the S37_RENDERABLE_TYPES markers are out of order")
        local listed = {}
        for t in src:sub(open, close):gmatch('"([%w_]+)"') do
            listed[t] = true
        end
        local arms = scan_arms()
        local absent, extra = {}, {}
        for _, t in ipairs(sorted_keys(arms)) do
            if not listed[t] then
                absent[#absent + 1] = t
            end
        end
        for _, t in ipairs(sorted_keys(listed)) do
            if not arms[t] then
                extra[#extra + 1] = t
            end
        end
        assert.are.equal(
            "",
            table.concat(absent, "; "),
            "UI_Decision.show dispatches on these types but the in-TTS sweep's S37_RENDERABLE_TYPES array "
                .. "does not list them, so nothing ever renders them in a live VM -- add them to "
                .. "lua/test_harness.lua"
        )
        assert.are.equal(
            "",
            table.concat(extra, "; "),
            "S37_RENDERABLE_TYPES lists these but UI_Decision.show has no arm for them -- the in-TTS sweep "
                .. "would report them as unrenderable"
        )
    end)

    it("proves the one exemption instead of asserting it", function()
        -- soul_tethering_resume is exempt because its revalidate returns false
        -- UNCONDITIONALLY, so neither promote path can ever reach the
        -- renderer. Read that off the raise site: if somebody ever makes the
        -- revalidate conditional, the entry becomes renderable and the
        -- exemption becomes a hole.
        local src = must_read("lua/effects/legacies.lua")
        local open = src:find('type = "soul_tethering_resume"', 1, true)
        assert.is_not_nil(open, "soul_tethering_resume is no longer raised -- delete it from RENDER_EXEMPT")
        local close = src:find("callback = function() end", open, true)
        assert.is_not_nil(close, "could not find the end of the soul_tethering_resume enqueue block")
        local block = src:sub(open, close)
        assert.is_true(
            block:find("return false", 1, true) ~= nil,
            "soul_tethering_resume's revalidate no longer returns false -- it can now reach UI_Decision.show, "
                .. "so it needs a real dispatch arm and must come out of RENDER_EXEMPT"
        )
        assert.is_nil(
            block:find("return true", 1, true),
            "soul_tethering_resume's revalidate now has a `return true` path, so the entry CAN promote and "
                .. "reach a renderer that has no arm for it"
        )
        -- And the exemption may not be used for anything else.
        assert.are.equal(1, #sorted_keys(RENDER_EXEMPT), "RENDER_EXEMPT has grown; each entry needs its own proof")
    end)
end)

describe("S37 fence 2 -- every literal XML id the engine writes exists in XML it installs", function()
    -- The five UI writes whose FIRST argument is an element id. setValue and
    -- setAttributes are listed for completeness: measured on the shipped tree,
    -- neither is actually called by the engine (their only two occurrences in
    -- lua/ are inside comments, lua/ui.lua:7 and lua/hud_compat.lua:372).
    local UI_WRITES = { "setAttribute", "setAttributes", "setValue", "show", "hide" }

    ---S95 (docs/progress/phase_3g.md R-1): ten became seven. "splash",
    ---"tooltipTextScroll" and "hideTooltip" were written only by the engine's
    ---copies of hideSplash / hideTooltip in lua/setup_compat.lua, which were
    ---deleted when the author's own Global began shipping beside the engine
    ---(EngineMode routes those two buttons to the author's handlers). Nothing
    ---in lua/ writes the three any more, so the "nothing writes it -- drop it"
    ---check below rightly asked for them to go.
    ---
    ---🔴 THE MOD'S OWN XmlUI, NOT OURS. These seven ship in the save's base
    ---document (the author's XML, not the block main.lua appends), so they are
    ---absent from every XML literal the engine builds and would otherwise read
    ---as seven typos. Proved against mod_extracts/xml_ui.xml below rather than
    ---taken on trust -- a Workshop update that renames one of these is exactly
    ---the change this fence should catch.
    local MOD_OWNED = {
        "mainMenu",
        "tooltipWindow",
        "tooltipText",
        "playAgainPanel",
        "playAgainConfirm",
        "soloPlayConfirm",
        "deckNewSpawnerPanel",
        -- AMENDED 2026-12-16 (S253, the Deck Importer's instructions): three more of the mod's elements are
        -- written (Setup.show_importer_help). The names "seven" below are kept as they were written.
        "deckNewSpawnerButton",
        "tooltipTitle",
        "tooltipTextScroll",
    }

    ---Every `id="..."` the engine's own XML literals declare -- ENGINE_XML and
    ---GAME_OVER_XML in lua/ui.lua, plus the seeker panel Setup.init_ui()
    ---builds in lua/setup.lua. All three are concatenated into one setXml call
    ---at lua/main.lua:253-260, so this is exactly the set of elements the live
    ---document gains from us.
    ---@return table<string, boolean>
    local function declared_ids()
        local ids = {}
        for _, path in ipairs(engine_files()) do
            local src = read_file(path)
            if src then
                for id in src:gmatch('id="([%w_]+)"') do
                    ids[id] = true
                end
            end
        end
        return ids
    end

    ---1-based line number of a byte offset.
    ---@param src string
    ---@param pos integer
    ---@return integer
    local function line_of(src, pos)
        local n = 1
        for _ in src:sub(1, pos - 1):gmatch("\n") do
            n = n + 1
        end
        return n
    end

    ---Every element id passed to a UI write as a STRING LITERAL.
    ---
    ---⚠️ SCANNED OVER THE WHOLE SOURCE, NOT LINE BY LINE, and the difference
    ---is not cosmetic. StyLua breaks a long call across lines, so
    ---`UI.setAttribute(\n    "engineActivationInfo",` (lua/ui.lua) puts the id
    ---on the line AFTER the call -- a line-based scan silently missed exactly
    ---one id here, which is the quiet under-collection that turns a fence into
    ---decoration. `%s` matches newlines in a Lua pattern, so the whole-source
    ---form catches both shapes.
    ---
    ---The trailing `[,)]` matters too: without it
    ---`UI.setAttribute("engineSkillBtn" .. i, ...)` is captured as the id
    ---"engineSkillBtn", which no element declares, and seven such families
    ---would report as false misses. Concatenated ids are out of a static
    ---scan's reach by construction -- they are covered by the in-TTS twin
    ---(`s37ui.every_written_xml_id_exists`), which records what the engine
    ---really wrote and checks it against the live UI.getXml().
    ---@return table<string, string> id -> "file:line"
    local function written_literal_ids()
        local ids = {}
        for _, path in ipairs(engine_files()) do
            local src = read_file(path) or ""
            for _, fn in ipairs(UI_WRITES) do
                for pos, id in src:gmatch("()UI%." .. fn .. '%s*%(%s*"([%w_]+)"%s*[,)]') do
                    ids[id] = ids[id] or (path .. ":" .. line_of(src, pos))
                end
            end
        end
        return ids
    end

    it("finds enough declared and written ids for the scan to mean anything", function()
        local declared = declared_ids()
        local written = written_literal_ids()
        assert.is_true(
            #sorted_keys(declared) >= 70,
            "only "
                .. #sorted_keys(declared)
                .. " ids declared across the engine's XML (expected ~81) -- "
                .. "the scan has broken"
        )
        assert.is_true(
            #sorted_keys(written) >= 40,
            "only " .. #sorted_keys(written) .. " literal id writes found (expected ~49) -- the scan has broken"
        )
    end)

    it("every literal id written is declared by the engine, or is one of the seven mod-owned ids", function()
        local declared = declared_ids()
        local written = written_literal_ids()
        local exempt = {}
        for _, id in ipairs(MOD_OWNED) do
            exempt[id] = true
        end
        local missing = {}
        for _, id in ipairs(sorted_keys(written)) do
            if not declared[id] and not exempt[id] then
                missing[#missing + 1] = id .. " (written at " .. written[id] .. ")"
            end
        end
        assert.are.equal(
            "",
            table.concat(missing, "; "),
            "these element ids are written by the engine but no element declares them. A UI.setAttribute to an "
                .. "unknown id is a SILENT no-op in TTS -- nothing errors, the panel just never updates"
        )
    end)

    it("proves the mod-owned exemption list instead of asserting it", function()
        local xml = must_read("mod_extracts/xml_ui.xml")
        local declared = declared_ids()
        local written = written_literal_ids()
        for _, id in ipairs(MOD_OWNED) do
            -- It really is in the mod's document...
            assert.is_true(
                xml:find('id="' .. id .. '"', 1, true) ~= nil,
                "'" .. id .. "' is exempted as mod-owned but mod_extracts/xml_ui.xml does not declare it"
            )
            -- ...and it really is not one of ours wearing an exemption.
            assert.is_nil(declared[id], "'" .. id .. "' is declared by the engine, so it is not mod-owned")
            -- ...and the engine really does write it, so the list cannot rot
            -- into a set of dead names that quietly widens the exemption.
            assert.is_not_nil(written[id], "'" .. id .. "' is exempted but nothing writes it -- drop it")
        end
    end)
end)
