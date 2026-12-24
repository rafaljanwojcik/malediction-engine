-- S68 / D-21 / CA-G4 -> contract G36: MID-GAME RELOAD RECOVERY (lua/flow.lua).
--
-- WHAT WAS WRONG. `State.pending_decision` holds closures (callback,
-- on_refused, revalidate) and is never serialized, so a save written while a
-- prompt was open came back with NOTHING in the slot: the HUD painted, nothing
-- clickable, the game frozen. Worse, a save written mid-defeat brought back a
-- unit at <= 0 HP carrying `_defeating = true`, which every later
-- `Combat.process_defeat` swallows -- a freeze no re-raise could fix.
--
-- THE DESIGN (docs/architecture/reload_recovery_design.md, rulings in its
-- section 12 and the S68 brief). `Flow.capture` writes a plain-data RECORD of
-- the slot beside the save; on load the record only REFINES a step that is
-- DERIVED FROM STATE (`Flow.reenter_from_state`), so a save with no record (an
-- old save, or one written in a Wait gap) also recovers. Every type is in one
-- of four classes (`Flow.CLASS`): A re-raise the same step, A* re-raise the
-- parent step (nothing was spent), B decline-and-settle (the continuation was a
-- closure; ruling 2), C setup (Flow is inert).
--
-- WHAT THIS PINS.
--   A. The census fence, both directions (a source scan, s37 style).
--   B. Flow.sanitize -- the copy rule.
--   C. The HARD context spy fence: every decision this file raises, through the
--      real raisers, sanitizes to strict-JSON-safe plain data. Plus the
--      ADVISORY static `context = {` scan (Q7: prints, never fails).
--   D. Flow.capture / Flow.load_record.
--   E. Flow.settle_logical -- the synchronous State-only half.
--   F. Flow.reenter_from_state -- one example per branch of design section 3.3.
--   G. Flow.rehydrate_after_load -- the B / A* settles, the zero-health sweep,
--      Last Wail, the beacon, record consumption, idempotence.
--
--   S3. The `onSave -> onLoad` round trips through main.lua's wiring.
--
-- A-G call Flow directly, simulating the reload with `reload()` below: the
-- record is taken with `Flow.capture()`, State goes through `State.serialize()`
-- -> `State.init()` -> `State.deserialize()`, the module-level state a fresh VM
-- would not have is cleared, and then `load_record` -> `settle_logical` ->
-- `rehydrate_after_load` run in main.lua's order. `reload()` does NOT reset the
-- Events bus, so it cannot see a listener that dies with the VM: a finding
-- about lost listeners needs S3's `round_trip()` (which restores the pristine
-- bus, as a fresh VM has it).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("test_harness")
require("flow")
require("main")

