-- S178 (agent mirror): the agent's text must not depend on `pairs` order. TTS (MoonSharp) iterates a table in
-- insertion order; a second Lua state rebuilt from a snapshot does not. Each example builds the same board and
-- reads the same text under two `pairs` orders (key order and its reverse) and requires one answer -- the stable
-- order the view chose (lua/agent_view.lua, "S178 (order independence)").
--
--   A  the centre-line blockers of a refused line of sight (AB.los_blockers_tail): nearest along the line first
--   B  a charge door's "(blocked by <id>)" (AB.canon_charge_why, AB.charge_landing): the nearest on the lane
--   C  a move chord's "path blocked by <id>" (AB.toward_straight): the nearest on the chord
--   D  the kill dynamic programs (AB.swings_kill / _persist / _distract / _absorbed): one summation order
--   E  AB.model_before, the label order the deploy reinforcement rings and the grant notes are listed in

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local RAIDER = "Boneclaw Raider"
local MAULER = "Cabra Mauler"

local RAW_PAIRS = pairs

---A `pairs` that visits the keys in tostring order (`rev`: the reverse), whatever the table's insertion order.
local function ordered_pairs(rev)
    return function(t)
        local mt = getmetatable(t)
        if (mt and mt.__pairs) or type(t) ~= "table" then
            return RAW_PAIRS(t)
        end
        local keys = {}
        for k in next, t do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
            local ta, tb = type(a), type(b)
            if ta ~= tb then
                return ta < tb
            end
            local x, y = a, b
            if ta ~= "number" and ta ~= "string" then
                x, y = tostring(a), tostring(b)
            end
            if rev then
                return x > y
            end
            return x < y
        end)
        local i = 0
        return function()
            while i < #keys do
                i = i + 1
                local k = keys[i]
                local v = rawget(t, k)
                if v ~= nil then
                    return k, v
                end
            end
            return nil
        end,
            t,
            nil
    end
end

---f() with `pairs` visiting keys in order (rev = false) or reverse order (rev = true).
local function under(rev, f)
    _G.pairs = ordered_pairs(rev)
    local ok, r = pcall(f)
    _G.pairs = RAW_PAIRS
    assert(ok, r)
    return r
end

local function fresh_av()
    dofile("lua/agent_view.lua")
    return AgentView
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
    EffectRegistry.register_unit_skills(id)
    return id
end

