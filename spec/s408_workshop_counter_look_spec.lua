-- S408 (owner, 2026-12-29): the Deck Workshop's counter column, its look iteration (lua/analyser_ui.lua).
--   1. The icon row: Built counter | the counter Seeker's Malediction Stats list | its top-ranked malediction.gg list,
--      each list shown by its source (the Malediction Stats logo / the malediction.gg mark) with "ready-made list",
--      or, where that list IS the Seeker's Male Lab pick (by cards; both: the Malediction Stats one), by the Male Lab
--      icon with where the pick came from. Choices and wire kinds stay "community" / "ranked".
--   2. The Built counter shows the Strategist picture (the brain in a card).
--   3. Header words over the row: TUNED TO YOUR DECK (slot 1), READY-MADE LISTS (slots 2-3); the Built counter's
--      second line: made for your deck / for your previous list / not built yet.
--   4. While a Workshop request to the agent is open the Built counter's line says the agent is building (or
--      updating). AMENDED S417: its picture no longer pulses (it shines, spec/s417_shine_spec.lua).
--   5. A badge row under the icons (Deck / Tuned / Play style, the Decks screen's badges with their own hover texts)
--      REPLACES the source line and the hint's words: the line under the title is the list's readable title only.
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
local D = DecksUI
local writes, log

local function record()
    writes, log = {}, {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
        log[#log + 1] = id .. "." .. attr
    end)
end

local function import_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return { seeker_name = DECK_LISTS[key].seeker, seeker_key = key, cards = DeckBuild.copy_cards(cards), faces = {} }
end

---Build another counter until the counter column shows `seeker`'s `kind` candidate (real WorkshopCounter).
local function to_counter(seeker, kind)
    for _ = 1, #(A._cands or {}) do
        local c = A.choice_of("counter")
        if A.sides.counter.seeker == seeker and c.kind == kind then
            return c
        end
        A.another_counter("Red")
    end
    error("no candidate " .. seeker .. " " .. kind)
end

local link
local saved_link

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
    saved_link = rawget(_G, "AgentLink")
    rawset(_G, "AgentLink", nil)
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    A.close(true)
    A.reset()
    rawset(_G, "AgentLink", saved_link)
    _tts_mock.restore()
end)

---A paired link stub: the request's on_state is kept in link.cb.
local function pair()
    link = { asks = 0, cancels = 0 }
    rawset(_G, "AgentLink", {
        -- AMENDED S420 (owner, 2026-12-30): the Workshop's paired form reads AgentLink.paired
        paired = function()
            return true
        end,
        workshop_paired = function()
            return true
        end,
        workshop_ask = function(_req, cb)
            link.asks = link.asks + 1
            link.cb = cb
            return "r" .. link.asks
        end,
        workshop_cancel = function()
            link.cancels = link.cancels + 1
        end,
        workshop_text = function(state)
            return "state " .. tostring(state)
        end,
    })
end

describe("S408 1: the icon row by source, the Male Lab pick by its icon", function()
    it("1a. slot keys and choices: Built counter, Malediction Stats, malediction.gg; wire kinds unchanged", function()
        assert.are.same({ "counter_built", "mstats", "counter_mgg" }, A.ICONS.counter)
        assert.are.same({ counter_built = "built", mstats = "community", counter_mgg = "ranked" }, A.ICON_CHOICE)
        assert.are.equal("malediction.gg", D.ICONS.counter_mgg.line1)
        assert.are.equal("engineMenu_badge_mgg", D.ICONS.counter_mgg.image)
        assert.are.equal("#1", D.ICONS.counter_mgg.glyph)
        -- the Decks screen's Top ranked definition is its own, unchanged
        assert.are.equal("Top ranked", D.ICONS.ranked.line1)
        assert.are.equal(D.RANKED_ICON_URL, D.ICONS.ranked.image)
    end)

    it("1b. Thundersteps: its Malediction Stats list is its Male Lab pick; its top-ranked list is not", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        to_counter("thundersteps", "community")
        -- AMENDED S418: the Male Lab pick's picture follows where it started (Thundersteps': a Malediction Stats list)
        -- AMENDED S421 (owner, 2026-12-31): the Workshop shows the slots by their own source and names (no relabel,
        -- no merged picture); the slot holding the best list vs your deck says "best vs your deck"
        assert.are.equal("engineMenu_mstats", writes["engineAnalyserIconImg_Counter_2.image"])
        assert.are.equal(
            "Malediction Stats\n" .. ((A.best_choice(A.sides.counter) == "community") and A.LINE2_BEST or A.LINE2_LIST),
            writes["engineAnalyserIconLabel_Counter_2.text"]
        )
        assert.are.equal("engineMenu_badge_mgg", writes["engineAnalyserIconImg_Counter_3.image"])
        assert.are.equal(
            "malediction.gg\n" .. ((A.best_choice(A.sides.counter) == "ranked") and A.LINE2_BEST or A.LINE2_LIST),
            writes["engineAnalyserIconLabel_Counter_3.text"]
        )
        -- the top-ranked list: still kind "ranked" on the wire
        assert.is_true(A.click_icon("counter", 3, "Red"))
        local cf = A.counter_for_play()
        assert.are.equal("ranked", cf.kind)
        assert.are.equal(DeckBuild.lists_for("thundersteps").ranked[1].name, cf.name)
        assert.are.equal(D.COLOR.gold, writes["engineAnalyserIconRing_Counter_3.color"])
    end)

    it("1c. a Seeker whose pick is its top-ranked list (no Malediction Stats list): slot 3 is the pick", function()
        A.open("Red")
        A.apply_import(import_of("thundersteps"))
        to_counter("auric", "ranked")
        assert.is_false(A.icon_available("counter", "mstats"))
        assert.are.equal("Malediction Stats\nno list yet", writes["engineAnalyserIconLabel_Counter_2.text"])
        assert.are.equal("engineMenu_mstats", writes["engineAnalyserIconImg_Counter_2.image"])
        -- AMENDED S418: the Male Lab pick's picture follows where it started (Auric's: a top-ranked list)
        -- AMENDED S421 (owner, 2026-12-31): the Workshop shows the slots by their own source and names (no relabel,
        -- no merged picture); the slot holding the best list vs your deck says "best vs your deck"
        assert.are.equal("engineMenu_badge_mgg", writes["engineAnalyserIconImg_Counter_3.image"])
        assert.are.equal(
            "malediction.gg\n" .. ((A.best_choice(A.sides.counter) == "ranked") and A.LINE2_BEST or A.LINE2_LIST),
            writes["engineAnalyserIconLabel_Counter_3.text"]
        )
        assert.are.equal("ranked", A.counter_for_play().kind)
    end)

    it("1d. Griza: the two lists are one (both the pick): slot 2 is the pick, slot 3 greyed as before", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        to_counter("griza", "community")
        -- AMENDED S421 (owner, 2026-12-31): the Workshop shows the slots by their own source and names (no relabel,
        -- no merged picture); the slot holding the best list vs your deck says "best vs your deck"
        assert.are.equal(
            "Malediction Stats\n" .. ((A.best_choice(A.sides.counter) == "community") and A.LINE2_BEST or A.LINE2_LIST),
            writes["engineAnalyserIconLabel_Counter_2.text"]
        )
        assert.is_false(A.icon_available("counter", "counter_mgg"))
        assert.are.equal("malediction.gg\nsame as Stats list", writes["engineAnalyserIconLabel_Counter_3.text"])
        assert.are.equal("engineMenu_badge_mgg", writes["engineAnalyserIconImg_Counter_3.image"])
    end)
