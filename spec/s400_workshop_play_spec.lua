-- S400 (Deck Workshop, stage D and the link wiring): the test game against the counter deck (lua/workshop_play.lua:
-- the menu's own start for the level, both Seekers picked, the Decks screen preset and locked, READY into the normal
-- confirm; AMENDED S412, owner 2026-12-30: Hard only, and the confirm runs at once, no READY and no START press), the
-- agent link wired into the Workshop screen (lua/analyser_ui.lua: asked on open and on every change of
-- the deck in use, debounced, cancelled on close; its answer painted), and three corrections (the counter reasons
-- speak to the player; a matchup or a "heavy on" line only when it is a reason; the Top ranked icon's glyph).
-- Real data throughout: the shipped lists (lua/data/deck_lists.lua), the Workshop data, the real WorkshopBuild /
-- WorkshopAnalysis / WorkshopCounter, the real Setup and DecksUI. Stubbed: the table furniture (Setup.start_standard,
-- the unpack) and the bot's own loop (Bot), as s354 does; AgentLink is the real one with a WebRequest mock (s399's)
-- for the link, and a stand-in for the Hard start (its reuse_start is s156's).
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
local W = WorkshopAnalysis
local C = WorkshopCounter

local writes
local calls
local unpacked
local saved = {}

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

local function import_of(key, kind)
    local lists = DeckBuild.lists_for(key)
    local cards = (kind == "official" or not lists.community[1]) and lists.official.cards or lists.community[1].cards
    return {
        seeker_name = DECK_LISTS[key].seeker,
        seeker_key = key,
        cards = DeckBuild.copy_cards(cards),
        unknown = {},
        faces = {},
    }
end

-- the WebRequest mock (s399's): every request kept until answered
local web
local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, _method, _download, data, headers, cb)
            local r = {
                url = url,
                data = data,
                headers = headers or {},
                cb = cb,
                route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$"),
            }
            r.body = AL.decode(data)
            table.insert(web.reqs, r)
            return {}
        end,
    }
end

local function open_req(route)
    local l = nil
    for _, r in ipairs(web.reqs) do
        if not r.done and r.route == route then
            l = r
        end
    end
    return l
end

local function count(route)
    local n = 0
    for _, r in ipairs(web.reqs) do
        if r.route == route then
            n = n + 1
        end
    end
    return n
end

local function reply(r, code, body)
    assert(r, "no such request")
    assert(not r.done, "a request is answered once")
    r.done = true
    local text = type(body) == "table" and AgentView.json(body) or body
    r.cb({ is_done = true, is_error = code >= 400, response_code = code, text = text or "" })
end

---Paired the way the Workshop is: the menu's Deck Workshop card (AnalyserUI.start -> the pairing panel, purpose
---"analysis"), the code, the token; paired, AgentLink opens the Workshop itself.
local function pair()
    A.start("Red")
    -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
    _G.onLandingWorkshopPair({ color = "Red" })
    assert.are.equal("analysis", AL.purpose)
    AL.typed = "123456"
    assert.is_true(AL.pair("123456"))
    reply(open_req("/pair"), 200, { ok = true, token = "tok_S400_workshop_0123456789abcdef", protocol = 2 })
    assert.are.equal("paired", AL.state)
    assert.is_true(A.is_open)
end

