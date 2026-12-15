-- S203 -- Nar'Tak stage 6: the unit Hunter's Scenthound and its ability Spotter.
--
-- Card text: Hunter's Scenthound (Unit, Basic, 2 echo; ACC 2, POW 3/2, RNG 0, SPD 8, DEF 11, HP 10): "Spotter:
-- Allies ignore other units when moving or tracing LoS to perform charges and ranged attacks against enemies within
-- 6" of this unit. Clumsy: This unit cannot equip attachments."
--
-- Builder's rulings of 2026-12-08 (docs/decisions.md, "Nar'Tak", the owner may overturn):
--   1. "Allies" are every unit of the Scenthound's owner, the Scenthound included (FAQ: "an ally" includes itself).
--   2. The condition is on the TARGET: an enemy within 6" (rim to rim) AND in line of effect (July RB p11: a
--      measurement also requires LoE; only tall terrain cuts it, never a unit) of a living Spotter of the attacker's
--      side, read when the charge or the shot is validated (Movement.spotter_covers, Movement.is_within). Corrected
--      in review: the first ruling (distance only) rested on units cutting line of effect, which they do not.
--   3. Ignored: other UNITS, of both sides, for the line of sight of a ranged attack, the line of sight that
--      declares a charge, and the charge's path. Not ignored: husks, terrain, the battlefield edge; the charger still
--      ends on a free spot (no base overlap); Obscuring still applies.
--   4. Charges and ranged attacks only (every door that validates them through the common predicates), never a
--      plain move, a melee attack without a charge, or a spell; never an attack on the attacker's own unit.
--
-- Every unit is a REAL CARD_DB row. Positions are inches (Config.SCALE_FACTOR 1); every base is 0.75" unless said.

require("config")
require("cards")
require("card_id_map")
require("card_id_map_overrides")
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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("test_harness")
require("flow")
require("main")
require("game_log")

local PRISTINE_EVENTS = Events.snapshot()

local HOUND = "Hunter's Scenthound"
local ARCHER = "Deadeye Archer" -- RNG 8, Ranged Only, no Pinpoint
local RAIDER = "Boneclaw Raider" -- SPD 6, HP 12, DEF 12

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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Movement.query_memo_close()
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._charge_skill_armed = nil
    Flow._record = nil
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Movement.query_memo_close()
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    Phases._action_mode = nil
    Flow._record = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, pos, card_name, o)
    o = o or {}
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = o.health or stats.hp,
        base_radius = o.r,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function husk(id, pos)
    State.husks[id] = { guid = nil, position = pos, relic_name = nil, active = true }
end

