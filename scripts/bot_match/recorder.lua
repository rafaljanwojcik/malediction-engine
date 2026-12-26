-- Learned policy, stage 0: the harness's decision record (docs/specs/learned_policy_options.md).
-- The row schema, every feature and the labels: scripts/policy/README.md.
--
-- For every "where does this unit end up" decision a bot seat makes -- the
-- action menu (action_choose_action) of the active unit whenever a move,
-- charge or shift is among the candidates -- one row: the position, every
-- CANDIDATE (the bot's own offered moves / charges / shifts, the raw ones its
-- filters removed, an observation-only fan of legal straight-line moves, and
-- the no-move answers: end / attack / skill / spell / other, the bot's first
-- of each kind), cheap features per candidate, and the candidate played.
-- Plus an outcome trail (round ends, defeats, the result) so Python can label
-- each decision with what followed (scripts/policy/build_table.py).
--
-- Recording must not change play. The wrappers return the bot's own lists
-- untouched (the SAME table). The features are NOT all pure reads: PP.commit
-- (and what it calls) writes the bot's round-scoped memories, and other reads
-- fill caches and the level canary. So the whole feature pass runs inside
-- R.guard_memory (a deep copy of every bot memory swapped in, the bot's own
-- swapped back after), and the harness's terrain counters are restored after
-- it. `python scripts/bot_match.py --purity-check N` proves it: the same games
-- in one process, deterministic, plain / plain / recorded, step by step.
-- The recorder's own time is excluded from the game's deadline (h.excluded).
--
-- The one behaviour switch is EXPLORE (default 0): with probability P a
-- decision's answer list is re-ordered so a recorded candidate goes first
-- (R.EXPLORE_MODES), drawn from this module's own Park-Miller stream (never
-- math.random; at P = 0 no draw is made at all). An engine refusal of the
-- explored answer re-asks the same question: the pick is not re-drawn, the
-- watchdog moves on to the bot's own first answer, and the row records both.
--
-- Also shared with the play console (scripts/play_console/console.lua):
-- R.json and R.position, the console's S119 record encoder and position.
-- No io here: the caller hands an `emit(row)`.

local R = {}

-- ---------------------------------------------------------------------------
-- The S119 record encoder and position (moved from the play console).
-- ---------------------------------------------------------------------------

local function jstr(s)
    return '"'
        .. tostring(s):gsub('[%c"\\]', function(c)
            if c == '"' then
                return '\\"'
            elseif c == "\\" then
                return "\\\\"
            elseif c == "\n" then
                return "\\n"
            end
            return string.format("\\u%04x", c:byte())
        end)
        .. '"'
end

