-- Learned policy, iteration 3 round: the recorder never builds the bot's
-- dead fallback answers, a pilot's unoffered no-move answer and a pilot move
-- at a menu without a movement candidate are kept, a composite model (heads,
-- then a ranker reading them) scores like Python through the seat's own
-- scoring path, and the policy modes (full / kind / spot).
--
-- The fixture (spec/fixtures/policy_composite/) is a small composite trained
-- by scripts/policy/composite.py on real rows (batch_012 games, pilot games),
-- with real decisions -- pilot and bot, one holding a dead fallback -- and
-- LightGBM's own scores for them through Python's reference composition.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local P = Game.Policy
local Rec = Game.Recorder

local FIX = "spec/fixtures/policy_composite"

local function at_menu(want)
    local r = Game.play_one({
        seed = 7,
        p1 = { seeker = "sigrith", level = "hard" },
        p2 = { seeker = "thundersteps", level = "hard" },
        max_rounds = 3,
        freeze = function()
            local d = State.pending_decision
            return d ~= nil and d.type == "action_choose_action" and (want == nil or want(d))
        end,
    })
    local d = State.pending_decision
    assert(d and d.type == "action_choose_action", "the game reached an action menu: " .. tostring(r.reason))
    State.bot_players = { player1 = true, player2 = true }
    return { kind = "decision", decision = d, pk = d.player_key }
end

local function played_game(extra)
    local rows = {}
    local o = {
        seed = 7,
        p1 = { seeker = "sigrith", level = "hard" },
        p2 = { seeker = "thundersteps", level = "hard" },
        max_rounds = 2,
        record = {
            sink = function(row)
                table.insert(rows, row)
            end,
            run = "spec",
            game = 1,
        },
    }
    for k, v in pairs(extra or {}) do
        o[k] = v
    end
    return Game.play_one(o), rows
end

