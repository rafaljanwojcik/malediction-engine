-- S392: the view gaps of the six agent-vs-agent check games (planeval14 reports). Every fixture unit is a REAL
-- CARD_DB row. Rules text relied on is quoted at each block.
--
--   1. 008 p1: Recoil's 1 on Athan was reduced to 0 by a nearby Gargoyle's Guardian's Aegis ("Resistance 1 skill is
--      active for this unit and all nearby allies"); the unit line showed no Resistance on Athan.
--   2. 008 p1: that self-damage (and its reduction to 0) left no log line.
--   3. 016 p1: Helm of Wrath's Berserk 2 ("While this unit's health is lower than or equal to half its HP, it gets +2
--      POW") switched on at 5/10 and the unit line did not change.
--   4. 000 p1: at the Relentless Surge prompt (the activation already started) the line said Hazardous 3 hits "when
--      its next activation starts". Owner's ruling: Hazardous hits a unit that starts its activation in it or enters
--      it, once; the engine queues the activation-start hit at the fire, after the owned triggers (Relentless Surge).
--   5. Reload: "This unit can perform only one ranged attack per activation." FAQ (July / December 2026, RELOAD): "Can
--      a unit with this ability perform a ranged attack during another unit's activation? ... A: Yes."
--   6. 005 p1: a Tempest Scepter shot with no unit on its line said nothing.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S392_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local ATHAN = "Athan, Prime Decimator" -- Recoil, hp 12
local GARGOYLE = "Spellbound Gargoyle"
local RAIDER = "Boneclaw Raider" -- hp 12, pow 4/2
local SHIELDMAGE = "Akhenzan Shieldmage" -- Resistance 1 printed
local XBOW = "Citadel Crossbowman" -- Reload, rng 8
local COMMANDER = "Warfront Commander" -- Battle Cry
local WEAVER = "Momentum Weaver" -- rng 10, no Reload

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end
local function keep(tbl, key)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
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
    Legacies._last_wail_active = false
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
    stub(Bridge, "hide_movement_range", function() end)
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "discard_hand_card_by_name", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
    keep(Combat, "apply_damage")
    keep(Combat, "recover_health")
    keep(Combat, "process_defeat")
    keep(GameLog, "damage")
    for _, name in ipairs({ "force_push", "force_pull", "teleport_unit", "fire_swap_moves" }) do
        keep(Movement, name)
    end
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
    State.activation_spell_effects = {}
    Legacies._last_wail_active = false
    Combat._die_override = nil
    Combat._die_override_persist = false
    Actions._start_drain = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    rawset(_G, "AgentView", nil)
    rawset(_G, "AgentSnapshot", nil)
    rawset(_G, "C", nil)
    rawset(_G, "GAME_REF", nil)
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

local function console()
    rawset(_G, "GAME_REF", Game)
    local log = {}
    rawset(_G, "C", {
        me = "player1",
        log = log,
        offered = function(_, list)
            return list
        end,
    })
    local AB = dofile("scripts/agent_bridge/bridge.lua")
    AB.install_damage_log()
    return AB, log
end

local function count(list, s)
    local n = 0
    for _, l in ipairs(list) do
        if tostring(l):find(s, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function set_order(owner)
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    State.initiative = owner
end

---The bare door (no continuation): the activation commits at once.
local function activate(uid)
    set_order(State.units[uid].owner)
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid ~= false, "activation refused: " .. tostring(r and r.reason))
end

local function traits(AV, uid)
    return table.concat(AV.traits(uid) or {}, "; ")
end

---Athan beside a Gargoyle carrying Guardian's Aegis: within 1" rim to rim (nearby).
local function aegis_board()
    card_unit("a", "player1", { 0, 1, 0 }, ATHAN)
    card_unit("g", "player1", { 2.4, 1, 0 }, GARGOYLE)
    assert.is_true((EffectRegistry.equip_attachment("g", "Guardian's Aegis")))
    assert.is_true(Movement.is_within("g", "a", 1), "fixture: Athan is nearby the Gargoyle")
    assert.are.equal(0, Templates.reduced_for("a", 1), "fixture: the engine reduces 1 on Athan to 0")
