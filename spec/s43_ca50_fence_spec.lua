-- S43 / CA-50 -- THE SOURCE-SCAN FENCE for item-event reasons. NOT A BUG HUNT.
--
-- 🔴 READ THIS BEFORE READING A GREEN RESULT AS "the sweep found nothing".
-- The measurement was already done, once, by hand (S43 Stage D, on the landed
-- A+B+C tree): 30 production calls to the three attachment mutators, each one
-- carrying an explicit `{ reason = "<word>" }`; 7 more in the harness, all
-- `play`; 6 exempt sites inside `lua/effects/registry.lua` itself (3 definition
-- lines, 1 internal forward, and the `transfer_attachments` pair); and exactly
-- one `Events.fire` per item event, both in the registry.
--
-- These specs exist to keep that true as the engine grows. A green run means
-- the fence is intact, NOT that a search came up empty. The failure this guards
-- against is a FUTURE one: a 31st call site written with no reason at all, or
-- with a word the vocabulary does not contain.
--
-- ⚠️ WHY A SOURCE SCAN AND NOT A BEHAVIOURAL TEST. The emitters DEFAULT rather
-- than throw: a reason-less equip still reads as `play` and a reason-less
-- unequip still reads as `destroy`, precisely so the ~5,800 pre-S43 specs stay
-- green. That default is what makes a missing reason INVISIBLE at runtime --
-- Hammerhaft's Heritage would simply resume drawing on a rollback re-equip and
-- paying out on a Barter return-to-deck, which IS the defect CA-50 closed. The
-- missing half of the guard is bought back here, and only here: the fence is
-- what makes every PRODUCTION call site state its intent out loud.
--
-- The vocabulary is never written down twice. It is read out of
-- `EffectRegistry.ITEM_EVENT_REASONS` at run time, so a word added to the
-- engine is a word this fence accepts, and a word removed from the engine turns
-- every call site that still uses it red.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")

-- =========================================================
-- Source access. Paths are relative to the busted cwd (the repo root), the
-- idiom spec/s37_render_coverage_spec.lua and spec/s37_deck_mirror_spec.lua
-- established. A file that cannot be opened FAILS rather than skipping: a guard
-- that cannot go red is the thing these specs exist to stop being.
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
---shifts every reported line number after the first blank line.
---@param src string
---@return string[]
local function split_lines(src)
    local lines = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Blank out COMMENT-ONLY lines, index-preserving.
---
---Needed because the tree documents these calls as much as it makes them:
---`lua/combat.lua:1283` and `lua/effects/spells.lua:142` both name
---`unequip_attachment` inside a comment, and a scan that counted those would
---report phantom reason-less sites.
---@param lines string[]
---@return string[] same length, comment-only lines replaced by ""
local function strip_comment_lines(lines)
    local out = {}
    for i = 1, #lines do
        out[i] = lines[i]:match("^%s*%-%-") and "" or lines[i]
    end
    return out
end

