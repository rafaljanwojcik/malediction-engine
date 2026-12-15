-- S128 -- the owner's calls of 2026-11-15 on the questions S125 / S126 left open
-- (docs/reference/faq_july2026_engine_check.md section 4). Authority: card text >
-- the official rulebook / FAQ > the owner's rulings ("FAQ is above my rulings",
-- owner 2026-11-15) > older recorded rulings. One `describe` per item; every unit
-- is a REAL CARD_DB row; each describe quotes the text it pins (document + page).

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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("flow")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- POW 4/2, Dash, Nimble, no Reach
local SENTRIES = "Gilded Sentries" -- Reach 2
local R = 0.75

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
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    Bridge.get_base_radius = function()
        return R
    end
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, pos, card_name, health)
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
        guid = "standee_" .. id,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

local function spd_of(uid)
    return Combat.effective_stat(uid, "spd")
end

-- ===========================================================================
describe("S128 item 2 -- CHARGE RANGE: the target may be 2x SPD + melee reach away", function()
    -- July 2026 rulebook p22 CHARGE, step 2: "The player checks if the chosen
    -- unit has any unimpeded paths to enemies not engaged to it, in LoS of it,
    -- and is able to get in melee reach with 2x [SPD]." Step 4: "The chosen unit
    -- must move up to 2x [SPD] along an unimpeded path to become in reach of
    -- performing a melee attack against the target of the charge."
    it("C1. a target whose rim is 2x SPD + 0.5 away is chargeable, with a computed landing", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        local s = spd_of("A")
        card_unit("T", "player2", { 2 * s + 0.5 + 2 * R, 1, 0 }, RAIDER)
        local v = Movement.validate_charge("A", "T")
        assert.is_true(v.valid, v.reason)
        local dest = Movement.charge_door_landing("A", "T")
        assert.is_table(dest, "a landing within 2x SPD and in melee reach")
        assert.is_true(Movement.to_inches(Movement.distance({ 0, 1, 0 }, dest)) <= 2 * s + 0.001)
    end)

    it("C2. a target whose rim is 2x SPD + 1.2 away (beyond 1 inch of reach) is not", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        local s = spd_of("A")
        card_unit("T", "player2", { 2 * s + 1.2 + 2 * R, 1, 0 }, RAIDER)
        local v = Movement.validate_charge("A", "T")
        assert.is_false(v.valid)
        assert.are.equal("target out of charge range", v.reason)
    end)

    it("C3. Reach 2 (Gilded Sentries) reaches 2x SPD + 2: the landing stops at its reach", function()
        card_unit("A", "player1", { 0, 1, 0 }, SENTRIES)
        local s = spd_of("A")
        card_unit("T", "player2", { 2 * s + 1.8 + 2 * R, 1, 0 }, RAIDER)
        assert.is_true(Movement.validate_charge("A", "T").valid)
        local dest = Movement.charge_door_landing("A", "T")
        assert.is_table(dest, "the reach-2 stop is the landing")
        local rim = Movement.to_inches(Movement.distance(dest, State.units.T.position)) - 2 * R
        assert.is_true(rim > 1.5 and rim <= 2.001, "landed at its reach, not at 1 inch: " .. rim)
    end)

    it("C5. a DRAG drop at the Reach-2 distance is a charge on the target, not 'must land adjacent'", function()
        card_unit("A", "player1", { 0, 1, 0 }, SENTRIES)
        local s = spd_of("A")
        card_unit("T", "player2", { 2 * s + 1.8 + 2 * R, 1, 0 }, RAIDER)
        activate("A")
        local attacks = 0
        local orig = Actions.perform_attack
        Actions.perform_attack = function(a, t, kind, cb, opts)
            attacks = attacks + 1
            return orig(a, t, kind, cb, opts)
        end
        Combat._die_override = 1
        Combat._die_override_persist = true
        -- the drop: 2x SPD out, 1.8" rim to T (inside Reach 2, outside 1")
        Phases._action_charge_drag("A", { 2 * s, 1, 0 })
        Actions.perform_attack = orig
        assert.are.equal(1, attacks, chat())
        assert.is_falsy(chat():find("must land adjacent", 1, true))
    end)

    it("C4. the executor completes the charge from that range: AP spent, the melee attack made", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        local s = spd_of("A")
        card_unit("T", "player2", { 2 * s + 0.5 + 2 * R, 1, 0 }, RAIDER)
        activate("A")
        local attacks = 0
        local orig = Actions.perform_attack
        Actions.perform_attack = function(a, t, kind, cb, opts)
            attacks = attacks + 1
            return orig(a, t, kind, cb, opts)
        end
        Combat._die_override = 1
        Combat._die_override_persist = true
        Phases._action_charge_execute("A", "T", { 2 * s, 1, 0 })
        Actions.perform_attack = orig
        assert.are.equal(1, attacks, chat())
        assert.is_near(2 * s, State.units.A.position[1], 0.01)
    end)
