-- S193 (online fixes, stage S2C): the call sites stage 1's helpers needed.
--   A. a granted charge refused for line of sight names its blocker
--      (Actions._granted_charge -> Movement.charge_refusal_text, item 4.2);
--   B. a summoned unit's standee gets its tooltip once it is bound
--      (Spells._claim_summoned_standee, effects/skills.lua's
--      _claim_summoned_standee -> Bridge.label_standee, item 6.4);
--   C. a standee bagged back into the Miniature Pool by the teardown gets
--      "RSS_Model" back first (Setup.teardown_previous_game sweep 3 ->
--      Bridge.unlabel_standee, item 6.4);
--   D. the hand-over to manual play restores "RSS_Model" on every standee
--      while the units are still known (EngineMode.handover_to_manual ->
--      Bridge.unlabel_all_standees, item 6.4).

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
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("effects.legacies")
require("effects.skills")
require("effects.convoke")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider"
local DEAD = "Dead-at-Arms"
local SPELLBOUND = "Spellbound Bahig'udjin"
local MORRIDA = "Countess Morrida Umberland"
local NARIEV = "Nariev, Master of the Grotesque"
local XBOW = "Citadel Crossbowman"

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
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
end

local saved = {}
before_each(function()
    _tts_mock.snapshot()
    saved.print = _G.printToAll
    saved.get = _G.getObjectFromGUID
    saved.all = _G.getAllObjects
    saved.destroy = _G.destroyObject
    saved.pool = Config.GUIDS.miniature_pool
    reset_all()
    _G.printToAll = function() end
end)

after_each(function()
    _G.printToAll = saved.print
    _G.getObjectFromGUID = saved.get
    _G.getAllObjects = saved.all
    _G.destroyObject = saved.destroy
    Config.GUIDS.miniature_pool = saved.pool
    State._decision_auto_resolver = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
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
        health = stats.hp,
    })
    State.units[id].guid = "g_" .. id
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

local function drive()
    State._decision_auto_resolver = function(entry)
        if entry.type == "die_roll" then
            return 10
        end
        return {}
    end
end

---A model object that answers any method with a no-op.
local function model(guid)
    local o = { _guid = guid }
    o.getGUID = function()
        return guid
    end
    return setmetatable(o, {
        __index = function()
            return function() end
        end,
    })
end

