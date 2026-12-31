-- S416 (owner, 2026-12-30): the Deck Workshop's analysis and counter start on a button (lua/analyser_ui.lua).
--   X. Declared: "Analyse deck & build counter" (hidden), the cover over the analysis and counter columns with "Keep
--      this counter" and "Analyse the new deck" (hidden, after the columns, so on top; it takes the pointer), and
--      the suggested changes' placeholder rows. Every text is one named constant.
--   S. The three states of the middle and right columns for the deck in use:
--      ready (a deck, no analysis yet): both columns empty bar their frames, one button, nothing computed or sent;
--      analysed (the button pressed): today's flow, and the parts the agent owes are greyed placeholders that pulse;
--      stale (your deck changed after an analysis): the old analysis and counter under a cover with two buttons.
--      Keep: the cover goes, the old work stays usable (swaps that no longer fit are hidden), one line says so.
--      Analyse the new deck: the analysed flow for the new deck. A change back to the analysed list is not stale;
--      editing the counter makes nothing stale; an answer in flight at a change never paints the new state.
-- Real modules throughout (the shipped lists, WorkshopBuild / WorkshopAnalysis / WorkshopCounter, DecksUI, Setup);
-- stubbed: the agent link and WorkshopPlay.start (the table furniture).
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
local AL = AgentLink

local writes
local saved = {}
local link
local plays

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

local function active(id)
    return writes[id .. ".active"]
end

local function cards_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return DeckBuild.copy_cards(cards)
end

local function import_of(key, cards)
    return {
        seeker_name = DECK_LISTS[key].seeker,
        seeker_key = key,
        cards = cards or cards_of(key),
        unknown = {},
        faces = {},
    }
end

