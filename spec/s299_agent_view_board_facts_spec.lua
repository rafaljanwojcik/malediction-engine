-- S299: board facts at the decision (the plan rework's "facts at the decision"): the setup plan is written before the
-- board exists, so each later setup step is given what the board says at that step, computed from live geometry by
-- the engine's own path reach (lua/setup_eval.lua reach fields; AB.route from a deploy point), never an order:
--
--   1. a placement prompt (terrain or husk): per placed husk the path inches from each corner's zone, a lane terrain
--      lengthens marked "+", and which corners each deck's fastest unit reaches claim range from in round 1;
--   2. the setup bid / bid choice / corner choice: per corner, the husks each side's fastest and typical unit reaches
--      claim range of in round 1 (the enemy from the opposite corner);
--   3. deploy_select: per unit in hand the husks it reaches claim range of in round 1 from the seat's zone;
--      deploy_place:
--      per staged unit the husks it reaches from the best legal deploy point, and that point;
--   4. each block is short; with no husk on the board nothing is printed.
--
-- Real terrain (the shipped pieces' captured footprints, scripts/bot_match/terrain_fixture.lua, as s192's boards) and
-- real decks (scripts/bot_match/seeker_decks.lua through Game.resolve_deck, CARD_DB stats): Thundersteps (fastest
-- unit Tarok Beast, SPD 10) against Griza (fastest SPD 6, Revalis Penitent SPD 4).

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local FIX = dofile("scripts/bot_match/terrain_fixture.lua")
local PRISTINE_EVENTS = Events.snapshot()

local FAST = "Tarok Beast" -- Thundersteps, SPD 10
local SLOW = "Revalis Penitent" -- Griza, SPD 4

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
end

local function husk(id, x, z)
    State.husks[id] = { position = { x, 1.05, z }, active = true }
end

-- board 1: open ground, three husks
local function board_open()
    husk("h1", 0, 0)
    husk("h2", 8, -3)
    husk("h3", -6, 9)
    -- near corner 4: the enemy (corner 4 when you take 1) reaches it, from corner 1 nobody does
    husk("h4", -9, -9)
end

-- board 2: s192's closed wall between corner 1 and the husk at the centre (corner 1's lane bends round it)
local function board_wall()
    piece("londriel", 4, 6, 6, 45)
    piece("morrida", 4, 3.2, 8.8, 45)
    piece("polinore", 4, 8.8, 3.2, 45)
    husk("h1", 0, 0)
end

---Seat `pk` plays seeker box `key`: its deck (and, unless `custom`, its public standard list) and its Seeker.
local function seat(pk, key, custom)
    local d = Game.resolve_deck(key)
    local p = State.players[pk]
    p.deck = {}
    for i, c in ipairs(d.deck) do
        p.deck[i] = c
    end
    p.standard_list = nil
    if not custom then
        p.standard_list = {}
        for i, c in ipairs(d.deck) do
            p.standard_list[i] = c
        end
    end
    p.hand = {}
    p.seeker_card = d.seeker
end

