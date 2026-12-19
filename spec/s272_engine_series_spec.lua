-- S272 (fix round 4, item 1): where the engine is in a multi-attack skill's series. b3a_s10 trail line 94 (R4/R5):
-- the Distract prompt on the FIRST of three Onslaught attacks said "E1 has 0 more attacks after this one"; the
-- agent spent Distract on it and M1 died to the next two. The series' targets are chosen up front
-- ("[OPP] action_select_skill_target -> targets x3"), so the engine knows attack k of n and against whom:
-- effects/skills.lua _skill_attack_series marks it on the activation record (Actions.skill_series_mark) and
-- clears it on every terminal; the view reads it.
-- Real cards: Astaris Battlemaster (Onslaught; the b3a_s10 E1), Epher, the Setting Sun (Sweep), Brighthold
-- Custodian (Distract; the b3a_s10 M6 / M5 kind).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S272_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local BATTLEMASTER = "Astaris Battlemaster" -- Onslaught, ACC 3, POW 4/2
local EPHER = "Epher, the Setting Sun" -- Sweep
local CUSTODIAN = "Brighthold Custodian" -- Distract, DEF 11, HP 10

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
    Legacies._last_wail_active = false
    State.current_phase = "action"
    State.round = 4
    State.initiative = "player2"
    State.active_player = "player2"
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
    stub(Bridge, "move_attachment_card_to_discard", function()
        return true
    end)
    stub(Bridge, "move_card_to_hand", function() end)
    stub(Bridge, "move_card_to_discard", function() end)
    stub(Bridge, "move_card_to_banish", function() end)
    stub(Bridge, "return_standee_to_origin", function() end)
    stub(Bridge, "return_relic_to_deck", function() end)
    stub(EffectRegistry, "reflow_attachment_cards", function()
        return 0
    end)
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
    Legacies._last_wail_active = false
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

local function copy(t)
    if type(t) ~= "table" then
        return t
    end
    local o = {}
    for k, v in pairs(t) do
        o[k] = copy(v)
    end
    return o
end

---Run the skill with every Distract prompt declined; per prompt: the engine's series record, the saved one, and
---the view's AT STAKE note.
local function run_series(attacker, skill, targets)
    local seen = {}
    State._decision_auto_resolver = function(d)
        if d.type == "distract" then
            local ser = State.current_activation and State.current_activation.skill_series
            local data = State.serialize()
            local st = AgentView.prompt_stakes(d)
            seen[#seen + 1] = {
                ser = copy(ser),
                saved = copy(data.current_activation and data.current_activation.skill_series),
                note = tostring(st and st.attacks_note),
                left = st and st.attacks_left,
            }
            return { distract = false }
        end
        return nil
    end
    Combat._die_override = 15
    Combat._die_override_persist = true
    local res = nil
    APSkills.use_skill(attacker, skill, targets, function(r)
        res = r
    end)
    return seen, res
end

