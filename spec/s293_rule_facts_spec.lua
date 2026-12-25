-- S293 (the game plan rework, package L): the structured facts a plan rule is checked on, in lua/agent_view.lua.
--   1. check_move's `exposure` carries `kill_now` / `kill_next` (whole percent) and `attackers` (enemy codes) beside
--      its text: the same numbers AB.exposure builds (`now.pkill`, `next.pkill`, `attackers`);
--   2. an exposure stop on a charge / move row carries the same figures;
--   3. the query op `rule_facts {unit, x, z, within}`: own units within N" of a landing, rim to rim by the engine's
--      own Movement.is_within (just inside, just outside), the enemies that can attack it there, the kill figures;
--      safe on a unit that does not exist, a point off the board, an exhausted and a defeated unit;
--   4. the setup-bid INFO states the mechanism, keeps the corner facts and does not push to win the bid.
-- Every fixture unit is a REAL CARD_DB row.

-- (the harness is shared with the S292 view specs; not every helper is used here)
-- luacheck: no unused
local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local VIEW_FILE = os.getenv("S293_VIEW") or "lua/agent_view.lua"
local PRISTINE_EVENTS = Events.snapshot()

local MASHR = "Mashr" -- basic Human, hp 6
local GREED = "Tragedy of Greed" -- a Spirit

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
    State.activation_spell_effects = {}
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

local function sorted_keys(t)
    local out = {}
    for k in pairs(t or {}) do
        out[#out + 1] = k
    end
    table.sort(out)
    return out
end

-- the board: own Mashr M1 (hp 2) active at the origin, an own Tragedy of Greed beside it, two enemy Mashrs ahead
local function board()
    card_unit("m", "player1", { 0, 1, 0 }, MASHR, 4)
    card_unit("a", "player1", { -4, 1, 0 }, GREED)
    card_unit("e", "player2", { 0, 1, 7 }, MASHR)
    card_unit("f", "player2", { 3, 1, 8 }, MASHR)
    activate("m")
    return view("player1")
end

describe("S293 1. check_move's exposure carries the structured kill figures", function()
    before_each(fresh)
    after_each(teardown)

    it("kill_now / kill_next / attackers equal AB.exposure's own numbers, the text unchanged", function()
        local AV = board()
        local res = AV.query({ op = "check_move", unit = "m", target = { 0, 3 } })
        assert.truthy(res.valid, AV.json(res))
        local xp = res.exposure
        assert.truthy(xp and xp.text, AV.json(res))
        AV._exp_cache = nil
        local raw = AV.exposure("m", 0, 3)
        assert.truthy(raw and raw.now, "PRECONDITION: the landing is attackable this round")
        assert.is_true((raw.now.pkill or 0) > 0, "PRECONDITION: a kill chance above 0")
        assert.are.equal(raw.text, xp.text)
        assert.are.equal(AV.pct_n(raw.now.pkill), xp.kill_now)
        assert.are.equal(AV.pct_n(raw["next"] and raw["next"].pkill or 0), xp.kill_next)
        assert.are.same(sorted_keys(raw.attackers), xp.attackers)
        assert.truthy(#xp.attackers > 0, AV.json(xp))
        -- the text's own figure is the structured one
        local t = tonumber(xp.text:match("together kill (%d+)%%"))
        assert.are.equal(t, xp.kill_now)
    end)
end)

describe("S293 2. an exposure stop carries the figures", function()
    before_each(fresh)
    after_each(teardown)

    it("AB.exposure_stop: kill_now / kill_next / attackers from the landing's figure", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 0, 1, 14 }, MASHR)
        local AV = view("player1")
        local land = {
            hp = 6,
            now = { pkill = 0.913, mean = 8 },
            ["next"] = { pkill = 0.42, mean = 3 },
            attackers = { E2 = true, E1 = true },
            text = "EXPOSURE M1 at (1,1)",
        }
        local here = { hp = 6, now = { pkill = 0, mean = 0 }, ["next"] = { pkill = 0, mean = 0 }, text = "here" }
        AV.exposure = function(_, x)
            return x and land or here
        end
        local st = AV.exposure_stop("m", { 1, 1.1, 1 }, 0, { kind = "move" })
        assert.truthy(st and st.kind == "exposure", "PRECONDITION: the stop is made")
        assert.are.equal(91, st.kill_now)
        assert.are.equal(42, st.kill_next)
        assert.are.same({ "E1", "E2" }, st.attackers)
        assert.truthy(st.text:find("^EXPOSURE M1 at %(1,1%)"), st.text)
    end)
end)

