-- S50 Stage 1b fix round, role PHASES-B -- the "other pickers" in
-- lua/phases.lua each check a composed answer against the prompt's OWN context
-- before anything is spent, and a resubmitter of a refused answer ends at the
-- shared bound (_bounded_reraise) instead of looping until the test-only
-- auto-resolve depth cap.
--
-- Adjudication: s50_stage1b_adjudication.json (session scratchpad).
-- W9 (4-phases) -- action_use_fang: the answer must name a painted target.
--   The seat answers { target_id } only (main.lua onUnitTargetClick), with NO
--   attack_type -- the ranged Fang pin below defends that shape.
-- W10 -- cleave_attack: the answer must be a painted (unit, "melee") pair;
--   a resubmitter ends in the Decline branch (grant dropped, after_fn once).
-- W11 -- action_select_skill_position (Teleport): a destination that is not
--   three finite numbers is refused BEFORE the mode clears (no throw, no AP);
--   a drop dead-centre on another unit re-arms WITHOUT counting (a human drop
--   must never forfeit); a shallow overlap is nudged, as a move is.
-- W12 -- action_select_skill_discard_spell: a non-offered spell is refused
--   with an amber line and bounded (it used to re-open silently forever).
-- W13 -- action_select_skill_reforge_target: the target must be in the
--   picker's own valid_targets (an engaged ally is NOT offered, and the
--   resolver -- which checks owner, range and rank, not engagement -- would
--   have equipped it).
-- W14 -- action_select_spell_target (the normal picker and the Spell Recall
--   picker): membership, count and distinctness through
--   Phases._skill_answer_refusal; a non-table `targets` no longer throws on a
--   compelled slot; an empty array keeps its old meaning.
-- W17 -- everkeep_reliquary: a relic name that was not offered no longer
--   burns the once-per-activation use.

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
-- S78 F1: the W12 fixture's "Salvage" is the REAL card (a recallable basic
-- channel); its def lives in pack_spells_b since the S34 stubs were deleted.
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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
    Phases._pending_position_skill = nil
    Phases._pending_reforge_skill = nil
    Phases._pending_discard_spell_skill = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
end

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
    State._decision_auto_resolver = nil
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

local function pending_type()
    return State.pending_decision and State.pending_decision.type
end

local MELEE_STATS = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 }
local RANGED_STATS = { acc = 5, pow = "4/2", rng = 8, spd = 4, def = 3, hp = 10 }
local FOE_STATS = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 0, hp = 20 }

local function add_unit(id, owner, pos, extra)
    local opts = { unit_id = id, card_name = id, owner = owner, position = pos }
    for k, v in pairs(extra or {}) do
        opts[k] = v
    end
    local uid = State.add_test_unit(opts)
    EffectRegistry.register_unit_skills(uid)
    return uid
end

local function add_foe(id, pos)
    add_unit(id, "player2", pos, { health = 20, max_health = 20, stats = FOE_STATS })
end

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
    assert.are.equal(2, State.current_activation.ap, "fixture: a fresh activation has 2 AP")
end

---Install a resolver answering `answer` to every raise of `dtype`, and
---UNINSTALL it on the answer that must trigger the give-up (`last`, default
---MAX + 1; MAX when the first answer is sent by hand), so the
---give-up's own follow-up prompt is observable as pending instead of being
---resolved inline too. Returns a function reading the ask count.
local function resubmit(dtype, answer, last)
    local asked = 0
    last = last or (MAX_REPROMPTS + 1)
    State._decision_auto_resolver = function(d)
        if d.type == dtype then
            asked = asked + 1
            if asked >= last then
                State._decision_auto_resolver = nil
            end
            return answer
        end
        return nil
    end
    return function()
        return asked
    end
end

-- =========================================================================
-- W11 -- the Teleport position picker
-- =========================================================================

