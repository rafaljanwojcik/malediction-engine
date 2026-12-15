-- Learned policy, stage 0 (docs/specs/learned_policy_options.md section 4):
-- the harness's decision record, scripts/bot_match/recorder.lua
-- (schema: scripts/policy/README.md).
--
-- What it must hold: one row per "where does this unit end up" decision of a
-- bot seat, with its candidates, flat numeric features and the one played;
-- the deciding seat's own hand by name and the opponent's never; and play
-- exactly as without the recorder -- the same answers AND the same bot
-- memories, step by step over a real deterministic game segment -- unless
-- exploration is switched on.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")
local Rec = Game.Recorder

local KINDS = { move = true, charge = true, shift = true }
local NO_MOVE = { ["end"] = true, attack = true, skill = true, spell = true, other = true }
local SOURCES = { offered = true, raw = true, wide = true }

local function in_list(list, x)
    for _, v in ipairs(list) do
        if v == x then
            return true
        end
    end
    return false
end

---A short recorded Hard-vs-Normal game; returns its result and its rows.
local function recorded_game(extra)
    local rows = {}
    local o = {
        seed = 7,
        -- S185 (amended on purpose): the seed's game as it was written against -- played on the old engine's
        -- chords across Hazardous terrain (the harness key "s185_route"); on the routing engine its 3 rounds
        -- end with no defeat, and this case needs one
        p1 = { seeker = "sigrith", level = "hard", off = { s185_route = true } },
        p2 = { seeker = "thundersteps", level = "normal", off = { s185_route = true } },
        -- S246 (a charge may sidestep obstacles inside its traced line): 3 rounds of this seed end with no defeat
        -- now; the 4th has one
        max_rounds = 4,
        -- S192: and on the old setup's board (the hard seat places by SetupEval otherwise): on the S192 board the
        -- 3 rounds reach a defeat in one run order and not in another (busted --shuffle --seed=725209861)
        flags = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } },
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
    local r = Game.play_one(o)
    return r, rows
end