local function wall(id, poly, kind)
    local cx = (poly[1][1] + poly[3][1]) / 2
    local cz = (poly[1][2] + poly[3][2]) / 2
    Terrain.register_terrain({
        guid = id,
        card_name = "Wall " .. id,
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, 0 }, 0),
        regions = { { kind = kind or "tall", polygon = poly } },
        skills = {},
    })
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function activate_door(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Phases._action_activate(State.units[uid].owner, uid)
    assert.are.equal("action_choose_action", pending_type(), chat())
end

local function attack_target_ids(uid)
    local out = {}
    for _, t in ipairs(Phases._get_valid_attack_targets(uid) or {}) do
        out[#out + 1] = (type(t) == "table" and t.unit_id or t) .. ":" .. tostring(type(t) == "table" and t.attack_type)
    end
    table.sort(out)
    return out
end

-- The ranged board: the Archer A (player1) at the origin, the target T (player2) 7" east (rim 5.5, in RNG 8),
-- an enemy unit S screening the whole of T's base at 3.5" (every line from A to T's rim crosses it).
local function ranged_board()
    card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
    card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
    card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
end

-- ===========================================================================
describe("S203 S0 -- Hunter's Scenthound and Spotter are supported", function()
    it("Hunter's Scenthound is a CARD_DB basic unit with Spotter and Clumsy", function()
        local cd = CARD_DB[HOUND]
        assert.is_table(cd, "Hunter's Scenthound is in CARD_DB")
        assert.are.equal("unit", cd.card_type)
        assert.are.equal("basic", cd.rank)
        assert.are.equal(2, cd.echo_cost)
        local s = Bridge._map_card_stats(cd)
        assert.are.same({ 2, "3/2", 8, 11, 10 }, { s.acc, s.pow, s.spd, s.def, s.hp })
        assert.are.same({ "Spotter", "Clumsy" }, { cd.skills[1].name, cd.skills[2].name })
        assert.is_true(EffectRegistry.BUILTIN_SKILLS["Spotter"])
        assert.is_true(EffectRegistry.is_skill_implemented("Spotter"))
        assert.are.equal(6, Movement.SPOTTER_RANGE_INCHES)
    end)
end)

-- ===========================================================================
describe("S203 S1 -- ranged attacks: line of sight through units for a target within 6 inches", function()
    it("control: the screen blocks the shot", function()
        ranged_board()
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
    end)

    it("an allied Scenthound within 6 inches of the target: the shot sees through the screen", function()
        ranged_board()
        card_unit("H", "player1", { 7, 1, 4 }, HOUND) -- rim 2.5 from T
        assert.is_true(Movement.spotter_covers("A", "T"))
        local v = Combat.validate_ranged_attack("A", "T")
        assert.is_true(v.valid, tostring(v.reason))
    end)

    it("the 6-inch boundary: 6.0 helps, 6.1 does not", function()
        ranged_board()
        card_unit("H", "player1", { 7, 1, 7.5 }, HOUND) -- rim exactly 6.0
        assert.is_true(Combat.validate_ranged_attack("A", "T").valid)
        State.units.H.position = { 7, 1, 7.6 } -- rim 6.1
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
    end)

    -- Fix round (F2): the 6 inches is a measurement, so it needs line of effect (July RB p11), Movement.is_within.
    it("a tall wall between the Scenthound and the target switches it off (control: no wall)", function()
        ranged_board()
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        assert.is_true(Movement.spotter_covers("A", "T"), "control: no wall, the Spotter covers T")
        assert.is_true(Combat.validate_ranged_attack("A", "T").valid, "control: no wall, the shot sees through S")
        wall("w", { { 5, 1.6 }, { 9, 1.6 }, { 9, 1.9 }, { 5, 1.9 } })
        assert.is_false(Movement.units_in_loe("H", "T"), "fixture: no line of effect from H to T")
        assert.is_true(Movement.units_in_loe("A", "T"), "fixture: the wall is not between A and T")
        assert.is_false(Movement.spotter_covers("A", "T"))
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
    end)

    it("an enemy Scenthound near the target does not help me", function()
        ranged_board()
        card_unit("H", "player2", { 7, 1, 4 }, HOUND)
        assert.is_false(Movement.spotter_covers("A", "T"))
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
    end)

    it("a defeated Scenthound does not help (gone, or at 0 health mid-defeat)", function()
        ranged_board()
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        State.units.H.health = 0
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
        State.units.H.health = 10
        State.units.H._defeating = true
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
        State.units.H._defeating = nil
        State.units.H = nil
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
    end)

    it("a husk is not a unit: it still blocks the shot", function()
        card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER, { r = 0.3 })
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        husk("h1", { 3.5, 1, 0 }) -- 0.4" husk, T's 0.3" base fully behind it
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
        State.husks.h1 = nil
        assert.is_true(Combat.validate_ranged_attack("A", "T").valid, "control: the husk was the blocker")
    end)

    it("a tall wall still blocks the shot", function()
        card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        wall("w", { { 3.4, -3 }, { 3.6, -3 }, { 3.6, 3 }, { 3.4, 3 } })
        assert.are.equal("no line of sight", Combat.validate_ranged_attack("A", "T").reason)
    end)

    it("never against the attacker's own unit (the ownership-free geometry Shifting Winds reads)", function()
        card_unit("A", "player1", { 0, 1, 0 }, ARCHER)
        card_unit("X", "player1", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        assert.is_false(Movement.spotter_covers("A", "X"))
        assert.are.equal("no line of sight", Combat.validate_attack_geometry("A", "X", "ranged").reason)
    end)

    it("the seat's attack buttons list the target only with the Spotter, and the shot resolves", function()
        ranged_board()
        activate_door("A")
        assert.are.same({ "S:ranged" }, attack_target_ids("A"), "the screen itself can be shot")
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        assert.are.same({ "S:ranged", "T:ranged" }, attack_target_ids("A"))
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ action = "attack", target_id = "T", attack_type = "ranged" })
        assert.is_true((State.units.T.health or 12) < 12, chat())
    end)
