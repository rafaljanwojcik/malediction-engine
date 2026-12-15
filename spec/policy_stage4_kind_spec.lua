-- Learned policy, iteration 4: the kind-model composite (policy.lua
-- composite_kind; scripts/policy/study4.py) and the per-AP pick rates.
--
-- The fixture (spec/fixtures/policy_kind/) is a small kind-model composite
-- trained by study4.py on real rows (batch_012 games, pilot games), with real
-- pilot and bot decisions -- three bot candidates are dead fallbacks -- and
-- LightGBM's raw scores through Python's reference composition.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local P = Game.Policy

local FIX = "spec/fixtures/policy_kind"

describe("learned policy: the kind-model composite", function()
    it("scores real pilot and bot decisions exactly as Python does, dead fallbacks unscored", function()
        local m = P.load(FIX)
        assert.is_true(m.composite_kind, "the directory loads as a kind-model composite")
        assert.are.equal(2, #m.heads)
        local worst, rows, dead = 0, 0, 0
        for _, name in ipairs({ "pilot", "bot" }) do
            local decs = dofile(FIX .. "/decisions_" .. name .. ".lua")
            local want = dofile(FIX .. "/expected_" .. name .. ".lua")
            assert.are.equal(#decs, #want)
            for i, dec in ipairs(decs) do
                assert.are.equal(dec.id, want[i].id)
                assert.are.equal(#dec.cands, want[i].n)
                local got = P.score_all(m, dec.cands, dec.d)
                for k = 1, want[i].n do
                    rows = rows + 1
                    local w = want[i].want[k]
                    if w == nil then
                        dead = dead + 1
                        assert.is_nil(got[k], dec.id .. " candidate " .. k)
                    else
                        assert.is_number(got[k], dec.id .. " candidate " .. k)
                        worst = math.max(worst, math.abs(got[k] - w))
                    end
                end
            end
        end
        assert.is_true(rows > 200, "precondition: many candidate rows")
        assert.is_true(dead >= 1, "precondition: dead fallbacks in the bot decisions")
        assert.is_true(worst <= 1e-6, "max |Lua - Python| = " .. worst)
    end)

    it("builds one row per live kind: its one-hot, the bot's kind, its count and its own head maximum", function()
        -- one head returning f.v; a kind model returning a sum that tells every input apart
        local head = P.prepare({ features = { "f_v" }, zero_default = {}, trees = {} })
        local km = P.prepare({
            features = { "f_k_is_move", "f_k_is_end", "f_k_is_other", "f_k_is_bot_kind", "f_k_n", "f_k_max_x" },
            zero_default = {},
            trees = {},
        })
        local m = {
            composite_kind = true,
            heads = { { label = "x", model = head } },
            kind_model = km,
            kinds = { "move", "end", "other" },
        }
        local cands = {
            { i = 1, kind = "move", label = "move", bot_rank = 3, f = { v = 5 } },
            { i = 2, kind = "move", label = "wide", bot_rank = nil, f = { v = 7 } },
            { i = 3, kind = "end", label = "end activation", bot_rank = 2, f = { v = 1 } },
            { i = 4, kind = "other", label = "first target", bot_rank = 1, f = { v = 100 } },
            { i = 5, kind = "other", label = "runefold Spec", bot_rank = 4, f = { v = 2 } },
        }
        local real = P.predict
        P.predict = function(mm, x)
            if mm == head then
                return x[1]
            end
            return 1000 * x[1] + 2000 * x[2] + 3000 * x[3] + 100 * x[4] + 10 * x[5] + x[6]
        end
        local ok, s = pcall(P.score_all, m, cands, {})
        P.predict = real
        assert.is_true(ok, tostring(s))
        -- move: 1000 + 2 candidates (20) + its own max 7; the bot's first live answer is the end (rank 2),
        -- not the dead fallback (rank 1): end 2000 + 100 + 10 + 1; other: the live runefold only, 3000 + 10 + 2
        assert.are.same({ 1027, 1027, 2111 }, { s[1], s[2], s[3] })
        assert.is_nil(s[4], "the dead fallback is not scored")
        assert.are.equal(3012, s[5])
    end)
end)

describe("learned policy: per-AP pick rates", function()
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

    it("count each decision's played kind under the AP at its menu", function()
        local rows = {}
        local r = Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 2,
            policy = { player1 = P.load(FIX) },
            policy_mode = "kind",
            record = {
                sink = function(row)
                    table.insert(rows, row)
                end,
                run = "spec",
                game = 1,
            },
        })
        assert.is_table(r.policy)
        assert.are.equal(0, r.policy.faults)
        local want = {}
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" then
                local play = nil
                for _, c in ipairs(row.candidates) do
                    if c.i == row.policy_play then
                        play = c
                    end
                end
                local ap = tonumber(row.ap) or 0
                local key = (ap >= 2) and "2" or ((ap >= 1) and "1" or "0")
                want[key] = want[key] or {}
                local k = play and play.kind or "none"
                want[key][k] = (want[key][k] or 0) + 1
            end
        end
        assert.is_true(next(want) ~= nil, "precondition: policy decisions")
        assert.are.same(want, r.policy.picks_by_ap)
        local n = 0
        for _, by in pairs(r.policy.picks_by_ap) do
            for _, c in pairs(by) do
                n = n + c
            end
        end
        assert.are.equal(r.policy.decisions, n)
    end)

    it("kind mode with an allow list plays only the listed transitions and counts the rest", function()
        -- the model's top is the longest move: every kind change is "<bot's kind>>move"
        local m = P.prepare({ features = { "f_move_len" }, zero_default = { "move_len" }, trees = {} })
        local function game(allow)
            local rows = {}
            local real = P.predict
            P.predict = function(mm, x)
                if mm == m then
                    return x[1]
                end
                return real(mm, x)
            end
            local ok, r = pcall(Game.play_one, {
                -- S246 (a charge may sidestep obstacles inside its traced line): seed 7's game no longer has both
                -- cases (an allowed override and a blocked one); seed 8's does
                seed = 8,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                -- S193: the old setup's board (as agent_bridge_view_spec.lua's OLD_SETUP); on the S192 setup's
                -- board the sub-cell path fallback shifts round 1 and the model changes the kind in one way only
                flags = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } },
                max_rounds = 2,
                policy = { player1 = m },
                policy_mode = "kind",
                policy_kind_allow = allow,
                record = {
                    sink = function(row)
                        table.insert(rows, row)
                    end,
                    run = "spec",
                    game = 1,
                },
            })
            P.predict = real
            assert(ok, tostring(r))
            return r, rows
        end
        local r0 = game(nil)
        local keys = {}
        for k, n in pairs(r0.policy.kind_changes) do
            table.insert(keys, { k = k, n = n })
        end
        table.sort(keys, function(a, b)
            return a.n > b.n
        end)
        assert.is_true(#keys >= 2, "precondition: the model changes the kind in two ways")
        local from, to = keys[1].k:match("^(.-)%->(.+)$")
        local allowed = from .. ">" .. to
        local r, rows = game({ allowed })
        assert.are.equal(0, r.policy.faults)
        local overrides, blocked = 0, 0
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" then
                local cs = {}
                for _, c in ipairs(row.candidates) do
                    cs[c.i] = c
                end
                local top, bot = cs[row.policy_pick], cs[row.bot_pick]
                if bot and top.kind ~= bot.kind then
                    local key = bot.kind .. ">" .. top.kind
                    if key == allowed then
                        overrides = overrides + 1
                        assert.is_true(row.policy_override, "decision " .. row.n)
                        assert.are.equal(top.kind, cs[row.policy_play].kind)
                    else
                        blocked = blocked + 1
                        assert.is_nil(row.policy_override, "decision " .. row.n)
                        assert.are.equal(row.bot_pick, row.policy_play)
                    end
                end
            end
        end
        assert.is_true(overrides > 0 and blocked > 0, "precondition: both cases occur")
        assert.are.equal(overrides, r.policy.overrides)
        local nb = 0
        for k, n in pairs(r.policy.blocked) do
            assert.are_not.equal(allowed, k)
            nb = nb + n
        end
        assert.are.equal(blocked, nb)
        assert.are.same({ [from .. "->" .. to] = overrides }, r.policy.kind_changes)
    end)
end)
