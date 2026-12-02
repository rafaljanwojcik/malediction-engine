-- S123 -- three owner rulings (2026-11-15). The owner: "FAQ is above my
-- rulings".
--
-- 1. ENGAGEMENT needs line of effect -- "change it then, according to
--    rulebook". July 2026 RB p11: "Nearby enemy units (within 1") and line of
--    effect (LoE) are considered engaged in melee combat." Two units within 1"
--    across a tall wall are NOT engaged: no retaliation when one leaves or
--    shoots, and either may claim a relic. The predicate is Movement.is_nearby
--    (distance, then Movement.units_in_loe -- symmetric), applied by
--    Engagement.update.
-- 2. HEAL reaches max(nearby, RNG): "An ally nearby or within RNG (range stat
--    of the unit) recovers N health" -- Sigrith (RNG 0) heals at 1", not 6";
--    a Priest (RNG 6) at 6". The healer may heal itself (FAQ July 2026 HEAL:
--    "Q: Can a unit with this ability target itself? A: Yes.").
-- 3. PROTECTION works while the protector is exhausted: "Once per activation,
--    this unit may absorb damage that would be dealt to a nearby ally." -- no
--    refreshed condition. The cap counts against the current activation.
--
-- Real CARD_DB rows (Knight of Astaris, Truestone Exemplar, Rogarth, Sigrith
-- Andravos, Valcarist Priest), logical units at base radius 0.5", headless
-- Bridge, a real tall Terrain region.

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
require("hud_compat")
require("bridge")
require("ui")

local PRISTINE_EVENTS = Events.snapshot()

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Terrain.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = function() end
    Combat._die_override = nil
    State.current_phase = "action"
    State.initiative = "player2"
    State.active_player = "player2"
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.players.player1.mastery = 0
    State.players.player2.mastery = 0
    _G.printToAll = function() end
    _G.getObjectFromGUID = function()
        return nil
    end
    _G.getAllObjects = function()
        return {}
    end
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Terrain.reset()
    _tts_mock.restore()
end)

---A unit from its real CARD_DB row (stats through the deploy mapper, the
---printed skills), registered the way deploy does. base_radius 0.5" (the LoE rim
---samples); headless Bridge.within_rim measures every base at its 0.75" fallback.
local function card_unit(id, owner, card_name, pos, opts)
    opts = opts or {}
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
        health = opts.health or stats.hp,
        attachments = {},
        base_radius = 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---A tall wall along the z axis at x = 0, 0.2" thick and 6" long: no rim
