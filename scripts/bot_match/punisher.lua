-- S104: the scripted "punisher" seat for the headless match harness.
--
-- A deterministic "advance together, claim, punish" player, built from how
-- the hand-played games of phase_3l.md / phase_3l_games.md were won: the
-- group walks as ONE body to the nearest husk it can claim, claims with
-- whichever unit ends next to it unengaged, goes on to the next, defers the
-- first activation, and kills whatever comes inside the reach of two or more
-- of its unactivated units. It exists so a bot that commits units one at a
-- time is PUNISHED in the harness (no bot does that), and the per-seat
-- counters in game.lua can show the pattern.
--
-- How it plays a seat. The seat is an ordinary bot seat at level NORMAL;
-- game.lua wraps Bot.answers for the length of one game and, for the
-- punisher's seat only, re-orders Normal's own answer list for four
-- decisions (everything else -- setup, terrain, deploy staging, bids,
-- mulligan, spell slots, reactions, claims -- is Normal's answer, untouched):
--
--   * action_first_activator: "defer" first.
--   * action_select_unit, in this order (a Frenzied unit always before the
--     rest -- the engine's own rule):
--       1. FOCUS strikes: an enemy inside the attack reach (P.reach_of: charge
--          2 x SPD, move + melee, move + shot, rim to rim) of 2+ of my
--          unactivated units is a FOCUS enemy; focus order = relic carriers and
--          the Seeker first, then the lowest remaining health. The unit with
--          the best kill chance on the first focus enemy goes first (an attack
--          from where it stands before a charge).
--       2. Other strikes: an attack from where the unit stands (it moves
--          nobody), or a charge likely to kill (P.KILL_OK).
--       3. Husk holders (a unit that can claim a husk where it stands:
--          Endgame.can_claim_relic) and units that cannot move: they end at
--          once -- a free pass that keeps the movers' threat alive.
--       4. Movers, the group's front first (claimers: no relic, not a
--          shooter), nearest the goal husk first; then the back (shooters RNG
--          6+, relic carriers, the Seeker).
--   * action_choose_action: Normal's spell answers stay on top (spells are
--     delegated); then any legal attack, focus enemies first; else a charge on
--     a focus enemy (whatever else reaches the landing) or a likely kill,
--     that passes the contact rule (a landing touching 2+ enemies only to
--     kill; a RNG 8+ shooter charges only to kill); else HOLD at a husk this
--     unit can claim; else ADVANCE (P.advance); else end.
--   * deploy_place: the Hard seat's forward reinforcement point first
--     (Bot._H.deploy_place, read in a canary-free H.scope: next to an open
--     husk or a forward own unit), Normal's corner points after it.
--
-- ADVANCE: the group's GOAL is the active husk nearest the centroid of all my
-- units that I am not already claiming (no own holder), with +8" per enemy
-- beyond the first within 6" of it -- so an empty husk, or one the enemy holds
-- alone, is preferred to one the enemy holds in force; with no husk left,
-- the enemy unit nearest the centroid (HUNT). A front unit walks to
-- the goal (stopping next to it to claim); a back unit walks toward it but
-- ends at least P.BACK_GAP" farther from it than the leading front unit. Every
-- destination must: touch fewer than 2 enemies; end within P.BLOB_RIM (rim)
-- of another of my units, or of where an unactivated one can follow to
-- (P.FOLLOW x its 2 x SPD), or -- a straggler with nobody that close --
-- nearer the group's centroid than now; and not stand inside the reach of 2+
-- unactivated enemies unless 2+ of my other units stand within P.BLOB_RIM of
-- it ("the group is there too"); never end on Hazardous ground, and cross it
-- (for at most P.HAZARD_OK) only when no dry point exists. Points: a straight
-- fan here plus the bot's own sampler (Bot.sample_moves), then a searched
-- route round walls (Bot.route_moves). With no such point toward the goal,
-- the unit closes on the centroid under the same rules; else it ends.
--
-- It never stalls: Normal's whole list follows mine (minus the moves and the
-- bad charges a hold must not fall back to), so a refused answer moves the
-- watchdog down the list exactly as for any bot seat, ending at "end
-- activation". A Frenzied unit gets Normal's list unchanged (it must charge).
-- AP skills are only used where Normal ranks them inside the attack branch.
--
-- Public enumerators only: Bot.answers (wrapped), Phases._get_valid_attack_targets
-- (the list Bot.legal_actions reads), Movement.charge_door_landing,
-- Movement.validate_move, Endgame.can_claim_relic, Bot._PP.reach (read only),
-- Bot.sample_moves, Bot.route_moves, Bot._H.deploy_place / H.scope,
-- Bot.attacks_p_kill, Bot.hazard_cost, Bot.frenzied.

-- luacheck: globals State Bot Movement Phases CARD_DB Config Combat Endgame Placement EffectRegistry

