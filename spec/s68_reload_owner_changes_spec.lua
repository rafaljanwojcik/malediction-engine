-- S68 / D-21 (CA-G4, contract G36 when built) -- the four small OWNER changes
-- the mid-game reload recovery (`lua/flow.lua`) depends on.
-- Design: docs/architecture/reload_recovery_design.md, rulings in its section 12.
--
--   Q3  `State.end_of_activation_grants` rides `State.serialize` /
--       `State.deserialize` (it is game position -- Disembody's owed move --
--       not a prompt). An old save without the key keeps `{}`.
--   Q5  `Combat.process_defeat(unit_id, killer_id, on_complete, opts)` gains
--       `opts.reload_settle`: no `on_unit_defeated` fire, no `enemy_defeated`
--       window, no second `defeated_allies` entry -- everything else (mastery,
--       discard, removal, on_complete) unchanged. One example per suppressed
--       branch, plus the normal path pinned unchanged.
--   Q10 `relic_claim` publishes a TOP-LEVEL `resume` table so a reload can
--       re-enter `Endgame._claiming_round` at the same claimer.
--   Q1  the attack's `die_roll` context says it is one (`perform_attack`,
--       `free`) -- plain data a reload settle can read once `on_refused` (a
--       closure) has been stripped from the record.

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
require("main")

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
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    _tts_mock.restore()
end)

-- A real CARD_DB row (unit, basic, echo_cost 4) so the mastery number is the
-- card's own. Its CARD_DB skills (Clumsy, Overwatch, Pinpoint) are NOT
-- granted: add_test_unit takes the skill list from opts only.
local VICTIM_CARD = "Arcane Sentinel"
local VICTIM_MASTERY = 4