---The spec's own reading of a deck: the SPD of every unit card in it (each copy) and its Seeker, the fastest and the
---lower median.
local function speeds_of(key)
    local d = Game.resolve_deck(key)
    local s = {}
    for _, c in ipairs(d.deck) do
        local cd = CARD_DB[c]
        local v = cd and cd.card_type == "unit" and cd.stats and tonumber(cd.stats.speed)
        if v and v > 0 then
            s[#s + 1] = v
        end
    end
    s[#s + 1] = tonumber(CARD_DB[d.seeker].stats.speed)
    table.sort(s)
    return s[#s], s[math.floor((#s + 1) / 2)]
end

---Husks whose small-base path from corner c's zone, less the claim range, is within two moves of `spd`.
local function claims_from(c, spd)
    local out = {}
    for _, r in ipairs(SetupEval.husk_race({ radius = SetupEval.SMALL_BASE })) do
        local d = r.dist[c]
        if d and d - Config.HUSK_CLAIM_RANGE <= 2 * spd + 1e-9 then
            out[#out + 1] = r.id
        end
    end
    return out
end

local function straight(c, hx, hz)
    local cc = Config.DEPLOYMENT_CORNERS[c]
    return math.sqrt((cc[1] - hx) ^ 2 + (cc[3] - hz) ^ 2) - Config.DEPLOYMENT_ZONE_RADIUS - Placement.HUSK_BASE_RADIUS
end

local function fresh_av(me)
    dofile(os.getenv("S299_VIEW") or "lua/agent_view.lua")
    AgentView.C.me = me or "player1"
    -- S320 (triage8 M6): a Clumsy unit is no claimer now, and every SPD 10 card (Tarok Beast, Bloodfeast Raptor) is
    -- Clumsy: these tests are about the reach fields and routes, so FAST is read as a claimer here
    AgentView.card_clumsy = function()
        return false
    end
    return AgentView
end

local function info_of(AB, ty, item)
    local d = ty and { type = ty, player_key = "player1", context = {} } or nil
    item = item or (d and { pk = "player1", kind = "decision", decision = d })
    return tostring(AB.prompt_info(item, d, {}, {}))
end

local function husk_item()
    return { pk = "player1", kind = "placement", stage = "husks" }
end

---The block that starts with `head` inside `txt` (up to the next ". " + capital block head or the end).
local function block(txt, head)
    local i = txt:find(head, 1, true)
    if not i then
        return nil
    end
    return txt:sub(i)
end

describe("S299: board facts at the decision", function()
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
        seat("player1", "thundersteps")
        seat("player2", "griza")
    end)
    after_each(function()
        SetupEval.clear_cache()
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    describe("4. nothing to say: nothing printed", function()
        it("no husk on the board: no placement block, no bid block, no deploy block", function()
            piece("londriel", 4, 6, 6, 45)
            local AB = fresh_av()
            assert.is_nil(AB.husk_lanes_line("player1"))
            assert.is_nil(AB.corner_claims_line("player1"))
            local txt = info_of(AB, nil, husk_item())
            assert.falsy(txt:find("BOARD SO FAR", 1, true), txt)
            assert.falsy(txt:find("ROUND-1 CLAIM", 1, true), txt)
            local bid = info_of(AB, "setup_bid")
            assert.falsy(bid:find("ROUND-1 CLAIM", 1, true), bid)
            -- the bid facts are still there
            assert.truthy(bid:find("BID FACTS: ", 1, true), bid)
        end)

        it("a seat whose units have no speed (no unit cards, no Seeker) gets no claim counts", function()
            board_open()
            for _, pk in ipairs({ "player1", "player2" }) do
                State.players[pk].deck = { "Healing Light" }
                State.players[pk].standard_list = { "Healing Light" }
                State.players[pk].seeker_card = nil
            end
            local AB = fresh_av()
            assert.is_nil(AB.corner_claims_line("player1"))
            local lane = AB.husk_lanes_line("player1")
            -- the lanes are still known; the speed clause is not
            assert.truthy(lane and lane:find("BOARD SO FAR", 1, true), lane)
            assert.falsy(lane:find("fastest", 1, true), lane)
        end)
    end)

    describe("1. placement: the board so far", function()
        it(
            "open board: each husk's path from corners 1/2/3/4, no bent lane, the fastest units' round-1 corners",
            function()
                board_open()
                local AB = fresh_av()
                local txt = info_of(AB, nil, husk_item())
                local b = block(txt, "BOARD SO FAR")
                assert.is_string(b, txt)
                local line = AB.husk_lanes_line("player1")
                assert.truthy(#line <= 350, #line .. ": " .. line)
                for _, r in ipairs(SetupEval.husk_race({ radius = SetupEval.SMALL_BASE })) do
                    local want =
                        string.format("%s %.0f/%.0f/%.0f/%.0f", r.id, r.dist[1], r.dist[2], r.dist[3], r.dist[4])
                    assert.truthy(line:find(want, 1, true), want .. " in " .. line)
                    -- open ground: every lane within 10% of the straight line (the lattice's own error)
                    for c = 1, 4 do
                        local s = straight(c, r.pos.x, r.pos.z)
                        assert.truthy(r.dist[c] - s <= math.max(1.5, 0.1 * s), "fixture: open lane " .. r.id .. c)
                    end
                end
                -- (the rows, after the head's own "+ = ..." key)
                local rows = line:match("no path%): (.-); in claim")
                assert.is_string(rows, line)
                assert.falsy(rows:find("+", 1, true), rows)
                -- the fastest units: Thundersteps SPD 10 (yours), Griza SPD 6 (the enemy's)
                local fy, _ = speeds_of("thundersteps")
                local fe, _ = speeds_of("griza")
                assert.are.equal(10, fy)
                assert.are.equal(6, fe)
                assert.truthy(line:find("your fastest (SPD 10)", 1, true), line)
                assert.truthy(line:find("enemy's fastest (SPD 6)", 1, true), line)
                -- per husk, the corners the spec reads from the reach fields itself
                for _, spec in ipairs({
                    { who = "your fastest (SPD 10)", spd = 10 },
                    { who = "enemy's fastest (SPD 6)", spd = 6 },
                }) do
                    local seg = line:sub((line:find(spec.who, 1, true)))
                    seg = seg:match("^[^;]*")
                    for _, id in ipairs({ "h1", "h2", "h3" }) do
                        local cs = {}
                        for c = 1, 4 do
                            for _, hid in ipairs(claims_from(c, spec.spd)) do
                                if hid == id then
                                    cs[#cs + 1] = tostring(c)
                                end
                            end
                        end
                        if #cs > 0 then
                            local want = id .. " from " .. table.concat(cs, ",")
                            assert.truthy(seg:find(want, 1, true), want .. " in " .. seg)
                        else
                            assert.falsy(seg:find(id .. " from", 1, true), id .. " not in " .. seg)
                        end
                    end
                end
            end
        )

        it("the closed wall: corner 1's lane to the centre husk is marked bent, corner 4's is not", function()
            board_wall()
            local AB = fresh_av()
            local line = AB.husk_lanes_line("player1")
            assert.is_string(line)
            local r = SetupEval.husk_race({ radius = SetupEval.SMALL_BASE })[1]
            -- fixture: the wall lengthens corner 1's lane well past the straight line, not corner 4's
            assert.truthy(r.dist[1] - straight(1, 0, 0) > 3, "fixture: wall bends corner 1")
            assert.truthy(r.dist[4] - straight(4, 0, 0) < 1.5, "fixture: corner 4 open")
            local want = string.format("h1 %.0f+/%.0f/%.0f/%.0f", r.dist[1], r.dist[2], r.dist[3], r.dist[4])
            assert.truthy(line:find(want, 1, true), want .. " in " .. line)
        end)

        it("a terrain placement prompt with husks already down carries the same block", function()
            board_open()
            local AB = fresh_av()
            local txt = info_of(AB, nil, { pk = "player1", kind = "placement", stage = "terrain_1" })
            assert.truthy(txt:find(AB.husk_lanes_line("player1"), 1, true), txt)
        end)
    end)

    describe("2. the bid and the corner choice: round-1 claim counts per corner", function()
        local function counts(line, c)
            local seg = line:match("corner " .. c .. ": ([^;]*)")
            assert(seg, "no corner " .. c .. " in " .. tostring(line))
            local y1, y2 = seg:match("you (%d+)/(%d+)")
            local e1, e2, oc = seg:match("enemy (%d+)/(%d+) from corner (%d)")
            return tonumber(y1), tonumber(y2), tonumber(e1), tonumber(e2), tonumber(oc)
        end

        local function check(line, mine, theirs)
            local fy, ty = speeds_of(mine)
            local fe, te = speeds_of(theirs)
            assert.truthy(line:find(string.format("yours SPD %d fastest / %d typical", fy, ty), 1, true), line)
            assert.truthy(line:find(string.format("enemy's %d / %d", fe, te), 1, true), line)
            for c = 1, 4 do
                local o = SetupEval.opposite(c)
                local y1, y2, e1, e2, oc = counts(line, c)
                assert.are.equal(#claims_from(c, fy), y1, "corner " .. c .. " yours fastest: " .. line)
                assert.are.equal(#claims_from(c, ty), y2, "corner " .. c .. " yours typical: " .. line)
                assert.are.equal(#claims_from(o, fe), e1, "corner " .. c .. " enemy fastest: " .. line)
                assert.are.equal(#claims_from(o, te), e2, "corner " .. c .. " enemy typical: " .. line)
                assert.are.equal(o, oc)
            end
            assert.truthy(#line <= 350, #line .. ": " .. line)
        end

        it("open board, Thundersteps against Griza: each corner's counts read from the reach fields", function()
            board_open()
            local AB = fresh_av()
            local line = AB.corner_claims_line("player1")
            assert.is_string(line)
            check(line, "thundersteps", "griza")
            -- the counts are not one number for every corner (corner 3 is near h2, corner 2 near h3)
            local y = {}
            for c = 1, 4 do
                local _, _, e1 = counts(line, c)
                y[#y + 1] = e1
            end
            assert.are_not.same({ y[1], y[1], y[1], y[1] }, y, line)
            -- inside the bid prompt, after BID FACTS (added to it, not a second BID FACTS)
            local bid = info_of(AB, "setup_bid")
            local i, j = bid:find("BID FACTS: ", 1, true), bid:find(line, 1, true)
            assert.truthy(i and j and j > i, bid)
            local _, n = bid:gsub("BID FACTS: ", "")
            assert.are.equal(1, n)
            -- the bid choice and the corner choice carry it too
            assert.truthy(info_of(AB, "setup_bid_choice"):find(line, 1, true))
            assert.truthy(info_of(AB, "deployment_zone_choice"):find(line, 1, true))
        end)

        it("the seats swapped (Griza against Thundersteps): the counts follow the decks", function()
            board_open()
            seat("player1", "griza")
            seat("player2", "thundersteps")
            local AB = fresh_av()
            local line = AB.corner_claims_line("player1")
            check(line, "griza", "thundersteps")
            local AB2 = fresh_av()
            seat("player1", "thundersteps")
            seat("player2", "griza")
            assert.are_not.equal(line, AB2.corner_claims_line("player1"))
        end)

        it("the walled board: a SPD 8 deck loses the centre husk from corner 1 only", function()
            -- Sigrith's fastest unit is SPD 8 (16" + claim range): the centre husk is ~15" by path from every open
            -- corner, ~20" from corner 1 round the wall
            seat("player1", "sigrith")
            assert.are.equal(8, (speeds_of("sigrith")))
            board_wall()
            local AB = fresh_av()
            local line = AB.corner_claims_line("player1")
            check(line, "sigrith", "griza")
            assert.are.equal(0, (counts(line, 1)), line)
            assert.are.equal(1, (counts(line, 4)), line)
            -- the same deck on the open board: corner 1 reaches it
            SetupEval.clear_cache()
            Terrain.reset()
            State.terrain_pieces = {}
            local AB2 = fresh_av()
            local open = AB2.corner_claims_line("player1")
            assert.are.equal(1, (counts(open, 1)), open)
        end)

        it("an enemy with a custom deck: its Seeker's SPD only, and said so", function()
            board_open()
            seat("player2", "griza", true)
            local AB = fresh_av()
            local line = AB.corner_claims_line("player1")
            local sk = tonumber(CARD_DB[State.players.player2.seeker_card].stats.speed)
            assert.truthy(line:find(string.format("enemy's Seeker SPD %d (its list is hidden)", sk), 1, true), line)
            for c = 1, 4 do
                local o = SetupEval.opposite(c)
                local seg = line:match("corner " .. c .. ": ([^;]*)")
                local e1 = tonumber(seg:match("enemy (%d+) from corner"))
                assert.are.equal(#claims_from(o, sk), e1, line)
            end
        end)
    end)

    describe("3. deployment: per unit, the husks it reaches in round 1", function()
        local function deploy_setup(AB, cards)
            State.deployment_zone = { player1 = 1, player2 = 4 }
            State.current_phase = "deploy"
            State.round = 1
            State.deploy_state = { staged = { player1 = {}, player2 = {} } }
            for _, c in ipairs(cards) do
                table.insert(State.deploy_state.staged.player1, { card_name = c })
            end
            local opts = {}
            for idx, c in ipairs(cards) do
                for _, q in ipairs(AB.zone_points("player1", idx, 4)) do
                    opts[#opts + 1] = { kind = "place", card = c, staged_idx = idx, x = q[1], z = q[2] }
                end
            end
            return opts
        end

        it("deploy_place, open board: Tarok Beast reaches husks from a legal point, Revalis Penitent none", function()
            board_open()
            local AB = fresh_av()
            local opts = deploy_setup(AB, { FAST, SLOW })
            local calls, slow_calls = 0, 0
            local route0 = AB.route
            AB.route = function(uid, ...)
                calls = calls + 1
                if State.units[uid] and State.units[uid].card_name == SLOW then
                    slow_calls = slow_calls + 1
                end
                return route0(uid, ...)
            end
            local line = AB.deploy_place_claims("player1", opts)
            assert.is_string(line)
            assert.truthy(#line <= 350, #line .. ": " .. line)
            assert.is_nil(State.units.__ab_claim_probe, "the probe base is taken off")
            local fast = line:match(FAST .. " %(SPD 10%): ([^;]*)")
            assert.is_string(fast, line)
            local slow = line:match(SLOW .. " %(SPD 4%): ([^;]*)")
            assert.is_string(slow, line)
            assert.are.equal("none", slow)
            -- every husk the fast unit is said to reach: from a point the deploy door takes, and the straight line
            -- from that point (a lower bound of any path) within its two moves plus the claim range
            local n = 0
            for id, px, pz, len in fast:gmatch('(h%d) from %(([%-%d%.]+),([%-%d%.]+)%) ([%d%.]+)"') do
                n = n + 1
                px, pz, len = tonumber(px), tonumber(pz), tonumber(len)
                assert.is_true(AB.place_ok("player1", 1, { px, 1.1, pz }), "legal point " .. px .. "," .. pz)
                local h = State.husks[id].position
                local r = AB.place_radius({ card_name = FAST })
                local rim = math.sqrt((px - h[1]) ^ 2 + (pz - h[3]) ^ 2) - r - Placement.HUSK_BASE_RADIUS
                assert.truthy(rim - Config.HUSK_CLAIM_RANGE <= 20 + 0.1, id .. " straight " .. rim)
                assert.truthy(len <= 20.05 and len + 0.1 >= rim - Config.HUSK_CLAIM_RANGE, id .. " len " .. len)
            end
            -- from corner 1's zone all three husks are within 20" + claim range by straight line
            assert.are.equal(3, n, line)
            -- the slow unit: no husk within 8" + claim range of its best zone point even by straight line, so no
            -- route is searched for it (straight is a lower bound): the routes are the fast unit's only
            local c1 = calls
            assert.are.equal(0, slow_calls, "no route for a unit no straight line lets reach")
            assert.truthy(c1 >= 3, "routes searched: " .. c1)
            -- kept per board: asked again, no new route
            assert.are.equal(line, AB.deploy_place_claims("player1", opts))
            assert.are.equal(c1, calls)
        end)

        it("deploy_place, walled board: the bent lane decides it, by the route planner", function()
            board_wall()
            local AB = fresh_av()
            local opts = deploy_setup(AB, { FAST })
            local seen = {}
            local route0 = AB.route
            AB.route = function(uid, tx, tz, stop, o)
                local res, why = route0(uid, tx, tz, stop, o)
                seen[#seen + 1] = res and res.len or false
                return res, why
            end
            local line = AB.deploy_place_claims("player1", opts)
            assert.truthy(#seen > 0, "the route planner was asked")
            local fast = line and line:match(FAST .. " %(SPD 10%): ([^;]*)")
            assert.is_string(fast, tostring(line))
            local len = tonumber(fast:match('h1 from %([%-%d%.]+,[%-%d%.]+%) ([%d%.]+)"'))
            if len then
                -- a route found: it is longer than the straight line from corner 1's best point (it bends round)
                -- (the straight line from the zone point nearest the husk to touching it: the corner distance less the
                -- zone radius and the husk's radius, whatever the base)
                local s = straight(1, 0, 0)
                assert.truthy(len > s - Config.HUSK_CLAIM_RANGE + 2, "bent: " .. len .. " vs " .. s)
            else
                assert.are.equal("none", fast)
            end
        end)

        it("deploy_select: per unit in hand, the husks it reaches from the zone (fast: some, slow: none)", function()
            board_open()
            local AB = fresh_av()
            State.deployment_zone = { player1 = 1, player2 = 4 }
            State.current_phase = "deploy"
            State.round = 1
            State.players.player1.hand = { FAST, SLOW, "Healing Light" }
            local line = AB.deploy_select_claims("player1")
            assert.is_string(line)
            assert.truthy(#line <= 350, #line .. ": " .. line)
            local fast = line:match(FAST .. " %(SPD 10%): ([^;]*)")
            local slow = line:match(SLOW .. " %(SPD 4%): ([^;]*)")
            assert.is_string(fast, line)
            assert.are.equal("none", slow)
            assert.falsy(line:find("Healing Light", 1, true), line)
            -- the fast unit's list: corner 1's husks within 20" + claim range by path, from the spec's own field read
            local r = AB.place_radius({ card_name = FAST })
            local R = (r < 0.8) and SetupEval.SMALL_BASE or SetupEval.LARGE_BASE
            for _, row in ipairs(SetupEval.husk_race({ radius = R })) do
                local yes = row.dist[1] and row.dist[1] - Config.HUSK_CLAIM_RANGE <= 20
                if yes then
                    assert.truthy(fast:find(row.id, 1, true), row.id .. " in " .. fast)
                else
                    assert.falsy(fast:find(row.id, 1, true), row.id .. " not in " .. fast)
                end
            end
            -- the Seeker is listed too (it deploys in round 1)
            assert.truthy(line:find(State.players.player1.seeker_card, 1, true), line)
        end)

        it("no husk: nothing at deploy", function()
            local AB = fresh_av()
            local opts = deploy_setup(AB, { FAST })
            assert.is_nil(AB.deploy_place_claims("player1", opts))
            State.players.player1.hand = { FAST }
            assert.is_nil(AB.deploy_select_claims("player1"))
        end)
    end)
end)
