-- S54 -- CA-32: attack-target legality across the two attack interrupts.
--
-- Three owner rulings (2026-10-03, taken in plan mode), each pinned here:
--
--   * R-S54-1  A shooter pushed by a ranged-while-engaged free hit (Knockback's
--              pre-damage push) STILL SHOOTS. Rules-literal: game_rules.md §17
--              Retaliation Sequence step 5 -- "provoking action then resolves (if
--              the provoking unit survived)"; the target was validated at §6.3
--              step 2. No re-validation after the free hits. Contrast R-S52-1 (a
--              pushed CHARGER's charge is interrupted): that rationale is the
--              charge's traced LoS trajectory, which a shot does not have.
--   * R-S54-2  A Shifting Winds redirect must be a target the attacker could
--              legally shoot: range, LoS (Pinpoint honoured), Obscuring
--              (Veilpiercer honoured) -- ANY owner (redirecting onto the
--              attacker's own unit is the card's point). Enforced at the picker
--              (the seat is only shown legal redirects; the card is not offered
--              when none exists) and mirrored in the resolver.
--   * R-S54-3  Rush of Salvation's absorber is NOT re-validated by geometry:
--              a legal Rush must never cancel the opponent's attack. (Ruled S55,
--              R-S55-1: the absorber takes the DAMAGE only -- the roll is made
--              against the defender's DEF and the defender's reactions fire;
--              `rush_absorb` writes `damage_absorber_id`, not `new_target_id`.
--              Until S55 it was a full retarget; spec/s55_rush_damage_absorb_spec
--              pins the ruling.)
--
-- The geometry clause itself is factored into ONE function,
-- `Combat.validate_attack_geometry`, which both attack validators call and the
-- Shifting Winds filter / resolver reuse -- so the picker can never disagree
-- with the validator about what "in range with LoS" means.
--
-- Plus one adjacent UX gap on the very tail CA-32 lives in: a CANCELLED attack
-- (`{valid=true, cancelled=true}` -- "target no longer exists") printed nothing,
-- so the seat saw its AP vanish with no line. One chat line now says why.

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
    Combat._die_override = 20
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

-- A shooter (RNG 10) and a soldier (no ranged stats, melee 2/1).
local SHOOTER = { acc = 0, pow = "2/1", rng = 10, spd = 4, def = 3, hp = 20 }
local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }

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
        health = 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        attachments = opts.attachments or {},
        base_radius = opts.radius,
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

