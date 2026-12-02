-- Learned policy, stage 1: the evaluator of an exported LightGBM model
-- (scripts/policy/train.py --> model.lua) and the harness seat that plays it.
--
-- Plain Lua 5.2-compatible, no dependencies. A model file returns
--   { features = { "f_threat_now_dmg", "d_round", ... },  -- the model's columns, in order
--     zero_default = { "threat_now_dmg", ... },             -- f_ features whose absence reads 0
--     trees = { { split = {..}, threshold = {..}, default_left = {..}, missing = {..},
--                 left = {..}, right = {..}, leaf = {..} }, ... } }
-- Node arrays are 1-based; a child >= 1 is a node, a child <= 0 is leaf -child + 1.
-- missing: 0 = None, 1 = Zero, 2 = NaN (LightGBM's MissingType).
--
-- Scoring follows LightGBM's Tree::NumericalDecision exactly:
--   if fval is NaN and missing ~= NaN then fval = 0
--   if (missing == Zero and |fval| <= 1e-35) or (missing == NaN and fval is NaN)
--     then go default_left ? left : right
--   else go fval <= threshold ? left : right
-- and a prediction is the sum of the trees' leaf values (the regression's
-- average is already in the first tree, as LightGBM writes it).

local P = {}

P.ZERO_THRESHOLD = 1e-35
P.NAN = 0 / 0

---@param m table a model table (as model.lua returns it)
---@return table m
function P.prepare(m)
    m.index = {}
    for i, name in ipairs(m.features) do
        m.index[name] = i
    end
    m.zero_set = {}
    for _, k in ipairs(m.zero_default or {}) do
        m.zero_set[k] = true
    end
    return m
end

---One tree's leaf value for feature vector `x` (x[i] = NaN when missing).
local function tree_value(t, x)
    if t.const ~= nil then
        return t.const -- a tree that never split (LightGBM writes it as one leaf)
    end
    local node = 1
    while true do
        local fval = x[t.split[node]]
        local miss = t.missing[node]
        if fval ~= fval and miss ~= 2 then
            fval = 0
        end
        local go_left
        if (miss == 1 and math.abs(fval) <= P.ZERO_THRESHOLD) or (miss == 2 and fval ~= fval) then
            go_left = t.default_left[node]
        else
            go_left = fval <= t.threshold[node]
        end
        local child = go_left and t.left[node] or t.right[node]
        if child <= 0 then
            return t.leaf[-child + 1]
        end
        node = child
    end
end

---@param m table a prepared model
---@param x table feature vector in m.features order (NaN = missing)
---@return number
function P.predict(m, x)
    local s = 0
    for _, t in ipairs(m.trees) do
        s = s + tree_value(t, x)
    end
    return s
end

---The model's feature vector for a recorded candidate: `f` its per-candidate
---features (recorder.lua `features`, zero-default ones left out when 0) and
---`dfeat` the decision's -- read exactly as scripts/policy/build_table.py
---reads the JSON: an absent zero-default f_ feature and an absent d_role_* tag
---are 0, anything else absent is missing (NaN).
---@return table x
function P.vector(m, f, dfeat)
    local x = {}
    for i, name in ipairs(m.features) do
        local v = nil
        local pre, k = name:sub(1, 2), name:sub(3)
        if pre == "f_" then
            v = f and f[k]
            if v == nil and m.zero_set[k] then
                v = 0
            end
        elseif pre == "d_" then
            v = dfeat and dfeat[k]
            if v == nil and k:sub(1, 5) == "role_" then
                v = 0
            end
        end
        if type(v) == "boolean" then
            v = v and 1 or 0
        end
        x[i] = (type(v) == "number") and v or P.NAN
    end
    return x
end

---@return number the model's score for one candidate
function P.score(m, f, dfeat)
    return P.predict(m, P.vector(m, f, dfeat))
end

