-- S396: the Deck Workshop's screen made real (lua/analyser_ui.lua): the builder (a Seeker row, a row of tiles per
-- rank with ONE "+" after its last card, the pool in the middle column, USE THIS DECK, Edit this deck), the analysis
-- column painted from WorkshopAnalysis.analyse with the agent's view kept apart (A.set_agent_analysis,
-- A.set_agent_state, Apply changes), the counter column from WorkshopCounter.pick (its why lines, Build another
-- counter, the Built counter icon of A.set_built_counter), and the two test games (WorkshopPlay.start).
-- WorkshopAnalysis and WorkshopCounter are built by another stage: here they are stubbed with returns of their
-- contract's shape, made from the real deck lists.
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
require("lua.decks_ui")
require("lua.analyser_ui")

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
local W = WorkshopBuild
local C = DecksUI.COLOR
local writes

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local function import_of(key, list)
    local lists = DeckBuild.lists_for(key)
    local cards = (list == "official" or not lists.community[1]) and lists.official.cards or lists.community[1].cards
    return {
        seeker_name = DECK_LISTS[key].seeker,
        seeker_key = key,
        cards = DeckBuild.copy_cards(cards),
        unknown = {},
        faces = {},
    }
end

-- AMENDED S416: a change of your deck that ends with the analysed list is no change (the analysis and the counter
-- stay, s416 S8), and some Seekers' official list holds the same cards as their first Malediction Stats list. A test
-- that needs another deck of the same Seeker takes this one: the official list with one card of the Seeker's pool it
-- lacks added (WorkshopBuild.add).
local function other_list(key)
    local res = import_of(key, "official")
    for _, rank in ipairs({ "basic", "elite", "unique" }) do
        for _, e in ipairs(WorkshopBuild.pool(key, rank)) do
            if not res.cards[e.name] and WorkshopBuild.add(res.cards, key, e.name) then
                return res
            end
        end
    end
    error("no other list for " .. key)
end

---A list's title as WorkshopCounter.title_of gives it: a ranked list's own name, a community list's id in words.
local function title_of(v)
    if type(v.title) == "string" and v.title ~= "" then
        return v.title
    end
    local s = tostring(v.name or "list"):gsub("[-_]+", " ")
    return s:sub(1, 1):upper() .. s:sub(2)
end