---Play until the first action menu of a bot seat for which `want` holds, and stop there.
local function at_menu(want)
    -- S187 (amended): the seed-7 game is played with the S187 play keys off -- they move its units, and the
    -- menus the cases below look for (an enemy already acted, round 2+) are properties of that board
    local off = {}
    for _, k in ipairs(Bot.S187_KEYS or {}) do
        off[k] = true
    end
    local r = Game.play_one({
        seed = 7,
        p1 = { seeker = "sigrith", level = "hard", off = off },
        p2 = { seeker = "thundersteps", level = "hard", off = off },
        -- S194: on the old setup's board (setup v2 off): the cases are properties of it, and the
        -- default setup changed (SetupEval's sub-cells and checked closing moves)
        flags = { player1 = { setup_v2 = false }, player2 = { setup_v2 = false } },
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

local function shape1(a)
    local v = a.value
    if type(v) == "table" then
        local dest = type(v.destination) == "table" and string.format("%.4f,%.4f", v.destination[1], v.destination[3])
            or ""
        v = tostring(v.action) .. "|" .. tostring(v.target_id) .. "|" .. tostring(v.skill_name) .. "|" .. dest
    end
    return tostring(a.label) .. "=" .. tostring(v)
end

local function shape(list)
    local t = {}
    for i, a in ipairs(list) do
        t[i] = shape1(a)
    end
    return t
end

local function fresh_answers(item)
    Bot._H.reset()
    return Bot.answers(item)
end

local digest = Rec.memory_digest

---One deterministic game, every delivered answer traced with the bot's memories.
local function traced(record)
    local tr = {}
    Rec.mark_stale() -- the finished game's tables read "<old-state>"
    local real = Bot._act
    Bot._act = function(item, ans, ...)
        local act = State.current_activation
        table.insert(tr, {
            step = tostring(item.pk) .. " " .. shape1(ans) .. " " .. tostring(act and act.unit_id),
            fp = Bot.fingerprint(),
            mem = digest(),
        })
        return real(item, ans, ...)
    end
    local o = {
        seed = 21,
        p1 = { seeker = "griza", level = "hard" },
        p2 = { seeker = "auric", level = "normal" },
        max_rounds = 2,
    }
    if record then
        o.record = { sink = function() end, run = "spec", game = 1 }
    end
    local r = Game.play_one(o)
    Bot._act = real
    return tr, r
end

describe("learned policy stage 0: the decision record", function()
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

    describe("a recorded game", function()
        local res, rows, fire_before, fire_after
        setup(function()
            _tts_mock.snapshot()
            fire_before = { Events.fire, Events.fire_ordered, Events.fire_async, Bot._act, Bot.answers }
            res, rows = recorded_game()
            fire_after = { Events.fire, Events.fire_ordered, Events.fire_async, Bot._act, Bot.answers }
            _tts_mock.restore()
        end)

        it("leaves no wrapper behind", function()
            for i = 1, #fire_before do
                assert.are.equal(fire_before[i], fire_after[i], "wrapper " .. i)
            end
        end)

        it("writes the game row, decision rows, the outcome trail and the result, in order", function()
            assert.is_true(res.outcome == "win" or res.outcome == "capped", tostring(res.reason))
            assert.are.equal("game", rows[1].kind)
            assert.are.same(Rec.ZERO_DEFAULT, rows[1].zero_default)
            assert.are.equal("result", rows[#rows].kind)
            local kinds, last = {}, 0
            for _, r in ipairs(rows) do
                kinds[r.kind] = (kinds[r.kind] or 0) + 1
                assert.is_true(r.seq > last, "seq rises")
                last = r.seq
                assert.are.equal("spec", r.run)
            end
            assert.is_true((kinds.decision or 0) >= 10, "decisions: " .. tostring(kinds.decision))
            assert.is_true((kinds.round_end or 0) >= 1, "a round end")
            assert.is_true((kinds.defeat or 0) >= 1, "a defeat (the seed must have one)")
            assert.are.equal(kinds.decision, res.record.decisions)
            assert.are.equal(#rows, res.record.rows)
            assert.are.equal(0, res.record.faults, tostring(res.record.last_fault))
            local re = nil
            for _, r in ipairs(rows) do
                if r.kind == "round_end" then
                    re = r
                    break
                end
            end
            assert.are.equal(1, re.round)
            assert.is_number(re.seats.player1.mastery)
            assert.is_table(re.units)
        end)

        it("every decision row has its ids, candidates with flat numeric features, and one played", function()
            local n = 0
            for _, r in ipairs(rows) do
                if r.kind == "decision" then
                    n = n + 1
                    assert.are.equal(n, r.n)
                    assert.are.equal(7, r.seed)
                    assert.is_truthy(r.seat == "player1" or r.seat == "player2")
                    assert.is_string(r.unit)
                    assert.is_number(r.round)
                    assert.is_table(r.position)
                    assert.is_table(r.dfeat)
                    assert.is_true(r.menu_seq < r.seq, "the menu comes before the row")
                    for k, v in pairs(r.dfeat) do
                        assert.is_number(v, "dfeat " .. k)
                    end
                    local no_moves, movers, seen_nm = 0, 0, {}
                    for i, c in ipairs(r.candidates) do
                        assert.are.equal(i, c.i)
                        assert.is_true(SOURCES[c.source] == true, tostring(c.source))
                        assert.is_number(c.x)
                        assert.is_number(c.z)
                        assert.is_table(c.f)
                        assert.is_nil(c.feature_fault)
                        assert.is_nil(c.f.path_len, "no feature names the candidate's source")
                        for k, v in pairs(c.f) do
                            assert.is_number(v, "feature " .. k)
                            if in_list(Rec.ZERO_DEFAULT, k) then
                                assert.are_not.equal(0, v, "a zero-default 0 is left out: " .. k)
                            end
                        end
                        if c.no_move then
                            assert.is_true(NO_MOVE[c.kind] == true, tostring(c.kind))
                            assert.is_nil(seen_nm[c.kind], "one candidate per no-move kind")
                            seen_nm[c.kind] = true
                            no_moves = no_moves + 1
                            assert.are.equal("no_move", c.group)
                            -- not relocating: the unit's own spot
                            assert.is_near(r.from_x, c.x, 1e-6)
                            assert.is_near(r.from_z, c.z, 1e-6)
                            assert.is_nil(c.f.move_len)
                            if c.kind == "end" then
                                assert.is_nil(c.f.ap_after, "ending keeps no AP")
                            end
                        else
                            assert.is_true(KINDS[c.kind] == true, tostring(c.kind))
                            movers = movers + 1
                        end
                        if c.kind == "charge" then
                            assert.is_string(c.target)
                        end
                    end
                    assert.is_true(no_moves >= 1)
                    assert.is_true(movers >= 1)
                    assert.is_true(r.chosen >= 1 and r.chosen <= #r.candidates, "chosen " .. tostring(r.chosen))
                    assert.is_false(r.explored)
                    assert.is_nil(r._rec)
                    for _, k in ipairs({ "delivered", "landed_x", "landed_z", "refused", "died_in_activation" }) do
                        assert.is_nil(r[k], "post fields are prefixed: " .. k)
                    end
                end
            end
            assert.is_true(n > 0)
            -- the no-move kinds are told apart
            local nm = {}
            for _, r in ipairs(rows) do
                for _, c in ipairs(r.candidates or {}) do
                    if c.no_move then
                        nm[c.kind] = (nm[c.kind] or 0) + 1
                        local lead = tostring(c.label):match("^(%a+) ")
                        if lead == "attack" or lead == "skill" then
                            assert.are.equal(lead, c.kind, c.label)
                        end
                    end
                end
            end
            local kinds = 0
            for _ in pairs(nm) do
                kinds = kinds + 1
            end
            assert.is_true((nm["end"] or 0) > 0 and kinds >= 2, "end and another no-move kind seen")
            assert.is_nil(nm.stay)
        end)

        it("no two candidates of one kind stand on the same spot", function()
            for _, r in ipairs(rows) do
                if r.kind == "decision" then
                    for a = 1, #r.candidates do
                        for b = a + 1, #r.candidates do
                            local ca, cb = r.candidates[a], r.candidates[b]
                            if not ca.no_move and ca.kind == cb.kind and ca.target == cb.target then
                                local dd = math.abs(ca.x - cb.x) + math.abs(ca.z - cb.z)
                                assert.is_true(dd > 1e-3, "duplicate candidates in decision " .. r.n)
                            end
                        end
                    end
                end
            end
        end)

        it("the played candidate is the answer the bot delivered, and the unit landed on it", function()
            local movers, landed_on = 0, 0
            for _, r in ipairs(rows) do
                if r.kind == "decision" and not r.post_refused then
                    local c = r.candidates[r.chosen]
                    assert.are.equal(c.label, r.post_delivered, "decision " .. r.n)
                    assert.are.equal("offered", c.source)
                    if not c.no_move and r.post_landed_x then
                        movers = movers + 1
                        local dd =
                            Movement.to_inches(math.sqrt((r.post_landed_x - c.x) ^ 2 + (r.post_landed_z - c.z) ^ 2))
                        if dd < 0.05 then
                            landed_on = landed_on + 1
                        end
                    end
                end
            end
            assert.is_true(movers >= 5)
            assert.is_true(landed_on >= 0.9 * movers, landed_on .. " of " .. movers)
        end)

        it("each defeat names the defeated unit's owner and is ordered after its decision's menu", function()
            local owner_of = {}
            for _, r in ipairs(rows) do
                if r.kind == "decision" then
                    for _, u in ipairs(r.position.units) do
                        owner_of[u.id] = u.owner
                    end
                end
            end
            local defeat_seq = {}
            for _, r in ipairs(rows) do
                if r.kind == "defeat" then
                    assert.are.equal(owner_of[r.unit], r.owner, r.unit)
                    defeat_seq[r.unit] = r.seq
                end
            end
            for _, r in ipairs(rows) do
                if r.kind == "decision" and r.post_died_in_activation then
                    local s = defeat_seq[r.unit]
                    assert.is_true(s ~= nil and r.menu_seq < s and s < r.seq, "decision " .. r.n)
                end
            end
        end)

        it("holds the deciding seat's hand by name and never the opponent's", function()
            local function hand_keys(t, path, found)
                for k, v in pairs(t) do
                    if k == "hand" and type(v) == "table" then
                        table.insert(found, path .. ".hand")
                    elseif type(v) == "table" then
                        hand_keys(v, path .. "." .. tostring(k), found)
                    end
                end
                return found
            end
            for _, r in ipairs(rows) do
                if r.kind == "decision" then
                    local opp = r.seat == "player1" and "player2" or "player1"
                    local mine = r.position.players[r.seat]
                    assert.is_table(mine.hand)
                    assert.are.equal(mine.hand_size, #mine.hand)
                    assert.is_nil(r.position.players[opp].hand)
                    assert.is_number(r.position.players[opp].hand_size)
                    assert.are.same({ ".position.players." .. r.seat .. ".hand" }, hand_keys(r, "", {}))
                end
            end
        end)

        it("each row encodes as one JSON line", function()
            for _, r in ipairs(rows) do
                local s = Rec.json(r)
                assert.is_nil(s:find("\n", 1, true))
                assert.are.equal("{", s:sub(1, 1))
            end
        end)
    end)

    describe("observation only", function()
        it("a deterministic game segment plays and remembers exactly the same with the recorder", function()
            Game.set_deterministic(true)
            local ok, err = pcall(function()
                traced(false) -- warm-up (the first game after a mock restore boots with onLoad)
                local a = traced(false)
                local plain, rp = traced(false)
                local rec, rr = traced(true)
                assert.is_true(#plain > 50, "the segment played: " .. #plain)
                assert.is_true(rr.record.decisions > 5)
                -- the exact paths that differ between two plain games at the same step are
                -- per-game values (Bot._gen, an epoch in a memory's `game` field ...): left out
                local noise, kept = {}, {}
                for i = 1, math.min(#a, #plain) do
                    local nz = {}
                    for k, v in pairs(plain[i].mem) do
                        if a[i].mem[k] ~= v then
                            nz[k] = true
                        end
                    end
                    for k in pairs(a[i].mem) do
                        if plain[i].mem[k] == nil then
                            nz[k] = true
                        end
                    end
                    noise[i] = nz
                    for k in pairs(plain[i].mem) do
                        if not nz[k] then
                            local top = k:match("^(Bot%.[%w_]+%.?[%w_]*)")
                            kept[top] = true
                            kept[k:match("^(Bot%.[%w_]+)")] = true
                        end
                    end
                end
                for _, k in ipairs({
                    "Bot._PP.block_mem",
                    "Bot._PP.close_mem",
                    "Bot._PP.joint_mem",
                    -- (S187 fix round, review M-2: the deadline's memory, played with the S187 keys on)
                    "Bot._PP.s187_mem",
                    "Bot._PP.goal_lock",
                    "Bot._eval_cache",
                    "Bot._level_hits",
                }) do
                    assert.is_truthy(kept[k], "precondition: " .. k .. " is compared")
                end
                for i = 1, math.max(#plain, #rec) do
                    local x, y = plain[i], rec[i]
                    assert.is_table(x, "step " .. i .. " only recorded")
                    assert.is_table(y, "step " .. i .. " only plain")
                    assert.are.equal(x.step, y.step, "answer at step " .. i)
                    assert.are.equal(x.fp, y.fp, "state at step " .. i)
                    local nz = noise[i] or {}
                    for k, v in pairs(x.mem) do
                        if not nz[k] then
                            assert.are.equal(v, y.mem[k], "bot memory " .. k .. " at step " .. i)
                        end
                    end
                    for k, v in pairs(y.mem) do
                        if not nz[k] then
                            assert.are.equal(x.mem[k], v, "bot memory " .. k .. " at step " .. i)
                        end
                    end
                end
                -- the harness's terrain counters read as if nothing had looked
                assert.are.same(rp.counters, rr.counters)
            end)
            Game.set_deterministic(false)
            assert(ok, err)
        end)

        it("explore 0 returns the bot's own list object and makes no math.random draw", function()
            local item = at_menu()
            local inner = Bot.answers
            local last = nil
            Bot.answers = function(i)
                last = inner(i)
                return last
            end
            math.randomseed(11)
            local plain = fresh_answers(item)
            local want = math.random()
            local h = Rec.install({ emit = function() end, ids = {}, explore = 0 })
            math.randomseed(11)
            local got = fresh_answers(item)
            local draw = math.random()
            h.stop()
            Bot.answers = inner
            assert.is_true(rawequal(got, last), "the same table the bot built")
            assert.are.same(shape(plain), shape(got))
            assert.are.equal(want, draw)
            assert.is_nil(h.pending[item.decision].explored)
        end)

        it("explore 1 puts a recorded candidate first, from its own seeded stream, grouped", function()
            local item = at_menu()
            local picks = {}
            for k = 1, 2 do
                math.randomseed(11)
                local h = Rec.install({ emit = function() end, ids = {}, explore = 1, explore_seed = 99 })
                local got = fresh_answers(item)
                local draw = math.random()
                h.stop()
                local rec = h.pending[item.decision]
                assert.is_true(rec.explored)
                local c = rec.cands[rec.explore_pick]
                assert.is_true(c.ans == got[1] or c.made == got[1])
                assert.are.equal(c.group, rec.explore_group)
                local live, size = {}, 0
                for _, x in ipairs(rec.cands) do
                    live[x.group] = true
                    if x.group == c.group then
                        size = size + 1
                    end
                end
                local n_live = 0
                for _ in pairs(live) do
                    n_live = n_live + 1
                end
                assert.is_near(1 / n_live / size, rec.explore_prob, 1e-12)
                picks[k] = { rec.explore_pick, draw }
            end
            math.randomseed(11)
            local untouched = math.random()
            assert.are.same(picks[1], picks[2])
            assert.are.equal(untouched, picks[1][2])
        end)

        it("an explored answer the engine refuses is not re-drawn; the row keeps what was played", function()
            -- the real watchdog (Bot.tick) against an engine that refuses the first answer by
            -- asking the same question again (a new table, straight off the answer)
            local item = at_menu()
            if State.set_bot_driving then
                State.set_bot_driving(true)
            end
            Bot._watch, Bot._cooldown = nil, 0
            local emitted, sent = {}, {}
            local real_resolve = Bot._resolve
            Bot._resolve = function(v)
                table.insert(sent, v)
                if #sent == 1 then
                    local d = State.pending_decision
                    local d2 = {}
                    for k, x in pairs(d) do
                        d2[k] = x
                    end
                    d._resolved = true
                    State._decision_resolve_count = (State._decision_resolve_count or 0) + 1
                    State.pending_decision = d2
                end
                -- the second answer: accepted silently (nothing is played)
            end
            local h = Rec.install({
                emit = function(r)
                    table.insert(emitted, r)
                end,
                ids = {},
                explore = 1,
                explore_seed = 5,
            })
            local w1 = Bot.tick()
            local rec = h.pending[item.decision]
            local key1 = Bot._watch and Bot._watch.key
            local w2 = Bot.tick()
            local d2 = State.pending_decision
            local idx2 = Bot._watch and Bot._watch.idx
            h.stop()
            Bot._resolve = real_resolve
            assert.are.equal("acted", w1)
            assert.are.equal("acted", w2)
            assert.are.equal(key1, Rec.item_key(item), "R.item_key is the watchdog's own key")
            assert.are.equal(2, idx2, "the watchdog booked a refusal and moved on")
            assert.are.equal(rec, h.pending[d2], "the same decision, the same record")
            assert.are.equal(1, h.explored, "no new draw")
            assert.are.equal(2, #sent)
            local dec = {}
            for _, r in ipairs(emitted) do
                if r.kind == "decision" then
                    table.insert(dec, r)
                end
            end
            assert.are.equal(1, #dec)
            local pick = rec.explore_pick
            assert.are.same({ pick }, dec[1].post_refused)
            assert.are.equal(pick, dec[1].post_explore_pick)
            assert.are_not.equal(pick, dec[1].chosen)
            assert.is_true(dec[1].chosen >= 1)
        end)

        it("an answer the engine accepts is never booked as a refusal, even when the board reads the same", function()
            local item = at_menu()
            local emitted = {}
            local real_act = Bot._act
            Bot._act = function() end
            local h = Rec.install({
                emit = function(r)
                    table.insert(emitted, r)
                end,
                ids = {},
            })
            local list1 = fresh_answers(item)
            Bot._act(item, list1[1])
            -- a NEW question for the same unit on an unchanged board, not raised off a refusal
            -- (no watchdog record of one)
            Bot._watch = nil
            local d2 = {}
            for k, v in pairs(item.decision) do
                d2[k] = v
            end
            local item2 = { kind = "decision", decision = d2, pk = item.pk }
            local list2 = fresh_answers(item2)
            Bot._act(item2, list2[1])
            h.stop()
            Bot._act = real_act
            local dec = {}
            for _, r in ipairs(emitted) do
                if r.kind == "decision" then
                    table.insert(dec, r)
                end
            end
            assert.are.equal(2, #dec, "two decisions, two rows")
            assert.is_nil(dec[1].post_refused)
            assert.is_nil(dec[2].post_refused)
        end)

        it("a piloted seat: its answer is matched exactly, to the nearest candidate, or added as its own", function()
            local item = at_menu()
            local emitted = {}
            local real_act = Bot._act
            Bot._act = function() end
            local h = Rec.install({
                emit = function(r)
                    table.insert(emitted, r)
                end,
                ids = { pilot = "spec-pilot", pilot_seat = item.pk },
                pilots = { [item.pk] = "spec-pilot" },
            })
            -- observe builds the record without asking first, and leaves the bot's memories as they were
            Rec.mark_stale()
            local before = Rec.memory_digest()
            h.observe(item)
            local after = Rec.memory_digest()
            local rec = h.pending[item.decision]
            assert.is_table(rec, "observe built the record")
            for k, v in pairs(before) do
                assert.are.equal(v, after[k], "bot memory " .. k)
            end
            local u = State.units[rec.uid]
            local mover = nil
            for _, c in ipairs(rec.cands) do
                if c.kind == "move" then
                    mover = c
                    break
                end
            end
            assert.is_table(mover, "precondition: a move candidate")
            local n0 = #rec.cands
            -- 1) a point 0.3" off a move candidate: that candidate
            local off = Movement.to_tts(0.3)
            Bot._act(item, {
                value = { action = "move", destination = { mover.pos[1] + off, mover.pos[2], mover.pos[3] } },
                label = "pilot move",
            })
            -- 2) the same question again (a new table), answered far from every candidate: a new candidate
            local d2 = {}
            for k, v in pairs(item.decision) do
                d2[k] = v
            end
            local item2 = { kind = "decision", decision = d2, pk = item.pk }
            h.observe(item2)
            local rec2 = h.pending[d2]
            assert.are.equal(0.5, Rec.PILOT_TOL, "the stated tolerance")
            local far = nil
            for k = 1, 80 do
                local p = {
                    mover.pos[1] + math.cos(k) * Movement.to_tts(0.6 + 0.02 * k),
                    mover.pos[2],
                    mover.pos[3] + math.sin(k) * Movement.to_tts(0.6 + 0.02 * k),
                }
                local ok = true
                local nearest = math.huge
                for _, c in ipairs(rec2.cands) do
                    if not c.no_move and c.kind == "move" then
                        local dx, dz = c.pos[1] - p[1], c.pos[3] - p[3]
                        local dd = Movement.to_inches(math.sqrt(dx * dx + dz * dz))
                        if dd <= 0.6 then
                            ok = false
                        end
                        nearest = math.min(nearest, dd)
                    end
                end
                -- just past the tolerance: 0.6" to 2" from the nearest move candidate
                if ok and nearest <= 2 then
                    far = p
                    break
                end
            end
            assert.is_table(far, "precondition: a point away from every move candidate")
            Bot._act(item2, { value = { action = "move", destination = far }, label = "pilot far" })
            h.stop()
            Bot._act = real_act
            local dec = {}
            for _, r in ipairs(emitted) do
                if r.kind == "decision" then
                    table.insert(dec, r)
                elseif r.kind == "game" then
                    assert.are.equal("spec-pilot", r.pilot)
                    assert.are.equal(item.pk, r.pilot_seat)
                end
            end
            assert.are.equal(2, #dec)
            assert.are.equal("spec-pilot", dec[1].pilot)
            assert.are.equal("near", dec[1].pilot_match)
            assert.are.equal(mover.i, dec[1].chosen)
            assert.is_near(0.3, dec[1].pilot_match_inches, 1e-6)
            assert.are.equal(n0, #dec[1].candidates)
            assert.are.equal("added", dec[2].pilot_match)
            local c = dec[2].candidates[dec[2].chosen]
            assert.are.equal("pilot", c.source)
            assert.is_near(far[1], c.x, 1e-6)
            assert.is_number(c.f.threat_now_dmg or 0)
            assert.is_number(c.f.bot_survive)
            assert.is_near(
                Movement.to_inches(math.sqrt((far[1] - u.position[1]) ^ 2 + (far[3] - u.position[3]) ^ 2)),
                c.f.move_len,
                1e-6
            )
        end)

        it("the unit trail: activations, damage with its dealer, defeats with killer and worth, claims", function()
            local item = at_menu()
            local uid = (item.decision.context and item.decision.context.unit_id) or State.current_activation.unit_id
            local u = State.units[uid]
            local enemy = nil
            for id, x in pairs(State.units) do
                if x.owner ~= u.owner and x.position then
                    enemy = id
                end
            end
            assert.is_string(enemy, "precondition: an enemy on the board")
            local emitted = {}
            local real_fire = Events.fire
            Events.fire = function() end
            local h = Rec.install({
                emit = function(r)
                    table.insert(emitted, r)
                end,
                ids = {},
            })
            Events.fire("on_activation_start", { unit_id = uid })
            Events.fire("on_attack_result", { attacker_id = uid, target_id = enemy })
            Events.fire("on_damage_dealt", { target_id = enemy, amount = 4 })
            Events.fire("on_damage_dealt", { target_id = uid, amount = 2 }) -- no attack at uid: no dealer
            Events.fire("on_unit_defeated", {
                unit_id = enemy,
                owner = State.units[enemy].owner,
                card_name = State.units[enemy].card_name,
                killer_id = uid,
                killer_owner = u.owner,
            })
            Events.fire("on_relic_claimed", { unit_id = uid, owner = u.owner, husk_id = "h" })
            Events.fire("on_activation_start", { unit_id = enemy })
            Events.fire("on_damage_dealt", { target_id = enemy, amount = 1 }) -- a new activation: no dealer
            h.stop()
            Events.fire = real_fire
            local by = {}
            for _, r in ipairs(emitted) do
                by[r.kind] = by[r.kind] or {}
                table.insert(by[r.kind], r)
            end
            assert.are.equal(2, #by.uact)
            assert.are.equal(uid, by.uact[1].unit)
            assert.are.equal(Combat.defeat_mastery(u.card_name), by.uact[1].worth)
            assert.is_number(by.uact[1].max_hp)
            assert.are.equal(3, #by.dmg)
            assert.are.equal(uid, by.dmg[1].by)
            assert.are.equal(4, by.dmg[1].amount)
            assert.are.equal(enemy, by.dmg[1].target)
            assert.are.equal(Combat.defeat_mastery(State.units[enemy].card_name), by.dmg[1].t_worth)
            assert.is_nil(by.dmg[2].by)
            assert.is_nil(by.dmg[3].by)
            assert.are.equal(uid, by.defeat[1].killer)
            assert.are.equal(Combat.defeat_mastery(State.units[enemy].card_name), by.defeat[1].worth)
            assert.are.equal(uid, by.claim[1].unit)
            assert.are.equal(Config.RELIC_CLAIM_MASTERY_BONUS, by.claim[1].points)
        end)

        it("the C01 / C02 features: lone, reach counts, the king's distance, read the board", function()
            -- a later menu: some enemy has acted (reach now < reach all somewhere)
            local item = at_menu(function(d)
                local uid = d.context and d.context.unit_id
                local me = uid and State.units[uid]
                if not (me and (State.round or 0) >= 2) then
                    return false
                end
                for _, x in pairs(State.units) do
                    if x.owner ~= me.owner and x.exhausted and x.position then
                        return true
                    end
                end
                return false
            end)
            local h = Rec.install({ emit = function() end, ids = {} })
            fresh_answers(item)
            h.stop()
            local rec = h.pending[item.decision]
            local uid = rec.uid
            local u = State.units[uid]
            local r = Movement.base_radius_of(u)
            local checked, split, mid = 0, 0, 0
            Bot._H.scope(function()
                local snap = Bot._PP.snapshot()
                for _, c in ipairs(rec.cands) do
                    local now, all, own = 0, 0, math.huge
                    for _, e in ipairs(snap.list) do
                        if e.uid ~= uid then
                            local rim = Bot._PP.rim(e, c.pos[1], c.pos[3], r)
                            if e.owner == u.owner then
                                own = math.min(own, rim)
                            else
                                local reach = math.max(e.melee_charge, e.melee_walk, e.melee, e.shot, e.stand_shot)
                                if rim <= reach + 0.001 then
                                    all = all + 1
                                    now = now + (e.can_act and 1 or 0)
                                end
                            end
                        end
                    end
                    assert.are.equal(now, c.f.reach_now_n or 0)
                    assert.are.equal(all, c.f.reach_all_n or 0)
                    local lone = own > 5 and (now >= 2 or all >= 3)
                    assert.are.equal(lone and 1 or 0, c.f.lone or 0)
                    if now ~= all then
                        split = split + 1
                    end
                    if own > 3 and own <= 5 and (now >= 2 or all >= 3) then
                        mid = mid + 1
                    end
                    checked = checked + 1
                end
            end)
            assert.is_true(checked > 1)
            assert.is_true(split > 0, "precondition: an exhausted enemy reaches some spot")
            print("C01 test: spots with an ally 3-5 in reach of enemies: " .. mid)
            assert.is_number(rec.dfeat.king_threat_now)
        end)

        it("a unit that dies in its own activation is flagged, its defeat between its menu and its row", function()
            local item = at_menu()
            local uid = (item.decision.context and item.decision.context.unit_id) or State.current_activation.unit_id
            local u = State.units[uid]
            local emitted = {}
            local real_fire, real_act = Events.fire, Bot._act
            Events.fire = function() end -- the engine sees nothing: only the recorder's tap
            Bot._act = function() end
            local h = Rec.install({
                emit = function(r)
                    table.insert(emitted, r)
                end,
                ids = {},
            })
            local list = fresh_answers(item)
            Bot._act(item, list[1])
            local calls = h.excl_calls or 0
            Events.fire("on_unit_defeated", {
                unit_id = uid,
                owner = u.owner,
                card_name = u.card_name,
                killer_owner = u.owner == "player1" and "player2" or "player1",
            })
            Events.fire("on_activation_end", { unit_id = uid })
            local calls_after = h.excl_calls or 0
            h.stop()
            Events.fire, Bot._act = real_fire, real_act
            local game, defeat, dec = nil, nil, nil
            for _, r in ipairs(emitted) do
                if r.kind == "game" then
                    game = r
                elseif r.kind == "defeat" then
                    defeat = r
                elseif r.kind == "decision" then
                    dec = r
                end
            end
            assert.is_true(dec.post_died_in_activation == true)
            assert.are.equal(uid, defeat.unit)
            assert.is_true(game.seq < dec.menu_seq, "the menu comes after the game row")
            assert.is_true(dec.menu_seq < defeat.seq, "the defeat comes after the menu")
            assert.is_true(defeat.seq < dec.seq, "the row is written after the defeat")
            assert.are.equal(calls + 2, calls_after, "each event tap ran under the excluded clock")
        end)

        it("features read the bot's threat model, and the fan holds only legal moves", function()
            -- a menu where some enemy has already acted: threat now < threat next
            local item = at_menu(function(d)
                local uid = d.context and d.context.unit_id
                local me = uid and State.units[uid]
                if not (me and (State.round or 0) >= 2) then
                    return false
                end
                for _, u in pairs(State.units) do
                    if u.owner ~= me.owner and u.exhausted and u.position then
                        return true
                    end
                end
                return false
            end)
            local h = Rec.install({ emit = function() end, ids = {} })
            fresh_answers(item)
            h.stop()
            local rec = h.pending[item.decision]
            assert.is_table(rec)
            local uid = rec.uid
            local u = State.units[uid]
            local r = Movement.base_radius_of(u)
            local differ, wide, rejected = 0, 0, 0
            Bot._H.scope(function()
                for _, c in ipairs(rec.cands) do
                    local t = Bot._PP.threats(u.owner, c.pos, r, { defender_uid = uid })
                    assert.is_near(t.sum_now, c.f.threat_now_dmg or 0, 1e-9)
                    assert.is_near(t.sum_next, c.f.threat_next_dmg or 0, 1e-9)
                    if math.abs(t.sum_now - t.sum_next) > 1e-6 then
                        differ = differ + 1
                    end
                    if c.source == "wide" then
                        wide = wide + 1
                        assert.is_true(Movement.validate_move(uid, c.pos, { no_search = true }).valid)
                    end
                end
            end)
            assert.is_true(differ > 0, "precondition: a spot where now and next differ")
            assert.is_true(wide > 0)
            -- precondition: the fan meets illegal points here (so the check bites)
            local ox, oy, oz = u.position[1], u.position[2], u.position[3]
            local spd = Combat.effective_stat(uid, "spd")
            for k = 0, Rec.WIDE_DIRS - 1 do
                local ang = 2 * math.pi * k / Rec.WIDE_DIRS
                for _, fr in ipairs(Rec.WIDE_FRACS) do
                    local run = Movement.to_tts(spd * fr * 0.98)
                    local v = Movement.validate_move(
                        uid,
                        { ox + math.cos(ang) * run, oy, oz + math.sin(ang) * run },
                        { no_search = true }
                    )
                    if not v.valid then
                        rejected = rejected + 1
                    end
                end
            end
            assert.is_true(rejected > 0, "precondition: some fan point is illegal")
        end)

        it("the recorder's own time never counts toward the game's deadline", function()
            local o = {
                seed = 7,
                p1 = { seeker = "sigrith", level = "normal" },
                p2 = { seeker = "thundersteps", level = "normal" },
                max_rounds = 1,
            }
            local plain = Game.play_one(o)
            assert.are_not.equal("timeout", plain.outcome)
            -- a recorder that spends 0.4 s per menu, far past the deadline in all
            local guard = Rec.guard_memory
            Rec.guard_memory = function()
                local t0 = os.clock()
                repeat
                    local spin = os.clock()
                until spin - t0 >= 0.4
                return guard()
            end
            o.deadline_s = plain.cpu_s + 3
            o.record = { sink = function() end, run = "spec", game = 1 }
            local ok, r = pcall(Game.play_one, o)
            Rec.guard_memory = guard
            assert(ok, r)
            assert.are_not.equal("timeout", r.outcome, tostring(r.reason))
            assert.is_true(r.record.cpu_s > o.deadline_s, "precondition: the recorder alone outran the deadline")
        end)

        it("the memory guard undoes nested writes, new keys and scalars, and keeps the bot's own tables", function()
            local PP = Bot._PP
            local mem = { player1 = { round = 1, go = nil } }
            local hits = { player1 = { tag = 2 } }
            local saved_mem, saved_hits = PP.block_mem, Bot._level_hits
            PP.block_mem, Bot._level_hits = mem, hits
            local busy = PP._close_busy
            local restore = Rec.guard_memory()
            -- what PP.block_plan / Bot._hit do in place (bot.lua mem.round = round, mem.go = round, t[tag] + 1)
            PP.block_mem.player1.round = 5
            PP.block_mem.player1.go = 5
            Bot._level_hits.player1.tag = Bot._level_hits.player1.tag + 1
            PP.block_mem.player2 = { round = 9 }
            PP._close_busy = "x"
            PP.__new_memory = {}
            restore()
            local ok_mem, ok_hits = PP.block_mem == mem, Bot._level_hits == hits
            local got = { mem.player1.round, mem.player1.go, mem.player2, hits.player1.tag, PP._close_busy }
            local leaked = PP.__new_memory
            PP.block_mem, Bot._level_hits = saved_mem, saved_hits
            assert.is_true(ok_mem and ok_hits, "the bot's own tables are back")
            assert.are.same({ 1, nil, nil, 2, busy }, got)
            assert.is_nil(leaked)
        end)

        it("stop puts back every function it wrapped", function()
            local before =
                { Events.fire, Events.fire_ordered, Events.fire_async, Bot._act, Bot.answers, Bot.legal_actions }
            local h = Rec.install({ emit = function() end, ids = {} })
            assert.are_not.equal(before[1], Events.fire, "precondition: installed")
            h.stop()
            local after =
                { Events.fire, Events.fire_ordered, Events.fire_async, Bot._act, Bot.answers, Bot.legal_actions }
            for i = 1, #before do
                assert.are.equal(before[i], after[i], "wrapper " .. i)
            end
        end)

        it("an exact duplicate of an offered move is one candidate, and either answer plays it", function()
            local item = at_menu()
            local inner = Bot.answers
            local copy = nil
            Bot.answers = function(i)
                local list = inner(i)
                for _, a in ipairs(list) do
                    local v = type(a.value) == "table" and a.value or nil
                    if v and v.action == "move" and not copy then
                        copy = {
                            value = {
                                action = "move",
                                destination = { v.destination[1], v.destination[2], v.destination[3] },
                            },
                            label = "move",
                        }
                    end
                end
                if copy then
                    table.insert(list, copy)
                end
                return list
            end
            local h = Rec.install({ emit = function() end, ids = {} })
            fresh_answers(item)
            h.stop()
            Bot.answers = inner
            assert.is_table(copy, "precondition: the menu offers a move")
            local rec = h.pending[item.decision]
            local hits = {}
            for _, c in ipairs(rec.cands) do
                if
                    c.kind == "move"
                    and math.abs(c.pos[1] - copy.value.destination[1]) < 1e-9
                    and math.abs(c.pos[3] - copy.value.destination[3]) < 1e-9
                then
                    table.insert(hits, c)
                end
            end
            assert.are.equal(1, #hits)
            assert.are.equal(1, hits[1].duplicates)
        end)

        it("the memory digest keeps every path, a nested game field included", function()
            local saved = Bot._PP.block_mem
            Bot._PP.block_mem = { player1 = { game = 7, round = 2 } }
            local d = Rec.memory_digest()
            Bot._PP.block_mem = saved
            assert.are.equal("7", d["Bot._PP.block_mem.player1.game"])
            assert.are.equal("2", d["Bot._PP.block_mem.player1.round"])
        end)

        it("merging is kind-aware: a charge is never merged into a move", function()
            assert.is_true(Rec.same_kind({ kind = "move" }, "move", nil))
            assert.is_false(Rec.same_kind({ kind = "move" }, "charge", "t1"))
            assert.is_false(Rec.same_kind({ kind = "charge", target = "t1" }, "move", nil))
            assert.is_false(Rec.same_kind({ kind = "charge", target = "t1" }, "charge", "t2"))
            assert.is_true(Rec.same_kind({ kind = "charge", target = "t1" }, "charge", "t1"))
        end)

        it("the Park-Miller stream is seeded, in (0, 1), and not math.random", function()
            local a, b = Rec.new_rng(5), Rec.new_rng(5)
            for _ = 1, 50 do
                local x = a()
                assert.are.equal(x, b())
                assert.is_true(x > 0 and x < 1)
            end
            assert.are_not.equal(Rec.new_rng(5)(), Rec.new_rng(6)())
        end)
    end)
end)
