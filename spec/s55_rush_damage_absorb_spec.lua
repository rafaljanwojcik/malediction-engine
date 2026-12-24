-- S55 -- R-S55-1: Rush of Salvation absorbs the DAMAGE, not the attack.
--
-- Owner ruling (2026-10-04): "it shouldn't be full retarget, just reassign
-- damage to a different unit." The card: "...it absorbs the damage that would
-- be dealt to the defender." So the attack is resolved against the DECLARED
-- defender exactly as declared -- roll vs the defender's DEF, the defender's
-- on-hit reactions, Knockback pushes the defender, hit tracking keyed to the
-- defender, the chat line says "A vs <defender>" -- and only the damage lands
-- on the absorber.
--
--   * R-S55-1   the absorber takes the damage; everything else is the defender's
--   * R-S55-1a  overflow to the defender, split as Protection / Vexillum do:
--               absorb = min(damage, absorber.health), overflow = damage - absorb
--   * R-S55-1b  both portions go through Combat.apply_damage -- the absorber's
--               own prevention applies to `absorb`, the defender's to `overflow`;
--               the split is computed from the RAW figure before either pipeline
--   * R-S55-1c  absorber gone by damage time -> damage falls back onto the
--               defender; a Shifting Winds redirect AFTER Rush answered for the
--               original defender -> the absorb is dropped with one chat line
--   * R-S54-3   unchanged: the absorber is never re-validated by geometry
--
-- The resolver answers by writing `damage_absorber_id` + `absorb_for_id` into
-- the trigger context; `new_target_id` is Shifting Winds' alone from S55 on.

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
    -- d20 = 10: with acc 0 it HITS a DEF-3 unit and GRAZES a DEF-15 one.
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

-- A shooter (RNG 10, hit 2 / graze 1) and a soldier (melee 2/1).
local SHOOTER = { acc = 0, pow = "2/1", rng = 10, spd = 4, def = 3, hp = 20 }
local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }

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