---The sorted "name=copies;" text of a list (WorkshopCounter.cards_key): two lists of one Seeker holding the same
---cards are one candidate.
local function cards_key(cards)
    local names = {}
    for name in pairs(cards) do
        names[#names + 1] = name
    end
    table.sort(names)
    local parts = {}
    for _, name in ipairs(names) do
        parts[#parts + 1] = name .. "=" .. cards[name] .. ";"
    end
    return table.concat(parts)
end

---The contract's candidates, from the real lists: every other Seeker's community and ranked lists, in menu order,
---in WorkshopCounter.candidates' shape (fix round: a readable title, a list holding the same cards as an earlier one
---of its Seeker counted once, `games`, `rule`).
local function contract_candidates(seeker)
    local out = {}
    for _, k in ipairs(A.SEEKERS) do
        if k ~= seeker then
            local lists = DeckBuild.lists_for(k)
            local seen = {}
            for _, kind in ipairs({ "community", "ranked" }) do
                local v = lists[kind][1]
                if v and not seen[cards_key(v.cards)] then
                    seen[cards_key(v.cards)] = true
                    out[#out + 1] = {
                        seeker = k,
                        seeker_name = DecksUI.seeker_name(k),
                        kind = kind,
                        name = v.name,
                        title = title_of(v),
                        source = v.source,
                        cards = DeckBuild.copy_cards(v.cards),
                        score = 1 / (#out + 1),
                        parts = { prior = 0.5, record = 0.5, fit = 0.5 },
                        why = { "why one for " .. k, "why two for " .. k },
                        games = 0,
                        rule = WORKSHOP_DATA.counter_rules[1].id,
                    }
                end
            end
        end
    end
    return out
end

local calls
local saved = {}
-- P1's paired AgentLink stub: restored by after_each even when there was none before (a nil in `saved` is not
-- walked by pairs, so the stub leaked into later tests under a shuffled order; found by CI seed 1437051883)
local agent_stubbed, agent_before = false, nil

before_each(function()
    s416_press_after_change() -- AMENDED S416
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    record()
    A.close(true)
    A.reset()
    calls = { analyse = 0, play = {} }
    for _, g in ipairs({ "WorkshopAnalysis", "WorkshopCounter", "WorkshopPlay" }) do
        saved[g] = rawget(_G, g)
    end
    rawset(_G, "WorkshopAnalysis", {
        analyse = function(seeker, cards)
            calls.analyse = calls.analyse + 1
            local st = A.stats(DeckBuild.entries(cards))
            return {
                total = st.total,
                types = st.types,
                curve = st.curve,
                ranks = { basic = 0, elite = 0, unique = 0 },
                units = st.types.unit,
                unit_avg_cost = 2.5,
                classes = {},
                tags = {},
                notes = {
                    well = { "well one for " .. seeker, "well two" },
                    open = { "open one for " .. seeker },
                },
                lines = { "line one: " .. st.total .. " cards", "line two" },
            }
        end,
    })
    rawset(_G, "WorkshopCounter", {
        candidates = function(seeker)
            return contract_candidates(seeker)
        end,
        pick = function(seeker, _cards, _analysis, skip)
            local list = contract_candidates(seeker)
            return list[(skip or 0) % #list + 1]
        end,
        -- (fix round) the why-lines of a shipped list that is not the candidate
        why_of = function(player, _cards, _analysis, seeker, kind, name)
            if seeker == nil or seeker == player then
                return nil
            end
            return { "own why of " .. seeker .. " " .. kind .. " " .. tostring(name) }
        end,
    })
    rawset(_G, "WorkshopPlay", {
        start = function(level, mine, counter)
            calls.play[#calls.play + 1] = { level = level, mine = mine, counter = counter }
            return true
        end,
    })
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    A.close(true)
    A.reset()
    for g, v in pairs(saved) do
        rawset(_G, g, v)
    end
    if agent_stubbed then
        rawset(_G, "AgentLink", agent_before)
        agent_stubbed, agent_before = false, nil
    end
    _tts_mock.restore()
end)

---Open the screen in build mode for `key` (the Seeker row's click).
local function build_for(key, color)
    A.open(color or "Red")
    assert.is_true(A.set_mode("build", color))
    local i = nil
    for n, k in ipairs(A.SEEKERS) do
        if k == key then
            i = n
        end
    end
    _G["onAnalyserSeeker_" .. i]({ color = color or "Red" })
end

---Fill the build list from the pool through the UI's own clicks: the first `n` copies, basic first.
local function fill(n)
    local added = 0
    for r = 1, 3 do
        _G["onAnalyserPlus_" .. r]({ color = "Red" })
        for j = 1, A.POOL_SLOTS do
            local e = A._pool_rows[j]
            if not e then
                break
            end
            while added < n and (A.build.cards[e.name] or 0) < e.cap do
                _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_" .. j)
                added = added + 1
            end
        end
    end
    return added
end

local function xy(off)
    local x, y = tostring(off):match("^(%-?%d+) %-(%d+)$")
    return tonumber(x), tonumber(y)
end

describe("S396 X: the XML", function()
    it("X1. no placeholder, preview or 'chosen for now' text; the builder, the pool and its slots declared", function()
        local xml = A.get_xml()
        assert.is_nil(xml:find("Placeholder", 1, true))
        assert.is_nil(xml:find("Chosen for now", 1, true))
        assert.is_nil(xml:find("Preview", 1, true))
        assert.is_nil(xml:find("PLAY A TEST GAME", 1, true))
        local function count(pat)
            local n = 0
            for _ in xml:gmatch(pat) do
                n = n + 1
            end
            return n
        end
        assert.are.equal(A.BT_SLOTS, count('<Panel id="engineAnalyserTile_%d+" active="false"'))
        assert.are.equal(3, count('<Panel id="engineAnalyserPlus_%d" active="false"'))
        assert.are.equal(A.POOL_SLOTS, count('<Panel id="engineAnalyserPool_%d+" active="false"'))
        assert.are.equal(A.POOL_SLOTS, count('<Button id="engineAnalyserPoolZoom_%d+"'))
        assert.is_truthy(xml:find('<Panel id="engineAnalyserPool" active="false"', 1, true))
        -- AMENDED S412 (owner, 2026-12-30: "we should allow only vs hard"): Play vs Normal Bot (button 1) went; the
        -- others keep their numbers (A.ACTION_IDS)
        for _, n in ipairs(A.ACTION_IDS) do
            local label = A.ACTIONS[n]
            local tag = xml:match('<Button id="engineAnalyserAction_' .. n .. '"[^>]*>')
            assert.is_truthy(tag, n)
            assert.is_truthy(tag:find('text="' .. label .. '"', 1, true), label)
        end
        assert.are.same(
            { [2] = "Play vs Hard Bot (agent)", [3] = "Apply changes", [4] = "Build another counter" },
            A.ACTIONS
        )
        for _, h in ipairs({
            "onAnalyserTileClick",
            "onAnalyserTileHover",
            "onAnalyserTileHoverEnd",
            "onAnalyserPoolClick",
            "onAnalyserPoolHover",
            "onAnalyserPoolHoverEnd",
            "onAnalyserPoolZoom",
            "onAnalyserPoolPrev",
            "onAnalyserPoolNext",
            "onAnalyserUseDeck",
            "onAnalyserEdit",
            "onAnalyserPlus_1",
            "onAnalyserAction_4",
        }) do
            assert.are.equal("function", type(_G[h]), h)
        end
        -- the agent's parts are their own elements, with their defaults
        -- AMENDED S414 (owner, 2026-12-30: one FINDINGS section): the agent's comment box went; its view is the
        -- agent icon's text in the detail area (its hint the default); the suggested changes keep their line
        assert.is_truthy(xml:find('id="engineAnalyserDetailHint"[^>]*text="' .. A.DETAIL_HINT .. '"'))
        assert.is_truthy(xml:find('id="engineAnalyserSwaps"[^>]*text="' .. A.NO_SWAPS .. '"'))
    end)

    it("X2. every part sits inside its column; the rows' worst case ends above USE THIS DECK", function()
        -- the worst case: 50 different cards and three "+" in 11-tile lines
        local lines = math.floor((A.BT_SLOTS + 3 + 3 * (A.BT_COLS - 1)) / A.BT_COLS)
        local bottom = A.BUILD_Y + 3 * (20 + A.BT_ROW_GAP) + lines * (A.BT_H + A.BT_GAP)
        assert.is_true(bottom <= A.USE_Y, bottom)
        assert.is_true(14 + A.BT_COLS * A.BT_W + (A.BT_COLS - 1) * A.BT_GAP <= A.COL_W.mine - 14)
        local pool_w = A.POOL_COLS * A.CARD_W + (A.POOL_COLS - 1) * A.CARD_GAP
        assert.is_true(A.POOL_X + pool_w <= A.COL_W.mid - 14)
        local rows = math.ceil(A.POOL_SLOTS / A.POOL_COLS)
        assert.is_true(A.POOL_Y + rows * (A.CARD_H + A.CARD_GAP) <= A.POOL_PAGER_Y)
        -- the counter's why lines (three of up to 90 characters, six lines at 11 px) fit their box; its wall ends
        -- above its status line, which ends inside the column
        local xml = A.get_xml()
        -- AMENDED S414 (owner, 2026-12-30: the counter's rows moved lower): the why lines scroll in a three-line box
        local why = xml:match('<VerticalScrollView id="engineAnalyserWhyScroll"[^>]*>')
        local h = tonumber(why:match('height="(%d+)"'))
        -- AMENDED S414 (owner, 2026-12-30: "move why this counter a bit lower still"): six lines at 13 px a line
        -- (11 px text measured at 12.7 px a line in a live capture), was 14
        assert.is_true(h >= 3 * 13, h)
        assert.is_true(A._why_height({ ("x"):rep(90), ("x"):rep(90), ("x"):rep(90) }) >= 6 * 13)
        local wy = tonumber(why:match('offsetXY="%d+ %-(%d+)"'))
        -- AMENDED (owner, 2026-12-29): "Counter k of n" sits on the badge row now; the why box ends above the count
        -- line
        local of = xml:match('<Text id="engineAnalyserCounterOf"[^>]*>')
        assert.is_true(tonumber(of:match('offsetXY="%d+ %-(%d+)"')) + 36 <= wy)
        assert.is_true(wy + h <= A.WALL_Y_COUNTER - 20) -- (the count line sits between)
        -- (AMENDED S412: the counter's wall has its own size, A.slots: four rows)
        -- AMENDED S415: the rows the wall SHOWS (A.shown_slots); A.slots is what it declares, and more scroll
        local wrows = math.ceil(A.shown_slots("counter") / A.COLS)
        local wall_end = A.WALL_Y_COUNTER + (wrows - 1) * (A.CARD_H + A.CARD_GAP) + A.CARD_H
        local st = xml:match('<Text id="engineAnalyserStatus_Counter"[^>]*>')
        local sy = tonumber(st:match('offsetXY="%d+ %-(%d+)"'))
        assert.is_true(wall_end <= sy, wall_end)
        assert.is_true(sy + tonumber(st:match('height="(%d+)"')) <= A.COL_H)
        -- no Seeker's pool needs a second page today
        for _, k in ipairs(A.SEEKERS) do
            for _, rank in ipairs(W.RANKS) do
                assert.is_true(#W.pool(k, rank) <= A.POOL_SLOTS, k .. " " .. rank)
            end
        end
    end)
end)

describe("S396 B: the builder", function()
    it("B1. a Seeker row pick: one '+' per row in the first place; '+' opens that rank's pool", function()
        build_for("sigrith")
        assert.are.equal("sigrith", A.build.seeker)
        assert.are.equal("true", writes["engineAnalyserBuild.active"])
        assert.are.equal("true", writes["engineAnalyserPool.active"])
        for r = 1, 3 do
            assert.are.equal("true", writes["engineAnalyserPlus_" .. r .. ".active"], r)
            local x = xy(writes["engineAnalyserPlus_" .. r .. ".offsetXY"])
            assert.are.equal(14, x, r)
        end
        for k = 1, A.BT_SLOTS do
            assert.are_not.equal("true", writes["engineAnalyserTile_" .. k .. ".active"])
        end
        _G.onAnalyserPlus_2({ color = "Red" })
        assert.are.equal("elite", A.build.rank)
        local pool = W.pool("sigrith", "elite")
        for j = 1, A.POOL_SLOTS do
            local e = pool[j]
            assert.are.equal(e and "true" or "false", writes["engineAnalyserPool_" .. j .. ".active"], j)
            if e then
                assert.are.equal(e.face.url, writes["engineAnalyserPoolImg_" .. j .. ".image"])
            end
        end
        assert.is_truthy(writes["engineAnalyserPoolHead.text"]:find("Elite cards Sigrith", 1, true))
        assert.is_truthy(writes["engineAnalyserPoolHead.text"]:find(tostring(#pool), 1, true))
        assert.are.equal(C.gold, writes["engineAnalyserPlus_2.outline"])
    end)

    it("B2. a pool click adds a copy: a tile with its count, the '+' moves right; the cap refuses with why", function()
        build_for("thundersteps")
        _G.onAnalyserPlus_1({ color = "Red" })
        local e = A._pool_rows[1]
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_1")
        assert.are.equal(1, A.build.cards[e.name])
        assert.are.equal("true", writes["engineAnalyserTile_1.active"])
        assert.are.equal("1", writes["engineAnalyserTileN_1.text"])
        assert.are.equal(e.face.url, writes["engineAnalyserTileImg_1.image"])
        local tx, ty = xy(writes["engineAnalyserTile_1.offsetXY"])
        local px, py = xy(writes["engineAnalyserPlus_1.offsetXY"])
        assert.are.equal(14, tx)
        assert.are.equal(14 + A.BT_W + A.BT_GAP, px)
        assert.are.equal(ty, py)
        assert.are.equal("1/3", writes["engineAnalyserPoolN_1.text"])
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_1")
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_1")
        assert.are.equal("3", writes["engineAnalyserTileN_1.text"])
        assert.are.equal("3/3", writes["engineAnalyserPoolN_1.text"])
        assert.is_false(A.pool_click("engineAnalyserPool_1", "Red", "-1"))
        local line = writes["engineAnalyserBuildCount.text"]
        assert.is_truthy(line:find("^3 cards %(30 to 50%)"), line)
        assert.is_truthy(line:find("at most 3 copies", 1, true), line)
        -- the other rows' '+' stay first in their rows, which moved down for the basic row's tiles? no: one line
        local _, l2 = xy(writes["engineAnalyserRowLabel_2.offsetXY"])
        assert.are.equal(A.BUILD_Y + 20 + A.BT_H + A.BT_GAP + A.BT_ROW_GAP, l2)
    end)

    it("B3. a tile click takes one copy out; the last copy takes the tile away", function()
        build_for("thundersteps")
        _G.onAnalyserPlus_1({ color = "Red" })
        local e = A._pool_rows[2]
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_2")
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_2")
        _G.onAnalyserTileClick({ color = "Red" }, "-1", "engineAnalyserTile_1")
        assert.are.equal(1, A.build.cards[e.name])
        assert.are.equal("1", writes["engineAnalyserTileN_1.text"])
        _G.onAnalyserTileClick({ color = "Red" }, "-1", "engineAnalyserTile_1")
        assert.is_nil(A.build.cards[e.name])
        assert.are.equal("false", writes["engineAnalyserTile_1.active"])
        assert.are.equal(14, (xy(writes["engineAnalyserPlus_1.offsetXY"])))
        -- a right click on a pool card takes one out too (a second way)
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_2")
        _G.onAnalyserPoolClick({ color = "Red" }, "-2", "engineAnalyserPool_2")
        assert.is_nil(A.build.cards[e.name])
    end)

    it("B4. a row wraps to a second line; a full row hides its '+'; the rows below move down", function()
        build_for("sigrith")
        _G.onAnalyserPlus_3({ color = "Red" })
        local n = #W.pool("sigrith", "unique")
        assert.is_true(n > A.BT_COLS)
        for j = 1, n do
            _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_" .. j)
        end
        assert.are.equal(n, DeckBuild.total(A.build.cards))
        -- every unique card is in: the row takes no more
        assert.are.equal("false", writes["engineAnalyserPlus_3.active"])
        -- the unique row is the third: basic and elite rows hold their '+' only
        local _, y3 = xy(writes["engineAnalyserRowLabel_3.offsetXY"])
        local x12, y12 = xy(writes["engineAnalyserTile_" .. (A.BT_COLS + 1) .. ".offsetXY"])
        assert.are.equal(14, x12)
        assert.are.equal(y3 + 20 + A.BT_H + A.BT_GAP, y12)
        assert.is_false(A.pool_click("engineAnalyserPool_1", "Red", "-1"))
        -- the deck full at 50: every '+' goes
        A.build.cards = {}
        A.build.seeker = "griza"
        local added = fill(50)
        assert.are.equal(50, added)
        for r = 1, 3 do
            assert.are.equal("false", writes["engineAnalyserPlus_" .. r .. ".active"], r)
        end
        local ok, why = W.add(DeckBuild.copy_cards(A.build.cards), "griza", W.pool("griza", "unique")[30].name)
        assert.is_false(ok)
        assert.is_truthy(why)
    end)

    it("B5. another Seeker keeps the cards it may play and says how many copies left", function()
        build_for("sigrith")
        local free, order = nil, nil
        for _, e in ipairs(W.pool("sigrith", "basic")) do
            if WORKSHOP_DATA.card_faction[e.name] == false then
                free = free or e.name
            else
                order = order or e.name
            end
        end
        assert.is_truthy(free and order)
        W.add(A.build.cards, "sigrith", free)
        W.add(A.build.cards, "sigrith", order)
        W.add(A.build.cards, "sigrith", order)
        _G.onAnalyserSeeker_3({ color = "Red" })
        assert.are.equal("thundersteps", A.build.seeker)
        assert.are.equal(1, A.build.cards[free])
        assert.is_nil(A.build.cards[order])
        local line = writes["engineAnalyserBuildCount.text"]
        assert.is_truthy(line:find("2 copies Thundersteps may not play left the deck", 1, true), line)
    end)

    it("B6. USE THIS DECK: live only when legal; then your deck, built, the link view, analysis and counter", function()
        build_for("griza")
        assert.are.equal("false", writes["engineAnalyserUseDeck.interactable"])
        assert.is_false(A.use_build("Red"))
        fill(29)
        assert.are.equal("false", writes["engineAnalyserUseDeck.interactable"])
        fill(1)
        assert.are.equal(30, DeckBuild.total(A.build.cards))
        assert.are.equal("true", writes["engineAnalyserUseDeck.interactable"])
        assert.are.equal("30 cards (30 to 50)", writes["engineAnalyserBuildCount.text"])
        local list = DeckBuild.copy_cards(A.build.cards)
        _G.onAnalyserUseDeck({ color = "Red" })
        assert.are.equal("link", A.mode)
        local s = A.sides.mine
        assert.are.equal("griza", s.seeker)
        assert.are.same(list, s.custom.cards)
        assert.is_true(s.custom.built)
        assert.are.same({}, s.custom.faces)
        assert.are.equal("Red", s.custom.owner)
        assert.are.equal("custom", A.choice_of("mine").kind)
        -- indistinguishable downstream from an import: the Decks screen's check and the deck's physical build
        assert.is_nil(DecksUI.import_refusal({ cards = s.custom.cards, unknown = {}, seeker_key = "griza" }))
        local data, why = DeckBuild.deck_object_data(s.custom.cards, { faces = s.custom.faces })
        assert.is_table(data, tostring(why))
        assert.are.equal(30, #data.ContainedObjects)
        -- the link view, the analysis and the counter for the built deck
        assert.are.equal("false", writes["engineAnalyserBuild.active"])
        assert.are.equal("false", writes["engineAnalyserPool.active"])
        assert.are.equal("true", writes["engineAnalyserWall_Mine.active"])
        assert.are.equal("true", writes["engineAnalyserCard_Mine_1.active"])
        assert.are.equal("true", writes["engineAnalyserEdit.active"])
        assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("(built here)", 1, true))
        -- AMENDED S412: the ready lines are not shown any more (only their Strong in / Open to chips; this stub's
        -- lines have neither)
        assert.is_nil(writes["engineAnalyserLine_1.text"])
        -- AMENDED S414: the chips went; FINDINGS reads WorkshopAnalysis.findings, which this stub lacks: no finding
        -- icon, only the agent's
        assert.are.equal("false", writes["engineAnalyserFind_1.active"])
        assert.are.equal("true", writes["engineAnalyserFind_5.active"])
        assert.are.equal("line one: 30 cards", A.analysis.lines[1])
        assert.are.equal(contract_candidates("griza")[1].seeker, A.sides.counter.seeker)
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Built deck in use: 30 cards", 1, true))
    end)

    it("B7. Edit this deck: the builder with the deck in use, imported or built", function()
        A.open("Red")
        A.apply_import(import_of("polinore"))
        _G.onAnalyserEdit({ color = "Red" })
        assert.are.equal("build", A.mode)
        assert.are.equal("polinore", A.build.seeker)
        assert.are.same(A.sides.mine.custom.cards, A.build.cards)
        assert.are_not.equal(A.sides.mine.custom.cards, A.build.cards, "a copy")
        assert.are.equal("true", writes["engineAnalyserTile_1.active"])
        assert.are.equal(C.gold, writes["engineAnalyserSeekerRing_" .. A._index_of("polinore") .. ".color"])
        -- a change in the builder leaves the deck in use as it was until USE THIS DECK
        local before = DeckBuild.copy_cards(A.sides.mine.custom.cards)
        _G.onAnalyserTileClick({ color = "Red" }, "-1", "engineAnalyserTile_1")
        assert.are.same(before, A.sides.mine.custom.cards)
        assert.are_not.same(before, A.build.cards)
        -- and the Edit button is the link view's
        A.set_mode("link")
        assert.are.equal("true", writes["engineAnalyserEdit.active"])
        A.set_mode("build")
        assert.are.equal("false", writes["engineAnalyserEdit.active"])
    end)

    it("B8. a pool larger than the slots is paged", function()
        local slots = A.POOL_SLOTS
        finally(function()
            A.POOL_SLOTS = slots
        end)
        A.POOL_SLOTS = 10
        build_for("griza")
        _G.onAnalyserPlus_2({ color = "Red" })
        local pool = W.pool("griza", "elite")
        local pages = math.ceil(#pool / 10)
        assert.are.equal("true", writes["engineAnalyserPoolNext.active"])
        assert.are.equal("Page 1 of " .. pages, writes["engineAnalyserPoolPage.text"])
        _G.onAnalyserPoolNext({ color = "Red" })
        assert.are.equal("Page 2 of " .. pages, writes["engineAnalyserPoolPage.text"])
        assert.are.equal(pool[11].name, A._pool_rows[1].name)
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_1")
        assert.are.equal(1, A.build.cards[pool[11].name])
        _G.onAnalyserPoolPrev({ color = "Red" })
        _G.onAnalyserPoolPrev({ color = "Red" })
        assert.are.equal("Page " .. pages .. " of " .. pages, writes["engineAnalyserPoolPage.text"])
    end)

    it("B9. zoom: a pool card lifts with the magnifier over its own; the magnifier shows it full size", function()
        build_for("sigrith")
        _G.onAnalyserPlus_1({ color = "Red" })
        _G.onAnalyserPoolHover({ color = "Red" }, nil, "engineAnalyserPool_3")
        assert.are.equal("true", writes["engineAnalyserLift_All.active"])
        local card = A.card_rect("pool", 3)
        local mx, my = xy(writes["engineAnalyserMag_All.offsetXY"])
        assert.are.equal(card.x + A.POOL_MAG_X, mx)
        assert.are.equal(card.y + A.POOL_MAG_Y, my)
        _G.onAnalyserPoolZoom({ color = "Red" }, "-1", "engineAnalyserPoolZoom_3")
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        assert.are.equal(A._pool_rows[3].face.url, writes["engineAnalyserBigImg_All.image"])
        _G.onAnalyserBigNext({ color = "Red" })
        assert.are.equal(A._pool_rows[4].face.url, writes["engineAnalyserBigImg_All.image"])
        -- nothing was added by the zoom
        assert.are.same({}, A.build.cards)
        -- a tile lifts with no magnifier (its click takes a copy out)
        _G.onAnalyserPoolClick({ color = "Red" }, "-1", "engineAnalyserPool_1")
        _G.onAnalyserTileHover({ color = "Red" }, nil, "engineAnalyserTile_1")
        assert.are.equal("true", writes["engineAnalyserLift_All.active"])
        assert.are.equal("false", writes["engineAnalyserMag_All.active"])
        -- back to the link view: the builder's zooms go
        A.set_mode("link")
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
        assert.is_false(A.pool_hover("engineAnalyserPool_1", true, "Red"))
    end)

    it("B10. online: another colour cannot change a private deck's builder", function()
        State.hot_seat = false
        A.open("Red")
        A.apply_import(import_of("griza"), nil, "Red")
        assert.is_false(A.edit_deck("Blue"))
        assert.is_true(A.edit_deck("Red"))
        assert.are.equal("Red", writes["engineAnalyserBuild.visibility"])
        _G.onAnalyserPlus_1({ color = "Blue" })
        assert.is_nil(A.build.rank)
        _G.onAnalyserPlus_1({ color = "Red" })
        assert.are.equal("basic", A.build.rank)
        local before = DeckBuild.copy_cards(A.build.cards)
        assert.is_false(A.pool_click("engineAnalyserPool_1", "Blue", "-1"))
        assert.is_false(A.tile_click("engineAnalyserTile_1", "Blue"))
        assert.is_false(A.use_build("Blue"))
        assert.are.same(before, A.build.cards)
    end)
end)

describe("S396 N: the analysis column", function()
    it("N1. WorkshopAnalysis's lines and notes; the agent's parts at their defaults", function()
        A.open("Red")
        A.apply_import(import_of("thundersteps"))
        assert.are.equal(1, calls.analyse)
        -- AMENDED S412 (owner, 2026-12-30: the stats lines overwhelm): the ready lines are kept for the agent but no
        -- longer painted; of them only Strong in / Open to show, as chips (this stub has neither: both hidden)
        assert.are.same({ "line one: 30 cards", "line two" }, A.analysis.lines)
        assert.is_nil(writes["engineAnalyserLine_1.text"])
        -- AMENDED S414 (owner, 2026-12-30: "merge these two sections into one, with icons which are clickable"): the
        -- chips and the notes' text blocks went. FINDINGS reads WorkshopAnalysis.findings (this stub has none: no
        -- finding icon); nothing is selected, the detail area shows its hint; the notes are still the analysis's
        assert.are.same({ "well one for thundersteps", "well two" }, A.analysis.notes.well)
        for k = 1, 4 do
            assert.are.equal("false", writes["engineAnalyserFind_" .. k .. ".active"], k)
        end
        assert.are.equal("true", writes["engineAnalyserFind_5.active"])
        assert.is_nil(A.selected)
        assert.are.equal("true", writes["engineAnalyserDetailHint.active"])
        assert.is_nil(writes["engineAnalyserWell_1.text"])
        assert.is_nil(writes["engineAnalyserAgentComment.text"])
        -- AMENDED S420 (owner, 2026-12-30): no agent paired here: the one quiet line says where they come from
        assert.are.equal(A.SWAPS_NEED_AGENT, writes["engineAnalyserSwaps.text"])
        -- (the line beside Apply changes went: the suggested changes are right above it)
        assert.is_nil(writes["engineAnalyserApplyWhy.text"])
        assert.are.equal("false", writes["engineAnalyserAction_3.interactable"])
        for id, v in pairs(writes) do
            assert.is_nil(tostring(v):find("Placeholder", 1, true), id)
        end
    end)

    it("N2. the agent's analysis: its comment and changes apart, its well / open lines in place of ours", function()
        A.open("Red")
        A.apply_import(import_of("thundersteps", "official"))
        local v = A.version
        local cards = A.sides.mine.custom.cards
        local out_name = next(cards)
        local in_name = nil
        for _, e in ipairs(W.pool("thundersteps", "unique")) do
            if not cards[e.name] then
                in_name = e.name
                break
            end
        end
        assert.is_false(A.set_agent_analysis({ comment = "stale" }, v - 1))
        A.set_agent_state("The agent is reading your deck")
        -- AMENDED S414: the state line beside THE AGENT'S VIEW went (the agent's icon says what it is doing)
        assert.are.equal("The agent is reading your deck", A.agent.state)
        assert.is_true(A.set_agent_analysis({
            well = { "agent well" },
            comment = "A sturdy list.",
            swaps = { { out = { name = out_name, n = 1 }, ["in"] = { in_name, 1 } } },
        }, v))
        -- AMENDED S414: the agent's view is its FINDINGS icon's text (its well lines no longer replace the game's:
        -- the game's own findings keep their icons)
        assert.are.equal("answered", A.agent_status())
        assert.is_true(A.select_finding(5, "Red"))
        assert.are.equal("Does well: agent well\nA sturdy list.", writes["engineAnalyserDetail.text"])
        local sw = writes["engineAnalyserSwaps.text"]
        assert.is_truthy(sw:find("out 1 " .. out_name .. ", in 1 " .. in_name, 1, true), sw)
        assert.are.equal("true", writes["engineAnalyserAction_3.interactable"])
        -- Apply changes: the deck changes, passes the check, and the agent's view goes with the old deck
        local n_out = cards[out_name]
        _G.onAnalyserAction_3({ color = "Red" })
        local now = A.sides.mine.custom.cards
        assert.are.equal(n_out - 1, now[out_name] or 0)
        assert.are.equal(1, now[in_name])
        assert.is_true((W.check("thundersteps", now)))
        assert.are.equal(v + 1, A.version)
        -- AMENDED S414: the agent's view went with the old deck: nothing selected, the hint
        assert.is_nil(A.selected)
        assert.are.equal("true", writes["engineAnalyserDetailHint.active"])
        assert.are.equal("false", writes["engineAnalyserAction_3.interactable"])
        assert.is_truthy(writes["engineAnalyserStatus.text"]:find("changes are in your deck", 1, true))
    end)

    it("N3. Apply changes refuses changes that break a rule, and says why", function()
        A.open("Red")
        A.apply_import(import_of("sigrith", "official"))
        local cards = A.sides.mine.custom.cards
        local out_name = next(cards)
        local primal = nil
        for _, e in ipairs(W.pool("thundersteps", "unique")) do
            if WORKSHOP_DATA.card_faction[e.name] == "Primal Blood" then
                primal = e.name
                break
            end
        end
        A.set_agent_analysis({ swaps = { { out = { out_name, 1 }, ["in"] = { primal, 1 } } } })
        local before = DeckBuild.copy_cards(cards)
        assert.is_false(A.apply_changes("Red"))
        assert.are.same(before, A.sides.mine.custom.cards)
        assert.is_truthy(writes["engineAnalyserStatus.text"]:find("Primal Blood", 1, true))
        -- a card the deck does not hold
        A.set_agent_analysis({ swaps = { { out = { "Not In Deck", 1 }, ["in"] = { out_name, 1 } } } })
        assert.is_false(A.apply_changes("Red"))
        assert.is_truthy(writes["engineAnalyserStatus.text"]:find("cannot be made", 1, true))
    end)

    it("N4. what the link stage reads: the deck in use, the analysis, the three best candidates", function()
        A.open("Red")
        assert.is_nil(A.request())
        A.apply_import(import_of("morrida"))
        local req = A.request()
        assert.are.equal(A.version, req.version)
        assert.are.equal("morrida", req.seeker)
        assert.are.same(A.sides.mine.custom.cards, req.cards)
        assert.are.equal(A.analysis, req.analysis)
        assert.are.equal(3, #req.candidates)
        assert.are.equal(contract_candidates("morrida")[1].name, req.candidates[1].name)
    end)
end)

describe("S396 K: the counter column", function()
    it("K1. WorkshopCounter.pick's candidate: its Seeker, list, source and why; 'Counter 1 of n'", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        local cands = contract_candidates("sigrith")
        local c1 = cands[1]
        assert.are.equal(c1.seeker, A.sides.counter.seeker)
        assert.are.equal(c1.kind, A.choice_of("counter").kind)
        assert.are.equal(c1.name, A.choice_of("counter").name)
        assert.are.equal("COUNTER DECK - " .. DecksUI.short_upper(c1.seeker), writes["engineAnalyserName_Counter.text"])
        -- AMENDED (owner, 2026-12-29): no source line (the badges took its place); the line under the title is the
        -- list's readable title only
        assert.is_nil(writes["engineAnalyserSource.text"])
        assert.are.equal(c1.title, writes["engineAnalyserHint_Counter.text"])
        assert.are.equal("why one for " .. c1.seeker .. "\nwhy two for " .. c1.seeker, writes["engineAnalyserWhy.text"])
        assert.are.equal("Counter 1 of " .. #cands .. " (best first)", writes["engineAnalyserCounterOf.text"])
        assert.are.equal("true", writes["engineAnalyserCounterInfo.active"])
    end)

    it("K2. Build another counter: the next candidate, wrapping, and says which of how many", function()
        A.open("Red")
        A.apply_import(import_of("liena"))
        local cands = contract_candidates("liena")
        _G.onAnalyserAction_4({ color = "Red" })
        assert.are.equal(cands[2].seeker, A.sides.counter.seeker)
        assert.are.equal(cands[2].kind, A.choice_of("counter").kind)
        assert.are.equal("Counter 2 of " .. #cands .. " (best first)", writes["engineAnalyserCounterOf.text"])
        for _ = 3, #cands + 1 do
            A.another_counter("Red")
        end
        assert.are.equal(cands[1].name, A.choice_of("counter").name)
        assert.are.equal("Counter 1 of " .. #cands .. " (best first)", writes["engineAnalyserCounterOf.text"])
        -- a new deck starts at the best candidate again
        A.another_counter("Red")
        A.apply_import(other_list("liena")) -- AMENDED S416: another list (the same one is no change)
        assert.are.equal(0, A.counter_skip)
    end)

    it("K3. the two list icons switch the candidate Seeker's lists; Built counter waits for the link stage", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        -- (to Thundersteps' Malediction Stats list, whose Seeker has a top-ranked list too: Build another counter)
        for j, cand in ipairs(contract_candidates("sigrith")) do
            if cand.seeker == "thundersteps" and cand.kind == "community" then
                for _ = 2, j do
                    _G.onAnalyserAction_4({ color = "Red" })
                end
            end
        end
        local seeker = A.sides.counter.seeker
        assert.are.equal("thundersteps", seeker)
        assert.are.equal("community", A.choice_of("counter").kind)
        assert.is_false(A.icon_available("counter", "counter_built"))
        assert.is_false(A.click_icon("counter", 1, "Red"))
        -- AMENDED S420 (owner, 2026-12-30): no agent paired here: the greyed Built counter does nothing
        assert.are_not.equal(A.NO_BUILT, writes["engineAnalyserStatus_Counter.text"])
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.are.equal("ranked", A.choice_of("counter").kind)
        assert.are.equal(DeckBuild.lists_for(seeker).ranked[1].name, A.choice_of("counter").name)
        assert.is_true(A.click_icon("counter", 2, "Red"))
        assert.are.equal("community", A.choice_of("counter").kind)
        -- the built counter: refused when illegal; then live, and picked when asked
        assert.is_false(A.set_built_counter({ seeker = "sigrith", cards = { ["Not A Card"] = 30 } }))
        local cards = DeckBuild.lists_for("griza").community[1].cards
        assert.is_true(A.set_built_counter({ seeker = "griza", cards = cards, based_on = "a list", why = { "w" } }))
        assert.is_true(A.icon_available("counter", "counter_built"))
        assert.are.equal("community", A.choice_of("counter").kind)
        assert.is_true(A.click_icon("counter", 1, "Red"))
        local c = A.choice_of("counter")
        assert.are.equal("built", c.kind)
        assert.are.equal("griza", c.seeker)
        assert.are.equal("COUNTER DECK - GRIZA", writes["engineAnalyserName_Counter.text"])
        assert.are.equal("w", writes["engineAnalyserWhy.text"])
        assert.are.equal(C.gold, writes["engineAnalyserIconRing_Counter_1.color"])
        -- AMENDED (owner, 2026-12-29: "fix the counter disappearing issue"): a new deck in use KEEPS the built
        -- counter, still picked, marked as made against the previous list, until the agent's next one replaces it
        A.apply_import(other_list("sigrith")) -- AMENDED S416: another list (the same one is no change)
        assert.is_true(A.built_counter.stale)
        assert.is_true(A.icon_available("counter", "counter_built"))
        c = A.choice_of("counter")
        assert.are.same({ "built", "griza", true }, { c.kind, c.seeker, c.stale })
        assert.are.equal(A.BUILT_STALE, c.source)
        assert.are.equal("COUNTER DECK - GRIZA", writes["engineAnalyserName_Counter.text"])
        assert.are.equal(C.gold, writes["engineAnalyserIconRing_Counter_1.color"])
        -- (owner, 2026-12-29: the title line names the list it was built from; "a list" matched no candidate, and
        -- the icon's label says it was made for your previous list)
        assert.are.equal("Built by the agent", A._hint_of("counter"))
        assert.are.equal(
            "Built counter\n" .. A.LINE2_STALE,
            writes["engineAnalyserIconLabel_Counter_1.text"] or "Built counter\n" .. A.LINE2_STALE
        )
        -- the test game plays it
        assert.are.same(cards, A.counter_for_play().cards)
        -- the agent's next counter replaces it: fresh again, and still the one picked
        local newer = DeckBuild.lists_for("thundersteps").community[1].cards
        assert.is_true(A.set_built_counter({ seeker = "thundersteps", cards = newer, based_on = "b" }, false))
        c = A.choice_of("counter")
        assert.are.same({ "built", "thundersteps", false }, { c.kind, c.seeker, c.stale })
        assert.are.equal("Built by the agent from b", c.source)
        assert.are.equal("Built by the agent", A._hint_of("counter"))
        -- the list it started from, when the agent named a candidate
        assert.is_true(A.set_built_counter({ seeker = "thundersteps", cards = newer, based_title = "Veloma oct 2026" }))
        assert.are.equal("Built from Veloma oct 2026", A._hint_of("counter"))
    end)

    it("K3b. a kept built counter: not picked stays unpicked; one of your new Seeker goes", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        local cards = DeckBuild.lists_for("griza").community[1].cards
        assert.is_true(A.set_built_counter({ seeker = "griza", cards = cards }))
        A.apply_import(other_list("sigrith")) -- AMENDED S416: another list (the same one is no change)
        assert.is_true(A.built_counter.stale)
        assert.are_not.equal("built", A.choice_of("counter").kind)
        assert.is_true(A.click_icon("counter", 1, "Red"))
        assert.are.equal("built", A.choice_of("counter").kind)
        -- your deck is now Griza's: a counter of your own Seeker is no counter
        A.apply_import(import_of("griza"))
        assert.is_nil(A.built_counter)
        assert.is_false(A.icon_available("counter", "counter_built"))
        assert.are_not.equal("built", A.choice_of("counter").kind)
    end)

    it("K4. without WorkshopCounter: the fallback candidates, never your own Seeker", function()
        rawset(_G, "WorkshopCounter", nil)
        A.open("Red")
        A.apply_import(import_of("griza"))
        assert.are.equal(A._fallback_candidates("griza")[1].seeker, A.sides.counter.seeker)
        assert.are_not.equal("griza", A.sides.counter.seeker)
    end)
end)

describe("S396 P: the test games", function()
    -- AMENDED S412 (owner, 2026-12-30: "we should allow only vs hard"): Play vs Hard is the one test game; there is no
    -- Normal button or handler, and A.play refuses any other level
    it("P1. Play vs Hard: WorkshopPlay.start with your deck and the counter", function()
        -- AMENDED S420 (owner, 2026-12-30): Play vs Hard is the PAIRED Workshop's test game (unpaired it is Play vs
        -- Normal, spec/s420_workshop_unpaired_spec.lua U6): an agent is paired here
        agent_stubbed, agent_before = true, rawget(_G, "AgentLink")
        rawset(_G, "AgentLink", {
            paired = function()
                return true
            end,
        })
        A.open("Red")
        A.apply_import(import_of("polinore"))
        assert.is_nil(rawget(_G, "onAnalyserAction_1"))
        assert.is_false(A.play("normal", "Red"))
        _G.onAnalyserAction_2({ color = "Red" })
        assert.are.equal(1, #calls.play)
        assert.are.equal("hard", calls.play[1].level)
        local mine = calls.play[1].mine
        assert.are.equal("polinore", mine.seeker)
        assert.are.equal("custom", mine.kind)
        assert.are.same(A.sides.mine.custom.cards, mine.cards)
        assert.are.equal(A.sides.mine.custom, mine.custom)
        local counter = calls.play[1].counter
        local cand = contract_candidates("polinore")[1]
        assert.are.equal(cand.seeker, counter.seeker)
        assert.are.equal(cand.kind, counter.kind)
        assert.are.equal(cand.name, counter.name)
        assert.is_false(counter.built)
        assert.are.same(cand.cards, counter.cards)
        -- the built counter goes as a custom deck, built = true
        A.set_built_counter({ seeker = "griza", cards = DeckBuild.lists_for("griza").community[1].cards }, true)
        A.play("hard", "Red")
        assert.are.equal("custom", calls.play[2].counter.kind)
        assert.is_true(calls.play[2].counter.built)
    end)

    it("P2. greyed with the reason while your deck breaks a rule (an import against the faction rule)", function()
        A.open("Red")
        local res = import_of("sigrith", "official")
        local primal = nil
        for name, f in pairs(WORKSHOP_DATA.card_faction) do
            if f == "Primal Blood" and CARD_DB[name].rank == "unique" then
                primal = primal or name
            end
        end
        res.cards[primal] = 1
        -- (the Decks screen's check does not know the faction rule: the import is taken)
        assert.is_true(A.apply_import(res))
        -- (AMENDED S412: one test game, button 2)
        assert.are.equal("false", writes["engineAnalyserAction_2.interactable"])
        local line = writes["engineAnalyserStatus.text"]
        assert.is_truthy(line:find("Your deck breaks a deck rule", 1, true), line)
        assert.is_truthy(line:find(primal, 1, true), line)
        assert.is_false(A.play("hard", "Red"))
        assert.are.same({}, calls.play)
        -- Edit this deck, take the card out, use it: playable
        A.edit_deck("Red")
        for k, t in pairs(A._tiles) do
            if t.entry.name == primal then
                A.tile_click("engineAnalyserTile_" .. k, "Red")
            end
        end
        assert.is_true(A.use_build("Red"))
        assert.are.equal("true", writes["engineAnalyserAction_2.interactable"])
    end)

    it("P3. without WorkshopPlay: the game is not built yet, said on the status line", function()
        rawset(_G, "WorkshopPlay", nil)
        A.open("Red")
        A.apply_import(import_of("polinore"))
        assert.are.equal(A.NO_PLAY, A.action(2, "Red"))
        assert.are.equal(A.NO_PLAY, writes["engineAnalyserStatus.text"])
        -- a start that refuses says why
        rawset(_G, "WorkshopPlay", {
            start = function()
                return false, "the agent is not paired"
            end,
        })
        assert.is_false(A.action(2, "Red"))
        assert.is_truthy(writes["engineAnalyserStatus.text"]:find("the agent is not paired", 1, true))
    end)
end)

describe("S396 F: the review's fix round", function()
    ---To Thundersteps' Malediction Stats candidate (its Seeker has a top-ranked list too), as K3: Build another
    ---counter. Returns its place in the candidates and their count.
    local function to_thundersteps_community()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        local cands = contract_candidates("sigrith")
        local at = nil
        for j, cand in ipairs(cands) do
            if cand.seeker == "thundersteps" and cand.kind == "community" then
                at = j
            end
        end
        for _ = 2, at do
            A.another_counter("Red")
        end
        assert.are.equal("thundersteps", A.sides.counter.seeker)
        assert.are.equal("community", A.choice_of("counter").kind)
        return at, #cands, cands[at]
    end

    ---A legal swap for the deck in use: one copy of a card out, one unique card it lacks in.
    local function a_swap()
        local s = A.sides.mine
        local cards = s.custom.cards
        local out_name = next(cards)
        for _, e in ipairs(W.pool(s.seeker, "unique")) do
            if not cards[e.name] then
                return { { out = { out_name, 1 }, ["in"] = { e.name, 1 } } }
            end
        end
    end

    it(
        "F1. a LOAD still waited for when USE THIS DECK or Apply changes puts a deck in use: its reply is dropped",
        function()
            local pending = {}
            local real = DeckBuild.fetch_import
            DeckBuild.fetch_import = function(_url, cb)
                pending[#pending + 1] = cb
                return true
            end
            local ok, err = pcall(function()
                A.open("Red")
                assert.is_true(A.load_url("Red", "https://malediction.gg/x"))
                assert.are.equal("Reading the deck...", A.sides.mine.status)
                -- the player builds instead, and uses the build
                assert.is_true(A.set_mode("build", "Red"))
                assert.is_true(A.pick_build_seeker(A._index_of("thundersteps"), "Red"))
                A.build.cards = DeckBuild.copy_cards(DeckBuild.lists_for("thundersteps").official.cards)
                assert.is_true(A.use_build("Red"))
                assert.is_nil(A._load)
                local v = A.version
                pending[1](import_of("polinore", "official"), nil)
                assert.are.equal("thundersteps", A.sides.mine.seeker)
                assert.is_true(A.sides.mine.custom.built)
                assert.are.equal(v, A.version)
                -- a LOAD, then Apply changes
                assert.is_true(A.load_url("Red", "https://malediction.gg/y"))
                assert.is_true(A.set_agent_analysis({ swaps = a_swap() }))
                assert.is_true(A.apply_changes("Red"))
                assert.is_nil(A._load)
                assert.are_not.equal("Reading the deck...", A.sides.mine.status)
                v = A.version
                pending[2](import_of("griza", "official"), nil)
                assert.are.equal("thundersteps", A.sides.mine.seeker)
                assert.are.equal(v, A.version)
            end)
            DeckBuild.fetch_import = real
            assert.is_true(ok, tostring(err))
        end
    )

    it("F2. a status line is never left stale: an icon after Build another counter clears its line", function()
        to_thundersteps_community()
        A.another_counter("Red")
        A.another_counter("Red")
        local said = writes["engineAnalyserStatus_Counter.text"]
        assert.is_truthy(said:find("shown", 1, true), said)
        -- back to Thundersteps' list: its icons switch, and the old line goes
        local n = #contract_candidates("sigrith")
        for _ = 1, n - 2 do
            A.another_counter("Red")
        end
        assert.are.equal("thundersteps", A.sides.counter.seeker)
        record()
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.are.equal("", writes["engineAnalyserStatus_Counter.text"])
        -- the analysis column's line: through the same cache (a repaint writes it only when it changes)
        A._say_mid("a line of the analysis column")
        assert.are.equal("a line of the analysis column", writes["engineAnalyserStatus.text"])
        record()
        A._paint_actions()
        assert.is_nil(writes["engineAnalyserStatus.text"], "unchanged: not written again")
        A.say_status("counter", "x")
        A.say_status("counter", "")
        assert.are.equal("", writes["engineAnalyserStatus_Counter.text"])
    end)

    it("F3. another list of the candidate's Seeker: its own why-lines and no 'Counter k of n'", function()
        local at, n, cand = to_thundersteps_community()
        assert.are.equal("why one for thundersteps\nwhy two for thundersteps", writes["engineAnalyserWhy.text"])
        assert.are.equal("Counter " .. at .. " of " .. n .. " (best first)", writes["engineAnalyserCounterOf.text"])
        assert.is_true(A.click_icon("counter", 3, "Red"))
        local ranked = DeckBuild.lists_for("thundersteps").ranked[1]
        assert.are.equal("own why of thundersteps ranked " .. ranked.name, writes["engineAnalyserWhy.text"])
        assert.are.same({ "own why of thundersteps ranked " .. ranked.name }, A.choice_of("counter").why)
        assert.are.equal("", writes["engineAnalyserCounterOf.text"])
        -- back to the candidate's own list: its lines and its place
        assert.is_true(A.click_icon("counter", 2, "Red"))
        assert.are.equal(cand.name, A.choice_of("counter").name)
        assert.are.equal("why one for thundersteps\nwhy two for thundersteps", writes["engineAnalyserWhy.text"])
        assert.are.equal("Counter " .. at .. " of " .. n .. " (best first)", writes["engineAnalyserCounterOf.text"])
        -- without WorkshopCounter.why_of: no lines rather than the candidate's
        WorkshopCounter.why_of = nil
        -- AMENDED S416: a fresh Workshop (the same list imported again is no change: the counter shown would stay)
        A.close(true)
        A.reset()
        to_thundersteps_community()
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.are.equal("", writes["engineAnalyserWhy.text"])
        assert.are.same({}, A.choice_of("counter").why)
    end)

    it("F4. Apply changes keeps the deck's own flag: an imported deck stays imported, a built one built", function()
        A.open("Red")
        A.apply_import(import_of("thundersteps", "official"))
        assert.is_true(A.set_agent_analysis({ swaps = a_swap() }))
        assert.is_true(A.apply_changes("Red"))
        assert.is_nil(A.sides.mine.custom.built)
        assert.are.equal("custom deck, imported", writes["engineAnalyserHint_Mine.text"])
        assert.is_nil(writes["engineAnalyserDeckLine.text"]:find("built here", 1, true))
        -- a built deck stays built
        assert.is_true(A.set_mode("build", "Red"))
        assert.is_true(A.pick_build_seeker(A._index_of("griza"), "Red"))
        A.build.cards = DeckBuild.copy_cards(DeckBuild.lists_for("griza").official.cards)
        assert.is_true(A.use_build("Red"))
        assert.is_true(A.set_agent_analysis({ swaps = a_swap() }))
        assert.is_true(A.apply_changes("Red"))
        assert.is_true(A.sides.mine.custom.built)
        assert.are.equal("custom deck, built here", writes["engineAnalyserHint_Mine.text"])
    end)

    -- AMENDED (owner, 2026-12-29): the line is the title only (its source and the Male Lab pick are the badges')
    it("F5. the counter's hint names a Malediction Stats list by its readable title, never its id", function()
        local _, _, cand = to_thundersteps_community()
        local hint = writes["engineAnalyserHint_Counter.text"]
        assert.are.equal(cand.title, hint)
        assert.are_not.equal(cand.name, cand.title)
        assert.is_nil(hint:find(cand.name, 1, true), hint)
        -- the Seeker's first list shown by its icon (not the candidate) reads the same way
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.is_true(A.click_icon("counter", 2, "Red"))
        assert.are.equal(
            title_of(DeckBuild.lists_for("thundersteps").community[1]),
            writes["engineAnalyserHint_Counter.text"]
        )
    end)
end)
