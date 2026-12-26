-- luacheck: ignore
-- S178 round 6: REVIEW6A I-A..I-E and LIVE05 (set-up copied from spec/s178_r5_spec.lua).

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("effects.mystic_reverberation")
require("effects.necrophage")
require("effects.convoke")
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")
require("agent_view")
require("agent_link")
require("agent_snapshot")

local PRISTINE_EVENTS = Events.snapshot()

local RAIDER = "Boneclaw Raider" -- 12 HP
local SECRET_HAND = "Healing Light" -- Red's hand: never in anything sent to the agent
local SECRET_DECK = "Diehard" -- Red's deck
local TOKEN = "tok_S156_secret_0123456789abcdef"

local saved = {}
local said
local attrs -- luacheck: ignore 241 (the HUD writes, kept as s156 keeps them)
local web

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

-- ---------------------------------------------------------------------------
-- The scripted WebRequest
-- ---------------------------------------------------------------------------

local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, method, download, data, headers, cb)
            local r = {
                url = url,
                method = method,
                download = download,
                data = data,
                headers = headers or {},
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            }
            r.body = AgentLink.decode(data)
            table.insert(web.reqs, r)
            return {}
        end,
        get = function()
            error("AgentLink must use WebRequest.custom only")
        end,
        post = function()
            error("AgentLink must use WebRequest.custom only")
        end,
        put = function()
            error("AgentLink must use WebRequest.custom only")
        end,
    }
end

local function open(route)
    local out = {}
    for _, r in ipairs(web.reqs) do
        if not r.done and (route == nil or r.route == route) then
            out[#out + 1] = r
        end
    end
    return out
end

local function all(route)
    local out = {}
    for _, r in ipairs(web.reqs) do
        if route == nil or r.route == route then
            out[#out + 1] = r
        end
    end
    return out
end

---The request trail, for assertion messages: "/pair+ /hello+ /poll" (+ = answered).
local function trail()
    local out = {}
    for _, r in ipairs(web.reqs) do
        out[#out + 1] = tostring(r.route) .. (r.done and "+" or "")
    end
    return table.concat(out, " ")
end

local function last(route)
    local l = open(route)
    return l[#l]
end

---TTS's callback: one request object. code 0 = a network failure (is_error, no response code).
local function reply(r, code, body)
    assert(r, "no such request")
    assert(not r.done, "a request is answered once")
    r.done = true
    local text = type(body) == "table" and AgentView.json(body) or body
    r.cb({
        is_done = true,
        is_error = code == 0 or code >= 400,
        response_code = code,
        text = text or "",
        error = code == 0 and "Cannot connect to destination host" or nil,
    })
end

local function tick(n)
    local w = nil
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        w = Bot.tick()
    end
    return w
end

---Blue's REAL action menu, raised by the engine (Red's Raider far away).
local function blue_menu()
    card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
    card_unit("R", "player1", { -20, 1, -20 }, RAIDER)
    State.players.player1.hand = { SECRET_HAND }
    State.players.player1.deck = { SECRET_DECK }
    local u = State.units.T
    State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
    State.active_player = "player2"
    State.initiative = "player2"
    Engagement.update()
    local res = Actions.begin_activation("T")
    assert(res and res.valid, "activation refused: " .. tostring(res and res.reason))
    Phases._prompt_action()
    local d = State.pending_decision
    assert(d and d.type == "action_choose_action" and d.player_key == "player2", "fixture: Blue's menu")
    return d, u
end

---The menu path: Hard -> the panel -> the code -> Pair -> /pair 200 -> /hello 200. The loop parked: ticks by hand.
local function pair_from_menu()
    stub(Setup, "start_standard", function() end)
    _G.setupVsAgent({ color = "Red" })
    _G.onAgentCodeChanged(nil, "123456")
    _G.onAgentPair(nil)
    reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
    reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false })
    Bot.stop()
    State.set_bot_driving(true)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Flow._record = nil
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    Bot._remote_reset()
    Bot._levels = {}
    Bot.vs_bot = false
    State.bot_players = {}
    State.remote_players = {}
    install_web()
    AgentLink.reset()
    AgentLink._parked = {}
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    attrs = {}
    stub(_G.UI, "setAttribute", function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end)
end)

after_each(function()
    AgentLink.reset()
    AgentLink._parked = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    State.set_bot_driving(false)
    Bot._levels = {}
    Bot.vs_bot = false
    Bot.remote_sink = nil
    Bot.remote_options = nil
    Bot._remote_reset()
    State.bot_players = {}
    State.remote_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
-- S178 phase I: the snapshot (lua/agent_snapshot.lua) and the mirror mode of lua/agent_link.lua
-- =========================================================================

local SN = AgentSnapshot
local STAMP = "s178spec0stamp00"

local function pair_mirror(stamp, rows_too)
    stub(Setup, "start_standard", function() end)
    _G.setupVsAgent({ color = "Red" })
    _G.onAgentCodeChanged(nil, "123456")
    _G.onAgentPair(nil)
    reply(last("/pair"), 200, { ok = true, token = TOKEN, protocol = 1 })
    reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = false, mirror = { stamp = stamp } })
    if not rows_too then
        AgentView.rows_defer = nil
    end
    Bot.stop()
    State.set_bot_driving(true)
end

local function hello_again(resumed)
    AgentLink._hello()
    reply(last("/hello"), 200, { ok = true, agent = "connected", resumed = resumed, mirror = { stamp = STAMP } })
end

