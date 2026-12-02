-- Learned policy: the intent seat (scripts/bot_match/intent.lua, recorder.lua apply_intent). The inputs
-- follow scripts/policy/intent_features.py's grammar (parity on real recorded menus: the tiny fixture
-- spec/fixtures/policy_intent written by `intent_features.py --tiny-fixture`); the executor restricts a
-- menu to the bot's answers consistent with the intent and lets the bot's order choose.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local I = Game.Intent
local P = Game.Policy
local V = Game.Value
local FIX = "spec/fixtures/policy_intent"
local TAGS = I.load_tags(".")

local function close(a, b)
    if a ~= a or b ~= b then
        return a ~= a and b ~= b
    end
    return math.abs(a - b) <= 1e-9 * math.max(1, math.abs(a), math.abs(b))
end

local function write(dir, name, text)
    local f = assert(io.open(dir .. "/" .. name, "w"))
    f:write(text)
    f:close()
end

describe("learned policy: the intent seat's inputs", function()
    it("knows the grammar and refuses any other name", function()
        I.check_names({
            "d_ap",
            "d_role_king",
            "v_mastery_diff",
            "kmax_move__husk_rim",
            "kmin_charge__loe_enemies",
            "kn_attack",
            "has_spell",
            "hand_attack_buff",
            "hand_affordable_heal",
            "rnd_own_done",
            "rnd_opp_done",
            "rnd_own_left",
            "rnd_round",
        }, TAGS, V)
        for _, bad in ipairs({
            "f_threat_now_n",
            "d_bogus",
            "v_bogus",
            "kmax_fly__husk_rim",
            "kmax_move__bogus",
            "kmax_move_husk_rim",
            "kn_fly",
            "has_",
            "hand_bogus",
            "hand_affordable_bogus",
            "rnd_own",
            "threat_now_n",
        }) do
            assert.has_error(function()
                I.check_names({ bad }, TAGS, V)
            end, nil, bad)
        end
    end)

    it(
        "loads the fixture model and refuses a meta.json outside the grammar or a class count it does not have",
        function()
            local m = I.load(FIX, P, V, TAGS)
            assert.is_true(m.K >= 2)
            assert.are.equal(m.K, #m.classes)
            local tmp = os.tmpname()
            os.remove(tmp)
            local is_win = package.config:sub(1, 1) == "\\"
            local dir = (os.getenv("TEMP") or os.getenv("TMPDIR") or "/tmp"):gsub("\\", "/")
                .. "/intent_spec_"
                .. tostring(math.floor(os.clock() * 1e6))
            if is_win then
                os.execute('mkdir "' .. dir:gsub("/", "\\") .. '" 2>nul')
            else
                os.execute('mkdir -p "' .. dir .. '" 2>/dev/null')
            end
            local model = assert(io.open(FIX .. "/model.lua")):read("a")
            local meta = assert(io.open(FIX .. "/meta.json")):read("a")
            write(dir, "model.lua", model)
            write(dir, "meta.json", (meta:gsub('"d_ap"', '"d_bogus"', 1)))
            assert.has_error(function()
                I.load(dir, P, V, TAGS)
            end)
            write(dir, "meta.json", (meta:gsub('"hold",?', "", 1)))
            assert.has_error(function()
                I.load(dir, P, V, TAGS)
            end)
            write(dir, "meta.json", (meta:gsub('"classes"', '"num_class": 3, "classes"', 1)))
            assert.has_error(function()
                I.load(dir, P, V, TAGS)
            end)
            if is_win then
                os.execute('rmdir /s /q "' .. dir:gsub("/", "\\") .. '" 2>nul')
            else
                os.execute('rm -rf "' .. dir .. '"')
            end
        end
    )

    it("computes every input exactly as Python does on real recorded menus, and the same probabilities", function()
        local model = I.load(FIX, P, V, TAGS)
        local menus = dofile(FIX .. "/menus.lua")
        assert.is_true(#menus >= 5)
        for k, row in ipairs(menus) do
            local zero = {}
            for _, z in ipairs(row.zero_default) do
                zero[z] = true
            end
            local f = I.inputs(row.menu, row.ctx, TAGS, zero, V)
            local nan = {}
            for _, n in ipairs(row.want_nan) do
                nan[n] = true
                assert.is_true(f[n] ~= f[n], "menu " .. k .. " " .. n .. " is missing (NaN)")
            end
            local n_want = 0
            for name, want in pairs(row.want) do
                n_want = n_want + 1
                assert.is_true(
                    close(f[name], want),
                    "menu " .. k .. " " .. name .. ": " .. tostring(f[name]) .. " vs " .. tostring(want)
                )
            end
            for name in pairs(f) do
                assert.is_true(
                    row.want[name] ~= nil or nan[name] == true,
                    "menu " .. k .. ": " .. name .. " is not Python's"
                )
            end
            assert.is_true(n_want > 150 and n_want + #row.want_nan > 900, n_want .. " + " .. #row.want_nan)
            local p = I.probs(model, f, P)
            for c = 1, model.K do
                assert.is_true(close(p[c], row.want_probs[c]), "menu " .. k .. " class " .. c)
            end
        end
    end)

    it(
        "reads a missing candidate feature as 0 only when it is zero-default, and a kind with none as missing",
        function()
            local menu = {
                seat = "player1",
                unit = "u1",
                round = 2,
                dfeat = { ap = 2, role_king = true },
                candidates = {
                    { kind = "move", f = { husk_rim = 3, own_within3 = 2 } },
                    { kind = "move", f = { husk_rim = 1 } },
                    { kind = "end", f = {} },
                },
                position = { units = {}, husks = {}, players = { player1 = { hand = {}, echo = 0 } } },
            }
            local f = I.inputs(
                menu,
                { claims = { own = 0, opp = 0 }, own_done = 0, opp_done = 0 },
                TAGS,
                { own_within3 = true },
                V
            )
            assert.are.equal(3, f.kmax_move__husk_rim)
            assert.are.equal(1, f.kmin_move__husk_rim)
            assert.are.equal(2, f.kmax_move__own_within3)
            assert.are.equal(0, f.kmin_move__own_within3)
            assert.is_true(f.kmax_end__husk_rim ~= f.kmax_end__husk_rim)
            assert.are.equal(0, f.kmax_end__own_within3)
            assert.is_true(f.kmax_attack__own_within3 ~= f.kmax_attack__own_within3)
            assert.are.equal(2, f.kn_move)
            assert.are.equal(0, f.kn_attack)
            assert.are.equal(1, f.has_end)
            assert.are.equal(1, f.d_role_king)
            assert.is_true(f.d_hp ~= f.d_hp)
            -- own activations left: own, placed, living, refreshed, never the active unit (even when it reads
            -- refreshed: the definition, not the engine's exhaust-at-start, keeps it out)
            menu.position.units = {
                { id = "u1", owner = "player1", placed = true, hp = 5, exhausted = false },
                { id = "u2", owner = "player1", placed = true, hp = 5, exhausted = false },
                { id = "u3", owner = "player1", placed = true, hp = 5, exhausted = true },
                { id = "u4", owner = "player1", placed = false, hp = 5, exhausted = false },
                { id = "u5", owner = "player1", placed = true, hp = 0, exhausted = false },
                { id = "e1", owner = "player2", placed = true, hp = 5, exhausted = false },
            }
            f = I.inputs(menu, { claims = { own = 0, opp = 0 }, own_done = 2, opp_done = 3 }, TAGS, {}, V)
            assert.are.equal(1, f.rnd_own_left)
            assert.are.equal(2, f.rnd_own_done)
            assert.are.equal(3, f.rnd_opp_done)
            assert.are.equal(2, f.rnd_round)
        end
    )
end)

describe("learned policy: the intent model's evaluation", function()
    it("reads an absent role tag as 0 (as study13 trains it), any other absent input as missing", function()
        -- class 1: one split on the input (missing -> right, leaf 5; <= 0.5 -> left, leaf 1); class 2: 0
        local function model(name)
            return {
                K = 2,
                m = P.prepare({
                    features = { name },
                    trees = {
                        {
                            split = { 1 },
                            threshold = { 0.5 },
                            default_left = { false },
                            missing = { 2 },
                            left = { 0 },
                            right = { -1 },
                            leaf = { 1, 5 },
                        },
                        { const = 0 },
                    },
                }),
            }
        end
        local p = I.probs(model("d_role_king"), {}, P)
        assert.is_true(close(p[1], math.exp(1) / (math.exp(1) + 1)))
        p = I.probs(model("d_hp"), {}, P)
        assert.is_true(close(p[1], math.exp(5) / (math.exp(5) + 1)))
    end)
end)

describe("learned policy: the intent executor", function()
    local units = {
        { id = "me", owner = "player1", x = 0, z = 0, hp = 10, max_hp = 10 },
        { id = "e1", owner = "player2", x = 2, z = 0, hp = 9, max_hp = 10, card = "Knight of Astaris" },
        { id = "e2", owner = "player2", x = 0, z = 2, hp = 4, max_hp = 10, card = "Primal Totem" },
        { id = "e3", owner = "player2", x = 3, z = 3, hp = 12, max_hp = 18, seeker = true },
    }
    local A = {
        m_fwd = { label = "move", value = { action = "move", destination = { 1, 1, 1 } } },
        m_back = { label = "move", value = { action = "move", destination = { -3, 1, -3 } } },
        m_shot = { label = "move", value = { action = "move", destination = { -1, 1, 0 } } },
        m_cont = { label = "move", value = { action = "move", destination = { 2, 1, 1 } } },
        a1 = { label = "attack e1", value = { action = "attack", target_id = "e1", attack_type = "melee" } },
        a2 = { label = "attack e2", value = { action = "attack", target_id = "e2", attack_type = "ranged" } },
        a3 = { label = "attack e3", value = { action = "attack", target_id = "e3", attack_type = "melee" } },
        boost = { label = "cast Adrenaline Rush", value = { action = "spell", card_name = "Adrenaline Rush" } },
        stop = { label = "end activation", value = "end" },
    }
    local F = {
        [A.m_fwd] = { enemy_nearest_rim = 0, own_nearest_rim = 6, targets_shot = 0, enemy_contact = 1 },
        [A.m_back] = { enemy_nearest_rim = 6, own_nearest_rim = 1, own_within3 = 1, threat_now_n = 0 },
        [A.m_shot] = { enemy_nearest_rim = 3, own_nearest_rim = 4, targets_shot = 2 },
        -- a shot from contact: not a kite
        [A.m_cont] = { enemy_nearest_rim = 3, own_nearest_rim = 4, targets_shot = 2, enemy_contact = 1 },
    }
    local S = { enemy_nearest_rim = 2, own_nearest_rim = 4, threat_now_n = 2 }
    local function run(intent, list, st)
        return I.consistent(intent, {
            list = list,
            feat = function(a)
                return F[a]
            end,
            S = S,
            st = st or {},
            pos = { units = units },
            seat = "player1",
            unit = "me",
            dfeat = { engaged_now = 0 },
            tags = TAGS,
        })
    end
    local all = { A.m_fwd, A.a1, A.m_back, A.a3, A.a2, A.m_shot, A.boost, A.stop }

    it("hold: only the end", function()
        assert.are.same({ A.stop }, run("hold", all))
    end)

    it("attack_weakest: the lowest-health target in reach; attack_valuable: the Seeker", function()
        assert.are.same({ A.a2 }, run("attack_weakest", all))
        assert.are.same({ A.a3 }, run("attack_valuable", all))
        assert.are.same({ A.a1, A.a3, A.a2 }, run("attack_plain", all))
        assert.is_nil(run("attack_plain", all, { attacked = true }))
    end)

    it("kite: a move that keeps a shot and no contact, then the ranged shot", function()
        assert.are.same({ A.m_shot }, run("kite", all))
        assert.are.same({ A.m_shot }, run("kite", { A.m_cont, A.m_shot, A.stop }))
        assert.are.same({ A.a2 }, run("kite", all, { moved = true }))
    end)

    it("retreat / regroup / advance read the thresholds against the stay spot, in the bot's order", function()
        -- m_shot gains 1" only (under 1.5)
        assert.are.same({ A.m_back }, run("retreat", all))
        assert.are.same({ A.m_back }, run("regroup", all))
        assert.are.same({}, run("advance", { A.m_back, A.m_shot, A.stop }))
        assert.are.same({ A.m_fwd }, run("advance", all))
        -- once moved, anything that does not relocate the unit keeps the intent too
        assert.are.same({ A.m_fwd, A.a1, A.a3, A.a2, A.boost, A.stop }, run("advance", all, { moved = true }))
    end)

    it("boosted_attack: the boost play first, then the attack; other leaves the bot alone", function()
        assert.are.same({ A.boost }, run("boosted_attack", all))
        assert.are.same({ A.a1, A.a3, A.a2 }, run("boosted_attack", all, { played = true }))
        assert.are.same({}, run("boosted_attack", { A.m_fwd, A.stop }))
        assert.is_nil(run("other", all))
        assert.are.same({}, run("support_ally", all))
    end)
end)

describe("learned policy: the intent seat in a game", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
    end)

    local function game(cfg, rounds, seed)
        local rows = {}
        local r = Game.play_one({
            seed = seed or 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = rounds or 3,
            deadline_s = 1e9,
            intent = { player1 = cfg },
            record = {
                sink = function(row)
                    rows[#rows + 1] = row
                end,
                run = "spec",
                game = 1,
            },
        })
        return r, rows
    end

    it("plan: one prediction per activation, overrides only to a consistent answer, the counters add up", function()
        -- a game with an activation whose first menu has no movement candidate (the bot memories a process
        -- carries make the seed that shows one vary)
        local r, rows
        for _, seed in ipairs({ 7, 3, 11, 5, 9, 13, 17, 19 }) do
            _tts_mock.restore()
            _tts_mock.snapshot()
            r, rows = game({ dir = FIX, debug = true }, 4, seed)
            if r.intent.waited >= 1 then
                break
            end
        end
        local s = r.intent
        assert.is_true(s.waited >= 1, "precondition: an activation whose first menu has no movement candidate")
        -- the prediction is made at the activation's first menu with a movement candidate (the training
        -- rows' menu): never at a menu without one, and once per activation
        local predicted_at = {}
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" then
                if row.scope == "pilot_all" then
                    assert.is_nil(row.intent_debug, "decision " .. row.n .. " has no movement candidate")
                end
                if row.intent_debug then
                    assert.is_nil(predicted_at[row.act], "one prediction per activation")
                    predicted_at[row.act] = row.n
                    assert.is_table(row.intent_debug.f)
                end
            end
        end
        local n_pred = 0
        for _ in pairs(predicted_at) do
            n_pred = n_pred + 1
        end
        assert.are.equal(s.activations, n_pred)
        assert.are.equal(0, s.faults)
        assert.is_true(s.activations >= 8)
        local n = 0
        for _, c in pairs(s.predicted) do
            n = n + c
        end
        assert.are.equal(s.activations, n)
        local cons, constrained = 0, 0
        for _, c in pairs(s.consistent) do
            cons = cons + c
        end
        for _, c in pairs(s.constrained) do
            constrained = constrained + c
        end
        assert.are.equal(constrained, cons + s.fallbacks)
        assert.is_true(s.overrides >= 1, "precondition: an override")
        local seen = 0
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" then
                -- (a menu before the activation's first one with a movement candidate has no intent yet)
                assert.is_true(type(row.intent) == "string" or row.scope == "pilot_all", "decision " .. row.n)
                if row.intent_override then
                    seen = seen + 1
                    -- an override plays something other than the bot's own first answer
                    local first = nil
                    for _, c in ipairs(row.candidates) do
                        if c.bot_rank and (first == nil or c.bot_rank < first.bot_rank) then
                            first = c
                        end
                    end
                    assert.is_true(
                        first == nil or row.chosen ~= first.i or row.post_delivered ~= first.label,
                        "decision " .. row.n .. " override is the bot's own first answer"
                    )
                    if row.intent == "hold" then
                        assert.are.equal("end activation", row.post_delivered)
                    end
                end
            end
            if row.kind == "decision" and row.seat == "player2" then
                assert.is_nil(row.intent)
            end
        end
        assert.is_true(seen >= 1)
        -- the executor's state: a menu after a move in the same activation reads moved
        local after_move = 0
        local last = {}
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" then
                local prev = last[row.act]
                if prev and prev.post_landed_x ~= nil and not prev.post_landed_charge then
                    assert.is_true(row.intent_moved == true, "decision " .. row.n .. " follows a move")
                    after_move = after_move + 1
                end
                if not (prev and prev.intent_moved) and (prev == nil or prev.post_landed_x == nil) then
                    assert.is_nil(row.intent_moved, "decision " .. row.n .. " before any move")
                end
                last[row.act] = row
            end
        end
        assert.is_true(after_move >= 1, "precondition: a menu after a move")
    end)

    it("replan predicts at every menu; allow and min_p leave the bot alone", function()
        local r = game({ dir = FIX, mode = "replan" }, 2)
        local n = 0
        for _, c in pairs(r.intent.predicted) do
            n = n + c
        end
        assert.are.equal(r.intent.menus, n)
        assert.is_true(r.intent.menus > r.intent.activations)
        local r2 = game({ dir = FIX, min_p = 1.01 }, 2)
        assert.are.equal(r2.intent.activations, r2.intent.below_p)
        assert.are.equal(0, r2.intent.overrides)
        local r3 = game({ dir = FIX, allow = { "hold" } }, 2)
        local hold = r3.intent.predicted.hold or 0
        assert.are.equal(r3.intent.activations - hold, r3.intent.not_allowed)
        for k in pairs(r3.intent.constrained) do
            assert.are.equal("hold", k)
        end
    end)
end)