-- =========================================================================
-- C (installed first). THE HARD CONTEXT SPY FENCE.
--
-- Wraps the two raisers for the WHOLE FILE, at file scope, so the wrapper is
-- part of the surface `_tts_mock.snapshot()` captures in every before_each and
-- `restore()` puts back. Every decision any test below raises -- through the
-- real engine raisers -- is sanitized and checked against a STRICT JSON model
-- (the mock's JSON.encode accepts anything, contract G9). A violation is
-- recorded, and the outermost after_each fails the test that produced it.
--
-- Limit (design section 7): a spy sees only the raises this file drives. The
-- advisory static scan in section C covers the rest, loudly but softly.
-- =========================================================================

local FENCE = { violations = {}, seen = {} }

---First strict-JSON violation inside `v`, or nil. Stricter than TTS's JSON:
---no function / userdata / thread anywhere, no TTS-object-shaped table (a
---`getGUID` function), only string or positive-integer keys, no mixed or
---sparse arrays, no non-finite numbers.
---@param v any
---@param path string
---@param depth integer
---@return string|nil
local function json_violation(v, path, depth)
    local t = type(v)
    if t == "function" or t == "userdata" or t == "thread" then
        return path .. " is a " .. t
    end
    if t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            return path .. " is a non-finite number"
        end
        return nil
    end
    if t ~= "table" then
        return nil
    end
    if type(rawget(v, "getGUID")) == "function" then
        return path .. " is a TTS-object-shaped table (getGUID)"
    end
    if depth > 12 then
        return path .. " nests deeper than 12 (a cycle?)"
    end
    local n_num, n_str, max_i = 0, 0, 0
    for k, val in pairs(v) do
        if type(k) == "number" then
            if k ~= math.floor(k) or k < 1 then
                return path .. " has a non-positive-integer key " .. tostring(k)
            end
            n_num = n_num + 1
            if k > max_i then
                max_i = k
            end
        elseif type(k) == "string" then
            n_str = n_str + 1
        else
            return path .. " has a " .. type(k) .. " key"
        end
        local bad = json_violation(val, path .. "." .. tostring(k), depth + 1)
        if bad then
            return bad
        end
    end
    if n_num > 0 and n_str > 0 then
        return path .. " mixes array and object keys"
    end
    if n_num > 0 and max_i ~= n_num then
        return path .. " is a sparse array"
    end
    return nil
end

---@param entry any
local function fence_check(entry)
    if type(entry) ~= "table" then
        return
    end
    local ty = tostring(entry.type)
    FENCE.seen[ty] = true
    for _, field in ipairs({ "context", "resume" }) do
        local ok, copy = pcall(Flow.sanitize, entry[field])
        if not ok then
            table.insert(FENCE.violations, ty .. ": Flow.sanitize threw on " .. field .. ": " .. tostring(copy))
        else
            local bad = json_violation(copy, ty .. "." .. field, 1)
            if bad then
                table.insert(FENCE.violations, bad)
            end
        end
    end
end

do
    local real_set = State.set_pending_decision
    local real_enqueue = State.enqueue_decision
    State.set_pending_decision = function(entry, ...)
        fence_check(entry)
        return real_set(entry, ...)
    end
    State.enqueue_decision = function(entry, ...)
        fence_check(entry)
        return real_enqueue(entry, ...)
    end
end

-- =========================================================================
-- Fixtures
-- =========================================================================

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    Legacies._last_wail_active = false
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Flow._record = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local STATS = { acc = 3, pow = "4/2", rng = 0, spd = 5, def = 10, hp = 10 }

---A unit with real-shaped stats; skills registered.
local function unit(id, owner, opts)
    opts = opts or {}
    local stats = {}
    for k, v in pairs(STATS) do
        stats[k] = v
    end
    for k, v in pairs(opts.stats or {}) do
        stats[k] = v
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        position = opts.position or { 0, 1, 0 },
        skills = opts.skills or {},
        attachments = opts.attachments or {},
        stats = stats,
        max_health = opts.max_health or 10,
        health = opts.health,
        card_name = opts.card_name,
        guid = opts.guid,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activation(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Actions.begin_activation(uid)
end

---Simulate a reload into a fresh VM, in the order main.lua's onLoad runs it.
---@param rec_override table|nil when given, used instead of Flow.capture()
---@param after_deserialize function|nil run in the load frame, after
---State.deserialize and before the record is loaded -- to plant state a fresh
---VM's State.init() would otherwise have wiped (G1's undo snapshot)
---@return table rec the record that was loaded
local function reload(rec_override, after_deserialize)
    local rec = rec_override or Flow.capture()
    local saved = State.serialize()
    -- What a fresh VM does not have: every module-level slot the record
    -- carries (design section 4), and the in-flight prompt machinery.
    Actions._saved_activation = nil
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Legacies._last_wail_active = false
    SpellsSwift.clear_open_reaction()
    Combat._roll_waiters = {}
    Flow._record = nil
    State.init()
    State.deserialize(saved)
    if after_deserialize then
        after_deserialize()
    end
    Flow.load_record(rec)
    Flow.settle_logical()
    Flow.rehydrate_after_load()
    return rec
end

---Every raise (set + enqueue) during `fn`, by type, in order.
local function raises_during(fn)
    local seen = {}
    local real_set = State.set_pending_decision
    local real_enqueue = State.enqueue_decision
    State.set_pending_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_set(entry, ...)
    end
    State.enqueue_decision = function(entry, ...)
        table.insert(seen, type(entry) == "table" and entry.type or "?")
        return real_enqueue(entry, ...)
    end
    local ok, err = pcall(fn)
    State.set_pending_decision = real_set
    State.enqueue_decision = real_enqueue
    assert(ok, err)
    return seen
end

---printToAll spy returning the list of printed strings.
local function chat_spy()
    local lines = {}
    _G.printToAll = function(msg, color)
        table.insert(lines, { msg = tostring(msg), color = color })
    end
    return lines
end

local function chat_has(lines, needle)
    for _, l in ipairs(lines) do
        if l.msg:find(needle, 1, true) then
            return l
        end
    end
    return nil
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

-- =========================================================================
-- Source access for the census fence (same idiom as s37_render_coverage_spec).
-- =========================================================================

local function read_file(path)
    local fh = io.open(path, "r")
    if not fh then
        return nil
    end
    local src = fh:read("*a")
    fh:close()
    return src
end

local function must_read(path)
    local src = read_file(path)
    assert.is_not_nil(src, "could not read " .. path .. " -- the scan cannot run, so it must not pass")
    return src
end

local function split_lines(src)
    local lines = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end
    return lines
end

---Every module the build concatenates, from lua/_build_order.txt.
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

---Every decision type the engine raises: literal `type = "x"` inside a
---set_pending_decision / enqueue_decision call, the ROLL_DECISION_TYPE
---constant's value (bidding.lua), and every literal passed as the 2nd argument
---of Phases._prompt_spell_slot_choice. An indirect `type = <expr>` that is
---neither of the two known indirections FAILS the scan.
---@return table<string, string> type -> first sighting
local function scan_raised_types()
    local RAISE_CALLS = { "State.set_pending_decision(", "State.enqueue_decision(" }
    local WINDOW = 6
    local out = {}
    local indirect = {}
    local files = engine_files()
    for _, path in ipairs(files) do
        local lines = split_lines(must_read(path))
        for i, line in ipairs(lines) do
            local is_raise = false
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
                            out[lit] = out[lit] or (path .. ":" .. j)
                        else
                            indirect[rhs] = path .. ":" .. j
                        end
                        break
                    end
                end
            end
            -- The 2nd argument of the shared slot raiser.
            if not line:match("^%s*%-%-") then
                local slot = line:match('_prompt_spell_slot_choice%([^,]+,%s*"([%w_]+)"')
                if slot then
                    out[slot] = out[slot] or (path .. ":" .. i .. " via _prompt_spell_slot_choice")
                end
            end
        end
    end
    local roll = must_read("lua/bidding.lua"):match('local%s+ROLL_DECISION_TYPE%s*=%s*"([%w_]+)"')
    assert.is_not_nil(roll, "ROLL_DECISION_TYPE is no longer a literal in lua/bidding.lua -- the scan went stale")
    out[roll] = out[roll] or "lua/bidding.lua ROLL_DECISION_TYPE"
    for expr, where in pairs(indirect) do
        assert.is_true(
            expr == "ROLL_DECISION_TYPE" or expr == "decision_type",
            "unresolvable decision raise `type = "
                .. expr
                .. "` at "
                .. where
                .. " -- teach this scan to resolve it (derive the literals from source); never delete the check"
        )
    end
    return out
end

local function sorted_keys(t)
    local out = {}
    for k in pairs(t) do
        out[#out + 1] = k
    end
    table.sort(out)
    return out
end

-- =========================================================================

describe("S68 G36 -- mid-game reload recovery", function()
    local saved_print

    -- FLOW_FENCE_REPORT=1 busted spec/s68_reload_recovery_spec.lua prints how
    -- many decision families the spy fence saw across the whole file.
    teardown(function()
        if os.getenv("FLOW_FENCE_REPORT") then
            local names = sorted_keys(FENCE.seen)
            io.stderr:write(string.format("[s68 spy fence] %d families: %s\n", #names, table.concat(names, " ")))
        end
    end)

    before_each(function()
        _tts_mock.snapshot()
        reset_all()
        saved_print = _G.printToAll
        FENCE.violations = {}
    end)

    after_each(function()
        local violations = FENCE.violations
        FENCE.violations = {}
        _G.printToAll = saved_print
        Combat._die_override = nil
        Combat._die_override_persist = false
        State._decision_auto_resolver = nil
        State._on_pending_decision = nil
        Flow._record = nil
        Actions._saved_activation = nil
        Bridge._pending_spell_drop = nil
        Legacies._last_wail_active = false
        _tts_mock.restore()
        assert.are.same({}, violations, "the context spy fence: a raised context does not sanitize to plain data")
    end)

    -- =====================================================================
    describe("A. the census fence", function()
        it("A1. finds enough raise sites for the scan to mean anything, and CLASS has 100 valid rows", function()
            local raised = scan_raised_types()
            assert.is_true(#sorted_keys(raised) >= 70, "only " .. #sorted_keys(raised) .. " types -- broken scan")
            -- S72: 76 -> 78 (essence_burst, soul_sacrifice -- both B).
            -- S73: 78 -> 79 (mystic_reverberation -- B).
            -- S74: 79 -> 80 (necrophage -- B).
            -- S76: 80 -> 81 (penance -- B).
            -- S77: 81 -> 86 (sentinel, unleash, command_beast, catalyst,
            -- convoke_fallen -- all B).
            -- S78 P2: 86 -> 92 (salvage_pick, demand_confession_reveal,
            -- demand_confession_answer, demand_confession_discard,
            -- triumvirate_refresh, choice_of_malady -- all B).
            -- S79: 92 -> 93 (proactive_swift_window -- A; register R-28).
            -- S79 F1: 93 -> 94 (enforce_balance_discard -- B).
            -- S135: 94 -> 95 (arks_vision -- B).
            -- S151: 95 -> 96 (action_granted_charge_pick -- A*, as Q9).
            -- S200: 96 -> 97 (ability_choice -- B, as command_beast).
            -- S204: 97 -> 98 (optional_discard -- B, as catalyst).
            -- S290: 98 -> 99 (defeat_effect_order -- B, as concurrent_trigger_side).
            -- 2026-12-23: 99 -> 100 (agent_plan -- C, the agent's planning step).
            assert.are.equal(100, #sorted_keys(Flow.CLASS))
            for t, cls in pairs(Flow.CLASS) do
                assert.is_true(
                    cls == "A" or cls == "A*" or cls == "B" or cls == "C",
                    t .. " has class " .. tostring(cls)
                )
            end
        end)

        it("A2. every type the engine raises has a Flow.CLASS row", function()
            local missing = {}
            for t, where in pairs(scan_raised_types()) do
                if Flow.CLASS[t] == nil then
                    table.insert(missing, t .. " (" .. where .. ")")
                end
            end
            table.sort(missing)
            assert.are.same({}, missing, "raised but unclassified: a reload with it pending settles as B by default")
        end)

        it("A3. every Flow.CLASS row is a type the engine still raises", function()
            local raised = scan_raised_types()
            local stale = {}
            for t in pairs(Flow.CLASS) do
                if raised[t] == nil then
                    table.insert(stale, t)
                end
            end
            table.sort(stale)
            assert.are.same({}, stale, "classified but never raised: a stale census row")
        end)

        it("A4. the three indirect raises are in the scan (the five grep-invisible types)", function()
            local raised = scan_raised_types()
            for _, t in ipairs({
                "setup_bid_tiebreak_roll",
                "action_select_spell_slot_mode",
                "action_select_spell_slot_item",
                "action_select_spell_slot_card_name",
                "action_select_spell_slot_number",
            }) do
                assert.is_not_nil(raised[t], t)
            end
        end)
    end)

    -- =====================================================================
    describe("B. Flow.sanitize -- the copy rule", function()
        it("B1. drops functions and names them in stripped", function()
            local copy, stripped = Flow.sanitize({ reason = "attack", on_refused = function() end })
            assert.are.same({ reason = "attack" }, copy)
            assert.are.same({ "on_refused" }, stripped)
        end)

        it("B2. a getGUID object becomes <key>_guid; a throwing getGUID is dropped and named", function()
            local obj = {
                getGUID = function()
                    return "abc123"
                end,
            }
            local bad = {
                getGUID = function()
                    error("stale userdata")
                end,
            }
            local copy, stripped = Flow.sanitize({ card_obj = obj, dead = bad, item_name = "Goredrinker Axe" })
            assert.are.same({ card_obj_guid = "abc123", item_name = "Goredrinker Axe" }, copy)
            assert.are.same({ "dead" }, stripped)
        end)

        it("B3. an alias into State is copied by value", function()
            State.players.player2.hand = { "Card A", "Card B" }
            local copy = Flow.sanitize({ hand = State.players.player2.hand })
            assert.are.same({ "Card A", "Card B" }, copy.hand)
            assert.are_not.equal(State.players.player2.hand, copy.hand)
        end)

        it("B4. depth > 4, cycles, sparse and mixed arrays are dropped and named", function()
            local cyc = { name = "loop" }
            cyc.self = cyc
            local copy, stripped = Flow.sanitize({
                d2 = { d3 = { d4 = { d5 = { x = 1 } } } },
                cyc = cyc,
                sparse = { [1] = "a", [3] = "c" },
                mixed = { "a", key = "b" },
                ok = { 1, 2, 3 },
            })
            assert.are.same({ d2 = { d3 = { d4 = {} } }, cyc = { name = "loop" }, ok = { 1, 2, 3 } }, copy)
            table.sort(stripped)
            assert.are.same({ "cyc.self", "d2.d3.d4.d5", "mixed", "sparse" }, stripped)
        end)

        it("B6. a list keeps its false elements and turns an object element into its GUID", function()
            local obj = {
                getGUID = function()
                    return "g1"
                end,
            }
            local copy, stripped = Flow.sanitize({ flags = { false, true, false }, objs = { obj } })
            assert.are.same({ flags = { false, true, false }, objs = { "g1" } }, copy)
            assert.are.same({}, stripped)
        end)

        it("B5. a non-table context sanitizes to nil", function()
            local copy, stripped = Flow.sanitize(nil)
            assert.is_nil(copy)
            assert.are.same({}, stripped)
        end)
    end)

    -- =====================================================================
    describe("C. the context fence -- the four named offenders, raised for real", function()
        it("C1. die_roll from perform_attack: on_refused is stripped", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            local d = State.pending_decision
            assert.are.equal("die_roll", d and d.type)
            assert.is_function(d.context.on_refused, "the offender is real")
            local copy, stripped = Flow.sanitize(d.context)
            assert.is_nil(copy.on_refused)
            assert.are.same({ "on_refused" }, stripped)
            assert.is_nil(json_violation(copy, "ctx", 1))
        end)

        it("C2. deploy_equip_target: the card_obj becomes card_obj_guid", function()
            State.current_phase = "deploy"
            State.players.player1.echo = 10
            State.players.player1.hand = { "Goredrinker Axe" }
            unit("own", "player1", { card_name = "Tragedy of Greed" })
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            local card_obj = {
                getGUID = function()
                    return "axeguid"
                end,
            }
            Phases._deploy_equip_drop("player1", "Goredrinker Axe", card_obj)
            local d = State.pending_decision
            assert.are.equal("deploy_equip_target", d and d.type)
            assert.are.equal(card_obj, d.context.card_obj, "the offender is real")
            local copy = Flow.sanitize(d.context)
            assert.are.equal("axeguid", copy.card_obj_guid)
            assert.is_nil(copy.card_obj)
        end)

        it("C3. swift_reaction: the emitter's live trigger_context sanitizes", function()
            unit("e1", "player2")
            activation("e1")
            local ally = unit("ally", "player1", { max_health = 10 })
            table.insert(State.players.player1.hand, "Ward of Valcaris")
            State.players.player1.echo = 10
            Combat.apply_damage(ally, 4, { source = "attack" }, function() end)
            local d = State.pending_decision
            assert.are.equal("swift_reaction", d and d.type)
            assert.is_table(d.context.trigger_context, "the offender is real")
            local copy = Flow.sanitize(d.context)
            assert.is_table(copy.trigger_context)
            assert.is_nil(json_violation(copy, "ctx", 1))
        end)

        it("C4. mulligan: the hand alias is copied by value", function()
            State.current_phase = "setup"
            State.players.player1.hand = { "Card A", "Card B", "Card C", "Card D", "Card E", "Card F", "Card G" }
            Bidding.start_mulligan("player1", function() end)
            local d = State.pending_decision
            assert.are.equal("mulligan", d and d.type)
            local copy = Flow.sanitize(d.context)
            assert.is_nil(json_violation(copy, "ctx", 1))
        end)

        it("C5. jinx_discard: the hand alias is copied by value", function()
            State.players.player2.hand = { "Card A", "Card B" }
            local doomed = unit("jinx_unit", "player1", {
                card_name = "Tragedy of Greed",
                skills = { { name = "Jinx", level = 1 } },
                health = 1,
            })
            Combat.apply_damage(doomed, 10)
            Combat.process_defeat(doomed, nil, function() end)
            local d = State.pending_decision
            assert.are.equal("jinx_discard", d and d.type)
            local copy = Flow.sanitize(d.context)
            assert.are.same({ "Card A", "Card B" }, copy.hand)
            assert.is_nil(json_violation(copy, "ctx", 1))
        end)

        it("C6. ADVISORY (Q7): the static `context = {` scan runs and never fails", function()
            -- Q7: a hard static fence over ~83 raise sites would be mostly
            -- false positives, so this prints a count and never asserts on it.
            -- The HARD half is the spy above. The floor below only proves the
            -- scan read something (a scan that reads nothing is decoration).
            local suspicious, blocks = 0, 0
            for _, path in ipairs(engine_files()) do
                local lines = split_lines(must_read(path))
                for i, line in ipairs(lines) do
                    if line:match("^%s*context%s*=%s*{") then
                        blocks = blocks + 1
                        for j = i, math.min(i + 12, #lines) do
                            local l = lines[j]
                            if
                                l:find("_obj", 1, true)
                                or l:find("function(", 1, true)
                                or l:find("callback", 1, true)
                            then
                                suspicious = suspicious + 1
                                break
                            end
                            if l:match("^%s*},?%s*$") then
                                break
                            end
                        end
                    end
                end
            end
            assert.is_true(blocks > 20, "the advisory scan found only " .. blocks .. " context blocks")
            if os.getenv("FLOW_FENCE_REPORT") then
                io.stderr:write(
                    string.format(
                        "[s68 advisory scan] %d context blocks, %d name _obj/function/callback\n",
                        blocks,
                        suspicious
                    )
                )
            end
        end)
    end)

    -- =====================================================================
    describe("D. Flow.capture / Flow.load_record", function()
        it("D1. captures the live slot as plain data: type, seat, unit, class, sanitized context", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            local rec = Flow.capture()
            assert.are.equal(1, rec.v)
            assert.are.equal("die_roll", rec.pending.type)
            assert.are.equal("player1", rec.pending.player_key)
            assert.are.equal("B", rec.pending.class)
            assert.is_true(rec.pending.context.perform_attack)
            assert.are.same({ "on_refused" }, rec.pending.stripped)
            assert.is_nil(json_violation(rec, "rec", 1))
        end)

        it("D2. an unknown type is recorded as class B", function()
            State.pending_decision = { type = "no_such_prompt", player_key = "player2", context = { unit_id = "x" } }
            local rec = Flow.capture()
            assert.are.equal("B", rec.pending.class)
            assert.are.equal("x", rec.pending.unit_id)
        end)

        it("D3. records the module slots a fresh VM loses", function()
            unit("P", "player2")
            unit("S", "player1", { card_name = "Tragedy of Greed" })
            activation("P")
            Actions.begin_sub_activation("S", 2, { controlled_by = "player1" })
            Bridge._pending_spell_drop = { guid = "spellguid", player_key = "player1", card_name = "Ward of Valcaris" }
            Phases._move_continuation = function() end
            local rec = Flow.capture()
            assert.are.equal("P", rec.module.saved_activation.unit_id)
            assert.are.equal("player2", rec.module.saved_activation_owner)
            assert.are.same(
                { guid = "spellguid", player_key = "player1", card_name = "Ward of Valcaris" },
                rec.module.pending_spell_drop
            )
            assert.is_true(rec.module.move_continuation)
            assert.is_nil(json_violation(rec, "rec", 1))
        end)

        it("D4. records the open reaction window minus its context", function()
            unit("e1", "player2")
            activation("e1")
            local ally = unit("ally", "player1", { max_health = 10 })
            table.insert(State.players.player1.hand, "Ward of Valcaris")
            State.players.player1.echo = 10
            Combat.apply_damage(ally, 4, { source = "attack" }, function() end)
            local rec = Flow.capture()
            assert.are.equal("swift_reaction", rec.pending.type)
            assert.are.same({ window = "damage_about_to_be_dealt", responder = "player1" }, rec.module.open_reaction)
        end)

        it("D5. while a loaded record is not yet rehydrated, capture returns it UNCHANGED", function()
            local loaded = { v = 1, pending = { type = "die_roll", player_key = "player1", class = "B" } }
            Flow.load_record(loaded)
            State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
            assert.are.equal(loaded, Flow.capture())
            Flow.rehydrate_after_load()
            assert.are.equal("action_choose_action", Flow.capture().pending.type, "consumed: capture is live again")
        end)

        it("D6. falls back to the minimal record when JSON.encode rejects the full one", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            _G.JSON.encode = function(v)
                if type(v) == "table" and v.module ~= nil then
                    error("Cannot serialize a sparse table")
                end
                return "{}"
            end
            local rec = Flow.capture()
            assert.are.same({ v = 1, pending = { type = "die_roll", player_key = "player1", class = "B" } }, rec)
        end)

        -- R8: an encoder can reject by returning a non-string instead of
        -- throwing (onSave already checks for exactly that).
        it("D6b. falls back to the minimal record when JSON.encode returns nil for the full one", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            _G.JSON.encode = function(v)
                if type(v) == "table" and v.module ~= nil then
                    return nil
                end
                return "{}"
            end
            local rec = Flow.capture()
            assert.are.same({ v = 1, pending = { type = "die_roll", player_key = "player1", class = "B" } }, rec)
        end)

        it("D7. load_record stores a table, or nil for anything else", function()
            local r = { v = 1 }
            Flow.load_record(r)
            assert.are.equal(r, Flow._record)
            Flow.load_record("garbage")
            assert.is_nil(Flow._record)
        end)
    end)

    -- =====================================================================
    describe("E. Flow.settle_logical -- the synchronous State half", function()
        -- R1: `_defeating` is serialized State and it is the sweep's
        -- classifier (a first pass that had started -> reload_settle). Cleared
        -- in the load frame, an autosave inside the 5-frame window would write
        -- a mid-defeat unit at HP > 0 with no flag, and the next reload would
        -- never defeat it (R1-e below).
        it("E1. settle_logical leaves _defeating for the sweep, at <= 0 HP and at HP > 0", function()
            unit("dead", "player1", { health = 1 })
            unit("sacrificed", "player1", { position = { 3, 1, 0 } })
            unit("live", "player2")
            State.units.dead.health = 0
            State.units.dead._defeating = true
            State.units.sacrificed._defeating = true
            Flow.settle_logical()
            assert.is_true(State.units.dead._defeating)
            assert.is_true(State.units.sacrificed._defeating)
            assert.are.equal(10, State.units.live.health)
        end)

        it("E2. ends a Last Wail sub-activation: parent alive -> restored, spirit to 0 HP", function()
            unit("P", "player2")
            unit("S", "player1", { health = 1 })
            activation("P")
            State.current_activation.ap = 1
            Actions.begin_sub_activation("S", 2, { controlled_by = "player1" })
            local rec = Flow.capture()
            Actions._saved_activation = nil
            Flow.load_record(rec)
            Flow.settle_logical()
            assert.are.equal("P", State.current_activation.unit_id)
            assert.is_falsy(State.current_activation.is_sub_activation)
            assert.are.equal(1, State.current_activation.ap)
            assert.are.equal(0, State.units.S.health)
        end)

        it("E3. parent dead -> no activation, last_player = the parent's seat", function()
            unit("P", "player2")
            unit("S", "player1", { health = 1 })
            activation("P")
            State.activation_order.last_player = "player1"
            Actions.begin_sub_activation("S", 2, { controlled_by = "player1" })
            local rec = Flow.capture()
            State.units.P = nil
            Flow.load_record(rec)
            Flow.settle_logical()
            assert.is_nil(State.current_activation)
            assert.are.equal("player2", State.activation_order.last_player)
            assert.are.equal(0, State.units.S.health)
        end)

        it("E4. no record (an old save) -> the sub-activation ends with no activation", function()
            unit("S", "player1", { health = 1 })
            State.current_activation = { unit_id = "S", ap = 2, is_sub_activation = true, granted_actions = {} }
            Flow.settle_logical()
            assert.is_nil(State.current_activation)
            assert.are.equal(0, State.units.S.health)
        end)

        -- R12: and under an A record too. No re-entry resumes a charge, and an
        -- A record with is_charging set is unreachable today (the charge
        -- callback clears it; a retaliation cleave on the charger ends the
        -- activation), so the clear is unconditional.
        it("E5. is_charging clears under a B, A* or A record, and with no record", function()
            unit("C", "player1")
            activation("C")
            for _, rec in ipairs({
                { v = 1, pending = { type = "overwatch", class = "B" } },
                { v = 1, pending = { type = "action_charge_pick_target", class = "A*" } },
                { v = 1, pending = { type = "action_choose_action", class = "A" } },
                false,
            }) do
                State.current_activation.is_charging = true
                Flow.load_record(rec or nil)
                Flow.settle_logical()
                assert.is_false(State.current_activation.is_charging)
            end
        end)

        -- R4: each door STAMPS its entry (`door`, Arcane Mirroring's `mirror`,
        -- Relentless Surge's `max_inches`); nothing is inferred from
        -- `_dreadful_command_used`, which also lists an ally that a LATER
        -- drain-driven grant (Battle Cry) targets in the same activation.
        it("E6. the door grants a lost prompt leaves open are skipped; a drained grant is not", function()
            unit("C", "player1")
            unit("ally", "player1")
            activation("C")
            local act = State.current_activation
            act._dreadful_command_used = { ally = true }
            local mirror = { unit_id = "ally", action = "move", mirror = "arcane_mirroring" }
            local surge = { unit_id = "C", action = "move", max_inches = 3, door = "relentless_surge" }
            local dread = { unit_id = "ally", action = "attack_or_move", door = "dreadful_command" }
            local battle_cry = { unit_id = "ally", action = "attack_or_move" }
            act.granted_actions = { mirror, surge, dread, battle_cry }
            Flow.load_record({ v = 1, pending = { type = "action_granted_move", class = "A" } })
            Flow.settle_logical()
            assert.is_true(mirror.skipped)
            assert.is_true(surge.skipped)
            assert.is_true(dread.skipped)
            assert.is_nil(battle_cry.skipped, "a drain-driven grant to a Dreadful-used ally is State: A")
        end)

        it("E6b. the door stamps are written by the doors themselves (legacies.lua)", function()
            local src = must_read("lua/effects/legacies.lua")
            assert.is_not_nil(
                src:find('{ unit_id = ally_id, action = "attack_or_move", door = "dreadful_command" }', 1, true),
                "Dreadful Command stamps its grant"
            )
            assert.is_not_nil(
                src:find('{ unit_id = uid, action = "move", max_inches = 3, door = "relentless_surge" }', 1, true),
                "Relentless Surge stamps its grant"
            )
        end)

        -- R16: after the game is decided nothing settles, the logical half
        -- included (G15's title was only true of the presentational half).
        it("E8 (G15b). game over with a live Last Wail sub-activation: settle_logical changes nothing", function()
            unit("P", "player2")
            unit("S", "player1", { health = 1 })
            activation("P")
            Actions.begin_sub_activation("S", 2, { controlled_by = "player1" })
            local rec = Flow.capture()
            for _, decide in ipairs({
                function()
                    State.current_phase = "game_over"
                end,
                function()
                    State.game_result = { winner = "player1", reason = "test" }
                end,
            }) do
                decide()
                State.current_activation.is_charging = true
                Flow.load_record(rec)
                Flow.settle_logical()
                assert.is_true(State.current_activation.is_sub_activation, "the sub-activation is left alone")
                assert.are.equal(1, State.units.S.health, "the spirit is not sent to 0 HP")
                assert.is_true(State.current_activation.is_charging)
                State.current_phase = "action"
                State.game_result = nil
            end
        end)

        it("E7. idempotent: a second settle changes nothing", function()
            unit("P", "player2")
            unit("S", "player1", { health = 1 })
            activation("P")
            Actions.begin_sub_activation("S", 2, { controlled_by = "player1" })
            local rec = Flow.capture()
            Actions._saved_activation = nil
            Flow.load_record(rec)
            Flow.settle_logical()
            local after_one = State.serialize()
            Flow.settle_logical()
            assert.are.same(after_one, State.serialize())
        end)

        -- S68 verifier gap A6j. E3 removes the parent AFTER the capture, so the
        -- record's owner comes from the live parent unit; this one removes it
        -- BEFORE, so capture has no unit to read and falls back to the seat
        -- that was active (flow.lua _build_record, `or _str(State.active_player)`).
        it("E9. parent already dead at SAVE time -> the active seat is the witness for last_player", function()
            unit("P", "player2")
            unit("S", "player1", { health = 1 })
            activation("P")
            State.activation_order.last_player = "player1"
            Actions.begin_sub_activation("S", 2, { controlled_by = "player1" })
            State.units.P = nil
            assert.are.equal("player2", State.active_player, "fixture: the parent's seat is still the active one")
            local rec = Flow.capture()
            assert.are.equal("player2", rec.module.saved_activation_owner, "the active seat, not nil")
            Actions._saved_activation = nil
            Flow.load_record(rec)
            Flow.settle_logical()
            assert.is_nil(State.current_activation)
            assert.are.equal("player2", State.activation_order.last_player)
            assert.are.equal(0, State.units.S.health)
        end)
    end)

    -- =====================================================================
    describe("F. Flow.reenter_from_state -- one example per branch", function()
        it("F1. refresh -> the initiative bid (challenger)", function()
            State.current_phase = "refresh"
            Flow.reenter_from_state(nil)
            assert.are.equal("initiative_bid_challenger", pending_type())
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("F2. deploy with no deploy_state -> the deploy-order question", function()
            State.current_phase = "deploy"
            State.deploy_state = nil
            Flow.reenter_from_state(nil)
            assert.are.equal("deploy_order", pending_type())
        end)

        it("F3. deploy staging -> deploy_select for the active deployer", function()
            State.current_phase = "deploy"
            State.deploy_state = {
                active_deployer = "player2",
                sub_phase = "staging",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            Flow.reenter_from_state(nil)
            assert.are.equal("deploy_select", pending_type())
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("F4. deploy placing -> deploy_place, and the staged cards are intact", function()
            State.current_phase = "deploy"
            local staged = { { card_name = "Tragedy of Greed" }, { card_name = "Tragedy of Greed" } }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "placing",
                staged = { player1 = staged, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            Flow.reenter_from_state(nil)
            assert.are.equal("deploy_place", pending_type())
            assert.are.equal(2, #State.deploy_state.staged.player1, "start_deploy_phase would have wiped this")
        end)

        it("F5. deploy item_equip -> deploy_equip_select", function()
            State.current_phase = "deploy"
            State.players.player1.hand = { "Goredrinker Axe" }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
            }
            Flow.reenter_from_state(nil)
            assert.are.equal("deploy_equip_select", pending_type())
        end)

        it("F6. action with a live activation -> the action menu", function()
            unit("T", "player1")
            activation("T")
            Flow.reenter_from_state({ v = 1, pending = { type = "action_choose_action", class = "A" } })
            assert.are.equal("action_choose_action", pending_type())
        end)

        it("F7. an A-site cleave_attack with the free attack live -> the cleave prompt", function()
            unit("T", "player1")
            unit("E", "player2", { position = { 1, 1, 0 } })
            activation("T")
            State.current_activation.free_melee_attack = true
            Flow.reenter_from_state({ v = 1, pending = { type = "cleave_attack", class = "A", unit_id = "T" } })
            assert.are.equal("cleave_attack", pending_type())
        end)

        it("F7b. the cleave's tail hands the seat off when the activation ended meanwhile (S2A)", function()
            unit("T", "player1")
            unit("E", "player2", { position = { 1, 1, 0 } })
            activation("T")
            State.current_activation.free_melee_attack = true
            Flow.reenter_from_state({ v = 1, pending = { type = "cleave_attack", class = "A", unit_id = "T" } })
            assert.are.equal("cleave_attack", pending_type())
            -- Whatever ended the activation (a defeat's teardown) ran before
            -- the tail: the tail must hand off, not raise a menu for nobody.
            State.current_activation = nil
            State.resolve_decision("decline")
            assert.are.equal("action_select_unit", pending_type())
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- R5: `free_melee_attack` is written only for the ACTIVE unit
        -- (templates.lua), so whenever it is live the cleave is the step State
        -- says is next -- whatever the record (a B prompt lost mid-attack, a
        -- record naming another unit, no record at all). Left to the menu, the
        -- stale flag would be granted by the NEXT attack's _drain_cleave_attacks.
        it("F7c. the free attack is live under any record (or none) -> the cleave prompt", function()
            for _, rec in ipairs({
                { v = 1, pending = { type = "swift_reaction", player_key = "player2", class = "B" } },
                { v = 1, pending = { type = "cleave_attack", class = "A", unit_id = "E" } },
                false,
            }) do
                reset_all()
                unit("T", "player1")
                unit("E", "player2", { position = { 1, 1, 0 } })
                activation("T")
                State.current_activation.free_melee_attack = true
                Flow.reenter_from_state(rec or nil)
                assert.are.equal("cleave_attack", pending_type())
                assert.are.equal("player1", State.pending_decision.player_key)
            end
        end)

        it("F7d. after the cleave, an open grant still drains before the menu", function()
            unit("T", "player1")
            unit("E", "player2", { position = { 1, 1, 0 } })
            unit("ally", "player1", { position = { 5, 1, 5 } })
            activation("T")
            State.current_activation.free_melee_attack = true
            table.insert(State.current_activation.granted_actions, { unit_id = "ally", action = "move" })
            Flow.reenter_from_state(nil)
            assert.are.equal("cleave_attack", pending_type())
            State.resolve_decision("decline")
            assert.are.equal("action_granted_move", pending_type())
            assert.are.equal("ally", State.pending_decision.context.unit_id)
        end)

        -- R6: a reload inside the bid reveal pause (settle done -- banish and
        -- initiative written -- the 1.5 s Wait.time not yet fired) must not
        -- replay the bid. Flow.load_record latches the S27 `banished` stamp
        -- before Bidding.rehydrate_after_load consumes the records.
        it("F1b. refresh with the bid already settled (banished stamp) -> the phase advance, no bid", function()
            State.current_phase = "refresh"
            State.players.player2.bid_card = { guid = "bidguid", card_name = "Flame Strike", banished = true }
            Flow.load_record({ v = 1 })
            State.players.player2.bid_card = nil -- Bidding.rehydrate_after_load consumed it
            local advanced = 0
            Phases.advance = function()
                advanced = advanced + 1
            end
            local seen = raises_during(function()
                Flow.reenter_from_state(Flow._record)
            end)
            assert.are.same({}, seen, "the bid is not replayed")
            assert.are.equal(1, advanced)
        end)

        it("F1c. refresh with a bid record that is NOT banished -> the bid is asked", function()
            State.current_phase = "refresh"
            State.players.player2.bid_card = { guid = "bidguid", card_name = "Flame Strike" }
            Flow.load_record(nil)
            State.players.player2.bid_card = nil
            Flow.reenter_from_state(nil)
            assert.are.equal("initiative_bid_challenger", pending_type())
        end)

        it("F8. an open granted action -> the granted drain", function()
            unit("T", "player1")
            unit("ally", "player1", { position = { 5, 1, 5 } })
            activation("T")
            table.insert(State.current_activation.granted_actions, { unit_id = "ally", action = "move" })
            Flow.reenter_from_state({ v = 1, pending = { type = "action_granted_move", class = "A" } })
            assert.are.equal("action_granted_move", pending_type())
            assert.are.equal("ally", State.pending_decision.context.unit_id)
        end)

        it("F9. no activation, an open end-of-activation grant -> it drains first", function()
            unit("T", "player1")
            unit("D", "player2", { position = { 5, 1, 5 } })
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            State.end_of_activation_grants = { { unit_id = "D", action = "move" } }
            Flow.reenter_from_state(nil)
            assert.are.equal("action_granted_move", pending_type())
            assert.are.equal("D", State.pending_decision.context.unit_id)
        end)

        it("F10. no activation, nobody has activated -> the first-activator question", function()
            unit("T", "player1")
            unit("U", "player2", { position = { 5, 1, 5 } })
            State.activation_order = { last_player = nil, first_activator = nil }
            Flow.reenter_from_state(nil)
            assert.are.equal("action_first_activator", pending_type())
        end)

        it("F11. no activation, mid-round -> the next seat's unit picker", function()
            unit("T", "player1", { position = { 0, 1, 0 } })
            unit("U", "player2", { position = { 5, 1, 5 } })
            State.units.T.exhausted = true
            State.activation_order =
                { last_player = "player1", first_activator = "player1", player1_done = false, player2_done = false }
            Flow.reenter_from_state(nil)
            assert.are.equal("action_select_unit", pending_type())
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it("F12. end phase with a relic_claim resume -> the claiming round, mid-round", function()
            State.current_phase = "end_phase"
            local got = nil
            Endgame._claiming_round = function(cur, other, cp, op, cb)
                got = { cur = cur, other = other, cp = cp, op = op, cb = cb }
            end
            Endgame.process_end_phase = function()
                error("must not restart the claim order")
            end
            Flow.reenter_from_state({
                v = 1,
                pending = {
                    type = "relic_claim",
                    class = "A",
                    resume = { current = "player2", other = "player1", current_passed = false, other_passed = true },
                },
            })
            assert.are.same(
                { "player2", "player1", false, true },
                { got and got.cur, got and got.other, got and got.cp, got and got.op }
            )
            assert.is_function(got.cb)
        end)

        it("F13. end phase without a resume -> the end phase from the claim order", function()
            State.current_phase = "end_phase"
            local called = 0
            Endgame.process_end_phase = function(cb)
                called = called + 1
                assert.is_function(cb)
            end
            Flow.reenter_from_state({ v = 1, pending = { type = "relic_claim", class = "A" } })
            assert.are.equal(1, called)
        end)

        it("F14. the exactly-one-prompt guard: a pending prompt or a queued one -> nothing is raised", function()
            unit("T", "player1")
            activation("T")
            State.pending_decision = { type = "die_roll", player_key = "player1", context = {} }
            assert.are.same(
                {},
                raises_during(function()
                    Flow.reenter_from_state(nil)
                end)
            )
            State.pending_decision = nil
            State._decision_queue = { { type = "jinx_discard", player_key = "player2", context = {} } }
            assert.are.same(
                {},
                raises_during(function()
                    Flow.reenter_from_state(nil)
                end)
            )
        end)

        it("F15. inert in setup, at game over, and with a game result", function()
            for _, setup in ipairs({
                function()
                    State.current_phase = "setup"
                end,
                function()
                    State.current_phase = "game_over"
                end,
                function()
                    State.current_phase = "action"
                    State.game_result = { winner = "player1", reason = "test" }
                end,
            }) do
                reset_all()
                setup()
                assert.are.same(
                    {},
                    raises_during(function()
                        Flow.reenter_from_state(nil)
                    end)
                )
            end
        end)
    end)

    -- =====================================================================
    describe("G. Flow.rehydrate_after_load -- the settles, through a simulated reload", function()
        it("G1. attack mid-roll (Q1 = REFUND): the menu returns with the pre-attack AP", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            local ap_before = State.current_activation.ap
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal("die_roll", pending_type())
            assert.are.equal(ap_before - Config.AP_COST_ATTACK, State.current_activation.ap)
            local lines = chat_spy()
            -- The refund mirrors on_refused's State.clear_undo (flow.lua
            -- _settle_attack_roll). Undo is not serialized and reload()'s
            -- State.init() clears it, so an undo set BEFORE reload() could
            -- never make this go red (S68 verifier, A7c). Plant a real move
            -- snapshot in the load frame instead, so the assertion reaches the
            -- settle's own clear. Stated: in production a fresh VM has no undo
            -- to drop, so this pins the mirror, not an observable reload loss.
            reload(nil, function()
                State.push_undo("T")
                assert.is_true(State.undo_available, "fixture: an undo is live in the load frame")
            end)
            assert.are.equal("action_choose_action", pending_type())
            assert.are.equal(ap_before, State.current_activation.ap, "the invariant: AP as before the attack")
            assert.is_false(State.undo_available)
            assert.is_nil(State.undo_snapshot, "the settle drops the snapshot itself")
            local line = chat_has(lines, "[Engine] Attack: die roll lost on reload")
            assert.is_not_nil(line)
            assert.are.equal(
                "[Engine] Attack: die roll lost on reload — Thundersteps does not attack Auric Evenhand.",
                line.msg
            )
            assert.are.same({ r = 1, g = 0.7, b = 0.4 }, line.color)
            assert.are.equal(0, #State._decision_queue)
        end)

        -- Q1 for a CHARGE (owner ruling, S68 mid-build): mirror the engine's own
        -- refusal of that die EXACTLY. on_refused refunds 1, then the charge's
        -- callback restores its pre-grant snapshot (phases.lua
        -- _action_charge_execute, the ap_before_grant restore) -> the whole
        -- charge stays spent: A - AP_COST_SHIFT. The reload settle refunds 0.
        -- R15: the die context names its attacker, and the refund lands only
        -- on that attacker's activation (hardening: perform_attack refuses a
        -- non-active attacker today). A record without attacker_id (an
        -- earlier S68 build) keeps the old behaviour.
        it("G1b. the refund goes only to the recorded attacker's activation", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            local ap_before = State.current_activation.ap
            Actions.perform_attack("T", "A", "melee", function() end)
            local rec = Flow.capture()
            assert.are.equal("T", rec.pending.context.attacker_id, "the die context names its attacker")
            local ap_after_attack = State.current_activation.ap
            rec.pending.context.attacker_id = "A"
            reload(rec)
            assert.are.equal(ap_after_attack, State.current_activation.ap, "not the recorded attacker: no refund")
            -- and the pre-fix shape (no attacker_id) still refunds
            reset_all()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            rec = Flow.capture()
            rec.pending.context.attacker_id = nil
            reload(rec)
            assert.are.equal(ap_before, State.current_activation.ap)
        end)

        it("G2. charge mid-roll: the refusal's AP (the charge stays spent), is_charging cleared", function()
            unit("C", "player1", { card_name = "Thundersteps", position = { 0, 1, 0 } })
            unit("V", "player2", { card_name = "Auric Evenhand", position = { 6, 1, 0 } })
            activation("C")
            local ap_before = State.current_activation.ap
            Phases._action_charge_drag("C", { 4.4, 1, 0 })
            assert.are.equal("die_roll", pending_type())
            assert.are.equal("charge", State.pending_decision.context.reason)
            assert.is_true(State.current_activation.is_charging)
            local lines = chat_spy()
            reload()
            assert.are.equal("action_choose_action", pending_type())
            assert.are.equal(
                ap_before - Config.AP_COST_SHIFT,
                State.current_activation.ap,
                "the engine's own refusal leaves the charge spent"
            )
            assert.is_false(State.current_activation.is_charging)
            assert.is_not_nil(chat_has(lines, "[Engine] Charge: die roll lost on reload"))
        end)

        it("G3. a FREE attack mid-roll refunds nothing", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            local ap_before = State.current_activation.ap
            Actions.perform_attack("T", "A", "melee", function() end, { free = true })
            assert.are.equal("die_roll", pending_type())
            assert.is_true(State.pending_decision.context.free)
            reload()
            assert.are.equal("action_choose_action", pending_type())
            assert.are.equal(ap_before, State.current_activation.ap)
        end)

        it("G4. the slot walk: the dragged spell card goes back to the hand", function()
            unit("T", "player1")
            activation("T")
            local moved = {}
            Bridge.move_card_to_hand = function(pk, guid)
                table.insert(moved, { pk, guid })
                return true
            end
            State.players.player1.hand = { "Ward of Valcaris" }
            reload({
                v = 1,
                pending = {
                    type = "action_select_spell_slot_mode",
                    player_key = "player1",
                    class = "B",
                    context = {},
                },
                module = {
                    pending_spell_drop = { guid = "spellguid", player_key = "player1", card_name = "Ward of Valcaris" },
                },
            })
            assert.are.same({ { "player1", "spellguid" } }, moved)
            assert.is_nil(Bridge._pending_spell_drop)
            assert.are.equal("action_choose_action", pending_type())
        end)

        it("G5. a damage-pipeline prompt (pre-damage swift window): no damage is applied", function()
            unit("e1", "player2")
            activation("e1")
            local ally = unit("ally", "player1", { max_health = 10 })
            table.insert(State.players.player1.hand, "Ward of Valcaris")
            State.players.player1.echo = 10
            Combat.apply_damage(ally, 4, { source = "attack" }, function() end)
            assert.are.equal("swift_reaction", pending_type())
            local lines = chat_spy()
            reload()
            assert.are.equal(10, State.units.ally.health, "Q2: the suspended hit is never applied")
            assert.are.equal("action_choose_action", pending_type())
            assert.are.equal("player2", State.pending_decision.player_key, "the active seat's menu")
            assert.is_not_nil(chat_has(lines, "Reloaded: Red's "))
            assert.is_nil(chat_has(lines, "Red: "), "the seat is named once")
        end)

        -- S72 (review lens C C28d): the two new B types, driven through a real
        -- reload. soul_sacrifice is raised BEFORE anything is spent, so the
        -- settle costs nothing: the card is still in the hand, the echo whole,
        -- and the line names what was abandoned ("spell cast", LOST_WHAT).
        it(
            "G5b. a soul_sacrifice prompt: settled with nothing spent, the card back in hand, 'spell cast' named",
            function()
                local griza = unit("griza", "player1", {
                    card_name = "Griza, Lingering Wound",
                    skills = { { name = "Soul Sacrifice", level = 1 } },
                    max_health = 14,
                    health = 14,
                })
                unit("ally", "player1", { position = { 6, 1, 6 }, max_health = 10, health = 4 })
                activation(griza)
                State.players.player1.hand = { "Healing Light" }
                State.players.player1.echo = 5
                local got = 0
                Spells.play_spell("player1", "Healing Light", { "ally" }, function()
                    got = got + 1
                end)
                assert.are.equal("soul_sacrifice", pending_type())
                local lines = chat_spy()
                reload()
                assert.are.equal(0, got, "the cast never completed")
                assert.are.equal(14, State.units.griza.health, "nothing paid in health")
                assert.are.equal(5, State.players.player1.echo, "nothing paid in echo")
                assert.are.equal(4, State.units.ally.health, "the heal never landed")
                assert.are.same({ "Healing Light" }, State.players.player1.hand, "the card is back in the hand")
                assert.is_not_nil(
                    chat_has(lines, "Reloaded: Red's spell cast was abandoned."),
                    "LOST_WHAT names the cast"
                )
                assert.are.equal("action_choose_action", pending_type(), "Griza's menu re-raised")
            end
        )

        it("G6. the zero-health sweep: removed, mastery paid, flag cleared, NO trigger prompt, discard once", function()
            unit("T", "player2", { position = { 9, 1, 9 } })
            activation("T")
            State.players.player2.hand = { "Card A", "Card B" }
            local doomed = unit("jinx_unit", "player1", {
                card_name = "Tragedy of Greed",
                skills = { { name = "Jinx", level = 1 } },
                health = 1,
            })
            Combat.apply_damage(doomed, 10)
            Combat.process_defeat(doomed, nil, function() end)
            assert.are.equal("jinx_discard", pending_type())
            assert.is_true(State.units.jinx_unit._defeating)
            local mastery_before = State.players.player2.mastery
            local discard_before = #State.players.player1.discard
            -- R1-d: a unit whose first pass HAD started (`_defeating` was
            -- serialized) is settled, never re-triggered.
            local fired = {}
            Events.on("on_unit_defeated", function(p)
                table.insert(fired, p.unit_id)
            end, { source_id = "g6spy" })
            local seen = raises_during(function()
                reload()
            end)
            assert.are.same({}, fired, "Q5: on_unit_defeated is not fired a second time")
            assert.is_nil(State.units.jinx_unit, "the defeat finished")
            assert.are.equal(mastery_before + CARD_DB["Tragedy of Greed"].echo_cost, State.players.player2.mastery)
            assert.are.equal(discard_before + 1, #State.players.player1.discard, "the card is discarded once")
            assert.are.same({ "Card A", "Card B" }, State.players.player2.hand, "the opponent keeps the card")
            for _, t in ipairs(seen) do
                assert.are_not.equal("jinx_discard", t, "Q5: the defeat trigger is suppressed, not re-asked")
            end
            assert.are.equal("action_choose_action", pending_type())
            assert.are.equal(0, #State._decision_queue)
        end)

        -- R1-a: a defeat at HP > 0 (a sacrifice: corpse_explosion's
        -- `process_defeat(ally_id, nil, done)`) caught on its on_unit_defeated
        -- prompt. The sweep selects by the serialized flag, not by HP, so the
        -- unit is finished instead of surviving with `_defeating` set -- which
        -- would swallow every later process_defeat of it.
        it("G6b. a mid-defeat unit at HP > 0 is finished by the sweep: once, no re-trigger", function()
            unit("T", "player2", { position = { 9, 1, 9 } })
            activation("T")
            State.players.player2.hand = { "Card A", "Card B" }
            local doomed = unit("jinx_unit", "player1", {
                card_name = "Masarin Deathsinger",
                skills = { { name = "Jinx", level = 1 } },
                health = 10,
            })
            Combat.process_defeat(doomed, nil, function() end)
            assert.are.equal("jinx_discard", pending_type())
            assert.are.equal(10, State.units.jinx_unit.health, "fixture: defeated without damage")
            local mastery_before = State.players.player2.mastery
            local discard_before = #State.players.player1.discard
            local seen = raises_during(function()
                reload()
            end)
            assert.is_nil(State.units.jinx_unit, "the defeat finished")
            assert.are.equal(mastery_before + CARD_DB["Masarin Deathsinger"].echo_cost, State.players.player2.mastery)
            assert.are.equal(discard_before + 1, #State.players.player1.discard, "the card is discarded once")
            assert.are.same({ "Card A", "Card B" }, State.players.player2.hand)
            for _, t in ipairs(seen) do
                assert.are_not.equal("jinx_discard", t)
            end
            assert.are.equal("action_choose_action", pending_type())
        end)

        -- R7 (owner ruling D3): a door-driven grant the load skipped is
        -- announced, naming the seat once and the door.
        it("G6c. a skipped door grant is announced: one line per entry, seat once, the door named", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 5, 1, 5 } })
            unit("foe", "player2", { position = { -9, 1, -9 } })
            activation("C")
            local act = State.current_activation
            act.granted_actions = {
                { unit_id = "ally", action = "attack_or_move", door = "dreadful_command" },
                { unit_id = "C", action = "move", max_inches = 3, door = "relentless_surge" },
                { unit_id = "ally", action = "move", mirror = "arcane_mirroring" },
                { unit_id = "ally", action = "move", door = "dreadful_command", consumed = true },
            }
            local lines = chat_spy()
            reload({ v = 1, pending = { type = "action_granted_choose", player_key = "player1", class = "A" } })
            local got = {}
            for _, l in ipairs(lines) do
                if l.msg:find("grant was abandoned", 1, true) then
                    table.insert(got, l.msg)
                    assert.are.same({ r = 1, g = 0.7, b = 0.4 }, l.color)
                end
            end
            assert.are.same({
                "Reloaded: Red's Dreadful Command action grant was abandoned.",
                "Reloaded: Red's Relentless Surge move grant was abandoned.",
                "Reloaded: Red's Arcane Mirroring grant was abandoned.",
            }, got)
            assert.are.equal("action_choose_action", pending_type())
            -- announced once: a second rehydrate says nothing more
            local before = #lines
            Flow.settle_logical()
            Flow.rehydrate_after_load()
            for i = before + 1, #lines do
                assert.is_nil(lines[i].msg:find("grant was abandoned", 1, true))
            end
        end)

        -- R4-a: lens3's L3-DC as a real example. Battle Cry grants an action to
        -- an ally Dreadful Command already used this activation; the save lands
        -- on that drain-driven prompt. It is State (A), so it comes back.
        it("G6d. a Battle Cry grant to an ally Dreadful Command already used comes back after the reload", function()
            unit("C", "player1")
            unit("ally", "player1", { position = { 5, 1, 5 } })
            activation("C")
            local act = State.current_activation
            act._dreadful_command_used = { ally = true }
            local dread_done =
                { unit_id = "ally", action = "attack_or_move", door = "dreadful_command", consumed = true }
            local battle_cry = { unit_id = "ally", action = "attack_or_move" }
            act.granted_actions = { dread_done, battle_cry }
            Phases._drain_granted_actions(function()
                Phases._prompt_action({ queue = true })
            end)
            assert.are.equal("action_granted_choose", pending_type())
            reload()
            assert.is_nil(State.current_activation.granted_actions[2].skipped)
            assert.are.equal("action_granted_choose", pending_type())
            assert.are.equal("ally", State.pending_decision.context.unit_id)
        end)

        it("G7. Last Wail mid-sub-activation: the parent's menu, the spirit defeated", function()
            unit("P", "player2", { card_name = "Auric Evenhand" })
            unit("S", "player1", { card_name = "Tragedy of Greed", health = 1 })
            activation("P")
            Actions.begin_sub_activation("S", 2, { controlled_by = "player1" })
            table.insert(
                State.current_activation.granted_actions,
                { unit_id = "S", action = "ap_action", ap_budget = 2 }
            )
            -- R1-c: the spirit's defeat never started (finish() is what would
            -- have defeated it), so the sweep's defeat is an ORDINARY one.
            local fired = {}
            Events.on("on_unit_defeated", function(p)
                table.insert(fired, p.unit_id)
            end, { source_id = "g7spy" })
            reload({
                v = 1,
                pending = { type = "action_granted_ap_choose", player_key = "player1", class = "A" },
                module = (function()
                    local rec = Flow.capture()
                    return rec.module
                end)(),
            })
            assert.is_nil(State.units.S, "the spirit is defeated by the sweep")
            assert.are.same({ "S" }, fired, "an ordinary defeat: on_unit_defeated fires once")
            assert.are.equal("P", State.current_activation and State.current_activation.unit_id)
            assert.are.equal("action_choose_action", pending_type())
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        it(
            "G8. deploy_equip_target (A*, Q4): the dropped card goes back to the hand, the equip step returns",
            function()
                State.current_phase = "deploy"
                State.players.player1.echo = 10
                State.players.player1.hand = { "Goredrinker Axe" }
                unit("own", "player1", { card_name = "Tragedy of Greed" })
                State.deploy_state = {
                    active_deployer = "player1",
                    sub_phase = "item_equip",
                    staged = { player1 = {}, player2 = {} },
                    done = { player1 = false, player2 = false },
                }
                Phases._deploy_equip_drop("player1", "Goredrinker Axe", {
                    getGUID = function()
                        return "axeguid"
                    end,
                })
                assert.are.equal("deploy_equip_target", pending_type())
                local moved = {}
                Bridge.move_card_to_hand = function(pk, guid)
                    table.insert(moved, { pk, guid })
                    return true
                end
                reload()
                assert.are.same({ { "player1", "axeguid" } }, moved)
                assert.are.equal("deploy_equip_select", pending_type())
            end
        )

        it("G9. action_charge_pick_target (A*, Q9): only the charger's standee snaps back", function()
            unit("C", "player1", { position = { 0, 1, 0 }, guid = "cguid" })
            -- S237 round 2 (F3): both targets on the traced line, so both landings are
            -- accepted and the pick is raised (at z = +-0.9 both were flanks: the pick
            -- offered two targets the charge then refused; the drop now refuses).
            unit("V1", "player2", { position = { 6, 1, 0.6 }, guid = "v1guid" })
            unit("V2", "player2", { position = { 6, 1, -0.6 }, guid = "v2guid" })
            activation("C")
            Phases._action_charge_drag("C", { 4.6, 1, 0 })
            assert.are.equal("action_charge_pick_target", pending_type())
            local snapped = {}
            _G.getObjectFromGUID = function(guid)
                return {
                    getGUID = function()
                        return guid
                    end,
                    setPositionSmooth = function(pos)
                        table.insert(snapped, { guid = guid, pos = pos })
                    end,
                }
            end
            reload()
            assert.are.equal("action_choose_action", pending_type())
            local guids = {}
            for _, s in ipairs(snapped) do
                guids[s.guid] = (guids[s.guid] or 0) + 1
            end
            assert.is_true((guids.cguid or 0) >= 1, "the charger snapped to its State position")
            assert.is_nil(guids.v1guid)
            assert.is_nil(guids.v2guid)
        end)

        it("G10. the red beacon: nothing could be re-raised -> it says so", function()
            State.current_activation = { unit_id = "ghost", ap = 2, granted_actions = {} }
            local lines = chat_spy()
            reload({ v = 1, pending = { type = "action_choose_action", class = "A" } })
            assert.is_nil(State.pending_decision)
            assert.is_not_nil(
                chat_has(lines, "[Flow] reload: no prompt could be re-raised for action/action_choose_action")
            )
        end)

        it("G11. exactly one prompt: one raise, nothing queued", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            local seen = raises_during(function()
                reload()
            end)
            assert.are.same({ "action_choose_action" }, seen)
            assert.are.equal(0, #State._decision_queue)
        end)

        it("G12. idempotent: a second rehydrate re-raises nothing and settles nothing twice", function()
            unit("T", "player2", { position = { 9, 1, 9 } })
            activation("T")
            local doomed = unit("jinx_unit", "player1", {
                card_name = "Tragedy of Greed",
                skills = { { name = "Jinx", level = 1 } },
                health = 1,
            })
            State.players.player2.hand = { "Card A" }
            Combat.apply_damage(doomed, 10)
            Combat.process_defeat(doomed, nil, function() end)
            reload()
            local mastery = State.players.player2.mastery
            local discard = #State.players.player1.discard
            local ap = State.current_activation.ap
            local seen = raises_during(function()
                Flow.settle_logical()
                Flow.rehydrate_after_load()
            end)
            assert.are.same({}, seen)
            assert.are.equal(mastery, State.players.player2.mastery)
            assert.are.equal(discard, #State.players.player1.discard)
            assert.are.equal(ap, State.current_activation.ap)
            assert.are.equal("action_choose_action", pending_type())
        end)

        it("G13. inert in setup, and the record is still consumed", function()
            State.current_phase = "setup"
            local seen = raises_during(function()
                Flow.load_record({ v = 1, pending = { type = "die_roll", class = "B", player_key = "player1" } })
                Flow.settle_logical()
                Flow.rehydrate_after_load()
            end)
            assert.are.same({}, seen)
            assert.is_nil(Flow._record)
        end)

        it("G15. after the game is decided, no settle runs: no refund, no notice, no sweep", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            unit("Z", "player2", { position = { 9, 1, 9 }, card_name = "Tragedy of Greed", health = 1 })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            local ap = State.current_activation.ap
            State.units.Z.health = 0
            State.game_result = { winner = "player1", reason = "test" }
            local lines = chat_spy()
            reload()
            assert.are.equal(ap, State.current_activation.ap)
            assert.is_nil(chat_has(lines, "die roll lost on reload"))
            assert.is_not_nil(State.units.Z, "no defeat is settled after the result")
        end)

        it("G14. the record is consumed after a normal rehydrate", function()
            unit("T", "player1")
            activation("T")
            Flow.load_record({ v = 1, pending = { type = "action_choose_action", class = "A" } })
            Flow.rehydrate_after_load()
            assert.is_nil(Flow._record)
        end)

        -- S68 verifier gap R16d. G13 raises nothing with or without the
        -- `phase == "setup"` term of _inert (its fixture gives the sweep and
        -- re-entry nothing to raise), so it cannot see that term. The chat can:
        -- without it, a B record settles ("Reloaded: ... die roll was
        -- abandoned.") and, nothing raised, the red beacon fires.
        it("G13b. a reload in setup says nothing: no abandon line, no red beacon", function()
            State.current_phase = "setup"
            local lines = chat_spy()
            Flow.load_record({ v = 1, pending = { type = "die_roll", class = "B", player_key = "player1" } })
            Flow.settle_logical()
            Flow.rehydrate_after_load()
            assert.is_nil(chat_has(lines, "was abandoned"))
            assert.is_nil(chat_has(lines, "[Flow] reload: no prompt could be re-raised"))
            assert.are.same({}, lines, "nothing at all is printed")
        end)

        -- S68 verifier gap C3e. Only perform_attack's die is refunded (its
        -- context says `perform_attack = true`); any other die_roll -- a skill,
        -- legacy or spell roll through the same Combat.roll_die raiser -- is an
        -- ordinary B: the plain abandon notice, and the AP stays as saved.
        it("G16. a NON-attack die_roll mid-roll: the plain abandon notice, no refund, no attack line", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            activation("T")
            Actions.spend_ap(1)
            local ap = State.current_activation.ap
            Combat.roll_die("player1", function() end, { reason = "Tempest Scepter" })
            assert.are.equal("die_roll", pending_type())
            assert.is_nil(State.pending_decision.context.perform_attack, "fixture: not perform_attack's die")
            local lines = chat_spy()
            reload()
            assert.are.equal("action_choose_action", pending_type())
            assert.are.equal(ap, State.current_activation.ap, "no refund for a die that was not an attack")
            assert.is_nil(chat_has(lines, "die roll lost on reload"), "no attack line")
            local line = chat_has(lines, "was abandoned")
            assert.is_not_nil(line)
            assert.are.equal("Reloaded: Red's die roll was abandoned.", line.msg)
            assert.are.same({ r = 1, g = 0.7, b = 0.4 }, line.color)
        end)
    end)

    -- =====================================================================
    -- S3: the onSave -> onLoad round trips (design section 7: seed,
    -- `local saved = onSave()`, a fresh VM, `onLoad(saved)`) -- the real
    -- main.lua wiring, where A-G above call Flow directly.
    -- =====================================================================
    describe("S3. onSave -> onLoad round trips (main.lua wiring)", function()
        -- A JSON stand-in faithful where the mock is not: the mock's encode
        -- turns every table into "{}" (so a round trip would carry nothing),
        -- and it accepts anything (contract G9). This one REJECTS what strict
        -- JSON cannot carry (the fence's own model) and hands back a deep COPY,
        -- so nothing aliases across the "reload".
        local store

        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end

        before_each(function()
            store = {}
            local n = 0
            _G.JSON.encode = function(v)
                local bad = json_violation(v, "save", 1)
                if bad then
                    error("JSON.encode: " .. bad)
                end
                n = n + 1
                local key = "S3JSON#" .. n
                store[key] = deep(v)
                return key
            end
            _G.JSON.decode = function(s)
                local v = store[s]
                if v == nil then
                    return nil
                end
                return deep(v)
            end
        end)

        ---What a fresh VM does not have (the module-level state a reload loses),
        ---then State.init() -- design section 7's "seed, onSave, State.init,
        ---onLoad". The Events handlers go too: onLoad's
        ---EffectRegistry.rehydrate_after_load must be what brings them back.
        local function fresh_vm()
            Actions._saved_activation = nil
            Bridge._pending_spell_drop = nil
            Phases._move_continuation = nil
            Phases._action_mode = nil
            Legacies._last_wail_active = false
            SpellsSwift.clear_open_reaction()
            Combat._roll_waiters = {}
            Flow._record = nil
            Events.restore(PRISTINE_EVENTS)
            EffectRegistry.reset()
            State._on_pending_decision = nil
            State.init()
        end

        ---@return string saved the onSave() JSON that was loaded
        local function round_trip()
            local saved = onSave()
            fresh_vm()
            onLoad(saved)
            return saved
        end

        local function saved_flow(saved)
            local data = JSON.decode(saved)
            return data and data.flow
        end

        local function count_lines(lines, needle)
            local n = 0
            for _, l in ipairs(lines) do
                if l.msg:find(needle, 1, true) then
                    n = n + 1
                end
            end
            return n
        end

        local function assert_one_prompt(expected_type)
            assert.are.equal(expected_type, pending_type())
            assert.are.equal(0, #State._decision_queue, "exactly one prompt: nothing queued behind it")
        end

        -- ---------------------------------------------------------------
        -- A: the same step again
        -- ---------------------------------------------------------------
        it("S3-A1. a live activation -> the action menu for the same unit and AP", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            activation("T")
            Actions.spend_ap(1)
            Phases._prompt_action()
            assert.are.equal("action_choose_action", pending_type())
            local ap = State.current_activation.ap
            local saved = round_trip()
            assert.are.equal("action_choose_action", saved_flow(saved).pending.type, "the save carried the record")
            assert_one_prompt("action_choose_action")
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("T", State.current_activation.unit_id)
            assert.are.equal(ap, State.current_activation.ap)
            assert.is_nil(Flow._record, "the record is consumed by the 5-frame block")
        end)

        it("S3-A2. deploy placing with 2 staged -> deploy_place, staged intact", function()
            State.current_phase = "deploy"
            State.round = 1
            State.players.player1.echo = 25
            State.players.player1.hand = { "Arcane Sentinel", "Stitched Corpse" }
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "staging",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
            State.active_player = "player1"
            Phases._prompt_deploy_stage("player1")
            assert.are.equal("deploy_select", pending_type())
            State.resolve_decision({ card_name = "Arcane Sentinel" })
            assert.are.equal("deploy_select", pending_type(), "fixture: the first card staged")
            State.resolve_decision({ card_name = "Stitched Corpse" })
            assert.are.equal("deploy_select", pending_type(), "fixture: the second card staged")
            State.resolve_decision("done_staging")
            assert.are.equal("deploy_place", pending_type(), "fixture: staging ended into placement")
            assert.are.equal(2, #State.deploy_state.staged.player1)
            round_trip()
            assert_one_prompt("deploy_place")
            assert.are.equal("player1", State.pending_decision.player_key)
            assert.are.equal("placing", State.deploy_state.sub_phase)
            assert.are.equal(2, #State.deploy_state.staged.player1, "start_deploy_phase would have wiped this")
        end)

        it("S3-A3. refresh -> the initiative bid, challenger seat", function()
            State.current_phase = "refresh"
            State.initiative = "player1"
            Bidding.start_initiative_bid(function()
                Phases.advance()
            end)
            assert.are.equal("initiative_bid_challenger", pending_type())
            round_trip()
            assert_one_prompt("initiative_bid_challenger")
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- ---------------------------------------------------------------
        -- A*: the parent step, nothing spent
        -- ---------------------------------------------------------------
        it("S3-A*1. action_select_skill_target -> the action menu, the skill's AP unspent", function()
            unit("T", "player1", { skills = { { name = "Heal", level = 1 } } })
            unit("W", "player1", { position = { 2, 1, 0 }, health = 5 })
            activation("T")
            local ap = State.current_activation.ap
            Phases._action_skill("T", "Heal")
            assert.are.equal("action_select_skill_target", pending_type())
            round_trip()
            assert_one_prompt("action_choose_action")
            assert.are.equal(ap, State.current_activation.ap)
            assert.are.equal(5, State.units.W.health, "nothing resolved")
        end)

        it("S3-A*2. deploy_swap_target -> the equip step (deploy_equip_select)", function()
            State.current_phase = "deploy"
            State.round = 2
            State.players.player1.hand = {}
            unit("sa", "player1", { card_name = "Stitched Corpse", attachments = { "Goredrinker Axe" } })
            unit("sb", "player1", {
                card_name = "Stitched Corpse",
                position = { 0.5, 1, 0 },
                attachments = { "Great Shield" },
            })
            State.deploy_state = {
                active_deployer = "player1",
                sub_phase = "item_equip",
                staged = { player1 = {}, player2 = {} },
                done = { player1 = false, player2 = false },
                swapped = { player1 = {}, player2 = {} },
            }
            Phases._prompt_deploy_swap_source("player1")
            assert.are.equal("deploy_swap_source", pending_type())
            State.resolve_decision({ target_id = "sa" })
            assert.are.equal("deploy_swap_target", pending_type())
            round_trip()
            assert_one_prompt("deploy_equip_select")
            assert.are.same({ "Goredrinker Axe" }, State.units.sa.attachments, "nothing swapped")
            assert.are.same({ "Great Shield" }, State.units.sb.attachments)
        end)

        -- ---------------------------------------------------------------
        -- B: decline and settle
        -- ---------------------------------------------------------------
        it("S3-B1. attack die_roll (real perform_attack) -> the menu with the PRE-attack AP, one chat line", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            local ap_before = State.current_activation.ap
            Actions.perform_attack("T", "A", "melee", function() end)
            assert.are.equal("die_roll", pending_type(), "fixture: no die override, the roll is a real prompt")
            assert.are.equal(ap_before - Config.AP_COST_ATTACK, State.current_activation.ap)
            local lines = chat_spy()
            local saved = round_trip()
            assert.are.equal("die_roll", saved_flow(saved).pending.type)
            assert_one_prompt("action_choose_action")
            assert.are.equal(ap_before, State.current_activation.ap, "Q1: the refund mirrors the engine's refusal")
            assert.are.equal(1, count_lines(lines, "die roll lost on reload"), "the chat line, once")
            assert.are.equal(10, State.units.A.health, "the attack was not resolved")
        end)

        it("S3-B2. call_the_fallen pending -> victim removed, mastery once, flag cleared, nothing queued", function()
            State.players.player1.legacy_card = "Call the Fallen"
            EffectRegistry.register_legacy("player1", "Call the Fallen")
            State.players.player1.deck = { "Stitched Corpse" }
            unit("K", "player1", { card_name = "Thundersteps" })
            unit("V", "player2", { card_name = "Arcane Sentinel", position = { 9, 1, 9 }, health = 5 })
            activation("K")
            Combat.apply_damage("V", 99, { source = "test" })
            Combat.process_defeat("V", "K", function() end)
            assert.are.equal("call_the_fallen", pending_type(), "fixture: the legacy prompt is open")
            assert.is_true(State.units.V._defeating)
            local mastery = State.players.player1.mastery
            local discard = #State.players.player2.discard
            local seen = raises_during(function()
                round_trip()
            end)
            assert.is_nil(State.units.V, "the defeat finished")
            assert.are.equal(mastery + CARD_DB["Arcane Sentinel"].echo_cost, State.players.player1.mastery)
            assert.are.equal(discard + 1, #State.players.player2.discard, "the card is discarded once")
            for _, t in ipairs(seen) do
                assert.are_not.equal("call_the_fallen", t, "Q5: the trigger is skipped, not re-asked")
            end
            assert_one_prompt("action_choose_action")
            assert.are.equal("K", State.current_activation.unit_id)
        end)

        it("S3-B3. Last Wail mid-sub-activation -> the parent's menu, the spirit defeated", function()
            State.players.player1.legacy_card = "Last Wail"
            EffectRegistry.register_legacy("player1", "Last Wail")
            unit("P", "player2", { card_name = "Auric Evenhand", position = { 9, 1, 9 } })
            unit("S", "player1", { card_name = "Armored Revenant", max_health = 12, health = 12 })
            activation("P")
            Combat.apply_damage("S", 99, {}, function() end)
            assert.are.equal("last_wail", pending_type(), "fixture: the Last Wail offer")
            State.resolve_decision({ last_wail = true })
            assert.is_true(
                State.current_activation ~= nil and State.current_activation.is_sub_activation == true,
                "fixture: the spirit's sub-activation is live"
            )
            assert.is_not_nil(State.pending_decision, "fixture: the sub-activation has a prompt open")
            local discard = #State.players.player1.discard
            round_trip()
            assert.is_nil(State.units.S, "the spirit is defeated by the sweep")
            assert.are.equal(discard + 1, #State.players.player1.discard)
            assert.are.equal("P", State.current_activation and State.current_activation.unit_id, "parent restored")
            assert.is_falsy(State.current_activation.is_sub_activation)
            assert_one_prompt("action_choose_action")
            assert.are.equal("player2", State.pending_decision.player_key)
        end)

        -- ---------------------------------------------------------------
        -- C: setup -- Flow is inert; the existing setup_ready rehydrate wins
        -- ---------------------------------------------------------------
        it("S3-C1. setup started -> setup_ready (main.lua's own raise), Flow raises nothing extra", function()
            State.current_phase = "setup"
            State.setup_started = true
            local saved = onSave()
            fresh_vm()
            local seen = raises_during(function()
                onLoad(saved)
            end)
            assert.are.same({ "setup_ready" }, seen)
            assert_one_prompt("setup_ready")
            assert.is_nil(Flow._record)
        end)

        -- The 5-frame block (and so Flow.rehydrate_after_load) is gated on
        -- `phase ~= "setup" or setup_started`. When the gate is false the record
        -- is never consumed -- and Flow.capture returns a loaded record
        -- UNCHANGED, so every later autosave in that VM (the game started
        -- after the load) would write the stale setup record instead of the
        -- live slot, and a reload mid-attack would lose its refund.
        it(
            "S3-C2. setup NOT started: the record is consumed anyway, so a later save describes the live slot",
            function()
                State.current_phase = "setup"
                State.setup_started = false
                local saved = onSave()
                assert.is_not_nil(saved_flow(saved), "fixture: capture writes a record even with nothing pending")
                fresh_vm()
                local seen = raises_during(function()
                    onLoad(saved)
                end)
                assert.are.same({}, seen, "nothing raised in pre-start setup")
                assert.is_nil(Flow._record, "the record must not outlive this onLoad")
                -- The game goes on in this VM; the next autosave lands mid-attack.
                State.current_phase = "action"
                unit("T", "player1", { card_name = "Thundersteps" })
                unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
                activation("T")
                Actions.perform_attack("T", "A", "melee", function() end)
                assert.are.equal("die_roll", pending_type())
                assert.are.equal("die_roll", saved_flow(onSave()).pending.type)
            end
        )

        it("S3-C3. no saved data -> a record left in the VM by an earlier onLoad does not survive", function()
            Flow._record = { v = 1, pending = { type = "die_roll", class = "B" } }
            onLoad("")
            assert.is_nil(Flow._record)
            Flow._record = { v = 1, pending = { type = "die_roll", class = "B" } }
            onLoad("not a save this JSON knows")
            assert.is_nil(Flow._record, "an undecodable save loads no record")
        end)

        -- C3's no-save cases also pass through the pre-start-setup consume
        -- (the phase stays "setup"), which shadows the load_record(nil) under
        -- test. This one reaches ONLY it: a mid-game save with no flow key (an
        -- old save) loaded into a VM still holding an earlier load's B record.
        -- Kept, that stale record would be settled against THIS save's
        -- activation -- a refund the save never earned.
        it("S3-C4. a mid-game save with no flow key does not inherit a stale record's settle", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            activation("T")
            local ap = State.current_activation.ap
            local data = State.serialize()
            data.flow = nil
            local saved = JSON.encode(data)
            fresh_vm()
            Flow._record = {
                v = 1,
                pending = {
                    type = "die_roll",
                    class = "B",
                    player_key = "player1",
                    context = { perform_attack = true, free = false, reason = "attack" },
                },
            }
            local lines = chat_spy()
            onLoad(saved)
            assert_one_prompt("action_choose_action")
            assert.are.equal(ap, State.current_activation.ap, "no refund from a record this save did not carry")
            assert.is_nil(chat_has(lines, "die roll lost on reload"))
        end)

        -- ---------------------------------------------------------------
        -- Idempotence: onLoad twice in one VM
        -- ---------------------------------------------------------------
        it("S3-I1. onLoad(saved) twice in one VM -> one prompt, mastery once, discard once", function()
            unit("T", "player2", { position = { 9, 1, 9 } })
            activation("T")
            State.players.player2.hand = { "Card A" }
            local doomed = unit("jinx_unit", "player1", {
                card_name = "Tragedy of Greed",
                skills = { { name = "Jinx", level = 1 } },
                health = 1,
            })
            Combat.apply_damage(doomed, 10)
            Combat.process_defeat(doomed, nil, function() end)
            assert.are.equal("jinx_discard", pending_type())
            local mastery = State.players.player2.mastery
            local discard = #State.players.player1.discard
            local saved = onSave()
            fresh_vm()
            onLoad(saved)
            local seen = raises_during(function()
                onLoad(saved)
            end)
            assert.are.same({ "action_choose_action" }, seen, "the second load raises its one prompt")
            assert_one_prompt("action_choose_action")
            assert.is_nil(State.units.jinx_unit)
            assert.are.equal(mastery + CARD_DB["Tragedy of Greed"].echo_cost, State.players.player2.mastery)
            assert.are.equal(discard + 1, #State.players.player1.discard)
            assert.are.same({ "Card A" }, State.players.player2.hand)
        end)

        -- ---------------------------------------------------------------
        -- The record rides onSave only (ruling 3)
        -- ---------------------------------------------------------------
        it("S3-U1. push_undo / snapshot with a decision pending carry no flow; onSave's JSON does", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            activation("T")
            Phases._prompt_action()
            assert.is_not_nil(State.pending_decision)
            State.push_undo("T")
            assert.is_nil(State.undo_snapshot.flow)
            assert.is_nil(State.undo_snapshot.pending_decision)
            local snap = State.snapshot()
            assert.is_nil(snap.flow)
            assert.is_nil(snap.pending_decision)
            local data = JSON.decode(onSave())
            assert.is_not_nil(data.flow)
            assert.are.equal("action_choose_action", data.flow.pending.type)
            assert.are.equal("A", data.flow.pending.class)
        end)

        it("S3-U2. a flow JSON.encode rejects -> the save still writes, without flow", function()
            unit("T", "player1")
            activation("T")
            Phases._prompt_action()
            -- Flow.capture proves its record encodes, but a record can still
            -- fail the outer encode (a TTS encoder that disagrees with the
            -- capture-time probe). Simulate it: reject any save carrying `flow`.
            local real = _G.JSON.encode
            local flow_rejected = false
            _G.JSON.encode = function(val)
                if type(val) == "table" and type(val.flow) == "table" then
                    flow_rejected = true
                    error("JSON.encode: flow is not encodable")
                end
                return real(val)
            end
            local data = JSON.decode(onSave())
            assert.is_true(flow_rejected, "fixture: the encode with flow was attempted")
            assert.is_not_nil(data, "the save itself still writes")
            assert.is_nil(data.flow)
            assert.are.equal("action", data.current_phase)
        end)

        it("S3-U2b. an encoder that returns nil (no throw) for the flow-bearing save -> the State-only save", function()
            unit("T", "player1")
            activation("T")
            Phases._prompt_action()
            local real = _G.JSON.encode
            _G.JSON.encode = function(val)
                if type(val) == "table" and type(val.flow) == "table" then
                    return nil
                end
                return real(val)
            end
            local saved = onSave()
            assert.are.equal("string", type(saved), "onSave never hands TTS a nil")
            local data = JSON.decode(saved)
            assert.is_not_nil(data)
            assert.is_nil(data.flow)
        end)

        it("S3-U3. Flow.capture throwing -> the save still writes, without flow", function()
            unit("T", "player1")
            activation("T")
            Flow.capture = function()
                error("capture blew up")
            end
            local data = JSON.decode(onSave())
            assert.is_not_nil(data)
            assert.is_nil(data.flow)
        end)

        -- ---------------------------------------------------------------
        -- Capture between onLoad and the 5-frame block (design section 3.4)
        -- ---------------------------------------------------------------
        it("S3-W1. an autosave inside the 5-frame window writes the LOADED record; after it, the live slot", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            unit("A", "player2", { position = { 1, 1, 0 }, card_name = "Auric Evenhand" })
            activation("T")
            Actions.perform_attack("T", "A", "melee", function() end)
            local saved = onSave()
            fresh_vm()
            local deferred = {}
            _G.Wait.frames = function(fn)
                table.insert(deferred, fn)
            end
            onLoad(saved)
            assert.is_nil(State.pending_decision, "fixture: the frames block has not run")
            local mid = saved_flow(onSave())
            assert.are.equal("die_roll", mid.pending.type, "the loaded record, unchanged")
            assert.are.equal("B", mid.pending.class)
            for _, fn in ipairs(deferred) do
                fn()
            end
            assert_one_prompt("action_choose_action")
            local after = saved_flow(onSave())
            assert.are.equal("action_choose_action", after.pending.type, "now the re-raised prompt")
        end)

        it(
            "S3-W2. a throw from Flow.rehydrate_after_load is caught: a red [Flow] beacon, the block survives",
            function()
                unit("T", "player1")
                activation("T")
                Phases._prompt_action()
                local saved = onSave()
                fresh_vm()
                Flow.rehydrate_after_load = function()
                    error("rehydrate blew up")
                end
                local lines = chat_spy()
                assert.has_no.errors(function()
                    onLoad(saved)
                end)
                local beacon = chat_has(lines, "[Flow]")
                assert.is_not_nil(beacon, "the throw is reported aloud")
                assert.are.same({ r = 1, g = 0.3, b = 0.3 }, beacon.color)
                assert.is_not_nil(State._on_pending_decision, "onLoad ran to its end: the decision hook is wired")
            end
        )

        -- ---------------------------------------------------------------
        -- An old save: no flow key, no end_of_activation_grants
        -- ---------------------------------------------------------------
        it("S3-O1. an old save (no flow, no end_of_activation_grants) loads and re-enters from State", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            activation("T")
            local data = State.serialize()
            data.end_of_activation_grants = nil
            data.flow = nil
            local saved = JSON.encode(data)
            fresh_vm()
            onLoad(saved)
            assert_one_prompt("action_choose_action")
            assert.are.equal("T", State.current_activation.unit_id)
            assert.are.same({}, State.end_of_activation_grants)
        end)

        -- ---------------------------------------------------------------
        -- The overwatch queue is recorded (design section 1 / 4: record, then drop)
        -- ---------------------------------------------------------------
        it("S3-OW1. Templates.get_overwatch_queue is a plain copy of the queued holders", function()
            unit("h1", "player1", { skills = { { name = "Overwatch", level = 2 } }, stats = { spd = 4, def = 3 } })
            unit("h2", "player1", {
                position = { 1, 1, 0 },
                skills = { { name = "Overwatch", level = 2 } },
                stats = { spd = 4, def = 3 },
            })
            unit("mv", "player2", { position = { 0.5, 1, 0 }, max_health = 20, stats = { acc = 0, def = 10 } })
            Events.fire("on_move_resolved", { unit_id = "mv", destination = State.units.mv.position })
            assert.are.equal("overwatch", pending_type())
            local first = State.pending_decision.unit_id
            local q = Templates.get_overwatch_queue()
            assert.are.equal(1, #q)
            assert.are.equal("mv", q[1].mover_id)
            assert.are_not.equal(first, q[1].holder_id)
            q[1].holder_id = "tampered"
            table.insert(q, { holder_id = "x", mover_id = "y" })
            assert.are_not.equal("tampered", Templates.get_overwatch_queue()[1].holder_id, "a copy, not the queue")
            assert.are.equal(1, #Templates.get_overwatch_queue())
            local rec = Flow.capture()
            assert.are.same(
                { { holder_id = Templates.get_overwatch_queue()[1].holder_id, mover_id = "mv" } },
                rec.module.overwatch_queue
            )
            -- Drain the chain so the file-local queue is empty for later tests.
            State.resolve_decision({ overwatch = false })
            State.resolve_decision({ overwatch = false })
            assert.are.equal(0, #Templates.get_overwatch_queue())
        end)

        it("S3-OW2. no queued holders -> no overwatch_queue key in the record", function()
            assert.are.equal(0, #Templates.get_overwatch_queue())
            assert.is_nil(Flow.capture().module.overwatch_queue)
        end)

        -- R11: the queue is module state, so Templates.reset() must clear it
        -- (its comment used to say "No internal state").
        it("S3-OW3. Templates.reset() empties the overwatch queue", function()
            unit("h1", "player1", { skills = { { name = "Overwatch", level = 2 } }, stats = { spd = 4, def = 3 } })
            unit("h2", "player1", {
                position = { 1, 1, 0 },
                skills = { { name = "Overwatch", level = 2 } },
                stats = { spd = 4, def = 3 },
            })
            unit("mv", "player2", { position = { 0.5, 1, 0 }, max_health = 20, stats = { acc = 0, def = 10 } })
            Events.fire("on_move_resolved", { unit_id = "mv", destination = State.units.mv.position })
            assert.are.equal(1, #Templates.get_overwatch_queue(), "fixture: a holder is queued")
            Templates.reset()
            assert.are.equal(0, #Templates.get_overwatch_queue())
        end)

        -- ---------------------------------------------------------------
        -- R1: the sweep classifies by the serialized `_defeating`
        -- ---------------------------------------------------------------
        -- R1-b: Last Wail's OFFER is raised from the on_lethal_damage drain,
        -- BEFORE process_defeat is entered (`_defeating` unset). Its first pass
        -- never started, so the reload's defeat is an ordinary one -- exactly
        -- what declining the offer live does -- and on_unit_defeated fires.
        it("S3-R1b. a Last Wail offer pending at the save -> an ordinary defeat: on_unit_defeated once", function()
            State.players.player1.legacy_card = "Last Wail"
            EffectRegistry.register_legacy("player1", "Last Wail")
            unit("P", "player2", { card_name = "Auric Evenhand", position = { 9, 1, 9 } })
            unit("S", "player1", { card_name = "Armored Revenant", max_health = 12, health = 12 })
            activation("P")
            Combat.apply_damage("S", 99, {}, function() end)
            assert.are.equal("last_wail", pending_type())
            assert.is_nil(State.units.S._defeating, "fixture: the lethal stage, process_defeat not entered")
            local saved = onSave()
            fresh_vm()
            local fired = {}
            Events.on("on_unit_defeated", function(p)
                table.insert(fired, p.unit_id)
            end, { source_id = "r1bspy" })
            onLoad(saved)
            assert.is_nil(State.units.S, "the unit is defeated by the sweep")
            assert.are.same({ "S" }, fired)
            assert_one_prompt("action_choose_action")
        end)

        -- R1-e: the flag must survive the load frame. An autosave inside the
        -- 5-frame window writes State as the load frame left it; had the load
        -- frame cleared the flag on a mid-defeat unit at HP > 0, the NEXT
        -- reload would find an ordinary living unit and never defeat it.
        it(
            "S3-R1e. an autosave inside the window, then a reload: the HP > 0 mid-defeat unit is still defeated",
            function()
                unit("T", "player2", { position = { 9, 1, 9 } })
                activation("T")
                State.players.player2.hand = { "Card A" }
                local doomed = unit("jinx_unit", "player1", {
                    card_name = "Masarin Deathsinger",
                    skills = { { name = "Jinx", level = 1 } },
                    health = 10,
                })
                Combat.process_defeat(doomed, nil, function() end)
                assert.are.equal("jinx_discard", pending_type())
                local saved = onSave()
                fresh_vm()
                local real_frames = _G.Wait.frames
                _G.Wait.frames = function() end -- the window: the frames block never runs
                onLoad(saved)
                local autosave = onSave()
                _G.Wait.frames = real_frames
                fresh_vm()
                onLoad(autosave)
                assert.is_nil(State.units.jinx_unit, "the defeat is finished on the second load")
                assert_one_prompt("action_choose_action")
            end
        )

        -- ---------------------------------------------------------------
        -- R2 (owner ruling D1): Entrap the Mind's restore is RE-ARMED
        -- ---------------------------------------------------------------
        -- The restore listeners are closures and die with the VM; the owner
        -- marker `_entrapped_true_owner` is State. round_trip() (a pristine
        -- bus) is what shows the loss -- reload() keeps the old listeners.
        local function entrap_fixture()
            unit("C", "player1", { card_name = "Thundersteps" })
            unit("E", "player2", { position = { 3, 1, 0 }, card_name = "Arcane Sentinel" })
            activation("C")
            assert.is_true(Legacies.resolve_entrap_the_mind("player1", "E"))
            assert.are.equal("player1", State.units.E.owner, "fixture: control flipped")
            Phases._drain_granted_actions(function()
                Phases._prompt_action({ queue = true })
            end)
            assert.are.equal("action_granted_ap_choose", pending_type(), "fixture: the controlled unit's prompt")
        end

        it("S3-R2a. a reload mid-control keeps control, and the activation's end still returns it", function()
            entrap_fixture()
            round_trip()
            assert_one_prompt("action_granted_ap_choose")
            assert.are.equal("player1", State.pending_decision.player_key, "the caster still drives E")
            assert.are.equal("player1", State.units.E.owner)
            State.pending_decision = nil
            Events.fire("on_activation_end", { unit_id = "C" })
            assert.are.equal("player2", State.units.E.owner, "control returns to the true owner")
            assert.is_nil(State.units.E._entrapped_true_owner)
        end)

        it(
            "S3-R2b. a reload after the controlled actions -> the caster's menu; ending the activation returns E",
            function()
                entrap_fixture()
                for _, ga in ipairs(State.current_activation.granted_actions) do
                    if ga.unit_id == "E" then
                        ga.consumed = true
                    end
                end
                State.pending_decision = nil
                Phases._prompt_action()
                assert.are.equal("action_choose_action", pending_type())
                round_trip()
                assert_one_prompt("action_choose_action")
                assert.are.equal("player1", State.pending_decision.player_key)
                assert.are.equal("player1", State.units.E.owner, "control lasts the activation")
                State.pending_decision = nil
                Events.fire("on_activation_end", { unit_id = "C" })
                assert.are.equal("player2", State.units.E.owner)
                assert.is_nil(State.units.E._entrapped_true_owner)
            end
        )

        it("S3-R2c. lethal damage to the controlled unit after a reload still ends control", function()
            entrap_fixture()
            round_trip()
            local entry = nil
            for _, ga in ipairs(State.current_activation.granted_actions) do
                if ga.unit_id == "E" then
                    entry = ga
                end
            end
            Events.fire("on_lethal_damage", { target_id = "E" })
            assert.are.equal("player2", State.units.E.owner)
            assert.are.equal(0, entry.ap_budget, "the controlled budget is zeroed")
        end)

        it("S3-R2d. the marker with no activation to hang control on -> control returns at load", function()
            entrap_fixture()
            local data = State.serialize()
            data.current_activation = nil
            data.flow = nil
            local saved = JSON.encode(data)
            fresh_vm()
            local lines = chat_spy()
            onLoad(saved)
            assert.are.equal("player2", State.units.E.owner)
            assert.is_nil(State.units.E._entrapped_true_owner)
            assert.is_not_nil(chat_has(lines, "returns to its owner (reload)"))
        end)

        -- R3: lens3's L3-Q10 -- the relic_claim `resume` (Q10) carried through
        -- capture -> JSON -> re-entry; dropping it restarts the claim order.
        it("S3-Q10. a real relic_claim mid-round round-trips to the same claimer", function()
            local stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 }
            State.units.u1 = {
                guid = "g1",
                card_name = "u1",
                owner = "player1",
                position = { 0, 1, 0 },
                health = 5,
                max_health = 5,
                conditions = {},
                attachments = {},
                stats = stats,
                skills = {},
            }
            State.units.u2 = {
                guid = "g2",
                card_name = "u2",
                owner = "player2",
                position = { 30, 1, 0 },
                health = 5,
                max_health = 5,
                conditions = {},
                attachments = {},
                stats = stats,
                skills = {},
            }
            State.husks.h1 = { position = { 0, 1, 0 }, active = true }
            State.husks.h2 = { position = { 30, 1, 0 }, active = true }
            State.current_phase = "end_phase"
            Endgame._claiming_round("player1", "player2", false, false, function() end)
            State.resolve_decision({ pass = true })
            assert.are.equal("relic_claim", pending_type())
            assert.are.equal("player2", State.pending_decision.player_key)
            round_trip()
            assert_one_prompt("relic_claim")
            assert.are.equal("player2", State.pending_decision.player_key)
            assert.are.same(
                { current = "player2", other = "player1", current_passed = false, other_passed = true },
                State.pending_decision.resume
            )
        end)

        -- R6 (owner ruling D2): the bid's settle (banish, initiative) runs
        -- BEFORE its 1.5 s reveal pause, and the pause is a Wait.time. A save
        -- in that gap is phase=refresh, nothing pending, the bid decided.
        it("S3-R6. a reload inside the bid reveal pause -> the phase advances; the bid is not replayed", function()
            State.current_phase = "refresh"
            State.initiative = "player1"
            State.players.player2.hand = { "Flame Strike" }
            Bridge.peek_bid_card = function(pk)
                return {
                    getGUID = function()
                        return pk .. "_bid"
                    end,
                }
            end
            _tts_mock.wait_time_defer(true)
            Bidding.start_initiative_bid(function()
                Phases.advance()
            end)
            assert.are.equal("initiative_bid_challenger", pending_type())
            State.resolve_decision("Flame Strike")
            assert.are.equal("initiative_bid_holder", pending_type())
            State.resolve_decision("forfeit")
            assert.is_nil(State.pending_decision, "fixture: inside the reveal pause")
            assert.are.equal(1, _tts_mock.wait_time_pending(), "fixture: the pause is parked")
            assert.are.equal("player2", State.initiative, "fixture: the bid is already settled")
            assert.is_true(State.players.player2.bid_card.banished, "fixture: the S27 stamp")
            local seen = raises_during(function()
                round_trip()
            end)
            for _, t in ipairs(seen) do
                assert.are_not.equal("initiative_bid_challenger", t, "the decided bid is not asked again")
            end
            assert.are_not.equal("refresh", State.current_phase, "the refresh is over")
            assert.are.equal("player2", State.initiative)
            assert.is_nil(Flow._bid_settled, "the latch is consumed with the record")
        end)

        -- R9: a throw anywhere above Flow in the 5-frame block (HUD, zones,
        -- labels, placement) must not strand the record: Flow still runs and
        -- consumes it, so later autosaves describe the live slot.
        it("S3-T1. a throw above Flow in the 5-frame block -> a red line; Flow still re-raises and consumes", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            activation("T")
            Phases._prompt_action()
            local saved = onSave()
            fresh_vm()
            Bridge.spawn_bid_zones = function()
                error("zones blew up")
            end
            local lines = chat_spy()
            onLoad(saved)
            local red = chat_has(lines, "zones blew up")
            assert.is_not_nil(red, "the throw is reported aloud")
            assert.are.same({ r = 1, g = 0.3, b = 0.3 }, red.color)
            assert_one_prompt("action_choose_action")
            assert.is_nil(Flow._record, "the record is consumed")
        end)

        it("S3-T1b. a throw from Placement's rehydrate -> a red line; Flow still re-raises and consumes", function()
            unit("T", "player1", { card_name = "Thundersteps" })
            activation("T")
            Phases._prompt_action()
            local saved = onSave()
            fresh_vm()
            Placement.rehydrate_after_reload = function()
                error("placement blew up")
            end
            local lines = chat_spy()
            onLoad(saved)
            local red = chat_has(lines, "placement blew up")
            assert.is_not_nil(red, "the throw is reported aloud")
            assert.are.same({ r = 1, g = 0.3, b = 0.3 }, red.color)
            assert_one_prompt("action_choose_action")
            assert.is_nil(Flow._record, "the record is consumed")
        end)

        -- S68 verifier gap R2e. Legacies.rehydrate_entrap_the_mind drops any
        -- restore a previous call armed before it re-arms (its `Events.off`
        -- first). A second settle in the same VM (E7's idempotence claim) must
        -- not leave two restores listening: the activation's end returns E ONCE.
        it("S3-R2e. a second Entrap rehydrate in one VM arms one restore: control returns once", function()
            entrap_fixture()
            round_trip()
            Flow.settle_logical()
            assert.are.equal("player1", State.units.E.owner, "fixture: still controlled after the second settle")
            State.pending_decision = nil
            local lines = chat_spy()
            Events.fire("on_activation_end", { unit_id = "C" })
            assert.are.equal("player2", State.units.E.owner)
            assert.are.equal(1, count_lines(lines, "returns to its owner"), "one restore, one line")
        end)

        -- S68 verifier gap R6d. load_record re-derives the bid latch from THIS
        -- save; it must not inherit one from an earlier load in the same VM.
        -- The first load is pre-start setup, which never reaches the 5-frame
        -- block (whose consume also clears the latch), so only load_record's
        -- own reset stands between a stale latch and the next load. Fixture
        -- note: the banished stamp in a pre-start save is constructed to
        -- reach that path; the claim is about the second load.
        it("S3-R6b. onLoad twice in one VM: the first load's bid latch does not skip the second's bid", function()
            State.current_phase = "setup"
            State.setup_started = false
            State.players.player2.bid_card = { card_name = "Flame Strike", banished = true }
            local saved_setup = onSave()
            State.players.player2.bid_card = nil
            State.current_phase = "refresh"
            State.initiative = "player1"
            Bidding.start_initiative_bid(function()
                Phases.advance()
            end)
            assert.are.equal("initiative_bid_challenger", pending_type(), "fixture: the bid is open")
            local saved_bid = onSave()
            fresh_vm()
            onLoad(saved_setup)
            local seen = raises_during(function()
                onLoad(saved_bid)
            end)
            assert.are.same({ "initiative_bid_challenger" }, seen, "the open bid is asked again")
            assert_one_prompt("initiative_bid_challenger")
            assert.are.equal("refresh", State.current_phase)
        end)
    end)
end)
