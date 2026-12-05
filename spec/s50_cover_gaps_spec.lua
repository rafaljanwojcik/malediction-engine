-- S50 Stage 1b round 2, Part 1 -- the cover gaps the independent verifier
-- measured (verify.uncovered items 1-14): guards that existed in source but
-- whose mutation left the whole suite green.
--
-- Each example drives the REAL function with REAL APSkills.DEFINITIONS /
-- CARD_DB shapes, and is chosen so ONLY the guard under test can produce the
-- asserted outcome (a sibling gate that would refuse the same input first is
-- named in the example and avoided). The mutation each one turns red is named
-- in the example's title (verifier ids: A = actions.lua, M = movement.lua,
-- P = phases.lua, E = endgame.lua, B = bidding.lua).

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

-- phases.lua's MAX_UNRECOGNISED_REPROMPTS; Endgame / Bidding mirror it.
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
    Bidding._die_roll_fn = nil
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
end

---A player1 caster activation plus an ap_action grant of `budget` for a
---melee ally at the origin carrying `skills`.
local function seed_grant(budget, skills)
    add_unit("s50_caster", "player1", { 0, 1, 10 })
    add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS, skills = skills })
    open_activation("s50_caster")
    local entry = { unit_id = "s50_ally", action = "ap_action", ap_budget = budget }
    table.insert(State.current_activation.granted_actions, entry)
    return entry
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
-- Items 1-3 -- the granted Actions door's skill-target context (W2 (3))
-- =========================================================================

