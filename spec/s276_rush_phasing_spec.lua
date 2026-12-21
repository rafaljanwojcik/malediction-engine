-- S276 (owner ruling 2026-12-21): Rush of Salvation against a Phasing defender.
--
-- Rush of Salvation: "As an opponent declares an attack against an ally, another ally may perform a move with
-- twice its SPD as long as it finishes that action nearby the defender. If it does, it absorbs the damage that
-- would be dealt to the defender."
-- Phasing: "Whenever a graze is scored against this unit, it prevents the damage."
--
-- Ruling: Phasing prevents the graze damage first; prevented damage is not damage "that would be dealt", so the
-- Rush runner absorbs nothing. A critical graze (natural 1) is not prevented by Phasing (owner, 2026-12-19), so the
-- runner still absorbs its 1. Relentless still beats both (no absorb, no prevention). The runner's OWN Phasing is
-- not part of the ruling: pinned as it was (the runner's Phasing prevents the graze it absorbs).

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
    if Templates and Templates.reset then
        Templates.reset()
    end
    if Terrain and Terrain.reset then
        Terrain.reset()
    end
    Spells.reset()
    SpellsSwift.reset()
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
    State._on_pending_decision = function() end
    -- d20 = 10: with acc 0 it GRAZES a DEF-15 unit and HITS a DEF-3 one.
    Combat._die_override = 10
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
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

local SHOOTER = { acc = 0, pow = "2/1", rng = 10, spd = 4, def = 3, hp = 20 }
local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local PHASING = { { name = "Phasing", level = 1 } }

local function with(stats, over)
    local out = {}
    for k, v in pairs(stats) do
        out[k] = v
    end
    for k, v in pairs(over or {}) do
        out[k] = v
    end
    return out
end

local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        max_health = 20,
        health = opts.health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        attachments = opts.attachments or {},
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function said(lines, needle)
    for _, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            return true
        end
    end
    return false
end

-- A (RNG 10) shoots D at x=11.4; B at x=13 runs to x=13.4, nearby D.
local RANGED_DEST = { 13.4, 1, 0 }
local function board(a_opts, d_opts, b_opts)
    unit("A", "player1", { 0, 1, 0 }, with({ stats = SHOOTER }, a_opts))
    unit("D", "player2", { 11.4, 1, 0 }, d_opts)
    unit("B", "player2", { 13, 1, 0 }, b_opts)
    assert.is_true(Combat.validate_ranged_attack("A", "D").valid, "PRECONDITION: the shot is legal")
end

---A's ranged attack on D, answered with Rush of Salvation (B runs nearby D).
local function rush_attack()
    assert.is_true(Actions.begin_activation("A").valid, "fixture: A activates")
    table.insert(State.players.player2.hand, "Rush of Salvation")
    State.players.player2.echo = 20
    local attack_event
    Events.on("on_attack_resolved", function(ev)
        attack_event = ev
    end, { source_id = "s276_spy" })
    local result
    Actions.perform_attack("A", "D", "ranged", function(r)
        result = r
    end)
    assert.is_table(State.pending_decision, "Rush of Salvation was not offered")
    State.resolve_decision({ card_name = "Rush of Salvation" })
    State.resolve_decision({ target_id = "B" })
    State.resolve_decision({ destination = RANGED_DEST })
    assert.is_table(result, "the attack never completed")
    assert.are.same(RANGED_DEST, State.units.B.position, "PRECONDITION: B ran")
    return result, attack_event
end

describe("S276 Rush of Salvation against a Phasing defender (owner ruling 2026-12-21)", function()
    it("a graze on a Phasing defender: Phasing prevents it, the runner absorbs nothing", function()
        board(nil, { stats = with(SOLDIER, { def = 15 }), skills = PHASING })
        local lines = capture_prints()
        local result, ev = rush_attack()
        assert.are.equal("graze", result.result_type)
        assert.are.equal(20, State.units.D.health, "the defender takes nothing")
        assert.are.equal(20, State.units.B.health, "the runner absorbs nothing: the damage was prevented")
        assert.is_true(said(lines, "[Phasing] D prevents the graze damage"), table.concat(lines, " | "))
        assert.is_false(said(lines, "absorbs 1 damage"), "no absorb line: " .. table.concat(lines, " | "))
        assert.is_nil(ev and ev.damage_absorber_id, "the event names no absorber")
    end)

    it("a critical graze on a Phasing defender is not prevented: the runner absorbs its 1", function()
        board(nil, { stats = with(SOLDIER, { def = 15 }), skills = PHASING })
        Combat._die_override = 1
        local result = rush_attack()
        assert.are.equal("crit_graze", result.result_type)
        assert.are.equal(20, State.units.D.health)
        assert.are.equal(19, State.units.B.health, "the critical graze's 1 lands on the runner")
    end)

    it("a hit on a Phasing defender: the runner absorbs it, as before", function()
        board(nil, { skills = PHASING })
        local result = rush_attack()
        assert.are.equal("hit", result.result_type)
        assert.are.equal(20, State.units.D.health)
        assert.are.equal(18, State.units.B.health)
    end)

    it("control: a graze on a defender without Phasing is absorbed by the runner", function()
        board(nil, { stats = with(SOLDIER, { def = 15 }) })
        local result = rush_attack()
        assert.are.equal("graze", result.result_type)
        assert.are.equal(20, State.units.D.health)
        assert.are.equal(19, State.units.B.health)
    end)

    it("unchanged: the runner's OWN Phasing prevents a graze it absorbs (defender without Phasing)", function()
        board(nil, { stats = with(SOLDIER, { def = 15 }) }, { skills = PHASING })
        local result = rush_attack()
        assert.are.equal("graze", result.result_type)
        assert.are.equal(20, State.units.D.health, "the defender is spared by the absorb")
        assert.are.equal(20, State.units.B.health, "the runner's own Phasing prevents the absorbed graze")
    end)

    it(
        "unchanged: Protection is not offered for a graze a Phasing defender prevents (it runs after Phasing)",
        function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("D", "player2", { 11.4, 1, 0 }, { skills = PHASING })
            unit("P", "player2", { 12.9, 1, 0 }, { skills = { { name = "Protection", level = 1 } } })
            assert.is_true(Movement.is_within("P", "D", 1), "PRECONDITION: the protector is nearby")
            local offers = 0
            State._decision_auto_resolver = function(d)
                if d.type == "damage_absorb" then
                    offers = offers + 1
                    return { absorb = true }
                end
                return nil
            end
            local function hit(result_type)
                Combat.apply_damage("D", 1, {
                    source = "attack",
                    source_unit_id = "A",
                    source_context = { attack_result = result_type, attack_type = "ranged" },
                }, function() end)
            end
            hit("graze")
            assert.are.equal(0, offers, "nothing to absorb: Phasing prevented it")
            assert.are.equal(20, State.units.P.health)
            assert.are.equal(20, State.units.D.health)
            hit("crit_graze")
            assert.are.equal(1, offers, "control: a critical graze is offered")
            assert.are.equal(19, State.units.P.health)
        end
    )

    it("Combat.phasing_prevents_attack, standalone: graze only, Phasing only, never for a Relentless dealer", function()
        -- Its three callers drop a Relentless absorber before asking, so the Relentless term is unreachable there;
        -- it keeps the predicate correct on its own (S276 fix round).
        unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
        unit("R", "player1", { 0, 1, 5 }, { skills = { { name = "Relentless", level = 1 } } })
        unit("D", "player2", { 11.4, 1, 0 }, { skills = PHASING })
        unit("N", "player2", { 11.4, 1, 5 })
        local function ctx(r)
            return { source_context = { attack_result = r } }
        end
        assert.is_true(Combat.phasing_prevents_attack("A", "D", ctx("graze")))
        assert.is_false(Combat.phasing_prevents_attack("A", "D", ctx("crit_graze")))
        assert.is_false(Combat.phasing_prevents_attack("A", "D", ctx("hit")))
        assert.is_false(Combat.phasing_prevents_attack("A", "N", ctx("graze")), "no Phasing")
        assert.is_false(Combat.phasing_prevents_attack("R", "D", ctx("graze")), "Relentless")
        assert.is_false(Combat.phasing_prevents_attack("A", "D", {}), "no attack result (a spell attack)")
        assert.is_false(Combat.phasing_prevents_attack("A", "D", nil), "no context at all")
    end)

    describe("Actions.apply_attack_damage (the free / skill / retaliation attacks' damage site)", function()
        local function ctx_of(result_type)
            return {
                source = "attack",
                source_unit_id = "A",
                source_context = { attack_result = result_type, attack_type = "ranged" },
            }
        end

        it("Relentless still beats both: no absorb and no Phasing, the graze lands on the defender", function()
            -- (Rush of Salvation is not even offered against a Relentless attacker; this is the damage site.)
            board({ skills = { { name = "Relentless", level = 1 } } }, { skills = PHASING })
            local got
            Actions.apply_attack_damage("A", "D", "B", { damage = 1 }, ctx_of("graze"), function(_, _, by)
                got = { by = by }
            end)
            assert.is_table(got, "on_done ran")
            assert.is_nil(got.by, "Relentless: the runner cannot absorb it")
            assert.are.equal(20, State.units.B.health)
            assert.are.equal(19, State.units.D.health, "Relentless: Phasing cannot prevent it")
        end)

        it("a graze on a Phasing defender: the absorber takes nothing", function()
            board(nil, { skills = PHASING })
            local got
            Actions.apply_attack_damage("A", "D", "B", { damage = 1 }, ctx_of("graze"), function(_, _, by)
                got = { by = by }
            end)
            assert.is_table(got, "on_done ran")
            assert.is_nil(got.by, "nothing was absorbed")
            assert.are.equal(20, State.units.B.health)
            assert.are.equal(20, State.units.D.health)
        end)

        it("a critical graze on a Phasing defender: the absorber takes it", function()
            board(nil, { skills = PHASING })
            local got
            Actions.apply_attack_damage("A", "D", "B", { damage = 1 }, ctx_of("crit_graze"), function(_, _, by)
                got = { by = by }
            end)
            assert.are.equal("B", got.by)
            assert.are.equal(19, State.units.B.health)
            assert.are.equal(20, State.units.D.health)
        end)
    end)
end)