local P = {}

P.CONTACT = 1.0 -- engagement range, rim to rim (Config.ENGAGEMENT_RANGE)
P.BLOB_RIM = 4.0 -- cohesion: a move ends within this rim distance of another own unit
P.DANGER_N = 2 -- a point inside the reach of this many unactivated enemies is dangerous ...
P.GROUP_N = 2 -- ... unless this many of my other units stand within BLOB_RIM of it
P.FOCUS_N = 2 -- an enemy inside the reach of this many of my unactivated units is a focus
P.KILL_OK = 0.5 -- a charge on a non-focus enemy / into 2+ enemies only at this kill chance
P.FOLLOW = 0.75 -- cohesion also holds within BLOB_RIM + this share of an unactivated ally's 2 x SPD
P.BACK_GAP = 2.0 -- a back unit ends this much farther from the goal than the lead front unit
P.HUSK_NEAR = 6.0 -- enemies within this rim distance of a husk "hold" it
P.HUSK_CROWD = 8.0 -- goal score: inches added per enemy holder beyond the first
P.SHOOTER_RNG = 6 -- a unit with this effective RNG or more walks at the back
P.CENTROID_STOP = 1.5 -- a unit this close to the centroid (centre) is "there"
P.MOVE_FRACTIONS = { 0.97, 0.75, 0.5, 0.3 }
P.MOVE_ANGLES = { 0, 30, -30, 60, -60 }
P.DEPLOY_FORWARD = true -- deploy_place: Hard's forward reinforcement points (P.deploy_place)
P.VALIDATE_CAP = 10 -- validate_move calls per pass (dry, then Hazardous-crossing)
P.HAZARD_OK = 2 -- the second pass may cross Hazardous ground for at most this cost

-- Lua 5.2 has math.atan2; 5.3+ folds it into math.atan(y, x).
local atan2 = rawget(math, "atan2") or function(y, x)
    return math.atan(y, x)
end

local function xz(pos)
    if type(pos) ~= "table" then
        return nil, nil
    end
    return pos.x or pos[1], pos.z or pos[3]
end

local function centre_in(a, b)
    local ax, az = xz(a)
    local bx, bz = xz(b)
    if not (ax and bx) then
        return math.huge
    end
    local d = math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2)
    if Movement and Movement.to_inches then
        return Movement.to_inches(d)
    end
    return d
end

local function radius(u)
    if Movement and Movement.base_radius_of and u then
        local ok, r = pcall(Movement.base_radius_of, u)
        if ok and type(r) == "number" then
            return r
        end
    end
    return 0.75
end

local function husk_radius()
    return (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
end

local function alive(u)
    return u ~= nil and u.position ~= nil and (u.health == nil or u.health > 0)
end

---Placed, living unit ids, sorted; `own` true: of `pk`, false: of the other seats.
local function units(pk, own)
    local out = {}
    for uid, u in pairs(State.units or {}) do
        if alive(u) and u.owner and ((u.owner == pk) == own) then
            table.insert(out, uid)
        end
    end
    table.sort(out)
    return out
end
P.units = units

---A unit's effective stat (Combat.effective_stat), else its printed one; nil
---for a missing SPD (a stationary unit).
local function stat(uid, key)
    local u = State.units[uid]
    local base = u and u.stats and u.stats[key]
    if type(base) ~= "number" then
        return nil
    end
    if Combat and Combat.effective_stat then
        local ok, v = pcall(Combat.effective_stat, uid, key)
        if ok and type(v) == "number" then
            return v
        end
    end
    return base
end
P.stat = stat

---Rim distance in inches from a base of radius `r` at `pos` to unit `uid`.
local function rim_at(pos, r, uid)
    local u = State.units[uid]
    if not alive(u) then
        return math.huge
    end
    return math.max(0, centre_in(pos, u.position) - r - radius(u))
end
P.rim_at = rim_at

local function has_relic(u)
    for _, att in ipairs((u and u.attachments) or {}) do
        local acd = CARD_DB and CARD_DB[att]
        if acd and acd.card_type == "relic" then
            return true
        end
    end
    return false
end

local function is_vip(u)
    local cd = u and CARD_DB and CARD_DB[u.card_name]
    if cd and cd.card_type == "seeker" then
        return true
    end
    return has_relic(u)
end
P.is_vip = is_vip

---The attack reach of `uid` in inches, rim to rim (as game.lua K.reach_of):
---Bot._PP.reach's largest bound (charge 2 x SPD, move + melee, contact, move +
---shot, standing shot), else max(2 x SPD, SPD + max(RNG, 1)), stationary
---max(RNG, 1). Memoised per decision (P.memo).
P.memo = nil
local function reach_of(uid)
    local memo = P.memo
    if memo and memo[uid] then
        return memo[uid]
    end
    local out = nil
    local PP = Bot and Bot._PP
    if PP and PP.reach then
        local ok, r = pcall(PP.reach, uid)
        if ok and type(r) == "table" then
            out = math.max(r.melee_charge or 0, r.melee_walk or 0, r.melee or 0, r.shot or 0, r.stand_shot or 0)
        end
    end
    if not out then
        local spd = stat(uid, "spd")
        local rng = math.max(stat(uid, "rng") or 0, 1)
        out = spd and math.max(2 * spd, spd + rng) or rng
    end
    if memo then
        memo[uid] = out
    end
    return out
