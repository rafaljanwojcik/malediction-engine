-- S93 debug (M6 harness, normal vs normal seed 1, stuck game 66): a Frenzied
-- unit was compelled to charge (Movement.can_charge_any true ->
-- Actions.end_activation refused "Frenzied: must charge an enemy") while the
-- bot's charge enumerator -- validate_charge + charge_landing_point + the
-- charge DOOR (Phases._charge_landing) -- produced nothing, so every answer the
-- bot knew was refused.
--
-- Root cause: can_charge_any judged the straight-in melee-reach stop with the
-- landing PREDICATE only, never with the door an executed charge runs. The
-- door also nudges the landing off any base it overlaps and then re-measures
-- melee reach on the nudged point. Board below (real CARD_DB units): the
-- charger stands 1.02" rim from the target, so the melee-reach stop is 0.02"
-- away -- under the zero-length short-circuit of has_clear_charge_path
-- (len_sq < 0.001), so an ally touching the charger is never swept -- and the
-- door nudges that stop 0.01" off the ally, to 1.005" rim: "out of melee
-- reach". The contact landing is blocked by the ally. So the engine compelled
-- a charge its own door refuses: nothing for the bot (or a human) to do.
-- Fix: ONE per-target predicate, Movement.charge_door_landing, used by
-- can_charge_any (Frenzied's "if able") AND the bot's enumerator.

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

local GOREHORN = "Paxos Gorehorn" -- SPD 8, Frenzied 1
local TARGET = "Dead-at-Arms"
local ALLY = "Arcane Sentinel"
-- The harness's live-measured bases (game 66's claim log: Gorehorn 1.18").
local RADII = { guid_c = 1.18, guid_t = 0.59, guid_a = 0.59, guid_a2 = 0.59, guid_t2 = 0.59 }

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name)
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
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