describe("S50 cover: the granted door's skill-target bounds (W2 (3))", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    ---The ally with `skill` and one foe base to base with it.
    local function seed(skill)
        local entry = seed_grant(2, { { name = skill, level = 1 } })
        add_foe("s50_e1", { 1.5, 1, 0 })
        Engagement.update()
        assert.is_true(Combat.validate_melee_attack("s50_ally", "s50_e1").valid, "fixture: e1 must be in reach")
        return entry
    end

    it("item 1 (A19): Onslaught with FOUR targets is refused by the door's max -- the resolver has no cap", function()
        -- Onslaught is multi_target { max 3, min 1, distinct false }: repeats
        -- are legal, so only the COUNT can refuse {e1 x4}; its resolver loops
        -- targets[i] until nil and would make 4 attacks.
        assert.are.same({ max = 3, min = 1, distinct = false }, APSkills.DEFINITIONS["Onslaught"].multi_target)
        local entry = seed("Onslaught")
        local r = run_door(
            "s50_ally",
            "skill",
            { skill_name = "Onslaught", targets = { "s50_e1", "s50_e1", "s50_e1", "s50_e1" } }
        )
        assert.is_false(r.valid, "four Onslaught attacks went through the door")
        assert.is_truthy(string.find(r.reason or "", "wrong number of targets", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
        assert.are.equal(20, State.units["s50_e1"].health)
    end)

    it("item 2 (A18): Sweep {e1, e1} is refused by the DOOR's distinct term, not the resolver's", function()
        -- The Sweep resolver refuses the same pair ("sweep targets must be
        -- different") and refunds, so only the reason tells the two apart.
        local entry = seed("Sweep")
        local r = run_door("s50_ally", "skill", { skill_name = "Sweep", targets = { "s50_e1", "s50_e1" } })
        assert.is_false(r.valid)
        assert.are.equal("Sweep: repeats a target", r.reason)
        assert_untouched(entry, 2)
    end)

    it("item 2 (A20): Sweep {e1} is refused by the DOOR's min term, not the resolver's", function()
        local entry = seed("Sweep")
        local r = run_door("s50_ally", "skill", { skill_name = "Sweep", targets = { "s50_e1" } })
        assert.is_false(r.valid)
        assert.are.equal("Sweep: wrong number of targets", r.reason)
        assert_untouched(entry, 2)
    end)

    ---Heal on a VALID wounded ally: everything but the missing picker
    ---functions would accept it, so only the fail-closed branch can refuse.
    local function seed_heal()
        local entry = seed_grant(2, { { name = "Heal", level = 1 } })
        add_unit("s50_wounded", "player1", { 0, 1, 1.5 }, { max_health = 8 })
        State.units["s50_wounded"].health = 2
        return entry
    end

    local function with_phases(replacement, fn)
        local real = _G.Phases
        _G.Phases = replacement
        local ok, r = pcall(fn)
        _G.Phases = real
        assert.is_true(ok, "the door threw: " .. tostring(r))
        return r
    end

    it("item 3 (A21): with Phases missing the door fails CLOSED -- nobody healed", function()
        local entry = seed_heal()
        local r = with_phases({}, function()
            return run_door("s50_ally", "skill", { skill_name = "Heal", targets = { "s50_wounded" } })
        end)
        assert.is_false(r.valid)
        assert.are.equal("Heal: target check unavailable", r.reason)
        assert_untouched(entry, 2)
        assert.are.equal(2, State.units["s50_wounded"].health)
    end)

    it("item 3 (A22): with the picker functions missing the door fails CLOSED -- nobody healed", function()
        local entry = seed_heal()
        local r = with_phases({ _skill_needs_target = Phases._skill_needs_target }, function()
            return run_door("s50_ally", "skill", { skill_name = "Heal", targets = { "s50_wounded" } })
        end)
        assert.is_false(r.valid)
        assert.are.equal("Heal: target check unavailable", r.reason)
        assert_untouched(entry, 2)
        assert.are.equal(2, State.units["s50_wounded"].health)
    end)

    it("(pin) the same Heal through the real Phases heals", function()
        local entry = seed_heal()
        local r = run_door("s50_ally", "skill", { skill_name = "Heal", targets = { "s50_wounded" } })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(entry.consumed)
        assert.is_true(State.units["s50_wounded"].health > 2)
        assert.are.equal(0, #amber_lines(lines))
    end)
end)

-- =========================================================================
-- Items 4-5 -- non-finite destinations (W5)
-- =========================================================================

describe("S50 cover: non-finite destinations (W5)", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
    end)

    it("item 4 (P36): _granted_destination fails CLOSED when Movement.finite_xyz is missing", function()
        -- A finite, in-reach destination: only the missing helper can refuse.
        local entry = seed_grant(2)
        local continues = 0
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        local real = Movement.finite_xyz
        Movement.finite_xyz = nil
        local ok, err = pcall(State.resolve_decision, { destination = { 1, 1, 0 } })
        Movement.finite_xyz = real
        assert.is_true(ok, tostring(err))
        local hits = lines_with(lines, { "destination", "not a position" })
        assert.are.equal(1, #hits, "the check failed open")
        assert.is_true(is_amber(hits[1].color))
        assert.are.same({ 0, 1, 0 }, State.units["s50_ally"].position)
        assert_untouched(entry, 2)
        assert.are.equal("action_granted_ap_choose", pending_type())
        assert.are.equal(0, continues)
    end)

    -- Every production caller pre-filters through finite_xyz, so these call
    -- validate_move directly: its y terms are its own (distance is x/z only).
    for _, case in ipairs({
        { "M14: a +inf y", { 1, math.huge, 1 } },
        { "M15: a -inf y", { 1, -math.huge, 1 } },
        { "M16: a keyed NaN y", { x = 1, y = 0 / 0, z = 1 } },
    }) do
        it("item 5 (" .. case[1] .. ") in reach is refused as 'not a position'", function()
            add_unit("s50_m", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
            local r = Movement.validate_move("s50_m", case[2])
            assert.is_false(r.valid)
            assert.are.equal("not a position", r.reason)
        end)
    end

    it("(pin) a finite keyed destination in reach is still valid", function()
        add_unit("s50_m", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        local r = Movement.validate_move("s50_m", { x = 1, y = 1, z = 1 })
        assert.is_true(r.valid, tostring(r.reason))
    end)
end)

-- =========================================================================
-- Item 6 -- W7's resubmission-run resets
-- =========================================================================

describe("S50 cover: every non-resubmission answer resets the W7 run", function()
    local lines
    local continues
    local D = { 20, 1, 0 } -- well-formed, out of reach

    before_each(function()
        reset_all()
        lines = capture_prints()
        continues = 0
        Combat._die_override = 20
        Combat._die_override_persist = true
    end)

    local function drop(dest)
        State.resolve_decision({ destination = { dest[1], dest[2], dest[3] } })
    end

    local function start_ap(entry)
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
    end

    ---D, D, D (run 2), `interleave`, D, D: with the reset the run is 2 again;
    ---without it the last D is the 4th consecutive resubmission and closes.
    local function assert_open_after(entry, interleave)
        start_ap(entry)
        for _ = 1, 3 do
            drop(D)
        end
        interleave()
        drop(D)
        drop(D)
        assert.is_falsy(entry.closed, "the run was not reset: the grant closed")
        assert.are.equal("action_granted_ap_choose", pending_type())
        assert.are.equal(0, continues)
    end

    it("item 6 (P38): a malformed destination inside a run resets it", function()
        local entry = seed_grant(2)
        assert_open_after(entry, function()
            State.resolve_decision({ destination = { 0 / 0, 1, 0 } })
            assert.are.equal(1, #lines_with(lines, { "not a position" }), "fixture: the malformed answer")
        end)
    end)

    it("item 6 (P39): a VALID destination inside a run resets it (the door then refuses it)", function()
        -- A valid destination consumes the grant (the door marks it consumed
        -- after ONE sub-action), so the run can only continue past it when the
        -- door refuses the move it was handed -- a door refusal re-arms and
        -- step()s back onto the same tracker.
        local entry = seed_grant(2)
        local real = Actions.execute_granted_ap_action
        Actions.execute_granted_ap_action = function(uid, s, params, cb)
            if s == "move" then
                cb({ valid = false, reason = "s50 door refusal" })
                return
            end
            return real(uid, s, params, cb)
        end
        finally(function()
            Actions.execute_granted_ap_action = real
        end)
        assert_open_after(entry, function()
            drop({ 1, 1, 0 })
            assert.are.equal(1, #lines_with(lines, { "s50 door refusal" }), "fixture: the valid move reached the door")
        end)
    end)

    it("item 6 (P50): an answer carrying BOTH target_id and destination resets the run", function()
        -- The attack branch handles it (target_id first), so it is not a move.
        local entry = seed_grant(2)
        assert_open_after(entry, function()
            State.resolve_decision({ target_id = "s50_nobody", destination = { D[1], D[2], D[3] } })
            assert.are.equal(1, #lines_with(lines, { "not a valid target" }), "fixture: refused as an attack")
        end)
    end)

    it("item 6 (P68): action_granted_choose -- an attack answer inside a run resets it", function()
        add_unit("s50_caster", "player1", { 0, 1, 10 })
        add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
        add_foe("s50_far", { 20, 1, 20 })
        open_activation("s50_caster")
        local entry = { unit_id = "s50_ally", action = "attack_or_move" }
        table.insert(State.current_activation.granted_actions, entry)
        Phases._prompt_granted_choice(entry, function()
            continues = continues + 1
        end)
        for _ = 1, 3 do
            drop(D)
        end
        State.resolve_decision({ target_id = "s50_far", attack_type = "melee" })
        assert.are.equal(1, #lines_with(lines, { "not a valid target" }), "fixture: refused as an attack")
        drop(D)
        drop(D)
        assert.is_falsy(entry.skipped, "the run was not reset: the grant was declined")
        assert.are.equal("action_granted_choose", pending_type())
        assert.are.equal(0, continues)
    end)
end)

-- =========================================================================
-- Item 7 -- door re-arms on the standalone granted attack prompts
-- =========================================================================

describe("S50 cover: a door refusal on a standalone granted prompt re-arms (W9 (2))", function()
    local continues

    before_each(function()
        reset_all()
        capture_prints()
        continues = 0
    end)

    for _, p in ipairs({
        { "P56", "_prompt_granted_attack", "action_granted_attack_target", "attack" },
        { "P66", "_prompt_granted_choice", "action_granted_choose", "attack_or_move" },
    }) do
        local mid, fn, dtype, kind = p[1], p[2], p[3], p[4]

        it(
            "item 7 (" .. mid .. "): " .. dtype .. " -- door refusals alternating with counted ones stay bounded",
            function()
                add_unit("s50_caster", "player1", { 0, 1, 10 })
                add_unit("s50_ally", "player1", { 0, 1, 0 }, { stats = MELEE_STATS })
                add_foe("s50_fa", { 1.5, 1, 0 })
                add_foe("s50_far", { 20, 1, 0 })
                Engagement.update()
                open_activation("s50_caster")
                local entry = { unit_id = "s50_ally", action = kind }
                table.insert(State.current_activation.granted_actions, entry)
                local real = Actions.execute_granted_attack
                Actions.execute_granted_attack = function(_uid, _tid, _at, cb)
                    cb({ valid = false, reason = "s50 door refusal" })
                end
                finally(function()
                    Actions.execute_granted_attack = real
                end)
                local asked = 0
                State._decision_auto_resolver = function(d)
                    if d.type == dtype then
                        asked = asked + 1
                        if asked % 2 == 1 then
                            return { target_id = "s50_far", attack_type = "melee" } -- unpainted: counted
                        end
                        return { target_id = "s50_fa", attack_type = "melee" } -- painted: door-refused
                    end
                    return nil
                end
                local gave_up_before = State._decision_gave_up_count or 0
                Phases[fn](entry, function()
                    continues = continues + 1
                end)
                State._decision_auto_resolver = nil
                assert.are.equal(
                    gave_up_before,
                    State._decision_gave_up_count or 0,
                    "stopped by the depth cap, not the bound"
                )
                assert.are.equal(1, continues)
                assert.are.equal(2 * MAX_REPROMPTS + 1, asked)
                assert.is_true(entry.skipped)
                assert.is_falsy(entry.consumed)
            end
        )
    end
end)

-- =========================================================================
-- Item 8 -- Everkeep's give-up never swaps an unoffered relic (W17)
-- =========================================================================

describe("S50 cover: everkeep_reliquary's give-up (W17)", function()
    before_each(function()
        reset_all()
        capture_prints()
        add_unit("s50_ek", "player1", { 0, 1, 0 }, { attachments = { "Everkeep Reliquary" } })
        State.relic_display = { "Fang of the Damned" }
        State.relic_deck = {}
        open_activation("s50_ek")
    end)

    it("item 8 (P98): the bound-reaching answer names a relic IN the display but never offered -- a pass", function()
        -- The re-raise re-offers the live display, so the unoffered name is
        -- added AFTER the last raise copied it: in the display (found_idx set),
        -- not offered.
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "everkeep_reliquary" then
                asked = asked + 1
                if asked == MAX_REPROMPTS + 1 then
                    State._decision_auto_resolver = nil
                    table.insert(State.relic_display, "Spelleater Mask")
                    return { relic_name = "Spelleater Mask" }
                end
                return { relic_name = "Nope" }
            end
            return nil
        end
        Phases._prompt_relic_swap("s50_ek", "Everkeep Reliquary")
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.are.same({ "Everkeep Reliquary" }, State.units["s50_ek"].attachments, "the unoffered relic was swapped")
        assert.are.same({ "Fang of the Damned", "Spelleater Mask" }, State.relic_display)
        assert.is_true(State.current_activation.everkeep_used, "the give-up must behave as a pass")
        assert.are.equal("action_choose_action", pending_type())
    end)
end)

-- =========================================================================
-- Items 9-12 -- relic_claim (W15)
-- =========================================================================

describe("S50 cover: relic_claim answers (W15)", function()
    local lines
    local done

    local function relic_name()
        local names = {}
        for name, data in pairs(CARD_DB) do
            if data.card_type == "relic" then
                table.insert(names, name)
            end
        end
        table.sort(names)
        return names[1]
    end

    before_each(function()
        reset_all()
        lines = capture_prints()
        done = 0
        State.current_phase = "end_phase"
        State.add_test_unit({ unit_id = "s50_p1u", owner = "player1", position = { 0, 1, 0 } })
        State.add_test_unit({ unit_id = "s50_p2u", owner = "player2", position = { 20, 1, 20 } })
        State.add_test_husk({ husk_id = "s50_h1", position = { 0, 1, 0 } })
        State.add_test_husk({ husk_id = "s50_h2", position = { 20, 1, 20 } })
        State.relic_display = { relic_name() }
        State.relic_deck = {}
    end)

    local function start(other_passed)
        Endgame._claiming_round("player1", "player2", false, other_passed or false, function()
            done = done + 1
        end)
        local d = State.pending_decision
        assert.are.equal("relic_claim", d and d.type)
        assert.are.equal("player1", d.player_key)
        return d
    end

    for _, case in ipairs({
        { "E02", "nil", nil },
        { "E03", "false", false },
        { "E04", "the string 'pass'", "pass" },
    }) do
        it("item 9 (" .. case[1] .. "): S121: " .. case[2] .. " is a pass, and a pass is REFUSED", function()
            -- S121: July 2026 RB p16 "A unit must claim a relic if all four of these conditions are true"; FAQ p14
            -- RELICS "Can a unit intentionally not claim a relic even though it is able to? A: No."
            start()
            State.resolve_decision(case[3])
            local d = State.pending_decision
            assert.are.equal("relic_claim", d and d.type)
            assert.are.equal("player1", d.player_key, "the same seat is re-prompted: the claim is mandatory")
            assert.are.equal(1, #lines_with(lines, { "must claim" }))
        end)
    end

    it("item 10 (E07): the opponent's unit on a husk THIS player's claimable lists is refused", function()
        -- At the raise only s50_p1u can claim s50_h1 (an enemy near a husk
        -- blocks it). The board then changes under the prompt: s50_p1u leaves,
        -- s50_p2u stands on s50_h1 and could claim it -- so only the unit term
        -- of the membership check can refuse {s50_p2u, s50_h1}.
        local d = start()
        assert.are.equal("s50_h1", d.context.claimable[1].husk_id, "fixture: the claimable pair")
        State.units["s50_p1u"].position = { -20, 1, -20 }
        State.units["s50_p2u"].position = { 0, 1, 0 }
        Engagement.update()
        assert.is_true(Endgame.can_claim_relic("s50_p2u", "s50_h1").valid, "fixture: p2u could claim h1")
        State.resolve_decision({
            unit_id = "s50_p2u",
            husk_id = "s50_h1",
            source = { type = "display", relic_name = State.relic_display[1] },
        })
        assert.are.equal(0, #State.units["s50_p2u"].attachments, "the opponent's unit claimed on player1's prompt")
        assert.is_truthy(State.husks["s50_h1"], "the husk was consumed by the opponent's claim")
        assert.are.equal(1, #lines_with(lines, { "not one of this player's claimable" }))
        -- (The re-raise recomputes claims from the changed board: player1 now
        -- has none, so the prompt moves on -- correct, and not what is tested.)
    end)

    it("item 11 (E08): an own unit with an UNLISTED husk is refused by membership, not by claim_relic", function()
        -- claim_relic would refuse it too ("unit too far from husk"), so only
        -- the reason text separates the two.
        -- S193 (online fix 5.2): debug output; the [decision] trace is gated behind Config.DEBUG_BEACONS
        local prev_beacons = Config.DEBUG_BEACONS
        Config.DEBUG_BEACONS = true
        finally(function()
            Config.DEBUG_BEACONS = prev_beacons
        end)
        start()
        State.resolve_decision({
            unit_id = "s50_p1u",
            husk_id = "s50_h2",
            source = { type = "display", relic_name = State.relic_display[1] },
        })
        local hits = lines_with(lines, { "relic_claim", "not one of this player's claimable" })
        assert.are.equal(1, #hits)
        assert.is_true(is_amber(hits[1].color))
    end)

    it(
        "item 12 (E14): S121: after a refusal re-raise a pass is refused too; the claim then moves the turn on",
        function()
            -- S121: July 2026 RB p16 "A unit must claim a relic if all four of these conditions are true"; FAQ p14
            -- RELICS "Can a unit intentionally not claim a relic even though it is able to? A: No."
            start(true) -- player2 has already passed
            State.resolve_decision(1)
            assert.are.equal(
                "player1",
                State.pending_decision and State.pending_decision.player_key,
                "fixture: re-prompt"
            )
            State.resolve_decision({ pass = true })
            assert.are.equal(0, done, "a pass cannot end the round while a claim is possible")
            assert.are.equal("player1", State.pending_decision and State.pending_decision.player_key)
            State.resolve_decision({
                unit_id = "s50_p1u",
                husk_id = "s50_h1",
                source = { type = "display", relic_name = State.relic_display[1] },
            })
            assert.are.equal(1, #State.units["s50_p1u"].attachments, "the claim was made")
            assert.are.equal(
                "player2",
                State.pending_decision and State.pending_decision.player_key,
                "and the turn moved on"
            )
        end
    )
end)

-- =========================================================================
-- Item 13 -- the setup bid's p2 re-raise keeps player1's card (W16)
-- =========================================================================

describe("S50 cover: a refused player2 setup bid keeps player1's card (W16)", function()
    local CHEAP = "Amulet of Vigor"
    local DEAR = "Andravon"

    before_each(function()
        reset_all()
        capture_prints()
    end)

    it("item 13 (B17): p1 held, p2 unheld, p2 held -> both cards banished, player1 wins with its card", function()
        State.players.player1.hand = { DEAR }
        State.players.player2.hand = { CHEAP }
        Bidding.start_setup_bid(function() end)
        State.resolve_decision(DEAR)
        State.resolve_decision(DEAR) -- player2 does not hold it
        assert.are.equal("player2", State.pending_decision and State.pending_decision.player_key, "fixture: re-prompt")
        State.resolve_decision(CHEAP)
        if _tts_mock and _tts_mock.flush_waits then
            _tts_mock.flush_waits()
        end
        assert.are.same({}, State.players.player1.hand, "player1's bid card was lost by the re-raise")
        assert.are.same({ DEAR }, State.players.player1.banish)
        assert.are.same({ CHEAP }, State.players.player2.banish)
        local d = State.pending_decision
        assert.are.equal("setup_bid_choice", d and d.type)
        assert.are.equal("player1", d.player_key, "the comparison did not use player1's card")
    end)
end)

-- =========================================================================
-- Item 14 -- use_fang's post-self-damage failure path (W9 (4))
-- =========================================================================

describe("S50 cover: use_fang when the self-damage's reaction removes the target", function()
    local lines

    before_each(function()
        reset_all()
        lines = capture_prints()
        Combat._die_override = 20
    end)

    it("item 14 (A26, A27): valid=true, attack_failed, the undo point already cleared", function()
        -- No production subscriber reacts to the bearer's bare self-damage by
        -- removing another unit (nothing listens on on_damage_dealt; the bare
        -- 2-arg apply_damage seeds no continuations), so a minimal registered
        -- handler stands in for such a reaction.
        add_unit("s50_fang", "player1", { 0, 1, 0 }, {
            health = 10,
            max_health = 10,
            attachments = { "Fang of the Damned" },
            stats = MELEE_STATS,
        })
        add_foe("s50_near", { 0.5, 1, 0 })
        Engagement.update()
        open_activation("s50_fang")
        assert.is_true(Combat.validate_melee_attack("s50_fang", "s50_near").valid, "fixture: pre-check must pass")
        Events.on("on_damage_dealt", function(p)
            if p.target_id == "s50_fang" then
                State.units["s50_near"] = nil
            end
        end, { source_id = "s50_cover_remove_target" })
        State.push_undo()
        assert.is_true(State.undo_available, "fixture: an undo point exists")
        local calls, r = 0, nil
        Actions.use_fang("s50_fang", "s50_near", "melee", function(x)
            calls = calls + 1
            r = x
        end)
        assert.are.equal(1, calls)
        assert.is_true(r.valid, "the post-damage failure must report the spent cost as valid")
        assert.is_true(r.attack_failed)
        assert.is_falsy(State.undo_available, "the paid self-damage stayed rewindable")
        assert.are.equal(7, State.units["s50_fang"].health)
        assert.is_true(State.current_activation.fang_used)
        assert.are.equal(1, #lines_with(lines, { "Fang of the Damned", "already applied" }))
    end)
end)
