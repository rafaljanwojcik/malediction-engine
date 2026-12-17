-- Pointer: the tutorial's visual devices (S243).
--
-- Every lesson step must read with the sound off and the text unread, so the
-- table itself shows what to click and where to drag. This module draws; the
-- lesson runner (lua/lesson.lua) decides what to point at.
--
-- Devices (styles picked by the owner from a live prototype, 2026-12-14):
--   at_object / at_point  a gold arrow bouncing over the thing, a ring pulsing
--                         on the ground round it
--   drag                  a faint line piece -> target, a green ring at the
--                         target, a white double ring + grab arrow sliding
--                         along it with smooth-step easing, pause, repeat
--   pop                   a rising 3DText (a number), destroyed after its life
--   hud                   an XmlUI button pulsing (outline, and its colors
--                         when the original is known)
--   highlight             a steady glow on one object
--
-- Measured live (2026-12-14) and relied on here:
--   * per-OBJECT vector lines (obj.setVectorLines, points in the object's local
--     space) work and do not collide with the engine's one Global.setVectorLines
--     channel, which Bridge._render_overlays owns. This module never calls
--     Global.setVectorLines.
--   * ground lines must sit at world y 1.15 to show above the board.
--   * Time.time is the animation clock; a 0.04 s Wait.time loop is smooth.
--
-- One timer loop serves every device. A generation counter kills a stale loop
-- (clear() bumps it; the next call starts a fresh one). Only GUIDs are kept
-- across ticks: every tick re-fetches each object and skips a missing or
-- destroyed one. Every per-object TTS call is pcall'd.
--
-- An object can host lines from more than one device (a pointer on a unit
-- and a drag cue from it); each tick builds the lines per host and writes each
-- host once, as [the lines it had before Pointer first drew on it] + ours. A
-- host no device draws on any more gets its old lines back.

Pointer = {}

