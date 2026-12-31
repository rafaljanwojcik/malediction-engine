-- S412 (owner, 2026-12-30): the Deck Workshop after the owner's review of a recording (lua/analyser_ui.lua,
-- lua/decks_ui.lua, lua/workshop_play.lua).
--   1. The counter column's rows stand apart: the Seeker header, the icon row with its labels, the badge row and WHY
--      THIS COUNTER never overlap (named constants, A.counter_blocks); the wall gave up a row for it.
--   2. The Built counter is the default choice once the agent is asked; until it comes a grey panel says it is being
--      built (a ready-made list may be picked meanwhile and stays picked); refused / failed: the best ready-made list.
--   3. The analysis column: the eight stats lines went; one row of chips (Strong in / Open to, hover texts above
--      them) and the conclusions moved up. The data is still computed and still sent to the agent.
--      (AMENDED S414: the chips and the conclusions' text blocks went: FINDINGS, spec/s414_workshop_findings_spec.lua.)
--   4. One test game: Play vs Hard Bot (agent). Play vs Normal Bot and its handler went.
--   5. Play vs Hard goes through the Decks screen's own loading straight into the game: no READY, no START press.
--   6. Edit this counter: the builder over the counter column, on the counter shown; the result is the built counter,
--      edited by you, whose use lines are kept only for cards still in it.
--      (AMENDED S414: the agent's next counter replaces an edited one, 6e.)
-- Real modules throughout (the shipped lists, WorkshopBuild / WorkshopAnalysis / WorkshopCounter, Setup, DecksUI);
-- stubbed: the table furniture (Setup.start_standard, the unpack, Setup.commit_start_game) and the agent link.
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

-- AMENDED S416 (owner, 2026-12-30): the analysis and the counter start on "Analyse deck & build counter"
-- (A.analyse), no longer on every change of your deck. These tests press it after each change of the deck in use
-- (A._deck_changed), which is what the screen did by itself before; the button's own flow is s416's.
local s416_deck_changed = A._deck_changed
local function s416_press_after_change()
    A._deck_changed = function()
        s416_deck_changed()
        A.analyse(nil)
    end
end
local D = DecksUI
local P = WorkshopPlay
local AL = AgentLink

local writes
local calls
local unpacked
local saved = {}
local link

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = rawget(tbl, key) })
    rawset(tbl, key, fn)
end

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local function import_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return {
        seeker_name = DECK_LISTS[key].seeker,
        seeker_key = key,
        cards = DeckBuild.copy_cards(cards),
        unknown = {},
        faces = {},
    }
end

local function stub_bot()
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
end