---add_test_unit gives every unit guid "guid_<id>"; the mock's
---getObjectFromGUID answers every guid, so Bridge.get_base_radius reads 0.75"
---and every distance below is rim-to-rim (G6): centres 1.5" apart touch.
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

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function count_lines(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function joined(lines)
    return table.concat(lines, " | ")
end

---Drive A's attack on D through the REAL attack_declared window, answer with
---Rush of Salvation (absorber B runs to `dest`), and return the attack result
---plus the on_attack_resolved event and the callback count.
---@return table result, table attack_event, number callback_calls
local function rush_attack(attack_type, dest)
    open_activation("A")
    table.insert(State.players.player2.hand, "Rush of Salvation")
    State.players.player2.echo = 20

    local attack_event
    Events.on("on_attack_resolved", function(ev)
        attack_event = ev
    end, { source_id = "s55_spy" })

    local result
    local calls = 0
    Actions.perform_attack("A", "D", attack_type, function(r)
        calls = calls + 1
        result = r
    end)
    assert.is_table(State.pending_decision, "Rush of Salvation was not offered")
    State.resolve_decision({ card_name = "Rush of Salvation" })
    assert.are.equal("action_select_spell_target", State.pending_decision.type)
    State.resolve_decision({ target_id = "B" })
    assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
    State.resolve_decision({ destination = dest })

    assert.is_table(result, "the attack never completed")
    assert.is_true(result.valid)
    assert.is_falsy(result.cancelled, "a legal Rush must never cancel the attack")
    return result, attack_event, calls
end

-- The D1 geometry: A (RNG 10) shoots D at x=11.4 (rim 9.9). B at x=13 runs
-- 0.4 inch to x=13.4: nearby D (rim 0.5), 11.9 rim from A -- beyond RNG, so
-- R-S54-3 stays visible in every ranged case here (no re-validation).
local RANGED_DEST = { 13.4, 1, 0 }
local function ranged_board(a_opts, d_opts, b_opts)
    unit("A", "player1", { 0, 1, 0 }, with({ stats = SHOOTER }, a_opts))
    unit("D", "player2", { 11.4, 1, 0 }, d_opts)
    unit("B", "player2", { 13, 1, 0 }, b_opts)
    assert.is_true(Combat.validate_ranged_attack("A", "D").valid, "PRECONDITION: the shot is legal")
end

-- Melee geometry: A at the origin, D adjacent at x=1.6 (rim 0.1). B starts at
-- (3.5, 1.5) and runs to (1.2, 2.0): 2.04 centre from D (rim 0.54, nearby) and
-- 2.33 centre from A (rim 0.83 -- INSIDE A's melee range, so a Counterattack
-- of B's would pass the §15 range gate if it were ever queued).
local MELEE_DEST = { 1.2, 1, 2.0 }
local function melee_board(a_opts, d_opts, b_opts)
    unit("A", "player1", { 0, 1, 0 }, a_opts)
    unit("D", "player2", { 1.6, 1, 0 }, d_opts)
    unit("B", "player2", { 3.5, 1, 1.5 }, b_opts)
    assert.is_true(Combat.validate_melee_attack("A", "D").valid, "PRECONDITION: the swing is legal")
end

describe("S55 Rush of Salvation absorbs the damage (R-S55-1)", function()
    -- =====================================================================
    -- 0. The resolver's context contract
    -- =====================================================================
    describe("0. rush_absorb writes damage_absorber_id, never new_target_id", function()
        it("0a. a legal absorb names the absorber and the defender it ran to", function()
            ranged_board()
            local ctx = { attacker_id = "A", target_id = "D", attack_type = "ranged" }
            SpellsSwift._swift_resolvers["rush_absorb"](
                Spells.DEFINITIONS["Rush of Salvation"],
                { "B", RANGED_DEST },
                "player2",
                ctx
            )
            assert.are.same(RANGED_DEST, State.units.B.position, "PRECONDITION: B ran")
            assert.are.equal("B", ctx.damage_absorber_id)
            assert.are.equal("D", ctx.absorb_for_id)
            assert.is_nil(ctx.new_target_id, "Rush is not a retarget (R-S55-1)")
        end)

        it("0b. a refused cast writes neither key", function()
            ranged_board()
            local ctx = { attacker_id = "A", target_id = "D", attack_type = "ranged" }
            -- 5b: no destination, no move, no absorb.
            SpellsSwift._swift_resolvers["rush_absorb"](
                Spells.DEFINITIONS["Rush of Salvation"],
                { "B" },
                "player2",
                ctx
            )
            assert.is_nil(ctx.damage_absorber_id)
            assert.is_nil(ctx.absorb_for_id)
            assert.is_nil(ctx.new_target_id)
        end)
    end)

    -- =====================================================================
    -- A1/A2. The roll is against the DEFENDER's DEF
    -- =====================================================================
    describe("A1. the roll compares against the defender's DEF", function()
        it("A1a. DEF 3 defender / DEF 15 absorber, d20=10: a HIT on D whose damage lands on B", function()
            ranged_board(nil, nil, { stats = with(SHOOTER, { def = 15 }) })
            local lines = capture_prints()
            local result = rush_attack("ranged", RANGED_DEST)

            assert.are.equal(3, result.def, "the DEF in the result is the DEFENDER's")
            assert.are.equal("hit", result.result_type)
            assert.are.equal(20, State.units.D.health, "the defender's health is untouched")
            assert.are.equal(18, State.units.B.health, "the absorber took the hit's 2 damage")
            assert.are.equal(
                1,
                count_lines(lines, "A vs D"),
                "the chat line names the defender; saw: " .. joined(lines)
            )
            assert.are.equal(0, count_lines(lines, "A vs B"))
            assert.are.equal(1, count_lines(lines, "def=3"))
            assert.are.equal(1, count_lines(lines, "absorbs 2 damage"), "one absorb line; saw: " .. joined(lines))
        end)

        it("A1b. DEF 15 defender / DEF 1 absorber, d20=10: a GRAZE on D; the graze damage still lands on B", function()
            ranged_board(nil, { stats = with(SOLDIER, { def = 15 }) }, { stats = with(SOLDIER, { def = 1 }) })
            local result = rush_attack("ranged", RANGED_DEST)

            assert.are.equal(15, result.def)
            assert.are.equal("graze", result.result_type, "d20=10 against DEF 15 is a graze, not the absorber's hit")
            assert.are.equal(20, State.units.D.health)
            assert.are.equal(19, State.units.B.health, "the graze's 1 damage was absorbed")
        end)

        it("A2. a result with no damage hurts nobody; the absorber still ran (the move is unconditional)", function()
            ranged_board({ stats = with(SHOOTER, { pow = "2/0" }) }, { stats = with(SOLDIER, { def = 15 }) })
            local lines = capture_prints()
            local result, attack_event = rush_attack("ranged", RANGED_DEST)

            assert.are.equal("graze", result.result_type)
            assert.are.equal(0, result.damage)
            assert.are.equal(20, State.units.D.health)
            assert.are.equal(20, State.units.B.health)
            assert.are.same(RANGED_DEST, State.units.B.position, "B ran anyway")
            assert.are.equal(
                0,
                count_lines(lines, "absorbs"),
                "nothing to absorb, no absorb line; saw: " .. joined(lines)
            )
            assert.is_nil(attack_event.damage_absorber_id, "nothing was absorbed, the event says so")
        end)
    end)

    -- =====================================================================
    -- A3. The DEFENDER's on-hit reactions fire, not the absorber's
    -- =====================================================================
    describe("A3. on-hit reactions belong to the defender", function()
        it("A3. D's Counterattack fires; B's (in range, hit never scored against it) does not", function()
            melee_board(
                nil,
                { skills = { { name = "Counterattack", level = 1 } } },
                { skills = { { name = "Counterattack", level = 1 } } }
            )
            local retaliators = {}
            Events.on("on_retaliation_resolved", function(ev)
                table.insert(retaliators, ev.retaliator_id)
            end, { source_id = "s55_ret_spy" })

            local result, attack_event = rush_attack("melee", MELEE_DEST)

            assert.are.equal("hit", result.result_type, "PRECONDITION: the swing hit")
            assert.are.same(MELEE_DEST, State.units.B.position, "PRECONDITION: B ran")
            assert.is_true(Movement.is_within("A", "B", Config.MELEE_RANGE), "PRECONDITION: B ended inside A's reach")
            assert.are.same({ "D" }, retaliators, "exactly the defender counterattacked")
            assert.are.same({ "D" }, attack_event.retaliators)
            assert.is_true(State.units.A.health < 20, "D's counterattack landed on A")
        end)
    end)

    -- =====================================================================
    -- A4. Overflow (R-S55-1a) and the absorber's defeat
    -- =====================================================================
    describe("A4. overflow to the defender; the absorber's defeat is a defeat by this attack", function()
        local function big_hit()
            -- pow 7/0: a hit deals 7.
            return { stats = with(SHOOTER, { pow = "7/0" }) }
        end

        it(
            "A4. absorber HP 3, damage 7: B absorbs all 7 and is defeated by A (mastery paid); D takes nothing",
            function()
                -- S126: AMENDED BY THE JULY 2026 FAQ p22, RUSH OF SALVATION: "Q: If I play
                -- this spell, can the unit absorb more damage than its health? A: Yes."
                -- (overrides R-S55-1a's up-to-health split): the absorber takes the
                -- WHOLE figure and nothing overflows to the defender.
                ranged_board(big_hit(), nil, { health = 3, card_name = "Stitched Corpse" })
                assert.are.equal(
                    2,
                    CARD_DB["Stitched Corpse"].echo_cost,
                    "PRECONDITION: the fixture card is worth 2 mastery"
                )
                local defeats = {}
                Events.on("on_unit_defeated", function(ev)
                    table.insert(defeats, { ev.unit_id, ev.killer_id })
                end, { source_id = "s55_defeat_spy" })
                local lines = capture_prints()
                local p1_mastery = State.players.player1.mastery or 0

                local result, attack_event = rush_attack("ranged", RANGED_DEST)

                assert.are.equal(7, result.damage, "PRECONDITION: the hit deals 7")
                assert.is_nil(State.units.B, "the absorber was processed through process_defeat")
                assert.are.same({ { "B", "A" } }, defeats, "one defeat, credited to the attacker")
                assert.are.equal(p1_mastery + 2, State.players.player1.mastery, "mastery moved to the attacker's owner")
                assert.are.equal(20, State.units.D.health, "nothing overflowed to the defender")
                assert.is_true(attack_event.defeated, "a kill by this attack is a kill")
                assert.is_true(result.defeated)
                assert.is_false(attack_event.defender_defeated)
                assert.is_true(attack_event.absorber_defeated)
                assert.are.equal("B", attack_event.damage_absorber_id)
                assert.are.equal(1, count_lines(lines, "absorbs 7 damage"), "saw: " .. joined(lines))
                assert.are.equal(0, count_lines(lines, "overflows"), "saw: " .. joined(lines))
            end
        )

        it("A4b. absorber HP 3, defender HP 2, damage 7: only the absorber falls; the tail runs ONCE", function()
            -- S126: AMENDED BY THE JULY 2026 FAQ p22, RUSH OF SALVATION: "Q: If I play
            -- this spell, can the unit absorb more damage than its health? A: Yes."
            -- (overrides R-S55-1a's up-to-health split): the absorber takes the
            -- WHOLE figure and nothing overflows to the defender.
            ranged_board(big_hit(), { health = 2, card_name = "Stitched Corpse" }, {
                health = 3,
                card_name = "Stitched Corpse",
            })
            local defeats = {}
            Events.on("on_unit_defeated", function(ev)
                table.insert(defeats, ev.unit_id)
            end, { source_id = "s55_defeat_spy" })
            local p1_mastery = State.players.player1.mastery or 0
            local resolved = 0
            Events.on("on_attack_resolved", function()
                resolved = resolved + 1
            end, { source_id = "s55_resolved_count" })

            local _, attack_event, calls = rush_attack("ranged", RANGED_DEST)

            assert.is_nil(State.units.B)
            assert.are.equal(2, State.units.D.health, "the defender took nothing")
            assert.are.same({ "B" }, defeats, "the absorber only")
            assert.are.equal(p1_mastery + 2, State.players.player1.mastery)
            assert.are.equal(1, calls, "the attack callback ran exactly once")
            assert.are.equal(1, resolved, "on_attack_resolved fired exactly once")
            assert.is_true(attack_event.defeated)
            assert.is_false(attack_event.defender_defeated)
            assert.is_true(attack_event.absorber_defeated)
        end)

        it("A4c. absorber HP >= damage: the defender takes nothing and no overflow line prints", function()
            ranged_board(big_hit())
            local lines = capture_prints()

            local _, attack_event = rush_attack("ranged", RANGED_DEST)

            assert.are.equal(13, State.units.B.health)
            assert.are.equal(20, State.units.D.health)
            assert.is_false(attack_event.defeated)
            assert.are.equal(1, count_lines(lines, "absorbs 7 damage"), "saw: " .. joined(lines))
            assert.are.equal(0, count_lines(lines, "overflow"), "saw: " .. joined(lines))
        end)
    end)

    -- =====================================================================
    -- A5/A6. R-S55-1c -- the absorb is for THE defender it ran to
    -- =====================================================================
    describe("A5. absorber gone before damage lands", function()
        it("A5. the damage falls back onto the defender", function()
            ranged_board({ stats = with(SHOOTER, { pow = "7/0" }) })
            -- A pre-damage reaction removes the absorber (the s54 E1 shape).
            Events.on("on_attack_hit_pre_damage", function(ev)
                if ev.attacker_id == "A" then
                    State.units.B = nil
                end
            end, { source_id = "s55_vanish" })

            local result, attack_event = rush_attack("ranged", RANGED_DEST)

            assert.are.equal("hit", result.result_type)
            assert.are.equal(13, State.units.D.health, "the defender took the full 7")
            assert.is_false(attack_event.defeated)
            assert.is_nil(attack_event.damage_absorber_id, "nothing was absorbed, the event says so")
        end)
    end)

    describe("A6. Shifting Winds and Rush of Salvation in ONE attack_declared window (real chain re-check)", function()
        -- Only the target's owner answers attack_declared, but the window's
        -- chain re-check (spells_swift.lua, `after_reactive`) re-opens the SAME
        -- window with the SAME context after each answer, so one seat holding
        -- both cards plays them in either order. Z sits inside Winds' 6" ring
        -- of D and is a legal shot for A.
        -- Z at (10, 4): 4.24 centre from D (rim 2.74, inside the 6" ring), rim
        -- 9.27 from A (legal at RNG 10). B runs (13, 0) -> (12.3, 4.4): 2.33 from Z
        -- (rim 0.83, nearby), 4.46 travelled (SPD 4 -> 8), and the straight path's
        -- closest approach to D is 1.58 -- a diagonal towards x=8 swept D's base.
        local WINDS_DEST = { 12.3, 1, 4.4 }
        local function winds_board()
            ranged_board({ stats = with(SHOOTER, { pow = "7/0" }) })
            unit("Z", "player2", { 10, 1, 4 })
            assert.is_true(Combat.validate_ranged_attack("A", "Z").valid, "PRECONDITION: Z is a legal target")
            open_activation("A")
            table.insert(State.players.player2.hand, "Rush of Salvation")
            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 20
            local attack_event
            Events.on("on_attack_resolved", function(ev)
                attack_event = ev
            end, { source_id = "s55_spy" })
            local result
            Actions.perform_attack("A", "D", "ranged", function(r)
                result = r
            end)
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
            return function()
                return result, attack_event
            end
        end

        it("A6a. Rush then Winds (R-S55-1c): nothing absorbed, Z takes it, one chat line", function()
            local lines = capture_prints()
            local read = winds_board()
            State.resolve_decision({ card_name = "Rush of Salvation" })
            State.resolve_decision({ target_id = "B" })
            State.resolve_decision({ destination = RANGED_DEST })
            assert.are.equal("swift_reaction", State.pending_decision.type, "the chain re-check offers again")
            State.resolve_decision({ card_name = "Shifting Winds" })
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            State.resolve_decision({ target_id = "Z" })

            local result, attack_event = read()
            assert.is_table(result, "the attack never completed")
            assert.is_true(result.valid)
            assert.are.equal("Z", attack_event.target_id, "Winds moved the attack")
            assert.are.equal(13, State.units.Z.health, "Z took the full 7")
            assert.are.equal(20, State.units.B.health, "nothing absorbed -- B ran to D, not to Z")
            assert.are.equal(20, State.units.D.health)
            assert.is_nil(attack_event.damage_absorber_id)
            assert.are.equal(15, State.players.player2.echo, "both casts were paid for (3 + 2)")
            assert.are.equal(1, count_lines(lines, "nothing absorbed"), "one line; saw: " .. joined(lines))
            assert.are.equal(0, count_lines(lines, "absorbs 7"))
        end)

        it("A6b. Winds then Rush: Rush is offered FOR THE NEW TARGET and absorbs for it (fix round #8)", function()
            local lines = capture_prints()
            local read = winds_board()
            State.resolve_decision({ card_name = "Shifting Winds" })
            State.resolve_decision({ target_id = "Z" })
            assert.are.equal("swift_reaction", State.pending_decision.type, "the chain re-check offers again")
            State.resolve_decision({ card_name = "Rush of Salvation" })
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            State.resolve_decision({ target_id = "B" })
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            -- The drag prompt must accept a drop nearby Z (the new defender), not D.
            State.resolve_decision({ destination = WINDS_DEST })

            local result, attack_event = read()
            assert.is_table(result, "the attack never completed")
            assert.is_true(result.valid)
            assert.are.same(WINDS_DEST, State.units.B.position, "B ran to Z")
            assert.are.equal("Z", attack_event.target_id)
            assert.are.equal("B", attack_event.damage_absorber_id, "the absorb is for the CURRENT defender")
            assert.are.equal(20, State.units.Z.health, "Z bled nothing")
            assert.are.equal(13, State.units.B.health, "B took the 7")
            assert.are.equal(20, State.units.D.health)
            assert.are.equal(0, count_lines(lines, "nothing absorbed"), "saw: " .. joined(lines))
            assert.are.equal(1, count_lines(lines, "absorbs 7 damage for Z"), "saw: " .. joined(lines))
        end)

        it("A6d. after Winds, an ally that can reach ONLY the new target is still offered (slot-1 filter)", function()
            -- S (SPD 1: a 2" run + 2.5 reach slack) stands 2.6 from Z and 6.75
            -- from D. A slot-1 filter still keyed to the ORIGINAL defender finds
            -- no candidate and the chain re-check never offers Rush.
            ranged_board({ stats = with(SHOOTER, { pow = "7/0" }) })
            unit("Z", "player2", { 10, 1, 4 })
            unit("S", "player2", { 10, 1, 6.6 }, { stats = with(SOLDIER, { spd = 1 }) })
            State.units.B = nil -- only S can answer
            open_activation("A")
            table.insert(State.players.player2.hand, "Rush of Salvation")
            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 20
            local result
            Actions.perform_attack("A", "D", "ranged", function(r)
                result = r
            end)
            State.resolve_decision({ card_name = "Shifting Winds" })
            State.resolve_decision({ target_id = "Z" })
            assert.are.equal(
                "swift_reaction",
                State.pending_decision and State.pending_decision.type,
                "Rush must be offered: S can reach Z"
            )
            State.resolve_decision({ card_name = "Rush of Salvation" })
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            State.resolve_decision({ target_id = "S" })
            State.resolve_decision({ destination = { 10, 1, 6.3 } })
            assert.is_table(result, "the attack never completed")
            assert.are.equal(13, State.units.S.health, "S absorbed for Z")
            assert.are.equal(20, State.units.Z.health)
        end)

        it("A6c. after Winds, a Rush drop nearby the OLD defender is refused by the position filter", function()
            winds_board()
            State.resolve_decision({ card_name = "Shifting Winds" })
            State.resolve_decision({ target_id = "Z" })
            State.resolve_decision({ card_name = "Rush of Salvation" })
            State.resolve_decision({ target_id = "B" })
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            State.resolve_decision({ destination = RANGED_DEST }) -- nearby D, 5.2 from Z
            assert.are.equal(
                "action_select_spell_slot_position",
                State.pending_decision and State.pending_decision.type,
                "the drop nearby the old defender re-prompts instead of casting"
            )
        end)
    end)

    -- =====================================================================
    -- A7. R-S55-1b -- each side's own prevention
    -- =====================================================================
    describe("A7. prevention runs per recipient", function()
        it("A7. the absorber's Resistance reduces the absorbed damage; the defender's never runs", function()
            ranged_board(
                { stats = with(SHOOTER, { pow = "7/0" }) },
                { skills = { { name = "Resistance", level = 5 } } },
                { skills = { { name = "Resistance", level = 2 } } }
            )
            local result = rush_attack("ranged", RANGED_DEST)

            assert.are.equal(7, result.damage, "PRECONDITION: the raw figure is 7")
            assert.are.equal(15, State.units.B.health, "7 - B's Resistance 2")
            assert.are.equal(20, State.units.D.health, "D's Resistance 5 had nothing to reduce")
        end)

        it(
            "A7b. absorber HP 3 with Resistance 2: it absorbs all 7, takes 5 and falls; the defender takes nothing",
            function()
                -- S126: AMENDED BY THE JULY 2026 FAQ p22, RUSH OF SALVATION: "Q: If I play
                -- this spell, can the unit absorb more damage than its health? A: Yes."
                -- (overrides R-S55-1a's up-to-health split): the absorber takes the
                -- WHOLE figure and nothing overflows to the defender.
                ranged_board(
                    { stats = with(SHOOTER, { pow = "7/0" }) },
                    { skills = { { name = "Resistance", level = 1 } } },
                    { health = 3, skills = { { name = "Resistance", level = 2 } } }
                )
                rush_attack("ranged", RANGED_DEST)

                -- absorb = 7 -> B's Resistance 2 -> B takes 5 at 3 health and falls;
                -- nothing overflows, so D's Resistance has nothing to meet.
                assert.is_nil(State.units.B, "its own prevention applied to the whole 7")
                assert.are.equal(20, State.units.D.health, "nothing overflowed")
            end
        )
    end)

    -- =====================================================================
    -- A8. on_attack_resolved tells subscribers who was hit and who bled
    -- =====================================================================
    describe("A8. the event keys", function()
        it("A8. target_id is the defender and damage_absorber_id the absorber", function()
            ranged_board()
            local _, attack_event = rush_attack("ranged", RANGED_DEST)

            assert.are.equal("D", attack_event.target_id)
            assert.are.equal("B", attack_event.damage_absorber_id)
            assert.is_false(attack_event.defeated)
            assert.is_false(attack_event.defender_defeated)
            assert.is_false(attack_event.absorber_defeated)
        end)

        it("A8b. hits_scored_against is keyed to the defender", function()
            ranged_board()
            State.current_activation = nil
            open_activation("A")
            State.current_activation.hits_scored_against = {}
            -- rush_attack re-opens; keep the table it will write into.
            local hsa = State.current_activation.hits_scored_against
            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 20
            local result
            Actions.perform_attack("A", "D", "ranged", function(r)
                result = r
            end)
            State.resolve_decision({ card_name = "Rush of Salvation" })
            State.resolve_decision({ target_id = "B" })
            State.resolve_decision({ destination = RANGED_DEST })
            assert.is_table(result)
            assert.are.equal(1, hsa.D, "the hit was scored against the defender")
            assert.is_nil(hsa.B)
        end)
    end)

    -- =====================================================================
    -- A9. Knockback pushes the DEFENDER
    -- =====================================================================
    describe("A9. Knockback", function()
        it("A9. the attacker's Knockback pushes D, not B", function()
            melee_board({ skills = { { name = "Knockback", level = 2 } } })
            local saved = UI_Decision and UI_Decision.show_knockback_prompt
            local prompted_for
            UI_Decision.show_knockback_prompt = function(opts)
                prompted_for = opts.target_id
                opts.on_resolve(2)
            end
            local ok, err = pcall(function()
                local result = rush_attack("melee", MELEE_DEST)
                assert.are.equal("hit", result.result_type, "PRECONDITION: Knockback needs a hit")
            end)
            UI_Decision.show_knockback_prompt = saved
            assert.is_true(ok, tostring(err))

            assert.are.equal("D", prompted_for, "the push prompt named the defender")
            local dx = State.units.D.position[1] or State.units.D.position.x
            assert.is_true(dx > 3.0, "D was pushed 2 inches away from A, got x=" .. tostring(dx))
            assert.are.same(MELEE_DEST, State.units.B.position, "the absorber stayed where it ran to")
            assert.are.equal(20, State.units.D.health)
            assert.are.equal(18, State.units.B.health)
        end)
    end)

    -- =====================================================================
    -- F. Fix round (S55 review: rules fidelity / async / drift lenses)
    -- =====================================================================
    describe("F. fix round", function()
        local BIG = { stats = with(SHOOTER, { pow = "7/0" }) }

        it("F1. the absorber takes all 7 and falls; its Death Throes meets a live D (no overflow any more)", function()
            -- S126: AMENDED BY THE JULY 2026 FAQ p22, RUSH OF SALVATION: "Q: If I play
            -- this spell, can the unit absorb more damage than its health? A: Yes."
            -- (overrides R-S55-1a's up-to-health split): the absorber takes the
            -- WHOLE figure and nothing overflows to the defender.
            -- B (Death Throes 1, HP 3) absorbs 3 of 7 and dies; its AoE (range 3)
            -- reaches D (rim 0.5). D at HP 5: DT 1 first (5 -> 4), THEN the 4
            -- overflow kills it -- killer A, defender_defeated true. The old order
            -- (both applies, then defeats) left D at 0 HP on the board while B's
            -- DT ran, so DT "killed" D with killer = B and defender_defeated read
            -- false.
            ranged_board(BIG, { health = 5 }, { health = 3, skills = { { name = "Death Throes", level = 1 } } })
            local defeats = {}
            Events.on("on_unit_defeated", function(ev)
                table.insert(defeats, ev.unit_id .. "<" .. tostring(ev.killer_id))
            end, { source_id = "s55_defeat_spy" })
            local lethal = {}
            Events.on("on_lethal_damage", function(ev)
                lethal[ev.target_id] = (lethal[ev.target_id] or 0) + 1
            end, { source_id = "s55_lethal_spy" })

            local _, attack_event = rush_attack("ranged", RANGED_DEST)

            assert.are.same({ "B<A" }, defeats, "the absorber only, by A")
            assert.is_nil(State.units.B)
            assert.are.equal(5 - 1, State.units.D.health, "only B's Death Throes 1 reached D")
            assert.is_true(attack_event.absorber_defeated)
            assert.is_false(attack_event.defender_defeated)
            assert.is_nil(lethal.D, "D never crossed 0")
        end)

        it("F1b. a dead absorber is OFF the board during the overflow: no Protection offer for D", function()
            -- B (Protection 1, HP 3) is nearby D by construction. Under the old
            -- order B sat at 0 HP on the board while the overflow landed on D and
            -- its Protection prompt was raised (absorb = min(4, 0) = 0, a burned
            -- use, a second on_lethal_damage). Now B is processed first.
            ranged_board(BIG, nil, { health = 3, skills = { { name = "Protection", level = 1 } } })
            local lethal = 0
            Events.on("on_lethal_damage", function(ev)
                if ev.target_id == "B" then
                    lethal = lethal + 1
                end
            end, { source_id = "s55_lethal_spy" })

            local result = rush_attack("ranged", RANGED_DEST)

            assert.is_table(result, "no damage_absorb prompt hung the attack")
            assert.is_nil(State.units.B)
            -- S126 (FAQ p22 RUSH OF SALVATION: the absorber may absorb more than
            -- its health): no overflow, D untouched.
            assert.are.equal(20, State.units.D.health)
            assert.are.equal(1, lethal, "B crossed 0 exactly once")
        end)

        it("F2. Pull still prompts for the living defender when only the absorber died (#0)", function()
            ranged_board(with(BIG, { skills = { { name = "Pull", level = 2 } } }), nil, { health = 3 })
            local saved = UI_Decision.show_pull_prompt
            local pulled_for
            UI_Decision.show_pull_prompt = function(opts)
                pulled_for = opts.target_id
                opts.on_resolve(0)
            end
            local ok, err = pcall(function()
                local _, attack_event = rush_attack("ranged", RANGED_DEST)
                assert.is_true(attack_event.defeated, "PRECONDITION: the absorber died")
                assert.is_false(attack_event.defender_defeated)
            end)
            UI_Decision.show_pull_prompt = saved
            assert.is_true(ok, tostring(err))
            assert.are.equal("D", pulled_for, "the hit defender is still there to pull")
        end)

        -- S126: the defender can no longer die to an overflow (FAQ p22, RUSH OF
        -- SALVATION: "can the unit absorb more damage than its health? A: Yes."),
        -- so this example's "defender died" arm is unreachable through Rush: the
        -- 2-health defender now survives and Pull prompts for it.
        it("F2b. S126: with no overflow the 2-health defender survives, and Pull prompts for it", function()
            ranged_board(with(BIG, { skills = { { name = "Pull", level = 2 } } }), { health = 2 }, { health = 3 })
            local saved = UI_Decision.show_pull_prompt
            local pulled_for = "never"
            UI_Decision.show_pull_prompt = function(opts)
                pulled_for = opts.target_id
                opts.on_resolve(0)
            end
            local ok, err = pcall(function()
                rush_attack("ranged", RANGED_DEST)
            end)
            UI_Decision.show_pull_prompt = saved
            assert.is_true(ok, tostring(err))
            assert.are.equal(2, State.units.D.health)
            assert.are.equal("D", pulled_for)
        end)

        it("F3. absorbed damage cannot be absorbed again: no third-unit Protection for the absorber (#1)", function()
            -- P (Protection 1) stands nearby B's destination and would be offered
            -- B's 7 through the pipeline; game_rules §514/§526/§687 forbid it.
            ranged_board(BIG)
            unit("P", "player2", { 13.4, 1, 2.2 }, { skills = { { name = "Protection", level = 1 } } })
            local result = rush_attack("ranged", RANGED_DEST)
            assert.is_table(result, "a damage_absorb prompt would have hung the attack")
            assert.are.equal(13, State.units.B.health)
            assert.are.equal(20, State.units.P.health)
            assert.are.equal(20, State.units.D.health)
        end)

        it(
            "F3b. ...nor for the overflow on the defender ('all damage from one instance goes to one absorber')",
            function()
                ranged_board(BIG, nil, { health = 3 })
                unit("P", "player2", { 11.4, 1, -2.2 }, { skills = { { name = "Protection", level = 1 } } })
                assert.is_true(Movement.is_within("P", "D", 1), "PRECONDITION: P is nearby D")
                local result = rush_attack("ranged", RANGED_DEST)
                assert.is_table(result, "a damage_absorb prompt would have hung the attack")
                assert.is_nil(State.units.B)
                -- S126 (FAQ p22 RUSH OF SALVATION): no overflow at all now.
                assert.are.equal(20, State.units.D.health, "nothing reached D")
                assert.are.equal(20, State.units.P.health)
            end
        )

        it("F3d. ...and Martyr's Vexillum is gated the same way", function()
            Legacies.register("player2", "Martyr's Vexillum")
            ranged_board(BIG)
            unit("P", "player2", { 13.4, 1, 2.2 }, { attachments = { "Martyr's Vexillum" } })
            assert.is_true(Movement.is_within("P", "B", 3) or Movement.is_within("P", "D", 3), "PRECONDITION")
            local result = rush_attack("ranged", RANGED_DEST)
            assert.is_table(result, "a damage_absorb prompt would have hung the attack")
            assert.are.equal(13, State.units.B.health)
            assert.are.equal(20, State.units.P.health)
        end)

        it("F3e. Vexillum control: with no Rush the bearer IS offered the hit", function()
            Legacies.register("player2", "Martyr's Vexillum")
            ranged_board(BIG)
            unit("P", "player2", { 11.4, 1, -2.2 }, { attachments = { "Martyr's Vexillum" } })
            open_activation("A")
            local result
            Actions.perform_attack("A", "D", "ranged", function(r)
                result = r
            end)
            assert.is_nil(result)
            assert.are.equal("damage_absorb", State.pending_decision and State.pending_decision.type)
            assert.are.equal("Martyr's Vexillum", State.pending_decision.context.source_label)
            State.resolve_decision({ absorb = true })
            assert.is_table(result)
            assert.are.equal(13, State.units.P.health)
        end)

        it("F3f. the slot-1 prompt names the damage, not the attack", function()
            local prompt = Spells.DEFINITIONS["Rush of Salvation"].target_slots[1].prompt
            assert.is_truthy(prompt:find("absorbs the damage", 1, true), prompt)
            assert.is_nil(prompt:find("absorbs the attack", 1, true))
        end)

        it("F3c. an ordinary attack with no Rush still offers Protection (the marker is Rush-only)", function()
            ranged_board(BIG)
            unit("P", "player2", { 11.4, 1, -2.2 }, { skills = { { name = "Protection", level = 1 } } })
            open_activation("A")
            local result
            Actions.perform_attack("A", "D", "ranged", function(r)
                result = r
            end)
            assert.is_nil(result, "the attack waits on the prompt")
            assert.are.equal("damage_absorb", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ absorb = true })
            assert.is_table(result)
            assert.are.equal(13, State.units.P.health)
            assert.are.equal(20, State.units.D.health)
        end)

        it("F4. Devastate's extra damage follows the base damage onto the absorber (R-S55-1d) (#2)", function()
            Combat._die_override = 20 -- crit: 2/1 -> 3 base, +2 Devastate
            ranged_board({ stats = SHOOTER, skills = { { name = "Devastate", level = 2 } } })
            local result = rush_attack("ranged", RANGED_DEST)
            assert.are.equal("crit_hit", result.result_type)
            -- S289 (December 2026 FAQ, ATTACK p12): Devastate is part of the attack's damage
            assert.are.equal(5, result.damage)
            assert.are.equal(2, result.rider_damage)
            assert.are.equal(15, State.units.B.health, "3 base + 2 Devastate, all absorbed")
            assert.are.equal(20, State.units.D.health)
        end)

        it(
            "F4b. S126: the extra damage is absorbed whole too -- it can finish the absorber; nothing overflows",
            function()
                -- S126: AMENDED BY THE JULY 2026 FAQ p22, RUSH OF SALVATION: "Q: If I play
                -- this spell, can the unit absorb more damage than its health? A: Yes."
                -- (overrides R-S55-1a's up-to-health split): the absorber takes the
                -- WHOLE figure and nothing overflows to the defender.
                Combat._die_override = 20
                ranged_board({ stats = SHOOTER, skills = { { name = "Devastate", level = 2 } } }, nil, { health = 4 })
                local defeats = {}
                Events.on("on_unit_defeated", function(ev)
                    table.insert(defeats, ev.unit_id .. "<" .. tostring(ev.killer_id))
                end, { source_id = "s55_defeat_spy" })
                rush_attack("ranged", RANGED_DEST)
                -- base 3: B 4 -> 1. Devastate 2: absorbed whole -> B dies (killer A).
                assert.are.same({ "B<A" }, defeats)
                assert.is_nil(State.units.B)
                assert.are.equal(20, State.units.D.health)
            end
        )

        it("F4d. the extra damage carries the no-re-absorb marker too: no third-unit Protection for it", function()
            Combat._die_override = 20
            ranged_board({ stats = SHOOTER, skills = { { name = "Devastate", level = 2 } } })
            unit("P", "player2", { 13.4, 1, 2.2 }, { skills = { { name = "Protection", level = 1 } } })
            local result = rush_attack("ranged", RANGED_DEST)
            assert.is_table(result, "a damage_absorb prompt would have hung the attack")
            assert.are.equal(15, State.units.B.health, "3 base + 2 Devastate on B")
            assert.are.equal(20, State.units.P.health)
        end)

        -- S126: the "defender dead, absorber alive" arm is unreachable through
        -- Rush now (FAQ p22: the absorber takes the whole figure, nothing reaches
        -- the defender). Rewritten: the absorber takes the crit AND the extra.
        -- S289 (December 2026 FAQ, ATTACK p12; owner): Devastate is part of the attack's damage, so the absorber takes
        -- it with the crit and nothing is left for D (was: the extra landed on D after the absorber fell).
        it("F4e. the absorber takes the whole crit with Devastate's extra and falls; nothing lands on D", function()
            -- Crit 7 (pow 7/0): B (HP 5, Resistance 2) absorbs 5 and takes 3, D (HP 2)
            -- takes the 2 overflow and dies. Devastate's +3 then has no defender to be
            -- dealt to -- the same skip a plain kill has always had -- so B stays at 2.
            -- (A misrouted +3 would reach B as 1 after Resistance: B 5 -> 3 -> 2 -> 1.
            -- Smaller figures let Resistance hide the misroute entirely.)
            Combat._die_override = 20
            ranged_board(
                { stats = with(SHOOTER, { pow = "7/0" }), skills = { { name = "Devastate", level = 3 } } },
                { health = 2 },
                { health = 5, skills = { { name = "Resistance", level = 2 } } }
            )
            -- B's post-absorb health equals its Resistance whenever the overflow
            -- kills D, so a misrouted extra apply is fully PREVENTED and health
            -- cannot tell; the pipeline can -- the extra route's apply has no
            -- `attack_result` in its source_context.
            local extra_applies = 0
            Events.on("on_damage_about_to_be_dealt", function(payload)
                local sc = payload.source_context
                if payload.target_id == "B" and sc and sc.absorbed and not sc.attack_result then
                    extra_applies = extra_applies + 1
                end
            end, { source_id = "s55_extra_spy", priority = 1 })
            local _, attack_event = rush_attack("ranged", RANGED_DEST)
            assert.is_true(attack_event.absorber_defeated, "7 - 2 = 5 on a 5-health absorber")
            assert.is_false(attack_event.defender_defeated, "the attack's own damage never reached D")
            assert.are.equal(2, State.units.D.health, "the extra rode the absorbed crit")
            assert.are.equal(0, extra_applies, "no separate extra apply")
        end)

        it("F4c. Rend's extra damage, same route; its trigger stays keyed to the DEFENDER", function()
            -- Two melee hits on D in one activation; the second trips Rend 3.
            melee_board({ skills = { { name = "Rend", level = 3 } } })
            open_activation("A")
            local first
            Actions.perform_attack("A", "D", "melee", function(r)
                first = r
            end)
            assert.is_table(first)
            assert.are.equal("hit", first.result_type)
            assert.are.equal(18, State.units.D.health, "first hit: 2 on D, no Rush")
            State.current_activation.ap = 2
            -- rush_attack re-opens the activation; keep the melee_hits counter.
            local mh = State.current_activation.melee_hits
            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 20
            local second
            Actions.perform_attack("A", "D", "melee", function(r)
                second = r
            end)
            State.resolve_decision({ card_name = "Rush of Salvation" })
            State.resolve_decision({ target_id = "B" })
            State.resolve_decision({ destination = MELEE_DEST })
            assert.is_table(second)
            assert.are.equal(2, mh.D, "both melee hits are scored against D")
            assert.are.equal(18, State.units.D.health, "D bled nothing from the second hit")
            assert.are.equal(15, State.units.B.health, "2 base + 3 Rend, all absorbed")
        end)

        it("F5. the damage site is one-shot: sync done() + a downstream throw does not re-apply (#6)", function()
            ranged_board(BIG)
            Events.on("on_attack_hit_pre_damage", function(ev)
                if ev.continuations then
                    table.insert(ev.continuations, function(done)
                        done()
                    end)
                end
            end, { source_id = "s55_sync_cont", priority = 1 })
            local thrown = false
            Events.on("on_attack_resolved", function()
                if not thrown then
                    thrown = true
                    error("s55 downstream throw")
                end
            end, { source_id = "s55_thrower" })
            local lines = capture_prints()
            local calls = 0
            open_activation("A")
            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 20
            Actions.perform_attack("A", "D", "ranged", function()
                calls = calls + 1
            end)
            State.resolve_decision({ card_name = "Rush of Salvation" })
            State.resolve_decision({ target_id = "B" })
            State.resolve_decision({ destination = RANGED_DEST })

            assert.is_true(thrown, "PRECONDITION: the throw happened")
            assert.are.equal(13, State.units.B.health, "B was damaged exactly once")
            assert.are.equal(20, State.units.D.health)
            assert.are.equal(1, count_lines(lines, "absorbs 7 damage"), "one absorb line; saw: " .. joined(lines))
        end)

        it("F6. Cleave: an absorber killed while NOT nearby the attacker grants no free attack (#4)", function()
            -- B runs to (3.6, 0.6): 2.09 from D (rim 0.59, nearby) and 3.65 from
            -- A (rim 2.15 -- not nearby). Cleave: "defeats a NEARBY enemy".
            unit("A", "player1", { 0, 1, 0 }, { skills = { { name = "Cleave", level = 1 } } })
            unit("D", "player2", { 1.6, 1, 0 })
            unit("B", "player2", { 5, 1, 1 }, { health = 1 })
            local granted = {}
            Events.on("on_free_action_granted", function(ev)
                table.insert(granted, ev.source)
            end, { source_id = "s55_grant_spy" })
            local _, attack_event = rush_attack("melee", { 3.6, 1, 0.6 })
            assert.is_true(attack_event.absorber_defeated, "PRECONDITION: B died")
            assert.is_false(Movement.is_within("A", "B", Config.ENGAGEMENT_RANGE) and true or false)
            assert.are.same({}, granted, "no Cleave")
            assert.is_falsy(State.current_activation and State.current_activation.free_melee_attack)
        end)

        it("F6c. Cleave: an absorber killed NEARBY the attacker grants it (a kill is a kill)", function()
            -- MELEE_DEST is rim 0.83 from A: the absorber falls inside reach; D survives.
            unit("A", "player1", { 0, 1, 0 }, { skills = { { name = "Cleave", level = 1 } } })
            unit("D", "player2", { 1.6, 1, 0 })
            unit("B", "player2", { 3.5, 1, 1.5 }, { health = 1 })
            local granted = {}
            Events.on("on_free_action_granted", function(ev)
                table.insert(granted, ev.source)
            end, { source_id = "s55_grant_spy" })
            -- S132: July 2026 FAQ p27, CLEAVE: "The unit must perform their free
            -- attack action immediately after defeating said enemy." -- the
            -- free attack is now offered INSIDE this attack (D is still in
            -- reach); this example declines it at once so the attack completes.
            local real_drain = Phases._drain_cleave_attacks
            local drained = 0
            Phases._drain_cleave_attacks = function(_uid, after_fn)
                drained = drained + 1
                Actions.use_free_melee_attack()
                after_fn()
            end
            local ok, attack_event = pcall(function()
                local _, ev = rush_attack("melee", MELEE_DEST)
                return ev
            end)
            Phases._drain_cleave_attacks = real_drain
            assert.is_true(ok, tostring(attack_event))
            assert.is_true(attack_event.absorber_defeated)
            assert.is_false(attack_event.defender_defeated)
            assert.are.same({ "Cleave" }, granted)
            assert.are.equal(1, drained, "the free attack was offered inside the attack")
        end)

        it("F6b. Cleave: the defender killed nearby still grants it (control)", function()
            unit("A", "player1", { 0, 1, 0 }, { skills = { { name = "Cleave", level = 1 } } })
            unit("D", "player2", { 1.6, 1, 0 }, { health = 1 })
            unit("B", "player2", { 5, 1, 1 }, { health = 1 })
            local granted = {}
            Events.on("on_free_action_granted", function(ev)
                table.insert(granted, ev.source)
            end, { source_id = "s55_grant_spy" })
            -- S126 (FAQ p22, RUSH OF SALVATION: the absorber may absorb more than
            -- its health): B absorbs the whole 2 and dies (not nearby A); nothing
            -- reaches D, so no nearby kill -- the control is gone with the
            -- overflow, and Cleave is NOT granted.
            local _, attack_event = rush_attack("melee", { 3.6, 1, 0.6 })
            assert.is_false(attack_event.defender_defeated)
            assert.are.same({}, granted)
        end)
    end)
end)
