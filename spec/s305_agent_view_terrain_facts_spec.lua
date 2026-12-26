-- S305 (fix round D, verdict M10): board facts at TERRAIN placement. The setup plan is written before the board
-- exists, and terrain is placed before any husk, so the husk-based blocks of S299 (AB.husk_lanes_line) print nothing
-- at any terrain turn a game reaches. At terrain placement the known things are the corners and their zones, the
-- pieces placed so far, the piece being placed, and both decks' speeds and ranged reach. The terrain prompt gets:
--
--   1. the lanes between opposite zones across the centre (zone edge to zone edge): the straight charge line open or
--      blocked by which piece (the swept small base against tall and short regions, Movement's charge rule), shots
--      cut (tall: line of effect) or screened (Obscuring) by which piece, and the small-base path ("(bent)" when
--      terrain bends it past the straight line by the S299 rule);
--   2. what the piece being placed does by its real region kinds and skills (tall: moves and line of effect; short:
--      moves only), read from the card data, never assumed;
--   3. both decks' fastest / typical SPD and longest printed RNG;
--   4. at most about 350 characters; nothing when nothing can be computed; not at the husk, bid or deploy prompts;
--   5. a REAL game's stage order (terrain, husks, the setup bid, the corner, deployment): which block prints at each.
--
-- Real terrain (the shipped pieces' captured footprints, scripts/bot_match/terrain_fixture.lua, registered with the
-- card's own skills) and real decks (scripts/bot_match/seeker_decks.lua, CARD_DB stats): Thundersteps (fast: Tarok
-- Beast SPD 10) against Griza (slow: fastest SPD 6).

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
---A real piece on the board, with its card's own skills (Terrain.register_terrain reads them when none are given).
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
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

-- s192 / s299's wall across corner 1's diagonal (Starcast Halls: tall regions only)
local function board_wall()
    piece("londriel", 4, 6, 6, 45)
    piece("morrida", 4, 3.2, 8.8, 45)
    piece("polinore", 4, 8.8, 3.2, 45)
end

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

---The spec's own reading of a deck: fastest and lower-median SPD of every unit card (each copy) and the Seeker, and
---the longest printed RNG among them.
local function deck_of(key)
    local d = Game.resolve_deck(key)
    local s, rng = {}, 0
    local cards = {}
    for _, c in ipairs(d.deck) do
        cards[#cards + 1] = c
    end
    cards[#cards + 1] = d.seeker
    for i, c in ipairs(cards) do
        local cd = CARD_DB[c]
        if cd and (cd.card_type == "unit" or i == #cards) and cd.stats then
            local v = tonumber(cd.stats.speed)
            if v and v > 0 then
                s[#s + 1] = v
            end
            rng = math.max(rng, tonumber(cd.stats.range) or 0)
        end
    end
    table.sort(s)
    return { fast = s[#s], typical = s[math.floor((#s + 1) / 2)], rng = rng }
end

---The zone edge point of corner c on its diagonal toward the centre.
local function edge(c)
    local cc = Config.DEPLOYMENT_CORNERS[c]
    local l = math.sqrt(cc[1] ^ 2 + cc[3] ^ 2)
    local t = Config.DEPLOYMENT_ZONE_RADIUS
    return cc[1] - cc[1] / l * t, cc[3] - cc[3] / l * t
end

---The spec's own reading of lane c-o: band (small base, tall + short), line of effect (tall), Obscuring, path.
local function lane(c, o)
    local ax, az = edge(c)
    local bx, bz = edge(o)
    local a, b = { ax, 0, az }, { bx, 0, bz }
    local mb, me = Terrain.band_blocked_by_region(a, b, SetupEval.SMALL_BASE, { tall = true, short = true })
    local lb, le = Terrain.segment_blocked_by_region(a, b, { tall = true })
    local ob, oe = Terrain.obscuring_blocks_point(a, b, nil)
    local d = SetupEval.reach_field(c, SetupEval.SMALL_BASE).at(bx, bz)
    local s = math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
    return {
        move = mb and me.card_name or nil,
        loe = lb and le.card_name or nil,
        obsc = ob and oe.card_name or nil,
        path = d,
        straight = s,
        bent = d and (d - s > math.max(1.5, 0.1 * s)),
    }
end

---The lane's segment of the block ("1-4 ..." up to the next ";" or ". ").
local function seg_of(txt, c, o)
    local i = txt:find(c .. "-" .. o .. " ", 1, true)
    if not i then
        return nil
    end
    local rest = txt:sub(i)
    local j = rest:find("[;%.] ")
    return j and rest:sub(1, j - 1) or rest
end

local function fresh_av(me)
    dofile(os.getenv("S305_VIEW") or "lua/agent_view.lua")
    AgentView.C.me = me or "player1"
    return AgentView
end

local function terrain_item(pk)
    return { pk = pk or "player1", kind = "placement", stage = "terrain_size_large" }
end

---Bot.terrain_piece as the engine's tray gives it, for the boards built by hand (the real-order test below reads
---the real one).
local function placing(card)
    local real = Bot.terrain_piece
    Bot.terrain_piece = function()
        if not card then
            return nil
        end
        return "tray_piece", { guid = "tray_piece", card_name = card, size = "large", size_area = 80, index = 1 }
    end
    return function()
        Bot.terrain_piece = real
    end
end

local function info(AB, item, d)
    return tostring(AB.prompt_info(item, d, d and d.context or {}, {}))
end

local function block(txt)
    local i = txt:find("LANES (zone to zone", 1, true)
    return i and txt:sub(i) or nil
end

---The region kinds of a terrain card from the card data: of the texture variant `tex` on the table (none when no
---variant of that texture has regions: the engine registers none), else of every variant.
local function kinds_of(card, tex)
    local k = {}
    for _, v in ipairs(CARD_DB[card].texture_variants or {}) do
        if (tex == nil) or (v.texture_url == tex) then
            for _, r in ipairs(v.regions or {}) do
                k[r.kind] = true
            end
        end
    end
    return k
end

---The tray piece's table object, with texture `tex` (getObjectFromGUID for "tray_piece").
local function on_table(tex)
    local real = getObjectFromGUID
    _G.getObjectFromGUID = function(g)
        if g == "tray_piece" then
            return {
                getCustomObject = function()
                    return { image = tex }
                end,
            }
        end
        return real(g)
    end
    return function()
        _G.getObjectFromGUID = real
    end
end

describe("S305: board facts at terrain placement", function()
    local undo = nil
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
        undo = placing("Starcast Halls")
    end)
    after_each(function()
        if undo then
            undo()
            undo = nil
        end
        SetupEval.clear_cache()
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    describe("1. the lanes so far", function()
        it("open board: both lanes open, each path read from the reach field, no husk needed", function()
            local AB = fresh_av()
            local txt = info(AB, terrain_item())
            local b = block(txt)
            assert.is_string(b, txt)
            assert.are.equal(AB.terrain_facts("player1"), b:sub(1, #AB.terrain_facts("player1")))
            for _, pr in ipairs({ { 1, 4 }, { 2, 3 } }) do
                local L = lane(pr[1], pr[2])
                assert.is_nil(L.move, "fixture: open lane")
                local s = seg_of(b, pr[1], pr[2])
                assert.is_string(s, b)
                assert.truthy(s:find("open", 1, true), s)
                assert.falsy(s:find("blocked", 1, true), s)
                assert.truthy(s:find(string.format('path %.0f"', L.path), 1, true), s)
                assert.falsy(s:find("bent", 1, true), s)
            end
            assert.truthy(#AB.terrain_facts("player1") <= 350, AB.terrain_facts("player1"))
        end)

        it("the wall across corner 1's diagonal: 1-4 blocked by Starcast Halls, bent; 2-3 open", function()
            board_wall()
            local AB = fresh_av()
            local b = AB.terrain_facts("player1")
            assert.is_string(b)
            local L = lane(1, 4)
            assert.are.equal("Starcast Halls", L.move, "fixture: the wall stands on the 1-4 line")
            assert.are.equal("Starcast Halls", L.loe, "fixture: its tall regions cut the line of effect")
            local s = seg_of(b, 1, 4)
            assert.is_string(s, b)
            assert.truthy(s:find("Starcast Halls", 1, true), s)
            assert.truthy(s:find("charges", 1, true) and s:find("shots", 1, true), s)
            assert.is_number(L.path, "fixture: a path round the wall")
            assert.is_true(L.bent, "fixture: the wall bends the 1-4 path")
            assert.truthy(s:find(string.format('path %.0f" (bent)', L.path), 1, true), s)
            local s2 = seg_of(b, 2, 3)
            assert.is_nil(lane(2, 3).move, "fixture: 2-3 open")
            assert.truthy(s2 and s2:find("open", 1, true), b)
            assert.falsy(s2:find("Starcast", 1, true), s2)
            assert.truthy(#b <= 350, #b .. ": " .. b)
        end)

        it("an Obscuring piece on the 2-3 line: shots screened by it when no tall region cuts the line", function()
            piece("vorendal", 1, -4, 4, 45)
            local AB = fresh_av()
            local b = AB.terrain_facts("player1")
            local L = lane(2, 3)
            assert.are.equal("Deathshroud Mire", L.obsc, "fixture: the line crosses the mire")
            local s = seg_of(b, 2, 3)
            assert.is_string(s, b)
            if L.loe then
                assert.truthy(s:find("shots cut by Deathshroud Mire", 1, true) or s:find("blocked by", 1, true), s)
            else
                assert.truthy(s:find("shots screened by Deathshroud Mire", 1, true), s)
            end
            if L.move then
                assert.truthy(
                    s:find("charges blocked by Deathshroud Mire", 1, true) or s:find("blocked by", 1, true),
                    s
                )
            else
                assert.truthy(s:find("charge line open", 1, true), s)
            end
        end)
    end)

    describe("1b. each blocker kind on its own", function()
        it("a regionless Mire variant on the 2-3 line: charges open, shots screened (Obscuring only)", function()
            -- vorendal 3: the Deathshroud Mire texture whose card variant has no regions (the engine registers none)
            local e = piece("vorendal", 3, -4, 4, 45)
            assert.are.equal(0, #e.regions, "fixture: no regions")
            local L = lane(2, 3)
            assert.is_nil(L.move, "fixture: nothing blocks the charge line")
            assert.is_nil(L.loe, "fixture: nothing cuts line of effect")
            assert.are.equal("Deathshroud Mire", L.obsc, "fixture: the line crosses the mire")
            local AB = fresh_av()
            local s = seg_of(AB.terrain_facts("player1"), 2, 3)
            assert.truthy(s:find("charge line open, shots screened by Deathshroud Mire", 1, true), s)
        end)

        it("a SHORT region alone on the line: charges blocked, shots open", function()
            -- thundersteps 4: a Noxious Fleshgardens variant with short and tall regions; the spec searches a pose
            -- where only a short region meets the 2-3 charge line (the engine's own predicates, as the view's)
            local found = nil
            for _, yaw in ipairs({ 0, 45, 90, 135 }) do
                for k = -24, 24 do
                    if not found then
                        -- along the 2-3 line (u) and across it (o)
                        local u, o = ((k % 3) - 1) * 5, math.floor(k / 3) * 0.5
                        Terrain.reset()
                        State.terrain_pieces = {}
                        piece("thundersteps", 4, u + o, -u + o, yaw)
                        SetupEval.clear_cache()
                        local L = lane(2, 3)
                        local ax, az = edge(2)
                        local bx, bz = edge(3)
                        local a, b = { ax, 0, az }, { bx, 0, bz }
                        local short = Terrain.band_blocked_by_region(a, b, SetupEval.SMALL_BASE, { short = true })
                        local tall = Terrain.band_blocked_by_region(a, b, SetupEval.SMALL_BASE, { tall = true })
                        if short and not tall and not L.loe and not L.obsc then
                            found = { u = u, o = o, yaw = yaw }
                        end
                    end
                end
            end
            assert.truthy(found, "fixture: a pose where only a short region meets the 2-3 line")
            local AB = fresh_av()
            local s = seg_of(AB.terrain_facts("player1"), 2, 3)
            assert.truthy(s:find("charges blocked by Noxious Fleshgardens, shots open", 1, true), s)
        end)
    end)

    describe("2. the piece being placed, by its card's real kinds and skills", function()
        for _, card in ipairs({ "Starcast Halls", "Deathshroud Mire", "Noxious Fleshgardens", "Astarian Pathways" }) do
            it(card, function()
                undo()
                undo = placing(card)
                local AB = fresh_av()
                local b = AB.terrain_facts("player1")
                local p = b:match("PIECE: ([^%.]*)")
                assert.is_string(p, b)
                local k = kinds_of(card)
                assert.are.equal(k.tall == true, p:find("tall parts block moves and line of effect", 1, true) ~= nil, p)
                assert.are.equal(k.short == true, p:find("short parts block moves", 1, true) ~= nil, p)
                for _, s in ipairs(CARD_DB[card].skills or {}) do
                    if s.name ~= card then
                        assert.truthy(p:find(s.name, 1, true), s.name .. " in " .. p)
                    end
                end
                -- never a property the card lacks
                for _, w in ipairs({ "Obscuring", "Concealing", "Hazardous", "Boosting", "Arcane" }) do
                    local has = false
                    for _, s in ipairs(CARD_DB[card].skills or {}) do
                        has = has or s.name == w
                    end
                    if not has then
                        assert.falsy(p:find(w, 1, true), w .. " not in " .. p)
                    end
                end
                assert.truthy(#b <= 350, #b .. ": " .. b)
            end)
        end

        it("the texture variant on the table decides the kinds (as Terrain.register_terrain resolves them)", function()
            local ugc = "https://steamusercontent-a.akamaihd.net/ugc/"
            local tall_only = ugc .. "61457201438746419/E59D5C57EBCB2FB384938C37379B914FA4DD051E/"
            local bare = ugc .. "61457201438686030/445BC30A8A861C37038F1DD37F11DCB540CBC891/"
            -- fixture: the card has short regions in another variant; this one has tall only / the mire's has none
            assert.is_true(kinds_of("Noxious Fleshgardens").short)
            assert.are.same({ tall = true }, kinds_of("Noxious Fleshgardens", tall_only))
            assert.are.same({}, kinds_of("Deathshroud Mire", bare))
            undo()
            undo = placing("Noxious Fleshgardens")
            local back = on_table(tall_only)
            local AB = fresh_av()
            local p = AB.terrain_facts("player1"):match("PIECE: ([^%.]*)")
            back()
            assert.truthy(p:find("tall parts block moves and line of effect", 1, true), p)
            assert.falsy(p:find("short", 1, true), p)
            assert.truthy(p:find("Hazardous 3", 1, true), p)
            undo()
            undo = placing("Deathshroud Mire")
            back = on_table(bare)
            SetupEval.clear_cache()
            local AB2 = fresh_av()
            local p2 = AB2.terrain_facts("player1"):match("PIECE: ([^%.]*)")
            back()
            assert.truthy(p2:find("no region blocks moves or line of effect", 1, true), p2)
            assert.truthy(p2:find("Obscuring", 1, true) and p2:find("Concealing", 1, true), p2)
        end)

        it("no piece to place: no piece line, the lanes still told", function()
            undo()
            undo = placing(nil)
            local AB = fresh_av()
            local b = AB.terrain_facts("player1")
            assert.is_string(b)
            assert.falsy(b:find("PIECE:", 1, true), b)
            assert.truthy(b:find("LANES (zone to zone", 1, true), b)
        end)
    end)

    describe("3. both decks' speeds and ranged reach", function()
        local function check(b, mine, theirs)
            local m, t = deck_of(mine), deck_of(theirs)
            local function rng(v)
                return (v > 0) and ("RNG " .. v) or "no RNG"
            end
            local want_m = string.format("you %d/%d, %s", m.fast, m.typical, rng(m.rng))
            local want_t = string.format("enemy %d/%d, %s", t.fast, t.typical, rng(t.rng))
            assert.truthy(b:find(want_m, 1, true), want_m .. " in " .. b)
            assert.truthy(b:find(want_t, 1, true), want_t .. " in " .. b)
        end

        it("Thundersteps (fast) against Griza (slow), then the seats swapped", function()
            assert.are.equal(10, deck_of("thundersteps").fast)
            assert.are.equal(6, deck_of("griza").fast)
            local AB = fresh_av()
            local b1 = AB.terrain_facts("player1")
            check(b1, "thundersteps", "griza")
            seat("player1", "griza")
            seat("player2", "thundersteps")
            local AB2 = fresh_av()
            local b2 = AB2.terrain_facts("player1")
            check(b2, "griza", "thundersteps")
            assert.are_not.equal(b1, b2)
        end)

        it("an enemy with a custom deck: its Seeker only, and said so", function()
            seat("player2", "griza", true)
            local AB = fresh_av()
            local b = AB.terrain_facts("player1")
            local sk = CARD_DB[State.players.player2.seeker_card].stats
            local r = tonumber(sk.range) or 0
            local want = string.format(
                "enemy Seeker %d, %s (list hidden)",
                tonumber(sk.speed),
                (r > 0) and ("RNG " .. r) or "no RNG"
            )
            assert.truthy(b:find(want, 1, true), want .. " in " .. b)
        end)
    end)

    describe("4. where it prints, and nothing when nothing can be computed", function()
        it("not at the husk prompt, the setup bid, or deployment", function()
            local AB = fresh_av()
            assert.falsy(
                info(AB, { pk = "player1", kind = "placement", stage = "husks" }):find("LANES (zone to zone", 1, true)
            )
            for _, ty in ipairs({ "setup_bid", "setup_bid_choice", "deployment_zone_choice", "deploy_select" }) do
                local d = { type = ty, player_key = "player1", context = {} }
                local txt = info(AB, { pk = "player1", kind = "decision", decision = d }, d)
                assert.falsy(txt:find("LANES (zone to zone", 1, true), ty .. ": " .. txt)
            end
        end)

        it("no SetupEval, no piece, no unit speeds: nil, and the prompt carries no block", function()
            undo()
            undo = placing(nil)
            for _, pk in ipairs({ "player1", "player2" }) do
                State.players[pk].deck = { "Healing Light" }
                State.players[pk].standard_list = { "Healing Light" }
                State.players[pk].seeker_card = nil
            end
            local AB = fresh_av()
            local se = rawget(_G, "SetupEval")
            rawset(_G, "SetupEval", nil)
            local ok, v = pcall(AB.terrain_facts, "player1")
            local okt, txt = pcall(info, AB, terrain_item())
            rawset(_G, "SetupEval", se)
            assert.is_true(ok, tostring(v))
            assert.is_nil(v)
            assert.is_true(okt, tostring(txt))
            assert.falsy(txt:find("LANES (zone to zone", 1, true), txt)
            assert.falsy(txt:find("PIECE:", 1, true), txt)
        end)
    end)

    describe("5. a real game's stage order: which block prints at each stage", function()
        local function copy(t)
            local o = {}
            for i, v in ipairs(t) do
                o[i] = v
            end
            return o
        end

        local function run(p1, p2, seed)
            -- the engine's own tray piece here, never the hand-built boards' stand-in
            if undo then
                undo()
                undo = nil
            end
            local seen = {}
            local order = {}
            local AB = nil
            local faults = {}
            Game.tweak_fn = function()
                -- the printed standard lists (public), as a standard box gives them
                State.players.player1.standard_list = copy(Game.resolve_deck(p1).deck)
                State.players.player2.standard_list = copy(Game.resolve_deck(p2).deck)
            end
            local okg, res = pcall(Game.play_one, {
                seed = seed,
                p1 = { seeker = p1, level = "hard" },
                p2 = { seeker = p2, level = "hard" },
                max_rounds = 1,
                deadline_s = 300,
                freeze = function()
                    if seen.done then
                        return true
                    end
                    local it = Bot.next_item()
                    if not it or (it.kind ~= "placement" and it.kind ~= "decision") then
                        return false
                    end
                    local d = it.decision
                    local ty = d and d.type
                    local tag = nil
                    if it.kind == "placement" then
                        tag = (it.stage == "husks") and "husks" or "terrain"
                    elseif ty == "setup_bid" then
                        tag = "bid"
                    elseif ty == "setup_bid_choice" or ty == "deployment_zone_choice" then
                        tag = "corner"
                    elseif ty == "deploy_select" then
                        tag = "deploy"
                    end
                    if not tag then
                        return false
                    end
                    local key = tag .. "|" .. #(State.terrain_pieces or {}) .. "|" .. tostring(it.pk)
                    if tag == "husks" then
                        local n = 0
                        for _ in pairs(State.husks or {}) do
                            n = n + 1
                        end
                        key = key .. "|" .. n
                    end
                    if seen[key] then
                        return false
                    end
                    AB = AB or fresh_av(it.pk)
                    AB.C.me = it.pk
                    local okp, txt = pcall(info, AB, it, d)
                    if not okp then
                        faults[#faults + 1] = tostring(txt)
                        return false
                    end
                    local nh = 0
                    for _ in pairs(State.husks or {}) do
                        nh = nh + 1
                    end
                    local okf, tf = pcall(AB.terrain_facts, it.pk)
                    seen[key] = {
                        tag = tag,
                        pk = it.pk,
                        txt = txt,
                        pieces = #(State.terrain_pieces or {}),
                        husks = nh,
                        facts = okf and tf or nil,
                        piece = (tag == "terrain") and select(2, Bot.terrain_piece(it.pk)) or nil,
                    }
                    -- the texture variant on the table (the world's own object)
                    local pc = seen[key].piece
                    local obj = pc and getObjectFromGUID(pc.guid)
                    local custom = obj and obj.getCustomObject and obj.getCustomObject()
                    seen[key].tex = custom and (custom.image or custom.image_url) or nil
                    order[#order + 1] = seen[key]
                    if tag == "deploy" then
                        seen.done = true
                    end
                    return false
                end,
            })
            Game.tweak_fn = nil
            assert(okg, res)
            assert.are.same({}, faults)
            return order
        end

        local function check(order, p1, p2)
            local rank = { terrain = 1, husks = 2, bid = 3, corner = 4, deploy = 5 }
            local by = { terrain = {}, husks = {}, bid = {}, corner = {}, deploy = {} }
            local last = 0
            for _, s in ipairs(order) do
                assert.truthy(rank[s.tag] >= last, "stage order: " .. s.tag .. " after rank " .. last)
                last = rank[s.tag]
                table.insert(by[s.tag], s)
            end
            for _, k in ipairs({ "terrain", "husks", "bid", "deploy" }) do
                assert.truthy(#by[k] > 0, "precondition: the game reached a " .. k .. " prompt")
            end
            -- terrain: no husk is down yet; the terrain block prints, the husk block cannot
            local grew = false
            for _, s in ipairs(by.terrain) do
                assert.are.equal(0, s.husks, "terrain comes before the husks")
                local b = block(s.txt)
                assert.is_string(b, "terrain prompt without LANES SO FAR: " .. s.txt)
                assert.truthy(s.facts and b:sub(1, #s.facts) == s.facts, b)
                assert.truthy(#s.facts <= 350, #s.facts .. ": " .. s.facts)
                assert.falsy(s.txt:find("BOARD SO FAR", 1, true), s.txt)
                -- the piece line names the real piece's kinds
                if s.piece then
                    assert.is_string(s.tex, "precondition: the piece's texture is read off the table")
                    local k = kinds_of(s.piece.card_name, s.tex)
                    local p = s.facts:match("PIECE: ([^%.]*)") or ""
                    assert.are.equal(
                        k.tall == true,
                        p:find("tall parts", 1, true) ~= nil,
                        s.piece.card_name .. ": " .. p
                    )
                    assert.are.equal(
                        k.short == true,
                        p:find("short parts", 1, true) ~= nil,
                        s.piece.card_name .. ": " .. p
                    )
                end
                -- the decks as each seat sees them
                local mine = (s.pk == "player1") and p1 or p2
                local theirs = (s.pk == "player1") and p2 or p1
                local m, t = deck_of(mine), deck_of(theirs)
                assert.truthy(s.facts:find(string.format("you %d/%d", m.fast, m.typical), 1, true), s.facts)
                assert.truthy(s.facts:find(string.format("enemy %d/%d", t.fast, t.typical), 1, true), s.facts)
                grew = grew or s.pieces > 0
            end
            assert.is_true(grew, "precondition: a terrain prompt with a piece already down")
            -- husks: the husk block from the first husk down, never the terrain block
            local with_husk = 0
            for _, s in ipairs(by.husks) do
                assert.falsy(s.txt:find("LANES (zone to zone", 1, true), s.txt)
                if s.husks > 0 then
                    with_husk = with_husk + 1
                    assert.truthy(s.txt:find("BOARD SO FAR", 1, true), s.txt)
                end
            end
            assert.truthy(with_husk > 0, "precondition: a husk prompt with a husk down")
            for _, s in ipairs(by.bid) do
                assert.truthy(s.txt:find("ROUND-1 CLAIM REACH (husks", 1, true), s.txt)
                assert.falsy(s.txt:find("LANES (zone to zone", 1, true), s.txt)
            end
            for _, s in ipairs(by.corner) do
                assert.falsy(s.txt:find("LANES (zone to zone", 1, true), s.txt)
            end
            for _, s in ipairs(by.deploy) do
                assert.truthy(s.txt:find("ROUND-1 CLAIM REACH from your zone", 1, true), s.txt)
                assert.falsy(s.txt:find("LANES (zone to zone", 1, true), s.txt)
            end
        end

        it("Thundersteps (fast) against Griza (slow), seed 3", function()
            check(run("thundersteps", "griza", 3), "thundersteps", "griza")
        end)

        it("Griza against Thundersteps, seed 5 (the decks swapped, another board)", function()
            check(run("griza", "thundersteps", 5), "griza", "thundersteps")
        end)
    end)
end)
