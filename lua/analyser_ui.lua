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
--   once the link stage calls it), Apply changes and Play vs Hard Bot (agent) (WorkshopPlay.start; S412: the one test
--   game, straight into the game). S412: of the deck's numbers only the charts show. S414: under them FINDINGS, one
--   row of icons (the deck's strengths and openings, then the agent; hover texts above them) whose press shows its
--   text in one detail area; the suggested changes over Apply changes. In build mode the column shows the pool.
-- * COUNTER DECK: the candidate WorkshopCounter.pick chose for the deck in use (its Seeker, list, source line and
--   why), three icons (Built counter: the agent's, A.set_built_counter, under the header TUNED TO YOUR DECK; the
--   candidate Seeker's Malediction Stats and malediction.gg top-ranked lists, by their source, under READY-MADE
--   LISTS; the Built counter shines while the agent is building, A._pulse_start, S417), "Build another counter"
--   (the next candidate) and its wall. S412: while the agent is asked, the Built counter is the choice and a grey
--   panel says it is being built (a ready-made list may be picked meanwhile); "Edit this counter" opens the builder
--   over this column on the counter shown, and its result is the built counter, edited by you.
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
    A.LINE2_LIST = "ready-made list"
    ---S421 (owner, 2026-12-31): the ready-made slot whose list scores best against your deck (A.best_choice).
    A.LINE2_BEST = "best vs your deck"
    ---(owner, 2026-12-29) the Built counter's second lines: stale (made for your previous list), and while the agent
    ---is building (none yet / one shown).
    A.LINE2_STALE = "for your previous list"
    A.LINE2_BUILDING, A.LINE2_UPDATING = "agent is building...", "agent is updating..."
    ---S420 (owner, 2026-12-30: the Deck Workshop without the connector): the Built counter's greyed second line while
    ---no agent is paired.
    A.LINE2_NEEDS_AGENT = "needs the agent"
    ---(owner, 2026-12-29) the counter column's title line (the hint's place) holds A.HINT_MAX characters (370 px at
    ---12 px, about 6.4 px a character): a longer title is cut.
    A.HINT_MAX = 58
    ---S417 (owner, 2026-12-30: the loading indicator "should go all the way from left to all the way from right of
    ---each element its added to"; the two icons "only shine"): while a request to the agent is open (A._pulse_on) a
    ---soft light band, the picture SHINE_IMAGE (registered by Setup while Setup.SHINE_URL is set), crosses each
    ---waiting element (A.shine_spots) from fully left of it to fully right of it in SHINE_PASS_S seconds, its strength
    ---SHINE_PEAK * sin(pi * u) (an alpha 0..255; u the pass's fraction), then stays unseen until the SHINE_PERIOD_S
    ---period ends. A band is SHINE_BAND_FRAC of its element's width, at least SHINE_BAND_MIN pixels. One step a frame,
    ---every SHINE_ONLINE_FRAMES frames while more than one player is seated (every write goes to every client).
    A.SHINE_IMAGE = "engineShine"
    ---(live 2026-12-30) a scroll view shows less than its height: on a 22 px tile only the top few pixels of the band
    ---showed. The clip is this much taller than its element (downwards); the band keeps the element's height.
    A.SHINE_CLIP_PAD = 24
    A.SHINE_PERIOD_S = 2.4
    A.SHINE_PASS_S = 1.5
    A.SHINE_PEAK = 110
    A.SHINE_BAND_FRAC = 0.4
    A.SHINE_BAND_MIN = 24
    A.SHINE_ONLINE_FRAMES = 3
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
    ---S395: the buttons (engineAnalyserAction_n, A.action(n)): the test game and Apply changes in the analysis column,
    ---Build another counter in the counter column. S412 (owner, 2026-12-30: "we should allow only vs hard"): Play vs
    ---Normal (button 1) went; the others keep their numbers, so their ids and handlers are as before. A.ACTION_IDS
    ---lists the buttons there are.
    A.ACTIONS = { [2] = "Play vs Hard Bot (agent)", [3] = "Apply changes", [4] = "Build another counter" }
    A.ACTION_IDS = { 2, 3, 4 }
    A.PLAY_ACTION = 2
    A.NO_PLAY = "The test game is not built yet."
    ---S412: the counter column while the agent builds the counter (the grey panel), when it could not, and the
    ---refusal of a test game while no counter is shown.
    A.BUILDING_TEXT = "The agent is building your counter. Wait, or pick a ready-made list above."
    A.BUILD_FAILED = "The agent could not build a counter: the best ready-made list is shown."
    A.NO_COUNTER_YET = "The agent is still building your counter: wait, or pick a ready-made list."
    ---S412: the builder on the counter shown (A.edit_counter): its label, and its buttons' words.
    A.EDITED_LABEL = "Built counter, edited by you"
    A.LINE2_EDITED = "edited by you"
    A.EDIT_COUNTER_TEXT = "Edit this counter"
    A.USE_COUNTER_TEXT, A.USE_DECK_TEXT = "USE AS COUNTER", "USE THIS DECK"
    ---S414 (owner, 2026-12-30: "It shouldn't be possible to edit the counter deck when any new counter work is
    ---pending"): Edit this counter greyed while the agent works on the counter (its hover text, declared), the line a
    ---press says, and the line when a builder open on the counter is closed because new work started.
    A.EDIT_LOCKED_TIP = "Not while the agent is working on the counter"
    A.EDIT_LOCKED = "The agent is still working on the counter: edit it once it is done."
    A.EDIT_DROPPED = "The agent is building a new counter: your unsaved edit was dropped."
    ---S414: the player's edits sent with the next request (A.request): at most this many card names a side.
    A.EDITS_MAX = 30
    ---S414 (owner, 2026-12-30: "merge these two sections into one, with icons which are clickable and which display
    ---the text below them if pressed"): the analysis column's FINDINGS. The icons' pictures, in ONE table so a drawn
    ---picture can replace a glyph without touching the layout: a strength, an opening, the agent (the Built counter's
    ---Strategist picture; its glyph where that asset is not registered).
    A.FINDING_ICONS = {
        strong = { glyph = "+" },
        open = { glyph = "!" },
        agent = { image = DecksUI.ICONS.counter_built.image, glyph = "AI" },
    }
    ---The five slots, left to right: two strengths, two openings, the agent.
    A.FIND_SLOTS = {
        { kind = "strong", n = 1 },
        { kind = "strong", n = 2 },
        { kind = "open", n = 1 },
        { kind = "open", n = 2 },
        { kind = "agent", n = 1 },
    }
    A.FIND_HEAD = "FINDINGS"
    A.FIND_TIP_TAIL = ": press to see details"
    A.FIND_CAPTION = { strong = "strong", open = "weak", agent = "AI analysis" }
    A.DETAIL_HINT = "Press an icon to see what we found."
    ---The agent's icon by state: its hover text (declared per state); reading and answered take a press.
    A.AGENT_STATES = { "reading", "answered", "unpaired", "failed" }
    A.AGENT_TIPS = {
        reading = "The agent is reading your deck...",
        answered = "The agent's view: press to see details",
        -- (S420: pressable: the detail says what it needs)
        unpaired = "AI analysis: needs Claude paired, press for details",
        failed = "The agent could not answer this time: the game's own findings are shown",
    }
    A.AGENT_READING_DETAIL = "The agent is still reading your deck."
    A.AGENT_NO_VIEW = "The agent gave no comment on this deck."
    A.AGENT_LABEL = { well = "Does well: ", open = "Weak: " }
    ---(owner, 2026-12-29) the source line of a built counter kept across a change of your deck
    A.BUILT_STALE = "Built by the agent for your previous list; a new one replaces it when the agent answers"
    A.NO_SWAPS = "No suggested changes yet."
    A.NO_BUILT = "No built counter yet."
    ---S400: the agent's line when the link is not paired (the deterministic analysis and counters still work).
    ---S420 (owner, 2026-12-30: "we don't want to block available info just because user has no claude"): the Deck
    ---Workshop unpaired (A.paired false). Everything the mod computes works as paired; the agent's parts say what
    ---they need, never "unlock", nothing about a subscription. ONE button pairs (A.pair): PAIR_TEXT, in the panel's
    ---header (top right: it moves nothing).
    A.PAIR_TEXT = "Pair with Claude for AI analysis"
    A.PAIR_X, A.PAIR_Y, A.PAIR_W, A.PAIR_H = 1194, 14, 290, 36
    A.ANALYSE_LOCAL_TEXT = "Analyse deck"
    ---(fix round) unpaired: the analysis column's sub line, and Build another counter's label on a ready-made list
    A.MID_SUB_LOCAL_TEXT = "Read from your deck's cards"
    A.NEXT_LIST_TEXT = "Next ready-made list"
    A.PLAY_NORMAL_TEXT = "Play vs Normal Bot"
    A.AGENT_UNPAIRED_DETAIL = "The agent's own read of your deck needs Claude paired."
    A.SWAPS_NEED_AGENT = "Suggested changes come from the agent."
    ---S400: seconds after a change of the deck in use before the agent is asked (a quick run of imports or Apply
    ---changes sends one request, for the last deck).
    A.ASK_DELAY_S = 1.5
    ---S416 (owner, 2026-12-30: "after new deck is loaded, the counter should not be calculated automatically, instead
    ---there should be a button ... After any update to user deck after first analysis & counter is done, the middle
    ---UI and right UI should grey out, and display buttons 'keep previous counter' and 'generate counter for new
    ---deck'"; "whole screen should be empty, so that the player understands they have to press something"). The
    ---analysis and the counter of the deck in use start on A.ANALYSE_TEXT (A.analyse); a change of your deck after an
    ---analysis covers both columns (A.analysis_state "stale") with A.KEEP_TEXT and A.REANALYSE_TEXT. Each text is
    ---the owner's to change: one constant each.
    A.ANALYSE_TEXT = "Analyse deck & build counter"
    A.KEEP_TEXT = "Keep this counter"
    A.REANALYSE_TEXT = "Analyse the new deck"
    A.STALE_TEXT = "Your deck changed. The analysis and counter here are for your previous deck."
    ---The analysis column's sub line: as before, and while a kept analysis is shown (made for an earlier deck).
    A.MID_SUB_TEXT = "Read from your deck's cards, and by your agent"
    A.KEPT_LINE = "Made for an earlier version of your deck"
    ---Refusals and lines of the new states.
    A.NOT_ANALYSED = "Press Analyse deck & build counter first."
    A.STALE_PLAY = "Your deck changed: keep this counter or analyse the new deck first."
    A.BUILD_STOPPED = "Your deck changed before the agent answered: the best ready-made list is shown."
    A.STALE_EDIT_DROPPED = "Your deck changed: your unsaved edit of the counter was dropped."
    A.KEPT_SAME_SEEKER = "Your deck now plays the counter's Seeker: analyse the new deck for a counter."
    A.KEPT_NO_SWAPS = "None of the suggested changes fit your deck as it is now."
    ---The button's and the cover's geometry (panel pixels): the button centred in the analysis column (in the
    ---counter column while the builder's pool covers the analysis column); the cover over both columns (the counter
    ---column only while the pool is up), its box and two buttons centred in it.
    A.ANALYSE_W, A.ANALYSE_H = 380, 60
    A.COVER_COLOR = "#0E0B0CC8"
    A.COVER_BOX_W, A.COVER_BOX_H = 440, 150
    A.COVER_BTN_W, A.COVER_BTN_H, A.COVER_BTN_DX, A.COVER_BTN_DY = 196, 40, 106, 36
    ---S416 (owner, 2026-12-30: "the parts that are still loading and agent is working on them could be greyed out
    ---and pulsing"): while the agent works (A._pulse_on) the suggested changes show SWAP_WAIT_ROWS rows of two greyed
    ---tiles and the counter column's building panel. S417: they keep one colour each (WAIT_TILE_COLOR,
    ---BUILDING_COLOR: the first step of S416's fades); the shine crosses them (A.SHINE_*).
    A.SWAP_WAIT_ROWS = 2
    A.WAIT_TILE_COLOR = "#8A848618"
    A.BUILDING_COLOR = "#2A242699"

    -- geometry (pixels; the Decks screen's panel size, three columns)
    A.PANEL_W, A.PANEL_H = 1500, 830
    A.COL_Y, A.COL_H = 60, 752
    A.COL_X = { mine = 16, mid = 490, counter = 1024 }
    A.COL_W = { mine = 460, mid = 520, counter = 460 }
    A.SLOTS, A.COLS = 35, 7
    A.CARD_W, A.CARD_H, A.CARD_GAP = 56, 78, 5
    ---The walls' first slot: your wall (A.SLOTS cards) under the count line at 238; the counter's lower (its head rows
    ---below; S412: A.SLOTS_COUNTER cards, A.shown_slots; S415: more scroll, A.WALL_SLOTS).
    A.WALL_X, A.WALL_Y = 19, 264
    ---The counter column's head rows (owner, 2026-12-29: the source line went, its facts are in the badges' hover
    ---texts). S412 (owner, 2026-12-30: "there should be more separation between each row ... its unreadable"): the
    ---blocks (A.counter_blocks) stand at least A.BLOCK_GAP apart, and the wall gave up its fifth row for it. The
    ---Seeker header (portrait 12..64, the title line 40..62); the header words HEAD_Y..98 (HEAD_FONT, bold, over the
    ---slots: TUNED over slot 1, READY-MADE over 2-3), the rings ICON_Y..152 and their two-line labels LABEL_Y..186;
    ---the badge row BADGE_Y..230 (the Decks screen's 36 px badges, from x 14: at most 14..305 with one badge a group)
    ---with "Counter k of n" at its right (COUNTER_OF_X..446, two lines); WHY THIS COUNTER with Build another counter
    ---at its right WHY_HEAD_Y..272; the why lines WHY_Y..358 (six lines at 14 px); the count line COUNT_Y_COUNTER
    ---(COUNT_W wide) with Edit this counter at its right (EDIT_C_*); the wall from WALL_Y_COUNTER, SLOTS_COUNTER
    ---cards (four rows); the status line at STATUS_C_Y.
    ---S414 (owner, 2026-12-30: "this counter section on the right should be more separated from the icons above them.
    ---And the deck icons row should be still more separated from the seeker icon above them"): the header to the
    ---header words, and the badge row to WHY THIS COUNTER, HEAD_GAP apart (the icon row to the badge row 8 px, was
    ---10): the wall moved 20 px into the gap above the status line (it keeps its four rows, to 723; the why lines' box
    ---keeps six lines of WHY_LINE at 11 px: the three longest why lines, 90 characters at WHY_CPL a line).
    A.BLOCK_GAP = 8
    A.HEAD_GAP = 20
    A.HEAD_Y, A.HEAD_H, A.HEAD_FONT = 108, 14, 9
    A.ICON_Y = 124
    A.LABEL_Y, A.LABEL_H = 180, 30
    A.BADGE_Y, A.BADGE_SIZE = 218, 36
    A.COUNTER_OF_X, A.COUNTER_OF_W = 310, 136
    A.WHY_HEAD_Y, A.WHY_HEAD_H = 292, 22
    A.ANOTHER_X, A.ANOTHER_Y, A.ANOTHER_W = 246, 292, 200
    -- (owner, 2026-12-30: "move on the counter right part of the screen all sections a little bit lower vs the
    -- seeker icon row") the rows moved 24 px down; the room is the why box's: three lines show, the rest scrolls
    A.WHY_Y, A.WHY_H, A.WHY_LINES_MAX, A.WHY_FIT_CPL = 316, 42, 6, 80
    A.WHY_LINE, A.WHY_CPL = 13, 71
    A.COUNT_Y_COUNTER, A.COUNT_H, A.COUNT_W = 366, 22, 296
    A.WALL_Y_COUNTER = 396
    A.SLOTS_COUNTER = 28
    ---S415 (owner, 2026-12-30: "The counters card wall should be scrollable if it doesnt fit ... We have to show full
    ---deck"): A.SLOTS / A.SLOTS_COUNTER are the slots a wall SHOWS (its rectangle, A.wall_rect). Each wall declares
    ---WALL_SLOTS (a deck's most distinct cards, DeckBuild.DECK_SIZE_MAX all singles, in whole rows: A.slots) in a
    ---scroll view on that rectangle; a deck with more distinct cards than the wall shows scrolls (A.wall_scrolls).
    A.WALL_SLOTS = math.ceil(((rawget(_G, "DeckBuild") and DeckBuild.DECK_SIZE_MAX) or 50) / A.COLS) * A.COLS
    ---(live 2026-12-30) TTS draws a scroll view's bar whether or not its content fits (AutoHide hides nothing), the
    ---bar takes its width out of the view (the seventh column was cut), and noScrollbars cannot be switched back at
    ---run time. So a wall is declared with no scrollbar (the wheel and a drag scroll it), and a line under a wall
    ---that scrolls says so.
    A.WALL_MORE = "Scroll for more cards"
    A.WALL_MORE_H = 16
    A.EDIT_C_X, A.EDIT_C_Y, A.EDIT_C_W, A.EDIT_C_H = 316, 366, 130, 22
    A.STATUS_C_Y = 732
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
    ---S412: the counter builder's Cancel, beside USE AS COUNTER (in the hint's place, which it hides).
    A.CANCEL_X, A.CANCEL_W = 224, 120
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
    ---S414 (owner, 2026-12-30: "Make bigger separation between each section on the middle ... Less text on initial
    ---UI is better"): the analysis column's sections, MID_GAP apart (A.mid_blocks): the charts (with the deck line),
    ---FINDINGS (its heading FIND_HEAD_H high, the row of FIND_RING rings at FIND_RING_Y, FIND_GAP apart in a group and
    ---FIND_GROUP_GAP between groups, a group's caption under it at FIND_CAP_Y), the detail area (DETAIL_Y, DETAIL_H;
    ---its text DETAIL_PAD inside at DETAIL_FONT: the agent's longest view, at DETAIL_CPL characters and DETAIL_LINE
    ---pixels a line, fits), the suggested changes (SWAPS_Y; at most SWAPS_CHARS characters) over Apply changes
    ---(APPLY_Y), and Play vs Hard with the status line under it (PLAY_Y, MID_STATUS_Y).
    A.MID_GAP = 16
    A.CHARTS_Y, A.CHARTS_H = 62, 134
    A.FIND_Y, A.FIND_HEAD_H = 212, 18
    A.FIND_RING, A.FIND_RING_Y, A.FIND_GAP, A.FIND_GROUP_GAP = 44, 234, 10, 26
    A.FIND_CAP_Y, A.FIND_CAP_H = 280, 14
    A.FIND_GLYPH, A.FIND_PIC = 22, 30
    A.DETAIL_Y, A.DETAIL_H, A.DETAIL_PAD = 310, 122, 10
    A.FIND_AGENT_CAP_PAD = 14 -- the agent caption reaches this far past its ring on each side
    A.DETAIL_FONT, A.DETAIL_LINE, A.DETAIL_CPL = 13, 17, 65
    A.SWAPS_Y, A.SWAPS_H, A.SWAPS_CHARS = 448, 44, 240
    A.APPLY_Y, A.APPLY_H, A.APPLY_GAP = 574, 30, 10
    A.EMPTY_C_Y = 70 -- the counter column's grey area before a deck is loaded starts here, under its title
    -- the suggested changes: a heading, then one row a swap (SWAP_ROWS of SWAP_ROW_H), each with an out and an in mark
    A.SWAPS_HEAD, A.SWAPS_HEAD_H, A.SWAP_ROWS, A.SWAP_ROW_H, A.SWAP_NAME_CHARS = "SUGGESTED CHANGES", 22, 4, 24, 30
    A.SWAP_TILE_W, A.SWAP_ARROW_W = 228, 32 -- two tiles and the arrow between: 228 + 32 + 228 = 488
    A.SWAP_ARROW = "→" -- between the card that goes and the card that comes
    A.PLAY_Y, A.PLAY_H = 650, 52 -- (owner, 2026-12-30: "play vs hard bot button should be bigger (vertically)")
    A.MID_STATUS_Y, A.MID_STATUS_H = 706, 38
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
    ---S412: the counter's builder (A.edit_counter): { seeker, cards, rank, page, note, from = the counter it started
    ---from }, or nil while it is not open. One builder at a time: your column's (A.mode "build") or this one.
    A.cbuild = nil
    A.analysis = nil -- S395: WorkshopAnalysis.analyse of the deck in use
    A.version = 0 -- S395: one more each time the deck in use changes (the link stage tags its requests with it); S416:
    -- each time an analysis starts (A.analyse: the analysed deck changes)
    ---S395: { analysis = set_agent_analysis's table, state = set_agent_state's text }; S414: answered (an answer for
    ---the deck in use), status ("unpaired" | "failed" when no answer will come)
    A.agent = {}
    A.selected = nil -- S414: the FINDINGS slot pressed (1..5), or nil (the detail area shows its hint)
    A._find_memo = nil -- S414: { version, analysis, findings } (A.findings, once per deck in use)
    A.built_counter = nil -- S395: set_built_counter's deck, with its entries
    A.counter_skip = 0 -- S395: how many better candidates "Build another counter" passed over
    A._play = nil -- S419: the Play style the player chose: { key, built, play } for the counter it was chosen on
    A._cands = nil -- S395: the candidates for the deck in use (best first), when known
    A._status_text = nil -- S395: the analysis column's status line from the last action (nil: the play reason)
    A._tiles = {} -- S395: tile slot -> { entry, rect } (the last build paint)
    A._pool_rows = {} -- S395: pool slot -> pool entry (the page shown)
    A._ask = nil -- S400: the link request waited for ({ version, candidates, closed }), or nil
    A._pulse_on = false -- (owner, 2026-12-29) is a request to the agent open (S417: the waiting parts shine)?
    ---S417: the shine's driver: the token of its one frame callback waiting (nil: none; a callback whose token is
    ---not this one does nothing), that callback's Wait id (for Wait.stop), the clock's start (Time.time), and the
    ---containers shown (id -> true).
    A._shine_token = nil
    A._shine_wait_id = nil
    A._shine_t0 = 0
    A._shine_vis = {}
    ---S416: the deck the analysis and the counter were made for (A.analyse): { side (your column then), seeker,
    ---cards (a copy), entries, built }, or nil while none was made (A.analysis_state, through A._an). Kept for the
    ---session (a reopen keeps it).
    A.analysed = nil
    A._kept = false -- S416: "Keep this counter" was pressed for the deck in use (it differs from A.analysed)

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

    ---S412: is the counter's builder open (over the counter column)?
    function A.counter_editing()
        return A.cbuild ~= nil
    end

    ---S412: the builder shown: the counter's while it is open, else your column's build list.
    function A._bs()
        return A.cbuild or A.build
    end

    ---S412: the column the builder is over ("counter" | "mine").
    function A.build_col()
        return A.cbuild and "counter" or "mine"
    end

    ---S412: is a builder open (your column in build mode, or the counter's builder)?
    function A._builder_on()
        return A.is_open and (A.mode == "build" or A.cbuild ~= nil)
    end

    ---S412: may `color` use the builder shown? Your column's: A.may_change; the counter's is everyone's, as its
    ---column.
    function A._may_build(color)
        return A.cbuild ~= nil or A.may_change(color)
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

    ---S420: is the connector paired (AgentLink.paired, what the menu card asks)? No AgentLink: no. Unpaired, the
    ---Workshop shows its unpaired form (A.PAIR_TEXT, Play vs Normal Bot, no agent waited for). Never throws.
    ---@return boolean
    function A.paired()
        local l = rawget(_G, "AgentLink")
        if type(l) ~= "table" or type(l.paired) ~= "function" then
            return false
        end
        local ok, p = pcall(l.paired)
        return ok and p == true
    end

    ---S420: the Analyse button's label, paired or not (the agent builds a counter only paired).
    ---@return string
    function A.analyse_text()
        return A.paired() and A.ANALYSE_TEXT or A.ANALYSE_LOCAL_TEXT
    end

    ---S416: a text fit for a declared XML attribute ("&" and the brackets and quotes escaped).
    function A._xml_esc(s)
        return (tostring(s or ""):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"))
    end

    ---S416: the analysed deck (A.analysed) while it belongs to your column as it is (a new column, A.sides.mine
    ---replaced, has none), else nil.
    function A._an()
        local a = A.analysed
        if a ~= nil and a.side == A.sides.mine then
            return a
        end
        return nil
    end

    ---S416: does your deck in use hold the same Seeker and card list as `a` (A.analysed)?
    ---@return boolean
    function A._same_deck(a)
        local s = A.sides.mine
        if not (a and s and s.custom and a.seeker == s.seeker) then
            return false
        end
        local x, y = a.cards or {}, s.custom.cards or {}
        for k, n in pairs(x) do
            if y[k] ~= n then
                return false
            end
        end
        for k, n in pairs(y) do
            if x[k] ~= n then
                return false
            end
        end
        return true
    end

    ---S416: the state of the analysis and counter columns for the deck in use: "none" (no deck), "ready" (a deck, no
    ---analysis made yet: the columns are empty and A.ANALYSE_TEXT shows), "analysed" (made for this deck), "stale"
    ---(made for another deck: the cover with its two buttons) or "kept" (made for another deck, kept by the player).
    ---@return string
    function A.analysis_state()
        if not A.loaded() then
            return "none"
        end
        local a = A._an()
        if a == nil then
            return "ready"
        end
        if A._same_deck(a) then
            return "analysed"
        end
        return A._kept and "kept" or "stale"
    end

    ---S416: do the columns show an analysis the player may use (analysed, or kept)?
    ---@return boolean
    function A._shows_analysis()
        local st = A.analysis_state()
        return st == "analysed" or st == "kept"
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
        -- (S416) the candidates of the deck the analysis was made for
        local s = A._an()
        local wc = rawget(_G, "WorkshopCounter")
        if s and wc and wc.pick then
            local ok, c = pcall(wc.pick, s.seeker, s.cards, A.analysis, skip)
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

    ---The deck in use changed (an import, USE THIS DECK, Apply changes). S416: nothing is computed or asked on the
    ---change itself (A.analyse does that):
    ---* no analysis made yet ("ready"): nothing to keep; the screen waits for A.ANALYSE_TEXT;
    ---* the same Seeker and list as the analysed deck: nothing is stale (a request in flight for it goes on);
    ---* another deck: the analysis and the counter stay as they are, for the analysed deck, under the cover
    ---  ("stale"). A request in flight is cancelled (its pulse stops; a counter still awaited falls back to the best
    ---  ready-made list, A.BUILD_STOPPED; its late answer is dropped, A._on_link_state), and a builder open on the
    ---  counter closes (A.STALE_EDIT_DROPPED). A.version moves on only when an analysis starts (A._start_analysis).
    function A._deck_changed()
        local a = A._an()
        if a == nil then
            A._link_cancel()
            A.agent = {}
            A.selected = nil
            A.built_counter = nil
            A.cbuild = nil
            A.counter_skip = 0
            A._status_text = nil
            A.analysis = nil
            A._cands = nil
            A.sides.counter = nil
            return
        end
        if A._same_deck(a) then
            A._kept = false
            return
        end
        A._kept = false
        A._status_text = nil
        local flight = A.building()
        A._link_cancel()
        if flight then
            A.agent.status = "failed"
            A._counter_fallback(A.BUILD_STOPPED)
        end
        if A.cbuild ~= nil then
            A.cbuild = nil
            A._zoom_drop_builder()
            if A.sides.counter then
                A.sides.counter.status = A.STALE_EDIT_DROPPED
            end
        end
    end

    ---S416: "Analyse deck & build counter" / "Analyse the new deck": the deck in use becomes the analysed deck and
    ---the flow the change of a deck ran before S416 runs (A._start_analysis). Not when it is analysed already. Online
    ---only your deck's owner (A.may_change).
    ---@return boolean started
    function A.analyse(color)
        if not (A.is_open and A.loaded()) or not A.may_change(color) then
            return false
        end
        if A.analysis_state() == "analysed" then
            return false
        end
        local s = A.sides.mine
        A.analysed = {
            side = s,
            seeker = s.seeker,
            cards = DeckBuild.copy_cards(s.custom.cards),
            entries = s.custom.entries or {},
            built = s.custom.built == true,
        }
        A._kept = false
        A._start_analysis()
        A.paint()
        return true
    end

    ---S416: "Keep this counter": the cover goes; the analysis and the counter made for the earlier deck stay usable
    ---(A.KEPT_LINE says so). Only while the cover is up.
    ---@return boolean kept
    function A.keep_counter(color)
        if not A.is_open or A.analysis_state() ~= "stale" or not A.may_change(color) then
            return false
        end
        A._kept = true
        A.paint()
        return true
    end

    ---The analysis of the analysed deck (A.analysed): a new analysis and new candidates; the agent's comment and the
    ---counter's place in the candidates belong to the old deck and go (before S416: A._deck_changed, on every change).
    ---(owner, 2026-12-29) The built counter STAYS, marked `stale` ("made against your previous list"), and stays
    ---picked if it was, until the agent's next counter replaces it (A.set_built_counter): a change of the deck
    ---(Apply changes above all) must not take the agent's counter off the screen and out of the test game. It goes
    ---only when its Seeker is now your own.
    function A._start_analysis()
        local s = A._an()
        local kept = A.built_counter
        local was_picked = kept ~= nil and A.sides.counter ~= nil and A.sides.counter.choice == "built"
        if kept and kept.seeker == s.seeker then
            kept = nil
        end
        -- (S420 fix round: a counter the player edited, kept across a pairing, was made for this very deck)
        if kept and not kept._fresh then
            kept.stale = true
        end
        if kept then
            kept._fresh = nil
        end
        A.version = A.version + 1
        A.agent = {}
        -- (S414) a new deck: nothing of the old one's FINDINGS is selected
        A.selected = nil
        A.built_counter = kept
        -- (S412) the counter's builder was on the old deck's counter
        local dropped = A.cbuild ~= nil
        A.cbuild = nil
        A.counter_skip = 0
        A._status_text = nil
        A.analysis = A._analyse(s.seeker, s.cards)
        A._cands = A._candidates(s.seeker, s.cards, A.analysis)
        A._set_counter()
        if kept and was_picked and A.sides.counter then
            A.sides.counter.choice = "built"
        end
        -- (S420) unpaired: no counter is built; the column opens on the recommended ready-made list
        if not A.paired() and not (kept and was_picked) then
            A._recommended_slot(A.sides.counter)
        end
        -- (S400) the old deck's request goes; the agent is asked about this one. (S414) A builder that was open on the
        -- counter is closed by the new work: one line says its unsaved edit went.
        if A._link_ask() and dropped and A.sides.counter then
            A.sides.counter.status = A.EDIT_DROPPED
        end
    end

    -- =================================================================
    -- S400: the agent link (AgentLink.workshop_*, lua/agent_link.lua)
    -- =================================================================

    ---AgentLink, when loaded (a spec may load this screen alone).
    function A._link()
        local l = rawget(_G, "AgentLink")
        return type(l) == "table" and l or nil
    end

    ---S420: the counter column on its Seeker's ready-made list to open on. S421 (owner, 2026-12-31): the list that
    ---scores best against your deck (A.best_choice; was the Male Lab pick's slot); none known: the candidate's own
    ---list (always available). A list the player picked stays.
    function A._recommended_slot(s)
        if not s or s.chosen then
            return
        end
        local best = A.best_choice(s)
        local key = (best == "ranked") and "counter_mgg" or "mstats"
        if best and A.icon_available("counter", key) then
            s.choice = best
        end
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

    ---S416: the parts the agent still owes, greyed: the suggested changes' placeholder rows (shown while the agent
    ---works) and the counter column's building panel (shown by A._paint_side). S417: one colour each, no fade (the
    ---shine crosses them, A._shine_paint); at rest the placeholder goes.
    function A._paint_waiting()
        A._paint("engineAnalyserBuilding", "color", A.BUILDING_COLOR)
        A._paint("engineAnalyserSwapsWait", "active", A._pulse_on and "true" or "false")
    end

    ---The counter column's icons painted again (the Built counter's second line follows the pulse).
    function A._repaint_counter_icons()
        if A.is_open and A.loaded() and A.sides.counter then
            A._paint_side("counter")
        end
    end

    -- =================================================================
    -- S417 (owner, 2026-12-30): the shine over the waiting parts
    -- =================================================================

    ---May the shine show: its picture is registered (Setup.SHINE_URL filled in)? Never throws.
    ---@return boolean
    function A.shine_ready()
        local setup = rawget(_G, "Setup")
        local url = (type(setup) == "table") and setup.SHINE_URL or nil
        return type(url) == "string" and url ~= ""
    end

    ---A band's width for an element `w` pixels wide.
    function A.shine_band_w(w)
        return math.max(A.SHINE_BAND_MIN, math.floor(w * A.SHINE_BAND_FRAC + 0.5))
    end

    ---The elements that shine, each { key, id (its clip container), band (the band's Image), w, h (the element's
    ---size, the container's), bw (the band's width), awaits }: "work" shines while a request is open (the Built
    ---counter, the agent's FINDINGS icon, the suggested changes' placeholder tiles), "counter" only while the counter
    ---is awaited too (A.counter_pending: the building panel).
    ---@return table[]
    function A.shine_spots()
        local wr = A.wall_rect("counter")
        local out = {}
        local function add(key, w, h, awaits)
            out[#out + 1] = {
                key = key,
                id = A.PREFIX .. "Shine_" .. key,
                band = A.PREFIX .. "ShineBand_" .. key,
                w = w,
                h = h,
                bw = A.shine_band_w(w),
                awaits = awaits,
            }
        end
        add("Built", A.ICON_RING, A.ICON_RING, "work")
        add("Agent", A.FIND_RING, A.FIND_RING, "work")
        add("Building", wr.w, wr.y + wr.h - A.BADGE_Y, "counter")
        for k = 1, A.SWAP_WAIT_ROWS do
            for j = 1, 2 do
                add("SwapWait_" .. k .. "_" .. j, A.SWAP_TILE_W, A.SWAP_ROW_H - 2, "work")
            end
        end
        return out
    end

    ---The spot of `key` (A.shine_spots), or nil.
    function A._shine_spot(key)
        for _, s in ipairs(A.shine_spots()) do
            if s.key == key then
                return s
            end
        end
        return nil
    end

    ---One clip container over its element (centred in its parent, the element's size): TTS XML has no Mask, but a
    ---VerticalScrollView clips its children to its rectangle; with no bar, its content a transparent panel of its
    ---size holding the band, declared fully left of it. Declared hidden; the band takes no pointer.
    function A._shine_xml(xml, key)
        local s = A._shine_spot(key)
        local f = string.format
        xml[#xml + 1] = f(
            '<VerticalScrollView id="%s" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="0 0" width="%d" height="%d" noScrollbars="true" movementType="Clamped"'
                .. ' color="#00000000">',
            s.id,
            s.w,
            s.h + A.SHINE_CLIP_PAD
        )
        xml[#xml + 1] = f(
            '<Panel raycastTarget="false" rectAlignment="UpperLeft" width="%d" height="%d" color="#00000000">',
            s.w,
            s.h + A.SHINE_CLIP_PAD
        )
        -- (the picture named only while it is registered; A._shine_paint names it at run time)
        xml[#xml + 1] = f(
            '<Image id="%s" raycastTarget="false"%s rectAlignment="UpperLeft" offsetXY="%d 0" width="%d"'
                .. ' height="%d" color="#FFFFFF00" />',
            s.band,
            A.shine_ready() and f(' image="%s"', A.SHINE_IMAGE) or "",
            -s.bw,
            s.bw,
            s.h
        )
        xml[#xml + 1] = "</Panel></VerticalScrollView>"
    end

    ---An icon's XML (DecksUI.icon_xml's lines in `ring`) appended to `xml` with the shine of `key` inside its ring,
    ---just before its click button `button_id` (over its picture and glyph, under the button: the click and hover
    ---stay the button's). A ring without that button (its layout changed) is appended with no shine.
    function A._ring_with_shine(xml, ring, button_id, key)
        local mark = '<Button id="' .. button_id .. '"'
        for _, line in ipairs(ring) do
            if line:sub(1, #mark) == mark then
                A._shine_xml(xml, key)
            end
            xml[#xml + 1] = line
        end
    end

    ---The shine's clock now (Time.time), or nil where there is none.
    function A._shine_now()
        local t = rawget(_G, "Time")
        local now = t and t.time
        return type(now) == "number" and now or nil
    end

    ---Frames between two steps: SHINE_ONLINE_FRAMES while more than one player is seated, else 1.
    function A._shine_frames()
        local p = rawget(_G, "Player")
        local ok, players = pcall(function()
            return p.getPlayers()
        end)
        if ok and type(players) == "table" and #players > 1 then
            return A.SHINE_ONLINE_FRAMES
        end
        return 1
    end

    ---Every band at the clock's `now`: in the pass (u = its fraction, 0..1) at x = -bw + u * (w + bw), from fully
    ---left of its element to fully right of it, its strength SHINE_PEAK * sin(pi * u); in the pause parked fully right
    ---and unseen. A spot whose awaited thing is not awaited is hidden. Writes through the repaint's cache: a value
    ---that did not change is not sent.
    function A._shine_paint(now)
        local u = ((now - A._shine_t0) % A.SHINE_PERIOD_S) / A.SHINE_PASS_S
        local pending = A.counter_pending()
        for _, s in ipairs(A.shine_spots()) do
            if s.awaits ~= "counter" or pending then
                A._paint(s.band, "image", A.SHINE_IMAGE)
                local x, a = s.w, 0
                if u < 1 then
                    x = math.floor(-s.bw + u * (s.w + s.bw) + 0.5)
                    a = math.floor(A.SHINE_PEAK * math.sin(math.pi * u) + 0.5)
                end
                A._paint(s.band, "offsetXY", string.format("%d 0", x))
                A._paint(s.band, "color", string.format("#FFFFFF%02X", a))
                A._paint(s.id, "active", "true")
                A._shine_vis[s.id] = true
            elseif A._shine_vis[s.id] then
                A._paint(s.id, "active", "false")
                A._shine_vis[s.id] = nil
            end
        end
    end

    ---Arm the shine's next step: ONE frame callback (its token in A._shine_token; a callback of an older token does
    ---nothing). A Wait.frames that runs its callback at once (a spec's inline mock) would make a loop with no end:
    ---then the shine stops.
    ---@return boolean armed
    function A._shine_arm()
        local wait = rawget(_G, "Wait")
        if not (wait and wait.frames) then
            A._shine_stop()
            return false
        end
        local token = {}
        local returned, inline = false, false
        A._shine_token = token
        local id = wait.frames(function()
            if not returned then
                inline = true
                return
            end
            if A._shine_token ~= token then
                return
            end
            A._shine_token = nil
            A._shine_wait_id = nil
            A._shine_tick()
        end, A._shine_frames())
        returned = true
        if inline then
            A._shine_stop()
            return false
        end
        A._shine_wait_id = id
        return true
    end

    ---One step: the request still open, every band painted at the clock and the next step armed; the request over
    ---(no stop call reached it), the wait stopped.
    function A._shine_tick()
        if not A._pulse_on then
            A._shine_stop()
            return
        end
        if not A.building() then
            A._pulse_stop()
            return
        end
        local now = A._shine_now()
        if now == nil then
            A._shine_stop()
            return
        end
        A._shine_paint(now)
        A._shine_arm()
    end

    ---Start the shine (the wait started). One driver at most: a running one goes on. Nothing where the picture is
    ---not registered, or there is no Wait.frames or clock.
    function A._shine_start()
        if A._shine_token ~= nil or not A._pulse_on or not A.shine_ready() then
            return
        end
        local wait = rawget(_G, "Wait")
        local now = A._shine_now()
        if not (wait and wait.frames) or now == nil then
            return
        end
        A._shine_t0 = now
        if A._shine_arm() then
            A._shine_paint(now)
        end
    end

    ---Stop the shine: its frame callback stopped (Wait.stop; where there is none, it runs once more and does nothing)
    ---and every container shown hidden.
    function A._shine_stop()
        local id = A._shine_wait_id
        A._shine_token = nil
        A._shine_wait_id = nil
        local wait = rawget(_G, "Wait")
        if id ~= nil and wait and wait.stop then
            pcall(wait.stop, id)
        end
        for sid in pairs(A._shine_vis) do
            A._paint(sid, "active", "false")
        end
        A._shine_vis = {}
    end

    ---Start the wait (a request was just asked): the placeholders show, the waiting parts shine. One at most.
    function A._pulse_start()
        if A._pulse_on or not A.building() then
            return
        end
        A._pulse_on = true
        A._shine_start()
        A._repaint_counter_icons()
    end

    ---Stop the wait (the answer came, the request was refused, failed or cancelled, the Workshop closed): the shine
    ---stops, the placeholders go, the second line back to the counter's own.
    function A._pulse_stop()
        if not A._pulse_on then
            return
        end
        A._pulse_on = false
        A._shine_stop()
        A._paint_waiting()
        A._repaint_counter_icons()
        -- (S416: with the suggested changes' line, back where the placeholder was)
        A._repaint_findings()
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
        -- (S416) only for a deck analysed on the button
        if not (A.is_open and A.loaded()) or A.analysis_state() ~= "analysed" then
            return false
        end
        if not l then
            A.agent.status = "unpaired"
            A._counter_fallback(nil)
            A._repaint_findings()
            return false
        end
        if not A._link_paired(l) then
            A.agent.status = "unpaired"
            A._counter_fallback(nil)
            -- (S420 fix round: no line of its own: the AI analysis icon's detail says what it needs)
            A._repaint_findings()
            return false
        end
        local token = { version = A.version }
        A._ask = token
        A.agent.status = nil
        -- (S412, owner 2026-12-30: "select by default the agent-built counter deck") the Built counter is the
        -- choice while it is built, unless the player picked a list for this deck already or a counter is kept
        local cs = A.sides.counter
        if cs and not cs.chosen and A.built_counter == nil then
            cs.choice = "built"
            cs.status = nil
        end
        -- (owner, 2026-12-29) the Built counter pulses until the request ends (S414: the agent's FINDINGS icon too)
        A._pulse_start()
        A._repaint_counter_icons()
        A._paint_actions()
        A._repaint_findings()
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
                A.agent.status = "failed"
                A._pulse_stop()
                A.set_agent_state("Your agent could not be asked: " .. tostring(err))
                A._counter_fallback(A.BUILD_FAILED)
                A._repaint_counter_icons()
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
            -- (S414) no answer will come: the agent's icon is dimmed with the reason
            if state ~= "done" then
                local unpaired = state == "failed" and type(data) == "table" and data.reason == "not_paired"
                A.agent.status = unpaired and "unpaired" or "failed"
            end
            A._pulse_stop()
        end
        A.set_agent_state(text or tostring(state))
        if state ~= "done" or type(data) ~= "table" then
            -- (S412) a refusal or a failure: the grey panel does not wait for a counter that will not come
            if state == "refused" or state == "failed" then
                A._counter_fallback(A.BUILD_FAILED)
                -- (S414) the counter work is over: Edit this counter is no longer locked
                A._repaint_counter_icons()
            end
            return
        end
        -- (fix round) the agent answered for this deck: a reopened Workshop does not ask again
        A.agent.answered = true
        if type(data.analysis) == "table" then
            -- (S414) the answer is the main event: its view is shown, unless the player is reading another finding
            if A.selected == nil then
                A.selected = #A.FIND_SLOTS
            end
            A.set_agent_analysis(data.analysis, token.version)
        else
            A._repaint_findings()
        end
        local why_not = A.BUILD_FAILED
        if type(data.counter) == "table" and type(data.counter.cards) == "table" then
            -- S414 (owner, 2026-12-30: "the new counter should overwrite existing one, unless deck building agent
            -- decides to keep user edits in"): the agent's counter always replaces the built one, an edited one
            -- included; the request told the agent which cards the player had added and removed (A.request)
            local ok, lines = A.set_built_counter(A._built_from(data.counter, token.candidates), false, token.version)
            if not ok then
                why_not = "The agent's counter deck was not taken: "
                    .. tostring((lines and lines[1]) or "it broke a rule")
                A.say_status("counter", why_not)
            end
        end
        -- (S412) answered without a counter it could use: the best ready-made list, as before S412
        A._counter_fallback(why_not)
        A._repaint_counter_icons()
    end

    ---S412: is the Built counter the choice while the agent has not built it (the grey panel shows)?
    ---@return boolean
    function A.counter_pending()
        local s = A.sides.counter
        return A.loaded() and s ~= nil and s.choice == "built" and A.built_counter == nil
    end

    ---S412: the agent will not build the counter (refused, failed, an answer without a usable counter, not paired):
    ---while the grey panel waits for it, the counter column goes to its best ready-made candidate, as before S412,
    ---and `line` (nil: none) is said on its status line. Nothing changes while a counter is shown.
    ---@return boolean fell_back
    function A._counter_fallback(line)
        if not A.counter_pending() then
            return false
        end
        local s = A.sides.counter
        local cand = s.candidate
        s.choice = (cand and cand.kind == "ranked") and "ranked" or "community"
        s.status = line
        if A.is_open then
            A._paint_side("counter")
            A._paint_actions()
        end
        return true
    end

    ---S395: what the link stage sends the agent: the deck in use, its analysis and the three best candidates. nil
    ---before a deck is in use.
    ---@return table|nil { version, seeker, cards, analysis, candidates }
    function A.request()
        -- (S416) the deck the analysis is made for (the deck in use, when the agent is asked)
        local s = A._an()
        if not A.loaded() or s == nil then
            return nil
        end
        local top = {}
        for i = 1, math.min(3, #(A._cands or {})) do
            top[i] = A._cands[i]
        end
        return {
            version = A.version,
            seeker = s.seeker,
            cards = DeckBuild.copy_cards(s.cards),
            analysis = A.analysis,
            candidates = top,
            -- (S414) only when the built counter is one the player edited
            counter_edits = A._counter_edits(),
        }
    end

    ---S414: the player's edits of the built counter, for the agent building the next one (it may keep them): {
    ---seeker, from_kind ("built": the agent's counter; "community" | "ranked": a ready-made list), from_name (that
    ---list's title), added = { [name] = copies }, removed = { [name] = copies } } against the list the edits were made
    ---on (built_counter.edited_from), at most A.EDITS_MAX names a side (by name), deck cards of the card data only.
    ---nil when the built counter is not an edited one, or nothing differs.
    ---@return table|nil
    function A._counter_edits()
        local b = A.built_counter
        local from = b and b.edited and b.edited_from
        if type(from) ~= "table" or type(from.cards) ~= "table" or type(b.cards) ~= "table" then
            return nil
        end
        local function diff(a, z)
            local names = {}
            for name, n in pairs(a) do
                local cd = type(CARD_DB) == "table" and CARD_DB[name] or nil
                if type(name) == "string" and type(n) == "number" and n > (z[name] or 0) and type(cd) == "table" then
                    names[#names + 1] = name
                end
            end
            table.sort(names)
            local out = {}
            for i = 1, math.min(#names, A.EDITS_MAX) do
                out[names[i]] = a[names[i]] - (z[names[i]] or 0)
            end
            return out, #names
        end
        local added, na = diff(b.cards, from.cards)
        local removed, nr = diff(from.cards, b.cards)
        if na + nr == 0 then
            return nil
        end
        return {
            seeker = b.seeker,
            from_kind = from.kind,
            from_name = from.name,
            added = added,
            removed = removed,
        }
    end

    ---S414: is counter work of the agent pending (the first build, the rebuild after a change of your deck: a request
    ---open)? Edit this counter waits for it.
    ---@return boolean
    function A.counter_work_pending()
        return A.building()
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
        if s.choice == "built" and not A.built_counter then
            -- (S412) the Built counter is the choice and the agent is building it: nothing to show or play yet
            return { seeker = nil, kind = "pending", name = "Built counter", why = {}, own = false, entries = {} }
        end
        if s.choice == "built" and A.built_counter then
            local b = A.built_counter
            local by = b.edited and A.EDITED_LABEL or "Built by the agent"
            return {
                seeker = b.seeker,
                kind = "built",
                name = "Built counter",
                source = b.stale and A.BUILT_STALE or (b.based_on and (by .. " from " .. tostring(b.based_on)) or by),
                stale = b.stale == true,
                edited = b.edited == true,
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
        -- (S416) against the deck the analysis is made for
        local mine = A._an()
        local why = {}
        if wc and type(wc.why_of) == "function" and mine then
            local ok, res = pcall(wc.why_of, mine.seeker, mine.cards, A.analysis, seeker, kind, name)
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
            -- (S412) also while the agent builds it: the grey panel is the choice until it comes
            return A.built_counter ~= nil or A.building()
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
    ---where the pick came from (DecksUI.MALELAB_LINE2; S418: and its picture, DecksUI.MALELAB_ICON_BY_FROM, both by
    ---the generated `from`); another list its source's icon and "ready-made list". The
    ---Built counter: made for your deck, for your previous list, not built yet, or the agent at work (A.building).
    ---@return string paint_key
    ---@return string|nil on_text
    ---@return string|nil off_text
    ---@return string|nil image S418: the Male Lab pick's picture by where it came from (DecksUI.MALELAB_ICON_BY_FROM,
    ---the same `from` as its second line); nil: the paint key's own picture
    function A._slot_look(s, key)
        if key == "counter_built" then
            local b = A.built_counter
            -- (S420) unpaired, with no counter built: greyed, with what it needs
            if b == nil and not A.building() and not A.paired() then
                return key, nil, A.LINE2_NEEDS_AGENT
            end
            if A.building() then
                local t = b and A.LINE2_UPDATING or A.LINE2_BUILDING
                return key, t, t
            end
            -- (S416) also a counter made for the deck before a change of yours (covered or kept)
            local old = A.analysis_state() == "stale" or A.analysis_state() == "kept"
            if b and (b.stale or old) then
                return key, A.LINE2_STALE, nil
            end
            return key, (b and b.edited) and A.LINE2_EDITED or nil, nil
        end
        local choice = A.ICON_CHOICE[key]
        local off = DecksUI.off_line2(s, (key == "counter_mgg") and "ranked" or key)
        -- S421 (owner, 2026-12-31): the slots keep their own icons and names (no "Recommended" relabel, no merged
        -- picture: the Workshop knows which list scores best against your deck); that slot says so
        return key, (A.best_choice(s) == choice) and A.LINE2_BEST or A.LINE2_LIST, off
    end

    ---S421: the ready-made slot ("community" | "ranked") holding the list WorkshopCounter scores best against your
    ---deck among the ones the counter column's Seeker shows: the first candidate (A._cands, best first) of that Seeker
    ---whose list a slot shows (A._counter_view). nil: none of its lists is a candidate.
    ---@return string|nil
    function A.best_choice(s)
        if not s then
            return nil
        end
        for _, c in ipairs(A._cands or {}) do
            if c.seeker == s.seeker and (c.kind == "community" or c.kind == "ranked") then
                local v = A._counter_view(s, c.kind)
                if v and v.name == c.name then
                    return c.kind
                end
            end
        end
        return nil
    end

    function A.picked_icon(side)
        local s = A.sides[side]
        if not s then
            return nil
        end
        if side == "counter" then
            local c = A.choice_of(side)
            if c and c.kind == "pending" then
                return "counter_built"
            end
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

    ---S412: the slots a column's wall shows (the counter's has four rows, for the room its head rows needed). S415:
    ---was A.slots.
    function A.shown_slots(side)
        return (side == "counter") and A.SLOTS_COUNTER or A.SLOTS
    end

    ---S415: the slots a wall declares and paints (every distinct card of a legal deck; the shown ones scroll).
    function A.slots(_side)
        return A.WALL_SLOTS
    end

    ---S415: a wall's rectangle on screen, in column pixels { x, y, w, h }: its shown rows (its scroll view's place).
    function A.wall_rect(side)
        local rows = math.ceil(A.shown_slots(side) / A.COLS)
        return {
            x = A.WALL_X,
            y = A.wall_y(side),
            w = A.COLS * A.CARD_W + (A.COLS - 1) * A.CARD_GAP,
            h = rows * A.CARD_H + (rows - 1) * A.CARD_GAP,
        }
    end

    ---S415: the height of a wall's scrolled content for `n` cards: whole rows, never less than the wall shows.
    function A.wall_content_h(side, n)
        local shown = math.ceil(A.shown_slots(side) / A.COLS)
        local rows = math.max(shown, math.ceil((n or 0) / A.COLS))
        return rows * A.CARD_H + (rows - 1) * A.CARD_GAP
    end

    ---S415: does `side`'s wall (mine / counter) hold more distinct cards than it shows (so it scrolls)?
    function A.wall_scrolls(side)
        if side ~= "mine" and side ~= "counter" then
            return false
        end
        local s = A.sides[side]
        return #((s and s.entries) or {}) > A.shown_slots(side)
    end

    ---S415: paint a wall's slots from `entries`, its content's height and its view's width (the bar's gutter when it
    ---scrolls).
    function A._paint_wall(side, entries)
        local cap = A.CAPS[side]
        DecksUI.paint_wall_slots(A.PREFIX, cap, entries, A.slots(side), A.CARD_W, A.CARD_H)
        local r = A.wall_rect(side)
        local scrolls = #entries > A.shown_slots(side)
        A._paint(A.PREFIX .. "WallLay_" .. cap, "height", tostring(A.wall_content_h(side, #entries)))
        A._paint(A.PREFIX .. "WallScroll_" .. cap, "width", tostring(r.w))
        A._paint(A.PREFIX .. "WallMore_" .. cap, "active", scrolls and "true" or "false")
    end

    ---S412: the counter column's blocks as rectangles in column pixels { x, y, w, h }, from the layout constants: the
    ---Seeker header, the icon row with its header words and labels, the badge row, WHY THIS COUNTER with its lines,
    ---the count line with Edit this counter, the wall and the status line. Each stands A.BLOCK_GAP below the one before
    ---(s412 checks the declared XML against it).
    function A.counter_blocks()
        local rows = math.ceil(A.SLOTS_COUNTER / A.COLS)
        local wall_w = A.COLS * A.CARD_W + (A.COLS - 1) * A.CARD_GAP
        return {
            { name = "header", x = 14, y = 12, w = 434, h = 52 },
            { name = "icons", x = A.ICON_X0, y = A.HEAD_Y, w = 3 * A.ICON_STEP, h = A.LABEL_Y + A.LABEL_H - A.HEAD_Y },
            { name = "badges", x = 14, y = A.BADGE_Y, w = 432, h = A.BADGE_SIZE },
            { name = "why", x = 14, y = A.WHY_HEAD_Y, w = 432, h = A.WHY_Y + A.WHY_H - A.WHY_HEAD_Y },
            -- (the count line and Edit this counter at its right: one row)
            { name = "count", x = 14, y = A.COUNT_Y_COUNTER, w = 432, h = A.COUNT_H },
            {
                name = "wall",
                x = A.WALL_X,
                y = A.WALL_Y_COUNTER,
                w = wall_w,
                h = rows * A.CARD_H + (rows - 1) * A.CARD_GAP,
            },
            { name = "status", x = 14, y = A.STATUS_C_Y, w = 432, h = 18 },
        }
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

    ---One Button. `o` = { id, handler, text, x, y, w, h, size, gold, hidden (S416: declared inactive) }.
    function A._button(xml, o)
        local C = DecksUI.COLOR
        xml[#xml + 1] = string.format(
            '<Button id="%s"%s onClick="%s" text="%s" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                .. ' height="%d" fontSize="%d" fontStyle="Bold" textColor="%s" colors="%s" />',
            o.id,
            o.hidden and ' active="false"' or "",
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
        local wr = A.wall_rect(side)
        local wall_w, wall_h = wr.w, wr.h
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
        else
            -- S395: the candidate's source line, why it was chosen, and the next candidate
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserCounterInfo" active="false" raycastTarget="false"'
                    .. ' rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d" color="#00000000">',
                A.COL_W.counter,
                A.COL_H
            )
            -- (owner, 2026-12-29) the credit badges of the deck shown, under the icons (A._counter_badges); they took
            -- the place of the source line and say what the hint line said
            DecksUI._badges_xml(xml, cap, A.badge_row())
            A._text(xml, {
                id = "engineAnalyserWhyHead",
                text = "WHY THIS COUNTER",
                x = 14,
                y = A.WHY_HEAD_Y,
                w = 220,
                h = A.WHY_HEAD_H,
                size = 12,
                bold = true,
                color = C.gold,
            })
            -- the why lines scroll in their box (three lines show); the layout's height is written with the text
            xml[#xml + 1] = string.format(
                '<VerticalScrollView id="engineAnalyserWhyScroll" rectAlignment="UpperLeft" offsetXY="14 -%d"'
                    .. ' width="432" height="%d" verticalScrollbarVisibility="AutoHide" movementType="Clamped"'
                    .. ' color="#00000000" scrollbarBackgroundColor="#66666655">',
                A.WHY_Y,
                A.WHY_H
            )
            xml[#xml + 1] = string.format(
                '<VerticalLayout id="engineAnalyserWhyLay" height="%d" padding="0 14 0 0"'
                    .. ' childForceExpandHeight="true">',
                A.WHY_H
            )
            xml[#xml + 1] = string.format(
                '<Text id="engineAnalyserWhy" text="" fontSize="11" color="%s" alignment="UpperLeft"'
                    .. ' horizontalOverflow="Wrap" />',
                C.text
            )
            xml[#xml + 1] = "</VerticalLayout></VerticalScrollView>"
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
            -- (S412) the icon row in one panel: the builder over this column hides it at once
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserCounterIcons" raycastTarget="false" rectAlignment="UpperLeft"'
                    .. ' offsetXY="0 0" width="%d" height="%d" color="#00000000">',
                A.COL_W.counter,
                A.COL_H
            )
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
            -- the three icons (S417: the Built counter's with its shine, A._ring_with_shine)
            for n = 1, 3 do
                local ix = A.ICON_X0 + (n - 1) * A.ICON_STEP
                local ring = (n == 1) and {} or xml
                DecksUI.icon_xml(ring, {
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
                if n == 1 then
                    A._ring_with_shine(xml, ring, A.PREFIX .. "Icon_" .. cap .. "_1", "Built")
                end
            end
            xml[#xml + 1] = "</Panel>"
            -- S412: the grey panel while the agent builds the counter (the empty wall's look), from the badge row
            -- down to the wall's end
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserBuilding" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                    .. ' offsetXY="%d -%d" width="%d" height="%d" color="#1B151799">',
                A.WALL_X,
                A.BADGE_Y,
                wall_w,
                wy + wall_h - A.BADGE_Y
            )
            -- (S417) the shine under its text
            A._shine_xml(xml, "Building")
            xml[#xml + 1] = f(
                '<Text id="engineAnalyserBuildingText" raycastTarget="false" text="%s" fontSize="16" color="%s"'
                    .. ' alignment="MiddleCenter" horizontalOverflow="Wrap" />',
                A.BUILDING_TEXT,
                C.text
            )
            xml[#xml + 1] = "</Panel>"
            -- S412: the builder on the counter shown (A.edit_counter)
            A._button(xml, {
                id = "engineAnalyserEditCounter",
                handler = "onAnalyserEditCounter",
                text = A.EDIT_COUNTER_TEXT,
                x = A.EDIT_C_X,
                y = A.EDIT_C_Y,
                w = A.EDIT_C_W,
                h = A.EDIT_C_H,
                size = 12,
            })
            -- S414: over it while the agent works on the counter (the button greyed): why, on hover (declared)
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserEditLock" active="false" tooltip="%s" tooltipPosition="Above"'
                    .. ' rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="%d" color="#00000000" />',
                A.EDIT_LOCKED_TIP,
                A.EDIT_C_X,
                A.EDIT_C_Y,
                A.EDIT_C_W,
                A.EDIT_C_H
            )
        end
        A._text(xml, {
            id = "engineAnalyserCount_" .. cap,
            x = 14,
            y = (side == "mine") and (wy - 26) or A.COUNT_Y_COUNTER,
            w = (side == "mine") and 310 or A.COUNT_W,
            h = A.COUNT_H,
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
        -- S415: the slots scroll in the wall's rectangle (a deck with more distinct cards than it shows); the
        -- content's height and the view's width are written at paint time (A._paint_wall)
        xml[#xml + 1] = f(
            '<VerticalScrollView id="%sWallScroll_%s" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                .. ' height="%d" verticalScrollbarVisibility="AutoHide" movementType="Clamped" color="#00000000"'
                .. ' noScrollbars="true">',
            A.PREFIX,
            cap,
            wr.x,
            wr.y,
            wall_w,
            wall_h
        )
        xml[#xml + 1] = f(
            '<Panel id="%sWallLay_%s" rectAlignment="UpperLeft" width="%d" height="%d" color="#00000000">',
            A.PREFIX,
            cap,
            wall_w,
            wall_h
        )
        DecksUI.wall_slots_xml(xml, {
            prefix = A.PREFIX,
            cap = cap,
            slots = A.slots(side),
            cols = A.COLS,
            x = 0,
            y = 0,
            w = A.CARD_W,
            h = A.CARD_H,
            gap = A.CARD_GAP,
            hover = "onAnalyserCardHover_" .. cap,
            hover_end = "onAnalyserCardHoverEnd_" .. cap,
            click = "onAnalyserCardClick_" .. cap,
        })
        xml[#xml + 1] = "</Panel></VerticalScrollView>"
        -- (a wall that scrolls has no bar: this line under it says there is more)
        xml[#xml + 1] = f(
            '<Text id="%sWallMore_%s" active="false" raycastTarget="false" text="%s" rectAlignment="UpperLeft"'
                .. ' offsetXY="%d -%d" width="%d" height="%d" fontSize="11" fontStyle="Italic" color="%s"'
                .. ' alignment="MiddleRight" />',
            A.PREFIX,
            cap,
            A.WALL_MORE,
            wr.x,
            wr.y + wall_h + 2,
            wall_w,
            A.WALL_MORE_H,
            C.muted
        )
        xml[#xml + 1] = "</Panel>"
        -- S391: the line where the wall would be before your deck is loaded
        xml[#xml + 1] = f(
            '%s active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="%d -%d" width="%d" height="%d" color="#1B151799">',
            (side == "mine") and '<Panel id="engineAnalyserEmpty_Mine"' or '<Panel id="engineAnalyserEmpty_Counter"',
            A.WALL_X,
            -- (owner, 2026-12-30) the counter's grey area fills its column under the title: no icons before a deck
            (side == "mine") and wy or A.EMPTY_C_Y,
            wall_w,
            (side == "mine") and wall_h or (wy + wall_h - A.EMPTY_C_Y)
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
                y = A.STATUS_C_Y,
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
    ---S412: declared over the whole panel, after the three columns (so it draws over either deck column), and placed
    ---over the column it builds for (A.build_col): your deck's, or the counter's (A.edit_counter: no Seeker row, the
    ---button says USE AS COUNTER and Cancel goes back). Its parts' places inside it are as before.
    function A._build_xml(xml)
        local C = DecksUI.COLOR
        local f = string.format
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserBuild" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="%d -%d" width="%d" height="%d" color="#00000000">',
            A.COL_X.mine,
            A.COL_Y,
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
            id = "engineAnalyserBuildHint",
            text = "Click a card in a row to take one copy out.",
            x = 224,
            y = A.USE_Y,
            w = 222,
            h = 34,
            size = 11,
            color = C.muted,
            wrap = true,
        })
        -- S412: the counter's builder goes back to the counter column without a change
        xml[#xml + 1] = f(
            '<Button id="engineAnalyserBuildCancel" active="false" onClick="onAnalyserBuildCancel" text="Cancel"'
                .. ' rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d" height="34" fontSize="14"'
                .. ' fontStyle="Bold" textColor="%s" colors="#4A4446|#5A5456|#3A3436|#4A444666" />',
            A.CANCEL_X,
            A.USE_Y,
            A.CANCEL_W,
            C.text
        )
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

    -- =================================================================
    -- S414: FINDINGS (one row of icons, one detail area)
    -- =================================================================

    ---S414: the analysis column's sections as rectangles in column pixels { name, x, y, w, h }, from the layout
    ---constants: the charts (with the deck line), FINDINGS (heading, icons, captions), the detail area, the suggested
    ---changes with Apply changes, and Play vs Hard with the status line. Each stands A.MID_GAP below the one before
    ---(s414 checks the declared XML against it).
    function A.mid_blocks()
        return {
            { name = "charts", x = 16, y = A.CHARTS_Y, w = 488, h = A.CHARTS_H },
            { name = "findings", x = 16, y = A.FIND_Y, w = 488, h = A.FIND_CAP_Y + A.FIND_CAP_H - A.FIND_Y },
            { name = "detail", x = 16, y = A.DETAIL_Y, w = 488, h = A.DETAIL_H },
            { name = "swaps", x = 16, y = A.SWAPS_Y, w = 488, h = A.APPLY_Y + A.APPLY_H - A.SWAPS_Y },
            { name = "play", x = 16, y = A.PLAY_Y, w = 488, h = A.MID_STATUS_Y + A.MID_STATUS_H - A.PLAY_Y },
        }
    end

    ---Every label a finding icon can carry (WorkshopAnalysis.finding_labels: { strong = {...}, open = {...} }); none
    ---where WorkshopAnalysis is not loaded (or a spec's stub lacks it).
    function A._find_labels()
        local wa = rawget(_G, "WorkshopAnalysis")
        if type(wa) == "table" and type(wa.finding_labels) == "function" then
            local ok, res = pcall(wa.finding_labels)
            if ok and type(res) == "table" then
                return { strong = res.strong or {}, open = res.open or {} }
            end
        end
        return { strong = {}, open = {} }
    end

    ---The deck in use's findings (WorkshopAnalysis.findings of A.analysis: at most two strengths and two openings,
    ---each { key, label, line }), once per deck in use. None before a deck is in use.
    ---@return table { strong = {...}, open = {...} }
    function A.findings()
        local an = A.analysis
        local m = A._find_memo
        if m and m.analysis == an and m.version == A.version then
            return m.findings
        end
        local out = { strong = {}, open = {} }
        local wa = rawget(_G, "WorkshopAnalysis")
        if type(an) == "table" and type(wa) == "table" and type(wa.findings) == "function" then
            local ok, res = pcall(wa.findings, an)
            if ok and type(res) == "table" then
                out = { strong = res.strong or {}, open = res.open or {} }
            end
        end
        A._find_memo = { analysis = an, version = A.version, findings = out }
        return out
    end

    ---A finding's hover text: "<Label>: press to see details" ("Healing: press to see details").
    function A.finding_tip(label)
        local s = tostring(label or "")
        return s:sub(1, 1):upper() .. s:sub(2) .. A.FIND_TIP_TAIL
    end

    ---A ring's colour: its group's (strengths gold, openings red, the agent blue), full when selected, faint when
    ---not; the frame's when dimmed (no agent).
    function A.ring_color(kind, selected, dim)
        local C = DecksUI.COLOR
        if dim then
            return C.frame
        end
        local base = ({ strong = C.gold, open = C.red, agent = C.blue })[kind] or C.frame
        return selected and base or (base .. "66")
    end

    ---The agent's picture when its asset is registered (else its glyph shows), the same choice the XML made.
    function A._agent_image()
        local img = A.FINDING_ICONS.agent.image
        if type(img) == "string" and DecksUI.image_known(img) then
            return img
        end
        return nil
    end

    ---The agent's state for its icon: "answered" (an answer for this deck), "reading" (asked, not answered yet),
    ---"failed" (refused, failed, could not be asked) or "unpaired" (no link, not paired).
    function A.agent_status()
        local ag = A.agent or {}
        if ag.answered or ag.analysis ~= nil then
            return "answered"
        end
        if A.building() then
            return "reading"
        end
        if ag.status == "failed" or ag.status == "unpaired" then
            return ag.status
        end
        if A._ask ~= nil and not A._ask.closed then
            return "reading"
        end
        return "unpaired"
    end

    ---The finding slot k shows (a computed finding, or the agent's icon), as its item or true.
    function A._find_item(k)
        local slot = A.FIND_SLOTS[k]
        if not slot then
            return nil
        end
        if slot.kind == "agent" then
            return true
        end
        return A.findings()[slot.kind][slot.n]
    end

    ---May slot k be pressed? A finding shown; the agent while it reads or once it answered.
    function A._find_live(k)
        local slot = A.FIND_SLOTS[k]
        if not slot or not A._find_item(k) then
            return false
        end
        if slot.kind == "agent" then
            local st = A.agent_status()
            -- (S420: unpaired too: its detail says what it needs)
            return st == "reading" or st == "answered" or st == "unpaired"
        end
        return true
    end

    ---The row's places for `counts` ({ strong = n, open = n }; default: the deck in use's findings): { slots = {
    ---[k] = { x, y, w, h } } (column pixels; a missing finding has none), caps = { strong | open = rect } } (a group's
    ---caption under it; an empty group has none). From the left: the strengths, FIND_GROUP_GAP, the openings,
    ---FIND_GROUP_GAP, the agent.
    function A.find_layout(counts)
        if counts == nil then
            local fd = A.findings()
            counts = { strong = #fd.strong, open = #fd.open }
        end
        local R = A.FIND_RING
        local out = { slots = {}, caps = {} }
        local x = 16
        local first = { strong = 0, open = 2 }
        for _, g in ipairs({ "strong", "open" }) do
            local n = math.min(2, counts[g] or 0)
            if n > 0 then
                local gx = x
                for i = 1, n do
                    out.slots[first[g] + i] = { x = gx + (i - 1) * (R + A.FIND_GAP), y = A.FIND_RING_Y, w = R, h = R }
                end
                local gw = n * R + (n - 1) * A.FIND_GAP
                out.caps[g] = { x = gx, y = A.FIND_CAP_Y, w = gw, h = A.FIND_CAP_H }
                x = gx + gw + A.FIND_GROUP_GAP
            end
        end
        out.slots[#A.FIND_SLOTS] = { x = x, y = A.FIND_RING_Y, w = R, h = R }
        -- the agent icon's own caption, wider than its ring and centred under it
        out.caps.agent =
            { x = x - A.FIND_AGENT_CAP_PAD, y = A.FIND_CAP_Y, w = R + 2 * A.FIND_AGENT_CAP_PAD, h = A.FIND_CAP_H }
        return out
    end

    ---The agent icon's detail: while it reads, one line (and the link's own state line when it has one); answered,
    ---its strengths ("Does well: "), its openings ("Open: ") and its comment, each line as the connector bounds it.
    ---@return string
    function A.agent_detail()
        -- (S420) unpaired: what the agent's read needs, greyed (A._paint_findings)
        if A.agent_status() == "unpaired" then
            return A.AGENT_UNPAIRED_DETAIL
        end
        if A.agent_status() == "reading" then
            local line = A.AGENT_READING_DETAIL
            local st = A.agent and A.agent.state
            if type(st) == "string" and st ~= "" then
                line = line .. "\n" .. DecksUI.plain(st, 200)
            end
            return line
        end
        local ag = A._agent_view()
        local parts = {}
        local function add(head, lines)
            local first = true
            for _, l in ipairs(type(lines) == "table" and lines or {}) do
                if type(l) == "string" and l ~= "" then
                    parts[#parts + 1] = (first and head or "") .. DecksUI.plain(l, 90)
                    first = false
                end
            end
        end
        add(A.AGENT_LABEL.well, ag.well)
        add(A.AGENT_LABEL.open, ag.open)
        if type(ag.comment) == "string" and ag.comment ~= "" then
            parts[#parts + 1] = DecksUI.plain(ag.comment, 240)
        end
        if #parts == 0 then
            return A.AGENT_NO_VIEW
        end
        return table.concat(parts, "\n")
    end

    ---The detail area's text for the selection, or nil (nothing selected: the hint shows).
    function A._detail_text()
        local k = A.selected
        if not k or not A._find_item(k) then
            return nil
        end
        if A.FIND_SLOTS[k].kind == "agent" then
            return A.agent_detail()
        end
        return DecksUI.plain(A._find_item(k).line or "", 200)
    end

    ---A press on finding slot k: selected (its text below), or, when it is selected, deselected (the hint). A
    ---missing finding and the dimmed agent take no press. Your deck's analysis is its owner's online (A.may_change).
    ---@return boolean changed
    function A.select_finding(k, color)
        k = tonumber(k)
        -- (S416) not under the cover, nor before the button
        if not (A.is_open and A.loaded() and k) or not A.may_change(color) or not A._find_live(k) then
            return false
        end
        if not A._shows_analysis() then
            return false
        end
        if A.selected == k then
            A.selected = nil
        else
            A.selected = k
        end
        A._paint_findings()
        return true
    end

    ---FINDINGS declared (in the notes panel): the heading; per slot a ring (its picture from A.FINDING_ICONS, a
    ---glyph for now), and over it one button per label it may carry, each with its hover text declared here (a
    ---tooltip written at run time never shows), above it; the agent's slot a button per state (the dimmed ones take
    ---no press); the two group captions; the detail area with its hint. Placed and shown by A._paint_findings.
    function A._findings_xml(xml)
        local C = DecksUI.COLOR
        local f = string.format
        local R = A.FIND_RING
        A._text(xml, {
            id = "engineAnalyserFindHead",
            text = A.FIND_HEAD,
            x = 16,
            y = A.FIND_Y,
            w = 488,
            h = A.FIND_HEAD_H,
            size = 12,
            bold = true,
            color = C.gold,
        })
        local labels = A._find_labels()
        local live = "#00000000|#FFFFFF22|#FFFFFF44|#00000000"
        local function tip(id, text, handler)
            xml[#xml + 1] = f(
                '<Button id="%s" active="false"%s text=""%s rectAlignment="MiddleCenter" width="%d" height="%d"'
                    .. ' colors="%s" />',
                id,
                handler and f(' onClick="%s"', handler) or "",
                text and f(' tooltip="%s" tooltipPosition="Above"', text) or "",
                R,
                R,
                handler and live or "#00000000|#00000000|#00000000|#00000000"
            )
        end
        for k, slot in ipairs(A.FIND_SLOTS) do
            local icon = A.FINDING_ICONS[slot.kind]
            local handler = "onAnalyserFinding_" .. k
            xml[#xml + 1] = f(
                '<Panel id="engineAnalyserFind_%d" active="false" rectAlignment="UpperLeft" offsetXY="%d -%d"'
                    .. ' width="%d" height="%d" color="%s">',
                k,
                16 + (k - 1) * (R + A.FIND_GAP),
                A.FIND_RING_Y,
                R,
                R,
                A.ring_color(slot.kind, false)
            )
            xml[#xml + 1] = f(
                '<Panel raycastTarget="false" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s" />',
                R - 6,
                R - 6,
                C.disc
            )
            local img = (slot.kind == "agent") and A._agent_image() or nil
            if img then
                xml[#xml + 1] = f(
                    '<Image id="engineAnalyserFindImg_%d" raycastTarget="false" image="%s" preserveAspect="true"'
                        .. ' rectAlignment="MiddleCenter" width="%d" height="%d" color="#FFFFFF" />',
                    k,
                    img,
                    A.FIND_PIC,
                    A.FIND_PIC
                )
            else
                xml[#xml + 1] = f(
                    '<Text id="engineAnalyserFindGlyph_%d" raycastTarget="false" text="%s" rectAlignment="MiddleCenter"'
                        .. ' width="%d" height="%d" fontSize="%d" fontStyle="Bold" color="%s"'
                        .. ' alignment="MiddleCenter" />',
                    k,
                    icon.glyph,
                    R - 6,
                    R - 6,
                    A.FIND_GLYPH,
                    A.ring_color(slot.kind, true)
                )
            end
            if slot.kind == "agent" then
                -- (S417) the shine over its ring, under its press buttons (they keep the pointer)
                A._shine_xml(xml, "Agent")
                for _, st in ipairs(A.AGENT_STATES) do
                    local press = (st == "reading" or st == "answered" or st == "unpaired") and handler or nil
                    tip("engineAnalyserFindTip_" .. k .. "_" .. st, A.AGENT_TIPS[st], press)
                end
            else
                for j, label in ipairs(labels[slot.kind] or {}) do
                    tip("engineAnalyserFindTip_" .. k .. "_" .. j, A.finding_tip(label), handler)
                end
                -- (a label the list does not know: pressable, no hover text)
                tip("engineAnalyserFindTip_" .. k .. "_0", nil, handler)
            end
            xml[#xml + 1] = "</Panel>"
        end
        for i, g in ipairs({ "strong", "open", "agent" }) do
            A._text(xml, {
                id = "engineAnalyserFindCap_" .. g,
                text = A.FIND_CAPTION[g],
                x = 16 + (i - 1) * 2 * (R + A.FIND_GAP),
                y = A.FIND_CAP_Y,
                w = R,
                h = A.FIND_CAP_H,
                size = 10,
                color = C.muted,
                align = "MiddleCenter",
            })
        end
        -- the detail area: a box with a coloured edge (the selection's group), its text or the hint
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserDetailBox" raycastTarget="false" rectAlignment="UpperLeft" offsetXY="16 -%d"'
                .. ' width="488" height="%d" color="#171318">',
            A.DETAIL_Y,
            A.DETAIL_H
        )
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserDetailStripe" raycastTarget="false" rectAlignment="MiddleLeft" width="3"'
                .. ' height="%d" color="%s" />',
            A.DETAIL_H,
            C.frame
        )
        xml[#xml + 1] = "</Panel>"
        local inner = { x = 16 + A.DETAIL_PAD, y = A.DETAIL_Y + A.DETAIL_PAD }
        inner.w, inner.h = 488 - 2 * A.DETAIL_PAD, A.DETAIL_H - 2 * A.DETAIL_PAD
        -- the text scrolls inside the box (owner, 2026-12-30: "smaller and scrollable"): the layout's height is
        -- written with the text (A._detail_height), so a short finding shows no scrollbar
        xml[#xml + 1] = f(
            '<VerticalScrollView id="engineAnalyserDetailScroll" rectAlignment="UpperLeft" offsetXY="%d -%d"'
                .. ' width="%d" height="%d" verticalScrollbarVisibility="AutoHide" movementType="Clamped"'
                .. ' color="#00000000" scrollbarBackgroundColor="#66666655">',
            inner.x,
            inner.y,
            inner.w,
            inner.h
        )
        xml[#xml + 1] = f(
            '<VerticalLayout id="engineAnalyserDetailLay" height="%d" padding="0 14 0 0"'
                .. ' childForceExpandHeight="true">',
            inner.h
        )
        xml[#xml + 1] = f(
            '<Text id="engineAnalyserDetail" text="" fontSize="%d" color="%s" alignment="UpperLeft"'
                .. ' horizontalOverflow="Wrap" />',
            A.DETAIL_FONT,
            C.text
        )
        xml[#xml + 1] = "</VerticalLayout></VerticalScrollView>"
        A._text(xml, {
            id = "engineAnalyserDetailHint",
            text = A.DETAIL_HINT,
            x = inner.x,
            y = inner.y,
            w = inner.w,
            h = inner.h,
            size = 13,
            color = C.muted,
            align = "MiddleCenter",
            wrap = true,
        })
    end

    ---FINDINGS painted: each slot placed (A.find_layout) or hidden, its hover text the one of its label (or the
    ---agent's state), its ring full when selected; the captions; the detail area's text or its hint. A selection that
    ---can no longer be pressed (the agent dimmed) goes.
    function A._paint_findings()
        local C = DecksUI.COLOR
        local fd = A.findings()
        local lay = A.find_layout({ strong = #fd.strong, open = #fd.open })
        if A.selected ~= nil and not A._find_live(A.selected) then
            A.selected = nil
        end
        local labels = A._find_labels()
        for k, slot in ipairs(A.FIND_SLOTS) do
            local id = "engineAnalyserFind_" .. k
            local r = lay.slots[k]
            local item = A._find_item(k)
            if not (r and item) then
                A._paint(id, "active", "false")
            else
                local sel = A.selected == k
                local dim = false
                if slot.kind == "agent" then
                    local st = A.agent_status()
                    dim = st == "unpaired" or st == "failed"
                    for _, s in ipairs(A.AGENT_STATES) do
                        A._paint("engineAnalyserFindTip_" .. k .. "_" .. s, "active", (s == st) and "true" or "false")
                    end
                    if A._agent_image() then
                        A._paint("engineAnalyserFindImg_" .. k, "color", dim and "#FFFFFF55" or "#FFFFFF")
                    else
                        A._paint("engineAnalyserFindGlyph_" .. k, "color", A.ring_color(slot.kind, true, dim))
                    end
                else
                    local hit = false
                    for j, label in ipairs(labels[slot.kind] or {}) do
                        local on = (not hit) and label == item.label
                        hit = hit or on
                        A._paint("engineAnalyserFindTip_" .. k .. "_" .. j, "active", on and "true" or "false")
                    end
                    A._paint("engineAnalyserFindTip_" .. k .. "_0", "active", hit and "false" or "true")
                end
                A._paint(id, "color", A.ring_color(slot.kind, sel, dim))
                A._paint(id, "offsetXY", string.format("%d -%d", r.x, r.y))
                A._paint(id, "active", "true")
            end
        end
        for _, g in ipairs({ "strong", "open", "agent" }) do
            local cap = lay.caps[g]
            local id = "engineAnalyserFindCap_" .. g
            if cap then
                A._paint(id, "offsetXY", string.format("%d -%d", cap.x, cap.y))
                A._paint(id, "width", tostring(cap.w))
                A._paint(id, "active", "true")
            else
                A._paint(id, "active", "false")
            end
        end
        local text = A._detail_text()
        A._paint("engineAnalyserDetailLay", "height", tostring(A._detail_height(text)))
        A._paint("engineAnalyserDetail", "text", text or "")
        A._paint("engineAnalyserDetail", "active", text and "true" or "false")
        -- (S420) the agent's unpaired notice reads greyed
        local quiet = text == A.AGENT_UNPAIRED_DETAIL
        A._paint("engineAnalyserDetail", "color", quiet and C.muted or C.text)
        A._paint("engineAnalyserDetailHint", "active", text and "false" or "true")
        local kind = A.selected and A.FIND_SLOTS[A.selected].kind or nil
        A._paint("engineAnalyserDetailStripe", "color", kind and A.ring_color(kind, true) or C.frame)
    end

    ---The scrolled text's height: its lines at DETAIL_CPL characters and DETAIL_LINE pixels a line, never less than
    ---the box's inside (then nothing scrolls).
    ---@param text string|nil
    ---@return integer
    function A._detail_height(text)
        local lines = 0
        for line in (tostring(text or "") .. "\n"):gmatch("(.-)\n") do
            lines = lines + math.max(1, math.ceil(#line / A.DETAIL_CPL))
        end
        return math.max(A.DETAIL_H - 2 * A.DETAIL_PAD, lines * A.DETAIL_LINE)
    end

    ---FINDINGS painted again when the screen shows a deck (the agent's state changed).
    function A._repaint_findings()
        if A.is_open and A.loaded() then
            -- (S416) with the suggested changes: their placeholder follows the agent's state too
            A._paint_notes()
        end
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
            text = A._xml_esc(A.MID_SUB_TEXT),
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
        -- (S414: the chips row of S412 went; FINDINGS, in the notes panel, took its place)
        xml[#xml + 1] = "</Panel>"
        -- what the other colours see instead of a private custom deck's analysis (online)
        local hidden_h = A.APPLY_Y + A.APPLY_H - 62
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserNumbersHidden" active="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="16 -62" width="488" height="%d" color="#1B1517">',
            hidden_h
        )
        A._text(xml, {
            text = "A custom deck: its analysis is shown to the player who loaded it",
            x = 0,
            y = 0,
            w = 488,
            h = hidden_h,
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
        -- S395: the deck's findings and the agent's view (one panel, hidden before a load). S414: FINDINGS, one row
        -- of icons, one detail area, and the suggested changes over Apply changes (A._findings_xml)
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserNotes" rectAlignment="UpperLeft" offsetXY="0 0" width="%d" height="%d"'
                .. ' color="#00000000" raycastTarget="false">',
            A.COL_W.mid,
            A.COL_H
        )
        A._findings_xml(xml)
        A._text(xml, {
            text = A.SWAPS_HEAD,
            x = 16,
            y = A.SWAPS_Y,
            w = 488,
            h = A.SWAPS_HEAD_H - 4,
            size = 13,
            bold = true,
            color = C.gold,
        })
        -- one row a swap: a red "-" mark and the card that goes, a green "+" mark and the card that comes
        for k = 1, A.SWAP_ROWS do
            xml[#xml + 1] = string.format(
                '<Panel id="engineAnalyserSwapRow_%d" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                    .. ' offsetXY="16 -%d" width="488" height="%d">',
                k,
                A.SWAPS_Y + A.SWAPS_HEAD_H + (k - 1) * A.SWAP_ROW_H,
                A.SWAP_ROW_H
            )
            for _, part in ipairs({
                { key = "Out", x = 0, mark = "-", color = "#8C3B3B" },
                { key = "In", x = A.SWAP_TILE_W + A.SWAP_ARROW_W, mark = "+", color = "#3E7A4A" },
            }) do
                -- (owner, 2026-12-30: "we need a transparent background behind them to indicate where each tile
                -- ends") each card in its own faint tile, the two tiles the same width, the arrow centred between
                xml[#xml + 1] = string.format(
                    '<Panel raycastTarget="false" rectAlignment="MiddleLeft" offsetXY="%d 0" width="%d" height="%d"'
                        .. ' color="#FFFFFF12" />',
                    part.x,
                    A.SWAP_TILE_W,
                    A.SWAP_ROW_H - 2
                )
                xml[#xml + 1] = string.format(
                    '<Panel raycastTarget="false" rectAlignment="MiddleLeft" offsetXY="%d 0" width="18" height="18"'
                        .. ' color="%s"><Text raycastTarget="false" text="%s" fontSize="14" fontStyle="Bold"'
                        .. ' color="#FFFFFF" alignment="MiddleCenter" /></Panel>',
                    part.x + 2,
                    part.color,
                    part.mark
                )
                xml[#xml + 1] = string.format(
                    '<Text id="engineAnalyserSwap%s_%d" raycastTarget="false" text="" rectAlignment="MiddleLeft"'
                        .. ' offsetXY="%d 0" width="%d" height="%d" fontSize="12" color="%s"'
                        .. ' alignment="MiddleLeft" />',
                    part.key,
                    k,
                    part.x + 28,
                    A.SWAP_TILE_W - 32,
                    A.SWAP_ROW_H,
                    C.text
                )
            end
            -- what replaces what: an arrow between the card that goes and the card that comes
            -- (written when the row is painted: the declared XML stays ASCII)
            xml[#xml + 1] = string.format(
                '<Text id="engineAnalyserSwapArrow_%d" raycastTarget="false" text="" rectAlignment="MiddleLeft"'
                    .. ' offsetXY="%d 0" width="%d" height="%d" fontSize="16" fontStyle="Bold" color="%s"'
                    .. ' alignment="MiddleCenter" />',
                k,
                A.SWAP_TILE_W,
                A.SWAP_ARROW_W,
                A.SWAP_ROW_H,
                C.gold
            )
            xml[#xml + 1] = "</Panel>"
        end
        -- S416: while the agent works, greyed rows where its suggested changes will come (two tiles a row, the
        -- swap rows' places), S417: one shine a tile
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserSwapsWait" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="16 -%d" width="488" height="%d" color="#00000000">',
            A.SWAPS_Y + A.SWAPS_HEAD_H,
            A.SWAP_WAIT_ROWS * A.SWAP_ROW_H
        )
        for k = 1, A.SWAP_WAIT_ROWS do
            for j, x in ipairs({ 0, A.SWAP_TILE_W + A.SWAP_ARROW_W }) do
                xml[#xml + 1] = f(
                    '<Panel id="engineAnalyserSwapWait_%d_%d" raycastTarget="false" rectAlignment="UpperLeft"'
                        .. ' offsetXY="%d -%d" width="%d" height="%d" color="%s">',
                    k,
                    j,
                    x,
                    (k - 1) * A.SWAP_ROW_H + 1,
                    A.SWAP_TILE_W,
                    A.SWAP_ROW_H - 2,
                    A.WAIT_TILE_COLOR
                )
                A._shine_xml(xml, "SwapWait_" .. k .. "_" .. j)
                xml[#xml + 1] = "</Panel>"
            end
        end
        xml[#xml + 1] = "</Panel>"
        -- (the one-line form: shown when there is nothing suggested; hidden behind the rows otherwise)
        A._text(xml, {
            id = "engineAnalyserSwaps",
            text = A.NO_SWAPS,
            x = 16,
            y = A.SWAPS_Y + A.SWAPS_HEAD_H,
            w = 488,
            h = A.SWAPS_H,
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
            y = A.APPLY_Y,
            w = 160,
            h = A.APPLY_H,
        })
        -- (S412: one test game, against the agent: the button takes the row Play vs Normal Bot shared with it)
        A._button(xml, {
            id = "engineAnalyserAction_" .. A.PLAY_ACTION,
            handler = "onAnalyserAction_" .. A.PLAY_ACTION,
            text = A.ACTIONS[A.PLAY_ACTION],
            x = 16,
            y = A.PLAY_Y,
            w = 488,
            h = A.PLAY_H,
            size = 15,
            gold = true,
        })
        A._text(xml, {
            id = "engineAnalyserStatus",
            x = 16,
            y = A.MID_STATUS_Y,
            w = 488,
            h = A.MID_STATUS_H,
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

    ---S416: the button's rectangle in panel pixels { x, y, w, h }: centred in the analysis column, or (`pool`: the
    ---builder's pool covers that column) in the counter column.
    function A.analyse_rect(pool)
        local col = pool and "counter" or "mid"
        return {
            x = A.COL_X[col] + math.floor((A.COL_W[col] - A.ANALYSE_W) / 2),
            y = A.COL_Y + math.floor((A.COL_H - A.ANALYSE_H) / 2),
            w = A.ANALYSE_W,
            h = A.ANALYSE_H,
        }
    end

    ---S416: the cover's rectangle in panel pixels: the analysis and counter columns, or (`pool`) the counter column.
    function A.cover_rect(pool)
        local x = pool and A.COL_X.counter or A.COL_X.mid
        return { x = x, y = A.COL_Y, w = A.COL_X.counter + A.COL_W.counter - x, h = A.COL_H }
    end

    ---Apply changes sits APPLY_GAP under the last suggested change shown (n rows; the placeholder's rows while the
    ---agent works; the one line when there is none). Never lower than APPLY_Y, where it stood for four rows.
    function A.apply_y(n)
        local under = A.SWAPS_Y + A.SWAPS_HEAD_H
        if n and n > 0 then
            under = under + math.min(n, A.SWAP_ROWS) * A.SWAP_ROW_H
        elseif A._pulse_on then
            under = under + A.SWAP_WAIT_ROWS * A.SWAP_ROW_H
        else
            under = under + A.SWAP_ROW_H
        end
        return math.min(A.APPLY_Y, under + A.APPLY_GAP)
    end

    ---S416: the button that starts the analysis (A.analyse) and the cover over a stale analysis, with its box, its
    ---line and its two buttons (A.keep_counter, A.analyse). Both declared hidden; A._paint_gate shows and places them.
    ---The cover takes the pointer (no raycastTarget="false"): the columns under it get no click and no hover.
    function A._gate_xml(xml)
        local C = DecksUI.COLOR
        local f = string.format
        local r = A.analyse_rect(false)
        -- (owner, 2026-12-30: "counter deck window should be greyed out too until user presses analyse & build
        -- counter button") the columns dimmed in the "ready" state; declared before the button, which sits on it
        local d = A.cover_rect(false)
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserDim" active="false" raycastTarget="false" rectAlignment="UpperLeft"'
                .. ' offsetXY="%d -%d" width="%d" height="%d" color="%s" />',
            d.x,
            d.y,
            d.w,
            d.h,
            A.COVER_COLOR
        )
        A._button(xml, {
            id = "engineAnalyserAnalyse",
            handler = "onAnalyserAnalyse",
            text = A._xml_esc(A.ANALYSE_TEXT),
            x = r.x,
            y = r.y,
            w = r.w,
            h = r.h,
            size = 18,
            gold = true,
            hidden = true,
        })
        local c = A.cover_rect(false)
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserCover" active="false" rectAlignment="UpperLeft" offsetXY="%d -%d" width="%d"'
                .. ' height="%d" color="%s">',
            c.x,
            c.y,
            c.w,
            c.h,
            A.COVER_COLOR
        )
        xml[#xml + 1] = f(
            '<Panel id="engineAnalyserCoverBox" rectAlignment="MiddleCenter" width="%d" height="%d" color="%s"'
                .. ' outline="%s" outlineSize="1 1">',
            A.COVER_BOX_W,
            A.COVER_BOX_H,
            C.panel,
            C.gold
        )
        xml[#xml + 1] = f(
            '<Text id="engineAnalyserCoverText" raycastTarget="false" text="%s" rectAlignment="MiddleCenter"'
                .. ' offsetXY="0 %d" width="%d" height="54" fontSize="14" color="%s" alignment="MiddleCenter"'
                .. ' horizontalOverflow="Wrap" />',
            A._xml_esc(A.STALE_TEXT),
            A.COVER_BTN_DY - 4,
            A.COVER_BOX_W - 30,
            C.text
        )
        for _, b in ipairs({
            { id = "engineAnalyserKeep", handler = "onAnalyserKeep", text = A.KEEP_TEXT, dx = -A.COVER_BTN_DX },
            {
                id = "engineAnalyserReanalyse",
                handler = "onAnalyserReanalyse",
                text = A.REANALYSE_TEXT,
                dx = A.COVER_BTN_DX,
                gold = true,
            },
        }) do
            xml[#xml + 1] = f(
                '<Button id="%s" onClick="%s" text="%s" rectAlignment="MiddleCenter" offsetXY="%d %d" width="%d"'
                    .. ' height="%d" fontSize="14" fontStyle="Bold" textColor="%s" colors="%s" />',
                b.id,
                b.handler,
                A._xml_esc(b.text),
                b.dx,
                -A.COVER_BTN_DY,
                A.COVER_BTN_W,
                A.COVER_BTN_H,
                b.gold and "#1A1410" or C.text,
                b.gold and (C.gold .. "|#FFD97A|#C9A23A|#F0C85A66") or "#4A4446|#5A5456|#3A3436|#4A444666"
            )
        end
        xml[#xml + 1] = "</Panel></Panel>"
    end

    ---S416: the button shown in the "ready" state, the cover in the "stale" state; each placed for the builder's pool.
    function A._paint_gate()
        local st = A.is_open and A.analysis_state() or "none"
        local pool = A.mode == "build" or A.cbuild ~= nil
        local r = A.analyse_rect(pool)
        A._paint("engineAnalyserAnalyse", "offsetXY", string.format("%d -%d", r.x, r.y))
        A._paint("engineAnalyserAnalyse", "text", A.analyse_text())
        A._paint("engineAnalyserAnalyse", "active", (st == "ready") and "true" or "false")
        local c = A.cover_rect(pool)
        A._paint("engineAnalyserDim", "offsetXY", string.format("%d -%d", c.x, c.y))
        A._paint("engineAnalyserDim", "width", tostring(c.w))
        A._paint("engineAnalyserDim", "active", (st == "ready") and "true" or "false")
        A._paint("engineAnalyserCover", "offsetXY", string.format("%d -%d", c.x, c.y))
        A._paint("engineAnalyserCover", "width", tostring(c.w))
        A._paint("engineAnalyserCover", "active", (st == "stale") and "true" or "false")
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
        -- S420: the one pairing button, shown while unpaired (A._paint_actions), in the header's free right side
        A._button(xml, {
            id = "engineAnalyserPair",
            handler = "onAnalyserPair",
            text = A.PAIR_TEXT,
            x = A.PAIR_X,
            y = A.PAIR_Y,
            w = A.PAIR_W,
            h = A.PAIR_H,
            size = 15,
            hidden = true,
        })
        A._side_xml(xml, "mine")
        A._mid_xml(xml)
        A._side_xml(xml, "counter")
        -- (S416) the button that starts the analysis, and the cover over a stale one: after the columns, so on top
        A._gate_xml(xml)
        -- (S412) the builder, over the column it builds for
        A._build_xml(xml)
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
    A.BADGES = {
        deck = { "mstats", "mgg" },
        -- (S421: no Male Lab badge here: the Workshop shows the list that scores best against your deck instead)
        tuned = { "agent", "player" },
        -- S419 (owner, 2026-12-30): the Play style group is a CHOICE (A.click_play): Base, then the Strategist, or
        -- the greyed Strategist where the counter has no notes (DecksUI.has_notes), which takes no click
        style = { "base", "strategist", "strategist_off" },
    }
    A.BADGE_TIP = {
        deck_mstats = "Deck: a Malediction Stats list, not tuned to your deck",
        deck_mgg = "Deck: a top-ranked malediction.gg list, not tuned to your deck",
        tuned_agent = "Adapted to your deck by the agent",
        -- (S412) the counter after "Edit this counter"
        tuned_player = "Built counter, edited by you",
        style_strategist = "Hard plays it as: Strategist - plans before the game and keeps notes",
        style_base = "Hard plays it as: Base - plays from the board",
        style_strategist_off = "Strategist: this list has no notes",
    }
    ---S419: what a Play style badge chooses (A.click_play's key -> the play).
    A.PLAY_KEYS = { base = "base", strategist = "strategist" }
    ---S419: the counter column's line (in "Counter k of n"'s place) while the built counter is played with Base: the
    ---connector still reads its counter brief, but Base makes no game plan before the game.
    A.BASE_ON_BUILT = "Base: no game plan for this counter"

    ---The counter column's badge row, as DecksUI._badges_xml and DecksUI._paint_badges take it. (S421: the S420 fix
    ---round's "Pick" word went with the Male Lab badge: the Tuned group holds the agent's or the player's badge only.)
    function A.badge_row()
        local tuned = "Tuned"
        local glyphs = {}
        for k, v in pairs(DecksUI.BADGE_GLYPH) do
            glyphs[k] = v
        end
        glyphs.agent = "AI"
        glyphs.player = "YOU"
        glyphs.strategist_off = glyphs.strategist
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
            -- the Workshop's own words: its "tuned" group also holds the agent's and the player's badges. (S419:
            -- "Style", was "Play style": the group holds two badges now, and the widest row must end before "Counter
            -- k of n")
            words = { deck = "Deck", advice = "Advice", tuned = tuned, style = "Style" },
            glyphs = glyphs,
            -- (S412: the player's badge has no picture: its glyph shows)
            images = {
                agent = "engineMenu_badge_strategist",
                player = "",
                strategist_off = "engineMenu_badge_strategist",
            },
            hover = false,
            left = true,
            choice = { style = "onAnalyserPlay_" },
            inert = { strategist_off = true },
            dim = { strategist_off = true },
        }
    end

    ---(owner, 2026-12-29) the style the Hard opponent plays the counter deck shown with in a test game. S409: THE
    ---table is DecksUI.counter_style, which WorkshopPlay.preset_of sends too: "malelab" (a list that is the Male Lab
    ---pick, Malediction Stats or top-ranked, or a counter built on one; S420), "mstats" (another Malediction Stats
    ---list, or a counter built on one), "strategist" (a counter built on another top-ranked list), "official" (Base:
    ---a top-ranked list that is not the pick, or Base chosen, S419). nil: none shown.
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
            out[#out + 1] = { "tuned", b.edited and "player" or "agent" }
        elseif DECK[c.kind] then
            out[#out + 1] = { "deck", DECK[c.kind] }
        end
        -- (S419) the choice of how Hard plays it: Base, and the Strategist (greyed where the counter has no notes)
        -- (S420: paired only: a scripted bot has no style)
        local play = A.paired() and A.counter_play() or nil
        if play then
            out[#out + 1] = { "style", "base", play == "base" }
            if A.play_default() == "strategist" then
                out[#out + 1] = { "style", "strategist", play == "strategist" }
            else
                out[#out + 1] = { "style", "strategist_off", false }
            end
        end
        return out
    end

    ---S419: the counter shown's identity for its play choice: { key, built } (nil: no counter to play). The choice
    ---is the player's for this counter only: another slot, another list or a new built counter has its own default.
    function A._play_id()
        local c = A.choice_of("counter")
        if not c or c.kind == "pending" then
            return nil
        end
        if c.kind == "built" then
            return { key = "built", built = A.built_counter }
        end
        return { key = tostring(A.sides.counter.seeker) .. "|" .. tostring(c.kind) .. "|" .. tostring(c.name) }
    end

    ---S419: the play the counter shown opens on: the Strategist where it has notes (DecksUI.has_notes, the Decks
    ---screen's rule), else Base. nil: no counter.
    ---@return string|nil
    function A.play_default()
        local c = A._counter_deck()
        if not c then
            return nil
        end
        return DecksUI.has_notes(c) and "strategist" or "base"
    end

    ---S419: the play chosen for the counter shown ("base" | "strategist"): the player's for this very counter, else
    ---its default. nil: no counter.
    ---@return string|nil
    function A.counter_play()
        local id = A._play_id()
        if not id then
            return nil
        end
        local p = A._play
        if p and p.key == id.key and rawequal(p.built, id.built) then
            if p.play == "base" or A.play_default() == "strategist" then
                return p.play
            end
        end
        return A.play_default()
    end

    ---S419: is the play choice locked? As the counter's other controls: before the analysis shows, under the cover,
    ---while the builder is over the column, while the agent works on the counter, and with no counter shown.
    ---@return boolean
    function A.play_locked()
        return not A.is_open
            or not A.loaded()
            or not A._shows_analysis()
            or A.counter_editing()
            or A.counter_work_pending()
            or A._play_id() == nil
    end

    ---S419: a Play style badge pressed (`key` "base" | "strategist"). The greyed Strategist has no click; one on the
    ---Strategist of a counter with no notes, or while locked, changes nothing. The counter column is everyone's.
    ---@return boolean changed
    function A.click_play(key, _color)
        local play = A.PLAY_KEYS[key]
        if not play or A.play_locked() then
            return false
        end
        if play == "strategist" and A.play_default() ~= "strategist" then
            return false
        end
        local id = A._play_id()
        A._play = { key = id.key, built = id.built, play = play }
        A._paint_side("counter")
        return true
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
        if c.kind == "pending" then
            return "being built by the agent"
        end
        if c.kind == "built" then
            local b = A.built_counter or {}
            if type(b.based_title) == "string" and b.based_title ~= "" then
                return A._fit_hint(b.edited and "Edited by you, from " or "Built from ", b.based_title, "")
            end
            return b.edited and A.EDITED_LABEL or "Built by the agent"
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
            A._paint("engineAnalyserCounterIcons", "active", "true")
            A._paint("engineAnalyserBuilding", "active", "false")
            A._paint("engineAnalyserEditCounter", "active", "false")
            A._paint("engineAnalyserEditLock", "active", "false")
            A._paint("engineAnalyserWall_" .. cap, "active", "true")
            for n = 1, 3 do
                DecksUI.paint_icon_slot(A.PREFIX, cap, n, A.ICONS.counter[n], false, false)
            end
            A._paint("engineAnalyserStatus_" .. cap, "text", "")
            A._paint("engineAnalyserStatus_" .. cap, "active", "true")
            A._paint("engineAnalyserCount_" .. cap, "active", "true")
            DecksUI._paint_badges("counter", {}, A.badge_row())
        end
        A._paint_wall(side, {})
        A._paint("engineAnalyserCount_" .. cap, "text", "")
    end

    ---S412: the counter column's parts that the builder over it (A.edit_counter) or the grey panel (the agent
    ---building) replace: shown (true) or hidden.
    function A._paint_counter_parts(icons, info, wall)
        A._paint("engineAnalyserCounterIcons", "active", icons and "true" or "false")
        A._paint("engineAnalyserCounterInfo", "active", info and "true" or "false")
        A._paint("engineAnalyserAction_4", "active", info and "true" or "false")
        A._paint("engineAnalyserWall_" .. A.CAPS.counter, "active", wall and "true" or "false")
        A._paint("engineAnalyserCount_" .. A.CAPS.counter, "active", wall and "true" or "false")
        A._paint("engineAnalyserEditCounter", "active", (info and wall) and "true" or "false")
        A._paint_edit_lock(info and wall)
    end

    ---S414: Edit this counter greyed (not pressable, its reason on hover) while the agent works on the counter
    ---(A.counter_work_pending); `shown`: the button is on screen.
    function A._paint_edit_lock(shown)
        local C = DecksUI.COLOR
        local locked = shown and A.counter_work_pending()
        A._paint("engineAnalyserEditCounter", "interactable", locked and "false" or "true")
        A._paint(
            "engineAnalyserEditCounter",
            "colors",
            locked and "#2A2426|#2A2426|#2A2426|#2A2426" or "#4A4446|#5A5456|#3A3436|#4A444666"
        )
        A._paint("engineAnalyserEditCounter", "textColor", locked and C.dim or C.text)
        A._paint("engineAnalyserEditLock", "active", locked and "true" or "false")
    end

    ---The scrolled why lines' height: each line wrapped at WHY_CPL characters, WHY_LINE pixels a line, never less
    ---than the box (then nothing scrolls).
    ---@param lines table
    ---@return integer
    function A._why_height(lines)
        local n = 0
        for _, line in ipairs(lines or {}) do
            -- (WHY_FIT_CPL: what a line really takes at 11 px, measured live; WHY_CPL is the cautious bound)
            n = n + math.max(1, math.ceil(#tostring(line) / A.WHY_FIT_CPL))
        end
        return math.max(A.WHY_H, n * A.WHY_LINE)
    end

    ---S395: the counter column's source line, why lines and place in the candidates.
    function A._paint_counter_info(c)
        DecksUI._paint_badges("counter", A._counter_badges(c), A.badge_row())
        local why = {}
        for i = 1, math.min(3, #(c.why or {})) do
            why[i] = DecksUI.plain(c.why[i], 120)
        end
        A._paint("engineAnalyserWhyLay", "height", tostring(A._why_height(why)))
        A._paint("engineAnalyserWhy", "text", table.concat(why, "\n"))
        local n = #(A._cands or {})
        local line = ""
        if c.kind == "built" and A.counter_play() == "base" then
            -- (S419) the built counter played with Base: one short warning in the row's free space
            line = A.BASE_ON_BUILT
        elseif c.kind == "built" then
            line = c.edited and "Your edited counter" or "The agent's counter"
        elseif n > 0 and c.own then
            -- (fix round) only the candidate's own list has a place among the candidates
            line = "Counter " .. (A.counter_skip % n + 1) .. " of " .. n .. " (best first)"
        end
        A._paint("engineAnalyserCounterOf", "text", line)
    end

    ---S416: the counter column before its analysis ("ready"): its frame and title only, nothing of its content (no
    ---icons, wall, lines or buttons, and not the empty state's line either).
    function A._paint_counter_blank()
        local cap = A.CAPS.counter
        A._paint("engineAnalyserPortrait_" .. cap, "image", "engineSeekerTile_custom")
        A._paint("engineAnalyserName_" .. cap, "text", "COUNTER DECK")
        A._paint("engineAnalyserHint_" .. cap, "text", "")
        for _, id in ipairs({
            "engineAnalyserEmpty_Counter",
            "engineAnalyserCounterIcons",
            "engineAnalyserCounterInfo",
            "engineAnalyserAction_4",
            "engineAnalyserBuilding",
            "engineAnalyserEditCounter",
            "engineAnalyserEditLock",
            "engineAnalyserWall_Counter",
            "engineAnalyserCount_Counter",
            "engineAnalyserStatus_Counter",
        }) do
            A._paint(id, "active", "false")
        end
    end

    function A._paint_side(side)
        local s = A.sides[side]
        local cap = A.CAPS[side]
        if side == "counter" and A.analysis_state() == "ready" then
            A._paint_counter_blank()
            return
        end
        if side == "counter" and (not s or not A.loaded()) then
            A._paint_empty("counter")
            A._paint_counter_blank()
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
            -- (S412) the builder over the column, or the grey panel while the agent builds the counter
            local editing = A.counter_editing()
            local pending = c.kind == "pending"
            A._paint_counter_parts(not editing, not editing and not pending, not editing and not pending)
            A._paint("engineAnalyserBuilding", "active", (pending and not editing) and "true" or "false")
            A._paint("engineAnalyserStatus_" .. cap, "active", editing and "false" or "true")
            A._paint_counter_info(c)
            local picked = A.picked_icon(side)
            for n = 1, 3 do
                local key = A.ICONS[side][n]
                local on = A.icon_available(side, key)
                local look, on_text, off_text, image = A._slot_look(s, key)
                DecksUI.paint_icon_slot(A.PREFIX, cap, n, look, on, picked == key, off_text, on_text, image)
            end
        end
        if c.seeker == nil then
            -- (S412) the counter being built: no Seeker yet
            A._paint("engineAnalyserPortrait_" .. cap, "image", "engineSeekerTile_custom")
            A._paint("engineAnalyserName_" .. cap, "text", "COUNTER DECK")
        else
            A._paint("engineAnalyserPortrait_" .. cap, "image", "engineSeekerPortrait_" .. tostring(c.seeker))
            A._paint(
                "engineAnalyserName_" .. cap,
                "text",
                ((side == "mine") and "YOUR DECK - " or "COUNTER DECK - ") .. DecksUI.short_upper(c.seeker)
            )
        end
        A._paint("engineAnalyserHint_" .. cap, "text", A._hint_of(side))
        A._set_entries(side, s, c.entries)
        A._paint_wall(side, c.entries)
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
        A._paint(
            "engineAnalyserCount_" .. cap,
            "text",
            (c.kind == "pending") and "" or DecksUI.count_line(c.entries, owner ~= nil, A.slots(side))
        )
        if side ~= "mine" then
            A._paint("engineAnalyserStatus_" .. cap, "text", DecksUI.plain(s.status or ""))
        end
    end

    ---S391: your column's way (A.mode): the two buttons, and the link view's parts or the builder shown. S395: in
    ---build mode the pool covers the analysis column.
    function A._paint_mode()
        local C = DecksUI.COLOR
        local build = A.mode == "build"
        local any = build or A.cbuild ~= nil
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
        A._paint("engineAnalyserBuild", "active", any and "true" or "false")
        A._paint("engineAnalyserPool", "active", any and "true" or "false")
        if any then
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
        local b = A._bs()
        local counter = A.cbuild ~= nil
        -- (S412) over the column it builds for; the counter's is everyone's, with its Seeker fixed
        local bcol = A.build_col()
        A._paint("engineAnalyserBuild", "offsetXY", string.format("%d -%d", A.COL_X[bcol], A.COL_Y))
        local owner = (not counter) and A.private_owner() or nil
        A._paint("engineAnalyserBuild", "visibility", owner or "")
        for i, key in ipairs(A.SEEKERS) do
            A._paint("engineAnalyserSeekerRing_" .. i, "active", counter and "false" or "true")
            A._paint("engineAnalyserSeekerRing_" .. i, "color", (key == b.seeker) and C.gold or C.frame)
        end
        local head = b.seeker and ("Building a deck for " .. DecksUI.seeker_name(b.seeker))
            or "Pick the Seeker for your deck"
        if counter then
            head = "Editing the counter: " .. DecksUI.seeker_name(b.seeker)
        end
        A._paint("engineAnalyserBuildHead", "text", head)
        A._paint("engineAnalyserUseDeck", "text", counter and A.USE_COUNTER_TEXT or A.USE_DECK_TEXT)
        A._paint("engineAnalyserBuildHint", "active", counter and "false" or "true")
        A._paint("engineAnalyserBuildCancel", "active", counter and "true" or "false")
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
        local b = A._bs()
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
        local b = A._bs()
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
                or (
                    A.build_col() == "counter" and "Click the + in one of the counter's rows."
                    or "Pick a Seeker, then click the + in one of your deck's rows."
                )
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
        -- (S416) the analysis and the counter start on the button; covered, they wait for one of the two buttons
        local st = A.analysis_state()
        if st == "ready" then
            -- (S420: the button's own label, paired or not)
            return A.paired() and A.NOT_ANALYSED or ("Press " .. A.ANALYSE_LOCAL_TEXT .. " first.")
        end
        if st == "stale" then
            return A.STALE_PLAY
        end
        local s = A.sides.mine
        local ok, lines = A._wb().check(s.seeker, s.custom.cards)
        if not ok then
            return "Your deck breaks a deck rule: " .. tostring(lines[1])
        end
        if not A.sides.counter then
            return "There is no counter deck to play against."
        end
        -- (S412) the Built counter is the choice and the agent has not built it yet
        if A.counter_pending() then
            return A.NO_COUNTER_YET
        end
        -- (S416) a counter kept for an earlier deck of another Seeker, and your deck now plays its Seeker
        local cs = A.choice_of("counter")
        if st == "kept" and cs and cs.seeker == s.seeker then
            return A.KEPT_SAME_SEEKER
        end
        return nil
    end

    ---The agent's suggested changes as it made them (a list of { out = { name, n }, in = { name, n } }), or nil.
    function A._swaps_all()
        local sw = A._agent_view().swaps
        if type(sw) == "table" and #sw > 0 then
            return sw
        end
        return nil
    end

    ---The agent's suggested changes shown and applied, or nil. S416: kept for an earlier deck ("kept"), only those
    ---that still fit your deck in use (each card that goes still held in its copies, after the ones before it), in
    ---their order; none fits: nil.
    function A._swaps()
        local sw = A._swaps_all()
        if not sw or A.analysis_state() ~= "kept" then
            return sw
        end
        local cards = DeckBuild.copy_cards(A.sides.mine.custom.cards)
        local out = {}
        for _, w in ipairs(sw) do
            local name, n = A._swap_part(w.out)
            if name == nil or (cards[name] or 0) >= n then
                if name ~= nil then
                    cards[name] = (cards[name] or 0) - n
                end
                out[#out + 1] = w
            end
        end
        return (#out > 0) and out or nil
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
        -- (S416) live only while the analysis shown may be used (not covered, and not before the button)
        local loaded = A.loaded() and A._shows_analysis()
        local refusal = A._play_refusal()
        local swaps = A._swaps()
        local n_cands = #(A._cands or {})
        local on = {
            [A.PLAY_ACTION] = loaded and refusal == nil,
            [3] = loaded and swaps ~= nil,
            [4] = loaded and (n_cands > 1 or n_cands == 0) and not A.counter_editing(),
        }
        for _, n in ipairs(A.ACTION_IDS) do
            local id = "engineAnalyserAction_" .. n
            local colors, text
            if not on[n] then
                colors, text = "#2A2426|#2A2426|#2A2426|#2A2426", C.dim
            elseif n == A.PLAY_ACTION then
                colors, text = C.gold .. "|#FFD97A|#C9A23A|#F0C85A66", "#1A1410"
            else
                colors, text = "#4A4446|#5A5456|#3A3436|#4A444666", C.text
            end
            A._paint(id, "colors", colors)
            A._paint(id, "textColor", text)
            A._paint(id, "interactable", on[n] and "true" or "false")
        end
        -- (S420) the test game: against the agent paired, against the scripted Normal bot unpaired; the one pairing
        -- button shows while unpaired
        local paired = A.paired()
        A._paint(
            "engineAnalyserAction_" .. A.PLAY_ACTION,
            "text",
            paired and A.ACTIONS[A.PLAY_ACTION] or A.PLAY_NORMAL_TEXT
        )
        A._paint("engineAnalyserPair", "active", (A.is_open and not paired and A.can_pair()) and "true" or "false")
        -- (fix round) unpaired, the counter button only steps to the next ready-made list
        local c4 = A.choice_of("counter")
        local next_list = not paired and not (c4 and c4.kind == "built")
        A._paint("engineAnalyserAction_4", "text", next_list and A.NEXT_LIST_TEXT or A.ACTIONS[4])
        if not A.loaded() then
            return
        end
        -- (S414: the line beside Apply changes went: the suggested changes are right above it)
        A._paint("engineAnalyserStatus", "text", DecksUI.plain(A._status_text or refusal or ""))
    end

    ---S395: the notes and the agent's view. S414: FINDINGS (A._paint_findings: the computed strengths and openings,
    ---the agent's icon and the detail area) and the agent's suggested changes, the one line kept in sight.
    function A._paint_notes()
        A._paint_findings()
        local swaps = A._swaps()
        -- (S420) the suggested changes are the agent's only: unpaired, one quiet line says so
        local text = A.paired() and A.NO_SWAPS or A.SWAPS_NEED_AGENT
        if swaps then
            local parts = {}
            for _, sw in ipairs(swaps) do
                local on, nn = A._swap_part(sw.out)
                local inn, ni = A._swap_part(sw["in"])
                parts[#parts + 1] = "out " .. nn .. " " .. tostring(on) .. ", in " .. ni .. " " .. tostring(inn)
            end
            text = "Suggested changes: " .. table.concat(parts, "; ")
        elseif A._swaps_all() then
            -- (S416) kept for an earlier deck, and none of them fits your deck now
            text = A.KEPT_NO_SWAPS
        end
        A._paint("engineAnalyserSwaps", "text", DecksUI.plain(text, A.SWAPS_CHARS))
        A._paint("engineAnalyserSwaps", "color", swaps and DecksUI.COLOR.text or DecksUI.COLOR.muted)
        -- the rows take the line's place when there are swaps (S416: the placeholder while the agent works)
        A._paint("engineAnalyserSwaps", "active", (swaps or A._pulse_on) and "false" or "true")
        A._paint_waiting()
        for k = 1, A.SWAP_ROWS do
            local sw = swaps and swaps[k]
            if sw then
                local on, nn = A._swap_part(sw.out)
                local inn, ni = A._swap_part(sw["in"])
                A._paint("engineAnalyserSwapOut_" .. k, "text", nn .. " " .. DecksUI.plain(on, A.SWAP_NAME_CHARS))
                A._paint("engineAnalyserSwapIn_" .. k, "text", ni .. " " .. DecksUI.plain(inn, A.SWAP_NAME_CHARS))
                A._paint("engineAnalyserSwapArrow_" .. k, "text", A.SWAP_ARROW)
            end
            A._paint("engineAnalyserSwapRow_" .. k, "active", sw and "true" or "false")
        end
        -- (owner, 2026-12-30: "apply changes button should sit below the suggested changes tiles")
        A._paint("engineAnalyserAction_3", "offsetXY", string.format("16 -%d", A.apply_y(swaps and #swaps or nil)))
    end

    ---The analysis column from your deck (S391: one line until your deck is loaded).
    function A._paint_analysis()
        if not A.choice_of("mine") then
            return
        end
        A._paint_actions()
        -- (S416) "ready": nothing of the column's content until the button is pressed (not the empty line either);
        -- otherwise the analysed deck's analysis (A.analysed), the deck in use's or, covered or kept, an earlier one
        local st = A.analysis_state()
        local on = st ~= "none" and st ~= "ready"
        A._paint("engineAnalyserMidEmpty", "active", (st == "none") and "true" or "false")
        A._paint("engineAnalyserMidSub", "active", on and "true" or "false")
        -- (S420 fix round: unpaired, only your deck's cards are read)
        local sub = A.paired() and A.MID_SUB_TEXT or A.MID_SUB_LOCAL_TEXT
        A._paint("engineAnalyserMidSub", "text", (st == "kept") and A.KEPT_LINE or sub)
        A._paint("engineAnalyserMidSub", "color", (st == "kept") and DecksUI.COLOR.gold or DecksUI.COLOR.muted)
        A._paint("engineAnalyserNotes", "active", on and "true" or "false")
        A._paint("engineAnalyserNumbers", "active", on and "true" or "false")
        local shown = (st ~= "ready") and "true" or "false"
        A._paint("engineAnalyserAction_3", "active", shown)
        A._paint("engineAnalyserAction_" .. A.PLAY_ACTION, "active", shown)
        A._paint("engineAnalyserStatus", "active", shown)
        if not on then
            A._paint("engineAnalyserNumbersHidden", "active", "false")
            return nil
        end
        local a = A._an()
        local c = { seeker = a.seeker, name = "Custom", built = a.built, entries = a.entries or {} }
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
        local stt = A.stats(c.entries)
        A._paint(
            "engineAnalyserDeckLine",
            "text",
            "Your deck: "
                .. DecksUI.seeker_name(c.seeker)
                .. ", "
                .. tostring(c.name)
                .. (c.built and " (built here)" or "")
                .. ", "
                .. stt.total
                .. " cards"
        )
        for k, t in ipairs(A.TYPES) do
            local n = stt.types[t.key]
            local w = (stt.total > 0) and math.floor(A.TRACK_W * n / stt.total) or 0
            A._paint("engineAnalyserTypeFill_" .. k, "width", tostring(w))
            A._paint("engineAnalyserTypeN_" .. k, "text", tostring(n))
        end
        local top = 0
        for i = 1, A.CURVE do
            top = math.max(top, stt.curve[i])
        end
        for i = 1, A.CURVE do
            local n = stt.curve[i]
            local h = (n > 0 and top > 0) and math.max(4, math.floor(A.BAR_MAX * n / top)) or 0
            local x = (i - 1) * A.BAR_STEP
            A._paint("engineAnalyserBar_" .. i, "height", tostring(h))
            A._paint("engineAnalyserBar_" .. i, "active", (n > 0) and "true" or "false")
            A._paint("engineAnalyserBarN_" .. i, "text", (n > 0) and tostring(n) or "")
            A._paint("engineAnalyserBarN_" .. i, "offsetXY", string.format("%d %d", x, 18 + h))
        end
        A._paint_notes()
        return stt
    end

    ---Paint everything.
    function A.paint()
        A._paint_side("mine")
        A._paint_side("counter")
        A._paint_analysis()
        A._paint_gate()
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
    ---S420 (owner, 2026-12-30): not paired, a small question first (lua/ui.lua engineLandingWorkshopAsk): pair with
    ---Claude (today's pairing, A.pair_from_menu) or continue without (A.open, the Workshop unpaired).
    function A.start(color)
        local link = rawget(_G, "AgentLink")
        if link and link.paired and link.paired() then
            A.open(color)
            return "open"
        end
        if link and link.open_panel then
            A._ask_color = color
            if UI_Engine and UI_Engine.show_workshop_ask then
                UI_Engine.show_workshop_ask(true)
            end
            return "ask"
        end
        A.open(color)
        return "open"
    end

    ---S420: the question's "Pair with Claude": today's pairing from the menu (paired, AgentLink opens the Workshop;
    ---cancelled, the menu comes back).
    ---@return boolean asked
    function A.pair_from_menu(color)
        local link = rawget(_G, "AgentLink")
        if UI_Engine and UI_Engine.show_workshop_ask then
            UI_Engine.show_workshop_ask(false)
        end
        if not (link and link.open_panel) then
            return false
        end
        A._pairing = false
        link.open_panel("analysis", color or A._ask_color)
        return true
    end

    ---S420: the question's "Continue without": the Workshop, unpaired.
    function A.continue_without(color)
        if UI_Engine and UI_Engine.show_workshop_ask then
            UI_Engine.show_workshop_ask(false)
        end
        return A.open(color or A._ask_color)
    end

    ---S420: the Workshop's own "Pair with Claude for AI analysis": the Workshop steps aside for the pairing panel
    ---(and Tabletop Simulator's Permissions panel under it), keeping everything. Paired, AgentLink opens it again
    ---(A.open: the deck kept, "deck loaded, not yet analysed", paired); cancelled, A.pair_cancelled.
    ---@return boolean asked
    ---S420 fix round: may pairing run from here (AgentLink loaded, with its pairing panel)? The button shows only then.
    ---@return boolean
    function A.can_pair()
        local link = rawget(_G, "AgentLink")
        return type(link) == "table" and type(link.open_panel) == "function"
    end

    ---S420 fix round: may `color` press a seat-owner button? Online only a seat's colour (a spectator may not), and
    ---while your column holds a custom deck private to a colour, only that colour (A.may_change); a scripted call (no
    ---colour) and hot seat (bar the private rule) always may. (A.wait_back's gate.)
    ---@return boolean
    function A._seat_may(color)
        if color ~= nil and State and State.hot_seat == false then
            if color ~= DecksUI.color_of("red") and color ~= DecksUI.color_of("blue") then
                return false
            end
        end
        return A.may_change(color)
    end

    ---S420 fix round: the line when the pairing is pressed while the counter builder is open (its unsaved edit would
    ---not survive the pairing panel).
    A.PAIR_BUILDER_OPEN = "Finish the counter edit first: USE AS COUNTER or Cancel."

    function A.pair(color)
        if not A.is_open or A.paired() or not A.can_pair() or not A._seat_may(color) then
            return false
        end
        if A.cbuild ~= nil then
            A._say_mid(A.PAIR_BUILDER_OPEN)
            return false
        end
        A._pairing = true
        A._pair_color = color
        A._hide_big()
        A._clear_wait()
        A._link_cancel()
        -- (fix round) a probe timer armed before does nothing while the pairing panel is up (A._show_wait checks too)
        A._probe_gen = A._probe_gen + 1
        A._set(A.PANEL_ID, "active", "false")
        rawget(_G, "AgentLink").open_panel("analysis", color)
        return true
    end

    ---S420: the pairing asked from inside the Workshop was cancelled (AgentLink.cancel): the Workshop again, unpaired,
    ---exactly as it was (fix round: not through A.open's reset: the mode, the deck builder and its list, the counter
    ---slot and the selected finding all stay).
    function A.pair_cancelled()
        if not A._pairing then
            return false
        end
        A._pairing = false
        DecksUI._forget()
        if UI_Engine and UI_Engine.menu_set_attr then
            UI_Engine.menu_set_attr("engineLanding", "active", "false")
        end
        A.paint()
        A._set(A.PANEL_ID, "active", "true")
        return true
    end

    ---S420: paired from inside the Workshop: the deck in use stays, the analysis made unpaired goes (the state "deck
    ---loaded, not yet analysed"), so the paired Analyse button starts the agent's work. Fix round: a counter the
    ---player edited (USE AS COUNTER) stays as it is, still picked if it was, and the next analysis does not mark it
    ---stale (`_fresh`): it was made for this very deck. The agent's next counter replaces it as ever (S414).
    function A._back_to_ready()
        local b = A.built_counter
        local keep = b ~= nil and b.edited == true
        A.analysed = nil
        A._kept = false
        A.agent = {}
        A.selected = nil
        A.cbuild = nil
        A.counter_skip = 0
        A._status_text = nil
        A.analysis = nil
        A._cands = nil
        A._play = nil
        if keep then
            b._fresh = true
        else
            A.built_counter = nil
            A.sides.counter = nil
        end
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
        -- (S420) back from the pairing asked inside the Workshop: paired, the deck waits for the paired Analyse
        -- (fix round) and the player's column keeps its mode (the deck builder and its list stay)
        local from_pairing = A._pairing == true
        if A._pairing then
            A._pairing = false
            if A.paired() then
                A._back_to_ready()
            end
        end
        if not from_pairing then
            A.mode = "link"
        end
        A.cbuild = nil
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
        if A.mode == "link" then
            A._probe_open()
        end
        -- (S400) a deck in use from before: the agent is asked about it (never while no deck is in use). Fix round: not
        -- when its answer for this deck is still held (A.agent goes with every change of the deck in use). S416: only
        -- for a deck analysed on the button (A._link_ask asks nothing otherwise)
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
        A.cbuild = nil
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
        A.selected = nil
        A._find_memo = nil
        A.built_counter = nil
        A.cbuild = nil
        A.counter_skip = 0
        A._play = nil
        A._cands = nil
        A._status_text = nil
        A._tiles = {}
        A._pool_rows = {}
        A._ask = nil
        A._why_memo = nil
        A._load = nil
        -- (S416) no analysis made yet
        A.analysed = nil
        A._kept = false
        A._pairing = false -- S420
        -- (owner, 2026-12-29) no wait; S417: no shine (its frame callback stopped, or inert)
        A._pulse_on = false
        A._shine_stop()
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
        -- (S412) one builder at a time: your column's takes the counter's place
        if mode == "build" and A.cbuild ~= nil then
            A.cbuild = nil
            A._zoom_drop_builder()
            A.mode = mode
            A.paint()
            return true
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
        -- (S416) the builder's pool covers the analysis column: the button or the cover moves aside
        A._paint_gate()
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
        if not A.is_open or A.mode ~= "build" or A.cbuild ~= nil or not key or not A.may_change(color) then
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
        local b = A._bs()
        if not A._builder_on() or not rank or not A._may_build(color) or not b.seeker then
            return false
        end
        if b.rank ~= rank.key then
            b.rank = rank.key
            b.page = 1
            DecksUI.zoom_drop_side(A, A.PREFIX, "pool")
        end
        A._paint_build()
        A._paint_pool()
        return true
    end

    ---S395: the pool's pager ("prev" / "next", wrapping).
    function A.pool_page(step, color)
        if not A._builder_on() or not A._may_build(color) then
            return false
        end
        local _, _, pages = A._pool_page_rows()
        if pages <= 1 then
            return false
        end
        local b = A._bs()
        local p = b.page + ((step == "next") and 1 or -1)
        b.page = (p - 1) % pages + 1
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
        local b = A._bs()
        b.note = (not ok and why) and (A._wb().status(b.seeker, b.cards) .. ". Not added: " .. why) or nil
        A._paint_build()
        A._paint_pool()
    end

    ---S395: a click on a pool card: one more copy in the build list (WorkshopBuild.add; a refusal's reason on the
    ---builder's status line). A right click ("-2") takes one copy out instead.
    ---@return boolean changed
    function A.pool_click(id, color, value)
        local j = A._slot_of(id, "Pool")
        local e = j and A._pool_rows[j]
        if not A._builder_on() or not e or not A._may_build(color) then
            return false
        end
        local b = A._bs()
        if tostring(value) == "-2" then
            local removed = A._wb().remove(b.cards, e.name)
            b.note = nil
            A._paint_build()
            A._paint_pool()
            return removed
        end
        local ok, why = A._wb().add(b.cards, b.seeker, e.name)
        A._build_changed(ok, why)
        return ok
    end

    ---S395: a click on a deck tile: one copy out of the build list.
    ---@return boolean changed
    function A.tile_click(id, color)
        local k = A._slot_of(id, "Tile")
        local t = k and A._tiles[k]
        if not A._builder_on() or not t or not A._may_build(color) then
            return false
        end
        local b = A._bs()
        local ok = A._wb().remove(b.cards, t.entry.name)
        -- (the tile under the pointer is another card now, or gone: its lift goes)
        DecksUI.zoom_drop_side(A, A.PREFIX, "deck")
        b.note = nil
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
        -- (S412) the counter's builder: USE AS COUNTER
        if A.cbuild ~= nil then
            return A.use_counter_build(color)
        end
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

    ---S412: the zooms of the builder's parts (the pool and the tiles) go.
    function A._zoom_drop_builder()
        DecksUI.zoom_drop_side(A, A.PREFIX, "pool")
        DecksUI.zoom_drop_side(A, A.PREFIX, "deck")
    end

    ---S412: what the counter's builder starts from: the counter shown's list it is based on (a built counter's own,
    ---with its use lines; a ready-made list as the base, with none), for the edited counter A.use_counter_build makes.
    ---S414: `edited` = the list the edits are made on, kept with the edited counter (A._counter_edits reads the
    ---player's additions and removals against it): { kind ("built" | "community" | "ranked"), name (its title), cards
    ---(a plain copy) }. A counter edited again keeps the list of its first edit.
    function A._edit_from(c)
        if c.kind == "built" then
            local b = A.built_counter or {}
            local prior = b.edited and b.edited_from or nil
            return {
                based_on = b.based_on,
                based_kind = b.based_kind,
                based_title = b.based_title,
                based_name = b.based_name,
                based_pick = b.based_pick,
                why = b.why or {},
                uses = b.uses or {},
                edited = prior and {
                    kind = prior.kind,
                    name = prior.name,
                    cards = DeckBuild.copy_cards(prior.cards or {}),
                } or {
                    kind = "built",
                    name = type(b.based_title) == "string" and b.based_title or nil,
                    cards = DeckBuild.copy_cards(c.cards),
                },
            }
        end
        local kind = (c.kind == "community" or c.kind == "ranked") and c.kind or nil
        local based_on = nil
        if kind then
            local words = (kind == "ranked") and "top-ranked list" or "Malediction Stats list"
            based_on = DecksUI.seeker_name(c.seeker) .. "'s " .. words .. " " .. tostring(c.title or c.name)
        end
        return {
            based_on = based_on,
            based_kind = kind,
            based_title = kind and tostring(c.title or c.name) or nil,
            based_name = (kind and type(c.name) == "string") and c.name or nil,
            based_pick = kind and A._list_is_pick(c.seeker, kind, c.name) or false,
            why = c.why or {},
            uses = {},
            edited = {
                kind = kind or tostring(c.kind),
                name = tostring(c.title or c.name),
                cards = DeckBuild.copy_cards(c.cards),
            },
        }
    end

    ---S412 (owner, 2026-12-30: "maybe we allow manual edits to the displayed counter"): "Edit this counter": the
    ---builder over the counter column on the counter shown (a built counter or a ready-made list), its Seeker fixed
    ---and its pool, with the builder's own rules (WorkshopBuild). Your column goes back to its link view (its build
    ---list kept). Not while the agent is building the counter (nothing is shown to edit). S414: not while any counter
    ---work of the agent is pending (A.counter_work_pending): one line says so.
    ---@return boolean editing
    function A.edit_counter(color)
        -- (S416) not under the cover, nor before the button
        if not A.is_open or not A.loaded() or A.cbuild ~= nil or not A._shows_analysis() then
            return false
        end
        if A.counter_work_pending() then
            A.say_status("counter", A.EDIT_LOCKED)
            return false
        end
        local c = A.choice_of("counter")
        if not c or c.kind == "pending" or type(c.seeker) ~= "string" or type(c.cards) ~= "table" then
            return false
        end
        if next(c.cards) == nil then
            return false
        end
        if A.mode == "build" then
            -- (your column's builder goes: only its owner may take it away online)
            if not A.may_change(color) then
                return false
            end
            A.mode = "link"
        end
        A._zoom_drop_builder()
        DecksUI.zoom_drop_side(A, A.PREFIX, "counter")
        A.cbuild = {
            seeker = c.seeker,
            cards = DeckBuild.copy_cards(c.cards),
            rank = nil,
            page = 1,
            from = A._edit_from(c),
        }
        A.paint()
        return true
    end

    ---S412: USE AS COUNTER: the counter's builder list (when WorkshopBuild.check passes) is the built counter, edited
    ---by you (`edited`): the list it started from stays its base (the Deck badge and Hard's style follow it), its use
    ---lines only for the cards still in it (the connector refuses a use line for a card the list does not hold; a
    ---card you added has none). It is picked, and the builder goes.
    ---@return boolean used
    ---@return string[]|nil problems
    function A.use_counter_build(_color)
        local b = A.cbuild
        if not A.is_open or not b or not A.loaded() then
            return false
        end
        local ok, lines = A._wb().check(b.seeker, b.cards)
        if not ok then
            b.note = A._wb().status(b.seeker, b.cards)
            A._paint_build()
            return false, lines
        end
        local own = DeckBuild.copy_cards(b.cards)
        local from = b.from or {}
        local uses = {}
        for card, line in pairs(from.uses or {}) do
            if own[card] then
                uses[card] = line
            end
        end
        A.built_counter = {
            seeker = b.seeker,
            cards = own,
            based_on = from.based_on,
            based_kind = from.based_kind,
            based_title = from.based_title,
            based_name = from.based_name,
            based_pick = from.based_pick == true,
            why = from.why or {},
            uses = uses,
            entries = DeckBuild.entries(own),
            edited = true,
            -- (S414) the list the edits were made on, for the agent's next counter (A._counter_edits)
            edited_from = from.edited,
        }
        A.cbuild = nil
        A._zoom_drop_builder()
        local s = A.sides.counter
        if s then
            s.choice = "built"
            s.chosen = true
        end
        A.paint()
        A.say_status("counter", "Your edited counter is in use: " .. DeckBuild.total(own) .. " cards.")
        return true
    end

    ---S412: the counter builder's Cancel: back to the counter column, nothing changed.
    ---@return boolean cancelled
    function A.cancel_counter_build(_color)
        if not A.is_open or A.cbuild == nil then
            return false
        end
        A.cbuild = nil
        A._zoom_drop_builder()
        A.paint()
        return true
    end

    ---Pick an icon by its key in the counter column (S391: your column has none). An unavailable or foreign icon
    ---changes nothing, nor does any icon before your deck is loaded. (`_color`: the clicking colour; the counter
    ---column is everyone's.)
    ---@return boolean changed
    function A.choose(side, key, _color)
        local s = A.sides[side]
        -- (S391: your column has no icons: only your own deck)
        -- (S416) not under the cover, nor before the button
        if not A.is_open or not s or side ~= "counter" or not A.loaded() or not A._shows_analysis() then
            return false
        end
        local allowed = false
        for _, k in ipairs(A.ICONS[side]) do
            allowed = allowed or k == key
        end
        if not allowed or not A.icon_available(side, key) or A.counter_editing() then
            return false
        end
        -- (S419) another slot: its Play style is its default again (the choice was for the counter shown)
        if s.choice ~= A.ICON_CHOICE[key] then
            A._play = nil
        end
        s.choice = A.ICON_CHOICE[key]
        -- (S412) the player's pick for this deck: the agent's answer does not take it back
        s.chosen = true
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
        if key == "counter_built" and not A.built_counter and not A.building() then
            -- (S420) unpaired: the greyed slot does nothing (its second line says what it needs)
            if not A.paired() then
                return false
            end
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
        -- (S420 fix round) never over the pairing panel asked from inside the Workshop
        if A._pairing then
            return
        end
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
        -- (S420 fix round: the Workshop stays down while its pairing panel is up)
        if A._clear_wait() and not A._pairing then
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
    ---(S414: it shows in the agent's FINDINGS detail while the agent reads the deck.)
    function A.set_agent_state(text)
        A.agent.state = (text ~= nil and text ~= "") and tostring(text) or nil
        if A.is_open and A.loaded() then
            A._paint_notes()
        end
        return true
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
            local shown = A.sides.counter ~= nil and A.sides.counter.choice == "built"
            A.say_status(
                "counter",
                shown and "The agent's counter deck is shown." or "Built counter ready: click its icon."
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
    ---S419: `play` is the Play style chosen (A.counter_play), which DecksUI.counter_style reads.
    function A.counter_for_play()
        local out = A._counter_deck()
        if out and A.paired() then
            out.play = A.counter_play()
        end
        return out
    end

    ---S419: the counter deck as A.counter_for_play gives it, without its play (A.play_default's input).
    function A._counter_deck()
        local c = A.choice_of("counter")
        if not c or c.kind == "pending" then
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

    ---S395: the test game: WorkshopPlay.start(level, mine, counter) once your deck is legal. S420: the level is the
    ---Workshop's form's: "hard" paired (Play vs Hard Bot (agent)), "normal" unpaired (Play vs Normal Bot); any other is
    ---refused here.
    function A.play(level, color)
        -- (S420: "normal" while unpaired, the scripted Normal bot; "hard" paired)
        if level ~= (A.paired() and "hard" or "normal") then
            return false
        end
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
        -- (S416) not under the cover (its reason on the status line), nor before the button
        if not A._shows_analysis() then
            local why = A._play_refusal()
            if why then
                A._say_mid(why)
            end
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
        -- (S416) not under the cover, nor before the button
        if not A.is_open or not A.loaded() or A.counter_editing() or not A._shows_analysis() then
            return false
        end
        A.counter_skip = A.counter_skip + 1
        A._set_counter()
        -- (S412) a player's pick: the agent's answer does not take it back
        if A.sides.counter then
            A.sides.counter.chosen = true
        end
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
        if n == A.PLAY_ACTION then
            -- (S420) unpaired: the scripted Normal bot
            return A.play(A.paired() and "hard" or "normal", color)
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
            return math.min(#((s and s.entries) or {}), A.slots(side))
        end,
        entry = function(side, j)
            return A._zoom_rows(side)[j]
        end,
    }

    ---May `color` zoom a card of `side` now? Not under the wait card, not a private deck's cards for another colour,
    ---not your wall while the builder hides it (S391), the pool and the tiles only while it shows (S395).
    function A._zoom_ok(side, color)
        local mine_deck = side == "mine" or (side == "deck" and A.cbuild == nil)
        local hidden = mine_deck and A.private_owner() ~= nil and color ~= A.private_owner()
        local build = A.mode == "build"
        local shown = true
        if side == "mine" then
            shown = not build
        elseif side == "pool" or side == "deck" then
            shown = A._builder_on()
        elseif side == "counter" then
            -- (S412) the counter's wall is under its builder
            shown = A.cbuild == nil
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
        local ok = A._zoom_ok(side, color)
        if ok and A.wall_scrolls(side) then
            -- S415: a scrolling wall's card has no lift (its place would be the slot's unscrolled row: Lua cannot read
            -- the scroll position); a click shows the full-size card (A.big_xy), a click on that card closes it
            if step == "enter" then
                return false
            end
            local cur = A.zoom[viewer]
            if step == "click" and cur and cur.big and cur.big.side == side and cur.big.i == i then
                step = "big_close"
            end
        end
        local shown = DecksUI.zoom_step(A, A.ZOOM_AT, viewer, side, i, e, step, ok)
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
        if i and i > A.slots(side) then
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
            return { x = A.COL_X[A.build_col()] + t.x, y = A.COL_Y + t.y, w = A.BT_W, h = A.BT_H }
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
            local col = A.build_col()
            return DecksUI.lift_of(card, A.COL_X[col], A.COL_X[col] + A.COL_W[col], 8, A.PANEL_H - 8)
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
    ---a pool card's anywhere on the panel beside it. S415: a scrolling wall's (A.wall_scrolls) at one height for all
    ---its cards, centred on the wall's rectangle (kept inside the panel), beside the slot's column as before.
    ---@return number x
    ---@return number y
    function A.big_xy(side, i)
        local half = A.PANEL_W / 2
        local area
        if side == "pool" then
            area = { l = 8, r = A.PANEL_W - 8, t = 8, b = A.PANEL_H - 8 }
        elseif side == "mine" or (side == "deck" and A.cbuild == nil) then
            area = { l = 8, r = half, t = 8, b = A.PANEL_H - 8 }
        else
            area = { l = half, r = A.PANEL_W - 8, t = 8, b = A.PANEL_H - 8 }
        end
        local card = A.card_rect(side, i)
        local h = DecksUI.BIG_H + 6
        if A.wall_scrolls(side) then
            -- S415: the slot's row is not where it is on screen (the wall scrolls and Lua cannot read by how much):
            -- every card of the wall at one height, centred on the wall's rectangle; beside its column as before
            local r = A.wall_rect(side)
            local y = math.floor(A.COL_Y + r.y + (r.h - h) / 2 + 0.5)
            card = { x = card.x, w = card.w, y = y, h = r.h }
        end
        return DecksUI.big_offset(card, area, DecksUI.BIG_W + 6, h)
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

---S419: the counter's Play style badges (A.badge_row `choice`: "onAnalyserPlay_" .. key).
for key in pairs(AnalyserUI.PLAY_KEYS) do
    _G["onAnalyserPlay_" .. key] = function(player)
        AnalyserUI.click_play(key, player and player.color or nil)
    end
end

---S414: a press on a FINDINGS icon (its text in the detail area, or back to the hint).
for k = 1, #AnalyserUI.FIND_SLOTS do
    _G["onAnalyserFinding_" .. k] = function(player)
        AnalyserUI.select_finding(k, player and player.color or nil)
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

---S412: the counter column's Edit this counter, and its builder's Cancel.
_G.onAnalyserEditCounter = function(player)
    AnalyserUI.edit_counter(player and player.color or nil)
end

_G.onAnalyserBuildCancel = function(player)
    AnalyserUI.cancel_counter_build(player and player.color or nil)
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

for _, n in ipairs(AnalyserUI.ACTION_IDS) do
    _G["onAnalyserAction_" .. n] = function(player)
        AnalyserUI.action(n, player and player.color or nil)
    end
end

---S416: "Analyse deck & build counter", and the cover's "Keep this counter" and "Analyse the new deck".
_G.onAnalyserAnalyse = function(player)
    return AnalyserUI.analyse(player and player.color or nil)
end

_G.onAnalyserKeep = function(player)
    return AnalyserUI.keep_counter(player and player.color or nil)
end

_G.onAnalyserReanalyse = function(player)
    return AnalyserUI.analyse(player and player.color or nil)
end

_G.onAnalyserUrl = function(player, value)
    AnalyserUI.set_url(value, player and player.color or nil)
end

_G.onAnalyserLoadUrl = function(player)
    AnalyserUI.load_url(player and player.color or nil)
end

---S420: the Workshop's one pairing button.
_G.onAnalyserPair = function(player)
    AnalyserUI.pair(player and player.color or nil)
end

_G.onAnalyserBack = function()
    AnalyserUI.back()
end

---S356: the wait card's "Back to workshop" (a seat's colour online; AnalyserUI.wait_back).
_G.onAnalyserWaitBack = function(player)
    AnalyserUI.wait_back(player and player.color or nil)
end