describe("S50 W11: action_select_skill_position checks the destination", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        add_unit("pb_tp", "player1", { 0, 1, 0 }, { skills = { { name = "Teleport", level = 1 } } })
        open_activation("pb_tp")
    end)

    local function open_picker()
        Phases._action_skill("pb_tp", "Teleport")
        assert.are.equal("action_select_skill_position", pending_type(), "fixture: Teleport opens its picker")
        assert.are.equal("skill_pick_position", Phases._action_mode)
    end

    local function assert_refused_shape()
        assert.are.equal(
            "action_select_skill_position",
            pending_type(),
            "a malformed destination must re-raise the SAME picker"
        )
        assert.are.equal("skill_pick_position", Phases._action_mode, "the picker mode must survive the refusal")
        assert.are.equal(2, State.current_activation.ap, "the refused answer spent AP")
        assert.are.same({ 0, 1, 0 }, State.units["pb_tp"].position, "the unit moved")
        local hits = lines_with(lines, { "Teleport", "not a position" })
        assert.are.equal(1, #hits, "expected ONE printed refusal")
        assert.is_true(is_amber(hits[1].color))
    end

    it("{ destination = {} } (an empty table) is refused, no throw, nothing spent", function()
        open_picker()
        State.resolve_decision({ destination = {} })
        assert.is_nil(State._last_decision_drain_error)
        assert_refused_shape()
    end)

    it("a NaN coordinate is refused", function()
        open_picker()
        State.resolve_decision({ destination = { 0 / 0, 1, 5 } })
        assert_refused_shape()
    end)

    it("a keyed { x, z } with no y is refused (all three must be finite)", function()
        open_picker()
        State.resolve_decision({ destination = { x = 5, z = 5 } })
        assert_refused_shape()
    end)

    it("a resubmitter of a malformed destination ends at the bound, back on the action prompt", function()
        local asked = resubmit("action_select_skill_position", { destination = {} })
        Phases._action_skill("pb_tp", "Teleport")
        assert.are.equal(MAX_REPROMPTS + 1, asked())
        assert.are.equal("action_choose_action", pending_type(), "the give-up is the cancel teardown")
        assert.is_nil(Phases._action_mode, "the picker mode leaked")
        assert.is_nil(Phases._pending_position_skill, "the pending skill leaked")
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(MAX_REPROMPTS, #amber_lines(lines_with(lines, { "Teleport", "not a position" })))
        assert.are.equal(1, #lines_with(lines, { "still not a position" }), "one red give-up line")
    end)

    it("a drop dead-centre on another unit is refused UNCOUNTED: a human drop never forfeits", function()
        add_foe("pb_foe", { 10, 1, 0 })
        open_picker()
        for _ = 1, MAX_REPROMPTS + 2 do
            State.resolve_decision({ destination = { 10, 1, 0 } })
            assert.are.equal("action_select_skill_position", pending_type(), "a stacking drop must re-raise")
        end
        assert.are.equal(2, State.current_activation.ap)
        assert.are.same({ 0, 1, 0 }, State.units["pb_tp"].position, "the bases were stacked")
        assert.are.equal(MAX_REPROMPTS + 2, #lines_with(lines, { "would stack on another unit" }))
        -- The streak was neither counted nor cleared by those re-raises.
        assert.is_nil(Phases._reprompt_bounds().streak["action_select_skill_position"])
    end)

    it("a stacking drop does not CLEAR the streak: an alternator with a malformed answer ends", function()
        add_foe("pb_foe", { 10, 1, 0 })
        open_picker()
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ destination = {} })
            assert.are.equal("action_select_skill_position", pending_type())
            State.resolve_decision({ destination = { 10, 1, 0 } })
            assert.are.equal("action_select_skill_position", pending_type())
        end
        State.resolve_decision({ destination = {} })
        assert.are.equal("action_choose_action", pending_type(), "the alternator was never bounded")
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("a FRESH picker raise starts the streak over (the raise notes itself)", function()
        open_picker()
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ destination = {} })
        end
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", pending_type())
        open_picker()
        State.resolve_decision({ destination = {} })
        assert.are.equal("action_select_skill_position", pending_type(), "the fresh picker inherited the streak")
    end)

    it("a shallow overlap is nudged rim-to-rim and the teleport resolves", function()
        add_foe("pb_foe", { 10, 1, 0 })
        open_picker()
        State.resolve_decision({ destination = { 8.8, 1, 0 } })
        local pos = State.units["pb_tp"].position
        local dx, dz = pos[1] - 10, pos[3] - 0
        local gap = math.sqrt(dx * dx + dz * dz)
        assert.is_true(gap >= 1.5 - 1e-6, "the caster landed inside the foe's base (centre gap " .. gap .. ")")
        assert.is_true(math.abs(pos[1] - 8.8) < 1, "the nudge moved it too far: " .. tostring(pos[1]))
    end)

    it("(pin) a normal drop teleports and spends the 2 AP", function()
        open_picker()
        State.resolve_decision({ destination = { 5, 1, 5 } })
        local pos = State.units["pb_tp"].position
        assert.are.equal(5, pos[1])
        assert.are.equal(5, pos[3])
        assert.is_true(State.current_activation == nil or State.current_activation.ap == 0, "Teleport costs 2 AP")
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- W12 -- the discard-spell picker
-- =========================================================================

describe("S50 W12: action_select_skill_discard_spell bounds a non-offered answer", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        add_unit("pb_sr", "player1", { 0, 1, 0 }, { skills = { { name = "Spell Recall", level = 1 } } })
        State.players.player1.discard = { "Salvage" }
        open_activation("pb_sr")
    end)

    it("a non-offered spell prints one amber line and re-raises the picker", function()
        Phases._action_skill("pb_sr", "Spell Recall")
        assert.are.equal("action_select_skill_discard_spell", pending_type(), "fixture")
        State.resolve_decision({ choice = "Nope" })
        assert.are.equal("action_select_skill_discard_spell", pending_type())
        local hits = lines_with(lines, { "Spell Recall", "not a recallable spell" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        assert.are.equal(2, State.current_activation.ap)
    end)

    it("a resubmitter ends at the bound with the action prompt up and the mode cleared", function()
        local asked = resubmit("action_select_skill_discard_spell", { choice = "Nope" })
        Phases._action_skill("pb_sr", "Spell Recall")
        assert.are.equal(MAX_REPROMPTS + 1, asked())
        assert.are.equal("action_choose_action", pending_type())
        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_discard_spell_skill)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(MAX_REPROMPTS, #amber_lines(lines_with(lines, { "not a recallable spell" })))
        assert.are.same({ "Salvage" }, State.players.player1.discard)
    end)

    it("a fresh picker raise starts the streak over", function()
        Phases._action_skill("pb_sr", "Spell Recall")
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ choice = "Nope" })
        end
        State.resolve_decision({ choice = "cancel" })
        assert.are.equal("action_choose_action", pending_type())
        Phases._action_skill("pb_sr", "Spell Recall")
        State.resolve_decision({ choice = "Nope" })
        assert.are.equal("action_select_skill_discard_spell", pending_type(), "the fresh picker inherited the streak")
    end)
end)

-- =========================================================================
-- W13 -- the Reforge target picker
-- =========================================================================

describe("S50 W13: action_select_skill_reforge_target checks its own valid_targets", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        add_unit("pb_rf", "player1", { 0, 1, 0 }, {
            card_name = "Herald of Salvation",
            skills = { { name = "Reforge", level = 1 } },
        })
        add_unit("pb_free", "player1", { 0, 1, 3 }, { card_name = "Herald of Salvation" })
        -- Engaged ally: within 6in, owned, rank OK -- the resolver would equip
        -- it, but the picker (unengaged only) never offers it.
        add_unit("pb_engaged", "player1", { 4, 1, 0 }, { card_name = "Herald of Salvation" })
        add_foe("pb_foe", { 5, 1, 0 })
        Engagement.update()
        State.players.player1.discard = { "Winged Sandals" }
        open_activation("pb_rf")
    end)

    local function open_target_picker()
        Phases._action_skill("pb_rf", "Reforge")
        assert.are.equal("action_select_skill_reforge_item", pending_type(), "fixture: item picker")
        State.resolve_decision({ choice = "Winged Sandals" })
        assert.are.equal("action_select_skill_reforge_target", pending_type(), "fixture: target picker")
        local offered = {}
        for _, t in ipairs(State.pending_decision.context.valid_targets) do
            offered[t.unit_id] = true
        end
        assert.is_true(offered["pb_free"], "fixture: the free ally is offered")
        assert.is_nil(offered["pb_engaged"], "fixture: the engaged ally is NOT offered")
    end

    it("an engaged ally (not offered; the resolver would accept it) is refused, nothing equipped", function()
        open_target_picker()
        State.resolve_decision({ target_id = "pb_engaged", confirmed = true })
        assert.are.equal(0, #State.units["pb_engaged"].attachments, "Reforge equipped an unoffered ally")
        assert.are.same({ "Winged Sandals" }, State.players.player1.discard)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal("action_select_skill_reforge_target", pending_type(), "the SAME picker re-raises")
        local hits = lines_with(lines, { "Reforge", "not a valid target" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
    end)

    it("an enemy is refused at the picker, before the resolver", function()
        open_target_picker()
        State.resolve_decision({ target_id = "pb_foe", confirmed = true })
        assert.are.equal(0, #State.units["pb_foe"].attachments)
        assert.are.equal(1, #lines_with(lines, { "Reforge", "not a valid target" }))
        assert.are.equal(0, #lines_with(lines, { "Reforge failed" }), "the resolver was reached")
    end)

    it("a resubmitter ends at the bound back on the item picker", function()
        open_target_picker()
        local asked = resubmit(
            "action_select_skill_reforge_target",
            { target_id = "pb_engaged", confirmed = true },
            MAX_REPROMPTS
        )
        State.resolve_decision({ target_id = "pb_engaged", confirmed = true })
        assert.are.equal(MAX_REPROMPTS, asked(), "the first answer was the manual one")
        assert.are.equal("action_select_skill_reforge_item", pending_type(), "the give-up re-opens the item picker")
        assert.are.equal(0, #State.units["pb_engaged"].attachments)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(MAX_REPROMPTS, #amber_lines(lines_with(lines, { "Reforge", "not a valid target" })))
    end)

    it("a FRESH picker raise starts the streak over (the raise notes itself)", function()
        open_target_picker()
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ target_id = "pb_engaged", confirmed = true })
        end
        assert.are.equal("action_select_skill_reforge_target", pending_type())
        State.resolve_decision("cancel")
        assert.are.equal("action_select_skill_reforge_item", pending_type())
        State.resolve_decision({ choice = "Winged Sandals" })
        State.resolve_decision({ target_id = "pb_engaged", confirmed = true })
        assert.are.equal("action_select_skill_reforge_target", pending_type(), "the fresh picker inherited the streak")
    end)

    it("(pin) the seat's confirm on an offered ally equips it", function()
        open_target_picker()
        State.resolve_decision({ target_id = "pb_free", card_name = "Winged Sandals", confirmed = true })
        assert.are.same({ "Winged Sandals" }, State.units["pb_free"].attachments)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- W14 -- the spell-target pickers
-- =========================================================================

describe("S50 W14: action_select_spell_target checks the answer against its own prompt", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        add_unit("pb_c", "player1", { 0, 1, 0 })
        add_unit("pb_pal", "player1", { 2, 1, 0 }, { health = 5, max_health = 5 })
        add_foe("pb_e1", { 0, 1, 6 })
        add_foe("pb_e2", { 2, 1, 6 })
        add_foe("pb_e3", { 4, 1, 6 })
        open_activation("pb_c")
        State.players.player1.echo = 10
        State.players.player1.hand = { "Twin Flames" }
    end)

    local function open_twin_flames()
        Phases._action_spell("player1", "Twin Flames", nil)
        assert.are.equal("action_select_spell_target", pending_type(), "fixture: Twin Flames opens its picker")
    end

    local function assert_refused(needles)
        assert.are.equal("action_select_spell_target", pending_type(), "the SAME picker must re-raise")
        assert.are.equal(10, State.players.player1.echo, "echo was spent")
        assert.are.same({ "Twin Flames" }, State.players.player1.hand, "the card left the hand")
        assert.are.equal(5, State.units["pb_pal"].health, "an own ally was damaged")
        local hits = lines_with(lines, needles)
        assert.are.equal(1, #hits, "expected ONE refusal naming " .. table.concat(needles, " + "))
        assert.is_true(is_amber(hits[1].color))
    end

    it("Twin Flames ('enemies') answered with an own ally and the caster is refused", function()
        open_twin_flames()
        State.resolve_decision({ targets = { "pb_pal", "pb_c" } })
        assert_refused({ "Twin Flames", "not a valid target" })
    end)

    it("three enemies on a max-2 spell are refused", function()
        open_twin_flames()
        State.resolve_decision({ targets = { "pb_e1", "pb_e2", "pb_e3" } })
        assert_refused({ "Twin Flames", "wrong number of targets" })
    end)

    it("the same enemy twice is refused (a seat's clicks are de-duplicated)", function()
        open_twin_flames()
        State.resolve_decision({ targets = { "pb_e1", "pb_e1" } })
        assert_refused({ "Twin Flames", "repeats a target" })
    end)

    it("a single target_id naming an own ally is refused", function()
        open_twin_flames()
        State.resolve_decision({ target_id = "pb_pal" })
        assert_refused({ "Twin Flames", "not a valid target" })
    end)

    it("a holey targets array is refused", function()
        open_twin_flames()
        State.resolve_decision({ targets = { nil, "pb_e1" } })
        assert.are.equal("action_select_spell_target", pending_type())
        assert.are.equal(10, State.players.player1.echo)
    end)

    it("a resubmitter ends at the bound on the cancel path (action prompt, card home)", function()
        local asked = resubmit("action_select_spell_target", { targets = { "pb_pal" } })
        Phases._action_spell("player1", "Twin Flames", nil)
        assert.are.equal(MAX_REPROMPTS + 1, asked())
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(MAX_REPROMPTS, #amber_lines(lines_with(lines, { "Twin Flames", "not a valid target" })))
    end)

    it("an empty { targets = {} } on the NORMAL cast is bounded (it re-opened the picker forever)", function()
        local asked = resubmit("action_select_spell_target", { targets = {} })
        Phases._action_spell("player1", "Twin Flames", nil)
        assert.are.equal(MAX_REPROMPTS + 1, asked())
        assert.are.equal("action_choose_action", pending_type())
        assert.are.equal(10, State.players.player1.echo)
        assert.are.equal(MAX_REPROMPTS, #amber_lines(lines_with(lines, { "Twin Flames", "no target picked" })))
    end)

    it("(pin) the Done button's ONE pick of two resolves the cast", function()
        open_twin_flames()
        State.resolve_decision({ targets = { "pb_e1" } })
        assert.is_true(State.players.player1.echo < 10, "the cast did not resolve")
        assert.are.equal(0, #amber_lines(lines))
    end)

    describe("a compelled slot and the empty array", function()
        local saved_paint

        before_each(function()
            saved_paint = Bridge.show_spell_target_buttons
            -- One button painted, so a mandatory slot stays compelled.
            Bridge.show_spell_target_buttons = function()
                return 1
            end
        end)

        after_each(function()
            Bridge.show_spell_target_buttons = saved_paint
        end)

        local function raise(mandatory, got)
            Phases._prompt_spell_target("player1", "Probe", { target_filter = "enemies", max_targets = 1 }, {
                mandatory = mandatory,
                on_targets = function(t)
                    got.targets = t
                    got.calls = (got.calls or 0) + 1
                end,
                on_cancel = function()
                    got.cancelled = (got.cancelled or 0) + 1
                end,
            })
            assert.are.equal("action_select_spell_target", pending_type())
            assert.are.equal(mandatory and true or nil, State.pending_decision.context.mandatory)
        end

        it("{ targets = 5 } on a compelled slot does not throw and re-raises", function()
            local got = {}
            raise(true, got)
            State.resolve_decision({ targets = 5 })
            assert.is_nil(got.calls, "a number reached on_targets")
            assert.is_nil(got.cancelled)
            assert.are.equal("action_select_spell_target", pending_type())
            assert.are.equal(1, #lines_with(lines, { "not a valid target" }))
            assert.are.equal(0, #lines_with(lines, { "decision callback failed" }))
        end)

        it("(pin) an OPTIONAL slot's { targets = {} } still skips it (on_targets with {})", function()
            local got = {}
            raise(false, got)
            State.resolve_decision({ targets = {} })
            assert.are.equal(1, got.calls)
            assert.are.same({}, got.targets)
        end)

        it("an OPTIONAL slot's empty-by-`#` but non-empty table skips with a FRESH {}", function()
            local got = {}
            raise(false, got)
            local holey = {}
            holey[2] = "pb_e1" -- hash part: # reads 0, but an id rides along
            State.resolve_decision({ targets = holey })
            assert.are.equal(1, got.calls)
            assert.is_nil(got.targets[2], "an id past the `#` border reached on_targets")
        end)

        it("(pin) a compelled slot's { targets = {} } is still a decline (re-raised)", function()
            local got = {}
            raise(true, got)
            State.resolve_decision({ targets = {} })
            assert.is_nil(got.calls)
            assert.are.equal(1, #lines_with(lines, { "this target cannot be declined" }))
        end)
    end)
end)

describe("S50 W14: the Spell Recall spell-target picker checks the answer too", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        add_unit("pb_sr", "player1", { 0, 1, 0 }, { skills = { { name = "Spell Recall", level = 1 } } })
        add_unit("pb_pal", "player1", { 2, 1, 0 }, { health = 5, max_health = 5 })
        add_foe("pb_e1", { 0, 1, 6 })
        add_foe("pb_e2", { 2, 1, 6 })
        add_foe("pb_e3", { 4, 1, 6 })
        State.players.player1.discard = { "Twin Flames" }
        open_activation("pb_sr")
    end)

    local function open_recall_target()
        Phases._action_skill("pb_sr", "Spell Recall")
        assert.are.equal("action_select_skill_discard_spell", pending_type(), "fixture")
        State.resolve_decision({ choice = "Twin Flames", from_player = "player1" })
        assert.are.equal("action_select_spell_target", pending_type(), "fixture: the recall target picker")
        assert.are.equal("Spell Recall", State.pending_decision.context.recall_skill)
    end

    it("an own ally is refused, the recall picker re-raises, nothing spent", function()
        open_recall_target()
        State.resolve_decision({ targets = { "pb_pal" } })
        assert.are.equal("action_select_spell_target", pending_type())
        assert.are.equal("Spell Recall", State.pending_decision.context.recall_skill)
        assert.are.equal(5, State.units["pb_pal"].health)
        assert.are.same({ "Twin Flames" }, State.players.player1.discard)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.equal(1, #lines_with(lines, { "Twin Flames", "not a valid target" }))
    end)

    it("three enemies on the recalled max-2 spell are refused (the count term)", function()
        open_recall_target()
        State.resolve_decision({ targets = { "pb_e1", "pb_e2", "pb_e3" } })
        assert.are.equal("action_select_spell_target", pending_type())
        assert.are.same({ "Twin Flames" }, State.players.player1.discard)
        assert.are.equal(1, #lines_with(lines, { "Twin Flames", "wrong number of targets" }))
    end)

    it("the same enemy twice is refused (the distinct term)", function()
        open_recall_target()
        State.resolve_decision({ targets = { "pb_e1", "pb_e1" } })
        assert.are.equal("action_select_spell_target", pending_type())
        assert.are.same({ "Twin Flames" }, State.players.player1.discard)
        assert.are.equal(1, #lines_with(lines, { "Twin Flames", "repeats a target" }))
    end)

    it("a resubmitter ends at the bound on the cancel teardown", function()
        open_recall_target()
        local asked = resubmit("action_select_spell_target", { target_id = "pb_pal" }, MAX_REPROMPTS)
        State.resolve_decision({ target_id = "pb_pal" })
        assert.are.equal(MAX_REPROMPTS, asked())
        assert.are.equal("action_choose_action", pending_type())
        assert.is_nil(Phases._action_mode)
        assert.is_nil(Phases._pending_discard_spell_skill)
        assert.are.equal(2, State.current_activation.ap)
        assert.are.same({ "Twin Flames" }, State.players.player1.discard)
    end)

    it("a FRESH recall picker raise starts the streak over (the raise notes itself)", function()
        open_recall_target()
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ target_id = "pb_pal" })
        end
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", pending_type())
        open_recall_target()
        State.resolve_decision({ target_id = "pb_pal" })
        assert.are.equal("action_select_spell_target", pending_type(), "the fresh picker inherited the streak")
    end)

    it("(pin) a painted enemy recalls the spell", function()
        open_recall_target()
        State.resolve_decision({ targets = { "pb_e1" } })
        assert.are.same({}, State.players.player1.discard)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- W9 (4-phases) -- the Fang of the Damned picker
-- =========================================================================

describe("S50 W9 (4): action_use_fang checks the answer against its painted targets", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
    end)

    local function seed(stats)
        add_unit("pb_fang", "player1", { 0, 1, 0 }, {
            stats = stats,
            health = 10,
            max_health = 10,
            attachments = { "Fang of the Damned" },
        })
        open_activation("pb_fang")
    end

    it("an unpainted (out of reach) enemy re-raises the picker with nothing spent", function()
        seed(MELEE_STATS)
        add_foe("pb_near", { 1, 1, 0 })
        add_foe("pb_far", { 30, 1, 0 })
        Engagement.update()
        Phases._prompt_relic_attack_target("pb_fang", "Fang of the Damned", "melee")
        assert.are.equal("action_use_fang", pending_type(), "fixture")
        State.resolve_decision({ target_id = "pb_far" })
        assert.are.equal("action_use_fang", pending_type(), "the SAME picker must re-raise")
        assert.are.equal(10, State.units["pb_fang"].health)
        assert.is_falsy(State.current_activation.fang_used)
        local hits = lines_with(lines, { "Fang of the Damned", "not a valid target" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        assert.are.equal(0, #lines_with(lines, { "attack not possible" }), "the door was reached")
    end)

    it("a resubmitter ends at the bound back on the action prompt", function()
        seed(MELEE_STATS)
        add_foe("pb_near", { 1, 1, 0 })
        add_foe("pb_far", { 30, 1, 0 })
        Engagement.update()
        local asked = resubmit("action_use_fang", { target_id = "pb_far" })
        Phases._prompt_relic_attack_target("pb_fang", "Fang of the Damned", "melee")
        assert.are.equal(MAX_REPROMPTS + 1, asked())
        assert.are.equal("action_choose_action", pending_type())
        assert.is_falsy(State.current_activation.fang_used)
        assert.are.equal(10, State.units["pb_fang"].health)
    end)

    it("a FRESH picker raise starts the streak over (the raise notes itself)", function()
        seed(MELEE_STATS)
        add_foe("pb_near", { 1, 1, 0 })
        add_foe("pb_far", { 30, 1, 0 })
        Engagement.update()
        Phases._prompt_relic_attack_target("pb_fang", "Fang of the Damned", "melee")
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ target_id = "pb_far" })
        end
        State.resolve_decision("cancel")
        assert.are.equal("action_choose_action", pending_type())
        Phases._prompt_relic_attack_target("pb_fang", "Fang of the Damned", "melee")
        State.resolve_decision({ target_id = "pb_far" })
        assert.are.equal("action_use_fang", pending_type(), "the fresh picker inherited the streak")
    end)

    it("(pin) the seat's ranged answer carries NO attack_type and is accepted", function()
        seed(RANGED_STATS)
        add_foe("pb_target", { 0, 1, 5 })
        Combat._die_override = 1
        Phases._prompt_relic_attack_target("pb_fang", "Fang of the Damned", "ranged")
        assert.are.equal("action_use_fang", pending_type(), "fixture")
        -- main.lua onUnitTargetClick: UI_Decision.resolve({ target_id = uid })
        State.resolve_decision({ target_id = "pb_target" })
        assert.is_true(State.current_activation.fang_used, "the painted ranged click was refused")
        assert.are.equal(0, #lines_with(lines, { "not a valid target" }))
    end)
end)

-- =========================================================================
-- W10 -- the Cleave free-attack picker
-- =========================================================================

describe("S50 W10: cleave_attack bounds an unpainted answer", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        add_unit("pb_cl", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        add_foe("pb_near", { 1, 1, 0 })
        add_foe("pb_far", { 30, 1, 0 })
        Engagement.update()
        open_activation("pb_cl")
        State.current_activation.free_melee_attack = true
    end)

    it("a resubmitter ends in the Decline branch: grant dropped, after_fn exactly once", function()
        local after = 0
        local asked = resubmit("cleave_attack", { target_id = "pb_far", attack_type = "melee" })
        Phases._drain_cleave_attacks("pb_cl", function()
            after = after + 1
        end)
        assert.are.equal(MAX_REPROMPTS + 1, asked())
        assert.are.equal(1, after, "after_fn must run exactly once")
        assert.is_false(State.current_activation.free_melee_attack, "the free attack must be dropped")
        assert.are.equal(20, State.units["pb_far"].health)
        assert.are.equal(MAX_REPROMPTS, #amber_lines(lines_with(lines, { "Cleave", "not a valid target" })))
    end)

    it("a painted unit answered as 'ranged' is refused (the pair, not the unit)", function()
        Phases._drain_cleave_attacks("pb_cl", function() end)
        assert.are.equal("cleave_attack", pending_type(), "fixture")
        State.resolve_decision({ target_id = "pb_near", attack_type = "ranged" })
        assert.are.equal("cleave_attack", pending_type())
        assert.is_true(State.current_activation.free_melee_attack)
        assert.are.equal(1, #lines_with(lines, { "Cleave", "not a valid target" }))
    end)

    it("a FRESH drain starts the streak over (the raise notes itself)", function()
        Phases._drain_cleave_attacks("pb_cl", function() end)
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ target_id = "pb_far", attack_type = "melee" })
        end
        assert.are.equal("cleave_attack", pending_type())
        State.resolve_decision("decline")
        State.current_activation.free_melee_attack = true
        Phases._drain_cleave_attacks("pb_cl", function() end)
        State.resolve_decision({ target_id = "pb_far", attack_type = "melee" })
        assert.are.equal("cleave_attack", pending_type(), "the fresh drain inherited the streak")
        assert.is_true(State.current_activation.free_melee_attack)
    end)

    it("(pin) the seat's painted melee click attacks", function()
        Combat._die_override = 1
        local after = 0
        Phases._drain_cleave_attacks("pb_cl", function()
            after = after + 1
        end)
        assert.are.equal("cleave_attack", pending_type(), "fixture")
        State.resolve_decision({ target_id = "pb_near", attack_type = "melee" })
        assert.is_false(State.current_activation.free_melee_attack, "the free attack was not used")
        assert.are.equal(1, after)
        assert.are.equal(0, #lines_with(lines, { "not a valid target" }))
    end)
end)

-- =========================================================================
-- W17 -- Everkeep Reliquary
-- =========================================================================

describe("S50 W17: everkeep_reliquary does not burn its use on an unoffered name", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        add_unit("pb_ek", "player1", { 0, 1, 0 }, { attachments = { "Everkeep Reliquary" } })
        State.relic_display = { "Fang of the Damned" }
        State.relic_deck = {}
        open_activation("pb_ek")
    end)

    it("an unoffered relic name leaves everkeep_used unset and the prompt up", function()
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        assert.are.equal("everkeep_reliquary", pending_type(), "fixture")
        State.resolve_decision({ relic_name = "Nope" })
        assert.is_falsy(State.current_activation.everkeep_used, "the once-per-activation use burned")
        assert.are.equal("everkeep_reliquary", pending_type())
        local hits = lines_with(lines, { "not an offered relic" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
        assert.are.same({ "Everkeep Reliquary" }, State.units["pb_ek"].attachments)
    end)

    it("a resubmitter ends at the bound with the pass behaviour", function()
        local asked = resubmit("everkeep_reliquary", { relic_name = "Nope" })
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        assert.are.equal(MAX_REPROMPTS + 1, asked())
        assert.is_true(State.current_activation.everkeep_used)
        assert.are.equal("action_choose_action", pending_type())
        assert.are.same({ "Everkeep Reliquary" }, State.units["pb_ek"].attachments)
    end)

    it("a FRESH prompt raise starts the streak over (the raise notes itself)", function()
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        for _ = 1, MAX_REPROMPTS do
            State.resolve_decision({ relic_name = "Nope" })
        end
        State.resolve_decision("pass")
        State.current_activation.everkeep_used = nil
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        State.resolve_decision({ relic_name = "Nope" })
        assert.are.equal("everkeep_reliquary", pending_type(), "the fresh prompt inherited the streak")
        assert.is_falsy(State.current_activation.everkeep_used)
    end)

    it("a name now IN the display but never OFFERED is refused (the offered term)", function()
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        table.insert(State.relic_display, "Spelleater Mask")
        State.resolve_decision({ relic_name = "Spelleater Mask" })
        assert.is_falsy(State.current_activation.everkeep_used)
        assert.are.same({ "Everkeep Reliquary" }, State.units["pb_ek"].attachments)
        assert.are.equal(1, #lines_with(lines, { "not an offered relic" }))
    end)

    it("an offered name that has LEFT the display re-raises from the live display (the found term)", function()
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        State.relic_display = { "Spelleater Mask" }
        State.resolve_decision({ relic_name = "Fang of the Damned" })
        assert.is_falsy(State.current_activation.everkeep_used, "the use burned on a vanished relic")
        assert.are.equal("everkeep_reliquary", pending_type())
        assert.are.same({ "Spelleater Mask" }, State.pending_decision.context.available_relics)
        assert.are.equal(1, #lines_with(lines, { "not an offered relic" }))
    end)

    it("(pin) 'pass' consumes the use with no refusal line", function()
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        State.resolve_decision("pass")
        assert.is_true(State.current_activation.everkeep_used)
        assert.are.equal(0, #amber_lines(lines))
    end)

    it("(pin) an offered relic swaps", function()
        Phases._prompt_relic_swap("pb_ek", "Everkeep Reliquary")
        State.resolve_decision({ relic_name = "Fang of the Damned" })
        assert.are.same({ "Fang of the Damned" }, State.units["pb_ek"].attachments)
        assert.is_true(State.current_activation.everkeep_used)
        assert.are.equal(0, #lines_with(lines, { "not an offered relic" }))
    end)
end)
