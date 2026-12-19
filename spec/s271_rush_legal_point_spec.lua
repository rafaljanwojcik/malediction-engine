-- S271: Rush of Salvation's slot 1 lists only an ally with at least one legal
-- landing point -- the SAME test slot 2 applies (Spells._rush_point_ok) -- and
-- the card is not offered when no ally has one.
--
-- Card text: "As an opponent declares an attack against an ally, another ally
-- may perform a move with twice its SPD as long as it finishes that action
-- nearby the defender. If it does, it absorbs the damage..."
--
-- Seen in two real games: an ally whose path was blocked by its own side's
-- units was listed, the cast started, and the point slot offered only Cancel.
-- Also Answer the Call's slot 2 (an engaged ally with no room for the new unit
-- beside it), the same "choose a unit, then a point for it" gap.
-- Every unit is its REAL CARD_DB row.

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
require("flow")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr"
local RUSH = "Rush of Salvation"

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    for _, m in ipairs({ Templates, Terrain, Spells, SpellsSwift, APSkills, Legacies, ResolutionStack }) do
        if m and m.reset then
            m.reset()
        end
    end
    Phases._action_mode = nil
    Phases.reset_reprompt_bounds()
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    _G.printToAll = function() end
end)

after_each(function()
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State.bot_players = {}
    _tts_mock.restore()
end)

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
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Eight units of `owner` round `uid`, base to base: no gap a base can pass.
local function box_in(uid, owner, prefix)
    local x, _, z = Movement.xyz(State.units[uid].position)
    local d = Movement.to_tts(2 * Movement.base_radius_of(State.units[uid]) + 0.02)
    for k = 0, 7 do
        local a = k * math.pi / 4
        card_unit(prefix .. k, owner, { x + d * math.cos(a), 1, z + d * math.sin(a) }, MASHR)
    end
end

local function ctx()
    return { attacker_id = "att", target_id = "def", attack_type = "melee" }
end

local function slot(n)
    return Spells.DEFINITIONS[RUSH].target_slots[n]
end

---Red's Mashr "att" attacks Blue's Mashr "def"; Blue's `x` stands 4" away.
local function board()
    card_unit("att", "player1", { -1.6, 1, 0 }, MASHR)
    card_unit("def", "player2", { 0, 1, 0 }, MASHR)
    card_unit("x", "player2", { 0, 1, 4 }, MASHR)
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    local r = Actions.begin_activation("att")
    assert(r and r.valid, "fixture: Red's activation")
end

describe("S271 -- Rush of Salvation lists only an ally with a legal landing point", function()
    it("R1. an ally boxed in by its own side's units is not listed; an open one is", function()
        board()
        assert.is_true(slot(1).candidate_filter("x", {}, {}, "player2", ctx()), "fixture: x is listed while open")
        box_in("x", "player2", "own")
        Engagement.update()
        assert.is_false(slot(1).candidate_filter("x", {}, {}, "player2", ctx()), "no legal point: not listed")
    end)

    it("R2. every ally slot 1 lists has a point slot 2 accepts (the same test)", function()
        board()
        box_in("x", "player2", "own")
        Engagement.update()
        local listed = 0
        for uid, u in pairs(State.units) do
            if u.owner == "player2" and slot(1).candidate_filter(uid, {}, {}, "player2", ctx()) then
                listed = listed + 1
                local p = Spells._rush_landing_point(uid, ctx())
                assert.is_table(p, uid .. ": listed, so a point exists")
                assert.is_true(slot(2).position_filter(p, { uid }, {}, "player2", ctx()) == true, uid)
            end
        end
        assert.is_true(listed > 0, "fixture: some boxing ally can still run")
    end)

    it("R3. no ally with a point: the card is not offered in the attack_declared window", function()
        board()
        -- boxed by the ENEMY's units, which slot 1 never lists
        box_in("x", "player1", "foe")
        Engagement.update()
        State.players.player2.hand = { RUSH }
        State.players.player2.echo = 10
        assert.is_false(SpellsSwift.is_reaction_live(RUSH, "attack_declared", ctx(), "player2"), "not live")
        local offered = false
        SpellsSwift.check_timing_window("attack_declared", ctx(), function() end)
        local pd = State.pending_decision
        for _, n in ipairs(pd and pd.context and pd.context.available_swifts or {}) do
            offered = offered or n == RUSH
        end
        assert.is_false(offered, "Rush of Salvation is not offered")
    end)

    it("R4. control: unboxed, the card is offered", function()
        board()
        State.players.player2.hand = { RUSH }
        State.players.player2.echo = 10
        assert.is_true(SpellsSwift.is_reaction_live(RUSH, "attack_declared", ctx(), "player2"))
    end)

    it("A1. Answer the Call: an engaged ally with no room beside it for the new unit is not listed", function()
        card_unit("al", "player1", { 0, 1, 0 }, MASHR)
        card_unit("en", "player2", { 1.6, 1, 0 }, MASHR)
        Engagement.update()
        local s2 = Spells.DEFINITIONS["Answer the Call"].target_slots[2]
        assert.is_true(s2.candidate_filter("al"), "fixture: engaged, with room")
        box_in("al", "player2", "foe")
        Engagement.update()
        assert.is_nil(Spells._nearby_deploy_point("al"), "fixture: no room left")
        assert.is_false(s2.candidate_filter("al"), "no room: not listed")
    end)
end)
