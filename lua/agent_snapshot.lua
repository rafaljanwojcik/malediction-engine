-- Agent snapshot (S178 stage 3, phase I; docs/progress/phase_4l.md "Stage 3"): what the agent view's payload and
-- query builds read, taken at one remote decision (after its rows exist), as one JSON text the agent bridge loads into
-- a second Lua state holding the same engine code (scripts/agent_bridge/mirror_host.lua). TTS stays the only
-- authority; what the bridge's builds change in the view's and the bot's memory comes back as a write-back
-- (AgentSnapshot.apply_writeback), applied before anything in TTS reads it.
--
-- Both sides load this file: the mod captures (SN.begin / SN.step / SN.capture) and applies write-backs; the mirror
-- decodes (SN.decode), restores (SN.restore) and makes write-backs (SN.writeback).
--
-- The text is a table GRAPH (a table reached twice is one table on the far side):
--   { v = 2, code, seat, roots = { [path] = <val> }, tabs = [ [keys], [vals] ]... }
-- <val>: a string, a number, a boolean, { r = i } (table i), { f = "Module.field" } (a module function, found by name
-- on the far side), { f = false } (a closure: the far side gets a stub that counts its calls and faults), { x = "inf"
-- | "-inf" | "nan" }, { t = sig } (a table the far side holds from an earlier snapshot of this game: the terrain).
--
-- Lean (always): constants (UPPER_CASE fields), caches (SN.CACHES, SN.SUBSKIP) and the event handler set are not
-- shipped (the far side has its own); function fields only where they differ from this module's load-time ones
-- (SN.baseline); the journal's lines only from the agent seat's cursor; the terrain once per game (SN.terrain_sig).
-- Redacted (always, by path at the capture's instant: SN.redaction): the opponent's hand and deck as
-- placeholders of the same count, the seat's own deck as a sorted list (its order is hidden from the seat
-- too), the relic deck as placeholders, the opponent's face-down bid card dropped, and what a card let the
-- opponent alone look at (AgentView.private[opp]) dropped. State.undo_snapshot and State._decision_queue are not
-- in SN.ALLOW: they never ship (round 7, REVIEW7A L-G; spec s178_r7a L-G1). Bot memory of the other seat is never
-- shipped (SN.redaction's seat rule).
--
-- Consistent by construction: the first step copies everything shipped at one instant (a private graph); the later
-- steps encode the copy, time-budgeted (opts.clock), and the text is assembled in chunks.
--
-- Lua 5.2 / MoonSharp: no require, io, os or debug; one do-block; `local x = nil` in loops.

AgentSnapshot = {}
do
    local SN = AgentSnapshot
    SN.VERSION = 2
    ---The engine code stamp (scripts/build_lua.py writes the sha256 of lua/_build_order.txt's files here); the bridge
    ---mirrors only a mod whose stamp equals its own.
    SN.CODE = SN.CODE or nil
    SN.PLACEHOLDER = "(hidden card)"

    ---The runtime state roots ("X.*": every data field of global X). The S178 discovery runs (fields that change
    ---while an agent game is played) and the fidelity runs fixed this list.
    SN.ROOTS = {
        "State.*",
        "Bot.*",
        "AgentView.*",
        "Engagement.*",
        "Phases.*",
        "Movement.*",
        "Bridge.*",
        "Placement.*",
        "Geometry.*",
        "Turns.*",
        -- the open spell frames a prompt inside a resolution reads (AB.spell_frame: "your own spell")
        "ResolutionStack.*",
        -- single fields of modules that are otherwise load-time code: the state of a resolution under way (a held
        -- hit, a lethal context, a penance, open spell tails, loans and holds); written again after the mirror's
        -- rehydrate, which resets some of them (EffectRegistry._suspended / _open_loans)
        "Combat._penance",
        "Combat._lethal_ctx",
        "Combat._lethal_caster", -- S236: the casting seat of a lethal spell hit
        "Combat._die_override",
        "Combat._die_override_persist",
        "Spells._open_tails",
        "Spells._leaving",
        "Legacies._entrap_restores",
        "Legacies._last_wail_active",
        "Legacies._chain_sources",
        "Actions._saved_activation",
        "EffectRegistry._hp_hold",
        "EffectRegistry._hp_pending",
        "EffectRegistry._suspended",
        "EffectRegistry._open_loans",
        "EffectRegistry._health_follows_hp",
        "EffectRegistry._hp_silent",
    }
    ---Tables never shipped wherever they are reached (the far side has its own: its load and the rehydrate).
    SN.DROP = { "Events._handlers", "Events._handlers_by_source", "Events._sort_cache", "Setup._pristine_events" }
    ---Root fields the far side rebuilds as it goes (no build's answer depends on them: measured).
    SN.CACHES = {
        Geometry = { _offset_cache = true, _offset_cache_n = true, _dilation_cache = true },
        Bot = {
            _terrain_search = true,
            _last_terrain_search = true,
            _eval_cache = true,
            _last_eval = true,
            -- (S250 fix round) the charge aid's answers for one open Movement query memo (and its full-search budget):
            -- a build opens its own memo, so a kept one is never read by it (identity-checked) -- the far side's own
            _side_memo = true,
        },
        -- the view's own caches: keyed by the decision state since S178 (AB.state_key), so a fresh one answers the
        -- same as one kept from an earlier build of the same state
        AgentView = {
            _exp_cache = true,
            _closed_cache = true,
            _leave_cache = true,
            _sums_cache = true,
            -- the base radii, per game (AB._radii_game: rebuilt for a new State.players)
            _radii = true,
            _radii_game = true,
            -- (round 3, found by RA-8) the identity of the game AV.install armed for (a State.players table): only
            -- AV.install reads it; never shipped -- a stale one is the LAST game's players, hands unredacted
            _game = true,
        },
        -- (S246) _charge_dodge_last: the last charge dodge search's counters, read by specs only
        Movement = { _last_path_stats = true, _charge_dodge_last = true },
    }
    ---Fields inside shipped tables that are caches too (parent path, key).
    SN.SUBSKIP = {
        { "Bot._PP", "dp_pts_cache" },
        { "Bot._H", "memo" },
        { "Bot._PP", "_card_roles_cache" },
        -- (S178 round 8, M-B audit) the remote seat's counters and watch that move when the OTHER seat's prompt takes
        -- the front (a stale capture's re-send: sends; a stale answer: stale, stale_resends; the re-raise test that
        -- reads the resolve count: refused, w = { seq_before, seq_after }; frame counts: ticks, wait). No build reads
        -- them (TTS's own tick does): they never ship
        { "Bot._remote", "sends" },
        { "Bot._remote", "stale" },
        { "Bot._remote", "refused" },
        -- (S180) the remote seat's own-answer count (its re-raise test): TTS's own tick reads it, no build does
        { "Bot._remote", "own" },
        { "Bot._remote.cur", "w" },
        { "Bot._remote.cur", "stale_resends" },
        { "Bot._remote.cur", "ticks" },
        { "Bot._remote.cur", "wait" },
    }
    ---UPPER_CASE fields that are runtime state all the same.
    SN.KEEP_CONST = {
        ["Bot.PACE_TICKS"] = true,
        ["Bot.TUNE_OFF"] = true,
        ["Placement.STAGES"] = true,
        ["AgentView.J"] = true,
        ["AgentView.C"] = true,
        -- (round 5, L3) set by AV.install in TTS: the mod's deploy door carries a standee, so a deploy point is
        -- listed and checked with every base it may measure (AB.place_radii); the mirror never runs AV.install
        ["AgentView.STANDEE_PLACE"] = true,
    }
    ---Tables whose live address (tostring) the engine builds keys from (bot.lua PP.game_token / _sample_epoch:
    ---tostring(State.units); the deploy-point cache key: tostring(State.deploy_state); _decision_key: tostring(act)):
    ---always mapped, so a key the mirror makes is the key TTS would make.
    SN.ADDRESSED = {
        "State.units",
        "State.deploy_state",
        "State.current_activation",
        "State.deployment_zone.player1",
        "State.deployment_zone.player2",
    }

    ---(round 4, F-D) the view's and the bot's memories of the agent seat that no code inside TTS reads or writes while
    ---the mirror is on (REPORT_round4.txt, the census): never captured, never written back. The mirror keeps them
    ---itself across its loads (SN.owned_stash / SN.owned_put: the identity tokens in them re-bound to each new load),
    ---and starts them from its own boot values in a new session or when the mod's VM changes (a TTS load: SN.VM).
    ---(round 5, REVIEW5A G-G) one owner per path: the only TTS-owned fields inside a mirror-owned table (captured
    ---every time as their own root; the mirror takes them at every load and may write them back).
    SN.TTS_OWNED_FIELDS = { ["AgentView.cur.staged_idx"] = "~staged_idx" }

    ---(round 5, G-G) the mirror, at every load: each TTS-owned field takes TTS's captured value (nil when none).
    function SN.adopt_tts_owned(g)
        local roots = type(g) == "table" and type(g.roots) == "table" and g.roots or {}
        if AgentView and type(rawget(AgentView, "cur")) == "table" then
            local si = roots["~staged_idx"]
            AgentView.cur.staged_idx = type(si) == "number" and si or nil
        end
        if AgentView then
            local ls = roots["~looked_still"]
            AgentView._looked_still = type(ls) == "string" and ls or nil
            -- (round 6, J-B) the seat's own open look at its deck's top (Hunter's Sense)
            local pt = roots["~peek_top"]
            AgentView._peek_top = type(pt) == "string" and pt or nil
        end
    end
    SN.MIRROR_OWNED = {
        "AgentView.cur",
        "AgentView.C",
        "AgentView.mastery_hist",
        "AgentView.husk_seen",
        "AgentView._stage_next",
        "AgentView._stage_no",
        "AgentView._decks",
        "AgentView._place_listed_refused",
        "AgentView._std_said",
        "AgentView._lh_said",
        "AgentView._known_mark",
        "AgentView.log_mark",
        "AgentView._place_clash",
        "Bot._level_hits",
        "Bot._route_read",
        "Bot._route_hint",
        "Bot._PP.act_from",
        "Bot._PP.goal_lock",
        "Bot._PP.claim_walk",
        "Bot._PP.plan_dir",
        "Bot._PP.last_plan",
        "Bot._PP.joint_mem",
        "Bot._PP.s187_mem",
        "Bot._PP.block_mem",
        "Bot._PP.close_mem",
        "Bot._PP.bid_focus_of",
        "Bot._PP.bid_made",
        "Bot._M6S1.tried",
    }
    SN.OWNED = {}
    for _, p in ipairs(SN.MIRROR_OWNED) do
        SN.OWNED[p] = true
    end
    ---(round 4, F-D) this Lua VM's token: a TTS load is a new VM (its mirror-owned memory starts again).
    SN.VM = SN.VM or (tostring({}):gsub("^table: ", "") .. "-" .. tostring(math.random(1, 999999)))

    local function opp_of(seat)
        return seat == "player1" and "player2" or "player1"
    end

    -- (round 6 part two, P1c) a path's keys, split once per path string (the paths are the code's own constants; a
    -- pure function of the string; bounded: emptied past SN.STR_MEMO_MAX)
    SN.STR_MEMO_MAX = 4096
    local path_keys, path_keys_n = {}, 0
    local function keys_of(path)
        local ks = path_keys[path]
        if ks == nil then
            ks = {}
            for part in path:gmatch("[^%.]+") do
                -- (round 4, F-F) "#3": a numeric key (a definition's target_slots[3])
                local n = part:match("^#(%d+)$")
                ks[#ks + 1] = n and tonumber(n) or part
            end
            if path_keys_n >= SN.STR_MEMO_MAX then
                path_keys, path_keys_n = {}, 0
            end
            path_keys[path] = ks
            path_keys_n = path_keys_n + 1
        end
        return ks
    end
    -- (and the few pattern tests the freeze makes on constant strings: memoised by string the same way)
    local str_tests, str_tests_n = {}, 0
    local function str_test(kind, s, fn)
        local m = str_tests[kind]
        if m == nil then
            m = {}
            str_tests[kind] = m
        end
        local r = m[s]
        if r == nil then
            r = fn(s)
            if str_tests_n >= SN.STR_MEMO_MAX then
                str_tests, str_tests_n = {}, 0
                m = {}
                str_tests[kind] = m
            end
            m[s] = r
            str_tests_n = str_tests_n + 1
        end
        return r
    end
    local function T_AGV(x)
        return x:find("^agent_view") ~= nil
    end
    local function T_BOT(x)
        return x:find("^Bot%.") ~= nil
    end
    local function T_ROOT(x)
        return x:match("^([%w_]+)%.%*$") or false
    end
    local function T_STAR(x)
        return x:find("%*$") ~= nil
    end
    local function path_get(path)
        local cur = _G
        local ks = keys_of(path)
        for i = 1, #ks do
            if type(cur) ~= "table" then
                return nil
            end
            cur = rawget(cur, ks[i])
        end
        return cur
    end
    SN.path_get = path_get

    -- -----------------------------------------------------------------------
    -- Function names: a module function is found again by name on the far side ("Module.fn" first).
    -- -----------------------------------------------------------------------
    local fn_index = nil

    ---(round 4, F-F) the function-name index, breadth first and to full depth: every table reachable from a global
    ---module (string keys, and whole-number keys as "#n": a definition's target_slots[i].position_filter) is expanded
    ---once, at the shallowest depth it is reached at, and a function takes the first (shortest) path's name. Cycle-safe
    ---(each table once); tables with a metatable are not walked (a weak cache, a sentinel). Resumable: `step(n)`
    ---expands n tables (the mod runs it over frames at the pairing, never as one long call).
    local function fn_index_job()
        local idx = {}
        local names = {}
        for g, v in pairs(_G) do
            if
                type(g) == "string"
                and type(v) == "table"
                and g ~= "_G"
                and g ~= "package"
                and g ~= "AgentSnapshot"
                and g:sub(1, 1) ~= "~"
            then
                names[#names + 1] = g
            end
        end
        table.sort(names)
        -- keys in one order on both sides (a function reached by two paths of the same depth takes the same name in
        -- TTS and in the mirror, whatever each runtime's pairs order)
        local function key_before(a, b)
            local ta, tb = type(a), type(b)
            if ta ~= tb then
                return ta < tb
            end
            return a < b
        end
        -- (round 6, P1d) resumable from the very start: depth 0 (a module's own functions, module by module) and
        -- the breadth-first walk both run in step(n) under a WORK budget (entries read: a module's or a table's
        -- keys), so neither the depth-0 pass over every module (one 431 ms slice in TTS) nor 60 big tables share a
        -- step. The order of every assignment is the one-call build's: the same index.
        local ni = 1
        -- (the queue's length is kept apart: a dequeued slot is cleared, and # of a list with holes is no length)
        local seen, queue, qh, qn = {}, {}, 1, 0
        local queued = false
        local job = { idx = idx, tables = 0 }
        function job.step(n)
            local work = 0
            -- depth 0 first: a module's own function is named by its module
            while ni <= #names do
                if n and work >= n then
                    return false
                end
                local g = names[ni]
                ni = ni + 1
                for k, v in pairs(_G[g]) do
                    work = work + 1
                    if type(k) == "string" and type(v) == "function" and idx[v] == nil then
                        idx[v] = g .. "." .. k
                    end
                end
            end
            if not queued then
                queued = true
                for _, g in ipairs(names) do
                    local t = _G[g]
                    -- (the game's state is no module: a function found in it is a closure of the live game, never
                    -- named)
                    if not seen[t] and g ~= "State" then
                        seen[t] = true
                        qn = qn + 1
                        queue[qn] = { t, g }
                    end
                end
            end
            while qh <= qn do
                if n and work >= n then
                    return false
                end
                local e = queue[qh]
                queue[qh] = nil
                qh = qh + 1
                job.tables = job.tables + 1
                local t, path = e[1], e[2]
                local keys = {}
                for k in pairs(t) do
                    local tk = type(k)
                    if tk == "string" or (tk == "number" and k == math.floor(k) and k >= 0 and k < 1e9) then
                        keys[#keys + 1] = k
                    end
                end
                work = work + 1 + #keys
                table.sort(keys, key_before)
                for _, k in ipairs(keys) do
                    local v = rawget(t, k)
                    local tk = type(k)
                    local seg = nil
                    if tk == "string" then
                        seg = k
                    elseif tk == "number" and k == math.floor(k) and k >= 0 and k < 1e9 then
                        seg = "#" .. string.format("%d", k)
                    end
                    if seg then
                        local tv = type(v)
                        if tv == "function" then
                            if idx[v] == nil then
                                idx[v] = path .. "." .. seg
                            end
                        elseif tv == "table" and not seen[v] and getmetatable(v) == nil then
                            seen[v] = true
                            qn = qn + 1
                            queue[qn] = { v, path .. "." .. seg }
                        end
                    end
                end
            end
            return true
        end
        return job
    end

    local function build_fn_index()
        local job = fn_index_job()
        job.step(nil)
        return job.idx, job.tables
    end
    SN._fn_index_job = fn_index_job

    function SN.fn_name(f)
        if fn_index == nil then
            fn_index = build_fn_index()
        end
        return fn_index[f]
    end

    function SN.reset_fn_index()
        SN._class_memo = nil
        fn_index = nil
        SN._fn_job = nil
    end

    ---The function-name index, built now (specs, the mirror).
    function SN.prepare()
        fn_index = build_fn_index()
        SN._fn_job = nil
    end

    ---(round 4, F-F / F-C) the index's work per step of the mod's own build of it; (round 6, P1d) in entries read
    ---(the keys of the modules and tables it walks), no longer 60 whole tables.
    SN.INDEX_WORK_PER_STEP = 300

    ---(round 4, F-C) the mod: one step of the index build (started at the pairing, AgentLink runs it over frames); a
    ---capture's first steps finish it before they freeze. True when the index is ready.
    ---(round 5, H-G) is the function-name index built (no slice left to run)?
    function SN.index_ready()
        return fn_index ~= nil and SN._fn_job == nil
    end

    function SN.prepare_step(n)
        if fn_index ~= nil and SN._fn_job == nil then
            return true
        end
        if SN._fn_job == nil then
            fn_index = nil
            SN._fn_job = fn_index_job()
        end
        if SN._fn_job.step(n or SN.INDEX_WORK_PER_STEP) then
            fn_index = SN._fn_job.idx
            SN._fn_job = nil
            return true
        end
        return false
    end

    ---The load-time function fields of every root module (once, after the engine's load: the end of onLoad in the
    ---mod; the mirror after its own boot). A snapshot ships only the function fields that differ from these.
    ---(review B minor) the onLoad part only: about 0.5 ms plain. The function-name index (about 4 ms plain) is
    ---SN.prepare's, at the agent pairing: a game with no agent never pays for it.
    function SN.baseline()
        fn_index = nil
        SN._fn_job = nil
        SN._fnbase = {}
        for _, spec in ipairs(SN.ROOTS) do
            local g = spec:match("^([%w_]+)%.%*$")
            local mt = g and rawget(_G, g)
            if type(mt) == "table" then
                local b = {}
                for k, v in pairs(mt) do
                    if type(k) == "string" and type(v) == "function" then
                        b[k] = v
                    end
                end
                SN._fnbase[g] = b
            end
        end
        -- (round 5, REVIEW5A Z5a) the load-time UPPER_CASE data fields of the bot's module tables: only these ship as
        -- constants by name (a field assigned at run time is data: it needs a rule)
        SN._constbase = {}
        for path in pairs(SN.FIELD_RULES or {}) do
            if path:find("^Bot%._") then
                local t = path_get(path)
                if type(t) == "table" then
                    local b = {}
                    for k, v in pairs(t) do
                        if type(k) == "string" and k:find("^%u[%u%d_]*$") and type(v) ~= "function" then
                            b[k] = v
                        end
                    end
                    SN._constbase[path] = b
                end
            end
        end
    end

    -- -----------------------------------------------------------------------
    -- Text pieces
    -- -----------------------------------------------------------------------
    local ESC = { ['"'] = '\\"', ["\\"] = "\\\\", ["\n"] = "\\n", ["\r"] = "\\r", ["\t"] = "\\t" }
    -- (round 6, P1b) the escaped text of each short string, kept: a string the snapshot carries is mostly one it
    -- carried before (keys, card names), and in TTS every gsub / find copies its whole subject string (MoonSharp's
    -- KopiLua string library), so the encode paid a gsub per string per capture. Exact: esc is a pure function of the
    -- string. A module local (no snapshot or index walks it), emptied when it holds SN.ESC_MEMO_MAX strings.
    SN.ESC_MEMO_MAX = 20000
    SN.ESC_MEMO_LEN = 256
    local esc_memo, esc_n = {}, 0
    local function esc(s)
        local m = esc_memo[s]
        if m ~= nil then
            return m
        end
        local r = (
            s:gsub('[%c"\\]', function(c)
                -- (S411, checked live 2026-12-30) in TTS a character past Latin-1 (the em dash of an engine
                -- label) matches %c and reads as byte 63: it left as "\\u003f", a "?". Only a true control
                -- character is escaped; any other goes out as itself (TTS sends it as UTF-8).
                local b = c:byte()
                if not ESC[c] and b >= 32 and b ~= 127 then
                    return c
                end
                return ESC[c] or string.format("\\u%04x", c:byte())
            end)
        )
        if #s <= SN.ESC_MEMO_LEN then
            if esc_n >= SN.ESC_MEMO_MAX then
                esc_memo, esc_n = {}, 0
            end
            esc_memo[s] = r
            esc_n = esc_n + 1
        end
        return r
    end
    SN.esc = esc
    ---(round 6) the memo's size (specs, the live check)
    function SN.esc_memo_count()
        return esc_n
    end
    ---(round 7, K-E / C6) every string / number memo's size, and its entry points (specs bound each one)
    function SN._memo_counts()
        return { esc = esc_n, num = SN._num_memo_n(), addr = SN._addr_memo_n(), path = path_keys_n, str = str_tests_n }
    end
    SN._keys_of = keys_of
    SN._str_test = str_test

    SN.NUM_MEMO_MAX = 20000
    local num_memo, num_memo_n = {}, 0
    local function num(v)
        if v ~= v then
            return '{"x":"nan"}'
        elseif v == math.huge then
            return '{"x":"inf"}'
        elseif v == -math.huge then
            return '{"x":"-inf"}'
        end
        -- never tostring (MoonSharp prints 15 digits and "1E+21", PUC 5.2 14 and "1e+21"): integers by %d, the rest
        -- by %.17g (exact in both runtimes, measured live in TTS), -0 kept (review A minor)
        if v == 0 then
            -- (a table key cannot tell 0 from -0: never memoised)
            return (1 / v < 0) and "-0.0" or "0"
        end
        -- (round 6 part two, P1c) memoised by value (a pure function of the number; bounded, emptied when full)
        local m = num_memo[v]
        if m ~= nil then
            return m
        end
        if v == math.floor(v) and v > -1e15 and v < 1e15 then
            m = string.format("%d", v)
        else
            m = string.format("%.17g", v)
        end
        if num_memo_n >= SN.NUM_MEMO_MAX then
            num_memo, num_memo_n = {}, 0
        end
        num_memo[v] = m
        num_memo_n = num_memo_n + 1
        return m
    end
    SN.num = num
    function SN._num_memo_n()
        return num_memo_n
    end

    -- -----------------------------------------------------------------------
    -- The terrain signature: the pieces are shipped once per game, then named by this (count, each piece's guid,
    -- name, pose and region count); the far side keeps the pieces it decoded under it.
    -- -----------------------------------------------------------------------
    ---(review A minor) a signature of the pieces: count, and per piece its guid, name, owner, position, radius,
    ---size, texture, its footprint's origin, rotation and shape (polygons, point counts, first and last point), its
    ---regions (kind, point count) and its skills (terrain.lua's entries hold no rotation field of their own: the
    ---footprint carries the pose). A summary, not the whole text: it is taken at every capture's first step.
    function SN.terrain_sig()
        local tp = State.terrain_pieces
        if type(tp) ~= "table" then
            return nil
        end
        local out = { tostring(#tp) }
        local function pt(p)
            if type(p) ~= "table" then
                return "-"
            end
            return num(tonumber(p.x or p[1]) or 0) .. "," .. num(tonumber(p.z or p[3] or p[2]) or 0)
        end
        local function poly_sig(poly)
            if type(poly) ~= "table" then
                return "-"
            end
            local pts = poly.points or poly
            if type(pts) ~= "table" then
                return "?"
            end
            return tostring(#pts) .. ":" .. pt(pts[1]) .. ":" .. pt(pts[#pts])
        end
        for i, p in ipairs(tp) do
            if type(p) == "table" then
                local fp = type(p.footprint) == "table" and p.footprint or {}
                local polys = type(fp.polygons) == "table" and fp.polygons or {}
                local fps = {}
                for j, poly in ipairs(polys) do
                    fps[j] = poly_sig(poly)
                end
                local regs = {}
                for j, r in ipairs(type(p.regions) == "table" and p.regions or {}) do
                    regs[j] = type(r) == "table"
                            and (tostring(r.kind or r.type) .. ":" .. poly_sig(r.points or r.polygon))
                        or "?"
                end
                local sks = {}
                for j, sk in ipairs(type(p.skills) == "table" and p.skills or {}) do
                    sks[j] = type(sk) == "table" and (tostring(sk.name) .. ":" .. tostring(sk.level)) or tostring(sk)
                end
                out[#out + 1] = table.concat({
                    tostring(i),
                    tostring(p.guid),
                    tostring(p.card_name or p.name),
                    tostring(p.owner),
                    pt(p.position),
                    num(tonumber(p.radius) or 0),
                    tostring(p.size),
                    tostring(p.texture_url),
                    pt(fp.origin),
                    num(tonumber(fp.rotation_y) or 0),
                    table.concat(fps, "/"),
                    table.concat(regs, "/"),
                    table.concat(sks, "/"),
                }, "|")
            end
        end
        return table.concat(out, ";")
    end

    -- -----------------------------------------------------------------------
    -- World facts: the TTS objects the builds read (standee models, husks, unit standees, terrain pieces), one
    -- compact array each: { guid, name, type, x, y, z, rx, ry, rz, sx, sy, sz, bnx, bny, bnz, bncx, bncy, bncz,
    --   bx, by, bz, bcx, bcy, bcz, destroyed, gm, mesh, diffuse, collider, loading, listed, custom, image, tag }
    -- (round 5, L2: mesh / diffuse / collider false when TTS has none; custom: getCustomObject gave a table)
    -- (S192 B2 fix round, A1: image -- getCustomObject().image (or image_url) -- and tag -- "tall" / "short" for a
    -- tall_obstacle / short_obstacle tag -- of a terrain piece, the two reads placement.lua resolves a piece's regions
    -- by (its CARD_DB texture variant, else the tag's synthetic region); false for any other object or when absent)
    -- -----------------------------------------------------------------------
    local function v3(p)
        if type(p) ~= "table" then
            return 0, 0, 0
        end
        return p.x or p[1] or 0, p.y or p[2] or 0, p.z or p[3] or 0
    end

    ---(S192 B2 fix round, A1) a terrain piece's image URL and obstacle tag, as placement.lua reads them; false, false
    ---when absent.
    local function terrain_reads(o, co)
        local img = co.image or co.image_url
        img = (type(img) == "string" and img ~= "") and img or false
        local tag = false
        if o.hasTag then
            if o.hasTag("tall_obstacle") then
                tag = "tall"
            elseif o.hasTag("short_obstacle") then
                tag = "short"
            end
        end
        return img, tag
    end

    local function fact_of(o, listed, terrain)
        local f = nil
        pcall(function()
            local px, py, pz = v3(o.getPosition and o.getPosition())
            local rx, ry, rz = v3(o.getRotation and o.getRotation())
            local sx, sy, sz = v3(o.getScale and o.getScale())
            local bn = o.getBoundsNormalized and o.getBoundsNormalized() or {}
            local b = o.getBounds and o.getBounds() or {}
            local bnx, bny, bnz = v3(bn.size)
            local bncx, bncy, bncz = v3(bn.center)
            local bx, by, bz = v3(b.size)
            local bcx, bcy, bcz = v3(b.center)
            local co = o.getCustomObject and o.getCustomObject() or nil
            -- (round 5, L2) whether TTS gave a table at all, and each part as tostring reads it (false for a nil
            -- part): the footprint cache's signature (Geometry._probe_signature) is the same text on both sides
            local co_table = type(co) == "table"
            co = co_table and co or {}
            local function part(x)
                if x == nil then
                    return false
                end
                return tostring(x)
            end
            local img, tag = false, false
            if terrain then
                local okt, i, t = pcall(terrain_reads, o, co)
                if okt then
                    img, tag = i, t
                end
            end
            f = {
                o.getGUID(),
                o.getName and o.getName() or "",
                o.type or "",
                px,
                py,
                pz,
                rx,
                ry,
                rz,
                sx,
                sy,
                sz,
                bnx,
                bny,
                bnz,
                bncx,
                bncy,
                bncz,
                bx,
                by,
                bz,
                bcx,
                bcy,
                bcz,
                (o.isDestroyed and o.isDestroyed()) and true or false,
                o.getGMNotes and o.getGMNotes() or "",
                part(co.mesh),
                part(co.diffuse),
                part(co.collider),
                o.loading_custom == true,
                listed == true,
                co_table,
                img,
                tag,
            }
        end)
        return f
    end

    ---The objects whose facts a snapshot carries ({ o, listed }), in order (read one by one, a few per step).
    function SN.world_facts_list(seat)
        local sc = SN.world_scan_begin(seat)
        while not SN.world_scan_step(sc, nil) do
        end
        return sc.out
    end

    ---(round 5, L5) the same list over steps: the object list in one call (one getAllObjects), then `n` objects a
    ---step filtered (each a few pcalls: with hundreds of table objects that was one unbounded step).
    function SN.world_scan_begin(seat)
        local want = SN.world_wanted(seat)
        local okall, objects = pcall(getAllObjects)
        return {
            want = want,
            terrain = SN.world_terrain_guids(),
            objects = (okall and type(objects) == "table") and objects or {},
            i = 1,
            out = {},
            seen = {},
        }
    end

    function SN.world_scan_step(sc, n, clock)
        local want, out, seen = sc.want, sc.out, sc.seen
        local objects = sc.objects
        local last = n and math.min(#objects, sc.i + n - 1) or #objects
        -- (round 6, P1b) and the step's time budget, the clock read after every object (each object is a few TTS
        -- calls: a step of 200 could pass 100 ms there); the list and its order are the same
        local t0 = nil
        if n and clock then
            local okc, t = pcall(clock)
            t0 = (okc and type(t) == "number") and t or nil
        end
        for idx = sc.i, last do
            if t0 and idx > sc.i then
                local okc, t = pcall(clock)
                if okc and type(t) == "number" and t - t0 >= SN.STEP_MS / 1000 then
                    last = idx - 1
                    break
                end
            end
            local o = objects[idx]
            local okg, g = pcall(function()
                return o.getGUID()
            end)
            local okn, nm = pcall(function()
                return o.getName()
            end)
            local keep = okg and (want[g] or (okn and nm == "Husk"))
            if okg and not keep and Bridge and Bridge.is_standee_object then
                local oks, yes = pcall(Bridge.is_standee_object, o)
                keep = oks and yes
            end
            if keep then
                out[#out + 1] = { o = o, listed = true, terrain = sc.terrain and sc.terrain[g] or nil }
                seen[g] = true
            end
        end
        sc.i = last + 1
        if sc.i <= #objects then
            return false
        end
        local extra = {}
        for g in pairs(want) do
            if not seen[g] then
                extra[#extra + 1] = g
            end
        end
        table.sort(extra)
        for _, g in ipairs(extra) do
            local o = getObjectFromGUID and getObjectFromGUID(g)
            if o then
                out[#out + 1] = { o = o, listed = false, terrain = sc.terrain and sc.terrain[g] or nil }
            end
        end
        return true
    end

    ---(S192 B2 fix round, A1) the terrain pieces' GUIDs, placed or in a tray: the facts carrying their image and tag.
    function SN.world_terrain_guids()
        local out = {}
        for _, p in pairs(State.terrain_pieces or {}) do
            if type(p) == "table" and type(p.guid) == "string" then
                out[p.guid] = true
            end
        end
        for _, tray in pairs(State.terrain_trays or {}) do
            for k, p in pairs(type(tray) == "table" and tray or {}) do
                local g = (type(p) == "table" and p.guid) or (type(k) == "string" and k) or nil
                if type(g) == "string" then
                    out[g] = true
                end
            end
        end
        return out
    end

    ---The GUIDs a snapshot wants facts of (units, husks, terrain and tray pieces, the seat's own staged cards).
    function SN.world_wanted(seat)
        local want = {}
        for _, u in pairs(State.units or {}) do
            if type(u.guid) == "string" then
                want[u.guid] = true
            end
        end
        for _, h in pairs(State.husks or {}) do
            if type(h) == "table" and type(h.guid) == "string" then
                want[h.guid] = true
            end
        end
        for _, p in pairs(State.terrain_pieces or {}) do
            if type(p) == "table" and type(p.guid) == "string" then
                want[p.guid] = true
            end
        end
        -- (round 5, L3) the agent seat's own staged cards on the table (the deploy door reads a staged card's base
        -- through its object: Bridge.modelless_place_radius); the other seat's staged cards are never named here
        local own = State.deploy_state and State.deploy_state.staged and State.deploy_state.staged[seat or ""]
        for _, e in ipairs(type(own) == "table" and own or {}) do
            if type(e) == "table" and type(e.card_guid) == "string" and e.card_guid ~= "" then
                want[e.card_guid] = true
            end
        end
        for _, tray in pairs(State.terrain_trays or {}) do
            for k, p in pairs(type(tray) == "table" and tray or {}) do
                local g = (type(p) == "table" and p.guid) or (type(k) == "string" and k) or nil
                if type(g) == "string" then
                    want[g] = true
                end
            end
        end
        return want
    end

    ---The world facts in one call (specs, probes).
    function SN.world_facts(seat)
        local out = {}
        for _, e in ipairs(SN.world_facts_list(seat)) do
            local f = fact_of(e.o, e.listed, e.terrain)
            if f then
                out[#out + 1] = f
            end
        end
        return out
    end

    -- -----------------------------------------------------------------------
    -- Capture (review A 2/3, S178): consistent by construction. The FIRST step freezes the game -- one atomic walk
    -- that copies every shipped table into a private graph (shared references and table keys kept), redacting by
    -- PATH resolved at that same instant (SN.redaction) and dropping what is not allowed (SN.allowed). Nothing of the
    -- game is read after it, except the world facts; the later steps encode the private copy (time-budgeted, its
    -- own iterator kept across steps: nobody else holds the copy) and the last assembles the text in chunks.
    -- -----------------------------------------------------------------------

    ---A step's time budget (ms, with opts.clock), the clock check interval (entries), and the entry budget per step
    ---when there is no clock (or it does not move).
    ---(round 6, P1b) 12, was 4: live (LIVE05) the encode steps were cut at the budget (avg 5.9 ms, ~92 frames a
    ---capture, ~1.5 s at 60 fps); 12 ms a step keeps a frame's work far under the ~100 ms the owner allows and cuts
    ---the frames about threefold. Slicing only: the text does not depend on it (spec CF1, s178_r6 P-specs).
    SN.STEP_MS = 12
    SN.CHECK_EVERY = 25
    SN.SLICE_ENTRIES = 100
    ---Tables per chunk of the final text (the concat is done chunk by chunk as the steps go).
    SN.CHUNK_TABLES = 200
    ---World facts (TTS objects) per step.
    SN.FACTS_PER_STEP = 25

    ---The redaction rules of a capture for `seat`, resolved on the live game NOW (live table -> rule): "hidden"
    ---(placeholders of the same count), "multiset" (the same strings, sorted: an order the seat may not know) and
    ---"drop" (not shipped). Path-based: whatever table holds the path at this instant gets the rule.
    function SN.redaction(seat)
        local rules = {}
        local opp = opp_of(seat)
        local function players(pl)
            if type(pl) ~= "table" then
                return
            end
            for pk, p in pairs(pl) do
                if type(p) == "table" then
                    -- only the allowlisted fields of a player (SN.PLAYER_FIELDS)
                    rules[p] = "fields"
                    for f, rule in pairs(SN.PLAYER_SECRETS) do
                        local v = rawget(p, f)
                        local r = rule[pk == seat and "me" or (pk == opp and "opp" or "other")]
                        if type(v) == "table" and r ~= "full" then
                            rules[v] = r
                        end
                    end
                end
            end
        end
        players(State and State.players)
        -- (round 7, REVIEW7A L-G) no rule for State.undo_snapshot: it is not in SN.ALLOW, so it never ships at all
        if State and type(State.relic_deck) == "table" then
            rules[State.relic_deck] = "hidden"
        end
        local priv = AgentView and AgentView.private
        if type(priv) == "table" then
            for pk, t in pairs(priv) do
                if pk ~= seat and type(t) == "table" then
                    rules[t] = "drop"
                end
            end
        end
        -- (round 3, design 4) the journal as the seat may read it: a line held in a walk ships without its words
        -- (AV.journal_events prints it as an empty own line), the other seat's open walk without its lines' words
        -- (placeholders of the same count), its choice or its decision's context
        -- (round 5, REVIEW5A G-F) the records inside shipped tables: only their listed fields
        local paths = {}
        local function units_of(us, prefix)
            for uid, u in pairs(type(us) == "table" and us or {}) do
                if type(u) == "table" and rules[u] == nil then
                    rules[u] = "unit_fields"
                    paths[u] = prefix .. tostring(uid)
                end
            end
        end
        units_of(State and State.units, "State.units.")
        local J = AgentView and AgentView.J
        if type(J) == "table" and rules[J] == nil then
            rules[J] = "j_fields"
            paths[J] = "AgentView.J"
        end
        rules["~paths"] = paths
        if type(J) == "table" then
            for _, ln in ipairs(type(J.lines) == "table" and J.lines or {}) do
                if type(ln) == "table" and ln.hidden then
                    rules[ln] = "hidden_line"
                end
            end
            local W = type(J.walk) == "table" and rawget(J.walk, opp) or nil
            if type(W) == "table" then
                rules[W] = "opp_walk"
            end
        end
        -- (round 3, minor) the other seat's decisions wherever they are reached: their context is never shipped
        local function opp_ctx(d)
            if type(d) == "table" and rawget(d, "player_key") == opp and type(rawget(d, "context")) == "table" then
                rules[d.context] = "drop"
            end
        end
        -- (REVIEW4A E-E) a deck search's matches (the seat's own decision) ship in a canonical order, never the deck's
        local function matches_sorted(d)
            local c = type(d) == "table" and rawget(d, "context") or nil
            local m = type(c) == "table" and rawget(c, "matches") or nil
            if type(m) == "table" then
                rules[m] = "multiset"
            end
        end
        if State then
            -- (round 7, REVIEW7A L-G) the queue (State._decision_queue; "State.decision_queue" is no field) and the
            -- undo snapshot are not in SN.ALLOW: they never ship, so no rule is made for them
            opp_ctx(State.pending_decision)
            matches_sorted(State.pending_decision)
        end
        -- (round 3, design 2) the bot's memory of the other seat: a position-cast plan cache keyed by that seat
        local P = Bot and rawget(Bot, "_P")
        local pc = type(P) == "table" and rawget(P, "cache") or nil
        if type(pc) == "table" and not (type(pc.key) == "string" and pc.key:find("|" .. seat .. "|", 1, true)) then
            rules[pc] = "drop"
        end
        -- (round 3, the trap run) the other seat's cast plan: the agent seat's builds read who casts a spell from it
        -- (bot.lua M5.caster_of: its pk and card_name, when no resolution frame names the caster) -- the spell under
        -- way and its caster are public; its point and seeker plans (the bot's private targets) are not shipped
        local cp = Bot and rawget(Bot, "_cast_plan")
        if type(cp) == "table" and rawget(cp, "pk") == opp and SN.cast_public(opp, rawget(cp, "card_name"), seat) then
            -- (REVIEW4A E-C, REVIEW4B F-G) only while THIS cast is public (under way in the open: SN.cast_public)
            rules[cp] = "opp_cast"
        end
        -- (REVIEW4A E-C, N1) the spell each seat's last menu step named: the other seat's while that cast is public
        local nc = AgentView and rawget(AgentView, "_named_cast")
        if type(nc) == "table" then
            rules[nc] = "named_cast"
        end
        -- (REVIEW4A E-C, A4) a spell card the mod captured for a cast: the other seat's only while that cast is public
        local psd = Bridge and rawget(Bridge, "_pending_spell_drop")
        if
            type(psd) == "table"
            and rawget(psd, "player_key") ~= seat
            and not SN.cast_public(rawget(psd, "player_key"), rawget(psd, "card_name"), seat)
        then
            rules[psd] = "drop"
        end
        -- (round 4, F-D: the per-unit plan memories are the mirror's own -- SN.MIRROR_OWNED -- and never captured)
        return rules
    end

    ---Is `k` a unit of `seat` on the board now?
    local function own_unit(k, seat)
        local units = State and State.units
        local u = type(k) == "string" and type(units) == "table" and rawget(units, k) or nil
        return type(u) == "table" and u.owner == seat
    end
    SN.own_unit = own_unit

    ---(round 3, design 2) Bot._tried is the tried set of the activation under way, whichever seat it is: shipped and
    ---written only while that activation is the agent seat's own.
    function SN.tried_own(seat)
        local act = State and State.current_activation
        return type(act) == "table" and own_unit(act.unit_id, seat)
    end

    ---(round 3, leak hunt) shipped only when it IS that activation's set: a set left from the other seat's last
    ---activation (the agent's own has begun, the bot has not synced it yet) is withheld -- the mirror's sync then
    ---starts a fresh one, as TTS's own would (bot.lua _activation_sync: another activation, a new set).
    function SN.tried_ship(seat)
        local t = Bot and rawget(Bot, "_tried")
        local act = State and State.current_activation
        return SN.tried_own(seat)
            and (type(t) ~= "table" or (rawget(t, "act") == act and own_unit(rawget(t, "unit_id"), seat)))
    end

    ---Fields of each player table (State.players[pk], and the undo copy) whose content the seat may not know:
    ---{ me, opp, other } -> "full" | "hidden" | "multiset" | "drop".
    SN.PLAYER_SECRETS = {
        hand = { me = "full", opp = "hidden", other = "hidden" },
        deck = { me = "multiset", opp = "hidden", other = "hidden" },
        bid_card = { me = "full", opp = "drop", other = "drop" },
    }

    ---Bot fields that are the game's configuration, not the bot's memory: keyed by seat, and both seats ship.
    SN.SEAT_CONFIG = { _levels = true, vs_bot = true, _remote = true }

    ---(REVIEW3A D-A) every Bot data field that ships has a declared OWNER rule; a field with none does not ship
    ---(it reads as a trap in the mirror):
    ---  config  the game's configuration (both seats)
    ---  module  a bot module table: its fields go through the seat rule (records and keys of the other seat dropped),
    ---          its single slots by SN.NESTED_SLOTS
    ---  map     keyed by seat or unit: the other seat's entries dropped (the seat rule)
    ---  public  no seat's (a counter, a statistic of a computation)
    ---  slot    ONE plan of whichever seat set it: ships only when it provably is the seat's (SN.slot_owned), else it
    ---          is withheld (listed, a trap in the mirror, never written back)
    ---  own_act memory of the activation under way: ships only during the seat's own activation, else withheld
    ---  tried   Bot._tried (SN.tried_ship)
    SN.BOT_OWNER = {
        _levels = "config",
        _remote = "config",
        vs_bot = "config",
        PACE_TICKS = "config",
        TUNE_OFF = "config",
        _E = "module",
        _H = "module",
        _M5 = "module",
        _M6F2 = "module",
        _M6S1 = "module",
        _M6S2 = "module",
        _M6S3 = "module",
        _M7 = "module",
        _P = "module",
        _PP = "module",
        _RM = "module",
        _dp_kept = "map",
        _level_hits = "map",
        _route_hint = "map",
        _route_read = "map",
        _placement_plan = "map",
        _last_sample = "public",
        _sample_memo_hits = "public",
        _eval_cache = "public",
        _last_eval = "public",
        _terrain_search = "public",
        _cast_plan = "slot",
        _m6_plan = "slot",
        _charge_plan = "slot",
        _skill_plan = "slot",
        _cost_pick = "slot",
        _barter_found = "slot",
        _tether_plan = "slot",
        _sample_memo = "own_act",
        _sample_rejoin = "own_act",
        _tried = "tried",
    }
    ---(REVIEW3A D-A, M-3) single slots inside the bot's module tables (one record of whichever seat set it).
    SN.NESTED_SLOTS = { "Bot._M6S1.plan", "Bot._M7.echo_pending", "Bot._PP.last_goal" }
    ---(REVIEW3A D-E: the value hunt) scalar memories of whichever seat computed them last: never shipped (listed).
    SN.SCALAR_SLOTS = { { "Bot._PP", "last_swing_focus" } }

    ---Is a slot's record provably the seat's: its seat (pk / player_key) is the seat, or (none named) its unit is
    ---the seat's? A record that names neither is not provably anyone's: withheld.
    function SN.slot_owned(v, seat)
        if type(v) ~= "table" then
            return true
        end
        local pk = rawget(v, "pk") or rawget(v, "player_key")
        if pk ~= nil then
            return pk == seat
        end
        local uid = rawget(v, "unit_id") or rawget(v, "uid")
        if uid ~= nil then
            return own_unit(uid, seat)
        end
        return false
    end

    ---(REVIEW4A E-C, REVIEW4B F-G) ONE rule for every record of a seat's intended or pending card: is THIS cast of
    ---`name` by seat `pk` public for the reading `seat`? The reader's own: yes. The other seat's: only while it is
    ---under way in the open -- a resolution frame of it, or a decision in front (pending or queued) whose context names
    ---it (its slot prompts, a reaction to it). Never "is a card of that name in the hand": a second copy in hand says
    ---nothing of this cast, and a cancelled cast's card is back in the hand.
    function SN.cast_public(pk, name, seat)
        if type(name) ~= "string" then
            return false
        end
        if pk == seat then
            return true
        end
        local stack = ResolutionStack and ResolutionStack._stack
        for _, f in ipairs(type(stack) == "table" and stack or {}) do
            local c = type(f) == "table" and type(f.context) == "table" and f.context or nil
            if f.source_id == name and c and c.player_key == pk then
                return true
            end
        end
        -- (round 5, REVIEW5A G-A) only a decision OF THE OWNER that is that cast (its slot prompts): another seat's
        -- decision naming a card of the same name proves nothing (same-faction decks share spells)
        local function names(d)
            local c = type(d) == "table" and type(d.context) == "table" and d.context or nil
            return c ~= nil and d.player_key == pk and (c.card_name == name or c.spell_name == name)
        end
        -- (round 7, L-G: a loop over "State.decision_queue", no field, was removed; behaviour unchanged)
        return State ~= nil and names(State.pending_decision) == true
    end
    ---Withheld fields the mirror reads as nil WITHOUT a trap (its own code starts them fresh, as TTS's does).
    SN.SOFT_WITHHELD = { ["Bot._tried"] = true }
    ---Withheld tables that ship EMPTY and trap every read of a key (writes go in): the other seat's tried names.
    SN.READ_TRAPS = { ["Bot._tried.names"] = true }

    ---(review A M1) the ALLOWLIST: the data fields of State and Bot a snapshot ships -- the fields the builds read
    ---(the S178 read trace over recorded games: mirror/trace.py, mirror/gen_allow.py), the Bot tables bot.lua
    ---publishes from its own locals (read through upvalues), and what the restore needs. A field not listed is not
    ---shipped: a new field of the game is never sent until a trace (and the fidelity runs) says a build reads it.
    ---AgentView ships whole (the seat's own view memory; AgentView.private[opp] is dropped by SN.redaction).
    SN.ALLOW = {
        Bot = {
            _E = true,
            _H = true,
            _M5 = true,
            _M6F2 = true,
            _M6S1 = true,
            _M6S2 = true,
            _M6S3 = true,
            _M7 = true,
            _P = true,
            _PP = true,
            _RM = true,
            _barter_found = true,
            _cast_plan = true,
            _charge_plan = true,
            _dp_kept = true,
            _eval_cache = true,
            _last_eval = true,
            _last_sample = true,
            _level_hits = true,
            _levels = true,
            _m6_plan = true,
            _placement_plan = true,
            _remote = true,
            -- S256: ships like _m6_plan (a "slot": the other seat's is withheld); M5.tether_plan reads it
            -- through Bot._seat_plan, so a stale one no longer forces the slow path
            _tether_plan = true,
            _route_hint = true,
            _route_read = true,
            _sample_memo = true,
            _sample_memo_hits = true,
            _sample_rejoin = true,
            _skill_plan = true,
            _terrain_search = true,
            _tried = true,
        },
        State = {
            -- (S178 round 8, VERIFY8 H1 / M-B) State._decision_resolve_count does NOT ship: it moves at every resolved
            -- decision of either seat, so the other seat's silent ones (a hand-gated prompt declined) would move it;
            -- the mirror's builds read it only in cache keys, and the mirror sets its own per load (SN.restore)
            _game_epoch = true,
            _legacy_effects = true,
            activation_order = true,
            activation_spell_effects = true,
            active_player = true,
            bot_players = true,
            current_activation = true,
            current_phase = true,
            deploy_state = true,
            deployment_zone = true,
            game_result = true,
            husk_tray = true,
            husks = true,
            initiative = true,
            initiative_player = true,
            pending_decision = true,
            placement = true,
            players = true,
            relic_display = true,
            remote_players = true,
            round = true,
            terrain_pieces = true,
            terrain_trays = true,
            units = true,
        },
    }
    ---(REVIEW4A E-B) DEFAULT-DENY AT FIELD LEVEL for every root that ships (State: SN.ALLOW; Bot's top level:
    ---SN.BOT_OWNER): root -> data field -> rule. A field with no rule does not ship, is listed (the snapshot's
    ---`skipped`, or ~withheld for a field of a Bot module table) and traps in the mirror (a counted refusal). Function
    ---fields are code (named or stubs); UPPER_CASE fields of a Bot module table are its load-time constants (classed
    ---constant by name). Rules: public (no seat's secret; the census in REPORT_round4.txt), redacted (ships through
    ---its SN.redaction rule: the other seat's part dropped), slot (one record of whichever seat set it: SN.slot_owned),
    ---cache / mirror (never ships: SN.CACHES, SN.SUBSKIP, SN.MIRROR_OWNED: the mirror's own), never.
    ---spec/s178_r4_spec.lua EB* fails when code writes a data field of one of these with no rule here.
    SN.FIELD_RULES = {
        AgentView = {
            J = "redacted",
            _dsrc = "public",
            -- a re-entry guard held only inside one AB.forced_exposure call (never set between ticks)
            _forced_busy = "public",
            -- S267: the grant sources the engine announced (on_free_action_granted) and the damage dealt this round
            _free_src = "public",
            _hits = "public",
            -- S269: the announced source of a damage not yet dealt (AB.note_hit_source)
            _hit_src = "public",
            -- S270 (item 3): which activation's relic use (Fang of the Damned, Spelleater Mask) a damage or heal line
            -- already named (AB.relic_source): the journal's (TTS) and the console's, each side's own, never shipped
            _relic_journal = "cache",
            _relic_named = "cache",
            -- S270 (item 11): the trigger of the seat's last reaction prompt the view built (AB.note_reaction): the
            -- mirror builds the options, so the record is the mirror's own
            _react_tc = "mirror",
            -- S361 (step 13 M34): the seat's last Runefold pick prompt the view built (AB.options), for the Catalyst
            -- prompt that follows it: the mirror builds both, so the record is the mirror's own
            _runefold_seen = "mirror",
            -- S270 second fix round: each target's pending damage (source, dealer, attack result: public, the roll is
            -- announced) and the module's hook flag
            _pending_dmg = "public",
            _dmgctx_hooked = "public",
            -- S270 fix round: the first attack after a Fang of the Damned use (public: the roll is announced)
            _fang_attack = "public",
            -- S273: the last Pact of Demise cast (AB.note_pact, from on_spell_played: its caster and two targets,
            -- announced). The mirror sees no event, so its AB.pact_doomed reads the cast from this record; never
            -- saved (a reload falls back to the board read)
            pact_cast = "public",
            _l = "public",
            _named_cast = "redacted",
            _prevent_hooked = "public",
            _claim_hooked = "public",
            _probes = "public",
            armed_by = "public",
            bids = "public",
            codes = "public",
            husk_claims = "public",
            known_top = "public",
            -- S404: the spells an enemy drew face up (AB.note_known_drawn, Molech's Augury's public reveal line)
            known_drawn = "public",
            played = "public",
            private = "redacted",
            seats = "public",
            shuffles = "public",
            _first_seat = "public",
            -- the builds' own scratch (set and cleared inside one build; the mirror's own)
            _ap_memo = "mirror",
            _bm = "mirror",
            _bm_copy = "mirror",
            _ext_memo = "mirror",
            _find_memo = "mirror",
            _memo_owned = "mirror",
            _rc = "mirror",
            _act_probe = "mirror",
            _spread = "mirror",
            _rows_raw = "never",
            -- S275: AB.husk_left's undo record, set only inside one read and cleared by its restore (or by
            -- AB.probe_recover after an abort): holds live unit tables, never shipped
            _husk_probe = "never",
            -- S341 (step 12 R22): where a walk started, set only inside one check_move `from` read and put back after
            -- it (holds a live position table): never shipped
            _walk_from = "never",
            -- (round 5) set by the mirror's load only (TTS reads its deck): never shipped
            _looked_still = "never",
            -- (round 6, J-B) the same: the mirror's load sets it from ~peek_top
            _peek_top = "never",
            -- hooks (a function when set: code, never data) and the console's per-request seat
            rows_defer = "never",
            read_decks = "never",
            seat = "mirror",
            opp_line = "mirror",
            _game = "cache",
            _exp_cache = "cache",
            _closed_cache = "cache",
            _leave_cache = "cache",
            _sums_cache = "cache",
            _radii = "cache",
            _radii_game = "cache",
        },
        Engagement = { _engaged_pairs = "public" },
        Phases = {
            _action_mode = "public",
            -- S201: the Rushdown arm ({ unit_id, skill_name }) that turns the next
            -- charge drag into the skill; the HUD shows it to both seats.
            _charge_skill_armed = "public",
            _flow_serial = "public",
            _reactive_chargers = "public",
            _undo_note = "public",
            _move_continuation = "public",
            _move_continuation_owns_handoff = "public",
            _pending_call_spellbound_skill = "public",
            _pending_discard_spell_skill = "public",
            _pending_necromancy_skill = "public",
            _pending_position_skill = "public",
            _pending_position_spell = "public",
            _pending_reforge_skill = "public",
            -- S273: a walk held in front of a committing slot until its cast is paid: closures, never shipped
            _deferred_walks = "never",
            hand_browse_observer = "never",
        },
        Movement = {
            -- (the stock line-of-sight set; its name spelled in two pieces: s64's source fence counts its uses)
            ["_LOS" .. "_STOCK"] = "public",
            _stock_search = "public",
            _query_memo = "cache",
            _last_path_stats = "cache",
            _charge_dodge_last = "cache",
        },
        Bridge = {
            _ambush_deploy_radius = "public",
            _base_radius_cache = "public",
            _bid_card_objects = "public",
            _bid_zone_guids = "public",
            _bid_zone_highlighted = "public",
            _bot_match_deck_wrapped = "public",
            _card_owners = "public",
            _claimed_standee_return = "public",
            _deck_guids = "public",
            _deck_objects = "public",
            _deployed_card_slots = "public",
            _deployment_zones_visible = "public",
            _hand_arrival_counter = "public",
            _hand_arrival_seq = "public",
            _hand_discards_in_flight = "public",
            _hand_zone_guids = "public",
            _healed_dice = "public",
            -- (S193) GUIDs of cards hidden from the opponent online: which objects are hidden both seats see on the
            -- table; no face, name or deck order
            _hidden_card_guids = "public",
            -- (S193) the husk tray cue strip's GUID: a table object both seats see
            _husk_cue_guid = "public",
            _in_flight_take_guids = "public",
            _relic_refill_reserved = "public",
            _initiative_token_guid = "public",
            _move_preview = "public",
            _move_preview_gen = "public",
            -- (S237) the charge aid's classification cache (VM only, rebuilt from the board; never serialised)
            _charge_aid = "cache",
            -- (S237 round 3) which classification the painted Charge buttons show (VM only)
            _charge_buttons_key = "cache",
            -- (S237 round 4) an armed click-to-charge awaiting Confirm (VM only, never saved)
            _charge_armed = "cache",
            -- (S237 round 2) a click-to-charge's lane on the table (both seats see it) and its timer generation
            _charge_flash = "public",
            _charge_flash_gen = "public",
            -- (S240) the equip aid's outline of an enemy after a red-ring click (both seats see it), its timer
            -- generation (VM only, never saved: a reload re-raises the picker's parent prompt)
            _equip_flash = "public",
            _equip_flash_gen = "public",
            _movement_range = "public",
            _path_walk_gen = "public",
            _pending_spell_drop = "redacted",
            _pile_label_guids = "public",
            _placed_standee_radius = "public",
            _placement_keepout_zones_visible = "public",
            _pool_pending_slots = "public",
            _pool_taken = "public",
            _reinforcement_anchors = "public",
            -- (S179) Answer the Call's ring: the ally's id only, which the prompt's own holder already ships
            _reinforcement_ring = "public",
            _resolve_deck = "public",
            _smooth_clock = "public",
            _standee_flights = "public",
            _standee_walks = "public",
            _glide_holds = "public",
            _unit_buttons = "public",
            -- (owner fix 2026-12-08) a painter's own clear: standee guids awaiting their activation marker
            _marker_repaint = "public",
        },
        Placement = { _halos_visible = "public", _keepout_visible = "public", _terrain_count = "public" },
        Geometry = {
            _footprint_cache = "public",
            -- (round 5, L2) the last raw probe of each piece at its exact pose (Geometry.probe_footprint)
            _raw_probes = "public",
            _stock_dist = "public",
            _stock_segments_intersect = "public",
            _offset_cache = "cache",
            _offset_cache_n = "cache",
            _dilation_cache = "cache",
        },
        Turns = { enable = "public", order = "public", pass_turns = "public", turn_color = "public", type = "public" },
        ResolutionStack = { _stack = "public" },
        -- the bot's module tables (their lowercase data fields; functions and UPPER_CASE constants by name)
        ["Bot._E"] = { in_granted_ap = "public" },
        ["Bot._H"] = { depth = "public", memo = "cache" },
        ["Bot._M5"] = {},
        ["Bot._M6F2"] = {},
        ["Bot._M6S1"] = { plan = "slot", tried = "mirror" },
        ["Bot._M6S2"] = {},
        ["Bot._M6S3"] = { old_knockback = "public", old_pull = "public" },
        ["Bot._M7"] = { echo_pending = "slot" },
        ["Bot._P"] = { cache = "redacted", checks = "public" },
        ["Bot._PP"] = {
            _close_busy = "public",
            _joint_busy = "public",
            _slot_busy = "public",
            last_goal = "slot",
            last_swing_focus = "never",
            dp_pts_cache = "cache",
            _card_roles_cache = "cache",
            act_from = "mirror",
            goal_lock = "mirror",
            claim_walk = "mirror",
            plan_dir = "mirror",
            last_plan = "mirror",
            joint_mem = "mirror",
            s187_mem = "mirror",
            block_mem = "mirror",
            close_mem = "mirror",
            bid_focus_of = "mirror",
            bid_made = "mirror",
        },
        ["Bot._RM"] = {},
    }
    -- the roots other than State and Bot ship only their ruled fields (a rule that ships them: public, redacted);
    -- a cache is the far side's own (SN.CACHES: reset at each load), a "mirror" field the mirror's own memory
    -- (SN.MIRROR_OWNED: kept across loads)
    for g, rules in pairs(SN.FIELD_RULES) do
        if not g:find(".", 1, true) then
            local a = {}
            for k, r in pairs(rules) do
                if r == "public" or r == "redacted" then
                    a[k] = true
                elseif r == "cache" then
                    SN.CACHES[g] = SN.CACHES[g] or {}
                    SN.CACHES[g][k] = true
                elseif r == "mirror" and not SN.OWNED[g .. "." .. k] then
                    SN.MIRROR_OWNED[#SN.MIRROR_OWNED + 1] = g .. "." .. k
                    SN.OWNED[g .. "." .. k] = true
                end
            end
            SN.ALLOW[g] = a
        end
    end
    ---(REVIEW4A E-B) does field `k` (value `x`) of Bot module table `path` ship? Functions (code) and UPPER_CASE
    ---constants do; a data field only with a shipping rule.
    function SN.module_field_ships(path, k, x)
        if type(x) == "function" then
            return true
        end
        if type(k) == "string" and k:find("^%u[%u%d_]*$") then
            -- (round 5, Z5a) a constant only if it was there at load (the same value); else data with no rule
            local cb = SN._constbase and SN._constbase[path]
            return cb == nil or cb[k] == x
        end
        local r = SN.FIELD_RULES[path] and SN.FIELD_RULES[path][k]
        return r == "public" or r == "redacted" or r == "slot"
    end

    ---(round 5, REVIEW5A G-F) default-deny inside the shipped records: a unit record (State.units.<id>, and the undo
    ---snapshot's) and the journal (AgentView.J) ship only these fields; any other is withheld, listed in ~withheld
    ---("State.units.<id>.<field>") and traps in the mirror, and the runtime audit (SN.unruled, read by the chained
    ---harness and the mod-link probe) fails a run that meets one. The lists: every field the code writes on them (a
    ---static read of lua/) and every field four round-4 games shipped.
    SN.RECORD_FIELDS = {
        unit = {
            _defeating = true,
            _entrapped_true_owner = true,
            -- S269: S266's Last Wail offer mark (effects/legacies.lua, saved with the unit): public, both seats see the
            -- unit was defeated
            _last_wail_offered = true,
            attachment_guids = true,
            attachments = true,
            base_radius = true,
            card_guid = true,
            card_name = true,
            conditions = true,
            deployed_this_round = true,
            exhausted = true,
            guid = true,
            health = true,
            husk_id = true,
            max_health = true,
            owner = true,
            position = true,
            relic_card_guid = true,
            self_closed = true,
            skills = true,
            spirit_type = true,
            stats = true,
            unit_id = true,
        },
        journal = {
            act = true,
            atk = true,
            atk_handlers = true,
            attacked = true,
            cand = true,
            cursor = true,
            handlers = true,
            held_cast = true,
            lines = true,
            rolled = true,
            src = true,
            walk = true,
            walk_played_card = true,
            walk_seq = true,
            wrapped = true,
        },
    }
    SN.RECORD_ONLY = { unit_fields = SN.RECORD_FIELDS.unit, j_fields = SN.RECORD_FIELDS.journal }
    ---(round 5, G-F) the record fields the captures so far had to withhold (the runtime audit): { [path] = count }.
    SN.unruled = {}

    SN.PLAYER_FIELDS = {
        banish = true,
        deck = true,
        discard = true,
        echo = true,
        hand = true,
        legacy_card = true,
        mastery = true,
        seeker_card = true,
    }

    ---(S178, the mirror's chained run seed 5 decision 100) the events whose handlers change a computed value: the far
    ---side rebuilds its handlers from the state (EffectRegistry, terrain, spells), but a skill's transient closure
    ---(Wild Strike's -2 ACC while its attack resolves) is no state. The capture names the handlers TTS holds on these
    ---events; a far side that lacks one refuses the decision (it is built in TTS).
    SN.VALUE_EVENTS = { on_compute_stat = true, on_damage_about_to_be_dealt = true }

    ---The handler sources TTS holds on SN.VALUE_EVENTS, sorted ("event|source").
    function SN.value_handlers()
        local out = {}
        local hs = Events and Events._handlers
        if type(hs) ~= "table" then
            return out
        end
        for name in pairs(SN.VALUE_EVENTS) do
            for _, h in ipairs(type(hs[name]) == "table" and hs[name] or {}) do
                local src = type(h) == "table" and (h.source_id or h.description)
                if type(src) == "string" and not src:find("^agent_view") then
                    out[#out + 1] = name .. "|" .. src
                end
            end
        end
        table.sort(out)
        return out
    end

    ---(round 3, group 3) the handlers TTS holds on SN.VALUE_EVENTS that were made from a name and data
    ---(Events.on_recipe: a skill's transient modifier), so the far side registers them again: one record per handler
    ---{ e = event, s = source, p = priority, o = owner, u = unit, d = description, r = recipe, a = arguments }. Their
    ---place in TTS's order ships with every other handler's (round 4, F-E: SN.handler_order).
    function SN.named_handlers()
        local out = {}
        local hs = Events and Events._handlers
        if type(hs) ~= "table" then
            return out
        end
        local evs = {}
        for name in pairs(SN.VALUE_EVENTS) do
            evs[#evs + 1] = name
        end
        table.sort(evs)
        for _, name in ipairs(evs) do
            for _, h in ipairs(type(hs[name]) == "table" and hs[name] or {}) do
                if type(h) == "table" and h.recipe ~= nil and type(h.rargs) == "table" then
                    local a = {}
                    for k, v in pairs(h.rargs) do
                        a[k] = v
                    end
                    out[#out + 1] = {
                        e = name,
                        s = h.source_id,
                        p = h.priority,
                        o = h.owner,
                        u = h.unit_id,
                        d = h.description,
                        r = h.recipe,
                        a = a,
                    }
                end
            end
        end
        return out
    end

    ---(round 4, F-E) TTS's registration order of every handler that has a source id (the sequence number the fire
    ---order breaks ties with: Events._sorted_handlers), per event: { [event] = { { s = source, q = seq }, ... } }. The
    ---mirror gives its own registrations TTS's numbers (SN.apply_handler_order): the same order, never approximated.
    ---The view's own journal handlers (TTS only) are left out.
    function SN.handler_order()
        local out = {}
        local hs = Events and Events._handlers
        if type(hs) ~= "table" then
            return out
        end
        for name, list in pairs(hs) do
            if type(name) == "string" and type(list) == "table" then
                local l = {}
                for _, h in ipairs(list) do
                    local src = type(h) == "table" and h.source_id or nil
                    if type(src) == "string" and not str_test("agv", src, T_AGV) and type(h.seq) == "number" then
                        l[#l + 1] = { s = src, q = h.seq }
                    end
                end
                if #l > 0 then
                    table.sort(l, function(a, b)
                        return a.q < b.q
                    end)
                    out[name] = l
                end
            end
        end
        return out
    end

    ---(round 4, F-E) the mirror, after its rehydrate and the named handlers: each of its handlers takes the sequence
    ---number of the same handler in TTS (by source id, the k-th of a source the k-th), so every fire runs in TTS's
    ---order; a handler TTS does not hold sorts after all of TTS's, in its own order; later registrations after both.
    function SN.apply_handler_order(order)
        local hs = Events and Events._handlers
        if type(hs) ~= "table" or type(order) ~= "table" then
            return
        end
        local BIG = 1e9
        for name, list in pairs(hs) do
            if type(list) == "table" then
                local want = {}
                for _, r in ipairs(type(order[name]) == "table" and order[name] or {}) do
                    if type(r) == "table" and type(r.s) == "string" and type(r.q) == "number" then
                        want[r.s] = want[r.s] or {}
                        local w = want[r.s]
                        w[#w + 1] = r.q
                    end
                end
                local mine = {}
                for _, h in ipairs(list) do
                    mine[#mine + 1] = h
                end
                table.sort(mine, function(a, b)
                    return (a.seq or 0) < (b.seq or 0)
                end)
                local used = {}
                for _, h in ipairs(mine) do
                    local src = h.source_id
                    local w = type(src) == "string" and want[src] or nil
                    local k = (used[src] or 0) + 1
                    if w and w[k] then
                        used[src] = k
                        h.seq = w[k]
                    else
                        h.seq = BIG + (h.seq or 0) % BIG
                    end
                end
            end
        end
        Events._seq = math.max(Events._seq or 0, 2 * BIG)
        if type(Events._sort_cache) == "table" then
            Events._sort_cache = {}
        end
    end

    ---(round 3, group 3) the far side: register again the named handlers a snapshot names (`list`, as
    ---SN.named_handlers made it) and drop the ones an earlier load registered. False and the reason when one cannot
    ---be made the same (an unknown recipe, another order).
    SN._named_here = {}
    function SN.install_named(list)
        for _, sid in ipairs(SN._named_here) do
            Events.off(sid)
        end
        SN._named_here = {}
        if type(list) ~= "table" then
            return true
        end
        for _, r in ipairs(list) do
            if type(r) ~= "table" or type(r.s) ~= "string" or type(Events.RECIPES[r.r]) ~= "function" then
                return false, "a named handler with no recipe here"
            end
            local present = false
            for _, h in ipairs(Events._handlers[r.e] or {}) do
                if h.source_id == r.s then
                    present = true
                end
            end
            if not present then
                Events.on_recipe(
                    r.e,
                    r.r,
                    r.a,
                    { source_id = r.s, priority = r.p, owner = r.o, unit_id = r.u, description = r.d }
                )
                SN._named_here[#SN._named_here + 1] = r.s
            end
        end
        -- (round 4, F-E) their place in TTS's order is given with every handler's (SN.apply_handler_order): a named
        -- handler is refused only when it cannot be made here
        return true
    end

    ---Is field `k` of root module `g` shipped? SN.ALLOW (when set) is the allowlist { [g] = { [k] = true } } of
    ---the data fields the builds read (the read trace, docs in the progress log); a module not in it ships whole.
    local function allowed(g, k)
        local a = SN.ALLOW and SN.ALLOW[g]
        return a == nil or a[k] == true or SN.KEEP_CONST[g .. "." .. k] == true
    end
    SN.allowed = allowed

    ---(round 6 part two, P1c) an iterator over array `t` from index `jb` to #t, then the keys after the array part
    ---(next() from #t on). For an array built by appends only it yields what pairs() yields for k >= jb, in that order.
    function SN._journal_iter(t, jb)
        local n = #t
        local i = math.max(jb, 1) - 1
        local tail, past = nil, false
        return function()
            if i < n then
                i = i + 1
                return i, t[i]
            end
            local k, x = next(t, past and tail or (n > 0 and n or nil))
            past, tail = true, k
            return k, x
        end,
            nil,
            nil
    end

    ---(round 6 part two, P1c) the freeze's per-(module, key) class memo: its bound, and its reset (a spec that edits a
    ---load-time rule table in place calls it, as a new pairing does).
    SN.CLASS_MEMO_MAX = 20000
    function SN.class_memo_reset()
        SN._class_memo = nil
    end

    ---@param opts table { seat, terrain_known, facts (default true), full_journal, clock = fun(): seconds }
    function SN.begin(opts)
        opts = opts or {}
        local job = {
            opts = opts,
            seat = opts.seat or "player2",
            frozen = false,
            stats = { tables = 0, closures = 0, named = 0, userdata = 0, steps = 0, entries = 0 },
            closure_paths = {},
        }
        return job
    end

    ---The copy of live value `v` (nil for what is not shipped). A table's copy is a RECORD { ks, vs, n } of its
    ---entries in the live iteration order at the freeze (so the text is the one the live table would give), its
    ---keys and values copied in turn; a table is copied once (shared references stay shared).
    ---(round 6 part two, P1c) SN.module_field_ships with its key-only part memoised (the class memo's `m`): an
    ---UPPER_CASE key (then the load-time constant decides, by value) or the field's rule (load-time)
    local function field_ships(path, k, x)
        if type(x) == "function" then
            return true
        end
        local cm = SN._class_memo
        if not cm then
            return SN.module_field_ships(path, k, x)
        end
        local mm = cm.m[path]
        if mm == nil then
            mm = {}
            cm.m[path] = mm
        end
        local r = mm[k]
        if r == nil then
            if type(k) == "string" and k:find("^%u[%u%d_]*$") then
                r = 1
            else
                local rr = SN.FIELD_RULES[path] and SN.FIELD_RULES[path][k]
                r = (rr == "public" or rr == "redacted" or rr == "slot") and 2 or 3
            end
            mm[k] = r
            cm.n = cm.n + 1
        end
        if r == 1 then
            local cb = SN._constbase and SN._constbase[path]
            return cb == nil or cb[k] == x
        end
        return r == 2
    end
    local function freeze_value(job, v)
        local tv = type(v)
        if tv == "table" then
            local c = job.copy[v]
            if c ~= nil then
                return c
            end
            if job.dropset[v] then
                return nil
            end
            local rule = job.rules[v]
            if rule == "drop" then
                return nil
            end
            -- the other seat's decision: what it is, never its context (a hand, a bid's choices)
            local opp = job.opp
            local dpk = rawget(v, "player_key")
            if dpk == opp and type(rawget(v, "context")) == "table" and type(rawget(v, "type")) == "string" then
                local ctx = rawget(v, "context")
                if job.copy[ctx] ~= nil then
                    -- (round 3, minor) reached before its decision: taken out of the copy afterwards
                    job.late_drop[job.copy[ctx]] = true
                end
                job.rules[ctx] = "drop"
            end
            if rule == "opp_cast" then
                c = { ks = { "pk", "card_name" }, vs = { rawget(v, "pk"), rawget(v, "card_name") }, n = 2 }
                if type(c.vs[2]) ~= "string" then
                    c.n = 1
                end
                job.copy[v] = c
                job.orig[c] = v
                return c
            elseif rule == "named_cast" then
                local ks, vs, n = {}, {}, 0
                for k, x in pairs(v) do
                    if type(k) == "string" and type(x) == "string" and SN.cast_public(k, x, job.seat) then
                        n = n + 1
                        ks[n], vs[n] = k, x
                    end
                end
                c = { ks = ks, vs = vs, n = n }
                job.copy[v] = c
                job.orig[c] = v
                return c
            elseif rule == "hidden_line" then
                c = { ks = { "hidden", "kind", "text" }, vs = { true, "decision", "" }, n = 3 }
                job.copy[v] = c
                job.orig[c] = v
                return c
            elseif rule == "opp_walk" then
                local lines = type(rawget(v, "lines")) == "table" and v.lines or {}
                local lk, lv = {}, {}
                for i = 1, #lines do
                    lk[i], lv[i] = i, SN.PLACEHOLDER
                end
                local ks, vs, n = {}, {}, 0
                local function put(k, x)
                    if x ~= nil then
                        n = n + 1
                        ks[n], vs[n] = k, x
                    end
                end
                -- (REVIEW4A E-C) never its `card` (the card it holds or picked: design 4, never its choice)
                for _, f in ipairs({ "cast", "played", "id" }) do
                    local x = rawget(v, f)
                    if type(x) ~= "table" and type(x) ~= "function" then
                        put(f, x)
                    end
                end
                put("lines", { ks = lk, vs = lv, n = #lines })
                put("by_type", { ks = {}, vs = {}, n = 0 })
                local d = rawget(v, "d")
                -- (round 7, REVIEW7A L-H) never the decision a walk of the other seat opened on when it is one of the
                -- hand-gated prompts (AgentView.HAND_GATED: its existence tells that hand or deck); the view reads a
                -- walk's `d` only in TTS's own observers (AV.journal_walk_settle), never for the agent's text
                local hg = AgentView and AgentView.HAND_GATED
                if type(d) == "table" and not (type(hg) == "table" and hg[tostring(d.type)]) then
                    put("d", { ks = { "type", "player_key" }, vs = { d.type, d.player_key }, n = 2 })
                end
                c = { ks = ks, vs = vs, n = n }
                job.copy[v] = c
                job.orig[c] = v
                return c
            end
            -- the bot's memory of the other seat (review A M1): a record of that seat, or its entry in a seat-keyed
            -- table, is not shipped
            if job.botmem and (dpk == opp or rawget(v, "pk") == opp or rawget(v, "seat") == opp) then
                return nil
            end
            local ks, vs = {}, {}
            c = { ks = ks, vs = vs, n = 0 }
            -- a weak table stays weak on the far side (review A minor: J.rolled came back strong)
            local mt = getmetatable(v)
            if type(mt) == "table" and type(rawget(mt, "__mode")) == "string" then
                c.mode = rawget(mt, "__mode")
            end
            job.copy[v] = c
            job.orig[c] = v
            job.nfrozen = job.nfrozen + 1
            if rule == "hidden" or rule == "multiset" then
                local n = #v
                for i = 1, n do
                    local x = v[i]
                    ks[i] = i
                    vs[i] = (rule == "multiset" and type(x) == "string") and x or SN.PLACEHOLDER
                end
                if rule == "multiset" then
                    table.sort(vs)
                end
                c.n = n
                return c
            end
            local skip = job.subskip[v]
            local jb = (v == job.jlines) and job.jbase or nil
            local only = (rule == "fields") and SN.PLAYER_FIELDS or (rule and SN.RECORD_ONLY[rule]) or nil
            local rpath = (rule and SN.RECORD_ONLY[rule]) and job.rules["~paths"] and job.rules["~paths"][v] or nil
            -- (REVIEW4A E-B) a Bot module table: its data fields by rule only (a field with none is listed: a trap)
            local mpath = job.modules and job.modules[v]
            -- (round 6 part two, P1c) the journal's lines (an append-only array: AV.J.lines[#lines + 1] only) are
            -- walked from jbase: the same keys in the same order as pairs() gives them (an array built by appends
            -- iterates 1..n in Lua 5.2 and in MoonSharp's insertion order alike), then any key past the array
            -- (next() from its end) -- never the whole game's lines for the few that ship
            if not (skip or jb or only or rpath or mpath) then
                -- (round 6 part two, P1c) a table with no field rule (most of the game state, the bot's memories):
                -- the loop below with every per-key condition at its value here (every key of a kept type kept but,
                -- in the bot's memory, the other seat's key), so the same entries in the same order, fewer
                -- operations per entry (round 7, C7: literally the same, a nil-copy table key included: both drop it)
                local drop_k = job.botmem and opp or nil
                local n = 0
                for k, x in pairs(v) do
                    local tk = type(k)
                    if (tk == "string" and k ~= drop_k) or tk == "number" or tk == "boolean" or tk == "table" then
                        local ck = k
                        if tk == "table" then
                            ck = freeze_value(job, k)
                        end
                        local tx = type(x)
                        local cx = (tx == "string" or tx == "number" or tx == "boolean") and x or freeze_value(job, x)
                        if ck ~= nil and cx ~= nil then
                            n = n + 1
                            ks[n] = ck
                            vs[n] = cx
                        end
                    end
                end
                c.n = n
                return c
            end
            local iter, st, k0 = pairs(v)
            if jb then
                iter, st, k0 = SN._journal_iter(v, jb)
            end
            for k, x in iter, st, k0 do
                local tk = type(k)
                local keep = true
                if tk == "string" then
                    keep = not (skip and skip[k]) and not (job.botmem and k == opp) and not (only and not only[k])
                    if rpath and only and not only[k] and type(x) ~= "function" then
                        -- (round 5, G-F) an unruled field of a shipped record: withheld, listed, trapped there
                        local wp = rpath .. "." .. k
                        job.mod_withheld[#job.mod_withheld + 1] = wp
                        SN.unruled[wp] = (SN.unruled[wp] or 0) + 1
                    end
                    if keep and mpath and not field_ships(mpath, k, x) then
                        keep = false
                        local rr = SN.FIELD_RULES[mpath] and SN.FIELD_RULES[mpath][k]
                        if rr ~= "cache" and rr ~= "mirror" then
                            job.mod_withheld[#job.mod_withheld + 1] = mpath .. "." .. k
                        end
                    end
                elseif tk == "number" then
                    keep = not (jb and k < jb) and (only == nil or rpath ~= nil)
                elseif tk ~= "boolean" then
                    keep = tk == "table"
                end
                if keep then
                    -- (round 7, REVIEW7B K-E / C7) a table key whose copy is nil (the other seat's record in the
                    -- bot's memory) drops its entry, as a value's does: `and ... or k` kept the LIVE table as the key,
                    -- which the encode then failed on (the whole capture went to the bot). The fast path above drops it
                    -- too, so the two loops now give literally the same entries
                    local ck = k
                    if tk == "table" then
                        ck = freeze_value(job, k)
                    end
                    local tx = type(x)
                    -- (a scalar is its own copy: no call; the address scan of strings is the encode's)
                    local cx = (tx == "string" or tx == "number" or tx == "boolean") and x or freeze_value(job, x)
                    if ck ~= nil and cx ~= nil then
                        local n = c.n + 1
                        c.n = n
                        ks[n] = ck
                        vs[n] = cx
                    end
                end
            end
            return c
        elseif tv == "userdata" or tv == "thread" then
            job.stats.userdata = job.stats.userdata + 1
            return nil
        elseif tv == "function" then
            -- (round 3, group 3) a function made from a name and data (Events.named: a position prompt's probe): its
            -- name and a copy of its arguments, so the far side makes the same function
            local nf = Events and Events.named_of and Events.named_of(v)
            if nf and type(nf.args) == "table" then
                local c = job.copy[v]
                if c ~= nil then
                    return c
                end
                c = { nf = nf.name }
                job.copy[v] = c
                c.a = freeze_value(job, nf.args)
                return c
            end
        end
        return v
    end

    ---The first step: everything shipped, copied at one instant.
    local function freeze(job)
        job.frozen = true
        -- (round 5, REVIEW5B H-I) the named functions this freeze did not meet (and older than the last one) go
        if Events and Events.named_prune then
            Events.named_prune()
        end
        local opts = job.opts
        local seat = job.seat
        job.copy, job.orig, job.nfrozen, job.addr_wanted = {}, {}, 0, {}
        job.dropset = {}
        for _, path in ipairs(SN.DROP) do
            local v = path_get(path)
            if type(v) == "table" then
                job.dropset[v] = true
            end
        end
        -- (round 3, design 4) the journal walks settled first, as every view build does before it reads the journal
        -- (AV.journal_events): what an open walk still holds is then what the seat may not read yet
        if AgentView and AgentView.journal_walk_settle_all and opts.settle ~= false then
            pcall(AgentView.journal_walk_settle_all)
        end
        job.late_drop = {}
        job.rules = SN.redaction(seat)
        job.opp = opp_of(seat)
        job.subskip = {}
        for _, s in ipairs(SN.SUBSKIP) do
            local t = path_get(s[1])
            if type(t) == "table" then
                job.subskip[t] = job.subskip[t] or {}
                job.subskip[t][s[2]] = true
            end
        end
        -- (round 4, F-D) the mirror's own memories nested in a Bot module table are left out by its field rules
        -- (SN.FIELD_RULES: "mirror"); the top-level ones in the roots' loop below
        -- (REVIEW3A D-A / D-E) a scalar slot of whichever seat computed it last (no owner to check): never shipped,
        -- listed (a trap in the mirror: a build that reads it before it writes it is refused)
        job.always_withheld = {}
        for _, s in ipairs(SN.SCALAR_SLOTS) do
            local t = path_get(s[1])
            if type(t) == "table" and rawget(t, s[2]) ~= nil then
                job.subskip[t] = job.subskip[t] or {}
                job.subskip[t][s[2]] = true
                job.always_withheld[#job.always_withheld + 1] = s[1] .. "." .. s[2]
            end
        end
        -- (REVIEW4A E-B) the Bot module tables, by identity: their fields go through SN.FIELD_RULES
        job.modules, job.mod_withheld = {}, {}
        for path in pairs(SN.FIELD_RULES) do
            if str_test("bot", path, T_BOT) then
                local t = path_get(path)
                if type(t) == "table" then
                    job.modules[t] = path
                end
            end
        end
        local J = AgentView and AgentView.J
        if type(J) == "table" and type(J.lines) == "table" and not opts.full_journal then
            job.jlines = J.lines
            job.jbase = ((type(J.cursor) == "table" and tonumber(J.cursor[seat])) or 0) + 1
        end
        -- (round 5, REVIEW5A G-G) AgentView.cur is the mirror's own EXCEPT its staged_idx, which code inside TTS
        -- reads (AV.values): TTS owns it, so it is captured every time and the mirror takes it at every load
        -- (round 5) the seat's own open look (Ark's Vision): is each card it looked at still at its place (the text
        -- says so; the deck order itself never ships)
        local pd = State and State.pending_decision
        local lc = type(pd) == "table" and pd.player_key == seat and type(pd.context) == "table" and pd.context.cards
        job.looked_still = false
        if pd and pd.type == "arks_vision" and type(lc) == "table" and AgentView and AgentView.looked_still then
            local bits = {}
            for i, c in ipairs(lc) do
                bits[i] = AgentView.looked_still(seat, i, c) and "1" or "0"
            end
            job.looked_still = table.concat(bits)
        end
        -- (round 6, REVIEW6B J-B) the seat's own open look at the top of its deck (Hunter's Sense: "look at the top 3
        -- cards of your deck"): the names the in-TTS text shows (Phases._peek_top, read now, in the freeze), only
        -- while that seat's own card-name pick of a peeking card is pending; never any other deck order
        job.peek_top = false
        local dkt = AgentView and rawget(AgentView, "DECK_TAKE")
        local pctx = type(pd) == "table" and pd.player_key == seat and type(pd.context) == "table" and pd.context or nil
        local ptk = pctx
            and pd.type == "action_select_spell_slot_card_name"
            and type(dkt) == "table"
            and dkt[pctx.card_name or ""]
        if type(ptk) == "table" and type(ptk.peek) == "number" and Phases and Phases._peek_top then
            local okp, top = pcall(Phases._peek_top, seat, ptk.peek)
            if okp and type(top) == "table" then
                local names = {}
                for i, c in ipairs(top) do
                    names[i] = tostring(c)
                end
                job.peek_top = table.concat(names, string.char(10))
            end
        end
        local avc = AgentView and rawget(AgentView, "cur")
        local si = type(avc) == "table" and rawget(avc, "staged_idx") or nil
        job.staged_idx = (type(si) == "number" and si == si and si ~= math.huge and si ~= -math.huge) and si or false
        local base = SN._fnbase or {}
        local tsig = SN.terrain_sig()
        job.tsig = tsig
        local terrain = State and State.terrain_pieces
        local roots = {} -- path -> frozen value (a copy, a scalar, or a tag)
        local fnfields, skipped, withheld = {}, {}, {}
        local tried_own = SN.tried_ship(seat)
        local own_act = SN.tried_own(seat)
        for _, p in ipairs(job.always_withheld or {}) do
            withheld[#withheld + 1] = p
        end
        -- (REVIEW3A D-A, M-3) a nested single slot that is not the seat's: dropped from its module table, listed
        for _, path in ipairs(SN.NESTED_SLOTS) do
            local v = path_get(path)
            if type(v) == "table" and not SN.slot_owned(v, seat) then
                job.rules[v] = "drop"
                withheld[#withheld + 1] = path
            end
        end
        local function is_const(g, k)
            return k:find("^%u[%u%d_]*$") ~= nil and not SN.KEEP_CONST[g .. "." .. k]
        end
        -- (round 6 part two, P1c) the key-only part of each root field's rule, memoised per (module, key): owned (0),
        -- statically withheld (2 / 3) or data (4 / 5), odd when it is the bot's memory of a seat (job.botmem). A pure
        -- function of the key and the load-time tables (SN.OWNED, SN.SEAT_CONFIG, SN.CACHES, SN.KEEP_CONST,
        -- SN.ALLOW, SN.BOT_OWNER), so the order and the outcome of every branch below are those of the walk without
        -- it; bounded (SN.CLASS_MEMO_MAX keys, emptied when full; no weak table), emptied at each pairing
        -- (SN.reset_fn_index) and by SN.class_memo_reset
        local cm = SN._class_memo
        if cm == nil or cm.n > SN.CLASS_MEMO_MAX then
            cm = { n = 0, g = {}, m = {} }
            SN._class_memo = cm
        end
        local function classify(g, k, cache)
            if SN.OWNED[g .. "." .. k] then
                return 0
            end
            local bm = (g == "Bot" and not SN.SEAT_CONFIG[k]) and 1 or 0
            local skip = cache[k] or is_const(g, k) or not allowed(g, k) or (g == "Bot" and SN.BOT_OWNER[k] == nil)
            return (skip and 2 or 4) + bm
        end
        local prof = opts.profile
        for _, spec in ipairs(SN.ROOTS) do
            local g = str_test("root", spec, T_ROOT) or nil
            local mt = g and rawget(_G, g)
            local p0, n0 = prof and prof.clock(), job.nfrozen
            if type(mt) == "table" then
                local ff, sl = {}, {}
                local fb = base[g]
                local cache = SN.CACHES[g] or {}
                local gm = cm.g[g]
                if gm == nil then
                    gm = {}
                    cm.g[g] = gm
                end
                for k, v in pairs(mt) do
                    local cls = nil
                    if type(k) == "string" then
                        cls = gm[k]
                        if cls == nil then
                            cls = classify(g, k, cache)
                            gm[k] = cls
                            cm.n = cm.n + 1
                        end
                    end
                    if cls == 0 then
                        -- (round 4, F-D) the mirror's own memory: not captured, not listed (it is never trapped)
                        job.stats.owned = (job.stats.owned or 0) + 1
                    elseif cls ~= nil then
                        job.botmem = cls == 3 or cls == 5
                        if type(v) == "function" then
                            if not (fb and fb[k] == v) then
                                ff[k] = SN.fn_name(v) or false
                            end
                        elseif cls < 4 then
                            -- a cache, a constant, a field outside the allowlist, or (REVIEW3A D-A) a Bot field with no
                            -- declared owner rule: does not ship
                            sl[#sl + 1] = k
                        elseif g == "Bot" and k == "_tried" and not tried_own then
                            -- (round 3, design 2) the other seat's activation: its tried set is not the agent's.
                            -- (round 3, chained game KE decision 110) but when it IS the current activation's set,
                            -- its identity ships (the activation, the unit) with an empty names table that traps
                            -- every READ: the mirror's _activation_sync then keeps the plans as TTS's does (a
                            -- reaction or Chaotic Impulse plan of the seat's armed in the other seat's activation),
                            -- and a build that reads the other seat's tried names is refused
                            local act = State and State.current_activation
                            if
                                type(v) == "table"
                                and type(act) == "table"
                                and rawget(v, "act") == act
                                and rawget(v, "unit_id") == act.unit_id
                            then
                                roots[g .. "." .. k] = {
                                    v = {
                                        ks = { "act", "unit_id", "names" },
                                        vs = { freeze_value(job, act), act.unit_id, { ks = {}, vs = {}, n = 0 } },
                                        n = 3,
                                    },
                                }
                                withheld[#withheld + 1] = "Bot._tried.names"
                            else
                                withheld[#withheld + 1] = g .. "." .. k
                            end
                        elseif g == "Bot" and SN.BOT_OWNER[k] == "own_act" and not own_act then
                            withheld[#withheld + 1] = g .. "." .. k
                        elseif
                            g == "Bot"
                            and SN.BOT_OWNER[k] == "slot"
                            and not SN.slot_owned(v, seat)
                            and job.rules[v] ~= "opp_cast"
                        then
                            -- (REVIEW3A D-A) the other seat's plan (or nobody's provably): withheld
                            withheld[#withheld + 1] = g .. "." .. k
                        elseif v == terrain and tsig and opts.terrain_known == tsig then
                            roots[g .. "." .. k] = { tag = '{"t":"' .. esc(tsig) .. '"}' }
                        else
                            local c = freeze_value(job, v)
                            if c ~= nil then
                                roots[g .. "." .. k] = { v = c }
                            elseif type(v) == "table" then
                                sl[#sl + 1] = k
                            end
                        end
                    end
                end
                if fb then
                    for k in pairs(fb) do
                        if mt[k] == nil then
                            ff[k] = "~nil"
                        end
                    end
                    ff["~lean"] = true
                end
                fnfields[g] = ff
                table.sort(sl)
                skipped[g] = sl
            end
            if prof and g then
                -- (the harness's profile: the freeze's cost per root module)
                prof[g] = { ms = (prof.clock() - p0) * 1000, tables = job.nfrozen - n0 }
            end
        end
        job.botmem = false
        for _, spec in ipairs(SN.ROOTS) do
            if not str_test("star", spec, T_STAR) then
                local v = path_get(spec)
                if v ~= nil then
                    local c = freeze_value(job, v)
                    if c ~= nil then
                        roots[spec] = { v = c }
                    end
                end
            end
        end
        -- the live addresses the engine builds keys from (SN.ADDRESSED): wanted whenever shipped
        for _, path in ipairs(SN.ADDRESSED) do
            local t = path_get(path)
            if type(t) == "table" and job.copy[t] then
                job.addr_wanted[tostring(t)] = true
            end
        end
        roots["~handlers"] = { v = freeze_value(job, SN.value_handlers()) }
        -- (round 4, F-D) the identity tokens, each with its persistent identity: the mirror re-binds its own memories
        -- to the same TABLES of TTS (an activation that ended, a staged entry that moved down the list, a position
        -- table a move replaced: never mistaken for the one that now sits at its place)
        roots["~anchors"] = { v = freeze_value(job, SN.anchor_records(seat)) }
        -- (round 4, F-E) every handler's place in TTS's order
        roots["~order"] = { v = freeze_value(job, SN.handler_order()) }
        -- (round 3, group 3) the handlers made from a name: the far side registers them again
        local nh = SN.named_handlers()
        if #nh > 0 then
            roots["~named"] = { v = freeze_value(job, nh) }
        end
        for _, p in ipairs(job.mod_withheld or {}) do
            withheld[#withheld + 1] = p
        end
        if #withheld > 0 then
            table.sort(withheld)
            local wk = {}
            for i = 1, #withheld do
                wk[i] = i
            end
            roots["~withheld"] = { v = { ks = wk, vs = withheld, n = #withheld } }
        end
        -- (round 3, minor) a decision context of the other seat reached before its decision: out of every copy
        if next(job.late_drop) ~= nil then
            for _, c in pairs(job.copy) do
                if type(c) == "table" and c.ks then
                    local ks, vs, n = {}, {}, 0
                    for i = 1, c.n do
                        local k, x = c.ks[i], c.vs[i]
                        if not (job.late_drop[k] or job.late_drop[x]) then
                            n = n + 1
                            ks[n], vs[n] = k, x
                        end
                    end
                    c.ks, c.vs, c.n = ks, vs, n
                end
            end
            for k, r in pairs(roots) do
                if r.v ~= nil and job.late_drop[r.v] then
                    roots[k] = nil
                end
            end
        end
        job.froots, job.fnfields, job.skipped = roots, fnfields, skipped
        job.facts_due = opts.facts ~= false
        job.dropset, job.rules, job.subskip, job.copy = nil, nil, nil, nil
        -- the encode's state: ids by copy, the queue, the table texts
        job.ids, job.objs, job.queue, job.qh, job.tabs = {}, {}, {}, 1, {}
        job.chunks, job.chunked = {}, 0
        job.roots = {}
    end

    ---A shipped string that holds a live table address (bot.lua PP.game_token: epoch .. tostring(State.units)):
    ---the address is wanted in the snapshot's address map.
    -- (round 6, P1b) whether each short string holds a table address, kept like esc's text (the same reason)
    local addr_memo, addr_n = {}, 0
    local function has_addr(s)
        local m = addr_memo[s]
        if m ~= nil then
            return m
        end
        local r = s:find("table: ", 1, true) ~= nil
        if #s <= SN.ESC_MEMO_LEN then
            if addr_n >= SN.ESC_MEMO_MAX then
                addr_memo, addr_n = {}, 0
            end
            addr_memo[s] = r
            addr_n = addr_n + 1
        end
        return r
    end
    SN._has_addr = has_addr
    function SN._addr_memo_n()
        return addr_n
    end
    local function scan_addr(job, s)
        if has_addr(s) then
            for a in s:gmatch("table: [%w]+") do
                job.addr_wanted[a] = true
            end
        end
    end

    local function enc_value(job, v, where, k)
        local tv = type(v)
        if tv == "string" then
            scan_addr(job, v)
            return '"' .. esc(v) .. '"'
        elseif tv == "number" then
            return num(v)
        elseif tv == "boolean" then
            return v and "true" or "false"
        elseif tv == "table" and v.nf ~= nil and v.ks == nil then
            -- (round 3, group 3) a named function: { q = name, a = its arguments }
            local a = v.a ~= nil and enc_value(job, v.a, where, k) or "null"
            return '{"q":"' .. esc(v.nf) .. '","a":' .. a .. "}"
        elseif tv == "table" then
            local id = job.ids[v]
            if not id then
                id = #job.objs + 1
                job.ids[v] = id
                -- objs: the LIVE table this copy was made from (the capture's id map)
                job.objs[id] = job.orig[v] or v
                job.queue[#job.queue + 1] = v
            end
            return '{"r":' .. id .. "}"
        elseif tv == "function" then
            local name = SN.fn_name(v)
            if name then
                job.stats.named = job.stats.named + 1
                return '{"f":"' .. esc(name) .. '"}'
            end
            job.stats.closures = job.stats.closures + 1
            local cp = tostring(where) .. "." .. tostring(k)
            job.closure_paths[cp] = (job.closure_paths[cp] or 0) + 1
            return '{"f":false}'
        end
        return nil
    end

    ---A record of plain data made here (the world facts: arrays of scalars).
    local function record_of(t)
        local ks, vs, n = {}, {}, 0
        for k, x in pairs(t) do
            n = n + 1
            ks[n] = k
            vs[n] = type(x) == "table" and record_of(x) or x
        end
        return { ks = ks, vs = vs, n = n }
    end

    ---The roots' texts (step 2: the copies get their ids in a fixed order).
    local function encode_roots(job)
        local rn = {}
        for k in pairs(job.froots) do
            rn[#rn + 1] = k
        end
        table.sort(rn)
        for _, k in ipairs(rn) do
            local r = job.froots[k]
            job.roots[k] = r.tag or enc_value(job, r.v, k, "")
        end
        if job.tsig then
            job.roots["~tsig"] = '"' .. esc(job.tsig) .. '"'
        end
        if job.jbase then
            job.roots["~jbase"] = num(job.jbase)
        end
        job.roots["~seat"] = '"' .. esc(job.seat) .. '"'
        job.roots["~vm"] = '"' .. esc(SN.VM) .. '"'
        job.roots["~staged_idx"] = job.staged_idx and num(job.staged_idx) or "false"
        job.roots["~looked_still"] = job.looked_still and ('"' .. esc(job.looked_still) .. '"') or "false"
        job.roots["~peek_top"] = job.peek_top and ('"' .. esc(job.peek_top) .. '"') or "false"
        job.froots = nil
    end

    ---A budget: entries left, or a time limit (checked every SN.CHECK_EVERY entries).
    local function new_budget(job, n)
        local clock = job.opts.clock
        local b = { left = n, t0 = nil, n = 0 }
        if n and clock then
            local ok, t = pcall(clock)
            if ok and type(t) == "number" then
                b.clock, b.t0, b.limit = clock, t, SN.STEP_MS / 1000
                -- the entry count stays the fallback (a clock that does not move), with room for the time budget
                b.left = n * 20
            end
        end
        return b
    end

    local function spent(b)
        if not b.left then
            return false
        end
        b.n = b.n + 1
        if b.n >= b.left then
            return true
        end
        if b.clock and b.n % SN.CHECK_EVERY == 0 then
            local ok, t = pcall(b.clock)
            return ok and type(t) == "number" and t - b.t0 >= b.limit
        end
        return false
    end

    ---(round 6, P1b) `spent`, the clock read at every call (for steps whose items are TTS calls)
    local function spent_each(b)
        if not b.left then
            return false
        end
        b.n = b.n + 1
        if b.n >= b.left then
            return true
        end
        if b.clock and b.n > 1 then
            local ok, t = pcall(b.clock)
            return ok and type(t) == "number" and t - b.t0 >= b.limit
        end
        return false
    end

    ---Emit record `t` as far as the budget goes (its position kept in job.partial: the record is private).
    local function emit_table(job, t, b)
        local id = job.ids[t]
        local pt = job.partial
        if not (pt and pt.t == t) then
            pt = { t = t, i = 0, ks = {}, vs = {}, n = 0 }
            job.partial = pt
        end
        local ks, vs = pt.ks, pt.vs
        local rks, rvs, rn = t.ks, t.vs, t.n
        while true do
            if spent(b) then
                return false
            end
            local i = pt.i + 1
            if i > rn then
                break
            end
            pt.i = i
            local k, v = rks[i], rvs[i]
            local tk = type(k)
            local kt = nil
            if tk == "string" then
                scan_addr(job, k)
                kt = '"' .. esc(k) .. '"'
            elseif tk == "number" then
                kt = num(k)
            elseif tk == "boolean" then
                kt = k and "true" or "false"
            elseif tk == "table" then
                kt = enc_value(job, k, "key", "")
            end
            if kt then
                local vt = enc_value(job, v, id, k)
                if vt then
                    pt.n = pt.n + 1
                    ks[pt.n] = kt
                    vs[pt.n] = vt
                end
            end
        end
        job.partial = nil
        job.tabs[id] = "[["
            .. table.concat(ks, ",")
            .. "],["
            .. table.concat(vs, ",")
            .. (t.mode and ('],"' .. esc(t.mode) .. '"]') or "]]")
        job.stats.tables = job.stats.tables + 1
        job.stats.entries = job.stats.entries + pt.n + 1
        -- the text so far, in chunks (ids are dense and emitted in order)
        while job.chunked + SN.CHUNK_TABLES <= #job.tabs and job.tabs[job.chunked + SN.CHUNK_TABLES] do
            job.chunks[#job.chunks + 1] = table.concat(job.tabs, ",", job.chunked + 1, job.chunked + SN.CHUNK_TABLES)
            for i = job.chunked + 1, job.chunked + SN.CHUNK_TABLES do
                job.tabs[i] = true
            end
            job.chunked = job.chunked + SN.CHUNK_TABLES
        end
        return true
    end

    ---One step. Returns "done" or "more".
    function SN.step(job, budget)
        job.stats.steps = job.stats.steps + 1
        if not job.frozen then
            -- (round 4, F-F / F-C) the function-name index is finished first, a slice a step, never in one call
            if budget then
                -- (round 5, REVIEW5B H-G) the freeze never shares a step with the index's last slice
                local was_ready = SN.index_ready()
                if not SN.prepare_step() or not was_ready then
                    return "more"
                end
            end
            freeze(job)
            if budget then
                return "more"
            end
        end
        if job.froots then
            encode_roots(job)
        end
        if job.facts_due then
            -- the world facts (TTS objects), a few objects per step
            local fs = job.fstate
            if not fs then
                -- (round 5, L5) the object scan over steps (SN.FACTS_PER_STEP * 8 objects a step)
                local sc = job.fscan or SN.world_scan_begin(job.seat)
                job.fscan = sc
                if budget and not SN.world_scan_step(sc, SN.FACTS_PER_STEP * 8, job.opts.clock) then
                    return "more"
                elseif not budget then
                    SN.world_scan_step(sc, nil)
                end
                fs = { list = sc.out, i = 1, out = {} }
                job.fscan = nil
                job.fstate = fs
                -- (round 3, group 3 e) the object list in a step of its own, the facts under the step's time budget
                if budget then
                    return "more"
                end
            end
            local n = 0
            local fb = new_budget(job, budget and SN.FACTS_PER_STEP)
            -- (round 6, P1b) the clock read after every fact (each is several TTS calls), not every SN.CHECK_EVERY
            while fs.i <= #fs.list and (not budget or (n < SN.FACTS_PER_STEP * 20 and not spent_each(fb))) do
                local e = fs.list[fs.i]
                fs.i = fs.i + 1
                local f = fact_of(e.o, e.listed, e.terrain)
                if f then
                    fs.out[#fs.out + 1] = f
                end
                -- (round 6 part two, REVIEW6B J-F) the facts are read frames after the freeze: an object in motion
                -- (a smooth move still gliding, a piece held) is noted (never shipped: AgentLink takes the capture
                -- again once, a moment later, so its pose is the settled one the frozen state already says)
                if not job.moving then
                    local okm, mv = pcall(function()
                        local o = e.o
                        local held = o.held_by_color
                        return (o.isSmoothMoving and o.isSmoothMoving()) or (type(held) == "string" and held ~= "")
                    end)
                    if okm and mv then
                        job.moving = true
                    end
                end
                n = n + 1
            end
            if fs.i <= #fs.list then
                return "more"
            end
            job.facts_due = false
            job.fstate = nil
            job.roots["~world"] = enc_value(job, record_of(fs.out), "world", "")
            if budget then
                return "more"
            end
        end
        local b = new_budget(job, budget)
        while job.qh <= #job.queue do
            if not emit_table(job, job.queue[job.qh], b) then
                return "more"
            end
            job.qh = job.qh + 1
        end
        -- the address map: every shipped table whose live address a shipped string (or SN.ADDRESSED) wants
        if next(job.addr_wanted) ~= nil then
            job.ai = job.ai or 1
            while job.ai <= #job.objs do
                if spent(b) then
                    return "more"
                end
                local id = job.ai
                local s = tostring(job.objs[id])
                if job.addr_wanted[s] then
                    job.addr = job.addr or {}
                    job.addr[#job.addr + 1] = num(id) .. "," .. '"' .. esc(s) .. '"'
                end
                job.ai = id + 1
            end
        end
        return "done"
    end

    ---The snapshot text of a finished job. (round 6, P1a) `sliced`: one part a call (the function-field and skipped
    ---lists; the roots; the final join), nil until the last part returns the text -- the capture's finish frames
    ---(each part was ~1/3 of the old one-frame finish natively). Without it, every part in this call. The text is the
    ---same either way: the parts are the old body's own steps, in its order.
    function SN.finish(job, sliced)
        local f = job.fin
        if f == nil then
            f = { part = 1 }
            job.fin = f
        end
        while true do
            if f.part == 1 then
                local function lua_list_json(t)
                    local parts = {}
                    for k, v in pairs(t) do
                        if v == true or v == false then
                            parts[#parts + 1] = '"' .. esc(k) .. '":' .. tostring(v)
                        elseif v then
                            parts[#parts + 1] = '"' .. esc(k) .. '":"' .. esc(v) .. '"'
                        end
                    end
                    table.sort(parts)
                    return "{" .. table.concat(parts, ",") .. "}"
                end
                local ff, sk = {}, {}
                for g, t in pairs(job.fnfields or {}) do
                    ff[#ff + 1] = '"' .. esc(g) .. '":' .. lua_list_json(t)
                end
                for g, l in pairs(job.skipped or {}) do
                    local q = {}
                    for i, k in ipairs(l) do
                        q[i] = '"' .. esc(k) .. '"'
                    end
                    sk[#sk + 1] = '"' .. esc(g) .. '":[' .. table.concat(q, ",") .. "]"
                end
                table.sort(ff)
                table.sort(sk)
                f.ff, f.sk = table.concat(ff, ","), table.concat(sk, ",")
                f.part = 2
            elseif f.part == 2 then
                local rn = {}
                for k in pairs(job.roots) do
                    rn[#rn + 1] = k
                end
                table.sort(rn)
                local roots = {}
                for i, k in ipairs(rn) do
                    roots[i] = '"' .. esc(k) .. '":' .. job.roots[k]
                end
                f.roots = table.concat(roots, ",")
                f.part = 3
            else
                local body = {}
                for i, c in ipairs(job.chunks) do
                    body[i] = c
                end
                if job.chunked < #job.tabs then
                    body[#body + 1] = table.concat(job.tabs, ",", job.chunked + 1, #job.tabs)
                end
                local out = {
                    '{"v":',
                    num(SN.VERSION),
                    ',"code":"',
                    esc(tostring(SN.CODE or "")),
                    '","seat":"',
                    esc(job.seat),
                    '","roots":{',
                    f.roots,
                    '},"fnfields":{',
                    f.ff,
                    '},"skipped":{',
                    f.sk,
                    '},"addr":[',
                    table.concat(job.addr or {}, ","),
                    '],"tabs":[',
                    table.concat(body, ","),
                    "]}",
                }
                job.text = table.concat(out)
                job.fin = nil
                return job.text
            end
            if sliced then
                return nil
            end
        end
    end

    ---A whole capture in one call (the synchronous form). Returns the text and the job (its objs map the ids).
    function SN.capture(opts)
        local job = SN.begin(opts)
        SN.step(job, nil)
        return SN.finish(job), job
    end

    ---A capture spread over frames: `sched(fn)` runs fn later (TTS: Wait.frames(fn, 1)); an inline scheduler (the
    ---busted mock) makes it synchronous. `done(text, job)` when finished. The game is read in the first step only, so
    ---there is nothing to restart. Returns the job (job.cancel = true stops it; job.progress counts its steps).
    function SN.capture_async(opts, sched, done, budget)
        opts = opts or {}
        budget = budget or SN.SLICE_ENTRIES
        -- (REVIEW3B m3) a step that throws ends the capture at once with no text (the caller builds the decision
        -- itself), never a capture that waits for the stall guard
        local okb, job = pcall(SN.begin, opts)
        if not okb then
            done(nil, nil)
            return { progress = 0, cancel = true, failed = true }
        end
        job.progress = 0
        local function run()
            if job.cancel then
                return
            end
            -- (round 7, REVIEW7A L-H) until the game is read (the freeze), the caller's opts.still() says the item is
            -- still the one in front: another prompt raised meanwhile (the other seat's hand-gated window) is never
            -- read into a capture of this item: it ends stale, with no text
            if not job.frozen and type(opts.still) == "function" then
                local okst, still = pcall(opts.still)
                if not (okst and still) then
                    job.stale = true
                    done(nil, job)
                    return
                end
            end
            job.progress = job.progress + 1
            -- S178 speed fix: the finish (the final join of the text) is a step of its own, the frame after the
            -- last encode step (one join cannot be cut by the budget; two in one frame no longer happen)
            if job.encoded then
                -- (round 6, P1a) the finish over frames, a part each (SN.finish's `sliced`)
                local okf, text = pcall(SN.finish, job, true)
                if okf and text == nil then
                    sched(run)
                    return
                end
                done(okf and text or nil, job)
                return
            end
            local oks, r = pcall(SN.step, job, budget)
            if not oks then
                job.failed = true
                done(nil, job)
                return
            end
            if r == "done" then
                job.encoded = true
            end
            sched(run)
        end
        run()
        return job
    end

    -- -----------------------------------------------------------------------
    -- Decode (both sides): a strict JSON decoder for this module's own texts.
    -- -----------------------------------------------------------------------
    function SN.decode(s)
        local pos = 1
        local sub, byte, find = string.sub, string.byte, string.find
        local val
        local ESCMAP = { n = "\n", r = "\r", t = "\t", b = "\b", f = "\f", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
        local function ws()
            pos = find(s, "[^ \t\r\n]", pos) or (#s + 1)
        end
        local function str()
            local i = pos + 1
            local buf, bn = nil, 0
            while true do
                local j = find(s, '["\\]', i)
                if not j then
                    error("agent snapshot: an unterminated string")
                end
                if byte(s, j) == 34 then
                    local piece = sub(s, i, j - 1)
                    pos = j + 1
                    if buf then
                        bn = bn + 1
                        buf[bn] = piece
                        return table.concat(buf)
                    end
                    return piece
                end
                buf = buf or {}
                bn = bn + 1
                buf[bn] = sub(s, i, j - 1)
                local c = sub(s, j + 1, j + 1)
                if c == "u" then
                    local cp = tonumber(sub(s, j + 2, j + 5), 16)
                    if not cp then
                        error("agent snapshot: a bad escape")
                    end
                    bn = bn + 1
                    if cp < 128 then
                        buf[bn] = string.char(cp)
                    elseif cp < 2048 then
                        buf[bn] = string.char(192 + math.floor(cp / 64), 128 + cp % 64)
                    else
                        buf[bn] =
                            string.char(224 + math.floor(cp / 4096), 128 + math.floor(cp / 64) % 64, 128 + cp % 64)
                    end
                    i = j + 6
                else
                    local m = ESCMAP[c]
                    if not m then
                        error("agent snapshot: a bad escape")
                    end
                    bn = bn + 1
                    buf[bn] = m
                    i = j + 2
                end
            end
        end
        val = function()
            ws()
            local c = byte(s, pos)
            if c == 123 then
                pos = pos + 1
                local t = {}
                ws()
                if byte(s, pos) == 125 then
                    pos = pos + 1
                    return t
                end
                while true do
                    ws()
                    if byte(s, pos) ~= 34 then
                        error("agent snapshot: a key must be a string")
                    end
                    local k = str()
                    ws()
                    if byte(s, pos) ~= 58 then
                        error("agent snapshot: ':' expected")
                    end
                    pos = pos + 1
                    t[k] = val()
                    ws()
                    local d = byte(s, pos)
                    pos = pos + 1
                    if d == 125 then
                        return t
                    elseif d ~= 44 then
                        error("agent snapshot: ',' or '}' expected")
                    end
                end
            elseif c == 91 then
                pos = pos + 1
                local t, n = {}, 0
                ws()
                if byte(s, pos) == 93 then
                    pos = pos + 1
                    return t
                end
                while true do
                    n = n + 1
                    t[n] = val()
                    ws()
                    local d = byte(s, pos)
                    pos = pos + 1
                    if d == 93 then
                        return t
                    elseif d ~= 44 then
                        error("agent snapshot: ',' or ']' expected")
                    end
                end
            elseif c == 34 then
                return str()
            elseif c == 116 and sub(s, pos, pos + 3) == "true" then
                pos = pos + 4
                return true
            elseif c == 102 and sub(s, pos, pos + 4) == "false" then
                pos = pos + 5
                return false
            elseif c == 110 and sub(s, pos, pos + 3) == "null" then
                pos = pos + 4
                return nil
            end
            local a, b = find(s, "^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
            if not a then
                error("agent snapshot: a value expected at " .. pos)
            end
            pos = b + 1
            return tonumber(sub(s, a, b))
        end
        return val()
    end

    -- -----------------------------------------------------------------------
    -- Restore (the mirror): the graph's tables built again, the roots written into this state.
    -- -----------------------------------------------------------------------
    SN.closure_calls = 0
    local function closure_stub()
        SN.closure_calls = SN.closure_calls + 1
        error("agent mirror: a closure of the live engine was called (not shippable)", 2)
    end
    SN.closure_stub = closure_stub

    -- -----------------------------------------------------------------------
    -- (round 3, design 3) Unshipped = unreadable. In the mirror, a data field of State or Bot that TTS holds and the
    -- snapshot did not ship (not on the allowlist) reads as nil and is COUNTED (SN.trapped, by name): a build that
    -- read one is refused (Mirror.payload / Mirror.query), never served the value an earlier decision left here.
    -- A field withheld for the seat rule (the other seat's: SN.tried_own) is nil without a trap; the caches and the
    -- load-time constants are this runtime's own.
    -- -----------------------------------------------------------------------
    ---(REVIEW4A E-B) every root that ships: a field it holds with no rule traps here
    SN.TRAP_ROOTS = {
        "State",
        "Bot",
        "AgentView",
        "Engagement",
        "Phases",
        "Movement",
        "Bridge",
        "Placement",
        "Geometry",
        "Turns",
        "ResolutionStack",
    }
    SN.trapped = {}
    SN.trap_hits = 0
    SN._traps = {}

    local function const_field(g, k)
        return type(k) == "string" and k:find("^%u[%u%d_]*$") ~= nil and not SN.KEEP_CONST[g .. "." .. k]
    end

    ---@param g table the decoded snapshot
    ---@param vals table its decoded roots
    function SN.install_traps(g, vals)
        SN.trapped, SN.trap_hits, SN._traps = {}, 0, {}
        local skipped = g.skipped or {}
        local withheld = {}
        for _, p in ipairs(type(vals["~withheld"]) == "table" and vals["~withheld"] or {}) do
            withheld[p] = true
        end
        -- (REVIEW3A) the withheld plans, for the readers that ask for the agent seat's plan only (Bot._plan_read)
        SN.withheld_now = withheld
        for _, gname in ipairs(SN.TRAP_ROOTS) do
            local mt = rawget(_G, gname)
            if type(mt) == "table" then
                local traps = {}
                local cache = SN.CACHES[gname] or {}
                for _, k in ipairs(skipped[gname] or {}) do
                    if not cache[k] and not const_field(gname, k) and type(rawget(mt, k)) ~= "function" then
                        rawset(mt, k, nil)
                        traps[k] = true
                    end
                end
                for p in pairs(withheld) do
                    local k = p:match("^" .. gname .. "%.([%w_]+)$")
                    if k and type(rawget(mt, k)) ~= "function" then
                        rawset(mt, k, nil)
                        -- (REVIEW3A D-B) a withheld plan read here is a counted refusal, never a silent nil
                        if not SN.SOFT_WITHHELD[p] then
                            traps[k] = true
                        end
                    end
                end
                SN._traps[gname] = traps
                if getmetatable(mt) == nil then
                    setmetatable(mt, {
                        -- (REVIEW3A) a trapped field this runtime's own build writes first is its own value after
                        __newindex = function(t, k, v)
                            local tr = SN._traps[gname]
                            if tr and tr[k] then
                                tr[k] = nil
                            end
                            rawset(t, k, v)
                        end,
                        __index = function(_, k)
                            local tr = SN._traps[gname]
                            if tr and tr[k] then
                                SN.trap_hits = SN.trap_hits + 1
                                local name = gname .. "." .. tostring(k)
                                SN.trapped[name] = (SN.trapped[name] or 0) + 1
                            end
                            return nil
                        end,
                    })
                end
            end
        end
    end

    ---(REVIEW3A M-3 / D-B) a nested withheld slot (Bot._M6S1.plan): a trap on its parent table (a fresh table the
    ---restore made, no metatable of its own), so a build that reads it is refused.
    SN._nested_armed = {}
    local NESTED_MT = {}
    function SN.install_nested_traps(vals)
        SN._nested_armed = {}
        for _, p in ipairs(type(vals["~withheld"]) == "table" and vals["~withheld"] or {}) do
            local rt = SN.READ_TRAPS[p] and path_get(p) or nil
            if type(rt) == "table" and getmetatable(rt) == nil then
                setmetatable(rt, {
                    __index = function()
                        SN.trap_hits = SN.trap_hits + 1
                        SN.trapped[p] = (SN.trapped[p] or 0) + 1
                        return nil
                    end,
                })
            end
            local parent_path, k = p:match("^(.+)%.([%w_]+)$")
            if parent_path and parent_path:find(".", 1, true) and not SN.SOFT_WITHHELD[p] and not SN.READ_TRAPS[p] then
                local parent = path_get(parent_path)
                local mt = type(parent) == "table" and getmetatable(parent) or nil
                if type(parent) == "table" and (mt == nil or rawget(mt, "~nested") == NESTED_MT) then
                    rawset(parent, k, nil)
                    SN._nested_armed[parent_path .. "|" .. k] = p
                    if mt == nil then
                        setmetatable(parent, {
                            ["~nested"] = NESTED_MT,
                            __newindex = function(t, kk, v)
                                SN._nested_armed[parent_path .. "|" .. tostring(kk)] = nil
                                rawset(t, kk, v)
                            end,
                            __index = function(_, kk)
                                local name = SN._nested_armed[parent_path .. "|" .. tostring(kk)]
                                if name then
                                    SN.trap_hits = SN.trap_hits + 1
                                    SN.trapped[name] = (SN.trapped[name] or 0) + 1
                                end
                                return nil
                            end,
                        })
                    end
                end
            end
        end
    end

    ---The mirror's tostring: a table the snapshot recorded an address for answers that address (the live text).
    SN._addr = nil
    function SN.install_addresses(amap)
        SN._addr = amap
        if SN._real_tostring == nil then
            local real = tostring
            SN._real_tostring = real
            tostring = function(v) -- luacheck: ignore 121
                local m = SN._addr
                if m ~= nil and type(v) == "table" then
                    local a = m[v]
                    if a then
                        return a
                    end
                end
                return real(v)
            end
        end
    end

    local function split(path)
        local parts = {}
        for part in path:gmatch("[^%.]+") do
            parts[#parts + 1] = part
        end
        return parts
    end

    ---The mirror's terrain cache: sig -> { graph = the pieces' own graph (decoded values), root = its root }.
    SN._terrain = {}

    ---Pull the terrain pieces' subgraph out of a decoded snapshot, re-numbered, under its signature.
    local function keep_terrain(g, tsig)
        local ref = g.roots["State.terrain_pieces"]
        if type(ref) ~= "table" or not ref.r then
            return
        end
        local map, order = {}, {}
        local stack = { ref.r }
        while #stack > 0 do
            local i = table.remove(stack)
            if not map[i] then
                order[#order + 1] = i
                map[i] = #order
                local rec = g.tabs[i]
                for _, part in ipairs({ rec[1], rec[2] }) do
                    for _, v in ipairs(part) do
                        if type(v) == "table" and v.r then
                            stack[#stack + 1] = v.r
                        end
                    end
                end
            end
        end
        local tabs = {}
        local function rn(v)
            if type(v) == "table" and v.r then
                return { r = map[v.r] }
            end
            return v
        end
        for j, i in ipairs(order) do
            local rec = g.tabs[i]
            local ks, vs = {}, {}
            for q = 1, #rec[1] do
                ks[q] = rn(rec[1][q])
                vs[q] = rn(rec[2][q])
            end
            tabs[j] = { ks, vs }
        end
        SN._terrain = { [tsig] = { tabs = tabs } }
    end

    ---Rebuild the graph's values into this state. `premap` (id -> an existing table) keeps identity; for those the
    ---data is replaced and their functions kept. Returns the root values, missing names, counts, built.
    function SN.materialize(g, premap, keep)
        local built = {}
        local tabs = g.tabs or {}
        local missing = {}
        local counts = { stubs = 0, merged = 0, kept_fns = 0 }
        -- (round 3, group 3) every function name resolved BEFORE anything is written: a name's path runs through
        -- tables this very load replaces (Bot._M7.DECK_DRAWS: measured, game H7 -- a stub from decision 111 on)
        -- The far side's own names, taken once, before its first load wrote anything (its boot state): a name is
        -- the function this runtime booted with there, never a value an earlier load left (a stub included)
        if SN._boot_fn == nil then
            SN._boot_fn = {}
            for f, name in pairs(build_fn_index()) do
                if SN._boot_fn[name] == nil then
                    SN._boot_fn[name] = f
                end
            end
        end
        local fnames = {}
        local function pre(v)
            if type(v) == "table" and type(v.f) == "string" and fnames[v.f] == nil then
                -- (round 4, F-F) only this runtime's boot index: the same code, the same walk, the same names (a
                -- name it lacks is a closure of the live game: a stub, never a value an earlier load left here)
                local f = SN._boot_fn[v.f]
                fnames[v.f] = (type(f) == "function" and f ~= closure_stub) and f or false
            end
        end
        for _, v in pairs(g.roots or {}) do
            pre(v)
        end
        for i = 1, #tabs do
            local rec = tabs[i]
            if type(rec) == "table" then
                for _, x in ipairs(type(rec[1]) == "table" and rec[1] or {}) do
                    pre(x)
                end
                for _, x in ipairs(type(rec[2]) == "table" and rec[2] or {}) do
                    pre(x)
                end
            end
        end
        local function dec(v)
            if type(v) ~= "table" then
                return v
            end
            if v.r then
                return built[v.r]
            elseif v.f ~= nil then
                if v.f then
                    local f = fnames[v.f]
                    if type(f) == "function" then
                        return f
                    end
                    missing[v.f] = true
                end
                counts.stubs = counts.stubs + 1
                return closure_stub
            elseif v.q ~= nil then
                -- (round 3, group 3) a named function (Events.named): made here from its name and arguments; an
                -- unknown name is a stub (a build that calls it is refused)
                if type(v.q) == "string" and type(Events.RECIPES[v.q]) == "function" then
                    return Events.named(v.q, dec(v.a))
                end
                counts.stubs = counts.stubs + 1
                return closure_stub
            elseif v.x then
                if v.x == "inf" then
                    return math.huge
                elseif v.x == "-inf" then
                    return -math.huge
                end
                return 0 / 0
            end
            return nil
        end
        premap = premap or {}
        keep = keep or {}
        for i = 1, #tabs do
            built[i] = premap[i] or {}
        end
        for i = 1, #tabs do
            local rec = tabs[i]
            local t = built[i]
            local keys, vals = rec[1], rec[2]
            if type(rec[3]) == "string" and getmetatable(t) == nil then
                setmetatable(t, { __mode = rec[3] })
            end
            if premap[i] then
                counts.merged = counts.merged + 1
                local live = {}
                for j = 1, #keys do
                    local k = dec(keys[j])
                    if k ~= nil then
                        live[k] = true
                        local v = vals[j]
                        if type(v) == "table" and v.f == false and type(t[k]) == "function" then
                            counts.kept_fns = counts.kept_fns + 1
                        else
                            t[k] = dec(v)
                        end
                    end
                end
                local kp = keep[t] or {}
                local drop = {}
                for k, v in pairs(t) do
                    if not live[k] and not kp[k] and (type(v) ~= "function" or v == closure_stub) then
                        drop[#drop + 1] = k
                    end
                end
                for _, k in ipairs(drop) do
                    t[k] = nil
                end
            else
                for j = 1, #keys do
                    local k = dec(keys[j])
                    if k ~= nil then
                        t[k] = dec(vals[j])
                    end
                end
            end
        end
        local out = {}
        for path, v in pairs(g.roots or {}) do
            out[path] = dec(v)
        end
        return out, missing, counts, built
    end

    ---The single-field roots of the last restore, written again (the mirror calls it after its rehydrate too).
    function SN.apply_single_fields()
        local L = SN._last
        if not L then
            return
        end
        for _, spec in ipairs(SN.ROOTS) do
            if not spec:find("%*$") then
                local parts = split(spec)
                local parent = _G
                for i = 1, #parts - 1 do
                    parent = type(parent) == "table" and rawget(parent, parts[i]) or nil
                end
                if type(parent) == "table" then
                    parent[parts[#parts]] = L.vals[spec]
                end
            end
        end
    end

    ---Write a decoded snapshot into this state (the mirror). Returns missing names and counts; SN._last keeps what
    ---the write-back needs (the graph, the built tables, the roots shipped).
    function SN.restore(g)
        -- (round 4, F-D) the mirror's own memories, before this load replaces the state they were made against
        local oseat = g.roots and g.roots["~seat"]
        local stash = SN.owned_stash(type(oseat) == "string" and oseat or "player2")
        -- the terrain once per game
        local tsig = g.roots["~tsig"]
        local tref = g.roots["State.terrain_pieces"]
        if type(tref) == "table" and tref.t then
            local hold = SN._terrain[tref.t]
            if not hold then
                error("agent mirror: the terrain this snapshot names is not held")
            end
            g.roots["State.terrain_pieces"] = nil
            g._terrain_tabs = hold.tabs
        elseif tsig then
            keep_terrain(g, tsig)
        end
        -- tables this state holds at the same path keep their identity (file-local upvalues alias them)
        local premap, used = {}, {}
        local function walk(ref, existing, depth)
            if type(ref) ~= "table" or not ref.r or type(existing) ~= "table" or premap[ref.r] or depth > 6 then
                return
            end
            if used[existing] then
                return
            end
            used[existing] = true
            premap[ref.r] = existing
            local rec = g.tabs[ref.r]
            for j = 1, #rec[1] do
                local k = rec[1][j]
                local v = rec[2][j]
                -- only the root tables themselves (the upvalue aliases are roots: J, RM, H, PP, ...): a deeper table
                -- kept from the last decision would carry that decision's stale fields
                if depth < 0 and type(k) == "string" and type(v) == "table" and v.r then
                    local sub = rawget(existing, k)
                    if type(sub) == "table" then
                        walk(v, sub, depth + 1)
                    end
                end
            end
        end
        local rnames = {}
        for path in pairs(g.roots) do
            rnames[#rnames + 1] = path
        end
        table.sort(rnames)
        for _, path in ipairs(rnames) do
            local v = g.roots[path]
            if path:sub(1, 1) ~= "~" and type(v) == "table" and v.r then
                walk(v, path_get(path), 0)
            end
        end
        -- fields inside shipped tables that were not shipped (caches): this state keeps its own
        local keep = {}
        for _, s in ipairs(SN.SUBSKIP) do
            local t = path_get(s[1])
            if type(t) == "table" then
                keep[t] = keep[t] or {}
                keep[t][s[2]] = true
            end
        end
        local vals, missing, counts, built = SN.materialize(g, premap, keep)
        if g._terrain_tabs then
            local tv = SN.materialize({ tabs = g._terrain_tabs, roots = { x = { r = 1 } } })
            vals["State.terrain_pieces"] = tv.x
        end
        -- addresses
        local amap = nil
        local addr = g.addr or {}
        for i = 1, #addr, 2 do
            local t = built[addr[i]]
            if t then
                amap = amap or {}
                amap[t] = addr[i + 1]
            end
        end
        SN.install_addresses(amap)
        -- each module: data fields the live state lacks are dropped (unless skipped); function fields as listed
        local skipped = g.skipped or {}
        for gname, ff in pairs(g.fnfields or {}) do
            local mt = rawget(_G, gname)
            if type(mt) == "table" then
                local sk = {}
                for _, k in ipairs(skipped[gname] or {}) do
                    sk[k] = true
                end
                local lean = ff["~lean"] == true
                local drop = {}
                for k, v in pairs(mt) do
                    if type(k) == "string" and not sk[k] then
                        if type(v) == "function" then
                            if ff[k] == nil and not lean then
                                drop[#drop + 1] = k
                            end
                        elseif vals[gname .. "." .. k] == nil then
                            drop[#drop + 1] = k
                        end
                    end
                end
                for _, k in ipairs(drop) do
                    mt[k] = nil
                end
                -- lean: a function field the snapshot does not list is this runtime's load-time one (one set by an
                -- earlier decision's snapshot never stays: review A minor)
                local fb = lean and SN._fnbase and SN._fnbase[gname]
                if fb then
                    local reset = {}
                    for k, v in pairs(mt) do
                        if type(k) == "string" and type(v) == "function" and fb[k] ~= v and ff[k] == nil then
                            reset[#reset + 1] = k
                        end
                    end
                    for _, k in ipairs(reset) do
                        mt[k] = fb[k]
                    end
                end
                for k, name in pairs(ff) do
                    if k ~= "~lean" then
                        if name == "~nil" then
                            mt[k] = nil
                        elseif name then
                            local f = path_get(name)
                            if type(f) == "function" then
                                mt[k] = f
                            else
                                missing[name] = true
                            end
                        elseif type(mt[k]) ~= "function" then
                            counts.stubs = counts.stubs + 1
                            mt[k] = closure_stub
                        else
                            counts.kept_fns = counts.kept_fns + 1
                        end
                    end
                end
            end
        end
        local names = {}
        for path in pairs(vals) do
            if path:sub(1, 1) ~= "~" then
                names[#names + 1] = path
            end
        end
        table.sort(names)
        for _, path in ipairs(names) do
            local parts = split(path)
            local parent = _G
            for i = 1, #parts - 1 do
                local nxt = rawget(parent, parts[i])
                if type(nxt) ~= "table" then
                    nxt = {}
                    rawset(parent, parts[i], nxt)
                end
                parent = nxt
            end
            parent[parts[#parts]] = vals[path]
        end
        SN.owned_last = SN.owned_put(stash, g.roots["~vm"], vals["~anchors"])
        SN.adopt_tts_owned(g)
        SN.install_traps(g, vals)
        SN.install_nested_traps(vals)
        -- (round 8, M-B) the resolve count is not shipped; the builds read it only in cache keys: this load's own
        -- serial (a new value at every load, the same through the builds of one load)
        SN.loads = (SN.loads or 0) + 1
        if type(State) == "table" then
            State._decision_resolve_count = SN.loads
        end
        -- the journal's lines before the agent seat's cursor were not shipped: placeholders keep the indices
        local jbase = tonumber(g.roots["~jbase"])
        local J = AgentView and AgentView.J
        if jbase and type(J) == "table" and type(J.lines) == "table" then
            for i = 1, jbase - 1 do
                if J.lines[i] == nil then
                    J.lines[i] = { kind = "decision", text = "", unshipped = true }
                end
            end
        end
        SN._last = { g = g, built = built, vals = vals, world = vals["~world"] }
        SN.apply_single_fields()
        SN.wb_begin()
        return missing, counts
    end

    -- -----------------------------------------------------------------------
    -- Write-back v4 (round 3, design 1): the mirror is UNTRUSTED. What its builds changed in the view's and the
    -- bot's memory comes back as DATA: per writable path (SN.SHAPES) a declared shape and a mode. The mod builds every
    -- value fresh from the data and checks it against its shape before anything is written (all or nothing). No
    -- function and no reference to a live table crosses the boundary: the only live tables a value may name are the
    -- identity tokens the engine itself keeps in these memories (anchors: State.units, the activation under way, the
    -- decision's item, a unit's or a husk's position, a staged entry), each only where its shape names it. The
    -- write-backs of one capture are numbered (seq): one applies only after a lower one, never twice. The rows of a
    -- phase II decision ride in the same object as data; AgentView.rows_from_data rebuilds and checks them.
    --
    -- Text: { "v": 4, "seq": n, "w": { [path] = <graph> }, "rows": <graph> }. A graph is { root, tabs = [ [keys],
    -- [vals] ]... }: { "r": i } a table of the value, { "a": name, "k": key } an anchor, { "z": 1 } nil (the path or
    -- the field is cleared), { "nil": true } Bot.NIL, { "rcp": name, "args": { "r": i } } a delivery made from a
    -- recipe (rows only), { "x": "inf" | "-inf" | "nan" } a number JSON cannot write. A "fields" path is
    -- { "fields": { [field] = <graph> } }: only the fields that changed.
    -- -----------------------------------------------------------------------

    SN.WB_VERSION = 4
    ---The most tables one write-back (or one rows list) may hold.
    SN.WB_MAX_TABLES = 20000

    -- Shapes: { s, n, b = the scalar types allowed; f = { field = shape } a record's fields; m = the shape of any
    -- other key's value; k = the kind of those keys ("any", "s", "n", or an anchor name: "stg"); max = entries; a = {
    -- anchor names allowed }; nonil = never cleared; seat = a string that must be the agent's seat; weak = the
    -- table's __mode }. A table fits only where f or m is set. The shapes have a finite depth: a cycle never fits.
    local SH = { S = { s = true }, N = { n = true }, B = { b = true } }
    local function data(depth, max)
        local d = { s = true, n = true, b = true }
        if depth > 0 then
            d.m = data(depth - 1, max)
            d.k = "any"
            d.max = max or 256
        end
        return d
    end
    local function rec(fields, more)
        return { f = fields, m = more, k = more and "any" or nil, max = 256 }
    end
    local function map(v, k, max)
        return { m = v, k = k or "any", max = max or 256 }
    end
    local function with(base, extra)
        local n = {}
        for k, x in pairs(base) do
            n[k] = x
        end
        for k, x in pairs(extra) do
            n[k] = x
        end
        return n
    end
    local function anchor(names, base)
        local a = {}
        for _, x in ipairs(names) do
            a[x] = true
        end
        return with(base or {}, { a = a })
    end
    SN.shape_data = data

    local ACT = anchor({ "act" }, data(3))
    local SEAT = { s = true, seat = true, nonil = true }
    ---A whole number from `lo` (an index or a count: a negative one would make a later build read before a list).
    local function int(lo, nonil)
        return { n = true, int = true, min = lo, nonil = nonil }
    end

    -- (S178 round 6 part two, REVIEW6A I-B, the write-back half) every STRING a write-back may set is a closed set, a
    -- fixed format or a value of TTS's own state, checked after its shape (`check(value, seat, live)` -> nil, or a
    -- rule; never a value in the reason). Where each is read: AgentView.codes by AB.code / AB.uid_of (the agent's text
    -- built in TTS, an answer's "E2"); AgentView.private by AB.take_private (the agent's text built in TTS); the Bot
    -- memories by the bot's own comparisons and lookups only (never printed). All of them ship in the next capture.
    local function units_has(uid)
        return type(uid) == "string" and State and type(State.units) == "table" and State.units[uid] ~= nil
    end
    local function card_known(name)
        return type(name) == "string" and type(CARD_DB) == "table" and CARD_DB[name] ~= nil
    end
    local WB_CHECK = {}
    ---AgentView.codes: a unit's code is "M<n>" / "E<n>" (n up to its counter), one code per unit; a unit is one TTS
    ---holds now (State.units) or one TTS had already coded with that very code (a unit removed since keeps it); a new
    ---code's letter is the unit's side
    function WB_CHECK.codes(v, seat, live)
        local lu = type(live) == "table" and type(live.unit) == "table" and live.unit or {}
        -- (round 7, REVIEW7A L-D) the counters are bounded by TTS's OWN counts, never by numbers of the same
        -- write-back: each side's counter is at least TTS's and at most TTS's plus that side's units on the table that
        -- TTS has not coded yet (a write-back can only code a unit TTS holds)
        local l_own = type(live) == "table" and tonumber(live.n_own) or 0
        local l_opp = type(live) == "table" and tonumber(live.n_opp) or 0
        local new_own, new_opp = 0, 0
        for uid, u in pairs(State and type(State.units) == "table" and State.units or {}) do
            if lu[uid] == nil and type(u) == "table" then
                if u.owner == seat then
                    new_own = new_own + 1
                else
                    new_opp = new_opp + 1
                end
            end
        end
        if v.n_own < l_own or v.n_own > l_own + new_own or v.n_opp < l_opp or v.n_opp > l_opp + new_opp then
            return "a unit code counter outside TTS's own counts"
        end
        local seen = {}
        for uid, c in pairs(v.unit) do
            local l, n = tostring(c):match("^([ME])(%d+)$")
            n = tonumber(n)
            if not l or n < 1 or n > ((l == "M") and v.n_own or v.n_opp) then
                return "a unit code not of the form M<n> / E<n> within its counter"
            end
            if seen[c] then
                return "two units with one code"
            end
            seen[c] = true
            if lu[uid] ~= c then
                if not units_has(uid) then
                    return "a unit code for a unit TTS does not hold"
                end
                if (State.units[uid].owner == seat) ~= (l == "M") then
                    return "a unit code of the wrong side"
                end
            end
        end
        return nil
    end
    ---AgentView.private.<seat> ("take", S178 round 8, VERIFY8 F1): the lines the mirror told, each one TTS holds
    ---and has not already removed for this capture. `v`: the told lines (a list); `live`: TTS's list; `led`: the
    ---capture's ledger { [line] = times removed already } (each write-back of a capture is cumulative). Returns the
    ---lines to remove now (in the told order), or nil and a rule.
    function WB_CHECK.take_private(v, live, led)
        local n = 0
        for _ in pairs(v) do
            n = n + 1
        end
        for i = 1, n do
            if v[i] == nil then
                return nil, "told private lines that are not a list"
            end
        end
        local held = {}
        for _, x in ipairs(type(live) == "table" and live or {}) do
            if type(x) == "string" then
                held[x] = (held[x] or 0) + 1
            end
        end
        local told, out = {}, {}
        for _, x in ipairs(v) do
            told[x] = (told[x] or 0) + 1
            if told[x] > (led[x] or 0) then
                if (held[x] or 0) < 1 then
                    return nil, "a private line TTS does not hold"
                end
                held[x] = held[x] - 1
                out[#out + 1] = x
            end
        end
        return out
    end
    ---Bot._dp_kept.<seat>: the kept spells are cards, each `true`
    function WB_CHECK.dp_kept(v)
        if type(v.names) ~= "table" then
            return "kept names that are not a list"
        end
        for k, x in pairs(v.names) do
            if not card_known(k) or x ~= true then
                return "a kept name that is not a card"
            end
        end
        return nil
    end
    ---Bot._last_sample: the sampler's own counters (lua/bot.lua Bot._sample_moves_raw and its callers)
    WB_CHECK.SAMPLE_KEYS = {
        calls = true,
        expansions = true,
        kept = true,
        total = true,
        searches = true,
        route_expansions = true,
        route_legs = true,
        route_searches = true,
        spread_calls = true,
        boost_calls = true,
    }
    function WB_CHECK.last_sample(v)
        for k in pairs(v) do
            if not WB_CHECK.SAMPLE_KEYS[k] then
                return "a sampler counter the bot does not keep"
            end
        end
        return nil
    end
    ---Bot._tried: the activation's unit (the one under way) and the tried keys' own format (_tried_key:
    ---"<kind>:<name>@<ap>", _granted_tried_key: "granted_skill:<unit>:<name>@<budget>"), each `true`; a spell's name
    ---is a card
    WB_CHECK.TRIED_KINDS = { spell = true, skill = true, legacy = true, relic = true, granted_skill = true }
    ---(round 7, REVIEW7A L-E) the relic verbs' engine button ids (effects/active_relics.lua; the bot's _tried_key)
    WB_CHECK.TRIED_RELICS = { fang_melee = true, fang_ranged = true, spelleater = true, everkeep = true }
    local function skill_of_unit(uid, name)
        if not (type(name) == "string" and APSkills and type(APSkills.DEFINITIONS) == "table") then
            return false
        end
        if APSkills.DEFINITIONS[name] == nil or not units_has(uid) then
            return false
        end
        -- (EffectRegistry.has_skill answers the skill's LEVEL, or nil / false)
        local ok, has = pcall(EffectRegistry.has_skill, uid, name)
        return ok and has ~= nil and has ~= false
    end
    ---(round 8, M-G) a skill TTS knows as one (an APSkills.DEFINITIONS entry), whoever has it
    local function known_skill(name)
        return type(name) == "string"
            and APSkills ~= nil
            and type(APSkills.DEFINITIONS) == "table"
            and APSkills.DEFINITIONS[name] ~= nil
    end
    local function legacy_skill_of(seat, name)
        local p = State and State.players and State.players[seat]
        local card = p and type(p.legacy_card) == "string" and CARD_DB and CARD_DB[p.legacy_card]
        if not card then
            return false
        end
        if name == p.legacy_card then
            return true
        end
        for _, sk in ipairs(type(card.skills) == "table" and card.skills or {}) do
            if type(sk) == "table" and sk.name == name then
                return true
            end
        end
        return false
    end
    function WB_CHECK.tried(v, seat)
        local act = State and State.current_activation
        if v.unit_id ~= nil and v.unit_id ~= (act and act.unit_id) then
            return "the tried set of another unit's activation"
        end
        -- (S178 round 8, M-G) a tried key naming a skill TTS knows (APSkills.DEFINITIONS) that the unit no longer has
        -- (a card took it mid-activation) is DROPPED from the write-back, never a refusal (a refusal hands the
        -- decision to the bot); a name TTS does not know at all is still refused
        local stale = {}
        for k, x in pairs(v.names) do
            local kind, name, ap = tostring(k):match("^([%a_]+):(.+)@([%w%.%-]+)$")
            if x ~= true or not kind or not WB_CHECK.TRIED_KINDS[kind] or #k > 160 or k:find("%c") then
                return "a tried key not of the bot's form"
            end
            if not (ap == "nil" or tonumber(ap)) then
                return "a tried key not of the bot's form"
            end
            if kind == "spell" and not card_known(name) then
                return "a tried spell that is not a card"
            end
            if kind == "granted_skill" and not units_has(name:match("^(.-):")) then
                return "a tried grant of a unit TTS does not hold"
            end
            -- (round 7, REVIEW7A L-E) every other name is one TTS itself knows for that unit or seat
            if kind == "granted_skill" and not skill_of_unit(name:match("^(.-):"), name:match("^.-:(.+)$")) then
                if not known_skill(name:match("^.-:(.+)$")) then
                    return "a tried grant of a skill that unit does not have"
                end
                stale[#stale + 1] = k
            end
            if kind == "skill" and not skill_of_unit(act and act.unit_id, name) then
                if not known_skill(name) then
                    return "a tried skill the activation's unit does not have"
                end
                stale[#stale + 1] = k
            end
            if kind == "relic" and not WB_CHECK.TRIED_RELICS[name] then
                return "a tried relic verb the engine does not have"
            end
            if kind == "legacy" and not legacy_skill_of(seat, name) then
                return "a tried legacy action the seat's legacy does not have"
            end
        end
        -- (round 8, M-G) the stale keys leave the value written (the fresh copy fit built: never TTS's own table)
        for _, k in ipairs(stale) do
            v.names[k] = nil
        end
        return nil
    end
    ---Bot._M6S1.plan: the equip plan's item is a card, its bearer a unit TTS holds
    function WB_CHECK.m6s1(v)
        if not card_known(v.item) or not units_has(v.target_id) then
            return "an equip plan of a card or a unit TTS does not hold"
        end
        return nil
    end
    SN.WB_CHECK = WB_CHECK

    -- (S178 round 9, VERIFY9 MINOR-2 / N-B) a known_top entry's own fields (agent_view.lua AB.note_known_top): the
    -- identity a "clear" names. TTS clears only an entry whose every one of these equals the named one.
    SN.KNOWN_TOP_FIELDS = { "card", "round", "deck_n", "played0", "piles0", "shuffles0", "by" }
    local KNOWN_TOP_ENTRY = with(
        rec({
            card = SH.S,
            by = SH.S,
            round = int(0),
            deck_n = int(0),
            played0 = int(0),
            piles0 = int(0),
            shuffles0 = int(0),
        }),
        { need = { "card" } }
    )
    ---The value a known_top "clear" carries: { forget = <the entry the mirror forgot> }.
    local KNOWN_TOP_FORGET = with(rec({ forget = KNOWN_TOP_ENTRY }), { need = { "forget" } })

    ---(round 9, N-B) the identity of a known_top entry `v` (a copy of its fields), or nil when it is no entry.
    function SN.known_top_id(v)
        if type(v) ~= "table" or type(rawget(v, "card")) ~= "string" then
            return nil
        end
        local id = {}
        for _, f in ipairs(SN.KNOWN_TOP_FIELDS) do
            local x = rawget(v, f)
            if type(x) == "string" or type(x) == "number" then
                id[f] = x
            end
        end
        return id
    end

    ---(round 9, N-B) is TTS's entry `live` the entry `id` names (every field equal, a missing one too)?
    function WB_CHECK.same_known_top(live, id)
        if type(live) ~= "table" or type(id) ~= "table" then
            return false
        end
        for _, f in ipairs(SN.KNOWN_TOP_FIELDS) do
            if rawget(live, f) ~= id[f] then
                return false
            end
        end
        return true
    end

    ---The writable paths (<seat>: the agent's seat), each with its mode: "replace" (the mirror's value), "fields" (a
    ---record written field by field: only the fields that changed travel, its function fields never), "take" (round
    ---8: the list of TTS's own lines the builds told, removed in TTS; replaced "merge", which only set keys), "clear"
    ---(round 8: the write-back may only forget TTS's value). `own_act`: written only during the agent seat's own
    ---activation. (round 4: the "own_units" mode went
    ---with the per-unit plan memories, now the mirror's own.)
    ---(round 3: AgentView._probes is no longer writable -- a probe record makes TTS write a unit's position back --
    ---nor Bot._walk_goals, which only the match harness reads.)
    ---(round 4, F-D) only what code inside TTS reads (REPORT_round4.txt, the census): the rest of the view's and the
    ---bot's memory is the mirror's own (SN.MIRROR_OWNED: never captured, never written back).
    SN.SHAPES = {
        -- AV.values (a deploy point answered as a value) reads the staged unit the view last pointed at
        -- (round 5, REVIEW5A G-E: every record shape names its required fields; a field-by-field path needs none)
        ["AgentView.cur"] = { mode = "fields", shape = with(rec({ staged_idx = int(1) }), { need = {} }) },
        -- AV.decode_value reads the unit codes the agent was shown (an answer's "E2"); the journal's observers in TTS
        -- assign them too (a unit's first line), so they also ship
        ["AgentView.codes"] = {
            mode = "replace",
            shape = with(rec({ unit = map(SH.S, "s", 512), n_own = int(0, true), n_opp = int(0, true) }), {
                nonil = true,
                need = { "unit", "n_own", "n_opp" },
            }),
            check = WB_CHECK.codes,
        },
        -- the capture reads it (the journal lines that ship)
        ["AgentView.J.cursor.<seat>"] = { mode = "replace", shape = int(0, true) },
        -- the browse observer adds to it in TTS; the view takes what it told. (S178 round 8, VERIFY8 F1) "take": the
        -- write-back is the list of TTS's own lines the mirror's builds told since the load (never new text); TTS
        -- removes exactly those, and refuses a line it does not hold
        ["AgentView.private.<seat>"] = { mode = "take", shape = map(SH.S, "n", 1024) },
        -- (S178 round 8, M-A audit) a public known card (AB.known_top, set by TTS's journal observer: Molech's
        -- Augury) is forgotten by the builds (AB.known_cards: played, put in a pile, shuffled away): "clear" -- the
        -- write-back may only clear it, never set one. (round 9, N-B) the clear names the entry it forgets
        -- ({ forget = its fields }); TTS clears only that entry
        ["AgentView.known_top.player1"] = { mode = "clear", shape = KNOWN_TOP_FORGET },
        ["AgentView.known_top.player2"] = { mode = "clear", shape = KNOWN_TOP_FORGET },
        -- Bot.deploy_points (the deploy deliveries in TTS) reads and writes it
        ["Bot._dp_kept.<seat>"] = {
            mode = "replace",
            -- PP.dp_reserved reads rec.round, rec.epoch and indexes rec.names
            shape = with(
                rec({ round = SH.N, epoch = SH.N, names = data(2) }),
                { need = { "round", "epoch", "names" } }
            ),
            check = WB_CHECK.dp_kept,
        },
        -- the other seat's sampler in TTS writes these (one stats slot, one counter); the mirror's adds to them
        ["Bot._last_sample"] = { mode = "replace", shape = map(SH.N, "s", 32), check = WB_CHECK.last_sample },
        ["Bot._sample_memo_hits"] = { mode = "replace", shape = int(0) },
        -- the recipes in TTS mark it
        ["Bot._tried"] = {
            mode = "replace",
            own_act = true,
            -- _activation_sync / P.decision_rank index t.names (act and unit_id are nil outside an activation)
            shape = with(rec({ act = ACT, unit_id = SH.S, names = map(data(0), "s", 256) }), { need = { "names" } }),
            check = WB_CHECK.tried,
        },
        -- M6S1's slot answer compares plan.pk and plan.item, then picks plan.target_id
        ["Bot._M6S1.plan"] = {
            mode = "replace",
            shape = with(
                rec({ pk = SEAT, item = data(1), target_id = SH.S }),
                { need = { "pk", "item", "target_id" } }
            ),
            check = WB_CHECK.m6s1,
        },
    }
    ---(the tools' view: the writable paths and their modes)
    SN.WRITABLE = {}
    for p, s in pairs(SN.SHAPES) do
        SN.WRITABLE[p] = s.mode
    end

    ---The writable paths for `seat`, sorted: { path, parent path parts, key, mode, sh }.
    function SN.writable(seat)
        local out = {}
        for spec, sh in pairs(SN.SHAPES) do
            local path = spec:gsub("<seat>", seat)
            local parts = split(path)
            local key = table.remove(parts)
            out[#out + 1] = { path = path, parent = parts, key = key, mode = sh.mode, sh = sh }
        end
        table.sort(out, function(a, b)
            return a.path < b.path
        end)
        return out
    end

    local function parent_of(parts)
        local cur = _G
        for _, p in ipairs(parts) do
            if type(cur) ~= "table" then
                return nil
            end
            cur = rawget(cur, p)
        end
        return type(cur) == "table" and cur or nil
    end

    -- ---------------------------------------------------------------- the mirror's side: encode

    ---The anchors of this state (table -> its text) for the agent seat: the identity tokens a write-back may name.
    ---(round 4) the anchors as records: table -> { a = name, k = key }.
    local function anchor_list(seat)
        local m = {}
        local function put(t, a, k)
            if type(t) == "table" and m[t] == nil then
                m[t] = { a = a, k = k }
            end
        end
        if State then
            put(State.units, "units")
            put(State.current_activation, "act")
            for uid, u in pairs(type(State.units) == "table" and State.units or {}) do
                if type(uid) == "string" and type(u) == "table" then
                    put(u.position, "upos", uid)
                end
            end
            for hid, h in pairs(type(State.husks) == "table" and State.husks or {}) do
                if type(hid) == "string" and type(h) == "table" then
                    put(h.position, "hpos", hid)
                end
            end
            local ds = type(State.deploy_state) == "table" and State.deploy_state.staged or nil
            for i, e in ipairs(type(ds) == "table" and type(ds[seat]) == "table" and ds[seat] or {}) do
                put(e, "stg", i)
            end
        end
        local cur = Bot and Bot._remote and Bot._remote.cur
        put(cur and cur.item, "item")
        local hs = AgentView and AgentView.husk_seen
        for hid, h in pairs(type(hs) == "table" and hs or {}) do
            if type(hid) == "string" and type(h) == "table" then
                put(h.pos, "spos", hid)
            end
        end
        return m
    end
    SN._anchor_list = anchor_list

    local function anchor_map(seat)
        local m = {}
        for t, r in pairs(anchor_list(seat)) do
            if r.k == nil then
                m[t] = '{"a":"' .. r.a .. '"}'
            elseif type(r.k) == "number" then
                m[t] = '{"a":"' .. r.a .. '","k":' .. num(r.k) .. "}"
            else
                m[t] = '{"a":"' .. r.a .. '","k":"' .. esc(r.k) .. '"}'
            end
        end
        return m
    end

    ---A value as a self-contained graph text. Tables are the value's own ({ r }), or an anchor ({ a }) where
    ---`anchors` names it; functions are left out (an entry whose value is a function is not written), except in rows
    ---(`rows`): a Bot.recipe delivery travels as { rcp, args } and any other function makes the text nil (it cannot
    ---travel). `canon`: entries sorted (equal values: one text).
    local function graph4(v, anchors, canon, rows)
        local ids, list = {}, {}
        local bad = nil
        local function val(x)
            local tx = type(x)
            if tx == "string" then
                return '"' .. esc(x) .. '"'
            elseif tx == "number" then
                return num(x)
            elseif tx == "boolean" then
                return x and "true" or "false"
            elseif tx == "function" then
                if not rows then
                    return nil
                end
                local spec = Bot and Bot.recipe_of and Bot.recipe_of(x)
                if not spec then
                    bad = bad or "a delivery that is not a recipe"
                    return nil
                end
                local aid = ids[spec.args]
                if not aid then
                    aid = #list + 1
                    ids[spec.args] = aid
                    list[aid] = spec.args
                end
                return '{"rcp":"' .. esc(spec.name) .. '","args":{"r":' .. aid .. "}}"
            elseif tx == "table" then
                if Bot and x == Bot.NIL then
                    return '{"nil":true}'
                end
                local a = anchors and anchors[x]
                if a then
                    return a
                end
                local id = ids[x]
                if not id then
                    id = #list + 1
                    ids[x] = id
                    list[id] = x
                end
                return '{"r":' .. id .. "}"
            end
            return nil
        end
        local root = val(v) or '{"z":1}'
        local tabs = {}
        local i = 1
        while list[i] do
            local t = list[i]
            local ents = {}
            for k, x in pairs(t) do
                local tk = type(k)
                local kt = (tk == "string" or tk == "number" or tk == "table") and val(k) or nil
                local vt = kt and val(x) or nil
                if kt and vt then
                    ents[#ents + 1] = { kt, vt }
                end
            end
            if canon then
                table.sort(ents, function(a, b)
                    return a[1] < b[1]
                end)
            end
            local ks, vs = {}, {}
            for j, r in ipairs(ents) do
                ks[j], vs[j] = r[1], r[2]
            end
            tabs[i] = "[[" .. table.concat(ks, ",") .. "],[" .. table.concat(vs, ",") .. "]]"
            i = i + 1
        end
        if bad then
            return nil, bad
        end
        return '{"root":' .. root .. ',"tabs":[' .. table.concat(tabs, ",") .. "]}"
    end
    SN.graph4 = graph4

    ---(the specs' and the tools' text of a plain value: no anchors; recipes as rows carry them)
    function SN.graph_text(v)
        return graph4(v, nil, false, true)
    end

    local function wvalue(w)
        local p = parent_of(w.parent)
        return p and p[w.key]
    end

    local function wtext(L, _w, v, canon)
        return graph4(v, L.anchors, canon, false)
    end

    local function field_names(w)
        local names = {}
        for f in pairs(w.sh.shape.f or {}) do
            names[#names + 1] = f
        end
        table.sort(names)
        return names
    end

    ---The mirror, after a restore: the writable values' texts as shipped (the base every write-back is against).
    function SN.wb_begin()
        local L = SN._last
        if not L then
            return
        end
        local seat = L.g.roots["~seat"]
        seat = type(seat) == "string" and seat or "player2"
        L.seat = seat
        L.seq = 0
        local withheld = {}
        for _, p in ipairs(type(L.vals["~withheld"]) == "table" and L.vals["~withheld"] or {}) do
            withheld[p] = true
        end
        L.wpaths = {}
        for _, w in ipairs(SN.writable(seat)) do
            -- (a field withheld from this capture is never written back: TTS holds the other seat's value)
            if not withheld[w.path] and not (w.path == "Bot._tried" and withheld["Bot._tried.names"]) then
                L.wpaths[#L.wpaths + 1] = w
            end
        end
        L.anchors = anchor_map(seat)
        L.wbase = {}
        for _, w in ipairs(L.wpaths) do
            local v = wvalue(w)
            if w.mode == "fields" then
                local b = {}
                for _, f in ipairs(field_names(w)) do
                    local x = type(v) == "table" and rawget(v, f) or nil
                    b[f] = type(x) == "function" and "~fn" or graph4(x, L.anchors, true, false)
                end
                L.wbase[w.path] = b
            elseif w.mode == "take" then
                -- (round 8, F1) the lines as shipped: the write-back names those the builds told since
                local b = {}
                for _, x in ipairs(type(v) == "table" and v or {}) do
                    b[#b + 1] = x
                end
                L.wbase[w.path] = b
            else
                L.wbase[w.path] = wtext(L, w, v, true)
                if w.mode == "clear" then
                    -- (round 9, N-B) the entry as shipped: a clear names it
                    L.wforget = L.wforget or {}
                    L.wforget[w.path] = SN.known_top_id(v)
                end
            end
        end
    end

    ---(round 8, F1) the shipped lines (`base`) no longer in the list `now`, in the shipped order: the lines told.
    ---A line the list holds that was not shipped is never named (the write-back never carries new text).
    local function told_lines(base, now)
        local left = {}
        for _, x in ipairs(type(now) == "table" and now or {}) do
            left[x] = (left[x] or 0) + 1
        end
        local out = {}
        for _, x in ipairs(base or {}) do
            if (left[x] or 0) > 0 then
                left[x] = left[x] - 1
            else
                out[#out + 1] = x
            end
        end
        return out
    end

    ---The mirror: the write-back of everything its builds changed since the load, and `rows` (a phase II decision's
    ---rows, AgentView.recipes) as data. A JSON object text, or nil when nothing changed and there are no rows (nil and
    ---why when a row cannot travel).
    function SN.writeback(rows)
        local L = SN._last
        if not (L and L.wbase) then
            return nil
        end
        local parts = {}
        for _, w in ipairs(L.wpaths) do
            local v = wvalue(w)
            if w.mode == "fields" then
                local b = L.wbase[w.path]
                local fs = {}
                for _, f in ipairs(field_names(w)) do
                    local x = type(v) == "table" and rawget(v, f) or nil
                    if type(x) ~= "function" and graph4(x, L.anchors, true, false) ~= b[f] then
                        fs[#fs + 1] = '"' .. esc(f) .. '":' .. graph4(x, L.anchors, false, false)
                    end
                end
                if #fs > 0 then
                    parts[#parts + 1] = '"' .. esc(w.path) .. '":{"fields":{' .. table.concat(fs, ",") .. "}}"
                end
            elseif w.mode == "take" then
                local told = told_lines(L.wbase[w.path], v)
                if #told > 0 then
                    parts[#parts + 1] = '"' .. esc(w.path) .. '":' .. graph4(told, nil, false, false)
                end
            elseif w.mode == "clear" then
                -- (round 8, M-A audit) only a forget travels (a value the builds set is TTS's to set). (round 9, N-B)
                -- it names the entry forgotten (as shipped): TTS forgets only that one, never an entry it noted since
                local id = L.wforget and L.wforget[w.path]
                if v == nil and L.wbase[w.path] ~= wtext(L, w, nil, true) and id then
                    parts[#parts + 1] = '"' .. esc(w.path) .. '":' .. graph4({ forget = id }, nil, true, false)
                end
            elseif wtext(L, w, v, true) ~= L.wbase[w.path] then
                parts[#parts + 1] = '"' .. esc(w.path) .. '":' .. wtext(L, w, v, false)
            end
        end
        local rtext = nil
        if rows ~= nil then
            local rt, why = graph4(rows, nil, false, true)
            rtext = rt
            if not rtext then
                return nil, why
            end
        end
        if #parts == 0 and not rtext then
            return nil
        end
        L.seq = (L.seq or 0) + 1
        return '{"v":'
            .. SN.WB_VERSION
            .. ',"seq":'
            .. L.seq
            .. ',"w":{'
            .. table.concat(parts, ",")
            .. "}"
            .. (rtext and (',"rows":' .. rtext) or "")
            .. "}"
    end

    ---(round 3) the mirror: the writable values now (copies; anchors and functions kept as they are), so a query
    ---cut short by its budget can be taken back (SN.wb_rollback): its half-made changes never reach a write-back.
    function SN.wb_checkpoint()
        local L = SN._last
        if not (L and L.wpaths) then
            return nil
        end
        local seen = {}
        local function copy(v)
            if type(v) ~= "table" or L.anchors[v] or (Bot and v == Bot.NIL) then
                return v
            end
            if seen[v] then
                return seen[v]
            end
            local c = {}
            seen[v] = c
            for k, x in pairs(v) do
                c[copy(k)] = copy(x)
            end
            local mt = getmetatable(v)
            if mt ~= nil then
                setmetatable(c, mt)
            end
            return c
        end
        local cp = {}
        for _, w in ipairs(L.wpaths) do
            local v = wvalue(w)
            if w.mode == "fields" then
                local f = {}
                for _, name in ipairs(field_names(w)) do
                    f[name] = { v = copy(type(v) == "table" and rawget(v, name) or nil) }
                end
                cp[w.path] = { fields = f }
            else
                cp[w.path] = { v = copy(v) }
            end
        end
        return cp
    end

    ---Put the writable values back as SN.wb_checkpoint took them (tables in place: their identity is kept).
    function SN.wb_rollback(cp)
        local L = SN._last
        if not (L and L.wpaths and cp) then
            return
        end
        for _, w in ipairs(L.wpaths) do
            local c = cp[w.path]
            local p = parent_of(w.parent)
            local live = p and p[w.key]
            if c and p then
                if c.fields then
                    if type(live) == "table" then
                        for name, e in pairs(c.fields) do
                            rawset(live, name, e.v)
                        end
                    end
                elseif w.mode ~= "replace" and type(live) == "table" and type(c.v) == "table" then
                    local ks = {}
                    for k in pairs(live) do
                        ks[#ks + 1] = k
                    end
                    for _, k in ipairs(ks) do
                        live[k] = nil
                    end
                    for k, x in pairs(c.v) do
                        live[k] = x
                    end
                else
                    p[w.key] = c.v
                end
            end
        end
    end

    -- ---------------------------------------------------------------- the mod's side: decode, check, write

    ---The live table an anchor names, for `seat` and the decision `item`; nil when it names nothing.
    local function resolve_anchor(a, k, seat, item)
        if a == "units" then
            return State and State.units
        elseif a == "act" then
            return State and State.current_activation
        elseif a == "item" then
            return item
        elseif a == "upos" or a == "hpos" or a == "spos" then
            local src
            if a == "upos" then
                src = State and State.units
            elseif a == "hpos" then
                src = State and State.husks
            else
                src = AgentView and AgentView.husk_seen
            end
            local e = type(src) == "table" and type(k) == "string" and rawget(src, k) or nil
            local p = type(e) == "table" and rawget(e, a == "spos" and "pos" or "position") or nil
            return type(p) == "table" and p or nil
        elseif a == "stg" then
            local ds = State and type(State.deploy_state) == "table" and State.deploy_state.staged or nil
            local l = type(ds) == "table" and ds[seat] or nil
            local e = type(l) == "table" and type(k) == "number" and l[k] or nil
            return type(e) == "table" and e or nil
        end
        return nil
    end

    -- ---------------------------------------------------------------- (round 4, F-D) the mirror's own memories

    local function owned_get(path)
        local parent_path, k = path:match("^(.+)%.([%w_]+)$")
        local p = parent_path and path_get(parent_path)
        if type(p) ~= "table" then
            return nil, nil, k
        end
        return rawget(p, k), p, k
    end

    local function owned_set(path, v)
        local parent_path, k = path:match("^(.+)%.([%w_]+)$")
        local p = parent_path and path_get(parent_path)
        if type(p) == "table" then
            p[k] = v
        end
    end

    ---A copy of a plain memory value (tables copied, cycles kept, metatables kept by reference); `keep(t)`: true leaves
    ---table t itself (an anchor, a module).
    local function copy_mem(v, keep, seen)
        if type(v) ~= "table" or (keep and keep(v)) then
            return v
        end
        seen = seen or {}
        if seen[v] then
            return seen[v]
        end
        local c = {}
        seen[v] = c
        for k, x in pairs(v) do
            c[copy_mem(k, keep, seen)] = copy_mem(x, keep, seen)
        end
        local mt = getmetatable(v)
        if mt ~= nil then
            setmetatable(c, mt)
        end
        return c
    end

    ---The mirror, once after its boot (mirror_host.lua): each owned memory's boot value (what a new session or a
    ---TTS load starts from).
    function SN.owned_boot()
        SN._owned_boot = {}
        for _, p in ipairs(SN.MIRROR_OWNED) do
            SN._owned_boot[p] = { v = copy_mem((owned_get(p))) }
        end
    end

    ---The root module tables (never walked into by a re-bind).
    local function module_tables()
        local m = {}
        for _, spec in ipairs(SN.ROOTS) do
            local g = spec:match("^([%w_]+)%.%*$")
            local t = g and rawget(_G, g)
            if type(t) == "table" then
                m[t] = true
            end
        end
        return m
    end

    ---The mirror, before a load replaces its state: its owned memories (by reference) and the anchors of the state
    ---they were made against.
    function SN.owned_stash(seat)
        local vals = {}
        for _, p in ipairs(SN.MIRROR_OWNED) do
            vals[p] = { v = (owned_get(p)) }
        end
        -- the persistent identity of each anchor table of the load being replaced (SN.anchor_pids made it)
        return { vals = vals, pids = SN._anchor_pid or {}, seat = seat }
    end

    ---(round 4, F-D) TTS: a persistent identity for each anchor table (weak keys: a table that is gone takes its
    ---number with it; numbers are never reused).
    SN._pid = setmetatable({}, { __mode = "k" })
    SN._pid_n = SN._pid_n or 0
    local function pid_of(t)
        local p = SN._pid[t]
        if p == nil then
            SN._pid_n = SN._pid_n + 1
            p = SN._pid_n
            SN._pid[t] = p
        end
        return p
    end

    ---TTS: the anchors of the capture as plain records { a, k, p = persistent identity }, sorted.
    function SN.anchor_records(seat)
        local out = {}
        -- (round 5, REVIEW5B H-I: MoonSharp keeps weak keys) the map is rebuilt from this capture's anchors: a table
        -- that is no anchor any more leaves it (its number is never reused)
        local keep = {}
        for t, r in pairs(anchor_list(seat)) do
            local p = pid_of(t)
            keep[t] = p
            out[#out + 1] = { a = r.a, k = r.k, p = p }
        end
        SN._pid = keep
        table.sort(out, function(x, y)
            if x.a ~= y.a then
                return x.a < y.a
            end
            return tostring(x.k) < tostring(y.k)
        end)
        return out
    end

    ---The mirror: the tables of this load that the shipped anchor records name ({ table -> pid }, { pid -> table }).
    function SN.anchor_pids(records, seat)
        local by_t, by_p = {}, {}
        local item = Bot and Bot._remote and Bot._remote.cur and Bot._remote.cur.item
        for _, r in ipairs(type(records) == "table" and records or {}) do
            if type(r) == "table" and type(r.p) == "number" and type(r.a) == "string" then
                local t = resolve_anchor(r.a, r.k, seat or "player2", item)
                if type(t) == "table" and by_t[t] == nil and by_p[r.p] == nil then
                    by_t[t], by_p[r.p] = r.p, t
                end
            end
        end
        return by_t, by_p
    end

    ---Replace, in the owned memory `v` (in place), every reference to an anchor of the last load (a value or a key) by
    ---the same anchor of this load (`remap`: old table -> new table); an anchor that names nothing now is kept.
    local function rebind(v, remap, stop, seen, depth)
        if type(v) ~= "table" or seen[v] or stop[v] or depth > 24 then
            return
        end
        seen[v] = true
        local keys = nil
        for k, x in pairs(v) do
            if type(x) == "table" then
                local nx = remap[x]
                if nx ~= nil then
                    rawset(v, k, nx)
                else
                    rebind(x, remap, stop, seen, depth + 1)
                end
            end
            if type(k) == "table" then
                if remap[k] ~= nil then
                    keys = keys or {}
                    keys[#keys + 1] = k
                else
                    rebind(k, remap, stop, seen, depth + 1)
                end
            end
        end
        for _, k in ipairs(keys or {}) do
            local x = rawget(v, k)
            rawset(v, k, nil)
            rawset(v, remap[k], x)
        end
    end
    SN._rebind = rebind

    ---The mirror, after a load wrote its state: the owned memories put back, re-bound to this load's anchors -- or,
    ---when `vm` (the mod's VM token) is not the one they were made under (a TTS load), their boot values.
    function SN.owned_put(stash, vm, records)
        local fresh = SN._owned_vm ~= nil and vm ~= SN._owned_vm
        SN._owned_vm = vm
        local seat = stash.seat or "player2"
        local by_t, by_p = SN.anchor_pids(records, seat)
        SN._anchor_pid = by_t
        if fresh then
            for _, p in ipairs(SN.MIRROR_OWNED) do
                local b = SN._owned_boot and SN._owned_boot[p]
                owned_set(p, b and copy_mem(b.v) or nil)
            end
            return "fresh"
        end
        -- an anchor table of the last load -> the table of this load with the same persistent identity; one TTS no
        -- longer holds there (an activation that ended) stays as it was (TTS's memory holds the dead table alike)
        local remap = {}
        for old, pid in pairs(stash.pids or {}) do
            local new = by_p[pid]
            if new ~= nil and new ~= old then
                remap[old] = new
            end
        end
        local stop = module_tables()
        for t in pairs(by_t) do
            stop[t] = true
        end
        local seen = {}
        for _, p in ipairs(SN.MIRROR_OWNED) do
            local e = stash.vals[p]
            local v = e and e.v
            if type(v) == "table" then
                local nv = remap[v]
                if nv ~= nil then
                    v = nv
                else
                    rebind(v, remap, stop, seen, 0)
                end
            end
            owned_set(p, v)
        end
        return "kept"
    end

    ---(round 4, F-H) the owned memories now, copied (anchors and modules by reference), so a query cut short by its
    ---budget leaves nothing of itself behind; SN.owned_rollback puts them back in place.
    ---(round 5, REVIEW5B H-E) the mirror's PLAN memories of the agent seat (the bot's planning for its units): put back
    ---to a fresh load's values when the built-in bot took one of its decisions (it may have acted against them). The
    ---rest of SN.MIRROR_OWNED is plain history and stays: the view's marks and memories (AgentView.*), the level
    ---counters (Bot._level_hits) and the bids made (Bot._PP.bid_made).
    SN.PLAN_MEMORY = {
        "Bot._route_read",
        "Bot._route_hint",
        "Bot._PP.act_from",
        "Bot._PP.goal_lock",
        "Bot._PP.claim_walk",
        "Bot._PP.plan_dir",
        "Bot._PP.last_plan",
        "Bot._PP.joint_mem",
        "Bot._PP.s187_mem",
        "Bot._PP.block_mem",
        "Bot._PP.close_mem",
        "Bot._PP.bid_focus_of",
        "Bot._M6S1.tried",
    }
    function SN.owned_reset_plans()
        for _, p in ipairs(SN.PLAN_MEMORY) do
            local b = SN._owned_boot and SN._owned_boot[p]
            owned_set(p, b and copy_mem(b.v) or nil)
        end
    end

    function SN.owned_checkpoint(seat)
        local stop = module_tables()
        for t in pairs(anchor_list(seat or "player2")) do
            stop[t] = true
        end
        local keep = function(t)
            return stop[t] == true or (Bot and t == Bot.NIL)
        end
        local cp = {}
        for _, p in ipairs(SN.MIRROR_OWNED) do
            local v = owned_get(p)
            cp[p] = { v = v, c = copy_mem(v, keep) }
        end
        return cp
    end

    function SN.owned_rollback(cp)
        for p, e in pairs(cp or {}) do
            local live = (owned_get(p))
            if type(live) == "table" and live == e.v and type(e.c) == "table" then
                -- in place: the table keeps its identity (a module may hold it)
                local ks = {}
                for k in pairs(live) do
                    ks[#ks + 1] = k
                end
                for _, k in ipairs(ks) do
                    rawset(live, k, nil)
                end
                for k, x in pairs(e.c) do
                    rawset(live, k, x)
                end
            else
                owned_set(p, e.v)
                if type(e.v) == "table" and type(e.c) == "table" then
                    local ks = {}
                    for k in pairs(e.v) do
                        ks[#ks + 1] = k
                    end
                    for _, k in ipairs(ks) do
                        rawset(e.v, k, nil)
                    end
                    for k, x in pairs(e.c) do
                        rawset(e.v, k, x)
                    end
                end
            end
        end
    end

    ---The cleared marker of a decoded graph ({ "z": 1 }).
    SN.Z = setmetatable({}, {
        __tostring = function()
            return "<cleared>"
        end,
    })
    local ANCHOR_MT = {}
    local RECIPE_MT = {}
    SN.RECIPE_MT = RECIPE_MT

    ---A graph decoded into FRESH tables; an anchor stays tagged (ANCHOR_MT: its name and the live table) and a
    ---recipe too (RECIPE_MT: its name and arguments, rows only) for the check. nil and why for anything of no known
    ---form (a function, a reference to a table of the capture, a key that is not a string, a number or an anchor).
    local function decode4(g, seat, item, rows)
        if type(g) ~= "table" or type(g.tabs) ~= "table" or #g.tabs > SN.WB_MAX_TABLES then
            return nil, "a malformed value"
        end
        local built, bad = {}, nil
        for i = 1, #g.tabs do
            built[i] = {}
        end
        local function dec(v)
            local tv = type(v)
            if tv == "string" or tv == "boolean" or tv == "number" then
                return v
            elseif tv ~= "table" then
                bad = bad or "a value of no known shape"
                return nil
            end
            if v.r ~= nil then
                local t = type(v.r) == "number" and built[v.r] or nil
                if t == nil then
                    bad = bad or "a table that is not in the value"
                end
                return t
            elseif v.z == 1 then
                return SN.Z
            elseif v["nil"] == true then
                return Bot and Bot.NIL
            elseif v.a ~= nil then
                if rows then
                    bad = bad or "a row names a live table"
                    return nil
                end
                local live = resolve_anchor(v.a, v.k, seat, item)
                if live == nil then
                    bad = bad or "an anchor that names nothing"
                    return nil
                end
                return setmetatable({ name = v.a, live = live }, ANCHOR_MT)
            elseif v.rcp ~= nil then
                if not rows then
                    bad = bad or "a delivery outside the rows"
                    return nil
                end
                local args = type(v.args) == "table" and dec(v.args) or nil
                if type(v.rcp) ~= "string" or type(args) ~= "table" or getmetatable(args) ~= nil then
                    bad = bad or "a delivery with no arguments"
                    return nil
                end
                return setmetatable({ name = v.rcp, args = args }, RECIPE_MT)
            elseif v.x == "inf" then
                return math.huge
            elseif v.x == "-inf" then
                return -math.huge
            elseif v.x == "nan" then
                return 0 / 0
            end
            bad = bad or "a value of no known shape"
            return nil
        end
        for i = 1, #g.tabs do
            local tr = g.tabs[i]
            if type(tr) ~= "table" or type(tr[1]) ~= "table" or type(tr[2]) ~= "table" or #tr[1] ~= #tr[2] then
                return nil, "a malformed table"
            end
            for j = 1, #tr[1] do
                local k = dec(tr[1][j])
                local x = dec(tr[2][j])
                local km = type(k) == "table" and getmetatable(k) or nil
                if k == nil or k ~= k or k == SN.Z or km == RECIPE_MT or (type(k) == "table" and km ~= ANCHOR_MT) then
                    bad = bad or "a key of no known shape"
                elseif x ~= nil then
                    built[i][k] = x
                end
            end
        end
        local root = dec(g.root)
        if bad then
            return nil, bad
        end
        return root, nil
    end
    SN._decode4 = decode4

    ---Check decoded value `v` against shape `sh`, building the live value (anchors resolved). nil and why when it does
    ---not fit. `ctx` = { seat, n = tables so far }.
    local function fit(v, sh, ctx, depth)
        local tv = type(v)
        if tv == "string" then
            if not sh.s then
                return nil, "a string where none goes"
            elseif #v > 4096 then
                return nil, "a string too long"
            elseif sh.seat and v ~= ctx.seat then
                return nil, "another seat"
            end
            return v
        elseif tv == "number" then
            if not sh.n then
                return nil, "a number where none goes"
            elseif not sh.inf and (v ~= v or v == math.huge or v == -math.huge) then
                return nil, "a number that is not finite"
            elseif sh.int and v ~= math.floor(v) then
                return nil, "a number that is not whole"
            elseif sh.min and v < sh.min then
                return nil, "a number below its range"
            end
            return v
        elseif tv == "boolean" then
            if not sh.b then
                return nil, "a boolean where none goes"
            end
            return v
        elseif tv ~= "table" then
            return nil, "a value of no known shape"
        end
        if v == SN.Z then
            return nil, "a cleared marker inside a value"
        end
        if Bot and v == Bot.NIL then
            if not (sh.s and sh.n and sh.b) then
                return nil, "Bot.NIL where no data goes"
            end
            return v
        end
        local mt = getmetatable(v)
        if mt == ANCHOR_MT then
            if not (sh.a and sh.a[v.name]) then
                return nil, "an anchor where none goes: " .. tostring(v.name)
            end
            return v.live
        elseif mt ~= nil then
            return nil, "a value of no known shape"
        end
        if not (sh.f or sh.m) then
            return nil, "a table where none goes"
        end
        if depth > 12 then
            return nil, "too deep"
        end
        ctx.n = ctx.n + 1
        if ctx.n > SN.WB_MAX_TABLES then
            return nil, "too many tables"
        end
        local out, count = {}, 0
        for k, x in pairs(v) do
            count = count + 1
            if count > (sh.max or 256) then
                return nil, "too many entries"
            end
            local fsh = type(k) == "string" and sh.f and sh.f[k] or nil
            local key = k
            if not fsh then
                fsh = sh.m
                if not fsh then
                    return nil, "an unknown field " .. tostring(k)
                end
                local kk = sh.k or "any"
                local tk = type(k)
                if tk == "table" then
                    if not (getmetatable(k) == ANCHOR_MT and kk == k.name) then
                        return nil, "a table key where none goes"
                    end
                    key = k.live
                elseif kk ~= "any" and kk ~= "s" and kk ~= "n" then
                    return nil, "a key that is not a " .. kk .. " anchor"
                elseif (kk == "s" and tk ~= "string") or (kk == "n" and tk ~= "number") then
                    return nil, "a key of the wrong kind"
                elseif tk == "string" and #k > 256 then
                    return nil, "a key too long"
                elseif tk == "number" and (k ~= k or k == math.huge or k == -math.huge) then
                    return nil, "a key that is not a finite number"
                end
            end
            if x == SN.Z then
                return nil, "a cleared marker inside a value"
            end
            local y, why = fit(x, fsh, ctx, depth + 1)
            if y == nil then
                return nil, why or ("an unknown value at " .. tostring(k))
            end
            out[key] = y
        end
        -- (round 4) a record whose fields are all needed (a code table without its map would break every build)
        for _, f in ipairs(sh.need or {}) do
            if out[f] == nil then
                return nil, "a record without its field " .. f
            end
        end
        if sh.weak then
            setmetatable(out, { __mode = sh.weak })
        end
        return out
    end
    SN._fit = fit

    ---The mod: apply write-back `wb` (a decoded object, or its text) for `seat`. `ctx`: { item = the decision's item
    ---(the "item" anchor), seq = the last seq applied for this capture }. All or nothing: every path writable, every
    ---value of its shape, its parent there, the seq above ctx.seq; else nothing is written. Returns ok, why, rows (the
    ---decoded rows, for AgentView.rows_from_data), seq.
    function SN.apply_writeback(wb, seat, ctx)
        seat = seat or "player2"
        ctx = type(ctx) == "table" and ctx or {}
        if type(wb) == "string" then
            local okd, d = pcall(SN.decode, wb)
            wb = okd and d or nil
        end
        if type(wb) ~= "table" or wb.v ~= SN.WB_VERSION or type(wb.w) ~= "table" then
            return false, "not a write-back"
        end
        local seq = wb.seq
        if type(seq) ~= "number" or seq ~= math.floor(seq) or seq < 1 then
            return false, "a write-back with no sequence number"
        end
        if seq <= (tonumber(ctx.seq) or 0) then
            return false, "a write-back applied already (or older than one applied)"
        end
        local allowed_paths = {}
        for _, w in ipairs(SN.writable(seat)) do
            allowed_paths[w.path] = w
        end
        -- pass 1: decode, check, build (nothing is written)
        local plan = {}
        local fctx = { seat = seat, n = 0 }
        local names = {}
        for path in pairs(wb.w) do
            if type(path) ~= "string" then
                return false, "a path no write-back may touch"
            end
            names[#names + 1] = path
        end
        table.sort(names)
        for _, path in ipairs(names) do
            local w = allowed_paths[path]
            if not w then
                return false, "a path no write-back may touch: " .. path
            end
            if w.sh.own_act and not SN.tried_own(seat) then
                return false, "the other seat's activation memory: " .. path
            end
            -- (REVIEW3A D-A, M-3) a single slot that holds the other seat's plan (or nobody's provably) is TTS's:
            -- never cleared or replaced from outside; nor a memory of the other seat's activation
            local bk = path:match("^Bot%.([%w_]+)$")
            local nested = false
            for _, np in ipairs(SN.NESTED_SLOTS) do
                nested = nested or np == path
            end
            if (bk and SN.BOT_OWNER[bk] == "slot") or nested then
                local live = path_get(path)
                if live ~= nil and not SN.slot_owned(live, seat) then
                    return false, "the other seat's plan: " .. path
                end
            end
            if bk and SN.BOT_OWNER[bk] == "own_act" and not SN.tried_own(seat) then
                return false, "the other seat's activation memory: " .. path
            end
            local parent = parent_of(w.parent)
            if not parent then
                return false, "no parent for " .. path
            end
            local raw = wb.w[path]
            local sh = w.sh.shape
            if w.mode == "fields" then
                local live = rawget(parent, w.key)
                if type(raw) ~= "table" or type(raw.fields) ~= "table" or type(live) ~= "table" then
                    return false, "a record's fields: " .. path
                end
                for f, gx in pairs(raw.fields) do
                    local fsh = type(f) == "string" and sh.f[f] or nil
                    if not fsh or type(rawget(live, f)) == "function" then
                        return false, "a field no write-back may touch: " .. path .. "." .. tostring(f)
                    end
                    local dv, why = decode4(gx, seat, ctx.item, false)
                    if why then
                        return false, why .. " (" .. path .. "." .. f .. ")"
                    end
                    if dv == SN.Z then
                        if fsh.nonil then
                            return false, "a field that is never cleared: " .. path .. "." .. f
                        end
                        plan[#plan + 1] = { t = live, k = f, v = nil }
                    else
                        local y, why2 = fit(dv, fsh, fctx, 0)
                        if y == nil then
                            return false, tostring(why2) .. " (" .. path .. "." .. f .. ")"
                        end
                        plan[#plan + 1] = { t = live, k = f, v = y }
                    end
                end
            else
                local dv, why = decode4(raw, seat, ctx.item, false)
                if why then
                    return false, why .. " (" .. path .. ")"
                end
                local y = nil
                if w.mode == "clear" then
                    -- (round 8, M-A audit) a "clear" path: the write-back may only forget TTS's value. (S178 round 9,
                    -- VERIFY9 MINOR-2 / N-B) it names the entry it forgets ({ forget = its fields }); a bare marker
                    -- names none and is refused, as is a value of any other shape (a set among them)
                    if dv == SN.Z then
                        return false, "a clear that names no entry: " .. path
                    end
                    local fv, fwhy = fit(dv, sh, fctx, 0)
                    if fv == nil then
                        return false, "a path a write-back may only clear: " .. path .. " (" .. tostring(fwhy) .. ")"
                    end
                    -- TTS's entry NOW is the one named: forgotten. Another (TTS noted a new one since) or none (the
                    -- reply's own clear applied already; each later write-back of a capture is cumulative and names
                    -- it again): a no-op, never a refusal -- the reply is right, the entry TTS holds is not its own
                    local live = rawget(parent, w.key)
                    if WB_CHECK.same_known_top(live, fv.forget) then
                        plan[#plan + 1] = { forget = parent, k = w.key, entry = live }
                    end
                elseif dv == SN.Z then
                    if sh.nonil or w.mode ~= "replace" then
                        return false, "a path that is never cleared: " .. path
                    end
                else
                    local why2
                    y, why2 = fit(dv, sh, fctx, 0)
                    if y == nil then
                        return false, tostring(why2) .. " (" .. path .. ")"
                    end
                    -- (round 6 part two, I-B) the strings it sets: TTS's own values, a closed set or a format
                    if w.sh.check then
                        local cwhy = w.sh.check(y, seat, rawget(parent, w.key))
                        if cwhy then
                            return false, cwhy .. " (" .. path .. ")"
                        end
                    end
                end
                if w.mode == "replace" then
                    plan[#plan + 1] = { t = parent, k = w.key, v = y }
                elseif w.mode == "take" then
                    -- (S178 round 8, VERIFY8 F1) "take": the lines told, removed from TTS's own list (the
                    -- merge this replaces only set keys: TTS kept every told line and shipped it again)
                    local live = rawget(parent, w.key)
                    if type(y) ~= "table" then
                        return false, "no list of told lines at " .. path
                    end
                    local ledger = type(ctx.taken) == "table" and ctx.taken or {}
                    local led = type(ledger[path]) == "table" and ledger[path] or {}
                    local lines, twhy = WB_CHECK.take_private(y, type(live) == "table" and live or {}, led)
                    if not lines then
                        return false, tostring(twhy) .. " (" .. path .. ")"
                    end
                    if #lines > 0 then
                        plan[#plan + 1] = { take = live, lines = lines, ledger = ledger, path = path }
                    end
                end
            end
        end
        local rows = nil
        if wb.rows ~= nil then
            local dr, why = decode4(wb.rows, seat, ctx.item, true)
            if why or type(dr) ~= "table" or getmetatable(dr) ~= nil then
                return false, "rows: " .. tostring(why or "not a list")
            end
            rows = dr
        end
        -- pass 2: write (REVIEW3A D-D: with ctx.prepare, the write is handed back as a commit the caller runs once
        -- the rows too are validated: a reply is all or nothing as a whole)
        local function commit()
            -- (the commit's undo, REVIEW4A E-D: the previous value of each KEY this write-back writes, never a whole
            -- table: a key TTS's own observers add meanwhile survives the undo)
            local undo = {}
            for _, a in ipairs(plan) do
                if not (a.take or a.forget) then
                    undo[#undo + 1] = { t = a.t, k = a.k, old = rawget(a.t, a.k) }
                end
            end
            for _, a in ipairs(plan) do
                if a.forget then
                    -- (round 9, N-B) only the entry checked above: one TTS noted since (between the check and this
                    -- commit) is kept; the undo puts the entry back only where nothing took its place meanwhile
                    if rawget(a.forget, a.k) == a.entry then
                        a.forget[a.k] = nil
                        undo[#undo + 1] = { unforget = a.forget, k = a.k, entry = a.entry }
                    end
                elseif a.take then
                    -- (round 8, F1) each told line removed once (its first copy), with its place kept for the undo;
                    -- the capture's ledger counts it (a later cumulative write-back does not remove it again)
                    local led = a.ledger[a.path] or {}
                    a.ledger[a.path] = led
                    for _, line in ipairs(a.lines) do
                        local at = nil
                        for i = 1, #a.take do
                            if at == nil and a.take[i] == line then
                                at = i
                            end
                        end
                        if at then
                            table.remove(a.take, at)
                            led[line] = (led[line] or 0) + 1
                            undo[#undo + 1] = { put = a.take, at = at, line = line, led = led }
                        end
                    end
                else
                    a.t[a.k] = a.v
                end
            end
            return function()
                for i = #undo, 1, -1 do
                    local u = undo[i]
                    if u.unforget then
                        if rawget(u.unforget, u.k) == nil then
                            u.unforget[u.k] = u.entry
                        end
                    elseif u.put then
                        -- (a line TTS added since stays after it: put back at its place, never past the end)
                        table.insert(u.put, math.min(u.at, #u.put + 1), u.line)
                        u.led[u.line] = (u.led[u.line] or 1) - 1
                    else
                        u.t[u.k] = u.old
                    end
                end
            end
        end
        if ctx.prepare then
            return true, nil, rows, seq, commit
        end
        commit()
        return true, nil, rows, seq
    end

    ---The recipe tag of a decoded row delivery (RECIPE_MT: { name, args }), or nil.
    function SN.recipe_tag(v)
        if type(v) == "table" and getmetatable(v) == RECIPE_MT then
            return v
        end
        return nil
    end

    ---Does a snapshot text carry the placeholder (the redaction ran)?
    function SN.is_redacted_text(text)
        return type(text) == "string" and text:find(SN.PLACEHOLDER, 1, true) ~= nil
    end
end