describe("S293 2b. check_place carries the enemy codes as a list", function()
    before_each(fresh)
    after_each(teardown)

    it("exposed = the engaged and the covering enemies' codes, beside the unchanged facts", function()
        State.round = 1
        State.current_phase = "deploy"
        State.deployment_zone = { player1 = 4, player2 = 1 }
        card_unit("e", "player2", { -12, 1, -9 }, MASHR)
        card_unit("f", "player2", { -5, 1, -12 }, MASHR)
        State.deploy_state = { staged = { player1 = { { card_name = MASHR } } } }
        local AV = view("player1")
        local res = AV.query({ op = "check_place", target = { -12, -10.6 } })
        assert.truthy(res.engaged and #res.engaged > 0, "PRECONDITION: engaged on landing " .. AV.json(res))
        assert.truthy(res.reach and #res.reach > 0, "PRECONDITION: a covering enemy " .. AV.json(res))
        local want = {}
        for _, s in ipairs(res.engaged) do
            want[#want + 1] = s:match("^(%S+)")
        end
        for _, c in ipairs(res.reach) do
            want[#want + 1] = c
        end
        assert.are.same(want, res.exposed)
        assert.truthy(res.facts:find("lands ENGAGED with " .. AV.code("e"), 1, true), res.facts)
    end)
end)

describe("S293 3. rule_facts", function()
    before_each(fresh)
    after_each(teardown)

    local function rim_between(AV, x, z)
        -- the engine's own rim distance with M1 put at the landing (and put back)
        local u = State.units.m
        local old = u.position
        u.position = { x, old[2], z }
        local d = Bridge.rim_distance_inches("m", "a")
        local w = Movement.is_within("m", "a", 3)
        u.position = old
        return d, w
    end

    it('the allies within N", rim to rim, agree with Movement.is_within just inside and just outside', function()
        local AV = board()
        local ra = Bridge.rim_distance_inches("m", "a")
        local cc = Movement.to_inches(Movement.distance(State.units.m.position, State.units.a.position))
        local radii = cc - ra
        -- x for a rim of 3 - 0.05 / 3 + 0.05 from A (A at x = -4): the centre distance is rim + both radii
        local function x_for(rim)
            return -4 + Movement.to_tts(rim + radii)
        end
        for _, case in ipairs({ { rim = 2.95, inside = true }, { rim = 3.05, inside = false } }) do
            local x = x_for(case.rim)
            local d, w = rim_between(AV, x, 0)
            assert.are.equal(case.inside, w, "PRECONDITION: Movement.is_within at rim " .. case.rim)
            local res = AV.query({ op = "rule_facts", unit = "m", x = x, z = 0, within = 3 })
            assert.is_nil(res.error, AV.json(res))
            local code_a = AV.code("a")
            if case.inside then
                assert.truthy(res.allies_within[code_a], AV.json(res))
                assert.is_true(math.abs(res.allies_within[code_a] - d) < 0.01, AV.json(res))
            else
                assert.is_nil(res.allies_within[code_a], AV.json(res))
            end
            -- every own unit's rim distance, inside N or not
            assert.is_true(math.abs(res.allies[code_a] - d) < 0.01, AV.json(res))
            assert.is_nil(res.allies[AV.code("m")], "the unit itself is no ally of its own")
            assert.are.same({ 0, 1, 0 }, State.units.m.position, "the unit is put back")
        end
        -- called directly (no query entry to put probes back): the unit is put back by AB.rule_facts itself
        local p0 = State.units.m.position
        AV.rule_facts("m", -2, 0, 3)
        assert.are.equal(p0, State.units.m.position)
    end)

    it("exposed and the kill figures at the landing are the check_move / AB.exposure ones", function()
        local AV = board()
        local res = AV.query({ op = "rule_facts", unit = "m", x = 0, z = 3 })
        assert.is_nil(res.error, AV.json(res))
        assert.are.equal(3, res.within, "the default distance")
        assert.is_nil(res.exhausted, "the unit acting now is not said exhausted")
        AV._exp_cache = nil
        local raw = AV.exposure("m", 0, 3)
        assert.truthy(raw and raw.now, "PRECONDITION: attackable")
        assert.are.equal(AV.pct_n(raw.now.pkill), res.kill_now)
        assert.are.equal(AV.pct_n(raw["next"] and raw["next"].pkill or 0), res.kill_next)
        assert.are.same(sorted_keys(raw.attackers), res.attackers)
        local ex = AV.exposed_at("m", 0, 3, nil)
        assert.are.same(ex, res.exposed)
        assert.truthy(#res.exposed > 0, AV.json(res))
        -- the same figures check_move gives for that point
        local cm = AV.query({ op = "check_move", unit = "m", target = { 0, 3 } })
        assert.are.equal(cm.exposure.kill_now, res.kill_now)
        assert.are.same(cm.exposed, res.exposed)
        -- `target` = [x, z] and `max` (the adapter's forwarded keys) work as x, z and within
        local res2 = AV.query({ op = "rule_facts", unit = "m", target = { 0, 3 }, max = 5 })
        assert.are.equal(5, res2.within)
        assert.are.equal(res.kill_now, res2.kill_now)
    end)

    it("a point no enemy reaches: exposed empty, kill 0", function()
        card_unit("m", "player1", { 0, 1, 0 }, MASHR)
        card_unit("e", "player2", { 14, 1, 14 }, MASHR)
        local AV = view("player1")
        local res = AV.query({ op = "rule_facts", unit = "m", x = -13, z = -13 })
        assert.is_nil(res.error, AV.json(res))
        assert.are.same({}, res.exposed)
        assert.are.equal(0, res.kill_now)
        assert.are.equal(0, res.kill_next)
    end)

    it("a reading that fails is left out (not read as no attacker, kill 0)", function()
        local AV = board()
        AV.exposure = function()
            error("exposure blew up")
        end
        AV.exposed_at = function()
            error("exposed_at blew up")
        end
        local res = AV.query({ op = "rule_facts", unit = "m", x = 0, z = 3 })
        assert.is_nil(res.error, AV.json(res))
        assert.is_nil(res.kill_now, AV.json(res))
        assert.is_nil(res.kill_next, AV.json(res))
        assert.is_nil(res.attackers, AV.json(res))
        assert.is_nil(res.exposed, AV.json(res))
        assert.truthy(res.allies, "the distances are still read: " .. AV.json(res))
    end)

    it("no_next_round is passed on with the figures", function()
        local AV = board()
        AV.exposure = function()
            return { now = { pkill = 0.1 }, ["next"] = { pkill = 0.6 }, attackers = { E1 = true }, no_next_round = 12 }
        end
        local res = AV.query({ op = "rule_facts", unit = "m", x = 0, z = 3 })
        assert.are.equal(12, res.no_next_round, AV.json(res))
        assert.are.equal(60, res.kill_next)
    end)

    it("safe: a unit that does not exist, a point off the board, an exhausted and a defeated unit", function()
        local AV = board()
        local r1 = AV.query({ op = "rule_facts", unit = "M9", x = 0, z = 3 })
        assert.truthy(r1.error and r1.error:find("no unit", 1, true), AV.json(r1))
        for _, pt in ipairs({ { 40, 3 }, { -40, 3 }, { 0, 40 }, { 0, -40 } }) do
            local r2 = AV.query({ op = "rule_facts", unit = "m", x = pt[1], z = pt[2] })
            assert.truthy(r2.error, AV.json(r2))
            assert.is_true(r2.off_board, AV.json(r2))
        end
        local r3 = AV.query({ op = "rule_facts", unit = "m" })
        assert.truthy(r3.error, AV.json(r3))
        State.units.a.exhausted = true
        local r4 = AV.query({ op = "rule_facts", unit = "a", x = -2, z = 0 })
        assert.is_nil(r4.error, AV.json(r4))
        assert.is_true(r4.exhausted)
        assert.truthy(r4.allies_within[AV.code("m")], AV.json(r4))
        State.units.f.health = 0
        local r5 = AV.query({ op = "rule_facts", unit = "f", x = 3, z = 6 })
        assert.truthy(r5.error, AV.json(r5))
        assert.is_true(r5.gone)
        State.units.f.position = nil
        local r6 = AV.query({ op = "rule_facts", unit = "f", x = 3, z = 6 })
        assert.is_true(r6.gone, AV.json(r6))
        assert.are.same({ -4, 1, 0 }, State.units.a.position)
    end)
end)

describe("S293 4. the setup-bid INFO", function()
    before_each(fresh)
    after_each(teardown)

    it("states the mechanism, keeps the corner facts, never pushes to win the bid", function()
        State.current_phase = "setup"
        local AV = view("player1")
        local d = { type = "setup_bid", player_key = "player1", context = {} }
        local s = AV.prompt_info({ pk = "player1", kind = "decision", decision = d }, d, {}, {})
        local info = type(s) == "table" and table.concat(s, " | ") or tostring(s or "")
        local want = "AT STAKE: the winner picks the corner OR round-1 initiative, the other seat gets the other; "
            .. "your bid card is banished either way."
        assert.truthy(info:find(want, 1, true), info)
        assert.truthy(info:find("DEPLOYMENT: ", 1, true), "the corner facts are kept: " .. info)
        assert.truthy(info:find("corner 1 at ", 1, true), info)
        assert.truthy(info:find("your hand is empty: no bid card", 1, true), "the bid facts are kept: " .. info)
        assert.falsy(info:find("AT STAKE (the zone choice)", 1, true), info)
        assert.falsy(info:find("won 35", 1, true) or info:find("of 72", 1, true), "no recorded-games figure: " .. info)
        local low = info:lower()
        for _, w in ipairs({ "win the bid", "bid high", "worth winning", "should win", "you want the corner" }) do
            assert.falsy(low:find(w, 1, true), w .. ": " .. info)
        end
    end)
end)
