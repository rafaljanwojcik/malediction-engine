-- S352 (Decks screen, stage S2): the new start flow through Setup. Confirm Seekers opens the Decks screen (no
-- unpack); the Decks confirm (Setup.confirm_decks) records each seat's deck source, unpacks as before with a
-- community / custom list replacing the box's deck, tops up the models, runs the bar inside the Decks panel and
-- raises setup_ready with the HUD, PLAY AGAIN and the Deck Importer still down; the setup_ready answer (the big
-- button, the HUD button, State.resolve_decision) reveals the board and starts; a reload between the confirm and
-- Start brings the panel back at Start. The lessons, the tutorial, the engine switched off and the old "none" pick
-- keep the old path.
require("config")
require("cards")
require("card_id_map_overrides")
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
require("data.card_spawn_db")
require("data.deck_lists")
require("deck_build")
require("loading")
require("ui")
require("setup")
require("decks_ui")
require("analyser_ui")
require("setup_compat")
require("flow")
require("main")

local writes, lines

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local unpacked, layouts, legacy_confirms

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    record()
    lines = {}
    _G.printToAll = function(msg)
        lines[#lines + 1] = tostring(msg)
    end
    unpacked, layouts, legacy_confirms = {}, {}, 0
    -- the unpack and the models' top-up are their own specs' (setup_spec, s179); here they record and answer
    Setup.unpack_deck_box = function(guid, color, on_complete, on_progress, opts)
        unpacked[#unpacked + 1] = { guid = guid, color = color, opts = opts, done = on_complete, prog = on_progress }
    end
    Setup.lay_out_imported_standees = function(pk, on_done)
        local p = State.players[pk]
        layouts[#layouts + 1] = { pk = pk, deck = p.deck and #p.deck or 0, on_done = on_done }
        if on_done then
            on_done({})
        end
        return {}
    end
    local real_legacy = Setup.confirm_seeker_selection
    Setup.confirm_seeker_selection = function(...)
        legacy_confirms = legacy_confirms + 1
        return real_legacy(...)
    end
    rawset(_G, "Lesson", nil)
    rawset(_G, "Tutorial", nil)
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    DecksUI.reset()
    record()
end)

after_each(function()
    DecksUI.reset()
    _tts_mock.restore()
end)

local function finish_unpacks()
    for _, u in ipairs(unpacked) do
        if u.prog then
            u.prog(0.5)
        end
        u.done()
    end
end

---Seekers picked and confirmed, both halves Ready (Thundersteps on its community list), unpacks finished.
local function to_start(red, blue)
    Setup.select_seeker("red", red or "sigrith")
    Setup.select_seeker("blue", blue or "thundersteps")
    onConfirmSeekers()
    -- AMENDED S407: a half opens on the recommended option; Red plays the box deck here
    DecksUI.choose("red", "official")
    DecksUI.choose("blue", "mstats")
    onConfirmDecks()
    finish_unpacks()
end

describe("S352 A: Confirm Seekers opens the Decks screen", function()
    it(
        "A1. no unpack, no setup started, the seeker panel down, the Decks panel up; a bot seat gets its Seeker",
        function()
            State.bot_players = { player2 = true }
            Setup.select_seeker("red", "sigrith")
            onConfirmSeekers()
            assert.are.equal(0, #unpacked)
            assert.are.equal(0, legacy_confirms)
            assert.is_false(State.setup_started)
            assert.is_nil(State.decks_stage)
            assert.are.equal("false", writes["seekerPanel.active"])
            assert.are.equal("true", writes["engineDecksPanel.active"])
            assert.are.equal("choose", DecksUI.stage)
            assert.is_truthy(Setup.get_seeker_selection().blue)
            assert.is_nil(writes["engineHud.active"])
            assert.is_nil(writes["playAgainPanel.active"])
        end
    )

    it("A2. both seats need a Seeker", function()
        Setup.select_seeker("red", "sigrith")
        onConfirmSeekers()
        assert.is_nil(DecksUI.stage)
        assert.are.equal(0, #unpacked)
    end)

    it("A3. the old path stays for a lesson, the tutorial, the engine switched off and the old 'none' pick", function()
        local cases = {
            function()
                rawset(_G, "Lesson", { on = true })
            end,
            function()
                rawset(_G, "Tutorial", { on = true })
            end,
            function()
                rawset(_G, "EngineMode", { enabled = false })
            end,
            function()
                Setup.select_seeker("blue", "none")
            end,
            -- (U12) the Red seat's term too: without it an old driver's Red "none" opens the Decks screen, whose
            -- open refuses a seat with no Seeker -- a dead end
            function()
                Setup.select_seeker("red", "none")
            end,
        }
        for i, arrange in ipairs(cases) do
            rawset(_G, "Lesson", nil)
            rawset(_G, "Tutorial", nil)
            rawset(_G, "EngineMode", nil)
            Setup.select_seeker("red", "sigrith")
            Setup.select_seeker("blue", "thundersteps")
            arrange()
            local before = legacy_confirms
            onConfirmSeekers()
            assert.are.equal(before + 1, legacy_confirms, "case " .. i)
            assert.is_nil(DecksUI.stage, "case " .. i)
            State.setup_started = false
        end
        rawset(_G, "EngineMode", nil)
    end)
end)

describe("S352 B: the Decks confirm", function()
    it("B1. records each seat's deck source and unpacks both boxes, a community list replacing its box deck", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        -- AMENDED S407: a half opens on the recommended option; Red plays the box deck here
        DecksUI.choose("red", "official")
        DecksUI.choose("blue", "mstats")
        onConfirmDecks()
        local cv = DeckBuild.lists_for("thundersteps").community[1]
        assert.are.same({
            kind = "official",
            name = "Official",
            seeker = "sigrith",
            cards = DeckBuild.lists_for("sigrith").official.cards,
        }, State.players.player1.deck_source)
        assert.are.same(
            { kind = "community", name = cv.name, seeker = "thundersteps", cards = cv.cards },
            State.players.player2.deck_source
        )
        assert.is_true(State.setup_started)
        assert.are.equal("loading", State.decks_stage)
        assert.are.equal(2, #unpacked)
        assert.are.equal("a68ad4", unpacked[1].guid)
        assert.is_nil(unpacked[1].opts)
        assert.are.equal("16741c", unpacked[2].guid)
        assert.are.same(cv.cards, unpacked[2].opts.cards)
        -- loaded but not shown: no HUD, no PLAY AGAIN, no Deck Importer, no full-screen overlay
        assert.is_nil(writes["engineHud.active"])
        assert.is_nil(writes["playAgainPanel.active"])
        assert.is_nil(writes["deckNewSpawnerPanel.active"])
        assert.is_nil(writes["engineLoadingOverlay.active"])
        assert.are.equal("0", writes["engineDecksLoadBar.percentage"])
        assert.is_nil(State.pending_decision)
    end)

    it("B2. the bar runs inside the Decks panel; setup_ready waits for both seats and the models' top-up", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        -- AMENDED S407: a half opens on the recommended option; Red plays the box deck here
        DecksUI.choose("red", "official")
        DecksUI.choose("blue", "mstats")
        onConfirmDecks()
        unpacked[1].prog(1)
        assert.are.equal("45", writes["engineDecksLoadBar.percentage"])
        unpacked[1].done()
        assert.is_nil(State.pending_decision)
        assert.are.equal(0, #layouts, "an official seat needs no top-up")
        -- (U16) a seat is marked in place once its unpack, build and models are done; the other is not yet
        assert.is_true(State.players.player1.deck_source.in_place)
        assert.is_nil(State.players.player2.deck_source.in_place)
        unpacked[2].done()
        -- the community seat's models: the list given as its deck for the scan, then put back
        assert.are.equal(1, #layouts)
        assert.are.equal("player2", layouts[1].pk)
        assert.are.equal(30, layouts[1].deck)
        assert.are.same({}, State.players.player2.deck)
        assert.are.equal("setup_ready", State.pending_decision and State.pending_decision.type)
        assert.are.equal("start", DecksUI.stage)
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.are.equal("100", writes["engineDecksLoadBar.percentage"])
        assert.is_true(State.players.player2.deck_source.in_place)
        -- the small HUD prompt is not shown for it
        assert.is_falsy(writes["enginePrompt.active"] == "true")
        assert.is_nil(writes["engineHud.active"])
    end)

    it("B3. a seat's Seeker switched by a custom deck: that box is unpacked and the selection follows", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        DecksUI.choose("red", "custom")
        local cv = DeckBuild.lists_for("griza").community[1]
        DecksUI.apply_import("red", {
            seeker_name = "x",
            seeker_key = "griza",
            cards = DeckBuild.copy_cards(cv.cards),
            unknown = {},
            faces = { Foo = "https://example/foo.png" },
        })
        onConfirmDecks()
        assert.are.equal("0fe141", unpacked[1].guid)
        assert.are.equal("griza", Setup.get_seeker_selection().red)
        assert.are.equal("custom", State.players.player1.deck_source.kind)
        -- a custom list is private: not in State (which ships to the agent's mirror), only in the unpack's options
        assert.is_nil(State.players.player1.deck_source.cards)
        assert.are.same(cv.cards, unpacked[1].opts.cards)
        assert.are.same({ Foo = "https://example/foo.png" }, unpacked[1].opts.faces)
    end)

    it("B4. a new game during the unpack: nothing is raised, the panel is down", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        onConfirmDecks()
        State._game_epoch = (State._game_epoch or 0) + 1
        DecksUI.reset()
        finish_unpacks()
        assert.is_nil(State.pending_decision)
        assert.are.equal("false", writes["engineDecksPanel.active"])
    end)

    it("B5. reset_for_new_game takes the Decks panel down and forgets the flow", function()
        to_start()
        Setup.reset_for_new_game()
        assert.are.equal("false", writes["engineDecksPanel.active"])
        assert.is_nil(DecksUI.stage)
        assert.is_nil(State.decks_stage)
        assert.is_nil(State.players.player1.deck_source)
    end)

    it("B6. (U11) the pile labels are spawned once at the confirm (world objects the Decks panel covers)", function()
        local spawned = 0
        local real = Bridge.spawn_pile_labels
        Bridge.spawn_pile_labels = function()
            spawned = spawned + 1
        end
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        assert.are.equal(0, spawned, "not at Confirm Seekers")
        onConfirmDecks()
        Bridge.spawn_pile_labels = real
        assert.are.equal(1, spawned)
    end)

    it(
        "B7. (U21) the confirm keeps each agent half's style for the box-deck fallback; no other half has one",
        function()
            Setup.confirm_decks({
                red = { seeker = "sigrith", kind = "official" },
                blue = { seeker = "thundersteps", kind = "community", name = "n", cards = { A = 1 }, style = "mstats" },
            })
            assert.are.same({ player2 = "mstats" }, Setup._decks_style)
            Setup.confirm_decks({
                red = { seeker = "sigrith", kind = "official", style = "strategist" },
                blue = { seeker = "thundersteps", kind = "official" },
            })
            assert.are.same({ player1 = "strategist" }, Setup._decks_style)
        end
    )
end)

describe("S352 F: the loading failsafe (U10)", function()
    local started

    before_each(function()
        started = 0
        Setup.populate_decks_from_table = function() end
        Phases.start_game = function()
            started = started + 1
        end
    end)

    ---Confirmed, the unpacks never call back, the failsafe's 40 s run out.
    local function time_out()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        DecksUI.choose("blue", "mstats")
        onConfirmDecks()
        assert.is_nil(State.pending_decision)
        record()
        lines = {}
        assert.is_true(_tts_mock.wait_timeout() >= 1)
    end

    it("F1. the Decks panel goes, the board shows, and Start the Game is raised on the HUD as a way on", function()
        time_out()
        assert.are.equal("false", writes["engineDecksPanel.active"])
        assert.are.equal("true", writes["engineHud.active"])
        assert.are.equal("done", State.decks_stage)
        local d = State.pending_decision
        assert.are.equal("setup_ready", d and d.type)
        local said = false
        for _, l in ipairs(lines) do
            said = said or (l:find("took too long to set up", 1, true) ~= nil)
        end
        assert.is_true(said)
        -- N2: one story in chat: Start is up now (no second line saying it comes "as soon as the decks are in place")
        local start_lines = 0
        for _, l in ipairs(lines) do
            assert.is_nil(l:find("as soon as", 1, true), l)
            if l:find("Start the Game", 1, true) then
                start_lines = start_lines + 1
            end
        end
        assert.are.equal(1, start_lines)
        record()
        UI_Decision.show(d)
        assert.are.equal("true", writes["enginePrompt.active"])
        assert.is_truthy(tostring(writes["enginePromptText.text"]):find("SETUP READY", 1, true))
    end)

    it("F2. a late completion before Start raises nothing more; Start then starts once", function()
        time_out()
        local d = State.pending_decision
        finish_unpacks()
        assert.are.equal(d, State.pending_decision)
        State.resolve_decision()
        assert.are.equal(1, started)
        assert.is_nil(State.pending_decision)
    end)

    it("F3. a late completion after Start does not raise Start again in the started game", function()
        time_out()
        State.resolve_decision()
        assert.are.equal(1, started)
        finish_unpacks()
        assert.is_nil(State.pending_decision)
    end)

    it("F4. a new game since the confirm: the failsafe raises nothing", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        onConfirmDecks()
        State._game_epoch = (State._game_epoch or 0) + 1
        _tts_mock.wait_timeout()
        assert.is_nil(State.pending_decision)
    end)
end)

describe("S352 G: the declared order of the engine's panels (U6)", function()
    it("G1. the Decks screen and the Analyser come before the pairing, stuck and manual-confirm panels", function()
        local xml
        rawset(UI, "setXml", function(x)
            xml = x
        end)
        onLoad("")
        assert.is_truthy(xml)
        local function at(id)
            local i = xml:find('id="' .. id .. '"', 1, true)
            assert.is_truthy(i, id)
            return i
        end
        for _, screen in ipairs({ "engineDecksPanel", "engineAnalyserPanel" }) do
            for _, above in ipairs({ "engineAgentPanel", "engineAgentStuck", "engineManualConfirm", "engineHud" }) do
                assert.is_true(at(screen) < at(above), screen .. " before " .. above)
            end
            assert.is_true(at(screen) < at("engineLoadingOverlay"), screen .. " under the loading overlay")
        end
    end)
end)

describe("S352 C: Start", function()
    local started

    before_each(function()
        started = 0
        Setup.populate_decks_from_table = function() end
        Phases.start_game = function()
            started = started + 1
        end
    end)

    local function assert_revealed()
        assert.are.equal("false", writes["engineDecksPanel.active"])
        assert.are.equal("true", writes["engineHud.active"])
        assert.are.equal("true", writes["playAgainPanel.active"])
        assert.are.equal("done", State.decks_stage)
        assert.are.equal(1, started)
        assert.is_nil(DecksUI.stage)
    end

    it("C1. the big button (either player, online too) reveals the board and starts", function()
        State.hot_seat = false
        to_start()
        record()
        onDecksStart({ color = "Blue" })
        assert_revealed()
    end)

    it("C2. State.resolve_decision() (drivers, the bot) does the same", function()
        to_start()
        record()
        State.resolve_decision()
        assert_revealed()
    end)

    it("C3. the HUD's own button (onDecisionBtn1) does the same", function()
        to_start()
        record()
        onDecisionBtn1(nil)
        assert_revealed()
    end)

    it("C4. a custom deck's list is not recorded as public; a community list is", function()
        to_start()
        local got
        Setup.record_standard_lists = function(sel)
            got = sel
        end
        State.players.player1.deck_source.kind = "custom"
        State.resolve_decision()
        assert.are.equal("none", got.red)
        assert.are.equal("thundersteps", got.blue)
    end)

    it(
        "C4b. (U12) Start lays a community seat's models out again from the scanned deck (a reload's cut top-up)",
        function()
            to_start()
            assert.are.equal(1, #layouts)
            State.resolve_decision()
            assert.are.equal(2, #layouts)
            assert.are.equal("player2", layouts[2].pk)
        end
    )

    it("C5. outside the Decks flow reveal_board does nothing", function()
        assert.is_false(Setup.reveal_board())
        assert.is_nil(writes["engineHud.active"])
        State.decks_stage = "done"
        assert.is_false(Setup.reveal_board())
    end)

    it("C6. outside the Decks flow setup_ready paints the HUD prompt as before", function()
        UI_Decision.show({ type = "setup_ready", player_key = "player1", context = {} })
        assert.are.equal("true", writes["enginePrompt.active"])
        assert.is_truthy(tostring(writes["enginePromptText.text"]):find("SETUP READY", 1, true))
    end)

    it("C7. inside it the prompt is not painted: the Decks panel's Start shows instead", function()
        to_start()
        DecksUI.stage = "loading"
        record()
        UI_Decision.show(State.pending_decision)
        assert.are.equal("false", writes["enginePrompt.active"])
        assert.is_nil(writes["enginePromptText.text"])
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
    end)
end)

describe("S352 D: the box deck replaced inside the unpack", function()
    local real_unpack

    setup(function()
        real_unpack = Setup.unpack_deck_box
    end)

    local shuffled, built, completed

    local function run(contained, replace)
        shuffled, built, completed = 0, nil, 0
        DeckBuild.replace_box_deck = replace
        local deck_obj = {
            getData = function()
                return { ContainedObjects = contained }
            end,
            takeObject = function(o)
                local c = {
                    getGUID = function()
                        return "x"
                    end,
                }
                if o.callback_function then
                    o.callback_function(c)
                end
                return c
            end,
            shuffle = function()
                shuffled = shuffled + 1
            end,
        }
        built = deck_obj
        local bag = {
            getObjects = function()
                return { { name = "Deck", guid = "deckguid" } }
            end,
            takeObject = function(o)
                o.callback_function(deck_obj)
                return deck_obj
            end,
            destruct = function() end,
        }
        _G.getObjectFromGUID = function()
            return {
                clone = function()
                    return bag
                end,
            }
        end
        State.players.player1.deck_source = { kind = "community", name = "n", seeker = "griza", cards = { A = 1 } }
        real_unpack("g", "Red", function()
            completed = completed + 1
        end, nil, { cards = { A = 1 }, faces = { A = "u" } })
    end

    it("D1. after the Seeker and Legacy are out: the list is built in place, no box shuffle, one completion", function()
        local asked
        run({ { CardID = 900002, GUID = "s" } }, function(pk, cards, on_done, opts)
            asked = { pk = pk, cards = cards, opts = opts }
            on_done({ shuffle = function() end })
            return true
        end)
        assert.are.equal("player1", asked.pk)
        assert.are.same({ A = 1 }, asked.cards)
        assert.are.equal(built, asked.opts.deck)
        assert.are.same({ A = "u" }, asked.opts.faces)
        assert.is_true(asked.opts.shuffle)
        assert.are.equal(0, shuffled)
        assert.are.equal(1, completed)
    end)

    it("D2. a list that cannot be built: the box deck is played (shuffled), the seat records Official", function()
        run({}, function(_pk, _cards, on_done)
            on_done(nil, "player1: no picture for A")
            return false, "player1: no picture for A"
        end)
        assert.are.equal(1, shuffled)
        assert.are.equal(1, completed)
        assert.are.equal("official", State.players.player1.deck_source.kind)
        assert.are.same(DeckBuild.lists_for("griza").official.cards, State.players.player1.deck_source.cards)
        local said = false
        for _, l in ipairs(lines) do
            said = said or (l:find("could not be built", 1, true) ~= nil)
        end
        assert.is_true(said)
    end)

    it(
        "D2b. (U21) the fallback tells the Hard connector the box deck, with the same style; a non-agent seat not",
        function()
            local told = {}
            rawset(_G, "AgentLink", {
                on_hard_style_ready = function(style, seeker, deck)
                    told[#told + 1] = { style = style, seeker = seeker, deck = deck }
                    return true
                end,
            })
            Setup._decks_style = { player1 = "mstats" }
            run({}, function(_pk, _cards, on_done)
                on_done(nil, "no picture")
                return false, "no picture"
            end)
            assert.are.equal(1, #told)
            assert.are.same(
                { style = "mstats", seeker = "griza", deck = { kind = "official", name = "Official" } },
                told[1]
            )
            Setup._decks_style = {}
            run({}, function(_pk, _cards, on_done)
                on_done(nil, "no picture")
                return false, "no picture"
            end)
            rawset(_G, "AgentLink", nil)
            assert.are.equal(1, #told)
        end
    )

    it(
        "D2c. (U20) a build that took the box deck away and failed: no shuffle of the dead deck, the chat says so",
        function()
            run({}, function(_pk, _cards, on_done, opts)
                opts.deck.isDestroyed = function()
                    return true
                end
                on_done(nil, "spawn failed")
                return false, "spawn failed"
            end)
            assert.are.equal(0, shuffled)
            assert.are.equal(1, completed)
            local gone, played = false, false
            for _, l in ipairs(lines) do
                gone = gone or (l:find("the box deck is gone too", 1, true) ~= nil)
                played = played or (l:find("the box deck is played", 1, true) ~= nil)
            end
            assert.is_true(gone)
            assert.is_false(played)
        end
    )

    it("D3. no list asked: the box deck as before (shuffled, no build)", function()
        local asked = false
        DeckBuild.replace_box_deck = function()
            asked = true
        end
        shuffled, completed = 0, 0
        local deck_obj = {
            getData = function()
                return { ContainedObjects = {} }
            end,
            shuffle = function()
                shuffled = shuffled + 1
            end,
        }
        local bag = {
            getObjects = function()
                return { { name = "Deck", guid = "d" } }
            end,
            takeObject = function(o)
                o.callback_function(deck_obj)
            end,
            destruct = function() end,
        }
        _G.getObjectFromGUID = function()
            return {
                clone = function()
                    return bag
                end,
            }
        end
        real_unpack("g", "Red", function()
            completed = completed + 1
        end)
        assert.is_false(asked)
        assert.are.equal(1, shuffled)
        assert.are.equal(1, completed)
    end)
end)

describe("S352 E: a reload between the Decks confirm and Start", function()
    local store

    before_each(function()
        store = {}
        local n = 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S352#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            return deep(store[s])
        end
    end)

    it("E1. the Decks panel comes back at Start; the HUD, PLAY AGAIN and the importer stay down", function()
        to_start()
        local saved = onSave()
        State._on_pending_decision = nil
        State.init()
        DecksUI.reset()
        record()
        onLoad(saved)
        assert.are.equal("loading", State.decks_stage)
        assert.are.equal("thundersteps", State.players.player2.deck_source.seeker)
        assert.are.equal("setup_ready", State.pending_decision and State.pending_decision.type)
        assert.are.equal("true", writes["engineDecksPanel.active"])
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.are.equal("SIGRITH ANDRAVOS  vs  THUNDERSTEPS", writes["engineDecksTitle.text"])
        for _, l in ipairs(lines) do
            assert.is_nil(l:find("still being set up", 1, true), "both decks were finished")
        end
        assert.are_not.equal("true", writes["engineHud.active"])
        assert.is_nil(writes["deckNewSpawnerPanel.active"])
        assert.is_nil(writes["playAgainPanel.active"])
        -- and Start still starts
        Setup.populate_decks_from_table = function() end
        local started = 0
        Phases.start_game = function()
            started = started + 1
        end
        onDecksStart({ color = "Red" })
        assert.are.equal(1, started)
        assert.are.equal("true", writes["engineHud.active"])
    end)

    it("E1b. (U16) a seat not finished at the save is named, marked and laid out from the table at Start", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        DecksUI.choose("blue", "mstats")
        onConfirmDecks()
        unpacked[2].done() -- Blue (its list and models) finished, Red's unpack never came back
        local saved = onSave()
        State._on_pending_decision = nil
        State.init()
        DecksUI.reset()
        record()
        lines = {}
        onLoad(saved)
        assert.is_false(State.players.player1.deck_source.in_place)
        assert.is_true(State.players.player2.deck_source.in_place)
        local red, blue = false, false
        for _, l in ipairs(lines) do
            red = red or (l:find("Red's deck was still being set up", 1, true) ~= nil)
            blue = blue or (l:find("Blue's deck was still being set up", 1, true) ~= nil)
        end
        assert.is_true(red)
        assert.is_false(blue)
        assert.are.equal("setup_ready", State.pending_decision and State.pending_decision.type)
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        Setup.populate_decks_from_table = function() end
        Phases.start_game = function() end
        layouts = {}
        State.resolve_decision()
        local red_laid = false
        for _, l in ipairs(layouts) do
            red_laid = red_laid or l.pk == "player1"
        end
        assert.is_true(red_laid, "the official Red seat, cut short, is laid out from its scanned deck")
    end)

    it("E2. after Start a reload restores the HUD as before (no Decks panel)", function()
        to_start()
        Setup.populate_decks_from_table = function() end
        Phases.start_game = function() end
        State.resolve_decision()
        local saved = onSave()
        State._on_pending_decision = nil
        State.init()
        record()
        onLoad(saved)
        assert.are.equal("done", State.decks_stage)
        assert.are.equal("true", writes["engineHud.active"])
        assert.are_not.equal("true", writes["engineDecksPanel.active"])
        -- the Decks flow never shows the Deck Importer
        assert.is_nil(writes["deckNewSpawnerPanel.active"])
    end)

    it("E3. before the Decks confirm a reload goes back to the main menu (nothing restored)", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        local saved = onSave()
        State.init()
        DecksUI.reset()
        record()
        onLoad(saved)
        assert.is_false(State.setup_started)
        assert.is_nil(State.pending_decision)
        assert.are_not.equal("true", writes["engineDecksPanel.active"])
    end)
end)