end

-- =====================================================================
-- 1. The unit line carries the Resistance a unit has now, with where it comes from.
-- =====================================================================
describe("S392 item 1: aura-granted Resistance on the unit line", function()
    before_each(fresh)
    after_each(teardown)

    it("R1. Athan near a Guardian's Aegis bearer: 'Resistance 1 (Guardian's Aegis aura of <code>)'", function()
        aegis_board()
        local AV = view("player1")
        local t = traits(AV, "a")
        assert.truthy(t:find("Resistance 1 (Guardian's Aegis aura of " .. AV.code("g"), 1, true), t)
    end)

    it("R1b. out of the aura's 1\": nothing said", function()
        aegis_board()
        State.units.a.position = { -6, 1, 0 }
        local AV = view("player1")
        assert.is_nil(traits(AV, "a"):find("Resistance", 1, true), traits(AV, "a"))
    end)

    it("R2. a unit's own Resistance 1 is the higher instance: no aura named (the engine adds nothing)", function()
        card_unit("g", "player1", { 0, 1, 0 }, GARGOYLE)
        card_unit("s", "player1", { 2.4, 1, 0 }, SHIELDMAGE)
        assert.is_true((EffectRegistry.equip_attachment("g", "Guardian's Aegis")))
        local AV = view("player1")
        assert.is_nil(traits(AV, "s"):find("aura", 1, true), traits(AV, "s"))
    end)

    it("R3. Helm of Wrath's Resistance 2: its condition while off, its source while on", function()
        card_unit("r", "player1", { 0, 1, 0 }, RAIDER)
        assert.is_true((EffectRegistry.equip_attachment("r", "Helm of Wrath")))
        local AV = view("player1")
        local off = traits(AV, "r")
        assert.truthy(
            off:find("Resistance 2 off: on once its hp is 6 or less (now 12/12) (Helm of Wrath)", 1, true),
            off
        )
        State.units.r.health = 6
        local on = traits(AV, "r")
        assert.truthy(on:find("Resistance 2 (Helm of Wrath, at half its HP or lower)", 1, true), on)
    end)
end)

-- =====================================================================
-- 2. Non-attack damage that a unit's reductions changed gets a line, the reduction to 0 included.
-- =====================================================================
describe("S392 item 2: self-damage and its reduction get a log line", function()
    before_each(fresh)
    after_each(teardown)

    it("D1. Recoil's 1 on Athan, reduced to 0 by the Aegis aura: one 'suffered 0 from Recoil' line", function()
        local _, log = console()
        aegis_board()
        Combat.apply_damage("a", 1, { skill_name = "Recoil" }, function() end)
        local all = table.concat(log, " | ")
        assert.are.equal(12, State.units.a.health, "PRECONDITION: nothing landed")
        assert.are.equal(
            1,
            count(
                log,
                "[damage] \1a\1 (Athan, Prime Decimator) suffered 0 from Recoil (1 before its reductions; it has "
                    .. "Resistance 1 (Guardian's Aegis aura of \1g\1 (Spellbound Gargoyle)))"
            ),
            all
        )
        -- the parsers' 'lost N health to' line stays for damage that landed only
        assert.are.equal(0, count(log, "health to"), all)
    end)

    it("D2. Hazardous 3 on a Resistance 1 unit: the 'lost 2' line as before, then the reduction said", function()
        local _, log = console()
        card_unit("s", "player1", { 0, 1, 0 }, SHIELDMAGE)
        Combat.apply_damage("s", 3, { source = "terrain" })
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "lost 2 health to Hazardous terrain"), all)
        assert.are.equal(
            1,
            count(log, "suffered 2 from Hazardous terrain (3 before its reductions; it has Resistance 1)"),
            all
        )
    end)

    it("D3. no reduction of the unit's own: no 'suffered' line (the S350 shapes)", function()
        local _, log = console()
        card_unit("v", "player1", { 0, 1, 0 }, RAIDER)
        Combat.apply_damage("v", 1, { skill_name = "Recoil" })
        local all = table.concat(log, " | ")
        assert.are.equal(1, count(log, "lost 1 health to Recoil"), all)
        assert.are.equal(0, count(log, "suffered"), all)
    end)

    it("D4. an attack on Athan names the aura beside the roll", function()
        local _, log = console()
        aegis_board()
        Combat.apply_damage("a", 2, { source = "attack", source_unit_id = "e" })
        assert.are.equal(
            1,
            count(
                log,
                "suffered 1 from the attack (rolled 2; it has Resistance 1 (Guardian's Aegis aura of \1g\1 "
                    .. "(Spellbound Gargoyle)))"
            ),
            table.concat(log, " | ")
        )
    end)
