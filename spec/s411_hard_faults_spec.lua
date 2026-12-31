-- S411: the Hard faults from the built-counter test game (2026-12-30), the halves in lua/agent_view.lua. Every fixture
-- unit is a REAL CARD_DB row; the prompts are the engine's own (the real cast door, the real activation door).
--   3  a choose-terrain prompt (Nature's Wrath: "Choose a terrain piece. Deal 2 damage to all units on that terrain
--      piece.") names, per piece, the units on it, by the predicate the resolver picks its victims with
--      (Terrain.is_on_terrain)
--   5  the trigger-order rows carry no non-ASCII separator: the engine's em dash reached the agent as "?" ("resolve
--      next: Regeneration ? Bloodfrenzy Berserker [M1]") and broke 'trigger order regeneration first'
--   6  the Relentless Surge INFO says when the 3" move brings an open husk into claim range that the unit's own moves
--      do not reach (the connector declined the prompt only by a coarse straight-line band before)

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, SPD 6, hp 6
local MAULER = "Cabra Mauler"

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, extra_skills, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    State.units[id].card_guid = "card_" .. id
    State.units[id].attachment_guids = {}
    EffectRegistry.register_unit_skills(id)
    return id
end

local function fresh()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Spells.reset()
    SpellsSwift.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Templates.reset()
    Terrain.reset()
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._legacy_effects = {}
    State.terrain_pieces = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.remote_players = {}
    State.husks = {}
    State.activation_spell_effects = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].discard = {}
        State.players[pk].banish = {}
        State.players[pk].echo = 20
        State.players[pk].mastery = 0
        State.players[pk].deck = { "Healing Light", "Healing Light", "Healing Light" }
    end
    UI_Decision.hide()
    stub(_G, "printToAll", function() end)
    stub(_G, "broadcastToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
    stub(Bridge, "show_movement_range", function() end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
end

local function teardown()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    State._decision_queue = {}
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.current_activation = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile("lua/agent_view.lua")
    local AV = AgentView
    AV.C.me = me
    AV._rc = {}
    AV.cur = AV.cur or { id = 0 }
    return AV
end

local function activate(uid)
    local u = State.units[uid]
    State.activation_order = {
        last_player = (u.owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = u.owner
    State.initiative = u.owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function option_with(opts, value)
    for _, o in ipairs(opts or {}) do
        if type(o.send) == "table" and o.send.card_name == value then
            return o
        end
    end
    return nil
end

-- =====================================================================================================================
-- 3. Nature's Wrath's terrain prompt names the units on each piece
-- =====================================================================================================================
describe("S411 fault 3: a choose-terrain prompt names the units on each piece", function()
    before_each(fresh)
    after_each(teardown)

    local function board()
        Terrain.register_terrain({
            guid = "t_path",
            card_name = "Astarian Pathways",
            position = { 0, 1, 0 },
            radius = 3,
        })
        Terrain.register_terrain({
            guid = "t_garden",
            card_name = "Noxious Fleshgardens",
            position = { 20, 1, 20 },
            radius = 3,
        })
        card_unit("caster", "player1", { -20, 1, -20 }, MASHR)
        card_unit("foe_on", "player2", { 0, 1, 0 }, MASHR)
        card_unit("ally_on", "player1", { 0, 1, 2.5 }, MASHR)
        card_unit("foe_off", "player2", { 10, 1, -10 }, MASHR)
        activate("caster")
        State.players.player1.hand = { "Nature's Wrath" }
        Phases._action_spell("player1", "Nature's Wrath", nil)
        local d = State.pending_decision
        assert(d and d.type == "action_select_spell_slot_card_name", "fixture: the engine's terrain picker is open")
        return d
    end

    it("3. each piece's option lists its units, mine and the enemy's, by the view's codes and hp", function()
        local d = board()
        -- the engine's facts this stands on: the resolver's own predicate puts these two on the Pathways, none on the
        -- Fleshgardens
        local path, garden = State.terrain_pieces[1], State.terrain_pieces[2]
        assert.is_true(Terrain.is_on_terrain("foe_on", path))
        assert.is_true(Terrain.is_on_terrain("ally_on", path))
        assert.is_false(Terrain.is_on_terrain("foe_off", path))
        for uid in pairs(State.units) do
            assert.is_false(Terrain.is_on_terrain(uid, garden), "fixture: nobody on the Fleshgardens")
        end
        local AV = view("player1")
        local opts = AV.full_options({ pk = "player1", kind = "decision", decision = d })
        local o1, o2 = option_with(opts, "t_path"), option_with(opts, "t_garden")
        assert.is_table(o1, AV.json(opts))
        assert.is_table(o2, AV.json(opts))
        local foe, ally = AV.code("foe_on"), AV.code("ally_on")
        assert.truthy(tostring(o1.text):find("enemy " .. foe .. " Mashr hp 6", 1, true), tostring(o1.text))
        assert.truthy(tostring(o1.text):find("yours " .. ally .. " Mashr hp 6", 1, true), tostring(o1.text))
        assert.is_nil(tostring(o1.text):find(AV.code("foe_off"), 1, true), tostring(o1.text))
        assert.truthy(tostring(o2.text):find("no unit", 1, true), tostring(o2.text))
    end)

    it("3. the units named are the units the cast then damages", function()
        local d = board()
        local AV = view("player1")
        local o1 = option_with(AV.full_options({ pk = "player1", kind = "decision", decision = d }), "t_path")
        State.resolve_decision({ card_name = "t_path" })
        for uid, u in pairs(State.units) do
            local named = tostring(o1.text):find(AV.code(uid) .. " ", 1, true) ~= nil
            assert.are.equal(named, (u.health or 0) < 6, uid .. " named " .. tostring(named) .. ": " .. o1.text)
        end
    end)
end)

-- =====================================================================================================================
-- 5. the trigger-order rows are ASCII
-- =====================================================================================================================
describe("S411 fault 5: a trigger-order row names the ability and its unit with an ASCII dash", function()
    before_each(fresh)
    after_each(teardown)

    local function order_prompt()
        card_unit(
            "v",
            "player2",
            { 0, 1, 0 },
            MAULER,
            { { name = "Regeneration", level = 2 }, { name = "Decaying", level = 1 } },
            5
        )
        stub(Phases, "_prompt_action", function() end)
        local raised = {}
        State._on_pending_decision = function(dd)
            raised[#raised + 1] = dd
        end
        State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
        State.active_player = "player2"
        Phases._action_activate("player2", "v")
        local d = raised[1]
        assert(d and d.type == "concurrent_trigger_order", "fixture: the engine's order prompt")
        return d
    end

    it("5. the engine's em dash becomes ' - ' and the row is ASCII", function()
        local d = order_prompt()
        -- the engine's label holds the em dash (events.lua _trigger_label)
        local raw = {}
        for _, o in ipairs(d.context.options) do
            raw[#raw + 1] = o.label
        end
        assert.truthy(table.concat(raw, "|"):find("\226\128\148", 1, true), "fixture: " .. table.concat(raw, "|"))
        local AV = view("player2")
        local opts = AV.full_options({ pk = "player2", kind = "decision", decision = d })
        local labels = {}
        for _, o in ipairs(opts) do
            labels[#labels + 1] = o.label
            assert.is_nil(o.label:find("[\128-\255]"), "a non-ASCII byte in " .. o.label)
        end
        table.sort(labels)
        local m = AV.code("v")
        assert.are.same({
            "resolve next: Decaying - Cabra Mauler [" .. m .. "]",
            "resolve next: Regeneration - Cabra Mauler [" .. m .. "]",
        }, labels)
    end)

    it("5. a label whose dash was lost on the way (the game's '?') is read the same", function()
        local d = order_prompt()
        for _, o in ipairs(d.context.options) do
            o.label = o.label:gsub("\226\128\148", "?")
        end
        local AV = view("player2")
        local labels = {}
        for _, o in ipairs(AV.full_options({ pk = "player2", kind = "decision", decision = d })) do
            labels[#labels + 1] = o.label
        end
        table.sort(labels)
        assert.are.equal("resolve next: Regeneration - Cabra Mauler [" .. AV.code("v") .. "]", labels[2])
    end)

    it("5. two heals whose dash was lost are still an order that changes nothing (AB.order_immaterial)", function()
        local AV = view("player2")
        local ctx = {
            options = {
                { label = "Regeneration ? Bloodfrenzy Berserker", value = "a" },
                { label = "Martyr's Vexillum", value = "b" },
            },
        }
        assert.is_true(AV.order_immaterial(ctx))
        ctx.options[2].label = "Decaying ? Bloodfrenzy Berserker"
        assert.is_nil(AV.order_immaterial(ctx))
    end)
end)

-- =====================================================================================================================
-- 6. the Surge INFO names a husk only the 3" move brings into claim range
-- =====================================================================================================================
describe("S411 fault 6: the Relentless Surge INFO says when its move opens a husk", function()
    before_each(fresh)
    after_each(teardown)

    local NOTHING = 'cannot attack now comes into its reach with the 3" move, nor by a charge or a move and an attack '
        .. "after it"

    ---Mashr at the origin (SPD 6, 2 moves: 12"), an enemy far off; one open husk `short` inches past claim range
    ---after its two moves (rim to rim, straight north: nothing in the way).
    local function surge_info(short)
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 30, 1, -30 }, MASHR)
        activate("m")
        local AV = view("player1")
        local moves, spd = AV.moves_left("m")
        assert.are.equal(2, moves, "fixture: two moves left at the Surge prompt")
        local hr = Endgame.husk_radius({})
        local rim = moves * spd + 1 + short
        local z = Movement.to_tts(rim + Movement.base_radius_of(State.units.m) + hr)
        State.husks = { husk_1 = { position = { 0, 1, z }, active = true } }
        State.players.player1.hand = { "Healing Light" }
        local d = { type = "relentless_surge", player_key = "player1", context = { unit_id = "m" } }
        local s = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, d.context, {})
        return type(s) == "table" and table.concat(s, " | ") or tostring(s or ""), AV
    end

    it(
        "6. a husk 1.5 inches past its moves: the INFO names it (claim or deny), so the prompt is not 'nothing'",
        function()
            local info = surge_info(1.5)
            assert.truthy(info:find(NOTHING, 1, true), info)
            assert.truthy(info:find("husk_1", 1, true), info)
            assert.truthy(info:find("brings husk_1 into claim range", 1, true), info)
            assert.is_nil(info:find("after it$"), "the 'nothing' sentence must not end the line: " .. info)
        end
    )

    it("6 control. a husk its own moves reach: the plain 'nothing' sentence", function()
        local info = surge_info(-0.6)
        assert.is_nil(info:find("husk_1", 1, true), info)
        assert.truthy(info:find(NOTHING .. "$"), info)
    end)

    it("6 control. a husk beyond the move too: the plain 'nothing' sentence", function()
        local info = surge_info(4)
        assert.is_nil(info:find("husk_1", 1, true), info)
        assert.truthy(info:find(NOTHING .. "$"), info)
    end)
end)