end
P.reach_of = reach_of

---The focus key of an enemy: relic carriers and Seekers first, then the
---lowest remaining health, then the id (deterministic).
local function focus_less(a, b)
    local ua, ub = State.units[a], State.units[b]
    local va, vb = is_vip(ua) and 0 or 1, is_vip(ub) and 0 or 1
    if va ~= vb then
        return va < vb
    end
    local ha, hb = (ua and ua.health) or 99, (ub and ub.health) or 99
    if ha ~= hb then
        return ha < hb
    end
    return tostring(a) < tostring(b)
end

local function p_kill(uid, tid, kind, n, charging)
    if not (Bot and Bot.attacks_p_kill) then
        return 0
    end
    local ok, p = pcall(Bot.attacks_p_kill, uid, tid, kind or "melee", n, nil, charging and { charging = true } or nil)
    return (ok and type(p) == "number") and p or 0
end

---Enemies of `pk` in contact (rim <= CONTACT) with a base of radius `r` at `pos`.
local function contacts_at(pos, r, pk)
    local n = 0
    for _, eid in ipairs(units(pk, false)) do
        if rim_at(pos, r, eid) <= P.CONTACT + 0.05 then
            n = n + 1
        end
    end
    return n
end
P.contacts_at = contacts_at

---Unactivated enemies of `pk` (not `skip`) whose reach covers a base of
---radius `r` at `pos`.
local function threats_at(pos, r, pk, skip)
    local n = 0
    for _, eid in ipairs(units(pk, false)) do
        if eid ~= skip and not State.units[eid].exhausted and rim_at(pos, r, eid) <= reach_of(eid) + 0.001 then
            n = n + 1
        end
    end
    return n
end
P.threats_at = threats_at

---Other own units (not `uid`) within BLOB_RIM (rim) of a base of radius `r` at `pos`.
local function group_at(uid, pos, r)
    local u = State.units[uid]
    local n = 0
    for _, oid in ipairs(units(u.owner, true)) do
        if oid ~= uid and rim_at(pos, r, oid) <= P.BLOB_RIM then
            n = n + 1
        end
    end
    return n
end
P.group_at = group_at

---The danger rule: fewer than DANGER_N unactivated enemies reach the point,
---or GROUP_N of my other units stand with it.
local function danger_ok(uid, pos, skip)
    local u = State.units[uid]
    local r = radius(u)
    if threats_at(pos, r, u.owner, skip) < P.DANGER_N then
        return true
    end
    return group_at(uid, pos, r) >= P.GROUP_N
end
P.danger_ok = danger_ok

