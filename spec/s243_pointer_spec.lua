-- S243: lua/pointer.lua, the tutorial's visual devices (the table shows what
-- to click and where to drag, with sound off and text unread). Styles chosen
-- by the owner from a live prototype on 2026-12-14:
--
--   * at_object / at_point: a gold arrow bouncing over the thing + a ring
--     pulsing on the ground round it (world y 1.15, above the board).
--   * drag: a faint line piece -> target, a green ring at the target, and a
--     white double ring with a grab arrow sliding along it (smooth step).
--   * pop: a rising 3DText number, destroyed after its life; stacked upward.
--   * hud: an XmlUI button pulsing; clear restores its original attributes.
--   * highlight: a steady glow, removed on clear.
--
-- Every device draws through per-OBJECT vector lines (never the engine's one
-- Global.setVectorLines channel) and runs off ONE timer loop with a
-- generation counter. The specs drive the clock (Time.time) and the loop's
-- tick directly.

require("config")
require("pointer")

local EPS = 1e-6

local function near(a, b, eps)
    return math.abs(a - b) <= (eps or 1e-4)
end

describe("S243 Pointer", function()
    local world, spawned, ui_writes, ui_declared, global_lines_calls

    local function fake(guid, x, y, z, opts)
        opts = opts or {}
        local o = {
            pos = { x = x, y = y, z = z },
            lines = opts.lines or {},
            set_calls = 0,
            dead = false,
            hl = nil,
            hl_off = 0,
            text = nil,
        }
        o.getGUID = function()
            return guid
        end
        o.getPosition = function()
            if o.dead then
                error("CLR NullReferenceException")
            end
            return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
        end
        o.setPosition = function(p)
            o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
        end
        o.positionToLocal = function(v)
            return { x = v.x - o.pos.x, y = v.y - o.pos.y, z = v.z - o.pos.z }
        end
        o.getVectorLines = function()
            return o.lines
        end
        o.setVectorLines = function(l)
            if o.dead then
                error("CLR NullReferenceException")
            end
            o.lines = l
            o.set_calls = o.set_calls + 1
        end
        o.getBounds = function()
            return {
                center = { x = o.pos.x, y = o.pos.y + 1, z = o.pos.z },
                size = { x = 1.2, y = 2, z = 1.2 },
                offset = { x = 0, y = 1, z = 0 },
            }
        end
        o.highlightOn = function(c)
            o.hl = c
        end
        o.highlightOff = function()
            o.hl = nil
            o.hl_off = o.hl_off + 1
        end
        o.isDestroyed = function()
            return o.dead
        end
        o.destruct = function()
            o.dead = true
            world[guid] = nil
        end
        o.TextTool = {
            setValue = function(s)
                o.text = s
            end,
            setFontSize = function() end,
            setFontColor = function() end,
        }
        world[guid] = o
        return o
    end

    local function lines_of(o, origin_count)
        local out = {}
        for i = (origin_count or 0) + 1, #o.lines do
            out[#out + 1] = o.lines[i]
        end
        return out
    end

    local function tick_at(t)
        _G.Time.time = t
        Pointer._tick()
    end

    before_each(function()
        _tts_mock.snapshot()
        _tts_mock.wait_time_defer(true)
        Pointer._reset()
        world = {}
        spawned = {}
        ui_writes = {}
        ui_declared = {}
        global_lines_calls = 0
        _G.Time.time = 0
        _G.getObjectFromGUID = function(g)
            return world[g]
        end
        local n = 0
        _G.spawnObject = function(params)
            n = n + 1
            local p = params.position
            local o = fake("txt" .. n, p[1] or p.x, p[2] or p.y, p[3] or p.z)
            o.params = params
            spawned[#spawned + 1] = o
            return o
        end
        _G.UI.setAttribute = function(id, attr, value)
            ui_writes[#ui_writes + 1] = { id = id, attr = attr, value = value }
        end
        _G.UI.getAttribute = function(id, attr)
            return ui_declared[id .. "." .. attr]
        end
        _G.Global.setVectorLines = function()
            global_lines_calls = global_lines_calls + 1
        end
        Config.GUIDS.battlefield = "bf0001"
    end)

    after_each(function()
        Pointer._reset()
        _tts_mock.restore()
    end)

    -- ------------------------------------------------------------------
    describe("pure geometry", function()
        it("bounces between 0 and 0.35 above the tip, faster and higher when pulsed", function()
            assert.is_true(near(Pointer.bounce(0), 0))
            assert.is_true(near(Pointer.bounce(math.pi / 8), 0.35))
            assert.is_true(near(Pointer.bounce(math.pi / 4), 0, 1e-9))
            assert.is_true(Pointer.bounce(math.pi / 16, true) > Pointer.bounce(math.pi / 8))
        end)

        it("pulses the ring radius by 0.12 round its base, wider when pulsed", function()
            assert.is_true(near(Pointer.ring_radius(1, 0), 1))
            assert.is_true(near(Pointer.ring_radius(1, math.pi / 12), 1.12))
            assert.is_true(near(Pointer.ring_radius(1, 0, true), 1 + Pointer.PULSE_RING_EXTRA))
        end)

        it("builds a closed ring of n+1 points at radius r and height y", function()
            local pts = Pointer.ring_points(2, 1.15, -3, 0.5, 8)
            assert.are.equal(9, #pts)
            for _, p in ipairs(pts) do
                assert.is_true(near(math.sqrt((p.x - 2) ^ 2 + (p.z + 3) ^ 2), 0.5))
                assert.are.equal(1.15, p.y)
            end
            assert.is_true(near(pts[1].x, pts[9].x) and near(pts[1].z, pts[9].z))
        end)

        it("builds an arrow whose shaft and both heads meet at the tip", function()
            local arrow = Pointer.arrow_points(1, 4, 2)
            assert.are.equal(3, #arrow)
            local shaft = arrow[1]
            assert.is_true(near(shaft[2].y, 4) and near(shaft[1].y, 4 + Pointer.SHAFT_LEN))
            for _, head in ipairs({ arrow[2], arrow[3] }) do
                assert.is_true(near(head[2].x, 1) and near(head[2].y, 4) and near(head[2].z, 2))
                assert.is_true(near(head[1].y, 4 + Pointer.HEAD))
            end
        end)

        it("slides with smooth step: ends, middle, pause, repeat", function()
            assert.is_true(near(Pointer.slide_fraction(0), 0))
            assert.is_true(near(Pointer.slide_fraction(0.8), 0.5))
            assert.is_true(near(Pointer.slide_fraction(1.6), 1))
            assert.is_true(near(Pointer.slide_fraction(2.0), 1)) -- the pause
            assert.is_true(near(Pointer.slide_fraction(2.2), 0)) -- the repeat
            assert.is_true(Pointer.slide_fraction(0.2) < 0.2 / 1.6) -- eased in
            local x, z = Pointer.slide_pos(0, 0, 6, -4, 0.8)
            assert.is_true(near(x, 3) and near(z, -2))
            x, z = Pointer.slide_pos(0, 0, 6, -4, 1.6)
            assert.is_true(near(x, 6) and near(z, -4))
        end)

        it("rises 1.4 over 1.2 s and stacks pops a step apart", function()
            assert.is_true(near(Pointer.pop_rise(0), 0))
            assert.is_true(near(Pointer.pop_rise(0.6), 0.7))
            assert.is_true(near(Pointer.pop_rise(5), 1.4))
            assert.are.equal(0, Pointer.pop_offset(0))
            assert.is_true(near(Pointer.pop_offset(2), 2 * Pointer.POP_STACK_STEP))
        end)

        it("faces the text to the viewing seat", function()
            assert.are.equal(180, Pointer.text_yaw("player1"))
            assert.are.equal(0, Pointer.text_yaw("player2"))
        end)
    end)

    -- ------------------------------------------------------------------
    describe("at_object", function()
        it("draws on the object's own lines in local space, then clear restores its old lines", function()
            local own = { points = { { 0, 0, 0 }, { 1, 0, 0 } }, color = { 1, 0, 0 } }
            local a = fake("aaa111", 5, 2, -3, { lines = { own } })
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            tick_at(0)
            assert.are.equal(own, a.lines[1]) -- the standee's own line kept
            local ours = lines_of(a, 1)
            assert.are.equal(4, #ours) -- ring + shaft + two heads
            local ring = ours[1]
            for _, p in ipairs(ring.points) do
                assert.is_true(near(p.y, 1.15 - 2)) -- world 1.15 in local space
                assert.is_true(near(math.sqrt(p.x ^ 2 + p.z ^ 2), 1))
            end
            local shaft = ours[2]
            assert.is_true(near(shaft.points[2].x, 0) and near(shaft.points[2].z, 0))
            assert.is_true(near(shaft.points[2].y, 3)) -- tip: top + bounce(0)
            Pointer.clear()
            assert.are.equal(1, #a.lines)
            assert.are.equal(own, a.lines[1])
            assert.is_nil(Pointer.active().point)
        end)

        it("defaults radius and top from the object's bounds", function()
            local a = fake("aaa111", 0, 1, 0)
            Pointer.at_object("aaa111")
            tick_at(0)
            local ring = lines_of(a)[1]
            local r = math.sqrt(ring.points[1].x ^ 2 + ring.points[1].z ^ 2)
            assert.is_true(r > 0.6) -- at least the base half-width
            local tip = lines_of(a)[2].points[2]
            assert.is_true(tip.y > 2) -- above the object's top (bounds top 2 above pos)
        end)

        it("a second at_object replaces the first", function()
            local a = fake("aaa111", 0, 1, 0)
            local b = fake("bbb222", 4, 1, 0)
            Pointer.at_object("aaa111")
            tick_at(0)
            Pointer.at_object("bbb222")
            tick_at(0.04)
            assert.are.equal(0, #a.lines)
            assert.is_true(#b.lines > 0)
            assert.are.equal("bbb222", Pointer.active().point.guid)
        end)

        it("bounces over time (the tip moves between ticks)", function()
            local a = fake("aaa111", 0, 1, 0)
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            tick_at(0)
            local y0 = lines_of(a)[2].points[2].y
            tick_at(math.pi / 8)
            local y1 = lines_of(a)[2].points[2].y
            assert.is_true(near(y1 - y0, 0.35))
        end)
    end)

    describe("at_point", function()
        it("draws over a board position on the battlefield host by default", function()
            local bf = fake("bf0001", 0, 1, 0)
            Pointer.at_point(3, -2, { radius = 0.5 })
            tick_at(0)
            local ring = lines_of(bf)[1]
            local p = ring.points[1]
            assert.is_true(near(math.sqrt((p.x - 3) ^ 2 + (p.z + 2) ^ 2), 0.5))
            Pointer.clear("point")
            assert.are.equal(0, #bf.lines)
        end)

        it("uses opts.host_guid when given", function()
            local h = fake("hhh333", 0, 0, 0)
            local bf = fake("bf0001", 0, 1, 0)
            Pointer.at_point(3, -2, { host_guid = "hhh333" })
            tick_at(0)
            assert.is_true(#h.lines > 0)
            assert.are.equal(0, #bf.lines)
        end)
    end)

    -- ------------------------------------------------------------------
    describe("drag", function()
        it("recomputes the path from the piece's live position every tick", function()
            local piece = fake("ppp444", 0, 1, 0)
            Pointer.drag("ppp444", 6, 0, { radius = 0.6 })
            tick_at(0)
            local path = lines_of(piece)[1]
            assert.is_true(near(path.points[1].x, 0) and near(path.points[2].x, 6))
            piece.pos = { x = 2, y = 1, z = 0 }
            tick_at(0.04)
            path = lines_of(piece)[1]
            -- local space of the moved piece: start at its centre, end 4 ahead
            assert.is_true(near(path.points[1].x, 0) and near(path.points[2].x, 4))
        end)

        it("draws the green target ring and slides the ghost to the target", function()
            local piece = fake("ppp444", 0, 1, 0)
            Pointer.drag("ppp444", 6, 0, { radius = 0.6 })
            tick_at(1.6)
            local ours = lines_of(piece)
            local target = ours[2]
            assert.are.same(Pointer.GREEN, target.color)
            local ghost = ours[3]
            local cx = 0
            for i = 1, #ghost.points - 1 do
                cx = cx + ghost.points[i].x
            end
            cx = cx / (#ghost.points - 1)
            assert.is_true(near(cx, 6, 1e-3)) -- the ghost sits on the target
            assert.are.equal("ppp444", Pointer.active().drag.guid)
        end)
    end)

    -- ------------------------------------------------------------------
    describe("pop", function()
        it("spawns one text facing the viewer, rises, and is destroyed at end of life", function()
            fake("uuu555", 2, 1, 2)
            Pointer.pop("uuu555", "-3", { 1, 0.2, 0.2 })
            assert.are.equal(1, #spawned)
            local tx = spawned[1]
            assert.are.equal("3DText", tx.params.type)
            assert.are.equal("-3", tx.text)
            assert.are.equal(180, tx.params.rotation[2])
            local y0 = tx.pos.y
            tick_at(0.6)
            assert.is_true(near(tx.pos.y - y0, 0.7))
            tick_at(1.7)
            assert.is_true(tx.dead)
            assert.are.equal(0, Pointer.active().pops)
        end)

        it("stacks a second pop on the same target upward", function()
            fake("uuu555", 2, 1, 2)
            Pointer.pop("uuu555", "-3")
            Pointer.pop("uuu555", "+1")
            assert.are.equal(2, #spawned)
            assert.is_true(near(spawned[2].pos.y - spawned[1].pos.y, Pointer.POP_STACK_STEP))
        end)

        it("pops at a bare {x,y,z} position too", function()
            Pointer.pop({ x = 1, y = 1, z = 1 }, "5")
            assert.are.equal(1, #spawned)
            assert.is_true(near(spawned[1].pos.x, 1))
        end)

        it("clear destroys a live pop", function()
            fake("uuu555", 2, 1, 2)
            Pointer.pop("uuu555", "-3")
            tick_at(0.3)
            Pointer.clear("pop")
            assert.is_true(spawned[1].dead)
            assert.are.equal(0, Pointer.active().pops)
        end)

        it("keeps rising where it was when the unit is destroyed mid-pop", function()
            local u = fake("uuu555", 2, 1, 2)
            Pointer.pop("uuu555", "-3")
            u.destruct()
            assert.has_no.errors(function()
                tick_at(0.6)
            end)
            assert.is_false(spawned[1].dead)
            tick_at(2)
            assert.is_true(spawned[1].dead)
        end)
    end)

    -- ------------------------------------------------------------------
    describe("hud", function()
        it("pulses with its own writes and restores the declared values on clear", function()
            ui_declared["enginePromptBtn1.colors"] = "#2d5a27|#3d7a37|#1d4a17|#2d5a2788"
            ui_declared["enginePromptBtn1.outline"] = "#123456"
            ui_declared["enginePromptBtn1.outlineSize"] = "2 2"
            Pointer.hud("enginePromptBtn1")
            tick_at(0)
            assert.is_true(#ui_writes > 0)
            local n = #ui_writes
            tick_at(0.04) -- same phase: no rewrite
            assert.are.equal(n, #ui_writes)
            tick_at(Pointer.HUD_HALF_PERIOD + 0.01) -- phase flip
            assert.is_true(#ui_writes > n)
            ui_writes = {}
            Pointer.clear("hud")
            local last = {}
            for _, w in ipairs(ui_writes) do
                assert.are.equal("enginePromptBtn1", w.id)
                last[w.attr] = w.value
            end
            assert.are.equal("#2d5a27|#3d7a37|#1d4a17|#2d5a2788", last.colors)
            assert.are.equal("#123456", last.outline)
            assert.are.equal("2 2", last.outlineSize)
        end)

        it("leaves colors alone when the original is unknown and restores an invisible outline", function()
            Pointer.hud("someBtn")
            tick_at(0)
            for _, w in ipairs(ui_writes) do
                assert.are_not.equal("colors", w.attr)
            end
            ui_writes = {}
            Pointer.clear()
            local last = {}
            for _, w in ipairs(ui_writes) do
                last[w.attr] = w.value
            end
            assert.are.equal(Pointer.NO_OUTLINE, last.outline)
            assert.is_nil(last.colors)
        end)
    end)

    describe("highlight", function()
        it("glows and clear switches it off", function()
            local a = fake("aaa111", 0, 1, 0)
            Pointer.highlight("aaa111", { 1, 1, 0 })
            tick_at(0)
            assert.is_not_nil(a.hl)
            Pointer.clear("highlight")
            assert.is_nil(a.hl)
            assert.is_true(a.hl_off > 0)
            assert.is_nil(Pointer.active().highlight)
        end)
    end)

    -- ------------------------------------------------------------------
    describe("the loop", function()
        it("keeps serving the other devices when an object is destroyed mid-loop", function()
            local a = fake("aaa111", 0, 1, 0)
            local piece = fake("ppp444", 3, 1, 0)
            Pointer.at_object("aaa111")
            Pointer.drag("ppp444", 6, 0)
            tick_at(0)
            a.dead = true -- a dead handle still returned by getObjectFromGUID
            local before = piece.set_calls
            assert.has_no.errors(function()
                tick_at(0.04)
            end)
            assert.is_true(piece.set_calls > before)
            assert.is_nil(Pointer.active().point)
            world.aaa111 = nil -- now gone entirely
            assert.has_no.errors(function()
                tick_at(0.08)
                Pointer.clear()
            end)
        end)

        it("stops when nothing is active and restarts on the next call", function()
            fake("aaa111", 0, 1, 0)
            Pointer.at_object("aaa111")
            assert.is_true(Pointer.active().loop)
            assert.are.equal(1, _tts_mock.wait_time_pending())
            _tts_mock.wait_time_step()
            assert.are.equal(1, _tts_mock.wait_time_pending()) -- rescheduled
            Pointer.clear()
            assert.is_false(Pointer.active().loop)
            _tts_mock.wait_time_step() -- the stale callback dies
            assert.are.equal(0, _tts_mock.wait_time_pending())
            Pointer.at_object("aaa111")
            assert.is_true(Pointer.active().loop)
            assert.are.equal(1, _tts_mock.wait_time_pending())
        end)

        it("stops by itself when the last pop expires", function()
            fake("uuu555", 2, 1, 2)
            Pointer.pop("uuu555", "1", nil, { life = 0.5 })
            _G.Time.time = 1
            _tts_mock.wait_time_step()
            assert.is_false(Pointer.active().loop)
            assert.are.equal(0, _tts_mock.wait_time_pending())
        end)

        it("does not recurse when Wait.time runs inline (as in most specs)", function()
            _tts_mock.wait_time_defer(false)
            local a = fake("aaa111", 0, 1, 0)
            assert.has_no.errors(function()
                Pointer.at_object("aaa111")
            end)
            assert.is_true(#a.lines > 0) -- drawn straight away
            assert.are.equal(1, a.set_calls) -- once: the inline callback did not tick again
            assert.is_false(Pointer.active().loop)
        end)

        it("a stale loop dies when clear and a new call land before its callback", function()
            fake("aaa111", 0, 1, 0)
            Pointer.at_object("aaa111")
            Pointer.clear()
            Pointer.at_object("aaa111")
            assert.are.equal(2, _tts_mock.wait_time_pending()) -- the stale one + the new one
            _tts_mock.wait_time_step()
            assert.are.equal(1, _tts_mock.wait_time_pending()) -- only one loop goes on
        end)

        it("never touches Global.setVectorLines", function()
            fake("aaa111", 0, 1, 0)
            fake("ppp444", 3, 1, 0)
            fake("bf0001", 0, 1, 0)
            Pointer.at_object("aaa111")
            Pointer.drag("ppp444", 6, 0)
            Pointer.highlight("aaa111")
            Pointer.pop("aaa111", "2")
            Pointer.hud("enginePromptBtn1")
            for i = 0, 30 do
                tick_at(i * 0.1)
            end
            Pointer.at_point(1, 1)
            tick_at(4)
            Pointer.clear()
            assert.are.equal(0, global_lines_calls)
        end)

        it("clear(kind) removes only that kind", function()
            local a = fake("aaa111", 0, 1, 0)
            fake("ppp444", 3, 1, 0)
            Pointer.at_object("aaa111")
            Pointer.drag("ppp444", 6, 0)
            tick_at(0)
            Pointer.clear("drag")
            local act = Pointer.active()
            assert.is_nil(act.drag)
            assert.are.equal("aaa111", act.point.guid)
            assert.is_true(act.loop)
            assert.is_true(#a.lines > 0)
        end)

        it("merges two devices drawing on the same object and restores once", function()
            local own = { points = { { 0, 0, 0 }, { 1, 0, 0 } } }
            local a = fake("aaa111", 0, 1, 0, { lines = { own } })
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            Pointer.drag("aaa111", 5, 0)
            tick_at(0)
            assert.are.equal(own, a.lines[1])
            assert.is_true(#a.lines >= 1 + 4 + 6)
            Pointer.clear("point")
            tick_at(0.04)
            assert.are.equal(own, a.lines[1])
            Pointer.clear()
            assert.are.equal(1, #a.lines)
            assert.are.equal(own, a.lines[1])
        end)

        it("pulse is a short boost of the current pointer", function()
            fake("aaa111", 0, 1, 0)
            Pointer.at_object("aaa111")
            tick_at(10)
            Pointer.pulse()
            assert.is_true(Pointer.active().pulse)
            tick_at(10 + Pointer.PULSE_SECONDS + EPS + 0.01)
            assert.is_false(Pointer.active().pulse)
        end)
    end)
end)
