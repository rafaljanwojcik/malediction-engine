-- S353 (Decks screen build, stage S4): the Deck Analyser (lua/analyser_ui.lua). The main menu's fourth card, the
-- connector pairing with purpose "analysis" (paired: the analyser opens and no game is started; Cancel: back to the
-- menu; purpose "start" unchanged), the three columns painted from the real deck lists, the Seeker chooser, the
-- icons, the custom import, the honest numbers of the analysis column, the enlarged card and Back.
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
-- AMENDED S395: the Workshop's builder rules and their data load with the screen (lua/_build_order.txt)
require("lua.data.workshop_data")
require("lua.deck_build")
require("lua.workshop_build")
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
local writes, order

---AMENDED S395: the counter column follows WorkshopCounter.pick (lua/workshop_counter.lua, not loaded here); without
---it, the stand-in A._fallback_candidates: every other Seeker's first Malediction Stats list in the seeker menu's
---order after yours. The first candidate is what the old A.counter_for rule picked.
local function counter_for(key)
    return A._fallback_candidates(key)[1].seeker
end

---Record UI.setAttribute as writes["id.attr"] = value (the last write wins) and the order of the writes.
local function record()
    writes, order = {}, {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
        order[#order + 1] = id .. "." .. attr .. "=" .. tostring(value)
    end)
end

local function read_src(path)
    local f = assert(io.open(path, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

local function check_balanced(xml)
    local stack = {}
    for slash, name, rest in xml:gmatch("<(/?)([%w]+)([^>]*)>") do
        if slash == "/" then
            local top = table.remove(stack)
            assert.are.equal(top, name, "closing " .. name .. " but " .. tostring(top) .. " is open")
        elseif rest:sub(-1) ~= "/" then
            stack[#stack + 1] = name
        end
    end
    assert.are.equal(0, #stack, "unclosed: " .. table.concat(stack, ","))
end

---Every request AgentLink makes is recorded and stays open until a test answers it.
local web
local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, method, _download, data, _headers, cb)
            web.reqs[#web.reqs + 1] = {
                url = url,
                method = method,
                cb = cb,
                route = tostring(url):match("(/[%w_]+)$"),
                body = data,
            }
            return {}
        end,
    }
end

local function last(route)
    for i = #web.reqs, 1, -1 do
        local r = web.reqs[i]
        if r.route == route and not r.done then
            return r
        end
    end
    return nil
end

local function reply(r, code, text)
    assert(r, "no such request")
    r.done = true
    r.cb({ is_done = true, is_error = code >= 400 or code == 0, response_code = code, text = text or "" })
end

-- AMENDED 2026-12-28 (owner): your column holds only your own deck, loaded by its malediction.gg link (S391); where
-- a test picked your Seeker it now loads that Seeker's box list (or its Malediction Stats list) as your deck.
local function load_deck(key, color, list)
    local lists = DeckBuild.lists_for(key)
    local cards = (list == "community") and lists.community[1].cards or lists.official.cards
    return A.apply_import({
        seeker_name = DECK_LISTS[key].seeker,
        seeker_key = key,
        cards = DeckBuild.copy_cards(cards),
        unknown = {},
        faces = {},
    }, nil, color)
end

local TOKEN_REPLY = '{"ok":true,"token":"tok_S353_secret_0123456789abcdef","protocol":2}'

local bot_calls
local saved_bot

before_each(function()
    s416_press_after_change() -- AMENDED S416
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    record()
    install_web()
    AgentLink.reset()
    AgentLink.purpose = nil
    A.close(true)
    -- AMENDED S395: A.reset (was A.sides = {}): the builder's list and the counter state are session state too
    A.reset()
    UI_Engine.landing_open = true
    bot_calls = {}
    saved_bot = rawget(_G, "Bot")
    rawset(_G, "Bot", {
        setup_vs_bot = function(_p, level, quiet)
            bot_calls[#bot_calls + 1] = "setup_vs_bot " .. tostring(level) .. " " .. tostring(quiet)
        end,
        set_remote = function(seat, on)
            bot_calls[#bot_calls + 1] = "set_remote " .. tostring(seat) .. " " .. tostring(on)
            return true
        end,
    })
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    A.close(true)
    -- AMENDED S395: A.reset (was A.sides = {}): the builder's list and the counter state are session state too
    A.reset()
    AgentLink.reset()
    rawset(_G, "Bot", saved_bot)
    _tts_mock.restore()
end)

-- =========================================================================
-- M. The menu card
-- =========================================================================

describe("S353 M: the main menu's Deck Analyser card", function()
    local function home_xml()
        local xml = UI_Engine.get_xml()
        local s = assert(xml:find('<Panel id="engineLandingHome"', 1, true))
        local e = assert(xml:find('<Panel id="engineLandingBots"', s, true))
        return xml:sub(s, e - 1)
    end

    it("M1. four cards on the home page, the fourth the Deck Analyser, all inside the 1180-wide menu", function()
        local home = home_xml()
        local cards = {}
        for id, w, x in
            home:gmatch(
                '<Panel id="(engineLanding%a+)" width="(%d+)" height="%d+" rectAlignment="MiddleCenter"'
                    .. ' offsetXY="(%-?%d+) %-?%d+">'
            )
        do
            cards[#cards + 1] = { id = id, w = tonumber(w), x = tonumber(x) }
        end
        assert.are.equal(4, #cards)
        assert.are.same(
            { "engineLandingLearn", "engineLandingFriend", "engineLandingBot", "engineLandingAnalyser" },
            { cards[1].id, cards[2].id, cards[3].id, cards[4].id }
        )
        for i, c in ipairs(cards) do
            -- inside the panel (half width 590) and no two cards overlap
            assert.is_true(math.abs(c.x) + c.w / 2 <= 590 - 16, c.id)
            if i > 1 then
                assert.is_true(c.x - c.w / 2 >= cards[i - 1].x + cards[i - 1].w / 2, c.id)
            end
        end
        assert.is_truthy(home:find('onClick="onLandingAnalyser"', 1, true))
        assert.is_truthy(home:find('text="DECK WORKSHOP"', 1, true))
        assert.are.equal("function", type(_G.onLandingAnalyser))
    end)

    it("M2. the card's picture is one registered asset, on one element", function()
        local home = home_xml()
        local known = {}
        for _, a in ipairs(Setup.faction_assets()) do
            known[a.name] = true
        end
        local art = home:match('<Image id="engineLandingAnalyserArt" image="([%w_]+)"')
        assert.is_truthy(art)
        assert.is_true(known[art] == true, tostring(art))
    end)

    it("M3. not paired: the card opens the pairing panel with purpose analysis; the analyser waits", function()
        _G.onLandingAnalyser({ color = "Red" })
        -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
        _G.onLandingWorkshopPair({ color = "Red" })
        assert.are.equal("analysis", AgentLink.purpose)
        assert.are.equal("unpaired", AgentLink.state)
        assert.are.equal("Red", AgentLink.player_color)
        assert.are.equal("true", writes["engineAgentPanel.active"])
        assert.are.equal("false", writes["engineLanding.active"])
        assert.is_false(A.is_open)
        assert.is_nil(writes["engineAnalyserPanel.active"])
        assert.is_truthy(last("/pair_request"))
    end)

    it("M4. paired: the analyser opens; no game is started, no seat armed, no hello sent", function()
        _G.onLandingAnalyser({ color = "Red" })
        -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
        _G.onLandingWorkshopPair({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, TOKEN_REPLY)
        assert.is_true(AgentLink.paired())
        assert.is_true(A.is_open)
        assert.are.equal("true", writes["engineAnalyserPanel.active"])
        assert.are.equal("false", writes["engineAgentPanel.active"])
        assert.are.equal("false", writes["engineLanding.active"])
        assert.are.same({}, bot_calls)
        assert.is_nil(last("/hello"))
        assert.is_false(AgentLink.hello_done == true)
        assert.is_nil(AgentLink.game_id)
        assert.is_nil(AgentLink._pump_running)
    end)

    it("M5. already paired this session: the card skips the panel", function()
        _G.onLandingAnalyser({ color = "Red" })
        -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
        _G.onLandingWorkshopPair({ color = "Red" })
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, TOKEN_REPLY)
        _G.onAnalyserBack()
        assert.is_false(A.is_open)
        local n = #web.reqs
        record()
        _G.onLandingAnalyser({ color = "Red" })
        assert.is_true(A.is_open)
        assert.are.equal("true", writes["engineAnalyserPanel.active"])
        assert.is_nil(writes["engineAgentPanel.active"])
        assert.are.equal(n, #web.reqs)
        assert.are.equal("paired", AgentLink.state)
    end)

    it("M6. Cancel on the panel: back to the menu, the link dropped, the analyser not opened", function()
        _G.onLandingAnalyser({ color = "Red" })
        -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
        _G.onLandingWorkshopPair({ color = "Red" })
        _G.onAgentCancel(nil)
        assert.are.equal("false", writes["engineAgentPanel.active"])
        assert.are.equal("true", writes["engineLanding.active"])
        assert.are.equal("off", AgentLink.state)
        assert.is_false(A.is_open)
        assert.is_nil(writes["engineAnalyserPanel.active"])
    end)

    it("M7. purpose start is unchanged: paired, the agent game starts and the analyser stays shut", function()
        _G.setupVsAgent({ color = "Red" })
        assert.are.equal("start", AgentLink.purpose)
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, TOKEN_REPLY)
        assert.are.same({ "setup_vs_bot hard true", "set_remote player2 true" }, bot_calls)
        assert.are.equal("reload", AgentLink.purpose)
        assert.is_truthy(last("/hello"))
        assert.is_false(A.is_open)
        assert.is_nil(writes["engineAnalyserPanel.active"])
    end)

    it("M8. a menu start while the analysis panel is open cancels the pairing", function()
        _G.onLandingAnalyser({ color = "Red" })
        -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
        _G.onLandingWorkshopPair({ color = "Red" })
        AgentLink.cancel_pending_start()
        assert.are.equal("off", AgentLink.state)
        assert.are.equal("false", writes["engineAgentPanel.active"])
    end)

    it("M9. another game started meanwhile: pairing completes but the analyser does not open", function()
        _G.onLandingAnalyser({ color = "Red" })
        -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
        _G.onLandingWorkshopPair({ color = "Red" })
        State._game_epoch = (State._game_epoch or 0) + 1
        _G.onAgentCodeChanged(nil, "123456")
        _G.onAgentPair(nil)
        reply(last("/pair"), 200, TOKEN_REPLY)
        assert.is_false(A.is_open)
        assert.is_nil(writes["engineAnalyserPanel.active"])
    end)
end)

-- =========================================================================
-- X. The panel's XML
-- =========================================================================

describe("S353 X: the analyser's XML", function()
    it("X1. ASCII, no double hyphen, balanced, unique engine ids; panel and slots declared hidden", function()
        local xml = A.get_xml()
        assert.is_nil(xml:find("[\128-\255]"))
        assert.is_nil(xml:find("--", 1, true))
        check_balanced(xml)
        local seen = {}
        for id in xml:gmatch('id="([^"]+)"') do
            assert.is_truthy(id:find("^engine"), id)
            assert.is_nil(seen[id], id .. " declared twice")
            seen[id] = true
        end
        assert.is_truthy(xml:find('<Panel id="engineAnalyserPanel" active="false"', 1, true))
        for _, cap in ipairs({ "Mine", "Counter" }) do
            local n = 0
            for _ in xml:gmatch('<Panel id="engineAnalyserCard_' .. cap .. '_%d+" active="false"') do
                n = n + 1
            end
            -- AMENDED S412 (owner, 2026-12-30: more room between the counter column's rows): the counter's wall has
            -- its own size, A.slots
            assert.are.equal(A.slots((cap == "Mine") and "mine" or "counter"), n, cap)
        end
        -- no id clashes with the Decks screen or the rest of the engine document
        local others = DecksUI.get_xml() .. UI_Engine.get_xml()
        for id in pairs(seen) do
            assert.is_nil(others:find('id="' .. id .. '"', 1, true), id)
        end
    end)

    it("X2. every handler the XML names is a global function", function()
        local n = 0
        for attr, fn in A.get_xml():gmatch('%s(on%u%a*)="([%w_]+)"') do
            assert.are.equal("function", type(_G[fn]), attr .. "=" .. fn)
            n = n + 1
        end
        assert.is_true(n >= 12 + 6 + 4 + 3 + 3)
    end)

    it("X3. every image is a registered asset; every literal id written is declared literally", function()
        local known = {}
        for _, a in ipairs(Setup.faction_assets()) do
            known[a.name] = true
        end
        for name in A.get_xml():gmatch('image="([%w_]+)"') do
            assert.is_true(known[name] == true, name)
        end
        local src = read_src("lua/analyser_ui.lua")
        local declared = {}
        -- an XML literal (id="...") or a field of an element the module builds (A._text's id = "...")
        for id in src:gmatch('id%s*=%s*"([%w_]+)"') do
            declared[id] = true
        end
        local n = 0
        for _, writer in ipairs({ "_set", "_paint" }) do
            for id in src:gmatch("A%." .. writer .. '%(%s*"([%w_]+)"%s*,') do
                n = n + 1
                assert.is_true(declared[id] == true, id .. " is written but not declared literally")
            end
        end
        assert.is_true(n >= 4)
    end)

    it("X4. one enlarge panel per viewer: Red's only Red sees, Blue's only Blue, All everyone", function()
        local xml = A.get_xml()
        assert.is_truthy(
            xml:find('<Panel id="engineAnalyserBig_Red" active="false" raycastTarget="false" visibility="Red"', 1, true)
        )
        assert.is_truthy(
            xml:find(
                '<Panel id="engineAnalyserBig_Blue" active="false" raycastTarget="false" visibility="Blue"',
                1,
                true
            )
        )
        local all = xml:match('<Panel id="engineAnalyserBig_All"[^>]*>')
        assert.is_truthy(all)
        assert.is_nil(all:find("visibility", 1, true))
    end)

    it(
        "X5. the Seeker row follows the seeker menu's order (lua/setup.lua SEEKER_LIST) and every key has lists",
        function()
            local src = read_src("lua/setup.lua")
            local block = src:match("local SEEKER_LIST = (%b{})")
            local keys = {}
            for k in block:gmatch('key = "([%w_]+)"') do
                keys[#keys + 1] = k
            end
            assert.are.same(keys, A.SEEKERS)
            -- R-UI-3: Setup.seeker_keys() is the menu's order, a fresh array each call; the analyser reads it
            assert.is_function(Setup.seeker_keys)
            local got = Setup.seeker_keys()
            assert.are.same(keys, got)
            assert.are_not.equal(got, Setup.seeker_keys(), "a new table each call")
            got[1] = "changed"
            assert.are.same(keys, Setup.seeker_keys(), "a fresh array: a caller's change never reaches the menu")
            assert.is_truthy(read_src("lua/analyser_ui.lua"):find("Setup.seeker_keys()", 1, true))
            for _, k in ipairs(A.SEEKERS) do
                assert.is_table(DeckBuild.lists_for(k), k)
            end
        end
    )

    it("X6. main.lua installs it and the build order lists it after decks_ui.lua", function()
        assert.is_truthy(read_src("lua/main.lua"):find("AnalyserUI.get_xml()", 1, true))
        local order_txt = read_src("lua/_build_order.txt")
        local d = order_txt:find("decks_ui.lua", 1, true)
        local a = order_txt:find("analyser_ui.lua", 1, true)
        assert.is_truthy(d and a and a > d)
    end)
end)

-- =========================================================================
-- S. The screen
-- =========================================================================

describe("S353 S: the analyser screen", function()
    local function open()
        A.open("Red")
    end

    -- AMENDED 2026-12-28 (owner): it opens with no deck (S391); the loaded deck's Seeker heads your column, and the
    -- Seeker rings are the build mock's now (s391), not your deck's chooser
    it(
        "S1. opens empty; a loaded deck's Seeker heads it; the counter by the rule, on its Malediction Stats list",
        function()
            open()
            assert.are.equal("true", writes["engineAnalyserPanel.active"])
            assert.is_nil(A.sides.mine.seeker)
            assert.are.equal("YOUR DECK", writes["engineAnalyserName_Mine.text"])
            assert.is_true(load_deck("sigrith"))
            assert.are.equal("sigrith", A.sides.mine.seeker)
            assert.are.equal("YOUR DECK - SIGRITH ANDRAVOS", writes["engineAnalyserName_Mine.text"])
            assert.are.equal("engineSeekerPortrait_sigrith", writes["engineAnalyserPortrait_Mine.image"])
            -- the rule: the next Seeker after Sigrith with a community list is Thundersteps (Auric has none)
            -- (AMENDED S395: the fallback candidates while WorkshopCounter is not loaded)
            assert.are.equal("thundersteps", counter_for("sigrith"))
            assert.are.equal("thundersteps", A.sides.counter.seeker)
            assert.are.equal("COUNTER DECK - THUNDERSTEPS", writes["engineAnalyserName_Counter.text"])
            assert.are.equal("community", A.choice_of("counter").kind)
            local cv = DeckBuild.lists_for("thundersteps").community[1]
            assert.are.equal(cv.entries[1].face.url, writes["engineAnalyserCardImg_Counter_1.image"])
            -- your wall: the loaded list, every slot painted or hidden
            local entries = DeckBuild.lists_for("sigrith").official.entries
            for i = 1, A.SLOTS do
                assert.are.equal(
                    entries[i] and "true" or "false",
                    writes["engineAnalyserCard_Mine_" .. i .. ".active"],
                    i
                )
            end
            local e = entries[1]
            assert.are.equal(e.face.url, writes["engineAnalyserCardImg_Mine_1.image"])
            assert.are.equal(tostring(e.face.cols * A.CARD_W), writes["engineAnalyserCardImg_Mine_1.width"])
            assert.are.equal(tostring(e.count), writes["engineAnalyserCardN_Mine_1.text"])
            assert.are.equal(DecksUI.EDGE[e.card_type], writes["engineAnalyserCardEdge_Mine_1.color"])
            assert.are.equal(DecksUI.count_line(entries, false, A.SLOTS), writes["engineAnalyserCount_Mine.text"])
        end
    )

    it(
        "S1b. a repaint writes only what changed (the Decks screen's write cache, U27); a new open writes all",
        function()
            open()
            load_deck("sigrith")
            record()
            A.paint()
            assert.is_nil(writes["engineAnalyserPortrait_Mine.image"], "unchanged: not written again")
            assert.is_nil(writes["engineAnalyserName_Mine.text"])
            assert.is_nil(writes["engineAnalyserCardImg_Mine_1.image"])
            -- a change is written
            -- AMENDED 2026-12-28 (owner): a deck of another Seeker, not a Seeker pick (S391)
            load_deck("thundersteps")
            assert.are.equal("engineSeekerPortrait_thundersteps", writes["engineAnalyserPortrait_Mine.image"])
            -- a new open forgets the cache: everything is written again
            A.close(true)
            record()
            open()
            assert.are.equal("engineSeekerPortrait_thundersteps", writes["engineAnalyserPortrait_Mine.image"])
        end
    )

    -- AMENDED S395: the fallback candidates (WorkshopCounter not loaded): never your own Seeker, each with a list
    it("S2. the counter rule wraps, skips Seekers with no list and never picks your own Seeker", function()
        for _, k in ipairs(A.SEEKERS) do
            local c = counter_for(k)
            assert.are_not.equal(k, c)
            assert.is_truthy(DeckBuild.lists_for(c).community[1], k .. " -> " .. c)
            for _, cand in ipairs(A._fallback_candidates(k)) do
                assert.are_not.equal(k, cand.seeker)
                assert.are.equal("community", cand.kind)
                assert.is_table(cand.why)
            end
        end
        -- liena is last: the rule wraps to the first Seeker with a list (sigrith and auric have none)
        assert.are.equal("thundersteps", counter_for("liena"))
        assert.are.equal("polinore", counter_for("morrida"))
    end)

    -- AMENDED 2026-12-28 (owner): no Seeker chooser in your column (S391): a deck of another Seeker does it
    it("S3. a deck of another Seeker repaints both walls, the counter and the analysis", function()
        open()
        -- (no record() here: since the fix round's write cache a repaint writes only what changed, so `writes`
        -- keeps what each attribute holds, as the table would)
        load_deck("griza")
        assert.are.equal("griza", A.sides.mine.seeker)
        assert.are.equal("YOUR DECK - GRIZA", writes["engineAnalyserName_Mine.text"])
        local mine = DeckBuild.lists_for("griza").official.entries
        assert.are.equal(mine[1].face.url, writes["engineAnalyserCardImg_Mine_1.image"])
        local ck = counter_for("griza")
        assert.are.equal(ck, A.sides.counter.seeker)
        local cv = DeckBuild.lists_for(ck).community[1]
        assert.are.equal(cv.entries[1].face.url, writes["engineAnalyserCardImg_Counter_1.image"])
        assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("Griza", 1, true))
        -- a Seeker whose counter is another Seeker: the counter follows (Polinore -> Mad Jonru)
        load_deck("polinore")
        assert.are.equal("jonru", counter_for("polinore"))
        assert.are.equal("jonru", A.sides.counter.seeker)
        assert.are.equal("COUNTER DECK - MAD JONRU", writes["engineAnalyserName_Counter.text"])
        -- your column offers no other source
        assert.is_false(A.choose("mine", "mstats"))
        assert.are.equal("custom", A.choice_of("mine").kind)
    end)

    -- AMENDED 2026-12-28 (owner): only the counter column has icons (S391); they wake once your deck is loaded
    -- AMENDED S395: the counter's icons are Built counter / Malediction Stats / Top ranked (no Official: a counter is a
    -- community or top-ranked list, or the agent's); Built counter is inert until the link stage gives one
    it("S4. icons: greyed without a list (inert), the picked one gold; the built counter is inert", function()
        open()
        load_deck("sigrith")
        -- AMENDED (owner, 2026-12-29): slot 3 shows the top-ranked list by its source, the malediction.gg mark
        assert.are.same({ "counter_built", "mstats", "counter_mgg" }, A.ICONS.counter)
        assert.is_false(A.click_icon("mine", 2, "Red"))
        -- the counter: Built counter greyed and inert, Malediction Stats picked, Top ranked available
        -- AMENDED S420 (owner, 2026-12-30): no agent paired here: the Built counter says what it needs, and a press on
        -- it does nothing (no status line)
        assert.are.equal("Built counter\nneeds the agent", writes["engineAnalyserIconLabel_Counter_1.text"])
        -- (owner, 2026-12-29: the Strategist's picture, faded, in place of the "C")
        assert.are.equal("#FFFFFF55", writes["engineAnalyserIconImg_Counter_1.color"])
        assert.are.equal(DecksUI.COLOR.gold, writes["engineAnalyserIconRing_Counter_2.color"])
        assert.is_false(_G.onAnalyserIcon_Counter_1({ color = "Red" }) == true)
        assert.is_false(A.click_icon("counter", 1, "Red"))
        assert.are_not.equal(A.NO_BUILT, writes["engineAnalyserStatus_Counter.text"])
        assert.are.equal("community", A.choice_of("counter").kind)
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.are.equal("ranked", A.choice_of("counter").kind)
        assert.are.equal(DecksUI.COLOR.gold, writes["engineAnalyserIconRing_Counter_3.color"])
        assert.are.equal(DecksUI.COLOR.frame, writes["engineAnalyserIconRing_Counter_2.color"])
        local rv = DeckBuild.lists_for("thundersteps").ranked[1].entries
        assert.are.equal(rv[1].face.url, writes["engineAnalyserCardImg_Counter_1.image"])
        -- the counter offers no Custom and no Official
        assert.is_false(A.choose("counter", "custom"))
        assert.is_false(A.choose("counter", "official"))
        -- (the fallback always picks a Seeker with a Malediction Stats list, so its icon is always live)
        load_deck("polinore")
        assert.is_true(A.icon_available("counter", "mstats"))
        -- Mad Jonru's top-ranked list is its Malediction Stats list: Top ranked greyed, as on the Decks screen
        load_deck("jonru")
        assert.are.equal("griza", A.sides.counter.seeker)
        assert.is_false(A.icon_available("counter", "counter_mgg"))
        assert.is_truthy(writes["engineAnalyserIconLabel_Counter_3.text"]:find("same as Stats list", 1, true))
    end)

    it("S5. the analysis column: cards by type and the echo curve, read from your list", function()
        open()
        -- AMENDED 2026-12-28 (owner): your deck is loaded, not picked (S391)
        load_deck("thundersteps")
        local entries = DeckBuild.lists_for("thundersteps").official.entries
        local types = { unit = 0, attachment = 0, channel = 0, swift = 0 }
        local curve = { 0, 0, 0, 0, 0, 0, 0 }
        local total = 0
        for _, e in ipairs(entries) do
            total = total + e.count
            types[e.card_type] = types[e.card_type] + e.count
            local b = math.min(e.echo_cost, 6) + 1
            curve[b] = curve[b] + e.count
        end
        assert.are.equal(30, total)
        for k, t in ipairs(A.TYPES) do
            assert.are.equal(tostring(types[t.key]), writes["engineAnalyserTypeN_" .. k .. ".text"], t.key)
            assert.are.equal(
                tostring(math.floor(A.TRACK_W * types[t.key] / total)),
                writes["engineAnalyserTypeFill_" .. k .. ".width"],
                t.key
            )
        end
        local top = math.max(curve[1], curve[2], curve[3], curve[4], curve[5], curve[6], curve[7])
        for i = 1, 7 do
            local n = curve[i]
            assert.are.equal(n > 0 and "true" or "false", writes["engineAnalyserBar_" .. i .. ".active"], i)
            assert.are.equal(n > 0 and tostring(n) or "", writes["engineAnalyserBarN_" .. i .. ".text"], i)
            if n > 0 then
                local h = math.max(4, math.floor(A.BAR_MAX * n / top))
                assert.are.equal(tostring(h), writes["engineAnalyserBar_" .. i .. ".height"], i)
            end
        end
        -- AMENDED 2026-12-28 (owner): your deck is always a custom deck now (S391)
        assert.are.equal("Your deck: Thundersteps, Custom, 30 cards", writes["engineAnalyserDeckLine.text"])
        -- the community list changes the numbers
        load_deck("thundersteps", nil, "community")
        local st = A.stats(DeckBuild.lists_for("thundersteps").community[1].entries)
        assert.are.equal(tostring(st.types.unit), writes["engineAnalyserTypeN_1.text"])
    end)

    it("S6. A.stats: the buckets, X costs as 0, costs over 5 in 6+", function()
        local st = A.stats({
            { count = 2, card_type = "unit", echo_cost = 0 },
            { count = 3, card_type = "channel", echo_cost = 2 },
            { count = 1, card_type = "swift", echo_cost = 6 },
            { count = 1, card_type = "attachment", echo_cost = 9 },
            { count = 1, card_type = nil, echo_cost = nil },
        })
        assert.are.equal(8, st.total)
        assert.are.same({ unit = 2, attachment = 1, channel = 3, swift = 1 }, st.types)
        assert.are.same({ 3, 0, 3, 0, 0, 0, 2 }, st.curve)
    end)

    it("S6b. the count line counts against the analyser's wall size, not the Decks screen's", function()
        local many = {}
        for i = 1, 33 do
            many[i] = { name = "c" .. i, count = 1, card_type = "unit", echo_cost = 1 }
        end
        assert.is_nil(DecksUI.count_line(many, false, A.SLOTS):find("more not shown", 1, true))
        assert.is_truthy(DecksUI.count_line(many, false, 30):find("3 more not shown", 1, true))
        assert.is_truthy(DecksUI.count_line(many, false):find("1 more not shown", 1, true))
    end)

    -- AMENDED S395: the buttons are real: the two test games call WorkshopPlay.start (not loaded here: they say the
    -- test game is not built yet), Apply changes waits for the agent's changes, Build another counter shows the next
    -- candidate
    it("S7. the buttons: the test games, Apply changes, Build another counter; nothing else happens", function()
        open()
        -- AMENDED 2026-12-28 (owner): inert until your deck is loaded (S391)
        load_deck("sigrith")
        local saved = rawget(_G, "WorkshopPlay")
        finally(function()
            rawset(_G, "WorkshopPlay", saved)
        end)
        rawset(_G, "WorkshopPlay", nil)
        record()
        -- AMENDED S412 (owner, 2026-12-30: "we should allow only vs hard"): Play vs Normal Bot and its handler went
        assert.is_nil(rawget(_G, "onAnalyserAction_1"))
        _G.onAnalyserAction_2({ color = "Red" })
        assert.are.equal(A.NO_PLAY, writes["engineAnalyserStatus.text"])
        _G.onAnalyserAction_3({ color = "Red" })
        assert.are.equal(A.NO_SWAPS, writes["engineAnalyserStatus.text"])
        local first = A.sides.counter.seeker
        _G.onAnalyserAction_4({ color = "Red" })
        assert.are.equal(A._fallback_candidates("sigrith")[2].seeker, A.sides.counter.seeker)
        assert.are_not.equal(first, A.sides.counter.seeker)
        assert.are.same({}, bot_calls)
        assert.is_nil(State.pending_decision)
        assert.is_true(A.is_open)
    end)

    it("S8. Back: the analyser goes and the menu comes back on its home page", function()
        open()
        record()
        _G.onAnalyserBack({ color = "Red" })
        assert.is_false(A.is_open)
        assert.are.equal("false", writes["engineAnalyserPanel.active"])
        assert.are.equal("true", writes["engineLanding.active"])
        assert.are.equal("true", writes["engineLandingHome.active"])
        -- and a menu change of its own (a game starts) takes the analyser down without the menu
        open()
        record()
        UI_Engine.set_vs_bot_menu(false)
        assert.is_false(A.is_open)
        assert.are.equal("false", writes["engineAnalyserPanel.active"])
        assert.are.equal("false", writes["engineLanding.active"])
    end)

    it("S9. a reopen keeps the session's choice", function()
        open()
        -- AMENDED 2026-12-28 (owner): your deck is loaded, not picked (S391)
        load_deck("griza")
        A.back()
        open()
        assert.are.equal("griza", A.sides.mine.seeker)
        assert.are.equal("YOUR DECK - GRIZA", writes["engineAnalyserName_Mine.text"])
    end)
end)

-- =========================================================================
-- C. Custom
-- =========================================================================

describe("S353 C: a custom deck as yours", function()
    local function import_of(key)
        local cv = DeckBuild.lists_for(key).community[1]
        return {
            seeker_name = DECK_LISTS[key].seeker,
            seeker_key = key,
            cards = DeckBuild.copy_cards(cv.cards),
            unknown = {},
            faces = {},
        }
    end

    it("C1. Custom shows the link row; LOAD fetches; a deck of another Seeker switches it and the counter", function()
        local asked, cb = nil, nil
        DeckBuild.fetch_import = function(url, f)
            asked, cb = url, f
            return true
        end
        A.open("Red")
        -- AMENDED 2026-12-28 (owner): the link row is your column's only way in, shown at once (S391); a first deck
        -- names no switch, so a Sigrith deck is loaded first
        assert.are.equal("true", writes["engineAnalyserCustom.active"])
        load_deck("sigrith")
        _G.onAnalyserUrl({ color = "Red" }, "https://malediction.gg/deck/1/tts")
        _G.onAnalyserLoadUrl({ color = "Red" })
        assert.are.equal("https://malediction.gg/deck/1/tts", asked)
        cb(import_of("griza"))
        assert.are.equal("griza", A.sides.mine.seeker)
        assert.are.equal("custom", A.choice_of("mine").kind)
        assert.are.equal(counter_for("griza"), A.sides.counter.seeker)
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Seeker switched to Griza", 1, true))
        -- AMENDED 2026-12-28 (owner): no Custom icon in your column any more (S391)
        assert.is_nil(writes["engineAnalyserIconRing_Mine_3.color"])
        assert.is_truthy(writes["engineAnalyserDeckLine.text"]:find("Custom, 30 cards", 1, true))
    end)

    it("C2. a refused import says why (the Decks screen's check) and keeps the deck", function()
        A.open("Red")
        local bad = import_of("griza")
        bad.unknown = { "Nope" }
        assert.is_false(A.apply_import(bad))
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Custom deck refused", 1, true))
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Nope", 1, true))
        bad = import_of("griza")
        bad.cards[next(bad.cards)] = nil
        record()
        assert.is_false(A.apply_import(bad))
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("Custom deck refused", 1, true))
        assert.is_false(A.apply_import(nil, "the deck builder did not answer (404)"))
        assert.is_truthy(writes["engineAnalyserStatus_Mine.text"]:find("404", 1, true))
        -- AMENDED 2026-12-28 (owner): there was no deck before (S391), and there is none after
        assert.is_nil(A.sides.mine.seeker)
        assert.is_nil(A.sides.mine.custom)
    end)

    -- AMENDED 2026-12-28 (owner): no Seeker pick in your column any more (S391); a reply after the screen closed
    it("C3. a reply after the screen closed changes nothing", function()
        local cb = nil
        DeckBuild.fetch_import = function(_, f)
            cb = f
            return true
        end
        A.open("Red")
        A.load_url("Red", "https://malediction.gg/deck/1/tts")
        A.back()
        cb(import_of("griza"))
        assert.is_nil(A.sides.mine.seeker)
        assert.is_nil(A.sides.mine.custom)
    end)
end)

-- =========================================================================
-- E. The enlarged card
-- =========================================================================

describe("S353 E: the enlarged card", function()
    -- AMENDED S381 (owner, 2026-12-28): beside the hovered card on its column's half (was: over the middle column)
    it("E1. hot seat: the shared panel beside the card, on its half; leaving hides it", function()
        A.open("Red")
        -- AMENDED 2026-12-28 (owner): your column shows your loaded deck only (S391)
        load_deck("sigrith")
        _G.onAnalyserCardHover_Mine({ color = "Red" }, nil, "engineAnalyserCard_Mine_3")
        -- AMENDED S386 (owner, second review): a hover only lifts the card; the full-size card comes on a click
        _G.onAnalyserCardClick_Mine({ color = "Red" }, "-1", "engineAnalyserCard_Mine_3")
        local e = DeckBuild.lists_for("sigrith").official.entries[3]
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        assert.are.equal(e.face.url, writes["engineAnalyserBigImg_All.image"])
        assert.are.equal(tostring(e.face.cols * DecksUI.BIG_W), writes["engineAnalyserBigImg_All.width"])
        local x = tonumber(writes["engineAnalyserBig_All.offsetXY"]:match("^(%-?%d+)"))
        assert.is_true(x >= 0 and x + DecksUI.BIG_W + 6 <= A.PANEL_W / 2)
        _G.onAnalyserCardHoverEnd_Mine({ color = "Red" }, nil, "engineAnalyserCard_Mine_3")
        -- AMENDED 2026-12-28 (owner): it stays when the pointer leaves; a click on it closes it (S390)
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        _G.onAnalyserBigClose({ color = "Red" })
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
        -- the counter's wall too
        _G.onAnalyserCardHover_Counter({ color = "Blue" }, nil, "engineAnalyserCard_Counter_1")
        _G.onAnalyserCardClick_Counter({ color = "Blue" }, "-1", "engineAnalyserCard_Counter_1")
        local cv = DeckBuild.lists_for("thundersteps").community[1]
        assert.are.equal(cv.entries[1].face.url, writes["engineAnalyserBigImg_All.image"])
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
    end)

    it("E2. two seated: the hovering colour's own panel only; a spectator or an empty slot shows nothing", function()
        State.hot_seat = false
        A.open("Red")
        -- AMENDED 2026-12-28 (owner): your column shows your loaded deck only (S391; a scripted load: no owner)
        load_deck("sigrith")
        _G.onAnalyserCardHover_Mine({ color = "Blue" }, nil, "engineAnalyserCard_Mine_1")
        -- AMENDED S386 (owner, second review): a hover only lifts the card; the full-size card comes on a click
        _G.onAnalyserCardClick_Mine({ color = "Blue" }, "-1", "engineAnalyserCard_Mine_1")
        assert.are.equal("true", writes["engineAnalyserBig_Blue.active"])
        assert.is_nil(writes["engineAnalyserBig_Red.active"])
        assert.is_nil(writes["engineAnalyserBig_All.active"])
        assert.is_false(A.hover("mine", "engineAnalyserCard_Mine_1", true, "White"))
        assert.is_false(A.hover("mine", "engineAnalyserCard_Mine_35", true, "Red"))
        assert.is_false(A.hover("mine", "engineDecksCard_Red_1", true, "Red"))
        -- Back takes an enlarged card down with the screen
        A.back()
        assert.are.equal("false", writes["engineAnalyserBig_Blue.active"])
    end)
end)

-- =========================================================================
-- S353 fix round: a custom deck is private to the player who loaded it, exactly as on the Decks screen (session
-- owner); LOAD's race and timeout (U23); the pasted link kept across a Seeker change (U13); the engine switch (U30).
-- =========================================================================

describe("S353 P: a custom deck is its loader's own", function()
    local function import_of(key)
        local cv = DeckBuild.lists_for(key).community[1]
        return {
            seeker_name = DECK_LISTS[key].seeker,
            seeker_key = key,
            cards = DeckBuild.copy_cards(cv.cards),
            unknown = {},
            faces = {},
        }
    end

    local cb
    before_each(function()
        _tts_mock.wait_reset()
        cb = nil
        DeckBuild.fetch_import = function(_, f)
            cb = f
            return true
        end
    end)

    local function load_as(color, key)
        A.open(color)
        A.choose("mine", "custom", color)
        assert.is_true(A.load_url(color, "https://malediction.gg/deck/1/tts"))
        cb(import_of(key))
    end

    it("P1. online: the wall, the link row and the numbers are the loader's only; the others see covers", function()
        State.hot_seat = false
        load_as("Red", "griza")
        assert.are.equal("Red", A.private_owner())
        assert.are.equal("Red", writes["engineAnalyserWall_Mine.visibility"])
        assert.are.equal("Red", writes["engineAnalyserCustom.visibility"])
        assert.are.equal("Red", writes["engineAnalyserNumbers.visibility"])
        assert.are.equal("true", writes["engineAnalyserHidden_Mine.active"])
        assert.are.equal("true", writes["engineAnalyserNumbersHidden.active"])
        for _, key in ipairs({ "engineAnalyserHidden_Mine.visibility", "engineAnalyserNumbersHidden.visibility" }) do
            local cover = "|" .. writes[key] .. "|"
            assert.is_truthy(cover:find("|Blue|", 1, true), key)
            assert.is_falsy(cover:find("|Red|", 1, true), key)
        end
        assert.are.equal("30 cards | custom deck", writes["engineAnalyserCount_Mine.text"])
        -- the counter column is a public list
        assert.are.equal("", writes["engineAnalyserWall_Counter.visibility"] or "")
    end)

    it("P2. online: another colour cannot change the column, enlarge its cards or load over it", function()
        State.hot_seat = false
        load_as("Red", "griza")
        -- AMENDED 2026-12-28 (owner): your column's change is now its way (S391: no Seeker chooser, no icons)
        assert.is_false(A.set_mode("build", "Blue"))
        assert.is_false(A.click_icon("mine", 1, "Blue"))
        assert.is_false(A.load_url("Blue", "https://malediction.gg/deck/2/tts"))
        A.set_url("https://x/y", "Blue")
        assert.are.equal("https://malediction.gg/deck/1/tts", A.sides.mine.url)
        assert.is_false(A.hover("mine", "engineAnalyserCard_Mine_1", true, "Blue"))
        assert.is_nil(writes["engineAnalyserBig_Blue.active"])
        assert.are.equal("custom", A.choice_of("mine").kind)
        -- the owner can
        assert.is_true(A.hover("mine", "engineAnalyserCard_Mine_1", true, "Red"))
        assert.is_true(A.set_mode("build", "Red"))
        assert.is_true(A.set_mode("link", "Red"))
        -- AMENDED 2026-12-28 (owner): no box deck to go back to (S391); a scripted load (no colour) is everyone's
        load_deck("griza")
        assert.is_nil(A.private_owner())
        assert.is_true(A.set_mode("build", "Blue"))
        assert.is_true(A.set_mode("link", "Blue"))
        assert.are.equal("", writes["engineAnalyserWall_Mine.visibility"])
        assert.are.equal("false", writes["engineAnalyserHidden_Mine.active"])
    end)

    it("P3. hot seat: shown to all; a second player sitting down hides it at once", function()
        load_as("Red", "griza")
        assert.is_nil(A.private_owner())
        assert.are.equal("", writes["engineAnalyserWall_Mine.visibility"] or "")
        local saved = rawget(_G, "Bridge")
        rawset(_G, "Bridge", {
            refresh_hot_seat = function()
                State.hot_seat = false
            end,
        })
        local ok, err = pcall(onPlayerChangeColor, "Blue")
        rawset(_G, "Bridge", saved)
        assert.is_true(ok, tostring(err))
        assert.are.equal("Red", writes["engineAnalyserWall_Mine.visibility"])
        assert.are.equal("Red", writes["engineAnalyserNumbers.visibility"])
    end)

    it("P4. online a refusal's reason goes to the loader's chat; the status line only says it was refused", function()
        State.hot_seat = false
        local told = {}
        local saved = rawget(_G, "Bridge")
        rawset(_G, "Bridge", {
            tell = function(who, msg)
                told[#told + 1] = { who = who, msg = msg }
                return true
            end,
        })
        A.open("Blue")
        A.choose("mine", "custom", "Blue")
        A.load_url("Blue", "https://malediction.gg/deck/1/tts")
        local bad = import_of("griza")
        bad.unknown = { "Secret Tech Card" }
        cb(bad)
        local line = writes["engineAnalyserStatus_Mine.text"]
        assert.is_falsy(line:find("Secret Tech Card", 1, true), line)
        rawset(_G, "Bridge", saved)
        assert.are.equal("Blue", told[1].who)
        assert.is_truthy(told[1].msg:find("Secret Tech Card", 1, true))
    end)

    it("P5. LOAD: only the latest reply is used; no reply in time says so", function()
        local cbs = {}
        DeckBuild.fetch_import = function(_, f)
            cbs[#cbs + 1] = f
            return true
        end
        A.open("Red")
        A.choose("mine", "custom")
        A.load_url("Red", "https://malediction.gg/deck/1/tts")
        A.load_url("Red", "https://malediction.gg/deck/2/tts")
        cbs[2](import_of("thundersteps"))
        cbs[1](import_of("griza"))
        assert.are.equal("thundersteps", A.sides.mine.seeker)
        A.load_url("Red", "https://malediction.gg/deck/3/tts")
        _tts_mock.wait_timeout()
        -- (S356) the Decks screen's timeout line, which says where to allow the request
        assert.are.equal(DecksUI.TIMEOUT_LINE, writes["engineAnalyserStatus_Mine.text"])
        cbs[3](import_of("griza"))
        assert.are.equal("thundersteps", A.sides.mine.seeker)
    end)

    -- AMENDED 2026-12-28 (owner): no Seeker change in your column (S391); kept across the mock and back, and across
    -- imports, the second of which switches the Seeker
    it("P6. the pasted link is kept across the mock and across an import that switches the Seeker", function()
        A.open("Red")
        A.set_url("https://malediction.gg/deck/7/tts")
        A.set_mode("build")
        A.set_mode("link")
        assert.are.equal("https://malediction.gg/deck/7/tts", A.sides.mine.url)
        A.load_url("Red")
        cb(import_of("griza"))
        assert.are.equal("griza", A.sides.mine.seeker)
        A.load_url("Red")
        cb(import_of("thundersteps"))
        assert.are.equal("thundersteps", A.sides.mine.seeker)
        assert.are.equal("https://malediction.gg/deck/7/tts", A.sides.mine.url)
    end)

    it("P7. the analyser opens with the engine switch off too (it starts no game; the owner's call, U30)", function()
        local saved = rawget(_G, "EngineMode")
        local saved_paired = AgentLink.paired
        -- both stubs are put back even when an assertion fails: a kept paired() stub made every later M test read
        -- "already paired" (the shuffled suite, seed 1743614403)
        finally(function()
            rawset(_G, "EngineMode", saved)
            AgentLink.paired = saved_paired
        end)
        rawset(_G, "EngineMode", {
            enabled = function()
                return false
            end,
        })
        AgentLink.paired = function()
            return true
        end
        assert.are.equal("open", A.start("Red"))
        assert.is_true(A.is_open)
        assert.are.same({}, bot_calls)
    end)
end)

describe("S353 H: the menu card glows only under the pointer", function()
    it("H1. dark and frameless at rest; gold frame and warm ground on enter; back on exit", function()
        local src = io.open("lua/ui.lua", "r"):read("*a")
        assert.is_truthy(src:find('id="engineLandingAnalyserBg" color="#141012F2" outline="#F0C85A00"', 1, true))
        assert.is_truthy(src:find('onMouseEnter="onLandingAnalyserEnter" onMouseExit="onLandingAnalyserExit"', 1, true))
        local set = {}
        local old = UI.setAttribute
        rawset(UI, "setAttribute", function(id, k, v)
            set[id .. "." .. k] = v
        end)
        _G.onLandingAnalyserEnter()
        assert.are.equal("#2A2416F2", set["engineLandingAnalyserBg.color"])
        assert.are.equal("#F0C85A", set["engineLandingAnalyserBg.outline"])
        _G.onLandingAnalyserExit()
        assert.are.equal("#141012F2", set["engineLandingAnalyserBg.color"])
        assert.are.equal("#F0C85A00", set["engineLandingAnalyserBg.outline"])
        rawset(UI, "setAttribute", old)
    end)
end)