---My unactivated units (plus `active`, the unit now activating: the engine
---exhausts it at the activation's start) whose reach covers enemy `eid`.
local function reachers(eid, pk, active)
    local e = State.units[eid]
    if not alive(e) then
        return 0
    end
    local n = 0
    for _, oid in ipairs(units(pk, true)) do
        local o = State.units[oid]
        if oid == active or not o.exhausted then
            if rim_at(o.position, radius(o), eid) <= reach_of(oid) + 0.001 then
                n = n + 1
            end
        end
    end
    return n
end
P.reachers = reachers

---The focus set of seat `pk`: { [eid] = true } for every enemy inside the
---reach of FOCUS_N of my unactivated units.
local function focus_set(pk, active)
    local out = {}
    for _, eid in ipairs(units(pk, false)) do
        if reachers(eid, pk, active) >= P.FOCUS_N then
            out[eid] = true
        end
    end
    return out
end
P.focus_set = focus_set

local function attack_targets(uid)
    if not (Phases and Phases._get_valid_attack_targets) then
        return {}
    end
    local ok, list = pcall(Phases._get_valid_attack_targets, uid)
    return (ok and type(list) == "table") and list or {}
end

---Is a charge by `uid` on `tid`, landing at `dest`, allowed by the contact
---rule (fewer than 2 enemies in contact there, or a likely kill; a shooter:
---a likely kill only)?
local function charge_ok(uid, tid, dest)
    local u = State.units[uid]
    if not (u and dest) then
        return false
    end
    if (stat(uid, "rng") or 0) < 8 and contacts_at(dest, radius(u), u.owner) < 2 then
        return true
    end
    return p_kill(uid, tid, "melee", 1, true) >= P.KILL_OK
end

---Is a charge by `uid` on `tid` landing at `dest` one the punisher makes:
---the contact rule, and then a FOCUS enemy (struck whatever else reaches the
---landing: by definition another of my units reaches it too) or a likely
---kill (P.KILL_OK). Any other charge is left to the advance.
local function good_charge(uid, tid, dest, focus)
    if not charge_ok(uid, tid, dest) then
        return false, 0
    end
    local p = p_kill(uid, tid, "melee", 1, true)
    return (focus[tid] or p >= P.KILL_OK) and true or false, p
end

---Every strike `uid` could make now: { uid, tid, mode = "attack"|"charge", kind, p }.
local function strikes_of(uid, ap, focus)
    local out = {}
    local u = State.units[uid]
    if not alive(u) then
        return out
    end
    local seen = {}
    for _, t in ipairs(attack_targets(uid)) do
        local tid = type(t) == "table" and (t.unit_id or t.target_id) or t
        if tid and State.units[tid] then
            seen[tid] = true
            local kind = (type(t) == "table" and t.attack_type) or "melee"
            table.insert(out, { uid = uid, tid = tid, mode = "attack", kind = kind, p = p_kill(uid, tid, kind, ap) })
        end
    end
    if stat(uid, "spd") and Movement and Movement.charge_door_landing then
        for _, eid in ipairs(units(u.owner, false)) do
            if not seen[eid] then
                local ok, dest = pcall(Movement.charge_door_landing, uid, eid)
                if ok and type(dest) == "table" then
                    local good, p = good_charge(uid, eid, dest, focus)
                    if good then
                        table.insert(out, { uid = uid, tid = eid, mode = "charge", kind = "melee", p = p })
                    end
                end
            end
        end
    end
    return out
end

---The husk `uid` can claim where it stands (Endgame.can_claim_relic: next to
---it, unengaged, no enemy near it, no relic, not Clumsy), or nil.
local function claimable_husk(uid)
    if not (Endgame and Endgame.get_active_husks and Endgame.can_claim_relic) then
        return nil
    end
    local ok, list = pcall(Endgame.get_active_husks)
    local ids = {}
    for _, hid in ipairs((ok and list) or {}) do
        table.insert(ids, hid)
    end
    table.sort(ids, function(a, b)
        return tostring(a) < tostring(b)
    end)
    for _, hid in ipairs(ids) do
        local okc, res = pcall(Endgame.can_claim_relic, uid, hid)
        if okc and type(res) == "table" and res.valid then
            return hid
        end
    end
    return nil
end
P.claimable_husk = claimable_husk

---A claimer: can take a relic (no relic yet, not Clumsy).
local function claimer(uid)
    local u = State.units[uid]
    if not u or has_relic(u) then
        return false
    end
    local okc, clumsy = pcall(function()
        return EffectRegistry and EffectRegistry.has_skill(uid, "Clumsy")
    end)
    return not (okc and clumsy)
end

---Walks at the back: the Seeker, a relic carrier, a shooter (RNG 6+).
local function is_back(uid)
    local u = State.units[uid]
    return is_vip(u) or (stat(uid, "rng") or 0) >= P.SHOOTER_RNG
end
P.is_back = is_back

---The centroid of `pk`'s placed units other than `skip`, or nil.
local function centroid(pk, skip)
    local sx, sz, n = 0, 0, 0
    for _, uid in ipairs(units(pk, true)) do
        if uid ~= skip then
            local x, z = xz(State.units[uid].position)
            sx, sz, n = sx + x, sz + z, n + 1
        end
    end
    if n == 0 then
        return nil
    end
    return { sx / n, 0, sz / n }
end

---The group's goal husk for seat `pk` (see the header), or nil.
---@return table|nil husk, string|nil husk_id
function P.goal(pk)
    if not (Endgame and Endgame.get_active_husks) then
        return nil
    end
    local cen = centroid(pk)
    if not cen then
        return nil
    end
    local ok, list = pcall(Endgame.get_active_husks)
    local ids = {}
    for _, hid in ipairs((ok and list) or {}) do
        table.insert(ids, hid)
    end
    table.sort(ids, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local own = units(pk, true)
    local hr = husk_radius()
    local best, best_id, bs = nil, nil, math.huge
    for _, hid in ipairs(ids) do
        local h = State.husks and State.husks[hid]
        if h and h.position then
            local held = false
            for _, oid in ipairs(own) do
                local okc, res = pcall(Endgame.can_claim_relic, oid, hid)
                if okc and type(res) == "table" and res.valid then
                    held = true
                    break
                end
            end
            if not held then
                local crowd = 0
                for _, eid in ipairs(units(pk, false)) do
                    if rim_at(h.position, hr, eid) <= P.HUSK_NEAR then
                        crowd = crowd + 1
                    end
                end
                local score = centre_in(cen, h.position) + P.HUSK_CROWD * math.max(0, crowd - 1)
                if score < bs - 1e-9 then
                    best, best_id, bs = h, hid, score
                end
            end
        end
    end
    if best then
        return best, best_id
    end
    -- No husk left to take: HUNT -- the group walks to the enemy unit nearest
    -- its centroid (the same group rules hold; strikes take over in reach).
    local near, nd = nil, math.huge
    for _, eid in ipairs(units(pk, false)) do
        local d = centre_in(cen, State.units[eid].position)
        if d < nd - 1e-9 then
            near, nd = eid, d
        end
    end
    if near then
        return { position = State.units[near].position, hunt = near }, nil
    end
    return nil
end

local function near_ally(uid, pos, r)
    return group_at(uid, pos, r) >= 1
end

---Candidate points from `uid` toward `goal`, stopping `stop` inches short of
---it (centre), nearest to the goal first.
local function candidates(uid, goal, stop)
    local u = State.units[uid]
    local spd = stat(uid, "spd")
    local ux, uz = xz(u.position)
    local gx, gz = xz(goal)
    if not (spd and spd > 0 and ux and gx) then
        return {}
    end
    local dist = centre_in(u.position, goal)
    local want = dist - stop
    if want < 0.5 then
        return {}
    end
    local base = atan2(gz - uz, gx - ux)
    local y = u.position.y or u.position[2] or 1
    local out = {}
    for _, f in ipairs(P.MOVE_FRACTIONS) do
        local len = math.min(f * spd, want)
        for _, deg in ipairs(P.MOVE_ANGLES) do
            local a = base + math.rad(deg)
            local p = { ux + len * math.cos(a), y, uz + len * math.sin(a) }
            table.insert(out, { pos = p, d = centre_in(p, goal) })
        end
    end
    table.sort(out, function(a, b)
        if math.abs(a.d - b.d) > 1e-6 then
            return a.d < b.d
        end
        return a.pos[1] < b.pos[1]
    end)
    return out
end

local function legal_dest(uid, p, wet_ok)
    if Movement.base_in_bounds then
        local okb, inb = pcall(Movement.base_in_bounds, p, radius(State.units[uid]))
        if okb and inb == false then
            return false
        end
    end
    local ok, r = pcall(Movement.validate_move, uid, p)
    if not (ok and type(r) == "table" and r.valid) then
        if P.debug then
            P.debug.why = tostring(ok and type(r) == "table" and r.reason or r)
        end
        return false
    end
    if Bot and Bot.hazard_cost then
        local okh, h, st = pcall(Bot.hazard_cost, uid, State.units[uid].position, r.path, p)
        h, st = tonumber(h) or 0, tonumber(st) or 0
        if not okh or st > 0 or (h > 0 and not (wet_ok and h <= P.HAZARD_OK)) then
            if P.debug then
                P.debug.why = "hazard"
            end
            return false
        end
    end
    return true
end

---The advance destination for the active `uid` (see the header), or nil to hold.
function P.advance(uid)
    local u = State.units[uid]
    if not alive(u) or not stat(uid, "spd") then
        return nil
    end
    local pk = u.owner
    local r = radius(u)
    local hr = husk_radius()
    local cen = centroid(pk, uid)
    local dbg = P.debug -- a probe's tally table (nil in play)
    local function first_pass(list, accept, wet_ok)
        local tries = 0
        for _, c in ipairs(list) do
            if tries >= P.VALIDATE_CAP then
                return nil
            end
            if contacts_at(c.pos, r, pk) < 2 and accept(c.pos) then
                if c.sampled then
                    -- The sampler's own point: validated, its Hazardous cost read.
                    if c.dry or wet_ok then
                        return c.pos
                    end
                else
                    tries = tries + 1
                    if legal_dest(uid, c.pos, wet_ok) then
                        return c.pos
                    end
                end
                if dbg then
                    dbg.illegal = (dbg.illegal or 0) + 1
                end
            elseif dbg then
                dbg.refused = (dbg.refused or 0) + 1
            end
        end
        return nil
    end
    ---Dry ground first; only when nothing dry is found, a path that crosses
    ---Hazardous ground for at most P.HAZARD_OK (never ending on it).
    local function first_ok(list, accept)
        return first_pass(list, accept, false) or first_pass(list, accept, true)
    end
    ---Points toward `target`, `stop` inches short (centre): the bot's own
    ---move sampler (Bot.sample_moves: fan, then a searched route round
    ---walls; every point validated) first, then the straight fan here,
    ---nearest the target first.
    local function sort_points(out)
        table.sort(out, function(a, b)
            if math.abs(a.d - b.d) > 1e-6 then
                return a.d < b.d
            end
            return a.pos[1] < b.pos[1]
        end)
        return out
    end
    ---The bot's own validated points (Bot.sample_moves / Bot.route_moves
    ---records, hazard read) as candidates toward `target`.
    local function add_sampled(list, out, target)
        for _, m in ipairs((type(list) == "table") and list or {}) do
            -- No hazard fields = no Hazardous piece on the board (or the lever
            -- off): the point is dry as far as anyone measured.
            if type(m.destination) == "table" and not m.lethal then
                local h, st = tonumber(m.hazard) or 0, tonumber(m.hazard_stay) or 0
                if st == 0 and h <= P.HAZARD_OK then
                    table.insert(out, {
                        pos = m.destination,
                        d = centre_in(m.destination, target),
                        sampled = true,
                        dry = h == 0,
                    })
                end
            end
        end
        return out
    end
    local function goal_rec(target, stop)
        return { kind = "punisher", id = "punisher", position = target, radius = math.max(0, stop - r - 0.5) }
    end
    ---Points toward `target`, `stop` inches short (centre): the straight fan
    ---here plus the bot's own move sampler (Bot.sample_moves: a fan, every
    ---point validated), nearest the target first.
    local function points(target, stop)
        -- The sampler's points (validated: they cost no validate call here)
        -- first, nearest the target first; then the straight fan.
        local out = {}
        if Bot and Bot.sample_moves then
            local ok, list = pcall(Bot.sample_moves, uid, goal_rec(target, stop))
            add_sampled(ok and list, out, target)
        end
        sort_points(out)
        for _, c in ipairs(candidates(uid, target, stop)) do
            table.insert(out, c)
        end
        return out
    end
    ---The first leg of a searched route round walls and bases (Bot.route_moves).
    local function route_points(target, stop)
        local out = {}
        if Bot and Bot.route_moves then
            local ok, list = pcall(Bot.route_moves, uid, goal_rec(target, stop))
            add_sampled(ok and list, out, target)
        end
        return sort_points(out)
    end
    local goal = P.goal(pk)
    if goal and not cen then
        -- Alone on the board: there is no group to keep; walk to the husk.
        return first_ok(points(goal.position, r + hr + 0.5), function(p)
            return danger_ok(uid, p)
        end)
    end
    if not cen then
        return nil
    end
    local now_cen = centre_in(u.position, cen)
    local straggler = not near_ally(uid, u.position, r)
    -- Cohesion: within BLOB_RIM of another own unit where it stands, or of
    -- where an own unit that has not activated yet can follow to (its
    -- 2 x SPD); a straggler may instead close on the centroid.
    local followers = {}
    for _, oid in ipairs(units(pk, true)) do
        local o = State.units[oid]
        local ospd = stat(oid, "spd")
        if oid ~= uid and not o.exhausted and ospd and ospd > 0 then
            table.insert(followers, { oid = oid, reach = P.BLOB_RIM + P.FOLLOW * 2 * ospd })
        end
    end
    local function cohesive(p)
        if near_ally(uid, p, r) or (straggler and centre_in(p, cen) < now_cen - 0.5) then
            return true
        end
        for _, f in ipairs(followers) do
            if rim_at(p, r, f.oid) <= f.reach then
                return true
            end
        end
        return false
    end
    if goal then
        local stop = r + hr + 0.5
        if goal.hunt then
            stop = r + radius(State.units[goal.hunt]) + P.CONTACT + 0.5
        end
        local front_claimer = claimer(uid) and not is_back(uid)
        if not front_claimer then
            -- The back: behind the nearest front unit (a claimer that is not
            -- a back unit), when there is one; else it leads.
            local lead = nil
            for _, oid in ipairs(units(pk, true)) do
                if oid ~= uid and stat(oid, "spd") and claimer(oid) and not is_back(oid) then
                    local d = centre_in(State.units[oid].position, goal.position)
                    if lead == nil or d < lead then
                        lead = d
                    end
                end
            end
            if lead then
                stop = math.max(lead + P.BACK_GAP, r + hr + 2.0)
            end
        end
        local function accept(p)
            if not cohesive(p) then
                if dbg then
                    dbg.coh = (dbg.coh or 0) + 1
                end
                return false
            end
            if not danger_ok(uid, p) then
                if dbg then
                    dbg.dang = (dbg.dang or 0) + 1
                end
                return false
            end
            return true
        end
        local dest = first_ok(points(goal.position, stop), accept)
            or first_ok(route_points(goal.position, stop), accept)
        if dest then
            return dest
        end
        if not straggler then
            -- Already where it should stand, or held back by the group / the
            -- danger rule: it holds (walking back to the centroid is a dither).
            return nil
        end
    end
    if now_cen <= P.CENTROID_STOP + r and not straggler then
        return nil
    end
    return first_ok(points(cen, P.CENTROID_STOP + r), function(p)
        return (near_ally(uid, p, r) or centre_in(p, cen) < now_cen - 0.5) and danger_ok(uid, p)
    end)
