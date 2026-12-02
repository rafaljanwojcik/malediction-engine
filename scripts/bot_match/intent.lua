-- Learned policy: the intent seat (recorder.lua apply_intent). A model predicts what the unit's whole
-- activation is for (scripts/policy/study12.py's intents); the executor restricts each of that activation's
-- action menus to the bot's own answers CONSISTENT with the intent and lets the bot's ranking choose among
-- them (the first consistent answer in the bot's own order goes first); with none consistent the bot plays.
--
-- The model's inputs follow the grammar of scripts/policy/intent_features.py (the reference, Python):
--   d_<name>  v_<name>  kmax_<kind>__<f>  kmin_<kind>__<f>  kn_<kind>  has_<kind>  hand_<tag>
--   hand_affordable_<tag>  rnd_own_done  rnd_opp_done  rnd_own_left  rnd_round
-- A model directory holds model.lua (a LightGBM multiclass export: meta.num_class = K, tree t belongs to
-- class (t - 1) mod K, as LightGBM orders them) and meta.json ({ features = [...], classes = [...] }, any
-- other key is documentation; num_class / trees, when present, must match the model). A feature name outside
-- the grammar raises at load (I.check_names), never a silent 0. An absent d_role_<tag> reads 0.

local I = {}

I.KINDS = { "move", "charge", "shift", "end", "attack", "skill", "spell", "other" }
I.CAND_FEATURES = {
    "ap_after",
    "bot_alone",
    "bot_danger_next",
    "bot_danger_now",
    "bot_gain",
    "bot_ok",
    "bot_risk",
    "bot_survive",
    "charge_dmg",
    "charge_pkill",
    "charge_target_cost",
    "charge_target_hp",
    "enemy_contact",
    "enemy_nearest_rim",
    "enemy_within6",
    "engaged_at",
    "enters_engagement",
    "goal_dist",
    "goal_progress",
    "group_centre_dist",
    "hazard_path",
    "hazard_stay",
    "husk_enemy_near",
    "husk_in_claim",
    "husk_own_near",
    "husk_rim",
    "king_rim",
    "leaves_engagement",
    "loe_enemies",
    "lone",
    "move_len",
    "own_nearest_rim",
    "own_within3",
    "own_within6",
    "reach_all_n",
    "reach_now_n",
    "support_next_n",
    "support_now_dmg",
    "support_now_n",
    "survive_now",
    "target_best_dmg",
    "target_best_pkill",
    "targets_melee",
    "targets_shot",
    "terrain_boosting",
    "terrain_hazardous",
    "terrain_nearest",
    "terrain_obscuring",
    "terrain_other",
    "threat_next_dmg",
    "threat_next_n",
    "threat_now_dmg",
    "threat_now_max",
    "threat_now_n",
}
I.DFEAT = {
    "ap",
    "carriers_opp",
    "carriers_own",
    "charge_reach",
    "cost",
    "def",
    "echo_opp",
    "echo_own",
    "engaged_now",
    "hand_opp",
    "hand_own",
    "hp",
    "hp_frac",
    "is_seeker",
    "king_threat_now",
    "mastery_opp",
    "mastery_own",
    "melee_reach",
    "rng",
    "round",
    "spd",
    "units_opp",
    "units_opp_unactivated",
    "units_own",
}
I.RND = { "rnd_own_done", "rnd_opp_done", "rnd_own_left", "rnd_round" }
-- scripts/policy/study12.py INTENTS (the priority order of its labeler)
I.INTENTS = {
    "boosted_attack",
    "boosted_move",
    "offensive_spell",
    "kite",
    "attack_weakest",
    "attack_valuable",
    "attack_plain",
    "support_ally",
    "resource_play",
    "claim_husk",
    "guard_ally",
    "take_cover",
    "retreat",
    "regroup",
    "advance",
    "hold",
    "other",
}
I.MODES = { plan = true, replan = true }

local NAN = 0 / 0

local function set_of(list)
    local s = {}
    for _, x in ipairs(list) do
        s[x] = true
    end
    return s
end
local KIND_SET, CF_SET, DF_SET, RND_SET, INTENT_SET =
    set_of(I.KINDS), set_of(I.CAND_FEATURES), set_of(I.DFEAT), set_of(I.RND), set_of(I.INTENTS)
I.INTENT_SET = INTENT_SET

-- ---------------------------------------------------------------------------
-- A small JSON reader (meta.json, data/card_effect_tags.json).
-- ---------------------------------------------------------------------------

---One code point as UTF-8.
function I.utf8(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
    elseif cp < 0x10000 then
        return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
    end
    return string.char(
        0xF0 + math.floor(cp / 0x40000),
        0x80 + math.floor(cp / 0x1000) % 0x40,
        0x80 + math.floor(cp / 0x40) % 0x40,
        0x80 + cp % 0x40
    )
end

function I.json_decode(s)
    local pos = 1
    local function ws()
        pos = s:find("[^ \t\r\n]", pos) or (#s + 1)
    end
    local value
    local function str()
        local out = {}
        pos = pos + 1
        while true do
            local c = s:sub(pos, pos)
            if c == "" then
                error("json: unterminated string")
            elseif c == '"' then
                pos = pos + 1
                return table.concat(out)
            elseif c == "\\" then
                local e = s:sub(pos + 1, pos + 1)
                local map =
                    { b = "\b", f = "\f", n = "\n", r = "\r", t = "\t", ['"'] = '"', ["\\"] = "\\", ["/"] = "/" }
                if map[e] then
                    out[#out + 1] = map[e]
                    pos = pos + 2
                elseif e == "u" then
                    local cp = tonumber(s:sub(pos + 2, pos + 5), 16)
                    pos = pos + 6
                    if cp >= 0xD800 and cp <= 0xDBFF and s:sub(pos, pos + 1) == "\\u" then
                        local lo = tonumber(s:sub(pos + 2, pos + 5), 16)
                        cp = 0x10000 + (cp - 0xD800) * 0x400 + (lo - 0xDC00)
                        pos = pos + 6
                    end
                    out[#out + 1] = I.utf8(cp)
                else
                    error("json: bad escape \\" .. e)
                end
            else
                local j = s:find('["\\]', pos) or (#s + 1)
                out[#out + 1] = s:sub(pos, j - 1)
                pos = j
            end
        end
    end
    function value()
        ws()
        local c = s:sub(pos, pos)
        if c == "{" then
            local t = {}
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "}" then
                pos = pos + 1
                return t
            end
            while true do
                ws()
                local k = str()
                ws()
                assert(s:sub(pos, pos) == ":", "json: ':' expected")
                pos = pos + 1
                t[k] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "}" then
                    return t
                end
                assert(d == ",", "json: ',' expected")
            end
        elseif c == "[" then
            local t = {}
            pos = pos + 1
            ws()
            if s:sub(pos, pos) == "]" then
                pos = pos + 1
                return t
            end
            while true do
                t[#t + 1] = value()
                ws()
                local d = s:sub(pos, pos)
                pos = pos + 1
                if d == "]" then
                    return t
                end
                assert(d == ",", "json: ',' expected")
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
        local num = s:match("^-?%d+%.?%d*[eE]?[-+]?%d*", pos)
        assert(num and #num > 0, "json: unexpected " .. c)
        pos = pos + #num
        return tonumber(num)
    end
    local v = value()
    return v
end

local function read(path)
    local f = assert(io.open(path, "r"))
    local s = f:read("a")
    f:close()
    return s
end

---The effect tags per card (data/card_effect_tags.json): { cards = { [name] = { tags = set, cost = n } },
---tags = sorted list, tag_set }.
function I.load_tags(root)
    local d = I.json_decode(read(root .. "/data/card_effect_tags.json"))
    local out = { cards = {}, tags = {}, tag_set = {} }
    for name, c in pairs(d.cards or {}) do
        local tags = {}
        for _, t in ipairs(c.tags or {}) do
            tags[t] = true
            if not out.tag_set[t] then
                out.tag_set[t] = true
                out.tags[#out.tags + 1] = t
            end
        end
        out.cards[name] = { tags = tags, cost = tonumber(c.cost), type = c.type }
    end
    table.sort(out.tags)
    return out
end

---The v_ aggregate names (value.lua V.features of an empty position).
function I.v_names(V)
    local f = V.features({ units = {}, husks = {}, players = {} }, "player1", { own = 0, opp = 0 })
    local s = {}
    for k in pairs(f) do
        if k:sub(1, 2) == "v_" then
            s[k] = true
        end
    end
    return s
end

---Raise on a name outside the grammar.
function I.check_names(names, tags, V)
    local vn = I.v_names(V)
    for _, n in ipairs(names) do
        local ok = false
        if n:sub(1, 2) == "d_" then
            local k = n:sub(3)
            ok = DF_SET[k] or k:match("^role_[a-z0-9_]+$") ~= nil
        elseif n:sub(1, 2) == "v_" then
            ok = vn[n] == true
        elseif n:match("^kmax_") or n:match("^kmin_") then
            local kd, f = n:match("^km[ai][xn]_([a-z]+)__([a-z0-9_]+)$")
            ok = kd ~= nil and KIND_SET[kd] and CF_SET[f]
        elseif n:match("^kn_") then
            ok = KIND_SET[n:sub(4)] == true
        elseif n:match("^has_") then
            ok = KIND_SET[n:sub(5)] == true
        elseif n:match("^hand_affordable_") then
            ok = tags.tag_set[n:sub(17)] == true
        elseif n:match("^hand_") then
            ok = tags.tag_set[n:sub(6)] == true
        elseif n:match("^rnd_") then
            ok = RND_SET[n] == true
        end
        if not ok then
            error(
                "intent model feature " .. tostring(n) .. " is not in the grammar (scripts/policy/intent_features.py)",
                2
            )
        end
    end
end

---The grammar's inputs for one action menu. `menu` = { seat, unit, round, dfeat, candidates = { { kind, f,
---feature_fault } }, position } (a decision row's shape); `ctx` = { claims = { own, opp }, own_done, opp_done }.
function I.inputs(menu, ctx, tags, zero_set, V)
    local seat = menu.seat
    local pos = menu.position or {}
    local f = {}
    local df = menu.dfeat or {}
    for _, k in ipairs(I.DFEAT) do
        local v = df[k]
        if type(v) == "boolean" then
            v = v and 1 or 0
        end
        f["d_" .. k] = (type(v) == "number") and v or NAN
    end
    for k, v in pairs(df) do
        if type(k) == "string" and k:sub(1, 5) == "role_" then
            f["d_" .. k] = (type(v) == "number") and v or ((v == true) and 1 or 0)
        end
    end
    for k, v in pairs(V.features(pos, seat, ctx.claims or { own = 0, opp = 0 })) do
        if k:sub(1, 2) == "v_" then
            f[k] = v
        end
    end
    local by = {}
    for _, c in ipairs(menu.candidates or {}) do
        if not c.feature_fault and c.kind then
            by[c.kind] = by[c.kind] or {}
            table.insert(by[c.kind], c.f or {})
        end
    end
    for _, kd in ipairs(I.KINDS) do
        local cs = by[kd] or {}
        f["kn_" .. kd] = #cs
        f["has_" .. kd] = (#cs > 0) and 1 or 0
        for _, name in ipairs(I.CAND_FEATURES) do
            local mx, mn = nil, nil
            for _, cf in ipairs(cs) do
                local v = cf[name]
                if v == nil and zero_set[name] then
                    v = 0
                end
                if type(v) == "boolean" then
                    v = v and 1 or 0
                end
                if type(v) == "number" then
                    mx = (mx == nil or v > mx) and v or mx
                    mn = (mn == nil or v < mn) and v or mn
                end
            end
            f["kmax_" .. kd .. "__" .. name] = (mx ~= nil) and mx or NAN
            f["kmin_" .. kd .. "__" .. name] = (mn ~= nil) and mn or NAN
        end
    end
    local pl = (pos.players or {})[seat] or {}
    local echo = tonumber(pl.echo) or 0
    local hand = pl.hand or {}
    for _, t in ipairs(tags.tags) do
        local n, na = 0, 0
        for _, card in ipairs(hand) do
            local c = tags.cards[card]
            if c and c.tags[t] then
                n = n + 1
                if c.cost and c.cost <= echo then
                    na = na + 1
                end
            end
        end
        f["hand_" .. t] = n
        f["hand_affordable_" .. t] = na
    end
    local left = 0
    for _, u in ipairs(pos.units or {}) do
        if u.owner == seat and u.id ~= menu.unit and u.placed and not u.exhausted then
            if u.hp == nil or u.hp > 0 then
                left = left + 1
            end
        end
    end
    f.rnd_own_done = tonumber(ctx.own_done) or 0
    f.rnd_opp_done = tonumber(ctx.opp_done) or 0
    f.rnd_own_left = left
    f.rnd_round = tonumber(menu.round) or 0
    return f
end

---Load an intent model directory: { m (prepared), classes, K, features }.
function I.load(dir, Pol, V, tags)
    local meta = I.json_decode(read(dir .. "/meta.json"))
    assert(type(meta.features) == "table" and #meta.features > 0, "meta.json: features")
    assert(type(meta.classes) == "table" and #meta.classes > 0, "meta.json: classes")
    -- the other keys are the exporter's documentation (study13: model, feature_doc, train, estimate, ...);
    -- the ones that state a fact about the model are checked against it below
    for _, k in ipairs({ "num_class", "trees" }) do
        assert(meta[k] == nil or type(meta[k]) == "number", "meta.json: " .. k .. " must be a number")
    end
    for _, c in ipairs(meta.classes) do
        assert(INTENT_SET[c], "meta.json: unknown intent class " .. tostring(c))
    end
    I.check_names(meta.features, tags, V)
    local m = Pol.prepare(dofile(dir .. "/model.lua"))
    local K = #meta.classes
    assert(m.meta and tonumber(m.meta.num_class) == K, "model.lua: meta.num_class must be the classes' count")
    assert(#m.features == #meta.features, "model.lua and meta.json name different features")
    for i, n in ipairs(meta.features) do
        assert(m.features[i] == n, "model.lua and meta.json disagree at feature " .. i)
    end
    assert(#m.trees % K == 0, "model.lua: the tree count is not a multiple of num_class")
    assert(meta.num_class == nil or meta.num_class == K, "meta.json: num_class is not the classes' count")
    assert(meta.trees == nil or meta.trees == #m.trees, "meta.json: trees is not model.lua's tree count")
    return { m = m, classes = meta.classes, K = K, features = meta.features }
end

---The class probabilities (softmax of each class's tree sum) for the inputs `f` (missing = NaN).
function I.probs(model, f, Pol)
    local x = {}
    for i, name in ipairs(model.m.features) do
        local v = f[name]
        if v == nil and name:sub(1, 7) == "d_role_" then
            v = 0 -- an absent role tag reads 0 (as build_table.py and study13 read it)
        end
        x[i] = (type(v) == "number") and v or NAN
    end
    local raw = {}
    for k = 1, model.K do
        raw[k] = 0
    end
    local one = { trees = {} }
    for t, tree in ipairs(model.m.trees) do
        local k = (t - 1) % model.K + 1
        one.trees[1] = tree
        raw[k] = raw[k] + Pol.predict(one, x)
    end
    local mx = -math.huge
    for k = 1, model.K do
        mx = math.max(mx, raw[k])
    end
    local s, p = 0, {}
    for k = 1, model.K do
        p[k] = math.exp(raw[k] - mx)
        s = s + p[k]
    end
    local best, bp = 1, -1
    for k = 1, model.K do
        p[k] = p[k] / s
        if p[k] > bp then
            best, bp = k, p[k]
        end
    end
    return p, best
end

-- ---------------------------------------------------------------------------
-- The executor: which of the bot's answers at a menu are consistent with an intent.
-- The play classes are study12.py's: card classes by effect tag, skills by name.
-- ---------------------------------------------------------------------------

I.TAG_CLASS = {
    { "offense", { "damage_direct", "damage_area" } },
    { "control", { "hex_debuff", "control_enemy", "reposition_enemy" } },
    { "boost", { "attack_buff", "free_action" } },
    { "speed", { "free_move", "reposition_own", "mobility_trait" } },
    { "support", { "heal", "defence_buff", "counter" } },
    { "resource", { "card_advantage", "echo_advantage", "summon", "objective" } },
}
I.ATTACK_SKILLS = set_of({
    "Smite",
    "Wild Strike",
    "Onslaught",
    "Sweep",
    "Bombardment",
    "Overwhelm",
    "Focused Blast",
    "Feign Opening",
    "Fervor",
    "Spirit Master",
})
I.SKILL_CLASS = { Heal = "support", ["Battle Cry"] = "boost", Teleport = "speed", ["Swap Spellbound"] = "speed" }
I.SKILL_CLASS.Overrun = "speed"
I.RESOURCE_SKILLS =
    { "Pray", "Curse", "Spell Focus", "Soul Tithe", "Necromancy", "Reforge", "Call Spellbound", "Spell Recall" }

---A card's classes (a set): study12.card_classes.
function I.card_classes(tags, name)
    local c = tags.cards[name or ""]
    local out, any = {}, false
    if c then
        for _, tc in ipairs(I.TAG_CLASS) do
            for _, t in ipairs(tc[2]) do
                if c.tags[t] then
                    out[tc[1]] = true
                    any = true
                end
            end
        end
    end
    if not any then
        out.resource = true
    end
    return out
end

---A skill's class: study12.skill_class (unknown: an enemy target = attack, own = support, none = resource).
function I.skill_class(name)
    name = tostring(name or "")
    if I.ATTACK_SKILLS[name] then
        return "attack"
    end
    if I.SKILL_CLASS[name] then
        return I.SKILL_CLASS[name]
    end
    for _, p in ipairs(I.RESOURCE_SKILLS) do
        if name:sub(1, #p) == p then
            return "resource"
        end
    end
    return "resource"
end

local MOVEISH = { move = true, charge = true, shift = true }

---An answer's kind at an action menu.
function I.kind_of(a)
    local v = type(a) == "table" and a.value or nil
    if v == "end" then
        return "end"
    end
    return type(v) == "table" and v.action or "other"
end

---The classes (a set) of a play answer (spell / skill / relic / legacy ...), else nil.
function I.play_classes(tags, a)
    local k = I.kind_of(a)
    local v = a.value
    if k == "spell" then
        return I.card_classes(tags, v.card_name)
    elseif k == "skill" then
        return { [I.skill_class(v.skill_name)] = true }
    elseif k ~= "end" and k ~= "other" and k ~= "attack" and not MOVEISH[k] then
        return { resource = true } -- relic / legacy verbs (study12: card_other = resource unless a named card)
    end
    return nil
end

local function attack_target(a)
    local v = type(a.value) == "table" and a.value or {}
    if v.target_id then
        return v.target_id
    end
    local t = tostring(a.label or ""):match("^charge (.+)$")
    return t
end

local function num(v, dflt)
    v = tonumber(v)
    if v == nil or v ~= v then
        return dflt
    end
    return v
end

---The intents' rules over one menu. `ctx` = { list (the bot's answers, its order), feat = fn(a) -> the
---candidate features of a move answer or nil, S = the stay features at the activation's first menu,
---st = { moved, played, attacked }, pos (the menu's position), seat, dfeat, unit, tags }.
local consistent_raw

---@return table|nil the consistent answers in the bot's order ({}: none consistent); nil: the intent does
---not constrain this menu (the bot plays its own)
function I.consistent(intent, ctx)
    local got = consistent_raw(intent, ctx)
    if got == nil then
        return nil
    end
    local at, out, seen = {}, {}, {}
    for i, a in ipairs(ctx.list) do
        at[a] = i
    end
    for _, a in ipairs(got) do
        if not seen[a] then
            seen[a] = true
            out[#out + 1] = a
        end
    end
    table.sort(out, function(a, b)
        return at[a] < at[b]
    end)
    return out
end

function consistent_raw(intent, ctx)
    local list, S, st, tags = ctx.list, ctx.S or {}, ctx.st or {}, ctx.tags
    local out = {}
    local function each(pred)
        for _, a in ipairs(list) do
            if not a.tried and pred(a) then
                out[#out + 1] = a
            end
        end
        return out
    end
    local function plays_of(class)
        return each(function(a)
            local cl = I.play_classes(tags, a)
            return cl ~= nil and cl[class] == true
        end)
    end
    local function attacks()
        return each(function(a)
            local k = I.kind_of(a)
            return k == "attack" or k == "charge"
        end)
    end
    local function moves(pred)
        return each(function(a)
            local k = I.kind_of(a)
            if not (k == "move" or k == "shift") then
                return false
            end
            local f = ctx.feat(a)
            return f ~= nil and pred(f, a)
        end)
    end
    -- a movement intent: the move that serves it; once moved, a further such move or anything that does not
    -- relocate the unit (an attack, a play, the end)
    local function movement(pred)
        moves(pred)
        if st.moved then
            each(function(a)
                return not MOVEISH[I.kind_of(a)]
            end)
        end
        return out
    end
    local function units_by_id()
        local t = {}
        for _, u in ipairs((ctx.pos or {}).units or {}) do
            t[u.id] = u
        end
        return t
    end
    if intent == "other" then
        return nil
    elseif intent == "hold" then
        return each(function(a)
            return I.kind_of(a) == "end"
        end)
    elseif intent == "attack_plain" then
        if st.attacked then
            return nil
        end
        return attacks()
    elseif intent == "attack_weakest" or intent == "attack_valuable" then
        if st.attacked then
            return nil
        end
        local cand = attacks()
        out = {}
        local U = units_by_id()
        local targets, seen = {}, {}
        for _, a in ipairs(cand) do
            local t = attack_target(a)
            if t and U[t] and not seen[t] then
                seen[t] = true
                targets[#targets + 1] = U[t]
            end
        end
        local keep = {}
        if intent == "attack_weakest" then
            local lo = math.huge
            for _, u in ipairs(targets) do
                lo = math.min(lo, num(u.hp, math.huge))
            end
            for _, u in ipairs(targets) do
                local frac = num(u.hp, 0) / math.max(1, num(u.max_hp, 1))
                if (#targets >= 2 and num(u.hp, math.huge) <= lo) or frac <= 0.5 then
                    keep[u.id] = true
                end
            end
        else
            for _, u in ipairs(targets) do
                local carrier = false
                for _, att in ipairs(u.attachments or {}) do
                    local cd = CARD_DB and CARD_DB[att]
                    if cd and cd.card_type == "relic" then
                        carrier = true
                    end
                end
                if u.seeker or carrier then
                    keep[u.id] = true
                end
            end
            if next(keep) == nil and #targets >= 2 then
                local hi, lo = -math.huge, math.huge
                local cost = {}
                for _, u in ipairs(targets) do
                    local cd = CARD_DB and CARD_DB[u.card]
                    cost[u.id] = num(cd and cd.echo_cost, 0)
                    hi, lo = math.max(hi, cost[u.id]), math.min(lo, cost[u.id])
                end
                if hi > lo then
                    for _, u in ipairs(targets) do
                        if cost[u.id] == hi then
                            keep[u.id] = true
                        end
                    end
                end
            end
        end
        for _, a in ipairs(cand) do
            if keep[attack_target(a) or ""] then
                out[#out + 1] = a
            end
        end
        return out
    elseif intent == "kite" then
        if st.attacked then
            return nil
        end
        if not st.moved then
            return moves(function(f)
                return num(f.targets_shot, 0) >= 1 and num(f.enemy_contact, 0) == 0 and num(f.enemy_nearest_rim, 0) >= 2
            end)
        end
        return each(function(a)
            return I.kind_of(a) == "attack" and type(a.value) == "table" and a.value.attack_type == "ranged"
        end)
    elseif intent == "retreat" then
        local s_rim, s_thr = num(S.enemy_nearest_rim, NAN), num(S.threat_now_n, 0)
        local engaged = num((ctx.dfeat or {}).engaged_now, 0) > 0
        return movement(function(f)
            local gain = num(f.enemy_nearest_rim, NAN) - s_rim
            return gain >= 1.5 and (num(f.threat_now_n, 0) < s_thr or engaged or gain >= 3)
        end)
    elseif intent == "regroup" then
        local s_own = num(S.own_nearest_rim, NAN)
        return movement(function(f)
            return s_own - num(f.own_nearest_rim, NAN) >= 2 and num(f.own_within3, 0) >= 1
        end)
    elseif intent == "advance" then
        local s_rim = num(S.enemy_nearest_rim, NAN)
        return movement(function(f)
            return s_rim - num(f.enemy_nearest_rim, NAN) >= 2
        end)
    elseif intent == "take_cover" then
        if num(S.terrain_obscuring, 0) == 1 then
            return {}
        end
        return movement(function(f)
            return num(f.terrain_obscuring, 0) == 1
        end)
    elseif intent == "claim_husk" then
        local s_rim = num(S.husk_rim, NAN)
        movement(function(f)
            local r = num(f.husk_rim, NAN)
            return num(f.husk_in_claim, 0) == 1 or (s_rim - r >= 2 and r <= 3)
        end)
        if #out == 0 and num(S.husk_in_claim, 0) == 1 then
            -- holding the husk it already stands at
            each(function(a)
                return not MOVEISH[I.kind_of(a)]
            end)
        end
        return out
    elseif intent == "guard_ally" then
        local df = ctx.dfeat or {}
        local king = num(df.king_threat_now, 0) > 0 and num(df.is_seeker, 0) == 0
        local s_king = num(S.king_rim, NAN)
        local U = units_by_id()
        local me = U[ctx.unit] or {}
        local wounded = {}
        for _, u in ipairs((ctx.pos or {}).units or {}) do
            if u.owner == ctx.seat and u.id ~= ctx.unit and num(u.hp, 0) > 0 then
                if num(u.hp, 0) / math.max(1, num(u.max_hp, 1)) <= 0.5 then
                    for _, e in ipairs((ctx.pos or {}).units or {}) do
                        if e.owner ~= ctx.seat and num(e.hp, 0) > 0 then
                            if math.sqrt((num(e.x, 0) - num(u.x, 0)) ^ 2 + (num(e.z, 0) - num(u.z, 0)) ^ 2) <= 8 then
                                wounded[#wounded + 1] = u
                                break
                            end
                        end
                    end
                end
            end
        end
        return movement(function(f, a)
            if king and s_king - num(f.king_rim, NAN) >= 2 and num(f.king_rim, NAN) <= 3 then
                return true
            end
            local d = type(a.value) == "table" and a.value.destination or nil
            local x, z = d and (d[1] or d.x), d and (d[3] or d.z)
            if not (x and me.x) then
                return false
            end
            for _, u in ipairs(wounded) do
                local d0 = math.sqrt((u.x - me.x) ^ 2 + (u.z - me.z) ^ 2)
                local d1 = math.sqrt((u.x - x) ^ 2 + (u.z - z) ^ 2)
                if d0 - d1 >= 2 and d1 <= 4.5 then
                    return true
                end
            end
            return false
        end)
    elseif intent == "boosted_attack" then
        if not st.played then
            return plays_of("boost")
        end
        if st.attacked then
            return nil
        end
        return attacks()
    elseif intent == "boosted_move" then
        if st.played then
            return nil
        end
        return plays_of("speed")
    elseif intent == "offensive_spell" then
        if st.played then
            return nil
        end
        plays_of("offense")
        return plays_of("control")
    elseif intent == "support_ally" then
        if st.played then
            return nil
        end
        return plays_of("support")
    elseif intent == "resource_play" then
        if st.played then
            return nil
        end
        return plays_of("resource")
    end
    return nil
end

return I