---JSON for one record row (numbers: integers exact, others 3 decimals;
---an empty table is {}; functions / userdata are null).
function R.json(v, depth)
    depth = depth or 0
    local t = type(v)
    if t == "nil" or t == "function" or t == "userdata" or t == "thread" then
        return "null"
    elseif t == "boolean" then
        return tostring(v)
    elseif t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            return "null"
        end
        if v == math.floor(v) and math.abs(v) < 1e15 then
            return string.format("%d", v)
        end
        return string.format("%.3f", v)
    elseif t == "string" then
        return jstr(v)
    end
    if depth > 6 then
        return '"<deep>"'
    end
    local n = 0
    for _ in pairs(v) do
        n = n + 1
    end
    local parts = {}
    if n > 0 and #v == n then
        for i = 1, n do
            parts[i] = R.json(v[i], depth + 1)
        end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(v) do
        if type(v[k]) ~= "function" then
            keys[#keys + 1] = k
        end
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    for _, k in ipairs(keys) do
        parts[#parts + 1] = jstr(k) .. ":" .. R.json(v[k], depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function xz(pos)
    if not pos then
        return nil
    end
    return pos.x or pos[1], pos.z or pos[3]
end
R.xz = xz

function R.names(list)
    local t = {}
    for _, c in ipairs(list or {}) do
        t[#t + 1] = type(c) == "table" and tostring(c.name or c.card_name) or tostring(c)
    end
    return t
end

---The public position, as the deciding seat `me` sees it: every unit, husk
---and both seats' counters; `me`'s own hand by name, the other seat's hand
---as a size only (hidden information never enters a row).
---@param me string "player1"|"player2"
---@return table
function R.position(me)
    local pos = { units = {}, husks = {}, players = {} }
    for uid, u in pairs(State.units or {}) do
        local x, z = xz(u.position)
        local db = CARD_DB[u.card_name or u.name] or {}
        local att = {}
        for _, a in ipairs(u.attachments or {}) do
            att[#att + 1] = type(a) == "table" and tostring(a.name or a.card_name) or tostring(a)
        end
        local eng = false
        if Engagement and Engagement.is_engaged then
            local ok, e = pcall(Engagement.is_engaged, uid)
            eng = ok and e == true
        end
        pos.units[#pos.units + 1] = {
            id = uid,
            owner = u.owner,
            card = u.card_name or u.name,
            x = x,
            z = z,
            hp = u.health,
            max_hp = u.max_health,
            exhausted = u.exhausted == true,
            engaged = eng,
            seeker = db.card_type == "seeker",
            placed = u.position ~= nil,
            attachments = att,
            stats = u.stats,
        }
    end
    table.sort(pos.units, function(a, b)
        return tostring(a.id) < tostring(b.id)
    end)
    for hid, h in pairs(State.husks or {}) do
        local x, z = xz(h.position)
        pos.husks[#pos.husks + 1] = { id = hid, x = x, z = z, active = h.active ~= false }
    end
    table.sort(pos.husks, function(a, b)
        return tostring(a.id) < tostring(b.id)
    end)
    for _, pk in ipairs({ "player1", "player2" }) do
        local pl = State.players[pk] or {}
        pos.players[pk] = {
            mastery = pl.mastery,
            echo = pl.echo,
            hand_size = #(pl.hand or {}),
            deck_size = #(pl.deck or {}),
            discard_size = #(pl.discard or {}),
            seeker = pl.seeker_card,
            legacy = pl.legacy_card,
            -- the deciding seat's own hand only: the opponent's is hidden
            hand = pk == me and R.names(pl.hand) or nil,
        }
    end
    local act = State.current_activation
    pos.round = State.round
    pos.phase = State.current_phase
    pos.initiative = State.initiative_player
    pos.active_unit = act and act.unit_id or nil
    pos.ap = act and (act.ap_remaining or act.ap) or nil
    return pos
end

-- ---------------------------------------------------------------------------
-- The exploration stream: Park-Miller minimal standard (exact in doubles).
-- ---------------------------------------------------------------------------

local PM_M = 2147483647

function R.new_rng(seed)
    local s = math.floor(tonumber(seed) or 1) % (PM_M - 1)
    if s <= 0 then
        s = s + PM_M - 1
    end
    return function()
        s = (s * 16807) % PM_M
        return s / PM_M
    end
end

-- ---------------------------------------------------------------------------
-- Geometry and small reads.
-- ---------------------------------------------------------------------------

local function inches(a, b)
    local ax, az = xz(a)
    local bx, bz = xz(b)
    if not (ax and bx) then
        return math.huge
    end
    return Movement.to_inches(math.sqrt((ax - bx) ^ 2 + (az - bz) ^ 2))
end

local function radius_of(u)
    local ok, r = pcall(Movement.base_radius_of, u)
    return (ok and type(r) == "number") and r or 0.75
end

local function num(v)
    v = tonumber(v)
    if v == nil or v ~= v or v == math.huge or v == -math.huge then
        return nil
    end
    return v
end

local function b01(v)
    return v and 1 or 0
end

local function copy3(p)
    if type(p) ~= "table" then
        return nil
    end
    return { p[1] or p.x, p[2] or p.y or 1, p[3] or p.z }
end

local MOVEISH = { move = true, charge = true, shift = true }

local function act_of(a)
    local v = type(a) == "table" and a.value or nil
    return type(v) == "table" and v.action or nil
end

---The no-move kind of a non-move answer: what the unit does INSTEAD of
---relocating ("end", "attack", "skill", "spell", or "other").
local function no_move_kind(a)
    local v = type(a) == "table" and a.value or nil
    if v == "end" then
        return "end"
    end
    local act = type(v) == "table" and v.action or nil
    if act == "attack" or act == "skill" or act == "spell" then
        return act
    end
    return "other"
end
R.NO_MOVE_KINDS = { "end", "attack", "skill", "spell", "other" }

---Does answer `a` play a card from its seat's hand (a spell, a swift, an item, any card-naming answer)?
function R.plays_card(a)
    local v = type(a) == "table" and a.value or nil
    return type(v) == "table" and (v.action == "spell" or v.card_name ~= nil) or false
end

---The harness record's format version (the game row's `format`): 1 before commit 313b37c, 2 from it, 3 from
---the activation trail (answer / attack / spell / skill / deploy / equip / terrain rows, menu plays, act ids).
R.FORMAT = 3

---Decision types whose answer may name a card from the answering seat's hand openly (a cast, a deploy, an
---equip: the card is shown when it is played). Any other answer naming a card (a bid, a mulligan, a discard,
---a draw choice) is flagged `private` on its answer row: hidden from the other seat.
R.PUBLIC_CARD_TYPES = {
    action_choose_action = true,
    deploy_select = true,
    deploy_equip_select = true,
    deploy_equip_target = true,
}

---A point {x, z} (TTS units) from a position table ({x, y, z} or {x=, z=}), or nil.
local function point_of(p)
    if type(p) ~= "table" then
        return nil
    end
    local x, z = p.x or p[1], p.z or p[3]
    if type(x) == "number" and type(z) == "number" then
        return { x, z }
    end
    return nil
end

---An answer's value as a flat record: its scalars, and its position-like tables as {x, z}; nothing else
---(no functions, no objects, no nested lists).
function R.value_brief(v)
    if type(v) ~= "table" then
        if type(v) == "string" or type(v) == "number" or type(v) == "boolean" then
            return v
        end
        return nil
    end
    local t = {}
    for k, x in pairs(v) do
        local tx = type(x)
        if type(k) == "string" then
            if tx == "string" or tx == "number" or tx == "boolean" then
                t[k] = x
            elseif tx == "table" then
                local p = point_of(x)
                if p then
                    t[k] = p
                end
            end
        end
    end
    return t
end

---The targets of a played spell / used skill as { units = { id ... }, points = { {x, z} ... } } (the engine's
---target tables vary by effect: a list of ids, slot-keyed ids, { unit_id = }, points).
function R.targets_brief(t)
    local units, points, seen = {}, {}, {}
    local function walk(v, depth)
        if depth > 4 then
            return
        end
        if type(v) == "string" then
            if State.units and State.units[v] and not seen[v] then
                seen[v] = true
                units[#units + 1] = v
            end
        elseif type(v) == "table" then
            local p = point_of(v)
            if p and #points < 8 then
                points[#points + 1] = p
                return
            end
            local keys = {}
            for k in pairs(v) do
                keys[#keys + 1] = k
            end
            table.sort(keys, function(a, b)
                return tostring(a) < tostring(b)
            end)
            for _, k in ipairs(keys) do
                walk(v[k], depth + 1)
            end
        end
    end
    walk(t, 0)
    return { units = units, points = points }
end

---A policy seat's modes: `full` plays the model's argmax; `kind` lets the
---model choose the KIND of answer (the bot's own answer of that kind plays it
---when there is one); `spot` keeps the bot's kind and lets the model choose
---among the candidates of that kind.
R.POLICY_MODES = { full = true, kind = true, spot = true }

---The generic fallbacks at the end of the bot's list (bot.lua's "first
---target", "first target (list)", "first option", "first unit", "battlefield
---centre"; kind other: no action): answers for other prompts, never valid at
---an action menu. "first target" was refused on every one of 989 explored
---draws in batch_010..012; the others never reached a draw (they came after
---it), and with it gone "first target (list)" would take its place. None is
---built as a candidate, and an answer of one plays no candidate.
R.DEAD_LABELS = {
    ["first target"] = true,
    ["first target (list)"] = true,
    ["first option"] = true,
    ["first unit"] = true,
    ["battlefield centre"] = true,
}
function R.is_dead_answer(a)
    return type(a) == "table" and R.DEAD_LABELS[a.label] == true and no_move_kind(a) == "other"
end

---The target of a charge answer ("charge <tid>", H.answer_target's read).
local function charge_target(a)
    local lbl = tostring(a and a.label or "")
    local t = lbl:match("^charge (.+)$")
    if t and State.units[t] then
        return t
    end
    return nil
end

-- The observation-only fan (R.WIDE_*): 8 directions x 2 run lengths.
R.WIDE_DIRS = 8
R.WIDE_FRACS = { 1.0, 0.5 }
---Two candidates of the same kind (and charge target) closer than this are
---one candidate (an exact duplicate of an offered one is merged; a raw /
---wide point this near an offered one is that one).
R.DEDUPE_INCHES = 0.75
---A piloted seat's move / charge / shift that is no candidate's exact answer
---is the nearest candidate of the same kind within this many inches;
---farther, it becomes a candidate of its own (source "pilot").
R.PILOT_TOL = 0.5

---May candidate `c` absorb a point of `kind` (and charge `target`)? Only the
---same kind, and a charge only into a charge at the same target.
function R.same_kind(c, kind, target)
    return c.kind == kind and (kind ~= "charge" or c.target == target)
end
---Per-candidate features whose value is 0 most of the time: a 0 is left out
---of the row (build_table.py reads a missing one as 0). Every other feature
---is written when known and missing only when it has no value (nil).
R.ZERO_DEFAULT = {
    "own_within3",
    "own_within6",
    "enemy_within6",
    "enemy_contact",
    "engaged_at",
    "enters_engagement",
    "leaves_engagement",
    "targets_melee",
    "targets_shot",
    "target_best_dmg",
    "target_best_pkill",
    "threat_now_n",
    "threat_now_dmg",
    "threat_next_n",
    "threat_next_dmg",
    "support_now_n",
    "support_now_dmg",
    "support_next_n",
    "terrain_hazardous",
    "terrain_boosting",
    "terrain_obscuring",
    "terrain_other",
    "hazard_stay",
    "husk_in_claim",
    "bot_alone",
    "bot_gain",
    "bot_risk",
    "bot_danger_now",
    "bot_danger_next",
    "ap_after",
    "move_len",
    "threat_now_max",
    "reach_now_n",
    "reach_all_n",
    "lone",
    "husk_enemy_near",
    "husk_own_near",
    "hazard_path",
}
---Explore modes: "grouped" (default) draws a group -- the no-move candidates,
---the bot's offered moves / charges / shifts, everything else (raw + wide)
----- with equal probability among the non-empty ones, then a candidate
---uniformly inside it; "uniform" draws one candidate uniformly.
R.EXPLORE_MODES = { grouped = true, uniform = true }

-- ---------------------------------------------------------------------------
-- The bot-memory guard (B1). Several reads the recorder calls -- PP.commit
-- above all (PP.closing_to_slot -> PP.block_close / PP.block_plan, the joint
-- plan) -- WRITE the bot's memories that outlive a decision (PP.block_mem,
-- PP.close_mem, PP.joint_mem, PP.goal_lock, the evaluator cache, the level
-- canary ...). The bot only writes them at the menus where it asks; the
-- recorder asks at every menu and for points the bot never considers. So the
-- feature pass runs against a deep COPY of every such memory, swapped in for
-- the pass and swapped out after: the bot's own tables are never touched.
--
-- "Every such memory" = every non-function, non-CONSTANT field of the bot's
-- module tables (R.MEMORY_MODULES). Constants are the ALL_CAPS keys (tuning,
-- models, value tables), which no read writes; all bot.lua state is held on
-- these tables (bot.lua keeps no do-block-local caches: measured, the only
-- do-block locals are the module tables themselves). Tables owned by the
-- engine's State (the units, the players, ...) are never copied: a memory
-- that points at them keeps pointing at the very same tables.
-- ---------------------------------------------------------------------------

R.MEMORY_MODULES = { "_PP", "_H", "_M7", "_E", "_M6S1", "_P", "_M5", "_M6S3", "_M6S2", "_M6F2" }

local function is_const(k)
    return type(k) == "string" and k:match("^[A-Z][A-Z0-9_]*$") ~= nil
end

local function deep_copy(v, keep, seen)
    if type(v) ~= "table" or keep[v] then
        return v
    end
    local hit = seen[v]
    if hit then
        return hit
    end
    local c = {}
    seen[v] = c
    for k, x in pairs(v) do
        c[k] = deep_copy(x, keep, seen)
    end
    local mt = getmetatable(v)
    if mt ~= nil then
        setmetatable(c, mt)
    end
    return c
end

---The bot's module tables, by name ("Bot" and Bot._PP ...).
function R.memory_modules()
    local mods = { { name = "Bot", t = Bot } }
    for _, k in ipairs(R.MEMORY_MODULES) do
        if type(Bot[k]) == "table" then
            table.insert(mods, { name = "Bot." .. k, t = Bot[k] })
        end
    end
    return mods
end

---Swap a deep copy of every bot memory in; returns the function that puts
---the bot's own tables (and scalars) back and drops any key the pass added.
---@return function restore
function R.guard_memory()
    local mods = R.memory_modules()
    local is_mod = {}
    for _, m in ipairs(mods) do
        is_mod[m.t] = true
    end
    local keep = { [State] = true, [_G] = true }
    for t in pairs(is_mod) do
        keep[t] = true
    end
    for _, v in pairs(State or {}) do
        if type(v) == "table" then
            keep[v] = true
        end
    end
    for _, coll in ipairs({ State.units, State.husks, State.players }) do
        for _, v in pairs(coll or {}) do
            if type(v) == "table" then
                keep[v] = true
            end
        end
    end
    local saved = {}
    for _, m in ipairs(mods) do
        local s = { t = m.t, had = {} }
        for k, v in pairs(m.t) do
            if type(v) ~= "function" and not is_const(k) and not is_mod[v] then
                s.had[k] = v
            end
        end
        table.insert(saved, s)
    end
    local seen, swaps = {}, {}
    for _, s in ipairs(saved) do
        for k, v in pairs(s.had) do
            if type(v) == "table" then
                table.insert(swaps, { s.t, k, deep_copy(v, keep, seen) })
            end
        end
    end
    for _, w in ipairs(swaps) do
        w[1][w[2]] = w[3]
    end
    return function()
        for _, s in ipairs(saved) do
            local drop = {}
            for k, v in pairs(s.t) do
                if s.had[k] == nil and type(v) ~= "function" and not is_const(k) and not is_mod[v] then
                    table.insert(drop, k)
                end
            end
            for _, k in ipairs(drop) do
                s.t[k] = nil
            end
            for k, v in pairs(s.had) do
                s.t[k] = v
            end
        end
    end
end

-- A deep, order-stable digest of every bot memory the recorder's guard covers
-- (R.memory_modules: every non-function, non-ALL_CAPS field), FLAT: one entry
-- per leaf path ("Bot._PP.block_mem.player1.round" = "3"). Tables the engine's
-- State owns read "<state>", tables a PREVIOUS game's State owned read
-- "<old-state>" (by identity: R.mark_stale before each game), table-keyed
-- entries are counted. Nothing is blanked by name: the purity check and its
-- spec drop exactly the paths that differ between two plain runs at a step.
-- Used by those two only.
R.stale = setmetatable({}, { __mode = "k" })
---(a table deeper than DIGEST_DEPTH, or with more than DIGEST_WIDE entries, is one value)
R.DIGEST_DEPTH = 3
R.DIGEST_WIDE = 32

---Remember the engine's current State tables as a finished game's (call
---before the next game starts; the digest then names them "<old-state>").
function R.mark_stale()
    local function add(t)
        if type(t) == "table" then
            R.stale[t] = true
        end
    end
    for _, v in pairs(State or {}) do
        add(v)
    end
    for _, coll in ipairs({ State.units, State.husks, State.players }) do
        for _, v in pairs(coll or {}) do
            add(v)
        end
    end
end

---@return table { [leaf path] = value string }
function R.memory_digest()
    local state_owned = { [State] = true }
    for _, v in pairs(State) do
        if type(v) == "table" then
            state_owned[v] = true
        end
    end
    for _, u in pairs(State.units or {}) do
        state_owned[u] = true
    end
    local out = {}
    local function leaf(v)
        local t = type(v)
        if t == "number" then
            return string.format("%.9g", v)
        end
        return (t == "function" or t == "userdata") and t or tostring(v)
    end
    -- below R.DIGEST_DEPTH a subtree is one serialised value (the per-tick
    -- memo's snapshot, the terrain search, cached point lists stay one entry)
    local function ser(v, depth, seen)
        if type(v) ~= "table" then
            return leaf(v)
        end
        if state_owned[v] then
            return "<state>"
        end
        if R.stale[v] then
            return "<old-state>"
        end
        if seen[v] or depth > 12 then
            return "<seen>"
        end
        seen[v] = true
        local keys, tkeys = {}, 0
        for k, x in pairs(v) do
            if type(k) == "table" then
                tkeys = tkeys + 1
            elseif type(x) ~= "function" then
                table.insert(keys, k)
            end
        end
        table.sort(keys, function(a, b)
            if type(a) ~= type(b) then
                return type(a) < type(b)
            end
            return a < b
        end)
        local parts = {}
        for _, k in ipairs(keys) do
            table.insert(parts, tostring(k) .. "=" .. ser(v[k], depth + 1, seen))
        end
        seen[v] = nil
        return "{" .. table.concat(parts, ",") .. (tkeys > 0 and ("|tk" .. tkeys) or "") .. "}"
    end
    local function walk(v, path, depth, seen)
        if type(v) ~= "table" then
            out[path] = leaf(v)
            return
        end
        local size = 0
        for _ in pairs(v) do
            size = size + 1
        end
        if (depth >= R.DIGEST_DEPTH or size > R.DIGEST_WIDE) and not (state_owned[v] or R.stale[v]) then
            out[path] = ser(v, depth, {})
            return
        end
        if state_owned[v] then
            out[path] = "<state>"
            return
        end
        if R.stale[v] then
            out[path] = "<old-state>"
            return
        end
        if seen[v] or depth > 8 then
            out[path] = "<seen>"
            return
        end
        seen[v] = true
        local tkeys, n = 0, 0
        for k, x in pairs(v) do
            if type(k) == "table" then
                tkeys = tkeys + 1
            elseif type(x) ~= "function" then
                n = n + 1
                walk(x, path .. "." .. tostring(k), depth + 1, seen)
            end
        end
        out[path .. "#"] = tostring(n) .. (tkeys > 0 and ("|tk" .. tkeys) or "")
        seen[v] = nil
    end
    local mods = R.memory_modules()
    local is_mod = {}
    for _, m in ipairs(mods) do
        is_mod[m.t] = true
    end
    for _, m in ipairs(mods) do
        for k, v in pairs(m.t) do
            if
                type(v) ~= "function"
                and not is_mod[v]
                and not (type(k) == "string" and k:match("^[A-Z][A-Z0-9_]*$"))
                -- the harness's own reads, written by the probe / watchdog
                and k ~= "_watch"
                and k ~= "_last_action"
            then
                walk(v, m.name .. "." .. tostring(k), 0, {})
            end
        end
    end
    return out
end

---The watchdog's key for a decision item -- a copy of bot.lua's local
---_item_key (Bot.tick), so the recorder can tell, from Bot._watch, that the
---watchdog will treat a re-raised menu as the engine refusing its answer.
---spec/policy_stage0_record_spec.lua pins it to Bot._watch.key after a tick.
function R.item_key(item)
    local d = item.decision
    local ty = d and d.type or item.kind
    local parts = { tostring(ty), tostring(item.pk) }
    if d then
        local ctx = type(d.context) == "table" and d.context or {}
        table.insert(parts, tostring(d.unit_id))
        table.insert(parts, tostring(ctx.window_type))
        table.insert(parts, tostring(ctx.unit_id))
        table.insert(parts, tostring(ctx.target_id))
        table.insert(parts, tostring(ctx.kind))
        table.insert(parts, tostring(ctx.ap_budget))
        if ctx.item_name ~= nil then
            table.insert(parts, tostring(ctx.item_name))
        end
    end
    table.insert(parts, Bot.fingerprint())
    return table.concat(parts, "|")
end

-- ---------------------------------------------------------------------------
-- The recorder.
-- ---------------------------------------------------------------------------

---@param o table { emit = fn(row), ids = { run, game, seed, p1, p2 }, explore = P,
---  explore_mode = "grouped"|"uniform", explore_seed = n, world = the harness
---  world (its counters are restored), guard = false to skip the memory guard
---  (a spec's mutation hook only), pilots = { [pk] = name } (the play console),
---  policy = { [pk] = model }, policy_lib = policy.lua, policy_margin = M,
---  policy_mode = "full"|"kind"|"spot" (R.POLICY_MODES) }
---@return table handle { stop, close(res) -> summary, excluded() -> s, pending }
function R.install(o)
    local h = {
        rows = 0,
        decisions = 0,
        cand_counts = {},
        explored = 0,
        dead_dropped = 0, -- R.is_dead_answer candidates not built, over the written rows
        cpu = 0,
        validate_calls = 0,
        los_calls = 0,
        faults = 0,
        last_fault = nil,
        pass_t0 = nil,
    }
    local emit = o.emit
    local ids = o.ids or {}
    local P = tonumber(o.explore) or 0
    local mode = R.EXPLORE_MODES[o.explore_mode or ""] and o.explore_mode or "grouped"
    local rng = (P > 0) and R.new_rng(o.explore_seed or 1) or nil
    local seq = 0
    local pending = setmetatable({}, { __mode = "k" }) -- [decision] = rec
    local held = nil -- the decision row waiting for its landing / activation end
    -- a look-ahead branch is being played: every wrapper passes straight through and nothing is written
    local branching = false
    -- the public trail's claims so far, per seat (the position value V reads them)
    local claim_count = { player1 = 0, player2 = 0 }
    local menu = nil -- open while the menu for the active unit is built
    local PP = Bot._PP
    local H = Bot._H
    -- format 3: the activation trail (answer / attack / spell / skill / deploy / equip / terrain rows and the
    -- menus' plays). Off for a seat that only needs the menus (a policy / look-ahead seat without o.record).
    local full = o.full_trail ~= false
    local act_id, cur_act = 0, nil -- the activations so far; the open one's id
    local ans_n = 0 -- the answer rows so far
    local menus = setmetatable({}, { __mode = "k" }) -- [decision] = { plays = { ... } } (action menus)
    local answered = setmetatable({}, { __mode = "k" }) -- [decision] = the answer row's i (a re-send's)
    local last_cast = {} -- [seat] = { i, card, act }: the last menu answer that cast a spell
    local last_stage = {} -- [seat .. card] = i: the deploy_select answer that staged the card
    local terrain_done = false
    h.loe_calls = 0
    h.plays_calls = 0

    local function next_seq()
        seq = seq + 1
        return seq
    end

    local function out(row)
        if branching then
            return
        end
        row.seq = next_seq()
        row.run = ids.run
        row.game = ids.game
        h.rows = h.rows + 1
        local ok, err = pcall(emit, row)
        if not ok then
            h.faults = h.faults + 1
            h.last_fault = "emit: " .. tostring(err)
        end
    end

    local function fault(where, err)
        h.faults = h.faults + 1
        h.last_fault = where .. ": " .. tostring(err)
    end

    ---The recorder's own time so far (the harness leaves it out of the
    ---game's deadline), including a pass still running.
    function h.excluded()
        return h.cpu + (h.pass_t0 and (os.clock() - h.pass_t0) or 0)
    end

    ---Run recorder work `fn` under the excluded clock (nested calls share the
    ---outermost one). Never the bot's own work: the wrappers call the bot
    ---outside it.
    local function excl(fn, ...)
        if h.pass_t0 then
            return fn(...)
        end
        local t0 = os.clock()
        h.pass_t0 = t0
        h.excl_calls = (h.excl_calls or 0) + 1
        local res = table.pack(pcall(fn, ...))
        h.pass_t0 = nil
        h.cpu = h.cpu + (os.clock() - t0)
        if not res[1] then
            error(res[2], 0)
        end
        return table.unpack(res, 2, res.n)
    end

    out({
        kind = "game",
        -- the record's format: 1 before commit 313b37c (pilot scope, swift rows), 2 from it, 3 from the
        -- activation trail (R.FORMAT)
        format = R.FORMAT,
        -- format 3: the activation trail is written (false: a policy / look-ahead seat's menus only)
        trail = full,
        seed = ids.seed,
        p1 = ids.p1,
        p2 = ids.p2,
        explore = P,
        explore_mode = mode,
        zero_default = R.ZERO_DEFAULT,
        -- the play console: the pilots (free text, e.g. a model name) and their seats
        pilot = ids.pilot,
        pilot_seat = ids.pilot_seat,
        pilots = o.pilots,
    })

    local function flush()
        local r = held
        held = nil
        if r then
            r._rec = nil
            r._play = nil
            out(r)
        end
    end

    -- ---------------- candidates and features ----------------

    local function counters_save()
        local w = o.world
        if not (w and type(w.counters) == "table") then
            return nil
        end
        local c = {}
        for k, v in pairs(w.counters) do
            c[k] = v
        end
        return c
    end

    local function counters_restore(c)
        local w = o.world
        if not (c and w and type(w.counters) == "table") then
            return
        end
        h.los_calls = h.los_calls + ((w.counters.los_calls or 0) - (c.los_calls or 0))
        for k in pairs(w.counters) do
            w.counters[k] = c[k]
        end
        for k, v in pairs(c) do
            w.counters[k] = v
        end
    end

    local piece_tags = {}
    local function tags_of(entry)
        local t = piece_tags[entry]
        if t then
            return t
        end
        t = {}
        for _, name in ipairs({ "Hazardous", "Boosting", "Obscuring" }) do
            local ok, lv = pcall(Terrain._has_skill, entry, name)
            t[name] = ok and lv and true or false
        end
        piece_tags[entry] = t
        return t
    end

    ---Per-candidate features (flat; numbers only). The mover is still in the
    ---snapshot at its old spot (see scripts/policy/README.md).
    local function features(ctx, c)
        local f = {}
        local uid, u, r = ctx.uid, ctx.unit, ctx.r
        local p = c.pos
        local px, pz = p[1], p[3]
        local snap = PP.snapshot()
        local me = snap.by_uid[uid]
        local eps = PP.EPS or 0.05
        local eng_range = Config.ENGAGEMENT_RANGE or 1
        local own_near, own3, own6 = math.huge, 0, 0
        local en_near, en6, contact = math.huge, 0, 0
        -- stage 1 additions (mistakes.md C01 / C02 / C06): enemy reach over the spot, the own
        -- kings (Seeker / relic carrier), the group's centre
        local reach_now, reach_all, king_rim, threat_max = 0, 0, math.huge, 0
        local cx, cz, cn = 0, 0, 0
        local mel_n, shot_n, best_e, best_pk = 0, 0, 0, 0
        local ap_after = c.ap_after or 0
        for _, rec in ipairs(snap.list) do
            if rec.uid ~= uid then
                local rim = PP.rim(rec, px, pz, r)
                if rec.owner == u.owner then
                    own_near = math.min(own_near, rim)
                    own3 = own3 + ((rim <= 3) and 1 or 0)
                    own6 = own6 + ((rim <= 6) and 1 or 0)
                    cx, cz, cn = cx + rec.x, cz + rec.z, cn + 1
                    local okr, tags = pcall(PP.roles, rec.uid)
                    if okr and type(tags) == "table" and tags.king then
                        king_rim = math.min(king_rim, rim)
                    end
                else
                    local reach = math.max(
                        rec.melee_charge or 0,
                        rec.melee_walk or 0,
                        rec.melee or 0,
                        rec.shot or 0,
                        rec.stand_shot or 0
                    )
                    if rim <= reach + 0.001 then
                        reach_all = reach_all + 1
                        if rec.can_act then
                            reach_now = reach_now + 1
                        end
                    end
                    en_near = math.min(en_near, rim)
                    en6 = en6 + ((rim <= 6) and 1 or 0)
                    if PP.near(rec, px, pz, r, eng_range, 0.05) then
                        contact = contact + 1
                    end
                    if me then
                        local key = nil
                        if
                            me.can_melee
                            and rim <= me.melee + eps
                            and (not Bot._loe_on() or PP.loe_xz(p, r, rec.pos, rec.r))
                        then
                            mel_n = mel_n + 1
                            key = (ap_after >= 2) and "c2" or ((ap_after >= 1) and "w1" or nil)
                        end
                        if me.can_shoot and rim <= me.stand_shot + eps then
                            local okl, los = pcall(Movement.has_loe_to_base, p, rec.pos, rec.r)
                            if okl and type(los) == "table" and los.clear then
                                shot_n = shot_n + 1
                                if key == nil then
                                    key = (ap_after >= 2) and "s2" or ((ap_after >= 1) and "s1" or nil)
                                end
                            end
                        end
                        if key then
                            local l = PP.line(snap, me, key, PP.defender({ defender_uid = rec.uid }))
                            if l and l.expected > best_e then
                                best_e, best_pk = l.expected, l.p_kill or 0
                            end
                        end
                    end
                end
            end
        end
        -- format 3: how many enemies have line of effect from their centre to the spot's base (tall terrain is
        -- the only blocker); every placed living enemy, whatever its reach
        if o.loe_count ~= false then
            local loe = 0
            for _, rec in ipairs(snap.list) do
                if rec.uid ~= uid and rec.owner ~= u.owner and rec.pos then
                    h.loe_calls = h.loe_calls + 1
                    local okl, los = pcall(Movement.has_loe_to_base, rec.pos, p, r)
                    if okl and type(los) == "table" and los.clear then
                        loe = loe + 1
                    end
                end
            end
            f.loe_enemies = loe
        end
        f.own_nearest_rim = (own_near < math.huge) and own_near or nil
        f.own_within3 = own3
        f.own_within6 = own6
        f.enemy_nearest_rim = (en_near < math.huge) and en_near or nil
        f.enemy_within6 = en6
        f.enemy_contact = contact
        f.engaged_at = b01(contact > 0)
        f.enters_engagement = b01(contact > 0 and not ctx.engaged)
        f.leaves_engagement = b01(contact == 0 and ctx.engaged)
        f.targets_melee = mel_n
        f.targets_shot = shot_n
        f.target_best_dmg = best_e
        f.target_best_pkill = best_pk
        local t = PP.threats(u.owner, p, r, { defender_uid = uid })
        f.threat_now_n = #t.now
        f.threat_now_dmg = t.sum_now
        f.threat_next_n = #t.next
        f.threat_next_dmg = t.sum_next
        f.survive_now = PP.survival(t.now, tonumber(u.health) or 0)
        for _, l in ipairs(t.now) do
            threat_max = math.max(threat_max, tonumber(l.expected) or 0)
        end
        f.threat_now_max = threat_max
        f.reach_now_n = reach_now
        f.reach_all_n = reach_all
        -- the harness's lone predicate (game.lua K.lone_at): no own unit within 5" rim and the spot in
        -- the straight-line reach of >= 2 enemies that can still act or >= 3 in all
        f.lone = b01(own_near > 5 and (reach_now >= 2 or reach_all >= 3))
        f.king_rim = (king_rim < math.huge) and king_rim or nil
        if cn > 0 then
            f.group_centre_dist = Movement.to_inches(math.sqrt((px - cx / cn) ^ 2 + (pz - cz / cn) ^ 2))
        end
        local s = PP.support(u.owner, p, r, { exclude_uid = uid })
        f.support_now_n = #s.now
        f.support_now_dmg = s.sum_now
        f.support_next_n = #s.next
        if c.kind == "charge" and c.target and me then
            local l = PP.line(snap, me, "ch", PP.defender({ defender_uid = c.target }))
            f.charge_dmg = l and l.expected or 0
            f.charge_pkill = l and l.p_kill or 0
            local tu = State.units[c.target]
            f.charge_target_hp = tu and tonumber(tu.health) or nil
            f.charge_target_cost = tu and CARD_DB[tu.card_name] and tonumber(CARD_DB[tu.card_name].echo_cost) or nil
        end
        local action = c.no_move and "stay" or ((c.kind == "charge") and "charge" or "move")
        local okc, v = pcall(PP.commit, uid, p, action, c.target)
        if okc and type(v) == "table" then
            f.bot_ok = b01(v.ok)
            f.bot_gain = num(v.gain)
            f.bot_risk = num(v.risk)
            f.bot_survive = num(v.survive)
            f.bot_alone = b01(v.alone)
            f.bot_danger_now = num(v.danger_now)
            f.bot_danger_next = num(v.danger_next)
            c.bot_reason = v.reason and tostring(v.reason) or nil
        end
        local near_piece = math.huge
        local on_h, on_b, on_o, on_x = 0, 0, 0, 0
        for _, entry in ipairs(State.terrain_pieces or {}) do
            if type(entry) == "table" and entry.position then
                near_piece = math.min(near_piece, inches(p, entry.position))
                local oko, on = pcall(Bot._hazard_overlap, entry, p, r)
                if oko and on then
                    local tg = tags_of(entry)
                    if tg.Hazardous then
                        on_h = 1
                    end
                    if tg.Boosting then
                        on_b = 1
                    end
                    if tg.Obscuring then
                        on_o = 1
                    end
                    if not (tg.Hazardous or tg.Boosting or tg.Obscuring) then
                        on_x = 1
                    end
                end
            end
        end
        f.terrain_hazardous = on_h
        f.terrain_boosting = on_b
        f.terrain_obscuring = on_o
        f.terrain_other = on_x
        f.terrain_nearest = (near_piece < math.huge) and near_piece or nil
        local okh, hz = pcall(Bot.hazard_at, p, r)
        f.hazard_stay = okh and num(hz) or 0
        -- (C17) the Hazardous damage of getting there (the chord; Bot.hazard_cost's move half)
        if not c.no_move then
            local okm, mv = pcall(Bot.hazard_cost, uid, u.position, nil, p)
            f.hazard_path = okm and num(mv) or 0
        end
        local hr = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
        local okg, husks = pcall(Endgame.get_active_husks)
        local husk_rim = math.huge
        local near_husk = nil
        for _, hid in ipairs((okg and husks) or {}) do
            local hh = State.husks and State.husks[hid]
            if hh and hh.position then
                local rim = inches(p, hh.position) - r - hr
                if rim < husk_rim then
                    husk_rim, near_husk = rim, hh
                end
            end
        end
        f.husk_rim = (husk_rim < math.huge) and husk_rim or nil
        -- (C04 / C05) who stands at the husk nearest the spot: within claim range + 2"
        if near_husk then
            local en_h, own_h = 0, 0
            for _, rec in ipairs(snap.list) do
                if rec.uid ~= uid then
                    local rim = inches(near_husk.position, rec.pos) - rec.r - hr
                    if rim <= (Config.HUSK_CLAIM_RANGE or 1) + 2 then
                        if rec.owner == u.owner then
                            own_h = own_h + 1
                        else
                            en_h = en_h + 1
                        end
                    end
                end
            end
            f.husk_enemy_near = en_h
            f.husk_own_near = own_h
        end
        f.husk_in_claim = b01(husk_rim <= (Config.HUSK_CLAIM_RANGE or 1) + 0.001)
        if ctx.goal_pos then
            f.goal_dist = inches(p, ctx.goal_pos)
            f.goal_progress = inches(u.position, ctx.goal_pos) - f.goal_dist
        end
        f.move_len = c.no_move and 0 or inches(u.position, p)
        -- (no path length: only the wide fan's straight-line check measures one, so it
        -- would name the candidate's source; move_len is the chord for every candidate)
        f.ap_after = ap_after
        for _, k in ipairs(R.ZERO_DEFAULT) do
            if f[k] == 0 then
                f[k] = nil
            end
        end
        return f
    end

    local function unit_relic(uid)
        local x = State.units[uid]
        for _, att in ipairs((x and x.attachments) or {}) do
            local cd = CARD_DB and CARD_DB[att]
            if cd and cd.card_type == "relic" then
                return true
            end
        end
        return false
    end

    ---Decision-level features (the unit and the game; flat).
    local function dfeatures(ctx)
        local u, uid = ctx.unit, ctx.uid
        local own, opp = u.owner, (u.owner == "player1") and "player2" or "player1"
        local f = {}
        local db = CARD_DB[u.card_name] or {}
        local hp = tonumber(u.health) or 0
        local mhp = tonumber(u.max_health) or (u.stats and tonumber(u.stats.hp)) or hp
        f.round = tonumber(State.round) or 0
        f.ap = ctx.ap
        f.hp = hp
        f.hp_frac = (mhp and mhp > 0) and hp / mhp or nil
        f.cost = tonumber(db.echo_cost)
        f.is_seeker = b01(db.card_type == "seeker")
        local okr, reach = pcall(PP.reach, uid)
        if okr and type(reach) == "table" then
            f.spd = reach.spd
            f.rng = reach.rng
            f.melee_reach = reach.melee
            f.charge_reach = reach.melee_charge
        end
        local okd, def = pcall(Combat.effective_stat, uid, "def")
        f.def = okd and num(def) or nil
        f.engaged_now = b01(ctx.engaged)
        -- every role tag PP.roles derives (docs/reference/unit_roles.md), 1 when set
        local okt, tags = pcall(PP.roles, uid)
        if okt and type(tags) == "table" then
            for tg, v in pairs(tags) do
                if v and type(tg) == "string" then
                    f["role_" .. tg] = 1
                end
            end
        end
        local po, pp = State.players[own] or {}, State.players[opp] or {}
        f.mastery_own = tonumber(po.mastery) or 0
        f.mastery_opp = tonumber(pp.mastery) or 0
        f.echo_own = tonumber(po.echo) or 0
        f.echo_opp = tonumber(pp.echo) or 0
        f.hand_own = #(po.hand or {})
        f.hand_opp = #(pp.hand or {})
        local n_own, n_opp, act_opp = 0, 0, 0
        for _, x in pairs(State.units or {}) do
            if x.position and (x.health == nil or x.health > 0) then
                if x.owner == own then
                    n_own = n_own + 1
                elseif x.owner == opp then
                    n_opp = n_opp + 1
                    if not x.exhausted then
                        act_opp = act_opp + 1
                    end
                end
            end
        end
        f.units_own = n_own
        f.units_opp = n_opp
        f.units_opp_unactivated = act_opp
        -- (C02) the own kings' danger now (PP.threats at where they stand), carriers per side
        local king_now, carriers_own, carriers_opp = 0, 0, 0
        for kid, x in pairs(State.units or {}) do
            if x.position and (x.health == nil or x.health > 0) then
                if unit_relic(kid) then
                    if x.owner == own then
                        carriers_own = carriers_own + 1
                    else
                        carriers_opp = carriers_opp + 1
                    end
                end
                if x.owner == own and kid ~= uid then
                    local okk, ktags = pcall(PP.roles, kid)
                    if okk and type(ktags) == "table" and ktags.king then
                        local okq, tk = pcall(PP.threats, own, x.position, radius_of(x), { defender_uid = kid })
                        if okq and type(tk) == "table" then
                            king_now = math.max(king_now, tonumber(tk.sum_now) or 0)
                        end
                    end
                end
            end
        end
        f.king_threat_now = king_now
        f.carriers_own = carriers_own
        f.carriers_opp = carriers_opp
        return f
    end

    ---The AP a no-move answer leaves (end: none; an attack / a skill its
    ---cost; a spell is not an activation action).
    local function no_move_ap_after(kind, a, ap)
        if kind == "end" then
            return 0
        elseif kind == "attack" then
            return math.max(0, ap - (Config.AP_COST_ATTACK or 1))
        elseif kind == "skill" then
            local v = type(a.value) == "table" and a.value or {}
            local def = APSkills and APSkills.DEFINITIONS and v.skill_name and APSkills.DEFINITIONS[v.skill_name]
            return math.max(0, ap - ((def and tonumber(def.ap_cost)) or 1))
        end
        return ap
    end

    ---The key of a card / skill / verb answer at an action menu ("spell:Name", "skill:Name", "relic:button",
    ---"legacy:Name", ...), or nil for a move / charge / shift / attack / end.
    local function play_key(a)
        local v = type(a) == "table" and a.value or nil
        if type(v) ~= "table" or type(v.action) ~= "string" then
            return nil
        end
        local ac = v.action
        if MOVEISH[ac] or ac == "attack" then
            return nil
        end
        if ac == "spell" then
            return v.card_name and ("spell:" .. tostring(v.card_name)) or nil
        elseif ac == "skill" then
            return v.skill_name and ("skill:" .. tostring(v.skill_name)) or nil
        end
        return ac .. ":" .. tostring(v.relic_button or v.legacy_name or v.card_name or v.skill_name or a.label)
    end

    ---Format 3: everything the deciding seat could play at an action menu, each its own entry -- every spell
    ---in its own hand (cost, legal / why not: Spells.can_play_spell), every AP skill the unit has (legal / why
    ---not: APSkills.can_use_skill), and every other verb on the bot's list (relic, legacy, ...); `offered` =
    ---on the bot's own list. Pure reads, run inside the memory guard. The deciding seat's own hand only.
    local function plays_of(pk, uid, list)
        h.plays_calls = h.plays_calls + 1
        local offered = {}
        for _, a in ipairs(list or {}) do
            local k = play_key(a)
            if k and not offered[k] then
                offered[k] = a
            end
        end
        local res = {}
        local pl = State.players[pk] or {}
        local echo = tonumber(pl.echo) or 0
        local seen = {}
        for _, name in ipairs(pl.hand or {}) do
            local cd = CARD_DB and CARD_DB[name]
            if not seen[name] and cd and (cd.card_type == "channel" or cd.card_type == "swift") then
                seen[name] = true
                local okc, cost = pcall(Spells.get_echo_cost, pk, name)
                cost = okc and num(cost) or num(cd.echo_cost)
                local okp, chk = pcall(Spells.can_play_spell, pk, name)
                local legal = okp and type(chk) == "table" and chk.valid == true
                res[#res + 1] = {
                    kind = "spell",
                    card = name,
                    card_type = cd.card_type,
                    cost = cost,
                    affordable = cost ~= nil and cost <= echo,
                    legal = legal,
                    why = (not legal) and (okp and type(chk) == "table" and chk.reason or "error") or nil,
                    offered = offered["spell:" .. name] ~= nil or nil,
                }
            end
        end
        if uid and APSkills and APSkills.DEFINITIONS and EffectRegistry and EffectRegistry.has_skill then
            local names = {}
            for sname in pairs(APSkills.DEFINITIONS) do
                local okh, lv = pcall(EffectRegistry.has_skill, uid, sname)
                if okh and lv then
                    names[#names + 1] = sname
                end
            end
            table.sort(names)
            for _, sname in ipairs(names) do
                local okc, chk = pcall(APSkills.can_use_skill, uid, sname)
                local legal = okc and type(chk) == "table" and chk.valid == true
                seen["skill:" .. sname] = true
                res[#res + 1] = {
                    kind = "skill",
                    skill = sname,
                    ap_cost = num(APSkills.DEFINITIONS[sname].ap_cost),
                    legal = legal,
                    why = (not legal) and (okc and type(chk) == "table" and chk.reason or "error") or nil,
                    offered = offered["skill:" .. sname] ~= nil or nil,
                }
            end
        end
        -- the bot's other verbs (relic / legacy buttons, a granted skill the unit does not own ...): legal by
        -- being listed
        local keys = {}
        for k in pairs(offered) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        for _, k in ipairs(keys) do
            local a = offered[k]
            local v = a.value
            if not (v.action == "spell" and seen[v.card_name]) and not seen[k] then
                res[#res + 1] = {
                    kind = v.action,
                    card = v.card_name,
                    skill = v.skill_name,
                    verb = v.relic_button or v.legacy_name,
                    label = a.label,
                    legal = true,
                    offered = true,
                }
            end
        end
        return res
    end

    ---A copy of a menu's plays with the entry answer `ans` plays marked (`played`); and that entry.
    local function mark_plays(plays, ans)
        local k = play_key(ans)
        local res, hit = {}, nil
        for i, e in ipairs(plays or {}) do
            local c = {}
            for f, x in pairs(e) do
                c[f] = x
            end
            if k and not hit then
                local ek = (e.kind == "spell" and e.card and ("spell:" .. e.card))
                    or (e.kind == "skill" and e.skill and ("skill:" .. e.skill))
                    or (e.kind .. ":" .. tostring(e.verb or e.card or e.skill or e.label))
                if ek == k then
                    c.played = true
                    hit = c
                end
            end
            res[i] = c
        end
        return res, hit
    end

    ---Build the candidate list for a menu `list` of unit `uid`.
    local function build(d, list, capture, keep_empty)
        local uid = capture.uid
        local u = State.units[uid]
        if not (u and u.position) then
            return nil
        end
        local act = State.current_activation
        local ap = tonumber((d.context and d.context.ap) or (act and act.ap)) or 0
        local engaged = false
        if Engagement and Engagement.is_engaged then
            local oke, e = pcall(Engagement.is_engaged, uid)
            engaged = oke and e == true
        end
        local ctx = { uid = uid, unit = u, r = radius_of(u), ap = ap, engaged = engaged }
        local cands = {}
        local function near_existing(p, kind, target, within)
            for _, c in ipairs(cands) do
                if not c.no_move and R.same_kind(c, kind, target) and inches(c.pos, p) < within then
                    return c
                end
            end
            return nil
        end
        local cost = { move = Config.AP_COST_MOVE or 1, shift = Config.AP_COST_SHIFT or 1 }
        local free = Actions and Actions.has_free_move and Actions.has_free_move()
        local function after(kind)
            if kind == "charge" then
                return 0
            end
            if kind == "move" and free then
                return ap
            end
            return math.max(0, ap - (cost[kind] or 1))
        end
        -- 1. the bot's own list, in its order: its moves / charges / shifts
        --    (an exact duplicate merged) and its first answer of each no-move kind
        local no_move = {}
        local dead = 0
        local offer_rank = 0
        for i, a in ipairs(list) do
            local kind = act_of(a)
            if MOVEISH[kind] and type(a.value.destination) == "table" and not a.tried then
                offer_rank = offer_rank + 1
                local p = copy3(a.value.destination)
                local tgt = (kind == "charge") and charge_target(a) or nil
                local dup = near_existing(p, kind, tgt, 1e-3)
                if dup and dup.source == "offered" then
                    dup.aliases = dup.aliases or {}
                    table.insert(dup.aliases, a)
                    dup.duplicates = (dup.duplicates or 0) + 1
                else
                    local c = {
                        kind = kind,
                        source = "offered",
                        pos = p,
                        ans = a,
                        bot_rank = i,
                        offer_rank = offer_rank,
                        label = a.label,
                        target = tgt,
                        ap_after = after(kind),
                    }
                    local w = Bot._walk_goals and Bot._walk_goals[a.value.destination] or nil
                    local e = w and w.entry
                    if type(e) == "table" then
                        c.progress = num(e.progress)
                        c.remaining = num(e.remaining)
                        c.routed = e.routed and true or nil
                        c.retreat = e.retreat and true or nil
                        c.reposition = e.reposition and true or nil
                        c.least_bad = e.least_bad and true or nil
                        c.deny = e.deny and true or nil
                        c.hazard = num(e.hazard)
                    end
                    if w and type(w.goal) == "table" and w.goal.position and not ctx.goal_pos then
                        ctx.goal_pos = copy3(w.goal.position)
                        ctx.goal_kind = tostring(w.goal.kind)
                    end
                    table.insert(cands, c)
                end
            elseif not a.tried and not MOVEISH[kind] then
                local nk = no_move_kind(a)
                if R.is_dead_answer(a) then
                    -- counted where the first of them would have been its kind's (other) candidate:
                    -- at most one per menu, as the old record held at most one
                    if not no_move[nk] and dead == 0 then
                        dead = dead + 1
                    end
                elseif not no_move[nk] then
                    no_move[nk] = {
                        kind = nk,
                        no_move = true,
                        source = "offered",
                        pos = copy3(u.position),
                        ans = a,
                        bot_rank = i,
                        label = a.label,
                        ap_after = no_move_ap_after(nk, a, ap),
                    }
                end
            end
        end
        -- 2. the raw legal moves / charges the bot's filters removed
        for _, e in ipairs(capture.raw or {}) do
            if (e.kind == "move" or e.kind == "charge") and type(e.destination) == "table" then
                local p = copy3(e.destination)
                local same = near_existing(p, e.kind, e.target_id, R.DEDUPE_INCHES)
                if same then
                    same.in_raw = true
                else
                    table.insert(cands, {
                        kind = e.kind,
                        source = "raw",
                        pos = p,
                        target = e.target_id,
                        progress = num(e.progress),
                        remaining = num(e.remaining),
                        routed = e.routed and true or nil,
                        hazard = num(e.hazard),
                        ap_after = after(e.kind),
                    })
                end
                if e.goal and type(e.goal) == "table" and e.goal.position and not ctx.goal_pos then
                    ctx.goal_pos = copy3(e.goal.position)
                    ctx.goal_kind = tostring(e.goal.kind)
                end
            end
        end
        -- 3. the observation-only fan: legal straight-line moves (no search)
        local okf, fz = pcall(Bot.frenzied, uid)
        local frenzied = okf and fz == true
        local oks, sv = pcall(Combat.effective_stat, uid, "spd")
        local spd = (oks and tonumber(sv)) or 0
        local may_move = (ap >= (Config.AP_COST_MOVE or 1) or free)
            and not engaged
            and not frenzied
            and not (act and act.single_minded and act.sm_choice == "attack")
            and type(u.stats) == "table"
            and type(u.stats.spd) == "number"
            and spd > 0
        if may_move then
            local ox, oy, oz =
                u.position[1] or u.position.x, u.position[2] or u.position.y or 1, u.position[3] or u.position.z
            for k = 0, R.WIDE_DIRS - 1 do
                local ang = 2 * math.pi * k / R.WIDE_DIRS
                for _, fr in ipairs(R.WIDE_FRACS) do
                    local run = Movement.to_tts(spd * fr * 0.98)
                    local dest = { ox + math.cos(ang) * run, oy, oz + math.sin(ang) * run }
                    if not near_existing(dest, "move", nil, R.DEDUPE_INCHES) then
                        h.validate_calls = h.validate_calls + 1
                        local okv, v = pcall(Movement.validate_move, uid, dest, { no_search = true })
                        if okv and type(v) == "table" and v.valid == true then
                            table.insert(cands, {
                                kind = "move",
                                source = "wide",
                                pos = dest,
                                path_len = num(v.path_inches),
                                ap_after = after("move"),
                            })
                        end
                    end
                end
            end
        end
        local n_move = #cands
        -- a piloted seat keeps a menu with no movement candidate (keep_empty): every action menu the
        -- pilot answers is a row (scope "pilot_all"); its candidates are the no-move kinds on offer plus
        -- the pilot's own answer when no candidate is it (pilot_choice)
        if n_move == 0 and not keep_empty then
            return nil
        end
        for _, nk in ipairs(R.NO_MOVE_KINDS) do
            if no_move[nk] then
                table.insert(cands, no_move[nk])
            end
        end
        for i, c in ipairs(cands) do
            c.i = i
            c.group = c.no_move and "no_move" or ((c.source == "offered") and "offered" or "other")
        end
        return { ctx = ctx, cands = cands, ap = ap, dead_dropped = dead, no_move_only = n_move == 0 }
    end

    ---The explore draw: { cand, group, prob } (prob of THIS pick given P).
    local function explore_pick(cands)
        if mode == "uniform" then
            local j = math.min(#cands, 1 + math.floor(rng() * #cands))
            return cands[j], "all", P / #cands
        end
        local groups, order = {}, { "no_move", "offered", "other" }
        for _, c in ipairs(cands) do
            groups[c.group] = groups[c.group] or {}
            table.insert(groups[c.group], c)
        end
        local live = {}
        for _, g in ipairs(order) do
            if groups[g] then
                table.insert(live, g)
            end
        end
        local g = live[math.min(#live, 1 + math.floor(rng() * #live))]
        local list = groups[g]
        local j = math.min(#list, 1 + math.floor(rng() * #list))
        return list[j], g, P / #live / #list
    end

    ---The answer that plays candidate `c` from `list` (its own when offered).
    local function answer_for(rec, c, list)
        for _, a in ipairs(list) do
            if a == c.ans then
                return a
            end
        end
        -- a re-asked menu: the same candidate in the new list
        for _, a in ipairs(list) do
            local k = act_of(a)
            if c.no_move then
                if not MOVEISH[k] and no_move_kind(a) == c.kind and a.label == c.label then
                    return a
                end
            elseif
                k == c.kind
                and type(a.value.destination) == "table"
                and inches(c.pos, a.value.destination) < 0.05
            then
                return a
            end
        end
        if c.made then
            return c.made
        end
        local tid, uid = c.target, rec.uid
        local a = {
            value = { action = c.kind, destination = copy3(c.pos) },
            label = "explore " .. c.kind .. (tid and (" " .. tostring(tid)) or ""),
        }
        if c.kind == "charge" then
            a.before = function()
                Bot._charge_plan = { unit_id = uid, target_id = tid }
            end
        end
        c.made = a
        return a
    end

    local function reorder(list, first)
        local out_list = { first }
        for _, a in ipairs(list) do
            if a ~= first then
                table.insert(out_list, a)
            end
        end
        return out_list
    end

    ---The answers for candidates `front` (in that order), then the rest of
    ---the bot's `list` in its own order.
    local function reorder_many(rec, list, front)
        local out_list, used = {}, {}
        for _, c in ipairs(front) do
            local a = answer_for(rec, c, list)
            if a and not used[a] then
                used[a] = true
                table.insert(out_list, a)
            end
        end
        for _, a in ipairs(list) do
            if not used[a] then
                table.insert(out_list, a)
            end
        end
        return out_list
    end

    ---The order a re-asked menu must keep: the explore pick, then the
    ---policy's order, as the first list had them.
    local function front_of(rec)
        local front = {}
        if rec.explored then
            table.insert(front, rec.cands[rec.explore_pick])
        end
        for _, c in ipairs(rec.policy_order or {}) do
            if not (rec.explored and c.i == rec.explore_pick) then
                table.insert(front, c)
            end
        end
        return front
    end

    -- Stage 1: a seat played by a learned scorer (o.policy[pk] = a prepared
    -- scripts/bot_match/policy.lua model). Every candidate is scored; the
    -- answers go in score order (ties: the candidate list's order), then the
    -- bot's own list -- so a refused pick falls back down the score order and
    -- then to the bot. A no-move candidate plays the bot's own first answer
    -- of its kind. Runs inside the recorder's pass: the excluded clock.
    local Pol = o.policy_lib
    -- (D) the policy mode (R.POLICY_MODES): what the model decides
    local pmode = o.policy_mode or "full"
    assert(R.POLICY_MODES[pmode], "unknown policy mode " .. tostring(pmode))
    local policy_stats = {
        mode = pmode,
        decisions = 0,
        differ = 0,
        overrides = 0,
        fallbacks = 0,
        faults = 0,
        picks = {}, -- the kind of the candidate the seat put first, per decision
        picks_by_ap = {}, -- the same per AP at the menu: "2" (2 or more), "1", "0"
        kind_changes = {}, -- "<bot's first kind>-><played kind>", overrides that changed the kind
        blocked = {}, -- "<bot's kind>><model's kind>": kind-mode overrides refused by o.policy_kind_allow
    }
    -- (C) the seat overrides the bot's own first answer only when the deciding candidate's score beats
    -- the bot pick's by at least this margin (0: always)
    local margin = tonumber(o.policy_margin) or 0
    -- (E) kind mode only: the transitions "<bot's kind>><played kind>" an override may make (nil: any)
    local kind_allow = nil
    if type(o.policy_kind_allow) == "table" then
        kind_allow = {}
        for _, t in ipairs(o.policy_kind_allow) do
            kind_allow[t] = true
        end
    end
    h.policy_stats = policy_stats

    ---The candidate a mode plays, and the candidate whose score the margin reads.
    local function mode_pick(rec, list, order, bot_c)
        local top = order[1]
        if pmode == "full" then
            return top, top
        end
        local bk = bot_c and bot_c.kind
        if pmode == "spot" then
            for _, c in ipairs(order) do
                if c.kind == bk then
                    return c, c
                end
            end
            return bot_c, bot_c
        end
        -- kind: the argmax's kind; the bot's own first answer when that is its kind, else the bot's
        -- best answer of that kind, else the model's best candidate of that kind (the argmax)
        if top.kind == bk then
            return bot_c, top
        end
        for _, a in ipairs(list) do
            if not a.tried then
                local c = rec.cands[rec.chosen_of(a)]
                if c and c.kind == top.kind and c.policy_score ~= nil then
                    return c, top
                end
            end
        end
        return top, top
    end

    local function apply_policy(rec, list)
        local model = o.policy and o.policy[rec.pk]
        if not (model and Pol) then
            return false
        end
        local ok, err = pcall(function()
            -- every live candidate scored by the seat's model (a composite: heads, then the ranker);
            -- the filtered ones (Pol.is_dead) get no score and are never played
            local scores = Pol.score_all(model, rec.cands, rec.dfeat or {})
            local order = {}
            for i, c in ipairs(rec.cands) do
                c.policy_score = scores[i]
                if scores[i] ~= nil then
                    table.insert(order, c)
                end
            end
            assert(#order > 0, "no candidate to score")
            table.sort(order, function(a, b)
                if a.policy_score ~= b.policy_score then
                    return a.policy_score > b.policy_score
                end
                return a.i < b.i
            end)
            rec.policy_pick = order[1].i
            local first = nil
            for _, a in ipairs(list) do
                if not a.tried then
                    first = a
                    break
                end
            end
            rec.bot_pick = first and rec.chosen_of(first) or 0
            local bot_c = rec.cands[rec.bot_pick]
            local pick, gate = mode_pick(rec, list, order, bot_c)
            rec.policy_on = true
            rec.policy_override = pick ~= nil
                and pick ~= bot_c
                and (bot_c == nil or bot_c.policy_score == nil or gate.policy_score - bot_c.policy_score >= margin)
            if rec.policy_override and pmode == "kind" and kind_allow and bot_c and pick.kind ~= bot_c.kind then
                local key = tostring(bot_c.kind) .. ">" .. tostring(pick.kind)
                if not kind_allow[key] then
                    -- a transition not in the list: the bot's first answer plays
                    policy_stats.blocked[key] = (policy_stats.blocked[key] or 0) + 1
                    rec.policy_override = false
                end
            end
            rec.policy_play = rec.policy_override and pick.i or rec.bot_pick
            if not rec.policy_override then
                rec.policy_order = nil -- under the margin: the bot plays its own list
            elseif pmode == "full" then
                rec.policy_order = order -- a refusal falls down the score order, then to the bot
            else
                rec.policy_order = { pick } -- a refusal falls back to the bot's own list
            end
            local played = rec.policy_override and pick or bot_c
            local pk = played and played.kind or "none"
            policy_stats.picks[pk] = (policy_stats.picks[pk] or 0) + 1
            local ap = tonumber(rec.ap) or 0
            local apk = (ap >= 2) and "2" or ((ap >= 1) and "1" or "0")
            local by = policy_stats.picks_by_ap[apk] or {}
            policy_stats.picks_by_ap[apk] = by
            by[pk] = (by[pk] or 0) + 1
            if rec.policy_override and bot_c and pick.kind ~= bot_c.kind then
                local key = tostring(bot_c.kind) .. "->" .. tostring(pick.kind)
                policy_stats.kind_changes[key] = (policy_stats.kind_changes[key] or 0) + 1
            end
        end)
        if not ok then
            policy_stats.faults = policy_stats.faults + 1
            fault("policy", err)
            rec.policy_order = nil
            return false
        end
        policy_stats.decisions = policy_stats.decisions + 1
        if rec.policy_pick ~= rec.bot_pick then
            policy_stats.differ = policy_stats.differ + 1
        end
        if rec.policy_override then
            policy_stats.overrides = policy_stats.overrides + 1
        end
        return true
    end

    -- ---------------- the intent seat (o.intent[pk]) ----------------
    -- At the first action menu of each activation of the seat's unit: the model's inputs (intent.lua
    -- I.inputs, the grammar of scripts/policy/intent_features.py), its class probabilities, the intent; at
    -- every menu of that activation the bot's answers consistent with it (I.consistent), the first of them
    -- in the bot's own order played first. None consistent: the bot's own answer (a fallback). Mode `plan`
    -- keeps the intent for the activation, `replan` predicts again at every menu.
    local IN, IV = o.intent_lib, o.intent_value_lib
    local in_stats = {
        activations = 0, -- activations the intent was predicted for
        menus = 0,
        -- activations whose first menu had no movement candidate (the prediction waits for one that has)
        waited = 0,
        predicted = {}, -- the intent predicted, per activation (and per menu in replan)
        below_p = 0, -- predictions under min_p (the bot plays)
        not_allowed = 0, -- predicted intents outside the allow list (the bot plays)
        constrained = {}, -- menus the intent constrained, per intent
        consistent = {}, -- of those, menus with a consistent answer, per intent
        fallbacks = 0, -- constrained menus with none consistent: the bot's own answer
        overrides = 0, -- menus where the played answer is not the bot's first
        faults = 0,
    }
    h.intent_stats = in_stats
    local in_act = {} -- [seat] = the open activation's intent state
    local rnd_seen = { round = nil } -- [owner] = activations started this round (uact)

    local function bump(t, k)
        t[k] = (t[k] or 0) + 1
    end

    local function intent_predict(cfg, rec, st)
        local pos = rec.position or {}
        local mn = {
            seat = rec.pk,
            unit = rec.uid,
            round = State.round,
            dfeat = rec.dfeat,
            candidates = rec.cands,
            position = pos,
        }
        local opp = (rec.pk == "player1") and "player2" or "player1"
        local ctx = {
            claims = { own = claim_count[rec.pk] or 0, opp = claim_count[opp] or 0 },
            own_done = math.max(0, (rnd_seen[rec.pk] or 0) - 1),
            opp_done = rnd_seen[opp] or 0,
        }
        local zero = {}
        for _, k in ipairs(R.ZERO_DEFAULT) do
            zero[k] = true
        end
        local f = IN.inputs(mn, ctx, cfg.tags, zero, IV)
        local p, best = IN.probs(cfg.model, f, Pol)
        st.intent, st.p = cfg.model.classes[best], p[best]
        if cfg.debug then
            -- the model's inputs as it read them (NaN: missing, written as null) and its probabilities
            local x = {}
            for _, name in ipairs(cfg.model.features) do
                local v = f[name]
                if v == nil and name:sub(1, 7) == "d_role_" then
                    v = 0
                end
                x[name] = (type(v) == "number" and v == v) and v or nil
            end
            rec.intent_debug = { f = x, p = p, classes = cfg.model.classes, no_move_only = rec.no_move_only or nil }
        end
        bump(in_stats.predicted, st.intent)
        st.active = true
        if (tonumber(cfg.min_p) or 0) > st.p then
            in_stats.below_p = in_stats.below_p + 1
            st.active = false
        elseif cfg.allow and not cfg.allow[st.intent] then
            in_stats.not_allowed = in_stats.not_allowed + 1
            st.active = false
        end
    end

    ---@return table|nil the reordered list, or nil (the bot's own)
    local function apply_intent(rec, list)
        local cfg = o.intent and o.intent[rec.pk]
        if not (cfg and IN and IV and Pol) then
            return nil
        end
        local ok, res = pcall(function()
            local st = in_act[rec.pk]
            if not (st and st.act == cur_act and st.uid == rec.uid) then
                st = { act = cur_act, uid = rec.uid, st = {} }
                in_act[rec.pk] = st
            end
            -- the intent is predicted at the activation's first menu WITH a movement candidate, the menu the
            -- training rows are built from (study12 / study13: the first in-scope menu); an earlier menu
            -- without one (engaged, 0 AP ...) leaves the bot alone, and so does an activation with none
            if not st.predicted then
                if rec.no_move_only then
                    if not st.waited then
                        st.waited = true
                        in_stats.waited = in_stats.waited + 1
                    end
                    return nil
                end
                st.predicted = true
                in_stats.activations = in_stats.activations + 1
                -- the stay spot at that menu: the end candidate's features
                for _, c in ipairs(rec.cands) do
                    if c.kind == "end" then
                        st.S = c.f
                    end
                end
                if not st.S then
                    for _, c in ipairs(rec.cands) do
                        if c.no_move then
                            st.S = c.f
                            break
                        end
                    end
                end
                in_stats.menus = in_stats.menus + 1
                intent_predict(cfg, rec, st)
            else
                in_stats.menus = in_stats.menus + 1
                if cfg.mode == "replan" then
                    intent_predict(cfg, rec, st)
                end
            end
            rec.intent = st.intent
            -- the activation so far, as the executor reads it (written to the row)
            rec.intent_moved = st.st.moved or nil
            if not st.active then
                return nil
            end
            local by_ans = {}
            for _, c in ipairs(rec.cands) do
                if c.ans then
                    by_ans[c.ans] = c
                end
                for _, a in ipairs(c.aliases or {}) do
                    by_ans[a] = c
                end
            end
            local cons = IN.consistent(st.intent, {
                list = list,
                feat = function(a)
                    local c = by_ans[a]
                    return c and c.f or nil
                end,
                S = st.S or {},
                st = st.st,
                pos = rec.position,
                seat = rec.pk,
                unit = rec.uid,
                dfeat = rec.dfeat,
                tags = cfg.tags,
            })
            if cons == nil then
                return nil
            end
            bump(in_stats.constrained, st.intent)
            if #cons == 0 then
                in_stats.fallbacks = in_stats.fallbacks + 1
                rec.intent_fallback = true
                return nil
            end
            bump(in_stats.consistent, st.intent)
            local bot_first = nil
            for _, a in ipairs(list) do
                if not a.tried then
                    bot_first = a
                    break
                end
            end
            local pick = cons[1]
            rec.intent_ans = pick
            if pick ~= bot_first then
                in_stats.overrides = in_stats.overrides + 1
                rec.intent_override = true
                return reorder(list, pick)
            end
            return nil
        end)
        if not ok then
            in_stats.faults = in_stats.faults + 1
            fault("intent", res)
            return nil
        end
        return res
    end

    ---The intent seat's activation state after a delivered answer (moved / played / attacked).
    local function intent_note(rec, ans)
        local st = in_act[rec.pk]
        if not (st and st.uid == rec.uid and st.act == cur_act and IN) then
            return
        end
        local k = IN.kind_of(ans)
        if MOVEISH[k] then
            st.st.moved = true
        end
        if k == "attack" or k == "charge" then
            st.st.attacked = true
        end
        if IN.play_classes(o.intent[rec.pk].tags, ans) ~= nil then
            st.st.played = true
        end
    end

    ---(b) Is this menu the engine asking AGAIN because it refused the answer
    ---to the held decision? The watchdog's own test (Bot.tick: the same item
    ---key, and the question followed directly from that answer --
    ---_follows_directly), read from its public state: Bot._watch was written
    ---for the held decision, its key is this item's (R.item_key), and no other
    ---decision was resolved since (State._decision_resolve_count).
    local function refused_again(item)
        local w = Bot._watch
        if not (held and w and held._rec and w.decision == held._rec.decision) then
            return false
        end
        if w.key ~= R.item_key(item) then
            return false
        end
        local now = (State and State._decision_resolve_count) or 0
        if now == w.seq_after then
            return true
        end
        return w.seq_after == w.seq_before
            and now == (w.seq_after or 0) + 1
            and type(w.decision) == "table"
            and w.decision._resolved == true
    end

    -- ---------------- the look-ahead seat (o.lookahead[pk]) ----------------
    -- At each recorded action menu of a look-ahead seat: one snapshot; every selected candidate played to
    -- the end of the unit's activation by the bot's own ticks (both seats answered by the bot), the result
    -- valued by V from the view of the seat to act next (negated when that is the opponent), K dice seeds
    -- averaged for a branch that rolled; the state restored after every branch; the best played, against
    -- the bot's own first answer's branch value by o.policy_margin. leak = "own": the opponent's swift
    -- reactions inside a branch answered "decline" (its hidden hand never consulted for them).
    local LA = o.lookahead
    local Br, Val = o.branch_lib, o.value_lib
    local la_stats = {
        decisions = 0,
        overrides = 0,
        branches = 0,
        branch_s = 0,
        rolled = 0,
        opp_reactions = 0,
        opp_reaction_menus = 0,
        opp_prompts = 0,
        digest_violations = 0,
        kind_changes = {},
        picks = {},
        faults = 0,
        -- depth 2: decisions branched through the opponent's reply, those branches, picks depth 2 changed
        d2_decisions = 0,
        d2_branches = 0,
        d2_changed = 0,
        -- the opponent inside branches: cards played from its hidden hand, its prompts by type
        opp_hand_plays = 0,
        opp_prompt_types = {},
    }
    h.lookahead_stats = la_stats

    local function la_value(seat)
        if State.game_result then
            local m = {}
            for _, pk in ipairs({ "player1", "player2" }) do
                m[pk] = tonumber((State.players[pk] or {}).mastery) or 0
            end
            local other = (seat == "player1") and "player2" or "player1"
            return m[seat] - m[other]
        end
        local cfg = LA[seat]
        local other = (seat == "player1") and "player2" or "player1"
        -- the seat to act next: the active player after the activation (the other seat, unless it has
        -- nothing left to activate)
        local to_act = State.active_player
        if to_act ~= "player1" and to_act ~= "player2" then
            to_act = other
        end
        local opp = (to_act == "player1") and "player2" or "player1"
        local v = Val.value(Pol, cfg.value, R.position(to_act), to_act, {
            own = claim_count[to_act],
            opp = claim_count[opp],
        }, o.seekers or {})
        return (to_act == seat) and v or -v
    end

    h._la_value = la_value -- a spec's view of the valuation (whose view, and the sign)

    local function apply_lookahead(rec, list)
        local cfg = LA and LA[rec.pk]
        -- no look-ahead inside a branch (the branch's own answers come straight from the bot)
        if branching or not (cfg and Br and Val and Pol) then
            return false
        end
        local d, uid, me = rec.decision, rec.uid, rec.pk
        local opp = (me == "player1") and "player2" or "player1"
        -- the bot's own first answer
        local first = nil
        for _, a in ipairs(list) do
            if not a.tried then
                first = a
                break
            end
        end
        rec.bot_pick = first and rec.chosen_of(first) or 0
        local bot_c = rec.cands[rec.bot_pick]
        -- the candidates: everything the bot offered, plus the best N of the fan / raw by the bot's own gain
        local sel, rest = {}, {}
        for _, c in ipairs(rec.cands) do
            if c.source == "offered" or c == bot_c then
                sel[#sel + 1] = c
            else
                rest[#rest + 1] = c
            end
        end
        table.sort(rest, function(a, b)
            local ga = tonumber(a.f and a.f.bot_gain) or -math.huge
            local gb = tonumber(b.f and b.f.bot_gain) or -math.huge
            if ga ~= gb then
                return ga > gb
            end
            return a.i < b.i
        end)
        for k = 1, math.min(cfg.N or 3, #rest) do
            sel[#sel + 1] = rest[k]
        end
        local depth = tonumber(cfg.depth) or 1
        local t0 = os.clock()
        -- the branch values live OUTSIDE the snapshot (a candidate table is restored after every branch)
        local values, values2 = {}, {}
        local ok, err = pcall(function()
            local s0 = Br.take({ o.root_table }, { [la_stats] = true, [values] = true, [values2] = true })
            local d0 = cfg.debug and Br.digest() or nil
            branching = true
            -- the branch's answers: candidate c first at this menu; with leak = "own" at depth 2 the opponent plays
            -- no card from its hidden hand (no spell / swift / card-naming answer while another answer exists)
            local function install(c)
                local orig = h._orig_answers
                Bot.answers = function(it)
                    local l = orig(it)
                    if it and it.decision == d then
                        return reorder(l, answer_for(rec, c, l))
                    end
                    -- (depth 2 only: at depth 1 `own` is unchanged -- the swift reactions alone, below)
                    if cfg.leak == "own" and depth >= 2 and it and it.pk == opp then
                        local kept = {}
                        for _, a in ipairs(l) do
                            if not R.plays_card(a) then
                                kept[#kept + 1] = a
                            end
                        end
                        if #kept > 0 then
                            return kept
                        end
                    end
                    return l
                end
                if cfg.leak == "own" and SpellsSwift then
                    local rc, pc = SpellsSwift.bot_reaction_chooser, SpellsSwift.bot_proactive_chooser
                    SpellsSwift.bot_reaction_chooser = function(pk, ctx, ...)
                        if pk == opp then
                            la_stats.opp_reaction_menus = la_stats.opp_reaction_menus + 1
                            return nil
                        end
                        return rc(pk, ctx, ...)
                    end
                    SpellsSwift.bot_proactive_chooser = function(pk, ctx, ...)
                        if pk == opp then
                            return nil
                        end
                        return pc(pk, ctx, ...)
                    end
                elseif SpellsSwift and SpellsSwift.bot_reaction_chooser then
                    local rc, pc = SpellsSwift.bot_reaction_chooser, SpellsSwift.bot_proactive_chooser
                    SpellsSwift.bot_reaction_chooser = function(pk, ctx, ...)
                        local name = rc(pk, ctx, ...)
                        if pk == opp then
                            la_stats.opp_reaction_menus = la_stats.opp_reaction_menus + 1
                            if type(name) == "string" then
                                la_stats.opp_reactions = la_stats.opp_reactions + 1
                                la_stats.opp_hand_plays = la_stats.opp_hand_plays + 1
                            end
                        end
                        return name
                    end
                    if pc then
                        SpellsSwift.bot_proactive_chooser = function(pk, ctx, ...)
                            local r = table.pack(pc(pk, ctx, ...))
                            if pk == opp and type(r[1]) == "string" then
                                la_stats.opp_hand_plays = la_stats.opp_hand_plays + 1
                            end
                            return table.unpack(r, 1, r.n)
                        end
                    end
                end
                local ra = Bot._act
                Bot._act = function(it, ans, ...)
                    if it and it.pk == opp then
                        la_stats.opp_prompts = la_stats.opp_prompts + 1
                        local ty = tostring(it.decision and it.decision.type or it.kind)
                        la_stats.opp_prompt_types[ty] = (la_stats.opp_prompt_types[ty] or 0) + 1
                        if R.plays_card(ans) then
                            la_stats.opp_hand_plays = la_stats.opp_hand_plays + 1
                        end
                    end
                    return ra(it, ans, ...)
                end
            end
            -- one candidate's value: K dice seeds (averaged only for a branch that rolled); `deep` = depth 2
            local function branch(c, deep)
                local vals = {}
                for k = 1, (cfg.K or 1) do
                    -- the branch's dice: another stream than the real game's continuation (the state, the dice
                    -- position included, is restored before the real answer is played -- with the stream
                    -- un-offset a branch would replay the very dice the real game is about to roll, and the
                    -- seat would choose knowing them). true_dice = the old clairvoyant behaviour, for comparison.
                    if not cfg.true_dice then
                        Br.offset(k)
                    elseif k > 1 then
                        Br.offset(k - 1)
                    end
                    install(c)
                    local draws = Br.RNG.draws
                    Br.play_to_end(uid)
                    if deep then
                        Br.play_to_reply(me)
                        la_stats.d2_branches = la_stats.d2_branches + 1
                    end
                    local rolled = Br.RNG.draws ~= draws
                    vals[#vals + 1] = la_value(me)
                    -- the counters above live in la_stats (outside the snapshot): kept across the restore
                    Br.restore(s0)
                    la_stats.branches = la_stats.branches + 1
                    if rolled then
                        la_stats.rolled = la_stats.rolled + 1
                    else
                        break
                    end
                end
                local sum = 0
                for _, v in ipairs(vals) do
                    sum = sum + v
                end
                return sum / #vals
            end
            for _, c in ipairs(sel) do
                values[c] = branch(c, false)
            end
            if depth >= 2 then
                -- depth 2 for the top M by the depth-1 value, the bot's own answer always among them
                local ranked = {}
                for _, c in ipairs(sel) do
                    ranked[#ranked + 1] = c
                end
                table.sort(ranked, function(a, b)
                    if values[a] ~= values[b] then
                        return values[a] > values[b]
                    end
                    return a.i < b.i
                end)
                local top, inn = {}, {}
                for k = 1, math.min(tonumber(cfg.M) or 3, #ranked) do
                    top[#top + 1] = ranked[k]
                    inn[ranked[k]] = true
                end
                if bot_c and values[bot_c] ~= nil and not inn[bot_c] then
                    top[#top + 1] = bot_c
                end
                for _, c in ipairs(top) do
                    values2[c] = branch(c, true)
                end
            end
            branching = false
            if d0 and Br.digest() ~= d0 then
                la_stats.digest_violations = la_stats.digest_violations + 1
            end
        end)
        branching = false
        -- the value the choice reads: depth 1, or the depth-2 value (only candidates that got one compete)
        local final = (depth >= 2) and values2 or values
        for c, v in pairs(values) do
            c.la_value1 = v
        end
        for c, v in pairs(final) do
            c.la_value = v
            c.policy_score = v
        end
        la_stats.branch_s = la_stats.branch_s + (os.clock() - t0)
        if not ok then
            la_stats.faults = la_stats.faults + 1
            fault("lookahead", err)
            return false
        end
        local function best_of(vals)
            -- the best value; a tie keeps the bot's own first answer (only a strictly better one overrides)
            local b = (bot_c and vals[bot_c] ~= nil) and bot_c or nil
            for _, c in ipairs(sel) do
                if vals[c] ~= nil and (not b or vals[c] > vals[b]) then
                    b = c
                end
            end
            return b
        end
        local best = best_of(final)
        if depth >= 2 then
            la_stats.d2_decisions = la_stats.d2_decisions + 1
            if best ~= best_of(values) then
                la_stats.d2_changed = la_stats.d2_changed + 1
            end
        end
        rec.policy_on = true
        rec.policy_pick = best and best.i or rec.bot_pick
        local margin_ok = best
            and best ~= bot_c
            and (bot_c == nil or final[bot_c] == nil or final[best] - final[bot_c] >= margin)
        rec.policy_override = margin_ok and true or false
        rec.policy_play = rec.policy_override and best.i or rec.bot_pick
        rec.policy_order = rec.policy_override and { best } or nil
        la_stats.decisions = la_stats.decisions + 1
        local played = rec.policy_override and best or bot_c
        local pk = played and played.kind or "none"
        la_stats.picks[pk] = (la_stats.picks[pk] or 0) + 1
        if rec.policy_override then
            la_stats.overrides = la_stats.overrides + 1
            if bot_c and best.kind ~= bot_c.kind then
                local key = tostring(bot_c.kind) .. "->" .. tostring(best.kind)
                la_stats.kind_changes[key] = (la_stats.kind_changes[key] or 0) + 1
            end
        end
        la_stats.candidates = (la_stats.candidates or 0) + #sel
        return true
    end

    local function on_menu(item, list, capture)
        local d = item.decision
        -- (b) the engine refused the answer and asked the same question again:
        -- the same decision, the same row; an explore pick is NOT re-drawn --
        -- it stays first, so the watchdog's next index is the bot's own first.
        if refused_again(item) then
            local rec = held._rec
            pending[d] = rec
            rec.reasked = d
            menus[d] = menus[rec.decision]
            local front = front_of(rec)
            local out_list = (#front > 0) and reorder_many(rec, list, front) or list
            if rec.intent_ans then
                -- the intent's pick first again, so the watchdog's next index is the bot's own first answer
                local was = rec.intent_ans
                for _, a in ipairs(out_list) do
                    if a.label == was.label and R.json(a.value) == R.json(was.value) then
                        return reorder(out_list, a)
                    end
                end
            end
            return out_list
        end
        local saved = counters_save()
        local restore = nil
        local ok, rec = pcall(function()
            if o.guard ~= false then
                restore = R.guard_memory()
            end
            return H.scope(function()
                if full and not branching then
                    local okp, pl = pcall(plays_of, item.pk, capture.uid, list)
                    if okp then
                        menus[d] = { plays = pl }
                    else
                        fault("plays", pl)
                    end
                end
                -- a piloted seat and an intent seat keep every action menu (one without a movement candidate too)
                local keep = (o.pilots and o.pilots[item.pk]) or (o.intent and o.intent[item.pk])
                local b = build(d, list, capture, keep and true or false)
                if not b then
                    return nil
                end
                for _, c in ipairs(b.cands) do
                    local okf, f = pcall(features, b.ctx, c)
                    if okf then
                        c.f = f
                    else
                        c.f = {}
                        c.feature_fault = tostring(f)
                        h.faults = h.faults + 1
                        h.last_fault = "features: " .. tostring(f)
                    end
                end
                b.dfeat = dfeatures(b.ctx)
                b.position = R.position(item.pk)
                return b
            end)
        end)
        if restore then
            local okr, er = pcall(restore)
            if not okr then
                fault("restore", er)
            end
        end
        counters_restore(saved)
        if not ok then
            fault("menu", rec)
            return list
        end
        if not rec then
            return list
        end
        rec.decision = d
        rec.pk = item.pk
        rec.uid = capture.uid
        rec.menu_seq = next_seq()
        pending[d] = rec
        rec.chosen_of = function(a)
            return h.chosen_index(rec, a)
        end
        local by_intent = apply_intent(rec, list)
        if by_intent then
            return by_intent
        end
        if rec.no_move_only or rec.intent_ans then
            -- a piloted seat's menu without a movement candidate: observed only (no policy, no draw); an
            -- intent seat's menu the intent decided (its pick is the bot's own first answer)
            return list
        end
        local played = apply_lookahead(rec, list) or apply_policy(rec, list)
        -- EXPLORE: a recorded candidate goes first (R.EXPLORE_MODES), on top of a policy.
        if not rng or rng() >= P then
            if played then
                return reorder_many(rec, list, front_of(rec))
            end
            return list
        end
        local c, group, prob = explore_pick(rec.cands)
        rec.explored = true
        rec.explore_pick = c.i
        rec.explore_group = group
        rec.explore_prob = prob
        h.explored = h.explored + 1
        if played then
            return reorder_many(rec, list, front_of(rec))
        end
        return reorder(list, answer_for(rec, c, list))
    end

    -- ---------------- delivery: which candidate was played ----------------

    local function row_of(rec)
        local cands = {}
        for i, c in ipairs(rec.cands) do
            cands[i] = {
                i = c.i,
                kind = c.kind,
                no_move = c.no_move,
                source = c.source,
                group = c.group,
                x = c.pos[1],
                z = c.pos[3],
                path_len = c.path_len,
                target = c.target,
                bot_rank = c.bot_rank,
                offer_rank = c.offer_rank,
                label = c.label,
                in_raw = c.in_raw,
                duplicates = c.duplicates,
                progress = c.progress,
                remaining = c.remaining,
                routed = c.routed,
                retreat = c.retreat,
                reposition = c.reposition,
                least_bad = c.least_bad,
                deny = c.deny,
                hazard = c.hazard,
                bot_reason = c.bot_reason,
                policy_score = c.policy_score,
                -- the look-ahead's depth-1 value (at depth 2 the choice reads policy_score, the depth-2 value)
                policy_score1 = c.la_value1,
                feature_fault = c.feature_fault,
                f = c.f,
            }
        end
        local u = State.units[rec.uid]
        local x, z = xz(u and u.position)
        h.decisions = h.decisions + 1
        h.dead_dropped = h.dead_dropped + (rec.dead_dropped or 0)
        table.insert(h.cand_counts, #cands)
        return {
            kind = "decision",
            n = h.decisions,
            menu_seq = rec.menu_seq,
            seed = ids.seed,
            p1 = ids.p1,
            p2 = ids.p2,
            seat = rec.pk,
            level = Bot.level and Bot.level(rec.pk) or nil,
            round = State.round,
            unit = rec.uid,
            card = u and u.card_name,
            from_x = x,
            from_z = z,
            ap = rec.ap,
            goal_kind = rec.ctx.goal_kind,
            position = rec.position,
            dfeat = rec.dfeat,
            candidates = cands,
            chosen = 0,
            explored = rec.explored == true,
            explore_prob = rec.explore_prob,
            post_explore_pick = rec.explore_pick,
            post_explore_group = rec.explore_group,
            policy = rec.policy_on,
            policy_override = rec.policy_override or nil,
            policy_pick = rec.policy_pick,
            policy_play = rec.policy_on and rec.policy_play or nil,
            -- a piloted seat's menu outside the bot scope (no movement candidate: 0 AP, engaged, ...)
            scope = rec.no_move_only and "pilot_all" or nil,
            dead_dropped = (rec.dead_dropped or 0) > 0 and rec.dead_dropped or nil,
            pilot = o.pilots and o.pilots[rec.pk] or nil,
            bot_pick = rec.bot_pick,
            -- the intent seat: the activation's intent at this menu, an override, a fallback (none consistent)
            intent = rec.intent,
            intent_override = rec.intent_override or nil,
            intent_fallback = rec.intent_fallback or nil,
            intent_moved = rec.intent_moved,
            intent_debug = rec.intent_debug,
        }
    end

    local function chosen_index(rec, ans)
        for _, c in ipairs(rec.cands) do
            if c.ans == ans or c.made == ans then
                return c.i
            end
            for _, a in ipairs(c.aliases or {}) do
                if a == ans then
                    return c.i
                end
            end
        end
        local kind = act_of(ans)
        if MOVEISH[kind] and type(ans.value.destination) == "table" then
            for _, c in ipairs(rec.cands) do
                if not c.no_move and c.kind == kind and inches(c.pos, ans.value.destination) < 0.05 then
                    return c.i
                end
            end
            return 0
        end
        if R.is_dead_answer(ans) then
            return 0 -- never a candidate (R.is_dead_answer)
        end
        local nk = no_move_kind(ans)
        for _, c in ipairs(rec.cands) do
            if c.no_move and c.kind == nk and c.label == ans.label then
                return c.i
            end
        end
        for _, c in ipairs(rec.cands) do
            if c.no_move and c.kind == nk then
                return c.i
            end
        end
        return 0
    end

    h.chosen_index = chosen_index

    ---A pilot candidate's features, in the same pass as any other's (guard, scope, counters).
    local function pilot_features(rec, c)
        local saved = counters_save()
        local restore = nil
        local ok, f = pcall(function()
            if o.guard ~= false then
                restore = R.guard_memory()
            end
            return H.scope(function()
                return features(rec.ctx, c)
            end)
        end)
        if restore then
            pcall(restore)
        end
        counters_restore(saved)
        if ok then
            c.f = f
        else
            c.f = {}
            c.feature_fault = tostring(f)
            fault("pilot features", f)
        end
        table.insert(rec.cands, c)
        c.i = #rec.cands
        return c.i
    end

    ---A piloted seat's answer as a candidate: its exact answer, else the
    ---nearest candidate of the same kind within R.PILOT_TOL, else its own spot
    ---added as a candidate (source "pilot", group "other") with its features
    ---computed like any other's (the same pass: guard, scope, counters). A
    ---no-move answer of a kind no candidate has (a skill, spell or attack the
    ---bot did not offer) is added as a no-move candidate of that kind (source
    ---"pilot", group "no_move"); the dead fallback (R.is_dead_answer) never is.
    ---@return number chosen, string match, number|nil inches
    local function pilot_choice(rec, ans)
        local i = chosen_index(rec, ans)
        local kind = act_of(ans)
        if i > 0 then
            return i, "exact", nil
        end
        if not (MOVEISH[kind] and type(ans.value) == "table" and type(ans.value.destination) == "table") then
            local u = State.units[rec.uid]
            if R.is_dead_answer(ans) or not (u and u.position) then
                return 0, "none", nil
            end
            local nk = no_move_kind(ans)
            local c = {
                kind = nk,
                no_move = true,
                source = "pilot",
                group = "no_move",
                pos = copy3(u.position),
                ans = ans,
                label = ans.label,
                ap_after = no_move_ap_after(nk, ans, rec.ap or 0),
            }
            return pilot_features(rec, c), "added", nil
        end
        local dest = copy3(ans.value.destination)
        local best, bd = nil, math.huge
        for _, c in ipairs(rec.cands) do
            if not c.no_move and c.kind == kind then
                local dd = inches(c.pos, dest)
                if dd < bd then
                    best, bd = c, dd
                end
            end
        end
        if best and bd <= R.PILOT_TOL then
            return best.i, "near", bd
        end
        local ap = rec.ap or 0
        local c = {
            kind = kind,
            source = "pilot",
            group = "other",
            pos = dest,
            ans = ans,
            target = (kind == "charge" and Bot._charge_plan and Bot._charge_plan.target_id) or nil,
            ap_after = (kind == "charge") and 0 or math.max(0, ap - 1),
        }
        if kind == "charge" and not c.target then
            -- a raw charge answer names no target: the enemy nearest its landing (so the charge
            -- features exist for it as for every other charge candidate)
            local u = State.units[rec.uid]
            local bt, bd2 = nil, math.huge
            for eid, e in pairs(State.units) do
                if u and e.owner ~= u.owner and e.position then
                    local dd = inches(dest, e.position)
                    if dd < bd2 then
                        bt, bd2 = eid, dd
                    end
                end
            end
            c.target = bt
        end
        return pilot_features(rec, c), "added", (bd < math.huge) and bd or nil
    end

    local function on_act(item, ans)
        if branching then
            return
        end
        local d = item and item.decision
        local rec = d and pending[d]
        if not rec then
            return
        end
        intent_note(rec, ans)
        local piloted = o.pilots and o.pilots[rec.pk]
        if piloted and not (held and held._rec == rec) then
            -- the pilot's own spot, if it is new, joins the candidates before the row is built
            local i, match, dd = pilot_choice(rec, ans)
            rec.pilot_chosen, rec.pilot_match, rec.pilot_match_inches = i, match, dd
        end
        if held and held._rec == rec and (d == rec.decision or d == rec.reasked) then
            -- the same question answered again: the earlier answer was refused
            held.post_refused = held.post_refused or {}
            table.insert(held.post_refused, held.chosen)
            if rec.policy_order then
                policy_stats.fallbacks = policy_stats.fallbacks + 1
            end
            held.chosen = chosen_index(rec, ans)
            held.post_delivered = tostring(ans.label)
            if full and menus[d] then
                held.plays, held._play = mark_plays(menus[d].plays, ans)
            end
            return
        end
        flush()
        local row = row_of(rec)
        row.chosen = chosen_index(rec, ans)
        row.act = cur_act
        if full and menus[d] then
            -- every card / skill / verb on offer at this menu, the played one marked (its targets filled in
            -- when the engine reports the cast: tap on_spell_played / on_skill_used)
            row.plays, row._play = mark_plays(menus[d].plays, ans)
        end
        if piloted then
            row.chosen = rec.pilot_chosen
            row.pilot_match = rec.pilot_match
            row.pilot_match_inches = rec.pilot_match_inches
        end
        row.post_delivered = tostring(ans.label)
        row._rec = rec
        held = row
    end

    -- ---------------- format 3: one answer row per delivered answer ----------------

    ---A deploy_select's options for seat `pk` (its own hand only): every unit it can stage now (the engine's
    ---deployable list, priced), every unit card in hand it cannot afford, the pass ("done"), and what else
    ---the hand holds that could go with a deploy (items, spells: names).
    local function deploy_options(pk, d)
        local pl = State.players[pk] or {}
        local opts, listed = {}, {}
        for _, e in ipairs((d.context and d.context.deployable) or {}) do
            if type(e) == "table" and e.card_name then
                listed[e.card_name] = true
                opts[#opts + 1] = { card = e.card_name, cost = num(e.echo_cost), affordable = true }
            end
        end
        local items, spells = {}, {}
        for _, name in ipairs(pl.hand or {}) do
            local cd = CARD_DB and CARD_DB[name]
            if cd and (cd.card_type == "unit" or cd.card_type == "seeker") and not listed[name] then
                listed[name] = true
                opts[#opts + 1] = { card = name, cost = num(cd.echo_cost), affordable = false }
            elseif cd and cd.card_type == "item" then
                items[#items + 1] = name
            elseif cd and (cd.card_type == "channel" or cd.card_type == "swift") then
                spells[#spells + 1] = name
            end
        end
        opts[#opts + 1] = { card = "done", pass = true, affordable = true }
        local staged = State.deploy_state and State.deploy_state.staged and State.deploy_state.staged[pk]
        return {
            options = opts,
            echo = num(pl.echo),
            staged = staged and #staged or 0,
            hand_items = items,
            hand_spells = spells,
        }
    end

    ---Does the answer's value name a card?
    local function names_card(v)
        if type(v) == "string" then
            return CARD_DB ~= nil and CARD_DB[v] ~= nil
        end
        return type(v) == "table" and type(v.card_name) == "string"
    end

    local function on_answer(item, ans)
        local d = item and item.decision
        local ty = d and d.type or ("turn:" .. tostring(item and item.kind) .. ":" .. tostring(item and item.stage))
        local v = type(ans) == "table" and ans.value or nil
        local vt = type(v) == "table" and v or {}
        local act = State.current_activation
        ans_n = ans_n + 1
        local row = {
            kind = "answer",
            i = ans_n,
            round = State.round,
            phase = State.current_phase,
            seat = item and item.pk,
            pilot = o.pilots and item and o.pilots[item.pk] or nil,
            type = ty,
            -- the open activation's id (none between activations)
            act = act and cur_act or nil,
            unit = act and act.unit_id or nil,
            d_unit = d and d.unit_id or nil,
            label = tostring(ans and ans.label),
            value = R.value_brief(v),
            card = type(vt.card_name) == "string" and vt.card_name or nil,
            skill = vt.skill_name,
            -- (a charge names its target in its label only)
            target = vt.target_id or (vt.action == "charge" and charge_target(ans)) or nil,
            dead = R.is_dead_answer(ans) or nil,
        }
        if d and d.type == "action_choose_action" then
            row.a_kind = (v == "end") and "end" or act_of(ans) or "other"
        end
        local p = point_of(vt.destination) or point_of(vt.position) or point_of(vt.point)
        if p then
            row.x, row.z = p[1], p[2]
        end
        if d then
            -- the same decision answered again: the earlier answer (row `reask`) was refused or re-sent
            row.reask = answered[d]
            answered[d] = ans_n
            local w = Bot._watch
            if w and w.decision == d and type(w.answers) == "table" then
                row.bot_idx = w.idx
                row.n_options = #w.answers
            end
            local rec = pending[d]
            row.menu = rec and rec.menu_seq or nil
            local m = menus[d]
            if m then
                row.plays = mark_plays(m.plays, ans)
            end
            if d.type == "deploy_select" then
                row.deploy = deploy_options(item.pk, d)
                if row.card then
                    last_stage[tostring(item.pk) .. "|" .. row.card] = ans_n
                end
            end
        end
        if names_card(v) and not R.PUBLIC_CARD_TYPES[ty] then
            row.private = true
        end
        if row.a_kind == "spell" and row.card then
            last_cast[item.pk] = { i = ans_n, card = row.card, act = cur_act }
        end
        out(row)
    end

    -- ---------------- wrappers ----------------

    local saved = {}
    local orig_answers = Bot.answers
    saved.answers = orig_answers
    h._orig_answers = orig_answers
    Bot.answers = function(item)
        local d = type(item) == "table" and item.decision or nil
        local is_menu = d
            and d.type == "action_choose_action"
            and State.bot_players
            and State.bot_players[item.pk]
            and menu == nil
        if not is_menu then
            return orig_answers(item)
        end
        local act = State.current_activation
        local uid = (d.context and d.context.unit_id) or (act and act.unit_id)
        local capture = { uid = uid, raw = {} }
        menu = capture
        local ok, list = pcall(orig_answers, item)
        menu = nil
        if not ok then
            error(list, 0)
        end
        if not uid or type(list) ~= "table" then
            return list
        end
        return excl(on_menu, item, list, capture)
    end

    local orig_legal = Bot.legal_actions
    saved.legal = orig_legal
    Bot.legal_actions = function(uid, opts)
        local res = orig_legal(uid, opts)
        local cap = menu
        if cap and uid == cap.uid and type(res) == "table" then
            pcall(excl, function()
                for _, e in ipairs(res) do
                    if type(e) == "table" and (e.kind == "move" or e.kind == "charge") then
                        table.insert(cap.raw, {
                            kind = e.kind,
                            destination = copy3(e.destination),
                            target_id = e.target_id,
                            progress = e.progress,
                            remaining = e.remaining,
                            routed = e.routed,
                            hazard = e.hazard,
                            goal = type(e.goal) == "table"
                                    and { position = copy3(e.goal.position), kind = e.goal.kind }
                                or nil,
                        })
                    end
                end
            end)
        end
        return res
    end

    local orig_act = Bot._act
    saved.act = orig_act
    Bot._act = function(item, ans, ...)
        local ok, err = pcall(excl, on_act, item, ans)
        if not ok then
            fault("act", err)
        end
        if full and not branching then
            local oka, erra = pcall(excl, on_answer, item, ans)
            if not oka then
                fault("answer", erra)
            end
        end
        return orig_act(item, ans, ...)
    end

    -- the outcome trail, off the engine's own events (no listener added)
    local function units_brief()
        local t = {}
        for uid, u in pairs(State.units or {}) do
            if u.position and (u.health == nil or u.health > 0) then
                t[#t + 1] = { id = uid, owner = u.owner, card = u.card_name, hp = u.health }
            end
        end
        table.sort(t, function(a, b)
            return tostring(a.id) < tostring(b.id)
        end)
        return t
    end

    local function seats_brief()
        local m = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            local pl = State.players[pk] or {}
            m[pk] = { mastery = pl.mastery or 0, echo = pl.echo or 0, hand = #(pl.hand or {}) }
        end
        return m
    end

    local last_attack = nil

    local function worth_of(card)
        local ok, v = pcall(Combat.defeat_mastery, card)
        return ok and tonumber(v) or nil
    end

    local function unit_carries_relic(uid)
        local u = State.units[uid]
        for _, att in ipairs((u and u.attachments) or {}) do
            local cd = CARD_DB and CARD_DB[att]
            if cd and cd.card_type == "relic" then
                return true
            end
        end
        return false
    end

    ---Format 3: the board's terrain, once per game (public): every piece's card, owner, centre, radius,
    ---footprint bounds, skills (name, level) and Hazardous / Boosting / Obscuring flags, and its regions
    ---(kind and polygon, TTS units).
    local function terrain_row()
        if terrain_done or not full then
            return
        end
        terrain_done = true
        local pieces = {}
        for i, e in ipairs(State.terrain_pieces or {}) do
            if type(e) == "table" then
                local c = point_of(e.position) or {}
                local skills = {}
                for _, s in ipairs(e.skills or {}) do
                    if type(s) == "table" then
                        skills[#skills + 1] = { name = s.name, level = s.level }
                    else
                        skills[#skills + 1] = { name = tostring(s) }
                    end
                end
                local regions = {}
                for _, rg in ipairs(e.regions or {}) do
                    local pts = {}
                    for _, q in ipairs(rg.polygon or {}) do
                        pts[#pts + 1] = { q[1], q[2] }
                    end
                    regions[#regions + 1] = { kind = rg.kind, polygon = pts }
                end
                local fb = type(e.footprint) == "table" and e.footprint.bounds or nil
                local tg = tags_of(e)
                pieces[#pieces + 1] = {
                    i = i,
                    card = e.card_name,
                    owner = e.owner ~= "" and e.owner or nil,
                    x = c[1],
                    z = c[2],
                    radius = num(e.radius),
                    bounds = fb and { fb.min_x, fb.min_z, fb.max_x, fb.max_z } or nil,
                    skills = skills,
                    hazardous = tg.Hazardous or nil,
                    boosting = tg.Boosting or nil,
                    obscuring = tg.Obscuring or nil,
                    regions = regions,
                }
            end
        end
        out({ kind = "terrain", round = State.round, pieces = pieces })
    end

    ---The terrain piece (its index in State.terrain_pieces) a base at `p` of radius `r` overlaps, or nil.
    local function piece_at(p, r)
        for i, entry in ipairs(State.terrain_pieces or {}) do
            if type(entry) == "table" and entry.position then
                local oko, on = pcall(Bot._hazard_overlap, entry, p, r)
                if oko and on then
                    return i
                end
            end
        end
        return nil
    end

    ---Format 3: one unit entering the battlefield (on_unit_deployed): where -- "zone" (its seat's deployment
    ---zone), "ambush" (a Concealing piece outside the zone), "reinforcement" (round 2+, beside an own unit
    ---from an earlier round), or the source when it is not the deploy phase (spell_deploy, necromancy,
    ---call_spellbound) -- the piece it stands on, the anchor of a reinforcement, and the deploy_select answer
    ---that staged it.
    local function deploy_row(a)
        local u = State.units[a.unit_id]
        local pos = a.position or (u and u.position)
        local pt = point_of(pos) or {}
        local r = u and radius_of(u) or 0.75
        local owner = a.owner or (u and u.owner)
        local where = a.source
        local zone = Bridge and Bridge._zone_id_for and Bridge._zone_id_for(owner) or nil
        local home = false
        if zone and pos and Movement.is_in_deployment_zone then
            local okz, inz = pcall(Movement.is_in_deployment_zone, pos, zone)
            home = okz and inz == true
        end
        local anchor, anchor_rim = nil, nil
        if a.source == "deploy_phase" or a.source == nil then
            if home then
                where = "zone"
            else
                local okc, conc = false, false
                if Terrain and Terrain.concealing_deploy_ok and pos then
                    okc, conc = pcall(Terrain.concealing_deploy_ok, pos, r)
                end
                if okc and conc == true then
                    where = "ambush"
                elseif (tonumber(State.round) or 1) >= 2 then
                    where = "reinforcement"
                else
                    where = "other"
                end
            end
        end
        if where == "reinforcement" and pos then
            local best = math.huge
            for oid, x in pairs(State.units or {}) do
                if oid ~= a.unit_id and x.owner == owner and x.position and not x.deployed_this_round then
                    local rim = inches(pos, x.position) - r - radius_of(x)
                    if rim < best then
                        best, anchor = rim, oid
                    end
                end
            end
            anchor_rim = anchor and best or nil
        end
        local pl = State.players[owner] or {}
        out({
            kind = "deploy",
            round = State.round,
            phase = State.current_phase,
            act = cur_act,
            unit = a.unit_id,
            owner = owner,
            card = a.card_name,
            source = a.source,
            where = where,
            x = pt[1],
            z = pt[2],
            piece = pos and piece_at(pos, r) or nil,
            anchor = anchor,
            anchor_rim = anchor_rim,
            staged = last_stage[tostring(owner) .. "|" .. tostring(a.card_name)],
            echo_after = num(pl.echo),
        })
    end

    local function tap(name, a, b)
        if full and not branching and type(a) == "table" then
            -- S301: a spell's attack (Rebounding Throw, Trial of Stone's swings) fires the record-only
            -- on_spell_attack_result; the same row, with `source` naming it
            if name == "on_attack_result" or name == "on_spell_attack_result" then
                local res = type(a.result) == "table" and a.result or {}
                local au = State.units[a.attacker_id]
                out({
                    kind = "attack",
                    round = State.round,
                    act = cur_act,
                    seat = au and au.owner or nil,
                    attacker = a.attacker_id,
                    target = a.target_id,
                    attack_type = a.attack_type,
                    result = res.result_type,
                    damage = num(res.damage),
                    die = num(res.die_value),
                    total = num(res.total),
                    def = num(res.def),
                    source = (name == "on_spell_attack_result") and a.source or nil,
                })
            elseif name == "on_attachment_swapped" then
                -- S301: the deploy-phase swap, one row per card moved (relics included: they fire no
                -- on_item_equipped, so this is the only record of a relic's new carrier)
                local fu, tu = State.units[a.from_unit], State.units[a.to_unit]
                out({
                    kind = "swap",
                    round = State.round,
                    phase = State.current_phase,
                    seat = a.owner,
                    card = a.name,
                    card_type = a.card_type,
                    from_unit = a.from_unit,
                    from_card = fu and fu.card_name or nil,
                    to_unit = a.to_unit,
                    to_card = tu and tu.card_name or nil,
                })
            elseif name == "on_spell_played" then
                local pk = a.player_key
                local tg = R.targets_brief(a.targets)
                local lc = last_cast[pk]
                local link = nil
                if lc and not lc.used and lc.card == a.card_name and lc.act == cur_act then
                    link, lc.used = lc.i, true
                end
                if held and held.seat == pk and held._play and held._play.card == a.card_name then
                    held._play.targets = tg
                    held._play = nil
                end
                out({
                    kind = "spell",
                    round = State.round,
                    phase = State.current_phase,
                    act = cur_act,
                    seat = pk,
                    card = a.card_name,
                    card_type = a.card_type,
                    reactive = a.reactive or nil,
                    targets = tg,
                    answer = link,
                })
            elseif name == "on_skill_used" then
                local u = State.units[a.unit_id]
                local tg = R.targets_brief(a.targets)
                if held and held.unit == a.unit_id and held._play and held._play.skill == a.skill_name then
                    held._play.targets = tg
                    held._play = nil
                end
                out({
                    kind = "skill",
                    round = State.round,
                    act = cur_act,
                    unit = a.unit_id,
                    seat = u and u.owner or nil,
                    skill = a.skill_name,
                    level = a.level,
                    targets = tg,
                })
            elseif name == "on_unit_deployed" then
                terrain_row()
                deploy_row(a)
            elseif name == "on_item_equipped" then
                out({
                    kind = "equip",
                    round = State.round,
                    phase = State.current_phase,
                    act = cur_act,
                    unit = a.unit_id,
                    owner = a.owner,
                    item = a.item_name,
                    reason = a.reason,
                })
            elseif name == "on_placement_complete" then
                terrain_row()
            end
        end
        if name == "on_move_resolved" and type(a) == "table" then
            if held and a.unit_id == held.unit and not a.granted and held.post_landed_x == nil then
                local x, z = xz(a.destination)
                held.post_landed_x, held.post_landed_z = x, z
                held.post_landed_charge = a.charge and true or nil
                held.post_landed_shift = a.shift and true or nil
            end
        elseif name == "on_activation_end" and type(a) == "table" then
            if held and a.unit_id == held.unit then
                flush()
            end
            if not branching then
                cur_act = nil
            end
        elseif name == "on_unit_defeated" and type(a) == "table" then
            if held and a.unit_id == held.unit then
                held.post_died_in_activation = true
            end
            out({
                kind = "defeat",
                round = State.round,
                unit = a.unit_id,
                owner = a.owner,
                card = a.card_name,
                killer_owner = a.killer_owner,
                -- stage 1 unit trail: the killing unit (when the engine names one), the mastery
                -- the defeat gives the opponent (Combat.defeat_mastery: the unit's cost), a carrier
                killer = a.killer_id,
                worth = worth_of(a.card_name),
                carrier = unit_carries_relic(a.unit_id) or nil,
            })
        elseif name == "on_activation_start" and type(a) == "table" then
            last_attack = nil
            if not branching then
                local au = State.units[a.unit_id]
                if rnd_seen.round ~= State.round then
                    rnd_seen = { round = State.round }
                end
                if au and au.owner then
                    rnd_seen[au.owner] = (rnd_seen[au.owner] or 0) + 1
                end
                act_id = act_id + 1
                cur_act = act_id
                terrain_row()
            end
            local u = State.units[a.unit_id]
            if u then
                out({
                    kind = "uact",
                    act = act_id,
                    round = State.round,
                    unit = a.unit_id,
                    owner = u.owner,
                    worth = worth_of(u.card_name),
                    max_hp = tonumber(u.max_health) or (u.stats and tonumber(u.stats.hp)) or nil,
                    hp = tonumber(u.health),
                })
            end
        elseif (name == "on_attack_result" or name == "on_spell_attack_result") and type(a) == "table" then
            last_attack = { attacker = a.attacker_id, target = a.target_id }
        elseif name == "on_damage_dealt" and type(a) == "table" then
            local t = State.units[a.target_id]
            -- dealt BY a unit only when the last attack in this activation was at this target;
            -- anything else (terrain, spells, auras, free hits the engine reports without an
            -- attack result) is damage taken with no dealer
            local by = (last_attack and last_attack.target == a.target_id) and last_attack.attacker or nil
            out({
                kind = "dmg",
                round = State.round,
                target = a.target_id,
                owner = t and t.owner,
                amount = tonumber(a.amount) or 0,
                by = by,
                t_worth = t and worth_of(t.card_name),
                t_max_hp = t and (tonumber(t.max_health) or (t.stats and tonumber(t.stats.hp))) or nil,
            })
        elseif name == "on_relic_claimed" and type(a) == "table" then
            if a.owner and claim_count[a.owner] then
                claim_count[a.owner] = claim_count[a.owner] + 1
            end
            -- S301: the claiming unit's card, the relic and the husk (Endgame.claim_relic's payload)
            local cu = State.units[a.unit_id]
            out({
                kind = "claim",
                round = State.round,
                unit = a.unit_id,
                card = cu and cu.card_name or nil,
                relic = a.relic_name,
                husk = a.husk_id,
                owner = a.owner,
                points = Config.RELIC_CLAIM_MASTERY_BONUS or 10,
            })
        elseif name == "on_phase_change" and a == "end_phase" and b == "refresh" then
            flush()
            out({
                kind = "round_end",
                round = (tonumber(State.round) or 1) - 1,
                seats = seats_brief(),
                units = units_brief(),
            })
        end
    end

    local fires = { "fire", "fire_ordered", "fire_async" }
    saved.fires = {}
    for _, fname in ipairs(fires) do
        local orig = Events[fname]
        if type(orig) == "function" then
            saved.fires[fname] = orig
            Events[fname] = function(name, a, b, ...)
                local okt, et = pcall(excl, tap, name, a, b)
                if not okt then
                    fault("tap", et)
                end
                return orig(name, a, b, ...)
            end
        end
    end

    -- A piloted seat's swift reactions and quiet-point swifts are answered by the bot's own silent
    -- choosers (SpellsSwift.bot_reaction_chooser / bot_proactive_chooser): who answers is unchanged; each
    -- call for a piloted seat is recorded as a row of kind "swift" (what was on offer, what was answered).
    local function swift_names(list)
        local t = {}
        for _, x in ipairs(type(list) == "table" and list or {}) do
            t[#t + 1] = tostring(type(x) == "table" and (x.card_name or x.name) or x)
        end
        return t
    end
    local function wrap_swift(field, proactive)
        local orig = SpellsSwift and SpellsSwift[field]
        if not (o.pilots and type(orig) == "function") then
            return
        end
        saved[field] = orig
        SpellsSwift[field] = function(pk, ctx, ...)
            local res = table.pack(orig(pk, ctx, ...))
            if o.pilots[pk] then
                pcall(excl, function()
                    local c = type(ctx) == "table" and ctx or {}
                    local tc = type(c.trigger_context) == "table" and c.trigger_context or {}
                    out({
                        kind = "swift",
                        round = State.round,
                        seat = pk,
                        pilot = o.pilots[pk],
                        proactive = proactive or nil,
                        window_type = c.window_type,
                        unit = c.unit_id or tc.target_id or tc.unit_id,
                        offered = swift_names(c.available_swifts),
                        answer = type(res[1]) == "string" and res[1] or nil,
                    })
                end)
            end
            return table.unpack(res, 1, res.n)
        end
    end
    wrap_swift("bot_reaction_chooser", false)
    wrap_swift("bot_proactive_chooser", true)

    function h.stop()
        if h.stopped then
            return
        end
        h.stopped = true
        pcall(flush)
        for fname, orig in pairs(saved.fires) do
            Events[fname] = orig
        end
        Bot._act = saved.act
        Bot.legal_actions = saved.legal
        Bot.answers = saved.answers
        for _, field in ipairs({ "bot_reaction_chooser", "bot_proactive_chooser" }) do
            if saved[field] then
                SpellsSwift[field] = saved[field]
            end
        end
    end

    ---Write the result row and return the summary for the game's result.
    function h.close(res)
        h.stop()
        res = res or {}
        pcall(terrain_row)
        out({
            kind = "result",
            seed = ids.seed,
            p1 = ids.p1,
            p2 = ids.p2,
            outcome = res.outcome,
            winner = res.winner,
            reason = res.reason,
            round = res.round,
            mastery = res.mastery,
            seats = seats_brief(),
            units = units_brief(),
            decisions = h.decisions,
        })
        local cc = {}
        local total = 0
        for i, n in ipairs(h.cand_counts) do
            cc[i] = n
            total = total + n
        end
        table.sort(cc)
        local single = 0
        for _, n in ipairs(cc) do
            if n <= 1 then
                single = single + 1
            end
        end
        return {
            rows = h.rows,
            decisions = h.decisions,
            explored = h.explored,
            cand_min = cc[1],
            cand_median = cc[math.max(1, math.floor((#cc + 1) / 2))],
            cand_max = cc[#cc],
            cand_total = total,
            single_candidate = single,
            cpu_s = math.floor(h.cpu * 1000 + 0.5) / 1000,
            validate_calls = h.validate_calls,
            los_calls = h.los_calls,
            faults = h.faults,
            last_fault = h.last_fault,
            dead_dropped = h.dead_dropped,
            answers = ans_n,
            activations = act_id,
            loe_calls = h.loe_calls,
            plays_calls = h.plays_calls,
            policy = (o.policy and policy_stats) or nil,
            lookahead = (o.lookahead and la_stats) or nil,
            intent = (o.intent and in_stats) or nil,
        }
    end

    ---The play console: make sure the piloted seat's menu `item` has its
    ---record before the pilot's answer is delivered (a pilot may answer without
    ---ever asking for the bot's list). The bot's list is built inside the
    ---memory guard, so asking leaves the bot exactly as it was.
    function h.observe(item)
        local d = item and item.decision
        if not d or pending[d] then
            return
        end
        local restore = (o.guard ~= false) and R.guard_memory() or nil
        local ok, err = pcall(Bot.answers, item)
        if restore then
            pcall(restore)
        end
        if not ok then
            fault("observe", err)
        end
    end

    h.pending = pending
    return h
end

return R
