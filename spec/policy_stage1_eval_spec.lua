-- Learned policy, stage 1: the Lua evaluator of an exported LightGBM model
-- (scripts/bot_match/policy.lua) and the harness seat that plays it.
--
-- The fixture (spec/fixtures/policy_fixture_*.lua) is a real 12-tree model
-- trained by scripts/policy/train.py on a recorded run, 300 real candidate
-- rows as the recorder hands them over, and LightGBM 4.7.0's own predictions
-- for them: the evaluator must reproduce LightGBM without Python.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local P = Game.Policy

local NAN = 0 / 0

---A one-split model on feature 1: left leaf -1, right leaf +1.
local function stump(threshold, missing, default_left)
    return P.prepare({
        features = { "f_a" },
        zero_default = {},
        trees = {
            {
                split = { 1 },
                threshold = { threshold },
                default_left = { default_left },
                missing = { missing },
                left = { 0 },
                right = { -1 },
                leaf = { -1, 1 },
            },
        },
    })
end

describe("learned policy stage 1: the model evaluator", function()
    it("reproduces LightGBM's predictions on 300 real candidate rows", function()
        local m = P.load("spec/fixtures/policy_fixture_model.lua")
        local rows = dofile("spec/fixtures/policy_fixture_rows.lua")
        local want = dofile("spec/fixtures/policy_fixture_expected.lua")
        assert.are.equal(300, #rows)
        assert.are.equal(#rows, #want)
        local worst, distinct = 0, {}
        for i, r in ipairs(rows) do
            local got = P.score(m, r.f, r.d)
            worst = math.max(worst, math.abs(got - want[i]))
            distinct[string.format("%.9f", want[i])] = true
        end
        assert.is_true(worst <= 1e-9, "max |Lua - LightGBM| = " .. worst)
        local n = 0
        for _ in pairs(distinct) do
            n = n + 1
        end
        assert.is_true(n > 20, "precondition: the rows reach many different leaves")
    end)

    it("splits like LightGBM: value <= threshold goes left", function()
        local m = stump(2.5, 0, true)
        assert.are.equal(-1, P.predict(m, { 2.5 }))
        assert.are.equal(-1, P.predict(m, { 2.0 }))
        assert.are.equal(1, P.predict(m, { 2.6 }))
    end)

    it("missing None: a NaN reads 0 (default_left ignored)", function()
        assert.are.equal(-1, P.predict(stump(0.5, 0, false), { NAN }))
        assert.are.equal(1, P.predict(stump(-0.5, 0, true), { NAN }))
    end)

    it("missing NaN: a NaN goes the default way, a 0 is compared", function()
        assert.are.equal(-1, P.predict(stump(-5, 2, true), { NAN }))
        assert.are.equal(1, P.predict(stump(5, 2, false), { NAN }))
        assert.are.equal(1, P.predict(stump(-5, 2, true), { 0 }))
    end)

    it("missing Zero: a 0 (or a NaN, read as 0) goes the default way, others are compared", function()
        assert.are.equal(1, P.predict(stump(5, 1, false), { 0 }))
        assert.are.equal(1, P.predict(stump(5, 1, false), { NAN }))
        assert.are.equal(-1, P.predict(stump(-5, 1, true), { 0 }))
        assert.are.equal(-1, P.predict(stump(5, 1, false), { 3 }))
    end)

    it("walks a deeper tree to the right leaf, sums trees, and reads a one-leaf tree", function()
        -- node 1: f_a <= 0 ? node 2 : leaf 3; node 2: f_b <= 1 ? leaf 1 : leaf 2
        local m = P.prepare({
            features = { "f_a", "f_b" },
            zero_default = {},
            trees = {
                {
                    split = { 1, 2 },
                    threshold = { 0, 1 },
                    default_left = { true, true },
                    missing = { 0, 0 },
                    left = { 2, 0 },
                    right = { -2, -1 },
                    leaf = { 10, 20, 30 },
                },
                { const = 0.5 },
            },
        })
        assert.are.equal(10.5, P.predict(m, { -1, 0 }))
        assert.are.equal(20.5, P.predict(m, { -1, 2 }))
        assert.are.equal(30.5, P.predict(m, { 1, 0 }))
    end)

    it("reads a candidate's features the way build_table reads the JSON", function()
        local m = P.prepare({
            features = { "f_zd", "f_plain", "d_role_king", "d_round", "f_flag" },
            zero_default = { "zd" },
            trees = {},
        })
        local x = P.vector(m, { flag = true }, {})
        assert.are.equal(0, x[1], "an absent zero-default feature is 0")
        assert.is_true(x[2] ~= x[2], "an absent ordinary feature is missing")
        assert.are.equal(0, x[3], "an absent role tag is 0")
        assert.is_true(x[4] ~= x[4], "an absent decision feature is missing")
        assert.are.equal(1, x[5])
        x = P.vector(m, { zd = 2, plain = 3 }, { round = 4, role_king = 1 })
        assert.are.same({ 2, 3, 1, 4 }, { x[1], x[2], x[3], x[4] })
    end)
end)

describe("learned policy stage 1: the policy seat", function()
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

    it("plays the top-scored candidate at each recorded decision, the rest by the bot", function()
        local rows = {}
        local model = P.load("spec/fixtures/policy_fixture_model.lua")
        local r = Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            policy = { player1 = model },
            record = {
                sink = function(row)
                    table.insert(rows, row)
                end,
                run = "spec",
                game = 1,
            },
        })
        assert.is_true(r.outcome == "win" or r.outcome == "capped", tostring(r.reason))
        assert.is_table(r.policy)
        assert.are.equal(0, r.policy.faults)
        local n, differ, played = 0, 0, 0
        for _, row in ipairs(rows) do
            if row.kind == "decision" then
                if row.seat == "player1" then
                    n = n + 1
                    assert.is_true(row.policy)
                    -- the pick is the top score
                    local best, at = -math.huge, 0
                    for _, c in ipairs(row.candidates) do
                        assert.is_number(c.policy_score)
                        if c.policy_score > best then
                            best, at = c.policy_score, c.i
                        end
                    end
                    assert.are.equal(at, row.policy_pick)
                    if row.policy_pick ~= row.bot_pick then
                        differ = differ + 1
                    end
                    if not row.post_refused then
                        assert.are.equal(row.policy_pick, row.chosen, "decision " .. row.n)
                        played = played + 1
                    end
                else
                    assert.is_nil(row.policy)
                    assert.is_nil(row.policy_pick)
                end
            end
        end
        assert.is_true(n >= 5, "policy decisions: " .. n)
        assert.are.equal(n, r.policy.decisions)
        assert.are.equal(differ, r.policy.differ)
        assert.is_true(played >= 1)
        assert.are.equal(differ, r.policy.overrides, "margin 0: every differing pick overrides")
    end)

    it("a margin keeps the bot's own pick unless the top score beats it by that much", function()
        local rows = {}
        local model = P.load("spec/fixtures/policy_fixture_model.lua")
        local r = Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            policy = { player1 = model },
            policy_margin = 1e9,
            -- S192: the old setup's board -- the fixture model was trained on it, and on the S192 setup's board it
            -- agrees with the bot at every round-1 decision of player1 (differ 0; 1 of 8 on this board), so the
            -- precondition below cannot hold there
            flags = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } },
            record = {
                sink = function(row)
                    table.insert(rows, row)
                end,
                run = "spec",
                game = 1,
            },
        })
        assert.is_table(r.policy)
        assert.is_true(r.policy.differ > 0, "precondition: the model disagrees somewhere")
        assert.are.equal(0, r.policy.overrides)
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" and not row.post_refused then
                assert.is_true(row.policy)
                assert.is_nil(row.policy_override)
                assert.are.equal(row.bot_pick, row.chosen, "decision " .. row.n)
            end
        end
    end)
end)
