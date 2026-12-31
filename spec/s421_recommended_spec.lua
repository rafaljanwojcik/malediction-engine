-- S421 (owner's decisions, 2026-12-31): we RECOMMEND a deck, we did not pick it (A); the Deck Workshop shows the
-- list that scores best against your deck, not the generally recommended one (B).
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

local writes, calls
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = rawget(tbl, key) })
    rawset(tbl, key, fn)
end

local function record()
    writes = {}
    -- (a repaint writes only what changed: forget what was painted, so every attribute read here was written now)
    DecksUI._forget()
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

local function import_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return { seeker_name = DECK_LISTS[key].seeker, seeker_key = key, cards = DeckBuild.copy_cards(cards), faces = {} }
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    calls = { bot = {}, starts = 0, chat = {}, styles = {} }
    stub(_G, "printToAll", function(msg)
        calls.chat[#calls.chat + 1] = tostring(msg)
    end)
    stub(_G, "Lesson", nil)
    stub(_G, "Tutorial", nil)
    A._deck_changed = function()
        s416_deck_changed()
        A.analyse(nil)
    end
    AL.reset()
    AL._parked = {}
    record()
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    D.reset()
    A.close(true)
    A.reset()
    P.last = nil
    record()
end)

after_each(function()
    A._deck_changed = s416_deck_changed
    A.close(true)
    A.reset()
    D.reset()
    AL.close_panel()
    AL.reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    _tts_mock.restore()
end)

local function unpaired_with(key)
    A.open("Red")
    record()
    A._deck_changed = s416_deck_changed
    assert.is_true(A.apply_import(import_of(key), nil, "Red"))
    assert.is_true(A.analyse(nil))
    return A
end

---The ready-made slot (2 Malediction Stats, 3 malediction.gg) whose list the scorer puts first for the counter's
---Seeker, as the spec reads it from A._cands (not from the code under test).
local function best_slot()
    local s = A.sides.counter
    for _, c in ipairs(A._cands or {}) do
        if c.seeker == s.seeker and (c.kind == "community" or c.kind == "ranked") then
            local v = A._counter_view(s, c.kind)
            if v and v.name == c.name then
                return (c.kind == "community") and 2 or 3, c.kind
            end
        end
    end
    return nil
end

describe("S421 A: we recommend a deck, we did not pick it", function()
    before_each(function()
        stub(Setup, "confirm_decks", function()
            return true
        end)
        stub(_G, "AgentLink", {
            on_hard_style_ready = function()
                return true
            end,
        })
    end)

    it("A1. the deck icon: Recommended, then where the list started; the greyed duplicate as before", function()
        assert.are.equal("Recommended", D.ICONS.malelab.line1)
        assert.are.same({ mstats = "Malediction Stats list", ranked = "top-ranked list" }, D.MALELAB_LINE2)
        assert.are.equal("same as Stats list", D.ICONS.malelab.same_line2)
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.are.equal("Recommended\ntop-ranked list", writes["engineDecksIconLabel_Red_3.text"])
        assert.are.equal("Recommended\nsame as Stats list", writes["engineDecksIconLabel_Blue_3.text"])
        D.reset()
        record()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        D.open({ red = "sigrith", blue = "vorendal" })
        assert.are.equal("Recommended\ntop-ranked list", writes["engineDecksIconLabel_Blue_3.text"])
    end)

    it("A2. the badge group word Recommended; the widest Hard row still fits the half; the hover text stays", function()
        assert.are.equal("Recommended", D.BADGE_WORD.tuned)
        assert.are.equal("Recommended by Male Lab", D.BADGE_TIP.tuned_malelab)
        local xml = D.get_xml()
        local word = xml:match('<Text id="engineDecksBadgeWord_Red_tuned"[^>]*>')
        assert.are.equal(tostring(D.badge_word_w("tuned")), word:match('width="(%d+)"'))
        -- every group with all its badges, the widest a row could be
        local w = 0
        for i, g in ipairs(D.BADGE_GROUPS) do
            w = w
                + ((i > 1) and D.BADGE_GROUP_GAP or 0)
                + D.badge_word_w(g)
                + #D.BADGES[g] * (D.BADGE_GAP + D.BADGE_SIZE)
        end
        assert.is_true(w <= D.HALF_W, w)
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        D.open({ red = "sigrith", blue = "vorendal" })
        local x = tonumber(writes["engineDecksBadge_Blue_tuned_malelab.offsetXY"]:match("^(%-?%d+)"))
        assert.is_true(x >= 0 and x + D.BADGE_SIZE <= D.HALF_W)
    end)

    it("A3. no player-facing line says Male Lab pick", function()
        for key, icon in pairs(D.ICONS) do
            for _, f in ipairs({ "line1", "line2", "off_line2", "same_line2", "label" }) do
                assert.is_nil(tostring(icon[f] or ""):find("Male Lab pick", 1, true), key .. "." .. f)
            end
        end
        for k, t in pairs(D.BADGE_TIP) do
            assert.is_nil(t:find("pick", 1, true), k)
        end
        for k, t in pairs(A.BADGE_TIP) do
            assert.is_nil(t:find("pick", 1, true), k)
        end
        assert.is_nil(A.LINE2_MALELAB)
        assert.is_nil(D.get_xml():find("Male Lab pick", 1, true))
        assert.is_nil(A.get_xml():find("Male Lab pick", 1, true))
    end)
end)