end)

-- =====================================================================
-- 3. A health-gated POW bonus (Berserk) on the unit line.
-- =====================================================================
describe("S392 item 3: Berserk on the unit line", function()
    before_each(fresh)
    after_each(teardown)

    it("B1. Helm of Wrath's Berserk 2 above half: its condition; at half: ON, +2 POW, the POW with it", function()
        card_unit("r", "player1", { 0, 1, 0 }, RAIDER)
        assert.is_true((EffectRegistry.equip_attachment("r", "Helm of Wrath")))
        local AV = view("player1")
        local off = traits(AV, "r")
        assert.truthy(
            off:find("Berserk 2 off: +2 POW once its hp is 6 or less (now 12/12) (Helm of Wrath)", 1, true),
            off
        )
        State.units.r.health = 6
        assert.are.equal(2, select(2, StatMods.effective_named("r", "pow_mod", {})).Berserk.pos, "fixture: engine")
        local on = traits(AV, "r")
        assert.truthy(
            on:find("Berserk 2 ON (hp 6/12, half its HP or lower): +2 POW on its attacks (h6/g4/c8 with it)", 1, true),
            on
        )
        assert.truthy(on:find("(Helm of Wrath)", 1, true), on)
    end)

    it("B2. a printed Berserk names no item", function()
        card_unit("b", "player1", { 0, 1, 0 }, "Bloodfrenzy Berserker")
        local AV = view("player1")
        local off = traits(AV, "b")
        assert.truthy(off:find("Berserk 2 off: +2 POW once its hp is 8 or less (now 16/16)", 1, true), off)
        assert.is_nil(off:find("Berserk 2 off: +2 POW once its hp is 8 or less (now 16/16) (", 1, true), off)
    end)
end)

