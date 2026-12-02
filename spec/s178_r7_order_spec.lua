-- S178 round 7: REVIEW7B F1 (ported from the reviewer's spec/zz_rev7b_order_spec.lua, red before the fix) and the K-B
-- sweep's fix (K-B1). The agent's text must not depend on `pairs` order. TTS (MoonSharp) iterates a table in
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

describe("REV7B / K-B the agent's text does not depend on pairs order", function()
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

    -- REVIEW 7B F1 (red = finding): the "NOT OFFERED" list of a Single Minded unit's gated charges (AB.cur.gated,
    -- lua/agent_view.lua:11018 builds the charge rows in pairs(chg) order and :11046-11056 copies the gated ones
    -- before the rows' sort at :11259) follows pairs order. Found by the chained game K1 (liena / sigrith seed 23,
    -- agent player1, mdet=rev) record 968 (decision 96, Uncaged Experiment).
    it("F1. a Single Minded unit's gated charges are listed in one order, in every pairs order", function()
        local out = {}
        for _, rev in ipairs({ false, true }) do
            out[#out + 1] = under(rev, function()
                State.init()
                State.round = 2
                State.current_phase = "action"
                State._legacy_effects = {}
                card_unit("X", "player1", { 0, 1, 0 }, "Uncaged Experiment")
                card_unit("Ya", "player2", { 5, 1, 0 }, RAIDER)
                card_unit("Yb", "player2", { -5, 1, 0 }, RAIDER)
                card_unit("Yc", "player2", { 0, 1, 5 }, RAIDER)
                Engagement.update()
                local AV = fresh_av()
                AV.C.me = "player1"
                AV._rc = {}
                for _, id in ipairs({ "X", "Ya", "Yb", "Yc" }) do
                    AV.code(id)
                end
                State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
                State.active_player = "player1"
                State.initiative = "player1"
                local res = Actions.begin_activation("X")
                assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
                Phases._prompt_action()
                local d = State.pending_decision
                assert(d and d.type == "action_choose_action", "fixture: X's menu")
                AV.rows({ pk = "player1", decision = d, kind = "decision" }, "local")
                local labels = {}
                for _, g in ipairs(AV.cur.gated or {}) do
                    labels[#labels + 1] = g.label
                end
                return table.concat(labels, "; ")
            end)
        end
        assert.truthy(out[1]:find("charge", 1, true), "fixture: the charges are gated: '" .. out[1] .. "'")
        assert.are.equal(out[1], out[2])
    end)
    -- K-B: the attack and charge rows code their targets in label order (AB.keys_in_model_order), so a target the view
    -- had not coded yet gets the same code in every pairs order (the F1 example codes every unit first)
    local function menu_labels(rev, positions, active_card)
        return under(rev, function()
            State.init()
            State.round = 2
            State.current_phase = "action"
            State._legacy_effects = {}
            card_unit("X", "player1", { 0, 1, 0 }, active_card)
            for id, pos in pairs(positions) do
                card_unit(id, "player2", pos, RAIDER)
            end
            Engagement.update()
            local AV = fresh_av()
            AV.C.me = "player1"
            AV._rc = {}
            AV.code("X")
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.active_player = "player1"
            State.initiative = "player1"
            local res = Actions.begin_activation("X")
            assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
            Phases._prompt_action()
            local d = State.pending_decision
            local rows = AV.rows({ pk = "player1", decision = d, kind = "decision" }, "local")
            local out = {}
            for _, o in ipairs(rows or {}) do
                if o.kind == "attack" or o.kind == "charge" then
                    out[#out + 1] = tostring(o.label) .. "=" .. tostring(o.send and o.send.target_id)
                end
            end
            for _, g in ipairs(AV.cur.gated or {}) do
                out[#out + 1] = "gated " .. g.label
            end
            return table.concat(out, "; ")
        end)
    end

    it("K-B2. uncoded charge targets are coded in one order in every pairs order", function()
        local pos = { Ya = { 5, 1, 0 }, Yb = { -5, 1, 0 }, Yc = { 0, 1, 5 } }
        local a, b = menu_labels(false, pos, "Uncaged Experiment"), menu_labels(true, pos, "Uncaged Experiment")
        assert.truthy(a:find("charge", 1, true), "fixture: charges listed: " .. a)
        assert.are.equal(a, b)
    end)

    it("K-B3. uncoded attack targets are coded in one order in every pairs order", function()
        local pos = { Ya = { 1.2, 1, 0 }, Yb = { -1.2, 1, 0 }, Yc = { 0, 1, 1.2 } }
        local a, b = menu_labels(false, pos, RAIDER), menu_labels(true, pos, RAIDER)
        assert.truthy(a:find("attack", 1, true), "fixture: attacks listed: " .. a)
        assert.are.equal(a, b)
    end)

    it("K-B4. the gated list is in the rows' own order whatever order the bot listed its charges in", function()
        local out = {}
        for _, rev in ipairs({ false, true }) do
            State.init()
            State.round = 2
            State.current_phase = "action"
            State._legacy_effects = {}
            card_unit("X", "player1", { 0, 1, 0 }, "Uncaged Experiment")
            card_unit("Ya", "player2", { 5, 1, 0 }, RAIDER)
            card_unit("Yb", "player2", { -5, 1, 0 }, RAIDER)
            Engagement.update()
            local AV = fresh_av()
            AV.C.me = "player1"
            AV._rc = {}
            for _, id in ipairs({ "X", "Ya", "Yb" }) do
                AV.code(id)
            end
            State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
            State.active_player = "player1"
            State.initiative = "player1"
            assert(Actions.begin_activation("X").valid)
            Phases._prompt_action()
            local d = State.pending_decision
            local rows = {
                { label = "charge E1", value = { action = "charge", target_id = "Ya", destination = { 4, 1.1, 0 } } },
                { label = "charge E2", value = { action = "charge", target_id = "Yb", destination = { -4, 1.1, 0 } } },
            }
            if rev then
                rows = { rows[2], rows[1] }
            end
            local real = AV.bot_answers
            AV.bot_answers = function()
                return rows
            end
            local okr, err = pcall(AV.rows, { pk = "player1", decision = d, kind = "decision" }, "local")
            AV.bot_answers = real
            assert(okr, err)
            local labels = {}
            for _, g in ipairs(AV.cur.gated or {}) do
                labels[#labels + 1] = g.label
            end
            out[#out + 1] = table.concat(labels, "; ")
        end
        assert.truthy(out[1]:find("charge E1", 1, true), "fixture: the bot's charges are gated: '" .. out[1] .. "'")
        assert.are.equal(out[1], out[2])
    end)

    -- K-B sweep: Dreadful Command's ally row lists the enemies of the engine's granted-attack list
    -- (Phases._get_granted_attack_targets, built over pairs(State.units)): one text for every order the engine gives.
    it("K-B1. a Dreadful Command ally row lists its attack targets in one order whatever the engine's order", function()
        local out = {}
        for _, rev in ipairs({ false, true }) do
            State.init()
            State.round = 2
            State.current_phase = "action"
            State._legacy_effects = {}
            card_unit("A", "player1", { 0, 1, 0 }, RAIDER)
            card_unit("Ya", "player2", { 2, 1, 0 }, RAIDER)
            card_unit("Yb", "player2", { -2, 1, 0 }, RAIDER)
            card_unit("Yc", "player2", { 0, 1, 2 }, RAIDER)
            local AV = fresh_av()
            AV.C.me = "player1"
            AV._rc = {}
            for _, id in ipairs({ "A", "Ya", "Yb", "Yc" }) do
                AV.code(id)
            end
            local tl = {
                { unit_id = "Ya", attack_type = "melee" },
                { unit_id = "Yb", attack_type = "melee" },
                { unit_id = "Yc", attack_type = "melee" },
            }
            if rev then
                tl = { tl[3], tl[2], tl[1] }
            end
            local real_g, real_b = Phases._get_granted_attack_targets, AV.bot_answers
            Phases._get_granted_attack_targets = function()
                return tl
            end
            AV.bot_answers = function()
                return { { label = "ally A", value = { ally_id = "A" } } }
            end
            local d = { type = "dreadful_command", player_key = "player1", context = {} }
            local okr, rows = pcall(AV.options, { pk = "player1", decision = d, kind = "decision" })
            Phases._get_granted_attack_targets, AV.bot_answers = real_g, real_b
            assert(okr, rows)
            local labels = {}
            for _, o in ipairs(rows) do
                labels[#labels + 1] = tostring(o.label)
            end
            out[#out + 1] = table.concat(labels, " | ")
        end
        assert.truthy(out[1]:find("attack now: E1", 1, true), "fixture: the ally row lists its targets: " .. out[1])
        assert.are.equal(out[1], out[2])
    end)
end)