describe("S421 B: the Workshop shows the list that scores best against your deck", function()
    it("B1. the ready-made slots keep their own icons and names; no recommended badge under them", function()
        for _, key in ipairs({ "sigrith", "thundersteps", "polinore" }) do
            A.close(true)
            A.reset()
            record()
            unpaired_with(key)
            assert.are.equal("Malediction Stats", writes["engineAnalyserIconLabel_Counter_2.text"]:match("^[^\n]*"))
            assert.are.equal("malediction.gg", writes["engineAnalyserIconLabel_Counter_3.text"]:match("^[^\n]*"))
            for _, img in ipairs({
                writes["engineAnalyserIconImg_Counter_2.image"],
                writes["engineAnalyserIconImg_Counter_3.image"],
            }) do
                assert.is_nil(tostring(img):find("malelab", 1, true), key)
            end
            assert.are_not.equal("true", writes["engineAnalyserBadge_Counter_tuned_malelab.active"], key)
            assert.is_nil(A.BADGES.tuned[1] == "malelab" and true or nil)
        end
    end)

    it("B2. the best-scoring slot says best vs your deck; the other its normal line", function()
        unpaired_with("sigrith")
        local n = best_slot()
        assert.is_truthy(n)
        assert.are.equal("best vs your deck", A.LINE2_BEST)
        assert.is_true(#A.LINE2_BEST * 0.5 * 12 <= A.ICON_STEP)
        local text = writes["engineAnalyserIconLabel_Counter_" .. n .. ".text"]
        assert.are.equal("best vs your deck", text:match("\n(.*)$"))
        local other = (n == 2) and 3 or 2
        assert.are_not.equal(
            "best vs your deck",
            writes["engineAnalyserIconLabel_Counter_" .. other .. ".text"]:match("\n(.*)$")
        )
    end)

    it("B3. unpaired, the column opens on the best-scoring list", function()
        for _, key in ipairs({ "sigrith", "thundersteps", "griza" }) do
            A.close(true)
            A.reset()
            record()
            unpaired_with(key)
            local _, kind = best_slot()
            assert.are.equal(kind, A.sides.counter.choice, key)
        end
    end)

    it("B4. the play style rules are unchanged: the recommended list still plays malelab", function()
        unpaired_with("sigrith")
        local s = A.sides.counter
        for _, kind in ipairs({ "community", "ranked" }) do
            if A._counter_view(s, kind) then
                local pick = A._is_pick(s, kind)
                s.choice = kind
                local c = A.counter_for_play()
                assert.are.equal(pick, c.pick, kind)
                local want = pick and "malelab" or ((kind == "community") and "mstats" or "official")
                assert.are.equal(want, D.counter_style(c), kind)
            end
        end
    end)
end)
