-- S244 fix round: the runner and hook faults two reviews found.
--   1. a reload: the "continue?" offer is painted after the engine XML (and
--      only a painted offer holds the bot); the reaction setting, the locked
--      pieces and the pointer's drawings come back with the save and are put
--      right on Play on / Leave;
--   2. the pointer's leftovers after a reload: marked pop texts destroyed, the
--      objects it drew on given their own lines back;
--   3. a throw in step code loses neither a roll (combat.lua) nor a drop
--      (main.lua);
--   4. the input guard takes table input from the lesson's human only;
--   5. a refused pickup's mark expires when no drop follows;
--   6. leaving: the big corner buttons go back to normal, one chat line says
--      the decks are in lesson order.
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
require("engine_mode")
require("tutorial")
require("pointer")
require("lesson")
require("lessons.ch0_table")
require("lessons.drive_setup")
require("lessons.ch1_setup")
require("lessons.ch2_deploy")
require("lessons.ch3_activation")
require("lessons.ch4_charge")
require("lessons.ch5_cards")
require("lessons.ch6_end_round")
require("lessons.ch7_first_game")
require("main")
require("bot")

describe("S244 Lesson fix round", function()
    local said, saved_chapters, attrs, objects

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

    local function piece(guid)
        local o = { interactable = true, held_by_color = nil, lines = nil }
        o.getGUID = function()
            return guid
        end
        o.getPosition = function()
            return { x = 1, y = 2, z = 3 }
        end
        o.getRotation = function()
            return { x = 0, y = 0, z = 0 }
        end
        o.setPositionSmooth = function(p)
            o.moved_to = p
        end
        o.setRotationSmooth = function() end
        o.isDestroyed = function()
            return false
        end
        o.getVectorLines = function()
            return o.lines or {}
        end
        o.setVectorLines = function(l)
            o.lines = l
        end
        objects[guid] = o
        return o
    end

    local function said_line(text)
        for _, m in ipairs(said) do
            if m:find(text, 1, true) then
                return true
            end
        end
        return false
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
        attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        objects = {}
        _G.getObjectFromGUID = function(g)
            return objects[g]
        end
        saved_chapters = {}
        for k, v in pairs(Lesson.CHAPTERS) do
            saved_chapters[k] = v
        end
        Lesson._teardown()
        Lesson._reset_run()
        Lesson._offer = nil
        Lesson._offer_painted = nil
        Lesson._locked = {}
        Lesson._saved_hosts = nil
        Pointer._reset()
    end)

    after_each(function()
        Lesson._teardown()
        Lesson._offer = nil
        Lesson._offer_painted = nil
        Lesson.CHAPTERS = {}
        for k, v in pairs(saved_chapters) do
            Lesson.CHAPTERS[k] = v
        end
        Pointer._reset()
        _tts_mock.restore()
    end)

    -- =====================================================================
    describe("a reload in a lesson", function()
        local real_engine, real_all

        before_each(function()
            real_engine = EngineMode.enabled
            EngineMode.enabled = true
            real_all = rawget(_G, "getAllObjects")
        end)
        after_each(function()
            EngineMode.enabled = real_engine
            _G.getAllObjects = real_all
        end)

        ---onSave in a lesson, then a fresh VM's view (the lesson fields gone),
        ---then onLoad of that save. The engine XML declares the offer hidden:
        ---the mock's setXml writes that, as TTS applies the declaration.
        local function save_and_reload(setup)
            local captured = nil
            _G.JSON.encode = function(val)
                captured = val
                return "ENCODED"
            end
            _G.JSON.decode = function(str)
                if str == "ENCODED" then
                    return captured
                end
                return nil
            end
            Lesson.on = true
            Lesson.mode = "teach"
            Lesson.chapter = 5
            State.setup_started = true
            State.current_phase = "action"
            setup()
            local saved = onSave()
            -- a new VM: nothing of the lesson in memory
            Lesson.on = false
            Lesson.mode = nil
            Lesson._locked = {}
            Lesson._prompts_initial = nil
            Lesson._prompts_were = nil
            Lesson._saved_hosts = nil
            Lesson._offer = nil
            Pointer._reset()
            local real_xml = UI.setXml
            _G.UI.setXml = function(...)
                attrs["engineLessonOffer.active"] = "false"
                if real_xml then
                    return real_xml(...)
                end
            end
            onLoad(saved)
            _G.UI.setXml = real_xml
            return captured
        end

        it("paints the continue offer AFTER the engine XML, and only then holds the bot", function()
            local data = save_and_reload(function() end)
            assert.are.equal(5, data.lesson.chapter)
            assert.are.equal("true", attrs["engineLessonOffer.active"], "the offer is on screen")
            assert.is_true(Lesson.bot_must_wait())
            onLessonOffer2(nil) -- Play on
            assert.is_false(Lesson.bot_must_wait())
            assert.are.equal("false", attrs["engineLessonOffer.active"])
        end)

        it("an offer that never reached the screen does not freeze the bot", function()
            Lesson.after_load({ chapter = 4 })
            assert.is_false(Lesson.bot_must_wait())
            Lesson.repaint_after_load()
            assert.is_true(Lesson.bot_must_wait())
        end)

        it("Play on after a reload puts back the reaction setting and unlocks the locked pieces", function()
            local g1 = piece("g1")
            g1.interactable = false
            State.players.player1.swift_prompts = true -- chapter 5 turned them on
            save_and_reload(function()
                Lesson._prompts_initial = false -- the human had them off
                Lesson._prompts_were = nil
                Lesson._locked = { g1 = true }
            end)
            assert.is_false(g1.interactable, "still locked while the offer waits")
            onLessonOffer2(nil)
            assert.is_true(g1.interactable)
            assert.is_false(State.swift_prompts_on("player1"))
        end)

        it("the pointer's leftovers go: marked pop texts destroyed, drawn-on objects get their lines back", function()
            local host = piece("host1")
            host.lines = { { points = { { 0, 0, 0 }, { 1, 0, 0 } }, color = { 1, 0, 0 }, thickness = 0.1 } }
            local pop_gone, other_gone = false, false
            local pop = {
                getGMNotes = function()
                    return Pointer.POP_MARK
                end,
                getGUID = function()
                    return "pop1"
                end,
                destruct = function()
                    pop_gone = true
                end,
            }
            local other = {
                getGMNotes = function()
                    return ""
                end,
                getGUID = function()
                    return "o1"
                end,
                destruct = function()
                    other_gone = true
                end,
            }
            _G.getAllObjects = function()
                return { pop, other }
            end
            save_and_reload(function()
                -- the player's own line on the host, then the pointer's on top
                Lesson._saved_hosts = {
                    host1 = { { points = { { 0, 0, 0 }, { 2, 0, 0 } }, color = { 0, 1, 0, 1 }, thickness = 0.2 } },
                }
            end)
            assert.is_true(pop_gone)
            assert.is_false(other_gone)
            assert.are.equal(1, #host.lines)
            assert.are.equal(0.2, host.lines[1].thickness, "the host's own line, not the pointer's")
            assert.is_nil(Lesson._saved_hosts)
        end)

        it("the pointer's hosts ride in the save as plain tables", function()
            local host = piece("host2")
            host.positionToLocal = function(v)
                return v
            end
            host.lines = { { points = { Vector(0, 0, 0), Vector(3, 0, 0) }, color = { 0, 0, 1 }, thickness = 0.3 } }
            Lesson.on = true
            Lesson.mode = "teach"
            Lesson.chapter = 2
            Pointer.at_object("host2")
            pcall(Pointer._tick)
            local rec = Lesson.save_fields()
            assert.is_table(rec.hosts and rec.hosts.host2, "the drawn-on object is recorded")
            assert.are.same({ 3, 0, 0 }, rec.hosts.host2[1].points[2])
            Pointer.clear()
        end)

        it("a resumed lesson keeps the reaction setting its save carried", function()
            State.players.player1.swift_prompts = true -- chapter 5 had turned them on
            Lesson.after_load({ chapter = 5, prompts_initial = false })
            Lesson.on = true -- Continue: the restart turns them off again...
            Lesson._swift_prompts_off()
            assert.is_false(State.swift_prompts_on("player1"))
            Lesson.H.swift_prompts(true)
            Lesson.stop() -- ...and Leave puts back what the human had: off
            assert.is_false(State.swift_prompts_on("player1"))
        end)

        it("every pop text carries the mark the sweep looks for", function()
            local notes = nil
            local real = rawget(_G, "spawnObject")
            _G.spawnObject = function()
                return {
                    getGUID = function()
                        return "t1"
                    end,
                    TextTool = {
                        setValue = function() end,
                        setFontSize = function() end,
                        setFontColor = function() end,
                    },
                    setGMNotes = function(n)
                        notes = n
                    end,
                }
            end
            Pointer.pop({ x = 0, y = 1, z = 0 }, "+10")
            _G.spawnObject = real
            assert.are.equal(Pointer.POP_MARK, notes)
        end)

        it("the save carries the reaction setting and the locks", function()
            Lesson.on = true
            Lesson.mode = "teach"
            Lesson.chapter = 3
            Lesson._prompts_initial = true
            Lesson._prompts_were = true
            Lesson._locked = { a = true }
            local rec = Lesson.save_fields()
            assert.are.equal(3, rec.chapter)
            assert.is_true(rec.prompts_initial)
            assert.is_true(rec.prompts_were)
            assert.are.same({ a = true }, rec.locked)
            Lesson._locked = {}
        end)
    end)

    -- =====================================================================
    describe("a throw in step code", function()
        it("does not hang a roll: the die's own value stands, one [Lesson] line", function()
            local polls, waited = {}, {}
            _G.Wait.condition = function(run, cond)
                table.insert(polls, { run = run, cond = cond })
            end
            Combat._roll_waiters = {
                player1 = function(v)
                    table.insert(waited, v)
                end,
            }
            local real = Lesson.die_result
            Lesson.die_result = function()
                error("step code broke")
            end
            Lesson.on = true
            Combat._on_die_settled({
                name = "Die_20",
                resting = true,
                getGUID = function()
                    return "die_red"
                end,
                getColorTint = function()
                    return { r = 1, g = 0, b = 0 }
                end,
                getValue = function()
                    return 7
                end,
                isDestroyed = function()
                    return false
                end,
            }, nil)
            for _, p in ipairs(polls) do
                if p.cond() then
                    p.run()
                end
            end
            Lesson.die_result = real
            Combat._roll_waiters = {}
            assert.are.same({ 7 }, waited)
            assert.is_true(said_line("[Lesson]"))
        end)

        it("does not lose a drop: one [Lesson] line and the engine handles the drop", function()
            lesson_with({})
            local real = Lesson.notify
            Lesson.notify = function()
                error("step code broke")
            end
            local reached = false
            local real_prev = Bridge.move_preview_active
            Bridge.move_preview_active = function()
                reached = true
                return false
            end
            local o = piece("d1")
            local ok = pcall(onObjectDrop, "Red", o)
            Lesson.notify = real
            Bridge.move_preview_active = real_prev
            assert.is_true(ok)
            assert.is_true(reached, "the drop went on to the engine")
            assert.is_true(said_line("[Lesson]"))
        end)
    end)

    -- =====================================================================
    describe("the input guard", function()
        local function allow_p1()
            lesson_with({
                {
                    kind = "pickup",
                    test = function(d)
                        return d.guid == "p1"
                    end,
                },
            })
        end

        it("a pickup the step allows is the human's only; other colours quietly refused; scripts pass", function()
            allow_p1()
            local o = piece("p1")
            onObjectPickUp("Blue", o)
            assert.is_not_nil(Lesson._refused_pick.p1, "Blue's pickup refused")
            assert.is_false(said_line("Follow the arrow"), "quietly")
            onObjectDrop("Blue", o)
            assert.are.same({ x = 1, y = 2, z = 3 }, o.moved_to, "and put back")
            o.moved_to = nil
            assert.is_false(Lesson.refuse_pickup("p1", "Red"))
            assert.is_false(Lesson.refuse_pickup("p1", nil), "a script's call")
        end)

        it("a refused pickup's mark expires when no drop follows, but not while the piece is held", function()
            lesson_with({})
            local a, b = piece("a"), piece("b")
            assert.is_true(Lesson.refuse_pickup("a", "Red"))
            assert.is_true(Lesson.refuse_pickup("b", "Red"))
            a.held_by_color = nil -- put down without a drop event
            b.held_by_color = "Red"
            Lesson._tick(Lesson.REFUSED_PICK_S + 1)
            assert.is_nil(Lesson._refused_pick.a)
            assert.is_not_nil(Lesson._refused_pick.b, "still in the hand")
            assert.is_true(Lesson.refuse_drop("b"))
            assert.is_false(Lesson.refuse_drop("a"))
        end)

        it("a step change drops the marks of pieces not in a hand", function()
            lesson_with({})
            piece("c")
            Lesson.refuse_pickup("c", "Red")
            Lesson._leave(Lesson._cur)
            assert.is_nil(Lesson._refused_pick.c)
        end)
    end)

    -- =====================================================================
    describe("leaving mid-lesson", function()
        it("puts the normal corner buttons back when the corner choice is up", function()
            local made, cleared = {}, 0
            objects[Config.GUIDS.battlefield] = {
                createButton = function(b)
                    table.insert(made, b)
                end,
                clearButtons = function()
                    cleared = cleared + 1
                    made = {}
                end,
            }
            lesson_with({})
            Setup.create_deployment_buttons()
            assert.are.equal("X", made[1].label)
            State.set_pending_decision({
                type = "deployment_zone_choice",
                player_key = "player1",
                context = {},
                callback = function() end,
            })
            Lesson.stop()
            assert.are.equal(1, cleared)
            local corners = 0
            for _, b in ipairs(made) do
                if b.click_function and b.click_function:find("onChooseDeploymentZone_", 1, true) then
                    corners = corners + 1
                    assert.are.equal("x", b.label)
                end
            end
            assert.are.equal(4, corners)
        end)

        it("says once that the decks are in lesson order when the game goes on", function()
            State.setup_started = true
            lesson_with({})
            onLessonExit(nil)
            assert.is_true(said_line("lesson's order"))
            said = {}
            lesson_with({})
            Lesson.stop({ new_game = true })
            assert.is_false(said_line("lesson's order"), "not when a new game follows")
        end)
    end)

    -- =====================================================================
    describe("the captions (rules accuracy, card text over rulebook)", function()
        ---Every caption of chapter `i`'s step `id` (its own and its beats').
        local function text_of(i, id)
            for _, st in ipairs(Lesson.CHAPTERS[i].steps) do
                if st.id == id then
                    local t = { st.caption or "" }
                    for _, b in ipairs(st.watch or {}) do
                        t[#t + 1] = b.caption or ""
                    end
                    return table.concat(t, " ")
                end
            end
            error("no step " .. id .. " in chapter " .. i)
        end
        local function has(i, id, words)
            local t = text_of(i, id)
            assert.is_truthy(t:find(words, 1, true), i .. ":" .. id .. " says '" .. words .. "': " .. t)
        end

        it("say what the rules say", function()
            has(0, "look", "Press Next") -- what completes the step (confirm = "free")
            has(0, "read_card", "Press Next")
            has(0, "read_card", "your leader")
            has(1, "terrain_roll", "20-sided die")
            has(1, "skip_rest", "4 pieces each")
            has(1, "opp_skip", "10 mastery")
            has(1, "keep", "one card fewer")
            has(1, "keep", "at the bottom")
            has(1, "reward", "initiative (who goes first)")
            -- The S245 rewrite changed this caption for the stage spot (the card row below the
            -- battlefield); its "winning the initiative lets you deploy first"
            -- clause went with it
            has(2, "stage_seeker", "below the battlefield")
            has(2, "stage_seeker", "what you pay with")
            has(2, "round1", "Refresh (draw 2, gain echo), Deploy, Action")
            has(3, "target", "Health")
            has(3, "roll", "Roll + Accuracy")
            has(3, "counterattack", "Power")
            has(3, "protect", "always active")
            has(4, "opp_walks", "plus melee reach")
            has(4, "opp_charge", "plus")
            has(4, "engaged", "Within 1 inch")
            has(4, "engaged", "free strike")
            has(5, "ward", "any time in the Action phase")
            has(5, "spell", "not action points")
            has(5, "spell", "onto the ring")
            has(6, "opp_turn", "Blue chooses to end")
            has(6, "mastery", "40 or more wins")
            has(6, "stage_priest", "beside your")
            assert.are.equal(
                "Deploy a new unit",
                (function()
                    for _, st in ipairs(Lesson.CHAPTERS[6].steps) do
                        if st.id == "stage_priest" then
                            return st.title
                        end
                    end
                end)()
            )
            for _, st in ipairs(Lesson.CHAPTERS[7].steps) do
                if st.input == "hover" then
                    -- a "look here" step: read, then Next (no hover to finish it)
                    assert.are.equal("free", st.confirm, st.id)
                    assert.is_nil(st.expect, st.id)
                    assert.is_nil(st.caption:find("Click", 1, true), st.id)
                end
            end
        end)

        it("action points are explained before a caption says both are spent", function()
            local seen_ap = false
            for i = 0, 7 do
                for _, st in ipairs(Lesson.CHAPTERS[i].steps) do
                    local t = { st.caption or "" }
                    for _, b in ipairs(st.watch or {}) do
                        t[#t + 1] = b.caption or ""
                    end
                    for _, c in ipairs(t) do
                        if c:find("2 action points", 1, true) then
                            seen_ap = true
                        end
                        if c:find("oth action points", 1, true) or c:find("oth points", 1, true) then
                            assert.is_true(seen_ap, i .. ":" .. st.id)
                        end
                    end
                end
            end
        end)

        it("the walkthrough is shorter: chapter 6 has one human deploy step, chapter 4 one round-end step", function()
            local ids = {}
            for _, st in ipairs(Lesson.CHAPTERS[6].steps) do
                ids[st.id] = st.watch and "watch" or "human"
            end
            assert.are.equal("human", ids.stage_priest)
            assert.are.equal("watch", ids.priest_down)
            assert.is_nil(ids.confirm_priest)
            assert.is_nil(ids.place_priest)
            local c4 = {}
            for _, st in ipairs(Lesson.CHAPTERS[4].steps) do
                c4[st.id] = true
            end
            assert.is_true(c4.round_ends)
            assert.is_nil(c4.knight_waits)
            assert.is_nil(c4.new_round)
        end)
    end)
end)