end)

-- ===========================================================================
describe("S203 S2 -- charges: declaration line of sight and the path", function()
    -- The charge board: the Raider C (player1, SPD 6) at the origin, the target T 7" east, an enemy unit S in the way.
    local function charge_board()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        Engagement.update()
    end

    it("control: the screen blocks the declaration's line of sight", function()
        charge_board()
        assert.are.equal("no line of sight to target", Movement.validate_charge("C", "T").reason)
    end)

    it("with an allied Scenthound near the target: declared, and the straight-in landing passes through S", function()
        charge_board()
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        assert.is_true(Movement.validate_charge("C", "T").valid)
        local dest = Movement.charge_landing_point("C", "T")
        assert.is_table(dest, "a landing past the screen")
        assert.is_true(dest[1] > 3.5 + 1.5, "beyond S: " .. tostring(dest[1]))
        assert.is_table(Movement.charge_door_landing("C", "T"), "the door the bot and Frenzied read agrees")
    end)

    it("the seat's charge drag goes through the screen and the charge attack resolves", function()
        charge_board()
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        activate_door("C")
        Combat._die_override = 15
        Combat._die_override_persist = true
        State.resolve_decision({ action = "charge", destination = { 5.45, 1, 0 } })
        if pending_type() == "action_charge_pick_target" then
            State.resolve_decision({ target_id = "T" })
        end
        local x = State.units.C.position[1] or State.units.C.position.x
        assert.is_true(x > 5, "C landed beside T: " .. tostring(x) .. "\n" .. chat())
        assert.is_true(State.units.T.health < 12, chat())
        assert.are.equal(3.5, State.units.S.position[1], "S was not moved")
    end)

    it("the landing check does not count the target itself (clause 3's tolerance still applies)", function()
        -- A landing 0.3" into the target is within clause 3's 0.5" tolerance; the Spotter's landing check
        -- (clause 4, which a walker's path sweep used to stand in for) must not refuse it as an overlap.
        charge_board()
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        local land = Movement.validate_charge_destination("C", "T", { 5.8, 1, 0 })
        assert.is_true(land.valid, tostring(land.reason))
    end)

    it("the landing must be free: a unit on the landing spot refuses it", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("O", "player2", { 5.0, 1, 0 }, RAIDER) -- covers both landings on the line
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        Engagement.update()
        assert.is_true(Movement.validate_charge("C", "T").valid)
        local land = Movement.validate_charge_destination("C", "T", { 5.49, 1, 0 })
        assert.is_false(land.valid)
        assert.truthy(tostring(land.reason):find("overlaps", 1, true), tostring(land.reason))
        assert.is_nil((Movement.charge_landing_point("C", "T")))
    end)

    it("a husk in the charger's path still blocks it (control: a unit there does not)", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        husk("h1", { 3.5, 1, 0.9 }) -- off the centre line (LoS clear), inside the swept band
        -- S246: a charge may sidestep inside its traced line; h2, clear of the
        -- straight lane, closes the gap below h1 (1.4" between rims, the base is 1.5")
        husk("h2", { 3.5, 1, -1.3 })
        Engagement.update()
        assert.is_true(Movement.validate_charge("C", "T").valid, "fixture: the centre line is clear")
        local land = Movement.validate_charge_destination("C", "T", { 5.49, 1, 0 })
        assert.is_false(land.valid)
        assert.truthy(tostring(land.reason):find("h1", 1, true), tostring(land.reason))
        State.husks.h1 = nil
        card_unit("U", "player2", { 3.5, 1, 0.9 }, RAIDER, { r = 0.4 })
        assert.is_true(Movement.validate_charge_destination("C", "T", { 5.49, 1, 0 }).valid)
        State.units.H = nil
        assert.is_false(
            Movement.validate_charge_destination("C", "T", { 5.49, 1, 0 }).valid,
            "control: without the Spotter the unit blocks"
        )
    end)

    it("short terrain in the path still blocks it", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        -- S246: wide enough that no sidestep inside the traced line passes it
        wall("low", { { 3.4, -1.5 }, { 3.6, -1.5 }, { 3.6, 1.5 }, { 3.4, 1.5 } }, "short")
        Engagement.update()
        local land = Movement.validate_charge_destination("C", "T", { 5.49, 1, 0 })
        assert.is_false(land.valid, "short terrain blocks a walker")
    end)

    it("the Scenthound's own charge through a screen (it is an ally of itself)", function()
        card_unit("H", "player1", { 0, 1, 0 }, HOUND)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER) -- rim 5.5 from H
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_true(Movement.validate_charge("H", "T").valid)
        assert.is_table(Movement.charge_landing_point("H", "T"))
    end)

    it("an enemy Scenthound near the target does not help my charge", function()
        charge_board()
        card_unit("H", "player2", { 7, 1, 4 }, HOUND)
        assert.are.equal("no line of sight to target", Movement.validate_charge("C", "T").reason)
    end)

    it("a plain move is untouched: the same answer with and without the Spotter", function()
        charge_board()
        local before = Movement.validate_move("C", { 5.4, 1, 0 })
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 5.4, 1, 0 }, 0.75, { C = true })
        assert.is_false(clear, "the bare path predicate still sees the unit")
        local after = Movement.validate_move("C", { 5.4, 1, 0 })
        assert.are.same({ before.valid, before.reason }, { after.valid, after.reason })
    end)
