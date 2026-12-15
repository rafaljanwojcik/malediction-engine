-- S244 round C: chapters 6 (End of round) and 7 (Your first game) of the Lessons.
--
--   1. The chapter data (as round B's): taught, captions, prompts planned.
--   2. The numbers the captions name (CARD_DB, Config).
--   3. Leaving a lesson restores what it switched (Lesson.stop).
--   4. The final offer: its two buttons and what each calls.
--   5. THE TAIL PLAYED THROUGH THE REAL ENGINE, headless, from the board
--      chapter 3 ends on: chapters 4-5 fast-forwarded, 6 and 7 taught with
--      every step Skipped (each step's own driver, the handler a click or a
--      drop reaches); and again with chapter 6 fast-forwarded. Asserted: no
--      unplanned prompt and the end state.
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
require("main")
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

local PRISTINE = Events.snapshot()

-- The caption wraps in the left column's step card (Lesson.paint turns "\n"
-- into spaces): a total length cap instead of v1's 62-column bottom bar.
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

describe("S244 Lesson round C", function()
    -- =====================================================================
    describe("the chapter data", function()
        it("0 to 7 are taught; nothing is left planned", function()
            for i = 0, 7 do
                assert.is_true(Lesson.CHAPTERS[i].written, "chapter " .. i)
            end
            assert.is_nil(Lesson.PLAN[6])
            assert.is_nil(Lesson.PLAN[7])
            assert.are.equal("End of round", Lesson.CHAPTERS[6].title)
            assert.are.equal("Your first game", Lesson.CHAPTERS[7].title)
            assert.are.equal("final", Lesson.CHAPTERS[7].final_offer)
            assert.is_table(Lesson.OFFERS.final)
        end)

        it("every step: a unique id, short ASCII captions, an expect, a driver, a pointer or a watch", function()
            for i = 6, 7 do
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
                    if s.confirm == "free" and s.expect == nil then
                        -- chapter 7's "look here" steps: done by Next alone
                        assert.are.equal(7, i, where .. ": a Next-only step")
                    else
                        assert.is_table(s.expect, where .. " has an expect")
                    end
                    assert.is_function(s.do_it, where .. " has a driver")
                    assert.is_true(s.watch ~= nil or s.point ~= nil, where .. " points at something or is watched")
                    if s.watch == nil then
                        assert.is_function(s.when, where .. ": a taught step waits for its moment (when)")
                    end
                    if type(s.point) == "table" then
                        assert.is_true(Lesson.POINT_KINDS[s.point.kind] == true, where .. " point kind")
                    end
                    for _, beat in ipairs(s.watch or {}) do
                        if beat.caption then
                            lines_ok(where .. " beat", beat.caption)
                        end
                    end
                end
            end
            lines_ok("chapter 7 end text", Lesson.CHAPTERS[7].end_text)
            local o = Lesson.OFFERS.final
            assert.is_nil(o.text:find("[<>&]"))
            assert.is_true(#o.b1 <= 22 and #o.b2 <= 22, "the offer buttons are 230 px wide")
        end)

        it("every human prompt a chapter-6 step waits on is in its expects (else the lesson answers it)", function()
            local listed = {}
            for _, t in ipairs(Lesson.CHAPTERS[6].expects) do
                listed[t] = true
            end
            for _, t in ipairs({
                "initiative_bid_challenger",
                "deploy_select",
                "deploy_place",
                "action_select_unit",
                "action_choose_action",
                "relic_claim",
            }) do
                assert.is_true(listed[t] == true, t)
            end
            -- the human's bid and staging have a scripted answer word, so the
            -- steps that teach them claim them (or the incidental answers them)
            local function claimed(id, t)
                for _, s in ipairs(Lesson.CHAPTERS[6].steps) do
                    if s.id == id then
                        for _, c in ipairs(s.claims or {}) do
                            if c == t then
                                return true
                            end
                        end
                    end
                end
                return false
            end
            for _, id in ipairs({ "round_over", "bid_card", "confirm_bid" }) do
                assert.is_true(claimed(id, "initiative_bid_challenger@player1"), id)
            end
            for _, id in ipairs({ "opp_forfeits", "stage_priest", "priest_down" }) do
                assert.is_true(claimed(id, "deploy_select@player1"), id)
            end
            assert.is_true(claimed("priest_down", "deploy_place@player1"))
            -- chapter 7 holds Blue's round-5 bid on every step
            for _, s in ipairs(Lesson.CHAPTERS[7].steps) do
                local held = false
                for _, c in ipairs(s.claims or {}) do
                    held = held or c == "initiative_bid_challenger@player2"
                end
                assert.is_true(held, s.id)
            end
        end)
    end)

    -- =====================================================================
    describe("the numbers the captions name", function()
        it("Answer the Call costs 2; the Priest costs 4 and walks 6; a relic is 10; 40 wins", function()
            assert.are.equal(2, CARD_DB[Lesson.CH6_BID].echo_cost)
            local p = CARD_DB[Lesson.CH6_UNIT]
            assert.are.equal("unit", p.card_type)
            assert.are.equal(4, p.echo_cost)
            assert.are.equal(6, p.stats.speed)
            assert.are.equal(10, Config.RELIC_CLAIM_MASTERY_BONUS)
            assert.are.equal(10, Config.RELIC_CARRIER_MASTERY_PENALTY)
            assert.are.equal(40, Config.MASTERY_TO_WIN)
            assert.are.equal(1, Config.HUSK_CLAIM_RANGE)
            assert.are.equal(8, Config.ECHO_FORMULA(4), "the caption: round 4 gives 8 echo")
            -- the Priest and the bid card reach Red's hand by round 3 (DECK_TOPS)
            local have = {}
            for i, n in ipairs(Lesson.DECK_TOPS.player1) do
                have[n] = have[n] or i
            end
            assert.is_true(have[Lesson.CH6_UNIT] <= 11)
            assert.is_true(have[Lesson.CH6_BID] ~= nil)
        end)
    end)

    -- =====================================================================
    describe("leaving a lesson (Lesson.stop)", function()
        local saved
        before_each(function()
            _tts_mock.snapshot()
            State.init()
            saved = { attr = {}, set = Lesson._set }
            Lesson._set = function(id, k, v)
                saved.attr[id .. "." .. k] = v
            end
            Lesson._teardown()
            Lesson._reset_run()
        end)
        after_each(function()
            Lesson._set = saved.set
            Lesson._teardown()
            _tts_mock.restore()
        end)

        local function lesson_on()
            Lesson.on = true
            Lesson.mode = "teach"
            Lesson.chapter = 5
        end

        it("puts reaction prompts back ON when the human had them on (chapter 5 switched them)", function()
            State.players.player1.swift_prompts = true
            lesson_on()
            Lesson._swift_prompts_off()
            assert.is_false(State.swift_prompts_on("player1"))
            Lesson.H.swift_prompts(true) -- chapter 5's reaction
            Lesson.H.swift_prompts(false)
            Lesson.stop()
            assert.is_true(State.swift_prompts_on("player1"))
        end)

        it("leaves them OFF when the human had them off, even if chapter 5 turned them on", function()
            State.players.player1.swift_prompts = false
            lesson_on()
            Lesson._swift_prompts_off()
            Lesson.H.swift_prompts(true) -- left during chapter 5's reaction
            assert.is_true(State.swift_prompts_on("player1"))
            Lesson.stop()
            assert.is_false(State.swift_prompts_on("player1"))
        end)

        it("makes every locked piece interactable again, ends the bot's hold, hides the panels", function()
            local obj = { interactable = true }
            local was_get = _G.getObjectFromGUID
            _G.getObjectFromGUID = function(g)
                return g == "g1" and obj or nil
            end
            State.units.u1 = { owner = "player1", guid = "g1" }
            lesson_on()
            Lesson._lock_pieces({})
            assert.is_false(obj.interactable)
            assert.is_true(Lesson.bot_must_wait())
            Lesson.stop()
            _G.getObjectFromGUID = was_get
            assert.is_true(obj.interactable)
            assert.is_false(Lesson.on)
            assert.is_false(Lesson.bot_must_wait())
            -- one left column: the step card lives inside engineLessonPanel
            assert.are.equal("false", saved.attr["engineLessonPanel.active"])
            assert.are.equal("false", saved.attr["engineLessonInput.active"])
            assert.are.equal("", saved.attr["engineLessonNote.text"])
            assert.are.equal("false", saved.attr["engineLessonOffer.active"])
            assert.is_nil(Lesson._cur)
            assert.are.same({}, Lesson._forced)
        end)

        it("clears the pointers and the HUD tag", function()
            local calls = {}
            local was = Lesson._ptr
            Lesson._ptr = function(what)
                calls[#calls + 1] = what
            end
            lesson_on()
            Lesson.stop()
            Lesson._ptr = was
            local cleared = false
            for _, c in ipairs(calls) do
                cleared = cleared or c == "clear"
            end
            assert.is_true(cleared)
        end)
    end)

    -- =====================================================================
    describe("the final offer", function()
        local saved
        before_each(function()
            _tts_mock.snapshot()
            State.init()
            saved = { attr = {}, set = Lesson._set, guided = rawget(_G, "onLandingGuided") }
            Lesson._set = function(id, k, v)
                saved.attr[id .. "." .. k] = v
            end
            Lesson._teardown()
            Lesson._reset_run()
        end)
        after_each(function()
            Lesson._set = saved.set
            _G.onLandingGuided = saved.guided
            Lesson._teardown()
            _tts_mock.restore()
        end)

        it("the last chapter's end shows it: Guided first game / Keep playing", function()
            Lesson.on = true
            Lesson.mode = "teach"
            Lesson.chapter = 7
            Lesson._chapter_done()
            assert.are.equal("end", Lesson.mode)
            assert.are.equal("final", Lesson._offer_kind)
            assert.are.equal("true", saved.attr["engineLessonOffer.active"])
            assert.are.equal(Lesson.OFFERS.final.b1, saved.attr["engineLessonOfferBtn1.text"])
            assert.are.equal(Lesson.OFFERS.final.b2, saved.attr["engineLessonOfferBtn2.text"])
            assert.is_true(Lesson.bot_must_wait(), "the table holds until a button")
        end)

        it("Guided first game: the lesson stops, then the Learn page's guided start runs", function()
            local order = {}
            _G.onLandingGuided = function()
                order[#order + 1] = Lesson.on and "guided while on" or "guided"
            end
            Lesson.on = true
            Lesson.mode = "end"
            Lesson.chapter = 7
            Lesson.show_offer("final", 7)
            State.setup_started = true
            local lines = {}
            local real_say = Lesson._say
            Lesson._say = function(m)
                lines[#lines + 1] = m
            end
            onLessonOffer1(nil)
            Lesson._say = real_say
            assert.are.same({}, lines, "no 'game goes on' line: a new game follows")
            assert.are.same({ "guided" }, order)
            assert.is_false(Lesson.on)
            assert.is_false(Lesson.bot_must_wait())
            assert.are.equal("false", saved.attr["engineLessonOffer.active"])
        end)

        it("Keep playing: the lesson stops and nothing else starts", function()
            local started = false
            _G.onLandingGuided = function()
                started = true
            end
            Lesson.on = true
            Lesson.mode = "end"
            Lesson.chapter = 7
            Lesson.show_offer("final", 7)
            State.setup_started = true
            local lines = {}
            local real_say = Lesson._say
            Lesson._say = function(m)
                lines[#lines + 1] = m
            end
            onLessonOffer2(nil)
            Lesson._say = real_say
            assert.are.same({ Lesson.LEAVE_LINE }, lines, "the game goes on: one line")
            assert.is_false(started)
            assert.is_false(Lesson.on)
            assert.is_false(Lesson.bot_must_wait())
        end)

        it("the other offers are unchanged (end: Replay chapter / Play on)", function()
            Lesson.show_offer("end", 3)
            assert.are.equal("Replay chapter", saved.attr["engineLessonOfferBtn1.text"])
            assert.are.equal("Play on", saved.attr["engineLessonOfferBtn2.text"])
        end)
    end)

    -- =====================================================================
    describe("played through the engine (headless)", function()
        local queue, now, said, objects

        local function piece(guid, name, pos)
            local o = { guid = guid, type = "Figurine", tag = "Figurine", resting = true, interactable = true }
            o.pos = { x = pos[1], y = pos[2] or 1, z = pos[3] }
            o.getGUID = function()
                return guid
            end
            o.getName = function()
                return name
            end
            o.getPosition = function()
                return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
            end
            o.setPosition = function(p)
                o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
            end
            o.setPositionSmooth = o.setPosition
            o.call = function() end
            o.isSmoothMoving = function()
                return false
            end
            o.isDestroyed = function()
                return false
            end
            o.getRotation = function()
                return { x = 0, y = 0, z = 0 }
            end
            o.getBounds = function()
                return {
                    size = { x = 1.18, y = 1, z = 1.18 },
                    center = o.getPosition(),
                    offset = { x = 0, y = 0, z = 0 },
                }
            end
            return setmetatable(o, {
                __index = function(_, k)
                    if type(k) == "string" and k:match("^[a-z]+[A-Z]") then
                        return function() end
                    end
                    return nil
                end,
            })
        end

        local function unit(id, owner, name, x, z, hp)
            local card = CARD_DB[name]
            local st = Bridge._map_card_stats(card)
            local skills = {}
            for _, sk in ipairs(card.skills or {}) do
                skills[#skills + 1] = { name = sk.name, level = sk.level }
            end
            State.add_test_unit({
                unit_id = id,
                owner = owner,
                card_name = name,
                position = { x, 1, z },
                max_health = st.hp,
                health = hp or st.hp,
                stats = st,
                skills = skills,
                base_radius = 0.591,
            })
            EffectRegistry.register_unit_skills(id)
            objects["guid_" .. id] = piece("guid_" .. id, name, { x, 1, z })
        end

        ---The fake clock: run every Wait due by `now`.
        local function run_due()
            local guard = 0
            while guard < 500 do
                guard = guard + 1
                local best = nil
                for i, w in ipairs(queue) do
                    if w.t <= now and (best == nil or w.t < queue[best].t) then
                        best = i
                    end
                end
                if not best then
                    return
                end
                local w = table.remove(queue, best)
                w.fn()
            end
        end

        before_each(function()
            _tts_mock.snapshot()
            State.init()
            Events.restore(PRISTINE)
            EffectRegistry.reset()
            Engagement.reset()
            Combat.reset()
            Actions.reset()
            Spells.reset()
            SpellsSwift.reset()
            Terrain.reset()
            Placement.reset()
            State.placement.stage = "done"
            Bridge.register_event_handlers()
            queue, now, said, objects = {}, 0, {}, {}
            _G.Wait = {
                time = function(fn, secs)
                    table.insert(queue, { t = now + (secs or 0), fn = fn })
                    return #queue
                end,
                frames = function(fn)
                    table.insert(queue, { t = now, fn = fn })
                end,
                condition = function(fn, cond)
                    local function poll()
                        if cond() then
                            fn()
                        else
                            table.insert(queue, { t = now + 0.1, fn = poll })
                        end
                    end
                    poll()
                end,
                stop = function() end,
            }
            _G.printToAll = function(m)
                said[#said + 1] = tostring(m)
            end
            _G.broadcastToAll = _G.printToAll
            _G.getObjectFromGUID = function(g)
                return objects[g]
            end
            _G.Pointer = nil
            State._on_pending_decision = function(d)
                if os.getenv("LESSON_DEBUG") then
                    local c = d and d.context or {}
                    print(
                        string.format(
                            "%7.2f RAISED %s@%s r%s %s",
                            now,
                            tostring(d and d.type),
                            tostring(d and d.player_key),
                            tostring(State.round),
                            tostring(c.window_type or c.reason or "")
                        )
                    )
                end
                pcall(UI_Decision.show, d)
                if Lesson.on then
                    pcall(Lesson.notify, "decision_set", d)
                end
            end
            Lesson._teardown()
            Lesson._reset_run()
        end)

        after_each(function()
            _G.Bot = nil
            Lesson._teardown()
            State._on_pending_decision = nil
            _tts_mock.restore()
        end)

        ---The board chapter 3 ends on.
        local function board()
            State.hot_seat = true
            State.bot_players = { player2 = true }
            State.players.player1.color = "Red"
            State.players.player2.color = "Blue"
            State.initiative = "player2"
            State.round = 2
            State.current_phase = "action"
            -- The board chapter 3 ends on (lua/lessons/ch3_activation.lua's
            -- spots from the round-1 walks of drive_setup.lua).
            unit("sig", "player1", "Sigrith Andravos", -5.035, -1.23, 15)
            unit("aur", "player2", "Auric Evenhand", -3.26, -1.23, 15)
            unit("kni", "player1", "Knight of Astaris", -7.48, -9.11)
            unit("mau", "player2", "Cabra Mauler", 7.48, 9.11)
            EffectRegistry.equip_attachment("kni", "Great Shield")
            Legacies.register("player1", "Andravon's Protection")
            Legacies.register("player1", "Divine Retribution")
            State.players.player1.seeker_card = "Sigrith Andravos"
            State.players.player2.seeker_card = "Auric Evenhand"
            State.units.sig.exhausted = true
            State.units.aur.exhausted = true
            -- Red's hand after chapter 3 (DECK_TOPS: the opening 7 less the
            -- Knight, the Great Shield and the bid card, plus round 2's draws).
            State.players.player1.hand = {
                "Healing Light",
                "Ward of Valcaris",
                "Citadel Crossbowman",
                "Rites of Might",
                "Healing Light",
                "Shield of Andravos",
            }
            State.players.player1.deck = { "Valcarist Priest", "Answer the Call", "Knight of Astaris" }
            State.players.player2.deck = { "Barter", "Call to Arms", "Barter" }
            for _ = 1, 8 do -- 30-card decks: no deck-out draw at the end of round 3
                table.insert(State.players.player1.deck, "Rites of Might")
                table.insert(State.players.player2.deck, "Barter")
            end
            State.players.player2.hand = { "Horned Helmet", "Rebounding Throw", "Call to Arms", "Primal Totem" }
            for _ = 1, 20 do -- long decks: no deck-out at a round's end
                table.insert(State.players.player1.deck, "Rites of Might")
                table.insert(State.players.player2.deck, "Barter")
            end
            State.players.player1.echo = 13
            State.players.player2.echo = 10
            State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
            -- chapter 1's husks (HUSK_PLAN), the zones, a relic display and deck
            State.deployment_zone = { player1 = Lesson.ZONES.player1, player2 = Lesson.ZONES.player2 }
            for i, h in ipairs(Lesson.HUSK_PLAN) do
                local g = "husk_" .. i
                objects[g] = piece(g, "Husk", { h.at[1], 1, h.at[2] })
                State.husks["h" .. i] = { guid = g, position = { h.at[1], 1, h.at[2] }, active = true }
            end
            State.relic_display = { "Boots of Celerity", "Guardian's Aegis", "Helm of Wrath" }
            State.relic_deck = { "Reaper's Edge", "Everlasting Heart", "Fang of the Damned" }
        end

        ---Cards and models the drivers carry: hand cards found through
        ---Bot.find_card_object (H.card_obj), the Priest's tray model through
        ---Bridge.idle_standee_for (H.tray_model).
        local function props()
            local cards = {}
            for _, name in ipairs({ "Healing Light", Lesson.CH6_UNIT, Lesson.CH6_BID }) do
                local g = "card_" .. name:gsub("%W", "")
                local c = piece(g, name, { -5, 1.5, -20 })
                c.type, c.tag = "Card", "Card"
                objects[g] = c
                cards[name] = c
            end
            _G.Bot = {
                find_card_object = function(pk, name)
                    if pk == "player1" then
                        return cards[name]
                    end
                    return nil
                end,
            }
            local model = piece("priest_model", Lesson.CH6_UNIT, { -20, 1, -20 })
            objects.priest_model = model
            local was = Bridge.idle_standee_for
            Bridge.idle_standee_for = function(name, pk)
                if name == Lesson.CH6_UNIT and pk == "player1" and not Lesson.H.unit_down("player1", name) then
                    return "priest_model"
                end
                return nil
            end
            return cards, model, function()
                Bridge.idle_standee_for = was
            end
        end

        ---Run the lesson from chapter 4 to its end; Skip every taught step.
        local function play(target)
            Lesson.on = true
            Lesson._run = (Lesson._run or 0) + 1
            Lesson.mode = "ff"
            Lesson.target = target
            Lesson.unplanned_log = {}
            Lesson._swift_prompts_off()
            Phases.start_action_phase()
            Lesson._begin_chapter(4)
            local trail = {}
            local last = nil
            for _ = 1, 12000 do
                now = now + 0.25
                Lesson._tick(0.25)
                run_due()
                local cur = Lesson._cur
                if cur and cur.step.id ~= last then
                    last = cur.step.id
                    trail[#trail + 1] = tostring(Lesson.chapter) .. ":" .. last
                end
                if Lesson.mode == "teach" and cur and not cur.held and cur ~= trail.skipped then
                    trail.skipped = cur
                    Lesson.skip()
                elseif Lesson.mode == "teach" and cur and cur == trail.skipped and (cur.elapsed or 0) > 6 then
                    trail.skipped = nil -- a driver the engine set aside: again
                end
                if Lesson.mode == "end" or Lesson.mode == "failed" then
                    break
                end
            end
            return trail
        end

        local function check_end(trail, cards, model)
            local where = table.concat(trail, " ") .. " | said: " .. table.concat(said, " / ")
            if os.getenv("LESSON_DEBUG") then
                print(where)
            end
            assert.are.equal("end", Lesson.mode, where)
            assert.are.same({}, Lesson.unplanned_log, where)
            assert.are.equal("final", Lesson._offer_kind, where)
            local H = Lesson.H
            local pri = H.priest()
            assert.is_not_nil(pri, where)
            -- the board of chapter 5, unchanged by round 4 (every unit ended at once)
            assert.are.equal(18, State.units.sig.health, where)
            assert.are.equal(6, State.units.aur.health, where)
            assert.are.equal(12, State.units.kni.health, where)
            assert.are.equal(2, State.units.mau.health, where)
            -- the Priest was placed from its tray model, walked to the husk, claimed
            assert.are.equal("priest_model", State.units[pri].guid, where)
            assert.is_true(H.ch6_has_relic(), where)
            assert.is_nil(State.husks.h2, "the claimed husk is gone: " .. where)
            assert.are.equal(10, State.players.player1.mastery, where)
            assert.are.equal(0, State.players.player2.mastery, where)
            -- the bid: Red holds the initiative, Answer the Call banished
            assert.are.equal("player1", State.initiative, where)
            local in_hand = false
            for _, c in ipairs(State.players.player1.hand) do
                in_hand = in_hand or c == Lesson.CH6_BID
            end
            assert.is_false(in_hand, "the bid card left the hand")
            -- echo: Red 14 + 8 - 4 (the Priest) = 18, Blue 16 + 8 = 24; then
            -- round 5 has begun (+ECHO_FORMULA(5) each)
            assert.are.equal(5, State.round, where)
            local r5 = Config.ECHO_FORMULA(5)
            assert.are.equal(18 + r5, State.players.player1.echo, where)
            assert.are.equal(24 + r5, State.players.player2.echo, where)
            -- chapter 7 holds Blue's round-5 bid until the human chooses
            assert.is_not_nil(H.pending("initiative_bid_challenger", "player2"), where)
            assert.is_true(Lesson.bot_must_wait())
            -- the cards were dragged: the Priest's card and model through the drop handler
            assert.are_not.equal(-20, cards[Lesson.CH6_UNIT].pos.z, "the Priest's card was dragged")
            assert.are_not.equal(-20, model.pos.z, "the model was dragged")
            assert.is_nil(where:find("staged by name", 1, true), where)
            -- the walks were taken once each and judged right first time
            assert.is_nil(where:find("Not quite", 1, true), where)
            assert.is_nil(where:find("insufficient AP", 1, true), where)
            return where
        end

        it("chapters 4-5 fast-forwarded, 6 and 7 taught (every step Skipped): the end state", function()
            board()
            local cards, model, undo = props()
            local trail = play(6)
            undo()
            local where = check_end(trail, cards, model)
            -- chapter 6 and 7 were taught (every step entered)
            for _, id in ipairs({
                "6:round_over",
                "6:bid_card",
                "6:stage_priest",
                "6:priest_down",
                "6:activate_priest",
                "6:walk1",
                "6:walk2",
                "6:claim",
                "6:relic_pick",
                "6:mastery",
                "7:hint",
                "7:reactions",
                "7:info",
            }) do
                assert.is_truthy(where:find(id, 1, true), id .. " entered: " .. where)
            end
            -- and Keep playing hands the table to the bot
            onLessonOffer2(nil)
            assert.is_false(Lesson.on)
            assert.is_false(Lesson.bot_must_wait())
        end)

        it("chapter 6 fast-forwarded too (chapter 7 taught): the same end state", function()
            board()
            local cards, model, undo = props()
            local trail = play(7)
            undo()
            check_end(trail, cards, model)
        end)
    end)
end)