describe("learned policy: composite models", function()
    it("score real pilot and bot decisions exactly as Python does, the dead fallback unscored", function()
        local m = P.load(FIX)
        assert.is_true(m.composite, "the directory loads as a composite")
        assert.are.equal(2, #m.heads)
        local worst, rows, dead = 0, 0, 0
        for _, name in ipairs({ "pilot", "bot" }) do
            local decs = dofile(FIX .. "/decisions_" .. name .. ".lua")
            local want = dofile(FIX .. "/expected_" .. name .. ".lua")
            assert.are.equal(#decs, #want)
            assert.is_true(#decs >= 10, "precondition: real decisions")
            for i, dec in ipairs(decs) do
                assert.are.equal(dec.id, want[i].id)
                assert.are.equal(#dec.cands, want[i].n)
                local got = P.score_all(m, dec.cands, dec.d)
                for k = 1, want[i].n do
                    local w = want[i].want[k]
                    rows = rows + 1
                    if w == nil then
                        dead = dead + 1
                        assert.is_nil(got[k], dec.id .. " candidate " .. k .. " is filtered out")
                        assert.is_true(P.is_dead(dec.cands[k]))
                    else
                        assert.is_number(got[k], dec.id .. " candidate " .. k)
                        worst = math.max(worst, math.abs(got[k] - w))
                    end
                end
            end
        end
        assert.is_true(rows > 200, "precondition: many candidate rows")
        assert.is_true(dead >= 1, "precondition: a decision holds a dead fallback")
        assert.is_true(worst <= 1e-6, "max |Lua - Python| = " .. worst)
    end)

    it("a head difference reads the bot's first answer and the decision maximum over LIVE candidates", function()
        -- a one-head composite; P.predict stubbed so the head returns f.v and the ranker its one input
        local function one_input(feature)
            return P.prepare({ features = { feature }, zero_default = {}, trees = {} })
        end
        local head = one_input("f_v")
        local cands = {
            { i = 1, kind = "move", label = "move", bot_rank = 3, f = { v = 5 } },
            { i = 2, kind = "end", label = "end activation", bot_rank = 2, f = { v = 1 } },
            { i = 3, kind = "other", label = "first target", bot_rank = 1, f = { v = 100 } },
        }
        local real = P.predict
        P.predict = function(_, x)
            return x[1]
        end
        local m = { composite = true, heads = { { label = "x", model = head } }, ranker = one_input("f_hb_x") }
        local ok, s = pcall(P.score_all, m, cands, {})
        m.ranker = one_input("f_hm_x")
        local ok2, s2 = pcall(P.score_all, m, cands, {})
        P.predict = real
        assert.is_true(ok, tostring(s))
        assert.is_true(ok2, tostring(s2))
        assert.is_nil(s[3], "the dead fallback is not scored")
        -- f_hb: against the live candidate of the lowest bot_rank (i = 2, v = 1), not the dead one
        assert.are.equal(4, s[1])
        assert.are.equal(0, s[2])
        -- f_hm: against the maximum over live candidates (5), not the dead one's 100
        assert.are.equal(0, s2[1])
        assert.are.equal(-4, s2[2])
    end)

    it("bot_first: the lowest bot_rank, then the lowest i, never a dead one", function()
        assert.are.equal(
            2,
            P.bot_first({
                { i = 1, kind = "move", bot_rank = nil },
                { i = 2, kind = "end", label = "end activation", bot_rank = 4 },
                { i = 3, kind = "other", label = "first target", bot_rank = 1 },
            })
        )
        assert.are.equal(
            1,
            P.bot_first({
                { i = 1, kind = "move", bot_rank = 2 },
                { i = 2, kind = "move", bot_rank = 2 },
            })
        )
    end)
end)

describe("learned policy: the recorder and the fallback answers", function()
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

    it("never builds a dead fallback as a candidate, and counts where it would have been one", function()
        -- seed 21, three rounds: 14 menus whose list held a fallback where it would have been a candidate
        local r, rows = played_game({ seed = 21, max_rounds = 3 })
        local dec, flagged = 0, 0
        for _, row in ipairs(rows) do
            if row.kind == "decision" then
                dec = dec + 1
                for _, c in ipairs(row.candidates) do
                    assert.is_false(
                        c.kind == "other" and Rec.DEAD_LABELS[c.label] == true,
                        "decision " .. row.n .. " holds " .. tostring(c.label)
                    )
                end
                -- at most one per menu: only its kind's first answer would have been a candidate
                assert.is_true(row.dead_dropped == nil or row.dead_dropped == 1, "decision " .. row.n)
                flagged = flagged + (row.dead_dropped or 0)
            end
        end
        assert.is_true(dec > 10, "precondition: decisions")
        assert.is_true(flagged > 0, "precondition: the bot's lists held a fallback at some menu")
        assert.are.equal(flagged, r.record.dead_dropped)
    end)

    it("an answer of a dead fallback plays no candidate", function()
        local item = at_menu()
        local real_act = Bot._act
        Bot._act = function() end
        local h = Rec.install({ emit = function() end })
        Bot.answers(item)
        local rec = h.pending[item.decision]
        h.stop()
        Bot._act = real_act
        assert.is_table(rec)
        -- a live candidate of the same no-move kind: the dead answer must still play none of it
        table.insert(rec.cands, { i = #rec.cands + 1, kind = "other", no_move = true, label = "runefold Spec" })
        local ans = { value = { target_id = "x" }, label = "first target" }
        assert.are.equal(0, h.chosen_index(rec, ans))
        assert.is_true(Rec.is_dead_answer(ans))
        assert.is_false(Rec.is_dead_answer({ value = { action = "spell" }, label = "first target" }))
        assert.is_false(Rec.is_dead_answer({ value = { action = "x" }, label = "runefold Twin Flames" }))
    end)
end)

describe("learned policy: the piloted seat's new rows", function()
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

    it("a no-move answer of a kind no candidate has is added as its own no-move candidate", function()
        local item = at_menu()
        local emitted = {}
        local real_act = Bot._act
        Bot._act = function() end
        local h = Rec.install({
            emit = function(r)
                table.insert(emitted, r)
            end,
            pilots = { [item.pk] = "spec-pilot" },
        })
        h.observe(item)
        local rec = h.pending[item.decision]
        assert.is_table(rec)
        local kinds = {}
        for _, c in ipairs(rec.cands) do
            kinds[c.kind] = true
        end
        local missing = nil
        for _, k in ipairs({ "skill", "spell", "attack" }) do
            if not kinds[k] then
                missing = k
                break
            end
        end
        assert.is_string(missing, "precondition: a no-move kind without a candidate")
        local n0 = #rec.cands
        local ans =
            { value = { action = missing, skill_name = "Spec Skill", card_name = "Spec" }, label = "pilot " .. missing }
        Bot._act(item, ans)
        h.stop()
        Bot._act = real_act
        local row = nil
        for _, r in ipairs(emitted) do
            if r.kind == "decision" then
                row = r
            end
        end
        assert.is_table(row, "the row is written")
        assert.is_nil(row.scope, "a menu with movement candidates is in the bot scope")
        assert.are.equal("added", row.pilot_match)
        assert.are.equal(n0 + 1, #row.candidates)
        local c = row.candidates[row.chosen]
        assert.is_table(c, "chosen is set")
        assert.are.equal("pilot", c.source)
        assert.are.equal(missing, c.kind)
        assert.is_true(c.no_move)
        assert.are.equal("no_move", c.group)
        assert.is_table(c.f)
        assert.is_number(c.f.ap_after)
    end)

    it("every action menu a pilot answers is a row; one without a movement candidate is scope pilot_all", function()
        -- a menu at 0 AP: no movement candidate (the recorder's scope drops it for a bot seat)
        local item = at_menu(function(d)
            local act = State.current_activation
            local ap = tonumber((d.context and d.context.ap) or (act and act.ap)) or 0
            return ap == 0
        end)
        local function one(answer, piloted)
            local emitted = {}
            local real_act = Bot._act
            Bot._act = function() end
            local h = Rec.install({
                emit = function(r)
                    table.insert(emitted, r)
                end,
                pilots = piloted and { [item.pk] = "spec-pilot" } or nil,
            })
            h.observe(item)
            local rec = h.pending[item.decision]
            if rec then
                Bot._act(item, answer)
            end
            h.stop()
            Bot._act = real_act
            local rows = {}
            for _, r in ipairs(emitted) do
                if r.kind == "decision" then
                    table.insert(rows, r)
                end
            end
            return rec, rows
        end
        local u =
            State.units[(item.decision.context and item.decision.context.unit_id) or State.current_activation.unit_id]
        local dest = { u.position[1] + Movement.to_tts(2), u.position[2], u.position[3] }
        local move = { value = { action = "move", destination = dest }, label = "pilot move" }
        -- a bot seat: no record at all
        local rec0 = one(move, false)
        assert.is_nil(rec0, "a bot seat keeps the recorder's scope")
        -- a pilot that ends: a row, scope pilot_all, the end candidate played
        local rec1, rows1 = one({ value = "end", label = "end activation" }, true)
        assert.is_table(rec1)
        assert.is_true(rec1.no_move_only)
        assert.are.equal(1, #rows1)
        assert.are.equal("pilot_all", rows1[1].scope)
        local ce = rows1[1].candidates[rows1[1].chosen]
        assert.is_table(ce, "chosen is set")
        assert.are.equal("end", ce.kind)
        -- a pilot that moves: the row, its own spot the candidate played
        local _, rows2 = one(move, true)
        assert.are.equal(1, #rows2)
        assert.are.equal("pilot_all", rows2[1].scope)
        local c = rows2[1].candidates[rows2[1].chosen]
        assert.are.equal("pilot", c.source)
        assert.are.equal("move", c.kind)
        assert.is_near(dest[1], c.x, 1e-6)
    end)
end)

describe("learned policy: the policy modes", function()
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

    local function by_i(row)
        local t = {}
        for _, c in ipairs(row.candidates) do
            t[c.i] = c
        end
        return t
    end

    local function check(mode)
        local model = P.load(FIX)
        local r, rows = played_game({ policy = { player1 = model }, policy_mode = mode })
        assert.is_table(r.policy)
        assert.are.equal(0, r.policy.faults)
        assert.are.equal(mode, r.policy.mode)
        local n, overrides, picks, changes = 0, 0, 0, 0
        for _, k in pairs(r.policy.picks) do
            picks = picks + k
        end
        for _, k in pairs(r.policy.kind_changes) do
            changes = changes + k
        end
        local my_changes = 0
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" then
                n = n + 1
                local cs = by_i(row)
                local top, bot, play = cs[row.policy_pick], cs[row.bot_pick], cs[row.policy_play]
                assert.is_table(top)
                if row.policy_override then
                    overrides = overrides + 1
                    assert.is_table(play)
                    assert.are_not.equal(row.bot_pick, row.policy_play)
                    if mode == "full" then
                        assert.are.equal(row.policy_pick, row.policy_play)
                    elseif mode == "spot" then
                        assert.are.equal(bot.kind, play.kind, "spot keeps the bot's kind")
                    else
                        assert.are.equal(top.kind, play.kind, "kind plays the argmax's kind")
                        if bot then
                            assert.are_not.equal(bot.kind, play.kind, "kind overrides only to change the kind")
                        end
                    end
                    if bot and play.kind ~= bot.kind then
                        my_changes = my_changes + 1
                    end
                    if not row.post_refused then
                        assert.are.equal(row.policy_play, row.chosen, "decision " .. row.n)
                    end
                else
                    assert.are.equal(row.bot_pick, row.policy_play)
                end
            end
        end
        assert.is_true(n >= 5, "policy decisions: " .. n)
        assert.are.equal(n, r.policy.decisions)
        assert.are.equal(overrides, r.policy.overrides)
        assert.are.equal(n, picks, "one pick per decision")
        assert.are.equal(my_changes, changes)
        return r, rows, overrides
    end

    it("full plays the argmax over every live candidate", function()
        local _, _, o = check("full")
        assert.is_true(o > 0, "precondition: the model overrides")
    end)

    it("spot keeps the bot's kind and picks among its candidates", function()
        local r = check("spot")
        assert.are.same({}, r.policy.kind_changes)
    end)

    it("kind plays the bot's own answer of the model's kind when it offered one", function()
        local r, rows, o = check("kind")
        assert.is_true(o > 0, "precondition: the model changes the kind somewhere")
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" and row.policy_override then
                local cs = by_i(row)
                local play = cs[row.policy_play]
                -- the bot offered an answer of that kind -> its own (an offered candidate)
                local offered = false
                for _, c in ipairs(row.candidates) do
                    if c.kind == play.kind and c.source == "offered" then
                        offered = true
                    end
                end
                if offered then
                    assert.are.equal("offered", play.source, "decision " .. row.n)
                end
            end
        end
        assert.is_true(next(r.policy.kind_changes) ~= nil)
    end)

    it("kind: the bot's own best answer of the model's kind, and no override when it is the bot's kind", function()
        -- the model scores a candidate by its move length: its top is the longest move
        local m = P.prepare({ features = { "f_move_len" }, zero_default = { "move_len" }, trees = {} })
        local real = P.predict
        P.predict = function(mm, x)
            if mm == m then
                return x[1]
            end
            return real(mm, x)
        end
        local ok, r, rows = pcall(played_game, { policy = { player1 = m }, policy_mode = "kind" })
        P.predict = real
        assert.is_true(ok, tostring(r))
        assert.are.equal(0, r.policy.faults)
        local same, changed = 0, 0
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" then
                local cs = by_i(row)
                local top, bot = cs[row.policy_pick], cs[row.bot_pick]
                if bot and top.kind == bot.kind then
                    same = same + 1
                    assert.are.equal(row.bot_pick, row.policy_play, "the bot's own kind: its own first answer")
                    assert.is_nil(row.policy_override)
                elseif bot and top.kind == "move" then
                    changed = changed + 1
                    -- the bot's best answer of that kind: the move of the lowest bot_rank
                    local best = nil
                    for _, c in ipairs(row.candidates) do
                        if c.kind == "move" and c.bot_rank and (best == nil or c.bot_rank < best.bot_rank) then
                            best = c
                        end
                    end
                    if best then
                        assert.are.equal(best.i, row.policy_play, "decision " .. row.n)
                    else
                        assert.are.equal(row.policy_pick, row.policy_play, "no offered move: the model's own")
                    end
                end
            end
        end
        assert.is_true(same > 0, "precondition: the top's kind is the bot's somewhere")
        assert.is_true(changed > 0, "precondition: the top is a move where the bot answered otherwise")
    end)

    it("refuses an unknown mode", function()
        assert.has_error(function()
            Rec.install({ emit = function() end, policy = { player1 = {} }, policy_lib = P, policy_mode = "nope" })
        end)
    end)
end)
