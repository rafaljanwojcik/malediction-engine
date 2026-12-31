-- S409 (owner's decision 2026-12-29, "Hard on a built counter"): the Deck Workshop's counter goes to the Hard opponent
-- with a Strategist style chosen by what it is (DecksUI.counter_style: ONE table for the Workshop's Play style badge
-- and the test game), and a built counter goes with its real list, its base list, the agent's use lines and why-lines,
-- so the connector plays it as a Strategist with a COUNTER BRIEF (scripts/agent_bridge/tests/test_s409_counter.py).
--   a. ready-made Malediction Stats list          -> mstats
--   b. ready-made top-ranked list, the Male Lab pick -> malelab
--   c. ready-made top-ranked list, not the pick      -> official
--   d. built on a Malediction Stats list           -> mstats, + the counter
--   e. built on a top-ranked list: the pick -> malelab; not the pick -> strategist, + the counter
-- AgentLink posts the counter in /setup's deck; a connector that does not answer `counter: true` is an older one: the
-- game is told the Base style and { kind, name } as before. The save carries the counter (a reload sends it again).
-- Play vs Normal Bot is unchanged (the bot's half reads no style and no counter). AMENDED S412 (owner, 2026-12-30): the
-- Workshop has no Play vs Normal any more, and Play vs Hard confirms the Decks screen itself (no READY press): what was
-- "told at READY" is told at the press of Play vs Hard.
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

local writes, calls, unpacked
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

local function import_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return { seeker_name = DECK_LISTS[key].seeker, seeker_key = key, cards = DeckBuild.copy_cards(cards), faces = {} }
end

local web
local function install_web()
    web = { reqs = {} }
    _G.WebRequest = {
        custom = function(url, _method, _download, data, headers, cb)
            local r = { url = url, data = data, headers = headers or {}, cb = cb }
            r.route = tostring(url):match("^http://127%.0%.0%.1:8766(/[%w_]+)$")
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
    r.done = true
    local text = type(body) == "table" and AgentView.json(body) or body
    r.cb({ is_done = true, is_error = code >= 400, response_code = code, text = text or "" })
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

local function stub_agent()
    calls.styles = {}
    stub(_G, "AgentLink", {
        paired = function()
            return true
        end,
        game_id = nil,
        reuse_start = function()
            Bot.setup_vs_bot(nil, "hard", true)
            State.remote_players.player2 = true
            AgentLink.game_id = "g409"
            return true
        end,
        on_hard_style_ready = function(style, seeker, deck)
            calls.styles[#calls.styles + 1] = { style = style, seeker = seeker, deck = deck }
            return true
        end,
        workshop_cancel = function() end,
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
    calls = { bot = {}, starts = 0, chat = {} }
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
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    stub(_G, "EngineMode", {
        enabled = false,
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
    AL.reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    _tts_mock.restore()
end)

---The Workshop open with `key`'s deck in use, the counter column moved to `seeker`'s `kind` candidate.
---AMENDED S420 (owner, 2026-12-30): an agent paired (AgentLink.paired; its Workshop request not asked, so the
---ready-made lists show): the play style choice and Play vs Hard are the paired Workshop's.
local function paired_here()
    stub(AL, "paired", function()
        return true
    end)
    stub(AL, "workshop_paired", function()
        return false
    end)
end

local function workshop_on(key, seeker, kind)
    paired_here()
    A.open("Red")
    assert.is_true(A.apply_import(import_of(key), nil, "Red"))
    for _ = 1, #(A._cands or {}) + 1 do
        local c = A.choice_of("counter")
        if A.sides.counter.seeker == seeker and c.kind == kind then
            return c
        end
        A.another_counter("Red")
    end
    error("no candidate " .. seeker .. " " .. kind)
end

---A candidate table as the request sends it, for `seeker`'s first `kind` list.
local function cand_of(seeker, kind)
    local v = DeckBuild.lists_for(seeker)[kind][1]
    return { seeker = seeker, kind = kind, name = v.name, title = v.title or v.name, cards = v.cards }
end

---A built counter on `cand`: one card swapped (the first unit of `seeker`'s box deck the list lacks, else none).
local function build_on(cand, uses)
    local cards = DeckBuild.copy_cards(cand.cards)
    local b = A._built_from(
        { seeker = cand.seeker, cards = cards, based_on = 1, why = { "w1" }, uses = uses },
        { cand }
    )
    assert.is_true(A.set_built_counter(b, true))
    return b
end

---Play vs Hard (AMENDED S412: it confirms the Decks screen itself, no READY press): what the connector was told.
local function play_hard()
    stub_bot()
    stub_agent()
    assert.is_true(A.action(2, "Red"))
    assert.are.equal("loading", D.stage)
    assert.are.equal(1, #calls.styles)
    return calls.styles[1]
end

-- AMENDED S419 (owner, 2026-12-30): the Play style group shows both icons (a choice); the one Hard plays is ringed
local function badge_style()
    for _, k in ipairs({ "strategist", "base" }) do
        local id = "engineAnalyserBadge_Counter_style_" .. k
        if writes[id .. ".active"] == "true" and writes[id .. ".color"] == D.COLOR.gold then
            return k
        end
    end
    return nil
end

describe("S409 DecksUI.counter_style: the one table", function()
    it("maps the six cases", function()
        assert.are.equal("mstats", D.counter_style({ kind = "community" }))
        -- AMENDED S420 (owner, 2026-12-30): a Stats list that is the Male Lab pick plays "malelab" (was "mstats")
        assert.are.equal("malelab", D.counter_style({ kind = "community", pick = true }))
        assert.are.equal("malelab", D.counter_style({ kind = "ranked", pick = true }))
        assert.are.equal("official", D.counter_style({ kind = "ranked", pick = false }))
        assert.are.equal("mstats", D.counter_style({ kind = "custom", built = true, base = { kind = "community" } }))
        local ranked = { kind = "custom", built = true, base = { kind = "ranked", pick = true } }
        assert.are.equal("malelab", D.counter_style(ranked))
        ranked.base.pick = false
        assert.are.equal("strategist", D.counter_style(ranked))
        assert.are.equal("strategist", D.counter_style({ kind = "custom", built = true }))
        assert.is_nil(D.counter_style(nil))
    end)
end)

describe("S409 the five cases, sent at READY and shown on the badge", function()
    it("a. a ready-made Malediction Stats list: mstats with that list", function()
        local c = workshop_on("sigrith", "thundersteps", "community")
        assert.are.equal("strategist", badge_style())
        -- AMENDED S420 (owner, 2026-12-30): a Stats list that is the Male Lab pick plays "malelab"
        local want = A.counter_for_play().pick and "malelab" or "mstats"
        local told = play_hard()
        assert.are.equal(want, told.style)
        assert.are.same({ kind = "community", name = c.name }, told.deck)
    end)

    it("b. a ready-made top-ranked list that is the Male Lab pick: malelab with its list name", function()
        local c = workshop_on("thundersteps", "auric", "ranked")
        assert.is_true(A.counter_for_play().pick)
        assert.are.equal("malelab", A.hard_style())
        assert.are.equal("strategist", badge_style())
        local told = play_hard()
        assert.are.equal("malelab", told.style)
        assert.are.same({ kind = "ranked", name = c.name }, told.deck)
        assert.are.equal("malelab", D.sides.blue.style)
        assert.are.equal("malelab", P.last.counter.style)
    end)

    it("c. a ready-made top-ranked list that is not the pick: Base, as before", function()
        local c = workshop_on("sigrith", "thundersteps", "ranked")
        assert.is_false(A.counter_for_play().pick)
        assert.are.equal("base", badge_style())
        local told = play_hard()
        assert.are.equal("official", told.style)
        assert.are.same({ kind = "ranked", name = c.name }, told.deck)
    end)

    -- AMENDED S420 (owner, 2026-12-30): built on a Stats list that is its Seeker's Male Lab pick (Griza's), our notes
    -- on that list: "malelab" (was "mstats")
    it("d. built on a Malediction Stats list (the pick): malelab, the built list, its base, uses and why", function()
        paired_here()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        local cand = cand_of("griza", "community")
        local card = next(cand.cards)
        local b = build_on(cand, { [card] = "Use it when they shoot." })
        assert.are.equal(cand.name, b.based_name)
        assert.are.equal("strategist", badge_style())
        assert.is_true(A.built_counter.based_pick)
        assert.are.equal("malelab", A.hard_style())
        local told = play_hard()
        assert.are.equal("malelab", told.style)
        local deck = told.deck
        assert.are.equal("custom", deck.kind)
        assert.are.equal("Built counter", deck.name)
        assert.is_true(deck.built)
        assert.are.same(cand.cards, deck.cards)
        assert.are.same({ kind = "community", name = cand.name }, deck.base)
        assert.are.same({ [card] = "Use it when they shoot." }, deck.uses)
        assert.are.same({ "w1" }, deck.why)
    end)

    it("e. built on a top-ranked list: the pick -> malelab; another -> strategist", function()
        paired_here() -- AMENDED S420
        A.open("Red")
        assert.is_true(A.apply_import(import_of("thundersteps"), nil, "Red"))
        build_on(cand_of("auric", "ranked"), {})
        assert.is_true(A.built_counter.based_pick)
        assert.are.equal("malelab", A.hard_style())
        local told = play_hard()
        assert.are.equal("malelab", told.style)
        assert.are.same({ kind = "ranked", name = cand_of("auric", "ranked").name }, told.deck.base)
        -- the same Workshop, a counter built on Thundersteps' top-ranked list (not its pick)
        for i = #saved, 1, -1 do
            rawset(saved[i].tbl, saved[i].key, saved[i].val)
        end
        saved = {}
        paired_here() -- AMENDED S420
        stub(Setup, "start_standard", function()
            State._game_epoch = (State._game_epoch or 0) + 1
        end)
        stub(Setup, "unpack_deck_box", function() end)
        Setup.clear_seeker("red")
        Setup.clear_seeker("blue")
        D.reset()
        State.remote_players = {}
        A.close(true)
        A.reset()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        build_on(cand_of("thundersteps", "ranked"), {})
        assert.is_false(A.built_counter.based_pick)
        assert.are.equal("strategist", A.hard_style())
        assert.are.equal("strategist", badge_style())
        told = play_hard()
        assert.are.equal("strategist", told.style)
        assert.is_true(told.deck.built)
        -- the Decks screen's agent half: the Strategist's badge, the deck locked
        assert.are.equal("strategist", D.sides.blue.style)
        -- AMENDED S419: the Hard half's style is its own icon (was its Play style badge), lit
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_5.color"])
    end)

    -- AMENDED S412 (owner, 2026-12-30: "we should allow only vs hard"): no Normal game from the Workshop (was: Play vs
    -- Normal with a built counter, the bot half reading no style and no counter)
    it("no Play vs Normal Bot with a built counter: nothing starts a bot game", function()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        local cand = cand_of("griza", "community")
        build_on(cand, {})
        stub_bot()
        assert.is_false(A.action(1, "Red"))
        assert.are.same({}, calls.bot)
        assert.is_true(A.is_open)
    end)
end)

describe("S409 AgentLink carries the counter", function()
    local COUNTER = {
        kind = "custom",
        name = "Built counter",
        built = true,
        cards = { ["Tarok Beast"] = 3, ["Twin Flames"] = 2 },
        base = { kind = "community", name = "pat-sept-2026" },
        uses = { ["Twin Flames"] = "Shoot their fast units first." },
        why = { "w1", "w2" },
    }

    local function paired_game()
        A.start("Red")
        -- AMENDED S420 (owner, 2026-12-30): not paired, the card asks first; "Pair with Claude" is today's pairing
        _G.onLandingWorkshopPair({ color = "Red" })
        AL.typed = "123456"
        assert.is_true(AL.pair("123456"))
        reply(open_req("/pair"), 200, { ok = true, token = "tok_S409_counter_0123456789abcdef", protocol = 2 })
        A.close(true)
        -- (the agent's game started: its id and its hello, as AL._on_paired leaves them)
        AL.game_id = "g409game"
        AL.hello_done = true
    end

    it("posts the counter's fields in /setup's deck; a connector that says counter keeps the style", function()
        paired_game()
        assert.is_true(AL.send_setup("mstats", "griza", COUNTER))
        local r = open_req("/setup")
        assert.are.equal("mstats", r.body.style)
        assert.are.same(COUNTER, r.body.deck)
        reply(r, 200, { ok = true, style = "mstats", game_plan = true, counter = true })
        assert.are.equal(1, count("/setup"))
        assert.are.equal("ok", (AL.setup_settled()))
        assert.is_true(AL.plan_on)
    end)

    it("an older connector (no `counter` in its reply): Base and { kind, name } as before, one chat line", function()
        paired_game()
        AL.send_setup("mstats", "griza", COUNTER)
        reply(open_req("/setup"), 200, { ok = true, style = "mstats", game_plan = true })
        assert.are.equal(2, count("/setup"))
        local r = open_req("/setup")
        assert.are.equal("official", r.body.style)
        assert.are.same({ kind = "custom", name = "Built counter" }, r.body.deck)
        assert.are.equal("pending", (AL.setup_settled()))
        reply(r, 200, { ok = true, style = "official", game_plan = false })
        assert.are.equal("ok", (AL.setup_settled()))
        assert.is_false(AL.plan_on)
        local said = table.concat(calls.chat, "\n")
        assert.is_truthy(said:find("does not know the Deck Workshop's built counter", 1, true), said)
    end)

    it("a deck that is not a built counter is sent as before", function()
        paired_game()
        AL.send_setup("mstats", "griza", { kind = "community", name = "pat-sept-2026", cards = { x = 1 } })
        assert.are.same({ kind = "community", name = "pat-sept-2026" }, open_req("/setup").body.deck)
        reply(open_req("/setup"), 200, { ok = true, style = "mstats", game_plan = true })
        assert.are.equal(1, count("/setup"))
    end)

    it("the save carries the counter; a reloaded game sends it again", function()
        paired_game()
        AL.send_setup("strategist", "sigrith", COUNTER)
        reply(open_req("/setup"), 200, { ok = true, style = "strategist", game_plan = true, counter = true })
        local rec = AL.save_fields()
        assert.are.equal("string", type(rec.setup_counter))
        local rr = { seat = "player2", game_id = AL.game_id }
        for k, v in pairs(rec) do
            rr[k] = v
        end
        AL.after_load(rr)
        local w = AL.setup_want
        assert.are.equal("strategist", w.style)
        assert.are.same(COUNTER, w.deck)
        -- a broken record is ignored (the style and kind still come back)
        rr.setup_counter = "{not json"
        AL.after_load(rr)
        assert.is_nil(AL.setup_want.deck.built)
    end)
    -- (fix round) a connector that read the counter and refused it says counter = false: an honest line, not "update"
    it("a connector that refused the counter: Base and { kind, name }, a line that does not blame its age", function()
        paired_game()
        AL.send_setup("mstats", "griza", COUNTER)
        reply(open_req("/setup"), 200, { ok = true, style = "mstats", game_plan = true, counter = false })
        assert.are.equal(2, count("/setup"))
        local r = open_req("/setup")
        assert.are.equal("official", r.body.style)
        assert.are.same({ kind = "custom", name = "Built counter" }, r.body.deck)
        local said = table.concat(calls.chat, "\n")
        assert.is_truthy(said:find("did not take the Deck Workshop's built counter", 1, true), said)
        assert.is_nil(said:find("Update the connector", 1, true), said)
        assert.is_nil(said:find("does not know", 1, true), said)
    end)

    it("an older connector's line names its age, never the refusal's", function()
        paired_game()
        AL.send_setup("mstats", "griza", COUNTER)
        reply(open_req("/setup"), 200, { ok = true, style = "mstats", game_plan = true })
        local said = table.concat(calls.chat, "\n")
        assert.is_truthy(said:find("Update the connector", 1, true), said)
        assert.is_nil(said:find("did not take", 1, true), said)
    end)

    -- (fix round, the review's blocker) the real path: the connector's /workshop_result reply, parsed by
    -- AL._workshop_done_data, taken by A._built_from and A.set_built_counter, sent at READY and posted in /setup
    it("the use lines, base list, why-lines and cards survive from /workshop_result to /setup", function()
        paired_game()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        local cand = cand_of("griza", "community")
        local cards = DeckBuild.copy_cards(cand.cards)
        local card = next(cards)
        -- the reply's counter as workshop.answer_for_mod writes it (JSON through the mod's own decoder)
        local text = AgentView.json({
            state = "done",
            req_id = "w1",
            counter = {
                seeker = "griza",
                based_on = 1,
                name = cand.name,
                kind = "community",
                cards = cards,
                why = { "Aimed at their shooters." },
                uses = { [card] = "Use it when they shoot.", ["Not In This Deck"] = "dropped" },
            },
        })
        local data = AL._workshop_done_data(AL.decode(text))
        assert.are.same({ [card] = "Use it when they shoot." }, data.counter.uses)
        assert.are.equal(cand.name, data.counter.name)
        assert.is_true(A.set_built_counter(A._built_from(data.counter, { cand }), true))
        local told = play_hard()
        -- AMENDED S420 (owner, 2026-12-30): built on Griza's Stats list, its Male Lab pick: "malelab" (was "mstats")
        assert.are.equal("malelab", told.style)
        -- the real link posts what READY told it
        assert.is_true(AL.send_setup(told.style, told.seeker, told.deck))
        local body = open_req("/setup").body
        assert.are.equal("malelab", body.style)
        assert.are.same(cards, body.deck.cards)
        assert.are.same({ kind = "community", name = cand.name }, body.deck.base)
        assert.are.same({ [card] = "Use it when they shoot." }, body.deck.uses)
        assert.are.same({ "Aimed at their shooters." }, body.deck.why)
        assert.is_true(body.deck.built)
    end)
end)

describe("S409 the Workshop's own checks", function()
    it("a top-ranked list with the cards of the Seeker's first Malediction Stats list is not the pick", function()
        local lists = DeckBuild.lists_for("griza")
        assert.is_true(D.same_cards(lists.ranked[1], lists.community[1]), "the data: Griza's two lists are one")
        assert.is_true(A._list_is_pick("griza", "community", lists.community[1].name))
        assert.is_false(A._list_is_pick("griza", "ranked", lists.ranked[1].name))
        -- and a pick of its own (Auric: no Malediction Stats list) is
        assert.is_true(A._list_is_pick("auric", "ranked", DeckBuild.lists_for("auric").ranked[1].name))
        assert.is_false(A._list_is_pick("auric", "ranked", "no-such-list"))
    end)

    it("a use line for a card the built counter does not hold is dropped", function()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        local cand = cand_of("griza", "community")
        local card = next(cand.cards)
        local b = A._built_from({
            seeker = "griza",
            cards = DeckBuild.copy_cards(cand.cards),
            based_on = 1,
            uses = { [card] = "kept", ["Tarok Beast"] = "not in this deck", [5] = "x" },
        }, { cand })
        assert.is_true(A.set_built_counter(b, false))
        assert.are.same({ [card] = "kept" }, A.built_counter.uses)
        assert.is_true(A.click_icon("counter", 1, "Red"))
        assert.are.same({ [card] = "kept" }, A.counter_for_play().uses)
    end)
end)
