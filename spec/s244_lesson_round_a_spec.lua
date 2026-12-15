-- S244 round A (the coordinator's live findings, 2026-12-14): the runner
-- never ends a chapter, nor lets a skip_if step over a prompt the human still
-- owes; an unscripted prompt is said and gets the engine's safe answer; the
-- lesson's buttons take clicks from the lesson's seat only; contact spots sit
-- beside the target as the seat sees it; the HUD click tag; the fast-forward's
-- panel; the scripted game's cards and geometry.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.card_id_map")
pcall(require, "lua.card_id_map_overrides")
require("lua.state")
require("lua.events")
require("lua.lesson")
require("lua.lessons.ch0_table")
require("lua.lessons.drive_setup")
require("lua.lessons.ch1_setup")
require("lua.lessons.ch2_deploy")
require("lua.lessons.ch3_activation")

describe("S244 Lesson round A", function()
    local waits, said, attrs, saved, ptr

    local function step_waits()
        local due = waits
        waits = {}
        for _, w in ipairs(due) do
            w.fn()
        end
        return #due
    end

    local function raise(type_name, pk, extra)
        local d = { type = type_name, player_key = pk or "player1", callback = function() end, context = {} }
        for k, v in pairs(extra or {}) do
            d[k] = v
        end
        State.set_pending_decision(d)
        return d
    end

    local function teach_chapter(index, steps, extra)
        local ch = { index = index, title = "Test", written = true, steps = steps }
        for k, v in pairs(extra or {}) do
            ch[k] = v
        end
        Lesson.define_chapter(ch)
        Lesson.on = true
        Lesson._run = (Lesson._run or 0) + 1
        Lesson.mode = "teach"
        Lesson.target = index
        Lesson._begin_chapter(index)
    end

    local function said_has(pat)
        for _, m in ipairs(said) do
            if m:find(pat, 1, true) then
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
        saved = { chapters = {}, hook = State._on_pending_decision, bot = rawget(_G, "Bot") }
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
        Lesson._teardown()
        Lesson._reset_run()
        Lesson._offer = nil
        Lesson._locked = {}
    end)

    after_each(function()
        Lesson._teardown()
        Lesson.CHAPTERS = {}
        for k, v in pairs(saved.chapters) do
            Lesson.CHAPTERS[k] = v
        end
        State._on_pending_decision = saved.hook
        _G.Bot = saved.bot
        _G.Pointer = nil
        _tts_mock.restore()
    end)

    -- =====================================================================
    describe("a chapter never ends on a prompt the human still owes", function()
        it("waits while an unexpected human prompt is pending, ends once it is answered", function()
            local done_called = false
            local real_done = Lesson._chapter_done
            Lesson._chapter_done = function()
                done_called = true
            end
            local d = raise("relic_claim", "player1")
            teach_chapter(90, {
                {
                    id = "only",
                    title = "Only",
                    caption = "Only.",
                    expect = {
                        check = function()
                            return true
                        end,
                    },
                    do_it = function() end,
                    claims = { "relic_claim" },
                },
            })
            assert.is_false(done_called, "the step is done but the human owes an answer")
            State.pending_decision = nil
            assert.are.equal(d.type, "relic_claim")
            for _ = 1, 3 do
                step_waits()
            end
            assert.is_true(done_called, "answered: the chapter ends")
            Lesson._chapter_done = real_done
        end)

        it("ends at once on a prompt the next chapter expects, or on the opponent's", function()
            local done_called = 0
            local real_done = Lesson._chapter_done
            Lesson._chapter_done = function()
                done_called = done_called + 1
            end
            Lesson.define_chapter({ index = 92, written = true, expects = { "mulligan" }, steps = {} })
            raise("mulligan", "player1")
            assert.is_true(Lesson.settled_for_end(91))
            raise("action_select_unit", "player2")
            assert.is_true(Lesson.settled_for_end(91))
            raise("swift_reaction", "player1")
            assert.is_true(Lesson.settled_for_end(91), "an incidental (scripted) answer is coming")
            raise("andravons_protection", "player1")
            assert.is_true(Lesson.settled_for_end(91), "andravons has a scripted decline")
            raise("relic_claim", "player1")
            assert.is_false(Lesson.settled_for_end(91), "nothing answers this one")
            Lesson._chapter_done = real_done
        end)
    end)

    describe("skip_if never steps over a prompt the human still owes", function()
        it("holds the step, and skips it once the prompt is gone", function()
            local d = raise("relic_claim", "player1")
            teach_chapter(93, {
                {
                    id = "skippable",
                    title = "Skippable",
                    caption = "Skip me.",
                    skip_if = function()
                        return true
                    end,
                    expect = {
                        check = function()
                            return false
                        end,
                    },
                    do_it = function() end,
                },
                {
                    id = "next",
                    title = "Next",
                    caption = "Next.",
                    expect = {
                        check = function()
                            return false
                        end,
                    },
                    do_it = function() end,
                },
            })
            assert.are.equal("skippable", Lesson._cur.step.id)
            assert.is_true(Lesson._cur.held)
            Lesson._tick(0.5)
            assert.are.equal("skippable", Lesson._cur.step.id, "still owed: still held")
            assert.are.equal(d, State.pending_decision)
            State.pending_decision = nil
            Lesson._tick(0.5)
            assert.are.equal("next", Lesson._cur.step.id)
        end)

        it("skips at once when a later step of the chapter claims the pending prompt", function()
            raise("andravons_protection", "player1", { context = {} })
            Lesson.INCIDENTAL_SAVED = Lesson.INCIDENTAL.andravons_protection
            Lesson.INCIDENTAL.andravons_protection = nil
            teach_chapter(94, {
                {
                    id = "skippable",
                    title = "Skippable",
                    caption = "Skip me.",
                    skip_if = function()
                        return true
                    end,
                    expect = {
                        check = function()
                            return false
                        end,
                    },
                    do_it = function() end,
                },
                {
                    id = "protect",
                    title = "Protect",
                    caption = "Decline.",
                    expect = { decision = "andravons_protection", seat = "player1" },
                    do_it = function() end,
                },
            })
            Lesson.INCIDENTAL.andravons_protection = Lesson.INCIDENTAL_SAVED
            Lesson.INCIDENTAL_SAVED = nil
            assert.are.equal("protect", Lesson._cur.step.id)
        end)
    end)

    describe("a seat-bound claim", function()
        it('"type@seat" claims that seat\'s prompt only', function()
            local cur = { step = { claims = { "mulligan@player1" } } }
            assert.is_true(Lesson._claims(cur, { type = "mulligan", player_key = "player1" }))
            assert.is_false(Lesson._claims(cur, { type = "mulligan", player_key = "player2" }))
            assert.is_false(Lesson._claims(cur, { type = "setup_bid", player_key = "player1" }))
            local roll = { type = "die_roll", player_key = "player2", context = { roll_for = "player1" } }
            assert.is_true(
                Lesson._claims({ step = { claims = { "die_roll@player1" } } }, roll),
                "a roll is its roller's"
            )
        end)
    end)

    describe("Skip before the step's moment", function()
        it("waits for the step's `when`, then performs it once", function()
            local ready, did = false, 0
            teach_chapter(89, {
                {
                    id = "later",
                    title = "Later",
                    caption = "Later.",
                    when = function()
                        return ready
                    end,
                    expect = {
                        check = function()
                            return did > 0
                        end,
                    },
                    do_it = function()
                        did = did + 1
                    end,
                },
                {
                    id = "next",
                    title = "Next",
                    caption = "Next.",
                    expect = {
                        check = function()
                            return false
                        end,
                    },
                    do_it = function() end,
                },
            })
            Lesson.skip()
            assert.are.equal(0, did, "not before its prompt is up")
            Lesson._tick(0.5)
            assert.are.equal(0, did)
            ready = true
            Lesson._tick(0.5)
            assert.are.equal(1, did)
            assert.are.equal("next", Lesson._cur.step.id)
        end)
    end)

    describe("an unscripted prompt", function()
        it("is said and gets the engine's safe answer after the pace (teach)", function()
            local resolved = nil
            _G.Bot = {
                choose = function(d)
                    return d.type == "relic_claim" and "decline" or nil
                end,
                _resolve = function(v)
                    resolved = v
                    State.pending_decision = nil
                end,
            }
            teach_chapter(95, {
                {
                    id = "wait",
                    title = "Wait",
                    caption = "Wait.",
                    expect = {
                        check = function()
                            return false
                        end,
                    },
                    do_it = function() end,
                },
            })
            local d = raise("relic_claim", "player1")
            Lesson.notify("decision_set", d)
            assert.is_nil(resolved, "not before the pace")
            step_waits()
            assert.are.equal("decline", resolved)
            assert.is_true(said_has("[Lesson] unplanned prompt: relic_claim"))
        end)

        it("a claimed prompt is never answered by the safe answer", function()
            local resolved = nil
            _G.Bot = {
                choose = function()
                    return "x"
                end,
                _resolve = function(v)
                    resolved = v
                end,
            }
            teach_chapter(96, {
                {
                    id = "mine",
                    title = "Mine",
                    caption = "Mine.",
                    expect = { decision = "relic_claim", seat = "player1" },
                    do_it = function() end,
                },
            })
            local d = raise("relic_claim", "player1")
            Lesson.notify("decision_set", d)
            step_waits()
            step_waits()
            assert.is_nil(resolved)
            assert.is_false(said_has("unplanned"))
        end)
    end)

    -- =====================================================================
    describe("the lesson's buttons take the lesson seat's clicks only", function()
        local function player(colour)
            return { color = colour }
        end

        it("Lesson.click_ok: the human's colour and a scripted call pass, any other colour is refused", function()
            assert.is_true(Lesson.click_ok(player("Red")))
            assert.is_true(Lesson.click_ok(nil))
            assert.is_true(Lesson.click_ok("Red"))
            assert.is_false(Lesson.click_ok(player("Blue")))
            assert.is_false(Lesson.click_ok(player("White")))
            assert.is_false(Lesson.click_ok("Grey"))
            State.players.player1.color = "Blue"
            assert.is_true(Lesson.click_ok(player("Blue")), "the lesson seat's colour, whatever it is")
            assert.is_false(Lesson.click_ok(player("Red")))
        end)

        it("every lesson global refuses a foreign click and acts on the human's", function()
            local hits = {}
            local real = {}
            for _, k in ipairs({ "on_skip", "on_replay", "on_voice", "on_fold", "stop", "on_offer", "on_chapter" }) do
                real[k] = Lesson[k]
                Lesson[k] = function()
                    hits[k] = (hits[k] or 0) + 1
                end
            end
            local globals = {
                { "onLessonSkip", "on_skip" },
                { "onLessonReplay", "on_replay" },
                { "onLessonVoice", "on_voice" },
                { "onLessonFold", "on_fold" },
                { "onLessonExit", "stop" },
                { "onLessonOffer1", "on_offer" },
                { "onLessonOffer2", "on_offer" },
            }
            for k = 0, Lesson.LAST_CHAPTER do
                table.insert(globals, { "onLessonCh" .. k, "on_chapter" })
            end
            for _, g in ipairs(globals) do
                hits = {}
                _G[g[1]](player("Blue"))
                assert.is_nil(hits[g[2]], g[1] .. " took a click from Blue")
                _G[g[1]](player("Red"))
                assert.are.equal(1, hits[g[2]], g[1] .. " refused the human's click")
                _G[g[1]](nil)
                assert.are.equal(2, hits[g[2]], g[1] .. " refused a scripted call")
            end
            for k, f in pairs(real) do
                Lesson[k] = f
            end
        end)
    end)

    -- =====================================================================
    describe("contact spots", function()
        before_each(function()
            State.units = {
                s = { owner = "player1", position = { x = -5, y = 1, z = -5 } },
                a = { owner = "player2", position = { x = -2.5, y = 1, z = -1.5 } },
            }
            _G.Movement = nil
        end)

        it("a side spot is beside the target at the same depth as the seat sees it (yaw 0)", function()
            local left = Lesson.H.contact_spot("s", "a", 0.2, "left")
            local right = Lesson.H.contact_spot("s", "a", 0.2, "right")
            assert.are.equal(-1.5, left[2], "same depth (z) as the target")
            assert.are.equal(-1.5, right[2])
            assert.is_true(left[1] < -2.5 and right[1] > -2.5)
            assert.is_true(math.abs(-2.5 - left[1] - 2.5) < 1e-9, "base contact: r + r + 0.2")
            local near = Lesson.H.contact_spot("s", "a", 0.2, "side")
            assert.are.same(left, near, "the side nearer the mover")
        end)

        it("the seat's yaw turns the side (the human at the far edge)", function()
            local real = Lesson.H.seat_yaw
            Lesson.H.seat_yaw = function()
                return 180
            end
            local right = Lesson.H.contact_spot("s", "a", 0.2, "right")
            assert.is_true(math.abs(right[2] - -1.5) < 1e-9)
            assert.is_true(right[1] < -2.5, "seen from the far edge, right is -x")
            Lesson.H.seat_yaw = real
        end)

        it("chapter 3's Auric spot leaves Sigrith a straight walk into side contact, out of reach before it", function()
            State.players.player1.seeker_card = "Sigrith Andravos"
            State.players.player2.seeker_card = "Auric Evenhand"
            State.units = {
                s = { owner = "player1", card_name = "Sigrith Andravos", position = { x = -5, y = 1, z = -4.3 } },
                a = { owner = "player2", card_name = "Auric Evenhand", position = { x = 5.1, y = 1, z = 4.4 } },
            }
            local at = Lesson.H.ch3_auric_spot()
            local a0 = Lesson.H.xz("a")
            assert.is_true(Lesson.H.dist(a0, at) <= 2 * 4.99, "two walks of Auric reach it")
            State.units.a.position = { x = at[1], y = 1, z = at[2] }
            local gap = Lesson.H.rim_gap("s", "a")
            assert.is_true(gap > 1 + 1e-6, "out of the 1-inch reach: no attack, no engagement")
            local spot = Lesson.H.contact_spot("s", "a", 0.2, "side")
            local s0 = Lesson.H.xz("s")
            assert.is_true(Lesson.H.dist(s0, spot) <= 4.99, "Sigrith's one move reaches it")
            assert.is_true(math.abs(spot[2] - at[2]) < 1e-9, "beside Auric, not in front")
        end)
    end)

    -- =====================================================================
    describe("the HUD pointer (gold button + arrow; v1's CLICK tag is gone)", function()
        it("a HUD point turns the button gold and shows its arrow; the next step gives its look back", function()
            local declared = {
                ["enginePromptBtn1.colors"] = "#111111|#222222|#333333|#11111188",
                ["enginePromptBtn1.textColor"] = "#EEEEEE",
            }
            _G.UI.getAttribute = function(id, attr)
                return declared[id .. "." .. attr]
            end
            teach_chapter(97, {
                {
                    id = "press",
                    title = "Press",
                    caption = "Press.",
                    point = { kind = "hud", id = "enginePromptBtn1" },
                    expect = { dwell = 1 },
                    do_it = function() end,
                },
                {
                    id = "after",
                    title = "After",
                    caption = "After.",
                    expect = {
                        check = function()
                            return false
                        end,
                    },
                    do_it = function() end,
                },
            })
            assert.are.equal(Lesson.HUD_BTN_GOLD[1], attrs["enginePromptBtn1.colors"])
            assert.are.equal("true", attrs["enginePromptBtn1ArrowHost.active"])
            assert.are.equal(Lesson.HUD_ARROW_AT.top[1], attrs["enginePromptBtn1Arrow.offsetXY"])
            for k in pairs(attrs) do
                assert.is_nil(k:find("ClickTag", 1, true), k)
                assert.are_not.equal("enginePrompt.outline", k, "no panel outline blink")
            end
            Lesson._tick(0.5) -- the arrow bobs; the colour holds on odd phases
            assert.are.equal(Lesson.HUD_ARROW_AT.top[2], attrs["enginePromptBtn1Arrow.offsetXY"])
            assert.are.equal(Lesson.HUD_BTN_GOLD[1], attrs["enginePromptBtn1.colors"])
            Lesson._tick(0.6)
            assert.are.equal("after", Lesson._cur.step.id)
            assert.are.equal("false", attrs["enginePromptBtn1ArrowHost.active"])
            assert.are.equal(declared["enginePromptBtn1.colors"], attrs["enginePromptBtn1.colors"])
            assert.are.equal("#EEEEEE", attrs["enginePromptBtn1.textColor"])
        end)

        it("maps every engine button to its panel", function()
            assert.are.equal("enginePrompt", Lesson.hud_panel_of("enginePromptBtn2"))
            assert.are.equal("engineSkills", Lesson.hud_panel_of("engineSkillsToggle"))
            assert.are.equal("engineSpellPick", Lesson.hud_panel_of("engineSpellPickSlot1"))
            assert.are.equal("engineSwiftReaction", Lesson.hud_panel_of("engineSwiftReactionBtn"))
            assert.is_nil(Lesson.hud_panel_of("somethingElse"))
        end)
    end)

    -- =====================================================================
    describe("the fast-forward's panel", function()
        it("says Preparing, names the TARGET chapter, hides the input picture", function()
            Lesson.define_chapter({
                index = 98,
                written = false,
                steps = {
                    {
                        id = "drive",
                        title = "A driver",
                        caption = "Drive.",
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
            Lesson.mode = "ff"
            Lesson.target = 3
            Lesson._begin_chapter(98)
            assert.are.equal("Preparing the table...", attrs["engineLessonStep1.text"])
            assert.are.equal("", attrs["engineLessonStep2.text"], "one row only")
            assert.are.equal("3: " .. Lesson.CHAPTER_TITLES[3], attrs["engineLessonChapterTitle.text"])
            assert.are.equal("false", attrs["engineLessonInput.active"])
            assert.are.equal("Preparing the table", attrs["engineLessonCaptionTitle.text"])
        end)
    end)

    -- =====================================================================
    describe("the scripted game", function()
        local decks = dofile("scripts/bot_match/seeker_decks.lua")
        local function names_of(key)
            local out = {}
            for _, id in ipairs(decks[key].card_ids) do
                local n = CARD_ID_MAP[id]
                out[n] = (out[n] or 0) + 1
            end
            return out
        end

        it("every stacked card is in its seeker's deck box, with enough copies", function()
            for pk, key in pairs({ player1 = "sigrith", player2 = "auric" }) do
                local have = names_of(key)
                local need = {}
                for _, n in ipairs(Lesson.DECK_TOPS[pk]) do
                    need[n] = (need[n] or 0) + 1
                end
                for n, k in pairs(need) do
                    assert.is_true((have[n] or 0) >= k, pk .. " needs " .. k .. " x " .. n)
                end
            end
        end)

        it("the cards the chapters rely on are in the opening hands, and they do what the captions say", function()
            local function in_hand(pk, name)
                for i = 1, 7 do
                    if Lesson.DECK_TOPS[pk][i] == name then
                        return true
                    end
                end
                return false
            end
            local C = Lesson.CARDS
            assert.is_true(in_hand("player1", C.red_bid))
            assert.is_true(in_hand("player1", C.red_unit))
            assert.is_true(in_hand("player1", C.red_item))
            assert.is_true(in_hand("player2", C.blue_bid))
            assert.is_true(in_hand("player2", C.blue_unit))
            -- the bid: Red's printed cost beats Blue's (caption: 2 against 1)
            assert.are.equal(2, CARD_DB[C.red_bid].echo_cost)
            assert.are.equal(1, CARD_DB[C.blue_bid].echo_cost)
            -- echo: Andravon 25 pays Sigrith 10 + Knight 5 + Great Shield 1;
            -- Will of the Forge 20 pays Auric 10 + Mauler 4
            assert.are.equal(25, CARD_DB["Andravon"].echo_cost)
            assert.is_true(
                CARD_DB["Sigrith Andravos"].echo_cost + CARD_DB[C.red_unit].echo_cost + CARD_DB[C.red_item].echo_cost
                    <= 25
            )
            assert.are.equal(5, CARD_DB[C.red_unit].echo_cost, "the caption says cost 5")
            assert.are.equal(1, CARD_DB[C.red_item].echo_cost, "the caption says cost 1")
            assert.is_true(CARD_DB["Auric Evenhand"].echo_cost + CARD_DB[C.blue_unit].echo_cost <= 20)
            assert.are.equal("attachment", CARD_DB[C.red_item].card_type)
            assert.are.equal(0, CARD_DB[C.red_unit].stats.range, "melee: it can charge in chapter 4")
            assert.are.equal(0, CARD_DB[C.blue_unit].stats.range)
            -- no swift in Blue's hand: the bot seat would answer a swift window silently
            for _, n in ipairs(Lesson.DECK_TOPS.player2) do
                assert.are_not.equal("swift", CARD_DB[n].card_type, n)
            end
        end)

        it("the opening shuffle stacks the logical deck: the chapters' cards on top, nothing lost", function()
            local deck = {}
            for _, id in ipairs(decks.sigrith.card_ids) do
                local n = CARD_ID_MAP[id]
                if CARD_DB[n] and CARD_DB[n].card_type ~= "seeker" and CARD_DB[n].card_type ~= "legacy" then
                    table.insert(deck, n)
                end
            end
            local before = #deck
            State.players.player1.deck = deck
            assert.is_true(Lesson.on_opening_shuffle("player1"))
            for i, n in ipairs(Lesson.DECK_TOPS.player1) do
                assert.are.equal(n, State.players.player1.deck[i], "card " .. i)
            end
            assert.are.equal(before, #State.players.player1.deck)
        end)

        it("husks: legal spacing, clear of every corner, off the corner-to-corner lane", function()
            local plan = Lesson.HUSK_PLAN
            assert.are.equal(4, #plan)
            assert.are.equal("player2", plan[1].seat, "Blue lost the terrain roll: it places the first husk")
            for i, a in ipairs(plan) do
                for j, b in ipairs(plan) do
                    if i < j then
                        assert.is_true(Lesson.H.dist(a.at, b.at) >= 12, "husks " .. i .. " and " .. j)
                    end
                end
                for _, c in ipairs(Config.DEPLOYMENT_CORNERS) do
                    assert.is_true(Lesson.H.dist(a.at, { c[1], c[3] }) > Config.DEPLOYMENT_ZONE_RADIUS + 2)
                end
                assert.is_true(math.abs(a.at[1] - a.at[2]) / math.sqrt(2) >= 6, "off the lane")
            end
        end)

        it("deploy points fit in the zone with both bases, apart", function()
            local function at(deg)
                local c = Config.DEPLOYMENT_CORNERS[4]
                local len = math.sqrt(c[1] * c[1] + c[3] * c[3])
                local ux, uz = -c[1] / len, -c[3] / len
                local a = math.rad(deg)
                local d = Config.DEPLOYMENT_ZONE_RADIUS - 1.15 - 0.05
                return {
                    c[1] + (ux * math.cos(a) - uz * math.sin(a)) * d,
                    c[3] + (ux * math.sin(a) + uz * math.cos(a)) * d,
                }
            end
            local s, k = at(Lesson.DEPLOY_ANGLE.seeker), at(Lesson.DEPLOY_ANGLE.unit)
            for _, p in ipairs({ s, k }) do
                assert.is_true(p[1] - 1.15 >= Config.BATTLEFIELD_BOUNDS.min_x, "on the mat (x)")
                assert.is_true(p[2] - 1.15 >= Config.BATTLEFIELD_BOUNDS.min_z, "on the mat (z)")
            end
            assert.is_true(Lesson.H.dist(s, k) >= 2.3 + 0.2, "the two bases do not touch")
            assert.is_true(k[1] > s[1], "the second unit stands to the seeker's right (Red's view)")
        end)
    end)
end)
