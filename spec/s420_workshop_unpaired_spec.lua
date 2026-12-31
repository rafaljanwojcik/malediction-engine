-- S420 (owner's decisions, 2026-12-30): the Deck Workshop without the connector, and one correction to S419.
--   C. A Malediction Stats list that IS its Seeker's Male Lab pick plays with our notes on those cards: the style key
--      "malelab", on the Decks screen's Hard half and in the Workshop alike (DecksUI.counter_style, the one rule); a
--      Stats list that is not the pick keeps "mstats".
--   Q. The menu's Deck Workshop card, not paired: a small question first (Pair with Claude / Continue without).
--   U. The Workshop unpaired: everything the mod computes works; the agent's parts say what they need; one pairing
--      button ("Pair with Claude for AI analysis"); the test game is against the scripted Normal bot.
--   P. Pairing from inside the Workshop: paired, the deck is kept and waits for the paired Analyse; cancelled, the
--      unpaired Workshop comes back as it was.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.card_id_map_overrides")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")
require("lua.data.card_spawn_db")
require("lua.data.deck_lists")
require("lua.data.workshop_data")
require("lua.deck_build")
require("lua.workshop_build")
require("lua.workshop_analysis")
require("lua.workshop_counter")
require("lua.workshop_play")
require("lua.loading")
require("lua.decks_ui")
require("lua.analyser_ui")
require("lua.agent_view")
require("lua.agent_link")

local A = AnalyserUI
local D = DecksUI
local P = WorkshopPlay
local AL = AgentLink

local s416_deck_changed = A._deck_changed

local writes, calls, sent
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = rawget(tbl, key) })
    rawset(tbl, key, fn)
end

local function record()
    writes = {}
    -- (a repaint writes only what changed: forget what was painted, so every attribute read here was written now)
    DecksUI._forget()
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

local function tag_of(xml, kind, id)
    return xml:match("<" .. kind .. ' id="' .. id .. '"[^>]*>')
end

local function import_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return { seeker_name = DECK_LISTS[key].seeker, seeker_key = key, cards = DeckBuild.copy_cards(cards), faces = {} }
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    calls = { bot = {}, starts = 0, chat = {}, styles = {} }
    sent = {}
    stub(_G, "printToAll", function(msg)
        calls.chat[#calls.chat + 1] = tostring(msg)
    end)
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    A._deck_changed = function()
        s416_deck_changed()
        A.analyse(nil)
    end
    AL.reset()
    AL._parked = {}
    record()
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    D.reset()
    A.close(true)
    A.reset()
    P.last = nil
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed
    A.close(true)
    A.reset()
    D.reset()
    AL.close_panel()
    AL.reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    _tts_mock.restore()
end)

-- =================================================================
-- C. the correction to S419
-- =================================================================

