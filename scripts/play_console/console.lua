-- luacheck: ignore
-- Play console: one seat piloted by hand, the other by the bot, headless.
-- lua console.lua <root> <dir> p1=sigrith:hard p2=thundersteps:hard me=player1 seed=3 [pilot=NAME]
--   me=both (or me=player1,player2) pilots both seats (pilot1=NAME pilot2=NAME);
--   record=0 turns the learned-policy decision record off (default on:
--   <dir>/decisions/game_0.jsonl, the harness's format; scripts/policy/build_table.py reads it).
-- Reads chunk-file paths on stdin; each chunk's output goes to <dir>/out/<n>.txt.
-- With the global CONSOLE_LIB set before dofile, it only defines C (scripts/play_console/replay.lua).

local ROOT, DIR = arg[1], arg[2]
local A = {}
for i = 3, #arg do
    local k, v = arg[i]:match("^([%w_]+)=(.*)$")
    if k then
        A[k] = v
    end
end
-- det=1, part 1 (agent bridge round 12): Lua 5.4 seeds its string hash per process, so pairs() visits string keys
-- in a different order in every run (State.units is keyed by unit id: a tie the bot or the option list breaks by
-- that order differs between two runs of the same seed). Under det=1 pairs visits keys sorted (numbers, then
-- strings, then the rest), installed before the engine loads (a module's `local pairs = pairs` takes this one).
-- A key removed during the walk is skipped; one added during it is not visited (Lua leaves that undefined anyway).
if A.det == "1" then
    local raw_pairs, raw_next, tsort = pairs, next, table.sort
    local RANK = { number = 1, string = 2, boolean = 3 }
    local function before(a, b)
        local ta, tb = type(a), type(b)
        if ta ~= tb then
            return (RANK[ta] or 4) < (RANK[tb] or 4)
        end
        if ta == "number" or ta == "string" then
            return a < b
        end
        if ta == "boolean" then
            return (not a) and b
        end
        return tostring(a) < tostring(b)
    end
    pairs = function(t) -- luacheck: ignore 121
        local mt = getmetatable(t)
        if (mt and mt.__pairs) or type(t) ~= "table" then
            return raw_pairs(t)
        end
        local keys, n = {}, 0
        for k in raw_next, t do
            n = n + 1
            keys[n] = k
        end
        if n > 1 then
            tsort(keys, before)
        end
        local i = 0
        return function()
            while i < n do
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
local Game = dofile(ROOT .. "/scripts/bot_match/game.lua")
Game.load_engine(ROOT)
GAME_REF = Game
-- det=1 (agent bridge round 12; the agent bridge's ConsoleAdapter passes it by default): the game is the same for the
-- same seed and the same answers (Game.set_deterministic: spells.lua's summon ids from a per-game counter, not
-- os.clock; the bot's terrain search capped by its call counts alone, as live in TTS, not by CPU milliseconds).
-- After load_engine: set_deterministic clears Bot._clock only when Bot exists. play_one resets the id counter.
if A.det == "1" then
    Game.set_deterministic(true)
end

-- Headless decks (review6 c20, agent bridge round 9). Warding Insight and Death's Whisper (lua/effects/legacies.lua)
-- move the top card to the bottom only when Bridge.move_deck_top_to_bottom reports the PHYSICAL reorder done: the
-- engine gates its logical reorder on the table's (never desync the two), so with no deck object at all the lookup
-- (Bridge._resolve_deck) fails, the function returns false, "deck not found", and the chosen bottom placement is
-- dropped. The console has no table: there is nothing physical to mirror, so the reorder counts as done and State's
-- deck takes the choice. Only when the deck object is missing; a found deck keeps the engine's own path.
if Bridge and Bridge.move_deck_top_to_bottom and Bridge._resolve_deck then
    local real_move = Bridge.move_deck_top_to_bottom
    Bridge.move_deck_top_to_bottom = function(player_key)
        local okd, deck_obj = pcall(Bridge._resolve_deck, player_key)
        if okd and deck_obj == nil then
            return true
        end
        return real_move(player_key)
    end
end

-- The piloted seats: me=player1 / player2 / both (or "player1,player2").
local PILOTED = {}
do
    local m = A.me or "player1"
    if m == "both" then
        m = "player1,player2"
    end
    for pk in m:gmatch("[^,]+") do
        PILOTED[pk] = true
    end
end
C = {
    game = GAME_REF,
    me = PILOTED.player1 and "player1" or "player2",
    piloted_seats = PILOTED,
    log = {},
    log_seen = 0,
    auto = {},
    buf = {},
    history = {},
    sticky = {},
}
local ME = C.me
local OPP = ME == "player1" and "player2" or "player1"
-- the pilots' names (free text, e.g. a model name), per piloted seat
C.pilots = {}
for pk in pairs(PILOTED) do
    C.pilots[pk] = A["pilot" .. pk:sub(-1)] or A.pilot or "unnamed"
end

local function out(...)
    local t = {}
    for i = 1, select("#", ...) do
        t[#t + 1] = tostring((select(i, ...)))
    end
    C.buf[#C.buf + 1] = table.concat(t, " ")
end
C.out = out
p = out

-- Playtest fix (H): engine lines about physical cards this table does not have are not shown
-- (World.headless_only, scripts/bot_match/world.lua).
function C.headless_only(msg)
    return Game.World.headless_only ~= nil and Game.World.headless_only(msg)
end

-- capture chat
local real_install = Game.World.install
Game.World.install = function(o)
    local w = real_install(o)
    C.world = w
    local say = w.say
    for _, name in ipairs({ "printToAll", "broadcastToAll" }) do
        local f = _G[name]
        _G[name] = function(msg, color)
            if not C.headless_only(msg) then
                C.log[#C.log + 1] = tostring(msg)
            end
            return f(msg, color)
        end
    end
    for _, name in ipairs({ "printToColor", "broadcastToColor" }) do
        local f = _G[name]
        _G[name] = function(msg, who, color)
            C.log[#C.log + 1] = "(" .. tostring(who) .. ") " .. tostring(msg)
            return f(msg, who, color)
        end
    end
    local _ = say
    return w
end

local function ser(v, depth)
    depth = depth or 0
    local t = type(v)
    if t == "table" then
        if depth > 3 then
            return "{..}"
        end
        local parts = {}
        local n = 0
        local keys = {}
        for k in pairs(v) do
            keys[#keys + 1] = k
        end
        table.sort(keys, function(a, b)
            return tostring(a) < tostring(b)
        end)
        for _, k in ipairs(keys) do
            n = n + 1
            if n > 14 then
                parts[#parts + 1] = ".."
                break
            end
            local x = v[k]
            if type(x) ~= "function" then
                if type(k) == "number" then
                    parts[#parts + 1] = ser(x, depth + 1)
                else
                    parts[#parts + 1] = tostring(k) .. "=" .. ser(x, depth + 1)
                end
            end
        end
        return "{" .. table.concat(parts, ", ") .. "}"
    elseif t == "number" then
        if v == math.floor(v) then
            return tostring(math.floor(v))
        end
        return string.format("%.3f", v)
    elseif t == "string" then
        return v
    end
    return tostring(v)
end
C.ser = ser

local function xz(pos)
    if not pos then
        return nil
    end
    return pos.x or pos[1], pos.z or pos[3]
end

local function short(uid)
    return (tostring(uid):gsub("^deployed_", ""))
end

function C.piloted(item)
    if not PILOTED[item.pk] then
        return false
    end
    if item.kind ~= "decision" then
        return C.auto.placement ~= true
    end
    local ty = item.decision.type
    if C.auto[ty] then
        return false
    end
    return true
end

-- S158 (agent bridge round 12c, review9b N1): a piloted seat is a REMOTE seat in the engine's eyes (State.is_remote),
-- as the mod's agent seat is: every choice read of the S152 audit (State.bot_picks / bot_answers / bot_undriven) then
-- raises the seat's own prompt instead of letting the bot pick silently (Enforce Balance's discards, the 14.4 trigger
-- order, Essence Burst, Soul Sacrifice, Catalyst, Convoke Fallen, Necrophage, the quiet-point swift window ...). The
-- physical gates keep reading State.is_bot (the seat stays on the bot roster: dice, carries, the seat guards). Two
-- piloted seats are two remote seats. Written straight into State.remote_players, not through Bot.set_remote: that
-- one is the mod's door (Blue only, the seat forced to the Hard level, vs-Bot mode) and the console keeps each seat's
-- level from argv. State.init (every new game) clears the roster, so it is written again before every tick.
function C.mark_remote()
    if type(State.remote_players) ~= "table" then
        State.remote_players = {}
    end
    for pk in pairs(PILOTED) do
        State.remote_players[pk] = true
    end
end

-- A remote seat's item is never answered by Bot.tick (Bot._remote_step: it waits for the agent's sink). The console
-- answers its piloted seats through the freeze hook below; the items it leaves to the bot (C.auto: placement, a die
-- roll, the bid tie-break, a console pilot's retaliation offer) are still the bot's, as before S158.
do
    local real_owes = Bot.remote_owes
    Bot.remote_owes = function(item)
        if type(item) == "table" and PILOTED[item.pk] and not C.piloted(item) then
            return false
        end
        return real_owes(item)
    end
end

local function hook()
    C.mark_remote()
    while true do
        if State.game_result then
            break
        end
        local item = Bot.next_item()
        if not (item and C.piloted(item)) then
            break
        end
        if Bot._rolling or Bot._carrying or Bot._bidding then
            break
        end
        C.pending = item
        -- with two piloted seats the console speaks for the seat that owes the decision
        ME = item.pk
        OPP = ME == "player1" and "player2" or "player1"
        C.me = ME
        coroutine.yield("mine")
        C.pending = nil
        if _tts_mock.wait_pending() > 0 then
            pcall(_tts_mock.wait_settle)
        end
    end
    return false
end

local function parse_seat(s)
    local seeker, level = tostring(s):match("^([%w_]+):?([%w_]*)")
    return { seeker = seeker, level = (level ~= "" and level) or "normal" }
end

---Start (or restart, in the same process) the game. `record` (default:
---A.record ~= "0") writes the learned-policy decision record -- every
---recorded decision of BOTH seats, the pilot's answer as `chosen` -- to
---<dir>/decisions/game_0.jsonl (scripts/bot_match/recorder.lua).
function C.new_game(record)
    if record == nil then
        record = A.record ~= "0"
    end
    C.log, C.log_seen, C.history, C.sticky, C.buf = {}, 0, {}, {}, {}
    -- the seat each "[OPP]" answer line reports (helpers.lua), and the face-down bids held back
    C.log_seat, C.held_bids = {}, {}
    -- the engine lines about a play that did not happen, by the seat whose answer printed them (helpers.lua)
    C.log_private = {}
    C.rec_n, C.rec_done, C.result, C.answers, C.pending, C.rec_h = 0, nil, nil, nil, nil, nil
    C.refusals = {}
    local rc = nil
    if record then
        local ddir = DIR .. "/decisions"
        if package.config:sub(1, 1) == "\\" then
            os.execute('mkdir "' .. ddir:gsub("/", "\\") .. '" 2>nul')
        else
            os.execute('mkdir -p "' .. ddir .. '" 2>/dev/null')
        end
        local names, seats = {}, {}
        for _, pk in ipairs({ "player1", "player2" }) do
            if PILOTED[pk] then
                table.insert(names, C.pilots[pk])
                table.insert(seats, pk)
            end
        end
        rc = {
            dir = ddir,
            run = DIR:match("([^/\\]+)$"),
            game = 0,
            pilot = table.concat(names, " / "),
            pilot_seat = (#seats == 2) and "both" or seats[1],
            pilots = C.pilots,
            on_record = function(h)
                C.rec_h = h
            end,
        }
    end
    C.co = coroutine.create(function()
        local r = Game.play_one({
            root = ROOT,
            seed = tonumber(A.seed) or 1,
            p1 = parse_seat(A.p1 or "sigrith:hard"),
            p2 = parse_seat(A.p2 or "thundersteps:hard"),
            freeze = hook,
            deadline_s = 1e9,
            max_ticks = 1e9,
            no_act_ticks = 1e9,
            max_rounds = 40,
            record = rc,
        })
        C.result = r
        return "over"
    end)
end
C.new_game()

function C.unit_line(uid, u)
    local db = CARD_DB[u.card_name or u.name] or {}
    local st = db.stats or {}
    local x, z = xz(u.position)
    local sk = {}
    for _, s in ipairs(db.skills or {}) do
        sk[#sk + 1] = s.name .. ((s.level and s.level ~= 1) and (" " .. s.level) or "")
    end
    local flags = {}
    if u.exhausted then
        flags[#flags + 1] = "EXH"
    end
    if Engagement and Engagement.is_engaged and Engagement.is_engaged(uid) then
        flags[#flags + 1] = "ENG"
    end
    if u.is_seeker or db.card_type == "seeker" then
        flags[#flags + 1] = "SEEKER"
    end
    local att = {}
    for _, a in ipairs(u.attachments or {}) do
        att[#att + 1] = type(a) == "table" and (a.name or a.card_name or "?") or tostring(a)
    end
    return string.format(
        "%-34s %-22s (%5.1f,%5.1f) hp %s/%s spd%s acc%s def%s pow%s/%s rng%s %s%s%s",
        short(uid),
        tostring(u.card_name or u.name),
        x or 0,
        z or 0,
        tostring(u.health),
        tostring(u.max_health or st.health),
        tostring(st.speed),
        tostring(st.accuracy),
        tostring(st.defense),
        tostring(st.power_graze),
        tostring(st.power_hit),
        tostring(st.range),
        table.concat(flags, ","),
        #att > 0 and (" att[" .. table.concat(att, ", ") .. "]") or "",
        #sk > 0 and (" sk[" .. table.concat(sk, ", ") .. "]") or ""
    )
end

function C.show(full)
    out(
        string.format(
            "== round %s phase %s active %s init %s | ME=%s mastery %s echo %s deck %d | OPP mastery %s echo %s hand %d deck %d",
            tostring(State.round),
            tostring(State.current_phase),
            tostring(State.active_player),
            tostring(State.initiative),
            ME,
            tostring(State.players[ME].mastery),
            tostring(State.players[ME].echo),
            #State.players[ME].deck,
            tostring(State.players[OPP].mastery),
            tostring(State.players[OPP].echo),
            #(State.players[OPP].hand or {}),
            #State.players[OPP].deck
        )
    )
    local hand = {}
    for _, c in ipairs(State.players[ME].hand or {}) do
        local n = type(c) == "table" and (c.name or c.card_name) or c
        local db = CARD_DB[n] or {}
        hand[#hand + 1] = tostring(n) .. "(" .. tostring(db.echo_cost) .. ")"
    end
    out("my hand: " .. table.concat(hand, ", "))
    local act = State.current_activation
    if act then
        out("activation: " .. short(act.unit_id) .. " ap=" .. tostring(act.ap))
    end
    for _, pk in ipairs({ ME, OPP }) do
        out(pk == ME and "-- MY units" or "-- OPP units")
        local ids = {}
        for uid, u in pairs(State.units or {}) do
            if u.owner == pk then
                ids[#ids + 1] = uid
            end
        end
        table.sort(ids)
        for _, uid in ipairs(ids) do
            out("  " .. C.unit_line(uid, State.units[uid]))
        end
    end
    for hid, h in pairs(State.husks or {}) do
        local x, z = xz(h.position)
        out(
            string.format(
                "HUSK %s (%.1f,%.1f) active=%s %s",
                tostring(hid),
                x or 0,
                z or 0,
                tostring(h.active),
                h.claimed_by and ("claimed_by=" .. tostring(h.claimed_by)) or ""
            )
        )
    end
    if full then
        for _, t in ipairs(State.terrain_pieces or {}) do
            local x, z = xz(t.position)
            local sk = {}
            for _, s in ipairs(t.skills or {}) do
                sk[#sk + 1] = (type(s) == "table" and (s.name .. " " .. tostring(s.level or "")) or tostring(s))
            end
            out(
                string.format(
                    "TERRAIN %s (%.1f,%.1f) rot %s [%s] owner %s",
                    tostring(t.name),
                    x or 0,
                    z or 0,
                    tostring(t.rotation or t.yaw),
                    table.concat(sk, ","),
                    tostring(t.owner)
                )
            )
        end
        out("relic display: " .. ser(State.relic_display))
    end
end

function C.flush_log()
    for i = C.log_seen + 1, #C.log do
        out("  | " .. C.log[i])
    end
    C.log_seen = #C.log
end

function C.ans()
    local item = C.pending
    if not item then
        out("(nothing pending for me)")
        return
    end
    local d = item.decision
    if d then
        local ctx = {}
        for k, v in pairs(type(d.context) == "table" and d.context or {}) do
            if type(v) ~= "function" then
                ctx[k] = v
            end
        end
        out("PENDING decision: " .. tostring(d.type) .. " unit=" .. short(d.unit_id) .. " ctx=" .. ser(ctx))
        if d.options then
            out("  options=" .. ser(d.options))
        end
    else
        out("PENDING " .. item.kind .. " stage=" .. tostring(item.stage))
    end
    local ok, answers = pcall(Bot.answers, item)
    if not ok then
        out("answers error: " .. tostring(answers))
        answers = {}
    end
    -- never the bot's dead fallbacks at an action menu (the engine refuses them, pick() skips the guard)
    answers = C.offered(item, answers)
    C.answers = answers
    for i, a in ipairs(answers) do
        if i > 30 then
            out("  .. " .. (#answers - 30) .. " more")
            break
        end
        out(
            string.format(
                "  [%d] %s%s %s",
                i,
                tostring(a.label),
                a.tried and " (tried)" or "",
                a.value ~= nil and ser(a.value) or (a.point and ser(a.point) or "")
            )
        )
    end
end

function C.go()
    if coroutine.status(C.co) == "dead" then
        out("game over: " .. ser(State.game_result))
        return
    end
    local ok, what = coroutine.resume(C.co)
    C.flush_log()
    if not ok then
        out("COROUTINE ERROR: " .. tostring(what))
        return
    end
    if what == "over" or coroutine.status(C.co) == "dead" then
        local r = C.result or {}
        C.record_result()
        out(
            "GAME OVER outcome="
                .. tostring(r.outcome)
                .. " winner="
                .. tostring(r.winner)
                .. " reason="
                .. tostring(r.reason)
                .. " round="
                .. tostring(r.round)
                .. " mastery="
                .. ser(r.mastery)
        )
        return
    end
    C.ans()
end

-- ---------------------------------------------------------------------------
-- S119: the decision record. Every answer the PILOTED seat delivers is one
-- JSON line in <dir>/decisions.jsonl: the position, the decision, the bot's
-- ranked answers for the same seat and the answer given. The game's result is
-- the last line. Training and test data for a later learned policy; the bot's
-- own seat is not recorded. Never throws (a failed record must not stop play).
-- ---------------------------------------------------------------------------
-- The encoder and the position are shared with the harness's decision record
-- (scripts/bot_match/recorder.lua, learned policy stage 0): one shape for both.
local json = Game.Recorder.json

local function rec_position()
    return Game.Recorder.position(ME)
end

C.rec_n = 0
local function rec_write(row)
    local fh = io.open(DIR .. "/decisions.jsonl", "a")
    if fh then
        fh:write(json(row), "\n")
        fh:close()
    end
end

function C.record(item, ans)
    local ok, err = pcall(function()
        local d = item.decision
        local ctx = {}
        for k, v in pairs(d and type(d.context) == "table" and d.context or {}) do
            if type(v) ~= "function" then
                ctx[k] = v
            end
        end
        local offered, chosen = {}, 0
        for i, a in ipairs(C.answers or {}) do
            if i > 40 then
                break
            end
            offered[i] = { label = tostring(a.label), value = a.value, point = a.point }
            if a == ans then
                chosen = i
            end
        end
        C.rec_n = C.rec_n + 1
        rec_write({
            kind = "decision",
            n = C.rec_n,
            seed = tonumber(A.seed) or 1,
            p1 = A.p1,
            p2 = A.p2,
            me = ME,
            item_kind = item.kind,
            stage = item.stage,
            decision = d and { type = d.type, unit_id = d.unit_id, options = d.options, context = ctx } or nil,
            position = rec_position(),
            bot_answers = offered,
            bot_rank_of_answer = chosen, -- 0 = not one of the bot's answers
            answer = { label = ans.label, value = ans.value, point = ans.point },
        })
    end)
    if not ok then
        C.sticky[#C.sticky + 1] = "decision record failed: " .. tostring(err)
    end
end

function C.record_result()
    if C.rec_done then
        return
    end
    C.rec_done = true
    pcall(function()
        local r = C.result or {}
        local function result_of(pk)
            -- owner ruling 2026-11-20: both decks short at one Refresh with equal mastery is a draw (winner "draw")
            return (r.winner == nil or r.winner == "draw") and "draw" or ((r.winner == pk) and "win" or "loss")
        end
        -- two piloted seats: the row is the game's, each seat's result beside it (ME is only the seat that
        -- answered last)
        local both = PILOTED.player1 and PILOTED.player2
        local who = both and "both" or ME
        rec_write({
            kind = "result",
            seed = tonumber(A.seed) or 1,
            p1 = A.p1,
            p2 = A.p2,
            me = who,
            seat_results = both and { player1 = result_of("player1"), player2 = result_of("player2") } or nil,
            -- the piloted seat's own result; the game's ("win" by someone, or a draw) is game_outcome
            outcome = both and tostring(r.outcome) or result_of(ME),
            me_result = both and nil or result_of(ME),
            game_outcome = r.outcome,
            winner = r.winner,
            reason = r.reason,
            round = r.round,
            mastery = r.mastery,
            decisions = C.rec_n,
        })
    end)
end

-- the answer shapes a decision accepts (scripts/play_console/shapes.lua)
local SHAPES = dofile((ROOT .. "/scripts/play_console/shapes.lua"):gsub("\\", "/"))
C.shapes = SHAPES
C.refusals = {}

---The bot's list as the console offers it (scripts/play_console/shapes.lua S.offered): an action menu
---without the dead generic fallbacks.
function C.offered(item, answers)
    return SHAPES.offered(item and item.decision, answers, Game.Recorder.is_dead_answer)
end

local function print_shapes(item)
    local d = item.decision
    if not C.answers then
        local ok, a = pcall(Bot.answers, item)
        C.answers = C.offered(item, ok and a or {})
    end
    out("accepted answer shapes for " .. tostring(d and d.type) .. ":")
    for _, a in ipairs(SHAPES.accepted(d, C.answers)) do
        local ex = type(a.example) == "string" and string.format("%q", a.example) or ser(a.example)
        out("  send(" .. ex .. ")")
    end
    out("  or pick(n) from the list ans() prints")
end

---@param offered boolean the answer is one of the bot's own (pick): always delivered
local function act(ans, offered)
    local item = C.pending
    if not item then
        out("(nothing pending)")
        return
    end
    local ty = item.decision and item.decision.type
    if ty and not offered and (C.refusals[ty] or 0) >= SHAPES.MAX_REFUSALS then
        if not C.answers then
            local ok, a = pcall(Bot.answers, item)
            C.answers = C.offered(item, ok and a or {})
        end
        if not SHAPES.ok(item.decision, C.answers, ans.value) then
            -- the engine gives up on the next unrecognised answer: this one is not delivered
            out(
                "NOT SENT: the engine refused "
                    .. tostring(C.refusals[ty])
                    .. " answers to "
                    .. ty
                    .. " in a row and gives up after the next unrecognised one; "
                    .. ser(ans.value)
                    .. " is not an accepted shape. The prompt is still up."
            )
            print_shapes(item)
            C.ans()
            return
        end
    end
    local log_before = #C.log
    -- the learned-policy record of an action menu exists before the answer lands
    -- (built inside the memory guard when the pilot never asked for ans())
    if C.rec_h and item.decision and item.decision.type == "action_choose_action" then
        pcall(C.rec_h.observe, item)
    end
    C.record(item, ans)
    C.history[#C.history + 1] = {
        round = State.round,
        type = item.decision and item.decision.type or item.kind,
        label = ans.label,
        value = ans.value,
    }
    Bot._act(item, ans)
    C.go()
    -- the engine's refusal streak for this decision type, read off its own amber re-prompt line
    if ty then
        local fresh = {}
        for i = log_before + 1, #C.log do
            fresh[#fresh + 1] = C.log[i]
        end
        if SHAPES.refused(ty, fresh) then
            C.refusals[ty] = (C.refusals[ty] or 0) + 1
            if C.refusals[ty] >= SHAPES.MAX_REFUSALS and C.pending then
                out(
                    "WARNING: "
                        .. C.refusals[ty]
                        .. " answers to "
                        .. ty
                        .. " refused in a row; the console now sends only accepted shapes."
                )
                print_shapes(C.pending)
            end
        else
            C.refusals[ty] = 0
        end
    end
end

function pick(n)
    local a = C.answers and C.answers[n]
    if not a then
        out("no answer " .. tostring(n))
        return
    end
    act(a, true)
end

function send(value)
    act({ value = value, label = "me" })
end

function go()
    C.go()
end

function show(full)
    C.show(full)
end

function ans()
    C.ans()
end

function card(name)
    local db = CARD_DB[name]
    if not db then
        out("no card " .. tostring(name))
        return
    end
    out(name .. ": " .. ser(db, -2))
end

function dist(a, b)
    local function pos(v)
        if type(v) == "string" then
            for uid, u in pairs(State.units) do
                if uid == v or short(uid) == v then
                    return u.position, uid
                end
            end
            -- a husk id ("husk_3") reads the husk's position
            local h = State.husks and State.husks[v]
            if h then
                return h.position, v
            end
        end
        return v
    end
    local pa, pb = pos(a), pos(b)
    local ax, az = xz(pa)
    local bx, bz = xz(pb)
    if not (ax and az and bx and bz) then
        out("dist: unknown unit / husk / point " .. tostring(ax and b or a))
        return nil
    end
    return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
end

function U(name)
    for uid, u in pairs(State.units) do
        if uid == name or short(uid) == name then
            return uid, u
        end
    end
    -- S117 (play-test O): a short name -- "polinore", "gateway" -- matches a
    -- unit id prefix or the card name (case-insensitive) when it names ONE unit.
    local q = tostring(name):lower()
    local hit, hu, n = nil, nil, 0
    for uid, u in pairs(State.units) do
        local s = short(uid):lower()
        local cn = tostring(u.card_name or ""):lower()
        if s:sub(1, #q) == q or cn:find(q, 1, true) then
            n = n + 1
            hit, hu = uid, u
        end
    end
    if n == 1 then
        return hit, hu
    end
    if n > 1 then
        out("U: '" .. tostring(name) .. "' names " .. n .. " units -- use the full id")
    end
end

-- main loop
local HDIR = (ROOT .. "/scripts/play_console"):gsub("\\", "/")
assert(loadfile(HDIR .. "/helpers.lua"))(HDIR)

---Run one command chunk (a file of Lua) and return what it printed.
function C.run_chunk(path)
    C.buf = {}
    local f, err = loadfile(path)
    if not f then
        out("LOAD ERROR: " .. tostring(err))
    else
        local ok, e = xpcall(f, debug.traceback)
        if not ok then
            out("ERROR: " .. tostring(e))
        end
    end
    if #C.sticky > 0 then
        out("-- refused this chunk:")
        for _, s in ipairs(C.sticky) do
            out("   " .. s)
        end
        C.sticky = {}
    end
    return table.concat(C.buf, "\n")
end
if CONSOLE_LIB then
    return C
end
io.stdout:setvbuf("no")
for line in io.lines() do
    local n, path = line:match("^(%S+)%s+(.+)$")
    if n then
        C.buf = {}
        local f, err = loadfile(path)
        if not f then
            out("LOAD ERROR: " .. tostring(err))
        else
            local ok, e = xpcall(f, debug.traceback)
            if not ok then
                out("ERROR: " .. tostring(e))
            end
        end
        -- refusals the helpers noted (mv / turn): printed even when the chunk
        -- cleared C.buf after them
        if #C.sticky > 0 then
            out("-- refused this chunk:")
            for _, s in ipairs(C.sticky) do
                out("   " .. s)
            end
            C.sticky = {}
        end
        local tmp = DIR .. "/out/" .. n .. ".tmp"
        local fh = assert(io.open(tmp, "w"))
        fh:write(table.concat(C.buf, "\n"), "\n")
        fh:close()
        os.rename(tmp, DIR .. "/out/" .. n .. ".txt")
    end
end
