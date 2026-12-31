-- S414 (owner, 2026-12-30, the Deck Workshop's second review): lua/analyser_ui.lua, lua/workshop_analysis.lua,
-- lua/agent_link.lua.
--   A. The analysis column: the chips and the three text blocks went. Under the charts: FINDINGS, ONE row of icons
--      (the computed strengths, the computed openings, the agent), ONE detail area. An icon's hover says
--      "<Label>: press to see details" (declared, above it); a press shows its text below and a second press hides
--      it. Nothing is selected on a new deck: a short hint. The agent's icon pulses while it reads the deck, shows
--      its view when answered (selected by itself when nothing else is), and is dimmed with the reason when there is
--      no agent. The suggested changes and Apply changes stay in sight. The sections stand A.MID_GAP apart.
--   B. The counter column: the Seeker header and the icon row's words, and the badge row and WHY THIS COUNTER, stand
--      A.HEAD_GAP apart; the rest as before (A.BLOCK_GAP).
--   C. Counter edits and the agent: Edit this counter is locked while counter work is pending (a builder open on the
--      counter then is closed, said in one line); a new counter from the agent always replaces the built one; the
--      next request carries the player's edits (added / removed, with copies, against the list they were made on).
-- Real modules throughout (the shipped lists, WorkshopBuild / WorkshopAnalysis / WorkshopCounter, DecksUI, Setup);
-- stubbed: the table furniture and, except in C6, the agent link.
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
local W = WorkshopAnalysis
local AL = AgentLink
local C = DecksUI.COLOR

local writes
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

---The agent link: the Workshop's request (its on_state kept in link.cb, every request in link.reqs).
local function stub_link(paired)
    link = { asks = 0, reqs = {} }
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
    stub(_G, "printToAll", function() end)
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    record()
    D.reset()
    A.close(true)
    A.reset()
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

local function workshop_with(key)
    A.open("Red")
    assert.is_true(A.apply_import(import_of(key), nil, "Red"))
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

---The analysis column's XML (up to the counter column).
local function mid_xml()
    local xml = A.get_xml()
    local a = xml:find('<Panel id="engineAnalyserCol_Mid"', 1, true)
    local b = xml:find('<Panel id="engineAnalyserCol_Counter"', 1, true)
    assert.is_truthy(a and b and b > a)
    return xml:sub(a, b - 1), xml
end

---The lines a text takes when wrapped at word boundaries, `cpl` characters a line (each "\n" starts a line).
local function wrapped(text, cpl)
    local n = 0
    for para in (text .. "\n"):gmatch("(.-)\n") do
        local len = 0
        local lines = 1
        for word in para:gmatch("%S+") do
            local add = (len == 0) and #word or (len + 1 + #word)
            if add > cpl and len > 0 then
                lines = lines + 1
                len = #word
            else
                len = add
            end
        end
        n = n + lines
    end
    return n
end

---A text of `n` characters made of words (the worst case of a bound: as long as allowed).
local function words(n, seed)
    local out = {}
    local i = 0
    while #table.concat(out, " ") < n do
        i = i + 1
        out[#out + 1] = (seed or "word") .. string.rep("x", i % 5)
    end
    return table.concat(out, " "):sub(1, n)
end

---The connector's own bound (scripts/agent_bridge/workshop.py), read from the file so a change there is seen here.
local function py_limit(name)
    local f = assert(io.open("scripts/agent_bridge/workshop.py", "r"))
    local src = f:read("*a")
    f:close()
    local v = src:match("\n" .. name .. " = (%d+)") or src:match(", " .. name .. " = %d+, (%d+)")
    if not v then
        -- "A, B = 1, 2" style
        local names, vals = src:match("\n([%w_, ]*" .. name .. "[%w_, ]*) = ([%d, ]+)")
        local k = 0
        for nm in (names or ""):gmatch("[%w_]+") do
            k = k + 1
            if nm == name then
                local j = 0
                for d in vals:gmatch("%d+") do
                    j = j + 1
                    if j == k then
                        v = d
                    end
                end
            end
        end
    end
    return assert(tonumber(v), name)
end

---The finding slots' kinds: 1-2 strengths, 3-4 openings, 5 the agent.
local KIND = { "strong", "strong", "open", "open", "agent" }

-- =====================================================================================================================
describe("S414 A: FINDINGS, one row of icons and one detail area", function()
    it(
        "A1. declared: no chips, no text blocks; FINDINGS; per slot a tooltip per label, above it, press handler",
        function()
            local mx = mid_xml()
            for _, gone in ipairs({
                "engineAnalyserChip_",
                "engineAnalyserWellHead",
                "engineAnalyserOpenHead",
                "engineAnalyserAgentHead",
                "engineAnalyserAgentComment",
                "engineAnalyserAgentState",
                "engineAnalyserWell_",
                "engineAnalyserOpen_",
                "engineAnalyserApplyWhy",
                "WHAT THIS DECK DOES WELL",
                "WHERE IT IS OPEN",
                "THE AGENT'S VIEW",
            }) do
                assert.is_nil(mx:find(gone, 1, true), gone)
            end
            assert.is_nil(A.CHIPS)
            assert.is_truthy(tag_of(mx, "engineAnalyserFindHead"):find('text="FINDINGS"', 1, true))
            local labels = W.finding_labels()
            -- every strength class and every opening the counter rules can name has its declared hover text
            assert.are.equal(#W.CLASS_ORDER, #labels.strong)
            assert.is_true(#labels.open >= 10)
            for k = 1, 4 do
                local slot = tag_of(mx, "engineAnalyserFind_" .. k)
                assert.is_truthy(slot:find('active="false"', 1, true), k)
                for j, label in ipairs(labels[KIND[k]]) do
                    local t = tag_of(mx, "engineAnalyserFindTip_" .. k .. "_" .. j)
                    assert.is_truthy(t:find('tooltip="' .. A.finding_tip(label) .. '"', 1, true), label)
                    assert.is_truthy(t:find('tooltipPosition="Above"', 1, true), label)
                    assert.is_truthy(t:find('onClick="onAnalyserFinding_' .. k .. '"', 1, true), label)
                    assert.is_truthy(t:find('active="false"', 1, true), label)
                end
            end
            assert.are.equal("Healing: press to see details", A.finding_tip(W.CLASS_LABEL.heal))
            assert.are.equal("Area-damage cards: press to see details", A.finding_tip("area-damage cards"))
            assert.is_truthy(mx:find('tooltip="Healing: press to see details"', 1, true))
            assert.is_truthy(mx:find('tooltip="Area-damage cards: press to see details"', 1, true))
            -- the agent: a hover text per state; the dimmed ones take no press
            for _, st in ipairs(A.AGENT_STATES) do
                local t = tag_of(mx, "engineAnalyserFindTip_5_" .. st)
                assert.is_truthy(t:find('tooltip="' .. A.AGENT_TIPS[st] .. '"', 1, true), st)
                assert.is_truthy(t:find('tooltipPosition="Above"', 1, true), st)
                -- AMENDED S420 (owner, 2026-12-30): unpaired takes a press too (its detail says what it needs)
                local live = st == "reading" or st == "answered" or st == "unpaired"
                assert.are.equal(live, t:find('onClick="onAnalyserFinding_5"', 1, true) ~= nil, st)
            end
            assert.are.equal("The agent is reading your deck...", A.AGENT_TIPS.reading)
            assert.are.equal("The agent's view: press to see details", A.AGENT_TIPS.answered)
            for k = 1, 5 do
                assert.are.equal("function", type(_G["onAnalyserFinding_" .. k]), k)
            end
            -- the pictures from one table: "+" and "!" for now, the agent the Built counter's Strategist picture
            assert.are.equal("+", A.FINDING_ICONS.strong.glyph)
            assert.are.equal("!", A.FINDING_ICONS.open.glyph)
            assert.are.equal(D.ICONS.counter_built.image, A.FINDING_ICONS.agent.image)
            assert.is_truthy(tag_of(mx, "engineAnalyserFindGlyph_1"):find('text="+"', 1, true))
            assert.is_truthy(tag_of(mx, "engineAnalyserFindGlyph_3"):find('text="!"', 1, true))
            local img = tag_of(mx, "engineAnalyserFindImg_5")
            assert.is_truthy(img:find('image="' .. D.ICONS.counter_built.image .. '"', 1, true))
            -- the captions are single words
            assert.are.same({ strong = "strong", open = "weak", agent = "AI analysis" }, A.FIND_CAPTION)
            assert.is_truthy(tag_of(mx, "engineAnalyserFindCap_strong"):find('text="strong"', 1, true))
            assert.is_truthy(tag_of(mx, "engineAnalyserFindCap_open"):find('text="weak"', 1, true))
            -- the detail area's hint and the suggested-changes line with Apply changes
            assert.are.equal("Press an icon to see what we found.", A.DETAIL_HINT)
            assert.is_truthy(tag_of(mx, "engineAnalyserDetailHint"):find('text="' .. A.DETAIL_HINT .. '"', 1, true))
            assert.is_truthy(tag_of(mx, "engineAnalyserSwaps"):find('text="' .. A.NO_SWAPS .. '"', 1, true))
        end
    )

    it("A2. the sections: in order down the column, MID_GAP (>= 16) apart; their parts inside them", function()
        local mx = mid_xml()
        local blocks = A.mid_blocks()
        local by = {}
        for _, b in ipairs(blocks) do
            by[b.name] = b
        end
        local order = { "charts", "findings", "detail", "swaps", "play" }
        assert.is_true(A.MID_GAP >= 16)
        for k, name in ipairs(order) do
            local b = blocks[k]
            assert.are.equal(name, b.name)
            assert.is_true(b.x >= 0 and b.x + b.w <= A.COL_W.mid, name)
            if k > 1 then
                local prev = blocks[k - 1]
                assert.is_true(prev.y + prev.h + A.MID_GAP <= b.y, prev.name .. " / " .. name)
            end
        end
        assert.is_true(blocks[#blocks].y + blocks[#blocks].h <= A.COL_H)
        local function inside(r, b, what)
            assert.is_true(r.y >= b.y and r.y + r.h <= b.y + b.h, what .. " in " .. b.name .. " (y)")
            assert.is_true(r.x >= b.x and r.x + r.w <= b.x + b.w, what .. " in " .. b.name .. " (x)")
        end
        for id, name in pairs({
            engineAnalyserDeckLine = "charts",
            engineAnalyserTypeN_4 = "charts",
            engineAnalyserFindHead = "findings",
            engineAnalyserFindCap_strong = "findings",
            engineAnalyserFindCap_open = "findings",
            engineAnalyserDetailBox = "detail",
            engineAnalyserDetailScroll = "detail",
            engineAnalyserSwapRow_1 = "swaps",
            engineAnalyserSwapRow_4 = "swaps",
            engineAnalyserDetailHint = "detail",
            engineAnalyserSwaps = "swaps",
            engineAnalyserAction_3 = "swaps",
            engineAnalyserAction_2 = "play",
            engineAnalyserStatus = "play",
        }) do
            inside(rect(tag_of(mx, id)), by[name], id)
        end
        -- the echo curve's chart panel (no id: the one at y 106) ends in the charts' block
        local chart = mx:match('<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="%d+ %-106"[^>]*>')
        inside(rect(chart), by.charts, "echo curve")
        -- the fullest row (two strengths, two openings, the agent) and its captions: inside the findings' block,
        -- below the heading, the groups apart
        local lay = A.find_layout({ strong = 2, open = 2 })
        local head = rect(tag_of(mx, "engineAnalyserFindHead"))
        for k = 1, 5 do
            local r = lay.slots[k]
            assert.is_truthy(r, k)
            inside(r, by.findings, "slot " .. k)
            assert.is_true(head.y + head.h <= r.y, k)
            if k > 1 then
                assert.is_true(lay.slots[k - 1].x + lay.slots[k - 1].w <= r.x, k)
            end
        end
        assert.is_true(lay.slots[2].x + lay.slots[2].w + A.FIND_GROUP_GAP <= lay.slots[3].x)
        assert.is_true(lay.slots[4].x + lay.slots[4].w + A.FIND_GROUP_GAP <= lay.slots[5].x)
        for _, g in ipairs({ "strong", "open" }) do
            local cap = lay.caps[g]
            inside(cap, by.findings, g)
            assert.is_true(lay.slots[1].y + lay.slots[1].h <= cap.y, g)
        end
        -- the detail text's box inside the detail area
        local box, text = rect(tag_of(mx, "engineAnalyserDetailBox")), rect(tag_of(mx, "engineAnalyserDetailScroll"))
        assert.is_true(text.x >= box.x and text.x + text.w <= box.x + box.w)
        assert.is_true(text.y >= box.y and text.y + text.h <= box.y + box.h)
        assert.is_truthy(tag_of(mx, "engineAnalyserDetail"):find('fontSize="' .. A.DETAIL_FONT .. '"', 1, true))
    end)

    it(
        "A3. a new deck: its strengths and openings in a row, the agent after them; nothing selected, the hint",
        function()
            stub_link(false)
            workshop_with("auric")
            local f = A.findings()
            assert.are.equal(2, #f.strong)
            assert.are.equal(2, #f.open)
            local an = A.analysis
            -- the same data and sentences as WorkshopAnalysis's notes
            local strong, rules = W.strong_classes(an), W.open_rules(an)
            local notes = W.notes(an, strong, rules)
            for k = 1, 2 do
                assert.are.equal(W.CLASS_LABEL[strong[k].cl], f.strong[k].label)
                assert.are.equal(notes.well[k], f.strong[k].line)
                assert.are.equal(W.answer_noun(rules[k].rule.counter), f.open[k].label)
                assert.are.equal(notes.open[k], f.open[k].line)
            end
            local lay = A.find_layout()
            local labels = W.finding_labels()
            for k = 1, 5 do
                assert.are.equal("true", writes["engineAnalyserFind_" .. k .. ".active"], k)
                assert.are.equal(
                    lay.slots[k].x .. " -" .. lay.slots[k].y,
                    writes["engineAnalyserFind_" .. k .. ".offsetXY"]
                )
            end
            for k = 1, 4 do
                local item = f[KIND[k]][(k - 1) % 2 + 1]
                for j, label in ipairs(labels[KIND[k]]) do
                    assert.are.equal(
                        (label == item.label) and "true" or "false",
                        writes["engineAnalyserFindTip_" .. k .. "_" .. j .. ".active"],
                        k .. " " .. label
                    )
                end
            end
            -- not selected: the groups' colours, dimmed; the hint
            assert.is_nil(A.selected)
            assert.are.equal(A.ring_color("strong", false), writes["engineAnalyserFind_1.color"])
            assert.are.equal(A.ring_color("open", false), writes["engineAnalyserFind_3.color"])
            assert.are_not.equal(A.ring_color("strong", false), A.ring_color("open", false))
            assert.are.equal(C.gold, A.ring_color("strong", true))
            assert.are.equal(C.red, A.ring_color("open", true))
            assert.are.equal("true", writes["engineAnalyserDetailHint.active"])
            assert.are.equal("false", writes["engineAnalyserDetail.active"])
            assert.are.equal("true", writes["engineAnalyserFindCap_strong.active"])
            assert.are.equal("true", writes["engineAnalyserFindCap_open.active"])
            -- no agent: dimmed, saying why; AMENDED S420 (owner, 2026-12-30): pressable, its detail the greyed
            -- notice of what it needs (was: not pressable)
            assert.are.equal("unpaired", A.agent_status())
            assert.are.equal("true", writes["engineAnalyserFindTip_5_unpaired.active"])
            assert.are.equal("false", writes["engineAnalyserFindTip_5_reading.active"])
            assert.are.equal("false", writes["engineAnalyserFindTip_5_answered.active"])
            assert.is_true(A.select_finding(5, "Red"))
            assert.are.equal(A.AGENT_UNPAIRED_DETAIL, writes["engineAnalyserDetail.text"])
            assert.is_true(A.select_finding(5, "Red"))
            assert.is_nil(A.selected)
        end
    )

    it("A4. a press shows its line, another press elsewhere moves it, the same press again hides it", function()
        stub_link(false)
        workshop_with("auric")
        local f = A.findings()
        _G.onAnalyserFinding_1({ color = "Red" })
        assert.are.equal(1, A.selected)
        assert.are.equal("true", writes["engineAnalyserDetail.active"])
        assert.are.equal("false", writes["engineAnalyserDetailHint.active"])
        assert.are.equal(f.strong[1].line, writes["engineAnalyserDetail.text"])
        assert.is_truthy(f.strong[1].line:find("^Heavy on "))
        assert.are.equal(C.gold, writes["engineAnalyserFind_1.color"])
        _G.onAnalyserFinding_4({ color = "Red" })
        assert.are.equal(4, A.selected)
        assert.are.equal(f.open[2].line, writes["engineAnalyserDetail.text"])
        assert.is_truthy(f.open[2].line:find("may be open to", 1, true))
        assert.are.equal(A.ring_color("strong", false), writes["engineAnalyserFind_1.color"])
        assert.are.equal(C.red, writes["engineAnalyserFind_4.color"])
        _G.onAnalyserFinding_4({ color = "Red" })
        assert.is_nil(A.selected)
        assert.are.equal("true", writes["engineAnalyserDetailHint.active"])
        assert.are.equal("false", writes["engineAnalyserDetail.active"])
        assert.are.equal(A.ring_color("open", false), writes["engineAnalyserFind_4.color"])
        -- a new deck clears the selection
        _G.onAnalyserFinding_2({ color = "Red" })
        assert.are.equal(2, A.selected)
        assert.is_true(A.apply_import(import_of("liena"), nil, "Red"))
        assert.is_nil(A.selected)
        assert.are.equal("true", writes["engineAnalyserDetailHint.active"])
    end)

    it("A5. fewer findings: the missing slots hidden, the row closed up, an empty group's caption hidden", function()
        stub_link(false)
        workshop_with("sigrith")
        local f = A.findings()
        assert.are.equal(1, #f.strong)
        assert.are.equal(2, #f.open)
        assert.are.equal("true", writes["engineAnalyserFind_1.active"])
        assert.are.equal("false", writes["engineAnalyserFind_2.active"])
        assert.is_false(A.select_finding(2, "Red"))
        local lay = A.find_layout()
        assert.is_nil(lay.slots[2])
        assert.are.equal(lay.slots[1].x + lay.slots[1].w + A.FIND_GROUP_GAP, lay.slots[3].x)
        assert.are.equal(lay.slots[3].x .. " -" .. lay.slots[3].y, writes["engineAnalyserFind_3.offsetXY"])
        -- no opening at all: its caption goes, the agent follows the strengths
        local none = A.find_layout({ strong = 1, open = 0 })
        assert.is_nil(none.slots[3])
        assert.is_nil(none.caps.open)
        assert.are.equal(none.slots[1].x + none.slots[1].w + A.FIND_GROUP_GAP, none.slots[5].x)
    end)

    it("A6. the agent: pulsing and 'reading' while asked; answered: its view, selected when nothing was", function()
        stub_link(true)
        workshop_with("auric")
        assert.is_true(A.building())
        assert.are.equal("reading", A.agent_status())
        assert.are.equal("true", writes["engineAnalyserFindTip_5_reading.active"])
        assert.are.equal("false", writes["engineAnalyserFindTip_5_unpaired.active"])
        assert.are.equal(C.blue, A.ring_color("agent", true))
        -- AMENDED S417 (owner, 2026-12-30: the icons "only shine"): the agent's picture no longer grows and shrinks
        -- with the Built counter (was A._paint_pulse); it keeps its declared size and shines (spec/s417_shine_spec)
        assert.is_true(A._pulse_on)
        assert.is_nil(A._paint_pulse) -- AMENDED S417
        assert.is_nil(writes["engineAnalyserFindImg_5.width"]) -- AMENDED S417
        assert.is_truthy(A.get_xml():find('id="engineAnalyserShine_Agent"', 1, true)) -- AMENDED S417
        -- pressed while it reads: one line (and the link's own state line when it has one)
        assert.is_true(A.select_finding(5, "Red"))
        assert.is_truthy(writes["engineAnalyserDetail.text"]:find("^" .. A.AGENT_READING_DETAIL:gsub("%.", "%%.")))
        assert.is_true(A.select_finding(5, "Red"))
        assert.is_nil(A.selected)
        -- the answer, nothing selected: the agent's icon is selected by itself and its view shown
        local cand = link.req.candidates[1]
        link.cb("done", {
            analysis = {
                well = { "Fast units.", "A good curve." },
                open = { "One swift." },
                comment = "A sturdy list.",
            },
            counter = { seeker = cand.seeker, cards = DeckBuild.copy_cards(cand.cards), based_on = 1, why = {} },
        })
        assert.is_false(A.building())
        assert.are.equal("answered", A.agent_status())
        assert.are.equal("true", writes["engineAnalyserFindTip_5_answered.active"])
        assert.are.equal("false", writes["engineAnalyserFindTip_5_reading.active"])
        assert.are.equal(5, A.selected)
        assert.are.equal(C.blue, writes["engineAnalyserFind_5.color"])
        assert.are.equal(
            "Does well: Fast units.\nA good curve.\nWeak: One swift.\nA sturdy list.",
            writes["engineAnalyserDetail.text"]
        )
        assert.are.equal(A.agent_detail(), writes["engineAnalyserDetail.text"])
        -- the player's own selection is left alone by an answer
        A.close(true)
        A.reset()
        stub_link(true)
        workshop_with("auric")
        assert.is_true(A.select_finding(3, "Red"))
        link.cb("done", { analysis = { well = {}, open = {}, comment = "c" } })
        assert.are.equal(3, A.selected)
        assert.are.equal(A.findings().open[1].line, writes["engineAnalyserDetail.text"])
        assert.is_true(A.select_finding(5, "Red"))
        assert.are.equal("c", writes["engineAnalyserDetail.text"])
        -- an answer with no view of the deck: one plain line
        A.agent.analysis = { well = {}, open = {}, comment = "" }
        assert.are.equal(A.AGENT_NO_VIEW, A.agent_detail())
    end)

    it("A7. no agent after all: failed or refused dims it, with the reason, and takes no press", function()
        for _, st in ipairs({ "failed", "refused" }) do
            A.close(true)
            A.reset()
            stub_link(true)
            workshop_with("auric")
            link.cb(st, { reason = "failed", why = { "x" } })
            assert.are.equal("failed", A.agent_status(), st)
            assert.are.equal("true", writes["engineAnalyserFindTip_5_failed.active"], st)
            assert.are.equal("false", writes["engineAnalyserFindTip_5_reading.active"], st)
            assert.are.equal(A.ring_color("agent", false, true), writes["engineAnalyserFind_5.color"], st)
            assert.is_false(A.select_finding(5, "Red"), st)
        end
        -- a link that drops the pairing: not paired
        A.close(true)
        A.reset()
        stub_link(true)
        workshop_with("auric")
        link.cb("failed", { reason = "not_paired" })
        assert.are.equal("unpaired", A.agent_status())
    end)

    it("A8. the agent's view fits the detail area for the connector's longest answer", function()
        -- the bounds the connector enforces (workshop.py) and the mod keeps (AgentLink._workshop_done_data)
        local line_max, lines_max, comment_max = py_limit("LINE_MAX"), py_limit("LINES_MAX"), py_limit("COMMENT_MAX")
        assert.are.same({ 90, 2, 240 }, { line_max, lines_max, comment_max })
        stub_link(true)
        workshop_with("auric")
        local well, open = {}, {}
        for k = 1, lines_max do
            well[k] = words(line_max, "well" .. k)
            open[k] = words(line_max, "open" .. k)
        end
        link.cb("done", { analysis = { well = well, open = open, comment = words(comment_max, "say") } })
        local text = A.agent_detail()
        assert.are.equal(text, writes["engineAnalyserDetail.text"])
        -- (owner, 2026-12-30: "smaller and scrollable") the text scrolls in its box: the scrolled layout is written
        -- as tall as the text needs, so the longest answer is all there, by scrolling
        local box = rect(tag_of(mid_xml(), "engineAnalyserDetailScroll"))
        local lines = wrapped(text, A.DETAIL_CPL)
        local tall = tonumber(writes["engineAnalyserDetailLay.height"])
        assert.is_true(lines * A.DETAIL_LINE <= tall, lines .. " lines in " .. tostring(tall))
        assert.is_true(tall > box.h) -- it scrolls
        assert.are.equal(box.h, A._detail_height("One short line."))
        -- the characters a line takes: a cautious width for the font (0.55 of its size a character)
        assert.is_true(A.DETAIL_CPL * A.DETAIL_FONT * 0.55 <= box.w)
        assert.is_true(A.DETAIL_LINE >= math.ceil(A.DETAIL_FONT * 1.25))
        -- nothing cut: every word of the answer is in it
        for k = 1, lines_max do
            assert.is_truthy(text:find(well[k], 1, true))
            assert.is_truthy(text:find(open[k], 1, true))
        end
    end)

    it("A9. the suggested changes and Apply changes stay in sight; the request is sent as before", function()
        stub_link(true)
        workshop_with("auric")
        local req = link.req
        local keys = {}
        for k in pairs(req) do
            keys[#keys + 1] = k
        end
        table.sort(keys)
        assert.are.same({ "analysis", "candidates", "cards", "seeker", "version" }, keys)
        assert.are.equal(A.analysis, req.analysis)
        assert.is_truthy(req.analysis.lines and req.analysis.notes and req.analysis.measures)
        local cards = A.sides.mine.custom.cards
        local out_name = next(cards)
        local in_name = nil
        for _, e in ipairs(WorkshopBuild.pool("auric", "basic")) do
            if not cards[e.name] then
                in_name = e.name
                break
            end
        end
        link.cb("done", {
            analysis = {
                well = {},
                open = {},
                comment = "",
                swaps = {
                    { out = { out_name, 1, name = out_name, n = 1 }, ["in"] = { in_name, 1, name = in_name, n = 1 } },
                },
            },
        })
        assert.are.equal(
            "Suggested changes: out 1 " .. out_name .. ", in 1 " .. in_name,
            writes["engineAnalyserSwaps.text"]
        )
        assert.are.equal("true", writes["engineAnalyserAction_3.interactable"])
        -- (owner, 2026-12-30: "suggested changes section is not visible at all. Maybe we add icons for it too") its
        -- own heading, and one row a swap with an out mark and an in mark; the one-line form hides behind the rows
        local mx = mid_xml()
        assert.is_truthy(mx:find('text="' .. A.SWAPS_HEAD .. '"', 1, true))
        assert.is_truthy(tag_of(mx, "engineAnalyserSwapRow_1"):find('active="false"', 1, true))
        assert.is_truthy(mx:find('color="#8C3B3B"><Text[^>]*text="%-"'))
        assert.is_truthy(mx:find('color="#3E7A4A"><Text[^>]*text="%+"'))
        -- (owner: "an arrow or some symbol between the two to indicate what replaces what")
        assert.is_truthy(tag_of(mx, "engineAnalyserSwapArrow_1"))
        assert.are.equal(A.SWAP_ARROW, writes["engineAnalyserSwapArrow_1.text"])
        assert.are.equal("true", writes["engineAnalyserSwapRow_1.active"])
        assert.are.equal("false", writes["engineAnalyserSwapRow_2.active"])
        assert.are.equal("1 " .. D.plain(out_name, A.SWAP_NAME_CHARS), writes["engineAnalyserSwapOut_1.text"])
        assert.are.equal("1 " .. D.plain(in_name, A.SWAP_NAME_CHARS), writes["engineAnalyserSwapIn_1.text"])
        assert.are.equal("false", writes["engineAnalyserSwaps.active"])
        -- the agent icon carries its own caption
        assert.are.equal("AI analysis", A.FIND_CAPTION.agent)
        assert.is_truthy(tag_of(mx, "engineAnalyserFindCap_agent"):find('text="AI analysis"', 1, true))
        local lay = A.find_layout()
        local slot = lay.slots[#A.FIND_SLOTS]
        assert.is_true(lay.caps.agent.x <= slot.x and lay.caps.agent.x + lay.caps.agent.w >= slot.x + slot.w)
        -- in the notes panel, not behind an icon
        assert.are.equal("true", writes["engineAnalyserNotes.active"])
        assert.are.equal(5, A.selected)
    end)
end)

-- =====================================================================================================================
describe("S414 B: the counter column's rows stand further apart", function()
    it("B1. header to the icon row's words, and the badge row to WHY THIS COUNTER: HEAD_GAP (>= 20)", function()
        local xml = A.get_xml()
        local a = xml:find('<Panel id="engineAnalyserCol_Counter"', 1, true)
        local cx = xml:sub(a, xml:find('<Panel id="engineAnalyserBuild"', 1, true) - 1)
        assert.is_true(A.HEAD_GAP >= 20)
        local blocks = A.counter_blocks()
        local by = {}
        for _, b in ipairs(blocks) do
            by[b.name] = b
        end
        assert.is_true(by.header.y + by.header.h + A.HEAD_GAP <= by.icons.y)
        assert.is_true(by.badges.y + by.badges.h + A.HEAD_GAP <= by.why.y)
        -- declared: the portrait and title's bottom to the header words; the badges' bottom to WHY THIS COUNTER
        local portrait =
            rect(cx:match('<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="14 %-12"[^>]*>'))
        local hint = rect(tag_of(cx, "engineAnalyserHint_Counter"))
        local tuned = rect(tag_of(cx, "engineAnalyserHeadTuned"))
        local lists = rect(tag_of(cx, "engineAnalyserHeadLists"))
        local bottom = math.max(portrait.y + portrait.h, hint.y + hint.h)
        assert.is_true(bottom + 20 <= tuned.y and bottom + 20 <= lists.y)
        local badges = rect(tag_of(cx, "engineAnalyserBadges_Counter"))
        local head = rect(tag_of(cx, "engineAnalyserWhyHead"))
        local another = rect(tag_of(cx, "engineAnalyserAction_4"))
        assert.is_true(badges.y + badges.h + 20 <= head.y)
        assert.is_true(badges.y + badges.h + 20 <= another.y)
        -- the rest at least BLOCK_GAP apart, the wall's four rows kept, all inside the column
        for k = 2, #blocks do
            assert.is_true(blocks[k - 1].y + blocks[k - 1].h + A.BLOCK_GAP <= blocks[k].y, blocks[k].name)
        end
        assert.are.equal(28, A.SLOTS_COUNTER)
        assert.is_true(blocks[#blocks].y + blocks[#blocks].h <= A.COL_H)
        -- the why lines: the three longest (90 characters) fit their box at its font
        -- (owner, 2026-12-30: the rows moved lower; the room is the why box's) three lines show and the rest
        -- scrolls: the scrolled layout is as tall as the three longest lines need
        local why = rect(tag_of(cx, "engineAnalyserWhyScroll"))
        local long = { words(90, "why"), words(90, "why"), words(90, "why") }
        local need = 3 * wrapped(long[1], A.WHY_CPL) * A.WHY_LINE
        assert.is_true(need <= A._why_height(long), need .. " in " .. A._why_height(long))
        assert.is_true(3 * A.WHY_LINE <= why.h)
        assert.are.equal(why.h, A._why_height({ "One short line." }))
        assert.is_true(A.WHY_CPL * 11 * 0.55 <= why.w)
        assert.is_true(A.WHY_LINE >= 13)
    end)
end)

-- =====================================================================================================================
describe("S414 C: counter edits and the agent", function()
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
            assert.is_true(A.open_pool(r, "Red"))
            for j = 1, A.POOL_SLOTS do
                local e = A._pool_rows[j]
                if e and not avoid[e.name] then
                    while DeckBuild.total(A.cbuild.cards) < total and A.pool_click("engineAnalyserPool_" .. j, "Red") do
                        added[e.name] = (added[e.name] or 0) + 1
                    end
                end
            end
        end
        return added
    end

    ---A shipped Seeker other than the given ones.
    local function other_than(...)
        local skip = {}
        for _, k in ipairs({ ... }) do
            skip[k] = true
        end
        for _, k in ipairs(A.SEEKERS) do
            if not skip[k] and DeckBuild.lists_for(k).community[1] then
                return k
            end
        end
    end

    local function agent_counter()
        local cand = link.req.candidates[1]
        return { seeker = cand.seeker, cards = DeckBuild.copy_cards(cand.cards), based_on = 1, why = { "w1" } }
    end

    ---The agent's counter in, then edited: the first card (by name) taken out, others added from the pool.
    local function edited_counter()
        stub_link(true)
        workshop_with("sigrith")
        link.cb("done", { counter = agent_counter() })
        local base = DeckBuild.copy_cards(A.built_counter.cards)
        assert.is_true(A.edit_counter("Red"))
        local names = {}
        for name in pairs(base) do
            names[#names + 1] = name
        end
        table.sort(names)
        local gone = names[1]
        while tile_of(gone) do
            assert.is_true(A.tile_click("engineAnalyserTile_" .. tile_of(gone), "Red"))
        end
        local added = add_until(DeckBuild.total(base), base)
        assert.is_truthy(next(added))
        assert.is_true(A.use_build("Red"))
        assert.is_true(A.built_counter.edited)
        return base, gone, added
    end

    it(
        "C1. while the agent builds the first counter: Edit this counter greyed, its reason on hover and on press",
        function()
            local _, xml = mid_xml()
            local lock = tag_of(xml, "engineAnalyserEditLock")
            assert.is_truthy(lock:find('active="false"', 1, true))
            assert.is_truthy(lock:find('tooltip="' .. A.EDIT_LOCKED_TIP .. '"', 1, true))
            local edit = rect(tag_of(xml, "engineAnalyserEditCounter"))
            assert.are.same(
                { edit.x, edit.y, edit.w, edit.h },
                { rect(lock).x, rect(lock).y, rect(lock).w, rect(lock).h }
            )
            stub_link(true)
            workshop_with("sigrith")
            assert.is_true(A.counter_work_pending())
            -- a ready-made list picked while it builds: shown, but not editable until the agent is done
            local n = A.icon_available("counter", "mstats") and 2 or 3
            assert.is_true(A.click_icon("counter", n, "Red"))
            assert.are.equal("true", writes["engineAnalyserEditCounter.active"])
            assert.are.equal("false", writes["engineAnalyserEditCounter.interactable"])
            assert.are.equal("true", writes["engineAnalyserEditLock.active"])
            assert.is_false(A.edit_counter("Red"))
            assert.is_false(A.counter_editing())
            assert.are.equal(A.EDIT_LOCKED, writes["engineAnalyserStatus_Counter.text"])
            -- done: unlocked
            link.cb("done", { counter = agent_counter() })
            assert.is_false(A.counter_work_pending())
            assert.are.equal("true", writes["engineAnalyserEditCounter.interactable"])
            assert.are.equal("false", writes["engineAnalyserEditLock.active"])
            assert.is_true(A.edit_counter("Red"))
            -- refused or failed ends the work too
            A.close(true)
            A.reset()
            stub_link(true)
            workshop_with("sigrith")
            link.cb("failed", { reason = "failed" })
            assert.is_false(A.counter_work_pending())
            assert.is_true(A.edit_counter("Red"))
        end
    )

    it(
        "C2. the rebuild after a change of your deck locks it too; a builder open on the counter is closed, said",
        function()
            edited_counter()
            assert.is_true(A.edit_counter("Red"))
            assert.is_true(A.counter_editing())
            -- Apply changes' path (a new deck in use): the agent is asked again
            -- AMENDED S416: the builder closes on the change itself (the cover goes up), said in its own line; the
            -- agent is asked on "Analyse the new deck" (pressed here by hand)
            A._deck_changed = s416_deck_changed
            assert.is_true(A.apply_import(import_of(other_than("sigrith", A.built_counter.seeker)), nil, "Red"))
            assert.is_false(A.counter_editing())
            assert.are.equal(A.STALE_EDIT_DROPPED, writes["engineAnalyserStatus_Counter.text"])
            assert.are.equal(A.STALE_EDIT_DROPPED, A.sides.counter.status)
            assert.are.equal(1, link.asks)
            assert.is_true(A.analyse("Red"))
            s416_press_after_change()
            assert.are.equal(2, link.asks)
            -- the kept (stale) counter is shown, greyed for editing
            assert.are.equal("built", A.choice_of("counter").kind)
            assert.is_true(A.counter_work_pending())
            assert.are.equal("false", writes["engineAnalyserEditCounter.interactable"])
            assert.is_false(A.edit_counter("Red"))
            -- not paired: no work pending, nothing to say
            A.close(true)
            A.reset()
            stub_link(false)
            workshop_with("sigrith")
            assert.is_true(A.edit_counter("Red"))
            assert.is_true(A.apply_import(import_of("liena"), nil, "Red"))
            assert.is_false(A.counter_editing())
            assert.are_not.equal(A.EDIT_DROPPED, A.sides.counter.status)
            assert.are.equal("true", writes["engineAnalyserEditCounter.interactable"])
        end
    )

    it("C3. a new counter from the agent always replaces the built one, an edited one included", function()
        local _, _, added = edited_counter()
        local mine = A.built_counter
        -- asked again for this deck (the Workshop reopened without the answer held): the answer replaces the edit
        A.agent = {}
        assert.is_true(A._link_ask())
        link.cb("done", { counter = agent_counter() })
        assert.are_not.equal(mine, A.built_counter)
        assert.is_nil(A.built_counter.edited)
        for name in pairs(added) do
            assert.are.equal(link.req.candidates[1].cards[name], A.built_counter.cards[name], name)
        end
        assert.are.equal("built", A.choice_of("counter").kind)
        -- and after a change of the deck (the stale edit)
        A.close(true)
        A.reset()
        local s2 = edited_counter()
        assert.is_truthy(s2)
        assert.is_true(A.apply_import(import_of(other_than("sigrith", A.built_counter.seeker)), nil, "Red"))
        assert.is_true(A.built_counter.stale and A.built_counter.edited)
        link.cb("done", { counter = agent_counter() })
        assert.is_nil(A.built_counter.edited)
        assert.is_nil(A.built_counter.stale)
    end)

    ---{ name = copies } that `a` holds more of than `b`.
    local function more(a, b)
        local out = {}
        for name, n in pairs(a) do
            if n > (b[name] or 0) then
                out[name] = n - (b[name] or 0)
            end
        end
        return out
    end

    it("C4. the next request names the player's edits against the list they were made on, with copies", function()
        local base, gone, added = edited_counter()
        local b = A.built_counter
        -- the list it was edited from is kept on it, a plain copy
        assert.are.same(base, b.edited_from.cards)
        assert.are_not.equal(base, b.edited_from.cards)
        assert.are.equal("built", b.edited_from.kind)
        local now = A.request().counter_edits
        assert.are.same(added, now.added)
        assert.are.same({ [gone] = base[gone] }, now.removed)
        -- edited again: still against the agent's list, not against the first edit
        assert.is_true(A.edit_counter("Red"))
        local names = {}
        for name in pairs(added) do
            names[#names + 1] = name
        end
        table.sort(names)
        local first = names[1]
        while tile_of(first) do
            assert.is_true(A.tile_click("engineAnalyserTile_" .. tile_of(first), "Red"))
        end
        local avoid = DeckBuild.copy_cards(base)
        avoid[first] = 1
        add_until(DeckBuild.total(base), avoid)
        assert.is_true(A.use_build("Red"))
        local b2 = A.built_counter
        assert.is_true(b2.edited)
        assert.are.same(base, b2.edited_from.cards)
        -- the next request (a change of your deck): the edits, the list's Seeker, where it came from
        assert.is_true(A.apply_import(import_of(other_than("sigrith", b2.seeker)), nil, "Red"))
        local e = link.req.counter_edits
        assert.is_table(e)
        assert.are.equal(b2.seeker, e.seeker)
        assert.are.equal("built", e.from_kind)
        assert.are.equal(b2.based_title, e.from_name)
        assert.is_string(e.from_name)
        assert.are.same(more(b2.cards, base), e.added)
        assert.are.same(more(base, b2.cards), e.removed)
        assert.is_nil(e.added[first])
        assert.are.equal(base[gone], e.removed[gone])
        -- the rest of the request as before
        assert.are.equal(A.analysis, link.req.analysis)
        -- an agent's counter that was not edited: no edits sent
        A.close(true)
        A.reset()
        stub_link(true)
        workshop_with("sigrith")
        link.cb("done", { counter = agent_counter() })
        assert.is_nil(A.request().counter_edits)
    end)

    it("C5. edits of a ready-made list name that list; the lists are bounded", function()
        stub_link(true)
        workshop_with("sigrith")
        link.cb("failed", { reason = "failed" })
        local c = A.choice_of("counter")
        assert.is_true(c.kind == "community" or c.kind == "ranked")
        assert.is_true(A.edit_counter("Red"))
        local names = {}
        for name in pairs(c.cards) do
            names[#names + 1] = name
        end
        table.sort(names)
        while tile_of(names[1]) do
            assert.is_true(A.tile_click("engineAnalyserTile_" .. tile_of(names[1]), "Red"))
        end
        add_until(DeckBuild.total(c.cards), c.cards)
        assert.is_true(A.use_build("Red"))
        local e = A.request().counter_edits
        assert.are.equal(c.kind, e.from_kind)
        assert.are.equal(tostring(c.title or c.name), e.from_name)
        assert.are.equal(c.cards[names[1]], e.removed[names[1]])
        -- bounded: at most EDITS_MAX names a side, every name a deck card of the card data
        local b = A.built_counter
        local many = {}
        for name, row in pairs(CARD_DB) do
            if type(row) == "table" and row.card_type == "unit" and not b.cards[name] then
                many[name] = 1
            end
        end
        b.cards = many
        local big = A.request().counter_edits
        local n = 0
        for name in pairs(big.added) do
            n = n + 1
            assert.is_table(CARD_DB[name], name)
        end
        assert.are.equal(A.EDITS_MAX, n)
        assert.is_true(A.EDITS_MAX <= 30)
    end)

    it("C6. AgentLink sends the edits in the Workshop request, checked and bounded; none: no field", function()
        local web = {}
        stub(_G, "WebRequest", {
            custom = function(url, _m, _d, data, _h, cb)
                web[#web + 1] = { route = tostring(url):match("(/[%w_]+)$"), body = AL.decode(data), cb = cb }
                return {}
            end,
        })
        AL.reset()
        AL.open_panel("analysis", "Red")
        AL.typed = "123456"
        assert.is_true(AL.pair("123456"))
        local pr = nil
        for _, r in ipairs(web) do
            if r.route == "/pair" then
                pr = r
            end
        end
        assert.is_truthy(pr)
        pr.cb({
            is_done = true,
            response_code = 200,
            text = AgentView.json({ ok = true, token = "tok_S414_workshop_edits_0123456789", protocol = 2 }),
        })
        assert.is_true(AL.workshop_paired())
        local added = {}
        for i = 1, 40 do
            added["Card " .. i] = 1
        end
        added["Bad count"] = 0
        added[string.rep("x", 81)] = 1
        added[7] = 2
        local req = {
            seeker = "sigrith",
            cards = { ["Ashen Dread"] = 3 },
            analysis = {},
            candidates = {},
            counter_edits = {
                seeker = "griza",
                from_kind = "built",
                from_name = "pat-sept-2026",
                added = added,
                removed = { ["Old Card"] = 2 },
                junk = "dropped",
            },
        }
        AL.workshop_ask(req, function() end)
        local post = web[#web]
        assert.are.equal("/workshop", post.route)
        local e = post.body.counter_edits
        assert.are.equal("griza", e.seeker)
        assert.are.equal("built", e.from_kind)
        assert.are.equal("pat-sept-2026", e.from_name)
        assert.are.same({ ["Old Card"] = 2 }, e.removed)
        assert.is_nil(e.junk)
        local n = 0
        for name, k in pairs(e.added) do
            n = n + 1
            assert.is_truthy(name:match("^Card %d+$"), name)
            assert.are.equal(1, k)
        end
        assert.are.equal(AL.WORKSHOP_EDITS_MAX, n)
        assert.are.equal(30, AL.WORKSHOP_EDITS_MAX)
        -- the caller's table is not changed
        assert.are.equal("dropped", req.counter_edits.junk)
        -- no edits: no field; a bad block (no lists, a wrong kind): no field
        for _, bad in ipairs({
            false,
            { seeker = "griza", from_kind = "magic", added = { A = 1 } },
            { seeker = "griza" },
        }) do
            req.counter_edits = bad or nil
            AL.workshop_ask(req, function() end)
            assert.is_nil(web[#web].body.counter_edits)
        end
        AL.workshop_cancel()
    end)
end)
