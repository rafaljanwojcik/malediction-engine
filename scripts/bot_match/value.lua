-- Learned policy: the position value V in Lua (scripts/policy/study9.py trains it; policy.lua evaluates it).
--
-- V reads a position as Recorder.position builds it (the same shape the harness record stores), from the view
-- of the seat to move, and only what that seat may see: the units and husks on the table, both sides'
-- mastery / echo / hand SIZE / deck size / discard size, the claims so far, the round, the Seeker pair and
-- each side's standard deck profile. Every read of a side's data goes through side(): an opponent field that
-- is hidden (its hand, its deck order, a bid) raises -- the rule is in code, not in a comment.
--
-- The aggregates mirror scripts/policy/study5.py position_features exactly (a unit's worth: its card's echo
-- cost when a positive number, else 0 -- Combat.defeat_mastery).

local V = {}

V.WIN_AT = 40
V.FORBIDDEN_OPP = {
    hand = true,
    deck = true,
    deck_order = true,
    bid = true,
    bids = true,
    face_down = true,
    hidden = true,
}
V.SIDE_KEYS = {
    deck_size = true,
    discard_size = true,
    echo = true,
    hand_size = true,
    mastery = true,
    seeker = true,
    legacy = true,
}
V.SEEKERS = {
    "auric",
    "griza",
    "ingor",
    "liena",
    "londriel",
    "morrida",
    "polinore",
    "sigrith",
    "thundersteps",
    "vorendal",
}
local NAN = 0 / 0

local function other(seat)
    return seat == "player1" and "player2" or "player1"
end

---A side's field, as the seat to move may see it.
function V.side(pos, seat, who, key)
    if who == "opp" and (V.FORBIDDEN_OPP[key] or not V.SIDE_KEYS[key]) then
        error("value.lua: the opponent's " .. tostring(key) .. " is hidden", 2)
    end
    if who == "own" and not V.SIDE_KEYS[key] then
        error("value.lua: unexpected own field " .. tostring(key), 2)
    end
    local pk = (who == "own") and seat or other(seat)
    local p = (pos.players or {})[pk] or {}
    return p[key]
end

local RELICS = nil
local function relics()
    if not RELICS then
        RELICS = {}
        for name, c in pairs(CARD_DB or {}) do
            if type(c) == "table" and c.card_type == "relic" then
                RELICS[name] = true
            end
        end
    end
    return RELICS
end

---A unit's worth: its card's echo cost when a positive number, else 0.
function V.worth(card)
    if Combat and Combat.defeat_mastery then
        local ok, v = pcall(Combat.defeat_mastery, card)
        if ok and type(v) == "number" then
            return v
        end
    end
    return 0
end

local function nansum(t)
    local s = 0
    for _, x in ipairs(t) do
        if x == x then
            s = s + x
        end
    end
    return s
end