---Every module the TTS build concatenates, read out of lua/_build_order.txt
---rather than globbed or hand-listed: that file IS the definition of "the
---engine" for scripts/build_lua.py, so a module added to the build is
---automatically added to this fence.
---@return string[] repo-relative paths
local function engine_files()
    local files = {}
    for rel in must_read("lua/_build_order.txt"):gmatch("[^\r\n]+") do
        rel = rel:match("^%s*(.-)%s*$")
        if rel ~= "" and rel:sub(1, 1) ~= "#" and rel:sub(-4) == ".lua" then
            files[#files + 1] = "lua/" .. rel
        end
    end
    return files
end

-- =========================================================
-- The scan itself.
-- =========================================================

---The three mutators the fence covers. Matched by EXACT captured name after a
---leading dot, never by substring: `equip_attachment(` is a substring of
---`unequip_attachment(`, and `unequip_attachment(` is a prefix of
---`unequip_attachment_at(`, so a `find(..., true)` scan would triple-count.
local MUTATORS = {
    equip_attachment = true,
    unequip_attachment = true,
    unequip_attachment_at = true,
}

---Read a whole call, from its opening paren to the matching close, across as
---many lines as it spans. Barter's rollback is written over four lines
---(`spells.lua:6929`), so a one-line regex would miss its `reason` entirely and
---report the site as bare.
---@param lines string[] comment-stripped lines
---@param row integer line the opening paren is on
---@param col integer 1-based column of the opening paren
---@return string|nil text including both parens; nil when never balanced
local function balanced_call(lines, row, col)
    local depth, chunks = 0, {}
    local r, c = row, col
    while r <= #lines do
        local line = lines[r]
        while c <= #line do
            local ch = line:sub(c, c)
            chunks[#chunks + 1] = ch
            if ch == "(" then
                depth = depth + 1
            elseif ch == ")" then
                depth = depth - 1
                if depth == 0 then
                    return table.concat(chunks)
                end
            end
            c = c + 1
        end
        chunks[#chunks + 1] = "\n"
        r, c = r + 1, 1
    end
    return nil
end

---A `local <ident> = { ... reason = "<word>" ... }` assignment in this file.
---@param lines string[] comment-stripped lines
---@param ident string
---@return integer|nil row, string|nil reason
local function local_opts_table(lines, ident)
    for row = 1, #lines do
        local body = lines[row]:match("^%s*local%s+" .. ident .. "%s*=%s*(%b{})")
        if body then
            return row, body:match('reason%s*=%s*"(%w+)"')
        end
    end
    return nil, nil
end

---Split a balanced call into its TOP-LEVEL arguments.
---
---🔴 WHY THE ARITY MATTERS, and why reading the reason "somewhere in the call"
---is not enough (S43 review F6). All three mutators take `opts` as the FOURTH
---positional argument. Drop the third and the call still parses, still carries
---a visible `reason = "swap"`, and is still WRONG: the opts table lands in the
---`index` slot, `opts` arrives nil, and the emitter silently defaults the
---reason -- which is the exact class of silence CA-50 closed. The adjudicator
---mutated `unequip_attachment(a_id, name, nil, swap_opts)` to
---`unequip_attachment(a_id, name, swap_opts)` on a copy and the fence stayed
---green before this split existed. So the reason is located BY ARGUMENT INDEX,
---never by a match against the whole call text.
---
---Commas inside nested parens/braces/brackets and inside string literals do not
---split: Barter's rollback passes `#(State.units[ally_id].attachments or {})`
---as its second argument.
---@param text string|nil the balanced call text, INCLUDING both parens
---@return string[]|nil args trimmed top-level arguments; nil when malformed
local function split_args(text)
    if not text or text:sub(1, 1) ~= "(" or text:sub(-1) ~= ")" then
        return nil
    end
    local body = text:sub(2, -2)
    local args, cur, depth, quote, i = {}, {}, 0, nil, 1
    while i <= #body do
        local ch = body:sub(i, i)
        cur[#cur + 1] = ch
        if quote then
            if ch == "\\" then
                i = i + 1
                cur[#cur + 1] = body:sub(i, i)
            elseif ch == quote then
                quote = nil
            end
        elseif ch == '"' or ch == "'" then
            quote = ch
        elseif ch == "(" or ch == "{" or ch == "[" then
            depth = depth + 1
        elseif ch == ")" or ch == "}" or ch == "]" then
            depth = depth - 1
        elseif ch == "," and depth == 0 then
            cur[#cur] = nil -- the comma itself belongs to neither argument
            args[#args + 1] = table.concat(cur)
            cur = {}
        end
        i = i + 1
    end
    local tail = table.concat(cur)
    if #args > 0 or tail:match("%S") then
        args[#args + 1] = tail
    end
    for k = 1, #args do
        args[k] = args[k]:match("^%s*(.-)%s*$")
    end
    return args
end

---@class FenceSite
---@field file string
---@field line integer
---@field name string one of MUTATORS
---@field is_definition boolean
---@field text string|nil the balanced call text
---@field args string[]|nil top-level arguments
---@field reason string|nil the resolved reason word
---@field opts_index integer|nil which ARGUMENT carried the reason
---@field how string "literal" | "shared:<ident>" | "unresolved"

---@param rel string repo-relative path
---@return FenceSite[]
local function scan_file(rel)
    local raw = split_lines(must_read(rel))
    local lines = strip_comment_lines(raw)
    local sites = {}
    for row = 1, #lines do
        local line, init = lines[row], 1
        while true do
            local s, e, name = line:find("%.([%w_]+)%(", init)
            if not s then
                break
            end
            if MUTATORS[name] then
                local text = balanced_call(lines, row, e)
                local args = split_args(text)
                local reason, how, opts_index = nil, "unresolved", nil
                for idx = 1, (args and #args or 0) do
                    local arg = args[idx]
                    -- An inline opts table: `{ reason = "swap" }`.
                    local literal = arg:match("^%b{}$") and arg:match('reason%s*=%s*"(%w+)"')
                    if literal then
                        reason, how, opts_index = literal, "literal", idx
                        break
                    end
                    -- The ONE shared-opts shape Stage C used: a bare identifier
                    -- bound to a literal opts table earlier in the same file.
                    local ident = arg:match("^([%a_][%w_]*)$")
                    if ident then
                        local at, word = local_opts_table(lines, ident)
                        if at and word and at < row then
                            reason, how, opts_index = word, "shared:" .. ident, idx
                            break
                        end
                    end
                end
                sites[#sites + 1] = {
                    file = rel,
                    line = row,
                    name = name,
                    is_definition = raw[row]:match("^%s*function%s") ~= nil,
                    text = text,
                    args = args,
                    reason = reason,
                    opts_index = opts_index,
                    how = how,
                }
            end
            init = e + 1
        end
    end
    return sites
end

---Every mutator site in the whole build, in build order.
---@return FenceSite[]
local function scan_build()
    local all = {}
    for _, rel in ipairs(engine_files()) do
        for _, site in ipairs(scan_file(rel)) do
            all[#all + 1] = site
        end
    end
    return all
end

---@param site FenceSite
---@return string
local function where(site)
    return site.file .. ":" .. site.line .. " (" .. site.name .. ")"
end

-- The registry DEFINES the mutators, so its own file is the one exemption --
-- and the exempt set is pinned below rather than waved through, so a NEW
-- internal site cannot hide behind the exemption.
local REGISTRY = "lua/effects/registry.lua"
-- The in-TTS harness is production code in the build, but its equips are
-- scenario setup rather than a printed effect, so it is counted separately.
local HARNESS = "lua/test_harness.lua"

describe("S43 / CA-50: the source-scan fence on item-event reasons", function()
    -- =========================================================
    -- Anti-vacuity. Every number below is a floor on the SCAN, not on the
    -- engine: if the build order stops listing files, or the paren walk stops
    -- balancing, or the mutator names get renamed out from under the pattern,
    -- these fail LOUDLY instead of letting every later assertion pass on an
    -- empty set.
    -- =========================================================
    describe("the scan is really reading the engine", function()
        it("reads a build that is really there", function()
            local files = engine_files()
            assert.is_true(#files >= 30, "the build order lists the whole engine, not a stub: " .. #files)
            for _, rel in ipairs(files) do
                assert.is_true(#must_read(rel) > 0, rel .. " is empty")
            end
        end)

        it("finds mutator sites, and balances every one of them", function()
            local sites = scan_build()
            assert.is_true(#sites >= 40, "the mutator scan matched almost nothing: " .. #sites)
            for _, site in ipairs(sites) do
                assert.is_not_nil(site.text, "unbalanced parens at " .. where(site) .. " -- the scan cannot judge it")
            end
        end)

        it("reads its vocabulary from the engine, not from a second copy here", function()
            assert.is_table(EffectRegistry.ITEM_EVENT_REASONS, "EffectRegistry.ITEM_EVENT_REASONS is gone")
            local n = 0
            for _ in pairs(EffectRegistry.ITEM_EVENT_REASONS) do
                n = n + 1
            end
            -- S53 / CA-30 added `defeat`: destroyed WITH the bearer, already
            -- counted by the defeat's own mastery award. R-S53-3 added `banish`:
            -- Deadly Bargain's un-received kit, collateral of a banish.
            assert.are.equal(8, n, "the reason vocabulary changed size -- update the census below deliberately")
            local words = { "play", "destroy", "defeat", "banish", "returned", "transfer", "swap", "rollback" }
            for _, word in ipairs(words) do
                assert.is_true(EffectRegistry.ITEM_EVENT_REASONS[word] == true, "vocabulary lost " .. word)
            end
            -- "returned", never "return": `return` is a Lua keyword and could
            -- be written neither as a bare table key nor as `opts.return`.
            assert.is_nil(EffectRegistry.ITEM_EVENT_REASONS["return"], "the keyword spelling must not be a reason")
        end)
    end)

    -- =========================================================
    -- THE FENCE. Every production call states its intent, in the engine's own
    -- vocabulary.
    -- =========================================================
    describe("every production call carries an explicit, known reason", function()
        it("has no bare call and no unknown word anywhere outside the registry", function()
            local bare, unknown = {}, {}
            for _, site in ipairs(scan_build()) do
                if site.file ~= REGISTRY and not site.is_definition then
                    if not site.reason then
                        bare[#bare + 1] = where(site)
                    elseif not EffectRegistry.ITEM_EVENT_REASONS[site.reason] then
                        unknown[#unknown + 1] = where(site) .. ' reason="' .. site.reason .. '"'
                    end
                end
            end
            assert.are.same({}, bare, "call sites with NO reason -- they silently default and the defect returns")
            assert.are.same({}, unknown, "call sites with a word the engine's vocabulary does not contain")
        end)

        -- S43 review F6. A reason that is PRESENT but in the wrong positional
        -- slot is worse than a missing one: it reads as correct at the call
        -- site and defaults silently at the emitter. Measured on a copy --
        -- deleting the `nil` from `unequip_attachment(a_id, name, nil,
        -- swap_opts)` left every other assertion in this file green.
        it("passes opts as the FOURTH argument at every call, definition and all", function()
            local wrong_arity, wrong_slot = {}, {}
            for _, site in ipairs(scan_build()) do
                local argc = site.args and #site.args or -1
                if argc ~= 4 then
                    wrong_arity[#wrong_arity + 1] = where(site) .. " takes " .. argc .. " arguments"
                elseif site.opts_index and site.opts_index ~= 4 then
                    wrong_slot[#wrong_slot + 1] = where(site) .. " carries its reason in argument " .. site.opts_index
                end
            end
            -- The DEFINITIONS are in this sweep too, so the "fourth slot" claim
            -- is anchored to the real signatures rather than to a memory of
            -- them: reorder a parameter list and this goes red with the rest.
            assert.are.same({}, wrong_arity, "all three mutators are (unit, a, b, opts) -- 4 positional arguments")
            assert.are.same({}, wrong_slot, "the opts table is the 4th argument; anywhere else lands in a data slot")
        end)

        it("names the fourth parameter opts in all three definitions", function()
            local defs = {}
            for _, site in ipairs(scan_file(REGISTRY)) do
                if site.is_definition then
                    defs[site.name] = site.args and site.args[4]
                end
            end
            assert.are.same({
                equip_attachment = "opts",
                unequip_attachment = "opts",
                unequip_attachment_at = "opts",
            }, defs, "the reason travels in the 4th parameter, and it is called opts in all three")
        end)

        it("counts exactly the 30 production sites S43 landed, per file", function()
            local census = {}
            for _, site in ipairs(scan_build()) do
                if site.file ~= REGISTRY and site.file ~= HARNESS and not site.is_definition then
                    census[site.file] = (census[site.file] or 0) + 1
                end
            end
            assert.are.same({
                ["lua/phases.lua"] = 10,
                ["lua/endgame.lua"] = 1,
                ["lua/effects/spells.lua"] = 14,
                ["lua/effects/spells_swift.lua"] = 2,
                ["lua/effects/legacies.lua"] = 2,
                ["lua/effects/skills.lua"] = 1,
                -- S77: Convoke Fallen's kit move (equip first, unequip on
                -- success -- Back for More's pair), both `transfer`.
                ["lua/effects/convoke.lua"] = 2,
                -- S78: Ymirian Rage's relic swap (PackSpellsA.swap_relic):
                -- the returned relic off, the top relic on -- both `transfer`.
                ["lua/effects/pack_spells_a.lua"] = 2,
                -- S78 F3 (ruling SM-e): the over-slot item shed after a Soul
                -- Mimicry restore (SoulMimicry.shed_excess_items) -- `returned`.
                ["lua/effects/soul_mimicry.lua"] = 1,
            }, census, "the production census moved -- a call site was added, removed or moved file")
        end)

        it("counts exactly 14 harness sites, all of them plays but S131's one transfer", function()
            local n = 0
            local transfers = 0
            for _, site in ipairs(scan_file(HARNESS)) do
                assert.is_false(site.is_definition, HARNESS .. " does not define the mutators")
                if site.reason == "transfer" then
                    transfers = transfers + 1
                else
                    assert.are.equal("play", site.reason, "harness site " .. where(site) .. " is not a play")
                end
                n = n + 1
            end
            -- S131: + 2 -- Barter (S130) equips only "If you do" return "an item
            -- you own in play" (card text), so s38ui seeds a holder (a play) and
            -- s40ui's `old_holder` seeds a bound S40 Old as a TRANSFER: a play
            -- there would raise Hammerhaft's Heritage before the cast under test.
            assert.are.equal(1, transfers, "only s40ui's old_holder seeds with a transfer")
            -- S66 (G1): + 3 -- the two same-name scenarios equip Great Shield,
            -- Reinforced Plate and Vengeance and Retribution through the real
            -- equip path against CARD_DB.
            -- S67 (CA-G7): + 2 -- s30.recalled_shatter_walks_both_slots and
            -- s31.spell_plunder_inner_walk equip Scout's Boots on the Shatter
            -- target through the real equip path.
            assert.are.equal(14, n, "the harness equip count moved")
        end)
    end)

    -- =========================================================
    -- The word census. Which reason is used where -- the part of the fence a
    -- reviewer can read without opening six files.
    -- =========================================================
    describe("the reason census", function()
        ---@return table<string, integer> word -> production site count
        local function production_by_word()
            local by = {}
            for _, site in ipairs(scan_build()) do
                if site.file ~= REGISTRY and site.file ~= HARNESS and not site.is_definition then
                    -- `or "<none>"` so a reason-less site shows up as a COUNTED
                    -- bucket in the diff rather than throwing on a nil key --
                    -- an error and a failure read very differently in a report.
                    local word = site.reason or "<none>"
                    by[word] = (by[word] or 0) + 1
                end
            end
            return by
        end

        it("spends every word in the vocabulary, in the measured proportions", function()
            assert.are.same({
                -- deploy-from-hand (phases), Call to Arms + Barter's tutored
                -- equip (spells), Reforge (skills). The ONLY four sites that
                -- may raise Hammerhaft's draw prompt.
                play = 4,
                -- Shatter (spells), Caldera's Fist (legacies) -- plus
                -- Demanifest's relic arm (spells), which carries the word for
                -- THIS fence's sake and pays nothing:
                -- `fire_item_destroyed` is relic-gated inside, as that site's
                -- own comment says ("INERT at runtime either way").
                --
                -- ⚠️ So these four are NOT the set that pays Hammerhaft's echo,
                -- and this count must not be read as one (S43 review F13). The
                -- payers are the THREE live unequips above plus FOUR sites
                -- this census cannot see at all, because they call the emitter
                -- directly instead of a mutator: combat.lua's defeat sweep,
                -- spells.lua's Gift of Flesh, spells.lua's Deadly Bargain
                -- `_destroy_unreceived_kit`, and registry.lua's
                -- transfer_attachments slot-full discard arm. The spells and
                -- combat ones are fenced under "the emitters" below. (S53 /
                -- CA-30: the sweep and Gift of Flesh now fire `defeat`, and
                -- Deadly Bargain fires `banish` (R-S53-3) -- Hammerhaft pays
                -- both, the item-destroyed MASTERY award pays neither.)
                -- S53 / R-S53-4: Everlasting Heart left this bucket for
                -- `defeat` below -- it is down from 4 because the Heart is now
                -- a defeat, not because a destroy site was lost.
                destroy = 3,
                -- S53 / R-S53-4: Everlasting Heart (legacies) -- the ONE
                -- mutator site that may carry `defeat`. The Heart awards the
                -- unit + kit defeat mastery itself before stripping the kit, so
                -- its unequips must not pay the item-destroyed award again.
                defeat = 1,
                -- Rebounding Throw, Barter's worn item, Demanifest's non-relic
                -- arm -- back to a deck or a hand, not destroyed. S78 F3 (SM-e):
                -- + 1, Soul Mimicry's over-slot item to the discard -- it lost
                -- its slot, it was not destroyed (no mastery, no Hammerhaft).
                returned = 4,
                -- Everkeep's pair (phases), the relic claim (endgame), Decree
                -- of Valcaris, Deadly Bargain, _reequip_snapshot (spells), Back
                -- for More's pair (spells_swift). S77: + Convoke Fallen's pair
                -- (effects/convoke.lua) -- the kit moves onto the successor.
                -- S78: + Ymirian Rage's relic swap pair (effects/pack_spells_a.lua).
                transfer = 12,
                -- The deploy swap's two unequips and its equip (phases).
                swap = 3,
                -- Call to Arms, Barter x3 (spells) and the deploy swap's four
                -- rollback arms (phases).
                rollback = 8,
            }, production_by_word(), "the reason mix moved -- check WHICH site changed meaning before re-baselining")
        end)

        it("leaves no vocabulary word unused", function()
            local by = production_by_word()
            for word in pairs(EffectRegistry.ITEM_EVENT_REASONS) do
                -- S53 / CA-30 + R-S53-4: `defeat` is spent by the two
                -- emitter-direct defeat paths (combat.lua's sweep, Gift of
                -- Flesh -- invisible to this mutator census, pinned under "the
                -- emitters" below) and by exactly one mutator, Everlasting
                -- Heart's unequip (the Heart IS a defeat and pays unit + kit
                -- itself), pinned just below. R-S53-3: `banish` likewise -- spent only by Deadly Bargain's
                -- direct emitter call, pinned under "the emitters" below.
                if word == "defeat" then
                    local sites = {}
                    for _, site in ipairs(scan_build()) do
                        if site.reason == "defeat" and not site.is_definition then
                            -- The Heart's loop names its item `doomed.name`;
                            -- Caldera's Fist (the file's other site) `pick.item`.
                            sites[#sites + 1] = site.file .. " " .. tostring(site.args and site.args[2])
                        end
                    end
                    assert.are.same(
                        { "lua/effects/legacies.lua doomed.name" },
                        sites,
                        "`defeat` on a mutator is Everlasting Heart's alone (R-S53-4)"
                    )
                elseif word == "banish" then
                    assert.is_nil(by[word], "a mutator site claims `" .. word .. "` -- emitter-direct words only")
                else
                    assert.is_true((by[word] or 0) > 0, "vocabulary word '" .. word .. "' has no production site")
                end
            end
        end)

        it("resolves the shared-opts calls to a literal table above them", function()
            local shared = {}
            for _, site in ipairs(scan_build()) do
                if site.how:sub(1, 7) == "shared:" then
                    shared[#shared + 1] = where(site) .. " <- " .. site.how
                end
            end
            -- Stage C used TWO shared tables in phases.lua, not the single pair
            -- the brief anticipated: `local swap_opts = { reason = "swap" }`
            -- serves the deploy swap's three calls and `local rollback_opts =
            -- { reason = "rollback" }` serves its four rollback arms. Both are
            -- file-local literals declared above every call that reads them, so
            -- the fence resolves them rather than exempting them.
            assert.are.equal(7, #shared, "the shared-opts set moved: " .. table.concat(shared, ", "))
            for _, entry in ipairs(shared) do
                assert.is_true(
                    entry:sub(1, #"lua/phases.lua:") == "lua/phases.lua:",
                    "a shared opts table appeared outside phases.lua: " .. entry
                )
            end
        end)
    end)

    -- =========================================================
    -- The registry's own exemption, pinned so it cannot grow.
    -- =========================================================
    describe("lua/effects/registry.lua -- the one exempt file", function()
        it("exempts exactly 3 definitions, 1 internal forward and the transfer pair", function()
            local defs, forwards, literals = {}, {}, {}
            for _, site in ipairs(scan_file(REGISTRY)) do
                if site.is_definition then
                    defs[#defs + 1] = where(site)
                elseif site.reason then
                    literals[#literals + 1] = where(site) .. ' reason="' .. site.reason .. '"'
                else
                    forwards[#forwards + 1] = where(site)
                end
            end
            assert.are.equal(3, #defs, "the registry defines three mutators: " .. table.concat(defs, ", "))
            -- unequip_attachment_at's tail: it derives the name from the index
            -- and hands `opts` straight through, so the reason is the CALLER's.
            assert.are.equal(1, #forwards, "unresolved registry sites: " .. table.concat(forwards, ", "))
            -- transfer_attachments' pair -- both halves say "transfer", which
            -- is what stops a Hammerhaft seat being paid for a relic hand-off.
            assert.are.equal(2, #literals, "registry literal sites: " .. table.concat(literals, ", "))
            for _, entry in ipairs(literals) do
                assert.is_truthy(entry:match('reason="transfer"'), "not a transfer: " .. entry)
            end
        end)
    end)

    -- =========================================================
    -- The emitters. One `Events.fire` per item event in the whole tree, and
    -- `fire_item_destroyed` reachable from exactly the two non-registry paths
    -- that never went through the registry at all.
    -- =========================================================
    describe("the emitters", function()
        ---@param src string
        ---@param needle string plain substring
        ---@return integer
        local function count_plain(src, needle)
            local n, idx = 0, 1
            while true do
                local s, e = src:find(needle, idx, true)
                if not s then
                    return n
                end
                n, idx = n + 1, e + 1
            end
        end

        ---@param rel string
        ---@return string comment-only lines removed
        local function code_of(rel)
            return table.concat(strip_comment_lines(split_lines(must_read(rel))), "\n")
        end

        it("fires each item event from exactly one place, both in the registry", function()
            local equipped, destroyed = {}, {}
            for _, rel in ipairs(engine_files()) do
                local src = code_of(rel)
                local e = count_plain(src, 'Events.fire("on_item_equipped"')
                local d = count_plain(src, 'Events.fire("on_item_destroyed"')
                if e > 0 then
                    equipped[rel] = e
                end
                if d > 0 then
                    destroyed[rel] = d
                end
            end
            assert.are.same({ [REGISTRY] = 1 }, equipped, "on_item_equipped must have exactly one emitter")
            assert.are.same({ [REGISTRY] = 1 }, destroyed, "on_item_destroyed must have exactly one emitter")
        end)

        it("reaches fire_item_destroyed from exactly two files outside the registry", function()
            local outside = {}
            for _, rel in ipairs(engine_files()) do
                if rel ~= REGISTRY then
                    local n = count_plain(code_of(rel), "EffectRegistry.fire_item_destroyed")
                    if n > 0 then
                        outside[rel] = n
                    end
                end
            end
            -- Two references each: the `if EffectRegistry.fire_item_destroyed`
            -- presence guard, then the `pcall(...)` dispatch. NOT a bare
            -- `fire_item_destroyed(` call -- both sites go through pcall, so a
            -- scan for the name-plus-paren shape finds neither.
            assert.are.same({
                -- the defeat sweep: the item dies with the unit carrying it
                ["lua/combat.lua"] = 2,
                -- Gift of Flesh: the item is eaten off a living ally
                ["lua/effects/spells.lua"] = 2,
            }, outside, "the set of non-registry destroy emitters moved")
        end)

        it("dispatches both of those through pcall, with the reason S53 assigned each", function()
            for _, rel in ipairs({ "lua/combat.lua", "lua/effects/spells.lua" }) do
                local src = code_of(rel)
                assert.are.equal(
                    1,
                    count_plain(src, "pcall(EffectRegistry.fire_item_destroyed,"),
                    rel .. " must dispatch the destroy emitter exactly once, under pcall"
                )
            end
            -- S53 / CA-30. The defeat sweep is a DEFEAT: `defeat`, never
            -- `destroy`, or the kit's mastery is paid twice (once by the defeat,
            -- once by the emitter's item-destroyed award).
            local combat_args = code_of("lua/combat.lua"):match("pcall%(EffectRegistry%.fire_item_destroyed,([^\n]*)")
            assert.is_truthy(
                combat_args and combat_args:match('"defeat"'),
                "the defeat sweep must fire reason defeat: " .. tostring(combat_args)
            )
            -- spells.lua's ONE dispatch takes the reason from its helper's
            -- parameter; the two callers name it -- Deadly Bargain's kit is
            -- banish collateral (R-S53-3: Hammerhaft paid, NO mastery), Gift of
            -- Flesh's dies with a defeated bearer (counted by the half-award).
            local spells = code_of("lua/effects/spells.lua")
            local spells_args = spells:match("pcall%(EffectRegistry%.fire_item_destroyed,([^\n]*)")
            assert.is_truthy(
                spells_args and spells_args:match("reason%)%s*$"),
                "spells.lua's dispatch forwards the helper's reason: " .. tostring(spells_args)
            )
            assert.is_truthy(
                spells:find('_fire_item_destroyed(ally_id, att.name, owner, "Deadly Bargain", "banish")', 1, true),
                "Deadly Bargain's un-received kit is banish collateral (R-S53-3)"
            )
            assert.is_truthy(
                spells:find(
                    '_fire_item_destroyed(ally_id, doomed_item.name, unit.owner, "Gift of Flesh", "defeat")',
                    1,
                    true
                ),
                "Gift of Flesh's kit dies with a defeated bearer"
            )
        end)

        it("keeps the registry's own three references and no more", function()
            local src = code_of(REGISTRY)
            -- the definition, unequip_attachment's tail, and
            -- transfer_attachments' no-slot discard arm.
            assert.are.equal(3, count_plain(src, "fire_item_destroyed"), "the registry's own emitter fan-in moved")
        end)
    end)

    -- =========================================================
    -- Hammerhaft's draw stays the ONE draw in legacies.lua. Duplicated from
    -- spec/s37_deck_mirror_spec.lua:4769 on purpose: the S43 prompt is what
    -- would most plausibly add a second one, and this is the file a reviewer
    -- reads when that happens.
    -- =========================================================
    describe("lua/effects/legacies.lua draws exactly once, through the mirror", function()
        it("has one Phases.draw_card( and no Phases._draw_card(", function()
            local src = table.concat(strip_comment_lines(split_lines(must_read("lua/effects/legacies.lua"))), "\n")
            local draws, idx = 0, 1
            while true do
                local s, e = src:find("Phases.draw_card(", idx, true)
                if not s then
                    break
                end
                draws, idx = draws + 1, e + 1
            end
            assert.are.equal(1, draws, "legacies.lua must contain exactly one Phases.draw_card( call")
            assert.is_nil(
                src:find("Phases._draw_card(", 1, true),
                "legacies.lua must never call the UNMIRRORED draw -- the physical card would stay in the deck box"
            )
        end)
    end)
end)
