-- S417 (owner, 2026-12-30): the Deck Workshop's waiting parts SHINE instead of pulsing (lua/analyser_ui.lua).
-- "It should go all the way from left to all the way from right of each element its added to"; the two icons "only
-- shine". While the agent works, a soft light band (the engineShine picture) crosses each waiting element from fully
-- left of it to fully right of it, then pauses, and repeats; every band on one clock.
--   D. Declared: one clip container (a VerticalScrollView with no bar) over each element, holding the band; hidden.
--   T. The band's travel and strength over one period, from a fake Wait.frames and Time.time this spec drives.
--   W. Which elements shine for which awaited thing.
--   S. Start and every stop path leave nothing scheduled; a double start runs one driver.
--   N. No size writes to the two icons and no colour fades any more; the constant colours.
--   E. The asset's address empty (or Wait.frames / Time missing): nothing shines, nothing errors.
--   O. With more than one player seated, a step every SHINE_ONLINE_FRAMES frames.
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

local URL = "https://example.invalid/shine.png"
local writes, log
local saved = {}
local link
local fw

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = rawget(tbl, key) })
    rawset(tbl, key, fn)
end

local function record()
    writes, log = {}, {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
        log[#log + 1] = { id = id, attr = attr, value = value }
    end)
end

---A Wait whose frames this spec runs (tick), its time inline (the ask goes at once).
local function fake_wait(no_stop)
    fw = { q = {}, next = 0, stops = 0, asked = {} }
    local W = {
        time = function(fn)
            if fn then
                fn()
            end
        end,
        condition = function(fn)
            if fn then
                fn()
            end
        end,
        frames = function(fn, n)
            fw.next = fw.next + 1
            fw.q[#fw.q + 1] = { id = fw.next, fn = fn, n = n or 1 }
            fw.asked[#fw.asked + 1] = n or 1
            return fw.next
        end,
    }
    if not no_stop then
        W.stop = function(id)
            fw.stops = fw.stops + 1
            local keep = {}
            for _, e in ipairs(fw.q) do
                if e.id ~= id then
                    keep[#keep + 1] = e
                end
            end
            fw.q = keep
        end
    end
    stub(_G, "Wait", W)
end

---One frame: the clock moves `dt` seconds and the frame callbacks due run (one registered now waits for the next).
local function tick(dt)
    _G.Time.time = _G.Time.time + (dt or (1 / 60))
    local due = fw.q
    fw.q = {}
    for _, e in ipairs(due) do
        e.fn()
    end
end

---The clock set to `t` and one frame run.
local function tick_at(t)
    _G.Time.time = t
    local due = fw.q
    fw.q = {}
    for _, e in ipairs(due) do
        e.fn()
    end
end

local function cards_of(key)
    local lists = DeckBuild.lists_for(key)
    local cards = lists.community[1] and lists.community[1].cards or lists.official.cards
    return DeckBuild.copy_cards(cards)
end

local function import_of(key)
    return { seeker_name = DECK_LISTS[key].seeker, seeker_key = key, cards = cards_of(key), unknown = {}, faces = {} }
end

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

local function answer()
    local cand = link.req.candidates[1]
    link.cb("done", {
        analysis = { well = { "Fast." }, open = { "Slow." }, comment = "A list." },
        counter = { seeker = cand.seeker, cards = DeckBuild.copy_cards(cand.cards), based_on = 1, why = { "w" } },
    })
end

---The spots by key.
local function spots()
    local out = {}
    for _, s in ipairs(A.shine_spots()) do
        out[s.key] = s
    end
    return out
end

---A spot's container shown (its last write)?
local function shown(key)
    return writes[spots()[key].id .. ".active"] == "true"
end

local function x_of(key)
    local v = writes[spots()[key].band .. ".offsetXY"]
    return v and tonumber(v:match("^(%-?%d+) ")) or nil
end

local function alpha_of(key)
    local v = writes[spots()[key].band .. ".color"]
    return v and tonumber(v:match("^#FFFFFF(%x%x)$"), 16) or nil
end

local ALL = { "Built", "Agent", "Building", "SwapWait_1_1", "SwapWait_1_2", "SwapWait_2_1", "SwapWait_2_2" }

---The Workshop open with a deck, the analysis pressed, the agent asked (Time at 100).
local function asking()
    stub_link(true)
    A.open("Red")
    assert.is_true(A.apply_import(import_of("sigrith"), nil, "Red"))
    assert.is_true(A.analyse("Red"))
    assert.are.equal(1, link.asks)
    assert.is_true(A.building())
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
    stub(Setup, "SHINE_URL", URL)
    stub(_G, "Time", { time = 100 })
    fake_wait()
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

-- =========================================================================
-- D. Declared
-- =========================================================================

describe("S417 D: the clip containers, declared", function()
    local function tag(xml, el, id)
        local t = xml:match("<" .. el .. ' id="' .. id .. '"[^>]*>')
        assert.is_truthy(t, id)
        return t
    end
    local function num(t, attr)
        return tonumber(t:match(" " .. attr .. '="(%-?%d+)"'))
    end

    it("D1. one hidden container a spot, its rectangle the element's, the band inside it, fully left", function()
        local xml = A.get_xml()
        assert.is_nil(xml:find("[\128-\255]"))
        assert.is_nil(xml:find("--", 1, true))
        local sp = spots()
        for _, k in ipairs(ALL) do
            assert.is_table(sp[k], k)
        end
        local wr = A.wall_rect("counter")
        local want = {
            Built = { A.ICON_RING, A.ICON_RING },
            Agent = { A.FIND_RING, A.FIND_RING },
            Building = { wr.w, wr.y + wr.h - A.BADGE_Y },
        }
        for k = 1, A.SWAP_WAIT_ROWS do
            for j = 1, 2 do
                want["SwapWait_" .. k .. "_" .. j] = { A.SWAP_TILE_W, A.SWAP_ROW_H - 2 }
            end
        end
        for key, wh in pairs(want) do
            local s = sp[key]
            assert.are.same(wh, { s.w, s.h }, key)
            local c = tag(xml, "VerticalScrollView", s.id)
            assert.is_truthy(c:find('active="false"', 1, true), key)
            assert.is_truthy(c:find('noScrollbars="true"', 1, true), key)
            assert.is_truthy(c:find('raycastTarget="false"', 1, true), key)
            -- (live 2026-12-30: a scroll view shows less than its height, so the clip is SHINE_CLIP_PAD taller than
            -- its element, anchored at the top; the band keeps the element's height)
            assert.are.same({ wh[1], wh[2] + A.SHINE_CLIP_PAD }, { num(c, "width"), num(c, "height") }, key)
            assert.is_truthy(c:find('rectAlignment="UpperLeft"', 1, true), key)
            assert.is_true(A.SHINE_CLIP_PAD >= 20)
            local b = tag(xml, "Image", s.band)
            assert.is_truthy(b:find('image="' .. A.SHINE_IMAGE .. '"', 1, true), key)
            assert.is_truthy(b:find('raycastTarget="false"', 1, true), key)
            assert.are.same({ s.bw, s.h }, { num(b, "width"), num(b, "height") }, key)
            assert.are.equal(-s.bw, tonumber(b:match('offsetXY="(%-?%d+) 0"')), key)
            -- the band follows its container, inside a transparent panel of the container's size
            local at = xml:find('id="' .. s.id .. '"', 1, true)
            local band_at = xml:find('id="' .. s.band .. '"', 1, true)
            local close = xml:find("</VerticalScrollView>", at, true)
            assert.is_true(at < band_at and band_at < close, key)
            -- the band: a fraction of the element's width, never under the minimum
            assert.are.equal(math.max(A.SHINE_BAND_MIN, math.floor(s.w * A.SHINE_BAND_FRAC + 0.5)), s.bw, key)
        end
    end)

    it("D2. each container sits in its element, under what takes a click", function()
        local xml = A.get_xml()
        local sp = spots()
        local function pos(id)
            return assert(xml:find('id="' .. id .. '"', 1, true), id)
        end
        -- the Built counter: inside its ring, over the picture and glyph, under the ring's click button
        local ring = pos("engineAnalyserIconRing_Counter_1")
        local glyph = pos("engineAnalyserIconGlyph_Counter_1")
        local built = pos(sp.Built.id)
        local button = pos("engineAnalyserIcon_Counter_1")
        assert.is_true(ring < glyph and glyph < built and built < button)
        assert.is_nil(xml:sub(ring, built):find("</Panel>", 1, true), "still inside the ring")
        -- the agent: inside its FINDINGS slot, over its picture or glyph, under its press buttons
        local slot = pos("engineAnalyserFind_" .. #A.FIND_SLOTS)
        local agent = pos(sp.Agent.id)
        local tip = pos("engineAnalyserFindTip_" .. #A.FIND_SLOTS .. "_reading")
        assert.is_true(slot < agent and agent < tip)
        assert.is_nil(xml:sub(slot, agent):find("</Panel>", 1, true), "still inside the slot")
        -- the building panel: inside it, under its text
        local bp = pos("engineAnalyserBuilding")
        local bshine = pos(sp.Building.id)
        local btext = pos("engineAnalyserBuildingText")
        assert.is_true(bp < bshine and bshine < btext)
        -- each placeholder tile: its container is its child
        for k = 1, A.SWAP_WAIT_ROWS do
            for j = 1, 2 do
                local id = "engineAnalyserSwapWait_" .. k .. "_" .. j
                assert.is_truthy(
                    xml:find(
                        '<Panel id="'
                            .. id
                            .. '"[^>]-[^/]>%s*<VerticalScrollView id="'
                            .. sp["SwapWait_" .. k .. "_" .. j].id
                            .. '"'
                    ),
                    id
                )
            end
        end
    end)
end)

-- =========================================================================
-- T. The travel
-- =========================================================================

describe("S417 T: the band crosses each element, fully left to fully right, on one clock", function()
    it("T1. the pass, the pause and the next pass", function()
        asking()
        local sp = spots()
        local t0 = Time.time
        for _, k in ipairs(ALL) do
            assert.is_true(shown(k), k)
            -- (a container shown at the band's start: fully left of the element, unseen)
            assert.are.equal(-sp[k].bw, x_of(k), k)
            assert.are.equal(0, alpha_of(k), k)
        end
        -- one frame a sixtieth of a second over the period: every x inside [-bw, w], strength a soft bump
        local seen = {}
        for _, k in ipairs(ALL) do
            -- (from the start's place)
            seen[k] = { min = x_of(k), max = x_of(k), amax = 0 }
        end
        local frames = math.floor(A.SHINE_PERIOD_S * 60)
        for _ = 1, frames do
            tick()
            local u = (Time.time - t0) % A.SHINE_PERIOD_S / A.SHINE_PASS_S
            for _, k in ipairs(ALL) do
                local x, a = x_of(k), alpha_of(k)
                local s = sp[k]
                local v = seen[k]
                v.min, v.max, v.amax = math.min(v.min, x), math.max(v.max, x), math.max(v.amax, a)
                assert.is_true(x >= -s.bw and x <= s.w, k .. " " .. x)
                if u < 1 then
                    -- one clock: every band at the same point of its own pass
                    assert.are.equal(math.floor(-s.bw + u * (s.w + s.bw) + 0.5), x, k)
                    assert.are.equal(math.floor(A.SHINE_PEAK * math.sin(math.pi * u) + 0.5), a, k)
                else
                    assert.are.equal(0, a, k .. " unseen in the pause")
                end
            end
        end
        for _, k in ipairs(ALL) do
            local s = sp[k]
            assert.are.equal(-s.bw, seen[k].min, k)
            assert.is_true(seen[k].max >= s.w - math.ceil((s.w + s.bw) / (A.SHINE_PASS_S * 60)) - 1, k)
            assert.are.equal(A.SHINE_PEAK, seen[k].amax, k)
        end
        -- exactly at the middle of a pass; at its very end; the next period starts fully left again
        tick_at(t0 + A.SHINE_PERIOD_S + A.SHINE_PASS_S / 2)
        local s = sp.Building
        assert.are.equal(math.floor((s.w - s.bw) / 2 + 0.5), x_of("Building"))
        assert.are.equal(A.SHINE_PEAK, alpha_of("Building"))
        tick_at(t0 + 2 * A.SHINE_PERIOD_S + A.SHINE_PASS_S * 0.9999)
        assert.is_true(x_of("SwapWait_1_1") >= sp.SwapWait_1_1.w - 1)
        tick_at(t0 + 3 * A.SHINE_PERIOD_S)
        assert.are.equal(-sp.Agent.bw, x_of("Agent"))
    end)

    it("T2. a frame writes each shown band's place and strength once, and nothing that did not change", function()
        asking()
        tick()
        record()
        tick()
        local n = {}
        for _, w in ipairs(log) do
            n[w.id .. "." .. w.attr] = (n[w.id .. "." .. w.attr] or 0) + 1
        end
        -- (a small element's band may not move a whole pixel in a frame: then its place is not sent)
        local b = spots().Building.band
        assert.are.equal(1, n[b .. ".offsetXY"])
        assert.are.equal(1, n[b .. ".color"])
        local bands = {}
        for _, s in ipairs(A.shine_spots()) do
            bands[s.band .. ".offsetXY"] = true
            bands[s.band .. ".color"] = true
        end
        for key, c in pairs(n) do
            assert.is_true(bands[key], key .. ": only the bands' place and strength")
            assert.are.equal(1, c, key)
        end
        -- in the pause nothing moves: nothing is written (the asking started at Time 100)
        tick_at(100 + 2 * A.SHINE_PERIOD_S + A.SHINE_PASS_S + 0.1)
        record()
        tick(0.05)
        assert.are.equal(0, #log)
    end)
end)

-- =========================================================================
-- W. What shines
-- =========================================================================

describe("S417 W: which elements shine for which awaited thing", function()
    it("W1. the counter awaited: the building panel too; a ready-made list picked: all but it", function()
        asking()
        assert.is_true(A.counter_pending())
        tick()
        for _, k in ipairs(ALL) do
            assert.is_true(shown(k), k)
        end
        -- the player picks a ready-made list while the agent works: the building panel goes, the rest shine on
        assert.is_true(A.click_icon("counter", 2, "Red"))
        assert.is_false(A.counter_pending())
        assert.is_true(A.building())
        tick()
        assert.is_false(shown("Building"))
        for _, k in ipairs(ALL) do
            if k ~= "Building" then
                assert.is_true(shown(k), k)
            end
        end
        -- back to the Built counter: it shines again
        assert.is_true(A.click_icon("counter", 1, "Red"))
        tick()
        assert.is_true(shown("Building"))
    end)

    it("W2. a counter shown while the agent updates it: no building panel; the icons and placeholders shine", function()
        asking()
        answer()
        tick()
        -- the same deck asked again (Analyse is refused while analysed: a new deck, then analysed)
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        assert.is_true(A.analyse("Red"))
        assert.is_true(A.building())
        assert.is_false(A.counter_pending())
        tick()
        assert.is_false(shown("Building"))
        assert.is_true(shown("Built"))
        assert.is_true(shown("Agent"))
        assert.is_true(shown("SwapWait_1_1"))
    end)
end)

-- =========================================================================
-- S. Start and stop
-- =========================================================================

describe("S417 S: started with the wait, stopped at each of its ends, one driver", function()
    local function stopped(what)
        assert.is_false(A._pulse_on, what)
        assert.are.equal(0, #fw.q, what .. ": nothing scheduled")
        for _, k in ipairs(ALL) do
            assert.is_false(shown(k), what .. " " .. k)
        end
        record()
        tick()
        tick()
        assert.are.equal(0, #log, what .. ": a frame later nothing is written")
        assert.are.equal(0, #fw.q, what)
    end
    local function fresh()
        A.close(true)
        A.reset()
        fake_wait()
        record()
        asking()
        assert.are.equal(1, #fw.q)
        tick()
        assert.are.equal(1, #fw.q)
    end

    it("S1. the answer, a refusal, a failure, a change of deck, the close, the reset", function()
        fresh()
        answer()
        stopped("done")
        fresh()
        link.cb("refused", { why = { "no" } })
        stopped("refused")
        fresh()
        link.cb("failed", { reason = "timeout" })
        stopped("failed")
        fresh()
        assert.is_true(A.apply_import(import_of("auric"), nil, "Red"))
        assert.are.equal("stale", A.analysis_state())
        stopped("stale")
        fresh()
        A.close(true)
        stopped("close")
        fresh()
        A.reset()
        assert.are.equal(0, #fw.q, "reset")
    end)

    it("S2. a double start runs one driver; a restart after a stop runs one too", function()
        asking()
        A._pulse_start()
        A._shine_start()
        assert.are.equal(1, #fw.q)
        tick()
        assert.are.equal(1, #fw.q)
        A.close(true)
        A.open("Red")
        -- (reopened while the deck is analysed and unanswered: asked again)
        assert.is_true(A._pulse_on)
        assert.are.equal(1, #fw.q)
        tick()
        tick()
        assert.are.equal(1, #fw.q)
    end)

    it("S3. no Wait.stop: the frame left over runs, paints nothing and schedules nothing", function()
        fake_wait(true)
        asking()
        tick()
        answer()
        assert.are.equal(1, #fw.q, "(left over, no way to stop it)")
        record()
        tick()
        assert.are.equal(0, #log)
        assert.are.equal(0, #fw.q)
        -- and a stale frame from an older wait never doubles a new driver
        A.close(true)
        A.reset()
        asking()
        tick()
        A.close(true)
        assert.are.equal(1, #fw.q, "(the stopped driver's frame, left over)")
        A.open("Red")
        assert.is_true(A._pulse_on)
        assert.are.equal(2, #fw.q, "(the left-over frame and the new driver's)")
        tick()
        assert.are.equal(1, #fw.q)
        tick()
        assert.are.equal(1, #fw.q)
    end)

    it("S4. the agent's work ending without a stop call: the next frame stops the shine", function()
        asking()
        tick()
        A._ask.closed = true
        tick()
        assert.is_false(A._pulse_on)
        assert.are.equal(0, #fw.q)
        assert.is_false(shown("Built"))
    end)
end)

-- =========================================================================
-- N. No size pulse, no fades
-- =========================================================================

describe("S417 N: the icons only shine; the placeholders keep their colour", function()
    it(
        "N1. over a whole period: no size write to the two icons, no colour write to the building panel or tiles",
        function()
            asking()
            record()
            for _ = 1, math.floor(A.SHINE_PERIOD_S * 60) + 5 do
                tick()
            end
            local n = #A.FIND_SLOTS
            local banned = {
                ["engineAnalyserIconImg_Counter_1"] = true,
                ["engineAnalyserIconGlyph_Counter_1"] = true,
                ["engineAnalyserFindImg_" .. n] = true,
                ["engineAnalyserFindGlyph_" .. n] = true,
                ["engineAnalyserBuilding"] = true,
            }
            for k = 1, A.SWAP_WAIT_ROWS do
                for j = 1, 2 do
                    banned["engineAnalyserSwapWait_" .. k .. "_" .. j] = true
                end
            end
            for _, w in ipairs(log) do
                assert.is_nil(banned[w.id], w.id .. "." .. w.attr)
            end
            assert.is_nil(A.PULSE)
            assert.is_nil(A.PULSE_S)
            assert.is_nil(A._paint_pulse)
            assert.is_nil(A.BUILDING_FADE)
            assert.is_nil(A.WAIT_TILE_FADE)
        end
    )

    it("N2. the placeholders' and the panel's colours are the constants (the first step's of before)", function()
        local xml = A.get_xml()
        assert.are.equal("#8A848618", A.WAIT_TILE_COLOR)
        assert.are.equal("#2A242699", A.BUILDING_COLOR)
        for k = 1, A.SWAP_WAIT_ROWS do
            for j = 1, 2 do
                local t = xml:match('<Panel id="engineAnalyserSwapWait_' .. k .. "_" .. j .. '"[^>]*>')
                assert.is_truthy(t:find('color="' .. A.WAIT_TILE_COLOR .. '"', 1, true))
            end
        end
        asking()
        assert.are.equal(A.BUILDING_COLOR, writes["engineAnalyserBuilding.color"])
        -- the icons at their resting size while they shine
        tick()
        local win = D.ICON_WIN[A.PREFIX]
        assert.are.equal(tostring(win), writes["engineAnalyserIconImg_Counter_1.width"])
    end)
end)

-- =========================================================================
-- E. No asset, no clock
-- =========================================================================

describe("S417 E: nothing to shine with", function()
    local function nothing(what)
        assert.is_true(A._pulse_on, what)
        assert.are.equal(0, #fw.q, what)
        for _, k in ipairs(ALL) do
            assert.is_false(shown(k), what .. " " .. k)
        end
        -- the waiting parts are still there, still and grey
        assert.are.equal("true", writes["engineAnalyserSwapsWait.active"], what)
        assert.are.equal("true", writes["engineAnalyserBuilding.active"], what)
    end

    it("E1. the address empty: no asset registered, no container shown, no frame asked", function()
        rawset(Setup, "SHINE_URL", "")
        assert.is_false(A.shine_ready())
        for _, a in ipairs(Setup.faction_assets()) do
            assert.are_not.equal(A.SHINE_IMAGE, a.name)
        end
        -- (the declared bands do not name a picture that is not registered)
        assert.is_nil(A.get_xml():find(A.SHINE_IMAGE, 1, true))
        asking()
        nothing("empty")
    end)

    it("E2. the address set: the asset registered under its name, with it", function()
        local hit = nil
        for _, a in ipairs(Setup.faction_assets()) do
            if a.name == A.SHINE_IMAGE then
                hit = a
            end
        end
        assert.are.equal(URL, hit and hit.url)
        assert.is_true(A.shine_ready())
        rawset(Setup, "SHINE_URL", "1234/ABCD/")
        for _, a in ipairs(Setup.faction_assets()) do
            if a.name == A.SHINE_IMAGE then
                hit = a
            end
        end
        assert.are.equal("https://steamusercontent-a.akamaihd.net/ugc/1234/ABCD/", hit.url)
    end)

    it("E3. no Wait.frames, no Time, or an inline Wait.frames: nothing shines, nothing errors", function()
        rawset(Wait, "frames", nil)
        asking()
        nothing("no frames")
        A.close(true)
        A.reset()
        fake_wait()
        rawset(_G, "Time", nil)
        asking()
        nothing("no Time")
        A.close(true)
        A.reset()
        fake_wait()
        rawset(_G, "Time", { time = 5 })
        rawset(Wait, "frames", function(fn)
            fn()
        end)
        asking()
        nothing("inline")
    end)
end)

-- =========================================================================
-- O. Online
-- =========================================================================

describe("S417 O: online, a step every few frames", function()
    it("O1. two players seated: every SHINE_ONLINE_FRAMES frames; one: every frame", function()
        asking()
        assert.are.equal(1, fw.asked[#fw.asked])
        A.close(true)
        A.reset()
        fake_wait()
        stub(Player, "getPlayers", function()
            return { { color = "Red" }, { color = "Blue" } }
        end)
        asking()
        assert.is_true(A.SHINE_ONLINE_FRAMES > 1)
        assert.are.equal(A.SHINE_ONLINE_FRAMES, fw.asked[#fw.asked])
        tick()
        assert.are.equal(A.SHINE_ONLINE_FRAMES, fw.asked[#fw.asked])
    end)
end)
