-- S244 (owner's request 2026-12-14): the scripted Lessons (lua/lesson.lua and
-- lua/lessons/*.lua). The runner: a step advances only on the engine event it
-- expects; anything else the player does is refused (state unchanged, the
-- pointer pulses); Skip performs the step through its driver; the pointer is
-- re-resolved when the prompt is repainted; stop restores what the lesson
-- changed; every hook is inert outside a lesson; the scripted opponent answers
-- its prompts after a pause; the chapter data is sane; the chapter rides in
-- the save.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.lesson")
require("lua.lessons.ch0_table")
require("lua.lessons.drive_setup")
require("lua.lessons.ch1_setup")
require("lua.lessons.ch2_deploy")
require("lua.lessons.ch3_activation")

describe("S244 Lesson runner", function()
    local waits, ptr, said, attrs, saved, objects

    ---Fire every parked Wait.time once (one frame of pauses).
    local function step_waits()
        local due = waits
        waits = {}
        for _, w in ipairs(due) do
            w.fn()
        end
        return #due
    end

    ---Start teaching chapter `i` directly (the runner's own entry after a
    ---fast-forward), without the menu chain.
    local function teach(i)
        Lesson.on = true
        Lesson._run = (Lesson._run or 0) + 1
        Lesson.mode = "teach"
        Lesson.target = i
        Lesson._begin_chapter(i)
    end

    local function raise(type_name, pk, extra)
        local d = { type = type_name, player_key = pk or "player1", callback = function() end, context = {} }
        for k, v in pairs(extra or {}) do
            d[k] = v
        end
        State.set_pending_decision(d)
        return d
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        saved = {
            chapters = {},
            hook = State._on_pending_decision,
        }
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
        said = {}
        _G.printToAll = function(m)
            table.insert(said, tostring(m))
        end
        attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        objects = {}
        _G.getObjectFromGUID = function(g)
            return objects[g]
        end
        Lesson._teardown()
        Lesson._reset_run()
        Lesson._offer = nil
        Lesson._locked = {}
        Lesson.voice = true
    end)

    after_each(function()
        Lesson._teardown()
        Lesson._offer = nil
        Lesson.CHAPTERS = {}
        for k, v in pairs(saved.chapters) do
            Lesson.CHAPTERS[k] = v
        end
        State._on_pending_decision = saved.hook
        _G.Pointer = nil
        _tts_mock.restore()
    end)

    local function count(name)
        local n = 0
        for _, c in ipairs(ptr.calls) do
            if c[1] == name then
                n = n + 1
            end
        end
        return n
    end

    -- A small test chapter: a decision step, a state step, a watched step.
    local flag
    local function define_test_chapter()
        flag = false
        Lesson.define_chapter({
            index = 99,
            title = "Test",
            written = true,
            steps = {
                {
                    id = "keep",
                    title = "Keep your hand",
                    caption = "Press Keep.",
                    point = { kind = "hud", id = "enginePromptBtn1" },
                    allow = {
                        {
                            kind = "hud",
                            test = function(d)
                                return d.button == "btn1"
                            end,
                        },
                    },
                    expect = {
                        decision = "mulligan",
                        seat = "player1",
                        value = function(choice)
                            return choice == "keep"
                        end,
                    },
                    do_it = function()
                        State.resolve_decision("keep")
                    end,
                },
                {
                    id = "flag",
                    title = "Click the unit",
                    caption = "Click it.",
                    point = function()
                        return { kind = "unit", unit = "u1" }
                    end,
                    expect = {
                        check = function()
                            return flag
                        end,
                    },
                    do_it = function()
                        flag = true
                    end,
                },
                {
                    id = "last",
                    title = "Last",
                    caption = "Done.",
                    expect = { dwell = 1000 },
                    do_it = function() end,
                },
            },
        })
    end

    describe("steps", function()
        it("advance only on the expected decision, seat and value", function()
            define_test_chapter()
            teach(99)
            assert.are.equal(1, Lesson.step_i)
            raise("mulligan", "player1")
            State.resolve_decision("mulligan")
            assert.are.equal(1, Lesson.step_i, "the wrong answer does not advance")
            raise("mulligan", "player2")
            State.resolve_decision("keep")
            assert.are.equal(1, Lesson.step_i, "the other seat's answer does not advance")
            raise("mulligan", "player1")
            State.resolve_decision("keep")
            assert.are.equal(2, Lesson.step_i)
            assert.is_true(Lesson._done[99].keep)
        end)

        it("a state step advances on the safety poll once its check holds", function()
            define_test_chapter()
            teach(99)
            Lesson.step_i = 1
            raise("mulligan", "player1")
            State.resolve_decision("keep")
            assert.are.equal(2, Lesson.step_i)
            Lesson._tick(0.5)
            assert.are.equal(2, Lesson.step_i)
            flag = true
            Lesson._tick(0.5)
            assert.are.equal(3, Lesson.step_i)
        end)

        it("Skip performs the step through its driver and advances", function()
            define_test_chapter()
            teach(99)
            raise("mulligan", "player1")
            assert.is_true(Lesson.skip())
            assert.is_nil(State.pending_decision, "the driver answered the real decision")
            assert.are.equal(2, Lesson.step_i)
            Lesson.skip()
            assert.is_true(flag)
            assert.are.equal(3, Lesson.step_i)
        end)

        it("the last step's end shows the end offer and the bot hold goes on until Play on", function()
            define_test_chapter()
            teach(99)
            Lesson._chapter_done()
            assert.are.equal("end", Lesson.mode)
            assert.are.equal("true", attrs["engineLessonOffer.active"])
            assert.is_true(Lesson.bot_must_wait())
            Lesson.on_offer(2)
            assert.is_false(Lesson.on)
            assert.is_false(Lesson.bot_must_wait())
            -- one left column now: the step card is inside engineLessonPanel
            assert.are.equal("false", attrs["engineLessonPanel.active"])
        end)
    end)

    describe("the input guard", function()
        it("refuses input the step does not allow: no state change, a pulse and one line", function()
            define_test_chapter()
            teach(99)
            local d = raise("mulligan", "player1")
            assert.is_true(Lesson.refuse("activate", { guid = "G1" }))
            assert.are.equal(d, State.pending_decision, "the prompt is untouched")
            assert.are.equal(1, count("pulse"))
            assert.is_truthy(said[#said]:find("Follow the arrow", 1, true))
            assert.is_false(Lesson.refuse("hud", { button = "btn1", type = "mulligan" }))
            assert.is_true(Lesson.refuse("hud", { button = "btn2", type = "mulligan" }))
        end)

        it("a refused pickup sends the piece back on its drop, once", function()
            define_test_chapter()
            teach(99)
            assert.is_true(Lesson.refuse_pickup("P1"))
            assert.is_true(Lesson.refuse_drop("P1"))
            assert.is_false(Lesson.refuse_drop("P1"))
        end)

        it("lets the lesson's own scripted calls through", function()
            define_test_chapter()
            teach(99)
            local through = nil
            Lesson._drive(function()
                through = Lesson.permits("activate", { guid = "X" })
            end)
            assert.is_true(through)
            assert.is_true(Lesson.permits("lesson_ui", {}))
        end)

        it("refuses everything while the opponent's showcase plays", function()
            Lesson.define_chapter({
                index = 98,
                written = true,
                steps = {
                    {
                        id = "w",
                        title = "Watch",
                        caption = "Watch.",
                        allow = { { kind = "activate" } },
                        watch = { { caption = "One", act = function() end } },
                        expect = {
                            check = function()
                                return false
                            end,
                        },
                        do_it = function() end,
                    },
                },
            })
            teach(98)
            assert.is_false(Lesson.permits("activate", {}))
        end)
    end)

    describe("the pointer", function()
        it("is resolved at step entry and again when a prompt is repainted", function()
            define_test_chapter()
            State.units.u1 = { owner = "player1", card_name = "X", guid = "G1", position = { x = 0, y = 1, z = 0 } }
            teach(99)
            assert.are.equal("hud", ptr.calls[#ptr.calls][1])
            assert.are.equal("enginePromptBtn1", ptr.calls[#ptr.calls][2])
            raise("mulligan", "player1")
            State.resolve_decision("keep")
            local last = ptr.calls[#ptr.calls]
            assert.are.same({ "at_object", "G1" }, { last[1], last[2] })
            State.units.u1.guid = "G2"
            Lesson.notify("decision_set", { type = "something", player_key = "player2" })
            last = ptr.calls[#ptr.calls]
            assert.are.same({ "at_object", "G2" }, { last[1], last[2] })
        end)
    end)

    describe("stop", function()
        it("restores the die, the locks, the reaction prompts, the practice waiter and the bot", function()
            define_test_chapter()
            State.units.u1 = { owner = "player1", card_name = "X", guid = "G1", position = { x = 0, y = 1, z = 0 } }
            objects.G1 = { interactable = true }
            teach(99)
            Lesson._lock_pieces({})
            assert.is_false(objects.G1.interactable)
            Lesson._forced.player1 = 15
            local toggled = {}
            _G.UI_Engine = {
                toggle_swift_prompts = function(pk)
                    table.insert(toggled, pk)
                end,
            }
            State.swift_prompts_on = function()
                return false
            end
            Lesson._prompts_were = true
            _G.Combat = { _roll_waiters = {} }
            local practice = function() end
            Combat._roll_waiters.player1 = practice
            Lesson._practice_waiter = practice
            assert.is_true(Lesson.bot_must_wait())
            Lesson.stop()
            assert.is_false(Lesson.on)
            assert.is_true(objects.G1.interactable)
            assert.are.same({}, Lesson._forced)
            assert.are.same({ "player1" }, toggled)
            assert.is_nil(Combat._roll_waiters.player1)
            assert.is_false(Lesson.bot_must_wait())
            assert.is_true(count("clear") >= 1)
            assert.are.equal("false", attrs["engineLessonPanel.active"])
            _G.UI_Engine = nil
            _G.Combat = nil
            State.swift_prompts_on = nil
        end)
    end)

    describe("outside a lesson", function()
        it("every hook is inert", function()
            ptr.calls = {}
            assert.is_false(Lesson.on)
            local kinds = { "pickup", "drop", "roll", "activate", "target", "hud", "hud_toggle", "zone_enter" }
            for _, kind in ipairs(kinds) do
                assert.is_true(Lesson.permits(kind, {}), kind)
                assert.is_false(Lesson.refuse(kind, {}), kind)
            end
            assert.is_false(Lesson.refuse_pickup("G"))
            assert.is_false(Lesson.refuse_drop("G"))
            local set = 0
            assert.are.equal(
                7,
                Lesson.die_result("player1", 7, {
                    setValue = function()
                        set = set + 1
                    end,
                })
            )
            assert.are.equal(0, set)
            assert.is_false(Lesson.bot_must_wait())
            Lesson.notify("decision_set", { type = "swift_reaction", player_key = "player2" })
            assert.are.equal(0, #ptr.calls)
            assert.are.equal(0, #waits)
            assert.is_nil(Lesson.save_fields())
            assert.are.equal(0, #said)
        end)
    end)

    describe("the scripted opponent", function()
        it("answers an incidental prompt after the pause, through the HUD button", function()
            define_test_chapter()
            teach(99)
            local pressed = {}
            _G.onDecisionBtn2 = function()
                table.insert(pressed, { "btn2", Lesson._driving })
                State.resolve_decision(nil)
            end
            local d = raise("swift_reaction", "player2")
            Lesson.notify("decision_set", d)
            assert.are.equal(d, State.pending_decision, "not answered at once")
            local paced = nil
            for _, w in ipairs(waits) do
                if w.secs == Lesson.PACE_S then
                    paced = w
                end
            end
            assert.is_not_nil(paced, "a pause of Lesson.PACE_S")
            step_waits()
            assert.are.equal(1, #pressed)
            assert.is_true(pressed[1][2] > 0, "as the lesson (the guard lets it through)")
            assert.is_nil(State.pending_decision)
            _G.onDecisionBtn2 = nil
        end)

        it("never answers a prompt the step itself expects", function()
            define_test_chapter()
            teach(99)
            local pressed = 0
            _G.onDecisionBtn1 = function()
                pressed = pressed + 1
            end
            local d = raise("mulligan", "player1")
            Lesson.notify("decision_set", d)
            step_waits()
            assert.are.equal(0, pressed)
            _G.onDecisionBtn1 = nil
        end)

        it("answers at the fast-forward's pace during a fast-forward", function()
            define_test_chapter()
            teach(99)
            Lesson.mode = "ff"
            local d = raise("swift_reaction", "player2")
            waits = {}
            Lesson.notify("decision_set", d)
            assert.are.equal(Lesson.FF_STEP_S, waits[1].secs)
        end)

        it("forces a die roll's result and turns the die to it", function()
            Lesson.on = true
            Lesson._forced.player1 = 15
            local set = nil
            local v = Lesson.die_result("player1", 4, {
                setValue = function(n)
                    set = n
                end,
            })
            assert.are.equal(15, v)
            assert.are.equal(15, set)
            assert.are.equal(9, Lesson.die_result("player2", 9, {}), "an unforced seat reads its own die")
        end)
    end)

    describe("persistence", function()
        it("the chapter in progress rides in the save, and a reload offers to continue it", function()
            Lesson.on = true
            Lesson.mode = "teach"
            Lesson.chapter = 3
            assert.are.same({ chapter = 3 }, Lesson.save_fields())
            Lesson.mode = "ff"
            Lesson.chapter = 1
            Lesson.target = 3
            assert.are.same({ chapter = 3 }, Lesson.save_fields(), "a fast-forward saves its target")
            Lesson._teardown()
            assert.is_false(Lesson.after_load(nil))
            assert.is_true(Lesson.after_load({ chapter = 3 }))
            -- onLoad runs after_load before the engine XML goes in: only
            -- recorded, and the bot is not held by an offer nobody can see
            assert.is_nil(attrs["engineLessonOffer.active"])
            assert.is_false(Lesson.bot_must_wait())
            Lesson.repaint_after_load() -- main.lua's deferred call
            assert.are.equal("true", attrs["engineLessonOffer.active"])
            assert.is_truthy(attrs["engineLessonOfferBtn1.text"]:find("3", 1, true))
            assert.is_true(Lesson.bot_must_wait(), "the bot waits on the offer")
            assert.are.same({ chapter = 3 }, Lesson.save_fields(), "an unanswered offer survives another save")
            Lesson.on_offer(2)
            assert.is_false(Lesson.bot_must_wait())
            assert.are.equal("false", attrs["engineLessonOffer.active"])
        end)
    end)

    describe("start", function()
        it("goes through the menu chain: the vs-Bot start, the seeker buttons, Start the Game", function()
            local log = {}
            local saved_bot = rawget(_G, "Bot")
            _G.Bot = {
                setup_vs_bot = function(_p, level, quiet)
                    table.insert(log, { "setup_vs_bot", level, quiet, Lesson._restarting })
                end,
            }
            _G.onSeekerRed_sigrith = function()
                table.insert(log, { "red" })
            end
            _G.onSeekerBlue_auric = function()
                table.insert(log, { "blue" })
            end
            _G.onConfirmSeekers = function()
                table.insert(log, { "confirm" })
                raise("setup_ready", "player1")
            end
            Lesson.start(nil, 3)
            assert.are.same({ "setup_vs_bot", "easy", true, true }, log[1])
            assert.are.equal("boot", Lesson.mode)
            assert.are.equal(3, Lesson.target)
            for _ = 1, 5 do
                step_waits()
            end
            assert.are.same({ "red" }, log[2])
            assert.are.same({ "blue" }, log[3])
            assert.are.same({ "confirm" }, log[4])
            assert.are.equal("ff", Lesson.mode, "chapter 3 is reached by a fast-forward")
            assert.are.equal(0, Lesson.chapter, "from chapter 0, the real table")
            _G.Bot = saved_bot
            _G.onSeekerRed_sigrith, _G.onSeekerBlue_auric, _G.onConfirmSeekers = nil, nil, nil
        end)
    end)

    describe("the chapters", function()
        -- The caption sits in the narrow step card of the left column and wraps
        -- by itself (Lesson.paint turns "\n" into spaces): no per-line limit,
        -- a total one that keeps it a few short lines.
        local function lines_ok(where, text)
            assert.is_string(text, where)
            local n = 0
            for _ in (text .. "\n"):gmatch("(.-)\n") do
                n = n + 1
            end
            assert.is_true(n <= 2, where .. ": " .. n .. " lines")
            assert.is_true(#text <= 130, where .. ": " .. #text .. " characters")
            assert.is_nil(text:find("[\128-\255]"), where .. " is ASCII")
            assert.is_nil(text:find("[<>&]"), where .. " has no XML metacharacter")
        end

        it("0 to 3 are taught, 4 to 7 are planned (data) but not written", function()
            for i = 0, 3 do
                assert.is_true(Lesson.CHAPTERS[i].written, "chapter " .. i)
            end
            for i = 4, 7 do
                assert.is_nil(Lesson.CHAPTERS[i], "chapter " .. i)
                assert.is_table(Lesson.PLAN[i], "chapter " .. i .. " is planned")
            end
            assert.are.equal(1, Lesson.next_written(1))
            assert.is_nil(Lesson.next_written(4))
        end)

        it("every decision type a chapter answers or claims is in its expects list (or a scripted answer)", function()
            for i = 0, 3 do
                local ch = Lesson.CHAPTERS[i]
                assert.is_table(ch.expects, "chapter " .. i .. " lists the prompts it expects")
                local listed = {}
                for _, t in ipairs(ch.expects) do
                    listed[t] = true
                end
                local function known(t, where)
                    local ty, seat = string.match(t, "^(.-)@(.+)$")
                    ty = ty or t
                    if seat == "player2" then
                        return -- the scripted opponent's own prompt
                    end
                    assert.is_true(
                        listed[ty] == true or Lesson.INCIDENTAL[ty] ~= nil,
                        where .. ": " .. ty .. " is neither expected nor scripted"
                    )
                end
                for _, s in ipairs(ch.steps) do
                    local where = "chapter " .. i .. " step " .. s.id
                    local e = s.expect or {}
                    if e.decision and e.seat ~= Lesson.OPP then
                        known(e.decision, where)
                    end
                    for _, alt in ipairs(e.any or {}) do
                        if alt.decision then
                            known(alt.decision, where)
                        end
                    end
                    for _, t in ipairs(s.claims or {}) do
                        known(t, where)
                    end
                end
            end
        end)

        it(
            "every step: a unique id, a short ASCII caption, an expect (or Next), a driver, known point kinds",
            function()
                for i = 0, 3 do
                    local ch = Lesson.CHAPTERS[i]
                    assert.is_true(#ch.steps <= 20, "chapter " .. i .. " has " .. #ch.steps .. " steps")
                    local ids = {}
                    for _, s in ipairs(ch.steps) do
                        local where = "chapter " .. i .. " step " .. tostring(s.id)
                        assert.is_string(s.id, where)
                        assert.is_nil(ids[s.id], where .. " repeats an id")
                        ids[s.id] = true
                        assert.is_string(s.title, where)
                        assert.is_true(#s.title <= 30, where .. " title")
                        lines_ok(where, s.caption)
                        if s.done_caption then
                            lines_ok(where .. " done", s.done_caption)
                        end
                        if s.confirm == "free" and s.expect == nil then
                            -- a "look" step: done by Next alone
                            assert.is_nil(s.watch, where .. ": a Next-only step watches nothing")
                        else
                            assert.is_table(s.expect, where .. " has an expect")
                        end
                        if s.confirm ~= nil then
                            assert.is_true(s.confirm == "free" or s.confirm == "after", where .. " confirm")
                        end
                        assert.is_function(s.do_it, where .. " has a driver")
                        if type(s.point) == "table" then
                            assert.is_true(Lesson.POINT_KINDS[s.point.kind] == true, where .. " point kind")
                        end
                        for _, b in ipairs(s.watch or {}) do
                            if b.caption then
                                lines_ok(where .. " beat", b.caption)
                            end
                        end
                        for _, a in ipairs(s.allow or {}) do
                            assert.is_string(a.kind, where .. " allow kind")
                        end
                    end
                end
            end
        )

        it("every point a step resolves at run time is of a known kind", function()
            -- Called with an empty game: a resolver may answer nil, never an unknown kind.
            for i = 0, 3 do
                for _, s in ipairs(Lesson.CHAPTERS[i].steps) do
                    if type(s.point) == "function" then
                        local ok, spec = pcall(s.point, {})
                        assert.is_true(ok, "chapter " .. i .. " " .. s.id .. " point resolver threw")
                        if spec ~= nil then
                            assert.is_true(Lesson.POINT_KINDS[spec.kind] == true, s.id)
                        end
                    end
                end
            end
        end)

        it("the forced rolls of chapter 3 are a hit for Sigrith and a graze for Auric", function()
            -- Sigrith: Accuracy 5; Auric: Defense 13 (CARD_DB). Auric: Accuracy 4; Sigrith: Defense 15.
            assert.is_true(Lesson.CH3_HIT_ROLL + 5 >= 13)
            assert.is_true(Lesson.CH3_HIT_ROLL < 20, "not a critical: the caption says a plain hit")
            assert.is_true(Lesson.CH3_COUNTER_ROLL + 4 < 15)
        end)
    end)
end)