---The agent link: every Workshop request kept (its on_state in link.cbs, in order).
local function stub_link(paired)
    link = { asks = 0, reqs = {}, cbs = {}, cancels = 0 }
    stub(_G, "AgentLink", {
        paired = function()
            return paired
        end,
        workshop_paired = function()
            return paired
        end,
        workshop_ask = function(req, cb)
            link.asks = link.asks + 1
            link.req = req
            link.reqs[#link.reqs + 1] = req
            link.cb = cb
            link.cbs[#link.cbs + 1] = cb
        end,
        workshop_cancel = function()
            link.cancels = link.cancels + 1
        end,
        workshop_text = function(state)
            return "state " .. tostring(state)
        end,
    })
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    stub(_G, "printToAll", function() end)
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    plays = {}
    stub(WorkshopPlay, "start", function(level, mine, counter)
        plays[#plays + 1] = { level = level, mine = mine, counter = counter }
        return true
    end)
    record()
    D.reset()
    A.close(true)
    A.reset()
end)

after_each(function()
    A.close(true)
    A.reset()
    D.reset()
    _tts_mock.wait_reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    AL.reset()
    _tts_mock.restore()
end)

local function workshop_with(key, cards)
    A.open("Red")
    assert.is_true(A.apply_import(import_of(key, cards), nil, "Red"))
end

---The agent's answer to request i (default: the last): its view, `swaps`, and a counter built on candidate 1.
local function answer(i, swaps)
    local req = link.reqs[i or #link.reqs]
    local cand = req.candidates[1]
    link.cbs[i or #link.cbs]("done", {
        analysis = { well = { "Fast." }, open = { "Slow." }, comment = "A list.", swaps = swaps },
        counter = { seeker = cand.seeker, cards = DeckBuild.copy_cards(cand.cards), based_on = 1, why = { "w" } },
    })
    return cand
end

local function tag_of(xml, id)
    local t = xml:match('<%a+ id="' .. id .. '"[^>]*>')
    assert.is_truthy(t, id)
    return t
end

local function same(a, b)
    for k, v in pairs(a) do
        if b[k] ~= v then
            return false
        end
    end
    for k, v in pairs(b) do
        if a[k] ~= v then
            return false
        end
    end
    return true
end

local function offset(x, y)
    return string.format("%d -%d", x, y)
end

-- =========================================================================
-- X. The declared parts
-- =========================================================================

describe("S416 X: the button and the cover, declared", function()
    it("X1. declared hidden, after the three columns (on top), ASCII, handlers global, texts the constants", function()
        local xml = A.get_xml()
        assert.is_nil(xml:find("[\128-\255]"))
        assert.is_nil(xml:find("--", 1, true))
        local counter_col = assert(xml:find('<Panel id="engineAnalyserCol_Counter"', 1, true))
        local btn = tag_of(xml, "engineAnalyserAnalyse")
        assert.is_truthy(btn:find('active="false"', 1, true))
        assert.is_truthy(btn:find('onClick="onAnalyserAnalyse"', 1, true))
        assert.is_truthy(btn:find('text="' .. A._xml_esc(A.ANALYSE_TEXT) .. '"', 1, true))
        assert.is_truthy(A._xml_esc(A.ANALYSE_TEXT):find("&amp;", 1, true))
        assert.is_true(xml:find('id="engineAnalyserAnalyse"', 1, true) > counter_col)
        -- the cover: over the analysis and counter columns, a colour, and it takes the pointer
        local cover = tag_of(xml, "engineAnalyserCover")
        assert.is_truthy(cover:find('active="false"', 1, true))
        assert.is_nil(cover:find('raycastTarget="false"', 1, true))
        assert.is_truthy(cover:find('offsetXY="' .. offset(A.COL_X.mid, A.COL_Y) .. '"', 1, true))
        assert.is_truthy(
            cover:find(' width="' .. (A.COL_X.counter + A.COL_W.counter - A.COL_X.mid) .. '"', 1, true),
            cover
        )
        assert.is_truthy(cover:find(' height="' .. A.COL_H .. '"', 1, true))
        local alpha = cover:match('color="#%x%x%x%x%x%x(%x%x)"')
        assert.is_truthy(alpha and tonumber(alpha, 16) > 0x80, cover)
        local at = xml:find('id="engineAnalyserCover"', 1, true)
        assert.is_true(at > counter_col)
        -- its two buttons inside it
        local keep = tag_of(xml, "engineAnalyserKeep")
        local again = tag_of(xml, "engineAnalyserReanalyse")
        assert.is_truthy(keep:find('onClick="onAnalyserKeep"', 1, true))
        assert.is_truthy(keep:find('text="' .. A._xml_esc(A.KEEP_TEXT) .. '"', 1, true))
        assert.is_truthy(again:find('onClick="onAnalyserReanalyse"', 1, true))
        assert.is_truthy(again:find('text="' .. A._xml_esc(A.REANALYSE_TEXT) .. '"', 1, true))
        assert.is_truthy(xml:find('text="' .. A._xml_esc(A.STALE_TEXT) .. '"', 1, true))
        assert.is_true(xml:find('id="engineAnalyserKeep"', 1, true) > at)
        assert.is_true(xml:find('id="engineAnalyserReanalyse"', 1, true) > at)
        for _, fn in ipairs({ "onAnalyserAnalyse", "onAnalyserKeep", "onAnalyserReanalyse" }) do
            assert.are.equal("function", type(_G[fn]), fn)
        end
        -- the suggested changes' placeholder: hidden, in the notes panel, two tiles a row
        local notes = assert(xml:find('id="engineAnalyserNotes"', 1, true))
        local wait = assert(xml:find('id="engineAnalyserSwapsWait"', 1, true))
        assert.is_true(wait > notes)
        assert.is_truthy(tag_of(xml, "engineAnalyserSwapsWait"):find('active="false"', 1, true))
        for k = 1, A.SWAP_WAIT_ROWS do
            for j = 1, 2 do
                tag_of(xml, "engineAnalyserSwapWait_" .. k .. "_" .. j)
            end
        end
        -- every text a named constant
        for _, k in ipairs({
            "ANALYSE_TEXT",
            "KEEP_TEXT",
            "REANALYSE_TEXT",
            "STALE_TEXT",
            "KEPT_LINE",
            "STALE_PLAY",
            "NOT_ANALYSED",
            "BUILD_STOPPED",
            "STALE_EDIT_DROPPED",
            "KEPT_SAME_SEEKER",
            "KEPT_NO_SWAPS",
            "MID_SUB_TEXT",
        }) do
            assert.are.equal("string", type(A[k]), k)
        end
    end)
end)

-- =========================================================================
-- S. The states
-- =========================================================================

describe("S416 S: the analysis starts on a button", function()
    it("S1. no deck: today's empty hints; no button, no cover", function()
        stub_link(true)
        A.open("Red")
        assert.are.equal("none", A.analysis_state())
        assert.are.equal("true", active("engineAnalyserMidEmpty"))
        assert.are.equal("true", active("engineAnalyserEmpty_Counter"))
        assert.are.equal("false", active("engineAnalyserAnalyse"))
        assert.are.equal("false", active("engineAnalyserCover"))
        assert.are.equal(0, link.asks)
    end)

    it("S2. a deck loaded: both columns empty, ONE button; nothing computed, painted or sent", function()
        stub_link(true)
        _tts_mock.wait_time_defer(true)
        workshop_with("sigrith")
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal("ready", A.analysis_state())
        assert.are.equal(0, link.asks)
        assert.is_nil(A.analysis)
        assert.is_nil(A._cands)
        assert.is_nil(A.sides.counter)
        assert.is_false(A._pulse_on)
        -- the analysis column: nothing of its content, not even the empty hint
        for _, id in ipairs({
            "engineAnalyserMidEmpty",
            "engineAnalyserMidSub",
            "engineAnalyserNumbers",
            "engineAnalyserNotes",
            "engineAnalyserAction_2",
            "engineAnalyserAction_3",
            "engineAnalyserStatus",
        }) do
            assert.are.equal("false", active(id), id)
        end
        -- the counter column likewise
        for _, id in ipairs({
            "engineAnalyserEmpty_Counter",
            "engineAnalyserCounterIcons",
            "engineAnalyserCounterInfo",
            "engineAnalyserBuilding",
            "engineAnalyserWall_Counter",
            "engineAnalyserCount_Counter",
            "engineAnalyserStatus_Counter",
            "engineAnalyserAction_4",
            "engineAnalyserEditCounter",
        }) do
            assert.are.equal("false", active(id), id)
        end
        assert.are.equal("COUNTER DECK", writes["engineAnalyserName_Counter.text"])
        -- the one button, in the middle of the analysis column; no cover
        assert.are.equal("true", active("engineAnalyserAnalyse"))
        local r = A.analyse_rect(false)
        assert.are.equal(offset(r.x, r.y), writes["engineAnalyserAnalyse.offsetXY"])
        assert.are.equal(A.COL_X.mid + math.floor((A.COL_W.mid - r.w) / 2), r.x)
        assert.are.equal("false", active("engineAnalyserCover"))
        -- the Play handler refuses (and nothing starts)
        assert.is_false(_G.onAnalyserAction_2({ color = "Red" }) == true)
        assert.is_false(A.play("hard", "Red"))
        assert.are.equal(0, #plays)
        assert.are.equal(A.NOT_ANALYSED, A._play_refusal())
        -- another import, or a deck built here: still nothing sent
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        assert.is_true(A.set_mode("build", "Red"))
        -- (the pool covers the analysis column: the button moves to the counter column)
        local rb = A.analyse_rect(true)
        assert.are.equal(offset(rb.x, rb.y), writes["engineAnalyserAnalyse.offsetXY"])
        assert.are.equal(A.COL_X.counter + math.floor((A.COL_W.counter - rb.w) / 2), rb.x)
        A.build = { seeker = "sigrith", cards = cards_of("sigrith"), rank = nil, page = 1 }
        assert.is_true(A.use_build("Red"))
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal("ready", A.analysis_state())
        assert.are.equal(0, link.asks)
        assert.is_nil(A.analysis)
        assert.are.equal(offset(r.x, r.y), writes["engineAnalyserAnalyse.offsetXY"])
        -- a close and a reopen send nothing either
        A.close(true)
        A.open("Red")
        assert.are.equal(0, link.asks)
        assert.are.equal("true", active("engineAnalyserAnalyse"))
    end)

    it(
        "S3. the press: today's flow (computed parts at once, the agent asked, the building panel, the answer)",
        function()
            stub_link(true)
            workshop_with("sigrith")
            assert.is_true(_G.onAnalyserAnalyse({ color = "Red" }) ~= false)
            assert.are.equal("analysed", A.analysis_state())
            assert.are.equal(1, link.asks)
            assert.is_true(same(cards_of("sigrith"), link.req.cards))
            assert.are.equal("sigrith", link.req.seeker)
            assert.is_table(A.analysis)
            assert.are.equal("false", active("engineAnalyserAnalyse"))
            assert.are.equal("false", active("engineAnalyserCover"))
            assert.are.equal("true", active("engineAnalyserNumbers"))
            assert.are.equal("true", active("engineAnalyserNotes"))
            assert.are.equal("true", active("engineAnalyserMidSub"))
            assert.are.equal(A.MID_SUB_TEXT, writes["engineAnalyserMidSub.text"])
            assert.are.equal("true", active("engineAnalyserAction_2"))
            assert.are.equal("true", active("engineAnalyserCounterIcons"))
            assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("Sigrith", 1, true))
            assert.are.equal("pending", A.choice_of("counter").kind)
            assert.are.equal("true", active("engineAnalyserBuilding"))
            -- the button pressed again does nothing
            assert.is_false(A.analyse("Red"))
            assert.are.equal(1, link.asks)
            local cand = answer()
            assert.are.equal("built", A.choice_of("counter").kind)
            assert.are.equal(cand.seeker, A.built_counter.seeker)
            assert.are.equal("false", active("engineAnalyserBuilding"))
            assert.is_nil(A._play_refusal())
            assert.is_true(A.play("hard", "Red"))
            assert.are.equal(1, #plays)
            -- not paired: nothing sent, the best ready-made list (as today)
            A.close(true)
            A.reset()
            stub_link(false)
            workshop_with("sigrith")
            assert.is_true(A.analyse("Red"))
            assert.are.equal(0, link.asks)
            assert.are.equal("unpaired", A.agent_status())
            assert.is_truthy(({ community = true, ranked = true })[A.choice_of("counter").kind])
            -- online, only the deck's owner presses it
            A.close(true)
            A.reset()
            stub_link(true)
            State.hot_seat = false
            workshop_with("sigrith")
            assert.is_false(A.analyse("Blue"))
            assert.are.equal("ready", A.analysis_state())
            assert.is_true(A.analyse("Red"))
        end
    )

    it(
        "S4. while the agent works its parts are greyed placeholders (S417: that shine); every ending stops them",
        function()
            local function pending()
                A.close(true)
                A.reset()
                _tts_mock.wait_reset()
                stub_link(true)
                _tts_mock.wait_time_defer(true)
                workshop_with("sigrith")
                assert.is_true(A.analyse("Red"))
                -- the request's delay (AMENDED S417: no pulse step any more)
                _tts_mock.wait_time_step()
                assert.are.equal(1, link.asks)
            end
            local function stopped(what)
                assert.is_false(A._pulse_on, what)
                assert.are.equal("false", active("engineAnalyserSwapsWait"), what)
                -- AMENDED S417: one colour, no fade (was BUILDING_RGB .. BUILDING_FADE[1] written back, the same value;
                -- it never changed, so the repaint's cache holds it and nothing is written again)
                assert.are.equal(A.BUILDING_COLOR, D._written["engineAnalyserBuilding.color"], what)
                assert.is_true(
                    writes["engineAnalyserBuilding.color"] == nil
                        or writes["engineAnalyserBuilding.color"] == A.BUILDING_COLOR,
                    what
                ) -- AMENDED S417
                -- nothing is left to step (AMENDED S417: no pulse timer)
                _tts_mock.wait_time_step()
                _tts_mock.wait_time_step()
                assert.are.equal(0, _tts_mock.wait_time_pending(), what)
            end
            pending()
            assert.is_true(A._pulse_on)
            assert.are.equal("true", active("engineAnalyserSwapsWait"))
            assert.are.equal("false", active("engineAnalyserSwaps"))
            assert.are.equal("true", active("engineAnalyserBuilding"))
            -- AMENDED S417 (owner, 2026-12-30: a shine crosses them instead, spec/s417_shine_spec.lua): the
            -- placeholders and the building panel keep one colour each (the first step's of S416's fades); nothing
            -- steps them (was: a colour a pulse step, at least two colours seen)
            assert.are.equal(A.BUILDING_COLOR, writes["engineAnalyserBuilding.color"]) -- AMENDED S417
            assert.is_truthy(
                tag_of(A.get_xml(), "engineAnalyserSwapWait_1_1"):find('color="' .. A.WAIT_TILE_COLOR .. '"', 1, true)
            ) -- AMENDED S417
            assert.are.equal(0, _tts_mock.wait_time_pending()) -- AMENDED S417: no pulse timer
            record()
            _tts_mock.wait_time_step()
            assert.is_nil(writes["engineAnalyserBuilding.color"]) -- AMENDED S417
            assert.is_nil(writes["engineAnalyserSwapWait_1_1.color"]) -- AMENDED S417
            assert.is_nil(writes["engineAnalyserSwapWait_2_2.color"]) -- AMENDED S417
            -- the answer
            answer()
            stopped("done")
            assert.are.equal("false", active("engineAnalyserBuilding"))
            -- a refusal, a failure: the ready-made list, the placeholders gone
            for _, st in ipairs({ "refused", "failed" }) do
                pending()
                link.cb(st, { reason = "failed", why = { "x" } })
                stopped(st)
                assert.are.equal("false", active("engineAnalyserBuilding"), st)
                assert.are.equal("true", active("engineAnalyserSwaps"), st)
            end
            -- your deck changed (the cover): stopped
            pending()
            assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
            stopped("stale")
            -- the screen closed
            pending()
            A.close(true)
            stopped("close")
        end
    )

    it("S5. your deck changed after an analysis: the old analysis and counter under the cover; Play refused", function()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.analyse("Red"))
        local cand = answer()
        local v = A.version
        local an = A.analysis
        -- an import of another deck (another Seeker)
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        assert.are.equal("stale", A.analysis_state())
        assert.are.equal(1, link.asks)
        assert.are.equal("true", active("engineAnalyserCover"))
        assert.are.equal(offset(A.COL_X.mid, A.COL_Y), writes["engineAnalyserCover.offsetXY"])
        assert.are.equal("false", active("engineAnalyserAnalyse"))
        -- the previous deck's analysis and counter stay painted under it
        assert.are.equal(an, A.analysis)
        assert.are.equal("true", active("engineAnalyserNumbers"))
        assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("Sigrith", 1, true))
        assert.are.equal("built", A.choice_of("counter").kind)
        assert.are.equal(cand.seeker, A.built_counter.seeker)
        -- (the version moves on only when an analysis starts; the request in flight is cancelled, S10)
        assert.are.equal(v, A.version)
        -- refused while covered: Play (with its reason), Apply changes, the icons, the next counter, its edit
        assert.is_false(_G.onAnalyserAction_2({ color = "Red" }) == true)
        assert.are.equal(0, #plays)
        assert.are.equal(A.STALE_PLAY, A._play_refusal())
        assert.is_false(A.play("hard", "Red"))
        assert.are.equal(A.STALE_PLAY, writes["engineAnalyserStatus.text"])
        assert.is_false(A.another_counter("Red"))
        assert.is_false(A.edit_counter("Red"))
        assert.is_false(A.choose("counter", "mstats", "Red"))
        assert.is_false(A.select_finding(5, "Red"))
        -- Edit this deck: the builder's pool covers the analysis column, the cover keeps to the counter column
        assert.is_true(A.edit_deck("Red"))
        assert.are.equal(offset(A.COL_X.counter, A.COL_Y), writes["engineAnalyserCover.offsetXY"])
        assert.are.equal(tostring(A.COL_W.counter), writes["engineAnalyserCover.width"])
        assert.is_true(A.set_mode("link", "Red"))
        assert.are.equal(offset(A.COL_X.mid, A.COL_Y), writes["engineAnalyserCover.offsetXY"])
        -- "Edit this deck"'s result and Apply changes are changes too
        A.close(true)
        A.reset()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.analyse("Red"))
        -- (a swap that would fit the changed deck too: one copy of a card it holds out, a pool card it lacks in)
        local deck = cards_of("sigrith")
        local pool = {}
        for _, e in ipairs(A._wb().pool("sigrith", "basic")) do
            if not deck[e.name] then
                pool[#pool + 1] = e.name
            end
        end
        assert.is_true(#pool >= 2)
        local out_name = next(deck)
        answer(nil, { { out = { name = out_name, n = 1 }, ["in"] = { name = pool[2], n = 1 } } })
        assert.is_true(A.edit_deck("Red"))
        assert.is_true(A._wb().add(A.build.cards, "sigrith", pool[1]) == true)
        assert.is_true(A.use_build("Red"))
        assert.are.equal("stale", A.analysis_state())
        assert.are.equal("true", active("engineAnalyserCover"))
        assert.are.equal(1, link.asks)
        -- Apply changes refused under the cover, with the reason; your deck unchanged
        local before = DeckBuild.copy_cards(A.sides.mine.custom.cards)
        assert.is_false(A.apply_changes("Red"))
        assert.is_false(_G.onAnalyserAction_3({ color = "Red" }) == true)
        assert.is_true(same(before, A.sides.mine.custom.cards))
        assert.are.equal(A.STALE_PLAY, writes["engineAnalyserStatus.text"])
    end)

    it("S6. Keep this counter: the cover goes, the old work is usable, one line says so; unfit swaps hidden", function()
        stub_link(true)
        local old = cards_of("sigrith")
        -- X: a card the old deck holds; Z: one it holds twice or more; W, V: two pool cards it holds none of
        local x, z = nil, nil
        for name, n in pairs(old) do
            if n >= 2 and z == nil then
                z = name
            elseif x == nil then
                x = name
            end
        end
        assert.is_truthy(x and z)
        local free = {}
        for _, rank in ipairs({ "basic", "elite", "unique" }) do
            for _, e in ipairs(A._wb().pool("sigrith", rank)) do
                if not old[e.name] and #free < 2 then
                    free[#free + 1] = e.name
                end
            end
        end
        assert.are.equal(2, #free)
        local w, vv = free[1], free[2]
        workshop_with("sigrith", DeckBuild.copy_cards(old))
        assert.is_true(A.analyse("Red"))
        local fits = { out = { name = x, n = 1 }, ["in"] = { name = vv, n = 1 } }
        local unfit = { out = { name = z, n = old[z] }, ["in"] = { name = vv, n = 1 } }
        local cand = answer(nil, { fits, unfit })
        -- the new deck: one copy of Z out, one W in (the same size, legal)
        local new = DeckBuild.copy_cards(old)
        new[z] = new[z] - 1
        new[w] = 1
        assert.is_true(A.apply_import(import_of("sigrith", new), nil, "Red"))
        assert.are.equal("stale", A.analysis_state())
        assert.is_true(_G.onAnalyserKeep({ color = "Red" }) ~= false)
        assert.are.equal("kept", A.analysis_state())
        assert.are.equal("false", active("engineAnalyserCover"))
        assert.are.equal("false", active("engineAnalyserAnalyse"))
        assert.are.equal(1, link.asks)
        assert.are.equal("true", active("engineAnalyserMidSub"))
        assert.are.equal(A.KEPT_LINE, writes["engineAnalyserMidSub.text"])
        -- the built counter says it was made for your previous list
        assert.are.equal(A.LINE2_STALE, select(2, A._slot_look(A.sides.counter, "counter_built")))
        -- the swap that still fits shows; the one that does not is hidden
        local sw = A._swaps()
        assert.are.equal(1, #sw)
        assert.are.equal(x, sw[1].out.name)
        assert.are.equal("true", active("engineAnalyserSwapRow_1"))
        assert.are.equal("false", active("engineAnalyserSwapRow_2"))
        -- Play vs Hard: your new deck against the kept counter
        assert.is_nil(A._play_refusal())
        assert.is_true(A.play("hard", "Red"))
        assert.are.equal(1, #plays)
        assert.is_true(same(new, plays[1].mine.cards))
        assert.are.equal(cand.seeker, plays[1].counter.seeker)
        assert.is_true(same(A.built_counter.cards, plays[1].counter.cards))
        -- Apply changes makes the fitting swap only, and that is a change of your deck: the cover again
        assert.is_true(A.apply_changes("Red"))
        assert.are.equal((new[x] or 0) - 1, A.sides.mine.custom.cards[x] or 0)
        assert.are.equal(1, A.sides.mine.custom.cards[vv])
        assert.are.equal("stale", A.analysis_state())
        assert.are.equal("true", active("engineAnalyserCover"))
        -- no swap fits any more: the section says so
        A.sides.mine.custom.cards[x] = nil
        assert.is_true(A.keep_counter("Red"))
        A.agent.analysis.swaps = { unfit }
        A.paint()
        assert.is_nil(A._swaps())
        assert.are.equal(A.KEPT_NO_SWAPS, writes["engineAnalyserSwaps.text"])
    end)

    it(
        "S7. Analyse the new deck: today's flow for it; the old built counter shows meanwhile, then is replaced",
        function()
            stub_link(true)
            workshop_with("sigrith")
            assert.is_true(A.analyse("Red"))
            local cand = answer()
            assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
            assert.are.equal("stale", A.analysis_state())
            assert.is_true(_G.onAnalyserReanalyse({ color = "Red" }) ~= false)
            assert.are.equal("analysed", A.analysis_state())
            assert.are.equal("false", active("engineAnalyserCover"))
            assert.are.equal(2, link.asks)
            assert.are.equal("auric", link.req.seeker)
            assert.is_true(same(cards_of("auric"), link.req.cards))
            assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("Auric", 1, true))
            -- meanwhile: the old built counter, marked as made for your previous list, still picked; the agent updating
            if cand.seeker ~= "auric" then
                assert.is_true(A.built_counter.stale)
                assert.are.equal("built", A.choice_of("counter").kind)
                assert.are.equal(A.LINE2_UPDATING, select(2, A._slot_look(A.sides.counter, "counter_built")))
            end
            -- the first request's late answer changes nothing; the new one replaces the counter
            local before = A.built_counter
            answer(1)
            assert.are.equal(before, A.built_counter)
            assert.is_true(A.building())
            local c2 = answer(2)
            assert.are.equal(c2.seeker, A.built_counter.seeker)
            assert.is_nil(A.built_counter.stale)
            assert.is_false(A.building())
            -- after Keep, a later change and Analyse the new deck work the same way
            assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
            assert.is_true(A.keep_counter("Red"))
            assert.are.equal("kept", A.analysis_state())
            assert.is_true(A.apply_import(import_of("thundersteps"), nil, "Red"))
            assert.are.equal("stale", A.analysis_state())
            assert.are.equal("true", active("engineAnalyserCover"))
            assert.is_true(A.analyse("Red"))
            assert.are.equal(3, link.asks)
            assert.are.equal("thundersteps", link.req.seeker)
        end
    )

    it("S8. a change that ends with the analysed list is not stale; editing the counter makes nothing stale", function()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.analyse("Red"))
        answer()
        -- Edit this deck, nothing changed, USE THIS DECK
        assert.is_true(A.edit_deck("Red"))
        assert.is_true(A.use_build("Red"))
        assert.are.equal("analysed", A.analysis_state())
        assert.are.equal("false", active("engineAnalyserCover"))
        -- the same list imported again
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        assert.are.equal("analysed", A.analysis_state())
        -- away and back
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        assert.are.equal("stale", A.analysis_state())
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        assert.are.equal("analysed", A.analysis_state())
        assert.are.equal("false", active("engineAnalyserCover"))
        assert.are.equal(1, link.asks)
        assert.is_nil(A._play_refusal())
        -- the counter: Build another counter, Edit this counter and USE AS COUNTER
        assert.is_true(A.another_counter("Red"))
        assert.are.equal("analysed", A.analysis_state())
        assert.is_true(A.edit_counter("Red"))
        local b = A.cbuild
        local name = next(b.cards)
        assert.is_true(A._wb().remove(b.cards, name))
        local pool = A._wb().pool(b.seeker, "basic")
        for _, e in ipairs(pool) do
            if not b.cards[e.name] and A._wb().add(b.cards, b.seeker, e.name) then
                break
            end
        end
        assert.is_true(A.use_counter_build("Red"))
        assert.are.equal("analysed", A.analysis_state())
        assert.are.equal("false", active("engineAnalyserCover"))
        assert.are.equal(1, link.asks)
    end)

    it("S9. a deck of the kept counter's own Seeker: stale; kept, Play is refused with the reason", function()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.analyse("Red"))
        local cand = answer()
        assert.are_not.equal("sigrith", cand.seeker)
        assert.is_true(A.apply_import(import_of(cand.seeker), nil, "Red"))
        assert.are.equal("stale", A.analysis_state())
        assert.are.equal("true", active("engineAnalyserCover"))
        assert.is_true(A.keep_counter("Red"))
        assert.are.equal(A.KEPT_SAME_SEEKER, A._play_refusal())
        assert.is_false(A.play("hard", "Red"))
        assert.are.equal(0, #plays)
    end)

    it("S10. an answer in flight when your deck changes never paints the new state", function()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.analyse("Red"))
        assert.is_true(A.building())
        local cancels = link.cancels
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        assert.are.equal("stale", A.analysis_state())
        -- the request was cancelled: no pulse, the ready-made list with the reason
        assert.is_true(link.cancels > cancels)
        assert.is_false(A.building())
        assert.is_false(A._pulse_on)
        assert.is_truthy(({ community = true, ranked = true })[A.choice_of("counter").kind])
        assert.are.equal(A.BUILD_STOPPED, A.sides.counter.status)
        -- its late answer changes nothing (covered, kept, or analysed again)
        answer(1, { { out = { name = "x", n = 1 }, ["in"] = { name = "y", n = 1 } } })
        assert.is_nil(A.built_counter)
        assert.is_nil(A.agent.analysis)
        assert.is_true(A.analyse("Red"))
        answer(1)
        assert.is_nil(A.built_counter)
        assert.is_true(A.building())
        answer(2)
        assert.is_table(A.built_counter)
        assert.are.equal("auric", A.analysed.seeker)
        -- a counter builder open when your deck changes is closed, said in one line
        assert.is_true(A.edit_counter("Red"))
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        assert.is_nil(A.cbuild)
        assert.are.equal(A.STALE_EDIT_DROPPED, A.sides.counter.status)
    end)

    it("S11. close and open keep the state: stale stays covered, nothing is asked", function()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.analyse("Red"))
        answer()
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        A.close(true)
        A.open("Red")
        assert.are.equal("stale", A.analysis_state())
        assert.are.equal("true", active("engineAnalyserCover"))
        assert.are.equal(1, link.asks)
        assert.is_true(A.keep_counter("Red"))
        A.close(true)
        A.open("Red")
        assert.are.equal("kept", A.analysis_state())
        assert.are.equal("false", active("engineAnalyserCover"))
        assert.are.equal(1, link.asks)
        -- a request cancelled by the change (no answer held): a reopen asks nothing either, covered or kept
        A.close(true)
        A.reset()
        stub_link(true)
        workshop_with("sigrith")
        assert.is_true(A.analyse("Red"))
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        assert.is_false(A._agent_held())
        A.close(true)
        A.open("Red")
        assert.are.equal("stale", A.analysis_state())
        assert.are.equal(1, link.asks)
        assert.is_true(A.keep_counter("Red"))
        A.close(true)
        A.open("Red")
        assert.are.equal(1, link.asks)
        -- back to the analysed list (the answer never came): a reopen asks again, as before S416
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        assert.are.equal("analysed", A.analysis_state())
        A.close(true)
        A.open("Red")
        assert.are.equal(2, link.asks)
    end)
end)