-- ---------------------------------------------------------------------------
-- Composite models (scripts/policy/study3.py export): consequence heads, then
-- a ranker that reads their predictions. A directory with composition.lua:
--   return { kind = "composite", ranker = "ranker.lua",
--            heads = { { label = "u_died", file = "head_u_died.lua" }, ... } }
-- Per candidate and head L the ranker reads f_h_L (the head's prediction),
-- f_hb_L (minus the head's prediction for the bot's first answer: the lowest
-- bot_rank, then the lowest i) and f_hm_L (minus the decision's maximum),
-- all over the LIVE candidates (P.is_dead filtered out first).
--
-- A kind-model composite (scripts/policy/study4.py export, iter4):
--   return { kind = "composite_kind", kind_model = "kind.lua", heads = { ... },
--            kinds = { "move", "charge", ... } }
-- The heads score every live candidate (f_h_L). Per KIND present among the
-- live candidates, one input row for kind.lua: the decision's d_* features,
-- f_k_is_<kind> one-hots over `kinds` (1 for this kind), f_k_is_bot_kind (it
-- is the kind of the bot's first answer), f_k_n (its live candidates) and
-- f_k_max_L (the max of f_h_L over its live candidates). Every candidate of
-- that kind gets that row's score: the argmax chooses the KIND (play it in
-- policy mode `kind`, which leaves the spot to the bot).
-- ---------------------------------------------------------------------------

---The bot's generic fallback answers (recorder.lua R.DEAD_LABELS): never
---scored, never in a maximum, never played.
P.DEAD_LABELS = {
    ["first target"] = true,
    ["first target (list)"] = true,
    ["first option"] = true,
    ["first unit"] = true,
    ["battlefield centre"] = true,
}
function P.is_dead(c)
    return c.kind == "other" and P.DEAD_LABELS[c.label] == true
end

---@param path string a model.lua, or a directory holding composition.lua
function P.load(path)
    local fh = io.open(path .. "/composition.lua", "r")
    if fh then
        fh:close()
        return P.load_composite(path)
    end
    return P.prepare(dofile(path))
end

function P.load_composite(dir)
    local spec = dofile(dir .. "/composition.lua")
    if spec.kind == "composite_kind" then
        local m = {
            composite_kind = true,
            heads = {},
            kind_model = P.prepare(dofile(dir .. "/" .. spec.kind_model)),
            kinds = spec.kinds,
        }
        for _, hd in ipairs(spec.heads) do
            table.insert(m.heads, { label = hd.label, model = P.prepare(dofile(dir .. "/" .. hd.file)) })
        end
        return m
    end
    assert(spec.kind == "composite", "composition.lua: kind must be composite or composite_kind")
    local m = { composite = true, heads = {}, ranker = P.prepare(dofile(dir .. "/" .. spec.ranker)) }
    for _, hd in ipairs(spec.heads) do
        table.insert(m.heads, { label = hd.label, model = P.prepare(dofile(dir .. "/" .. hd.file)) })
    end
    return m
end

---The live candidate of the bot's first answer: the lowest bot_rank, then i.
---@return number|nil index into cands
function P.bot_first(cands)
    local best, br, bi = nil, math.huge, math.huge
    for k, c in ipairs(cands) do
        if not P.is_dead(c) then
            local r = tonumber(c.bot_rank) or 1e9
            local i = tonumber(c.i) or k
            if r < br or (r == br and i < bi) then
                best, br, bi = k, r, i
            end
        end
    end
    return best
end

---Every candidate's score for one decision (the seat's only scoring path).
---@param m table a prepared model or composite
---@param cands table { { i, kind, label, bot_rank, f }, ... }
---@param dfeat table the decision's features
---@return table scores[k] for cands[k]; nil for a filtered candidate
function P.score_all(m, cands, dfeat)
    local live = {}
    for k, c in ipairs(cands) do
        if not P.is_dead(c) then
            table.insert(live, k)
        end
    end
    local out = {}
    if m.composite_kind then
        return P.score_kinds(m, cands, dfeat, live)
    end
    if not m.composite then
        for _, k in ipairs(live) do
            out[k] = P.score(m, cands[k].f or {}, dfeat)
        end
        return out
    end
    local b = P.bot_first(cands)
    local fx = {}
    for _, k in ipairs(live) do
        local t = {}
        for key, v in pairs(cands[k].f or {}) do
            t[key] = v
        end
        fx[k] = t
    end
    for _, hd in ipairs(m.heads) do
        local hv, mx = {}, -math.huge
        for _, k in ipairs(live) do
            hv[k] = P.score(hd.model, cands[k].f or {}, dfeat)
            if hv[k] > mx then
                mx = hv[k]
            end
        end
        local L = hd.label
        for _, k in ipairs(live) do
            fx[k]["h_" .. L] = hv[k]
            fx[k]["hb_" .. L] = b and (hv[k] - hv[b]) or nil
            fx[k]["hm_" .. L] = hv[k] - mx
        end
    end
    for _, k in ipairs(live) do
        out[k] = P.score(m.ranker, fx[k], dfeat)
    end
    return out
end

---A kind-model composite's scores (see above): each live candidate gets its kind's score.
function P.score_kinds(m, cands, dfeat, live)
    local b = P.bot_first(cands)
    local bot_kind = b and cands[b].kind
    local per, order = {}, {}
    for _, k in ipairs(live) do
        local kd = cands[k].kind
        if not per[kd] then
            per[kd] = { n = 0, mx = {} }
            table.insert(order, kd)
        end
        per[kd].n = per[kd].n + 1
    end
    for _, hd in ipairs(m.heads) do
        local L = hd.label
        for _, k in ipairs(live) do
            local v = P.score(hd.model, cands[k].f or {}, dfeat)
            local info = per[cands[k].kind]
            if info.mx[L] == nil or v > info.mx[L] then
                info.mx[L] = v
            end
        end
    end
    local score = {}
    for _, kd in ipairs(order) do
        local info = per[kd]
        local f = { k_is_bot_kind = (kd == bot_kind) and 1 or 0, k_n = info.n }
        for _, name in ipairs(m.kinds) do
            f["k_is_" .. name] = (name == kd) and 1 or 0
        end
        for L, v in pairs(info.mx) do
            f["k_max_" .. L] = v
        end
        score[kd] = P.score(m.kind_model, f, dfeat)
    end
    local out = {}
    for _, k in ipairs(live) do
        out[k] = score[cands[k].kind]
    end
    return out
end

return P
