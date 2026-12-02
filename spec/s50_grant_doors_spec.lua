-- S50 Stage 1b -- the Stage 1 review's out-of-scope findings, closed in-session.
-- Adjudication: s50_stage1_adjudication.json verdicts 12-17 (V12-V17); V19 is in
-- spec/ui_spec.lua. Every example drives the REAL functions with the REAL
-- APSkills.DEFINITIONS entries; each refused input is chosen so ONLY the gate
-- under test can refuse it.
--
-- THE CONTRACT THESE EXAMPLES PIN (stable substrings, not whole sentences):
--
-- V12 -- both skill-target pickers (Phases._prompt_skill_target's
--   action_select_skill_target and Phases._prompt_granted_ap_skill_target's
--   action_granted_ap_skill_target) check a composed answer against the
--   prompt's OWN context before forwarding it:
--     every id (target_id, or each entry of targets) is a unit_id in
--     context.valid_targets                    -> reason "not a valid target"
--     #targets within [min_targets, max_targets] -> reason "wrong number of targets"
--     context.distinct and an id repeated      -> reason "repeats a target"
--   A refused answer prints ONE REFUSAL_AMBER line naming the skill and the
--   reason (through _bounded_reraise) and RE-RAISES THE SAME PICKER. Nothing is
--   spent. When the bound gives up:
--     normal picker  -> Phases._prompt_action() (like "cancel"; the activation
--                       continues; NO State.note_decision_gave_up)
--     granted picker -> the grant closes ONCE, exactly like "end_granted"
--                       (closed + skipped, continue() once; NO give-up signal).
--   Accepted shapes stay accepted: { target_id }, { targets = {one} } on a
--   single-select skill, repeats when distinct is false (Onslaught), and a
--   full distinct set (Sweep).
--
-- V13 -- a grant the FLOW closed is closed at the Actions door too. Every point
--   Phases._run_granted_ap_action closes a grant (end_granted, on_refused, the
--   bounded give-ups, step()'s terminal) also sets `entry.closed = true`, and
--   Actions.execute_granted_ap_action's grant scan skips closed entries exactly
--   as it skips consumed ones: with no other open grant the door refuses with
--   its existing "no granted AP action available" (before the debit); with a
--   second, open grant for the same unit it debits THAT one. `skipped` keeps
--   its drain-hiding meaning -- Entrap's async path sets it on an OPEN grant
--   and must still reach the door.
--
-- V14 -- the invalid-move branch of action_granted_ap_choose:
--   (1) its re-prompt must NOT reset the refusal streak (it neither counts nor
--       clears it), so refused answers interleaved with invalid moves still
--       count consecutively and terminate;
--   (2) a destination IDENTICAL (exact ==, all three coordinates) to the last
--       refused destination is a resubmission: ONE amber line containing
--       "resubmitted". Since S50 Stage 1b W7 it counts on its OWN run, not on
--       the shared streak (pairs of identical human drops, D,D,E,E,..., used
--       to forfeit the grant on the 8th); any other answer resets the run.
--       The first refusal of any destination stays the plain red
--       "Invalid granted move" re-prompt, uncounted -- a human's varied
--       misdrops never forfeit a paid grant.
--   Deterministic resubmitter of one bad destination: asked MAX + 2 times
--   (one plain refusal, then MAX resubmission re-prompts, then the close).
--
-- V15 -- an answer no branch of action_granted_ap_choose handles goes through
--   the same bounded refusal as V1/V11: ONE amber line containing
--   "no branch handles this answer" and the rendered answer, the prompt
--   re-raised, the grant open; at the bound the grant closes ONCE.
--
-- V16 -- attack_type must be nil (defaults to "melee"), "melee" or "ranged":
--   Actions door  -> callback({ valid = false, reason ~ "unknown attack type" })
--                    BEFORE the debit, grant untouched;
--   phases answer -> ONE amber line containing "unknown attack type", choose
--                    prompt re-raised, the door never reached.
--
-- V17 -- REVERTED by S50 Stage 1b W1. Its premise (the granted picker is
--   single-select) was false; Spirit Master now drives the shared two-target
--   accumulator (multi_target { max 2, min 2, distinct }) and is grantable.
--   Positive cover: spec/s50_engine_doors_spec.lua "S50 W1".
--
-- S50 Stage 1b fix round (adjudication s50_stage1b_adjudication.json):
-- W2 (1)(2) -- action_choose_action never forwards an answer's composed
--   `targets` to _action_skill / _action_spell: the skill or spell opens its
--   own validating picker.
-- W3 -- _skill_answer_refusal walks 1..#targets numerically and returns a
--   DENSE COPY: a nil anywhere (a holey array) is "not a valid target".
-- W4 -- the normal skill picker's give-up counts against action_choose_action;
--   a choose -> picker resubmitter ends with the give-up signal, not the
--   test-only depth cap.
-- W5 -- a destination with a NaN / +-inf coordinate is "not a position".
-- W6 / W9 (3) -- an attack answer must be a PAINTED (unit, attack_type) pair,
--   on action_granted_ap_choose, action_granted_attack_target and
--   action_granted_choose: refused before the door, counted. A door refusal of
--   a painted answer re-raises WITHOUT counting.
-- W7 -- see V14 (2).
-- W8 -- action_granted_move / action_granted_choose shape-check the
--   destination (no throw) and share V14's misdrop / resubmission rules; the
--   give-up declines once.
-- W18 / W19 -- covers: step()'s terminal `closed`, the V16 "ranged" term.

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

-- phases.lua's MAX_UNRECOGNISED_REPROMPTS.
local MAX_REPROMPTS = 3

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    if Spells and Spells.reset then
        Spells.reset()
    end
    if SpellsSwift and SpellsSwift.reset then
        SpellsSwift.reset()
    end
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg, color)
        table.insert(lines, { msg = tostring(msg), color = color })
    end
    return lines
end

local function lines_with(lines, needles)
    local found = {}
    for _, l in ipairs(lines) do
        local all = true
        for _, n in ipairs(needles) do
            if not string.find(l.msg, n, 1, true) then
                all = false
                break
            end
        end
        if all then
            table.insert(found, l)
        end
    end
    return found
end

local function is_amber(color)
    return type(color) == "table" and color.r == 1 and color.g == 0.7 and color.b == 0.4
end

local function amber_lines(lines)
    local found = {}
    for _, l in ipairs(lines) do
        if is_amber(l.color) then
            table.insert(found, l)
        end
    end
    return found
end

local MELEE_STATS = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 }
local RANGED_STATS = { acc = 5, pow = "4/2", rng = 8, spd = 4, def = 3, hp = 10 }
local FOE_STATS = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 0, hp = 20 }

---Open a player1 activation for `unit_id` (must already exist).
local function open_activation(unit_id)
    State.current_phase = "action"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local res = Actions.begin_activation(unit_id)
    assert.is_true(
        res and res.valid or false,
        "fixture: the activation must open (second-cast trap): " .. tostring(res and res.reason)
    )
end