-- The whole body sits in ONE do-block: the build concatenates every module into
-- one TTS chunk with a shared top-level local budget (see lua/bot.lua's note).
do
    -- =========================================================
    -- Constants
    -- =========================================================

    Pointer.TICK = 0.04
    ---World y of ground lines (1.02 is hidden under the board; measured).
    Pointer.GROUND_Y = 1.15
    ---World y of the drag ghost rings (a hair over the ground lines).
    Pointer.GHOST_Y = 1.2

    Pointer.GOLD = { 1, 0.82, 0.1, 1 }
    Pointer.GREEN = { 0.3, 1, 0.4, 1 }
    Pointer.WHITE = { 1, 1, 1, 0.9 }
    Pointer.FAINT = { 1, 1, 1, 0.35 }
    ---The drag cue's line.
    Pointer.LINE = { 1, 1, 1, 0.8 }
    Pointer.DRAG_HEAD = 0.55
    ---Positions are rounded to this before drawing.
    Pointer.GRID = 0.05
    ---Seconds between two looks at the hands.
    Pointer.HAND_CHECK = 0.4
    ---An unchanged drawing is still written again this often (something else
    ---may have written the host's lines).
    Pointer.REWRITE_S = 3
    ---pulse(): the arrow's lift.
    Pointer.PULSE_LIFT = 0.35

    Pointer.RING_SEGMENTS = 32
    Pointer.INNER_SEGMENTS = 24

    -- the arrow
    Pointer.SHAFT_LEN = 1.6
    Pointer.HEAD = 0.55
    Pointer.BOUNCE = 0.35
    Pointer.BOUNCE_SPEED = 4
    Pointer.RING_WOBBLE = 0.12
    Pointer.RING_SPEED = 6
    ---Defaults when an object's bounds cannot be read.
    Pointer.DEFAULT_RADIUS = 1
    Pointer.DEFAULT_TOP = 3
    ---Margins added to the bounds-derived ring radius and arrow height.
    Pointer.RING_MARGIN = 0.25
    Pointer.TOP_MARGIN = 0.5
    ---Arrow tip height over the ground for at_point.
    Pointer.POINT_TOP = 2.5

    -- pulse(): the short stronger flash
    Pointer.PULSE_SECONDS = 1
    Pointer.PULSE_RING_EXTRA = 0.4

    -- the drag cue
    Pointer.SLIDE_CYCLE = 2.2
    Pointer.SLIDE_TIME = 1.6
    Pointer.DRAG_DEFAULT_RADIUS = 0.6
    Pointer.GRAB_TOP = 3.2
    Pointer.GRAB_TIP = 1.6
    Pointer.GRAB_HEAD = 0.3

    -- the pop
    Pointer.POP_LIFE = 1.6
    Pointer.POP_HEIGHT = 4
    Pointer.POP_RISE = 1.4
    Pointer.POP_RISE_TIME = 1.2
    Pointer.POP_STACK_STEP = 1.1
    Pointer.POP_FONT_SIZE = 120
    Pointer.POP_TILT = 55

    -- the HUD pulse
    Pointer.HUD_HALF_PERIOD = 0.45
    Pointer.HUD_GLOW = "#FFD21A"
    Pointer.HUD_GLOW_SIZE = "4 4"
    Pointer.HUD_GLOW_COLORS = "#C89B16|#E0B42A|#A07A0C|#C89B1688"
    ---What an outline is restored to when the element declared none: invisible.
    Pointer.NO_OUTLINE = "#00000000"
    Pointer.NO_OUTLINE_SIZE = "0 0"

    -- the highlight
    Pointer.HIGHLIGHT_REARM = 1
    Pointer.HIGHLIGHT_SPAN = 1.5

    -- =========================================================
    -- Pure geometry (time is an argument; no TTS calls)
    -- =========================================================

    ---Arrow lift above its resting tip at animation time `t`.
    ---@param t number seconds since the device started
    ---@param boost boolean|nil pulse(): higher and twice as fast
    ---@return number
    function Pointer.bounce(t, boost)
        if boost then
            return 2 * Pointer.BOUNCE * math.abs(math.sin(t * Pointer.BOUNCE_SPEED * 2))
        end
        return Pointer.BOUNCE * math.abs(math.sin(t * Pointer.BOUNCE_SPEED))
    end

    ---Ground ring radius round `base` at animation time `t`.
    ---@param base number
    ---@param t number
    ---@param boost boolean|nil
    ---@return number
    function Pointer.ring_radius(base, t, boost)
        if boost then
            return base + Pointer.PULSE_RING_EXTRA + 2 * Pointer.RING_WOBBLE * math.sin(t * Pointer.RING_SPEED * 2)
        end
        return base + Pointer.RING_WOBBLE * math.sin(t * Pointer.RING_SPEED)
    end

    ---A closed ring of n+1 world points {x=,y=,z=} (the last repeats the first).
    ---@param x number
    ---@param y number
    ---@param z number
    ---@param r number
    ---@param n integer
    ---@return table[]
    function Pointer.ring_points(x, y, z, r, n)
        local pts = {}
        for i = 0, n do
            local a = 2 * math.pi * i / n
            pts[#pts + 1] = { x = x + r * math.cos(a), y = y, z = z + r * math.sin(a) }
        end
        -- exact closure (cos/sin of 2*pi are off by an ulp)
        pts[n + 1] = { x = pts[1].x, y = y, z = pts[1].z }
        return pts
    end

    ---The arrow as three world polylines: the vertical shaft (top -> tip) and a
    ---four-way head (two crossed V's meeting at the tip).
    ---@param x number
    ---@param tip_y number
    ---@param z number
    ---@return table[] { shaft, head_x, head_z }, each a list of {x=,y=,z=}
    function Pointer.arrow_points(x, tip_y, z)
        local a = Pointer.HEAD
        local hy = tip_y + a
        return {
            { { x = x, y = tip_y + Pointer.SHAFT_LEN, z = z }, { x = x, y = tip_y, z = z } },
            { { x = x - a, y = hy, z = z }, { x = x, y = tip_y, z = z }, { x = x + a, y = hy, z = z } },
            { { x = x, y = hy, z = z - a }, { x = x, y = tip_y, z = z }, { x = x, y = hy, z = z + a } },
        }
    end

    ---How far along piece -> target the drag ghost is at time `t`: a smooth step
    ---over SLIDE_TIME, a pause at the target, repeat every SLIDE_CYCLE.
    ---@param t number
    ---@return number 0..1
    function Pointer.slide_fraction(t)
        local f = (t % Pointer.SLIDE_CYCLE) / Pointer.SLIDE_TIME
        if f > 1 then
            f = 1
        elseif f < 0 then
            f = 0
        end
        return f * f * (3 - 2 * f)
    end

    ---The drag ghost's position at time `t`.
    ---@return number x
    ---@return number z
    function Pointer.slide_pos(ax, az, bx, bz, t)
        local f = Pointer.slide_fraction(t)
        return ax + (bx - ax) * f, az + (bz - az) * f
    end

    ---A pop's rise at `age` seconds: POP_RISE over POP_RISE_TIME, then it holds.
    ---@param age number
    ---@return number
    function Pointer.pop_rise(age)
        local f = age / Pointer.POP_RISE_TIME
        if f > 1 then
            f = 1
        elseif f < 0 then
            f = 0
        end
        return f * Pointer.POP_RISE
    end

    ---Height offset of a pop in stack slot `slot` (0 = the first).
    ---@param slot integer
    ---@return number
    function Pointer.pop_offset(slot)
        return slot * Pointer.POP_STACK_STEP
    end

    ---The yaw a 3DText needs to read upright for `seat`: the same as that seat's
    ---camera yaw. Measured live 2026-12-14: a camera at yaw 180 (Blue's side)
    ---reads {55, 180, 0}; Red's natural view is yaw 0.
    ---@param seat string|nil "player1" | "player2"; nil = the viewing seat
    ---@return number
    function Pointer.text_yaw(seat)
        if seat == nil then
            seat = "player1"
            if Bridge and Bridge.viewer_seat then
                local ok, pk = pcall(Bridge.viewer_seat)
                if ok and pk then
                    seat = pk
                end
            end
        end
        return (seat == "player2") and 180 or 0
    end

    -- =========================================================
    -- State
    -- =========================================================

    local function fresh_state(gen)
        return {
            gen = gen or 0,
            running = false,
            in_schedule = false,
            point = nil,
            drag = nil,
            hud = nil,
            highlight = nil,
            pops = {},
            hosts = {}, -- guid -> { orig = the lines it had before we drew }
            pulse_until = nil,
        }
    end

    local S = fresh_state(0)

    ---Spec helper: forget everything without touching any object; kills the loop.
    function Pointer._reset()
        S = fresh_state(S.gen + 1)
    end

    local function now()
        local ok, t = pcall(function()
            return Time.time
        end)
        return (ok and tonumber(t)) or 0
    end

    ---A live handle for `guid`, or nil when it is missing or destroyed.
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
        if not ok_d or dead then
            return nil
        end
        return o
    end

    local function pos_of(o)
        local ok, p = pcall(function()
            local v = o.getPosition()
            return { x = v.x or v[1], y = v.y or v[2], z = v.z or v[3] }
        end)
        if ok and p and p.x and p.y and p.z then
            return p
        end
        return nil
    end

    ---Ring radius and arrow height (above the object's position) from its bounds.
    local function bounds_defaults(o)
        local radius, top = Pointer.DEFAULT_RADIUS, Pointer.DEFAULT_TOP
        pcall(function()
            local b = o.getBounds()
            local p = o.getPosition()
            local sx = tonumber(b.size.x) or 0
            local sz = tonumber(b.size.z) or 0
            local half = math.max(sx, sz) / 2
            if half > 0 then
                radius = half + Pointer.RING_MARGIN
            end
            local t = (tonumber(b.center.y) + tonumber(b.size.y) / 2) - tonumber(p.y)
            if t and t > 0 then
                top = t + Pointer.TOP_MARGIN
            end
        end)
        return radius, top
    end

    local function base_radius(o)
        local r = Pointer.DRAG_DEFAULT_RADIUS
        pcall(function()
            local b = o.getBounds()
            local half = math.max(tonumber(b.size.x) or 0, tonumber(b.size.z) or 0) / 2
            if half > 0 then
                r = half
            end
        end)
        return r
    end

    local function any_active()
        return (S.point or S.drag or S.hud or S.highlight or #S.pops > 0) and true or false
    end

    local function pulsing(t)
        return (S.pulse_until ~= nil) and t < S.pulse_until
    end

    -- =========================================================
    -- Drawing: world lines per host -> one setVectorLines per host
    -- =========================================================

    ---positionToLocal is affine (Transform.InverseTransformPoint), so four calls
    ---per host per tick give its whole world -> local map; every point after that
    ---is plain arithmetic instead of a CLR call.
    local THICKNESS_REF = 1.8

    local function local_frame(host)
        local o = host.positionToLocal(Vector(0, 0, 0))
        local ex = host.positionToLocal(Vector(1, 0, 0))
        local ey = host.positionToLocal(Vector(0, 1, 0))
        local ez = host.positionToLocal(Vector(0, 0, 1))
        return {
            ox = o.x,
            oy = o.y,
            oz = o.z,
            xx = ex.x - o.x,
            xy = ex.y - o.y,
            xz = ex.z - o.z,
            yx = ey.x - o.x,
            yy = ey.y - o.y,
            yz = ey.z - o.z,
            zx = ez.x - o.x,
            zy = ez.y - o.y,
            zz = ez.z - o.z,
        }
    end

    local function to_local(F, p)
        return Vector(
            F.ox + p.x * F.xx + p.y * F.yx + p.z * F.zx,
            F.oy + p.x * F.xy + p.y * F.yy + p.z * F.zy,
            F.oz + p.x * F.xz + p.y * F.yz + p.z * F.zz
        )
    end

    ---What this tick draws, in words: flush writes a host only when it changes
    ---(a rewrite every tick made the lines flicker).
    local SIG = {}

    local function add(frame, guid, pts, color, thickness)
        local list = frame[guid]
        if not list then
            list = {}
            frame[guid] = list
        end
        list[#list + 1] = { pts = pts, color = color, thickness = thickness }
    end

    local function restore_host(guid)
        local h = S.hosts[guid]
        S.hosts[guid] = nil
        local o = h and fetch(guid)
        if o then
            pcall(o.setVectorLines, h.orig)
        end
    end

    local function flush(frame, t)
        local sig = table.concat(SIG, "|")
        if sig == S.last_sig and t ~= nil and (t - (S.last_write or 0)) < Pointer.REWRITE_S then
            return
        end
        S.last_sig = sig
        S.last_write = t or 0
        for guid, specs in pairs(frame) do
            local o = fetch(guid)
            if o then
                local h = S.hosts[guid]
                if not h then
                    local ok, lines = pcall(o.getVectorLines)
                    h = { orig = (ok and type(lines) == "table") and lines or {} }
                    S.hosts[guid] = h
                end
                pcall(function()
                    local F = local_frame(o)
                    -- A line's thickness is scaled by its host's scale (measured live
                    -- 2026-12-14: on the battlefield tile the ring came out as a blob).
                    -- |local x basis| is 1 / scale, so this keeps the on-table width the
                    -- same on every host; THICKNESS_REF is the standee scale the widths
                    -- were tuned on.
                    local k = math.sqrt(F.xx * F.xx + F.xy * F.xy + F.xz * F.xz) * THICKNESS_REF
                    local out = {}
                    for i = 1, #h.orig do
                        out[i] = h.orig[i]
                    end
                    for _, sp in ipairs(specs) do
                        local pts = {}
                        for i, p in ipairs(sp.pts) do
                            pts[i] = to_local(F, p)
                        end
                        out[#out + 1] = { points = pts, color = sp.color, thickness = sp.thickness * k }
                    end
                    o.setVectorLines(out)
                end)
            end
        end
        for guid in pairs(S.hosts) do
            if not frame[guid] then
                restore_host(guid)
            end
        end
    end

    ---Round to the line grid: a resting piece that settles by a hair must not
    ---redraw (and so flicker) its ring.
    local function q(v)
        return math.floor(v / Pointer.GRID + 0.5) * Pointer.GRID
    end

    ---Is the piece in somebody's hand, or in motion (held, tumbling, gliding)?
    ---A pointer never follows a piece through the air (owner, 2026-12-15: the
    ---ring and arrow span round a rolling die and trailed a dragged card).
    local function moving(o)
        local m = false
        pcall(function()
            if o.held_by_color ~= nil then
                m = true
            elseif o.resting == false then
                m = true
            elseif o.isSmoothMoving and o.isSmoothMoving() then
                m = true
            end
        end)
        return m
    end

    local function in_hand(guid)
        local found = false
        pcall(function()
            for _, pl in ipairs(Player.getPlayers()) do
                for _, o in ipairs(pl.getHandObjects()) do
                    if o.getGUID() == guid then
                        found = true
                    end
                end
            end
        end)
        return found
    end

    ---Refresh d.in_hand (every HAND_CHECK seconds: it costs a few CLR calls).
    local function refresh_hand(d, t, guid)
        if d.hand_t == nil or t - d.hand_t >= Pointer.HAND_CHECK then
            d.hand_t = t
            d.in_hand = in_hand(guid)
        end
        return d.in_hand
    end

    ---A card in a hand is marked by its glow only: world lines round a hand
    ---card float off it as the hand re-flows.
    local function glow(o, d, t)
        if d.glow_at == nil or t - d.glow_at >= Pointer.HIGHLIGHT_REARM then
            d.glow_at = t
            pcall(o.highlightOn, { 1, 0.82, 0.1 }, Pointer.HIGHLIGHT_SPAN)
        end
    end

    local function draw_point(t, pulse, frame)
        local d = S.point
        local host = fetch(d.host)
        if not host then
            S.point = nil
            return
        end
        local x, z = d.x, d.z
        local base_y = Pointer.GROUND_Y
        if d.follow then
            local o = fetch(d.guid)
            if not o then
                S.point = nil
                return
            end
            if refresh_hand(d, t, d.guid) then
                glow(o, d, t)
                SIG[#SIG + 1] = "P:hand"
                return
            end
            if moving(o) then
                SIG[#SIG + 1] = "P:moving"
                return
            end
            local p = pos_of(o)
            if not p then
                S.point = nil
                return
            end
            x, z, base_y = q(p.x), q(p.z), q(p.y)
        end
        local tip = base_y + d.top + (pulse and Pointer.PULSE_LIFT or 0)
        local r = d.radius + (pulse and Pointer.PULSE_RING_EXTRA or 0)
        SIG[#SIG + 1] = string.format("P:%.2f,%.2f,%.2f,%.2f", x, z, tip, r)
        if not d.follow then
            -- A spot is always a place to put something: the same green ring
            -- as a drag's destination, and no arrow (it reads badly on bare table).
            add(
                frame,
                d.host,
                Pointer.ring_points(x, Pointer.GROUND_Y, z, r, Pointer.RING_SEGMENTS),
                Pointer.GREEN,
                0.12
            )
            return
        end
        add(frame, d.host, Pointer.ring_points(x, Pointer.GROUND_Y, z, r, Pointer.RING_SEGMENTS), d.color, 0.1)
        for _, ln in ipairs(Pointer.arrow_points(x, tip, z)) do
            add(frame, d.host, ln, d.color, 0.14)
        end
    end

    ---The drag cue: a green ring where the piece goes and one still line to it
    ---from where the piece RESTS (owner, 2026-12-15: no sliding ghost; nothing
    ---that moves with the piece in the hand).
    local function draw_drag(t, pulse, frame)
        local d = S.drag
        local piece = fetch(d.guid)
        if not piece then
            S.drag = nil
            return
        end
        local hand = refresh_hand(d, t, d.guid)
        if hand then
            d.from = nil
        elseif not moving(piece) then
            local p = pos_of(piece)
            if p then
                d.from = { q(p.x), q(p.z) }
            end
        end
        local r = d.radius + ((pulse and not S.point) and Pointer.PULSE_RING_EXTRA or 0)
        local f = d.from
        SIG[#SIG + 1] = string.format("D:%.2f,%.2f,%.2f,%s", d.x, d.z, r, f and (f[1] .. "," .. f[2]) or "-")
        add(
            frame,
            d.host,
            Pointer.ring_points(d.x, Pointer.GROUND_Y, d.z, r, Pointer.RING_SEGMENTS),
            Pointer.GREEN,
            0.12
        )
        if not f then
            return
        end
        local dx, dz = d.x - f[1], d.z - f[2]
        local len = math.sqrt(dx * dx + dz * dz)
        if len <= 2 * d.radius + 0.4 then
            return
        end
        local ux, uz = dx / len, dz / len
        local ax, az = f[1] + ux * (d.radius + 0.15), f[2] + uz * (d.radius + 0.15)
        local bx, bz = d.x - ux * (r + 0.1), d.z - uz * (r + 0.1)
        local y = Pointer.GROUND_Y
        add(frame, d.host, { { x = ax, y = y, z = az }, { x = bx, y = y, z = bz } }, Pointer.LINE, 0.07)
        -- the arrow head at the ring: two strokes swept back from the tip
        local h = Pointer.DRAG_HEAD
        local c, sn = math.cos(math.rad(28)), math.sin(math.rad(28))
        add(frame, d.host, {
            { x = bx - (ux * c - uz * sn) * h, y = y, z = bz - (uz * c + ux * sn) * h },
            { x = bx, y = y, z = bz },
            { x = bx - (ux * c + uz * sn) * h, y = y, z = bz - (uz * c - ux * sn) * h },
        }, Pointer.LINE, 0.07)
    end

    local function ui_set(id, attr, value)
        pcall(UI.setAttribute, id, attr, value)
    end

    local function hud_write(h, on)
        if on then
            ui_set(h.id, "outline", Pointer.HUD_GLOW)
            ui_set(h.id, "outlineSize", Pointer.HUD_GLOW_SIZE)
        else
            ui_set(h.id, "outline", h.orig.outline or Pointer.NO_OUTLINE)
            ui_set(h.id, "outlineSize", h.orig.outlineSize or Pointer.NO_OUTLINE_SIZE)
        end
    end

    ---The pointed element's gold outline, steady (owner, 2026-12-15: the
    ---blinking was distracting).
    local function step_hud(_t, _pulse)
        local h = S.hud
        if h.on ~= true then
            h.on = true
            hud_write(h, true)
        end
    end

    local function step_highlight(t)
        local h = S.highlight
        local o = fetch(h.guid)
        if not o then
            S.highlight = nil
            return
        end
        if h.armed_at == nil or t - h.armed_at >= Pointer.HIGHLIGHT_REARM then
            h.armed_at = t
            pcall(o.highlightOn, h.color, Pointer.HIGHLIGHT_SPAN)
        end
    end

    local function destroy_pop(pp)
        local o = fetch(pp.text)
        if o then
            pcall(o.destruct)
        end
    end

    local function step_pops(t)
        if #S.pops == 0 then
            return
        end
        local keep = {}
        for _, pp in ipairs(S.pops) do
            local age = t - pp.t0
            local txt = fetch(pp.text)
            if not txt then -- removed by someone else: forget it
                pp.text = nil
            elseif age >= pp.life then
                pcall(txt.destruct)
            else
                if pp.target then
                    local u = fetch(pp.target)
                    local p = u and pos_of(u)
                    if p then
                        pp.base = p
                    end
                end
                local b = pp.base
                pcall(
                    txt.setPosition,
                    { b.x, b.y + pp.height + Pointer.pop_offset(pp.slot) + Pointer.pop_rise(age), b.z }
                )
                keep[#keep + 1] = pp
            end
        end
        S.pops = keep
    end

    ---One frame of every active device. Public for specs (drive the clock by
    ---setting Time.time, then call this). Never throws.
    ---@return boolean any_active
    function Pointer._tick()
        local t = now()
        local pulse = pulsing(t)
        if S.pulse_until and not pulse then
            S.pulse_until = nil
        end
        local frame = {}
        SIG = {}
        if S.point and not pcall(draw_point, t, pulse, frame) then
            S.point = nil
        end
        if S.drag and not pcall(draw_drag, t, pulse, frame) then
            S.drag = nil
        end
        if S.highlight and not pcall(step_highlight, t) then
            S.highlight = nil
        end
        if S.hud then
            pcall(step_hud, t, pulse)
        end
        pcall(step_pops, t)
        pcall(flush, frame, t)
        return any_active()
    end

    -- =========================================================
    -- The loop
    -- =========================================================

    local schedule

    local function step(g)
        if g ~= S.gen then
            return -- a stale loop
        end
        if S.in_schedule then
            -- Wait.time ran inline (busted's default mock): no real timer here,
            -- so do not recurse; the next API call draws again.
            S.running = false
            return
        end
        local ok, active = pcall(Pointer._tick)
        if (ok and active) or (not ok and any_active()) then
            schedule(g)
        else
            S.running = false
        end
    end

    schedule = function(g)
        S.in_schedule = true
        local ok = pcall(Wait.time, function()
            step(g)
        end, Pointer.TICK)
        S.in_schedule = false
        if not ok then
            S.running = false
        end
    end

    local function stop_loop()
        S.gen = S.gen + 1
        S.running = false
    end

    ---Draw one frame now and make sure the loop runs.
    local function start()
        pcall(Pointer._tick)
        if not any_active() then
            stop_loop()
            return
        end
        if not S.running then
            S.gen = S.gen + 1
            S.running = true
            schedule(S.gen)
        end
    end

    -- =========================================================
    -- Public API
    -- =========================================================

    ---The object every line is drawn on: one that never moves (the battlefield
    ---tile). Lines hosted on the pointed piece itself moved, tilted and span
    ---with it (owner, 2026-12-15).
    local function static_host(given)
        local g = given or (Config and Config.GUIDS and Config.GUIDS.battlefield)
        return fetch(g) and g or nil
    end

    ---Point at an object: a gold arrow above it and a ring pulsing on the
    ---ground round it, drawn on the object's own vector lines. Replaces the
    ---previous pointer (at_object or at_point).
    ---@param guid string
    ---opts: radius = ground ring radius (world inches; default from bounds),
    ---top = arrow tip height above the object's position (default from bounds),
    ---color = {r,g,b,a} (default gold).
    ---@param opts table|nil
    ---@return boolean found the object exists now
    function Pointer.at_object(guid, opts)
        opts = opts or {}
        local o = fetch(guid)
        local radius, top = Pointer.DEFAULT_RADIUS, Pointer.DEFAULT_TOP
        if o then
            radius, top = bounds_defaults(o)
        end
        S.point = {
            kind = "object",
            host = static_host(opts.host_guid) or guid,
            guid = guid,
            follow = true,
            radius = tonumber(opts.radius) or radius,
            top = tonumber(opts.top) or top,
            color = opts.color or Pointer.GOLD,
            t0 = now(),
        }
        start()
        return o ~= nil
    end

    ---Point at a bare board position. The lines need a host object: opts.host_guid,
    ---else the battlefield tile (Config.GUIDS.battlefield, the same lookup
    ---lua/setup.lua and lua/main.lua use; Bridge has no finder for it).
    ---@param x number
    ---@param z number
    ---opts: host_guid, radius (default 1), top = tip height over the ground
    ---(default POINT_TOP), color.
    ---@param opts table|nil
    ---@return boolean found the host exists now
    function Pointer.at_point(x, z, opts)
        opts = opts or {}
        local host = opts.host_guid or (Config and Config.GUIDS and Config.GUIDS.battlefield)
        S.point = {
            kind = "point",
            host = host,
            follow = false,
            x = tonumber(x) or 0,
            z = tonumber(z) or 0,
            radius = tonumber(opts.radius) or Pointer.DEFAULT_RADIUS,
            top = tonumber(opts.top) or Pointer.POINT_TOP,
            color = opts.color or Pointer.GOLD,
            t0 = now(),
        }
        start()
        return fetch(host) ~= nil
    end

    ---The drag cue: piece -> (x, z). Follows the piece if it moves. Replaces the
    ---previous drag cue.
    ---@param guid string the piece to drag
    ---@param x number target world x
    ---@param z number target world z
    ---@param opts table|nil { radius = the piece's base radius (default from bounds) }
    ---@return boolean found
    function Pointer.drag(guid, x, z, opts)
        opts = opts or {}
        local o = fetch(guid)
        S.drag = {
            guid = guid,
            host = static_host(opts.host_guid) or guid,
            x = tonumber(x) or 0,
            z = tonumber(z) or 0,
            radius = tonumber(opts.radius) or (o and base_radius(o)) or Pointer.DRAG_DEFAULT_RADIUS,
            t0 = now(),
        }
        start()
        return o ~= nil
    end

    local function target_key(target)
        if type(target) == "string" then
            return target
        end
        return string.format("%.2f,%.2f", tonumber(target.x or target[1]) or 0, tonumber(target.z or target[3]) or 0)
    end

    ---S262: `text` wrapped in a BBCode colour tag, "[ff5a4c]-3[-]", for a colour
    ---{r,g,b} or {1,0.35,0.3} (0..1 each, clamped; a missing channel is 1), or
    ---a six-digit hex string "ff5a4c". The one BBCode writer: the table cues
    ---(lua/cues.lua) colour their 3DText through it too.
    ---@param color table|string
    ---@param text string
    ---@return string
    function Pointer.bbcode(color, text)
        local function ch(v)
            local n = tonumber(v) or 1
            n = math.max(0, math.min(1, n))
            return string.format("%02x", math.floor(n * 255 + 0.5))
        end
        if type(color) == "string" and color:match("^%x%x%x%x%x%x$") then
            return "[" .. color:lower() .. "]" .. tostring(text) .. "[-]"
        end
        local c = type(color) == "table" and color or {}
        return "[" .. ch(c[1] or c.r) .. ch(c[2] or c.g) .. ch(c[3] or c.b) .. "]" .. tostring(text) .. "[-]"
    end

    ---A rising number: a 3DText over `target`, destroyed after its life. Pops on
    ---the same target stack upward instead of overlapping.
    ---@param target string|table a guid, or a position {x=,y=,z=} / {x,y,z}
    ---@param text string|number
    ---@param color table|nil {r,g,b}, default white
    ---opts: life = seconds (default 1.6), height = above the target (default 4),
    ---yaw = text yaw (default from the viewing seat), font_size (default 120).
    ---@param opts table|nil
    ---@return boolean spawned
    function Pointer.pop(target, text, color, opts)
        opts = opts or {}
        local base = nil
        local follow = nil
        if type(target) == "string" then
            local u = fetch(target)
            base = u and pos_of(u)
            follow = target
        elseif type(target) == "table" then
            local x = tonumber(target.x or target[1])
            local y = tonumber(target.y or target[2])
            local z = tonumber(target.z or target[3])
            if x and y and z then
                base = { x = x, y = y, z = z }
            end
        end
        if not base then
            return false
        end
        local key = target_key(target)
        local used = {}
        for _, pp in ipairs(S.pops) do
            if pp.key == key then
                used[pp.slot] = true
            end
        end
        local slot = 0
        while used[slot] do
            slot = slot + 1
        end
        local height = tonumber(opts.height) or Pointer.POP_HEIGHT
        local yaw = tonumber(opts.yaw) or Pointer.text_yaw(nil)
        local ok, obj = pcall(spawnObject, {
            type = "3DText",
            position = { base.x, base.y + height + Pointer.pop_offset(slot), base.z },
            rotation = { Pointer.POP_TILT, yaw, 0 },
        })
        if not ok or not obj then
            return false
        end
        local ok_g, guid = pcall(obj.getGUID)
        if not ok_g or type(guid) ~= "string" or guid == "" then
            pcall(obj.destruct)
            return false
        end
        local c = color or { 1, 1, 1 }
        -- S262: TextTool.setFontColor does nothing in TTS 2.0 (measured
        -- 2026-12-17), so a coloured pop is coloured by BBCode in its value;
        -- setFontColor stays below for a client that honours it.
        local value = tostring(text)
        if color ~= nil then
            value = Pointer.bbcode(c, value)
        end
        pcall(function()
            obj.TextTool.setValue(value)
            obj.TextTool.setFontSize(tonumber(opts.font_size) or Pointer.POP_FONT_SIZE)
            obj.TextTool.setFontColor({ c[1] or c.r or 1, c[2] or c.g or 1, c[3] or c.b or 1 })
        end)
        pcall(function()
            obj.interactable = false
        end)
        -- The mark a later sweep knows it by (a reload keeps the text and
        -- forgets this list).
        pcall(function()
            obj.setGMNotes(Pointer.POP_MARK)
        end)
        S.pops[#S.pops + 1] = {
            text = guid,
            target = follow,
            key = key,
            base = base,
            slot = slot,
            height = height,
            life = tonumber(opts.life) or Pointer.POP_LIFE,
            t0 = now(),
        }
        start()
        return true
    end

    ---Pulse an XmlUI element (a button id such as "enginePromptBtn1"): its outline
    ---(and its colors, when the original is known) alternate. Replaces the
    ---previous HUD pulse, restoring that element first.
    ---
    ---The originals restored on clear: opts.colors / opts.outline /
    ---opts.outlineSize when given, else UI.getAttribute (the XML-DECLARED value;
    ---right for every engine button whose look is not rewritten at runtime). A
    ---`colors` that is unknown is never written; an outline the element did not
    ---declare is restored as NO_OUTLINE (invisible).
    ---@param id string
    ---@param opts table|nil { colors, outline, outlineSize }
    function Pointer.hud(id, opts)
        opts = opts or {}
        if S.hud then
            hud_write(S.hud, false)
            S.hud = nil
        end
        local function declared(attr)
            local ok, v = pcall(UI.getAttribute, id, attr)
            if ok and type(v) == "string" and v ~= "" then
                return v
            end
            return nil
        end
        S.hud = {
            id = id,
            orig = {
                colors = opts.colors or declared("colors"),
                outline = opts.outline or declared("outline"),
                outlineSize = opts.outlineSize or declared("outlineSize"),
            },
            on = nil,
            t0 = now(),
        }
        start()
    end

    ---A steady glow on one object (re-armed every second). Replaces the previous.
    ---@param guid string
    ---@param color table|nil {r,g,b}, default gold
    function Pointer.highlight(guid, color)
        if S.highlight and S.highlight.guid ~= guid then
            local o = fetch(S.highlight.guid)
            if o then
                pcall(o.highlightOff)
            end
        end
        S.highlight = { guid = guid, color = color or { 1, 0.82, 0.1 }, armed_at = nil }
        start()
    end

    ---A short stronger flash of the current pointer (bigger ring, faster and
    ---higher bounce, faster HUD pulse) for PULSE_SECONDS: the player clicked the
    ---wrong thing.
    function Pointer.pulse()
        S.pulse_until = now() + Pointer.PULSE_SECONDS
        if any_active() then
            start()
        end
    end

    ---Remove everything, or one kind: "point", "drag", "hud", "highlight", "pop".
    ---Restores every object's vector lines to what they were before Pointer drew
    ---on it, destroys spawned texts, restores HUD attributes, and stops the loop
    ---when nothing is left. Never throws.
    ---@param kind string|nil
    function Pointer.clear(kind)
        local all = (kind == nil)
        if all or kind == "point" then
            S.point = nil
        end
        if all or kind == "drag" then
            S.drag = nil
        end
        if (all or kind == "hud") and S.hud then
            pcall(hud_write, S.hud, false)
            S.hud = nil
        end
        if (all or kind == "highlight") and S.highlight then
            local o = fetch(S.highlight.guid)
            if o then
                pcall(o.highlightOff)
            end
            S.highlight = nil
        end
        if all or kind == "pop" then
            for _, pp in ipairs(S.pops) do
                pcall(destroy_pop, pp)
            end
            S.pops = {}
        end
        if all then
            S.pulse_until = nil
        end
        -- redraw what is left; hosts nobody draws on get their old lines back
        if any_active() then
            pcall(Pointer._tick)
        else
            SIG = {}
            pcall(flush, {})
            stop_loop()
        end
    end

    ---The GM note every pop carries (Pointer.sweep_pops finds leftovers by it).
    Pointer.POP_MARK = "lesson_pointer_pop"

    ---Destroy every pop text this pointer does not know (a reload's leftovers),
    ---found by POP_MARK. Never throws.
    ---@return integer destroyed
    function Pointer.sweep_pops()
        local live = {}
        for _, pp in ipairs(S.pops) do
            live[pp.text] = true
        end
        local ok, all = pcall(getAllObjects)
        local n = 0
        for _, o in ipairs((ok and type(all) == "table") and all or {}) do
            local ok_n, notes = pcall(function()
                return o.getGMNotes()
            end)
            if ok_n and notes == Pointer.POP_MARK then
                local ok_g, g = pcall(function()
                    return o.getGUID()
                end)
                if not (ok_g and live[g]) then
                    pcall(function()
                        o.destruct()
                    end)
                    n = n + 1
                end
            end
        end
        return n
    end

    local function plain_vec(p)
        return { tonumber(p.x or p[1]) or 0, tonumber(p.y or p[2]) or 0, tonumber(p.z or p[3]) or 0 }
    end

    ---The objects drawn on now and their own lines (plain tables, for a save):
    ---{ [guid] = { {points = {{x,y,z}...}, color = {r,g,b,a}, thickness, loop, square}, ... } }.
    ---@return table
    function Pointer.host_record()
        local out = {}
        for guid, h in pairs(S.hosts) do
            local lines = {}
            for i, l in ipairs(h.orig or {}) do
                local pts = {}
                for j, p in ipairs(l.points or {}) do
                    pts[j] = plain_vec(p)
                end
                local c = l.color
                local col = nil
                if c ~= nil then
                    pcall(function()
                        col = { c.r or c[1] or 1, c.g or c[2] or 1, c.b or c[3] or 1, c.a or c[4] or 1 }
                    end)
                end
                lines[i] = { points = pts, color = col, thickness = l.thickness, loop = l.loop, square = l.square }
            end
            out[guid] = lines
        end
        return out
    end

    ---After a reload: give each recorded object its own lines back (what
    ---host_record saved), dropping the pointer's drawings saved with it.
    ---@param rec table
    function Pointer.restore_hosts(rec)
        for guid, lines in pairs(type(rec) == "table" and rec or {}) do
            local o = fetch(guid)
            if o then
                local out = {}
                for i, l in ipairs(type(lines) == "table" and lines or {}) do
                    local pts = {}
                    for j, p in ipairs(l.points or {}) do
                        pts[j] = Vector and Vector(p[1], p[2], p[3]) or p
                    end
                    out[i] =
                        { points = pts, color = l.color, thickness = l.thickness, loop = l.loop, square = l.square }
                end
                pcall(o.setVectorLines, out)
            end
        end
    end

    ---What is shown right now (for specs and the lesson runner's assertions).
    ---Fields: point = {kind, guid, x, z}|nil, drag = {guid, x, z}|nil,
    ---hud = id|nil, highlight = guid|nil, pops = integer, loop = boolean,
    ---pulse = boolean.
    ---@return table
    function Pointer.active()
        local out = {
            pops = #S.pops,
            loop = S.running and true or false,
            pulse = pulsing(now()),
        }
        if S.point then
            out.point = { kind = S.point.kind, guid = S.point.guid or S.point.host, x = S.point.x, z = S.point.z }
        end
        if S.drag then
            out.drag = { guid = S.drag.guid, x = S.drag.x, z = S.drag.z }
        end
        if S.hud then
            out.hud = S.hud.id
        end
        if S.highlight then
            out.highlight = S.highlight.guid
        end
        return out
    end
end