end
P.regroup = P.advance

---The activation order for `pk` over the offered ids (see the header).
---@return string[]
function P.unit_order(pk, ids)
    if Bot and Bot.eval_reset then
        pcall(Bot.eval_reset)
    end
    local focus = focus_set(pk)
    local first, second = {}, {}
    for _, uid in ipairs(ids) do
        for _, x in ipairs(strikes_of(uid, 2, focus)) do
            if focus[x.tid] then
                table.insert(first, x)
            elseif x.mode == "attack" or x.p >= P.KILL_OK then
                table.insert(second, x)
            end
        end
    end
    local order, used = {}, {}
    local function push(uid)
        if not used[uid] then
            used[uid] = true
            table.insert(order, uid)
        end
    end
    local function better(a, b)
        if a.tid ~= b.tid then
            return focus_less(a.tid, b.tid)
        end
        local sa = a.p + (a.mode == "attack" and 0.25 or 0)
        local sb = b.p + (b.mode == "attack" and 0.25 or 0)
        if sa ~= sb then
            return sa > sb
        end
        return a.uid < b.uid
    end
    table.sort(first, better)
    table.sort(second, better)
    for _, x in ipairs(first) do
        push(x.uid)
    end
    for _, x in ipairs(second) do
        push(x.uid)
    end
    -- Then: holders and units that cannot move (a free pass), the front by
    -- distance to the goal, the back, the Seeker / carriers last.
    local goal = P.goal(pk)
    local rest = {}
    for _, uid in ipairs(ids) do
        if not used[uid] then
            local u = State.units[uid]
            local tier
            if claimable_husk(uid) or not stat(uid, "spd") then
                tier = 0
            elseif is_vip(u) then
                tier = 3
            elseif is_back(uid) or not claimer(uid) then
                tier = 2
            else
                tier = 1
            end
            local d = goal and centre_in(u.position, goal.position) or 0
            table.insert(rest, { uid = uid, tier = tier, d = d })
        end
    end
    table.sort(rest, function(a, b)
        if a.tier ~= b.tier then
            return a.tier < b.tier
        end
        if math.abs(a.d - b.d) > 1e-6 then
            return a.d < b.d
        end
        return a.uid < b.uid
    end)
    for _, r in ipairs(rest) do
        push(r.uid)
    end
    -- The engine refuses any other unit while a Frenzied ally is unactivated
    -- (Actions.can_activate): those go first, in the order above.
    local frenzied, others = {}, {}
    for _, uid in ipairs(order) do
        local okf, fr = pcall(function()
            return EffectRegistry and EffectRegistry.has_skill(uid, "Frenzied")
        end)
        table.insert((okf and fr) and frenzied or others, uid)
    end
    for _, uid in ipairs(others) do
        table.insert(frenzied, uid)
    end
    return frenzied