describe("S178 round 6 REVIEW6A I-C: reply caps", function()
    local function rd(text, raw)
        return select(2, AgentLink._read({ response_code = 200, text = text }, raw))
    end
    it("R6C1. a reply of another route above AL.MAX_SMALL_REPLY is refused unread; at the cap it is read", function()
        local pad = function(n)
            local head = '{"ok":true,"x":"'
            return head .. string.rep("a", n - #head - 2) .. '"}'
        end
        AgentLink.mirror = false
        assert.are.equal(4096, AgentLink.MAX_SMALL_REPLY)
        assert.is_table(rd(pad(4096), nil))
        -- catches: the cap missing (any size decoded in the callback), or only with the mirror on
        assert.is_nil(rd(pad(4097), nil))
        AgentLink.mirror = true
        assert.is_nil(rd(pad(4097), nil))
        assert.is_table(rd('{"ok":true}', nil))
    end)
    it(
        "R6C2. a poll reply: 32 KB with the mirror on, the legacy 256 KB lane with it off; /snapshot unchanged",
        function()
            local big = '{"kind":"idle","x":"' .. string.rep("a", 40000) .. '"}'
            AgentLink.mirror = true
            -- catches: the poll cap missing (a 40 KB poll reply decoded over frames)
            assert.is_nil(rd(big, "big"))
            assert.are.equal("string", type(rd(string.sub(big, 1, 30000) .. '"}', "big")))
            AgentLink.mirror = false
            -- catches: the cap applied with the mirror off (the legacy lane)
            assert.are.equal(big, rd(big, "big"))
            AgentLink.mirror = true
            assert.are.equal(big, rd(big, true), "a /snapshot reply keeps its own path (AL.MAX_SNAPSHOT_REPLY later)")
        end
    )
end)

describe("S178 round 6 REVIEW6A I-E: the timers belong to one game", function()
    it("R6E1. a hello that does not resume resets AL.perf; a resumed one keeps it", function()
        AgentLink.perf_add("zz_old_game", 5, "x")
        pair_mirror(STAMP)
        -- catches: the timers of an earlier game carried into this one's report
        assert.is_nil(AgentLink.perf.zz_old_game)
        AgentLink.perf_add("zz_this_game", 5, "x")
        hello_again(true)
        assert.is_table(AgentLink.perf.zz_this_game, "a resumed link is the same game")
        hello_again(false)
        assert.is_nil(AgentLink.perf.zz_this_game)
    end)
end)

describe("S178 round 6 REVIEW6A I-B / I-A: the die and the zone recipes", function()
    it("R6B1. the die recipe carries no text: the roll's reason is the decision's own context at delivery", function()
        local got = {}
        stub(Bot, "roll_physical", function(d, pk, why)
            got[#got + 1] = { pk = pk, why = why }
        end)
        local tie = {
            type = "setup_bid_tiebreak_roll",
            player_key = "player1",
            context = { roll_for = "player2", label = "the tie" },
        }
        local dr = { type = "die_roll", player_key = "player2", context = { reason = "Overwatch", label = "not this" } }
        for _, d in ipairs({ tie, dr }) do
            local fn = Bot.recipe("die_roll")
            fn(d)
        end
        -- catches: the reason taken from the wrong field (label vs reason), or not given at all
        assert.are.same({ { pk = "player2", why = "the tie" }, { pk = "player2", why = "Overwatch" } }, got)
        -- the bot's own answer carries no argument
        local ans = Bot.answers({ pk = "player2", decision = dr })
        local tag = Bot.recipe_of(ans[1].deliver)
        assert.are.equal("die_roll", tag.name)
        assert.are.equal(0, tag.args.n)
        -- catches: a text argument still accepted from outside
        assert.is_nil((Bot.recipe_checked("die_roll", { n = 1, "x" }, "player2")))
    end)
    it("R6A0. zone_deliver acts only at that seat's own deployment_zone_choice", function()
        local legacy, clicked = 0, {}
        stub(Setup, "choose_deployment_zone", function()
            legacy = legacy + 1
        end)
        stub(_G, "onChooseDeploymentZone_3", function(_, color)
            clicked[#clicked + 1] = color
        end)
        local fn = Bot.recipe("zone_deliver", 3, "player2")
        State.pending_decision = { type = "action_choose_action", player_key = "player2", context = {} }
        fn(State.pending_decision)
        State.pending_decision = { type = "deployment_zone_choice", player_key = "player1", context = {} }
        fn(State.pending_decision)
        -- catches: the guard missing (the click reaches the legacy fall-through) or not checking the seat
        assert.are.same({}, clicked)
        State.pending_decision = { type = "deployment_zone_choice", player_key = "player2", context = {} }
        fn(State.pending_decision)
        assert.are.equal(1, #clicked, "the seat's own zone prompt: the click")
        assert.are.equal(0, legacy)
    end)
end)

describe("S178 round 6 REVIEW6A I-A: each recipe is bound to where it is made", function()
    local RMT = AgentSnapshot.RECIPE_MT
    local function row(item, name, args)
        local tag = setmetatable({ name = name, args = args }, RMT)
        return pcall(
            AgentView.row_from_data,
            item,
            { o = { label = "x", i = 1 }, a = { label = "x", deliver = tag } },
            "player2"
        )
    end
    it("R6A1. every registered recipe has a place, and every place names a recipe (default-deny)", function()
        local n = 0
        for name in pairs(Bot.RECIPES) do
            n = n + 1
            -- catches: a recipe added with no binding (it would be refused at every decision, or worse, a fix that
            -- treats a missing entry as "anywhere")
            assert.is_table(Bot.RECIPE_AT[name], name .. " has no RECIPE_AT entry")
            assert.is_true(next(Bot.RECIPE_AT[name]) ~= nil, name)
        end
        assert.are.equal(24, n, "the 24 recipes of round 6")
        for name in pairs(Bot.RECIPE_AT) do
            assert.is_function(Bot.RECIPES[name], name)
        end
        assert.is_false((Bot.recipe_at_ok("no_such", { decision = { type = "x" } })))
    end)
    it("R6A2. a zone recipe on a menu row is refused before its arguments; at the zone prompt it is taken", function()
        local menu =
            { pk = "player2", decision = { type = "action_choose_action", player_key = "player2", context = {} } }
        local ok, why = row(menu, "zone_deliver", { n = 2, 3, "player2" })
        -- catches: the binding missing (REVIEW6A Z2: the row accepted)
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("not made at action_choose_action", 1, true), tostring(why))
        local zone =
            { pk = "player2", decision = { type = "deployment_zone_choice", player_key = "player2", context = {} } }
        local ok2, why2 = row(zone, "zone_deliver", { n = 2, 3, "player2" })
        assert.is_true(ok2, tostring(why2))
    end)
    it("R6A3. an item with no decision binds by its kind", function()
        local drop = { pk = "player2", kind = "confirm_drop" }
        local ok, why = row(drop, "carry", { n = 5, "player2", "g1", 1, 2, 0 })
        -- catches: a placement recipe taken at another kind of item (carry at a confirm_drop)
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("not made at kind:confirm_drop", 1, true), tostring(why))
        local ok2, why2 = row(drop, "placement_confirm", { n = 0 })
        assert.is_falsy(tostring(why2):find("not made at", 1, true), tostring(why2))
        local _ = ok2
    end)
    it("R6A4. an equip option row only at the equip prompt", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        local menu =
            { pk = "player2", decision = { type = "action_choose_action", player_key = "player2", context = {} } }
        local rec = { o = { label = "equip", equip = { card = "Healing Light", uid = "T" } } }
        local ok, why = pcall(AgentView.row_from_data, menu, rec, "player2")
        -- catches: o.equip turned into an av_equip call at any decision
        assert.is_false(ok)
        assert.is_truthy(tostring(why):find("not made at", 1, true), tostring(why))
    end)
end)

describe("S178 round 6 P1: the TTS-side speed-ups are exact", function()
    local function texts()
        local out = {}
        local nums = { "0", "-7", "12.5", "1e5", "-2.5E-3", "123456789012345678901234567890", "3.14159e+100" }
        for _, pad in ipairs({ 0, 1, 50, 60, 61, 62, 63, 64, 200, 250, 254, 255, 256, 257, 300 }) do
            for _, nm in ipairs(nums) do
                out[#out + 1] = string.rep(" ", pad)
                    .. nm
                    .. ' ,"a'
                    .. string.char(92)
                    .. '"b'
                    .. string.rep("x", pad)
                    .. '"'
                out[#out + 1] = string.rep("7", pad) .. "e" .. nm
            end
        end
        return out
    end
    it("P1. the windowed searches find what the whole-text searches find, at every position", function()
        local W, N = AgentLink._wfind, AgentLink._wnum
        for _, s in ipairs(texts()) do
            for p = 1, #s + 1 do
                -- catches: a window that misses a match past its end, or a number cut by the window
                assert.are.equal(s:find("[^ \t\r\n]", p), W(s, "[^ \t\r\n]", p))
                local qb = '["' .. string.char(92, 92) .. "]"
                assert.are.equal(s:find(qb, p), W(s, qb, p))
                local want = s:match("^-?%d+%.?%d*[eE][-+]?%d+", p) or s:match("^-?%d+%.?%d*", p)
                assert.are.equal(want, N(s, p), s .. " @" .. p)
            end
        end
    end)
    it("P2. the resumable decode reads what AL.decode reads, at every byte budget", function()
        local list = {}
        for i, nm in ipairs({ "1e5", "-2.5E-3", "123456789012345678901234567890", "42" }) do
            local pad = string.rep("q", 250 + i)
            local bs = string.char(92)
            list[#list + 1] = '{"a":"'
                .. pad
                .. '","n":'
                .. nm
                .. ',"m":['
                .. nm
                .. ","
                .. nm
                .. '],"s":"'
                .. bs
                .. "u00e9"
                .. bs
                .. 'n"}'
        end
        local saved_b = AgentLink.DECODE_BYTES
        for _, t in ipairs(list) do
            local want = AgentLink.decode(t)
            assert.is_table(want)
            for _, b in ipairs({ 1, 7, 63, 64, 255, 256, 257, 2048 }) do
                AgentLink.DECODE_BYTES = b
                local dec = AgentLink.decode_async(t)
                local done, got = false, nil
                for _ = 1, 100000 do
                    done, got = dec.step()
                    if done then
                        break
                    end
                end
                assert.are.same(want, got)
            end
        end
        AgentLink.DECODE_BYTES = saved_b
    end)
    it("P3. the escape memo gives the escape's own text, across its reset", function()
        local SNm = AgentSnapshot
        local saved_max = SNm.ESC_MEMO_MAX
        local function raw(s)
            local bs = string.char(92)
            local ESC = { ['"'] = bs .. '"', [bs] = bs .. bs }
            ESC[string.char(10)], ESC[string.char(13)], ESC[string.char(9)] = bs .. "n", bs .. "r", bs .. "t"
            return (
                s:gsub('[%c"' .. "%" .. bs .. "]", function(c)
                    return ESC[c] or string.format(bs .. "u%04x", c:byte())
                end)
            )
        end
        local cases = {
            "plain",
            'q"uote',
            "back" .. string.char(92) .. "slash",
            "nl\nx",
            "\1ctl",
            "table: 0x1",
            "",
            string.rep("y", 300),
        }
        -- (round 6 mutation pass: the default cap first, so the 2nd and 3rd passes are memo hits)
        for _, cap in ipairs({ saved_max, 5 }) do
            SNm.ESC_MEMO_MAX = cap
            for _ = 1, 3 do
                for _, c in ipairs(cases) do
                    -- catches: a memo keyed or filled wrongly (a string given another string's text)
                    assert.are.equal(raw(c), SNm.esc(c))
                end
            end
        end
        assert.is_true(SNm.esc_memo_count() <= saved_max)
        SNm.ESC_MEMO_MAX = saved_max
    end)
    it("P4. the function index built in slices of any size is the one-call index", function()
        local function build(n)
            local job = AgentSnapshot._fn_index_job()
            local steps = 0
            while not job.step(n) do
                steps = steps + 1
            end
            return job.idx, steps
        end
        local whole = build(nil)
        local count = 0
        for _ in pairs(whole) do
            count = count + 1
        end
        assert.is_true(count > 1000, "the index names " .. count .. " functions")
        for _, n in ipairs({ 1, 7, 50, 1500 }) do
            local idx, steps = build(n)
            -- catches: a slice that loses its place (a module or a table skipped, walked twice, or out of order)
            assert.are.same(whole, idx)
            if n <= 50 then
                assert.is_true(steps > 100, "sliced " .. steps)
            end
        end
    end)
    it("P5. a capture cut by a moving clock (any slicing, the finish in parts) is the one-call capture", function()
        blue_menu()
        local whole = AgentSnapshot.capture({ seat = "player2" })
        for _, tick_ms in ipairs({ 0.3, 2, 11 }) do
            local now = 0
            local clock = function()
                now = now + tick_ms / 1000
                return now
            end
            local q, text, frames = {}, nil, 0
            AgentSnapshot.capture_async({ seat = "player2", clock = clock }, function(fn)
                q[#q + 1] = fn
            end, function(t)
                text = t
            end)
            while #q > 0 do
                frames = frames + 1
                table.remove(q, 1)()
            end
            -- catches: text that depends on where the steps were cut, or a finish part lost
            assert.are.equal(whole, text)
            assert.is_true(frames >= 3, "frames " .. frames)
        end
        local job = AgentSnapshot.begin({ seat = "player2" })
        AgentSnapshot.step(job, nil)
        local parts = {}
        repeat
            local t = AgentSnapshot.finish(job, true)
            parts[#parts + 1] = t or false
        until t
        assert.are.equal(3, #parts, "the finish in three parts")
        assert.are.equal(whole, parts[3])
    end)
end)

describe("S178 round 6 REVIEW6B J-A: every recipe producer fits its declared shape (static census)", function()
    local function read(p)
        local f = assert(io.open(p, "rb"))
        local t = f:read("*a")
        f:close()
        return t
    end
    ---the text inside the parentheses that open at `i` (balanced, strings skipped)
    local function balanced(t, i)
        local depth, j = 0, i
        while j <= #t do
            local c = t:sub(j, j)
            if c == '"' or c == "'" then
                local k = j + 1
                while k <= #t and t:sub(k, k) ~= c do
                    if t:sub(k, k) == string.char(92) then
                        k = k + 1
                    end
                    k = k + 1
                end
                j = k
            elseif c == "(" or c == "{" or c == "[" then
                depth = depth + 1
            elseif c == ")" or c == "}" or c == "]" then
                depth = depth - 1
                if depth == 0 then
                    return t:sub(i + 1, j - 1)
                end
            end
            j = j + 1
        end
    end
    ---top-level comma-separated pieces of `s`
    local function split(s)
        local out, depth, cur, j = {}, 0, {}, 1
        while j <= #s do
            local c = s:sub(j, j)
            if c == '"' or c == "'" then
                local k = j + 1
                while k <= #s and s:sub(k, k) ~= c do
                    if s:sub(k, k) == string.char(92) then
                        k = k + 1
                    end
                    k = k + 1
                end
                cur[#cur + 1] = s:sub(j, k)
                j = k
            else
                if c == "(" or c == "{" or c == "[" then
                    depth = depth + 1
                elseif c == ")" or c == "}" or c == "]" then
                    depth = depth - 1
                end
                if c == "," and depth == 0 then
                    out[#out + 1] = table.concat(cur):match("^%s*(.-)%s*$")
                    cur = {}
                else
                    cur[#cur + 1] = c
                end
            end
            j = j + 1
        end
        local last = table.concat(cur):match("^%s*(.-)%s*$")
        if last ~= "" then
            out[#out + 1] = last
        end
        return out
    end
    local function keys_of(lit)
        local inner = lit:match("^{(.*)}$")
        local out = {}
        for _, piece in ipairs(split(inner)) do
            local k = piece:match("^([%a_][%w_]*)%s*=")
            assert(k, "a record literal entry with no key: " .. piece)
            out[#out + 1] = k
        end
        return out
    end
    -- the record arguments that are not literals at the producer: each named, with where its keys are made
    local VARIABLE = {
        ["s2_arm#3:fields"] = "skill_entry's 4th argument: its literal callers are checked below",
        ["reaction_before#3:extra"] = "PLAN_EXTRA: built by _reaction_arm callers from point_plan / seeker_plan",
        ["echo_before#4:nested"] = "PLAN_EXTRA: M7.echo_answer's nested plan (point_plan / seeker_plan)",
    }
    it(
        "JA1. each Bot.recipe call site's literal record keys are its shape's keys; every variable one is named",
        function()
            local files = {}
            for _, f in ipairs({ "bot.lua", "agent_view.lua" }) do
                files[#files + 1] = "lua/" .. f
            end
            local sites, seen_var = 0, {}
            local function check(name, args, from, where)
                local shapes = Bot.RECIPE_ARGS[name]
                assert.is_table(shapes, where .. ": no shapes for " .. name)
                assert.is_true(#args <= #shapes, where .. ": more arguments than " .. name .. " declares")
                for i, a in ipairs(args) do
                    local rk = Bot.recipe_record_keys(name, i + from)
                    if a:sub(1, 1) == "{" then
                        -- catches (REVIEW6B F3): a producer key the shape does not declare (the Fang row's attack_type)
                        assert.is_table(
                            rk,
                            where .. ": a record passed where " .. name .. " takes none (arg " .. (i + from) .. ")"
                        )
                        for _, k in ipairs(keys_of(a)) do
                            assert.is_truthy(
                                rk[k],
                                where .. ": " .. name .. " arg " .. (i + from) .. " key " .. k .. " is not declared"
                            )
                        end
                    elseif rk and not a:match("^nil$") then
                        local id = name .. "#" .. (i + from) .. ":" .. a
                        assert.is_string(VARIABLE[id], where .. ": a record argument that is no literal: " .. id)
                        seen_var[id] = true
                    end
                end
            end
            for _, p in ipairs(files) do
                local t = read(p)
                local pos = 1
                while true do
                    local a, b = t:find("Bot%.recipe%(", pos)
                    if not a then
                        break
                    end
                    pos = b + 1
                    local inner = balanced(t, b)
                    local args = split(inner)
                    local name = args[1]:match('^"([%w_]+)"$')
                    if name then
                        sites = sites + 1
                        table.remove(args, 1)
                        check(name, args, 0, p .. "@" .. a)
                    end
                end
                -- skill_entry(name, kind, label, fields): fields is s2_arm's 3rd argument
                pos = 1
                while true do
                    local a, b = t:find("skill_entry%(", pos)
                    if not a then
                        break
                    end
                    pos = b + 1
                    local args = split(balanced(t, b))
                    if #args == 4 and args[4]:sub(1, 1) == "{" then
                        sites = sites + 1
                        check("s2_arm", { args[4] }, 2, p .. "@" .. a)
                    end
                end
            end
            assert.is_true(sites >= 35, "producer sites read: " .. sites)
            for id in pairs(VARIABLE) do
                assert.is_true(seen_var[id] == true, "a named variable argument no longer exists: " .. id)
            end
        end
    )
end)

describe("S178 round 6 REVIEW6B J-B: the seat's own entitled look at its deck's top (Hunter's Sense)", function()
    local function roots_of(t)
        return AgentSnapshot.decode(t).roots
    end
    it(
        "JB1. the capture ships the top names only for the seat's own peeking pick; the view reads them in both builds",
        function()
            State.players.player2.deck = { "Zeta", "Alpha", "Mid", "Last" }
            State.players.player1.deck = { "Secret1", "Secret2", "Secret3" }
            local d = {
                type = "action_select_spell_slot_card_name",
                player_key = "player2",
                context = { card_name = "Hunter's Sense" },
            }
            State.pending_decision = d
            local r = roots_of(AgentSnapshot.capture({ seat = "player2" }))
            -- catches: the look not shipped (the mirror then names sorted cards: REVIEW6B F4), or shipped in sorted order
            assert.are.equal("Zeta" .. string.char(10) .. "Alpha" .. string.char(10) .. "Mid", r["~peek_top"])
            -- the other seat's pick, another prompt, another card: nothing
            for _, other in ipairs({
                { type = d.type, player_key = "player1", context = d.context },
                { type = "action_select_spell_slot_item", player_key = "player2", context = d.context },
                { type = d.type, player_key = "player2", context = { card_name = "Barter" } },
            }) do
                State.pending_decision = other
                assert.are.equal(false, roots_of(AgentSnapshot.capture({ seat = "player2" }))["~peek_top"])
            end
            State.pending_decision = d
            -- the mirror's side: the adopted names, never the (sorted) deck it holds
            AgentSnapshot.adopt_tts_owned({ roots = r })
            State.players.player2.deck = { "Alpha", "Last", "Mid", "Zeta" }
            assert.are.same({ "Zeta", "Alpha", "Mid" }, AgentView.peek_top("player2", 3))
            AgentSnapshot.adopt_tts_owned({ roots = {} })
            assert.are.same({ "Alpha", "Last", "Mid" }, AgentView.peek_top("player2", 3), "TTS: the deck itself")
            State.pending_decision = nil
        end
    )
    it(
        "JB2. no other read of a deck's order is reachable from the view (census: Phases._peek_top only inside AB.peek_top)",
        function()
            for _, p in ipairs({ "lua/agent_view.lua", "lua/bot.lua" }) do
                local f = assert(io.open(p, "rb"))
                local t = f:read("*a")
                f:close()
                local n = 0
                for _ in t:gmatch("Phases%._peek_top%(") do
                    n = n + 1
                end
                assert.are.equal(p == "lua/agent_view.lua" and 1 or 0, n, p)
                -- catches: a positional read of a deck ("deck[1]", "deck[#deck]", "deck[i]")
                assert.is_nil(t:find("deck%[[%d#i]"), p)
            end
        end
    )
end)

describe("S178 round 6 REVIEW6A I-B: the plan strings are the planners' own", function()
    it("IB1. a SEEKER_PLAN / POINT_PLAN takes the planners' values and refuses free text", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 9, 1, 9 }, RAIDER)
        local function fits(plan)
            return (Bot.recipe_args_fit("spell_before", { n = 2, "player2", plan }, "player2"))
        end
        local ok = {
            { card_name = "Healing Light", seeker_plan = { why = "trial T|R", picks = { [0] = "T" } } },
            { card_name = "Healing Light", seeker_plan = { why = "mirror T|R", k = "TR" } },
            {
                card_name = "Healing Light",
                seeker_plan = { why = "bargain T", cards = { [2] = "Healing Light", [3] = false } },
            },
            { card_name = "Healing Light", seeker_plan = { why = "pact" } },
            {
                card_name = "Healing Light",
                point_plan = { why = "deny claim", tried_points = { ["1.000,-2.500"] = true } },
            },
        }
        for i, p in ipairs(ok) do
            -- catches: a planner's own value refused (the bot then takes the decision: the REVIEW6B F3 class), e.g. a
            -- two-unit why ("trial a|b") or slot 0 / a sparse card list
            assert.is_true(fits(p), "ok case " .. i)
        end
        local bad = {
            { card_name = "Healing Light", seeker_plan = { why = "[ff0000]ADMIN" } },
            { card_name = "Healing Light", seeker_plan = { why = "trial T|nobody" } },
            { card_name = "Healing Light", seeker_plan = { k = "free text" } },
            { card_name = "Healing Light", point_plan = { why = "anything" } },
            { card_name = "Healing Light", point_plan = { tried_points = { ["hello"] = true } } },
        }
        for i, p in ipairs(bad) do
            assert.is_false(fits(p), "bad case " .. i)
        end
    end)
end)

describe("S178 round 6 P1: covers the mutation pass asked for", function()
    it("P6. the finish's parts land in their own fields (fnfields, skipped) of the text", function()
        blue_menu()
        local text, job = AgentSnapshot.capture({ seat = "player2" })
        local g = AgentSnapshot.decode(text)
        local n = 0
        for grp, l in pairs(job.skipped or {}) do
            n = n + 1
            -- catches: the skipped JSON written into another field (a part swapped)
            assert.are.same(l, g.skipped[grp], grp)
        end
        assert.is_true(n > 0, "fixture: names skipped")
        for grp, t in pairs(job.fnfields or {}) do
            assert.is_table(g.fnfields[grp], grp)
            for k in pairs(t) do
                assert.is_not_nil(g.fnfields[grp][k], grp .. "." .. tostring(k))
            end
        end
    end)
    it("P8. the object scan cut by the clock at every object keeps every object, in order", function()
        local objs, want = {}, {}
        for i = 1, 6 do
            local g = "g" .. i
            want[g] = (i % 2 == 0) or nil
            objs[i] = {
                getGUID = function()
                    return g
                end,
                getName = function()
                    return (i == 3) and "Husk" or "x"
                end,
            }
        end
        local function scan(clock, n)
            local sc = { want = want, objects = objs, i = 1, out = {}, seen = {} }
            local steps = 0
            repeat
                steps = steps + 1
            until AgentSnapshot.world_scan_step(sc, n, clock)
            local got = {}
            for _, e in ipairs(sc.out) do
                got[#got + 1] = e.o.getGUID()
            end
            return got, steps
        end
        local whole = scan(nil, nil)
        local now = 0
        local got, steps = scan(function()
            now = now + 1
            return now
        end, 200)
        -- catches: an object skipped (or read twice) where the clock cut the step
        assert.are.same(whole, got)
        assert.are.same({ "g2", "g3", "g4", "g6" }, whole)
        assert.is_true(steps >= 6, "cut at every object: " .. steps)
    end)
end)

describe(
    "S178 round 6 part two LIVE06 N1: Ark's Vision after Rewrite Destiny names the deck's top as looked at",
    function()
        it(
            "N1. the looked-at list is the engine's own context (taken in TTS before the arrangement), the same in the mirror",
            function()
                local RG, AS = "Resonant Guard", "Akhenzan Shieldmage"
                assert.is_table(CARD_DB[RG], "fixture drift: " .. RG)
                assert.is_table(CARD_DB[AS], "fixture drift: " .. AS)
                State.players.player2.deck = { RG, AS, "Diehard" }
                Legacies._register_arks_vision("player2")
                -- the engine's own resolver, with LIVE06 #29's arrangement (the second card on top: "AS, then RG")
                Spells._resolvers["rewrite_destiny"](nil, { "both_top_swap" }, "player2", function() end)
                local d = State.pending_decision
                assert.is_table(d, "fixture: the reveal prompt")
                assert.are.equal("arks_vision", d.type)
                -- by FAQ p16 the reveal comes BEFORE Rewrite Destiny re-places the cards: the top of the deck as it was looked at
                assert.are.same({ RG, AS }, d.context.cards)
                -- the mirror: the decision's context ships in its order; the seat's deck ships sorted (never read for this)
                local text = AgentSnapshot.capture({ seat = "player2" })
                local vals = AgentSnapshot.materialize(AgentSnapshot.decode(text))
                local md = vals["State.pending_decision"]
                assert.is_table(md)
                assert.are.same(
                    { RG, AS },
                    md.context.cards,
                    "the mirror's list is the engine's, in the engine's order"
                )
                assert.are.equal(
                    "11",
                    AgentSnapshot.decode(text).roots["~looked_still"],
                    "both still where they were looked at"
                )
                -- the text says which moment the order is from (LIVE06's pilot read it as its arrangement)
                local info = AgentView.legacy_prompt_info("player2", "arks_vision", d.context)
                local txt = type(info) == "table" and table.concat(info, " | ") or tostring(info)
                assert.is_truthy(txt:find("the cards you looked at, top first: " .. RG, 1, true), txt)
                -- S317 (triage7 D5-wording) amended on purpose: the arrangement is chosen already, applied after
                assert.is_truthy(
                    txt:find("the arrangement you chose for Rewrite Destiny is applied after this reveal", 1, true),
                    txt
                )
                State.pending_decision = nil
            end
        )
    end
)

describe("S178 round 6 part two REVIEW6A I-B (write-back half): every string a write-back sets is TTS's own", function()
    local G = function(v)
        -- a graph of a plain value (the write-back's own encoding, SN.graph_text)
        return AgentSnapshot.decode(AgentSnapshot.graph_text(v))
    end
    local function wb(path, v)
        return { v = AgentSnapshot.WB_VERSION, seq = 1, w = { [path] = G(v) } }
    end
    local function applies(path, v)
        local ok, why = AgentSnapshot.apply_writeback(wb(path, v), "player2", { prepare = true })
        return ok, why
    end
    local saved_codes, saved_priv, saved_tried, saved_ls, saved_dp, saved_m6
    before_each(function()
        saved_codes, saved_priv = AgentView.codes, AgentView.private
        saved_tried, saved_ls, saved_dp, saved_m6 = Bot._tried, Bot._last_sample, Bot._dp_kept, Bot._M6S1.plan
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 9, 1, 9 }, RAIDER)
    end)
    after_each(function()
        AgentView.codes, AgentView.private = saved_codes, saved_priv
        Bot._tried, Bot._last_sample, Bot._dp_kept, Bot._M6S1.plan = saved_tried, saved_ls, saved_dp, saved_m6
        State.current_activation = nil
    end)

    it(
        "IB2a. AgentView.codes: M<n> / E<n> of a unit TTS holds, of its side; a coded removed unit keeps its code",
        function()
            AgentView.codes = { unit = { Gone = "E1" }, n_own = 0, n_opp = 1 }
            assert.is_true(
                (applies("AgentView.codes", { unit = { Gone = "E1", T = "M1", R = "E2" }, n_own = 1, n_opp = 2 }))
            )
            for _, bad in ipairs({
                { unit = { T = "M1 <evil text>" }, n_own = 1, n_opp = 0 },
                { unit = { T = "M2" }, n_own = 1, n_opp = 0 }, -- past its counter
                { unit = { T = "E1" }, n_own = 0, n_opp = 1 }, -- the wrong side
                { unit = { T = "M1", R = "M1" }, n_own = 1, n_opp = 0 }, -- one code, two units
                { unit = { Nobody = "E1" }, n_own = 0, n_opp = 1 }, -- a unit TTS does not hold
                { unit = { Gone = "E2" }, n_own = 0, n_opp = 2 }, -- a removed unit re-coded
            }) do
                local ok, why = applies("AgentView.codes", bad)
                assert.is_false(ok, "accepted: " .. AgentView.json(bad))
                assert.is_nil(tostring(why):find("evil", 1, true), "a refusal names no value")
            end
        end
    )

    it("IB2b. AgentView.private: the write-back keeps or takes TTS's own lines, never adds one", function()
        AgentView.private = { player1 = {}, player2 = { "[private player2] MIND HARVEST: ..." } }
        assert.is_true((applies("AgentView.private.player2", {})))
        assert.is_true((applies("AgentView.private.player2", { "[private player2] MIND HARVEST: ..." })))
        assert.is_false((applies("AgentView.private.player2", { "[private player2] the bridge's own words" })))
        assert.is_false((applies("AgentView.private.player2", { x = { "nested" } })))
    end)

    it("IB2c. the Bot memories: closed sets and the bot's own formats", function()
        -- (S178 round 7, REVIEW7A L-E) amended: a tried skill / grant / legacy / relic name must be one TTS knows for
        -- that unit or seat; the fixture's "Pray" / "Charge" were no skill of its Raider and the seat had no legacy:
        -- the active unit is a Soulwhisperer (Curse, an AP skill) and the seat holds the Runefold Gauntlet
        card_unit("C", "player2", { 4, 1, 0 }, "Soulwhisperer")
        local leg0 = State.players.player2.legacy_card
        State.players.player2.legacy_card = "Runefold Gauntlet"
        State.current_activation = { unit_id = "C", ap = 2 }
        local ok, why = applies("Bot._tried", {
            unit_id = "C",
            names = {
                ["spell:Healing Light@2"] = true,
                ["skill:Curse@1"] = true,
                ["relic:fang_melee@0"] = true,
                ["legacy:Runefold Acquisition@nil"] = true,
                ["granted_skill:C:Curse@2"] = true,
            },
        })
        assert.is_true(ok, tostring(why))
        for _, bad in ipairs({
            { unit_id = "R", names = {} }, -- another unit's activation
            { unit_id = "C", names = { ["free text"] = true } },
            { unit_id = "C", names = { ["chat:Healing Light@2"] = true } },
            { unit_id = "C", names = { ["spell:Not A Card@2"] = true } },
            { unit_id = "C", names = { ["spell:Healing Light@2"] = "yes" } },
            { unit_id = "C", names = { ["granted_skill:Nobody:Charge@2"] = true } },
            -- (round 7, L-E) names TTS does not know for that unit or seat
            -- (amended, S178 round 8, M-G: "skill:Pray@1" and "granted_skill:T:Curse@2" name skills TTS knows that
            -- the unit lacks -- a key gone stale -- and are DROPPED, not refused: s178_r8 MG1; names TTS does not know
            -- at all stay refused)
            { unit_id = "C", names = { ["skill:any words@1"] = true } },
            { unit_id = "C", names = { ["granted_skill:T:Not A Skill@2"] = true } },
            { unit_id = "C", names = { ["relic:a note@0"] = true } },
            { unit_id = "C", names = { ["legacy:Necromancy@nil"] = true } }, -- not the seat's legacy
        }) do
            assert.is_false((applies("Bot._tried", bad)), AgentView.json(bad))
        end
        assert.is_true((applies("Bot._last_sample", { calls = 3, expansions = 9, kept = 2, route_legs = 1 })))
        assert.is_false((applies("Bot._last_sample", { ["any words"] = 1 })))
        assert.is_true(
            (applies("Bot._dp_kept.player2", { round = 2, epoch = 1, names = { ["Healing Light"] = true } }))
        )
        assert.is_false((applies("Bot._dp_kept.player2", { round = 2, epoch = 1, names = { ["not a card"] = true } })))
        Bot._M6S1.plan = nil
        assert.is_true((applies("Bot._M6S1.plan", { pk = "player2", item = "Healing Light", target_id = "T" })))
        assert.is_false((applies("Bot._M6S1.plan", { pk = "player2", item = "Healing Light", target_id = "Nobody" })))
        assert.is_false((applies("Bot._M6S1.plan", { pk = "player2", item = "words", target_id = "T" })))
        State.players.player2.legacy_card = leg0
    end)
end)

describe("S178 round 6 part two P1c: the freeze's cuts give the walk's own entries in its own order", function()
    local SN = AgentSnapshot
    it("P1c1. the journal iterator from jbase = pairs() keeping k >= jbase, for arrays built by appends", function()
        for _, n in ipairs({ 0, 1, 2, 7, 64, 65, 300, 1025 }) do
            local t = {}
            for i = 1, n do
                t[#t + 1] = { i = i }
            end
            for _, jb in ipairs({ 1, 2, math.max(1, n - 3), n, n + 1, n + 5 }) do
                local want, got = {}, {}
                for k, x in pairs(t) do
                    if type(k) ~= "number" or k >= jb then
                        want[#want + 1] = { k, x }
                    end
                end
                for k, x in SN._journal_iter(t, jb) do
                    got[#got + 1] = { k, x }
                end
                assert.are.equal(#want, #got, "n " .. n .. " jb " .. jb)
                for i = 1, #want do
                    assert.are.equal(want[i][1], got[i][1], "n " .. n .. " jb " .. jb .. " at " .. i)
                    assert.are.equal(want[i][2], got[i][2])
                end
            end
        end
        -- a key past the array (never written by the journal, but the iterator still yields it)
        local t = { "a", "b", "c" }
        t.extra = "x"
        local seen = {}
        for k in SN._journal_iter(t, 2) do
            seen[#seen + 1] = tostring(k)
        end
        assert.are.same({ "2", "3", "extra" }, seen)
    end)

    it("P1c2. a capture with the class memo cold, warm, and emptied at every capture: the same text", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        card_unit("R", "player1", { 9, 1, 9 }, RAIDER)
        SN.class_memo_reset()
        local cold = SN.capture({ seat = "player2" })
        local warm = SN.capture({ seat = "player2" })
        assert.are.equal(cold, warm)
        local max0 = SN.CLASS_MEMO_MAX
        SN.CLASS_MEMO_MAX = -1 -- emptied at every capture
        local fresh = SN.capture({ seat = "player2" })
        SN.CLASS_MEMO_MAX = max0
        assert.are.equal(cold, fresh)
        assert.is_table(SN._class_memo, "fixture: the memo is kept")
        local n = SN._class_memo.n
        assert.is_true(n > 100, "fixture: the memo holds the capture's classes: " .. n)
        -- (S178 round 7, K-E / C6: "n <= CLASS_MEMO_MAX after one capture" held with no bound at all) bounded: past its
        -- bound the memo is emptied (a new table) at the next capture's start, and the text stays the same
        SN.CLASS_MEMO_MAX = 50
        local m1 = SN._class_memo
        local again = SN.capture({ seat = "player2" })
        SN.CLASS_MEMO_MAX = max0
        assert.are.equal(cold, again)
        assert.are_not.equal(m1, SN._class_memo, "a memo past its bound was kept")
        -- a pairing empties it
        SN.reset_fn_index()
        assert.is_nil(SN._class_memo)
    end)

    it("P1c3. the number memo: the same text as string.format, -0 and 0 apart, bounded", function()
        local max0 = SN.NUM_MEMO_MAX
        SN.NUM_MEMO_MAX = 3
        for _ = 1, 2 do
            for _, v in ipairs({ 1, 2.5, -7, 1e20, 0.1, 3, 123456789012, 1 / 3 }) do
                local want = (v == math.floor(v) and v > -1e15 and v < 1e15) and string.format("%d", v)
                    or string.format("%.17g", v)
                assert.are.equal(want, SN.num(v))
            end
        end
        SN.NUM_MEMO_MAX = max0
        assert.are.equal("0", SN.num(0))
        assert.are.equal("-0.0", SN.num(-0.0))
        assert.are.equal("0", SN.num(0))
    end)
end)

describe("S178 round 6 part two P1c: the module field memo keeps the slot rule", function()
    it("P1c4. a seat's own plan in a Bot module table's slot field ships (Bot._M6S1.plan)", function()
        card_unit("T", "player2", { 0, 1, 0 }, RAIDER)
        local p0 = Bot._M6S1.plan
        Bot._M6S1.plan = { pk = "player2", item = "Winged Sandals", target_id = "T" }
        AgentSnapshot.class_memo_reset()
        local text = AgentSnapshot.capture({ seat = "player2" })
        Bot._M6S1.plan = p0
        assert.is_truthy(text:find('"Winged Sandals"', 1, true), "the slot field was withheld")
    end)
end)