-- rim c..t = 2.79 - 1.18 - 0.59 = 1.02 (not engaged; the melee stop is 0.02" off)
local T_POS = { 2.79, 1, 0 }
-- the ally touching the charger at 60 degrees (centre gap 1.771 = 1.18 + 0.59 + 0.001)
local A_POS = { 1.771 * 0.5, 1, 1.771 * math.sqrt(3) / 2 }
-- S248: its mirror at -60 degrees. The landing rule is now the rulebook's (the
-- charger's BASE stays on a traced line, Movement.charge_base_on_traced_line):
-- with the 1.18" charger 1.02" from a 0.59" target, nearly every landing round
-- the target's near side keeps the base on a line, so with one ally the charger
-- simply steps round to the free side and the charge is legal (game 66's board
-- is no longer a refusal). The second ally boxes the charger in on that side
-- too, so every landing in reach is again blocked and this block still pins
-- "if able" == the door's verdict.
local A2_POS = { 1.771 * 0.5, 1, -1.771 * math.sqrt(3) / 2 }

---@param opts table|nil { no_ally = bool }
local function board(opts)
    opts = opts or {}
    Bridge._base_radius_cache = {}
    stub(Bridge, "get_base_radius", function(guid)
        return RADII[guid] or 0.75
    end)
    card_unit("c", "player1", { 0, 1, 0 }, GOREHORN)
    card_unit("t", "player2", { T_POS[1], T_POS[2], T_POS[3] }, TARGET)
    if not opts.no_ally then
        card_unit("a", "player1", { A_POS[1], A_POS[2], A_POS[3] }, ALLY)
        card_unit("a2", "player1", { A2_POS[1], A2_POS[2], A2_POS[3] }, ALLY)
    end
    Engagement.update()
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.initiative = owner
    State.active_player = owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function charges(uid)
    local out = {}
    for _, a in ipairs(Bot.legal_actions(uid, { moves = false })) do
        if a.kind == "charge" then
            table.insert(out, a)
        end
    end
    return out
end

before_each(function()
    _tts_mock.snapshot()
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
    Phases._action_mode = nil
    State.current_phase = "action"
    State.round = 2
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    Bot.stop()
    UI_Decision.hide()
    Bot.eval_reset()
    Bot._levels = {}
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._running = false
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S93 FZ -- Frenzied 'if able' is the charge door's verdict", function()
    it("FZ0. fixture: the charge declares, the predicate passes the stop, the door refuses it", function()
        board()
        assert.is_true(EffectRegistry.has_skill("c", "Frenzied") and true, "fixture: Frenzied")
        assert.is_false(Engagement.is_engaged("c"), "fixture: not engaged")
        assert.is_true(Movement.validate_charge("c", "t").valid, "fixture: the charge declares")
        local stop = { 0.02, 1, 0 }
        assert.is_true(Movement.validate_charge_destination("c", "t", stop).valid, "fixture: predicate passes the stop")
        local dest = Movement.charge_landing_point("c", "t")
        assert.is_table(dest, "fixture: a predicate-legal landing exists")
        local door = Phases._charge_landing("c", "t", dest)
        assert.is_false(door.valid, "fixture: the door refuses it")
        -- S248: the door's overlap nudge moves the 0.02" stop a hair sideways
        -- off the allies; that point keeps the 1.18" base on the traced line
        -- (the rulebook's test, Movement.charge_base_on_traced_line), so the
        -- reach re-measure answers again: "out of melee reach", game 66's own
        -- reason. (S129..S247 refused it first as a flank under the stricter
        -- centre-on-a-ray test.)
        assert.is_truthy(string.find(door.reason, "out of melee reach", 1, true), tostring(door.reason))
    end)

    it("FZ1. can_charge_any is false when the door refuses the straight-in landing", function()
        board()
        assert.is_false(Movement.can_charge_any("c"))
        assert.is_nil((Movement.charge_door_landing("c", "t")))
        -- S248: and no landing round the target is legal either (a sweep of
        -- the door over every point within melee reach of t, 5 degrees x 0.1"):
        -- the two allies box the charger in, so "not able" is the truth, not a
        -- gap in can_charge_any's search.
        local t = State.units.t.position
        local near = Movement.base_radius_of(State.units.c) + Movement.base_radius_of(State.units.t)
        for step = 0, 10 do
            for deg = 0, 355, 5 do
                local a, r = math.rad(deg), near + 0.001 + step * 0.0999
                local p = { t[1] + math.cos(a) * r, 1, t[3] + math.sin(a) * r }
                local res = Phases._charge_landing("c", "t", p)
                assert.is_false(res.valid, ("a legal landing at %.2f, %.2f"):format(p[1], p[3]))
            end
        end
    end)

    it("FZ2. not compelled at activation; End is accepted (no soft-lock for any seat)", function()
        board()
        activate("c")
        assert.is_false(State.current_activation.frenzied_must_charge)
        assert.is_false(Actions.frenzied_charge_required("c"))
        local r = Actions.end_activation()
        assert.is_true(r.valid, tostring(r.reason))
    end)

    it("FZ3. the bot and the engine agree: no compulsion, no charge offered", function()
        board()
        activate("c")
        assert.is_false(Bot.frenzied("c"))
        assert.are.equal(0, #charges("c"))
    end)

    it("FZ4. control: without the ally the unit IS compelled and the bot offers the door-accepted charge", function()
        board({ no_ally = true })
        assert.is_true(Movement.can_charge_any("c"))
        activate("c")
        assert.is_true(Actions.frenzied_charge_required("c"))
        assert.is_false(Actions.end_activation().valid)
        local list = charges("c")
        assert.are.equal(1, #list)
        assert.are.equal("t", list[1].target_id)
        assert.is_true(Phases._charge_landing("c", "t", list[1].destination).valid)
    end)

    it("FZ5. a second, chargeable enemy keeps the compulsion -- and the bot offers exactly that one", function()
        board()
        card_unit("t2", "player2", { -6, 1, 0 }, TARGET)
        Engagement.update()
        assert.is_true(Movement.can_charge_any("c"))
        activate("c")
        assert.is_true(Actions.frenzied_charge_required("c"))
        local list = charges("c")
        assert.are.equal(1, #list)
        assert.are.equal("t2", list[1].target_id)
    end)

    it("FZ6. an enemy at 0 health (defeat still pending) is not a Frenzied charge target", function()
        board({ no_ally = true })
        State.units.t.health = 0
        assert.is_false(Movement.can_charge_any("c"))
        activate("c")
        assert.is_false(Actions.frenzied_charge_required("c"))
        assert.are.equal(0, #charges("c"))
    end)

    it("FZ7. the door's own errors read as refused, never as able (end_activation must not throw)", function()
        board({ no_ally = true })
        stub(Phases, "_charge_landing", function()
            error("boom")
        end)
        assert.is_false(Movement.can_charge_any("c"))
        activate("c")
        assert.are.equal(0, #charges("c"))
        assert.is_true(Actions.end_activation().valid)
    end)
end)