end)

-- ===========================================================================
describe("S203 S3 -- the per-query memo never mixes answers with and without a Spotter", function()
    it("validate, add a Spotter in range, validate again: the new answer; then remove it", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        Engagement.update()
        Movement.query_memo_open()
        assert.is_false(Movement.validate_charge("C", "T").valid)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        assert.is_true(Movement.validate_charge("C", "T").valid, "a cached refusal was not reused")
        State.units.H = nil
        assert.is_false(Movement.validate_charge("C", "T").valid, "a cached acceptance was not reused")
        Movement.query_memo_close()
    end)

    it("the Spotter moving out of / into range flips the memoised answer", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        Engagement.update()
        Movement.query_memo_open()
        assert.is_true(Movement.validate_charge("C", "T").valid)
        State.units.H.position = { 7, 1, 9 }
        assert.is_false(Movement.validate_charge("C", "T").valid)
        State.units.H.position = { 7, 1, 4 }
        assert.is_true(Movement.validate_charge("C", "T").valid)
        Movement.query_memo_close()
    end)

    it("Spotter granted to a unit already on the board flips the memoised answer (and its removal)", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        card_unit("Y", "player1", { 7, 1, 4 }, RAIDER)
        Engagement.update()
        Movement.query_memo_open()
        assert.is_false(Movement.validate_charge("C", "T").valid)
        assert.are.same({}, attack_target_ids("C"))
        EffectRegistry.grant_skill("Y", { source_id = "s203_grant", skill_name = "Spotter" })
        assert.is_true(Movement.validate_charge("C", "T").valid, "the grant is seen inside the memo")
        EffectRegistry.ungrant_skill("Y", "s203_grant")
        assert.is_false(Movement.validate_charge("C", "T").valid, "and so is its removal")
        Movement.query_memo_close()
    end)

    -- Fix round (F2): the Spotter's 6 inches needs line of effect, so terrain is part of its answer; the board
    -- snapshot holds the terrain list (Movement._board_snapshot), so a wall placed mid-memo is seen.
    it("a tall wall placed between the Scenthound and the target inside an open memo flips the answer", function()
        card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
        card_unit("S", "player2", { 3.5, 1, 0 }, RAIDER)
        card_unit("H", "player1", { 7, 1, 4 }, HOUND)
        Engagement.update()
        Movement.query_memo_open()
        assert.is_true(Movement.validate_charge("C", "T").valid)
        wall("w", { { 5, 1.6 }, { 9, 1.6 }, { 9, 1.9 }, { 5, 1.9 } })
        assert.is_false(Movement.validate_charge("C", "T").valid, "a cached acceptance was not reused")
        Movement.query_memo_close()
    end)
end)