end)

-- ===========================================================================
describe("S128 item 3 -- CHARGE PATH: the base stays on the traced LoS trajectory", function()
    -- July 2026 rulebook p12, Charge: "the charging unit must have LoS to any
    -- point of the target's base. The charging unit can slightly adjust its
    -- movement along the way to avoid obstacles as long as the unit's base does
    -- not leave the traced LoS trajectory." Charge Example 2: "while the Mauler
    -- can make it to the side of the Shieldmage, it cannot be positioned out of
    -- the traced LoS trajectory for the charge, even if it still finishes in
    -- reach of the destination point."
    local function fixture(skills)
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        if skills then
            State.units.A.skills = skills
            EffectRegistry.deregister_unit("A")
            EffectRegistry.register_unit_skills("A")
        end
        card_unit("T", "player2", { 7, 1, 0 }, RAIDER)
    end

    it("P1. a straight-in landing passes; a flank landing beside the target, in reach, is refused", function()
        fixture()
        local straight = Movement.validate_charge_destination("A", "T", { 5, 1, 0 })
        assert.is_true(straight.valid, straight.reason)
        -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on a
        -- traced line, Movement.charge_base_on_traced_line): the old flank
        -- (7, 1.5) -- base touching T's side, 90 degrees round -- keeps its
        -- base 0.7586" from the tangent line's end (radius 0.75 + 0.01): now
        -- legal by a hair, so the refused flank moves to (7.75, 1.31), 120
        -- degrees round in base contact, 0.96" off every traced line.
        local flank = Movement.validate_charge_destination("A", "T", { 7.75, 1, 1.31 })
        assert.is_false(flank.valid)
        assert.is_true(flank.off_trajectory)
        assert.are.equal("T", flank.blocker)
        assert.is_truthy(flank.reason:find("leaves the traced line of sight", 1, true), flank.reason)
        -- (7, 2.5): the S60 F7 flank, refused now
        assert.is_false(Movement.validate_charge_destination("A", "T", { 7, 1, 2.5 }).valid)
        -- S248: a landing 60 degrees round in base contact, (6.25, 1.31): its
        -- centre is off every ray to T's base (refused S128..S247) but its base
        -- is 0.63" from the clear tangent line -- legal ("can slightly adjust
        -- its movement ... as long as the unit's base does not leave the traced
        -- LoS trajectory", RB p12).
        assert.is_false(Movement.on_charge_trajectory({ 0, 1, 0 }, { 6.25, 1, 1.31 }, State.units.T))
        local side = Movement.validate_charge_destination("A", "T", { 6.25, 1, 1.31 })
        assert.is_true(side.valid, side.reason)
        -- S248: an adjusted landing carries its traced line, A's centre to T's base
        assert.is_table(side.trace)
        assert.are.equal(2, #side.trace)
        assert.is_near(0, Movement.to_inches(Movement.distance(side.trace[1], { 0, 1, 0 })), 1e-9)
        assert.is_true(Movement.to_inches(Movement.distance(side.trace[2], { 7, 1, 0 })) <= R + 1e-6)
        assert.is_nil(straight.trace, "a straight-in landing carries none")
    end)

    it("P2. a landing on a line traced to the EDGE of the target's base passes", function()
        fixture()
        -- the line from (0,0) to (7, 0.7) -- a point of T's base (radius 0.75);
        -- the landing (5.5, 0.55) is on it, in reach.
        assert.is_true(Movement.on_charge_trajectory({ 0, 1, 0 }, { 5.5, 1, 0.55 }, State.units.T))
        local res = Movement.validate_charge_destination("A", "T", { 5.5, 1, 0.55 })
        assert.is_true(res.valid, res.reason)
        -- just past the edge line (a ray missing the base by 0.05") is off it
        assert.is_false(Movement.on_charge_trajectory({ 0, 1, 0 }, { 7, 1, 0.8 + 0.06 }, State.units.T))
    end)

    it("P3. the rule binds a flyer too (the text has no exception)", function()
        fixture({ { name = "Flying", level = 1 } })
        assert.is_true(Movement.is_flying("A"))
        -- S248: the true flank of P1 (the old (7, 1.5) keeps its base on the line)
        assert.is_false(Movement.validate_charge_destination("A", "T", { 7.75, 1, 1.31 }).valid)
        assert.is_true(Movement.validate_charge_destination("A", "T", { 5, 1, 0 }).valid)
        -- S248: and a flyer's side landing on the line passes like a walker's
        assert.is_true(Movement.validate_charge_destination("A", "T", { 6.25, 1, 1.31 }).valid)
    end)

    it("P4. the drag executor refuses a flank drop: no AP spent, no attack", function()
        fixture()
        activate("A")
        local ap = State.current_activation.ap
        -- S248: the true flank of P1 (the old (7, 1.5) keeps its base on the line)
        Phases._action_charge_execute("A", "T", { 7.75, 1, 1.31 })
        assert.are.equal(ap, State.current_activation.ap, chat())
        assert.are.equal(0, State.units.A.position[1])
        assert.is_truthy(chat():find("leaves the traced line of sight", 1, true), chat())
    end)
end)

-- ===========================================================================
describe("S128 item 4 -- SHIFT AND TERRAIN: judged along the traced line", function()
    -- July 2026 rulebook p13, Shift: "Terrain effects will only apply to a
    -- shifting unit if the line traced for the shift crosses through the
    -- terrain." Owner 2026-11-15: a shift that merely STARTS on a piece does not
    -- cross it. Overrides ruling R-S63-1 (a shift is a hop) for shifts.
    local function fleshgardens(cx)
        -- Noxious Fleshgardens: Hazardous 3. A 2" square footprint at (cx, 0),
        -- no regions (the piece is a hazard here, never an obstacle).
        Terrain.register_terrain({
            guid = "fg",
            card_name = "Noxious Fleshgardens",
            position = { cx, 0, 0 },
            radius = 1.0,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
    end

    it("SH1. a shift whose line crosses the piece and lands beyond it takes the Hazardous damage", function()
        fleshgardens(0)
        card_unit("A", "player1", { -3, 1, 0 }, RAIDER)
        activate("A")
        local hp = State.units.A.health
        Phases._action_shift("A", { math.min(3, -3 + spd_of("A")), 1, 0 })
        assert.are.equal(hp - 3, State.units.A.health, chat())
        assert.is_truthy(chat():find("crosses Noxious Fleshgardens", 1, true), chat())
    end)

    it("SH2. a shift that only STARTS on the piece and leaves it does not", function()
        fleshgardens(0)
        card_unit("A", "player1", { 0.2, 1, 0 }, RAIDER)
        -- Outside an activation (no once-per-activation ledger to shadow the
        -- answer), the shift's own payload: from on the piece to clear ground.
        State.current_activation = nil
        local hp = State.units.A.health
        State.units.A.position = { 3.5, 1, 0 }
        Events.fire("on_move_resolved", {
            unit_id = "A",
            origin = { 0.2, 1, 0 },
            destination = { 3.5, 1, 0 },
            shift = true,
            traversal = "line",
        })
        assert.are.equal(hp, State.units.A.health, chat())
        -- the control: the same line from OFF the piece crosses it
        State.units.A.position = { 3.5, 1, 0 }
        Events.fire("on_move_resolved", {
            unit_id = "A",
            origin = { -3, 1, 0 },
            destination = { 3.5, 1, 0 },
            shift = true,
            traversal = "line",
        })
        assert.are.equal(hp - 3, State.units.A.health, chat())
    end)

    it("SH3. a shift whose line passes beside the piece (only the base rim would clip it) does not", function()
        fleshgardens(0)
        -- the centre line runs at z = 1.4: clear of the 1" half-width square, the
        -- 0.75 rim would clip it
        card_unit("A", "player1", { -3, 1, 1.4 }, RAIDER)
        activate("A")
        local hp = State.units.A.health
        Phases._action_shift("A", { math.min(3, -3 + spd_of("A")), 1, 1.4 })
        assert.are.equal(hp, State.units.A.health, chat())
    end)

    it("SH4. Trample Through ('an ally performs a shift') is judged the same way", function()
        fleshgardens(0)
        card_unit("C", "player1", { -8, 1, -5 }, RAIDER)
        card_unit("tt", "player1", { -3, 1, 0 }, RAIDER)
        activate("C")
        local hp = State.units.tt.health
        local def = Spells.DEFINITIONS["Trample Through"]
        Spells._resolvers["trample_through"](def, { "tt", { 3, 1, 0 } }, "player1", function() end)
        assert.are.equal(hp - 3, State.units.tt.health, chat())
    end)

    it("SH5. an ordinary MOVE keeps 'entering' (its swept base): the rim clip of SH3 ticks", function()
        fleshgardens(0)
        card_unit("A", "player1", { -3, 1, 1.4 }, RAIDER)
        activate("A")
        local hp = State.units.A.health
        Phases._action_move("A", { math.min(3, -3 + spd_of("A")), 1, 1.4 })
        assert.are.equal(hp - 3, State.units.A.health, chat())
    end)
end)

-- ===========================================================================
describe("S128 item 5 -- HEALTH is HP minus the damage suffered", function()
    -- July 2026 rulebook p27: "Health: A unit's health is their [HP] minus the
    -- damage they have suffered." FAQ p25 WILL OF THE FORGE: "If a unit is
    -- equipped with an item that grants an effect that increases [HP] has that
    -- item destroyed by the Caldera's Fist ability, decreasing its health to 0
    -- or less, is the unit defeated? A: Yes."
    local AMULET = "Amulet of Vigor" -- Max Health 3

    it("HP1. gaining +HP raises current health; losing it lowers it by the same (no clamp to max)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        local base = State.units.A.max_health
        State.units.A.health = base - 2 -- 2 damage suffered
        assert.is_true(EffectRegistry.equip_attachment("A", AMULET))
        assert.are.equal(base + 3, State.units.A.max_health)
        assert.are.equal(base + 1, State.units.A.health)
        assert.is_true(EffectRegistry.unequip_attachment("A", AMULET, nil, { reason = "returned" }))
        assert.are.equal(base, State.units.A.max_health)
        assert.are.equal(base - 2, State.units.A.health, "still 2 damage suffered")
    end)

    it("HP2. a unit with more damage than its printed HP is defeated when the +HP goes (Shatter)", function()
        card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("V", "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("V", AMULET))
        local max = State.units.V.max_health
        State.units.V.health = 4 -- max - 4 suffered; Shatter's 2 leaves 2; the -3 HP takes it to -1
        activate("A")
        local def = Spells.DEFINITIONS["Shatter"]
        local done = false
        local gone_at_tail = nil
        Spells._resolvers["shatter"](def, { "V", AMULET }, "player1", function()
            done = true
            gone_at_tail = State.units.V == nil
        end)
        assert.is_true(gone_at_tail, "the defeat resolved BEFORE the spell's tail")
        assert.is_true(max > 4)
        assert.is_nil(State.units.V, "defeated by the lost +HP: " .. chat())
        assert.is_true(done, "the spell's tail ran after the defeat")
        assert.is_truthy(chat():find("loses its bonus HP", 1, true), chat())
    end)

    it("HP3. the same loss on a unit that keeps health above 0 is no defeat (and no floor of 1 lifts it)", function()
        card_unit("V", "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("V", AMULET))
        State.units.V.health = 5
        EffectRegistry.unequip_attachment("V", AMULET, nil, { reason = "destroy" })
        assert.are.equal(2, State.units.V.health)
        assert.is_table(State.units.V)
    end)

    it("HP4. an exact loss to 0 defeats (health 3 of max+3 loses the 3)", function()
        card_unit("V", "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("V", AMULET))
        State.units.V.health = 3
        EffectRegistry.unequip_attachment("V", AMULET, nil, { reason = "destroy" })
        assert.is_nil(State.units.V, chat())
    end)

    it("HP5. a unit leaving play (deregister_unit) is not defeated by the +HP it loses on the way", function()
        card_unit("V", "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("V", AMULET))
        State.units.V.health = 2
        EffectRegistry.deregister_unit("V")
        assert.is_table(State.units.V)
        assert.is_falsy(chat():find("loses its bonus HP", 1, true))
    end)

    it("HP6. a held batch judges the end state: lose then regain the +HP inside it -- no defeat", function()
        card_unit("V", "player2", { 3, 1, 0 }, RAIDER)
        assert.is_true(EffectRegistry.equip_attachment("V", AMULET))
        State.units.V.health = 2
        EffectRegistry.hold_hp_defeats()
        EffectRegistry.unequip_attachment("V", AMULET, nil, { reason = "swap" })
        EffectRegistry.equip_attachment("V", AMULET, nil, { reason = "swap" })
        local ran = false
        EffectRegistry.release_hp_defeats(function()
            ran = true
        end)
        assert.is_true(ran)
        assert.are.equal(2, State.units.V.health)
        assert.is_table(State.units.V)
    end)
end)