---The v_* aggregates of position `pos` from `seat`'s view; `claims` = { own = n, opp = n }.
function V.features(pos, seat, claims)
    local f = {}
    local units = pos.units or {}
    local sides = { own = {}, opp = {} }
    for _, u in ipairs(units) do
        table.insert((u.owner == seat) and sides.own or sides.opp, u)
    end
    local rel = relics()
    for _, who in ipairs({ "own", "opp" }) do
        local us = sides[who]
        local w, hp, mh, carr, seek = {}, {}, {}, {}, nil
        for i, u in ipairs(us) do
            w[i] = V.worth(u.card)
            hp[i] = tonumber(u.hp) or 0
            local m = tonumber(u.max_hp) or 0
            mh[i] = (m ~= 0) and m or 1
            local c = false
            for _, a in ipairs(u.attachments or {}) do
                if rel[a] then
                    c = true
                end
            end
            carr[i] = c
            if u.seeker and not seek then
                seek = u
            end
        end
        local shp, smh = 0, 0
        for i = 1, #us do
            shp, smh = shp + hp[i], smh + mh[i]
        end
        f["v_" .. who .. "_units"] = #us
        f["v_" .. who .. "_hp"] = shp
        f["v_" .. who .. "_hp_frac"] = (#us > 0) and (shp / smh) or NAN
        f["v_" .. who .. "_worth"] = (#us > 0) and nansum(w) or 0
        local un, ex = {}, {}
        local eng, nc, chp = 0, 0, 0
        for i, u in ipairs(us) do
            if u.exhausted then
                ex[#ex + 1] = w[i]
            else
                un[#un + 1] = w[i]
            end
            if u.engaged then
                eng = eng + 1
            end
            if carr[i] then
                nc = nc + 1
                chp = chp + hp[i]
            end
        end
        f["v_" .. who .. "_worth_unact"] = nansum(un)
        f["v_" .. who .. "_worth_exh"] = nansum(ex)
        f["v_" .. who .. "_engaged"] = eng
        f["v_" .. who .. "_carriers"] = nc
        f["v_" .. who .. "_carrier_hp"] = chp
        if seek then
            local sh = tonumber(seek.hp) or 0
            local sm = tonumber(seek.max_hp)
            if not sm or sm == 0 then
                sm = 1
            end
            f["v_" .. who .. "_seeker_hp"] = sh
            f["v_" .. who .. "_seeker_hp_frac"] = sh / sm
        else
            f["v_" .. who .. "_seeker_hp"] = 0
            f["v_" .. who .. "_seeker_hp_frac"] = 0
        end
        local m = tonumber(V.side(pos, seat, who, "mastery")) or 0
        f["v_" .. who .. "_mastery"] = m
        f["v_" .. who .. "_to_win"] = V.WIN_AT - m
        for _, k in ipairs({ "echo", "hand_size", "deck_size", "discard_size" }) do
            local v = V.side(pos, seat, who, k)
            f["v_" .. who .. "_" .. k] = (v ~= nil) and tonumber(v) or NAN
        end
        f["v_" .. who .. "_claims"] = tonumber((claims or {})[who]) or 0
    end
    f.v_mastery_diff = f.v_own_mastery - f.v_opp_mastery
    f.v_worth_diff = f.v_own_worth - f.v_opp_worth
    f.v_hp_diff = f.v_own_hp - f.v_opp_hp
    local open = {}
    for _, h in ipairs(pos.husks or {}) do
        if h.active then
            open[#open + 1] = h
        end
    end
    f.v_husks_open = #open
    local own_d, opp_d = {}, {}
    for i, h in ipairs(open) do
        for _, pair in ipairs({ { sides.own, own_d }, { sides.opp, opp_d } }) do
            local best = nil
            for _, u in ipairs(pair[1]) do
                local dx, dz = (tonumber(u.x) or 0) - h.x, (tonumber(u.z) or 0) - h.z
                local dd = math.sqrt(dx * dx + dz * dz)
                if not best or dd < best then
                    best = dd
                end
            end
            pair[2][i] = best or NAN
        end
    end
    local function nanmin(t)
        local m = nil
        for _, x in ipairs(t) do
            if x == x and (not m or x < m) then
                m = x
            end
        end
        return m or NAN
    end
    f.v_husk_own_min = (#own_d > 0) and nanmin(own_d) or NAN
    f.v_husk_opp_min = (#opp_d > 0) and nanmin(opp_d) or NAN
    local closer, margin = 0, {}
    for i = 1, #open do
        if own_d[i] < opp_d[i] then
            closer = closer + 1
        end
        margin[i] = opp_d[i] - own_d[i]
    end
    f.v_husks_own_closer = closer
    f.v_husk_margin = (#open > 0) and nansum(margin) or 0
    return f
end

---The full input table for the V models: v_*, the Seeker one-hots s_*, the deck profiles p_* (f_ names) and
---the round (dfeat).
function V.inputs(pos, seat, claims, seekers, profiles)
    local f = V.features(pos, seat, claims)
    local own, opp = seekers[seat], seekers[other(seat)]
    for _, s in ipairs(V.SEEKERS) do
        f["s_own_" .. s] = (own == s) and 1 or 0
        f["s_opp_" .. s] = (opp == s) and 1 or 0
    end
    for k, v in pairs((profiles or {})[own] or {}) do
        f["p_own_" .. k] = v
    end
    for k, v in pairs((profiles or {})[opp] or {}) do
        f["p_opp_" .. k] = v
    end
    return f, { round = tonumber(pos.round) or 0 }
end

---Load a value model directory (study9.py export): model_remain.lua, model_won.lua, profiles.lua.
function V.load(Pol, dir)
    return {
        remain = Pol.prepare(dofile(dir .. "/model_remain.lua")),
        won = Pol.prepare(dofile(dir .. "/model_won.lua")),
        profiles = dofile(dir .. "/profiles.lua"),
    }
end

---The value of `pos` for the seat to move `seat`: the expected final mastery difference from its view
---(the current difference plus V's remain), and the won logit.
function V.value(Pol, model, pos, seat, claims, seekers)
    local f, d = V.inputs(pos, seat, claims, seekers, model.profiles)
    local rem = Pol.score(model.remain, f, d)
    return f.v_mastery_diff + rem, Pol.score(model.won, f, d), rem
end

return V