---Seed a player1 caster activation and hand `ally_opts` an ap_action grant of
---`budget` inside current_activation.granted_actions (Stage 1's seed_grant).
---@return table entry, string ally_id
local function seed_grant(budget, ally_opts)
    State.add_test_unit({ unit_id = "s50_caster", card_name = "Caster", owner = "player1", position = { 0, 1, 10 } })
    ally_opts = ally_opts or {}
    ally_opts.unit_id = ally_opts.unit_id or "s50_ally"
    ally_opts.card_name = ally_opts.card_name or "Ally"
    ally_opts.owner = "player1"
    ally_opts.position = ally_opts.position or { 0, 1, 0 }
    local ally = State.add_test_unit(ally_opts)
    EffectRegistry.register_unit_skills(ally)
    open_activation("s50_caster")
    local entry = { unit_id = ally, action = "ap_action", ap_budget = budget }
    table.insert(State.current_activation.granted_actions, entry)
    return entry, ally
end

local function add_unit(id, owner, pos, extra)
    local opts = { unit_id = id, card_name = id, owner = owner, position = pos }
    for k, v in pairs(extra or {}) do
        opts[k] = v
    end
    return State.add_test_unit(opts)
end

local function add_foe(id, pos, stats)
    add_unit(id, "player2", pos, { health = 20, max_health = 20, stats = stats or FOE_STATS })
end

local function add_wounded(id, pos)
    add_unit(id, "player1", pos, { max_health = 8 })
    State.units[id].health = 2
end

---Run the Actions door once and return the single callback result.
local function run_door(ally, sub, params)
    local calls, result = 0, nil
    Actions.execute_granted_ap_action(ally, sub, params, function(r)
        calls = calls + 1
        result = r
    end)
    assert.are.equal(1, calls, "the door must call back exactly once")
    return result
end

local function assert_untouched(entry, budget)
    assert.are.equal(budget, entry.ap_budget, "AP was debited from the grant")
    assert.is_falsy(entry.consumed, "the grant was consumed")
end

-- =========================================================================
-- V12 -- the granted skill-target picker
-- =========================================================================

describe("S50 V12: action_granted_ap_skill_target checks the answer against its own prompt", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
    end)

    local function start(entry)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
    end

    ---Choose `skill_name` and land on its granted picker.
    local function open_picker(entry, skill_name)
        start(entry)
        State.resolve_decision({ action = "skill", skill_name = skill_name })
        local d = State.pending_decision
        assert.are.equal(
            "action_granted_ap_skill_target",
            d and d.type,
            "fixture: " .. skill_name .. " must open its granted picker"
        )
        return d
    end

    local function valid_ids(d)
        local ids = {}
        for _, t in ipairs(d.context.valid_targets) do
            ids[t.unit_id] = true
        end
        return ids
    end

    ---The answer was refused ON THE PICKER: one amber line naming both needles,
    ---the SAME picker re-raised, grant intact, nothing continued.
    local function assert_refused_on_picker(entry, budget, needles)
        local hits = lines_with(lines, needles)
        assert.are.equal(1, #hits, "expected ONE printed refusal naming " .. table.concat(needles, " + "))
        assert.is_true(is_amber(hits[1].color), "the refusal must use REFUSAL_AMBER")
        assert.are.equal(
            "action_granted_ap_skill_target",
            State.pending_decision and State.pending_decision.type,
            "a refused target answer must re-raise the SAME picker"
        )
        assert_untouched(entry, budget)
        assert.is_falsy(entry.skipped, "one refused answer must not close the grant")
        assert.are.equal(0, continues)
    end

    -- ------------------------- refused shapes -------------------------

    it("Heal: a target_id that is a real unit but NOT in valid_targets (an enemy 30in away)", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        add_foe("s50_far", { 30, 1, 0 })
        State.units["s50_far"].health = 5
        local d = open_picker(entry, "Heal")
        assert.is_nil(valid_ids(d)["s50_far"], "fixture: the far enemy must not be a valid Heal target")
        State.resolve_decision({ target_id = "s50_far" })
        assert.are.equal(5, State.units["s50_far"].health, "the composed answer healed an enemy 30in away")
        assert_refused_on_picker(entry, 2, { "Heal", "not a valid target" })
    end)

    it("Heal: a target_id naming no unit at all", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker(entry, "Heal")
        State.resolve_decision({ target_id = "nope" })
        assert_refused_on_picker(entry, 2, { "Heal", "not a valid target" })
    end)

    it("Heal: a targets ARRAY carrying an id not in valid_targets", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker(entry, "Heal")
        State.resolve_decision({ targets = { "nope" } })
        assert_refused_on_picker(entry, 2, { "Heal", "not a valid target" })
    end)

    it("Heal: two VALID targets on a single-select skill (count over max_targets)", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_w1", { 0, 1, 1.5 })
        add_wounded("s50_w2", { 1.5, 1, 0 })
        local d = open_picker(entry, "Heal")
        local ids = valid_ids(d)
        assert.is_true(
            ids["s50_w1"] and ids["s50_w2"] or false,
            "fixture: both must be valid, so only the count refuses"
        )
        assert.are.equal(1, d.context.max_targets)
        State.resolve_decision({ targets = { "s50_w1", "s50_w2" } })
        assert.are.equal(2, State.units["s50_w1"].health, "the over-count answer healed anyway")
        assert_refused_on_picker(entry, 2, { "Heal", "wrong number of targets" })
    end)

    local function seed_sweep_grant(skill)
        local entry = seed_grant(2, { skills = { { name = skill, level = 1 } }, stats = MELEE_STATS })
        add_foe("s50_fa", { 0.5, 1, 0 })
        add_foe("s50_fb", { -0.5, 1, 0 })
        Engagement.update()
        return entry
    end

    it("Sweep: ONE valid target under min_targets 2", function()
        local entry = seed_sweep_grant("Sweep")
        local d = open_picker(entry, "Sweep")
        assert.is_true(valid_ids(d)["s50_fa"] or false, "fixture: the target must be valid")
        assert.are.equal(2, d.context.min_targets)
        State.resolve_decision({ targets = { "s50_fa" } })
        assert_refused_on_picker(entry, 2, { "Sweep", "wrong number of targets" })
    end)

    it("Sweep: a distinct skill answered with the same valid target twice", function()
        local entry = seed_sweep_grant("Sweep")
        local d = open_picker(entry, "Sweep")
        assert.is_true(d.context.distinct)
        State.resolve_decision({ targets = { "s50_fa", "s50_fa" } })
        assert_refused_on_picker(entry, 2, { "Sweep", "repeats a target" })
    end)

    it("a deterministic resubmitter of a bad target hits the bound and the grant closes ONCE", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                return { action = "skill", skill_name = "Heal" }
            elseif d.type == "action_granted_ap_skill_target" then
                asked = asked + 1
                return { target_id = "nope" }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        assert.are.equal(1, continues, "the bound must close the grant exactly once")
        assert.are.equal(MAX_REPROMPTS + 1, asked, "asked once, re-raised MAX times, then closed")
        assert.is_true(entry.skipped)
        assert.is_true(entry.closed)
        assert_untouched(entry, 2)
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "the flow continues: no give-up signal")
        assert.are.equal(MAX_REPROMPTS, #lines_with(lines, { "Heal", "not a valid target" }))
    end)

    it("Heal: a targets field that is not a table is refused, not indexed (no throw)", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker(entry, "Heal")
        State.resolve_decision({ targets = 5 })
        assert_refused_on_picker(entry, 2, { "Heal", "not a valid target" })
    end)

    it("a FRESH picker raise starts the streak over (the raise notes itself)", function()
        -- MAX refusals, cancel back to the choose prompt, re-open the picker:
        -- one more refusal must re-prompt, not inherit the old streak and close.
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker(entry, "Heal")
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ target_id = "nope" })
        end
        assert.are.equal("action_granted_ap_skill_target", State.pending_decision and State.pending_decision.type)
        State.resolve_decision("cancel")
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ action = "skill", skill_name = "Heal" })
        State.resolve_decision({ target_id = "nope" })
        assert.are.equal(
            "action_granted_ap_skill_target",
            State.pending_decision and State.pending_decision.type,
            "the fresh picker inherited the old streak"
        )
        assert.is_falsy(entry.closed)
        assert.are.equal(0, continues)
    end)

    -- ------------------------- accepted shapes (pins) -------------------------

    it("(pin) Heal { target_id } on a valid ally resolves and consumes", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker(entry, "Heal")
        State.resolve_decision({ target_id = "s50_wounded" })
        assert.is_true(State.units["s50_wounded"].health > 2)
        assert.is_true(entry.consumed)
        assert.are.equal(1, continues)
        assert.are.equal(0, #amber_lines(lines))
    end)

    it("(pin) Heal { targets = { one valid id } } (array shape on a single-select skill) resolves", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker(entry, "Heal")
        State.resolve_decision({ targets = { "s50_wounded" } })
        assert.is_true(State.units["s50_wounded"].health > 2)
        assert.is_true(entry.consumed)
        assert.are.equal(1, continues)
    end)

    it("(pin) Sweep { two distinct valid targets } resolves both attacks", function()
        Combat._die_override = 20
        Combat._die_override_persist = true
        local entry = seed_sweep_grant("Sweep")
        open_picker(entry, "Sweep")
        State.resolve_decision({ targets = { "s50_fa", "s50_fb" } })
        assert.is_true(State.units["s50_fa"].health < 20)
        assert.is_true(State.units["s50_fb"].health < 20)
        assert.is_true(entry.consumed)
        assert.are.equal(0, #amber_lines(lines))
    end)

    it("(pin) Onslaught repeats one valid target (distinct = false): accepted", function()
        Combat._die_override = 20
        Combat._die_override_persist = true
        local entry = seed_sweep_grant("Onslaught")
        local d = open_picker(entry, "Onslaught")
        assert.is_false(d.context.distinct, "fixture drift: Onslaught allows repeats")
        State.resolve_decision({ targets = { "s50_fa", "s50_fa" } })
        assert.is_true(State.units["s50_fa"].health < 20)
        assert.is_true(entry.consumed)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- V12 -- the normal skill-target picker
-- =========================================================================

describe("S50 V12: action_select_skill_target checks the answer against its own prompt", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
    end)

    local function seed_active(skill, stats)
        add_unit("s50_user", "player1", { 0, 1, 0 }, { skills = { { name = skill, level = 1 } }, stats = stats })
        EffectRegistry.register_unit_skills("s50_user")
        open_activation("s50_user")
        assert.are.equal(2, State.current_activation.ap, "fixture: a fresh activation has 2 AP")
    end

    local function open_picker(skill)
        Phases._action_skill("s50_user", skill)
        local d = State.pending_decision
        assert.are.equal("action_select_skill_target", d and d.type, "fixture: " .. skill .. " must open its picker")
        return d
    end

    local function assert_refused_on_picker(needles)
        local hits = lines_with(lines, needles)
        assert.are.equal(1, #hits, "expected ONE printed refusal naming " .. table.concat(needles, " + "))
        assert.is_true(is_amber(hits[1].color), "the refusal must use REFUSAL_AMBER")
        assert.are.equal(
            "action_select_skill_target",
            State.pending_decision and State.pending_decision.type,
            "a refused target answer must re-raise the SAME picker"
        )
        assert.are.equal(2, State.current_activation.ap, "the refused answer spent AP")
    end

    it("Heal: an enemy 30in away (a real unit, not in valid_targets)", function()
        seed_active("Heal")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        add_foe("s50_far", { 30, 1, 0 })
        State.units["s50_far"].health = 5
        open_picker("Heal")
        State.resolve_decision({ target_id = "s50_far" })
        assert.are.equal(5, State.units["s50_far"].health, "the composed answer healed an enemy 30in away")
        assert_refused_on_picker({ "Heal", "not a valid target" })
    end)

    it("Heal: a target id naming no unit", function()
        seed_active("Heal")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker("Heal")
        State.resolve_decision({ targets = { "nope" } })
        assert_refused_on_picker({ "Heal", "not a valid target" })
    end)

    it("Heal: two valid targets on a single-select skill", function()
        seed_active("Heal")
        add_wounded("s50_w1", { 0, 1, 1.5 })
        add_wounded("s50_w2", { 1.5, 1, 0 })
        open_picker("Heal")
        State.resolve_decision({ targets = { "s50_w1", "s50_w2" } })
        assert.are.equal(2, State.units["s50_w1"].health)
        assert_refused_on_picker({ "Heal", "wrong number of targets" })
    end)

    it("Sweep: the same valid target twice on a distinct skill", function()
        seed_active("Sweep", MELEE_STATS)
        add_foe("s50_fa", { 0.5, 1, 0 })
        add_foe("s50_fb", { -0.5, 1, 0 })
        Engagement.update()
        open_picker("Sweep")
        State.resolve_decision({ targets = { "s50_fa", "s50_fa" } })
        assert_refused_on_picker({ "Sweep", "repeats a target" })
    end)

    it("a deterministic resubmitter hits the bound and lands back on the action prompt", function()
        seed_active("Heal")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_select_skill_target" then
                asked = asked + 1
                -- Spec correction (S50 Stage 1b implementer): with the hook
                -- installed, the give-up's _prompt_action raise would ALSO be
                -- resolved inline (answer nil), driving action_choose_action's
                -- own unrecognised-answer bound and its give-up signal -- so
                -- the prompt could never be observed pending. Uninstall on the
                -- answer that MUST trigger the give-up: a picker that re-raised
                -- once more would then sit pending instead, and fail below.
                if asked == MAX_REPROMPTS + 1 then
                    State._decision_auto_resolver = nil
                end
                return { target_id = "nope" }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        Phases._action_skill("s50_user", "Heal")
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.are.equal(
            "action_choose_action",
            State.pending_decision and State.pending_decision.type,
            "the give-up returns to the action prompt, like cancel"
        )
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(
            gave_up_before,
            State._decision_gave_up_count or 0,
            "the activation continues: no give-up signal"
        )
        assert.are.equal(MAX_REPROMPTS, #lines_with(lines, { "Heal", "not a valid target" }))
    end)

    it("a FRESH picker raise starts the streak over (the raise notes itself)", function()
        seed_active("Heal")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker("Heal")
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ target_id = "nope" })
        end
        assert.are.equal("action_select_skill_target", State.pending_decision and State.pending_decision.type)
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        open_picker("Heal")
        State.resolve_decision({ target_id = "nope" })
        assert.are.equal(
            "action_select_skill_target",
            State.pending_decision and State.pending_decision.type,
            "the fresh picker inherited the old streak"
        )
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("(pin) Heal { target_id } on a valid ally resolves and spends 1 AP", function()
        seed_active("Heal")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_picker("Heal")
        State.resolve_decision({ target_id = "s50_wounded" })
        assert.is_true(State.units["s50_wounded"].health > 2)
        assert.are.equal(1, State.current_activation.ap)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- V13 -- a grant the flow closed is closed at the Actions door
-- =========================================================================

describe("S50 V13: Actions.execute_granted_ap_action refuses a grant the flow closed", function()
    local continues

    before_each(function()
        reset_all()
        capture_prints()
        continues = 0
    end)

    local function start(entry)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
    end

    ---The door, called directly after the flow closed `entry`, refuses before
    ---the debit and moves nothing.
    local function assert_door_refuses(entry, ally)
        local before = State.units[ally].position
        local r = run_door(ally, "move", { destination = { 2, 1, 0 } })
        assert.is_false(r.valid, "the door spent a grant the flow had closed")
        assert.is_truthy(string.find(r.reason or "", "no granted AP action", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
        assert.are.equal(before, State.units[ally].position, "the closed grant moved the unit")
    end

    it("closed by end_granted", function()
        local entry, ally = seed_grant(2)
        start(entry)
        State.resolve_decision("end_granted")
        assert.are.equal(1, continues, "fixture: end_granted closes the grant")
        assert.is_true(entry.closed, "end_granted must mark the grant closed")
        assert_door_refuses(entry, ally)
    end)

    it("closed by on_refused (the choose prompt could not be rendered)", function()
        local entry, ally = seed_grant(2)
        State._on_pending_decision = function(d)
            if d.type == "action_granted_ap_choose" then
                error("render refused")
            end
        end
        start(entry)
        State._on_pending_decision = nil
        assert.are.equal(1, continues, "fixture: on_refused closes the grant")
        assert_door_refuses(entry, ally)
    end)

    it("closed by the bounded refusal's give-up (a refused skill resubmitted)", function()
        local entry, ally = seed_grant(2, { skills = { { name = "Teleport", level = 1 } } })
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                return { action = "skill", skill_name = "Teleport" }
            end
            return nil
        end
        start(entry)
        State._decision_auto_resolver = nil
        assert.are.equal(1, continues, "fixture: the bound closes the grant")
        assert_door_refuses(entry, ally)
    end)

    it("closed by an unrecognised answer's give-up", function()
        local entry, ally = seed_grant(2)
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                return { action = "Skill", skill_name = "Heal" }
            end
            return nil
        end
        start(entry)
        State._decision_auto_resolver = nil
        assert.are.equal(1, continues, "fixture: the unrecognised answer closes the grant")
        assert_door_refuses(entry, ally)
    end)

    it("skips a closed grant and debits the unit's next OPEN grant", function()
        local entry1, ally = seed_grant(2)
        start(entry1)
        State.resolve_decision("end_granted")
        local entry2 = { unit_id = ally, action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry2)
        local r = run_door(ally, "move", { destination = { 2, 1, 0 } })
        assert.is_true(r.valid, tostring(r.reason))
        assert_untouched(entry1, 2)
        assert.is_true(entry2.consumed, "the open grant was not the one spent")
    end)

    it("(pin) Entrap's async path: an OPEN grant marked skipped is still driven through the door", function()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_enemy", "player2", { 0, 1, 0 })
        open_activation("s50_caster")
        local done = 0
        local started = Legacies.resolve_entrap_the_mind("player1", "s50_enemy", function()
            done = done + 1
        end)
        assert.is_true(started, "fixture: Entrap must start")
        local entry
        for _, ga in ipairs(State.current_activation.granted_actions) do
            if ga.unit_id == "s50_enemy" then
                entry = ga
            end
        end
        assert.is_true(entry.skipped, "fixture: Entrap hides its entry from the drain")
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.are.equal(1, entry.ap_budget, "Entrap's open grant must still reach the door")
        -- S86: Entrap is a 2 AP budget; the second 1 AP move spends it.
        assert.are.equal(0, done, "1 AP left: control stays with the caster")
        State.resolve_decision({ destination = { 3, 1, 0 } })
        assert.is_true(entry.consumed)
        assert.are.equal(3, State.units["s50_enemy"].position[1])
        assert.are.equal(1, done)
        assert.are.equal("player2", State.units["s50_enemy"].owner, "control returns to the owner")
    end)
end)

-- =========================================================================
-- V14 -- the invalid-move re-prompt and the refusal bound
-- =========================================================================

describe("S50 V14: invalid granted moves and the refusal bound", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
    end)

    -- Each is a well-formed position the ally (SPD 4, at the origin) cannot
    -- reach: "exceeds speed", far past clamp_to_speed's tolerance.
    local FAR = {
        { 20, 1, 0 },
        { 0, 1, 20 },
        { -20, 1, 0 },
        { 0, 1, -20 },
        { 15, 1, 15 },
        { -15, 1, 15 },
        { 15, 1, -15 },
        { -15, 1, -15 },
    }

    it("(pin) a human's 8 varied misdrops never forfeit the grant; the next good drop moves", function()
        local entry, ally = seed_grant(2)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        for i, dest in ipairs(FAR) do
            State.resolve_decision({ destination = dest })
            assert.are.equal(
                "action_granted_ap_choose",
                State.pending_decision and State.pending_decision.type,
                "misdrop #" .. i .. " did not re-prompt"
            )
            assert.is_falsy(entry.skipped, "misdrop #" .. i .. " closed the grant")
        end
        assert.are.equal(#FAR, #lines_with(lines, { "Invalid granted move" }))
        assert.are.equal(0, #amber_lines(lines), "a varied misdrop must never count as a bounded refusal")
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.are.equal(2, State.units[ally].position[1])
        assert.is_true(entry.consumed)
        assert.are.equal(1, continues)
    end)

    it("(pin) misdrops that differ from the last in only ONE coordinate are each a fresh misdrop", function()
        -- Per-term cover for the resubmission equality: consecutive drops
        -- differ in z, then x, then y only, so dropping ANY one coordinate
        -- term from the comparison makes one of them a "resubmission".
        local entry = seed_grant(2)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        local ONE_OFF = { { 20, 1, 0 }, { 20, 1, 0.5 }, { 20.5, 1, 0.5 }, { 20.5, 1.5, 0.5 } }
        for i, dest in ipairs(ONE_OFF) do
            State.resolve_decision({ destination = dest })
            assert.are.equal(
                "action_granted_ap_choose",
                State.pending_decision and State.pending_decision.type,
                "drop #" .. i .. " did not re-prompt"
            )
        end
        assert.are.equal(#ONE_OFF, #lines_with(lines, { "Invalid granted move" }))
        assert.are.equal(0, #amber_lines(lines), "a drop differing in one coordinate was read as a resubmission")
        assert.is_falsy(entry.skipped)
        assert_untouched(entry, 2)
        assert.are.equal(0, continues)
    end)

    it("(1) refused skills interleaved with VARIED invalid moves still terminate", function()
        local entry = seed_grant(2, { skills = { { name = "Teleport", level = 1 } } })
        local asked = 0
        local far_i = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                asked = asked + 1
                if asked % 2 == 1 then
                    return { action = "skill", skill_name = "Teleport" }
                end
                -- Cycled, so the sender never runs out of moves: an exhausted
                -- list would answer { destination = nil } and terminate
                -- through the unrecognised branch instead of the bound.
                far_i = far_i % #FAR + 1
                return { destination = FAR[far_i] }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "stopped by the depth cap, not the bound")
        assert.are.equal(1, continues, "the bound must close the grant exactly once")
        -- skill (1), move, skill (2), move, skill (3), move, skill (4: give up).
        assert.are.equal(2 * MAX_REPROMPTS + 1, asked)
        assert.is_true(entry.skipped)
        assert_untouched(entry, 2)
    end)

    it("(2) a deterministic resubmitter of ONE refused destination terminates and closes ONCE", function()
        local entry = seed_grant(2)
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                asked = asked + 1
                return { destination = { 20, 1, 0 } }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "stopped by the depth cap, not the bound")
        assert.are.equal(1, continues, "the bound must close the grant exactly once")
        -- One plain refusal, then MAX bounded re-prompts, then the close.
        assert.are.equal(MAX_REPROMPTS + 2, asked)
        assert.are.equal(MAX_REPROMPTS, #lines_with(lines, { "destination", "resubmitted" }))
        for _, l in ipairs(lines_with(lines, { "resubmitted" })) do
            assert.is_true(is_amber(l.color))
        end
        assert.is_true(entry.skipped)
        assert.is_true(entry.closed)
        assert_untouched(entry, 2)
    end)

    it("(1)+(2) the adjudicator's probe: a refused skill alternating with ONE refused destination", function()
        local entry = seed_grant(2, { skills = { { name = "Teleport", level = 1 } } })
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                asked = asked + 1
                if asked % 2 == 1 then
                    return { action = "skill", skill_name = "Teleport" }
                end
                return { destination = { 20, 1, 0 } }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "stopped by the depth cap, not the bound")
        assert.are.equal(1, continues)
        assert.is_true(asked <= 2 * MAX_REPROMPTS + 1, "asked " .. asked .. " times")
        assert_untouched(entry, 2)
    end)
end)

-- =========================================================================
-- V15 -- an unrecognised choose answer is a bounded refusal, not a forfeit
-- =========================================================================

describe("S50 V15: an unrecognised answer to action_granted_ap_choose", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
    end)

    local function start(entry)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
    end

    local UNRECOGNISED = {
        { "wrong-case action 'Skill'", { action = "Skill", skill_name = "Heal" }, "action=Skill" },
        { "a move with no destination", { action = "move" }, "action=move" },
        { "a bare string", "attack", "attack" },
    }
    for _, case in ipairs(UNRECOGNISED) do
        it(case[1] .. " prints the amber beacon naming it and re-prompts; the grant stays open", function()
            local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
            start(entry)
            State.resolve_decision(case[2])
            local hits = lines_with(lines, { "no branch handles this answer", case[3] })
            assert.are.equal(1, #hits, "expected ONE beacon naming the answer")
            assert.is_true(is_amber(hits[1].color))
            assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
            assert.is_falsy(entry.skipped, "the paid grant was forfeited by one unrecognised answer")
            assert_untouched(entry, 2)
            assert.are.equal(0, continues)
        end)
    end

    it("a resubmitter hits the bound and the grant closes ONCE, without a give-up signal", function()
        local entry = seed_grant(2)
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                asked = asked + 1
                return { action = "Skill", skill_name = "Heal" }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        start(entry)
        assert.are.equal(1, continues)
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.is_true(entry.skipped)
        assert.is_true(entry.closed)
        assert_untouched(entry, 2)
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0)
    end)

    it("(pin) end_granted still closes at once, with no beacon", function()
        local entry = seed_grant(2)
        start(entry)
        State.resolve_decision("end_granted")
        assert.are.equal(1, continues)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- V16 -- attack_type is validated
-- =========================================================================

describe("S50 V16: attack_type must be melee or ranged", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
        Combat._die_override = 20
    end)

    ---A RANGED-capable ally with a foe 3in away in the open: a bogus
    ---attack_type that falls through to the ranged path VALIDATES there, so
    ---only the new attack_type gate can refuse it.
    local function seed_ranged()
        local entry, ally = seed_grant(2, { stats = RANGED_STATS })
        add_foe("s50_foe", { 3, 1, 0 })
        Engagement.update()
        return entry, ally
    end

    it("the door refuses a bogus attack_type BEFORE the debit", function()
        local entry, ally = seed_ranged()
        local r = run_door(ally, "attack", { target_id = "s50_foe", attack_type = "bogus" })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "unknown attack type", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
        assert.are.equal(20, State.units["s50_foe"].health)
    end)

    it("the door refuses a wrong-case 'Melee'", function()
        local entry, ally = seed_ranged()
        local r = run_door(ally, "attack", { target_id = "s50_foe", attack_type = "Melee" })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "unknown attack type", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
    end)

    it("the choose prompt refuses a bogus attack_type with the amber line and re-prompts", function()
        local entry = seed_ranged()
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        State.resolve_decision({ target_id = "s50_foe", attack_type = "bogus" })
        local hits = lines_with(lines, { "unknown attack type" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        assert.are.equal(20, State.units["s50_foe"].health)
        assert_untouched(entry, 2)
        assert.are.equal(0, continues)
    end)

    it("(pin) the door's ranged attack still resolves", function()
        local entry, ally = seed_ranged()
        local r = run_door(ally, "attack", { target_id = "s50_foe", attack_type = "ranged" })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(entry.consumed)
    end)

    it("(pin) a nil attack_type still defaults to melee, at the door and on the answer", function()
        local entry, ally = seed_grant(2, { stats = MELEE_STATS })
        add_foe("s50_foe", { 0.5, 1, 0 })
        Engagement.update()
        local r = run_door(ally, "attack", { target_id = "s50_foe" })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(entry.consumed)

        local entry2 = { unit_id = ally, action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, entry2)
        Phases._run_granted_ap_action(entry2, function()
            continues = continues + 1
        end)
        State.resolve_decision({ target_id = "s50_foe" })
        assert.is_true(entry2.consumed)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- V17 -- REVERTED by S50 Stage 1b W1: Spirit Master is a normal two-target skill
-- =========================================================================
--
-- V17 excluded Spirit Master from grants on the premise that the granted picker
-- is single-select. That premise was false: both skill pickers drive the shared
-- multi-target accumulator, and W1 gave Spirit Master `multi_target`
-- { max = 2, min = 2, distinct = true }. The positive cover (normal picker,
-- granted picker budget 2 -> 1, the Actions door executing a legal pair, the
-- caster never its own proxy) lives in spec/s50_engine_doors_spec.lua
-- "S50 W1". What stays here is the grant contract: offered, not refused.

describe("S50 V17 (reverted by W1): Spirit Master is grantable", function()
    before_each(function()
        reset_all()
        capture_prints()
    end)

    it("APSkills.grant_refusal no longer refuses it, and it declares the two-target accumulator", function()
        local def = APSkills.DEFINITIONS["Spirit Master"]
        assert.are.equal("spirit_ally_and_enemy", def.target_filter, "fixture drift")
        assert.are.same({ max = 2, min = 2, distinct = true }, def.multi_target)
        assert.is_nil(APSkills.grant_refusal(def, 2))
        assert.is_nil(APSkills.grant_refusal(def, 1))
    end)
end)

-- =========================================================================
-- W2 (1)(2) -- the choose prompt never forwards composed targets
-- =========================================================================

describe("S50 W2: action_choose_action never forwards an answer's composed targets", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
    end)

    local function open_choose(skill)
        add_unit("s50_user", "player1", { 0, 1, 0 }, { skills = { { name = skill, level = 1 } } })
        EffectRegistry.register_unit_skills("s50_user")
        open_activation("s50_user")
        Phases._prompt_action()
        assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
    end

    it("a composed Heal on an enemy 30in away opens Heal's OWN picker: nobody healed, AP intact", function()
        open_choose("Heal")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        add_foe("s50_far", { 30, 1, 0 })
        State.units["s50_far"].health = 5
        State.resolve_decision({ action = "skill", skill_name = "Heal", targets = { "s50_far" } })
        assert.are.equal(5, State.units["s50_far"].health, "the composed answer healed an enemy 30in away")
        assert.are.equal(2, State.current_activation.ap, "the composed answer spent AP")
        assert.are.equal(
            "action_select_skill_target",
            State.pending_decision and State.pending_decision.type,
            "the skill must open its own validating picker"
        )
    end)

    it("a spell answer's composed targets are not forwarded to _action_spell", function()
        open_choose("Heal")
        local real = Phases._action_spell
        local got = {}
        Phases._action_spell = function(pk, card_name, targets)
            got = { called = true, pk = pk, card_name = card_name, targets = targets }
        end
        finally(function()
            Phases._action_spell = real
        end)
        State.resolve_decision({ action = "spell", card_name = "Any Spell", targets = { "s50_user" } })
        assert.is_true(got.called, "fixture: the spell branch must dispatch")
        assert.are.equal("Any Spell", got.card_name)
        assert.is_nil(got.targets, "the choose prompt forwarded a composed spell target list")
    end)

    it("(pin) a seat's plain skill answer still opens the picker and a painted click resolves", function()
        open_choose("Heal")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        State.resolve_decision({ action = "skill", skill_name = "Heal" })
        assert.are.equal("action_select_skill_target", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ target_id = "s50_wounded" })
        assert.is_true(State.units["s50_wounded"].health > 2)
        assert.are.equal(1, State.current_activation.ap)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- W3 -- a holey targets array is refused, never half-checked
-- =========================================================================

describe("S50 W3: _skill_answer_refusal refuses a holey targets array", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    ---{ nil, id }: `#` is 2 under this Lua, ipairs stops at index 1 -- the two
    ---disagree, which is the whole defect. The id is VALID, so only the hole
    ---can refuse the answer.
    local function holey(id)
        local t = { nil, id }
        assert.are.equal(2, #t, "fixture: this Lua's # must see past the hole, or the example tests nothing")
        return t
    end

    it("the normal Onslaught picker: refused, AP intact, ONE amber line, same picker re-raised", function()
        add_unit("s50_user", "player1", { 0, 1, 0 }, {
            skills = { { name = "Onslaught", level = 1 } },
            stats = MELEE_STATS,
        })
        EffectRegistry.register_unit_skills("s50_user")
        add_foe("s50_fa", { 0.5, 1, 0 })
        Engagement.update()
        open_activation("s50_user")
        Phases._action_skill("s50_user", "Onslaught")
        assert.are.equal("action_select_skill_target", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ targets = holey("s50_fa") })
        assert.are.equal(2, State.current_activation.ap, "the holey answer spent AP")
        assert.are.equal(20, State.units["s50_fa"].health)
        local hits = lines_with(lines, { "Onslaught", "not a valid target" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        assert.are.equal("action_select_skill_target", State.pending_decision and State.pending_decision.type)
    end)

    it("the granted Onslaught picker: refused, the grant untouched, same picker re-raised", function()
        local entry = seed_grant(2, { skills = { { name = "Onslaught", level = 1 } }, stats = MELEE_STATS })
        add_foe("s50_fa", { 0.5, 1, 0 })
        Engagement.update()
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        State.resolve_decision({ action = "skill", skill_name = "Onslaught" })
        assert.are.equal("action_granted_ap_skill_target", State.pending_decision and State.pending_decision.type)
        State.resolve_decision({ targets = holey("s50_fa") })
        assert_untouched(entry, 2)
        assert.are.equal(20, State.units["s50_fa"].health)
        assert.are.equal(1, #lines_with(lines, { "Onslaught", "not a valid target" }))
        assert.are.equal("action_granted_ap_skill_target", State.pending_decision and State.pending_decision.type)
        assert.are.equal(0, continues)
    end)

    it("the Actions door (W2 (3), same check) refuses a holey array before the debit", function()
        local entry, ally = seed_grant(2, { skills = { { name = "Onslaught", level = 1 } }, stats = MELEE_STATS })
        add_foe("s50_fa", { 0.5, 1, 0 })
        Engagement.update()
        local r = run_door(ally, "skill", { skill_name = "Onslaught", targets = holey("s50_fa") })
        assert.is_false(r.valid, "the door executed a holey answer")
        assert.is_truthy(string.find(r.reason or "", "not a valid target", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
        assert.are.equal(20, State.units["s50_fa"].health)
    end)

    it("returns a DENSE COPY, never the answer's own table", function()
        local raw = { "a", "b" }
        local picked, why = Phases._skill_answer_refusal(
            { valid_targets = { { unit_id = "a" }, { unit_id = "b" } }, max_targets = 2, min_targets = 2 },
            { targets = raw }
        )
        assert.is_nil(why)
        assert.are.same({ "a", "b" }, picked)
        assert.are_not.equal(raw, picked, "the raw answer table was forwarded")
    end)
end)

-- =========================================================================
-- W4 -- the normal skill picker's give-up joins the choose prompt's bound
-- =========================================================================

describe("S50 W4: a choose -> picker resubmitter terminates on the choose prompt's bound", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
    end)

    it("re-choosing Heal and answering a bad target every time ends in a give-up, not the depth cap", function()
        add_unit("s50_user", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 1 } } })
        EffectRegistry.register_unit_skills("s50_user")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_activation("s50_user")
        local chose, picked = 0, 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_choose_action" then
                chose = chose + 1
                return { action = "skill", skill_name = "Heal" }
            elseif d.type == "action_select_skill_target" then
                picked = picked + 1
                return { target_id = "nope" }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        Phases._prompt_action()
        State._decision_auto_resolver = nil
        assert.are.equal(gave_up_before + 1, State._decision_gave_up_count or 0, "exactly one give-up signal")
        assert.are.equal("action_choose_action", State._decision_gave_up)
        assert.are_not.equal("auto_resolve_depth", State._decision_gave_up_reason, "stopped by the depth cap")
        assert.are.equal(MAX_REPROMPTS + 1, chose)
        assert.are.equal((MAX_REPROMPTS + 1) * (MAX_REPROMPTS + 1), picked)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(1, #lines_with(lines, { "action_choose_action", "giving up" }))
    end)

    it("(pin) a resolved action after a picker give-up starts the choose count over", function()
        -- Three picker give-ups, then a real Heal: the next give-up must
        -- re-prompt (count 1), not inherit the old streak and signal.
        add_unit("s50_user", "player1", { 0, 1, 0 }, { skills = { { name = "Heal", level = 1 } } })
        EffectRegistry.register_unit_skills("s50_user")
        add_wounded("s50_wounded", { 0, 1, 1.5 })
        open_activation("s50_user")
        Phases._prompt_action()
        local function one_give_up()
            State.resolve_decision({ action = "skill", skill_name = "Heal" })
            for _ = 1, MAX_REPROMPTS + 1 do
                State.resolve_decision({ target_id = "nope" })
            end
            assert.are.equal("action_choose_action", State.pending_decision and State.pending_decision.type)
        end
        for _ = 1, MAX_REPROMPTS do
            one_give_up()
        end
        State.resolve_decision({ action = "skill", skill_name = "Heal" })
        State.resolve_decision({ target_id = "s50_wounded" })
        assert.are.equal(1, State.current_activation.ap, "fixture: the real Heal resolved")
        local gave_up_before = State._decision_gave_up_count or 0
        one_give_up()
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "the old streak survived a real action")
    end)
end)

-- =========================================================================
-- W5 (phases half) -- V11 refuses non-finite destinations
-- =========================================================================

describe("S50 W5: action_granted_ap_choose refuses a non-finite destination", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
    end)

    local NAN = 0 / 0
    local NONFINITE = {
        { "NaN x", { NAN, 1, 0 } },
        { "NaN y", { 1, NAN, 0 } },
        { "NaN z", { 1, 1, NAN } },
        { "keyed +inf x", { x = math.huge, y = 1, z = 0 } },
        { "-inf z", { 1, 1, -math.huge } },
    }
    for _, case in ipairs(NONFINITE) do
        it(case[1] .. ": ONE amber 'not a position' line, re-prompted, nothing spent or moved", function()
            local entry, ally = seed_grant(2)
            Phases._run_granted_ap_action(entry, function()
                continues = continues + 1
            end)
            State.resolve_decision({ destination = case[2] })
            local hits = lines_with(lines, { "destination", "not a position" })
            assert.are.equal(1, #hits, "expected ONE bounded refusal")
            assert.is_true(is_amber(hits[1].color))
            assert.are.equal(0, #lines_with(lines, { "decision callback failed" }))
            assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
            assert_untouched(entry, 2)
            assert.are.same({ 0, 1, 0 }, State.units[ally].position)
            assert.are.equal(0, continues)
        end)
    end
end)

-- =========================================================================
-- W6 -- invalid granted attacks / door refusals on action_granted_ap_choose
-- =========================================================================

describe("S50 W6: action_granted_ap_choose's attack answers are bounded", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    ---A melee ally, one painted foe in reach, one unpainted foe 20in away.
    local function seed(extra)
        local opts = { stats = MELEE_STATS }
        for k, v in pairs(extra or {}) do
            opts[k] = v
        end
        local entry, ally = seed_grant(2, opts)
        -- Base to base, not overlapping: a drop away from it has a clear path.
        add_foe("s50_fa", { 1.5, 1, 0 })
        add_foe("s50_far", { 20, 1, 0 })
        Engagement.update()
        assert.is_true(Combat.validate_melee_attack(ally, "s50_fa").valid, "fixture: s50_fa must be in reach")
        return entry, ally
    end

    local function start(entry)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
    end

    it("an unpainted target is refused before the door: ONE amber line, re-prompted, grant intact", function()
        local entry = seed()
        start(entry)
        State.resolve_decision({ target_id = "s50_far", attack_type = "melee" })
        local hits = lines_with(lines, { "not a valid target" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        assert_untouched(entry, 2)
        assert.are.equal(0, continues)
    end)

    it("a painted unit answered with the attack_type it was NOT painted with is refused", function()
        -- s50_fa is painted melee; the ally has rng 0, so "ranged" can only be
        -- refused -- by this check, or (before it) by the door.
        local entry = seed()
        start(entry)
        State.resolve_decision({ target_id = "s50_fa", attack_type = "ranged" })
        assert.are.equal(1, #lines_with(lines, { "not a valid target" }))
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        assert.are.equal(20, State.units["s50_fa"].health)
        assert_untouched(entry, 2)
    end)

    it("a resubmitter of an unpainted target terminates at MAX+1 and closes the grant ONCE", function()
        local entry = seed()
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                asked = asked + 1
                return { target_id = "s50_far", attack_type = "melee" }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        start(entry)
        State._decision_auto_resolver = nil
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "stopped by the depth cap, not the bound")
        assert.are.equal(1, continues)
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.is_true(entry.closed)
        assert_untouched(entry, 2)
        assert.are.equal(MAX_REPROMPTS, #lines_with(lines, { "not a valid target" }))
    end)

    it("a refused skill alternating with an unpainted target terminates", function()
        local entry = seed({ skills = { { name = "Teleport", level = 1 } } })
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                asked = asked + 1
                if asked % 2 == 1 then
                    return { action = "skill", skill_name = "Teleport" }
                end
                return { target_id = "s50_far" }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        start(entry)
        State._decision_auto_resolver = nil
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "stopped by the depth cap, not the bound")
        assert.are.equal(1, continues)
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert_untouched(entry, 2)
    end)

    ---Wrap the REAL door so it refuses `sub` (a door refusal of a PAINTED
    ---answer -- the shape no membership check can see) and passes the rest.
    local function door_refuses(sub)
        local real = Actions.execute_granted_ap_action
        Actions.execute_granted_ap_action = function(uid, s, params, cb)
            if s == sub then
                cb({ valid = false, reason = "s50 door refusal" })
                return
            end
            return real(uid, s, params, cb)
        end
        finally(function()
            Actions.execute_granted_ap_action = real
        end)
    end

    local DOOR_CASES = {
        { "attack", { target_id = "s50_fa", attack_type = "melee" } },
        { "move", { destination = { 0, 1, -2 } } },
    }
    for _, case in ipairs(DOOR_CASES) do
        it("a door-refused " .. case[1] .. " re-prompts WITHOUT counting, so an alternator stays bounded", function()
            local entry = seed({ skills = { { name = "Teleport", level = 1 } } })
            door_refuses(case[1])
            local asked = 0
            State._decision_auto_resolver = function(d)
                if d.type == "action_granted_ap_choose" then
                    asked = asked + 1
                    if asked % 2 == 1 then
                        return { action = "skill", skill_name = "Teleport" }
                    end
                    return case[2]
                end
                return nil
            end
            local gave_up_before = State._decision_gave_up_count or 0
            start(entry)
            State._decision_auto_resolver = nil
            assert.are.equal(
                gave_up_before,
                State._decision_gave_up_count or 0,
                "stopped by the depth cap, not the bound"
            )
            assert.are.equal(1, continues)
            -- skill (1), door, skill (2), door, skill (3), door, skill (4: close).
            assert.are.equal(2 * MAX_REPROMPTS + 1, asked)
            assert.are.equal(MAX_REPROMPTS, #lines_with(lines, { "s50 door refusal" }))
            assert_untouched(entry, 2)
        end)

        it("(pin) a door-refused " .. case[1] .. " alone never counts toward the bound", function()
            local entry = seed()
            door_refuses(case[1])
            start(entry)
            for i = 1, MAX_REPROMPTS + 2 do
                State.resolve_decision(case[2])
                assert.are.equal(
                    "action_granted_ap_choose",
                    State.pending_decision and State.pending_decision.type,
                    "door refusal #" .. i .. " did not re-prompt"
                )
            end
            assert.is_falsy(entry.closed, "a seat's painted answer refused by the door forfeited the grant")
            assert.are.equal(0, continues)
        end)
    end

    it("(pin) a painted melee click still consumes and damages", function()
        local entry = seed()
        start(entry)
        State.resolve_decision({ target_id = "s50_fa", attack_type = "melee" })
        assert.is_true(entry.consumed)
        assert.is_true(State.units["s50_fa"].health < 20)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- W7 -- identical-pair misdrops do not count on the shared streak
-- =========================================================================

describe("S50 W7: pairs of identical misdrops never forfeit the grant", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
    end)

    it("(pin) D,D,E,E,F,F,G,G leaves the grant open; the next good drop moves", function()
        local entry, ally = seed_grant(2)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        local DROPS = { { 20, 1, 0 }, { 0, 1, 20 }, { -20, 1, 0 }, { 0, 1, -20 } }
        for i, dest in ipairs(DROPS) do
            for rep = 1, 2 do
                State.resolve_decision({ destination = { dest[1], dest[2], dest[3] } })
                assert.are.equal(
                    "action_granted_ap_choose",
                    State.pending_decision and State.pending_decision.type,
                    "drop " .. i .. "/" .. rep .. " did not re-prompt"
                )
                assert.is_falsy(entry.closed, "drop " .. i .. "/" .. rep .. " forfeited the grant")
            end
        end
        assert_untouched(entry, 2)
        assert.are.equal(0, continues)
        assert.are.equal(#DROPS, #lines_with(lines, { "resubmitted" }))
        State.resolve_decision({ destination = { 2, 1, 0 } })
        assert.are.equal(2, State.units[ally].position[1])
        assert.is_true(entry.consumed)
    end)

    it("a resubmission run is reset by a non-move answer", function()
        -- D, D, D, (refused skill), D, D, D: the run never passes MAX, and the
        -- skill refusal alone is one count on the shared streak.
        local entry = seed_grant(2, { skills = { { name = "Teleport", level = 1 } } })
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ destination = { 20, 1, 0 } })
        end
        State.resolve_decision({ action = "skill", skill_name = "Teleport" })
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ destination = { 20, 1, 0 } })
        end
        assert.is_falsy(entry.closed)
        assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        assert.are.equal(0, continues)
    end)
end)

-- =========================================================================
-- W8 + W9 (3) -- the granted move / attack / attack-or-move prompts
-- =========================================================================

describe("S50 W8 / W9 (3): the standalone granted prompts check their answers", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    ---A player1 caster activation, an ally granted `kind`, a painted foe in
    ---melee reach and an unpainted foe 20in away.
    local function seed(kind)
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        -- Base to base (two 0.75 bases 1.5 apart): engaged, but not
        -- overlapping, so a drop away from it has a clear path.
        add_foe("s50_fa", { 1.5, 1, 0 })
        add_foe("s50_far", { 20, 1, 0 })
        Engagement.update()
        open_activation("s50_caster")
        assert.is_true(Combat.validate_melee_attack("s50_ally", "s50_fa").valid, "fixture: s50_fa must be in reach")
        local entry = { unit_id = "s50_ally", action = kind }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    local function start(fn, entry)
        Phases[fn](entry, function()
            continues = continues + 1
        end)
    end

    local function pending_type()
        return State.pending_decision and State.pending_decision.type
    end

    -- ------------------------- destinations (W8) -------------------------

    local MOVE_PROMPTS = {
        { "_prompt_granted_move", "action_granted_move", "move" },
        { "_prompt_granted_choice", "action_granted_choose", "attack_or_move" },
    }
    for _, p in ipairs(MOVE_PROMPTS) do
        local fn, dtype, kind = p[1], p[2], p[3]

        local MALFORMED = {
            { "a string", "x" },
            { "a NaN x", { 0 / 0, 1, 0 } },
            { "a missing y", { 1, nil, 2 } },
        }
        for _, m in ipairs(MALFORMED) do
            it(dtype .. ": " .. m[1] .. " destination is refused without a throw, amber, re-raised", function()
                local entry = seed(kind)
                start(fn, entry)
                State.resolve_decision({ destination = m[2] })
                assert.are.equal(0, #lines_with(lines, { "decision callback failed" }), "the callback threw")
                local hits = lines_with(lines, { "destination", "not a position" })
                assert.are.equal(1, #hits)
                assert.is_true(is_amber(hits[1].color))
                assert.are.equal(dtype, pending_type())
                assert.is_falsy(entry.skipped)
                assert.is_falsy(entry.consumed)
                assert.are.equal(kind, entry.action)
                assert.are.same({ 0, 1, 0 }, State.units["s50_ally"].position)
                assert.are.equal(0, continues)
            end)
        end

        it(dtype .. ": a resubmitter of one malformed destination declines ONCE at the bound", function()
            local entry = seed(kind)
            local asked = 0
            State._decision_auto_resolver = function(d)
                if d.type == dtype then
                    asked = asked + 1
                    return { destination = "x" }
                end
                return nil
            end
            local gave_up_before = State._decision_gave_up_count or 0
            start(fn, entry)
            State._decision_auto_resolver = nil
            assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "a throw or the depth cap")
            assert.are.equal(1, continues)
            assert.are.equal(MAX_REPROMPTS + 1, asked)
            assert.is_true(entry.skipped)
            assert.is_falsy(entry.consumed)
        end)

        it(dtype .. ": a resubmitter of one out-of-reach destination declines ONCE", function()
            local entry = seed(kind)
            local asked = 0
            State._decision_auto_resolver = function(d)
                if d.type == dtype then
                    asked = asked + 1
                    return { destination = { 20, 1, 5 } }
                end
                return nil
            end
            local gave_up_before = State._decision_gave_up_count or 0
            start(fn, entry)
            State._decision_auto_resolver = nil
            assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "stopped by the depth cap")
            assert.are.equal(1, continues)
            -- One plain refusal, then MAX identical re-prompts, then the decline.
            assert.are.equal(MAX_REPROMPTS + 2, asked)
            assert.are.equal(MAX_REPROMPTS, #lines_with(lines, { "resubmitted" }))
            assert.is_true(entry.skipped)
            assert.is_falsy(entry.consumed)
        end)

        it(dtype .. ": (pin) varied misdrops, even in identical pairs, never decline; a good drop moves", function()
            local entry = seed(kind)
            start(fn, entry)
            local DROPS = { { 20, 1, 5 }, { 20, 1, 5 }, { 0, 1, -20 }, { 0, 1, -20 }, { -20, 1, 0 } }
            for i, dest in ipairs(DROPS) do
                State.resolve_decision({ destination = { dest[1], dest[2], dest[3] } })
                assert.are.equal(dtype, pending_type(), "drop #" .. i .. " did not re-prompt")
                assert.is_falsy(entry.skipped, "drop #" .. i .. " declined the grant")
            end
            State.resolve_decision({ destination = { 0, 1, 2 } })
            assert.are.equal(2, State.units["s50_ally"].position[3])
            assert.is_true(entry.consumed)
            assert.are.equal(1, continues)
        end)
    end

    -- ------------------------- attacks (W9 (3)) -------------------------

    local ATTACK_PROMPTS = {
        { "_prompt_granted_attack", "action_granted_attack_target", "attack" },
        { "_prompt_granted_choice", "action_granted_choose", "attack_or_move" },
    }
    for _, p in ipairs(ATTACK_PROMPTS) do
        local fn, dtype, kind = p[1], p[2], p[3]

        local REFUSED = {
            { "an unpainted target", { target_id = "s50_far", attack_type = "melee" }, "not a valid target" },
            {
                "a painted target, wrong attack_type",
                { target_id = "s50_fa", attack_type = "ranged" },
                "not a valid target",
            },
            {
                "a painted target, bogus attack_type",
                { target_id = "s50_fa", attack_type = "bogus" },
                "unknown attack type",
            },
        }
        for _, r in ipairs(REFUSED) do
            it(dtype .. ": " .. r[1] .. " is refused before the door: not consumed, amber, re-raised", function()
                local entry = seed(kind)
                start(fn, entry)
                State.resolve_decision(r[2])
                local hits = lines_with(lines, { r[3] })
                assert.are.equal(1, #hits)
                assert.is_true(is_amber(hits[1].color))
                assert.are.equal(dtype, pending_type())
                assert.is_falsy(entry.consumed)
                assert.is_falsy(entry.skipped)
                assert.are.equal(kind, entry.action, "the grant's kind was committed by a refused answer")
                assert.are.equal(20, State.units["s50_fa"].health)
                assert.are.equal(20, State.units["s50_far"].health)
                assert.are.equal(0, continues)
            end)
        end

        it(dtype .. ": a resubmitter of an unpainted target declines ONCE at the bound", function()
            local entry = seed(kind)
            local asked = 0
            State._decision_auto_resolver = function(d)
                if d.type == dtype then
                    asked = asked + 1
                    return { target_id = "s50_far", attack_type = "melee" }
                end
                return nil
            end
            local gave_up_before = State._decision_gave_up_count or 0
            start(fn, entry)
            State._decision_auto_resolver = nil
            assert.are.equal(gave_up_before, State._decision_gave_up_count or 0, "stopped by the depth cap")
            assert.are.equal(1, continues)
            assert.are.equal(MAX_REPROMPTS + 1, asked)
            assert.is_true(entry.skipped)
            assert.is_falsy(entry.consumed)
        end)

        it(dtype .. ": a door-refused painted click re-raises without counting, the grant's kind intact", function()
            local entry = seed(kind)
            local real = Actions.execute_granted_attack
            Actions.execute_granted_attack = function(_uid, _tid, _at, cb)
                cb({ valid = false, reason = "s50 door refusal" })
            end
            finally(function()
                Actions.execute_granted_attack = real
            end)
            start(fn, entry)
            for i = 1, MAX_REPROMPTS + 2 do
                State.resolve_decision({ target_id = "s50_fa", attack_type = "melee" })
                assert.are.equal(dtype, pending_type(), "door refusal #" .. i .. " did not re-raise")
            end
            assert.are.equal(kind, entry.action, "a refused attack left the grant committed to 'attack'")
            assert.is_falsy(entry.skipped)
            assert.are.equal(0, continues)
            assert.are.equal(MAX_REPROMPTS + 2, #lines_with(lines, { "s50 door refusal" }))
        end)

        it(dtype .. ": (pin) a painted click consumes and damages", function()
            local entry = seed(kind)
            start(fn, entry)
            State.resolve_decision({ target_id = "s50_fa", attack_type = "melee" })
            assert.is_true(entry.consumed)
            assert.is_true(State.units["s50_fa"].health < 20)
            assert.are.equal(1, continues)
            assert.are.equal(0, #amber_lines(lines))
        end)
    end
end)

-- =========================================================================
-- W18 / W19 -- the two missing covers
-- =========================================================================

describe("S50 W18: step()'s terminal marks a grant closed", function()
    before_each(function()
        reset_all()
        capture_prints()
    end)

    it("a budget-0 grant closed by step(): the door skips it and debits the next OPEN grant", function()
        local e1, ally = seed_grant(0)
        local continues = 0
        Phases._run_granted_ap_action(e1, function()
            continues = continues + 1
        end)
        assert.are.equal(1, continues, "fixture: step()'s terminal closes a spent grant")
        assert.is_falsy(e1.consumed, "fixture: closed by the terminal, not consumed")
        local e2 = { unit_id = ally, action = "ap_action", ap_budget = 2 }
        table.insert(State.current_activation.granted_actions, e2)
        local r = run_door(ally, "move", { destination = { 2, 1, 0 } })
        assert.is_true(r.valid, "the door picked the closed grant: " .. tostring(r.reason))
        assert.are.equal(1, e2.ap_budget)
        assert.are.equal(0, e1.ap_budget)
        assert.is_falsy(e1.consumed)
    end)
end)

describe("S50 W19: the choose prompt accepts a seat's ranged click", function()
    local lines
    local continues

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    it("(pin) {target_id, attack_type = 'ranged'} on a foe only ranged can reach resolves", function()
        local entry, ally = seed_grant(2, { stats = RANGED_STATS })
        add_foe("s50_foe", { 3, 1, 0 })
        Engagement.update()
        assert.is_false(Combat.validate_melee_attack(ally, "s50_foe").valid, "fixture: no melee path to the foe")
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        local painted
        for _, t in ipairs(State.pending_decision.context.targets) do
            if t.unit_id == "s50_foe" then
                painted = t.attack_type
            end
        end
        assert.are.equal("ranged", painted, "fixture: the foe must be painted ranged")
        State.resolve_decision({ target_id = "s50_foe", attack_type = "ranged" })
        assert.is_true(entry.consumed, "a seat's ranged click was refused")
        assert.is_true(State.units["s50_foe"].health < 20)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- W8 / W9 (3) -- each standalone prompt notes its own raise
-- =========================================================================

describe("S50 W8 / W9 (3): a FRESH standalone granted prompt starts its streak over", function()
    local continues

    before_each(function()
        reset_all()
        capture_prints()
        continues = 0
    end)

    local function seed_entry(kind)
        local entry = { unit_id = "s50_ally", action = kind }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    local function start(fn, entry)
        Phases[fn](entry, function()
            continues = continues + 1
        end)
    end

    local CASES = {
        { "_prompt_granted_move", "action_granted_move", "move", { destination = "x" } },
        { "_prompt_granted_choice", "action_granted_choose", "attack_or_move", { destination = "x" } },
        {
            "_prompt_granted_attack",
            "action_granted_attack_target",
            "attack",
            { target_id = "s50_far", attack_type = "melee" },
        },
    }
    for _, c in ipairs(CASES) do
        local fn, dtype, kind, bad = c[1], c[2], c[3], c[4]
        it(dtype .. ": MAX refusals, decline, then a new grant's first refusal re-prompts", function()
            add_unit("s50_caster", "player1", { 0, 1, 10 })
            add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
            add_foe("s50_fa", { 1.5, 1, 0 })
            add_foe("s50_far", { 20, 1, 0 })
            Engagement.update()
            open_activation("s50_caster")
            local e1 = seed_entry(kind)
            start(fn, e1)
            for _ = 1, MAX_REPROMPTS do
                State.resolve_decision(bad)
            end
            assert.are.equal(dtype, State.pending_decision and State.pending_decision.type)
            State.resolve_decision("decline")
            assert.are.equal(1, continues, "fixture: Decline closes the first grant")
            local e2 = seed_entry(kind)
            start(fn, e2)
            State.resolve_decision(bad)
            assert.are.equal(
                dtype,
                State.pending_decision and State.pending_decision.type,
                "the fresh prompt inherited the old streak"
            )
            assert.is_falsy(e2.skipped)
            assert.are.equal(1, continues)
        end)
    end

    it("action_granted_attack_target: a door refusal AFTER the consume continues instead of re-raising", function()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        add_foe("s50_fa", { 1.5, 1, 0 })
        Engagement.update()
        open_activation("s50_caster")
        local entry = seed_entry("attack")
        local real = Actions.execute_granted_attack
        Actions.execute_granted_attack = function(_uid, _tid, _at, cb)
            entry.consumed = true
            cb({ valid = false, reason = "s50 refused after the consume" })
        end
        finally(function()
            Actions.execute_granted_attack = real
        end)
        start("_prompt_granted_attack", entry)
        State.resolve_decision({ target_id = "s50_fa", attack_type = "melee" })
        assert.are.equal(1, continues, "a consumed grant was re-prompted")
    end)

    it("action_granted_choose: a door refusal AFTER the consume continues instead of re-raising", function()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        add_foe("s50_fa", { 1.5, 1, 0 })
        Engagement.update()
        open_activation("s50_caster")
        local entry = seed_entry("attack_or_move")
        local real = Actions.execute_granted_attack
        Actions.execute_granted_attack = function(_uid, _tid, _at, cb)
            entry.consumed = true
            cb({ valid = false, reason = "s50 refused after the consume" })
        end
        finally(function()
            Actions.execute_granted_attack = real
        end)
        start("_prompt_granted_choice", entry)
        State.resolve_decision({ target_id = "s50_fa", attack_type = "melee" })
        assert.are.equal(1, continues, "a consumed grant was re-prompted")
    end)
end)