---sample of a 0.5" base within 1" of it can see round it.
local function wall()
    local poly = { { -0.1, -3 }, { 0.1, -3 }, { 0.1, 3 }, { -0.1, 3 } }
    Terrain.register_terrain({
        guid = "s123_wall",
        card_name = "S123 Wall",
        position = { 0, 0, 0 },
        footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

---A tall post far away (x = 20): terrain is on the board, but crosses no line
---below.
local function far_post()
    local poly = { { 19.9, -0.1 }, { 20.1, -0.1 }, { 20.1, 0.1 }, { 19.9, 0.1 } }
    Terrain.register_terrain({
        guid = "s123_post",
        card_name = "S123 Post",
        position = { 20, 0, 0 },
        footprint = Geometry.make_footprint({ poly }, { 20, 0 }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

-- A (player1) at x = -0.6, E (player2) at x = 0.6: centres 1.2" apart, rims
-- touching (0.75" headless radii) -- within 1" of each other either way.
local function pair()
    card_unit("A", "player1", "Knight of Astaris", { -0.6, 1, 0 })
    card_unit("E", "player2", "Truestone Exemplar", { 0.6, 1, 0 })
    assert.is_true(Movement.is_within_distance("A", "E", 1), 'PRECONDITION: the two are within 1"')
end

describe("S123 ruling 1: engagement needs line of effect (July 2026 RB p11)", function()
    it('within 1" with line of effect: engaged, both ways', function()
        pair()
        Engagement.update()
        assert.is_true(Engagement.is_engaged("A"))
        assert.is_true(Engagement.is_engaged("E"))
        assert.is_true(Engagement.is_engaged_with("A", "E"))
        assert.is_true(Engagement.is_engaged_with("E", "A"))
        assert.is_true(Movement.is_nearby("A", "E"))
    end)

    it('within 1" across a tall wall: NOT engaged, for either unit', function()
        pair()
        wall()
        assert.is_false(Movement.units_in_loe("A", "E"), "PRECONDITION: the wall blocks LoE both ways")
        Engagement.update()
        assert.is_false(Engagement.is_engaged("A"))
        assert.is_false(Engagement.is_engaged("E"))
        assert.is_false(Engagement.is_engaged_with("E", "A"))
        assert.are.same({}, Engagement.get_engaged_enemies("A"))
        assert.is_false(Movement.is_nearby("A", "E"))
        assert.is_false(Movement.is_nearby("E", "A"), "symmetric")
    end)

    it("a wall raised between an engaged pair breaks the engagement on the next update", function()
        pair()
        Engagement.update()
        assert.is_true(Engagement.is_engaged("A"), "PRECONDITION")
        local removed
        Events.on("on_engagement_changed", function(ev)
            removed = ev.removed
        end, { source_id = "s123_change_spy" })
        wall()
        Engagement.update()
        assert.is_false(Engagement.is_engaged("A"))
        assert.are.equal(1, removed and #removed or 0, "the pair is reported removed")
    end)

    it("no retaliation on leaving across the wall; retaliation with line of effect", function()
        pair()
        Engagement.update()
        assert.are.same({ "E" }, Engagement.check_retaliation("A", "move").retaliators, "PRECONDITION")
        wall()
        Engagement.update()
        local ret = Engagement.check_retaliation("A", "move")
        assert.is_false(ret.has_retaliators)
        assert.is_false(Engagement.check_retaliation("E", "move").has_retaliators)
    end)

    it("a ranged shot provokes nothing across the wall; it does with line of effect", function()
        pair()
        Engagement.update()
        assert.is_true(Engagement.check_retaliation("A", "ranged_attack").has_retaliators, "PRECONDITION")
        wall()
        Engagement.update()
        assert.is_false(Engagement.check_retaliation("A", "ranged_attack").has_retaliators)
    end)

    it('the unit may claim a relic with an enemy within 1" across the wall; not without the wall', function()
        pair()
        -- The husk on A's side, 2.2" (centres) from E: E is not nearby it.
        State.add_test_husk({ husk_id = "h1", position = { -1.6, 1, 0 } })
        Engagement.update()
        local engaged = Endgame.can_claim_relic("A", "h1")
        assert.is_false(engaged.valid, "PRECONDITION: engaged A cannot claim")
        assert.are.equal("unit is engaged", engaged.reason)
        wall()
        Engagement.update()
        local res = Endgame.can_claim_relic("A", "h1")
        assert.is_true(res.valid, "claim refused: " .. tostring(res.reason))
    end)

    it("cost: a pair out of reach traces no LoE; a clear pair one; a walled pair at most 2 x (1 + 32)", function()
        local traces = 0
        local real = Terrain.segment_blocked_by_region
        Terrain.segment_blocked_by_region = function(...)
            traces = traces + 1
            return real(...)
        end
        far_post()
        card_unit("A", "player1", "Knight of Astaris", { -0.6, 1, 0 })
        card_unit("F", "player2", "Truestone Exemplar", { 5, 1, 0 })
        Engagement.update()
        assert.are.equal(0, traces, "out of reach: no trace")
        card_unit("E", "player2", "Truestone Exemplar", { 0.6, 1, 0 })
        traces = 0
        Engagement.update()
        assert.are.equal(1, traces, "one clear centre line for the one pair in reach")
        assert.is_true(Engagement.is_engaged_with("A", "E"))
        wall()
        traces = 0
        Engagement.update()
        assert.is_false(Engagement.is_engaged_with("A", "E"))
        assert.is_true(traces <= 66, "walled pair: " .. traces .. " traces")
    end)
end)

describe("S123 ruling 2: Heal reaches max(nearby, RNG); the healer may heal itself", function()
    local function begin(uid)
        State.active_player = State.units[uid].owner
        State.initiative = State.active_player
        State.activation_order.last_player = (State.active_player == "player1") and "player2" or "player1"
        local res = Actions.begin_activation(uid)
        assert.is_true(res and res.valid or false, "fixture: " .. tostring(res and res.reason))
    end

    it('Sigrith (RNG 0) heals an ally nearby (0.4" rim), not one 1.5" away', function()
        card_unit("SG", "player1", "Sigrith Andravos", { 0, 1, 0 })
        assert.are.equal(0, Combat.effective_stat("SG", "rng"), "PRECONDITION: Sigrith prints RNG 0")
        card_unit("NEAR", "player1", "Knight of Astaris", { 1.9, 1, 0 })
        card_unit("MID", "player1", "Knight of Astaris", { 0, 1, 3.0 })
        begin("SG")
        assert.is_true(APSkills.is_valid_target("SG", "Heal", "NEAR"))
        assert.is_false(APSkills.is_valid_target("SG", "Heal", "MID"), '1.5" is not nearby (was 6")')
    end)

    it("Sigrith may heal herself, and the target list offers her", function()
        card_unit("SG", "player1", "Sigrith Andravos", { 0, 1, 0 })
        begin("SG")
        assert.is_true(APSkills.is_valid_target("SG", "Heal", "SG"))
        local offered = {}
        for _, t in ipairs(Phases._get_valid_skill_targets("SG", "Heal", APSkills.DEFINITIONS["Heal"])) do
            offered[t.unit_id] = true
        end
        assert.is_true(offered.SG, "the healer is in its own target list")
    end)

    it('a Valcarist Priest (RNG 6) heals at 5.5" rim, not at 6.5"; and nearby', function()
        card_unit("PR", "player1", "Valcarist Priest", { 0, 1, 0 })
        assert.are.equal(6, Combat.effective_stat("PR", "rng"), "PRECONDITION: the Priest prints RNG 6")
        card_unit("IN", "player1", "Knight of Astaris", { 7.0, 1, 0 })
        card_unit("OUT", "player1", "Knight of Astaris", { 0, 1, 8.0 })
        card_unit("ADJ", "player1", "Knight of Astaris", { -1.5, 1, 0 })
        begin("PR")
        assert.is_true(APSkills.is_valid_target("PR", "Heal", "IN"))
        assert.is_false(APSkills.is_valid_target("PR", "Heal", "OUT"))
        assert.is_true(APSkills.is_valid_target("PR", "Heal", "ADJ"))
        assert.is_true(APSkills.is_valid_target("PR", "Heal", "PR"), "self (FAQ HEAL)")
    end)
end)

describe("S123 ruling 3: Protection works while the protector is exhausted", function()
    -- Knight (KN, Protection 1) nearby Rogarth (RG): rims touching. The
    -- enemy Truestone (EN) stands beside Rogarth.
    local function board()
        card_unit("KN", "player1", "Knight of Astaris", { 0, 1, 0 })
        card_unit("RG", "player1", "Rogarth, the Breaker", { 1.5, 1, 0 })
        card_unit("EN", "player2", "Truestone Exemplar", { 2.6, 1, 0 })
        card_unit("EN2", "player2", "Truestone Exemplar", { 2.6, 1, 2 })
        assert.is_true(Movement.is_within("KN", "RG", 1), "PRECONDITION: the Knight is nearby Rogarth")
    end

    local offers
    local function hit_rogarth(amount, source)
        offers = 0
        State._decision_auto_resolver = function(d)
            if d.type == "damage_absorb" then
                offers = offers + 1
                return { absorb = true }
            end
            return nil
        end
        local completed = 0
        Combat.apply_damage("RG", amount, { source = "attack", source_unit_id = source or "EN" }, function()
            completed = completed + 1
        end)
        assert.are.equal(1, completed, "the damage drain completed once")
    end

    it("an exhausted Knight (it activated earlier this round) absorbs for its ally", function()
        board()
        State.units.KN.exhausted = true
        local res = Actions.begin_activation("EN")
        assert.is_true(res and res.valid or false, "fixture: " .. tostring(res and res.reason))
        local kn_hp, rg_hp = State.units.KN.health, State.units.RG.health
        hit_rogarth(3)
        assert.are.equal(1, offers, "the absorb is offered")
        assert.are.equal(kn_hp - 3, State.units.KN.health, "the Knight took the 3")
        assert.are.equal(rg_hp, State.units.RG.health, "Rogarth took nothing")
        assert.is_true(State.units.KN.exhausted, "absorbing neither refreshes nor needs a refresh")
    end)

    it("the ACTIVE Knight (exhausted at its activation start) is offered the absorb", function()
        board()
        State.active_player = "player1"
        State.initiative = "player1"
        State.activation_order.last_player = "player2"
        local res = Actions.begin_activation("KN")
        assert.is_true(res and res.valid or false, "fixture: " .. tostring(res and res.reason))
        assert.is_true(State.units.KN.exhausted, "PRECONDITION: activation exhausts at its start")
        local kn_hp = State.units.KN.health
        hit_rogarth(3)
        assert.are.equal(1, offers)
        assert.are.equal(kn_hp - 3, State.units.KN.health)
    end)

    it("Protection 1: once per activation -- the cap resets with the next activation", function()
        board()
        State.units.KN.exhausted = true
        assert.is_true(Actions.begin_activation("EN").valid, "fixture")
        hit_rogarth(2)
        assert.are.equal(1, offers, "first hit: offered")
        hit_rogarth(2)
        assert.are.equal(0, offers, "second hit in the same activation: not offered")
        -- EN2's activation is a new one: the cap counts against the current
        -- activation (State.current_activation.protection_uses).
        State.current_activation = nil
        State.activation_order.last_player = "player1"
        assert.is_true(Actions.begin_activation("EN2").valid, "fixture")
        hit_rogarth(2, "EN2")
        assert.are.equal(1, offers, "a new activation: offered again")
    end)
end)
