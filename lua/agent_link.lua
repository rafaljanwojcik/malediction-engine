-- Agent link (stage 2 S-D, S156; docs/progress/phase_4f.md, docs/dev/agent_bridge.md "Stage 2: the mod side",
-- tasks 3 and 9): the mod's side of the connection to the agent bridge (scripts/agent_bridge/http_adapter.py).
--
-- TTS can only make OUTBOUND HTTP calls (WebRequest, asynchronous, a callback), so the MOD is the client and the
-- bridge the server, on 127.0.0.1 only (no host field anywhere). Every WebRequest of the engine is in this module but
-- one: DeckBuild.fetch_import (lua/deck_build.lua) reads a deck from the official deck builder for the Decks screen.
-- Two lanes, each with at most one request in flight:
--   * the POLL lane: POST /poll, held by the bridge up to 20 s; it returns the agent's answer, a query, nothing new
--     (idle, with the seconds since the agent's last call) or a bye. The next poll is issued from the previous
--     poll's callback (or a back-off timer after a failure), never from a tick;
--   * the POST lane: a queue of /decision, /delivered, /query_result and /bye bodies, sent one at a time in order,
--     retried with back-off on a network failure. A newer decision replaces an older one not yet sent.
-- Pairing (owner decision 4): the bridge shows a 6-digit code in the agent's chat; the player types it into the
-- pairing panel; POST /pair returns the session token. The token is a LOCAL of this file: never a field, never in
-- State, the save, chat or HUD. After a reload the player pairs again (Bot.after_load calls AgentLink.after_load).
-- No automatic answer of any kind (owner decision 3): after 90 s without an answer a popup offers to switch Blue
-- to the built-in bot (Normal = level key `hard`, decision 7); "Keep waiting" offers it again 90 s later.
-- Hidden information: every body is AgentView.payload / AgentView.query, never a second path around them.
-- Lua 5.2 / MoonSharp: no require, io, os or debug; one do-block (no main-chunk local); `local x = nil` in loops.

AgentLink = {}
do
    local AL = AgentLink

    AL.PORT = 8766
    AL.BASE = "http://127.0.0.1:8766"
    -- (S178 round 8, M-E) 2: every answer's number is echoed (round 7 K-C); the hello names it
    AL.PROTOCOL = 2
    AL.SEAT = "player2"
    ---Seconds an agent decision may wait before the popup offers the switch (and again after "Keep waiting").
    AL.STUCK_S = 90
    ---The pump's period: the thinking line and the popup are repainted at most this often.
    AL.PUMP_S = 1
    ---(2026-12-23) The table narrates what the agent is doing: the words for each activity key a poll reply carries
    ---(scripts/agent_bridge/http_adapter.py ACTIVITY_KEYS), on the thinking line as "Blue (Agent) <words>... 0:12".
    ---Edit the words here; a key not in this table reads the plain "is thinking..." line.
    AL.NARRATION = {
        decks = "is studying both decks",
        lessons = "is checking its notes from earlier games",
        -- (2026-12-24, the plan rework: docs/dev/agent_game_plan.md) the setup plan at the planning step, the game plan
        -- at the first deploy decision, the round check from round 2 on and an amend
        setup_write = "is writing its setup plan",
        plan_write = "is writing its game plan",
        plan_read = "is going back to its game plan",
        plan_check = "is checking its game plan",
        plan_amend = "is changing its game plan",
        board = "is reading the board",
        attack = "is weighing an attack",
        threats = "is checking what you can do to it",
        distances = "is measuring distances",
        husks = "is looking at the husks",
        card = "is reading a card",
        rules = "is checking the rules",
        move = "is making its move",
    }
    ---Seconds an activity is shown after the agent's command set it (the median gap between its commands is about
    ---6.5 s, p90 12 s); and the least seconds a line stays up.
    AL.NARRATION_FRESH_S = 12
    AL.NARRATION_MIN_S = 2
    ---"is writing its setup plan" / "is writing its game plan" stays until another key replaces it, the plan is told
    ---stored (plan_done / plan_stage), or this many seconds pass (composing a plan takes 10 to 20 s with no command in
    ---between).
    AL.NARRATION_STICKY_S = 90
    AL.NARRATION_STICKY = { setup_write = true, plan_write = true }
    ---The games whose setup plan was told stored ({ [game_id] = true }; its chat line said, its planning step not
    ---raised again): kept across a link's reset
    AL.plan_told = {}
    ---(2026-12-24) The games whose "has its game plan" chat line was said: kept across a link's reset
    AL.game_plan_told = {}
    ---(2026-12-23) The planning step (docs/dev/agent_bridge.md "The planning step"): the decision type it is raised as,
    ---owned by the agent's seat, before anyone's first prompt; and the fixed heading the prompt bar shows above the
    ---narration for as long as it is up.
    AL.PLAN_STEP = "agent_plan"
    AL.PLAN_HEADING = "is preparing its setup plan, please wait"
    ---S413 (owner, 2026-12-30: "we want the agent to plan, thats the whole point"): during the planning step, with
    ---the link paired, the AL.STUCK_S popup does not come; at its time the panel under the prompt bar
    ---(engineAgentPlanWait) shows this line beside a small grey "Switch to Normal".
    AL.PLAN_WAIT_TEXT = "The agent is planning the game. This is its longest step; play starts as soon as it is done."
    ---Back-off after a failed request, by consecutive failure.
    AL.BACKOFF_S = { 1, 2, 4, 8, 15, 30 }
    ---Consecutive failures before a paired link reads "lost".
    AL.LOST_AFTER = 3
    ---The biggest reply this module decodes.
    AL.MAX_REPLY = 256 * 1024
    ---(round 4, F-C) a poll reply up to this many bytes is decoded at once (a few small tables); a bigger one over
    ---frames.
    AL.INLINE_DECODE = 2048
    ---(round 5, REVIEW5A G-D) a /snapshot reply above this is refused unread (the bot takes the decision): measured
    ---replies are 1-13 KB (the rows ride in them)
    AL.MAX_SNAPSHOT_REPLY = 64 * 1024
    ---(round 6, REVIEW6A I-C) every other route's reply (/hello, /pair, /pair_request, /delivered, /decided_by_bot,
    ---/query_result, /decision, /bye) above this is refused unread, in either mode (measured: at most 88 B, /hello);
    ---they are decoded in the request's callback, in one call
    AL.MAX_SMALL_REPLY = 4096
    ---(round 6, I-C) a /poll reply while the mirror is on (it carries the queries' write-backs; measured at most 463
    ---bytes over round 5's six chained games); with the mirror off the poll lane keeps AL.MAX_REPLY
    AL.MAX_POLL_REPLY = 32 * 1024
    ---Fix round: pump steps (about a second each) a request may stay without its callback before it is given up.
    AL.STALL_PUMPS = 40
    ---Fix round: network failures a /bye is retried before the link is dropped anyway.
    AL.BYE_TRIES = 5
    ---U7: posts of the opponent style (/setup) tried quickly before the Decks screen is told it failed (each
    ---SETUP_RETRY_S apart; a post with no answer after SETUP_TIMEOUT_S counts as failed); after that one post every
    ---SETUP_SLOW_S until the connector answers. Every later hello of the game sends it again.
    AL.SETUP_TRIES = 4
    AL.SETUP_RETRY_S = 3
    AL.SETUP_TIMEOUT_S = 6
    AL.SETUP_SLOW_S = 20
    ---U7: the serial of the last /setup post (never reset: a late reply of any earlier post is dropped)
    AL.setup_serial = 0
    ---Fix round: refusals of a /decision (4xx) re-sent before the link reads lost; /hello 409s retried.
    AL.DECISION_REFUSALS = 3
    AL.HELLO_CONFLICTS = 3
    ---S178 mirror: decisions in a row the built-in bot had to take (round 4, F-A) before the mod stops sending
    ---snapshots this game (a hello starts them again).
    AL.MIRROR_FAIL_CAP = 5
    ---S178 mirror: pump steps (about a second each) a capture may stay unfinished before it is given up.
    AL.MIRROR_STALL_PUMPS = 30
    ---(REVIEW3B M1) pump steps a /snapshot post may wait for the bridge's build before the mod gives it up: the
    ---build's own grace (AL.BUILD_GRACE_S) and more. A /snapshot is never posted twice: a stalled one ends BOT.
    AL.SNAPSHOT_STALL_PUMPS = 180
    ---The query ops the agent may send (AgentView.query's set; "orders" is the bridge's own).
    AL.QUERY_OPS = {
        deck = true,
        view = true,
        toward = true,
        reach_point = true,
        reach = true,
        card = true,
        place_near = true,
        check_move = true,
        check_place = true,
        odds = true,
        threats = true,
        combos = true,
        husks = true,
        kill_plan = true,
        -- S293: the facts a plan rule is checked on at a landing (AgentView AB.rule_facts)
        rule_facts = true,
    }

    -- The session token (decision 4): this upvalue only. Specs read it from the request headers they capture.
    local token = nil

    ---The link's state and counters. Public, plain data, never the token.
    function AL._reset_fields()
        AL.state = "off" -- off | unpaired | pairing | paired | lost
        AL.purpose = nil -- "start" (the menu's Hard button) | "analysis" (the menu's Deck Analyser) | "reload"
        AL.player_color = nil -- the colour that clicked Hard (a string; the Player is re-fetched)
        AL.game_id = nil
        AL.typed = ""
        AL.reason = nil -- the pairing panel's status line
        AL.tries_left = nil
        AL.queue = {}
        AL.post_busy = false
        AL.poll_busy = false
        AL.polling = false
        AL.hello_done = false
        AL.fails = 0
        AL.agent_seen_s = nil
        AL.over_sent = false
        -- base / base_id: the wait at the agent's last answer to item base_id (the clock restarts there)
        AL.popup = { shown = false, mode = nil, id = nil, next_at = AL.STUCK_S, base = 0, base_id = nil }
        -- S413: the planning step's patience panel (engineAgentPlanWait) is up
        AL.plan_wait = false
        AL.painted = nil
        -- (2026-12-23) the narration: the agent's activity ({ key, t = when it was set, on AL._narr_clock }), the
        -- line shown (its key, false for the plain line, nil before any) and since when
        AL.activity = nil
        AL.narr_shown = nil
        AL.narr_since = 0
        -- (2026-12-23) the connector's game plan switch, as its hello said (`game_plan`): on, the game opens with the
        -- planning step (AL.begin_planning); an older connector says nothing and counts as off
        AL.plan_on = false
        -- U7 (2026-12-28): the opponent style wanted for this game ({ game_id, style, seeker, deck }; AL.send_setup),
        -- where its /setup stands (AL.setup_settled: "none" | "pending" | "ok" | "failed", and why), the posts of
        -- the current round of tries and the one in flight (its serial; a reply of an older post is not this one's)
        AL.setup_want = nil
        AL.setup_state = "none"
        AL.setup_why = nil
        AL.setup_tries = 0
        AL.setup_inflight = nil
        -- (owner, 2026-12-28) a menu start on a link kept from the analyser or an earlier game: its first hello may
        -- find no connector (AL._hello then opens the pairing panel)
        AL._reused = false
        AL.panel_open = false
        AL.hello_busy = false
        AL.ages = {}
        AL.dec_refusals = 0
        AL.conflicts = 0
        AL.switch_waited = nil
        AL.menu_epoch = nil
        AL._starting = false
        AL.stats = { requests = 0, polls = 0, posts = 0, answers = 0, queries = 0, refused = 0, errors = 0 }
        -- S178 mirror (phase I): the bridge builds the /decision body and answers queries from a snapshot
        -- (lua/agent_snapshot.lua). mirror: the hello agreed (same code stamp); mirror_cur: the decision whose
        -- snapshot the bridge holds ({ id, objs = the capture's numbered tables for its write-backs });
        -- mirror_pending: a capture under way ({ packet, serial, job, chain }; round 7, K-A: its chain owns it);
        -- mirror_terrain: the terrain the bridge holds
        AL.mirror = false
        -- (connector setup) the bridge allows the slow path (AGENT_BRIDGE_ALLOW_SLOW; its hello's mirror.slow_ok)
        AL.mirror_slow_ok = false
        AL.mirror_cur = nil
        AL.mirror_pending = nil
        AL.mirror_posting = nil
        AL.mirror_terrain = nil
        AL.mirror_fails = 0
        AL.stats.mirrored, AL.stats.bot_decided, AL.stats.writebacks, AL.stats.wb_dropped = 0, 0, 0, 0
        -- S178 mirror (phase II): the rows too are built on the bridge. mirror_wait: the item whose rows the bridge
        -- builds ({ id, gen }: from the capture to the reply); mirror_parked: an answer that reached the mod before
        -- its rows; (round 4, F-A) bot_decided: the decision the built-in bot took ({ id, gen, why })
        AL.mirror_wait = nil
        AL.mirror_parked = nil
        AL.reply_hold = nil
        AL.bot_decided = nil
        -- (round 6, J-C) the open chains (AL._chain); the decision whose capture was made again (AL._mirror_redo)
        AL.chains = {}
        AL.mirror_redo = nil
        -- (round 6 part two, J-F) the decision whose capture met an object in motion and was taken again
        AL.mirror_moving = nil
        -- (round 7, K-D) the state the shown item's installed rows were built in (AL._rows_stamp)
        AL.rows_stamp = nil
        -- the capture serial and the reply epoch are never reused (a reset keeps counting)
        AL.mirror_serial = AL.mirror_serial or 0
        AL.reply_epoch = AL.reply_epoch or 0
        AL.stats.rows_mirrored = 0
        -- (live_setup_g1, fault 1) the sequence number of the last answer a poll reply brought on this link (0: none
        -- since the hello). Every poll names it (`got`): the bridge hands an answer out again only when the poll
        -- after the one that carried it says it never arrived, and a copy of one already received is dropped
        AL.got_seq = 0
    end
    ---The link generation (bumped by a pairing, a cancelled pairing, a lost token, a disarm and AL._unstick, a lane
    ---whose callback never came; always through AL._new_gen, which ends the older generation's chains with their
    ---defined outcome: older callbacks and timers are dropped) and the pump's (bumped by a disarm only).
    AL.gen = 0
    AL.pgen = 0
    AL._reset_fields()

    -- ---------------------------------------------------------------------
    -- JSON: the bodies are encoded with AgentView.json (the console's encoder); the replies are decoded here,
    -- strictly and bounded (a reply is data, never code).
    -- ---------------------------------------------------------------------

    local function utf8_char(cp)
        if cp < 0x80 then
            return string.char(cp)
        elseif cp < 0x800 then
            return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
        elseif cp >= 0xD800 and cp <= 0xDFFF then
            return "?"
        end
        return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
    end

    local ESC = { ['"'] = '"', ["\\"] = "\\", ["/"] = "/", b = "\b", f = "\f", n = "\n", r = "\r", t = "\t" }

    ---Decode a JSON text; nil for anything that is not exactly one JSON value (never throws).
    ---@param s any
    ---@return any
    -- (round 6, P1e) the decoders' searches run on a window of the text, never on the whole reply: in TTS every
    -- string.find / string.match copies its WHOLE subject string first (MoonSharp's KopiLua string library), so a
    -- search per value in a 13 KB reply copied 13 KB per value (one decode step measured 111 ms live; the byte budget
    -- bounds the bytes read, not the bytes copied). Exact: the same positions and the same matches as the search on
    -- the whole text (the class patterns match one character; a number cut by the window is matched again on the text).
    AL.DECODE_WINDOW = 256
    ---The first position >= p of one character of class `pat` in s, or nil (s:find(pat, p) for a one-char class).
    local function wfind(s, pat, p)
        local n = #s
        local w = AL.DECODE_WINDOW
        while p <= n do
            local e = p + w - 1
            local i = s:sub(p, e):find(pat)
            if i then
                return p + i - 1
            end
            p = e + 1
        end
        return nil
    end
    AL._wfind = wfind
    ---s:match("^-?%d+%.?%d*[eE][-+]?%d+", pos) or s:match("^-?%d+%.?%d*", pos), on a window
    local function wnum(s, pos)
        local w = s:sub(pos, pos + 63)
        local m = w:match("^-?%d+%.?%d*[eE][-+]?%d+") or w:match("^-?%d+%.?%d*")
        if m and (#m == #w or w:sub(#m + 1, #m + 1):match("^[eE]")) then
            -- the window may have cut the number (its digits, or an exponent after the e): the whole text decides
            m = s:match("^-?%d+%.?%d*[eE][-+]?%d+", pos) or s:match("^-?%d+%.?%d*", pos)
        end
        return m
    end
    AL._wnum = wnum

    function AL.decode(s)
        if type(s) ~= "string" or #s == 0 or #s > AL.MAX_REPLY then
            return nil
        end
        local pos = 1
        local value = nil
        local function skip()
            pos = wfind(s, "[^ \t\r\n]", pos) or (#s + 1)
        end
        local function str()
            local out = {}
            pos = pos + 1
            while true do
                local j = wfind(s, '["\\]', pos)
                if not j then
                    error("unterminated string", 0)
                end
                out[#out + 1] = s:sub(pos, j - 1)
                if s:sub(j, j) == '"' then
                    pos = j + 1
                    return table.concat(out)
                end
                local e = s:sub(j + 1, j + 1)
                if ESC[e] then
                    out[#out + 1] = ESC[e]
                    pos = j + 2
                elseif e == "u" then
                    local hex = s:sub(j + 2, j + 5)
                    if not hex:match("^%x%x%x%x$") then
                        error("bad escape", 0)
                    end
                    out[#out + 1] = utf8_char(tonumber(hex, 16))
                    pos = j + 6
                else
                    error("bad escape", 0)
                end
            end
        end
        value = function(depth)
            if depth > 20 then
                error("too deep", 0)
            end
            skip()
            local c = s:sub(pos, pos)
            if c == "{" then
                local t = {}
                pos = pos + 1
                skip()
                if s:sub(pos, pos) == "}" then
                    pos = pos + 1
                    return t
                end
                while true do
                    skip()
                    if s:sub(pos, pos) ~= '"' then
                        error("key expected", 0)
                    end
                    local k = str()
                    skip()
                    if s:sub(pos, pos) ~= ":" then
                        error(": expected", 0)
                    end
                    pos = pos + 1
                    t[k] = value(depth + 1)
                    skip()
                    local d = s:sub(pos, pos)
                    pos = pos + 1
                    if d == "}" then
                        return t
                    elseif d ~= "," then
                        error(", expected", 0)
                    end
                end
            elseif c == "[" then
                local t = {}
                local n = 0
                pos = pos + 1
                skip()
                if s:sub(pos, pos) == "]" then
                    pos = pos + 1
                    return t
                end
                while true do
                    n = n + 1
                    t[n] = value(depth + 1)
                    skip()
                    local d = s:sub(pos, pos)
                    pos = pos + 1
                    if d == "]" then
                        return t
                    elseif d ~= "," then
                        error(", expected", 0)
                    end
                end
            elseif c == '"' then
                return str()
            elseif s:sub(pos, pos + 3) == "true" then
                pos = pos + 4
                return true
            elseif s:sub(pos, pos + 4) == "false" then
                pos = pos + 5
                return false
            elseif s:sub(pos, pos + 3) == "null" then
                pos = pos + 4
                return nil
            end
            local num = wnum(s, pos)
            if not num then
                error("value expected", 0)
            end
            pos = pos + #num
            local v = tonumber(num)
            if v == nil or v ~= v or v == math.huge or v == -math.huge then
                error("bad number", 0)
            end
            return v
        end
        local ok, out = pcall(function()
            local v = value(1)
            skip()
            if pos <= #s then
                error("trailing text", 0)
            end
            return v
        end)
        if ok then
            return out
        end
        return nil
    end

    ---(round 4, F-C) values a resumable decode reads per step (and the clock, when there is one, every 64).
    AL.DECODE_NODES = 600
    ---(round 5, REVIEW5A G-D) and bytes of the text per step: one huge string (or a run of escapes) is read over
    ---several steps, never in one.
    AL.DECODE_BYTES = 2048
    ---(round 5, G-D) budget bytes an escape costs beyond its own (measured: an escape is the slow part, about 10x a
    ---plain byte run)
    AL.DECODE_ESCAPE_COST = 6

    ---(round 4, F-C; round 5, G-D) a resumable decode of JSON text `s`: the same values and the same refusals as
    ---AL.decode, read AL.DECODE_NODES values and AL.DECODE_BYTES bytes (or AgentSnapshot.STEP_MS of the clock) per
    ---step. Returns { step = fn }: step() -> done, value (nil for anything AL.decode refuses). Never throws.
    ---@param s any
    ---@return table
    function AL.decode_async(s, nodes)
        local out = { done = false, value = nil }
        if type(s) ~= "string" or #s == 0 or #s > AL.MAX_REPLY then
            out.done = true
            out.step = function()
                return true, nil
            end
            return out
        end
        nodes = nodes or AL.DECODE_NODES
        local bytes = AL.DECODE_BYTES
        local pos = 1
        local p0 = 1 -- where this step began (its byte budget)
        local extra = 0 -- an escape costs more than its bytes (AL.DECODE_ESCAPE_COST each)
        local stack = {} -- open containers: { t = table, kind = "{" | "[", n = count, key = pending key }
        local root, have_root = nil, false
        local PENDING = {} -- a string cut by the byte budget of a step (its progress kept in `sp`)
        local sp = nil
        local resume = nil -- what to do with that string once it is read
        local function skip()
            pos = wfind(s, "[^ \t\r\n]", pos) or (#s + 1)
        end
        local function left()
            return bytes - (pos - p0) - extra
        end
        local function str()
            if not sp then
                sp = {}
                pos = pos + 1
            end
            while true do
                local room = left()
                if room <= 0 then
                    -- (the pieces read so far joined now: the last step never joins a whole string of pieces)
                    sp = { table.concat(sp) }
                    return PENDING
                end
                local j = wfind(s, '["\\]', pos)
                if not j then
                    error("unterminated string", 0)
                end
                if j - pos > room then
                    -- plain text only: cut anywhere (the pieces are joined as they were)
                    sp[#sp + 1] = s:sub(pos, pos + room - 1)
                    pos = pos + room
                    sp = { table.concat(sp) }
                    return PENDING
                end
                sp[#sp + 1] = s:sub(pos, j - 1)
                if s:sub(j, j) == '"' then
                    pos = j + 1
                    local v = table.concat(sp)
                    sp = nil
                    return v
                end
                local e = s:sub(j + 1, j + 1)
                extra = extra + AL.DECODE_ESCAPE_COST
                if ESC[e] then
                    sp[#sp + 1] = ESC[e]
                    pos = j + 2
                elseif e == "u" then
                    local hex = s:sub(j + 2, j + 5)
                    if not hex:match("^%x%x%x%x$") then
                        error("bad escape", 0)
                    end
                    sp[#sp + 1] = utf8_char(tonumber(hex, 16))
                    pos = j + 6
                else
                    error("bad escape", 0)
                end
            end
        end
        ---Read a string, then `k(v)`; when the bytes of the step run out first, `k` waits for the next step.
        local function with_str(k)
            local v = str()
            if v == PENDING then
                resume = function()
                    local v2 = str()
                    if v2 == PENDING then
                        return false
                    end
                    k(v2)
                    return true
                end
                return
            end
            k(v)
        end
        local function key_of(e)
            return function(k)
                e.key = k
                skip()
                if s:sub(pos, pos) ~= ":" then
                    error(": expected", 0)
                end
                pos = pos + 1
            end
        end
        -- a finished value goes into the container on top (or is the root)
        local function put(v)
            local top = stack[#stack]
            if not top then
                root, have_root = v, true
                return
            end
            if top.kind == "[" then
                top.n = top.n + 1
                top.t[top.n] = v
            else
                top.t[top.key] = v
                top.key = nil
            end
        end
        -- after a value inside a container: "," or its close
        local function after()
            while true do
                local top = stack[#stack]
                if not top then
                    return
                end
                skip()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if (top.kind == "[" and d == "]") or (top.kind == "{" and d == "}") then
                    stack[#stack] = nil
                    put(top.t)
                elseif d == "," then
                    if top.kind == "{" then
                        skip()
                        if s:sub(pos, pos) ~= '"' then
                            error("key expected", 0)
                        end
                        with_str(key_of(top))
                    end
                    return
                else
                    error(", expected", 0)
                end
            end
        end
        local function put_after(v)
            put(v)
            after()
        end
        -- one value (a container is opened, a scalar is put)
        local function one()
            skip()
            local c = s:sub(pos, pos)
            if c == "{" or c == "[" then
                if #stack >= 20 then
                    error("too deep", 0)
                end
                pos = pos + 1
                skip()
                local close = c == "{" and "}" or "]"
                if s:sub(pos, pos) == close then
                    pos = pos + 1
                    put({})
                    after()
                    return
                end
                local e = { t = {}, kind = c, n = 0 }
                stack[#stack + 1] = e
                if c == "{" then
                    if s:sub(pos, pos) ~= '"' then
                        error("key expected", 0)
                    end
                    with_str(key_of(e))
                end
                return
            end
            if c == '"' then
                with_str(put_after)
                return
            end
            local v -- every branch assigns it (not inside a loop: the MoonSharp bare-local trap does not apply)
            if s:sub(pos, pos + 3) == "true" then
                pos = pos + 4
                v = true
            elseif s:sub(pos, pos + 4) == "false" then
                pos = pos + 5
                v = false
            elseif s:sub(pos, pos + 3) == "null" then
                pos = pos + 4
                v = nil
            else
                local num = wnum(s, pos)
                if not num then
                    error("value expected", 0)
                end
                pos = pos + #num
                v = tonumber(num)
                if v == nil or v ~= v or v == math.huge or v == -math.huge then
                    error("bad number", 0)
                end
            end
            put_after(v)
        end
        out.step = function()
            if out.done then
                return true, out.value
            end
            local clock = (os and os.time) and AL._clock or nil
            local limit = ((AgentSnapshot and AgentSnapshot.STEP_MS) or 4) / 1000
            local t0 = nil
            if clock then
                local okc, t = pcall(clock)
                t0 = okc and type(t) == "number" and t or nil
            end
            p0, extra = pos, 0
            local ok, err = pcall(function()
                local n = 0
                while not have_root do
                    if resume then
                        local r = resume
                        resume = nil
                        if r() == false then
                            resume = resume or r
                            return
                        end
                    else
                        one()
                    end
                    n = n + 1
                    if not have_root and (n >= nodes or left() <= 0 or resume) then
                        return
                    end
                    if t0 and n % 64 == 0 then
                        local okc, t = pcall(clock)
                        if okc and type(t) == "number" and t - t0 >= limit then
                            return
                        end
                    end
                end
                skip()
                if pos <= #s then
                    error("trailing text", 0)
                end
            end)
            if not ok then
                out.err = err
                out.done, out.value = true, nil
                return true, nil
            end
            if have_root then
                out.done, out.value = true, root
                return true, root
            end
            return false, nil
        end
        return out
    end

    ---A body as JSON text (AgentView.json, the console's encoder; a tiny fallback for a load without it).
    ---@param t table
    ---@return string
    function AL.encode(t)
        if AgentView and AgentView.json then
            return AgentView.json(t)
        end
        local parts = {}
        for k, v in pairs(t) do
            local x = type(v) == "string" and ('"' .. v:gsub('[%c"\\]', "") .. '"') or tostring(v)
            parts[#parts + 1] = '"' .. tostring(k) .. '":' .. x
        end
        table.sort(parts)
        return "{" .. table.concat(parts, ",") .. "}"
    end

    -- ---------------------------------------------------------------------
    -- Timers. Wait.time never calls back inline in TTS; the busted mock does, and a retry loop would recurse, so
    -- an inline callback is parked instead (AL._parked, fired by AL.run_parked in specs) -- Bot._schedule's pattern.
    -- ---------------------------------------------------------------------

    AL._parked = {}

    ---Run `fn` after `seconds`, unless the link has moved to another generation meanwhile.
    ---@param seconds number
    ---@param fn function
    function AL._after(seconds, fn, pump)
        -- a transport timer dies with its link generation (a re-pairing, a lost token); the pump's own timer
        -- lives until the link is disarmed (AL.pgen), so a wrong code never stops the thinking line or the popup
        local key = pump and "pgen" or "gen"
        local gen = AL[key]
        local function run()
            if gen == AL[key] then
                fn()
            end
        end
        if not (Wait and Wait.time) then
            table.insert(AL._parked, run)
            return
        end
        local returned = false
        local ok = pcall(Wait.time, function()
            if not returned then
                table.insert(AL._parked, run)
                return
            end
            run()
        end, seconds)
        returned = true
        if not ok then
            table.insert(AL._parked, run)
        end
    end

    ---Specs: fire every parked timer once (those parked meanwhile wait for the next call).
    ---@return integer how many ran
    function AL.run_parked()
        local list = AL._parked
        AL._parked = {}
        for _, fn in ipairs(list) do
            fn()
        end
        return #list
    end

    local function backoff()
        local i = math.max(1, math.min(AL.fails, #AL.BACKOFF_S))
        return AL.BACKOFF_S[i]
    end

    -- ---------------------------------------------------------------------
    -- The transport
    -- ---------------------------------------------------------------------

    ---Read a finished request (TTS's WebRequest instance, read in its callback and never kept): status and body.
    ---A network failure is status 0; a reply whose body is not JSON has a nil body.
    ---@param req any
    ---@return integer status, any body
    function AL._read(req, raw)
        local status, text = 0, nil
        pcall(function()
            -- fix round: no response code is a failure (0), never a success
            local code = tonumber(req.response_code)
            if code and code > 0 then
                status = code
            end
            text = req.text
        end)
        if type(text) ~= "string" then
            return status, nil
        end
        -- (round 6, REVIEW6A I-C) a reply bigger than its route ever needs is refused unread (body nil)
        if (not raw and #text > AL.MAX_SMALL_REPLY) or (raw == "big" and AL.mirror and #text > AL.MAX_POLL_REPLY) then
            return status, nil
        end
        if raw and #text <= AL.MAX_REPLY and (raw ~= "big" or #text > AL.INLINE_DECODE) then
            -- (REVIEW3B; round 4, F-C) a snapshot's reply, and a poll reply that is not small, are decoded over frames
            -- (AL.decode_async), never in the request's callback
            return status, text
        end
        return status, AL.decode(text)
    end

    ---One POST of a JSON body to the bridge. `cb(status, body)` runs once, in the link generation it was sent in
    ---(a reset, a re-pairing or a reload drops it). Never throws.
    ---@param route string
    ---@param body table
    ---@param cb function
    function AL._request(route, body, cb)
        local gen = AL.gen
        local headers = { ["Content-Type"] = "application/json" }
        if token and route ~= "/pair" and route ~= "/pair_request" then
            headers.Authorization = "Bearer " .. token
        end
        local done = false
        local function finish(status, reply)
            if done or gen ~= AL.gen then
                return
            end
            done = true
            local ok, err = pcall(cb, status, reply)
            if not ok then
                AL.stats.errors = AL.stats.errors + 1
                AL._note_error(err)
            end
        end
        AL.stats.requests = AL.stats.requests + 1
        local okb, data = true, body
        if type(body) ~= "string" then
            -- never an empty table: AgentView.json writes one as "[]", and the bridge takes objects only
            body.protocol = body.protocol or AL.PROTOCOL
            -- (round 7, REVIEW7A L-B) every post after the pairing names this Lua VM (the bridge drops another VM's)
            if route ~= "/pair" and route ~= "/pair_request" then
                body.vm = body.vm or AL.VM
            end
            okb, data = pcall(AL.encode, body)
        end
        if not okb then
            finish(0, nil)
            return
        end
        local okw = pcall(function()
            WebRequest.custom(AL.BASE .. route, "POST", true, data, headers, function(req)
                -- (S410) any answer, in any generation: the connector's address is allowed
                pcall(AL._host_answered)
                local st, rep = AL._read(req, (route == "/snapshot" and true) or (route == "/poll" and "big") or nil)
                finish(st, rep)
            end)
        end)
        if not okw then
            finish(0, nil)
        end
    end

    ---A fault inside a callback: counted, one chat line (never any text the agent sent).
    function AL._note_error(_err)
        if printToAll then
            pcall(printToAll, "[Agent] the link to the agent bridge hit an internal error; it keeps going.", {
                r = 1,
                g = 0.7,
                b = 0.4,
            })
        end
    end

    function AL._ok()
        AL.fails = 0
        if AL.state == "lost" then
            AL.state = "paired"
        end
    end

    function AL._fail()
        AL.fails = AL.fails + 1
        if AL.state == "paired" and AL.fails >= AL.LOST_AFTER then
            AL.state = "lost"
        end
    end

    ---One chat line of the link's own (never text the agent sent).
    function AL._say(text)
        if printToAll then
            pcall(printToAll, text, { r = 0.6, g = 0.85, b = 1 })
        end
    end

    ---The bridge no longer knows our token (it restarted, or another pairing replaced us), or it said it is
    ---stopping (fix round M5): pair again -- the pairing panel opens with the reason (fix round: a 401 opens it).
    ---@param reason string|nil
    function AL._token_refused(reason)
        -- round 12d (verifier d): the game's last word is queued (the end's or a switch's /bye) or was sent: the
        -- bridge no longer knows this table and nothing is left to tell it, so the link is dropped -- never a
        -- re-pairing that polls on after the game is over
        local ending = AL.over_sent
        for _, j in ipairs(AL.queue) do
            ending = ending or j.kind == "bye"
        end
        if ending then
            AL.disarm()
            AL._paint_toggle()
            return
        end
        token = nil
        -- (round 7, K-A) the capture, its post or moving wait end with the token (the item is sent again after the
        -- next hello: RESENT); the old generation's timers end with no outcome (the pairing restarts everything)
        AL._mirror_cancel()
        AL._new_gen()
        AL.queue = {}
        -- (round 3, M-1) the bridge that held the rows is gone: nothing waits for it (the item is sent again)
        AL.mirror_wait, AL.mirror_parked, AL.mirror_cur, AL.rows_stamp = nil, nil, nil, nil
        -- round 12d (verifier c): the hello 409 count starts again with the next pairing
        AL.conflicts = 0
        AL.post_busy, AL.poll_busy, AL.polling, AL.hello_done, AL.hello_busy = false, false, false, false, false
        -- (2026-12-23 fix round) the switch is the connector's: unknown until the next hello says it again
        AL.plan_on = false
        if Bot and Bot.set_remote_sink and AL._sink_installed then
            Bot.set_remote_sink(nil)
            AL._sink_installed = false
        end
        if AL.state ~= "off" then
            AL.state = "unpaired"
            AL.reason = reason or "the bridge no longer knows this table: type the new code it shows"
            AL.open_panel(AL.purpose or "reload")
        end
        AL._paint_toggle()
    end

    -- The post lane -------------------------------------------------------

    ---Queue one body for the bridge (in order; a decision replaces an older decision not yet sent).
    ---@param route string
    ---@param body table
    ---@param kind string|nil
    function AL._post(route, body, kind)
        if kind == "decision" then
            for i = #AL.queue, 1, -1 do
                local j = AL.queue[i]
                if j.kind == "decision" and not j.busy then
                    table.remove(AL.queue, i)
                end
            end
        end
        table.insert(AL.queue, { route = route, body = body, kind = kind, tries = 0 })
        AL._pump_posts()
    end

    function AL._pump_posts()
        if AL.post_busy or not token or not AL.hello_done then
            return
        end
        local job = AL.queue[1]
        if not job then
            return
        end
        AL.post_busy = true
        AL.ages.post = 0
        job.busy = true
        AL.stats.posts = AL.stats.posts + 1
        AL._request(job.route, job.body, function(status, r)
            AL.post_busy = false
            job.busy = false
            if status == 401 and job.kind ~= "bye" then
                AL._token_refused()
                return
            end
            local ending = false
            for _, j in ipairs(AL.queue) do
                ending = ending or j.kind == "bye"
            end
            if (status == 0 or status >= 500) and not (ending and job.tries + 1 >= AL.BYE_TRIES) then
                job.tries = job.tries + 1
                AL._fail()
                AL._later("post_backoff", backoff(), AL._pump_posts)
                return
            end
            -- 200, a refusal a retry cannot fix (400, 409, 413, 415), or a /bye given up on (fix round: a dead
            -- bridge never holds the link): the job is done either way
            if status > 0 and status < 500 then
                AL._ok()
            end
            for i, j in ipairs(AL.queue) do
                if j == job then
                    table.remove(AL.queue, i)
                    break
                end
            end
            -- (a snapshot's refusal is handled in its own `after`: never re-sent as is)
            if job.kind == "decision" and status > 0 and not ending and not job.snapshot then
                AL._decision_posted(status)
            end
            if job.after then
                job.after(status, r)
            end
            AL._pump_posts()
        end)
    end

    ---Fix round M6: a /decision the bridge refused is never left unsent. A 409 (the bridge does not know this
    ---game) says hello again, which re-installs the sink; any other 4xx marks the engine's item unsent
    ---(Bot.set_remote_sink, the call that marks it) so the next tick sends it again. Capped: a refusal that
    ---persists reads `lost`, with the reason.
    ---@param status integer
    function AL._decision_posted(status)
        if status == 200 then
            AL.dec_refusals = 0
            return
        end
        AL.dec_refusals = AL.dec_refusals + 1
        if AL.dec_refusals > AL.DECISION_REFUSALS then
            AL.state = "lost"
            AL.reason = "the agent bridge refused the decision (" .. tostring(status) .. "); restart it and pair again"
            AL._say("[Agent] The agent bridge keeps refusing the decision (" .. tostring(status) .. ").")
            return
        end
        if status == 409 then
            AL._hello()
        elseif Bot and Bot.set_remote_sink and AL._sink_installed then
            Bot.set_remote_sink(AL.sink)
        end
    end

    -- The poll lane -------------------------------------------------------

    function AL._poll()
        if AL.poll_busy or not AL.polling or not token then
            return
        end
        AL.poll_busy = true
        AL.ages.poll = 0
        AL.stats.polls = AL.stats.polls + 1
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        -- (2026-12-23) `planning`: the planning step is up; a connector that has the plan stored says plan_done again
        local body = { game_id = AL.game_id, last_id = st.id, got = AL.got_seq or 0 }
        if AL.planning_open() then
            body.planning = true
        end
        AL._request("/poll", body, function(status, r)
            if type(r) == "string" then
                -- (round 4, F-C) a big reply: decoded over frames, then read as any reply (the lane stays busy)
                local gen0 = AL.gen
                local dec = AL.decode_async(r)
                -- (round 6, J-C) a lost decode frame: the decode is finished at once and the reply read as any
                -- (its item ends in the next poll: the lane restarts); a fault there frees the lane and polls again
                local c = AL._chain("poll_decode", function()
                    if gen0 ~= AL.gen then
                        return
                    end
                    local okd, v = pcall(function()
                        local done, val = dec.step()
                        local guard = 0
                        while not done and guard < 100000 do
                            guard = guard + 1
                            done, val = dec.step()
                        end
                        return val
                    end)
                    if okd then
                        AL._poll_reply(status, v)
                    else
                        AL.poll_busy = false
                        AL._poll()
                    end
                end, nil, { gen = gen0 })
                local function more()
                    if gen0 ~= AL.gen then
                        AL._chain_end(c)
                        return
                    end
                    local tq = AL.perf_t0()
                    local done, v = dec.step()
                    AL.perf_end("poll.decode", tq, "-")
                    if not done then
                        AL._frame(c, more)
                        return
                    end
                    AL._chain_end(c)
                    AL._poll_reply(status, v)
                end
                more()
                return
            end
            AL._poll_reply(status, r)
        end)
    end

    ---A poll's reply, decoded (AL._poll).
    function AL._poll_reply(status, r)
        local tq = AL.perf_t0()
        AL._poll_reply_in(status, r)
        AL.perf_end("poll.reply", tq, type(r) == "table" and r.kind or "-")
    end

    function AL._poll_reply_in(status, r)
        do
            AL.poll_busy = false
            if status == 401 then
                AL._token_refused()
                return
            end
            if status ~= 200 or type(r) ~= "table" then
                -- a failure, a non-200 or a body that is not JSON: no answer yet; back off, then poll again
                AL._fail()
                AL._later("poll_backoff", backoff(), AL._poll)
                return
            end
            AL._ok()
            if type(r.agent_seen_s) == "number" then
                AL.agent_seen_s = r.agent_seen_s
            end
            AL._note_narration(r)
            local pgen = AL.gen
            if r.kind == "answer" then
                -- (live_setup_g1, fault 1) received: the next poll says so. A copy of an answer already received
                -- (the bridge re-sent it after a poll that left before this one's reply was read) is not delivered
                -- twice: the engine would refuse the second and its refusal would read as this answer's outcome
                local aseq = AL.answer_seq(r.seq)
                if aseq ~= nil and aseq == AL.got_seq then
                    r = { kind = "idle", writebacks = r.writebacks }
                elseif aseq ~= nil then
                    AL.got_seq = aseq
                end
            end
            local function item()
                if pgen ~= AL.gen then
                    return -- the link started again meanwhile (its own poll runs)
                end
                if r.kind == "answer" then
                    AL._deliver(r)
                elseif r.kind == "query" then
                    AL._query(r)
                elseif r.kind == "bye" then
                    -- fix round M5: the bridge is stopping (its token dies with it): the seat keeps waiting, the
                    -- pairing panel opens for the bridge's next code (the popup still offers the switch at 90 s)
                    AL._token_refused("the agent bridge stopped: start it again in your chat app and type the new code")
                    return
                end
                AL._poll()
            end
            -- S178 mirror: what the bridge's query builds changed in the view's and the bot's memory, applied one per
            -- frame before the reply's item (which reads it)
            if type(r.writebacks) == "table" and #r.writebacks > 0 then
                AL._apply_writebacks(r.writebacks, item)
            else
                item()
            end
        end
    end

    -- ---------------------------------------------------------------------
    -- Decisions, answers, queries
    -- ---------------------------------------------------------------------

    ---Bot.remote_sink: post the packet's body (AgentView.payload, the one path to the agent). Never throws.
    ---@param packet table
    function AL.sink(packet)
        -- S178 mirror: the bridge builds the body (and the rows) from a snapshot
        if AL._mirror_ok(packet) then
            AL._mirror_send(packet)
            return
        end
        -- (connector setup) a mirror past its fail cap never falls back to building here, unless the bridge allows it
        if AL.mirror == true and AL.mirror_fails >= AL.MIRROR_FAIL_CAP and not AL.mirror_slow_ok then
            AL._mirror_pause(nil)
            return
        end
        AL._sink_local(packet)
    end

    ---The body built here: the path of a game whose bridge has no mirror (or runs other code, or turned it off).
    function AL._sink_local(packet)
        if not (AgentView and AgentView.payload) then
            return
        end
        if Bot and Bot.recipe_reset then
            Bot.recipe_reset() -- (round 5, H-I)
        end
        AL.mirror_cur = nil
        -- (S186 cover round: an outside entry -- no quiet section can be open here)
        if Engagement and Engagement.quiet_heal then
            Engagement.quiet_heal()
        end
        local ok, body = pcall(AgentView.payload, packet)
        if not ok or type(body) ~= "table" then
            return
        end
        body.game_id = AL.game_id
        -- (round 4, F-B) every post names the mod's capture serial: the bridge never takes an older build after it
        AL.mirror_serial = AL.mirror_serial + 1
        body.serial = AL.mirror_serial
        body.vm = AL.VM
        AL._post("/decision", body, "decision")
    end

    -- ---------------------------------------------------------------------
    -- S178 mirror: the snapshot instead of the body and the rows. (round 4, F-A) The mod NEVER builds the agent's
    -- rows or body itself while the mirror is on: when the bridge cannot serve one decision, that decision is taken
    -- by the built-in bot (AL._bot_decides: Bot.remote_bot_once, the take-over's path for one decision), the bridge is
    -- told (/decided_by_bot), and the agent keeps the next ones. AL.MIRROR_FAIL_CAP of those in a row turn the mirror
    -- off for the game (the mod then builds every decision, as before the mirror existed); a hello turns it on again.
    --
    -- One capture per send, numbered (AL.mirror_serial); everything after it is tied to that serial, the item's id
    -- and its generation. Every exit ends in one of: SHOWN (the bridge holds the body), RESENT (the item is marked
    -- unsent, the next tick sends it again), BOT (the built-in bot takes this decision) or MOVED ON (another decision
    -- is current, or a newer capture or a hello replaced this one: it sends itself). The exits:
    --   capture done, the capture was replaced or cancelled ......... the canceller's (a newer send, or a hello:
    --                                                                  Bot.set_remote_sink marks the item unsent)
    --   capture done, another decision is current ................... MOVED ON
    --   capture done, no text ....................................... BOT
    --   capture done, an object was moving (J-F) .................... the capture taken again ONCE, AL.MOVING_WAIT_S
    --                                                                  later (the wait owns mirror_posting; a lost
    --                                                                  timer or a generation bump: taken again now)
    --   capture done ................................................ the /snapshot post
    --   the post's frame is lost (J-C) .............................. the capture made again ONCE, then BOT
    --   post: 0 / 5xx ............................................... retried by the queue (the item stays busy;
    --                                                                  the bridge answers a retry from its build)
    --   post: 401 ................................................... the pairing flow (hello: RESENT)
    --   post: 409 ................................................... hello (RESENT)
    --   post: any other non-200, or a reply that is not JSON ........ BOT
    --   post: 200 { ok = false } .................................... BOT (or MOVED ON: { moved_on = true })
    --   post: 200 { ok = true }, another decision is current ........ MOVED ON (its write-back taken back)
    --   post: 200 { ok = true }, its rows do not install ............ BOT (its write-back taken back)
    --   post: 200 { ok = true } ..................................... SHOWN
    --   post job dropped from the queue by a later decision post .... that post's
    --   the capture stops advancing (AL.MIRROR_STALL_PUMPS) ......... BOT
    --   the post waits past AL.SNAPSHOT_STALL_PUMPS ................. BOT (never posted twice)
    --   the rows are awaited and nothing builds them any more ....... BOT (AL._rows_busy)
    --   a lane stalls (AL._unstick: a new generation) ............... every chain of the old generation ends with
    --                                                                  its own outcome (AL._new_gen); a /snapshot in
    --                                                                  flight: BOT
    --   the token is refused ........................................ the capture / post / wait end: RESENT
    -- ---------------------------------------------------------------------

    ---The clock (review B): the wait the agent sees runs from when its decision is SHOWN. While an item is being
    ---built on the bridge the clock holds; a build that takes longer than AL.BUILD_GRACE_S counts again after it (a
    ---bridge that never answers must still bring up the stuck popup).
    AL.BUILD_GRACE_S = 60

    ---An item handed to the sink: its build starts now (the clock holds from here until it is shown).
    function AL._building(id)
        local w = (Bot and Bot.remote_wait_s and Bot.remote_wait_s()) or 0
        if AL.popup.base_id ~= id then
            -- (round 3, F2) a new item: its own hold (a capture that moved on leaves nothing behind)
            AL.popup.base, AL.popup.base_id, AL.popup.build_from = 0, id, w
        elseif AL.popup.build_from == nil then
            AL.popup.build_from = w
        end
    end

    ---The decision is in front of the agent: the bridge's build time is taken off its clock.
    function AL._decision_shown(id)
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        if st.id ~= id then
            return
        end
        local w = (Bot.remote_wait_s and Bot.remote_wait_s()) or 0
        if AL.popup.base_id == id and AL.popup.build_from ~= nil then
            AL.popup.base = (AL.popup.base or 0) + math.max(0, w - AL.popup.build_from)
            AL.popup.build_from = nil
        end
    end

    ---Is the mirror on for this game (the hello agreed, and the bot has not had to take too many in a row)?
    function AL._mirror_on()
        return AL.mirror == true
            and AgentSnapshot ~= nil
            and AgentSnapshot.capture_async ~= nil
            and AL.mirror_fails < AL.MIRROR_FAIL_CAP
    end

    function AL._mirror_ok(packet)
        return AL._mirror_on() and type(packet) == "table" and not packet.final
    end

    ---S178 mirror (phase II): AgentView.rows_defer -- are this item's rows built on the bridge? The same rule as
    ---the body's (AL._mirror_ok), for the item Bot is sending now.
    ---@param item table
    ---@return boolean
    function AL._rows_defer(item)
        local cur = Bot and Bot._remote and Bot._remote.cur
        if not (cur and cur.item == item and item.pk == AL.SEAT and token and AL.hello_done) then
            return false
        end
        return AL._mirror_ok({ id = cur.id, final = cur.final })
    end

    ---Does the bridge still hold item `id`'s rows (a capture under way, its post queued or in flight, the reply being
    ---handled)?
    local function rows_in_flight(id)
        local w = AL.mirror_wait
        if not (w and w.id == id) then
            return false
        end
        local pend = AL.mirror_pending
        if pend and pend.serial == w.serial then
            return true
        end
        if AL.mirror_posting == w.serial then
            return true
        end
        local h = AL.reply_hold
        if h and h.serial == w.serial then
            return true
        end
        for _, j in ipairs(AL.queue) do
            if j.serial == w.serial then
                return true
            end
        end
        return false
    end
    AL._rows_in_flight = rows_in_flight

    ---S178 mirror (phase II): Bot.remote_rows_busy. True while the bridge holds item `id`'s rows, or while the link
    ---is being set up again (a hello out: it sends the item again). (round 4, F-A) With the mirror on, an item whose
    ---rows nobody builds any more is handed to the built-in bot here, never built in TTS; with it off, false (the
    ---rows are built here: the path of a game without the mirror).
    ---@param id any
    ---@return boolean
    function AL._rows_busy(id)
        if rows_in_flight(id) then
            return true
        end
        if not AL._mirror_on() then
            return false
        end
        if AL.hello_busy or not AL.hello_done or not token then
            return true
        end
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        if st.id == id then
            AL._bot_decides({ id = id, gen = st.gen }, nil, "the bridge never received this decision")
        end
        return true
    end

    ---(round 7, L-E) the longest terrain signature the mod keeps (TTS's own: a few dozen bytes a piece).
    AL.MAX_TERRAIN_SIG = 16384

    ---(round 4, F-C) a reply's rows are installed this many per frame.
    AL.ROWS_PER_FRAME = 40

    function AL._mirror_cancel()
        local pend = AL.mirror_pending
        if pend and pend.job then
            pend.job.cancel = true
        end
        -- (round 7, K-A) the chains that own the capture (mirror_pending) and its post or moving wait
        -- (mirror_posting) end here, their marks with them
        local list = {}
        for i, c in ipairs(AL.chains) do
            list[i] = c
        end
        for _, c in ipairs(list) do
            if c.owns and (c.owns.mirror_pending ~= nil or c.owns.mirror_posting ~= nil) then
                AL._chain_end(c)
            end
        end
        -- (round 4, m-2) a reply being handled over frames is MOVED ON by a hello or a newer send: its chain sees the
        -- new epoch at its next step and takes back what it applied (its reply_hold, an older serial, ends with it)
        AL.reply_epoch = (AL.reply_epoch or 0) + 1
    end

    ---The frame scheduler of a sliced capture (the busted mock's Wait.frames runs inline: the capture is then
    ---synchronous).
    function AL._next_frame(fn, frames)
        if Wait and Wait.frames then
            Wait.frames(fn, frames or 1)
        else
            fn()
        end
    end

    -- (round 6, REVIEW6B J-C) The chain registry. Every continuation of this module that runs in a later frame or
    -- after a timer (a capture's steps, its post, the snapshot reply's steps, a poll reply's decode and write-backs,
    -- the function index, a back-off timer, the reload panel) is scheduled through AL._frame / AL._later on a CHAIN
    -- record opened by AL._chain: its name, a progress stamp (bumped by every continuation that runs) and what to do
    -- when it stalls. AL.pump checks every open chain: one that made no step for its cap of pump steps is closed and
    -- its on_stall runs (each on_stall first checks that its own work is still current, else it only drops it). A
    -- frame or timer that comes after its chain was closed does nothing. The only Wait.* calls are AL._next_frame's
    -- and AL._after's; the only callers of those two are AL._frame, AL._later and the pump's own timer
    -- (AL._schedule: the watchdog's clock cannot watch itself). spec/s178_r6b_spec.lua JC0 reads the two files and
    -- fails on any other call site. (AL.chains, the open chains, is a field of AL._reset_fields.)

    -- (round 7, REVIEW7B K-A / L1) The busy marks a chain sets are OWNED by its record: AL._chain writes them when it
    -- opens (opts.owns = { field = value }) and AL._chain_end clears them (each only while it still holds this chain's
    -- value: a newer chain that took the mark over keeps it), on EVERY exit -- its work done, a stall, a cancel, or a
    -- generation bump (AL._new_gen ends every chain bound to the old generation and runs its opts.on_gen outcome). No
    -- other code writes them but AL._reset_fields (which empties AL.chains with them): spec/s178_r7_spec.lua K-A0
    -- reads the file and fails on any other write. rows_in_flight reads them; a mark can therefore never outlive the
    -- chain that set it. (The lanes' own poll_busy / post_busy / hello_busy are the lane watchdog's: AL.pump's ages and
    -- AL._unstick; AL.mirror_wait holds nothing by itself: rows_in_flight needs one of these marks or a queued post.)
    AL.CHAIN_FLAGS = { "mirror_pending", "mirror_posting", "reply_hold" }

    ---Open a chain. `on_stall(held)` runs (pcall'd) when it made no step for `cap` pump steps (AL.MIRROR_STALL_PUMPS);
    ---`held` is false when a mark it owned had been taken over by a newer chain (it was replaced). opts: `owns` (the
    ---marks it sets now and clears at its end), `gen` (bound to that link generation: AL._new_gen ends it) and
    ---`on_gen(held)` (its outcome when a generation bump ends it).
    ---@param name string
    ---@param on_stall function
    ---@param cap integer|nil
    ---@param opts table|nil
    ---@return table
    function AL._chain(name, on_stall, cap, opts)
        local c = {
            name = name,
            progress = 0,
            seen = -1,
            pumps = 0,
            cap = cap or AL.MIRROR_STALL_PUMPS,
            on_stall = on_stall,
            live = true,
            owns = opts and opts.owns or nil,
            gen = opts and opts.gen or nil,
            on_gen = opts and opts.on_gen or nil,
        }
        if c.owns then
            for _, f in ipairs(AL.CHAIN_FLAGS) do
                if c.owns[f] ~= nil then
                    AL[f] = c.owns[f]
                end
            end
        end
        AL.chains[#AL.chains + 1] = c
        return c
    end

    ---Close a chain (its work is done, or it was replaced): later continuations of it do nothing, and the marks it
    ---owns are cleared (those it still holds). Returns false when a mark it owned had been taken over meanwhile.
    ---@return boolean held
    function AL._chain_end(c)
        if not c then
            return true
        end
        c.live = false
        for i = #AL.chains, 1, -1 do
            if AL.chains[i] == c then
                table.remove(AL.chains, i)
            end
        end
        local held = true
        if c.owns then
            for _, f in ipairs(AL.CHAIN_FLAGS) do
                local v = c.owns[f]
                if v ~= nil then
                    if AL[f] == v then
                        AL[f] = nil
                    else
                        held = false
                    end
                end
            end
            c.owns = nil
        end
        return held
    end

    ---(round 7, K-A) A new link generation: every chain bound to an older one is ended (its marks cleared); the
    ---returned function runs their `on_gen` outcomes (the caller runs it once its own state is set, or drops it: a
    ---disarm). The only writer of AL.gen.
    ---@return function settle
    function AL._new_gen()
        AL.gen = AL.gen + 1
        local due = {}
        local list = {}
        for i, c in ipairs(AL.chains) do
            list[i] = c
        end
        for _, c in ipairs(list) do
            if c.live and c.gen ~= nil and c.gen ~= AL.gen then
                local held = AL._chain_end(c)
                if c.on_gen then
                    due[#due + 1] = { fn = c.on_gen, held = held }
                end
            end
        end
        return function()
            for _, d in ipairs(due) do
                local ok, err = pcall(d.fn, d.held)
                if not ok then
                    AL.stats.errors = AL.stats.errors + 1
                    AL._note_error(err)
                end
            end
        end
    end

    ---The one frame scheduler of this module's work: `fn` runs in a later frame as a step of chain `c` (nothing when
    ---the chain was closed meanwhile).
    ---@param c table a record of AL._chain
    ---@param fn function
    ---@param frames integer|nil
    function AL._frame(c, fn, frames)
        if type(c) ~= "table" or c.live == nil then
            error("AL._frame: a continuation needs its chain")
        end
        AL._next_frame(function()
            if not c.live then
                return
            end
            c.progress = c.progress + 1
            fn()
        end, frames)
    end

    ---A timer of the link (a back-off, a retry) as a chain of one step: `fn(held)` runs ONCE after `seconds` in the
    ---link generation it was set in; a timer that never fires is run by the pump `seconds` + AL.MIRROR_STALL_PUMPS pump
    ---steps later (the lane it restarts can never stay stuck); a timer that fires after that (or after its chain was
    ---ended) does nothing. (round 7, K-A) A generation bump ends it: `opts.on_gen(held)` is then its outcome (none:
    ---the bump's own restart of the lanes covers it). opts.owns: the marks it holds while it waits.
    ---@param name string
    ---@param seconds number
    ---@param fn function
    ---@param opts table|nil
    ---@return table chain the timer's chain (S247: a caller whose wait is over ends it with AL._chain_end)
    function AL._later(name, seconds, fn, opts)
        local c = nil
        local function run()
            if c.live and c.gen == AL.gen then
                fn(AL._chain_end(c))
            end
        end
        c = AL._chain(name, fn, math.ceil((tonumber(seconds) or 0) / AL.PUMP_S) + AL.MIRROR_STALL_PUMPS, {
            owns = opts and opts.owns or nil,
            gen = AL.gen,
            on_gen = opts and opts.on_gen or nil,
        })
        AL._after(seconds, run)
        return c
    end

    ---AL.pump's check of every open chain.
    function AL._check_chains()
        local list = {}
        for i, c in ipairs(AL.chains) do
            list[i] = c
        end
        for _, c in ipairs(list) do
            if c.live then
                if c.progress ~= c.seen then
                    c.seen, c.pumps = c.progress, 0
                else
                    c.pumps = c.pumps + 1
                end
                if c.pumps > c.cap then
                    local held = AL._chain_end(c)
                    AL.stats.stalls = (AL.stats.stalls or 0) + 1
                    -- (round 7, K-A / REVIEW7A L-A) a chain never acts for a generation that is not its own: one
                    -- bound to an older generation (missed by a bump) ends with its generation outcome, not its stall's
                    local act = c.on_stall
                    if c.gen ~= nil and c.gen ~= AL.gen then
                        act = c.on_gen or function() end
                    end
                    local ok, err = pcall(act, held)
                    if not ok then
                        AL.stats.errors = AL.stats.errors + 1
                        AL._note_error(err)
                    end
                end
            end
        end
    end

    ---The capture's clock (os.time is fractional in TTS, about 1 ms resolution; a step budget is AgentSnapshot's
    ---SN.STEP_MS). nil where os is missing: the entry budget alone.
    function AL._clock()
        return os.time()
    end

    ---Is item `id` of generation `gen` still the one in front of the seat? (round 5) and, for capture `serial`, has
    ---no answer been taken since it began (a refused decision is sent again over frames; an answer the agent sent
    ---meanwhile was taken and is being carried out: the capture of the refused one is stale)
    local function current(id, gen, serial)
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        if not (st.id == id and st.gen == gen) then
            return false
        end
        local a = AL.mirror_answers0
        if serial ~= nil and a and a.serial == serial and (st.answers or 0) ~= a.n then
            return false
        end
        return true
    end

    function AL._mirror_send(packet)
        AL._mirror_cancel()
        AL.mirror_serial = AL.mirror_serial + 1
        local serial = AL.mirror_serial
        local pend = { packet = packet, serial = serial }
        -- (round 5, REVIEW5B H-I) the recipe map holds only the item in front (MoonSharp keeps weak keys)
        if Bot and Bot.recipe_reset then
            Bot.recipe_reset()
        end
        do
            local st0 = Bot and Bot.remote_status and Bot.remote_status() or {}
            AL.mirror_answers0 = { serial = serial, n = st0.answers or 0 }
        end
        -- (round 6, REVIEW6B J-D / F1) a re-sent decision whose rows are installed (a refusal, a stale answer, a
        -- hello) is waited for like a first send: an answer to it parks until its reply is SHOWN (the write-back the
        -- agent's body was built with is in TTS before the answer runs)
        AL.mirror_wait = {
            id = packet.id,
            gen = packet.gen,
            serial = serial,
            resend = (not packet.rows_pending) or nil,
        }
        AL._building(packet.id)
        -- (round 6, J-C) the capture's chain: its send frame and every step; a capture that stops advancing is given
        -- up and the built-in bot takes the decision (round 4, F-A). (round 7, K-A) it owns mirror_pending.
        pend.chain = AL._chain("capture", function(held)
            if not held then
                return -- replaced: the newer capture's
            end
            if pend.job then
                pend.job.cancel = true
            end
            AL._mirror_cancel()
            AL._bot_decides(packet, serial, "the capture stopped")
        end, nil, { owns = { mirror_pending = pend } })
        -- (round 5, REVIEW5B H-G) the capture's first step (the freeze, when the index is ready) runs in a frame of its
        -- own: never inside the sink (Bot.tick's call)
        AL._frame(pend.chain, function()
            if AL.mirror_pending ~= pend then
                return -- replaced or cancelled meanwhile
            end
            AL._mirror_start(pend, packet, serial)
        end)
    end

    ---(round 6 part two, J-F) seconds before a capture that met an object in motion is taken again.
    AL.MOVING_WAIT_S = 1

    ---(round 6, REVIEW6B J-C) a capture whose post was lost: made again ONCE for this decision (a new serial), then
    ---the built-in bot takes it.
    function AL._mirror_redo(packet, serial, why)
        -- (round 7, K-D) a re-send of a shown decision whose state has not changed keeps what it showed
        if AL._resend_unchanged(packet) then
            AL._keep_shown(packet, serial)
            return "kept"
        end
        local r = AL.mirror_redo
        if not (r and r.id == packet.id and r.gen == packet.gen) then
            r = { id = packet.id, gen = packet.gen, n = 0 }
            AL.mirror_redo = r
        end
        if r.n < 1 then
            r.n = r.n + 1
            AL.stats.redone = (AL.stats.redone or 0) + 1
            AL._mirror_send(packet)
            return "redone"
        end
        AL._bot_decides(packet, serial, why)
        return "bot"
    end

    ---(round 5, H-G) the capture itself, a frame after the send.
    function AL._mirror_start(pend, packet, serial)
        local clock = (os and os.time) and AL._clock or nil
        local what = packet.type
        -- (round 6, P1) the frames of this capture (its first step included): the "capture.frames" line
        pend.nframes = 1
        local function timed(fn)
            AL._frame(pend.chain, function()
                pend.nframes = pend.nframes + 1
                local j = pend.job
                local kind = "encode"
                if j and j.encoded then
                    kind = "finish"
                elseif j and not j.frozen then
                    kind = "index"
                end
                local was_frozen = j and j.frozen
                local t0 = AL.perf_t0()
                fn()
                -- (S178 round 9, VERIFY9 MINOR-1 / N-A) the step that found the capture stale (another prompt in
                -- front: the other seat's silent hand-gated window) did no work: no sample, so the /bye step counts
                -- never tell that prompt. A stale capture's earlier steps did real work (index slices the re-send
                -- does not repeat) and keep theirs: the counts are those of a game without that prompt
                if t0 and not (j and j.stale) then
                    if j and not was_frozen and j.frozen then
                        kind = "freeze"
                    end
                    local okc, t = pcall(AL.perf_clock)
                    local ms = (okc and type(t) == "number") and math.max(0, (t - t0) * 1000) or 0
                    AL.perf_add("capture." .. kind, ms, what)
                    local budget = tonumber(AgentSnapshot.STEP_MS) or 4
                    if ms > budget then
                        -- the largest frame-step work past the capture's budget
                        AL.perf_add("capture.over_budget", ms - budget, tostring(what) .. " " .. kind)
                    end
                end
            end)
        end
        local t_first = AL.perf_t0()
        -- (round 7, REVIEW7A L-H) the game is read only while this item's decision is the one in front
        local function still()
            local cur = Bot and Bot._remote and Bot._remote.cur
            local st = Bot and Bot.remote_status and Bot.remote_status() or {}
            return cur ~= nil
                and cur.id == packet.id
                and st.gen == packet.gen
                and (cur.decision == nil or (State and State.pending_decision == cur.decision))
        end
        pend.job = AgentSnapshot.capture_async(
            { seat = AL.SEAT, terrain_known = AL.mirror_terrain, clock = clock, still = still },
            timed,
            function(text, cjob)
                if AL.mirror_pending ~= pend then
                    return -- replaced or cancelled: the canceller's
                end
                AL._chain_end(pend.chain) -- (round 7, K-A) mirror_pending is cleared with it
                -- (round 6, P1) a COUNT, not milliseconds: the line's avg is frames per capture, max the most
                -- (round 8, VERIFY8 H2) not for a stale capture (another seat's prompt was in front): a sample per
                -- such capture would count those prompts in the /bye report
                if AL.PERF_ON and not (type(cjob) == "table" and cjob.stale) then
                    AL.perf_add("capture.frames", pend.nframes, what)
                end
                if type(cjob) == "table" and cjob.stale then
                    -- (round 7, REVIEW7A L-H) another prompt was in front before the game was read: nothing was read
                    -- or sent; RESENT (Bot.set_remote_sink marks the item unsent: it is sent again once it is back
                    -- in front)
                    AL.stats.stale_freeze = (AL.stats.stale_freeze or 0) + 1
                    -- (round 8, M-B audit) nothing of this capture reached the bridge: its serial is given back (the
                    -- re-send takes it), so the serials the bridge sees never skip because another prompt was in front
                    if AL.mirror_serial == serial then
                        AL.mirror_serial = serial - 1
                    end
                    local ww = AL.mirror_wait
                    if ww and ww.serial == serial then
                        AL.mirror_wait = nil
                    end
                    if Bot and Bot.set_remote_sink and AL._sink_installed then
                        Bot.set_remote_sink(AL.sink)
                    end
                    return
                end
                if not current(packet.id, packet.gen, serial) then
                    return -- MOVED ON
                end
                if not text then
                    AL._bot_decides(packet, serial, "the capture failed")
                    return
                end
                -- (round 6 part two, REVIEW6B J-F) an object was in motion while its facts were read (frames after
                -- the freeze): the capture is taken again ONCE, AL.MOVING_WAIT_S later (the rows stay the bridge's
                -- meanwhile: mirror_posting); a second one ships as it is
                if type(cjob) == "table" and cjob.moving then
                    local mm = AL.mirror_moving
                    if not (mm and mm.id == packet.id and mm.gen == packet.gen) then
                        mm = { id = packet.id, gen = packet.gen, n = 0 }
                        AL.mirror_moving = mm
                    end
                    if mm.n < 1 then
                        mm.n = mm.n + 1
                        AL.stats.moving_redone = (AL.stats.moving_redone or 0) + 1
                        -- (round 7, REVIEW7B K-A / L1) the wait owns mirror_posting (cleared at its end, whatever
                        -- ends it); its one outcome, also when a generation bump ends it (AL._unstick): the capture
                        -- taken again, unless replaced or MOVED ON
                        local function retake(held)
                            if not held then
                                return -- a newer capture took the rows over
                            end
                            if AL.mirror_serial ~= serial or not current(packet.id, packet.gen, serial) then
                                return -- MOVED ON
                            end
                            AL._mirror_send(packet)
                        end
                        AL._later("capture_moving", AL.MOVING_WAIT_S, retake, {
                            owns = { mirror_posting = serial },
                            on_gen = retake,
                        })
                        return
                    end
                end
                -- (round 5, L1) `replied`: the snapshot reply's own write-back is applied (until then a query's
                -- write-back that came first, in a poll reply, waits for it: `later`)
                AL.mirror_cur = { id = packet.id, gen = packet.gen, serial = serial, seq = 0, replied = false }
                -- the snapshot is JSON already: the envelope is written around it in pieces, one frame each (round 4,
                -- F-C: the join of a big text is never stacked on another step)
                local head = '{"game_id":"'
                    .. tostring(AL.game_id)
                    .. '","id":'
                    .. tostring(packet.id)
                    .. ',"gen":'
                    .. tostring(packet.gen)
                    .. ',"serial":'
                    .. tostring(serial)
                    .. ',"vm":"'
                    .. tostring(AL.VM):gsub("[^%w%.%-]", "")
                    .. '","protocol":'
                    .. tostring(AL.PROTOCOL)
                    .. ',"snapshot":'
                -- (round 6, J-C) the post's frame, a chain of its own: lost, the capture is made again once, then
                -- the built-in bot takes the decision (AL._mirror_redo). (round 7, K-A) it owns mirror_posting (the
                -- capture's rows are still the bridge's while the post waits for its frame: AL._rows_busy)
                local pc = AL._chain("post", function(held)
                    if not held then
                        return -- replaced meanwhile
                    end
                    if AL.mirror_serial ~= serial or not current(packet.id, packet.gen, serial) then
                        return -- MOVED ON
                    end
                    AL._mirror_redo(packet, serial, "the snapshot post never went out")
                end, nil, { owns = { mirror_posting = serial } })
                AL._frame(pc, function()
                    AL._chain_end(pc)
                    if AL.mirror_serial ~= serial or not current(packet.id, packet.gen, serial) then
                        return -- MOVED ON
                    end
                    local tp = AL.perf_t0()
                    AL._post("/snapshot", head .. text .. "}", "decision")
                    AL.perf_end("post", tp, packet.type)
                    local pj = AL.queue[#AL.queue]
                    if pj and pj.route == "/snapshot" then
                        pj.serial = serial
                        pj.snapshot = true
                        pj.after = function(status, r)
                            AL._snapshot_posted(packet, serial, status, r)
                        end
                        pj.packet = packet
                    end
                end)
            end
        )
        -- (the first step runs inside capture_async: the freeze when the function index is ready, else an index slice)
        local j1 = pend.job
        -- (round 9, N-A) a first step that found the capture stale did no work: no sample (as in timed above)
        if not (type(j1) == "table" and j1.stale) then
            AL.perf_end((j1 and j1.frozen) and "capture.freeze" or "capture.index", t_first, packet.type)
        end
    end

    ---The bridge's reply to a snapshot (the exits in the table above), handled over frames: the reply's decode
    ---(resumable, AL.decode_async), the write-back, the rows' install (AL.ROWS_PER_FRAME a frame) and a parked answer,
    ---each in frames of its own (the busted mock runs frames inline); between them the item is re-checked (a newer
    ---capture, a hello, another decision: MOVED ON), and an answer that arrives meanwhile parks (AL._rows_busy). Any
    ---exit after the write-back was applied takes it back first (REVIEW4A E-D: only the keys it wrote).
    function AL._snapshot_posted(packet, serial, status, r)
        local w = AL.mirror_wait
        -- (round 7, K-A) the reply's hold on the rows (reply_hold) is its chain's: cleared when the chain ends; the
        -- rows stop being awaited (mirror_wait) here
        local function unwait()
            local ww = AL.mirror_wait
            if ww and ww.serial == serial then
                AL.mirror_wait = nil
            end
        end
        if serial ~= AL.mirror_serial then
            -- (round 3, R3) a newer capture replaced this one (a hello sent the item again): MOVED ON
            unwait()
            return
        end
        if status == 401 then
            unwait()
            return -- the pairing flow (its hello re-installs the sink): RESENT
        end
        if status == 409 then
            unwait()
            -- the bridge does not know this game: hello again (Bot.set_remote_sink marks the item unsent): RESENT
            AL._hello()
            return
        end
        local hold = { serial = serial, epoch = AL.reply_epoch }
        local function live()
            return serial == AL.mirror_serial and AL.reply_epoch == hold.epoch
        end
        local reply_undo = nil
        local function take_back()
            local mc = AL.mirror_cur
            if mc and mc.serial == serial then
                mc.add_undo = nil
            end
            if reply_undo then
                local u = reply_undo
                reply_undo = nil
                pcall(u)
            end
        end
        local function bot(why, detail)
            take_back()
            unwait()
            AL._bot_decides(packet, serial, why, detail)
            return "stop"
        end
        local function moved_on()
            take_back()
            unwait()
            return "stop"
        end
        local steps = {}
        local k = 0
        local shown_done = false
        -- (round 5, H-C; round 6, J-C) the reply's chain, watched by AL.pump. Stalled before SHOWN: what it applied is
        -- taken back and the built-in bot takes the decision. Stalled after SHOWN (REVIEW6B m3): the decision is the
        -- agent's, never handed to the bot; the chain only completes its leftover (the parked answer, step 5)
        local chain = nil
        local function chain_end()
            AL._chain_end(chain)
        end
        chain = AL._chain("reply", function()
            if shown_done then
                -- (round 7, REVIEW7A L-A / Y1) only while this reply is still the current one (the check nxt() makes
                -- before every step): a newer send owns any answer parked now (another decision's)
                if live() then
                    pcall(steps[5])
                end
            elseif live() then
                bot("the reply stopped", "no step for " .. AL.MIRROR_STALL_PUMPS .. " pumps at reply step " .. k)
            else
                take_back()
                unwait()
            end
        end, nil, { owns = (w and w.serial == serial) and { reply_hold = hold } or nil })
        local function nxt()
            k = k + 1
            local f = steps[k]
            if not f then
                chain_end()
                return
            end
            if not live() then
                chain_end()
                moved_on()
                return -- MOVED ON
            end
            local tq = AL.perf_t0()
            local okf, res = pcall(f)
            AL.perf_end(AL.REPLY_STEP_NAMES[k] or "reply.other", tq, packet.type)
            if not okf then
                AL.stats.errors = AL.stats.errors + 1
                AL._note_error(res)
                -- (round 5, L1) the bridge's log names the step, never the engine's message
                chain_end()
                bot("the reply could not be used", "a fault in reply step " .. k)
                return
            end
            if res == "again" then
                k = k - 1
                AL._frame(chain, nxt)
            elseif res ~= "stop" then
                AL._frame(chain, nxt)
            else
                chain_end()
            end
        end
        local rows_data, rows, ri = nil, nil, 0
        local function shown()
            shown_done = true
            reply_undo = nil
            -- (round 7, K-D) the state the installed rows were built in (a first send: its rows installed now)
            if packet.rows_pending then
                AL.rows_stamp = AL._rows_stamp(packet.id, packet.gen)
            end
            local mc = AL.mirror_cur
            if mc and mc.serial == serial then
                mc.add_undo = nil
            end
            unwait()
            AL.mirror_fails = 0
            AL.stats.mirrored = AL.stats.mirrored + 1
            AL._decision_shown(packet.id)
        end
        local dec = nil
        -- step 1: the reply's text, decoded over frames (resumable: a budget of nodes a frame)
        steps[1] = function()
            if type(r) == "string" and #r > AL.MAX_SNAPSHOT_REPLY then
                return bot("the bridge's reply is too large", "a reply of " .. #r .. " bytes")
            end
            if type(r) == "string" then
                dec = dec or AL.decode_async(r)
                local done, v = dec.step()
                if not done then
                    return "again"
                end
                r = v
            end
            if status ~= 200 or type(r) ~= "table" or r.ok ~= true then
                unwait()
                if type(r) == "table" and r.moved_on == true then
                    return "stop" -- (round 4, F-B) the bridge took a newer post of this mod: MOVED ON
                end
                -- (round 5, REVIEW5A G-C) the bridge's reason CODE, mapped to the mod's own sentence: no text of the
                -- bridge is ever shown in the chat or stored
                local why = (status ~= 200 and ("the bridge answered " .. tostring(math.floor(tonumber(status) or 0))))
                    or AL.BOT_REASONS[type(r) == "table" and r.code or ""]
                    or AL.BOT_REASON_OTHER
                return bot(why)
            end
            if not current(packet.id, packet.gen) then
                return moved_on()
            end
            if tonumber(r.id) ~= nil and (tonumber(r.id) ~= packet.id or tonumber(r.serial) ~= serial) then
                -- the bridge built another decision's body than the one posted: never shown as this one
                return bot("the bridge built another decision")
            end
            -- (round 7, REVIEW7A L-E) no text of the bridge is kept in TTS: the terrain it holds is stored only when it
            -- is TTS's OWN signature of the terrain now (the mirror echoes the snapshot's ~tsig), within a length cap
            if
                type(r.terrain) == "string"
                and r.terrain ~= ""
                and #r.terrain <= AL.MAX_TERRAIN_SIG
                and AgentSnapshot
                and AgentSnapshot.terrain_sig
                and r.terrain == AgentSnapshot.terrain_sig()
            then
                AL.mirror_terrain = r.terrain
            end
        end
        -- step 2: the write-back (its rows decoded with it, as data)
        steps[2] = function()
            if not current(packet.id, packet.gen) then
                return moved_on()
            end
            if r.writeback ~= nil then
                local okw, rd, undo = AL._apply_writeback(packet.id, serial, r.writeback, true, true)
                reply_undo = undo
                if not okw then
                    -- (round 5, L1) the refusal's reason (a path name or a rule, never a value) goes to the bridge
                    return bot("a write-back was refused", AL.last_wb_refusal)
                end
                rows_data = rd
            end
            -- (round 5, L1) a query of this capture answered before this reply was handled: its write-back came in
            -- a poll reply and waited (AL._apply_writeback); applied now, after this one, in their order
            -- (round 6, REVIEW6B J-D / m2) a poll write-back of this capture applied from now until SHOWN is taken
            -- back with this one (AL._apply_writeback chains its undo here)
            local mc = AL.mirror_cur
            if mc and mc.id == packet.id and mc.serial == serial then
                mc.add_undo = function(u)
                    local u1 = reply_undo
                    reply_undo = function()
                        u()
                        if u1 then
                            u1()
                        end
                    end
                end
            end
            local later = AL._replied(packet.id, serial)
            if later ~= nil then
                local okl, _, undo2 = AL._apply_writeback(packet.id, serial, later, true, true)
                if okl and undo2 then
                    local u1 = reply_undo
                    reply_undo = function()
                        undo2()
                        if u1 then
                            u1()
                        end
                    end
                elseif not okl then
                    -- (REVIEW6B m1) refused: nothing of it was written (all or nothing); counted, never silent
                    AL.stats.wb_refused = (AL.stats.wb_refused or 0) + 1
                end
            end
            -- (round 6, REVIEW6B J-D / F1) no rows to install (a re-send): SHOWN right after the write-back, in the
            -- same frame (an answer landing in the next frame is delivered on this body's memory, never undone)
            if not packet.rows_pending then
                shown()
            end
        end
        -- step 3: the rows, rebuilt from data and checked, AL.ROWS_PER_FRAME a frame, then installed at once
        steps[3] = function()
            if not current(packet.id, packet.gen) then
                return moved_on()
            end
            if not packet.rows_pending then
                return
            end
            local cur = Bot and Bot._remote and Bot._remote.cur
            if not (cur and cur.id == packet.id and AgentView and AgentView.rows_check) then
                return bot("the rows were refused", "no item to install them on")
            end
            if rows == nil then
                local okc, n = pcall(AgentView.rows_check, cur.item, rows_data, AL.SEAT)
                if not okc then
                    AL.last_rows_refusal = tostring(n)
                    return bot("the rows were refused", AL.last_rows_refusal)
                end
                rows, ri = { n = n }, 0
            end
            local last = math.min(rows.n, ri + AL.ROWS_PER_FRAME)
            for i = ri + 1, last do
                local okr, row = pcall(AgentView.row_from_data, cur.item, rows_data[i], AL.SEAT)
                if not okr then
                    AL.last_rows_refusal = tostring(row)
                    return bot("the rows were refused", AL.last_rows_refusal)
                end
                rows[i] = row
            end
            ri = last
            if ri < rows.n then
                return "again"
            end
            rows.n = nil
            local oks, swhy = Bot.remote_set_options(packet.id, packet.gen, rows)
            if not oks then
                return bot("the rows were refused", "the install: " .. tostring(swhy))
            end
            AL.stats.rows_mirrored = AL.stats.rows_mirrored + 1
            -- (round 5, found by the plan-pilot probe game X2) SHOWN in the same frame as the install: an answer that
            -- lands in the next frame is delivered on these rows (they are no longer pending), and the decision moving
            -- on then must not take back the write-back the agent's decision was built with (its journal cursor: the
            -- next decision repeated the events)
            return shown()
        end
        -- step 4: shown
        steps[4] = function()
            if shown_done then
                return
            end
            if not current(packet.id, packet.gen) then
                return moved_on()
            end
            shown()
        end
        -- step 5: an answer that came before its rows, delivered now
        steps[5] = function()
            local parked = AL.mirror_parked
            AL.mirror_parked = nil
            if parked and tonumber(parked.id) == packet.id then
                AL._deliver(parked)
            elseif parked then
                -- (REVIEW3B m6) an answer parked for another decision: told back, never dropped silently
                AL._drop_parked(parked, "that decision is no longer open: read the current one")
            end
            return "stop"
        end
        nxt()
    end

    ---(round 5, REVIEW5A G-C) the bridge's snapshot refusal codes (http_adapter.py FALLBACK_CODES) -> the mod's words.
    AL.BOT_REASONS = {
        off = "the bridge's mirror is off",
        bad_snapshot = "the bridge could not read the snapshot",
        build_failed = "the bridge could not build this decision",
        stale_code = "the bridge runs other game code",
        load_failed = "the bridge could not load the snapshot",
        needs_engine = "this decision needs the live engine",
        other_decision = "the bridge built another decision",
        refused = "the bridge refused the decision",
    }
    AL.BOT_REASON_OTHER = "the bridge could not build it"

    ---(round 5, L5) the timers' names of the /snapshot reply's steps.
    AL.REPLY_STEP_NAMES = { "reply.decode", "reply.writeback", "reply.rows", "reply.shown", "reply.parked" }

    ---(round 4, F-A) The sentence an agent's answer to a decision the built-in bot took gets.
    function AL.bot_sentence(why)
        return "this decision was taken by the built-in bot: "
            .. tostring(why or "the bridge could not build it")
            .. "; read the next one"
    end

    ---(round 7, REVIEW7B K-D) The state the rows installed for item (id, gen) were built in: set when its first send is
    ---SHOWN (its rows installed). A re-send (a refusal, a stale answer, a hello) shows the SAME rows; its capture or
    ---reply failing need not hand a shown decision to the bot when nothing ran since.
    function AL._rows_stamp(id, gen)
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        return {
            id = id,
            gen = gen,
            answers = st.answers or 0,
            resolves = (State and State._decision_resolve_count) or 0,
        }
    end

    ---(round 7, K-D) is `packet` a re-send of the shown item whose game state is the one its installed rows were built
    ---in (no answer was carried out and no decision resolved since: the refusal changed nothing)?
    function AL._resend_unchanged(packet)
        if type(packet) ~= "table" or packet.rows_pending then
            return false
        end
        local rs = AL.rows_stamp
        if not (rs and rs.id == packet.id and rs.gen == packet.gen and current(packet.id, packet.gen)) then
            return false
        end
        local cur = Bot and Bot._remote and Bot._remote.cur
        if not (cur and cur.id == packet.id and cur.options ~= nil and not cur.rows_pending) then
            return false
        end
        local now = AL._rows_stamp(packet.id, packet.gen)
        return now.answers == rs.answers and now.resolves == rs.resolves
    end

    ---(round 7, K-D) KEPT: the re-send's capture or reply failed, nothing changed: the installed rows stay, the
    ---decision stays open (the agent was told the refusal by its ack), an answer parked behind the re-send is
    ---delivered now on those rows. Never the bot, never a /decided_by_bot.
    function AL._keep_shown(packet, serial)
        local w = AL.mirror_wait
        if w and (serial == nil or w.serial == serial) and w.id == packet.id then
            AL.mirror_wait = nil
        end
        local mc = AL.mirror_cur
        if mc and (serial == nil or mc.serial == serial) and mc.id == packet.id then
            AL.mirror_cur = nil
        end
        AL.stats.resend_kept = (AL.stats.resend_kept or 0) + 1
        local parked = AL.mirror_parked
        AL.mirror_parked = nil
        if parked and tonumber(parked.id) == packet.id then
            AL._deliver(parked)
        elseif parked then
            AL._drop_parked(parked, "that decision is no longer open: read the current one")
        end
    end

    ---(round 4, F-A) BOT: the mirror could not serve this ONE decision. The built-in bot takes it (Bot.remote_bot_once,
    ---the take-over's path for one decision); the bridge is told (/decided_by_bot: counted, logged, and the agent's
    ---answer to it gets AL.bot_sentence); one chat line per game. AL.MIRROR_FAIL_CAP in a row turn the mirror off.
    function AL._bot_decides(packet, serial, why, detail)
        why = tostring(why or "the bridge could not build it")
        -- (round 7, REVIEW7B K-D) a re-send of a decision the agent was SHOWN, nothing changed since: KEPT, never BOT
        if AL._resend_unchanged(packet) then
            AL._keep_shown(packet, serial)
            return false
        end
        local w = AL.mirror_wait
        if w and (serial == nil or w.serial == serial) and w.id == packet.id then
            AL.mirror_wait = nil
        end
        local mc = AL.mirror_cur
        if mc and (serial == nil or mc.serial == serial) and mc.id == packet.id then
            AL.mirror_cur = nil
        end
        if not current(packet.id, packet.gen) then
            return false -- MOVED ON
        end
        if not (Bot and Bot.remote_bot_once and Bot.remote_bot_once(packet.id, packet.gen)) then
            return false
        end
        AL.mirror_fails = AL.mirror_fails + 1
        AL.stats.bot_decided = (AL.stats.bot_decided or 0) + 1
        AL.bot_decided = { id = packet.id, gen = packet.gen, why = why }
        local off = AL.mirror_fails >= AL.MIRROR_FAIL_CAP
        if AL.bot_said ~= AL.game_id then
            AL.bot_said = AL.game_id
            AL._say(
                "[Agent] The built-in bot took one of the agent's decisions (the agent bridge could not build it: "
                    .. why
                    .. "); the agent keeps the next ones."
            )
        end
        -- (connector setup, owner ruling 2026-12-05) at the cap the seat PAUSES: the mod never builds the agent's
        -- decisions itself (that froze the game on every AI turn). Only a bridge started with AGENT_BRIDGE_ALLOW_SLOW
        -- (its hello said mirror.slow_ok) lets the game build them, as before.
        local pause = off and not AL.mirror_slow_ok
        if AL.mirror_fails == AL.MIRROR_FAIL_CAP and not pause then
            AL._say(
                "[Agent] The agent bridge could not build "
                    .. AL.MIRROR_FAIL_CAP
                    .. " decisions in a row; the game builds them itself from now on (it may pause briefly)."
            )
        end
        local tell = {
            game_id = AL.game_id,
            id = packet.id,
            gen = packet.gen,
            reason = why,
            -- (round 5, L1) what was refused, for the bridge's log and trail (a rule or a path name, never a value;
            -- the agent reads only `reason`)
            detail = type(detail) == "string" and detail:sub(1, 200) or nil,
            mirror_off = off or nil,
            paused = pause or nil,
        }
        local parked = AL.mirror_parked
        AL.mirror_parked = nil
        if parked and tonumber(parked.id) == packet.id then
            AL._drop_parked(parked, AL.bot_sentence(why))
        elseif parked then
            AL._drop_parked(parked, "that decision is no longer open: read the current one")
        end
        if pause then
            AL._mirror_pause(tell)
            return true
        end
        AL._post("/decided_by_bot", tell)
        return true
    end

    AL.MIRROR_PAUSE_LINE = "The AI connector cannot play: it could not build "
        .. AL.MIRROR_FAIL_CAP
        .. " of the AI's decisions in a row. Restart the Claude app (or run its installer with --check), pair again, "
        .. "and report the connector's log if it happens again."

    ---(connector setup) The mirror failed AL.MIRROR_FAIL_CAP times in a row and the bridge does not allow the slow
    ---path: the bridge is told (`tell`, sent at once: the queue goes with the token), the link is dropped and the
    ---seat waits on the pairing panel, which shows AL.MIRROR_PAUSE_LINE (also said in the chat). A new pairing's
    ---hello starts the count again.
    function AL._mirror_pause(tell)
        if tell then
            AL._request("/decided_by_bot", tell, function() end)
        end
        AL._token_refused(AL.MIRROR_PAUSE_LINE)
        AL._say("[Agent] " .. AL.MIRROR_PAUSE_LINE)
    end

    ---Apply one write-back (a decoded JSON object, AgentSnapshot.apply_writeback) to the decision whose snapshot
    ---the bridge holds: only for that decision's capture, and only while it is still unanswered (AL.mirror_cur is
    ---cleared at the answer). Returns false when it was refused (all or nothing: nothing was written).
    function AL._apply_writeback(id, serial, wb, keep_undo, from_reply)
        local cur = AL.mirror_cur
        if not (cur and cur.id == tonumber(id) and cur.serial == tonumber(serial)) then
            AL.stats.wb_dropped = AL.stats.wb_dropped + 1
            return true -- not this decision's: dropped (nothing reads it), not a fault
        end
        if not from_reply and cur.replied == false then
            -- (round 5, L1; live04's "a write-back was refused") a query's write-back of this capture, in a poll reply
            -- handled before the snapshot reply's own (seq 1, with the rows): the newer waits for the older (the
            -- reply applies it right after its own: AL._replied); applied first it made the reply's "older than one
            -- applied" and the decision went to the bot. Each is cumulative: the newest one is kept.
            local s = type(wb) == "table" and tonumber(wb.seq) or nil
            if cur.later == nil or (s and s > (cur.later_seq or 0)) then
                cur.later, cur.later_seq = wb, s
            end
            AL.stats.wb_waited = (AL.stats.wb_waited or 0) + 1
            return true
        end
        -- (round 3) the mirror is untrusted: data only, each path of its shape, numbered (one seq applies once, in
        -- order); the "item" anchor is the decision's own item
        local item = Bot and Bot._remote and Bot._remote.cur and Bot._remote.cur.item
        -- (round 8, VERIFY8 F1) the capture's ledger of the private lines its write-backs took (each is cumulative)
        cur.taken = cur.taken or {}
        local ok, why, rows, seq, commit = AgentSnapshot.apply_writeback(
            wb,
            AL.SEAT,
            { item = item, seq = cur.seq, prepare = true, taken = cur.taken }
        )
        AL.last_wb_refusal = (not ok) and why or nil
        AL.stats.writebacks = AL.stats.writebacks + 1
        if not ok then
            AL.stats.errors = AL.stats.errors + 1
            return false, rows
        end
        local undo = commit and commit() or nil
        local prev = cur.seq
        cur.seq = seq
        if not from_reply and cur.add_undo then
            -- (round 6, REVIEW6B J-D / m2) a poll's write-back while the reply is not yet SHOWN: taken back with it
            cur.add_undo(function()
                if undo then
                    undo()
                end
                cur.seq = prev
            end)
        end
        if keep_undo then
            -- (REVIEW3A D-D) the caller takes it back if the reply goes no further: the reply is all or nothing
            return true,
                rows,
                function()
                    if undo then
                        undo()
                    end
                    cur.seq = prev
                end
        end
        return true, rows
    end

    ---(round 5, L1) The snapshot reply of capture (id, serial) has applied its own write-back: from now on a poll's
    ---write-back of this capture applies at once. Returns the one that waited for it (or nil).
    function AL._replied(id, serial)
        local cur = AL.mirror_cur
        if not (cur and cur.id == tonumber(id) and cur.serial == tonumber(serial)) then
            return nil
        end
        cur.replied = true
        local later = cur.later
        cur.later, cur.later_seq = nil, nil
        return later
    end

    ---A poll reply's write-backs ({ id, serial, wb }), then `after()` (the reply's item waits for them: an answer or
    ---a query never runs before the memory it reads). (round 4, M-4) the bridge sends at most the latest one of a
    ---capture (each is cumulative); one a frame all the same.
    function AL._apply_writebacks(list, after)
        local i = 0
        -- one write-back; true when none is left
        local function one()
            i = i + 1
            local w = list[i]
            if w == nil then
                return true
            end
            if type(w) == "table" then
                local tq = AL.perf_t0()
                AL._apply_writeback(w.id, w.serial, w.wb)
                AL.perf_end("poll.writeback", tq, AL.perf_what())
            end
            return false
        end
        -- (round 6, REVIEW6B J-C / F2b) a lost frame: the rest applied at once, then the reply's item (which polls
        -- again: the poll lane restarts; it is never left with nothing in flight)
        local c = AL._chain("poll_writebacks", function()
            while not one() do
            end
            if after then
                after()
            end
        end)
        local function nxt()
            if one() then
                AL._chain_end(c)
                if after then
                    after()
                end
                return
            end
            AL._frame(c, nxt)
        end
        nxt()
    end

    ---The agent's answer from a poll reply: decoded, delivered through Bot.remote_answer, acknowledged.
    ---@param r table
    ---(round 7, REVIEW7B K-C / REVIEW7A L-B) the bridge's sequence number of an answer (a poll item's `seq`): a whole
    ---number in 1..2^31, else nil. Echoed in the answer's /delivered and in a re-send that refuses it; never text.
    function AL.answer_seq(v)
        local n = tonumber(v)
        if type(v) == "number" and n and n == math.floor(n) and n >= 1 and n < 2147483648 then
            return n
        end
        return nil
    end

    function AL._deliver(r)
        local id, gen = tonumber(r.id), tonumber(r.gen)
        local aseq = AL.answer_seq(r.seq)
        local ans = nil
        local why = nil
        -- (round 4, F-A) the built-in bot took this decision: the agent is told in one plain sentence
        local bd = AL.bot_decided
        if bd and id == bd.id and gen == bd.gen then
            AL._drop_parked(r, AL.bot_sentence(bd.why))
            return
        end
        if type(r.code) == "string" and r.code:match("^%d%d?%d?$") then
            ans = { code = r.code, seq = aseq }
        elseif r.value ~= nil and AgentView and AgentView.decode_value then
            local v = AgentView.decode_value(r.value)
            if v == nil then
                why = "the answer value has a shape no answer has; nothing was sent"
            else
                ans = { value = v, seq = aseq }
            end
        else
            why = "an answer needs an option code or a value"
        end
        local ok = false
        if ans and id and gen then
            -- fix round M1: the agent answered: its clock restarts here (an answer the engine refuses included:
            -- the agent is there; a decision-free item that is being carried out counts no wait)
            local st = Bot.remote_status and Bot.remote_status() or {}
            AL.popup.base = (Bot.remote_wait_s and Bot.remote_wait_s()) or 0
            AL.popup.base_id = st.id
            AL.popup.build_from = nil
            AL.popup.next_at = AL.STUCK_S
            -- S178 mirror (phase II): the rows of this item are still on their way from the bridge: the answer
            -- waits for them (delivered by AL._snapshot_posted), never refused for it. (round 3, M-1) parked only
            -- while the bridge still holds THIS item's rows (the same id and generation, its rows still awaited, the
            -- capture or its post under way); anything else is answered now
            local w = AL.mirror_wait
            local rc = Bot and Bot._remote and Bot._remote.cur
            if
                w
                and w.id == id
                and w.gen == gen
                and rc
                and rc.id == id
                and (rc.rows_pending or w.resend)
                and st.gen == gen
                and rows_in_flight(id)
            then
                AL.mirror_parked = r
                return
            end
            -- S178 (review A 4/5): the decision is answered: no write-back of its builds applies after this
            local mc = AL.mirror_cur
            if mc and mc.id == id then
                AL.mirror_cur = nil
            end
            local tq = AL.perf_t0()
            ok, why = Bot.remote_answer(id, gen, ans)
            AL.perf_end("answer", tq, st.type)
            AL._hide_popup()
        elseif ans then
            why = "an answer needs its decision id and generation"
        end
        AL.stats.answers = AL.stats.answers + 1
        -- (round 6 part three, P1) a refusal names the item's refusal count after it: the re-send the engine raised
        -- for it is posted frames later (a capture), and the bridge reads that re-send as this refusal, never as the
        -- outcome of an answer the agent sent meanwhile
        local refusals = nil
        if not ok then
            AL.stats.refused = AL.stats.refused + 1
            local rc = Bot and Bot._remote and Bot._remote.cur
            if rc and rc.id == id and type(rc.refusals) == "number" then
                refusals = rc.refusals
            end
        end
        AL._post("/delivered", {
            game_id = AL.game_id,
            id = id,
            gen = gen,
            seq = aseq,
            ok = ok == true,
            reason = why,
            refusals = refusals,
        })
    end

    ---The agent's query from a poll reply, answered by AgentView.query for the remote seat.
    ---@param r table
    function AL._query(r)
        local req = type(r.req) == "table" and r.req or {}
        local result
        if not AL.QUERY_OPS[req.op] then
            result = { error = "unknown query" }
        elseif not (AgentView and AgentView.query) then
            result = { error = "the view is not loaded" }
        else
            AgentView.C.me = AL.SEAT
            AgentView._ext_memo = {}
            AgentView._rc = {}
            local tq = AL.perf_t0()
            if Engagement and Engagement.quiet_heal then
                Engagement.quiet_heal() -- (S186 cover round: an outside entry)
            end
            local ok, res = pcall(AgentView.query, req)
            AL.perf_end("query.local", tq, tostring(req.op))
            AgentView._ext_memo = nil
            AgentView._rc = nil
            -- (S186 fix round, review M4c: no engagement recompute here -- the query's own entry puts the
            -- pairs back as they were, Engagement.quiet_begin / quiet_end; a recompute would change the game)
            -- a fault's text is the engine's, not the agent's to read (it could name anything): a fixed line
            result = (ok and type(res) == "table") and res or { error = "the query failed" }
        end
        AL.stats.queries = AL.stats.queries + 1
        AL._post("/query_result", { game_id = AL.game_id, qid = r.qid, result = result })
    end

    -- ---------------------------------------------------------------------
    -- Pairing and arming
    -- ---------------------------------------------------------------------

    ---A new game id: letters and digits only (the bridge refuses anything else).
    ---@return string
    function AL.new_game_id()
        local hex = "0123456789abcdef"
        local out = { "g" }
        for i = 2, 13 do
            local k = math.random(1, 16)
            out[i] = hex:sub(k, k)
        end
        return table.concat(out)
    end

    ---The digits of a typed code, at most six (anything else is ignored).
    ---@param s any
    ---@return string
    function AL.digits(s)
        local d = tostring(s or ""):gsub("%D", "")
        return d:sub(1, 6)
    end

    ---Is this link paired (a token held)?
    ---@return boolean
    function AL.paired()
        return token ~= nil and (AL.state == "paired" or AL.state == "lost")
    end

    -- Tabletop Simulator 2.0 (v20.0) holds a mod's first request to a service on
    -- this computer until the player allows it in the game's own Permissions
    -- panel; the request's callback does not run meanwhile. A pairing request
    -- with no reply after PERMISSION_HINT_S seconds puts this line in the panel
    -- (a missing bridge answers at once, with status 0, so it never shows it).
    AL.PERMISSION_HINT = "Open Permissions (bottom left) and click Allow for This Mod"
    -- S410 (owner, 2026-12-30): 1.5 s (was 3). The request the panel sends when it opens (/pair_request) is the
    -- probe: with no answer after this long the permission is taken as pending and the wait card says so. Any answer
    -- (status 0 from a missing connector included) proves the address is allowed, for the rest of this load
    -- (AL.host_ok): no card again, and the pairing's timeout then counts (it does not while the permission is pending).
    AL.PERMISSION_HINT_S = 1.5
    ---S410: has the connector's address (127.0.0.1) answered a request this load? Session memory, never saved;
    ---AL.reset (every load) forgets it.
    AL.host_ok = false
    ---S410: the watch (its id) whose timeout waits for the address to answer first, or nil.
    AL._timeout_owed = nil
    -- S383 (owner, 2026-12-28): the same request also puts up the deck import's style of wait card over the pairing
    -- panel (enginePairWait, AL._show_pair_wait); with still no answer after PAIR_TIMEOUT_S (the Decks screen's
    -- FETCH_TIMEOUT_S) the card goes and the panel's line says so. The request itself keeps waiting: a /pair's
    -- code may already be in use at the bridge, so its late answer still pairs.
    AL.PAIR_TIMEOUT_S = 20
    -- S410: the timeout counts only once the address has answered (the permission is given), so the line no longer
    -- sends the player to Permissions (was "No answer: check Permissions (bottom left) and the connector")
    AL.PAIR_TIMEOUT_LINE = "No answer from the connector: check it is running, then Pair again"
    ---The pairing request (its watch id) whose wait card is up, or nil.
    AL._pair_wait = nil

    ---S410: the open pairing timeouts by watch id (each ended by its own reply).
    AL._pair_tchains = {}

    ---S410: start watch `id`'s PAIR_TIMEOUT_S (the address has answered, so a missing reply is a real failure).
    function AL._arm_pair_timeout(id)
        AL._pair_tchains[id] = AL._later("pair_timeout", AL.PAIR_TIMEOUT_S, function()
            AL._pair_tchains[id] = nil
            AL._pair_timeout_check(id)
        end)
    end

    ---S410: a request to the connector's address has answered (any answer, any link generation: AL._request and the
    ---Workshop lane call this from the request's callback). The first answer of this load: the permission is given,
    ---so the wait card goes and the pairing panel is back (a held Pair goes on by itself: its own answer pairs), the
    ---Permissions hint leaves the panel's line, and a timeout owed to the open watch starts now.
    function AL._host_answered()
        if AL.host_ok then
            return
        end
        AL.host_ok = true
        if AL._pair_wait ~= nil then
            AL._end_pair_wait()
        end
        if AL.reason == AL.PERMISSION_HINT then
            AL.reason = (AL.state == "pairing") and "pairing..." or nil
            AL._paint_panel()
        end
        local owed = AL._timeout_owed
        AL._timeout_owed = nil
        if owed ~= nil and owed == AL._watch_id and AL._watch_open then
            AL._arm_pair_timeout(owed)
        end
    end

    ---Watch one pairing request for its reply. `kind` "pair" for a /pair (its timeout lets Pair be pressed again).
    ---@return fun() answered Call it when the reply (any reply) has come.
    function AL._watch_reply(kind)
        local id = (AL._watch_id or 0) + 1
        AL._watch_id = id
        AL._watch_open = true
        AL._watch_kind = kind
        AL._timeout_owed = nil
        -- (S410) the card only while the address has not answered: an allowed address that is slow is no permission
        -- matter; and the timeout counts only once it has answered (AL._host_answered arms an owed one)
        local chain = nil
        if not AL.host_ok then
            chain = AL._later("permission_hint", AL.PERMISSION_HINT_S, function()
                AL._permission_hint_check(id)
            end)
            AL._timeout_owed = id
        else
            AL._arm_pair_timeout(id)
        end
        return function()
            -- the reply came: the timers have nothing left to say
            if chain and chain.live then
                AL._chain_end(chain)
            end
            local tchain = AL._pair_tchains[id]
            AL._pair_tchains[id] = nil
            if tchain and tchain.live then
                AL._chain_end(tchain)
            end
            if AL._timeout_owed == id then
                AL._timeout_owed = nil
            end
            -- (S383) this request's card goes; a newer request's card stays
            if AL._pair_wait == id then
                AL._end_pair_wait()
            end
            if AL._pair_held == id then
                AL._pair_held = nil
            end
            if AL._watch_id ~= id then
                return
            end
            AL._watch_open = false
            if AL.reason == AL.PERMISSION_HINT or AL.reason == AL.PAIR_TIMEOUT_LINE then
                AL.reason = nil
                AL._paint_panel()
            end
        end
    end

    ---S383: the watch's second timer: request `id` still unanswered after PAIR_TIMEOUT_S takes its card down and
    ---the panel says it had no answer.
    ---@param id integer
    ---@return boolean said
    function AL._pair_timeout_check(id)
        if AL._watch_id ~= id or not AL._watch_open then
            return false
        end
        -- (S410) while the permission is pending the wait is no failure: the timeout counts from the first answer
        if not AL.host_ok then
            return false
        end
        if AL.state ~= "unpaired" and AL.state ~= "pairing" then
            return false
        end
        if AL._pair_wait == id then
            AL._end_pair_wait()
        end
        -- (second review, C) the code the player typed stays in its field
        AL._restore_code()
        -- (second review, C) a /pair held past its timeout: Pair may be pressed again (which supersedes it: a new
        -- link generation drops its answer, as Cancel does); until then its answer, if it comes, still pairs
        if AL._watch_kind == "pair" and AL.state == "pairing" then
            AL.state = "unpaired"
            AL._pair_held = id
        end
        -- never over a line that says something else (why the panel opened, a wrong code), as the hint
        if AL.reason ~= nil and AL.reason ~= "pairing..." and AL.reason ~= AL.PERMISSION_HINT then
            return false
        end
        AL.reason = AL.PAIR_TIMEOUT_LINE
        AL._paint_panel()
        return true
    end

    ---The watch's timer: show the hint when request `id` is still unanswered.
    ---@param id integer
    ---@return boolean shown
    function AL._permission_hint_check(id)
        if AL._watch_id ~= id or not AL._watch_open then
            return false
        end
        -- (S410) an address that has answered is allowed: no permission to wait for
        if AL.host_ok then
            return false
        end
        if AL.state ~= "unpaired" and AL.state ~= "pairing" then
            return false
        end
        -- (S383) the wait card, whatever the line says: the panel steps aside for it
        AL._show_pair_wait(id)
        -- never over a line that says something else (why the panel opened, a wrong code)
        if AL.reason ~= nil and AL.reason ~= "pairing..." then
            return false
        end
        AL.reason = AL.PERMISSION_HINT
        AL._paint_panel()
        return true
    end

    ---Send the typed code. Only six digits are sent; a request is made only here.
    ---@param code any
    ---@return boolean sent
    function AL.pair(code)
        local c = AL.digits(code)
        if #c ~= 6 then
            AL.reason = "type the 6-digit code the agent bridge shows"
            AL._paint_panel()
            return false
        end
        -- only an open pairing (the menu's start, a reloaded or a dropped link): never a second /pair in flight,
        -- never one after Cancel or a disarm (fix round M2)
        if AL.state ~= "unpaired" then
            return false
        end
        AL._new_gen()() -- (round 7, K-A) the old generation's chains end (their outcomes run)
        token = nil
        AL.state = "pairing"
        AL.reason = "pairing..."
        AL._pair_held = nil
        AL._paint_panel()
        local answered = AL._watch_reply("pair")
        AL._request("/pair", { code = c, protocol = AL.PROTOCOL }, function(status, r)
            answered()
            if status == 200 and type(r) == "table" and type(r.token) == "string" and #r.token >= 16 then
                token = r.token
                AL.state = "paired"
                AL.fails = 0
                AL.reason = nil
                AL._on_paired()
                return
            end
            AL.state = "unpaired"
            if status == 403 then
                local left = type(r) == "table" and tonumber(r.tries_left) or nil
                AL.tries_left = left
                AL.reason = "wrong code"
                    .. (left and (", " .. left .. " " .. (left == 1 and "try" or "tries") .. " left") or "")
            elseif status == 423 then
                AL.reason = "pairing is locked after too many wrong codes: restart the agent bridge"
            elseif status == 410 then
                AL.reason = "that code has expired or was used: ask the agent for a new one"
            elseif status == 0 then
                AL.reason = "no agent bridge answers on this computer: start it in your chat app"
            else
                AL.reason = "the bridge refused the pairing (" .. tostring(status) .. ")"
            end
            AL._paint_panel()
        end)
        return true
    end

    ---Ask the bridge for a fresh code in the agent's chat (no token needed; the code is never returned here).
    function AL._pair_request()
        local answered = AL._watch_reply()
        AL._request("/pair_request", { protocol = AL.PROTOCOL }, function()
            answered()
        end)
    end

    ---Re-fetch the clicking Player by colour (TTS userdata is never kept).
    local function player_of(color)
        if type(color) ~= "string" then
            return nil
        end
        local p = nil
        pcall(function()
            p = Player[color]
        end)
        return p
    end

    ---Fix round M3: why the menu's agent start may not run now (nil: it may). The panel is not modal, so the
    ---menu may have started another game meanwhile (State.init bumps the game epoch).
    ---@return string|nil
    function AL._start_refusal()
        if State and AL.menu_epoch ~= nil and State._game_epoch ~= AL.menu_epoch then
            return "another game was started from the menu meanwhile: the agent game was not started"
        end
        return nil
    end

    ---S353, the menu's Deck Analyser: paired, the analyser opens. No game is started, no seat is armed, no hello is
    ---sent and the pump does not run (the analyser has no connector route yet); the token is kept, so the card
    ---opens the analyser without the panel for the rest of the session (AnalyserUI.start reads AL.paired()).
    function AL._on_paired_analysis()
        AL.close_panel()
        -- the analyser takes the landing menu's place; its Back brings the menu back
        AL._landing_hidden = false
        local refusal = AL._start_refusal()
        if refusal then
            AL._say("[Agent] another game was started from the menu meanwhile: the Deck Workshop was not opened.")
            return
        end
        AL._say("[Agent] paired: the Deck Workshop opens.")
        local A = rawget(_G, "AnalyserUI")
        if A and A.open then
            pcall(A.open, AL.player_color)
        end
    end

    ---Paired: arm the seat (the menu's start) or re-attach to it (a reload), then say hello. The menu's Deck
    ---Analyser (S353) only opens the analyser.
    function AL._on_paired()
        if AL.purpose == "analysis" then
            AL._on_paired_analysis()
            return
        end
        if AL.purpose == "start" then
            local refusal = AL._start_refusal()
            if refusal then
                AL.close_panel()
                AL._say("[Agent] " .. refusal .. ".")
                AL.disarm()
                return
            end
            AL.game_id = AL.game_id or AL.new_game_id()
            -- fix round M3: the agent game is an engine game, whatever the switch read when Hard was pressed
            if EngineMode and EngineMode.set_enabled and EngineMode.enabled ~= true then
                pcall(EngineMode.set_enabled, true)
            end
            -- the Normal start (level `hard`, decision 7: the take-over level), then the agent's flag on Blue;
            -- quiet: the bot's own start line would say the bot plays Blue (fix round)
            local ok, why = true, nil
            if Bot and Bot.setup_vs_bot then
                AL._starting = true
                local oks, err = pcall(Bot.setup_vs_bot, player_of(AL.player_color), "hard", true)
                AL._starting = false
                if not oks then
                    ok, why = false, "the game could not start: " .. tostring(err)
                end
            end
            if ok and Bot and Bot.set_remote then
                ok, why = Bot.set_remote(AL.SEAT, true)
            end
            if not ok then
                AL.reason = tostring(why)
                AL.close_panel()
                AL._say("[Agent] " .. tostring(why))
                AL.disarm()
                return
            end
            local press = (Setup and Setup.seeker_confirm_label) and Setup.seeker_confirm_label() or "START GAME"
            AL._say(
                "[Agent] paired: the agent plays Blue, you play Red. Pick Red's seeker and press "
                    .. press
                    .. " (Blue's seeker is picked for the agent unless you choose one)."
            )
        else
            AL.game_id = AL.game_id or AL.new_game_id()
            AL._say("[Agent] paired again: the agent plays Blue.")
        end
        AL.purpose = "reload" -- any later re-pairing re-attaches to this game
        AL.close_panel()
        AL._hello()
        AL._schedule()
        AL._paint_toggle()
    end

    function AL._hello()
        AL.hello_done = false
        AL.hello_busy = true
        AL.ages.hello = 0
        local stamp = AgentSnapshot and AgentSnapshot.CODE or nil
        -- (round 4, F-B) every hello, /snapshot and /decision names the mod's rising serial: the bridge never takes
        -- a build of an older one after it
        AL.mirror_serial = AL.mirror_serial + 1
        AL._request("/hello", {
            game_id = AL.game_id,
            seat = AL.SEAT,
            protocol = AL.PROTOCOL,
            stamp = stamp,
            serial = AL.mirror_serial,
            -- (round 5, REVIEW5B H-F) this Lua VM's token: the bridge takes posts of this VM only
            vm = AL.VM,
        }, function(status, r)
            AL.hello_busy = false
            if status == 401 then
                if AL.switch_waited ~= nil then
                    AL.disarm()
                    return
                end
                -- (connector setup, 2026-12-05) the bridge cannot play this game (no lupa, or other game code than
                -- its own): its words go on the panel and into the chat; the seat waits for a pairing that works
                local why = type(r) == "table" and type(r.refused) == "string" and r.refused:sub(1, 600) or nil
                AL._token_refused(why)
                if why then
                    AL._say("[Agent] " .. why)
                end
                return
            end
            if status == 409 then
                -- fix round: told to the player, retried a few times (the other game may end), then dropped
                if AL.switch_waited ~= nil then
                    AL.disarm()
                    return
                end
                AL.conflicts = AL.conflicts + 1
                local why = "the agent bridge is connected to another game: ask the agent to stop it (or restart "
                    .. "the bridge), then pair again"
                if AL.conflicts == 1 then
                    AL._say("[Agent] " .. why .. ".")
                end
                if AL.conflicts >= AL.HELLO_CONFLICTS then
                    AL._token_refused(why)
                    return
                end
                AL.reason = why
                AL.state = "lost"
                AL._later("hello_conflict", 15, AL._hello)
                return
            end
            if status ~= 200 or type(r) ~= "table" or r.ok ~= true then
                if AL.switch_waited ~= nil then
                    -- the bridge cannot be told: the switch stands, the link goes
                    AL.disarm()
                    return
                end
                if AL._reused and status == 0 then
                    -- (owner, 2026-12-28) the link kept from the analyser or an earlier game finds no connector: the
                    -- pairing panel, as a fresh pairing would have said
                    AL._reused = false
                    AL._token_refused(
                        "no agent bridge answers on this computer: start it in your chat app, then type the code it "
                            .. "shows"
                    )
                    return
                end
                AL._fail()
                AL._later("hello_backoff", backoff(), AL._hello)
                return
            end
            AL._ok()
            AL.conflicts = 0
            AL.hello_done = true
            AL._reused = false
            -- (live_setup_g1) a new link: the bridge's answers on it are numbered past anything received before
            AL.got_seq = 0
            -- (round 6, REVIEW6A I-E) a hello that does not resume the bridge's game starts a new game's timers: a
            -- report belongs to one game
            if r.resumed ~= true and AL.perf_reset then
                AL.perf_reset()
            end
            -- S178 mirror: on only when the bridge's code is this mod's code
            AL.mirror = type(r.mirror) == "table"
                and type(stamp) == "string"
                and stamp ~= ""
                and r.mirror.stamp == stamp
            AL.mirror_slow_ok = type(r.mirror) == "table" and r.mirror.slow_ok == true
            -- (2026-12-23) the connector's game plan switch: the planning step opens the game only when it is on
            AL.plan_on = r.game_plan == true
            if not AL.plan_on and AL.planning_open() then
                -- (fix round) re-paired with a connector whose game plan is off, the step up: nobody would end it, so
                -- it ends here and the game starts (the agent plays from its first real decision)
                AL._end_planning()
            end
            -- (the decision the bridge holds stays: write-backs a resumed link still owes for it apply; the item is
            -- sent again anyway, under a new capture serial)
            AL.mirror_terrain, AL.mirror_fails = nil, 0
            AL._mirror_cancel()
            -- (round 3, M-1) the item is sent again (a new capture): an answer parked for the old one is answered
            -- now (refused when its rows are not there yet: the agent answers the decision it is shown again)
            AL.mirror_wait = nil
            -- (round 7, K-D) the bridge closed every decision at this hello: nothing is SHOWN on the new link, so a
            -- re-send's failure is no longer kept (AL._resend_unchanged)
            AL.rows_stamp = nil
            local parked = AL.mirror_parked
            AL.mirror_parked = nil
            -- (round 3, minor) the bridge runs other code: told once, in the chat (the game builds every decision)
            if
                type(r.mirror) == "table"
                and not AL.mirror
                and type(stamp) == "string"
                and AL.stamp_said ~= AL.game_id
            then
                AL.stamp_said = AL.game_id
                AL._say(
                    "[Agent] The agent bridge runs another version of the game code than this mod: the game builds "
                        .. "the agent's decisions itself (it may pause briefly). Update the mod or the bridge."
                )
            end
            if AL.switch_waited ~= nil then
                -- fix round: Blue was switched to the bot before the hello came back: the bridge is told now
                AL._queue_bye({ game_id = AL.game_id, reason = "switched", waited_s = AL.switch_waited })
                return
            end
            -- the provider and the journal (a fresh module after a reload), then the sink: a decision already
            -- waiting is sent at the next tick (Bot.set_remote_sink marks it unsent)
            if AgentView and AgentView.install then
                pcall(AgentView.install, AL.SEAT)
            end
            -- S178 mirror: the snapshot's function-name index, once per pairing, over frames (round 4, F-C: a slice a
            -- frame; a capture that starts first finishes it in its own first steps)
            if AL.mirror and AgentSnapshot and AgentSnapshot.prepare_step then
                local gen0 = AL.gen
                -- (round 6, J-C) a lost index frame: dropped (the next capture finishes the index in its own steps)
                local ic = AL._chain("index", function() end, nil, { gen = gen0 })
                local function index_step()
                    if gen0 ~= AL.gen then
                        AL._chain_end(ic)
                        return
                    end
                    local tq = AL.perf_t0()
                    local okp, ready = pcall(AgentSnapshot.prepare_step)
                    AL.perf_end("index", tq, "-")
                    if okp and not ready then
                        AL._frame(ic, index_step)
                    else
                        AL._chain_end(ic)
                    end
                end
                AgentSnapshot.reset_fn_index()
                index_step()
            end
            -- S178 mirror (phase II): the rows of a mirrored item wait for the bridge; the busy hook says while
            if AgentView then
                AgentView.rows_defer = AL._rows_defer
            end
            if Bot and Bot.set_remote_rows_busy then
                Bot.set_remote_rows_busy(AL._rows_busy)
            end
            if Bot and Bot.set_remote_sink then
                Bot.set_remote_sink(AL.sink)
                AL._sink_installed = true
            end
            AL.polling = true
            AL._poll()
            AL._pump_posts()
            AL._schedule()
            -- U7 / U22: the opponent style of this game, posted again on every hello of it
            AL._setup_after_hello()
            if parked then
                -- (REVIEW3B m1) the item is sent again after the hello (its rows are not there yet): the parked
                -- answer is told back unanswered, never delivered into a refusal counted against the agent
                AL._drop_parked(parked, "the game reconnected before your answer was used: read the decision again")
            end
        end)
    end

    ---S3 (the Decks screen; docs/dev/agent_bridge.md "The opponent style"): the style the player picked for the
    ---Hard opponent ("official" | "strategist" | "mstats"), its Seeker key and the deck its half built
    ---({ kind, name }), posted to the connector's /setup for THIS game (AL.game_id). U7 (2026-12-28): it is kept as
    ---the style wanted for the game and posted until the connector answers: now when the link's hello is done, else
    ---after the next hello; a failed post (no answer within AL.SETUP_TIMEOUT_S, status 0, 409, 5xx) is tried again
    ---AL.SETUP_TRIES times AL.SETUP_RETRY_S apart, then reported failed (AL.setup_settled; one chat line) and tried
    ---every AL.SETUP_SLOW_S; every later hello of the game sends it again (a re-pairing, a reload, a restarted
    ---connector). A later call for the same game replaces the style wanted. Returns false only when there is no
    ---agent game to send it for (nothing kept).
    ---The reply's `game_plan` sets AL.plan_on as the hello's does (the planning step opens the game when it is on); a
    ---refused style (400) plays the style the reply names. An older connector (404): the defaults stay, with at most
    ---one chat line for the game (a style other than official only). Never throws.
    ---@param style string
    ---@param seeker_key string|nil
    ---@param deck table|nil
    ---@return boolean kept
    ---S384: a style key as players read it (the Decks screen's labels; "official" is the agent's Base style, not the
    ---game authors' deck). S407: the style's `label` ("Strategist (Male Lab)": two styles share the first label
    ---line). An unknown key is shown as it is, cut short.
    ---@param key any
    ---@return string
    function AL.style_label(key)
        local D = rawget(_G, "DecksUI")
        local icon = type(D) == "table" and D.ICONS and D.ICONS["style_" .. tostring(key)] or nil
        if icon and (icon.label or icon.line1) then
            return icon.label or icon.line1
        end
        return tostring(key or ""):sub(1, 20)
    end

    ---S409 (owner, 2026-12-29: "Hard on a built counter"): a Deck Workshop built counter's fields copied into `out`
    ---(the deck wanted): built, cards {card = n}, base { kind, name }, uses {card = line}, why {line}, each bounded
    ---(the connector checks them again). Anything that is not a built counter with cards adds nothing.
    function AL._counter_into(out, deck)
        if type(deck) ~= "table" or deck.built ~= true or type(deck.cards) ~= "table" then
            return
        end
        local cards = {}
        for card, n in pairs(deck.cards) do
            if type(card) == "string" and type(n) == "number" then
                cards[card:sub(1, 80)] = n
            end
        end
        local uses = {}
        for card, line in pairs(type(deck.uses) == "table" and deck.uses or {}) do
            if type(card) == "string" and type(line) == "string" then
                uses[card:sub(1, 80)] = line:sub(1, 200)
            end
        end
        local why = {}
        for i, line in ipairs(type(deck.why) == "table" and deck.why or {}) do
            if i <= 3 and type(line) == "string" then
                why[#why + 1] = line:sub(1, 200)
            end
        end
        out.built = true
        out.cards = cards
        out.uses = uses
        out.why = why
        if type(deck.base) == "table" then
            out.base = {
                kind = tostring(deck.base.kind or ""):sub(1, 40),
                name = tostring(deck.base.name or ""):sub(1, 120),
            }
        end
    end

    function AL.send_setup(style, seeker_key, deck)
        if AL.state == "off" or type(AL.game_id) ~= "string" then
            return false
        end
        local want = { game_id = AL.game_id, style = tostring(style or ""):sub(1, 40) }
        if type(seeker_key) == "string" then
            want.seeker = seeker_key:sub(1, 60)
        end
        if type(deck) == "table" then
            want.deck = { kind = tostring(deck.kind or ""):sub(1, 40), name = tostring(deck.name or ""):sub(1, 120) }
            AL._counter_into(want.deck, deck)
        end
        AL.setup_want = want
        AL.setup_state, AL.setup_why = "pending", nil
        AL.setup_tries = 0
        AL._post_setup()
        return true
    end

    ---U7: where the opponent style of THIS game stands (the Decks screen holds Start while "pending";
    ---lua/decks_ui.lua D.style_state): "none" (no style wanted for this game), "pending" (wanted, no final answer
    ---yet: waiting for the hello, in flight, or between quick retries), "ok" (the connector took it: 200, or 400 with
    ---the style it plays instead; an older connector given "official"), "failed" (the quick retries spent, the
    ---connector does not know styles (404), or it no longer knows this table (401)); and for "failed" a short line
    ---why. Never throws.
    ---@return string state
    ---@return string|nil why
    function AL.setup_settled()
        local w = AL.setup_want
        if type(w) ~= "table" or w.game_id ~= AL.game_id or AL.game_id == nil then
            return "none", nil
        end
        return AL.setup_state or "pending", AL.setup_why
    end

    ---U7: the final answer (or the give-up) of the style's post: kept, and the Decks screen repainted at its Start
    ---(it polls too; this is only quicker).
    ---@param st string
    ---@param why string|nil
    function AL._setup_settle(st, why)
        local was = AL.setup_state
        AL.setup_state, AL.setup_why = st, why
        if was == "pending" and st ~= "pending" then
            local D = rawget(_G, "DecksUI")
            if type(D) == "table" and D.stage == "start" and D.show_start then
                pcall(D.show_start)
            end
        end
    end

    ---U7: post the style wanted for this game once (nothing while no hello is done: the hello sends it). A reply
    ---of an older post (AL.setup_serial) is not this one's.
    ---@return boolean posted
    function AL._post_setup()
        local w = AL.setup_want
        if type(w) ~= "table" or w.game_id ~= AL.game_id or AL.game_id == nil then
            return false
        end
        if not (AL.paired() and AL.hello_done) then
            return false
        end
        AL.setup_serial = AL.setup_serial + 1
        local ser = AL.setup_serial
        AL.setup_inflight = ser
        AL.setup_tries = AL.setup_tries + 1
        local body = { game_id = w.game_id, style = w.style }
        if w.seeker then
            body.seeker = w.seeker
        end
        if w.deck then
            body.deck = { kind = w.deck.kind, name = w.deck.name }
            -- (S409) a built counter's list, base list, use lines and why-lines (an older connector ignores them)
            AL._counter_into(body.deck, w.deck)
        end
        local gid = w.game_id
        -- a post the request never answers (TTS can hold a callback) counts as failed after AL.SETUP_TIMEOUT_S
        AL._later("setup_timeout", AL.SETUP_TIMEOUT_S, function()
            if AL.setup_inflight == ser then
                AL.setup_inflight = nil
                AL._setup_retry("no answer")
            end
        end)
        -- (a reply of a link dropped or paired again meanwhile never comes: AL._request's generation)
        AL._request("/setup", body, function(status, r)
            if ser ~= AL.setup_serial or AL.setup_inflight ~= ser then
                return
            end
            AL.setup_inflight = nil
            if (status == 200 or status == 400) and type(r) == "table" and type(r.style) == "string" then
                if status == 200 and w.deck and w.deck.built == true and r.counter ~= true then
                    -- S409: the connector took the style but not the counter: the game is told what it was told
                    -- before S409, the Base style and the deck's kind and name (one chat line). No `counter` field: a
                    -- connector older than the built counter; `counter = false`: it read the counter and refused it
                    w.style = "official"
                    w.deck = { kind = w.deck.kind, name = w.deck.name }
                    if r.counter == false then
                        AL._say(
                            "[Agent] The connector did not take the Deck Workshop's built counter: the agent plays it "
                                .. "with the Base style, without its counter brief."
                        )
                    else
                        AL._say(
                            "[Agent] This connector does not know the Deck Workshop's built counter: the agent plays "
                                .. "it with the Base style. Update the connector for the Strategist and the counter "
                                .. "brief."
                        )
                    end
                    AL.setup_tries = 0
                    AL._post_setup()
                    return
                end
                AL.plan_on = r.game_plan == true
                if status == 400 then
                    AL._say(
                        "[Agent] The connector does not know the opponent style "
                            .. AL.style_label(body.style)
                            .. ": the agent plays the "
                            .. AL.style_label(r.style)
                            .. " style."
                    )
                elseif AL.setup_state == "failed" then
                    AL._say("[Agent] The connector took the opponent style now.")
                end
                AL._setup_settle("ok", nil)
                return
            end
            if status == 404 then
                -- an older connector: it never will; the defaults stay
                if body.style ~= "official" and AL.setup_said ~= gid then
                    AL.setup_said = gid
                    AL._say(
                        "[Agent] This connector does not know the opponent styles: the agent plays as the connector "
                            .. "was started. Update the connector to choose its style."
                    )
                end
                if body.style == "official" then
                    AL._setup_settle("ok", nil)
                else
                    AL._setup_settle("failed", "this connector does not know the opponent styles")
                end
                return
            end
            if status == 401 then
                -- the connector no longer knows this table: the pairing panel; the next hello sends the style again
                AL._setup_settle("failed", "the connector no longer knows this table: pair again")
                AL._token_refused()
                return
            end
            AL._setup_retry(tostring(status))
        end)
        return true
    end

    ---U7: a failed post of the style: tried again AL.SETUP_RETRY_S later while the quick tries last; then "failed"
    ---(one chat line) and one try every AL.SETUP_SLOW_S.
    ---@param why string
    function AL._setup_retry(why)
        local w = AL.setup_want
        if type(w) ~= "table" or w.game_id ~= AL.game_id then
            return
        end
        if AL.setup_tries < AL.SETUP_TRIES then
            AL._later("setup_retry", AL.SETUP_RETRY_S, AL._post_setup)
            return
        end
        if AL.setup_state ~= "failed" then
            AL._setup_settle("failed", "the connector did not answer (" .. tostring(why):sub(1, 20) .. ")")
            AL._say(
                "[Agent] The opponent style did not reach the connector yet: the agent plays as the connector was "
                    .. "started until it does (the game keeps trying)."
            )
        end
        AL._later("setup_slow", AL.SETUP_SLOW_S, AL._post_setup)
    end

    ---U7: a hello of this game is done: the style wanted for it is posted again (the connector forgets a style a
    ---new game id did not send it; a restarted one never had it).
    function AL._setup_after_hello()
        local w = AL.setup_want
        if type(w) ~= "table" or w.game_id ~= AL.game_id then
            return
        end
        AL.setup_tries = 0
        if AL.setup_state ~= "ok" then
            AL.setup_state = "pending"
        end
        AL._post_setup()
    end

    ---U22: what the save keeps of the style (scalars; lua/bot.lua's bot_remote record carries them, beside the game
    ---id): {} when no style is wanted for this game.
    ---@return table
    function AL.save_fields()
        local w = AL.setup_want
        if type(w) ~= "table" or w.game_id ~= AL.game_id or AL.game_id == nil then
            return {}
        end
        local out = { setup_style = w.style, setup_seeker = w.seeker }
        if w.deck then
            out.setup_deck_kind = w.deck.kind
            out.setup_deck_name = w.deck.name
            if w.deck.built == true then
                -- (S409) a built counter's list and brief, as one JSON text (the save takes scalars)
                local ok, text = pcall(AL.encode, {
                    cards = w.deck.cards,
                    base = w.deck.base,
                    uses = w.deck.uses,
                    why = w.deck.why,
                })
                if ok and type(text) == "string" then
                    out.setup_counter = text
                end
            end
        end
        return out
    end

    ---U22: the style of a reloaded game (its bot_remote record, AL.save_fields' keys), wanted again: sent after the
    ---pairing's hello. A value that is not a plain word is ignored.
    ---@param rr table|nil
    function AL._restore_setup(rr)
        if type(rr) ~= "table" or type(AL.game_id) ~= "string" then
            return
        end
        local function word(v, n)
            if type(v) == "string" and #v <= n and v:match("^[%w_%-]+$") then
                return v
            end
            return nil
        end
        local style = word(rr.setup_style, 40)
        if not style then
            return
        end
        local w = { game_id = AL.game_id, style = style, seeker = word(rr.setup_seeker, 60) }
        local kind, name = word(rr.setup_deck_kind, 40), word(rr.setup_deck_name, 120)
        if kind then
            w.deck = { kind = kind, name = name or "" }
        end
        -- (S409) a built counter's list and brief (AL.save_fields' JSON text): wanted again with the style
        if w.deck and type(rr.setup_counter) == "string" and #rr.setup_counter <= 20000 then
            local ok, t = pcall(AL.decode, rr.setup_counter)
            if ok and type(t) == "table" and type(t.cards) == "table" then
                w.deck.name = (w.deck.name ~= "") and w.deck.name or "Built counter"
                AL._counter_into(w.deck, { built = true, cards = t.cards, base = t.base, uses = t.uses, why = t.why })
            end
        end
        AL.setup_want = w
        AL.setup_state, AL.setup_why, AL.setup_tries = "pending", nil, 0
    end

    ---S3: THE HOOK the Decks screen calls when the Hard opponent's half is Ready (lua/decks_ui.lua, stage S2): the
    ---style (S407: "official" | "malelab" | "mstats"; S409: "strategist" for a built counter on a top-ranked list that
    ---is not the pick), the opponent's Seeker key and its deck ({ kind = "official" | "community" | "malelab" |
    ---"ranked" | "custom", name }; S409, a Deck Workshop built counter: also built = true, cards, base = { kind, name
    ---}, uses, why, see AL._counter_into). Setup's
    ---box-deck fallback calls it again for the same game (U21): the later call replaces the style wanted.
    AL.on_hard_style_ready = function(style, seeker_key, deck)
        return AL.send_setup(style, seeker_key, deck)
    end

    ---(REVIEW3B m1 / m6) an answer the mod parked and does not deliver: told back to the bridge as not used (the
    ---agent reads the decision again), never counted as the engine's refusal of it.
    function AL._drop_parked(parked, reason)
        AL.stats.answers = AL.stats.answers + 1
        AL.stats.refused = AL.stats.refused + 1
        AL._post("/delivered", {
            game_id = AL.game_id,
            id = tonumber(parked.id),
            gen = tonumber(parked.gen),
            seq = AL.answer_seq(parked.seq),
            ok = false,
            reason = reason,
        })
    end

    ---Drop the link: no token, nothing in flight, no sink; the seat itself is left as it is.
    function AL.disarm()
        -- S399: a Deck Workshop request still waited for has failed (its token goes)
        if AL._workshop_dropped then
            AL._workshop_dropped()
        end
        AL._mirror_cancel()
        if AgentView and AgentView.rows_defer == AL._rows_defer then
            AgentView.rows_defer = nil
        end
        if Bot and Bot.set_remote_rows_busy then
            Bot.set_remote_rows_busy(nil)
        end
        token = nil
        -- (round 7, K-A) the link is dropped: every chain ends with it, no outcome runs (AL._reset_fields below empties
        -- the registry and the marks; the seat itself is left as it is)
        AL._new_gen()
        AL.pgen = AL.pgen + 1
        AL._pump_running = nil
        if Bot and Bot.set_remote_sink and AL._sink_installed then
            Bot.set_remote_sink(nil)
        end
        AL._sink_installed = false
        local reason = AL.reason
        local had = AL.painted
        -- (S383) a pairing wait card goes with the link
        if AL._clear_pair_wait then
            AL._clear_pair_wait()
        end
        AL._pair_held = nil
        AL._reset_fields()
        AL.reason = reason
        AL._hide_popup()
        AL._hide_plan_wait()
        -- S163 (live drive 1, L1): the pump stops here; a line it painted is brought up to date once more (an agent
        -- seat still waiting reads "waiting for pairing"; any other seat's prompt is put back)
        if had ~= nil then
            AL.painted = had
            AL._paint_thinking()
        end
    end

    ---(owner, 2026-12-28: one pairing per session) the end of an agent game the connector answered: everything of
    ---the game goes (AL.disarm: no game, no hello, no sink, no pump, no queue), the token stays, so the next agent game
    ---(AL.reuse_start) and the Deck Analyser (AnalyserUI.start reads AL.paired()) need no new code.
    function AL._park()
        local kept = token
        AL.disarm()
        if kept then
            token = kept
            AL.state = "paired"
        end
    end

    ---(owner, 2026-12-28) the menu's Hard start on a link already paired this session (the analyser's pairing, or an
    ---agent game that ended): no panel, no code; the game starts at once (AL._on_paired, purpose "start") and says
    ---hello on the kept token. A connector that no longer knows the token (401) or does not answer (status 0) opens
    ---the pairing panel then (AL._hello). Not for a link still in a game (its game id is set).
    ---@param color string|nil the clicking colour
    ---@return boolean started
    function AL.reuse_start(color)
        if not (AL.paired() and AL.game_id == nil and not AL.hello_done and not AL.hello_busy) then
            return false
        end
        AL.purpose = "start"
        AL.player_color = type(color) == "string" and color or nil
        AL.reason = nil
        AL.menu_epoch = State and State._game_epoch or nil
        AL._reused = true
        AL._on_paired()
        return true
    end

    ---Bot.after_load, on every load (a fresh VM has nothing; an in-VM reload must not keep the old token).
    function AL.reset()
        AL.disarm()
        AL.reason = nil
        AL.close_panel()
        -- (S410) a new load: the connector's address has not answered yet
        AL.host_ok = false
        AL._timeout_owed = nil
        AL._pair_tchains = {}
    end

    ---Bot.after_load, for a reloaded agent game (`rr`: the save's bot_remote record): unpaired, waiting for the
    ---code again; the pairing panel opens and the bridge is asked for a fresh code. Nothing is sent before pairing.
    ---@param rr table|nil
    function AL.after_load(rr)
        AL.disarm()
        AL.state = "unpaired"
        AL.purpose = "reload"
        local gid = type(rr) == "table" and rr.game_id or nil
        AL.game_id = (type(gid) == "string" and gid:match("^[%w]+$") and #gid <= 40) and gid or nil
        -- U22: the opponent style the save kept (AL.save_fields), sent after the pairing's hello
        AL._restore_setup(rr)
        AL._schedule()
        -- the engine XML is installed later in onLoad (UI.setXml is asynchronous): open the panel a little later
        -- (round 6, J-C) a chain too: a lost frame opens the panel from the pump
        local function panel()
            if AL.state == "unpaired" then
                AL.open_panel("reload")
            end
        end
        local pc = AL._chain("reload_panel", panel)
        pcall(AL._frame, pc, function()
            AL._chain_end(pc)
            panel()
        end, 60)
    end

    -- ---------------------------------------------------------------------
    -- The take-over and the end of the game
    -- ---------------------------------------------------------------------

    ---The popup's "Switch to Normal" (and the toggle's confirm): the built-in bot plays Blue for the rest of the
    ---game. One /bye to the bridge, the poll stops, one chat line.
    ---@return boolean
    function AL.switch_to_normal()
        local waited = (Bot and Bot.remote_wait_s and Bot.remote_wait_s()) or 0
        local ok = Bot and Bot.remote_take_over and Bot.remote_take_over(AL.SEAT)
        AL._hide_popup()
        -- S413: the planning step's grey "Switch to Normal" comes here too; its panel goes with the switch
        if ok then
            AL._hide_plan_wait()
        end
        if not ok then
            return false
        end
        if printToAll then
            pcall(
                printToAll,
                "[Agent] Blue is now played by the bot (Normal) for the rest of the game.",
                { r = 0.6, g = 0.85, b = 1 }
            )
        end
        AL.polling = false
        -- fix round: the agent's provider goes with the seat (AgentView has no uninstall of its journal)
        if Bot and Bot.set_remote_options then
            pcall(Bot.set_remote_options, nil)
        end
        if Bot and Bot.set_remote_values then
            pcall(Bot.set_remote_values, nil)
        end
        if token and AL.hello_done then
            AL._queue_bye({ game_id = AL.game_id, reason = "switched", waited_s = math.floor(waited) })
        elseif token and AL.state ~= "off" then
            -- fix round: the hello is still on its way (or retrying): the bye follows it
            AL.switch_waited = math.floor(waited)
        else
            AL.disarm()
        end
        AL.close_panel()
        AL._paint_toggle()
        -- the prompt the engine has up, repainted now that Blue is the bot's: Blue's decision ("Blue (Bot, Normal) is
        -- thinking..."), or (S163, live drive 1, L1) the placement banner -- the agent's line and its "(Agent)" badge
        -- otherwise stayed on screen until the next prompt
        AL.painted = nil
        AL._repaint_prompt()
        return true
    end

    ---Fix round M4: the last request of an agent game (a switch, the end): the queue is replaced by it, and the
    ---link is disarmed once it is answered, refused or given up (AL.BYE_TRIES), so the next agent game can pair.
    ---@param body table
    ---@param keep boolean|nil keep what is queued before it (the end: the last acknowledgement is still news)
    function AL._queue_bye(body, keep)
        AL.polling = false
        if not keep then
            AL.queue = {}
        end
        table.insert(AL.queue, {
            route = "/bye",
            body = body,
            kind = "bye",
            tries = 0,
            after = function(status)
                -- (owner, 2026-12-28: one pairing per session) a connector that answered keeps the token for the
                -- next agent game and the Deck Analyser (AL._park); any other end drops the link
                if status == 200 then
                    AL._park()
                else
                    AL.disarm()
                end
            end,
        })
        AL._pump_posts()
    end

    ---"Keep waiting": hidden, offered again STUCK_S seconds later. On the toggle's confirm it only closes it
    ---(fix round: the stuck clock is not moved by a confirm).
    function AL.keep_waiting()
        if AL.popup.mode == "stuck" then
            AL.popup.next_at = AL.wait_s() + AL.STUCK_S
        end
        AL._hide_popup()
    end

    ---The HUD Blue toggle on an agent seat: paired, the switch confirm; not paired, the pairing panel.
    function AL.on_toggle()
        if AL.paired() then
            AL._show_popup("confirm")
        else
            AL.open_panel(AL.purpose or "reload")
        end
    end

    function AL._game_over()
        if AL.over_sent or not (State and type(State.game_result) == "table") then
            return
        end
        AL.over_sent = true
        local res = State.game_result
        local m1 = State.players and State.players.player1 and State.players.player1.mastery
        local m2 = State.players and State.players.player2 and State.players.player2.mastery
        -- fix round M4: after what is queued, and the link is disarmed once it is answered (or given up)
        AL._queue_bye({
            game_id = AL.game_id,
            reason = "over",
            -- (round 5, L5) the game's timers, to the bridge's log (names and numbers only)
            perf = AL.perf_report and AL.perf_report() or nil,
            result = {
                winner = type(res.winner) == "string" and res.winner or nil,
                reason = type(res.reason) == "string" and res.reason or nil,
                round = tonumber(State.round),
                mastery = { player1 = tonumber(m1), player2 = tonumber(m2) },
            },
        }, true)
    end

    -- ---------------------------------------------------------------------
    -- The pump: once a second, the thinking line, the popup and the end of the game. Never sends a poll.
    -- ---------------------------------------------------------------------

    function AL._schedule()
        if AL._pump_running == AL.pgen then
            return
        end
        AL._pump_running = AL.pgen
        local function step()
            if AL.state == "off" then
                AL._pump_running = nil
                return
            end
            AL._after(AL.PUMP_S, step, true)
            pcall(AL.pump)
        end
        AL._after(AL.PUMP_S, step, true)
    end

    ---Seconds the item in front of the agent has waited since it was raised or, for the same item, since the
    ---agent's last answer to it (fix round M1: an answered decision-free item that is being carried out, and an
    ---answer the engine refused, restart the clock); 0 when nothing waits.
    ---@return number
    function AL.wait_s()
        local w = (Bot and Bot.remote_wait_s and Bot.remote_wait_s()) or 0
        if w <= 0 then
            return 0
        end
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        if AL.popup.base_id ~= nil and st.id == AL.popup.base_id then
            -- S178 (review B): a build under way holds the clock (up to AL.BUILD_GRACE_S)
            local held = 0
            if AL.popup.build_from ~= nil then
                held = math.min(math.max(0, w - AL.popup.build_from), AL.BUILD_GRACE_S)
            end
            return math.max(0, w - (AL.popup.base or 0) - held)
        end
        return w
    end

    ---Fix round: a request whose callback never came (TTS gave none): after AL.STALL_PUMPS pump steps with a lane
    ---busy, its generation is dropped and the link starts again from where it was (the bridge's routes take a
    ---repeat: a decision, an acknowledgement, a result or a bye sent twice is harmless). `post_stalled`: the post
    ---lane itself passed its cap (a /snapshot the bridge never answered), not another lane.
    ---@param post_stalled boolean|nil
    function AL._unstick(post_stalled)
        AL.ages = {}
        -- (round 7, REVIEW7B K-A / L1) the old generation's chains end now (their marks cleared); their outcomes run
        -- below, once the lanes are set up again (the moving wait: the capture taken again)
        local settle = AL._new_gen()
        AL.poll_busy, AL.post_busy, AL.hello_busy = false, false, false
        -- (REVIEW3B M1) a /snapshot in flight is never posted again (its reply is dropped with this generation).
        -- (round 7, K-A) its outcome: when the post lane itself stalled (the bridge never answered it in
        -- AL.SNAPSHOT_STALL_PUMPS), BOT (round 4, F-A); when another lane did (its reply may have been on the way),
        -- the capture is made again ONCE under a new serial (AL._mirror_redo, shared with a lost post frame), then BOT
        local dead = nil
        for i = #AL.queue, 1, -1 do
            local j = AL.queue[i]
            if j.busy and j.snapshot then
                table.remove(AL.queue, i)
                dead = j
            end
        end
        for _, j in ipairs(AL.queue) do
            j.busy = false
        end
        if dead and dead.packet then
            if not post_stalled and current(dead.packet.id, dead.packet.gen) then
                AL._mirror_redo(dead.packet, dead.serial, "the bridge's build never answered")
            else
                AL._bot_decides(dead.packet, dead.serial, "the bridge's build never answered")
            end
        end
        AL._fail()
        settle()
        if not token then
            return
        end
        if not AL.hello_done then
            AL._hello()
            return
        end
        AL._poll()
        AL._pump_posts()
    end

    ---One pump step (a spec drives it directly).
    function AL.pump()
        if AL.state == "off" then
            return
        end
        -- each lane's age: pump steps since its request in flight was sent (a held poll is at most 20 s old)
        local ages = AL.ages
        local stalled, post_stalled = false, false
        -- (REVIEW3B M1) the post lane waits longer while its request is a /snapshot (the bridge builds it)
        local head = AL.queue[1]
        local post_cap = (head and head.busy and head.snapshot) and AL.SNAPSHOT_STALL_PUMPS or AL.STALL_PUMPS
        for _, lane in ipairs({ "poll", "post", "hello" }) do
            if AL[lane .. "_busy"] then
                ages[lane] = (ages[lane] or 0) + 1
                local over = ages[lane] > ((lane == "post") and post_cap or AL.STALL_PUMPS)
                stalled = stalled or over
                post_stalled = post_stalled or (over and lane == "post")
            else
                ages[lane] = 0
            end
        end
        if stalled then
            AL._unstick(post_stalled)
        end
        -- S178 mirror (round 6, REVIEW6B J-C): every frame-continued chain of the link (a capture, its post, the
        -- snapshot reply, a poll reply's decode and write-backs, the index, a timer): one that stopped advancing (a
        -- CLR exception can skip its scheduler) runs its own defined outcome (AL._chain)
        AL._check_chains()
        if AL.paired() and AL.hello_done then
            AL._game_over()
        end
        local remote = State and State.is_remote and State.is_remote(AL.SEAT)
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        if st.id ~= AL.popup.id then
            -- a new decision (an answer arrived, or the engine moved on): the popup closes, the clock restarts
            AL.popup.id = st.id
            AL.popup.next_at = AL.STUCK_S
            if AL.popup.mode == "stuck" then
                AL._hide_popup()
            end
        end
        local w = AL.wait_s()
        -- S413: the planning step on a paired link has no popup; its patience panel comes at the popup's time
        local quiet = remote and AL.plan_wait_quiet()
        if remote and w > 0 and not quiet then
            if w >= AL.popup.next_at and not AL.popup.shown then
                AL._show_popup("stuck")
            elseif AL.popup.shown and AL.popup.mode == "stuck" then
                AL._paint_popup()
            end
        elseif AL.popup.mode == "stuck" then
            AL._hide_popup()
        end
        AL._paint_plan_wait(quiet and w >= AL.STUCK_S)
        AL._paint_thinking()
    end

    -- ---------------------------------------------------------------------
    -- Words and UI (the XML is engine XML in lua/ui.lua: engineAgentPanel, engineAgentStuck)
    -- ---------------------------------------------------------------------

    ---"m:ss"
    ---@param s number
    ---@return string
    function AL.clock(s)
        s = math.max(0, math.floor(tonumber(s) or 0))
        return string.format("%d:%02d", math.floor(s / 60), s % 60)
    end

    ---The thinking line for the agent seat, or nil when the seat is not an agent seat (ui.lua's own line then).
    ---@param seat string
    ---@return string|nil
    function AL.thinking_text(seat)
        if not (State and State.is_remote and State.is_remote(seat)) then
            return nil
        end
        -- S163 (live drive 1, L1): nobody is thinking once the game is over
        if type(State.game_result) == "table" then
            return nil
        end
        local colour = (State.players and State.players[seat] and State.players[seat].color) or "Blue"
        local text = AL._status_line(colour)
        if seat == AL.SEAT and AL.planning_open() then
            -- (2026-12-23) the planning step: the fixed heading, and under it the line without the seat named again
            -- and without the leading "is" (owner, 2026-12-23: under the heading it reads as a second sentence):
            -- "checking its notes from earlier games... 0:06", "thinking... 0:03"
            local rest = text
            local pre = colour .. " (Agent)"
            if rest:sub(1, #pre) == pre then
                rest = rest:sub(#pre + 1):gsub("^:?%s*", "")
            end
            rest = rest:gsub("^is%s+", "")
            return AL.planning_heading(seat) .. "\n" .. rest
        end
        return text
    end

    ---(2026-12-23) The planning step's heading: "Blue (Agent) is preparing its setup plan, please wait" (2026-12-24:
    ---the step is the setup plan's; the game plan is written at the first deploy decision).
    ---@param seat string|nil
    ---@return string
    function AL.planning_heading(seat)
        seat = seat or AL.SEAT
        local colour = (State and State.players and State.players[seat] and State.players[seat].color) or "Blue"
        return colour .. " (Agent) " .. AL.PLAN_HEADING
    end

    ---The agent seat's one-line status (AL.thinking_text without the planning step's heading).
    ---@param colour string
    ---@return string
    function AL._status_line(colour)
        if not AL.paired() then
            return colour .. " (Agent): waiting for pairing"
        end
        local w = AL.wait_s()
        if AL.state == "lost" then
            return colour .. " (Agent): the agent bridge is not answering (" .. AL.clock(w) .. ")"
        end
        -- S413: not on the planning step of a paired link (its patience line says why the wait is long)
        if w >= AL.STUCK_S and not AL.plan_wait_quiet() then
            return colour .. " (Agent): no " .. (AL._refused() and "accepted " or "") .. "answer for " .. AL.clock(w)
        end
        -- (2026-12-23) what the agent is doing, when the connector said so lately (AL.NARRATION)
        local words = AL._narration(AL._narr_clock())
        if words then
            return colour .. " (Agent) " .. words .. "... " .. AL.clock(w)
        end
        return colour .. " (Agent) is thinking... " .. AL.clock(w)
    end

    ---(2026-12-23) The narration's clock (seconds; TTS's os.time is fractional). 0 where os is missing.
    ---@return number
    function AL._narr_clock()
        if os and os.time then
            return tonumber(os.time()) or 0
        end
        return 0
    end

    ---(2026-12-23) A poll reply's narration: `activity` {key, age_s} (the agent's last command as one fixed key; its
    ---age when the reply was built), `plan_done` (the setup plan stored: the planning step ends) and (2026-12-24)
    ---`plan_stage` ("setup" with plan_done; "game" alone: the game plan stored). A plan_done with no plan_stage is an
    ---older connector's (its one plan, written at the step): the step ends and the old line "has its game plan." is
    ---said. An older mod ignores plan_stage. Anything else is ignored.
    ---@param r table
    function AL._note_narration(r)
        local a = r.activity
        if type(a) == "table" and type(a.key) == "string" and type(a.age_s) == "number" then
            AL.activity = { key = a.key, t = AL._narr_clock() - math.max(0, a.age_s) }
        end
        local stage = (r.plan_stage == "setup" or r.plan_stage == "game") and r.plan_stage or nil
        if r.plan_done == true then
            -- the plan is written: "is writing its setup plan" (an older connector's "game plan") ends
            if AL.activity ~= nil and AL.NARRATION_STICKY[AL.activity.key] then
                AL.activity = nil
            end
            AL._on_plan_done(stage)
            -- the plan is stored: the planning step ends and the game starts
            AL._end_planning()
        end
        if stage == "game" then
            if AL.activity ~= nil and AL.activity.key == "plan_write" then
                AL.activity = nil
            end
            AL._on_game_plan()
        end
    end

    -- ---------------------------------------------------------------------
    -- (2026-12-23) The planning step (owner: "The terrain placement prompt should not show up if we're waiting for
    -- the agent to write the plan ... It should also say above a general 'Agent is preparing its game plan, please
    -- wait' ... during entire planning phase."). Phases.start_game asks AL.begin_planning before it enters placement:
    -- with the connector's game plan on, the agent's seat gets one decision of its own, AL.PLAN_STEP, and nobody
    -- else's prompt comes before it ends. It ends when the plan is stored (plan_done), when the agent answers it
    -- (`plan skip`), or when the seat is switched to Normal (the built-in bot answers it). The step is the pending
    -- decision itself: nothing of it is saved, and a reload re-raises Start the Game (Flow class C).
    -- ---------------------------------------------------------------------

    ---Is the planning step up (the agent seat's AL.PLAN_STEP decision pending)?
    ---@return boolean
    function AL.planning_open()
        local d = State and State.pending_decision
        return type(d) == "table" and d.type == AL.PLAN_STEP and d.player_key == AL.SEAT
    end

    ---Phases.start_game, before it enters placement: raise the planning step when this link can use it (paired, the
    ---hello said the connector's game plan is on, the seat is the agent's, and this game's plan is not told stored
    ---yet). `cont` (the game's start) runs when the step ends. False: no step, the caller starts the game now.
    ---@param cont function
    ---@return boolean raised
    function AL.begin_planning(cont)
        if type(cont) ~= "function" or not State or State.pending_decision ~= nil then
            return false
        end
        if not AL.planning_wanted() then
            return false
        end
        -- the type is AL.PLAN_STEP, written as a literal: spec/s68's census reads raise sites for one
        State.set_pending_decision({
            type = "agent_plan",
            player_key = AL.SEAT,
            context = {},
            callback = function()
                cont()
            end,
        })
        -- the hint line names the step (ui.lua _setup_hint)
        if UI_Engine and UI_Engine.update then
            pcall(UI_Engine.update)
        end
        return true
    end

    ---Would Start the Game open the planning step now: paired, the hello said the connector's game plan is on, the
    ---seat is the agent's, and this game's plan is not told stored yet? (Also read by the SETUP READY prompt.)
    ---@return boolean
    function AL.planning_wanted()
        if not (AL.plan_on and AL.hello_done and AL.paired()) then
            return false
        end
        if not (State and State.is_remote and State.is_remote(AL.SEAT)) or AL.plan_told[AL.game_id or ""] then
            return false
        end
        return true
    end

    ---The plan is stored: the planning step, if it is up, is answered for the seat (its one answer, "start").
    function AL._end_planning()
        if AL.planning_open() and Bot and Bot._resolve then
            pcall(Bot._resolve, "start")
        end
        -- S413: the patience panel goes with the step (not a pump step later)
        if AL.plan_wait and not AL.planning_open() then
            AL._hide_plan_wait()
        end
    end

    ---S413: is the planning step up on a link that is paired and answering (state "paired")? Then the wait is the
    ---agent's planning: no AL.STUCK_S popup, no "no answer for" line; the patience panel instead. A lost link
    ---("lost") and no pairing keep today's popup and lines.
    ---@return boolean
    function AL.plan_wait_quiet()
        return AL.state == "paired" and AL.paired() and AL.planning_open()
    end

    ---The agent seat's colour ("Blue").
    ---@return string
    function AL._colour()
        return (State and State.players and State.players[AL.SEAT] and State.players[AL.SEAT].color) or "Blue"
    end

    ---(2026-12-23) The agent's setup plan is stored (plan_done): one chat line, once a game (AL.plan_told outlives a
    ---link's reset). `stage` nil (an older connector, whose one plan was written at the step): the old line "has its
    ---game plan.", which also counts as the game plan's line.
    ---@param stage string|nil
    function AL._on_plan_done(stage)
        local gid = AL.game_id or ""
        if AL.plan_told[gid] then
            return
        end
        AL.plan_told[gid] = true
        if stage == nil then
            AL.game_plan_told[gid] = true
            AL._say(AL._colour() .. " (Agent) has its game plan.")
            return
        end
        AL._say(AL._colour() .. " (Agent) has its setup plan.")
    end

    ---(2026-12-24) The agent's game plan is stored (plan_stage "game"): one chat line, once a game (AL.game_plan_told
    ---outlives a link's reset). Never the planning step's end: only plan_done ends it.
    function AL._on_game_plan()
        local gid = AL.game_id or ""
        if AL.game_plan_told[gid] then
            return
        end
        AL.game_plan_told[gid] = true
        AL._say(AL._colour() .. " (Agent) has its game plan.")
    end

    ---(2026-12-23) The narration's words at time `now`, or nil (the plain line): the agent's activity while it is
    ---fresh (AL.NARRATION_FRESH_S; setup_write and plan_write AL.NARRATION_STICKY_S) and its key is known. A line
    ---once shown stays AL.NARRATION_MIN_S (the plain line too); meanwhile only the latest activity waits (it is read
    ---again when the time is up).
    ---@param now number
    ---@return string|nil
    function AL._narration(now)
        local a = AL.activity
        local want = false
        local limit = (a ~= nil and AL.NARRATION_STICKY[a.key]) and AL.NARRATION_STICKY_S or AL.NARRATION_FRESH_S
        if a ~= nil and AL.NARRATION[a.key] and now - a.t < limit then
            want = a.key
        end
        if AL.narr_shown == nil or (want ~= AL.narr_shown and now - AL.narr_since >= AL.NARRATION_MIN_S) then
            AL.narr_shown = want
            AL.narr_since = now
        end
        return AL.narr_shown and AL.NARRATION[AL.narr_shown] or nil
    end

    ---Has the engine refused an answer to the decision in front of the agent?
    ---@return boolean
    function AL._refused()
        local st = Bot and Bot.remote_status and Bot.remote_status() or {}
        return type(st.refusals) == "number" and st.refusals > 0
    end

    ---The Blue toggle's label on an agent seat.
    ---@return string
    function AL.toggle_label()
        return AL.paired() and "Blue: Agent (Hard)" or "Blue: Agent (Hard, not paired)"
    end

    ---The popup's text: "stuck" (the 90 s offer) or "confirm" (the toggle's).
    ---@param mode string
    ---@return string
    function AL.popup_text(mode)
        local w = AL.wait_s()
        if mode == "confirm" then
            return "Switch Blue to Normal, so the bot plays it for the rest of the game? The agent cannot take "
                .. "the seat back in this game."
        end
        local first
        if not AL.paired() then
            first = "The agent is not paired (no answer for " .. AL.clock(w) .. ")."
        elseif AL.planning_open() then
            -- (2026-12-23 fix round) the planning step: its own words, the same two buttons
            local colour = (State.players and State.players[AL.SEAT] and State.players[AL.SEAT].color) or "Blue"
            first = colour .. " (Agent) is still preparing its setup plan (" .. AL.clock(w) .. ")."
        elseif type(AL.agent_seen_s) == "number" and AL.agent_seen_s >= AL.STUCK_S then
            first = "The agent has not called for " .. AL.clock(AL.agent_seen_s) .. "."
        elseif AL._refused() then
            -- fix round: an answer the engine refused is not "no answer"
            first = "The game refused the agent's last answer, and no new one came for " .. AL.clock(w) .. "."
        else
            first = "It seems the agent got stuck (no answer for " .. AL.clock(w) .. ")."
        end
        return first
            .. " Switch Blue to Normal, so the bot finishes the game automatically? Or go to the agent's chat "
            .. "and ask it to continue."
    end

    local function set_attr(id, attr, value)
        if UI and UI.setAttribute then
            pcall(UI.setAttribute, id, attr, value)
        end
    end

    function AL._show_popup(mode)
        AL.popup.shown = true
        AL.popup.mode = mode
        AL._paint_popup()
        set_attr("engineAgentStuck", "active", "true")
    end

    function AL._paint_popup()
        set_attr("engineAgentStuckText", "text", AL.popup_text(AL.popup.mode))
    end

    function AL._hide_popup()
        if AL.popup then
            AL.popup.shown = false
            AL.popup.mode = nil
        end
        set_attr("engineAgentStuck", "active", "false")
    end

    ---S413: the planning step's patience panel (engineAgentPlanWait: AL.PLAN_WAIT_TEXT and the grey "Switch to
    ---Normal"), shown or hidden; written only when that changes (the pump calls it every second).
    ---@param show boolean
    function AL._paint_plan_wait(show)
        show = show == true
        if show == (AL.plan_wait == true) then
            return
        end
        if not show then
            AL._hide_plan_wait()
            return
        end
        AL.plan_wait = true
        set_attr("engineAgentPlanWaitText", "text", AL.PLAN_WAIT_TEXT)
        set_attr("engineAgentPlanWait", "active", "true")
    end

    ---S413: the patience panel down, whatever was cached (a disarm resets the fields first).
    function AL._hide_plan_wait()
        AL.plan_wait = false
        set_attr("engineAgentPlanWait", "active", "false")
    end

    ---Is the agent's line due on the prompt now: Blue's decision pending, or (fix round) a decision-free step Blue
    ---still owes (a placement, a husk, an arbitration) with no other prompt up. Never on Red's turn: S163 (live drive
    ---1, L1), Bot.remote_wait_s is 0 once a decision-free step has passed to Red.
    ---@return boolean
    function AL._thinking_due()
        if not State or type(State.game_result) == "table" then
            return false
        end
        local d = State.pending_decision
        if d ~= nil then
            return d.player_key == AL.SEAT
        end
        return ((Bot and Bot.remote_wait_s and Bot.remote_wait_s()) or 0) > 0
    end

    ---The pump's writer of the agent's line (ui.lua writes the same line when it paints a Blue prompt). S163: when
    ---it is no longer due (Red's turn, the seat switched to the bot, the game over) a line it painted is taken off
    ---by repainting the prompt the engine has up (AL._repaint_prompt).
    function AL._paint_thinking()
        local text = AL._thinking_due() and AL.thinking_text(AL.SEAT) or nil
        if text then
            if text ~= AL.painted then
                AL.painted = text
                set_attr("enginePromptText", "text", text)
            end
            return
        end
        if AL.painted ~= nil then
            AL.painted = nil
            AL._repaint_prompt()
        end
    end

    ---S163 (live drive 1, L1): paint the prompt the engine has up now, over a line of the agent's: Blue's pending
    ---decision (ui.lua paints a bot seat's line, "(Bot, Normal)" after a switch), else the placement stage's banner
    ---(Red's instruction on Red's turn). Nothing at the end of the game (the game-over prompt is the engine's), nor
    ---over another seat's decision (its own prompt painted over the line when it was raised) or a drop's confirm.
    function AL._repaint_prompt()
        if not State or type(State.game_result) == "table" or not UI_Decision then
            return
        end
        local d = State.pending_decision
        if d ~= nil then
            if d.player_key == AL.SEAT and UI_Decision.show then
                pcall(UI_Decision.show, d)
            end
            return
        end
        local pl = State.placement
        if
            pl
            and pl.stage
            and pl.stage ~= "done"
            and not pl.pending_drop
            and UI_Decision._show_placement_stage_banner
        then
            pcall(UI_Decision._show_placement_stage_banner)
        end
    end

    function AL._paint_toggle()
        if UI_Engine and UI_Engine.bot_toggle_label then
            local ok, label = pcall(UI_Engine.bot_toggle_label)
            if ok then
                set_attr("engineBotToggleBtn", "text", label)
            end
        end
    end

    AL.PANEL_LINE = "Ask Claude to play (see Need help?) and type the 6-digit code it shows."
    -- The help block ("Need help?"): the setup steps, opened by its button, or by itself when no digit has been
    -- typed HELP_AUTO_SECONDS after the panel opened (owner, 2026-12-11).
    AL.HELP_AUTO_SECONDS = 10
    -- S410: 40 px more each (was 300 / 605) for the always-visible permission line (engineAgentPanelPermission)
    AL.PANEL_HEIGHT = { closed = 340, help = 645 }
    AL.help_open = false
    AL._help_token = 0

    ---Is `purpose` a pairing asked for from the menu: "start" (Hard) or "analysis" (S353, the Deck Analyser card)?
    ---@param purpose string|nil
    ---@return boolean
    function AL.menu_purpose(purpose)
        return purpose == "start" or purpose == "analysis"
    end

    ---Open the pairing panel. `purpose` "start" (the menu's Hard), "analysis" (S353: the menu's Deck Analyser;
    ---paired, the analyser opens and no game is started) or "reload".
    ---@param purpose string
    ---@param color string|nil the clicking colour (the menu)
    function AL.open_panel(purpose, color)
        -- (S383) a wait card of an earlier request goes; the new request has its own
        AL._clear_pair_wait()
        if AL.menu_purpose(purpose) then
            -- fix round M4: a link left from an earlier game (or a start still pairing) never blocks a new start
            if AL.state ~= "off" then
                AL.disarm()
            end
            AL.state = "unpaired"
            AL.purpose = purpose
            AL.player_color = type(color) == "string" and color or nil
            AL.reason = nil
            -- fix round M3: the menu as it was when Hard was pressed (any start meanwhile bumps the epoch)
            AL.menu_epoch = State and State._game_epoch or nil
        end
        -- (S422) the Workshop reads deck links from the deck builder: its permission request goes out now, beside the
        -- connector's, so the player answers both in one visit (DeckBuild.probe: once, and not when answered)
        if purpose == "analysis" then
            local DB = rawget(_G, "DeckBuild")
            if type(DB) == "table" and type(DB.probe) == "function" then
                pcall(DB.probe)
            end
        end
        AL.typed = ""
        AL.panel_open = true
        AL.help_open = false
        AL._help_token = AL._help_token + 1
        local help_token = AL._help_token
        -- no type() test: Wait is userdata in the game (measured live, 2026-12-11: the timer never started)
        local wait = rawget(_G, "Wait")
        if wait ~= nil and wait.time ~= nil then
            wait.time(function()
                if AL.panel_open and help_token == AL._help_token and AL.typed == "" and not AL.help_open then
                    AL.help_open = true
                    AL._paint_panel()
                end
            end, AL.HELP_AUTO_SECONDS)
        end
        set_attr("engineAgentCodeInput", "text", "")
        AL._paint_panel()
        set_attr("engineAgentPanel", "active", "true")
        -- S248 (owner, 2026-12-15): the landing menu (1180 px wide) covers Tabletop Simulator 2.0's
        -- Permissions panel at the bottom left, "Allow for This Mod" included. It steps aside while the
        -- pairing panel of a menu start is up; Cancel brings it back (AL.cancel).
        AL._landing_hidden = false
        if AL.menu_purpose(purpose) and UI_Engine and UI_Engine.landing_open then
            AL._landing_hidden = true
            set_attr("engineLanding", "active", "false")
        end
        -- a fresh code in the agent's chat if the last one was used or has expired (the bridge rate-limits it)
        AL._pair_request()
    end

    ---S383: the pairing panel's title: the Deck Workshop's pairing (purpose "analysis") or a Hard game's (the XML's).
    ---@return string
    function AL.panel_title()
        if AL.purpose == "analysis" then
            return "Deck Workshop: pair with Claude"
        end
        return "Hard: Claude plays Blue"
    end

    function AL._paint_panel()
        if not AL.panel_open then
            return
        end
        -- (S383) the Deck Workshop's pairing is not a Hard game: the title says which it is
        set_attr("engineAgentPanelTitle", "text", AL.panel_title())
        -- (second review, C) the no-answer line takes the panel's top line, seen with the help open or closed
        local timed_out = AL.reason == AL.PAIR_TIMEOUT_LINE
        set_attr("engineAgentPanelText", "text", timed_out and AL.PAIR_TIMEOUT_LINE or AL.PANEL_LINE)
        set_attr("engineAgentPanelText", "color", timed_out and "#FFB060" or "#E8E0D0")
        set_attr("engineAgentPanelReason", "text", (not timed_out and AL.reason) or "")
        set_attr("engineAgentHelp", "active", AL.help_open and "true" or "false")
        set_attr("engineAgentPanel", "height", tostring(AL.PANEL_HEIGHT[AL.help_open and "help" or "closed"]))
        set_attr("engineAgentHelpBtn", "text", AL.help_open and "Hide help" or "Need help?")
    end

    ---The "Need help?" button: show or hide the setup steps.
    function AL.toggle_help()
        AL.help_open = not AL.help_open
        AL._help_token = AL._help_token + 1
        AL._paint_panel()
    end

    function AL.close_panel()
        AL._clear_pair_wait()
        AL.panel_open = false
        set_attr("engineAgentPanel", "active", "false")
    end

    -- ---------------------------------------------------------------------
    -- S383 (owner, 2026-12-28): the pairing's wait card, the deck import's (DecksUI.wait_card_xml) over the pairing
    -- panel while a request is held for Tabletop Simulator's Permissions prompt. Declared by AL.wait_xml, which
    -- DecksUI.get_xml installs (main.lua installs that document).
    -- ---------------------------------------------------------------------
    AL.WAIT_ID = "enginePairWait"
    ---S410 (owner, 2026-12-30: "It should be transparent"): what is asked, why, and what goes where. The connector
    ---receives the pairing code (/pair, /pair_request: nothing else), then, paired, the game as the agent's seat sees
    ---it (AgentView: /snapshot, /decision, /poll, /query_result, /setup with its style and deck) and, in the Deck
    ---Workshop, your deck's card list and its analysis (/workshop).
    AL.WAIT_TITLE = "Permission needed"
    AL.WAIT_NOTE = "Tabletop Simulator asks before a mod first connects to an address. This connection goes to the"
        .. " connector on this computer (127.0.0.1) only: the pairing code, then the game as the agent's seat sees it"
        .. " and, in the Deck Workshop, your deck's card list."
    ---S410: the card's line online, where it is shown to everyone and the prompt is on the host's screen (the same
    ---text as DecksUI.WAIT_LINE_ONLINE; used when DecksUI is absent).
    AL.WAIT_LINE_ONLINE = "The host: open Permissions (bottom left) and click Allow for This Mod."
    ---S422 (owner, 2026-12-31: "merge the two"): the Deck Workshop's pairing raises the deck builder's request with
    ---the connector's, so both are answered in one visit to the Permissions panel (the game wants a click for each).
    AL.WAIT_LINE_BOTH = "Open Permissions (bottom left) and click Allow for This Mod for both addresses."
    ---S424 (owner, 2026-12-31): online the host's line says so too.
    AL.WAIT_LINE_ONLINE_BOTH =
        "The host: open Permissions (bottom left) and click Allow for This Mod for both addresses."
    AL.WAIT_NOTE_BOTH = "Tabletop Simulator asks before a mod first connects to an address. Two are asked here:"
        .. " the connector on this computer (127.0.0.1), for the pairing code, the game as the agent's seat sees it"
        .. " and your deck's card list; and malediction.gg (the official deck builder), to read the deck link you"
        .. " paste."

    ---S422: does the deck builder's request wait beside the Workshop's pairing?
    ---@return boolean
    function AL._both_wait()
        local DB = rawget(_G, "DeckBuild")
        return AL.purpose == "analysis"
            and type(DB) == "table"
            and type(DB.host_pending) == "function"
            and DB.host_pending(DB.PROBE_HOST) == true
    end

    ---The card's XML (DecksUI's builder), or "" without DecksUI.
    ---@return string
    function AL.wait_xml()
        local D = rawget(_G, "DecksUI")
        if type(D) ~= "table" or type(D.wait_card_xml) ~= "function" then
            return ""
        end
        local xml = {}
        D.wait_card_xml(xml, {
            id = AL.WAIT_ID,
            title = AL.WAIT_TITLE,
            line = AL.PERMISSION_HINT .. ".",
            note = AL.WAIT_NOTE,
            back_text = "Back to pairing",
            back_handler = "onPairWaitBack",
        })
        return table.concat(xml, "\n")
    end

    ---Show the card for request `id`: the pairing panel steps aside. Only while the panel is open.
    ---@return boolean shown
    function AL._show_pair_wait(id)
        if not AL.panel_open then
            return false
        end
        AL._pair_wait = id
        -- (S410) online the card is everyone's and the prompt the host's (DecksUI.wait_line, the three cards' one rule)
        local D = rawget(_G, "DecksUI")
        local line = AL.PERMISSION_HINT .. "."
        if type(D) == "table" and type(D.wait_line) == "function" then
            local ok, l = pcall(D.wait_line)
            line = (ok and type(l) == "string") and l or line
        elseif State and State.hot_seat == false then
            line = AL.WAIT_LINE_ONLINE
        end
        -- (S422) both requests wait: the card says so; (S424) online it is the host's line that says so
        local both = AL._both_wait()
        if both then
            local online = (State and State.hot_seat == false) or line == AL.WAIT_LINE_ONLINE
            line = online and AL.WAIT_LINE_ONLINE_BOTH or AL.WAIT_LINE_BOTH
        end
        set_attr(AL.WAIT_ID .. "Line", "text", line)
        set_attr(AL.WAIT_ID .. "Note", "text", both and AL.WAIT_NOTE_BOTH or AL.WAIT_NOTE)
        set_attr("engineAgentPanel", "active", "false")
        set_attr(AL.WAIT_ID, "active", "true")
        return true
    end

    ---Take the card down (the caller shows or hides the panel). Nothing to do when it is not up.
    ---@return boolean was_up
    function AL._clear_pair_wait()
        if AL._pair_wait == nil then
            return false
        end
        AL._pair_wait = nil
        set_attr(AL.WAIT_ID, "active", "false")
        return true
    end

    ---The card goes and the pairing panel is back (when it is still open), with the typed code in its field.
    function AL._end_pair_wait()
        if AL._clear_pair_wait() and AL.panel_open then
            AL._restore_code()
            set_attr("engineAgentPanel", "active", "true")
        end
    end

    ---(second review, C, found live) The code field shows what was typed again: TTS draws a panel shown again
    ---with the field's declared text (empty), so the typed code is written back.
    function AL._restore_code()
        if AL.panel_open then
            set_attr("engineAgentCodeInput", "text", AL.typed or "")
        end
    end

    ---"Back to pairing": the panel is back at once; the request keeps waiting and may still answer.
    ---@return boolean back
    function AL.pair_wait_back()
        if AL._pair_wait == nil then
            return false
        end
        AL._end_pair_wait()
        return true
    end

    ---The panel's Cancel. At the menu nothing was armed: the link is dropped whatever its state, a /pair in
    ---flight included (fix round M2: its late reply belongs to a dropped generation). In a reloaded game the seat
    ---keeps waiting (the toggle reopens the panel; the 90 s popup offers the switch); a /pair in flight is dropped.
    function AL.cancel()
        AL.close_panel()
        -- S420: a pairing asked from inside the Deck Workshop goes back to the Workshop, not to the menu
        local A = rawget(_G, "AnalyserUI")
        local to_workshop = AL.purpose == "analysis" and type(A) == "table" and A._pairing == true
        -- S248: back to the menu the pairing panel was opened from (still the open menu: no game started)
        if AL._landing_hidden and not to_workshop and UI_Engine and UI_Engine.landing_open then
            set_attr("engineLanding", "active", "true")
        end
        AL._landing_hidden = false
        if AL.menu_purpose(AL.purpose) then
            AL.disarm()
        elseif AL.state == "pairing" or AL._pair_held ~= nil then
            -- (second review, C) a /pair held past its timeout is dropped too
            AL._pair_held = nil
            AL._new_gen()() -- (round 7, K-A) the old generation's chains end (their outcomes run)
            AL.state = "unpaired"
            AL.reason = nil
        end
        if to_workshop and type(A.pair_cancelled) == "function" then
            pcall(A.pair_cancelled)
        end
    end

    ---Fix round M3: another menu start (a vs-Bot level, the plain Clash) or the engine switch while the pairing
    ---panel of a menu start is open: the agent start is cancelled (the panel is not modal). The agent's own start
    ---(AL._on_paired runs Bot.setup_vs_bot) is not "another".
    function AL.cancel_pending_start()
        if AL.menu_purpose(AL.purpose) and not AL._starting and (AL.state == "unpaired" or AL.state == "pairing") then
            AL.close_panel()
            AL.disarm()
        end
    end

    ---Fix round: the colour gate of the agent's panels, the way onBotSeatToggle gates the Blue toggle: with two
    ---players seated only Red (the agent game's human) may answer them; a scripted call (no Player) may.
    ---@param player any
    ---@return boolean
    function AL.may_act(player)
        local colour = nil
        pcall(function()
            colour = player and player.color
        end)
        local red = (State and State.players and State.players.player1 and State.players.player1.color) or "Red"
        if State and State.hot_seat == false and colour ~= nil and colour ~= red then
            AL._say("[Agent] Only " .. red .. " can answer the agent's panels while two players are seated.")
            return false
        end
        return true
    end

    -- XmlUI handlers (TTS calls them as (player, value, id)). Through _G: XmlUI looks the names up there.

    ---The Hard button of the vs-Bot menu: the pairing panel; the game starts once paired.
    ---@param player table|nil
    _G.setupVsAgent = function(player)
        local color = nil
        pcall(function()
            color = player and player.color
        end)
        -- (owner, 2026-12-28) one pairing per session: a link paired already starts the game at once
        if AL.reuse_start(color) then
            return
        end
        AL.open_panel("start", color)
    end

    _G.onAgentCodeChanged = function(player, value)
        if AL.may_act(player) then
            AL.typed = AL.digits(value)
        end
    end

    _G.onAgentPair = function(player)
        if AL.may_act(player) then
            AL.pair(AL.typed)
        end
    end

    _G.onAgentHelpToggle = function(player)
        if AL.may_act(player) then
            AL.toggle_help()
        end
    end

    _G.onAgentCancel = function(player)
        if AL.may_act(player) then
            AL.cancel()
        end
    end

    ---S383: the pairing wait card's "Back to pairing" (the agent panels' colour gate).
    _G.onPairWaitBack = function(player)
        if AL.may_act(player) then
            AL.pair_wait_back()
        end
    end

    _G.onAgentStuckSwitch = function(player)
        if AL.may_act(player) then
            AL.switch_to_normal()
        end
    end

    _G.onAgentStuckWait = function(player)
        if AL.may_act(player) then
            AL.keep_waiting()
        end
    end

    -- ---------------------------------------------------------------------
    -- (round 5, L5) Permanent per-step timers of the TTS-side work: AgentLink.perf = { [step] = { n, total, max,
    -- worst = { { ms, what }, ... the 5 worst } } (ms; `what` the decision type). Cheap (two clock reads a step), on by
    -- default, session memory only (onSave never carries AgentLink), read live with one exec of
    -- AgentLink.perf_report(), and sent to the bridge with the game's end. Steps: index (the function-name index),
    -- capture.index / capture.freeze / capture.encode / capture.finish (each frame of a capture by what it did; and
    -- capture.over_budget: a step past SN.STEP_MS), post (the envelope's join and the post), reply.decode /
    -- reply.writeback / reply.rows / reply.shown / reply.parked (the /snapshot reply's frames), poll.decode,
    -- poll.writeback, poll.reply (its item), answer (Bot.remote_answer: the row's delivery), query.local (mirror off),
    -- journal (the view's journal observers), and Bot.tick by seat: tick.remote (the agent seat's item: waiting for its
    -- rows or its answer), tick.handover (the built-in bot answering one of the agent seat's decisions), tick.other
    -- (the other seat's own bot), tick.none (no decision of either seat).
    -- ---------------------------------------------------------------------
    AL.PERF_ON = true
    AL.perf = AL.perf or {}
    AL.PERF_WORST = 5

    ---The timers' clock (seconds; TTS's os.time is fractional, about 1 ms). A harness may give a finer one.
    function AL.perf_clock()
        return AL._clock()
    end

    ---A step begins: its start, or nil when the timers are off or there is no clock.
    function AL.perf_t0()
        if not AL.PERF_ON then
            return nil
        end
        local ok, t = pcall(AL.perf_clock)
        return (ok and type(t) == "number") and t or nil
    end

    ---Add one measured step.
    function AL.perf_add(name, ms, what)
        local e = AL.perf[name]
        if not e then
            e = { n = 0, total = 0, max = 0, worst = {} }
            AL.perf[name] = e
        end
        e.n = e.n + 1
        e.total = e.total + ms
        if ms > e.max then
            e.max = ms
        end
        local w = e.worst
        if #w < AL.PERF_WORST or ms > w[#w][1] then
            w[#w + 1] = { ms, tostring(what or "-") }
            table.sort(w, function(a, b)
                return a[1] > b[1]
            end)
            while #w > AL.PERF_WORST do
                w[#w] = nil
            end
        end
    end

    ---A step that began at `t0` (AL.perf_t0) ends now.
    function AL.perf_end(name, t0, what)
        if not t0 then
            return
        end
        local ok, t = pcall(AL.perf_clock)
        if ok and type(t) == "number" then
            AL.perf_add(name, math.max(0, (t - t0) * 1000), what)
        end
    end

    ---The decision type in front of the seat now (a step's `what`). (S178 round 8, VERIFY8 H2 / M-C) only the agent
    ---seat's own decision is named; any other seat's is "other" (the timers go to the bridge in the game's /bye)
    function AL.perf_what()
        local d = State and State.pending_decision
        if type(d) ~= "table" then
            return "-"
        end
        if d.player_key ~= AL.SEAT then
            return "other"
        end
        return type(d.type) == "string" and d.type or "-"
    end

    ---Every timer in one string, the largest total first.
    ---@return string
    function AL.perf_report()
        local names = {}
        for k in pairs(AL.perf) do
            names[#names + 1] = k
        end
        table.sort(names, function(a, b)
            local ta, tb = AL.perf[a].total, AL.perf[b].total
            if ta ~= tb then
                return ta > tb
            end
            return a < b
        end)
        local lines = {}
        for _, k in ipairs(names) do
            local e = AL.perf[k]
            local ws = {}
            for i, x in ipairs(e.worst) do
                ws[i] = string.format("%.0f %s", x[1], x[2])
            end
            lines[#lines + 1] = string.format(
                "%s n=%d total=%.0fms avg=%.2fms max=%.0fms worst: %s",
                k,
                e.n,
                e.total,
                e.total / math.max(1, e.n),
                e.max,
                table.concat(ws, ", ")
            )
        end
        return table.concat(lines, "\n")
    end

    function AL.perf_reset()
        AL.perf = {}
    end

    ---Bot._on_timer's hook, before a tick: which seat's work this tick is.
    function AL.tick_tag()
        local d = State and State.pending_decision
        local pk = type(d) == "table" and d.player_key or nil
        if pk == nil then
            return "none"
        end
        if pk == AL.SEAT and State.is_remote and State.is_remote(pk) then
            return "remote"
        end
        return "other"
    end

    ---After the tick: `ret` is Bot.tick's word ("remote" while it only watched the agent seat's item).
    function AL.tick_end(t0, tag, ret)
        if tag == "remote" and ret ~= "remote" then
            tag = "handover"
        end
        AL.perf_end("tick." .. tostring(tag), t0, AL.perf_what())
    end

    -- ---------------------------------------------------------------------
    -- S399, the Deck Workshop's link (scripts/agent_bridge/http_adapter.py /workshop and /workshop_result; the agent
    -- answers through the connector's `workshop` tool). Its own lane, apart from the game's: one request in flight at
    -- a time, never the game pump, no game id, no hello. AL.workshop_ask posts the request, then asks for its result
    -- (the connector holds each ask up to 15 s while the agent works) until it is done, refused, failed or the
    -- Workshop closes (AL.workshop_cancel; fix round: it posts /workshop_cancel for a request that was sent, and every
    -- req_id carries this VM's tag). The reply is data: decoded over frames, bounded, every field type-checked;
    -- nothing here starts, stops or changes a game, and the mod checks any deck again itself (WorkshopBuild.check).
    -- The token is the pairing's (the Workshop opens after it, AL._on_paired_analysis).
    -- ---------------------------------------------------------------------

    ---The biggest /workshop_result reply decoded (the connector's own bound is the same).
    AL.MAX_WORKSHOP_REPLY = 24 * 1024
    ---A /workshop reply's bound (it is a few fields).
    AL.MAX_WORKSHOP_ACK = 4096
    ---Seconds a request may stay pending before the Workshop gives up waiting for the agent.
    AL.WORKSHOP_TIMEOUT_S = 600
    ---Seconds between two asks for the result (each ask is itself held up to 15 s by the connector).
    AL.WORKSHOP_GAP_S = 1
    ---Back-off after a network failure, by consecutive failure; after the last one the request has failed.
    AL.WORKSHOP_BACKOFF_S = { 2, 4, 8, 15 }
    ---Seconds a request may stay without its callback before it counts as a network failure.
    AL.WORKSHOP_STALL_S = 45
    ---The analysis sent is kept under this many characters of JSON (the connector refuses more than 8000).
    AL.WORKSHOP_ANALYSIS_MAX = 7800
    ---What the Workshop's agent line says (AL.workshop_text picks one for a state).
    AL.WORKSHOP_TEXT = {
        sent_listening = "Your agent is reading the deck...",
        sent_not_listening = "Your agent is not listening. In your Claude chat, ask it to open the Deck Workshop.",
        pending = "Your agent is working on the analysis and a counter deck...",
        pending_retry = "Your agent is correcting its answer...",
        done = "Your agent's analysis and counter deck are in.",
        refused = "Your agent's answer did not pass the deck checks. The analysis shown is the game's own.",
        failed = "Your agent could not be reached. The analysis shown is the game's own.",
        not_paired = "Not paired with your agent. Go back to the menu and open the Deck Workshop again to pair.",
        timeout = "No answer from your agent after 10 minutes. The analysis shown is the game's own.",
        bad_request = "The connector could not read this deck. The analysis shown is the game's own.",
    }

    ---The Workshop lane's state. n: the last request number (req_id "w" .. n .. "-" .. this VM's tag; never reset in a
    ---VM); epoch: bumped by every ask and cancel (a callback or timer of an older one does nothing); active: polling
    ---for req_id; serial: the request in flight (a late callback of an abandoned one is dropped); sent: the req_id
    ---posted and not cancelled yet (AL.workshop_cancel tells the connector).
    AL.ws = AL.ws or { n = 0, epoch = 0, serial = 0 }
    AL.ws.active = false

    ---(Fix round) a short tag of this Lua VM's token (AL.VM), for the req_id: a TTS reload starts the count at 1
    ---again, and "w1" of the new VM must never be the old "w1" (an old answer accepted for a new deck). Base 36 of a
    ---hash of AL.VM, at most 7 characters of [0-9a-z].
    ---@return string
    function AL._ws_vm_tag()
        local v = tostring(AL.VM or "")
        local h = 5381
        for i = 1, #v do
            h = (h * 33 + v:byte(i)) % 2147483647
        end
        local digits = "0123456789abcdefghijklmnopqrstuvwxyz"
        local out = ""
        repeat
            local d = h % 36
            out = digits:sub(d + 1, d + 1) .. out
            h = (h - d) / 36
        until h < 1
        return out
    end

    ---The Workshop's clock (seconds; os.time is fractional in TTS). Specs stub it.
    ---@return number
    function AL._ws_now()
        local ok, t = pcall(function()
            return os.time()
        end)
        return (ok and tonumber(t)) or 0
    end

    ---Is this session paired with a token the Workshop can use?
    ---@return boolean
    function AL.workshop_paired()
        return AL.paired()
    end

    ---The text of the Workshop's agent line for `state` ("sent", "pending", "done", "refused", "failed") and its data.
    ---@param state string
    ---@param data table|nil
    ---@return string
    function AL.workshop_text(state, data)
        local T = AL.WORKSHOP_TEXT
        data = type(data) == "table" and data or {}
        if state == "sent" or (state == "pending" and data.agent_listening == false and (data.attempts or 0) == 0) then
            return data.agent_listening and T.sent_listening or T.sent_not_listening
        end
        if state == "pending" then
            return (data.attempts or 0) > 0 and T.pending_retry or T.pending
        end
        if state == "failed" then
            return T[data.reason or ""] or T.failed
        end
        return T[state] or T.failed
    end

    local function ws_str(v, cap)
        if type(v) ~= "string" then
            return nil
        end
        return v:sub(1, cap or 300)
    end

    local function ws_lines(v, most, cap)
        local out = {}
        if type(v) ~= "table" then
            return out
        end
        for i = 1, most do
            local s = ws_str(v[i], cap)
            if s then
                out[#out + 1] = s
            end
        end
        return out
    end

    local function ws_count(v)
        local n = tonumber(v)
        if n and n >= 1 and n <= 50 and n == math.floor(n) then
            return n
        end
        return nil
    end

    ---S414: the most card names a side of the player's counter edits sent (the connector's own bound is the same).
    AL.WORKSHOP_EDITS_MAX = 30
    AL.WORKSHOP_EDIT_KINDS = { built = true, community = true, ranked = true }

    ---S414: the player's edits of the built counter as the request sends them (AnalyserUI._counter_edits): { seeker,
    ---from_kind ("built" | "community" | "ranked"), from_name, added = { [name] = copies }, removed = { ... } }, each
    ---name a text of at most 80 characters, copies 1 to 50, at most AL.WORKSHOP_EDITS_MAX names a side (by name);
    ---other fields dropped. nil when there is nothing to send (no table, a wrong kind, no Seeker, no card on either
    ---side). The caller's table is not changed.
    ---@return table|nil
    function AL._workshop_edits(e)
        if type(e) ~= "table" or type(e.seeker) ~= "string" or #e.seeker > 20 then
            return nil
        end
        if not AL.WORKSHOP_EDIT_KINDS[e.from_kind] then
            return nil
        end
        local function side(t)
            local names = {}
            for k, v in pairs(type(t) == "table" and t or {}) do
                if type(k) == "string" and k ~= "" and #k <= 80 and ws_count(v) then
                    names[#names + 1] = k
                end
            end
            table.sort(names)
            local out = {}
            for i = 1, math.min(#names, AL.WORKSHOP_EDITS_MAX) do
                out[names[i]] = ws_count(t[names[i]])
            end
            return out, math.min(#names, AL.WORKSHOP_EDITS_MAX)
        end
        local added, na = side(e.added)
        local removed, nr = side(e.removed)
        if na + nr == 0 then
            return nil
        end
        return {
            seeker = e.seeker,
            from_kind = e.from_kind,
            from_name = ws_str(e.from_name, 80),
            added = added,
            removed = removed,
        }
    end

    ---A "done" reply as the Workshop reads it: { analysis = { well, open, comment, swaps = { { out = {name, n},
    ---["in"] = {name, n} } } } (each pair also as .name / .n), counter = { seeker, based_on, name, kind, cards =
    ---{ [name] = n }, why, uses = { [name] = line } (S409) } }; either part nil when the agent left it out. Fields
    ---of the wrong type are dropped.
    ---@param r table
    ---@return table
    function AL._workshop_done_data(r)
        local out = { req_id = ws_str(r.req_id, 64) }
        local a = r.analysis
        if type(a) == "table" then
            local swaps = {}
            if type(a.swaps) == "table" then
                for i = 1, 4 do
                    local s = a.swaps[i]
                    if type(s) == "table" then
                        local on, oc = ws_str(s.out_card, 80), ws_count(s.out_n)
                        local inn, ic = ws_str(s.in_card, 80), ws_count(s.in_n)
                        if on and oc and inn and ic then
                            swaps[#swaps + 1] = {
                                out = { on, oc, name = on, n = oc },
                                ["in"] = { inn, ic, name = inn, n = ic },
                            }
                        end
                    end
                end
            end
            out.analysis = {
                well = ws_lines(a.well, 2, 90),
                open = ws_lines(a.open, 2, 90),
                comment = ws_str(a.comment, 240) or "",
                swaps = swaps,
            }
        end
        local c = r.counter
        if type(c) == "table" and type(c.cards) == "table" then
            local cards, total = {}, 0
            for k, v in pairs(c.cards) do
                local nm, n = ws_str(k, 80), ws_count(v)
                if nm and n and total < 100 then
                    cards[nm] = n
                    total = total + n
                end
            end
            -- (S409 fix round) the agent's use line of each card it adds: a card of this list, a line of at most 140
            local uses, nuses = {}, 0
            if type(c.uses) == "table" then
                for k, v in pairs(c.uses) do
                    local nm, line = ws_str(k, 80), ws_str(v, 140)
                    if nm and line and cards[nm] and nuses < 60 then
                        uses[nm] = line
                        nuses = nuses + 1
                    end
                end
            end
            out.counter = {
                seeker = ws_str(c.seeker, 20),
                based_on = tonumber(c.based_on) or ws_str(c.based_on, 80),
                name = ws_str(c.name, 80),
                kind = ws_str(c.kind, 20),
                cards = cards,
                why = ws_lines(c.why, 3, 90),
                uses = uses,
            }
        end
        return out
    end

    ---One POST of the Workshop's lane (never the game's lanes, never bound to the link generation: a re-pairing keeps
    ---it; AL.workshop_cancel and a newer ask drop it by the epoch). `cb(status, reply)` runs once: status 0 for a
    ---network failure; reply nil for a body that is too big or not JSON (`big`: decoded over frames).
    local function ws_send(route, body, cap, big, cb)
        local ws = AL.ws
        ws.serial = ws.serial + 1
        local serial, epoch = ws.serial, ws.epoch
        local done = false
        local wchain = nil
        local function finish(status, reply)
            if done or serial ~= ws.serial or epoch ~= ws.epoch then
                return
            end
            done = true
            ws.inflight = nil
            if wchain and wchain.live then
                AL._chain_end(wchain)
            end
            local ok, err = pcall(cb, status, reply)
            if not ok then
                AL.stats.errors = AL.stats.errors + 1
                AL._note_error(err)
            end
        end
        ws.inflight = serial
        local headers = { ["Content-Type"] = "application/json" }
        if token then
            headers.Authorization = "Bearer " .. token
        end
        body.protocol = AL.PROTOCOL
        body.vm = AL.VM
        local okb, data = pcall(AL.encode, body)
        if not okb then
            finish(0, nil)
            return
        end
        -- a callback that never comes counts as a network failure (the lane is never stuck)
        local function watch()
            if ws.inflight == serial and epoch == ws.epoch then
                finish(0, nil)
            end
        end
        wchain = AL._later("workshop_watch", AL.WORKSHOP_STALL_S, watch, { on_gen = watch })
        AL.stats.requests = AL.stats.requests + 1
        local okw = pcall(function()
            WebRequest.custom(AL.BASE .. route, "POST", true, data, headers, function(req)
                -- (S410) any answer: the connector's address is allowed
                pcall(AL._host_answered)
                local status, text = 0, nil
                pcall(function()
                    local code = tonumber(req.response_code)
                    if code and code > 0 then
                        status = code
                    end
                    text = req.text
                end)
                if type(text) ~= "string" or #text == 0 or #text > cap then
                    finish(status, nil)
                    return
                end
                if not big then
                    finish(status, AL.decode(text))
                    return
                end
                -- over frames, as a big /poll reply (AL.decode_async)
                local dec = AL.decode_async(text)
                local c = AL._chain("workshop_decode", function()
                    finish(status, nil)
                end, nil, nil)
                local function more()
                    if serial ~= ws.serial or epoch ~= ws.epoch then
                        AL._chain_end(c)
                        return
                    end
                    local okd, fin, v = pcall(dec.step)
                    if not okd then
                        AL._chain_end(c)
                        finish(status, nil)
                        return
                    end
                    if not fin then
                        AL._frame(c, more)
                        return
                    end
                    AL._chain_end(c)
                    finish(status, v)
                end
                more()
            end)
        end)
        if not okw then
            finish(0, nil)
        end
    end

    local function ws_tell(state, data)
        local ws = AL.ws
        ws.last = state
        if type(ws.on_state) == "function" then
            local ok, err = pcall(ws.on_state, state, data or {})
            if not ok then
                AL.stats.errors = AL.stats.errors + 1
                AL._note_error(err)
            end
        end
    end

    local function ws_finish(state, data)
        AL.ws.active = false
        ws_tell(state, data)
    end

    local function ws_failed(reason, why)
        ws_finish("failed", { reason = reason, why = why })
    end

    ---The lane's one timer: `fn` after `seconds`, while this request is still the one waited for. A new link
    ---generation (a re-pairing) ends AL._later's timer: it is set again under the new generation, never run at once
    ---(the old token is still held while the bump's outcomes run).
    local function ws_later(seconds, fn)
        local ws = AL.ws
        local epoch = ws.epoch
        local function live()
            return epoch == ws.epoch and ws.active
        end
        ws.timer = AL._later("workshop_timer", seconds, function()
            if live() then
                fn()
            end
        end, {
            on_gen = function()
                if live() then
                    ws_later(seconds, fn)
                end
            end,
        })
    end

    ---A network failure of the lane: retried after the next back-off, else the request has failed.
    local function ws_retry(again)
        local ws = AL.ws
        ws.fails = (ws.fails or 0) + 1
        if ws.fails > #AL.WORKSHOP_BACKOFF_S then
            ws_failed("failed", "the connector does not answer")
            return
        end
        ws_later(AL.WORKSHOP_BACKOFF_S[ws.fails], again)
    end

    ---The analysis as sent: the caller's table when its JSON is short enough, else without the per-class card lists,
    ---else none (an empty table encodes as [], which the connector reads as none).
    local function ws_analysis(a)
        if type(a) ~= "table" then
            return {}
        end
        local ok, text = pcall(AL.encode, a)
        if ok and #text <= AL.WORKSHOP_ANALYSIS_MAX then
            return a
        end
        local slim = {}
        for k, v in pairs(a) do
            slim[k] = v
        end
        if type(a.classes) == "table" then
            local cl = {}
            for k, v in pairs(a.classes) do
                cl[k] = type(v) == "table" and { copies = v.copies } or v
            end
            slim.classes = cl
        end
        ok, text = pcall(AL.encode, slim)
        if ok and #text <= AL.WORKSHOP_ANALYSIS_MAX then
            return slim
        end
        return {}
    end

    local ws_poll = nil

    ---The next ask for the result, AL.WORKSHOP_GAP_S later (unless the request has timed out).
    local function ws_next()
        local ws = AL.ws
        if AL._ws_now() - (ws.t0 or 0) > AL.WORKSHOP_TIMEOUT_S then
            ws_failed("timeout", "the agent did not answer in time")
            return
        end
        ws_later(AL.WORKSHOP_GAP_S, function()
            ws_poll()
        end)
    end

    ---One /workshop_result reply.
    local function ws_result(status, r)
        local ws = AL.ws
        if not ws.active then
            return
        end
        if status == 401 then
            ws_failed("not_paired", "the connector no longer knows this table")
            return
        end
        if status == 0 or status >= 500 or type(r) ~= "table" then
            if status > 0 and status < 500 and type(r) ~= "table" then
                ws_failed("failed", "the connector's reply could not be read")
                return
            end
            ws_retry(ws_poll)
            return
        end
        ws.fails = 0
        if r.req_id ~= ws.req_id then
            -- a reply for another request (a stale one): dropped, asked again
            ws_next()
            return
        end
        if r.state == "done" then
            ws_finish("done", AL._workshop_done_data(r))
            return
        end
        if r.state == "refused" then
            ws_finish("refused", { why = ws_lines(r.why, 12, 300) })
            return
        end
        if r.state ~= "pending" then
            ws_failed("failed", "the connector does not hold this request any more")
            return
        end
        local data = {
            agent_listening = r.agent_listening == true,
            attempts = tonumber(r.attempts) or 0,
            why = ws_lines(r.why, 12, 300),
        }
        local key = tostring(data.agent_listening) .. ":" .. tostring(data.attempts)
        if ws.told ~= key then
            ws.told = key
            ws_tell("pending", data)
        end
        ws_next()
    end

    ws_poll = function()
        local ws = AL.ws
        if not ws.active then
            return
        end
        if not token then
            if AL.state == "pairing" or AL.state == "unpaired" then
                -- a re-pairing under way: asked again once it has a token (the request's clock runs on)
                ws_next()
                return
            end
            ws_failed("not_paired", "this table is not paired")
            return
        end
        ws_send("/workshop_result", { req_id = ws.req_id }, AL.MAX_WORKSHOP_REPLY, true, ws_result)
    end

    ---Ask the agent for the Workshop's analysis and counter deck. `req` = { seeker, cards = { [name] = n }, analysis,
    ---candidates } (at most 3 sent; the tables are not changed). `on_state(state, data)` is called with "sent"
    ---(data.agent_listening, data.req_id), "pending" (agent_listening, attempts, why; when one of them changes),
    ---"done" (AL._workshop_done_data), "refused" (data.why) and "failed" (data.reason: "not_paired" | "failed" |
    ---"timeout" | "bad_request"; data.why). A newer ask replaces this one (its late replies are dropped).
    ---@param req table
    ---@param on_state function|nil
    ---@return string|nil req_id nil when nothing was sent (not paired: on_state got "failed")
    function AL.workshop_ask(req, on_state)
        local ws = AL.ws
        ws.epoch = ws.epoch + 1
        ws.on_state = on_state
        ws.active = true
        ws.fails = 0
        ws.told = nil
        ws.t0 = AL._ws_now()
        ws.n = ws.n + 1
        ws.req_id = "w" .. ws.n .. "-" .. AL._ws_vm_tag()
        req = type(req) == "table" and req or {}
        if not (token and AL.workshop_paired()) then
            ws_failed("not_paired", "this table is not paired")
            return nil
        end
        local cands = {}
        if type(req.candidates) == "table" then
            for i = 1, 3 do
                if req.candidates[i] ~= nil then
                    cands[#cands + 1] = req.candidates[i]
                end
            end
        end
        local body = {
            req_id = ws.req_id,
            seeker = req.seeker,
            cards = type(req.cards) == "table" and req.cards or {},
            analysis = ws_analysis(req.analysis),
            candidates = cands,
            -- (S414) the player's edits of the built counter, for the agent building the next one (nil: none)
            counter_edits = AL._workshop_edits(req.counter_edits),
        }
        local rid = ws.req_id
        local function send()
            ws.sent = rid
            ws_send("/workshop", body, AL.MAX_WORKSHOP_ACK, false, function(status, r)
                if not ws.active then
                    return
                end
                if status == 401 then
                    ws_failed("not_paired", "the connector no longer knows this table")
                    return
                end
                if status == 0 or status >= 500 then
                    ws_retry(send)
                    return
                end
                if type(r) ~= "table" or r.ok ~= true or r.req_id ~= rid then
                    local why = type(r) == "table" and ws_str(r.error, 300) or nil
                    ws_failed("bad_request", why or ("the connector refused the request (" .. tostring(status) .. ")"))
                    return
                end
                ws.fails = 0
                ws_tell("sent", { agent_listening = r.agent_listening == true, req_id = rid })
                ws_poll()
            end)
        end
        send()
        return rid
    end

    ---The Workshop closed (or the deck changed and a new ask follows): nothing more is sent or told for the request.
    ---(Fix round) a request that was posted is cancelled at the connector too (POST /workshop_cancel {req_id}, once):
    ---the agent is told there is no open request, and a game's hello finds none pending. Its reply is not read.
    function AL.workshop_cancel()
        local ws = AL.ws
        if ws.timer and ws.timer.live then
            AL._chain_end(ws.timer)
        end
        ws.timer = nil
        ws.epoch = ws.epoch + 1
        ws.active = false
        ws.on_state = nil
        ws.inflight = nil
        local sent = ws.sent
        ws.sent = nil
        if sent and token then
            ws_send("/workshop_cancel", { req_id = sent }, AL.MAX_WORKSHOP_ACK, false, function() end)
        end
    end

    ---Is a Workshop request still being waited for?
    ---@return boolean
    function AL.workshop_active()
        return AL.ws.active == true
    end

    ---AL.disarm's hook: the link (and its token) is gone; a request still waited for has failed.
    function AL._workshop_dropped()
        if AL.ws.active then
            ws_failed("not_paired", "the link to the agent was closed")
        end
        AL.ws.epoch = AL.ws.epoch + 1
    end

    ---(round 5, REVIEW5A G-H) the token of this Lua VM (a TTS load makes a new one): from the clock, the CPU clock
    ---and a counter, never a table address or an unseeded random (both repeat across loads).
    AL._vm_n = (AL._vm_n or 0) + 1
    function AL.vm_token()
        local t, c = 0, 0
        if os and os.time then
            t = tonumber(os.time()) or 0
        end
        if os and os.clock then
            c = tonumber(os.clock()) or 0
        end
        return string.format("%.3f-%.6f-%d", t, c, AL._vm_n)
    end
    AL.VM = AL.vm_token()
    if AgentSnapshot then
        AgentSnapshot.VM = AL.VM
    end
end