---A Bot with what the menu's starts call (the real one starts its loop: the bot specs' business), as s354.
local function stub_bot()
    stub(_G, "Bot", {
        setup_vs_bot = function(player, level, quiet)
            calls.bot[#calls.bot + 1] = { player = player, level = level, quiet = quiet }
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

---The Hard start's stand-in: AgentLink.reuse_start as s156 drives it (the agent's start: Bot.setup_vs_bot quiet,
---the remote flag on Blue, a game id), and the Decks hook that tells the connector its deck. (AMENDED S412: the
---Workshop's own request reads not paired, so the counter column shows a ready-made list, as these tests expect,
---rather than the grey panel of a Built counter being built: spec/s412_workshop_review_spec covers that.)
local function stub_agent(paired)
    calls.styles = {}
    stub(_G, "AgentLink", {
        paired = function()
            return paired
        end,
        game_id = nil,
        reuse_start = function(color)
            calls.reuse = (calls.reuse or 0) + 1
            calls.reuse_color = color
            Bot.setup_vs_bot(nil, "hard", true)
            State.remote_players.player2 = true
            AgentLink.game_id = "g400"
            return true
        end,
        on_hard_style_ready = function(style, seeker, deck)
            calls.styles[#calls.styles + 1] = { style = style, seeker = seeker, deck = deck }
            return true
        end,
        workshop_cancel = function()
            calls.cancel = (calls.cancel or 0) + 1
        end,
        workshop_paired = function()
            return false
        end,
        workshop_ask = function() end,
        setup_settled = function()
            return "ok", nil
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
    install_web()
    AL.reset()
    AL._parked = {}
    AL.workshop_cancel()
    calls = { bot = {}, starts = 0 }
    unpacked = {}
    calls.chat = {}
    stub(_G, "printToAll", function(msg)
        calls.chat[#calls.chat + 1] = tostring(msg)
    end)
    stub(Setup, "start_standard", function()
        calls.starts = calls.starts + 1
        -- (fix round) the real one resets the game first (Setup.reset_for_new_game -> State.init): a new game epoch
        State._game_epoch = (State._game_epoch or 0) + 1
    end)
    stub(Setup, "unpack_deck_box", function(guid, color, on_complete, _progress, opts)
        unpacked[#unpacked + 1] = { guid = guid, color = color, done = on_complete, opts = opts }
    end)
    stub(Setup, "lay_out_imported_standees", function(_pk, on_done)
        on_done()
    end)
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    stub(_G, "EngineMode", {
        enabled = false,
        set_enabled = function(on)
            EngineMode.enabled = on and true or false
            calls.engine_on = on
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
    AL.workshop_cancel()
    AL.reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    _tts_mock.restore()
end)

---The Workshop open with a deck in use, as a player gets there (open, import by link), not paired.
local function workshop_with(key, kind)
    A.open("Red")
    assert.is_true(A.apply_import(import_of(key, kind), nil, "Red"))
    return A.choice_of("counter")
end

-- =====================================================================================================================
describe("S400 T: the test game against the counter deck", function()
    -- AMENDED S412 (owner, 2026-12-30): Hard only (was: Play vs Normal Bot, the menu's Normal start), and the Decks
    -- screen's confirm runs at once (was: the choose stage, waiting for READY)
    it(
        "T1. Play vs Hard: the Workshop goes, the agent's start, both Seekers, the Decks screen preset and confirmed",
        function()
            stub_bot()
            stub_agent(true)
            local counter = workshop_with("thundersteps")
            local mine = A.sides.mine.custom.cards
            assert.is_true(A.action(2, "Red"))
            -- the Workshop closed (the link request with it), the agent's start: level key "hard", quiet
            assert.is_false(A.is_open)
            assert.are.equal("false", writes["engineAnalyserPanel.active"])
            assert.are.equal(1, calls.reuse)
            assert.are.equal(1, #calls.bot)
            assert.are.equal("hard", calls.bot[1].level)
            assert.is_true(calls.bot[1].quiet)
            assert.are.equal(1, calls.starts)
            -- both Seekers picked, the Decks screen open and confirmed: its loading
            assert.are.same({ red = "thundersteps", blue = counter.seeker }, Setup.get_seeker_selection())
            assert.are.equal("loading", D.stage)
            assert.are.equal("false", writes["seekerPanel.active"])
            assert.are.equal("true", writes["engineDecksPanel.active"])
            -- Red: your deck, as a custom deck; Blue: the counter's own list
            local red, blue = D.choice_of("red"), D.choice_of("blue")
            assert.are.equal("custom", red.kind)
            assert.are.same(mine, red.cards)
            assert.are.equal(counter.kind, blue.kind)
            assert.are.equal(counter.name, blue.name)
            assert.are.same(counter.cards, blue.cards)
            assert.are.equal(counter.seeker, blue.seeker)
            assert.are.equal("agent", D.sides.blue.role)
            -- both locked, with the line; the walls are the two decks
            for _, cap in ipairs({ "Red", "Blue" }) do
                assert.are.equal(D.PRESET_LINE, writes["engineDecksHint_" .. cap .. ".text"], cap)
            end
            assert.are.equal("Deck Workshop test game", D.PRESET_LINE)
            assert.are.equal("false", writes["engineDecksCustom_Red.active"])
            assert.are.equal(DeckBuild.total(mine), DeckBuild.total(red.cards))
            assert.are.same(DeckBuild.entries(counter.cards), D.entries_of("blue"))
            -- ready for the player (no READY press); the chat line names no button to press
            assert.is_true(D.sides.red.ready)
            -- AMENDED 2026-12-30 (owner: "it shouldnt happen automatically"): no automatic start any more
            -- AMENDED S420 fix round: D.auto_start went (nothing set it); START is never pressed for the player
            assert.is_nil(D.auto_start)
            assert.are.equal("hard", P.last.level)
            assert.is_nil(table.concat(calls.chat, "\n"):find("Press READY", 1, true))
        end
    )

    -- AMENDED S412: Play vs Hard (was Normal); the normal confirm runs at once (was: at READY), and when the loading is
    -- done the game starts with no START press (was: the Start state)
    it("T2. locked: no icon, link or LOAD changes a half; the normal confirm runs with the two decks", function()
        stub_bot()
        stub_agent(true)
        stub(Setup, "commit_start_game", function()
            calls.commit = (calls.commit or 0) + 1
            D.close()
        end)
        local counter = workshop_with("polinore")
        assert.is_true(A.action(2, "Red"))
        local before = D.choice_of("blue")
        for n = 1, D.ICON_SLOTS do
            assert.is_false(D.click_icon("red", n, nil), n)
            assert.is_false(D.click_icon("blue", n, nil), n)
        end
        assert.is_false(D.choose("blue", "official"))
        D.set_url("red", "https://malediction.gg/x", nil)
        assert.are.equal("", D.sides.red.url)
        assert.is_false(D.load_url("red", nil, "https://malediction.gg/x"))
        assert.are.same(before, D.choice_of("blue"))
        -- the locked icons: the deck's own picked, the rest greyed with their own labels
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Red_4.color"])
        -- (AMENDED S412: the agent half's locked icons are its styles, the one it plays lit)
        -- AMENDED S419 (owner, 2026-12-30): the agent half's icons are its three decks then its two styles: the
        -- preset deck's icon lit (none for a top-ranked list, which has no Decks-screen icon) and its style's
        local bs = D.sides.blue
        for n, key in ipairs(D.ROLE_ICONS.agent) do
            local lit = D.PLAY_OF[key] and D.play_picked(bs, key) or D.PRESET_ICON[bs.preset.kind] == key
            local want = lit and D.COLOR.gold or D.COLOR.frame
            assert.are.equal(want, writes["engineDecksIconRing_Blue_" .. n .. ".color"], key)
        end
        -- the normal confirm (Setup.confirm_decks) unpacked both boxes and builds the two lists; READY is not there
        assert.are.equal("loading", D.stage)
        assert.is_false(D.click_ready("red", nil))
        assert.are.equal(2, #unpacked)
        local by = {}
        for _, u in ipairs(unpacked) do
            by[u.color] = u
        end
        assert.are.same(A.sides.mine.custom.cards, by.Red.opts.cards)
        assert.are.same(counter.cards, by.Blue.opts.cards)
        assert.are.equal("custom", State.players.player1.deck_source.kind)
        assert.are.equal(counter.kind, State.players.player2.deck_source.kind)
        assert.are.equal(counter.name, State.players.player2.deck_source.name)
        for _, u in ipairs(unpacked) do
            u.done()
        end
        -- (AMENDED S412: the game started with no START press. AMENDED 2026-12-30, owner: "it shouldnt happen
        -- automatically, and they should end the same way": START THE GAME shows and the player presses it)
        assert.are.equal("setup_ready", State.pending_decision.type)
        assert.are.equal(0, calls.commit or 0)
        assert.are.equal("start", D.stage)
        assert.is_true(D.click_start(nil))
        assert.is_nil(State.pending_decision)
        assert.are.equal(1, calls.commit)
        assert.is_nil(D.stage)
    end)

    -- AMENDED S412: the agent's seat (was the bot's, Play vs Normal Bot), no READY press
    it("T3. the built counter plays as a custom deck on the agent's seat", function()
        stub_bot()
        stub_agent(true)
        workshop_with("sigrith")
        local built = DeckBuild.lists_for("griza").community[1].cards
        assert.is_true(A.set_built_counter({ seeker = "griza", cards = built, based_on = "x", why = { "w" } }, true))
        assert.is_true(A.action(2, "Red"))
        local blue = D.choice_of("blue")
        assert.are.equal("custom", blue.kind)
        assert.are.equal("Built counter", blue.name)
        assert.are.equal("griza", blue.seeker)
        assert.are.same(built, blue.cards)
        assert.are.equal("griza", Setup.get_seeker_selection().blue)
        local blue_unpack = nil
        for _, u in ipairs(unpacked) do
            if u.color == "Blue" then
                blue_unpack = u
            end
        end
        assert.are.same(built, blue_unpack.opts.cards)
        assert.are.equal("custom", State.players.player2.deck_source.kind)
    end)

    it(
        "T4. Play vs Hard: the agent's start on the kept pairing, the agent half locked, its deck told at once",
        function()
            stub_bot()
            stub_agent(true)
            local counter = workshop_with("thundersteps")
            assert.is_true(A.action(2, "Red"))
            assert.are.equal(1, calls.reuse)
            assert.are.equal("Red", calls.reuse_color)
            assert.is_true((calls.cancel or 0) >= 1)
            assert.are.equal("agent", D.sides.blue.role)
            -- (AMENDED S412: confirmed at once, no READY press: was "choose")
            assert.are.equal("loading", D.stage)
            -- the agent half: its style lit and locked; (AMENDED S407 round 5) its badges credit the counter deck;
            -- (AMENDED S409) the style is DecksUI.counter_style's (a top-ranked Male Lab pick plays the Male Lab style)
            local style = D.counter_style(A.counter_for_play())
            assert.are.equal(style, D.sides.blue.style)
            local deck_badge = (counter.kind == "malelab") and nil or D.PRESET_BADGE[counter.kind]
            if deck_badge then
                assert.are.equal("true", writes["engineDecksBadge_Blue_deck_" .. deck_badge .. ".active"])
            end
            assert.is_false(D.click_style("blue", 1, nil))
            assert.are.equal(1, #calls.styles)
            local told = calls.styles[1]
            -- (AMENDED S407: the style is sent as it is; no D.SENT_STYLE map any more)
            assert.are.equal(style, told.style)
            assert.are.equal(counter.seeker, told.seeker)
            assert.are.same({ kind = counter.kind, name = counter.name }, told.deck)
            assert.are.equal("hard", P.last.level)
        end
    )

    -- AMENDED S409 (owner, 2026-12-29): a ranked list plays the Male Lab style when it is the Male Lab pick (Base
    -- otherwise); the built counter plays a Strategist with its list, base, uses and why (spec/s409_hard_counter_spec)
    it("T5. Hard: a community counter is told as that very list, a ranked one by DecksUI.counter_style", function()
        stub_bot()
        for _, want in ipairs({ "community", "ranked" }) do
            stub_agent(true)
            Setup.clear_seeker("red")
            Setup.clear_seeker("blue")
            D.reset()
            State.remote_players = {}
            workshop_with("griza")
            -- to the first candidate of that kind (Build another counter, as a player does)
            for _ = 1, 40 do
                if A.choice_of("counter").kind == want then
                    break
                end
                A.another_counter("Red")
            end
            local c = A.choice_of("counter")
            assert.are.equal(want, c.kind)
            local pick = A.counter_for_play().pick
            assert.is_true(A.action(2, "Red"))
            -- (AMENDED S412: told at once, no READY press)
            local told = calls.styles[1]
            -- AMENDED S420 (owner, 2026-12-30): a Stats list that is the Male Lab pick plays "malelab"
            local style = (want == "community") and (pick and "malelab" or "mstats")
                or (pick and "malelab" or "official")
            assert.are.equal(style, told.style, want)
            assert.are.same({ kind = want, name = c.name }, told.deck, want)
        end
        -- and the built counter (no base list named): the plain Strategist, a custom deck with its cards
        stub_agent(true)
        Setup.clear_seeker("red")
        Setup.clear_seeker("blue")
        D.reset()
        State.remote_players = {}
        workshop_with("griza")
        local built = DeckBuild.lists_for("polinore").community[1].cards
        assert.is_true(A.set_built_counter({ seeker = "polinore", cards = built }, true))
        assert.is_true(A.action(2, "Red"))
        assert.are.equal("strategist", calls.styles[1].style)
        local deck = calls.styles[1].deck
        assert.are.same({ "custom", "Built counter", true }, { deck.kind, deck.name, deck.built })
        assert.are.same(built, deck.cards)
    end)

    it("T6. refusals change nothing: Hard not paired, the agent busy, a bad level or deck", function()
        stub_bot()
        stub_agent(false)
        workshop_with("liena")
        -- AMENDED S420 (owner, 2026-12-30): not paired, the Workshop's button is Play vs Normal Bot
        -- (spec/s420_workshop_unpaired_spec.lua U6): the Hard start's own refusal is WorkshopPlay's
        assert.is_false(A.play("hard", "Red"))
        local ok0, why0 = P.start("hard", A.mine_for_play(), A.counter_for_play(), "Red")
        assert.is_false(ok0)
        assert.are.equal(P.TEXT.not_paired, why0)
        assert.is_true(A.is_open)
        assert.are.equal(0, #calls.bot)
        assert.is_truthy(P.TEXT.not_paired:find("Pair your agent first", 1, true))
        -- paired, but still attached to a game
        stub_agent(true)
        AgentLink.game_id = "old"
        assert.is_false(A.action(2, "Red"))
        assert.are.equal(0, #calls.bot)
        assert.is_truthy(writes["engineAnalyserStatus.text"]:find(P.TEXT.busy, 1, true))
        AgentLink.game_id = nil
        -- the module's own checks
        local mine, counter = A.mine_for_play(), A.counter_for_play()
        local ok, why = P.start("easy", mine, counter)
        assert.is_false(ok)
        assert.are.equal(P.TEXT.level, why)
        -- (AMENDED S412: "normal" is a bad level too now; AMENDED S420: "normal" is the unpaired Workshop's again,
        -- spec/s420_workshop_unpaired_spec.lua U6)
        ok, why = P.start("hard", nil, counter)
        assert.is_false(ok)
        assert.are.equal(P.TEXT.mine, why)
        ok, why = P.start("hard", mine, { seeker = "nobody", cards = { X = 1 } })
        assert.are.equal(P.TEXT.seeker, why)
        assert.is_false(ok)
        assert.are.equal(0, #calls.bot)
        assert.is_true(A.is_open)
    end)

    it("T7. a Hard start the link refuses after all brings the Workshop back as it was", function()
        stub_bot()
        stub_agent(true)
        AgentLink.reuse_start = function()
            return false
        end
        workshop_with("morrida")
        local v = A.version
        assert.is_false(A.action(2, "Red"))
        assert.is_true(A.is_open)
        assert.are.equal(v, A.version)
        assert.are.equal(0, #calls.bot)
        assert.is_truthy(writes["engineAnalyserStatus.text"]:find(P.TEXT.busy, 1, true))
    end)

    -- AMENDED S412: through Play vs Hard (was Normal): the agent's start calls Bot.setup_vs_bot, which throws
    it("T9. (fix round) a failure before the table is set up: said in chat, and the Workshop comes back", function()
        stub_bot()
        stub_agent(true)
        Bot.setup_vs_bot = function()
            error("no bot here")
        end
        workshop_with("morrida")
        local v = A.version
        assert.is_false(A.action(2, "Red"))
        assert.is_true(A.is_open)
        assert.are.equal(v, A.version)
        assert.are.equal(0, calls.starts)
        local said = table.concat(calls.chat, "\n")
        assert.is_truthy(said:find("[Workshop] The test game could not start", 1, true), said)
        assert.is_truthy(said:find("no bot here", 1, true), said)
    end)

    -- AMENDED S412: through Play vs Hard (was Normal)
    it("T10. (fix round) a failure after the table is set up: said in chat; the table stays", function()
        stub_bot()
        stub_agent(true)
        workshop_with("morrida")
        stub(Setup, "open_decks", function()
            return false
        end)
        assert.is_false(A.action(2, "Red"))
        assert.are.equal(1, calls.starts)
        assert.is_false(A.is_open, "the table is set up: the Workshop does not come back over it")
        local said = table.concat(calls.chat, "\n")
        assert.is_truthy(said:find(P.TEXT.no_decks, 1, true), said)
        assert.is_nil(P.last)
    end)

    it("T11. (fix round) Hard: the link took the start but no game started -- no Seekers, no Decks screen", function()
        stub_bot()
        stub_agent(true)
        AgentLink.reason = "another game was started from the menu meanwhile"
        AgentLink.reuse_start = function()
            calls.reuse = (calls.reuse or 0) + 1
            return true -- the start was taken, then refused inside (AL._on_paired: no game id, no table)
        end
        workshop_with("morrida")
        assert.is_false(A.action(2, "Red"))
        assert.are.equal(1, calls.reuse)
        assert.are.equal(0, calls.starts)
        assert.is_nil(Setup.get_seeker_selection().red)
        assert.are_not.equal("choose", D.stage)
        assert.is_true(A.is_open, "nothing was set up: the Workshop comes back")
        local said = table.concat(calls.chat, "\n")
        assert.is_truthy(said:find("[Workshop]", 1, true), said)
        assert.is_truthy(said:find("another game was started", 1, true), said)
        -- the table set up but the agent's game not attached: said, the table stays
        AgentLink.reuse_start = function()
            Bot.setup_vs_bot(nil, "hard", true)
            return true
        end
        AgentLink.reason = nil
        calls.chat = {}
        assert.is_false(A.action(2, "Red"))
        assert.is_false(A.is_open)
        assert.is_nil(Setup.get_seeker_selection().red)
        assert.is_truthy(table.concat(calls.chat, "\n"):find("[Workshop]", 1, true))
    end)

    it(
        "T8. the menu's own starts are untouched: no preset, the halves unlocked, the recommended option by default",
        function()
            stub_bot()
            Bot.setup_vs_bot(nil, "hard")
            Setup.select_seeker("red", "sigrith")
            Setup.select_seeker("blue", "griza")
            assert.is_true(Setup.open_decks())
            -- AMENDED S407: a half opens on the recommended option (was: Official): Sigrith's Male Lab pick; Griza's
            -- Male Lab pick is its Malediction Stats list, so the bot half opens on that list
            local want = { red = "malelab", blue = "community" }
            for _, side in ipairs({ "red", "blue" }) do
                assert.is_nil(D.sides[side].preset)
                assert.is_nil(D.sides[side].locked)
                assert.are.equal(want[side], D.choice_of(side).kind, side)
            end
            assert.are_not.equal(D.PRESET_LINE, writes["engineDecksHint_Red.text"])
            assert.is_true(D.choose("blue", "mstats"))
            -- a preset is forgotten by the next open
            assert.is_true(D.preset({
                red = { seeker = "sigrith", kind = "custom", cards = DeckBuild.lists_for("sigrith").official.cards },
                blue = { seeker = "griza", kind = "official", cards = DeckBuild.lists_for("griza").official.cards },
            }))
            assert.is_true(D.sides.red.locked)
            -- a counter that is not its Seeker's first list: that very list plays, and its wall shows
            local pol = DeckBuild.lists_for("polinore").community
            assert.is_true(#pol >= 2)
            D.open({ red = "sigrith", blue = "polinore" })
            assert.is_true(D.preset({
                red = { seeker = "sigrith", kind = "custom", cards = DeckBuild.lists_for("sigrith").official.cards },
                blue = { seeker = "polinore", kind = "community", name = pol[2].name, cards = pol[2].cards },
            }))
            assert.are.equal(pol[2].name, D.choice_of("blue").name)
            assert.are.same(pol[2].cards, D.choice_of("blue").cards)
            assert.are.same(DeckBuild.entries(pol[2].cards), D.entries_of("blue"))
            assert.are_not.same(DeckBuild.entries(pol[1].cards), D.entries_of("blue"))
            D.open({ red = "sigrith", blue = "griza" })
            assert.is_nil(D.sides.red.preset)
            assert.is_false(D.preset({ red = {} }))
            D.close()
            assert.is_false(D.preset({ red = {}, blue = {} }))
        end
    )
end)

-- =====================================================================================================================
describe("S400 L: the agent link in the Workshop screen", function()
    it("L1. not paired: no request, the agent's line says what it needs, the analysis is the game's own", function()
        local counter = workshop_with("thundersteps")
        assert.is_false(AL.workshop_paired())
        assert.are.equal(0, count("/workshop"))
        -- AMENDED S420 fix round: A.NOT_PAIRED went (it was never shown): no line is kept
        assert.is_nil(A.agent.state)
        -- AMENDED S414 (the comment box went): the agent's FINDINGS icon is dimmed, its hover text says what it needs
        assert.are.equal("unpaired", A.agent_status())
        assert.are.equal("true", writes["engineAnalyserFindTip_5_unpaired.active"])
        -- AMENDED S420 (owner, 2026-12-30): pressable; its detail says what it needs
        assert.is_true(A.select_finding(5, "Red"))
        assert.are.equal(A.AGENT_UNPAIRED_DETAIL, A._detail_text())
        assert.is_nil(A.NOT_PAIRED) -- AMENDED S420 fix round
        assert.is_table(counter)
        -- AMENDED S412: the ready lines are no longer shown (the analysis keeps them); Play vs Hard is button 2
        assert.is_truthy(A.analysis.lines[1]:find("cards", 1, true))
        assert.is_nil(writes["engineAnalyserLine_1.text"])
        assert.are.equal("true", writes["engineAnalyserAction_2.interactable"])
    end)

    it("L2. paired: open with a deck asks once; the agent's answer is painted and its counter offered", function()
        pair()
        assert.are.equal(0, count("/workshop"), "no deck in use: nothing asked")
        assert.is_true(A.apply_import(import_of("thundersteps"), nil, "Red"))
        assert.are.equal(1, count("/workshop"))
        local post = open_req("/workshop")
        assert.are.equal("thundersteps", post.body.seeker)
        assert.are.same(A.sides.mine.custom.cards, post.body.cards)
        assert.are.equal(3, #post.body.candidates)
        local rid = post.body.req_id
        local errors = AL.stats.errors
        reply(post, 200, { ok = true, req_id = rid, agent_listening = true })
        assert.are.equal(AL.WORKSHOP_TEXT.sent_listening, A.agent.state)
        local cand = A.request().candidates[1]
        local done = {
            state = "done",
            req_id = rid,
            analysis = { well = { "agent well" }, open = {}, comment = "A sturdy list.", swaps = {} },
            counter = { based_on = 1, cards = cand.cards, why = { "beats your swift" } },
        }
        reply(open_req("/workshop_result"), 200, done)
        assert.are.equal(errors, AL.stats.errors)
        assert.are.equal(AL.WORKSHOP_TEXT.done, A.agent.state)
        -- AMENDED S414: the agent's view is its FINDINGS icon's text, shown at once (nothing else was selected)
        assert.are.equal(5, A.selected)
        assert.are.equal("Does well: agent well\nA sturdy list.", writes["engineAnalyserDetail.text"])
        assert.are.equal("true", writes["engineAnalyserFindTip_5_answered.active"])
        -- the built counter: its Seeker from the candidate it was based on, its source line naming that list
        assert.is_true(A.icon_available("counter", "counter_built"))
        assert.are.equal(cand.seeker, A.built_counter.seeker)
        assert.is_truthy(A.built_counter.based_on:find(tostring(cand.title or cand.name), 1, true))
        assert.is_true(A.click_icon("counter", 1, "Red"))
        assert.are.equal("built", A.choice_of("counter").kind)
    end)

    it("L3. a new deck in use cancels the old request; a late answer to it changes nothing", function()
        pair()
        A.apply_import(import_of("thundersteps"), nil, "Red")
        local first = open_req("/workshop")
        local rid1 = first.body.req_id
        A.apply_import(import_of("polinore"), nil, "Red")
        assert.are.equal(2, count("/workshop"))
        local second = open_req("/workshop")
        assert.are_not.equal(rid1, second.body.req_id)
        assert.are.equal("polinore", second.body.seeker)
        -- the first one's reply is dropped by the link (a cancelled epoch): nothing painted for it
        reply(first, 200, { ok = true, req_id = rid1, agent_listening = true })
        assert.is_nil(A.agent.state)
        reply(second, 200, { ok = true, req_id = second.body.req_id, agent_listening = false })
        assert.are.equal(AL.WORKSHOP_TEXT.sent_not_listening, A.agent.state)
    end)

    it("L4. debounced: a quick run of changes sends one request, for the last deck", function()
        pair()
        _tts_mock.wait_time_defer(true)
        A.apply_import(import_of("thundersteps"), nil, "Red")
        A.apply_import(import_of("griza"), nil, "Red")
        A.apply_import(import_of("liena"), nil, "Red")
        assert.are.equal(0, count("/workshop"))
        assert.is_true(_tts_mock.wait_time_pending() >= 3)
        -- (owner, 2026-12-29: the Built counter's pulse parks its one timer too; the ask's delay is among them)
        local delays = {}
        for i = 1, _tts_mock.wait_time_pending() do
            delays[_tts_mock.wait_time_seconds(i)] = true
        end
        assert.is_true(delays[A.ASK_DELAY_S])
        _tts_mock.wait_time_step()
        assert.are.equal(1, count("/workshop"))
        assert.are.equal("liena", open_req("/workshop").body.seeker)
        _tts_mock.wait_time_defer(false)
    end)

    it("L5. the builder's clicks never send a request; USE THIS DECK and Apply changes do", function()
        pair()
        A.apply_import(import_of("thundersteps"), nil, "Red")
        assert.are.equal(1, count("/workshop"))
        local v = A.version
        -- Edit this deck, then the builder's own clicks: the deck in use does not change, nothing is sent
        assert.is_true(A.edit_deck("Red"))
        A.open_pool(1, "Red")
        local clicked = 0
        for j = 1, 6 do
            if A.pool_click("engineAnalyserPool_" .. j, "Red") then
                clicked = clicked + 1
            end
            A.pool_click("engineAnalyserPool_" .. j, "Red", "-2")
        end
        A.tile_click("engineAnalyserTile_1", "Red")
        A.pick_build_seeker(A._index_of("thundersteps"), "Red")
        assert.is_true(clicked > 0)
        assert.are.equal(v, A.version)
        assert.are.equal(1, count("/workshop"))
        -- USE THIS DECK: a new deck in use, one new request
        A.build.cards = DeckBuild.copy_cards(DeckBuild.lists_for("thundersteps").official.cards)
        assert.is_true(A.use_build("Red"))
        assert.are.equal(v + 1, A.version)
        assert.are.equal(2, count("/workshop"))
    end)

    it("L6. closing the Workshop cancels the request; a reply after it changes nothing", function()
        pair()
        A.apply_import(import_of("thundersteps"), nil, "Red")
        local post = open_req("/workshop")
        assert.is_true(A.back())
        assert.is_false(AL.workshop_active())
        assert.is_nil(A._ask)
        reply(post, 200, { ok = true, req_id = post.body.req_id, agent_listening = true })
        assert.is_nil(A.agent.state)
        assert.are.equal(0, count("/workshop_result"))
        -- (fix round) the connector is told: the agent then hears there is no open request
        assert.are.equal(1, count("/workshop_cancel"))
        assert.are.equal(post.body.req_id, open_req("/workshop_cancel").body.req_id)
        -- open again with the deck still in use and no answer held: asked again
        A.open("Red")
        assert.are.equal(2, count("/workshop"))
    end)

    it("L8. (fix round) reopened with the agent's answer for this deck still held: not asked again", function()
        pair()
        A.apply_import(import_of("thundersteps"), nil, "Red")
        local post = open_req("/workshop")
        reply(post, 200, { ok = true, req_id = post.body.req_id, agent_listening = true })
        reply(open_req("/workshop_result"), 200, {
            state = "done",
            req_id = post.body.req_id,
            analysis = { well = { "agent well" }, open = {}, comment = "A sturdy list.", swaps = {} },
        })
        assert.are.equal(AL.WORKSHOP_TEXT.done, A.agent.state)
        assert.is_true(A.back())
        A.open("Red")
        assert.are.equal(1, count("/workshop"), "the answer for this deck is held: no new request")
        assert.are.equal(AL.WORKSHOP_TEXT.done, A.agent.state)
        -- AMENDED S414: the held answer is the agent's FINDINGS view (the state line and comment box went)
        assert.are.equal("answered", A.agent_status())
        assert.are.equal("Does well: agent well\nA sturdy list.", writes["engineAnalyserDetail.text"])
        -- a counter-only answer is held the same way
        A.apply_import(import_of("polinore"), nil, "Red")
        post = open_req("/workshop")
        reply(post, 200, { ok = true, req_id = post.body.req_id, agent_listening = true })
        local cand = A.request().candidates[1]
        reply(open_req("/workshop_result"), 200, {
            state = "done",
            req_id = post.body.req_id,
            counter = { based_on = 1, cards = cand.cards, why = { "w" } },
        })
        assert.is_table(A.built_counter)
        local n = count("/workshop")
        A.back()
        A.open("Red")
        assert.are.equal(n, count("/workshop"))
        -- a new deck in use is asked about
        A.apply_import(import_of("griza"), nil, "Red")
        assert.are.equal(n + 1, count("/workshop"))
    end)

    it("L7. an agent counter that breaks a rule is not taken, and the counter column says why", function()
        pair()
        A.apply_import(import_of("thundersteps"), nil, "Red")
        local post = open_req("/workshop")
        reply(post, 200, { ok = true, req_id = post.body.req_id, agent_listening = true })
        reply(open_req("/workshop_result"), 200, {
            state = "done",
            req_id = post.body.req_id,
            counter = { seeker = "polinore", cards = { ["Ashen Dread"] = 3 } },
        })
        assert.is_nil(A.built_counter)
        assert.is_truthy(writes["engineAnalyserStatus_Counter.text"]:find("not taken", 1, true))
    end)
end)

-- =====================================================================================================================
describe("S400 R: the counter reasons speak to the player", function()
    it("R1. every rule text: 'Your' the player's deck, 'its' the counter's, only {mine} and {its}", function()
        for _, r in ipairs(WORKSHOP_DATA.counter_rules) do
            assert.are.equal("Your ", r.text:sub(1, 5), r.id)
            assert.is_nil(r.text:find("{their}", 1, true), r.id)
            assert.is_nil(r.text:find("{yours}", 1, true), r.id)
            assert.is_nil(r.text:find("Their ", 1, true), r.id)
            for ph in r.text:gmatch("{(%w+)}") do
                assert.is_true(ph == "mine" or ph == "its", r.id .. ": {" .. ph .. "}")
            end
            -- (no squeezing: with two-digit counts the whole text fits the 90-character why line)
            local filled = C.rule_line(r, 10, 10)
            assert.are.equal(r.text:gsub("{mine}", "10"):gsub("{its}", "10"), filled, r.id)
        end
    end)

    it("R2. a filled line names your count and its count; the short form says the same", function()
        local rule = nil
        for _, r in ipairs(WORKSHOP_DATA.counter_rules) do
            if r.id == "heal_no_roll" then
                rule = r
            end
        end
        local line = C.rule_line(rule, 4, 7)
        assert.are.equal("Your 4 healing cards meet its 7 no-roll damage cards: units die before you heal them.", line)
        local long = { when = rule.when, counter = rule.counter, text = string.rep("x", 100) }
        local short = C.rule_line(long, 4, 7)
        assert.is_truthy(short:find("^Your 4 "), short)
        assert.is_truthy(short:find(" meet its 7 ", 1, true), short)
    end)

    it("R3. a matchup is a reason only when the counter's Seeker won at least half of at least 10 games", function()
        assert.is_false(C.matchup_is_reason({ games = 9, wins = 9 }))
        assert.is_false(C.matchup_is_reason({ games = 10, wins = 4 }))
        assert.is_true(C.matchup_is_reason({ games = 10, wins = 5 }))
        assert.is_false(C.matchup_is_reason(nil))
        local m = WORKSHOP_DATA.matchups
        local was = m.polinore and m.polinore.griza
        m.polinore = m.polinore or {}
        local ok, err = pcall(function()
            local function pol_why()
                for _, c in ipairs(C.candidates("griza", DeckBuild.lists_for("griza").official.cards)) do
                    if c.seeker == "polinore" then
                        return c
                    end
                end
            end
            -- the real figure (20 of 31): offered
            m.polinore.griza = { games = 31, wins = 20, source = "Malediction Stats" }
            local c = pol_why()
            assert.is_truthy(c.why[2]:find("won 65% of 31 recorded games", 1, true), c.why[2])
            local prior_kept = c.parts.prior
            -- a losing record: not offered as a reason, the score still uses it
            m.polinore.griza = { games = 31, wins = 11, source = "Malediction Stats" }
            c = pol_why()
            for _, l in ipairs(c.why) do
                assert.is_nil(l:find("recorded games against", 1, true), l)
            end
            assert.is_true(math.abs(c.parts.prior - 21 / 51) < 1e-9)
            assert.are_not.equal(prior_kept, c.parts.prior)
            -- too few games: not offered
            m.polinore.griza = { games = 6, wins = 6, source = "Malediction Stats" }
            c = pol_why()
            for _, l in ipairs(c.why) do
                assert.is_nil(l:find("recorded games against", 1, true), l)
            end
        end)
        m.polinore.griza = was
        W.reset_cache()
        assert.is_true(ok, tostring(err))
    end)

    it("R4. 'heavy on' a class needs at least 2 copies and a lead of at least 2 over the typical list", function()
        local stats = W.class_stats()
        local function measures(cl, n)
            return { measures = { ["class:" .. cl] = n } }
        end
        local zero = nil
        for _, cl in ipairs(W.CLASS_ORDER) do
            if stats[cl].median == 0 then
                zero = zero or cl
            end
        end
        assert.is_string(zero, "a class most shipped lists do not carry")
        local function strong(cl, n)
            for _, x in ipairs(W.strong_classes(measures(cl, n))) do
                if x.cl == cl then
                    return true
                end
            end
            return false
        end
        assert.is_false(strong(zero, 1))
        assert.is_true(strong(zero, 2))
        local some = nil
        for _, cl in ipairs(W.CLASS_ORDER) do
            if stats[cl].median >= 2 then
                some = some or cl
            end
        end
        assert.is_string(some)
        local med = stats[some].median
        assert.is_false(strong(some, math.floor(med) + 1))
        assert.is_true(strong(some, math.ceil(med + 2)))
    end)
end)

-- =====================================================================================================================
describe("S400 I: the Top ranked icon's picture (registered 2026-12-29)", function()
    -- AMENDED S407: the Decks screen's third icon is Male Lab now (its own picture); Top ranked is the Workshop's
    it(
        "I1. the Workshop's counter slot 3 shows the Top ranked picture; the Decks screen's slot 3 Male Lab's",
        function()
            local registered = false
            for _, a in ipairs(Setup.faction_assets()) do
                registered = registered or a.name == D.RANKED_ICON_URL
            end
            assert.is_true(registered, "MENU_ART registers the ranked picture")
            workshop_with("sigrith")
            assert.are.equal("false", writes["engineAnalyserIconGlyph_Counter_3.active"])
            assert.are.equal("true", writes["engineAnalyserIconImg_Counter_3.active"])
            -- AMENDED (owner, 2026-12-29): the Workshop's slot 3 shows the list's source, the malediction.gg mark;
            -- Sigrith's counter (Thundersteps) has a top-ranked list that is not its Male Lab pick
            assert.are.equal("engineMenu_badge_mgg", writes["engineAnalyserIconImg_Counter_3.image"])
            D.open({ red = "sigrith", blue = "thundersteps" })
            assert.are.equal("true", writes["engineDecksIconImg_Red_3.active"])
            -- AMENDED S418: the Male Lab pick's picture follows where it started (Sigrith's: a top-ranked list)
            assert.are.equal("engineMenu_malelab_mgg", writes["engineDecksIconImg_Red_3.image"])
        end
    )
end)