describe("S420 C: a Stats list that is the Male Lab pick plays malelab", function()
    it("C1. the one rule: the pick -> malelab, another Stats list -> mstats (ready-made and built)", function()
        assert.are.equal("malelab", D.counter_style({ kind = "community", pick = true }))
        assert.are.equal("mstats", D.counter_style({ kind = "community", pick = false }))
        assert.are.equal("mstats", D.counter_style({ kind = "community" }))
        assert.are.equal(
            "malelab",
            D.counter_style({ kind = "custom", built = true, base = { kind = "community", pick = true } })
        )
        assert.are.equal("mstats", D.counter_style({ kind = "custom", built = true, base = { kind = "community" } }))
    end)

    it("C2. the Decks screen's Hard half: Thundersteps' Stats list is its pick -> malelab sent", function()
        stub(Setup, "confirm_decks", function()
            return true
        end)
        stub(_G, "AgentLink", {
            on_hard_style_ready = function(style, seeker, deck)
                sent[#sent + 1] = { style = style, seeker = seeker, deck = deck }
                return true
            end,
        })
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        D.open({ red = "sigrith", blue = "thundersteps" })
        local s = D.sides.blue
        assert.are.same({ "community", "strategist", "malelab" }, { s.choice, s.play, s.style })
        onConfirmDecks()
        local cv = DeckBuild.lists_for("thundersteps").community[1]
        assert.are.same(
            { style = "malelab", seeker = "thundersteps", deck = { kind = "community", name = cv.name } },
            sent[1]
        )
    end)

    it("C3. the Decks screen's Hard half: a Stats list that is not the pick keeps mstats", function()
        stub(Setup, "confirm_decks", function()
            return true
        end)
        stub(_G, "AgentLink", {
            on_hard_style_ready = function(style, seeker, deck)
                sent[#sent + 1] = { style = style, seeker = seeker, deck = deck }
                return true
            end,
        })
        -- one card of the pick changed: the Stats list is no longer the pick (restored below)
        local m = DECK_LISTS.griza.malelab[1]
        local name = next(m.cards)
        local was = m.cards[name]
        m.cards[name] = (was == 1) and 2 or (was - 1)
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        local ok, err = pcall(function()
            D.open({ red = "sigrith", blue = "griza" })
            assert.is_true(D.click_icon("blue", 2, "Red"))
            assert.are.equal("mstats", D.sides.blue.style)
            onConfirmDecks()
        end)
        m.cards[name] = was
        assert(ok, err)
        assert.are.equal("mstats", sent[1].style)
    end)

    it("C4. the Workshop: its Stats list counter that is the pick -> malelab; another -> mstats", function()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        -- every Thundersteps Stats list the column can show, by A._is_pick
        local s = A._new_side("thundersteps", "community")
        local pick_seen, other_seen = false, false
        for _, v in ipairs(s.lists.community) do
            s.candidate = { seeker = "thundersteps", kind = "community", name = v.name }
            A.sides.counter = s
            local c = A.counter_for_play()
            local want = A._is_pick(s, "community") and "malelab" or "mstats"
            assert.are.equal(want, D.counter_style(c), v.name)
            pick_seen = pick_seen or want == "malelab"
            other_seen = other_seen or want == "mstats"
        end
        assert.is_true(pick_seen and other_seen)
    end)
end)

-- =================================================================
-- Q. the menu card's question
-- =================================================================

describe("S420 Q: the Deck Workshop card asks first while no agent is paired", function()
    it("Q1. declared in the menu: the title, the question, two buttons, the line; hidden; ASCII", function()
        local xml = UI_Engine.get_xml()
        local ask = tag_of(xml, "Panel", "engineLandingWorkshopAsk")
        assert.are.equal("false", attr(ask, "active"))
        local block = xml:match('<Panel id="engineLandingWorkshopAsk".-</Panel>%s*</Panel>%s*</Panel>')
        assert.is_truthy(block)
        assert.is_nil(block:find("[^\n\r -~]"), "ASCII only")
        assert.is_truthy(block:find('text="Deck Workshop"', 1, true))
        assert.are.equal(
            "Pair with Claude for the AI analysis, a counter deck built against yours, and a test game vs Hard?",
            attr(tag_of(xml, "Text", "engineLandingWorkshopAskText"), "text")
        )
        local pair = tag_of(xml, "Button", "engineLandingWorkshopPairBtn")
        assert.are.equal("Pair with Claude", attr(pair, "text"))
        assert.are.equal("onLandingWorkshopPair", attr(pair, "onClick"))
        local without = tag_of(xml, "Button", "engineLandingWorkshopWithoutBtn")
        assert.are.equal("Continue without", attr(without, "text"))
        assert.are.equal("onLandingWorkshopWithout", attr(without, "onClick"))
        assert.is_truthy(block:find('text="You can pair later from inside the Workshop."', 1, true))
        assert.is_nil(block:lower():find("unlock", 1, true))
        -- inside the landing menu, after its pages: it draws over them and goes with the menu
        local landing = xml:find('<Panel id="engineLanding"', 1, true)
        local at = xml:find('id="engineLandingWorkshopAsk"', 1, true)
        assert.is_true(at > xml:find('id="engineLandingAboutBtn"', 1, true) and at > landing)
    end)

    it("Q2. not paired: the card shows the question; Continue without opens the Workshop unpaired", function()
        assert.is_false(AL.paired())
        assert.are.equal("ask", A.start("Red"))
        assert.are.equal("true", writes["engineLandingWorkshopAsk.active"])
        assert.is_false(A.is_open)
        assert.is_false(AL.panel_open == true)
        _G.onLandingWorkshopWithout({ color = "Red" })
        assert.are.equal("false", writes["engineLandingWorkshopAsk.active"])
        assert.is_true(A.is_open)
        assert.is_false(A.paired())
        assert.are.equal("true", writes["engineAnalyserPair.active"])
    end)

    it("Q3. Pair with Claude runs today's pairing; a click beside the card closes it; a page change too", function()
        A.start("Red")
        _G.onLandingWorkshopPair({ color = "Red" })
        assert.are.equal("false", writes["engineLandingWorkshopAsk.active"])
        assert.is_true(AL.panel_open)
        assert.are.equal("analysis", AL.purpose)
        assert.is_false(A.is_open)
        AL.cancel()
        record()
        A.start("Red")
        _G.onLandingWorkshopAskClose()
        assert.are.equal("false", writes["engineLandingWorkshopAsk.active"])
        A.start("Red")
        _G.onLandingBots()
        assert.are.equal("false", writes["engineLandingWorkshopAsk.active"])
    end)

    it("Q4. paired: no question, the Workshop at once, in its paired form", function()
        stub(AL, "paired", function()
            return true
        end)
        assert.are.equal("open", A.start("Red"))
        assert.is_nil(writes["engineLandingWorkshopAsk.active"])
        assert.is_true(A.is_open)
        assert.are.equal("false", writes["engineAnalyserPair.active"])
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
    end)
end)

-- =================================================================
-- U. the Workshop unpaired
-- =================================================================

local function unpaired_with(key)
    A.open("Red")
    record()
    A._deck_changed = s416_deck_changed
    assert.is_true(A.apply_import(import_of(key), nil, "Red"))
    return A
end

describe("S420 U: the Workshop unpaired", function()
    it("U1. the pairing button: one, worded exactly, declared hidden in the header's free right side", function()
        local xml = A.get_xml()
        local b = tag_of(xml, "Button", "engineAnalyserPair")
        assert.are.equal("Pair with Claude for AI analysis", attr(b, "text"))
        assert.are.equal("onAnalyserPair", attr(b, "onClick"))
        assert.are.equal("false", attr(b, "active"))
        local n = 0
        for _ in xml:gmatch("Pair with Claude") do
            n = n + 1
        end
        assert.are.equal(1, n, "one pairing button on the screen")
        assert.is_nil(xml:lower():find("unlock", 1, true))
        assert.is_nil(xml:lower():find("subscription", 1, true))
        -- right of the title's text, left of the panel's edge, level with Back
        assert.is_true(A.PAIR_X + A.PAIR_W <= A.PANEL_W - 10)
        assert.is_true(A.PAIR_Y + A.PAIR_H <= A.COL_Y, "above the columns: it moves nothing")
        assert.is_true(#A.PAIR_TEXT * 0.5 * 15 <= A.PAIR_W)
        assert.are.equal("function", type(_G.onAnalyserPair))
    end)

    it("U2. the Analyse button's own label; nothing waits for an agent; the local analysis shows", function()
        unpaired_with("sigrith")
        assert.are.equal("ready", A.analysis_state())
        assert.are.equal("Analyse deck", writes["engineAnalyserAnalyse.text"])
        assert.are.equal("Press Analyse deck first.", A._play_refusal())
        assert.is_true(A.analyse(nil))
        assert.are.equal("analysed", A.analysis_state())
        assert.is_false(A.building())
        assert.is_false(A._pulse_on)
        assert.is_nil(A._shine_token)
        -- the numbers and the findings are the mod's own
        assert.is_true(#A.findings().strong + #A.findings().open > 0)
        assert.are.equal("true", writes["engineAnalyserNotes.active"])
    end)

    it("U3. the AI analysis icon is pressable; its detail says what it needs, greyed; the others as usual", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.are.equal("unpaired", A.agent_status())
        assert.are.equal("AI analysis: needs Claude paired, press for details", A.AGENT_TIPS.unpaired)
        local xml = A.get_xml()
        assert.are.equal(
            "onAnalyserFinding_5",
            attr(tag_of(xml, "Button", "engineAnalyserFindTip_5_unpaired"), "onClick")
        )
        assert.is_true(A.select_finding(5, nil))
        assert.are.equal("The agent's own read of your deck needs Claude paired.", writes["engineAnalyserDetail.text"])
        assert.are.equal(D.COLOR.muted, writes["engineAnalyserDetail.color"])
        local k = (#A.findings().strong > 0) and 1 or 3
        assert.is_true(A.select_finding(k, nil))
        assert.are.equal(DecksUI.plain(A._find_item(k).line or "", 200), writes["engineAnalyserDetail.text"])
        assert.are.equal(D.COLOR.text, writes["engineAnalyserDetail.color"])
    end)

    it("U4. the suggested changes: one quiet line; Apply changes greyed", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.are.equal("Suggested changes come from the agent.", writes["engineAnalyserSwaps.text"])
        assert.are.equal("false", writes["engineAnalyserAction_3.interactable"])
    end)

    it("U5. the counter column: the recommended list; Built greyed and inert; no play style choice", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        local s = A.sides.counter
        assert.is_truthy(s)
        local c = A.choice_of("counter")
        assert.are_not.equal("built", c.kind)
        assert.are_not.equal("pending", c.kind)
        -- AMENDED S421 (owner, 2026-12-31): the slot of the list that scores best against your deck (was the Male Lab
        -- pick's slot; spec/s421_recommended_spec.lua B3)
        assert.are.equal(A.best_choice(s), s.choice)
        assert.is_false(A.icon_available("counter", "counter_built"))
        assert.are.equal("Built counter\nneeds the agent", writes["engineAnalyserIconLabel_Counter_1.text"])
        assert.are.equal("Play vs Normal Bot", writes["engineAnalyserAction_2.text"])
        -- AMENDED S420 fix round: the badge row was painted by the analysis (record() forgets what was painted, so
        -- each badge's state was written then): the row up, no Style group, each style badge written hidden
        assert.are.equal("true", writes["engineAnalyserBadges_Counter.active"])
        assert.are.equal("false", writes["engineAnalyserBadgeWord_Counter_style.active"])
        for _, k in ipairs(A.BADGES.style) do
            assert.are.equal("false", writes["engineAnalyserBadge_Counter_style_" .. k .. ".active"], k)
        end
        record()
        assert.is_false(A.click_icon("counter", 1, "Red"))
        assert.is_nil(writes["engineAnalyserStatus_Counter.text"])
        assert.is_nil(A.counter_for_play().play)
    end)

    it(
        "U6. Play vs Normal Bot: the scripted Normal bot plays the counter list, the Decks preset, no style sent",
        function()
            stub(_G, "Bot", {
                setup_vs_bot = function(_player, level, quiet)
                    calls.bot[#calls.bot + 1] = { level = level, quiet = quiet }
                    State.bot_players.player2 = true
                    Setup.start_standard()
                end,
                on_standard_mode = function() end,
                set_level = function() end,
                level_word = function()
                    return "Normal"
                end,
            })
            stub(Setup, "start_standard", function()
                calls.starts = calls.starts + 1
                State._game_epoch = (State._game_epoch or 0) + 1
            end)
            stub(Setup, "unpack_deck_box", function() end)
            stub(Setup, "lay_out_imported_standees", function(_pk, on_done)
                on_done()
            end)
            local hooked = false
            stub(AL, "on_hard_style_ready", function()
                hooked = true
                return true
            end)
            unpaired_with("sigrith")
            A.analyse(nil)
            local counter = A.counter_for_play()
            assert.is_true(A.action(2, "Red"))
            assert.are.same({ { level = "hard", quiet = true } }, calls.bot) -- (the menu's Normal: level key "hard")
            assert.are.equal("normal", P.last.level)
            assert.is_nil(P.last.counter.style)
            assert.are.equal("bot", D.sides.blue.role)
            assert.are.equal(counter.name, D.sides.blue.preset.name)
            assert.are.equal("loading", D.stage)
            -- AMENDED S420 fix round: D.auto_start went (nothing set it); START THE GAME is never pressed for them
            assert.is_nil(D.auto_start)
            assert.is_false(hooked, "no style goes to a connector")
            assert.is_false(A.play("hard", "Red"), "no agent game unpaired")
        end
    )

    it("U7. greyed with the reason when there is no list to play against or no deck", function()
        A.open("Red")
        assert.is_false(A.action(2, "Red"))
        unpaired_with("sigrith")
        A.analyse(nil)
        A.sides.counter = nil
        A._paint_actions()
        assert.are.equal("false", writes["engineAnalyserAction_2.interactable"])
        assert.are.equal("There is no counter deck to play against.", writes["engineAnalyserStatus.text"])
    end)
end)

-- =================================================================
-- P. pairing from inside the Workshop
-- =================================================================

describe("S420 P: the Workshop's own pairing button", function()
    it("P1. cancelled: the unpaired Workshop again, nothing lost", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        local deck = A.sides.mine
        local counter = A.choice_of("counter").name
        record()
        assert.is_true(A.pair("Red"))
        assert.are.equal("false", writes["engineAnalyserPanel.active"])
        assert.is_true(AL.panel_open)
        assert.are.equal("analysis", AL.purpose)
        record()
        AL.cancel()
        assert.are.equal("true", writes["engineAnalyserPanel.active"])
        assert.are_not.equal("true", writes["engineLanding.active"], "not back to the menu")
        assert.is_true(A.is_open)
        assert.are.equal(deck, A.sides.mine)
        assert.are.equal("analysed", A.analysis_state())
        assert.are.equal(counter, A.choice_of("counter").name)
        assert.are.equal("true", writes["engineAnalyserPair.active"])
    end)

    it("P2. paired: the deck kept, not yet analysed, the paired Analyse; the button goes", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        local deck = A.sides.mine
        assert.is_true(A.pair("Red"))
        stub(AL, "paired", function()
            return true
        end)
        record()
        AL._on_paired_analysis()
        assert.is_true(A.is_open)
        assert.are.equal(deck, A.sides.mine)
        assert.are.equal("ready", A.analysis_state())
        assert.are.equal(A.ANALYSE_TEXT, writes["engineAnalyserAnalyse.text"])
        assert.are.equal("false", writes["engineAnalyserPair.active"])
        assert.are.equal("Play vs Hard Bot (agent)", writes["engineAnalyserAction_2.text"])
    end)

    it("P3. no pairing button paired, and none asked twice", function()
        stub(AL, "paired", function()
            return true
        end)
        A.open("Red")
        assert.is_false(A.pair("Red"))
    end)

    it("P4. the link lost while the Workshop is open: nothing errors, the unpaired form on the next paint", function()
        local paired = true
        stub(AL, "paired", function()
            return paired
        end)
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        paired = false
        record()
        assert.has_no.errors(function()
            A.paint()
        end)
        assert.are.equal("true", writes["engineAnalyserPair.active"])
        assert.are.equal("Play vs Normal Bot", writes["engineAnalyserAction_2.text"])
    end)
end)

-- =================================================================
-- S420 fix round (independent review, 2026-12-30)
-- =================================================================

---An edited counter from the Workshop's own builder: Edit this counter, USE AS COUNTER.
local function edited_counter()
    assert.is_true(A.edit_counter("Red"))
    assert.is_true(A.use_counter_build("Red"))
    assert.is_true(A.built_counter.edited)
    return A.built_counter
end

describe("S420 F: fix round", function()
    it("F1. paired from inside: the deck AND the player's edited counter kept, the paired Analyse waits", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        local deck = A.sides.mine
        local b = edited_counter()
        assert.is_true(A.pair("Red"))
        stub(AL, "paired", function()
            return true
        end)
        AL._on_paired_analysis()
        assert.are.equal(deck, A.sides.mine)
        assert.are.equal(b, A.built_counter)
        assert.is_true(A.built_counter.edited)
        assert.are.equal("ready", A.analysis_state())
        -- the paired Analyse: the edited counter is still the one shown, as edited by you (not "previous list")
        stub(AL, "workshop_paired", function()
            return false
        end)
        record()
        assert.is_true(A.analyse(nil))
        assert.are.equal(b, A.built_counter)
        assert.is_falsy(A.built_counter.stale)
        local c = A.choice_of("counter")
        assert.are.same({ "built", true }, { c.kind, c.edited })
        assert.are.equal("Built counter\nedited by you", writes["engineAnalyserIconLabel_Counter_1.text"])
    end)

    it("F1b. an agent's counter (not edited) is not kept across the pairing", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        local cards = DeckBuild.lists_for("griza").community[1].cards
        assert.is_true(A.set_built_counter({ seeker = "griza", cards = cards }, true))
        assert.is_true(A.pair("Red"))
        stub(AL, "paired", function()
            return true
        end)
        AL._on_paired_analysis()
        assert.is_nil(A.built_counter)
    end)

    it("F2. cancelled: nothing lost: the deck builder's mode and list, the counter slot, the finding", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.is_true(A.click_icon("counter", 3, "Red") or true)
        local slot = A.sides.counter.choice
        assert.is_true(A.select_finding(5, nil))
        assert.is_true(A.set_mode("build", "Red"))
        A.build.page = 2
        local build = A.build
        assert.is_true(A.pair("Red"))
        AL.cancel()
        assert.are.equal("build", A.mode)
        assert.are.equal(build, A.build)
        assert.are.equal(2, A.build.page)
        assert.are.equal(slot, A.sides.counter.choice)
        assert.are.equal(5, A.selected)
        assert.are.equal("analysed", A.analysis_state())
    end)

    it("F2b. the counter builder open: the pairing is refused with a short status line, nothing changes", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.is_true(A.edit_counter("Red"))
        local cb = A.cbuild
        record()
        assert.is_false(A.pair("Red"))
        assert.are.equal(A.PAIR_BUILDER_OPEN, writes["engineAnalyserStatus.text"])
        assert.is_true(#A.PAIR_BUILDER_OPEN <= 80)
        assert.is_false(AL.panel_open == true)
        assert.are.equal(cb, A.cbuild)
        assert.is_nil(writes["engineAnalyserPanel.active"])
    end)

    it("F4. while the pairing is up, a probe timer shows no wait card and an answer brings no Workshop back", function()
        _tts_mock.wait_time_defer(true)
        stub(DeckBuild, "probe", function()
            return "pending"
        end)
        stub(DeckBuild, "host_pending", function()
            return true
        end)
        A.open("Red")
        assert.is_true(_tts_mock.wait_time_pending() >= 1)
        assert.is_true(A.pair("Red"))
        record()
        _tts_mock.wait_time_step()
        assert.is_nil(writes["engineAnalyserWait.active"])
        assert.is_nil(writes["engineAnalyserPanel.active"])
        -- a card that was up when the pairing began goes, and the host's answer does not reopen the Workshop
        A._wait_for = A.PROBE_TOKEN
        A._on_host_answer(DeckBuild.PROBE_HOST)
        assert.are_not.equal("true", writes["engineAnalyserPanel.active"])
        _tts_mock.wait_time_defer(false)
    end)

    it("F4b. a LOAD's wait card (its own timer) never shows over the pairing panel either", function()
        A.open("Red")
        assert.is_true(A.pair("Red"))
        record()
        -- what a LOAD's PERMISSION_HINT_S timer runs while its reply is held (A.load_url)
        A._show_wait({ host = "malediction.gg" })
        assert.is_nil(writes["engineAnalyserWait.active"])
        assert.is_nil(A._wait_for)
    end)

    it("F2c. paired from inside with the deck builder up: the builder and its list are still there", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.is_true(A.set_mode("build", "Red"))
        local build = A.build
        assert.is_true(A.pair("Red"))
        stub(AL, "paired", function()
            return true
        end)
        AL._on_paired_analysis()
        assert.are.equal("build", A.mode)
        assert.are.equal(build, A.build)
    end)

    it("F5. online, only a seated colour that may change the deck pairs; a spectator does not", function()
        State.hot_seat = false
        A.open("Red")
        assert.is_false(A.pair("Grey"))
        assert.is_false(AL.panel_open == true)
        assert.is_true(A.pair("Red"))
    end)

    it("F8. no AgentLink loaded: no pairing button (pairing cannot run)", function()
        stub(_G, "AgentLink", nil)
        A.open("Red")
        assert.are.equal("false", writes["engineAnalyserPair.active"])
        assert.is_false(A.can_pair())
    end)

    it("F10a. unpaired, the analysis column's sub line names only your deck's cards", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.are.equal("Read from your deck's cards", writes["engineAnalyserMidSub.text"])
        stub(AL, "paired", function()
            return true
        end)
        record()
        A.paint()
        assert.are.equal(A.MID_SUB_TEXT, writes["engineAnalyserMidSub.text"])
    end)

    -- AMENDED S421 (owner, 2026-12-31): the Workshop shows no Male Lab badge any more, so its Tuned group holds only
    -- the agent's or the player's badge, and its word stays "Tuned" (was: "Pick" over a lone Male Lab badge)
    it("F10b. the Workshop's Tuned word stays Tuned; no Male Lab badge is declared there", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.is_nil(A.get_xml():find("engineAnalyserBadge_Counter_tuned_malelab", 1, true))
        assert.are.equal("Tuned", A.badge_row().words.tuned)
        edited_counter()
        assert.are.equal("true", writes["engineAnalyserBadge_Counter_tuned_player.active"])
    end)

    it("F10c. unpaired, Build another counter reads Next ready-made list on a ready-made list", function()
        unpaired_with("sigrith")
        A.analyse(nil)
        assert.are.equal("Next ready-made list", writes["engineAnalyserAction_4.text"])
        assert.is_true(#A.NEXT_LIST_TEXT <= #A.ACTIONS[4])
        stub(AL, "paired", function()
            return true
        end)
        record()
        A.paint()
        assert.are.equal(A.ACTIONS[4], writes["engineAnalyserAction_4.text"])
    end)

    it("F7. no dead player text: NOT_PAIRED gone; the Hard refusal points at the Workshop's button", function()
        assert.is_nil(A.NOT_PAIRED)
        assert.is_truthy(P.TEXT.not_paired:find("Pair with Claude for AI analysis", 1, true))
        assert.is_nil(P.TEXT.not_paired:find("menu", 1, true))
        assert.is_nil(D.auto_start)
    end)
end)

describe("S420 F6: the Hard half's Male Lab pick badge follows the deck", function()
    before_each(function()
        stub(Setup, "confirm_decks", function()
            return true
        end)
        stub(_G, "AgentLink", {
            on_hard_style_ready = function()
                return true
            end,
        })
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
    end)

    local function on(cap, g, k)
        return writes["engineDecksBadge_" .. cap .. "_" .. g .. "_" .. k .. ".active"] == "true"
    end

    it(
        "F6a. a Stats list that is the pick: the pick badge with Base and Strategist; advice only with Strategist",
        function()
            D.open({ red = "sigrith", blue = "thundersteps" })
            assert.is_true(on("Blue", "tuned", "malelab"))
            assert.is_true(on("Blue", "advice", DECK_LISTS.thundersteps.malelab_advice_keys[1]))
            assert.is_true(D.click_style("blue", 1, "Red"))
            assert.is_true(on("Blue", "tuned", "malelab"))
            assert.is_false(on("Blue", "advice", DECK_LISTS.thundersteps.malelab_advice_keys[1]))
        end
    )

    it("F6b. the Male Lab pick deck: the badge with Base too; the box deck: none", function()
        D.open({ red = "sigrith", blue = "vorendal" })
        assert.is_true(D.click_style("blue", 1, "Red"))
        assert.is_true(on("Blue", "tuned", "malelab"))
        assert.is_true(D.click_icon("blue", 1, "Red"))
        assert.is_false(on("Blue", "tuned", "malelab"))
    end)
end)