end

local function act_of(a)
    return type(a) == "table" and type(a.value) == "table" and a.value.action or nil
end

local function charge_target(a)
    local tid = type(a.label) == "string" and a.label:match("^charge (.+)$")
    return tid
end

---The action menu for the active unit (see the header).
function P.menu(d, base)
    local act = State.current_activation
    local uid = (d.context and d.context.unit_id) or (act and act.unit_id)
    local u = uid and State.units[uid]
    if not alive(u) then
        return nil
    end
    if Bot and Bot.frenzied then
        local okf, fr = pcall(Bot.frenzied, uid)
        if okf and fr then
            return nil
        end
    end
    if Bot and Bot.eval_reset then
        pcall(Bot.eval_reset)
    end
    local ap = (d.context and d.context.ap) or (act and act.ap) or 2
    local focus = focus_set(u.owner, uid)
    local spells, attacks, charges, moves = {}, {}, {}, {}
    local end_ans = nil
    for _, a in ipairs(base) do
        local k = act_of(a)
        if k == "spell" then
            table.insert(spells, a)
        elseif k == "attack" then
            table.insert(attacks, a)
        elseif k == "charge" then
            table.insert(charges, a)
        elseif k == "move" then
            table.insert(moves, a)
        elseif a.value == "end" then
            end_ans = a
        end
    end
    local out, used = {}, {}
    local function add(a)
        if a and not used[a] then
            used[a] = true
            table.insert(out, a)
        end
    end
    local function add_rest(skip_moves)
        for _, a in ipairs(base) do
            local k = act_of(a)
            if not (k == "charge" or (skip_moves and k == "move")) then
                add(a)
            end
        end
    end
    local function focus_first(ta, tb)
        local fa, fb = focus[ta] and 0 or 1, focus[tb] and 0 or 1
        if fa ~= fb then
            return fa < fb
        end
        return focus_less(ta, tb)
    end
    for _, a in ipairs(spells) do
        add(a)
    end
    if #attacks > 0 then
        local pkill, rank = {}, {}
        for i, a in ipairs(attacks) do
            pkill[a] = p_kill(uid, a.value.target_id, a.value.attack_type, ap)
            rank[a] = i
        end
        table.sort(attacks, function(a, b)
            local ta, tb = a.value.target_id, b.value.target_id
            if ta ~= tb then
                return focus_first(ta, tb)
            end
            if pkill[a] ~= pkill[b] then
                return pkill[a] > pkill[b]
            end
            return rank[a] < rank[b]
        end)
        for _, a in ipairs(attacks) do
            add(a)
        end
        add_rest(false)
        return out
    end
    local good = {}
    for _, a in ipairs(charges) do
        local tid = charge_target(a)
        if tid and State.units[tid] and good_charge(uid, tid, a.value.destination, focus) then
            table.insert(good, a)
        end
    end
    if #good > 0 then
        table.sort(good, function(a, b)
            return focus_first(charge_target(a), charge_target(b))
        end)
        for _, a in ipairs(good) do
            add(a)
        end
        add_rest(false)
        return out
    end
    -- HOLD at a husk I can claim, else ADVANCE.
    local hold = { value = "end", label = "end activation" }
    if claimable_husk(uid) then
        add(end_ans or hold)
        add_rest(true)
        return out
    end
    if #moves > 0 then
        local dest = P.advance(uid)
        if dest then
            add({ value = { action = "move", destination = dest }, label = "punisher advance" })
        end
    end
    add(end_ans or hold)
    add_rest(true)
    return out
