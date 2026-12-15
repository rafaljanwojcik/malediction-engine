-- S244: the Lesson's hooks in the engine (lua/lesson.lua is the runner; these
-- are the small guarded calls it needs elsewhere). Each is pinned twice: it
-- acts while a lesson runs, and it changes nothing outside one.
--   state.lua    State.resolve_decision notifies the lesson
--   main.lua     the input guard (pickup / drop / activate / target), onSave
--   ui.lua       the HUD prompt buttons' guard (_prompt_owner_ok), the
--                corrected action hint, the lesson panels
--   combat.lua   a settled die reads the lesson's forced result
--   phases.lua   no opening shuffle in a lesson: the lesson's cards on top
--   setup.lua    the corner buttons: big in a lesson, and only the pointed one
--   bot.lua      Bot.tick holds while a lesson runs
--   setup_compat setupLessons; confirmPlayAgain ends a lesson
--   engine_mode  setupLessons is an engine-on start
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("engine_mode")
require("tutorial")
require("lesson")
require("lessons.ch0_table")
require("lessons.drive_setup")
require("lessons.ch1_setup")
require("lessons.ch2_deploy")
require("lessons.ch3_activation")
require("main")
require("bot")

describe("S244 Lesson hooks", function()
    local said, saved_chapters

    -- A one-step chapter that allows exactly `allow`.
    local function lesson_with(allow)
        Lesson.define_chapter({
            index = 97,
            written = true,
            steps = {
                {
                    id = "only",
                    title = "Only",
                    caption = "Only.",
                    allow = allow or {},
                    expect = {
                        check = function()
                            return false
                        end,
                    },
                    do_it = function() end,
                },
            },
        })
        Lesson.on = true
        Lesson._run = (Lesson._run or 0) + 1
        Lesson.mode = "teach"
        Lesson.target = 97
        Lesson._begin_chapter(97)
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        said = {}
        _G.printToAll = function(m)
            table.insert(said, tostring(m))
        end
        _G.Wait.time = function() end
        saved_chapters = {}
        for k, v in pairs(Lesson.CHAPTERS) do
            saved_chapters[k] = v
        end
        Lesson._teardown()
        Lesson._reset_run()
        Lesson._offer = nil
    end)

    after_each(function()
        Lesson._teardown()
        Lesson._offer = nil
        Lesson.CHAPTERS = {}
        for k, v in pairs(saved_chapters) do
            Lesson.CHAPTERS[k] = v
        end
        _tts_mock.restore()
    end)

    describe("state.lua: State.resolve_decision", function()
        it("tells a running lesson what was answered, and nobody otherwise", function()
            local heard = {}
            local real = Lesson.notify
            Lesson.notify = function(ev, data)
                table.insert(heard, { ev, data })
            end
            State.set_pending_decision({ type = "mulligan", player_key = "player1", callback = function() end })
            State.resolve_decision("keep")
            assert.are.equal(0, #heard, "inert outside a lesson")
            Lesson.on = true
            State.set_pending_decision({ type = "mulligan", player_key = "player1", callback = function() end })
            State.resolve_decision("keep")
            Lesson.notify = real
            local got = nil
            for _, h in ipairs(heard) do
                if h[1] == "decision_resolved" then
                    got = h[2]
                end
            end
            assert.is_not_nil(got)
            assert.are.equal("mulligan", got.type)
            assert.are.equal("player1", got.player_key)
            assert.are.equal("keep", got.choice)
        end)
    end)

    describe("main.lua: the input guard", function()
        local function unit_obj(guid)
            return {
                getGUID = function()
                    return guid
                end,
            }
        end

        it("a refused Activate click answers nothing; outside a lesson the same click activates", function()
            State.current_phase = "action"
            State.units.u1 =
                { owner = "player1", card_name = "Sigrith Andravos", guid = "G1", position = { x = 0, y = 1, z = 0 } }
            local answered = 0
            local d = {
                type = "action_select_unit",
                player_key = "player1",
                context = { units = { "u1" } },
                callback = function()
                    answered = answered + 1
                end,
            }
            State.pending_decision = d
            lesson_with({})
            onUnitActivateClick(unit_obj("G1"), "Red")
            assert.are.equal(0, answered, "refused in the lesson")
            assert.are.equal(d, State.pending_decision)
            Lesson._teardown()
            onUnitActivateClick(unit_obj("G1"), "Red")
            assert.are.equal(1, answered, "the same click outside a lesson")
        end)

        it("a refused Target click answers nothing; outside a lesson the same click attacks", function()
            State.current_phase = "action"
            State.units.u9 =
                { owner = "player2", card_name = "Auric Evenhand", guid = "G9", position = { x = 0, y = 1, z = 0 } }
            local answered = {}
            local d = {
                type = "action_choose_action",
                player_key = "player1",
                context = {},
                callback = function(c)
                    table.insert(answered, c)
                end,
            }
            State.pending_decision = d
            lesson_with({ { kind = "activate" } })
            onUnitTargetClick(unit_obj("G9"), "Red")
            assert.are.equal(0, #answered)
            assert.are.equal(d, State.pending_decision)
            Lesson._teardown()
            onUnitTargetClick(unit_obj("G9"), "Red")
            assert.are.equal(1, #answered, "the control")
            assert.are.equal("attack", answered[1].action)
        end)

        it("a piece refused at pickup goes back where it was on its drop, and nothing else happens", function()
            lesson_with({})
            local moved_to = nil
            local obj = {
                type = "Generic",
                getGUID = function()
                    return "P1"
                end,
                getPosition = function()
                    return { x = 1, y = 2, z = 3 }
                end,
                getRotation = function()
                    return { x = 0, y = 90, z = 0 }
                end,
                setPositionSmooth = function(p)
                    moved_to = p
                end,
                setRotationSmooth = function() end,
            }
            onObjectPickUp("Red", obj)
            assert.is_true(#said >= 1 and said[#said]:find("Follow the arrow", 1, true) ~= nil)
            onObjectDrop("Red", obj)
            assert.are.same({ x = 1, y = 2, z = 3 }, moved_to, "back to where it was picked up")
        end)
    end)

    describe("ui.lua", function()
        it("a coloured click on a HUD prompt button the step does not allow answers nothing", function()
            local answered = {}
            local function raise()
                State.pending_decision = {
                    type = "mulligan",
                    player_key = "player1",
                    context = {},
                    callback = function(c)
                        table.insert(answered, c)
                    end,
                }
            end
            raise()
            lesson_with({
                {
                    kind = "hud",
                    test = function(dt)
                        return dt.button == "btn1" and dt.type == "mulligan"
                    end,
                },
            })
            onDecisionBtn2({ color = "Red" })
            assert.are.same({}, answered, "btn2 is not this step's")
            onDecisionBtn1({ color = "Red" })
            assert.are.same({ "keep" }, answered, "btn1 is")
            raise()
            UI_Decision._lesson_button = nil
            onSkillsToggle({ color = "Red" })
            assert.are.equal(1, #answered)
        end)

        it("outside a lesson the buttons answer as before", function()
            local answered = {}
            State.pending_decision = {
                type = "mulligan",
                player_key = "player1",
                context = {},
                callback = function(c)
                    table.insert(answered, c)
                end,
            }
            onDecisionBtn2({ color = "Red" })
            assert.are.same({ "mulligan" }, answered)
        end)

        it("the action hint names the real controls (no Move / Attack buttons)", function()
            State.current_phase = "action"
            local hint = UI_Engine.hint_text()
            assert.is_nil(hint:find("Use Move", 1, true))
            assert.is_truthy(hint:find("Activate", 1, true))
            assert.is_truthy(hint:find("Target", 1, true))
            assert.is_truthy(hint:find("Drag", 1, true))
        end)

        it("declares the lesson panels and every button they name has a handler", function()
            local xml = UI_Engine.get_xml()
            for _, id in ipairs({
                "engineLessonCaption",
                "engineLessonCaptionTitle",
                "engineLessonCaptionBody",
                "engineLessonPanel",
                "engineLessonBody",
                "engineLessonStep1",
                "engineLessonStep" .. Lesson.MAX_LIST_STEPS,
                "engineLessonInput",
                "engineLessonNote",
                "engineLessonOffer",
                "engineLessonSkipBtn",
                "engineLessonNextBtn",
                "engineLessonBackBtn",
                "engineLessonReplayBtn",
                "engineLessonVoiceBtn",
                "engineLessonFoldBtn",
            }) do
                assert.is_truthy(xml:find('id="' .. id .. '"', 1, true), id)
            end
            -- v1's one-text step list and the CLICK tag are gone
            assert.is_nil(xml:find('id="engineLessonSteps"', 1, true))
            assert.is_nil(xml:find('id="engineLessonClickTag"', 1, true))
            assert.is_truthy(xml:find('onClick="onLessonNext"', 1, true))
            assert.is_truthy(xml:find('onClick="onLessonBack"', 1, true))
            for name in xml:gmatch('onClick="(onLesson[%w_]*)"') do
                assert.is_function(rawget(_G, name), name)
            end
            for name in xml:gmatch('onClick="(onLanding[%w_]*)"') do
                assert.is_function(rawget(_G, name), name)
            end
        end)
    end)

    describe("combat.lua: a settled die", function()
        local polls, waited
        local function red_die(value, set)
            return {
                name = "Die_20",
                resting = true,
                getGUID = function()
                    return "die_red"
                end,
                getColorTint = function()
                    return { r = 1, g = 0, b = 0 }
                end,
                getValue = function()
                    return value
                end,
                setValue = function(v)
                    set[#set + 1] = v
                end,
                isDestroyed = function()
                    return false
                end,
            }
        end
        before_each(function()
            polls = {}
            _G.Wait.condition = function(run, cond)
                table.insert(polls, { run = run, cond = cond })
            end
            waited = {}
            Combat._roll_waiters = {
                player1 = function(v)
                    table.insert(waited, v)
                end,
            }
        end)
        after_each(function()
            Combat._roll_waiters = {}
        end)
        local function settle()
            for _, p in ipairs(polls) do
                if p.cond() then
                    p.run()
                end
            end
        end

        it("reads the lesson's forced result, and turns the die to it", function()
            Lesson.on = true
            Lesson._forced.player1 = 15
            local set = {}
            Combat._on_die_settled(red_die(4, set), nil)
            settle()
            assert.are.same({ 15 }, waited)
            assert.are.same({ 15 }, set)
        end)

        it("reads the die outside a lesson", function()
            local set = {}
            Combat._on_die_settled(red_die(4, set), nil)
            settle()
            assert.are.same({ 4 }, waited)
            assert.are.same({}, set)
        end)
    end)

    describe("phases.lua: the opening shuffle", function()
        it("is skipped in a lesson and runs outside one", function()
            local shuffled = 0
            local real = Phases._shuffle_deck
            Phases._shuffle_deck = function()
                shuffled = shuffled + 1
            end
            local real_resolve = Bridge._resolve_deck
            Bridge._resolve_deck = function()
                return nil
            end
            Lesson.on = true
            assert.is_true(Phases.shuffle_deck_if_synced("player1", "[Setup] opening shuffle"))
            assert.are.equal(0, shuffled)
            Phases.shuffle_deck_if_synced("player1", "[Spell] some card")
            assert.are.equal(1, shuffled, "only the opening shuffle is skipped")
            Lesson.on = false
            Phases.shuffle_deck_if_synced("player1", "[Setup] opening shuffle")
            assert.are.equal(2, shuffled)
            Phases._shuffle_deck = real
            Bridge._resolve_deck = real_resolve
        end)

        it("in a lesson, the lesson's cards go on top of the logical deck instead", function()
            local real_resolve = Bridge._resolve_deck
            Bridge._resolve_deck = function()
                return { fake = true } -- a physical deck: the guarded path would run
            end
            State.players.player1.deck = { "Rites of Might", "Great Shield", "Knight of Astaris", "Answer the Call" }
            Lesson.on = true
            assert.is_true(Phases.shuffle_deck_if_synced("player1", "[Setup] opening shuffle"))
            Lesson.on = false
            assert.are.same(
                { "Knight of Astaris", "Great Shield", "Answer the Call", "Rites of Might" },
                State.players.player1.deck
            )
            Bridge._resolve_deck = real_resolve
        end)
    end)

    describe("setup.lua: the corner buttons", function()
        local function corner_chapter()
            lesson_with({
                {
                    kind = "zone_pick",
                    test = function(detail)
                        return detail.zone == 4
                    end,
                },
            })
        end

        it("in a lesson only the corner the step allows answers; outside one any corner does", function()
            local got = {}
            local function ask()
                got = {}
                State.set_pending_decision({
                    type = "deployment_zone_choice",
                    player_key = "player1",
                    context = {},
                    callback = function(v)
                        table.insert(got, v)
                    end,
                })
            end
            local real_get = getObjectFromGUID
            _G.getObjectFromGUID = function()
                return nil
            end
            corner_chapter()
            ask()
            onChooseDeploymentZone_1(nil, "Red")
            assert.are.same({}, got, "a corner the step does not point at")
            onChooseDeploymentZone_4(nil, "Red")
            assert.are.same({ 4 }, got)
            Lesson._teardown()
            ask()
            onChooseDeploymentZone_1(nil, "Red")
            assert.are.same({ 1 }, got, "outside a lesson")
            _G.getObjectFromGUID = real_get
        end)

        it("are big labelled X buttons in a lesson, the plain small x outside one", function()
            local made = {}
            local real = getObjectFromGUID
            _G.getObjectFromGUID = function()
                return {
                    createButton = function(b)
                        table.insert(made, b)
                    end,
                }
            end
            Lesson.on = true
            Setup.create_deployment_buttons()
            Lesson.on = false
            assert.are.equal(4, #made)
            assert.are.equal("X", made[1].label)
            assert.is_true(made[1].width >= 200)
            made = {}
            Setup.create_deployment_buttons()
            assert.are.equal("x", made[1].label)
            assert.are.equal(80, made[1].width)
            _G.getObjectFromGUID = real
        end)
    end)

    describe("bot.lua: Bot.tick", function()
        it("holds while a lesson runs or its continue offer is up", function()
            -- A bot die in the air: an unheld tick waits for it ("rolling").
            local d = { type = "die_roll", player_key = "player2", context = {}, callback = function() end }
            State.pending_decision = d
            Bot._rolling = { decision = d }
            assert.are.equal("rolling", Bot.tick(), "the control: no lesson, the tick runs")
            Lesson.on = true
            assert.are.equal("idle", Bot.tick())
            Lesson.on = false
            Lesson._offer = 3
            Lesson._offer_painted = false
            assert.are.equal("rolling", Bot.tick(), "an offer not on screen holds nothing")
            Lesson._offer_painted = true
            assert.are.equal("idle", Bot.tick())
            Lesson._offer = nil
            Lesson._offer_painted = nil
            Bot._rolling = nil
        end)
    end)

    describe("the start and the end", function()
        it("setupLessons starts the lessons at chapter 0 and is an engine-on start", function()
            local got = nil
            local real = Lesson.start
            Lesson.start = function(p, ch)
                got = { p, ch }
            end
            setupLessons("P")
            Lesson.start = real
            assert.are.same({ "P", 0 }, got)
            assert.are.equal("engine_on", EngineMode.ROUTES.setupLessons)
        end)

        it("a new game from Play Again ends a running lesson", function()
            local real = Setup.reset_for_new_game
            Setup.reset_for_new_game = function() end
            lesson_with({})
            confirmPlayAgain()
            Setup.reset_for_new_game = real
            assert.is_false(Lesson.on)
        end)

        it("a plain vs-Bot start ends a running lesson, but the lesson's own restart does not", function()
            lesson_with({})
            Lesson._restarting = true
            pcall(Bot.setup_vs_bot, nil, "easy", true)
            assert.is_true(Lesson.on)
            Lesson._restarting = false
            pcall(Bot.setup_vs_bot, nil, "easy", true)
            assert.is_false(Lesson.on)
        end)

        it("onSave carries the lesson's chapter", function()
            local real = State.encode_save
            local data = nil
            State.encode_save = function(d)
                data = d
                return "{}"
            end
            lesson_with({})
            Lesson.chapter = 3
            onSave()
            assert.are.same({ chapter = 3 }, data.lesson)
            Lesson._teardown()
            onSave()
            State.encode_save = real
            assert.is_nil(data.lesson)
        end)
    end)
end)