---The agent link: the Workshop's request (its on_state kept in link.cb) and the Hard start on the kept pairing.
local function stub_link(paired)
    link = { asks = 0, settled = "ok" }
    calls.styles = {}
    stub(_G, "AgentLink", {
        paired = function()
            return paired
        end,
        game_id = nil,
        reuse_start = function()
            Bot.setup_vs_bot(nil, "hard", true)
            State.remote_players.player2 = true
            AgentLink.game_id = "g412"
            return true
        end,
        on_hard_style_ready = function(style, seeker, deck)
            calls.styles[#calls.styles + 1] = { style = style, seeker = seeker, deck = deck }
            return true
        end,
        setup_settled = function()
            return link.settled, nil
        end,
        workshop_paired = function()
            return paired
        end,
        workshop_ask = function(req, cb)
            link.asks = link.asks + 1
            link.req = req
            link.cb = cb
        end,
        workshop_cancel = function() end,
        workshop_text = function(state)
            return "state " .. tostring(state)
        end,
    })
end

before_each(function()
    s416_press_after_change() -- AMENDED S416
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    calls = { bot = {}, starts = 0, chat = {}, commits = 0 }
    unpacked = {}
    stub(_G, "printToAll", function(msg)
        calls.chat[#calls.chat + 1] = tostring(msg)
    end)
    stub(Setup, "start_standard", function()
        calls.starts = calls.starts + 1
        State._game_epoch = (State._game_epoch or 0) + 1
    end)
    stub(Setup, "unpack_deck_box", function(guid, color, on_complete, _progress, opts)
        unpacked[#unpacked + 1] = { guid = guid, color = color, done = on_complete, opts = opts }
    end)
    stub(Setup, "lay_out_imported_standees", function(_pk, on_done)
        on_done()
    end)
    stub(Setup, "commit_start_game", function()
        calls.commits = calls.commits + 1
        D.close()
    end)
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    stub(_G, "EngineMode", {
        enabled = true,
        set_enabled = function(on)
            EngineMode.enabled = on and true or false
        end,
    })
    record()
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    D.reset()
    A.close(true)
    A.reset()
    P.last = nil
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    A.close(true)
    A.reset()
    D.reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    AL.reset()
    _tts_mock.restore()
end)

---The Workshop open with `key`'s deck in use (imported, as a player does).
local function workshop_with(key)
    A.open("Red")
    assert.is_true(A.apply_import(import_of(key), nil, "Red"))
end

---The agent's counter for the request: its first candidate's list, with use lines for `uses`.
---A shipped Seeker other than `a` and `b` (a deck for a change of the deck in use that keeps a built counter).
local function other_than(a, b)
    for _, k in ipairs(A.SEEKERS) do
        if k ~= a and k ~= b and DeckBuild.lists_for(k).community[1] then
            return k
        end
    end
end

local function agent_counter(uses)
    local cand = link.req.candidates[1]
    return { seeker = cand.seeker, cards = DeckBuild.copy_cards(cand.cards), based_on = 1, why = { "w1" }, uses = uses }
end

---The declared tags of the counter column (its XML, up to the builder declared after it).
local function counter_xml()
    local xml = A.get_xml()
    local a = xml:find('<Panel id="engineAnalyserCol_Counter"', 1, true)
    local b = xml:find('<Panel id="engineAnalyserBuild"', 1, true)
    assert.is_truthy(a and b and b > a)
    return xml:sub(a, b - 1), xml
end

local function rect(tag)
    local x, y = tag:match('offsetXY="(%-?%d+) %-(%d+)"')
    return {
        x = tonumber(x),
        y = tonumber(y),
        w = tonumber(tag:match(' width="(%d+)"')),
        h = tonumber(tag:match(' height="(%d+)"')),
    }
end

local function tag_of(xml, id)
    local t = xml:match('<%a+ id="' .. id .. '"[^>]*>')
    assert.is_truthy(t, id)
    return t
end

-- =====================================================================================================================
describe("S412 1: the counter column's rows stand apart", function()
    it("1a. every block's declared parts lie in its block; the blocks run down the column, BLOCK_GAP apart", function()
        local cx = counter_xml()
        local groups = {
            header = { "engineAnalyserName_Counter", "engineAnalyserHint_Counter" },
            icons = { "engineAnalyserHeadTuned", "engineAnalyserHeadLists" },
            badges = { "engineAnalyserBadges_Counter", "engineAnalyserCounterOf" },
            -- AMENDED S414: the why lines scroll
            why = { "engineAnalyserWhyHead", "engineAnalyserWhyScroll", "engineAnalyserAction_4" },
            count = { "engineAnalyserCount_Counter", "engineAnalyserEditCounter" },
            -- AMENDED S415: the wall's slots sit in its scroll view (placed in its content); the view is the block
            wall = { "engineAnalyserWallScroll_Counter" },
            status = { "engineAnalyserStatus_Counter" },
        }
        for n = 1, 3 do
            table.insert(groups.icons, "engineAnalyserIconRing_Counter_" .. n)
            table.insert(groups.icons, "engineAnalyserIconLabel_Counter_" .. n)
        end
        -- the portrait's frame (no id): the header's first part
        local portrait = cx:match('<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="14 %-12"[^>]*>')
        assert.is_truthy(portrait)
        local blocks = A.counter_blocks()
        local by = {}
        for _, b in ipairs(blocks) do
            by[b.name] = b
        end
        local function inside(r, b, what)
            assert.is_true(r.y >= b.y and r.y + r.h <= b.y + b.h, what .. " in " .. b.name .. " (y)")
            assert.is_true(r.x >= b.x and r.x + r.w <= b.x + b.w, what .. " in " .. b.name .. " (x)")
        end
        inside(rect(portrait), by.header, "portrait")
        -- the count line and Edit this counter share their row side by side
        local count, edit =
            rect(tag_of(cx, "engineAnalyserCount_Counter")), rect(tag_of(cx, "engineAnalyserEditCounter"))
        assert.is_true(count.x + count.w <= edit.x)
        for name, ids in pairs(groups) do
            assert.is_truthy(by[name], name)
            for _, id in ipairs(ids) do
                inside(rect(tag_of(cx, id)), by[name], id)
            end
        end
        -- in this order down the column, apart, inside it
        local order = { "header", "icons", "badges", "why", "count", "wall", "status" }
        for k, name in ipairs(order) do
            assert.are.equal(name, blocks[k].name)
            assert.is_true(blocks[k].x >= 0 and blocks[k].x + blocks[k].w <= A.COL_W.counter, name)
            if k > 1 then
                local prev = blocks[k - 1]
                assert.is_true(prev.y + prev.h + A.BLOCK_GAP <= blocks[k].y, prev.name .. " / " .. name)
            end
        end
        assert.is_true(blocks[#blocks].y + blocks[#blocks].h <= A.COL_H)
        assert.is_true(A.BLOCK_GAP >= 8)
        -- the wall shows SLOTS_COUNTER cards (four rows)
        -- AMENDED S415 (owner: "We have to show full deck"): it declares A.WALL_SLOTS (the rest scroll), was "no more"
        assert.are.equal(4, math.ceil(A.SLOTS_COUNTER / A.COLS))
        assert.are.equal(28, A.shown_slots("counter"))
        assert.are.equal(A.SLOTS, A.shown_slots("mine"))
        assert.is_truthy(cx:find('id="engineAnalyserCard_Counter_' .. A.WALL_SLOTS .. '"', 1, true))
        assert.is_nil(cx:find('id="engineAnalyserCard_Counter_' .. (A.WALL_SLOTS + 1) .. '"', 1, true))
    end)

    it("1b. the counter's wall and count line are painted for its own size", function()
        workshop_with("sigrith")
        local c = A.choice_of("counter")
        assert.is_truthy(c.entries and #c.entries > 0)
        -- AMENDED S415: every declared slot is painted (A.WALL_SLOTS; was: none past SLOTS_COUNTER), the count line's
        -- "not shown" tail only past them
        assert.are.equal("false", writes["engineAnalyserCard_Counter_" .. A.WALL_SLOTS .. ".active"])
        assert.is_nil(writes["engineAnalyserCard_Counter_" .. (A.WALL_SLOTS + 1) .. ".active"])
        assert.are.equal(D.count_line(c.entries, false, A.WALL_SLOTS), writes["engineAnalyserCount_Counter.text"])
        -- the zoom steps through the painted slots only
        local many = {}
        for i = 1, A.WALL_SLOTS + 7 do
            many[i] = c.entries[1]
        end
        A.sides.counter.entries = many
        assert.are.equal(A.WALL_SLOTS, A.ZOOM_AT.count("counter")) -- AMENDED S415 (was SLOTS_COUNTER)
        -- AMENDED S415: a slot past the declared ones (was past SLOTS_COUNTER) zooms nothing
        assert.is_false(A.click_card("counter", "engineAnalyserCard_Counter_" .. (A.WALL_SLOTS + 1), "Red"))
    end)
end)

-- =====================================================================================================================
describe("S412 2: the Built counter is the default; a grey panel while it is built", function()
    it("2a. declared: the grey panel, the empty wall's look, from the badge row to the wall's end", function()
        local cx = counter_xml()
        local panel = tag_of(cx, "engineAnalyserBuilding")
        assert.is_truthy(panel:find('active="false"', 1, true))
        assert.is_truthy(panel:find('color="#1B151799"', 1, true))
        local empty = tag_of(cx, "engineAnalyserEmpty_Counter")
        assert.is_truthy(empty:find('color="#1B151799"', 1, true))
        local r = rect(panel)
        assert.are.same({ A.WALL_X, A.BADGE_Y }, { r.x, r.y })
        local wall = A.counter_blocks()[6]
        assert.are.equal(wall.y + wall.h, r.y + r.h)
        assert.is_truthy(tag_of(cx, "engineAnalyserBuildingText"):find('text="' .. A.BUILDING_TEXT .. '"', 1, true))
        assert.are.equal("The agent is building your counter. Wait, or pick a ready-made list above.", A.BUILDING_TEXT)
    end)

    it("2b. paired: the choice is the Built counter; the grey panel shows; nothing to play until it comes", function()
        stub_link(true)
        workshop_with("sigrith")
        assert.are.equal(1, link.asks)
        assert.are.equal("built", A.sides.counter.choice)
        assert.are.equal("pending", A.choice_of("counter").kind)
        assert.is_true(A.counter_pending())
        assert.are.equal("true", writes["engineAnalyserBuilding.active"])
        assert.are.equal("false", writes["engineAnalyserCounterInfo.active"])
        assert.are.equal("false", writes["engineAnalyserWall_Counter.active"])
        assert.are.equal("false", writes["engineAnalyserEditCounter.active"])
        -- the Built counter icon picked and pulsing; the lists still offered
        assert.are.equal(D.COLOR.gold, writes["engineAnalyserIconRing_Counter_1.color"])
        assert.are.equal("Built counter\nagent is building...", writes["engineAnalyserIconLabel_Counter_1.text"])
        assert.is_true(A.icon_available("counter", "mstats") or A.icon_available("counter", "counter_mgg"))
        assert.are.equal("COUNTER DECK", writes["engineAnalyserName_Counter.text"])
        -- no counter to play: the button greyed, a press says why
        assert.is_nil(A.counter_for_play())
        assert.are.equal("false", writes["engineAnalyserAction_2.interactable"])
        assert.is_false(A.action(2, "Red"))
        assert.are.equal(A.NO_COUNTER_YET, writes["engineAnalyserStatus.text"])
        -- the answer: the agent's counter is shown at once
        link.cb("done", { counter = agent_counter({}) })
        assert.are.equal("built", A.choice_of("counter").kind)
        assert.are.equal("false", writes["engineAnalyserBuilding.active"])
        assert.are.equal("true", writes["engineAnalyserCounterInfo.active"])
        assert.are.equal("true", writes["engineAnalyserWall_Counter.active"])
        assert.are.equal("true", writes["engineAnalyserEditCounter.active"])
        assert.are.equal("The agent's counter deck is shown.", writes["engineAnalyserStatus_Counter.text"])
        assert.are.equal("true", writes["engineAnalyserAction_2.interactable"])
    end)

    it("2c. a ready-made list picked while waiting stays picked when the answer comes", function()
        stub_link(true)
        workshop_with("sigrith")
        local n = A.icon_available("counter", "mstats") and 2 or 3
        assert.is_true(A.click_icon("counter", n, "Red"))
        local kind = A.choice_of("counter").kind
        assert.are_not.equal("pending", kind)
        assert.are.equal("false", writes["engineAnalyserBuilding.active"])
        -- closed and opened again before the answer (asked again): still the player's pick
        A.close(true)
        A.open("Red")
        assert.are.equal(2, link.asks)
        assert.are.equal(kind, A.choice_of("counter").kind)
        link.cb("done", { counter = agent_counter({}) })
        assert.are.equal(kind, A.choice_of("counter").kind)
        assert.are.equal("Built counter ready: click its icon.", writes["engineAnalyserStatus_Counter.text"])
        -- and back to the Built counter while it is built: the grey panel again (a new deck asks again)
        A.close(true)
        A.reset()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.click_icon("counter", n, "Red"))
        assert.is_true(A.click_icon("counter", 1, "Red"))
        assert.are.equal("pending", A.choice_of("counter").kind)
    end)

    it("2d. refused, failed, or answered without a counter: the best ready-made list, said in one line", function()
        for _, case in ipairs({ { "refused", { why = { "no" } } }, { "failed", { reason = "x" } }, { "done", {} } }) do
            A.close(true)
            A.reset()
            stub_link(true)
            workshop_with("sigrith")
            assert.is_true(A.counter_pending(), case[1])
            link.cb(case[1], case[2])
            assert.is_false(A.counter_pending(), case[1])
            local c = A.choice_of("counter")
            local cand = A.sides.counter.candidate
            assert.are.equal((cand.kind == "ranked") and "ranked" or "community", c.kind, case[1])
            assert.are.equal("false", writes["engineAnalyserBuilding.active"], case[1])
            assert.are.equal("true", writes["engineAnalyserWall_Counter.active"], case[1])
            assert.are.equal(A.BUILD_FAILED, writes["engineAnalyserStatus_Counter.text"], case[1])
            assert.is_truthy(A.counter_for_play(), case[1])
        end
    end)

    it("2e. not paired (or no link): the best ready-made list at once, no grey panel", function()
        stub_link(false)
        workshop_with("sigrith")
        assert.are.equal(0, link.asks)
        assert.is_false(A.counter_pending())
        assert.are_not.equal("pending", A.choice_of("counter").kind)
        assert.are_not.equal("true", writes["engineAnalyserBuilding.active"])
    end)

    it("2f. Apply changes keeps today's behaviour: the old counter, stale, stays picked until the new one", function()
        stub_link(true)
        workshop_with("sigrith")
        link.cb("done", { counter = agent_counter({}) })
        assert.are.equal("built", A.choice_of("counter").kind)
        -- a change of the deck in use (Apply changes' path, A._use)
        assert.is_true(A.apply_import(import_of(other_than("sigrith", A.built_counter.seeker)), nil, "Red"))
        local c = A.choice_of("counter")
        assert.are.equal("built", c.kind)
        assert.is_true(c.stale)
        assert.is_false(A.counter_pending())
        assert.are.equal("false", writes["engineAnalyserBuilding.active"])
        assert.are.equal(2, link.asks)
    end)
end)

-- =====================================================================================================================
describe("S412 3: the analysis column: chips, the conclusions moved up", function()
    -- AMENDED S414 (owner, 2026-12-30: "the strong in and weak to is redundant with the text headlines below them"):
    -- the chips went; FINDINGS (spec/s414_workshop_findings_spec.lua) shows the same strengths and openings as icons
    it("3a. declared: no stats lines, no chips (S414: FINDINGS in their place)", function()
        local _, xml = counter_xml()
        assert.is_nil(xml:find('id="engineAnalyserLine_', 1, true))
        assert.is_nil(A.LINES)
        assert.is_nil(xml:find('id="engineAnalyserChip_', 1, true))
        assert.is_nil(A.CHIPS)
        assert.is_nil(A.chip_texts)
        -- below the charts (their panel ends at 196)
        local y = tonumber(tag_of(xml, "engineAnalyserFindHead"):match('offsetXY="%d+ %-(%d+)"'))
        assert.is_true(196 <= y)
    end)

    it("3b. the Strong in / Open to lines the chips read name the FINDINGS icons' labels, in order", function()
        local checked = 0
        for _, k in ipairs(A.SEEKERS) do
            local an = WorkshopAnalysis.analyse(k, import_of(k).cards)
            local f = WorkshopAnalysis.findings(an)
            for _, pair in ipairs({ { "Strong in: ", f.strong }, { "Open to: ", f.open } }) do
                local labels = {}
                for _, item in ipairs(pair[2]) do
                    labels[#labels + 1] = item.label
                end
                local line = nil
                for _, l in ipairs(an.lines) do
                    if l:sub(1, #pair[1]) == pair[1] then
                        line = l
                    end
                end
                if #labels > 0 then
                    assert.are.equal(WorkshopAnalysis.fit(pair[1] .. table.concat(labels, ", "), 60), line, k)
                    checked = checked + 1
                else
                    assert.is_nil(line, k)
                end
            end
        end
        assert.is_true(checked > 0)
    end)

    it("3c. the removed lines' data is still computed and still sent to the agent", function()
        stub_link(true)
        workshop_with("griza")
        local an = link.req.analysis
        assert.are.equal(A.analysis, an)
        assert.is_truthy(an.lines[1]:find("cards: ", 1, true))
        local joined = table.concat(an.lines, "\n")
        assert.is_truthy(joined:find("Echo curve 0 to 6+", 1, true))
        assert.are.equal(30, an.total)
        assert.is_truthy(an.curve and an.types and an.ranks)
    end)
end)

-- =====================================================================================================================
describe("S412 4: one play button, against the agent", function()
    it("4a. no Play vs Normal Bot: no button, no handler, no level; Play vs Hard widened into its place", function()
        local _, xml = counter_xml()
        assert.is_nil(xml:find('id="engineAnalyserAction_1"', 1, true))
        assert.is_nil(xml:find("Play vs Normal Bot", 1, true))
        assert.is_nil(rawget(_G, "onAnalyserAction_1"))
        local play = tag_of(xml, "engineAnalyserAction_2")
        assert.is_truthy(play:find('text="Play vs Hard Bot (agent)"', 1, true))
        assert.is_truthy(play:find('onClick="onAnalyserAction_2"', 1, true))
        local r = rect(play)
        assert.are.same({ 16, 488 }, { r.x, r.w })
        for _, n in ipairs(A.ACTION_IDS) do
            assert.are.equal("function", type(_G["onAnalyserAction_" .. n]), n)
            assert.is_truthy(xml:find('id="engineAnalyserAction_' .. n .. '"', 1, true), n)
        end
        assert.are.same({ 2, 3, 4 }, A.ACTION_IDS)
        -- AMENDED S420 (owner, 2026-12-30): the Workshop unpaired plays the scripted Normal bot again
        -- (spec/s420_workshop_unpaired_spec.lua U6); paired, the one button is still Play vs Hard and nothing in the
        -- Workshop starts a Normal game
        assert.are.equal("Normal", P.LEVELS.normal)
        stub_bot()
        stub_link(true)
        AgentLink.workshop_paired = function()
            return false
        end
        workshop_with("sigrith")
        assert.is_false(A.action(1, "Red"))
        assert.is_false(A.play("normal", "Red"))
        assert.are.equal(0, #calls.bot)
        assert.is_true(A.is_open)
        -- the Workshop's own gate, whatever WorkshopPlay would take
        local started = {}
        stub(_G, "WorkshopPlay", {
            start = function(level)
                started[#started + 1] = level
                return true
            end,
        })
        assert.is_false(A.play("normal", "Red"))
        assert.are.same({}, started)
        assert.is_true(A.action(2, "Red"))
        assert.are.same({ "hard" }, started)
    end)
end)

-- =====================================================================================================================
describe("S412 5: Play vs Hard goes straight into the game", function()
    ---Play vs Hard with a ready-made counter (not paired for the Workshop's request: the counter is shown).
    local function play(want)
        stub_bot()
        stub_link(true)
        AgentLink.workshop_paired = function()
            return false
        end
        workshop_with("sigrith")
        assert.are.equal(want ~= false, A.action(2, "Red"))
    end

    it("5a. no READY: the Decks screen's own confirm and loading at once; done loading, START THE GAME", function()
        play()
        assert.is_false(A.is_open)
        assert.are.equal("loading", D.stage)
        assert.are.equal("true", writes["engineDecksLoad.active"])
        assert.are.equal("false", writes["engineDecksHalves.active"])
        assert.are.equal(2, #unpacked)
        assert.are.equal(1, #calls.styles)
        assert.are.equal("custom", State.players.player1.deck_source.kind)
        for _, u in ipairs(unpacked) do
            u.done()
        end
        -- AMENDED 2026-12-30 (owner: "it shouldnt happen automatically, and they should end the same way"): the
        -- loading ends on START THE GAME, as on the menu's route; the press starts the game
        assert.are.equal(0, calls.commits)
        assert.are.equal("setup_ready", State.pending_decision.type)
        assert.are.equal("start", D.stage)
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        -- AMENDED S420 fix round: D.auto_start went (nothing set it); START THE GAME is never pressed for the player
        assert.is_nil(D.auto_start)
        assert.is_true(D.click_start(nil))
        assert.are.equal(1, calls.commits)
        assert.is_nil(State.pending_decision)
        local said = table.concat(calls.chat, "\n")
        assert.is_nil(said:find("Press READY", 1, true), said)
    end)

    it("5b. the menu's own route to the Decks screen is as before: READY, then START THE GAME", function()
        stub_bot()
        Bot.setup_vs_bot(nil, "hard")
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "griza")
        assert.is_true(Setup.open_decks())
        -- AMENDED S420 fix round: D.auto_start went (nothing set it); START THE GAME is never pressed for the player
        assert.is_nil(D.auto_start)
        assert.are.equal("choose", D.stage)
        assert.is_true(D.click_ready("red", nil))
        assert.are.equal("loading", D.stage)
        for _, u in ipairs(unpacked) do
            u.done()
        end
        assert.are.equal("start", D.stage)
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.are.equal(0, calls.commits)
        assert.are.equal("setup_ready", State.pending_decision.type)
        assert.is_true(D.click_start(nil))
        assert.are.equal(1, calls.commits)
    end)

    it("5c. the Hard style still holds the start until the connector took it; then START THE GAME", function()
        play()
        link.settled = "pending"
        stub(State, "is_remote", function(pk)
            return pk == "player2"
        end)
        for _, u in ipairs(unpacked) do
            u.done()
        end
        assert.are.equal(0, calls.commits)
        assert.are.equal("start", D.stage)
        assert.are_not.equal("true", writes["engineDecksStartBtn.active"])
        -- the connector answered (AL._setup_settle repaints the Start state)
        link.settled = "ok"
        assert.is_true(D.show_start())
        -- AMENDED 2026-12-30: the button, not an automatic start
        assert.are.equal(0, calls.commits)
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.is_true(D.click_start(nil))
        assert.are.equal(1, calls.commits)
    end)

    it("5d. a confirm that fails: the Decks screen with its reason, said in chat; the Workshop not over it", function()
        stub(Setup, "confirm_decks", function()
            return false, "no box on the table"
        end)
        play(false)
        assert.are.equal("choose", D.stage)
        assert.are.equal("true", writes["engineDecksHalves.active"])
        assert.are.equal("The decks could not be set up: no box on the table", D.sides.red.status)
        assert.is_false(A.is_open)
        local said = table.concat(calls.chat, "\n")
        assert.is_truthy(said:find("[Workshop] The test game could not start", 1, true), said)
        assert.is_truthy(said:find(P.TEXT.no_confirm, 1, true), said)
    end)
end)

-- =====================================================================================================================
describe("S412 6: Edit this counter", function()
    ---The builder's tile of `name` (its slot), or nil.
    local function tile_of(name)
        for k, t in pairs(A._tiles) do
            if t.entry.name == name then
                return k
            end
        end
        return nil
    end

    ---Add copies from the counter's pool (cards `avoid` does not name) until the list holds `total`.
    local function add_until(total, avoid)
        local added = {}
        for r = 1, 3 do
            assert.is_true(A.open_pool(r, "Blue"))
            for j = 1, A.POOL_SLOTS do
                local e = A._pool_rows[j]
                if e and not avoid[e.name] then
                    while
                        DeckBuild.total(A.cbuild.cards) < total and A.pool_click("engineAnalyserPool_" .. j, "Blue")
                    do
                        added[e.name] = true
                    end
                end
            end
        end
        return added
    end

    it("6a. declared: Edit this counter in the counter column; the builder after the columns, with Cancel", function()
        local cx, xml = counter_xml()
        local edit = tag_of(cx, "engineAnalyserEditCounter")
        assert.is_truthy(edit:find('onClick="onAnalyserEditCounter"', 1, true))
        assert.is_truthy(edit:find('text="Edit this counter"', 1, true))
        assert.are.equal("function", type(_G.onAnalyserEditCounter))
        assert.are.equal("function", type(_G.onAnalyserBuildCancel))
        local build = xml:find('<Panel id="engineAnalyserBuild"', 1, true)
        assert.is_true(build > xml:find('<Panel id="engineAnalyserCol_Counter"', 1, true))
        assert.is_truthy(tag_of(xml, "engineAnalyserBuildCancel"):find('active="false"', 1, true))
        -- declared over your column, as before S412
        local br = rect(tag_of(xml, "engineAnalyserBuild"))
        assert.are.same({ A.COL_X.mine, A.COL_Y, A.COL_W.mine, A.COL_H }, { br.x, br.y, br.w, br.h })
    end)

    it("6b. on the agent's counter: the builder over the counter column; the result keeps only its own uses", function()
        stub_link(true)
        workshop_with("sigrith")
        local cand = link.req.candidates[1]
        local names = {}
        for name in pairs(cand.cards) do
            names[#names + 1] = name
        end
        table.sort(names)
        local gone, kept = names[1], names[2]
        link.cb("done", { counter = agent_counter({ [gone] = "Gone line.", [kept] = "Kept line." }) })
        assert.are.same({ [gone] = "Gone line.", [kept] = "Kept line." }, A.built_counter.uses)
        -- Edit this counter (anyone may: the counter column is everyone's)
        _G.onAnalyserEditCounter({ color = "Blue" })
        assert.is_true(A.counter_editing())
        assert.are.equal("link", A.mode)
        assert.are.equal("true", writes["engineAnalyserBuild.active"])
        assert.are.equal(A.COL_X.counter .. " -" .. A.COL_Y, writes["engineAnalyserBuild.offsetXY"])
        assert.are.equal("true", writes["engineAnalyserPool.active"])
        assert.are.equal("false", writes["engineAnalyserSeekerRing_1.active"])
        assert.are.equal(A.USE_COUNTER_TEXT, writes["engineAnalyserUseDeck.text"])
        assert.are.equal("true", writes["engineAnalyserBuildCancel.active"])
        assert.are.equal("false", writes["engineAnalyserBuildHint.active"])
        assert.are.equal("false", writes["engineAnalyserCounterIcons.active"])
        assert.are.equal("false", writes["engineAnalyserWall_Counter.active"])
        assert.are.equal("false", writes["engineAnalyserAction_4.active"])
        -- your column keeps its link view
        assert.are.equal("true", writes["engineAnalyserWall_Mine.active"])
        -- the counter's wall is under the builder: no zoom on it; a tile's lift stays in the counter column
        assert.is_false(A.hover("counter", "engineAnalyserCard_Counter_1", true, "Red"))
        local lift = A.lift_rect("deck", 1)
        assert.is_true(lift.x >= A.COL_X.counter and lift.x + lift.w <= A.COL_X.counter + A.COL_W.counter)
        assert.are.same(cand.seeker, A.cbuild.seeker)
        assert.are.same(A.built_counter.cards, A.cbuild.cards)
        -- the card with a use line taken out, other cards added from the counter Seeker's pool
        while tile_of(gone) do
            assert.is_true(A.tile_click("engineAnalyserTile_" .. tile_of(gone), "Blue"))
        end
        assert.is_nil(A.cbuild.cards[gone])
        local added = add_until(DeckBuild.total(cand.cards), cand.cards)
        assert.is_truthy(next(added))
        assert.is_true(WorkshopBuild.check(A.cbuild.seeker, A.cbuild.cards))
        -- USE AS COUNTER (the builder's own button)
        _G.onAnalyserUseDeck({ color = "Blue" })
        assert.is_false(A.counter_editing())
        local b = A.built_counter
        assert.is_true(b.edited)
        assert.are.same({ [kept] = "Kept line." }, b.uses)
        for name in pairs(added) do
            assert.is_nil(b.uses[name], name)
        end
        assert.are.equal(cand.name, b.based_name)
        assert.are.equal("built", A.choice_of("counter").kind)
        assert.are.equal("Built counter\n" .. A.LINE2_EDITED, writes["engineAnalyserIconLabel_Counter_1.text"])
        assert.are.equal("true", writes["engineAnalyserBadge_Counter_tuned_player.active"])
        assert.are.equal("false", writes["engineAnalyserBadge_Counter_tuned_agent.active"])
        assert.are.equal("Built counter, edited by you", A.BADGE_TIP.tuned_player)
        assert.are.equal(A.EDITED_LABEL, A.BADGE_TIP.tuned_player)
        assert.is_truthy(writes["engineAnalyserHint_Counter.text"]:find("^Edited by you, from "))
        assert.are.equal("Your edited counter", writes["engineAnalyserCounterOf.text"])
        local back = counter_xml()
        assert.is_truthy(back:find('tooltip="Built counter, edited by you"', 1, true))
        -- what Hard is told at setup: the list, its base, and use lines only for cards it holds
        local cf = A.counter_for_play()
        assert.is_true(cf.built)
        assert.are.same({ [kept] = "Kept line." }, cf.uses)
        stub_bot()
        AgentLink.workshop_paired = function()
            return false
        end
        assert.is_true(A.action(2, "Red"))
        local deck = calls.styles[1].deck
        assert.is_true(deck.built)
        assert.are.same(b.cards, deck.cards)
        for card in pairs(deck.uses) do
            assert.is_truthy(deck.cards[card], card)
        end
        local out = {}
        AL._counter_into(out, deck)
        for card in pairs(out.uses) do
            assert.is_truthy(out.cards[card], card)
        end
        assert.are.same({ kind = cand.kind, name = cand.name }, out.base)
    end)

    it("6c. on a ready-made list: the player's edited counter, based on that list, no use lines", function()
        stub_link(false)
        workshop_with("sigrith")
        local c = A.choice_of("counter")
        assert.is_true(c.kind == "community" or c.kind == "ranked")
        assert.are.equal("true", writes["engineAnalyserEditCounter.active"])
        assert.is_true(A.edit_counter("Red"))
        -- one copy out, one in: still legal
        local first = nil
        for k, t in pairs(A._tiles) do
            if not first or t.entry.name < A._tiles[first].entry.name then
                first = k
            end
        end
        assert.is_true(A.tile_click("engineAnalyserTile_" .. first, "Red"))
        add_until(DeckBuild.total(c.cards), {})
        assert.is_true(A.use_build("Red"))
        local b = A.built_counter
        assert.is_true(b.edited)
        assert.are.same({}, b.uses)
        assert.are.equal(c.kind, b.based_kind)
        assert.are.equal(c.name, b.based_name)
        assert.are.equal(A.sides.counter.seeker, b.seeker)
        local cf = A.counter_for_play()
        assert.is_true(cf.built)
        assert.are.same({ kind = c.kind, name = c.name, title = b.based_title, pick = b.based_pick }, cf.base)
        assert.are.equal(D.counter_style(cf), A.hard_style())
        local deck_badge = (c.kind == "ranked") and "mgg" or "mstats"
        assert.are.equal("true", writes["engineAnalyserBadge_Counter_deck_" .. deck_badge .. ".active"])
    end)

    it("6d. Cancel changes nothing; a broken list is refused; nothing to edit while it is built", function()
        stub_link(true)
        workshop_with("sigrith")
        -- while the agent builds it: nothing shown, nothing to edit
        assert.is_false(A.edit_counter("Red"))
        link.cb("done", { counter = agent_counter({}) })
        local before = DeckBuild.copy_cards(A.built_counter.cards)
        assert.is_true(A.edit_counter("Red"))
        -- while the builder is open the icons and Build another counter do nothing
        assert.is_false(A.click_icon("counter", 2, "Red"))
        assert.is_false(A.another_counter("Red"))
        assert.is_true(A.tile_click("engineAnalyserTile_1", "Red"))
        _G.onAnalyserBuildCancel({ color = "Red" })
        assert.is_false(A.counter_editing())
        assert.are.same(before, A.built_counter.cards)
        assert.is_nil(A.built_counter.edited)
        assert.are.equal("true", writes["engineAnalyserCounterIcons.active"])
        assert.are.equal("true", writes["engineAnalyserWall_Counter.active"])
        assert.are.equal(A.COL_X.counter .. " -" .. A.COL_Y, writes["engineAnalyserBuild.offsetXY"])
        assert.are.equal("false", writes["engineAnalyserBuild.active"])
        -- too few cards: USE AS COUNTER refuses, the counter is as it was
        assert.is_true(A.edit_counter("Red"))
        for _ = 1, 3 do
            A.tile_click("engineAnalyserTile_1", "Red")
        end
        local ok = A.use_build("Red")
        assert.is_false(ok)
        assert.is_true(A.counter_editing())
        assert.are.same(before, A.built_counter.cards)
        -- your column's builder takes the counter's place (one builder at a time)
        assert.is_true(A.set_mode("build", "Red"))
        assert.is_false(A.counter_editing())
        assert.are.equal(A.COL_X.mine .. " -" .. A.COL_Y, writes["engineAnalyserBuild.offsetXY"])
        assert.are.equal("true", writes["engineAnalyserSeekerRing_1.active"])
        assert.are.equal(A.USE_DECK_TEXT, writes["engineAnalyserUseDeck.text"])
        -- a new deck in use while the counter's builder is open: the builder goes (its counter was the old deck's)
        assert.is_true(A.set_mode("link", "Red"))
        assert.is_true(A.edit_counter("Red"))
        assert.is_true(A.apply_import(import_of(other_than("sigrith", A.built_counter.seeker)), nil, "Red"))
        assert.is_false(A.counter_editing())
    end)

    -- AMENDED S414 (owner, 2026-12-30: "the new counter should overwrite existing one, unless deck building agent
    -- decides to keep user edits in"): round one kept an edit for this deck over the agent's later counter; now the
    -- agent's counter always replaces it (the request names the player's edits: s414 C4). And no edit can be made
    -- while the agent builds (s414 C1), so the edit here is made after a first answer, and the agent asked again.
    it("6e. the agent's counter coming after an edit for this deck replaces the edit", function()
        stub_link(true)
        workshop_with("sigrith")
        local n = A.icon_available("counter", "mstats") and 2 or 3
        assert.is_true(A.click_icon("counter", n, "Red"))
        assert.is_false(A.edit_counter("Red"))
        link.cb("done", { counter = agent_counter({}) })
        assert.is_true(A.edit_counter("Red"))
        assert.is_true(A.use_build("Red"))
        local mine = A.built_counter
        assert.is_true(mine.edited)
        A.agent = {}
        assert.is_true(A._link_ask())
        link.cb("done", { counter = agent_counter({}) })
        assert.are_not.equal(mine, A.built_counter)
        assert.is_nil(A.built_counter.edited)
        -- a new deck in use: the edit is stale, and the agent's next counter replaces it as well
        assert.is_true(A.edit_counter("Red"))
        assert.is_true(A.use_build("Red"))
        mine = A.built_counter
        assert.is_true(A.apply_import(import_of(other_than("sigrith", mine.seeker)), nil, "Red"))
        assert.is_true(A.built_counter.stale)
        link.cb("done", { counter = agent_counter({}) })
        assert.is_nil(A.built_counter.edited)
    end)
end)
