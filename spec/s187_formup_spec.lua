-- S187: the Normal bot (level key `hard`) ran from a grouped enemy, got cornered and was slaughtered one by
-- one (owner, pilot02 live game 2026-11-29). Boards: spec/fixtures/s187_boards.lua (reduced, written by hand
-- from that game; both hands invented: sizes only). Loader and player: spec/helpers/s187_board.lua.
--
--   formup            form at each unit's own strike distance; "stage" no longer parks; 2+ real strikers on
--                     one enemy go together when expected damage dealt >= expected damage taken (split model)
--   deadline          a group formed a whole round ago with no go goes in on the best target it can strike
--   price_of_waiting  behind and needing kills: an own unit's +100 counts B x (1 - L); a charge buys back
--                     L x B x (cost x E[dealt] / hp) / need
--   bid_keep_unit     a unit card payable this round is not bid for initiative
-- Every key is run off (the old decision) and on; the other S187 keys are switched off where a case isolates one.

local L = dofile("spec/helpers/s187_board.lua")
local X = L.FX.ids
local PK = "player1"

local ALL = { "formup", "deadline", "price_of_waiting", "bid_keep_unit" }
local function only(...)
    local keep = {}
    for _, k in ipairs({ ... }) do
        keep[k] = true
    end
    local off = {}
    for _, k in ipairs(ALL) do
        if not keep[k] then
            off[#off + 1] = k
        end
    end
    return off
end
local function scope(fn)
    return Bot._H.scope(fn)
end

---The first action chosen on the active unit's first menu.
local function first_action(res)
    for _, c in ipairs(res.chosen) do
        if c.type == "action_choose_action" then
            return tostring(c.label)
        end
    end
    return "none"
end

-- The R7 Thundersteps pair: the Cabra Mauler refreshed (it can still act) and Sigrith out of the board, so two
-- Red units have a door landing on the lone Revenant and the trade is even or better.
local PAIR = { exhausted = { [X.CABRA15] = false }, drop = { [X.SIG6] = true } }
local function with(base, extra)
    local o = {}
    for k, v in pairs(base) do
        o[k] = v
    end
    for k, v in pairs(extra or {}) do
        o[k] = v
    end
    return o
end

describe("S187 keys", function()
    after_each(function()
        L.teardown()
    end)

    it("are hard-only, on by default, and listed", function()
        assert.are.same(ALL, Bot.S187_KEYS)
        L.board("R7_thundersteps", {})
        for _, k in ipairs(ALL) do
            assert.is_true(Bot.tuned(PK, k), k)
        end
        Bot.set_level(PK, "normal")
        for _, k in ipairs(ALL) do
            assert.is_false(Bot.tuned(PK, k), k .. " at level normal")
        end
        Bot.set_level(PK, "easy")
        for _, k in ipairs(ALL) do
            assert.is_false(Bot.tuned(PK, k), k .. " at Easy")
        end
    end)
end)

describe("S187 price_of_waiting", function()
    after_each(function()
        L.teardown()
    end)

    it("R7 Thundersteps: the charge on the lone exhausted Revenant is taken (key on)", function()
        local b = L.board("R7_thundersteps", { off = only("price_of_waiting") })
        local res = L.play(b.active)
        assert.are.equal("charge " .. X.REV14, first_action(res))
        assert.is_true(res.strike)
    end)

    it("R7 Thundersteps, key off: the old decision (it walks away, no strike)", function()
        local b = L.board("R7_thundersteps", { off = ALL })
        local res = L.play(b.active)
        assert.is_false(res.strike)
        assert.is_true(res.d1 > res.d0 + 1)
    end)

    it("the formula on R7: value 48.5 (bonus 100 x (1 - 0.75)), buyback 12.11, gain 13.75 > risk 13.09", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting") })
        scope(function()
            local PP = Bot._PP
            assert.is_true(PP.s187_need_kills(PK))
            assert.is_near(0.75, PP.s187_waiting_loss(PK), 1e-9)
            -- (S187 fix round, review MAJOR-1: only the commit / S177 readers weigh it -- `weigh`; the plain
            -- value, every other reader's, keeps the +100)
            assert.is_near(48.5, PP.value_at_risk(X.T3, true), 1e-6)
            assert.is_near(123.5, PP.value_at_risk(X.T3), 1e-6)
            assert.is_true(Bot.kill_value(X.T3, "player2") >= Bot.KILL_WIN_BONUS)
            local c = PP.commit(X.T3, { -2.8, 1.1, 7.8 }, "charge", X.REV14)
            assert.is_near(0.75 * 100 * (5 * 7.75 / 12) / 20, c.buyback, 0.01)
            assert.is_near(13.75, c.gain, 0.01)
            assert.is_near(13.09, c.risk, 0.01)
            assert.is_true(c.gain > c.risk)
        end)
    end)

    it("key off: the full +100 and no buyback", function()
        L.board("R7_thundersteps", { off = ALL })
        scope(function()
            local PP = Bot._PP
            assert.is_near(123.5, PP.value_at_risk(X.T3), 1e-6)
            local c = PP.commit(X.T3, { -2.8, 1.1, 7.8 }, "charge", X.REV14)
            assert.is_nil(c.buyback)
            assert.is_near(1.64, c.gain, 0.01)
        end)
    end)

    it("need_kills: level on mastery keeps the full protection", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting"), mastery = { player1 = 36, player2 = 36 } })
        scope(function()
            assert.is_false(Bot._PP.s187_need_kills(PK))
            -- (S187 fix round 2, verifier W4: the WEIGHED read -- the plain one is 123.5 whatever the weight
            -- does; L > 0 here, so only the need_kills term keeps the +100)
            assert.is_true(Bot._PP.s187_waiting_loss(PK) > 0, "fixture: L > 0")
            assert.is_near(123.5, Bot._PP.value_at_risk(X.T3, true), 1e-6)
        end)
    end)

    it("need_kills: behind on mastery but level on the projection (a claim of ours) keeps it", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting") })
        local real = Bot._H.claimants
        Bot._H.claimants = function()
            return { [X.T3] = true }
        end
        local ok, err = pcall(function()
            scope(function()
                -- 20 + 10 = 30 against 36: still behind on the projection -- need stays
                assert.is_true(Bot._PP.s187_need_kills(PK))
            end)
            State.players.player1.mastery = 26
            scope(function()
                -- 26 + 10 = 36 = theirs: not behind on the projection
                assert.is_false(Bot._PP.s187_need_kills(PK))
            end)
        end)
        Bot._H.claimants = real
        assert(ok, err)
    end)

    it("need_kills: an OPEN claim that wins alone keeps the protection; a hypothetical one does not", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting"), mastery = { player1 = 30, player2 = 36 } })
        -- (S187 fix round, review m3: no Red unit can claim on this board -- PP.race's `winning_claim` is the
        -- arithmetic 30 + 10 = 40 > 36 only; the seat still needs kills)
        scope(function()
            assert.are.equal(0, Bot._PP.race(PK).my_claims, "fixture: no open claim")
            assert.is_true(Bot._PP.race(PK).winning_claim, "fixture: the arithmetic")
            assert.is_true(Bot._PP.s187_need_kills(PK))
        end)
        local real = Bot._H.claimants
        Bot._H.claimants = function()
            return { [X.T3] = true }
        end
        local ok, err = pcall(function()
            scope(function()
                -- 30 + 10 = 40 > 36 + 0 with a unit that claims now: one claim wins
                assert.is_false(Bot._PP.s187_need_kills(PK))
            end)
        end)
        Bot._H.claimants = real
        assert(ok, err)
    end)

    it("waiting_loss: one decisive unit (R5, Blue 30: only Thundersteps' death wins it) is L = 0", function()
        L.board("R5_berserker10", { off = only("price_of_waiting") })
        scope(function()
            assert.is_near(0, Bot._PP.s187_waiting_loss(PK), 1e-9)
            assert.is_near(123.5, Bot._PP.value_at_risk(X.T3, true), 1e-6)
        end)
    end)

    it("waiting_loss: three decisive units (R6) is 2/3; an enemy claim that wins makes it 1", function()
        L.board("R6_thundersteps", { off = only("price_of_waiting") })
        scope(function()
            assert.is_near(2 / 3, Bot._PP.s187_waiting_loss(PK), 1e-9)
        end)
        local real = Bot._H.claimants
        Bot._H.claimants = function()
            return { [X.CMD5] = true }
        end
        local ok, err = pcall(function()
            scope(function()
                assert.is_near(1, Bot._PP.s187_waiting_loss(PK), 1e-9)
            end)
        end)
        Bot._H.claimants = real
        assert(ok, err)
    end)

    it("waiting_loss: the enemy winning at this End Phase anyway is L = 1", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting"), mastery = { player1 = 20, player2 = 41 } })
        scope(function()
            assert.is_near(1, Bot._PP.s187_waiting_loss(PK), 1e-9)
        end)
    end)

    it("need_kills: level on mastery but behind on the projection (an enemy claim) is no need", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting"), mastery = { player1 = 20, player2 = 20 } })
        local real = Bot._H.claimants
        Bot._H.claimants = function()
            return { [X.CMD5] = true }
        end
        local ok, err = pcall(function()
            scope(function()
                assert.is_true(Bot._PP.race(PK).their_proj > Bot._PP.race(PK).my_proj, "fixture")
                assert.is_false(Bot._PP.s187_need_kills(PK))
            end)
        end)
        Bot._H.claimants = real
        assert(ok, err)
    end)

    it("level on mastery (36 - 36, L = 0.75 by the count): no buyback on the charge", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting"), mastery = { player1 = 36, player2 = 36 } })
        scope(function()
            assert.is_true(Bot._PP.s187_waiting_loss(PK) > 0, "fixture")
            local c = Bot._PP.commit(X.T3, { -2.8, 1.1, 7.8 }, "charge", X.REV14)
            assert.is_nil(c.buyback)
        end)
    end)

    it("must NOT fight: ahead on mastery, the exposed king keeps its old refusal", function()
        local b = L.board("R7_thundersteps", { mastery = { player1 = 36, player2 = 20 } })
        local res = L.play(b.active)
        assert.is_false(res.strike)
    end)
end)

describe("S187 formup", function()
    after_each(function()
        L.teardown()
    end)

    it("the pair: two door landings on the Revenant, dealt 12 >= taken 7.6 -- a joint go", function()
        L.board("R7_thundersteps", with(PAIR, { off = only("formup") }))
        scope(function()
            local f = Bot._PP.s187_edge_fight(PK, false)
            assert.is_not_nil(f)
            assert.are.equal(X.REV14, f.target)
            assert.are.equal(2, #f.members)
            assert.is_true(f.dealt >= f.taken)
            assert.is_near(12, f.dealt, 1e-6)
            assert.is_near(7.6, f.taken, 0.01)
            assert.is_true(f.s187)
            local j = Bot._PP.joint(PK, true)
            assert.is_true(j.go)
            assert.is_not_nil(j.of[X.T3])
            assert.is_not_nil(j.of[X.CABRA15])
        end)
    end)

    it("the pair: Thundersteps charges the Revenant as the fight's member (key on); off it walks away", function()
        local b = L.board("R7_thundersteps", with(PAIR, { off = only("formup") }))
        local res = L.play(b.active)
        assert.are.equal("charge " .. X.REV14, first_action(res))
        L.teardown()
        b = L.board("R7_thundersteps", with(PAIR, { off = ALL }))
        res = L.play(b.active)
        assert.is_false(res.strike)
    end)

    it("term dealt >= taken: the pair with Sigrith on the board (12 against 12.3) does not go", function()
        L.board("R7_thundersteps", { off = only("formup"), exhausted = { [X.CABRA15] = false } })
        scope(function()
            assert.is_nil(Bot._PP.s187_edge_fight(PK, false))
            local f = Bot._PP.s187_edge_fight(PK, true)
            assert.are.equal(2, #f.members)
            assert.is_true(f.taken > f.dealt)
        end)
    end)

    it("term two members: Thundersteps alone (the Mauler exhausted) is no formup go", function()
        L.board("R7_thundersteps", { off = only("formup"), drop = { [X.SIG6] = true } })
        scope(function()
            assert.is_nil(Bot._PP.s187_edge_fight(PK, false))
            assert.are.equal(1, #Bot._PP.s187_edge_fight(PK, true).members)
        end)
    end)

    it("term king: level on mastery, Thundersteps (Seeker + relic) is no member", function()
        L.board("R7_thundersteps", with(PAIR, { off = only("formup"), mastery = { player1 = 20, player2 = 20 } }))
        scope(function()
            assert.is_nil(Bot._PP.s187_edge_fight(PK, false))
            local f = Bot._PP.s187_edge_fight(PK, true)
            assert.are.same({ X.CABRA15 }, f.members)
        end)
    end)

    it("term king survive: KING_LOSING_SURVIVE above its plain survive leaves the king out", function()
        L.board("R7_thundersteps", with(PAIR, { off = only("formup") }))
        local was = Bot.TUNE.KING_LOSING_SURVIVE
        Bot.TUNE.KING_LOSING_SURVIVE = 1.5
        local ok, err = pcall(function()
            scope(function()
                assert.is_nil(Bot._PP.s187_edge_fight(PK, false))
            end)
        end)
        Bot.TUNE.KING_LOSING_SURVIVE = was
        assert(ok, err)
    end)

    it("term split survive: each non-king member clears OPEN_SURVIVE", function()
        L.board("R7_thundersteps", with(PAIR, { off = only("formup") }))
        scope(function()
            local f = Bot._PP.s187_edge_fight(PK, false)
            assert.is_true(f.survive[X.CABRA15] >= Bot.TUNE.OPEN_SURVIVE)
        end)
        local was = Bot.TUNE.OPEN_SURVIVE
        Bot.TUNE.OPEN_SURVIVE = 1.5
        local ok, err = pcall(function()
            scope(function()
                assert.is_nil(Bot._PP.s187_edge_fight(PK, false))
            end)
        end)
        Bot.TUNE.OPEN_SURVIVE = was
        assert(ok, err)
    end)

    it("term not leading: the same go (Berserker #16 + Thundersteps) is not taken when PP.race reads ahead", function()
        -- (on a real board "ahead" also drops the king through need_kills; the race read is stubbed so the
        -- one gate is tested alone)
        local opts = { exhausted = { [X.BERS16] = false }, drop = { [X.SIG6] = true }, off = only("formup") }
        L.board("R7_thundersteps", opts)
        local j = scope(function()
            return Bot._PP.joint(PK, true)
        end)
        assert.is_true(j.go and j.fights[1].s187, "fixture: behind, the S187 go")
        L.teardown()
        L.board("R7_thundersteps", opts)
        local PP = Bot._PP
        local race, need = PP.race, PP.s187_need_kills
        PP.race = function(pk)
            local r = race(pk)
            local c = {}
            for k, v in pairs(r) do
                c[k] = v
            end
            c.ahead = true
            return c
        end
        PP.s187_need_kills = function()
            return true
        end
        local ok, res = pcall(scope, function()
            return PP.joint(PK, true)
        end)
        PP.race, PP.s187_need_kills = race, need
        assert(ok, res)
        assert.is_false(res.go)
    end)

    it("term prevention: an open enemy hand takes OPP prevent (5) off the damage dealt", function()
        L.board("R7_thundersteps", with(PAIR, { off = only("formup"), hand = { player2 = 1 } }))
        scope(function()
            local f = Bot._PP.s187_edge_fight(PK, true)
            local sum = 0
            for _, uid in ipairs(f.members) do
                sum = sum + f.lines[uid].expected
            end
            assert.are.equal(5, Bot._PP.opp_answers(PK).prevent, "fixture")
            assert.is_near(math.max(0, math.min(sum - 5, 12)), f.dealt, 1e-9)
            assert.is_nil(Bot._PP.s187_edge_fight(PK, false), "no longer an even trade")
        end)
    end)

    it("the form slot pulls a unit in to its own strike distance (R4: the Cabra Mauler)", function()
        local function rim_to_edge(p)
            local plan = Bot._PP.block_plan(PK)
            local ed = plan.edge
            return Movement.to_inches(math.sqrt((p[1] - ed.x) ^ 2 + (p[3] - ed.z) ^ 2))
        end
        L.board("R4_thundersteps", { off = ALL })
        local old = scope(function()
            local p = Bot._PP.block_slot(X.CABRA13)
            return rim_to_edge(p)
        end)
        L.teardown()
        L.board("R4_thundersteps", { off = only("formup") })
        local new = scope(function()
            local p = Bot._PP.block_slot(X.CABRA13)
            return rim_to_edge(p)
        end)
        assert.is_true(new < old - 0.5, string.format("%.2f -> %.2f", old, new))
        -- (centre to centre: rim 12 = 13 - 1 for the Mauler's charge, + both radii)
        assert.is_true(new <= 13 + 2, tostring(new))
    end)

    it("key off: no edge go on the pair", function()
        L.board("R7_thundersteps", with(PAIR, { off = ALL }))
        scope(function()
            assert.is_false(Bot._PP.joint(PK, true).go)
        end)
    end)

    it("the stage no longer parks: R7 reads 'stage' with the key off, not with it on", function()
        L.board("R7_thundersteps", { off = ALL })
        local old = scope(function()
            return Bot._PP.block_close(PK)
        end)
        L.teardown()
        L.board("R7_thundersteps", { off = only("formup") })
        local new = scope(function()
            return Bot._PP.block_close(PK)
        end)
        assert.are.equal("stage", old)
        -- (S187 fix round, review M-6: not merely "not stage" -- it closes)
        assert.are.equal("close", new)
    end)

    it("R5 Berserker: formed up where it stands -- its slot is its own spot, it no longer walks back", function()
        local b = L.board("R5_berserker10", { off = only("formup") })
        local slot = scope(function()
            return Bot._PP.block_slot(X.BERS10)
        end)
        assert.is_near(3.4, slot[1], 1e-6)
        assert.is_near(8.0, slot[3], 1e-6)
        local res = L.play(b.active)
        assert.is_true(res.d1 < 8, "ends at " .. res.d1)
        L.teardown()
        b = L.board("R5_berserker10", { off = ALL })
        res = L.play(b.active)
        assert.is_true(res.d1 > 10, "old play ends at " .. res.d1)
    end)

    it("R6 Thundersteps: holds at its spot instead of the walk back to a safe cell", function()
        local b = L.board("R6_thundersteps", { off = only("formup") })
        local res = L.play(b.active)
        assert.is_true(res.d1 <= res.d0 + 0.5, string.format("%.1f -> %.1f", res.d0, res.d1))
        L.teardown()
        b = L.board("R6_thundersteps", { off = ALL })
        res = L.play(b.active)
        assert.is_true(res.d1 > res.d0 + 1, string.format("old %.1f -> %.1f", res.d0, res.d1))
    end)

    it("the form slot never stands farther out than the old slot (R4: the slots are the old ones)", function()
        L.board("R4_thundersteps", { off = ALL })
        local old = scope(function()
            return Bot._PP.block_slot(X.T3)
        end)
        L.teardown()
        L.board("R4_thundersteps", { off = only("formup") })
        local new = scope(function()
            return Bot._PP.block_slot(X.T3)
        end)
        assert.is_near(old[1], new[1], 1e-6)
        assert.is_near(old[3], new[3], 1e-6)
    end)

    it("target choice: the better trade wins; within EDGE_TIE a shooter / support target first", function()
        local PP = Bot._PP
        local a = { e = { uid = "a" }, score = 2.0, soft = false, taken = 1 }
        local s = { e = { uid = "s" }, score = 1.9, soft = true, taken = 1 }
        local w = { e = { uid = "w" }, score = 1.0, soft = true, taken = 0 }
        assert.is_true(PP.s187_better(s, a))
        assert.is_false(PP.s187_better(a, s))
        assert.is_false(PP.s187_better(w, a))
        assert.is_true(PP.s187_better(a, w))
        local t1 = { e = { uid = "t1" }, score = 1.0, soft = false, taken = 2 }
        local t2 = { e = { uid = "t2" }, score = 1.0, soft = false, taken = 1 }
        assert.is_true(PP.s187_better(t2, t1))
        -- (S187 fix round, review M-4 G: a full tie goes to the lower id, both ways round)
        local ia = { e = { uid = "a_unit" }, score = 1.0, soft = false, taken = 1 }
        local ib = { e = { uid = "b_unit" }, score = 1.0, soft = false, taken = 1 }
        assert.is_true(PP.s187_better(ia, ib))
        assert.is_false(PP.s187_better(ib, ia))
    end)
end)

describe("S187 deadline", function()
    after_each(function()
        L.teardown()
    end)

    local function formed_at(round)
        Bot._PP.s187_mem[PK] = { game = Bot._PP.game_token(), formed = round }
    end

    it("R7 Berserker #16: formed in R6 with no go -- it charges in R7 (key on)", function()
        local b = L.board("R7_berserker16", { off = only("deadline") })
        formed_at(6)
        -- AMENDED S250: was `first_action == "charge " .. X.CMD5` only. Thundersteps'
        -- straight-in landing on the Revenant is refused on this board, but a landing
        -- round the blocker keeps the base on a traced line (decisions.md, 2026-12-15,
        -- "judged by its base"); the charge aid offers it, and since S250 the bots'
        -- plans count it (Bot.charge_landing; here the S187 opening's member
        -- landing), so the group's best target is the Revenant, with Thundersteps
        -- as a real follower (measured: reverting that one read brings back the
        -- Commander). What the key decides is unchanged: the group goes in (a strike).
        Bot._H.reset()
        local straight = Movement.charge_door_landing(X.T3, X.REV14)
        local _, side = Bot.charge_landing(X.T3, X.REV14)
        Bot._H.reset()
        assert.is_nil(straight, "fixture: Thundersteps' straight-in landing on the Revenant is refused")
        assert.is_true(side, "fixture: Thundersteps' landing there is the charge aid's")
        local res = L.play(b.active)
        assert.is_true(res.strike, L.labels(res))
        assert.are.equal("charge " .. X.REV14, first_action(res))
    end)

    it("R7 Berserker #16, key off (memory set): the old decision, no strike", function()
        local b = L.board("R7_berserker16", { off = ALL })
        formed_at(6)
        local res = L.play(b.active)
        assert.is_false(res.strike)
    end)

    it("term a round passed: formed this round is not due", function()
        L.board("R7_berserker16", { off = only("deadline") })
        formed_at(7)
        assert.is_false(Bot._PP.s187_deadline_due(PK))
        formed_at(6)
        assert.is_true(Bot._PP.s187_deadline_due(PK))
    end)

    it("term this game: a memory of another game is not due", function()
        L.board("R7_berserker16", { off = only("deadline") })
        Bot._PP.s187_mem[PK] = { game = "another", formed = 6 }
        assert.is_false(Bot._PP.s187_deadline_due(PK))
    end)

    it("term not leading: ahead, no deadline", function()
        L.board("R7_berserker16", { off = only("deadline"), mastery = { player1 = 36, player2 = 20 } })
        formed_at(6)
        assert.is_false(scope(function()
            return Bot._PP.s187_deadline_due(PK)
        end))
    end)

    it("due: the block closes (R6 reads 'stage' without the memory, formup off; no target to go on)", function()
        L.board("R6_thundersteps", { off = only("deadline") })
        assert.are.equal(
            "stage",
            scope(function()
                return Bot._PP.block_close(PK)
            end)
        )
        L.teardown()
        L.board("R6_thundersteps", { off = only("deadline") })
        formed_at(5)
        assert.are.equal(
            "close",
            scope(function()
                return Bot._PP.block_close(PK)
            end)
        )
        assert.is_false(Bot._PP.joint_mem[PK].go)
    end)

    it("due with a target: the round is a go and the memory is spent (R5 Berserker on the Revenant)", function()
        L.board("R5_berserker10", { off = only("deadline") })
        formed_at(4)
        local j = scope(function()
            return Bot._PP.joint(PK, true)
        end)
        assert.is_true(j.go)
        assert.is_true(j.fights[1].deadline)
        assert.are.equal(X.REV14, j.fights[1].target)
        assert.is_nil(Bot._PP.s187_mem[PK])
    end)

    it("plan_verdict: a king in an S187 fight is judged on KING_LOSING_SURVIVE, not the king bar", function()
        local b = L.board("R5_berserker10", { off = only("deadline") })
        formed_at(4)
        Phases._prompt_activate(PK)
        Bot.decision_answers(State.pending_decision)
        State.resolve_decision({ unit_id = b.active })
        for _ = 1, 5 do
            local x = State.pending_decision
            if x.type == "action_choose_action" then
                break
            end
            local a = Bot.decision_answers(x)[1]
            State.resolve_decision(a.value ~= Bot.NIL and a.value or nil)
        end
        local land = Movement.charge_door_landing(b.active, X.REV14)
        local was = Bot.TUNE.COMMIT_KING_SURVIVE
        Bot.TUNE.COMMIT_KING_SURVIVE = 0.99
        local ok, v = pcall(scope, function()
            return Bot._PP.commit(b.active, land, "charge", X.REV14)
        end)
        Bot.TUNE.COMMIT_KING_SURVIVE = was
        assert(ok, v)
        assert.are.equal("fight plan (king)", v.reason)
    end)

    it("R5 Berserker #10 (a relic carrier, need kills): formed in R4, it charges the Revenant in R5", function()
        local b = L.board("R5_berserker10", { off = only("deadline") })
        formed_at(4)
        local res = L.play(b.active)
        assert.are.equal("charge " .. X.REV14, first_action(res))
        L.teardown()
        b = L.board("R5_berserker10", { off = ALL })
        formed_at(4)
        res = L.play(b.active)
        assert.is_false(res.strike)
    end)

    it("formed: most movers at their slot or in strike reach (R5 yes, R4 no)", function()
        L.board("R5_berserker10", { off = only("deadline") })
        assert.is_true(scope(function()
            return Bot._PP.s187_formed(PK)
        end))
        L.teardown()
        L.board("R4_thundersteps", { off = only("deadline") })
        assert.is_false(scope(function()
            return Bot._PP.s187_formed(PK)
        end))
    end)

    it("the memory: a formed round with no go is written once, a go or a broken group clears it", function()
        -- (R6: Red's first decision of the round -- no Red unit has activated -- and its group formed)
        L.board("R6_thundersteps", { off = only("deadline") })
        local PP = Bot._PP
        local game = PP.game_token()
        scope(function()
            PP.s187_note(PK, false, 6, game)
        end)
        assert.are.same({ game = game, formed = 6 }, PP.s187_mem[PK])
        scope(function()
            PP.s187_note(PK, false, 6, game)
        end)
        assert.are.equal(6, PP.s187_mem[PK].formed)
        scope(function()
            PP.s187_note(PK, true, 6, game)
        end)
        assert.is_nil(PP.s187_mem[PK])
        L.teardown()
        -- (R4: the group is not formed -- a mark of THIS round is cleared)
        L.board("R4_thundersteps", { off = only("deadline") })
        PP.s187_mem[PK] = { game = PP.game_token(), formed = 4 }
        scope(function()
            PP.s187_note(PK, false, 4, PP.game_token())
        end)
        assert.is_nil(PP.s187_mem[PK])
    end)

    it("the memory, once due (marked an earlier round), is kept by a broken group: the block is closing", function()
        -- (S187 fix round, review MINOR-3: the close walks the units off their form slots)
        L.board("R4_thundersteps", { off = only("deadline") })
        local PP = Bot._PP
        PP.s187_mem[PK] = { game = PP.game_token(), formed = 3 }
        scope(function()
            assert.is_false(PP.s187_formed(PK), "fixture: R4 is not formed")
            PP.s187_note(PK, false, 4, PP.game_token())
        end)
        assert.are.equal(3, PP.s187_mem[PK].formed)
        scope(function()
            PP.s187_note(PK, true, 4, PP.game_token())
        end)
        assert.is_nil(PP.s187_mem[PK], "a go clears it")
    end)

    it("the memory is written by the round decision and dropped with the game state", function()
        L.board("R6_thundersteps", { off = only("deadline") })
        scope(function()
            Bot._PP.joint(PK, true)
        end)
        assert.are.equal(6, Bot._PP.s187_mem[PK].formed)
        Bot._PP.reset_game_state()
        assert.is_nil(Bot._PP.s187_mem[PK])
    end)

    it("the mark is written only at the seat's first decision of a round (R6: after a real Red activation)", function()
        -- (S187 fix round, review MINOR-2: a group first seen formed at the seat's last activation has not
        -- waited a round. S187 fix round 2, verifier 3d: "has activated" is the note of a real activation
        -- (PP.s187_note_act), not "an own unit is exhausted" -- so the activation is played here, not seeded.)
        local b = L.board("R6_thundersteps", { off = only("formup", "deadline") })
        local PP = Bot._PP
        assert.is_true(PP.s187_round_start(PK), "fixture: Red's first decision of round 6")
        L.play(b.active)
        assert.are.equal(6, PP.s187_mem[PK].formed, "fixture: the first pick wrote the mark")
        assert.is_false(PP.s187_round_start(PK), "Thundersteps has activated this round")
        PP.s187_mem[PK] = nil
        PP.joint_mem = {}
        scope(function()
            assert.is_true(PP.s187_formed(PK), "fixture: still formed")
            PP.joint(PK, true)
        end)
        assert.is_nil(PP.s187_mem[PK], "a mid-round decision writes no mark")
        State.round = 7
        assert.is_true(PP.s187_round_start(PK), "the note is of round 6")
        local a = PP.s187_mem.acted[PK]
        State.round = 6
        PP.s187_mem.acted[PK] = { game = "another", round = a.round }
        assert.is_true(PP.s187_round_start(PK), "a note of another game")
    end)

    it("seeded exhaustion is not an activation: R5's exhausted Red units leave it a round start", function()
        -- (S187 fix round 2: the board's "every other Red unit has acted" is only their exhausted flags; with no
        -- activation noted, the round decision writes the mark -- the old R5 case asserted the opposite)
        L.board("R5_berserker10", { off = only("deadline") })
        scope(function()
            assert.is_true(Bot._PP.s187_formed(PK), "fixture: formed")
            assert.is_true(Bot._PP.s187_round_start(PK))
            Bot._PP.joint(PK, true)
        end)
        assert.are.equal(5, Bot._PP.s187_mem[PK].formed)
        L.teardown()
        L.board("R5_berserker10", {
            off = only("deadline"),
            exhausted = { [X.T3] = false, [X.TOTEM8] = false, [X.CABRA13] = false },
        })
        scope(function()
            assert.is_true(Bot._PP.s187_round_start(PK))
            Bot._PP.joint(PK, true)
        end)
        assert.are.equal(5, Bot._PP.s187_mem[PK].formed)
    end)

    it("an own unit exhausted by an effect before the seat's first decision: the mark is still written", function()
        -- (verifier 3d: R6, Berserker #10 exhausted by Overwatch / Sentinel / an enemy Exhaust Target before
        -- Red's first unit pick -- the mark is written in round 6 and the deadline is due in round 7)
        L.board("R6_thundersteps", { off = only("deadline") })
        State.units[X.BERS10].exhausted = true
        scope(function()
            assert.is_true(Bot._PP.s187_formed(PK), "fixture: formed")
            Bot._PP.joint(PK, true)
        end)
        assert.are.equal(6, Bot._PP.s187_mem[PK] and Bot._PP.s187_mem[PK].formed)
        State.round = 7
        Bot._PP.joint_mem = {}
        scope(function()
            Bot._PP.joint(PK, true)
        end)
        assert.is_true(Bot._PP.s187_deadline_due(PK))
    end)

    it("the activation note is the deadline key's only, and dropped with the game state", function()
        local b = L.board("R6_thundersteps", { off = ALL })
        L.play(b.active)
        assert.is_nil(Bot._PP.s187_mem.acted, "key off: no note")
        L.teardown()
        b = L.board("R6_thundersteps", { off = only("deadline") })
        L.play(b.active)
        assert.are.equal(6, Bot._PP.s187_mem.acted[PK].round)
        assert.is_nil(Bot._PP.s187_mem.acted.player2, "only the active unit's seat")
        Bot._PP.reset_game_state()
        assert.is_true(Bot._PP.s187_round_start(PK))
    end)

    it("must NOT fight: a lone unit against the whole group with no follower (R6, deadline due)", function()
        local b = L.board("R6_thundersteps", {})
        formed_at(5)
        local res = L.play(b.active)
        assert.is_false(res.strike, L.labels(res))
    end)

    it("must NOT fight: a real strike refused by its bar (R7 Thundersteps, level 20-20, deadline due)", function()
        -- (S187 fix round, review M-6: here a strike EXISTS -- Thundersteps' door landing on the lone Revenant
        -- -- and the deadline is due; level, the seat does not need kills, so the king stays out of the
        -- deadline fight and the charge is not taken)
        local b = L.board("R7_thundersteps", { mastery = { player1 = 20, player2 = 20 } })
        formed_at(6)
        scope(function()
            assert.is_true(Bot._PP.s187_deadline_due(PK), "fixture: due")
            local land = Movement.charge_door_landing(X.T3, X.REV14)
            assert.are.equal("table", type(land), "fixture: a door landing on the Revenant")
            assert.is_false(Bot._PP.s187_need_kills(PK), "fixture: level")
        end)
        local res = L.play(b.active)
        assert.is_false(res.strike, L.labels(res))
    end)
end)

describe("S187 bid_keep_unit", function()
    after_each(function()
        L.teardown()
    end)

    local function bid(name, off, echo, role, hand)
        L.board(name, { off = off })
        State.players.player1.hand = hand
        State.players.player1.echo = echo
        State.players.player2.hand = { "Citadel Crossbowman", "Citadel Crossbowman" }
        return scope(function()
            return Bot._PP.bid_card(PK, role)
        end)
    end
    -- (S187 fix round, review M-3: INVENTED hands -- not a live game's; only the roles are kept: a cheap
    -- payable unit, a dearer payable unit, a channel worth more than the stake)
    local HAND_A = { "Cursehost Boar", "Spirit Shaman", "Cataclysmic Blast" }
    local HAND_B = { "Cursehost Boar", "Masarin Deathsinger", "Cataclysmic Blast" }

    it("R6 holder, 28 echo: both units kept -- it forfeits (key off: bids the cheap unit)", function()
        assert.is_nil(bid("R6_thundersteps", only("bid_keep_unit"), 28, "holder", HAND_A))
        L.teardown()
        assert.are.equal("Cursehost Boar", bid("R6_thundersteps", ALL, 28, "holder", HAND_A))
    end)

    local function at_stake(v, fn)
        local real = Bot._PP.first_swing
        Bot._PP.first_swing = function()
            return v
        end
        local ok, err = pcall(fn)
        -- (S187 fix round 2: the board's mock snapshot was taken with the stub in place -- tear it down BEFORE
        -- putting the real function back, or the after_each restore re-installs the stub for the rest of the
        -- file: that leak is what made "the bid stake" case below read 29.5 both ways, verifier W5)
        L.teardown()
        Bot._PP.first_swing = real
        assert(ok, err)
    end

    it("the stake is the game (first_swing at BID_GAME: every card qualifies): bids the channel, not a unit", function()
        -- (a stake of the game comes from a refresh-phase board this fixture does not hold: the stake is
        -- stubbed at BID_GAME, the rule under test is only which card is a candidate)
        at_stake(Bot.TUNE.BID_GAME, function()
            assert.are.equal(
                "Cataclysmic Blast",
                bid("R7_thundersteps", only("bid_keep_unit"), 34, "challenger", HAND_B)
            )
            L.teardown()
            assert.are.equal("Cursehost Boar", bid("R7_thundersteps", ALL, 34, "challenger", HAND_B))
        end)
    end)

    it("the stake is the game and only payable units are in hand: the cheapest unit is bid after all", function()
        -- (S187 fix round, review MINOR-7a: the initiative the stake calls game-deciding is not given away)
        at_stake(Bot.TUNE.BID_GAME, function()
            assert.are.equal(
                "Cursehost Boar",
                bid("R7_thundersteps", only("bid_keep_unit"), 34, "challenger", { "Spirit Shaman", "Cursehost Boar" })
            )
        end)
    end)

    it("the game's fallback still needs a winning card: the dearer unit when the cheap one does not win", function()
        -- (S187 fix round 2, verifier F2: the fallback's `cost >= need`. The holder against a four-card hand
        -- must bid above the expected 2-4: the Boar (2) never wins it, the Deathsinger (5) does)
        local function holder(off)
            L.board("R7_thundersteps", { off = off })
            State.players.player1.hand = { "Cursehost Boar", "Masarin Deathsinger" }
            State.players.player1.echo = 34
            State.players.player2.hand = {}
            for i = 1, 4 do
                State.players.player2.hand[i] = "Citadel Crossbowman"
            end
            local c = scope(function()
                return Bot._PP.bid_card(PK, "holder")
            end)
            L.teardown()
            return c
        end
        at_stake(Bot.TUNE.BID_GAME, function()
            -- (key off, the same bid: the cheap unit is skipped -- it does not win)
            assert.are.equal("Masarin Deathsinger", holder(ALL), "fixture: the Boar does not win")
            assert.are.equal("Masarin Deathsinger", holder(only("bid_keep_unit")))
        end)
    end)

    it("below the game's stake, a hand of payable units only is kept (the fallback is the game's alone)", function()
        at_stake(Bot.TUNE.BID_GAME - 0.5, function()
            assert.is_nil(
                bid("R7_thundersteps", only("bid_keep_unit"), 34, "challenger", { "Spirit Shaman", "Cursehost Boar" })
            )
            L.teardown()
            -- (key off, the same stake: the cheap unit was bid)
            assert.are.equal(
                "Cursehost Boar",
                bid("R7_thundersteps", ALL, 34, "challenger", { "Spirit Shaman", "Cursehost Boar" })
            )
        end)
    end)

    it("a unit the seat cannot pay this round stays a candidate (1 echo: the Boar costs 2)", function()
        assert.are.equal("Cursehost Boar", bid("R6_thundersteps", only("bid_keep_unit"), 1, "holder", HAND_A))
    end)

    it("the boundary: echo equal to the cost keeps the unit", function()
        assert.is_nil(bid("R6_thundersteps", only("bid_keep_unit"), 2, "holder", { "Cursehost Boar" }))
        L.teardown()
        assert.are.equal(
            "Cursehost Boar",
            bid("R6_thundersteps", only("bid_keep_unit"), 1, "holder", { "Cursehost Boar" })
        )
    end)
end)

-- =====================================================================================================================
-- S187 fix round: the review findings, each pinned (REVIEW_logic MAJOR-1/2, MINOR-2..7; REVIEW_drift m1-m4;
-- REVIEW_specs M-4/M-6)
-- =====================================================================================================================

---Every reader of PP.value_at_risk, and every Bot.kill_value call with a 4th argument, by the function it sits in
---(a static read of lua/bot.lua): "weighed" when the reader passes `weigh` (true).
local function weigh_audit()
    local out = {}
    local fn = "?"
    for line in io.lines("lua/bot.lua") do
        local f = line:match("^    function ([%w_%.]+)%(")
        if f then
            fn = f
        end
        if not line:match("^%s*%-%-") then
            if not line:match("function PP%.value_at_risk") then
                for args in line:gmatch("%f[%w_]value_at_risk(%b())") do
                    -- (S187 fix round 2, verifier N5: the weigh argument's TEXT -- exactly `true` is weighed, no
                    -- second argument is plain, anything else (`1 == 1`, `not nil`, a variable) is its own row)
                    local inner = args:sub(2, -2)
                    local rest = inner:match("^[^,]*,%s*(.-)%s*$")
                    local tag = "plain"
                    if rest == "true" then
                        tag = "weighed"
                    elseif rest ~= nil then
                        tag = "weigh:" .. rest
                    end
                    out[#out + 1] = fn .. " " .. tag
                end
            end
            if not line:match("function Bot%.kill_value") then
                for args in line:gmatch("%f[%w_]kill_value(%b())") do
                    local inner = args:sub(2, -2)
                    local _, n = inner:gsub(",", "")
                    if n >= 3 then
                        out[#out + 1] = fn .. " kill_value:" .. inner:gsub("^[^,]*,[^,]*,[^,]*,%s*", "")
                    end
                end
            end
        end
    end
    table.sort(out)
    return out
end

describe("S187 fix round: price_of_waiting reaches only the commit / S177 readers (review MAJOR-1)", function()
    after_each(function()
        L.teardown()
    end)

    it("every reader of the weighed value, by name: only the commit risk and the S177 vetoes weigh", function()
        -- (one row per reader: a leak -- `, true` added to any plain reader -- or a dropped weigh turns it red)
        assert.are.same({
            "H.contact_shot_ok plain", -- the contact shot's retaliation price
            "PP.absorb_ok plain", -- Protection's absorb (a skill price)
            "PP.burst_cost plain", -- Death Throes' cost
            "PP.commit weighed", -- the charge / commit risk
            "PP.endangered plain", -- the wounded leave (ships off)
            "PP.fight_plan plain", -- the S111 fight plan: whom the return hits
            "PP.fight_plan plain", -- the S111 fight plan: its risk
            "PP.first_swing plain", -- the initiative-bid stake
            "PP.guard_post plain", -- the Protection ward choice
            "PP.plan_verdict weighed", -- the same commit's risk under a fight plan
            "PP.s177_join kill_value:true", -- the S177 join veto
            "PP.s177_join weighed", -- the S177 join: a king's price
            "PP.s177_open kill_value:true", -- the S177 open veto
            "PP.s177_open weighed", -- the S177 open: a king's price
            "PP.s187_edge_fight plain", -- the edge fight's own risk
            "PP.should_leave plain", -- king_play's kill in contact
            "PP.value_at_risk kill_value:weigh and true or nil",
        }, weigh_audit())
    end)

    it("the bid stake: first_swing on R7 is the same with key C alone on and off (the bid's deciding seat)", function()
        local function stake(keys)
            L.board("R7_thundersteps", { off = keys })
            State.pending_decision = { type = "initiative_bid_challenger", player_key = PK }
            local v = scope(function()
                return {
                    Bot._PP.first_swing(PK),
                    Bot._PP.s187_need_kills(PK),
                    Bot._PP.s187_waiting_loss(PK),
                    Bot._PP.value_at_risk(X.BERS10),
                    Bot._PP.value_at_risk(X.BERS10, true),
                }
            end)
            L.teardown()
            return v
        end
        local on, off = stake(only("price_of_waiting")), stake(ALL)
        assert.is_true(on[2] and on[3] > 0, "fixture: key C reads behind, L > 0")
        -- (S187 fix round 2, verifier W5: the stake's enemy line is on Berserker #10, whose weighed value is
        -- below its plain one -- a weighed first_swing would move; and the stake is the real one, not a stub)
        assert.is_true(on[5] < on[4] - 1, "fixture: Berserker #10 is weighed down by key C")
        assert.is_true(on[1] > 0 and on[1] < Bot.TUNE.BID_GAME - 1, "fixture: first_swing is not stubbed")
        assert.is_near(off[1], on[1], 1e-9)
        -- (and the challenger's bid is the same card both ways: the stake the bid reads did not move)
        local function card(keys)
            L.board("R7_thundersteps", { off = keys })
            State.players.player1.hand = { "Cursehost Boar" }
            State.players.player1.echo = 20
            State.players.player2.hand = { "Citadel Crossbowman", "Citadel Crossbowman" }
            State.pending_decision = { type = "initiative_bid_challenger", player_key = PK }
            local c = scope(function()
                return Bot._PP.bid_card(PK, "challenger")
            end)
            L.teardown()
            return c
        end
        assert.are.equal(
            card({ "formup", "deadline", "bid_keep_unit", "price_of_waiting" }),
            card({
                "formup",
                "deadline",
                "bid_keep_unit",
            })
        )
    end)

    it("the edge fight's risk and the S111 fight plan read the plain value (the pair, key C on and off)", function()
        local function read(off)
            L.board("R7_thundersteps", with(PAIR, { off = off }))
            local v = scope(function()
                local f = Bot._PP.s187_edge_fight(PK, true)
                local fp = Bot._PP.fight_plan(PK)
                local fr = {}
                for _, g in ipairs(fp.fights or {}) do
                    fr[#fr + 1] = g.risk
                end
                for _, g in ipairs(fp.near or {}) do
                    fr[#fr + 1] = g.risk
                end
                return { risk = f and f.risk, plan = fr, L = Bot._PP.s187_waiting_loss(PK) }
            end)
            L.teardown()
            return v
        end
        local on = read({ "deadline", "bid_keep_unit" })
        local off = read({ "deadline", "bid_keep_unit", "price_of_waiting" })
        assert.is_true(on.L > 0 and on.risk ~= nil, "fixture: L > 0, a fight")
        assert.is_near(off.risk, on.risk, 1e-9)
        assert.are.equal(#off.plan, #on.plan)
        assert.is_true(#on.plan > 0, "fixture: the fight plan has fights")
        for i = 1, #on.plan do
            assert.is_near(off.plan[i], on.plan[i], 1e-9)
        end
    end)

    it("rule 2 (S186 lost_cause): the deciding seat's own carrier at 40+ keeps its +100 (review m2)", function()
        -- (Red at 40 with Thundersteps carrying its relic, Blue at 50: rule 1 drops the bonus, rule 2 puts it back
        -- -- the carrier's swing takes Red off 40; price_of_waiting must not weigh it away: L = 1 here)
        L.board("R7_thundersteps", { off = only("price_of_waiting"), mastery = { player1 = 40, player2 = 50 } })
        State.pending_decision = { type = "action_select_unit", player_key = PK }
        scope(function()
            assert.is_true(Bot._PP.carrier(X.T3) and true or false, "fixture: a relic carrier")
            assert.is_true(Bot._PP.s187_need_kills(PK), "fixture: need kills")
            assert.is_near(1, Bot._PP.s187_waiting_loss(PK), 1e-9)
            assert.is_near(123.5, Bot._PP.value_at_risk(X.T3, true), 1e-6)
            assert.is_near(Bot._PP.value_at_risk(X.T3), Bot._PP.value_at_risk(X.T3, true), 1e-9)
        end)
    end)
end)

describe("S187 fix round: the edge fight's drops are read again until the set is stable (review MAJOR-2)", function()
    after_each(function()
        L.teardown()
    end)

    -- The reviewer's stubbed lines: three shooters A, B, C on one enemy E; enemy line X4 on A and B (p 0.8 or the
    -- case's value), X2 on B and C (0.6), X3 on C (0.9). Pass 1 drops C, pass 2 drops B -- A's values must then be
    -- read for A alone.
    local function cascade(p4)
        L.board("R7_thundersteps", { off = { "price_of_waiting", "bid_keep_unit" } })
        local PP = Bot._PP
        local saved = {}
        for _, k in ipairs({
            "snapshot",
            "ap_line",
            "s177_fed",
            "roles",
            "threats",
            "is_shooter",
            "is_support",
            "s187_need_kills",
            "value_at_risk",
            "opp_answers",
        }) do
            saved[k] = PP[k]
        end
        local function rec(uid, owner, x)
            return {
                uid = uid,
                owner = owner,
                can_act = true,
                can_melee = false,
                can_shoot = true,
                hp = 10,
                x = x,
                z = 0,
                r = 0.5,
                pos = { x, 1, 0 },
                melee = 1,
                spd = 5,
            }
        end
        local snap = { list = { rec("A", PK, 0), rec("B", PK, 0.1), rec("C", PK, 0.2), rec("E", "player2", 1) } }
        snap.by_uid = {}
        for _, r in ipairs(snap.list) do
            snap.by_uid[r.uid] = r
        end
        local function line(uid, p)
            return { uid = uid, alive = { [0] = 1 - p, [10] = p }, expected = 10 * p }
        end
        local lines = {
            A = { line("X4", p4) },
            B = { line("X2", 0.6), line("X4", p4) },
            C = { line("X2", 0.6), line("X3", 0.9) },
        }
        local ok, res = pcall(function()
            PP.snapshot = function()
                return snap
            end
            PP.ap_line = function()
                return { kind = "shot", moves = 0, expected = 3, p_kill = 0.1, alive = { [0] = 0.7, [3] = 0.3 } }
            end
            PP.s177_fed = function()
                return false
            end
            PP.roles = function()
                return {}
            end
            PP.is_shooter = function()
                return false
            end
            PP.is_support = function()
                return false
            end
            PP.s187_need_kills = function()
                return false
            end
            PP.value_at_risk = function()
                return 0
            end
            PP.opp_answers = function()
                return { prevent = 0 }
            end
            PP.threats = function(_, _, _, o)
                return { now = lines[o.defender_uid] }
            end
            return scope(function()
                return PP.s187_edge_fight(PK, true)
            end)
        end)
        for k, v in pairs(saved) do
            PP[k] = v
        end
        assert(ok, res)
        return res
    end

    it("p 0.8: A alone survives 0.2 < OPEN_SURVIVE -- no member is left, no fight", function()
        -- (the old two passes returned members {A} at survive 0.6 -- B's share of X4 still counted)
        assert.is_nil(cascade(0.8))
    end)

    it("p 0.65: A alone survives 0.35 -- the fight is A's, its survive and taken read for A alone", function()
        local f = cascade(0.65)
        assert.is_not_nil(f)
        assert.are.same({ "A" }, f.members)
        assert.is_near(0.35, f.survive.A, 1e-9)
        assert.is_near(6.5, f.taken, 1e-9)
    end)
end)

describe("S187 fix round: the deadline over real rounds, and the close (review MINOR-2, MINOR-3, M-5)", function()
    after_each(function()
        L.teardown()
    end)

    -- R6 is Red's first decision of round 6 (no Red unit has acted) with its group formed: the round decision
    -- writes the mark; the next round (State.round 7, the same game) reads it due. Nothing is set by hand.
    local function next_round(off)
        local b = L.board("R6_thundersteps", { off = off })
        scope(function()
            Bot._PP.joint(PK, true)
        end)
        local mark = Bot._PP.s187_mem[PK] and Bot._PP.s187_mem[PK].formed
        State.round = 7
        return b, mark
    end

    it(
        "R6 -> R7: the mark is written in R6, due in R7, and with formup ON the block closes: Thundersteps walks in",
        function()
            local b, mark = next_round(only("formup", "deadline"))
            assert.are.equal(6, mark)
            local got = scope(function()
                local _, k = Bot._PP.s187_slot(X.T3)
                return { Bot._PP.block_close(PK), k }
            end)
            local mode, kind = got[1], got[2]
            assert.is_true(Bot._PP.s187_deadline_due(PK))
            assert.are.equal("close", mode)
            assert.are.equal("pulled", kind, "the slot is at the edge's contact, no hold")
            local res = L.play(b.active)
            assert.is_true(res.d1 < res.d0 - 2, string.format("%.1f -> %.1f", res.d0, res.d1))
        end
    )

    it("the same rounds with the deadline off: Thundersteps holds where it stands", function()
        local b, mark = next_round(only("formup"))
        assert.is_nil(mark)
        local res = L.play(b.active)
        assert.is_true(math.abs(res.d1 - res.d0) < 0.5, string.format("%.1f -> %.1f", res.d0, res.d1))
    end)

    it("the same board, not due (the mark of this round): no close walk, it holds", function()
        local b = L.board("R6_thundersteps", { off = only("formup", "deadline") })
        scope(function()
            Bot._PP.joint(PK, true)
        end)
        assert.is_false(Bot._PP.s187_deadline_due(PK))
        local res = L.play(b.active)
        assert.is_true(math.abs(res.d1 - res.d0) < 0.5, string.format("%.1f -> %.1f", res.d0, res.d1))
    end)
end)

describe("S187 fix round: the form slot and the hold (review MINOR-4, MINOR-5, MINOR-6, M-4)", function()
    after_each(function()
        L.teardown()
    end)

    local function rim_to(p, ed, r)
        return Movement.to_inches(math.sqrt((p[1] - ed.x) ^ 2 + (p[3] - ed.z) ^ 2)) - r - ed.r
    end

    it("the obstacle step-out never stands at or past the old slot's distance (R4, the Mauler)", function()
        L.board("R4_thundersteps", { off = only("formup") })
        local real = Movement.base_obstacle_reason
        local ok, err = pcall(function()
            scope(function()
                local PP = Bot._PP
                local plan = PP.block_plan(PK)
                local old = PP.s187_old_slot_raw(X.CABRA13)
                local r = Movement.to_inches(Movement.base_radius_of(State.units[X.CABRA13]))
                local p0, k0 = PP.s187_form_slot(X.CABRA13, plan, old)
                assert.are.equal("pulled", k0, "fixture")
                local old_rim = rim_to(old, plan.edge, r)
                assert.is_true(rim_to(p0, plan.edge, r) < old_rim - 1, "fixture: pulled in by more than 1")
                -- every cell nearer than the old slot's distance is in a region: the step-out would reach it
                Movement.base_obstacle_reason = function(p)
                    if rim_to(p, plan.edge, r) < old_rim - 1e-6 then
                        return "region"
                    end
                    return nil
                end
                local p, k = PP.s187_form_slot(X.CABRA13, plan, old)
                assert.are.equal("old", k)
                assert.are.same(old, p)
            end)
        end)
        Movement.base_obstacle_reason = real
        assert(ok, err)
    end)

    it("the shooter and the neither branch: walk-and-shoot reach, else two moves, less the slack", function()
        L.board("R4_thundersteps", { off = only("formup") })
        scope(function()
            local PP = Bot._PP
            local plan = PP.block_plan(PK)
            local old = PP.s187_old_slot_raw(X.CABRA13)
            local r = Movement.to_inches(Movement.base_radius_of(State.units[X.CABRA13]))
            local real = PP.snapshot
            local function as(fields)
                PP.snapshot = function(...)
                    local s = real(...)
                    local me = {}
                    for k, v in pairs(s.by_uid[X.CABRA13]) do
                        me[k] = v
                    end
                    for k, v in pairs(fields) do
                        me[k] = v
                    end
                    return { list = s.list, by_uid = setmetatable({ [X.CABRA13] = me }, { __index = s.by_uid }) }
                end
                -- (no region and no edge in the way: the distance itself is read)
                local ro, rb = Movement.base_obstacle_reason, Movement.base_in_bounds
                Movement.base_obstacle_reason = function()
                    return nil
                end
                Movement.base_in_bounds = function()
                    return true
                end
                local ok, p, k = pcall(PP.s187_form_slot, X.CABRA13, plan, old)
                Movement.base_obstacle_reason, Movement.base_in_bounds = ro, rb
                PP.snapshot = real
                assert(ok, p)
                return p, k
            end
            local slack = Bot.TUNE.JOINT_STRIKE_SLACK
            local p, k = as({ can_melee = false, can_shoot = true, shot = 7 })
            assert.are.equal("pulled", k)
            assert.is_near(7 - slack, rim_to(p, plan.edge, r), 1e-6)
            p, k = as({ can_melee = false, can_shoot = false, spd = 4 })
            assert.are.equal("pulled", k)
            assert.is_near(2 * 4 - slack, rim_to(p, plan.edge, r), 1e-6)
        end)
    end)

    it("not leading only: ahead (38 - 20), no form slot, no hold, and the stage parks (R6, R7)", function()
        for _, name in ipairs({ "R6_thundersteps", "R7_thundersteps" }) do
            L.board(name, { off = ALL, mastery = { player1 = 38, player2 = 20 } })
            local old = scope(function()
                return { Bot._PP.block_slot(X.T3), Bot._PP.block_close(PK), Bot._PP.reposition_moves(X.T3) }
            end)
            L.teardown()
            L.board(name, { off = only("formup"), mastery = { player1 = 38, player2 = 20 } })
            local new = scope(function()
                local _, kind = Bot._PP.s187_slot(X.T3)
                assert.is_true(Bot._PP.race(PK).ahead, "fixture: ahead")
                return { Bot._PP.block_slot(X.T3), Bot._PP.block_close(PK), Bot._PP.reposition_moves(X.T3), kind }
            end)
            L.teardown()
            assert.is_nil(new[4], name .. ": no form-up kind")
            assert.is_near(old[1][1], new[1][1], 1e-9)
            assert.is_near(old[1][3], new[1][3], 1e-9)
            assert.are.equal("stage", old[2], name .. ": fixture")
            assert.are.equal(old[2], new[2], name .. ": the stage parks")
            assert.are.equal(#old[3], #new[3])
            for i, m in ipairs(new[3]) do
                assert.is_nil(m.after_end, name .. ": no hold")
                assert.are.same(old[3][i].destination, m.destination)
            end
        end
    end)

    it("the hold: R6 Thundersteps' reposition is still listed, toward its old slot, behind End", function()
        L.board("R6_thundersteps", { off = ALL })
        local old = scope(function()
            return Bot._PP.reposition_moves(X.T3)
        end)
        L.teardown()
        L.board("R6_thundersteps", { off = only("formup") })
        local new = scope(function()
            local _, kind = Bot._PP.s187_slot(X.T3)
            assert.are.equal("hold", kind, "fixture")
            return Bot._PP.reposition_moves(X.T3)
        end)
        assert.are.equal(1, #old, "fixture: the old walk back")
        assert.are.equal(1, #new)
        assert.is_true(new[1].after_end)
        assert.is_near(old[1].destination[1], new[1].destination[1], 1e-9)
        assert.is_near(old[1].destination[3], new[1].destination[3], 1e-9)
    end)

    it("every held unit's reposition is the one the keys-off bot lists, behind End (R6, R7 x2)", function()
        -- (the drift review's m1: a hold must not take a destination away from the agent's list; the held
        -- reposition walks toward the OLD slot, the keys-off goal -- toward its own spot it lists another or none)
        local held = 0
        for _, name in ipairs({ "R6_thundersteps", "R7_thundersteps", "R7_berserker16" }) do
            L.board(name, { off = ALL })
            local old = scope(function()
                local o = {}
                for uid, u in pairs(State.units) do
                    if u.owner == PK then
                        o[uid] = Bot._PP.reposition_moves(uid)
                    end
                end
                return o
            end)
            L.teardown()
            L.board(name, { off = only("formup") })
            scope(function()
                for uid, u in pairs(State.units) do
                    if u.owner == PK then
                        local _, kind = Bot._PP.s187_slot(uid)
                        if kind == "hold" then
                            local new = Bot._PP.reposition_moves(uid)
                            assert.are.equal(#old[uid], #new, name .. " " .. uid)
                            for i, m in ipairs(new) do
                                held = held + 1
                                assert.is_true(m.after_end, name .. " " .. uid)
                                assert.is_near(old[uid][i].destination[1], m.destination[1], 1e-9)
                                assert.is_near(old[uid][i].destination[3], m.destination[3], 1e-9)
                            end
                        end
                    end
                end
            end)
            L.teardown()
        end
        assert.is_true(held >= 4, "fixture: held units with a reposition: " .. held)
    end)

    it("the hold is the form-up's only: a unit merely standing on its slot (not a form-up hold) is not held", function()
        -- (review MINOR-5: the slot test alone held an exempt aura / Protection unit and a unit on its old slot.
        -- Stubbed: Thundersteps' slot is its own spot, and the form-up reads it "old" / exempt.)
        for _, kind in ipairs({ "old", false }) do
            L.board("R6_thundersteps", { off = only("formup") })
            local PP = Bot._PP
            local real_slot, real_s187 = PP.block_slot, PP.s187_slot
            local u = State.units[X.T3]
            local here = { u.position[1], u.position[2], u.position[3] }
            PP.block_slot = function(uid)
                if uid == X.T3 then
                    return { here[1], here[2], here[3] }
                end
                return real_slot(uid)
            end
            PP.s187_slot = function(uid)
                if uid == X.T3 then
                    return { here[1], here[2], here[3] }, kind or nil
                end
                return real_s187(uid)
            end
            local ok, res = pcall(scope, function()
                return PP.reposition_moves(X.T3)
            end)
            PP.block_slot, PP.s187_slot = real_slot, real_s187
            assert(ok, res)
            assert.is_true(#res >= 1, "fixture: a reposition is found")
            assert.is_nil(res[1].after_end, tostring(kind))
            L.teardown()
        end
    end)

    it(
        "a reused plan's edge is this decision's nearest enemy, not the first plan's (R7, the Revenant moves 1)",
        function()
            L.board("R7_thundersteps", { off = only("formup") })
            local p1 = scope(function()
                return Bot._PP.block_plan(PK)
            end)
            local rv = State.units[X.REV14].position
            rv[1] = rv[1] + 1.0
            local p2 = scope(function()
                return Bot._PP.block_plan(PK)
            end)
            assert.is_true(p2.reused, "fixture: the plan is reused")
            assert.is_near(-0.9, p1.edge.x, 1e-9)
            assert.is_near(rv[1], p2.edge.x, 1e-9)
            assert.is_near(rv[3], p2.edge.z, 1e-9)
        end
    )
end)

-- =====================================================================================================================
-- S187 fix round 2: cover for the pieces the independent verifier found unpinned (REPORT_s187_verify section 3)
-- =====================================================================================================================

describe("S187 fix round 2: the weighed readers, each by its behaviour (verifier A4, A5, A6, A14, A15)", function()
    after_each(function()
        L.teardown()
    end)

    -- R7 Thundersteps (a king: Seeker + relic) behind 20-36 with L = 0.75: its plain value is 123.5 (the +100
    -- the enemy's winning kill), weighed 48.5. A king survive s = 0.9 is set and the gain is put halfway between
    -- the weighed and the plain price, gain = (48.5 + 123.5) / 2 x (1 - s): the weighed reader lets the strike
    -- through, a plain one refuses it.
    local S = 0.9
    local GAIN = (48.5 + 123.5) / 2 * (1 - S)
    local function prices()
        local PP = Bot._PP
        local w, p = PP.value_at_risk(X.T3, true), PP.value_at_risk(X.T3)
        if Bot.tuned(PK, "price_of_waiting") then
            assert.is_near(48.5, w, 1e-6, "fixture: weighed")
            assert.is_near(123.5, p, 1e-6, "fixture: plain")
        end
        return w, p, GAIN
    end

    it(
        "the S177 open: its veto and a king's price read the weighed value (the open starts; key off it does not)",
        function()
            local function open(off)
                L.board("R7_thundersteps", { off = off })
                local PP = Bot._PP
                local land = Movement.charge_door_landing(X.T3, X.REV14)
                assert.are.equal("table", type(land), "fixture: a door landing on the Revenant")
                local real = PP.s177_followers
                PP.s177_followers = function()
                    return 1
                end
                local ok, res = pcall(scope, function()
                    assert.is_true(PP.roles(X.T3).king and true or false, "fixture: a king")
                    local _, _, gain = prices()
                    return PP.s177_open(X.T3, land, X.REV14, { gain = gain, survive = S, p_kill = 0.3 }) or "none"
                end)
                PP.s177_followers = real
                L.teardown()
                assert(ok, res)
                return res
            end
            assert.are.equal("open: starts the fight", open(only("price_of_waiting")))
            -- (key C off: the plain +100 -- the veto refuses the king's opening)
            assert.are.equal("none", open(ALL))
        end
    )

    it("the S177 join: its veto and a king's price read the weighed value (key off it does not join)", function()
        local function join(off)
            L.board("R7_thundersteps", { off = off })
            local PP = Bot._PP
            local land = Movement.charge_door_landing(X.T3, X.REV14)
            local re, rg, rs = Engagement.is_engaged, Engagement.get_engaged_enemies, PP.s177_split_survive
            -- (the Cabra Mauler #15 already engaged with the Revenant: the fight Thundersteps joins)
            Engagement.is_engaged = function(id)
                return id == X.CABRA15 or id == X.REV14
            end
            Engagement.get_engaged_enemies = function(id)
                if id == X.CABRA15 then
                    return { X.REV14 }
                elseif id == X.REV14 then
                    return { X.CABRA15 }
                end
                return {}
            end
            PP.s177_split_survive = function()
                return S
            end
            local ok, res = pcall(scope, function()
                local _, _, gain = prices()
                local out = { gain = gain }
                return PP.s177_join(X.T3, land, out) or "none"
            end)
            Engagement.is_engaged, Engagement.get_engaged_enemies, PP.s177_split_survive = re, rg, rs
            L.teardown()
            assert(ok, res)
            return res
        end
        assert.are.equal("join: moves into the fight", join(only("price_of_waiting")))
        assert.are.equal("none", join(ALL))
    end)

    it("plan_verdict: a king's risk under a fight plan is the weighed value x (1 - survive)", function()
        L.board("R7_thundersteps", { off = only("price_of_waiting") })
        local PP = Bot._PP
        local real = PP.fight_of
        PP.fight_of = function(uid)
            if uid == X.T3 then
                return {
                    target = X.REV14,
                    survive = { [X.T3] = S },
                    p_kill = 0.5,
                    s187 = true,
                    gain = 4,
                    members = { X.T3 },
                }
            end
            return real(uid)
        end
        local ok, res = pcall(scope, function()
            local w, p = prices()
            local out = PP.plan_verdict(X.T3, { -2.8, 1.1, 7.8 }, "charge", X.REV14, { survive = S, gain = 1 })
            return { out = out, w = w, p = p }
        end)
        PP.fight_of = real
        assert(ok, res)
        assert.is_not_nil(res.out, "fixture: the plan applies")
        assert.are.equal("fight plan (king)", res.out.reason)
        assert.is_near(res.w * (1 - S), res.out.risk, 1e-9)
    end)
end)

describe(
    "S187 fix round 2: the close, the form slot's gates, the order rule (verifier C8 C11 C13 D4 D5 D7 G1)",
    function()
        after_each(function()
            L.teardown()
        end)

        local function rim_to(p, ed, r)
            return Movement.to_inches(math.sqrt((p[1] - ed.x) ^ 2 + (p[3] - ed.z) ^ 2)) - r - ed.r
        end

        -- R6's round decision writes the mark; round 7 of the same game reads it due (as the real-rounds cases).
        local function due_r7()
            local b = L.board("R6_thundersteps", { off = { "price_of_waiting", "bid_keep_unit" } })
            scope(function()
                Bot._PP.joint(PK, true)
            end)
            State.round = 7
            Bot._PP.joint_mem = {}
            assert.is_true(Bot._PP.s187_deadline_due(PK), "fixture: due")
            return b
        end

        it("due: the slot is at base contact of the edge unit (distance 0), not at a strike distance", function()
            due_r7()
            scope(function()
                local PP = Bot._PP
                local plan = PP.block_plan(PK)
                local p, kind = PP.s187_slot(X.T3)
                local r = Movement.to_inches(Movement.base_radius_of(State.units[X.T3]))
                assert.are.equal("pulled", kind)
                assert.is_near(0, rim_to(p, plan.edge, r), 1e-6)
            end)
        end)

        it(
            "the close walk takes the cell nearest its slot (more than 0.6 x SPD of progress, R7 Thundersteps)",
            function()
                due_r7()
                scope(function()
                    local PP = Bot._PP
                    local spd = PP.snapshot().by_uid[X.T3].spd
                    local m = PP.reposition_moves(X.T3)
                    assert.are.equal(1, #m)
                    assert.is_true(
                        m[1].progress > 0.6 * spd,
                        string.format("progress %.2f of SPD %.1f", m[1].progress, spd)
                    )
                end)
            end
        )

        it(
            "the close walk never undoes this activation's step (a step away from the edge: no walk straight back)",
            function()
                local b = due_r7()
                Phases._prompt_activate(PK)
                State.resolve_decision({ unit_id = b.active })
                assert.are.equal(X.T3, State.current_activation and State.current_activation.unit_id, "fixture: active")
                scope(function()
                    local PP = Bot._PP
                    local u = State.units[X.T3]
                    local ed = PP.block_plan(PK).edge
                    local dx, dz = ed.x - u.position[1], ed.z - u.position[3]
                    local len = math.sqrt(dx * dx + dz * dz)
                    local step = Movement.to_tts(1.5)
                    -- (this activation began 1.5" nearer the edge: its move so far stepped AWAY from it)
                    PP.act_from[X.T3] = {
                        act = State.current_activation,
                        game = State.units,
                        x = u.position[1] + dx / len * step,
                        z = u.position[3] + dz / len * step,
                        sig = PP.threat_sig(PK),
                    }
                    local ux, uz = -dx / len, -dz / len
                    for _, m in ipairs(PP.reposition_moves(X.T3)) do
                        local mx, mz = m.destination[1] - u.position[1], m.destination[3] - u.position[3]
                        local ml = math.sqrt(mx * mx + mz * mz)
                        assert.is_true(
                            ml < 1e-9 or (mx * ux + mz * uz) / ml >= Bot.TUNE.MAN_UNDO_COS - 1e-9,
                            "an undo step"
                        )
                    end
                end)
            end
        )

        -- R4's Cabra Mauler #13: a back unit, no aura, no Protection, not a king -- the form-up pulls its slot in.
        local function slot_of(uid, stub)
            L.board("R4_thundersteps", { off = only("formup") })
            local PP = Bot._PP
            local saved = {}
            for k, f in pairs(stub or {}) do
                saved[k] = PP[k]
                PP[k] = f(PP[k])
            end
            local ok, res = pcall(scope, function()
                local p, kind = PP.s187_slot(uid)
                return { p = p, kind = kind, old = PP.s187_old_slot_raw(uid) }
            end)
            for k, f in pairs(saved) do
                PP[k] = f
            end
            L.teardown()
            assert(ok, res)
            return res
        end

        it("PP.s187_slot (the real gate): a back aura unit and a Protection unit keep the old slot, no kind", function()
            local base = slot_of(X.CABRA13)
            assert.are.equal("pulled", base.kind, "fixture: the Mauler is pulled in")
            local aura = slot_of(X.CABRA13, {
                aura_range = function(real)
                    return function(uid)
                        if uid == X.CABRA13 then
                            return 6
                        end
                        return real(uid)
                    end
                end,
            })
            assert.is_nil(aura.kind, "a back aura unit")
            assert.are.same(aura.old, aura.p)
            local prot = slot_of(X.CABRA13, {
                has = function(real)
                    return function(uid, name)
                        if uid == X.CABRA13 and name == "Protection" then
                            return true
                        end
                        return real(uid, name)
                    end
                end,
            })
            assert.is_nil(prot.kind, "a Protection unit")
            assert.are.same(prot.old, prot.p)
            -- (a king with Protection is not exempt: Thundersteps keeps its form-up kind)
            local king = slot_of(X.T3, {
                has = function(real)
                    return function(uid, name)
                        if uid == X.T3 and name == "Protection" then
                            return true
                        end
                        return real(uid, name)
                    end
                end,
            })
            assert.is_not_nil(king.kind, "a king keeps the form-up")
        end)

        it("PP.s187_slot (the real gate): a plan with a go has no form-up slot", function()
            local go = slot_of(X.CABRA13, {
                block_plan = function(real)
                    return function(pk)
                        local plan = real(pk)
                        local c = {}
                        for k, v in pairs(plan or {}) do
                            c[k] = v
                        end
                        c.go = true
                        return c
                    end
                end,
            })
            assert.is_nil(go.kind)
            assert.are.same(go.old, go.p)
        end)

        it(
            "a held reposition behind End does not move the utilities ahead of the point skills (R6 Thundersteps)",
            function()
                -- (S187 fix round: repos_last ignores an after_end reposition -- the menu keeps the order it has
                -- with no move: at 2 AP the point skills before the utilities. Thundersteps is given Pray (a
                -- utility) and Teleport (a point skill, its plan stubbed); keys off its walk back is a reposition
                -- FIRST, and Pray leads)
                local function menu(off)
                    local b = L.board("R6_thundersteps", { off = off })
                    table.insert(State.units[X.T3].skills, { name = "Pray", level = 1 })
                    table.insert(State.units[X.T3].skills, { name = "Teleport", level = 1 })
                    local real = Bot.point_skill_plan
                    Bot.point_skill_plan = function()
                        return { points = { { -6.0, 1.1, 8.0 } }, why = "spec" }
                    end
                    local ok, res = pcall(function()
                        Phases._prompt_activate(PK)
                        State.resolve_decision({ unit_id = b.active })
                        for _ = 1, 6 do
                            local x = State.pending_decision
                            if not x or x.type == "action_choose_action" then
                                break
                            end
                            local a = Bot.decision_answers(x)[1]
                            State.resolve_decision(a.value ~= Bot.NIL and a.value or nil)
                        end
                        local idx = {}
                        for i, a in ipairs(Bot.decision_answers(State.pending_decision)) do
                            idx[tostring(a.label)] = idx[tostring(a.label)] or i
                            if a.after_end then
                                idx.after_end = i
                            end
                        end
                        return idx
                    end)
                    Bot.point_skill_plan = real
                    L.teardown()
                    assert(ok, res)
                    return res
                end
                local on = menu({ "deadline", "price_of_waiting", "bid_keep_unit" })
                assert.is_not_nil(on.after_end, "fixture: the held reposition, behind End")
                assert.is_true(on["skill Teleport"] < on["skill Pray"], "the no-move order: the point skill first")
                local off = menu(ALL)
                assert.is_true(off["skill Pray"] < off["skill Teleport"], "fixture: keys off, a reposition first")
            end
        )

        it("R4 with the keys off: the old decisions, move for move (the pre-S187 bot's own trace)", function()
            -- (verifier 3e: R4 had slot reads only with the keys off, no decision leg. The destinations are the
            -- pre-S187 bot's on this board -- its probe trace, ...\s187_vtools\probe_pre.txt)
            local want = {
                [X.CABRA13] = { { 1.228776, 7.489963 }, { -0.597453, 7.632982 } },
                -- (S193: T3's second move is the old bot's own pick, refused "no path" before; the sub-cell fallback
                -- routes it 7.117" through the 2.51" gap in Astarian Pathways at (-2, 11), base 2.364")
                [X.T3] = { { -0.137874, 8.385573 }, { -0.137874, 13.185573 } },
            }
            for _, uid in ipairs({ X.CABRA13, X.T3 }) do
                L.board("R4_thundersteps", { off = ALL })
                local res = L.play(uid)
                L.teardown()
                local moves = {}
                for _, c in ipairs(res.chosen) do
                    if c.type == "action_choose_action" and type(c.value) == "table" and c.value.action == "move" then
                        moves[#moves + 1] = c.value.destination
                    end
                end
                assert.are.equal(#want[uid], #moves, uid)
                for i, w in ipairs(want[uid]) do
                    assert.is_near(w[1], moves[i][1], 1e-5)
                    assert.is_near(w[2], moves[i][3], 1e-5)
                end
                assert.is_false(res.strike)
            end
            -- (and the Mauler's first move with the form-up on is another: the leg separates the keys)
            L.board("R4_thundersteps", { off = only("formup") })
            local res = L.play(X.CABRA13)
            local first = nil
            for _, c in ipairs(res.chosen) do
                if c.type == "action_choose_action" and type(c.value) == "table" and c.value.action == "move" then
                    first = c.value.destination
                    break
                end
            end
            assert.is_true(
                first == nil or math.abs(first[1] - 1.228776) > 1e-3 or math.abs(first[3] - 7.489963) > 1e-3,
                "formup on moves elsewhere"
            )
        end)
    end
)