end

---Re-order Normal's answers for the punisher's seat; nil = no opinion.
---@param item table a Bot.next_item() record
---@param base table[] Normal's answers for it
---@return table[]|nil
function P.reorder(item, base)
    local d = item and item.decision
    if not d or type(base) ~= "table" then
        return nil
    end
    if d.type == "action_first_activator" then
        local out, first = {}, nil
        for _, a in ipairs(base) do
            if type(a.value) == "table" and a.value.first and a.value.first ~= d.player_key then
                first = a
            end
        end
        if not first then
            return nil
        end
        table.insert(out, first)
        for _, a in ipairs(base) do
            if a ~= first then
                table.insert(out, a)
            end
        end
        return out
    elseif d.type == "action_select_unit" then
        local by_uid, ids = {}, {}
        for _, a in ipairs(base) do
            local id = type(a.value) == "table" and a.value.unit_id
            if id and not by_uid[id] then
                by_uid[id] = a
                table.insert(ids, id)
            end
        end
        if #ids == 0 then
            return nil
        end
        local out, used = {}, {}
        for _, id in ipairs(P.unit_order(d.player_key, ids)) do
            if by_uid[id] and not used[id] then
                used[id] = true
                table.insert(out, by_uid[id])
            end
        end
        for _, a in ipairs(base) do
            local id = type(a.value) == "table" and a.value.unit_id
            if not (id and used[id]) then
                table.insert(out, a)
            end
        end
        return out
    elseif d.type == "action_choose_action" then
        return P.menu(d, base)
    elseif d.type == "deploy_place" and P.DEPLOY_FORWARD then
        return P.deploy_place(d, base)
    end
    return nil
