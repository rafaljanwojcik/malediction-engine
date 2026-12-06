-- The setup probe (S192): what each seat did in setup, for the setup judge.
--
-- Changes no game state. Wraps six engine functions and one bot function for the
-- length of one game, calls each original first-class and passes every argument
-- and return through, and restores them at the end (game.lua play_one). Nothing
-- is registered as a listener; the bot's target corner is READ from the field
-- Bot._setup_target (never through Bot.setup_target, which picks one lazily).
--
--   Bidding.start_mulligan            first call = placement is complete: the board
--                                      snapshot (terrain, husks, SetupEval "after_husks")
--   Bidding.start_setup_bid           the bid starts: SetupEval "bid" snapshot, targets
--   Bidding._resolve_bid              the setup bid's two cards and costs (the first
--                                      resolve after start_setup_bid; the initiative bid
--                                      in later rounds calls it too and is ignored)
--   Bidding._setup_bid_winner_chooses the setup-bid winner (after a tie's roll-off too)
--   Bidding._ask_deployment_zone      the reward (chooser == winner: the corner, else
--                                      initiative) and, through its callback, the corners
--   Placement.confirm_pending         who placed each terrain piece and husk, in order
--   Bot.setup_v2                      the v2 canary: per seat, how many calls answered
--                                      true / false (a seat that never answered true
--                                      never took a setup-v2 branch)
--
-- res.setup (the schema is in scripts/bot_match.py, SETUP_SCHEMA):
--   { complete, placements = { {kind, guid, by}, ... }, terrain = {...}, husks = {...},
--     bid = { player1 = {card, cost}, player2 = {card, cost}, tie, winner, hands },
--     reward = "deployment_zone"|"initiative", chooser, zones = { player1 = c, player2 = c },
--     initiative, targets = { after_husks = {...}, bid = {...}, final = {...} },
--     eval = { after_husks = <SetupEval.snapshot()>, bid = ... }, race = {...},
--     v2 = { wrapped, player1 = {on, off}, player2 = {on, off} }, faults }

local SP = {}

local SEATS = { "player1", "player2" }
local CORNERS = nil -- filled from Config at install

local function r2(x)
    if type(x) ~= "number" then
        return nil
    end
    return math.floor(x * 100 + 0.5) / 100
end

---A JSON-safe deep copy: no functions / userdata, a depth bound, cycles cut.
local function plain(v, depth, seen)
    depth = depth or 0
    seen = seen or {}
    local t = type(v)
    if t == "number" then
        return (v ~= v or v == math.huge or v == -math.huge) and nil or v
    elseif t == "string" or t == "boolean" then
        return v
    elseif t ~= "table" or depth > 6 or seen[v] then
        return nil
    end
    seen[v] = true
    local out = {}
    for k, x in pairs(v) do
        if type(k) == "string" or type(k) == "number" then
            out[k] = plain(x, depth + 1, seen)
        end
    end
    seen[v] = nil
    return out
end
SP.plain = plain

---The seat a terrain piece came from: the harness world's GUIDs say (tr<n> = Red's
---bag, tb<n> = Blue's; terrain_summary reads them the same way), else the entry.
local function bag_owner(e)
    local g = tostring(e.guid)
    return (g:sub(1, 2) == "tr" and "player1") or (g:sub(1, 2) == "tb" and "player2") or e.owner
end

local function skill_list(e)
    local out = {}
    for _, s in ipairs(type(e.skills) == "table" and e.skills or {}) do
        if type(s) == "table" and s.name then
            table.insert(out, tostring(s.name) .. (s.level and (" " .. tostring(s.level)) or ""))
        elseif type(s) == "string" then
            table.insert(out, s)
        end
    end
    return out
end

local function poly2(poly)
    local out = {}
    for _, v in ipairs(type(poly) == "table" and poly or {}) do
        table.insert(out, { r2(v[1]), r2(v[2]) })
    end
    return out
end

---One terrain piece, in inches (Config.SCALE_FACTOR is 1: TTS units are inches).
local function terrain_row(e, i, placed_by, order)
    local fp = type(e.footprint) == "table" and e.footprint or {}
    local polys = {}
    for _, p in ipairs(type(fp.polygons) == "table" and fp.polygons or {}) do
        table.insert(polys, poly2(p))
    end
    local regions, tall, short = {}, false, false
    for _, rg in ipairs(type(e.regions) == "table" and e.regions or {}) do
        table.insert(regions, { kind = rg.kind, polygon = poly2(rg.polygon) })
        tall = tall or rg.kind == "tall"
        short = short or rg.kind == "short"
    end
    local skills = skill_list(e)
    local flags = { tall = tall, short = short, hazardous = false, obscuring = false }
    for _, s in ipairs(skills) do
        local low = s:lower()
        if low:find("hazard", 1, true) then
            flags.hazardous = true
        end
        if low:find("obscur", 1, true) then
            flags.obscuring = true
        end
    end
    local pos = type(e.position) == "table" and e.position or {}
    local b = fp.bounds or {}
    return {
        index = i,
        order = order,
        guid = tostring(e.guid),
        name = e.card_name,
        owner = bag_owner(e),
        placed_by = placed_by,
        x = r2(pos[1]),
        z = r2(pos[3]),
        rotation_y = r2(fp.rotation_y),
        radius = r2(e.radius),
        bounds = { r2(b.min_x), r2(b.min_z), r2(b.max_x), r2(b.max_z) },
        polygons = polys,
        regions = regions,
        skills = skills,
        flags = flags,
    }
end

local function dist(ax, az, bx, bz)
    return math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
end

---The geometric husk race for every corner: for corner c and its opposite o,
---margin = the mean over husks of (distance to o) - (distance to c), centre to
---centre in inches (> 0: the husks sit nearer c); nearer = husks strictly nearer c.
local function husk_race(husks)
    local opp = { [1] = 4, [2] = 3, [3] = 2, [4] = 1 }
    local out = {}
    for c = 1, 4 do
        local cc, oc = CORNERS[c], CORNERS[opp[c]]
        local sum, nearer, n = 0, 0, 0
        for _, h in ipairs(husks) do
            if h.x and h.z then
                local d_own = dist(cc[1], cc[3], h.x, h.z)
                local d_opp = dist(oc[1], oc[3], h.x, h.z)
                sum = sum + (d_opp - d_own)
                n = n + 1
                if d_own < d_opp then
                    nearer = nearer + 1
                end
            end
        end
        out[c] = { margin = n > 0 and r2(sum / n) or nil, nearer = nearer, husks = n }
    end
    return out
end
SP.husk_race = husk_race

---The bot's target corner for a seat, READ from Bot._setup_target ({ epoch =
---State._game_epoch, player1 = c, player2 = c }; lua/bot.lua) and only when that record
---belongs to this game. Never calls Bot.setup_target: that picks and stores a target
---lazily, so calling it would give a target to a seat that never chose one (an old-setup
---seat). Empty when the seat has none.
local function read_target(pk)
    local out = {}
    local bot = rawget(_G, "Bot")
    if type(bot) ~= "table" then
        return out
    end
    local st = rawget(bot, "_setup_target")
    if type(st) ~= "table" then
        return out
    end
    local ep = State and State._game_epoch
    if st.epoch ~= ep then
        return out
    end
    local v = st[pk]
    if v == nil then
        v = st[pk == "player1" and 1 or 2]
    end
    local c = tonumber(v)
    if c and c >= 1 and c <= 4 then
        out.corner = c
    end
    -- S194: the target is re-chosen at each placement turn; the first turn's
    -- (the terrain's aim) and how many times it was chosen
    local first = type(st.first) == "table" and tonumber(st.first[pk]) or nil
    if first and first >= 1 and first <= 4 then
        out.first = first
    end
    local turns = type(st.turns) == "table" and tonumber(st.turns[pk]) or nil
    if turns then
        out.turns = turns
    end
    return out
end

local function read_targets()
    local t = {}
    for _, pk in ipairs(SEATS) do
        t[pk] = read_target(pk)
    end
    return t
end

local function eval_snapshot(S, key)
    local se = rawget(_G, "SetupEval")
    if type(se) == "table" and type(se.snapshot) == "function" then
        local ok, snap = pcall(se.snapshot, {})
        if ok then
            S.eval[key] = plain(snap)
        else
            S.faults = S.faults + 1
            S.eval[key .. "_error"] = tostring(snap)
        end
    end
end

local function hand_of(pk)
    local out = {}
    local pl = State.players and State.players[pk]
    for _, name in ipairs(pl and pl.hand or {}) do
        local cost = Bidding._echo_cost and select(2, pcall(Bidding._echo_cost, name))
        table.insert(out, { card = name, cost = type(cost) == "number" and cost or nil })
    end
    return out
end

---Install the probe on `res` (res.setup). Returns restore().
---@param res table the game's result
---@return function restore
function SP.install(res)
    CORNERS = (Config and Config.DEPLOYMENT_CORNERS)
        or { { 15, 0, 15 }, { -15, 0, 15 }, { 15, 0, -15 }, { -15, 0, -15 } }
    local S = {
        complete = false,
        placements = {},
        terrain = {},
        husks = {},
        bid = nil,
        targets = {},
        eval = {},
        v2 = { wrapped = false, player1 = { on = 0, off = 0 }, player2 = { on = 0, off = 0 } },
        faults = 0,
    }
    res.setup = S
    -- S194: CPU seconds from the probe's install (the game's start) to the end
    -- of placement (cpu_place) and to the corner choice (cpu_setup)
    local os_ = rawget(_G, "os")
    local clock = type(os_) == "table" and os_.clock or nil
    local t0 = clock and clock() or nil
    local function since()
        return (clock and t0) and (math.floor((clock() - t0) * 1000 + 0.5) / 1000) or nil
    end
    local placed_by, order_of = {}, {}
    local saved = {}
    local function wrap(mod, name, fn)
        local orig = mod and mod[name]
        if type(orig) ~= "function" then
            return
        end
        table.insert(saved, { mod, name, orig })
        mod[name] = function(...)
            return fn(orig, ...)
        end
    end
    local function safe(f, ...)
        local ok, err = pcall(f, ...)
        if not ok then
            S.faults = S.faults + 1
            S.last_fault = tostring(err)
        end
    end

    ---Is the piece now on the board (a terrain entry or an active husk with its GUID)?
    local function registered(rec)
        local list = rec.kind == "husk" and State.husks or State.terrain_pieces
        for _, e in pairs(list or {}) do
            if tostring(e.guid) == rec.guid then
                return true
            end
        end
        return false
    end

    ---Record a confirmed placement once (registered: a confirm that turned into a cancel returns the piece to
    ---its tray and is not recorded).
    local function commit(rec)
        if rec and not rec.done and registered(rec) then
            rec.done = true
            table.insert(S.placements, { kind = rec.kind, guid = rec.guid, by = rec.by })
            placed_by[rec.guid] = rec.by
            order_of[rec.guid] = #S.placements
        end
    end
    -- The confirm in flight: the LAST husk's confirm completes placement INSIDE the call
    -- (confirm_pending -> _advance_turn -> Placement.complete -> start_mulligan), so the
    -- board snapshot commits it from there.
    local current = nil

    wrap(Placement, "confirm_pending", function(orig, ...)
        local p = State.placement and State.placement.pending_drop
        local rec = nil
        if type(p) == "table" then
            rec = { kind = p.kind, guid = tostring(p.guid), by = p.placing_player }
        end
        current = rec
        local function after(...)
            current = nil
            safe(commit, rec)
            return ...
        end
        return after(orig(...))
    end)

    local function board_snapshot()
        commit(current)
        S.cpu_place = since()
        S.complete = true
        S.terrain_first = nil
        S.husk_first = nil
        for _, p in ipairs(S.placements) do
            if p.kind == "terrain" and not S.terrain_first then
                S.terrain_first = p.by
            elseif p.kind == "husk" and not S.husk_first then
                S.husk_first = p.by
            end
        end
        local list = {}
        for i, e in ipairs(State.terrain_pieces or {}) do
            local g = tostring(e.guid)
            table.insert(list, terrain_row(e, i, placed_by[g], order_of[g]))
        end
        S.terrain = list
        local hs = {}
        for id, h in pairs(State.husks or {}) do
            local pos = type(h.position) == "table" and h.position or {}
            local g = tostring(h.guid)
            table.insert(hs, {
                id = tostring(id),
                guid = g,
                x = r2(pos[1]),
                z = r2(pos[3]),
                placed_by = placed_by[g],
                order = order_of[g],
            })
        end
        table.sort(hs, function(a, b)
            local oa, ob = a.order or 1e9, b.order or 1e9
            if oa ~= ob then
                return oa < ob
            end
            return a.id < b.id
        end)
        for i, h in ipairs(hs) do
            h.label = string.char(64 + i)
        end
        S.husks = hs
        S.race = husk_race(hs)
        S.targets.after_husks = read_targets()
        eval_snapshot(S, "after_husks")
    end

    wrap(Bidding, "start_mulligan", function(orig, ...)
        if not S.complete then
            safe(board_snapshot)
        end
        return orig(...)
    end)

    local in_bid = false
    wrap(Bidding, "start_setup_bid", function(orig, ...)
        safe(function()
            in_bid = true
            S.bid = { hands = { player1 = hand_of("player1"), player2 = hand_of("player2") } }
            S.targets.bid = read_targets()
            eval_snapshot(S, "bid")
        end)
        return orig(...)
    end)

    wrap(Bidding, "_resolve_bid", function(orig, a, b, ...)
        local r = orig(a, b, ...)
        if in_bid and S.bid and not S.bid.player1 then
            safe(function()
                S.bid.player1 = { card = a, cost = r and r.cost_a }
                S.bid.player2 = { card = b, cost = r and r.cost_b }
                S.bid.tie = r and r.winner == "tie" or false
            end)
        end
        return r
    end)

    wrap(Bidding, "_setup_bid_winner_chooses", function(orig, winner, cb, ...)
        safe(function()
            if S.bid then
                S.bid.winner = winner
            end
            in_bid = false
        end)
        return orig(winner, cb, ...)
    end)

    wrap(Bidding, "_ask_deployment_zone", function(orig, chooser, other, winner, cb, refusals, ...)
        safe(function()
            S.chooser = chooser
            S.reward = (chooser == winner) and "deployment_zone" or "initiative"
        end)
        local inner = cb
        if type(cb) == "function" and not refusals then
            inner = function(...)
                safe(function()
                    local z = State.deployment_zone
                    if type(z) == "table" then
                        S.zones = { player1 = z.player1, player2 = z.player2 }
                    end
                    S.initiative = State.initiative
                    S.targets.final = read_targets()
                    S.cpu_setup = since()
                end)
                return cb(...)
            end
        end
        return orig(chooser, other, winner, inner, refusals, ...)
    end)

    -- The v2 canary. Bot.setup_v2(pk) is the one gate in front of every setup-v2 branch (lua/bot.lua), called
    -- through the Bot table, so counting its answers per seat says whether a seat ever took a v2 branch.
    local bot = rawget(_G, "Bot")
    if type(bot) == "table" and type(bot.setup_v2) == "function" then
        S.v2.wrapped = true
        wrap(bot, "setup_v2", function(orig, pk, ...)
            local on = orig(pk, ...)
            local key = (pk == 1 and "player1") or (pk == 2 and "player2") or pk
            local row = S.v2[key]
            if type(row) == "table" then
                if on then
                    row.on = row.on + 1
                else
                    row.off = row.off + 1
                end
            end
            return on
        end)
    end

    return function()
        for i = #saved, 1, -1 do
            local s = saved[i]
            s[1][s[2]] = s[3]
        end
        saved = {}
    end
end

return SP
