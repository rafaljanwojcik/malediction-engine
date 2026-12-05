-- Learned policy: try-and-roll-back (scripts/bot_match/branch.lua), the position value in Lua
-- (scripts/bot_match/value.lua) and the look-ahead seat (recorder.lua apply_lookahead).
--
-- The value fixture (spec/fixtures/policy_value/) is a TINY tree V written by study9.py --tiny-fixture (8
-- trees of depth 3 per head; not the real model) with 12 real holdout positions and LightGBM's own scores.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local B = Game.Branch
local V = Game.Value
local P = Game.Policy
local FIX = "spec/fixtures/policy_value"

local real_random, real_seed = math.random, math.randomseed

local function kind_of(a)
    local v = a and a.value
    if v == "end" then
        return "end"
    end
    return type(v) == "table" and v.action or nil
end

---Play until the first bot action menu whose answer list offers `kind` (the list read inside a snapshot, so
---asking for it changes nothing); returns the menu's item, or nil.
local function menu_offering(kind, seed, rounds)
    local found, asked = nil, {}
    Game.play_one({
        seed = seed,
        p1 = { seeker = "sigrith", level = "hard" },
        p2 = { seeker = "thundersteps", level = "hard" },
        max_rounds = rounds or 3,
        -- the search is not a timing test: no CPU deadline. A snapshot walks everything reachable from _G, and
        -- late in a full (shuffled) suite that is every earlier spec's state too: one per tick then ran this
        -- search past play_one's 60 s deadline (outcome "timeout") before a rarer kind was offered.
        deadline_s = 1e9,
        freeze = function()
            if found then
                return true
            end
            local d = State.pending_decision
            if not (d and d.type == "action_choose_action" and State.bot_players[d.player_key]) then
                return false
            end
            -- each menu is asked once (it stays pending for several ticks)
            if asked[d] then
                return false
            end
            asked[d] = true
            local item = { kind = "decision", decision = d, pk = d.player_key }
            local s = B.take({ Game })
            local list = Bot.answers(item)
            B.restore(s)
            for _, a in ipairs(list) do
                if kind_of(a) == kind and not a.tried then
                    found = item
                    return true
                end
            end
            return false
        end,
    })
    return found
end