describe("S178 the agent's text does not depend on pairs order", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        _G.pairs = RAW_PAIRS
        if State then
            State.pending_decision = nil
            State.current_activation = nil
        end
        _tts_mock.restore()
    end)

    ---X (player1) looks / moves / charges along +x toward Y (player2); two of X's own units stand on the line, the
    ---FARTHER one with the key that sorts first ("A_far" < "B_near"), so key order and its reverse name different
    ---first blockers in the engine's own sweeps. Codes are given in a fixed order first (the view's codes are its
    ---state, kept across a game).
    local function board(far_x, near_x, y_x, dz)
        State.init()
        State.round = 2
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
        card_unit("Y", "player2", { y_x or 12, 1, 0 }, MAULER)
        card_unit("A_far", "player1", { far_x or 8, 1, dz or 0 }, RAIDER)
        card_unit("B_near", "player1", { near_x or 4, 1, dz or 0 }, RAIDER)
        if dz then
            -- S246: a charge may sidestep inside its traced line; two more of X's units, clear of the
            -- straight lane, close the side away from the blockers (1.4" between rims, the base is 1.5")
            card_unit("Z_lo_near", "player1", { 4, 1, dz - 2.9 }, RAIDER)
            card_unit("Z_lo_far", "player1", { 8, 1, dz - 2.9 }, RAIDER)
        end
        Engagement.update()
        local AV = fresh_av()
        AV.C.me = "player1"
        AV._rc = {}
        for _, id in ipairs({ "X", "Y", "A_far", "B_near" }) do
            AV.code(id)
        end
        return AV
    end

    it("A. a refused line of sight lists its blockers nearest along the line first, in every pairs order", function()
        local texts = {}
        for _, rev in ipairs({ false, true }) do
            texts[#texts + 1] = under(rev, function()
                local AV = board()
                local tail = AV.los_blockers_tail("X", "Y")
                return { tail = tail, near = AV.code("B_near"), far = AV.code("A_far") }
            end)
        end
        local a = texts[1]
        assert.truthy(a.tail:find("blocked by", 1, true), "precondition: the line is blocked: " .. a.tail)
        assert.are.equal(a.tail, texts[2].tail)
        -- the order chosen: the near blocker first
        local pn = a.tail:find(a.near .. " (", 1, true)
        local pf = a.tail:find(a.far .. " (", 1, true)
        assert.truthy(pn and pf and pn < pf, a.tail)
    end)

    ---The blockers' offset off the centre line at which the engine sees Y (the charge's LoS gate passes) while the
    ---charge lane is still blocked: found by the engine's own predicates, not by hand.
    local function lane_dz()
        for k = 1, 60 do
            local dz = k * 0.05
            board(nil, nil, nil, dz)
            local okd, dest, why = pcall(Movement.charge_door_landing, "X", "Y")
            if okd and dest == nil and tostring(why):find("could not draw straight line", 1, true) then
                return dz
            end
        end
        return nil
    end

    it("B. a charge door's refusal names the blocker nearest on the charge lane, in every pairs order", function()
        local raw, canon = {}, {}
        for _, rev in ipairs({ false, true }) do
            local dz = lane_dz()
            assert(dz, "precondition: an offset where the LoS gate passes and the lane is blocked")
            local r = under(rev, function()
                local AV = board(nil, nil, nil, dz)
                local okd, dest, why = pcall(Movement.charge_door_landing, "X", "Y")
                assert(okd, dest)
                assert(dest == nil, "precondition: the straight-in charge is refused")
                return { raw = why, canon = AV.canon_charge_why("X", "Y", why) }
            end)
            raw[#raw + 1], canon[#canon + 1] = r.raw, r.canon
        end
        assert.truthy(tostring(raw[1]):find("could not draw straight line", 1, true), tostring(raw[1]))
        -- precondition: the engine's own text names a different blocker in the two orders (what the view fixes)
        assert.are_not.equal(raw[1], raw[2])
        assert.are.equal(canon[1], canon[2])
        assert.truthy(canon[1]:find("(blocked by B_near)", 1, true), canon[1])
    end)

    it("B2. the same through AB.charge_landing (a unit not active: the reach row's charge_why)", function()
        local whys = {}
        for _, rev in ipairs({ false, true }) do
            local dz = lane_dz()
            assert(dz, "precondition: an offset where the LoS gate passes and the lane is blocked")
            whys[#whys + 1] = under(rev, function()
                local AV = board(nil, nil, nil, dz)
                local dest, _, why = AV.charge_landing("X", "Y")
                assert(dest == nil, "precondition: no landing at all (flank included)")
                return tostring(why)
            end)
        end
        assert.are.equal(whys[1], whys[2])
        assert.truthy(whys[1]:find("(blocked by B_near)", 1, true), whys[1])
    end)

    it("C. a move toward a goal names the chord's nearest blocker, in every pairs order", function()
        local outs = {}
        for _, rev in ipairs({ false, true }) do
            outs[#outs + 1] = under(rev, function()
                local AV = board(3.2, 1.8, 20)
                local p = State.units.Y.position
                local res = AV.toward_straight("X", p[1], p[3])
                return { json = AV.json(res), near = AV.code("B_near") }
            end)
        end
        assert.truthy(outs[1].json:find("path blocked by " .. outs[1].near, 1, true), outs[1].json)
        assert.are.equal(outs[1].json, outs[2].json)
    end)

    it("D. the kill dynamic programs add up in one order (state keys ascending)", function()
        local AV = fresh_av()
        -- six swings from a fixed generator (its third draw): every one of the six results below differs between
        -- key order and reverse key order without a fixed summation order
        local seed = 1
        local function rnd()
            seed = (seed * 1103515245 + 12345) % 2147483648
            return seed / 2147483648
        end
        local swings
        for _ = 1, 3 do
            swings = {}
            for i = 1, 6 do
                local a, b, c, d = rnd() * 0.2, rnd() * 0.5, rnd() * 0.3, rnd() * 0.15
                swings[i] = {
                    p = { crit_hit = a, hit = b, graze = c, crit_graze = d },
                    dmg = { crit_hit = 5, hit = 3, graze = 1, crit_graze = 2 },
                    step = math.ceil(i / 2),
                }
            end
        end
        local function all()
            local k1, d1 = AV.swings_kill(swings, 11)
            local k2, d2 = AV.swings_kill_persist(swings, 11)
            local k3 = AV.swings_kill_distract(swings, 11, 1)
            local k4 = AV.swings_kill_absorbed(swings, 11, 1, 3)
            return { k1, d1, k2, d2, k3, k4 }
        end
        -- the sums in ascending key order (measured on the pre-S178 code under key-order pairs)
        local want = {
            "0.1637787653478705",
            "4.8911214977595927",
            "0.089537086276544969",
            "4.8168798186882684",
            "0.13721195599682129",
            "0.083916375707821469",
        }
        for _, rev in ipairs({ false, true }) do
            local got = under(rev, all)
            for i = 1, #want do
                assert.are.equal(want[i], string.format("%.17g", got[i]), "result " .. i .. " rev=" .. tostring(rev))
            end
        end
    end)

    it("E. the label order: own codes by number, then the enemy's, then uncoded units, then husks", function()
        State.init()
        for _, id in ipairs({ "u_a", "u_b", "u_c", "u_d", "u_e" }) do
            card_unit(id, (id == "u_b" or id == "u_d") and "player2" or "player1", { 0, 1, 0 }, RAIDER)
        end
        State.husks = { husk_1 = { position = { 0, 1, 0 } } }
        local AV = fresh_av()
        AV.C.me = "player1"
        AV.codes.unit = { u_a = "M10", u_c = "M2", u_b = "E1", u_d = "E3" }
        local ids = { "husk_1", "u_e", "u_d", "u_b", "u_a", "u_c" }
        for _, rev in ipairs({ false, true }) do
            local got = under(rev, function()
                local l = {}
                for i, id in ipairs(ids) do
                    l[i] = id
                end
                table.sort(l, AV.model_before)
                return table.concat(l, ",")
            end)
            assert.are.equal("u_c,u_a,u_b,u_d,u_e,husk_1", got)
        end
    end)
end)

