-- AnalyserUI: the Deck Workshop screen (S353, stage S4 of the Decks screen build; owner's design of 2026-12-27; S395:
-- the builder, the analysis and the counter made real).
--
-- (S383, owner 2026-12-28: players see this screen as the "Deck Workshop"; the code keeps its Analyser names.)
-- Flow: the main menu's "Deck Workshop" card (lua/ui.lua onLandingAnalyser) -> the connector pairing panel
-- (AgentLink.open_panel("analysis"); paired, AgentLink opens this screen and starts no game; already paired this
-- session, the panel is skipped) -> this screen. BACK returns to the main menu. The Workshop is for solo play
-- against the bot (Normal) or the agent (Hard), not for online play.
--
-- One panel, three columns in the Decks screen's look:
-- * YOUR DECK: two ways side by side (A.set_mode). "Import by link": the malediction.gg link row, its status line,
--   the count line, the wall of the deck in use and "Edit this deck". "Build here" (S395): a Seeker row that picks
--   the builder's pool, the builder's status line, a row of small card tiles per rank (basic / elite / unique) with
--   ONE "+" outline tile after the row's last card, and USE THIS DECK. A "+" opens that rank's pool in the middle
--   column; a click on a pool card adds a copy, a click on a tile takes one out (WorkshopBuild's rules).
-- * ANALYSIS: the deck in use read by WorkshopAnalysis.analyse (cards by type, the echo curve, its ready lines, what
--   it does well, where it is open), the agent's own comment and suggested changes (A.set_agent_analysis, painted
--   once the link stage calls it), Apply changes, Play vs Normal and Play vs Hard (agent) (WorkshopPlay.start).
--   In build mode the column shows the pool instead.
-- * COUNTER DECK: the candidate WorkshopCounter.pick chose for the deck in use (its Seeker, list, source line and
--   why), three icons (Built counter: the agent's, A.set_built_counter, under the header TUNED TO YOUR DECK; the
--   candidate Seeker's Malediction Stats and malediction.gg top-ranked lists, by their source, under READY-MADE
--   LISTS; the Built counter pulses while the agent is building, A._pulse_start), "Build another counter" (the next
--   candidate) and its wall.
-- S400: the agent link (AgentLink.workshop_*): on opening with a deck in use and on every change of the deck in use
-- (A.version: an import, USE THIS DECK, Apply changes; never a builder click) the old request is cancelled and the
-- agent is asked again, A.ASK_DELAY_S later (A._link_ask); its states paint the agent's line, its "done" answer the
-- agent's analysis and the Built counter; closing cancels it. Not paired: the line says so and nothing is sent. The
-- two Play buttons start the test game (lua/workshop_play.lua), which closes this screen.
-- Before a deck is in use each column shows one line saying so, and the icons and buttons are inert. A wall or pool
-- card lifts on hover and shows full size on a click (a pool card: on its magnifier, as a click adds a copy;
-- DecksUI.zoom_step, with arrows to step through its wall or pool page).
--
-- The walls, icons, enlarged card and the custom import check are DecksUI's (lua/decks_ui.lua "Shared parts"),
-- drawn here under the id prefix "engineAnalyser". Never setXml or setCustomAssets at runtime: the panel is declared
-- by AnalyserUI.get_xml (installed by main.lua's onLoad) and every change is an attribute write. A menu-time screen:
-- no colour gate (as the landing menu's cards) -- except that a custom deck is private to the player who loaded or
-- built it, exactly as on the Decks screen (session owner, S353 fix round): online its wall, its link row, its
-- builder rows and the analysis are shown to that colour only (the others see a cover), a refusal's reason goes to
-- that colour's chat, and only that colour may change your deck's column while it holds the custom deck. Every
-- function is a field of this one table (the built script shares one budget of top-level locals). ASCII only in the
-- XML; no double hyphen inside an XML comment.

AnalyserUI = {}

do
    local A = AnalyserUI

    A.PANEL_ID = "engineAnalyserPanel"
    A.PREFIX = "engineAnalyser"
    A.CAPS = { mine = "Mine", counter = "Counter" }
    ---The Seekers in the seeker menu's order: lua/setup.lua's SEEKER_LIST, read through Setup.seeker_keys() when
    ---Setup offers it (s353 checks the two agree either way).
    A.SEEKERS = (rawget(_G, "Setup") and Setup.seeker_keys and Setup.seeker_keys())
        or {
            "sigrith",
            "auric",
            "thundersteps",
            "ingor",
            "nartak",
            "vorendal",
            "morrida",
            "polinore",
            "londriel",
            "jonru",
            "griza",
            "liena",
        }
    ---The counter column's three icons (DecksUI.ICONS keys). (S391: your column has none: only your own deck. S395:
    ---Top ranked replaces Official: a counter deck is a Malediction Stats or a top-ranked list, or the agent's.
    ---Owner, 2026-12-29: the top-ranked list's icon shows its source, the malediction.gg mark: "counter_mgg", the
    ---Workshop's own definition; a list icon's second line names the Seeker's Male Lab pick, A._list_line2.)
    A.ICONS = {
        counter = { "counter_built", "mstats", "counter_mgg" },
    }
    ---An icon key -> the counter column's choice it picks.
    A.ICON_CHOICE = { counter_built = "built", mstats = "community", counter_mgg = "ranked" }
    ---(owner, 2026-12-29) the header words over the icons: slot 1 is tuned to your deck, slots 2 and 3 are not.
    A.HEAD_TUNED, A.HEAD_LISTS = "TUNED TO YOUR DECK", "READY-MADE LISTS"
    ---(owner, 2026-12-29) a list icon's second line: the Seeker's Male Lab pick, else a ready-made list.
    A.LINE2_MALELAB, A.LINE2_LIST = "Male Lab pick", "ready-made list"
    ---(owner, 2026-12-29) the Built counter's second lines: stale (made for your previous list), and while the agent
    ---is building (none yet / one shown).
    A.LINE2_STALE = "for your previous list"
    A.LINE2_BUILDING, A.LINE2_UPDATING = "agent is building...", "agent is updating..."
    ---(owner, 2026-12-29) the counter column's title line (the hint's place) holds A.HINT_MAX characters (370 px at
    ---12 px, about 6.4 px a character): a longer title is cut.
    A.HINT_MAX = 58
    ---(owner, 2026-12-29) the Built counter's pulse while a request to the agent is open: its picture's size, step by
    ---step (A.PULSE), one step every A.PULSE_S seconds.
    A.PULSE = { 1, 1.06, 1.12, 1.06 }
    A.PULSE_S = 0.35
    ---The counter icons' ring, picture window and glyph size (A._side_xml; DecksUI.ICON_WIN.engineAnalyser).
    A.ICON_RING, A.ICON_FONT = 52, 19
    ---S391: your column's two ways to a deck, side by side (A.set_mode): the link import and the builder.
    A.MODES = { "link", "build" }
    A.MODE_TEXT = { link = "Import by link", build = "Build here" }
    A.TYPES = {
        { key = "unit", label = "Units" },
        { key = "attachment", label = "Items" },
        { key = "channel", label = "Channel" },
        { key = "swift", label = "Swift" },
    }
    ---Echo curve buckets: 0, 1, 2, 3, 4, 5 and 6+ (an X cost reads 0, as DeckBuild.entries sorts it).
    A.CURVE = 7
    ---S395: the buttons (engineAnalyserAction_n, A.action(n)): the two test games and Apply changes in the analysis
    ---column, Build another counter in the counter column.
    A.ACTIONS = { "Play vs Normal", "Play vs Hard (agent)", "Apply changes", "Build another counter" }
    A.LEVELS = { "normal", "hard" }
    A.NO_PLAY = "The test game is not built yet."
    ---(owner, 2026-12-29) the source line of a built counter kept across a change of your deck
    A.BUILT_STALE = "Built by the agent for your previous list; a new one replaces it when the agent answers"
    A.NO_SWAPS = "No suggested changes yet."
    A.NO_AGENT = "No agent comment yet."
    A.NO_BUILT = "No built counter yet."
    ---S400: the agent's line when the link is not paired (the deterministic analysis and counters still work).
    A.NOT_PAIRED = "Your agent's comment and counter deck need a paired agent. "
        .. "Everything else here works without one: to pair, go back to the menu and open the Deck Workshop again."
    ---S400: a state text longer than this is shown in the agent's comment box (while it holds no comment) rather than
    ---on the short line beside THE AGENT'S VIEW, so no text is cut.
    A.STATE_LINE_MAX = 48
    ---S400: seconds after a change of the deck in use before the agent is asked (a quick run of imports or Apply
    ---changes sends one request, for the last deck).
    A.ASK_DELAY_S = 1.5

    -- geometry (pixels; the Decks screen's panel size, three columns)
    A.PANEL_W, A.PANEL_H = 1500, 830
    A.COL_Y, A.COL_H = 60, 752
    A.COL_X = { mine = 16, mid = 490, counter = 1024 }
    A.COL_W = { mine = 460, mid = 520, counter = 460 }
    A.SLOTS, A.COLS = 35, 7
    A.CARD_W, A.CARD_H, A.CARD_GAP = 56, 78, 5
    ---The walls' first slot: your wall under the count line at 238; the counter's lower (S395: the candidate's source,
    ---the why lines (three of up to 90 characters: six lines at 11 px), "Build another counter" and the candidate's
    ---place sit above its count line at 300; its wall ends at 730, its status line under it).
    A.WALL_X, A.WALL_Y = 19, 264
    A.WALL_Y_COUNTER = 320
    ---The counter column's head rows (owner, 2026-12-29: the source line went, its facts are in the badges' hover
    ---texts): the title line (the hint's place) 40..62; the header words HEAD_Y..75 (HEAD_FONT, bold, over the
    ---slots: TUNED over slot 1, READY-MADE over 2-3); the rings ICON_Y..128; their two-line labels LABEL_Y..156;
    ---the badge row BADGE_Y..193 (the Decks screen's 36 px badges, from x 14: at most 14..305 with one badge a group)
    ---with "Counter k of n" at its right (COUNTER_OF_X..446, two lines); WHY THIS COUNTER with Build another counter
    ---at its right WHY_HEAD_Y..216; the why lines WHY_Y..300 (six lines at 14 px); the count line 300; the wall at
    ---320, as before.
    A.HEAD_Y, A.HEAD_H, A.HEAD_FONT = 63, 12, 9
    A.ICON_Y = 76
    A.LABEL_Y, A.LABEL_H = 130, 26
    A.BADGE_Y, A.BADGE_SIZE = 157, 36
    A.COUNTER_OF_X, A.COUNTER_OF_W = 310, 136
    A.WHY_HEAD_Y, A.WHY_HEAD_H = 194, 22
    A.ANOTHER_X, A.ANOTHER_Y, A.ANOTHER_W = 246, 194, 200
    A.WHY_Y, A.WHY_H = 216, 84
    ---The slots' label boxes: ICON_STEP wide from ICON_X0 (the ring centred in its box).
    A.ICON_X0, A.ICON_STEP = 20, 140
    A.TILE, A.TILE_GAP = 33, 3
    ---S391: your column's rows under the head: the two ways (MODE_Y), the link row (LINK_Y) and its status line
    ---(STATUS_Y), above the count line (238) and the wall (WALL_Y). The builder's Seeker row is at LINK_Y too.
    A.MODE_Y, A.MODE_W, A.MODE_H = 74, 212, 32
    A.LINK_Y, A.STATUS_Y = 118, 152
    ---S395: the builder's rows. A rank's label (18 high), then its tiles (BT_W x BT_H, BT_GAP apart, BT_COLS a line,
    ---wrapping), BT_ROW_GAP before the next rank. BT_SLOTS tiles are shared by the three rows (a deck holds 50 cards
    ---at most, so at most 50 different cards): a row's capacity is the pool's and the deck's, never the slots'. At
    ---most 7 lines in all (50 tiles and 3 "+" at 11 a line): the rows end by y 663, above USE THIS DECK at 704.
    A.BUILD_Y = 214
    A.BT_W, A.BT_H, A.BT_GAP, A.BT_COLS = 36, 50, 3, 11
    A.BT_SLOTS = 50
    A.BT_ROW_GAP = 6
    A.USE_Y = 704
    ---S395: the pool, in the middle column: POOL_SLOTS cards at the wall's size (POOL_COLS a row) from (POOL_X,
    ---POOL_Y), paged when a rank's pool is larger (no Seeker's is today: 48 at most).
    A.POOL_SLOTS, A.POOL_COLS = 48, 8
    A.POOL_X, A.POOL_Y = 18, 84
    A.POOL_PAGER_Y = 584
    ---The pool card's magnifier (its full-size view): inside the card's upper right corner.
    A.POOL_MAG, A.POOL_MAG_X, A.POOL_MAG_Y = 26, 27, 3
    ---S395: the analysis column's numbers: cards by type (left) beside the echo curve (right).
    A.TRACK_W = 120
    A.BAR_W, A.BAR_STEP, A.BAR_MAX = 28, 34, 50
    A.LINES = 8
    ---S381: the enlarged card goes beside the hovered card on its column's half of the panel (A.big_xy).

    -- session memory (never saved: a reload shows the main menu)
    A.is_open = false
    A.sides = {}
    A.big_shown = {}
    A.zoom = {} -- S386: viewer -> { lift, big } (DecksUI.zoom_step)
    A.mode = "link" -- S391: "link" | "build" (your column's way to a deck; a new open starts on "link")
    ---S395: the builder's list: { seeker, cards = { [name] = copies }, rank (the pool shown, or nil), page }. Kept for
    ---the session (a reopen keeps it).
    A.build = { seeker = nil, cards = {}, rank = nil, page = 1 }
    A.analysis = nil -- S395: WorkshopAnalysis.analyse of the deck in use
    A.version = 0 -- S395: one more each time the deck in use changes (the link stage tags its requests with it)
    A.agent = {} -- S395: { analysis = set_agent_analysis's table, state = set_agent_state's text }
    A.built_counter = nil -- S395: set_built_counter's deck, with its entries
    A.counter_skip = 0 -- S395: how many better candidates "Build another counter" passed over
    A._cands = nil -- S395: the candidates for the deck in use (best first), when known
    A._status_text = nil -- S395: the analysis column's status line from the last action (nil: the play reason)
    A._tiles = {} -- S395: tile slot -> { entry, rect } (the last build paint)
    A._pool_rows = {} -- S395: pool slot -> pool entry (the page shown)
    A._ask = nil -- S400: the link request waited for ({ version, candidates, closed }), or nil
    A._pulse_on = false -- (owner, 2026-12-29) is the Built counter pulsing?
    A._pulse_gen = 0 -- one more at every start and stop: a timer of an older pulse does nothing
    A._pulse_step = 1 -- the A.PULSE step shown
    A._pulse_armed = false -- is the pulse's one timer waiting?

    -- =================================================================
    -- Small helpers
    -- =================================================================

    ---One guarded attribute write (DecksUI's). Never throws.
    function A._set(id, attr, value)
        DecksUI._set(id, attr, value)
    end

    ---A repaint's write (DecksUI's: skipped when the attribute already holds the value).
    function A._paint(id, attr, value)
        DecksUI._paint(id, attr, value)
    end

    ---Seconds a LOAD waits for the deck builder (DecksUI's).
    A.FETCH_TIMEOUT_S = DecksUI.FETCH_TIMEOUT_S or 20
    ---S356: seconds a LOAD waits for a reply before the analyser panel goes and the wait card shows (DecksUI's: TTS
    ---2.0 holds a mod's first request to malediction.gg for the host's Permissions prompt, drawn UNDER the XmlUI).
    ---S410: only while that address has not answered (DeckBuild.host_answered), and the probe's card too.
    A.PERMISSION_HINT_S = DecksUI.PERMISSION_HINT_S or 1.5
    ---S410: the token of the card shown for the probe (the Workshop opened on its link import while the permission
    ---is pending), the probe timer's generation, and whether "Back to workshop" put the probe card away (until the
    ---next A.open).
    A.PROBE_TOKEN = { probe = true }
    A._probe_gen = 0
    A._probe_backed = false
    ---The id of the wait card (declared by A._wait_xml from DecksUI's card).
    A.WAIT_ID = "engineAnalyserWait"
    ---The LOAD whose wait card is up (its token), or nil. Session memory: a reload starts with the card hidden.
    A._wait_for = nil

    function A._say(msg)
        local p = rawget(_G, "printToAll")
        if p then
            pcall(p, msg, { r = 0.6, g = 0.85, b = 1 })
        end
    end

    function A._lists(key)
        return (DeckBuild and DeckBuild.lists_for) and DeckBuild.lists_for(key) or nil
    end

    ---S395: the builder's rules (WorkshopBuild), or, where it is not loaded (a spec that loads this screen alone), a
    ---stand-in that checks DeckBuild.check only and offers no pool.
    function A._wb()
        local wb = rawget(_G, "WorkshopBuild")
        if type(wb) == "table" and wb.check then
            return wb
        end
        return A._WB_FALLBACK
    end

    A._WB_FALLBACK = {
        check = function(seeker, cards)
            if seeker == nil then
                return false, { "pick a Seeker first" }
            end
            local ok, why = DeckBuild.check(cards)
            return ok, ok and {} or { tostring(why) }
        end,
        status = function(seeker, cards)
            local ok, lines = A._WB_FALLBACK.check(seeker, cards)
            local line = DeckBuild.total(cards) .. " cards (30 to 50)"
            return ok and line or (line .. ": " .. lines[1])
        end,
        can_add = function()
            return false
        end,
        rank_of = function(name)
            local cd = type(CARD_DB) == "table" and CARD_DB[name] or nil
            return cd and cd.rank or nil
        end,
        in_pool = function()
            return false
        end,
        pool = function()
            return {}
        end,
        add = function()
            return false, "the deck builder is not loaded"
        end,
        remove = function(cards, name)
            if not (cards and cards[name]) then
                return false, tostring(name) .. " is not in the deck"
            end
            cards[name] = (cards[name] > 1) and (cards[name] - 1) or nil
            return true, nil
        end,
    }

    ---The first community list of a column, or nil (DecksUI's rule).
    function A.community_view(s)
        return DecksUI.community_view(s)
    end

    ---The colour your custom deck is private to: online, while your column shows a custom deck loaded by a colour;
    ---nil otherwise (hot seat, a scripted load with no colour).
    ---@return string|nil
    function A.private_owner()
        local s = A.sides.mine
        if not (State and State.hot_seat == false) or not s or s.choice ~= "custom" or not s.custom then
            return nil
        end
        return s.custom.owner
    end

    ---May `color` change your deck's column? Anyone, unless it holds a custom deck private to another colour. A
    ---scripted call (no colour) always may.
    function A.may_change(color)
        local owner = A.private_owner()
        return color == nil or owner == nil or color == owner
    end

    function A._new_side(key, choice)
        return { seeker = key, lists = A._lists(key), choice = choice or "official", url = "", status = nil }
    end

    ---S391: your column before a deck is loaded: no Seeker, no deck, only the link (and its status line).
    function A._empty_mine()
        return { seeker = nil, lists = nil, choice = "custom", url = "", status = nil, custom = nil }
    end

    ---S391: is your deck loaded? Until it is, the screen shows its empty state (no counter deck either).
    function A.loaded()
        return A.sides.mine ~= nil and A.sides.mine.custom ~= nil
    end

    ---A Seeker's key from A.SEEKERS' index, its place in A.SEEKERS from a key.
    function A._index_of(key)
        for i, k in ipairs(A.SEEKERS) do
            if k == key then
                return i
            end
        end
        return nil
    end

    -- =================================================================
    -- S395: the model of the deck in use (analysis, counter candidates)
    -- =================================================================

    ---The analysis of `cards` for `seeker`: WorkshopAnalysis.analyse when it is built, else what A.stats reads (no
    ---lines, no notes). Never throws.
    ---@return table
    function A._analyse(seeker, cards)
        local wa = rawget(_G, "WorkshopAnalysis")
        if wa and wa.analyse then
            local ok, res = pcall(wa.analyse, seeker, cards)
            if ok and type(res) == "table" then
                return res
            end
        end
        local st = A.stats(DeckBuild.entries(cards))
        return { total = st.total, types = st.types, curve = st.curve, lines = {}, notes = { well = {}, open = {} } }
    end

    ---The fallback counter candidates while WorkshopCounter is not loaded: every other Seeker's first Malediction
    ---Stats list, in the seeker menu's order after yours.
    function A._fallback_candidates(seeker)
        local out = {}
        local n = #A.SEEKERS
        local at = A._index_of(seeker) or n
        for step = 1, n - 1 do
            local k = A.SEEKERS[(at + step - 1) % n + 1]
            local cv = A.community_view({ lists = A._lists(k) })
            if cv then
                out[#out + 1] = {
                    seeker = k,
                    seeker_name = DecksUI.seeker_name(k),
                    kind = "community",
                    name = cv.name,
                    source = cv.source,
                    cards = cv.cards,
                    score = 0,
                    why = { "The counter scoring is not loaded: this is the next Seeker's Malediction Stats list." },
                }
            end
        end
        return out
    end

    ---The candidates for the deck in use, best first (WorkshopCounter.candidates, else the fallback). Never throws.
    function A._candidates(seeker, cards, analysis)
        local wc = rawget(_G, "WorkshopCounter")
        if wc and wc.candidates then
            local ok, res = pcall(wc.candidates, seeker, cards, analysis)
            if ok and type(res) == "table" then
                return res
            end
        end
        return A._fallback_candidates(seeker)
    end

    ---The candidate "Build another counter" shows after passing over `skip` better ones (WorkshopCounter.pick, which
    ---wraps; else the cached list, wrapping). nil: no candidate at all.
    function A._pick(skip)
        local s = A.sides.mine
        local wc = rawget(_G, "WorkshopCounter")
        if wc and wc.pick then
            local ok, c = pcall(wc.pick, s.seeker, s.custom.cards, A.analysis, skip)
            if ok and type(c) == "table" and c.seeker then
                return c
            end
        end
        local list = A._cands or {}
        if #list == 0 then
            return nil
        end
        return list[skip % #list + 1]
    end

    ---The counter column for the current candidate (A.counter_skip), on the candidate's own list.
    function A._set_counter()
        local cand = A._pick(A.counter_skip)
        if not cand then
            A.sides.counter = nil
            return
        end
        local s = A._new_side(cand.seeker, (cand.kind == "ranked") and "ranked" or "community")
        s.candidate = cand
        A.sides.counter = s
    end

    ---The deck in use changed (an import, USE THIS DECK, Apply changes): a new analysis and new candidates; the
    ---agent's comment and the counter's place in the candidates belong to the old deck and go.
    ---(owner, 2026-12-29) The built counter STAYS, marked `stale` ("made against your previous list"), and stays
    ---picked if it was, until the agent's next counter replaces it (A.set_built_counter): a change of the deck
    ---(Apply changes above all) must not take the agent's counter off the screen and out of the test game. It goes
    ---only when its Seeker is now your own.

    function A._deck_changed()
        local s = A.sides.mine
        local kept = A.built_counter
        local was_picked = kept ~= nil and A.sides.counter ~= nil and A.sides.counter.choice == "built"
        if kept and kept.seeker == s.seeker then
            kept = nil
        end
        if kept then
            kept.stale = true
        end
        A.version = A.version + 1
        A.agent = {}
        A.built_counter = kept
        A.counter_skip = 0
        A._status_text = nil
        A.analysis = A._analyse(s.seeker, s.custom.cards)
        A._cands = A._candidates(s.seeker, s.custom.cards, A.analysis)
        A._set_counter()
        if kept and was_picked and A.sides.counter then
            A.sides.counter.choice = "built"
        end
        -- (S400) the old deck's request goes; the agent is asked about this one
        A._link_ask()
    end

    -- =================================================================
    -- S400: the agent link (AgentLink.workshop_*, lua/agent_link.lua)
    -- =================================================================

    ---AgentLink, when loaded (a spec may load this screen alone).
    function A._link()
        local l = rawget(_G, "AgentLink")
        return type(l) == "table" and l or nil
    end

    ---Nothing more is waited for from the link: its request is cancelled.
    function A._link_cancel()
        A._ask = nil
        A._pulse_stop()
        local l = A._link()
        if l and type(l.workshop_cancel) == "function" then
            pcall(l.workshop_cancel)
        end
    end

    -- =================================================================
    -- (owner, 2026-12-29) the Built counter's pulse while the agent is building
    -- =================================================================

    ---Is a Workshop request to the agent open (asked, and not yet answered, refused or failed; not cancelled)?
    function A.building()
        return A._ask ~= nil and not A._ask.closed and A.is_open and A.loaded()
    end

    ---The Built counter icon's picture (or its glyph, when the picture is not a registered asset) at `k` times its
    ---size, centred in its window. Only these 2-3 attributes, through the repaint's cache.
    function A._paint_pulse(k)
        local id = A.CAPS.counter .. "_1"
        local win = DecksUI.ICON_WIN[A.PREFIX] or 38
        local pic = DecksUI.icon_picture(DecksUI.ICONS.counter_built, "blue", win)
        if pic then
            local w = math.floor(win * k + 0.5)
            local d = math.floor((w - win) / 2 + 0.5)
            local img = A.PREFIX .. "IconImg_" .. id
            A._paint(img, "width", tostring(w))
            A._paint(img, "height", tostring(w))
            A._paint(img, "offsetXY", string.format("%d %d", -d, d))
        else
            A._paint(A.PREFIX .. "IconGlyph_" .. id, "fontSize", tostring(math.floor(A.ICON_FONT * k + 0.5)))
        end
    end

    ---The counter column's icons painted again (the Built counter's second line follows the pulse).
    function A._repaint_counter_icons()
        if A.is_open and A.loaded() and A.sides.counter then
            A._paint_side("counter")
        end
    end

    ---Arm the pulse's next step: ONE timer at most (A._pulse_armed while it waits). The timer of an older pulse
    ---(`gen`: stopped, or the Workshop closed and opened again since) paints nothing: it only re-arms for the pulse
    ---running now, if any. A Wait.time that runs its callback at once (a spec's inline Wait mock) would make the pulse
    ---a loop with no end: then the pulse holds its step.
    function A._pulse_arm(gen)
        local wait = rawget(_G, "Wait")
        if A._pulse_armed or not (wait and wait.time) then
            return
        end
        local returned, inline = false, false
        A._pulse_armed = true
        wait.time(function()
            if not returned then
                inline = true
                return
            end
            A._pulse_armed = false
            if not A._pulse_on then
                return
            end
            if A._pulse_gen ~= gen then
                A._pulse_arm(A._pulse_gen)
                return
            end
            if not A.building() then
                A._pulse_stop()
                return
            end
            A._pulse_step = A._pulse_step % #A.PULSE + 1
            A._paint_pulse(A.PULSE[A._pulse_step])
            A._pulse_arm(gen)
        end, A.PULSE_S)
        returned = true
        if inline then
            -- (an inline Wait ran the callback before it returned: nothing is waiting)
            A._pulse_armed = false
        end
    end

    ---Start the pulse (a request was just asked). One pulse at most: a running one goes on.
    function A._pulse_start()
        if A._pulse_on or not A.building() then
            return
        end
        A._pulse_on = true
        A._pulse_gen = A._pulse_gen + 1
        A._pulse_step = 1
        A._pulse_arm(A._pulse_gen)
        A._repaint_counter_icons()
    end

    ---Stop the pulse (the answer came, the request was refused, failed or cancelled, the Workshop closed): the
    ---picture back at its size, the second line back to the counter's own.
    function A._pulse_stop()
        if not A._pulse_on then
            return
        end
        A._pulse_on = false
        A._pulse_gen = A._pulse_gen + 1
        A._pulse_step = 1
        A._paint_pulse(1)
        A._repaint_counter_icons()
    end

    ---Is the link paired for the Workshop?
    function A._link_paired(l)
        if type(l.workshop_paired) ~= "function" or type(l.workshop_ask) ~= "function" then
            return false
        end
        local ok, paired = pcall(l.workshop_paired)
        return ok and paired == true
    end

    ---Ask the agent about the deck in use (the Workshop opened with a deck in use, or the deck in use changed: an
    ---import, USE THIS DECK, Apply changes; the builder's clicks never change it). The old request is cancelled at
    ---once; the new one goes A.ASK_DELAY_S later, and only for the deck in use then (a quick run of changes sends one
    ---request). Never while no deck is in use or the Workshop is closed. Not paired: the agent's line says what it
    ---needs, and everything deterministic works as before.
    ---@return boolean asking
    function A._link_ask()
        A._link_cancel()
        local l = A._link()
        if not (l and A.is_open and A.loaded()) then
            return false
        end
        if not A._link_paired(l) then
            A.set_agent_state(A.NOT_PAIRED)
            return false
        end
        local token = { version = A.version }
        A._ask = token
        -- (owner, 2026-12-29) the Built counter pulses until the request ends
        A._pulse_start()
        local function send()
            if A._ask ~= token or not A.is_open or not A.loaded() or A.version ~= token.version then
                return
            end
            local req = A.request()
            token.candidates = req.candidates
            local ok, err = pcall(l.workshop_ask, req, function(state, data)
                A._on_link_state(token, state, data)
            end)
            if not ok and A._ask == token then
                token.closed = true
                A._pulse_stop()
                A.set_agent_state("Your agent could not be asked: " .. tostring(err))
            end
        end
        local wait = rawget(_G, "Wait")
        if wait and wait.time and A.ASK_DELAY_S > 0 then
            wait.time(send, A.ASK_DELAY_S)
        else
            send()
        end
        return true
    end

    ---The agent's counter as set_built_counter takes it: `based_on` (a candidate's number or name in the request) read
    ---as that candidate's Seeker and list, and its Seeker when the agent left it out.
    function A._built_from(counter, cands)
        local b = counter.based_on
        local cand = nil
        if type(b) == "number" then
            cand = (cands or {})[b]
        elseif type(b) == "string" then
            for _, c in ipairs(cands or {}) do
                if c.name == b or c.title == b then
                    cand = c
                end
            end
        end
        local based_on = (type(b) == "string" and b ~= "") and b or nil
        local based_kind, based_title, based_name = nil, nil, nil
        if cand then
            -- (owner, 2026-12-29) the list it started from: its kind for the Deck badge, its title for the line;
            -- (S409) its name as the connector knows it, for Hard's style and counter brief
            based_kind = cand.kind
            based_title = tostring(cand.title or cand.name)
            based_name = type(cand.name) == "string" and cand.name or nil
            local kind = (cand.kind == "ranked") and "top-ranked list" or "Malediction Stats list"
            local who = cand.seeker_name or DecksUI.seeker_name(cand.seeker)
            based_on = tostring(who) .. "'s " .. kind .. " " .. tostring(cand.title or cand.name)
        end
        return {
            seeker = counter.seeker or (cand and cand.seeker),
            cards = counter.cards,
            based_on = based_on,
            based_kind = based_kind,
            based_title = based_title,
            based_name = based_name,
            why = counter.why,
            uses = counter.uses,
        }
    end

    ---One state of the request (AgentLink.workshop_ask's on_state): the agent's line; on "done" its analysis and its
    ---counter deck (checked again by A.set_built_counter). A state of an older request or deck changes nothing.
    function A._on_link_state(token, state, data)
        if A._ask ~= token or A.version ~= token.version or not A.is_open then
            return
        end
        local l = A._link()
        local text = nil
        if l and type(l.workshop_text) == "function" then
            local ok, t = pcall(l.workshop_text, state, data)
            text = ok and t or nil
        end
        -- (owner, 2026-12-29) an answer, a refusal or a failure ends the request: the pulse stops
        if state == "done" or state == "refused" or state == "failed" then
            token.closed = true
            A._pulse_stop()
        end
        A.set_agent_state(text or tostring(state))
        if state ~= "done" or type(data) ~= "table" then
            return
        end
        -- (fix round) the agent answered for this deck: a reopened Workshop does not ask again
        A.agent.answered = true
        if type(data.analysis) == "table" then
            A.set_agent_analysis(data.analysis, token.version)
        end
        if type(data.counter) == "table" and type(data.counter.cards) == "table" then
            local ok, lines = A.set_built_counter(A._built_from(data.counter, token.candidates), false, token.version)
            if not ok then
                A.say_status(
                    "counter",
                    "The agent's counter deck was not taken: " .. tostring((lines and lines[1]) or "it broke a rule")
                )
            end
        end
    end

    ---S395: what the link stage sends the agent: the deck in use, its analysis and the three best candidates. nil
    ---before a deck is in use.
    ---@return table|nil { version, seeker, cards, analysis, candidates }
    function A.request()
        if not A.loaded() then
            return nil
        end
        local s = A.sides.mine
        local top = {}
        for i = 1, math.min(3, #(A._cands or {})) do
            top[i] = A._cands[i]
        end
        return {
            version = A.version,
            seeker = s.seeker,
            cards = DeckBuild.copy_cards(s.custom.cards),
            analysis = A.analysis,
            candidates = top,
        }
    end

    -- =================================================================
    -- What the columns show
    -- =================================================================

    ---The counter column's list view for its choice: a Malediction Stats list (the candidate's own when it is one,
    ---else the Seeker's first), a top-ranked list (likewise), or nil.
    function A._counter_view(s, choice)
        local cand = s.candidate or {}
        local pool = (choice == "ranked") and (s.lists and s.lists.ranked) or (s.lists and s.lists.community)
        if not pool then
            return nil
        end
        if cand.kind == choice then
            for _, v in ipairs(pool) do
                if v.name == cand.name then
                    return v
                end
            end
        end
        return pool[1]
    end

    ---What a column shows now: { seeker, kind, name, title, source, why, cards, entries }. S391: your column before a
    ---load is kind "none" (no entries); the counter column before a load is nil.
    function A.choice_of(side)
        local s = A.sides[side]
        if not s then
            return nil
        end
        if side == "mine" then
            if not s.custom then
                return { seeker = nil, kind = "none", name = "", entries = {} }
            end
            return {
                seeker = s.seeker,
                kind = "custom",
                name = "Custom",
                built = s.custom.built == true,
                cards = s.custom.cards,
                -- (S390: built once at the import, so a repaint keeps the same rows and an open zoom stays)
                entries = s.custom.entries or {},
            }
        end
        local cand = s.candidate or {}
        if s.choice == "built" and A.built_counter then
            local b = A.built_counter
            return {
                seeker = b.seeker,
                kind = "built",
                name = "Built counter",
                source = b.stale and A.BUILT_STALE
                    or (b.based_on and ("Built by the agent from " .. tostring(b.based_on)) or "Built by the agent"),
                stale = b.stale == true,
                why = b.why or {},
                cards = b.cards,
                entries = b.entries,
            }
        end
        local view = A._counter_view(s, s.choice)
        if view then
            -- (fix round) the candidate's why-lines and place belong to its own list only; another list of its
            -- Seeker (a list icon switched) has its own lines, or none
            local own = cand.kind == s.choice and cand.name == view.name
            return {
                seeker = s.seeker,
                kind = s.choice,
                name = view.name,
                title = A._list_title(view, own and cand.title or nil),
                source = view.source,
                why = own and (cand.why or {}) or A._why_of(s.seeker, s.choice, view.name),
                own = own,
                cards = view.cards,
                entries = view.entries or {},
            }
        end
        local ov = s.lists and s.lists.official
        return {
            seeker = s.seeker,
            kind = "official",
            name = "Official",
            why = {},
            own = false,
            cards = ov and ov.cards or nil,
            entries = ov and ov.entries or {},
        }
    end

    ---(Fix round) a list's readable title: its own (a ranked list's name on the listing), the candidate's, else its id
    ---in words as WorkshopCounter.title_of writes it ("veloma-oct-2026" -> "Veloma oct 2026").
    function A._list_title(view, cand_title)
        if type(view.title) == "string" and view.title ~= "" then
            return view.title
        end
        if type(cand_title) == "string" and cand_title ~= "" then
            return cand_title
        end
        local wc = rawget(_G, "WorkshopCounter")
        if wc and type(wc.title_of) == "function" then
            local ok, t = pcall(wc.title_of, view)
            if ok and type(t) == "string" and t ~= "" then
                return t
            end
        end
        local words = tostring(view.name or "list"):gsub("[-_]+", " ")
        return words:sub(1, 1):upper() .. words:sub(2)
    end

    ---(Fix round) the why-lines of `seeker`'s `kind` list `name` against the deck in use (WorkshopCounter.why_of),
    ---or none. Kept for the deck in use's version, so a repaint does not compute them again.
    function A._why_of(seeker, kind, name)
        local key = tostring(A.version) .. "|" .. tostring(seeker) .. "|" .. tostring(kind) .. "|" .. tostring(name)
        if A._why_memo and A._why_memo.key == key then
            return A._why_memo.why
        end
        local wc = rawget(_G, "WorkshopCounter")
        local mine = A.sides.mine
        local why = {}
        if wc and type(wc.why_of) == "function" and mine and mine.custom then
            local ok, res = pcall(wc.why_of, mine.seeker, mine.custom.cards, A.analysis, seeker, kind, name)
            if ok and type(res) == "table" then
                why = res
            end
        end
        A._why_memo = { key = key, why = why }
        return why
    end

    ---Is an icon available in a column (a greyed icon is inert)? Only the counter column has icons, inert until your
    ---deck is loaded. Built counter: once the link stage gave one; the two lists: where the Seeker has one (Top ranked
    ---greyed where it is the Malediction Stats list, as on the Decks screen).
    function A.icon_available(side, key)
        local s = A.sides[side]
        if side ~= "counter" or not s or not A.loaded() then
            return false
        end
        if key == "counter_built" then
            return A.built_counter ~= nil
        end
        if key == "mstats" then
            return DecksUI.icon_available(s, key)
        end
        if key == "counter_mgg" then
            return DecksUI.icon_available(s, "ranked")
        end
        return false
    end

    ---(owner, 2026-12-29) is the list a list slot shows (`choice` "community" | "ranked") its Seeker's Male Lab pick?
    ---Compared by cards with the Seeker's `malelab` list; where both lists are the pick, the Malediction Stats one is.
    function A._is_pick(s, choice)
        local mv = s and DecksUI.malelab_view(s) or nil
        local view = mv and A._counter_view(s, choice) or nil
        if not (view and DecksUI.same_cards(view, mv)) then
            return false
        end
        if choice == "ranked" and DecksUI.same_cards(A._counter_view(s, "community"), mv) then
            return false
        end
        return true
    end

    ---S409: is the list `name` of `seeker`'s `kind` ("community" | "ranked") lists its Male Lab pick? A._is_pick's
    ---rule for a list named outright (a built counter's base list): by cards; a top-ranked list is not the pick where
    ---the Seeker's first Malediction Stats list is.
    ---@return boolean
    function A._list_is_pick(seeker, kind, name)
        if (kind ~= "community" and kind ~= "ranked") or type(name) ~= "string" then
            return false
        end
        local lists = A._lists(seeker)
        local mv = DecksUI.malelab_view({ lists = lists })
        local pool = lists and lists[kind]
        if not (mv and type(pool) == "table") then
            return false
        end
        local view = nil
        for _, v in ipairs(pool) do
            if v.name == name then
                view = v
            end
        end
        if not (view and DecksUI.same_cards(view, mv)) then
            return false
        end
        if kind == "ranked" and DecksUI.same_cards(lists.community and lists.community[1], mv) then
            return false
        end
        return true
    end

    ---(owner, 2026-12-29) how a counter slot looks: the DecksUI.ICONS key it is painted with, its second line while
    ---available and while greyed (nil: the icon's own). A list that is the Male Lab pick shows the Male Lab icon and
    ---where the pick came from (DecksUI.MALELAB_LINE2); another list its source's icon and "ready-made list". The
    ---Built counter: made for your deck, for your previous list, not built yet, or the agent at work (A.building).
    ---@return string paint_key
    ---@return string|nil on_text
    ---@return string|nil off_text
    function A._slot_look(s, key)
        if key == "counter_built" then
            local b = A.built_counter
            if A.building() then
                local t = b and A.LINE2_UPDATING or A.LINE2_BUILDING
                return key, t, t
            end
            return key, (b and b.stale) and A.LINE2_STALE or nil, nil
        end
        local choice = A.ICON_CHOICE[key]
        local off = DecksUI.off_line2(s, (key == "counter_mgg") and "ranked" or key)
        if A._is_pick(s, choice) then
            local from = (choice == "ranked") and "ranked" or "mstats"
            return "malelab", DecksUI.MALELAB_LINE2[from], off or DecksUI.ICONS[key].off_line2
        end
        return key, A.LINE2_LIST, off
    end

    function A.picked_icon(side)
        local s = A.sides[side]
        if not s then
            return nil
        end
        if side == "counter" then
            local c = A.choice_of(side)
            for key, choice in pairs(A.ICON_CHOICE) do
                if c and c.kind == choice then
                    return key
                end
            end
            return nil
        end
        return "custom"
    end

    ---What the analysis column reads from a deck's entries: the total, cards per type, and the echo curve.
    ---@param entries table[] DeckBuild.entries rows
    ---@return table { total, types = { unit, attachment, channel, swift }, curve = { [1..A.CURVE] } }
    function A.stats(entries)
        local out = { total = 0, types = { unit = 0, attachment = 0, channel = 0, swift = 0 }, curve = {} }
        for i = 1, A.CURVE do
            out.curve[i] = 0
        end
        for _, e in ipairs(entries or {}) do
            local n = e.count or 0
            out.total = out.total + n
            if out.types[e.card_type] then
                out.types[e.card_type] = out.types[e.card_type] + n
            end
            local b = math.min(math.max(math.floor(tonumber(e.echo_cost) or 0), 0), A.CURVE - 1) + 1
            out.curve[b] = out.curve[b] + n
        end
        return out
    end

    ---The wall's first row of a column.
    function A.wall_y(side)
        return (side == "counter") and A.WALL_Y_COUNTER or A.WALL_Y
    end

    -- =================================================================
    -- The XML (installed once by main.lua's onLoad)
    -- =================================================================

    ---One Text element. `o` = { id, text, x, y, w, h, size, color, align, bold, wrap }.
    function A._text(xml, o)
        local f = string.format
        xml[#xml + 1] = f(
            '<Text%s raycastTarget="false" text="%s" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                .. ' height="%d" fontSize="%d"%s color="%s" alignment="%s"%s />',
            o.id and f(' id="%s"', o.id) or "",
            o.text or "",
            o.x,
            o.y,
            o.w,
            o.h,
            o.size or 12,
            o.bold and ' fontStyle="Bold"' or "",
            o.color or DecksUI.COLOR.text,
            o.align or "MiddleLeft",
            o.wrap and ' horizontalOverflow="Wrap"' or ""
        )
    end

    ---One Button. `o` = { id, handler, text, x, y, w, h, size, gold }.
    function A._button(xml, o)
        local C = DecksUI.COLOR
        xml[#xml + 1] = string.format(
            '<Button id="%s" onClick="%s" text="%s" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                .. ' height="%d" fontSize="%d" fontStyle="Bold" textColor="%s" colors="%s" />',
            o.id,
            o.handler,
            o.text,
            o.x,
            o.y,
            o.w,
            o.h,
            o.size or 13,
            o.gold and "#1A1410" or C.text,
            o.gold and (C.gold .. "|#FFD97A|#C9A23A|#F0C85A66") or "#4A4446|#5A5456|#3A3436|#4A444666"
        )
    end

    ---A column's frame: the outline, the fill and the coloured top edge. Leaves the column's Panel open.
    function A._column_open(xml, id, key, stripe)
        local C = DecksUI.COLOR
        local f = string.format
        xml[#xml + 1] = f(
            '<Panel id="%s" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d" color="%s">',
            id,
            A.COL_X[key],
            A.COL_Y,
            A.COL_W[key],
            A.COL_H,
            C.frame
        )
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
            A.COL_W[key] - 2,
            A.COL_H - 2,
            C.half
        )
        -- S383 (owner, 2026-12-28): a deck column gets the Seeker panel's section background of its side (yours red,
        -- the counter's blue: DecksUI.section_art_xml); the analysis column keeps its plain one
        if key == "mine" or key == "counter" then
            DecksUI.section_art_xml(xml, (key == "mine") and "red" or "blue", A.COL_W[key] - 2, A.COL_H - 2)
        end
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="UpperCenter" width="%d" height="3" color="%s" />',
            A.COL_W[key],
            stripe
        )
    end

    ---A deck column (mine / counter).
    function A._side_xml(xml, side)
        local C = DecksUI.COLOR
        local f = string.format
        local cap = A.CAPS[side]
        local stripe = (side == "mine") and C.red or C.blue
        A._column_open(xml, "engineAnalyserCol_" .. cap, side, stripe)
        -- head: portrait, name, hint
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="14 -12" width="52" height="52"'
                .. ' color="%s">',
            stripe
        )
        xml[#xml + 1] = f(
            '<Image id="engineAnalyserPortrait_%s" raycastTarget="false" image="engineSeekerTile_custom"'
                .. ' rectAlignment="MiddleCenter" width="48" height="48" />',
            cap
        )
        xml[#xml + 1] = "</Panel>"
        A._text(xml, {
            id = "engineAnalyserName_" .. cap,
            text = (side == "mine") and "YOUR DECK" or "COUNTER DECK",
            x = 78,
            y = 12,
            w = 370,
            h = 26,
            size = 17,
            bold = true,
            color = stripe,
        })
        A._text(xml, { id = "engineAnalyserHint_" .. cap, x = 78, y = 40, w = 370, h = 22, color = C.muted })
        local wy = A.wall_y(side)
        local wall_w = A.COLS * A.CARD_W + (A.COLS - 1) * A.CARD_GAP
        local wall_h = math.ceil(A.SLOTS / A.COLS) * A.CARD_H + (math.ceil(A.SLOTS / A.COLS) - 1) * A.CARD_GAP
        if side == "mine" then
            -- S391: the two ways to your deck, side by side (painted by A._paint_mode)
            for n, mode in ipairs(A.MODES) do
                xml[#xml + 1] = f(
                    '<Button id="engineAnalyserMode_%d" onClick="onAnalyserMode_%d" text="%s" rectAlignment="UpperLeft"'
                        .. ' offsetXY="%d -%d" width="%d" height="%d" fontSize="14" fontStyle="Bold" textColor="%s"'
                        .. ' colors="#2A2224|#3A3034|#1E1A1C|#2A2224" />',
                    n,
                    n,
                    A.MODE_TEXT[mode],
                    14 + (n - 1) * (A.MODE_W + 8),
                    A.MODE_Y,
                    A.MODE_W,
                    A.MODE_H,
                    C.text
                )
            end
            -- the link row (S391: one of your deck's two ways in)
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserCustom" active="true" rectAlignment="UpperLeft" offsetXY="14 -%d" width="432"'
                    .. ' height="28" color="#00000000">',
                A.LINK_Y
            )
            xml[#xml + 1] = f(
                '<InputField id="engineAnalyserUrl" onValueChanged="onAnalyserUrl" rectAlignment="UpperLeft"'
                    .. ' offsetXY="0 0" width="330" height="28" fontSize="12" characterLimit="400"'
                    .. ' placeholder="Paste your malediction.gg deck link"'
                    .. ' colors="#1B1517|#241D20|#241D20|#1B1517" textColor="%s" />',
                C.text
            )
            xml[#xml + 1] = f(
                '<Button id="engineAnalyserLoadUrl" onClick="onAnalyserLoadUrl" text="LOAD" rectAlignment="UpperLeft"'
                    .. ' offsetXY="340 0" width="92" height="28" fontSize="13" fontStyle="Bold" textColor="#1A1410"'
                    .. ' colors="%s|#FFD97A|#C9A23A|#F0C85A66" />',
                C.gold
            )
            xml[#xml + 1] = "</Panel>"
            -- (S356: 56 high, three lines, so the Decks screen's timeout line, DecksUI.TIMEOUT_LINE, fits the 432
            -- width; S391: right under the link row it answers)
            A._text(xml, {
                id = "engineAnalyserStatus_" .. cap,
                x = 14,
                y = A.STATUS_Y,
                w = 432,
                h = 56,
                color = C.muted,
                wrap = true,
            })
            -- S395: back to the builder with the deck in use (beside the count line; shown once a deck is in use)
            xml[#xml + 1] = '<Button id="engineAnalyserEdit" active="false" onClick="onAnalyserEdit"'
                .. ' text="Edit this deck" rectAlignment="UpperLeft" offsetXY="330 -234" width="116" height="26"'
                .. ' fontSize="12" fontStyle="Bold" textColor="'
                .. C.text
                .. '" colors="#4A4446|#5A5456|#3A3436|#4A444666" />'
            A._build_xml(xml)
        else
            -- S395: the candidate's source line, why it was chosen, and the next candidate
            xml[#xml + 1] = '<Panel id="engineAnalyserCounterInfo" active="false" raycastTarget="false"'
                .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="460" height="300" color="#00000000">'
            -- (owner, 2026-12-29) the credit badges of the deck shown, under the icons (A._counter_badges); they took
            -- the place of the source line and say what the hint line said
            DecksUI._badges_xml(xml, cap, A.badge_row())
            A._text(xml, {
                text = "WHY THIS COUNTER",
                x = 14,
                y = A.WHY_HEAD_Y,
                w = 220,
                h = A.WHY_HEAD_H,
                size = 12,
                bold = true,
                color = C.gold,
            })
            A._text(xml, {
                id = "engineAnalyserWhy",
                x = 14,
                y = A.WHY_Y,
                w = 432,
                h = A.WHY_H,
                size = 11,
                color = C.text,
                align = "UpperLeft",
                wrap = true,
            })
            -- ("Counter k of n" on the badge row, at its right)
            A._text(xml, {
                id = "engineAnalyserCounterOf",
                x = A.COUNTER_OF_X,
                y = A.BADGE_Y,
                w = A.COUNTER_OF_W,
                h = A.BADGE_SIZE,
                size = 11,
                color = C.muted,
                align = "MiddleRight",
                wrap = true,
            })
            xml[#xml + 1] = "</Panel>"
            A._button(xml, {
                id = "engineAnalyserAction_4",
                handler = "onAnalyserAction_4",
                text = A.ACTIONS[4],
                x = A.ANOTHER_X,
                y = A.ANOTHER_Y,
                w = A.ANOTHER_W,
                h = A.WHY_HEAD_H,
                size = 12,
            })
            -- (owner, 2026-12-29) the header words: slot 1 is tuned to your deck, slots 2 and 3 are not
            A._text(xml, {
                id = "engineAnalyserHeadTuned",
                text = A.HEAD_TUNED,
                x = A.ICON_X0,
                y = A.HEAD_Y,
                w = A.ICON_STEP,
                h = A.HEAD_H,
                size = A.HEAD_FONT,
                bold = true,
                color = C.muted,
                align = "MiddleCenter",
            })
            A._text(xml, {
                id = "engineAnalyserHeadLists",
                text = A.HEAD_LISTS,
                x = A.ICON_X0 + A.ICON_STEP,
                y = A.HEAD_Y,
                w = 2 * A.ICON_STEP,
                h = A.HEAD_H,
                size = A.HEAD_FONT,
                bold = true,
                color = C.muted,
                align = "MiddleCenter",
            })
            -- the three icons
            for n = 1, 3 do
                local ix = A.ICON_X0 + (n - 1) * A.ICON_STEP
                DecksUI.icon_xml(xml, {
                    prefix = A.PREFIX,
                    cap = cap,
                    n = n,
                    x = ix + math.floor((A.ICON_STEP - A.ICON_RING) / 2),
                    y = A.ICON_Y,
                    size = A.ICON_RING,
                    font = A.ICON_FONT,
                    label_x = ix,
                    label_y = A.LABEL_Y,
                    label_w = A.ICON_STEP,
                    label_h = A.LABEL_H,
                    label_font = 11,
                    handler = "onAnalyserIcon_" .. cap .. "_" .. n,
                    icon = A.ICONS[side][n],
                    picked = n == 2,
                })
            end
        end
        A._text(xml, {
            id = "engineAnalyserCount_" .. cap,
            x = 14,
            y = (side == "mine") and (wy - 26) or (wy - 20),
            w = (side == "mine") and 310 or 432,
            h = 20,
            color = C.muted,
        })
        -- the wall
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserWall_%s" rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d"'
                .. ' color="#00000000" raycastTarget="false">',
            cap,
            A.COL_W[side],
            A.COL_H
        )
        DecksUI.wall_slots_xml(xml, {
            prefix = A.PREFIX,
            cap = cap,
            slots = A.SLOTS,
            cols = A.COLS,
            x = A.WALL_X,
            y = wy,
            w = A.CARD_W,
            h = A.CARD_H,
            gap = A.CARD_GAP,
            hover = "onAnalyserCardHover_" .. cap,
            hover_end = "onAnalyserCardHoverEnd_" .. cap,
            click = "onAnalyserCardClick_" .. cap,
        })
        xml[#xml + 1] = "</Panel>"
        -- S391: the line where the wall would be before your deck is loaded
        xml[#xml + 1] = f(
            '%s active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="%d -%d" width="%d" height="%d" color="#1B151799">',
            (side == "mine") and '<Panel id="engineAnalyserEmpty_Mine"' or '<Panel id="engineAnalyserEmpty_Counter"',
            A.WALL_X,
            wy,
            wall_w,
            wall_h
        )
        xml[#xml + 1] = f(
            '<Text raycastTarget="false" text="%s" fontSize="16" color="%s" alignment="MiddleCenter"'
                .. ' horizontalOverflow="Wrap" />',
            (side == "mine") and "Paste your malediction.gg deck link and press LOAD, or build a deck here"
                or "Load your deck to see counter decks",
            C.text
        )
        xml[#xml + 1] = "</Panel>"
        if side == "mine" then
            -- the cover the other colours see over a private custom deck's wall (online)
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserHidden_Mine" active="false" rectAlignment="UpperLeft" offsetXY="%d -%d"'
                    .. ' width="%d" height="%d" color="#1B1517">',
                A.WALL_X,
                wy,
                wall_w,
                wall_h
            )
            xml[#xml + 1] = f(
                '<Text raycastTarget="false" text="Custom deck&#xA;its cards are hidden" fontSize="18" color="%s"'
                    .. ' alignment="MiddleCenter" />',
                C.muted
            )
            xml[#xml + 1] = "</Panel>"
        else
            -- (one line under the wall: what an icon or the next candidate did)
            A._text(xml, {
                id = "engineAnalyserStatus_" .. cap,
                x = 14,
                y = 732,
                w = 432,
                h = 18,
                color = C.muted,
                wrap = true,
            })
        end
        xml[#xml + 1] = "</Panel>"
    end

    ---S391: the card ranks a deck is assembled from, with their copy limits (DeckBuild.COPY_LIMIT, the rules' 2.6),
    ---for the builder's rows: { { key, label } } in the order basic, elite, unique.
    function A.build_ranks()
        local lim = (rawget(_G, "DeckBuild") and DeckBuild.COPY_LIMIT) or { basic = 3, elite = 2, unique = 1 }
        local out = {}
        for _, key in ipairs({ "basic", "elite", "unique" }) do
            local n = lim[key]
            if n then
                local word = key:sub(1, 1):upper() .. key:sub(2)
                out[#out + 1] = {
                    key = key,
                    label = word .. " cards (max " .. n .. ((n == 1) and " copy" or " copies") .. " each)",
                }
            end
        end
        return out
    end

    ---S395: the builder, declared hidden: the Seeker row, the head and status lines, the three rank rows (their
    ---labels, BT_SLOTS shared tiles and one "+" per rank, all placed by A._paint_build), USE THIS DECK and its hint.
    function A._build_xml(xml)
        local C = DecksUI.COLOR
        local f = string.format
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserBuild" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="0 0" width="%d" height="%d" color="#00000000">',
            A.COL_W.mine,
            A.COL_H
        )
        local x0 = math.floor((A.COL_W.mine - (12 * A.TILE + 11 * A.TILE_GAP)) / 2)
        for i, key in ipairs(A.SEEKERS) do
            local x = x0 + (i - 1) * (A.TILE + A.TILE_GAP)
            local name = (Setup and Setup.seeker_name and Setup.seeker_name(key)) or key
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserSeekerRing_%d" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                    .. ' height="%d" color="%s">',
                i,
                x,
                A.LINK_Y,
                A.TILE,
                A.TILE,
                C.frame
            )
            xml[#xml + 1] = f(
                '<Image raycastTarget="false" image="engineSeekerPortrait_%s" rectAlignment="MiddleCenter"'
                    .. ' width="%d" height="%d" />',
                key,
                A.TILE - 4,
                A.TILE - 4
            )
            xml[#xml + 1] = f(
                '<Button id="engineAnalyserSeekerBtn_%d" onClick="onAnalyserSeeker_%d" text="" tooltip="%s"'
                    .. ' colors="#00000000|#FFFFFF22|#FFFFFF44|#00000000" />',
                i,
                i,
                name
            )
            xml[#xml + 1] = "</Panel>"
        end
        A._text(xml, {
            id = "engineAnalyserBuildHead",
            text = "Pick the Seeker for your deck",
            x = 14,
            y = A.LINK_Y + A.TILE + 5,
            w = 432,
            h = 18,
            size = 13,
            bold = true,
            color = C.text,
        })
        A._text(xml, {
            id = "engineAnalyserBuildCount",
            text = "0 cards (30 to 50)",
            x = 14,
            y = A.LINK_Y + A.TILE + 25,
            w = 432,
            h = 34,
            size = 12,
            color = C.muted,
            align = "UpperLeft",
            wrap = true,
        })
        -- the rows' parts: a label per rank, the shared tiles, a "+" per rank (placed by A._paint_build)
        for k, r in ipairs(A.build_ranks()) do
            xml[#xml + 1] = f(
                '<Text id="engineAnalyserRowLabel_%d" raycastTarget="false" text="%s" rectAlignment="UpperLeft"'
                    .. ' offsetXY="14 -%d" width="432" height="18" fontSize="12" fontStyle="Bold" color="%s"'
                    .. ' alignment="MiddleLeft" />',
                k,
                r.label,
                A.BUILD_Y + (k - 1) * (20 + A.BT_H + A.BT_ROW_GAP),
                C.gold
            )
        end
        for k = 1, A.BT_SLOTS do
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserTile_%d" active="false" onMouseEnter="onAnalyserTileHover"'
                    .. ' onMouseExit="onAnalyserTileHoverEnd" onClick="onAnalyserTileClick" rectAlignment="UpperLeft"'
                    .. ' offsetXY="14 -%d" width="%d" height="%d" color="#2A2224">',
                k,
                A.BUILD_Y + 20,
                A.BT_W,
                A.BT_H
            )
            xml[#xml + 1] = f(
                '<Mask raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="#FFFFFF"'
                    .. ' showMaskGraphic="false">',
                A.BT_W,
                A.BT_H
            )
            xml[#xml + 1] = f(
                '<Image id="engineAnalyserTileImg_%d" raycastTarget="false" image="engineSeekerTile_custom"'
                    .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" />',
                k,
                A.BT_W,
                A.BT_H
            )
            xml[#xml + 1] = "</Mask>"
            xml[#xml + 1] = '<Panel raycastTarget="false" rectAlignment="UpperRight" offsetXY="-1 -1" width="16"'
                .. ' height="14" color="#141012CC">'
            xml[#xml + 1] = f(
                '<Text id="engineAnalyserTileN_%d" raycastTarget="false" text="" fontSize="11" fontStyle="Bold"'
                    .. ' color="%s" alignment="MiddleCenter" />',
                k,
                C.gold
            )
            xml[#xml + 1] = "</Panel>"
            xml[#xml + 1] = "</Panel>"
        end
        for k = 1, #A.build_ranks() do
            -- (owner, 2026-12-28: ONE empty outline with a "+" right after the row's cards; it moves right as the
            -- row fills and goes when the row can take no more)
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserPlus_%d" active="false" onClick="onAnalyserPlus_%d" rectAlignment="UpperLeft"'
                    .. ' offsetXY="14 -%d" width="%d" height="%d" color="#1B151799" outline="%s" outlineSize="2 2">',
                k,
                k,
                A.BUILD_Y + 20 + (k - 1) * (20 + A.BT_H + A.BT_ROW_GAP),
                A.BT_W,
                A.BT_H,
                C.frame
            )
            xml[#xml + 1] = f(
                '<Text raycastTarget="false" text="+" fontSize="26" fontStyle="Bold" color="%s"'
                    .. ' alignment="MiddleCenter" />',
                C.muted
            )
            xml[#xml + 1] = "</Panel>"
        end
        xml[#xml + 1] = f(
            '<Button id="engineAnalyserUseDeck" onClick="onAnalyserUseDeck" text="USE THIS DECK"'
                .. ' rectAlignment="UpperLeft" offsetXY="14 -%d" width="200" height="34" fontSize="14"'
                .. ' fontStyle="Bold" textColor="%s" colors="#2A2426|#2A2426|#2A2426|#2A2426" interactable="false" />',
            A.USE_Y,
            C.dim
        )
        A._text(xml, {
            text = "Click a card in a row to take one copy out.",
            x = 224,
            y = A.USE_Y,
            w = 222,
            h = 34,
            size = 11,
            color = C.muted,
            wrap = true,
        })
        xml[#xml + 1] = "</Panel>"
    end

    ---A section heading of the analysis column.
    function A._heading(xml, text, y, x, w)
        A._text(xml, {
            text = text,
            x = x or 16,
            y = y,
            w = w or 488,
            h = 18,
            size = 12,
            bold = true,
            color = DecksUI.COLOR.gold,
        })
    end

    ---The analysis column: the deck's numbers and lines, what it does well and where it is open, the agent's view,
    ---the buttons; and over it all, in build mode, the pool (A._pool_xml).
    function A._mid_xml(xml)
        local C = DecksUI.COLOR
        local f = string.format
        A._column_open(xml, "engineAnalyserCol_Mid", "mid", C.gold)
        A._text(xml, { text = "ANALYSIS", x = 16, y = 12, w = 488, h = 26, size = 17, bold = true, color = C.gold })
        A._text(xml, {
            id = "engineAnalyserMidSub",
            text = "Read from your deck's cards; the agent's view is further down",
            x = 16,
            y = 38,
            w = 488,
            h = 20,
            size = 11,
            color = C.muted,
        })
        -- the numbers and lines read from your deck: one panel, so a private custom deck's are its owner's only
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserNumbers" rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d"'
                .. ' color="#00000000" raycastTarget="false">',
            A.COL_W.mid,
            A.COL_H
        )
        A._text(xml, { id = "engineAnalyserDeckLine", x = 16, y = 62, w = 488, h = 22, size = 13, color = C.text })
        -- cards by type (left half)
        A._heading(xml, "CARDS BY TYPE", 88, 16, 230)
        for k, t in ipairs(A.TYPES) do
            local y = 108 + (k - 1) * 22
            A._text(xml, { text = t.label, x = 16, y = y, w = 62, h = 20, size = 12 })
            xml[#xml + 1] = f(
                '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="80 -%d" width="%d" height="10"'
                    .. ' color="%s" outline="%s" outlineSize="1 1">',
                y + 5,
                A.TRACK_W,
                C.disc,
                C.frame
            )
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserTypeFill_%d" raycastTarget="false" rectAlignment="MiddleLeft" width="0"'
                    .. ' height="10" color="%s" />',
                k,
                C.gold
            )
            xml[#xml + 1] = "</Panel>"
            A._text(xml, {
                id = "engineAnalyserTypeN_" .. k,
                text = "0",
                x = 206,
                y = y,
                w = 40,
                h = 20,
                size = 12,
                color = C.gold,
            })
        end
        -- the echo curve (right half)
        A._heading(xml, "ECHO CURVE (cards per cost)", 88, 266, 238)
        local chart_w = (A.CURVE - 1) * A.BAR_STEP + A.BAR_W
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="%d -106" width="%d" height="90"'
                .. ' color="#00000000">',
            266 + math.floor((238 - chart_w) / 2),
            chart_w
        )
        for i = 1, A.CURVE do
            local x = (i - 1) * A.BAR_STEP
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserBar_%d" active="false" raycastTarget="false" rectAlignment="LowerLeft"'
                    .. ' offsetXY="%d 18" width="%d" height="0" color="%s" />',
                i,
                x,
                A.BAR_W,
                C.gold
            )
            xml[#xml + 1] = f(
                '<Text id="engineAnalyserBarN_%d" raycastTarget="false" text="" rectAlignment="LowerLeft"'
                    .. ' offsetXY="%d 18" width="%d" height="14" fontSize="11" color="%s" alignment="MiddleCenter" />',
                i,
                x,
                A.BAR_W,
                C.text
            )
            xml[#xml + 1] = f(
                '<Text raycastTarget="false" text="%s" rectAlignment="LowerLeft" offsetXY="%d 0" width="%d"'
                    .. ' height="16" fontSize="11" color="%s" alignment="MiddleCenter" />',
                (i == A.CURVE) and ((i - 1) .. "+") or tostring(i - 1),
                x,
                A.BAR_W,
                C.muted
            )
        end
        xml[#xml + 1] = "</Panel>"
        -- S395: WorkshopAnalysis's ready lines (up to 8, each up to 60 characters)
        for k = 1, A.LINES do
            A._text(xml, {
                id = "engineAnalyserLine_" .. k,
                x = 16,
                y = 204 + (k - 1) * 17,
                w = 488,
                h = 16,
                size = 12,
                color = C.text,
            })
        end
        xml[#xml + 1] = "</Panel>"
        -- what the other colours see instead of a private custom deck's analysis (online)
        xml[#xml + 1] = '<Panel id="engineAnalyserNumbersHidden" active="false" rectAlignment="UpperLeft"'
            .. ' offsetXY="16 -62" width="488" height="568" color="#1B1517">'
        A._text(xml, {
            text = "A custom deck: its analysis is shown to the player who loaded it",
            x = 0,
            y = 0,
            w = 488,
            h = 568,
            size = 14,
            color = C.muted,
            align = "MiddleCenter",
            wrap = true,
        })
        xml[#xml + 1] = "</Panel>"
        -- S391: the one line before your deck is loaded (instead of the numbers and the notes)
        xml[#xml + 1] = '<Panel id="engineAnalyserMidEmpty" active="false" raycastTarget="false"'
            .. ' rectAlignment="UpperLeft" offsetXY="16 -62" width="488" height="540" color="#00000000">'
        xml[#xml + 1] = f(
            '<Text raycastTarget="false" text="Load your deck to see its analysis" fontSize="16" color="%s"'
                .. ' alignment="MiddleCenter" horizontalOverflow="Wrap" />',
            C.text
        )
        xml[#xml + 1] = "</Panel>"
        -- S395: what the deck does well, where it is open (WorkshopAnalysis's notes, or the agent's), the agent's
        -- own comment and suggested changes (one panel, hidden before a load)
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserNotes" rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d"'
                .. ' color="#00000000" raycastTarget="false">',
            A.COL_W.mid,
            A.COL_H
        )
        A._text(xml, {
            id = "engineAnalyserWellHead",
            text = "WHAT THIS DECK DOES WELL",
            x = 16,
            y = 346,
            w = 488,
            h = 18,
            size = 12,
            bold = true,
            color = C.gold,
        })
        for k = 1, 2 do
            A._text(xml, {
                id = "engineAnalyserWell_" .. k,
                x = 26,
                y = 366 + (k - 1) * 30,
                w = 478,
                h = 30,
                size = 12,
                align = "UpperLeft",
                wrap = true,
            })
        end
        A._text(xml, {
            id = "engineAnalyserOpenHead",
            text = "WHERE IT IS OPEN",
            x = 16,
            y = 430,
            w = 488,
            h = 18,
            size = 12,
            bold = true,
            color = C.gold,
        })
        for k = 1, 2 do
            A._text(xml, {
                id = "engineAnalyserOpen_" .. k,
                x = 26,
                y = 450 + (k - 1) * 30,
                w = 478,
                h = 30,
                size = 12,
                align = "UpperLeft",
                wrap = true,
            })
        end
        A._heading(xml, "THE AGENT'S VIEW", 516, 16, 200)
        A._text(xml, {
            id = "engineAnalyserAgentState",
            x = 216,
            y = 516,
            w = 288,
            h = 18,
            size = 11,
            color = C.muted,
            align = "MiddleRight",
        })
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="16 -536" width="488" height="94"'
                .. ' color="#171318">'
        )
        xml[#xml + 1] =
            f('<Panel raycastTarget="false" rectAlignment="MiddleLeft" width="3" height="94" color="%s" />', C.blue)
        xml[#xml + 1] = "</Panel>"
        A._text(xml, {
            id = "engineAnalyserAgentComment",
            text = A.NO_AGENT,
            x = 26,
            y = 538,
            w = 474,
            h = 50,
            size = 12,
            color = C.muted,
            align = "UpperLeft",
            wrap = true,
        })
        A._text(xml, {
            id = "engineAnalyserSwaps",
            text = A.NO_SWAPS,
            x = 26,
            y = 589,
            w = 474,
            h = 40,
            size = 11,
            color = C.muted,
            align = "UpperLeft",
            wrap = true,
        })
        xml[#xml + 1] = "</Panel>"
        -- the buttons (S391: inert until your deck is loaded; S395: A._paint_actions)
        A._button(xml, {
            id = "engineAnalyserAction_3",
            handler = "onAnalyserAction_3",
            text = A.ACTIONS[3],
            x = 16,
            y = 636,
            w = 160,
            h = 30,
        })
        A._text(xml, {
            id = "engineAnalyserApplyWhy",
            text = A.NO_SWAPS,
            x = 184,
            y = 636,
            w = 320,
            h = 30,
            size = 11,
            color = C.muted,
            wrap = true,
        })
        for n = 1, 2 do
            A._button(xml, {
                id = (n == 1) and "engineAnalyserAction_1" or "engineAnalyserAction_2",
                handler = "onAnalyserAction_" .. n,
                text = A.ACTIONS[n],
                x = (n == 1) and 16 or 268,
                y = 672,
                w = 236,
                h = 34,
                size = 14,
                gold = true,
            })
        end
        A._text(xml, {
            id = "engineAnalyserStatus",
            x = 16,
            y = 710,
            w = 488,
            h = 38,
            color = C.muted,
            wrap = true,
        })
        A._pool_xml(xml)
        xml[#xml + 1] = "</Panel>"
    end

    ---S395: the pool, over the analysis column in build mode (declared hidden): a rank's cards the Seeker may play,
    ---POOL_SLOTS pre-declared at the wall's card size, each with a copies badge and a magnifier, and the pager.
    function A._pool_xml(xml)
        local C = DecksUI.COLOR
        local f = string.format
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserPool" active="false" rectAlignment="UpperLeft" offsetXY="1 -1" width="%d"'
                .. ' height="%d" color="%s">',
            A.COL_W.mid - 2,
            A.COL_H - 2,
            C.half
        )
        A._text(xml, { text = "ADD CARDS", x = 15, y = 11, w = 488, h = 26, size = 17, bold = true, color = C.gold })
        A._text(xml, { id = "engineAnalyserPoolHead", x = 15, y = 37, w = 488, h = 20, size = 13, bold = true })
        A._text(xml, {
            id = "engineAnalyserPoolHint",
            text = "Pick a Seeker, then click the + in one of your deck's rows.",
            x = 15,
            y = 59,
            w = 488,
            h = 20,
            size = 11,
            color = C.muted,
        })
        for j = 1, A.POOL_SLOTS do
            local col = (j - 1) % A.POOL_COLS
            local row = math.floor((j - 1) / A.POOL_COLS)
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserPool_%d" active="false" onMouseEnter="onAnalyserPoolHover"'
                    .. ' onMouseExit="onAnalyserPoolHoverEnd" onClick="onAnalyserPoolClick" rectAlignment="UpperLeft"'
                    .. ' offsetXY="%d -%d" width="%d" height="%d" color="#2A2224">',
                j,
                A.POOL_X - 1 + col * (A.CARD_W + A.CARD_GAP),
                A.POOL_Y - 1 + row * (A.CARD_H + A.CARD_GAP),
                A.CARD_W,
                A.CARD_H
            )
            xml[#xml + 1] = f(
                '<Mask raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="#FFFFFF"'
                    .. ' showMaskGraphic="false">',
                A.CARD_W,
                A.CARD_H
            )
            xml[#xml + 1] = f(
                '<Image id="engineAnalyserPoolImg_%d" raycastTarget="false" image="engineSeekerTile_custom"'
                    .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" />',
                j,
                A.CARD_W,
                A.CARD_H
            )
            xml[#xml + 1] = "</Mask>"
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserPoolEdge_%d" raycastTarget="false" rectAlignment="LowerCenter" width="%d"'
                    .. ' height="4" color="%s" />',
                j,
                A.CARD_W,
                C.frame
            )
            xml[#xml + 1] = '<Panel raycastTarget="false" rectAlignment="UpperLeft" offsetXY="2 -2" width="24"'
                .. ' height="15" color="#141012CC">'
            xml[#xml + 1] = f(
                '<Text id="engineAnalyserPoolN_%d" raycastTarget="false" text="" fontSize="11" fontStyle="Bold"'
                    .. ' color="%s" alignment="MiddleCenter" />',
                j,
                C.gold
            )
            xml[#xml + 1] = "</Panel>"
            xml[#xml + 1] = f(
                '<Image raycastTarget="false" image="%s" preserveAspect="true" rectAlignment="UpperLeft"'
                    .. ' offsetXY="%d -%d" width="%d" height="%d" />',
                DecksUI.MAG_URL,
                A.POOL_MAG_X,
                A.POOL_MAG_Y,
                A.POOL_MAG,
                A.POOL_MAG
            )
            xml[#xml + 1] = f(
                '<Button id="engineAnalyserPoolZoom_%d" onClick="onAnalyserPoolZoom" text="" tooltip="Show full size"'
                    .. ' rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d"'
                    .. ' colors="#00000000|#FFFFFF22|#FFFFFF44|#00000000" />',
                j,
                A.POOL_MAG_X,
                A.POOL_MAG_Y,
                A.POOL_MAG,
                A.POOL_MAG
            )
            xml[#xml + 1] = "</Panel>"
        end
        -- the pager (shown when a rank's pool has more cards than the slots)
        xml[#xml + 1] = f(
            '<Button id="engineAnalyserPoolPrev" active="false" onClick="onAnalyserPoolPrev" text="&lt;"'
                .. ' rectAlignment="UpperLeft" offsetXY="17 -%d" width="60" height="26" fontSize="16"'
                .. ' fontStyle="Bold" textColor="%s" colors="#4A4446|#5A5456|#3A3436|#4A444666" />',
            A.POOL_PAGER_Y,
            C.gold
        )
        A._text(xml, {
            id = "engineAnalyserPoolPage",
            x = 85,
            y = A.POOL_PAGER_Y,
            w = 348,
            h = 26,
            size = 12,
            color = C.muted,
            align = "MiddleCenter",
        })
        xml[#xml + 1] = f(
            '<Button id="engineAnalyserPoolNext" active="false" onClick="onAnalyserPoolNext" text="&gt;"'
                .. ' rectAlignment="UpperLeft" offsetXY="441 -%d" width="60" height="26" fontSize="16"'
                .. ' fontStyle="Bold" textColor="%s" colors="#4A4446|#5A5456|#3A3436|#4A444666" />',
            A.POOL_PAGER_Y,
            C.gold
        )
        xml[#xml + 1] = "</Panel>"
    end

    ---The whole panel's XML: hidden until AnalyserUI.open. ASCII only.
    ---@return string
    function A.get_xml()
        local C = DecksUI.COLOR
        local f = string.format
        local xml = {}
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserPanel" active="false" rectAlignment="MiddleCenter" offsetXY="0 20" width="%d"'
                .. ' height="%d" color="%s">',
            A.PANEL_W,
            A.PANEL_H,
            C.frame
        )
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
            A.PANEL_W - 4,
            A.PANEL_H - 4,
            C.panel
        )
        xml[#xml + 1] = f(
            '<Text id="engineAnalyserTitle" raycastTarget="false" text="DECK WORKSHOP" rectAlignment="UpperCenter"'
                .. ' offsetXY="0 -12" width="900" height="40" fontSize="26" fontStyle="Bold" color="%s"'
                .. ' alignment="MiddleCenter" />',
            C.gold
        )
        xml[#xml + 1] = f(
            '<Button id="engineAnalyserBack" onClick="onAnalyserBack" text="Back" rectAlignment="UpperLeft"'
                .. ' offsetXY="16 -14" width="110" height="36" textColor="%s"'
                .. ' colors="#4A4446|#5E5759|#3A3537|#4A444688" fontStyle="Bold" fontSize="17" />',
            C.text
        )
        A._side_xml(xml, "mine")
        A._mid_xml(xml)
        A._side_xml(xml, "counter")
        -- the enlarged card, one per viewer (DecksUI's)
        -- (S386) the lifted card and its magnifier first, so the full-size card draws over them
        for _, viewer in ipairs({ "Red", "Blue", "All" }) do
            DecksUI.lift_panel_xml(
                xml,
                A.PREFIX,
                viewer,
                math.floor(A.CARD_W * DecksUI.LIFT_SCALE + 0.5),
                math.floor(A.CARD_H * DecksUI.LIFT_SCALE + 0.5)
            )
        end
        for _, viewer in ipairs({ "Red", "Blue", "All" }) do
            DecksUI.big_panel_xml(xml, A.PREFIX, viewer, DecksUI.BIG_W, DecksUI.BIG_H)
        end
        xml[#xml + 1] = "</Panel>"
        A._wait_xml(xml)
        return table.concat(xml, "\n")
    end

    ---S356: the card a LOAD shows while TTS 2.0 holds its request for the Permissions prompt (A._show_wait): the
    ---Decks screen's card (DecksUI.wait_card_xml: the same size, texts and look), under the ids engineAnalyserWait*,
    ---its button "Back to workshop" (onAnalyserWaitBack; S383: players know the screen as the Deck Workshop). Beside
    ---the analyser panel, not inside it (it shows while that panel is hidden; main.lua adds A.get_xml() at the engine
    ---document's top level). For everyone.
    function A._wait_xml(xml)
        if not DecksUI.wait_card_xml then
            return
        end
        -- (S383: DecksUI's one builder, with the Decks card's texts, rather than a copy of its XML edited by gsub)
        DecksUI.wait_card_xml(xml, {
            id = A.WAIT_ID,
            title = DecksUI.WAIT_TEXT.title,
            line = DecksUI.WAIT_TEXT.line,
            note = DecksUI.WAIT_TEXT.note,
            back_text = "Back to workshop",
            back_handler = "onAnalyserWaitBack",
        })
    end

    -- =================================================================
    -- Painting
    -- =================================================================

    -- (owner, 2026-12-29) the counter column's badge row: the Decks screen's (DecksUI.badge_row), its own groups and
    -- hover texts. Every (group, badge) is declared once with its text (a tooltip written at run time never shows).
    A.BADGE_GROUPS = { "deck", "tuned", "style" }
    A.BADGES = { deck = { "mstats", "mgg" }, tuned = { "malelab", "agent" }, style = { "strategist", "base" } }
    A.BADGE_TIP = {
        deck_mstats = "Deck: a Malediction Stats list, not tuned to your deck",
        deck_mgg = "Deck: a top-ranked malediction.gg list, not tuned to your deck",
        tuned_malelab = "Male Lab pick: tuned by Male Lab on AI vs AI games",
        tuned_agent = "Adapted to your deck by the agent",
        style_strategist = "Hard plays it as: Strategist - plans before the game and keeps notes",
        style_base = "Hard plays it as: Base - plays from the board",
    }

    ---The counter column's badge row, as DecksUI._badges_xml and DecksUI._paint_badges take it.
    function A.badge_row()
        local glyphs = {}
        for k, v in pairs(DecksUI.BADGE_GLYPH) do
            glyphs[k] = v
        end
        glyphs.agent = "AI"
        return {
            prefix = A.PREFIX,
            cap = A.CAPS.counter,
            y = A.BADGE_Y,
            x = 14,
            w = A.COUNTER_OF_X - 14,
            size = A.BADGE_SIZE,
            groups = A.BADGE_GROUPS,
            badges = A.BADGES,
            tips = A.BADGE_TIP,
            glyphs = glyphs,
            images = { agent = "engineMenu_badge_strategist" },
            hover = false,
            left = true,
        }
    end

    ---(owner, 2026-12-29) the style the Hard opponent plays the counter deck shown with in a test game. S409: THE
    ---table is DecksUI.counter_style, which WorkshopPlay.preset_of sends too: "mstats" (a Malediction Stats list, or
    ---a counter built on one), "malelab" (a top-ranked list that is the Male Lab pick, or built on one), "strategist"
    ---(a counter built on another top-ranked list), "official" (Base: a top-ranked list that is not the pick). nil:
    ---none shown.
    function A.hard_style()
        return DecksUI.counter_style(A.counter_for_play())
    end

    ---The badges of the counter deck shown (`c` = A.choice_of("counter")): { { group, key }... }. Deck: its source
    ---(the built counter: the list it started from); Tuned: the Male Lab pick, or the agent's adaptation; Play style:
    ---how Hard plays it (A.hard_style).
    function A._counter_badges(c)
        local out = {}
        if not c then
            return out
        end
        local DECK = { community = "mstats", ranked = "mgg" }
        if c.kind == "built" then
            local b = A.built_counter or {}
            if DECK[b.based_kind] then
                out[#out + 1] = { "deck", DECK[b.based_kind] }
            end
            out[#out + 1] = { "tuned", "agent" }
        elseif DECK[c.kind] then
            out[#out + 1] = { "deck", DECK[c.kind] }
            if A._is_pick(A.sides.counter, c.kind) then
                out[#out + 1] = { "tuned", "malelab" }
            end
        end
        local style = A.hard_style()
        if style then
            out[#out + 1] = { "style", (style == "official") and "base" or "strategist" }
        end
        return out
    end

    function A._hint_of(side)
        local c = A.choice_of(side)
        if c.kind == "none" then
            return "your own deck: by its malediction.gg link, or built here"
        end
        if c.kind == "custom" then
            return c.built and "custom deck, built here" or "custom deck, imported"
        end
        -- (owner, 2026-12-29) the counter column's line under its title is the deck's readable title only: where it
        -- comes from, whether it is the Male Lab pick, how Hard plays it and that it is not tuned to your deck are the
        -- icons', the header words' and the badges' (A._counter_badges); a long title is cut to fit the line
        if c.kind == "built" then
            local b = A.built_counter or {}
            if type(b.based_title) == "string" and b.based_title ~= "" then
                return A._fit_hint("Built from ", b.based_title, "")
            end
            return "Built by the agent"
        end
        if c.kind == "community" or c.kind == "ranked" then
            -- (fix round) the readable title, never the list's id
            return A._fit_hint("", tostring(c.title or c.name), "")
        end
        return "box deck"
    end

    ---(owner, 2026-12-29) `head .. title .. tail` in at most A.HINT_MAX characters: the title is cut ("...") when the
    ---whole would not fit.
    function A._fit_hint(head, title, tail)
        local room = A.HINT_MAX - #head - #tail
        if #title > room then
            local cut = title:sub(1, math.max(room - 3, 1))
            -- (never half a UTF-8 character: a ranked list's own name may hold one)
            cut = cut:gsub("[\192-\255][\128-\191]*$", "")
            title = cut .. "..."
        end
        return head .. title .. tail
    end

    ---S390: a column's new deck closes its open zooms (a full-size card stays open after its card is left).
    function A._set_entries(side, s, entries)
        if not DecksUI.same_entries(s.entries, entries) then
            DecksUI.zoom_drop_side(A, A.PREFIX, side)
        end
        s.entries = entries
    end

    ---S391: a column before your deck is loaded: a neutral head, no wall, the one line where the wall would be;
    ---the counter's icons greyed and inert.
    function A._paint_empty(side)
        local cap = A.CAPS[side]
        A._paint("engineAnalyserPortrait_" .. cap, "image", "engineSeekerTile_custom")
        A._paint("engineAnalyserName_" .. cap, "text", (side == "mine") and "YOUR DECK" or "COUNTER DECK")
        A._paint("engineAnalyserHint_" .. cap, "text", (side == "mine") and A._hint_of("mine") or "")
        if side == "counter" then
            A._paint("engineAnalyserCounterInfo", "active", "false")
            A._paint("engineAnalyserAction_4", "active", "false")
            for n = 1, 3 do
                DecksUI.paint_icon_slot(A.PREFIX, cap, n, A.ICONS.counter[n], false, false)
            end
            A._paint("engineAnalyserStatus_" .. cap, "text", "")
            DecksUI._paint_badges("counter", {}, A.badge_row())
        end
        DecksUI.paint_wall_slots(A.PREFIX, cap, {}, A.SLOTS, A.CARD_W, A.CARD_H)
        A._paint("engineAnalyserCount_" .. cap, "text", "")
    end

    ---S395: the counter column's source line, why lines and place in the candidates.
    function A._paint_counter_info(c)
        A._paint("engineAnalyserCounterInfo", "active", "true")
        A._paint("engineAnalyserAction_4", "active", "true")
        DecksUI._paint_badges("counter", A._counter_badges(c), A.badge_row())
        local why = {}
        for i = 1, math.min(3, #(c.why or {})) do
            why[i] = DecksUI.plain(c.why[i], 120)
        end
        A._paint("engineAnalyserWhy", "text", table.concat(why, "\n"))
        local n = #(A._cands or {})
        local line = ""
        if c.kind == "built" then
            line = "The agent's counter"
        elseif n > 0 and c.own then
            -- (fix round) only the candidate's own list has a place among the candidates
            line = "Counter " .. (A.counter_skip % n + 1) .. " of " .. n .. " (best first)"
        end
        A._paint("engineAnalyserCounterOf", "text", line)
    end

    function A._paint_side(side)
        local s = A.sides[side]
        local cap = A.CAPS[side]
        if side == "counter" and (not s or not A.loaded()) then
            A._paint_empty("counter")
            A._paint("engineAnalyserEmpty_Counter", "active", "true")
            return
        end
        if not s then
            return
        end
        local c = A.choice_of(side)
        local owner = (side == "mine") and A.private_owner() or nil
        if side == "mine" then
            A._paint_mode()
            A._paint("engineAnalyserCustom", "visibility", owner or "")
            A._paint("engineAnalyserStatus_" .. cap, "text", DecksUI.plain(s.status or ""))
            A._paint("engineAnalyserEdit", "active", (A.mode == "link" and c.kind ~= "none") and "true" or "false")
            A._paint("engineAnalyserEdit", "visibility", owner or "")
            if A.mode == "build" then
                -- (the builder is painted by A._paint_mode; the link view's parts are only hidden, never changed)
                A._paint("engineAnalyserEmpty_Mine", "active", "false")
                A._paint("engineAnalyserHidden_Mine", "active", "false")
                return
            end
            A._paint("engineAnalyserEmpty_Mine", "active", c.kind == "none" and "true" or "false")
            if c.kind == "none" then
                A._set_entries(side, s, {})
                A._paint_empty("mine")
                A._paint("engineAnalyserWall_" .. cap, "visibility", "")
                A._paint("engineAnalyserHidden_Mine", "active", "false")
                return
            end
        else
            A._paint("engineAnalyserEmpty_Counter", "active", "false")
            A._paint_counter_info(c)
            local picked = A.picked_icon(side)
            for n = 1, 3 do
                local key = A.ICONS[side][n]
                local on = A.icon_available(side, key)
                local look, on_text, off_text = A._slot_look(s, key)
                DecksUI.paint_icon_slot(A.PREFIX, cap, n, look, on, picked == key, off_text, on_text)
            end
            -- (a repaint puts the picture back at its size: the pulse's step is written again)
            if A._pulse_on then
                A._paint_pulse(A.PULSE[A._pulse_step] or 1)
            end
        end
        A._paint("engineAnalyserPortrait_" .. cap, "image", "engineSeekerPortrait_" .. tostring(c.seeker))
        A._paint(
            "engineAnalyserName_" .. cap,
            "text",
            ((side == "mine") and "YOUR DECK - " or "COUNTER DECK - ") .. DecksUI.short_upper(c.seeker)
        )
        A._paint("engineAnalyserHint_" .. cap, "text", A._hint_of(side))
        A._set_entries(side, s, c.entries)
        DecksUI.paint_wall_slots(A.PREFIX, cap, c.entries, A.SLOTS, A.CARD_W, A.CARD_H)
        if side == "mine" then
            A._paint("engineAnalyserWall_" .. cap, "visibility", owner or "")
            if owner then
                A._paint("engineAnalyserHidden_Mine", "visibility", A._others(owner))
                A._paint("engineAnalyserHidden_Mine", "active", "true")
            else
                A._paint("engineAnalyserHidden_Mine", "active", "false")
                A._paint("engineAnalyserHidden_Mine", "visibility", "")
            end
        end
        A._paint("engineAnalyserCount_" .. cap, "text", DecksUI.count_line(c.entries, owner ~= nil, A.SLOTS))
        if side ~= "mine" then
            A._paint("engineAnalyserStatus_" .. cap, "text", DecksUI.plain(s.status or ""))
        end
    end

    ---S391: your column's way (A.mode): the two buttons, and the link view's parts or the builder shown. S395: in
    ---build mode the pool covers the analysis column.
    function A._paint_mode()
        local C = DecksUI.COLOR
        local build = A.mode == "build"
        for n, mode in ipairs(A.MODES) do
            local on = A.mode == mode
            A._paint(
                "engineAnalyserMode_" .. n,
                "colors",
                on and (C.gold .. "|#FFD97A|#C9A23A|#F0C85A66") or "#2A2224|#3A3034|#1E1A1C|#2A2224"
            )
            A._paint("engineAnalyserMode_" .. n, "textColor", on and "#1A1410" or C.text)
        end
        local real = build and "false" or "true"
        A._paint("engineAnalyserCustom", "active", real)
        -- (built from the column's cap, as these ids are declared)
        local cap = A.CAPS.mine
        A._paint("engineAnalyserStatus_" .. cap, "active", real)
        A._paint("engineAnalyserCount_" .. cap, "active", real)
        A._paint("engineAnalyserWall_" .. cap, "active", real)
        A._paint("engineAnalyserBuild", "active", build and "true" or "false")
        A._paint("engineAnalyserPool", "active", build and "true" or "false")
        if build then
            A._paint_build()
            A._paint_pool()
        end
    end

    ---Every seat colour but `owner`, "|"-joined (an XmlUI visibility list).
    function A._others(owner)
        local out = {}
        for _, col in ipairs(DecksUI.ALL_COLORS) do
            if col ~= owner then
                out[#out + 1] = col
            end
        end
        return table.concat(out, "|")
    end

    ---S395: the builder's rows from A.build: the Seeker row's ring, the head and status lines, each rank's label, its
    ---tiles (shared slots, wrapping at BT_COLS) and its one "+" after the last tile (hidden when the row can take no
    ---more), USE THIS DECK (live only when WorkshopBuild.check passes).
    function A._paint_build()
        local C = DecksUI.COLOR
        local b = A.build
        local owner = A.private_owner()
        A._paint("engineAnalyserBuild", "visibility", owner or "")
        for i, key in ipairs(A.SEEKERS) do
            A._paint("engineAnalyserSeekerRing_" .. i, "color", (key == b.seeker) and C.gold or C.frame)
        end
        A._paint(
            "engineAnalyserBuildHead",
            "text",
            b.seeker and ("Building a deck for " .. DecksUI.seeker_name(b.seeker)) or "Pick the Seeker for your deck"
        )
        A._paint("engineAnalyserBuildCount", "text", DecksUI.plain(b.note or A._wb().status(b.seeker, b.cards)))
        local entries = DeckBuild.entries(b.cards)
        local y = A.BUILD_Y
        local k = 0
        A._tiles = {}
        for r, rank in ipairs(A.build_ranks()) do
            A._paint("engineAnalyserRowLabel_" .. r, "offsetXY", string.format("14 -%d", y))
            local row = {}
            for _, e in ipairs(entries) do
                if A._wb().rank_of(e.name) == rank.key then
                    row[#row + 1] = e
                end
            end
            local plus = A._wb().can_add(b.cards, b.seeker, rank.key)
            local spots = #row + (plus and 1 or 0)
            for p = 1, spots do
                local col = (p - 1) % A.BT_COLS
                local line = math.floor((p - 1) / A.BT_COLS)
                local x = 14 + col * (A.BT_W + A.BT_GAP)
                local ty = y + 20 + line * (A.BT_H + A.BT_GAP)
                local off = string.format("%d -%d", x, ty)
                local e = row[p]
                if e and k < A.BT_SLOTS then
                    k = k + 1
                    local face = e.face or { url = DeckBuild.CARD_BACK_URL, cols = 1, rows = 1, cell = 0 }
                    local iw, ih, ioff = DecksUI.mask_attrs(face, A.BT_W, A.BT_H)
                    local id = "engineAnalyserTile_" .. k
                    A._paint(id, "offsetXY", off)
                    A._paint("engineAnalyserTileImg_" .. k, "image", face.url)
                    A._paint("engineAnalyserTileImg_" .. k, "width", iw)
                    A._paint("engineAnalyserTileImg_" .. k, "height", ih)
                    A._paint("engineAnalyserTileImg_" .. k, "offsetXY", ioff)
                    A._paint("engineAnalyserTileN_" .. k, "text", tostring(e.count))
                    A._paint(id, "active", "true")
                    A._tiles[k] = { entry = e, x = x, y = ty }
                elseif not e then
                    A._paint("engineAnalyserPlus_" .. r, "offsetXY", off)
                    A._paint("engineAnalyserPlus_" .. r, "outline", (b.rank == rank.key) and C.gold or C.frame)
                end
            end
            A._paint("engineAnalyserPlus_" .. r, "active", plus and "true" or "false")
            local lines = math.max(1, math.ceil(spots / A.BT_COLS))
            y = y + 20 + lines * (A.BT_H + A.BT_GAP) + A.BT_ROW_GAP
        end
        for j = k + 1, A.BT_SLOTS do
            A._paint("engineAnalyserTile_" .. j, "active", "false")
        end
        local ok = A._wb().check(b.seeker, b.cards)
        A._paint("engineAnalyserUseDeck", "interactable", ok and "true" or "false")
        A._paint(
            "engineAnalyserUseDeck",
            "colors",
            ok and (C.gold .. "|#FFD97A|#C9A23A|#F0C85A66") or "#2A2426|#2A2426|#2A2426|#2A2426"
        )
        A._paint("engineAnalyserUseDeck", "textColor", ok and "#1A1410" or C.dim)
    end

    ---S395: the rank's pool on the page shown (A.build.rank / page), or nothing before a "+" was clicked.
    function A._pool_page_rows()
        local b = A.build
        if not (b.rank and b.seeker) then
            return {}, 0, 1
        end
        local pool = A._wb().pool(b.seeker, b.rank)
        local pages = math.max(1, math.ceil(#pool / A.POOL_SLOTS))
        b.page = math.max(1, math.min(b.page or 1, pages))
        local rows = {}
        for j = 1, A.POOL_SLOTS do
            rows[j] = pool[(b.page - 1) * A.POOL_SLOTS + j]
        end
        return rows, #pool, pages
    end

    ---S395: the pool column: its head and hint, the page's cards with their copies in the deck, the pager.
    function A._paint_pool()
        local C = DecksUI.COLOR
        local b = A.build
        local rows, n, pages = A._pool_page_rows()
        local head = ""
        if b.rank and b.seeker then
            local cap = DeckBuild.COPY_LIMIT[b.rank]
            head = b.rank:sub(1, 1):upper()
                .. b.rank:sub(2)
                .. " cards "
                .. DecksUI.seeker_name(b.seeker)
                .. " may use: "
                .. n
                .. " (max "
                .. cap
                .. ((cap == 1) and " copy" or " copies")
                .. " each)"
        end
        A._paint("engineAnalyserPoolHead", "text", head)
        A._paint(
            "engineAnalyserPoolHint",
            "text",
            (b.rank and b.seeker) and "Click a card to add one copy; its magnifier shows it full size."
                or "Pick a Seeker, then click the + in one of your deck's rows."
        )
        A._pool_rows = {}
        for j = 1, A.POOL_SLOTS do
            local e = rows[j]
            local id = "engineAnalyserPool_" .. j
            if e then
                A._pool_rows[j] = e
                local face = e.face or { url = DeckBuild.CARD_BACK_URL, cols = 1, rows = 1, cell = 0 }
                local iw, ih, off = DecksUI.mask_attrs(face, A.CARD_W, A.CARD_H)
                A._paint("engineAnalyserPoolImg_" .. j, "image", face.url)
                A._paint("engineAnalyserPoolImg_" .. j, "width", iw)
                A._paint("engineAnalyserPoolImg_" .. j, "height", ih)
                A._paint("engineAnalyserPoolImg_" .. j, "offsetXY", off)
                A._paint("engineAnalyserPoolEdge_" .. j, "color", DecksUI.EDGE[e.card_type] or C.frame)
                local have = b.cards[e.name] or 0
                A._paint("engineAnalyserPoolN_" .. j, "text", (have > 0) and (have .. "/" .. e.cap) or "")
                A._paint(id, "active", "true")
            else
                A._paint(id, "active", "false")
            end
        end
        local paged = pages > 1
        A._paint("engineAnalyserPoolPrev", "active", paged and "true" or "false")
        A._paint("engineAnalyserPoolNext", "active", paged and "true" or "false")
        A._paint("engineAnalyserPoolPage", "text", paged and ("Page " .. b.page .. " of " .. pages) or "")
    end

    ---S395: the agent's view as the link stage left it, or the defaults.
    function A._agent_view()
        local a = (A.agent and A.agent.analysis) or {}
        return a
    end

    ---The deck in use's legality for a test game: nil when it may be played, else the reason.
    function A._play_refusal()
        if not A.loaded() then
            return "Load or build your deck first."
        end
        local s = A.sides.mine
        local ok, lines = A._wb().check(s.seeker, s.custom.cards)
        if not ok then
            return "Your deck breaks a deck rule: " .. tostring(lines[1])
        end
        if not A.sides.counter then
            return "There is no counter deck to play against."
        end
        return nil
    end

    ---The agent's suggested changes (a list of { out = { name, n }, in = { name, n } }), or nil.
    function A._swaps()
        local sw = A._agent_view().swaps
        if type(sw) == "table" and #sw > 0 then
            return sw
        end
        return nil
    end

    ---One swap's card and copies: { name, n } or { "name", n } (n defaults to 1).
    function A._swap_part(p)
        if type(p) ~= "table" then
            return nil, 0
        end
        local name = p.name or p[1]
        local n = tonumber(p.n or p[2] or 1) or 0
        return name, math.floor(n)
    end

    ---S391/S395: the buttons: greyed and inert until your deck is loaded; the two test games until it is legal (the
    ---reason on the status line), Apply changes until the agent suggested changes, Build another counter until there
    ---is a second candidate.
    function A._paint_actions()
        local C = DecksUI.COLOR
        local loaded = A.loaded()
        local refusal = A._play_refusal()
        local swaps = A._swaps()
        local n_cands = #(A._cands or {})
        local on = {
            loaded and refusal == nil,
            loaded and refusal == nil,
            loaded and swaps ~= nil,
            loaded and (n_cands > 1 or n_cands == 0),
        }
        for n = 1, #A.ACTIONS do
            local id = "engineAnalyserAction_" .. n
            local colors, text
            if not on[n] then
                colors, text = "#2A2426|#2A2426|#2A2426|#2A2426", C.dim
            elseif n <= 2 then
                colors, text = C.gold .. "|#FFD97A|#C9A23A|#F0C85A66", "#1A1410"
            else
                colors, text = "#4A4446|#5A5456|#3A3436|#4A444666", C.text
            end
            A._paint(id, "colors", colors)
            A._paint(id, "textColor", text)
            A._paint(id, "interactable", on[n] and "true" or "false")
        end
        if not loaded then
            return
        end
        local why = A.NO_SWAPS
        if swaps then
            why = "The agent suggests " .. #swaps .. ((#swaps == 1) and " change" or " changes") .. ": see above."
        end
        A._paint("engineAnalyserApplyWhy", "text", why)
        A._paint("engineAnalyserStatus", "text", DecksUI.plain(A._status_text or refusal or ""))
    end

    ---S395: the notes and the agent's view: WorkshopAnalysis's notes (or the agent's well / open lines when it gave
    ---them), the agent's state, comment and suggested changes.
    function A._paint_notes()
        local an = A.analysis or {}
        local notes = an.notes or {}
        local ag = A._agent_view()
        local agent_well = type(ag.well) == "table" and #ag.well > 0
        local agent_open = type(ag.open) == "table" and #ag.open > 0
        local well = agent_well and ag.well or notes.well or {}
        local open = agent_open and ag.open or notes.open or {}
        A._paint("engineAnalyserWellHead", "text", "WHAT THIS DECK DOES WELL" .. (agent_well and " (the agent)" or ""))
        A._paint("engineAnalyserOpenHead", "text", "WHERE IT IS OPEN" .. (agent_open and " (the agent)" or ""))
        for k = 1, 2 do
            A._paint(
                "engineAnalyserWell_" .. k,
                "text",
                DecksUI.plain(well[k] or ((k == 1) and "Nothing stands out yet." or ""), 200)
            )
            A._paint(
                "engineAnalyserOpen_" .. k,
                "text",
                DecksUI.plain(open[k] or ((k == 1) and "Nothing stands out yet." or ""), 200)
            )
        end
        local comment = type(ag.comment) == "string" and ag.comment ~= "" and ag.comment or nil
        -- (S400) a long state text in the comment box while there is no comment: never cut
        local line, box = A._agent_state_texts(comment ~= nil)
        A._paint("engineAnalyserAgentState", "text", line)
        A._paint(
            "engineAnalyserAgentComment",
            "text",
            comment and DecksUI.plain(comment, 300) or ((box ~= "") and box or A.NO_AGENT)
        )
        A._paint("engineAnalyserAgentComment", "color", comment and DecksUI.COLOR.text or DecksUI.COLOR.muted)
        local swaps = A._swaps()
        local text = A.NO_SWAPS
        if swaps then
            local parts = {}
            for _, sw in ipairs(swaps) do
                local on, nn = A._swap_part(sw.out)
                local inn, ni = A._swap_part(sw["in"])
                parts[#parts + 1] = "out " .. nn .. " " .. tostring(on) .. ", in " .. ni .. " " .. tostring(inn)
            end
            text = "Suggested changes: " .. table.concat(parts, "; ")
        end
        A._paint("engineAnalyserSwaps", "text", DecksUI.plain(text, 400))
        A._paint("engineAnalyserSwaps", "color", swaps and DecksUI.COLOR.text or DecksUI.COLOR.muted)
    end

    ---The analysis column from your deck (S391: one line until your deck is loaded).
    function A._paint_analysis()
        local c = A.choice_of("mine")
        if not c then
            return
        end
        A._paint_actions()
        local on = A.loaded()
        A._paint("engineAnalyserMidEmpty", "active", on and "false" or "true")
        A._paint("engineAnalyserMidSub", "active", on and "true" or "false")
        A._paint("engineAnalyserNotes", "active", on and "true" or "false")
        A._paint("engineAnalyserNumbers", "active", on and "true" or "false")
        if not on then
            A._paint("engineAnalyserNumbersHidden", "active", "false")
            return nil
        end
        local owner = A.private_owner()
        A._paint("engineAnalyserNumbers", "visibility", owner or "")
        A._paint("engineAnalyserNotes", "visibility", owner or "")
        if owner then
            A._paint("engineAnalyserNumbersHidden", "visibility", A._others(owner))
            A._paint("engineAnalyserNumbersHidden", "active", "true")
        else
            A._paint("engineAnalyserNumbersHidden", "active", "false")
            A._paint("engineAnalyserNumbersHidden", "visibility", "")
        end
        local st = A.stats(c.entries)
        A._paint(
            "engineAnalyserDeckLine",
            "text",
            "Your deck: "
                .. DecksUI.seeker_name(c.seeker)
                .. ", "
                .. tostring(c.name)
                .. (c.built and " (built here)" or "")
                .. ", "
                .. st.total
                .. " cards"
        )
        for k, t in ipairs(A.TYPES) do
            local n = st.types[t.key]
            local w = (st.total > 0) and math.floor(A.TRACK_W * n / st.total) or 0
            A._paint("engineAnalyserTypeFill_" .. k, "width", tostring(w))
            A._paint("engineAnalyserTypeN_" .. k, "text", tostring(n))
        end
        local top = 0
        for i = 1, A.CURVE do
            top = math.max(top, st.curve[i])
        end
        for i = 1, A.CURVE do
            local n = st.curve[i]
            local h = (n > 0 and top > 0) and math.max(4, math.floor(A.BAR_MAX * n / top)) or 0
            local x = (i - 1) * A.BAR_STEP
            A._paint("engineAnalyserBar_" .. i, "height", tostring(h))
            A._paint("engineAnalyserBar_" .. i, "active", (n > 0) and "true" or "false")
            A._paint("engineAnalyserBarN_" .. i, "text", (n > 0) and tostring(n) or "")
            A._paint("engineAnalyserBarN_" .. i, "offsetXY", string.format("%d %d", x, 18 + h))
        end
        local lines = (A.analysis and A.analysis.lines) or {}
        for k = 1, A.LINES do
            A._paint("engineAnalyserLine_" .. k, "text", DecksUI.plain(lines[k] or "", 90))
        end
        A._paint_notes()
        return st
    end

    ---Paint everything.
    function A.paint()
        A._paint_side("mine")
        A._paint_side("counter")
        A._paint_analysis()
    end

    ---The seat map changed (lua/ui.lua): a private custom deck follows hot seat <-> online.
    ---@return boolean repainted
    function A.repaint()
        if not A.is_open then
            return false
        end
        A.paint()
        return true
    end

    -- =================================================================
    -- Open, close, the menu card
    -- =================================================================

    ---The menu card: the connector pairing first (AgentLink purpose "analysis"; paired, AgentLink calls A.open), or
    ---the analyser at once when this session is already paired (or there is no AgentLink at all).
    ---@param color string|nil the clicking colour
    ---@return string what "open" | "pairing"
    function A.start(color)
        local link = rawget(_G, "AgentLink")
        if link and link.paired and link.paired() then
            A.open(color)
            return "open"
        end
        if link and link.open_panel then
            link.open_panel("analysis", color)
            return "pairing"
        end
        A.open(color)
        return "open"
    end

    ---(Fix round) is the agent's answer for the deck in use held (its analysis, or a "done" with a counter only)?
    function A._agent_held()
        return A.loaded() and type(A.agent) == "table" and (A.agent.answered == true or A.agent.analysis ~= nil)
    end

    ---Show the analyser over the main menu (which steps aside). The session's last deck and build list are kept
    ---(S391: none loaded yet, the empty state); it opens on the link import.
    function A.open(_color)
        if not A.sides.mine then
            A.sides.mine = A._empty_mine()
        end
        A.mode = "link"
        A.is_open = true
        A.big_shown = {}
        A.zoom = {}
        -- (S356) a wait card still up goes; the panel is shown below
        A._clear_wait()
        -- (S410) an older probe timer does nothing; the probe card may show again
        A._probe_gen = A._probe_gen + 1
        A._probe_backed = false
        DecksUI._forget()
        A._status_text = nil
        A._paint("engineAnalyserStatus", "text", "")
        A.paint()
        if UI_Engine and UI_Engine.menu_set_attr then
            UI_Engine.menu_set_attr("engineLanding", "active", "false")
        end
        A._set(A.PANEL_ID, "active", "true")
        -- (S410) it opens on the link import: find out now whether the deck builder's permission is pending
        A._probe_open()
        -- (S400) a deck in use from before: the agent is asked about it (never while no deck is in use). Fix round: not
        -- when its answer for this deck is still held (A.agent goes with every change of the deck in use)
        if not A._agent_held() then
            A._link_ask()
        end
        return true
    end

    ---Take the analyser down. `keep_menu`: the main menu is not brought back (a menu change of its own,
    ---UI_Engine.set_vs_bot_menu, is under way); else it comes back on its home page.
    function A.close(keep_menu)
        A._hide_big()
        A._clear_wait()
        -- (S410) a probe timer still armed does nothing
        A._probe_gen = A._probe_gen + 1
        -- (S400) the link's request goes with the screen
        A._link_cancel()
        A.is_open = false
        A._set(A.PANEL_ID, "active", "false")
        if not keep_menu and UI_Engine and UI_Engine.landing_open then
            if UI_Engine.menu_set_attr then
                UI_Engine.menu_set_attr("engineLanding", "active", "true")
            end
            if UI_Engine.landing_page then
                UI_Engine.landing_page("home")
            end
        end
    end

    ---BACK: to the main menu.
    function A.back()
        if not A.is_open then
            return false
        end
        A.close(false)
        return true
    end

    ---S395: forget the session's Workshop state (a fresh screen: no deck, an empty build list). For specs.
    function A.reset()
        A.sides = {}
        A.build = { seeker = nil, cards = {}, rank = nil, page = 1 }
        A.analysis = nil
        A.agent = {}
        A.built_counter = nil
        A.counter_skip = 0
        A._cands = nil
        A._status_text = nil
        A._tiles = {}
        A._pool_rows = {}
        A._ask = nil
        A._why_memo = nil
        A._load = nil
        -- (owner, 2026-12-29) no pulse; a timer still armed belongs to an older generation and does nothing
        A._pulse_on = false
        A._pulse_gen = A._pulse_gen + 1
        A._pulse_step = 1
        -- (for specs: their Wait mock dropped any timer still waiting)
        A._pulse_armed = false
    end

    -- =================================================================
    -- Choices
    -- =================================================================

    ---S391: your column's way to a deck: "link" (the link import and the deck in use) or "build" (the builder).
    ---Switching shows one and hides the other; nothing of either changes. Another colour may not switch while your
    ---deck is private to you (A.may_change).
    ---@return boolean changed
    function A.set_mode(mode, color)
        if not A.is_open or not A.MODE_TEXT[mode] or not A.may_change(color) then
            return false
        end
        -- (the side that goes takes its zooms with it)
        if mode == "build" then
            DecksUI.zoom_drop_side(A, A.PREFIX, "mine")
        else
            DecksUI.zoom_drop_side(A, A.PREFIX, "pool")
            DecksUI.zoom_drop_side(A, A.PREFIX, "deck")
        end
        A.mode = mode
        A._paint_side("mine")
        -- (S410) back on the link import: the probe (once per load; its card not again after Back)
        if mode == "link" then
            A._probe_open()
        end
        return true
    end

    ---S395: the builder's Seeker row: picks the Seeker whose pool the rows draw from. Cards the new Seeker may not
    ---play leave the build list, and the status line says how many copies went.
    ---@return boolean picked
    function A.pick_build_seeker(i, color)
        local key = A.SEEKERS[i]
        if not A.is_open or A.mode ~= "build" or not key or not A.may_change(color) then
            return false
        end
        local b = A.build
        local dropped = 0
        if b.seeker ~= key then
            for name, n in pairs(DeckBuild.copy_cards(b.cards)) do
                if not A._wb().in_pool(key, name) then
                    b.cards[name] = nil
                    dropped = dropped + n
                end
            end
            b.seeker = key
            b.page = 1
            DecksUI.zoom_drop_side(A, A.PREFIX, "pool")
            DecksUI.zoom_drop_side(A, A.PREFIX, "deck")
        end
        b.note = nil
        if dropped > 0 then
            b.note = A._wb().status(key, b.cards)
                .. ". "
                .. dropped
                .. ((dropped == 1) and " copy" or " copies")
                .. " "
                .. DecksUI.seeker_name(key)
                .. " may not play left the deck."
        end
        A._paint_build()
        A._paint_pool()
        return true
    end

    ---S395: a row's "+": that rank's pool in the middle column.
    ---@param r integer the row (1 basic, 2 elite, 3 unique)
    ---@return boolean shown
    function A.open_pool(r, color)
        local rank = A.build_ranks()[r]
        if not A.is_open or A.mode ~= "build" or not rank or not A.may_change(color) or not A.build.seeker then
            return false
        end
        if A.build.rank ~= rank.key then
            A.build.rank = rank.key
            A.build.page = 1
            DecksUI.zoom_drop_side(A, A.PREFIX, "pool")
        end
        A._paint_build()
        A._paint_pool()
        return true
    end

    ---S395: the pool's pager ("prev" / "next", wrapping).
    function A.pool_page(step, color)
        if not A.is_open or A.mode ~= "build" or not A.may_change(color) then
            return false
        end
        local _, _, pages = A._pool_page_rows()
        if pages <= 1 then
            return false
        end
        local p = A.build.page + ((step == "next") and 1 or -1)
        A.build.page = (p - 1) % pages + 1
        DecksUI.zoom_drop_side(A, A.PREFIX, "pool")
        A._paint_pool()
        return true
    end

    ---The slot number at the end of an element id ("engineAnalyserPool_12" -> 12), or a number as is.
    function A._slot_of(id, stem)
        if type(id) == "number" then
            return id
        end
        return tonumber(tostring(id or ""):match("^engineAnalyser" .. stem .. "_(%d+)$"))
    end

    ---A builder change: the status line (a refusal's reason, or the deck's status), the rows and the pool repainted.
    function A._build_changed(ok, why)
        A.build.note = (not ok and why) and (A._wb().status(A.build.seeker, A.build.cards) .. ". Not added: " .. why)
            or nil
        A._paint_build()
        A._paint_pool()
    end

    ---S395: a click on a pool card: one more copy in the build list (WorkshopBuild.add; a refusal's reason on the
    ---builder's status line). A right click ("-2") takes one copy out instead.
    ---@return boolean changed
    function A.pool_click(id, color, value)
        local j = A._slot_of(id, "Pool")
        local e = j and A._pool_rows[j]
        if not A.is_open or A.mode ~= "build" or not e or not A.may_change(color) then
            return false
        end
        if tostring(value) == "-2" then
            local removed = A._wb().remove(A.build.cards, e.name)
            A.build.note = nil
            A._paint_build()
            A._paint_pool()
            return removed
        end
        local ok, why = A._wb().add(A.build.cards, A.build.seeker, e.name)
        A._build_changed(ok, why)
        return ok
    end

    ---S395: a click on a deck tile: one copy out of the build list.
    ---@return boolean changed
    function A.tile_click(id, color)
        local k = A._slot_of(id, "Tile")
        local t = k and A._tiles[k]
        if not A.is_open or A.mode ~= "build" or not t or not A.may_change(color) then
            return false
        end
        local ok = A._wb().remove(A.build.cards, t.entry.name)
        -- (the tile under the pointer is another card now, or gone: its lift goes)
        DecksUI.zoom_drop_side(A, A.PREFIX, "deck")
        A.build.note = nil
        A._paint_build()
        A._paint_pool()
        return ok
    end

    ---Use `cards` for `seeker` as your deck (an import, USE THIS DECK, Apply changes): the shape an import sets, so
    ---the Decks screen and a test game build it alike (faces: only for an imported card the spawn DB lacks; every
    ---card the builder offers has a CARD_SPAWN_DB row). `owner`: the colour (online the deck is private to it).
    function A._use(seeker, cards, faces, owner, built)
        local s = A.sides.mine
        if A._load ~= nil then
            -- (fix round) a LOAD still waited for is dropped: its late reply must not replace this deck
            A._load = nil
            A._end_wait(nil)
            s.status = nil
        end
        s.seeker = seeker
        s.lists = A._lists(seeker)
        local own = DeckBuild.copy_cards(cards)
        s.custom = {
            cards = own,
            faces = faces or {},
            owner = owner,
            built = built and true or nil,
            entries = DeckBuild.entries(own, faces or {}),
        }
        s.choice = "custom"
        A._deck_changed()
    end

    ---S395: USE THIS DECK: the build list (when WorkshopBuild.check passes) becomes your deck; the column goes back
    ---to the link view (its wall), and the analysis and the counter are made for it.
    ---@return boolean used
    function A.use_build(color)
        local b = A.build
        if not A.is_open or A.mode ~= "build" or not A.may_change(color) then
            return false
        end
        local ok, lines = A._wb().check(b.seeker, b.cards)
        if not ok then
            b.note = A._wb().status(b.seeker, b.cards)
            A._paint_build()
            return false, lines
        end
        A._use(b.seeker, b.cards, {}, color, true)
        A.mode = "link"
        DecksUI.zoom_drop_side(A, A.PREFIX, "pool")
        DecksUI.zoom_drop_side(A, A.PREFIX, "deck")
        A.paint()
        A.say_status("mine", "Built deck in use: " .. DeckBuild.total(b.cards) .. " cards")
        return true
    end

    ---S395: "Edit this deck": back to the builder with the deck in use (imported or built) as the build list.
    ---@return boolean editing
    function A.edit_deck(color)
        local s = A.sides.mine
        if not A.is_open or not A.loaded() or not s.seeker or not A.may_change(color) then
            return false
        end
        A.build = { seeker = s.seeker, cards = DeckBuild.copy_cards(s.custom.cards), rank = nil, page = 1 }
        return A.set_mode("build", color)
    end

    ---Pick an icon by its key in the counter column (S391: your column has none). An unavailable or foreign icon
    ---changes nothing, nor does any icon before your deck is loaded. (`_color`: the clicking colour; the counter
    ---column is everyone's.)
    ---@return boolean changed
    function A.choose(side, key, _color)
        local s = A.sides[side]
        -- (S391: your column has no icons: only your own deck)
        if not A.is_open or not s or side ~= "counter" or not A.loaded() then
            return false
        end
        local allowed = false
        for _, k in ipairs(A.ICONS[side]) do
            allowed = allowed or k == key
        end
        if not allowed or not A.icon_available(side, key) then
            return false
        end
        s.choice = A.ICON_CHOICE[key]
        s.status = nil
        A._paint_side(side)
        A._paint_actions()
        return true
    end

    ---An icon click: slot n of a column. The built counter, before the link stage gave one, says so.
    function A.click_icon(side, n, color)
        local key = A.ICONS[side] and A.ICONS[side][n]
        -- (S391: inert until your deck is loaded)
        if not A.is_open or not key or not A.loaded() then
            return false
        end
        if key == "counter_built" and not A.built_counter then
            A.say_status(side, A.NO_BUILT)
            return false
        end
        return A.choose(side, key, color)
    end

    ---A column's status line (until its next change).
    function A.say_status(side, text)
        local s = A.sides[side]
        if not s then
            return
        end
        s.status = text
        -- (fix round) through the repaint's cache: a later repaint of another text (or "") is then never skipped
        A._paint("engineAnalyserStatus_" .. A.CAPS[side], "text", DecksUI.plain(text))
    end

    ---The analysis column's status line (until the deck in use changes).
    function A._say_mid(text)
        A._status_text = text
        A._paint("engineAnalyserStatus", "text", DecksUI.plain(text))
    end

    ---The link typed into your custom row.
    function A.set_url(value, color)
        if A.sides.mine and A.may_change(color) then
            A.sides.mine.url = tostring(value or "")
        end
    end

    ---LOAD: fetch the deck builder's JSON for your link. The colour that loads is the deck's owner (online the deck
    ---is private to it). Each LOAD is its own request: a slower reply to an earlier one changes nothing, and one with
    ---no reply in A.FETCH_TIMEOUT_S says so.
    ---@return boolean asked
    function A.load_url(color, url)
        local s = A.sides.mine
        if not A.is_open or not s or not (DeckBuild and DeckBuild.fetch_import) or not A.may_change(color) then
            return false
        end
        if url ~= nil then
            s.url = tostring(url)
        end
        -- (S356) a new LOAD takes down a wait card still up
        A._end_wait(nil)
        A.say_status("mine", "Reading the deck...")
        -- (S410) the link's address; the deck builder's probe goes out first if it has not yet (once per load)
        local host = DeckBuild.host_of and DeckBuild.host_of(s.url) or nil
        if DeckBuild.probe and host == DeckBuild.PROBE_HOST then
            A._listen()
            DeckBuild.probe()
        end
        local token = { side = s, owner = color, host = host }
        A._load = token
        local function current()
            return A._load == token and A.sides.mine == s and A.is_open
        end
        local function answered()
            return not DeckBuild.host_answered or DeckBuild.host_answered(host)
        end
        local ok = DeckBuild.fetch_import(s.url, function(res, why)
            -- (S356) this LOAD's card goes in every case (a no-op when the card is another LOAD's or down)
            A._end_wait(token)
            -- a reply after another LOAD (or the screen closed) changes nothing
            if not current() then
                return
            end
            A._load = nil
            A.apply_import(res, why, color)
        end)
        if ok == true and A._load == token then
            if answered() then
                -- (S410) the address is allowed: a missing reply is a real failure after FETCH_TIMEOUT_S
                A._arm_timeout(token)
            else
                -- (S410) its permission may be pending: no timeout counts until the address answers
                -- (A._on_host_answer arms it then), and the request continues by itself when it is allowed
                token.owed = true
                if DeckBuild.host_pending and DeckBuild.host_pending(host) then
                    A._show_wait(token)
                else
                    local wait = rawget(_G, "Wait")
                    if wait and wait.time then
                        -- (S356) no reply yet: TTS 2.0 may be holding it for the host's Permissions prompt
                        wait.time(function()
                            if current() and not answered() then
                                A._show_wait(token)
                            end
                        end, A.PERMISSION_HINT_S)
                    end
                end
            end
        end
        return ok == true
    end

    ---S410: arm a LOAD's timeout (its address has answered: a missing reply is now a real failure).
    function A._arm_timeout(token)
        token.owed = nil
        local wait = rawget(_G, "Wait")
        if not (wait and wait.condition) then
            return
        end
        wait.condition(
            function() end,
            function()
                return A._load ~= token
            end,
            A.FETCH_TIMEOUT_S,
            function()
                A._end_wait(token)
                if A._load == token and A.sides.mine == token.side and A.is_open then
                    A._load = nil
                    A.say_status("mine", DecksUI.TIMEOUT_LINE)
                end
            end
        )
    end

    ---S410: the Workshop's link import is open (A.open, a switch back to it): the probe goes out once per load;
    ---while it has not answered after PERMISSION_HINT_S the analyser panel steps aside for the wait card, which goes
    ---by itself when the answer comes. Back to workshop puts it away until the next A.open.
    ---@return string "answered" | "pending"
    function A._probe_open()
        A._listen()
        local st = (DeckBuild and DeckBuild.probe) and DeckBuild.probe() or "answered"
        if st ~= "pending" or A._probe_backed then
            return st
        end
        A._probe_gen = A._probe_gen + 1
        local g = A._probe_gen
        local wait = rawget(_G, "Wait")
        if wait and wait.time then
            wait.time(function()
                if
                    g == A._probe_gen
                    and A.is_open
                    and A._wait_for == nil
                    and not A._probe_backed
                    and DeckBuild.host_pending(DeckBuild.PROBE_HOST)
                then
                    A._show_wait(A.PROBE_TOKEN)
                end
            end, A.PERMISSION_HINT_S)
        end
        return st
    end

    ---S410: an address answered (DeckBuild.answer_listeners): the card shown for it goes and the analyser is back; a
    ---LOAD still waiting on it keeps waiting for its own reply (no second press), and its timeout starts now.
    function A._on_host_answer(host)
        local up = A._wait_for
        if up ~= nil and (up == A.PROBE_TOKEN and host == DeckBuild.PROBE_HOST or up.host == host) then
            A._end_wait(up)
        end
        local t = A._load
        if t and t.owed and t.host == host then
            A._arm_timeout(t)
        end
    end

    ---S410: hear DeckBuild's answers (once; called again by each probe and LOAD, whatever the module order).
    function A._listen()
        if DeckBuild and DeckBuild.answer_listeners then
            DeckBuild.answer_listeners.analyser = A._on_host_answer
        end
    end
    A._listen()

    -- =================================================================
    -- S356: the wait card (the Decks screen's, DecksUI._show_wait and its kin)
    -- =================================================================

    ---Show the wait card for a LOAD (token): the analyser panel and the enlarged card go. For everyone. S410: the
    ---note names the address the token waits for.
    function A._show_wait(token)
        A._hide_big()
        A._wait_for = token
        if DecksUI.wait_line then
            A._set(A.WAIT_ID .. "Line", "text", DecksUI.wait_line())
        end
        if DecksUI.wait_note then
            A._set(A.WAIT_ID .. "Note", "text", DecksUI.wait_note(token and token.host or nil))
        end
        A._set(A.PANEL_ID, "active", "false")
        A._set(A.WAIT_ID, "active", "true")
    end

    ---Take the wait card down (the caller shows or hides the analyser panel). Nothing to do when it is not up.
    ---@return boolean was_up
    function A._clear_wait()
        if A._wait_for == nil then
            return false
        end
        A._wait_for = nil
        A._set(A.WAIT_ID, "active", "false")
        return true
    end

    ---A LOAD ended (its reply, its timeout, a new LOAD; token nil: whichever is up): its card, if up, goes and the
    ---analyser panel is back. A card another LOAD put up stays.
    function A._end_wait(token)
        if token ~= nil and A._wait_for ~= token then
            return
        end
        if A._clear_wait() then
            A._set(A.PANEL_ID, "active", "true")
        end
    end

    ---"Back to workshop": the card goes and the analyser is back at once; the request keeps waiting and may still
    ---answer. Online only a seat's colour may (a spectator may not), and while your column holds a custom deck private
    ---to a colour only that colour (A.may_change, as the column's other handlers); a scripted call (no colour) and hot
    ---seat (bar the private rule, which is online only) always may.
    ---@return boolean back
    function A.wait_back(color)
        if color ~= nil and State and State.hot_seat == false then
            if color ~= DecksUI.color_of("red") and color ~= DecksUI.color_of("blue") then
                return false
            end
        end
        if A._wait_for == nil or not A.may_change(color) then
            return false
        end
        -- (S410) the probe's card is not shown again until the next open (a LOAD's card still is)
        if A._wait_for == A.PROBE_TOKEN then
            A._probe_backed = true
        end
        A._end_wait(nil)
        return true
    end

    ---Use an imported deck as yours (DecksUI.import_refusal decides), or say why not. The Seeker is the deck's: a
    ---deck of another Seeker switches it (and says so), and the analysis and the counter follow. `owner`: the colour
    ---that loaded it (online the deck is private to it; nil for a scripted load). Online a refusal's reason, which
    ---names the deck's cards, goes to the owner's chat and the status line only says it was refused.
    ---@return boolean used
    function A.apply_import(res, why, owner)
        local s = A.sides.mine
        if not s then
            return false
        end
        local refusal = DecksUI.import_refusal(res, why)
        if refusal then
            if owner ~= nil and State and State.hot_seat == false then
                A.say_status("mine", "Custom deck refused: the reason is in " .. owner .. "'s chat.")
                local tell = (rawget(_G, "Bridge") and Bridge.tell) or nil
                if tell then
                    pcall(tell, owner, "[Workshop] " .. DecksUI.plain(refusal, 400), { r = 1, g = 0.7, b = 0.4 })
                end
            else
                A.say_status("mine", refusal)
            end
            return false
        end
        -- (S391: the first deck switches nothing: there was no Seeker before it)
        local switched = s.seeker ~= nil and res.seeker_key ~= s.seeker
        A._use(res.seeker_key, res.cards, res.faces or {}, owner, false)
        A.paint()
        A.say_status(
            "mine",
            "Custom deck loaded: "
                .. DeckBuild.total(res.cards)
                .. " cards"
                .. (switched and (". Seeker switched to " .. DecksUI.seeker_name(res.seeker_key)) or "")
        )
        return true
    end

    -- =================================================================
    -- S395: the buttons, and what the link and play stages call
    -- =================================================================

    ---S395: the agent's analysis of the deck in use (the link stage): { well = { lines }, open = { lines }, swaps =
    ---{ { out = { name, n }, in = { name, n } }, ... }, comment = text }. Any part may be missing. It holds until the
    ---deck in use changes. `version`, when given, must be A.version (a reply to an older deck is dropped).
    ---@return boolean taken
    function A.set_agent_analysis(t, version)
        if type(t) ~= "table" or not A.loaded() or (version ~= nil and version ~= A.version) then
            return false
        end
        A.agent.analysis = t
        if A.is_open then
            A._paint_analysis()
        end
        return true
    end

    ---S395: one short line on the agent's state (the link stage: "Waiting for the agent", "The agent is reading your
    ---deck", ...); nil or "" clears it.
    ---(S400: a text longer than A.STATE_LINE_MAX shows in the comment box while the agent gave no comment, never cut.)
    function A.set_agent_state(text)
        A.agent.state = (text ~= nil and text ~= "") and tostring(text) or nil
        if A.is_open and A.loaded() then
            A._paint_notes()
        end
        return true
    end

    ---S400: where the agent's state shows: the short line beside THE AGENT'S VIEW when it fits, else the comment box
    ---while the agent has given no comment. Returns the line's text and the box's state text (either may be "").
    ---@return string line
    ---@return string box
    function A._agent_state_texts(has_comment)
        local st = (A.agent and A.agent.state) or ""
        st = DecksUI.plain(st, 300)
        if st == "" then
            return "", ""
        end
        if #st <= A.STATE_LINE_MAX then
            return st, ""
        end
        return "", has_comment and "" or st
    end

    ---S395: the agent's counter deck (the link stage): { seeker, cards, based_on (the list it started from), why;
    ---S409: based_kind, based_title, based_name (the base list as the connector names it), uses (card = line) }.
    ---Checked by WorkshopBuild.check; then the Built counter icon is live (`select`: and picked). It holds until the
    ---deck in use changes.
    ---@return boolean taken
    ---@return string[]|nil problems
    function A.set_built_counter(t, select, version)
        if type(t) ~= "table" or not A.loaded() or (version ~= nil and version ~= A.version) then
            return false, { "no deck in use" }
        end
        local ok, lines = A._wb().check(t.seeker, t.cards)
        if not ok then
            return false, lines
        end
        local own = DeckBuild.copy_cards(t.cards)
        local based_kind = (t.based_kind == "community" or t.based_kind == "ranked") and t.based_kind or nil
        local based_name = (based_kind and type(t.based_name) == "string") and t.based_name or nil
        -- (S409) the use line of each card it adds (the agent's; checked by the connector), kept for Hard's game
        local uses = {}
        if type(t.uses) == "table" then
            for card, line in pairs(t.uses) do
                if type(card) == "string" and own[card] and type(line) == "string" then
                    uses[card] = line
                end
            end
        end
        A.built_counter = {
            seeker = t.seeker,
            cards = own,
            based_on = t.based_on,
            based_kind = based_kind,
            based_title = type(t.based_title) == "string" and t.based_title or nil,
            based_name = based_name,
            based_pick = A._list_is_pick(t.seeker, based_kind, based_name),
            why = type(t.why) == "table" and t.why or {},
            uses = uses,
            entries = DeckBuild.entries(own),
        }
        if select and A.sides.counter then
            A.sides.counter.choice = "built"
        end
        if A.is_open then
            A._paint_side("counter")
            A._paint_actions()
            A.say_status(
                "counter",
                select and "The agent's counter deck is shown." or "Built counter ready: click its icon."
            )
        end
        return true, nil
    end

    ---S395: what a test game is started with: your deck { seeker, cards, custom = the deck table, kind = "custom" }.
    function A.mine_for_play()
        local s = A.sides.mine
        if not A.loaded() then
            return nil
        end
        return { seeker = s.seeker, cards = DeckBuild.copy_cards(s.custom.cards), custom = s.custom, kind = "custom" }
    end

    ---S395: ... and the counter deck { seeker, kind = "community" | "ranked" | "custom" (the built one), name, cards,
    ---built }. S409: a list's `pick` (it is its Seeker's Male Lab pick, A._is_pick); the built one's `base` = { kind,
    ---name (the connector's name), title, pick }, `uses` (the agent's line per card it adds) and `why`. Its Hard
    ---style: DecksUI.counter_style.
    function A.counter_for_play()
        local c = A.choice_of("counter")
        if not c then
            return nil
        end
        local built = c.kind == "built"
        local out = {
            seeker = c.seeker,
            kind = built and "custom" or c.kind,
            name = c.name,
            cards = DeckBuild.copy_cards(c.cards),
            built = built,
        }
        if built then
            local b = A.built_counter or {}
            out.base = b.based_kind
                    and { kind = b.based_kind, name = b.based_name, title = b.based_title, pick = b.based_pick == true }
                or nil
            out.uses = b.uses or {}
            out.why = b.why or {}
        else
            out.pick = A._is_pick(A.sides.counter, c.kind)
        end
        return out
    end

    ---S395: Play vs Normal / Play vs Hard (agent): WorkshopPlay.start(level, mine, counter) once your deck is legal.
    function A.play(level, color)
        if not A.is_open or not A.may_change(color) then
            return false
        end
        local refusal = A._play_refusal()
        if refusal then
            A._say_mid(refusal)
            return false
        end
        local wp = rawget(_G, "WorkshopPlay")
        if not (wp and wp.start) then
            A._say_mid(A.NO_PLAY)
            return A.NO_PLAY
        end
        -- (S400: the clicking colour too, seated at Red as the menu's buttons do)
        local ok, res, why = pcall(wp.start, level, A.mine_for_play(), A.counter_for_play(), color)
        if not ok then
            A._say_mid("The test game could not start: " .. tostring(res))
            return false
        end
        if res == false then
            A._say_mid("The test game could not start: " .. tostring(why or "no reason given"))
            return false
        end
        return true
    end

    ---S395: Apply changes: the agent's suggested changes made to your deck, when the result passes the check.
    ---@return boolean applied
    function A.apply_changes(color)
        if not A.is_open or not A.loaded() or not A.may_change(color) then
            return false
        end
        local swaps = A._swaps()
        if not swaps then
            A._say_mid(A.NO_SWAPS)
            return false
        end
        local s = A.sides.mine
        local cards = DeckBuild.copy_cards(s.custom.cards)
        for _, sw in ipairs(swaps) do
            local on, nn = A._swap_part(sw.out)
            local inn, ni = A._swap_part(sw["in"])
            if on ~= nil then
                local have = cards[on] or 0
                if have < nn then
                    A._say_mid("The changes cannot be made: your deck holds " .. have .. " " .. tostring(on))
                    return false
                end
                cards[on] = (have - nn > 0) and (have - nn) or nil
            end
            if inn ~= nil and ni > 0 then
                cards[inn] = (cards[inn] or 0) + ni
            end
        end
        local ok, lines = A._wb().check(s.seeker, cards)
        if not ok then
            A._say_mid("The changes would break a deck rule: " .. tostring(lines[1]))
            return false
        end
        local owner = s.custom.owner
        -- (fix round) the deck's own flag: an imported deck stays imported
        A._use(s.seeker, cards, s.custom.faces, owner, s.custom.built == true)
        A.paint()
        A._say_mid("The agent's changes are in your deck (" .. DeckBuild.total(cards) .. " cards).")
        return true
    end

    ---S395: Build another counter: the next candidate (passing over one more better one; wraps).
    ---@return boolean changed
    function A.another_counter(_color)
        if not A.is_open or not A.loaded() then
            return false
        end
        A.counter_skip = A.counter_skip + 1
        A._set_counter()
        A._paint_side("counter")
        A._paint_actions()
        local n = #(A._cands or {})
        if n > 0 then
            A.say_status("counter", "Counter " .. (A.counter_skip % n + 1) .. " of " .. n .. " shown.")
        end
        return true
    end

    ---One of the buttons (A.ACTIONS): inert until your deck is loaded (S391).
    function A.action(n, color)
        local label = A.ACTIONS[n]
        if not A.is_open or not label or not A.loaded() then
            return false
        end
        if n <= 2 then
            return A.play(A.LEVELS[n], color)
        end
        if n == 3 then
            return A.apply_changes(color)
        end
        return A.another_counter(color)
    end

    -- =================================================================
    -- The enlarged card
    -- =================================================================

    ---Take every viewer's zoom down (S386: the lift, its magnifier and the full-size card).
    function A._hide_big()
        for viewer in pairs(A.zoom or {}) do
            DecksUI.hide_lift(A.PREFIX, viewer)
            A._set("engineAnalyserBig_" .. viewer, "active", "false")
        end
        A.zoom = {}
        A.big_shown = {}
    end

    ---The cards a side's arrows step through.
    function A._zoom_rows(side)
        if side == "pool" then
            return A._pool_rows
        end
        if side == "deck" then
            local out = {}
            for k, t in pairs(A._tiles) do
                out[k] = t.entry
            end
            return out
        end
        local s = A.sides[side]
        return (s and s.entries) or {}
    end

    ---S386: the Workshop's places for DecksUI.zoom_step.
    A.ZOOM_AT = {
        prefix = "engineAnalyser",
        lift = function(side, i)
            return A.lift_rect(side, i)
        end,
        mag = function(side, i)
            return A.mag_xy(side, i)
        end,
        big = function(side, i)
            return A.big_xy(side, i)
        end,
        -- (S390) the cards the arrows step through: the wall's painted slots (S395: the pool's page)
        count = function(side)
            if side == "pool" then
                return #A._pool_rows
            end
            local s = A.sides[side]
            return math.min(#((s and s.entries) or {}), A.SLOTS)
        end,
        entry = function(side, j)
            return A._zoom_rows(side)[j]
        end,
    }

    ---May `color` zoom a card of `side` now? Not under the wait card, not a private deck's cards for another colour,
    ---not your wall while the builder hides it (S391), the pool and the tiles only while it shows (S395).
    function A._zoom_ok(side, color)
        local hidden = (side == "mine" or side == "deck") and A.private_owner() ~= nil and color ~= A.private_owner()
        local build = A.mode == "build"
        local shown = true
        if side == "mine" then
            shown = not build
        elseif side == "pool" or side == "deck" then
            shown = build
        end
        -- (S356: none while the wait card is up)
        return A.is_open and not hidden and A._wait_for == nil and shown
    end

    ---S390: an event on a viewer's full-size card: "prev" / "next" (its arrows) or "big_close" (a click on it).
    function A._big(step, color)
        local viewer = DecksUI.viewer_of(color)
        local cur = viewer and A.zoom[viewer]
        if not (cur and cur.big) then
            return false
        end
        local done =
            DecksUI.zoom_step(A, A.ZOOM_AT, viewer, cur.big.side, nil, nil, step, A._zoom_ok(cur.big.side, color))
        A.big_shown[viewer] = (A.zoom[viewer] ~= nil) or nil
        return done
    end

    ---S390: the full-size card's "<": the previous card of its wall (the last from the first).
    function A.big_prev(color)
        return A._big("prev", color)
    end

    ---S390: the full-size card's ">": the next card of its wall (the first from the last).
    function A.big_next(color)
        return A._big("next", color)
    end

    ---S390: a click on the full-size card closes it.
    function A.big_close(color)
        return A._big("big_close", color)
    end

    ---One zoom event on a card of `side` (slot i). To the hovering colour only online (DecksUI.viewer_of); a private
    ---custom deck's cards zoom for its owner only.
    function A._zoom_at(side, i, color, step)
        local viewer = DecksUI.viewer_of(color)
        if not viewer then
            return false
        end
        local e = i and A._zoom_rows(side)[i]
        local shown = DecksUI.zoom_step(A, A.ZOOM_AT, viewer, side, i, e, step, A._zoom_ok(side, color))
        A.big_shown[viewer] = (A.zoom[viewer] ~= nil) or nil
        if shown and side == "deck" then
            -- (a tile's click takes a copy out: its lift carries no magnifier)
            A._set(A.PREFIX .. "Mag_" .. viewer, "active", "false")
        end
        return shown
    end

    ---One zoom event on a wall card (DecksUI.zoom_step). id: "engineAnalyserCard_<Cap>_<i>".
    function A._zoom(side, id, color, step)
        local i = tonumber(tostring(id or ""):match("^engineAnalyserCard_%a+_(%d+)$"))
        if i and i > A.SLOTS then
            i = nil
        end
        return A._zoom_at(side, i, color, step)
    end

    ---The pointer entered or left a wall card (S386: entering lifts it a little; S390: leaving drops the lift only).
    function A.hover(side, id, entered, color)
        return A._zoom(side, id, color, entered and "enter" or "leave")
    end

    ---S386: a click on a wall card: its full-size card beside it (A.big_xy), or back to the lift.
    function A.click_card(side, id, color)
        return A._zoom(side, id, color, "click")
    end

    ---S395: the pointer entered or left a pool card (its lift, the magnifier over the card's own).
    function A.pool_hover(id, entered, color)
        return A._zoom_at("pool", A._slot_of(id, "Pool"), color, entered and "enter" or "leave")
    end

    ---S395: a pool card's magnifier: its full-size card (with the arrows through the page), or back to the lift.
    function A.pool_zoom(id, color)
        return A._zoom_at("pool", A._slot_of(id, "PoolZoom"), color, "click")
    end

    ---S395: the pointer entered or left a deck tile (its lift, no magnifier: a click takes a copy out).
    function A.tile_hover(id, entered, color)
        return A._zoom_at("deck", A._slot_of(id, "Tile"), color, entered and "enter" or "leave")
    end

    ---S381: a card of a side as a rectangle in panel pixels from the upper left: { x, y, w, h }. Wall slot i of a
    ---column (mine / counter); S395: pool slot i ("pool"), deck tile i ("deck", where the last paint put it).
    function A.card_rect(side, i)
        if side == "pool" then
            local col = (i - 1) % A.POOL_COLS
            local row = math.floor((i - 1) / A.POOL_COLS)
            return {
                x = A.COL_X.mid + A.POOL_X + col * (A.CARD_W + A.CARD_GAP),
                y = A.COL_Y + A.POOL_Y + row * (A.CARD_H + A.CARD_GAP),
                w = A.CARD_W,
                h = A.CARD_H,
            }
        end
        if side == "deck" then
            local t = A._tiles[i] or { x = 14, y = A.BUILD_Y + 20 }
            return { x = A.COL_X.mine + t.x, y = A.COL_Y + t.y, w = A.BT_W, h = A.BT_H }
        end
        local col = (i - 1) % A.COLS
        local row = math.floor((i - 1) / A.COLS)
        return {
            x = A.COL_X[side] + A.WALL_X + col * (A.CARD_W + A.CARD_GAP),
            y = A.COL_Y + A.wall_y(side) + row * (A.CARD_H + A.CARD_GAP),
            w = A.CARD_W,
            h = A.CARD_H,
        }
    end

    ---S386: slot i's lift (frame included), kept inside its column and the panel. S395: a pool card's lift is
    ---placed so its magnifier lies over the card's own (A.mag_xy); a deck tile lifts to a wall card's lifted size.
    function A.lift_rect(side, i)
        local card = A.card_rect(side, i)
        if side == "pool" then
            local w = math.floor(A.CARD_W * DecksUI.LIFT_SCALE + 0.5) + 6
            local h = math.floor(A.CARD_H * DecksUI.LIFT_SCALE + 0.5) + 6
            local mx, my = A.mag_xy(side, i)
            local x = mx + DecksUI.MAG + 7 - w
            local y = my - 7
            x = math.max(8, math.min(x, A.PANEL_W - 8 - w))
            y = math.max(8, math.min(y, A.PANEL_H - 8 - h))
            return { x = x, y = y, w = w, h = h }
        end
        if side == "deck" then
            local cx, cy = card.x + card.w / 2, card.y + card.h / 2
            card = { x = math.floor(cx - A.CARD_W / 2), y = math.floor(cy - A.CARD_H / 2), w = A.CARD_W, h = A.CARD_H }
            return DecksUI.lift_of(card, A.COL_X.mine, A.COL_X.mine + A.COL_W.mine, 8, A.PANEL_H - 8)
        end
        return DecksUI.lift_of(card, A.COL_X[side], A.COL_X[side] + A.COL_W[side], 8, A.PANEL_H - 8)
    end

    ---S395: the magnifier's place for a card's lift: a pool card's over its own magnifier, else DecksUI's.
    function A.mag_xy(side, i)
        if side == "pool" then
            local card = A.card_rect(side, i)
            return card.x + A.POOL_MAG_X, card.y + A.POOL_MAG_Y
        end
        return DecksUI.mag_of(A.lift_rect(side, i))
    end

    ---S381: where slot i's enlarged card goes: beside it, on the panel's half its column is on (yours the left, the
    ---counter's the right: over the middle column when that is where the room is), never over the card itself. S395:
    ---a pool card's anywhere on the panel beside it.
    ---@return number x
    ---@return number y
    function A.big_xy(side, i)
        local half = A.PANEL_W / 2
        local area
        if side == "pool" then
            area = { l = 8, r = A.PANEL_W - 8, t = 8, b = A.PANEL_H - 8 }
        elseif side == "mine" or side == "deck" then
            area = { l = 8, r = half, t = 8, b = A.PANEL_H - 8 }
        else
            area = { l = half, r = A.PANEL_W - 8, t = 8, b = A.PANEL_H - 8 }
        end
        return DecksUI.big_offset(A.card_rect(side, i), area, DecksUI.BIG_W + 6, DecksUI.BIG_H + 6)
    end
end

-- =================================================================
-- XmlUI handlers (TTS calls an onClick as (player, value, id)). No colour gate: a menu-time screen
-- (bar a private custom deck's owner rule, and the wait card's seat rule: AnalyserUI.wait_back).
-- =================================================================

for n = 1, 3 do
    _G["onAnalyserIcon_Counter_" .. n] = function(player)
        AnalyserUI.click_icon("counter", n, player and player.color or nil)
    end
end

for side, cap in pairs(AnalyserUI.CAPS) do
    _G["onAnalyserCardHover_" .. cap] = function(player, _, id)
        AnalyserUI.hover(side, id, true, player and player.color or nil)
    end
    _G["onAnalyserCardHoverEnd_" .. cap] = function(player, _, id)
        AnalyserUI.hover(side, id, false, player and player.color or nil)
    end
    _G["onAnalyserCardClick_" .. cap] = function(player, _, id)
        AnalyserUI.click_card(side, id, player and player.color or nil)
    end
end

---S395: the builder's Seeker row, rows, tiles and pool, and the two ways to your deck.
for i = 1, #AnalyserUI.SEEKERS do
    _G["onAnalyserSeeker_" .. i] = function(player)
        AnalyserUI.pick_build_seeker(i, player and player.color or nil)
    end
end

for n, mode in ipairs(AnalyserUI.MODES) do
    _G["onAnalyserMode_" .. n] = function(player)
        AnalyserUI.set_mode(mode, player and player.color or nil)
    end
end

for r = 1, 3 do
    _G["onAnalyserPlus_" .. r] = function(player)
        AnalyserUI.open_pool(r, player and player.color or nil)
    end
end

_G.onAnalyserTileHover = function(player, _, id)
    AnalyserUI.tile_hover(id, true, player and player.color or nil)
end

_G.onAnalyserTileHoverEnd = function(player, _, id)
    AnalyserUI.tile_hover(id, false, player and player.color or nil)
end

_G.onAnalyserTileClick = function(player, _, id)
    AnalyserUI.tile_click(id, player and player.color or nil)
end

_G.onAnalyserPoolHover = function(player, _, id)
    AnalyserUI.pool_hover(id, true, player and player.color or nil)
end

_G.onAnalyserPoolHoverEnd = function(player, _, id)
    AnalyserUI.pool_hover(id, false, player and player.color or nil)
end

_G.onAnalyserPoolClick = function(player, value, id)
    AnalyserUI.pool_click(id, player and player.color or nil, value)
end

_G.onAnalyserPoolZoom = function(player, _, id)
    AnalyserUI.pool_zoom(id, player and player.color or nil)
end

_G.onAnalyserPoolPrev = function(player)
    AnalyserUI.pool_page("prev", player and player.color or nil)
end

_G.onAnalyserPoolNext = function(player)
    AnalyserUI.pool_page("next", player and player.color or nil)
end

_G.onAnalyserUseDeck = function(player)
    AnalyserUI.use_build(player and player.color or nil)
end

_G.onAnalyserEdit = function(player)
    AnalyserUI.edit_deck(player and player.color or nil)
end

---S390: the full-size card's arrows and the click on it (each colour's own card: DecksUI.viewer_of).
_G.onAnalyserBigPrev = function(player)
    AnalyserUI.big_prev(player and player.color or nil)
end

_G.onAnalyserBigNext = function(player)
    AnalyserUI.big_next(player and player.color or nil)
end

_G.onAnalyserBigClose = function(player)
    AnalyserUI.big_close(player and player.color or nil)
end

for n = 1, #AnalyserUI.ACTIONS do
    _G["onAnalyserAction_" .. n] = function(player)
        AnalyserUI.action(n, player and player.color or nil)
    end
end

_G.onAnalyserUrl = function(player, value)
    AnalyserUI.set_url(value, player and player.color or nil)
end

_G.onAnalyserLoadUrl = function(player)
    AnalyserUI.load_url(player and player.color or nil)
end

_G.onAnalyserBack = function()
    AnalyserUI.back()
end

---S356: the wait card's "Back to workshop" (a seat's colour online; AnalyserUI.wait_back).
_G.onAnalyserWaitBack = function(player)
    AnalyserUI.wait_back(player and player.color or nil)
end
