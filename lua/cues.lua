-- Cues: table cues (S262). Short visual signals on the table and in the HUD for
-- what just happened: a glow round a standee, a rising number or word, the
-- Echo / Mastery figures counting to their new value.
--
-- PURELY COSMETIC. Cues read State and never write it, never raise or answer a
-- decision, never wait on anything the game waits on, and never throw into the
-- engine (every handler is pcall'd, as GameLog's are). The bot's play does not
-- depend on anything here.
--
-- The look was approved by the owner from a live prototype (2026-12-17):
--   glow   three outlines spreading from the standee card's own outline (an
--          upright plane: rotation {90,0,0}, points {x/sc.x, 0, -y/sc.y}) and
--          two rings spreading from the base, 0.8 s, by per-OBJECT vector lines
--   text   a 3DText rising 2.6 over 1.2 s from 1.0 above the unit, alive
--          1.4 s, coloured by BBCode in the value (TextTool.setFontColor does
--          nothing in TTS 2.0), with a dark edge made of four dark copies
--          offset 0.03 behind it (3DText has no outline)
--   HUD    the Echo / Mastery figure counts to its new value in ~0.2 s steps,
--          highlighted (rich text) ~1.6 s, then fades to the line's colour
--          (5 steps of 0.1 s) and is plain again; each time the
--          shown figure changes it pops (sizes 20, 23, 18 over 0.15 s, then
--          normal) by an overlay Text in its cell (owner's design, 2026-12-18)
--
-- WHERE THE CUES COME FROM.
--   * health LOST (damage, an absorb, a sacrifice): Cues.health_lost, called by
--     GameLog.damage / GameLog.absorb / GameLog.health_lost -- the three log
--     calls that sit at each of the five places health goes down. Not the
--     on_damage_dealt event: it fires only after the damage_suffered reaction
--     window and the on_lethal_damage drain (a player prompt can sit between
--     the hit and the event), it carries no damage context (so no crit), and
--     the absorbs and sacrifices never fire it.
--   * a critical hit / graze: the damage write's own context
--     (`context.source_context.attack_result`, set by every attack path from
--     the result AFTER the on_attack_result mutation seam), so the word and
--     the number belong to the same blow by construction.
--   * heal: on_health_recovered (the one heal writer, Combat.recover_health).
--   * defeat: on_unit_defeated (the unit is still on the table: its place is
--     read there). The mastery it pays is Combat.defeat_mastery (half for Gift
--     of Flesh).
--   * a relic carrier's penalty: Cues.relic_penalty, called by
--     Combat.lose_relic_on_defeat at the subtraction with what was really lost
--     (clamped at 0; nothing when 0, nothing when Back for More took the relic
--     first). It rises where the defeat cue rose, after it.
--   * spells: on_spell_played (channel: light blue, swift: orange, on each unit
--     target). items: on_item_equipped. relic claim: on_relic_claimed. An
--     Everkeep Reliquary trade: Cues.relic_taken (phases.lua), a gold glow.
--   * Echo / Mastery: UI_Engine.update hands each seat's figures to
--     Cues.hud_paint, which animates a real change and snaps everything else
--     (first paint, a load, an Undo, a new game, the setup phase).
--
-- SILENT when: switched off (Cues.enabled), the rules engine is off, a Lesson
-- or the old Tutorial runs (they keep their own numbers), the in-TTS test
-- runner runs, or there is no TTS world (busted's mock, the agent bridge's
-- mirror, any headless runner): then nothing is scheduled at all.
--
-- WHO READS A TEXT (Cues.views). Hot seat: one copy facing the seat that reads
-- the table, seen by everyone. Online with two seated humans: one copy per
-- seat, turned to it, each hidden from the other by setInvisibleTo (spectators
-- see Red's); its dark edges share its visibility. Online with one human (a bot
-- or an empty seat opposite): one copy facing that human.
--
-- OBJECTS. The texts are a small pool of 3DText objects, spawned on first use,
-- reused, parked empty under the table between cues and DESTROYED after
-- Cues.POOL_IDLE seconds without a cue, so a save almost never holds one. Each
-- carries the GM note Cues.MARK; Cues.after_load destroys any a save kept.
-- A glow writes [the lines the standee had before] + its own and gives the old
-- lines back when it ends; a save taken mid-glow records those old lines
-- (Cues.save_fields) and the load puts them back.
--
-- One timer loop serves everything (Wait.time every Cues.TICK while anything
-- is alive, stopping itself), with a generation counter against a stale loop.
-- Only GUIDs are kept across ticks; every TTS call is pcall'd.
--
-- Lua 5.2 / MoonSharp: one do-block (the shared top-level local budget),
-- `local x = nil` in loops, no table.unpack.

Cues = {}

do
    local C = Cues

    -- =========================================================
    -- Constants (the prototype's)
    -- =========================================================

    C.SOURCE = "cues"
    C.PRIORITY = 5
    C.MARK = "malediction_table_cue"

    C.TICK = 0.05
    C.GLOW_TIME = 0.8
    ---A glow ends early when its standee moves this far (a defeated model going home).
    C.GLOW_MOVED = 0.5
    C.TEXT_LIFE = 1.4
    C.RISE = 2.6
    C.RISE_TIME = 1.2
    C.TEXT_LIFT = 1.0
    C.TEXT_TOWARD = 0.35
    C.TEXT_TILT = 55
    C.EDGE = 0.03
    ---Seconds between two texts rising from the same unit.
    C.STAGGER = 0.9
    ---The number after its CRIT word.
    C.CRIT_LEAD = 0.45
    C.POOL_IDLE = 3
    C.POOL_MAX = 40
    C.PARK = { 0, -5, 0 }

    C.HUD_STEP = 0.2
    C.HUD_HOLD = 1.6
    C.HUD_MAX_STEPS = 6
    ---Cyan (owner, 2026-12-18: the old light blue 7FD0FF did not read on the HUD).
    C.HUD_ECHO_HEX = "00E5FF"
    C.HUD_MASTERY_HEX = "FFD24A"
    ---Each seat's line colour: the base Text's XML `color` (lua/ui.lua,
    ---engineP1Info / engineP2Info; a spec pins they are equal).
    C.HUD_LINE_HEX = { player1 = "FF6B6B", player2 = "6BA3FF" }
    ---After the hold the counted figure fades from the count colour to the
    ---line colour: HUD_FADE_STEPS writes HUD_FADE_STEP apart, the first when the
    ---hold ends, the last the plain value (bold dropped with it).
    C.HUD_FADE_STEPS = 5
    C.HUD_FADE_STEP = 0.1
    ---The counting figure's pulse: one overlay Text in its cell
    ---(engineP1InfoGlow1 / engineP2InfoGlow1) carries the line with only the
    ---figure visible, opaque and larger, so the figure seems to grow and snap
    ---back. One size per HUD_PULSE_STEP seconds, then the overlay is emptied.
    ---Every change of the shown figure pops it: one size per HUD_PULSE_STEP
    ---from the moment the value changed, then the overlay is emptied. 3 sizes
    ---x 0.05 s + the clear at 0.15 s fit inside one count step (HUD_STEP 0.2),
    ---so the figure is at its normal size for a tick before the next change.
    C.HUD_PULSE_STEP = 0.05
    C.HUD_PULSE_SIZES = { 20, 23, 18 }
    ---The base line's font size (the XML's fontSize="14").
    C.HUD_PULSE_BASE = 14
    ---Above this the grown figure covers the words beside it.
    C.HUD_PULSE_MAX = 24
    ---Extra width per character per font-size step (px), measured live.
    C.HUD_PULSE_WIDTH = 0.6

    C.RED = { 1, 0.15, 0.1 }
    C.GREEN = { 0.2, 0.95, 0.35 }
    C.BLUE = { 0.45, 0.78, 1 }
    C.ORANGE = { 1, 0.55, 0.1 }
    C.GOLD = { 1, 0.8, 0.25 }
    C.WHITE = { 1, 1, 1 }
    ---A unit using a skill (the Skills panel's outline, ui.lua engineSkills
    ---#9a6acc; a spec pins it). The glow is drawn only while C.SKILL_GLOW.
    C.SKILL = { 0.60, 0.42, 0.80 }
    C.SKILL_GLOW = true
    ---A Seeker's legacy used (the Legacies panel's outline, ui.lua
    ---engineLegacies #6acc9a; a spec pins it): drawn round the legacy CARD.
    C.LEGACY = { 0.42, 0.80, 0.60 }
    ---One legacy use writes several log lines (a reveal, then a discard...):
    ---the same seat's same legacy within this many seconds is one cue.
    C.LEGACY_ONCE = 2
    ---How near its seat's legacy slot a card is looked for first.
    C.LEGACY_NEAR = 3

    C.STYLE = {
        damage = { hex = "ff1a1a", edge = "3a0000", size = 37 },
        heal = { hex = "3fe060", edge = "0b3d16", size = 37 },
        crit = { hex = "ffc94a", size = 36 },
        defeated = { hex = "b8b8b8", size = 34 },
        mastery = { hex = "ffd24a", edge = "4a3200", size = 21 },
        skill = { hex = "c39bff", edge = "2a1640", size = 30 },
        legacy = { hex = "8ff0c0", edge = "12382a", size = 30 },
        die = { hex = "ffffff", edge = "202020", size = 37 },
        bid = { hex = "ffd24a", edge = "4a3200", size = 37 },
    }

    -- =========================================================
    -- Runtime state (never in State; the switch rides the save via save_fields)
    -- =========================================================

    C._enabled = true
    ---Specs only: run in busted's mock world as if it were TTS.
    C._live_in_mock = false

    local S

    local function fresh(gen)
        return {
            gen = gen or 0,
            running = false,
            glows = {}, -- { guid, col, alpha, start, w, h, sc, pos0 }: several may share a standee
            hosts = {}, -- guid -> { orig = the lines it had before a glow }
            texts = {}, -- { key, pos, value, hex, edge, size, start, views = { {yaw, hide, objs} } }
            pool = {}, -- { guid, busy, ready, shown, size, yaw, hide_key }
            last_start = {}, -- key -> the latest text start on it
            where = {}, -- unit id -> where its latest text rose (a defeated unit's place)
            idle_since = nil,
            hud = {}, -- pk -> { label, echo, mastery, suffix, epoch, anim }
            legacy_seen = {}, -- pk .. "|" .. name -> when its cue last played
        }
    end
    S = fresh(0)

    ---Specs: the runtime state.
    function C._state()
        return S
    end

    -- =========================================================
    -- Small helpers
    -- =========================================================

    local function now()
        local ok, t = pcall(function()
            return Time.time
        end)
        return (ok and tonumber(t)) or 0
    end

    local function fetch(guid)
        if type(guid) ~= "string" or guid == "" then
            return nil
        end
        local ok, o = pcall(getObjectFromGUID, guid)
        if not ok or o == nil then
            return nil
        end
        local ok_d, dead = pcall(function()
            return o.isDestroyed and o.isDestroyed()
        end)
        if ok_d and dead then
            return nil
        end
        return o
    end

    local function pos_of(o)
        local ok, p = pcall(function()
            local v = o.getPosition()
            return { x = v.x or v[1], y = v.y or v[2], z = v.z or v[3] }
        end)
        if ok and p and tonumber(p.x) and tonumber(p.y) and tonumber(p.z) then
            return p
        end
        return nil
    end

    local function units()
        local st = rawget(_G, "State")
        local u = type(st) == "table" and rawget(st, "units") or nil
        return type(u) == "table" and u or {}
    end

    ---BBCode colour for a 3DText value: Pointer.bbcode, the one writer (it
    ---takes a hex string or an {r,g,b}).
    local function bbcode(hex, value)
        return Pointer.bbcode(hex, value)
    end

    -- =========================================================
    -- On / off and silence
    -- =========================================================

    ---@return boolean
    function C.enabled()
        return C._enabled ~= false
    end

    ---Switch the cues on or off. Off ends every cue now (old lines back, texts
    ---gone, HUD figures plain).
    ---@param on boolean
    function C.set_enabled(on)
        C._enabled = (on ~= false)
        if not C._enabled then
            C.stop_all()
        end
    end

    ---The HUD button's label.
    ---@return string
    function C.toggle_label()
        return C.enabled() and "Cues: ON" or "Cues: OFF"
    end

    ---No TTS world to draw in: busted's mock, the agent bridge's mirror, a
    ---headless runner.
    ---@return boolean
    function C.headless()
        if C._live_in_mock then
            return false
        end
        if rawget(_G, "_tts_mock") ~= nil or _G._tts_mock ~= nil then
            return true
        end
        -- nil checks, not type(): in TTS some API globals are CLR objects
        -- (Player is userdata), and a type() gate there would silence every cue
        return spawnObject == nil or getObjectFromGUID == nil or Wait == nil
    end

    ---Is every cue to stay silent right now?
    ---@return boolean
    function C.silent()
        if C.headless() or not C.enabled() then
            return true
        end
        local em = rawget(_G, "EngineMode")
        if type(em) == "table" and em.enabled == false then
            return true
        end
        local lesson = rawget(_G, "Lesson")
        if type(lesson) == "table" and lesson.on == true then
            return true
        end
        local tut = rawget(_G, "Tutorial")
        if type(tut) == "table" and tut.on == true then
            return true
        end
        local tr = rawget(_G, "TestRunner")
        if type(tr) == "table" and tr._running then
            return true
        end
        return false
    end

    -- =========================================================
    -- Pure geometry (the prototype's numbers)
    -- =========================================================

    ---The text's rise at age `a`: 2.6 * (1 - (1 - k)^2), k = a / 1.2 capped at 1.
    ---@param a number seconds
    ---@return number
    function C.rise(a)
        local k = math.min(math.max((tonumber(a) or 0) / C.RISE_TIME, 0), 1)
        return C.RISE * (1 - (1 - k) * (1 - k))
    end

    ---The glow's vector lines at phase q (0..1) for a model of base width `w`,
    ---height `h` and scale `sc`, in the model's local space.
    ---@param w number
    ---@param h number
    ---@param sc table {x,y,z}
    ---@param col table {r,g,b}
    ---@param alpha number
    ---@param q number|nil nil: no lines
    ---@return table lines
    function C.glow_lines(w, h, sc, col, alpha, q)
        local lines = {}
        if q == nil then
            return lines
        end
        local sx, sy, sz = sc.x or sc[1] or 1, sc.y or sc[2] or 1, sc.z or sc[3] or 1
        for layer = 0, 2 do
            local grow = (0.04 + 0.55 * q) * (1 + layer * 0.35)
            local cw = w * 0.74
            local hw, top, bot = cw / 2 + grow, h + grow * 0.9, 0.3 - grow * 0.5
            local r = math.min(0.35 + grow * 0.5, hw)
            local pts = {}
            for i = 0, 6 do
                local y = bot + (top - r - bot) * i / 7
                pts[#pts + 1] = { -hw / sx, 0, -y / sy }
            end
            for i = 0, 8 do
                local a = math.pi - (i / 8) * (math.pi / 2)
                local x, y = -hw + r + math.cos(a) * r, top - r + math.sin(a) * r
                pts[#pts + 1] = { x / sx, 0, -y / sy }
            end
            for i = 1, 8 do
                local a = math.pi / 2 - (i / 8) * (math.pi / 2)
                local x, y = hw - r + math.cos(a) * r, top - r + math.sin(a) * r
                pts[#pts + 1] = { x / sx, 0, -y / sy }
            end
            for i = 1, 7 do
                local y = top - r - (top - r - bot) * i / 7
                pts[#pts + 1] = { hw / sx, 0, -y / sy }
            end
            lines[#lines + 1] = {
                points = pts,
                color = { col[1], col[2], col[3], alpha * (1 - q * q) * (1 - layer * 0.33) },
                thickness = 0.13 - 0.06 * q,
                rotation = { 90, 0, 0 },
            }
        end
        for layer = 0, 1 do
            local rad = w / 2 + 0.05 + (0.9 * q) * (1 + layer * 0.4)
            local pts = {}
            for i = 0, 40 do
                local an = i / 40 * 2 * math.pi
                pts[#pts + 1] = { math.cos(an) * rad / sx, 0.04 / sy, math.sin(an) * rad / sz }
            end
            lines[#lines + 1] = {
                points = pts,
                color = { col[1], col[2], col[3], alpha * (1 - q * q) * (1 - layer * 0.45) },
                thickness = 0.11 - 0.05 * q,
            }
        end
        return lines
    end

    ---A card lying flat (the legacy card): three rounded rectangles spreading
    ---from its edge, just above its face, in the card's local space (no line
    ---rotation). `w` x `d` is its size on the table, `sc` its scale.
    ---@return table lines
    function C.card_glow_lines(w, d, sc, col, alpha, q)
        local lines = {}
        if q == nil then
            return lines
        end
        local sx, sy, sz = sc.x or sc[1] or 1, sc.y or sc[2] or 1, sc.z or sc[3] or 1
        local lift = 0.05 / sy
        for layer = 0, 2 do
            local grow = (0.04 + 0.45 * q) * (1 + layer * 0.35)
            local hw, hd = w / 2 + grow, d / 2 + grow
            local r = math.min(0.15 + grow * 0.5, hw, hd)
            local pts = {}
            local corners = {
                { hw - r, hd - r, 0 },
                { -hw + r, hd - r, math.pi / 2 },
                { -hw + r, -hd + r, math.pi },
                { hw - r, -hd + r, 3 * math.pi / 2 },
            }
            for _, c in ipairs(corners) do
                for i = 0, 4 do
                    local a = c[3] + (i / 4) * (math.pi / 2)
                    pts[#pts + 1] = { (c[1] + math.cos(a) * r) / sx, lift, (c[2] + math.sin(a) * r) / sz }
                end
            end
            pts[#pts + 1] = { pts[1][1], pts[1][2], pts[1][3] }
            lines[#lines + 1] = {
                points = pts,
                color = { col[1], col[2], col[3], alpha * (1 - q * q) * (1 - layer * 0.33) },
                thickness = 0.1 - 0.05 * q,
            }
        end
        return lines
    end

    ---The five (or one) placements of a text at rise `rise` over `pos`, for a
    ---viewer at `yaw` (0 or 180): the dark edge copies first, the text last.
    ---@return table { {x,y,z,dark} ... }
    function C.text_places(pos, rise, has_edge, yaw)
        local flip = (tonumber(yaw) or 0) == 180 and -1 or 1
        local out = {}
        local function put(dx, dy, dz, dark)
            out[#out + 1] = {
                pos.x + dx * flip,
                pos.y + C.TEXT_LIFT + rise + dy,
                pos.z + (-C.TEXT_TOWARD + dz) * flip,
                dark,
            }
        end
        if has_edge then
            local d = C.EDGE
            put(-d, -0.06, 0.1, true)
            put(d, -0.06, 0.1, true)
            put(0, d - 0.06, 0.1, true)
            put(0, -d - 0.06, 0.1, true)
        end
        put(0, 0, 0, false)
        return out
    end

    -- =========================================================
    -- Planning (pure: reads State, returns descriptors)
    -- =========================================================

    ---Where unit `uid` stands now: its standee's position, else its logical one.
    ---@return table|nil {x,y,z}
    function C.unit_position(uid)
        local u = units()[uid]
        if type(u) ~= "table" then
            return nil
        end
        local o = fetch(u.guid)
        local p = o and pos_of(o)
        if p then
            return p
        end
        local mv = rawget(_G, "Movement")
        if type(mv) == "table" and type(mv.xyz) == "function" then
            local ok, x, y, z = pcall(mv.xyz, u.position)
            if ok and tonumber(x) and tonumber(z) then
                return { x = x, y = tonumber(y) or 1, z = z }
            end
        end
        return nil
    end

    local function glow(uid, col, alpha)
        local u = units()[uid]
        if type(u) ~= "table" or type(u.guid) ~= "string" then
            return nil
        end
        return { kind = "glow", unit_id = uid, guid = u.guid, colour = col, alpha = alpha }
    end

    local function text(key, pos, value, style, gap)
        if not pos then
            return nil
        end
        return {
            kind = "text",
            key = key,
            position = pos,
            text = value,
            hex = style.hex,
            edge = style.edge,
            size = style.size,
            gap = gap or C.STAGGER,
        }
    end

    local function push(list, c)
        if c then
            list[#list + 1] = c
        end
    end

    ---The unit ids among a spell's targets (strings or { unit_id / target_id / id }).
    local function unit_targets(list)
        local all, out, seen = units(), {}, {}
        for _, t in ipairs(type(list) == "table" and list or {}) do
            local tid = type(t) == "table" and (t.unit_id or t.target_id or t.id) or t
            if type(tid) == "string" and all[tid] and not seen[tid] then
                seen[tid] = true
                out[#out + 1] = tid
            end
        end
        return out
    end

    local P = {}

    ---Health lost (damage, an absorb, a sacrifice): red glow, the number; the
    ---CRIT / CRIT GRAZE word first when the blow was a critical attack.
    function P.health_lost(p)
        local out = {}
        local uid, amount = p.unit_id, tonumber(p.amount)
        if type(uid) ~= "string" or not amount or amount <= 0 or not units()[uid] then
            return out
        end
        local pos = C.unit_position(uid)
        push(out, glow(uid, C.RED, 0.5))
        local ctx = type(p.context) == "table" and p.context or {}
        local sc = type(ctx.source_context) == "table" and ctx.source_context or {}
        local word = nil
        if ctx.source == "attack" and not sc.absorbed then
            if sc.attack_result == "crit_hit" then
                word = "CRIT"
            elseif sc.attack_result == "crit_graze" then
                word = "CRIT GRAZE"
            end
        end
        if word then
            push(out, text(uid, pos, word, C.STYLE.crit))
            push(out, text(uid, pos, "-" .. tostring(amount), C.STYLE.damage, C.CRIT_LEAD))
        else
            push(out, text(uid, pos, "-" .. tostring(amount), C.STYLE.damage))
        end
        return out
    end

    ---on_health_recovered { unit_id, amount, health, source, ... }
    function P.on_health_recovered(p)
        local out = {}
        local uid, amount = p.unit_id, tonumber(p.amount)
        if type(uid) ~= "string" or not amount or amount <= 0 or not units()[uid] then
            return out
        end
        push(out, glow(uid, C.GREEN, 0.5))
        push(out, text(uid, C.unit_position(uid), "+" .. tostring(amount), C.STYLE.heal))
        return out
    end

    ---on_unit_defeated { unit_id, card_name, owner, source, ... }: DEFEATED, then
    ---the mastery the defeat pays (+N), from where the unit stood. A carried
    ---relic's penalty is not here: it is shown where it is charged
    ---(Cues.relic_penalty), since a relic Back for More takes later costs nothing.
    function P.on_unit_defeated(p)
        local out = {}
        local uid = p.unit_id
        local u = type(uid) == "string" and units()[uid] or nil
        if not u then
            return out
        end
        local pos = C.unit_position(uid)
        push(out, text(uid, pos, "DEFEATED", C.STYLE.defeated))
        local gain = 0
        local cb = rawget(_G, "Combat")
        if type(cb) == "table" and type(cb.defeat_mastery) == "function" then
            local ok, m = pcall(cb.defeat_mastery, p.card_name or u.card_name)
            gain = (ok and tonumber(m)) or 0
        end
        if p.source == "gift_of_flesh" then
            gain = math.floor(gain / 2)
        end
        if gain > 0 then
            push(out, text(uid, pos, "+" .. tostring(gain) .. " MASTERY", C.STYLE.mastery))
        end
        return out
    end

    ---relic_penalty { unit_id, amount, position, unit }: "-N MASTERY" for what the
    ---carrier's owner really lost (Combat.lose_relic_on_defeat, clamped at 0:
    ---nothing when 0), from `position` (where the defeat cue rose) else the
    ---unit's own place.
    function P.relic_penalty(p)
        local out = {}
        local uid, amount = p.unit_id, tonumber(p.amount)
        if type(uid) ~= "string" or not amount or amount <= 0 then
            return out
        end
        local pos = type(p.position) == "table" and p.position or nil
        if not pos and type(p.unit) == "table" then
            local mv = rawget(_G, "Movement")
            if type(mv) == "table" and type(mv.xyz) == "function" then
                local ok, x, y, z = pcall(mv.xyz, p.unit.position)
                if ok and tonumber(x) and tonumber(z) then
                    pos = { x = x, y = tonumber(y) or 1, z = z }
                end
            end
        end
        pos = pos or C.unit_position(uid)
        push(out, text(uid, pos, "-" .. tostring(amount) .. " MASTERY", C.STYLE.mastery))
        return out
    end

    ---relic_taken { unit_id }: a relic traded onto the unit (Everkeep
    ---Reliquary): a gold glow, no text (a trade pays no mastery).
    function P.relic_taken(p)
        local out = {}
        if type(p.unit_id) ~= "string" then
            return out
        end
        push(out, glow(p.unit_id, C.GOLD, 1))
        return out
    end

    ---on_spell_played { player_key, card_name, card_type, targets, ... }: a glow
    ---on each unit target (channel light blue, swift orange). No unit: nothing.
    function P.on_spell_played(p)
        local out = {}
        local col = (p.card_type == "channel" and C.BLUE) or (p.card_type == "swift" and C.ORANGE) or nil
        if not col then
            return out
        end
        for _, uid in ipairs(unit_targets(p.targets)) do
            push(out, glow(uid, col, 1))
        end
        return out
    end

    ---S276 fix round (A-S2): on_spell_targets_declared -- a held cast's targets once its held slots are answered
    ---(its on_spell_played came at the payment, with none): the same glow.
    function P.on_spell_targets_declared(p)
        return P.on_spell_played(p)
    end

    ---on_item_equipped { unit_id, item_name, owner, reason }: a white glow on the
    ---bearer (not for a rollback: that is an equip being taken back).
    function P.on_item_equipped(p)
        local out = {}
        if p.reason == "rollback" or type(p.unit_id) ~= "string" then
            return out
        end
        push(out, glow(p.unit_id, C.WHITE, 0.5))
        return out
    end

    ---on_relic_claimed { unit_id, husk_id, relic_name, owner }: a gold glow on the
    ---claiming unit and "+10 MASTERY" rising from it. Nothing on the husk.
    function P.on_relic_claimed(p)
        local out = {}
        local uid = p.unit_id
        if type(uid) ~= "string" or not units()[uid] then
            return out
        end
        push(out, glow(uid, C.GOLD, 1))
        local bonus = (Config and Config.RELIC_CLAIM_MASTERY_BONUS) or 10
        push(out, text(uid, C.unit_position(uid), "+" .. tostring(bonus) .. " MASTERY", C.STYLE.mastery))
        return out
    end

    ---on_skill_used { unit_id, skill_name, level, targets } (APSkills.use_skill,
    ---APSkills.use_skill_from_grant, a charge skill in phases.lua): the skill's
    ---name rising from the user, and (C.SKILL_GLOW) a purple glow on it. It is
    ---planned before the skill resolves, so its damage numbers come after.
    function P.on_skill_used(p)
        local out = {}
        local uid, name = p.unit_id, p.skill_name
        if type(uid) ~= "string" or type(name) ~= "string" or name == "" or not units()[uid] then
            return out
        end
        push(out, text(uid, C.unit_position(uid), string.upper(name), C.STYLE.skill))
        if C.SKILL_GLOW then
            push(out, glow(uid, C.SKILL, 1))
        end
        return out
    end

    ---die_read { player_key, value, position }: the value read off a seat's d20
    ---rising from its die. No glow; a 20 or a 1 is a number like any other.
    function P.die_read(p)
        local out = {}
        local v = tonumber(p.value)
        if type(p.player_key) ~= "string" or not v or type(p.position) ~= "table" then
            return out
        end
        push(out, text("die:" .. p.player_key, p.position, tostring(v), C.STYLE.die))
        return out
    end

    ---bid_revealed { bids = { { player_key, value, position } } }: each revealed
    ---bid card's value (its printed echo cost) rising from it.
    function P.bid_revealed(p)
        local out = {}
        for _, b in ipairs(type(p.bids) == "table" and p.bids or {}) do
            local v = type(b) == "table" and tonumber(b.value) or nil
            if v and type(b.player_key) == "string" and type(b.position) == "table" then
                push(out, text("bid:" .. b.player_key, b.position, tostring(v), C.STYLE.bid))
            end
        end
        return out
    end

    ---legacy_used { player_key, name, guid, position }: a teal-green outline
    ---round the seat's legacy card and the legacy's name rising from it.
    function P.legacy_used(p)
        local out = {}
        if type(p.player_key) ~= "string" or type(p.name) ~= "string" or type(p.guid) ~= "string" then
            return out
        end
        push(out, { kind = "glow", shape = "card", guid = p.guid, colour = C.LEGACY, alpha = 1 })
        push(out, text("legacy:" .. p.player_key, p.position, string.upper(p.name), C.STYLE.legacy))
        return out
    end

    C._planners = P

    ---The cues one event asks for, as descriptors:
    ---  { kind = "glow", unit_id, guid, colour = {r,g,b}, alpha }   now
    ---  { kind = "text", key, position = {x,y,z}, text, hex, edge, size, gap }
    ---A text rises `gap` seconds after the previous text on the same key (now
    ---when none is rising); a glow starts now.
    ---`event_name` is an engine event name, or one of this module's own:
    ---"health_lost" ({ unit_id, amount, context }), "relic_penalty"
    ---({ unit_id, amount, position, unit }), "relic_taken" ({ unit_id }).
    ---Never throws; an unknown event or a bad payload plans nothing.
    ---@param event_name string
    ---@param payload table|nil
    ---@return table
    function C.plan(event_name, payload)
        local fn = P[event_name]
        if type(fn) ~= "function" or type(payload) ~= "table" then
            return {}
        end
        local ok, out = pcall(fn, payload)
        if ok and type(out) == "table" then
            return out
        end
        return {}
    end

    -- =========================================================
    -- The loop
    -- =========================================================

    local function hud_active()
        for _, h in pairs(S.hud) do
            if next(h.anim) ~= nil or (h.pulse and next(h.pulse) ~= nil) then
                return true
            end
        end
        return false
    end

    local function busy()
        return #S.glows > 0 or #S.texts > 0 or #S.pool > 0 or hud_active()
    end

    ---Arm the next tick of loop `gen`. A Wait.time that runs its callback
    ---INLINE (busted's mock, a headless runner) would recurse without end; a
    ---callback arriving while this call is still on the stack is refused and
    ---the loop stops instead.
    local function arm(gen, loop_fn)
        S.arming = true
        local ok = pcall(Wait.time, function()
            if S.arming then
                S.inline = true
                return
            end
            loop_fn(gen)
        end, C.TICK)
        S.arming = false
        if not ok or S.inline then
            S.inline = nil
            S.running = false
        end
    end

    local function loop(gen)
        if gen ~= S.gen then
            return
        end
        pcall(C._tick)
        if gen ~= S.gen then
            return
        end
        if busy() then
            arm(gen, loop)
        else
            S.running = false
        end
    end

    ---Start the loop unless it runs.
    function C._schedule()
        if S.running or C.headless() then
            return
        end
        S.running = true
        S.gen = S.gen + 1
        arm(S.gen, loop)
    end

    -- ---------------------------------------------------------
    -- glows
    -- ---------------------------------------------------------

    local function restore_host(guid)
        local h = S.hosts[guid]
        S.hosts[guid] = nil
        local o = h and fetch(guid)
        if o then
            pcall(function()
                o.setVectorLines(h.orig)
            end)
        end
    end

    local function draw_host(o, guid, extra)
        local h = S.hosts[guid]
        if not h then
            local ok, lines = pcall(function()
                return o.getVectorLines()
            end)
            h = { orig = (ok and type(lines) == "table") and lines or {} }
            S.hosts[guid] = h
        end
        local out = {}
        for i = 1, #h.orig do
            out[i] = h.orig[i]
        end
        for _, l in ipairs(extra) do
            out[#out + 1] = l
        end
        pcall(function()
            o.setVectorLines(out)
        end)
    end

    ---Measure a glow's model once, at its first drawn tick. False: unreadable.
    local function measure(o, g)
        if g.w then
            return true
        end
        local ok, b, sc = pcall(function()
            return o.getBoundsNormalized(), o.getScale()
        end)
        local size = ok and type(b) == "table" and b.size or nil
        if size and tonumber(size.x) and tonumber(size.y) and type(sc) == "table" then
            g.w, g.h, g.d = size.x, size.y, tonumber(size.z) or size.x
            g.sc = { x = sc.x or sc[1] or 1, y = sc.y or sc[2] or 1, z = sc.z or sc[3] or 1 }
            g.pos0 = pos_of(o)
            return true
        end
        return false
    end

    local function tick_glows(t)
        local frame = {} -- guid -> the glow lines drawn this tick
        local keep = {}
        for _, g in ipairs(S.glows) do
            local o = fetch(g.guid)
            local alive = o ~= nil
            if alive and t >= g.start then
                local q = (t - g.start) / C.GLOW_TIME
                local p = pos_of(o)
                if not measure(o, g) or q >= 1 then
                    alive = false
                elseif g.pos0 and p and ((p.x - g.pos0.x) ^ 2 + (p.z - g.pos0.z) ^ 2) > C.GLOW_MOVED * C.GLOW_MOVED then
                    alive = false
                else
                    local list = frame[g.guid] or {}
                    frame[g.guid] = list
                    local drawn = (g.shape == "card") and C.card_glow_lines(g.w, g.d, g.sc, g.col, g.alpha, q)
                        or C.glow_lines(g.w, g.h, g.sc, g.col, g.alpha, q)
                    for _, l in ipairs(drawn) do
                        list[#list + 1] = l
                    end
                end
            end
            if alive then
                keep[#keep + 1] = g
            end
        end
        S.glows = keep
        for guid, lines in pairs(frame) do
            local o = fetch(guid)
            if o then
                draw_host(o, guid, lines)
            end
        end
        local idle = {}
        for guid in pairs(S.hosts) do
            if not frame[guid] then
                idle[#idle + 1] = guid
            end
        end
        for _, guid in ipairs(idle) do
            restore_host(guid)
        end
    end

    -- ---------------------------------------------------------
    -- the text pool
    -- ---------------------------------------------------------

    local function spawn_entry()
        if #S.pool >= C.POOL_MAX then
            return nil
        end
        local e = { guid = nil, busy = false, ready = false, shown = nil, size = nil, yaw = nil, hide_key = "" }
        local function prepare(o)
            pcall(function()
                o.setGMNotes(C.MARK)
            end)
            pcall(function()
                o.interactable = false
            end)
            pcall(function()
                o.setLock(true)
            end)
            pcall(function()
                o.TextTool.setValue(" ")
            end)
        end
        local ok, obj = pcall(spawnObject, {
            type = "3DText",
            position = C.PARK,
            rotation = { C.TEXT_TILT, 0, 0 },
            sound = false,
            callback_function = function(o)
                prepare(o)
                e.ready = true
            end,
        })
        if not ok or not obj then
            return nil
        end
        local ok_g, guid = pcall(function()
            return obj.getGUID()
        end)
        if not ok_g or type(guid) ~= "string" or guid == "" then
            pcall(function()
                obj.destruct()
            end)
            return nil
        end
        prepare(obj)
        e.guid = guid
        e.yaw = 0
        S.pool[#S.pool + 1] = e
        return e
    end

    local function acquire(n)
        local got = {}
        for _, e in ipairs(S.pool) do
            if #got >= n then
                break
            end
            if not e.busy then
                got[#got + 1] = e
            end
        end
        while #got < n do
            local e = spawn_entry()
            if not e then
                return nil
            end
            got[#got + 1] = e
        end
        for _, e in ipairs(got) do
            e.busy = true
        end
        return got
    end

    local function park(e)
        e.busy = false
        local o = fetch(e.guid)
        if o then
            if e.shown ~= " " then
                pcall(function()
                    o.TextTool.setValue(" ")
                end)
                e.shown = " "
            end
            pcall(function()
                o.setPosition(C.PARK)
            end)
        end
    end

    local function destroy_pool()
        for _, e in ipairs(S.pool) do
            local o = fetch(e.guid)
            if o then
                pcall(function()
                    o.destruct()
                end)
            end
        end
        S.pool = {}
        S.idle_since = nil
    end

    local function place_view(tx, v, a)
        local places = C.text_places(tx.pos, C.rise(a), tx.edge ~= nil, v.yaw)
        local hide = v.hide or {}
        local hide_key = table.concat(hide, ",")
        for i, e in ipairs(v.objs) do
            local pl = places[i]
            local o = fetch(e.guid)
            if o and pl then
                if e.ready then
                    -- who may see it first, then what it says
                    if e.hide_key ~= hide_key then
                        pcall(function()
                            o.setInvisibleTo(hide)
                        end)
                        e.hide_key = hide_key
                    end
                    local ok_w, want = pcall(bbcode, pl[4] and tx.edge or tx.hex, tx.value)
                    if ok_w and e.shown ~= want then
                        pcall(function()
                            o.TextTool.setValue(want)
                        end)
                        e.shown = want
                    end
                    if e.size ~= tx.size then
                        pcall(function()
                            o.TextTool.setFontSize(tx.size)
                        end)
                        e.size = tx.size
                    end
                    if e.yaw ~= v.yaw then
                        pcall(function()
                            o.setRotation({ C.TEXT_TILT, v.yaw, 0 })
                        end)
                        e.yaw = v.yaw
                    end
                end
                pcall(function()
                    o.setPosition({ pl[1], pl[2], pl[3] })
                end)
            end
        end
    end

    ---Every pool entry a text holds, over all its views.
    local function each_obj(tx, fn)
        for _, v in ipairs(tx.views or {}) do
            for _, e in ipairs(v.objs or {}) do
                fn(e)
            end
        end
    end

    ---Give a text its pool objects (per view: the text, and its four edges).
    ---False when the pool is full: whatever it took goes back.
    local function take_objs(tx)
        local n = tx.edge and 5 or 1
        for _, v in ipairs(tx.views) do
            v.objs = acquire(n)
            if not v.objs then
                each_obj(tx, park)
                return false
            end
        end
        return true
    end

    local function tick_texts(t)
        for i = #S.texts, 1, -1 do
            local tx = S.texts[i]
            local a = t - tx.start
            if a >= C.TEXT_LIFE then
                each_obj(tx, park)
                table.remove(S.texts, i)
            elseif a >= 0 then
                if not tx.taken then
                    tx.taken = take_objs(tx)
                end
                if tx.taken then
                    for _, v in ipairs(tx.views) do
                        place_view(tx, v, a)
                    end
                else
                    table.remove(S.texts, i)
                end
            end
        end
        -- forget dropped pool objects (destroyed by someone else)
        local keep = {}
        for _, e in ipairs(S.pool) do
            if fetch(e.guid) then
                keep[#keep + 1] = e
            end
        end
        S.pool = keep
        if #S.texts == 0 then
            S.last_start = {}
            if #S.pool > 0 then
                if S.idle_since == nil then
                    S.idle_since = t
                elseif t - S.idle_since >= C.POOL_IDLE then
                    destroy_pool()
                end
            end
        else
            S.idle_since = nil
        end
    end

    -- ---------------------------------------------------------
    -- the HUD count
    -- ---------------------------------------------------------

    local HUD_IDS = { player1 = "engineP1Info", player2 = "engineP2Info" }
    ---The pulse overlay of each seat's cell.
    local PULSE_IDS = { player1 = "engineP1InfoGlow1", player2 = "engineP2InfoGlow1" }

    local function info_text(label, e, m, suffix)
        local ui = rawget(_G, "UI_Engine")
        if type(ui) == "table" and type(ui.player_info_text) == "function" then
            return ui.player_info_text(label, e, m, suffix)
        end
        return tostring(label) .. "  Echo: " .. tostring(e) .. "  Mastery: " .. tostring(m) .. tostring(suffix or "")
    end

    local function hl(v, hex)
        return "<color=#" .. hex .. "><b>" .. tostring(v) .. "</b></color>"
    end

    ---`from` -> `to` (6-digit hex) at fraction `f`: linear per channel, rounded,
    ---upper case.
    local function mix_hex(from, to, f)
        local out = ""
        for i = 1, 5, 2 do
            local a = tonumber(from:sub(i, i + 1), 16) or 0
            local b = tonumber(to:sub(i, i + 1), 16) or 0
            out = out .. string.format("%02X", math.floor(a + (b - a) * f + 0.5))
        end
        return out
    end

    ---One figure of the base line: highlighted while counting; while the pulse
    ---overlay shows it grown, the same markup at alpha 00 (same width, so the
    ---line does not move, and no small glyph peeks through the grown one);
    ---after the hold, fading toward the line colour of seat `pk`.
    local function base_figure(h, pk, field, hex)
        local a = h.anim[field]
        if not a then
            return tostring(h[field])
        end
        if h.hidden == field then
            return "<color=#" .. hex .. "00><b>" .. tostring(a.cur) .. "</b></color>"
        end
        if a.fade_k and C.HUD_LINE_HEX[pk] then
            return hl(a.cur, mix_hex(hex, C.HUD_LINE_HEX[pk], a.fade_k / C.HUD_FADE_STEPS))
        end
        return hl(a.cur, hex)
    end

    local function base_text(h, pk)
        local e = base_figure(h, pk, "echo", C.HUD_ECHO_HEX)
        local m = base_figure(h, pk, "mastery", C.HUD_MASTERY_HEX)
        return info_text(h.label, e, m, h.suffix)
    end

    ---The text the HUD cell of seat `pk` shows now (its count, highlighted, while
    ---a figure is counting, hidden while it pops; the plain figures otherwise).
    ---Only this module writes or reads it (the HUD cell is write-only; the
    ---agent view and the game log read State, not the HUD).
    ---@param pk string
    ---@return string|nil
    function C.hud_text(pk)
        local h = S.hud[pk]
        if not h then
            return nil
        end
        return base_text(h, pk)
    end

    ---Write seat `pk`'s base line from `h` (default: its current HUD state).
    local function hud_write(pk, h)
        h = h or S.hud[pk]
        local id = HUD_IDS[pk]
        if id and h then
            pcall(UI.setAttribute, id, "text", base_text(h, pk))
        end
    end

    local function set_pulse_attr(id, attr, value)
        pcall(UI.setAttribute, id, attr, value)
    end

    ---Empty seat `pk`'s overlay (once: nothing is written when it is already
    ---empty) and forget its pulses. A figure the base line hid is shown again
    ---FIRST, then the overlay is emptied, so no frame has the figure nowhere.
    local function clear_pulse(pk, h)
        if not h then
            return
        end
        h.pulse = {}
        if h.hidden ~= nil then
            h.hidden = nil
            hud_write(pk, h)
        end
        if h.pulse_text ~= nil and h.pulse_text ~= "" and PULSE_IDS[pk] then
            set_pulse_attr(PULSE_IDS[pk], "text", "")
        end
        h.pulse_text = ""
    end

    ---Step k (1-based) of a pulse started at `start`, or nil when it has ended.
    local function pulse_step(start, t)
        local k = math.floor((t - start) / C.HUD_PULSE_STEP + 1e-6) + 1
        if k > #C.HUD_PULSE_SIZES then
            return nil
        end
        return math.max(1, k)
    end

    ---The font size of step k, capped at HUD_PULSE_MAX.
    local function pulse_size(k)
        return math.min(tonumber(C.HUD_PULSE_SIZES[k]) or C.HUD_PULSE_BASE, C.HUD_PULSE_MAX)
    end

    ---The overlay's x shift (px) that keeps a figure of `digits` characters,
    ---drawn at `size` instead of the base size, centred on the base figure.
    ---The grown figure is wider by HUD_PULSE_WIDTH * digits * (size - base):
    ---  left cell (MiddleLeft): the figure's left edge stays, so its centre
    ---    moves right by half of that: shift left by half;
    ---  right cell (MiddleRight): the text after the figure stays and the
    ---    figure's left edge moves left by all of it, so its centre moves left
    ---    by half: shift right by half.
    ---One decimal, so no float noise reaches the attribute.
    ---@return string offsetXY
    function C.pulse_offset(pk, digits, size)
        local half = C.HUD_PULSE_WIDTH / 2 * digits * (size - C.HUD_PULSE_BASE)
        local x = (pk == "player2") and half or -half
        return string.format("%.1f", x) .. " 0"
    end

    ---The overlay line of seat `pk`: the base line's own parts (info_text with
    ---the same label and suffix), every part transparent except the pulsing
    ---figure, opaque in its count colour inside a size tag, bold as in the
    ---base. A figure counting but not pulsing keeps its bold, transparent, so
    ---the widths before the pulsing figure match the base line.
    ---@return string|nil line, integer|nil digits of the pulsing figure
    local function pulse_line(h, field_on, size)
        local base = info_text(h.label, "\1", "\2", h.suffix)
        local a1 = base:find("\1", 1, true)
        local a2 = base:find("\2", 1, true)
        if not a1 or not a2 or a2 < a1 then
            return nil
        end
        local parts = {}
        local digits = nil
        local function clear_part(txt)
            if txt ~= "" then
                local last = parts[#parts]
                if last and last.clear then
                    last.s = last.s .. txt
                else
                    parts[#parts + 1] = { clear = true, s = txt }
                end
            end
        end
        local function figure(field, hex)
            local a = h.anim[field]
            local v = tostring(a and a.cur or h[field])
            if field == field_on then
                digits = #v
                parts[#parts + 1] = {
                    s = "<color=#" .. hex .. "FF><size=" .. size .. "><b>" .. v .. "</b></size></color>",
                }
            elseif a then
                clear_part("<b>" .. v .. "</b>")
            else
                clear_part(v)
            end
        end
        clear_part(base:sub(1, a1 - 1))
        figure("echo", C.HUD_ECHO_HEX)
        clear_part(base:sub(a1 + 1, a2 - 1))
        figure("mastery", C.HUD_MASTERY_HEX)
        clear_part(base:sub(a2 + 1))
        local out = {}
        for _, part in ipairs(parts) do
            out[#out + 1] = part.clear and ("<color=#00000000>" .. part.s .. "</color>") or part.s
        end
        return table.concat(out), digits
    end

    ---Paint seat `pk`'s overlay at time `t`: one text write when the line
    ---changed and one offset write when the shift changed. Only the figure
    ---that changed most recently grows (a tie, two counts stepping on the same
    ---tick: Echo, the first in the line): one overlay has one offset, and two
    ---grown figures would need two.
    ---`base_dirty`: the base line's figures changed and it needs a write. The
    ---base line is written here, AFTER the overlay when a figure is grown (the
    ---overlay shows it before the base hides it) and BEFORE the overlay is
    ---emptied (clear_pulse shows it first).
    local function pulse_paint(pk, h, t, base_dirty)
        local on, on_start, on_k = nil, nil, nil
        for _, field in ipairs({ "echo", "mastery" }) do
            local start = h.pulse and h.pulse[field]
            if start then
                local k = pulse_step(start, t)
                if k == nil or not h.anim[field] then
                    h.pulse[field] = nil
                elseif on == nil or start > on_start then
                    on, on_start, on_k = field, start, k
                end
            end
        end
        local function done()
            if h.hidden == nil and base_dirty then
                hud_write(pk, h)
            end
            clear_pulse(pk, h)
        end
        if on == nil then
            done()
            return
        end
        local size = pulse_size(on_k)
        local line, digits = pulse_line(h, on, size)
        if not line or not digits then
            done()
            return
        end
        local id = PULSE_IDS[pk]
        local off = C.pulse_offset(pk, digits, size)
        if h.pulse_off ~= off then
            set_pulse_attr(id, "offsetXY", off)
            h.pulse_off = off
        end
        if h.pulse_text ~= line then
            set_pulse_attr(id, "text", line)
            h.pulse_text = line
        end
        if h.hidden ~= on then
            h.hidden = on
            base_dirty = true
        end
        if base_dirty then
            hud_write(pk, h)
        end
    end

    local function step(a)
        if a.cur < a.to then
            a.cur = math.min(a.to, a.cur + a.step)
        elseif a.cur > a.to then
            a.cur = math.max(a.to, a.cur - a.step)
        end
    end

    local function count_to(h, field, from, to, t)
        local a = h.anim[field]
        local cur = a and a.cur or from
        a = { cur = cur, to = to }
        a.step = math.max(1, math.ceil(math.abs(to - cur) / C.HUD_MAX_STEPS))
        step(a)
        a.next_t = t + C.HUD_STEP
        a.hl_until = t + C.HUD_HOLD
        h.anim[field] = a
        -- the shown figure changed: it pops (a retarget onto the value the count
        -- already shows changes nothing and leaves a running pop alone)
        if a.cur ~= cur then
            h.pulse = h.pulse or {}
            h.pulse[field] = t
        end
    end

    local function tick_hud(t)
        for pk, h in pairs(S.hud) do
            local changed = false
            for _, field in ipairs({ "echo", "mastery" }) do
                local a = h.anim[field]
                if a then
                    if a.cur ~= a.to and t >= a.next_t then
                        step(a)
                        a.next_t = t + C.HUD_STEP
                        changed = true
                        -- every count step changes the shown figure: a new pop
                        -- timed from this tick
                        h.pulse = h.pulse or {}
                        h.pulse[field] = t
                    end
                    if a.cur == a.to and t >= a.hl_until then
                        -- the fade: step k from the hold's end, one write per
                        -- step; the last step is the plain value
                        local k = math.floor((t - a.hl_until) / C.HUD_FADE_STEP + 1e-6) + 1
                        if k >= C.HUD_FADE_STEPS then
                            h.anim[field] = nil
                            changed = true
                        elseif a.fade_k ~= k then
                            a.fade_k = k
                            changed = true
                        end
                    end
                end
            end
            local popping = (h.pulse and next(h.pulse) ~= nil)
                or (h.pulse_text ~= nil and h.pulse_text ~= "")
                or h.hidden ~= nil
            if popping then
                pulse_paint(pk, h, t, changed)
            elseif changed then
                hud_write(pk)
            end
        end
    end

    ---Paint seat `pk`'s Echo / Mastery cell (UI_Engine.update's hand-off). A
    ---real change during play counts to the new figure; the first paint, a load,
    ---a new game, the setup phase and a silent table paint plainly (an Undo
    ---rebases at once: Cues.hud_rebase).
    ---Returns true when the cell is this module's to paint (a count is running:
    ---it was painted here, with the newest figures as the count's target);
    ---false when the caller paints the plain text itself.
    ---@param pk string "player1" | "player2"
    ---@param label string "P1" | "P2"
    ---@param echo number
    ---@param mastery number
    ---@param suffix string|nil "  [INIT]" or ""
    ---@return boolean
    function C.hud_paint(pk, label, echo, mastery, suffix)
        if not HUD_IDS[pk] then
            return false
        end
        local st = rawget(_G, "State")
        local epoch = type(st) == "table" and rawget(st, "_game_epoch") or nil
        local phase = type(st) == "table" and rawget(st, "current_phase") or nil
        local h = S.hud[pk]
        local snap = C.silent() or h == nil or h.epoch ~= epoch or phase == "setup"
        if snap then
            clear_pulse(pk, h)
            S.hud[pk] = {
                label = label,
                echo = echo,
                mastery = mastery,
                suffix = suffix or "",
                epoch = epoch,
                anim = {},
            }
            return false
        end
        h.label, h.suffix = label, suffix or ""
        local t = now()
        if tonumber(echo) and tonumber(h.echo) and echo ~= h.echo then
            count_to(h, "echo", h.echo, echo, t)
        end
        if tonumber(mastery) and tonumber(h.mastery) and mastery ~= h.mastery then
            count_to(h, "mastery", h.mastery, mastery, t)
        end
        h.echo, h.mastery = echo, mastery
        if next(h.anim) == nil then
            return false
        end
        pulse_paint(pk, h, t, true)
        C._schedule()
        return true
    end

    ---An Undo (on_undo fires after State is restored): each seat's figures
    ---become the restored ones at once, any count ends and the cell is painted
    ---plain. Nothing waits for the next paint, so a later real change still
    ---counts.
    function C.hud_rebase()
        local st = rawget(_G, "State")
        local players = type(st) == "table" and rawget(st, "players") or nil
        for pk, h in pairs(S.hud) do
            local pdata = type(players) == "table" and players[pk] or nil
            if type(pdata) == "table" then
                local e, m = tonumber(pdata.echo) or h.echo, tonumber(pdata.mastery) or h.mastery
                local was = next(h.anim) ~= nil or e ~= h.echo or m ~= h.mastery
                h.echo, h.mastery, h.anim = e, m, {}
                clear_pulse(pk, h)
                if was and not C.silent() then
                    hud_write(pk)
                end
            end
        end
    end

    -- ---------------------------------------------------------
    -- one tick
    -- ---------------------------------------------------------

    ---One step of every live cue (the loop calls it; specs drive it).
    function C._tick()
        if C.silent() then
            C.stop_all()
            return
        end
        local t = now()
        tick_glows(t)
        tick_texts(t)
        tick_hud(t)
    end

    ---End everything now: old lines back on every standee, every text object
    ---destroyed, every HUD cell plain with its newest figures.
    function C.stop_all()
        S.glows = {}
        for guid in pairs(S.hosts) do
            restore_host(guid)
        end
        S.texts = {}
        S.last_start = {}
        S.where = {}
        destroy_pool()
        for pk, h in pairs(S.hud) do
            clear_pulse(pk, h)
            if next(h.anim) ~= nil then
                h.anim = {}
                hud_write(pk)
            end
        end
    end

    -- =========================================================
    -- Playing a plan
    -- =========================================================

    ---The yaw facing the seat that is reading the table (hot seat).
    local function text_yaw()
        local seat = "player1"
        local b = rawget(_G, "Bridge")
        if type(b) == "table" and type(b.viewer_seat) == "function" then
            local ok, pk = pcall(b.viewer_seat)
            if ok and pk then
                seat = pk
            end
        end
        return (seat == "player2") and 180 or 0
    end

    C.COLOURS =
        { "White", "Brown", "Red", "Orange", "Yellow", "Green", "Teal", "Blue", "Purple", "Pink", "Grey", "Black" }

    local function seated(colour)
        local ok, on = pcall(function()
            local pl = Player and Player[colour]
            return pl and pl.seated
        end)
        return ok and on == true
    end

    ---Who reads a text, as copies: { { yaw, hide = colours that must not see
    ---it, or nil } }. Hot seat: one copy facing the seat reading the table,
    ---seen by all. Online with two seated humans (no bot seat): a copy facing
    ---Red that Blue does not see -- spectators see Red's -- and a copy facing
    ---Blue that only Blue sees. Online with one human: one copy facing them.
    ---@return table
    function C.views()
        local st = rawget(_G, "State")
        if type(st) ~= "table" or st.hot_seat ~= false then
            return { { yaw = text_yaw() } }
        end
        local p = type(st.players) == "table" and st.players or {}
        local red = (type(p.player1) == "table" and p.player1.color) or "Red"
        local blue = (type(p.player2) == "table" and p.player2.color) or "Blue"
        local readers = {}
        for _, pair in ipairs({ { "player1", red }, { "player2", blue } }) do
            local bot = type(st.is_bot) == "function" and st.is_bot(pair[1])
            if not bot and seated(pair[2]) then
                readers[#readers + 1] = pair[1]
            end
        end
        if #readers >= 2 then
            local not_blue = {}
            for _, c in ipairs(C.COLOURS) do
                if c ~= blue then
                    not_blue[#not_blue + 1] = c
                end
            end
            return { { yaw = 0, hide = { blue } }, { yaw = 180, hide = not_blue } }
        end
        return { { yaw = (readers[1] == "player2") and 180 or 0 } }
    end

    ---Schedule the descriptors of C.plan. Texts on the same key rise one after
    ---another (each `gap` after the previous one); glows on one standee are
    ---drawn together (a channel heal: its blue and the heal's green).
    ---@param list table
    function C.play(list)
        if type(list) ~= "table" or #list == 0 or C.silent() then
            return
        end
        local t = now()
        local views = nil
        local any = false
        for _, c in ipairs(list) do
            if c.kind == "glow" and type(c.guid) == "string" then
                S.glows[#S.glows + 1] = {
                    guid = c.guid,
                    shape = c.shape,
                    col = c.colour,
                    alpha = tonumber(c.alpha) or 0.5,
                    start = t,
                }
                any = true
            elseif c.kind == "text" and type(c.position) == "table" then
                views = views or C.views()
                local copies = {}
                for i, v in ipairs(views) do
                    copies[i] = { yaw = v.yaw, hide = v.hide, objs = nil }
                end
                local start = t
                local last = S.last_start[c.key]
                local gap = tonumber(c.gap) or C.STAGGER
                if last and last + gap > start then
                    start = last + gap
                end
                S.last_start[c.key] = start
                S.where[c.key] = c.position
                S.texts[#S.texts + 1] = {
                    key = c.key,
                    pos = c.position,
                    value = c.text,
                    hex = c.hex,
                    edge = c.edge,
                    size = c.size,
                    start = start,
                    views = copies,
                    taken = false,
                }
                any = true
            end
        end
        if any then
            C._schedule()
        end
    end

    local function on_event(name, payload)
        if C.silent() then
            return
        end
        C.play(C.plan(name, payload))
    end

    ---Health lost by `unit_id` (GameLog.damage / .absorb / .health_lost call it,
    ---at the health write). Never throws.
    ---@param unit_id string
    ---@param amount number what was lost (a damage write: the amount dealt)
    ---@param context table|nil the damage context
    function C.health_lost(unit_id, amount, context)
        pcall(on_event, "health_lost", { unit_id = unit_id, amount = amount, context = context })
    end

    ---A relic carrier's owner lost `amount` mastery (Combat.lose_relic_on_defeat,
    ---at the subtraction; 0 shows nothing). Rises where the defeat cue rose
    ---(staggered after it), else from the unit's own place. Never throws.
    ---@param unit_id string
    ---@param amount number what was really lost (clamped at 0)
    ---@param unit table|nil the leaving unit (its position is the fallback)
    function C.relic_penalty(unit_id, amount, unit)
        local pos = type(unit_id) == "string" and S.where[unit_id] or nil
        pcall(on_event, "relic_penalty", { unit_id = unit_id, amount = amount, position = pos, unit = unit })
    end

    ---A relic traded onto `unit_id` (Everkeep Reliquary, phases.lua). Never throws.
    ---@param unit_id string
    function C.relic_taken(unit_id)
        pcall(on_event, "relic_taken", { unit_id = unit_id })
    end

    -- ---------------------------------------------------------
    -- dice, bids, legacies: where on the table (read only)
    -- ---------------------------------------------------------

    local function xyz(v)
        if type(v) ~= "table" then
            return nil
        end
        local x, y, z = tonumber(v.x or v[1]), tonumber(v.y or v[2]), tonumber(v.z or v[3])
        if x and y and z then
            return { x = x, y = y, z = z }
        end
        return nil
    end

    local function all_objects()
        local ok, all = pcall(getAllObjects)
        return (ok and type(all) == "table") and all or {}
    end

    ---Where seat `pk`'s d20 lies: a d20 of its tint on the table (the
    ---engine's own tint test, Combat / Bridge.get_player_die), else the seat's
    ---die spot. Never spawns or moves a die.
    local function die_position(pk)
        local want_red = pk == "player1"
        for _, o in ipairs(all_objects()) do
            local ok, p = pcall(function()
                if o.name ~= "Die_20" then
                    return nil
                end
                local t = o.getColorTint() or {}
                local r, g, b = t.r or 0, t.g or 0, t.b or 0
                local mine = (want_red and r > 0.5 and g < 0.3 and b < 0.3) or (not want_red and b > 0.5 and r < 0.3)
                if not mine then
                    return nil
                end
                local pos = pos_of(o)
                if pos and math.abs(pos.x) < 20 then
                    return pos
                end
                return nil
            end)
            if ok and p then
                return p
            end
        end
        local br = rawget(_G, "Bridge")
        return xyz(type(br) == "table" and type(br.DIE_SPOTS) == "table" and br.DIE_SPOTS[pk] or nil)
    end

    local function die_cue(pk, value)
        if C.silent() or (pk ~= "player1" and pk ~= "player2") then
            return
        end
        local v = tonumber(value)
        if not v or v ~= math.floor(v) then
            return
        end
        C.play(C.plan("die_read", { player_key = pk, value = v, position = die_position(pk) }))
    end

    C.DIE_DECISIONS = { die_roll = true, setup_bid_tiebreak_roll = true }

    ---A d20 roll the engine reads: State.resolve_decision calls it with the
    ---decision it resolves and the answer (every human, bot and agent roll is
    ---a die_roll / setup_bid_tiebreak_roll decision answered with the value).
    ---Anything else is ignored. Never throws.
    ---@param decision table
    ---@param choice any
    function C.die_read(decision, choice)
        pcall(function()
            if type(decision) ~= "table" or not C.DIE_DECISIONS[decision.type] then
                return
            end
            local ctx = type(decision.context) == "table" and decision.context or {}
            die_cue(ctx.roll_for or decision.player_key, choice)
        end)
    end

    ---A d20 value the engine took without a decision (Combat.roll_die with
    ---Combat._die_override set). Never throws.
    ---@param pk string
    ---@param value number
    function C.die_value(pk, value)
        pcall(die_cue, pk, value)
    end

    ---The bid cards turned face up (Bidding._reveal_and_pause, after
    ---Bridge.reveal_bid_cards): each card's bid value (Bidding._echo_cost, the
    ---card's printed echo cost) rising from it. Never throws.
    ---@param entries table { { player_key, card_name } }
    function C.bids_revealed(entries)
        pcall(function()
            if C.silent() or type(entries) ~= "table" then
                return
            end
            local bids = {}
            local br, bd = rawget(_G, "Bridge"), rawget(_G, "Bidding")
            for _, e in ipairs(entries) do
                local pk = type(e) == "table" and e.player_key or nil
                local obj = type(br) == "table" and type(br._bid_card_objects) == "table" and br._bid_card_objects[pk]
                    or nil
                local ok_v, v = false, nil
                if type(bd) == "table" and type(bd._echo_cost) == "function" and e.card_name ~= nil then
                    ok_v, v = pcall(bd._echo_cost, e.card_name)
                end
                local pos = nil
                if obj then
                    local ok_d, dead = pcall(function()
                        return obj.isDestroyed and obj.isDestroyed()
                    end)
                    if not (ok_d and dead) then
                        pos = pos_of(obj)
                    end
                end
                if ok_v and tonumber(v) and pos then
                    bids[#bids + 1] = { player_key = pk, value = tonumber(v), position = pos }
                end
            end
            C.play(C.plan("bid_revealed", { bids = bids }))
        end)
    end

    local function card_name_of(o)
        local ok, name = pcall(function()
            local data = o.getData()
            if type(data) == "table" and data.CardID and Config and Config.map_card_id then
                local n = Config.map_card_id(data.CardID, data.CustomDeck)
                if type(n) == "string" and n ~= "" then
                    return n
                end
            end
            return o.getName()
        end)
        return ok and name or nil
    end

    ---Seat `pk`'s legacy card on the table: a card named its legacy
    ---(State.players[pk].legacy_card; setup records the name, not the GUID),
    ---the one nearest its seat's legacy slot (Setup._asset_positions) when
    ---there are several. nil when none is found.
    ---@return string|nil guid, table|nil position
    function C.legacy_card(pk)
        local st = rawget(_G, "State")
        local pl = type(st) == "table" and type(st.players) == "table" and st.players[pk] or nil
        local name = type(pl) == "table" and pl.legacy_card or nil
        if type(name) ~= "string" then
            return nil
        end
        local slot = nil
        local su = rawget(_G, "Setup")
        if type(su) == "table" and type(su._asset_positions) == "function" then
            local ok, all = pcall(su._asset_positions)
            local seat = ok and type(all) == "table" and all[pk == "player2" and "Blue" or "Red"] or nil
            slot = xyz(type(seat) == "table" and type(seat.legacy) == "table" and seat.legacy.position or nil)
        end
        local best, best_d, best_pos = nil, nil, nil
        for _, o in ipairs(all_objects()) do
            local ok_t, is_card = pcall(function()
                return o.type == "Card"
            end)
            local pos = ok_t and is_card and pos_of(o) or nil
            if pos then
                local d = slot and ((pos.x - slot.x) ^ 2 + (pos.z - slot.z) ^ 2) or 0
                if (best_d == nil or d < best_d) and card_name_of(o) == name then
                    local ok_g, g = pcall(function()
                        return o.getGUID()
                    end)
                    if ok_g and type(g) == "string" then
                        best, best_d, best_pos = g, d, pos
                    end
                end
            end
        end
        return best, best_pos
    end

    ---Seat `pk` used its legacy ability `name`: the card glows, the name rises.
    ---Once per C.LEGACY_ONCE seconds per seat and name. Nothing when the card
    ---is not on the table. Never throws.
    ---@param pk string
    ---@param name string
    function C.legacy_used(pk, name)
        pcall(function()
            if C.silent() or type(pk) ~= "string" or type(name) ~= "string" then
                return
            end
            local key, t = pk .. "|" .. name, now()
            local last = S.legacy_seen[key]
            if last and t - last < C.LEGACY_ONCE and t >= last then
                return
            end
            local guid, pos = C.legacy_card(pk)
            if not guid then
                return
            end
            S.legacy_seen[key] = t
            C.play(C.plan("legacy_used", { player_key = pk, name = name, guid = guid, position = pos }))
        end)
    end

    ---A legacy's game log line (effects/legacies.lua's one log helper): every
    ---line starts "<ability>: ". The seat is the one whose legacy holds that
    ---ability (Legacies.seat_has_legacy_skill); when both do, the one the line
    ---names (GameLog.seat). A line naming no legacy ability is ignored.
    ---Never throws.
    ---@param line string
    function C.legacy_line(line)
        pcall(function()
            if C.silent() or type(line) ~= "string" then
                return
            end
            local name = line:match("^([^:]+): ")
            local lg = rawget(_G, "Legacies")
            if not name or type(lg) ~= "table" or type(lg.seat_has_legacy_skill) ~= "function" then
                return
            end
            local seats = {}
            for _, pk in ipairs({ "player1", "player2" }) do
                local ok, has = pcall(lg.seat_has_legacy_skill, pk, name)
                if ok and has then
                    seats[#seats + 1] = pk
                end
            end
            if #seats == 2 then
                local gl = rawget(_G, "GameLog")
                local named = {}
                for _, pk in ipairs(seats) do
                    local ok, label = pcall(function()
                        return gl.seat(pk)
                    end)
                    if ok and type(label) == "string" and line:find(label, 1, true) then
                        named[#named + 1] = pk
                    end
                end
                seats = named
            end
            if #seats == 1 then
                C.legacy_used(seats[1], name)
            end
        end)
    end

    -- =========================================================
    -- Save / load
    -- =========================================================

    local function plain(v, depth)
        depth = depth or 0
        if depth > 4 then
            return nil
        end
        local tv = type(v)
        if tv == "number" or tv == "string" or tv == "boolean" then
            return v
        end
        if tv == "table" then
            local out = {}
            for k, x in pairs(v) do
                out[k] = plain(x, depth + 1)
            end
            return out
        end
        -- a Vector / Color userdata
        local ok, t = pcall(function()
            return { v.x or v.r or v[1], v.y or v.g or v[2], v.z or v.b or v[3], v.a or v[4] }
        end)
        return ok and t or nil
    end

    ---What the save carries beside State (main.lua onSave): the switch when off,
    ---and the old lines of a standee a glow is drawing on at save time. nil when
    ---there is nothing to keep.
    ---@return table|nil
    function C.save_fields()
        local rec = {}
        local any = false
        if not C.enabled() then
            rec.enabled = false
            any = true
        end
        local hosts = {}
        for guid, h in pairs(S.hosts) do
            hosts[guid] = plain(h.orig) or {}
            any = true
        end
        if next(hosts) ~= nil then
            rec.hosts = hosts
        end
        return any and rec or nil
    end

    ---Destroy every cue text a save kept (found by its GM note). Never throws.
    ---@return integer destroyed
    function C.sweep_texts()
        local ok, all = pcall(getAllObjects)
        local n = 0
        for _, o in ipairs((ok and type(all) == "table") and all or {}) do
            local ok_n, notes = pcall(function()
                return o.getGMNotes()
            end)
            if ok_n and notes == C.MARK then
                pcall(function()
                    o.destruct()
                end)
                n = n + 1
            end
        end
        return n
    end

    ---A load (main.lua onLoad): the switch back, the leftover texts gone, a
    ---standee saved mid-glow given its old lines, the HUD painted plain.
    ---@param rec table|nil what save_fields wrote
    function C.after_load(rec)
        C._enabled = not (type(rec) == "table" and rec.enabled == false)
        -- a fresh state: no HUD baseline, so the first paint after the load is
        -- plain; a pulse the old state was drawing is emptied first
        for pk, h in pairs(S.hud) do
            clear_pulse(pk, h)
        end
        S = fresh(S.gen + 1)
        if C.headless() then
            return
        end
        C.sweep_texts()
        local hosts = type(rec) == "table" and type(rec.hosts) == "table" and rec.hosts or nil
        if hosts and next(hosts) ~= nil then
            pcall(Wait.frames, function()
                for guid, orig in pairs(hosts) do
                    local o = fetch(guid)
                    if o then
                        pcall(function()
                            o.setVectorLines(type(orig) == "table" and orig or {})
                        end)
                    end
                end
            end, 5)
        end
    end

    ---Specs: forget everything (no TTS call).
    function C._reset()
        C._enabled = true
        S = fresh(S.gen + 1)
    end

    -- =========================================================
    -- Registration
    -- =========================================================

    C.EVENTS = {
        "on_health_recovered",
        "on_unit_defeated",
        "on_spell_played",
        "on_spell_targets_declared",
        "on_item_equipped",
        "on_relic_claimed",
        "on_skill_used",
    }

    ---Subscribe (module load; again after an Events.reset). Idempotent. The
    ---handlers return nothing and never throw.
    function C.register()
        local ev = rawget(_G, "Events")
        if type(ev) ~= "table" or type(ev.on) ~= "function" then
            return
        end
        if type(ev.off) == "function" then
            pcall(ev.off, C.SOURCE)
        end
        for _, name in ipairs(C.EVENTS) do
            local n = name
            ev.on(n, function(payload)
                pcall(on_event, n, payload)
            end, { source_id = C.SOURCE, priority = C.PRIORITY, description = "table cues" })
        end
        ev.on("on_undo", function()
            pcall(C.hud_rebase)
        end, { source_id = C.SOURCE, priority = C.PRIORITY, description = "table cues" })
    end

    C.register()
end