end)

describe("S408 2-3: the Built counter's picture, the header words, the lines", function()
    it("2a. the Strategist picture (the old glyph when the asset is not known)", function()
        A.open("Red")
        assert.are.equal("engineMenu_badge_strategist", writes["engineAnalyserIconImg_Counter_1.image"])
        assert.are.equal("false", writes["engineAnalyserIconGlyph_Counter_1.active"])
        local pic = D.icon_picture({ glyph = "C", image = "engineMenu_no_such_asset" }, "blue", 38)
        assert.is_nil(pic)
        assert.are.equal("C", D.ICONS.counter_built.glyph)
    end)

    it("3a. the header words sit over their slots, between the title line and the rings", function()
        local xml = A.get_xml()
        local tuned = xml:match('<Text id="engineAnalyserHeadTuned"[^>]*>')
        local lists = xml:match('<Text id="engineAnalyserHeadLists"[^>]*>')
        assert.is_truthy(tuned:find('text="TUNED TO YOUR DECK"', 1, true))
        assert.is_truthy(lists:find('text="READY-MADE LISTS"', 1, true))
        local function geo(tag)
            local x, y = tag:match('offsetXY="(%d+) %-(%d+)"')
            return tonumber(x),
                tonumber(y),
                tonumber(tag:match(' width="(%d+)"')),
                tonumber(tag:match(' height="(%d+)"'))
        end
        local tx, ty, tw, th = geo(tuned)
        local lx, _, lw = geo(lists)
        assert.are.same({ A.ICON_X0, A.ICON_STEP }, { tx, tw })
        assert.are.same({ A.ICON_X0 + A.ICON_STEP, 2 * A.ICON_STEP }, { lx, lw })
        assert.is_true(lx + lw <= A.COL_W.counter - 14)
        local hint = xml:match('<Text id="engineAnalyserHint_Counter"[^>]*>')
        local _, hy, _, hh = geo(hint)
        assert.is_true(hy + hh <= ty, "below the title line")
        assert.is_true(ty + th <= A.ICON_Y, "above the rings")
        -- the rest of the head: labels, badges, WHY row, why box, count line, in that order, none overlapping
        assert.is_true(A.ICON_Y + A.ICON_RING <= A.LABEL_Y)
        assert.is_true(A.LABEL_Y + A.LABEL_H <= A.BADGE_Y)
        assert.is_true(A.BADGE_Y + A.BADGE_SIZE <= A.WHY_HEAD_Y)
        assert.is_true(A.WHY_HEAD_Y + A.WHY_HEAD_H <= A.WHY_Y)
        assert.is_true(A.WHY_Y + A.WHY_H <= A.WALL_Y_COUNTER - 20)
        -- AMENDED S412 (owner, 2026-12-30: more separation between the rows): the wall starts lower, under the count
        -- line (was 320; spec/s412_workshop_review_spec checks every block's gap)
        assert.are.equal(A.COUNT_Y_COUNTER + A.COUNT_H + A.BLOCK_GAP, A.WALL_Y_COUNTER)
        -- no source line any more
        assert.is_nil(xml:find('id="engineAnalyserSource"', 1, true))
    end)

    it("3b. the Built counter's second line: not built yet, made for your deck, for your previous list", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        -- AMENDED S420 (owner, 2026-12-30): no agent paired here: the greyed slot says what it needs
        assert.are.equal("Built counter\nneeds the agent", writes["engineAnalyserIconLabel_Counter_1.text"])
        local cards = DeckBuild.lists_for("griza").community[1].cards
        assert.is_true(A.set_built_counter({ seeker = "griza", cards = cards }))
        assert.are.equal("Built counter\nmade for your deck", writes["engineAnalyserIconLabel_Counter_1.text"])
        A.apply_import(import_of("polinore"))
        assert.are.equal("Built counter\nfor your previous list", writes["engineAnalyserIconLabel_Counter_1.text"])
    end)

    it("3c. the title line: the list's readable title, cut to fit; the built one names its base list", function()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        local c = to_counter("thundersteps", "community")
        assert.are.equal(c.title, writes["engineAnalyserHint_Counter.text"])
        assert.are.equal("abc", A._fit_hint("", "abc", ""))
        local long = A._fit_hint("Built from ", string.rep("x", 80), "")
        assert.are.equal(A.HINT_MAX, #long)
        assert.is_truthy(long:find("%.%.%.$"))
        -- never half a UTF-8 character
        local cut = A._fit_hint("", string.rep("a", A.HINT_MAX - 4) .. "\195\137" .. string.rep("b", 10), "")
        assert.is_nil(cut:find("\195%.", 1))
        -- your column keeps its own hint
        assert.are.equal("custom deck, imported", A._hint_of("mine"))
    end)
end)

describe("S408 4: the pulse while the agent is building", function()
    local function img(attr)
        return writes["engineAnalyserIconImg_Counter_1." .. attr]
    end

    -- AMENDED S417 (owner, 2026-12-30: the icons "only shine"): the Built counter no longer grows and shrinks, and
    -- the wait has no Wait.time timer of its own (the shine runs on Wait.frames, spec/s417_shine_spec.lua): its
    -- picture stays at its resting size throughout and only the ask's delay is a timer.
    it("4a. asked: its line says the agent is building, its picture at rest size, no timer of its own", function()
        pair()
        _tts_mock.wait_time_defer(true)
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        assert.is_true(A.building())
        assert.is_true(A._pulse_on)
        assert.are.equal("Built counter\nagent is building...", writes["engineAnalyserIconLabel_Counter_1.text"])
        -- the ask's delay only (AMENDED S417: was the ask's delay and the pulse's one timer)
        assert.are.equal(1, _tts_mock.wait_time_pending()) -- AMENDED S417
        assert.are.equal(A.ASK_DELAY_S, _tts_mock.wait_time_seconds(1)) -- AMENDED S417
        _tts_mock.wait_time_step()
        assert.are.equal(1, link.asks)
        assert.are.equal("38", img("width")) -- AMENDED S417: rest size (was 40, the pulse's first step)
        assert.are.equal("38", img("height")) -- AMENDED S417
        assert.are.equal("0 0", img("offsetXY")) -- AMENDED S417
        assert.are.equal(0, _tts_mock.wait_time_pending()) -- AMENDED S417: no pulse timer
        record()
        _tts_mock.wait_time_step()
        -- AMENDED S417: nothing steps any more: no size write to either icon, no colour fade
        assert.are.same({}, log) -- AMENDED S417
        -- the answer: the wait stops, the picture at its normal size
        link.cb("done", { analysis = {} })
        assert.is_false(A._pulse_on)
        assert.is_false(A.building())
        assert.is_nil(img("width")) -- AMENDED S417: never moved, so never written again
        assert.are.equal("Built counter\nnot built yet", writes["engineAnalyserIconLabel_Counter_1.text"])
        _tts_mock.wait_time_step()
        assert.are.equal(0, _tts_mock.wait_time_pending())
        _tts_mock.wait_time_defer(false)
    end)

    it(
        "4b. refused, failed, cancelled (a new deck asks again), closed: it stops; a reopen's old timer paints nothing",
        function()
            pair()
            _tts_mock.wait_time_defer(true)
            A.open("Red")
            A.apply_import(import_of("sigrith"))
            _tts_mock.wait_time_step()
            link.cb("refused", { why = { "no" } })
            assert.is_false(A._pulse_on)
            -- a new deck: the old request is cancelled and a new one asked: pulsing again, still one timer
            A.apply_import(import_of("polinore"))
            assert.is_true(A._pulse_on)
            _tts_mock.wait_time_step()
            link.cb("failed", { reason = "timeout" })
            assert.is_false(A._pulse_on)
            A.apply_import(import_of("griza"))
            assert.is_true(A._pulse_on)
            local cancels = link.cancels
            A.close(true)
            assert.is_false(A._pulse_on)
            assert.is_true(link.cancels > cancels)
            assert.are.equal("38", img("width"))
            -- reopened at once: a new wait (the answer for this deck never came)
            A.open("Red")
            assert.is_true(A._pulse_on)
            -- AMENDED S417: the wait has no timer of its own (the shine runs on frames, s417 S2): every timer is
            -- an ask's delay, and stepping them paints no size (was: one PULSE_S timer, the old one painting nothing)
            for i = 1, _tts_mock.wait_time_pending() do
                assert.are.equal(A.ASK_DELAY_S, _tts_mock.wait_time_seconds(i), "no pulse timer") -- AMENDED S417
            end
            record()
            _tts_mock.wait_time_step()
            _tts_mock.wait_time_step()
            assert.is_nil(img("width"), "no size step") -- AMENDED S417
            assert.is_true(A._pulse_on) -- AMENDED S417
            _tts_mock.wait_time_defer(false)
        end
    )

    it("4c. a stale counter shown: 'agent is updating...' and still clickable; not paired: no pulse", function()
        pair()
        _tts_mock.wait_time_defer(true)
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        _tts_mock.wait_time_step()
        local cards = DeckBuild.lists_for("griza").community[1].cards
        link.cb("done", { counter = { seeker = "griza", cards = cards, based_on = 1 } })
        assert.is_false(A._pulse_on)
        A.apply_import(import_of("polinore"))
        assert.is_true(A._pulse_on)
        assert.are.equal("Built counter\nagent is updating...", writes["engineAnalyserIconLabel_Counter_1.text"])
        assert.is_true(A.icon_available("counter", "counter_built"))
        assert.is_true(A.click_icon("counter", 1, "Red"))
        assert.are.equal("built", A.choice_of("counter").kind)
        _tts_mock.wait_time_defer(false)
        -- not paired: nothing asked, nothing pulses
        A.close(true)
        A.reset()
        rawset(_G, "AgentLink", {
            workshop_paired = function()
                return false
            end,
            workshop_ask = function() end,
        })
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        assert.is_false(A._pulse_on)
        -- AMENDED S420 (owner, 2026-12-30): not paired, the greyed slot says what it needs
        assert.are.equal("Built counter\nneeds the agent", writes["engineAnalyserIconLabel_Counter_1.text"])
    end)

    -- AMENDED S417: the wait's driver is the shine's (Wait.frames); an inline Wait leaves none armed
    it("4d. an inline Wait (no real timer) never loops: nothing is left armed", function()
        pair()
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        -- (the inline mock ran the ask at once; no answer yet)
        assert.are.equal(1, link.asks)
        assert.is_true(A._pulse_on)
        assert.is_nil(A._shine_token) -- AMENDED S417 (was A._pulse_armed false)
    end)
end)

describe("S408 5: the badge row", function()
    -- AMENDED S420 (owner, 2026-12-30): an agent paired, its Workshop request not asked (the ready-made lists show)
    local function paired_lists()
        rawset(_G, "AgentLink", {
            paired = function()
                return true
            end,
            workshop_paired = function()
                return false
            end,
        })
    end
    local function shown(g, k)
        return writes["engineAnalyserBadge_Counter_" .. g .. "_" .. k .. ".active"] == "true"
    end
    -- AMENDED S419 (owner, 2026-12-30): the Play style group is a choice of two icons, both shown; the one Hard plays
    -- is ringed (gold), and a counter with no notes shows the greyed Strategist (spec/s419_deck_style_split_spec.lua)
    local function chosen(k)
        return shown("style", k) and writes["engineAnalyserBadge_Counter_style_" .. k .. ".color"] == D.COLOR.gold
    end

    it(
        "5a. declared once per badge with its hover text above it, inside the column, left of 'Counter k of n'",
        function()
            local xml = A.get_xml()
            for _, g in ipairs(A.BADGE_GROUPS) do
                for _, k in ipairs(A.BADGES[g]) do
                    local tag = xml:match('<Panel id="engineAnalyserBadge_Counter_' .. g .. "_" .. k .. '"[^>]*>')
                    assert.is_truthy(tag, g .. k)
                    assert.is_truthy(tag:find('tooltip="' .. A.BADGE_TIP[g .. "_" .. k] .. '"', 1, true), g .. k)
                    assert.is_truthy(tag:find('tooltipPosition="Above"', 1, true))
                end
            end
            assert.are.equal(
                "Hard plays it as: Strategist - plans before the game and keeps notes",
                A.BADGE_TIP.style_strategist
            )
            assert.are.equal("Hard plays it as: Base - plays from the board", A.BADGE_TIP.style_base)
            assert.are.equal("Adapted to your deck by the agent", A.BADGE_TIP.tuned_agent)
            -- the widest row (one badge a group) ends before "Counter k of n"
            local r = A.badge_row()
            local w = 0
            for i, g in ipairs(A.BADGE_GROUPS) do
                -- AMENDED S421 (owner, 2026-12-31): the Workshop row's own words (the Decks screen's "Tuned" group
                -- word is "Recommended" now; the Workshop's stays "Tuned")
                w = w + ((i > 1) and D.BADGE_GROUP_GAP or 0) + D.badge_word_w(g, r.words) + D.BADGE_GAP + r.size
            end
            assert.is_true(r.x + w <= A.COUNTER_OF_X, r.x + w)
            -- the agent badge shows the Strategist art
            assert.is_truthy(
                xml:find(
                    'id="engineAnalyserBadgeImg_Counter_tuned_agent" raycastTarget="false" '
                        .. 'image="engineMenu_badge_strategist"',
                    1,
                    true
                )
            )
            -- the Decks screen's own row is unchanged (its ids, its hover handlers)
            local dx = {}
            D._badges_xml(dx, "Red")
            assert.is_truthy(
                table.concat(dx):find(
                    '<Panel id="engineDecksBadges_Red" active="false" '
                        .. 'onMouseEnter="onDecksLinkHover_Red" onMouseExit="onDecksLinkHoverEnd_Red"',
                    1,
                    true
                )
            )
        end
    )

    it("5b. a Malediction Stats pick: Deck MS, Tuned Male Lab, Hard as the Strategist", function()
        paired_lists() -- AMENDED S420: the play style choice is the paired Workshop's
        A.open("Red")
        A.apply_import(import_of("sigrith"))
        to_counter("thundersteps", "community")
        assert.is_true(shown("deck", "mstats"))
        -- AMENDED S421 (owner, 2026-12-31): no Male Lab badge in the Workshop (its play style is unchanged)
        assert.is_false(shown("tuned", "malelab"))
        assert.is_true(chosen("strategist"))
        assert.is_false(shown("deck", "mgg"))
        assert.is_false(chosen("base"))
        -- AMENDED S420 (owner, 2026-12-30): a Stats list that is the Male Lab pick plays "malelab" (was "mstats")
        assert.are.equal("malelab", A.hard_style())
        -- its top-ranked list (not the pick): Deck malediction.gg, no Tuned, Hard as Base
        assert.is_true(A.click_icon("counter", 3, "Red"))
        assert.is_true(shown("deck", "mgg"))
        assert.is_false(shown("tuned", "malelab"))
        assert.is_true(chosen("base"))
        assert.is_true(shown("style", "strategist_off"))
        assert.is_false(shown("style", "strategist"))
        assert.are.equal("official", A.hard_style())
    end)

    -- AMENDED S409 (owner, 2026-12-29): the top-ranked Male Lab pick plays the Strategist (Male Lab pick), as the Decks
    -- screen does for that pick (was: Base)
    it("5c. a top-ranked Male Lab pick: Tuned Male Lab, Hard as the Strategist (DecksUI.counter_style)", function()
        paired_lists() -- AMENDED S420: the play style choice is the paired Workshop's
        A.open("Red")
        A.apply_import(import_of("thundersteps"))
        to_counter("auric", "ranked")
        assert.is_true(shown("deck", "mgg"))
        -- AMENDED S421 (owner, 2026-12-31): no Male Lab badge in the Workshop (its play style is unchanged)
        assert.is_false(shown("tuned", "malelab"))
        assert.is_true(chosen("strategist"))
        assert.is_false(chosen("base"))
        assert.are.equal("malelab", A.hard_style())
    end)

    -- AMENDED S409 (owner, 2026-12-29): the built counter plays a Strategist (was: Base)
    it(
        "5d. the built counter: the Deck badge of the list it started from, Tuned by the agent, Hard as the Strategist",
        function()
            paired_lists() -- AMENDED S420: the play style choice is the paired Workshop's
            A.open("Red")
            A.apply_import(import_of("sigrith"))
            local cands = A._cands
            local b = A._built_from({ seeker = cands[1].seeker, cards = cands[1].cards, based_on = 1 }, cands)
            assert.are.equal(cands[1].kind, b.based_kind)
            assert.is_true(A.set_built_counter(b, true))
            assert.are.equal("built", A.choice_of("counter").kind)
            assert.is_true(shown("deck", (cands[1].kind == "ranked") and "mgg" or "mstats"))
            assert.is_true(shown("tuned", "agent"))
            assert.is_true(chosen("strategist"))
            assert.is_false(chosen("base"))
            assert.are.equal("Built from " .. cands[1].title, writes["engineAnalyserHint_Counter.text"])
            -- stale: still the agent's badge
            A.apply_import(import_of("polinore"))
            assert.is_true(shown("tuned", "agent"))
            -- before a deck is loaded: no row
            A.close(true)
            A.reset()
            A.open("Red")
            assert.are.equal("false", writes["engineAnalyserBadges_Counter.active"])
        end
    )
end)