-- S178 fix round (review): the remaining sites and the cases the first round left without an example
describe("S178 order independence, the fix round", function()
    local saved = {}
    before_each(function()
        _tts_mock.snapshot()
        saved = {}
    end)
    after_each(function()
        _G.pairs = RAW_PAIRS
        for i = #saved, 1, -1 do
            local s = saved[i]
            s.t[s.k] = s.v
        end
        if State then
            State.pending_decision = nil
            State.current_activation = nil
            State.deploy_state = nil
            State.husks = {}
        end
        _tts_mock.restore()
    end)
    local function stub(t, k, v)
        saved[#saved + 1] = { t = t, k = k, v = t[k] }
        t[k] = v
    end

    local function base(round)
        State.init()
        State.round = round or 2
        State.current_phase = "action"
        State._legacy_effects = {}
        State.husks = {}
    end

    ---Under key order and reverse key order: f() must give one answer.
    local function same(f)
        local a = under(false, f)
        local b = under(true, f)
        assert.are.same(a, b)
        return a
    end

    ---The blockers' offset at which the charge's LoS gate passes while the lane is blocked (engine predicates).
    local function lane_offset(build)
        for k = 1, 60 do
            build(k * 0.05)
            local okd, dest, why = pcall(Movement.charge_door_landing, "X", "Y")
            if okd and dest == nil and tostring(why):find("could not draw straight line", 1, true) then
                return k * 0.05
            end
        end
        return nil
    end

    it("F1. AB.find_place takes the ring of the lowest-labelled unit first (ids sorting opposite to codes)", function()
        local got = same(function()
            base(2)
            card_unit("a_unit", "player1", { 10, 1, 10 }, RAIDER)
            card_unit("b_unit", "player1", { -10, 1, -10 }, RAIDER)
            State.deploy_state = { staged = { player1 = { { card_name = RAIDER } } } }
            local AV = fresh_av()
            AV.C.me = "player1"
            AV.codes.unit = { b_unit = "M2", a_unit = "M10" }
            AV.codes.n_own = 10
            AV.place_ok = function()
                return true
            end
            AV._find_memo = nil
            local at = AV.find_place("player1", 1, true)
            return { at[1] < 0, at[2] < 0 }
        end)
        -- M2 is b_unit, at (-10, -10)
        assert.are.same({ true, true }, got)
    end)

    it("F2. a hyphenated id is named whole and canonicalised", function()
        local NEAR, FAR = "deployed_dead-at-arms_4", "deployed_anush-vah_9"
        local function hb(dz)
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("Y", "player2", { 12, 1, 0 }, MAULER)
            card_unit(FAR, "player1", { 8, 1, dz }, RAIDER)
            card_unit(NEAR, "player1", { 4, 1, dz }, RAIDER)
            -- S246: a charge may sidestep inside its traced line; two more of X's units, clear of the
            -- straight lane, close the side away from the blockers (1.4" between rims, the base is 1.5")
            card_unit("Z_lo_near", "player1", { 4, 1, dz - 2.9 }, RAIDER)
            card_unit("Z_lo_far", "player1", { 8, 1, dz - 2.9 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            return AV
        end
        local dz = lane_offset(hb)
        assert(dz, "precondition: a lane blocked with the LoS gate passing")
        local raw = {}
        local got = same(function()
            local AV = hb(dz)
            local _, _, why = pcall(Movement.charge_door_landing, "X", "Y")
            raw[#raw + 1] = why
            return AV.canon_charge_why("X", "Y", why)
        end)
        assert.are_not.equal(raw[1], raw[2], "precondition: the engine names a different blocker per order")
        assert.truthy(got:find("(blocked by " .. NEAR .. ")", 1, true), got)
    end)

    it("F3. coded() numbers first-seen ids of equal length in id order", function()
        local got = same(function()
            base(2)
            card_unit("x_b", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("x_a", "player1", { 5, 1, 0 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            return AV.coded("x_b is in the way of x_a")
        end)
        assert.are.equal("M2 (" .. RAIDER .. ") is in the way of M1 (" .. RAIDER .. ")", got)
    end)

    it("F4. the carrier spot's nearest other-side unit: raw distances, ties by label", function()
        local function spot(e1, e2)
            return same(function()
                base(2)
                card_unit("C", "player1", { 0, 1, 0 }, RAIDER)
                card_unit("z_e", "player2", e1, RAIDER)
                card_unit("a_e", "player2", e2, RAIDER)
                local AV = fresh_av()
                AV.C.me = "player1"
                AV.codes.unit = { C = "M1", z_e = "E1", a_e = "E2" }
                AV.codes.n_opp = 2
                local r = AV.carrier_spot("C")
                return r.foe_nearest
            end)
        end
        -- a tie: E1 by label
        assert.are.same("E1", spot({ 6, 1, 0 }, { -6, 1, 0 }).id)
        -- no tie: the nearer one, as before, and only the printed fields
        local n = spot({ 7, 1, 0 }, { -6, 1, 0 })
        assert.are.equal("E2", n.id)
        assert.is_nil(n.d)
        assert.is_nil(n.uid)
        -- a near-tie the 0.1" rounding would hide (6.04 vs 6.02 rim): the raw nearer one
        local m = spot({ 6.04, 1, 0 }, { -6.02, 1, 0 })
        assert.are.equal("E2", m.id)
    end)

    it("F5. first_legal's kept reason names the chord's nearest blocker (AB.attack_spot)", function()
        local function bd()
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("Y", "player2", { 7.8, 1, 0 }, MAULER)
            card_unit("A_far", "player1", { 3.6, 1, 0 }, RAIDER)
            card_unit("B_near", "player1", { 1.8, 1, 0 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            for _, id in ipairs({ "X", "Y", "A_far", "B_near" }) do
                AV.code(id)
            end
            return AV
        end
        local function call(AV, spd)
            local u, e = State.units.X, State.units.Y
            local ru, re = Movement.base_radius_of(u), Movement.base_radius_of(e)
            local p, q = u.position, e.position
            return AV.attack_spot("X", "Y", "melee", 1, spd, p[1], p[3], q[1], q[3], ru, re)
        end
        -- (Y 7.8" off: every spot within reach of Y is past both blockers and no detour fits in the Raider's SPD 6)
        local spd = 9
        local hit0, why0 = call(bd(), spd)
        assert(not hit0 and tostring(why0):find("path blocked by", 1, true), "precondition: " .. tostring(why0))
        local got = same(function()
            local AV = bd()
            local _, why = call(AV, spd)
            return { why = tostring(why), near = AV.code("B_near") }
        end)
        assert.truthy(got.why:find("path blocked by " .. got.near .. " (", 1, true), got.why)
    end)

    it("F6. deploy reinforcement rings: units in label order (ids sorting opposite to codes)", function()
        local got = same(function()
            base(2)
            card_unit("a_unit", "player1", { 10, 1, 10 }, RAIDER)
            card_unit("b_unit", "player1", { -10, 1, -10 }, RAIDER)
            State.deploy_state = { staged = { player1 = { { card_name = RAIDER } } } }
            local d = { type = "deploy_place", player_key = "player1", context = {} }
            State.pending_decision = d
            local AV = fresh_av()
            AV.C.me = "player1"
            AV.codes.unit = { b_unit = "M2", a_unit = "M10" }
            AV.codes.n_own = 10
            AV.RING_LIST = 10
            AV.place_ok = function()
                return true
            end
            AV.bot_answers = function()
                return {}
            end
            AV.deploy_point_facts = function()
                return nil
            end
            AV.deploy_closes_in = function()
                return nil
            end
            AV.zone_points = function()
                return {}
            end
            stub(Bot, "deploy_points", function()
                return {}
            end)
            local rows = AV.options({ pk = "player1", kind = "decision", decision = d })
            local first, n = nil, 0
            for _, r in ipairs(rows or {}) do
                if r.kind == "place" then
                    n = n + 1
                    first = first or { r.x < 0, r.z < 0 }
                end
            end
            return { first = first, n = n }
        end)
        assert.are.equal(10, got.n)
        assert.are.same({ true, true }, got.first)
    end)

    it("F7. grant notes list the targets in label order (M2 before M10)", function()
        local function notes(order)
            return same(function()
                base(2)
                card_unit("a_unit", "player1", { 10, 1, 10 }, RAIDER)
                card_unit("b_unit", "player1", { -10, 1, -10 }, RAIDER)
                State.players.player1.hand = { "Adrenaline Rush" }
                local AV = fresh_av()
                AV.C.me = "player1"
                AV.codes.unit = { b_unit = "M2", a_unit = "M10" }
                AV.grant_use = function()
                    return nil, "a note"
                end
                stub(Spells, "can_play_spell", function()
                    return { valid = true }
                end)
                stub(Phases, "_get_valid_spell_targets", function()
                    return order
                end)
                local _, _, n = AV.grant_warnings("player1")
                return n and n["Adrenaline Rush"]
            end)
        end
        local want = "M2: a note; M10: a note"
        assert.are.equal(want, notes({ "a_unit", "b_unit" }))
        assert.are.equal(want, notes({ "b_unit", "a_unit" }))
    end)

    it("F8. the active unit's charge door refusal names the nearest lane blocker", function()
        local function bd(dz)
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("Y", "player2", { 12, 1, 0 }, MAULER)
            card_unit("A_far", "player1", { 8, 1, dz }, RAIDER)
            card_unit("B_near", "player1", { 4, 1, dz }, RAIDER)
            -- S246: a charge may sidestep inside its traced line; two more of X's units, clear of the
            -- straight lane, close the side away from the blockers (1.4" between rims, the base is 1.5")
            card_unit("Z_lo_near", "player1", { 4, 1, dz - 2.9 }, RAIDER)
            card_unit("Z_lo_far", "player1", { 8, 1, dz - 2.9 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            AV._rc = {}
            for _, id in ipairs({ "X", "Y", "A_far", "B_near" }) do
                AV.code(id)
            end
            return AV
        end
        local dz = lane_offset(bd)
        assert(dz, "precondition: a lane blocked with the LoS gate passing")
        local got = same(function()
            local AV = bd(dz)
            State.current_activation = { unit_id = "X", ap_remaining = 2, skill_usage = {}, granted_actions = {} }
            local c = AV.reach_ctx("X")
            local row = AV.reach_one("X", "Y", c, false, true)
            return { why = tostring(row.charge_why), near = AV.code("B_near") }
        end)
        assert.truthy(got.why:find("(blocked by " .. got.near .. " (", 1, true), got.why)
    end)

    it("F9. a husk nearer on the lane than the unit the engine named: the unit stays named", function()
        local got = same(function()
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("A", "player1", { 8, 1, 0 }, RAIDER)
            card_unit("B", "player1", { 10, 1, 0 }, RAIDER)
            State.husks = { husk_1 = { position = { 3, 1, 0 } } }
            local AV = fresh_av()
            AV.C.me = "player1"
            local text = 'path blocked by B -- no path within 8"'
            return AV.canon_lane_reason(text, State.units.X.position, { 12, 1, 0 }, 0.75, { X = true })
        end)
        assert.are.equal('path blocked by A -- no path within 8"', got)
    end)

    it("F10. the LoS tail lists a unit before a nearer husk", function()
        local got = same(function()
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("Y", "player2", { 14, 1, 0 }, MAULER)
            card_unit("A", "player1", { 10, 1, 0 }, RAIDER)
            State.husks = { husk_1 = { position = { 4, 1, 0 } } }
            local AV = fresh_av()
            AV.C.me = "player1"
            AV.code("A")
            return { tail = AV.los_blockers_tail("X", "Y"), a = AV.code("A") }
        end)
        local pa = got.tail:find(got.a .. " (", 1, true)
        local ph = got.tail:find("husk_1", 1, true)
        assert.truthy(pa and ph and pa < ph, got.tail)
    end)

    it("F11. a tie along the line goes by label (two blockers abreast)", function()
        local got = same(function()
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("Y", "player2", { 14, 1, 0 }, MAULER)
            card_unit("a_side", "player1", { 7, 1, 0.3 }, RAIDER)
            card_unit("b_side", "player1", { 7, 1, -0.3 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            AV.codes.unit = { b_side = "M2", a_side = "M10" }
            AV.codes.n_own = 10
            return AV.los_blockers_tail("X", "Y")
        end)
        local p2 = got:find("M2 (", 1, true)
        local p10 = got:find("M10 (", 1, true)
        assert.truthy(p2 and p10 and p2 < p10, got)
    end)

    it("F12. a tie along a lane goes by label (two blockers abreast in the lane)", function()
        local got = same(function()
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("a_side", "player1", { 6, 1, 0.3 }, RAIDER)
            card_unit("b_side", "player1", { 6, 1, -0.3 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            AV.codes.unit = { b_side = "M2", a_side = "M10" }
            AV.codes.n_own = 10
            local text = 'path blocked by a_side -- no path within 8"'
            return AV.canon_lane_reason(text, State.units.X.position, { 12, 1, 0 }, 0.75, { X = true })
        end)
        assert.are.equal('path blocked by b_side -- no path within 8"', got)
    end)

    it("F13. toward: the first refused point's reason (first_why) names the nearest blocker", function()
        local got = same(function()
            base(2)
            card_unit("X", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("A_far", "player1", { 3.2, 1, 0 }, RAIDER)
            card_unit("B_near", "player1", { 1.8, 1, 0 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            for _, id in ipairs({ "X", "A_far", "B_near" }) do
                AV.code(id)
            end
            -- every point refused with the far blocker named (the engine's first-in-pairs pick)
            AV.vm = function()
                return { valid = false, reason = 'path blocked by A_far -- no path within 6"' }
            end
            local res = AV.toward_straight("X", 20, 0)
            return { err = tostring(res.error), near = AV.code("B_near") }
        end)
        assert.truthy(got.err:find("no legal point toward it: path blocked by " .. got.near .. " (", 1, true), got.err)
    end)
end)