---A tall WALL just short of `pos` on the line from the origin: the S65
---geometric stand-in for the S54 Physics.cast stub (the tagged ray layer is
---gone). An axis-aligned tall rectangle centred `gap` inches before `pos`
---along that line, half-extents hx / hz, sized so every line from the origin
---to the 0.75" base at `pos` crosses it. Cleared by reset_all's Terrain.reset.
local function wall_in_front_of(pos, opts)
    opts = opts or {}
    -- gap 1.5: the rectangle's near edge clears a 0.75" base at `pos` by 0.15"
    -- (the review: at 1.2 the wall stood 0.15" INSIDE the target's base)
    local gap, hx, hz = opts.gap or 1.5, opts.hx or 0.6, opts.hz or 1.2
    local len = math.sqrt(pos[1] * pos[1] + pos[3] * pos[3])
    local cx, cz = pos[1] - gap * pos[1] / len, pos[3] - gap * pos[3] / len
    local poly = { { cx - hx, cz - hz }, { cx + hx, cz - hz }, { cx + hx, cz + hz }, { cx - hx, cz + hz } }
    Terrain.register_terrain({
        guid = "wall_s54",
        card_name = "Wall S54",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

---A bystander UNIT just short of `pos` on the line from the origin (blocks
---LoS only; Pinpoint ignores it). 0.75" like every other base unless
---`opts.radius` says otherwise.
local function unit_in_front_of(pos, opts)
    opts = opts or {}
    -- gap 1.5: a 0.75" bystander TOUCHES a 0.75" base at `pos` (the verifier:
    -- at 1.2 it overlapped the target by 0.3" and so held the rim sample that
    -- cleared -- A5's Pinpoint half was vacuous)
    local gap = opts.gap or 1.5
    local len = math.sqrt(pos[1] * pos[1] + pos[3] * pos[3])
    local cx, cz = pos[1] - gap * pos[1] / len, pos[3] - gap * pos[3] / len
    unit("bystander_s54", opts.owner or "player2", { cx, 1, cz }, { radius = opts.radius })
end

describe("S54 CA-32", function()
    -- =====================================================================
    -- A. Combat.validate_attack_geometry -- the one geometry clause
    -- =====================================================================
    describe("A. Combat.validate_attack_geometry", function()
        local saved_obscuring
        before_each(function()
            saved_obscuring = Terrain.check_obscuring
        end)
        after_each(function()
            Terrain.check_obscuring = saved_obscuring
        end)

        it("A1. both validators DELEGATE to it -- a stubbed verdict comes back through each", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 3, 1, 0 })
            local saved = Combat.validate_attack_geometry
            local seen = {}
            Combat.validate_attack_geometry = function(a, t, kind, opts)
                table.insert(seen, { a, t, kind, opts and opts.rng })
                return { valid = false, reason = "sentinel from geometry" }
            end
            local ok, err = pcall(function()
                assert.are.equal("sentinel from geometry", Combat.validate_melee_attack("A", "T").reason)
                assert.are.equal("sentinel from geometry", Combat.validate_ranged_attack("A", "T").reason)
            end)
            Combat.validate_attack_geometry = saved
            assert.is_true(ok, tostring(err))
            assert.are.same({ "A", "T", "melee", nil }, seen[1])
            assert.are.same({ "A", "T", "ranged", 10 }, seen[2], "ranged hands over the effective rng it computed")
        end)

        it("A13. an unknown attack_type is refused, not read as ranged", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 8, 1, 0 }) -- in RNG, far beyond melee
            for _, kind in ipairs({ "Melee", "bogus", "" }) do
                local geo = Combat.validate_attack_geometry("A", "T", kind)
                assert.is_false(geo.valid, "attack_type " .. kind .. " was accepted")
                assert.are.equal("unknown attack type", geo.reason)
            end
            assert.is_false(Combat.validate_attack_geometry("A", "T", nil).valid)
        end)

        it("A2. ranged: ignores ownership -- an ALLY in range with LoS passes geometry", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("F", "player1", { 8, 1, 0 })
            local geo = Combat.validate_attack_geometry("A", "F", "ranged")
            assert.is_true(geo.valid, tostring(geo.reason))
            -- while the full validator still refuses the pair on ownership
            local full = Combat.validate_ranged_attack("A", "F")
            assert.is_false(full.valid)
            assert.are.equal("cannot attack friendly unit", full.reason)
        end)

        it("A3. ranged: out of range -- same reason string as the validator", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 12, 1, 0 }) -- rim 10.5 > 10
            local geo = Combat.validate_attack_geometry("A", "T", "ranged")
            assert.is_false(geo.valid)
            assert.are.equal("target out of range", geo.reason)
            assert.are.equal(geo.reason, Combat.validate_ranged_attack("A", "T").reason)
        end)

        it("A4. ranged: a tall obstacle refuses with 'no line of sight'", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 8, 1, 0 })
            wall_in_front_of({ 8, 1, 0 })
            local geo = Combat.validate_attack_geometry("A", "T", "ranged")
            assert.is_false(geo.valid)
            assert.are.equal("no line of sight", geo.reason)
            assert.are.equal(geo.reason, Combat.validate_ranged_attack("A", "T").reason)
        end)

        it("A5. ranged: Pinpoint ignores a UNIT blocker, not a wall", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER, skills = { { name = "Pinpoint", level = 1 } } })
            unit("T", "player2", { 8, 1, 0 })
            unit_in_front_of({ 8, 1, 0 })
            assert.is_true(Combat.validate_attack_geometry("A", "T", "ranged").valid, "Pinpoint sees past a unit")
            State.units.bystander_s54 = nil
            wall_in_front_of({ 8, 1, 0 })
            assert.is_false(Combat.validate_attack_geometry("A", "T", "ranged").valid, "but not past a wall")
        end)

        it("A6. ranged: honours opts.rng instead of recomputing", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 12, 1, 0 }) -- rim 10.5
            assert.is_true(Combat.validate_attack_geometry("A", "T", "ranged", { rng = 11 }).valid)
            assert.is_false(Combat.validate_attack_geometry("A", "T", "ranged", { rng = 10 }).valid)
        end)

        it("A7. ranged: an attacker with no ranged capability is refused with the eligibility reason", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SOLDIER })
            unit("T", "player2", { 3, 1, 0 })
            local geo = Combat.validate_attack_geometry("A", "T", "ranged")
            assert.is_false(geo.valid)
            assert.are.equal(Combat.ranged_eligibility("A").reason, geo.reason)
        end)

        it("A8. ranged: Veilpiercer bypasses Obscuring; without it the clause refuses", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 8, 1, 0 })
            -- Restored by the describe's after_each (Terrain is not under
            -- _tts_mock.restore), so a failing assertion cannot leak the stub.
            Terrain.check_obscuring = function()
                return true
            end
            local plain = Combat.validate_attack_geometry("A", "T", "ranged")
            assert.is_false(plain.valid)
            assert.are.equal("obscured by terrain", plain.reason)
            State.units.A.attachments = { "Veilpiercer" }
            assert.is_true(Combat.validate_attack_geometry("A", "T", "ranged").valid)
        end)

        it("A9. melee: 1 inch rim-to-rim, 3 with Reach, refused with 'target out of melee range'", function()
            unit("A", "player1", { 0, 1, 0 })
            unit("T", "player2", { 4, 1, 0 }) -- rim 2.5
            local geo = Combat.validate_attack_geometry("A", "T", "melee")
            assert.is_false(geo.valid)
            assert.are.equal("target out of melee range", geo.reason)
            assert.are.equal(geo.reason, Combat.validate_melee_attack("A", "T").reason)
            assert.is_true(EffectRegistry.grant_skill("A", { skill_name = "Reach", level = 1, source_id = "s54" }))
            assert.is_true(Combat.validate_attack_geometry("A", "T", "melee").valid, "Reach makes 2.5 inches legal")
        end)

        it("A10. melee: a tall obstacle refuses with 'no line of effect'; a unit does not", function()
            unit("A", "player1", { 0, 1, 0 })
            unit("T", "player2", { 2, 1, 0 })
            -- a 0.2" bystander in the 0.5" gap between the two rims -- a LoE
            -- prop, not a screen: nothing that fits a 0.5" gap covers every
            -- rim line, so LoE's model-blindness is pinned by S65 L3 / C5
            unit_in_front_of({ 2, 1, 0 }, { gap = 1.0, radius = 0.2 })
            assert.is_true(Combat.validate_attack_geometry("A", "T", "melee").valid, "melee needs LoE, not LoS")
            State.units.bystander_s54 = nil
            -- a 0.4" x 1.6" wall in the same gap
            wall_in_front_of({ 2, 1, 0 }, { gap = 1.0, hx = 0.2, hz = 0.8 })
            local geo = Combat.validate_attack_geometry("A", "T", "melee")
            assert.is_false(geo.valid)
            assert.are.equal("no line of effect", geo.reason)
        end)

        it("A12. a unit is never a legal target for its own attack", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            local geo = Combat.validate_attack_geometry("A", "A", "ranged")
            assert.is_false(geo.valid)
            assert.are.equal("cannot target itself", geo.reason)
            assert.is_false(Combat.validate_attack_geometry("A", "A", "melee").valid)
        end)

        it("A14. ranged: the two bases themselves never block the line (the exclude list)", function()
            -- Verifier M17 (S54): live, a ray to the target's centre ended
            -- INSIDE the target's own standee, so without `target.guid` in
            -- the exclude list every ranged attack read "no line of sight".
            -- S65 (CA-14): the model layer is geometric now -- the two bases
            -- are excluded by guid, and a disc holding an endpoint never
            -- blocks; with nothing else on the board the shot is clear.
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 8, 1, 0 })
            assert.is_true(
                Combat.validate_attack_geometry("A", "T", "ranged").valid,
                "the bases blocked their own line"
            )
            assert.is_true(Combat.validate_ranged_attack("A", "T").valid)
        end)

        it("A11. refuses, never throws, on a missing attacker or target", function()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            assert.is_false(Combat.validate_attack_geometry("A", "ghost", "ranged").valid)
            assert.is_false(Combat.validate_attack_geometry("ghost", "A", "ranged").valid)
            assert.is_false(Combat.validate_attack_geometry(nil, nil, "melee").valid)
        end)
    end)

    -- =====================================================================
    -- B. R-S54-2 -- Shifting Winds offers only legal redirects
    -- =====================================================================
    describe("B. Shifting Winds (R-S54-2)", function()
        local cf
        before_each(function()
            cf = Spells.DEFINITIONS["Shifting Winds"].target_slots[1].candidate_filter
        end)

        -- A at x=0 shoots V at x=10 (rim 8.5, in RNG 10). N sits at x=14: 4"
        -- rim from V (within the card's 6") but 12.5" rim from A (beyond RNG).
        local function fixture()
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("V", "player2", { 10, 1, 0 })
            unit("N", "player2", { 14, 1, 0 })
            return { attacker_id = "A", target_id = "V", attack_type = "ranged" }
        end

        -- S126: AMENDED BY THE JULY 2026 FAQ p23, SHIFTING WINDS (R-S54-2 overridden):
        -- "Does the new target of the attack have to be within range and LoS from
        -- the attacker? A: No." / "Can I redirect the attack to the attacker? A:
        -- Yes." Only the card's 6 inches of the original target remain.
        it("B1. S126: a unit within 6 inches of the original but beyond the attacker's RNG IS offered", function()
            local ctx = fixture()
            assert.is_true(Movement.is_within("V", "N", 6), "PRECONDITION: N is within the card's 6 inches")
            assert.is_false(Combat.validate_ranged_attack("A", "N").valid, "PRECONDITION: A cannot shoot N")
            assert.is_true(cf("N", {}, {}, "player2", ctx) and true or false)
        end)

        it("B2. S126: a unit in range but behind a wall IS offered", function()
            local ctx = fixture()
            unit("W", "player2", { 8, 1, 3 }) -- rim 2.1 from V, 7.0 from A
            wall_in_front_of({ 8, 1, 3 })
            assert.is_true(cf("W", {}, {}, "player2", ctx) and true or false)
        end)

        it("B3. the ATTACKER's own unit in range and LoS is still offered", function()
            local ctx = fixture()
            unit("O", "player1", { 7, 1, 2 }) -- rim 2.1 from V, 5.8 from A
            assert.is_true(cf("O", {}, {}, "player2", ctx) and true or false)
        end)

        it("B4. an enemy in range and LoS is offered", function()
            local ctx = fixture()
            unit("E", "player2", { 7, 1, -2 })
            assert.is_true(cf("E", {}, {}, "player2", ctx) and true or false)
        end)

        -- S126: AMENDED BY THE JULY 2026 FAQ p23, SHIFTING WINDS (R-S54-2 overridden):
        -- "Does the new target of the attack have to be within range and LoS from
        -- the attacker? A: No." / "Can I redirect the attack to the attacker? A:
        -- Yes." Only the card's 6 inches of the original target remain.
        it("B9. S126: the ATTACKER itself IS offered as a redirect inside the 6-inch ring", function()
            -- Found by S54: with the shooter within 6 inches of its own target,
            -- `any_unit` + clear geometry-to-self offered the shooter. Pre-S54
            -- the 6-inch-only filter would have offered it too.
            unit("A", "player1", { 6, 1, 0 }, { stats = SHOOTER }) -- rim 2.5 from V
            unit("V", "player2", { 10, 1, 0 })
            local ctx = { attacker_id = "A", target_id = "V", attack_type = "ranged" }
            assert.is_true(Movement.is_within("V", "A", 6), "PRECONDITION: the shooter is inside the ring")
            assert.is_true(cf("A", {}, {}, "player2", ctx) and true or false)
            SpellsSwift._swift_resolvers["redirect_ranged"](nil, { "A" }, "player2", ctx)
            assert.are.equal("A", ctx.new_target_id, "the resolver mirrors it")
        end)

        it("B5. refuses -- never falls open -- when the context names no live attacker", function()
            fixture()
            unit("E", "player2", { 7, 1, -2 })
            assert.is_false(cf("E", {}, {}, "player2", { target_id = "V", attack_type = "ranged" }) and true or false)
            assert.is_false(
                cf("E", {}, {}, "player2", { target_id = "V", attacker_id = "ghost", attack_type = "ranged" }) and true
                    or false
            )
        end)

        it("B6. S126: is_reaction_live is TRUE when the only 6-inch candidate is beyond RNG", function()
            local ctx = fixture()
            assert.is_true(SpellsSwift.is_reaction_live("Shifting Winds", "attack_declared", ctx, "player2"))
        end)

        it("B7. S126: the resolver mirrors the clause -- out of range is legal, no live attacker is not", function()
            local ctx = fixture()
            SpellsSwift._swift_resolvers["redirect_ranged"](nil, { "N" }, "player2", ctx)
            assert.are.equal("N", ctx.new_target_id, "beyond RNG is a legal redirect (FAQ p23)")
            ctx.new_target_id = nil
            unit("E", "player2", { 7, 1, -2 })
            -- A context with no live attacker is a context with no attack in it.
            local ghost = { target_id = "V", attacker_id = "ghost", attack_type = "ranged" }
            SpellsSwift._swift_resolvers["redirect_ranged"](nil, { "E" }, "player2", ghost)
            assert.is_nil(ghost.new_target_id, "a ghost attacker must refuse")
            local none = { target_id = "V", attack_type = "ranged" }
            SpellsSwift._swift_resolvers["redirect_ranged"](nil, { "E" }, "player2", none)
            assert.is_nil(none.new_target_id, "no attacker must refuse")
            SpellsSwift._swift_resolvers["redirect_ranged"](nil, { "E" }, "player2", ctx)
            assert.are.equal("E", ctx.new_target_id)
        end)

        it("B10. through the real window a redirect onto the ATTACKER's own unit lands on it", function()
            fixture()
            unit("O", "player1", { 7, 1, 2 }) -- rim 2.1 from V, 5.8 from A: A's own unit
            open_activation("A")
            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 20

            local result
            Actions.perform_attack("A", "V", "ranged", function(r)
                result = r
            end)
            assert.are.equal("swift_reaction", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ card_name = "Shifting Winds" })
            assert.are.equal("action_select_spell_target", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ target_id = "O" })

            assert.is_table(result)
            assert.is_true(result.valid)
            assert.is_falsy(result.cancelled)
            assert.are.equal(20, State.units.V.health)
            assert.is_true(State.units.O.health < 20, "the attacker's own unit was not hit")
        end)

        it("B8. through the real window the attack lands on the legal redirect only", function()
            fixture()
            unit("E", "player2", { 7, 1, -2 })
            open_activation("A")
            table.insert(State.players.player2.hand, "Shifting Winds")
            State.players.player2.echo = 20

            local result
            Actions.perform_attack("A", "V", "ranged", function(r)
                result = r
            end)
            assert.is_table(State.pending_decision, "Shifting Winds was not offered")
            assert.are.equal("swift_reaction", State.pending_decision.type)
            State.resolve_decision({ card_name = "Shifting Winds" })
            assert.is_table(State.pending_decision, "the unit slot never opened")
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            -- S126 (FAQ p23): the out-of-range N would now be legal too; the seat
            -- picks E here, and the attack lands on E only.
            State.resolve_decision({ target_id = "E" })

            assert.is_table(result)
            assert.is_true(result.valid)
            assert.is_falsy(result.cancelled)
            assert.are.equal(20, State.units.V.health, "the original target was hit anyway")
            assert.are.equal(20, State.units.N.health, "the illegal redirect was hit")
            assert.is_true(State.units.E.health < 20, "the legal redirect was not hit")
        end)
    end)

    -- =====================================================================
    -- C. R-S54-1 -- a pushed shooter still shoots
    -- =====================================================================
    describe("C. pushed shooter (R-S54-1)", function()
        it("C1. the shot resolves against the original target after Knockback pushes the shooter out of RNG", function()
            -- A shoots T (rim 9.5 of RNG 10) while engaged with E, who carries
            -- Knockback 5. E sits at z=-2 (rim 0.5), so the push sends A to z=+5:
            -- A->T becomes centre 12.08 / rim 10.58 -- out of range.
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("T", "player2", { 11, 1, 0 })
            unit("E", "player2", { 0, 1, -2 }, { skills = { { name = "Knockback", level = 5 } } })
            Engagement.update()
            assert.is_true(Engagement.is_engaged_with("A", "E"), "PRECONDITION: A is engaged with E")
            assert.is_true(
                Combat.validate_ranged_attack("A", "T").valid,
                "PRECONDITION: the shot is legal at declaration"
            )
            assert.are.equal(5, EffectRegistry.effective_knockback("E"), "PRECONDITION: E pushes 5")
            open_activation("A")
            local lines = capture_prints()

            local result
            Actions.perform_attack("A", "T", "ranged", function(r)
                result = r
            end)
            -- The die override skips the retaliation_offer; the free hit's crit
            -- then raises the REAL Knockback prompt at E's seat. Push the full 5.
            assert.is_table(State.pending_decision, "the Knockback prompt was not raised")
            assert.are.equal("knockback_decision", State.pending_decision.type)
            assert.are.equal("player2", State.pending_decision.player_key, "E's owner chooses the push")
            assert.is_nil(result, "the shot must wait for the push")
            State.resolve_decision(5)

            assert.is_table(result, "the attack never completed")
            assert.is_true(result.valid)
            assert.is_falsy(result.cancelled, "the shot must not be cancelled: " .. tostring(result.reason))
            assert.is_true(
                State.units.A.position[3] > 4,
                "PRECONDITION: the free hit pushed A (z=" .. tostring(State.units.A.position[3]) .. ")"
            )
            assert.is_false(
                Combat.validate_ranged_attack("A", "T").valid,
                "PRECONDITION: from the push spot the shot would be illegal"
            )
            assert.is_true(State.units.T.health < 20, "the shot still landed on T")
            assert.are.equal(1, count_lines(lines, "free-hits"), "one free hit")
            assert.are.equal(1, count_lines(lines, "A vs T"), "one shot line")
        end)
    end)

    -- =====================================================================
    -- D. R-S54-3 -- the absorber is not re-validated
    -- =====================================================================
    describe("D. Rush of Salvation absorber (R-S54-3)", function()
        it("D1. an absorber that finishes beyond the attacker's RNG still absorbs; nothing cancels", function()
            -- A (RNG 10) shoots D at x=11.4 (rim 9.9). B runs 0.4 inch to x=13.4:
            -- nearby D (rim 0.5) and 11.9 rim from A -- beyond RNG.
            unit("A", "player1", { 0, 1, 0 }, { stats = SHOOTER })
            unit("D", "player2", { 11.4, 1, 0 })
            -- B's DEF 15 vs D's 3: the result's `def` tells which was rolled against.
            unit(
                "B",
                "player2",
                { 13, 1, 0 },
                { stats = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 15, hp = 20 } }
            )
            assert.is_true(Combat.validate_ranged_attack("A", "D").valid, "PRECONDITION: the shot is legal")
            open_activation("A")
            table.insert(State.players.player2.hand, "Rush of Salvation")
            State.players.player2.echo = 20

            local result
            Actions.perform_attack("A", "D", "ranged", function(r)
                result = r
            end)
            assert.is_table(State.pending_decision, "Rush of Salvation was not offered")
            State.resolve_decision({ card_name = "Rush of Salvation" })
            assert.are.equal("action_select_spell_target", State.pending_decision.type)
            State.resolve_decision({ target_id = "B" })
            assert.are.equal("action_select_spell_slot_position", State.pending_decision.type)
            State.resolve_decision({ destination = { 13.4, 1, 0 } })

            assert.is_table(result, "the attack never completed")
            assert.is_true(result.valid)
            assert.is_falsy(result.cancelled, "a legal Rush must never cancel the attack")
            assert.are.same({ 13.4, 1, 0 }, State.units.B.position, "PRECONDITION: B ran")
            assert.is_false(Combat.validate_ranged_attack("A", "B").valid, "PRECONDITION: A could not have targeted B")
            -- S55 / R-S55-1: the roll was made against D (D's DEF 3 is in the
            -- result) while B took the damage.
            assert.are.equal(3, result.def, "the roll was against the DEFENDER's DEF")
            assert.are.equal(20, State.units.D.health, "the defender bled nothing")
            assert.is_true(State.units.B.health < 20, "the absorber did not absorb")
        end)
    end)

    -- =====================================================================
    -- E. A cancelled attack says so
    -- =====================================================================
    describe("E. cancelled attack chat line", function()
        it("E1. 'target no longer exists' prints one 'Attack ended' line through Phases._action_attack", function()
            unit("A", "player1", { 0, 1, 0 })
            unit("T", "player2", { 2, 1, 0 })
            open_activation("A")
            -- A reaction removes the target during the declared window.
            Events.on("on_attack_declared", function(data)
                if data.target_id == "T" then
                    State.units.T = nil
                end
            end, { source_id = "s54_vanish" })
            local lines = capture_prints()

            Phases._action_attack("A", "T", "melee")

            assert.are.equal(1, count_lines(lines, "Attack ended"), "one line; saw: " .. table.concat(lines, " | "))
            assert.are.equal(1, count_lines(lines, "target no longer exists"))
            assert.is_table(State.current_activation, "only the target died; the activation continues")
            assert.are.equal(1, State.current_activation.ap, "the AP stays spent")
        end)

        it("E2. the charge twin prints one 'Charge attack ended' line", function()
            unit("A", "player1", { 0, 1, 0 })
            unit("F", "player2", { 7, 1, 0 })
            Engagement.update()
            open_activation("A")
            Phases._action_mode = "charge"
            Events.on("on_attack_declared", function(data)
                if data.target_id == "F" then
                    State.units.F = nil
                end
            end, { source_id = "s54_vanish" })
            local lines = capture_prints()

            Phases._action_charge_execute("A", "F", { 5, 1, 0 })

            assert.are.equal(1, count_lines(lines, "Charge attack ended"), "saw: " .. table.concat(lines, " | "))
            assert.are.equal(1, count_lines(lines, "target no longer exists"))
            assert.is_table(State.current_activation)
            assert.are.equal(0, State.current_activation.ap, "the charge's 2 AP stay spent")
        end)

        it("E3. the Cleave free-attack door prints one 'Attack ended' line too", function()
            -- Cleave: a melee kill grants an immediate free attack on another
            -- nearby enemy; the drain prompts `cleave_attack` and then calls
            -- perform_attack with a callback that ignored its result.
            unit("A", "player1", { 0, 1, 0 }, { skills = { { name = "Cleave", level = 1 } } })
            unit("F", "player2", { 2, 1, 0 })
            Engagement.update()
            open_activation("A")
            State.current_activation.free_melee_attack = true
            Events.on("on_attack_declared", function(data)
                if data.target_id == "F" then
                    State.units.F = nil
                end
            end, { source_id = "s54_vanish" })
            local lines = capture_prints()
            local after_calls = 0

            Phases._drain_cleave_attacks("A", function()
                after_calls = after_calls + 1
            end)
            assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
            State.resolve_decision({ target_id = "F", attack_type = "melee" })

            assert.are.equal(1, count_lines(lines, "Attack ended"), "saw: " .. table.concat(lines, " | "))
            assert.are.equal(1, count_lines(lines, "target no longer exists"))
            assert.are.equal(1, after_calls, "the drain hands control back exactly once")
        end)

        it("E4. the Cleave door prints a REFUSED free attack too (it used to swallow it)", function()
            -- The painted list pre-filters the answer, so a refusal needs the
            -- state to change between the prompt and the click: Dreadheart's
            -- Presence-style `cannot_attack` landing on the activation.
            unit("A", "player1", { 0, 1, 0 }, { skills = { { name = "Cleave", level = 1 } } })
            unit("F", "player2", { 2, 1, 0 })
            Engagement.update()
            open_activation("A")
            State.current_activation.free_melee_attack = true
            local lines = capture_prints()
            local after_calls = 0

            Phases._drain_cleave_attacks("A", function()
                after_calls = after_calls + 1
            end)
            assert.are.equal("cleave_attack", State.pending_decision and State.pending_decision.type)
            State.current_activation.cannot_attack = true
            State.resolve_decision({ target_id = "F", attack_type = "melee" })

            assert.are.equal(1, count_lines(lines, "Cleave attack failed"), "saw: " .. table.concat(lines, " | "))
            assert.are.equal(1, count_lines(lines, "cannot attack this activation"))
            assert.are.equal(20, State.units.F.health)
        end)
    end)
end)