describe("S272 series: the engine marks attack k of n of a multi-attack skill", function()
    before_each(fresh)
    after_each(teardown)

    it("O1. Onslaught x3 on one target: attack 1, 2, 3 of 3, saved, the prompt exact; cleared after", function()
        card_unit("b", "player2", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("c", "player1", { 1.6, 1, 0 }, CUSTODIAN)
        activate("b")
        view("player1")
        local seen, res = run_series("b", "Onslaught", { "c", "c", "c" })
        assert.is_table(res)
        assert.are.equal(3, #seen, "PRECONDITION: a Distract prompt on each of the three hits")
        for k = 1, 3 do
            local s = seen[k]
            assert.is_table(s.ser, "attack " .. k .. ": no series on the activation record")
            assert.are.equal("Onslaught", s.ser.skill)
            assert.are.equal("b", s.ser.unit_id)
            assert.are.equal(k, s.ser.index)
            assert.are.equal(3, s.ser.total)
            assert.are.same({ "c", "c", "c" }, s.ser.targets)
            assert.are.same(s.ser, s.saved, "the series is saved with the activation record")
            assert.are.equal(3 - k, s.left, s.note)
            assert.truthy(s.note:find("attack " .. k .. " of 3", 1, true), s.note)
        end
        -- b3a_s10: the first attack's prompt says two more, against whom
        assert.truthy(seen[1].note:find("2 more after this one", 1, true), seen[1].note)
        assert.truthy(seen[1].note:find("C1, C1", 1, true) or seen[1].note:find("M1, M1", 1, true), seen[1].note)
        assert.truthy(seen[3].note:find("the last of the series", 1, true), seen[3].note)
        -- the engine clears it on its terminal
        local act = State.current_activation
        assert.is_true(act == nil or act.skill_series == nil, "series left on the record after the skill")
    end)

    it("O2. the target falls on attack 2: the series ends there and is cleared", function()
        card_unit("b", "player2", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("c", "player1", { 1.6, 1, 0 }, CUSTODIAN, 6)
        activate("b")
        view("player1")
        local seen = run_series("b", "Onslaught", { "c", "c", "c" })
        assert.are.equal(2, #seen, "PRECONDITION: the second hit (4 + 4 on 6 hp) defeats it")
        assert.are.equal(2, seen[2].ser.index)
        assert.truthy(seen[2].note:find("attack 2 of 3", 1, true), seen[2].note)
        -- the series stops at the first target gone or out of reach (effects/skills.lua _skill_attack_series; the
        -- view's wording since fix round 5, review D7)
        assert.truthy(seen[2].note:find("ENDS at the first", 1, true), seen[2].note)
        local act = State.current_activation
        assert.is_true(act == nil or act.skill_series == nil)
    end)

    it("O3. Onslaught on one target named once is a series of one", function()
        card_unit("b", "player2", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("c", "player1", { 1.6, 1, 0 }, CUSTODIAN)
        activate("b")
        view("player1")
        local seen = run_series("b", "Onslaught", { "c" })
        assert.are.equal(1, #seen)
        assert.are.equal(1, seen[1].ser.total)
        assert.are.equal(0, seen[1].left, seen[1].note)
    end)

    it("S1. Sweep on two Custodians: attack 1 of 2 names the other target, attack 2 of 2 none more", function()
        card_unit("p", "player2", { 0, 1, 0 }, EPHER)
        card_unit("c", "player1", { 1.6, 1, 0 }, CUSTODIAN)
        card_unit("d", "player1", { -1.6, 1, 0 }, CUSTODIAN)
        activate("p")
        local AV = view("player1")
        local seen = run_series("p", "Sweep", { "c", "d" })
        assert.is_true(#seen >= 1, "PRECONDITION: a Distract prompt")
        assert.are.equal("Sweep", seen[1].ser.skill)
        assert.are.equal(2, seen[1].ser.total)
        assert.are.equal(1, seen[1].left, seen[1].note)
        assert.truthy(seen[1].note:find(AV.code("d"), 1, true), seen[1].note)
        if seen[2] then
            assert.are.equal(0, seen[2].left, seen[2].note)
        end
    end)

    it("R1. a reload taken at a mid-series prompt does not keep the mark (the series is not resumed)", function()
        card_unit("b", "player2", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("c", "player1", { 1.6, 1, 0 }, CUSTODIAN)
        activate("b")
        view("player1")
        local snap = nil
        State._decision_auto_resolver = function(d)
            if d.type == "distract" then
                snap = snap or State.serialize()
                return { distract = false }
            end
            return nil
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        APSkills.use_skill("b", "Onslaught", { "c", "c", "c" }, function() end)
        assert.is_table(snap, "PRECONDITION: a Distract prompt on attack 1")
        local saved_ser = snap.current_activation and snap.current_activation.skill_series
        assert.is_table(saved_ser, "PRECONDITION: the save holds the mark")
        assert.are.equal(1, saved_ser.index)
        assert.is_table(Flow, "PRECONDITION: Flow is loaded")
        State.deserialize(snap)
        assert.is_table(State.current_activation.skill_series, "PRECONDITION: the load restores it")
        Flow.settle_logical()
        local act = State.current_activation
        assert.is_table(act, "the activation itself survives the load")
        assert.are.equal("b", act.unit_id)
        assert.is_nil(act.skill_series, "stale series mark after a reload")
        local AV = view("player1")
        local _, txt = AV.more_attacks("b", "c")
        assert.is_nil(tostring(txt):find("of 3", 1, true), tostring(txt))
    end)

    it("V1. a series record of another unit (stale, or a reload) is not read as this attacker's", function()
        card_unit("b", "player2", { 0, 1, 0 }, BATTLEMASTER)
        card_unit("c", "player1", { 1.6, 1, 0 }, CUSTODIAN)
        activate("b")
        State.current_activation.ap = 0
        State.current_activation.skill_series =
            { unit_id = "zz", skill = "Onslaught", index = 1, total = 3, targets = { "c", "c", "c" } }
        local AV = view("player1")
        local n, txt = AV.more_attacks("b", "c")
        assert.are.equal(0, n, txt)
        assert.is_nil(txt:find("of 3", 1, true), txt)
    end)
end)