local function card_db_digest()
    local keys = {}
    for k in pairs(CARD_DB) do
        keys[#keys + 1] = k
    end
    table.sort(keys)
    local parts = {}
    local function ser(v, depth)
        if type(v) ~= "table" or depth > 3 then
            return tostring(v)
        end
        local ks = {}
        for k in pairs(v) do
            ks[#ks + 1] = tostring(k)
        end
        table.sort(ks)
        local out = {}
        for _, k in ipairs(ks) do
            out[#out + 1] = k .. "=" .. ser(v[k] ~= nil and v[k] or v[tonumber(k)], depth + 1)
        end
        return "{" .. table.concat(out, ",") .. "}"
    end
    for _, k in ipairs(keys) do
        parts[#parts + 1] = k .. ser(CARD_DB[k], 0)
    end
    return table.concat(parts, ";")
end

describe("learned policy: try a candidate and roll back", function()
    before_each(function()
        _tts_mock.snapshot()
        B.install_rng()
    end)
    after_each(function()
        math.random, math.randomseed = real_random, real_seed -- luacheck: ignore 122
        B.installed = false
        B.static_ok = false
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
    end)

    for _, kind in ipairs({ "attack", "charge", "spell", "end", "move" }) do
        it("a branch that plays " .. kind .. " runs to the end of the activation and the restore is exact", function()
            local item = nil
            for _, seed in ipairs({ 7, 21, 3, 11, 5 }) do
                item = menu_offering(kind, seed, 4)
                if item then
                    break
                end
            end
            assert.is_table(item, "precondition: a menu offering " .. kind)
            local d = item.decision
            local uid = State.current_activation.unit_id
            local s0 = B.take({ Game })
            local before = B.digest()
            local real = Bot.answers
            Bot.answers = function(it)
                local l = real(it)
                if it and it.decision == d then
                    for i, a in ipairs(l) do
                        if kind_of(a) == kind and not a.tried then
                            table.insert(l, 1, table.remove(l, i))
                            break
                        end
                    end
                end
                return l
            end
            local draws = B.RNG.draws
            local ticks = B.play_to_end(uid)
            local after = B.digest()
            local rolled = B.RNG.draws ~= draws
            local rng_after_a = B.RNG.s
            B.restore(s0)
            assert.are.equal(real, Bot.answers, "the override is undone by the restore")
            assert.are.equal(before, B.digest(), "the menu's state is back")
            -- every table's contents and every upvalue the snapshot holds are back, not only what the digest reads
            local s1 = B.take({ Game })
            local bad = 0
            for id, u in pairs(s0.ups) do
                local w = s1.ups[id]
                if w and w[3] ~= u[3] and not (w[3] ~= w[3] and u[3] ~= u[3]) then
                    bad = bad + 1
                end
            end
            for t, rec in pairs(s0.tables) do
                local now = s1.tables[t]
                if now then
                    for k, v in pairs(rec[1]) do
                        if now[1][k] ~= v and not (v ~= v and now[1][k] ~= now[1][k]) then
                            bad = bad + 1
                        end
                    end
                    for k in pairs(now[1]) do
                        if rec[1][k] == nil then
                            bad = bad + 1
                        end
                    end
                end
            end
            assert.are.equal(0, bad, "upvalues and table entries differing after the restore")
            assert.is_true(ticks >= 1)
            if kind ~= "end" then
                assert.are_not.equal(before, after, "the branch changed the board")
            end
            if kind == "attack" then
                assert.is_true(rolled, "an attack rolls the dice")
                -- the same branch under another dice seed (the K-seed average) restores as well
                local s_before = B.RNG.s
                B.offset(1)
                assert.are_not.equal(s_before, B.RNG.s, "the offset moves the dice stream")
                local draws2 = B.RNG.draws
                Bot.answers = function(it)
                    local l = real(it)
                    if it and it.decision == d then
                        for i, a in ipairs(l) do
                            if kind_of(a) == "attack" and not a.tried then
                                table.insert(l, 1, table.remove(l, i))
                                break
                            end
                        end
                    end
                    return l
                end
                B.play_to_end(uid)
                assert.is_true(B.RNG.draws ~= draws2)
                assert.are_not.equal(rng_after_a, B.RNG.s, "another seed, another dice sequence")
                B.restore(s0)
                assert.are.equal(before, B.digest())
            end
        end)
    end

    it("the static tables are never written by a branch, so skipping them keeps the restore exact", function()
        local item = menu_offering("attack", 7, 4) or menu_offering("move", 7, 4)
        assert.is_table(item)
        local uid = State.current_activation.unit_id
        local cdb = card_db_digest()
        local s_full = B.take({ Game })
        local n_full = s_full.stats.tables
        B.static_ok = true
        local s0 = B.take({ Game })
        assert.is_true(s0.stats.tables < n_full, "precondition: the static tables are skipped")
        local before = B.digest()
        B.play_to_end(uid)
        assert.are.equal(cdb, card_db_digest(), "CARD_DB is unchanged by a branch")
        B.restore(s0)
        assert.are.equal(before, B.digest())
    end)
end)

describe("learned policy: the position value in Lua", function()
    it("scores real recorded positions exactly as LightGBM does", function()
        local model = V.load(P, FIX)
        local rows = dofile(FIX .. "/positions.lua")
        assert.is_true(#rows >= 12, "precondition: real positions")
        local worst = 0
        for _, r in ipairs(rows) do
            local seekers =
                { [r.seat] = r.own_seeker, [(r.seat == "player1") and "player2" or "player1"] = r.opp_seeker }
            local f, d = V.inputs(r.position, r.seat, r.claims, seekers, model.profiles)
            d.round = r.round
            local rem = P.score(model.remain, f, d)
            local won = P.score(model.won, f, d)
            worst = math.max(worst, math.abs(rem - r.want_remain), math.abs(won - r.want_won_logit))
        end
        assert.is_true(worst <= 1e-6, "max |Lua - LightGBM| = " .. worst)
    end)

    it("computes every position aggregate exactly as Python does", function()
        local rows = dofile(FIX .. "/positions.lua")
        local n = 0
        for _, r in ipairs(rows) do
            local f = V.features(r.position, r.seat, r.claims)
            for k, want in pairs(r.want_features) do
                n = n + 1
                local got = f[k]
                assert.is_number(got, k)
                local same = (got ~= got and want ~= want) or math.abs(got - want) <= 1e-9
                assert.is_true(same, k .. ": Lua " .. tostring(got) .. ", Python " .. tostring(want))
            end
        end
        assert.is_true(n >= 12 * 40, "precondition: every aggregate of every position compared: " .. n)
    end)

    it("never reads the opponent's hidden fields", function()
        local rows = dofile(FIX .. "/positions.lua")
        local r = rows[1]
        local seat = r.seat
        local opp = (seat == "player1") and "player2" or "player1"
        local plain = V.features(r.position, seat, r.claims)
        local trapped = {}
        for k, v in pairs(r.position) do
            trapped[k] = v
        end
        trapped.players = { [seat] = r.position.players[seat] }
        local real = r.position.players[opp]
        trapped.players[opp] = setmetatable({}, {
            __index = function(_, k)
                if V.FORBIDDEN_OPP[k] then
                    error("read the opponent's " .. tostring(k))
                end
                return real[k]
            end,
        })
        local got = V.features(trapped, seat, r.claims)
        for k, v in pairs(plain) do
            assert.is_true(got[k] == v or (got[k] ~= got[k] and v ~= v), k)
        end
        assert.has_error(function()
            V.side(r.position, seat, "opp", "hand")
        end)
        assert.has_error(function()
            V.side(r.position, seat, "opp", "deck_order")
        end)
    end)
end)

describe("learned policy: the look-ahead seat", function()
    before_each(function()
        _tts_mock.snapshot()
        B.install_rng()
    end)
    after_each(function()
        math.random, math.randomseed = real_random, real_seed -- luacheck: ignore 122
        B.installed = false
        if State then
            State.bot_players = {}
            State.pending_decision = nil
        end
        _tts_mock.restore()
    end)

    local function game(leak)
        local trace = {}
        local real = Bot._act
        Bot._act = function(item, ans, ...)
            trace[#trace + 1] = tostring(item and item.pk)
                .. " "
                .. tostring(ans and ans.label)
                .. " "
                .. Bot.fingerprint()
            return real(item, ans, ...)
        end
        local r = Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            lookahead = { player1 = { dir = FIX, K = 2, N = 1, leak = leak, debug = true } },
        })
        Bot._act = real
        return r, trace
    end

    it("plays its menus by branch values, restores every one exactly, and replays identically", function()
        -- in-process reproducibility is the purity check's: deterministic mode (Game.set_deterministic)
        Game.set_deterministic(true)
        -- a warm-up game first, as the purity check does (per-process counters a first game still moves)
        game("full")
        B.installed = false
        B.install_rng()
        local r1, t1 = game("full")
        assert.is_table(r1.lookahead)
        local la = r1.lookahead
        assert.is_true(la.decisions >= 3, "look-ahead decisions: " .. tostring(la.decisions))
        assert.are.equal(0, la.faults)
        assert.are.equal(0, la.digest_violations, "every menu's state is back after its branches")
        assert.is_true(la.branches >= la.decisions)
        local n = 0
        for _, c in pairs(la.picks) do
            n = n + c
        end
        assert.are.equal(la.decisions, n)
        B.installed = false
        B.install_rng()
        local _, t2 = game("full")
        assert.are.equal(#t1, #t2)
        Game.set_deterministic(false)
        for i = 1, #t1 do
            assert.are.equal(t1[i], t2[i], "step " .. i)
        end
    end)

    it("plays the candidate whose branch value is highest, every candidate of the menu valued", function()
        local rows = {}
        local r = Game.play_one({
            seed = 21,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            lookahead = { player1 = { dir = FIX, K = 1, N = 2 } },
            record = {
                sink = function(row)
                    rows[#rows + 1] = row
                end,
                run = "spec",
                game = 1,
            },
        })
        assert.is_table(r.lookahead)
        local n = 0
        for _, row in ipairs(rows) do
            if row.kind == "decision" and row.seat == "player1" and row.policy then
                n = n + 1
                local scored, best, bot = 0, -math.huge, nil
                for _, c in ipairs(row.candidates) do
                    if c.policy_score then
                        scored = scored + 1
                        best = math.max(best, c.policy_score)
                    end
                    if c.i == row.bot_pick then
                        bot = c
                    end
                end
                assert.is_true(scored >= 2, "decision " .. row.n .. ": " .. scored .. " candidates valued")
                local play = nil
                for _, c in ipairs(row.candidates) do
                    if c.i == row.policy_play then
                        play = c
                    end
                end
                assert.are.equal(best, play.policy_score, "decision " .. row.n .. " plays the best value")
                if bot and bot.policy_score == best then
                    assert.are.equal(row.bot_pick, row.policy_play, "a tie keeps the bot's own answer")
                end
            end
        end
        assert.is_true(n >= 3, "precondition: look-ahead decisions")
    end)

    it("leak = own answers the opponent's reactions inside a branch with decline", function()
        local r = game("own")
        assert.are.equal(0, r.lookahead.opp_reactions)
        assert.are.equal(0, r.lookahead.faults)
    end)

    it("values the after-position from the seat to act next, negated when that is the opponent", function()
        local seen = {}
        local h = Game.Recorder.install({
            emit = function() end,
            lookahead = { player1 = { value = {} } },
            branch_lib = B,
            policy_lib = P,
            value_lib = {
                value = function(_, _, pos, seat)
                    seen[#seen + 1] = seat
                    assert.is_table(pos.players[seat].hand, "the position is built for the seat to act")
                    assert.is_nil(pos.players[(seat == "player1") and "player2" or "player1"].hand)
                    return 5
                end,
            },
        })
        Game.play_one({
            seed = 7,
            p1 = { seeker = "sigrith", level = "hard" },
            p2 = { seeker = "thundersteps", level = "hard" },
            max_rounds = 1,
            freeze = function()
                return true
            end,
        })
        local saved = State.active_player
        State.game_result = nil
        State.active_player = "player2"
        assert.are.equal(-5, h._la_value("player1"))
        assert.are.equal("player2", seen[#seen])
        State.active_player = "player1"
        assert.are.equal(5, h._la_value("player1"))
        assert.are.equal("player1", seen[#seen])
        State.active_player = saved
        h.stop()
    end)

    it("depth 2 plays through the opponent's answering activation and the restore is still exact", function()
        local item = menu_offering("move", 7, 4)
        assert.is_table(item)
        local me = item.pk
        local uid = State.current_activation.unit_id
        local s0 = B.take({ Game })
        local before = B.digest()
        B.play_to_end(uid)
        local _, replied = B.play_to_reply(me)
        assert.is_true(replied or State.game_result ~= nil, "an opponent activation was played")
        B.restore(s0)
        assert.are.equal(before, B.digest())
        local s1 = B.take({ Game })
        local bad = 0
        for id, u in pairs(s0.ups) do
            local w = s1.ups[id]
            if w and w[3] ~= u[3] and not (w[3] ~= w[3] and u[3] ~= u[3]) then
                bad = bad + 1
            end
        end
        for t, rec in pairs(s0.tables) do
            local now = s1.tables[t]
            if now then
                for k, v in pairs(rec[1]) do
                    if now[1][k] ~= v and not (v ~= v and now[1][k] ~= now[1][k]) then
                        bad = bad + 1
                    end
                end
                for k in pairs(now[1]) do
                    if rec[1][k] == nil then
                        bad = bad + 1
                    end
                end
            end
        end
        assert.are.equal(0, bad, "upvalues and table entries differing after a depth-2 restore")
    end)

    it("depth 2 chooses among the top M by depth-1 value (the bot's own answer in), by the depth-2 value", function()
        local M = 2
        local function check(seed)
            local rows = {}
            local r = Game.play_one({
                seed = seed,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                -- S192: the old setup's boards (setup v2 off for both seats): the constructed depth-1 / depth-2
                -- disagreement below was found on them; this case tests the look-ahead, not setup
                flags = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } },
                max_rounds = 2,
                deadline_s = 1e9,
                lookahead = { player1 = { dir = FIX, K = 1, N = 2, depth = 2, M = M, debug = true } },
                record = {
                    sink = function(row)
                        rows[#rows + 1] = row
                    end,
                    run = "spec",
                    game = 1,
                },
            })
            local la = r.lookahead
            assert.are.equal(0, la.faults)
            assert.are.equal(0, la.digest_violations)
            assert.is_true(la.d2_decisions >= 3, "depth-2 decisions: " .. tostring(la.d2_decisions))
            local changed = 0
            for _, row in ipairs(rows) do
                if row.kind == "decision" and row.seat == "player1" and row.policy then
                    local deep, one, in_deep = {}, {}, {}
                    for _, c in ipairs(row.candidates) do
                        if c.policy_score1 then
                            one[#one + 1] = c
                        end
                        if c.policy_score then
                            deep[#deep + 1] = c
                            in_deep[c.i] = true
                        end
                    end
                    local tag = "seed " .. seed .. " decision " .. row.n
                    assert.is_true(#deep >= 1 and #deep <= M + 1, tag .. ": " .. #deep .. " at depth 2")
                    assert.is_true(in_deep[row.bot_pick] == true, tag .. ": the bot's own answer at depth 2")
                    local function best(list, key)
                        local b = nil
                        for _, c in ipairs(list) do
                            if c.i == row.bot_pick then
                                b = c
                            end
                        end
                        for _, c in ipairs(list) do
                            if not b or c[key] > b[key] then
                                b = c
                            end
                        end
                        return b
                    end
                    local b1 = best(one, "policy_score1")
                    table.sort(one, function(a, b)
                        if a.policy_score1 ~= b.policy_score1 then
                            return a.policy_score1 > b.policy_score1
                        end
                        return a.i < b.i
                    end)
                    for k = 1, math.min(M, #one) do
                        assert.is_true(in_deep[one[k].i] == true, tag .. ": depth-1 rank " .. k .. " at depth 2")
                    end
                    local b2 = best(deep, "policy_score")
                    assert.are.equal(b2.i, row.policy_play, tag .. " plays the best depth-2 value")
                    if b2.i ~= b1.i then
                        changed = changed + 1
                    end
                end
            end
            assert.are.equal(changed, la.d2_changed)
            return changed
        end
        check(21)
        -- a constructed case where depth 1 and depth 2 disagree: a value that reads only health (own minus the
        -- opponent's) ties every pure move at depth 1 (the tie keeps the bot's own answer) and separates them
        -- once the opponent's reply has struck -- so depth 2 changes picks
        local real = V.value
        V.value = function(_, _, pos, seat)
            local d = 0
            for _, u in ipairs(pos.units or {}) do
                d = d + ((u.owner == seat) and 1 or -1) * (tonumber(u.hp) or 0)
            end
            return d, 0, 0
        end
        local ok, total = pcall(function()
            local t = 0
            for _, seed in ipairs({ 21, 7, 3 }) do
                t = t + check(seed)
                if t >= 1 then
                    break
                end
            end
            return t
        end)
        V.value = real
        assert.is_true(ok, tostring(total))
        assert.is_true(total >= 1, "precondition: depth 2 changed a depth-1 pick")
    end)

    it("depth 2 with leak = own lets the opponent play no card from its hidden hand inside a branch", function()
        local function hand_plays(leak)
            local r = Game.play_one({
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                max_rounds = 4,
                deadline_s = 1e9,
                lookahead = { player1 = { dir = FIX, K = 1, N = 0, depth = 2, M = 1, leak = leak } },
            })
            assert.are.equal(0, r.lookahead.faults)
            return r.lookahead.opp_hand_plays
        end
        assert.is_true(hand_plays("full") > 0, "precondition: the opponent plays cards in its branch activations")
        B.installed = false
        B.install_rng()
        assert.are.equal(0, hand_plays("own"))
    end)

    it("every branch rolls on another dice stream than the real game's continuation (true_dice: the same)", function()
        local function starts(true_dice)
            local real_take, real_play = B.take, B.play_to_end
            local menu_s, seen = nil, {}
            -- `seen` is reachable from the spy's upvalues: kept out of the snapshot, or every restore empties it
            B.take = function(roots, skip, ...)
                menu_s = B.RNG.s
                skip = skip or {}
                skip[seen] = true
                return real_take(roots, skip, ...)
            end
            B.play_to_end = function(...)
                seen[#seen + 1] = (B.RNG.s == menu_s)
                return real_play(...)
            end
            local ok, err = pcall(Game.play_one, {
                seed = 7,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                max_rounds = 1,
                deadline_s = 1e9,
                lookahead = { player1 = { dir = FIX, K = 1, N = 1, true_dice = true_dice } },
            })
            B.take, B.play_to_end = real_take, real_play
            assert.is_true(ok, tostring(err))
            return seen, err
        end
        local off, r_off = starts(false)
        assert.is_true(#off >= 3, "precondition: branches " .. #off)
        assert.are.equal(r_off.lookahead.branches, #off)
        for i, same in ipairs(off) do
            assert.is_false(same, "branch " .. i .. " starts on the real game's dice")
        end
        B.installed = false
        B.install_rng()
        local on = starts(true)
        local any = false
        for _, same in ipairs(on) do
            any = any or same
        end
        assert.is_true(any, "true_dice: a branch rolls the real game's own continuation")
    end)
end)