-- ===========================================================================
describe("S193 S2C A: the granted charge's refusal", function()
    it("names the line-of-sight blocker in the refusal reason", function()
        card_unit("ch", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("tg", "player2", { 6, 1, 0 }, RAIDER)
        Movement.validate_charge = function()
            return { valid = false, reason = "no line of sight to target", blocked_by = "Citadel Knight" }
        end
        local refunded, res = false, nil
        Actions._granted_charge("ch", "tg", nil, function()
            refunded = true
        end, function(r)
            res = r
        end)
        assert.is_true(refunded)
        assert.is_false(res.valid)
        assert.are.equal("no line of sight to target (blocked by Citadel Knight)", res.reason)
    end)

    it("passes any other refusal through untouched", function()
        card_unit("ch", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("tg", "player2", { 6, 1, 0 }, RAIDER)
        Movement.validate_charge = function()
            return { valid = false, reason = "target out of charge range" }
        end
        local res = nil
        Actions._granted_charge("ch", "tg", nil, function() end, function(r)
            res = r
        end)
        assert.are.equal("target out of charge range", res.reason)
    end)
end)

-- ===========================================================================
describe("S193 S2C B: a summoned unit's standee is labelled once bound", function()
    local labels, models

    before_each(function()
        labels, models = {}, {}
        Bridge.claim_standee_for_card = function(card_name, _owner, _pos, cb)
            local g = "std_" .. card_name
            models[g] = model(g)
            cb(true, g)
        end
        Bridge.take_card_to_deployed_area = function(_pk, _name, _source, cb)
            if cb then
                cb(true, "card_summoned")
            end
        end
        _G.getObjectFromGUID = function(g)
            return models[g]
        end
        Bridge.label_standee = function(obj, card_name, owner)
            table.insert(labels, { obj = obj, card_name = card_name, owner = owner })
            return true
        end
    end)

    local function only_label(card_name, owner)
        assert.are.equal(1, #labels, "exactly one label call")
        assert.are.equal(models["std_" .. card_name], labels[1].obj, "the bound model")
        assert.are.equal(card_name, labels[1].card_name)
        assert.are.equal(owner, labels[1].owner)
    end

    it("a spell summon (Dimension Breach, Spells._claim_summoned_standee)", function()
        card_unit("caster", "player1", { -12, 1, -12 }, XBOW)
        activate("caster")
        State.players.player1.echo = 20
        State.players.player1.hand = { "Dimension Breach", RAIDER }
        drive()
        local res = Spells.play_spell("player1", "Dimension Breach", { RAIDER, { 8, 1, 8 } })
        assert.is_true(res and res.valid, res and res.reason)
        only_label(RAIDER, "player1")
    end)

    it("an opponent's summon labels with the unit's owner (Mind Harvest)", function()
        card_unit("caster", "player1", { -12, 1, -12 }, XBOW)
        activate("caster")
        State.players.player1.echo = 20
        State.players.player1.hand = { "Mind Harvest" }
        State.players.player2.hand = { RAIDER }
        drive()
        -- S321 (owner ruling 2026-12-26): the normal deploy rules -- a point in player2's zone
        State.round = 1
        State.deployment_zone = { player1 = 4, player2 = 1 }
        local res = Spells.play_spell("player1", "Mind Harvest", { RAIDER, { 12, 1, 12 } })
        assert.is_true(res and res.valid, res and res.reason)
        only_label(RAIDER, "player2")
    end)

    it("a skill summon (Necromancy, effects/skills.lua _claim_summoned_standee)", function()
        card_unit("m", "player1", { 0, 1, 0 }, MORRIDA)
        activate("m")
        State.players.player1.discard = { DEAD }
        drive()
        local res = nil
        APSkills.use_skill("m", "Necromancy", { DEAD }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, res and res.reason or "no result")
        only_label(DEAD, "player1")
    end)

    it("a skill summon (Call Spellbound)", function()
        card_unit("n", "player1", { 0, 1, 0 }, NARIEV)
        activate("n")
        State.players.player1.deck = { SPELLBOUND, DEAD }
        State.players.player1.echo = 20 -- S292 (ring F28): playing the card costs its echo
        drive()
        local res = nil
        APSkills.use_skill("n", "Call Spellbound", { SPELLBOUND, "deploy" }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, res and res.reason or "no result")
        only_label(SPELLBOUND, "player1")
    end)

    it("a labeller that throws does not break the bind or the HUD sync after it", function()
        Bridge.label_standee = function()
            error("boom")
        end
        local synced = 0
        Spells._sync_claimed_standee_hud = function()
            synced = synced + 1
        end
        card_unit("caster", "player1", { -12, 1, -12 }, XBOW)
        activate("caster")
        State.players.player1.echo = 20
        State.players.player1.hand = { "Dimension Breach", RAIDER }
        drive()
        local res = Spells.play_spell("player1", "Dimension Breach", { RAIDER, { 8, 1, 8 } })
        assert.is_true(res and res.valid, res and res.reason)
        local bound = false
        for _, u in pairs(State.units) do
            if u.card_name == RAIDER and u.guid == "std_" .. RAIDER then
                bound = true
            end
        end
        assert.is_true(bound, "the unit is bound to its model")
        assert.are.equal(1, synced, "the HUD sync after the label still ran")
    end)

    it("a labeller that throws does not break a skill summon's health bar after it (Necromancy)", function()
        Bridge.label_standee = function()
            error("boom")
        end
        local bars = 0
        HudCompat.set_health = function()
            bars = bars + 1
        end
        card_unit("m", "player1", { 0, 1, 0 }, MORRIDA)
        activate("m")
        State.players.player1.discard = { DEAD }
        drive()
        local res = nil
        APSkills.use_skill("m", "Necromancy", { DEAD }, function(r)
            res = r
        end)
        assert.is_true(res and res.valid, res and res.reason or "no result")
        assert.are.equal(1, bars, "the health bar after the label was still set")
    end)
end)

-- ===========================================================================
describe("S193 S2C C: the teardown restores RSS_Model before bagging a standee", function()
    it("calls Bridge.unlabel_standee on the model, then putObject", function()
        local seq = {}
        local std = model("std9")
        std.getPosition = function()
            return { x = 3, y = 1, z = 0 }
        end
        std.getGMNotes = function()
            return ""
        end
        local pool = model("pool9")
        pool.getPosition = function()
            return { x = 170, y = 1, z = 0 }
        end
        pool.putObject = function(o)
            table.insert(seq, "put:" .. o.getGUID())
        end
        local world = { std9 = std, pool9 = pool }
        Config.GUIDS.miniature_pool = "pool9"
        _G.getObjectFromGUID = function(g)
            return world[g]
        end
        _G.getAllObjects = function()
            return { std, pool }
        end
        _G.destroyObject = function(o)
            table.insert(seq, "destroy:" .. o.getGUID())
        end
        Bridge.is_standee_object = function(o)
            return o == std
        end
        Bridge._pool_taken = { std9 = true }
        Bridge.unlabel_standee = function(o)
            table.insert(seq, "unlabel:" .. o.getGUID())
            return true
        end
        State.units.u9 = { unit_id = "u9", owner = "player1", card_name = RAIDER, guid = "std9", card_guid = "c9" }

        Setup.teardown_previous_game()

        assert.are.same({ "unlabel:std9", "put:std9" }, seq)
    end)

    it("bags the model even when the unlabel throws", function()
        local seq = {}
        local std = model("std9")
        std.getPosition = function()
            return { x = 3, y = 1, z = 0 }
        end
        local pool = model("pool9")
        pool.putObject = function(o)
            table.insert(seq, "put:" .. o.getGUID())
        end
        local world = { std9 = std, pool9 = pool }
        Config.GUIDS.miniature_pool = "pool9"
        _G.getObjectFromGUID = function(g)
            return world[g]
        end
        _G.getAllObjects = function()
            return { std, pool }
        end
        _G.destroyObject = function() end
        Bridge.is_standee_object = function(o)
            return o == std
        end
        Bridge._pool_taken = { std9 = true }
        Bridge.unlabel_standee = function()
            error("boom")
        end
        State.units.u9 = { unit_id = "u9", owner = "player1", card_name = RAIDER, guid = "std9", card_guid = "c9" }

        Setup.teardown_previous_game()

        assert.are.same({ "put:std9" }, seq)
    end)
end)

-- ===========================================================================
describe("S193 S2C D: the hand-over to manual play restores RSS_Model", function()
    local saved_mode

    before_each(function()
        saved_mode = { v = rawget(_G, "EngineMode") }
        _G.EngineMode = nil
        dofile("lua/engine_mode.lua")
    end)

    after_each(function()
        rawset(_G, "EngineMode", saved_mode.v)
    end)

    it("calls Bridge.unlabel_all_standees while the units are still known, before the engine goes off", function()
        local seq = {}
        State.units.u1 = { unit_id = "u1", owner = "player1", guid = "std1", card_guid = "card1" }
        EngineMode.handover_refusal = function()
            return nil
        end
        Bridge.unlabel_all_standees = function()
            table.insert(seq, "unlabel(units=" .. tostring(State.units.u1 ~= nil) .. ")")
            return 1
        end
        Setup.handover_to_manual = function()
            table.insert(seq, "setup_handover")
            State.units = {}
            return { round = 2, trackers = {} }
        end
        EngineMode.set_enabled = function(on)
            table.insert(seq, "enabled=" .. tostring(on))
        end
        EngineMode.replay_author_zone_entries = function()
            return 0
        end

        assert.is_true(EngineMode.handover_to_manual())

        assert.are.same({ "unlabel(units=true)", "setup_handover", "enabled=false" }, seq)
    end)

    it("still hands over when the unlabel throws", function()
        EngineMode.handover_refusal = function()
            return nil
        end
        Bridge.unlabel_all_standees = function()
            error("boom")
        end
        Setup.handover_to_manual = function()
            return { round = 2, trackers = {} }
        end
        local off = false
        EngineMode.set_enabled = function(on)
            off = (on == false)
        end
        EngineMode.replay_author_zone_entries = function()
            return 0
        end
        assert.is_true(EngineMode.handover_to_manual())
        assert.is_true(off)
    end)

    it("does not unlabel on a refused hand-over", function()
        local called = false
        EngineMode.handover_refusal = function()
            return "bot"
        end
        EngineMode.say_refusal = function() end
        Bridge.unlabel_all_standees = function()
            called = true
        end
        assert.is_false((EngineMode.handover_to_manual()))
        assert.is_false(called)
    end)
end)
