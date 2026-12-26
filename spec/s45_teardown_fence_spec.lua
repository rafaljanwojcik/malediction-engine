-- S45 / Stage A -- THE SOURCE-SCAN FENCE on the activation teardown. NOT A BUG HUNT.
--
-- 🔴 READ THIS BEFORE READING A GREEN RESULT AS "the sweep found nothing".
-- The measurement was already done, once, by hand (S45 Stage A, on the landed
-- tree): SEVEN production lines drop a unit out of `State.units`, and every one
-- of them must tear the activation down first. FIVE of the seven bypass
-- `Combat.process_defeat` entirely; the two in `combat.lua` are the defeat
-- path's OWN teardown (`_after_defeat_window`, the reference implementation the
-- other five copied) and the Cleave pcall fallback's force-clean, which guards a
-- `process_defeat` throw. Of the five bypassers, four were fixed before this
-- fence existed; the fifth (Decree of Valcaris) was the live defect Stage A
-- closed.
--
-- This spec exists to keep that true as the engine grows. A green run means the
-- fence is intact, NOT that a search came up empty. The failure it guards
-- against is a FUTURE one: an EIGHTH removal site written with no teardown at
-- all, or one that re-inlines the six lines instead of calling the shared one.
--
-- ⚠️ WHY A SOURCE SCAN AND NOT (only) A BEHAVIOURAL TEST. The defect is SILENT
-- at runtime. Nothing throws and nothing prints: `State.current_activation`
-- keeps naming a unit `State.units` no longer holds, so
-- `Phases._handoff_if_activation_ended` sees a live activation and refuses to
-- hand off, and `Phases._prompt_action` early-returns on a unit that is gone.
-- The table simply stops -- no prompt, an empty queue, a live "action" phase,
-- and neither seat able to act. It has now been found LIVE four times, on four
-- different cards, each time only after the feature that made the site
-- reachable had already shipped:
--
--   * `Spells._return_unit_to_hand` -- S29 review BLOCKER (Demanifest gained
--     `target_filter = "any_unit"`, which paints the caster's own active unit);
--   * Gift of Flesh -- S44 fix round 1;
--   * Deadly Bargain -- S44 fix round 3 (a BANISH, not even a defeat, which is
--     why nobody thought to look);
--   * Decree of Valcaris -- S45 Stage A, and it was already shipping when S44
--     closed the other three.
--
-- Four discoveries of one defect is the argument for a fence rather than a
-- fifth behavioural test. Each behavioural test only covers the card it names;
-- this covers the SHAPE, including the card nobody has written yet. The
-- behavioural cover for the fourth door lives in spec/s45_decree_active_spec.lua
-- (and for the first three in spec/s44_ca51_ca53_spec.lua:1005-1230) -- both
-- halves are wanted, because a source scan cannot prove the teardown WORKS and
-- a behavioural test cannot prove the eighth site will have one.

require("config")
require("state")

-- =========================================================
-- Source access. Paths are relative to the busted cwd (the repo root), the
-- idiom spec/s43_ca50_fence_spec.lua established. A file that cannot be opened
-- FAILS rather than skipping: a guard that cannot go red is the thing these
-- specs exist to stop being.
-- =========================================================

---@param path string
---@return string
local function must_read(path)
    local fh = io.open(path, "r")
    assert.is_not_nil(fh, "could not read " .. path .. " -- the scan cannot run, so it must not pass")
    local src = fh:read("*a")
    fh:close()
    return src
end

---Split preserving EMPTY lines. `gmatch("[^\n]+")` silently drops them, which
---shifts every reported line number after the first blank line -- and this
---fence reports nothing but line numbers.
---@param src string
---@return string[]
local function split_lines(src)
    local lines = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Blank out COMMENT-ONLY lines and cut TRAILING comments, index-preserving.
---
---Load-bearing here, not hygiene: the tree DOCUMENTS this pattern as much as it
---performs it. `lua/combat.lua:1904` ("...the just-killed target
---(State.units[target_id]=nil) can never be re-offered..."),
---`lua/effects/spells.lua:5070` and `lua/effects/legacies.lua:1453` all write
---`State.units[...] = nil` inside prose, and `lua/effects/legacies.lua:5804`
---writes `(current_activation.unit_id == unit_id)` inside prose. A scan that
---counted those would report four phantom sites and the census below would be
---unmaintainable.
---
---🔴 TRAILING COMMENTS ARE CUT TOO, and blanking only whole comment lines was a
---MEASURED hole (S45 review round). `local x = 1 -- see
---State.end_activation_if_active(id, u)` one line above a brand-new
---`State.units[id] = nil` satisfied Example 1's window, so the assertion whose
---message explains the freeze stayed GREEN on a site with no teardown at all and
---only the CENSUS went red -- the one constant this file tells a later session to
---re-baseline. "Explain the invariant in a comment beside the removal" is exactly
---what the person who writes the eighth site does.
---
---Cutting a trailing comment can only ever REMOVE a match, never add one, so it
---cannot manufacture a phantom site; the floors at "still matches the shapes it
---is looking for" are what prove it did not remove a real one. (A `--` inside a
---string literal on a code line would be cut as well. No removal, teardown or
---inline-block line in `lua/` carries one, and the floors would catch it.)
---@param lines string[]
---@return string[] same length, comment-only lines replaced by "", trailing comments cut
local function strip_comment_lines(lines)
    local out = {}
    for i = 1, #lines do
        out[i] = lines[i]:match("^%s*%-%-") and "" or (lines[i]:gsub("%-%-.*$", ""))
    end
    return out
end

---Every `.lua` file under `lua/`, RECURSIVELY, repo-relative and sorted.
---
---⚠️ NOT the s43 fence's `lua/_build_order.txt` read, and the difference
---matters for exactly one case: a module that exists in the tree but has not
---been added to the build order yet would be invisible to a build-order scan,
---and "I added the file but not the build line" is a plausible way to ship an
---eighth removal site. The recursive listing sees it. `io.popen` is available in
---busted's Lua here (Lua 5.4.8 on Windows, measured), so the listing is the
---primary; the build order is the fallback for a sandbox that refuses `popen`,
---and `the build order is a subset` is asserted below either way so a listing
---that silently under-reports cannot make this whole file vacuous.
---@return string[] paths, string source a human-readable note on which was used
local function engine_files()
    ---Absolute or relative path -> the `lua/...` tail, or nil.
    ---@param raw string
    ---@return string|nil
    local function to_rel(raw)
        local norm = raw:gsub("\\", "/")
        if norm:match("^lua/.+%.lua$") then
            return norm
        end
        -- Take the LAST "/lua/" rather than the first: a repo checked out under
        -- a path that itself contains a "lua" directory would otherwise be cut
        -- at the wrong place by a greedy match.
        local at, from = nil, 1
        while true do
            local s = norm:find("/lua/", from, true)
            if not s then
                break
            end
            at, from = s, s + 1
        end
        if at and norm:sub(-4) == ".lua" then
            return norm:sub(at + 1)
        end
        return nil
    end

    local seen, files = {}, {}
    local source = nil
    if type(io.popen) == "function" then
        local cmd = (package.config:sub(1, 1) == "\\") and [[dir /b /s lua\*.lua]] or [[find lua -name "*.lua"]]
        local ok, ph = pcall(io.popen, cmd)
        if ok and ph then
            local out = ph:read("*a") or ""
            ph:close()
            for line in out:gmatch("[^\r\n]+") do
                local rel = to_rel(line)
                if rel and not seen[rel] then
                    seen[rel], files[#files + 1] = true, rel
                end
            end
            if #files > 0 then
                source = "io.popen recursive listing (" .. cmd .. ")"
            end
        end
    end
    if not source then
        for rel in must_read("lua/_build_order.txt"):gmatch("[^\r\n]+") do
            rel = rel:match("^%s*(.-)%s*$")
            if rel ~= "" and rel:sub(1, 1) ~= "#" and rel:sub(-4) == ".lua" then
                rel = "lua/" .. rel
                if not seen[rel] then
                    seen[rel], files[#files + 1] = true, rel
                end
            end
        end
        source = "lua/_build_order.txt (io.popen unavailable or returned nothing)"
    end
    table.sort(files)
    return files, source
end

---The build order's own list, for the subset check.
---@return string[]
local function build_order_files()
    local files = {}
    for rel in must_read("lua/_build_order.txt"):gmatch("[^\r\n]+") do
        rel = rel:match("^%s*(.-)%s*$")
        if rel ~= "" and rel:sub(1, 1) ~= "#" and rel:sub(-4) == ".lua" then
            files[#files + 1] = "lua/" .. rel
        end
    end
    return files
end

---@param rel string
---@return string[] code lines, comment-only lines blanked, indices preserved
local function code_lines(rel)
    return strip_comment_lines(split_lines(must_read(rel)))
end

-- =========================================================
-- The three patterns, and the two windows.
-- =========================================================

---A registry-bypassing removal: `State.units[<anything>] = nil`.
---
---`==` cannot false-positive here: against `State.units[x] == nil` the `%s*=`
---consumes the first `=` and the literal `nil` is then matched against `= n`,
---which fails at every backtrack.
local REMOVAL = "State%.units%[.-%]%s*=%s*nil"

---THE one teardown. Matched WITH the `State.` prefix on purpose -- see the
---"old spelling is gone" example for why the bare name must not appear at all.
local TEARDOWN = "State%.end_activation_if_active%("

---The head and the tail of the six-line block that used to be copied around.
local INLINE_HEAD = "current_activation%.unit_id%s*=="
local INLINE_TAIL = "State%.current_activation%s*=%s*nil"

---How far above a removal the teardown call may sit. Generous on purpose:
---blank and comment lines between the two are allowed (a comment line is
---blanked, not deleted, so it still costs a line of budget), and the widest gap
---on the landed tree is 4 (Gift of Flesh, which deregisters its effects in
---between). The window is a readability allowance, not a correctness claim --
---nothing between the two reads `State.units`.
local TEARDOWN_WINDOW = 12

---How far below an `unit_id ==` test a `current_activation = nil` may sit before
---the pair is read as a re-inlined teardown.
---
---🔴 SIX, NOT FOUR, AND IT IS MEASURED. The canonical block spans 4 lines
---(`if ... unit_id == x then` / `if State.activation_order and unit then` /
---`last_player = ...` / `end` / `State.current_activation = nil`), but the copy
---in combat.lua's Cleave fallback wrote its condition as a multi-line `if ...
---and ... and ... then`, which spans FIVE. A window of 4 would have been GREEN
---on that shape -- i.e. green on a genuine re-inline. Six covers both with a
---line to spare.
---
---The cost of widening it is zero here, and that is measured too: on the landed
---tree, every `unit_id ==` site that is NOT a removal teardown
---(`lua/effects/registry.lua` Brutal Charge, and `lua/effects/templates.lua`
---set_flag / cap_ap / free_melee_attack / free_move) has NO
---`State.current_activation = nil` within TWENTY lines below it, and every
---`State.current_activation = nil` that is not a teardown (`lua/actions.lua` x2,
---`lua/effects/legacies.lua` Last Wail, `lua/phases.lua`, `lua/state.lua:97`,
---`lua/test_harness.lua` x3) has no `unit_id ==` within twenty lines above it.
---So this window exempts NOTHING on the landed tree -- there is no exemption
---list because nothing needs one.
local INLINE_WINDOW = 6

---@param lines string[] comment-stripped
---@param pattern string
---@return integer[] 1-based line numbers
local function rows_matching(lines, pattern)
    local hits = {}
    for i = 1, #lines do
        if lines[i]:find(pattern) then
            hits[#hits + 1] = i
        end
    end
    return hits
end

---The one file that IS the teardown, and therefore the only legal home for the
---pattern pair. Everything else in `lua/` is fenced.
local STATE = "lua/state.lua"

describe("S45: the source-scan fence on the activation teardown", function()
    -- =========================================================
    -- Anti-vacuity. Every floor below is a floor on the SCAN, not on the
    -- engine: if the listing stops listing, or a pattern stops matching, these
    -- fail LOUDLY instead of letting every later assertion pass on an empty set.
    -- =========================================================
    describe("the scan is really reading the engine", function()
        it("enumerates the whole tree, and every shipped module is in it", function()
            local files, source = engine_files()
            assert.is_true(#files >= 30, "the file listing came back a stub (" .. source .. "): " .. #files)
            local have = {}
            for _, rel in ipairs(files) do
                assert.is_true(#must_read(rel) > 0, rel .. " is empty")
                have[rel] = true
            end
            local missing = {}
            for _, rel in ipairs(build_order_files()) do
                if not have[rel] then
                    missing[#missing + 1] = rel
                end
            end
            assert.are.same(
                {},
                missing,
                "the scan (" .. source .. ") missed modules the TTS build ships -- every assertion below is vacuous"
            )
        end)

        it("still matches the shapes it is looking for", function()
            local files = engine_files()
            local removals, heads, tails = 0, 0, 0
            for _, rel in ipairs(files) do
                local lines = code_lines(rel)
                removals = removals + #rows_matching(lines, REMOVAL)
                heads = heads + #rows_matching(lines, INLINE_HEAD)
                tails = tails + #rows_matching(lines, INLINE_TAIL)
            end
            -- Floors, not counts (the census below pins the removals exactly).
            assert.is_true(removals >= 7, "the removal pattern stopped matching: " .. removals)
            assert.is_true(heads >= 5, "the `current_activation.unit_id ==` pattern stopped matching: " .. heads)
            assert.is_true(tails >= 8, "the `State.current_activation = nil` pattern stopped matching: " .. tails)
        end)

        it("strips comment-only lines, so the four prose mentions are not counted", function()
            -- Named individually because each one would create a phantom site in
            -- a different file, and a reader who does not know they exist cannot
            -- reconcile the census.
            -- S220: legacies.lua's REMOVAL prose went with the Everlasting Heart
            -- handler it described (the file now removes no unit at all).
            local prose = {
                { "lua/combat.lua", REMOVAL },
                { "lua/effects/spells.lua", REMOVAL },
                { "lua/effects/legacies.lua", INLINE_HEAD },
            }
            for _, entry in ipairs(prose) do
                local rel, pattern = entry[1], entry[2]
                local raw = split_lines(must_read(rel))
                local stripped = strip_comment_lines(raw)
                local in_prose = 0
                for i = 1, #raw do
                    if raw[i]:find(pattern) and stripped[i] == "" then
                        in_prose = in_prose + 1
                    end
                end
                assert.is_true(
                    in_prose >= 1,
                    rel
                        .. " no longer documents the pattern in prose -- if a comment was DELETED that is fine, but "
                        .. "if the strip stopped working the census below is measuring phantoms"
                )
            end
        end)

        it("blanks a TRAILING comment too, so prose beside CODE cannot answer for a call", function()
            -- 🔴 MEASURED, S45 review round (lens 1 MAJOR / lens 3 MAJOR-1). The strip
            -- used to blank comment-ONLY lines, so a code line whose TRAILING comment
            -- mentioned the call satisfied Example 1's window. The probe was
            -- `local x = 1 -- see State.end_activation_if_active(id, u)` immediately
            -- above a new `State.units[id] = nil`: @375 stayed GREEN on a site with no
            -- teardown at all, and the only thing that went red was the CENSUS -- the
            -- one constant this file explicitly tells a later session to re-baseline.
            -- So the hole closed itself the moment someone followed the instructions.
            local stripped = strip_comment_lines({
                "    local x = 1 -- see State.end_activation_if_active(id, u)",
                "    State.units[id] = nil -- teardown handled upstream",
                "    -- State.end_activation_if_active(id, u), in prose",
            })

            assert.is_nil(stripped[1]:find(TEARDOWN), "a TRAILING comment must not answer for a call: " .. stripped[1])
            assert.is_not_nil(
                stripped[2]:find(REMOVAL),
                "but the CODE on a line that carries a trailing comment must survive: " .. stripped[2]
            )
            assert.are.equal("", stripped[3], "and a comment-ONLY line is still blanked whole")
        end)

        it("is fencing a teardown that really exists, in exactly one place", function()
            assert.are.equal(
                "function",
                type(State.end_activation_if_active),
                "State.end_activation_if_active is gone -- the fence would then demand a call to nothing"
            )
            local defs = {}
            local DEFINITION = "function%s+State%.end_activation_if_active%s*%("
            for _, rel in ipairs(engine_files()) do
                for _, row in ipairs(rows_matching(code_lines(rel), DEFINITION)) do
                    defs[#defs + 1] = rel .. ":" .. row
                end
            end
            assert.are.equal(1, #defs, "the teardown must be defined exactly once: " .. table.concat(defs, ", "))
            assert.is_true(
                defs[1]:sub(1, #STATE + 1) == STATE .. ":",
                "the teardown belongs in "
                    .. STATE
                    .. " (State is concatenated first, so every module can call it): "
                    .. defs[1]
            )
        end)
    end)

    -- =========================================================
    -- EXAMPLE 1. Every registry-bypassing removal tears the activation down.
    -- NO exemption list.
    -- =========================================================
    describe("every `State.units[x] = nil` is preceded by the teardown", function()
        ---@return table[] { file, line, call_at } for every removal in the tree
        local function removal_sites()
            local sites = {}
            for _, rel in ipairs(engine_files()) do
                local lines = code_lines(rel)
                for _, row in ipairs(rows_matching(lines, REMOVAL)) do
                    local call_at = nil
                    -- The same line counts too, so `teardown(x); units[x] = nil`
                    -- written as a one-liner is not a false positive.
                    for j = row, math.max(1, row - TEARDOWN_WINDOW), -1 do
                        if lines[j]:find(TEARDOWN) then
                            call_at = j
                            break
                        end
                    end
                    sites[#sites + 1] = { file = rel, line = row, call_at = call_at }
                end
            end
            return sites
        end

        it("has no removal anywhere in lua/ without a teardown call above it", function()
            local bare = {}
            for _, site in ipairs(removal_sites()) do
                if site.file ~= STATE and not site.call_at then
                    bare[#bare + 1] = site.file .. ":" .. site.line
                end
            end
            assert.are.same(
                {},
                bare,
                "a unit is dropped from State.units with NO activation teardown within "
                    .. TEARDOWN_WINDOW
                    .. " lines above it. If that unit is the ACTIVE one the table FREEZES, silently: "
                    .. "State.current_activation keeps naming it, _handoff_if_activation_ended refuses to hand off, "
                    .. "_prompt_action early-returns. Call State.end_activation_if_active(<id>, <unit>) first"
            )
        end)

        it(
            "counts exactly the 8 removal sites (S45's 7, round 16b's and S294's probes, less S220's Heart), per file",
            function()
                -- A DELETED site is as interesting as an added one: it means a
                -- removal moved somewhere this fence is not looking, or that a whole
                -- effect stopped removing its unit. A later session that legitimately
                -- changes the count edits these numbers and says why.
                local census = {}
                for _, site in ipairs(removal_sites()) do
                    census[site.file] = (census[site.file] or 0) + 1
                end
                assert.are.same({
                    -- `Combat.process_defeat`'s own `_after_defeat_window` (the site
                    -- that defines the shape -- NOT `_finalize_defeat`, which is a
                    -- different closure and contains neither half) and the Cleave
                    -- pcall fallback's force-clean.
                    ["lua/combat.lua"] = 2,
                    -- (S220: the Everlasting Heart's own removal in legacies.lua is
                    -- gone -- its carrier is defeated by the sweep above.)
                    -- Gift of Flesh, Decree of Valcaris, Deadly Bargain,
                    -- _return_unit_to_hand.
                    ["lua/effects/spells.lua"] = 4,
                    -- Round 16b (S167): AB.deploy_closes_in takes out the temporary
                    -- deploy-probe base it placed for an AB.can_leave check. The probe
                    -- is never the active unit; the teardown call keeps the shape.
                    -- S299: AB.with_probe, the single removal site for every route
                    -- probe (AB.pocket_closed's "__ab_pocket_probe", AB.deploy_place_claims'
                    -- "__ab_claim_probe"): it takes out the base it placed (a private id
                    -- no activation can name, removed after the pcall even on error);
                    -- the teardown call keeps the shape, as above.
                    ["lua/agent_view.lua"] = 2,
                }, census, "the removal census moved -- find WHICH site changed before re-baselining this")
            end
        )

        it("keeps " .. STATE .. " itself free of the pattern", function()
            -- The one file the fence would have to exempt, exempted to ZERO
            -- rather than waved through: a future removal written INSIDE
            -- state.lua would sit next to the teardown and could not be fenced
            -- by the window rule, so the fence asserts there is no such site at
            -- all and a new one is seen the day it lands.
            assert.are.same(
                {},
                rows_matching(code_lines(STATE), REMOVAL),
                STATE .. " now removes a unit itself -- decide deliberately how this fence should treat it"
            )
        end)
    end)

    -- =========================================================
    -- EXAMPLE 2. The old spelling is gone, and nobody re-inlines the block.
    -- =========================================================
    describe("the teardown is CALLED, never copied", function()
        it("has no file-local `_end_activation_if_active` left anywhere", function()
            -- The S44 helper was a `local function` in effects/spells.lua, so
            -- combat.lua and legacies.lua could not call it and carried their own
            -- copies instead. The bare name reappearing means a second private
            -- copy is back. The `State.`-prefixed call does NOT match this: the
            -- character before `end_activation_if_active` is a dot, not `_`.
            local hits = {}
            for _, rel in ipairs(engine_files()) do
                for _, row in ipairs(rows_matching(code_lines(rel), "_end_activation_if_active")) do
                    hits[#hits + 1] = rel .. ":" .. row
                end
            end
            assert.are.same(
                {},
                hits,
                "the file-local spelling is back -- call State.end_activation_if_active instead: "
                    .. table.concat(hits, ", ")
            )
        end)

        it("has nobody re-inlining the six lines outside " .. STATE, function()
            local inlined = {}
            for _, rel in ipairs(engine_files()) do
                if rel ~= STATE then
                    local lines = code_lines(rel)
                    for _, head in ipairs(rows_matching(lines, INLINE_HEAD)) do
                        for j = head + 1, math.min(#lines, head + INLINE_WINDOW) do
                            if lines[j]:find(INLINE_TAIL) then
                                inlined[#inlined + 1] = rel .. ":" .. head .. " -> " .. rel .. ":" .. j
                                break
                            end
                        end
                    end
                end
            end
            assert.are.same(
                {},
                inlined,
                "the teardown block is written out inline instead of calling State.end_activation_if_active. "
                    .. "Four live freezes came from four copies of these six lines drifting apart"
            )
        end)

        it("keeps the pair in " .. STATE .. ", where it belongs", function()
            -- The mirror of the example above: if state.lua stopped containing
            -- the pair, the exemption granted there is covering nothing and the
            -- previous example has quietly lost its only real subject.
            local lines = code_lines(STATE)
            local paired = false
            for _, head in ipairs(rows_matching(lines, INLINE_HEAD)) do
                for j = head + 1, math.min(#lines, head + INLINE_WINDOW) do
                    if lines[j]:find(INLINE_TAIL) then
                        paired = true
                        break
                    end
                end
            end
            assert.is_true(paired, STATE .. " no longer holds the teardown block the rest of the tree is fenced from")
        end)
    end)

    -- =========================================================
    -- What the teardown actually does. A source scan cannot prove the call
    -- WORKS, and TWO of the six replaced blocks were not byte-identical: the
    -- Cleave fallback (which hoisted both tests into its outer condition) and
    -- Everlasting Heart (no `and unit`, and a local `owner`). The three
    -- effects/spells.lua sites were already calling the S44 file-local helper,
    -- and `_after_defeat_window`'s block differed only in indentation.
    -- =========================================================
    describe("State.end_activation_if_active", function()
        before_each(function()
            State.init()
            State.current_activation = { unit_id = "u1", ap = 2 }
            State.activation_order = { last_player = "player2" }
        end)

        it("clears the slot and records the seat when the removed unit IS active", function()
            State.end_activation_if_active("u1", { owner = "player1" })

            assert.is_nil(State.current_activation, "the activation of a unit that is leaving play must not survive")
            assert.are.equal(
                "player1",
                State.activation_order.last_player,
                "recorded HERE because Actions.end_activation would read a nil unit by the time it ran"
            )
        end)

        it("leaves a DIFFERENT unit's activation entirely alone", function()
            State.end_activation_if_active("u2", { owner = "player1" })

            assert.is_not_nil(State.current_activation, "removing a bystander must not end the caster's turn")
            assert.are.equal("u1", State.current_activation.unit_id)
            assert.are.equal("player2", State.activation_order.last_player, "and must not rewrite the seat bookkeeping")
        end)

        it("still clears the slot when the unit table is nil", function()
            -- The `and unit` guard covers `last_player` ONLY. A caller that has
            -- already lost its unit table still needs the freeze fixed, and
            -- leaving the slot set would be the whole defect with a different
            -- cause.
            State.end_activation_if_active("u1", nil)

            assert.is_nil(State.current_activation, "the slot is cleared whether or not the unit table survived")
            assert.are.equal("player2", State.activation_order.last_player, "and last_player is left as it was")
        end)

        it("still clears the slot when there is no activation_order at all", function()
            -- 🔴 A DELIBERATE BEHAVIOUR CHANGE, recorded here so it is not
            -- mistaken for a refactor. combat.lua's Cleave fallback used to hoist
            -- `State.activation_order` into its OUTER condition, so a nil
            -- activation_order left `State.current_activation` set -- the freeze,
            -- via the one path that was supposed to be the safety net. The shared
            -- teardown gates only `last_player` on it.
            State.activation_order = nil

            State.end_activation_if_active("u1", { owner = "player1" })

            assert.is_nil(State.current_activation, "a missing activation_order must not leave the slot set")
        end)

        it("is a no-op when nothing is activated", function()
            State.current_activation = nil

            State.end_activation_if_active("u1", { owner = "player1" })

            assert.is_nil(State.current_activation)
            assert.are.equal("player2", State.activation_order.last_player)
        end)
    end)
end)
