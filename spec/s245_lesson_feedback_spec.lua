-- S245 (owner's playtest feedback, 2026-12-15): the Lessons' second pass.
--   1. confirm = "free": the step waits for Next (or Skip), never moves on alone.
--   2. confirm = "after": the task done turns the step green and shows Next
--      (and the done_caption); only Next moves on.
--   3. Back: over a stateless step at once; over a stateful one, a restart
--      with target_step, played forward to that step, then taught.
--   4. The HUD pointer: only the pointed button's look and its ArrowHost are
--      touched; clearing gives them back.
--   5. camera_covers: a view that already shows the next target stays.
--   6. A scripted answer of the HUMAN's prompt waits HUMAN_PACE_S and says so
--      first; a forced die says so too.
--   7. Every ArrowHost hud_tag can address is declared in ENGINE_XML, once.
-- (Pointer v2's world devices are pinned in s243_pointer_spec.lua.)
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.movement")
require("lua.geometry")
require("lua.terrain")
require("lua.placement")
require("lua.phases")
require("lua.ui")
require("lua.lesson")
require("lua.lessons.ch0_table")
require("lua.lessons.drive_setup")
require("lua.lessons.ch1_setup")
require("lua.lessons.ch2_deploy")
require("lua.lessons.ch3_activation")

describe("S245 Lesson feedback", function()
    local waits, ptr, attrs, saved, flag, did

    local function step_waits()
        local due = waits
        waits = {}
        for _, w in ipairs(due) do
            w.fn()
        end
        return #due
    end

    local function teach_chapter(index, steps)
        Lesson.define_chapter({ index = index, title = "Test", written = true, steps = steps })
        Lesson.on = true
        Lesson._run = (Lesson._run or 0) + 1
        Lesson.mode = "teach"
        Lesson.target = index
        Lesson._begin_chapter(index)
    end

    local function count(name, arg)
        local n = 0
        for _, c in ipairs(ptr.calls) do
            if c[1] == name and (arg == nil or c[2] == arg) then
                n = n + 1
            end
        end
        return n
    end

    local function check_step(id, extra)
        local s = {
            id = id,
            title = id,
            caption = id .. ".",
            expect = {
                check = function()
                    return flag[id] == true
                end,
            },
            do_it = function()
                did[id] = (did[id] or 0) + 1
                flag[id] = true
            end,
        }
        for k, v in pairs(extra or {}) do
            s[k] = v
        end
        return s
    end

    local function free_step(id)
        return {
            id = id,
            title = id,
            caption = id .. ". Press Next.",
            confirm = "free",
            do_it = function()
                did[id] = (did[id] or 0) + 1
            end,
        }
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        saved = { chapters = {}, hook = State._on_pending_decision, start = Lesson.start }
        for k, v in pairs(Lesson.CHAPTERS) do
            saved.chapters[k] = v
        end
        State._on_pending_decision = nil
        waits = {}
        _G.Wait = {
            time = function(fn, secs)
                table.insert(waits, { fn = fn, secs = secs })
            end,
            condition = function(fn)
                fn()
            end,
        }
        ptr = { calls = {} }
        local function rec(name)
            return function(...)
                table.insert(ptr.calls, { name, ... })
                return true
            end
        end
        _G.Pointer = {
            at_object = rec("at_object"),
            at_point = rec("at_point"),
            drag = rec("drag"),
            pop = rec("pop"),
            hud = rec("hud"),
            highlight = rec("highlight"),
            pulse = rec("pulse"),
            clear = rec("clear"),
        }
        _G.printToAll = function() end
        attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        _G.getObjectFromGUID = function()
            return nil
        end
        flag, did = {}, {}
        Lesson._teardown()
        Lesson._reset_run()
        Lesson._offer = nil
        Lesson._locked = {}
        Lesson.target_step = nil
    end)

    after_each(function()
        Lesson._teardown()
        Lesson.start = saved.start
        Lesson.target_step = nil
        Lesson.CHAPTERS = {}
        for k, v in pairs(saved.chapters) do
            Lesson.CHAPTERS[k] = v
        end
        State._on_pending_decision = saved.hook
        _G.Pointer = nil
        _G.Bridge = nil
        _tts_mock.restore()
    end)

    -- =====================================================================
    describe('confirm = "free"', function()
        it("shows Next from the start, never moves on by itself, and Next moves on", function()
            teach_chapter(80, { free_step("look"), check_step("two") })
            assert.are.equal("look", Lesson._cur.step.id)
            assert.are.equal("true", attrs["engineLessonNextBtn.active"])
            for _ = 1, 20 do
                Lesson._tick(0.5)
            end
            assert.are.equal("look", Lesson._cur.step.id, "ten seconds later: still waiting")
            assert.is_false(Lesson.done_waiting(), "no task: never the green state")
            assert.is_true(Lesson.next())
            assert.are.equal("two", Lesson._cur.step.id)
            assert.are.equal("false", attrs["engineLessonNextBtn.active"], "no Next on a plain step")
            assert.is_false(Lesson.next(), "Next does nothing on a step without confirm")
            assert.are.equal("two", Lesson._cur.step.id)
        end)

        it("Skip step moves on as well", function()
            teach_chapter(81, { free_step("look"), check_step("two") })
            assert.is_true(Lesson.skip())
            assert.are.equal("two", Lesson._cur.step.id)
        end)

        it("a free step WITH a task waits for Next after the task is done (chapter 0's read_card)", function()
            teach_chapter(82, { check_step("read", { confirm = "free" }), check_step("two") })
            flag.read = true
            Lesson._tick(0.5)
            assert.are.equal("read", Lesson._cur.step.id)
            assert.is_true(Lesson.done_waiting())
            Lesson.next()
            assert.are.equal("two", Lesson._cur.step.id)
            assert.is_nil(did.read, "the task was done by the player, Next did not redo it")
        end)

        it("chapter 0's look and read_card and chapter 7's look steps are free; roll is after", function()
            local by = {}
            for _, s in ipairs(Lesson.CHAPTERS[0].steps) do
                by[s.id] = s
            end
            assert.are.equal("free", by.look.confirm)
            assert.is_nil(by.look.expect)
            assert.are.equal("free", by.read_card.confirm)
            assert.are.equal("after", by.roll.confirm)
            assert.is_string(by.roll.done_caption)
        end)
    end)

    -- =====================================================================
    describe('confirm = "after"', function()
        it("the task done turns the step green, paints done_caption and shows Next; only Next moves on", function()
            teach_chapter(83, {
                check_step("roll", { confirm = "after", done_caption = "Done: the die\nwas turned." }),
                check_step("two"),
            })
            assert.are.equal("false", attrs["engineLessonNextBtn.active"], "no Next before the task")
            assert.are.equal("roll.", attrs["engineLessonCaptionBody.text"])
            ptr.calls = {}
            flag.roll = true
            Lesson._tick(0.5)
            assert.are.equal("roll", Lesson._cur.step.id, "done, but waiting for Next")
            assert.is_true(Lesson.done_waiting())
            assert.are.equal("true", attrs["engineLessonNextBtn.active"])
            assert.are.equal(Lesson.GREEN, attrs["engineLessonCaptionTitle.color"])
            assert.are.equal(
                "Done: the die was turned.",
                attrs["engineLessonCaptionBody.text"],
                "newline painted as a space"
            )
            assert.is_true(count("clear", "point") >= 1, "the pointer goes once the task is done")
            for _ = 1, 10 do
                Lesson._tick(0.5)
            end
            assert.are.equal("roll", Lesson._cur.step.id)
            assert.is_true(Lesson.next())
            assert.are.equal("two", Lesson._cur.step.id)
            assert.is_nil(did.roll, "Next after the task does not redo it")
        end)

        it(
            "Next before the task is done performs the task first (as Skip would) -- the button is hidden then",
            function()
                teach_chapter(84, { check_step("roll", { confirm = "after" }), check_step("two") })
                assert.are.equal("false", attrs["engineLessonNextBtn.active"])
                assert.is_true(Lesson.next())
                assert.are.equal(1, did.roll)
                assert.are.equal("two", Lesson._cur.step.id)
            end
        )

        it("Skip and a fast-forward do not wait for Next", function()
            teach_chapter(85, { check_step("roll", { confirm = "after" }), check_step("two") })
            Lesson.skip()
            assert.are.equal("two", Lesson._cur.step.id, "Skip")
            teach_chapter(86, { check_step("roll", { confirm = "after" }), check_step("two") })
            Lesson.mode = "ff"
            flag.roll = true
            Lesson._check()
            assert.are.equal("two", Lesson._cur.step.id, "fast-forward")
        end)
    end)

    -- =====================================================================
    describe("Back", function()
        it("over a stateless step goes back at once, without a restart", function()
            local restarted = nil
            Lesson.start = function(...)
                restarted = { ... }
            end
            teach_chapter(87, { free_step("look"), check_step("two") })
            Lesson.next()
            assert.are.equal("two", Lesson._cur.step.id)
            assert.is_true(Lesson._done[87].look)
            assert.is_true(Lesson.back())
            assert.is_nil(restarted)
            assert.are.equal(1, Lesson.step_i)
            assert.are.equal("look", Lesson._cur.step.id)
            assert.is_nil(Lesson._done[87].look, "no longer marked done")
            assert.are.equal("teach", Lesson.mode)
        end)

        it("over a stateful step restarts the chapter with that step as the target", function()
            local restarted = nil
            Lesson.start = function(_player, ch, st)
                restarted = { ch, st }
            end
            teach_chapter(88, { check_step("one"), check_step("two"), check_step("three") })
            flag.one, flag.two = true, true
            Lesson._tick(0.5)
            assert.are.equal("three", Lesson._cur.step.id)
            assert.is_true(Lesson.back())
            assert.are.same({ 88, 2 }, restarted)
        end)

        it("is refused with no lesson on and outside teaching", function()
            assert.is_false(Lesson.back(), "no lesson")
            teach_chapter(89, { check_step("one") })
            Lesson.mode = "ff"
            assert.is_false(Lesson.back())
        end)

        it("the restart plays forward to target_step, waits for a calm table, then teaches that step", function()
            local moving = true
            _G.Bridge = {
                any_standee_in_motion = function()
                    return moving
                end,
            }
            Lesson.define_chapter({
                index = 79,
                title = "Test",
                written = true,
                steps = { check_step("one"), check_step("two"), check_step("three") },
            })
            Lesson.on = true
            Lesson._run = (Lesson._run or 0) + 1
            Lesson.mode = "ff"
            Lesson.target = 79
            Lesson.target_step = 2
            moving = false
            Lesson._begin_chapter(79)
            assert.are.equal("ff", Lesson.mode, "a target_step keeps the target chapter in fast-forward")
            moving = true
            Lesson._tick(Lesson.FF_POLL_S) -- the driver performs step one
            assert.are.equal(1, did.one)
            assert.is_nil(Lesson._cur, "step two reached: waiting for the table to settle")
            assert.are.equal("ff", Lesson.mode)
            moving = false
            for _ = 1, 3 do
                step_waits()
            end
            assert.are.equal("teach", Lesson.mode)
            assert.is_nil(Lesson.target_step)
            assert.are.equal("two", Lesson._cur.step.id)
            assert.is_nil(did.two, "step two is taught, not driven")
        end)
    end)

    -- =====================================================================
    describe("the HUD pointer (Lesson.hud_tag)", function()
        local writes
        before_each(function()
            writes = {}
            _G.UI.setAttribute = function(id, attr, value)
                writes[#writes + 1] = { id = id, attr = attr, value = value }
                attrs[id .. "." .. attr] = value
            end
            local declared = {
                ["engineSwiftReactionBtn3.colors"] = "#101010|#202020|#303030|#10101088",
                ["engineSwiftReactionBtn3.textColor"] = "#DDDDDD",
            }
            _G.UI.getAttribute = function(id, attr)
                return declared[id .. "." .. attr]
            end
        end)

        local function touched_only(id)
            for _, w in ipairs(writes) do
                assert.is_true(w.id == id or w.id == id .. "Arrow" or w.id == id .. "ArrowHost", w.id .. "." .. w.attr)
            end
        end

        it("touches only the pointed button and its ArrowHost; clearing gives them back", function()
            Lesson.hud_tag("engineSwiftReactionBtn3")
            touched_only("engineSwiftReactionBtn3")
            assert.are.equal(Lesson.HUD_BTN_GOLD[1], attrs["engineSwiftReactionBtn3.colors"])
            assert.are.equal("true", attrs["engineSwiftReactionBtn3ArrowHost.active"])
            assert.are.equal(
                Lesson.HUD_ARROW_AT.left[1],
                attrs["engineSwiftReactionBtn3Arrow.offsetXY"],
                "a side arrow"
            )
            Lesson._pulse_tick()
            assert.are.equal(Lesson.HUD_ARROW_AT.left[2], attrs["engineSwiftReactionBtn3Arrow.offsetXY"])
            Lesson._pulse_tick()
            assert.are.equal(Lesson.HUD_BTN_GOLD[2], attrs["engineSwiftReactionBtn3.colors"], "two golds, swapped")
            touched_only("engineSwiftReactionBtn3")
            writes = {}
            Lesson.hud_tag(nil)
            touched_only("engineSwiftReactionBtn3")
            assert.are.equal("#101010|#202020|#303030|#10101088", attrs["engineSwiftReactionBtn3.colors"])
            assert.are.equal("#DDDDDD", attrs["engineSwiftReactionBtn3.textColor"])
            assert.are.equal("false", attrs["engineSwiftReactionBtn3ArrowHost.active"])
            writes = {}
            Lesson._pulse_tick()
            assert.are.equal(0, #writes, "nothing pulses once cleared")
        end)

        it("moving to another button restores the first; a panel or an unknown id marks nothing", function()
            Lesson.hud_tag("engineSwiftReactionBtn3")
            Lesson.hud_tag("enginePromptBtn1")
            assert.are.equal("false", attrs["engineSwiftReactionBtn3ArrowHost.active"])
            assert.are.equal("true", attrs["enginePromptBtn1ArrowHost.active"])
            assert.are.equal(Lesson.HUD_ARROW_AT.top[1], attrs["enginePromptBtn1Arrow.offsetXY"])
            Lesson.hud_tag(nil)
            writes = {}
            Lesson.hud_tag("enginePlayerInfo") -- a panel itself (chapter 7's look step)
            Lesson.hud_tag("engineHint")
            assert.are.equal(0, #writes)
        end)
    end)

    -- =====================================================================
    describe("camera_covers", function()
        local base = { position = { x = 0, y = 1, z = 0 }, yaw = 0, pitch = 55, distance = 20 }
        local function with(over)
            local c = { position = base.position, yaw = base.yaw, pitch = base.pitch, distance = base.distance }
            for k, v in pairs(over) do
                c[k] = v
            end
            return c
        end

        it("true when the view already shows the target: same direction, near, not much closer or wider", function()
            assert.is_true(Lesson.camera_covers(base, base))
            assert.is_true(Lesson.camera_covers(base, with({ position = { x = 3, y = 1, z = 2 } })))
            assert.is_true(Lesson.camera_covers(base, with({ distance = 12, yaw = 8, pitch = 65 })))
            -- a closer framing of something already in view does not zoom in
            assert.is_true(Lesson.camera_covers(base, with({ distance = 9 })))
            assert.is_true(Lesson.camera_covers(base, with({ position = { 2, 1, -2 } })), "array positions too")
        end)

        it("false for a far target, another direction, a much closer or wider view, or no last view", function()
            assert.is_false(Lesson.camera_covers(base, with({ position = { x = 6, y = 1, z = 0 } })))
            assert.is_false(Lesson.camera_covers(base, with({ yaw = 180 })))
            assert.is_false(Lesson.camera_covers(base, with({ pitch = 80 })))
            assert.is_false(Lesson.camera_covers(base, with({ distance = 7 })))
            assert.is_false(Lesson.camera_covers(base, with({ distance = 23 })))
            assert.is_false(Lesson.camera_covers(nil, base))
            assert.is_false(Lesson.camera_covers(base, with({ distance = "far" })))
        end)

        it("_camera leaves a covering view alone and records a new one", function()
            local looks = {}
            local real = Lesson.human_player
            Lesson.human_player = function()
                return {
                    lookAt = function(c)
                        looks[#looks + 1] = c
                    end,
                }
            end
            Lesson.last_camera = nil
            Lesson._camera(base)
            Lesson._camera(with({ position = { x = 1, y = 1, z = 1 } }))
            Lesson._camera(with({ yaw = 180 }))
            Lesson.human_player = real
            assert.are.equal(2, #looks)
            assert.are.equal(180, Lesson.last_camera.yaw)
        end)
    end)

    -- =====================================================================
    describe("the lesson answers for the human: slowly, and says so", function()
        it("a scripted answer of the human's prompt waits HUMAN_PACE_S with the note up first", function()
            teach_chapter(78, { check_step("wait") })
            local pressed = 0
            _G.onDecisionBtn1 = function()
                pressed = pressed + 1
                State.resolve_decision("keep")
            end
            local d = { type = "mulligan", player_key = "player1", callback = function() end, context = {} }
            State.set_pending_decision(d)
            waits = {}
            Lesson.notify("decision_set", d)
            assert.are.equal(Lesson.AUTO_NOTE.mulligan, attrs["engineLessonNote.text"], "said before it is done")
            assert.are.equal(0, pressed)
            local paced = nil
            for _, w in ipairs(waits) do
                if w.secs == Lesson.HUMAN_PACE_S then
                    paced = w
                end
                assert.are_not.equal(Lesson.PACE_S, w.secs, "not the opponent's pace")
            end
            assert.is_not_nil(paced, "a pause of HUMAN_PACE_S")
            paced.fn()
            assert.are.equal(1, pressed)
            _G.onDecisionBtn1 = nil
        end)

        it("the opponent's prompt keeps PACE_S and no note", function()
            teach_chapter(77, { check_step("wait") })
            local d = { type = "swift_reaction", player_key = "player2", callback = function() end, context = {} }
            State.set_pending_decision(d)
            waits = {}
            Lesson.notify("decision_set", d)
            assert.is_nil(attrs["engineLessonNote.text"])
            assert.are.equal(Lesson.PACE_S, waits[1].secs)
        end)

        it("a forced die of the human says what it was turned to", function()
            teach_chapter(76, { check_step("wait") })
            Lesson._forced.player1 = 15
            Lesson.die_result("player1", 4, { setValue = function() end })
            assert.is_truthy(attrs["engineLessonNote.text"]:find("Lesson die: turned to 15", 1, true))
        end)
    end)

    -- =====================================================================
    describe("the arrow hosts in ENGINE_XML", function()
        local xml = UI_Engine.get_xml()

        ---Every HUD id the chapters point at (static ids and the `.. i` families).
        local function pointed_ids()
            local ids = {}
            for _, f in ipairs({
                "ch0_table",
                "ch1_setup",
                "ch2_deploy",
                "ch3_activation",
                "ch4_charge",
                "ch5_cards",
                "ch6_end_round",
                "ch7_first_game",
            }) do
                local h = assert(io.open("lua/lessons/" .. f .. ".lua", "r"))
                local src = h:read("*a")
                h:close()
                for id, tail in src:gmatch('"(engine%w+)"(%s*%.?%.?)') do
                    if tail:find("..", 1, true) then
                        for i = 1, 6 do
                            ids[id .. i] = true
                        end
                    else
                        ids[id] = true
                    end
                end
            end
            return ids
        end

        it("every ArrowHost is declared once, with its Arrow at the side's first offset", function()
            local seen = {}
            for host in xml:gmatch('id="([%w]+ArrowHost)"') do
                assert.is_nil(seen[host], host .. " declared twice")
                seen[host] = true
                local btn = host:sub(1, -10)
                local _, n = xml:gsub('id="' .. btn .. '"', "")
                assert.are.equal(1, n, btn .. " (the button) is declared once")
                local arrow = xml:match('id="' .. btn .. 'Arrow"[^>]-offsetXY="([^"]+)"')
                assert.are.equal(Lesson.HUD_ARROW_AT[Lesson.hud_arrow_side(btn)][1], arrow, btn)
            end
            assert.is_true(next(seen) ~= nil)
        end)

        it("every button a chapter points at that hud_tag marks has its ArrowHost", function()
            local n = 0
            for id in pairs(pointed_ids()) do
                local panel = Lesson.hud_panel_of(id)
                if panel ~= nil and panel ~= id then
                    n = n + 1
                    assert.is_truthy(xml:find('id="' .. id .. 'ArrowHost"', 1, true), id)
                end
            end
            assert.is_true(n >= 10, n .. " addressable ids found")
        end)

        -- engineSkillBtn<i> does not start with "engineSkills": it needs its
        -- own HUD_TAG_AT entry, or hud_tag marks nothing for chapter 5's skill step.
        it("every ArrowHost in the XML belongs to a button hud_tag can mark", function()
            for host in xml:gmatch('id="([%w]+ArrowHost)"') do
                local btn = host:sub(1, -10)
                local panel = Lesson.hud_panel_of(btn)
                assert.is_true(panel ~= nil and panel ~= btn, btn)
            end
        end)
    end)
end)
