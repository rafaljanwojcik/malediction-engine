-- S251 (owner's requests after playing the Lessons, 2026-12-15):
-- (1) while the lesson plays something for the player, say and show it: a
--     WATCH banner on the lesson panel (progress where known), the pointer
--     hidden, the refusal line "wait"; then a clear YOUR TURN (banner, the
--     pointer pulses again). The state is derived by the runner
--     (Lesson.turn()), never flagged by a chapter.
-- (2) narration for every step: a voice key derived from chapter + step id,
--     a spoken `say` text beside the caption, the manifest rows the clips are
--     made from (Lesson.voice_lines, exported by
--     scripts/lesson_voice_manifest.py), and a one-slot voice queue so a line
--     is not cut by the next one. Voice off (or no AUDIO_BASE) is silent.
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
require("lua.lessons.ch4_charge")
require("lua.lessons.ch5_cards")
require("lua.lessons.ch6_end_round")
require("lua.lessons.ch7_first_game")

describe("S251 Lessons: watch / your turn, and narration", function()
    local waits, ptr, said, attrs, saved, mp

    ---Fire every parked Wait.time once (one frame of pauses).
    local function step_waits()
        local due = waits
        waits = {}
        for _, w in ipairs(due) do
            w.fn()
        end
        return #due
    end

    local function run_waits(n)
        for _ = 1, n or 40 do
            if step_waits() == 0 then
                return
            end
        end
    end

    local function teach(i)
        Lesson.on = true
        Lesson._run = (Lesson._run or 0) + 1
        Lesson.mode = "teach"
        Lesson.target = i
        Lesson._begin_chapter(i)
    end

    local function raise(type_name, pk)
        local d = { type = type_name, player_key = pk or "player1", callback = function() end, context = {} }
        State.set_pending_decision(d)
        Lesson.notify("decision_set", d)
        return d
    end

    local function count(name)
        local n = 0
        for _, c in ipairs(ptr.calls) do
            if c[1] == name then
                n = n + 1
            end
        end
        return n
    end

    local function said_line(s)
        for _, m in ipairs(said) do
            if m:find(s, 1, true) then
                return true
            end
        end
        return false
    end

    ---The keys of the lines waiting in the voice queue, in order.
    local function queue_keys()
        local out = {}
        for _, e in ipairs(Lesson._vo_queue) do
            out[#out + 1] = e.key
        end
        return out
    end

    local flag
    ---A small chapter: an act step, a watched step of three beats, an act step.
    local function define_test_chapter()
        flag = false
        Lesson.define_chapter({
            index = 98,
            title = "Test",
            written = true,
            steps = {
                {
                    id = "click",
                    title = "Click the unit",
                    caption = "Click it.",
                    say = "Click the unit.",
                    point = { kind = "unit", unit = "u1" },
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
                    id = "show",
                    title = "Blue acts",
                    caption = "Blue acts.",
                    watch = {
                        { caption = "Blue does one thing." },
                        { caption = "Blue does one thing." },
                        { caption = "Blue does another thing.", say = "Then another." },
                    },
                    do_it = function() end,
                },
                {
                    id = "last",
                    title = "Last",
                    caption = "Done.",
                    point = { kind = "unit", unit = "u1" },
                    expect = { dwell = 1000 },
                    do_it = function() end,
                },
            },
        })
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        saved = {
            chapters = {},
            hook = State._on_pending_decision,
            base = Lesson.AUDIO_BASE,
            bridge = rawget(_G, "Bridge"),
            wps = Lesson.VOICE_WPS,
            pad = Lesson.VOICE_PAD_S,
            wait_cap = Lesson.VOICE_WAIT_CAP_S,
            load_cap = Lesson.VOICE_LOAD_CAP_S,
            fold = Lesson.fold,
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
        _G.getObjectFromGUID = function()
            return nil
        end
        mp = { clips = {}, plays = 0, pauses = 0, player_status = "Play" }
        _G.MusicPlayer = {
            setCurrentAudioclip = function(c)
                table.insert(mp.clips, c.url)
            end,
            play = function()
                mp.plays = mp.plays + 1
            end,
            pause = function()
                mp.pauses = mp.pauses + 1
            end,
        }
        setmetatable(_G.MusicPlayer, {
            __index = function(_, k)
                if k == "player_status" then
                    return mp.player_status
                end
                return nil
            end,
            __newindex = function(_, k, v)
                mp[k] = v
            end,
        })
        Lesson._teardown()
        Lesson._reset_run()
        Lesson._offer = nil
        Lesson._locked = {}
        Lesson.voice = true
        Lesson.AUDIO_BASE = ""
        -- The two spoken turn lines are off by default (owner, 2026-12-16); the
        -- cases below test their machinery with them on, and one case the default.
        saved.cues = Lesson.VOICE_CUES
        Lesson.VOICE_CUES = true
        -- The unit the test chapter points at.
        State.units = { u1 = { owner = "player1", guid = "G1", position = { x = 0, z = 0 } } }
    end)

    after_each(function()
        Lesson._teardown()
        Lesson._offer = nil
        Lesson.VOICE_CUES = saved.cues
        Lesson.AUDIO_BASE = saved.base
        _G.Bridge = saved.bridge
        Lesson.VOICE_WPS = saved.wps
        Lesson.VOICE_PAD_S = saved.pad
        Lesson.VOICE_WAIT_CAP_S = saved.wait_cap
        Lesson.VOICE_LOAD_CAP_S = saved.load_cap
        Lesson.fold = saved.fold
        Lesson.CHAPTERS = {}
        for k, v in pairs(saved.chapters) do
            Lesson.CHAPTERS[k] = v
        end
        State._on_pending_decision = saved.hook
        _G.Pointer = nil
        _G.MusicPlayer = nil
        _tts_mock.restore()
    end)

    -- =====================================================================
    -- The loading bar (owner, 2026-12-16)
    -- =====================================================================
    describe("the loading bar while the table is prepared", function()
        local function chapters(n0, n1)
            local function steps(n)
                local t = {}
                for k = 1, n do
                    t[k] = { id = "s" .. k, title = "s", caption = "c", do_it = function() end }
                end
                return t
            end
            Lesson.CHAPTERS = {
                [0] = { index = 0, title = "A", written = true, steps = steps(n0) },
                [1] = { index = 1, title = "B", written = true, steps = steps(n1) },
                [2] = { index = 2, title = "C", written = true, steps = steps(5) },
            }
        end

        it("is nothing outside a preparation", function()
            Lesson.on = true
            Lesson.mode = "teach"
            assert.is_nil(Lesson.load_fraction())
            Lesson.on = false
            Lesson.mode = "ff"
            assert.is_nil(Lesson.load_fraction())
        end)

        it("counts the scripted steps done of those before the target chapter", function()
            chapters(4, 6)
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 2
            Lesson.chapter = 0
            Lesson.step_i = 1
            Lesson._cur = nil
            local boot = Lesson.LOAD_BOOT_SHARE
            assert.are.equal(boot, Lesson.load_fraction())
            Lesson.chapter = 1
            Lesson.step_i = 2 -- 4 + 1 of 10 done
            assert.is_true(math.abs(Lesson.load_fraction() - (boot + (1 - boot) * 0.5)) < 1e-9)
            Lesson.chapter = 2
            Lesson.step_i = 1 -- the target chapter's own steps are not counted
            assert.is_true(math.abs(Lesson.load_fraction() - 1) < 1e-9)
        end)

        it("counts the target chapter's steps up to Back's target step", function()
            chapters(4, 6)
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 1
            Lesson.target_step = 3 -- 4 + 2 steps to play
            Lesson.chapter = 1
            Lesson.step_i = 2 -- 5 of 6
            local boot = Lesson.LOAD_BOOT_SHARE
            assert.is_true(math.abs(Lesson.load_fraction() - (boot + (1 - boot) * 5 / 6)) < 1e-9)
            Lesson.target_step = nil
        end)

        it("creeps within a running step, by less than one step", function()
            chapters(4, 6)
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 2
            Lesson.chapter = 0
            Lesson.step_i = 1
            Lesson._cur = { elapsed = 0 }
            local f0 = Lesson.load_fraction()
            Lesson._cur.elapsed = Lesson.LOAD_UNIT_S / 2
            local f1 = Lesson.load_fraction()
            Lesson._cur.elapsed = 1000
            local f2 = Lesson.load_fraction()
            Lesson._cur = nil
            Lesson.step_i = 2
            local next_step = Lesson.load_fraction()
            assert.is_true(f1 > f0 and f2 > f1, "it moves while the step runs")
            assert.is_true(f2 < next_step, "and stays short of the next step")
        end)

        it("a watched step and a step with its own weight take a larger share", function()
            chapters(4, 6)
            Lesson.CHAPTERS[0].steps[2].watch = { { caption = "x" } }
            Lesson.CHAPTERS[1].steps[1].load_weight = 10
            -- weights: chapter 0 = 1 + W + 1 + 1, chapter 1 = 10 + 5
            local w = Lesson.LOAD_WATCH_WEIGHT
            local total = 3 + w + 15
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 2
            Lesson._cur = nil
            local boot = Lesson.LOAD_BOOT_SHARE
            Lesson.chapter = 0
            Lesson.step_i = 3 -- steps 1 and 2 done
            assert.is_true(math.abs(Lesson.load_fraction() - (boot + (1 - boot) * (1 + w) / total)) < 1e-9)
            Lesson.chapter = 1
            Lesson.step_i = 2 -- chapter 0 and the heavy step done
            assert.is_true(math.abs(Lesson.load_fraction() - (boot + (1 - boot) * (3 + w + 10) / total)) < 1e-9)
            -- The heavy step creeps over its own length, not one unit's.
            Lesson.step_i = 1
            Lesson._cur = { elapsed = 5 * Lesson.LOAD_UNIT_S }
            assert.is_true(math.abs(Lesson.load_fraction() - (boot + (1 - boot) * (3 + w + 5) / total)) < 1e-9)
        end)

        it("is shown with its percentage, never moves back, and is hidden when teaching starts", function()
            chapters(4, 6)
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 2
            Lesson.chapter = 1
            Lesson.step_i = 2
            Lesson._cur = nil
            Lesson.paint_loading()
            assert.are.equal("true", attrs["engineLessonLoad.active"])
            local pct = math.floor((Lesson.LOAD_BOOT_SHARE + (1 - Lesson.LOAD_BOOT_SHARE) * 0.5) * 100 + 0.5)
            assert.are.equal("Loading: " .. pct .. "%", attrs["engineLessonLoadText.text"])
            assert.are.equal(tostring(math.floor(Lesson.LOAD_BAR_W * pct / 100)), attrs["engineLessonLoadFill.width"])
            Lesson.chapter = 0 -- a count that would read lower
            Lesson.paint_loading()
            assert.are.equal("Loading: " .. pct .. "%", attrs["engineLessonLoadText.text"])
            Lesson.mode = "teach"
            Lesson.paint_loading()
            assert.are.equal("false", attrs["engineLessonLoad.active"])
        end)

        it("starts again from the beginning with a new run", function()
            chapters(4, 6)
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 2
            Lesson.chapter = 1
            Lesson.step_i = 6
            Lesson.paint_loading()
            Lesson._reset_run()
            assert.are.equal("false", attrs["engineLessonLoad.active"])
            Lesson.on = true
            Lesson.mode = "boot"
            Lesson.target = 2
            Lesson._clock = 0
            Lesson.paint_loading()
            assert.are.equal("Loading: 0%", attrs["engineLessonLoadText.text"])
            assert.are.equal("true", attrs["engineLessonLoad.active"])
        end)

        it("the banner says LOADING, not WATCH, while the table is prepared", function()
            chapters(4, 6)
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 2
            Lesson.chapter = 0
            Lesson.step_i = 1
            Lesson.sync_turn()
            assert.are.equal("LOADING", attrs["engineLessonTurnLabel.text"])
        end)
    end)

    -- =====================================================================
    -- Part 1: the turn state
    -- =====================================================================

    describe("Lesson.turn()", function()
        it("is idle with no lesson, and after the lesson ends or fails", function()
            assert.are.equal("idle", Lesson.turn())
            define_test_chapter()
            teach(98)
            Lesson.mode = "end"
            assert.are.equal("idle", Lesson.turn())
            Lesson.mode = "failed"
            assert.are.equal("idle", Lesson.turn())
        end)

        it("is watch while the table is prepared (boot, fast-forward)", function()
            Lesson.on = true
            Lesson.mode = "boot"
            assert.are.equal("watch", Lesson.turn())
            Lesson.mode = "ff"
            assert.are.equal("watch", Lesson.turn())
        end)

        it("is act on a step for the player, watch on a watched step until it is left", function()
            define_test_chapter()
            teach(98)
            assert.are.equal("act", Lesson.turn())
            Lesson.skip()
            assert.are.equal("show", Lesson._cur.step.id)
            assert.are.equal("watch", Lesson.turn())
            run_waits()
            assert.are.equal("last", Lesson._cur.step.id)
            assert.are.equal("act", Lesson.turn())
        end)

        it("is watch after an early Skip, on a held step, during a glide and between chapters (runner)", function()
            -- Every state reached by the runner itself: Skip before the
            -- step's moment, a skip_if held while the table moves, a glide
            -- by H.drop_at, and the chapter's end waiting for the table.
            local moving, gate, hold, gliding, glided = false, false, true, true, false
            _G.Bridge = {
                any_standee_in_motion = function()
                    return moving
                end,
            }
            flag = false
            local unit = { kind = "unit", unit = "u1" }
            Lesson.define_chapter({
                index = 94,
                written = true,
                steps = {
                    {
                        id = "early",
                        title = "Early",
                        caption = "Wait for it.",
                        point = unit,
                        when = function()
                            return gate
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
                        id = "held",
                        title = "Held",
                        caption = "Held.",
                        point = unit,
                        skip_if = function()
                            return hold
                        end,
                        expect = {
                            check = function()
                                return false
                            end,
                        },
                        do_it = function() end,
                    },
                    {
                        id = "glide",
                        title = "Glide",
                        caption = "Glide.",
                        point = unit,
                        expect = {
                            check = function()
                                return glided
                            end,
                        },
                        do_it = function() end,
                    },
                },
            })
            teach(94)
            assert.are.equal("act", Lesson.turn())
            Lesson.skip() -- before the step's moment: the lesson does it when it comes
            assert.is_true(Lesson._cur.skip_wanted)
            assert.are.equal("watch", Lesson.turn(), "Skip pressed early")
            moving = true
            gate = true
            Lesson._tick(0.5) -- the skip is done; the next step is held (table moving)
            assert.are.equal("held", Lesson._cur.step.id)
            assert.is_true(Lesson._cur.held)
            assert.are.equal("watch", Lesson.turn(), "held")
            moving = false
            Lesson._tick(0.5) -- skip_if: the held step is left
            assert.are.equal("glide", Lesson._cur.step.id)
            assert.are.equal("act", Lesson.turn())
            local piece = {
                setPositionSmooth = function() end,
                isSmoothMoving = function()
                    return gliding
                end,
            }
            Lesson.H.drop_at(piece, 1, 1, nil, nil, true)
            step_waits()
            assert.are.equal("watch", Lesson.turn(), "the lesson glides a piece")
            gliding = false
            run_waits()
            assert.are.equal("act", Lesson.turn(), "the glide is over")
            glided = true
            moving = true
            Lesson._tick(0.5) -- the last step is done; the chapter waits for the table
            assert.is_nil(Lesson._cur)
            assert.are.equal("teach", Lesson.mode)
            assert.are.equal("watch", Lesson.turn(), "no step current (the table settling)")
            moving = false
            run_waits()
            assert.are.equal("end", Lesson.mode)
            assert.are.equal("idle", Lesson.turn())
        end)

        it("is watch while the lesson is about to answer the player's own prompt", function()
            define_test_chapter()
            teach(98)
            local d = raise("retaliation_offer", "player1")
            assert.are.equal("watch", Lesson.turn())
            assert.are.equal("WATCH", attrs["engineLessonTurnLabel.text"])
            assert.is_truthy(attrs["engineLessonTurnText.text"]:find("answers", 1, true))
            assert.are.equal("WATCH", attrs["engineLessonInputLabel.text"], "the input picture says WATCH")
            Lesson.paint()
            assert.are.equal("WATCH", attrs["engineLessonInputLabel.text"], "and keeps saying it on a repaint")
            assert.are.equal(d, Lesson._auto_d)
            State.pending_decision = nil
            assert.are.equal("act", Lesson.turn())
        end)

        ---Step A (the player's), then step B that claims the human's
        ---deploy_equip_select through its `when` (the ch2 shape:
        ---confirm_place_knight -> item). `late`: B's `when` holds only once
        ---the returned function is called.
        local function define_claim_chapter(late)
            flag = false
            local ready = not late
            Lesson.define_chapter({
                index = 95,
                written = true,
                steps = {
                    {
                        id = "a",
                        title = "A",
                        caption = "A.",
                        point = { kind = "unit", unit = "u1" },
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
                        id = "b",
                        title = "B",
                        caption = "Press the button.",
                        point = { kind = "unit", unit = "u1" },
                        allow = { { kind = "hud" } },
                        expect = {
                            check = function()
                                return false
                            end,
                        },
                        when = function()
                            local d = State.pending_decision
                            return ready and d ~= nil and d.type == "deploy_equip_select"
                        end,
                        do_it = function() end,
                    },
                },
            })
            return function()
                ready = true
            end
        end

        it("a prompt raised on one step and claimed by the next is the player's: YOUR TURN, the arrow", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            define_claim_chapter(false)
            teach(95)
            local d = raise("deploy_equip_select", "player1")
            assert.are.equal(d, Lesson._auto_d)
            assert.are.equal("watch", Lesson.turn(), "on A the lesson answers it")
            local auto_key = Lesson.auto_voice_key("deploy_equip_select")
            local queued = false
            for _, e in ipairs(Lesson._vo_queue) do
                queued = queued or e.key == auto_key
            end
            assert.is_true(queued, "the 'answers for you' line waits behind A's line")
            local pointed = count("at_object")
            flag = true
            Lesson._tick(0.5) -- A is done: B opens and claims the prompt
            assert.are.equal("b", Lesson._cur.step.id)
            assert.is_true(Lesson._claims(Lesson._cur, d))
            assert.are.equal("act", Lesson.turn())
            assert.are.equal("YOUR TURN", attrs["engineLessonTurnLabel.text"])
            assert.are.equal(Lesson.ACT_TEXT.point, attrs["engineLessonTurnText.text"])
            assert.is_true(count("at_object") > pointed, "B's arrow is drawn")
            assert.is_nil(Lesson._auto_d)
            assert.are.equal("", attrs["engineLessonNote.text"], "no 'the lesson answers for you' note")
            for _, e in ipairs(Lesson._vo_queue) do
                assert.are_not.equal(auto_key, e.key, "the 'answers for you' line is taken back")
            end
            run_waits()
            for _ = 1, 20 do
                Lesson._tick(0.5)
            end
            assert.are.equal(d, State.pending_decision, "the lesson did not answer it: the player does")
            assert.is_true(Lesson.permits("hud", {}))
            assert.are.equal("act", Lesson.turn())
            for _, u in ipairs(mp.clips) do
                assert.is_nil(u:find(auto_key, 1, true), "the 'answers for you' line is never said")
            end
        end)

        it("a prompt the current step claims only by the time the answer timer fires is left to the player", function()
            local ready = define_claim_chapter(true)
            teach(95)
            flag = true
            Lesson._tick(0.5)
            assert.are.equal("b", Lesson._cur.step.id)
            local d = raise("deploy_equip_select", "player1")
            assert.are.equal(d, Lesson._auto_d, "B does not claim it yet")
            assert.are.equal("watch", Lesson.turn())
            ready()
            assert.are.equal("act", Lesson.turn(), "B claims it now")
            run_waits()
            assert.are.equal(d, State.pending_decision, "not answered")
            assert.is_nil(Lesson._auto_d, "the answer timer let it go")
            assert.are.equal("act", Lesson.turn())
        end)

        it("the 'answers for you' line is taken back at the claim, before the voice moves on", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            Lesson.VOICE_WPS = 1000 -- every line lasts its pad
            Lesson.VOICE_PAD_S = 0.4
            local ready = define_claim_chapter(true)
            teach(95)
            flag = true
            Lesson._tick(0.5) -- A's line is over: B's starts at once
            assert.are.equal("b", Lesson._cur.step.id)
            local d = raise("deploy_equip_select", "player1")
            local auto_key = Lesson.auto_voice_key("deploy_equip_select")
            assert.are.same({ auto_key }, queue_keys(), "waits behind B's line")
            ready()
            run_waits() -- the answer timer: B claims it
            assert.are.same({}, queue_keys())
            Lesson._tick(0.5) -- B's line ends inside this tick
            for _, u in ipairs(mp.clips) do
                assert.is_nil(u:find(auto_key, 1, true), "the 'answers for you' line is never said")
            end
            assert.are.equal(d, State.pending_decision)
        end)
    end)

    describe("the banner", function()
        it("WATCH, blue, with the beat count, on a watched step; YOUR TURN, gold, after it", function()
            define_test_chapter()
            teach(98)
            assert.are.equal("true", attrs["engineLessonTurn.active"])
            assert.are.equal("YOUR TURN", attrs["engineLessonTurnLabel.text"])
            assert.are.equal(Lesson.TURN_LOOK.act.color, attrs["engineLessonTurn.color"])
            Lesson.skip()
            assert.are.equal(Lesson.TURN_LOOK.watch.color, attrs["engineLessonTurn.color"])
            assert.are.equal("WATCH 1 of 3", attrs["engineLessonTurnLabel.text"])
            assert.are.equal(Lesson.WATCH_TEXT.beats, attrs["engineLessonTurnText.text"])
            assert.are.equal(Lesson.TURN_LOOK.watch.outline, attrs["engineLessonCaption.outline"])
            step_waits()
            assert.are.equal("WATCH 2 of 3", attrs["engineLessonTurnLabel.text"])
            run_waits()
            assert.are.equal("YOUR TURN", attrs["engineLessonTurnLabel.text"])
            assert.are.equal(Lesson.TURN_LOOK.act.color, attrs["engineLessonTurn.color"])
            assert.are_not.equal(Lesson.TURN_LOOK.act.color, Lesson.TURN_LOOK.watch.color)
        end)

        it("sits under the panel's header, inside every fold of the panel, left of the HUD", function()
            local f = assert(io.open("lua/ui.lua", "r"))
            local src = f:read("*a")
            f:close()
            local panel = assert(src:match('<Panel id="engineLessonPanel".-\n</Panel>'))
            local tag = assert(panel:match('<Panel id="engineLessonTurn"[^>]*>'), "the banner is in the lesson panel")
            assert.is_truthy(tag:find('rectAlignment="UpperLeft"', 1, true))
            local top = tonumber(tag:match('offsetXY="%-?%d+ (%-?%d+)"'))
            local h = tonumber(tag:match('height="(%d+)"'))
            assert.is_truthy(tag:find('active="false"', 1, true), "hidden until a lesson paints it")
            for _, id in ipairs({ "engineLessonTurnLabel", "engineLessonTurnText" }) do
                assert.is_truthy(panel:find('id="' .. id .. '"', 1, true), id)
            end
            ---{ top, height } of a child panel, as the XML places it.
            local function box(id)
                local t = assert(panel:match('<Panel id="' .. id .. '"[^>]*>'), id)
                return tonumber(t:match('offsetXY="%-?%d+ (%-?%d+)"')), tonumber(t:match('height="(%d+)"'))
            end
            local cap_top, cap_h = box("engineLessonCaption")
            local body_top, body_h = box("engineLessonBody")
            assert.is_true(cap_top <= top - h, "the step card starts below the banner")
            assert.is_true(body_top <= cap_top - cap_h, "the step list starts below the step card")
            -- A lesson running: the banner is shown, the XML layout holds.
            define_test_chapter()
            teach(98)
            assert.are.equal("true", attrs["engineLessonTurn.active"])
            for fold = 0, 2 do
                Lesson.fold = fold
                Lesson.paint_fold()
                local ph = tonumber(attrs["engineLessonPanel.height"])
                assert.is_true(ph >= -top + h, "the banner, fold " .. fold)
                if fold <= 1 then
                    assert.are.equal("8 " .. cap_top, attrs["engineLessonCaption.offsetXY"])
                    assert.is_true(ph >= -cap_top + cap_h, "the step card, fold " .. fold)
                end
                if fold == 0 then
                    assert.are.equal("0 " .. body_top, attrs["engineLessonBody.offsetXY"])
                    assert.is_true(ph >= -body_top + body_h, "the step list, fold " .. fold)
                end
            end
            Lesson.fold = 0
            Lesson.paint_fold()
        end)

        it("leaves no empty strip under the header when the banner is hidden (end, failed)", function()
            define_test_chapter()
            teach(98)
            local shown = {}
            for fold = 0, 2 do
                Lesson.fold = fold
                Lesson.paint_fold()
                shown[fold] = tonumber(attrs["engineLessonPanel.height"])
            end
            Lesson.fold = 0
            Lesson._chapter_done()
            assert.are.equal("end", Lesson.mode)
            assert.are.equal("false", attrs["engineLessonTurn.active"])
            assert.are.equal("8 -36", attrs["engineLessonCaption.offsetXY"], "the step card moves up into the gap")
            assert.are.equal("0 -240", attrs["engineLessonBody.offsetXY"])
            for fold = 0, 2 do
                Lesson.fold = fold
                Lesson.paint_fold()
                assert.are.equal(shown[fold] - 38, tonumber(attrs["engineLessonPanel.height"]), "fold " .. fold)
            end
            Lesson.fold = 0
            teach(98)
            Lesson._fail("test")
            assert.are.equal("false", attrs["engineLessonTurn.active"])
            assert.are.equal(shown[0] - 38, tonumber(attrs["engineLessonPanel.height"]), "failed")
            teach(98)
            assert.are.equal("true", attrs["engineLessonTurn.active"])
            assert.are.equal(shown[0], tonumber(attrs["engineLessonPanel.height"]), "the banner back: the strip back")
            assert.are.equal("8 -74", attrs["engineLessonCaption.offsetXY"])
        end)

        it("folded to the header, the banner does not send the player to the hidden step card", function()
            Lesson.define_chapter({
                index = 93,
                written = true,
                steps = {
                    {
                        id = "plain",
                        title = "Plain",
                        caption = "Do it.",
                        expect = {
                            check = function()
                                return flag
                            end,
                        },
                        do_it = function()
                            flag = true
                        end,
                    },
                    { id = "free", title = "Free", caption = "Look.", confirm = "free", do_it = function() end },
                },
            })
            flag = false
            teach(93)
            assert.are.equal(Lesson.ACT_TEXT.plain, attrs["engineLessonTurnText.text"])
            Lesson.fold = 2
            Lesson.paint_fold()
            assert.are.equal(Lesson.ACT_TEXT.folded, attrs["engineLessonTurnText.text"])
            Lesson.fold = 1
            Lesson.paint_fold()
            assert.are.equal(Lesson.ACT_TEXT.plain, attrs["engineLessonTurnText.text"], "the step card is shown")
            Lesson.fold = 2
            Lesson.skip()
            Lesson._tick(0.5)
            assert.are.equal("free", Lesson._cur.step.id)
            assert.are.equal(Lesson.ACT_TEXT.folded, attrs["engineLessonTurnText.text"], "Next is hidden too")
            Lesson.fold = 0
            Lesson.paint_fold()
            assert.are.equal(Lesson.ACT_TEXT.next, attrs["engineLessonTurnText.text"])
        end)

        ---The banner labels a run shows, in order (each change once).
        local function labels_seen(fn)
            local seen = {}
            local set = _G.UI.setAttribute
            _G.UI.setAttribute = function(id, attr, value)
                if id == "engineLessonTurnLabel" and attr == "text" and seen[#seen] ~= value then
                    seen[#seen + 1] = value
                end
                set(id, attr, value)
            end
            fn()
            _G.UI.setAttribute = set
            return seen
        end

        it("counts the captioned beats over a run of watched steps, without restarting", function()
            Lesson.define_chapter({
                index = 92,
                written = true,
                steps = {
                    { id = "first", title = "First", caption = "Look.", confirm = "free", do_it = function() end },
                    {
                        id = "w1",
                        title = "W1",
                        caption = "W1.",
                        watch = { { caption = "One." }, {}, { caption = "Two." } },
                        do_it = function() end,
                    },
                    {
                        id = "w2",
                        title = "W2",
                        caption = "W2.",
                        watch = { { caption = "Three." }, { caption = "Four." } },
                        do_it = function() end,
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
            teach(92)
            local seen = labels_seen(function()
                Lesson.next()
                assert.are.equal(Lesson.WATCH_TEXT.beats, attrs["engineLessonTurnText.text"], "your turn follows")
                run_waits()
            end)
            assert.are.same({ "WATCH 1 of 4", "WATCH 2 of 4", "WATCH 3 of 4", "WATCH 4 of 4", "YOUR TURN" }, seen)
            assert.are.equal("last", Lesson._cur.step.id)
        end)

        it("a run that ends the chapter does not promise a turn; one captioned beat shows no count", function()
            Lesson.define_chapter({
                index = 91,
                written = true,
                steps = {
                    { id = "first", title = "First", caption = "Look.", confirm = "free", do_it = function() end },
                    {
                        id = "w1",
                        title = "W1",
                        caption = "W1.",
                        watch = { {}, { caption = "One." }, {}, {} },
                        do_it = function() end,
                        expect = { dwell = 1000 },
                    },
                },
            })
            teach(91)
            local seen = labels_seen(function()
                Lesson.next()
                step_waits()
                step_waits()
            end)
            assert.are.same({ "WATCH" }, seen)
            assert.are.equal(Lesson.WATCH_TEXT.beats_end, attrs["engineLessonTurnText.text"])
        end)

        it("the shipped chapters: ch4's opening run counts 1 to 11 of 11; lone runs show no count", function()
            Lesson.on = true
            Lesson.mode = "teach"
            ---Every label and text a chapter's steps i..j show, beat by beat.
            local function walk(ch_i, from, to)
                local ch = Lesson.CHAPTERS[ch_i]
                Lesson.chapter = ch_i
                local labels, texts = {}, {}
                for i = from, to do
                    local s = ch.steps[i]
                    for b = 1, #s.watch do
                        Lesson.step_i = i
                        Lesson._cur = { ch = ch, step = s, beat = b, ctx = {} }
                        local look = Lesson.turn_look("beats")
                        if labels[#labels] ~= look.label then
                            labels[#labels + 1] = look.label
                        end
                        texts[look.text] = true
                    end
                end
                Lesson._cur = nil
                return labels, texts
            end
            local labels, texts = walk(4, 1, 3)
            local want = {}
            for k = 1, 11 do
                want[k] = "WATCH " .. k .. " of 11"
            end
            assert.are.same(want, labels)
            assert.are.same({ [Lesson.WATCH_TEXT.beats] = true }, texts)
            -- ch1 husks_rest: one captioned beat of four, alone.
            local ch1 = Lesson.CHAPTERS[1]
            local hr = nil
            for i, s in ipairs(ch1.steps) do
                if s.id == "husks_rest" then
                    hr = i
                end
            end
            labels = walk(1, hr, hr)
            assert.are.same({ "WATCH" }, labels)
            -- ch2 opp_deploy + round1 end the chapter: no turn promised.
            local ch2 = Lesson.CHAPTERS[2]
            labels, texts = walk(2, #ch2.steps - 1, #ch2.steps)
            assert.are.same({ "WATCH 1 of 3", "WATCH 2 of 3", "WATCH 3 of 3" }, labels)
            assert.are.same({ [Lesson.WATCH_TEXT.beats_end] = true }, texts)
        end)

        it("says the table is being set up during a fast-forward", function()
            Lesson.on = true
            Lesson.mode = "ff"
            Lesson.target = 2
            Lesson.paint()
            -- AMENDED 2026-12-16: the set-up banner is labelled LOADING (a wait, nothing to watch).
            assert.are.equal("LOADING", attrs["engineLessonTurnLabel.text"])
            assert.are.equal(Lesson.WATCH_TEXT.setup, attrs["engineLessonTurnText.text"])
        end)

        it("turns green with 'press Next' when a confirm step's task is done", function()
            Lesson.define_chapter({
                index = 97,
                written = true,
                steps = {
                    {
                        id = "roll",
                        title = "Roll",
                        caption = "Roll.",
                        done_caption = "Rolled.",
                        confirm = "after",
                        point = { kind = "unit", unit = "u1" },
                        expect = {
                            check = function()
                                return flag
                            end,
                        },
                        do_it = function() end,
                    },
                },
            })
            flag = false
            teach(97)
            flag = true
            Lesson._tick(0.5)
            assert.are.equal(Lesson.TURN_LOOK.done.color, attrs["engineLessonTurn.color"])
            assert.are.equal(Lesson.ACT_TEXT.done, attrs["engineLessonTurnText.text"])
        end)

        it("is hidden on every exit: Leave, a failed table, the chapter's end, a reload", function()
            define_test_chapter()
            teach(98)
            Lesson.stop()
            assert.are.equal("false", attrs["engineLessonTurn.active"], "Leave lesson")
            teach(98)
            Lesson._fail("test")
            assert.are.equal("false", attrs["engineLessonTurn.active"], "failed")
            teach(98)
            Lesson._chapter_done()
            assert.are.equal("end", Lesson.mode)
            assert.are.equal("false", attrs["engineLessonTurn.active"], "the end of the lessons")
            Lesson.on_offer(2)
            attrs["engineLessonTurn.active"] = "true"
            Lesson.after_load({ chapter = 3 })
            Lesson.repaint_after_load()
            assert.are.equal("false", attrs["engineLessonTurn.active"], "a reload")
        end)

        it("a Skip in the middle of a watch keeps WATCH until the step is left", function()
            define_test_chapter()
            teach(98)
            Lesson.skip()
            Lesson.skip() -- fast
            assert.are.equal("watch", Lesson.turn())
            run_waits()
            assert.are.equal("act", Lesson.turn())
            assert.are.equal("YOUR TURN", attrs["engineLessonTurnLabel.text"])
        end)

        it("Back over a stateless step repaints the turn", function()
            Lesson.define_chapter({
                index = 96,
                written = true,
                steps = {
                    { id = "a", title = "A", caption = "A.", confirm = "free", ff = false, do_it = function() end },
                    {
                        id = "b",
                        title = "B",
                        caption = "B.",
                        watch = { { caption = "Wait." } },
                        do_it = function() end,
                        expect = { dwell = 1000 },
                    },
                },
            })
            teach(96)
            Lesson.next()
            run_waits()
            assert.are.equal("b", Lesson._cur.step.id)
            assert.are.equal("watch", Lesson.turn(), "a watched step stays WATCH until it is left")
            assert.is_true(Lesson.back())
            assert.are.equal("a", Lesson._cur.step.id)
            assert.are.equal("YOUR TURN", attrs["engineLessonTurnLabel.text"])
        end)
    end)

    describe("the pointer across a watch stretch", function()
        it("is hidden while the lesson answers for the player, then back, with a pulse", function()
            define_test_chapter()
            teach(98)
            local before = count("at_object")
            local pulses = count("pulse")
            assert.is_true(before >= 1)
            raise("retaliation_offer", "player1")
            local cleared = 0
            for _, c in ipairs(ptr.calls) do
                if c[1] == "clear" and c[2] == "point" then
                    cleared = cleared + 1
                end
            end
            assert.is_true(cleared >= 1, "the point is cleared")
            local at_mid = count("at_object")
            assert.are.equal("watch", Lesson.turn())
            Lesson.notify("repaint") -- the HUD repainted meanwhile: still no arrow
            assert.are.equal(at_mid, count("at_object"), "not pointed while the lesson answers")
            -- The lesson's answer (after HUMAN_PACE_S) takes the prompt away.
            State.pending_decision = nil
            Lesson._tick(0.5)
            assert.are.equal("act", Lesson.turn())
            assert.is_true(count("at_object") > at_mid, "pointed again")
            assert.are.equal(pulses + 1, count("pulse"), "one pulse at the hand-back")
        end)

        it("the hand-back pulses once, on the next poll tick; entering a chapter does not", function()
            define_test_chapter()
            teach(98)
            assert.are.equal(0, count("pulse"), "entering a chapter is no hand-back")
            Lesson.skip() -- click -> show (a watch): a real stretch
            run_waits() -- -> last
            assert.are.equal("YOUR TURN", attrs["engineLessonTurnLabel.text"], "the banner at once")
            assert.are.equal(0, count("pulse"), "the pulse waits for the poll")
            Lesson._tick(0.5)
            assert.are.equal(1, count("pulse"), "one pulse after the watched step")
            Lesson._tick(0.5)
            Lesson.paint()
            assert.are.equal(1, count("pulse"), "and only one")
        end)

        it("answers the lesson gives back to back (one call) are one stretch: no pulse, no turn line", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            define_test_chapter()
            teach(98)
            local d1 = raise("retaliation_offer", "player1")
            assert.are.equal("watch", Lesson.turn())
            -- The lesson's answer to d1 and the engine's next prompt, in one call:
            State.pending_decision = nil
            Lesson.notify("decision_resolved", { type = d1.type, player_key = "player1" })
            assert.are.equal("act", Lesson.turn(), "a blip")
            raise("swift_reaction", "player1")
            assert.are.equal("watch", Lesson.turn())
            for _, e in ipairs(Lesson._vo_queue) do
                assert.are_not.equal(Lesson.VOICE_TURN.key, e.key, "the turn line was taken back")
            end
            Lesson._tick(0.5)
            assert.are.equal(0, count("pulse"))
            for _, u in ipairs(mp.clips) do
                assert.is_nil(u:find(Lesson.VOICE_TURN.key, 1, true), "no 'your turn' said")
            end
        end)
    end)

    describe("the refusal line", function()
        it("says wait during a watch, with no pulse; the arrow hint when it is the player's turn", function()
            define_test_chapter()
            teach(98)
            assert.is_true(Lesson.refuse("activate", { guid = "G9" }))
            assert.is_true(said_line("Follow the arrow"))
            Lesson.skip()
            said = {}
            Lesson._last_refusal_t = nil
            local pulses = count("pulse")
            assert.is_true(Lesson.refuse("activate", { guid = "G9" }))
            assert.is_true(said_line(Lesson.WAIT_LINE), "the wait line")
            assert.is_false(said_line("Follow the arrow"))
            assert.are.equal(pulses, count("pulse"), "nothing to pulse at")
        end)

        it("says wait while the table is set up", function()
            Lesson.on = true
            Lesson.mode = "ff"
            assert.is_true(Lesson.refuse("activate", { guid = "G9" }))
            assert.is_true(said_line(Lesson.WAIT_LINE_SETUP))
        end)
    end)

    -- =====================================================================
    -- Part 2: narration
    -- =====================================================================

    describe("voice keys", function()
        it("every captioned step of every chapter has a voice key, unique, from chapter + id", function()
            local seen = {}
            for i = 0, Lesson.LAST_CHAPTER do
                local ch = Lesson.CHAPTERS[i]
                assert.is_not_nil(ch, "chapter " .. i)
                for _, s in ipairs(ch.steps) do
                    if s.caption then
                        assert.are.equal("ch" .. i .. "_" .. s.id, s.voice)
                        assert.is_nil(seen[s.voice], "duplicate " .. tostring(s.voice))
                        seen[s.voice] = true
                    end
                end
            end
        end)

        it("a chapter that names no voice gets them derived; a repeated beat caption is not said twice", function()
            define_test_chapter()
            local ch = Lesson.CHAPTERS[98]
            assert.are.equal("ch98_click", ch.steps[1].voice)
            assert.are.equal("ch98_show_1", ch.steps[2].watch[1].voice)
            assert.is_nil(ch.steps[2].watch[2].voice, "the same caption again")
            assert.are.equal("ch98_show_3", ch.steps[2].watch[3].voice)
        end)
    end)

    describe("the manifest rows (Lesson.voice_lines)", function()
        it("one row per key, every key unique, every text non-empty and spoken (no digits or symbols)", function()
            local rows = Lesson.voice_lines()
            assert.is_true(#rows >= 100, "rows: " .. #rows)
            local keys = {}
            for _, r in ipairs(rows) do
                assert.is_string(r.key)
                assert.is_nil(keys[r.key], "duplicate key " .. r.key)
                keys[r.key] = true
                assert.is_true(type(r.text) == "string" and #r.text > 0, r.key)
                assert.is_nil(r.text:find("[%d%+%=%*/<>%[%]{}|\n]"), r.key .. ": " .. r.text)
                assert.is_nil(r.text:find("\226\128\148", 1, true), r.key .. " has an em dash")
            end
            assert.is_true(keys[Lesson.VOICE_WATCH.key])
            assert.is_true(keys[Lesson.VOICE_TURN.key])
        end)

        it("covers every line the runner can play: each opened step, each said beat, each done caption", function()
            local keys = {}
            for _, r in ipairs(Lesson.voice_lines()) do
                keys[r.key] = r
            end
            for i = 0, Lesson.LAST_CHAPTER do
                for _, s in ipairs(Lesson.CHAPTERS[i].steps) do
                    local k = Lesson.step_opens_voice(s)
                    if k then
                        assert.is_not_nil(keys[k], k)
                        assert.are.equal(i, keys[k].chapter)
                        assert.are.equal(s.id, keys[k].step)
                    end
                    if s.done_voice then
                        assert.is_not_nil(keys[s.done_voice], s.done_voice)
                    end
                    for _, b in ipairs(s.watch or {}) do
                        if b.voice then
                            assert.is_not_nil(keys[b.voice], b.voice)
                        end
                    end
                end
            end
            for t, _ in pairs(Lesson.AUTO_NOTE) do
                assert.is_not_nil(keys[Lesson.auto_voice_key(t)], t)
            end
        end)

        it("every line the shipped chapters say has its spoken text beside the caption (say)", function()
            local n = 0
            for i = 0, Lesson.LAST_CHAPTER do
                for _, s in ipairs(Lesson.CHAPTERS[i].steps) do
                    if Lesson.step_opens_voice(s) then
                        n = n + 1
                        assert.is_string(s.say, "ch" .. i .. " " .. s.id)
                    end
                    if s.done_voice then
                        n = n + 1
                        assert.is_string(s.done_say, "ch" .. i .. " " .. s.id .. " (done)")
                    end
                    for k, b in ipairs(s.watch or {}) do
                        if b.voice then
                            n = n + 1
                            assert.is_string(b.say, "ch" .. i .. " " .. s.id .. " beat " .. k)
                        end
                    end
                end
            end
            local auto = 0
            for _, _ in pairs(Lesson.AUTO_NOTE) do
                auto = auto + 1
            end
            assert.are.equal(n + 2 + auto, #Lesson.voice_lines(), "one row per line, plus watch, turn and the answers")
        end)

        it("falls back to title + caption when a step has no say", function()
            define_test_chapter()
            local row = nil
            for _, r in ipairs(Lesson.voice_lines({ 98 })) do
                if r.key == "ch98_last" then
                    row = r
                end
            end
            assert.are.equal("Last. Done.", row and row.text)
        end)
    end)

    describe("playing the voice", function()
        it("is silent with no AUDIO_BASE, and with the voice off, for steps and the watch / turn lines", function()
            define_test_chapter()
            teach(98)
            Lesson.skip()
            run_waits()
            assert.are.equal(0, #mp.clips, "no AUDIO_BASE")
            Lesson._teardown()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            Lesson.voice = false
            teach(98)
            Lesson.skip()
            run_waits()
            Lesson._tick(0.5)
            assert.are.equal(0, #mp.clips, "voice off")
            assert.are.equal(0, mp.plays)
        end)

        it("plays the step's line, then queues (never cuts) the next until the first is over", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            define_test_chapter()
            teach(98)
            assert.are.same({ "https://example.invalid/ch98_click.mp3" }, mp.clips)
            assert.is_false(mp.repeat_track, "a voice line plays once")
            Lesson.skip() -- the watch: its line waits for the first one
            assert.are.equal(1, #mp.clips, "not cut")
            for _ = 1, 20 do
                Lesson._tick(0.5)
                run_waits(3)
            end
            assert.are.equal("https://example.invalid/" .. Lesson.VOICE_WATCH.key .. ".mp3", mp.clips[2])
            assert.are.equal("https://example.invalid/ch98_show_1.mp3", mp.clips[3])
        end)

        it("plays the watch line once per stretch and the turn line once when control comes back", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            Lesson.VOICE_WPS = 1000 -- every line is short: nothing waits
            Lesson.VOICE_PAD_S = 0
            define_test_chapter()
            teach(98)
            Lesson.skip()
            for _ = 1, 30 do
                Lesson._tick(0.5)
                run_waits(3)
            end
            local n_watch, n_turn = 0, 0
            for _, u in ipairs(mp.clips) do
                if u:find(Lesson.VOICE_WATCH.key, 1, true) then
                    n_watch = n_watch + 1
                end
                if u:find(Lesson.VOICE_TURN.key, 1, true) then
                    n_turn = n_turn + 1
                end
            end
            assert.are.equal(1, n_watch)
            assert.are.equal(1, n_turn)
            assert.are.equal("act", Lesson.turn())
        end)

        it("by default neither 'Watch this part' nor 'Your turn' is spoken; the turn state still changes", function()
            Lesson.VOICE_CUES = saved.cues -- the shipped default
            assert.is_false(Lesson.VOICE_CUES)
            Lesson.AUDIO_BASE = "https://example.invalid/"
            Lesson.VOICE_WPS = 1000
            Lesson.VOICE_PAD_S = 0
            define_test_chapter()
            teach(98)
            Lesson.skip()
            local saw_watch = false
            for _ = 1, 30 do
                Lesson._tick(0.5)
                run_waits(3)
                saw_watch = saw_watch or Lesson.turn() == "watch"
            end
            for _, u in ipairs(mp.clips) do
                assert.is_nil(u:find(Lesson.VOICE_WATCH.key, 1, true), "no 'watch this part' clip")
                assert.is_nil(u:find(Lesson.VOICE_TURN.key, 1, true), "no 'your turn' clip")
            end
            assert.is_true(saw_watch, "a watch stretch was passed")
            assert.is_true(#mp.clips > 0, "the steps' own narration still plays")
            assert.are.equal("act", Lesson.turn())
        end)

        it("a clip that never loads never stalls a step or a watch (the load cap, not the wait cap)", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            Lesson.VOICE_WAIT_CAP_S = 100000 -- only the load cap can free a beat
            mp.player_status = "Loading"
            define_test_chapter()
            teach(98)
            Lesson.skip()
            for _ = 1, 200 do
                Lesson._tick(0.5)
                run_waits(3)
            end
            assert.are.equal("last", Lesson._cur.step.id, "the watch went on")
            assert.are.equal("Loading", Lesson._voice_status())
            for _ = 1, 40 do
                Lesson._tick(0.5)
            end
            assert.is_false(Lesson.voice_busy(), "every line counted as said")
        end)

        it("a music player that throws changes nothing", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            _G.MusicPlayer = {
                setCurrentAudioclip = function()
                    error("no")
                end,
                play = function()
                    error("no")
                end,
            }
            define_test_chapter()
            teach(98)
            Lesson.skip()
            for _ = 1, 40 do
                Lesson._tick(0.5)
                run_waits(3)
            end
            assert.are.equal("last", Lesson._cur.step.id)
        end)

        it("a newer step line replaces one still waiting; the watch / turn line keeps its place", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            define_test_chapter()
            teach(98) -- ch98_click is being said
            Lesson._play_voice("ch98_last")
            Lesson._play_voice("ch98_show_3")
            assert.are.equal(1, #Lesson._vo_queue, "one step line waits")
            assert.are.equal("ch98_show_3", Lesson._vo_queue[1].key, "the newest")
            Lesson._play_voice(Lesson.VOICE_TURN.key, "state")
            Lesson._play_voice("ch98_last")
            assert.are.same(
                { Lesson.VOICE_TURN.key, "ch98_last" },
                { Lesson._vo_queue[1].key, Lesson._vo_queue[2].key },
                "a state line goes before the waiting step line, which the newer one replaces"
            )
            assert.are.equal(2, #Lesson._vo_queue)
        end)

        it("a state line keeps a waiting step line (it goes first), and replaces only a waiting state line", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            define_test_chapter()
            teach(98) -- ch98_click is being said
            Lesson._play_voice("ch98_last") -- the step's instruction waits
            Lesson._play_voice(Lesson.VOICE_TURN.key, "state")
            assert.are.same({ Lesson.VOICE_TURN.key, "ch98_last" }, queue_keys(), "step line kept, state first")
            Lesson._play_voice(Lesson.VOICE_WATCH.key, "state")
            assert.are.same({ Lesson.VOICE_WATCH.key, "ch98_last" }, queue_keys(), "the older state line goes")
            -- the other order: a state line waits, then a step line
            Lesson._vo_queue = {}
            Lesson._play_voice(Lesson.VOICE_TURN.key, "state")
            Lesson._play_voice("ch98_last")
            assert.are.same({ Lesson.VOICE_TURN.key, "ch98_last" }, queue_keys())
            -- and both are said, in that order
            for _ = 1, 30 do
                Lesson._tick(0.5)
            end
            local n = #mp.clips
            assert.are.equal("https://example.invalid/" .. Lesson.VOICE_TURN.key .. ".mp3", mp.clips[n - 1])
            assert.are.equal("https://example.invalid/ch98_last.mp3", mp.clips[n])
        end)

        it("a hand-back inside one call keeps the 'answers for you' line that was waiting", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            define_test_chapter()
            teach(98) -- ch98_click is being said
            local d1 = raise("retaliation_offer", "player1")
            local auto_key = Lesson.auto_voice_key(Lesson.AUTO_NOTE[d1.type] and d1.type or "default")
            assert.are.same({ auto_key }, queue_keys(), "the line waits for the step's line")
            State.pending_decision = nil
            Lesson.notify("decision_resolved", { type = d1.type, player_key = "player1" })
            assert.are.equal("act", Lesson.turn(), "a blip")
            raise("swift_reaction", "player1")
            assert.are.equal("watch", Lesson.turn())
            assert.are.same({ auto_key }, queue_keys(), "the turn line is taken back, the waiting line kept")
        end)

        it("a clip stuck loading counts as said after VOICE_LOAD_CAP_S plus its length, not before", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            mp.player_status = "Loading"
            define_test_chapter()
            teach(98)
            assert.is_true(Lesson.voice_busy())
            local len = Lesson.voice_secs("ch98_click")
            local secs = Lesson.VOICE_LOAD_CAP_S + len
            local t = 0
            while t < len + 1 do
                Lesson._tick(0.5)
                t = t + 0.5
            end
            assert.is_true(Lesson.voice_busy(), "still held at its length + 1 s while it loads")
            while Lesson.voice_busy() and t < 60 do
                Lesson._tick(0.5)
                t = t + 0.5
            end
            assert.is_true(t <= secs + 0.5, "free after " .. t .. " s (cap " .. secs .. ")")
            assert.is_true(t >= secs - 0.5, "not before the load cap: " .. t .. " s (cap " .. secs .. ")")
        end)

        it("a confirm step's done caption says its own line", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            Lesson.define_chapter({
                index = 97,
                written = true,
                steps = {
                    {
                        id = "roll",
                        title = "Roll",
                        caption = "Roll.",
                        done_caption = "Rolled.",
                        confirm = "after",
                        expect = {
                            check = function()
                                return flag
                            end,
                        },
                        do_it = function() end,
                    },
                },
            })
            flag = false
            teach(97)
            flag = true
            for _ = 1, 10 do
                Lesson._tick(0.5)
            end
            assert.are.equal("https://example.invalid/ch97_roll_done.mp3", mp.clips[#mp.clips])
        end)

        it("a long WATCH with no line of its own (a slow glide) says the watch line once, not at once", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            Lesson.VOICE_WPS = 1000
            Lesson.VOICE_PAD_S = 0
            define_test_chapter()
            teach(98)
            Lesson._tick(0.5) -- the step's own line is over
            Lesson._carrying = 1 -- the lesson glides a piece
            local before = #mp.clips
            Lesson._tick(0.5)
            assert.are.equal("watch", Lesson.turn())
            assert.are.equal(before, #mp.clips, "not at once: a short hand-over says nothing")
            for _ = 1, 8 do
                Lesson._tick(0.5)
            end
            local n = 0
            for k = before + 1, #mp.clips do
                if mp.clips[k]:find(Lesson.VOICE_WATCH.key, 1, true) then
                    n = n + 1
                end
            end
            assert.are.equal(1, n)
            Lesson._carrying = 0
        end)

        it("Voice: off and Leave lesson stop the line and drop the queue", function()
            Lesson.AUDIO_BASE = "https://example.invalid/"
            define_test_chapter()
            teach(98)
            Lesson.skip()
            assert.is_true(Lesson.voice_busy())
            Lesson.on_voice()
            assert.is_false(Lesson.voice_busy(), "the queue is dropped")
            assert.is_true(mp.pauses >= 1)
            Lesson.on_voice()
            Lesson._play_voice("ch98_click")
            assert.is_true(Lesson.voice_busy())
            local pauses = mp.pauses
            Lesson.stop()
            assert.is_false(Lesson.voice_busy())
            assert.are.equal(pauses + 1, mp.pauses, "the line stops")
        end)
    end)

    describe("a line's length (Lesson.voice_secs)", function()
        local saved_len = nil
        before_each(function()
            saved_len = Lesson.VOICE_LEN
        end)
        after_each(function()
            Lesson.VOICE_LEN = saved_len
        end)

        it("is the clip's own length plus the pad where it is known, and the estimate where it is not", function()
            Lesson.VOICE_LEN = { lesson_watch = 7.5 }
            assert.are.equal(7.5 + Lesson.VOICE_PAD_S, Lesson.voice_secs(Lesson.VOICE_WATCH.key))
            -- "Your turn." has no entry: 2 words at VOICE_WPS plus the pad
            assert.are.equal(2 / Lesson.VOICE_WPS + Lesson.VOICE_PAD_S, Lesson.voice_secs(Lesson.VOICE_TURN.key))
            Lesson.VOICE_LEN = nil
            assert.are.equal(3 / Lesson.VOICE_WPS + Lesson.VOICE_PAD_S, Lesson.voice_secs(Lesson.VOICE_WATCH.key))
        end)

        it("the shipped lengths cover every line of the manifest and nothing else", function()
            Lesson.VOICE_LEN = nil
            package.loaded["lua.lessons.voice_len"] = nil
            require("lua.lessons.voice_len")
            local len = Lesson.VOICE_LEN
            assert.is_table(len)
            local keys = {}
            for _, r in ipairs(Lesson.voice_lines()) do
                keys[r.key] = true
                assert.is_number(len[r.key], "no clip length for " .. tostring(r.key))
                assert.is_true(len[r.key] > 0.5 and len[r.key] < 30, "an unlikely length for " .. tostring(r.key))
            end
            for k in pairs(len) do
                assert.is_true(keys[k] == true, "a length for a line the lessons do not have: " .. tostring(k))
            end
        end)
    end)
end)
