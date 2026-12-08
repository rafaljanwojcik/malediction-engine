-- Owner report 2026-12-08: "a relic can be claimed through a wall of terrain".
--
-- game_rules.md §12: "A unit must claim if ALL four conditions are true:
-- 1. Unit is nearby a husk (within 1" and in LoE). 2. Unit is not engaged.
-- 3. No enemies are nearby the husk (within 1"). 4. The unit is not already
-- equipped with a relic." §8: LoE is "Blocked by: tall obstacles only".
--
-- FINDING (this spec pins it): the claim check ALREADY requires line of effect
-- (S121: Endgame.can_claim_relic -> _unit_nearby_husk ->
-- Movement.is_within_position -> Movement.unit_point_in_loe), and tall terrain
-- does block it for a husk target. What lets a claim through a wall is the
-- shape of the LoE test, which this spec records as CURRENT behaviour (owner
-- rulings wanted, see the "current behaviour" block):
--   * it is SYMMETRIC: clear when the unit's centre reaches any point of the
--     husk's base OR the husk's centre reaches any point of the UNIT's base.
--     A live base is 1.15"-1.31", so the second line can go round the end of
--     a short wall the unit's own centre cannot see past;
--   * a line whose origin is inside a tall region is not blocked by that
--     region (Terrain.segment_blocked_by_region's origin-inside exemption);
--   * only `tall` regions block; a piece drawn as a wall but authored `short`
--     (or with no region) does not.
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
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()
local PP = Bot._PP
local H = Bot._H

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function unit(uid, owner, x, z, radius)
    State.add_test_unit({ unit_id = uid, owner = owner, card_name = "Card " .. uid, position = { x, 1, z } })
    State.units[uid].base_radius = radius or 0.75
    return uid
end

local function husk(id, x, z)
    State.husks[id] = { husk_id = id, position = { x, 1, z }, active = true }
end

---A terrain piece with one region of `kind` ("tall" / "short"), or none.
local function piece(guid, x0, z0, x1, z1, kind)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    Terrain.register_terrain({
        guid = guid,
        card_name = "Claim LoE " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
        regions = kind and { { kind = kind, polygon = poly } } or {},
        skills = {},
    })
end

local function claim_prompts()
    local offered = {}
    State._decision_auto_resolver = function(d)
        if d.type == "end_phase_claim_order" then
            return State.initiative
        end
        if d.type == "relic_claim" then
            for _, c in ipairs((d.context and d.context.claimable) or {}) do
                table.insert(offered, c.unit_id .. "@" .. c.husk_id)
            end
            local c = d.context.claimable[1]
            return { unit_id = c.unit_id, husk_id = c.husk_id, source = { type = "deck" } }
        end
        return nil
    end
    Endgame.process_end_phase(function() end)
    State._decision_auto_resolver = nil
    return offered
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Terrain.reset()
    State.current_phase = "end"
    State.round = 2
    State.initiative = "player1"
    State.husks = {}
    State.bot_players = {}
    State.relic_deck = { "Claim LoE Relic" }
    State.relic_display = {}
    _G.CARD_DB["Claim LoE Relic"] = { card_type = "relic", name = "Claim LoE Relic", skills = {} }
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    H.reset()
    stub(_G, "printToAll", function() end)
    stub(Bridge, "tell", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.CARD_DB["Claim LoE Relic"] = nil
    State._decision_auto_resolver = nil
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    H.reset()
    _tts_mock.restore()
end)

-- The board: the unit (base 0.75") at (0, 0), the husk (no standee: 0.4") at
-- (0, 1.6) -- rim to rim 0.45", inside the 1" claim range.
local function board()
    unit("u", "player1", 0, 0)
    husk("h", 0, 1.6)
    Engagement.update()
end

describe("claim across terrain: the engine", function()
    it("fixture: within 1 inch rim to rim", function()
        board()
        assert.is_true(
            Movement.rim_distance_position("u", State.husks.h.position, Endgame.husk_radius(State.husks.h)) <= 1
        )
    end)

    it("no terrain: the unit claims, and is offered the claim", function()
        board()
        assert.is_true(Endgame.can_claim_relic("u", "h").valid)
        assert.are.same({ "u@h" }, claim_prompts())
        assert.is_nil(State.husks.h, "claimed")
    end)

    it("a tall wall between them: no claim, not offered, and the refusal says LoE", function()
        board()
        piece("wall", -3, 0.9, 3, 1.1, "tall")
        local c = Endgame.can_claim_relic("u", "h")
        assert.is_false(c.valid)
        assert.are.equal("unit too far from husk", c.reason)
        assert.is_true(c.no_loe)
        assert.are.same({}, Endgame._find_valid_claims("player1"))
        assert.are.same({}, claim_prompts(), "no relic_claim prompt offers it")
        assert.is_not_nil(State.husks.h, "the husk is still there")
    end)

    it("the same wall authored SHORT (blocks movement, not LoE): the unit claims", function()
        board()
        piece("wall", -3, 0.9, 3, 1.1, "short")
        assert.is_true(Endgame.can_claim_relic("u", "h").valid)
    end)

    it("a piece with no region (plain art) between them: the unit claims", function()
        board()
        piece("plain", -3, 0.9, 3, 1.1, nil)
        assert.is_true(Endgame.can_claim_relic("u", "h").valid)
    end)

    it("a unit standing ON a (short) piece next to the husk claims", function()
        board()
        piece("ledge", -2, -2, 2, 0.5, "short")
        assert.is_true(Endgame.can_claim_relic("u", "h").valid)
    end)

    it("a unit standing ON a short piece with a tall wall beyond it still cannot claim", function()
        board()
        piece("ledge", -2, -2, 2, 0.5, "short")
        piece("wall", -3, 0.9, 3, 1.1, "tall")
        assert.is_false(Endgame.can_claim_relic("u", "h").valid)
    end)

    it("an enemy across the wall does not contest (condition 3 reads LoE too today)", function()
        board()
        unit("e", "player2", 0, 3.2) -- rim 0.45" from the husk on the far side
        piece("wall", -3, 2.25, 3, 2.35, "tall")
        Engagement.update()
        assert.is_true(Endgame.can_claim_relic("u", "h").valid, "CURRENT: a walled-off enemy does not contest")
        Terrain.reset()
        assert.are.equal("enemy unit near husk", Endgame.can_claim_relic("u", "h").reason)
    end)
end)

describe("claim across terrain: CURRENT behaviour pending owner rulings", function()
    it("symmetric LoE: a short tall wall the unit's centre cannot see past, a live 1.2-inch base -> claims", function()
        -- unit (0, 0) base 1.2"; husk (0, 1.9), rim 0.3"; a tall stub 0.7"
        -- wide between them (x -0.35..0.35, z 1.25..1.3)
        unit("u", "player1", 0, 0, 1.2)
        husk("h", 0, 1.9)
        piece("stub", -0.35, 1.25, 0.35, 1.3, "tall")
        Engagement.update()
        -- the unit's centre to every point of the husk's base: blocked
        assert.is_false(Movement.has_loe_to_base(State.units.u.position, State.husks.h.position, 0.4).clear)
        -- the husk's centre to some point of the unit's base: clear
        assert.is_true(Movement.has_loe_to_base(State.husks.h.position, State.units.u.position, 1.2).clear)
        assert.is_true(Endgame.can_claim_relic("u", "h").valid)
    end)

    it("origin inside a tall region: a unit whose centre stands in the wall's region traces out of it", function()
        unit("u", "player1", 0, 0.95)
        husk("h", 0, 2.4)
        piece("wall", -3, 0.9, 3, 1.1, "tall")
        Engagement.update()
        assert.is_true(Endgame.can_claim_relic("u", "h").valid)
    end)
end)

describe("claim across terrain: the bot reads the engine", function()
    it("H.claimants (every level) does not count a walled-off husk", function()
        board()
        piece("wall", -3, 0.9, 3, 1.1, "tall")
        Bot.set_level("player1", "normal")
        local out = H.scope(function()
            return H.claimants()
        end)
        assert.is_nil(out.u)
        assert.is_false(H.near_husk("u", "h"))
    end)

    it("Hard's husk scoring (PP.husk_stakes) does not count a claim across the wall", function()
        board()
        piece("wall", -3, 0.9, 3, 1.1, "tall")
        State.current_phase = "action"
        Bot.set_level("player1", "hard")
        State.active_player = "player1"
        local on = H.scope(function()
            return PP.husk_stakes("u", State.units.u.position)
        end)
        assert.is_false(on.claim)
        -- without the wall the same point is a claim
        Terrain.reset()
        PP.reset_game_state()
        H.reset()
        local open = H.scope(function()
            return PP.husk_stakes("u", State.units.u.position)
        end)
        assert.is_true(open.claim)
    end)
end)