local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        max_health = opts.max_health or 20,
        health = opts.health or 20,
        stats = opts.stats or { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 },
        skills = opts.skills or {},
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Strict JSON-safety walk, the shape TTS's encoder enforces (contract G9):
---every table is either a DENSE array (keys 1..n) or a string-keyed object,
---never both; leaves are strings, finite numbers or booleans. Errors with the
---offending path. The spec mock's JSON.encode stringifies every table to "{}",
---so it cannot be the witness here.
local function assert_json_safe(v, path)
    path = path or "root"
    local t = type(v)
    if t == "string" or t == "boolean" then
        return
    end
    if t == "number" then
        assert(v == v and v ~= math.huge and v ~= -math.huge, path .. ": non-finite number")
        return
    end
    assert(t == "table", path .. ": not JSON-encodable (" .. t .. ")")
    local n, has_str, has_num = 0, false, false
    for k in pairs(v) do
        n = n + 1
        if type(k) == "string" then
            has_str = true
        elseif type(k) == "number" then
            has_num = true
        else
            error(path .. ": key of type " .. type(k))
        end
    end
    assert(not (has_str and has_num), path .. ": mixed array/object keys")
    if has_num then
        assert(#v == n, path .. ": sparse array")
    end
    for k, child in pairs(v) do
        assert_json_safe(child, path .. "." .. tostring(k))
    end
end

---Disembody's real entry shape (effects/spells_swift.lua, `graze_and_move`).
local function disembody_grant(uid)
    return { unit_id = uid, action = "move", no_retaliation = true, source = "Disembody" }
end

-- =========================================================
-- Q3: end_of_activation_grants survives save/load
-- =========================================================
describe("S68 Q3: State.end_of_activation_grants is serialized", function()
    it("a save/load round trip carries the grants", function()
        State.end_of_activation_grants = { disembody_grant("u7") }
        local saved = State.serialize()

        State.init()
        assert.are.same({}, State.end_of_activation_grants, "PRECONDITION: init empties the list")
        State.deserialize(saved)

        assert.are.same({ disembody_grant("u7") }, State.end_of_activation_grants)
    end)

    it("an OLD save without the key deserializes to {}", function()
        local saved = State.serialize()
        saved.end_of_activation_grants = nil

        State.init()
        State.deserialize(saved)

        assert.are.same({}, State.end_of_activation_grants)
    end)

    it("serialize() with a real Disembody entry is JSON-safe", function()
        State.end_of_activation_grants = { disembody_grant("u7"), disembody_grant("u9") }
        local saved = State.serialize()
        assert.is_table(saved.end_of_activation_grants)
        assert.are.equal(2, #saved.end_of_activation_grants)
        assert_json_safe(saved.end_of_activation_grants, "end_of_activation_grants")
    end)

    it("an empty list is JSON-safe too (the common case)", function()
        assert_json_safe(State.serialize().end_of_activation_grants, "end_of_activation_grants")
    end)

    it("no alias: a later mutation of live State does not rewrite the saved table or the undo snapshot", function()
        State.end_of_activation_grants = { disembody_grant("u7") }
        local saved = State.serialize()
        State.push_undo()

        State.end_of_activation_grants[1].unit_id = "MUTATED"
        table.insert(State.end_of_activation_grants, disembody_grant("u8"))

        assert.are.same({ disembody_grant("u7") }, saved.end_of_activation_grants)
        assert.are.same({ disembody_grant("u7") }, State.undo_snapshot.end_of_activation_grants)
    end)

    it("no alias on the way in: mutating State after deserialize leaves the loaded data intact", function()
        local data = State.serialize()
        data.end_of_activation_grants = { disembody_grant("u7") }
        State.deserialize(data)

        State.end_of_activation_grants[1].unit_id = "MUTATED"

        assert.are.equal("u7", data.end_of_activation_grants[1].unit_id)
    end)
end)

-- =========================================================
-- Q5: process_defeat's opts.reload_settle
-- =========================================================
describe("S68 Q5: Combat.process_defeat(..., { reload_settle = true })", function()
    local window_calls

    ---Wrap check_timing_window, recording each window name, then delegate.
    local function spy_windows()
        window_calls = {}
        local orig = SpellsSwift.check_timing_window
        SpellsSwift.check_timing_window = function(window, ctx, on_done)
            table.insert(window_calls, window)
            return orig(window, ctx, on_done)
        end
        return orig
    end

    local function count_window(name)
        local n = 0
        for _, w in ipairs(window_calls) do
            if w == name then
                n = n + 1
            end
        end
        return n
    end

    local function count_in(list, name)
        local n = 0
        for _, c in ipairs(list or {}) do
            if c == name then
                n = n + 1
            end
        end
        return n
    end

    ---An on_unit_defeated listener that records every unit it saw.
    local function spy_defeated()
        local seen = {}
        Events.on("on_unit_defeated", function(payload)
            table.insert(seen, payload.unit_id)
        end, { source_id = "s68_defeat_spy" })
        return seen
    end

    ---A victim at 0 HP, already past the first, interrupted pass of its
    ---defeat: the reload sweep clears `_defeating` before calling (flow.lua),
    ---so the fixture does not set it.
    local function zero_hp_victim()
        unit("V", "player2", { 0, 1, 2 }, { card_name = VICTIM_CARD, health = 0 })
        return "V"
    end

    local orig_window
    before_each(function()
        orig_window = spy_windows()
    end)
    after_each(function()
        SpellsSwift.check_timing_window = orig_window
    end)

    it("(a) a registered on_unit_defeated handler does NOT run under reload_settle", function()
        local seen = spy_defeated()
        local v = zero_hp_victim()

        Combat.process_defeat(v, nil, function() end, { reload_settle = true })

        assert.is_nil(State.units[v], "PRECONDITION: the defeat completed")
        assert.are.same({}, seen, "the defeat trigger is skipped (ruling 2)")
    end)

    it("(a') ... nor on the synchronous (no on_complete) path", function()
        local seen = spy_defeated()
        local v = zero_hp_victim()

        Combat.process_defeat(v, nil, nil, { reload_settle = true })

        assert.is_nil(State.units[v])
        assert.are.same({}, seen)
    end)

    it("(b) the enemy_defeated window is NOT checked under reload_settle", function()
        local v = zero_hp_victim()

        Combat.process_defeat(v, nil, function() end, { reload_settle = true })

        assert.is_nil(State.units[v], "PRECONDITION: the defeat completed")
        assert.are.equal(0, count_window("enemy_defeated"))
    end)

    it("(b') ... nor on the synchronous path", function()
        local v = zero_hp_victim()

        Combat.process_defeat(v, nil, nil, { reload_settle = true })

        assert.is_nil(State.units[v])
        assert.are.equal(0, count_window("enemy_defeated"))
    end)

    it("(c) a defeated_allies entry the interrupted pass wrote is not duplicated", function()
        unit("A", "player1", { 0, 1, 0 })
        local v = zero_hp_victim()
        State.current_activation = {
            unit_id = "A",
            ap = 2,
            defeated_allies = { { unit_id = v, card_name = VICTIM_CARD, owner = "player2" } },
        }

        Combat.process_defeat(v, nil, function() end, { reload_settle = true })

        assert.is_nil(State.units[v], "PRECONDITION: the defeat completed")
        assert.are.equal(1, #State.current_activation.defeated_allies)
        assert.are.equal(v, State.current_activation.defeated_allies[1].unit_id)
    end)

    it("(c') ... but a unit with no entry yet IS appended under reload_settle", function()
        unit("A", "player1", { 0, 1, 0 })
        local v = zero_hp_victim()
        State.current_activation = {
            unit_id = "A",
            ap = 2,
            defeated_allies = { { unit_id = "someone_else", card_name = "X", owner = "player2" } },
        }

        Combat.process_defeat(v, nil, function() end, { reload_settle = true })

        assert.are.equal(2, #State.current_activation.defeated_allies)
        assert.are.equal(v, State.current_activation.defeated_allies[2].unit_id)
    end)

    it("(d) the NORMAL path (opts nil) is unchanged: handler runs, window checked, append happens", function()
        local seen = spy_defeated()
        unit("A", "player1", { 0, 1, 0 })
        local v = zero_hp_victim()
        State.current_activation = { unit_id = "A", ap = 2, defeated_allies = {} }
        local done = 0

        Combat.process_defeat(v, nil, function()
            done = done + 1
        end)

        assert.is_nil(State.units[v])
        assert.are.same({ v }, seen, "on_unit_defeated fired")
        assert.are.equal(1, count_window("enemy_defeated"), "the window was checked")
        assert.are.equal(1, #State.current_activation.defeated_allies, "the append happened")
        assert.are.equal(1, done)
    end)

    it("(d') an explicit opts table without reload_settle behaves like nil", function()
        local seen = spy_defeated()
        local v = zero_hp_victim()

        Combat.process_defeat(v, nil, function() end, {})

        assert.are.same({ v }, seen)
        assert.are.equal(1, count_window("enemy_defeated"))
    end)

    it("(e) under reload_settle: removed, mastery paid to the opponent, card discarded, on_complete once", function()
        local v = zero_hp_victim()
        local p1_before = State.players.player1.mastery
        local p2_before = State.players.player2.mastery
        local done = 0

        Combat.process_defeat(v, nil, function()
            done = done + 1
        end, { reload_settle = true })

        assert.is_nil(State.units[v], "the unit is removed")
        assert.are.equal(p1_before + VICTIM_MASTERY, State.players.player1.mastery, "the opponent is paid")
        assert.are.equal(p2_before, State.players.player2.mastery, "the owner is not")
        assert.are.equal(1, count_in(State.players.player2.discard, VICTIM_CARD), "the card reached the discard")
        assert.are.equal(1, done, "on_complete fired exactly once")
    end)
end)

-- =========================================================
-- Q10: relic_claim publishes resume
-- =========================================================
describe("S68 Q10: relic_claim carries a top-level resume", function()
    local function claimable_board()
        State.units.u1 = {
            guid = "guid_u1",
            card_name = "u1",
            owner = "player1",
            position = { 0, 1, 0 },
            health = 5,
            max_health = 5,
            conditions = {},
            attachments = {},
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
            skills = {},
        }
        State.units.u2 = {
            guid = "guid_u2",
            card_name = "u2",
            owner = "player2",
            position = { 30, 1, 0 },
            health = 5,
            max_health = 5,
            conditions = {},
            attachments = {},
            stats = { acc = 3, pow = "3/1", rng = 0, spd = 4, def = 3, hp = 5 },
            skills = {},
        }
        -- One husk per seat, far apart: an enemy near a husk blocks its claim.
        State.husks.h1 = { position = { 0, 1, 0 }, active = true }
        State.husks.h2 = { position = { 30, 1, 0 }, active = true }
        State.current_phase = "end_phase"
    end

    it("the first raise publishes the four values", function()
        claimable_board()
        assert.is_true(#Endgame._find_valid_claims("player1") > 0, "PRECONDITION: p1 can claim")

        Endgame._claiming_round("player1", "player2", false, false, function() end)

        local d = State.pending_decision
        assert.are.equal("relic_claim", d and d.type)
        assert.are.same(
            { current = "player1", other = "player2", current_passed = false, other_passed = false },
            d.resume
        )
        assert.is_nil(d.context.resume, "a sibling of context, not inside it")
    end)

    it("nil passed-flags are written as false (plain booleans)", function()
        claimable_board()

        Endgame._claiming_round("player1", "player2", nil, nil, function() end)

        local d = State.pending_decision
        assert.are.equal(false, d.resume.current_passed)
        assert.are.equal(false, d.resume.other_passed)
    end)

    it("the re-raise after a pass publishes the swapped claimer and other_passed = true", function()
        claimable_board()
        assert.is_true(#Endgame._find_valid_claims("player2") > 0, "PRECONDITION: p2 can claim")
        Endgame._claiming_round("player1", "player2", false, false, function() end)

        State.resolve_decision({ pass = true })

        local d = State.pending_decision
        assert.are.equal("relic_claim", d and d.type)
        assert.are.equal("player2", d.player_key)
        assert.are.same(
            { current = "player2", other = "player1", current_passed = false, other_passed = true },
            d.resume
        )
    end)
end)

-- =========================================================
-- Q1 enabler: the attack die_roll says it is one
-- =========================================================
describe("S68 Q1: perform_attack's die_roll context carries perform_attack / free", function()
    local function engaged_pair()
        unit("ATK", "player1", { 0, 1, 0 })
        unit("E", "player2", { 0, 1, 2 })
        Engagement.update()
        local res = Actions.begin_activation("ATK")
        assert.is_true(res and res.valid or false, "fixture: the activation opens")
    end

    it("a paid attack: perform_attack == true, free == false", function()
        engaged_pair()
        assert.is_nil(Combat._die_override, "PRECONDITION: no die override")
        assert.is_nil(State._decision_auto_resolver, "PRECONDITION: no auto-resolver")

        Actions.perform_attack("ATK", "E", "melee", function() end)

        local d = State.pending_decision
        assert.are.equal("die_roll", d and d.type)
        assert.are.equal("attack", d.context.reason, "PRECONDITION: the attack's own roll")
        assert.are.equal(true, d.context.perform_attack)
        assert.are.equal(false, d.context.free)
    end)

    it("a free attack (opts.free): free == true", function()
        engaged_pair()

        Actions.perform_attack("ATK", "E", "melee", function() end, { free = true })

        local d = State.pending_decision
        assert.are.equal("die_roll", d and d.type)
        assert.are.equal(true, d.context.perform_attack)
        assert.are.equal(true, d.context.free)
    end)

    it("a non-attack die_roll (Combat.roll_die direct) does NOT carry the marker", function()
        Combat.roll_die("player1", function() end, { reason = "spell" })

        local d = State.pending_decision
        assert.are.equal("die_roll", d and d.type)
        assert.is_nil(d.context.perform_attack)
    end)
end)
