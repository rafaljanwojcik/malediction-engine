-- S243: lua/pointer.lua, the tutorial's visual devices (the table shows what
-- to click and where to drag, with sound off and text unread). Pointer v2
-- (owner's playtest feedback, 2026-12-15):
--
--   * at_object / at_point: a still gold arrow over the thing + a still ring
--     on the ground round it (world y 1.15, above the board), drawn on the
--     battlefield tile (a host that never moves), not on the pointed piece;
--     hidden while the piece is held / not resting / smooth-moving; a card in
--     a hand gets a glow only.
--   * drag: one still line with an arrow head from where the piece last
--     rested to a green ring at the target (no sliding ghost).
--   * pop: a rising 3DText number, destroyed after its life; stacked upward.
--   * hud: a steady gold outline on an XmlUI element; clear restores it.
--   * highlight: a steady glow, removed on clear.
--
-- Every device draws through per-OBJECT vector lines (never the engine's one
-- Global.setVectorLines channel) and runs off ONE timer loop with a
-- generation counter; an unchanged drawing is not written again (only every
-- REWRITE_S). The specs drive the clock (Time.time) and the loop's tick
-- directly. Pointer.bounce / ring_radius / slide_* are still exported (and
-- pinned below) though v2 no longer animates with them.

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
            assert.are.equal(0, Pointer.text_yaw("player1"))
            assert.are.equal(180, Pointer.text_yaw("player2"))
        end)
    end)

    -- ------------------------------------------------------------------
    describe("at_object", function()
        it("draws on the battlefield, never on the pointed piece", function()
            local own = { points = { { 0, 0, 0 }, { 1, 0, 0 } } }
            local bf = fake("bf0001", 1, 0.5, -1, { lines = { own } })
            local a = fake("aaa111", 5, 2, -3, { lines = { { points = {} } } })
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            tick_at(0)
            assert.are.equal(0, a.set_calls, "no line on the pointed piece")
            assert.are.equal(1, #a.lines)
            assert.are.equal(own, bf.lines[1], "the battlefield keeps its own lines")
            local ours = lines_of(bf, 1)
            assert.are.equal(4, #ours) -- ring + shaft + two heads
            for _, p in ipairs(ours[1].points) do
                -- in the battlefield's local space: world (5, 1.15, -3) round the piece
                assert.is_true(near(p.y, 1.15 - 0.5))
                assert.is_true(near(math.sqrt((p.x - 4) ^ 2 + (p.z + 2) ^ 2), 1))
            end
            local tip = ours[2].points[2]
            assert.is_true(near(tip.x, 4) and near(tip.z, -2) and near(tip.y, 2 + 3 - 0.5))
            assert.are.equal("aaa111", Pointer.active().point.guid, "active() names the piece, not the host")
            Pointer.clear()
            assert.are.equal(1, #bf.lines)
            assert.are.equal(own, bf.lines[1])
            assert.are.equal(0, a.set_calls)
        end)

        it("with no battlefield to host them, falls back to the object's own lines and restores them", function()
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

        it("is still: an unchanged drawing is not written again until REWRITE_S", function()
            local bf = fake("bf0001", 0, 0, 0)
            local a = fake("aaa111", 0, 1, 0)
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            tick_at(0)
            assert.are.equal(1, bf.set_calls)
            local y0 = lines_of(bf)[2].points[2].y
            tick_at(math.pi / 8) -- where v1's bounce peaked
            tick_at(1)
            a.pos = { x = 0.01, y = 1.01, z = -0.01 } -- settles by a hair: under the 0.05 grid
            tick_at(2)
            assert.are.equal(1, bf.set_calls, "nothing changed: no rewrite")
            assert.are.equal(y0, lines_of(bf)[2].points[2].y)
            tick_at(Pointer.REWRITE_S + 0.01)
            assert.are.equal(2, bf.set_calls, "rewritten once REWRITE_S has passed")
            a.pos = { x = 2, y = 1, z = 0 }
            tick_at(Pointer.REWRITE_S + 0.05)
            assert.are.equal(3, bf.set_calls, "a moved piece is redrawn at once")
            assert.is_true(near(lines_of(bf)[2].points[2].x, 2))
        end)

        it("hides the ring and arrow while the piece is held, tumbling or gliding", function()
            local bf = fake("bf0001", 0, 0, 0)
            local a = fake("aaa111", 0, 1, 0)
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            tick_at(0)
            assert.are.equal(4, #bf.lines)
            a.held_by_color = "Red"
            tick_at(0.1)
            assert.are.equal(0, #bf.lines, "held: nothing drawn")
            a.held_by_color = nil
            tick_at(0.2)
            assert.are.equal(4, #bf.lines, "back at rest: drawn again")
            a.resting = false
            tick_at(0.3)
            assert.are.equal(0, #bf.lines, "tumbling: nothing drawn")
            a.resting = true
            a.isSmoothMoving = function()
                return true
            end
            tick_at(0.4)
            assert.are.equal(0, #bf.lines, "gliding: nothing drawn")
            assert.are.equal("aaa111", Pointer.active().point.guid, "still the pointer's target")
            assert.are.equal(0, a.set_calls)
        end)

        it("a card in a hand gets a glow only, no lines", function()
            local bf = fake("bf0001", 0, 0, 0)
            local card = fake("ccc666", 0, 3, -20)
            local real = Player.getPlayers
            rawset(Player, "getPlayers", function()
                return {
                    {
                        getHandObjects = function()
                            return { card }
                        end,
                    },
                }
            end)
            Pointer.at_object("ccc666")
            tick_at(0)
            rawset(Player, "getPlayers", real)
            assert.are.equal(0, #bf.lines)
            assert.are.equal(0, bf.set_calls)
            assert.are.equal(0, card.set_calls)
            assert.is_not_nil(card.hl, "the card glows")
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
            -- a bare spot (follow = false) is a place to put something: only a
            -- green ring, as a drag's destination, and no arrow
            assert.are.equal(1, #bf.lines, "the ring only: no shaft, no heads")
            assert.are.same(Pointer.GREEN, ring.color)
            assert.is_true(near(ring.thickness, 0.12 * 1.8), "0.12 at the standee-scale reference")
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
        it("draws a green ring at the target and one still line with an arrow head, no ghost", function()
            local bf = fake("bf0001", 0, 0, 0)
            local piece = fake("ppp444", 0, 1, 0)
            Pointer.drag("ppp444", 6, 0, { radius = 0.6 })
            tick_at(0)
            assert.are.equal(0, piece.set_calls, "nothing on the piece")
            local ours = lines_of(bf)
            assert.are.equal(3, #ours, "ring + line + head: no ghost ring, no grab arrow")
            local ring = ours[1]
            assert.are.same(Pointer.GREEN, ring.color)
            for _, p in ipairs(ring.points) do
                assert.is_true(near(math.sqrt((p.x - 6) ^ 2 + p.z ^ 2), 0.6))
            end
            local line = ours[2]
            assert.are.same(Pointer.LINE, line.color)
            assert.are.equal(2, #line.points)
            assert.is_true(near(line.points[1].x, 0.75) and near(line.points[2].x, 5.3))
            local head = ours[3]
            assert.are.equal(3, #head.points)
            assert.is_true(near(head.points[2].x, 5.3), "the head's tip ends the line")
            assert.is_true(head.points[1].x < 5.3 and head.points[3].x < 5.3, "swept back from the tip")
            tick_at(1.6)
            assert.are.equal(1, bf.set_calls, "still: no rewrite over time")
            assert.are.equal("ppp444", Pointer.active().drag.guid)
        end)

        it("the line starts where the piece last rested, not where the hand carries it", function()
            local bf = fake("bf0001", 0, 0, 0)
            local piece = fake("ppp444", 0, 1, 0)
            Pointer.drag("ppp444", 6, 0, { radius = 0.6 })
            tick_at(0)
            local writes = bf.set_calls
            piece.held_by_color = "Red"
            piece.pos = { x = 2, y = 3, z = 1 }
            tick_at(0.04)
            assert.are.equal(writes, bf.set_calls, "held: the drawing stays as it was")
            assert.is_true(near(lines_of(bf)[2].points[1].x, 0.75))
            piece.held_by_color = nil
            piece.pos = { x = 2, y = 1, z = 0 }
            tick_at(0.08)
            assert.is_true(bf.set_calls > writes)
            assert.is_true(near(lines_of(bf)[2].points[1].x, 2.75), "from the new rest spot")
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
            -- S262: coloured by BBCode in the value (setFontColor does nothing in TTS 2.0)
            assert.are.equal("[ff3333]-3[-]", tx.text)
            assert.are.equal(0, tx.params.rotation[2])
            local y0 = tx.pos.y
            tick_at(0.6)
            assert.is_true(near(tx.pos.y - y0, 0.7))
            tick_at(1.7)
            assert.is_true(tx.dead)
            assert.are.equal(0, Pointer.active().pops)
        end)

        it("S262: colours by BBCode for {r,g,b} and {1,0.35,0.3} colours; no colour stays plain", function()
            fake("uuu555", 2, 1, 2)
            Pointer.pop("uuu555", "-5", { r = 1, g = 0.35, b = 0.3 })
            Pointer.pop("uuu555", "+1")
            Pointer.pop("uuu555", "Charge!", { r = 0.4, g = 1, b = 0.4 })
            assert.are.equal("[ff594d]-5[-]", spawned[1].text)
            assert.are.equal("+1", spawned[2].text)
            assert.are.equal("[66ff66]Charge![-]", spawned[3].text)
            assert.are.equal("[ffff00]x[-]", Pointer.bbcode({ 2, 1, -1 }, "x"))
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
        it("lights a steady outline once (no blink) and restores the declared outline on clear", function()
            ui_declared["enginePromptBtn1.colors"] = "#2d5a27|#3d7a37|#1d4a17|#2d5a2788"
            ui_declared["enginePromptBtn1.outline"] = "#123456"
            ui_declared["enginePromptBtn1.outlineSize"] = "2 2"
            Pointer.hud("enginePromptBtn1")
            tick_at(0)
            local lit = {}
            for _, w in ipairs(ui_writes) do
                assert.are.equal("enginePromptBtn1", w.id)
                assert.are_not.equal("colors", w.attr, "the colours are the lesson's (hud_tag), not the pointer's")
                lit[w.attr] = w.value
            end
            assert.are.equal(Pointer.HUD_GLOW, lit.outline)
            assert.are.equal(Pointer.HUD_GLOW_SIZE, lit.outlineSize)
            local n = #ui_writes
            tick_at(0.04)
            tick_at(Pointer.HUD_HALF_PERIOD + 0.01) -- v1's phase flip
            tick_at(5)
            assert.are.equal(n, #ui_writes, "steady: no further writes")
            ui_writes = {}
            Pointer.clear("hud")
            local last = {}
            for _, w in ipairs(ui_writes) do
                assert.are.equal("enginePromptBtn1", w.id)
                last[w.attr] = w.value
            end
            assert.is_nil(last.colors, "colours never written, so never restored")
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

        it("merges two devices drawing on the battlefield and restores its own lines once", function()
            local own = { points = { { 0, 0, 0 }, { 1, 0, 0 } } }
            local bf = fake("bf0001", 0, 0, 0, { lines = { own } })
            local a = fake("aaa111", 0, 1, 0)
            fake("ppp444", -3, 1, 0)
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            Pointer.drag("ppp444", 5, 0)
            tick_at(0)
            assert.are.equal(own, bf.lines[1])
            assert.are.equal(1 + 4 + 3, #bf.lines, "own + ring/arrow (4) + drag ring/line/head (3)")
            assert.are.equal(0, a.set_calls)
            Pointer.clear("point")
            tick_at(0.04)
            assert.are.equal(own, bf.lines[1])
            assert.are.equal(1 + 3, #bf.lines)
            Pointer.clear()
            assert.are.equal(1, #bf.lines)
            assert.are.equal(own, bf.lines[1])
        end)

        it("with no battlefield, two devices on the same object still merge and restore once", function()
            local own = { points = { { 0, 0, 0 }, { 1, 0, 0 } } }
            local a = fake("aaa111", 0, 1, 0, { lines = { own } })
            Pointer.at_object("aaa111", { radius = 1, top = 3 })
            Pointer.drag("aaa111", 5, 0)
            tick_at(0)
            assert.are.equal(own, a.lines[1])
            assert.are.equal(1 + 4 + 3, #a.lines)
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
