-- GameLog: a readable record of the game, one line per resolved event.
--
-- S193 (online test 2026-12-05, item 6.13): the engine kept no record of past
-- events, and TTS chat cannot be read back (Player.log holds no chat; the chat
-- panel auto-hides). How much damage Retribution sent back in round 2 could not
-- be found out after the fact.
--
-- WHAT IT RECORDS. Mostly by SUBSCRIBING to the engine's own events (priority 5,
-- unowned: after every rules handler, never part of a concurrent-trigger order),
-- so the modules that emit them do not change. Facts with no event are added by
-- a direct `GameLog` call at the one place they happen:
--   * an attack's roll      -- Combat.resolve_attack (not a preview); a free
--                              attack an effect grants is tagged (opts.log_tag:
--                              "Divine Retribution: ...", "Tempest Scepter: ...");
--   * damage landing        -- Combat.apply_damage, at THE health write (before,
--                              after, what a prevention took off, and the
--                              effect's name when the context carries one);
--   * Retribution's reflect -- spells_swift.lua, beside its chat line;
--   * S194, every OTHER health write (a walk of `.health =` in lua/):
--       the Protection skill's absorb (templates.lua) and Martyr's Vexillum's
--       (legacies.lua) -> GameLog.absorb; Soul Sacrifice (spells.lua) and Somber
--       Surrender's sacrifice (spells_swift.lua) -> GameLog.health_lost; a Max
--       Health change (EffectRegistry._sync_max_health) -> GameLog.max_health;
--       Last Wail -> its legacy line (Everlasting Heart since S220: the defeat
--       line, "Everlasting Heart: <unit> ... and returns to <seat>'s hand"). Not logged: a
--       unit leaving play (_hp_silent: its health is moot) and Flow's reload
--       settle of a Last Wail spirit (a restore, not an event). Heals have one
--       writer, Combat.recover_health, whose on_health_recovered line says
--       before -> after and what healed.
--   * S194, the legacies that resolve on the table (legacies.lua, `glog`):
--       Andravon's Protection, Cursed Resolve, Relentless Surge, Call the
--       Fallen, Hammerhaft's Heritage, Liastrum Transmuter, Death's Whisper,
--       Caldera's Fist, Dreadful Command, Warding Insight,
--       Ark's Vision, Runefold Acquisition, Molech's Augury, Chaotic Impulse,
--       Soul Tethering, Last Wail. Essence Burst is named by its damage line,
--       Divine Retribution and Tempest Scepter by their roll lines' tags, and
--       Entrap the Mind is a spell (its cast line).
-- Round changes, and each seat's Echo and Mastery, are read off State whenever
-- a line is added (a few numbers compared: no event, no per-frame work).
--
-- HIDDEN INFORMATION. Every line is public -- both seats may read all of it. A
-- spell is named once it is PLAYED (face up); its targets only when they are
-- units on the board (a card-name target came out of a hand or a deck). A bid
-- card is named only at the reveal (on_card_banished, source "bid"); every
-- other banished card is named as it is banished (on_cards_banished: the banish
-- pile is face up), as is Echoing's echo (Templates.echoing_gain). Draws,
-- peeks, staged cards and the relic inside a husk are never named; nor is a
-- card discarded from the hand to pay an effect (Andravon's Protection,
-- Relentless Surge, Soul Tethering). A card an effect REVEALS is named (Call
-- the Fallen, Ark's Vision, Molech's Augury, Chaotic Impulse; S235: Barter's
-- found item, at its resolution, spells.lua), as is one played
-- from the discard pile (Runefold Acquisition).
--
-- STORAGE. `State.game_log`, an array of { round, phase, text }, bounded to
-- GameLog.MAX entries (trimmed to GameLog.KEEP in one step past the bound).
-- Created by State.init (so a new game and Play Again start empty). It is NOT
-- in State.serialize: that function is also push_undo's snapshot, and a line
-- logged after the snapshot would make every Undo "dirty" (State.undo_is_clean)
-- -- an Undo leaves the log alone and adds a line saying so. The save carries
-- it beside State instead (main.lua onSave/onLoad: GameLog.save / GameLog.load).
-- It is read with rawget/rawset: the agent bridge's mirror traps a read of a
-- State field it was not shipped, and this one never ships (agent_snapshot's
-- State allowlist), so the mirror keeps its own throwaway copy.
--
-- READ PATHS. GameLog.lines(n) / GameLog.text(n) for the bridge
-- (`tts_test_bridge.py exec "return GameLog.text(80)"`), and a TTS Notebook tab
-- "Game log" (everyone's: colour Grey) for the players, newest first, rewritten
-- every GameLog.NOTEBOOK_EVERY new lines and at once at an activation's end, a
-- phase change and the game's end. No timer: a Wait.time per batch moved the
-- headless harness's tick count, and so its games (measured: s104 punisher).

GameLog = {}

GameLog.MAX = 600
GameLog.KEEP = 500
GameLog.SOURCE = "game_log"
GameLog.PRIORITY = 5
GameLog.NOTEBOOK_TITLE = "Game log"
GameLog.NOTEBOOK_LINES = 150
GameLog.NOTEBOOK_EVERY = 5

-- runtime memo (never saved): the log table it belongs to, the round last
-- headed, each seat's last Echo / Mastery; the notebook tab's index and timer.
GameLog._memo = nil
GameLog._nb_index = nil
GameLog._nb_unflushed = 0
GameLog._save_cache = nil

-- =========================================================
-- Storage
-- =========================================================

---The live log (State.game_log), created when missing.
---@return table
function GameLog.entries()
    local st = rawget(_G, "State")
    if type(st) ~= "table" then
        GameLog._orphan = GameLog._orphan or {}
        return GameLog._orphan
    end
    local log = rawget(st, "game_log")
    if type(log) ~= "table" then
        log = {}
        rawset(st, "game_log", log)
    end
    return log
end

local function clean(text)
    return (tostring(text):gsub("[\r\n\t]", " "))
end

local function push(log, text)
    local st = rawget(_G, "State") or {}
    log[#log + 1] = {
        round = tonumber(rawget(st, "round")) or 0,
        phase = tostring(rawget(st, "current_phase") or ""),
        text = clean(text),
    }
    if #log > GameLog.MAX then
        local drop = #log - GameLog.KEEP
        local kept = {}
        for i = drop + 1, #log do
            kept[#kept + 1] = log[i]
        end
        for i = #log, 1, -1 do
            log[i] = nil
        end
        for i, e in ipairs(kept) do
            log[i] = e
        end
    end
end

local SEATS = { "player1", "player2" }

local function seat(pk)
    local b = rawget(_G, "Bridge")
    if type(b) == "table" and type(b.seat_word) == "function" then
        local ok, w = pcall(b.seat_word, pk)
        if ok and type(w) == "string" then
            return w
        end
    end
    return tostring(pk)
end
GameLog.seat = seat

---The memo for `log`, (re)started when the log is a new table (a new game, a load).
local function memo_for(log)
    local m = GameLog._memo
    if not m or m.log ~= log then
        m = { log = log, round = nil, res = nil }
        GameLog._memo = m
    end
    return m
end

local function read_res()
    local st = rawget(_G, "State")
    local players = type(st) == "table" and rawget(st, "players") or nil
    local out = {}
    for _, pk in ipairs(SEATS) do
        local p = type(players) == "table" and players[pk] or nil
        out[pk] = {
            echo = type(p) == "table" and tonumber(p.echo) or nil,
            mastery = type(p) == "table" and tonumber(p.mastery) or nil,
        }
    end
    return out
end

---Lines for each seat's Echo / Mastery that moved since the last look (the
---first look of a log only takes the baseline).
local function note_resources(log, m)
    local now = read_res()
    if m.res then
        for _, pk in ipairs(SEATS) do
            for _, k in ipairs({ "echo", "mastery" }) do
                local a, b = m.res[pk][k], now[pk][k]
                if a ~= nil and b ~= nil and a ~= b then
                    local word = (k == "echo") and "Echo" or "Mastery"
                    push(log, seat(pk) .. ": " .. word .. " " .. tostring(a) .. " -> " .. tostring(b))
                end
            end
        end
    end
    m.res = now
end

---Add one line. Before it: a round header when the round moved, and any Echo /
---Mastery change since the last line; after it, the changes the event's own
---handlers made before this one ran.
---@param text string
---@param flush boolean|nil rewrite the Notebook tab now (a boundary: activation end, phase change, game end)
function GameLog.add(text, flush)
    if type(text) ~= "string" or text == "" then
        return
    end
    local log = GameLog.entries()
    local m = memo_for(log)
    local st = rawget(_G, "State")
    local round = type(st) == "table" and tonumber(rawget(st, "round")) or nil
    if round and m.round ~= round then
        m.round = round
        push(log, "--- Round " .. round .. " ---")
    end
    note_resources(log, m)
    push(log, text)
    note_resources(log, m)
    GameLog._dirty(flush)
end

---GameLog.add for the engine's own call sites: never throws (a fault in a
---line is swallowed, the game goes on).
---@param text string
function GameLog.note(text)
    pcall(GameLog.add, text)
end

---Empty the log (a new game). State.init does the same by giving State a new
---table; this is for a driver.
function GameLog.reset()
    local st = rawget(_G, "State")
    if type(st) == "table" then
        rawset(st, "game_log", {})
    end
    GameLog._memo = nil
    GameLog._save_cache = nil
end

-- =========================================================
-- Read paths
-- =========================================================

local function fmt(e)
    return "R" .. tostring(e.round) .. " " .. tostring(e.phase) .. ": " .. tostring(e.text)
end

---The last `n` lines (all when n is nil), oldest first, as "R<round> <phase>: <text>".
---@param n number|nil
---@return string[]
function GameLog.lines(n)
    local log = GameLog.entries()
    local first = 1
    if tonumber(n) and tonumber(n) >= 0 then
        first = math.max(1, #log - math.floor(tonumber(n)) + 1)
    end
    local out = {}
    for i = first, #log do
        out[#out + 1] = fmt(log[i])
    end
    return out
end

---GameLog.lines(n) joined by newlines.
---@param n number|nil
---@return string
function GameLog.text(n)
    return table.concat(GameLog.lines(n), "\n")
end

-- =========================================================
-- Save / load (beside State: main.lua onSave / onLoad)
-- =========================================================

---The log as one string, "round\tphase\ttext" per line (cheap to encode: one
---JSON string, rebuilt only when the log changed).
---@return string
function GameLog.save()
    local log = GameLog.entries()
    local c = GameLog._save_cache
    if c and c.log == log and c.n == #log and c.last == log[#log] then
        return c.str
    end
    local rows = {}
    for i, e in ipairs(log) do
        rows[i] = tostring(e.round) .. "\t" .. tostring(e.phase) .. "\t" .. tostring(e.text)
    end
    local str = table.concat(rows, "\n")
    GameLog._save_cache = { log = log, n = #log, last = log[#log], str = str }
    return str
end

---Restore what GameLog.save wrote (nothing, or a non-string, leaves the log as
---State.init left it: empty).
---@param str string|nil
function GameLog.load(str)
    if type(str) ~= "string" or str == "" then
        return
    end
    local log = {}
    for row in str:gmatch("[^\n]+") do
        local r, p, t = row:match("^([^\t]*)\t([^\t]*)\t(.*)$")
        if t then
            log[#log + 1] = { round = tonumber(r) or 0, phase = p, text = t }
        end
    end
    while #log > GameLog.MAX do
        table.remove(log, 1)
    end
    local st = rawget(_G, "State")
    if type(st) == "table" then
        rawset(st, "game_log", log)
    end
    -- the loaded game's round is already headed, its resources the baseline
    local m = memo_for(log)
    m.round = type(st) == "table" and tonumber(rawget(st, "round")) or nil
    m.res = read_res()
    GameLog._save_cache = nil
end

-- =========================================================
-- The Notebook tab (players' read path)
-- =========================================================

---Rewrite the "Game log" Notebook tab: the last NOTEBOOK_LINES lines, newest first.
function GameLog.flush_notebook()
    GameLog._nb_unflushed = 0
    -- Live S193: in TTS `Notes` is a CLR userdata and its members are not Lua
    -- "function"s, so type() checks read false there and the tab was never
    -- written. Test presence only, and call through pcall.
    local notes = rawget(_G, "Notes")
    if notes == nil then
        return
    end
    local function member(name)
        local ok, f = pcall(function()
            return notes[name]
        end)
        return ok and f or nil
    end
    if member("editNotebookTab") == nil then
        return
    end
    local lines = GameLog.lines(GameLog.NOTEBOOK_LINES)
    local body = {}
    for i = #lines, 1, -1 do
        body[#body + 1] = lines[i]
    end
    local text = "Newest first. Every resolved event of this game (both seats see the same log).\n\n"
        .. (#body > 0 and table.concat(body, "\n") or "(nothing yet)")
    -- the tab's index: ALWAYS the one getNotebookTabs reports (live S193: tabs are
    -- 0-based there, and addNotebookTab's return value is not that index, so an
    -- edit with it failed silently and the tab never updated)
    local function find_index()
        if member("getNotebookTabs") == nil then
            return nil
        end
        local ok, tabs = pcall(notes.getNotebookTabs)
        for _, t in ipairs(ok and type(tabs) == "table" and tabs or {}) do
            if type(t) == "table" and t.title == GameLog.NOTEBOOK_TITLE then
                return t.index
            end
        end
        return nil
    end
    local params = { title = GameLog.NOTEBOOK_TITLE, body = text, color = "Grey" }
    local idx = GameLog._nb_index or find_index()
    if idx ~= nil then
        params.index = idx
        local ok, done = pcall(notes.editNotebookTab, params)
        if ok and done ~= false then
            GameLog._nb_index = idx
            return
        end
        -- a stale index (tabs moved, a reload): look it up again once
        idx = find_index()
        if idx ~= nil then
            params.index = idx
            local ok2, done2 = pcall(notes.editNotebookTab, params)
            GameLog._nb_index = (ok2 and done2 ~= false) and idx or nil
            return
        end
    end
    if member("addNotebookTab") ~= nil then
        params.index = nil
        pcall(notes.addNotebookTab, params)
        GameLog._nb_index = find_index()
    end
end

---A new line: rewrite the tab every NOTEBOOK_EVERY lines, or now when `flush`.
---@param flush boolean|nil
function GameLog._dirty(flush)
    -- Live S193: Notes is a CLR userdata in TTS, so test presence, not type
    if rawget(_G, "Notes") == nil then
        return
    end
    GameLog._nb_unflushed = (GameLog._nb_unflushed or 0) + 1
    if flush or GameLog._nb_unflushed >= GameLog.NOTEBOOK_EVERY then
        pcall(GameLog.flush_notebook)
    end
end

-- =========================================================
-- Line builders
-- =========================================================

local function unit_name(uid, fallback)
    local st = rawget(_G, "State")
    local u = type(st) == "table" and type(st.units) == "table" and st.units[uid] or nil
    if u and u.card_name then
        return tostring(u.card_name)
    end
    return tostring(fallback or uid)
end
GameLog.unit_name = unit_name

local function xz(p)
    if type(p) ~= "table" then
        return nil, nil
    end
    local x = tonumber(p.x or p[1])
    local z = tonumber(p.z or p[3])
    return x, z
end

local function inches(d)
    local mv = rawget(_G, "Movement")
    if type(mv) == "table" and type(mv.to_inches) == "function" then
        local ok, v = pcall(mv.to_inches, d)
        if ok and tonumber(v) then
            return tonumber(v)
        end
    end
    return d
end

---Unit targets only (a card-name target may be hidden), de-duplicated in order.
local function unit_targets(list)
    local st = rawget(_G, "State")
    local units = type(st) == "table" and type(st.units) == "table" and st.units or {}
    local names, seen = {}, {}
    for _, t in ipairs(type(list) == "table" and list or {}) do
        local tid = type(t) == "table" and (t.unit_id or t.target_id or t.id) or t
        if type(tid) == "string" and units[tid] and not seen[tid] then
            seen[tid] = true
            names[#names + 1] = tostring(units[tid].card_name or tid)
        end
    end
    return names
end

local RESULT_WORDS = {
    hit = "hit",
    graze = "graze",
    crit_hit = "critical hit",
    crit_graze = "critical graze",
    miss = "miss",
}

---The attack line (Combat.resolve_attack, a real attack -- never a preview). Its damage is the ROLL's (POW);
---a skill's bonus (Smite's +5) is added by its caller, so what landed is the damage line's figure.
---@return string|nil
function GameLog.attack_line(attacker_id, target_id, attack_type, r, opts)
    if type(r) ~= "table" then
        return nil
    end
    local kind = type(attack_type) == "string" and attack_type or "attack"
    if type(opts) == "table" and opts.retaliation then
        kind = kind .. (opts.free_hit and ", free hit" or ", retaliation")
    end
    -- S194: a free attack an effect grants says which (Divine Retribution, Tempest Scepter)
    local tag = type(opts) == "table" and type(opts.log_tag) == "string" and (opts.log_tag .. ": ") or ""
    return tag
        .. string.format(
            "%s attacks %s (%s): d20 %s + ACC %s = %s vs DEF %s, %s (rolled damage %s)",
            unit_name(attacker_id),
            unit_name(target_id),
            kind,
            tostring(r.die_value),
            tostring(r.acc),
            tostring(r.total),
            tostring(r.def),
            RESULT_WORDS[r.result_type] or tostring(r.result_type),
            tostring(r.damage)
        )
end

function GameLog.attack(attacker_id, target_id, attack_type, r, opts)
    local t = GameLog.attack_line(attacker_id, target_id, attack_type, r, opts)
    if t then
        GameLog.add(t)
    end
end

---The damage line, at the health write (Combat.apply_damage).
---@param target_id string
---@param amount number what landed (overkill included)
---@param before number health before the write
---@param after number health after it
---@param original number|nil what was asked before preventions / reductions
---@param context table|nil apply_damage's context (source, source_unit_id)
---@return string
function GameLog.damage_line(target_id, amount, before, after, original, context)
    local text = string.format("%s takes %s damage", unit_name(target_id), tostring(amount))
    local orig = tonumber(original)
    if orig and tonumber(amount) and orig > tonumber(amount) then
        text = text .. " (" .. tostring(orig - tonumber(amount)) .. " prevented of " .. tostring(orig) .. ")"
    end
    text = text .. string.format(": %s -> %s", tostring(before), tostring(after))
    return text .. GameLog.cause(context, target_id)
end

---" (what) from <unit>" for a damage or heal line: the effect's name when the
---context carries one (skill_name -- an effect on the table, never a hidden
---card), else its source word; an attack says nothing (the roll line above it does).
---@param context table|nil
---@param self_id string|nil
---@return string
function GameLog.cause(context, self_id)
    if type(context) ~= "table" then
        return ""
    end
    local text = ""
    local src = context.source
    local what = context.skill_name
    if src ~= "attack" then
        if type(what) == "string" and what ~= "" then
            text = text .. " (" .. what .. ")"
        elseif type(src) == "string" then
            text = text .. " (" .. src .. ")"
        end
    end
    local from = context.source_unit_id
    if type(from) == "string" and from ~= self_id then
        text = text .. " from " .. unit_name(from)
    end
    return text
end

---S262: the table cues (lua/cues.lua) see every health LOSS here: the three
---functions below are already called at each of the five places health goes
---down (Combat.apply_damage's write, the Protection and Martyr's Vexillum
---absorbs, Soul Sacrifice and Somber Surrender's sacrifice). First and pcall'd:
---a cue never costs a log line, a log fault never costs a cue.
---@param unit_id string
---@param amount number|nil
---@param context table|nil the damage context (nil for an absorb or a sacrifice)
local function cue_loss(unit_id, amount, context)
    local cues = rawget(_G, "Cues")
    if type(cues) == "table" and type(cues.health_lost) == "function" then
        pcall(cues.health_lost, unit_id, amount, context)
    end
end

function GameLog.damage(target_id, amount, before, after, original, context)
    cue_loss(target_id, amount, context)
    GameLog.add(GameLog.damage_line(target_id, amount, before, after, original, context))
end

---S194: a health write outside Combat.apply_damage that is damage all the
---same (a sacrifice, a cost paid in health): the damage line's shape.
---@param target_id string
---@param before number
---@param after number
---@param why string what did it (an effect on the table)
function GameLog.health_lost(target_id, before, after, why)
    local b, a = tonumber(before), tonumber(after)
    if not b or not a then
        return
    end
    cue_loss(target_id, b - a, nil)
    GameLog.note(
        string.format("%s takes %s damage: %s -> %s (%s)", unit_name(target_id), tostring(b - a), b, a, tostring(why))
    )
end

---S194: an absorb (the Protection skill, Martyr's Vexillum) writes the
---absorber's health directly, inside the original target's damage pipeline.
---@param absorber_id string
---@param target_id string the unit whose damage was taken
---@param amount number what the absorber suffered
---@param before number
---@param after number
---@param label string|nil the effect ("Protection Lv 2", "Martyr's Vexillum")
function GameLog.absorb(absorber_id, target_id, amount, before, after, label)
    cue_loss(absorber_id, amount, nil)
    GameLog.note(
        string.format(
            "%s absorbs %s damage for %s%s: %s -> %s",
            unit_name(absorber_id),
            tostring(amount),
            unit_name(target_id),
            label and (" (" .. tostring(label) .. ")") or "",
            tostring(before),
            tostring(after)
        )
    )
end

---S194: a Max Health change (EffectRegistry._sync_max_health, the one writer
---of max_health after a unit is made: an item with +HP equipped or lost).
function GameLog.max_health(unit_id, old_max, new_max, before, after)
    GameLog.note(
        string.format(
            "%s: max health %s -> %s, health %s -> %s",
            unit_name(unit_id),
            tostring(old_max),
            tostring(new_max),
            tostring(before),
            tostring(after)
        )
    )
end

-- =========================================================
-- Event observers
-- =========================================================

local H = {}
GameLog._H = H

function H.on_phase_change(old, new)
    GameLog.add("Phase: " .. tostring(old) .. " -> " .. tostring(new), true)
end

function H.on_activation_start(p)
    if type(p) == "table" and type(p.unit_id) == "string" then
        local st = rawget(_G, "State")
        local u = type(st) == "table" and st.units and st.units[p.unit_id] or nil
        GameLog.add(seat(u and u.owner) .. " activates " .. unit_name(p.unit_id))
    end
end

function H.on_activation_end(p)
    if type(p) == "table" and type(p.unit_id) == "string" then
        GameLog.add(unit_name(p.unit_id) .. " ends its activation", true)
    end
end

local FORCED = { pull = "is pulled", push = "is pushed", swap = "is swapped", teleport = "is teleported" }

function H.on_move_resolved(p)
    if type(p) ~= "table" or type(p.unit_id) ~= "string" then
        return
    end
    local verb = (p.charge and "charges") or (p.shift and "shifts") or (p.forced and "is moved") or "moves"
    if p.forced and type(p.force_type) == "string" then
        verb = FORCED[p.force_type] or verb
    end
    local ox, oz = xz(p.origin)
    local dx, dz = xz(p.destination)
    local text = unit_name(p.unit_id) .. " " .. verb
    if ox and dx then
        local dist = inches(math.sqrt((dx - ox) ^ 2 + (dz - oz) ^ 2))
        text = text
            .. string.format(
                ' %.1f" from (%.1f, %.1f) to (%.1f, %.1f)',
                dist,
                inches(ox),
                inches(oz),
                inches(dx),
                inches(dz)
            )
    end
    if p.granted then
        text = text .. " (granted)"
    end
    GameLog.add(text)
end

function H.on_damage_prevented(p)
    if type(p) ~= "table" or type(p.target_id) ~= "string" then
        return
    end
    local how = (p.absorbed and "absorbed") or (p.reduced and "reduced to 0") or "prevented"
    GameLog.add(
        string.format("%s: all %s damage %s", unit_name(p.target_id), tostring(p.original_amount or "the"), how)
    )
end

function H.on_health_recovered(p)
    if type(p) == "table" and type(p.unit_id) == "string" then
        -- S194: before -> after, and what healed (the damage line's shape)
        local now, amt = tonumber(p.health), tonumber(p.amount)
        local text = string.format("%s recovers %s health", unit_name(p.unit_id), tostring(p.amount))
        if now and amt then
            text = text .. string.format(": %s -> %s", tostring(now - amt), tostring(now))
        else
            text = text .. " (now " .. tostring(p.health) .. ")"
        end
        GameLog.add(text .. GameLog.cause(p, p.unit_id))
    end
end

function H.on_unit_defeated(p)
    if type(p) ~= "table" or type(p.unit_id) ~= "string" then
        return
    end
    local text = tostring(p.card_name or p.unit_id) .. " (" .. seat(p.owner) .. ") is defeated"
    if type(p.killer_id) == "string" then
        text = text .. " by " .. unit_name(p.killer_id)
    end
    if p.banished then
        text = text .. " and banished"
    elseif p.returns_to_hand then
        -- S220: an Everlasting Heart carrier, defeated; its card returns to hand.
        text = "Everlasting Heart: " .. text .. " and returns to " .. seat(p.hand_owner or p.owner) .. "'s hand"
    end
    GameLog.add(text)
end

function H.on_spell_played(p)
    if type(p) ~= "table" or type(p.card_name) ~= "string" then
        return
    end
    local text = seat(p.player_key) .. " casts " .. p.card_name
    if p.reactive then
        text = text .. " (reaction)"
    elseif p.card_type == "swift" then
        text = text .. " (swift)"
    end
    local names = unit_targets(p.targets)
    if #names > 0 then
        text = text .. " on " .. table.concat(names, ", ")
    end
    -- S199 fix round (F8): the price paid, when Disruptor raised it (the cast door's note)
    if type(p.cost_note) == "string" and p.cost_note ~= "" then
        text = text .. " (" .. p.cost_note .. ")"
    end
    GameLog.add(text)
end

---S276 fix round (A-S2): a held cast's targets, once its held slots are answered (Spells.fire_targets_declared; its
---`on_spell_played` line came at the payment, before them). Only unit targets are named; none, no line.
function H.on_spell_targets_declared(p)
    if type(p) ~= "table" or type(p.card_name) ~= "string" then
        return
    end
    local names = unit_targets(p.targets)
    if #names > 0 then
        local opt = (type(p.option) == "string") and (" (" .. p.option .. ")") or ""
        GameLog.add(seat(p.player_key) .. "'s " .. p.card_name .. opt .. " targets " .. table.concat(names, ", "))
    end
end

function H.on_spell_resolved(p)
    if type(p) == "table" and p.cancelled == true and type(p.card_name) == "string" then
        GameLog.add(seat(p.player_key) .. "'s " .. p.card_name .. " is cancelled")
    end
end

function H.on_skill_used(p)
    if type(p) ~= "table" or type(p.skill_name) ~= "string" or type(p.unit_id) ~= "string" then
        return
    end
    local text = unit_name(p.unit_id) .. " uses " .. p.skill_name
    local names = unit_targets(p.targets)
    if #names > 0 then
        text = text .. " on " .. table.concat(names, ", ")
    end
    GameLog.add(text)
end

function H.on_unit_deployed(p)
    if type(p) ~= "table" or type(p.unit_id) ~= "string" then
        return
    end
    local name = tostring(p.card_name or unit_name(p.unit_id))
    if p.source == "deploy_phase" then
        GameLog.add(seat(p.owner) .. " deploys " .. name)
    else
        GameLog.add(seat(p.owner) .. " brings in " .. name .. " (" .. tostring(p.source) .. ")")
    end
end

function H.on_item_equipped(p)
    if type(p) == "table" and type(p.item_name) == "string" and type(p.unit_id) == "string" then
        GameLog.add(seat(p.owner) .. " equips " .. p.item_name .. " on " .. unit_name(p.unit_id))
    end
end

function H.on_relic_claimed(p)
    if type(p) ~= "table" then
        return
    end
    local text = unit_name(p.unit_id) .. " claims " .. tostring(p.husk_id or "a husk")
    if type(p.relic_name) == "string" then
        text = text .. " and takes " .. p.relic_name
    end
    GameLog.add(text)
end

function H.on_husk_spawned(p)
    -- the relic inside is face down: never named
    if type(p) == "table" then
        GameLog.add("A husk appears (" .. tostring(p.husk_id) .. ")")
    end
end

function H.on_husk_removed(p)
    if type(p) == "table" and type(p.husk_id) == "string" then
        GameLog.add(p.husk_id .. " is removed")
    end
end

function H.on_card_banished(p)
    -- a bid card is banished face up at the reveal: public from here on
    if type(p) == "table" and p.source == "bid" and type(p.card_name) == "string" then
        GameLog.add(seat(p.player_key) .. " bid " .. p.card_name .. " (revealed)")
    end
end

local BANISH_FROM = { discard = "discard pile", deck = "deck", hand = "hand" }

---S215 fix round: the banish seam's event (Spells.note_banished, through State.banish_cards): "<source>: <seat>
---banishes <cards> from <owner>'s discard pile" (or "from the table"). Not for a reload's settle (the load restores a
---state, it is no event at the table) nor for a defeat that banishes (on_unit_defeated already says "... and
---banished"). Bids never come here (their own on_card_banished line).
function H.on_cards_banished(p)
    if type(p) ~= "table" or p.settle or p.defeated or type(p.cards) ~= "table" or #p.cards == 0 then
        return
    end
    local names = {}
    for _, c in ipairs(p.cards) do
        names[#names + 1] = tostring(c)
    end
    local where
    if p.from == "table" then
        where = "the table"
    else
        where = seat(p.owner) .. "'s " .. (BANISH_FROM[p.from] or tostring(p.from or "pile"))
    end
    local text = seat(p.by) .. " banishes " .. table.concat(names, ", ") .. " from " .. where
    if type(p.source) == "string" and p.source ~= "" then
        text = p.source .. ": " .. text
    end
    GameLog.add(text)
end

function H.on_initiative_changed(p)
    if type(p) == "table" and p.new_holder then
        local text = seat(p.new_holder) .. " takes the initiative"
        if p.reason then
            text = text .. " (" .. tostring(p.reason) .. ")"
        end
        GameLog.add(text)
    end
end

function H.on_undo()
    GameLog.add("The last move was undone")
end

function H.on_game_over(p)
    if type(p) == "table" then
        local w = p.winner
        local who = (w == "player1" or w == "player2") and (seat(w) .. " wins") or ("result: " .. tostring(w))
        GameLog.add("Game over: " .. who .. " (" .. tostring(p.reason) .. ")", true)
    end
end

GameLog.EVENTS = {
    "on_phase_change",
    "on_activation_start",
    "on_activation_end",
    "on_move_resolved",
    "on_damage_prevented",
    "on_health_recovered",
    "on_unit_defeated",
    "on_spell_played",
    "on_spell_targets_declared",
    "on_spell_resolved",
    "on_skill_used",
    "on_unit_deployed",
    "on_item_equipped",
    "on_relic_claimed",
    "on_husk_spawned",
    "on_husk_removed",
    "on_card_banished",
    "on_cards_banished",
    "on_initiative_changed",
    "on_undo",
    "on_game_over",
}

---Subscribe the observers (module load; again after an Events.reset). Idempotent.
---They return nothing and never throw: a fault in a line is swallowed, the game goes on.
function GameLog.register()
    local ev = rawget(_G, "Events")
    if type(ev) ~= "table" or type(ev.on) ~= "function" then
        return
    end
    if type(ev.off) == "function" then
        pcall(ev.off, GameLog.SOURCE)
    end
    for _, name in ipairs(GameLog.EVENTS) do
        local fn = H[name]
        ev.on(name, function(...)
            pcall(fn, ...)
        end, { source_id = GameLog.SOURCE, priority = GameLog.PRIORITY, description = "game log" })
    end
end

GameLog.register()
