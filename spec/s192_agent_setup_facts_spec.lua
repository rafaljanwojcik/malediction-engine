-- S192 Stage B2: the agent seat's setup facts by real path reach (lua/setup_eval.lua through lua/agent_view.lua).
--
--   1. a TERRAIN placement option says what the piece does per corner pair (a lane it lengthens, cover beside a husk,
--      a narrowed exit), or "little effect";
--   2. a HUSK placement option says which corner of each pair reaches the point first by path, by how much, and the
--      cover beside it;
--   3. the placement INFO's DEPLOYMENT block: per corner the path to each husk for a large and a small base ("-": no
--      path), the husks it reaches first, its exit room, and the "favours corner N" line;
--   4. the setup bid, the bid choice and the corner choice read the corner value and its terms;
--   5. the hypothetical placement leaves State exactly as it found it (an error inside it too);
--   6. no hidden information (the enemy's hand and deck order) in any of it;
--   7. a real setup (seed 3): every offered placement point carries its purpose line.
--
-- Boards use REAL terrain: the shipped pieces' captured footprints (scripts/bot_match/terrain_fixture.lua) and their
-- CARD_DB texture-variant regions, as spec/s192_setup_eval_spec.lua builds them.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local FIX = dofile("scripts/bot_match/terrain_fixture.lua")
local PRISTINE_EVENTS = Events.snapshot()

local function base_fp(rec)
    local polys = {}
    for _, poly in ipairs(rec.polygons) do
        local pp = {}
        for _, v in ipairs(poly) do
            pp[#pp + 1] = { v[1], v[2] }
        end
        polys[#polys + 1] = pp
    end
    return Geometry.make_footprint(polys, { 0, 0 }, rec.probe_rotation_y or 0)
end

local n_pieces = 0
local function piece(seeker, idx, x, z, yaw)
    local rec = assert(FIX[seeker][idx], "no fixture piece")
    n_pieces = n_pieces + 1
    Terrain.register_terrain({
        guid = "terr_" .. n_pieces,
        card_name = rec.card_name,
        texture_url = rec.image,
        position = { x, 1, z },
        rotation_y = yaw or 0,
        footprint = Geometry.transform_footprint(base_fp(rec), { x, z }, yaw or 0),
        skills = {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

---The piece a placement turn carries, as AB.terrain_purpose reads it (the bot's probe gives the footprint).
local function carried(seeker, idx)
    local rec = assert(FIX[seeker][idx], "no fixture piece")
    return { card_name = rec.card_name, texture_url = rec.image, fp = base_fp(rec) }
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1.05, z }, active = true }
end

-- the wall of spec/s192_setup_eval_spec.lua board 2, its middle block left out (the option under test closes it)
local function wall_ends()
    piece("morrida", 4, 3.2, 8.8, 45)
    piece("polinore", 4, 8.8, 3.2, 45)
end

local function board_wall()
    piece("londriel", 4, 6, 6, 45)
    wall_ends()
    husk("h1", 0, 0)
end

local function board_boxed()
    piece("londriel", 4, 7, 11.0, 90)
    piece("morrida", 4, 7, 6.8, 90)
    piece("polinore", 4, 11.0, 7, 0)
    husk("h1", 0, 0)
end

local function ser(v, depth)
    depth = depth or 0
    local t = type(v)
    if t == "number" then
        return string.format("%.17g", v)
    elseif t == "string" then
        return string.format("%q", v)
    elseif t ~= "table" then
        return tostring(t == "function" and "fn" or v)
    end
    if depth > 12 then
        return "{...}"
    end
    local keys = {}
    for k in pairs(v) do
        keys[#keys + 1] = k
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = tostring(k) .. "=" .. ser(v[k], depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

---The husks on the board now.
local function husks_now()
    local ids = {}
    for hid in pairs(State.husks or {}) do
        ids[#ids + 1] = hid
    end
    return ids
end

local function fresh_av(me)
    dofile("lua/agent_view.lua")
    AgentView.C.me = me or "player1"
    return AgentView
end

local function info_of(AB, ty)
    local d = ty and { type = ty, player_key = "player1", context = {} } or nil
    local item = d and { pk = "player1", kind = "decision", decision = d }
        or { pk = "player1", kind = "placement", stage = "husks" }
    return tostring(AB.prompt_info(item, d, {}, {}))
end

describe("S192 B2: the agent's setup facts", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.restore(PRISTINE_EVENTS)
        Terrain.reset()
        State.terrain_pieces = {}
        State.husks = {}
        State.units = {}
        n_pieces = 0
        SetupEval.clear_cache()
    end)
    after_each(function()
        SetupEval.clear_cache()
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    describe("1. a terrain option's purpose", function()
        it("closing the wall: the lane to the husk grows for corner 1, corner 4 gains", function()
            -- both ends of the wall down; the option is its middle block, which closes it (measured with the zone
            -- seeded where the whole large base fits: corner 1's path 15.4" -> 20.9"; one end alone changes nothing)
            wall_ends()
            husk("h1", 0, 0)
            local AB = fresh_av()
            local txt = AB.terrain_purpose(carried("londriel", 4), 6, 6, 45)
            assert.is_string(txt)
            -- (fix round A5) the head is a change and reads as one
            assert.truthy(txt:find("^shifts corner 4 %+"), txt)
            assert.truthy(txt:find("over 1", 1, true), txt)
            assert.truthy(txt:find("h1 lane +", 1, true), txt)
            assert.truthy(txt:find('" for corner 1', 1, true), txt)
        end)

        it("tall terrain beside a husk on corner 1's side: cover for corner 1", function()
            husk("h1", 0, 0)
            local AB = fresh_av()
            local txt = AB.terrain_purpose(carried("londriel", 5), 3.5, 0.5, 0)
            assert.truthy(txt:find("cover beside husk h1 for corner 1", 1, true), txt)
            -- (the region is east of the husk: within 60 degrees of corner 3's direction too, never corner 4's)
            assert.falsy(txt:find("for corner 4", 1, true), txt)
        end)

        it("a piece whose regions resolve to none is not evaluated (never a false 'little effect')", function()
            -- (fix round A1) the mirror once read the carried piece with no texture: no regions, and every option
            -- said "little effect"; a piece with no texture variant and no tag is not judged, and says so
            husk("h1", 0, 0)
            local AB = fresh_av()
            local p = carried("londriel", 4)
            p.texture_url = "no such variant"
            local txt = AB.terrain_purpose(p, 6, 6, 45)
            assert.are.equal(AB.SETUP_NO_REGIONS, txt)
            -- a tag alone resolves the synthetic region: judged
            p.tag_kind = "tall"
            local tagged = AB.terrain_purpose(p, 6, 6, 45)
            assert.is_string(tagged)
            assert.are_not.equal(AB.SETUP_NO_REGIONS, tagged)
            -- and the same piece with its real texture is judged wherever it lies
            local far = AB.terrain_purpose(carried("londriel", 4), -13, 13, 0)
            assert.is_string(far)
            assert.are_not.equal(AB.SETUP_NO_REGIONS, far)
        end)

        it("the hypothetical entry is the one placement would register at that pose", function()
            local AB = fresh_av()
            local e = AB.hypo_terrain_entry(carried("londriel", 4), 6, 6, 45)
            local real = piece("londriel", 4, 6, 6, 45)
            assert.are.equal(#real.regions, #e.regions)
            for i, r in ipairs(real.regions) do
                assert.are.equal(r.kind, e.regions[i].kind)
                for j, v in ipairs(r.polygon) do
                    assert.is_true(math.abs(v[1] - e.regions[i].polygon[j][1]) < 1e-9)
                    assert.is_true(math.abs(v[2] - e.regions[i].polygon[j][2]) < 1e-9)
                end
            end
        end)
    end)

    describe("2. a husk option's purpose", function()
        it("behind the wall corner 4 reaches the centre first by path", function()
            piece("londriel", 4, 6, 6, 45)
            wall_ends()
            local AB = fresh_av()
            local txt = AB.husk_purpose(0, 0)
            assert.truthy(txt:find("corner 4 first by ", 1, true), txt)
            assert.truthy(txt:find("over 1", 1, true), txt)
            -- the other pair is symmetric about the wall's diagonal
            assert.truthy(txt:find("corners 2/3 even", 1, true), txt)
        end)

        it("names the cover beside the point", function()
            piece("londriel", 5, 3.5, 0.5, 0)
            local AB = fresh_av()
            local txt = AB.husk_purpose(0, 0)
            assert.truthy(txt:find("cover: corner 1", 1, true), txt)
        end)
    end)

    describe("3. the placement INFO", function()
        it("shows path distances for both base sizes and which corner the board favours", function()
            board_wall()
            local AB = fresh_av()
            local info = info_of(AB, nil)
            assert.truthy(info:find("favours corner 4", 1, true), info)
            assert.truthy(info:find("h1 %d+%.?%d*/%d+%.?%d*"), info)
            assert.truthy(info:find("first vs corner 1: h1", 1, true), info)
            assert.truthy(info:find("exit room ", 1, true), info)
            -- the DEPLOYMENT block the console shortens still starts as before and names corner 1
            assert.truthy(info:find("DEPLOYMENT: a zone is ", 1, true), info)
            assert.truthy(info:find(" corner 1 at (15,15)", 1, true), info)
        end)

        it("the legend says what is measured; a small base's path is never longer than a large one's", function()
            -- (fix round A3 / A4) paths start from a spot where the whole base lies in the zone; "hidden" is the
            -- straight line from the opposite table corner to the husk centre
            board_wall()
            local AB = fresh_av()
            local info = info_of(AB, nil)
            assert.truthy(info:find("from a spot wholly inside the zone", 1, true), info)
            assert.truthy(
                info:find("straight line from the opposite corner's table corner to the husk's centre", 1, true),
                info
            )
            assert.falsy(info:find("cannot see", 1, true), info)
            assert.falsy(info:find("from the zone edge", 1, true), info)
            local n = 0
            for c = 1, 4 do
                local line = AB.corner_line(c)
                for large, small in line:gmatch("h%d+ ([%d%.]+)/([%d%.]+)") do
                    n = n + 1
                    assert.is_true(tonumber(small) <= tonumber(large) + 0.05, line)
                end
            end
            assert.is_true(n >= 3, "precondition: paths read for both bases")
        end)

        it("a corner a large base cannot leave reads '-' for the large path", function()
            board_boxed()
            local AB = fresh_av()
            local line = AB.corner_line(1)
            assert.truthy(line:find("h1 -/", 1, true), line)
        end)
    end)

    describe("4. the bid and the corner choices read the corner value", function()
        it("setup bid, bid choice and zone choice", function()
            board_wall()
            local AB = fresh_av()
            local bid = info_of(AB, "setup_bid")
            assert.truthy(bid:find("AT STAKE: the winner picks the corner OR round-1 initiative", 1, true), bid)
            assert.truthy(bid:find("favours corner 4", 1, true), bid)
            assert.truthy(bid:find("race +", 1, true), bid)
            local choice = info_of(AB, "setup_bid_choice")
            assert.truthy(choice:find("favours corner 4", 1, true), choice)
            local zone = info_of(AB, "deployment_zone_choice")
            assert.truthy(zone:find("favours corner 4", 1, true), zone)
            local c4, c1 = AB.corner_line(4), AB.corner_line(1)
            assert.truthy(c4:find("^corner 4 at "), c4)
            assert.truthy(c4:find("value +", 1, true), c4)
            assert.truthy(c1:find("value -", 1, true), c1)
        end)
    end)

    describe("5. the hypothetical placement restores State", function()
        it("terrain and husk purposes leave State, the memos and the tables identical", function()
            board_wall()
            local tp0, hu0 = State.terrain_pieces, State.husks
            local before_tp, before_hu = ser(State.terrain_pieces), ser(State.husks)
            -- the open query memos of a bot query (Movement / Terrain) are set aside and handed back untouched
            local opened = Movement.query_memo_open()
            assert(opened, "precondition: no memo open")
            local tm = Terrain.query_memo_begin()
            local qm = Movement._query_memo
            assert(type(qm) == "table" and type(tm) == "table", "precondition: both memos open")
            local AB = fresh_av()
            local t1 = AB.terrain_purpose(carried("morrida", 4), -6, -6, 0)
            local t2 = AB.husk_purpose(-5, 5)
            assert.is_string(t1)
            assert.is_string(t2)
            assert.are.equal(tp0, State.terrain_pieces)
            assert.are.equal(hu0, State.husks)
            assert.are.equal(before_tp, ser(State.terrain_pieces))
            assert.are.equal(before_hu, ser(State.husks))
            assert.are.equal(qm, Movement._query_memo)
            assert.are.equal(tm, Terrain._q_memo)
            Movement.query_memo_close()
            Terrain.query_memo_end()
            -- the evaluator's cache holds no field of the hypothetical board
            local sig = SetupEval.board_signature()
            assert.are.equal(sig, SetupEval.board_signature())
            assert.is_nil(SetupEval.board_signature():find("~", 1, true))
        end)

        it("an error inside the hypothetical restores State too", function()
            board_wall()
            local tp0, hu0 = State.terrain_pieces, State.husks
            local before = ser(State.terrain_pieces) .. ser(State.husks)
            local AB = fresh_av()
            -- the board as it stands is measured first (memoised), so the error is raised INSIDE the hypothetical
            assert.is_table(AB.setup_base())
            local real, calls = SetupEval.husk_race, 0
            SetupEval.husk_race = function()
                calls = calls + 1
                error("boom")
            end
            local ok1, t1 = pcall(AB.terrain_purpose, carried("morrida", 4), -6, -6, 0)
            local ok2, t2 = pcall(AB.husk_purpose, -5, 5)
            SetupEval.husk_race = real
            assert.is_true(calls >= 2, "the hypothetical ran")
            assert.is_true(ok1, tostring(t1))
            assert.is_true(ok2, tostring(t2))
            assert.are.equal(tp0, State.terrain_pieces)
            assert.are.equal(hu0, State.husks)
            assert.are.equal(before, ser(State.terrain_pieces) .. ser(State.husks))
        end)
    end)

    describe("6. hidden information", function()
        it("the enemy's hand and deck order appear nowhere in the setup texts", function()
            board_wall()
            local secret_hand, secret_deck = "Thrice Murdered", "Somber Surrender"
            assert(CARD_DB[secret_hand] and CARD_DB[secret_deck], "fixture drift")
            State.players.player2.hand = { secret_hand, secret_hand }
            State.players.player2.deck = { secret_deck }
            State.players.player1.hand = { "Knight of Astaris" }
            local AB = fresh_av()
            local all = {
                info_of(AB, nil),
                info_of(AB, "setup_bid"),
                info_of(AB, "setup_bid_choice"),
                info_of(AB, "deployment_zone_choice"),
                AB.terrain_purpose(carried("morrida", 4), -6, -6, 0),
                AB.husk_purpose(-5, 5),
            }
            local s = table.concat(all, " || ")
            assert.falsy(s:find(secret_hand, 1, true), "the enemy's hand is never named")
            assert.falsy(s:find(secret_deck, 1, true), "the enemy's deck is never named")
            assert.truthy(s:find("Knight of Astaris", 1, true), "precondition: the seat's own bid facts are shown")
        end)
    end)

    describe("8. fix round: built inside TTS, no point is judged (A2)", function()
        it("no hypothetical runs, no piece is read, and every point says why", function()
            local seen, faults = {}, {}
            local function check(item)
                local AB = fresh_av(item.pk)
                local calls = 0
                local real_hypo, real_piece = AB.setup_hypo, AB.setup_piece
                AB.setup_purposes_here = function()
                    return false
                end
                AB.setup_hypo = function(...)
                    calls = calls + 1
                    return real_hypo(...)
                end
                AB.setup_piece = function(...)
                    calls = calls + 100
                    return real_piece(...)
                end
                local ok, opts = pcall(AB.options, item)
                if not ok then
                    faults[#faults + 1] = tostring(opts)
                    return nil
                end
                local pts, said = 0, 0
                for _, o in ipairs(opts) do
                    local l = tostring(o.label)
                    if l:find("^terrain at ") or l:find("^husk at ") then
                        pts = pts + 1
                        if tostring(o.text or ""):find(AB.SETUP_NOT_IN_TTS, 1, true) then
                            said = said + 1
                        end
                    end
                end
                return { pts = pts, said = said, calls = calls }
            end
            local okg, res = pcall(Game.play_one, {
                seed = 3,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                max_rounds = 1,
                deadline_s = 120,
                freeze = function()
                    if seen.husk then
                        return true
                    end
                    local it = Bot.next_item()
                    if not (it and it.kind == "placement") then
                        return false
                    end
                    if it.stage == "husks" and #husks_now() >= 1 then
                        seen.husk = check(it) or {}
                    elseif it.stage ~= "husks" and #(State.terrain_pieces or {}) == 2 and not seen.terrain then
                        seen.terrain = check(it) or {}
                    end
                    return false
                end,
            })
            assert(okg, res)
            assert.are.same({}, faults)
            for _, k in ipairs({ "terrain", "husk" }) do
                assert.truthy(seen[k], "precondition: the game reached a " .. k .. " placement turn")
                assert.is_true((seen[k].pts or 0) >= 4, k .. ": " .. tostring(seen[k].pts))
                assert.are.equal(seen[k].pts, seen[k].said)
                assert.are.equal(0, seen[k].calls, k .. ": no hypothetical, no piece read")
            end
        end)

        it("the gate reads the host: no `os` (TTS) is false, the harness / mirror / busted true", function()
            local AB = fresh_av()
            assert.is_true(AB.setup_purposes_here())
            local os0 = rawget(_G, "os")
            rawset(_G, "os", nil)
            local ok, v = pcall(AB.setup_purposes_here)
            rawset(_G, "os", os0)
            assert.is_true(ok)
            assert.is_false(v)
        end)
    end)

    describe("9. fix round: AB.toward never ends farther by path than it started (A6)", function()
        -- A unit at (0, 0) heading for (10, 0). The shortest route runs along z = 0, all of it Hazardous; the dry
        -- route bends to z = -6 first. `back` is the path length still to go from the dry route's point (0, -6).
        local function run(back)
            local AB = fresh_av()
            State.units.mv = { id = "mv", owner = "player1", position = { 0, 1, 0 }, stats = { spd = 6 }, health = 3 }
            State.terrain_pieces = { { guid = "hz", regions = {}, skills = {} } }
            local saved = {
                { Movement, "to_inches" },
                { Movement, "is_flying" },
                { Combat, "effective_stat" },
                { Bot, "hazard_cost" },
                { Terrain, "_has_skill" },
                { Terrain, "base_path_enters_terrain" },
            }
            for _, s in ipairs(saved) do
                s[3] = s[1][s[2]]
            end
            Movement.to_inches = function(d)
                return d
            end
            Movement.is_flying = function()
                return false
            end
            Combat.effective_stat = function(_, name)
                return name == "spd" and 6 or nil
            end
            Bot.hazard_cost = function(_, _, _, dest)
                return (math.abs(dest[3]) < 1e-9) and 1 or 0, nil, 0
            end
            Terrain._has_skill = function(_, s)
                return s == "Hazardous"
            end
            Terrain.base_path_enters_terrain = function()
                return false
            end
            AB.vm = function()
                return { valid = true, path = {} }
            end
            AB.own_blockers = function()
                return nil
            end
            AB.toward_straight = function()
                return { error = "straight not used" }
            end
            AB.route = function(_, tx, tz, _, opts)
                local p = State.units.mv.position
                local x, z = p[1], p[3]
                if opts and opts.dry then
                    return { len = 16, pts = { { x, z }, { x, z - 6 }, { tx, z - 6 } }, x = tx, z = z - 6 }
                end
                if math.abs(x) < 1e-9 and math.abs(z) < 1e-9 then
                    return { len = 10, pts = { { x, z }, { tx, tz } }, x = tx, z = tz }
                end
                return { len = back, pts = { { x, z }, { tx, tz } }, x = tx, z = tz }
            end
            local ok, res = pcall(AB.toward, "mv", 10, 0)
            for _, s in ipairs(saved) do
                s[1][s[2]] = s[3]
            end
            State.units.mv = nil
            assert(ok, tostring(res))
            return res
        end

        it("a dry point that leaves farther than the start is not taken: the Hazardous point is", function()
            local res = run(22)
            assert.are.equal(6, res.x)
            assert.are.equal(0, res.z)
            assert.are.equal(1, res.hazard)
        end)

        it("a dry point that does get nearer is taken", function()
            local res = run(9)
            assert.are.equal(0, res.x)
            assert.are.equal(-6, res.z)
            assert.is_nil(res.hazard)
        end)
    end)

    describe("10. fix round: the snapshot's facts carry a terrain piece's image and tag (A1)", function()
        it("terrain only; the mirror's fact object answers getCustomObject().image and hasTag from them", function()
            if not rawget(_G, "AgentSnapshot") then
                require("agent_snapshot")
            end
            assert(AgentSnapshot and AgentSnapshot.world_facts, "precondition: the snapshot module is loaded")
            local function obj(guid, name, image, tag)
                return {
                    getGUID = function()
                        return guid
                    end,
                    getName = function()
                        return name
                    end,
                    getPosition = function()
                        return { x = 1, y = 1, z = 2 }
                    end,
                    getRotation = function()
                        return { x = 0, y = 90, z = 0 }
                    end,
                    getCustomObject = function()
                        return { image = image }
                    end,
                    hasTag = function(t)
                        return t == tag
                    end,
                }
            end
            local objs = {
                obj("tp1", "Some Piece", "http://img/piece.png", "tall_obstacle"),
                obj("tp2", "Other Piece", "http://img/other.png", "short_obstacle"),
                obj("hk1", "Husk", "http://img/husk.png", "tall_obstacle"),
            }
            State.terrain_trays = { player2 = { a = { guid = "tp1" } } }
            State.terrain_pieces = { { guid = "tp2" } }
            local ga, gg = rawget(_G, "getAllObjects"), rawget(_G, "getObjectFromGUID")
            rawset(_G, "getAllObjects", function()
                return objs
            end)
            rawset(_G, "getObjectFromGUID", function(g)
                for _, o in ipairs(objs) do
                    if o.getGUID() == g then
                        return o
                    end
                end
            end)
            local ok, facts = pcall(AgentSnapshot.world_facts, "player2")
            rawset(_G, "getAllObjects", ga)
            rawset(_G, "getObjectFromGUID", gg)
            assert(ok, tostring(facts))
            local by = {}
            for _, f in ipairs(facts) do
                by[f[1]] = f
            end
            assert.are.equal("http://img/piece.png", by.tp1[33])
            assert.are.equal("tall", by.tp1[34])
            assert.are.equal("http://img/other.png", by.tp2[33])
            assert.are.equal("short", by.tp2[34])
            -- (not a terrain piece: nothing more shipped)
            assert.is_false(by.hk1[33])
            assert.is_false(by.hk1[34])
            local mirror0 = rawget(_G, "Mirror")
            local okm, M = pcall(dofile, "scripts/agent_bridge/mirror_host.lua")
            rawset(_G, "Mirror", mirror0)
            assert(okm, tostring(M))
            local o1, o2, oh = M.fact_object(by.tp1), M.fact_object(by.tp2), M.fact_object(by.hk1)
            assert.are.equal("http://img/piece.png", o1.getCustomObject().image)
            assert.is_true(o1.hasTag("tall_obstacle"))
            assert.is_false(o1.hasTag("short_obstacle"))
            assert.is_true(o2.hasTag("short_obstacle"))
            assert.is_false(o2.hasTag("tall_obstacle"))
            assert.is_nil(oh.getCustomObject().image)
            assert.is_false(oh.hasTag("tall_obstacle"))
        end)
    end)

    describe("7. a real setup", function()
        it("seed 3: every offered terrain and husk point carries its purpose; State is unchanged", function()
            local seen, faults = {}, {}
            local function check(item)
                local AB = fresh_av(item.pk)
                local n_tp, tp0, hu0 = #State.terrain_pieces, State.terrain_pieces, State.husks
                local before = ser(State.terrain_pieces) .. ser(State.husks)
                local ok, opts = pcall(AB.options, item)
                if not ok then
                    faults[#faults + 1] = tostring(opts)
                    return nil
                end
                if State.terrain_pieces ~= tp0 or State.husks ~= hu0 or #State.terrain_pieces ~= n_tp then
                    faults[#faults + 1] = "State tables changed"
                end
                if ser(State.terrain_pieces) .. ser(State.husks) ~= before then
                    faults[#faults + 1] = "State content changed"
                end
                local pts, with, capped = 0, 0, 0
                for _, o in ipairs(opts) do
                    local l = tostring(o.label)
                    if l:find("^terrain at ") or l:find("^husk at ") then
                        pts = pts + 1
                        if tostring(o.text or ""):find("corner", 1, true) then
                            with = with + 1
                        elseif tostring(o.text or ""):find("^not evaluated") then
                            capped = capped + 1
                        else
                            faults[#faults + 1] = "no purpose: " .. l .. " " .. tostring(o.text)
                        end
                    end
                end
                return { pts = pts, with = with, capped = capped }
            end
            local okg, res = pcall(Game.play_one, {
                seed = 3,
                p1 = { seeker = "sigrith", level = "hard" },
                p2 = { seeker = "thundersteps", level = "hard" },
                max_rounds = 1,
                deadline_s = 120,
                freeze = function()
                    if seen.husk then
                        return true
                    end
                    local it = Bot.next_item()
                    if not (it and it.kind == "placement") then
                        return false
                    end
                    if it.stage == "husks" and #husks_now() >= 1 then
                        seen.husk = check(it) or {}
                    elseif it.stage ~= "husks" and #(State.terrain_pieces or {}) == 2 and not seen.terrain then
                        seen.terrain = check(it) or {}
                    end
                    return false
                end,
            })
            assert(okg, res)
            assert.are.same({}, faults)
            for _, k in ipairs({ "terrain", "husk" }) do
                assert.truthy(seen[k], "precondition: the game reached a " .. k .. " placement turn")
                assert.is_true((seen[k].pts or 0) >= 4, k .. ": " .. tostring(seen[k].pts))
                -- each point up to the cap is judged; the rest say they were not
                assert.are.equal(math.min(seen[k].pts, 11), seen[k].with)
                assert.are.equal(seen[k].pts - seen[k].with, seen[k].capped)
            end
        end)
    end)
end)
