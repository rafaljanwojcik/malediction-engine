-- S270 item 11: Rush of Salvation listed an ally that no legal point exists for (its run boxed in by its own side's
-- units), let the cast start, then offered only `cancel` (base_pol_s8 #74-#75, strat_pol_s10 #71-#72, strat_pol_s8
-- #92-#93). The engine's own slot-1 candidate_filter (lua/effects/spells.lua, Rush of Salvation) tests only the reach
-- (2x SPD plus the nearby slack) and the stationary sentinel, never slot 2's move-legality clause; the brief rules
-- the engine is not patched from the view, so these specs pin (a) the engine fact and (b) what the view says.
-- S271 fixed the engine (Spells._rush_landing_point): E and V1 now pin that the boxed-in ally is not listed.
--
-- Every fixture unit is a REAL CARD_DB row; the decision is the engine's own, raised by a real ranged attack.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S270_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- elite, DEF 12, HP 12
local SHIELDMAGE = "Akhenzan Shieldmage" -- the shooter

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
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
    State.relic_deck = {}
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
    Combat._die_override = nil
    Combat._die_override_persist = false
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    _tts_mock.restore()
end

local function view(me)
    dofile(VIEW_FILE)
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

local function has(list, x)
    for _, y in ipairs(list or {}) do
        if y == x then
            return true
        end
    end
    return false
end

---Blue's defender D shot by Red's Shieldmage A; Blue's free ally F beside it; Blue's ally B boxed in by four of
---Blue's own Raiders (its run is blocked by its own side, the records' "path blocked by M7"). Answers the swift window
---with Rush of Salvation and stops at its target prompt (the pending decision). Returns that decision.
local function rush_target_prompt()
    card_unit("A", "player1", { 0, 1, 0 }, SHIELDMAGE)
    card_unit("D", "player2", { 9.4, 1, 0 }, RAIDER)
    card_unit("F", "player2", { 11, 1, 2.5 }, RAIDER)
    card_unit("B", "player2", { 9.4, 1, -5 }, RAIDER)
    -- four of Blue's own Raiders touching B on four sides: each gap between two of them is narrower than B's base
    -- (six candidates in all: the view probes the first six rows)
    local rb = Movement.base_radius_of(State.units.B)
    local ring = Movement.to_tts(2 * rb + 0.02)
    for k = 0, 3 do
        local a = 2 * math.pi * k / 4 + math.pi / 4
        card_unit("W" .. k, "player2", { 9.4 + math.cos(a) * ring, 1, -5 + math.sin(a) * ring }, RAIDER)
    end
    assert.is_true(Combat.validate_ranged_attack("A", "D").valid, "PRECONDITION: the shot is legal")
    activate("A")
    State.players.player2.hand = { "Rush of Salvation" }
    State.players.player2.echo = 20
    Combat._die_override = 15
    Combat._die_override_persist = true
    Actions.perform_attack("A", "D", "ranged", function() end)
    local w = State.pending_decision
    assert.are.equal("swift_reaction", w and w.type, "PRECONDITION: the reaction window")
    -- the seat's view of the window, as the console builds it before it answers (bridge.lua answer(): AB.options)
    local AV = view("player2")
    AV.options({ pk = "player2", kind = "decision", decision = w })
    State.resolve_decision({ card_name = "Rush of Salvation" })
    local d = State.pending_decision
    assert.are.equal("action_select_spell_target", d and d.type, "PRECONDITION: the Rush target prompt")
    return d, AV, w.context.trigger_context
end

local function row_of(AV, opts, uid)
    for _, o in ipairs(opts) do
        if o.target == AV.code(uid) then
            return o
        end
    end
    return nil
end

describe("S270 item 11: Rush of Salvation and an ally boxed in by its own side", function()
    before_each(fresh)
    after_each(teardown)

    it(
        "E. S271: the engine's own slot-1 list no longer offers the boxed-in ally (slot 2's test, searched in slot 1)",
        function()
            local d, AV, tc = rush_target_prompt()
            local offered = {}
            for _, t in ipairs(d.context.valid_targets) do
                offered[#offered + 1] = type(t) == "table" and t.unit_id or t
            end
            assert.is_false(has(offered, "B"), "S271: the engine no longer offers B")
            assert.is_true(has(offered, "F"), "the engine offers F")
            -- B has no legal landing by slot 2's own check (the card's position_filter: a legal move); F has one
            assert.is_nil((AV.rush_reach("B", tc, "player2", 12)), "B is boxed in by its own side")
            local pt = AV.rush_reach("F", tc, "player2", 12)
            assert.is_table(pt, "F can end nearby D")
            local pf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[2].position_filter
            -- the point straight between them, touching D's base: nearby D, within 2x SPD, the run blocked
            local gap = Movement.to_tts(2 * Movement.base_radius_of(State.units.B) + 0.3)
            local okb, why = pf({ 9.4, 1.1, -gap }, { "B" }, nil, "player2", tc)
            assert.is_false(okb)
            assert.truthy(tostring(why):find("not a legal move", 1, true), tostring(why))
        end
    )

    it(
        "V1. the view's target rows say who can end nearby the defender and who cannot (the card's own check)",
        function()
            local d, AV = rush_target_prompt()
            local opts = AV.options({ pk = "player2", kind = "decision", decision = d })
            local b, f = row_of(AV, opts, "B"), row_of(AV, opts, "F")
            -- S271: the engine no longer lists B (slot 1 searches slot 2's test), so there is no row for it.
            assert.is_nil(b, AV.json(opts))
            assert.is_table(f, AV.json(opts))
            assert.truthy(tostring(f.text):find("can end nearby " .. AV.code("D"), 1, true), AV.json(f))
        end
    )

    it("V2. the trigger is this seat's, this round's: a reaction noted in an earlier round is not read", function()
        local d, AV = rush_target_prompt()
        -- (S270 fix round: B is no longer listed since S271; F's row is the one that reads the trigger)
        local f0 = row_of(AV, AV.options({ pk = "player2", kind = "decision", decision = d }), "F")
        assert.truthy(tostring(f0 and f0.text):find("nearby", 1, true), "PRECONDITION: " .. AV.json(f0))
        assert.is_table(AV.reaction_tc(d, "player2"), "PRECONDITION: the noted trigger is read")
        State.round = State.round + 1
        local f = row_of(AV, AV.options({ pk = "player2", kind = "decision", decision = d }), "F")
        assert.falsy(tostring(f and f.text):find("nearby", 1, true), AV.json(f))
        assert.is_nil(AV.reaction_tc(d, "player2"))
        assert.is_nil(AV.reaction_tc(d, "player1"), "the other seat noted no reaction")
    end)

    it("V3. a trigger noted for another window, or whose defender is gone, is not read", function()
        local d, AV = rush_target_prompt()
        local rec = AV._react_tc.player2
        assert.is_table(rec, "PRECONDITION: the noted reaction")
        local w0 = rec.window
        rec.window = "attack_declared_elsewhere"
        assert.is_nil(AV.reaction_tc(d, "player2"))
        rec.window = w0
        assert.is_table(AV.reaction_tc(d, "player2"), "PRECONDITION: read again")
        State.units.D = nil
        assert.is_nil(AV.reaction_tc(d, "player2"))
    end)
end)
