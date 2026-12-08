-- S50 -- CA-12 (the end-phase claim-order prompt has no owner) + CA-11 (two
-- defects inside an Adrenaline / Unstoppable Rush grant).
--
-- CA-12: `Endgame.process_end_phase` raised `end_phase_claim_order` with no
-- `player_key` -- the one pending decision without one. A bot loop keyed on "is
-- this prompt mine?" cannot route it, and main.lua's decision hook (`if d and
-- d.player_key and Bridge.switch_seat_for_player then ...`) never hands the seat
-- to the initiative holder. The raise now carries `player_key = State.initiative`.
-- `UI_Decision.show` still forces the prompt OWNER-LESS for badge / visibility /
-- click gate (pinned by spec/ui_spec.lua, untouched here).
--
-- CA-11 (a): a refused SKILL answer to `action_granted_ap_choose` used to
-- re-prompt silently, with no bound, and against a NARROWER filter than the
-- offer: `get_grantable_skills` hides spell_focus / battle_cry and the
-- cap_per_level skills (Curse / Pray), but the answer side accepted them. The
-- single owner of the exclusion is now `APSkills.grant_refusal(def, ap_budget)`;
-- a refused answer prints an amber line naming the skill and the reason and
-- re-prompts through the shared `_bounded_reraise`, and when that bound gives up
-- the grant closes exactly like `end_granted` -- ONCE, without raising
-- `State.note_decision_gave_up` (the flow continues).
--
-- CA-11 (b)+(c): `Actions.execute_granted_ap_action` debited the budget and set
-- `consumed` BEFORE dispatch, so three answers burned a paid grant with no
-- refund: an unsupported sub-action ("shift" is advertised but unhandled; any
-- unknown verb), a skill the unit lacks / an unknown skill (use_skill_from_grant
-- refuses BEFORE installing its refunding wrapper), and an excluded skill sent
-- through this door directly (executed outright). All now refuse BEFORE the
-- debit, leaving `ap_budget` and `consumed` untouched.
--
-- THE CONTRACT THESE EXAMPLES PIN (stable substrings, not whole sentences):
--   APSkills.grant_refusal(def, ap_budget) -> nil | reason
--     def == nil                              -> contains "unknown skill"
--     def.ap_cost > ap_budget                 -> contains "over budget"
--     picker target_filter (5 of them; spirit_ally_and_enemy is NOT one --
--       S50 Stage 1b V17 added it, fix round W1 reverted) -> "needs a picker"
--     effect spell_focus / battle_cry         -> contains "excluded from grants"
--     def.cap_per_level                       -> contains "per-level cap"
--   Actions.execute_granted_ap_action refusals (callback({valid=false, reason})):
--     sub_action not attack|move|skill        -> contains "unsupported sub-action"
--     skill refused by grant_refusal          -> contains grant_refusal's reason
--     skill the unit does not have            -> contains "lacks"
--     move whose destination is not a position -> contains "destination"
--     NOTE: the door's budget term is NOT grant_refusal's -- it passes
--     math.huge and reports an over-budget skill as "sub-action cost exceeds
--     AP budget", so at budget 1 a 2-AP picker skill reads "needs a picker" at
--     the door and "over budget" on the phases answer. Key on valid == false.
--   Phases refused skill answer: ONE printToAll line in REFUSAL_AMBER
--     ({ r = 1, g = 0.7, b = 0.4 }) containing the skill name AND the reason.
--     Refused terms on the answer side: grant_refusal's five, "skills
--     unavailable" (fail-closed, no APSkills.grant_refusal) and "lacks" (the
--     ally does not own the skill). A malformed destination answer shares the
--     same amber line, bound and close-once give-up.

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

-- phases.lua's MAX_UNRECOGNISED_REPROMPTS. A deterministic resubmitter is asked
-- once, then re-prompted this many times; the answer after that closes the grant.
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

---Record every printToAll line with its colour. Restored by _tts_mock.restore.
---@return table lines { {msg=string, color=table|nil}, ... }
local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg, color)
        table.insert(lines, { msg = tostring(msg), color = color })
    end
    return lines
end

---The line(s) containing every one of `needles` (plain find).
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

---Seed a player1 activation (the caster) and hand `ally_opts` an ap_action
---grant of `budget`, inside current_activation.granted_actions (where
---Actions.execute_granted_ap_action looks for it).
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
    State.current_phase = "action"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local res = Actions.begin_activation("s50_caster")
    assert.is_true(
        res and res.valid or false,
        "fixture: the caster's activation must open (second-cast trap): " .. tostring(res and res.reason)
    )
    local entry = { unit_id = ally, action = "ap_action", ap_budget = budget }
    table.insert(State.current_activation.granted_actions, entry)
    return entry, ally
end

local REASON_KEYS = {
    unknown = "unknown skill",
    budget = "over budget",
    picker = "needs a picker",
    excluded = "excluded from grants",
    cap = "per-level cap",
}

---Assert `reason` is THIS term's reason and no sibling's.
local function assert_reason_is(reason, key)
    assert.is_string(reason, "grant_refusal must return a reason string for the " .. key .. " term")
    for k, needle in pairs(REASON_KEYS) do
        if k == key then
            assert.is_truthy(
                string.find(reason, needle, 1, true),
                "expected the " .. key .. " reason ('" .. needle .. "'), got '" .. reason .. "'"
            )
        else
            assert.is_falsy(
                string.find(reason, needle, 1, true),
                "the " .. key .. " reason must not read as the " .. k .. " term: '" .. reason .. "'"
            )
        end
    end
end

-- =========================================================================
-- CA-12
-- =========================================================================

describe("S50 CA-12: end_phase_claim_order carries the initiative holder as player_key", function()
    before_each(function()
        reset_all()
        _G.printToAll = function() end
    end)

    ---Seed the smallest real end phase that reaches the claim-order raise: one
    ---husk, one player1 unit in claim range of it (an enemy in range would
    ---block the claim -- can_claim_relic step 5 -- and skip the prompt).
    local function seed_claimable_end_phase(initiative)
        State.current_phase = "end_phase"
        State.initiative = initiative
        State.add_test_husk({ husk_id = "s50_h1", position = { 0, 1, 0 } })
        State.add_test_unit({ unit_id = "s50_p1", owner = "player1", position = { 0.3, 1, 0.3 } })
    end

    for _, holder in ipairs({ "player1", "player2" }) do
        it("the raise names " .. holder .. " when " .. holder .. " holds initiative", function()
            seed_claimable_end_phase(holder)
            Endgame.process_end_phase(function() end)
            local d = State.pending_decision
            assert.is_not_nil(d, "fixture: the end phase must reach the claim-order prompt")
            assert.are.equal("end_phase_claim_order", d.type)
            assert.are.equal(holder, d.player_key)
            assert.are.equal(holder, d.context.initiative_player)
        end)
    end

    describe("through main.lua's real decision hook", function()
        local seat
        local handoffs
        local saved_player

        before_each(function()
            onLoad("")
            reset_all()
            -- reset_all clears the hook; reinstall the REAL one main.lua wires.
            onLoad("")
            assert.is_function(State._on_pending_decision, "fixture: onLoad must wire the decision hook")
            _G.printToAll = function() end

            seat = {
                Red = { color = "Red", seated = true, changeColor = function() end },
                Blue = { color = "Blue", seated = false, changeColor = function() end },
            }
            saved_player = _G.Player
            _G.Player = setmetatable({}, {
                __index = function(_, color)
                    return seat[color]
                end,
            })
            State.hot_seat = true

            handoffs = {}
            local real_switch = Bridge.switch_seat_for_player
            Bridge.switch_seat_for_player = function(pk)
                table.insert(handoffs, pk)
                return real_switch(pk)
            end
        end)

        after_each(function()
            _G.Player = saved_player
        end)

        it("hands the hot-seat human to the initiative holder's seat", function()
            local red_change = spy.on(seat.Red, "changeColor")
            seed_claimable_end_phase("player2")
            State.hot_seat = true
            Endgame.process_end_phase(function() end)
            assert.are.equal("end_phase_claim_order", State.pending_decision and State.pending_decision.type)
            assert.are.same({ "player2" }, handoffs)
            assert.spy(red_change).was.called(1)
            assert.are.equal("Blue", red_change.calls[1].vals[1])
        end)

        it("asks the seat hand-off for a bot initiative holder, which leaves the human where they are", function()
            local red_change = spy.on(seat.Red, "changeColor")
            seed_claimable_end_phase("player2")
            State.hot_seat = true
            State.bot_players.player2 = true
            Endgame.process_end_phase(function() end)
            assert.are.equal("end_phase_claim_order", State.pending_decision and State.pending_decision.type)
            -- The hook IS asked (the prompt now has an owner) ...
            assert.are.same({ "player2" }, handoffs)
            -- ... and the RP-9 guard inside switch_seat_for_player keeps the
            -- human out of the bot's seat (and out of its hand).
            assert.spy(red_change).was_not_called()
        end)
    end)
end)

-- =========================================================================
-- CA-11: APSkills.grant_refusal -- one example per term, real DEFINITIONS
-- =========================================================================

describe("S50 CA-11: APSkills.grant_refusal owns the grant exclusion, one term per example", function()
    before_each(function()
        reset_all()
    end)

    local function refusal(skill_name, budget)
        assert.is_function(APSkills.grant_refusal, "APSkills.grant_refusal(def, ap_budget) does not exist")
        local def = APSkills.DEFINITIONS[skill_name]
        if skill_name ~= nil then
            assert.is_table(def, "fixture: " .. tostring(skill_name) .. " must be a real DEFINITIONS entry")
        end
        return APSkills.grant_refusal(def, budget)
    end

    it("accepts a plain affordable skill (Smite, 2 AP, budget 2) -> nil", function()
        assert.is_function(APSkills.grant_refusal, "APSkills.grant_refusal(def, ap_budget) does not exist")
        assert.is_nil(APSkills.grant_refusal(APSkills.DEFINITIONS["Smite"], 2))
    end)

    it("unknown skill (def == nil)", function()
        assert.is_function(APSkills.grant_refusal, "APSkills.grant_refusal(def, ap_budget) does not exist")
        assert_reason_is(APSkills.grant_refusal(nil, 2), "unknown")
    end)

    it("over budget: Smite (2 AP, no picker, no exclusion, no cap) at budget 1", function()
        assert_reason_is(refusal("Smite", 1), "budget")
    end)

    -- Each picker skill fits a budget of 2, so ONLY the picker term can refuse.
    local PICKERS = {
        { "Teleport", "position" },
        { "Spell Recall", "discard_spell" },
        { "Reforge", "reforge" },
        { "Necromancy", "necromancy" },
        { "Call Spellbound", "call_spellbound" },
        -- S50 Stage 1b fix round (W1): Spirit Master is NOT a picker skill.
        -- V17 excluded it on the premise that the granted picker is
        -- single-select; it is not -- multi_target {max 2, min 2, distinct}
        -- drives the same accumulator inside and outside a grant. Pinned
        -- below ("Spirit Master is grantable").
    }
    for _, p in ipairs(PICKERS) do
        it("picker skill: " .. p[1] .. " (target_filter " .. p[2] .. ") at budget 2", function()
            assert.are.equal(p[2], APSkills.DEFINITIONS[p[1]].target_filter, "fixture drift")
            assert.is_true(APSkills.DEFINITIONS[p[1]].ap_cost <= 2, "fixture: must fit the budget")
            assert_reason_is(refusal(p[1], 2), "picker")
        end)
    end

    -- Spell Focus has no target_filter; Battle Cry's is other_allies (no picker).
    for _, e in ipairs({ { "Spell Focus", "spell_focus" }, { "Battle Cry", "battle_cry" } }) do
        it("excluded effect: " .. e[1] .. " (effect " .. e[2] .. ") at budget 2", function()
            local def = APSkills.DEFINITIONS[e[1]]
            assert.are.equal(e[2], def.effect, "fixture drift")
            assert.is_falsy(def.cap_per_level, "fixture: the cap term must not shadow this one")
            assert_reason_is(refusal(e[1], 2), "excluded")
        end)
    end

    for _, name in ipairs({ "Curse", "Pray" }) do
        it("per-level cap: " .. name .. " (1 AP, no target_filter) at budget 2", function()
            local def = APSkills.DEFINITIONS[name]
            assert.is_truthy(def.cap_per_level, "fixture drift")
            assert.is_nil(def.target_filter, "fixture: the picker term must not shadow this one")
            assert_reason_is(refusal(name, 2), "cap")
        end)
    end

    it("get_grantable_skills offers exactly what it did (filter now delegated)", function()
        -- Every real AP skill on one unit: the offer at budget 2 is the
        -- skills none of the five terms refuses, sorted by name. Measured on
        -- the pre-fix tree (HEAD dfc1377) -- a regression pin. S50 Stage 1b
        -- (V17) briefly removed "Spirit Master" from both lists; the fix round
        -- (W1) restored it: the granted picker is the same multi-target
        -- accumulator as the normal one, and Spirit Master now declares
        -- multi_target { max 2, min 2, distinct } (proxy + enemy).
        local skills = {}
        for name in pairs(APSkills.DEFINITIONS) do
            table.insert(skills, { name = name, level = 1 })
        end
        State.add_test_unit({ unit_id = "s50_all", owner = "player1", skills = skills })
        EffectRegistry.register_unit_skills("s50_all")
        local names = {}
        for _, e in ipairs(APSkills.get_grantable_skills("s50_all", 2)) do
            table.insert(names, e.skill_name)
        end
        -- S76 (D-3 batch 2) AMENDED: Feign Opening (1 AP) and Focused Blast
        -- (2 AP) are new AP skills with a plain unit-target picker
        -- (target_filter "skill_attack"), so none of the five terms refuses
        -- them -- delegated ruling GR-a (spec/s76_q1_spec.lua). The other
        -- four S76 skills stay out by the EXISTING terms: Fervor / Soul Tithe
        -- declare `slots` (the bespoke multi-slot picker), Overrun / Relocate
        -- are target_filter "position". The pin's intent is unchanged: every
        -- name here is one the terms let through, and nothing else.
        assert.are.same({
            "Bombardment",
            -- S205: Demand Spell (1 AP, the unit-target skill_attack picker) as Feign Opening.
            "Demand Spell",
            "Feign Opening",
            "Focused Blast",
            "Heal",
            "Onslaught",
            "Overwhelm",
            "Smite",
            "Spirit Master",
            "Swap Spellbound",
            "Sweep",
            -- S202: Tremor (1 AP, no target) is an AP skill no term refuses, so a
            -- granted AP action may use it.
            "Tremor",
            "Wild Strike",
        }, names)
        local at_one = {}
        for _, e in ipairs(APSkills.get_grantable_skills("s50_all", 1)) do
            table.insert(at_one, e.skill_name)
        end
        -- S76: Feign Opening costs 1 AP, so it fits a budget of 1; Focused
        -- Blast (2 AP) does not.
        assert.are.same(
            -- S202: + Tremor (1 AP); S205: + Demand Spell (1 AP)
            {
                "Bombardment",
                "Demand Spell",
                "Feign Opening",
                "Heal",
                "Spirit Master",
                "Swap Spellbound",
                "Sweep",
                "Tremor",
                "Wild Strike",
            },
            at_one
        )
    end)

    it("Spirit Master is grantable (W1: not a picker skill; two-target multi_target)", function()
        local def = APSkills.DEFINITIONS["Spirit Master"]
        assert.is_nil(APSkills.grant_refusal(def, 1))
        assert.are.same({ max = 2, min = 2, distinct = true }, def.multi_target)
    end)
end)

-- =========================================================================
-- CA-11 (b)+(c): Actions.execute_granted_ap_action refuses BEFORE the debit
-- =========================================================================

describe("S50 CA-11: Actions.execute_granted_ap_action refuses before it debits the grant", function()
    before_each(function()
        reset_all()
        _G.printToAll = function() end
    end)

    ---Run the door once and return the (single) callback result.
    local function run(ally, sub, params)
        local calls, result = 0, nil
        Actions.execute_granted_ap_action(ally, sub, params, function(r)
            calls = calls + 1
            result = r
        end)
        assert.are.equal(1, calls, "the door must call back exactly once")
        return result
    end

    local function assert_untouched(entry, budget)
        assert.are.equal(budget, entry.ap_budget, "the refused sub-action burned AP from the grant")
        assert.is_falsy(entry.consumed, "the refused sub-action consumed the grant")
    end

    -- S151 (amended on purpose): a shift is now a door arm, allowed only on a
    -- grant whose text carries `allow_shift` (Unstoppable Rush, Last Wail,
    -- Entrap the Mind). This seeded grant carries none, so it is still refused
    -- before the debit -- for the flag now, no longer as "unsupported".
    it("(b) shift with budget 2 >= its cost on a grant without allow_shift is refused, grant untouched", function()
        local entry, ally = seed_grant(2)
        local r = run(ally, "shift", { destination = { 1, 1, 0 } })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "does not allow a shift", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
    end)

    it("(b) an arbitrary unknown sub-action is refused, grant untouched", function()
        local entry, ally = seed_grant(2)
        local r = run(ally, "dance", {})
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "unsupported sub-action", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
    end)

    it("(c) a skill the unit lacks is refused, grant untouched", function()
        local entry, ally = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        local r = run(ally, "skill", { skill_name = "Smite", targets = {} })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "lacks", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
    end)

    it("(c) an unknown skill name is refused, grant untouched", function()
        local entry, ally = seed_grant(2)
        local r = run(ally, "skill", { skill_name = "No Such Skill", targets = {} })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "unknown skill", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
    end)

    it("(c) an excluded-effect skill the unit HAS (Spell Focus) is refused at this door too", function()
        local entry, ally = seed_grant(2, { skills = { { name = "Spell Focus", level = 1 } } })
        local r = run(ally, "skill", { skill_name = "Spell Focus", targets = {} })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "excluded from grants", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
    end)

    it("(c) a per-level-cap skill the unit HAS (Curse) is refused at this door too", function()
        local entry, ally = seed_grant(2, { skills = { { name = "Curse", level = 1 } } })
        local r = run(ally, "skill", { skill_name = "Curse", targets = {} })
        assert.is_false(r.valid)
        assert.is_truthy(string.find(r.reason or "", "per-level cap", 1, true), tostring(r.reason))
        assert_untouched(entry, 2)
    end)

    it("(V5) a non-string skill_name is named by its TYPE in the reason, never stringified", function()
        local entry, ally = seed_grant(2)
        local r = run(ally, "skill", { skill_name = {}, targets = {} })
        assert.is_false(r.valid)
        assert.are.equal("<table>: unknown skill", r.reason)
        assert_untouched(entry, 2)
    end)

    -- V10 (S50 fix round): Movement.distance did arithmetic on the missing
    -- coordinate AFTER the debit -- the throw escaped, the grant was burned and
    -- the callback never ran. Every shape below used to throw.
    local BAD_DESTINATIONS = {
        { "a string", "here" },
        { "a number", 5 },
        { "an empty table", {} },
        { "a non-numeric coordinate", { "a", 1, 0 } },
        { "an array missing z", { 1, 1 } },
        { "a keyed table missing z", { x = 1, y = 1 } },
    }
    for _, case in ipairs(BAD_DESTINATIONS) do
        it("(V10) a move to " .. case[1] .. " is refused BEFORE the debit, callback called once", function()
            local entry, ally = seed_grant(2)
            local before = State.units[ally].position
            local r = run(ally, "move", { destination = case[2] })
            assert.is_false(r.valid)
            assert.is_truthy(string.find(r.reason or "", "destination", 1, true), tostring(r.reason))
            assert_untouched(entry, 2)
            assert.are.equal(before, State.units[ally].position, "the refused move moved the unit")
        end)
    end

    -- S50 Stage 1b (G2): the y term on its own. Every BAD_DESTINATIONS shape
    -- above is missing x or z (or is not a table), so dropping
    -- `type(py) == "number"` left the whole list green. These two have x and z
    -- and lack ONLY y.
    for _, case in ipairs({
        { "an array whose y is nil", { 1, nil, 2 } },
        { "a keyed table missing y", { x = 1, z = 2 } },
    }) do
        it("(G2) a move to " .. case[1] .. " is refused BEFORE the debit, callback called once", function()
            local entry, ally = seed_grant(2)
            local before = State.units[ally].position
            local r = run(ally, "move", { destination = case[2] })
            assert.is_false(r.valid)
            assert.is_truthy(string.find(r.reason or "", "destination", 1, true), tostring(r.reason))
            assert_untouched(entry, 2)
            assert.are.equal(before, State.units[ally].position, "the refused move moved the unit")
        end)
    end

    -- S50 Stage 1b (G1): the door's fail-closed guard. With no
    -- APSkills.grant_refusal loaded the door must refuse, not call a nil.
    describe("(G1) with no APSkills.grant_refusal loaded", function()
        local saved_apskills

        before_each(function()
            saved_apskills = _G.APSkills
        end)

        after_each(function()
            _G.APSkills = saved_apskills
        end)

        it("a skill sub-action is refused as 'skills unavailable', grant untouched", function()
            -- The ally OWNS Heal and a wounded ally is in range, so neither
            -- the lacks check nor the resolver can be what refuses.
            local entry, ally = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
            State.add_test_unit({
                unit_id = "s50_wounded",
                owner = "player1",
                position = { 0, 1, 1.5 },
                max_health = 8,
            })
            State.units["s50_wounded"].health = 2
            _G.APSkills = { DEFINITIONS = { Heal = saved_apskills.DEFINITIONS["Heal"] } }
            local r = run(ally, "skill", { skill_name = "Heal", targets = { "s50_wounded" } })
            _G.APSkills = saved_apskills
            assert.is_false(r.valid)
            assert.is_truthy(string.find(r.reason or "", "skills unavailable", 1, true), tostring(r.reason))
            assert_untouched(entry, 2)
            assert.are.equal(2, State.units["s50_wounded"].health)
        end)
    end)

    it("(V10) the keyed {x=, y=, z=} shape is still accepted (Movement reads both shapes)", function()
        local entry, ally = seed_grant(2)
        local r = run(ally, "move", { destination = { x = 2, y = 1, z = 0 } })
        assert.is_true(r.valid, tostring(r.reason))
        local x = Movement.xz(State.units[ally].position)
        assert.are.equal(2, x)
        assert.is_true(entry.consumed)
    end)

    it("(pin) an over-budget skill (Smite at budget 1) is still refused, grant untouched", function()
        local entry, ally = seed_grant(1, { skills = { { name = "Smite", level = 1 } } })
        local r = run(ally, "skill", { skill_name = "Smite", targets = {} })
        assert.is_false(r.valid)
        assert_untouched(entry, 1)
    end)

    -- ---------------- no regression: the three legal sub-actions ----------------

    it("(pin) a legal granted attack still resolves and consumes the grant", function()
        Combat._die_override = 20
        local entry, ally = seed_grant(2, { stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 } })
        State.add_test_unit({
            unit_id = "s50_foe",
            owner = "player2",
            position = { 0.5, 1, 0 },
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 0, hp = 20 },
        })
        Engagement.update()
        local r = run(ally, "attack", { target_id = "s50_foe", attack_type = "melee" })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(State.units["s50_foe"].health < 20)
        assert.is_true(entry.consumed)
    end)

    it("(pin) a legal granted move still resolves and consumes the grant", function()
        local entry, ally = seed_grant(2)
        local r = run(ally, "move", { destination = { 2, 1, 0 } })
        assert.is_true(r.valid, tostring(r.reason))
        assert.are.equal(2, State.units[ally].position[1])
        assert.is_true(entry.consumed)
    end)

    it("(pin) a legal granted skill (Heal) still resolves and consumes the grant", function()
        local entry, ally = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
        State.add_test_unit({ unit_id = "s50_wounded", owner = "player1", position = { 0, 1, 1.5 }, max_health = 8 })
        State.units["s50_wounded"].health = 2
        local r = run(ally, "skill", { skill_name = "Heal", targets = { "s50_wounded" } })
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_true(State.units["s50_wounded"].health > 2)
        assert.is_true(entry.consumed)
    end)
end)

-- =========================================================================
-- CA-11 (a): the phases answer side
-- =========================================================================

describe("S50 CA-11: a refused skill answer to action_granted_ap_choose", function()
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
        assert.are.equal(
            "action_granted_ap_choose",
            State.pending_decision and State.pending_decision.type,
            "fixture: the sub-activation prompt must be up"
        )
    end

    ---Answer once by hand; assert the refusal printed + re-prompted, grant open.
    local function assert_refused_on_answer(entry, skill_name, reason_needle)
        start(entry)
        State.resolve_decision({ action = "skill", skill_name = skill_name })
        local hits = lines_with(lines, { skill_name, reason_needle })
        assert.are.equal(
            1,
            #hits,
            "expected ONE printed refusal naming '" .. skill_name .. "' and '" .. reason_needle .. "'"
        )
        assert.is_true(is_amber(hits[1].color), "the refusal must use REFUSAL_AMBER")
        assert.are.equal(
            "action_granted_ap_choose",
            State.pending_decision and State.pending_decision.type,
            "a refused answer must re-prompt the sub-activation"
        )
        assert.is_falsy(entry.consumed, "the refused answer consumed the grant")
        assert.is_falsy(entry.skipped, "one refused answer must not close the grant")
        assert.are.equal(2, entry.ap_budget)
        assert.are.equal(0, continues)
    end

    it("a picker skill (Teleport) prints its refusal and re-prompts, grant open", function()
        local entry = seed_grant(2, { skills = { { name = "Teleport", level = 1 } } })
        assert_refused_on_answer(entry, "Teleport", "needs a picker")
    end)

    it("an unknown skill prints its refusal and re-prompts, grant open", function()
        local entry = seed_grant(2)
        assert_refused_on_answer(entry, "No Such Skill", "unknown skill")
    end)

    it("Curse (per-level cap) is now refused on ANSWER, not only hidden from the offer", function()
        local entry = seed_grant(2, { skills = { { name = "Curse", level = 1 } } })
        assert_refused_on_answer(entry, "Curse", "per-level cap")
    end)

    it("Pray (per-level cap) is now refused on ANSWER", function()
        local entry = seed_grant(2, { skills = { { name = "Pray", level = 1 } } })
        assert_refused_on_answer(entry, "Pray", "per-level cap")
    end)

    it("Spell Focus (excluded effect) is now refused on ANSWER", function()
        local entry = seed_grant(2, { skills = { { name = "Spell Focus", level = 1 } } })
        assert_refused_on_answer(entry, "Spell Focus", "excluded from grants")
    end)

    it("Battle Cry (excluded effect) is now refused on ANSWER", function()
        local entry = seed_grant(2, { skills = { { name = "Battle Cry", level = 1 } } })
        -- A second ally, so the old path's other_allies picker WOULD open.
        State.add_test_unit({ unit_id = "s50_friend", owner = "player1", position = { 0, 1, 1.5 } })
        assert_refused_on_answer(entry, "Battle Cry", "excluded from grants")
    end)

    local MELEE_STATS = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 }

    local function add_foe()
        State.add_test_unit({
            unit_id = "s50_foe",
            owner = "player2",
            position = { 0.5, 1, 0 },
            health = 20,
            max_health = 20,
            stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 0, hp = 20 },
        })
        Engagement.update()
    end

    ---A wounded ally in Heal range (the picker has a real target).
    local function add_wounded()
        State.add_test_unit({ unit_id = "s50_wounded", owner = "player1", position = { 0, 1, 1.5 }, max_health = 8 })
        State.units["s50_wounded"].health = 2
    end

    ---The answer was refused ON THE CHOOSE PROMPT: one amber line naming both
    ---needles, the choose prompt still up (NOT the skill picker), grant intact.
    local function assert_refused_inline(entry, budget, needles)
        local hits = lines_with(lines, needles)
        assert.are.equal(1, #hits, "expected ONE printed refusal naming " .. table.concat(needles, " + "))
        assert.is_true(is_amber(hits[1].color), "the refusal must use REFUSAL_AMBER")
        assert.are.equal(
            "action_granted_ap_choose",
            State.pending_decision and State.pending_decision.type,
            "the answer must be refused on the choose prompt, not reach the skill picker"
        )
        assert.are.equal(budget, entry.ap_budget)
        assert.is_falsy(entry.consumed)
        assert.is_falsy(entry.skipped)
        assert.are.equal(0, continues)
    end

    it("(V1) a skill the ally LACKS (Smite, ally has Heal) is refused on answer, not at the picker", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } }, stats = MELEE_STATS })
        add_foe()
        start(entry)
        State.resolve_decision({ action = "skill", skill_name = "Smite" })
        assert_refused_inline(entry, 2, { "Smite", "lacks" })
    end)

    it("(V1) a resubmitter of a skill the ally lacks hits the bound and the grant closes ONCE", function()
        local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } }, stats = MELEE_STATS })
        add_foe()
        local asked = 0
        State._decision_auto_resolver = function(d)
            if d.type == "action_granted_ap_choose" then
                asked = asked + 1
                return { action = "skill", skill_name = "Smite" }
            elseif d.type == "action_granted_ap_skill_target" then
                return { target_id = "s50_foe" }
            end
            return nil
        end
        local gave_up_before = State._decision_gave_up_count or 0
        Phases._run_granted_ap_action(entry, function()
            continues = continues + 1
        end)
        assert.are.equal(1, continues, "the bound must close the grant exactly once")
        assert.are.equal(MAX_REPROMPTS + 1, asked)
        assert.is_true(entry.skipped)
        assert.are.equal(2, entry.ap_budget)
        assert.are.equal(gave_up_before, State._decision_gave_up_count or 0)
    end)

    it("(V2) the answer-side BUDGET term: Smite (owned, foe in reach) at budget 1 is refused on answer", function()
        -- The ally owns Smite and a foe is in reach, so with the budget term
        -- dropped the picker WOULD open: only that term can refuse this.
        local entry = seed_grant(1, { skills = { { name = "Smite", level = 1 } }, stats = MELEE_STATS })
        add_foe()
        start(entry)
        State.resolve_decision({ action = "skill", skill_name = "Smite" })
        assert_refused_inline(entry, 1, { "Smite", "over budget" })
    end)

    it("(V5) a non-string skill_name is labelled by its TYPE, never stringified", function()
        local entry = seed_grant(2)
        start(entry)
        State.resolve_decision({ action = "skill", skill_name = {} })
        assert_refused_inline(entry, 2, { "<table>: unknown skill" })
    end)

    describe("(V3) with no APSkills.grant_refusal loaded", function()
        local saved_apskills, saved_execute
        local executed

        before_each(function()
            saved_apskills = _G.APSkills
            saved_execute = Actions.execute_granted_ap_action
            executed = false
            -- The REAL Heal definition, but no grant_refusal: the answer side
            -- must fail CLOSED rather than accept.
            local heal = saved_apskills.DEFINITIONS["Heal"]
            _G.APSkills = {
                DEFINITIONS = { Heal = heal },
                get_grantable_skills = function()
                    return {}
                end,
            }
            Actions.execute_granted_ap_action = function()
                executed = true
            end
        end)

        after_each(function()
            _G.APSkills = saved_apskills
            Actions.execute_granted_ap_action = saved_execute
        end)

        it("a skill answer is refused as 'skills unavailable' and never reaches the door", function()
            -- The ally OWNS Heal and a wounded ally is in range, so neither the
            -- lacks check nor an empty picker can be what refuses.
            local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
            add_wounded()
            start(entry)
            State.resolve_decision({ action = "skill", skill_name = "Heal" })
            assert.is_false(executed, "the fail-closed default let the answer through to the door")
            assert_refused_inline(entry, 2, { "Heal", "skills unavailable" })
        end)
    end)

    describe("(V1 hardening) the granted skill picker", function()
        local saved_execute

        before_each(function()
            saved_execute = Actions.execute_granted_ap_action
            Actions.execute_granted_ap_action = function(_uid, _sub, _params, cb)
                cb({ valid = false, reason = "stub door refusal" })
            end
        end)

        after_each(function()
            Actions.execute_granted_ap_action = saved_execute
        end)

        it("prints the door's refusal reason in amber before looping back", function()
            local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
            add_wounded()
            start(entry)
            State.resolve_decision({ action = "skill", skill_name = "Heal" })
            assert.are.equal("action_granted_ap_skill_target", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ target_id = "s50_wounded" })
            local hits = lines_with(lines, { "Heal", "stub door refusal" })
            assert.are.equal(1, #hits, "a refusal at the door must never be silent")
            assert.is_true(is_amber(hits[1].color))
            assert.are.equal("action_granted_ap_choose", State.pending_decision and State.pending_decision.type)
        end)
    end)

    describe("(V11) a malformed destination answer", function()
        it("is refused with an amber line and re-prompts; the callback does not throw", function()
            local entry = seed_grant(2)
            start(entry)
            State.resolve_decision({ destination = "here" })
            assert.are.equal(
                0,
                #lines_with(lines, { "decision callback failed" }),
                "the decision callback threw (G1: decision callbacks must never throw)"
            )
            assert_refused_inline(entry, 2, { "destination", "re-prompting" })
        end)

        -- S50 Stage 1b (G3): the answer side's y term on its own -- x and z
        -- present, ONLY y missing, in both shapes.
        for _, case in ipairs({
            { "an array whose y is nil", { 1, nil, 2 } },
            { "a keyed table missing y", { x = 1, z = 2 } },
        }) do
            it("(G3) " .. case[1] .. " is refused with the amber line and re-prompts", function()
                local entry = seed_grant(2)
                start(entry)
                State.resolve_decision({ destination = case[2] })
                assert.are.equal(0, #lines_with(lines, { "decision callback failed" }))
                assert_refused_inline(entry, 2, { "destination", "re-prompting" })
            end)
        end

        -- S50 Stage 1b (G4): the keyed-shape branch. Forcing the array read
        -- refuses a LEGAL keyed answer as malformed.
        it("(G4) a LEGAL keyed destination { x =, y =, z = } is a granted move through the real door", function()
            local entry, ally = seed_grant(2)
            start(entry)
            State.resolve_decision({ destination = { x = 2, y = 1, z = 0 } })
            assert.are.equal(0, #lines_with(lines, { "destination", "re-prompting" }))
            local x = Movement.xz(State.units[ally].position)
            assert.are.equal(2, x)
            assert.is_true(entry.consumed)
            assert.are.equal(1, continues)
        end)

        it("a resubmitter hits the bound and the grant closes ONCE, without a give-up signal", function()
            local entry = seed_grant(2)
            local asked = 0
            State._decision_auto_resolver = function(d)
                if d.type == "action_granted_ap_choose" then
                    asked = asked + 1
                    return { destination = { 1, 1 } }
                end
                return nil
            end
            local gave_up_before = State._decision_gave_up_count or 0
            Phases._run_granted_ap_action(entry, function()
                continues = continues + 1
            end)
            assert.are.equal(1, continues, "the bound must close the grant exactly once")
            assert.are.equal(MAX_REPROMPTS + 1, asked)
            assert.is_true(entry.skipped)
            assert.is_falsy(entry.consumed)
            assert.are.equal(2, entry.ap_budget)
            assert.are.equal(gave_up_before, State._decision_gave_up_count or 0)
            assert.are.equal(0, #lines_with(lines, { "decision callback failed" }))
        end)
    end)

    describe("a deterministic resubmitter", function()
        it("hits the bound and the grant closes ONCE, without a give-up signal", function()
            local entry = seed_grant(2, { skills = { { name = "Teleport", level = 1 } } })
            local asked = 0
            State._decision_auto_resolver = function(d)
                if d.type == "action_granted_ap_choose" then
                    asked = asked + 1
                    return { action = "skill", skill_name = "Teleport" }
                end
                return nil
            end
            local gave_up_before = State._decision_gave_up_count or 0

            Phases._run_granted_ap_action(entry, function()
                continues = continues + 1
            end)

            assert.are.equal(1, continues, "the bound must close the grant exactly once")
            assert.are.equal(MAX_REPROMPTS + 1, asked, "asked once, re-prompted MAX times, then closed")
            assert.is_true(entry.skipped, "closed exactly like end_granted")
            assert.is_falsy(entry.consumed)
            assert.are.equal(2, entry.ap_budget)
            assert.is_nil(Phases._action_mode)
            assert.are.equal(
                gave_up_before,
                State._decision_gave_up_count or 0,
                "the flow CONTINUES -- note_decision_gave_up means 'the callback will never run'"
            )
            assert.are.equal(MAX_REPROMPTS, #lines_with(lines, { "Teleport", "needs a picker" }))
        end)

        it("a fresh grant after a give-up gets its re-prompts back (the raise joins the streak protocol)", function()
            local entry1 = seed_grant(2, { skills = { { name = "Teleport", level = 1 } } })
            State._decision_auto_resolver = function(d)
                if d.type == "action_granted_ap_choose" then
                    return { action = "skill", skill_name = "Teleport" }
                end
                return nil
            end
            Phases._run_granted_ap_action(entry1, function()
                continues = continues + 1
            end)
            assert.are.equal(1, continues, "fixture: the first grant must close through the bound")

            -- Second grant to the same ally: one bad answer, then end early.
            local entry2 = { unit_id = "s50_ally", action = "ap_action", ap_budget = 2 }
            table.insert(State.current_activation.granted_actions, entry2)
            local script = { { action = "skill", skill_name = "Teleport" }, "end_granted" }
            local asked = 0
            State._decision_auto_resolver = function(d)
                if d.type == "action_granted_ap_choose" then
                    asked = asked + 1
                    return script[asked]
                end
                return nil
            end
            local printed_before = #lines_with(lines, { "Teleport", "needs a picker" })
            Phases._run_granted_ap_action(entry2, function()
                continues = continues + 1
            end)

            assert.are.equal(2, asked, "the first refusal on a FRESH grant must re-prompt, not close")
            assert.are.equal(printed_before + 1, #lines_with(lines, { "Teleport", "needs a picker" }))
            assert.are.equal(2, continues)
            assert.is_true(entry2.skipped)
            assert.are.equal(2, entry2.ap_budget)
        end)
    end)

    describe("(pin) legal answers still work through the real door", function()
        it("a granted attack resolves and ends the sub-activation", function()
            Combat._die_override = 20
            local entry = seed_grant(2, { stats = { acc = 5, pow = "4/2", rng = 0, spd = 4, def = 3, hp = 10 } })
            State.add_test_unit({
                unit_id = "s50_foe",
                owner = "player2",
                position = { 0.5, 1, 0 },
                health = 20,
                max_health = 20,
                stats = { acc = 0, pow = "1/1", rng = 0, spd = 4, def = 0, hp = 20 },
            })
            Engagement.update()
            start(entry)
            State.resolve_decision({ target_id = "s50_foe", attack_type = "melee" })
            assert.is_true(State.units["s50_foe"].health < 20)
            assert.is_true(entry.consumed)
            assert.are.equal(1, continues)
        end)

        it("a granted move resolves and ends the sub-activation", function()
            local entry, ally = seed_grant(2)
            start(entry)
            State.resolve_decision({ destination = { 2, 1, 0 } })
            assert.are.equal(2, State.units[ally].position[1])
            assert.is_true(entry.consumed)
            assert.are.equal(1, continues)
        end)

        it("a granted Heal goes through its target picker, resolves and ends the sub-activation", function()
            local entry = seed_grant(2, { skills = { { name = "Heal", level = 1 } } })
            State.add_test_unit({
                unit_id = "s50_wounded",
                owner = "player1",
                position = { 0, 1, 1.5 },
                max_health = 8,
            })
            State.units["s50_wounded"].health = 2
            start(entry)
            State.resolve_decision({ action = "skill", skill_name = "Heal" })
            assert.are.equal(
                "action_granted_ap_skill_target",
                State.pending_decision and State.pending_decision.type,
                "a legal targeted skill must open its picker"
            )
            State.resolve_decision({ target_id = "s50_wounded" })
            assert.is_true(State.units["s50_wounded"].health > 2)
            assert.is_true(entry.consumed)
            assert.are.equal(1, continues)
        end)
    end)
end)

-- =========================================================================
-- CA-11 (d): one copy of the exclusion
-- =========================================================================

describe("S50 CA-11: the exclusion has ONE owner", function()
    local function read(path)
        local f = assert(io.open(path, "r"), "cannot open " .. path)
        local s = f:read("*a")
        f:close()
        return s
    end

    it("phases.lua no longer carries its own _GRANT_EXOTIC_TARGET and asks APSkills.grant_refusal", function()
        local src = read("lua/phases.lua")
        assert.is_falsy(string.find(src, "_GRANT_EXOTIC_TARGET", 1, true), "phases.lua still has the duplicate table")
        assert.is_truthy(string.find(src, "APSkills.grant_refusal", 1, true))
    end)

    it("effects/skills.lua no longer says to keep a phases.lua copy in sync", function()
        local src = read("lua/effects/skills.lua")
        assert.is_falsy(string.find(src, "KEEP IN SYNC with phases.lua", 1, true))
    end)
end)