end

---deploy_place: the Hard seat's forward placement (Bot._H.deploy_place: a
---reinforcement next to an open husk or a forward own unit), read in a plain
---memo scope (H.scope: no level canary), Normal's corner points after it.
---nil (Normal's list) when Hard offers no forward point.
function P.deploy_place(d, base)
    local H = Bot and Bot._H
    if not (H and H.deploy_place and H.scope) then
        return nil
    end
    local list = H.scope(function()
        return H.deploy_place(d, function()
            return base
        end)
    end)
    if type(list) ~= "table" or #list == 0 or list[1] == base[1] then
        return nil
    end
    return list
end

---Wrap Bot.answers for one game: the seats in `seats` ({ [pk] = true }) get
---the punisher's order. Returns the restore function. A fault in the
---punisher is counted in `stats.faults` and Normal's list is used.
---@param seats table
---@param stats table|nil { faults = n, reordered = n } (written)
---@return function restore
function P.install(seats, stats)
    stats = stats or {}
    stats.faults = stats.faults or 0
    stats.reordered = stats.reordered or 0
    local orig = Bot.answers
    Bot.answers = function(item)
        local base = orig(item)
        if item and seats[item.pk] then
            P.memo = {}
            local ok, re = pcall(P.reorder, item, base)
            P.memo = nil
            if not ok then
                stats.faults = stats.faults + 1
                stats.last_fault = tostring(re)
            elseif type(re) == "table" and #re > 0 then
                stats.reordered = stats.reordered + 1
                return re
            end
        end
        return base
    end
    return function()
        Bot.answers = orig
        P.memo = nil
    end
end

return P