-- =====================================================================
-- 4. Hazardous at the activation's start: what the line says in each timing case.
-- =====================================================================
describe("S392 item 4: Hazardous wording at the activation's start", function()
    before_each(function()
        fresh()
        stub(Phases, "_prompt_action", function() end)
        stub(Phases, "_action_after_activation", function() end)
        stub(UI_Engine, "update", function() end)
    end)
    after_each(teardown)

    local function hazard_board(hp)
        Terrain.register_terrain({
            guid = "haz",
            card_name = "Fleshgardens",
            position = { 0, 0, 0 },
            radius = 1.0,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
        card_unit("t", "player1", { 0, 1, 0 }, RAIDER, hp)
        card_unit("e", "player2", { 0, 1, 12 }, RAIDER)
        Legacies.register("player1", "Relentless Surge")
        State.players.player1.hand = { "Healing Light" }
        assert.are.equal(3, Bot.hazard_at(State.units.t.position, Movement.base_radius_of(State.units.t)))
        set_order("player1")
        Phases._action_activate("player1", "t")
        assert.are.equal("relentless_surge", State.pending_decision and State.pending_decision.type)
    end

    it("H1. at the Surge prompt: the tick is queued, lands after it, moving off does not avoid it", function()
        hazard_board(3)
        local AV = view("player1")
        local h = AV.standing_hazard("t")
        assert.truthy(h, "a line")
        assert.is_nil(h:find("next activation starts", 1, true), h)
        assert.truthy(h:find("3 damage", 1, true), h)
        assert.truthy(h:find("moving off does not avoid it", 1, true), h)
        assert.truthy(h:find("LETHAL", 1, true), h)
        local info = AV.CHOICE_INFO.relentless_surge(nil, State.pending_decision, State.pending_decision.context)
        assert.truthy(info and info:find("moving off does not avoid it", 1, true), tostring(info))
    end)

    it("H2. the unit moved off during the Surge: still queued (the engine lands it: hp 5 -> 2)", function()
        hazard_board(5)
        State.units.t.position = { 6, 1, 0 }
        local AV = view("player1")
        local h = AV.standing_hazard("t")
        assert.truthy(h and h:find("moving off does not avoid it", 1, true), tostring(h))
        State.resolve_decision({})
        assert.are.equal(2, State.units.t.health, "the engine: the activation-start tick lands off the piece too")
        assert.is_nil(Actions._start_drain, "the drain ended")
    end)

    it("H3. after the drain, still on the piece: already hit this activation; next at its next activation", function()
        hazard_board(8)
        State.resolve_decision({})
        assert.are.equal(5, State.units.t.health, "PRECONDITION: the tick landed")
        local AV = view("player1")
        local h = AV.standing_hazard("t")
        assert.truthy(h and h:find("already hit by it this activation", 1, true), tostring(h))
        assert.truthy(h:find("when its next activation starts", 1, true), h)
    end)

    it("H4. a unit not acting keeps the old line", function()
        hazard_board(8)
        card_unit("u", "player1", { 0.5, 1, 0.5 }, RAIDER)
        local AV = view("player1")
        local h = AV.standing_hazard("u")
        assert.truthy(h and h:find("in Hazardous 3: 3 damage when its next activation starts", 1, true), tostring(h))
    end)
end)

-- =====================================================================
-- 5. Reload: one ranged attack per activation for the Reload unit itself, its granted shots included.
-- =====================================================================
describe("S392 item 5: the Reload count is the Reload unit's own", function()
    before_each(function()
        fresh()
        Combat._die_override = 2 -- a miss: no Knockback / Pull prompts
        Combat._die_override_persist = true
        State._decision_auto_resolver = function()
            return nil
        end
    end)
    after_each(teardown)

    local function grant(uid)
        local act = State.current_activation
        act.granted_actions = act.granted_actions or {}
        table.insert(act.granted_actions, { unit_id = uid, action = "attack", source = "Battle Cry" })
    end

    local function granted(uid, tid)
        local res
        Actions.execute_granted_attack(uid, tid, "ranged", function(r)
            res = r
        end)
        return res
    end

    local function basic(uid, tid)
        local res
        Actions.perform_attack(uid, tid, "ranged", function(r)
            res = r
        end)
        return res
    end

    it("RL1. the active unit shoots, then a Reload ally's granted shot in that activation: allowed", function()
        card_unit("w", "player1", { 0, 1, 0 }, WEAVER)
        card_unit("x", "player1", { 2, 1, 0 }, XBOW)
        card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
        activate("w")
        local r0 = basic("w", "e")
        assert.is_true(r0 and r0.valid ~= false, "w: " .. tostring(r0 and r0.reason))
        grant("x")
        local r1 = granted("x", "e")
        assert.is_true(r1 and r1.valid ~= false, "x: " .. tostring(r1 and r1.reason))
    end)

    it(
        "RL2. a Reload ally shoots in the active unit's activation; the non-Reload active unit is not limited",
        function()
            card_unit("w", "player1", { 0, 1, 0 }, WEAVER)
            card_unit("x", "player1", { 2, 1, 0 }, XBOW)
            card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
            activate("w")
            grant("x")
            local r1 = granted("x", "e")
            assert.is_true(r1 and r1.valid ~= false, "x: " .. tostring(r1 and r1.reason))
            for i = 1, 2 do
                local r = basic("w", "e")
                assert.is_true(r and r.valid ~= false, "w shot " .. i .. ": " .. tostring(r and r.reason))
            end
        end
    )

    it("RL3. a Reload ally does not shoot twice in one activation (two grants)", function()
        card_unit("c", "player1", { 0, 1, 0 }, COMMANDER)
        card_unit("x", "player1", { 2, 1, 0 }, XBOW)
        card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
        activate("c")
        grant("x")
        grant("x")
        local r1 = granted("x", "e")
        assert.is_true(r1 and r1.valid ~= false, "first: " .. tostring(r1 and r1.reason))
        local r2 = granted("x", "e")
        assert.is_true(r2 and r2.valid == false, "second shot refused")
        assert.truthy(tostring(r2.reason):find("Reload", 1, true), tostring(r2.reason))
    end)

    it("RL4. the active Reload unit: its own shot, then a granted one (and the other way): one only", function()
        card_unit("x", "player1", { 2, 1, 0 }, XBOW)
        card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
        activate("x")
        local r0 = basic("x", "e")
        assert.is_true(r0 and r0.valid ~= false, tostring(r0 and r0.reason))
        grant("x")
        local r1 = granted("x", "e")
        assert.is_true(r1 and r1.valid == false and tostring(r1.reason):find("Reload", 1, true) ~= nil)

        Actions.end_activation()
        State.units.x.exhausted = false
        activate("x")
        grant("x")
        local g = granted("x", "e")
        assert.is_true(g and g.valid ~= false, tostring(g and g.reason))
        local b = basic("x", "e")
        assert.is_true(b and b.valid == false and tostring(b.reason):find("Reload", 1, true) ~= nil)
    end)

    it("RL5. the granted-attack prompt offers a spent Reload unit no ranged target (skipped when none left)", function()
        card_unit("c", "player1", { 0, 1, 0 }, COMMANDER)
        card_unit("x", "player1", { 2, 1, 0 }, XBOW)
        card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
        activate("c")
        grant("x")
        assert.is_true(granted("x", "e").valid ~= false)
        local entry = { unit_id = "x", action = "attack", source = "Battle Cry" }
        local went_on = false
        State._decision_auto_resolver = nil
        Phases._prompt_granted_attack(entry, function()
            went_on = true
        end)
        assert.is_true(went_on and entry.skipped == true, "skipped: no target left for x")
    end)

    it("RL6. a granted-AP ranged attack after the unit's own shot: refused, the grant kept", function()
        card_unit("x", "player1", { 2, 1, 0 }, XBOW)
        card_unit("e", "player2", { 0, 1, 6 }, RAIDER)
        activate("x")
        assert.is_true(basic("x", "e").valid ~= false)
        local ga = { unit_id = "x", action = "ap_action", ap_budget = 1, source = "Adrenaline Rush" }
        table.insert(State.current_activation.granted_actions, ga)
        local res
        Actions.execute_granted_ap_action("x", "attack", { target_id = "e", attack_type = "ranged" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid == false and tostring(res.reason):find("Reload", 1, true) ~= nil)
        assert.is_true(ga.consumed ~= true and ga.ap_budget == 1, "the grant is kept")
    end)
end)

-- =====================================================================
-- 6. A Tempest Scepter shot with no unit on its line says so on the attack row.
-- =====================================================================
describe("S392 item 6: Tempest Scepter with an empty line", function()
    before_each(fresh)
    after_each(teardown)

    it("T1. the note says no unit is on the line", function()
        card_unit("w", "player1", { 0, 1, 0 }, WEAVER)
        card_unit("e", "player2", { 0, 1, 8 }, RAIDER)
        card_unit("f", "player2", { 6, 1, 4 }, RAIDER)
        State.units.w.attachments = { "Tempest Scepter" }
        local AV = view("player1")
        assert.are.equal(0, #AV.tempest_line("w", "e"))
        local n = AV.tempest_empty_note("w", "e")
        assert.truthy(n and n:find("TEMPEST SCEPTER: no unit on its line", 1, true), tostring(n))
        assert.is_nil(n:find("(YOURS", 1, true))
        -- a unit on the line: no empty note
        card_unit("m", "player1", { 0, 1, 4 }, RAIDER)
        assert.is_nil(AV.tempest_empty_note("w", "e"))
    end)
end)
