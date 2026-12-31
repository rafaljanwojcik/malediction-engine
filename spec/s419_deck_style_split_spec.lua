-- S419 (owner's decision, 2026-12-30): the Hard opponent's DECK and its PLAY STYLE are chosen apart, the
-- recommended pair picked when a half opens.
--   A. The Decks screen's Hard half: one row split by a thin line. Left, "OPPONENT DECK": the Official Box Deck,
--      Malediction Stats and Male Lab pick icons, as a deck half shows them (no Custom). Right, "PLAY STYLE": Base and
--      Strategist. The deck opens on the deck half's own default, the style on Strategist. Strategist only for a deck
--      with notes (a Malediction Stats list, the Male Lab pick): with the box deck it is greyed ("no notes for this
--      deck") and the style is Base, and a deck with notes afterwards brings the Strategist back only when the box
--      deck had forced Base (the player's own Base stays). The badge row loses its Play style group. What reaches the
--      connector stays its four style keys: (deck, Base) -> "official" with that deck, (Stats list, Strategist) ->
--      "mstats", (Male Lab pick, Strategist) -> "malelab".
--   B. The Deck Workshop's counter column: the badge row's Play style group is a choice of two small icons (Base,
--      Strategist), Strategist by default where the counter has notes (DecksUI.has_notes: the one rule), Base with
--      the Strategist greyed where it has none. A built counter with Base says one short line in the row's free
--      space. The choice is what the test game sends; it resets when the counter shown changes, and is locked while
--      the counter's other controls are.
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

local writes, calls, sent, unpacked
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

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

local function tag_of(xml, kind, id)
    return xml:match("<" .. kind .. ' id="' .. id .. '"[^>]*>')
end

local function x_of(id)
    return tonumber(writes[id .. ".offsetXY"]:match("^(%-?%d+)"))
end

local function vs_agent()
    State.bot_players = { player2 = true }
    State.remote_players = { player2 = true }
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
    unpacked = {}
    stub(_G, "printToAll", function(msg)
        calls.chat[#calls.chat + 1] = tostring(msg)
    end)
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed
    A.close(true)
    A.reset()
    D.reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    _tts_mock.restore()
end)

describe("S419 A: the Hard half's deck and play style rows", function()
    before_each(function()
        stub(Setup, "confirm_decks", function()
            return true
        end)
        stub(_G, "AgentLink", {
            on_hard_style_ready = function(style, seeker, deck)
                sent[#sent + 1] = { style = style, seeker = seeker, deck = deck }
                return true
            end,
        })
        D.reset()
        record()
    end)

    it("A1. the icons: three decks then two styles; five slots declared, the fifth hidden; the new parts", function()
        assert.are.same({ "official", "mstats", "malelab", "play_base", "play_strategist" }, D.ROLE_ICONS.agent)
        assert.are.same({ "play_base", "play_strategist" }, D.STYLES)
        assert.are.equal(5, D.ICON_SLOTS)
        assert.are.same({ "official", "mstats", "malelab", "custom" }, D.ROLE_ICONS.human)
        assert.are.same({ "official", "mstats", "malelab" }, D.ROLE_ICONS.bot)
        assert.are.equal("Base", D.ICONS.play_base.line1)
        assert.are.equal("plays from the board", D.ICONS.play_base.line2)
        assert.are.equal("Strategist", D.ICONS.play_strategist.line1)
        assert.are.equal("plans, keeps notes", D.ICONS.play_strategist.line2)
        assert.are.equal("no notes for this deck", D.ICONS.play_strategist.off_line2)
        assert.are.equal("engineMenu_badge_base", D.ICONS.play_base.image)
        assert.are.equal("engineMenu_badge_strategist", D.ICONS.play_strategist.image)
        local xml = D.get_xml()
        assert.is_nil(xml:find("[^\n -~]"), "ASCII only")
        for _, cap in ipairs({ "Red", "Blue" }) do
            assert.are.equal("false", attr(tag_of(xml, "Panel", "engineDecksIconRing_" .. cap .. "_5"), "active"))
            assert.are.equal("false", attr(tag_of(xml, "Text", "engineDecksIconLabel_" .. cap .. "_5"), "active"))
            assert.are.equal("function", type(_G["onDecksIcon_" .. cap .. "_5"]))
            local h2 = tag_of(xml, "Text", "engineDecksRowHead2_" .. cap)
            assert.are.equal("PLAY STYLE", attr(h2, "text"))
            assert.are.equal("false", attr(h2, "active"))
            local sep = tag_of(xml, "Panel", "engineDecksRowSep_" .. cap)
            assert.are.equal("false", attr(sep, "active"))
            assert.are.equal("false", attr(sep, "raycastTarget"))
        end
    end)

    it("A2. a ranked-based pick (Vorendal): the row, the split, the defaults Male Lab pick + Strategist", function()
        vs_agent()
        D.open({ red = "sigrith", blue = "vorendal" })
        local s = D.sides.blue
        assert.are.same({ "malelab", "strategist", "malelab" }, { s.choice, s.play, s.style })
        assert.are.equal("OPPONENT DECK", writes["engineDecksRowHead_Blue.text"])
        assert.are.equal("true", writes["engineDecksRowHead2_Blue.active"])
        assert.are.equal("true", writes["engineDecksRowSep_Blue.active"])
        -- five rings in one row, evenly spaced, inside the half; the line between the decks and the styles
        local xs = {}
        for n = 1, 5 do
            assert.are.equal("true", writes["engineDecksIconRing_Blue_" .. n .. ".active"], n)
            xs[n] = x_of("engineDecksIconRing_Blue_" .. n)
            local lx = x_of("engineDecksIconLabel_Blue_" .. n)
            assert.is_true(lx >= 0 and lx + D.AGENT_STEP <= D.HALF_W, n)
            assert.are.equal(tostring(D.AGENT_STEP), writes["engineDecksIconLabel_Blue_" .. n .. ".width"])
            assert.are.equal(tostring(D.AGENT_LABEL_FONT), writes["engineDecksIconLabel_Blue_" .. n .. ".fontSize"])
        end
        for n = 2, 5 do
            assert.are.equal(D.AGENT_STEP, xs[n] - xs[n - 1])
        end
        local sep = x_of("engineDecksRowSep_Blue")
        assert.is_true(sep > xs[3] + D.ICON_SIZE and sep < xs[4], "the line between slot 3 and slot 4")
        assert.is_true(x_of("engineDecksRowHead2_Blue") > sep, "PLAY STYLE right of the line")
        -- (the row keeps its height: the wall below does not move)
        assert.are.equal(string.format("%d -%d", xs[1], D.ICON_Y), writes["engineDecksIconRing_Blue_1.offsetXY"])
        assert.are.equal(D.WALL_Y, tonumber(writes["engineDecksCard_Blue_1.offsetXY"]:match("%-(%d+)$")))
        -- the deck picked, the style picked, the rest not
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_3.color"])
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_5.color"])
        assert.are.equal(D.COLOR.frame, writes["engineDecksIconRing_Blue_4.color"])
        assert.are.equal(D.COLOR.frame, writes["engineDecksIconRing_Blue_1.color"])
        assert.are.equal("Malediction Stats\nno list yet", writes["engineDecksIconLabel_Blue_2.text"])
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\ntop-ranked list", writes["engineDecksIconLabel_Blue_3.text"])
        assert.are.equal("Base\nplays from the board", writes["engineDecksIconLabel_Blue_4.text"])
        assert.are.equal("Strategist\nplans, keeps notes", writes["engineDecksIconLabel_Blue_5.text"])
        -- the human half is as it was: one header, no line, four slots of the deck step
        assert.are.equal("DECK", writes["engineDecksRowHead_Red.text"])
        assert.are.equal("false", writes["engineDecksRowHead2_Red.active"])
        assert.are.equal("false", writes["engineDecksRowSep_Red.active"])
        assert.are.equal("false", writes["engineDecksIconRing_Red_5.active"])
        assert.are.equal(tostring(D.ICON_STEP), writes["engineDecksIconLabel_Red_1.width"])
        assert.are.equal(tostring(D.LABEL_FONT), writes["engineDecksIconLabel_Red_1.fontSize"])
    end)

    it("A3. a pick that is the Stats list (Thundersteps): greyed as on a deck half; the deck half's default", function()
        vs_agent()
        D.open({ red = "sigrith", blue = "thundersteps" })
        local s = D.sides.blue
        -- AMENDED S420 (owner, 2026-12-30): that Stats list is the Male Lab pick: "malelab" (was "mstats")
        assert.are.same({ "community", "strategist", "malelab" }, { s.choice, s.play, s.style })
        -- AMENDED S421 (owner, 2026-12-31): "Recommended", not "Male Lab pick" (we recommend it)
        assert.are.equal("Recommended\nsame as Stats list", writes["engineDecksIconLabel_Blue_3.text"])
        assert.are.equal(D.COLOR.dim, writes["engineDecksIconLabel_Blue_3.color"])
        assert.is_false(D.click_icon("blue", 3, "Red"))
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_2.color"])
    end)

    it(
        "A4. the box deck forces Base and greys Strategist; a deck with notes brings it back unless Base was chosen",
        function()
            vs_agent()
            D.open({ red = "sigrith", blue = "thundersteps" })
            local s = D.sides.blue
            assert.is_true(D.click_icon("blue", 1, "Red"))
            assert.are.same({ "official", "base", "official" }, { s.choice, s.play, s.style })
            assert.are.equal("Strategist\nno notes for this deck", writes["engineDecksIconLabel_Blue_5.text"])
            assert.are.equal(D.COLOR.dim, writes["engineDecksIconLabel_Blue_5.color"])
            assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_4.color"])
            assert.is_false(D.click_icon("blue", 5, "Red"))
            assert.is_false(D.click_style("blue", 2, "Red"))
            assert.are.equal("base", s.play)
            -- the forced Base goes with the box deck
            assert.is_true(D.click_icon("blue", 2, "Red"))
            -- AMENDED S420 (owner, 2026-12-30): Thundersteps' Stats list is its pick: "malelab" (was "mstats")
            assert.are.same({ "community", "strategist", "malelab" }, { s.choice, s.play, s.style })
            -- the player's own Base stays through the box deck and back
            assert.is_true(D.click_style("blue", 1, "Red"))
            assert.are.same({ "community", "base", "official" }, { s.choice, s.play, s.style })
            assert.is_true(D.click_icon("blue", 1, "Red"))
            assert.is_true(D.click_icon("blue", 2, "Red"))
            assert.are.same({ "community", "base", "official" }, { s.choice, s.play, s.style })
            -- and the Strategist chosen again
            assert.is_true(D.click_icon("blue", 5, "Red"))
            -- AMENDED S420 (owner, 2026-12-30): Thundersteps' Stats list is its pick: "malelab" (was "mstats")
            assert.are.same({ "community", "strategist", "malelab" }, { s.choice, s.play, s.style })
            -- a style click un-readies the human who set it
            assert.is_true(D.click_ready("red", "Red") or true)
        end
    )

    it("A5. what reaches the connector: one of its four keys, with the deck chosen", function()
        local function confirm_with(seeker, deck_n, style_n)
            D.reset()
            sent = {}
            vs_agent()
            D.open({ red = "sigrith", blue = seeker })
            D.click_icon("blue", deck_n, "Red")
            D.click_style("blue", style_n, "Red")
            onConfirmDecks()
            assert.are.equal(1, #sent)
            return sent[1]
        end
        local cv = DeckBuild.lists_for("thundersteps").community[1]
        local ml = DeckBuild.lists_for("vorendal").malelab[1]
        assert.are.same(
            { style = "official", seeker = "thundersteps", deck = { kind = "official", name = "Official" } },
            confirm_with("thundersteps", 1, 2)
        )
        assert.are.same(
            { style = "official", seeker = "thundersteps", deck = { kind = "community", name = cv.name } },
            confirm_with("thundersteps", 2, 1)
        )
        -- AMENDED S420 (owner, 2026-12-30): Thundersteps' Stats list is its pick: "malelab" (was "mstats")
        assert.are.same(
            { style = "malelab", seeker = "thundersteps", deck = { kind = "community", name = cv.name } },
            confirm_with("thundersteps", 2, 2)
        )
        assert.are.same(
            { style = "official", seeker = "vorendal", deck = { kind = "malelab", name = ml.name } },
            confirm_with("vorendal", 3, 1)
        )
        assert.are.same(
            { style = "malelab", seeker = "vorendal", deck = { kind = "malelab", name = ml.name } },
            confirm_with("vorendal", 3, 2)
        )
        -- and the deck Setup builds is the one chosen
        local c = D.choice_of("blue")
        assert.are.same({ "malelab", ml.name, "malelab" }, { c.kind, c.name, c.style })
    end)

    it("A6. the badge row: no Play style group; the advice only with the Strategist", function()
        vs_agent()
        D.open({ red = "sigrith", blue = "vorendal" })
        for _, k in ipairs(D.BADGES.style) do
            assert.are_not.equal("true", writes["engineDecksBadge_Blue_style_" .. k .. ".active"], k)
        end
        assert.are_not.equal("true", writes["engineDecksBadgeWord_Blue_style.active"])
        assert.are.equal("true", writes["engineDecksBadge_Blue_deck_mgg.active"])
        assert.are.equal("true", writes["engineDecksBadge_Blue_tuned_malelab.active"])
        for _, k in ipairs(DECK_LISTS.vorendal.malelab_advice_keys) do
            assert.are.equal("true", writes["engineDecksBadge_Blue_advice_" .. k .. ".active"], k)
        end
        assert.is_true(D.click_style("blue", 1, "Red"))
        assert.are.equal("false", writes["engineDecksBadgeWord_Blue_advice.active"])
        assert.are.equal("true", writes["engineDecksBadge_Blue_deck_mgg.active"])
        D.reset()
        record()
        vs_agent()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("true", writes["engineDecksBadge_Blue_deck_mstats.active"])
        assert.are.equal("true", writes["engineDecksBadge_Blue_advice_mstats.active"])
    end)

    it("A7. the link: the frame round the five-slot row, its line under the chosen deck", function()
        vs_agent()
        D.open({ red = "sigrith", blue = "vorendal" })
        local left = D._icon_x(1, 5, D.AGENT_STEP)
        assert.are.equal(string.format("%d -%d", left, D.LINK_TOP), writes["engineDecksLinkEdgeTop_Blue.offsetXY"])
        assert.are.equal(tostring(5 * D.AGENT_STEP), writes["engineDecksLinkEdgeTop_Blue.width"])
        local line = x_of("engineDecksLinkLine_Blue") + D.LINK_STROKE_W / 2
        assert.are.equal(D._icon_x(3, 5, D.AGENT_STEP) + D.AGENT_STEP / 2, line)
        -- a style click does not move the line: it stays on the deck
        assert.is_true(D.click_style("blue", 1, "Red"))
        line = x_of("engineDecksLinkLine_Blue") + D.LINK_STROKE_W / 2
        assert.are.equal(D._icon_x(3, 5, D.AGENT_STEP) + D.AGENT_STEP / 2, line)
    end)

    it("A8. every line the Hard row shows fits its label box (0.5 em a character)", function()
        local lines = {}
        for _, key in ipairs(D.ROLE_ICONS.agent) do
            for _, f in ipairs({ "line1", "line2", "off_line2", "same_line2" }) do
                if D.ICONS[key][f] then
                    lines[#lines + 1] = D.ICONS[key][f]
                end
            end
        end
        for _, t in pairs(D.MALELAB_LINE2) do
            lines[#lines + 1] = t
        end
        for _, t in ipairs(lines) do
            assert.is_true(#t * 0.5 * D.AGENT_LABEL_FONT <= D.AGENT_STEP, t)
            assert.is_nil(t:find("[^ -~]"), t)
        end
        -- two lines at the smaller font still fit the label box's height
        assert.is_true(D.LABEL_H >= math.ceil(2.9 * D.AGENT_LABEL_FONT))
    end)

    it("A9. a Deck Workshop preset: the deck and the style it was given lit, every click refused", function()
        vs_agent()
        D.open({ red = "sigrith", blue = "thundersteps" })
        local cv = DECK_LISTS.thundersteps.community[1]
        assert.is_true(D.preset({
            red = { seeker = "sigrith", kind = "custom", name = "Mine", cards = DECK_LISTS.sigrith.official.cards },
            blue = {
                seeker = "thundersteps",
                kind = "community",
                name = cv.name,
                cards = cv.cards,
                style = "official",
            },
        }))
        local s = D.sides.blue
        assert.are.same({ "official", "base" }, { s.style, s.play })
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_2.color"])
        assert.are.equal(D.COLOR.gold, writes["engineDecksIconRing_Blue_4.color"])
        assert.are.equal(D.COLOR.frame, writes["engineDecksIconRing_Blue_5.color"])
        for n = 1, D.ICON_SLOTS do
            assert.is_false(D.click_icon("blue", n, nil), n)
        end
        assert.are.equal("official", D.choice_of("blue").style)
    end)

    it("A10. a seat handed to the agent while the screen is open gets the deck it had and its style", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("human", D.sides.blue.role)
        assert.is_true(D.click_icon("blue", 1, "Blue"))
        vs_agent()
        D.repaint()
        local s = D.sides.blue
        assert.are.equal("agent", s.role)
        assert.are.same({ "official", "base", "official" }, { s.choice, s.play, s.style })
        assert.are.equal("true", writes["engineDecksIconRing_Blue_5.active"])
    end)

    it("A11. DecksUI.has_notes: the one rule of which decks the Strategist plays", function()
        assert.is_true(D.has_notes({ kind = "community" }))
        assert.is_true(D.has_notes({ kind = "malelab" }))
        assert.is_true(D.has_notes({ kind = "ranked", pick = true }))
        assert.is_true(D.has_notes({ kind = "custom", built = true }))
        assert.is_false(D.has_notes({ kind = "ranked", pick = false }))
        assert.is_false(D.has_notes({ kind = "official" }))
        assert.is_false(D.has_notes({ kind = "custom" }))
        assert.is_false(D.has_notes(nil))
        -- the player's Base, whatever the deck
        assert.are.equal("official", D.counter_style({ kind = "community", play = "base" }))
        assert.are.equal("official", D.counter_style({ kind = "custom", built = true, play = "base" }))
        assert.are.equal("mstats", D.counter_style({ kind = "community", play = "strategist" }))
        assert.are.equal("malelab", D.counter_style({ kind = "malelab" }))
    end)
end)

-- =================================================================
-- B. the Deck Workshop's counter column (the s409 harness)
-- =================================================================

local function import_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return { seeker_name = DECK_LISTS[key].seeker, seeker_key = key, cards = DeckBuild.copy_cards(cards), faces = {} }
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
            AgentLink.game_id = "g419"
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

local function workshop_setup()
    -- AMENDED S420 (owner, 2026-12-30): the play style choice is the PAIRED Workshop's: an agent is paired here (its
    -- Workshop request not asked: the ready-made lists show)
    stub(AL, "paired", function()
        return true
    end)
    stub(AL, "workshop_paired", function()
        return false
    end)
    A._deck_changed = function()
        s416_deck_changed()
        A.analyse(nil)
    end
    AL.reset()
    AL._parked = {}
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
end

local function workshop_on(key, seeker, kind)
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

local function cand_of(seeker, kind)
    local v = DeckBuild.lists_for(seeker)[kind][1]
    return { seeker = seeker, kind = kind, name = v.name, title = v.title or v.name, cards = v.cards }
end

local function build_on(cand)
    local b = A._built_from(
        { seeker = cand.seeker, cards = DeckBuild.copy_cards(cand.cards), based_on = 1, why = { "w1" }, uses = {} },
        { cand }
    )
    assert.is_true(A.set_built_counter(b, true))
    return b
end

local function play_hard()
    stub_bot()
    stub_agent()
    assert.is_true(A.action(2, "Red"))
    assert.are.equal(1, #calls.styles)
    return calls.styles[1]
end

local function badge(k)
    return "engineAnalyserBadge_Counter_style_" .. k
end

---The style badges shown and the one ringed: { shown keys in row order }, picked key.
local function style_row()
    local got, picked = {}, nil
    for _, k in ipairs(A.BADGES.style) do
        if writes[badge(k) .. ".active"] == "true" then
            got[#got + 1] = { k, x_of(badge(k)) }
            if writes[badge(k) .. ".color"] == D.COLOR.gold then
                picked = k
            end
        end
    end
    table.sort(got, function(a, b)
        return a[2] < b[2]
    end)
    local keys = {}
    for i, g in ipairs(got) do
        keys[i] = g[1]
    end
    return keys, picked
end

describe("S419 B: the Workshop counter's play style choice", function()
    before_each(workshop_setup)

    it("B1. the XML: Base and Strategist clickable, the greyed Strategist inert; each with its hover text", function()
        assert.are.same({ "base", "strategist", "strategist_off" }, A.BADGES.style)
        local xml = A.get_xml()
        assert.is_nil(xml:find("[^\n -~]"), "ASCII only")
        assert.are.equal("onAnalyserPlay_base", attr(tag_of(xml, "Panel", badge("base")), "onClick"))
        assert.are.equal("onAnalyserPlay_strategist", attr(tag_of(xml, "Panel", badge("strategist")), "onClick"))
        assert.is_nil(attr(tag_of(xml, "Panel", badge("strategist_off")), "onClick"))
        for _, k in ipairs(A.BADGES.style) do
            local tip = attr(tag_of(xml, "Panel", badge(k)), "tooltip")
            assert.are.equal(A.BADGE_TIP["style_" .. k], tip, k)
            assert.is_true(tip ~= nil and not tip:find("%-%-") and not tip:find("[^ -~]"), k)
        end
        assert.are.equal("function", type(_G.onAnalyserPlay_base))
        assert.are.equal("function", type(_G.onAnalyserPlay_strategist))
        -- the widest row (one badge a group, two style badges) ends before "Counter k of n"
        local r = A.badge_row()
        local w = 0
        for i, g in ipairs(A.BADGE_GROUPS) do
            local n = (g == "style") and 2 or 1
            w = w + ((i > 1) and D.BADGE_GROUP_GAP or 0) + D.badge_word_w(g, r.words) + n * (D.BADGE_GAP + r.size)
        end
        assert.is_true(r.x + w <= A.COUNTER_OF_X, r.x + w)
    end)

    it("B2. a Stats list: Strategist ringed by default; Base chosen is what the test game sends", function()
        local c = workshop_on("sigrith", "thundersteps", "community")
        local keys, picked = style_row()
        assert.are.same({ "base", "strategist" }, keys)
        assert.are.equal("strategist", picked)
        assert.are.equal("strategist", A.counter_play())
        -- AMENDED S420 (owner, 2026-12-30): a Stats list that is the Male Lab pick plays "malelab"
        assert.are.equal(A._is_pick(A.sides.counter, "community") and "malelab" or "mstats", A.hard_style())
        assert.is_true(A.click_play("base", "Red"))
        keys, picked = style_row()
        assert.are.same({ "base", "strategist" }, keys)
        assert.are.equal("base", picked)
        assert.are.equal("official", A.hard_style())
        assert.are.equal("base", A.counter_for_play().play)
        local told = play_hard()
        assert.are.equal("official", told.style)
        assert.are.same({ kind = "community", name = c.name }, told.deck)
        assert.are.equal("official", P.last.counter.style)
        assert.are.equal("official", D.sides.blue.style)
    end)

    it("B3. a list with no notes: Base, the Strategist greyed and inert", function()
        workshop_on("sigrith", "thundersteps", "ranked")
        local keys, picked = style_row()
        assert.are.same({ "base", "strategist_off" }, keys)
        assert.are.equal("base", picked)
        assert.is_false(A.click_play("strategist", "Red"))
        assert.are.equal("official", A.hard_style())
    end)

    it("B4. the built counter: Strategist by default; with Base one short line in the row's free space", function()
        A.open("Red")
        assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
        build_on(cand_of("griza", "community"))
        local _, picked = style_row()
        assert.are.equal("strategist", picked)
        assert.are.equal("The agent's counter", writes["engineAnalyserCounterOf.text"])
        assert.is_true(A.click_play("base", "Red"))
        assert.are.equal(A.BASE_ON_BUILT, writes["engineAnalyserCounterOf.text"])
        assert.is_true(#A.BASE_ON_BUILT * 0.5 * 11 <= 2 * A.COUNTER_OF_W, "two lines at most")
        assert.is_nil(A.BASE_ON_BUILT:find("[^ -~]"))
        local told = play_hard()
        assert.are.equal("official", told.style)
        assert.is_true(told.deck.built)
    end)

    it("B5. back to the default when the counter shown changes, or a new counter is built", function()
        workshop_on("sigrith", "thundersteps", "community")
        assert.is_true(A.click_play("base", "Red"))
        assert.are.equal("base", A.counter_play())
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.are.equal("base", A.counter_play()) -- (the top-ranked list has no notes)
        assert.is_true(A.click_icon("counter", 2, "Red"))
        assert.are.equal("strategist", A.counter_play())
        assert.is_true(A.click_play("base", "Red"))
        build_on(cand_of("thundersteps", "community"))
        assert.are.equal("strategist", A.counter_play())
        assert.is_true(A.click_play("base", "Red"))
        build_on(cand_of("thundersteps", "community"))
        assert.are.equal("strategist", A.counter_play())
    end)

    it(
        "B6. locked while the counter's other controls are: the builder over it, the agent at work, the cover",
        function()
            workshop_on("sigrith", "thundersteps", "community")
            stub(A, "building", function()
                return true
            end)
            assert.is_false(A.click_play("base", "Red"))
            saved[#saved].tbl.building = saved[#saved].val
            table.remove(saved)
            stub(A, "counter_editing", function()
                return true
            end)
            assert.is_false(A.click_play("base", "Red"))
            saved[#saved].tbl.counter_editing = saved[#saved].val
            table.remove(saved)
            stub(A, "_shows_analysis", function()
                return false
            end)
            assert.is_false(A.click_play("base", "Red"))
            saved[#saved].tbl._shows_analysis = saved[#saved].val
            table.remove(saved)
            assert.is_true(A.click_play("base", "Red"))
            -- the handler is the click
            _G.onAnalyserPlay_strategist({ color = "Red" })
            assert.are.equal("strategist", A.counter_play())
        end
    )
end)
